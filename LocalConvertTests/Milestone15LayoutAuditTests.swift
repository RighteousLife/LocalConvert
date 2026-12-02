import XCTest
import SwiftUI
import AppKit
import Combine
@testable import LocalConvert

/// Full-app 820x580 (LC-019) layout audit regressions: sidebar, History header/search,
/// Audio Editor toolbar + empty timeline prompt, and new localized strings. 100% headless.
@MainActor
final class Milestone15LayoutAuditTests: XCTestCase {

    private var sandbox: TestSandbox!

    override func setUp() async throws {
        continueAfterFailure = true
        sandbox = try TestSandbox(runID: "M15-LayoutAudit-\(UUID().uuidString)")
        AppStoragePaths.setTestOverrides(
            sandboxRoot: sandbox.rootURL,
            defaultsSuiteName: sandbox.userDefaultsSuiteName
        )
    }

    override func tearDown() async throws {
        AppStoragePaths.clearTestOverrides()
        if let sandbox {
            if case .failure(let error) = sandbox.cleanup() {
                XCTFail("TestSandbox cleanup failed: \(error.localizedDescription)")
            }
        }
        sandbox = nil
    }

    private func makeIsolatedAppState() -> AppState {
        let artifacts = RecoveryArtifactManager(baseDirectoryURL: sandbox.recoveryArtifactsURL)
        let undo = UndoRedoCoordinator(
            journalDirectoryURL: sandbox.undoHistoryURL,
            artifactManager: artifacts
        )
        let history = HistoryManager(fileURL: sandbox.historyFileURL)
        return AppState(
            undoCoordinator: undo,
            watchFolderStoreURL: sandbox.watchFoldersFileURL,
            historyManager: history,
            uitestingOutputDirectory: sandbox.outputsURL
        )
    }

    private func layout<V: View>(_ view: V, size: CGSize, appState: AppState, context: String) -> NSHostingView<V> {
        var publishCount = 0
        let cancellable = appState.objectWillChange.sink { _ in publishCount += 1 }
        defer { cancellable.cancel() }

        let hosting = NSHostingView(rootView: view)
        hosting.frame = NSRect(origin: .zero, size: size)
        hosting.layoutSubtreeIfNeeded()

        XCTAssertEqual(publishCount, 0, "[\(context)] layout must not publish AppState changes")
        XCTAssertFalse(hosting.fittingSize.width.isNaN || hosting.fittingSize.height.isNaN, "[\(context)] fittingSize must be finite")
        return hosting
    }

    // MARK: - 1. Sidebar (9 tabs at 580pt height)

    func testSidebarLaysOutAllNavigationTabsAtMinimumWindowHeight() {
        let appState = makeIsolatedAppState()
        let sidebar = SidebarView(initialTab: .convert).environmentObject(appState)
        let hosting = layout(
            sidebar,
            size: CGSize(width: AppTheme.Layout.mainSidebarMin, height: AppTheme.Layout.minWindowHeight - 52),
            appState: appState,
            context: "SidebarView"
        )
        XCTAssertEqual(AppNavigationTab.allCases.filter { $0 != .audioToolbox }.count, 9)
        XCTAssertLessThanOrEqual(hosting.fittingSize.width, 820)
    }

    func testSidebarInside820x580WindowInspectsScrollAndRows() {
        func verifySidebarRowsInWindow(tab: AppNavigationTab, context: String) {
            let appState = makeIsolatedAppState()
            appState.selectedTab = tab
            let contentView = ContentView(
                undoCoordinator: appState.undoCoordinator,
                undoMenu: UndoMenuController.shared,
                commandPalette: CommandPaletteController.shared,
                metadataManager: MetadataManager.shared
            )
            .environmentObject(appState)
            .frame(minWidth: AppTheme.Layout.minWindowWidth, minHeight: AppTheme.Layout.minWindowHeight)

            let controller = NSHostingController(rootView: contentView)
            let window = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 820, height: 580),
                styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                backing: .buffered,
                defer: false
            )
            window.isReleasedWhenClosed = false
            window.contentViewController = controller
            window.setContentSize(NSSize(width: 820, height: 580))
            window.layoutIfNeeded()
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.15))
            window.layoutIfNeeded()

            defer { window.close() }

            let contentHeight = window.contentView?.frame.height ?? 580
            for sub in window.contentView?.subviews ?? [] {
                if sub.frame.width > 1 {
                    XCTAssertGreaterThanOrEqual(
                        sub.frame.minY,
                        -0.5,
                        "[\(context)] NavigationSplitView subview shifted below window bottom: \(sub.frame)"
                    )
                    XCTAssertLessThanOrEqual(
                        sub.frame.maxY,
                        contentHeight + 0.5,
                        "[\(context)] NavigationSplitView subview overflowed above window top: \(sub.frame)"
                    )
                }
            }

            func findSidebarTable(in view: NSView) -> (NSScrollView, NSTableView)? {
                if let sv = view as? NSScrollView,
                   let tv = sv.documentView as? NSTableView,
                   tv.numberOfRows >= AppNavigationTab.sidebarTabs.count,
                   tv.numberOfRows <= AppNavigationTab.sidebarTabs.count + 2,
                   tv.convert(tv.rect(ofRow: 0), to: nil).minX < 80 {
                    return (sv, tv)
                }
                for child in view.subviews {
                    if let found = findSidebarTable(in: child) {
                        return found
                    }
                }
                return nil
            }

            guard let root = window.contentView?.superview,
                  let (scrollView, tableView) = findSidebarTable(in: root) else {
                XCTFail("[\(context)] Expected unified sidebar NSTableView in NSWindow hierarchy")
                return
            }

            XCTAssertEqual(
                scrollView.contentView.bounds.origin.y,
                -scrollView.contentInsets.top,
                accuracy: 1.0,
                "[\(context)] Sidebar must not start scrolled down"
            )
            XCTAssertGreaterThanOrEqual(tableView.numberOfRows, AppNavigationTab.sidebarTabs.count)
            for row in 0..<tableView.numberOfRows {
                let rowInWin = tableView.convert(tableView.rect(ofRow: row), to: nil)
                XCTAssertGreaterThanOrEqual(
                    rowInWin.minY,
                    0.0,
                    "[\(context)] Sidebar row \(row) clipped below window bottom: \(rowInWin)"
                )
                XCTAssertLessThanOrEqual(
                    rowInWin.maxY,
                    580.0 + 0.5,
                    "[\(context)] Sidebar row \(row) clipped into/above titlebar top edge: \(rowInWin)"
                )
            }
        }

        for tab in AppNavigationTab.allCases {
            verifySidebarRowsInWindow(tab: tab, context: "tab=\(tab.rawValue)")
        }
    }

    // MARK: - 2. History header/search/filters

    func testHistoryViewHeaderSearchAndFiltersFitWithin820Width() {
        let appState = makeIsolatedAppState()
        let view = HistoryView(historyManager: appState.historyManager).environmentObject(appState)

        // Detail column width at the 820pt minimum window (window minus sidebar min).
        let detailWidth = AppTheme.Layout.minWindowWidth - AppTheme.Layout.mainSidebarMin
        let hosting = layout(
            view,
            size: CGSize(width: detailWidth, height: AppTheme.Layout.minWindowHeight - 52),
            appState: appState,
            context: "HistoryView.detail"
        )
        // fittingSize reports the unconstrained ideal (widest ViewThatFits variant); the real
        // contract is that content resolves within the proposed detail-column width.
        let constrained = NSHostingController(rootView: view).sizeThatFits(in: CGSize(width: detailWidth, height: AppTheme.Layout.minWindowHeight - 52))
        XCTAssertLessThanOrEqual(constrained.width, detailWidth + 0.5, "History header must resolve within the detail column width")
        XCTAssertFalse(hosting.fittingSize.width.isNaN)
    }

    // MARK: - 3. Audio editor toolbar + empty-timeline prompt

    func testAudioEditorEmptyStateAndPinnedToolbarFitWithin820Width() {
        let appState = makeIsolatedAppState()
        let store = AudioEditorStore(undoCoordinator: appState.undoCoordinator)
        let view = AudioEditorRootView(store: store, isEmbeddedInAudioWorkspace: true)
            .environmentObject(appState)

        let detailWidth = AppTheme.Layout.minWindowWidth - AppTheme.Layout.mainSidebarMin
        let hosting = layout(
            view,
            size: CGSize(width: detailWidth, height: AppTheme.Layout.minWindowHeight - 120),
            appState: appState,
            context: "AudioEditorRootView.empty"
        )
        let constrained = NSHostingController(rootView: view).sizeThatFits(in: CGSize(width: detailWidth, height: AppTheme.Layout.minWindowHeight - 120))
        XCTAssertLessThanOrEqual(constrained.width, detailWidth + 0.5, "Audio editor toolbar/timeline must resolve within the detail column width")
        XCTAssertFalse(hosting.fittingSize.width.isNaN)
        // The empty-state prompt is anchored right of the fixed track-header column.
        XCTAssertEqual(MultitrackTimelineView.headerColumnWidth, 186)
        XCTAssertGreaterThan(
            detailWidth - MultitrackTimelineView.headerColumnWidth,
            200,
            "Lane area must remain usable at the minimum window width"
        )
    }

    // MARK: - 4. Compact EditingHistoryView Popover Proportions

    func testEditingHistoryViewCompactPopoverFitsCleanlyWithinLC019() {
        let appState = makeIsolatedAppState()
        let view = EditingHistoryView(coordinator: appState.undoCoordinator)
            .frame(minWidth: 520, idealWidth: 580, maxWidth: 640, minHeight: 340, idealHeight: 400, maxHeight: 480)

        let compactSize = CGSize(width: 580, height: 400)
        let hosting = layout(
            view,
            size: compactSize,
            appState: appState,
            context: "EditingHistoryView.compact"
        )
        let constrained = NSHostingController(rootView: view).sizeThatFits(in: compactSize)
        XCTAssertLessThanOrEqual(constrained.width, 580 + 0.5)
        XCTAssertLessThanOrEqual(constrained.height, 480 + 0.5)
        XCTAssertLessThan(constrained.height, 580, "EditingHistoryView popover must stay compact inside 820x580")
        XCTAssertFalse(hosting.fittingSize.width.isNaN)
    }

    // MARK: - 5. New strings are localized (en + tr)

    func testNewLayoutAuditStringsResolveInEnglishAndTurkish() throws {
        let appBundle = Bundle(for: AppState.self)
        let bundle = appBundle.bundleURL.pathExtension == "app" ? appBundle : Bundle.main
        let expected: [String: String] = [
            "Clear Search": "Aramayı Temizle",
            "Select Audio Output Device": "Ses Çıkış Aygıtını Seç",
            "Prune Unpinned": "Sabitlenmemişleri Temizle",
            "Active Context": "Etkin Bağlam",
            "All Contexts": "Tüm Bağlamlar",
            "Jump Here": "Buraya Atla"
        ]

        if let loctableURL = bundle.url(forResource: "Localizable", withExtension: "loctable") {
            let plist = try XCTUnwrap(NSDictionary(contentsOf: loctableURL) as? [String: Any])
            let enMap = try XCTUnwrap(plist["en"] as? [String: Any])
            let trMap = try XCTUnwrap(plist["tr"] as? [String: Any])
            for (key, tr) in expected {
                XCTAssertEqual(enMap[key] as? String, key)
                XCTAssertEqual(trMap[key] as? String, tr)
            }
            return
        }

        let enBundle = try XCTUnwrap(Bundle(path: try XCTUnwrap(bundle.path(forResource: "en", ofType: "lproj"))))
        let trBundle = try XCTUnwrap(Bundle(path: try XCTUnwrap(bundle.path(forResource: "tr", ofType: "lproj"))))
        for (key, tr) in expected {
            XCTAssertEqual(enBundle.localizedString(forKey: key, value: nil, table: "Localizable"), key)
            XCTAssertEqual(trBundle.localizedString(forKey: key, value: nil, table: "Localizable"), tr)
        }
    }
}
