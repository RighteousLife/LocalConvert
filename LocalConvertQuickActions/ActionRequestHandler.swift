import Foundation
import AppKit
import CryptoKit
import UniformTypeIdentifiers
import Darwin
import os

// MARK: - Validation & Safe Routing Models

enum QuickActionValidationError: Error, Equatable, Sendable {
    case nonFileURL
    case malformedURL
    case pathTraversalRejected
    case symlinkRejected
    case folderRejected
    case notRegularFile
    case fileNotReadable
    case fileNotFound
}

struct QuickActionValidationBatch: Equatable, Sendable {
    let validURLs: [URL]
    let rejectedInputs: [String]
}

struct QuickActionPinnedShortcut: Codable, Equatable, Hashable, Identifiable, Sendable {
    let id: UUID
    let name: String
    let kind: String
    let icon: String
    let subtitle: String?
}

enum QuickActionDispatchPayloadError: Error, Equatable, Sendable {
    case emptyInput
    case tooManyFiles(count: Int, limit: Int)
    case payloadTooLarge(bytes: Int, limit: Int)
    case ticketWriteFailed
}

struct QuickActionManifestDispatchToken: Codable, Equatable, Sendable {
    let tokenID: String
    let secretHex: String
    let issuedAt: Date
    let expiresAt: Date
}

struct QuickActionDispatchTicket: Codable, Equatable, Sendable {
    let version: Int
    let requestID: UUID
    let tokenID: String
    let createdAtISO8601: String
    let action: String
    let quickActionKind: String?
    let quickActionID: UUID?
    let filePaths: [String]
    let macHex: String
}

struct QuickActionPinnedManifest: Codable, Equatable, Sendable {
    var version: Int = 1
    var updatedAt: Date = Date()
    var items: [QuickActionPinnedShortcut] = []
    var dispatchToken: QuickActionManifestDispatchToken? = nil
}

// MARK: - Pure Testable Quick Action URL Router

enum QuickActionURLRouter: Sendable {

    static let hostBundleIdentifier = "com.localconvert.app"
    static let maxFilesPerDispatch: Int = 100
    static let maxURLPayloadUTF8Bytes: Int = 16_384
    static let maxTicketPayloadUTF8Bytes: Int = 256 * 1024

    static func makeBackgroundOpenConfiguration() -> NSWorkspace.OpenConfiguration {
        let config = NSWorkspace.OpenConfiguration()
        config.activates = false
        config.addsToRecentItems = false
        return config
    }

    static func coerceFileURL(from item: (any NSSecureCoding)?) -> URL? {
        if let url = item as? URL {
            return url
        }
        if let nsURL = item as? NSURL {
            return nsURL as URL
        }
        if let data = item as? Data {
            return URL(dataRepresentation: data, relativeTo: nil)
        }
        if let path = item as? String, path.hasPrefix("/") {
            return URL(fileURLWithPath: path)
        }
        return nil
    }

    /// Validates a single local file URL using the same strict `LC-002` security checks as `FinderHandoffHandler`:
    /// rejects non-file URLs, null bytes, control characters, path traversal (`..`), symlinks (target or non-system ancestors),
    /// directories, non-regular files (FIFOs/sockets/devices), missing files, and unreadable files.
    static func validateInputFileURL(_ url: URL) -> Result<URL, QuickActionValidationError> {
        guard url.isFileURL else {
            return .failure(.nonFileURL)
        }

        let abs = url.absoluteString
        if abs.lowercased().contains("%00") || abs.contains("\0") {
            return .failure(.malformedURL)
        }
        if abs.unicodeScalars.contains(where: { $0.value == 0 || $0.value == 0x0A || $0.value == 0x0D }) {
            return .failure(.malformedURL)
        }
        if let decoded = abs.removingPercentEncoding,
           decoded.split(separator: "/").contains("..") {
            return .failure(.pathTraversalRejected)
        }

        let nsURL = url as NSURL
        let pathURL = nsURL.isFileReferenceURL() ? (nsURL.filePathURL ?? url) : url
        let rawPath = pathURL.path

        if rawPath.isEmpty || !rawPath.hasPrefix("/") {
            return .failure(.malformedURL)
        }
        if rawPath.contains("\0") || rawPath.unicodeScalars.contains(where: { $0.value == 0 || $0.value == 0x0A || $0.value == 0x0D }) {
            return .failure(.malformedURL)
        }
        if rawPath.split(separator: "/", omittingEmptySubsequences: true).contains("..") {
            return .failure(.pathTraversalRejected)
        }

        let standardizedURL = URL(fileURLWithPath: rawPath).standardizedFileURL
        let standardizedPath = standardizedURL.path

        var targetStat = Darwin.stat()
        if Darwin.lstat(standardizedPath, &targetStat) != 0 {
            let err = errno
            if err == EACCES || err == EPERM {
                return .failure(.fileNotReadable)
            }
            return .failure(.fileNotFound)
        }

        let targetType = targetStat.st_mode & S_IFMT
        if targetType == S_IFLNK {
            return .failure(.symlinkRejected)
        }

        if let ancestorError = validateAncestorsHaveNoSymlinks(for: standardizedPath) {
            return .failure(ancestorError)
        }

        let values = try? standardizedURL.resourceValues(forKeys: [.isSymbolicLinkKey, .isRegularFileKey, .isDirectoryKey])
        if values?.isSymbolicLink == true {
            return .failure(.symlinkRejected)
        }
        if targetType == S_IFDIR || values?.isDirectory == true {
            return .failure(.folderRejected)
        }
        guard targetType == S_IFREG, values?.isRegularFile == true else {
            return .failure(.notRegularFile)
        }
        guard FileManager.default.isReadableFile(atPath: standardizedPath),
              Darwin.access(standardizedPath, R_OK) == 0 else {
            return .failure(.fileNotReadable)
        }

        return .success(standardizedURL)
    }

    static func validateInputFileURLs(_ urls: [URL]) -> QuickActionValidationBatch {
        var validURLs: [URL] = []
        var rejectedInputs: [String] = []
        var seenCanonicalPaths = Set<String>()

        for url in urls {
            switch validateInputFileURL(url) {
            case .success(let safeURL):
                // Canonicalize & resolve genuine macOS root symlinks (/var -> /private/var, /tmp -> /private/tmp)
                // after strict LC-002 non-symlink security validation so aliases deduplicate cleanly.
                let canonicalURL = safeURL.resolvingSymlinksInPath().standardizedFileURL
                if seenCanonicalPaths.insert(canonicalURL.path).inserted {
                    validURLs.append(canonicalURL)
                }
            case .failure:
                let label = url.path.isEmpty ? url.absoluteString : url.path
                rejectedInputs.append(label)
            }
        }

        return QuickActionValidationBatch(validURLs: validURLs, rejectedInputs: rejectedInputs)
    }

    /// Deterministically chunks validated files into `localconvert://open?...` URLs respecting both
    /// the `<= 100` file limit and serialized UTF-8 byte cap. Never silently truncates; returns explicit errors.
    static func makeChunkedSafeOpenSchemeURLs(
        for urls: [URL],
        maxFiles: Int = maxFilesPerDispatch,
        maxUTF8Bytes: Int = maxURLPayloadUTF8Bytes
    ) -> Result<[URL], QuickActionDispatchPayloadError> {
        let batch = validateInputFileURLs(urls)
        return chunkSchemeURLs(
            validURLs: batch.validURLs,
            shortcut: nil,
            maxFiles: maxFiles,
            maxUTF8Bytes: maxUTF8Bytes
        )
    }

    /// Deterministically chunks validated files into `localconvert://open?file=...&qaKind=...&qaId=...` URLs
    /// respecting both `<= 100` files and serialized UTF-8 byte cap.
    static func makeChunkedSafePinnedActionSchemeURLs(
        for urls: [URL],
        shortcut: QuickActionPinnedShortcut,
        maxFiles: Int = maxFilesPerDispatch,
        maxUTF8Bytes: Int = maxURLPayloadUTF8Bytes
    ) -> Result<[URL], QuickActionDispatchPayloadError> {
        let batch = validateInputFileURLs(urls)
        return chunkSchemeURLs(
            validURLs: batch.validURLs,
            shortcut: shortcut,
            maxFiles: maxFiles,
            maxUTF8Bytes: maxUTF8Bytes
        )
    }

    private static func chunkSchemeURLs(
        validURLs: [URL],
        shortcut: QuickActionPinnedShortcut?,
        maxFiles: Int,
        maxUTF8Bytes: Int
    ) -> Result<[URL], QuickActionDispatchPayloadError> {
        guard !validURLs.isEmpty else {
            return .failure(.emptyInput)
        }
        guard validURLs.count <= maxFiles else {
            return .failure(.tooManyFiles(count: validURLs.count, limit: maxFiles))
        }

        func buildURL(for slice: [URL]) -> URL? {
            var components = URLComponents()
            components.scheme = "localconvert"
            components.host = "open"
            var queryItems = slice.map { URLQueryItem(name: "file", value: $0.path) }
            if let shortcut {
                queryItems.append(URLQueryItem(name: "qaKind", value: shortcut.kind))
                queryItems.append(URLQueryItem(name: "qaId", value: shortcut.id.uuidString))
            }
            components.queryItems = queryItems
            return components.url
        }

        var resultURLs: [URL] = []
        var currentSlice: [URL] = []

        for fileURL in validURLs {
            let candidateSlice = currentSlice + [fileURL]
            guard let candidateURL = buildURL(for: candidateSlice) else {
                return .failure(.payloadTooLarge(bytes: maxUTF8Bytes + 1, limit: maxUTF8Bytes))
            }
            let byteCount = candidateURL.absoluteString.utf8.count
            if byteCount <= maxUTF8Bytes {
                currentSlice = candidateSlice
            } else if currentSlice.isEmpty {
                return .failure(.payloadTooLarge(bytes: byteCount, limit: maxUTF8Bytes))
            } else {
                if let flushed = buildURL(for: currentSlice) {
                    resultURLs.append(flushed)
                }
                guard let singleURL = buildURL(for: [fileURL]) else {
                    return .failure(.payloadTooLarge(bytes: maxUTF8Bytes + 1, limit: maxUTF8Bytes))
                }
                let singleBytes = singleURL.absoluteString.utf8.count
                guard singleBytes <= maxUTF8Bytes else {
                    return .failure(.payloadTooLarge(bytes: singleBytes, limit: maxUTF8Bytes))
                }
                currentSlice = [fileURL]
            }
        }

        if !currentSlice.isEmpty, let flushed = buildURL(for: currentSlice) {
            resultURLs.append(flushed)
        }
        return .success(resultURLs)
    }

    /// Builds a `localconvert://open?...` URL that preserves `LC-002` security (stages/opens without auto-converting).
    /// Returns `nil` if no valid local regular files remain after filtering or limits are exceeded.
    static func makeSafeOpenSchemeURL(for urls: [URL]) -> URL? {
        switch makeChunkedSafeOpenSchemeURLs(for: urls) {
        case .success(let chunked):
            return chunked.first
        case .failure:
            return nil
        }
    }

    /// Builds a `localconvert://open?file=...&qaKind=<preset|pipeline>&qaId=<UUID>` URL
    /// for running a pinned Favorite Preset or Automation Pipeline cleanly inside LocalConvert.
    static func makeSafePinnedActionSchemeURL(
        for urls: [URL],
        shortcut: QuickActionPinnedShortcut
    ) -> URL? {
        switch makeChunkedSafePinnedActionSchemeURLs(for: urls, shortcut: shortcut) {
        case .success(let chunked):
            return chunked.first
        case .failure:
            return nil
        }
    }

    static var defaultDispatchDirectoryURL: URL {
        defaultManifestURL
            .deletingLastPathComponent()
            .appendingPathComponent("dispatch", isDirectory: true)
    }

    static func loadManifest(from url: URL = defaultManifestURL) -> QuickActionPinnedManifest? {
        let standardizedURL = url.standardizedFileURL
        let parentDir = standardizedURL.deletingLastPathComponent()

        var parentStat = Darwin.stat()
        guard Darwin.lstat(parentDir.path, &parentStat) == 0,
              (parentStat.st_mode & S_IFMT) == S_IFDIR else {
            return nil
        }

        var fileStat = Darwin.stat()
        guard Darwin.lstat(standardizedURL.path, &fileStat) == 0,
              (fileStat.st_mode & S_IFMT) == S_IFREG,
              fileStat.st_size >= 0,
              Int64(fileStat.st_size) <= maxManifestBytes else {
            return nil
        }

        guard let data = try? Data(contentsOf: standardizedURL),
              Int64(data.count) <= maxManifestBytes else {
            return nil
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try? decoder.decode(QuickActionPinnedManifest.self, from: data)
    }

    static func computeTicketMAC(
        requestID: UUID,
        tokenID: String,
        createdAtISO8601: String,
        action: String,
        quickActionKind: String?,
        quickActionID: UUID?,
        filePaths: [String],
        secretHex: String
    ) -> String? {
        guard let secretBytes = decodeHex(secretHex), secretBytes.count == 32 else { return nil }
        let parts: [String] = [
            "v1",
            requestID.uuidString,
            tokenID,
            createdAtISO8601,
            action,
            quickActionKind ?? "",
            quickActionID?.uuidString ?? ""
        ] + filePaths
        let canonical = parts.joined(separator: "\n")
        let code = HMAC<SHA256>.authenticationCode(
            for: Data(canonical.utf8),
            using: SymmetricKey(data: secretBytes)
        )
        return code.map { String(format: "%02x", $0) }.joined()
    }

    /// Writes an HMAC-SHA256 signed dispatch ticket inside the extension's container `dispatch/` directory
    /// and returns a clean `localconvert://dispatch?req=<UUID>` URL containing ZERO raw tokens or secrets.
    static func writeSignedDispatchTicket(
        for urls: [URL],
        action: String,
        shortcut: QuickActionPinnedShortcut? = nil,
        token: QuickActionManifestDispatchToken,
        dispatchDirectory: URL = defaultDispatchDirectoryURL,
        requestID: UUID = UUID(),
        now: Date = Date(),
        maxFiles: Int = maxFilesPerDispatch,
        maxTicketBytes: Int = maxTicketPayloadUTF8Bytes
    ) -> Result<(ticket: QuickActionDispatchTicket, dispatchURL: URL), QuickActionDispatchPayloadError> {
        let batch = validateInputFileURLs(urls)
        guard !batch.validURLs.isEmpty else {
            return .failure(.emptyInput)
        }
        guard batch.validURLs.count <= maxFiles else {
            return .failure(.tooManyFiles(count: batch.validURLs.count, limit: maxFiles))
        }

        let filePaths = batch.validURLs.map(\.path)
        let createdAtISO8601 = ISO8601DateFormatter().string(from: now)
        guard let macHex = computeTicketMAC(
            requestID: requestID,
            tokenID: token.tokenID,
            createdAtISO8601: createdAtISO8601,
            action: action,
            quickActionKind: shortcut?.kind,
            quickActionID: shortcut?.id,
            filePaths: filePaths,
            secretHex: token.secretHex
        ) else {
            return .failure(.ticketWriteFailed)
        }

        let ticket = QuickActionDispatchTicket(
            version: 1,
            requestID: requestID,
            tokenID: token.tokenID,
            createdAtISO8601: createdAtISO8601,
            action: action,
            quickActionKind: shortcut?.kind,
            quickActionID: shortcut?.id,
            filePaths: filePaths,
            macHex: macHex
        )

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(ticket) else {
            return .failure(.ticketWriteFailed)
        }
        guard data.count <= maxTicketBytes else {
            return .failure(.payloadTooLarge(bytes: data.count, limit: maxTicketBytes))
        }

        do {
            try writeAtomicPrivateTicket(data, fileName: "\(requestID.uuidString).json", in: dispatchDirectory)
        } catch {
            return .failure(.ticketWriteFailed)
        }

        var components = URLComponents()
        components.scheme = "localconvert"
        components.host = "dispatch"
        components.queryItems = [URLQueryItem(name: "req", value: requestID.uuidString)]
        guard let dispatchURL = components.url else {
            return .failure(.ticketWriteFailed)
        }
        return .success((ticket, dispatchURL))
    }

    /// Dispatches URLs to the host app non-activating (`activates = false`, `addsToRecentItems = false`)
    /// using a signed container ticket when a valid mirrored token exists, or chunked `LC-002` fallback URLs otherwise.
    static func dispatchToHost(
        validURLs: [URL],
        shortcut: QuickActionPinnedShortcut? = nil,
        manifestURL: URL = defaultManifestURL,
        dispatchDirectory: URL = defaultDispatchDirectoryURL,
        openURL: (URL, NSWorkspace.OpenConfiguration) -> Void = { url, config in
            NSWorkspace.shared.open(url, configuration: config, completionHandler: nil)
        }
    ) -> Result<[URL], QuickActionDispatchPayloadError> {
        let config = makeBackgroundOpenConfiguration()
        if let token = loadManifest(from: manifestURL)?.dispatchToken {
            let action = shortcut == nil ? "open" : "pinned"
            switch writeSignedDispatchTicket(
                for: validURLs,
                action: action,
                shortcut: shortcut,
                token: token,
                dispatchDirectory: dispatchDirectory
            ) {
            case .success(let built):
                openURL(built.dispatchURL, config)
                return .success([built.dispatchURL])
            case .failure(let err):
                switch err {
                case .tooManyFiles, .payloadTooLarge, .emptyInput:
                    return .failure(err)
                case .ticketWriteFailed:
                    break
                }
            }
        }

        let fallbackResult: Result<[URL], QuickActionDispatchPayloadError> = {
            if let shortcut {
                return makeChunkedSafePinnedActionSchemeURLs(for: validURLs, shortcut: shortcut)
            }
            return makeChunkedSafeOpenSchemeURLs(for: validURLs)
        }()

        switch fallbackResult {
        case .success(let urls):
            for url in urls {
                openURL(url, config)
            }
            return .success(urls)
        case .failure(let err):
            return .failure(err)
        }
    }

    /// Atomically creates a `0o600` ticket file (`O_CREAT | O_EXCL | O_WRONLY | O_NOFOLLOW | O_CLOEXEC` ->
    /// `fchmod(0o600)` -> write -> `fsync` -> `rename`) while enforcing `0o700` on `dispatch/` (and parent `LocalConvert/`).
    private static func writeAtomicPrivateTicket(
        _ data: Data,
        fileName: String,
        in dispatchDirectory: URL
    ) throws {
        let stdDir = dispatchDirectory.standardizedFileURL
        let parentDir = stdDir.deletingLastPathComponent()
        if parentDir.lastPathComponent == "LocalConvert" {
            try ensureOwnedPrivateDirectory0700(at: parentDir)
        }
        try ensureOwnedPrivateDirectory0700(at: stdDir)

        let destinationURL = stdDir.appendingPathComponent(fileName, isDirectory: false)
        let tempURL = stdDir.appendingPathComponent(".\(fileName).tmp-\(UUID().uuidString)", isDirectory: false)
        let flags = O_CREAT | O_EXCL | O_WRONLY | O_NOFOLLOW | O_CLOEXEC
        let fd = Darwin.open(tempURL.path, flags, mode_t(0o600))
        guard fd >= 0 else {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
        }
        var closed = false
        defer {
            if !closed {
                _ = Darwin.close(fd)
            }
        }
        do {
            if Darwin.fchmod(fd, mode_t(0o600)) != 0 {
                throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
            }
            try data.withUnsafeBytes { rawBuf in
                guard let base = rawBuf.baseAddress else { return }
                var offset = 0
                let total = rawBuf.count
                while offset < total {
                    let written = Darwin.write(fd, base.advanced(by: offset), total - offset)
                    if written < 0 {
                        if errno == EINTR { continue }
                        throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
                    }
                    if written == 0 {
                        throw NSError(domain: NSPOSIXErrorDomain, code: Int(EIO))
                    }
                    offset += written
                }
            }
            if Darwin.fsync(fd) != 0 {
                throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
            }
            if Darwin.close(fd) != 0 {
                closed = true
                throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
            }
            closed = true
            if Darwin.rename(tempURL.path, destinationURL.path) != 0 {
                throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
            }
        } catch {
            _ = Darwin.unlink(tempURL.path)
            throw error
        }
    }

    private static func ensureOwnedPrivateDirectory0700(at dirURL: URL) throws {
        try FileManager.default.createDirectory(
            at: dirURL,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        var st = Darwin.stat()
        guard Darwin.lstat(dirURL.path, &st) == 0 else {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
        }
        guard (st.st_mode & S_IFMT) == S_IFDIR, st.st_uid == Darwin.getuid() else {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(EACCES))
        }
        if (st.st_mode & 0o777) != 0o700 {
            if Darwin.chmod(dirURL.path, 0o700) != 0 {
                throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
            }
        }
    }

    private static func decodeHex(_ hex: String) -> Data? {
        let chars = Array(hex.utf8)
        guard !chars.isEmpty, chars.count % 2 == 0 else { return nil }
        var bytes = Data(capacity: chars.count / 2)
        for idx in stride(from: 0, to: chars.count, by: 2) {
            guard let hi = hexNibble(chars[idx]), let lo = hexNibble(chars[idx + 1]) else {
                return nil
            }
            bytes.append((hi << 4) | lo)
        }
        return bytes
    }

    private static func hexNibble(_ ascii: UInt8) -> UInt8? {
        switch ascii {
        case 48...57: return ascii - 48
        case 65...70: return ascii - 55
        case 97...102: return ascii - 87
        default: return nil
        }
    }

    static var defaultManifestURL: URL {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return appSupport
            .appendingPathComponent("LocalConvert", isDirectory: true)
            .appendingPathComponent("quick-actions-manifest.json", isDirectory: false)
    }

    static let maxManifestBytes: Int64 = 256 * 1024

    static func loadPinnedShortcuts(from url: URL = defaultManifestURL) -> [QuickActionPinnedShortcut] {
        guard let manifest = loadManifest(from: url) else {
            return []
        }
        let filtered = manifest.items.compactMap { item -> QuickActionPinnedShortcut? in
            let kind = item.kind.trimmingCharacters(in: .whitespacesAndNewlines)
            let name = item.name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard (kind == "preset" || kind == "pipeline"), !name.isEmpty else {
                return nil
            }
            return QuickActionPinnedShortcut(
                id: item.id,
                name: name,
                kind: kind,
                icon: item.icon,
                subtitle: item.subtitle
            )
        }
        return Array(filtered.prefix(8))
    }

    static func hostApplicationURL(
        extensionBundleURL: URL = Bundle.main.bundleURL,
        fileManager: FileManager = .default
    ) -> URL? {
        if extensionBundleURL.pathExtension.lowercased() == "appex" {
            // <App>.app/Contents/PlugIns/<Extension>.appex -> <App>.app
            let candidate = extensionBundleURL
                .deletingLastPathComponent()
                .deletingLastPathComponent()
                .deletingLastPathComponent()
            if candidate.pathExtension.lowercased() == "app",
               fileManager.fileExists(atPath: candidate.path) {
                return candidate
            }
        }
        return NSWorkspace.shared.urlForApplication(withBundleIdentifier: hostBundleIdentifier)
    }

    private static func validateAncestorsHaveNoSymlinks(for standardizedPath: String) -> QuickActionValidationError? {
        let components = standardizedPath.split(separator: "/", omittingEmptySubsequences: true)
        guard components.count > 1 else { return nil }

        var prefix = ""
        for index in 0..<(components.count - 1) {
            prefix += "/" + components[index]
            var st = Darwin.stat()
            if Darwin.lstat(prefix, &st) != 0 {
                let err = errno
                if err == EACCES || err == EPERM {
                    return .fileNotReadable
                }
                return .fileNotFound
            }
            if (st.st_mode & S_IFMT) == S_IFLNK {
                if index == 0, isGenuineMacOSRootSymlink(path: prefix, statInfo: st) {
                    continue
                }
                return .symlinkRejected
            }
        }
        return nil
    }

    private static func isGenuineMacOSRootSymlink(path: String, statInfo: Darwin.stat) -> Bool {
        guard statInfo.st_uid == 0 else { return false }
        let expected: String
        switch path {
        case "/var": expected = "private/var"
        case "/tmp": expected = "private/tmp"
        case "/etc": expected = "private/etc"
        default: return false
        }
        var buffer = [CChar](repeating: 0, count: Int(PATH_MAX) + 1)
        let length = Darwin.readlink(path, &buffer, buffer.count - 1)
        guard length > 0 else { return false }
        buffer[length] = 0
        let target = buffer.withUnsafeBufferPointer { ptr in
            ptr.baseAddress.map { String(cString: $0) }
        }
        return target == expected
    }
}

// MARK: - Action Extension Entry Point

final class ActionRequestHandler: NSObject, NSExtensionRequestHandling {

    private let logger = Logger(subsystem: "com.localconvert.app.quickactions", category: "ActionRequestHandler")

    func beginRequest(with context: NSExtensionContext) {
        let items = (context.inputItems as? [NSExtensionItem]) ?? []
        let providers = items.flatMap { $0.attachments ?? [] }
        guard !providers.isEmpty else {
            context.completeRequest(returningItems: nil, completionHandler: nil)
            return
        }

        let collected = OSAllocatedUnfairLock<[URL]>(initialState: [])
        let group = DispatchGroup()

        for provider in providers {
            let typeIdentifier: String?
            if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
                typeIdentifier = UTType.fileURL.identifier
            } else if provider.hasItemConformingToTypeIdentifier(UTType.url.identifier) {
                typeIdentifier = UTType.url.identifier
            } else {
                typeIdentifier = nil
            }
            guard let typeIdentifier else { continue }

            group.enter()
            provider.loadItem(forTypeIdentifier: typeIdentifier, options: nil) { item, _ in
                if let url = QuickActionURLRouter.coerceFileURL(from: item) {
                    collected.withLock { $0.append(url) }
                }
                group.leave()
            }
        }

        let waitResult = group.wait(timeout: .now() + 5.0)
        if waitResult == .timedOut {
            logger.warning("Timed out waiting for Finder Quick Action attachment items")
        }

        let candidateURLs = collected.withLock { $0 }
        let batch = QuickActionURLRouter.validateInputFileURLs(candidateURLs)
        if !batch.rejectedInputs.isEmpty {
            logger.warning("Filtered \(batch.rejectedInputs.count, privacy: .public) unsafe or unsupported Quick Action URL(s)")
        }

        guard !batch.validURLs.isEmpty else {
            context.completeRequest(returningItems: nil, completionHandler: nil)
            return
        }

        let pinned = QuickActionURLRouter.loadPinnedShortcuts()
        if !pinned.isEmpty {
            nonisolated(unsafe) let extContext = context
            let hostAppURL = QuickActionURLRouter.hostApplicationURL()
            let extLogger = self.logger
            Task { @MainActor in
                Self.presentPinnedActionChooser(
                    validURLs: batch.validURLs,
                    pinned: pinned,
                    hostAppURL: hostAppURL,
                    logger: extLogger,
                    context: extContext
                )
            }
            return
        }

        routeToHostApplication(validURLs: batch.validURLs)
        context.completeRequest(returningItems: nil, completionHandler: nil)
    }

    @MainActor
    private static func presentPinnedActionChooser(
        validURLs: [URL],
        pinned: [QuickActionPinnedShortcut],
        hostAppURL: URL?,
        logger: Logger,
        context: NSExtensionContext
    ) {
        let alert = NSAlert()
        alert.alertStyle = .informational
        alert.messageText = String(localized: "LocalConvert Quick Actions")
        alert.informativeText = validURLs.count == 1
            ? validURLs[0].lastPathComponent
            : String(localized: "\(validURLs.count) selected files")

        alert.addButton(withTitle: String(localized: "Open in LocalConvert"))
        let shown = Array(pinned.prefix(8))
        for item in shown {
            alert.addButton(withTitle: item.name)
        }
        alert.addButton(withTitle: String(localized: "Cancel"))

        let response = alert.runModal()
        let firstIdx = NSApplication.ModalResponse.alertFirstButtonReturn.rawValue
        let clicked = response.rawValue - firstIdx

        if clicked == 0 {
            dispatchHostOpen(validURLs: validURLs, shortcut: nil, logger: logger)
        } else if clicked >= 1 && clicked <= shown.count {
            let chosen = shown[clicked - 1]
            dispatchHostOpen(validURLs: validURLs, shortcut: chosen, logger: logger)
        }
        context.completeRequest(returningItems: nil, completionHandler: nil)
    }

    private func routeToHostApplication(validURLs: [URL]) {
        Self.dispatchHostOpen(
            validURLs: validURLs,
            shortcut: nil,
            logger: logger
        )
    }

    private static func dispatchHostOpen(
        validURLs: [URL],
        shortcut: QuickActionPinnedShortcut?,
        logger: Logger
    ) {
        let result = QuickActionURLRouter.dispatchToHost(validURLs: validURLs, shortcut: shortcut)
        if case .failure(let error) = result {
            logger.error("Quick Actions dispatch rejected: \(String(describing: error), privacy: .public)")
        }
    }
}
