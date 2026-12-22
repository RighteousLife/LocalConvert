import Foundation
import CoreGraphics
import ImageIO
import AppKit

// MARK: - Video Scene Cut & JXL Contact Sheet Models

struct VideoContactSheetLimits: Sendable, Equatable {
    static let `default` = VideoContactSheetLimits()

    let maxFrames: Int
    let maxSourceFrameDimension: Int
    let maxSourceFramePixels: Int
    let maxConcurrentFrameDecodes: Int
    let maxCanvasDimension: Int
    let maxCanvasPixels: Int
    let minimumSegmentDuration: Double
    let defaultTimeoutSeconds: TimeInterval

    init(
        maxFrames: Int = 36,
        maxSourceFrameDimension: Int = 1280,
        maxSourceFramePixels: Int = 1_048_576,
        maxConcurrentFrameDecodes: Int = 1,
        maxCanvasDimension: Int = 4096,
        maxCanvasPixels: Int = 16_777_216,
        minimumSegmentDuration: Double = QuickVideoCutterEngine.minimumSegmentDuration,
        defaultTimeoutSeconds: TimeInterval = 120.0
    ) {
        self.maxFrames = max(1, min(64, maxFrames))
        self.maxSourceFrameDimension = max(64, min(2048, maxSourceFrameDimension))
        self.maxSourceFramePixels = max(64 * 64, min(4_194_304, maxSourceFramePixels))
        self.maxConcurrentFrameDecodes = max(1, min(2, maxConcurrentFrameDecodes))
        self.maxCanvasDimension = max(128, min(4096, maxCanvasDimension))
        self.maxCanvasPixels = max(128 * 128, min(16_777_216, maxCanvasPixels))
        self.minimumSegmentDuration = max(0.05, minimumSegmentDuration)
        self.defaultTimeoutSeconds = max(1.0, min(600.0, defaultTimeoutSeconds))
    }
}

enum VideoContactSheetSamplingPolicy: String, Codable, Sendable {
    case detectedScenes
    case uniformFallbackZeroCuts
    case sparseCutsAugmented
}

struct VideoSceneSegmentBoundary: Codable, Equatable, Sendable {
    let startSeconds: Double
    let endSeconds: Double

    var durationSeconds: Double {
        max(0.0, endSeconds - startSeconds)
    }
}

struct VideoSceneCutDetectionResult: Codable, Equatable, Sendable {
    let durationSeconds: Double
    let sceneThreshold: Double
    let rawCutTimestamps: [Double]
    let normalizedCutTimestamps: [Double]
    let segments: [VideoSceneSegmentBoundary]
    let samplingPolicy: VideoContactSheetSamplingPolicy
    let sampledFrameTimestamps: [Double]
}

struct VideoContactSheetCanvasLayout: Equatable, Sendable {
    let columns: Int
    let rows: Int
    let tileWidth: Int
    let tileHeight: Int
    let padding: Int
    let headerHeight: Int
    let canvasWidth: Int
    let canvasHeight: Int
}

struct VideoContactSheetResult: Sendable {
    let outputURL: URL
    let detection: VideoSceneCutDetectionResult
    let layout: VideoContactSheetCanvasLayout
    let encodedBytes: Int64
    let verifiedDecodedWidth: Int
    let verifiedDecodedHeight: Int
}

enum VideoSceneCutError: LocalizedError, Sendable {
    case ffmpegUnavailable
    case invalidDuration
    case decodeVerificationFailed(expectedWidth: Int, expectedHeight: Int, actualWidth: Int?, actualHeight: Int?)
    case noFramesDecoded
    case exportFailed(String)

    var errorDescription: String? {
        switch self {
        case .ffmpegUnavailable:
            return String(localized: "Bundled FFmpeg is required for scene cut detection and contact sheets.")
        case .invalidDuration:
            return String(localized: "Could not determine a valid positive video duration.")
        case let .decodeVerificationFailed(ew, eh, aw, ah):
            return String(localized: "Staged JXL contact sheet verification failed (expected \(ew)×\(eh), got \(aw.map(String.init) ?? "?")×\(ah.map(String.init) ?? "?")).")
        case .noFramesDecoded:
            return String(localized: "No video frames could be decoded for the contact sheet.")
        case .exportFailed(let detail):
            return detail
        }
    }
}

// MARK: - VFR-Safe Scene Cut & Bounded JXL Contact Sheet Service

enum VideoSceneCutContactSheetService {
    /// Parses VFR-safe `pts_time` values emitted by FFmpeg's `showinfo` filter.
    static func parseShowinfoPTSTimes(from stderr: String) -> [Double] {
        var times: [Double] = []
        for line in stderr.components(separatedBy: .newlines) {
            guard let markerRange = line.range(of: "pts_time:") ?? line.range(of: "pts_time=") else {
                continue
            }
            let tail = line[markerRange.upperBound...].trimmingCharacters(in: .whitespaces)
            guard let firstToken = tail.split(whereSeparator: { $0.isWhitespace || $0 == "|" }).first,
                  let pts = Double(firstToken),
                  pts.isFinite,
                  pts >= 0.0 else {
                continue
            }
            times.append(pts)
        }
        return times.sorted()
    }

    /// Normalizes raw VFR cut timestamps into strictly non-overlapping segments covering `[0.0, duration]`.
    /// Enforces `minimumSegmentDuration` (`0.10s`) by filtering/merging cuts that would create too-short segments.
    static func normalizeSceneBoundaries(
        rawCutTimestamps: [Double],
        durationSeconds: Double,
        minimumSegmentDuration: Double = QuickVideoCutterEngine.minimumSegmentDuration,
        maxFrames: Int = VideoContactSheetLimits.default.maxFrames
    ) -> VideoSceneCutDetectionResult {
        let safeDuration = max(0.0, durationSeconds.isFinite ? durationSeconds : 0.0)
        let minSeg = max(0.05, minimumSegmentDuration)
        let maxCount = max(1, maxFrames)

        let sortedValid = rawCutTimestamps
            .filter { $0.isFinite && $0 > 0.0 && $0 < safeDuration }
            .sorted()

        var acceptedCuts: [Double] = []
        var lastBoundary = 0.0

        for cut in sortedValid {
            guard cut - lastBoundary >= minSeg else { continue }
            guard safeDuration - cut >= minSeg else { continue }
            acceptedCuts.append(cut)
            lastBoundary = cut
        }

        // Build contiguous non-overlapping segments [0.0, duration]
        var segments: [VideoSceneSegmentBoundary] = []
        if safeDuration > 0.0 {
            var segStart = 0.0
            for cut in acceptedCuts {
                segments.append(VideoSceneSegmentBoundary(startSeconds: segStart, endSeconds: cut))
                segStart = cut
            }
            segments.append(VideoSceneSegmentBoundary(startSeconds: segStart, endSeconds: safeDuration))
        }

        // Explicit zero-cut AND sparse-cut (1–2 cuts) sampling policies
        let policy: VideoContactSheetSamplingPolicy
        var sampled: [Double] = []

        if acceptedCuts.isEmpty {
            policy = .uniformFallbackZeroCuts
            sampled = uniformTimestamps(duration: safeDuration, count: min(maxCount, targetUniformCount(for: safeDuration)))
        } else if acceptedCuts.count <= 2 {
            policy = .sparseCutsAugmented
            var merged: [Double] = [0.0]
            merged.append(contentsOf: acceptedCuts)
            let targetCount = min(maxCount, max(acceptedCuts.count + 2, targetUniformCount(for: safeDuration)))
            let uniformFill = uniformTimestamps(duration: safeDuration, count: targetCount)
            merged.append(contentsOf: uniformFill)
            sampled = deduplicateAndCapTimestamps(merged, duration: safeDuration, minSpacing: minSeg, maxCount: maxCount)
        } else {
            policy = .detectedScenes
            let candidates = [0.0] + acceptedCuts
            sampled = deduplicateAndCapTimestamps(candidates, duration: safeDuration, minSpacing: minSeg, maxCount: maxCount)
        }

        return VideoSceneCutDetectionResult(
            durationSeconds: safeDuration,
            sceneThreshold: 0.35,
            rawCutTimestamps: sortedValid,
            normalizedCutTimestamps: acceptedCuts,
            segments: segments,
            samplingPolicy: policy,
            sampledFrameTimestamps: sampled
        )
    }

    private static func targetUniformCount(for duration: Double) -> Int {
        if duration <= 1.0 { return 2 }
        if duration <= 5.0 { return 4 }
        if duration <= 20.0 { return 6 }
        if duration <= 60.0 { return 9 }
        return 12
    }

    private static func uniformTimestamps(duration: Double, count: Int) -> [Double] {
        guard duration > 0.0, count > 0 else { return [] }
        if count == 1 { return [0.0] }
        let usableEnd = max(0.0, duration - min(0.05, duration * 0.05))
        return (0..<count).map { idx in
            let fraction = Double(idx) / Double(count - 1)
            return fraction * usableEnd
        }
    }

    private static func deduplicateAndCapTimestamps(
        _ raw: [Double],
        duration: Double,
        minSpacing: Double,
        maxCount: Int
    ) -> [Double] {
        let clamped = raw
            .filter { $0.isFinite }
            .map { max(0.0, min(max(0.0, duration - 0.001), $0)) }
            .sorted()

        var unique: [Double] = []
        for ts in clamped {
            if let last = unique.last, abs(ts - last) < min(minSpacing, 0.08) {
                continue
            }
            unique.append(ts)
        }

        guard unique.count > maxCount else { return unique }
        var capped: [Double] = []
        capped.reserveCapacity(maxCount)
        for i in 0..<maxCount {
            let idx = Int((Double(i) / Double(max(1, maxCount - 1))) * Double(unique.count - 1))
            capped.append(unique[min(unique.count - 1, max(0, idx))])
        }
        return capped
    }

    /// Computes a bounded source frame size honoring both `maxSourceFrameDimension` and `maxSourceFramePixels`.
    static func computeBoundedFrameSize(
        sourceWidth: Int,
        sourceHeight: Int,
        limits: VideoContactSheetLimits = .default
    ) -> (width: Int, height: Int) {
        let sw = max(1, sourceWidth)
        let sh = max(1, sourceHeight)
        var scale = 1.0
        let longest = max(sw, sh)
        if longest > limits.maxSourceFrameDimension {
            scale = min(scale, Double(limits.maxSourceFrameDimension) / Double(longest))
        }
        let pixels = Double(sw) * Double(sh) * scale * scale
        if pixels > Double(limits.maxSourceFramePixels) {
            scale *= sqrt(Double(limits.maxSourceFramePixels) / pixels)
        }
        let outW = max(1, Int((Double(sw) * scale).rounded()))
        let outH = max(1, Int((Double(sh) * scale).rounded()))
        return (outW, outH)
    }

    /// Computes a contact-sheet canvas grid strictly inside `maxCanvasDimension` and `maxCanvasPixels`.
    static func computeCanvasLayout(
        frameCount: Int,
        tileAspectRatio: Double,
        limits: VideoContactSheetLimits = .default
    ) -> VideoContactSheetCanvasLayout {
        let count = max(1, min(limits.maxFrames, frameCount))
        let aspect = (tileAspectRatio.isFinite && tileAspectRatio > 0.1 && tileAspectRatio < 10.0) ? tileAspectRatio : (16.0 / 9.0)

        let columns = max(1, min(count, Int(ceil(sqrt(Double(count))))))
        let rows = max(1, Int(ceil(Double(count) / Double(columns))))
        let padding = 12
        let headerHeight = 28

        var tileW = min(384, limits.maxSourceFrameDimension)
        var tileH = max(48, Int((Double(tileW) / aspect).rounded()))

        func canvasDims(tw: Int, th: Int) -> (Int, Int) {
            let cw = padding + columns * (tw + padding)
            let ch = padding + headerHeight + rows * (th + padding)
            return (cw, ch)
        }

        var (cw, ch) = canvasDims(tw: tileW, th: tileH)
        let maxDim = limits.maxCanvasDimension
        let maxPix = limits.maxCanvasPixels

        if cw > maxDim || ch > maxDim || cw * ch > maxPix {
            var shrink = 1.0
            if cw > maxDim { shrink = min(shrink, Double(maxDim - padding * (columns + 1)) / Double(max(1, columns * tileW))) }
            if ch > maxDim { shrink = min(shrink, Double(maxDim - headerHeight - padding * (rows + 1)) / Double(max(1, rows * tileH))) }
            if cw * ch > maxPix {
                shrink = min(shrink, sqrt(Double(maxPix) / Double(max(1, cw * ch))))
            }
            shrink = max(0.08, min(1.0, shrink))
            tileW = max(32, Int(floor(Double(tileW) * shrink)))
            tileH = max(24, Int(floor(Double(tileH) * shrink)))
            (cw, ch) = canvasDims(tw: tileW, th: tileH)
        }

        // Final hard clamp safety check
        while (cw > maxDim || ch > maxDim || cw * ch > maxPix) && tileW > 16 && tileH > 12 {
            tileW = max(16, Int(floor(Double(tileW) * 0.9)))
            tileH = max(12, Int(floor(Double(tileH) * 0.9)))
            (cw, ch) = canvasDims(tw: tileW, th: tileH)
        }

        return VideoContactSheetCanvasLayout(
            columns: columns,
            rows: rows,
            tileWidth: tileW,
            tileHeight: tileH,
            padding: padding,
            headerHeight: headerHeight,
            canvasWidth: min(maxDim, cw),
            canvasHeight: min(maxDim, ch)
        )
    }

    /// Detects scene cuts using FFmpeg's `select='gt(scene,T)',showinfo` with Wave A's
    /// `AsyncProcessRunner.awaitExit(..., onLaunch:)` lifecycle tracking.
    static func detectSceneCuts(
        from inputURL: URL,
        sceneThreshold: Double = 0.35,
        limits: VideoContactSheetLimits = .default,
        onProcessLaunch: (@Sendable (pid_t) -> Void)? = nil
    ) async throws -> VideoSceneCutDetectionResult {
        try Task.checkCancellation()
        let clampedThreshold = max(0.05, min(0.95, sceneThreshold))

        let provider = BundledFFmpegProvider(fallbackToSystem: BundledBinarySecurityPolicy.allowsSystemFallback)
        guard let ffmpegPath = await provider.findFFmpegPath() else {
            throw VideoSceneCutError.ffmpegUnavailable
        }

        let probedDuration = try await probeVideoDuration(inputURL: inputURL, provider: provider, onProcessLaunch: onProcessLaunch)
        guard probedDuration > 0.0, probedDuration.isFinite else {
            throw VideoSceneCutError.invalidDuration
        }

        let thresholdStr = String(format: "%.3f", locale: Locale(identifier: "en_US_POSIX"), clampedThreshold)
        let args = [
            "-hide_banner",
            "-nostats",
            "-i", inputURL.path,
            "-an",
            "-sn",
            "-dn",
            "-vf", "select='gt(scene,\(thresholdStr))',showinfo",
            "-f", "null",
            "-"
        ]

        let stderrText = try await runProcessCapturingStderr(
            executablePath: ffmpegPath,
            arguments: args,
            timeout: limits.defaultTimeoutSeconds,
            onLaunch: onProcessLaunch
        )
        try Task.checkCancellation()

        let rawPTS = parseShowinfoPTSTimes(from: stderrText)
        let normalized = normalizeSceneBoundaries(
            rawCutTimestamps: rawPTS,
            durationSeconds: probedDuration,
            minimumSegmentDuration: limits.minimumSegmentDuration,
            maxFrames: limits.maxFrames
        )
        return VideoSceneCutDetectionResult(
            durationSeconds: normalized.durationSeconds,
            sceneThreshold: clampedThreshold,
            rawCutTimestamps: normalized.rawCutTimestamps,
            normalizedCutTimestamps: normalized.normalizedCutTimestamps,
            segments: normalized.segments,
            samplingPolicy: normalized.samplingPolicy,
            sampledFrameTimestamps: normalized.sampledFrameTimestamps
        )
    }

    /// Generates a bounded, VFR-safe scene-cut JXL contact sheet.
    /// Encodes via `ImageProcessor.encodeToMemory`, verifies the staged JXL decodes to the exact
    /// expected canvas dimensions via `JPEGXLCodec.decode`, and only then commits atomically.
    static func generateContactSheetJXL(
        from inputURL: URL,
        destinationURL: URL,
        sceneThreshold: Double = 0.35,
        jxlQuality: Double = 0.82,
        limits: VideoContactSheetLimits = .default,
        onProcessLaunch: (@Sendable (pid_t) -> Void)? = nil
    ) async throws -> VideoContactSheetResult {
        try Task.checkCancellation()

        let provider = BundledFFmpegProvider(fallbackToSystem: BundledBinarySecurityPolicy.allowsSystemFallback)
        guard let ffmpegPath = await provider.findFFmpegPath() else {
            throw VideoSceneCutError.ffmpegUnavailable
        }

        let detection = try await detectSceneCuts(
            from: inputURL,
            sceneThreshold: sceneThreshold,
            limits: limits,
            onProcessLaunch: onProcessLaunch
        )
        try Task.checkCancellation()

        let sourceDims = await probeVideoDimensions(inputURL: inputURL, provider: provider)
        let boundedSource = computeBoundedFrameSize(
            sourceWidth: sourceDims?.width ?? 1280,
            sourceHeight: sourceDims?.height ?? 720,
            limits: limits
        )
        let aspect = Double(boundedSource.width) / Double(max(1, boundedSource.height))

        let timestamps = Array(detection.sampledFrameTimestamps.prefix(limits.maxFrames))
        guard !timestamps.isEmpty else {
            throw VideoSceneCutError.noFramesDecoded
        }

        let layout = computeCanvasLayout(frameCount: timestamps.count, tileAspectRatio: aspect, limits: limits)

        // Create sRGB RGBA8 canvas
        guard let cs = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(
                  data: nil,
                  width: layout.canvasWidth,
                  height: layout.canvasHeight,
                  bitsPerComponent: 8,
                  bytesPerRow: layout.canvasWidth * 4,
                  space: cs,
                  bitmapInfo: CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue
              ) else {
            throw VideoSceneCutError.exportFailed("Failed to allocate contact sheet graphics context.")
        }

        // Dark studio canvas background
        ctx.setFillColor(CGColor(red: 0.08, green: 0.09, blue: 0.11, alpha: 1.0))
        ctx.fill(CGRect(x: 0, y: 0, width: layout.canvasWidth, height: layout.canvasHeight))

        // Draw subtle header label
        let policyLabel: String = {
            switch detection.samplingPolicy {
            case .detectedScenes: return "\(detection.normalizedCutTimestamps.count) scene cuts"
            case .uniformFallbackZeroCuts: return "Uniform fallback (0 cuts)"
            case .sparseCutsAugmented: return "Augmented (\(detection.normalizedCutTimestamps.count) cuts)"
            }
        }()
        drawLabel(
            text: "\(inputURL.lastPathComponent) — \(timestamps.count) frames · \(policyLabel)",
            in: ctx,
            rect: CGRect(x: layout.padding, y: layout.canvasHeight - layout.headerHeight - 2, width: layout.canvasWidth - layout.padding * 2, height: layout.headerHeight - 6),
            fontSize: 12,
            textColor: NSColor(white: 0.90, alpha: 1.0)
        )

        // Strictly sequential frame extraction & drawing (maxConcurrentFrameDecodes = 1)
        var drawnCount = 0
        for (index, ts) in timestamps.enumerated() {
            try Task.checkCancellation()

            let frameCG = try await extractBoundedFrame(
                ffmpegPath: ffmpegPath,
                inputURL: inputURL,
                atSeconds: ts,
                maxWidth: min(layout.tileWidth * 2, boundedSource.width),
                maxHeight: min(layout.tileHeight * 2, boundedSource.height),
                limits: limits,
                onLaunch: onProcessLaunch
            )
            try Task.checkCancellation()

            guard let cg = frameCG else { continue }
            drawnCount += 1

            let col = index % layout.columns
            let row = index / layout.columns
            let x = layout.padding + col * (layout.tileWidth + layout.padding)
            let yTop = layout.headerHeight + layout.padding + row * (layout.tileHeight + layout.padding)
            let y = layout.canvasHeight - yTop - layout.tileHeight
            let tileRect = CGRect(x: x, y: y, width: layout.tileWidth, height: layout.tileHeight)

            ctx.setFillColor(CGColor(red: 0.0, green: 0.0, blue: 0.0, alpha: 1.0))
            ctx.fill(tileRect)
            ctx.interpolationQuality = .high
            ctx.draw(cg, in: tileRect)

            ctx.setStrokeColor(CGColor(red: 1.0, green: 1.0, blue: 1.0, alpha: 0.16))
            ctx.setLineWidth(1.0)
            ctx.stroke(tileRect.insetBy(dx: 0.5, dy: 0.5))

            let tsText = VideoTrimTimestamp.formatDisplay(seconds: ts)
            let pillRect = CGRect(x: x + 6, y: y + 6, width: min(layout.tileWidth - 12, 74), height: 18)
            ctx.setFillColor(CGColor(red: 0.0, green: 0.0, blue: 0.0, alpha: 0.68))
            ctx.fill(pillRect)
            drawLabel(
                text: tsText,
                in: ctx,
                rect: CGRect(x: pillRect.minX + 4, y: pillRect.minY + 1, width: pillRect.width - 8, height: pillRect.height - 2),
                fontSize: 10,
                textColor: .white
            )
        }

        try Task.checkCancellation()
        guard drawnCount > 0, let canvasCG = ctx.makeImage() else {
            throw VideoSceneCutError.noFramesDecoded
        }

        // Encode JXL in memory
        let jxlData = try ImageProcessor.encodeToMemory(
            cgImage: canvasCG,
            format: .jxl,
            quality: max(0.10, min(1.0, jxlQuality)),
            lossless: false,
            sourceProperties: nil,
            preserveMetadata: false,
            jxlEffort: 5,
            jxlBitDepth: 8
        )
        try Task.checkCancellation()

        // Stage inside destination directory, verify decode dimensions via JPEGXLCodec, then commit atomically
        let fm = FileManager.default
        let destDir = destinationURL.deletingLastPathComponent()
        try fm.createDirectory(at: destDir, withIntermediateDirectories: true)
        let stagedURL = destDir.appendingPathComponent(".\(destinationURL.lastPathComponent).stage-\(UUID().uuidString)")
        defer {
            try? fm.removeItem(at: stagedURL)
        }

        try jxlData.write(to: stagedURL, options: [.atomic])
        try Task.checkCancellation()

        let verifyData = try Data(contentsOf: stagedURL)
        let decoded = try JPEGXLCodec.decode(data: verifyData, prefer16Bit: false, decodeAllFrames: false)
        guard let decodedPrimary = decoded.primaryImage,
              decodedPrimary.width == canvasCG.width,
              decodedPrimary.height == canvasCG.height else {
            throw VideoSceneCutError.decodeVerificationFailed(
                expectedWidth: canvasCG.width,
                expectedHeight: canvasCG.height,
                actualWidth: decoded.primaryImage?.width,
                actualHeight: decoded.primaryImage?.height
            )
        }

        try Task.checkCancellation()

        let finalURL = try OutputReservationCoordinator.moveOrReplaceTempFile(
            stagedURL,
            to: destinationURL,
            policy: .overwrite
        )

        return VideoContactSheetResult(
            outputURL: finalURL,
            detection: detection,
            layout: layout,
            encodedBytes: Int64(jxlData.count),
            verifiedDecodedWidth: decodedPrimary.width,
            verifiedDecodedHeight: decodedPrimary.height
        )
    }

    // MARK: - Helpers

    private static func drawLabel(text: String, in ctx: CGContext, rect: CGRect, fontSize: CGFloat, textColor: NSColor) {
        NSGraphicsContext.saveGraphicsState()
        let nsCtx = NSGraphicsContext(cgContext: ctx, flipped: false)
        NSGraphicsContext.current = nsCtx
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: fontSize, weight: .medium),
            .foregroundColor: textColor
        ]
        (text as NSString).draw(in: rect, withAttributes: attrs)
        NSGraphicsContext.restoreGraphicsState()
    }

    private static func extractBoundedFrame(
        ffmpegPath: String,
        inputURL: URL,
        atSeconds: Double,
        maxWidth: Int,
        maxHeight: Int,
        limits: VideoContactSheetLimits,
        onLaunch: (@Sendable (pid_t) -> Void)?
    ) async throws -> CGImage? {
        let tsStr = String(format: "%.3f", locale: Locale(identifier: "en_US_POSIX"), max(0.0, atSeconds))
        let w = max(16, min(limits.maxSourceFrameDimension, maxWidth))
        let h = max(16, min(limits.maxSourceFrameDimension, maxHeight))
        let scaleFilter = "scale=w='min(\(w),iw)':h='min(\(h),ih)':force_original_aspect_ratio=decrease"
        let args = [
            "-hide_banner",
            "-loglevel", "error",
            "-ss", tsStr,
            "-i", inputURL.path,
            "-frames:v", "1",
            "-an",
            "-sn",
            "-dn",
            "-vf", scaleFilter,
            "-f", "image2pipe",
            "-vcodec", "png",
            "-"
        ]

        let stdoutData = try await runProcessCapturingStdout(
            executablePath: ffmpegPath,
            arguments: args,
            timeout: min(30.0, limits.defaultTimeoutSeconds),
            onLaunch: onLaunch
        )
        guard !stdoutData.isEmpty,
              let src = CGImageSourceCreateWithData(stdoutData as CFData, nil),
              var cg = CGImageSourceCreateImageAtIndex(src, 0, nil) else {
            return nil
        }

        // Enforce pixel/dimension cap even if FFmpeg returned a larger image
        if max(cg.width, cg.height) > limits.maxSourceFrameDimension || cg.width * cg.height > limits.maxSourceFramePixels {
            let bounded = computeBoundedFrameSize(sourceWidth: cg.width, sourceHeight: cg.height, limits: limits)
            if let resampled = try? ImageProcessor.resampleCGImage(cg, width: bounded.width, height: bounded.height, method: .bilinear) {
                cg = resampled
            }
        }
        return cg
    }

    private static func probeVideoDuration(
        inputURL: URL,
        provider: BundledFFmpegProvider,
        onProcessLaunch: (@Sendable (pid_t) -> Void)?
    ) async throws -> Double {
        guard let ffprobePath = await provider.findFFprobePath() else {
            throw VideoSceneCutError.ffmpegUnavailable
        }
        let stdoutData = try await runProcessCapturingStdout(
            executablePath: ffprobePath,
            arguments: [
                "-v", "error",
                "-show_entries", "format=duration",
                "-of", "default=noprint_wrappers=1:nokey=1",
                inputURL.path
            ],
            timeout: 15.0,
            onLaunch: onProcessLaunch
        )
        guard let text = String(data: stdoutData, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines),
              let duration = Double(text),
              duration.isFinite,
              duration > 0 else {
            throw VideoSceneCutError.invalidDuration
        }
        return duration
    }

    private static func probeVideoDimensions(
        inputURL: URL,
        provider: BundledFFmpegProvider
    ) async -> (width: Int, height: Int)? {
        guard let ffprobePath = await provider.findFFprobePath() else { return nil }
        guard let stdoutData = try? await runProcessCapturingStdout(
            executablePath: ffprobePath,
            arguments: [
                "-v", "error",
                "-select_streams", "v:0",
                "-show_entries", "stream=width,height",
                "-of", "csv=s=x:p=0",
                inputURL.path
            ],
            timeout: 15.0,
            onLaunch: nil
        ),
              let text = String(data: stdoutData, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) else {
            return nil
        }
        let parts = text.split(separator: "x")
        guard parts.count == 2, let w = Int(parts[0]), let h = Int(parts[1]), w > 0, h > 0 else {
            return nil
        }
        return (w, h)
    }

    private static func runProcessCapturingStderr(
        executablePath: String,
        arguments: [String],
        timeout: TimeInterval,
        onLaunch: (@Sendable (pid_t) -> Void)?
    ) async throws -> String {
        let (_, stderrData) = try await runProcess(
            executablePath: executablePath,
            arguments: arguments,
            timeout: timeout,
            onLaunch: onLaunch
        )
        return String(data: stderrData, encoding: .utf8) ?? ""
    }

    private static func runProcessCapturingStdout(
        executablePath: String,
        arguments: [String],
        timeout: TimeInterval,
        onLaunch: (@Sendable (pid_t) -> Void)?
    ) async throws -> Data {
        let (stdoutData, _) = try await runProcess(
            executablePath: executablePath,
            arguments: arguments,
            timeout: timeout,
            onLaunch: onLaunch
        )
        return stdoutData
    }

    private static func runProcess(
        executablePath: String,
        arguments: [String],
        timeout: TimeInterval,
        onLaunch: (@Sendable (pid_t) -> Void)?
    ) async throws -> (Data, Data) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executablePath)
        process.arguments = arguments
        process.standardInput = FileHandle.nullDevice

        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe

        let stdoutTask = Task.detached(priority: .utility) { () -> Data in
            stdoutPipe.fileHandleForReading.readDataToEndOfFile()
        }
        let stderrTask = Task.detached(priority: .utility) { () -> Data in
            stderrPipe.fileHandleForReading.readDataToEndOfFile()
        }

        func closeAllHandles() {
            try? stdoutPipe.fileHandleForWriting.close()
            try? stderrPipe.fileHandleForWriting.close()
            try? stdoutPipe.fileHandleForReading.close()
            try? stderrPipe.fileHandleForReading.close()
        }

        do {
            try await AsyncProcessRunner.awaitExit(
                of: process,
                timeout: timeout,
                onLaunch: onLaunch
            ) {
                try? stdoutPipe.fileHandleForWriting.close()
                try? stderrPipe.fileHandleForWriting.close()
            }
        } catch {
            closeAllHandles()
            stdoutTask.cancel()
            stderrTask.cancel()
            throw error
        }

        let stdoutData = await stdoutTask.value
        let stderrData = await stderrTask.value
        try? stdoutPipe.fileHandleForReading.close()
        try? stderrPipe.fileHandleForReading.close()

        guard process.terminationStatus == 0 else {
            let errText = String(data: stderrData, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines)
            throw VideoSceneCutError.exportFailed(
                ErrorDetailsFormatter.sanitize(errText ?? "FFmpeg exited with code \(process.terminationStatus).")
            )
        }
        return (stdoutData, stderrData)
    }
}
