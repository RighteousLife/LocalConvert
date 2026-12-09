import Foundation
import os.log

// MARK: - Video Split & Speed Models

enum VideoSplitMode: String, CaseIterable, Identifiable, Hashable, Sendable {
    case byDuration = "By Duration"
    case byTargetSizeMB = "By Target Size (MB)"

    var id: String { rawValue }

    var localizedTitle: String {
        switch self {
        case .byDuration: return String(localized: "By Duration")
        case .byTargetSizeMB: return String(localized: "By Target Size (MB)")
        }
    }
}

struct VideoSplitRequest: Sendable, Equatable {
    let inputURL: URL
    let outputDirectory: URL
    let mode: VideoSplitMode
    let segmentDurationSeconds: Double
    let targetChunkSizeMB: Double
    let frameAccurateReencode: Bool
    let existingFileHandling: ExistingFileHandling

    init(
        inputURL: URL,
        outputDirectory: URL,
        mode: VideoSplitMode = .byDuration,
        segmentDurationSeconds: Double = 30.0,
        targetChunkSizeMB: Double = 25.0,
        frameAccurateReencode: Bool = false,
        existingFileHandling: ExistingFileHandling = .createUnique
    ) {
        self.inputURL = inputURL
        self.outputDirectory = outputDirectory
        self.mode = mode
        self.segmentDurationSeconds = segmentDurationSeconds
        self.targetChunkSizeMB = targetChunkSizeMB
        self.frameAccurateReencode = frameAccurateReencode
        self.existingFileHandling = existingFileHandling
    }
}

struct VideoSpeedRequest: Sendable, Equatable {
    let inputURL: URL
    let outputDirectory: URL
    let speedMultiplier: Double
    let muteAudio: Bool
    let existingFileHandling: ExistingFileHandling

    init(
        inputURL: URL,
        outputDirectory: URL,
        speedMultiplier: Double = 2.0,
        muteAudio: Bool = false,
        existingFileHandling: ExistingFileHandling = .createUnique
    ) {
        self.inputURL = inputURL
        self.outputDirectory = outputDirectory
        self.speedMultiplier = speedMultiplier
        self.muteAudio = muteAudio
        self.existingFileHandling = existingFileHandling
    }
}

// MARK: - Video Split & Speed Engine

enum VideoSplitAndSpeedEngine: Sendable {

    private static let logger = Logger(subsystem: "com.localconvert.app", category: "VideoSplitAndSpeedEngine")
    private static let posixLocale = Locale(identifier: "en_US_POSIX")
    private static let minSpeed: Double = 0.25
    private static let maxSpeed: Double = 4.0

    // MARK: - Pure Testable Helpers

    /// Decomposes a speed multiplier clamped to `0.25...4.0` into a chain of valid FFmpeg `atempo` filters,
    /// where each individual stage lies within `[0.5, 2.0]`.
    static func chainedAtempoFilter(for speed: Double) -> String {
        let safeSpeed = speed.isFinite ? speed : 1.0
        var remaining = min(maxSpeed, max(minSpeed, safeSpeed))
        var stages: [Double] = []

        while remaining < 0.5 - 1e-9 {
            stages.append(0.5)
            remaining /= 0.5
        }
        while remaining > 2.0 + 1e-9 {
            stages.append(2.0)
            remaining /= 2.0
        }
        let clampedFinal = min(2.0, max(0.5, remaining))
        stages.append(clampedFinal)

        return stages
            .map { "atempo=\(String(format: "%.4f", locale: posixLocale, $0))" }
            .joined(separator: ",")
    }

    /// Computes the segment duration (in seconds) for splitting by duration or by target chunk size in MB.
    static func computeSegmentDurationSeconds(for request: VideoSplitRequest, mediaInfo: MediaInfo) throws -> Double {
        guard mediaInfo.duration.isFinite, mediaInfo.duration > 0 else {
            throw ConversionError.invalidInput(
                "Cannot determine video duration for '\(request.inputURL.lastPathComponent)'."
            )
        }

        switch request.mode {
        case .byDuration:
            guard request.segmentDurationSeconds.isFinite, request.segmentDurationSeconds >= 1.0 else {
                throw ConversionError.invalidInput("Segment duration must be at least 1 second.")
            }
            return min(request.segmentDurationSeconds, mediaInfo.duration)

        case .byTargetSizeMB:
            guard request.targetChunkSizeMB.isFinite, request.targetChunkSizeMB >= 1.0 else {
                throw ConversionError.invalidInput("Target chunk size must be at least 1 MB.")
            }

            let bytesPerSecond: Double
            if let fileSize = mediaInfo.fileSize, fileSize > 0 {
                bytesPerSecond = Double(fileSize) / mediaInfo.duration
            } else {
                bytesPerSecond = Double(mediaInfo.bitRate ?? 0) / 8.0
            }

            guard bytesPerSecond.isFinite, bytesPerSecond > 0 else {
                throw ConversionError.invalidInput(
                    "Unable to determine media bitrate for '\(request.inputURL.lastPathComponent)'."
                )
            }

            let targetPayloadBytes = request.targetChunkSizeMB * 1_048_576.0 * 0.95
            let targetDuration = targetPayloadBytes / bytesPerSecond
            return max(1.0, targetDuration)
        }
    }

    // MARK: - Video Split

    /// Splits a video into multiple sequential chunk files using either fast lossless copy or frame-accurate re-encoding.
    static func splitVideo(
        _ request: VideoSplitRequest,
        progress: @escaping @Sendable (ConversionProgress) -> Void = { _ in }
    ) async throws -> VideoToolboxOperationResult {
        try Task.checkCancellation()
        guard FileManager.default.fileExists(atPath: request.inputURL.path) else {
            throw ConversionError.inputFileNotFound(request.inputURL)
        }
        try OutputReservationCoordinator.validateWritableDirectory(request.outputDirectory)

        let (ffmpeg, ffprobe) = try await VideoToolboxEngine.resolveTools()
        progress(.determinate(0.08, message: String(localized: "Inspecting video stream...")))
        let info = try await MediaProbe.probe(url: request.inputURL, ffprobePath: ffprobe)
        guard info.hasRealVideo, info.duration.isFinite, info.duration > 0 else {
            throw ConversionError.invalidInput("'\(request.inputURL.lastPathComponent)' does not contain a valid video stream.")
        }

        let segDuration = try computeSegmentDurationSeconds(for: request, mediaInfo: info)
        let segStr = String(format: "%.3f", locale: posixLocale, segDuration)

        let scratchDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("LocalConvert-Split-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: scratchDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: scratchDir) }

        let losslessExt = preferredLosslessExtension(for: request.inputURL)
        var effectiveExtension = request.frameAccurateReencode ? "mp4" : losslessExt
        let activeOutputDir: URL

        if !request.frameAccurateReencode {
            let fastDir = scratchDir.appendingPathComponent("fast", isDirectory: true)
            try FileManager.default.createDirectory(at: fastDir, withIntermediateDirectories: true)
            let pattern = fastDir.appendingPathComponent("part_%03d.\(losslessExt)").path
            let fastArgs = [
                "-hide_banner", "-y",
                "-i", request.inputURL.path,
                "-map", "0:v:0",
                "-map", "0:a?",
                "-c", "copy",
                "-f", "segment",
                "-segment_time", segStr,
                "-reset_timestamps", "1",
                "-segment_start_number", "1",
                "-avoid_negative_ts", "make_zero",
                pattern
            ]

            progress(.determinate(0.35, message: String(localized: "Splitting video losslessly...")))
            do {
                try await VideoToolboxEngine.runFFmpeg(
                    ffmpegPath: ffmpeg,
                    arguments: fastArgs,
                    operationName: "Video split",
                    timeout: 600.0
                )
                let fastChunks = try collectGeneratedChunks(in: fastDir, extension: losslessExt)
                if !fastChunks.isEmpty {
                    activeOutputDir = fastDir
                } else {
                    logger.notice("Fast lossless split produced no chunks; falling back to re-encode split.")
                    effectiveExtension = "mp4"
                    activeOutputDir = try await runReencodeSplit(
                        inputURL: request.inputURL,
                        info: info,
                        segStr: segStr,
                        ffmpeg: ffmpeg,
                        scratchDir: scratchDir,
                        progress: progress
                    )
                }
            } catch let err as ConversionError {
                if case .engineExecutionFailed = err {
                    logger.notice("Fast lossless split failed (\(err.localizedDescription)); falling back to re-encode split.")
                    effectiveExtension = "mp4"
                    activeOutputDir = try await runReencodeSplit(
                        inputURL: request.inputURL,
                        info: info,
                        segStr: segStr,
                        ffmpeg: ffmpeg,
                        scratchDir: scratchDir,
                        progress: progress
                    )
                } else {
                    throw err
                }
            }
        } else {
            effectiveExtension = "mp4"
            activeOutputDir = try await runReencodeSplit(
                inputURL: request.inputURL,
                info: info,
                segStr: segStr,
                ffmpeg: ffmpeg,
                scratchDir: scratchDir,
                progress: progress
            )
        }

        try Task.checkCancellation()
        let chunks = try collectGeneratedChunks(in: activeOutputDir, extension: effectiveExtension)
        guard !chunks.isEmpty else {
            throw ConversionError.engineExecutionFailed("Video split produced no output segments.", underlyingError: nil)
        }

        progress(.determinate(0.80, message: String(localized: "Verifying \(chunks.count) split segments...")))
        for chunk in chunks {
            try Task.checkCancellation()
            guard fileSize(of: chunk) > 0 else {
                throw ConversionError.engineExecutionFailed("Split produced an empty segment file.", underlyingError: nil)
            }
            let chunkInfo = try await MediaProbe.probe(url: chunk, ffprobePath: ffprobe)
            guard chunkInfo.hasRealVideo else {
                throw ConversionError.engineExecutionFailed("Split segment validation failed.", underlyingError: nil)
            }
        }

        let baseName = FileFormat.baseNameByStrippingExtension(from: request.inputURL)
        var committed: [URL] = []
        committed.reserveCapacity(chunks.count)

        do {
            for (idx, chunk) in chunks.enumerated() {
                try Task.checkCancellation()
                let partBaseName = "\(baseName)_part\(String(format: "%02d", idx + 1))"
                let committedURL = try OutputReservationCoordinator.finalizeOutputFile(
                    from: chunk,
                    directory: request.outputDirectory,
                    baseName: partBaseName,
                    extension: effectiveExtension,
                    sourceURL: request.inputURL,
                    policy: request.existingFileHandling
                )
                committed.append(committedURL)
            }
        } catch {
            // Roll back already-committed split parts on partial failure or cancellation.
            for url in committed {
                try? FileManager.default.removeItem(at: url)
            }
            throw error
        }

        let totalBytes = committed.reduce(Int64(0)) { $0 + fileSize(of: $1) }
        progress(.determinate(1.0, message: String(localized: "Split Complete")))

        return VideoToolboxOperationResult(
            primaryOutputURL: committed[0],
            additionalOutputURLs: Array(committed.dropFirst()),
            summary: String(localized: "Split into \(committed.count) segments (\(committed[0].lastPathComponent)…)"),
            outputBytes: totalBytes
        )
    }

    // MARK: - Playback Speed Control

    /// Adjusts video playback speed (`0.25x–4.0x`) using `setpts` and chained `atempo` filters.
    static func adjustSpeed(
        _ request: VideoSpeedRequest,
        progress: @escaping @Sendable (ConversionProgress) -> Void = { _ in }
    ) async throws -> VideoToolboxOperationResult {
        try Task.checkCancellation()
        guard FileManager.default.fileExists(atPath: request.inputURL.path) else {
            throw ConversionError.inputFileNotFound(request.inputURL)
        }
        try OutputReservationCoordinator.validateWritableDirectory(request.outputDirectory)

        let rawSpeed = request.speedMultiplier.isFinite ? request.speedMultiplier : 1.0
        let speed = min(maxSpeed, max(minSpeed, rawSpeed))

        let (ffmpeg, ffprobe) = try await VideoToolboxEngine.resolveTools()
        progress(.determinate(0.10, message: String(localized: "Inspecting video stream...")))
        let info = try await MediaProbe.probe(url: request.inputURL, ffprobePath: ffprobe)
        guard info.hasRealVideo else {
            throw ConversionError.invalidInput("'\(request.inputURL.lastPathComponent)' does not contain a video stream.")
        }

        let scratchDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("LocalConvert-Speed-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: scratchDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: scratchDir) }

        let tempOut = scratchDir.appendingPathComponent("speed.mp4")
        let videoFilter = buildSpeedVideoFilter(speed: speed, stream: info.primaryVideoStream)

        let compressCodecs = await VideoToolboxEngine.availableCompressCodecs()
        let encoders = await VideoToolboxEngine.availableVideoEncoders(ffmpegPath: ffmpeg)
        let prefersHardware = compressCodecs.contains(.h264Hardware)
            && (encoders.isEmpty || encoders.contains("h264_videotoolbox"))
        let primaryEncoder = prefersHardware ? "h264_videotoolbox" : "libx264"

        let includeAudio = info.hasAudio && !request.muteAudio
        let atempoFilter = includeAudio ? chainedAtempoFilter(for: speed) : nil

        func buildArgs(encoder: String) -> [String] {
            var args: [String] = [
                "-hide_banner", "-y",
                "-i", request.inputURL.path,
                "-map", "0:v:0",
                "-vf", videoFilter,
                "-c:v", encoder,
                "-pix_fmt", "yuv420p"
            ]
            if encoder == "h264_videotoolbox" {
                args += ["-q:v", "65"]
            } else {
                args += ["-crf", "20", "-preset", "medium"]
            }

            if let atempoFilter {
                args += [
                    "-map", "0:a:0",
                    "-af", atempoFilter,
                    "-c:a", "aac",
                    "-b:a", "192k"
                ]
            } else {
                args += ["-an"]
            }

            args += ["-movflags", "+faststart", tempOut.path]
            return args
        }

        let speedLabel = String(format: "%.2fx", locale: posixLocale, speed)
        progress(.determinate(0.45, message: String(localized: "Rendering video at \(speedLabel)...")))

        do {
            try await VideoToolboxEngine.runFFmpeg(
                ffmpegPath: ffmpeg,
                arguments: buildArgs(encoder: primaryEncoder),
                operationName: "Video speed adjustment",
                timeout: 600.0
            )
        } catch let err as ConversionError {
            if primaryEncoder == "h264_videotoolbox", encoders.contains("libx264"), case .engineExecutionFailed = err {
                try? FileManager.default.removeItem(at: tempOut)
                progress(.determinate(0.55, message: String(localized: "Retrying speed render with software H.264...")))
                try await VideoToolboxEngine.runFFmpeg(
                    ffmpegPath: ffmpeg,
                    arguments: buildArgs(encoder: "libx264"),
                    operationName: "Video speed adjustment",
                    timeout: 600.0
                )
            } else {
                throw err
            }
        }

        try Task.checkCancellation()
        progress(.determinate(0.88, message: String(localized: "Verifying speed-adjusted video...")))

        guard fileSize(of: tempOut) > 0 else {
            throw ConversionError.engineExecutionFailed("Speed adjustment produced an empty file.", underlyingError: nil)
        }
        let outInfo = try await MediaProbe.probe(url: tempOut, ffprobePath: ffprobe)
        guard outInfo.hasRealVideo else {
            throw ConversionError.engineExecutionFailed("Speed-adjusted output video validation failed.", underlyingError: nil)
        }

        let base = FileFormat.baseNameByStrippingExtension(from: request.inputURL)
        let committedURL = try OutputReservationCoordinator.finalizeOutputFile(
            from: tempOut,
            directory: request.outputDirectory,
            baseName: "\(base)_speed",
            extension: "mp4",
            sourceURL: request.inputURL,
            policy: request.existingFileHandling
        )

        progress(.determinate(1.0, message: String(localized: "Speed Adjustment Complete")))
        return VideoToolboxOperationResult(
            primaryOutputURL: committedURL,
            additionalOutputURLs: [],
            summary: String(localized: "Exported \(speedLabel) video to \(committedURL.lastPathComponent)"),
            outputBytes: fileSize(of: committedURL)
        )
    }

    // MARK: - Private Helpers

    private static func runReencodeSplit(
        inputURL: URL,
        info: MediaInfo,
        segStr: String,
        ffmpeg: String,
        scratchDir: URL,
        progress: @escaping @Sendable (ConversionProgress) -> Void
    ) async throws -> URL {
        let reencodeDir = scratchDir.appendingPathComponent("reencode", isDirectory: true)
        try FileManager.default.createDirectory(at: reencodeDir, withIntermediateDirectories: true)

        let compressCodecs = await VideoToolboxEngine.availableCompressCodecs()
        let encoders = await VideoToolboxEngine.availableVideoEncoders(ffmpegPath: ffmpeg)
        let prefersHardware = compressCodecs.contains(.h264Hardware)
            && (encoders.isEmpty || encoders.contains("h264_videotoolbox"))
        let primaryEncoder = prefersHardware ? "h264_videotoolbox" : "libx264"

        let scaleFilter = buildEvenScaleFilter(stream: info.primaryVideoStream)

        func buildArgs(encoder: String, inDirectory: URL) -> [String] {
            let pattern = inDirectory.appendingPathComponent("part_%03d.mp4").path
            var args: [String] = [
                "-hide_banner", "-y",
                "-i", inputURL.path,
                "-map", "0:v:0"
            ]
            if info.hasAudio {
                args += ["-map", "0:a:0"]
            }
            args += [
                "-vf", scaleFilter,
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
            args += [
                "-force_key_frames", "expr:gte(t,n_forced*\(segStr))",
                "-f", "segment",
                "-segment_time", segStr,
                "-reset_timestamps", "1",
                "-segment_start_number", "1",
                pattern
            ]
            return args
        }

        progress(.determinate(0.45, message: String(localized: "Splitting video with frame-accurate re-encode...")))
        do {
            try await VideoToolboxEngine.runFFmpeg(
                ffmpegPath: ffmpeg,
                arguments: buildArgs(encoder: primaryEncoder, inDirectory: reencodeDir),
                operationName: "Video split (re-encode)",
                timeout: 600.0
            )
            return reencodeDir
        } catch let err as ConversionError {
            if primaryEncoder == "h264_videotoolbox", encoders.contains("libx264"), case .engineExecutionFailed = err {
                let fallbackDir = scratchDir.appendingPathComponent("reencode_x264", isDirectory: true)
                try FileManager.default.createDirectory(at: fallbackDir, withIntermediateDirectories: true)
                progress(.determinate(0.55, message: String(localized: "Retrying split with software H.264...")))
                try await VideoToolboxEngine.runFFmpeg(
                    ffmpegPath: ffmpeg,
                    arguments: buildArgs(encoder: "libx264", inDirectory: fallbackDir),
                    operationName: "Video split (re-encode)",
                    timeout: 600.0
                )
                return fallbackDir
            } else {
                throw err
            }
        }
    }

    private static func buildEvenScaleFilter(stream: MediaStreamInfo?) -> String {
        if let stream,
           let rawW = stream.displayWidth ?? stream.width,
           let rawH = stream.displayHeight ?? stream.height,
           rawW > 0, rawH > 0 {
            let evenW = MediaStreamInfo.evenDimension(rawW)
            let evenH = MediaStreamInfo.evenDimension(rawH)
            return "scale=\(evenW):\(evenH),format=yuv420p"
        }
        return "scale=trunc(iw/2)*2:trunc(ih/2)*2,format=yuv420p"
    }

    private static func buildSpeedVideoFilter(speed: Double, stream: MediaStreamInfo?) -> String {
        let ptsFactor = String(format: "%.6f", locale: posixLocale, 1.0 / speed)
        return "setpts=\(ptsFactor)*PTS,\(buildEvenScaleFilter(stream: stream))"
    }

    private static func preferredLosslessExtension(for url: URL) -> String {
        let ext = url.pathExtension.lowercased()
        if ["mp4", "mov", "mkv", "m4v"].contains(ext) {
            return ext
        }
        return "mp4"
    }

    private static func collectGeneratedChunks(in directory: URL, extension ext: String) throws -> [URL] {
        let contents = try FileManager.default.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.isRegularFileKey],
            options: [.skipsHiddenFiles]
        )
        return contents
            .filter { $0.pathExtension.lowercased() == ext.lowercased() }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    private static func fileSize(of url: URL) -> Int64 {
        (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int64) ?? 0
    }
}
