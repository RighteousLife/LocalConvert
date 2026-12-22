import CoreText
import Foundation
import PDFKit
import os.log

// MARK: - Office Pre-Flight Models

/// Five mutually exclusive font availability states.
/// Metric substitution is explicitly distinct from exact equivalence (`installed` / `embedded`).
enum OfficeFontAvailabilityStatus: String, CaseIterable, Codable, Equatable, Sendable {
    case embedded
    case installed
    case metricSubstituted
    case missing
    case unknownOrUnverifiable

    var displayLabel: String {
        switch self {
        case .embedded: return String(localized: "Embedded")
        case .installed: return String(localized: "Installed")
        case .metricSubstituted: return String(localized: "Metric-Substituted")
        case .missing: return String(localized: "Missing")
        case .unknownOrUnverifiable: return String(localized: "Unknown / Unverifiable")
        }
    }
}

struct OfficeFontFinding: Identifiable, Codable, Equatable, Sendable {
    var id: String { familyName.lowercased() }
    let familyName: String
    let status: OfficeFontAvailabilityStatus
    let substituteFamily: String?
    let note: String

    init(
        familyName: String,
        status: OfficeFontAvailabilityStatus,
        substituteFamily: String? = nil,
        note: String
    ) {
        self.familyName = familyName
        self.status = status
        self.substituteFamily = substituteFamily
        self.note = note
    }
}

/// Distinguishes unverified static metadata hints from genuinely measured page counts.
enum OfficePreflightPageCountHint: Codable, Equatable, Sendable {
    case staticMetadataHint(Int)
    case pdfMeasuredCount(Int)
    case dryRenderMeasuredCount(Int)
    case unavailable

    var pageCount: Int? {
        switch self {
        case .staticMetadataHint(let count),
             .pdfMeasuredCount(let count),
             .dryRenderMeasuredCount(let count):
            return count
        case .unavailable:
            return nil
        }
    }

    var isVerifiedMeasurement: Bool {
        switch self {
        case .pdfMeasuredCount, .dryRenderMeasuredCount:
            return true
        case .staticMetadataHint, .unavailable:
            return false
        }
    }

    var displaySummary: String {
        switch self {
        case .staticMetadataHint(let count):
            return String(localized: "\(count) pages (static metadata hint — unverified)")
        case .pdfMeasuredCount(let count):
            return String(localized: "\(count) pages (measured from PDF)")
        case .dryRenderMeasuredCount(let count):
            return String(localized: "\(count) pages (measured by dry-render)")
        case .unavailable:
            return String(localized: "Unavailable")
        }
    }
}

struct OfficePreflightReport: Equatable, Sendable {
    let sourceURL: URL
    let sourceFormat: FileFormat?
    let targetFormat: FileFormat?
    let inspectedAt: Date
    let fontFindings: [OfficeFontFinding]
    let pageCountHint: OfficePreflightPageCountHint
    let pdfAverageCharsPerPage: Double?
    let pdfLooksScanned: Bool?
    let embeddedFontFileCount: Int
    let skippedUnsafeEntries: Int
    let xxeRejectedEntries: Int
    let advisories: [String]
    let dryRenderResult: OfficeDryRenderResult?

    var hasLayoutRisk: Bool {
        fontFindings.contains {
            $0.status == .missing || $0.status == .metricSubstituted || $0.status == .unknownOrUnverifiable
        } || (pdfLooksScanned == true)
    }

    func count(for status: OfficeFontAvailabilityStatus) -> Int {
        fontFindings.filter { $0.status == status }.count
    }

    func withDryRenderResult(_ result: OfficeDryRenderResult) -> OfficePreflightReport {
        OfficePreflightReport(
            sourceURL: sourceURL,
            sourceFormat: sourceFormat,
            targetFormat: targetFormat,
            inspectedAt: inspectedAt,
            fontFindings: fontFindings,
            pageCountHint: .dryRenderMeasuredCount(result.measuredPageCount),
            pdfAverageCharsPerPage: pdfAverageCharsPerPage,
            pdfLooksScanned: pdfLooksScanned,
            embeddedFontFileCount: embeddedFontFileCount,
            skippedUnsafeEntries: skippedUnsafeEntries,
            xxeRejectedEntries: xxeRejectedEntries,
            advisories: advisories,
            dryRenderResult: result
        )
    }
}

struct OfficeDryRenderResult: Equatable, Sendable {
    let measuredPageCount: Int
    let staticHintPageCount: Int?
    let pageCountDelta: Int?
    let elapsedSeconds: TimeInterval
    let isolatedWorkspacePath: String
    let observedChildPID: pid_t?
    let workspaceCleanedUp: Bool
}

enum OfficePreflightError: Error, LocalizedError, Equatable, Sendable {
    case fileNotFound
    case sofficeUnavailable
    case dryRenderFailed(String)
    case dryRenderOutputMissing
    case unsafeXMLEntryRejected(String)
    case archiveBudgetExceeded(String)

    var errorDescription: String? {
        switch self {
        case .fileNotFound:
            return String(localized: "The document selected for pre-flight check could not be found.")
        case .sofficeUnavailable:
            return String(localized: "Bundled LibreOffice runtime is unavailable for dry-render layout check.")
        case .dryRenderFailed(let detail):
            return String(localized: "Dry-render layout check failed: \(detail)")
        case .dryRenderOutputMissing:
            return String(localized: "Dry-render completed without producing a measurable PDF.")
        case .unsafeXMLEntryRejected(let reason):
            return String(localized: "Rejected unsafe XML content during pre-flight inspection: \(reason)")
        case .archiveBudgetExceeded(let reason):
            return String(localized: "Archive pre-flight inspection exceeded safety limits: \(reason)")
        }
    }
}

// MARK: - XXE-Safe OOXML Parser

private final class SafeOOXMLParserDelegate: NSObject, XMLParserDelegate {
    let mode: Mode
    var foundFontFamilies: Set<String> = []
    var embeddedFontFamilies: Set<String> = []
    var staticPageCount: Int?
    var staticSlideCount: Int?
    var rejectedUnsafeEntity = false

    private var currentFontName: String?
    private var currentFontHasEmbed = false
    private var currentElementName: String = ""
    private var currentTextBuffer: String = ""

    enum Mode {
        case fontTable
        case appProps
        case contentFonts
    }

    init(mode: Mode) {
        self.mode = mode
    }

    func parser(
        _ parser: XMLParser,
        didStartElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?,
        attributes attributeDict: [String: String]
    ) {
        let local = Self.localName(elementName)
        currentElementName = local
        currentTextBuffer = ""

        switch mode {
        case .fontTable:
            if local == "font" {
                let name = attributeDict.first { Self.localName($0.key) == "name" }?.value
                currentFontName = name?.trimmingCharacters(in: .whitespacesAndNewlines)
                currentFontHasEmbed = false
            } else if local.hasPrefix("embed"), currentFontName != nil {
                currentFontHasEmbed = true
            }
        case .contentFonts:
            if local == "rFonts" {
                for (key, value) in attributeDict {
                    let keyLocal = Self.localName(key)
                    if ["ascii", "hAnsi", "cs", "eastAsia"].contains(keyLocal) {
                        addFontFamily(value)
                    }
                }
            } else if ["latin", "ea", "cs", "sym"].contains(local) {
                if let typeface = attributeDict["typeface"], !typeface.hasPrefix("+") {
                    addFontFamily(typeface)
                }
            }
        case .appProps:
            break
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        if mode == .appProps && (currentElementName == "Pages" || currentElementName == "Slides") {
            if currentTextBuffer.count < 32 {
                currentTextBuffer.append(string)
            }
        }
    }

    func parser(
        _ parser: XMLParser,
        didEndElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?
    ) {
        let local = Self.localName(elementName)
        switch mode {
        case .fontTable:
            if local == "font", let name = currentFontName, !name.isEmpty {
                foundFontFamilies.insert(name)
                if currentFontHasEmbed {
                    embeddedFontFamilies.insert(name)
                }
                currentFontName = nil
                currentFontHasEmbed = false
            }
        case .appProps:
            let trimmed = currentTextBuffer.trimmingCharacters(in: .whitespacesAndNewlines)
            if let value = Int(trimmed), value > 0, value < 100_000 {
                if local == "Pages" {
                    staticPageCount = value
                } else if local == "Slides" {
                    staticSlideCount = value
                }
            }
            currentTextBuffer = ""
        case .contentFonts:
            break
        }
    }

    func parser(_ parser: XMLParser, resolveExternalEntityName name: String, systemID: String?) -> Data? {
        rejectedUnsafeEntity = true
        parser.abortParsing()
        return nil
    }

    func parser(_ parser: XMLParser, foundExternalEntityDeclarationWithName name: String, publicID: String?, systemID: String?) {
        rejectedUnsafeEntity = true
        parser.abortParsing()
    }

    func parser(_ parser: XMLParser, foundInternalEntityDeclarationWithName name: String, value: String?) {
        rejectedUnsafeEntity = true
        parser.abortParsing()
    }

    private func addFontFamily(_ raw: String) {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= 128 else { return }
        foundFontFamilies.insert(trimmed)
    }

    private static func localName(_ name: String) -> String {
        if let colon = name.lastIndex(of: ":") {
            return String(name[name.index(after: colon)...])
        }
        return name
    }
}

// MARK: - Office Pre-Flight Analyzer

enum OfficePreflightAnalyzer: Sendable {

    private static let unzipPath = "/usr/bin/unzip"
    static let maxArchiveEntries = 2048
    static let maxListingStdoutBytes = 2 * 1024 * 1024
    static let maxSubprocessStderrBytes = 256 * 1024
    static let maxXMLEntries = 64
    static let maxSingleXMLEntryBytes = 5 * 1024 * 1024
    static let maxTotalXMLBytes = 20 * 1024 * 1024
    private static let unzipTimeoutSeconds: TimeInterval = 15.0
    private static let logger = Logger(subsystem: "com.localconvert.app", category: "OfficePreflightAnalyzer")

    static let ooxmlExtensions: Set<String> = [
        "docx", "docm", "dotx", "pptx", "pptm", "potx", "ppsx", "xlsx", "xlsm", "xltx"
    ]

    /// Returns true if the given source/target pair supports Office Pre-Flight analysis.
    static func isSupported(sourceFormat: FileFormat?, targetFormat: FileFormat?) -> Bool {
        if let sourceFormat, sourceFormat.category == .document, sourceFormat != .pdf {
            return true
        }
        if sourceFormat == .pdf, let targetFormat, PDFToDocumentEngine.supportedTargetFormats.contains(targetFormat) {
            return true
        }
        return false
    }

    /// Classifies a single font family across the 5 mutually exclusive availability states.
    static func classifyFont(
        familyName: String,
        isEmbedded: Bool,
        installedFamiliesLowercased: Set<String>,
        substitutionPairs: [(from: String, to: String)] = OfficeFontConfigBuilder.metricSubstitutionPairs,
        isUnverifiable: Bool = false
    ) -> OfficeFontFinding {
        let trimmed = familyName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !isUnverifiable else {
            return OfficeFontFinding(
                familyName: trimmed.isEmpty ? "Unknown" : trimmed,
                status: .unknownOrUnverifiable,
                note: String(localized: "Font availability could not be verified from document metadata.")
            )
        }

        if isEmbedded {
            return OfficeFontFinding(
                familyName: trimmed,
                status: .embedded,
                note: String(localized: "Embedded in document package.")
            )
        }

        let lower = trimmed.lowercased()
        if installedFamiliesLowercased.contains(lower) {
            return OfficeFontFinding(
                familyName: trimmed,
                status: .installed,
                note: String(localized: "Exact font family is installed locally.")
            )
        }

        if let pair = substitutionPairs.first(where: { $0.from.lowercased() == lower }),
           installedFamiliesLowercased.contains(pair.to.lowercased()) {
            return OfficeFontFinding(
                familyName: trimmed,
                status: .metricSubstituted,
                substituteFamily: pair.to,
                note: String(localized: "Not installed; metric-compatible substitute '\(pair.to)' will be used (not exact equivalence).")
            )
        }

        return OfficeFontFinding(
            familyName: trimmed,
            status: .missing,
            note: String(localized: "Font is not embedded or installed and no metric substitute is available; line breaks may shift.")
        )
    }

    /// Parses XML bytes strictly rejecting DTDs and external/internal entity declarations (XXE-safe)
    /// across UTF-8, UTF-16LE, and UTF-16BE inputs via shared `SafeXMLParserFactory`.
    static func parseXMLSafely(
        data: Data,
        mode: XMLInspectionMode
    ) throws -> XMLInspectionResult {
        guard data.count <= maxSingleXMLEntryBytes else {
            throw OfficePreflightError.unsafeXMLEntryRejected("XML entry exceeded size cap.")
        }

        let delegateMode: SafeOOXMLParserDelegate.Mode = switch mode {
        case .fontTable: .fontTable
        case .appProps: .appProps
        case .contentFonts: .contentFonts
        }
        let delegate = SafeOOXMLParserDelegate(mode: delegateMode)

        let outcome: SafeXMLParseOutcome
        do {
            outcome = try SafeXMLParserFactory.parse(data: data, delegate: delegate)
        } catch let error as SafeXMLParsingError {
            throw OfficePreflightError.unsafeXMLEntryRejected(error.localizedDescription)
        }

        if delegate.rejectedUnsafeEntity {
            throw OfficePreflightError.unsafeXMLEntryRejected("External or internal XML entity rejected.")
        }
        if !outcome.parseSucceeded {
            return XMLInspectionResult(
                fontFamilies: delegate.foundFontFamilies,
                embeddedFontFamilies: delegate.embeddedFontFamilies,
                staticPageCount: delegate.staticPageCount,
                staticSlideCount: delegate.staticSlideCount,
                parseSucceeded: false
            )
        }

        return XMLInspectionResult(
            fontFamilies: delegate.foundFontFamilies,
            embeddedFontFamilies: delegate.embeddedFontFamilies,
            staticPageCount: delegate.staticPageCount,
            staticSlideCount: delegate.staticSlideCount,
            parseSucceeded: true
        )
    }

    enum XMLInspectionMode: Sendable {
        case fontTable
        case appProps
        case contentFonts
    }

    struct XMLInspectionResult: Equatable, Sendable {
        let fontFamilies: Set<String>
        let embeddedFontFamilies: Set<String>
        let staticPageCount: Int?
        let staticSlideCount: Int?
        let parseSucceeded: Bool
    }

    /// Runs instant static pre-flight analysis without invoking LibreOffice.
    static func analyze(
        url: URL,
        targetFormat: FileFormat? = nil,
        installedFontFamiliesOverride: Set<String>? = nil
    ) async throws -> OfficePreflightReport {
        let fm = FileManager.default
        guard fm.fileExists(atPath: url.path) else {
            throw OfficePreflightError.fileNotFound
        }
        try Task.checkCancellation()

        let ext = url.pathExtension.lowercased()
        let sourceFormat = FileFormat.from(extension: ext)

        if ext == "pdf" || sourceFormat == .pdf {
            return analyzePDFSource(url: url, targetFormat: targetFormat)
        }

        let installedLower: Set<String>
        if let overrideSet = installedFontFamiliesOverride {
            installedLower = Set(overrideSet.map { $0.lowercased() })
        } else {
            installedLower = collectInstalledFontFamiliesLowercased()
        }

        guard ooxmlExtensions.contains(ext) else {
            let finding = OfficeFontFinding(
                familyName: ext.uppercased(),
                status: .unknownOrUnverifiable,
                note: String(localized: "Static font scanning is only available for OOXML packages (.docx, .pptx, .xlsx). Run a dry-render check to verify layout.")
            )
            return OfficePreflightReport(
                sourceURL: url,
                sourceFormat: sourceFormat,
                targetFormat: targetFormat,
                inspectedAt: Date(),
                fontFindings: [finding],
                pageCountHint: .unavailable,
                pdfAverageCharsPerPage: nil,
                pdfLooksScanned: nil,
                embeddedFontFileCount: 0,
                skippedUnsafeEntries: 0,
                xxeRejectedEntries: 0,
                advisories: [String(localized: "Legacy or non-OOXML format — run dry-render check for verified page count.")],
                dryRenderResult: nil
            )
        }

        return try await analyzeOOXMLPackage(
            url: url,
            sourceFormat: sourceFormat,
            targetFormat: targetFormat,
            installedFamiliesLowercased: installedLower
        )
    }

    /// Opt-in headless LibreOffice dry-render layout check inside an isolated per-run temp workspace.
    /// Measures the rendered PDF page count without modifying the source document.
    static func runDryRenderLayoutCheck(
        url: URL,
        staticHint: OfficePreflightPageCountHint = .unavailable,
        sofficeExecutableOverride: String? = nil,
        stagingParentDirectory: URL = FileManager.default.temporaryDirectory,
        timeoutSeconds: TimeInterval = 60.0
    ) async throws -> OfficeDryRenderResult {
        let fm = FileManager.default
        guard fm.fileExists(atPath: url.path) else {
            throw OfficePreflightError.fileNotFound
        }
        try Task.checkCancellation()

        let sofficePath: String
        if let overridePath = sofficeExecutableOverride {
            guard fm.isExecutableFile(atPath: overridePath) else {
                throw OfficePreflightError.sofficeUnavailable
            }
            sofficePath = overridePath
        } else {
            let provider = BundledLibreOfficeProvider()
            guard let resolved = await provider.findExecutablePath(),
                  fm.isExecutableFile(atPath: resolved) else {
                throw OfficePreflightError.sofficeUnavailable
            }
            sofficePath = resolved
        }

        let start = Date()
        let tempRoot = stagingParentDirectory.appendingPathComponent(
            "LocalConvert-OfficePreflight-\(UUID().uuidString)",
            isDirectory: true
        )
        let profileDir = tempRoot.appendingPathComponent("profile", isDirectory: true)
        let outputDir = tempRoot.appendingPathComponent("out", isDirectory: true)
        try fm.createDirectory(at: profileDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: outputDir, withIntermediateDirectories: true)

        var cleanupDone = false
        defer {
            try? fm.removeItem(at: tempRoot)
            cleanupDone = !fm.fileExists(atPath: tempRoot.path)
            _ = cleanupDone
        }

        // Harden input staging strictly into tempRoot/input/ (rejects symlinks & traversal).
        let stagedInput = try BaseLibreOfficeProvider.stageInputForLibreOfficeIfNeeded(url, in: tempRoot)

        let fontEnv = try? OfficeFontConfigBuilder.prepareJobEnvironment(
            in: tempRoot,
            profileDirectory: profileDir,
            sofficePath: sofficePath
        )

        final class PIDBox: @unchecked Sendable {
            private let lock = NSLock()
            private var value: pid_t?
            func store(_ pid: pid_t) {
                lock.lock()
                value = pid
                lock.unlock()
            }
            func load() -> pid_t? {
                lock.lock()
                defer { lock.unlock() }
                return value
            }
        }

        let pidBox = PIDBox()
        try await LibreOfficeProcessLimiter.shared.acquire()
        let sessionID = await MainActor.run {
            AppLifecycleManager.shared.beginBackgroundSubprocessSession()
        }

        let process = Process()
        process.executableURL = URL(fileURLWithPath: sofficePath)
        var args = BaseLibreOfficeProvider.headlessBaseArguments(
            userInstallationArgument: BaseLibreOfficeProvider.userInstallationArgument(for: profileDir)
        )
        args.append(contentsOf: ["--convert-to", "pdf", "--outdir", outputDir.path, stagedInput.path])
        process.arguments = args

        var env = ProcessInfo.processInfo.environment
        env["PYTHONDONTWRITEBYTECODE"] = "1"
        if let overrides = fontEnv?.environmentOverrides {
            for (k, v) in overrides { env[k] = v }
        }
        process.environment = env

        let output: ProcessExecutionOutput
        do {
            output = try await AsyncProcessRunner.run(
                process,
                timeout: timeoutSeconds,
                onLaunch: { pid in
                    pidBox.store(pid)
                    Task { @MainActor in
                        AppLifecycleManager.shared.attachBackgroundSubprocess(pid: pid, to: sessionID)
                    }
                }
            )
            await MainActor.run {
                AppLifecycleManager.shared.endBackgroundSubprocessSession(sessionID)
            }
            await LibreOfficeProcessLimiter.shared.release()
        } catch {
            await MainActor.run {
                AppLifecycleManager.shared.endBackgroundSubprocessSession(sessionID)
            }
            await LibreOfficeProcessLimiter.shared.release()
            throw error
        }

        guard output.terminationStatus == 0 else {
            let stderrText = String(decoding: output.stderr, as: UTF8.self)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            throw OfficePreflightError.dryRenderFailed(
                stderrText.isEmpty ? "exit \(output.terminationStatus)" : stderrText
            )
        }

        // Locate generated PDF inside isolated outputDir.
        let outEntries = (try? fm.contentsOfDirectory(
            at: outputDir,
            includingPropertiesForKeys: [.isRegularFileKey],
            options: [.skipsHiddenFiles]
        )) ?? []
        guard let pdfURL = outEntries.first(where: { $0.pathExtension.lowercased() == "pdf" }) else {
            throw OfficePreflightError.dryRenderOutputMissing
        }

        let measuredCount = readPDFPageCountSync(at: pdfURL)
        guard let measuredCount else {
            throw OfficePreflightError.dryRenderOutputMissing
        }

        let hintCount: Int?
        if case .staticMetadataHint(let count) = staticHint {
            hintCount = count
        } else {
            hintCount = nil
        }

        let elapsed = Date().timeIntervalSince(start)
        let observedPID = pidBox.load()
        try? fm.removeItem(at: tempRoot)
        let verifiedClean = !fm.fileExists(atPath: tempRoot.path)

        return OfficeDryRenderResult(
            measuredPageCount: measuredCount,
            staticHintPageCount: hintCount,
            pageCountDelta: hintCount.map { measuredCount - $0 },
            elapsedSeconds: elapsed,
            isolatedWorkspacePath: tempRoot.path,
            observedChildPID: observedPID,
            workspaceCleanedUp: verifiedClean
        )
    }

    // MARK: - Private Helpers

    private static func analyzePDFSource(url: URL, targetFormat: FileFormat?) -> OfficePreflightReport {
        let density = readPDFDensitySync(at: url)
        let advisories: [String]
        let hint: OfficePreflightPageCountHint
        let fontFindings: [OfficeFontFinding]

        if let density {
            hint = .pdfMeasuredCount(density.pageCount)
            if density.looksScanned {
                advisories = [String(localized: "PDF appears scanned (low selectable text density). Vision OCR is recommended before reverse Office conversion.")]
                fontFindings = [
                    OfficeFontFinding(
                        familyName: "Scanned PDF Text",
                        status: .unknownOrUnverifiable,
                        note: String(localized: "Image-based PDF; embedded font metrics are unavailable until OCR runs.")
                    )
                ]
            } else {
                advisories = []
                fontFindings = [
                    OfficeFontFinding(
                        familyName: "PDF Vector Text",
                        status: .unknownOrUnverifiable,
                        note: String(localized: "PDF-to-Office layout uses PDF text extraction; run a dry-render check to inspect output pagination.")
                    )
                ]
            }
        } else {
            hint = .unavailable
            advisories = [String(localized: "PDF could not be opened (locked or unreadable).")]
            fontFindings = [
                OfficeFontFinding(
                    familyName: "PDF",
                    status: .unknownOrUnverifiable,
                    note: String(localized: "Encrypted or malformed PDF prevents static inspection.")
                )
            ]
        }

        return OfficePreflightReport(
            sourceURL: url,
            sourceFormat: .pdf,
            targetFormat: targetFormat,
            inspectedAt: Date(),
            fontFindings: fontFindings,
            pageCountHint: hint,
            pdfAverageCharsPerPage: density?.averageCharactersPerPage,
            pdfLooksScanned: density?.looksScanned,
            embeddedFontFileCount: 0,
            skippedUnsafeEntries: 0,
            xxeRejectedEntries: 0,
            advisories: advisories,
            dryRenderResult: nil
        )
    }

    private static func analyzeOOXMLPackage(
        url: URL,
        sourceFormat: FileFormat?,
        targetFormat: FileFormat?,
        installedFamiliesLowercased: Set<String>
    ) async throws -> OfficePreflightReport {
        let fm = FileManager.default
        guard fm.isExecutableFile(atPath: unzipPath) else {
            return OfficePreflightReport(
                sourceURL: url,
                sourceFormat: sourceFormat,
                targetFormat: targetFormat,
                inspectedAt: Date(),
                fontFindings: [
                    OfficeFontFinding(
                        familyName: "OOXML",
                        status: .unknownOrUnverifiable,
                        note: String(localized: "Archive utility (/usr/bin/unzip) is unavailable.")
                    )
                ],
                pageCountHint: .unavailable,
                pdfAverageCharsPerPage: nil,
                pdfLooksScanned: nil,
                embeddedFontFileCount: 0,
                skippedUnsafeEntries: 0,
                xxeRejectedEntries: 0,
                advisories: [],
                dryRenderResult: nil
            )
        }

        let listProcess = Process()
        listProcess.executableURL = URL(fileURLWithPath: unzipPath)
        listProcess.arguments = ["-Z1", url.path]
        let listOutput: ProcessExecutionOutput
        do {
            listOutput = try await AsyncProcessRunner.run(
                listProcess,
                timeout: unzipTimeoutSeconds,
                maxStdoutBytes: maxListingStdoutBytes,
                maxStderrBytes: maxSubprocessStderrBytes
            )
        } catch let limitError as ProcessOutputLimitExceededError {
            throw OfficePreflightError.archiveBudgetExceeded(limitError.localizedDescription)
        }

        guard listOutput.terminationStatus == 0,
              let listing = String(data: listOutput.stdout, encoding: .utf8) else {
            return OfficePreflightReport(
                sourceURL: url,
                sourceFormat: sourceFormat,
                targetFormat: targetFormat,
                inspectedAt: Date(),
                fontFindings: [
                    OfficeFontFinding(
                        familyName: "OOXML",
                        status: .unknownOrUnverifiable,
                        note: String(localized: "Unable to read OOXML archive directory (possibly encrypted or malformed).")
                    )
                ],
                pageCountHint: .unavailable,
                pdfAverageCharsPerPage: nil,
                pdfLooksScanned: nil,
                embeddedFontFileCount: 0,
                skippedUnsafeEntries: 0,
                xxeRejectedEntries: 0,
                advisories: [String(localized: "Static OOXML inspection failed; document may be corrupted or encrypted.")],
                dryRenderResult: nil
            )
        }

        let scratchRoot = fm.temporaryDirectory.appendingPathComponent("LocalConvert-PreflightValidate-\(UUID().uuidString)", isDirectory: true)
        let entries = listing.split(whereSeparator: \.isNewline).map(String.init).filter { !$0.isEmpty }
        guard entries.count <= maxArchiveEntries else {
            throw OfficePreflightError.archiveBudgetExceeded("Archive entry count (\(entries.count)) exceeds maximum of \(maxArchiveEntries).")
        }

        var skippedUnsafe = 0
        var xxeRejected = 0
        var embeddedFontFileCount = 0
        var xmlCandidates: [String] = []

        for entry in entries {
            guard !entry.hasSuffix("/") else { continue }
            if entry.hasPrefix("-") {
                skippedUnsafe += 1
                continue
            }
            do {
                _ = try ArchiveInspectorEngine.validateEntryPath(entry, destinationRoot: scratchRoot)
            } catch {
                skippedUnsafe += 1
                continue
            }

            let lower = entry.lowercased()
            if lower.contains("/fonts/") && (lower.hasSuffix(".odttf") || lower.hasSuffix(".ttf") || lower.hasSuffix(".otf") || lower.hasSuffix(".fntdata")) {
                embeddedFontFileCount += 1
                continue
            }
            if isInspectableXMLEntry(lower) {
                xmlCandidates.append(entry)
            }
        }

        var declaredFonts: Set<String> = []
        var embeddedFonts: Set<String> = []
        var staticPageCount: Int?
        var staticSlideCount: Int?
        var hadParseFailure = false
        var totalBytesRead = 0

        for entry in xmlCandidates.prefix(maxXMLEntries) {
            try Task.checkCancellation()
            let remainingBudget = maxTotalXMLBytes - totalBytesRead
            if remainingBudget <= 0 {
                throw OfficePreflightError.archiveBudgetExceeded("Aggregate XML extraction exceeded \(maxTotalXMLBytes) bytes.")
            }

            let escapedEntry = SafeXMLParserFactory.escapeUnzipGlobPattern(entry)
            let readProcess = Process()
            readProcess.executableURL = URL(fileURLWithPath: unzipPath)
            readProcess.arguments = ["-p", url.path, escapedEntry]
            let readOutput: ProcessExecutionOutput
            do {
                readOutput = try await AsyncProcessRunner.run(
                    readProcess,
                    timeout: unzipTimeoutSeconds,
                    maxStdoutBytes: min(maxSingleXMLEntryBytes, remainingBudget),
                    maxStderrBytes: maxSubprocessStderrBytes
                )
            } catch let limitError as ProcessOutputLimitExceededError {
                throw OfficePreflightError.archiveBudgetExceeded("Entry '\(entry)' exceeded byte budget: \(limitError.localizedDescription)")
            }
            guard readOutput.terminationStatus == 0 else { continue }

            let xmlData = readOutput.stdout
            guard !xmlData.isEmpty else { continue }
            guard xmlData.count <= maxSingleXMLEntryBytes,
                  totalBytesRead + xmlData.count <= maxTotalXMLBytes else {
                throw OfficePreflightError.archiveBudgetExceeded("Entry '\(entry)' exceeded byte budget.")
            }
            totalBytesRead += xmlData.count

            let lower = entry.lowercased()
            let mode: XMLInspectionMode
            if lower.hasSuffix("fonttable.xml") {
                mode = .fontTable
            } else if lower == "docprops/app.xml" {
                mode = .appProps
            } else {
                mode = .contentFonts
            }

            do {
                let parsed = try parseXMLSafely(data: xmlData, mode: mode)
                declaredFonts.formUnion(parsed.fontFamilies)
                embeddedFonts.formUnion(parsed.embeddedFontFamilies)
                if let pages = parsed.staticPageCount { staticPageCount = pages }
                if let slides = parsed.staticSlideCount { staticSlideCount = slides }
                if !parsed.parseSucceeded {
                    hadParseFailure = true
                }
            } catch OfficePreflightError.unsafeXMLEntryRejected {
                xxeRejected += 1
            } catch {
                hadParseFailure = true
            }
        }

        var findings: [OfficeFontFinding] = []
        for family in declaredFonts.sorted(by: { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }) {
            let isEmbedded = embeddedFonts.contains(family)
            findings.append(
                classifyFont(
                    familyName: family,
                    isEmbedded: isEmbedded,
                    installedFamiliesLowercased: installedFamiliesLowercased
                )
            )
        }

        if findings.isEmpty {
            findings.append(
                OfficeFontFinding(
                    familyName: "Document Fonts",
                    status: .unknownOrUnverifiable,
                    note: hadParseFailure
                        ? String(localized: "Some XML entries could not be parsed cleanly; font usage is unverifiable.")
                        : String(localized: "No explicit font declarations found in inspected XML entries.")
                )
            )
        }

        let hint: OfficePreflightPageCountHint
        if let slides = staticSlideCount {
            hint = .staticMetadataHint(slides)
        } else if let pages = staticPageCount {
            hint = .staticMetadataHint(pages)
        } else {
            hint = .unavailable
        }

        var advisories: [String] = []
        if case .staticMetadataHint = hint {
            advisories.append(String(localized: "Page count from docProps/app.xml is a static metadata hint only — run Dry-Render Layout Check to measure actual LibreOffice output."))
        }
        if xxeRejected > 0 {
            advisories.append(String(localized: "Blocked \(xxeRejected) XML entries containing unsafe DTD/ENTITY declarations."))
        }
        if skippedUnsafe > 0 {
            advisories.append(String(localized: "Skipped \(skippedUnsafe) unsafe or oversized archive entries."))
        }
        if embeddedFontFileCount > 0 {
            advisories.append(String(localized: "Package contains \(embeddedFontFileCount) embedded font asset(s)."))
        }

        return OfficePreflightReport(
            sourceURL: url,
            sourceFormat: sourceFormat,
            targetFormat: targetFormat,
            inspectedAt: Date(),
            fontFindings: findings,
            pageCountHint: hint,
            pdfAverageCharsPerPage: nil,
            pdfLooksScanned: nil,
            embeddedFontFileCount: embeddedFontFileCount,
            skippedUnsafeEntries: skippedUnsafe,
            xxeRejectedEntries: xxeRejected,
            advisories: advisories,
            dryRenderResult: nil
        )
    }

    private static func isInspectableXMLEntry(_ lowerPath: String) -> Bool {
        guard lowerPath.hasSuffix(".xml") else { return false }
        return lowerPath == "docprops/app.xml"
            || lowerPath.hasSuffix("fonttable.xml")
            || lowerPath == "word/document.xml"
            || lowerPath == "word/styles.xml"
            || lowerPath == "xl/styles.xml"
            || lowerPath.hasPrefix("ppt/slides/slide")
            || lowerPath.hasPrefix("ppt/theme/theme")
            || lowerPath.hasPrefix("word/theme/theme")
    }

    private static func collectInstalledFontFamiliesLowercased() -> Set<String> {
        let cfNames = CTFontManagerCopyAvailableFontFamilyNames() as? [String] ?? []
        var lowerSet = Set(cfNames.map { $0.lowercased() })
        // Include bundled LibreOffice font families if present.
        if let resourceURL = Bundle.main.resourceURL {
            let bundledFontsDir = resourceURL.appendingPathComponent("LibreOffice/Contents/Resources/fonts/truetype", isDirectory: true)
            if let urls = try? FileManager.default.contentsOfDirectory(at: bundledFontsDir, includingPropertiesForKeys: nil) {
                for fontURL in urls where ["ttf", "otf", "ttc"].contains(fontURL.pathExtension.lowercased()) {
                    if let descs = CTFontManagerCreateFontDescriptorsFromURL(fontURL as CFURL) as? [CTFontDescriptor] {
                        for desc in descs {
                            if let family = CTFontDescriptorCopyAttribute(desc, kCTFontFamilyNameAttribute) as? String {
                                lowerSet.insert(family.lowercased())
                            }
                        }
                    }
                }
            }
        }
        return lowerSet
    }

    private nonisolated static func readPDFDensitySync(at url: URL) -> PDFToDocumentEngine.PDFTextDensityReport? {
        guard let doc = PDFDocument(url: url), !doc.isLocked else { return nil }
        return PDFToDocumentEngine.analyzeTextDensity(in: doc)
    }

    private nonisolated static func readPDFPageCountSync(at url: URL) -> Int? {
        guard let doc = PDFDocument(url: url), !doc.isLocked else { return nil }
        return doc.pageCount
    }
}
