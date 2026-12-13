import XCTest
import AppKit
import SwiftUI
@testable import LocalConvert

private final class M43UnclampedWindow: NSWindow {
    override init(
        contentRect: NSRect,
        styleMask style: NSWindow.StyleMask,
        backing backingStoreType: NSWindow.BackingStoreType,
        defer flag: Bool
    ) {
        super.init(contentRect: contentRect, styleMask: style, backing: backingStoreType, defer: flag)
        isReleasedWhenClosed = false
    }

    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect {
        frameRect
    }
}

@MainActor
final class Milestone43FullScreenAndPolishTests: XCTestCase {
    private var sandbox: TestSandbox!
    private var previousAppState: AppState?

    override func setUp() async throws {
        continueAfterFailure = false
        previousAppState = AppState.shared
        sandbox = try TestSandbox(runID: "M43-\(UUID().uuidString)")
        AppStoragePaths.setTestOverrides(
            sandboxRoot: sandbox.rootURL,
            defaultsSuiteName: sandbox.userDefaultsSuiteName
        )
        SettingsNavigationCoordinator.shared.requestedTab = nil
        SettingsNavigationCoordinator.shared.requestedSectionID = nil
        SettingsNavigationCoordinator.shared.diagnosticsExportPromptRequested = false
    }

    override func tearDown() async throws {
        SettingsNavigationCoordinator.shared.requestedTab = nil
        SettingsNavigationCoordinator.shared.requestedSectionID = nil
        SettingsNavigationCoordinator.shared.diagnosticsExportPromptRequested = false
        AppStoragePaths.clearTestOverrides()
        AppState.shared = previousAppState
        try? await Task.sleep(for: .milliseconds(150))
        if let sandbox {
            if case .failure(let error) = sandbox.cleanup() {
                XCTFail("TestSandbox cleanup failed: \(error.localizedDescription)")
            }
        }
        sandbox = nil
        previousAppState = nil
    }

    private func pumpRunLoop(iterations: Int = 4, stepSeconds: TimeInterval = 0.01) {
        for _ in 0..<iterations {
            RunLoop.main.run(until: Date().addingTimeInterval(stepSeconds))
        }
    }

    // MARK: - 1. WindowLiveResizeObserver Full-Screen & Animated Zoom/Fill Burst Tests

    func testWindowLiveResizeObserverTracksFullScreenAndZoomBurstLifecycle() {
        let baselineObservers = UIResizeInstrumentation.activeLiveResizeObserverCount
        var liveResizeStates: [Bool] = []
        var fullScreenStates: [Bool] = []
        var transitioningStates: [Bool] = []

        let ownedWindow = M43UnclampedWindow(
            contentRect: NSRect(x: 0, y: 0, width: 900, height: 640),
            styleMask: [.titled, .resizable],
            backing: .buffered,
            defer: false
        )
        let otherWindow = M43UnclampedWindow(
            contentRect: NSRect(x: 0, y: 0, width: 900, height: 640),
            styleMask: [.titled, .resizable],
            backing: .buffered,
            defer: false
        )

        let sentinel = WindowLiveResizeObserver.LiveResizeSentinelView(
            onLiveResizeChanged: { liveResizeStates.append($0) },
            onFullScreenTransitionChanged: { fullScreenStates.append($0) },
            onTransitioningChanged: { transitioningStates.append($0) }
        )
        ownedWindow.contentView?.addSubview(sentinel)
        XCTAssertEqual(UIResizeInstrumentation.activeLiveResizeObserverCount, baselineObservers + 1)
        XCTAssertEqual(liveResizeStates.last, false)
        XCTAssertEqual(fullScreenStates.last, false)
        XCTAssertEqual(transitioningStates.last, false)

        // Notifications on an UNRELATED window must be ignored
        NotificationCenter.default.post(name: NSWindow.willEnterFullScreenNotification, object: otherWindow)
        pumpRunLoop(iterations: 2, stepSeconds: 0.005)
        XCTAssertEqual(fullScreenStates.last, false)
        XCTAssertEqual(transitioningStates.last, false)
        XCTAssertFalse(WindowTransitionStateRegistry.isInFullScreenTransition(ownedWindow))

        // Full-Screen Enter on OWNED window
        NotificationCenter.default.post(name: NSWindow.willEnterFullScreenNotification, object: ownedWindow)
        pumpRunLoop(iterations: 2, stepSeconds: 0.005)
        XCTAssertEqual(fullScreenStates.last, true)
        XCTAssertEqual(transitioningStates.last, true)
        XCTAssertTrue(WindowTransitionStateRegistry.isInFullScreenTransition(ownedWindow))

        NotificationCenter.default.post(name: NSWindow.didEnterFullScreenNotification, object: ownedWindow)
        pumpRunLoop(iterations: 2, stepSeconds: 0.005)
        XCTAssertEqual(fullScreenStates.last, false)
        XCTAssertEqual(transitioningStates.last, false)
        XCTAssertFalse(WindowTransitionStateRegistry.isInFullScreenTransition(ownedWindow))

        // Full-Screen Exit on OWNED window
        NotificationCenter.default.post(name: NSWindow.willExitFullScreenNotification, object: ownedWindow)
        pumpRunLoop(iterations: 2, stepSeconds: 0.005)
        XCTAssertEqual(fullScreenStates.last, true)
        XCTAssertEqual(transitioningStates.last, true)

        NotificationCenter.default.post(name: NSWindow.didExitFullScreenNotification, object: ownedWindow)
        pumpRunLoop(iterations: 2, stepSeconds: 0.005)
        XCTAssertEqual(fullScreenStates.last, false)
        XCTAssertEqual(transitioningStates.last, false)

        // Single static resize must NOT mark window as transitioning
        NotificationCenter.default.post(name: NSWindow.didResizeNotification, object: ownedWindow)
        pumpRunLoop(iterations: 1, stepSeconds: 0.005)
        XCTAssertEqual(transitioningStates.last, false)

        // Rapid consecutive non-live resize burst (Zoom/Fill) MUST mark transitioning=true then settle to false
        NotificationCenter.default.post(name: NSWindow.didResizeNotification, object: ownedWindow)
        NotificationCenter.default.post(name: NSWindow.didResizeNotification, object: ownedWindow)
        pumpRunLoop(iterations: 2, stepSeconds: 0.005)
        XCTAssertEqual(transitioningStates.last, true)
        XCTAssertEqual(liveResizeStates.last, false)

        // Wait past settle delay (140ms) -> must restore to false cleanly
        pumpRunLoop(iterations: 12, stepSeconds: 0.02)
        XCTAssertEqual(transitioningStates.last, false)

        // Detach cleans up observers and registry cleanly
        sentinel.removeFromSuperview()
        XCTAssertEqual(UIResizeInstrumentation.activeLiveResizeObserverCount, baselineObservers)
        XCTAssertFalse(WindowTransitionStateRegistry.isInFullScreenTransition(ownedWindow))

        ownedWindow.orderOut(nil)
        otherWindow.orderOut(nil)
    }

    // MARK: - 2. OpaqueWindowChromeHost Full-Screen Transition Guard Tests

    func testOpaqueWindowChromeHostZeroMutationsDuringFullScreenAndReconcilesAfter() {
        let window = M43UnclampedWindow(
            contentRect: NSRect(x: 0, y: 0, width: 900, height: 640),
            styleMask: [.titled, .resizable],
            backing: .buffered,
            defer: false
        )
        let sentinel = OpaqueWindowChromeHost.OpaqueChromeSentinelView(preferredColorScheme: .dark)
        window.contentView?.addSubview(sentinel)
        XCTAssertEqual(sentinel.applyCount, 1)

        UIResizeInstrumentation.reset()

        // Enter Full Screen: appearance changes during transition MUST perform 0 mutations
        NotificationCenter.default.post(name: NSWindow.willEnterFullScreenNotification, object: window)
        pumpRunLoop(iterations: 2, stepSeconds: 0.005)
        XCTAssertTrue(sentinel.isInFullScreenTransition)

        sentinel.preferredColorScheme = .light
        sentinel.applyOpaqueWindowChrome()
        sentinel.viewDidChangeEffectiveAppearance()
        XCTAssertEqual(UIResizeInstrumentation.windowChromeMutationCount, 0)
        XCTAssertGreaterThanOrEqual(UIResizeInstrumentation.windowChromeDeferredDuringTransitionCount, 1)

        // Complete Enter Full Screen: reconciles exactly once to .light
        NotificationCenter.default.post(name: NSWindow.didEnterFullScreenNotification, object: window)
        pumpRunLoop(iterations: 2, stepSeconds: 0.005)
        XCTAssertFalse(sentinel.isInFullScreenTransition)
        XCTAssertEqual(UIResizeInstrumentation.windowChromeMutationCount, 1)
        XCTAssertEqual(window.appearance?.name, .aqua)

        // Exit Full Screen with NO net appearance drift: 0 mutations during AND 0 mutations after
        UIResizeInstrumentation.reset()
        NotificationCenter.default.post(name: NSWindow.willExitFullScreenNotification, object: window)
        pumpRunLoop(iterations: 2, stepSeconds: 0.005)
        sentinel.applyOpaqueWindowChrome()
        XCTAssertEqual(UIResizeInstrumentation.windowChromeMutationCount, 0)

        NotificationCenter.default.post(name: NSWindow.didExitFullScreenNotification, object: window)
        pumpRunLoop(iterations: 2, stepSeconds: 0.005)
        XCTAssertEqual(UIResizeInstrumentation.windowChromeMutationCount, 0)

        sentinel.removeFromSuperview()
        window.orderOut(nil)
    }

    // MARK: - 3. Animated Zoom/Fill & Full-Screen Performance + Zero Header Bounce

    func testAnimatedZoomFillAndFullScreenPerformanceAndZeroHeaderBounce() throws {
        let appState = AppState()
        appState.selectedTab = .settings
        AppState.shared = appState

        let rootView = ContentView()
            .environmentObject(appState)
            .environment(\.locale, Locale(identifier: "en"))

        let window = M43UnclampedWindow(
            contentRect: NSRect(x: 80, y: 80, width: 820, height: 580),
            styleMask: [.titled, .closable, .resizable, .miniaturizable],
            backing: .buffered,
            defer: false
        )
        window.appearance = NSAppearance(named: .darkAqua)
        let hostingView = NSHostingView(rootView: rootView)
        hostingView.frame = NSRect(x: 0, y: 0, width: 820, height: 580)
        window.contentView = hostingView
        window.displayIfNeeded()
        pumpRunLoop(iterations: 8, stepSeconds: 0.015)

        // Mount all 5 Settings tabs (M39 lazy-once ZStack)
        for tab in SettingsTabSelection.allCases {
            SettingsNavigationCoordinator.shared.navigate(to: tab)
            pumpRunLoop(iterations: 4, stepSeconds: 0.015)
        }
        SettingsNavigationCoordinator.shared.navigate(to: .general)
        pumpRunLoop(iterations: 6, stepSeconds: 0.015)

        // Warm-up
        window.setFrame(NSRect(x: 80, y: 80, width: 1000, height: 680), display: true, animate: false)
        hostingView.layoutSubtreeIfNeeded()
        pumpRunLoop(iterations: 3, stepSeconds: 0.01)
        window.setFrame(NSRect(x: 80, y: 80, width: 820, height: 580), display: true, animate: false)
        hostingView.layoutSubtreeIfNeeded()
        pumpRunLoop(iterations: 10, stepSeconds: 0.02)

        // Part A: Animated Zoom/Fill cycle (820x580 -> 1728x1080 -> 820x580)
        UIResizeInstrumentation.reset()
        var headerHeights: [CGFloat] = []
        let zoomStart = CFAbsoluteTimeGetCurrent()

        let enterFrames = 14
        for step in 1...enterFrames {
            let t = CGFloat(step) / CGFloat(enterFrames)
            let w = 820 + (1728 - 820) * t
            let h = 580 + (1080 - 580) * t
            window.setFrame(NSRect(x: 40, y: 40, width: w, height: h), display: true, animate: false)
            NotificationCenter.default.post(name: NSWindow.didResizeNotification, object: window)
            hostingView.layoutSubtreeIfNeeded()
            window.displayIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.008))
            headerHeights.append(UIResizeInstrumentation.lastSettingsHeaderBounds.height)
        }
        for step in 1...enterFrames {
            let t = CGFloat(step) / CGFloat(enterFrames)
            let w = 1728 - (1728 - 820) * t
            let h = 1080 - (1080 - 580) * t
            window.setFrame(NSRect(x: 80, y: 80, width: w, height: h), display: true, animate: false)
            NotificationCenter.default.post(name: NSWindow.didResizeNotification, object: window)
            hostingView.layoutSubtreeIfNeeded()
            window.displayIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.008))
            headerHeights.append(UIResizeInstrumentation.lastSettingsHeaderBounds.height)
        }

        // Native animated setFrame round-trip
        window.setFrame(NSRect(x: 40, y: 40, width: 1728, height: 1080), display: true, animate: true)
        hostingView.layoutSubtreeIfNeeded()
        headerHeights.append(UIResizeInstrumentation.lastSettingsHeaderBounds.height)
        window.setFrame(NSRect(x: 80, y: 80, width: 820, height: 580), display: true, animate: true)
        hostingView.layoutSubtreeIfNeeded()
        headerHeights.append(UIResizeInstrumentation.lastSettingsHeaderBounds.height)

        let zoomElapsedMs = (CFAbsoluteTimeGetCurrent() - zoomStart) * 1000.0
        let zoomPopUpUpdates = UIResizeInstrumentation.popUpUpdateCallCount
        let zoomPopUpRebuilds = UIResizeInstrumentation.popUpMenuRebuildCount
        let zoomPopUpEnabledSyncs = UIResizeInstrumentation.popUpEnabledSyncCount
        let zoomPopUpAXSyncs = UIResizeInstrumentation.popUpAccessibilitySyncCount
        let zoomChromeMutations = UIResizeInstrumentation.windowChromeMutationCount
        let zoomBreakpointFlips = UIResizeInstrumentation.settingsHeaderBreakpointFlipCount

        // Settle burst before Part B
        pumpRunLoop(iterations: 10, stepSeconds: 0.02)

        // Part B: Full-Screen enter/exit lifecycle with appearance/re-parenting triggers
        UIResizeInstrumentation.reset()
        let fsStart = CFAbsoluteTimeGetCurrent()

        let sentinel = findSubview(ofType: OpaqueWindowChromeHost.OpaqueChromeSentinelView.self, in: hostingView)

        NotificationCenter.default.post(name: NSWindow.willEnterFullScreenNotification, object: window)
        pumpRunLoop(iterations: 2, stepSeconds: 0.005)
        sentinel?.preferredColorScheme = .light
        sentinel?.applyOpaqueWindowChrome()
        sentinel?.preferredColorScheme = .dark
        sentinel?.applyOpaqueWindowChrome()
        window.setFrame(NSRect(x: 0, y: 0, width: 1728, height: 1080), display: true, animate: false)
        NotificationCenter.default.post(name: NSWindow.didResizeNotification, object: window)
        hostingView.layoutSubtreeIfNeeded()
        window.displayIfNeeded()
        pumpRunLoop(iterations: 2, stepSeconds: 0.005)
        let chromeMutationsDuringEnterFS = UIResizeInstrumentation.windowChromeMutationCount
        NotificationCenter.default.post(name: NSWindow.didEnterFullScreenNotification, object: window)
        pumpRunLoop(iterations: 3, stepSeconds: 0.005)

        NotificationCenter.default.post(name: NSWindow.willExitFullScreenNotification, object: window)
        pumpRunLoop(iterations: 2, stepSeconds: 0.005)
        sentinel?.preferredColorScheme = .light
        sentinel?.applyOpaqueWindowChrome()
        sentinel?.preferredColorScheme = .dark
        sentinel?.applyOpaqueWindowChrome()
        window.setFrame(NSRect(x: 80, y: 80, width: 820, height: 580), display: true, animate: false)
        NotificationCenter.default.post(name: NSWindow.didResizeNotification, object: window)
        hostingView.layoutSubtreeIfNeeded()
        window.displayIfNeeded()
        pumpRunLoop(iterations: 2, stepSeconds: 0.005)
        let chromeMutationsDuringExitFS = UIResizeInstrumentation.windowChromeMutationCount - chromeMutationsDuringEnterFS
        NotificationCenter.default.post(name: NSWindow.didExitFullScreenNotification, object: window)
        pumpRunLoop(iterations: 3, stepSeconds: 0.005)

        let fsElapsedMs = (CFAbsoluteTimeGetCurrent() - fsStart) * 1000.0
        let fsPopUpRebuilds = UIResizeInstrumentation.popUpMenuRebuildCount
        let fsPopUpEnabledSyncs = UIResizeInstrumentation.popUpEnabledSyncCount
        let fsPopUpAXSyncs = UIResizeInstrumentation.popUpAccessibilitySyncCount
        let minH = headerHeights.min() ?? 0
        let maxH = headerHeights.max() ?? 0
        let deltaH = maxH - minH

        let report = """
        === M43 AFTER TRANSITION VERIFICATION ===
        zoomTotalMs=\(String(format: "%.2f", zoomElapsedMs))
        zoomHeaderH min=\(String(format: "%.2f", minH)) max=\(String(format: "%.2f", maxH)) delta=\(String(format: "%.2f", deltaH))
        zoomPopUpUpdateCallCount=\(zoomPopUpUpdates)
        zoomPopUpMenuRebuildCount=\(zoomPopUpRebuilds)
        zoomPopUpEnabledSyncCount=\(zoomPopUpEnabledSyncs)
        zoomPopUpAXSyncCount=\(zoomPopUpAXSyncs)
        zoomChromeMutations=\(zoomChromeMutations)
        zoomBreakpointFlips=\(zoomBreakpointFlips)
        fsTotalMs=\(String(format: "%.2f", fsElapsedMs))
        fsChromeMutationsDuringEnter=\(chromeMutationsDuringEnterFS)
        fsChromeMutationsDuringExit=\(chromeMutationsDuringExitFS)
        fsChromeMutationsTotal=\(UIResizeInstrumentation.windowChromeMutationCount)
        fsChromeDeferredCount=\(UIResizeInstrumentation.windowChromeDeferredDuringTransitionCount)
        fsPopUpUpdateCallCount=\(UIResizeInstrumentation.popUpUpdateCallCount)
        fsPopUpMenuRebuildCount=\(fsPopUpRebuilds)
        fsPopUpEnabledSyncCount=\(fsPopUpEnabledSyncs)
        fsPopUpAXSyncCount=\(fsPopUpAXSyncs)
        """
        print(report)
        if let outputPath = ProcessInfo.processInfo.environment["LOCALCONVERT_M43_AFTER_LOG"],
           !outputPath.isEmpty {
            try report.write(toFile: outputPath, atomically: true, encoding: .utf8)
        }

        window.orderOut(nil)
        window.contentView = nil

        XCTAssertLessThanOrEqual(deltaH, 1.0, "SettingsPinnedHeaderBar height must stay stable during Zoom/Fill (delta=\(deltaH))")
        XCTAssertEqual(zoomPopUpRebuilds, 0, "Zoom/Fill must perform 0 NSMenu rebuilds")
        XCTAssertEqual(zoomPopUpEnabledSyncs, 0, "Zoom/Fill must perform 0 AppKit isEnabled writes")
        XCTAssertEqual(zoomPopUpAXSyncs, 0, "Zoom/Fill must perform 0 AppKit AX writes")
        XCTAssertEqual(zoomChromeMutations, 0, "Zoom/Fill must perform 0 OpaqueWindowChromeHost mutations")
        XCTAssertEqual(zoomBreakpointFlips, 0, "SettingsPinnedHeaderBar must not flip search breakpoints mid-Zoom/Fill animation")
        XCTAssertEqual(chromeMutationsDuringEnterFS, 0, "OpaqueWindowChromeHost must perform 0 mutations during enter full-screen")
        XCTAssertEqual(chromeMutationsDuringExitFS, 0, "OpaqueWindowChromeHost must perform 0 mutations during exit full-screen")
        XCTAssertEqual(fsPopUpRebuilds, 0, "Full-screen enter/exit must perform 0 NSMenu rebuilds")
        XCTAssertEqual(fsPopUpEnabledSyncs, 0, "Full-screen enter/exit must perform 0 AppKit isEnabled writes")
        XCTAssertEqual(fsPopUpAXSyncs, 0, "Full-screen enter/exit must perform 0 AppKit AX writes")
        XCTAssertLessThanOrEqual(UIResizeInstrumentation.popUpUpdateCallCount, 24, "Full-screen enter/exit must not trigger SettingsPopUpPicker update storms (was 84 before M43)")
    }

    // MARK: - 4. Runtime Health Sweep Across All 14 Workspaces, Sidebar & Appearance

    func testAll14WorkspacesSidebarCollapseAndAppearanceRuntimeSweep() {
        let appState = AppState()
        AppState.shared = appState

        let window = M43UnclampedWindow(
            contentRect: NSRect(x: 40, y: 40, width: 1280, height: 840),
            styleMask: [.titled, .closable, .resizable, .miniaturizable],
            backing: .buffered,
            defer: false
        )
        window.appearance = NSAppearance(named: .darkAqua)

        let hostingView = NSHostingView(
            rootView: ContentView(initialColumnVisibility: .all)
                .environmentObject(appState)
                .environment(\.locale, Locale(identifier: "en"))
        )
        hostingView.frame = NSRect(x: 0, y: 0, width: 1280, height: 840)
        window.contentView = hostingView
        window.displayIfNeeded()
        pumpRunLoop(iterations: 4, stepSeconds: 0.01)

        // Visit all 14 top-level workspaces
        for tab in AppNavigationTab.sidebarTabs {
            appState.selectedTab = tab
            hostingView.layoutSubtreeIfNeeded()
            window.displayIfNeeded()
            pumpRunLoop(iterations: 2, stepSeconds: 0.008)
            XCTAssertGreaterThan(hostingView.bounds.width, 0)
        }

        // Visit all 5 Settings tabs
        appState.selectedTab = .settings
        for settingsTab in SettingsTabSelection.allCases {
            SettingsNavigationCoordinator.shared.navigate(to: settingsTab)
            hostingView.layoutSubtreeIfNeeded()
            window.displayIfNeeded()
            pumpRunLoop(iterations: 2, stepSeconds: 0.008)
        }

        // Toggle sidebar collapsed (.detailOnly) and Light Mode
        AppSettings.shared.appearanceMode = .light
        hostingView.rootView = ContentView(initialColumnVisibility: .detailOnly)
            .environmentObject(appState)
            .environment(\.locale, Locale(identifier: "en"))
        hostingView.layoutSubtreeIfNeeded()
        window.displayIfNeeded()
        pumpRunLoop(iterations: 4, stepSeconds: 0.01)

        // Verify ToolsAndUtilitiesWorkspaceView(initialTool:) does not mutate AppState during init
        let previousTool = appState.selectedUtilityTool
        let otherTool: UtilityWorkspaceTool = (previousTool == .qrCode) ? .duplicates : .qrCode
        _ = ToolsAndUtilitiesWorkspaceView(initialTool: otherTool)
        XCTAssertEqual(
            appState.selectedUtilityTool,
            previousTool,
            "ToolsAndUtilitiesWorkspaceView.init must not mutate AppState.shared during view construction"
        )

        AppSettings.shared.appearanceMode = .system
        window.orderOut(nil)
        window.contentView = nil
    }

    // MARK: - Helpers

    private func findSubview<T: NSView>(ofType type: T.Type, in root: NSView) -> T? {
        if let match = root as? T { return match }
        for subview in root.subviews {
            if let found = findSubview(ofType: type, in: subview) { return found }
        }
        return nil
    }
}
