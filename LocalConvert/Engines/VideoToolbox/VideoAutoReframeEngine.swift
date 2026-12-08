import Foundation
import AVFoundation
import CoreGraphics
import CoreMedia
import CoreVideo
@preconcurrency import Vision
import os.log

// MARK: - Auto-Reframe Models

enum VideoReframeAspectPreset: String, CaseIterable, Identifiable, Hashable, Sendable {
    case vertical9x16 = "9:16"
    case portrait4x5 = "4:5"
    case square1x1 = "1:1"

    var id: String { rawValue }

    var ratioWidth: Int {
        switch self {
        case .vertical9x16: return 9
        case .portrait4x5: return 4
        case .square1x1: return 1
        }
    }

    var ratioHeight: Int {
        switch self {
        case .vertical9x16: return 16
        case .portrait4x5: return 5
        case .square1x1: return 1
        }
    }

    var localizedTitle: String {
        switch self {
        case .vertical9x16: return String(localized: "9:16 Vertical")
        case .portrait4x5: return String(localized: "4:5 Portrait")
        case .square1x1: return String(localized: "1:1 Square")
        }
    }
}

struct VideoReframeKeyframe: Sendable, Equatable {
    let timeSeconds: Double
    let normalizedCenterX: Double
    let confidence: Double
    let usedFaceDetection: Bool
}

struct VideoReframeCropPoint: Sendable, Equatable {
    let timeSeconds: Double
    let cropX: Int
}

struct VideoReframeTrajectory: Sendable, Equatable {
    let sourceWidth: Int
    let sourceHeight: Int
    let cropWidth: Int
    let cropHeight: Int
    let keyframes: [VideoReframeKeyframe]
    let smoothedCropXPoints: [VideoReframeCropPoint]
}

struct VideoReframeRequest: Sendable, Equatable {
    let inputURL: URL
    let outputDirectory: URL
    let aspectPreset: VideoReframeAspectPreset
    let sampleFPS: Double
    let smoothingWindow: Int
    let deadbandFraction: Double
    let existingFileHandling: ExistingFileHandling

    init(
        inputURL: URL,
        outputDirectory: URL,
        aspectPreset: VideoReframeAspectPreset,
        sampleFPS: Double = 1.5,
        smoothingWindow: Int = 5,
        deadbandFraction: Double = 0.03,
        existingFileHandling: ExistingFileHandling = .createUnique
    ) {
        self.inputURL = inputURL
        self.outputDirectory = outputDirectory
        self.aspectPreset = aspectPreset
        self.sampleFPS = sampleFPS
        self.smoothingWindow = smoothingWindow
        self.deadbandFraction = deadbandFraction
        self.existingFileHandling = existingFileHandling
    }
}

// MARK: - Video Auto-Reframe Engine

enum VideoAutoReframeEngine: Sendable {

    private static let logger = Logger(subsystem: "com.localconvert.app", category: "VideoAutoReframeEngine")
    private static let posixLocale = Locale(identifier: "en_US_POSIX")
    private static let maxSamples = 120
    private static let maxExpressionSegments = 50

    // MARK: - Pure Geometry & Trajectory Helpers

    /// Computes largest even-dimensioned crop rectangle matching `aspectPreset` inside `sourceWidth x sourceHeight`.
    static func computeEvenCropDimensions(
        sourceWidth: Int,
        sourceHeight: Int,
        aspectPreset: VideoReframeAspectPreset
    ) -> (width: Int, height: Int) {
        guard sourceWidth > 0, sourceHeight > 0 else {
            return (2, 2)
        }

        let safeSourceW = max(2, (sourceWidth / 2) * 2)
        let safeSourceH = max(2, (sourceHeight / 2) * 2)

        let targetRatio = Double(aspectPreset.ratioWidth) / Double(aspectPreset.ratioHeight)
        let sourceRatio = Double(safeSourceW) / Double(safeSourceH)

        let rawWidth: Double
        let rawHeight: Double
        if sourceRatio >= targetRatio {
            rawHeight = Double(safeSourceH)
            rawWidth = rawHeight * targetRatio
        } else {
            rawWidth = Double(safeSourceW)
            rawHeight = rawWidth / targetRatio
        }

        let evenWidth = min(safeSourceW, max(2, (Int(floor(rawWidth)) / 2) * 2))
        let evenHeight = min(safeSourceH, max(2, (Int(floor(rawHeight)) / 2) * 2))
        return (width: evenWidth, height: evenHeight)
    }

    /// Applies moving-average smoothing and deadband stabilization to normalized X keyframes and converts to pixel `cropX`.
    static func smoothTrajectory(
        keyframes: [VideoReframeKeyframe],
        sourceWidth: Int,
        cropWidth: Int,
        smoothingWindow: Int,
        deadbandFraction: Double
    ) -> [VideoReframeCropPoint] {
        guard !keyframes.isEmpty else { return [] }

        let sorted = keyframes.sorted { $0.timeSeconds < $1.timeSeconds }
        let maxCropX = max(0, sourceWidth - cropWidth)
        let safeWindow = max(1, smoothingWindow)
        let leftRadius = (safeWindow - 1) / 2
        let rightRadius = safeWindow / 2
        let safeDeadband = max(0.0, deadbandFraction.isFinite ? deadbandFraction : 0.0)

        var averagedCenters: [Double] = []
        averagedCenters.reserveCapacity(sorted.count)

        for index in 0..<sorted.count {
            let lower = max(0, index - leftRadius)
            let upper = min(sorted.count - 1, index + rightRadius)
            var sum = 0.0
            var count = 0
            for cursor in lower...upper {
                let cx = sorted[cursor].normalizedCenterX
                let clamped = cx.isFinite ? min(1.0, max(0.0, cx)) : 0.5
                sum += clamped
                count += 1
            }
            averagedCenters.append(count > 0 ? (sum / Double(count)) : 0.5)
        }

        var stabilizedCenterX = averagedCenters[0]
        var points: [VideoReframeCropPoint] = []
        points.reserveCapacity(sorted.count)

        for index in 0..<sorted.count {
            let candidate = averagedCenters[index]
            if index == 0 || abs(candidate - stabilizedCenterX) >= safeDeadband {
                stabilizedCenterX = candidate
            }
            let rawCropX = Int((stabilizedCenterX * Double(sourceWidth) - Double(cropWidth) / 2.0).rounded())
            let clampedCropX = min(maxCropX, max(0, rawCropX))
            points.append(
                VideoReframeCropPoint(
                    timeSeconds: max(0.0, sorted[index].timeSeconds),
                    cropX: clampedCropX
                )
            )
        }

        return points
    }

    /// Builds a piecewise-linear FFmpeg `crop` `x` expression clamped to `[0, maxCropX]` with decimation to `<= 50` segments.
    static func buildFFmpegCropXExpression(
        points: [VideoReframeCropPoint],
        maxCropX: Int
    ) -> String {
        let clampedMax = max(0, maxCropX)
        guard clampedMax > 0, !points.isEmpty else {
            return "0"
        }

        // Sort, clamp, and collapse non-increasing timestamps so every segment has dt > 0.
        let sorted = points.sorted { $0.timeSeconds < $1.timeSeconds }
        var normalized: [VideoReframeCropPoint] = []
        normalized.reserveCapacity(sorted.count)
        for point in sorted {
            let safeT = point.timeSeconds.isFinite ? max(0.0, point.timeSeconds) : 0.0
            let safeX = min(clampedMax, max(0, point.cropX))
            if let last = normalized.last, safeT <= last.timeSeconds + 0.001 {
                normalized[normalized.count - 1] = VideoReframeCropPoint(timeSeconds: last.timeSeconds, cropX: safeX)
            } else {
                normalized.append(VideoReframeCropPoint(timeSeconds: safeT, cropX: safeX))
            }
        }

        let decimated = decimatePoints(normalized, maxSegments: maxExpressionSegments)
        guard decimated.count > 1 else {
            let onlyX = decimated.first?.cropX ?? 0
            return "\(onlyX)"
        }

        let uniqueXValues = Set(decimated.map(\.cropX))
        if uniqueXValues.count == 1, let constantX = uniqueXValues.first {
            return "\(constantX)"
        }

        var expression = "\(decimated[decimated.count - 1].cropX)"
        for index in stride(from: decimated.count - 2, through: 0, by: -1) {
            let p0 = decimated[index]
            let p1 = decimated[index + 1]
            let dt = max(0.001, p1.timeSeconds - p0.timeSeconds)
            let t0Str = String(format: "%.3f", locale: posixLocale, p0.timeSeconds)
            let t1Str = String(format: "%.3f", locale: posixLocale, p1.timeSeconds)
            let dtStr = String(format: "%.3f", locale: posixLocale, dt)
            let dx = p1.cropX - p0.cropX

            let segmentExpr: String
            if dx == 0 {
                segmentExpr = "\(p0.cropX)"
            } else if dx > 0 {
                segmentExpr = "\(p0.cropX)+\(dx)*(t-\(t0Str))/\(dtStr)"
            } else {
                segmentExpr = "\(p0.cropX)-\(-dx)*(t-\(t0Str))/\(dtStr)"
            }
            expression = "if(lt(t,\(t1Str)),\(segmentExpr),\(expression))"
        }

        if decimated[0].timeSeconds > 0.001 {
            let firstTStr = String(format: "%.3f", locale: posixLocale, decimated[0].timeSeconds)
            expression = "if(lt(t,\(firstTStr)),\(decimated[0].cropX),\(expression))"
        }

        return "clip(\(expression),0,\(clampedMax))"
    }

    // MARK: - Vision Subject Trajectory Analysis

    static func analyzeSubjectTrajectory(
        inputURL: URL,
        aspectPreset: VideoReframeAspectPreset,
        sampleFPS: Double = 1.5,
        smoothingWindow: Int = 5,
        deadbandFraction: Double = 0.03,
        progress: (@Sendable (ConversionProgress) -> Void)? = nil
    ) async throws -> VideoReframeTrajectory {
        try Task.checkCancellation()
        guard FileManager.default.fileExists(atPath: inputURL.path) else {
            throw ConversionError.inputFileNotFound(inputURL)
        }

        let (ffmpeg, ffprobe) = try await VideoToolboxEngine.resolveTools()
        progress?(.determinate(0.06, message: String(localized: "Inspecting video dimensions...")))
        let info = try await MediaProbe.probe(url: inputURL, ffprobePath: ffprobe)
        guard info.hasRealVideo, let videoStream = info.primaryVideoStream else {
            throw ConversionError.invalidInput("'\(inputURL.lastPathComponent)' does not contain a video stream.")
        }

        guard let sourceWidth = videoStream.displayWidth ?? videoStream.width,
              let sourceHeight = videoStream.displayHeight ?? videoStream.height,
              sourceWidth > 0, sourceHeight > 0 else {
            throw ConversionError.invalidInput(
                "Could not determine display dimensions for '\(inputURL.lastPathComponent)'."
            )
        }

        let (cropWidth, cropHeight) = computeEvenCropDimensions(
            sourceWidth: sourceWidth,
            sourceHeight: sourceHeight,
            aspectPreset: aspectPreset
        )

        let duration = max(0.1, info.duration > 0 ? info.duration : (videoStream.duration ?? 0.1))
        let safeFPS = max(0.25, min(10.0, sampleFPS.isFinite ? sampleFPS : 1.5))
        let sampleCount = max(2, min(maxSamples, Int(ceil(duration * safeFPS))))
        let endTime = max(0.0, duration - 0.05)

        let asset = AVURLAsset(url: inputURL)
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 640, height: 640)
        generator.requestedTimeToleranceBefore = CMTime(seconds: 0.15, preferredTimescale: 600)
        generator.requestedTimeToleranceAfter = CMTime(seconds: 0.15, preferredTimescale: 600)

        var keyframes: [VideoReframeKeyframe] = []
        keyframes.reserveCapacity(sampleCount)
        var decodedFrameCount = 0

        for idx in 0..<sampleCount {
            try Task.checkCancellation()
            let t = sampleCount > 1
                ? (Double(idx) * endTime / Double(sampleCount - 1))
                : 0.0
            let cmTime = CMTime(seconds: t, preferredTimescale: 600)

            var sampledImage: CGImage?
            if let generated = try? await generator.image(at: cmTime) {
                sampledImage = generated.image
            } else {
                sampledImage = try? await VideoPreviewService.extractFrame(
                    url: inputURL,
                    atSeconds: t,
                    maxWidth: 640,
                    ffmpegPath: ffmpeg
                )
            }

            if let cgImage = sampledImage {
                decodedFrameCount += 1
                let detection = await Task.detached(priority: .userInitiated) {
                    detectSubjectCenterX(in: cgImage)
                }.value
                keyframes.append(
                    VideoReframeKeyframe(
                        timeSeconds: t,
                        normalizedCenterX: detection.centerX,
                        confidence: detection.confidence,
                        usedFaceDetection: detection.usedFaceDetection
                    )
                )
            } else {
                keyframes.append(
                    VideoReframeKeyframe(
                        timeSeconds: t,
                        normalizedCenterX: 0.5,
                        confidence: 0.0,
                        usedFaceDetection: false
                    )
                )
            }

            let frac = 0.10 + (Double(idx + 1) / Double(sampleCount)) * 0.45
            progress?(.determinate(frac, message: String(localized: "Analyzing subject framing (\(idx + 1)/\(sampleCount))...")))
        }

        guard decodedFrameCount > 0 else {
            throw ConversionError.engineExecutionFailed(
                "Could not decode video frames from '\(inputURL.lastPathComponent)' for framing analysis.",
                underlyingError: nil
            )
        }

        let smoothed = smoothTrajectory(
            keyframes: keyframes,
            sourceWidth: sourceWidth,
            cropWidth: cropWidth,
            smoothingWindow: smoothingWindow,
            deadbandFraction: deadbandFraction
        )

        return VideoReframeTrajectory(
            sourceWidth: sourceWidth,
            sourceHeight: sourceHeight,
            cropWidth: cropWidth,
            cropHeight: cropHeight,
            keyframes: keyframes,
            smoothedCropXPoints: smoothed
        )
    }

    // MARK: - Reframed Video Export

    static func exportReframedVideo(
        _ request: VideoReframeRequest,
        precomputedTrajectory: VideoReframeTrajectory? = nil,
        progress: (@Sendable (ConversionProgress) -> Void)? = nil
    ) async throws -> VideoToolboxOperationResult {
        try Task.checkCancellation()
        guard FileManager.default.fileExists(atPath: request.inputURL.path) else {
            throw ConversionError.inputFileNotFound(request.inputURL)
        }
        try OutputReservationCoordinator.validateWritableDirectory(request.outputDirectory)

        let (ffmpeg, ffprobe) = try await VideoToolboxEngine.resolveTools()
        let info = try await MediaProbe.probe(url: request.inputURL, ffprobePath: ffprobe)
        guard info.hasRealVideo else {
            throw ConversionError.invalidInput("'\(request.inputURL.lastPathComponent)' does not contain a video stream.")
        }

        let trajectory: VideoReframeTrajectory
        if let precomputedTrajectory {
            trajectory = precomputedTrajectory
        } else {
            trajectory = try await analyzeSubjectTrajectory(
                inputURL: request.inputURL,
                aspectPreset: request.aspectPreset,
                sampleFPS: request.sampleFPS,
                smoothingWindow: request.smoothingWindow,
                deadbandFraction: request.deadbandFraction,
                progress: progress
            )
        }

        try Task.checkCancellation()

        let maxCropX = max(0, trajectory.sourceWidth - trajectory.cropWidth)
        let cropY = max(0, (trajectory.sourceHeight - trajectory.cropHeight) / 2)
        let cropXExpr = buildFFmpegCropXExpression(
            points: trajectory.smoothedCropXPoints,
            maxCropX: maxCropX
        )

        let scratchDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("LocalConvert-VTReframe-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: scratchDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: scratchDir) }

        let filterGraph = "crop=w=\(trajectory.cropWidth):h=\(trajectory.cropHeight):x='\(cropXExpr)':y=\(cropY),scale=trunc(iw/2)*2:trunc(ih/2)*2"

        let compressCodecs = await VideoToolboxEngine.availableCompressCodecs()
        let encoders = await VideoToolboxEngine.availableVideoEncoders(ffmpegPath: ffmpeg)
        let prefersHardware = compressCodecs.contains(.h264Hardware)
            && (encoders.isEmpty || encoders.contains("h264_videotoolbox"))
        let primaryEncoder = prefersHardware ? "h264_videotoolbox" : "libx264"

        let tempOut = scratchDir.appendingPathComponent("reframed.mp4")

        func buildArgs(encoder: String) -> [String] {
            var args: [String] = [
                "-y",
                "-i", request.inputURL.path,
                "-vf", filterGraph,
                "-c:v", encoder,
                "-pix_fmt", "yuv420p"
            ]
            if encoder == "h264_videotoolbox" {
                args += ["-q:v", "65"]
            } else {
                args += ["-crf", "20", "-preset", "medium"]
            }
            if info.hasAudio {
                args += ["-c:a", "aac", "-b:a", "192k"]
            } else {
                args += ["-an"]
            }
            args += ["-movflags", "+faststart", tempOut.path]
            return args
        }

        progress?(.determinate(0.62, message: String(localized: "Reframing & encoding video...")))
        do {
            try await VideoToolboxEngine.runFFmpeg(
                ffmpegPath: ffmpeg,
                arguments: buildArgs(encoder: primaryEncoder),
                operationName: "Video auto-reframe export",
                timeout: 600.0
            )
        } catch let err as ConversionError {
            if primaryEncoder == "h264_videotoolbox", encoders.contains("libx264"), case .engineExecutionFailed = err {
                try? FileManager.default.removeItem(at: tempOut)
                progress?(.determinate(0.68, message: String(localized: "Retrying auto-reframe with software H.264...")))
                try await VideoToolboxEngine.runFFmpeg(
                    ffmpegPath: ffmpeg,
                    arguments: buildArgs(encoder: "libx264"),
                    operationName: "Video auto-reframe export",
                    timeout: 600.0
                )
            } else {
                throw err
            }
        }

        try Task.checkCancellation()
        progress?(.determinate(0.90, message: String(localized: "Verifying reframed video...")))

        let outBytes = fileSize(of: tempOut)
        guard outBytes > 0 else {
            throw ConversionError.engineExecutionFailed("Auto-reframe export produced an empty file.", underlyingError: nil)
        }
        let outInfo = try await MediaProbe.probe(url: tempOut, ffprobePath: ffprobe)
        guard outInfo.hasRealVideo,
              let outStream = outInfo.primaryVideoStream,
              let outW = outStream.displayWidth ?? outStream.width,
              let outH = outStream.displayHeight ?? outStream.height,
              outW > 0, outH > 0,
              outW % 2 == 0, outH % 2 == 0 else {
            throw ConversionError.engineExecutionFailed("Auto-reframe output validation failed.", underlyingError: nil)
        }

        let ratioTag = "\(request.aspectPreset.ratioWidth)x\(request.aspectPreset.ratioHeight)"
        let baseName = "\(FileFormat.baseNameByStrippingExtension(from: request.inputURL))_reframed_\(ratioTag)"
        let finalURL = try OutputReservationCoordinator.reserveUniqueOutputURL(
            directory: request.outputDirectory,
            baseName: baseName,
            extension: "mp4",
            sourceURL: request.inputURL,
            policy: request.existingFileHandling
        )
        defer { OutputReservationCoordinator.releaseReservedOutputURL(finalURL) }

        let committedURL = try OutputReservationCoordinator.moveOrReplaceTempFile(
            tempOut,
            to: finalURL,
            policy: request.existingFileHandling
        )
        progress?(.determinate(1.0, message: String(localized: "Auto-Reframe Complete")))

        return VideoToolboxOperationResult(
            primaryOutputURL: committedURL,
            additionalOutputURLs: [],
            summary: String(localized: "Reframed to \(outW)×\(outH) (\(request.aspectPreset.rawValue)) in \(committedURL.lastPathComponent)"),
            outputBytes: fileSize(of: committedURL)
        )
    }

    // MARK: - Private Vision & Helper Methods

    private nonisolated static func detectSubjectCenterX(
        in cgImage: CGImage
    ) -> (centerX: Double, confidence: Double, usedFaceDetection: Bool) {
        let faceRequest = VNDetectFaceRectanglesRequest()
        let faceHandler = VNImageRequestHandler(cgImage: cgImage, options: [:])
        try? faceHandler.perform([faceRequest])

        if let faces = faceRequest.results,
           let primaryFace = faces.max(by: {
               ($0.boundingBox.width * $0.boundingBox.height) < ($1.boundingBox.width * $1.boundingBox.height)
           }) {
            let centerX = min(1.0, max(0.0, Double(primaryFace.boundingBox.midX)))
            return (centerX, Double(primaryFace.confidence), true)
        }

        let saliencyRequest = VNGenerateAttentionBasedSaliencyImageRequest()
        let saliencyHandler = VNImageRequestHandler(cgImage: cgImage, options: [:])
        try? saliencyHandler.perform([saliencyRequest])

        if let observation = saliencyRequest.results?.first {
            if let objects = observation.salientObjects, !objects.isEmpty {
                var weightedX = 0.0
                var totalWeight = 0.0
                for obj in objects {
                    let area = Double(max(0.0001, obj.boundingBox.width * obj.boundingBox.height))
                    let conf = Double(max(0.1, obj.confidence))
                    let weight = area * conf
                    weightedX += Double(obj.boundingBox.midX) * weight
                    totalWeight += weight
                }
                if totalWeight > 0 {
                    let centerX = min(1.0, max(0.0, weightedX / totalWeight))
                    return (centerX, Double(observation.confidence), false)
                }
            }

            if let heatmapCenterX = saliencyHeatmapCenterX(from: observation.pixelBuffer) {
                return (heatmapCenterX, Double(observation.confidence), false)
            }
        }

        return (0.5, 0.0, false)
    }

    private nonisolated static func saliencyHeatmapCenterX(from pixelBuffer: CVPixelBuffer) -> Double? {
        CVPixelBufferLockBaseAddress(pixelBuffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, .readOnly) }

        let width = CVPixelBufferGetWidth(pixelBuffer)
        let height = CVPixelBufferGetHeight(pixelBuffer)
        guard width > 0, height > 0, let baseAddress = CVPixelBufferGetBaseAddress(pixelBuffer) else {
            return nil
        }

        let bytesPerRow = CVPixelBufferGetBytesPerRow(pixelBuffer)
        let pixelFormat = CVPixelBufferGetPixelFormatType(pixelBuffer)

        var weightedX = 0.0
        var totalWeight = 0.0

        if pixelFormat == kCVPixelFormatType_OneComponent32Float {
            for y in 0..<height {
                let rowPtr = baseAddress.advanced(by: y * bytesPerRow).assumingMemoryBound(to: Float32.self)
                for x in 0..<width {
                    let value = Double(rowPtr[x])
                    if value.isFinite && value > 0.05 {
                        let normX = (Double(x) + 0.5) / Double(width)
                        weightedX += normX * value
                        totalWeight += value
                    }
                }
            }
        } else if pixelFormat == kCVPixelFormatType_OneComponent8 {
            for y in 0..<height {
                let rowPtr = baseAddress.advanced(by: y * bytesPerRow).assumingMemoryBound(to: UInt8.self)
                for x in 0..<width {
                    let value = Double(rowPtr[x]) / 255.0
                    if value > 0.05 {
                        let normX = (Double(x) + 0.5) / Double(width)
                        weightedX += normX * value
                        totalWeight += value
                    }
                }
            }
        }

        guard totalWeight > 0 else { return nil }
        return min(1.0, max(0.0, weightedX / totalWeight))
    }

    private static func decimatePoints(
        _ points: [VideoReframeCropPoint],
        maxSegments: Int
    ) -> [VideoReframeCropPoint] {
        let maxPoints = max(2, maxSegments + 1)
        guard points.count > maxPoints else { return points }

        var sampled: [VideoReframeCropPoint] = []
        sampled.reserveCapacity(maxPoints)
        let lastIndex = points.count - 1
        var previousSelectedIndex = -1

        for slot in 0..<maxPoints {
            let rawIndex = Int(round(Double(slot) * Double(lastIndex) / Double(maxPoints - 1)))
            let clampedIndex = min(lastIndex, max(0, rawIndex))
            if clampedIndex != previousSelectedIndex {
                sampled.append(points[clampedIndex])
                previousSelectedIndex = clampedIndex
            }
        }

        if let lastSampled = sampled.last, let trueLast = points.last, lastSampled != trueLast {
            if lastSampled.timeSeconds < trueLast.timeSeconds {
                sampled.append(trueLast)
            } else {
                sampled[sampled.count - 1] = trueLast
            }
        }
        return sampled
    }

    private static func fileSize(of url: URL) -> Int64 {
        (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int64) ?? 0
    }
}
