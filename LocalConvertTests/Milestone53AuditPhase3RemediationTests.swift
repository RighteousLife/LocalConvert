import XCTest
import AppKit
import os
@testable import LocalConvert

/// Audit Phase 3 Remediation Verification Suite (`AUD-016`, `AUD-020`, `AUD-022`).
/// Zero `XCTSkip`, zero weakened assertions.
final class Milestone53AuditPhase3RemediationTests: XCTestCase {

    private var tempDir: URL!

    override func setUpWithError() throws {
        try super.setUpWithError()
        let base = FileManager.default.temporaryDirectory
            .appendingPathComponent("M53-AuditP3-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        tempDir = base
    }

    override func tearDownWithError() throws {
        if let tempDir {
            try? FileManager.default.removeItem(at: tempDir)
        }
        try super.tearDownWithError()
    }

    // MARK: - Group 1 (AUD-016): Engine Facade Timeout/Cancellation & UpdateCheckService Consolidation

    private final class Phase3RedirectProtocol: URLProtocol, @unchecked Sendable {
        struct State: Sendable {
            var requestedHosts: [String] = []
            var redirectMap: [String: String] = [:]
            var responseBodies: [String: Data] = [:]
        }

        static let lock = OSAllocatedUnfairLock<State>(initialState: State())

        static func reset(redirectMap: [String: String], responseBodies: [String: Data]) {
            lock.withLock { state in
                state.requestedHosts = []
                state.redirectMap = redirectMap
                state.responseBodies = responseBodies
            }
        }

        static var requestedHosts: [String] {
            lock.withLock { $0.requestedHosts }
        }

        override class func canInit(with request: URLRequest) -> Bool { true }
        override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

        override func startLoading() {
            guard let url = request.url else {
                client?.urlProtocol(self, didFailWithError: URLError(.badURL))
                return
            }
            let urlStr = url.absoluteString
            let host = url.host?.lowercased() ?? ""
            let (target, body) = Self.lock.withLock { state -> (String?, Data?) in
                state.requestedHosts.append(host)
                return (state.redirectMap[urlStr], state.responseBodies[urlStr])
            }
            if let target, let targetURL = URL(string: target) {
                let redirect = HTTPURLResponse(
                    url: url,
                    statusCode: 302,
                    httpVersion: "HTTP/1.1",
                    headerFields: ["Location": target]
                )!
                client?.urlProtocol(self, wasRedirectedTo: URLRequest(url: targetURL), redirectResponse: redirect)
                return
            }
            let resp = HTTPURLResponse(
                url: url,
                statusCode: 200,
                httpVersion: "HTTP/1.1",
                headerFields: ["Content-Type": "application/json"]
            )!
            client?.urlProtocol(self, didReceive: resp, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: body ?? Data("{}".utf8))
            client?.urlProtocolDidFinishLoading(self)
        }

        override func stopLoading() {}
    }

    func testAUD016ExtractedAudioPreviewDecodeEnforcesTimeoutAndCancellation() async throws {
        let dummySource = tempDir.appendingPathComponent("input.ogg")
        try Data("not-audio".utf8).write(to: dummySource)

        // 1. Timeout path: real subprocess exceeding timeout throws engineExecutionFailed and leaves no WAV file.
        let timeoutStart = Date()
        do {
            _ = try await AudioAnalysisService.shared.decodeToTemporaryPCMPreviewWAV(
                url: dummySource,
                label: "timeout_test",
                tempDir: tempDir,
                timeout: 0.25,
                executableOverride: "/bin/sleep",
                argumentsOverride: ["5"]
            )
            XCTFail("Expected decodeToTemporaryPCMPreviewWAV to enforce timeout")
        } catch let err as ConversionError {
            guard case .engineExecutionFailed(let msg, _) = err else {
                return XCTFail("Expected engineExecutionFailed on timeout, got \(err)")
            }
            XCTAssertTrue(msg.lowercased().contains("timed out"))
        }
        XCTAssertLessThan(Date().timeIntervalSince(timeoutStart), 3.0)
        let leftoverAfterTimeout = try FileManager.default.contentsOfDirectory(at: tempDir, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "wav" }
        XCTAssertTrue(leftoverAfterTimeout.isEmpty)

        // 2. Cancellation path: cancelling task terminates subprocess promptly and throws CancellationError.
        let workDir = try XCTUnwrap(tempDir)
        let cancelStart = Date()
        let task = Task<URL, Error> {
            try await AudioAnalysisService.shared.decodeToTemporaryPCMPreviewWAV(
                url: dummySource,
                label: "cancel_test",
                tempDir: workDir,
                timeout: 15,
                executableOverride: "/bin/sleep",
                argumentsOverride: ["10"]
            )
        }
        try await Task.sleep(nanoseconds: 120_000_000)
        task.cancel()
        do {
            _ = try await task.value
            XCTFail("Expected cancelled preview decode task to throw CancellationError")
        } catch is CancellationError {
            // Expected
        }
        XCTAssertLessThan(Date().timeIntervalSince(cancelStart), 3.0)
        let leftoverAfterCancel = try FileManager.default.contentsOfDirectory(at: tempDir, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "wav" }
        XCTAssertTrue(leftoverAfterCancel.isEmpty)
    }

    @MainActor
    func testAUD016UpdateCheckServiceDelegatesToAppUpdateCheckerAndRejectsMaliciousRedirect() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [Phase3RedirectProtocol.self]

        let initialAPI = AppUpdateChecker.defaultReleasesEndpoint.absoluteString
        let evilTarget = "https://malicious.example.net/releases/latest.json"
        let validJSON = """
        {
          "tag_name": "v2.6.0",
          "name": "LocalConvert 2.6.0",
          "html_url": "https://github.com/RighteousLife/LocalConvert/releases/tag/v2.6.0"
        }
        """.data(using: .utf8)!

        // 1. Malicious redirect chain MUST fail closed through UpdateCheckService -> AppUpdateChecker.
        Phase3RedirectProtocol.reset(
            redirectMap: [initialAPI: evilTarget],
            responseBodies: [evilTarget: validJSON]
        )
        let service = UpdateCheckService(
            transport: URLSessionUpdateCheckTransport(sessionConfiguration: config),
            currentVersionProvider: { "2.4.0" }
        )
        do {
            _ = try await service.checkForUpdates()
            XCTFail("UpdateCheckService must reject disallowed redirect target via AppUpdateChecker")
        } catch let err as UpdateCheckError {
            XCTAssertEqual(err, .insecureReleaseURL(evilTarget))
        }
        XCTAssertFalse(
            Phase3RedirectProtocol.requestedHosts.contains("malicious.example.net"),
            "Redirect target host must never be contacted"
        )
        XCTAssertNotNil(service.lastError)

        // 2. Non-github.com html_url payload MUST be rejected through UpdateCheckService -> AppUpdateChecker.
        let spoofedHTML = """
        {
          "tag_name": "v2.6.0",
          "html_url": "https://github.com.evil.example/RighteousLife/LocalConvert/releases/tag/v2.6.0"
        }
        """.data(using: .utf8)!
        Phase3RedirectProtocol.reset(
            redirectMap: [:],
            responseBodies: [initialAPI: spoofedHTML]
        )
        do {
            _ = try await service.checkForUpdates()
            XCTFail("UpdateCheckService must reject spoofed html_url host")
        } catch let err as UpdateCheckError {
            XCTAssertEqual(err, .insecureReleaseURL("https://github.com.evil.example/RighteousLife/LocalConvert/releases/tag/v2.6.0"))
        }

        // 3. Valid GitHub release payload succeeds cleanly through consolidated path.
        Phase3RedirectProtocol.reset(
            redirectMap: [:],
            responseBodies: [initialAPI: validJSON]
        )
        let okResult = try await service.checkForUpdates()
        XCTAssertTrue(okResult.isUpdateAvailable)
        XCTAssertEqual(okResult.latestVersion, "2.6.0")
        XCTAssertNil(service.lastError)
    }

    // MARK: - Group 2 (AUD-020): Toast Single-Ownership & Measured AppState Fan-Out Reduction

    @MainActor
    private func makeIsolatedAppState() -> AppState {
        let artifacts = RecoveryArtifactManager(
            baseDirectoryURL: tempDir.appendingPathComponent("artifacts-\(UUID().uuidString)", isDirectory: true)
        )
        let undo = UndoRedoCoordinator(
            journalDirectoryURL: tempDir.appendingPathComponent("undo-\(UUID().uuidString)", isDirectory: true),
            artifactManager: artifacts
        )
        let history = HistoryManager(
            fileURL: tempDir.appendingPathComponent("history-\(UUID().uuidString).json")
        )
        let wfURL = tempDir.appendingPathComponent("wf-\(UUID().uuidString).json")
        let outDir = tempDir.appendingPathComponent("out-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)
        return AppState(
            undoCoordinator: undo,
            watchFolderStoreURL: wfURL,
            historyManager: history,
            uitestingOutputDirectory: outDir
        )
    }

    private func writeMinimalPNG(named name: String) throws -> URL {
        // Valid 1x1 PNG header/body so FileDetector classifies it cleanly.
        let pngBase64 = "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+X2dIAAAAASUVORK5CYII="
        let data = try XCTUnwrap(Data(base64Encoded: pngBase64))
        let url = tempDir.appendingPathComponent(name)
        try data.write(to: url)
        return url
    }

    @MainActor
    func testAUD020ConsecutiveDropsDoNotPrematurelyClearToastAndAppStateHasNoUntrackedToastTimers() async throws {
        let appState = makeIsolatedAppState()
        let firstPNG = try writeMinimalPNG(named: "toast_drop_1.png")
        let secondPNG = try writeMinimalPNG(named: "toast_drop_2.png")

        // Consecutive identical drops advance `dropFeedbackNonce` and never trigger untracked 3s timers in AppState.
        appState.handleDroppedURLs([firstPNG])
        let firstNonce = appState.dropFeedbackNonce
        XCTAssertEqual(appState.dropFeedbackText, String(localized: "1 file added"))

        try await Task.sleep(nanoseconds: 1_700_000_000)
        appState.handleDroppedURLs([secondPNG])
        let secondNonce = appState.dropFeedbackNonce
        XCTAssertGreaterThan(secondNonce, firstNonce, "Consecutive identical drops must bump dropFeedbackNonce")
        XCTAssertEqual(appState.dropFeedbackText, String(localized: "1 file added"))

        // Total elapsed since first drop > 3.2s; previously the first untracked 3s timer would wipe the toast here.
        try await Task.sleep(nanoseconds: 1_600_000_000)
        XCTAssertEqual(
            appState.dropFeedbackText,
            String(localized: "1 file added"),
            "Toast must remain intact because AppState no longer runs competing untracked 3s auto-dismiss tasks"
        )

        // Source-level proof that AppState.swift has no untracked 3s toast dismissal tasks.
        let repoRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let appStateSrc = try String(
            contentsOf: repoRoot.appendingPathComponent("LocalConvert/App/AppState.swift"),
            encoding: .utf8
        )
        XCTAssertFalse(
            appStateSrc.contains("Task.sleep(nanoseconds: 3_000_000_000)"),
            "AppState.swift must not spawn competing untracked 3-second toast sleep tasks"
        )
    }

    @MainActor
    func testAUD020MeasuredObjectWillChangeFanOutReductionOnBatchDropNoOpMutatorsAndOffModeRelays() throws {
        let appState = makeIsolatedAppState()
        var emissionCount = 0
        let cancellable = appState.objectWillChange.sink { _ in
            emissionCount += 1
        }
        defer { cancellable.cancel() }

        // 1. Batch drop of 10 files: unbatched append emitted >= 11 times; batched append emits <= 2 times (droppedFiles + toast).
        let tenFiles = try (1...10).map { try writeMinimalPNG(named: "batch_\($0).png") }
        emissionCount = 0
        appState.handleDroppedURLs(tenFiles)
        XCTAssertEqual(appState.droppedFiles.count, 10)
        XCTAssertLessThanOrEqual(
            emissionCount,
            2,
            "Batching 10 dropped files must emit <= 2 objectWillChange notifications (measured \(emissionCount), down from >= 11)"
        )

        // 2. Repeated equal-value mutators emit 0 redundant objectWillChange notifications.
        emissionCount = 0
        for _ in 0..<5 {
            appState.selectTabIfNeeded(.convert)
            appState.setConvertingIfNeeded(false)
            appState.setDraggingOver(false)
            appState.closeMediaViewer()
        }
        XCTAssertEqual(emissionCount, 0, "Equal-value guarded mutators must emit 0 redundant objectWillChange notifications")

        // Valid state transitions still publish normally (1 emission each).
        appState.selectTabIfNeeded(.history)
        XCTAssertEqual(emissionCount, 1)
        appState.setDraggingOver(true)
        XCTAssertEqual(emissionCount, 2)
        appState.setConvertingIfNeeded(true)
        XCTAssertEqual(emissionCount, 3)

        // 3. Off-mode AudioToolboxStore relay gating: in AudioWorkspace `.library` mode, audioToolboxStore changes emit 0 times.
        appState.audioWorkspace.activeMode = .library
        appState.selectTabIfNeeded(.audioWorkspace)
        emissionCount = 0
        for _ in 0..<5 {
            appState.audioToolboxStore.objectWillChange.send()
        }
        XCTAssertEqual(emissionCount, 0, "audioToolboxStore changes must not fan out to AppState while in AudioWorkspace library mode")

        // Switching to `.audioTools` mode restores active-mode forwarding cleanly.
        appState.openAudioTools()
        emissionCount = 0
        appState.audioToolboxStore.objectWillChange.send()
        XCTAssertEqual(emissionCount, 1, "audioToolboxStore changes must forward when AudioWorkspace is in audioTools mode")
    }

    // MARK: - Group 3 (AUD-022): Strict Lint Shield Negative-Path Self-Tests & Phase 3 Localization Parity

    func testAUD022LintShieldNegativePathsAndPhase3LocalizationParity() throws {
        // 1. Accidental raw @AppStorage fails lint helper cleanly.
        let badAppStorage = """
        struct S: View {
            @AppStorage("key") var x = 1
            var body: some View { EmptyView() }
        }
        """
        XCTAssertEqual(
            UIArchitectureSourceLinter.findRawAppStorageViolations(in: badAppStorage, relativePath: "S.swift"),
            ["S.swift:2"]
        )

        // 2. Multiline Process() and BundledFFmpegProvider(...) instantiations fail layer-boundary lint cleanly.
        let badLayer = """
        func leaky() {
            let p = Process
                ()
            let provider = BundledFFmpegProvider(
                fallbackToSystem: false
            )
        }
        """
        let layerViolations = UIArchitectureSourceLinter.findLayerBoundaryViolations(in: badLayer, relativePath: "Leaky.swift")
        XCTAssertEqual(layerViolations.count, 2)

        // 3. .help-only icon button fails icon-only button A11Y lint cleanly (never accepted as substitute).
        let badHelpOnlyButton = """
        struct IconOnly: View {
            var body: some View {
                Button {
                    doWork()
                } label: {
                    Image(systemName: "gearshape")
                }
                .buttonStyle(.plain)
                .help("Settings")
            }
        }
        """
        XCTAssertEqual(
            UIArchitectureSourceLinter.findUnlabeledIconOnlyButtons(in: badHelpOnlyButton, relativePath: "IconOnly.swift"),
            ["IconOnly.swift:3"]
        )

        // 4. Phase 3 added accessibility keys have full EN + TR translated parity in Localizable.xcstrings.
        let repoRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let xcstringsURL = repoRoot.appendingPathComponent("LocalConvert/Resources/Localizable.xcstrings")
        let rootObj = try XCTUnwrap(JSONSerialization.jsonObject(with: try Data(contentsOf: xcstringsURL)) as? [String: Any])
        let strings = try XCTUnwrap(rootObj["strings"] as? [String: Any])

        for key in ["Disable effect", "Enable effect", "Hide password", "Remove file", "Remove subtitle cue", "Show password"] {
            let entry = try XCTUnwrap(strings[key] as? [String: Any], "Missing xcstrings key: \(key)")
            let locs = try XCTUnwrap(entry["localizations"] as? [String: Any])
            let enUnit = try XCTUnwrap((locs["en"] as? [String: Any])?["stringUnit"] as? [String: Any])
            let trUnit = try XCTUnwrap((locs["tr"] as? [String: Any])?["stringUnit"] as? [String: Any])
            XCTAssertEqual(enUnit["state"] as? String, "translated")
            XCTAssertEqual(trUnit["state"] as? String, "translated")
            XCTAssertFalse((enUnit["value"] as? String ?? "").isEmpty)
            XCTAssertFalse((trUnit["value"] as? String ?? "").isEmpty)
        }
    }
}
