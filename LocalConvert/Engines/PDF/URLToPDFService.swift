import Foundation
import AppKit
import WebKit
import Darwin

// MARK: - URL-to-PDF Validation, Network Policy & WebKit Service (LC-002 / AUD-003 Hardened)

enum URLToPDFValidationError: LocalizedError, Equatable, Sendable {
    case emptyURL
    case invalidURL
    case unsupportedScheme(String)
    case missingHost
    case nonPublicHostNotAllowed(String)
    case blockedNavigationTarget(String)
    case contentRuleListFailed(String)
    case localFileNotFound(URL)
    case symlinkNotAllowed(URL)
    case userConfirmationRequired
    case loadTimedOut(TimeInterval)
    case webContentProcessTerminated

    var errorDescription: String? {
        switch self {
        case .emptyURL:
            return String(localized: "Enter a local file:// or web http(s):// URL.")
        case .invalidURL:
            return String(localized: "The provided URL is malformed.")
        case .unsupportedScheme(let scheme):
            return String(localized: "Unsupported URL scheme \"\(scheme)\". Only file://, https://, and http:// are allowed.")
        case .missingHost:
            return String(localized: "Web URLs must include a valid host name.")
        case .nonPublicHostNotAllowed(let host):
            return String(localized: "Access to local or non-public network host \"\(host)\" is blocked.")
        case .blockedNavigationTarget(let target):
            return String(localized: "Blocked unsafe redirect or navigation target: \(target)")
        case .contentRuleListFailed(let detail):
            return String(localized: "Failed to compile WebKit isolation rules: \(detail)")
        case .localFileNotFound(let url):
            return String(localized: "Local file could not be found: \(url.lastPathComponent)")
        case .symlinkNotAllowed(let url):
            return String(localized: "Symbolic links are not allowed for local URL-to-PDF rendering: \(url.lastPathComponent)")
        case .userConfirmationRequired:
            return String(localized: "Network URLs require explicit user confirmation before loading.")
        case .loadTimedOut(let seconds):
            return String(localized: "Page loading timed out after \(Int(seconds.rounded())) seconds.")
        case .webContentProcessTerminated:
            return String(localized: "Web content process terminated unexpectedly while loading the page.")
        }
    }
}

struct URLToPDFRenderRequest: Sendable, Equatable {
    let url: URL
    let userInitiated: Bool
}

protocol URLToPDFRendering: Sendable {
    func renderPDFData(for request: URLToPDFRenderRequest) async throws -> Data
}

/// Injectable DNS host resolver so DNS-to-private-IP rejection is deterministic in tests
/// while `LiveWebKitURLToPDFRenderer` uses live POSIX `getaddrinfo` before network navigation.
struct URLToPDFHostResolver: Sendable {
    let resolveIPs: @Sendable (String) -> [String]

    static let system = URLToPDFHostResolver { host in
        var hints = addrinfo()
        hints.ai_family = AF_UNSPEC
        hints.ai_socktype = SOCK_STREAM

        var resultPtr: UnsafeMutablePointer<addrinfo>?
        let status = getaddrinfo(host, nil, &hints, &resultPtr)
        guard status == 0, let first = resultPtr else {
            return []
        }
        defer { freeaddrinfo(first) }

        var ips: [String] = []
        var cursor: UnsafeMutablePointer<addrinfo>? = first
        while let entry = cursor {
            if let sa = entry.pointee.ai_addr {
                var buffer = [UInt8](repeating: 0, count: Int(INET6_ADDRSTRLEN))
                if entry.pointee.ai_family == AF_INET {
                    var addr = sa.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0.pointee.sin_addr }
                    let ok = buffer.withUnsafeMutableBytes { raw -> Bool in
                        guard let base = raw.baseAddress else { return false }
                        return inet_ntop(AF_INET, &addr, base.assumingMemoryBound(to: CChar.self), socklen_t(raw.count)) != nil
                    }
                    if ok {
                        let end = buffer.firstIndex(of: 0) ?? buffer.count
                        ips.append(String(decoding: buffer.prefix(end), as: UTF8.self))
                    }
                } else if entry.pointee.ai_family == AF_INET6 {
                    var addr6 = sa.withMemoryRebound(to: sockaddr_in6.self, capacity: 1) { $0.pointee.sin6_addr }
                    let ok = buffer.withUnsafeMutableBytes { raw -> Bool in
                        guard let base = raw.baseAddress else { return false }
                        return inet_ntop(AF_INET6, &addr6, base.assumingMemoryBound(to: CChar.self), socklen_t(raw.count)) != nil
                    }
                    if ok {
                        let end = buffer.firstIndex(of: 0) ?? buffer.count
                        ips.append(String(decoding: buffer.prefix(end), as: UTF8.self))
                    }
                }
            }
            cursor = entry.pointee.ai_next
        }
        return ips
    }
}

/// Security policy for `LiveWebKitURLToPDFRenderer` / `WebKitPDFRenderSession`.
///
/// Known WebKit platform boundaries (explicitly documented — not overclaimed):
/// 1. `WKNavigationDelegate` (`decidePolicyFor navigationAction` / `navigationResponse`) validates
///    main-frame/subframe navigations and HTTP redirects, and `WKContentRuleList` blocks external
///    schemes and literal non-public IP/localhost subresources, but `WKContentRuleList` cannot
///    resolve DNS for arbitrary public hostnames that serve private-IP subresources.
/// 2. Pre-navigation `getaddrinfo` cannot provide definitive DNS-rebinding immunity if an external
///    DNS server changes its answer between `getaddrinfo` and WebKit's own socket connection.
struct URLToPDFNetworkPolicy: Sendable {
    let hostResolver: URLToPDFHostResolver
    let allowsJavaScriptForLocalFile: Bool
    let allowsJavaScriptForRemoteWeb: Bool
    /// Optional exact initial URL exemption used ONLY in controlled local loopback integration tests
    /// to trigger real HTTP 302 redirects into disallowed targets while keeping all redirect/target
    /// checks at full production strictness. Always `nil` in `.production`.
    let allowedExactInitialURLForTesting: URL?

    static let production = URLToPDFNetworkPolicy(
        hostResolver: .system,
        allowsJavaScriptForLocalFile: false,
        allowsJavaScriptForRemoteWeb: true,
        allowedExactInitialURLForTesting: nil
    )

    static func testing(
        hostResolver: URLToPDFHostResolver = .system,
        allowsJavaScriptForLocalFile: Bool = false,
        allowsJavaScriptForRemoteWeb: Bool = true,
        allowedExactInitialURL: URL? = nil
    ) -> URLToPDFNetworkPolicy {
        URLToPDFNetworkPolicy(
            hostResolver: hostResolver,
            allowsJavaScriptForLocalFile: allowsJavaScriptForLocalFile,
            allowsJavaScriptForRemoteWeb: allowsJavaScriptForRemoteWeb,
            allowedExactInitialURLForTesting: allowedExactInitialURL
        )
    }

    func matchesExactTestingInitialURL(_ url: URL) -> Bool {
        guard let allowed = allowedExactInitialURLForTesting else { return false }
        return url.scheme?.lowercased() == allowed.scheme?.lowercased()
            && url.host?.lowercased() == allowed.host?.lowercased()
            && url.port == allowed.port
            && url.path == allowed.path
    }
}

enum URLToPDFValidator: Sendable {

    /// Synchronous lexical + IP-literal validation (performs ZERO network/DNS calls so offline
    /// validation and injected mock renderers never touch the network).
    static func validateAndNormalize(_ rawInput: String, userInitiated: Bool) throws -> URLToPDFRenderRequest {
        let trimmed = rawInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw URLToPDFValidationError.emptyURL
        }
        guard !trimmed.contains("\0") else {
            throw URLToPDFValidationError.invalidURL
        }
        guard let url = URL(string: trimmed), let rawScheme = url.scheme else {
            throw URLToPDFValidationError.invalidURL
        }

        let scheme = rawScheme.lowercased()
        switch scheme {
        case "file":
            if let host = url.host, !host.isEmpty, host.lowercased() != "localhost" {
                throw URLToPDFValidationError.invalidURL
            }
            if url.path.components(separatedBy: "/").contains("..") {
                throw URLToPDFValidationError.invalidURL
            }
            let standardizedURL = url.standardizedFileURL
            let stdPath = standardizedURL.path
            try validateNoUserSymlinks(at: stdPath, originalURL: url)

            var isDir: ObjCBool = false
            guard FileManager.default.fileExists(atPath: stdPath, isDirectory: &isDir), !isDir.boolValue else {
                throw URLToPDFValidationError.localFileNotFound(url)
            }
            return URLToPDFRenderRequest(url: standardizedURL, userInitiated: userInitiated)

        case "https", "http":
            guard let host = url.host, !host.isEmpty else {
                throw URLToPDFValidationError.missingHost
            }
            if isNonPublicHostLiteral(host) {
                throw URLToPDFValidationError.nonPublicHostNotAllowed(host)
            }
            guard userInitiated else {
                throw URLToPDFValidationError.userConfirmationRequired
            }
            return URLToPDFRenderRequest(url: url, userInitiated: true)

        default:
            throw URLToPDFValidationError.unsupportedScheme(scheme)
        }
    }

    /// Validates both lexical literal classification AND DNS resolution against non-public IPs.
    static func resolveAndValidatePublicHost(
        _ rawHost: String,
        resolver: URLToPDFHostResolver = .system
    ) throws {
        let host = normalizeHost(rawHost)
        guard !host.isEmpty else {
            throw URLToPDFValidationError.missingHost
        }
        if isNonPublicHostLiteral(host) {
            throw URLToPDFValidationError.nonPublicHostNotAllowed(rawHost)
        }
        // If host is already an explicit public IPv4 or IPv6 literal, no DNS lookup is required.
        if parseIPv4Address(host) != nil || parseIPv6Bytes(host) != nil {
            return
        }
        let resolvedIPs = resolver.resolveIPs(host)
        for ip in resolvedIPs {
            if isNonPublicHostLiteral(ip) {
                throw URLToPDFValidationError.nonPublicHostNotAllowed("\(rawHost) -> \(ip)")
            }
        }
    }

    /// Validates a navigation action or post-redirect response URL for an active WebKit session.
    static func validateNavigationURL(
        _ targetURL: URL,
        initialRequest: URLToPDFRenderRequest,
        policy: URLToPDFNetworkPolicy = .production,
        isResponseOrRedirect: Bool = false
    ) throws {
        guard let rawScheme = targetURL.scheme?.lowercased(), !rawScheme.isEmpty else {
            throw URLToPDFValidationError.blockedNavigationTarget(targetURL.absoluteString)
        }

        if !isResponseOrRedirect && policy.matchesExactTestingInitialURL(targetURL) {
            return
        }

        if initialRequest.url.isFileURL {
            guard rawScheme == "file" else {
                throw URLToPDFValidationError.blockedNavigationTarget(targetURL.absoluteString)
            }
            let allowedCanonical = initialRequest.url.resolvingSymlinksInPath().standardizedFileURL.path
            let targetCanonical = targetURL.resolvingSymlinksInPath().standardizedFileURL.path
            guard targetCanonical == allowedCanonical else {
                throw URLToPDFValidationError.blockedNavigationTarget(targetURL.absoluteString)
            }
            return
        }

        // Remote web session: strictly http/https only — blocks file://, localconvert://, javascript:, data:, etc.
        guard rawScheme == "http" || rawScheme == "https" else {
            throw URLToPDFValidationError.blockedNavigationTarget(targetURL.absoluteString)
        }
        guard let host = targetURL.host, !host.isEmpty else {
            throw URLToPDFValidationError.blockedNavigationTarget(targetURL.absoluteString)
        }
        if policy.matchesExactTestingInitialURL(targetURL) {
            return
        }
        do {
            try resolveAndValidatePublicHost(host, resolver: policy.hostResolver)
        } catch {
            throw URLToPDFValidationError.blockedNavigationTarget(targetURL.absoluteString)
        }
    }

    // MARK: - Non-Public Host & IP Classification (IPv4, Alternative Notations, IPv6, IPv4-Mapped)

    static func isNonPublicHostLiteral(_ rawHost: String) -> Bool {
        let host = normalizeHost(rawHost)
        guard !host.isEmpty else { return true }

        if host == "localhost"
            || host.hasSuffix(".localhost")
            || host == "ip6-localhost"
            || host == "ip6-loopback"
            || host.hasSuffix(".local") {
            return true
        }

        if let ipv4 = parseIPv4Address(host) {
            return isNonPublicIPv4(ipv4)
        }

        if let ipv6Bytes = parseIPv6Bytes(host) {
            return isNonPublicIPv6(ipv6Bytes)
        }

        return false
    }

    /// Parses standard dotted-quad AND alternative BSD/WHATWG IPv4 notations:
    /// - 1-part decimal/octal/hex integer (`2130706433`, `0x7f000001`, `017700000001`)
    /// - 2-part (`127.1`, `10.1`), 3-part (`127.0.1`), 4-part (`127.0.0.1`, `0177.0.0.1`, `0x7f.0.0.1`)
    static func parseIPv4Address(_ rawHost: String) -> UInt32? {
        let host = normalizeHost(rawHost)
        guard !host.isEmpty else { return nil }

        let parts = host.split(separator: ".", omittingEmptySubsequences: false)
        guard (1...4).contains(parts.count) else { return nil }

        var values: [UInt64] = []
        values.reserveCapacity(parts.count)
        for part in parts {
            guard !part.isEmpty, let parsed = parseIPv4Part(String(part)) else {
                return nil
            }
            values.append(parsed)
        }

        switch values.count {
        case 1:
            guard values[0] <= UInt64(UInt32.max) else { return nil }
            return UInt32(values[0])
        case 2:
            guard values[0] <= 0xFF, values[1] <= 0x00FF_FFFF else { return nil }
            return UInt32((values[0] << 24) | values[1])
        case 3:
            guard values[0] <= 0xFF, values[1] <= 0xFF, values[2] <= 0xFFFF else { return nil }
            return UInt32((values[0] << 24) | (values[1] << 16) | values[2])
        case 4:
            guard values[0] <= 0xFF, values[1] <= 0xFF, values[2] <= 0xFF, values[3] <= 0xFF else { return nil }
            return UInt32((values[0] << 24) | (values[1] << 16) | (values[2] << 8) | values[3])
        default:
            return nil
        }
    }

    private static func parseIPv4Part(_ part: String) -> UInt64? {
        if part.hasPrefix("0x") || part.hasPrefix("0X") {
            let hex = String(part.dropFirst(2))
            guard !hex.isEmpty, hex.allSatisfy(\.isHexDigit) else { return nil }
            return UInt64(hex, radix: 16)
        }
        if part.count > 1 && part.hasPrefix("0") {
            guard part.allSatisfy({ $0 >= "0" && $0 <= "7" }) else { return nil }
            return UInt64(part, radix: 8)
        }
        guard part.allSatisfy(\.isNumber) else { return nil }
        return UInt64(part, radix: 10)
    }

    static func isNonPublicIPv4(_ ip: UInt32) -> Bool {
        let b0 = (ip >> 24) & 0xFF
        let b1 = (ip >> 16) & 0xFF
        let b2 = (ip >> 8) & 0xFF

        if b0 == 0 { return true }                          // 0.0.0.0/8 (this network / 0.0.0.0)
        if b0 == 10 { return true }                         // 10.0.0.0/8 (RFC1918)
        if b0 == 100 && (b1 & 0xC0) == 64 { return true }   // 100.64.0.0/10 (CGNAT)
        if b0 == 127 { return true }                        // 127.0.0.0/8 (loopback)
        if b0 == 169 && b1 == 254 { return true }           // 169.254.0.0/16 (link-local / metadata)
        if b0 == 172 && (b1 & 0xF0) == 16 { return true }   // 172.16.0.0/12 (RFC1918)
        if b0 == 192 && b1 == 0 && b2 == 0 { return true }  // 192.0.0.0/24 (IETF protocol)
        if b0 == 192 && b1 == 0 && b2 == 2 { return true }  // 192.0.2.0/24 (TEST-NET-1)
        if b0 == 192 && b1 == 168 { return true }           // 192.168.0.0/16 (RFC1918)
        if b0 == 198 && (b1 & 0xFE) == 18 { return true }   // 198.18.0.0/15 (benchmark)
        if b0 == 198 && b1 == 51 && b2 == 100 { return true } // 198.51.100.0/24 (TEST-NET-2)
        if b0 == 203 && b1 == 0 && b2 == 113 { return true }  // 203.0.113.0/24 (TEST-NET-3)
        if b0 >= 224 { return true }                        // 224.0.0.0/4 multicast + 240.0.0.0/4 reserved
        return false
    }

    static func parseIPv6Bytes(_ rawHost: String) -> [UInt8]? {
        var host = normalizeHost(rawHost)
        if host.hasPrefix("[") && host.hasSuffix("]") {
            host = String(host.dropFirst().dropLast())
        }
        if let zoneIndex = host.firstIndex(of: "%") {
            host = String(host[..<zoneIndex])
        }
        guard host.contains(":") else { return nil }

        var addr = in6_addr()
        let result = host.withCString { cStr in
            inet_pton(AF_INET6, cStr, &addr)
        }
        guard result == 1 else { return nil }

        return withUnsafeBytes(of: &addr) { Array($0) }
    }

    static func isNonPublicIPv6(_ bytes: [UInt8]) -> Bool {
        guard bytes.count == 16 else { return true }

        // :: (unspecified) and ::1 (loopback)
        let prefix15Zero = bytes[0..<15].allSatisfy { $0 == 0 }
        if prefix15Zero && (bytes[15] == 0 || bytes[15] == 1) {
            return true
        }

        // ::ffff:0:0/96 (IPv4-mapped IPv6)
        if bytes[0..<10].allSatisfy({ $0 == 0 }) && bytes[10] == 0xFF && bytes[11] == 0xFF {
            let embedded = (UInt32(bytes[12]) << 24)
                | (UInt32(bytes[13]) << 16)
                | (UInt32(bytes[14]) << 8)
                | UInt32(bytes[15])
            return isNonPublicIPv4(embedded)
        }

        // ::/96 (deprecated IPv4-compatible IPv6)
        if bytes[0..<12].allSatisfy({ $0 == 0 }) {
            return true
        }

        // 64:ff9b::/96 (NAT64 well-known prefix)
        if bytes[0] == 0x00 && bytes[1] == 0x64 && bytes[2] == 0xFF && bytes[3] == 0x9B
            && bytes[4..<12].allSatisfy({ $0 == 0 }) {
            let embedded = (UInt32(bytes[12]) << 24)
                | (UInt32(bytes[13]) << 16)
                | (UInt32(bytes[14]) << 8)
                | UInt32(bytes[15])
            return isNonPublicIPv4(embedded)
        }

        // fc00::/7 (Unique Local Address / ULA)
        if (bytes[0] & 0xFE) == 0xFC {
            return true
        }

        // fe80::/10 (Link-local) and fec0::/10 (deprecated site-local)
        if bytes[0] == 0xFE && ((bytes[1] & 0xC0) == 0x80 || (bytes[1] & 0xC0) == 0xC0) {
            return true
        }

        // ff00::/8 (Multicast)
        if bytes[0] == 0xFF {
            return true
        }

        // 2001:db8::/32 (Documentation)
        if bytes[0] == 0x20 && bytes[1] == 0x01 && bytes[2] == 0x0D && bytes[3] == 0xB8 {
            return true
        }

        return false
    }

    private static func normalizeHost(_ rawHost: String) -> String {
        var host = rawHost.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        while host.hasSuffix(".") {
            host.removeLast()
        }
        return host
    }

    // MARK: - Local File Symlink Validation

    private static func validateNoUserSymlinks(at standardizedPath: String, originalURL: URL) throws {
        var targetStat = Darwin.stat()
        guard Darwin.lstat(standardizedPath, &targetStat) == 0 else {
            throw URLToPDFValidationError.localFileNotFound(originalURL)
        }
        let targetType = targetStat.st_mode & S_IFMT
        if targetType == S_IFLNK {
            throw URLToPDFValidationError.symlinkNotAllowed(originalURL)
        }
        guard targetType == S_IFREG else {
            throw URLToPDFValidationError.localFileNotFound(originalURL)
        }

        // Validate every ancestor component for symlinks (allowing only genuine macOS root symlinks /var, /tmp, /etc).
        let components = standardizedPath.split(separator: "/", omittingEmptySubsequences: true)
        guard components.count > 1 else { return }

        var currentPrefix = ""
        for index in 0..<(components.count - 1) {
            currentPrefix += "/" + components[index]
            var compStat = Darwin.stat()
            guard Darwin.lstat(currentPrefix, &compStat) == 0 else {
                throw URLToPDFValidationError.localFileNotFound(originalURL)
            }
            if (compStat.st_mode & S_IFMT) == S_IFLNK {
                if index == 0, isGenuineMacOSRootSymlink(path: currentPrefix, statInfo: compStat) {
                    continue
                }
                throw URLToPDFValidationError.symlinkNotAllowed(originalURL)
            }
        }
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
        var buffer = [CChar](repeating: 0, count: Int(PATH_MAX) + 1)
        let length = Darwin.readlink(path, &buffer, buffer.count - 1)
        guard length > 0 else { return false }
        buffer[length] = 0
        let target = buffer.withUnsafeBufferPointer { ptr in
            ptr.baseAddress.map { String(cString: $0) }
        }
        return target == expectedTarget
    }
}

// MARK: - Live WebKit Renderer & Session

struct LiveWebKitURLToPDFRenderer: URLToPDFRendering {
    let timeoutSeconds: TimeInterval
    let policy: URLToPDFNetworkPolicy

    init(
        timeoutSeconds: TimeInterval = 20.0,
        policy: URLToPDFNetworkPolicy = .production
    ) {
        self.timeoutSeconds = timeoutSeconds
        self.policy = policy
    }

    func renderPDFData(for request: URLToPDFRenderRequest) async throws -> Data {
        try await Self.renderOnMainActor(
            request: request,
            timeoutSeconds: timeoutSeconds,
            policy: policy
        )
    }

    @MainActor
    private static func renderOnMainActor(
        request: URLToPDFRenderRequest,
        timeoutSeconds: TimeInterval,
        policy: URLToPDFNetworkPolicy
    ) async throws -> Data {
        let session = WebKitPDFRenderSession(timeoutSeconds: timeoutSeconds, policy: policy)
        return try await session.render(request: request)
    }
}

@MainActor
final class WebKitPDFRenderSession: NSObject, WKNavigationDelegate {
    private let timeoutSeconds: TimeInterval
    private let policy: URLToPDFNetworkPolicy
    private var activeRequest: URLToPDFRenderRequest?
    private var continuation: CheckedContinuation<Void, Error>?
    private var timeoutTask: Task<Void, Never>?
    private var webView: WKWebView?
    private(set) var resumeCountForTesting: Int = 0
    private(set) var blockedURLsForTesting: [String] = []

    /// Blocks all external network schemes when rendering a local `file://` HTML document.
    static let localFileBlockRuleListJSON: String = """
    [
      {"trigger":{"url-filter":"^https?://"},"action":{"type":"block"}},
      {"trigger":{"url-filter":"^wss?://"},"action":{"type":"block"}},
      {"trigger":{"url-filter":"^ftp://"},"action":{"type":"block"}},
      {"trigger":{"url-filter":"^smb://"},"action":{"type":"block"}},
      {"trigger":{"url-filter":"^localconvert://"},"action":{"type":"block"}}
    ]
    """

    /// Best-effort block list for remote `http(s)://` sessions to block local/private literal IP
    /// and local-scheme subresource requests. (Cannot inspect DNS for arbitrary public hostnames.)
    static let remoteWebSubresourceBlockRuleListJSON: String = """
    [
      {"trigger":{"url-filter":"^file://"},"action":{"type":"block"}},
      {"trigger":{"url-filter":"^localconvert://"},"action":{"type":"block"}},
      {"trigger":{"url-filter":"^ftp://"},"action":{"type":"block"}},
      {"trigger":{"url-filter":"^smb://"},"action":{"type":"block"}},
      {"trigger":{"url-filter":"^https?://localhost[:/]"},"action":{"type":"block"}},
      {"trigger":{"url-filter":"^https?://127\\\\."},"action":{"type":"block"}},
      {"trigger":{"url-filter":"^https?://10\\\\."},"action":{"type":"block"}},
      {"trigger":{"url-filter":"^https?://192\\\\.168\\\\."},"action":{"type":"block"}},
      {"trigger":{"url-filter":"^https?://169\\\\.254\\\\."},"action":{"type":"block"}},
      {"trigger":{"url-filter":"^https?://0\\\\."},"action":{"type":"block"}},
      {"trigger":{"url-filter":"^https?://\\\\[::1\\\\]"},"action":{"type":"block"}},
      {"trigger":{"url-filter":"^wss?://localhost[:/]"},"action":{"type":"block"}},
      {"trigger":{"url-filter":"^wss?://127\\\\."},"action":{"type":"block"}},
      {"trigger":{"url-filter":"^wss?://10\\\\."},"action":{"type":"block"}},
      {"trigger":{"url-filter":"^wss?://192\\\\.168\\\\."},"action":{"type":"block"}},
      {"trigger":{"url-filter":"^wss?://169\\\\.254\\\\."},"action":{"type":"block"}},
      {"trigger":{"url-filter":"^wss?://\\\\[::1\\\\]"},"action":{"type":"block"}}
    ]
    """

    init(
        timeoutSeconds: TimeInterval = 20.0,
        policy: URLToPDFNetworkPolicy = .production
    ) {
        self.timeoutSeconds = timeoutSeconds
        self.policy = policy
        super.init()
    }

    func render(request: URLToPDFRenderRequest) async throws -> Data {
        if !request.url.isFileURL {
            guard request.userInitiated else {
                throw URLToPDFValidationError.userConfirmationRequired
            }
            if !policy.matchesExactTestingInitialURL(request.url) {
                guard let host = request.url.host, !host.isEmpty else {
                    throw URLToPDFValidationError.missingHost
                }
                try URLToPDFValidator.resolveAndValidatePublicHost(host, resolver: policy.hostResolver)
            }
        }

        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.defaultWebpagePreferences.allowsContentJavaScript = request.url.isFileURL
            ? policy.allowsJavaScriptForLocalFile
            : policy.allowsJavaScriptForRemoteWeb

        let ruleIdentifier: String
        let ruleJSON: String
        if request.url.isFileURL {
            ruleIdentifier = "com.localconvert.urltopdf.localfile.v1"
            ruleJSON = Self.localFileBlockRuleListJSON
        } else if let exactTestingURL = policy.allowedExactInitialURLForTesting {
            // In controlled loopback redirect integration tests, exempt ONLY the exact initial test URL
            // from the literal-127 content blocker so the HTTP 302 response reaches decidePolicyFor.
            let regexEscaped = NSRegularExpression.escapedPattern(for: exactTestingURL.absoluteString)
            let jsonEscaped = regexEscaped
                .replacingOccurrences(of: "\\", with: "\\\\")
                .replacingOccurrences(of: "\"", with: "\\\"")
            ruleIdentifier = "com.localconvert.urltopdf.remote.test.\(UUID().uuidString)"
            ruleJSON = Self.remoteWebSubresourceBlockRuleListJSON.replacingOccurrences(
                of: "\n]",
                with: ",\n  {\"trigger\":{\"url-filter\":\"^\(jsonEscaped)$\"},\"action\":{\"type\":\"ignore-previous-rules\"}}\n]"
            )
        } else {
            ruleIdentifier = "com.localconvert.urltopdf.remote.v1"
            ruleJSON = Self.remoteWebSubresourceBlockRuleListJSON
        }
        let compiledRules = try await compileContentRuleList(identifier: ruleIdentifier, json: ruleJSON)
        config.userContentController.add(compiledRules)

        let wv = WKWebView(frame: NSRect(x: 0, y: 0, width: 1024, height: 768), configuration: config)
        wv.navigationDelegate = self
        self.activeRequest = request
        self.webView = wv

        defer {
            timeoutTask?.cancel()
            timeoutTask = nil
            wv.stopLoading()
            wv.navigationDelegate = nil
            self.webView = nil
            self.activeRequest = nil
        }

        try await waitForNavigation {
            if request.url.isFileURL {
                wv.loadFileURL(request.url, allowingReadAccessTo: request.url)
            } else {
                wv.load(URLRequest(url: request.url))
            }
        }

        try Task.checkCancellation()

        let pdfConfig = WKPDFConfiguration()
        return try await withCheckedThrowingContinuation { cont in
            wv.createPDF(configuration: pdfConfig) { result in
                cont.resume(with: result)
            }
        }
    }

    private func compileContentRuleList(identifier: String, json: String) async throws -> WKContentRuleList {
        try await withCheckedThrowingContinuation { cont in
            guard let store = WKContentRuleListStore.default() else {
                cont.resume(throwing: URLToPDFValidationError.contentRuleListFailed("WKContentRuleListStore unavailable"))
                return
            }
            store.compileContentRuleList(forIdentifier: identifier, encodedContentRuleList: json) { ruleList, error in
                if let ruleList {
                    cont.resume(returning: ruleList)
                } else {
                    cont.resume(throwing: URLToPDFValidationError.contentRuleListFailed(error?.localizedDescription ?? "Unknown error"))
                }
            }
        }
    }

    func waitForNavigation(startLoad: @MainActor () -> Void) async throws {
        defer {
            timeoutTask?.cancel()
            timeoutTask = nil
        }

        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
                self.continuation = cont
                if Task.isCancelled {
                    self.finishNavigation(.failure(CancellationError()))
                    return
                }
                self.startTimeoutTask()
                startLoad()
            }
        } onCancel: {
            Task { @MainActor [weak self] in
                self?.cancelNavigation()
            }
        }
    }

    func finishNavigation(_ result: Result<Void, Error>) {
        timeoutTask?.cancel()
        timeoutTask = nil
        guard let cont = continuation else { return }
        continuation = nil
        resumeCountForTesting += 1
        cont.resume(with: result)
    }

    private func startTimeoutTask() {
        timeoutTask?.cancel()
        let timeout = timeoutSeconds
        timeoutTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(max(0, timeout)))
            guard !Task.isCancelled, let self else { return }
            self.finishNavigation(.failure(URLToPDFValidationError.loadTimedOut(timeout)))
        }
    }

    private func cancelNavigation() {
        webView?.stopLoading()
        finishNavigation(.failure(CancellationError()))
    }

    // MARK: - WKNavigationDelegate (Main-Frame, Subframe & Post-Redirect Response Validation)

    func webView(
        _ webView: WKWebView,
        decidePolicyFor navigationAction: WKNavigationAction,
        decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void
    ) {
        guard let initialRequest = activeRequest else {
            decisionHandler(.cancel)
            return
        }
        guard let targetURL = navigationAction.request.url else {
            decisionHandler(.cancel)
            if navigationAction.targetFrame?.isMainFrame != false {
                finishNavigation(.failure(URLToPDFValidationError.blockedNavigationTarget("<missing URL>")))
            }
            return
        }

        do {
            try URLToPDFValidator.validateNavigationURL(
                targetURL,
                initialRequest: initialRequest,
                policy: policy,
                isResponseOrRedirect: false
            )
            decisionHandler(.allow)
        } catch {
            blockedURLsForTesting.append(targetURL.absoluteString)
            decisionHandler(.cancel)
            if navigationAction.targetFrame?.isMainFrame != false {
                finishNavigation(.failure(error))
            }
        }
    }

    func webView(
        _ webView: WKWebView,
        decidePolicyFor navigationResponse: WKNavigationResponse,
        decisionHandler: @escaping @MainActor (WKNavigationResponsePolicy) -> Void
    ) {
        guard let initialRequest = activeRequest else {
            decisionHandler(.cancel)
            return
        }
        guard let responseURL = navigationResponse.response.url else {
            decisionHandler(.cancel)
            if navigationResponse.isForMainFrame {
                finishNavigation(.failure(URLToPDFValidationError.blockedNavigationTarget("<missing response URL>")))
            }
            return
        }

        do {
            try URLToPDFValidator.validateNavigationURL(
                responseURL,
                initialRequest: initialRequest,
                policy: policy,
                isResponseOrRedirect: true
            )
            decisionHandler(.allow)
        } catch {
            blockedURLsForTesting.append(responseURL.absoluteString)
            decisionHandler(.cancel)
            if navigationResponse.isForMainFrame {
                finishNavigation(.failure(error))
            }
        }
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        finishNavigation(.success(()))
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        finishNavigation(.failure(error))
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        finishNavigation(.failure(error))
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        finishNavigation(.failure(URLToPDFValidationError.webContentProcessTerminated))
    }
}

enum URLToPDFExportCoordinator: Sendable {

    @discardableResult
    static func exportPDF(
        from rawURLString: String,
        userInitiated: Bool,
        outputDirectory: URL,
        suggestedBaseName: String? = nil,
        policy: ExistingFileHandling = .createUnique,
        renderer: any URLToPDFRendering = LiveWebKitURLToPDFRenderer()
    ) async throws -> URL {
        let request = try URLToPDFValidator.validateAndNormalize(rawURLString, userInitiated: userInitiated)
        try OutputReservationCoordinator.validateWritableDirectory(outputDirectory)

        let pdfData = try await renderer.renderPDFData(for: request)
        guard pdfData.starts(with: Data("%PDF-".utf8)) else {
            throw ConversionError.engineExecutionFailed(
                "URL renderer did not produce valid PDF data.",
                underlyingError: nil
            )
        }

        let baseName: String = {
            if let suggestedBaseName, !suggestedBaseName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return suggestedBaseName
            }
            if request.url.isFileURL {
                let stem = FileFormat.baseNameByStrippingExtension(from: request.url)
                return stem.isEmpty ? "WebPage" : stem
            }
            return request.url.host?.replacingOccurrences(of: ":", with: "_") ?? "WebPage"
        }()

        return try QuickTextToolsEngine.saveOutputData(
            pdfData,
            to: outputDirectory,
            baseName: baseName,
            extension: "pdf",
            policy: policy
        )
    }
}
