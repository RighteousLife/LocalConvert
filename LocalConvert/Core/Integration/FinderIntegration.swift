import Foundation
import AppKit
import Darwin
import os.log

// MARK: - Validation & Result Types

struct FinderValidationResult: Equatable, Sendable {
    var validURLs: [URL]
    var rejectedFolders: [URL]
    var inaccessibleURLs: [URL]
    var unsupportedURLs: [URL]
    
    init(
        validURLs: [URL] = [],
        rejectedFolders: [URL] = [],
        inaccessibleURLs: [URL] = [],
        unsupportedURLs: [URL] = []
    ) {
        self.validURLs = validURLs
        self.rejectedFolders = rejectedFolders
        self.inaccessibleURLs = inaccessibleURLs
        self.unsupportedURLs = unsupportedURLs
    }
}

enum FinderHandoffError: Error, LocalizedError, Equatable, Sendable {
    case invalidScheme(String)
    case malformedURL(String)
    case unsupportedAction(String)
    case emptyInput
    case pathTraversalRejected(String)
    case symlinkRejected(String)
    case notRegularFile(String)
    case fileNotReadable(String)
    case fileNotFound(String)
    case folderRejected(String)
    
    var errorDescription: String? {
        switch self {
        case .invalidScheme(let s):
            return "Invalid URL scheme '\(s)'. Expected 'localconvert'."
        case .malformedURL(let u):
            return "Malformed URL: \(u)"
        case .unsupportedAction(let a):
            return "Unsupported action '\(a)'. Supported actions are 'open' and 'convert'."
        case .emptyInput:
            return "No files specified in conversion request."
        case .pathTraversalRejected(let path):
            return "Path traversal is not allowed: \(path)"
        case .symlinkRejected(let path):
            return "Symbolic links are not allowed in URL requests: \(path)"
        case .notRegularFile(let path):
            return "Target is not a regular file: \(path)"
        case .fileNotReadable(let path):
            return "File is not readable: \(path)"
        case .fileNotFound(let path):
            return "File not found or inaccessible: \(path)"
        case .folderRejected(let path):
            return "Folder input is not supported: \(path)"
        }
    }
}

enum SchemeURLAction: String, Equatable, Sendable {
    case open
    case convert
}

struct RejectedSchemePath: Equatable, Sendable {
    let rawInput: String
    let error: FinderHandoffError

    var displayName: String {
        let candidate = URL(fileURLWithPath: rawInput).lastPathComponent
        return candidate.isEmpty ? rawInput : candidate
    }
}

struct SchemeURLValidationBatch: Equatable, Sendable {
    let action: SchemeURLAction
    let validURLs: [URL]
    let rejectedEntries: [RejectedSchemePath]
    let quickActionKind: String?
    let quickActionID: UUID?

    init(
        action: SchemeURLAction,
        validURLs: [URL],
        rejectedEntries: [RejectedSchemePath],
        quickActionKind: String? = nil,
        quickActionID: UUID? = nil
    ) {
        self.action = action
        self.validURLs = validURLs
        self.rejectedEntries = rejectedEntries
        self.quickActionKind = quickActionKind
        self.quickActionID = quickActionID
    }
}

struct PendingURLConversionRequest: Identifiable, Equatable, Sendable {
    let id: UUID
    let sourceURL: URL
    let stagedURLs: [URL]
    let rejectedEntries: [RejectedSchemePath]
    let quickActionKind: String?
    let quickActionID: UUID?
    let quickActionName: String?

    init(
        id: UUID = UUID(),
        sourceURL: URL,
        stagedURLs: [URL],
        rejectedEntries: [RejectedSchemePath] = [],
        quickActionKind: String? = nil,
        quickActionID: UUID? = nil,
        quickActionName: String? = nil
    ) {
        self.id = id
        self.sourceURL = sourceURL
        self.stagedURLs = stagedURLs
        self.rejectedEntries = rejectedEntries
        self.quickActionKind = quickActionKind
        self.quickActionID = quickActionID
        self.quickActionName = quickActionName
    }

    var resolvedFilenames: [String] {
        stagedURLs.map { $0.lastPathComponent }
    }

    var resolvedFilePaths: [String] {
        stagedURLs.map { $0.path }
    }
}

// MARK: - Finder Handoff Handler

final class FinderHandoffHandler: Sendable {
    
    private static let logger = Logger(subsystem: "com.localconvert.app", category: "FinderIntegration")
    
    /// Validates a single local file URL using the exact same security rules as `LC-002` URL scheme paths:
    /// rejects non-file URLs, null bytes, path traversal, symlinks (target or ancestors except genuine macOS root symlinks),
    /// directories, non-regular files (FIFOs/sockets/devices), missing files, and unreadable files.
    static func validateInputFileURL(_ url: URL) -> Result<URL, FinderHandoffError> {
        guard url.isFileURL else {
            return .failure(.malformedURL(url.absoluteString))
        }

        if url.absoluteString.lowercased().contains("%00") || url.absoluteString.contains("\0") {
            return .failure(.malformedURL("URL contains null byte"))
        }

        if let decodedAbsolute = url.absoluteString.removingPercentEncoding,
           decodedAbsolute.split(separator: "/").contains("..") {
            return .failure(.pathTraversalRejected(url.path))
        }

        let nsURL = url as NSURL
        let pathURL = nsURL.isFileReferenceURL() ? (nsURL.filePathURL ?? url) : url
        return validateSchemeFilePath(pathURL.path)
    }

    /// Validates and deduplicates a batch of local file URLs using `validateInputFileURL(_:)`.
    static func validateInputFileURLs(_ urls: [URL]) -> (validURLs: [URL], rejectedEntries: [RejectedSchemePath]) {
        var validURLs: [URL] = []
        var seenStandardizedPaths = Set<String>()
        var rejectedEntries: [RejectedSchemePath] = []

        for url in urls {
            switch validateInputFileURL(url) {
            case .success(let safeURL):
                let dedupKey = safeURL.standardizedFileURL.path
                if seenStandardizedPaths.insert(dedupKey).inserted {
                    validURLs.append(safeURL)
                }
            case .failure(let error):
                logger.warning("Rejected input file '\(url.lastPathComponent, privacy: .private)': \(error.localizedDescription, privacy: .private)")
                rejectedEntries.append(RejectedSchemePath(rawInput: url.path.isEmpty ? url.absoluteString : url.path, error: error))
            }
        }

        return (validURLs, rejectedEntries)
    }

    /// Validates, checks permissions, and categorizes input URLs using shared `LC-002` safe file rules.
    static func validateAndSanitize(
        urls: [URL],
        registry: ConversionRegistry = ConversionRegistry.shared,
        fileDetector: FileDetector = FileDetector()
    ) -> FinderValidationResult {
        var result = FinderValidationResult()
        let fileManager = FileManager.default

        for rawURL in urls {
            let candidateURL: URL
            switch validateInputFileURL(rawURL) {
            case .success(let safeURL):
                candidateURL = safeURL
            case .failure(.folderRejected(let path)):
                let folderURL = URL(fileURLWithPath: path, isDirectory: true).standardizedFileURL
                var dirStat = Darwin.stat()
                let isRealDirectory = Darwin.lstat(folderURL.path, &dirStat) == 0 && (dirStat.st_mode & S_IFMT) == S_IFDIR
                if isRealDirectory,
                   validateAncestorComponentsHaveNoSymlinks(for: folderURL.path) == nil,
                   FileDetector.isIWorkPackageBundle(url: folderURL),
                   fileManager.isReadableFile(atPath: folderURL.path),
                   Darwin.access(folderURL.path, R_OK) == 0 {
                    candidateURL = folderURL
                } else {
                    logger.warning("Rejected folder from selection: \(folderURL.lastPathComponent, privacy: .private)")
                    result.rejectedFolders.append(folderURL)
                    continue
                }
            case .failure(let error):
                logger.warning("Rejected inaccessible or unsafe item '\(rawURL.lastPathComponent, privacy: .private)': \(error.localizedDescription, privacy: .private)")
                result.inaccessibleURLs.append(rawURL.standardizedFileURL)
                continue
            }

            // Check format support
            let detection = fileDetector.detect(url: candidateURL)
            if let format = detection.bestFormat {
                let availableTargets = registry.supportedOutputFormats(for: format)
                if availableTargets.isEmpty {
                    logger.info("Unsupported format for conversion: \(format.rawValue, privacy: .public)")
                    result.unsupportedURLs.append(candidateURL)
                } else {
                    result.validURLs.append(candidateURL)
                }
            } else {
                logger.info("Unknown format for item: \(candidateURL.lastPathComponent, privacy: .private)")
                result.unsupportedURLs.append(candidateURL)
            }
        }

        return result
    }
    
    /// Parses custom scheme URLs, e.g. localconvert://open?file=/path/to/file or localconvert://convert?files=p1,p2.
    /// Rejects any invalid scheme, unsupported action, traversal, symlink, directory, non-regular file, or unreadable path.
    static func parseSchemeURL(_ url: URL) -> Result<[URL], FinderHandoffError> {
        switch parseAndValidateSchemeURL(url, allowPartialSuccess: false) {
        case .success(let batch):
            return .success(batch.validURLs)
        case .failure(let error):
            return .failure(error)
        }
    }

    /// Parses and security-validates custom scheme URLs with mixed-batch support.
    /// Valid regular readable non-symlink files are returned in `validURLs`, while invalid entries are collected in `rejectedEntries`.
    /// Fails only when the URL itself is invalid/empty or when zero valid files remain.
    static func parseAndValidateSchemeURL(
        _ url: URL,
        allowPartialSuccess: Bool = true
    ) -> Result<SchemeURLValidationBatch, FinderHandoffError> {
        guard let scheme = url.scheme?.lowercased(), scheme == "localconvert" else {
            return .failure(.invalidScheme(url.scheme ?? ""))
        }

        if url.absoluteString.lowercased().contains("%00") || url.absoluteString.contains("\0") {
            return .failure(.malformedURL("URL contains null byte"))
        }

        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            return .failure(.malformedURL(url.absoluteString))
        }

        if components.user != nil || components.password != nil || components.port != nil || components.fragment != nil {
            return .failure(.malformedURL(url.absoluteString))
        }

        let rawAction = (components.host ?? "").lowercased()
        let action: SchemeURLAction
        switch rawAction {
        case "convert":
            action = .convert
        case "open", "":
            action = .open
        default:
            return .failure(.unsupportedAction(rawAction))
        }

        var candidatePaths: [String] = []
        var preParseRejected: [RejectedSchemePath] = []
        var quickActionKind: String? = nil
        var quickActionID: UUID? = nil

        if let queryItems = components.queryItems {
            for item in queryItems {
                let key = item.name.lowercased()
                switch key {
                case "file", "path", "url":
                    guard let value = item.value?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty else {
                        preParseRejected.append(RejectedSchemePath(rawInput: item.name, error: .emptyInput))
                        continue
                    }
                    candidatePaths.append(value)
                case "files", "paths":
                    guard let value = item.value?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty else {
                        preParseRejected.append(RejectedSchemePath(rawInput: item.name, error: .emptyInput))
                        continue
                    }
                    let split = value.components(separatedBy: ",").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                    for segment in split {
                        if segment.isEmpty {
                            preParseRejected.append(RejectedSchemePath(rawInput: "(empty)", error: .malformedURL("Empty path entry in '\(item.name)'")))
                        } else {
                            candidatePaths.append(segment)
                        }
                    }
                case "qakind":
                    if let val = item.value?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
                       val == "preset" || val == "pipeline" {
                        quickActionKind = val
                    }
                case "qaid":
                    if let val = item.value?.trimmingCharacters(in: .whitespacesAndNewlines),
                       let parsedUUID = UUID(uuidString: val) {
                        quickActionID = parsedUUID
                    }
                default:
                    break
                }
            }
        }

        // Also support path-based payload: localconvert:///Users/...
        if candidatePaths.isEmpty, !components.path.isEmpty, components.path != "/" {
            candidatePaths.append(components.path)
        }

        guard !candidatePaths.isEmpty else {
            return .failure(.emptyInput)
        }

        var validURLs: [URL] = []
        var seenStandardizedPaths = Set<String>()
        var rejectedEntries: [RejectedSchemePath] = preParseRejected

        for rawPath in candidatePaths {
            switch validateSchemeFilePath(rawPath) {
            case .success(let validatedURL):
                let dedupKey = validatedURL.standardizedFileURL.path
                if seenStandardizedPaths.insert(dedupKey).inserted {
                    validURLs.append(validatedURL)
                }
            case .failure(let error):
                logger.warning("Rejected URL scheme path '\(rawPath, privacy: .private)': \(error.localizedDescription, privacy: .private)")
                if !allowPartialSuccess {
                    return .failure(error)
                }
                rejectedEntries.append(RejectedSchemePath(rawInput: rawPath, error: error))
            }
        }

        if !allowPartialSuccess, let firstPreParse = preParseRejected.first {
            return .failure(firstPreParse.error)
        }

        guard !validURLs.isEmpty else {
            return .failure(rejectedEntries.first?.error ?? .emptyInput)
        }

        return .success(
            SchemeURLValidationBatch(
                action: action,
                validURLs: validURLs,
                rejectedEntries: rejectedEntries,
                quickActionKind: quickActionKind,
                quickActionID: quickActionID
            )
        )
    }

    /// Validates a single file path received from a custom URL scheme without following symlinks.
    static func validateSchemeFilePath(_ rawPath: String) -> Result<URL, FinderHandoffError> {
        guard !rawPath.isEmpty else {
            return .failure(.emptyInput)
        }
        if rawPath.contains("\0") || rawPath.unicodeScalars.contains(where: { $0.value == 0 || $0.value == 0x0A || $0.value == 0x0D }) {
            return .failure(.malformedURL("Path contains invalid control characters"))
        }

        let candidatePath: String
        if rawPath.lowercased().hasPrefix("file://") {
            let afterScheme = String(rawPath.dropFirst("file://".count))
            if afterScheme.split(separator: "/").contains("..") {
                return .failure(.pathTraversalRejected(rawPath))
            }
            if let decodedURL = URL(string: rawPath), decodedURL.isFileURL {
                if let host = decodedURL.host, !host.isEmpty, host.lowercased() != "localhost" {
                    return .failure(.malformedURL(rawPath))
                }
                candidatePath = decodedURL.path
            } else if afterScheme.hasPrefix("/") {
                candidatePath = afterScheme.removingPercentEncoding ?? afterScheme
            } else if afterScheme.lowercased().hasPrefix("localhost/") {
                let trimmed = String(afterScheme.dropFirst("localhost".count))
                candidatePath = trimmed.removingPercentEncoding ?? trimmed
            } else {
                return .failure(.malformedURL(rawPath))
            }
        } else {
            candidatePath = rawPath
        }

        if candidatePath.contains("\0") {
            return .failure(.malformedURL("Path contains null byte"))
        }

        guard candidatePath.hasPrefix("/") else {
            return .failure(.malformedURL(rawPath))
        }

        let rawComponents = candidatePath.split(separator: "/", omittingEmptySubsequences: true)
        if rawComponents.contains("..") {
            return .failure(.pathTraversalRejected(candidatePath))
        }

        let fileURL = URL(fileURLWithPath: candidatePath).standardizedFileURL
        let filePath = fileURL.path

        var targetStat = Darwin.stat()
        if Darwin.lstat(filePath, &targetStat) != 0 {
            let err = errno
            if err == EACCES || err == EPERM {
                return .failure(.fileNotReadable(filePath))
            }
            return .failure(.fileNotFound(filePath))
        }

        let targetType = targetStat.st_mode & S_IFMT
        if targetType == S_IFLNK {
            return .failure(.symlinkRejected(filePath))
        }

        // Check every ancestor component for symlinks (allowing only genuine macOS root symlinks /var, /tmp, /etc).
        if let ancestorError = validateAncestorComponentsHaveNoSymlinks(for: filePath) {
            return .failure(ancestorError)
        }

        let resourceValues = try? fileURL.resourceValues(forKeys: [.isSymbolicLinkKey, .isRegularFileKey, .isDirectoryKey])
        if resourceValues?.isSymbolicLink == true {
            return .failure(.symlinkRejected(filePath))
        }

        if targetType == S_IFDIR || resourceValues?.isDirectory == true {
            return .failure(.folderRejected(filePath))
        }

        guard targetType == S_IFREG, resourceValues?.isRegularFile == true else {
            return .failure(.notRegularFile(filePath))
        }

        guard FileManager.default.isReadableFile(atPath: filePath),
              Darwin.access(filePath, R_OK) == 0 else {
            return .failure(.fileNotReadable(filePath))
        }

        return .success(fileURL)
    }

    private static func validateAncestorComponentsHaveNoSymlinks(for standardizedPath: String) -> FinderHandoffError? {
        let components = standardizedPath.split(separator: "/", omittingEmptySubsequences: true)
        guard components.count > 1 else { return nil }

        var currentPrefix = ""
        for index in 0..<(components.count - 1) {
            currentPrefix += "/" + components[index]
            var compStat = Darwin.stat()
            if Darwin.lstat(currentPrefix, &compStat) != 0 {
                let err = errno
                if err == EACCES || err == EPERM {
                    return .fileNotReadable(standardizedPath)
                }
                return .fileNotFound(standardizedPath)
            }
            if (compStat.st_mode & S_IFMT) == S_IFLNK {
                if index == 0, isGenuineMacOSRootSymlink(path: currentPrefix, statInfo: compStat) {
                    continue
                }
                return .symlinkRejected(standardizedPath)
            }
        }
        return nil
    }

    private static func isGenuineMacOSRootSymlink(path: String, statInfo: Darwin.stat) -> Bool {
        guard statInfo.st_uid == 0 else { return false }
        let expectedTarget: String
        switch path {
        case "/var":
            expectedTarget = "private/var"
        case "/tmp":
            expectedTarget = "private/tmp"
        case "/etc":
            expectedTarget = "private/etc"
        default:
            return false
        }
        return readlinkTarget(at: path) == expectedTarget
    }

    private static func readlinkTarget(at path: String) -> String? {
        var buffer = [CChar](repeating: 0, count: Int(PATH_MAX) + 1)
        let length = Darwin.readlink(path, &buffer, buffer.count - 1)
        guard length > 0 else { return nil }
        buffer[length] = 0
        return buffer.withUnsafeBufferPointer { ptr in
            ptr.baseAddress.map { String(cString: $0) }
        }
    }
    
    /// Reads file URLs from NSPasteboard (used by macOS Services)
    static func extractPasteboardURLs(_ pboard: NSPasteboard) -> [URL] {
        guard let classes = [NSURL.self] as? [AnyClass] else { return [] }
        let options: [NSPasteboard.ReadingOptionKey: Any] = [
            .urlReadingFileURLsOnly: true
        ]
        
        if let urls = pboard.readObjects(forClasses: classes, options: options) as? [URL], !urls.isEmpty {
            return urls
        }
        
        // Fallback to property list
        if let plist = pboard.propertyList(forType: .init("NSFilenamesPboardType")) as? [String] {
            return plist.map { URL(fileURLWithPath: $0) }
        }
        
        return []
    }
}

// MARK: - macOS Services Provider

@MainActor
@objc final class ServicesProvider: NSObject {
    
    private let logger = Logger(subsystem: "com.localconvert.app", category: "ServicesProvider")
    
    var onFilesReceived: (@MainActor ([URL]) -> Void)?
    var onFilesReceivedWithAction: (@MainActor ([URL], String) -> Void)?
    
    override init() {
        super.init()
    }
    
    @objc func handleServicesConvert(
        _ pboard: NSPasteboard,
        userData: String,
        error: AutoreleasingUnsafeMutablePointer<NSString?>
    ) {
        processService(pboard, action: "convert")
    }
    
    @objc func handleConvertPDF(
        _ pboard: NSPasteboard,
        userData: String,
        error: AutoreleasingUnsafeMutablePointer<NSString?>
    ) {
        processService(pboard, action: "pdf")
    }
    
    @objc func handleConvertWebP(
        _ pboard: NSPasteboard,
        userData: String,
        error: AutoreleasingUnsafeMutablePointer<NSString?>
    ) {
        processService(pboard, action: "webp")
    }
    
    @objc func handleConvertMP4(
        _ pboard: NSPasteboard,
        userData: String,
        error: AutoreleasingUnsafeMutablePointer<NSString?>
    ) {
        processService(pboard, action: "mp4")
    }
    
    @objc func handleExtractAudio(
        _ pboard: NSPasteboard,
        userData: String,
        error: AutoreleasingUnsafeMutablePointer<NSString?>
    ) {
        processService(pboard, action: "extract_audio")
    }
    
    @objc func handleMergePDFs(
        _ pboard: NSPasteboard,
        userData: String,
        error: AutoreleasingUnsafeMutablePointer<NSString?>
    ) {
        processService(pboard, action: "merge_pdfs")
    }
    
    @objc func handleExtractPDF(
        _ pboard: NSPasteboard,
        userData: String,
        error: AutoreleasingUnsafeMutablePointer<NSString?>
    ) {
        processService(pboard, action: "extract_pdf")
    }
    
    @objc func handleCompressPDF(
        _ pboard: NSPasteboard,
        userData: String,
        error: AutoreleasingUnsafeMutablePointer<NSString?>
    ) {
        processService(pboard, action: "compress_pdf")
    }
    
    static func validateQuickActionURLs(_ urls: [URL]) -> (validURLs: [URL], rejectedEntries: [RejectedSchemePath]) {
        FinderHandoffHandler.validateInputFileURLs(urls)
    }

    private func processService(_ pboard: NSPasteboard, action: String) {
        logger.info("Service invoked for action: \(action, privacy: .public)")
        let urls = FinderHandoffHandler.extractPasteboardURLs(pboard)
        guard !urls.isEmpty else {
            logger.warning("No URLs extracted from Service pasteboard")
            return
        }

        _ = handleQuickActionURLs(urls, action: action, activateApplication: true)
    }

    @discardableResult
    func handleQuickActionURLs(
        _ urls: [URL],
        action: String,
        activateApplication: Bool = true
    ) -> (accepted: [URL], rejected: [RejectedSchemePath]) {
        let validation = Self.validateQuickActionURLs(urls)
        guard !validation.validURLs.isEmpty else {
            logger.warning("All Quick Action inputs were rejected by safe file validation (\(validation.rejectedEntries.count, privacy: .public) rejected)")
            return ([], validation.rejectedEntries)
        }

        if activateApplication {
            NSApp.activate(ignoringOtherApps: true)
        }
        if let callbackWithAction = self.onFilesReceivedWithAction {
            callbackWithAction(validation.validURLs, action)
        } else if let callback = self.onFilesReceived {
            callback(validation.validURLs) // Fallback for old behavior
        } else {
            AppState.shared?.handleQuickAction(urls: validation.validURLs, action: action)
        }
        return (validation.validURLs, validation.rejectedEntries)
    }
}

// MARK: - URL Scheme Staging & Explicit Confirmation Coordinator

@MainActor
final class URLSchemeHandoffCoordinator: ObservableObject {

    static let shared = URLSchemeHandoffCoordinator()

    private let logger = Logger(subsystem: "com.localconvert.app", category: "URLSchemeHandoffCoordinator")

    @Published private(set) var pendingConversionRequest: PendingURLConversionRequest?
    @Published var isConfirmationPresented: Bool = false {
        didSet {
            if !isConfirmationPresented, pendingConversionRequest != nil {
                // Alert dismissed without explicit confirmation — discard staged files completely.
                pendingConversionRequest = nil
            }
        }
    }
    @Published private(set) var lastRejectedEntries: [RejectedSchemePath] = []

    init() {}

    func handleIncomingURL(_ url: URL, appState: AppState) {
        switch FinderHandoffHandler.parseAndValidateSchemeURL(url, allowPartialSuccess: true) {
        case .success(let batch):
            lastRejectedEntries = batch.rejectedEntries
            switch batch.action {
            case .open:
                var stagedQuickActionPrompt = false
                if let qaKind = batch.quickActionKind, let qaID = batch.quickActionID,
                   dispatchPinnedQuickAction(
                       kind: qaKind,
                       id: qaID,
                       validURLs: batch.validURLs,
                       rejectedEntries: batch.rejectedEntries,
                       sourceURL: url,
                       appState: appState
                   ) {
                    // Pinned Preset / Pipeline is staged for explicit LC-002 user confirmation.
                    stagedQuickActionPrompt = true
                } else {
                    appState.addFiles(urls: batch.validURLs)
                }
                if !stagedQuickActionPrompt && !batch.rejectedEntries.isEmpty {
                    let count = batch.rejectedEntries.count
                    let summary = batch.rejectedEntries.map { "\($0.displayName): \($0.error.localizedDescription)" }.joined(separator: "\n")
                    appState.showError(
                        title: "Some URL Paths Were Rejected",
                        message: "\(count) invalid or unsafe path\(count == 1 ? "" : "s") skipped.",
                        details: summary
                    )
                }
            case .convert:
                stageConversionRequest(sourceURL: url, validURLs: batch.validURLs, rejectedEntries: batch.rejectedEntries)
            }
        case .failure(let error):
            lastRejectedEntries = [RejectedSchemePath(rawInput: url.absoluteString, error: error)]
            logger.warning("Rejected URL scheme request: \(error.localizedDescription, privacy: .private)")
            appState.showError(
                title: "URL Request Rejected",
                message: error.localizedDescription
            )
        }
    }

    @discardableResult
    private func dispatchPinnedQuickAction(
        kind: String,
        id: UUID,
        validURLs: [URL],
        rejectedEntries: [RejectedSchemePath] = [],
        sourceURL: URL,
        appState: AppState
    ) -> Bool {
        guard !validURLs.isEmpty else { return false }

        let resolvedName: String?
        if kind == "preset",
           let preset = PresetManager.shared.presets.first(where: { $0.id == id && $0.isPinnedForQuickActions }) {
            resolvedName = preset.name
        } else if kind == "pipeline",
                  let pipeline = PipelineManager.shared.pipeline(id: id),
                  pipeline.isPinnedForQuickActions {
            resolvedName = pipeline.name
        } else {
            resolvedName = nil
        }

        guard let actionName = resolvedName else {
            logger.warning("Ignored unpinned or unknown Quick Action URL target (kind: \(kind, privacy: .public), id: \(id.uuidString, privacy: .public))")
            return false
        }

        stageConversionRequest(
            sourceURL: sourceURL,
            validURLs: validURLs,
            rejectedEntries: rejectedEntries,
            quickActionKind: kind,
            quickActionID: id,
            quickActionName: actionName
        )
        return true
    }

    @discardableResult
    private func executeConfirmedPinnedQuickAction(
        kind: String,
        id: UUID,
        validURLs: [URL],
        appState: AppState
    ) -> Bool {
        guard !validURLs.isEmpty else { return false }
        if kind == "preset",
           let preset = PresetManager.shared.presets.first(where: { $0.id == id && $0.isPinnedForQuickActions }) {
            let report = PresetManager.shared.executor.execute(
                preset: preset,
                inputURLs: validURLs,
                conversionManager: appState.conversionManager,
                conversionQueue: appState.conversionQueue,
                defaultOutputLocation: appState.outputLocation,
                customOutputDirectory: appState.customOutputDirectory
            )
            if !report.enqueuedJobs.isEmpty {
                appState.isConverting = true
                appState.selectedTab = .jobs
            } else {
                appState.addFiles(urls: validURLs)
            }
            return true
        }
        if kind == "pipeline",
           let pipeline = PipelineManager.shared.pipeline(id: id),
           pipeline.isPinnedForQuickActions {
            PipelineManager.shared.selectedPipelineID = pipeline.id
            PresetManager.shared.requestedSection = .pipelines
            appState.selectedTab = .presets
            Task { @MainActor in
                var outputs: [URL] = []
                for url in validURLs {
                    let outDir = OutputManager.resolveOutputDirectory(
                        for: url,
                        preference: appState.outputLocation,
                        customDirectory: appState.customOutputDirectory
                    )
                    if let res = try? await PipelineRunner.run(
                        pipeline: pipeline,
                        inputURL: url,
                        outputDirectory: outDir
                    ) {
                        outputs.append(res.outputURL)
                    }
                }
                if !outputs.isEmpty {
                    let isAutomatedTest = ProcessInfo.processInfo.environment["LOCALCONVERT_UITEST"] == "1"
                        || NSClassFromString("XCTestCase") != nil
                        || ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
                    if !isAutomatedTest {
                        NSWorkspace.shared.activateFileViewerSelecting(outputs)
                    }
                }
            }
            return true
        }
        appState.addFiles(urls: validURLs)
        return false
    }

    private func stageConversionRequest(
        sourceURL: URL,
        validURLs: [URL],
        rejectedEntries: [RejectedSchemePath],
        quickActionKind: String? = nil,
        quickActionID: UUID? = nil,
        quickActionName: String? = nil
    ) {
        guard !validURLs.isEmpty else { return }

        if let existing = pendingConversionRequest,
           existing.quickActionKind == quickActionKind,
           existing.quickActionID == quickActionID {
            var mergedURLs = existing.stagedURLs
            var seen = Set(mergedURLs.map { $0.standardizedFileURL.path })
            for candidate in validURLs {
                if seen.insert(candidate.standardizedFileURL.path).inserted {
                    mergedURLs.append(candidate)
                }
            }
            let mergedRejected = existing.rejectedEntries + rejectedEntries
            pendingConversionRequest = PendingURLConversionRequest(
                id: existing.id,
                sourceURL: sourceURL,
                stagedURLs: mergedURLs,
                rejectedEntries: mergedRejected,
                quickActionKind: quickActionKind,
                quickActionID: quickActionID,
                quickActionName: quickActionName
            )
        } else {
            pendingConversionRequest = PendingURLConversionRequest(
                sourceURL: sourceURL,
                stagedURLs: validURLs,
                rejectedEntries: rejectedEntries,
                quickActionKind: quickActionKind,
                quickActionID: quickActionID,
                quickActionName: quickActionName
            )
        }
        isConfirmationPresented = true
    }

    @discardableResult
    func confirmPendingConversion(appState: AppState) -> Bool {
        guard let request = pendingConversionRequest else {
            isConfirmationPresented = false
            return false
        }
        pendingConversionRequest = nil
        isConfirmationPresented = false
        if let qaKind = request.quickActionKind, let qaID = request.quickActionID {
            return executeConfirmedPinnedQuickAction(
                kind: qaKind,
                id: qaID,
                validURLs: request.stagedURLs,
                appState: appState
            )
        }
        appState.addFiles(urls: request.stagedURLs)
        appState.convertAll()
        return true
    }

    func cancelPendingConversion() {
        pendingConversionRequest = nil
        isConfirmationPresented = false
    }

    static func confirmationMessage(for request: PendingURLConversionRequest) -> String {
        let filenames = request.resolvedFilenames
        let maxListed = 10
        let listed = filenames.prefix(maxListed).map { "• \($0)" }.joined(separator: "\n")
        let overflow = filenames.count > maxListed ? "\n…and \(filenames.count - maxListed) more" : ""
        let fileWord = filenames.count == 1 ? "file" : "files"
        var body: String
        if let kind = request.quickActionKind, let actionName = request.quickActionName {
            let kindLabel = kind == "pipeline"
                ? String(localized: "Automation Pipeline")
                : String(localized: "Saved Preset")
            let header = filenames.count == 1
                ? String(localized: "Run pinned \(kindLabel) '\(actionName)' on 1 file requested via URL?")
                : String(localized: "Run pinned \(kindLabel) '\(actionName)' on \(filenames.count) files requested via URL?")
            body = "\(header)\n\n\(listed)\(overflow)"
        } else {
            body = "Start converting \(filenames.count) \(fileWord) requested via URL?\n\n\(listed)\(overflow)"
        }
        if !request.rejectedEntries.isEmpty {
            let skippedCount = request.rejectedEntries.count
            let skippedWord = skippedCount == 1 ? "path was" : "paths were"
            body += "\n\n\(skippedCount) invalid or unsafe \(skippedWord) skipped."
        }
        return body
    }
}
