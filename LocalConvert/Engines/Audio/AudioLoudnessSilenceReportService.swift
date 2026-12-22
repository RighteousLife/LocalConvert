import Foundation

// MARK: - Batch LUFS & Silence Report Models

enum AudioBatchEntryStatus: String, Codable, Sendable {
    case measured
    case failed
    case cancelled
}

struct AudioSilenceIntervalRecord: Codable, Equatable, Sendable {
    let startSeconds: Double
    let endSeconds: Double
    let durationSeconds: Double
}

struct AudioBatchLoudnessSilenceEntry: Codable, Equatable, Sendable, Identifiable {
    let id: String
    let fileName: String
    let relativeOrDisplayPath: String
    let status: AudioBatchEntryStatus
    let durationSeconds: Double?
    let integratedLUFS: Double?
    let truePeakDBTP: Double?
    let loudnessRangeLU: Double?
    let maxVolumeDB: Double?
    let meanVolumeDB: Double?
    let silenceCount: Int
    let totalSilenceSeconds: Double
    let silenceIntervals: [AudioSilenceIntervalRecord]
    let errorReason: String?

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(fileName, forKey: .fileName)
        try c.encode(relativeOrDisplayPath, forKey: .relativeOrDisplayPath)
        try c.encode(status, forKey: .status)
        try c.encode(durationSeconds, forKey: .durationSeconds)
        try c.encode(integratedLUFS, forKey: .integratedLUFS)
        try c.encode(truePeakDBTP, forKey: .truePeakDBTP)
        try c.encode(loudnessRangeLU, forKey: .loudnessRangeLU)
        try c.encode(maxVolumeDB, forKey: .maxVolumeDB)
        try c.encode(meanVolumeDB, forKey: .meanVolumeDB)
        try c.encode(silenceCount, forKey: .silenceCount)
        try c.encode(totalSilenceSeconds, forKey: .totalSilenceSeconds)
        try c.encode(silenceIntervals, forKey: .silenceIntervals)
        try c.encode(errorReason, forKey: .errorReason)
    }
}

struct AudioBatchLoudnessSilenceDeterministicPayload: Codable, Equatable, Sendable {
    let schemaVersion: Int
    let silenceThresholdDB: Double
    let silenceMinDurationSeconds: Double
    let entries: [AudioBatchLoudnessSilenceEntry]
}

struct AudioBatchLoudnessSilenceReport: Codable, Equatable, Sendable {
    static let currentSchemaVersion = 1

    let schemaVersion: Int
    let generatedAtISO8601: String
    let silenceThresholdDB: Double
    let silenceMinDurationSeconds: Double
    let entries: [AudioBatchLoudnessSilenceEntry]

    func deterministicPayload() -> AudioBatchLoudnessSilenceDeterministicPayload {
        let sortedEntries = entries.sorted {
            if $0.fileName != $1.fileName { return $0.fileName < $1.fileName }
            return $0.relativeOrDisplayPath < $1.relativeOrDisplayPath
        }
        return AudioBatchLoudnessSilenceDeterministicPayload(
            schemaVersion: schemaVersion,
            silenceThresholdDB: silenceThresholdDB,
            silenceMinDurationSeconds: silenceMinDurationSeconds,
            entries: sortedEntries
        )
    }

    var measuredCount: Int { entries.filter { $0.status == .measured }.count }
    var failedCount: Int { entries.filter { $0.status == .failed }.count }
    var cancelledCount: Int { entries.filter { $0.status == .cancelled }.count }
}

struct AudioBatchReportExportResult: Sendable {
    let report: AudioBatchLoudnessSilenceReport
    let jsonURL: URL
    let csvURL: URL
}

struct AudioBatchReportOptions: Sendable {
    let silenceThresholdDB: Double
    let silenceMinDurationSeconds: Double
    let timeoutSecondsPerFile: TimeInterval

    init(
        silenceThresholdDB: Double = -40.0,
        silenceMinDurationSeconds: Double = 0.5,
        timeoutSecondsPerFile: TimeInterval = 120.0
    ) {
        self.silenceThresholdDB = max(-90.0, min(-5.0, silenceThresholdDB))
        self.silenceMinDurationSeconds = max(0.05, min(60.0, silenceMinDurationSeconds))
        self.timeoutSecondsPerFile = max(1.0, min(600.0, timeoutSecondsPerFile))
    }
}

enum AudioBatchReportError: LocalizedError, Sendable {
    case emptyInput
    case ffmpegUnavailable
    case pairedExportFailed(String)

    var errorDescription: String? {
        switch self {
        case .emptyInput:
            return String(localized: "No audio or video files were selected for the LUFS & silence report.")
        case .ffmpegUnavailable:
            return String(localized: "Bundled FFmpeg is required to generate LUFS & silence reports.")
        case .pairedExportFailed(let detail):
            return detail
        }
    }
}

// MARK: - Read-Only Batch LUFS & Silence Report Service

enum AudioLoudnessSilenceReportService {
    private static let posixLocale = Locale(identifier: "en_US_POSIX")

    /// Builds strictly read-only FFmpeg arguments targeting the null muxer (`-f null -`).
    /// Never specifies an output file path or metadata-writing option.
    static func buildReadOnlyMeasurementArguments(
        inputURL: URL,
        silenceThresholdDB: Double,
        silenceMinDurationSeconds: Double
    ) -> [String] {
        let noiseStr = formatPOSIX(silenceThresholdDB, decimals: 1)
        let durStr = formatPOSIX(silenceMinDurationSeconds, decimals: 3)
        let filterChain = "silencedetect=noise=\(noiseStr)dB:d=\(durStr),ebur128=peak=true,volumedetect,loudnorm=I=-16:TP=-1.5:LRA=11:print_format=json"
        return [
            "-hide_banner",
            "-nostats",
            "-i", inputURL.path,
            "-vn",
            "-sn",
            "-dn",
            "-af", filterChain,
            "-f", "null",
            "-"
        ]
    }

    static func finiteOrNil(_ value: Double?) -> Double? {
        guard let value, value.isFinite else { return nil }
        return value
    }

    static func formatPOSIX(_ value: Double, decimals: Int = 2) -> String {
        guard value.isFinite else { return "" }
        return String(format: "%.\(decimals)f", locale: posixLocale, value)
    }

    static func formatOptionalPOSIX(_ value: Double?, decimals: Int = 2) -> String {
        guard let value, value.isFinite else { return "" }
        return formatPOSIX(value, decimals: decimals)
    }

    /// Escapes a CSV **text** cell per RFC-4180 and neutralizes spreadsheet formula-injection
    /// prefixes (`=`, `+`, `-`, `@`, `\t`, `\r`) with a leading single quote `'`.
    /// Do NOT call this on legitimate numeric columns (use `formatOptionalPOSIX` instead).
    static func escapeCSVTextCell(_ raw: String) -> String {
        var neutralized = raw
        if let first = neutralized.unicodeScalars.first {
            switch first {
            case "=", "+", "-", "@", "\t", "\r":
                neutralized = "'" + neutralized
            default:
                break
            }
        }
        let needsQuotes = neutralized.contains(",") || neutralized.contains("\"") || neutralized.contains("\n") || neutralized.contains("\r")
        if needsQuotes {
            let escaped = neutralized.replacingOccurrences(of: "\"", with: "\"\"")
            return "\"\(escaped)\""
        }
        return neutralized
    }

    static func encodeJSON(_ report: AudioBatchLoudnessSilenceReport) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(report)
    }

    static func encodeDeterministicJSON(_ report: AudioBatchLoudnessSilenceReport) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(report.deterministicPayload())
    }

    static func encodeCSV(_ report: AudioBatchLoudnessSilenceReport) -> Data {
        let header = [
            "file_name",
            "status",
            "duration_seconds",
            "integrated_lufs",
            "true_peak_dbtp",
            "loudness_range_lu",
            "max_volume_db",
            "mean_volume_db",
            "silence_count",
            "total_silence_seconds",
            "silence_intervals",
            "error_reason"
        ].joined(separator: ",")

        let sortedEntries = report.entries.sorted {
            if $0.fileName != $1.fileName { return $0.fileName < $1.fileName }
            return $0.relativeOrDisplayPath < $1.relativeOrDisplayPath
        }

        var lines: [String] = [header]
        lines.reserveCapacity(sortedEntries.count + 1)

        for entry in sortedEntries {
            let intervalSummary = entry.silenceIntervals.map { interval in
                "\(formatPOSIX(interval.startSeconds, decimals: 3))-\(formatPOSIX(interval.endSeconds, decimals: 3))"
            }.joined(separator: ";")

            let row = [
                escapeCSVTextCell(entry.fileName),
                escapeCSVTextCell(entry.status.rawValue),
                formatOptionalPOSIX(entry.durationSeconds, decimals: 3),
                formatOptionalPOSIX(entry.integratedLUFS, decimals: 2),
                formatOptionalPOSIX(entry.truePeakDBTP, decimals: 2),
                formatOptionalPOSIX(entry.loudnessRangeLU, decimals: 2),
                formatOptionalPOSIX(entry.maxVolumeDB, decimals: 2),
                formatOptionalPOSIX(entry.meanVolumeDB, decimals: 2),
                String(entry.silenceCount),
                formatPOSIX(entry.totalSilenceSeconds, decimals: 3),
                escapeCSVTextCell(intervalSummary),
                escapeCSVTextCell(entry.errorReason ?? "")
            ].joined(separator: ",")
            lines.append(row)
        }

        return Data((lines.joined(separator: "\n") + "\n").utf8)
    }

    /// Parses combined FFmpeg stderr output into a validated batch entry.
    /// Rejects partial/incomplete output rather than reporting a false `.measured` success.
    static func parseEntry(
        id: String,
        fileName: String,
        displayPath: String,
        stderr: String,
        sourceDuration: Double?
    ) -> AudioBatchLoudnessSilenceEntry {
        let loudness = AudioAnalysisService.parseLoudnessMeasurement(from: stderr)
        let hasCompleteMeasurement =
            loudness.integratedLUFS != nil ||
            loudness.loudnormMeasuredInputI != nil ||
            loudness.meanVolumeDB != nil ||
            loudness.maxVolumeDB != nil

        guard hasCompleteMeasurement else {
            return AudioBatchLoudnessSilenceEntry(
                id: id,
                fileName: fileName,
                relativeOrDisplayPath: displayPath,
                status: .failed,
                durationSeconds: finiteOrNil(sourceDuration),
                integratedLUFS: nil,
                truePeakDBTP: nil,
                loudnessRangeLU: nil,
                maxVolumeDB: nil,
                meanVolumeDB: nil,
                silenceCount: 0,
                totalSilenceSeconds: 0.0,
                silenceIntervals: [],
                errorReason: "Incomplete or unreadable FFmpeg loudness measurement output."
            )
        }

        let intervals = AudioAnalysisService.parseSilenceIntervals(
            from: stderr,
            sourceDuration: finiteOrNil(sourceDuration)
        ).map {
            AudioSilenceIntervalRecord(
                startSeconds: $0.start,
                endSeconds: $0.end,
                durationSeconds: $0.duration
            )
        }
        let totalSilence = intervals.reduce(0.0) { $0 + $1.durationSeconds }

        return AudioBatchLoudnessSilenceEntry(
            id: id,
            fileName: fileName,
            relativeOrDisplayPath: displayPath,
            status: .measured,
            durationSeconds: finiteOrNil(sourceDuration),
            integratedLUFS: finiteOrNil(loudness.integratedLUFS),
            truePeakDBTP: finiteOrNil(loudness.truePeakDBTP),
            loudnessRangeLU: finiteOrNil(loudness.loudnessRangeLU),
            maxVolumeDB: finiteOrNil(loudness.maxVolumeDB),
            meanVolumeDB: finiteOrNil(loudness.meanVolumeDB),
            silenceCount: intervals.count,
            totalSilenceSeconds: totalSilence,
            silenceIntervals: intervals,
            errorReason: nil
        )
    }

    static func generateReport(
        urls: [URL],
        options: AudioBatchReportOptions = AudioBatchReportOptions(),
        onProgress: (@Sendable (Int, Int, String) -> Void)? = nil
    ) async throws -> AudioBatchLoudnessSilenceReport {
        guard !urls.isEmpty else {
            throw AudioBatchReportError.emptyInput
        }

        let provider = BundledFFmpegProvider(fallbackToSystem: BundledBinarySecurityPolicy.allowsSystemFallback)
        guard let ffmpegPath = await provider.findFFmpegPath() else {
            throw AudioBatchReportError.ffmpegUnavailable
        }

        var entries: [AudioBatchLoudnessSilenceEntry] = []
        entries.reserveCapacity(urls.count)

        let total = urls.count
        for (index, url) in urls.enumerated() {
            try Task.checkCancellation()
            onProgress?(index, total, url.lastPathComponent)

            let id = "\(index)-\(url.lastPathComponent)"
            let probedDuration: Double? = await probeDurationSeconds(url: url, provider: provider)

            let args = buildReadOnlyMeasurementArguments(
                inputURL: url,
                silenceThresholdDB: options.silenceThresholdDB,
                silenceMinDurationSeconds: options.silenceMinDurationSeconds
            )
            let process = Process()
            process.executableURL = URL(fileURLWithPath: ffmpegPath)
            process.arguments = args

            do {
                let output = try await AsyncProcessRunner.run(
                    process,
                    stdin: .nullDevice,
                    timeout: options.timeoutSecondsPerFile
                )
                try Task.checkCancellation()
                if output.terminationStatus != 0 {
                    let snippet = ErrorDetailsFormatter.sanitize(
                        String(data: output.stderr, encoding: .utf8) ?? "FFmpeg exit code \(output.terminationStatus)"
                    )
                    entries.append(
                        AudioBatchLoudnessSilenceEntry(
                            id: id,
                            fileName: url.lastPathComponent,
                            relativeOrDisplayPath: url.lastPathComponent,
                            status: .failed,
                            durationSeconds: finiteOrNil(probedDuration),
                            integratedLUFS: nil,
                            truePeakDBTP: nil,
                            loudnessRangeLU: nil,
                            maxVolumeDB: nil,
                            meanVolumeDB: nil,
                            silenceCount: 0,
                            totalSilenceSeconds: 0.0,
                            silenceIntervals: [],
                            errorReason: "FFmpeg exit \(output.terminationStatus): \(String(snippet.prefix(240)))"
                        )
                    )
                    continue
                }
                let stderr = String(data: output.stderr, encoding: .utf8) ?? ""
                let entry = parseEntry(
                    id: id,
                    fileName: url.lastPathComponent,
                    displayPath: url.lastPathComponent,
                    stderr: stderr,
                    sourceDuration: probedDuration
                )
                entries.append(entry)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                entries.append(
                    AudioBatchLoudnessSilenceEntry(
                        id: id,
                        fileName: url.lastPathComponent,
                        relativeOrDisplayPath: url.lastPathComponent,
                        status: .failed,
                        durationSeconds: finiteOrNil(probedDuration),
                        integratedLUFS: nil,
                        truePeakDBTP: nil,
                        loudnessRangeLU: nil,
                        maxVolumeDB: nil,
                        meanVolumeDB: nil,
                        silenceCount: 0,
                        totalSilenceSeconds: 0.0,
                        silenceIntervals: [],
                        errorReason: ErrorDetailsFormatter.sanitize(error.localizedDescription)
                    )
                )
            }
        }

        onProgress?(total, total, "")

        let formatter = ISO8601DateFormatter()
        return AudioBatchLoudnessSilenceReport(
            schemaVersion: AudioBatchLoudnessSilenceReport.currentSchemaVersion,
            generatedAtISO8601: formatter.string(from: Date()),
            silenceThresholdDB: options.silenceThresholdDB,
            silenceMinDurationSeconds: options.silenceMinDurationSeconds,
            entries: entries
        )
    }

    /// Writes paired JSON and CSV files atomically with rollback if either write/commit fails.
    /// Guarantees no ambiguous partial-success pair is left on disk.
    static func writePairedReportsAtomically(
        report: AudioBatchLoudnessSilenceReport,
        jsonURL: URL,
        csvURL: URL,
        beforeSecondCommitHook: (() throws -> Void)? = nil
    ) throws {
        let fm = FileManager.default
        let jsonData = try encodeJSON(report)
        let csvData = encodeCSV(report)

        let jsonDir = jsonURL.deletingLastPathComponent()
        let csvDir = csvURL.deletingLastPathComponent()
        try fm.createDirectory(at: jsonDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: csvDir, withIntermediateDirectories: true)

        let token = UUID().uuidString
        let stagedJSON = jsonDir.appendingPathComponent(".\(jsonURL.lastPathComponent).stage-\(token)")
        let stagedCSV = csvDir.appendingPathComponent(".\(csvURL.lastPathComponent).stage-\(token)")
        let backupJSON = jsonDir.appendingPathComponent(".\(jsonURL.lastPathComponent).bak-\(token)")

        var didBackupJSON = false
        var didCommitJSON = false

        defer {
            try? fm.removeItem(at: stagedJSON)
            try? fm.removeItem(at: stagedCSV)
            if didBackupJSON {
                try? fm.removeItem(at: backupJSON)
            }
        }

        do {
            try jsonData.write(to: stagedJSON, options: [.atomic])
            try csvData.write(to: stagedCSV, options: [.atomic])

            if fm.fileExists(atPath: jsonURL.path) {
                try fm.moveItem(at: jsonURL, to: backupJSON)
                didBackupJSON = true
            }
            try fm.moveItem(at: stagedJSON, to: jsonURL)
            didCommitJSON = true

            if let beforeSecondCommitHook {
                try beforeSecondCommitHook()
            }

            if fm.fileExists(atPath: csvURL.path) {
                _ = try fm.replaceItemAt(csvURL, withItemAt: stagedCSV)
            } else {
                try fm.moveItem(at: stagedCSV, to: csvURL)
            }

            if didBackupJSON {
                try? fm.removeItem(at: backupJSON)
                didBackupJSON = false
            }
        } catch {
            if didCommitJSON {
                try? fm.removeItem(at: jsonURL)
                if didBackupJSON && fm.fileExists(atPath: backupJSON.path) {
                    try? fm.moveItem(at: backupJSON, to: jsonURL)
                    didBackupJSON = false
                }
            } else if didBackupJSON && fm.fileExists(atPath: backupJSON.path) {
                try? fm.moveItem(at: backupJSON, to: jsonURL)
                didBackupJSON = false
            }
            throw AudioBatchReportError.pairedExportFailed(
                ErrorDetailsFormatter.sanitize(error.localizedDescription)
            )
        }
    }

    static func generateAndExportPairedReports(
        urls: [URL],
        baseOutputURL: URL,
        options: AudioBatchReportOptions = AudioBatchReportOptions(),
        onProgress: (@Sendable (Int, Int, String) -> Void)? = nil
    ) async throws -> AudioBatchReportExportResult {
        let report = try await generateReport(urls: urls, options: options, onProgress: onProgress)
        let dir = baseOutputURL.deletingLastPathComponent()
        let stem = baseOutputURL.deletingPathExtension().lastPathComponent
        let jsonURL = dir.appendingPathComponent("\(stem).json")
        let csvURL = dir.appendingPathComponent("\(stem).csv")
        try writePairedReportsAtomically(report: report, jsonURL: jsonURL, csvURL: csvURL)
        return AudioBatchReportExportResult(report: report, jsonURL: jsonURL, csvURL: csvURL)
    }

    private static func probeDurationSeconds(url: URL, provider: BundledFFmpegProvider) async -> Double? {
        guard let ffprobePath = await provider.findFFprobePath() else {
            return nil
        }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: ffprobePath)
        process.arguments = [
            "-v", "error",
            "-show_entries", "format=duration",
            "-of", "default=noprint_wrappers=1:nokey=1",
            url.path
        ]
        guard let output = try? await AsyncProcessRunner.run(process, stdin: .nullDevice, timeout: 15.0),
              output.terminationStatus == 0,
              let text = String(data: output.stdout, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines),
              let duration = Double(text),
              duration.isFinite,
              duration >= 0 else {
            return nil
        }
        return duration
    }
}
