import XCTest
import AppKit
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
import Darwin
import os
@testable import LocalConvert

/// Audit Phase 2 Remediation Verification Suite (`AUD-012`, `AUD-007`, `AUD-010`, `AUD-011`,
/// `AUD-017`, `AUD-019`, `AUD-013`, `AUD-014`, `AUD-021`).
/// Zero `XCTSkip`, zero weakened assertions.
final class Milestone53AuditPhase2RemediationTests: XCTestCase {

    private var tempDir: URL!

    override func setUpWithError() throws {
        try super.setUpWithError()
        let base = FileManager.default.temporaryDirectory
            .appendingPathComponent("M53-AuditP2-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        tempDir = base
    }

    override func tearDownWithError() throws {
        if let tempDir {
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

    private func makeTinyPNG(named name: String, in directory: URL? = nil) throws -> URL {
        let dir = directory ?? tempDir!
        let url = dir.appendingPathComponent(name)
        var px = [UInt8](repeating: 180, count: 8 * 8 * 4)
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

    // MARK: - Group 1 (AUD-012): Quick Actions Preset Completion Notification Accuracy

    @MainActor
    func testAUD012_QuickActionsPresetNotificationWaitsForTerminalJobStatesForSuccessFailureAndPartialFailure() throws {
        let coordinator = URLSchemeHandoffCoordinator()
        defer { coordinator.resetProcessedDispatchesForTesting() }

        let cm = ConversionManager()

        // 1. Success path: waiting -> converting -> completed
        let jobS1 = UUID()
        let jobS2 = UUID()
        cm.jobStatuses[jobS1] = .waiting
        cm.jobStatuses[jobS2] = .waiting

        var notifications: [(name: String, succeeded: Int, failed: Int)] = []
        coordinator.observePresetDispatchCompletion(
            runID: UUID(),
            presetName: "WebP Quick",
            jobIDs: [jobS1, jobS2],
            initialFailedCount: 0,
            conversionManager: cm,
            notifyCompletion: { name, ok, fail in
                notifications.append((name, ok, fail))
            }
        )
        XCTAssertTrue(notifications.isEmpty, "Must NOT fire completion notification immediately on enqueue")
        XCTAssertEqual(coordinator.activePresetObserverCount, 1)

        cm.jobStatuses[jobS1] = .converting(ConversionProgress(fractionCompleted: 0.5, statusMessage: "Converting..."))
        XCTAssertTrue(notifications.isEmpty, "Must NOT fire while jobs are still converting")

        let dummyOutput = tempDir.appendingPathComponent("out.webp")
        let dummyResult = ConversionResult(
            outputURL: dummyOutput,
            outputFormat: .webp,
            fileSize: 50,
            duration: 0.1,
            engineName: "TestEngine"
        )
        cm.jobStatuses[jobS1] = .completed(dummyResult)
        XCTAssertTrue(notifications.isEmpty, "Must wait until ALL enqueued jobs reach terminal states")

        cm.jobStatuses[jobS2] = .completed(dummyResult)
        XCTAssertEqual(notifications.count, 1)
        XCTAssertEqual(notifications[0].name, "WebP Quick")
        XCTAssertEqual(notifications[0].succeeded, 2)
        XCTAssertEqual(notifications[0].failed, 0)
        XCTAssertEqual(coordinator.activePresetObserverCount, 0)

        let successContent = AppNotificationManager.quickActionNotificationContent(
            actionName: "WebP Quick", processedCount: 2, failedCount: 0
        )
        XCTAssertTrue(successContent.body.contains("2"))

        // 2. Total failure path: all jobs fail -> reports 0 succeeded, 2 failed & failure title (NOT "Complete")
        let jobF1 = UUID()
        let jobF2 = UUID()
        cm.jobStatuses[jobF1] = .waiting
        cm.jobStatuses[jobF2] = .waiting

        coordinator.observePresetDispatchCompletion(
            runID: UUID(),
            presetName: "Failing Preset",
            jobIDs: [jobF1, jobF2],
            initialFailedCount: 0,
            conversionManager: cm,
            notifyCompletion: { name, ok, fail in
                notifications.append((name, ok, fail))
            }
        )
        cm.jobStatuses[jobF1] = .failed(.invalidInput("corrupt"))
        XCTAssertEqual(notifications.count, 1)
        cm.jobStatuses[jobF2] = .failed(.invalidInput("corrupt"))
        XCTAssertEqual(notifications.count, 2)
        XCTAssertEqual(notifications[1].succeeded, 0)
        XCTAssertEqual(notifications[1].failed, 2)

        let failContent = AppNotificationManager.quickActionNotificationContent(
            actionName: "Failing Preset", processedCount: 0, failedCount: 2
        )
        XCTAssertNotEqual(failContent.title, successContent.title, "Total failure must NOT use Complete title")

        // 3. Partial failure path: 1 completed + 1 failed + 1 initial skipped -> 1 succeeded, 2 failed
        let jobP1 = UUID()
        let jobP2 = UUID()
        cm.jobStatuses[jobP1] = .waiting
        cm.jobStatuses[jobP2] = .waiting

        coordinator.observePresetDispatchCompletion(
            runID: UUID(),
            presetName: "Partial Preset",
            jobIDs: [jobP1, jobP2],
            initialFailedCount: 1,
            conversionManager: cm,
            notifyCompletion: { name, ok, fail in
                notifications.append((name, ok, fail))
            }
        )
        cm.jobStatuses[jobP1] = .completed(dummyResult)
        cm.jobStatuses[jobP2] = .failed(.invalidInput("bad"))
        XCTAssertEqual(notifications.count, 3)
        XCTAssertEqual(notifications[2].succeeded, 1)
        XCTAssertEqual(notifications[2].failed, 2)

        let partialContent = AppNotificationManager.quickActionNotificationContent(
            actionName: "Partial Preset", processedCount: 1, failedCount: 2
        )
        XCTAssertNotEqual(partialContent.title, successContent.title)
        XCTAssertTrue(partialContent.body.contains("1"))
        XCTAssertTrue(partialContent.body.contains("2"))

        // 4. Cancelled path: all cancelled -> must NOT post false "Complete" notification
        let jobC1 = UUID()
        cm.jobStatuses[jobC1] = .waiting
        coordinator.observePresetDispatchCompletion(
            runID: UUID(),
            presetName: "Cancelled Preset",
            jobIDs: [jobC1],
            initialFailedCount: 0,
            conversionManager: cm,
            notifyCompletion: { name, ok, fail in
                notifications.append((name, ok, fail))
            }
        )
        cm.jobStatuses[jobC1] = .cancelled
        XCTAssertEqual(notifications.count, 3, "All-cancelled dispatch must not post a Complete notification")
    }

    // MARK: - Group 1 (AUD-012): ContentView 9-Sheet Consolidation & Mutual Exclusion

    @MainActor
    func testAUD012_ActiveAppSheetRouterCoversAll9SheetsEnforcesMutualExclusionAndPreservesAlerts() throws {
        XCTAssertEqual(ActiveAppSheet.allCases.count, 9)

        let appState = makeIsolatedAppState(label: "SheetRouter")
        let shortcuts = KeyboardShortcutsSheetController()
        let quickQR = QuickQRGeneratorController()
        let duplicateFinder = DuplicateFinderSheetController()
        let folderAnalyzer = FolderSpaceAnalyzerSheetController()
        let reduceFileSize = ReduceFileSizeSheetController()
        let textAndArchive = TextAndArchiveUtilityController()
        let updateCheck = UpdateCheckSheetController()
        let onboarding = OnboardingController()

        let router = ActiveAppSheetRouter()
        router.bind(
            appState: appState,
            shortcutsController: shortcuts,
            quickQRController: quickQR,
            duplicateFinderController: duplicateFinder,
            folderAnalyzerController: folderAnalyzer,
            reduceFileSizeController: reduceFileSize,
            textAndArchiveController: textAndArchive,
            updateCheckController: updateCheck,
            onboardingController: onboarding
        )
        XCTAssertNil(router.activeSheet)

        // Exercise every single one of the 9 sheets and verify strict mutual exclusion on overlapping triggers.
        let triggers: [(ActiveAppSheet, () -> Void, () -> Bool)] = [
            (.mediaViewer, { appState.isMediaViewerPresented = true }, { appState.isMediaViewerPresented }),
            (.keyboardShortcuts, { shortcuts.isPresented = true }, { shortcuts.isPresented }),
            (.quickQR, { quickQR.isPresented = true }, { quickQR.isPresented }),
            (.duplicateFinder, { duplicateFinder.isPresented = true }, { duplicateFinder.isPresented }),
            (.folderAnalyzer, { folderAnalyzer.isPresented = true }, { folderAnalyzer.isPresented }),
            (.reduceFileSize, { reduceFileSize.isPresented = true }, { reduceFileSize.isPresented }),
            (.textAndArchive, { textAndArchive.isPresented = true }, { textAndArchive.isPresented }),
            (.updateCheck, { updateCheck.isPresented = true }, { updateCheck.isPresented }),
            (.onboarding, { onboarding.isPresented = true }, { onboarding.isPresented })
        ]

        for (expectedSheet, trigger, isPresented) in triggers {
            trigger()
            XCTAssertEqual(router.activeSheet, expectedSheet)
            XCTAssertTrue(isPresented())
            // Every OTHER controller must be forced false (zero stuck boolean state).
            let presentedCount = triggers.filter { $0.2() }.count
            XCTAssertEqual(presentedCount, 1, "Only \(expectedSheet.rawValue) may be marked presented")
        }

        // Overlapping trigger: Onboarding -> Media Viewer (Finder Open With) cleanly dismisses Onboarding.
        onboarding.isPresented = true
        XCTAssertEqual(router.activeSheet, .onboarding)
        appState.isMediaViewerPresented = true
        XCTAssertEqual(router.activeSheet, .mediaViewer)
        XCTAssertFalse(onboarding.isPresented)
        XCTAssertTrue(appState.isMediaViewerPresented)

        // Alert/confirmation state non-interference: active error alert & URL confirmation survive sheet transitions.
        let urlCoordinator = URLSchemeHandoffCoordinator()
        appState.showError(title: "Test Error", message: "Alert stays intact")
        urlCoordinator.isConfirmationPresented = true
        router.dismissActiveSheet()
        XCTAssertNil(router.activeSheet)
        XCTAssertFalse(appState.isMediaViewerPresented)
        XCTAssertTrue(appState.showError, "Dismissing active sheet must not clear ContentView error alert")
        XCTAssertTrue(urlCoordinator.isConfirmationPresented, "Dismissing active sheet must not clear URL confirmation alert")

        // Static structure check: ContentView.swift must have strictly 1 .sheet(item:) modifier (zero sibling .sheet(isPresented:)).
        let projectRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let contentViewSource = try String(
            contentsOf: projectRoot.appendingPathComponent("LocalConvert/Features/Home/ContentView.swift"),
            encoding: .utf8
        )
        XCTAssertFalse(contentViewSource.contains(".sheet(isPresented:"), "ContentView must not have competing .sheet(isPresented:) modifiers")
        XCTAssertTrue(contentViewSource.contains(".sheet(\n            item:") || contentViewSource.contains(".sheet(item:"))
    }

    // MARK: - Group 2 (AUD-007): WatchFolderManager Cancellation, Generation-Gated Rescan, Off-MainActor Dry Run & Pipeline Observer

    @MainActor
    func testAUD007_StabilityCancellationGenerationGatedRescanOffMainActorDryRunAndPipelineDeletionObserver() async throws {
        let sandbox = tempDir.appendingPathComponent("AUD007", isDirectory: true)
        let inputDir = sandbox.appendingPathComponent("WatchInput", isDirectory: true)
        try FileManager.default.createDirectory(at: inputDir, withIntermediateDirectories: true)

        let presetStore = PresetStore(fileURL: sandbox.appendingPathComponent("presets.json"))
        let presetManager = PresetManager(store: presetStore)
        let pipelineManager = PipelineManager(fileURL: sandbox.appendingPathComponent("pipelines.json"))
        let customPipeline = AutomationPipeline(
            name: "AUD007 Watch Pipeline",
            steps: [PipelineStep(kind: .stripMetadata)]
        )
        pipelineManager.save(customPipeline)

        let wfStore = WatchFolderStore(fileURL: sandbox.appendingPathComponent("watch-folders.json"))
        let cm = ConversionManager()
        let queue = ConversionQueue(conversionManager: cm)
        let manager = WatchFolderManager(
            store: wfStore,
            presetManager: presetManager,
            pipelineManager: pipelineManager,
            conversionManager: cm,
            conversionQueue: queue
        )
        defer { manager.stopAll() }

        let validPresetID = try XCTUnwrap(presetManager.presets.first?.id)
        let rule = WatchFolderRule(
            name: "AUD007 Rule",
            inputDirectoryPath: inputDir.path,
            presetID: validPresetID,
            pipelineID: customPipeline.id,
            isEnabled: true,
            isPaused: false,
            settleDelaySeconds: 10.0,
            maxStabilityWaitSeconds: 60.0
        )
        let addRes = manager.addRule(rule)
        XCTAssertTrue(addRes.isValid, "Rule should be valid: \(addRes)")

        // 1. Stability polling cancellation propagates directly into cooperative child check
        final class CancelProbe: @unchecked Sendable {
            private let lock = NSLock()
            var started = false
            var observedCancellation = false
            func markStarted() { lock.lock(); started = true; lock.unlock() }
            func markCancelled() { lock.lock(); observedCancellation = true; lock.unlock() }
            var snapshot: (started: Bool, cancelled: Bool) {
                lock.lock(); defer { lock.unlock() }
                return (started, observedCancellation)
            }
        }
        let probe = CancelProbe()
        manager.stabilityCheckHandler = { _, _ in
            probe.markStarted()
            do {
                try await Task.sleep(for: .seconds(30))
                return .ignored(reason: "unreached")
            } catch {
                if Task.isCancelled {
                    probe.markCancelled()
                }
                return .ignored(reason: "cancelled")
            }
        }

        let sampleFile = try makeTinyPNG(named: "sample.png", in: inputDir)
        manager.handleDetectedFiles([sampleFile], for: rule.id)
        for _ in 0..<40 where !probe.snapshot.started {
            try await Task.sleep(for: .milliseconds(25))
        }
        XCTAssertTrue(probe.snapshot.started, "Stability check should start")

        // Pause rule -> must cancel stability task and propagate cancellation directly into wait loop
        manager.setPaused(true, for: rule.id)
        for _ in 0..<40 where !probe.snapshot.cancelled {
            try await Task.sleep(for: .milliseconds(25))
        }
        XCTAssertTrue(probe.snapshot.cancelled, "Cancellation must propagate into stability polling without lingering")
        XCTAssertEqual(manager.activeStabilityTaskCount, 0)

        // 2. Generation-gated performRescan ignores stale warning when rule pauses mid-scan
        manager.stabilityCheckHandler = nil
        manager.setPaused(false, for: rule.id)
        final class RescanGate: @unchecked Sendable {
            private let lock = NSLock()
            private var cont: CheckedContinuation<Void, Never>?
            var started = false
            func markStartedAndWait() async {
                await withCheckedContinuation { c in
                    lock.lock()
                    started = true
                    cont = c
                    lock.unlock()
                }
            }
            func release() {
                lock.lock()
                let c = cont
                cont = nil
                lock.unlock()
                c?.resume()
            }
            var hasStarted: Bool {
                lock.lock(); defer { lock.unlock() }
                return started
            }
        }
        let rescanGate = RescanGate()
        manager.rescanExecutorHandler = { _, _, maxFiles in
            await rescanGate.markStartedAndWait()
            return WatchFolderScanResult(
                urls: [],
                wasTruncated: true,
                maxFiles: maxFiles,
                warningMessage: "Stale warning that must NOT apply to paused rule"
            )
        }
        manager.performRescan(id: rule.id, maxFiles: 10)
        for _ in 0..<40 where !rescanGate.hasStarted {
            try await Task.sleep(for: .milliseconds(25))
        }
        XCTAssertTrue(rescanGate.hasStarted)
        manager.setPaused(true, for: rule.id)
        rescanGate.release()
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertNil(manager.scanWarningsByRuleID[rule.id], "Stale rescan warning must NOT mutate paused/stale rule")
        XCTAssertEqual(manager.activeRescanTaskCount, 0)

        // 3. dryRunPreviewAsync runs off @MainActor and preserves read-only snapshot semantics
        final class ThreadFlag: @unchecked Sendable {
            private let lock = NSLock()
            var wasMainThread: Bool?
            func set(_ v: Bool) { lock.lock(); wasMainThread = v; lock.unlock() }
            func get() -> Bool? { lock.lock(); defer { lock.unlock() }; return wasMainThread }
        }
        let threadFlag = ThreadFlag()
        let preview = await manager.dryRunPreviewAsync(
            for: rule,
            maxFiles: 50,
            onWorkerThreadObserved: { isMain in threadFlag.set(isMain) }
        )
        XCTAssertEqual(threadFlag.get(), false, "dryRunPreviewAsync filesystem scan must execute off @MainActor")
        XCTAssertEqual(preview.ruleID, rule.id)
        XCTAssertEqual(preview.matchingItems.count, 1)
        XCTAssertEqual(preview.matchingItems.first?.sourceFileName, "sample.png")

        // 4. Deleting bound pipeline triggers PipelineManager observer to auto-pause rule with error status
        manager.rescanExecutorHandler = nil
        manager.setPaused(false, for: rule.id)
        XCTAssertFalse(try XCTUnwrap(manager.rules.first { $0.id == rule.id }).isPaused)
        pipelineManager.delete(id: customPipeline.id)
        for _ in 0..<40 {
            if let live = manager.rules.first(where: { $0.id == rule.id }), live.isPaused {
                break
            }
            try await Task.sleep(for: .milliseconds(25))
        }
        let updatedRule = try XCTUnwrap(manager.rules.first { $0.id == rule.id })
        XCTAssertTrue(updatedRule.isPaused, "Deleting a bound pipeline must auto-pause the Watch Folder rule")
        XCTAssertNotNil(updatedRule.lastErrorMessage)
    }

    // MARK: - Group 3 (AUD-010): Per-Class Timeout Policy, Process-Tree Termination & Reaping

    func testAUD010_PerOperationClassTimeoutsProcessTreeReapingAndNoPartialSuccess() async throws {
        // 1. Verify explicit per-operation-class timeout hierarchy (not a single flat timeout).
        XCTAssertLessThan(SubprocessTimeoutPolicy.fastMetadataProbeSeconds, SubprocessTimeoutPolicy.archiveAndDiagnosticSeconds)
        XCTAssertLessThan(SubprocessTimeoutPolicy.archiveAndDiagnosticSeconds, SubprocessTimeoutPolicy.mediaAnalysisSeconds)
        XCTAssertLessThan(SubprocessTimeoutPolicy.mediaAnalysisSeconds, SubprocessTimeoutPolicy.standardMediaConversionSeconds)
        XCTAssertLessThan(SubprocessTimeoutPolicy.standardMediaConversionSeconds, SubprocessTimeoutPolicy.longMediaRemuxSeconds)

        final class PIDHolder: @unchecked Sendable {
            private let lock = NSLock()
            var pid: pid_t?
            func set(_ p: pid_t) { lock.lock(); pid = p; lock.unlock() }
            func get() -> pid_t? { lock.lock(); defer { lock.unlock() }; return pid }
        }

        // 2. Async runner: child emits partial stdout then hangs with a grandchild -> must throw ProcessTimeoutError & reap child.
        let asyncPID = PIDHolder()
        let asyncProc = Process()
        asyncProc.executableURL = URL(fileURLWithPath: "/bin/sh")
        asyncProc.arguments = ["-c", "echo PARTIAL_OUTPUT; sleep 10 & sleep 10"]
        do {
            _ = try await AsyncProcessRunner.run(
                asyncProc,
                timeout: 0.2,
                terminationGraceSeconds: 0.1,
                onLaunch: { asyncPID.set($0) }
            )
            XCTFail("Expected ProcessTimeoutError; partial output must never be returned as success")
        } catch is ProcessTimeoutError {
            // Expected
        }
        let pid1 = try XCTUnwrap(asyncPID.get())
        XCTAssertTrue(Darwin.kill(pid1, 0) != 0 && errno == ESRCH, "Timed-out async child PID \(pid1) must be reaped")

        // 3. Sync runner (used by DiagnosticBundleExporter): enforces timeout, reaps child, rejects partial output.
        let syncPID = PIDHolder()
        let syncProc = Process()
        syncProc.executableURL = URL(fileURLWithPath: "/bin/sh")
        syncProc.arguments = ["-c", "echo PARTIAL_SYNC; sleep 10"]
        do {
            _ = try AsyncProcessRunner.runSync(
                syncProc,
                timeout: 0.2,
                terminationGraceSeconds: 0.1,
                onLaunch: { syncPID.set($0) }
            )
            XCTFail("Expected ProcessTimeoutError from runSync")
        } catch is ProcessTimeoutError {
            // Expected
        }
        let pid2 = try XCTUnwrap(syncPID.get())
        XCTAssertTrue(Darwin.kill(pid2, 0) != 0 && errno == ESRCH, "Timed-out sync child PID \(pid2) must be reaped")
    }

    // MARK: - Group 3 (AUD-011): Mid-Extraction Archive Caps, PTY Limit Error & Control-Char Listing Rejection

    func testAUD011_MidExtractionArchiveByteCapPartialCleanupPTYLimitErrorAndControlCharListing() async throws {
        // 1. Create real ZIP archives with glob-character entries: one exceeding maxUncompressedBytes, one small valid entry.
        let zipURL = tempDir.appendingPathComponent("aud011_glob_big.zip")
        let okZipURL = tempDir.appendingPathComponent("aud011_glob_ok.zip")
        let pyScript = """
        import zipfile
        with zipfile.ZipFile(\(String(reflecting: zipURL.path)), 'w', zipfile.ZIP_DEFLATED) as z:
            z.writestr('sub/big[1].txt', b'A' * 65536)
        with zipfile.ZipFile(\(String(reflecting: okZipURL.path)), 'w', zipfile.ZIP_DEFLATED) as z:
            z.writestr('sub/ok[1].txt', b'hello-glob-safe')
        """
        let makeZip = Process()
        makeZip.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        makeZip.arguments = ["-c", pyScript]
        let makeZipOut = try await AsyncProcessRunner.run(makeZip, timeout: 10.0)
        XCTAssertEqual(makeZipOut.terminationStatus, 0)

        let extractDir = tempDir.appendingPathComponent("aud011_extract", isDirectory: true)
        try FileManager.default.createDirectory(at: extractDir, withIntermediateDirectories: true)

        // Mid-extraction byte cap must abort and clean up partial files (zero files left in extractDir).
        do {
            _ = try await ArchiveInspectorEngine.extractEntry(
                "sub/big[1].txt",
                from: zipURL,
                to: extractDir,
                maxUncompressedBytes: 8_192
            )
            XCTFail("Expected oversized glob entry extraction to abort mid-stream")
        } catch let err as ConversionError {
            guard case .invalidInput = err else {
                return XCTFail("Expected ConversionError.invalidInput, got \(err)")
            }
        }
        let leftover = try FileManager.default.contentsOfDirectory(at: extractDir, includingPropertiesForKeys: nil)
        XCTAssertTrue(leftover.isEmpty, "Failed mid-stream extraction must leave ZERO partial files behind")

        // Small glob-character entry under limit succeeds cleanly.
        let extractedOK = try await ArchiveInspectorEngine.extractEntry(
            "sub/ok[1].txt",
            from: okZipURL,
            to: extractDir,
            maxUncompressedBytes: 8_192
        )
        XCTAssertEqual(try String(contentsOf: extractedOK, encoding: .utf8), "hello-glob-safe")

        // 2. PTY output buffer cap returns explicit ProcessOutputLimitExceededError (never truncated success).
        do {
            _ = try await ArchiveInspectorEngine.runInteractiveScriptProcess(
                executable: "/usr/bin/python3",
                arguments: ["-c", "import sys; sys.stdout.write('X' * 16384); sys.stdout.flush()"],
                passphrase: "",
                confirmPassphrase: false,
                maxOutputBytes: 2_048
            )
            XCTFail("Expected PTY output cap to throw ProcessOutputLimitExceededError")
        } catch let limitErr as ProcessOutputLimitExceededError {
            XCTAssertEqual(limitErr.stream, "pty")
            XCTAssertEqual(limitErr.limitBytes, 2_048)
        }

        // 3. ArchiveConversionEngine.validateBsdtarListingOutput rejects embedded newlines & control chars, preserves multi-space names.
        let validMultiSpaceListing = "-rw-r--r--  0 501    20        128 Jan  1 12:00 docs/my   spaced   name.txt\n"
        let validBytes = try ArchiveConversionEngine.validateBsdtarListingOutput(
            validMultiSpaceListing,
            maxArchiveEntries: 100,
            maxUncompressedBytes: 1024
        )
        XCTAssertEqual(validBytes, 128)

        let embeddedNewlineListing = "-rw-r--r--  0 501    20         10 Jan  1 12:00 good.txt\n../escape.txt\n"
        XCTAssertThrowsError(
            try ArchiveConversionEngine.validateBsdtarListingOutput(
                embeddedNewlineListing,
                maxArchiveEntries: 100,
                maxUncompressedBytes: 1024
            )
        )

        let controlCharListing = "-rw-r--r--  0 501    20         10 Jan  1 12:00 bad\u{0007}name.txt\n"
        XCTAssertThrowsError(
            try ArchiveConversionEngine.validateBsdtarListingOutput(
                controlCharListing,
                maxArchiveEntries: 100,
                maxUncompressedBytes: 1024
            )
        )
    }

    // MARK: - Group 4 (AUD-017): Privacy, Workflow Sanitization & Redirect-Aware GitHub Host Pinning

    private final class RedirectMockURLProtocol: URLProtocol, @unchecked Sendable {
        struct MockState: Sendable {
            var requestedHosts: [String] = []
            var redirectMap: [String: String] = [:]
            var responseBodies: [String: Data] = [:]
        }

        static let stateLock = OSAllocatedUnfairLock<MockState>(initialState: MockState())

        static func reset(redirectMap: [String: String], responseBodies: [String: Data]) {
            stateLock.withLock { state in
                state.requestedHosts = []
                state.redirectMap = redirectMap
                state.responseBodies = responseBodies
            }
        }

        static var requestedHosts: [String] {
            stateLock.withLock { $0.requestedHosts }
        }

        override class func canInit(with request: URLRequest) -> Bool { true }
        override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

        override func startLoading() {
            guard let url = request.url else {
                client?.urlProtocol(self, didFailWithError: URLError(.badURL))
                return
            }
            let urlString = url.absoluteString
            let host = url.host?.lowercased() ?? ""

            let action: (redirectTarget: String?, body: Data?) = Self.stateLock.withLock { state in
                state.requestedHosts.append(host)
                return (state.redirectMap[urlString], state.responseBodies[urlString])
            }

            if let target = action.redirectTarget, let targetURL = URL(string: target) {
                let redirectResponse = HTTPURLResponse(
                    url: url,
                    statusCode: 302,
                    httpVersion: "HTTP/1.1",
                    headerFields: ["Location": target]
                )!
                client?.urlProtocol(
                    self,
                    wasRedirectedTo: URLRequest(url: targetURL),
                    redirectResponse: redirectResponse
                )
                return
            }

            let body = action.body ?? Data("{}".utf8)
            let okResponse = HTTPURLResponse(
                url: url,
                statusCode: 200,
                httpVersion: "HTTP/1.1",
                headerFields: ["Content-Type": "application/json"]
            )!
            client?.urlProtocol(self, didReceive: okResponse, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: body)
            client?.urlProtocolDidFinishLoading(self)
        }

        override func stopLoading() {}
    }

    @MainActor
    func testAUD017LegacyExportBundleRedactionInjectedHistoryAndWorkflowSanitizer() async throws {
        // 1. Legacy exportBundle sanitizes sensitive log filenames, scrubs /Volumes, /tmp, file://, email, and tokens.
        let logsDir = tempDir.appendingPathComponent("aud017-logs", isDirectory: true)
        let outputsDir = tempDir.appendingPathComponent("aud017-outputs", isDirectory: true)
        try FileManager.default.createDirectory(at: logsDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: outputsDir, withIntermediateDirectories: true)

        let sensitiveLogURL = logsDir.appendingPathComponent("alice-alice@example.com-secret.log")
        let sensitiveBody = """
        [INFO] User /Users/alice/Documents/tax.pdf mounted at /Volumes/ClientDrive/contract.docx
        [INFO] Staging /private/var/folders/xx/temp.bin and /tmp/scratch/foo.png
        [INFO] Link file:///Users/alice/Desktop/private.txt email=alice@example.com Bearer superSecretToken12345
        """
        try sensitiveBody.write(to: sensitiveLogURL, atomically: true, encoding: .utf8)

        let exporter = DiagnosticBundleExporter(
            logsDirectoryOverride: logsDir,
            stagingParentDirectory: tempDir,
            currentUsernameOverride: "alice"
        )
        let bundleDest = outputsDir.appendingPathComponent("aud017-legacy.zip")
        let result = try exporter.exportBundle(
            to: bundleDest,
            policy: .createUnique,
            additionalLogContents: "External /Volumes/SecretDisk/a.mov and /tmp/leak/b.txt"
        )

        // Sensitive filename containing username/email must be pseudonymized (never emitted raw).
        XCTAssertFalse(result.includedFiles.contains { $0.contains("alice") || $0.contains("example.com") })
        XCTAssertTrue(result.includedFiles.contains { $0.hasPrefix("logs-redacted-") })

        // Extract and verify zero PII/paths/tokens remain in exported bundle.
        let verifyDir = tempDir.appendingPathComponent("aud017-verify", isDirectory: true)
        try FileManager.default.createDirectory(at: verifyDir, withIntermediateDirectories: true)
        let extractProc = Process()
        extractProc.executableURL = URL(fileURLWithPath: "/usr/bin/bsdtar")
        extractProc.arguments = ["-xf", result.outputURL.path, "-C", verifyDir.path]
        let extractRes = try await AsyncProcessRunner.run(extractProc, timeout: 15)
        XCTAssertEqual(extractRes.terminationStatus, 0)
        let bundleRoot = verifyDir.appendingPathComponent("LocalConvert-Diagnostics", isDirectory: true)
        let extractedFiles = try FileManager.default.contentsOfDirectory(at: bundleRoot, includingPropertiesForKeys: nil)
        for file in extractedFiles {
            let content = try String(contentsOf: file, encoding: .utf8)
            XCTAssertFalse(content.contains("alice@example.com"), "Email leaked in \(file.lastPathComponent)")
            XCTAssertFalse(content.contains("superSecretToken12345"), "Bearer token leaked in \(file.lastPathComponent)")
            XCTAssertFalse(content.contains("/Volumes/ClientDrive"), "/Volumes path leaked in \(file.lastPathComponent)")
            XCTAssertFalse(content.contains("/Volumes/SecretDisk"), "/Volumes path leaked in \(file.lastPathComponent)")
            XCTAssertFalse(content.contains("/tmp/scratch"), "/tmp path leaked in \(file.lastPathComponent)")
            XCTAssertFalse(content.contains("/private/var/folders"), "/private path leaked in \(file.lastPathComponent)")
            XCTAssertFalse(content.contains("file:///Users"), "file:// URL leaked in \(file.lastPathComponent)")
        }

        // 2. exportQueueBundle uses injected appState.historyManager (NOT HistoryManager.shared).
        let isolatedHistoryURL = tempDir.appendingPathComponent("aud017-isolated-history.json")
        let isolatedHistory = HistoryManager(fileURL: isolatedHistoryURL)
        isolatedHistory.addEntry(
            ConversionHistoryItem(
                inputFilename: "isolated_only_entry.png",
                inputFormatName: "PNG",
                outputFilename: "isolated_only_entry.webp",
                outputFormatName: "WebP",
                status: .completed,
                inputSizeBytes: 512,
                outputSizeBytes: 256,
                presetName: "AUD017_ISOLATED_MARKER",
                duration: 0.2,
                source: .manual
            )
        )
        let artifacts = RecoveryArtifactManager(baseDirectoryURL: tempDir.appendingPathComponent("aud017-artifacts", isDirectory: true))
        let undo = UndoRedoCoordinator(
            journalDirectoryURL: tempDir.appendingPathComponent("aud017-undo", isDirectory: true),
            artifactManager: artifacts
        )
        let appState = AppState(
            undoCoordinator: undo,
            watchFolderStoreURL: tempDir.appendingPathComponent("aud017-wf.json"),
            historyManager: isolatedHistory,
            uitestingOutputDirectory: outputsDir
        )
        let queueZip = outputsDir.appendingPathComponent("aud017-queue.zip")
        let queueResult = try await DiagnosticBundleExportCoordinator.exportQueueBundle(to: queueZip, appState: appState)
        let queueVerifyDir = tempDir.appendingPathComponent("aud017-queue-verify", isDirectory: true)
        try FileManager.default.createDirectory(at: queueVerifyDir, withIntermediateDirectories: true)
        let queueExtractProc = Process()
        queueExtractProc.executableURL = URL(fileURLWithPath: "/usr/bin/bsdtar")
        queueExtractProc.arguments = ["-xf", queueResult.outputURL.path, "-C", queueVerifyDir.path]
        let queueExtractRes = try await AsyncProcessRunner.run(queueExtractProc, timeout: 15)
        XCTAssertEqual(queueExtractRes.terminationStatus, 0)
        let queueSnapshotText = try String(
            contentsOf: queueVerifyDir
                .appendingPathComponent("LocalConvert-Diagnostics", isDirectory: true)
                .appendingPathComponent("queue-snapshot.json"),
            encoding: .utf8
        )
        XCTAssertTrue(queueSnapshotText.contains("AUD017_ISOLATED_MARKER"), "exportQueueBundle must read injected appState.historyManager")

        // 3. WorkflowBundleSanitizer scrubs /Volumes/, /private/, /tmp/, file://, and pipeline step options.
        var step = PipelineStep(kind: .renameOutput, filenameTemplate: "{name}_/Volumes/Backup/raw")
        step.audioExtractFormatRaw = "/private/tmp/leak.m4a"
        let dirtyPipeline = AutomationPipeline(
            name: "Export /tmp/staging/job",
            description: "Source file:///Users/alice/Videos/clip.mov and /Volumes/NAS/archive",
            steps: [step]
        )
        var dirtyPreset = SavedPreset(
            name: "PresetWithPaths",
            description: "From /private/var/tmp/source and /Volumes/USB/a.png",
            targetFormat: .png,
            options: ConversionOptions.default
        )
        dirtyPreset.options.customOptions["note_path"] = "file:///tmp/secret/file.txt"
        dirtyPreset.options.customOptions["safe_flag"] = "true"

        let envelope = WorkflowBundleSanitizer.sanitizeForExport(
            presets: [dirtyPreset],
            pipelines: [dirtyPipeline],
            watchFolderRules: [],
            batchRenamePresets: []
        )
        let sanitizedPipeline = try XCTUnwrap(envelope.pipelines.first)
        XCTAssertFalse(sanitizedPipeline.name.contains("/tmp/"))
        XCTAssertFalse(sanitizedPipeline.description.contains("file://"))
        XCTAssertFalse(sanitizedPipeline.description.contains("/Volumes/"))
        XCTAssertFalse(sanitizedPipeline.steps[0].filenameTemplate.contains("/Volumes/"))
        XCTAssertEqual(sanitizedPipeline.steps[0].audioExtractFormatRaw, VideoToolboxAudioExportFormat.m4a.rawValue)

        let sanitizedPreset = try XCTUnwrap(envelope.presets.first)
        XCTAssertNil(sanitizedPreset.options.customOptions["note_path"])
        XCTAssertEqual(sanitizedPreset.options.customOptions["safe_flag"], "true")
        XCTAssertFalse(sanitizedPreset.description?.contains("/private/") ?? true)
        XCTAssertFalse(sanitizedPreset.description?.contains("/Volumes/") ?? true)
    }

    @MainActor
    func testAUD017GitHubUpdateRedirectAwareHostPinning() async throws {
        // 1. Policy distinguishes API, browser page, and asset redirect hosts and rejects lookalikes/HTTP/userinfo/ports.
        XCTAssertNoThrow(try GitHubUpdateHostPolicy.validateURL(
            URL(string: "https://api.github.com/repos/RighteousLife/LocalConvert/releases/latest")!,
            role: .releaseMetadataAPI
        ))
        XCTAssertNoThrow(try GitHubUpdateHostPolicy.validateURL(
            URL(string: "https://github.com/RighteousLife/LocalConvert/releases/tag/v2.4.0")!,
            role: .browserReleasePage
        ))
        XCTAssertNoThrow(try GitHubUpdateHostPolicy.validateURL(
            URL(string: "https://objects.githubusercontent.com/github-production-release-asset/foo.dmg")!,
            role: .releaseAssetDownload
        ))

        let rejectedCases: [(String, GitHubUpdateHostPolicy.EndpointRole)] = [
            ("http://api.github.com/repos/RighteousLife/LocalConvert/releases/latest", .releaseMetadataAPI),
            ("https://github.com/repos/RighteousLife/LocalConvert/releases/latest", .releaseMetadataAPI),
            ("https://api.github.com.evil.com/releases/latest", .releaseMetadataAPI),
            ("https://user@api.github.com/releases/latest", .releaseMetadataAPI),
            ("https://api.github.com:8443/releases/latest", .releaseMetadataAPI),
            ("https://evil.example.com/RighteousLife/LocalConvert/releases/tag/v2.4.0", .browserReleasePage),
            ("https://api.github.com/RighteousLife/LocalConvert/releases/tag/v2.4.0", .browserReleasePage),
            ("http://github.com/RighteousLife/LocalConvert/releases/tag/v2.4.0", .browserReleasePage)
        ]
        for (raw, role) in rejectedCases {
            XCTAssertThrowsError(
                try GitHubUpdateHostPolicy.validateURL(URL(string: raw)!, role: role),
                "Expected policy rejection for \(raw)"
            )
        }

        // 2. Real URLSession + PinnedGitHubRedirectDelegate integration tests via custom URLProtocol.
        let validJSON = """
        {
          "tag_name": "v2.5.0",
          "name": "LocalConvert 2.5.0",
          "html_url": "https://github.com/RighteousLife/LocalConvert/releases/tag/v2.5.0"
        }
        """.data(using: .utf8)!

        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [RedirectMockURLProtocol.self]

        // 2a. Legitimate redirect within api.github.com succeeds.
        let initialAPI = "https://api.github.com/repos/RighteousLife/LocalConvert/releases/latest"
        let redirectedAPI = "https://api.github.com/repositories/123456/releases/latest"
        RedirectMockURLProtocol.reset(
            redirectMap: [initialAPI: redirectedAPI],
            responseBodies: [redirectedAPI: validJSON]
        )
        let appChecker = AppUpdateChecker(
            transport: AppUpdateCheckURLSessionTransport(version: "2.4.0", sessionConfiguration: config),
            currentVersionProvider: { "2.4.0" }
        )
        let okResult = try await appChecker.checkForUpdates()
        XCTAssertTrue(okResult.isUpdateAvailable)
        XCTAssertEqual(okResult.latestVersion, "2.5.0")

        // 2b. Malicious redirect to evil.example.com fails closed and NEVER contacts evil.example.com.
        let evilTarget = "https://evil.example.com/fake-release.json"
        RedirectMockURLProtocol.reset(
            redirectMap: [initialAPI: evilTarget],
            responseBodies: [evilTarget: validJSON]
        )
        let blockedChecker = AppUpdateChecker(
            transport: AppUpdateCheckURLSessionTransport(version: "2.4.0", sessionConfiguration: config),
            currentVersionProvider: { "2.4.0" }
        )
        do {
            _ = try await blockedChecker.checkForUpdates()
            XCTFail("Expected unexpected redirect host to fail closed")
        } catch let err as UpdateCheckError {
            XCTAssertEqual(err, .insecureReleaseURL(evilTarget))
        }
        XCTAssertFalse(
            RedirectMockURLProtocol.requestedHosts.contains("evil.example.com"),
            "PinnedGitHubRedirectDelegate must block redirect before contacting unexpected host"
        )

        // 2c. Downgrade redirect to http://api.github.com fails closed in UpdateCheckService too.
        let httpDowngrade = "http://api.github.com/repositories/123456/releases/latest"
        RedirectMockURLProtocol.reset(
            redirectMap: [initialAPI: httpDowngrade],
            responseBodies: [httpDowngrade: validJSON]
        )
        let updateService = UpdateCheckService(
            transport: URLSessionUpdateCheckTransport(sessionConfiguration: config),
            currentVersionProvider: { "2.4.0" }
        )
        do {
            _ = try await updateService.checkForUpdates()
            XCTFail("Expected HTTP downgrade redirect to fail closed")
        } catch let err as UpdateCheckError {
            XCTAssertEqual(err, .insecureReleaseURL(httpDowngrade))
        }

        // 2d. Malicious html_url host in JSON payload rejected by BOTH AppUpdateChecker and UpdateCheckService.
        let badHTMLJSON = """
        {
          "tag_name": "v2.5.0",
          "html_url": "https://evil.example.com/RighteousLife/LocalConvert/releases/tag/v2.5.0"
        }
        """.data(using: .utf8)!
        RedirectMockURLProtocol.reset(
            redirectMap: [:],
            responseBodies: [initialAPI: badHTMLJSON]
        )
        do {
            _ = try await appChecker.checkForUpdates()
            XCTFail("AppUpdateChecker must reject non-github.com html_url")
        } catch let err as UpdateCheckError {
            XCTAssertEqual(err, .insecureReleaseURL("https://evil.example.com/RighteousLife/LocalConvert/releases/tag/v2.5.0"))
        }
        do {
            _ = try await updateService.checkForUpdates()
            XCTFail("UpdateCheckService must reject non-github.com html_url")
        } catch let err as UpdateCheckError {
            XCTAssertEqual(err, .insecureReleaseURL("https://evil.example.com/RighteousLife/LocalConvert/releases/tag/v2.5.0"))
        }
    }

    // MARK: - Group 4 (AUD-019): Failure-Safe Corrupt-File Quarantine & Stale-Bookmark Parity

    @MainActor
    func testAUD019CorruptStoreQuarantineCollisionsPermissionsAndOriginalPreservation() async throws {
        let fm = FileManager.default
        let dir = tempDir.appendingPathComponent("aud019-quarantine", isDirectory: true)
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)

        // 1. Collision handling + POSIX 0o600 permission preservation + fallback when atomic move fails.
        let existingCollision = dir.appendingPathComponent("sample.corrupted.20261222-000000.json")
        try Data("prior-backup".utf8).write(to: existingCollision)

        let corruptFile = dir.appendingPathComponent("sample.json")
        let corruptPayload = Data("{not-valid-json".utf8)
        try corruptPayload.write(to: corruptFile)
        try fm.setAttributes([.posixPermissions: NSNumber(value: 0o600)], ofItemAtPath: corruptFile.path)

        let fallbackRes = CorruptStoreQuarantine.quarantine(
            fileURL: corruptFile,
            fileManager: fm,
            timestampProvider: { "20261222-000000" },
            simulateAtomicMoveFailure: true
        )
        guard case .quarantined(let backupURL) = fallbackRes else {
            return XCTFail("Expected successful fallback quarantine, got \(fallbackRes)")
        }
        XCTAssertNotEqual(backupURL, existingCollision, "Collision-safe naming must not overwrite pre-existing quarantine file")
        XCTAssertTrue(backupURL.lastPathComponent.hasPrefix("sample.corrupted.20261222-000000."))
        XCTAssertEqual(try Data(contentsOf: backupURL), corruptPayload)
        XCTAssertFalse(fm.fileExists(atPath: corruptFile.path))
        let backupPerms = (try fm.attributesOfItem(atPath: backupURL.path)[.posixPermissions] as? NSNumber)?.intValue
        XCTAssertEqual(backupPerms, 0o600, "Quarantined copy must preserve original POSIX permissions")

        // 2. CoreMLUpscaleModelManager: successful quarantine -> clean re-init; unwritable dir -> original preserved.
        let coreMLDir = dir.appendingPathComponent("coreml-ok", isDirectory: true)
        try fm.createDirectory(at: coreMLDir, withIntermediateDirectories: true)
        let coreMLManifest = coreMLDir.appendingPathComponent("models-manifest.json")
        try corruptPayload.write(to: coreMLManifest)

        let coreMLManager = CoreMLUpscaleModelManager(modelsDirectory: coreMLDir)
        XCTAssertTrue(coreMLManager.installedModels.isEmpty)
        XCTAssertNotNil(coreMLManager.lastQuarantinedBackupURL)
        XCTAssertNotNil(coreMLManager.lastPersistenceError)
        XCTAssertEqual(try Data(contentsOf: try XCTUnwrap(coreMLManager.lastQuarantinedBackupURL)), corruptPayload)
        XCTAssertEqual(try String(contentsOf: coreMLManifest, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines), "[\n\n]")

        // Unwritable CoreML directory -> original corrupt file strictly preserved untouched.
        let coreMLLockedDir = dir.appendingPathComponent("coreml-locked", isDirectory: true)
        try fm.createDirectory(at: coreMLLockedDir, withIntermediateDirectories: true)
        let coreMLLockedManifest = coreMLLockedDir.appendingPathComponent("models-manifest.json")
        try corruptPayload.write(to: coreMLLockedManifest)
        try fm.setAttributes([.posixPermissions: NSNumber(value: 0o555)], ofItemAtPath: coreMLLockedDir.path)
        defer { try? fm.setAttributes([.posixPermissions: NSNumber(value: 0o755)], ofItemAtPath: coreMLLockedDir.path) }

        let lockedCoreMLManager = CoreMLUpscaleModelManager(modelsDirectory: coreMLLockedDir)
        XCTAssertNil(lockedCoreMLManager.lastQuarantinedBackupURL)
        XCTAssertNotNil(lockedCoreMLManager.lastPersistenceError)
        XCTAssertEqual(try Data(contentsOf: coreMLLockedManifest), corruptPayload, "Original corrupt manifest MUST be preserved when quarantine fails")

        // 3. AudioEffectPresetStore: quarantine + clean re-init AND unwritable dir preservation.
        let audioDir = dir.appendingPathComponent("audio-ok", isDirectory: true)
        try fm.createDirectory(at: audioDir, withIntermediateDirectories: true)
        let audioFile = audioDir.appendingPathComponent("audio-presets.json")
        try corruptPayload.write(to: audioFile)

        let audioStore = AudioEffectPresetStore(storageURL: audioFile)
        XCTAssertEqual(audioStore.presets.count, AudioEffectPresetStore.factoryPresets.count)
        XCTAssertNotNil(audioStore.lastQuarantinedBackupURL)
        XCTAssertEqual(try Data(contentsOf: try XCTUnwrap(audioStore.lastQuarantinedBackupURL)), corruptPayload)

        let audioLockedDir = dir.appendingPathComponent("audio-locked", isDirectory: true)
        try fm.createDirectory(at: audioLockedDir, withIntermediateDirectories: true)
        let audioLockedFile = audioLockedDir.appendingPathComponent("audio-presets.json")
        try corruptPayload.write(to: audioLockedFile)
        try fm.setAttributes([.posixPermissions: NSNumber(value: 0o555)], ofItemAtPath: audioLockedDir.path)
        defer { try? fm.setAttributes([.posixPermissions: NSNumber(value: 0o755)], ofItemAtPath: audioLockedDir.path) }

        let lockedAudioStore = AudioEffectPresetStore(storageURL: audioLockedFile)
        XCTAssertNil(lockedAudioStore.lastQuarantinedBackupURL)
        XCTAssertNotNil(lockedAudioStore.lastPersistenceError)
        XCTAssertEqual(try Data(contentsOf: audioLockedFile), corruptPayload)

        // 4. PlaybackStatePersistence: quarantine corrupt state AND preserve when directory locked.
        let pbDir = dir.appendingPathComponent("pb-ok", isDirectory: true)
        try fm.createDirectory(at: pbDir, withIntermediateDirectories: true)
        let pbFile = pbDir.appendingPathComponent("player-session.json")
        try corruptPayload.write(to: pbFile)

        let pbPersistence = PlaybackStatePersistence(stateFileURL: pbFile)
        let restored = await pbPersistence.loadRestoredState()
        XCTAssertNil(restored)
        let pbBackup = await pbPersistence.lastQuarantinedBackupURL
        XCTAssertNotNil(pbBackup)
        XCTAssertEqual(try Data(contentsOf: try XCTUnwrap(pbBackup)), corruptPayload)
        XCTAssertFalse(fm.fileExists(atPath: pbFile.path))

        // 5. ImagePresetCatalog: opt-in quarantine on corrupt .lcimg preserves bytes in backup and throws clean invalidInput.
        let lcimgDir = dir.appendingPathComponent("lcimg-ok", isDirectory: true)
        try fm.createDirectory(at: lcimgDir, withIntermediateDirectories: true)
        let corruptProject = lcimgDir.appendingPathComponent("broken.lcimg")
        try corruptPayload.write(to: corruptProject)
        XCTAssertThrowsError(try ImagePresetCatalog.loadProject(from: corruptProject, quarantineOnCorruption: true))
        XCTAssertFalse(fm.fileExists(atPath: corruptProject.path))
        let lcimgFiles = try fm.contentsOfDirectory(at: lcimgDir, includingPropertiesForKeys: nil)
        XCTAssertEqual(lcimgFiles.count, 1)
        XCTAssertTrue(lcimgFiles[0].lastPathComponent.contains(".corrupted."))
        XCTAssertEqual(try Data(contentsOf: lcimgFiles[0]), corruptPayload)

        // 6. WatchFolderManager stale input-bookmark refresh failure surfaces error & stops monitoring (matching output bookmark).
        let watchedDir = dir.appendingPathComponent("watched-stale", isDirectory: true)
        try fm.createDirectory(at: watchedDir, withIntermediateDirectories: true)
        let presetStore = PresetStore(fileURL: tempDir.appendingPathComponent("aud019-presets.json"))
        let presetManager = PresetManager(store: presetStore)
        let pipelineManager = PipelineManager(fileURL: tempDir.appendingPathComponent("aud019-pipelines.json"))
        let conversionManager = ConversionManager()
        let conversionQueue = ConversionQueue(conversionManager: conversionManager)
        let wfStore = WatchFolderStore(fileURL: tempDir.appendingPathComponent("aud019-wf.json"))
        let targetPreset = try XCTUnwrap(presetManager.presets.first)
        var rule = WatchFolderRule(
            name: "Stale Input Test",
            inputDirectoryPath: watchedDir.path,
            inputBookmarkData: Data("stale-bookmark-placeholder".utf8),
            presetID: targetPreset.id,
            isEnabled: true
        )
        rule.isPaused = false
        wfStore.update { snap in
            snap.rules.append(rule)
        }

        let wfManager = WatchFolderManager(
            store: wfStore,
            presetManager: presetManager,
            pipelineManager: pipelineManager,
            conversionManager: conversionManager,
            conversionQueue: conversionQueue
        )
        wfManager.bookmarkResolver = { _ in (url: watchedDir, isStale: true) }
        wfManager.bookmarkCreator = { _ in nil }

        let started = wfManager.startMonitoring(ruleID: rule.id)
        XCTAssertFalse(started, "Failed stale input bookmark refresh must stop monitoring and return false")
        let updatedRule = try XCTUnwrap(wfManager.rules.first(where: { $0.id == rule.id }))
        if case .error(let msg) = updatedRule.lastStatus {
            XCTAssertTrue(msg.contains("Could not refresh security-scoped access"))
        } else {
            XCTFail("Expected rule lastStatus .error after failed stale input bookmark refresh, got \(updatedRule.lastStatus)")
        }
        XCTAssertNotNil(updatedRule.lastErrorMessage)
    }

    // MARK: - Group 5 (AUD-013, AUD-014, AUD-021): Shortcuts, Narrow-Window Ergonomics & Accessibility

    @MainActor
    func testAUD013ShortcutResponderGuardsAndCollisionFreeMuteKey() throws {
        // 1. Mute shortcut remapped off macOS system Minimize (⌘M) to collision-free ⌥⌘M.
        XCTAssertEqual(MediaShortcutGuard.videoMuteKeyEquivalent, "m")
        XCTAssertEqual(MediaShortcutGuard.videoMuteModifiers, [.command, .option])

        // 2. VideoViewerTransportAction resolves bare j/k/l/i/o/Space ONLY when no text responder or modal is active.
        let expectedVideoKeys: [(UInt16, String?, VideoViewerTransportAction)] = [
            (38, "j", .shuttleBack),
            (40, "k", .pause),
            (37, "l", .shuttleForward),
            (34, "i", .setIn),
            (31, "o", .setOut),
            (49, " ", .togglePlayPause)
        ]
        for (keyCode, chars, expected) in expectedVideoKeys {
            XCTAssertEqual(
                VideoViewerTransportAction.resolve(
                    keyCode: keyCode,
                    charactersIgnoringModifiers: chars,
                    modifierFlags: [],
                    isTextInputActive: false,
                    isModalPresented: false
                ),
                expected
            )
            XCTAssertNil(
                VideoViewerTransportAction.resolve(
                    keyCode: keyCode,
                    charactersIgnoringModifiers: chars,
                    modifierFlags: [],
                    isTextInputActive: true,
                    isModalPresented: false
                ),
                "Bare transport key must not hijack active text input"
            )
            XCTAssertNil(
                VideoViewerTransportAction.resolve(
                    keyCode: keyCode,
                    charactersIgnoringModifiers: chars,
                    modifierFlags: [],
                    isTextInputActive: false,
                    isModalPresented: true
                ),
                "Bare transport key must not fire while a modal sheet is presented"
            )
            XCTAssertNil(
                VideoViewerTransportAction.resolve(
                    keyCode: keyCode,
                    charactersIgnoringModifiers: chars,
                    modifierFlags: .command,
                    isTextInputActive: false,
                    isModalPresented: false
                ),
                "Modified key combo must not trigger bare transport action"
            )
        }

        // 3. PhotoViewerNavigationAction resolves 0 / ← / → ONLY when no text responder or modal is active.
        let expectedPhotoKeys: [(UInt16, String?, PhotoViewerNavigationAction)] = [
            (29, "0", .resetZoom),
            (123, nil, .previousSibling),
            (124, nil, .nextSibling)
        ]
        for (keyCode, chars, expected) in expectedPhotoKeys {
            XCTAssertEqual(
                PhotoViewerNavigationAction.resolve(
                    keyCode: keyCode,
                    charactersIgnoringModifiers: chars,
                    modifierFlags: [],
                    isTextInputActive: false,
                    isModalPresented: false
                ),
                expected
            )
            XCTAssertNil(
                PhotoViewerNavigationAction.resolve(
                    keyCode: keyCode,
                    charactersIgnoringModifiers: chars,
                    modifierFlags: [],
                    isTextInputActive: true,
                    isModalPresented: false
                )
            )
            XCTAssertNil(
                PhotoViewerNavigationAction.resolve(
                    keyCode: keyCode,
                    charactersIgnoringModifiers: chars,
                    modifierFlags: [],
                    isTextInputActive: false,
                    isModalPresented: true
                )
            )
        }

        // 4. AudioTrackListSidebarView ⌘A guard defers to native text Select All whenever text input is active.
        XCTAssertFalse(MediaShortcutGuard.shouldDispatchTrackListSelectAll(isTextInputActive: true, hasTracks: true))
        XCTAssertFalse(MediaShortcutGuard.shouldDispatchTrackListSelectAll(isTextInputActive: false, hasTracks: false))
        XCTAssertTrue(MediaShortcutGuard.shouldDispatchTrackListSelectAll(isTextInputActive: false, hasTracks: true))

        // 5. Source-level collision regression assertions.
        let repoRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let sidebarSrc = try String(
            contentsOf: repoRoot.appendingPathComponent("LocalConvert/Features/Metadata/AudioTrackListSidebarView.swift"),
            encoding: .utf8
        )
        XCTAssertFalse(
            sidebarSrc.contains(#".keyboardShortcut("a", modifiers: .command)"#),
            "AudioTrackListSidebarView must not register unguarded/duplicate ⌘A SwiftUI shortcuts"
        )

        let videoSrc = try String(
            contentsOf: repoRoot.appendingPathComponent("LocalConvert/Features/MediaViewer/VideoViewerEditorView.swift"),
            encoding: .utf8
        )
        XCTAssertFalse(
            videoSrc.contains(#".keyboardShortcut("m", modifiers: .command)"#),
            "VideoViewerEditorView must not collide with macOS system Minimize ⌘M"
        )
        XCTAssertTrue(videoSrc.contains(#".keyboardShortcut("m", modifiers: [.command, .option])"#))
        XCTAssertFalse(
            videoSrc.contains("modifiers: []"),
            "VideoViewerEditorView must not register unguarded bare-key SwiftUI .keyboardShortcut modifiers"
        )

        let photoSrc = try String(
            contentsOf: repoRoot.appendingPathComponent("LocalConvert/Features/MediaViewer/PhotoViewerEditorView.swift"),
            encoding: .utf8
        )
        XCTAssertFalse(
            photoSrc.contains("modifiers: []"),
            "PhotoViewerEditorView must not register unguarded bare-key SwiftUI .keyboardShortcut modifiers"
        )
    }

    func testAUD014AndAUD021LayoutErgonomicsButtonSemanticsAndLocalizationParity() throws {
        let repoRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()

        // 1. AUD-014: AudioEditorExportSheet wraps form body in ScrollView & relaxed sheet minimums fit 820x580.
        let exportSheetSrc = try String(
            contentsOf: repoRoot.appendingPathComponent("LocalConvert/Features/AudioEditor/AudioEditorExportSheet.swift"),
            encoding: .utf8
        )
        XCTAssertTrue(exportSheetSrc.contains("ScrollView {"))

        let relaxedSheetChecks: [(String, String)] = [
            ("LocalConvert/Features/MediaViewer/VideoViewerEditorView.swift", "minWidth: 580"),
            ("LocalConvert/Features/Metadata/AudioAlbumMetadataStudioView.swift", "minWidth: 560"),
            ("LocalConvert/Features/Conversion/VideoTrimSheetView.swift", "minWidth: 560"),
            ("LocalConvert/Features/Conversion/BatchRenamerSheetView.swift", "minWidth: 560"),
            ("LocalConvert/Features/Conversion/QuickLookAndCompareView.swift", "minWidth: 560"),
            ("LocalConvert/Features/Home/SupportedFormatsView.swift", "minWidth: 540"),
            ("LocalConvert/Features/PDFToolbox/PDFCompressOptionsView.swift", "minWidth: 180, idealWidth: 280"),
            ("LocalConvert/Features/PDFToolbox/PDFPageStudioView.swift", "minWidth: 420, idealWidth: 540"),
            ("LocalConvert/Features/AudioEditor/AudioEditorRootView.swift", "minWidth: 380, idealWidth: 480")
        ]
        for (relPath, expectedFragment) in relaxedSheetChecks {
            let src = try String(contentsOf: repoRoot.appendingPathComponent(relPath), encoding: .utf8)
            XCTAssertTrue(src.contains(expectedFragment), "Missing relaxed layout bound '\(expectedFragment)' in \(relPath)")
        }

        // 2. AUD-021: Converted interactive single-tap cards/rows/swatches use real Button (zero .onTapGesture left).
        let convertedButtonFiles = [
            "LocalConvert/Features/Home/FolderSpaceAnalyzerSheetView.swift",
            "LocalConvert/Features/PDFToolbox/PDFAnnotationStudioView.swift",
            "LocalConvert/Features/PDFToolbox/PDFPageOrganizerAndSecurityView.swift"
        ]
        for relPath in convertedButtonFiles {
            let src = try String(contentsOf: repoRoot.appendingPathComponent(relPath), encoding: .utf8)
            XCTAssertFalse(src.contains(".onTapGesture"), "Expected single-tap controls in \(relPath) to be real Buttons")
        }

        // 3. AUD-012 / AUD-007 / AUD-013 / AUD-021: EN + TR catalog parity & placeholder consistency for all added Phase 2 keys.
        let xcstringsURL = repoRoot.appendingPathComponent("LocalConvert/Resources/Localizable.xcstrings")
        let rawData = try Data(contentsOf: xcstringsURL)
        let rootObj = try XCTUnwrap(JSONSerialization.jsonObject(with: rawData) as? [String: Any])
        let strings = try XCTUnwrap(rootObj["strings"] as? [String: Any])

        let addedPhase2Keys = [
            "%@ failed to process 1 file.",
            "%@ failed to process %lld files.",
            "Move effect down",
            "Move effect up",
            "Move step down",
            "Move step up",
            "Mute audio (⌥⌘M)",
            "Play Track",
            "Preset '%@' cancelled.",
            "Preset '%@' finished (%lld succeeded).",
            "Preset '%@' finished (%lld succeeded, %lld failed).",
            "Previewing...",
            "Quick Action Failed",
            "Quick Action Finished with Errors",
            "Remove Control Point",
            "Remove effect",
            "Remove export size preset",
            "Remove search term",
            "Remove step",
            "Segment %lld",
            "Select color %@",
            "Space Play/Pause · J/K/L Shuttle · I/O In/Out · ⌘B Split · ⌥⌘M Mute",
            "Toggle Zoom",
            "Unmute audio (⌥⌘M)"
        ]

        let placeholderRegex = try NSRegularExpression(pattern: #"%(\d+\$)?(@|lld|ld|d|f)"#)
        func placeholders(in text: String) -> [String] {
            placeholderRegex.matches(in: text, range: NSRange(location: 0, length: text.utf16.count)).compactMap {
                Range($0.range, in: text).map { String(text[$0]) }
            }
        }

        for key in addedPhase2Keys {
            let entry = try XCTUnwrap(strings[key] as? [String: Any], "Missing Localizable.xcstrings key: \(key)")
            let locs = try XCTUnwrap(entry["localizations"] as? [String: Any], "Missing localizations for \(key)")
            let enUnit = try XCTUnwrap((locs["en"] as? [String: Any])?["stringUnit"] as? [String: Any], "Missing EN for \(key)")
            let trUnit = try XCTUnwrap((locs["tr"] as? [String: Any])?["stringUnit"] as? [String: Any], "Missing TR for \(key)")
            XCTAssertEqual(enUnit["state"] as? String, "translated", "EN not translated for \(key)")
            XCTAssertEqual(trUnit["state"] as? String, "translated", "TR not translated for \(key)")
            let enVal = try XCTUnwrap(enUnit["value"] as? String)
            let trVal = try XCTUnwrap(trUnit["value"] as? String)
            XCTAssertFalse(enVal.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            XCTAssertFalse(trVal.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            XCTAssertEqual(placeholders(in: enVal), placeholders(in: trVal), "Placeholder mismatch EN vs TR for \(key)")
        }
    }
}
