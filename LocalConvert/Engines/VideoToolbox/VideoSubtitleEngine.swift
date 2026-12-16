import Foundation
import CoreGraphics
import CoreText
import ImageIO
import UniformTypeIdentifiers
import os.log

// MARK: - Video Subtitle Engine

enum VideoSubtitleEngine: Sendable {

    private static let logger = Logger(subsystem: "com.localconvert.app", category: "VideoSubtitleEngine")

    // MARK: - Timestamp Formatting & Parsing

    /// Formats seconds as SubRip timestamp `HH:MM:SS,mmm`.
    static func formatSRTTimestamp(_ seconds: TimeInterval) -> String {
        formatTimestamp(seconds, millisecondSeparator: ",")
    }

    /// Formats seconds as WebVTT timestamp `HH:MM:SS.mmm`.
    static func formatVTTTimestamp(_ seconds: TimeInterval) -> String {
        formatTimestamp(seconds, millisecondSeparator: ".")
    }

    private static func formatTimestamp(_ seconds: TimeInterval, millisecondSeparator: String) -> String {
        let clamped = (seconds.isFinite && seconds > 0) ? seconds : 0
        let totalMillis = Int64((clamped * 1000.0).rounded())
        let millis = totalMillis % 1000
        let totalSecs = totalMillis / 1000
        let secs = totalSecs % 60
        let mins = (totalSecs / 60) % 60
        let hours = totalSecs / 3600
        return String(format: "%02lld:%02lld:%02lld%@%03lld", hours, mins, secs, millisecondSeparator, millis)
    }

    static func parseTimestamp(_ raw: String) -> Double? {
        let trimmed = raw
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .split(whereSeparator: \.isWhitespace)
            .first
            .map(String.init) ?? ""
        guard !trimmed.isEmpty else { return nil }

        let normalized = trimmed.replacingOccurrences(of: ",", with: ".")
        let secParts = normalized.split(separator: ":", omittingEmptySubsequences: false)
        guard secParts.count == 2 || secParts.count == 3 else { return nil }

        let hours: Double
        let minsStr: Substring
        let secsStr: Substring
        if secParts.count == 3 {
            guard let h = Double(secParts[0]), h >= 0 else { return nil }
            hours = h
            minsStr = secParts[1]
            secsStr = secParts[2]
        } else {
            hours = 0
            minsStr = secParts[0]
            secsStr = secParts[1]
        }

        guard let mins = Double(minsStr), mins >= 0,
              let secs = Double(secsStr), secs >= 0 else {
            return nil
        }
        return hours * 3600.0 + mins * 60.0 + secs
    }

    // MARK: - SRT & WebVTT Serialization

    static func serializeSRT(cues: [VideoSubtitleCue]) -> String {
        let validCues = normalizedCues(cues)
        guard !validCues.isEmpty else { return "" }
        let blocks = validCues.enumerated().map { idx, cue in
            """
            \(idx + 1)
            \(formatSRTTimestamp(cue.startSeconds)) --> \(formatSRTTimestamp(cue.endSeconds))
            \(cue.text)
            """
        }
        return blocks.joined(separator: "\n\n") + "\n"
    }

    static func serializeVTT(cues: [VideoSubtitleCue]) -> String {
        let validCues = normalizedCues(cues)
        guard !validCues.isEmpty else { return "WEBVTT\n\n" }
        let blocks = validCues.map { cue in
            """
            \(formatVTTTimestamp(cue.startSeconds)) --> \(formatVTTTimestamp(cue.endSeconds))
            \(cue.text)
            """
        }
        return "WEBVTT\n\n" + blocks.joined(separator: "\n\n") + "\n"
    }

    static func parseSRT(_ content: String) -> [VideoSubtitleCue] {
        parseTimedSubtitleBlocks(content)
    }

    static func parseVTT(_ content: String) -> [VideoSubtitleCue] {
        parseTimedSubtitleBlocks(content)
    }

    private static func parseTimedSubtitleBlocks(_ content: String) -> [VideoSubtitleCue] {
        let normalized = content
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        let blocks = normalized.components(separatedBy: "\n\n")
        var result: [VideoSubtitleCue] = []

        for block in blocks {
            let lines = block
                .split(separator: "\n", omittingEmptySubsequences: false)
                .map { String($0).trimmingCharacters(in: .newlines) }
                .filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
            guard !lines.isEmpty else { continue }
            if lines.count == 1 && lines[0].uppercased().hasPrefix("WEBVTT") { continue }

            guard let arrowIndex = lines.firstIndex(where: { $0.contains("-->") }) else { continue }
            let timingLine = lines[arrowIndex]
            let parts = timingLine.components(separatedBy: "-->")
            guard parts.count >= 2,
                  let start = parseTimestamp(parts[0]),
                  let end = parseTimestamp(parts[1]) else {
                continue
            }

            let textLines = lines[(arrowIndex + 1)...]
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty }
            let text = textLines.joined(separator: "\n")
            guard !text.isEmpty else { continue }
            result.append(VideoSubtitleCue(startSeconds: start, endSeconds: max(start + 0.05, end), text: text))
        }
        return result
    }

    private static func normalizedCues(_ cues: [VideoSubtitleCue]) -> [VideoSubtitleCue] {
        cues
            .sorted { $0.startSeconds < $1.startSeconds }
            .compactMap { cue in
                let trimmed = cue.text
                    .replacingOccurrences(of: "\r\n", with: "\n")
                    .replacingOccurrences(of: "\r", with: "\n")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty else { return nil }
                let safeStart = max(0, cue.startSeconds)
                let safeEnd = max(safeStart + 0.1, cue.endSeconds)
                return VideoSubtitleCue(id: cue.id, startSeconds: safeStart, endSeconds: safeEnd, text: trimmed)
            }
    }

    // MARK: - Availability & Offline Generation (Reuses OfflineSpeechTranscriptionEngine)

    static func transcriptionAvailability(
        for localeIdentifier: String,
        engine: OfflineSpeechTranscriptionEngine = .shared
    ) -> (available: Bool, authorizationDenied: Bool, message: String?) {
        let choices = engine.supportedLocaleChoices()
        guard !choices.isEmpty else {
            return (
                false,
                false,
                String(localized: "No on-device speech recognition locales are currently installed on this Mac.")
            )
        }
        guard let selected = choices.first(where: { $0.identifier == localeIdentifier }) ?? choices.first else {
            return (false, false, String(localized: "Selected speech recognition language is unavailable offline."))
        }
        if !selected.supportsOnDeviceRecognition {
            return (
                false,
                false,
                String(localized: "Offline dictation model for '\(selected.displayName)' is not downloaded yet. Enable offline Dictation in macOS Keyboard Settings to transcribe locally.")
            )
        }
        return (true, false, nil)
    }

    static func generateSubtitlesOffline(
        from videoURL: URL,
        localeIdentifier: String,
        engine: OfflineSpeechTranscriptionEngine = .shared,
        progress: @escaping @Sendable (ConversionProgress) -> Void = { _ in }
    ) async throws -> [VideoSubtitleCue] {
        try Task.checkCancellation()
        let scratchDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("LocalConvert-VTSpeech-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: scratchDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: scratchDir) }

        let result = try await engine.transcribe(
            inputURL: videoURL,
            to: .srt,
            outputDirectory: scratchDir,
            localeIdentifier: localeIdentifier,
            existingFileHandling: .createUnique,
            progress: progress
        )

        let cues = OfflineSpeechTranscriptionEngine.buildSubRipCues(from: result.segments)
        return cues.map {
            VideoSubtitleCue(startSeconds: $0.startTime, endSeconds: $0.endTime, text: $0.text)
        }
    }

    // MARK: - Subtitle Export (.srt / .vtt / Soft-Mux / Burn-In)

    static func exportSubtitles(
        _ request: VideoSubtitleExportRequest,
        progress: @escaping @Sendable (ConversionProgress) -> Void = { _ in }
    ) async throws -> VideoToolboxOperationResult {
        try Task.checkCancellation()
        let cues = normalizedCues(request.cues)
        guard !cues.isEmpty else {
            throw ConversionError.invalidInput("Generate, import, or add at least one subtitle cue before exporting.")
        }
        try OutputReservationCoordinator.validateWritableDirectory(request.outputDirectory)

        let scratchDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("LocalConvert-VTSubExport-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: scratchDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: scratchDir) }

        let baseSrc = request.videoURL.map { FileFormat.baseNameByStrippingExtension(from: $0) } ?? "subtitles"

        switch request.mode {
        case .srt:
            let content = serializeSRT(cues: cues)
            guard let data = content.data(using: .utf8) else {
                throw ConversionError.engineExecutionFailed("Failed to encode SRT as UTF-8.", underlyingError: nil)
            }
            let tempFile = scratchDir.appendingPathComponent("subtitles.srt")
            try data.write(to: tempFile, options: .atomic)
            let finalURL = try OutputReservationCoordinator.finalizeOutputFile(
                from: tempFile,
                directory: request.outputDirectory,
                baseName: baseSrc,
                extension: "srt",
                sourceURL: request.videoURL,
                policy: request.existingFileHandling
            )
            progress(.determinate(1.0, message: String(localized: "SRT Exported")))
            return VideoToolboxOperationResult(
                primaryOutputURL: finalURL,
                additionalOutputURLs: [],
                summary: String(localized: "Saved subtitles to \(finalURL.lastPathComponent)"),
                outputBytes: fileSize(of: finalURL)
            )

        case .vtt:
            let content = serializeVTT(cues: cues)
            guard let data = content.data(using: .utf8) else {
                throw ConversionError.engineExecutionFailed("Failed to encode WebVTT as UTF-8.", underlyingError: nil)
            }
            let tempFile = scratchDir.appendingPathComponent("subtitles.vtt")
            try data.write(to: tempFile, options: .atomic)
            let finalURL = try OutputReservationCoordinator.finalizeOutputFile(
                from: tempFile,
                directory: request.outputDirectory,
                baseName: baseSrc,
                extension: "vtt",
                sourceURL: request.videoURL,
                policy: request.existingFileHandling
            )
            progress(.determinate(1.0, message: String(localized: "WebVTT Exported")))
            return VideoToolboxOperationResult(
                primaryOutputURL: finalURL,
                additionalOutputURLs: [],
                summary: String(localized: "Saved subtitles to \(finalURL.lastPathComponent)"),
                outputBytes: fileSize(of: finalURL)
            )

        case .softMux:
            guard let videoURL = request.videoURL, FileManager.default.fileExists(atPath: videoURL.path) else {
                throw ConversionError.invalidInput("Load a video file before muxing subtitle tracks.")
            }
            let (ffmpeg, ffprobe) = try await VideoToolboxEngine.resolveTools()
            let srtTemp = scratchDir.appendingPathComponent("mux.srt")
            try serializeSRT(cues: cues).write(to: srtTemp, atomically: true, encoding: .utf8)

            let srcExt = videoURL.pathExtension.lowercased()
            let outExt: String
            let subCodec: String
            if srcExt == "mkv" {
                outExt = "mkv"
                subCodec = "srt"
            } else if srcExt == "mov" {
                outExt = "mov"
                subCodec = "mov_text"
            } else {
                outExt = "mp4"
                subCodec = "mov_text"
            }

            let tempVideo = scratchDir.appendingPathComponent("softmuxed.\(outExt)")
            progress(.determinate(0.45, message: String(localized: "Muxing lossless subtitle stream...")))
            try await VideoToolboxEngine.runFFmpeg(
                ffmpegPath: ffmpeg,
                arguments: [
                    "-y",
                    "-i", videoURL.path,
                    "-i", srtTemp.path,
                    "-map", "0:v:0",
                    "-map", "0:a?",
                    "-map", "1:0",
                    "-c:v", "copy",
                    "-c:a", "copy",
                    "-c:s", subCodec,
                    tempVideo.path
                ],
                operationName: "Soft-mux subtitle export"
            )

            let probed = try await MediaProbe.probe(url: tempVideo, ffprobePath: ffprobe)
            guard probed.hasSubtitles else {
                throw ConversionError.engineExecutionFailed("Muxed output did not preserve the subtitle stream.", underlyingError: nil)
            }

            let finalURL = try OutputReservationCoordinator.finalizeOutputFile(
                from: tempVideo,
                directory: request.outputDirectory,
                baseName: "\(baseSrc)_subtitled",
                extension: outExt,
                sourceURL: videoURL,
                policy: request.existingFileHandling
            )
            progress(.determinate(1.0, message: String(localized: "Soft-Mux Export Complete")))
            return VideoToolboxOperationResult(
                primaryOutputURL: finalURL,
                additionalOutputURLs: [],
                summary: String(localized: "Soft-muxed subtitles into \(finalURL.lastPathComponent)"),
                outputBytes: fileSize(of: finalURL)
            )

        case .burnIn:
            guard let videoURL = request.videoURL, FileManager.default.fileExists(atPath: videoURL.path) else {
                throw ConversionError.invalidInput("Load a video file before burning subtitles.")
            }
            let (ffmpeg, ffprobe) = try await VideoToolboxEngine.resolveTools()
            let info = try await MediaProbe.probe(url: videoURL, ffprobePath: ffprobe)
            guard let videoStream = info.primaryVideoStream,
                  let displayW = videoStream.displayWidth ?? videoStream.width,
                  let displayH = videoStream.displayHeight ?? videoStream.height,
                  displayW > 0, displayH > 0 else {
                throw ConversionError.invalidInput("'\(videoURL.lastPathComponent)' does not have valid video dimensions.")
            }

            let evenW = MediaStreamInfo.evenDimension(displayW)
            let evenH = MediaStreamInfo.evenDimension(displayH)

            progress(.determinate(0.25, message: String(localized: "Rendering subtitle overlays...")))
            let concatURL = try prepareStyledOverlayConcatFile(
                cues: cues,
                videoWidth: evenW,
                videoHeight: evenH,
                fontSizePreset: request.fontSize,
                visualStyle: request.visualStyle,
                in: scratchDir
            )

            let encoders = await VideoToolboxEngine.availableVideoEncoders(ffmpegPath: ffmpeg)
            let vEnc = encoders.contains("h264_videotoolbox") ? "h264_videotoolbox" : "libx264"
            let overlayY = request.position == .top ? "0" : "H-h"
            let tempVideo = scratchDir.appendingPathComponent("burned_in.mp4")

            var args: [String] = [
                "-y",
                "-i", videoURL.path,
                "-f", "concat", "-safe", "0", "-i", concatURL.path,
                "-filter_complex", "[0:v]scale=\(evenW):\(evenH)[base];[base][1:v]overlay=(W-w)/2:\(overlayY):shortest=1:eof_action=pass,format=yuv420p[vout]",
                "-map", "[vout]",
                "-c:v", vEnc,
                "-b:v", "6000k"
            ]
            if info.hasAudio {
                args += ["-map", "0:a:0", "-c:a", "copy"]
            } else {
                args += ["-an"]
            }
            args += ["-movflags", "+faststart", tempVideo.path]

            progress(.determinate(0.55, message: String(localized: "Burning subtitles into video...")))
            try await VideoToolboxEngine.runFFmpeg(ffmpegPath: ffmpeg, arguments: args, operationName: "Burn-in subtitle export")

            let probed = try await MediaProbe.probe(url: tempVideo, ffprobePath: ffprobe)
            guard probed.hasRealVideo else {
                throw ConversionError.engineExecutionFailed("Burned-in video validation failed.", underlyingError: nil)
            }

            let finalURL = try OutputReservationCoordinator.finalizeOutputFile(
                from: tempVideo,
                directory: request.outputDirectory,
                baseName: "\(baseSrc)_burned_subs",
                extension: "mp4",
                sourceURL: videoURL,
                policy: request.existingFileHandling
            )
            progress(.determinate(1.0, message: String(localized: "Burn-In Complete")))
            return VideoToolboxOperationResult(
                primaryOutputURL: finalURL,
                additionalOutputURLs: [],
                summary: String(localized: "Burned subtitles into \(finalURL.lastPathComponent)"),
                outputBytes: fileSize(of: finalURL)
            )
        }
    }

    // MARK: - CoreGraphics / CoreText Burn-In Overlay Stream

    private static func prepareStyledOverlayConcatFile(
        cues: [VideoSubtitleCue],
        videoWidth: Int,
        videoHeight: Int,
        fontSizePreset: VideoSubtitleFontSize,
        visualStyle: VideoSubtitleVisualStyle,
        in tempRoot: URL
    ) throws -> URL {
        let safeW = MediaStreamInfo.evenDimension(videoWidth)
        let evenH = MediaStreamInfo.evenDimension(videoHeight)
        let scaledStrip = Int((Double(evenH) * fontSizePreset.stripHeightRatio / 2.0).rounded()) * 2
        let stripH = MediaStreamInfo.evenDimension(min(evenH, max(min(56, evenH), scaledStrip)))

        let blankURL = tempRoot.appendingPathComponent("vt_sub_blank.png")
        try writeOverlayPNG(text: nil, width: safeW, height: stripH, visualStyle: visualStyle, to: blankURL)

        func concatPath(_ url: URL) -> String {
            url.path.replacingOccurrences(of: "'", with: "'\\''")
        }

        var lines: [String] = ["ffconcat version 1.0"]
        var cursor = 0.0

        for (index, cue) in cues.sorted(by: { $0.startSeconds < $1.startSeconds }).enumerated() {
            let effectiveStart = max(cursor, cue.startSeconds)
            if effectiveStart > cursor + 0.01 {
                lines.append("file '\(concatPath(blankURL))'")
                lines.append(String(format: "duration %.3f", effectiveStart - cursor))
            }
            let cueDur = max(0.05, cue.endSeconds - effectiveStart)
            let cueURL = tempRoot.appendingPathComponent("vt_sub_cue_\(index).png")
            try writeOverlayPNG(text: cue.text, width: safeW, height: stripH, visualStyle: visualStyle, to: cueURL)
            lines.append("file '\(concatPath(cueURL))'")
            lines.append(String(format: "duration %.3f", cueDur))
            cursor = effectiveStart + cueDur
        }

        lines.append("file '\(concatPath(blankURL))'")
        lines.append("duration 0.100")
        lines.append("file '\(concatPath(blankURL))'")

        let concatURL = tempRoot.appendingPathComponent("vt_subs_concat.txt")
        try (lines.joined(separator: "\n") + "\n").write(to: concatURL, atomically: true, encoding: .utf8)
        return concatURL
    }

    private static func writeOverlayPNG(
        text: String?,
        width: Int,
        height: Int,
        visualStyle: VideoSubtitleVisualStyle,
        to url: URL
    ) throws {
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard let context = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            throw ConversionError.engineExecutionFailed("Failed to allocate subtitle overlay graphics context.", underlyingError: nil)
        }
        context.clear(CGRect(x: 0, y: 0, width: width, height: height))

        if let text, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, width >= 4, height >= 4 {
            let horizontalMargin = min(16.0, max(2.0, CGFloat(width) * 0.1))
            let verticalMargin = min(8.0, max(1.0, CGFloat(height) * 0.1))
            let availW = max(1.0, CGFloat(width) - horizontalMargin)
            let availH = max(1.0, CGFloat(height) - verticalMargin)

            let maxFontForStrip = max(8.0, availH * 0.75)
            let fontSize = CGFloat(min(maxFontForStrip, max(14.0, min(44.0, Double(height) * 0.22))))
            let font = CTFontCreateWithName("HelveticaNeue-Bold" as CFString, fontSize, nil)
            let alignment = CTTextAlignment.center
            let paragraphStyle: CTParagraphStyle = withUnsafeBytes(of: alignment) { rawBuf in
                var alignSetting = CTParagraphStyleSetting(
                    spec: .alignment,
                    valueSize: MemoryLayout<CTTextAlignment>.size,
                    value: rawBuf.baseAddress!
                )
                return CTParagraphStyleCreate(&alignSetting, 1)
            }

            var attrs: [CFString: Any] = [
                kCTFontAttributeName: font,
                kCTForegroundColorAttributeName: CGColor(red: 1, green: 1, blue: 1, alpha: 1),
                kCTParagraphStyleAttributeName: paragraphStyle
            ]
            if visualStyle == .outline {
                attrs[kCTStrokeColorAttributeName] = CGColor(red: 0, green: 0, blue: 0, alpha: 1)
                attrs[kCTStrokeWidthAttributeName] = NSNumber(value: -3.5)
            }

            guard let attrString = CFAttributedStringCreate(kCFAllocatorDefault, text as CFString, attrs as CFDictionary) else {
                throw ConversionError.engineExecutionFailed("Failed to construct subtitle attributed string.", underlyingError: nil)
            }
            let framesetter = CTFramesetterCreateWithAttributedString(attrString)
            let maxTextWidth = max(1.0, availW - min(16.0, availW * 0.2))
            let maxTextHeight = max(1.0, availH - min(8.0, availH * 0.2))
            let measuredSize = CTFramesetterSuggestFrameSizeWithConstraints(
                framesetter,
                CFRange(location: 0, length: CFAttributedStringGetLength(attrString)),
                nil,
                CGSize(width: maxTextWidth, height: maxTextHeight),
                nil
            )

            let padX = min(13.0, max(1.0, (availW - min(availW, ceil(measuredSize.width))) / 2.0))
            let padY = min(6.0, max(1.0, (availH - min(availH, ceil(measuredSize.height))) / 2.0))
            let boxW = max(1.0, min(availW, ceil(measuredSize.width) + padX * 2.0))
            let boxH = max(1.0, min(availH, ceil(measuredSize.height) + padY * 2.0))
            let boxX = max(0.0, (CGFloat(width) - boxW) / 2.0)
            let boxY = max(0.0, min(10.0, (CGFloat(height) - boxH) / 2.0))
            let bgRect = CGRect(x: boxX, y: boxY, width: boxW, height: boxH)

            if visualStyle == .backdropBox {
                let corner = min(8.0, min(boxW, boxH) / 4.0)
                let bgPath = CGPath(roundedRect: bgRect, cornerWidth: corner, cornerHeight: corner, transform: nil)
                context.setFillColor(CGColor(red: 0, green: 0, blue: 0, alpha: 0.74))
                context.addPath(bgPath)
                context.fillPath()
            } else if visualStyle == .minimal {
                context.setShadow(offset: CGSize(width: 0, height: -1.5), blur: 3.0, color: CGColor(red: 0, green: 0, blue: 0, alpha: 0.85))
            }

            let insetX = min(10.0, max(0.0, (bgRect.width - 1.0) / 2.0))
            let insetY = min(5.0, max(0.0, (bgRect.height - 1.0) / 2.0))
            let textRect = bgRect.insetBy(dx: insetX, dy: insetY)
            if textRect.width > 0, textRect.height > 0 {
                let textPath = CGPath(rect: textRect, transform: nil)
                let frame = CTFramesetterCreateFrame(
                    framesetter,
                    CFRange(location: 0, length: CFAttributedStringGetLength(attrString)),
                    textPath,
                    nil
                )
                CTFrameDraw(frame, context)
            }
        }

        guard let cgImage = context.makeImage(),
              let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else {
            throw ConversionError.engineExecutionFailed("Failed to encode subtitle overlay PNG.", underlyingError: nil)
        }
        CGImageDestinationAddImage(destination, cgImage, nil)
        guard CGImageDestinationFinalize(destination) else {
            throw ConversionError.engineExecutionFailed("Failed to finalize subtitle overlay PNG.", underlyingError: nil)
        }
    }

    private static func fileSize(of url: URL) -> Int64 {
        (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int64) ?? 0
    }
}
