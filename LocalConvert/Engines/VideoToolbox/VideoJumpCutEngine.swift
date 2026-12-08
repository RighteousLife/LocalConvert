import Foundation
import os.log

// MARK: - Video Jump-Cut Models

struct VideoSilenceInterval: Sendable, Equatable, Identifiable {
    let id: UUID
    let startSeconds: Double
    let endSeconds: Double
    let durationSeconds: Double

    init(
        id: UUID = UUID(),
        startSeconds: Double,
        endSeconds: Double,
        durationSeconds: Double
    ) {
        self.id = id
        self.startSeconds = startSeconds
        self.endSeconds = endSeconds
        self.durationSeconds = durationSeconds
    }
}

struct VideoSpeechSegment: Sendable, Equatable, Identifiable {
    let id: UUID
    let startSeconds: Double
    let endSeconds: Double
    let durationSeconds: Double

    init(
        id: UUID = UUID(),
        startSeconds: Double,
        endSeconds: Double,
        durationSeconds: Double
    ) {
        self.id = id
        self.startSeconds = startSeconds
        self.endSeconds = endSeconds
        self.durationSeconds = durationSeconds
    }
}

struct VideoJumpCutAnalysis: Sendable, Equatable {
    let sourceDurationSeconds: Double
    let silenceIntervals: [VideoSilenceInterval]
    let keptSegments: [VideoSpeechSegment]
    let estimatedOutputDurationSeconds: Double
    let estimatedTimeSavedSeconds: Double
}

struct VideoJumpCutRequest: Sendable, Equatable {
    let inputURL: URL
    let outputDirectory: URL
    let noiseThresholdDB: Double
    let minSilenceDurationSeconds: Double
    let paddingMarginSeconds: Double
    let existingFileHandling: ExistingFileHandling

    init(
        inputURL: URL,
        outputDirectory: URL,
        noiseThresholdDB: Double = -35.0,
        minSilenceDurationSeconds: Double = 0.5,
        paddingMarginSeconds: Double = 0.1,
        existingFileHandling: ExistingFileHandling = .createUnique
    ) {
        self.inputURL = inputURL
        self.outputDirectory = outputDirectory
        self.noiseThresholdDB = noiseThresholdDB
        self.minSilenceDurationSeconds = minSilenceDurationSeconds
        self.paddingMarginSeconds = paddingMarginSeconds
        self.existingFileHandling = existingFileHandling
    }
}

// MARK: - Video Jump-Cut Engine

enum VideoJumpCutEngine: Sendable {

    private static let logger = Logger(subsystem: "com.localconvert.app", category: "VideoJumpCutEngine")
    private static let posixLocale = Locale(identifier: "en_US_POSIX")
    private static let mergeGapToleranceSeconds: Double = 0.02
    private static let minimumKeptSegmentSeconds: Double = 0.02

    // MARK: - Pure Log Parser

    /// Parses FFmpeg `silencedetect` stderr output into silence intervals and padded, merged speech segments.
    static func parseSilenceDetectLog(
        _ log: String,
        totalDuration: Double,
        paddingMarginSeconds: Double
    ) -> VideoJumpCutAnalysis {
        let safeTotal = (totalDuration.isFinite && totalDuration > 0) ? totalDuration : 0
        guard safeTotal > 0 else {
            return VideoJumpCutAnalysis(
                sourceDurationSeconds: 0,
                silenceIntervals: [],
                keptSegments: [],
                estimatedOutputDurationSeconds: 0,
                estimatedTimeSavedSeconds: 0
            )
        }

        let safePadding = (paddingMarginSeconds.isFinite && paddingMarginSeconds > 0) ? paddingMarginSeconds : 0

        var openSilenceStart: Double? = nil
        var rawSilences: [(start: Double, end: Double)] = []

        for rawLine in log.split(whereSeparator: \.isNewline) {
            let line = String(rawLine)

            if let startVal = extractMetricValue(named: "silence_start", in: line) {
                let clampedStart = min(safeTotal, max(0, startVal))
                if openSilenceStart == nil {
                    openSilenceStart = clampedStart
                }
            }

            if let endVal = extractMetricValue(named: "silence_end", in: line) {
                let clampedEnd = min(safeTotal, max(0, endVal))
                let inferredStart: Double
                if let pendingStart = openSilenceStart {
                    inferredStart = pendingStart
                    openSilenceStart = nil
                } else if let durVal = extractMetricValue(named: "silence_duration", in: line), durVal > 0 {
                    inferredStart = max(0, clampedEnd - durVal)
                } else {
                    inferredStart = clampedEnd
                }

                let clampedStart = min(clampedEnd, max(0, inferredStart))
                if clampedEnd - clampedStart > 0.0001 {
                    rawSilences.append((start: clampedStart, end: clampedEnd))
                }
            }
        }

        // Handle unclosed trailing silence_start up to totalDuration.
        if let trailingStart = openSilenceStart {
            let clampedStart = min(safeTotal, max(0, trailingStart))
            if safeTotal - clampedStart > 0.0001 {
                rawSilences.append((start: clampedStart, end: safeTotal))
            }
        }

        // Sort and coalesce overlapping raw silence intervals.
        let mergedRawSilences = coalesceIntervals(rawSilences, gapTolerance: 0.0)
        let silenceIntervals = mergedRawSilences.map { interval in
            VideoSilenceInterval(
                startSeconds: interval.start,
                endSeconds: interval.end,
                durationSeconds: max(0, interval.end - interval.start)
            )
        }

        // Derive non-silent speech intervals as the complement of silence intervals within [0, safeTotal].
        var rawSpeech: [(start: Double, end: Double)] = []
        var cursor = 0.0
        for silence in silenceIntervals {
            if silence.startSeconds > cursor + 0.0001 {
                rawSpeech.append((start: cursor, end: silence.startSeconds))
            }
            cursor = max(cursor, silence.endSeconds)
        }
        if safeTotal > cursor + 0.0001 {
            rawSpeech.append((start: cursor, end: safeTotal))
        }

        // Expand each speech interval by padding margin, clamp to [0, safeTotal], and merge nearby segments.
        let paddedSpeech = rawSpeech.map { speech in
            (
                start: max(0, speech.start - safePadding),
                end: min(safeTotal, speech.end + safePadding)
            )
        }
        let mergedSpeech = coalesceIntervals(paddedSpeech, gapTolerance: mergeGapToleranceSeconds)
        let keptSegments = mergedSpeech.compactMap { seg -> VideoSpeechSegment? in
            let clampedStart = min(safeTotal, max(0, seg.start))
            let clampedEnd = min(safeTotal, max(clampedStart, seg.end))
            let duration = clampedEnd - clampedStart
            guard duration > minimumKeptSegmentSeconds else { return nil }
            return VideoSpeechSegment(
                startSeconds: clampedStart,
                endSeconds: clampedEnd,
                durationSeconds: duration
            )
        }

        let estimatedOutput = min(
            safeTotal,
            keptSegments.reduce(0.0) { $0 + $1.durationSeconds }
        )
        let estimatedSaved = max(0.0, safeTotal - estimatedOutput)

        return VideoJumpCutAnalysis(
            sourceDurationSeconds: safeTotal,
            silenceIntervals: silenceIntervals,
            keptSegments: keptSegments,
            estimatedOutputDurationSeconds: estimatedOutput,
            estimatedTimeSavedSeconds: estimatedSaved
        )
    }

    // MARK: - Silence Detection

    static func analyzeSilence(
        inputURL: URL,
        noiseThresholdDB: Double = -35.0,
        minSilenceDurationSeconds: Double = 0.5,
        paddingMarginSeconds: Double = 0.1
    ) async throws -> VideoJumpCutAnalysis {
        try Task.checkCancellation()
        guard FileManager.default.fileExists(atPath: inputURL.path) else {
            throw ConversionError.inputFileNotFound(inputURL)
        }

        let (ffmpeg, ffprobe) = try await VideoToolboxEngine.resolveTools()
        let info = try await MediaProbe.probe(url: inputURL, ffprobePath: ffprobe)
        guard info.hasAudio else {
            throw ConversionError.invalidInput(
                "'\(inputURL.lastPathComponent)' does not contain an audio stream for silence detection."
            )
        }

        let safeDB = min(-5.0, max(-90.0, noiseThresholdDB.isFinite ? noiseThresholdDB : -35.0))
        let safeMinDur = max(0.05, min(30.0, minSilenceDurationSeconds.isFinite ? minSilenceDurationSeconds : 0.5))
        let safePadding = max(0.0, min(5.0, paddingMarginSeconds.isFinite ? paddingMarginSeconds : 0.1))

        let dbString = String(format: "%.1f", locale: posixLocale, safeDB)
        let durString = String(format: "%.3f", locale: posixLocale, safeMinDur)

        let process = Process()
        process.executableURL = URL(fileURLWithPath: ffmpeg)
        process.arguments = [
            "-hide_banner",
            "-nostats",
            "-i", inputURL.path,
            "-af", "silencedetect=noise=\(dbString)dB:d=\(durString)",
            "-f", "null", "-"
        ]

        let output: ProcessExecutionOutput
        do {
            output = try await AsyncProcessRunner.run(process, stdin: .nullDevice, timeout: 300.0)
        } catch is CancellationError {
            throw ConversionError.cancelled
        } catch let timeoutErr as ProcessTimeoutError {
            throw ConversionError.engineExecutionFailed(
                "Silence analysis timed out after \(Int(timeoutErr.timeoutSeconds)) seconds.",
                underlyingError: timeoutErr.localizedDescription
            )
        }

        try Task.checkCancellation()

        let stderrText = String(data: output.stderr, encoding: .utf8) ?? ""
        guard output.terminationStatus == 0 else {
            logger.error("Silence analysis failed: \(stderrText)")
            throw ConversionError.engineExecutionFailed("Silence analysis failed.", underlyingError: stderrText)
        }

        let totalDuration = info.duration > 0
            ? info.duration
            : (info.primaryAudioStream?.duration ?? info.primaryVideoStream?.duration ?? 0)

        return parseSilenceDetectLog(
            stderrText,
            totalDuration: totalDuration,
            paddingMarginSeconds: safePadding
        )
    }

    // MARK: - Jump-Cut Export

    static func exportJumpCut(
        _ request: VideoJumpCutRequest,
        precomputedAnalysis: VideoJumpCutAnalysis? = nil,
        progress: (@Sendable (ConversionProgress) -> Void)? = nil
    ) async throws -> VideoToolboxOperationResult {
        try Task.checkCancellation()
        guard FileManager.default.fileExists(atPath: request.inputURL.path) else {
            throw ConversionError.inputFileNotFound(request.inputURL)
        }
        try OutputReservationCoordinator.validateWritableDirectory(request.outputDirectory)

        let (ffmpeg, ffprobe) = try await VideoToolboxEngine.resolveTools()
        progress?(.determinate(0.08, message: String(localized: "Inspecting video and audio streams...")))
        let info = try await MediaProbe.probe(url: request.inputURL, ffprobePath: ffprobe)
        guard info.hasRealVideo else {
            throw ConversionError.invalidInput("'\(request.inputURL.lastPathComponent)' does not contain a video stream.")
        }
        guard info.hasAudio else {
            throw ConversionError.invalidInput(
                "'\(request.inputURL.lastPathComponent)' does not contain an audio stream for jump-cut silence removal."
            )
        }

        let analysis: VideoJumpCutAnalysis
        if let precomputedAnalysis {
            analysis = precomputedAnalysis
        } else {
            progress?(.determinate(0.20, message: String(localized: "Analyzing silence intervals...")))
            analysis = try await analyzeSilence(
                inputURL: request.inputURL,
                noiseThresholdDB: request.noiseThresholdDB,
                minSilenceDurationSeconds: request.minSilenceDurationSeconds,
                paddingMarginSeconds: request.paddingMarginSeconds
            )
        }

        try Task.checkCancellation()
        guard !analysis.keptSegments.isEmpty else {
            throw ConversionError.invalidInput(
                "No non-silent speech segments were detected in '\(request.inputURL.lastPathComponent)'."
            )
        }

        let scratchDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("LocalConvert-VTJumpCut-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: scratchDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: scratchDir) }

        let filterScript = buildFilterComplexScript(segments: analysis.keptSegments)

        let compressCodecs = await VideoToolboxEngine.availableCompressCodecs()
        let encoders = await VideoToolboxEngine.availableVideoEncoders(ffmpegPath: ffmpeg)
        let prefersHardware = compressCodecs.contains(.h264Hardware)
            && (encoders.isEmpty || encoders.contains("h264_videotoolbox"))
        let primaryEncoder = prefersHardware ? "h264_videotoolbox" : "libx264"

        let tempOut = scratchDir.appendingPathComponent("jumpcut.mp4")

        func buildArgs(encoder: String) -> [String] {
            var args: [String] = [
                "-y",
                "-i", request.inputURL.path,
                "-filter_complex", filterScript,
                "-map", "[outv]",
                "-map", "[outa]",
                "-c:v", encoder,
                "-pix_fmt", "yuv420p"
            ]
            if encoder == "h264_videotoolbox" {
                args += ["-q:v", "65"]
            } else {
                args += ["-crf", "20", "-preset", "medium"]
            }
            args += [
                "-c:a", "aac",
                "-b:a", "192k",
                "-movflags", "+faststart",
                tempOut.path
            ]
            return args
        }

        progress?(.determinate(0.48, message: String(localized: "Trimming & stitching speech segments...")))
        do {
            try await VideoToolboxEngine.runFFmpeg(
                ffmpegPath: ffmpeg,
                arguments: buildArgs(encoder: primaryEncoder),
                operationName: "Video jump-cut export",
                timeout: 600.0
            )
        } catch let err as ConversionError {
            if primaryEncoder == "h264_videotoolbox", encoders.contains("libx264"), case .engineExecutionFailed = err {
                try? FileManager.default.removeItem(at: tempOut)
                progress?(.determinate(0.55, message: String(localized: "Retrying jump-cut export with software H.264...")))
                try await VideoToolboxEngine.runFFmpeg(
                    ffmpegPath: ffmpeg,
                    arguments: buildArgs(encoder: "libx264"),
                    operationName: "Video jump-cut export",
                    timeout: 600.0
                )
            } else {
                throw err
            }
        }

        try Task.checkCancellation()
        progress?(.determinate(0.88, message: String(localized: "Verifying exported video...")))

        let outBytes = fileSize(of: tempOut)
        guard outBytes > 0 else {
            throw ConversionError.engineExecutionFailed("Jump-cut export produced an empty file.", underlyingError: nil)
        }
        let outInfo = try await MediaProbe.probe(url: tempOut, ffprobePath: ffprobe)
        guard outInfo.hasRealVideo else {
            throw ConversionError.engineExecutionFailed("Jump-cut output video validation failed.", underlyingError: nil)
        }

        let baseName = "\(FileFormat.baseNameByStrippingExtension(from: request.inputURL))_jumpcut"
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
        let savedText = String(format: "%.1fs", locale: posixLocale, analysis.estimatedTimeSavedSeconds)
        progress?(.determinate(1.0, message: String(localized: "Jump-Cut Complete")))

        return VideoToolboxOperationResult(
            primaryOutputURL: committedURL,
            additionalOutputURLs: [],
            summary: String(localized: "Removed \(analysis.silenceIntervals.count) silences (\(savedText) saved) into \(committedURL.lastPathComponent)"),
            outputBytes: fileSize(of: committedURL)
        )
    }

    // MARK: - Private Helpers

    private static func buildFilterComplexScript(segments: [VideoSpeechSegment]) -> String {
        var lines: [String] = []
        lines.reserveCapacity(segments.count + 2)
        var concatPairs: [String] = []
        concatPairs.reserveCapacity(segments.count)

        for (index, segment) in segments.enumerated() {
            let startStr = String(format: "%.6f", locale: posixLocale, segment.startSeconds)
            let endStr = String(format: "%.6f", locale: posixLocale, segment.endSeconds)
            lines.append(
                "[0:v]trim=start=\(startStr):end=\(endStr),setpts=PTS-STARTPTS[v\(index)];" +
                "[0:a]atrim=start=\(startStr):end=\(endStr),asetpts=PTS-STARTPTS[a\(index)];"
            )
            concatPairs.append("[v\(index)][a\(index)]")
        }

        let tail = "\(concatPairs.joined())concat=n=\(segments.count):v=1:a=1[vc][outa];" +
            "[vc]scale=trunc(iw/2)*2:trunc(ih/2)*2[outv]"
        lines.append(tail)
        return lines.joined(separator: "")
    }

    private static func extractMetricValue(named key: String, in line: String) -> Double? {
        guard let keyRange = line.range(of: "\(key):") else { return nil }
        let suffix = line[keyRange.upperBound...]
        let trimmed = suffix.drop(while: { $0.isWhitespace })
        let token = trimmed.prefix(while: { ch in
            ch.isNumber || ch == "." || ch == "-" || ch == "+" || ch == "e" || ch == "E"
        })
        guard !token.isEmpty, let value = Double(token), value.isFinite else { return nil }
        return value
    }

    private static func coalesceIntervals(
        _ intervals: [(start: Double, end: Double)],
        gapTolerance: Double
    ) -> [(start: Double, end: Double)] {
        guard !intervals.isEmpty else { return [] }
        let sorted = intervals.sorted { lhs, rhs in
            if lhs.start == rhs.start { return lhs.end < rhs.end }
            return lhs.start < rhs.start
        }
        var merged: [(start: Double, end: Double)] = [sorted[0]]
        for item in sorted.dropFirst() {
            let lastIndex = merged.count - 1
            if item.start <= merged[lastIndex].end + gapTolerance {
                merged[lastIndex].end = max(merged[lastIndex].end, item.end)
            } else {
                merged.append(item)
            }
        }
        return merged
    }

    private static func fileSize(of url: URL) -> Int64 {
        (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int64) ?? 0
    }
}
