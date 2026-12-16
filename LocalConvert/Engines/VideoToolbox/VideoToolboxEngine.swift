import Foundation
import AppKit
import CoreGraphics
import CoreText
import ImageIO
import UniformTypeIdentifiers
import os.log

// MARK: - Video Toolbox Engine

enum VideoToolboxEngine: Sendable {

    private static let logger = Logger(subsystem: "com.localconvert.app", category: "VideoToolboxEngine")
    private static let maxAnimatedWebPFrames = 300
    private static let maxBurstFrames = 60

    // MARK: - FFmpeg / Encoder Discovery

    static func resolveTools() async throws -> (ffmpeg: String, ffprobe: String) {
        let provider = BundledFFmpegProvider(fallbackToSystem: BundledBinarySecurityPolicy.allowsSystemFallback)
        guard let ffmpeg = await provider.findFFmpegPath(),
              let ffprobe = await provider.findFFprobePath() else {
            throw ConversionError.engineNotAvailable("Bundled FFmpeg and ffprobe are required for Video Toolbox operations.")
        }
        return (ffmpeg, ffprobe)
    }

    static func availableVideoEncoders(ffmpegPath: String? = nil) async -> Set<String> {
        let resolvedFFmpeg: String
        if let ffmpegPath {
            resolvedFFmpeg = ffmpegPath
        } else {
            let provider = BundledFFmpegProvider(fallbackToSystem: BundledBinarySecurityPolicy.allowsSystemFallback)
            guard let found = await provider.findFFmpegPath() else {
                return []
            }
            resolvedFFmpeg = found
        }

        let process = Process()
        process.executableURL = URL(fileURLWithPath: resolvedFFmpeg)
        process.arguments = ["-hide_banner", "-encoders"]

        guard let output = try? await AsyncProcessRunner.run(process, stdin: .nullDevice, timeout: 15.0),
              output.terminationStatus == 0,
              let text = String(data: output.stdout, encoding: .utf8) else {
            return []
        }

        var encoders = Set<String>()
        for line in text.split(separator: "\n") {
            let parts = line.trimmingCharacters(in: .whitespaces).split(whereSeparator: \.isWhitespace)
            if parts.count >= 2 && parts[0].hasPrefix("V") {
                encoders.insert(String(parts[1]))
            }
        }
        return encoders
    }

    static func availableCompressCodecs() async -> [VideoCompressCodec] {
        let encoders = await availableVideoEncoders()
        let filtered = VideoCompressCodec.allCases.filter { codec in
            codec.requiredFFmpegEncoderNames.contains { encoders.contains($0) }
        }
        return filtered.isEmpty ? [.hevcHardware, .h264Hardware] : filtered
    }

    // MARK: - Bitrate Calculation

    /// Computes a conservative video bitrate budget (kbps) so total output approaches `targetSizeMB`
    /// after accounting for audio stream overhead and ~3% MP4 container mux overhead.
    static func computeTargetVideoBitrateKbps(
        targetSizeMB: Double,
        durationSeconds: Double,
        audioBitrateKbps: Int = 128
    ) -> Int {
        let safeDuration = max(0.5, durationSeconds)
        let safeMB = max(0.5, targetSizeMB)
        let usableBits = safeMB * 8.0 * 1_000.0 * 1_000.0 * 0.97
        let totalKbps = usableBits / safeDuration / 1_000.0
        let audioBudget = Double(max(0, audioBitrateKbps))
        return max(150, Int((totalKbps - audioBudget).rounded()))
    }

    // MARK: - 1. Hardware-Accelerated Compression

    static func compressVideo(
        _ request: VideoCompressRequest,
        progress: @escaping @Sendable (ConversionProgress) -> Void = { _ in }
    ) async throws -> VideoToolboxOperationResult {
        try Task.checkCancellation()
        guard FileManager.default.fileExists(atPath: request.inputURL.path) else {
            throw ConversionError.inputFileNotFound(request.inputURL)
        }
        try OutputReservationCoordinator.validateWritableDirectory(request.outputDirectory)

        let (ffmpeg, ffprobe) = try await resolveTools()
        progress(.determinate(0.10, message: String(localized: "Inspecting video stream...")))
        let info = try await MediaProbe.probe(url: request.inputURL, ffprobePath: ffprobe)
        guard info.hasRealVideo else {
            throw ConversionError.invalidInput("'\(request.inputURL.lastPathComponent)' does not contain a video stream.")
        }

        let encoders = await availableVideoEncoders(ffmpegPath: ffmpeg)
        let selectedEncoder: String
        if let match = request.codec.requiredFFmpegEncoderNames.first(where: { encoders.contains($0) }) {
            selectedEncoder = match
        } else if encoders.contains("h264_videotoolbox") {
            selectedEncoder = "h264_videotoolbox"
        } else if encoders.contains("libx264") {
            selectedEncoder = "libx264"
        } else {
            throw ConversionError.engineNotAvailable("No supported hardware or software video encoder is available.")
        }

        let scratchDir = makeScratchDirectory(prefix: "LocalConvert-VTCompress")
        try FileManager.default.createDirectory(at: scratchDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: scratchDir) }

        let tempOut = scratchDir.appendingPathComponent("compressed.mp4")
        var args: [String] = ["-y", "-i", request.inputURL.path]

        let videoStream = info.primaryVideoStream
        let displayW = videoStream?.displayWidth ?? videoStream?.width
        let displayH = videoStream?.displayHeight ?? videoStream?.height

        if let maxH = request.resolution.maxHeight,
           let srcH = displayH,
           srcH > maxH {
            let evenMaxH = MediaStreamInfo.evenDimension(maxH)
            args += ["-vf", "scale=-2:\(evenMaxH),format=yuv420p"]
        } else if let displayW, let displayH, (displayW % 2 != 0 || displayH % 2 != 0) {
            let evenW = MediaStreamInfo.evenDimension(displayW)
            let evenH = MediaStreamInfo.evenDimension(displayH)
            args += ["-vf", "scale=\(evenW):\(evenH),format=yuv420p"]
        }

        args += ["-c:v", selectedEncoder]
        if selectedEncoder == "hevc_videotoolbox" {
            args += ["-tag:v", "hvc1"]
        }

        switch request.rateMode {
        case .targetSizeMB:
            let effectiveAudioKbps = info.hasAudio ? max(64, request.audioBitrateKbps) : 0
            let videoKbps = computeTargetVideoBitrateKbps(
                targetSizeMB: request.targetSizeMB,
                durationSeconds: info.duration,
                audioBitrateKbps: effectiveAudioKbps
            )
            args += ["-b:v", "\(videoKbps)k", "-maxrate", "\(Int(Double(videoKbps) * 1.35))k", "-bufsize", "\(videoKbps * 2)k"]
        case .quality:
            if selectedEncoder.contains("videotoolbox") {
                let vtQuality = max(15, min(95, request.qualityPercent))
                args += ["-q:v", "\(vtQuality)"]
            } else if selectedEncoder == "libsvtav1" {
                let crf = max(18, min(50, Int((100 - request.qualityPercent) / 2 + 16)))
                args += ["-crf", "\(crf)"]
            } else {
                let crf = max(14, min(36, Int((100 - request.qualityPercent) / 3 + 14)))
                args += ["-crf", "\(crf)"]
            }
        }

        if info.hasAudio {
            args += ["-c:a", "aac", "-b:a", "\(max(64, request.audioBitrateKbps))k"]
        } else {
            args += ["-an"]
        }
        args += ["-movflags", "+faststart", tempOut.path]

        progress(.determinate(0.45, message: String(localized: "Compressing video...")))
        try await runFFmpeg(ffmpegPath: ffmpeg, arguments: args, operationName: "Video compression")
        try Task.checkCancellation()

        let probedOut = try await MediaProbe.probe(url: tempOut, ffprobePath: ffprobe)
        guard probedOut.hasRealVideo else {
            throw ConversionError.engineExecutionFailed("Compressed video validation failed.", underlyingError: nil)
        }

        let baseName = "\(FileFormat.baseNameByStrippingExtension(from: request.inputURL))_compressed"
        let finalURL = try OutputReservationCoordinator.finalizeOutputFile(
            from: tempOut,
            directory: request.outputDirectory,
            baseName: baseName,
            extension: "mp4",
            sourceURL: request.inputURL,
            policy: request.existingFileHandling
        )
        let bytes = fileSize(of: finalURL)
        progress(.determinate(1.0, message: String(localized: "Compression Complete")))
        return VideoToolboxOperationResult(
            primaryOutputURL: finalURL,
            additionalOutputURLs: [],
            summary: String(localized: "Compressed to \(finalURL.lastPathComponent)"),
            outputBytes: bytes
        )
    }

    // MARK: - 1B. Precision Video Trimming (Stream Copy + Frame-Accurate Re-Encode Fallback)

    static func trimVideo(
        _ request: VideoTrimOperationRequest,
        progress: @escaping @Sendable (ConversionProgress) -> Void = { _ in }
    ) async throws -> VideoToolboxOperationResult {
        try Task.checkCancellation()
        guard FileManager.default.fileExists(atPath: request.inputURL.path) else {
            throw ConversionError.inputFileNotFound(request.inputURL)
        }
        try OutputReservationCoordinator.validateWritableDirectory(request.outputDirectory)

        let (ffmpeg, ffprobe) = try await resolveTools()
        progress(.determinate(0.10, message: String(localized: "Inspecting video stream...")))
        let info = try await MediaProbe.probe(url: request.inputURL, ffprobePath: ffprobe)
        guard info.hasRealVideo else {
            throw ConversionError.invalidInput("'\(request.inputURL.lastPathComponent)' does not contain a video stream.")
        }

        let sourceFormat = FileFormat.from(extension: request.inputURL.pathExtension) ?? .mp4
        let validation = VideoTrimValidator.validate(
            range: request.range,
            sourceDurationSeconds: info.duration,
            inputInfo: info,
            outputFormat: sourceFormat
        )
        guard validation.isValid else {
            throw ConversionError.invalidInput(validation.errorMessage ?? "Invalid video trim range.")
        }

        let scratchDir = makeScratchDirectory(prefix: "LocalConvert-VTTrim")
        try FileManager.default.createDirectory(at: scratchDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: scratchDir) }

        let canKeepSourceContainer = ["mp4", "mov", "m4v", "mkv"].contains(request.inputURL.pathExtension.lowercased())
        let outExt = canKeepSourceContainer ? request.inputURL.pathExtension.lowercased() : "mp4"
        let tempOut = scratchDir.appendingPathComponent("trimmed.\(outExt)")

        let startTS = request.range.ffmpegStartTimestamp
        let durationTS = request.range.ffmpegDurationTimestamp
        let isMP4Family = ["mp4", "mov", "m4v"].contains(outExt)

        var usedStreamCopy = false
        if request.range.mode == .streamCopy && validation.isStreamCopyCompatible {
            progress(.determinate(0.35, message: String(localized: "Trimming video (lossless stream copy)...")))
            var copyArgs = [
                "-y", "-hide_banner",
                "-ss", startTS,
                "-i", request.inputURL.path,
                "-t", durationTS,
                "-map", "0:v:0",
                "-map", "0:a?",
                "-c", "copy",
                "-avoid_negative_ts", "make_zero"
            ]
            if isMP4Family {
                copyArgs += ["-movflags", "+faststart"]
            }
            copyArgs.append(tempOut.path)

            do {
                try await runFFmpeg(
                    ffmpegPath: ffmpeg,
                    arguments: copyArgs,
                    operationName: "Video trim (stream copy)",
                    timeout: request.timeoutSeconds
                )
                let probeCopy = try await MediaProbe.probe(url: tempOut, ffprobePath: ffprobe)
                if probeCopy.hasRealVideo && probeCopy.duration > 0.05 {
                    usedStreamCopy = true
                } else {
                    try? FileManager.default.removeItem(at: tempOut)
                }
            } catch is CancellationError {
                throw ConversionError.cancelled
            } catch let convErr as ConversionError where convErr == .cancelled {
                throw ConversionError.cancelled
            } catch {
                // Clean fallback to frame-accurate re-encode when stream copy fails
                try? FileManager.default.removeItem(at: tempOut)
            }
        }

        if !usedStreamCopy {
            try Task.checkCancellation()
            progress(.determinate(0.40, message: String(localized: "Trimming video (frame-accurate encode)...")))

            let encoders = await availableVideoEncoders(ffmpegPath: ffmpeg)
            let sourceCodec = info.primaryVideoStream?.codecName.lowercased() ?? ""
            let preferredEncoder: String
            if (sourceCodec == "hevc" || sourceCodec == "h265") && encoders.contains("hevc_videotoolbox") {
                preferredEncoder = "hevc_videotoolbox"
            } else if encoders.contains("h264_videotoolbox") {
                preferredEncoder = "h264_videotoolbox"
            } else if encoders.contains("libx264") {
                preferredEncoder = "libx264"
            } else {
                preferredEncoder = "mpeg4"
            }

            func buildEncodeArgs(encoder: String) -> [String] {
                var args = ["-y", "-hide_banner"]
                // Hybrid fast + accurate seek for frame-exact cuts without losing sync
                if request.range.startSeconds > 2.0 {
                    let coarse = request.range.startSeconds - 1.5
                    args += ["-ss", String(format: "%.3f", coarse), "-i", request.inputURL.path, "-ss", "1.500"]
                } else {
                    args += ["-i", request.inputURL.path, "-ss", startTS]
                }
                args += ["-t", durationTS, "-map", "0:v:0", "-map", "0:a?"]

                let vStream = info.primaryVideoStream
                let w = vStream?.displayWidth ?? vStream?.width
                let h = vStream?.displayHeight ?? vStream?.height
                if let w, let h, (w % 2 != 0 || h % 2 != 0) {
                    args += ["-vf", "scale=\(MediaStreamInfo.evenDimension(w)):\(MediaStreamInfo.evenDimension(h)),format=yuv420p"]
                } else {
                    args += ["-pix_fmt", "yuv420p"]
                }

                args += ["-c:v", encoder]
                if encoder == "hevc_videotoolbox" {
                    args += ["-tag:v", "hvc1", "-q:v", "72"]
                } else if encoder == "h264_videotoolbox" {
                    args += ["-q:v", "75"]
                } else if encoder == "libx264" {
                    args += ["-crf", "18", "-preset", "veryfast"]
                }

                if info.hasAudio {
                    args += ["-c:a", "aac", "-b:a", "192k", "-af", "aresample=async=1:first_pts=0"]
                } else {
                    args += ["-an"]
                }
                if isMP4Family {
                    args += ["-movflags", "+faststart"]
                }
                args.append(tempOut.path)
                return args
            }

            do {
                try await runFFmpeg(
                    ffmpegPath: ffmpeg,
                    arguments: buildEncodeArgs(encoder: preferredEncoder),
                    operationName: "Video trim",
                    timeout: request.timeoutSeconds
                )
            } catch is CancellationError {
                throw ConversionError.cancelled
            } catch let convErr as ConversionError where convErr == .cancelled {
                throw ConversionError.cancelled
            } catch {
                // Software fallback if hardware VideoToolbox fails on unusual dimensions/streams
                if preferredEncoder.contains("videotoolbox") && encoders.contains("libx264") {
                    try? FileManager.default.removeItem(at: tempOut)
                    try await runFFmpeg(
                        ffmpegPath: ffmpeg,
                        arguments: buildEncodeArgs(encoder: "libx264"),
                        operationName: "Video trim (software fallback)",
                        timeout: request.timeoutSeconds
                    )
                } else {
                    throw error
                }
            }
        }

        try Task.checkCancellation()
        progress(.determinate(0.92, message: String(localized: "Verifying trimmed video...")))
        let probedOut = try await MediaProbe.probe(url: tempOut, ffprobePath: ffprobe)
        guard probedOut.hasRealVideo && probedOut.duration > 0.05 else {
            throw ConversionError.engineExecutionFailed("Trimmed video validation failed.", underlyingError: nil)
        }

        let baseName = "\(FileFormat.baseNameByStrippingExtension(from: request.inputURL))_trimmed"
        let finalURL = try OutputReservationCoordinator.finalizeOutputFile(
            from: tempOut,
            directory: request.outputDirectory,
            baseName: baseName,
            extension: outExt,
            sourceURL: request.inputURL,
            policy: request.existingFileHandling
        )
        let bytes = fileSize(of: finalURL)
        progress(.determinate(1.0, message: String(localized: "Trim Complete")))
        let modeNote = usedStreamCopy ? String(localized: "Lossless stream copy") : String(localized: "Frame-accurate")
        return VideoToolboxOperationResult(
            primaryOutputURL: finalURL,
            additionalOutputURLs: [],
            summary: String(localized: "Trimmed (\(modeNote)) to \(finalURL.lastPathComponent)"),
            outputBytes: bytes
        )
    }

    // MARK: - 2. Lossless Concatenation (Merge)

    static func inspectMergeCompatibility(clipURLs: [URL]) async throws -> VideoMergeCompatibility {
        guard clipURLs.count >= 2 else {
            throw ConversionError.invalidInput("Select at least two video clips to merge.")
        }
        let (_, ffprobe) = try await resolveTools()
        var infos: [MediaInfo] = []
        for url in clipURLs {
            try Task.checkCancellation()
            let info = try await MediaProbe.probe(url: url, ffprobePath: ffprobe)
            guard info.hasRealVideo else {
                throw ConversionError.invalidInput("'\(url.lastPathComponent)' does not contain a video stream.")
            }
            infos.append(info)
        }

        let firstVideo = infos[0].primaryVideoStream
        let firstAudio = infos[0].primaryAudioStream
        let firstHasAudio = infos[0].hasAudio

        var mismatchReason: String?
        for info in infos.dropFirst() {
            let v = info.primaryVideoStream
            if v?.codecName != firstVideo?.codecName {
                mismatchReason = String(localized: "Codecs differ across clips; normalization re-encoding required.")
                break
            }
            if v?.width != firstVideo?.width || v?.height != firstVideo?.height {
                mismatchReason = String(localized: "Resolutions differ across clips; normalization re-encoding required.")
                break
            }
            if v?.rotationDegrees != firstVideo?.rotationDegrees {
                mismatchReason = String(localized: "Video orientations differ across clips; normalization re-encoding required.")
                break
            }
            if info.hasAudio != firstHasAudio || (firstHasAudio && info.primaryAudioStream?.codecName != firstAudio?.codecName) {
                mismatchReason = String(localized: "Audio streams differ across clips; normalization re-encoding required.")
                break
            }
        }

        if let mismatchReason {
            return VideoMergeCompatibility(isLosslessCompatible: false, summary: mismatchReason, clipInfos: infos)
        }
        return VideoMergeCompatibility(
            isLosslessCompatible: true,
            summary: String(localized: "All clips share matching streams — ready for lossless concatenation."),
            clipInfos: infos
        )
    }

    static func mergeClips(
        _ request: VideoMergeRequest,
        progress: @escaping @Sendable (ConversionProgress) -> Void = { _ in }
    ) async throws -> VideoToolboxOperationResult {
        try Task.checkCancellation()
        guard request.clipURLs.count >= 2 else {
            throw ConversionError.invalidInput("Select at least two video clips to merge.")
        }
        try OutputReservationCoordinator.validateWritableDirectory(request.outputDirectory)

        let (ffmpeg, ffprobe) = try await resolveTools()
        progress(.determinate(0.15, message: String(localized: "Checking clip stream compatibility...")))
        let compat = try await inspectMergeCompatibility(clipURLs: request.clipURLs)

        if !compat.isLosslessCompatible && !request.normalizeIfMismatched {
            throw ConversionError.invalidInput(
                "Clips have mismatched codecs, resolutions, or audio streams. Enable automatic normalization to merge them."
            )
        }

        let scratchDir = makeScratchDirectory(prefix: "LocalConvert-VTMerge")
        try FileManager.default.createDirectory(at: scratchDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: scratchDir) }

        let tempOut = scratchDir.appendingPathComponent("merged.mp4")

        if compat.isLosslessCompatible {
            let listURL = scratchDir.appendingPathComponent("concat.txt")
            let listBody = request.clipURLs.map { url in
                let escaped = url.path.replacingOccurrences(of: "'", with: "'\\''")
                return "file '\(escaped)'"
            }.joined(separator: "\n") + "\n"
            try listBody.write(to: listURL, atomically: true, encoding: .utf8)

            progress(.determinate(0.50, message: String(localized: "Joining clips losslessly...")))
            try await runFFmpeg(
                ffmpegPath: ffmpeg,
                arguments: ["-y", "-f", "concat", "-safe", "0", "-i", listURL.path, "-c", "copy", "-movflags", "+faststart", tempOut.path],
                operationName: "Lossless video merge"
            )
        } else {
            let firstStream = compat.clipInfos.first?.primaryVideoStream
            let targetW = max(64, MediaStreamInfo.evenDimension(firstStream?.displayWidth ?? firstStream?.width ?? 1280))
            let targetH = max(64, MediaStreamInfo.evenDimension(firstStream?.displayHeight ?? firstStream?.height ?? 720))
            let anyAudio = compat.clipInfos.contains(where: \.hasAudio)
            let allHaveAudio = compat.clipInfos.allSatisfy(\.hasAudio)

            var args: [String] = ["-y"]
            for url in request.clipURLs {
                args += ["-i", url.path]
            }

            var filterParts: [String] = []
            var concatInputs: [String] = []
            for (idx, info) in compat.clipInfos.enumerated() {
                filterParts.append("[\(idx):v]scale=\(targetW):\(targetH):force_original_aspect_ratio=decrease,pad=\(targetW):\(targetH):(ow-iw)/2:(oh-ih)/2,setsar=1,fps=30,format=yuv420p[v\(idx)]")
                if anyAudio {
                    if info.hasAudio {
                        filterParts.append("[\(idx):a]aformat=sample_rates=48000:channel_layouts=stereo[a\(idx)]")
                    } else {
                        let dur = max(0.2, info.duration)
                        filterParts.append("anullsrc=channel_layout=stereo:sample_rate=48000:d=\(String(format: "%.3f", dur))[a\(idx)]")
                    }
                    concatInputs.append("[v\(idx)][a\(idx)]")
                } else {
                    concatInputs.append("[v\(idx)]")
                }
            }
            let audioFlag = anyAudio ? 1 : 0
            let outPads = anyAudio ? "[vout][aout]" : "[vout]"
            filterParts.append("\(concatInputs.joined())concat=n=\(compat.clipInfos.count):v=1:a=\(audioFlag)\(outPads)")

            let encoders = await availableVideoEncoders(ffmpegPath: ffmpeg)
            let vEnc = encoders.contains("h264_videotoolbox") ? "h264_videotoolbox" : "libx264"

            args += ["-filter_complex", filterParts.joined(separator: ";"), "-map", "[vout]"]
            if anyAudio {
                args += ["-map", "[aout]", "-c:a", "aac", "-b:a", "192k"]
            } else if !allHaveAudio {
                args += ["-an"]
            }
            args += ["-c:v", vEnc, "-b:v", "6000k", "-movflags", "+faststart", tempOut.path]

            progress(.determinate(0.45, message: String(localized: "Normalizing & merging clips...")))
            try await runFFmpeg(ffmpegPath: ffmpeg, arguments: args, operationName: "Normalized video merge")
        }

        try Task.checkCancellation()
        let outInfo = try await MediaProbe.probe(url: tempOut, ffprobePath: ffprobe)
        guard outInfo.hasRealVideo else {
            throw ConversionError.engineExecutionFailed("Merged video validation failed.", underlyingError: nil)
        }

        let cleanBase = request.outputBaseName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? "\(FileFormat.baseNameByStrippingExtension(from: request.clipURLs[0]))_merged"
            : request.outputBaseName.trimmingCharacters(in: .whitespacesAndNewlines)
        let finalURL = try OutputReservationCoordinator.finalizeOutputFile(
            from: tempOut,
            directory: request.outputDirectory,
            baseName: cleanBase,
            extension: "mp4",
            sourceURL: request.clipURLs[0],
            policy: request.existingFileHandling
        )
        progress(.determinate(1.0, message: String(localized: "Merge Complete")))
        return VideoToolboxOperationResult(
            primaryOutputURL: finalURL,
            additionalOutputURLs: [],
            summary: String(localized: "Merged \(request.clipURLs.count) clips into \(finalURL.lastPathComponent)"),
            outputBytes: fileSize(of: finalURL)
        )
    }

    // MARK: - 3. High-Quality GIF & Animated WebP

    static func exportAnimation(
        _ request: VideoAnimationExportRequest,
        progress: @escaping @Sendable (ConversionProgress) -> Void = { _ in }
    ) async throws -> VideoToolboxOperationResult {
        try Task.checkCancellation()
        guard FileManager.default.fileExists(atPath: request.inputURL.path) else {
            throw ConversionError.inputFileNotFound(request.inputURL)
        }
        try OutputReservationCoordinator.validateWritableDirectory(request.outputDirectory)

        let (ffmpeg, ffprobe) = try await resolveTools()
        let info = try await MediaProbe.probe(url: request.inputURL, ffprobePath: ffprobe)
        guard info.hasRealVideo else {
            throw ConversionError.invalidInput("'\(request.inputURL.lastPathComponent)' does not contain a video stream.")
        }

        let safeFPS = max(1, min(30, request.fps))
        let safeWidth = max(64, MediaStreamInfo.evenDimension(request.maxWidth))
        let scratchDir = makeScratchDirectory(prefix: "LocalConvert-VTAnim")
        try FileManager.default.createDirectory(at: scratchDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: scratchDir) }

        var trimArgs: [String] = []
        if let start = request.trimStartSeconds, start > 0 {
            trimArgs += ["-ss", String(format: "%.3f", start)]
        }
        if let end = request.trimEndSeconds, end > (request.trimStartSeconds ?? 0) {
            let duration = end - max(0, request.trimStartSeconds ?? 0)
            trimArgs += ["-t", String(format: "%.3f", duration)]
        }

        let tempOut: URL
        switch request.format {
        case .gif:
            let paletteURL = scratchDir.appendingPathComponent("palette.png")
            let gifURL = scratchDir.appendingPathComponent("animation.gif")
            let filterChain = "fps=\(safeFPS),scale=\(safeWidth):-2:flags=lanczos"

            progress(.determinate(0.30, message: String(localized: "Generating optimized color palette...")))
            try await runFFmpeg(
                ffmpegPath: ffmpeg,
                arguments: ["-y"] + trimArgs + ["-i", request.inputURL.path, "-vf", "\(filterChain),palettegen=stats_mode=diff", paletteURL.path],
                operationName: "GIF palette generation"
            )

            try Task.checkCancellation()
            progress(.determinate(0.65, message: String(localized: "Encoding animated GIF...")))
            try await runFFmpeg(
                ffmpegPath: ffmpeg,
                arguments: ["-y"] + trimArgs + [
                    "-i", request.inputURL.path,
                    "-i", paletteURL.path,
                    "-lavfi", "\(filterChain)[x];[x][1:v]paletteuse=dither=\(request.ditherMode.ffmpegValue)",
                    "-loop", "\(max(0, request.loopCount))",
                    gifURL.path
                ],
                operationName: "GIF encoding"
            )
            tempOut = gifURL

        case .webp:
            let framesDir = scratchDir.appendingPathComponent("frames", isDirectory: true)
            try FileManager.default.createDirectory(at: framesDir, withIntermediateDirectories: true)
            let framePattern = framesDir.appendingPathComponent("frame_%04d.png").path
            let filterChain = "fps=\(safeFPS),scale=\(safeWidth):-2:flags=lanczos"

            progress(.determinate(0.30, message: String(localized: "Extracting video frames for WebP...")))
            try await runFFmpeg(
                ffmpegPath: ffmpeg,
                arguments: ["-y"] + trimArgs + [
                    "-i", request.inputURL.path,
                    "-vf", filterChain,
                    "-frames:v", "\(maxAnimatedWebPFrames)",
                    framePattern
                ],
                operationName: "Animated WebP frame extraction"
            )

            try Task.checkCancellation()
            let frameFiles = try FileManager.default.contentsOfDirectory(at: framesDir, includingPropertiesForKeys: nil)
                .filter { $0.pathExtension.lowercased() == "png" }
                .sorted { $0.lastPathComponent < $1.lastPathComponent }
            guard !frameFiles.isEmpty else {
                throw ConversionError.engineExecutionFailed("No frames were extracted for animated WebP export.", underlyingError: nil)
            }

            progress(.determinate(0.60, message: String(localized: "Encoding animated WebP frames...")))
            let encoder = WebPEncoder()
            let frameDurationMs = max(15, Int((1000.0 / Double(safeFPS)).rounded()))
            var encodedFrames: [(chunkData: Data, width: Int, height: Int, durationMs: Int)] = []
            encodedFrames.reserveCapacity(frameFiles.count)

            var canvasWidth = 0
            var canvasHeight = 0

            for frameURL in frameFiles {
                try Task.checkCancellation()
                guard let source = CGImageSourceCreateWithURL(frameURL as CFURL, nil),
                      let cgImg = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
                    continue
                }
                if canvasWidth == 0 {
                    canvasWidth = cgImg.width
                    canvasHeight = cgImg.height
                }
                let frameWebP = try encoder.encode(image: cgImg, mode: .lossy(quality: request.webpQuality))
                encodedFrames.append((chunkData: frameWebP, width: cgImg.width, height: cgImg.height, durationMs: frameDurationMs))
            }

            guard !encodedFrames.isEmpty, canvasWidth > 0, canvasHeight > 0 else {
                throw ConversionError.engineExecutionFailed("Failed to encode frames into WebP.", underlyingError: nil)
            }

            let animatedWebPData = try assembleAnimatedWebP(
                frames: encodedFrames,
                canvasWidth: canvasWidth,
                canvasHeight: canvasHeight,
                loopCount: max(0, request.loopCount)
            )
            let valid = animatedWebPData.withUnsafeBytes { buf -> Int32 in
                guard let base = buf.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return 0 }
                return WebPBridgeValidate(base, animatedWebPData.count)
            }
            guard valid == 1 else {
                throw ConversionError.engineExecutionFailed("Animated WebP bitstream validation failed.", underlyingError: nil)
            }

            let webpURL = scratchDir.appendingPathComponent("animation.webp")
            try animatedWebPData.write(to: webpURL, options: .atomic)
            tempOut = webpURL
        }

        let baseName = "\(FileFormat.baseNameByStrippingExtension(from: request.inputURL))_animated"
        let finalURL = try OutputReservationCoordinator.finalizeOutputFile(
            from: tempOut,
            directory: request.outputDirectory,
            baseName: baseName,
            extension: request.format.fileExtension,
            sourceURL: request.inputURL,
            policy: request.existingFileHandling
        )
        progress(.determinate(1.0, message: String(localized: "Animation Export Complete")))
        return VideoToolboxOperationResult(
            primaryOutputURL: finalURL,
            additionalOutputURLs: [],
            summary: String(localized: "Exported \(finalURL.lastPathComponent)"),
            outputBytes: fileSize(of: finalURL)
        )
    }

    // MARK: - 4. Audio Track Operations (Extract / Mute / Replace)

    static func processAudioTrack(
        _ request: VideoAudioTrackRequest,
        progress: @escaping @Sendable (ConversionProgress) -> Void = { _ in }
    ) async throws -> VideoToolboxOperationResult {
        try Task.checkCancellation()
        guard FileManager.default.fileExists(atPath: request.videoURL.path) else {
            throw ConversionError.inputFileNotFound(request.videoURL)
        }
        try OutputReservationCoordinator.validateWritableDirectory(request.outputDirectory)

        let (ffmpeg, ffprobe) = try await resolveTools()
        let videoInfo = try await MediaProbe.probe(url: request.videoURL, ffprobePath: ffprobe)

        let scratchDir = makeScratchDirectory(prefix: "LocalConvert-VTAudio")
        try FileManager.default.createDirectory(at: scratchDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: scratchDir) }

        let baseSrc = FileFormat.baseNameByStrippingExtension(from: request.videoURL)

        switch request.action {
        case .extract:
            guard videoInfo.hasAudio else {
                throw ConversionError.invalidInput("'\(request.videoURL.lastPathComponent)' does not contain an audio stream.")
            }
            let ext = request.extractFormat.fileExtension
            let tempOut = scratchDir.appendingPathComponent("extracted.\(ext)")
            var args: [String] = ["-y", "-i", request.videoURL.path, "-vn"]
            switch request.extractFormat {
            case .m4a:
                if videoInfo.primaryAudioStream?.codecName.lowercased() == "aac" {
                    args += ["-c:a", "copy"]
                } else {
                    args += ["-c:a", "aac", "-b:a", "256k"]
                }
            case .mp3:
                args += ["-c:a", "libmp3lame", "-q:a", "2"]
            case .wav:
                args += ["-c:a", "pcm_s16le"]
            case .flac:
                args += ["-c:a", "flac"]
            }
            args.append(tempOut.path)

            progress(.determinate(0.45, message: String(localized: "Extracting audio track...")))
            try await runFFmpeg(ffmpegPath: ffmpeg, arguments: args, operationName: "Audio extraction")

            let finalURL = try OutputReservationCoordinator.finalizeOutputFile(
                from: tempOut,
                directory: request.outputDirectory,
                baseName: "\(baseSrc)_audio",
                extension: ext,
                sourceURL: request.videoURL,
                policy: request.existingFileHandling
            )
            progress(.determinate(1.0, message: String(localized: "Audio Extracted")))
            return VideoToolboxOperationResult(
                primaryOutputURL: finalURL,
                additionalOutputURLs: [],
                summary: String(localized: "Extracted audio to \(finalURL.lastPathComponent)"),
                outputBytes: fileSize(of: finalURL)
            )

        case .mute:
            guard videoInfo.hasRealVideo else {
                throw ConversionError.invalidInput("'\(request.videoURL.lastPathComponent)' does not contain a video stream.")
            }
            let outExt = losslessContainerExtension(for: request.videoURL)
            let tempOut = scratchDir.appendingPathComponent("muted.\(outExt)")
            progress(.determinate(0.45, message: String(localized: "Removing audio stream losslessly...")))
            try await runFFmpeg(
                ffmpegPath: ffmpeg,
                arguments: ["-y", "-i", request.videoURL.path, "-c:v", "copy", "-an", tempOut.path],
                operationName: "Video mute"
            )
            let probed = try await MediaProbe.probe(url: tempOut, ffprobePath: ffprobe)
            guard !probed.hasAudio else {
                throw ConversionError.engineExecutionFailed("Muted video unexpectedly retained an audio stream.", underlyingError: nil)
            }
            let finalURL = try OutputReservationCoordinator.finalizeOutputFile(
                from: tempOut,
                directory: request.outputDirectory,
                baseName: "\(baseSrc)_muted",
                extension: outExt,
                sourceURL: request.videoURL,
                policy: request.existingFileHandling
            )
            progress(.determinate(1.0, message: String(localized: "Video Muted")))
            return VideoToolboxOperationResult(
                primaryOutputURL: finalURL,
                additionalOutputURLs: [],
                summary: String(localized: "Muted video saved to \(finalURL.lastPathComponent)"),
                outputBytes: fileSize(of: finalURL)
            )

        case .replace:
            guard let audioURL = request.replacementAudioURL, FileManager.default.fileExists(atPath: audioURL.path) else {
                throw ConversionError.invalidInput("Choose a replacement audio file first.")
            }
            let outExt = losslessContainerExtension(for: request.videoURL)
            let tempOut = scratchDir.appendingPathComponent("replaced.\(outExt)")

            var args: [String] = ["-y", "-i", request.videoURL.path]
            if request.replaceTiming == .loopAudio {
                args += ["-stream_loop", "-1"]
            }
            args += ["-i", audioURL.path]

            if request.mixWithOriginal && videoInfo.hasAudio {
                args += [
                    "-filter_complex", "[0:a][1:a]amix=inputs=2:duration=shortest:dropout_transition=2[aout]",
                    "-map", "0:v:0",
                    "-map", "[aout]",
                    "-c:v", "copy",
                    "-c:a", "aac", "-b:a", "192k",
                    "-shortest",
                    tempOut.path
                ]
            } else {
                args += [
                    "-map", "0:v:0",
                    "-map", "1:a:0",
                    "-c:v", "copy",
                    "-c:a", "aac", "-b:a", "192k",
                    "-shortest",
                    tempOut.path
                ]
            }

            progress(.determinate(0.45, message: String(localized: "Muxing replacement audio track...")))
            try await runFFmpeg(ffmpegPath: ffmpeg, arguments: args, operationName: "Audio track replacement")

            let finalURL = try OutputReservationCoordinator.finalizeOutputFile(
                from: tempOut,
                directory: request.outputDirectory,
                baseName: "\(baseSrc)_new_audio",
                extension: outExt,
                sourceURL: request.videoURL,
                policy: request.existingFileHandling
            )
            progress(.determinate(1.0, message: String(localized: "Audio Track Replaced")))
            return VideoToolboxOperationResult(
                primaryOutputURL: finalURL,
                additionalOutputURLs: [],
                summary: String(localized: "Updated audio track saved to \(finalURL.lastPathComponent)"),
                outputBytes: fileSize(of: finalURL)
            )
        }
    }

    // MARK: - 5. Precise Frame Capture

    static func captureFrames(
        _ request: VideoFrameCaptureRequest,
        progress: @escaping @Sendable (ConversionProgress) -> Void = { _ in }
    ) async throws -> VideoToolboxOperationResult {
        try Task.checkCancellation()
        guard FileManager.default.fileExists(atPath: request.inputURL.path) else {
            throw ConversionError.inputFileNotFound(request.inputURL)
        }
        try OutputReservationCoordinator.validateWritableDirectory(request.outputDirectory)

        let (ffmpeg, ffprobe) = try await resolveTools()
        let info = try await MediaProbe.probe(url: request.inputURL, ffprobePath: ffprobe)
        guard info.hasRealVideo else {
            throw ConversionError.invalidInput("'\(request.inputURL.lastPathComponent)' does not contain a video stream.")
        }

        let scratchDir = makeScratchDirectory(prefix: "LocalConvert-VTFrame")
        try FileManager.default.createDirectory(at: scratchDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: scratchDir) }

        let baseSrc = FileFormat.baseNameByStrippingExtension(from: request.inputURL)

        switch request.mode {
        case .singleFrame:
            guard request.timestampSeconds.isFinite,
                  request.timestampSeconds >= 0,
                  request.timestampSeconds <= info.duration + 0.05 else {
                throw ConversionError.invalidInput(
                    String(localized: "Frame capture timestamp (\(String(format: "%.2fs", request.timestampSeconds))) is outside the video duration (0.00s – \(String(format: "%.2fs", info.duration))).")
                )
            }
            let safeTS = min(max(0, request.timestampSeconds), max(0, info.duration - 0.01))
            let tempPNG = scratchDir.appendingPathComponent("frame.png")
            progress(.determinate(0.40, message: String(localized: "Capturing frame...")))

            // Exact timestamp seeking: hybrid coarse pre-seek + accurate post-input seek avoids keyframe drift
            var ffArgs = ["-y", "-hide_banner"]
            if safeTS > 2.0 {
                let coarse = safeTS - 1.5
                ffArgs += ["-ss", String(format: "%.3f", coarse), "-i", request.inputURL.path, "-ss", "1.500"]
            } else {
                ffArgs += ["-i", request.inputURL.path, "-ss", String(format: "%.3f", safeTS)]
            }
            if let maxW = request.maxWidth, maxW > 0 {
                let evenW = MediaStreamInfo.evenDimension(maxW)
                ffArgs += ["-vf", "scale=\(evenW):-2"]
            }
            ffArgs += ["-frames:v", "1", tempPNG.path]

            try await runFFmpeg(
                ffmpegPath: ffmpeg,
                arguments: ffArgs,
                operationName: "Frame capture"
            )

            let tempFinal = try convertFramePNG(tempPNG, to: request.format, in: scratchDir, fileBase: "frame")
            let finalURL = try OutputReservationCoordinator.finalizeOutputFile(
                from: tempFinal,
                directory: request.outputDirectory,
                baseName: "\(baseSrc)_frame",
                extension: request.format.fileExtension,
                sourceURL: request.inputURL,
                policy: request.existingFileHandling
            )
            progress(.determinate(1.0, message: String(localized: "Frame Captured")))
            return VideoToolboxOperationResult(
                primaryOutputURL: finalURL,
                additionalOutputURLs: [],
                summary: String(localized: "Captured frame to \(finalURL.lastPathComponent)"),
                outputBytes: fileSize(of: finalURL)
            )

        case .intervalBurst:
            let interval = max(0.25, request.intervalSeconds)
            let framesDir = scratchDir.appendingPathComponent("burst", isDirectory: true)
            try FileManager.default.createDirectory(at: framesDir, withIntermediateDirectories: true)
            let pattern = framesDir.appendingPathComponent("burst_%04d.png").path
            progress(.determinate(0.35, message: String(localized: "Extracting interval burst frames...")))
            try await runFFmpeg(
                ffmpegPath: ffmpeg,
                arguments: [
                    "-y", "-i", request.inputURL.path,
                    "-vf", "fps=1/\(String(format: "%.3f", interval))",
                    "-frames:v", "\(maxBurstFrames)",
                    pattern
                ],
                operationName: "Burst frame extraction"
            )

            let pngs = try FileManager.default.contentsOfDirectory(at: framesDir, includingPropertiesForKeys: nil)
                .filter { $0.pathExtension.lowercased() == "png" }
                .sorted { $0.lastPathComponent < $1.lastPathComponent }
            guard !pngs.isEmpty else {
                throw ConversionError.engineExecutionFailed("No frames were extracted.", underlyingError: nil)
            }

            var exportedURLs: [URL] = []
            for (index, pngURL) in pngs.enumerated() {
                try Task.checkCancellation()
                let converted = try convertFramePNG(pngURL, to: request.format, in: scratchDir, fileBase: "burst_\(index + 1)")
                let dest = try OutputReservationCoordinator.finalizeOutputFile(
                    from: converted,
                    directory: request.outputDirectory,
                    baseName: "\(baseSrc)_frame_\(index + 1)",
                    extension: request.format.fileExtension,
                    sourceURL: request.inputURL,
                    policy: request.existingFileHandling
                )
                exportedURLs.append(dest)
            }

            let totalBytes = exportedURLs.reduce(Int64(0)) { $0 + fileSize(of: $1) }
            progress(.determinate(1.0, message: String(localized: "Burst Export Complete")))
            return VideoToolboxOperationResult(
                primaryOutputURL: exportedURLs[0],
                additionalOutputURLs: Array(exportedURLs.dropFirst()),
                summary: String(localized: "Exported \(exportedURLs.count) frames"),
                outputBytes: totalBytes
            )

        case .contactSheet:
            let cols = max(2, min(6, request.contactSheetColumns))
            let rows = max(2, min(6, request.contactSheetRows))
            let totalSlots = cols * rows
            let duration = max(0.5, info.duration)

            var captured: [(timestamp: Double, image: CGImage)] = []
            for slot in 0..<totalSlots {
                try Task.checkCancellation()
                let t = (Double(slot) + 0.5) / Double(totalSlots) * duration
                let frameURL = scratchDir.appendingPathComponent("sheet_\(slot).png")
                try await runFFmpeg(
                    ffmpegPath: ffmpeg,
                    arguments: ["-y", "-ss", String(format: "%.3f", t), "-i", request.inputURL.path, "-frames:v", "1", "-vf", "scale=480:-2", frameURL.path],
                    operationName: "Contact sheet frame capture"
                )
                if let src = CGImageSourceCreateWithURL(frameURL as CFURL, nil),
                   let img = CGImageSourceCreateImageAtIndex(src, 0, nil) {
                    captured.append((t, img))
                }
            }
            guard !captured.isEmpty else {
                throw ConversionError.engineExecutionFailed("Unable to capture frames for contact sheet.", underlyingError: nil)
            }

            let tempSheet = scratchDir.appendingPathComponent("contact_sheet.png")
            try renderContactSheetPNG(frames: captured, columns: cols, rows: rows, title: request.inputURL.lastPathComponent, to: tempSheet)

            let finalTemp = try convertFramePNG(tempSheet, to: request.format, in: scratchDir, fileBase: "contact_sheet")
            let finalURL = try OutputReservationCoordinator.finalizeOutputFile(
                from: finalTemp,
                directory: request.outputDirectory,
                baseName: "\(baseSrc)_contact_sheet",
                extension: request.format.fileExtension,
                sourceURL: request.inputURL,
                policy: request.existingFileHandling
            )
            progress(.determinate(1.0, message: String(localized: "Contact Sheet Complete")))
            return VideoToolboxOperationResult(
                primaryOutputURL: finalURL,
                additionalOutputURLs: [],
                summary: String(localized: "Created contact sheet \(finalURL.lastPathComponent)"),
                outputBytes: fileSize(of: finalURL)
            )
        }
    }

    // MARK: - Internal Helpers

    static func runFFmpeg(
        ffmpegPath: String,
        arguments: [String],
        operationName: String,
        timeout: TimeInterval = 300.0
    ) async throws {
        try Task.checkCancellation()
        let process = Process()
        process.executableURL = URL(fileURLWithPath: ffmpegPath)
        process.arguments = arguments

        let result: ProcessExecutionOutput
        do {
            result = try await AsyncProcessRunner.run(process, stdin: .nullDevice, timeout: timeout)
        } catch is CancellationError {
            throw ConversionError.cancelled
        } catch let timeoutErr as ProcessTimeoutError {
            throw ConversionError.engineExecutionFailed(
                "\(operationName) timed out after \(Int(timeoutErr.timeoutSeconds)) seconds.",
                underlyingError: timeoutErr.localizedDescription
            )
        }

        guard result.terminationStatus == 0 else {
            let errText = String(data: result.stderr, encoding: .utf8) ?? "\(operationName) failed."
            logger.error("\(operationName) failed: \(errText)")
            throw ConversionError.engineExecutionFailed("\(operationName) failed.", underlyingError: errText)
        }
    }

    private static func convertFramePNG(
        _ pngURL: URL,
        to format: VideoFrameCaptureFormat,
        in scratchDir: URL,
        fileBase: String
    ) throws -> URL {
        guard format != .png else { return pngURL }
        guard let source = CGImageSourceCreateWithURL(pngURL as CFURL, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
            throw ConversionError.engineExecutionFailed("Failed to decode captured frame PNG.", underlyingError: nil)
        }
        switch format {
        case .png:
            return pngURL
        case .jpg:
            let outURL = scratchDir.appendingPathComponent("\(fileBase).jpg")
            guard let dest = CGImageDestinationCreateWithURL(outURL as CFURL, UTType.jpeg.identifier as CFString, 1, nil) else {
                throw ConversionError.engineExecutionFailed("Could not create JPEG destination.", underlyingError: nil)
            }
            let props = [kCGImageDestinationLossyCompressionQuality: 0.92] as CFDictionary
            CGImageDestinationAddImage(dest, image, props)
            guard CGImageDestinationFinalize(dest) else {
                throw ConversionError.engineExecutionFailed("Failed to encode frame as JPEG.", underlyingError: nil)
            }
            return outURL
        case .webp:
            let data = try WebPEncoder().encode(image: image, mode: .lossy(quality: 90.0))
            let outURL = scratchDir.appendingPathComponent("\(fileBase).webp")
            try data.write(to: outURL, options: .atomic)
            return outURL
        case .jxl:
            let data = try JPEGXLCodec.encode(image: image, options: JXLEncodeOptions(quality: 0.90))
            let outURL = scratchDir.appendingPathComponent("\(fileBase).jxl")
            try data.write(to: outURL, options: .atomic)
            return outURL
        }
    }

    private static func renderContactSheetPNG(
        frames: [(timestamp: Double, image: CGImage)],
        columns: Int,
        rows: Int,
        title: String,
        to url: URL
    ) throws {
        let cellW = frames[0].image.width
        let cellH = frames[0].image.height
        let pad = 16
        let headerH = 44
        let sheetW = columns * cellW + (columns + 1) * pad
        let sheetH = headerH + rows * cellH + (rows + 1) * pad

        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: nil,
            width: sheetW,
            height: sheetH,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            throw ConversionError.engineExecutionFailed("Failed to allocate contact sheet canvas.", underlyingError: nil)
        }

        ctx.setFillColor(CGColor(red: 0.11, green: 0.11, blue: 0.13, alpha: 1.0))
        ctx.fill(CGRect(x: 0, y: 0, width: sheetW, height: sheetH))

        for (idx, item) in frames.enumerated() {
            let row = idx / columns
            let col = idx % columns
            let x = pad + col * (cellW + pad)
            let y = sheetH - headerH - pad - (row + 1) * cellH - row * pad
            ctx.draw(item.image, in: CGRect(x: x, y: y, width: cellW, height: cellH))
        }

        let headerFont = CTFontCreateWithName("HelveticaNeue-Bold" as CFString, 18, nil)
        let attrs: [CFString: Any] = [
            kCTFontAttributeName: headerFont,
            kCTForegroundColorAttributeName: CGColor(red: 0.95, green: 0.95, blue: 0.97, alpha: 1.0)
        ]
        if let attr = CFAttributedStringCreate(kCFAllocatorDefault, title as CFString, attrs as CFDictionary) {
            let line = CTLineCreateWithAttributedString(attr)
            ctx.textPosition = CGPoint(x: CGFloat(pad), y: CGFloat(sheetH - 30))
            CTLineDraw(line, ctx)
        }

        guard let outImg = ctx.makeImage(),
              let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else {
            throw ConversionError.engineExecutionFailed("Failed to create contact sheet PNG.", underlyingError: nil)
        }
        CGImageDestinationAddImage(dest, outImg, nil)
        guard CGImageDestinationFinalize(dest) else {
            throw ConversionError.engineExecutionFailed("Failed to write contact sheet PNG.", underlyingError: nil)
        }
    }

    /// Assembles encoded single-frame WebP payloads (`VP8 ` / `VP8L` chunks) into a valid animated RIFF WebP container.
    private static func assembleAnimatedWebP(
        frames: [(chunkData: Data, width: Int, height: Int, durationMs: Int)],
        canvasWidth: Int,
        canvasHeight: Int,
        loopCount: Int
    ) throws -> Data {
        func appendLE32(_ v: UInt32, to data: inout Data) {
            var le = v.littleEndian
            withUnsafeBytes(of: &le) { data.append(contentsOf: $0) }
        }
        func appendLE24(_ v: Int, to data: inout Data) {
            let val = UInt32(max(0, v))
            data.append(UInt8(val & 0xFF))
            data.append(UInt8((val >> 8) & 0xFF))
            data.append(UInt8((val >> 16) & 0xFF))
        }
        func appendLE16(_ v: Int, to data: inout Data) {
            var le = UInt16(clamping: max(0, v)).littleEndian
            withUnsafeBytes(of: &le) { data.append(contentsOf: $0) }
        }
        func extractImageChunk(from webp: Data) -> Data? {
            guard webp.count >= 12 else { return nil }
            var offset = 12
            while offset + 8 <= webp.count {
                let tag = String(decoding: webp[offset..<(offset + 4)], as: UTF8.self)
                let size = Int(webp[offset + 4])
                    | (Int(webp[offset + 5]) << 8)
                    | (Int(webp[offset + 6]) << 16)
                    | (Int(webp[offset + 7]) << 24)
                let paddedSize = size + (size & 1)
                guard offset + 8 + size <= webp.count else { break }
                if tag == "VP8 " || tag == "VP8L" || tag == "ALPH" {
                    let end = min(webp.count, offset + 8 + paddedSize)
                    return webp[offset..<end]
                }
                offset += 8 + paddedSize
            }
            return nil
        }

        var body = Data()

        // VP8X (10 bytes): flags (animation=0x02) + 3 reserved + 24-bit width-1 + 24-bit height-1
        body.append(contentsOf: "VP8X".utf8)
        appendLE32(10, to: &body)
        body.append(contentsOf: [0x02, 0x00, 0x00, 0x00])
        appendLE24(canvasWidth - 1, to: &body)
        appendLE24(canvasHeight - 1, to: &body)

        // ANIM (6 bytes): background BGRA + loop count
        body.append(contentsOf: "ANIM".utf8)
        appendLE32(6, to: &body)
        body.append(contentsOf: [0x00, 0x00, 0x00, 0x00])
        appendLE16(loopCount, to: &body)

        for frame in frames {
            guard let bitstreamChunk = extractImageChunk(from: frame.chunkData) else { continue }
            var anmfPayload = Data()
            appendLE24(0, to: &anmfPayload) // X offset / 2
            appendLE24(0, to: &anmfPayload) // Y offset / 2
            appendLE24(frame.width - 1, to: &anmfPayload)
            appendLE24(frame.height - 1, to: &anmfPayload)
            appendLE24(frame.durationMs, to: &anmfPayload)
            anmfPayload.append(0x02) // Dispose to background, no alpha blend
            anmfPayload.append(bitstreamChunk)

            body.append(contentsOf: "ANMF".utf8)
            appendLE32(UInt32(anmfPayload.count), to: &body)
            body.append(anmfPayload)
            if anmfPayload.count % 2 != 0 {
                body.append(0x00)
            }
        }

        var riff = Data("RIFF".utf8)
        appendLE32(UInt32(4 + body.count), to: &riff)
        riff.append(contentsOf: "WEBP".utf8)
        riff.append(body)
        return riff
    }

    private static func makeScratchDirectory(prefix: String) -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("\(prefix)-\(UUID().uuidString)")
    }

    private static func losslessContainerExtension(for url: URL) -> String {
        let ext = url.pathExtension.lowercased()
        if ["mp4", "mov", "m4v", "mkv"].contains(ext) {
            return ext
        }
        return "mp4"
    }

    private static func fileSize(of url: URL) -> Int64 {
        (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int64) ?? 0
    }
}
