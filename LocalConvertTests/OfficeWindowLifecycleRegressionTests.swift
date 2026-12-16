import XCTest
import AppKit
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
import os
@testable import LocalConvert

// MARK: - Test Doubles

private final class MockAutomaticTerminationBackend: AutomaticTerminationBackend, @unchecked Sendable {
    private struct State: Sendable {
        var disabledReasons: [String] = []
        var enabledReasons: [String] = []
    }
    private let lock = OSAllocatedUnfairLock(initialState: State())

    var disabledReasons: [String] { lock.withLock { $0.disabledReasons } }
    var enabledReasons: [String] { lock.withLock { $0.enabledReasons } }

    func disableAutomaticTermination(reason: String) {
        lock.withLock { $0.disabledReasons.append(reason) }
    }

    func enableAutomaticTermination(reason: String) {
        lock.withLock { $0.enabledReasons.append(reason) }
    }
}

private final class MockProcessActivityBackend: ProcessActivityAssertionBackend, @unchecked Sendable {
    private final class Token: NSObject {}

    private struct State: Sendable {
        var beginCount: Int = 0
        var endCount: Int = 0
        var lastReason: String?
    }
    private let lock = OSAllocatedUnfairLock(initialState: State())

    var beginCount: Int { lock.withLock { $0.beginCount } }
    var endCount: Int { lock.withLock { $0.endCount } }
    var lastReason: String? { lock.withLock { $0.lastReason } }

    func beginActivity(reason: String) -> (any NSObjectProtocol)? {
        lock.withLock {
            $0.beginCount += 1
            $0.lastReason = reason
        }
        return Token()
    }

    func endActivity(_ token: any NSObjectProtocol) {
        lock.withLock { $0.endCount += 1 }
    }
}

// MARK: - Office Window Lifecycle & Automatic-Termination Regression Tests

@MainActor
final class OfficeWindowLifecycleRegressionTests: XCTestCase {

    private var tempDirs: [URL] = []

    override func tearDown() async throws {
        for dir in tempDirs {
            try? FileManager.default.removeItem(at: dir)
        }
        tempDirs.removeAll()
        AppLifecycleManager.shared.clearBackgroundSubprocessSessions()
        try await super.tearDown()
    }

    private func makeTempDir(prefix: String = "LocalConvert-BugfixTest") throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(prefix)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        tempDirs.append(dir)
        return dir
    }

    private func makeTestWindow(visible: Bool) -> NSWindow {
        let window = NSWindow(
            contentRect: NSRect(x: -10_000, y: -10_000, width: 820, height: 580),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        if visible {
            window.orderFront(nil)
        } else {
            window.orderOut(nil)
        }
        return window
    }

    // MARK: - 1. LibreOffice Non-Interactive Arguments & Input Staging

    func testHeadlessBaseArgumentsIncludeFullNonInteractiveFlags() {
        let profileURL = URL(fileURLWithPath: "/tmp/lo-profile-test", isDirectory: true)
        let userInstallArg = BaseLibreOfficeProvider.userInstallationArgument(for: profileURL)
        let args = BaseLibreOfficeProvider.headlessBaseArguments(userInstallationArgument: userInstallArg)

        XCTAssertEqual(args.first, userInstallArg)
        XCTAssertTrue(args.contains("--headless"))
        XCTAssertTrue(args.contains("--invisible"))
        XCTAssertTrue(args.contains("--nologo"))
        XCTAssertTrue(args.contains("--nodefault"))
        XCTAssertTrue(args.contains("--nofirststartwizard"))
        XCTAssertTrue(args.contains("--norestore"))
        XCTAssertTrue(args.contains("--nolockcheck"))
    }

    func testStageInputForLibreOfficeCopiesExternalPPTXAndAvoidsDoubleStaging() throws {
        let sourceDir = try makeTempDir(prefix: "LocalConvert-SourceDownloads")
        let tempRoot = try makeTempDir(prefix: "LocalConvert-TempRoot")
        let originalPPTX = sourceDir.appendingPathComponent("Deck Sample.pptx")
        let payload = Data("PK\u{03}\u{04}dummy-pptx-bytes".utf8)
        try payload.write(to: originalPPTX, options: .atomic)

        let stagedURL = try BaseLibreOfficeProvider.stageInputForLibreOfficeIfNeeded(originalPPTX, in: tempRoot)
        XCTAssertNotEqual(
            stagedURL.resolvingSymlinksInPath().standardizedFileURL,
            originalPPTX.resolvingSymlinksInPath().standardizedFileURL
        )
        XCTAssertEqual(stagedURL.lastPathComponent, originalPPTX.lastPathComponent)
        XCTAssertTrue(FileManager.default.fileExists(atPath: stagedURL.path))
        XCTAssertEqual(try Data(contentsOf: stagedURL), payload)
        XCTAssertTrue(FileManager.default.fileExists(atPath: originalPPTX.path))

        // Calling again with an already-staged URL inside tempRoot must not copy twice.
        let restagedURL = try BaseLibreOfficeProvider.stageInputForLibreOfficeIfNeeded(stagedURL, in: tempRoot)
        XCTAssertEqual(restagedURL.standardizedFileURL, stagedURL.standardizedFileURL)

        // Removing tempRoot deterministically cleans the staged copy while keeping the user original intact.
        try FileManager.default.removeItem(at: tempRoot)
        XCTAssertFalse(FileManager.default.fileExists(atPath: stagedURL.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: originalPPTX.path))
    }

    // MARK: - 2. Strict Scoped Subprocess Focus Guard

    func testFocusGuardReclaimsOnlyForTrackedChildPIDWhenActiveWithVisibleWindow() {
        let backend = MockAutomaticTerminationBackend()
        let lifecycle = AppLifecycleManager(automaticTerminationBackend: backend, installSystemObservers: false)
        let window = makeTestWindow(visible: true)
        defer { window.orderOut(nil) }

        lifecycle.registerWindow(window, forcePrimary: true)
        lifecycle.isApplicationActiveProvider = { true }

        var reclaimedWindows: [NSWindow] = []
        lifecycle.reclaimFocusHandler = { win in
            reclaimedWindows.append(win)
        }

        let token = lifecycle.beginBackgroundSubprocessSession()
        let fakeChildPID: pid_t = 42_424
        lifecycle.attachBackgroundSubprocess(pid: fakeChildPID, to: token)
        XCTAssertEqual(lifecycle.activeBackgroundSubprocessCount, 1)
        XCTAssertEqual(lifecycle.activeBackgroundSubprocessPIDs(), [fakeChildPID])

        let reclaimed = lifecycle.handleWorkspaceApplicationActivation(pid: fakeChildPID)
        XCTAssertTrue(reclaimed)
        XCTAssertEqual(lifecycle.subprocessFocusReclaimCount, 1)
        XCTAssertEqual(reclaimedWindows.count, 1)
        XCTAssertTrue(reclaimedWindows.first === window)

        // Ending the session cleans up tracking so future activations of that PID do nothing.
        lifecycle.endBackgroundSubprocessSession(token)
        XCTAssertEqual(lifecycle.activeBackgroundSubprocessCount, 0)
        XCTAssertFalse(lifecycle.handleWorkspaceApplicationActivation(pid: fakeChildPID))
        XCTAssertEqual(lifecycle.subprocessFocusReclaimCount, 1)
    }

    func testFocusGuardNeverReopensClosedOrHiddenWindow() {
        let backend = MockAutomaticTerminationBackend()
        let lifecycle = AppLifecycleManager(automaticTerminationBackend: backend, installSystemObservers: false)
        let window = makeTestWindow(visible: true)
        defer { window.orderOut(nil) }

        lifecycle.registerWindow(window, forcePrimary: true)
        lifecycle.isApplicationActiveProvider = { true }

        var reclaimInvoked = false
        lifecycle.reclaimFocusHandler = { _ in reclaimInvoked = true }

        let token = lifecycle.beginBackgroundSubprocessSession()
        let fakeChildPID: pid_t = 42_425
        lifecycle.attachBackgroundSubprocess(pid: fakeChildPID, to: token)

        // User closes/hides the window mid-conversion.
        lifecycle.handleWindowClose(window)
        XCTAssertFalse(window.isVisible)

        let reclaimed = lifecycle.handleWorkspaceApplicationActivation(pid: fakeChildPID)
        XCTAssertFalse(reclaimed)
        XCTAssertFalse(reclaimInvoked)
        XCTAssertFalse(window.isVisible, "Closed window must never be forced open by subprocess focus guard")
        XCTAssertEqual(lifecycle.subprocessFocusReclaimCount, 0)

        lifecycle.endBackgroundSubprocessSession(token)
    }

    func testFocusGuardNeverOverridesUserAppSwitching() {
        let backend = MockAutomaticTerminationBackend()
        let lifecycle = AppLifecycleManager(automaticTerminationBackend: backend, installSystemObservers: false)
        let window = makeTestWindow(visible: true)
        defer { window.orderOut(nil) }

        lifecycle.registerWindow(window, forcePrimary: true)
        lifecycle.isApplicationActiveProvider = { true }

        var reclaimCount = 0
        lifecycle.reclaimFocusHandler = { _ in reclaimCount += 1 }

        let token = lifecycle.beginBackgroundSubprocessSession()
        let trackedChildPID: pid_t = 42_426
        let unrelatedBrowserPID: pid_t = 99_991
        lifecycle.attachBackgroundSubprocess(pid: trackedChildPID, to: token)

        // User intentionally switches to another app while conversion runs.
        XCTAssertFalse(lifecycle.handleWorkspaceApplicationActivation(pid: unrelatedBrowserPID))
        // Tracked soffice later activates — LocalConvert must NOT steal focus away from the user's app.
        XCTAssertFalse(lifecycle.handleWorkspaceApplicationActivation(pid: trackedChildPID))
        XCTAssertEqual(reclaimCount, 0)

        // If the user explicitly switches back to LocalConvert, focus protection re-arms for the still-visible window.
        XCTAssertFalse(lifecycle.handleWorkspaceApplicationActivation(pid: ProcessInfo.processInfo.processIdentifier))
        XCTAssertTrue(lifecycle.handleWorkspaceApplicationActivation(pid: trackedChildPID))
        XCTAssertEqual(reclaimCount, 1)

        lifecycle.endBackgroundSubprocessSession(token)
    }

    // MARK: - 3. Automatic Termination & Process Activity Assertions

    func testAutomaticTerminationPolicyBalancesDisableAndEnableTransitions() {
        let suiteName = "com.localconvert.tests.autoterms.\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suiteName) else {
            XCTFail("Failed to create isolated UserDefaults suite")
            return
        }
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let settings = AppSettings(defaults: defaults)
        let backend = MockAutomaticTerminationBackend()
        let lifecycle = AppLifecycleManager(automaticTerminationBackend: backend, installSystemObservers: false)

        // Default resident settings (keepAppOpenAfterConversion=true, showInMenuBar=true) suppress TAL once.
        lifecycle.syncAutomaticTerminationPolicy(settings: settings, hasActiveConversions: false)
        XCTAssertTrue(lifecycle.isAutomaticTerminationDisabled)
        XCTAssertEqual(backend.disabledReasons.count, 1)
        XCTAssertEqual(backend.enabledReasons.count, 0)

        // Redundant syncs must not double-disable.
        lifecycle.syncAutomaticTerminationPolicy(settings: settings, hasActiveConversions: true)
        XCTAssertEqual(backend.disabledReasons.count, 1)

        // Turning off both resident flags while idle must re-enable with the exact matching reason.
        settings.keepAppOpenAfterConversion = false
        settings.showInMenuBar = false
        lifecycle.syncAutomaticTerminationPolicy(settings: settings, hasActiveConversions: false)
        XCTAssertFalse(lifecycle.isAutomaticTerminationDisabled)
        XCTAssertEqual(backend.enabledReasons, backend.disabledReasons)

        // Active conversion must re-suppress TAL even when resident settings are off, then release on idle.
        lifecycle.syncAutomaticTerminationPolicy(settings: settings, hasActiveConversions: true)
        XCTAssertTrue(lifecycle.isAutomaticTerminationDisabled)
        XCTAssertEqual(backend.disabledReasons.count, 2)

        lifecycle.syncAutomaticTerminationPolicy(settings: settings, hasActiveConversions: false)
        XCTAssertFalse(lifecycle.isAutomaticTerminationDisabled)
        XCTAssertEqual(backend.enabledReasons.count, 2)
        XCTAssertEqual(backend.enabledReasons, backend.disabledReasons)
    }

    private func makeSamplePNG(in dir: URL, named name: String = "sample.png") throws -> URL {
        let url = dir.appendingPathComponent(name)
        let cs = CGColorSpaceCreateDeviceRGB()
        var pixels = [UInt8](repeating: 180, count: 32 * 32 * 4)
        for i in stride(from: 3, to: pixels.count, by: 4) { pixels[i] = 255 }
        guard let ctx = CGContext(
            data: &pixels,
            width: 32,
            height: 32,
            bitsPerComponent: 8,
            bytesPerRow: 32 * 4,
            space: cs,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ),
        let img = ctx.makeImage(),
        let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else {
            throw NSError(domain: "OfficeWindowLifecycleRegressionTests", code: 1)
        }
        CGImageDestinationAddImage(dest, img, nil)
        XCTAssertTrue(CGImageDestinationFinalize(dest))
        return url
    }

    func testConversionQueueHoldsAndReleasesProcessActivityAcrossSuccessFailureAndCancellation() async throws {
        let workDir = try makeTempDir(prefix: "LocalConvert-QueueActivity")
        let validPNG = try makeSamplePNG(in: workDir, named: "activity_valid.png")
        let missingPPTX = workDir.appendingPathComponent("nonexistent_deck.pptx")

        let suiteName = "com.localconvert.tests.queueactivity.\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suiteName) else {
            XCTFail("Failed to create isolated UserDefaults suite")
            return
        }
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let settings = AppSettings(defaults: defaults)
        settings.saveConversionHistory = false
        settings.restoreUnfinishedQueueOnLaunch = false
        settings.preventSleepWhileConverting = false // Verify TAL suppression is independent of sleep toggle.

        let closedWindow = makeTestWindow(visible: false)
        defer { closedWindow.orderOut(nil) }

        func makeIsolatedQueue(activityController: ProcessActivityAssertionController) -> ConversionQueue {
            let manager = ConversionManager(
                registry: .shared,
                historyManager: HistoryManager(fileURL: workDir.appendingPathComponent("history-\(UUID().uuidString).json")),
                settings: settings,
                queueStore: PersistentQueueStore(fileURL: workDir.appendingPathComponent("queue-\(UUID().uuidString).json")),
                restoreQueueOnInit: false
            )
            return ConversionQueue(
                conversionManager: manager,
                settings: settings,
                processActivityController: activityController
            )
        }

        // 1. Success path: acquires during conversion, releases on completion, never reopens closed window.
        do {
            let activityBackend = MockProcessActivityBackend()
            let activityController = ProcessActivityAssertionController(backend: activityBackend)
            let queue = makeIsolatedQueue(activityController: activityController)

            let completedExp = expectation(description: "Queue completed successfully")
            queue.onQueueCompleted = { completedExp.fulfill() }

            let job = ConversionJob(
                inputURLs: [validPNG],
                inputFormat: .png,
                outputFormat: .jpg,
                outputDirectory: workDir
            )
            queue.enqueue(job: job)
            XCTAssertTrue(queue.isSuppressingAutomaticTermination)
            XCTAssertEqual(activityBackend.beginCount, 1)
            XCTAssertEqual(activityBackend.endCount, 0)

            await fulfillment(of: [completedExp], timeout: 10.0)
            XCTAssertEqual(queue.completedCount, 1)
            XCTAssertFalse(queue.isSuppressingAutomaticTermination)
            XCTAssertEqual(activityBackend.beginCount, 1)
            XCTAssertEqual(activityBackend.endCount, 1)
            XCTAssertFalse(closedWindow.isVisible, "Completing a conversion must not reopen a closed window")
        }

        // 2. Failure path (missing .pptx -> .pdf): releases deterministically on error.
        do {
            let activityBackend = MockProcessActivityBackend()
            let activityController = ProcessActivityAssertionController(backend: activityBackend)
            let queue = makeIsolatedQueue(activityController: activityController)

            let failedExp = expectation(description: "Queue finished after failure")
            queue.onQueueCompleted = { failedExp.fulfill() }

            let job = ConversionJob(
                inputURLs: [missingPPTX],
                inputFormat: .pptx,
                outputFormat: .pdf,
                outputDirectory: workDir
            )
            queue.enqueue(job: job)
            XCTAssertTrue(queue.isSuppressingAutomaticTermination)

            await fulfillment(of: [failedExp], timeout: 10.0)
            XCTAssertEqual(queue.failedCount, 1)
            XCTAssertFalse(queue.isSuppressingAutomaticTermination)
            XCTAssertEqual(activityBackend.beginCount, 1)
            XCTAssertEqual(activityBackend.endCount, 1)
        }

        // 3. Cancellation path: releases deterministically on cancelAll().
        do {
            let activityBackend = MockProcessActivityBackend()
            let activityController = ProcessActivityAssertionController(backend: activityBackend)
            let queue = makeIsolatedQueue(activityController: activityController)

            let job = ConversionJob(
                inputURLs: [validPNG],
                inputFormat: .png,
                outputFormat: .webp,
                outputDirectory: workDir
            )
            queue.enqueue(job: job)
            XCTAssertTrue(queue.isSuppressingAutomaticTermination)
            XCTAssertEqual(activityBackend.beginCount, 1)

            queue.cancelAll()
            XCTAssertFalse(queue.isSuppressingAutomaticTermination)
            XCTAssertEqual(activityBackend.endCount, 1)
        }
    }

    func testExecuteProcessWithWatchdogCleansSubprocessSessionOnSuccessAndError() async throws {
        let provider = BaseLibreOfficeProvider()
        AppLifecycleManager.shared.clearBackgroundSubprocessSessions()

        _ = try await provider.executeProcessWithWatchdog(
            executablePath: "/usr/bin/true",
            arguments: [],
            timeout: 5.0
        )
        XCTAssertEqual(AppLifecycleManager.shared.activeBackgroundSubprocessCount, 0)

        do {
            _ = try await provider.executeProcessWithWatchdog(
                executablePath: "/usr/bin/false",
                arguments: [],
                timeout: 5.0
            )
            XCTFail("Expected non-zero exit status to throw")
        } catch {
            // Expected failure
        }
        XCTAssertEqual(AppLifecycleManager.shared.activeBackgroundSubprocessCount, 0)
    }
}
