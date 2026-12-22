import XCTest
import AppKit
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
import Darwin
@testable import LocalConvert

/// Audit Phase 1 Remediation Verification Suite (`AUD-001`, `AUD-002`, `AUD-003`, `AUD-004`,
/// `AUD-005`, `AUD-006`, `AUD-008`, `AUD-009`, `AUD-015`).
/// Zero `XCTSkip`, zero weakened assertions. Each test explicitly documents whether it is a
/// policy/helper unit test or a real production-path / filesystem / subprocess / loopback integration test.
final class Milestone53AuditPhase1RemediationTests: XCTestCase {

    private var tempDir: URL!

    override func setUpWithError() throws {
        try super.setUpWithError()
        let base = FileManager.default.temporaryDirectory
            .appendingPathComponent("M53-AuditP1-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        tempDir = base
    }

    override func tearDownWithError() throws {
        if let tempDir {
            // Ensure any chmod 0o500 directories from negative-path tests are writable before cleanup.
            if let enumerator = FileManager.default.enumerator(at: tempDir, includingPropertiesForKeys: nil) {
                for case let url as URL in enumerator {
                    _ = Darwin.chmod(url.path, 0o700)
                }
            }
            _ = Darwin.chmod(tempDir.path, 0o700)
            try? FileManager.default.removeItem(at: tempDir)
        }
        tempDir = nil
        try super.tearDownWithError()
    }

    // MARK: - Helpers

    private func posixMode(of url: URL) throws -> Int {
        var st = Darwin.stat()
        XCTAssertEqual(Darwin.lstat(url.path, &st), 0, "lstat failed for \(url.path): errno=\(errno)")
        return Int(st.st_mode & 0o777)
    }

    private func makeTinyPNG(named name: String, in directory: URL? = nil) throws -> URL {
        let dir = directory ?? tempDir!
        let url = dir.appendingPathComponent(name)
        var px = [UInt8](repeating: 200, count: 8 * 8 * 4)
        let cs = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
        let cg: CGImage = try px.withUnsafeMutableBytes { ptr in
            let ctx = try XCTUnwrap(
                CGContext(
                    data: ptr.baseAddress,
                    width: 8,
                    height: 8,
                    bitsPerComponent: 8,
                    bytesPerRow: 8 * 4,
                    space: cs,
                    bitmapInfo: CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue
                )
            )
            return try XCTUnwrap(ctx.makeImage())
        }
        let dest = try XCTUnwrap(CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(dest, cg, nil)
        XCTAssertTrue(CGImageDestinationFinalize(dest))
        return url
    }

    @MainActor
    private func makeIsolatedAppState(label: String = UUID().uuidString) -> AppState {
        let sandbox = tempDir.appendingPathComponent("AppState-\(label)", isDirectory: true)
        try? FileManager.default.createDirectory(at: sandbox, withIntermediateDirectories: true)
        let history = HistoryManager(fileURL: sandbox.appendingPathComponent("history.json"))
        return AppState(
            watchFolderStoreURL: sandbox.appendingPathComponent("watch-folders.json"),
            historyManager: history
        )
    }

    private func makeSignedTicket(
        token: QuickActionHostDispatchToken,
        files: [URL],
        dispatchDirectory: URL,
        requestID: UUID = UUID(),
        tamperMAC: Bool = false
    ) throws -> (ticket: QuickActionHostDispatchTicket, url: URL) {
        let createdAt = ISO8601DateFormatter().string(from: Date())
        let paths = files.map { $0.resolvingSymlinksInPath().standardizedFileURL.path }
        let canonical = QuickActionDispatchTokenStore.canonicalSigningString(
            requestID: requestID,
            tokenID: token.tokenID,
            createdAtISO8601: createdAt,
            action: "open",
            quickActionKind: nil,
            quickActionID: nil,
            filePaths: paths
        )
        let validMAC = try XCTUnwrap(QuickActionDispatchTokenStore.computeMAC(forCanonicalPayload: canonical, secretHex: token.secretHex))
        let mac = tamperMAC ? String(repeating: "0", count: 64) : validMAC
        let ticket = QuickActionHostDispatchTicket(
            version: 1,
            requestID: requestID,
            tokenID: token.tokenID,
            createdAtISO8601: createdAt,
            action: "open",
            quickActionKind: nil,
            quickActionID: nil,
            filePaths: paths,
            macHex: mac
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let data = try encoder.encode(ticket)
        try PrivateAtomicFileWriter.writeAtomicPrivateFile(
            data,
            to: dispatchDirectory.appendingPathComponent("\(requestID.uuidString).json"),
            enforceParentDirectory0700: true
        )
        let url = try XCTUnwrap(URL(string: "localconvert://dispatch?req=\(requestID.uuidString)"))
        return (ticket, url)
    }

    private func createZipArchive(at url: URL, entries: [(name: String, content: Data)]) throws {
        let work = tempDir.appendingPathComponent("zip-build-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: work) }

        var scriptLines = [
            "import zipfile, base64",
            "with zipfile.ZipFile(\(String(reflecting: url.path)), 'w', zipfile.ZIP_DEFLATED) as z:"
        ]
        for (idx, entry) in entries.enumerated() {
            let payloadFile = work.appendingPathComponent("entry_\(idx).bin")
            try entry.content.write(to: payloadFile)
            scriptLines.append("    z.writestr(\(String(reflecting: entry.name)), open(\(String(reflecting: payloadFile.path)), 'rb').read())")
        }
        let pyFile = work.appendingPathComponent("make_zip.py")
        try scriptLines.joined(separator: "\n").write(to: pyFile, atomically: true, encoding: .utf8)

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        proc.arguments = [pyFile.path]
        try proc.run()
        proc.waitUntilExit()
        XCTAssertEqual(proc.terminationStatus, 0)
    }

    // MARK: - AUD-001: Atomic 0o600 Private Creation & 0o700 App Directories [Real Filesystem Integration]

    func testAUD001_AtomicPrivatePermissionsOnAuthStoreBothManifestsAndTickets() throws {
        let hostAppSupport = tempDir.appendingPathComponent("HostAppSupport/LocalConvert", isDirectory: true)
        let authURL = hostAppSupport.appendingPathComponent("quick-actions-host-auth.json")
        let hostManifestURL = hostAppSupport.appendingPathComponent("quick-actions-manifest.json")

        let tokenStore = QuickActionDispatchTokenStore(storeURL: authURL)
        let token = try tokenStore.ensureActiveToken()

        XCTAssertEqual(try posixMode(of: hostAppSupport), 0o700, "Host LocalConvert dir must be 0o700")
        XCTAssertEqual(try posixMode(of: authURL), 0o600, "quick-actions-host-auth.json must be 0o600")

        // Fake extension container layout matching containermanagerd structure
        let fakeLibrary = tempDir.appendingPathComponent("FakeLibrary", isDirectory: true)
        let extAppSupport = QuickActionsFavoritesManifestStore.extensionContainerDataAppSupportURL(libraryDirectory: fakeLibrary)
        try FileManager.default.createDirectory(at: extAppSupport, withIntermediateDirectories: true)
        let extManifestURL = QuickActionsFavoritesManifestStore.extensionContainerManifestURL(libraryDirectory: fakeLibrary)
        let extLocalConvertDir = extManifestURL.deletingLastPathComponent()

        let manifest = QuickActionsFavoritesManifest(version: 1, updatedAt: Date(), items: [], dispatchToken: token)
        try QuickActionsFavoritesManifestStore.save(manifest, to: hostManifestURL, mirrorToExtensionContainer: false)
        let hostManifestData = try Data(contentsOf: hostManifestURL)
        QuickActionsFavoritesManifestStore.mirrorManifestData(hostManifestData, toExtensionManifestURL: extManifestURL)

        XCTAssertEqual(try posixMode(of: hostManifestURL), 0o600, "Host quick-actions-manifest.json must be 0o600")
        XCTAssertEqual(try posixMode(of: extLocalConvertDir), 0o700, "Extension LocalConvert dir must be 0o700")
        XCTAssertEqual(try posixMode(of: extManifestURL), 0o600, "Extension mirrored quick-actions-manifest.json must be 0o600")

        // Signed ticket created by extension router must be 0o600 inside 0o700 dispatch/ dir
        let extDispatchDir = QuickActionsFavoritesManifestStore.extensionContainerDispatchDirectoryURL(libraryDirectory: fakeLibrary)
        let png = try makeTinyPNG(named: "aud001.png")
        let extToken = QuickActionManifestDispatchToken(
            tokenID: token.tokenID,
            secretHex: token.secretHex,
            issuedAt: token.issuedAt,
            expiresAt: token.expiresAt
        )
        let writeResult = QuickActionURLRouter.writeSignedDispatchTicket(
            for: [png],
            action: "open",
            token: extToken,
            dispatchDirectory: extDispatchDir
        )
        guard case .success(let built) = writeResult else {
            return XCTFail("Expected signed ticket write success, got \(writeResult)")
        }
        let ticketFile = extDispatchDir.appendingPathComponent("\(built.ticket.requestID.uuidString).json")
        XCTAssertEqual(try posixMode(of: extDispatchDir), 0o700, "Extension dispatch/ dir must be 0o700")
        XCTAssertEqual(try posixMode(of: ticketFile), 0o600, "Signed dispatch ticket must be 0o600")
    }

    // MARK: - AUD-002: Trusted-Root openat, Symlink Rejection, unlinkat, Cross-Process flock & Replay [Real Filesystem Integration]

    func testAUD002_TrustedRootOpenatRejectsSymlinksAndLoosePermissionsWhileAllowingValidMacOSAncestors() throws {
        let localConvertDir = tempDir.appendingPathComponent("LocalConvert", isDirectory: true)
        let dispatchDir = localConvertDir.appendingPathComponent("dispatch", isDirectory: true)
        try FileManager.default.createDirectory(at: localConvertDir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try FileManager.default.createDirectory(at: dispatchDir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])

        // 1. Valid macOS temp path (traversing /var -> private/var root symlink) succeeds
        switch QuickActionsFavoritesManifestStore.openVerifiedDispatchDirectoryFD(at: dispatchDir) {
        case .opened(let fd):
            _ = Darwin.close(fd)
        default:
            XCTFail("Expected valid 0o700 dispatch directory under macOS temp path to open cleanly")
        }

        // 2. Loose 0o755 permissions on dispatch/ must be rejected
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: dispatchDir.path)
        if case .securityViolation = QuickActionsFavoritesManifestStore.openVerifiedDispatchDirectoryFD(at: dispatchDir) {
            // Expected
        } else {
            XCTFail("Expected 0o755 dispatch directory to be rejected as securityViolation")
        }
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: dispatchDir.path)

        // 3. Symlinked dispatch/ directory must be rejected by openat(O_NOFOLLOW)
        let symlinkDispatch = localConvertDir.appendingPathComponent("symlink-dispatch", isDirectory: true)
        try FileManager.default.createSymbolicLink(at: symlinkDispatch, withDestinationURL: dispatchDir)
        if case .securityViolation = QuickActionsFavoritesManifestStore.openVerifiedDispatchDirectoryFD(at: symlinkDispatch) {
            // Expected
        } else {
            XCTFail("Expected symlinked dispatch directory to be rejected")
        }

        // 4. Symlinked LocalConvert/ parent directory must be rejected
        let symlinkParentContainer = tempDir.appendingPathComponent("ParentLinkBox", isDirectory: true)
        try FileManager.default.createDirectory(at: symlinkParentContainer, withIntermediateDirectories: true)
        let symlinkLocalConvert = symlinkParentContainer.appendingPathComponent("LocalConvert", isDirectory: true)
        try FileManager.default.createSymbolicLink(at: symlinkLocalConvert, withDestinationURL: localConvertDir)
        if case .securityViolation = QuickActionsFavoritesManifestStore.openVerifiedDispatchDirectoryFD(
            at: symlinkLocalConvert.appendingPathComponent("dispatch", isDirectory: true)
        ) {
            // Expected
        } else {
            XCTFail("Expected symlinked LocalConvert ancestor to be rejected")
        }

        // 5. Symlinked ticket file inside valid 0o700 dispatch/ must be rejected via openat(O_NOFOLLOW)
        let decoyFile = tempDir.appendingPathComponent("decoy-ticket.json")
        try Data("{}".utf8).write(to: decoyFile)
        let symlinkTicketID = UUID()
        let symlinkTicket = dispatchDir.appendingPathComponent("\(symlinkTicketID.uuidString).json")
        try FileManager.default.createSymbolicLink(at: symlinkTicket, withDestinationURL: decoyFile)
        if case .opened(let parentFD) = QuickActionsFavoritesManifestStore.openVerifiedDispatchDirectoryFD(at: dispatchDir) {
            defer { _ = Darwin.close(parentFD) }
            let readOutcome = QuickActionsFavoritesManifestStore.readVerifiedTicket(
                fileName: symlinkTicket.lastPathComponent,
                expectedRequestID: symlinkTicketID,
                inVerifiedParentFD: parentFD
            )
            if case .securityViolation = readOutcome {
                // Expected
            } else {
                XCTFail("Expected symlinked ticket file to fail openat(O_NOFOLLOW) with securityViolation")
            }
        } else {
            XCTFail("Expected valid dispatchDir to open")
        }
    }

    func testAUD002_ConcurrentFlockConsumptionAllowsAtMostOneWinner() throws {
        let localConvertDir = tempDir.appendingPathComponent("ConcurrentBox/LocalConvert", isDirectory: true)
        let dispatchDir = localConvertDir.appendingPathComponent("dispatch", isDirectory: true)
        try FileManager.default.createDirectory(at: dispatchDir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: localConvertDir.path)

        let authURL = localConvertDir.appendingPathComponent("quick-actions-host-auth.json")
        let setupStore = QuickActionDispatchTokenStore(storeURL: authURL)
        let token = try setupStore.ensureActiveToken()
        let png = try makeTinyPNG(named: "concurrent.png")
        let reqID = UUID()
        _ = try makeSignedTicket(token: token, files: [png], dispatchDirectory: dispatchDir, requestID: reqID)

        final class OutcomeCounters: @unchecked Sendable {
            private let lock = NSLock()
            private var _winners = 0
            private var _nonWinners = 0
            func record(authenticated: Bool) {
                lock.lock()
                if authenticated { _winners += 1 } else { _nonWinners += 1 }
                lock.unlock()
            }
            var snapshot: (winners: Int, nonWinners: Int) {
                lock.lock()
                defer { lock.unlock() }
                return (_winners, _nonWinners)
            }
        }

        let workerCount = 6
        let group = DispatchGroup()
        let barrier = DispatchSemaphore(value: 0)
        let counters = OutcomeCounters()

        for _ in 0..<workerCount {
            group.enter()
            DispatchQueue.global(qos: .userInitiated).async {
                defer { group.leave() }
                // Separate store instances sharing the same on-disk auth store & flock lock file.
                let store = QuickActionDispatchTokenStore(storeURL: authURL)
                barrier.wait()
                let outcome = store.consumeAndVerifyDispatchTicket(requestID: reqID, dispatchDirectory: dispatchDir)
                if case .authenticated = outcome {
                    counters.record(authenticated: true)
                } else {
                    counters.record(authenticated: false)
                }
            }
        }
        for _ in 0..<workerCount {
            barrier.signal()
        }
        XCTAssertEqual(group.wait(timeout: .now() + 10), .success)
        let finalCounts = counters.snapshot
        XCTAssertEqual(finalCounts.winners, 1, "Cross-instance flock serialization must allow exactly 1 authenticated winner")
        XCTAssertEqual(finalCounts.nonWinners, workerCount - 1)
        XCTAssertFalse(
            FileManager.default.fileExists(atPath: dispatchDir.appendingPathComponent("\(reqID.uuidString).json").path),
            "unlinkat must remove the consumed ticket file"
        )
    }

    @MainActor
    func testAUD002_CrossRestartReplayRejectedEvenWhenUnlinkatFails() throws {
        let localConvertDir = tempDir.appendingPathComponent("ReplayBox/LocalConvert", isDirectory: true)
        let dispatchDir = localConvertDir.appendingPathComponent("dispatch", isDirectory: true)
        try FileManager.default.createDirectory(at: dispatchDir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: localConvertDir.path)

        let authURL = localConvertDir.appendingPathComponent("quick-actions-host-auth.json")
        let firstStore = QuickActionDispatchTokenStore(storeURL: authURL)
        let token = try firstStore.ensureActiveToken()
        let png = try makeTinyPNG(named: "replay.png")
        let reqID = UUID()
        let built = try makeSignedTicket(token: token, files: [png], dispatchDirectory: dispatchDir, requestID: reqID)

        // First consumption succeeds even though unlinkat is simulated to fail, leaving ticket on disk.
        let firstOutcome = firstStore.consumeAndVerifyDispatchTicket(
            requestID: reqID,
            dispatchDirectory: dispatchDir,
            unlinkHandler: { _, _ in false }
        )
        guard case .authenticated(_, _, let unlinkSucceeded) = firstOutcome else {
            return XCTFail("Expected first ticket consumption to authenticate")
        }
        XCTAssertFalse(unlinkSucceeded)
        XCTAssertEqual(firstStore.persistedConsumedNonceCount(), 1)
        XCTAssertTrue(FileManager.default.fileExists(atPath: dispatchDir.appendingPathComponent("\(reqID.uuidString).json").path))

        // Simulate full host restart: brand-new tokenStore instance + brand-new URLSchemeHandoffCoordinator.
        let restartedStore = QuickActionDispatchTokenStore(storeURL: authURL)
        let restartedCoordinator = URLSchemeHandoffCoordinator()
        restartedCoordinator.tokenStore = restartedStore
        restartedCoordinator.dispatchDirectoryProvider = { dispatchDir }
        var fallbackCalls = 0
        restartedCoordinator.onConfirmationFallbackRequested = { fallbackCalls += 1 }

        let appState = makeIsolatedAppState(label: "ReplayRestart")
        restartedCoordinator.handleIncomingURL(built.url, appState: appState)

        XCTAssertEqual(restartedCoordinator.lastAuthFailureReason, .replayed)
        XCTAssertTrue(restartedCoordinator.isConfirmationPresented, "Replayed ticket must fail closed to LC-002 confirmation")
        XCTAssertEqual(fallbackCalls, 1)
        XCTAssertTrue(appState.droppedFiles.isEmpty, "Replayed ticket must never auto-add or auto-execute")
    }

    @MainActor
    func testAUD002_CorruptAndUnwritableNonceStoreFailClosedToLC002() throws {
        let localConvertDir = tempDir.appendingPathComponent("CorruptBox/LocalConvert", isDirectory: true)
        let dispatchDir = localConvertDir.appendingPathComponent("dispatch", isDirectory: true)
        try FileManager.default.createDirectory(at: dispatchDir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: localConvertDir.path)

        let authURL = localConvertDir.appendingPathComponent("quick-actions-host-auth.json")
        let tokenStore = QuickActionDispatchTokenStore(storeURL: authURL)
        let token = try tokenStore.ensureActiveToken()
        let png = try makeTinyPNG(named: "failclosed.png")

        // Case A: Corrupt auth/nonce store JSON -> must fail closed to LC-002 confirmation.
        let builtA = try makeSignedTicket(token: token, files: [png], dispatchDirectory: dispatchDir)
        try Data("{not-valid-json".utf8).write(to: authURL, options: .atomic)

        let coordA = URLSchemeHandoffCoordinator()
        coordA.tokenStore = QuickActionDispatchTokenStore(storeURL: authURL)
        coordA.dispatchDirectoryProvider = { dispatchDir }
        var fallbackA = 0
        coordA.onConfirmationFallbackRequested = { fallbackA += 1 }
        let appStateA = makeIsolatedAppState(label: "CorruptNonce")
        coordA.handleIncomingURL(builtA.url, appState: appStateA)

        XCTAssertEqual(coordA.lastAuthFailureReason, .storeOrLockFailure)
        XCTAssertTrue(coordA.isConfirmationPresented)
        XCTAssertEqual(fallbackA, 1)
        XCTAssertTrue(appStateA.droppedFiles.isEmpty)

        // Case B: Unwritable auth store directory (lock/persistence fails) -> must fail closed to LC-002 confirmation.
        let unwritableAuthDir = tempDir.appendingPathComponent("UnwritableAuthDir", isDirectory: true)
        try FileManager.default.createDirectory(at: unwritableAuthDir, withIntermediateDirectories: true)
        let unwritableAuthURL = unwritableAuthDir.appendingPathComponent("quick-actions-host-auth.json")
        let storeB = QuickActionDispatchTokenStore(storeURL: unwritableAuthURL)
        let tokenB = try storeB.ensureActiveToken()
        let builtB = try makeSignedTicket(token: tokenB, files: [png], dispatchDirectory: dispatchDir)

        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: unwritableAuthDir.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: unwritableAuthDir.path) }

        let coordB = URLSchemeHandoffCoordinator()
        coordB.tokenStore = QuickActionDispatchTokenStore(storeURL: unwritableAuthURL)
        coordB.dispatchDirectoryProvider = { dispatchDir }
        var fallbackB = 0
        coordB.onConfirmationFallbackRequested = { fallbackB += 1 }
        let appStateB = makeIsolatedAppState(label: "UnwritableNonce")
        coordB.handleIncomingURL(builtB.url, appState: appStateB)

        XCTAssertEqual(coordB.lastAuthFailureReason, .storeOrLockFailure)
        XCTAssertTrue(coordB.isConfirmationPresented)
        XCTAssertEqual(fallbackB, 1)
        XCTAssertTrue(appStateB.droppedFiles.isEmpty)
    }

    // MARK: - AUD-003: URL-to-PDF Host/IP Validation & Real Loopback WebKit Integration

    /// [Policy Unit Test] Covers non-public IPv4, alternative notations, IPv6, IPv4-mapped IPv6, custom schemes, and DNS-to-private-IP.
    func testAUD003_ValidatorBlocksNonPublicHostsAlternativeNotationsIPv6AndPrivateDNS() throws {
        let blockedURLs = [
            "http://localhost/secret",
            "https://sub.localhost/secret",
            "http://localhost./secret",
            "http://127.0.0.1/secret",
            "http://127.1/secret",
            "http://127.0.1/secret",
            "http://0.0.0.0/secret",
            "http://2130706433/secret",       // decimal 127.0.0.1
            "http://0x7f000001/secret",       // hex 127.0.0.1
            "http://0177.0.0.1/secret",       // octal 127.0.0.1
            "http://10.0.0.1/admin",
            "http://172.16.0.1/admin",
            "http://192.168.1.1/admin",
            "http://169.254.169.254/latest/meta-data/",
            "http://100.64.0.1/cgnat",
            "http://[::1]/secret",
            "http://[fe80::1]/secret",
            "http://[fc00::1]/ula",
            "http://[fd12:3456:789a::1]/ula",
            "http://[::ffff:127.0.0.1]/mapped",
            "http://[::ffff:10.0.0.1]/mapped",
            "http://[::ffff:169.254.169.254]/mapped",
            "localconvert://open?file=/etc/passwd"
        ]

        for raw in blockedURLs {
            XCTAssertThrowsError(
                try URLToPDFValidator.validateAndNormalize(raw, userInitiated: true),
                "Expected URLToPDFValidator to block \(raw)"
            )
        }

        // Public host lexical check succeeds without touching network
        let validPublic = try URLToPDFValidator.validateAndNormalize("https://example.com/report", userInitiated: true)
        XCTAssertEqual(validPublic.url.host, "example.com")

        // DNS resolution to private/loopback/ULA IP must be rejected
        let privateDNS = URLToPDFHostResolver { _ in ["127.0.0.1"] }
        XCTAssertThrowsError(try URLToPDFValidator.resolveAndValidatePublicHost("rebind.example.com", resolver: privateDNS)) { err in
            guard case .nonPublicHostNotAllowed = err as? URLToPDFValidationError else {
                return XCTFail("Expected nonPublicHostNotAllowed, got \(err)")
            }
        }
        let ulaDNS = URLToPDFHostResolver { _ in ["fd00::1"] }
        XCTAssertThrowsError(try URLToPDFValidator.resolveAndValidatePublicHost("ula.example.com", resolver: ulaDNS))

        let publicDNS = URLToPDFHostResolver { _ in ["93.184.216.34"] }
        XCTAssertNoThrow(try URLToPDFValidator.resolveAndValidatePublicHost("example.com", resolver: publicDNS))

        // Web-origin navigation transition to file:// or localconvert:// must be blocked
        let webReq = URLToPDFRenderRequest(url: URL(string: "https://example.com/start")!, userInitiated: true)
        XCTAssertThrowsError(
            try URLToPDFValidator.validateNavigationURL(URL(string: "file:///etc/passwd")!, initialRequest: webReq)
        )
        XCTAssertThrowsError(
            try URLToPDFValidator.validateNavigationURL(URL(string: "localconvert://open?file=/etc/passwd")!, initialRequest: webReq)
        )
    }

    /// [Real Production-Path Loopback Integration Test] Verifies actual `LiveWebKitURLToPDFRenderer`
    /// blocks HTTP 302 redirects to loopback, `localconvert://`, and `file://` via `decidePolicyFor`.
    func testAUD003_LiveWebKitBlocksHTTP302RedirectsToLoopbackAndDisallowedSchemes() async throws {
        let server = try LoopbackHTTPTestServer()
        defer { server.stop() }
        let port = server.port

        server.setRoute("/redirect-loopback") {
            "HTTP/1.1 302 Found\r\nLocation: http://127.0.0.1:\(port)/secret\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
        }
        server.setRoute("/redirect-scheme") {
            "HTTP/1.1 302 Found\r\nLocation: localconvert://open?file=/etc/passwd\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
        }
        server.setRoute("/redirect-file") {
            "HTTP/1.1 302 Found\r\nLocation: file:///etc/passwd\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
        }
        server.setRoute("/secret") {
            "HTTP/1.1 200 OK\r\nContent-Type: text/html\r\nContent-Length: 15\r\nConnection: close\r\n\r\n<h1>SECRET</h1>"
        }

        // (a) HTTP 302 redirect into disallowed loopback /secret
        let startLoopback = URL(string: "http://127.0.0.1:\(port)/redirect-loopback")!
        let rendererA = LiveWebKitURLToPDFRenderer(
            timeoutSeconds: 10.0,
            policy: .testing(allowedExactInitialURL: startLoopback)
        )
        do {
            _ = try await rendererA.renderPDFData(for: URLToPDFRenderRequest(url: startLoopback, userInitiated: true))
            XCTFail("Expected HTTP 302 redirect to disallowed loopback target to be blocked")
        } catch let error as URLToPDFValidationError {
            guard case .blockedNavigationTarget = error else {
                return XCTFail("Expected blockedNavigationTarget, got \(error)")
            }
        }
        XCTAssertEqual(server.hitCount(for: "/secret"), 0, "Blocked 302 redirect target /secret must receive ZERO hits")

        // (b) HTTP 302 redirect into custom scheme localconvert://
        let startScheme = URL(string: "http://127.0.0.1:\(port)/redirect-scheme")!
        let rendererB = LiveWebKitURLToPDFRenderer(
            timeoutSeconds: 10.0,
            policy: .testing(allowedExactInitialURL: startScheme)
        )
        do {
            _ = try await rendererB.renderPDFData(for: URLToPDFRenderRequest(url: startScheme, userInitiated: true))
            XCTFail("Expected HTTP 302 redirect to localconvert:// to be blocked")
        } catch let error as URLToPDFValidationError {
            guard case .blockedNavigationTarget = error else {
                return XCTFail("Expected blockedNavigationTarget, got \(error)")
            }
        }

        // (c) HTTP 302 redirect into file:// (blocked either by decidePolicyFor or WebKit's own network/content-blocker layer)
        let startFile = URL(string: "http://127.0.0.1:\(port)/redirect-file")!
        let rendererC = LiveWebKitURLToPDFRenderer(
            timeoutSeconds: 10.0,
            policy: .testing(allowedExactInitialURL: startFile)
        )
        do {
            _ = try await rendererC.renderPDFData(for: URLToPDFRenderRequest(url: startFile, userInitiated: true))
            XCTFail("Expected HTTP 302 redirect to file:// to be blocked")
        } catch let error as URLToPDFValidationError {
            guard case .blockedNavigationTarget = error else {
                return XCTFail("Expected blockedNavigationTarget, got \(error)")
            }
        } catch let nsError as NSError {
            // macOS WebKit/CFNetwork can also refuse HTTP->file:// redirects at the network/content-blocker layer
            // before decidePolicyFor is invoked (e.g. NSURLErrorDomain -1102 or WebKitErrorDomain 104).
            let allowedNativeBlock =
                (nsError.domain == NSURLErrorDomain && nsError.code == NSURLErrorNoPermissionsToReadFile)
                || (nsError.domain == "WebKitErrorDomain" && nsError.code == 104)
            XCTAssertTrue(allowedNativeBlock, "Expected blockedNavigationTarget or native WebKit block, got \(nsError)")
        }
    }

    /// [Real Production-Path Loopback Integration Test] Verifies actual `LiveWebKitURLToPDFRenderer`
    /// blocks external HTTP/image/stylesheet/script/subframe/XHR/fetch requests from a local `file://` HTML page
    /// via compiled `WKContentRuleList` (zero server hits).
    func testAUD003_LiveWebKitLocalFileBlocksExternalSubresourcesViaContentRuleList() async throws {
        let server = try LoopbackHTTPTestServer()
        defer { server.stop() }
        let port = server.port

        let html = """
        <!DOCTYPE html>
        <html>
        <head>
          <link rel="stylesheet" href="http://127.0.0.1:\(port)/style.css">
          <script src="http://127.0.0.1:\(port)/ext.js"></script>
        </head>
        <body>
          <h1>Local File Isolation Check</h1>
          <img src="http://127.0.0.1:\(port)/img.png">
          <iframe src="http://127.0.0.1:\(port)/frame.html"></iframe>
          <script>
            try { fetch('http://127.0.0.1:\(port)/fetch'); } catch (e) {}
            try { var x = new XMLHttpRequest(); x.open('GET', 'http://127.0.0.1:\(port)/xhr', true); x.send(); } catch (e) {}
            try { new WebSocket('ws://127.0.0.1:\(port)/ws'); } catch (e) {}
          </script>
        </body>
        </html>
        """
        let localHTML = tempDir.appendingPathComponent("isolated_local.html")
        try Data(html.utf8).write(to: localHTML)

        // 1. Default production policy (JS disabled for local file + WKContentRuleList attached)
        let prodRenderer = LiveWebKitURLToPDFRenderer(timeoutSeconds: 10.0, policy: .production)
        let prodPDF = try await prodRenderer.renderPDFData(
            for: URLToPDFRenderRequest(url: localHTML, userInitiated: true)
        )
        XCTAssertTrue(prodPDF.starts(with: Data("%PDF-".utf8)), "Local HTML should still render valid PDF")
        // Give any leaked async network attempt a brief window to arrive before checking hits.
        try await Task.sleep(for: .milliseconds(250))
        XCTAssertEqual(server.allRecordedPaths(), [], "Production local-file isolation must emit ZERO external hits")

        // 2. Even with JS explicitly enabled, compiled WKContentRuleList must block HTTP subresources/XHR/fetch/subframe.
        let jsEnabledRenderer = LiveWebKitURLToPDFRenderer(
            timeoutSeconds: 10.0,
            policy: .testing(allowsJavaScriptForLocalFile: true)
        )
        let jsPDF = try await jsEnabledRenderer.renderPDFData(
            for: URLToPDFRenderRequest(url: localHTML, userInitiated: true)
        )
        XCTAssertTrue(jsPDF.starts(with: Data("%PDF-".utf8)))
        try await Task.sleep(for: .milliseconds(350))

        for blockedPath in ["/style.css", "/ext.js", "/img.png", "/frame.html", "/fetch", "/xhr", "/ws"] {
            XCTAssertEqual(
                server.hitCount(for: blockedPath),
                0,
                "WKContentRuleList must block \(blockedPath) even when JS is enabled"
            )
        }
    }

    // MARK: - AUD-004: Streaming stdout/stderr Caps, Archive Budgets & Unzip Glob Escaping [Real Subprocess & Archive Integration]

    func testAUD004_AsyncProcessRunnerStreamingStdoutLimitReapsChildAndCapsStderrWithoutDeadlock() async throws {
        // 1. Streaming stdout limit breach terminates child, reaps PID, throws distinct ProcessOutputLimitExceededError
        let pidBox = PIDBox()
        let floodProc = Process()
        floodProc.executableURL = URL(fileURLWithPath: "/bin/sh")
        floodProc.arguments = ["-c", "dd if=/dev/zero bs=4096 count=2048 2>/dev/null"]

        do {
            _ = try await AsyncProcessRunner.run(
                floodProc,
                timeout: 10.0,
                terminationGraceSeconds: 0.2,
                maxStdoutBytes: 32_768,
                maxStderrBytes: 4_096,
                onLaunch: { pid in pidBox.store(pid) }
            )
            XCTFail("Expected ProcessOutputLimitExceededError")
        } catch let limitErr as ProcessOutputLimitExceededError {
            XCTAssertEqual(limitErr.stream, "stdout")
            XCTAssertEqual(limitErr.limitBytes, 32_768)
        } catch {
            XCTFail("Expected ProcessOutputLimitExceededError, got \(error)")
        }

        if let pid = pidBox.load() {
            // Confirm child has been completely reaped (not alive / not lingering).
            let killRes = Darwin.kill(pid, 0)
            XCTAssertTrue(killRes != 0 && errno == ESRCH, "Child PID \(pid) must be reaped after stdout limit breach")
        } else {
            XCTFail("Expected onLaunch to observe child PID")
        }

        // 2. Concurrent stderr flood is bounded by maxStderrBytes without deadlocking the child
        let stderrFloodProc = Process()
        stderrFloodProc.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        stderrFloodProc.arguments = [
            "-c",
            "import sys; sys.stderr.write('E' * 400000); sys.stderr.flush(); sys.stdout.write('DONE')"
        ]
        let output = try await AsyncProcessRunner.run(
            stderrFloodProc,
            timeout: 10.0,
            maxStdoutBytes: 1024,
            maxStderrBytes: 4096
        )
        XCTAssertEqual(output.terminationStatus, 0)
        XCTAssertEqual(output.stdout, Data("DONE".utf8))
        XCTAssertEqual(output.stderr.count, 4096)
        XCTAssertTrue(output.stderrTruncated)

        // 3. Timeout remains distinct from stdoutLimitExceeded
        let slowProc = Process()
        slowProc.executableURL = URL(fileURLWithPath: "/bin/sleep")
        slowProc.arguments = ["5"]
        do {
            _ = try await AsyncProcessRunner.run(slowProc, timeout: 0.15, terminationGraceSeconds: 0.1, maxStdoutBytes: 1024)
            XCTFail("Expected ProcessTimeoutError")
        } catch is ProcessTimeoutError {
            // Expected
        } catch {
            XCTFail("Expected ProcessTimeoutError, got \(error)")
        }

        // 4. Cancellation remains distinct from stdoutLimitExceeded
        let cancelTask = Task {
            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: "/bin/sleep")
            proc.arguments = ["5"]
            return try await AsyncProcessRunner.run(proc, timeout: 10.0, terminationGraceSeconds: 0.1, maxStdoutBytes: 1024)
        }
        try await Task.sleep(for: .milliseconds(100))
        cancelTask.cancel()
        do {
            _ = try await cancelTask.value
            XCTFail("Expected CancellationError")
        } catch is CancellationError {
            // Expected
        } catch {
            XCTFail("Expected CancellationError, got \(error)")
        }
    }

    func testAUD004_UnzipGlobEscapingEntryCountCapAndSingleEntryByteCap() async throws {
        XCTAssertEqual(
            SafeXMLParserFactory.escapeUnzipGlobPattern("word/file[1]*?.xml"),
            #"word/file\[1\]\*\?.xml"#
        )

        // 1. Glob-character entry name reads ONLY the exact bracketed entry, not wildcard match
        let globZip = tempDir.appendingPathComponent("glob.zip")
        try createZipArchive(at: globZip, entries: [
            ("xl/file1.xml", Data("<wrong/>".utf8)),
            ("xl/file[1].xml", Data("<exact-bracket-entry/>".utf8))
        ])
        let readData = try await OfficeForwardExportSupport.readArchiveEntryData(at: globZip, entryPath: "xl/file[1].xml")
        XCTAssertEqual(String(decoding: readData, as: UTF8.self), "<exact-bracket-entry/>")

        // 2. Entry-count cap (> 2048 entries) rejected unconditionally by OfficePreflightAnalyzer
        let manyEntriesDocx = tempDir.appendingPathComponent("too_many_entries.docx")
        var manyEntries: [(String, Data)] = []
        manyEntries.reserveCapacity(2060)
        for i in 0..<2060 {
            manyEntries.append(("junk/f\(i).txt", Data("x".utf8)))
        }
        try createZipArchive(at: manyEntriesDocx, entries: manyEntries)
        do {
            _ = try await OfficePreflightAnalyzer.analyze(url: manyEntriesDocx)
            XCTFail("Expected archiveBudgetExceeded for >2048 entries")
        } catch let err as OfficePreflightError {
            guard case .archiveBudgetExceeded = err else {
                return XCTFail("Expected archiveBudgetExceeded, got \(err)")
            }
        }

        // 3. Single-entry decompressed byte cap (> 5 MB) rejected without returning partial success
        let bombDocx = tempDir.appendingPathComponent("single_entry_bomb.docx")
        let hugeXML = "<w:document>" + String(repeating: "A", count: 5_500_000) + "</w:document>"
        try createZipArchive(at: bombDocx, entries: [
            ("word/document.xml", Data(hugeXML.utf8))
        ])
        do {
            _ = try await OfficePreflightAnalyzer.analyze(url: bombDocx)
            XCTFail("Expected archiveBudgetExceeded for 5.5 MB XML entry")
        } catch let err as OfficePreflightError {
            guard case .archiveBudgetExceeded = err else {
                return XCTFail("Expected archiveBudgetExceeded, got \(err)")
            }
        }
    }

    // MARK: - AUD-006: Parser-Level XML Hardening Across UTF-8, UTF-16LE, UTF-16BE & EPUB [Real Parser & Archive Integration]

    func testAUD006_SafeXMLParserFactoryRejectsDOCTYPEAndEntitiesInUTF8UTF16LEUTF16BEAndEPUB() async throws {
        let payload = """
        <?xml version="1.0"?>
        <!DOCTYPE lolz [<!ENTITY xxe SYSTEM "file:///etc/passwd">]>
        <svg xmlns="http://www.w3.org/2000/svg"><text>&xxe;</text></svg>
        """

        let utf8Data = Data(payload.utf8)
        let utf16LEWithBOM = Data([0xFF, 0xFE]) + payload.data(using: .utf16LittleEndian)!
        let utf16LENoBOM = payload.data(using: .utf16LittleEndian)!
        let utf16BEWithBOM = Data([0xFE, 0xFF]) + payload.data(using: .utf16BigEndian)!
        let utf16BENoBOM = payload.data(using: .utf16BigEndian)!

        let encodedSamples: [(String, Data)] = [
            ("UTF-8", utf8Data),
            ("UTF-16LE+BOM", utf16LEWithBOM),
            ("UTF-16LE-NoBOM", utf16LENoBOM),
            ("UTF-16BE+BOM", utf16BEWithBOM),
            ("UTF-16BE-NoBOM", utf16BENoBOM)
        ]

        final class DummyDelegate: NSObject, XMLParserDelegate {}

        for (label, data) in encodedSamples {
            XCTAssertThrowsError(
                try SafeXMLParserFactory.parse(data: data, delegate: DummyDelegate()),
                "SafeXMLParserFactory must reject DOCTYPE/ENTITY in \(label)"
            ) { error in
                XCTAssertTrue(error is SafeXMLParsingError, "Expected SafeXMLParsingError for \(label), got \(error)")
            }

            XCTAssertThrowsError(
                try OfficePreflightAnalyzer.parseXMLSafely(data: data, mode: .contentFonts),
                "OfficePreflightAnalyzer must reject DOCTYPE/ENTITY in \(label)"
            )

            let svgReport = ImageSVGOptimizerService.inspect(data: data)
            XCTAssertFalse(svgReport.isValidXML, "SVG inspector must reject DOCTYPE/ENTITY in \(label)")
            XCTAssertFalse(svgReport.securityWarnings.isEmpty, "SVG inspector must flag security warning in \(label)")
        }

        // AppleDataFormatConverter (XML -> JSON) must reject UTF-16LE XXE payload
        do {
            _ = try AppleDataFormatConverter.convertXML(data: utf16LEWithBOM, to: .json)
            XCTFail("Expected AppleDataFormatConverter to reject UTF-16LE XXE XML")
        } catch let err as ConversionError {
            guard case .invalidInput = err else {
                return XCTFail("Expected invalidInput, got \(err)")
            }
        }

        // EPUB staging must explicitly reject unsafe DTD/ENTITY in META-INF/container.xml (UTF-16LE)
        let maliciousEPUB = tempDir.appendingPathComponent("xxe.epub")
        let badContainer = """
        <?xml version="1.0" encoding="UTF-16"?>
        <!DOCTYPE container [<!ENTITY xxe SYSTEM "file:///etc/passwd">]>
        <container version="1.0"><rootfiles><rootfile full-path="OEBPS/content.opf"/></rootfiles></container>
        """
        let badContainerUTF16LE = Data([0xFF, 0xFE]) + badContainer.data(using: .utf16LittleEndian)!
        try createZipArchive(at: maliciousEPUB, entries: [
            ("META-INF/container.xml", badContainerUTF16LE),
            ("OEBPS/chapter1.xhtml", Data("<html><body><p>Hello</p></body></html>".utf8))
        ])
        let epubStageDir = tempDir.appendingPathComponent("epub-stage", isDirectory: true)
        do {
            _ = try await OfficeForwardExportSupport.stageEPUBAsHTML(from: maliciousEPUB, in: epubStageDir)
            XCTFail("Expected stageEPUBAsHTML to reject XXE container.xml")
        } catch let err as ConversionError {
            guard case .invalidInput = err else {
                return XCTFail("Expected ConversionError.invalidInput for XXE EPUB, got \(err)")
            }
        }
    }

    // MARK: - AUD-005: Pipeline Quarantine & Real Temporary Filesystem Multi-Store Rollback [Real Filesystem Integration]

    @MainActor
    func testAUD005_PipelineManagerQuarantinesCorruptFileAndPreservesOriginalWhenQuarantineFails() throws {
        // Case 1: Writable directory -> corrupt pipelines.json quarantined to pipelines.corrupted.<timestamp>.json
        let dir1 = tempDir.appendingPathComponent("PipelinesQuarantineOK", isDirectory: true)
        try FileManager.default.createDirectory(at: dir1, withIntermediateDirectories: true)
        let file1 = dir1.appendingPathComponent("pipelines.json")
        let corruptPayload1 = Data("{corrupt-pipeline-json-1".utf8)
        try corruptPayload1.write(to: file1)

        let mgr1 = PipelineManager(fileURL: file1)
        XCTAssertNotNil(mgr1.lastPersistenceError)
        XCTAssertFalse(mgr1.pipelines.isEmpty)
        let dir1Items = try FileManager.default.contentsOfDirectory(at: dir1, includingPropertiesForKeys: nil)
        let backupFile = try XCTUnwrap(dir1Items.first { $0.lastPathComponent.hasPrefix("pipelines.corrupted.") })
        XCTAssertEqual(try Data(contentsOf: backupFile), corruptPayload1)

        // Case 2: Unwritable directory -> quarantine copy fails -> original corrupt pipelines.json MUST be preserved untouched!
        let dir2 = tempDir.appendingPathComponent("PipelinesQuarantineFail", isDirectory: true)
        try FileManager.default.createDirectory(at: dir2, withIntermediateDirectories: true)
        let file2 = dir2.appendingPathComponent("pipelines.json")
        let corruptPayload2 = Data("CORRUPT_ORIGINAL_MUST_SURVIVE".utf8)
        try corruptPayload2.write(to: file2)

        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: dir2.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: dir2.path) }

        let mgr2 = PipelineManager(fileURL: file2)
        XCTAssertNotNil(mgr2.lastPersistenceError)
        let dir2Items = try FileManager.default.contentsOfDirectory(at: dir2, includingPropertiesForKeys: nil)
        XCTAssertFalse(dir2Items.contains { $0.lastPathComponent.hasPrefix("pipelines.corrupted.") })
        XCTAssertEqual(
            try Data(contentsOf: file2),
            corruptPayload2,
            "When quarantine fails, original corrupt pipelines.json MUST be preserved intact on disk"
        )
    }

    @MainActor
    func testAUD005_RealFilesystemMultiStoreRollbackAndRollbackFailureError() throws {
        let suiteName = "com.localconvert.test.aud005.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let renameStore = BatchRenameTemplatePresetStore(defaults: defaults)

        let incomingPreset = SavedPreset(
            name: "Incoming Preset",
            targetFormat: .webp,
            options: ConversionOptions()
        )
        let incomingPipeline = AutomationPipeline(
            name: "Incoming Pipeline",
            steps: [
                PipelineStep(
                    kind: .convertFormat,
                    targetFormat: .png,
                    quality: 0.9
                )
            ]
        )
        let bundle = WorkflowBundleEnvelope(
            presets: [incomingPreset],
            pipelines: [incomingPipeline]
        )

        // Case A: Pre-existing Store 1 (with explicit 0o600 permissions) + real unwritable Store 2 -> exact bytes & perms restored!
        let caseADir = tempDir.appendingPathComponent("TxnCaseA", isDirectory: true)
        let presetsDirA = caseADir.appendingPathComponent("presets", isDirectory: true)
        let pipelinesDirA = caseADir.appendingPathComponent("pipelines", isDirectory: true)
        try FileManager.default.createDirectory(at: presetsDirA, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: pipelinesDirA, withIntermediateDirectories: true)

        let presetsFileA = presetsDirA.appendingPathComponent("presets.json")
        let pipelinesFileA = pipelinesDirA.appendingPathComponent("pipelines.json")
        let presetStoreA = PresetStore(fileURL: presetsFileA)
        let presetMgrA = PresetManager(store: presetStoreA)
        let pipelineMgrA = PipelineManager(fileURL: pipelinesFileA)

        // Set explicit 0o600 permission on pre-existing presets.json and record exact raw bytes
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: presetsFileA.path)
        let originalPresetBytesA = try Data(contentsOf: presetsFileA)
        let originalPresetCountA = presetStoreA.userPresets.count

        // Make Store 2 directory genuinely unwritable on the real filesystem
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: pipelinesDirA.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: pipelinesDirA.path) }

        do {
            _ = try WorkflowBundleTransactionApplier.apply(
                bundle: bundle,
                presetManager: presetMgrA,
                pipelineManager: pipelineMgrA,
                renamePresetStore: renameStore
            )
            XCTFail("Expected commit failure on unwritable PipelineManager directory")
        } catch let err as WorkflowBundleTransactionError {
            guard case .commitFailed(let storeName, _) = err else {
                return XCTFail("Expected commitFailed, got \(err)")
            }
            XCTAssertEqual(storeName, "PipelineManager")
        }

        XCTAssertEqual(try Data(contentsOf: presetsFileA), originalPresetBytesA, "Store 1 raw bytes must be restored byte-for-byte")
        XCTAssertEqual(try posixMode(of: presetsFileA), 0o600, "Store 1 POSIX permissions must be restored")
        XCTAssertEqual(presetStoreA.userPresets.count, originalPresetCountA)

        // Case B: Store 1 did NOT exist prior to apply + real unwritable Store 2 -> newly created Store 1 file must be deleted on rollback!
        let caseBDir = tempDir.appendingPathComponent("TxnCaseB", isDirectory: true)
        let presetsDirB = caseBDir.appendingPathComponent("presets", isDirectory: true)
        let pipelinesDirB = caseBDir.appendingPathComponent("pipelines", isDirectory: true)
        try FileManager.default.createDirectory(at: presetsDirB, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: pipelinesDirB, withIntermediateDirectories: true)

        let presetsFileB = presetsDirB.appendingPathComponent("presets.json")
        let pipelinesFileB = pipelinesDirB.appendingPathComponent("pipelines.json")
        let presetStoreB = PresetStore(fileURL: presetsFileB)
        let presetMgrB = PresetManager(store: presetStoreB)
        let pipelineMgrB = PipelineManager(fileURL: pipelinesFileB)
        // Remove presetsFileB so Store 1 does NOT exist on disk before apply
        try FileManager.default.removeItem(at: presetsFileB)
        XCTAssertFalse(FileManager.default.fileExists(atPath: presetsFileB.path))

        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: pipelinesDirB.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: pipelinesDirB.path) }

        XCTAssertThrowsError(
            try WorkflowBundleTransactionApplier.apply(
                bundle: bundle,
                presetManager: presetMgrB,
                pipelineManager: pipelineMgrB,
                renamePresetStore: renameStore
            )
        )
        XCTAssertFalse(
            FileManager.default.fileExists(atPath: presetsFileB.path),
            "Rollback must delete Store 1 file when it did not exist prior to the transaction"
        )

        // Case C: Real filesystem rollback failure -> must surface explicit WorkflowBundleTransactionError.incompleteRollback!
        let caseCDir = tempDir.appendingPathComponent("TxnCaseC", isDirectory: true)
        let presetsDirC = caseCDir.appendingPathComponent("presets", isDirectory: true)
        let pipelinesDirC = caseCDir.appendingPathComponent("pipelines", isDirectory: true)
        try FileManager.default.createDirectory(at: presetsDirC, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: pipelinesDirC, withIntermediateDirectories: true)

        let presetsFileC = presetsDirC.appendingPathComponent("presets.json")
        let pipelinesFileC = pipelinesDirC.appendingPathComponent("pipelines.json")
        let presetStoreC = PresetStore(fileURL: presetsFileC)
        let presetMgrC = PresetManager(store: presetStoreC)
        let pipelineMgrC = PipelineManager(fileURL: pipelinesFileC)

        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: pipelinesDirC.path)
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: presetsDirC.path)
            try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: pipelinesDirC.path)
        }

        do {
            _ = try WorkflowBundleTransactionApplier.apply(
                bundle: bundle,
                presetManager: presetMgrC,
                pipelineManager: pipelineMgrC,
                renamePresetStore: renameStore,
                onAfterStoreCommitHook: { storeName in
                    if storeName == "PresetStore" {
                        // Lock presetsDirC on the real filesystem so Store 1 rollback write fails!
                        _ = Darwin.chmod(presetsDirC.path, 0o500)
                    }
                }
            )
            XCTFail("Expected incompleteRollback error when real filesystem rollback fails")
        } catch let err as WorkflowBundleTransactionError {
            guard case .incompleteRollback(_, let rollbackFailures) = err else {
                return XCTFail("Expected incompleteRollback, got \(err)")
            }
            XCTAssertFalse(rollbackFailures.isEmpty)
        }
    }

    // MARK: - AUD-008: Cold-Launch Failed Auth Buffering & Scene-Mount Activation [Coordinator Integration]
    // Note: Verifies coordinator alert staging & windowActivationHandler invocation; live rendered UI visibility
    // requires executing LocalConvertUITests and is NOT claimed by this unit/integration test.

    @MainActor
    func testAUD008_ColdLaunchFailedAuthBuffersUntilSceneMountThenRequestsWindowActivationAndStagesAlert() throws {
        let prevHandler = AppDelegate.windowActivationHandler
        defer {
            AppDelegate.windowActivationHandler = prevHandler
            AppDelegate.cancelBufferedDispatches()
            AppDelegate.resetSceneMountStateForTesting()
        }

        AppDelegate.cancelBufferedDispatches()
        AppDelegate.resetSceneMountStateForTesting()
        XCTAssertFalse(AppDelegate.isPrimarySceneMounted)

        var activationCalls = 0
        AppDelegate.windowActivationHandler = { activationCalls += 1 }

        let localConvertDir = tempDir.appendingPathComponent("ColdLaunch/LocalConvert", isDirectory: true)
        let dispatchDir = localConvertDir.appendingPathComponent("dispatch", isDirectory: true)
        try FileManager.default.createDirectory(at: dispatchDir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: localConvertDir.path)

        let authURL = localConvertDir.appendingPathComponent("quick-actions-host-auth.json")
        let tokenStore = QuickActionDispatchTokenStore(storeURL: authURL)
        let token = try tokenStore.ensureActiveToken()
        let png = try makeTinyPNG(named: "coldlaunch.png")
        let tampered = try makeSignedTicket(token: token, files: [png], dispatchDirectory: dispatchDir, tamperMAC: true)

        let coordinator = URLSchemeHandoffCoordinator()
        coordinator.tokenStore = tokenStore
        coordinator.dispatchDirectoryProvider = { dispatchDir }
        // Early bootstrap wiring (same call executed in AppDelegate.applicationDidFinishLaunching / LocalConvertApp.init)
        AppDelegate.wireConfirmationFallbackHandler(on: coordinator)

        let appState = makeIsolatedAppState(label: "ColdLaunch")

        // 1. Arrive before primary scene mounts (isSceneReady: false) -> must buffer without activating window yet
        AppDelegate.routeApplicationOpenURLs([tampered.url], appState: appState, coordinator: coordinator, isSceneReady: false)
        XCTAssertEqual(AppDelegate.pendingSchemeURLCount(), 1)
        XCTAssertEqual(activationCalls, 0)
        XCTAssertFalse(coordinator.isConfirmationPresented)

        // 2. Primary scene mounts and drains pending scheme URLs -> must activate window & stage LC-002 alert
        AppDelegate.markPrimarySceneMounted()
        let drained = AppDelegate.drainPendingSchemeURLs(into: appState, coordinator: coordinator)
        XCTAssertEqual(drained, 1)
        XCTAssertEqual(AppDelegate.pendingSchemeURLCount(), 0)
        XCTAssertEqual(coordinator.lastAuthFailureReason, .mismatch)
        XCTAssertTrue(coordinator.isConfirmationPresented)
        XCTAssertEqual(activationCalls, 1)
    }

    // MARK: - AUD-009: .lcworkflow Local Watch Folder Diff, Template-Only Guard & Rename Toast [Integration]

    @MainActor
    func testAUD009_WorkflowBundleWatchFolderDiffTemplateOnlyGuardAndRenameToast() throws {
        let appState = makeIsolatedAppState(label: "AUD009")
        let watchDir = tempDir.appendingPathComponent("WatchedInput", isDirectory: true)
        try FileManager.default.createDirectory(at: watchDir, withIntermediateDirectories: true)

        let validPresetID = try XCTUnwrap(PresetManager.shared.presets.first?.id)
        let rule = WatchFolderRule(
            name: "Invoices Watch",
            inputDirectoryPath: watchDir.path,
            presetID: validPresetID,
            isEnabled: false
        )
        let validation = appState.watchFolderManager.addRule(rule)
        XCTAssertTrue(validation.isValid, "Local watch folder rule must be valid: \(validation)")

        let templateOnlyBundle = WorkflowBundleSanitizer.sanitizeForExport(
            presets: [],
            pipelines: [],
            watchFolderRules: [rule],
            batchRenamePresets: []
        )
        XCTAssertTrue(templateOnlyBundle.isWatchFolderTemplateOnly)
        XCTAssertEqual(templateOnlyBundle.applyableItemCount, 0)
        XCTAssertEqual(templateOnlyBundle.watchFolderTemplates.count, 1)

        let bundleURL = tempDir.appendingPathComponent("watch-only.lcworkflow")
        try WorkflowShareCoordinator.exportWorkflowBundle(templateOnlyBundle, to: bundleURL)

        appState.selectedTab = .convert
        let opened = WorkflowShareCoordinator.handleOpenedWorkflowURL(bundleURL, appState: appState)
        XCTAssertTrue(opened)
        XCTAssertEqual(appState.selectedTab, .presets)

        let preview = try XCTUnwrap(appState.pendingWorkflowBundlePreview)
        XCTAssertTrue(preview.envelope.isWatchFolderTemplateOnly)
        XCTAssertEqual(preview.envelope.applyableItemCount, 0)
        XCTAssertEqual(preview.diffReport.items.count, 1)
        XCTAssertEqual(
            preview.diffReport.items.first?.changeKind,
            .unchanged,
            "Local watch folder rule must be diffed against bundle templates instead of passing []"
        )

        // Rename preset count must appear in confirmation toast
        let applyResult = WorkflowBundleApplyResult(
            appliedPresetCount: 2,
            appliedPipelineCount: 1,
            appliedRenamePresetCount: 3,
            retainedWatchFolderTemplateCount: 1
        )
        let toast = applyResult.confirmationToastMessage
        XCTAssertTrue(toast.contains("2"))
        XCTAssertTrue(toast.contains("1"))
        XCTAssertTrue(toast.contains("3"))
    }

    // MARK: - AUD-015: EN/TR Catalog & Placeholder Parity [Catalog Verification]

    func testAUD015_NotificationFinderAndPhase1KeysHaveCompleteENTRParity() throws {
        let projectRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let catalogURL = projectRoot.appendingPathComponent("LocalConvert/Resources/Localizable.xcstrings")
        let data = try Data(contentsOf: catalogURL)
        let root = try XCTUnwrap(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        let strings = try XCTUnwrap(root["strings"] as? [String: [String: Any]])

        let requiredKeys = [
            "Conversion Complete",
            "Conversion Failed",
            "Conversions Complete",
            "Conversions Cancelled",
            "Conversions Failed",
            "Conversions Finished",
            "Conversion complete for %@.",
            "Conversion failed for %@: %@",
            "Batch conversion finished: %lld succeeded, %lld failed.",
            "Invalid URL scheme '%@'. Expected 'localconvert'.",
            "Some URL Paths Were Rejected",
            "URL Request Rejected",
            "Start converting 1 file requested via URL?",
            "Start converting %lld files requested via URL?",
            "1 invalid or unsafe path was skipped.",
            "%lld invalid or unsafe paths were skipped.",
            "Template Preview Only (Requires Local Folder Rebinding)",
            "Imported workflow bundle (%lld presets, %lld pipelines, %lld rename presets)."
        ]

        let placeholderRegex = try NSRegularExpression(pattern: #"%(?:\d+\$)?(?:lld|@)"#)
        for key in requiredKeys {
            let entry = try XCTUnwrap(strings[key], "Missing key in Localizable.xcstrings: '\(key)'")
            let locs = try XCTUnwrap(entry["localizations"] as? [String: Any])
            let enUnit = try XCTUnwrap((locs["en"] as? [String: Any])?["stringUnit"] as? [String: Any])
            let trUnit = try XCTUnwrap((locs["tr"] as? [String: Any])?["stringUnit"] as? [String: Any])
            XCTAssertEqual(enUnit["state"] as? String, "translated")
            XCTAssertEqual(trUnit["state"] as? String, "translated")
            let enVal = try XCTUnwrap(enUnit["value"] as? String)
            let trVal = try XCTUnwrap(trUnit["value"] as? String)
            let enCount = placeholderRegex.numberOfMatches(in: enVal, range: NSRange(enVal.startIndex..., in: enVal))
            let trCount = placeholderRegex.numberOfMatches(in: trVal, range: NSRange(trVal.startIndex..., in: trVal))
            XCTAssertEqual(enCount, trCount, "Placeholder mismatch for '\(key)'")
        }
    }
}

// MARK: - Test Support: Thread-Safe PID Box & Controlled Local Loopback HTTP Server

private final class PIDBox: @unchecked Sendable {
    private let lock = NSLock()
    private var pid: pid_t?
    func store(_ value: pid_t) {
        lock.lock()
        pid = value
        lock.unlock()
    }
    func load() -> pid_t? {
        lock.lock()
        defer { lock.unlock() }
        return pid
    }
}

/// Minimal controlled POSIX TCP loopback server bound exclusively to `127.0.0.1:0` (ephemeral port)
/// for real `LiveWebKitURLToPDFRenderer` redirect and `WKContentRuleList` integration verification.
private final class LoopbackHTTPTestServer: @unchecked Sendable {
    let port: UInt16
    private let listenFD: Int32
    private let lock = NSLock()
    private var stopped = false
    private var routes: [String: () -> String] = [:]
    private var recordedPaths: [String] = []

    init() throws {
        let fd = Darwin.socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
        }
        var reuse: Int32 = 1
        _ = Darwin.setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &reuse, socklen_t(MemoryLayout<Int32>.size))

        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = 0 // ephemeral port
        addr.sin_addr = in_addr(s_addr: inet_addr("127.0.0.1"))

        let bindRes = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { saPtr in
                Darwin.bind(fd, saPtr, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard bindRes == 0 else {
            _ = Darwin.close(fd)
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
        }
        guard Darwin.listen(fd, 16) == 0 else {
            _ = Darwin.close(fd)
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
        }

        var boundAddr = sockaddr_in()
        var boundLen = socklen_t(MemoryLayout<sockaddr_in>.size)
        let nameRes = withUnsafeMutablePointer(to: &boundAddr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { saPtr in
                Darwin.getsockname(fd, saPtr, &boundLen)
            }
        }
        guard nameRes == 0 else {
            _ = Darwin.close(fd)
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
        }

        self.listenFD = fd
        self.port = UInt16(bigEndian: boundAddr.sin_port)
        startAcceptLoop()
    }

    func setRoute(_ path: String, handler: @escaping () -> String) {
        lock.lock()
        routes[path] = handler
        lock.unlock()
    }

    func hitCount(for path: String) -> Int {
        lock.lock()
        defer { lock.unlock() }
        return recordedPaths.filter { $0 == path }.count
    }

    func allRecordedPaths() -> [String] {
        lock.lock()
        defer { lock.unlock() }
        return recordedPaths
    }

    func stop() {
        lock.lock()
        let alreadyStopped = stopped
        stopped = true
        lock.unlock()
        if !alreadyStopped {
            _ = Darwin.shutdown(listenFD, SHUT_RDWR)
            _ = Darwin.close(listenFD)
        }
    }

    private func startAcceptLoop() {
        DispatchQueue.global(qos: .utility).async { [weak self] in
            guard let self else { return }
            while true {
                var clientAddr = sockaddr_in()
                var clientLen = socklen_t(MemoryLayout<sockaddr_in>.size)
                let clientFD = withUnsafeMutablePointer(to: &clientAddr) { ptr in
                    ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { saPtr in
                        Darwin.accept(self.listenFD, saPtr, &clientLen)
                    }
                }
                if clientFD < 0 {
                    self.lock.lock()
                    let isStopped = self.stopped
                    self.lock.unlock()
                    if isStopped { break }
                    continue
                }
                self.handleClient(clientFD)
            }
        }
    }

    private func handleClient(_ clientFD: Int32) {
        defer { _ = Darwin.close(clientFD) }
        var buf = [UInt8](repeating: 0, count: 4096)
        let n = Darwin.read(clientFD, &buf, buf.count)
        guard n > 0 else { return }
        let reqText = String(decoding: buf.prefix(n), as: UTF8.self)
        let firstLine = reqText.split(separator: "\r\n", maxSplits: 1).first.map(String.init) ?? ""
        let parts = firstLine.split(separator: " ")
        let rawPath = parts.count >= 2 ? String(parts[1]) : "/"
        let pathOnly = rawPath.split(separator: "?", maxSplits: 1).first.map(String.init) ?? rawPath

        lock.lock()
        recordedPaths.append(pathOnly)
        let handler = routes[pathOnly]
        lock.unlock()

        let response = handler?() ?? "HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\nContent-Length: 2\r\nConnection: close\r\n\r\nOK"
        let bytes = Array(response.utf8)
        bytes.withUnsafeBytes { raw in
            if let base = raw.baseAddress {
                _ = Darwin.write(clientFD, base, raw.count)
            }
        }
    }
}
