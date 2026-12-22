import AppKit
import CryptoKit
import Foundation
import Security
import UniformTypeIdentifiers
import os.log

// MARK: - Diagnostic Bundle Exporter

enum DiagnosticBundleExportError: Error, LocalizedError, Equatable, Sendable {
    case archiveToolUnavailable
    case archiveCreationFailed(String)
    case emptyArchiveProduced
    case redactionVerificationFailed(String)
    case serializationFailed(String)

    var errorDescription: String? {
        switch self {
        case .archiveToolUnavailable:
            return String(localized: "macOS archive utility (/usr/bin/bsdtar) is unavailable.")
        case .archiveCreationFailed(let detail):
            return String(localized: "Failed to package diagnostic bundle: \(detail)")
        case .emptyArchiveProduced:
            return String(localized: "Diagnostic bundle archive was empty.")
        case .redactionVerificationFailed(let detail):
            return String(localized: "Diagnostic bundle failed privacy verification and was not exported: \(detail)")
        case .serializationFailed(let detail):
            return String(localized: "Failed to serialize redacted diagnostic snapshot: \(detail)")
        }
    }
}

struct DiagnosticBundleExportResult: Equatable, Sendable {
    let outputURL: URL
    let includedFiles: [String]
    let fileSizeBytes: Int64
    let createdAt: Date
    let auditReport: DiagnosticZipAuditReport?

    init(
        outputURL: URL,
        includedFiles: [String],
        fileSizeBytes: Int64,
        createdAt: Date,
        auditReport: DiagnosticZipAuditReport? = nil
    ) {
        self.outputURL = outputURL
        self.includedFiles = includedFiles
        self.fileSizeBytes = fileSizeBytes
        self.createdAt = createdAt
        self.auditReport = auditReport
    }
}

struct DiagnosticZipAuditReport: Equatable, Sendable {
    let entryNames: [String]
    let scannedFileCount: Int
    let totalScannedBytes: Int64
    let passedAllChecks: Bool
}

// MARK: - Strict Redaction Policy

/// Structural, recursive, per-export-salted redaction policy for diagnostic bundles.
/// Pseudonymizes filenames with an ephemeral random salt so exports cannot be correlated
/// across bundles, strips paths/credentials/metadata before serialization, and enforces
/// a fail-closed second-pass verification scan over both archive entry names and contents.
struct DiagnosticRedactionPolicy: Sendable {

    let username: String
    let fullUsername: String
    let hostname: String
    let customPaths: [String]
    let extraSecrets: [String]
    private let saltData: Data

    init(
        username: String? = nil,
        fullUsername: String? = nil,
        hostname: String? = nil,
        customPaths: [String] = [],
        extraSecrets: [String] = [],
        saltData: Data? = nil
    ) {
        self.username = (username ?? NSUserName()).trimmingCharacters(in: .whitespacesAndNewlines)
        self.fullUsername = (fullUsername ?? NSFullUserName()).trimmingCharacters(in: .whitespacesAndNewlines)
        self.hostname = (hostname ?? ProcessInfo.processInfo.hostName).trimmingCharacters(in: .whitespacesAndNewlines)
        self.customPaths = customPaths
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { $0.count >= 4 }
        self.extraSecrets = extraSecrets
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { $0.count >= 4 }
        self.saltData = saltData ?? Self.generateRandomSalt(byteCount: 32)
    }

    static func strict(
        username: String? = nil,
        fullUsername: String? = nil,
        hostname: String? = nil,
        customPaths: [String] = [],
        extraSecrets: [String] = []
    ) -> DiagnosticRedactionPolicy {
        DiagnosticRedactionPolicy(
            username: username,
            fullUsername: fullUsername,
            hostname: hostname,
            customPaths: customPaths,
            extraSecrets: extraSecrets,
            saltData: generateRandomSalt(byteCount: 32)
        )
    }

    static func generateRandomSalt(byteCount: Int = 32) -> Data {
        var bytes = [UInt8](repeating: 0, count: max(16, byteCount))
        let status = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        if status == errSecSuccess {
            return Data(bytes)
        }
        // Fallback entropy using two UUIDs if SecRandomCopyBytes ever unexpectedly fails.
        let fallback = "\(UUID().uuidString)-\(UUID().uuidString)"
        return Data(fallback.utf8)
    }

    /// Generates an unlinkable per-export pseudonym `file_<12-hex>.<ext>` using the export's random salt.
    func pseudonymizeFilename(_ rawName: String, preservingExtension: Bool = true) -> String {
        let baseComponent = URL(fileURLWithPath: rawName).lastPathComponent
        var hasher = SHA256()
        hasher.update(data: saltData)
        hasher.update(data: Data([0]))
        hasher.update(data: Data(baseComponent.utf8))
        let digest = hasher.finalize()
        let hexPrefix = digest.prefix(6).map { String(format: "%02x", $0) }.joined()

        guard preservingExtension else {
            return "file_\(hexPrefix)"
        }
        let rawExt = URL(fileURLWithPath: baseComponent).pathExtension.lowercased()
        let safeExt = rawExt.filter { $0.isASCII && ($0.isLetter || $0.isNumber) }
        if safeExt.isEmpty || safeExt.count > 10 {
            return "file_\(hexPrefix)"
        }
        return "file_\(hexPrefix).\(safeExt)"
    }

    /// Ensures archive entry names are pure safe ASCII and contain no original filenames or paths.
    func sanitizeArchiveEntryName(prefix: String, index: Int, ext: String) -> String {
        let cleanPrefix = prefix.lowercased().filter { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }
        let cleanExt = ext.lowercased().filter { $0.isASCII && ($0.isLetter || $0.isNumber) }
        let resolvedPrefix = cleanPrefix.isEmpty ? "entry" : cleanPrefix
        if cleanExt.isEmpty {
            return "\(resolvedPrefix)-\(index)"
        }
        return "\(resolvedPrefix)-\(index).\(cleanExt)"
    }

    private static let sensitiveKeyFragments: [String] = [
        "password", "pdf_password", "pwd", "secret", "token", "apikey", "api_key",
        "access_token", "refresh_token", "client_secret", "authorization", "credential",
        "cookie", "exif", "xmp", "id3", "gps", "latitude", "longitude",
        "email", "author", "artist", "creator", "producer", "copyright",
        "usercomment", "imagedescription", "username", "fullname", "hostname",
        "customoutputdirectory"
    ]

    private static let pathKeyFragments: [String] = [
        "outputurlpath", "inputurlpath", "outputdirectory", "outputrootdirectory",
        "inputurl", "outputurl", "logsdirectory", "applicationsupportdirectory",
        "customoutputdirectorypath", "filepath", "directorypath", "folderpath"
    ]

    private static let filenameKeyFragments: [String] = [
        "inputfilename", "outputfilename", "sourcefilename", "filename",
        "inputfilenames", "outputfilenames", "filenames"
    ]

    private static func isSensitiveKey(_ lowerKey: String) -> Bool {
        let normalized = lowerKey.replacingOccurrences(of: "-", with: "_")
        return sensitiveKeyFragments.contains { normalized.contains($0) }
    }

    private static func isPathKey(_ lowerKey: String) -> Bool {
        let normalized = lowerKey.replacingOccurrences(of: "-", with: "_")
        return pathKeyFragments.contains { normalized.contains($0) }
            || normalized == "path"
            || normalized == "url"
            || normalized.hasSuffix("_path")
            || normalized.hasSuffix("path")
            || normalized.hasSuffix("_url")
    }

    private static func isFilenameKey(_ lowerKey: String) -> Bool {
        let normalized = lowerKey.replacingOccurrences(of: "-", with: "_")
        return filenameKeyFragments.contains { normalized == $0 || normalized.hasSuffix($0) }
    }

    /// Recursively sanitizes any `JSONSerialization`-compatible value tree.
    /// Unclassified values are replaced with `[EXCLUDED_UNCLASSIFIED]` so nothing leaks silently.
    func sanitizeJSONValue(_ value: Any, key: String? = nil) -> Any {
        let lowerKey = key?.lowercased() ?? ""

        if !lowerKey.isEmpty {
            if Self.isSensitiveKey(lowerKey) {
                if value is NSNull {
                    return NSNull()
                }
                return "[REDACTED]"
            }
            if Self.isPathKey(lowerKey) {
                if value is NSNull {
                    return NSNull()
                }
                if let array = value as? [Any] {
                    return array.map { _ in "[PATH_REDACTED]" }
                }
                return "[PATH_REDACTED]"
            }
            if Self.isFilenameKey(lowerKey) {
                if let str = value as? String {
                    return str.isEmpty ? "" : pseudonymizeFilename(str)
                }
                if let array = value as? [Any] {
                    return array.map { item -> Any in
                        if let str = item as? String {
                            return str.isEmpty ? "" : pseudonymizeFilename(str)
                        }
                        return "[EXCLUDED_UNCLASSIFIED]"
                    }
                }
            }
            if lowerKey == "customoptions", let dict = value as? [String: Any] {
                var cleaned: [String: Any] = [:]
                for (subKey, subVal) in dict {
                    let subLower = subKey.lowercased()
                    if Self.isSensitiveKey(subLower) || Self.isPathKey(subLower) {
                        cleaned[subKey] = "[REDACTED]"
                    } else if Self.isFilenameKey(subLower), let str = subVal as? String {
                        cleaned[subKey] = pseudonymizeFilename(str)
                    } else {
                        cleaned[subKey] = sanitizeJSONValue(subVal, key: subKey)
                    }
                }
                return cleaned
            }
        }

        switch value {
        case is NSNull:
            return NSNull()
        case let str as String:
            return sanitizeText(str)
        case let num as NSNumber:
            return num
        case let array as [Any]:
            return array.map { sanitizeJSONValue($0, key: nil) }
        case let dict as [String: Any]:
            var result: [String: Any] = [:]
            for (dictKey, dictVal) in dict {
                let safeKey = sanitizeText(dictKey)
                result[safeKey] = sanitizeJSONValue(dictVal, key: dictKey)
            }
            return result
        default:
            return "[EXCLUDED_UNCLASSIFIED]"
        }
    }

    /// Encodes a `Codable` value, parses its JSON tree, recursively sanitizes it, and returns deterministic JSON bytes.
    func sanitizeCodable<T: Encodable>(_ value: T) throws -> Data {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        let rawData: Data
        do {
            rawData = try encoder.encode(value)
        } catch {
            throw DiagnosticBundleExportError.serializationFailed(error.localizedDescription)
        }
        guard let jsonObject = try? JSONSerialization.jsonObject(with: rawData, options: [.fragmentsAllowed]) else {
            throw DiagnosticBundleExportError.serializationFailed("Failed to decode encoded JSON for structural sanitization.")
        }
        let sanitizedObject = sanitizeJSONValue(jsonObject)
        guard JSONSerialization.isValidJSONObject(sanitizedObject) else {
            throw DiagnosticBundleExportError.serializationFailed("Sanitized object is not valid JSON.")
        }
        do {
            return try JSONSerialization.data(withJSONObject: sanitizedObject, options: [.prettyPrinted, .sortedKeys])
        } catch {
            throw DiagnosticBundleExportError.serializationFailed(error.localizedDescription)
        }
    }

    /// Aggressively redacts paths (raw, URL-encoded, JSON-escaped), usernames, hostnames,
    /// emails, tokens, passwords, GPS coordinates, and embedded metadata from text.
    func sanitizeText(_ text: String) -> String {
        var result = text

        // 1. Explicit custom paths and secrets first (raw, JSON-escaped, percent-encoded).
        for path in customPaths.sorted(by: { $0.count > $1.count }) {
            let escaped = path.replacingOccurrences(of: "/", with: "\\/")
            let percentEncoded = path.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? path
            for variant in [path, escaped, percentEncoded] where variant.count >= 4 {
                result = result.replacingOccurrences(of: variant, with: "[PATH_REDACTED]", options: .caseInsensitive)
            }
        }
        for secret in extraSecrets.sorted(by: { $0.count > $1.count }) {
            let escaped = secret.replacingOccurrences(of: "/", with: "\\/")
            let percentEncoded = secret.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? secret
            for variant in [secret, escaped, percentEncoded] where variant.count >= 4 {
                result = result.replacingOccurrences(of: variant, with: "[REDACTED]", options: .caseInsensitive)
            }
        }

        // 2. Regex patterns for URLs, paths (including JSON-escaped \/), credentials, tokens, emails, GPS, metadata.
        let patterns: [(String, String)] = [
            // URL credentials and query strings
            ("([a-zA-Z][a-zA-Z0-9+.-]*://)[^/\\s:@]+:[^/\\s@]+@", "$1[URL_CREDS_REDACTED]@"),
            ("([a-zA-Z][a-zA-Z0-9+.-]*://[^\\s\"'\\)\\]]+)\\?[^\\s\"'\\)\\]#]+", "$1?[URL_QUERY_REDACTED]"),
            // File URLs
            ("file://[^\\s\"'\\)\\],;]+", "[PATH_REDACTED]"),
            // JSON-escaped POSIX paths
            ("\\\\/(?:Users|private|var|Volumes|Applications|System|Library|tmp|opt)\\\\/[^\\s\"'\\)\\],;]+", "[PATH_REDACTED]"),
            // Regular POSIX paths (preserve nothing in strict mode!)
            ("(?<![A-Za-z0-9_.])/(?:Users|private|var/folders|Volumes|tmp)/[^\\s\"'\\)\\],;]+", "[PATH_REDACTED]"),
            // Generic /Users/<name> fallback
            ("/Users/[^/\\s:'\"\\),;]+", "[PATH_REDACTED]"),
            // Auth headers & well-known token prefixes
            ("Bearer\\s+[A-Za-z0-9\\-._~+/]+=*", "Bearer [REDACTED]"),
            ("Basic\\s+[A-Za-z0-9+/=]{8,}", "Basic [REDACTED]"),
            ("\\b(?:sk-[A-Za-z0-9_\\-]{10,}|ghp_[A-Za-z0-9]{10,}|github_pat_[A-Za-z0-9_]{10,}|AKIA[0-9A-Z]{12,})\\b", "[REDACTED]"),
            // Key-value secrets (supports = and :, quoted or unquoted)
            ("(?i)(pdf_password|password|passwd|pwd|secret|client_secret|access_token|refresh_token|api_key|apikey|token|authorization)(\"?\\s*[:=]\\s*\"?)(?!\\[REDACTED\\])[^\"\\s&,;\\}\\]]+", "$1$2[REDACTED]"),
            // Emails
            ("[A-Za-z0-9._%+\\-]+@[A-Za-z0-9.\\-]+\\.[A-Za-z]{2,}", "[EMAIL_REDACTED]"),
            // GPS coordinates
            ("(?i)(?:GPSLatitude|GPSLongitude|latitude|longitude|lat|lon)\\s*[:=]\\s*[-+]?\\d+(?:\\.\\d+)?", "[GPS_REDACTED]"),
            ("\\b\\d{1,3}\\.\\d{3,}°\\s*[NSEW]\\b", "[GPS_REDACTED]"),
            // Common EXIF/XMP/ID3/PDF metadata fields in text logs
            ("(?i)\\b(EXIF|XMP|ID3|Artist|Author|Creator|Producer|Copyright|UserComment|ImageDescription)(\\s*[:=]\\s*)(?!\\[METADATA_REDACTED\\])(?!\\[REDACTED\\])[^\\r\\n]+", "$1$2[METADATA_REDACTED]")
        ]

        for (pattern, template) in patterns {
            if let regex = try? NSRegularExpression(pattern: pattern, options: []) {
                result = regex.stringByReplacingMatches(
                    in: result,
                    options: [],
                    range: NSRange(location: 0, length: result.utf16.count),
                    withTemplate: template
                )
            }
        }

        // 3. Active OS user identity & hostname.
        result = replaceIdentityLiteral(username, with: "[USER_REDACTED]", in: result, minSubstringLength: 4)
        result = replaceIdentityLiteral(fullUsername, with: "[USER_REDACTED]", in: result, minSubstringLength: 6)
        result = replaceIdentityLiteral(hostname, with: "[HOST_REDACTED]", in: result, minSubstringLength: 4)

        return result
    }

    private func replaceIdentityLiteral(_ literal: String, with replacement: String, in text: String, minSubstringLength: Int) -> String {
        guard literal.count >= 3 else { return text }
        if literal.count >= minSubstringLength {
            return text.replacingOccurrences(of: literal, with: replacement, options: .caseInsensitive)
        }
        let escaped = NSRegularExpression.escapedPattern(for: literal)
        guard let regex = try? NSRegularExpression(pattern: "(?<![A-Za-z0-9])\(escaped)(?![A-Za-z0-9])", options: [.caseInsensitive]) else {
            return text
        }
        return regex.stringByReplacingMatches(
            in: text,
            options: [],
            range: NSRange(location: 0, length: text.utf16.count),
            withTemplate: replacement
        )
    }

    /// Fail-closed second-pass verification scan over already-redacted text.
    /// Throws `DiagnosticBundleExportError.redactionVerificationFailed` on any detected leak.
    func verifyNoLeaks(in text: String, context: String) throws {
        // Explicit custom paths and secrets
        for path in customPaths {
            let escaped = path.replacingOccurrences(of: "/", with: "\\/")
            if text.localizedCaseInsensitiveContains(path) || text.localizedCaseInsensitiveContains(escaped) {
                throw DiagnosticBundleExportError.redactionVerificationFailed("Custom path detected in \(context)")
            }
        }
        for secret in extraSecrets {
            if text.localizedCaseInsensitiveContains(secret) {
                throw DiagnosticBundleExportError.redactionVerificationFailed("Sensitive token detected in \(context)")
            }
        }

        // OS user identity / host
        if containsIdentityLiteral(username, in: text, minSubstringLength: 4) {
            throw DiagnosticBundleExportError.redactionVerificationFailed("Username detected in \(context)")
        }
        if containsIdentityLiteral(fullUsername, in: text, minSubstringLength: 6) {
            throw DiagnosticBundleExportError.redactionVerificationFailed("Full username detected in \(context)")
        }
        if containsIdentityLiteral(hostname, in: text, minSubstringLength: 4) {
            throw DiagnosticBundleExportError.redactionVerificationFailed("Hostname detected in \(context)")
        }

        // Regex leak patterns
        let leakChecks: [(String, String)] = [
            ("/Users/(?!<redacted>|\\[USER_REDACTED\\]|\\[PATH_REDACTED\\])[^/\\s:'\"\\),;]+", "Unredacted /Users path"),
            ("\\\\/Users\\\\/[^\\\\\\s\"']+", "Unredacted escaped /Users path"),
            ("(?i)pdf_password\"?\\s*[:=]\\s*\"?(?!\\[REDACTED\\])[^\"\\s&,;\\}\\]]+", "Unredacted pdf_password"),
            ("(?i)\\b(?:password|secret|client_secret|access_token|refresh_token|api_key|apikey|token)\"?\\s*[:=]\\s*\"?(?!\\[REDACTED\\])[^\"\\s&,;\\}\\]]+", "Unredacted secret/token"),
            ("Bearer\\s+(?!\\[REDACTED\\])[A-Za-z0-9\\-._~+/]+=*", "Unredacted Bearer token"),
            ("[A-Za-z0-9._%+\\-]+@[A-Za-z0-9.\\-]+\\.[A-Za-z]{2,}", "Unredacted email address"),
            ("\\b(?:sk-[A-Za-z0-9_\\-]{10,}|ghp_[A-Za-z0-9]{10,}|github_pat_[A-Za-z0-9_]{10,}|AKIA[0-9A-Z]{12,})\\b", "Unredacted API key")
        ]

        for (pattern, reason) in leakChecks {
            if let regex = try? NSRegularExpression(pattern: pattern, options: []),
               regex.firstMatch(in: text, options: [], range: NSRange(location: 0, length: text.utf16.count)) != nil {
                throw DiagnosticBundleExportError.redactionVerificationFailed("\(reason) in \(context)")
            }
        }
    }

    private func containsIdentityLiteral(_ literal: String, in text: String, minSubstringLength: Int) -> Bool {
        guard literal.count >= 3 else { return false }
        if literal.count >= minSubstringLength {
            return text.localizedCaseInsensitiveContains(literal)
        }
        let escaped = NSRegularExpression.escapedPattern(for: literal)
        guard let regex = try? NSRegularExpression(pattern: "(?<![A-Za-z0-9])\(escaped)(?![A-Za-z0-9])", options: [.caseInsensitive]) else {
            return false
        }
        return regex.firstMatch(in: text, options: [], range: NSRange(location: 0, length: text.utf16.count)) != nil
    }
}

// MARK: - Read-Only Queue Diagnostic Snapshots

struct QueueDiagnosticJobSnapshot: Codable, Equatable, Sendable {
    let jobID: String
    let inputFormat: String
    let outputFormat: String
    let source: String
    let statusTitle: String
    let pipelineStage: String
    let stageHistory: [String]
    let inputFilenames: [String]
    let createdAt: Date
    let startedAt: Date?
    let completedAt: Date?
    let presetName: String?
    let watchFolderRuleID: String?
    let watchFolderRuleName: String?
    let errorMessage: String?
    let customOptionKeys: [String]
}

struct QueueDiagnosticHistorySnapshot: Codable, Equatable, Sendable {
    let id: String
    let inputFilename: String
    let outputFilename: String
    let inputFormatName: String
    let outputFormatName: String
    let status: String
    let source: String
    let date: Date
    let inputSizeBytes: Int64?
    let outputSizeBytes: Int64?
    let duration: TimeInterval?
    let presetName: String?
    let watchFolderRuleID: String?
    let errorMessage: String?
}

struct QueueDiagnosticInputSnapshot: Codable, Equatable, Sendable {
    let capturedAt: Date
    let pendingCount: Int
    let activeJobCount: Int
    let completedCount: Int
    let failedCount: Int
    let cancelledCount: Int
    let totalCount: Int
    let isEnergyThrottled: Bool
    let effectiveWorkerLimit: Int
    let isPreventingSystemSleep: Bool
    let isSuppressingAutomaticTermination: Bool
    let pendingSleepCountdownSeconds: Int?
    let jobs: [QueueDiagnosticJobSnapshot]
    let recentHistory: [QueueDiagnosticHistorySnapshot]
    let customOutputDirectory: String?
}

struct DiagnosticBundleManifest: Codable, Equatable, Sendable {
    let schemaVersion: Int
    let exportMode: String
    let pseudonymSaltMode: String
    let appVersion: String
    let buildVersion: String
    let generatedAt: Date
    let includedFiles: [String]
    let queueJobCount: Int
    let historyEntryCount: Int
    let redactionVerified: Bool
}

// MARK: - Diagnostic Bundle Exporter Implementation

/// Exports a redacted `.zip` diagnostic bundle containing sanitized system/app info,
/// structured diagnostic events, and local logs. Supports both legacy `exportBundle`
/// and strict fail-closed `exportQueueDiagnosticBundle`.
struct DiagnosticBundleExporter: Sendable {

    private static let bsdtarPath = "/usr/bin/bsdtar"
    private static let unzipPath = "/usr/bin/unzip"
    private static let maxLogReadBytes = 2 * 1024 * 1024
    private static let maxAuditEntries = 256
    private static let maxAuditEntryBytes: Int64 = 8 * 1024 * 1024
    private static let maxHistorySnapshotItems = 100
    private static let logger = Logger(subsystem: "com.localconvert.app", category: "DiagnosticBundleExporter")

    let logsDirectoryOverride: URL?
    let stagingParentDirectory: URL
    let currentUsernameOverride: String?
    let versionInfoOverride: AppVersionInfo?

    init(
        logsDirectoryOverride: URL? = nil,
        stagingParentDirectory: URL = FileManager.default.temporaryDirectory,
        currentUsernameOverride: String? = nil,
        versionInfoOverride: AppVersionInfo? = nil
    ) {
        self.logsDirectoryOverride = logsDirectoryOverride
        self.stagingParentDirectory = stagingParentDirectory
        self.currentUsernameOverride = currentUsernameOverride
        self.versionInfoOverride = versionInfoOverride
    }

    static func defaultExportFilename(date: Date = Date()) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        return "LocalConvert-Diagnostics-\(formatter.string(from: date)).zip"
    }

    /// Legacy redaction API preserving `/Users/<redacted>` trailing path structure for compatibility tests.
    static func redact(_ text: String, username: String? = nil) -> String {
        var result = text

        let pathPatterns: [(String, String)] = [
            ("/Users/[^/\\s:'\"\\),;]+", "/Users/<redacted>"),
            ("Bearer\\s+[A-Za-z0-9\\-._~+/]+=*", "Bearer [REDACTED]"),
            ("password=[^\\s&]+", "password=[REDACTED]"),
            ("pwd=[^\\s&]+", "pwd=[REDACTED]"),
            ("secret=[^\\s&]+", "secret=[REDACTED]"),
            ("token=[^\\s&]+", "token=[REDACTED]"),
            ("key=[^\\s&]+", "key=[REDACTED]"),
            ("(?:latitude|longitude|lat|lon)\\s*[:=]\\s*[-+]?\\d+(?:\\.\\d+)?", "[GPS_REDACTED]"),
            ("\\b\\d{1,3}\\.\\d{3,}°\\s*[NSEW]\\b", "[GPS_REDACTED]")
        ]

        for (pattern, template) in pathPatterns {
            if let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) {
                result = regex.stringByReplacingMatches(
                    in: result,
                    options: [],
                    range: NSRange(location: 0, length: result.utf16.count),
                    withTemplate: template
                )
            }
        }

        let activeUsername = (username ?? NSUserName()).trimmingCharacters(in: .whitespacesAndNewlines)
        if !activeUsername.isEmpty, activeUsername.count >= 2 {
            result = result.replacingOccurrences(
                of: "/Users/\(activeUsername)",
                with: "/Users/<redacted>",
                options: .caseInsensitive
            )
        }

        return result
    }

    /// Captures a consistent, strictly read-only snapshot of queue, jobs, and recent history on `@MainActor`.
    /// Mutates ZERO state on `queue`, `manager`, `historyManager`, or `settings`.
    @MainActor
    static func captureQueueSnapshot(
        queue: ConversionQueue,
        manager: ConversionManager,
        historyManager: HistoryManager = .shared,
        settings: AppSettings = .shared
    ) -> QueueDiagnosticInputSnapshot {
        let jobs = manager.activeJobs.map { job -> QueueDiagnosticJobSnapshot in
            let status = manager.jobStatuses[job.id] ?? .waiting
            let stage = manager.jobStages[job.id] ?? status.pipelineStage
            let stageHistory = (manager.jobStageHistory[job.id] ?? [stage]).map(\.rawValue)
            let errorMessage: String?
            if let err = manager.jobErrors[job.id] {
                errorMessage = err.errorDescription
            } else if case .failed(let err) = status {
                errorMessage = err.errorDescription
            } else {
                errorMessage = nil
            }
            let optionKeys = job.options.customOptions.keys
                .filter { !$0.lowercased().contains("password") && !$0.lowercased().contains("secret") && !$0.lowercased().contains("token") }
                .sorted()
            return QueueDiagnosticJobSnapshot(
                jobID: job.id.uuidString,
                inputFormat: job.inputFormat.rawValue,
                outputFormat: job.outputFormat.rawValue,
                source: job.source.rawValue,
                statusTitle: status.displayTitle,
                pipelineStage: stage.rawValue,
                stageHistory: stageHistory,
                inputFilenames: job.inputURLs.map(\.lastPathComponent),
                createdAt: job.createdAt,
                startedAt: manager.jobStartedTimes[job.id],
                completedAt: manager.jobCompletedTimes[job.id],
                presetName: job.presetName,
                watchFolderRuleID: job.watchFolderRuleID?.uuidString,
                watchFolderRuleName: job.watchFolderRuleName,
                errorMessage: errorMessage,
                customOptionKeys: optionKeys
            )
        }

        let recentHistory = historyManager.items.prefix(maxHistorySnapshotItems).map { item in
            QueueDiagnosticHistorySnapshot(
                id: item.id.uuidString,
                inputFilename: item.inputFilename,
                outputFilename: item.outputFilename,
                inputFormatName: item.inputFormatName,
                outputFormatName: item.outputFormatName,
                status: item.status.rawValue,
                source: item.source.rawValue,
                date: item.date,
                inputSizeBytes: item.inputSizeBytes,
                outputSizeBytes: item.outputSizeBytes,
                duration: item.duration,
                presetName: item.presetName,
                watchFolderRuleID: item.watchFolderRuleID?.uuidString,
                errorMessage: item.errorMessage
            )
        }

        let customDir = settings.customOutputDirectory?.path
            ?? AppStoragePaths.userDefaults.string(forKey: "settings.customOutputDirectoryPath")

        return QueueDiagnosticInputSnapshot(
            capturedAt: Date(),
            pendingCount: queue.pendingJobs.count,
            activeJobCount: queue.activeJobCount,
            completedCount: queue.completedCount,
            failedCount: queue.failedCount,
            cancelledCount: queue.cancelledCount,
            totalCount: queue.totalCount,
            isEnergyThrottled: queue.isEnergyThrottled,
            effectiveWorkerLimit: queue.effectiveWorkerLimit,
            isPreventingSystemSleep: queue.isPreventingSystemSleep,
            isSuppressingAutomaticTermination: queue.isSuppressingAutomaticTermination,
            pendingSleepCountdownSeconds: queue.pendingSleepCountdownSeconds,
            jobs: jobs,
            recentHistory: recentHistory,
            customOutputDirectory: (customDir?.isEmpty == false) ? customDir : nil
        )
    }

    /// Exports a strict, structurally redacted queue diagnostic bundle with per-export random salt
    /// pseudonymization and fail-closed post-ZIP content & entry-name verification.
    @discardableResult
    func exportQueueDiagnosticBundle(
        to destinationURL: URL,
        queueSnapshot: QueueDiagnosticInputSnapshot,
        redactionPolicy: DiagnosticRedactionPolicy? = nil,
        policy: ExistingFileHandling = .createUnique,
        additionalLogContents: String? = nil,
        extraStructuredPayload: [String: Any]? = nil,
        skipPostAuditForTesting: Bool = false
    ) throws -> DiagnosticBundleExportResult {
        let fm = FileManager.default
        guard fm.isExecutableFile(atPath: Self.bsdtarPath) else {
            throw DiagnosticBundleExportError.archiveToolUnavailable
        }

        let configuredCustomDir = AppStoragePaths.userDefaults.string(forKey: "settings.customOutputDirectoryPath") ?? ""
        var combinedCustomPaths: [String] = []
        if let dir = queueSnapshot.customOutputDirectory, !dir.isEmpty {
            combinedCustomPaths.append(dir)
        }
        if !configuredCustomDir.isEmpty {
            combinedCustomPaths.append(configuredCustomDir)
        }

        let activePolicy = redactionPolicy ?? DiagnosticRedactionPolicy.strict(
            username: currentUsernameOverride,
            customPaths: combinedCustomPaths
        )

        let parentDir = destinationURL.deletingLastPathComponent()
        try fm.createDirectory(at: parentDir, withIntermediateDirectories: true)
        try OutputReservationCoordinator.validateWritableDirectory(parentDir)

        let now = Date()
        let versionInfo = versionInfoOverride ?? AppVersionInfo.current()
        let stagingRoot = stagingParentDirectory.appendingPathComponent(
            "LocalConvert-DiagQueueStage-\(UUID().uuidString)",
            isDirectory: true
        )
        let bundleFolderName = "LocalConvert-Diagnostics"
        let payloadDir = stagingRoot.appendingPathComponent(bundleFolderName, isDirectory: true)
        try fm.createDirectory(at: payloadDir, withIntermediateDirectories: true)
        defer {
            try? fm.removeItem(at: stagingRoot)
        }

        var includedFiles: [String] = []

        func writeVerifiedUTF8(_ content: String, as entryName: String) throws {
            try activePolicy.verifyNoLeaks(in: content, context: entryName)
            let url = payloadDir.appendingPathComponent(entryName)
            try content.write(to: url, atomically: true, encoding: .utf8)
            includedFiles.append(entryName)
        }

        func writeVerifiedJSON(_ data: Data, as entryName: String) throws {
            let text = String(decoding: data, as: UTF8.self)
            try activePolicy.verifyNoLeaks(in: text, context: entryName)
            let url = payloadDir.appendingPathComponent(entryName)
            try data.write(to: url, options: .atomic)
            includedFiles.append(entryName)
        }

        // 1. Strict System Summary (paths omitted/redacted)
        let systemText = activePolicy.sanitizeText(buildSystemSummary(date: now, strictMode: true, versionInfo: versionInfo))
        try writeVerifiedUTF8(systemText, as: "system-summary.txt")

        // 2. Strict Settings Snapshot (CustomOutputDirectory masked)
        let settingsText = activePolicy.sanitizeText(buildSettingsSummary(strictMode: true))
        try writeVerifiedUTF8(settingsText, as: "settings-summary.txt")

        // 3. Structured Diagnostic Events
        let structuredSummary = StructuredDiagnostics.exportSanitizedSummary(limit: 200)
        let rawEventsText = structuredSummary.isEmpty
            ? "No in-memory structured diagnostic events recorded in this session.\n"
            : structuredSummary + "\n"
        try writeVerifiedUTF8(activePolicy.sanitizeText(rawEventsText), as: "structured-events.log")

        // 4. Structurally Sanitized Queue Snapshot (with per-export salted filename pseudonyms)
        let queueJSON = try activePolicy.sanitizeCodable(queueSnapshot)
        try writeVerifiedJSON(queueJSON, as: "queue-snapshot.json")

        // 5. Structurally Sanitized Recent History
        let historyJSON = try activePolicy.sanitizeCodable(queueSnapshot.recentHistory)
        try writeVerifiedJSON(historyJSON, as: "job-history-redacted.json")

        // 6. Optional extra structured payload (used by diagnostics callers & leak tests)
        if let extraStructuredPayload {
            let sanitizedExtra = activePolicy.sanitizeJSONValue(extraStructuredPayload)
            guard JSONSerialization.isValidJSONObject(sanitizedExtra),
                  let extraData = try? JSONSerialization.data(withJSONObject: sanitizedExtra, options: [.prettyPrinted, .sortedKeys]) else {
                throw DiagnosticBundleExportError.serializationFailed("Unable to serialize extra structured payload.")
            }
            try writeVerifiedJSON(extraData, as: "extra-context-redacted.json")
        }

        // 7. Local Diagnostic Log Files (safe ASCII archive entry names — never leak original log filenames)
        let logsDir = logsDirectoryOverride ?? AppStoragePaths.logsDirectory
        if let entries = try? fm.contentsOfDirectory(
            at: logsDir,
            includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey],
            options: [.skipsHiddenFiles]
        ) {
            let logFiles = entries
                .filter { ["log", "txt"].contains($0.pathExtension.lowercased()) }
                .sorted { $0.lastPathComponent < $1.lastPathComponent }

            for (index, logFile) in logFiles.enumerated() {
                let values = try? logFile.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
                guard values?.isRegularFile == true, values?.isSymbolicLink != true else { continue }
                if let rawContent = readBoundedUTF8(from: logFile, maxBytes: Self.maxLogReadBytes) {
                    let safeName = activePolicy.sanitizeArchiveEntryName(prefix: "log", index: index + 1, ext: "log")
                    let redacted = activePolicy.sanitizeText(rawContent)
                    try writeVerifiedUTF8(redacted, as: safeName)
                }
            }
        }

        if let additionalLogContents, !additionalLogContents.isEmpty {
            let safeExtra = activePolicy.sanitizeText(additionalLogContents)
            try writeVerifiedUTF8(safeExtra, as: "additional-notes.log")
        }

        // 8. Manifest (written before ZIP creation; includes exact list of payload entries)
        let manifestFiles = includedFiles + ["manifest.json"]
        let manifest = DiagnosticBundleManifest(
            schemaVersion: 1,
            exportMode: "strict-redacted-queue",
            pseudonymSaltMode: "per-export-random-ephemeral",
            appVersion: versionInfo.marketingVersion,
            buildVersion: versionInfo.buildVersion,
            generatedAt: now,
            includedFiles: manifestFiles,
            queueJobCount: queueSnapshot.jobs.count,
            historyEntryCount: queueSnapshot.recentHistory.count,
            redactionVerified: true
        )
        let manifestData = try activePolicy.sanitizeCodable(manifest)
        try writeVerifiedJSON(manifestData, as: "manifest.json")

        // 9. Build .zip in hidden sibling temp file
        let tempZipURL = parentDir.appendingPathComponent(".LocalConvert-diag-\(UUID().uuidString).zip")
        defer {
            try? fm.removeItem(at: tempZipURL)
        }

        try createZipArchive(fromFolderNamed: bundleFolderName, inDirectory: stagingRoot, outputZipURL: tempZipURL)

        // 10. Fail-closed post-ZIP verification (scans BOTH entry names AND every extracted file's contents)
        let auditReport: DiagnosticZipAuditReport?
        if skipPostAuditForTesting {
            auditReport = nil
        } else {
            auditReport = try Self.auditZipArchive(at: tempZipURL, policy: activePolicy)
        }

        let finalURL: URL
        if policy == .createUnique {
            let baseName = FileFormat.baseNameByStrippingExtension(from: destinationURL)
            let reserved = try OutputReservationCoordinator.reserveUniqueOutputURL(
                directory: parentDir,
                baseName: baseName.isEmpty ? "LocalConvert-Diagnostics" : baseName,
                extension: "zip",
                policy: .createUnique
            )
            defer { OutputReservationCoordinator.releaseReservedOutputURL(reserved) }
            finalURL = try OutputReservationCoordinator.moveOrReplaceTempFile(
                tempZipURL,
                to: reserved,
                policy: .createUnique
            )
        } else {
            finalURL = try OutputReservationCoordinator.moveOrReplaceTempFile(
                tempZipURL,
                to: destinationURL,
                policy: policy
            )
        }

        let sizeBytes = (try? fm.attributesOfItem(atPath: finalURL.path)[.size] as? NSNumber)?.int64Value ?? 0
        guard sizeBytes > 0 else {
            throw DiagnosticBundleExportError.emptyArchiveProduced
        }

        Self.logger.info("Exported strict redacted queue diagnostic bundle (\(includedFiles.count) files, \(sizeBytes) bytes)")
        return DiagnosticBundleExportResult(
            outputURL: finalURL,
            includedFiles: includedFiles,
            fileSizeBytes: sizeBytes,
            createdAt: now,
            auditReport: auditReport
        )
    }

    /// Inspects an exported `.zip` archive directly, verifying all entry names are safe ASCII
    /// and scanning every extracted file's contents with `policy.verifyNoLeaks`.
    static func auditZipArchive(at zipURL: URL, policy: DiagnosticRedactionPolicy) throws -> DiagnosticZipAuditReport {
        let fm = FileManager.default
        guard fm.isExecutableFile(atPath: unzipPath) else {
            throw DiagnosticBundleExportError.redactionVerificationFailed("Archive verifier (/usr/bin/unzip) is unavailable.")
        }

        let listResult = try runBoundedProcess(
            executablePath: unzipPath,
            arguments: ["-Z1", zipURL.path],
            maxOutputBytes: 512 * 1024
        )
        guard listResult.exitCode == 0 else {
            throw DiagnosticBundleExportError.redactionVerificationFailed("Failed to list archive entries (exit \(listResult.exitCode)).")
        }

        let rawListing = String(decoding: listResult.stdout, as: UTF8.self)
        let entryNames = rawListing
            .split(whereSeparator: \.isNewline)
            .map(String.init)
            .filter { !$0.isEmpty }

        guard !entryNames.isEmpty else {
            throw DiagnosticBundleExportError.redactionVerificationFailed("Archive contains no entries.")
        }
        guard entryNames.count <= maxAuditEntries else {
            throw DiagnosticBundleExportError.redactionVerificationFailed("Archive exceeds entry cap (\(entryNames.count)).")
        }

        let safeEntryRegex = try? NSRegularExpression(pattern: "^[A-Za-z0-9._\\-/]+$", options: [])
        var scannedFileCount = 0
        var totalScannedBytes: Int64 = 0

        for entry in entryNames {
            if entry.contains("..") || entry.hasPrefix("/") {
                throw DiagnosticBundleExportError.redactionVerificationFailed("Unsafe archive entry path: \(entry)")
            }
            if let safeEntryRegex,
               safeEntryRegex.firstMatch(in: entry, options: [], range: NSRange(location: 0, length: entry.utf16.count)) == nil {
                throw DiagnosticBundleExportError.redactionVerificationFailed("Non-ASCII or unsafe archive entry name detected.")
            }
            try policy.verifyNoLeaks(in: entry, context: "ZIP entry name '\(entry)'")

            if entry.hasSuffix("/") {
                continue
            }

            let fileResult = try runBoundedProcess(
                executablePath: unzipPath,
                arguments: ["-p", zipURL.path, entry],
                maxOutputBytes: Int(maxAuditEntryBytes) + 1
            )
            guard fileResult.exitCode == 0 else {
                throw DiagnosticBundleExportError.redactionVerificationFailed("Failed to inspect ZIP entry '\(entry)'.")
            }
            guard Int64(fileResult.stdout.count) <= maxAuditEntryBytes else {
                throw DiagnosticBundleExportError.redactionVerificationFailed("ZIP entry '\(entry)' exceeds audit size cap.")
            }

            let text = String(decoding: fileResult.stdout, as: UTF8.self)
            try policy.verifyNoLeaks(in: text, context: "ZIP entry '\(entry)'")
            scannedFileCount += 1
            totalScannedBytes += Int64(fileResult.stdout.count)
        }

        return DiagnosticZipAuditReport(
            entryNames: entryNames,
            scannedFileCount: scannedFileCount,
            totalScannedBytes: totalScannedBytes,
            passedAllChecks: true
        )
    }

    /// Legacy 3-argument bundle export preserved for backward compatibility with existing tests/callers.
    /// Hardened (AUD-017) to route all payloads and log filenames through `DiagnosticRedactionPolicy`
    /// and fail-closed `verifyNoLeaks` checks while preserving `/Users/<redacted>` compatibility markers.
    @discardableResult
    func exportBundle(
        to destinationURL: URL,
        policy: ExistingFileHandling = .createUnique,
        additionalLogContents: String? = nil,
        extraCanarySecrets: [String] = []
    ) throws -> DiagnosticBundleExportResult {
        let fm = FileManager.default
        guard fm.isExecutableFile(atPath: Self.bsdtarPath) else {
            throw DiagnosticBundleExportError.archiveToolUnavailable
        }

        let parentDir = destinationURL.deletingLastPathComponent()
        try fm.createDirectory(at: parentDir, withIntermediateDirectories: true)
        try OutputReservationCoordinator.validateWritableDirectory(parentDir)

        let now = Date()
        let versionInfo = versionInfoOverride ?? AppVersionInfo.current()
        let stagingRoot = stagingParentDirectory.appendingPathComponent(
            "LocalConvert-DiagStage-\(UUID().uuidString)",
            isDirectory: true
        )
        let bundleFolderName = "LocalConvert-Diagnostics"
        let payloadDir = stagingRoot.appendingPathComponent(bundleFolderName, isDirectory: true)
        try fm.createDirectory(at: payloadDir, withIntermediateDirectories: true)
        defer {
            try? fm.removeItem(at: stagingRoot)
        }

        let effectiveUsername = currentUsernameOverride ?? NSUserName()
        let redactionPolicy = DiagnosticRedactionPolicy(
            username: effectiveUsername,
            fullUsername: currentUsernameOverride == nil ? NSFullUserName() : "",
            hostname: currentUsernameOverride == nil ? ProcessInfo.processInfo.hostName : "",
            extraSecrets: extraCanarySecrets
        )

        var includedFiles: [String] = []
        var stagedPayloads: [(name: String, content: String)] = []

        func stageLegacyFile(name: String, rawContent: String) throws {
            let redacted = redactLegacyPayload(rawContent, policy: redactionPolicy)
            try redactionPolicy.verifyNoLeaks(in: redacted, context: name)
            try redacted.write(to: payloadDir.appendingPathComponent(name), atomically: true, encoding: .utf8)
            includedFiles.append(name)
            stagedPayloads.append((name: name, content: redacted))
        }

        // 1. Sanitized System & App Summary
        try stageLegacyFile(
            name: "system-summary.txt",
            rawContent: buildSystemSummary(date: now, strictMode: false, versionInfo: versionInfo)
        )

        // 2. Sanitized Settings Snapshot
        try stageLegacyFile(
            name: "settings-summary.txt",
            rawContent: buildSettingsSummary(strictMode: false)
        )

        // 3. Structured Diagnostic Events
        let structuredSummary = StructuredDiagnostics.exportSanitizedSummary(limit: 200)
        let rawEvents = structuredSummary.isEmpty
            ? "No in-memory structured diagnostic events recorded in this session.\n"
            : structuredSummary + "\n"
        try stageLegacyFile(name: "structured-events.log", rawContent: rawEvents)

        // 4. Local Diagnostic Log Files (redacted content + sanitized/pseudonymized filenames)
        let logsDir = logsDirectoryOverride ?? AppStoragePaths.logsDirectory
        if let entries = try? fm.contentsOfDirectory(
            at: logsDir,
            includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey],
            options: [.skipsHiddenFiles]
        ) {
            let logFiles = entries
                .filter { ["log", "txt"].contains($0.pathExtension.lowercased()) }
                .sorted { $0.lastPathComponent < $1.lastPathComponent }

            var usedNames = Set(includedFiles)
            for (idx, logFile) in logFiles.enumerated() {
                let isRegular = (try? logFile.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) ?? false
                guard isRegular else { continue }
                if let rawContent = readBoundedUTF8(from: logFile, maxBytes: Self.maxLogReadBytes) {
                    let safeName = Self.sanitizedLegacyLogEntryName(
                        for: logFile,
                        index: idx + 1,
                        policy: redactionPolicy,
                        existingNames: &usedNames
                    )
                    try stageLegacyFile(name: safeName, rawContent: rawContent)
                }
            }
        }

        if let additionalLogContents, !additionalLogContents.isEmpty {
            try stageLegacyFile(name: "additional-notes.log", rawContent: additionalLogContents)
        }

        // Fail-closed verification across all staged filenames and payloads prior to zipping
        try redactionPolicy.verifyNoLeaks(in: includedFiles.joined(separator: "\n"), context: "included-filenames")
        for item in stagedPayloads {
            try redactionPolicy.verifyNoLeaks(in: item.content, context: item.name)
        }

        // 5. Build .zip in hidden sibling temp file and atomically publish via OutputReservationCoordinator
        let tempZipURL = parentDir.appendingPathComponent(".LocalConvert-diag-\(UUID().uuidString).zip")
        defer {
            try? fm.removeItem(at: tempZipURL)
        }

        try createZipArchive(fromFolderNamed: bundleFolderName, inDirectory: stagingRoot, outputZipURL: tempZipURL)

        let finalURL: URL
        if policy == .createUnique {
            let baseName = FileFormat.baseNameByStrippingExtension(from: destinationURL)
            let reserved = try OutputReservationCoordinator.reserveUniqueOutputURL(
                directory: parentDir,
                baseName: baseName.isEmpty ? "LocalConvert-Diagnostics" : baseName,
                extension: "zip",
                policy: .createUnique
            )
            defer { OutputReservationCoordinator.releaseReservedOutputURL(reserved) }
            finalURL = try OutputReservationCoordinator.moveOrReplaceTempFile(
                tempZipURL,
                to: reserved,
                policy: .createUnique
            )
        } else {
            finalURL = try OutputReservationCoordinator.moveOrReplaceTempFile(
                tempZipURL,
                to: destinationURL,
                policy: policy
            )
        }

        let sizeBytes = (try? fm.attributesOfItem(atPath: finalURL.path)[.size] as? NSNumber)?.int64Value ?? 0
        guard sizeBytes > 0 else {
            throw DiagnosticBundleExportError.emptyArchiveProduced
        }

        Self.logger.info("Exported redacted diagnostic bundle (\(includedFiles.count) files, \(sizeBytes) bytes)")
        return DiagnosticBundleExportResult(
            outputURL: finalURL,
            includedFiles: includedFiles,
            fileSizeBytes: sizeBytes,
            createdAt: now
        )
    }

    /// Redacts legacy `exportBundle` payloads using `Self.redact` first (preserving `/Users/<redacted>` trailing
    /// path compatibility) and then scrubbing additional sensitive tokens, emails, non-`/Users` paths, and identities.
    private func redactLegacyPayload(_ raw: String, policy: DiagnosticRedactionPolicy) -> String {
        let legacyMarkerPlaceholder = "__LC_LEGACY_USERS_REDACTED__"
        var text = Self.redact(raw, username: currentUsernameOverride)
        text = text.replacingOccurrences(of: "/Users/<redacted>", with: legacyMarkerPlaceholder)
        text = policy.sanitizeText(text)
        text = text.replacingOccurrences(of: legacyMarkerPlaceholder, with: "/Users/<redacted>")
        return text
    }

    private static func sanitizedLegacyLogEntryName(
        for logFile: URL,
        index: Int,
        policy: DiagnosticRedactionPolicy,
        existingNames: inout Set<String>
    ) -> String {
        let rawName = logFile.lastPathComponent
        let ext = logFile.pathExtension.lowercased()
        let safeExt = (ext == "log" || ext == "txt") ? ext : "log"
        let allowedChars = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789._-")
        let isSimpleASCII = !rawName.isEmpty
            && rawName.unicodeScalars.allSatisfy { allowedChars.contains($0) }
            && !rawName.contains("..")

        let candidate = "logs-\(rawName)"
        let redactionChanged = policy.sanitizeText(rawName) != rawName
        let passesLeakCheck: Bool = {
            do {
                try policy.verifyNoLeaks(in: candidate, context: "log-filename")
                return true
            } catch {
                return false
            }
        }()

        if isSimpleASCII && !redactionChanged && passesLeakCheck && !existingNames.contains(candidate) {
            existingNames.insert(candidate)
            return candidate
        }

        var fallbackIndex = index
        while true {
            let fallback = String(format: "logs-redacted-%02d.%@", fallbackIndex, safeExt)
            if existingNames.insert(fallback).inserted {
                return fallback
            }
            fallbackIndex += 1
        }
    }

    private func readBoundedUTF8(from url: URL, maxBytes: Int) -> String? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        let fileSize = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.int64Value ?? 0
        if fileSize > Int64(maxBytes) {
            let offset = UInt64(fileSize - Int64(maxBytes))
            try? handle.seek(toOffset: offset)
        }
        guard let data = try? handle.readToEnd() else { return nil }
        let text = String(decoding: data, as: UTF8.self)
        if fileSize > Int64(maxBytes) {
            return "[Truncated to last \(maxBytes) bytes]\n" + text
        }
        return text
    }

    private func buildSystemSummary(date: Date, strictMode: Bool, versionInfo: AppVersionInfo) -> String {
        let info = Bundle.main.infoDictionary
        let appName = (info?["CFBundleName"] as? String) ?? "LocalConvert"
        let bundleID = (info?["CFBundleIdentifier"] as? String) ?? "com.localconvert.app"
        let osVersion = ProcessInfo.processInfo.operatingSystemVersionString
        let logsPath = strictMode ? "[PATH_REDACTED]" : (logsDirectoryOverride ?? AppStoragePaths.logsDirectory).path
        let supportPath = strictMode ? "[PATH_REDACTED]" : AppStoragePaths.applicationSupportDirectory.path

        let formatter = ISO8601DateFormatter()
        return """
        LocalConvert Redacted Diagnostic Bundle
        GeneratedAt: \(formatter.string(from: date))
        App: \(appName) (\(bundleID))
        Version: \(versionInfo.displayVersionString)
        Architecture: arm64
        macOS: \(osVersion)
        VerboseLoggingEnabled: \(DiagnosticLogManager.isVerboseLoggingEnabled())
        LogsDirectory: \(logsPath)
        ApplicationSupportDirectory: \(supportPath)
        """
    }

    private func buildSettingsSummary(strictMode: Bool) -> String {
        let defaults = AppStoragePaths.userDefaults
        let appearance = defaults.string(forKey: "settings.appearanceMode") ?? "System"
        let outputLoc = defaults.string(forKey: "settings.defaultOutputLocation") ?? "Same Folder"
        let customDir = defaults.string(forKey: "settings.customOutputDirectoryPath") ?? ""
        let displayedCustomDir: String
        if customDir.isEmpty {
            displayedCustomDir = "(none)"
        } else {
            displayedCustomDir = strictMode ? "[PATH_REDACTED]" : customDir
        }
        let collision = defaults.string(forKey: "settings.existingFileHandling") ?? "Create Unique"
        let concurrency = defaults.string(forKey: "settings.concurrentConversions") ?? "Automatic"
        let verbose = defaults.bool(forKey: "settings.verboseLogging")
        return """
        AppearanceMode: \(appearance)
        DefaultOutputLocation: \(outputLoc)
        CustomOutputDirectory: \(displayedCustomDir)
        ExistingFileHandling: \(collision)
        ConcurrentConversions: \(concurrency)
        VerboseLogging: \(verbose)
        """
    }

    private func createZipArchive(fromFolderNamed folderName: String, inDirectory baseDir: URL, outputZipURL: URL) throws {
        let result = try Self.runBoundedProcess(
            executablePath: Self.bsdtarPath,
            arguments: ["--format=zip", "-cf", outputZipURL.path, "-C", baseDir.path, "--", folderName],
            maxOutputBytes: 256 * 1024
        )
        guard result.exitCode == 0 else {
            let trimmed = String(decoding: result.stderr, as: UTF8.self)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let errText = trimmed.isEmpty ? "exit \(result.exitCode)" : trimmed
            throw DiagnosticBundleExportError.archiveCreationFailed(errText)
        }
    }

    private static func runBoundedProcess(
        executablePath: String,
        arguments: [String],
        maxOutputBytes: Int,
        timeout: TimeInterval = SubprocessTimeoutPolicy.archiveAndDiagnosticSeconds
    ) throws -> (exitCode: Int32, stdout: Data, stderr: Data) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executablePath)
        process.arguments = arguments

        do {
            let output = try AsyncProcessRunner.runSync(
                process,
                stdin: .nullDevice,
                timeout: timeout,
                maxStdoutBytes: maxOutputBytes,
                maxStderrBytes: 256 * 1024
            )
            return (output.terminationStatus, output.stdout, output.stderr)
        } catch {
            throw DiagnosticBundleExportError.archiveCreationFailed(error.localizedDescription)
        }
    }
}

// MARK: - Shared UI Export Coordinator

@MainActor
enum DiagnosticBundleExportCoordinator {

    static func promptDestinationURL(defaultDate: Date = Date()) -> URL? {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.zip]
        panel.canCreateDirectories = true
        panel.nameFieldStringValue = DiagnosticBundleExporter.defaultExportFilename(date: defaultDate)
        panel.prompt = String(localized: "Export")
        guard panel.runModal() == .OK else { return nil }
        return panel.url
    }

    static func exportQueueBundle(
        to destinationURL: URL,
        appState: AppState?
    ) async throws -> DiagnosticBundleExportResult {
        let snapshot: QueueDiagnosticInputSnapshot
        if let appState {
            snapshot = DiagnosticBundleExporter.captureQueueSnapshot(
                queue: appState.conversionQueue,
                manager: appState.conversionManager,
                historyManager: appState.historyManager,
                settings: .shared
            )
        } else {
            snapshot = QueueDiagnosticInputSnapshot(
                capturedAt: Date(),
                pendingCount: 0,
                activeJobCount: 0,
                completedCount: 0,
                failedCount: 0,
                cancelledCount: 0,
                totalCount: 0,
                isEnergyThrottled: false,
                effectiveWorkerLimit: 1,
                isPreventingSystemSleep: false,
                isSuppressingAutomaticTermination: false,
                pendingSleepCountdownSeconds: nil,
                jobs: [],
                recentHistory: [],
                customOutputDirectory: nil
            )
        }

        return try await Task.detached(priority: .userInitiated) {
            try DiagnosticBundleExporter().exportQueueDiagnosticBundle(
                to: destinationURL,
                queueSnapshot: snapshot,
                policy: .overwrite
            )
        }.value
    }
}

// MARK: - Opt-In Update Check Service & Redirect-Aware GitHub Host Pinning (AUD-017)

/// Distinguishes allowed HTTPS hosts for GitHub update checks by endpoint role and fails closed
/// on any scheme downgrade, userinfo injection, non-443 port, or unexpected host.
enum GitHubUpdateHostPolicy: Sendable {
    enum EndpointRole: Sendable {
        /// GitHub Releases JSON metadata API requests (`https://api.github.com/...`).
        case releaseMetadataAPI
        /// Browser release page links (`html_url`, `https://github.com/...`).
        case browserReleasePage
        /// Optional release asset redirect hosts if asset downloads are ever added.
        case releaseAssetDownload
    }

    static func allowedHosts(for role: EndpointRole) -> Set<String> {
        switch role {
        case .releaseMetadataAPI:
            return ["api.github.com"]
        case .browserReleasePage:
            return ["github.com"]
        case .releaseAssetDownload:
            return [
                "github.com",
                "objects.githubusercontent.com",
                "release-assets.githubusercontent.com"
            ]
        }
    }

    /// Validates that `url` uses HTTPS, has no embedded userinfo, uses default/443 port,
    /// and targets an exact host permitted for `role`.
    @discardableResult
    static func validateURL(_ url: URL, role: EndpointRole) throws -> URL {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: true),
              components.scheme?.lowercased() == "https",
              components.user == nil,
              components.password == nil,
              (components.port == nil || components.port == 443),
              let rawHost = components.host?.trimmingCharacters(in: CharacterSet(charactersIn: ".")).lowercased(),
              !rawHost.isEmpty,
              allowedHosts(for: role).contains(rawHost) else {
            throw UpdateCheckError.insecureReleaseURL(url.absoluteString)
        }
        return url
    }
}

/// `URLSessionTaskDelegate` that validates every HTTP redirect hop against `GitHubUpdateHostPolicy`
/// and fails closed without contacting disallowed hosts or downgraded `http://` targets.
final class PinnedGitHubRedirectDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    private let role: GitHubUpdateHostPolicy.EndpointRole
    private let rejectedURLState = OSAllocatedUnfairLock<URL?>(initialState: nil)

    init(role: GitHubUpdateHostPolicy.EndpointRole = .releaseMetadataAPI) {
        self.role = role
    }

    var rejectedRedirectURL: URL? {
        rejectedURLState.withLock { $0 }
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        guard let targetURL = request.url else {
            rejectedURLState.withLock { $0 = response.url ?? URL(string: "about:blank") }
            completionHandler(nil)
            task.cancel()
            return
        }
        do {
            try GitHubUpdateHostPolicy.validateURL(targetURL, role: role)
            completionHandler(request)
        } catch {
            rejectedURLState.withLock { $0 = targetURL }
            completionHandler(nil)
            task.cancel()
        }
    }
}

protocol UpdateCheckTransport: Sendable {
    func fetchLatestReleaseData(from url: URL) async throws -> (Data, URLResponse)
}

struct URLSessionUpdateCheckTransport: UpdateCheckTransport, Sendable {
    private let sessionConfiguration: URLSessionConfiguration?

    init(sessionConfiguration: URLSessionConfiguration? = nil) {
        self.sessionConfiguration = sessionConfiguration
    }

    func fetchLatestReleaseData(from url: URL) async throws -> (Data, URLResponse) {
        try GitHubUpdateHostPolicy.validateURL(url, role: .releaseMetadataAPI)
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.timeoutInterval = 12
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("LocalConvert", forHTTPHeaderField: "User-Agent")

        let redirectDelegate = PinnedGitHubRedirectDelegate(role: .releaseMetadataAPI)
        let data: Data
        let response: URLResponse
        do {
            if let config = sessionConfiguration {
                let session = URLSession(configuration: config)
                defer { session.finishTasksAndInvalidate() }
                (data, response) = try await session.data(for: request, delegate: redirectDelegate)
            } else {
                (data, response) = try await URLSession.shared.data(for: request, delegate: redirectDelegate)
            }
        } catch {
            if let rejected = redirectDelegate.rejectedRedirectURL {
                throw UpdateCheckError.insecureReleaseURL(rejected.absoluteString)
            }
            throw error
        }

        if let rejected = redirectDelegate.rejectedRedirectURL {
            throw UpdateCheckError.insecureReleaseURL(rejected.absoluteString)
        }
        if let finalURL = response.url {
            try GitHubUpdateHostPolicy.validateURL(finalURL, role: .releaseMetadataAPI)
        }
        return (data, response)
    }
}

enum UpdateCheckError: Error, LocalizedError, Equatable, Sendable {
    case httpStatusError(Int)
    case invalidReleasePayload(String)
    case insecureReleaseURL(String)

    var errorDescription: String? {
        switch self {
        case .httpStatusError(let status):
            return String(localized: "Update server returned HTTP status \(status).")
        case .invalidReleasePayload(let detail):
            return String(localized: "Could not parse release information: \(detail)")
        case .insecureReleaseURL(let urlString):
            return String(localized: "Rejected non-HTTPS release URL: \(urlString)")
        }
    }
}

struct GitHubReleasePayload: Codable, Equatable, Sendable {
    let tagName: String
    let name: String?
    let htmlURL: String
    let publishedAt: String?
    let body: String?

    enum CodingKeys: String, CodingKey {
        case tagName = "tag_name"
        case name
        case htmlURL = "html_url"
        case publishedAt = "published_at"
        case body
    }
}

struct UpdateCheckResult: Equatable, Sendable {
    let currentVersion: String
    let latestVersion: String
    let isUpdateAvailable: Bool
    let releaseURL: URL?
    let releaseNotesSummary: String?
    let checkedAt: Date
}

struct SemanticVersion: Comparable, Equatable, Sendable {
    let major: Int
    let minor: Int
    let patch: Int
    let prerelease: String?

    init?(parsing raw: String) {
        var trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("v") || trimmed.hasPrefix("V") {
            trimmed.removeFirst()
        }
        guard !trimmed.isEmpty else { return nil }

        // Strip build metadata (+...)
        if let plusIndex = trimmed.firstIndex(of: "+") {
            trimmed = String(trimmed[..<plusIndex])
        }

        let prereleaseSplit = trimmed.split(separator: "-", maxSplits: 1, omittingEmptySubsequences: false)
        let corePart = String(prereleaseSplit[0])
        let prePart = prereleaseSplit.count > 1 && !prereleaseSplit[1].isEmpty ? String(prereleaseSplit[1]) : nil

        let components = corePart.split(separator: ".", omittingEmptySubsequences: false)
        guard (1...3).contains(components.count) else { return nil }
        var nums: [Int] = []
        for comp in components {
            guard let val = Int(comp), val >= 0 else { return nil }
            nums.append(val)
        }

        self.major = nums[0]
        self.minor = nums.count > 1 ? nums[1] : 0
        self.patch = nums.count > 2 ? nums[2] : 0
        self.prerelease = prePart
    }

    static func < (lhs: SemanticVersion, rhs: SemanticVersion) -> Bool {
        if lhs.major != rhs.major { return lhs.major < rhs.major }
        if lhs.minor != rhs.minor { return lhs.minor < rhs.minor }
        if lhs.patch != rhs.patch { return lhs.patch < rhs.patch }

        // A normal version has higher precedence than a pre-release version (1.0.0 > 1.0.0-beta.1)
        switch (lhs.prerelease, rhs.prerelease) {
        case (nil, nil):
            return false
        case (_?, nil):
            return true
        case (nil, _?):
            return false
        case (let lPre?, let rPre?):
            return lPre.compare(rPre, options: [.numeric, .caseInsensitive]) == .orderedAscending
        }
    }

    var normalizedString: String {
        if let prerelease {
            return "\(major).\(minor).\(patch)-\(prerelease)"
        }
        return "\(major).\(minor).\(patch)"
    }
}

/// Opt-in update checker that NEVER performs automatic background network calls.
/// Queries GitHub releases only when `checkForUpdates()` is explicitly invoked by the user.
@MainActor
final class UpdateCheckService: ObservableObject {

    static let shared = UpdateCheckService()
    static let defaultReleasesEndpoint = URL(string: "https://api.github.com/repos/RighteousLife/LocalConvert/releases/latest")!

    @Published private(set) var isChecking: Bool = false
    @Published private(set) var lastResult: UpdateCheckResult? = nil
    @Published private(set) var lastError: String? = nil

    private let transport: any UpdateCheckTransport
    private let endpointURL: URL
    private let currentVersionProvider: @Sendable () -> String

    init(
        transport: any UpdateCheckTransport = URLSessionUpdateCheckTransport(),
        endpointURL: URL = UpdateCheckService.defaultReleasesEndpoint,
        currentVersionProvider: @escaping @Sendable () -> String = {
            AppVersionInfo.current().marketingVersion
        }
    ) {
        self.transport = transport
        self.endpointURL = endpointURL
        self.currentVersionProvider = currentVersionProvider
    }

    nonisolated static func isVersion(_ candidateRaw: String, newerThan currentRaw: String) -> Bool {
        guard let candidate = SemanticVersion(parsing: candidateRaw),
              let current = SemanticVersion(parsing: currentRaw) else {
            return false
        }
        return current < candidate
    }

    nonisolated static func normalizedVersionString(_ raw: String) -> String {
        SemanticVersion(parsing: raw)?.normalizedString ?? raw.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    @discardableResult
    func checkForUpdates() async throws -> UpdateCheckResult {
        isChecking = true
        lastError = nil
        defer { isChecking = false }

        do {
            try GitHubUpdateHostPolicy.validateURL(endpointURL, role: .releaseMetadataAPI)
            let (data, response) = try await transport.fetchLatestReleaseData(from: endpointURL)
            if let finalURL = response.url {
                try GitHubUpdateHostPolicy.validateURL(finalURL, role: .releaseMetadataAPI)
            }
            if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
                throw UpdateCheckError.httpStatusError(http.statusCode)
            }

            let payload: GitHubReleasePayload
            do {
                payload = try JSONDecoder().decode(GitHubReleasePayload.self, from: data)
            } catch {
                throw UpdateCheckError.invalidReleasePayload(error.localizedDescription)
            }

            guard let releaseURL = URL(string: payload.htmlURL) else {
                throw UpdateCheckError.insecureReleaseURL(payload.htmlURL)
            }
            try GitHubUpdateHostPolicy.validateURL(releaseURL, role: .browserReleasePage)

            let rawCurrent = currentVersionProvider()
            let normalizedCurrent = Self.normalizedVersionString(rawCurrent)
            let normalizedLatest = Self.normalizedVersionString(payload.tagName)
            let updateAvailable = Self.isVersion(payload.tagName, newerThan: rawCurrent)

            let summary = payload.body?
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .split(separator: "\n", maxSplits: 3, omittingEmptySubsequences: true)
                .prefix(3)
                .map(String.init)
                .joined(separator: "\n")

            let result = UpdateCheckResult(
                currentVersion: normalizedCurrent,
                latestVersion: normalizedLatest,
                isUpdateAvailable: updateAvailable,
                releaseURL: releaseURL,
                releaseNotesSummary: summary?.isEmpty == true ? nil : summary,
                checkedAt: Date()
            )
            lastResult = result
            return result
        } catch {
            lastError = error.localizedDescription
            throw error
        }
    }
}
