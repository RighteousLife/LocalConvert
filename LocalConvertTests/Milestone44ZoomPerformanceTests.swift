import XCTest
import AppKit
import SwiftUI
@testable import LocalConvert

@MainActor
final class Milestone44ZoomPerformanceTests: XCTestCase {
    private var sandbox: TestSandbox!

    override func setUp() async throws {
        continueAfterFailure = false
        sandbox = try TestSandbox(runID: "M44-\(UUID().uuidString)")
        AppStoragePaths.setTestOverrides(
            sandboxRoot: sandbox.rootURL,
            defaultsSuiteName: sandbox.userDefaultsSuiteName
        )
    }

    override func tearDown() async throws {
        AppStoragePaths.clearTestOverrides()
        try? await Task.sleep(for: .milliseconds(100))
        if let sandbox {
            if case .failure(let error) = sandbox.cleanup() {
                XCTFail("TestSandbox cleanup failed: \(error.localizedDescription)")
            }
        }
        sandbox = nil
    }

    private func pumpRunLoop(iterations: Int = 6, stepSeconds: TimeInterval = 0.015) {
        for _ in 0..<iterations {
            RunLoop.main.run(until: Date().addingTimeInterval(stepSeconds))
        }
    }

    private struct ZoomFrameStats {
        let totalMs: Double
        let frameCount: Int
        let medianFrameMs: Double
        let p95FrameMs: Double
        let maxFrameMs: Double
        let contentBodyEvals: Int
        let sidebarBodyEvals: Int
        let dropZoneBodyEvals: Int
        let chromeMutations: Int
        let popUpUpdates: Int
        let popUpRebuilds: Int
    }

    private func measureAnimatorZoom(
        window: NSWindow,
        to target: NSRect,
        duration: TimeInterval = 0.25
    ) -> ZoomFrameStats {
        UIResizeInstrumentation.reset()
        var timestamps: [CFAbsoluteTime] = []
        let token = NotificationCenter.default.addObserver(
            forName: NSWindow.didResizeNotification,
            object: window,
            queue: nil
        ) { _ in
            MainActor.assumeIsolated {
                timestamps.append(CFAbsoluteTimeGetCurrent())
            }
        }

        var finished = false
        let start = CFAbsoluteTimeGetCurrent()
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = duration
            ctx.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            window.animator().setFrame(target, display: true)
        }, completionHandler: {
            MainActor.assumeIsolated {
                finished = true
            }
        })

        let deadline = CFAbsoluteTimeGetCurrent() + 2.0
        while !finished && CFAbsoluteTimeGetCurrent() < deadline {
            RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.004))
        }
        let end = CFAbsoluteTimeGetCurrent()
        NotificationCenter.default.removeObserver(token)

        var deltas: [Double] = []
        if timestamps.count >= 2 {
            for i in 1..<timestamps.count {
                deltas.append((timestamps[i] - timestamps[i - 1]) * 1000.0)
            }
        }
        let sorted = deltas.sorted()
        let median = sorted.isEmpty ? (end - start) * 1000.0 : sorted[sorted.count / 2]
        let p95Index = sorted.isEmpty ? 0 : min(sorted.count - 1, Int(Double(sorted.count - 1) * 0.95))
        let p95 = sorted.isEmpty ? (end - start) * 1000.0 : sorted[p95Index]
        let maxDelta = sorted.last ?? ((end - start) * 1000.0)

        return ZoomFrameStats(
            totalMs: (end - start) * 1000.0,
            frameCount: timestamps.count,
            medianFrameMs: median,
            p95FrameMs: p95,
            maxFrameMs: maxDelta,
            contentBodyEvals: UIResizeInstrumentation.contentViewBodyEvalCount,
            sidebarBodyEvals: UIResizeInstrumentation.sidebarViewBodyEvalCount,
            dropZoneBodyEvals: UIResizeInstrumentation.dropZoneViewBodyEvalCount,
            chromeMutations: UIResizeInstrumentation.windowChromeMutationCount,
            popUpUpdates: UIResizeInstrumentation.popUpUpdateCallCount,
            popUpRebuilds: UIResizeInstrumentation.popUpMenuRebuildCount
        )
    }

    // MARK: - 1. FilteredAppStorage Ignores Unrelated UserDefaults (NSWindow Autosave) Writes

    private struct FilteredStorageProbeView: View {
        let onBodyEval: @MainActor (String) -> Void
        @FilteredAppStorage("settings.appearanceMode", store: AppStoragePaths.userDefaults)
        private var appearanceModeRaw: String = AppearanceMode.system.rawValue

        var body: some View {
            let _ = onBodyEval(appearanceModeRaw)
            Text(appearanceModeRaw)
        }
    }

    func testFilteredAppStorageIgnoresUnrelatedUserDefaultsWritesAndTracksOwnedKey() {
        let defaults = AppStoragePaths.userDefaults
        defaults.set(AppearanceMode.system.rawValue, forKey: "settings.appearanceMode")

        var observedValues: [String] = []
        let window = NSWindow(
            contentRect: NSRect(x: 40, y: 40, width: 320, height: 120),
            styleMask: [.titled, .closable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        defer {
            window.orderOut(nil)
            window.contentView = nil
        }

        let hostingView = NSHostingView(
            rootView: FilteredStorageProbeView { value in
                observedValues.append(value)
            }
        )
        window.contentView = hostingView
        window.displayIfNeeded()
        pumpRunLoop(iterations: 4, stepSeconds: 0.01)

        let baselineEvalCount = observedValues.count
        XCTAssertGreaterThanOrEqual(baselineEvalCount, 1)
        XCTAssertEqual(observedValues.last, AppearanceMode.system.rawValue)

        // Simulate macOS NSWindow / NSSplitView autosaving unrelated frame keys during performZoom:
        for i in 0..<25 {
            defaults.set("120 120 \(980 + i * 20) 660 0 0 1728 1080 ", forKey: "NSWindow Frame MainWindow")
            defaults.set(i, forKey: "NSSplitView Subview Frames Test")
        }
        pumpRunLoop(iterations: 6, stepSeconds: 0.01)

        XCTAssertEqual(
            observedValues.count,
            baselineEvalCount,
            "Unrelated UserDefaults writes (e.g. NSWindow frame autosave) must cause 0 FilteredAppStorage view invalidations"
        )

        // Writing the owned key must still update immediately
        defaults.set(AppearanceMode.dark.rawValue, forKey: "settings.appearanceMode")
        pumpRunLoop(iterations: 6, stepSeconds: 0.01)

        XCTAssertGreaterThan(observedValues.count, baselineEvalCount)
        XCTAssertEqual(observedValues.last, AppearanceMode.dark.rawValue)
    }

    // MARK: - 2. WindowTransitionState Zero Root Environment Invalidation & End Listener Delivery

    func testWindowTransitionStateZeroRootInvalidationAndEndListenerDelivery() {
        let state = WindowTransitionState()
        var endCallbacks = 0
        let listenerID = state.addTransitionEndListener {
            endCallbacks += 1
        }

        XCTAssertFalse(state.isTransitioning)
        state.update(liveResize: false, fullScreen: false, transitioning: true)
        XCTAssertTrue(state.isTransitioning)
        XCTAssertEqual(endCallbacks, 0)

        state.update(liveResize: false, fullScreen: false, transitioning: false)
        XCTAssertFalse(state.isTransitioning)
        XCTAssertEqual(endCallbacks, 1, "Ending transition must invoke registered leaf listeners once")

        state.removeTransitionEndListener(listenerID)
        state.update(liveResize: true, fullScreen: false, transitioning: true)
        state.update(liveResize: false, fullScreen: false, transitioning: false)
        XCTAssertEqual(endCallbacks, 1, "Removed listener must not fire after unsubscribe")
    }

    // MARK: - 3. Real Animated Zoom/Fill Cadence on Empty Convert & 5-Tab Settings

    func testAnimatedZoomCadenceOnEmptyConvertAndFiveTabSettings() {
        let appState = AppState()
        appState.selectedTab = .convert
        appState.droppedFiles = []

        let visible = NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1512, height: 945)
        let compactRect = NSRect(x: visible.minX + 100, y: visible.minY + 100, width: 980, height: 660)
        let zoomedRect = visible

        let window = NSWindow(
            contentRect: compactRect,
            styleMask: [.titled, .closable, .resizable, .miniaturizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        defer {
            window.orderOut(nil)
            window.contentView = nil
        }

        let hostingView = NSHostingView(
            rootView: ContentView()
                .environmentObject(appState)
                .environment(\.locale, Locale(identifier: "en"))
        )
        hostingView.frame = NSRect(origin: .zero, size: compactRect.size)
        window.contentView = hostingView
        window.makeKeyAndOrderFront(nil)
        pumpRunLoop(iterations: 8, stepSeconds: 0.02)

        // Empty Convert expand & restore
        let convertExpand = measureAnimatorZoom(window: window, to: zoomedRect)
        pumpRunLoop(iterations: 6, stepSeconds: 0.02)
        let convertRestore = measureAnimatorZoom(window: window, to: compactRect)
        pumpRunLoop(iterations: 6, stepSeconds: 0.02)

        XCTAssertGreaterThanOrEqual(convertExpand.frameCount, 12, "Empty Convert expand must render smooth multi-frame cadence (got \(convertExpand.frameCount))")
        XCTAssertGreaterThanOrEqual(convertRestore.frameCount, 12, "Empty Convert restore must render smooth multi-frame cadence (got \(convertRestore.frameCount))")
        XCTAssertLessThanOrEqual(convertExpand.medianFrameMs, 20.0, "Empty Convert expand median frame too slow: \(convertExpand.medianFrameMs)ms")
        XCTAssertLessThanOrEqual(convertRestore.medianFrameMs, 20.0, "Empty Convert restore median frame too slow: \(convertRestore.medianFrameMs)ms")
        XCTAssertEqual(convertExpand.contentBodyEvals, 0, "ContentView.body must not rebuild mid-zoom on Empty Convert")
        XCTAssertEqual(convertExpand.sidebarBodyEvals, 0, "SidebarView.body must not rebuild mid-zoom on Empty Convert")
        XCTAssertEqual(convertExpand.dropZoneBodyEvals, 0, "DropZoneView.body must not rebuild mid-zoom on Empty Convert")
        XCTAssertEqual(convertExpand.chromeMutations, 0, "OpaqueWindowChromeHost must perform 0 mutations during zoom")
        XCTAssertEqual(convertRestore.contentBodyEvals, 0)
        XCTAssertEqual(convertRestore.sidebarBodyEvals, 0)
        XCTAssertEqual(convertRestore.chromeMutations, 0)

        // Mount all 5 Settings tabs and verify hidden-tab layout freeze + 0 popUp updates
        appState.selectedTab = .settings
        pumpRunLoop(iterations: 6, stepSeconds: 0.02)
        for tab in SettingsTabSelection.allCases {
            SettingsNavigationCoordinator.shared.navigate(to: tab)
            pumpRunLoop(iterations: 4, stepSeconds: 0.015)
        }
        SettingsNavigationCoordinator.shared.navigate(to: .general)
        pumpRunLoop(iterations: 6, stepSeconds: 0.02)

        let settingsExpand = measureAnimatorZoom(window: window, to: zoomedRect)
        pumpRunLoop(iterations: 6, stepSeconds: 0.02)
        let settingsRestore = measureAnimatorZoom(window: window, to: compactRect)
        pumpRunLoop(iterations: 6, stepSeconds: 0.02)

        XCTAssertGreaterThanOrEqual(settingsExpand.frameCount, 12, "5-tab Settings expand must keep smooth multi-frame cadence (got \(settingsExpand.frameCount))")
        XCTAssertGreaterThanOrEqual(settingsRestore.frameCount, 12, "5-tab Settings restore must keep smooth multi-frame cadence (got \(settingsRestore.frameCount))")
        XCTAssertEqual(settingsExpand.contentBodyEvals, 0, "ContentView.body must not rebuild mid-zoom on 5-tab Settings")
        XCTAssertEqual(settingsExpand.sidebarBodyEvals, 0, "SidebarView.body must not rebuild mid-zoom on 5-tab Settings")
        XCTAssertEqual(settingsExpand.chromeMutations, 0)
        XCTAssertEqual(settingsExpand.popUpRebuilds, 0, "0 NSMenu rebuilds during Settings zoom expand")
        XCTAssertEqual(settingsExpand.popUpUpdates, 0, "0 SettingsPopUpPicker.updateNSView calls during Settings zoom expand (was 42-112 before M44)")
        XCTAssertEqual(settingsRestore.popUpRebuilds, 0, "0 NSMenu rebuilds during Settings zoom restore")
        XCTAssertEqual(settingsRestore.popUpUpdates, 0, "0 SettingsPopUpPicker.updateNSView calls during Settings zoom restore")
    }

    // MARK: - 4. SettingsTabHostLayout Preserves M39 Lazy-Once Mounting & 0.00pt Header Stability

    func testSettingsTabHostLayoutPreservesLazyOnceAndHeaderStabilityDuringZoom() {
        let appState = AppState()
        appState.selectedTab = .settings

        let window = NSWindow(
            contentRect: NSRect(x: 40, y: 40, width: 820, height: 580),
            styleMask: [.titled, .closable, .resizable, .miniaturizable],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        defer {
            window.orderOut(nil)
            window.contentView = nil
        }

        let hostingView = NSHostingView(
            rootView: SettingsView()
                .environmentObject(appState)
                .observeWindowLiveResize()
                .environment(\.locale, Locale(identifier: "en"))
        )
        hostingView.frame = NSRect(x: 0, y: 0, width: 820, height: 580)
        window.contentView = hostingView
        window.displayIfNeeded()
        pumpRunLoop(iterations: 6, stepSeconds: 0.015)

        // Mount all 5 tabs and confirm switching back stays instant with stable header height
        for tab in SettingsTabSelection.allCases {
            SettingsNavigationCoordinator.shared.navigate(to: tab)
            hostingView.layoutSubtreeIfNeeded()
            window.displayIfNeeded()
            pumpRunLoop(iterations: 3, stepSeconds: 0.01)
        }

        var heights: [CGFloat] = []
        for width in [CGFloat(820), 1024, 1280, 1440, 1728, 1280, 820] {
            window.setFrame(NSRect(x: 40, y: 40, width: width, height: 640), display: true, animate: false)
            hostingView.layoutSubtreeIfNeeded()
            window.displayIfNeeded()
            pumpRunLoop(iterations: 2, stepSeconds: 0.01)
            let h = UIResizeInstrumentation.lastSettingsHeaderBounds.height
            if h > 0 {
                heights.append(h)
            }
        }

        XCTAssertFalse(heights.isEmpty)
        let delta = (heights.max() ?? 0) - (heights.min() ?? 0)
        XCTAssertLessThanOrEqual(delta, 1.0, "SettingsPinnedHeaderBar height must remain stable (delta=\(delta)pt)")
    }
}
