import Foundation
import CryptoKit
import Darwin
import Security
import os.log

// MARK: - Quick Actions Pinned Favorites Shared Manifest

struct QuickActionPinnedEntry: Codable, Equatable, Hashable, Identifiable, Sendable {
    let id: UUID
    let name: String
    /// `"preset"` or `"pipeline"`
    let kind: String
    let icon: String
    let subtitle: String?
}

struct QuickActionHostDispatchToken: Codable, Equatable, Sendable {
    let tokenID: String
    let secretHex: String
    let issuedAt: Date
    let expiresAt: Date
}

struct QuickActionHostDispatchTicket: Codable, Equatable, Sendable {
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

@_silgen_name("flock")
private func lc_flock(_ fd: Int32, _ operation: Int32) -> Int32

enum QuickActionAuthFailureReason: String, Equatable, Sendable {
    case missing
    case malformed
    case expired
    case rotatedOrUnknown
    case mismatch
    case replayed
    case storeOrLockFailure
    case ticketSecurityViolation
}

enum QuickActionAuthVerificationResult: Equatable, Sendable {
    case authenticated(tokenID: String)
    case unauthenticated(QuickActionAuthFailureReason)

    var isAuthenticated: Bool {
        if case .authenticated = self { return true }
        return false
    }
}

enum QuickActionTicketConsumptionOutcome: Equatable, Sendable {
    case authenticated(ticket: QuickActionHostDispatchTicket, tokenID: String, unlinkSucceeded: Bool)
    case unauthenticated(ticket: QuickActionHostDispatchTicket, reason: QuickActionAuthFailureReason)
    case missingOrUnavailable(reason: QuickActionAuthFailureReason)
}

/// POSIX private-file writer ensuring `0o600` file creation before atomic rename (zero world-readable window)
/// and `0o700` permissions on app-owned directories (`LocalConvert/`, `dispatch/`).
enum PrivateAtomicFileWriter {
    static func ensurePrivateDirectory(at url: URL) throws {
        let fm = FileManager.default
        let std = url.standardizedFileURL
        try fm.createDirectory(at: std, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        var st = Darwin.stat()
        guard Darwin.lstat(std.path, &st) == 0 else {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
        }
        guard (st.st_mode & S_IFMT) == S_IFDIR, st.st_uid == Darwin.getuid() else {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(EACCES))
        }
        if (st.st_mode & 0o777) != 0o700 {
            if Darwin.chmod(std.path, 0o700) != 0 {
                throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
            }
        }
    }

    static func writeAtomicPrivateFile(
        _ data: Data,
        to destinationURL: URL,
        enforceParentDirectory0700: Bool = true
    ) throws {
        let stdDest = destinationURL.standardizedFileURL
        let parentDir = stdDest.deletingLastPathComponent()
        if enforceParentDirectory0700 {
            try ensurePrivateDirectory(at: parentDir)
        } else {
            try FileManager.default.createDirectory(at: parentDir, withIntermediateDirectories: true)
        }

        let tempName = ".\(stdDest.lastPathComponent).tmp-\(UUID().uuidString)"
        let tempURL = parentDir.appendingPathComponent(tempName, isDirectory: false)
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
            if Darwin.rename(tempURL.path, stdDest.path) != 0 {
                throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
            }
        } catch {
            _ = Darwin.unlink(tempURL.path)
            throw error
        }
    }

    static func readBoundedNoFollowRegularFile(
        at url: URL,
        maxBytes: Int,
        requireCurrentUID: Bool = true
    ) throws -> Data? {
        let fd = Darwin.open(url.standardizedFileURL.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        if fd < 0 {
            if errno == ENOENT { return nil }
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
        }
        defer { _ = Darwin.close(fd) }
        return try readBoundedFromVerifiedFD(fd, maxBytes: maxBytes, requireCurrentUID: requireCurrentUID)
    }

    static func readBoundedFromVerifiedFD(
        _ fd: Int32,
        maxBytes: Int,
        requireCurrentUID: Bool = true
    ) throws -> Data {
        var st = Darwin.stat()
        guard Darwin.fstat(fd, &st) == 0 else {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
        }
        guard (st.st_mode & S_IFMT) == S_IFREG else {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(EINVAL))
        }
        if requireCurrentUID, st.st_uid != Darwin.getuid() {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(EACCES))
        }
        guard st.st_size >= 0, Int64(st.st_size) <= Int64(maxBytes) else {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(EFBIG))
        }

        var collected = Data()
        collected.reserveCapacity(min(Int(st.st_size), maxBytes))
        var buf = [UInt8](repeating: 0, count: 16_384)
        while true {
            let n = Darwin.read(fd, &buf, buf.count)
            if n < 0 {
                if errno == EINTR { continue }
                throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
            }
            if n == 0 { break }
            if collected.count + n > maxBytes {
                throw NSError(domain: NSPOSIXErrorDomain, code: Int(EFBIG))
            }
            collected.append(buf, count: n)
        }
        return collected
    }
}

struct QuickActionsFavoritesManifest: Codable, Equatable, Sendable {
    var version: Int = 1
    var updatedAt: Date = Date()
    var items: [QuickActionPinnedEntry] = []
    var dispatchToken: QuickActionHostDispatchToken? = nil
}

/// Host-authoritative Quick Actions dispatch token & cross-process replay-nonce store.
/// Uses a dedicated advisory lock file (`flock`) independent of the atomically replaced
/// `quick-actions-host-auth.json` (`0o600`) so nonce checks, persistence, and `unlinkat`
/// ticket consumption serialize cleanly across processes and survive host restarts.
final class QuickActionDispatchTokenStore: @unchecked Sendable {
    static let shared = QuickActionDispatchTokenStore()
    static let defaultTokenTTL: TimeInterval = 24 * 60 * 60
    static let maxTicketBytes: Int64 = 256 * 1024
    static let maxTicketAgeSeconds: TimeInterval = 5 * 60
    static let maxAuthStateBytes: Int = 512 * 1024
    static let maxConsumedNonces: Int = 1024

    struct ConsumedNonceRecord: Codable, Equatable, Sendable {
        let requestID: String
        let expiresAt: Date
    }

    private struct AuthStateRecord: Codable, Equatable {
        var version: Int = 1
        var currentToken: QuickActionHostDispatchToken
        var retiredTokenIDs: [String] = []
        var consumedNonces: [ConsumedNonceRecord] = []

        init(
            version: Int = 1,
            currentToken: QuickActionHostDispatchToken,
            retiredTokenIDs: [String] = [],
            consumedNonces: [ConsumedNonceRecord] = []
        ) {
            self.version = version
            self.currentToken = currentToken
            self.retiredTokenIDs = retiredTokenIDs
            self.consumedNonces = consumedNonces
        }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            self.version = try c.decodeIfPresent(Int.self, forKey: .version) ?? 1
            self.currentToken = try c.decode(QuickActionHostDispatchToken.self, forKey: .currentToken)
            self.retiredTokenIDs = try c.decodeIfPresent([String].self, forKey: .retiredTokenIDs) ?? []
            self.consumedNonces = try c.decodeIfPresent([ConsumedNonceRecord].self, forKey: .consumedNonces) ?? []
        }
    }

    private enum LoadStateOutcome {
        case loaded(AuthStateRecord)
        case missing
        case corruptOrUnreadable
    }

    private let lock = NSLock()
    let storeURL: URL
    let lockFileURL: URL
    private let logger = Logger(subsystem: "com.localconvert.app", category: "QuickActionsAuth")

    init(storeURL: URL = AppStoragePaths.applicationSupportDirectory.appendingPathComponent("quick-actions-host-auth.json", isDirectory: false)) {
        let std = storeURL.standardizedFileURL
        self.storeURL = std
        self.lockFileURL = std
            .deletingLastPathComponent()
            .appendingPathComponent(".\(std.lastPathComponent).lock", isDirectory: false)
    }

    /// Returns a valid host-minted token, atomically minting or rotating one if missing or expired.
    func ensureActiveToken(
        ttl: TimeInterval = defaultTokenTTL,
        now: Date = Date()
    ) throws -> QuickActionHostDispatchToken {
        try withExclusiveFileLock {
            if case .loaded(let existing) = loadStateLocked(),
               existing.currentToken.expiresAt > now.addingTimeInterval(60),
               Self.decodeHex(existing.currentToken.secretHex)?.count == 32 {
                return existing.currentToken
            }
            return try rotateTokenLocked(ttl: ttl, now: now)
        }
    }

    /// Atomically rotates the host token, retiring the previous tokenID immediately.
    @discardableResult
    func rotateToken(
        ttl: TimeInterval = defaultTokenTTL,
        now: Date = Date()
    ) throws -> QuickActionHostDispatchToken {
        try withExclusiveFileLock {
            try rotateTokenLocked(ttl: ttl, now: now)
        }
    }

    func currentTokenSnapshot() -> QuickActionHostDispatchToken? {
        (try? withExclusiveFileLock {
            if case .loaded(let existing) = loadStateLocked() {
                return existing.currentToken
            }
            return nil
        }) ?? nil
    }

    func persistedConsumedNonceCount() -> Int {
        (try? withExclusiveFileLock {
            if case .loaded(let existing) = loadStateLocked() {
                return existing.consumedNonces.count
            }
            return 0
        }) ?? 0
    }

    /// Verifies a signed container ticket using host-authoritative token state and constant-time HMAC-SHA256 comparison.
    func verify(
        ticket: QuickActionHostDispatchTicket,
        now: Date = Date()
    ) -> QuickActionAuthVerificationResult {
        do {
            return try withExclusiveFileLock {
                switch loadStateLocked() {
                case .missing:
                    return .unauthenticated(.missing)
                case .corruptOrUnreadable:
                    return .unauthenticated(.storeOrLockFailure)
                case .loaded(let state):
                    return Self.verifyTicket(ticket, against: state, now: now)
                }
            }
        } catch {
            return .unauthenticated(.storeOrLockFailure)
        }
    }

    /// Cross-process serialized (`flock`) ticket consumption sequence:
    /// 1) Acquire exclusive lock on dedicated `.lock` inode
    /// 2) Read auth & nonce state (fail closed if corrupt/unreadable)
    /// 3) Open verified `dispatch/` parent FD via trusted-root `openat` (`O_DIRECTORY | O_NOFOLLOW`, `0o700`)
    /// 4) Open & read ticket via `openat(parentFD, fileName, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)` + `fstat`
    /// 5) Reject replayed `requestID` from durable `consumedNonces`
    /// 6) Verify HMAC-SHA256 & freshness
    /// 7) Atomically persist `consumedNonces` BEFORE `unlinkat(parentFD, fileName, 0)` so a failed `unlinkat` can never permit replay.
    func consumeAndVerifyDispatchTicket(
        requestID: UUID,
        dispatchDirectory: URL? = QuickActionsFavoritesManifestStore.extensionContainerDispatchDirectoryURL,
        now: Date = Date(),
        unlinkHandler: ((Int32, String) -> Bool)? = nil
    ) -> QuickActionTicketConsumptionOutcome {
        do {
            return try withExclusiveFileLock {
                let stateOutcome = loadStateLocked()
                let fileName = "\(requestID.uuidString).json"

                guard let dir = dispatchDirectory else {
                    return .missingOrUnavailable(reason: .missing)
                }

                let openDirOutcome = QuickActionsFavoritesManifestStore.openVerifiedDispatchDirectoryFD(at: dir)
                let parentFD: Int32
                switch openDirOutcome {
                case .opened(let fd):
                    parentFD = fd
                case .missing:
                    return .missingOrUnavailable(reason: .missing)
                case .securityViolation:
                    return .missingOrUnavailable(reason: .ticketSecurityViolation)
                }
                defer { _ = Darwin.close(parentFD) }

                let ticketReadOutcome = QuickActionsFavoritesManifestStore.readVerifiedTicket(
                    fileName: fileName,
                    expectedRequestID: requestID,
                    inVerifiedParentFD: parentFD
                )
                let ticket: QuickActionHostDispatchTicket
                switch ticketReadOutcome {
                case .loaded(let loaded):
                    ticket = loaded
                case .missing:
                    return .missingOrUnavailable(reason: .missing)
                case .securityViolation:
                    return .missingOrUnavailable(reason: .ticketSecurityViolation)
                case .malformed:
                    _ = Self.performUnlink(parentFD: parentFD, fileName: fileName, handler: unlinkHandler)
                    return .missingOrUnavailable(reason: .malformed)
                }

                switch stateOutcome {
                case .missing:
                    _ = Self.performUnlink(parentFD: parentFD, fileName: fileName, handler: unlinkHandler)
                    return .unauthenticated(ticket: ticket, reason: .missing)
                case .corruptOrUnreadable:
                    _ = Self.performUnlink(parentFD: parentFD, fileName: fileName, handler: unlinkHandler)
                    return .unauthenticated(ticket: ticket, reason: .storeOrLockFailure)
                case .loaded(var state):
                    // Prune expired nonces before replay check
                    state.consumedNonces.removeAll { $0.expiresAt <= now }

                    let normalizedReqID = requestID.uuidString.lowercased()
                    if state.consumedNonces.contains(where: { $0.requestID.lowercased() == normalizedReqID }) {
                        _ = Self.performUnlink(parentFD: parentFD, fileName: fileName, handler: unlinkHandler)
                        return .unauthenticated(ticket: ticket, reason: .replayed)
                    }

                    let verifyResult = Self.verifyTicket(ticket, against: state, now: now)
                    switch verifyResult {
                    case .unauthenticated(let reason):
                        _ = Self.performUnlink(parentFD: parentFD, fileName: fileName, handler: unlinkHandler)
                        return .unauthenticated(ticket: ticket, reason: reason)

                    case .authenticated(let tokenID):
                        // Durably record consumed nonce BEFORE unlinkat so a failed unlinkat can NEVER allow replay.
                        let expiry = now.addingTimeInterval(Self.maxTicketAgeSeconds)
                        state.consumedNonces.append(ConsumedNonceRecord(requestID: requestID.uuidString, expiresAt: expiry))
                        if state.consumedNonces.count > Self.maxConsumedNonces {
                            state.consumedNonces.sort { $0.expiresAt < $1.expiresAt }
                            state.consumedNonces = Array(state.consumedNonces.suffix(Self.maxConsumedNonces))
                        }

                        do {
                            try saveStateLocked(state)
                        } catch {
                            logger.error("Failed to persist Quick Actions replay nonce; failing closed: \(error.localizedDescription, privacy: .public)")
                            return .unauthenticated(ticket: ticket, reason: .storeOrLockFailure)
                        }

                        let unlinked = Self.performUnlink(parentFD: parentFD, fileName: fileName, handler: unlinkHandler)
                        if !unlinked {
                            logger.warning("unlinkat failed for consumed Quick Actions ticket (reqID: \(requestID.uuidString, privacy: .public)); durable nonce blocks any replay.")
                        }
                        return .authenticated(ticket: ticket, tokenID: tokenID, unlinkSucceeded: unlinked)
                    }
                }
            }
        } catch {
            logger.error("Failed to acquire Quick Actions exclusive lock; failing closed: \(error.localizedDescription, privacy: .public)")
            if let dir = dispatchDirectory,
               case .opened(let parentFD) = QuickActionsFavoritesManifestStore.openVerifiedDispatchDirectoryFD(at: dir) {
                defer { _ = Darwin.close(parentFD) }
                let fileName = "\(requestID.uuidString).json"
                if case .loaded(let ticket) = QuickActionsFavoritesManifestStore.readVerifiedTicket(
                    fileName: fileName,
                    expectedRequestID: requestID,
                    inVerifiedParentFD: parentFD
                ) {
                    _ = Self.performUnlink(parentFD: parentFD, fileName: fileName, handler: unlinkHandler)
                    return .unauthenticated(ticket: ticket, reason: .storeOrLockFailure)
                }
            }
            return .missingOrUnavailable(reason: .storeOrLockFailure)
        }
    }

    private static func performUnlink(parentFD: Int32, fileName: String, handler: ((Int32, String) -> Bool)?) -> Bool {
        if let handler {
            return handler(parentFD, fileName)
        }
        return Darwin.unlinkat(parentFD, fileName, 0) == 0
    }

    private static func verifyTicket(
        _ ticket: QuickActionHostDispatchTicket,
        against state: AuthStateRecord,
        now: Date
    ) -> QuickActionAuthVerificationResult {
        let trimmedID = ticket.tokenID.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedMAC = ticket.macHex.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedID.isEmpty, !trimmedMAC.isEmpty else {
            return .unauthenticated(.missing)
        }
        guard UUID(uuidString: trimmedID) != nil,
              let providedMACBytes = Self.decodeHex(trimmedMAC),
              providedMACBytes.count == 32 else {
            return .unauthenticated(.malformed)
        }

        if state.retiredTokenIDs.contains(trimmedID) || trimmedID != state.currentToken.tokenID {
            return .unauthenticated(.rotatedOrUnknown)
        }

        if now >= state.currentToken.expiresAt {
            return .unauthenticated(.expired)
        }

        if let createdDate = ISO8601DateFormatter().date(from: ticket.createdAtISO8601) {
            if abs(now.timeIntervalSince(createdDate)) > Self.maxTicketAgeSeconds {
                return .unauthenticated(.expired)
            }
        } else {
            return .unauthenticated(.malformed)
        }

        guard let secretBytes = Self.decodeHex(state.currentToken.secretHex),
              secretBytes.count == 32 else {
            return .unauthenticated(.malformed)
        }

        let canonical = Self.canonicalSigningString(for: ticket)
        let expectedCode = HMAC<SHA256>.authenticationCode(
            for: Data(canonical.utf8),
            using: SymmetricKey(data: secretBytes)
        )
        let expectedBytes = Data(expectedCode)

        guard Self.constantTimeEqual(expectedBytes, providedMACBytes) else {
            return .unauthenticated(.mismatch)
        }

        return .authenticated(tokenID: trimmedID)
    }

    /// Constant-time comparison over two byte buffers.
    static func constantTimeEqual(_ lhs: Data, _ rhs: Data) -> Bool {
        guard lhs.count == rhs.count, !lhs.isEmpty else { return false }
        var diff: UInt8 = 0
        for (a, b) in zip(lhs, rhs) {
            diff |= (a ^ b)
        }
        return diff == 0
    }

    static func canonicalSigningString(for ticket: QuickActionHostDispatchTicket) -> String {
        canonicalSigningString(
            requestID: ticket.requestID,
            tokenID: ticket.tokenID,
            createdAtISO8601: ticket.createdAtISO8601,
            action: ticket.action,
            quickActionKind: ticket.quickActionKind,
            quickActionID: ticket.quickActionID,
            filePaths: ticket.filePaths
        )
    }

    static func canonicalSigningString(
        requestID: UUID,
        tokenID: String,
        createdAtISO8601: String,
        action: String,
        quickActionKind: String?,
        quickActionID: UUID?,
        filePaths: [String]
    ) -> String {
        let parts: [String] = [
            "v1",
            requestID.uuidString,
            tokenID,
            createdAtISO8601,
            action,
            quickActionKind ?? "",
            quickActionID?.uuidString ?? ""
        ] + filePaths
        return parts.joined(separator: "\n")
    }

    static func computeMAC(
        forCanonicalPayload payload: String,
        secretHex: String
    ) -> String? {
        guard let secretBytes = decodeHex(secretHex), secretBytes.count == 32 else {
            return nil
        }
        let code = HMAC<SHA256>.authenticationCode(
            for: Data(payload.utf8),
            using: SymmetricKey(data: secretBytes)
        )
        return code.map { String(format: "%02x", $0) }.joined()
    }

    static func decodeHex(_ hex: String) -> Data? {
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

    private func withExclusiveFileLock<T>(_ body: () throws -> T) throws -> T {
        lock.lock()
        defer { lock.unlock() }

        let parentDir = lockFileURL.deletingLastPathComponent()
        if parentDir.lastPathComponent == "LocalConvert" {
            try PrivateAtomicFileWriter.ensurePrivateDirectory(at: parentDir)
        } else {
            try FileManager.default.createDirectory(at: parentDir, withIntermediateDirectories: true)
        }

        let lockFD = Darwin.open(lockFileURL.path, O_CREAT | O_RDWR | O_NOFOLLOW | O_CLOEXEC, mode_t(0o600))
        guard lockFD >= 0 else {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
        }
        defer { _ = Darwin.close(lockFD) }

        var st = Darwin.stat()
        guard Darwin.fstat(lockFD, &st) == 0 else {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
        }
        guard (st.st_mode & S_IFMT) == S_IFREG, st.st_uid == Darwin.getuid() else {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(EACCES))
        }
        if (st.st_mode & 0o777) != 0o600 {
            _ = Darwin.fchmod(lockFD, mode_t(0o600))
        }

        while lc_flock(lockFD, LOCK_EX) != 0 {
            if errno == EINTR { continue }
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
        }
        defer { _ = lc_flock(lockFD, LOCK_UN) }

        return try body()
    }

    private func rotateTokenLocked(ttl: TimeInterval, now: Date) throws -> QuickActionHostDispatchToken {
        var retired: [String] = []
        var preservedNonces: [ConsumedNonceRecord] = []
        if case .loaded(let existing) = loadStateLocked() {
            retired = existing.retiredTokenIDs
            retired.append(existing.currentToken.tokenID)
            if retired.count > 16 {
                retired = Array(retired.suffix(16))
            }
            preservedNonces = existing.consumedNonces.filter { $0.expiresAt > now }
        }

        var randomBytes = [UInt8](repeating: 0, count: 32)
        let status = SecRandomCopyBytes(kSecRandomDefault, randomBytes.count, &randomBytes)
        guard status == errSecSuccess else {
            throw NSError(domain: NSOSStatusErrorDomain, code: Int(status))
        }
        let secretHex = randomBytes.map { String(format: "%02x", $0) }.joined()
        let token = QuickActionHostDispatchToken(
            tokenID: UUID().uuidString,
            secretHex: secretHex,
            issuedAt: now,
            expiresAt: now.addingTimeInterval(max(60, ttl))
        )
        let record = AuthStateRecord(
            version: 1,
            currentToken: token,
            retiredTokenIDs: retired,
            consumedNonces: preservedNonces
        )
        try saveStateLocked(record)
        return token
    }

    private func loadStateLocked() -> LoadStateOutcome {
        do {
            guard let data = try PrivateAtomicFileWriter.readBoundedNoFollowRegularFile(
                at: storeURL,
                maxBytes: Self.maxAuthStateBytes,
                requireCurrentUID: true
            ) else {
                return .missing
            }
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            let decoded = try decoder.decode(AuthStateRecord.self, from: data)
            return .loaded(decoded)
        } catch {
            logger.error("Quick Actions auth/nonce store unreadable or corrupt: \(error.localizedDescription, privacy: .public)")
            return .corruptOrUnreadable
        }
    }

    private func saveStateLocked(_ record: AuthStateRecord) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(record)
        let enforce0700 = storeURL.deletingLastPathComponent().lastPathComponent == "LocalConvert"
        try PrivateAtomicFileWriter.writeAtomicPrivateFile(
            data,
            to: storeURL,
            enforceParentDirectory0700: enforce0700
        )
        logger.debug("Updated host Quick Actions auth state (tokenID: \(record.currentToken.tokenID, privacy: .public))")
    }
}

enum QuickActionsFavoritesManifestStore {
    private static let logger = Logger(subsystem: "com.localconvert.app", category: "QuickActionsManifest")
    static let quickActionsBundleIdentifier = "com.localconvert.app.quickactions"

    enum VerifiedDirectoryOpenOutcome {
        case opened(Int32)
        case missing
        case securityViolation
    }

    enum VerifiedTicketReadOutcome {
        case loaded(QuickActionHostDispatchTicket)
        case missing
        case securityViolation
        case malformed
    }

    static func extensionContainerDataAppSupportURL(libraryDirectory: URL) -> URL {
        libraryDirectory
            .appendingPathComponent("Containers", isDirectory: true)
            .appendingPathComponent(quickActionsBundleIdentifier, isDirectory: true)
            .appendingPathComponent("Data", isDirectory: true)
            .appendingPathComponent("Library", isDirectory: true)
            .appendingPathComponent("Application Support", isDirectory: true)
    }

    static func extensionContainerManifestURL(libraryDirectory: URL) -> URL {
        extensionContainerDataAppSupportURL(libraryDirectory: libraryDirectory)
            .appendingPathComponent("LocalConvert", isDirectory: true)
            .appendingPathComponent("quick-actions-manifest.json", isDirectory: false)
    }

    static func extensionContainerDispatchDirectoryURL(libraryDirectory: URL) -> URL {
        extensionContainerDataAppSupportURL(libraryDirectory: libraryDirectory)
            .appendingPathComponent("LocalConvert", isDirectory: true)
            .appendingPathComponent("dispatch", isDirectory: true)
    }

    static var extensionContainerDispatchDirectoryURL: URL? {
        FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask).first.map {
            extensionContainerDispatchDirectoryURL(libraryDirectory: $0)
        }
    }

    /// Walks from trusted filesystem root `/` via `openat(..., O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)`
    /// without path-based `lstat -> open` TOCTOU races.
    /// - Resolves ONLY genuine macOS root-owned `/var`, `/tmp`, `/etc` -> `private/<name>` symlinks.
    /// - Verifies system/user ancestor directories have trusted ownership (`uid == 0 || uid == getuid()`)
    ///   and safe permissions (not world-writable unless sticky bit `S_ISVTX` is set).
    /// - Verifies app-controlled directories (`LocalConvert/` and the final `dispatch/` directory)
    ///   strictly via `fstat`: `st_uid == getuid()`, `S_IFDIR`, and exact `0o700` permissions.
    static func openVerifiedDispatchDirectoryFD(at directoryURL: URL) -> VerifiedDirectoryOpenOutcome {
        let stdPath = directoryURL.standardizedFileURL.path
        guard stdPath.hasPrefix("/"), !stdPath.contains("\0") else {
            return .securityViolation
        }
        var components = stdPath.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
        guard !components.isEmpty, !components.contains(".."), !components.contains(".") else {
            return .securityViolation
        }

        let currentUID = Darwin.getuid()
        var currentFD = Darwin.open("/", O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        guard currentFD >= 0 else {
            return .securityViolation
        }

        var rootStat = Darwin.stat()
        guard Darwin.fstat(currentFD, &rootStat) == 0,
              (rootStat.st_mode & S_IFMT) == S_IFDIR,
              rootStat.st_uid == 0 else {
            _ = Darwin.close(currentFD)
            return .securityViolation
        }

        var atRoot = true
        var expandedRootSymlink = false
        var index = 0
        var steps = 0

        while index < components.count {
            steps += 1
            if steps > 64 {
                _ = Darwin.close(currentFD)
                return .securityViolation
            }

            let component = components[index]
            let isLastComponent = (index == components.count - 1)
            let isAppControlledDir = isLastComponent ||
                (component == "LocalConvert" && index == components.count - 2)

            let nextFD = Darwin.openat(currentFD, component, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            if nextFD < 0 {
                let err = errno
                if (err == ELOOP || err == ENOTDIR),
                   atRoot,
                   !expandedRootSymlink,
                   (component == "var" || component == "tmp" || component == "etc") {
                    var linkStat = Darwin.stat()
                    guard Darwin.fstatat(currentFD, component, &linkStat, AT_SYMLINK_NOFOLLOW) == 0,
                          (linkStat.st_mode & S_IFMT) == S_IFLNK,
                          linkStat.st_uid == 0 else {
                        _ = Darwin.close(currentFD)
                        return .securityViolation
                    }
                    var linkBuf = [UInt8](repeating: 0, count: Int(PATH_MAX))
                    let len = linkBuf.withUnsafeMutableBytes { raw -> Int in
                        guard let base = raw.baseAddress else { return -1 }
                        return Darwin.readlinkat(currentFD, component, base.assumingMemoryBound(to: CChar.self), raw.count - 1)
                    }
                    guard len > 0 else {
                        _ = Darwin.close(currentFD)
                        return .securityViolation
                    }
                    let target = String(decoding: linkBuf.prefix(len), as: UTF8.self)
                    guard target == "private/\(component)" else {
                        _ = Darwin.close(currentFD)
                        return .securityViolation
                    }
                    expandedRootSymlink = true
                    components.replaceSubrange(index...index, with: ["private", component])
                    continue
                }
                _ = Darwin.close(currentFD)
                return err == ENOENT ? .missing : .securityViolation
            }

            var st = Darwin.stat()
            guard Darwin.fstat(nextFD, &st) == 0,
                  (st.st_mode & S_IFMT) == S_IFDIR else {
                _ = Darwin.close(nextFD)
                _ = Darwin.close(currentFD)
                return .securityViolation
            }

            if isAppControlledDir {
                guard st.st_uid == currentUID,
                      (st.st_mode & 0o777) == 0o700 else {
                    _ = Darwin.close(nextFD)
                    _ = Darwin.close(currentFD)
                    return .securityViolation
                }
            } else {
                guard st.st_uid == 0 || st.st_uid == currentUID else {
                    _ = Darwin.close(nextFD)
                    _ = Darwin.close(currentFD)
                    return .securityViolation
                }
                let isWorldWritable = (st.st_mode & S_IWOTH) != 0
                let hasStickyBit = (st.st_mode & S_ISVTX) != 0
                if isWorldWritable && !hasStickyBit {
                    _ = Darwin.close(nextFD)
                    _ = Darwin.close(currentFD)
                    return .securityViolation
                }
            }

            _ = Darwin.close(currentFD)
            currentFD = nextFD
            atRoot = false
            index += 1
        }

        return .opened(currentFD)
    }

    /// Opens and validates a ticket relative to an already-verified parent directory descriptor via
    /// `openat(parentFD, fileName, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)` and `fstat`.
    static func readVerifiedTicket(
        fileName: String,
        expectedRequestID: UUID,
        inVerifiedParentFD parentFD: Int32
    ) -> VerifiedTicketReadOutcome {
        guard !fileName.isEmpty,
              !fileName.contains("/"),
              !fileName.contains("\0"),
              fileName != ".",
              fileName != ".." else {
            return .securityViolation
        }

        let ticketFD = Darwin.openat(parentFD, fileName, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        if ticketFD < 0 {
            let err = errno
            if err == ENOENT { return .missing }
            return .securityViolation
        }
        defer { _ = Darwin.close(ticketFD) }

        let data: Data
        do {
            data = try PrivateAtomicFileWriter.readBoundedFromVerifiedFD(
                ticketFD,
                maxBytes: Int(QuickActionDispatchTokenStore.maxTicketBytes),
                requireCurrentUID: true
            )
        } catch let err as NSError {
            if err.domain == NSPOSIXErrorDomain && err.code == Int(EFBIG) {
                return .malformed
            }
            return .securityViolation
        } catch {
            return .securityViolation
        }

        guard !data.isEmpty else {
            return .malformed
        }

        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let ticket = try? decoder.decode(QuickActionHostDispatchTicket.self, from: data),
              ticket.requestID == expectedRequestID else {
            return .malformed
        }
        return .loaded(ticket)
    }

    /// Safely reads and removes a container dispatch ticket using verified descriptor-relative
    /// `openat(..., O_NOFOLLOW)` and `unlinkat(parentFD, fileName, 0)`.
    static func consumeDispatchTicket(
        requestID: UUID,
        dispatchDirectory: URL? = extensionContainerDispatchDirectoryURL
    ) -> QuickActionHostDispatchTicket? {
        guard let dir = dispatchDirectory else { return nil }
        guard case .opened(let parentFD) = openVerifiedDispatchDirectoryFD(at: dir) else {
            return nil
        }
        defer { _ = Darwin.close(parentFD) }

        let fileName = "\(requestID.uuidString).json"
        let outcome = readVerifiedTicket(
            fileName: fileName,
            expectedRequestID: requestID,
            inVerifiedParentFD: parentFD
        )
        switch outcome {
        case .loaded(let ticket):
            _ = Darwin.unlinkat(parentFD, fileName, 0)
            return ticket
        case .malformed:
            _ = Darwin.unlinkat(parentFD, fileName, 0)
            return nil
        case .missing, .securityViolation:
            return nil
        }
    }

    /// Container Application Support manifest readable by the sandboxed `LocalConvertQuickActions` extension
    /// without requiring paid-profile-only App Group entitlements.
    static var extensionContainerManifestURL: URL? {
        FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask).first.map {
            extensionContainerManifestURL(libraryDirectory: $0)
        }
    }

    static func save(
        _ manifest: QuickActionsFavoritesManifest,
        to url: URL = AppStoragePaths.quickActionsManifestURL,
        mirrorToExtensionContainer: Bool = !AppStoragePaths.isRunningUnderTests
    ) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(manifest)

        let enforce0700 = url.deletingLastPathComponent().lastPathComponent == "LocalConvert"
        try PrivateAtomicFileWriter.writeAtomicPrivateFile(
            data,
            to: url,
            enforceParentDirectory0700: enforce0700
        )

        if mirrorToExtensionContainer, let extURL = extensionContainerManifestURL {
            mirrorManifestData(data, toExtensionManifestURL: extURL)
        }
    }

    static func mirrorManifestData(_ data: Data, toExtensionManifestURL extURL: URL) {
        let extLocalConvertDir = extURL.deletingLastPathComponent()
        let extAppSupportDir = extLocalConvertDir.deletingLastPathComponent()
        let extLibraryDir = extAppSupportDir.deletingLastPathComponent()
        let extDataDir = extLibraryDir.deletingLastPathComponent()
        let extContainerDir = extDataDir.deletingLastPathComponent()
        let containersDir = extContainerDir.deletingLastPathComponent()

        // Only mirror if containermanagerd has already initialized Data/Library/Application Support
        // as genuine non-symlink directories. Never pre-create the container directory tree.
        for ancestor in [containersDir, extContainerDir, extDataDir, extLibraryDir, extAppSupportDir] {
            var st = Darwin.stat()
            guard Darwin.lstat(ancestor.path, &st) == 0 else {
                return
            }
            let fileType = st.st_mode & S_IFMT
            guard fileType == S_IFDIR else {
                if fileType == S_IFLNK {
                    logger.warning("Refusing to mirror Quick Actions manifest: extension container path component is a symlink.")
                } else {
                    logger.warning("Refusing to mirror Quick Actions manifest: extension container path component is not a directory.")
                }
                return
            }
        }

        var localConvertStat = Darwin.stat()
        if Darwin.lstat(extLocalConvertDir.path, &localConvertStat) == 0 {
            let dirType = localConvertStat.st_mode & S_IFMT
            guard dirType == S_IFDIR, localConvertStat.st_uid == Darwin.getuid() else {
                logger.warning("Refusing to mirror Quick Actions manifest: extension LocalConvert directory is a symlink, wrong owner, or non-directory.")
                return
            }
            if (localConvertStat.st_mode & 0o777) != 0o700 {
                _ = Darwin.chmod(extLocalConvertDir.path, 0o700)
            }
        } else if errno == ENOENT {
            do {
                try FileManager.default.createDirectory(
                    at: extLocalConvertDir,
                    withIntermediateDirectories: false,
                    attributes: [.posixPermissions: 0o700]
                )
            } catch {
                logger.warning("Failed to create extension LocalConvert manifest directory: \(error.localizedDescription, privacy: .public)")
                return
            }
        } else {
            logger.warning("Failed to stat extension LocalConvert manifest directory (errno \(errno, privacy: .public)).")
            return
        }

        var fileStat = Darwin.stat()
        if Darwin.lstat(extURL.path, &fileStat) == 0 {
            let fileType = fileStat.st_mode & S_IFMT
            guard fileType == S_IFREG, fileStat.st_uid == Darwin.getuid() else {
                logger.warning("Refusing to mirror Quick Actions manifest: target file is a symlink, wrong owner, or non-regular file.")
                return
            }
        } else if errno != ENOENT {
            logger.warning("Failed to stat extension Quick Actions manifest file (errno \(errno, privacy: .public)).")
            return
        }

        do {
            try PrivateAtomicFileWriter.writeAtomicPrivateFile(
                data,
                to: extURL,
                enforceParentDirectory0700: true
            )
        } catch {
            logger.warning("Failed to mirror Quick Actions manifest to extension container: \(error.localizedDescription, privacy: .public)")
        }
    }

    static func load(from url: URL = AppStoragePaths.quickActionsManifestURL) -> QuickActionsFavoritesManifest {
        guard FileManager.default.fileExists(atPath: url.path),
              let data = try? Data(contentsOf: url) else {
            return QuickActionsFavoritesManifest()
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return (try? decoder.decode(QuickActionsFavoritesManifest.self, from: data)) ?? QuickActionsFavoritesManifest()
    }

    @MainActor
    static func syncPinnedItems(
        presets: [SavedPreset],
        pipelines: [AutomationPipeline],
        manifestURL: URL = AppStoragePaths.quickActionsManifestURL,
        tokenStore: QuickActionDispatchTokenStore = .shared,
        rotateToken: Bool = false
    ) {
        var entries: [QuickActionPinnedEntry] = []

        for pipeline in pipelines where pipeline.isPinnedForQuickActions {
            entries.append(
                QuickActionPinnedEntry(
                    id: pipeline.id,
                    name: pipeline.name,
                    kind: "pipeline",
                    icon: "point.3.connected.trianglepath.dotted",
                    subtitle: pipeline.stepSummaryText
                )
            )
        }

        for preset in presets where preset.isPinnedForQuickActions {
            entries.append(
                QuickActionPinnedEntry(
                    id: preset.id,
                    name: preset.name,
                    kind: "preset",
                    icon: "slider.horizontal.3",
                    subtitle: preset.targetFormat.displayName
                )
            )
        }

        let activeToken: QuickActionHostDispatchToken? = {
            if rotateToken {
                return try? tokenStore.rotateToken()
            }
            return try? tokenStore.ensureActiveToken()
        }()

        let manifest = QuickActionsFavoritesManifest(
            version: 1,
            updatedAt: Date(),
            items: Array(entries.prefix(10)),
            dispatchToken: activeToken
        )
        do {
            try save(manifest, to: manifestURL)
        } catch {
            logger.error("Failed to save Quick Actions favorites manifest: \(error.localizedDescription, privacy: .public)")
        }
    }
}
