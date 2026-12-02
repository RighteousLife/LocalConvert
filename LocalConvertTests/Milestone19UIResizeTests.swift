import XCTest
import SwiftUI
import AppKit
import Combine
@testable import LocalConvert

/// Headless Milestone 19 regression suite covering window resize transitions (820x580 <-> 1280x860),
/// sidebar Changes / Editing History access without 580pt clipping, AudioWorkspace 3-pane shrink behavior,
/// global feedback toast, modal Escape blocking, and en/tr localization parity.
@MainActor
final class Milestone19UIResizeTests: XCTestCase {

    private var sandbox: TestSandbox!
    private var previousAppState: AppState?

    override func setUp() async throws {
        continueAfterFailure = true
        previousAppState = AppState.shared
        sandbox = try TestSandbox(runID: "M19-UIResize-\(UUID().uuidString)")
        AppStoragePaths.setTestOverrides(
            sandboxRoot: sandbox.rootURL,
            defaultsSuiteName: sandbox.userDefaultsSuiteName
        )
    }

    override func tearDown() async throws {
        AppStoragePaths.clearTestOverrides()
        AppState.shared = previousAppState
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

    private func layoutHosting<V: View>(_ view: V, size: CGSize, appState: AppState, context: String) -> NSHostingView<V> {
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

    // MARK: - 1. Window Resize Transitions (820x580 -> 1280x860 -> 820x580)

    func testWindowResizeTransitionsAcrossAllTabsPreserveSidebarAndBounds() {
        func verifyResizeCycle(tab: AppNavigationTab) {
            let context = "tab=\(tab.rawValue)"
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
            defer { window.close() }

            // Start at 820x580
            window.setContentSize(NSSize(width: 820, height: 580))
            window.layoutIfNeeded()
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.08))
            window.layoutIfNeeded()
            let initialContentHeight = window.contentView?.frame.height ?? 580

            // Expand to 1280x860
            window.setContentSize(NSSize(width: 1280, height: 860))
            window.layoutIfNeeded()
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.08))
            window.layoutIfNeeded()
            let expandedWidth = window.contentView?.frame.width ?? 0
            let expandedHeight = window.contentView?.frame.height ?? 0
            XCTAssertGreaterThanOrEqual(expandedWidth, 1279.0, "[\(context)] Window width must expand to 1280pt")
            XCTAssertGreaterThanOrEqual(expandedHeight, 859.0, "[\(context)] Window height must expand to 860pt")

            // Shrink back to minimum 820x580 (LC-019)
            window.setContentSize(NSSize(width: 820, height: 580))
            window.layoutIfNeeded()
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.12))
            window.layoutIfNeeded()

            let contentHeight = window.contentView?.frame.height ?? 580
            let contentWidth = window.contentView?.frame.width ?? 820
            XCTAssertEqual(contentWidth, 820, accuracy: 1.0, "[\(context)] Window width must shrink cleanly back to 820pt")
            XCTAssertEqual(contentHeight, initialContentHeight, accuracy: 1.0, "[\(context)] Window height must shrink cleanly back to initial 820x580 height without inflation")

            for sub in window.contentView?.subviews ?? [] {
                if sub.frame.width > 1 {
                    XCTAssertGreaterThanOrEqual(
                        sub.frame.minY,
                        -0.5,
                        "[\(context)] Subview clipped below bottom after resize cycle: \(sub.frame)"
                    )
                    XCTAssertLessThanOrEqual(
                        sub.frame.maxY,
                        contentHeight + 0.5,
                        "[\(context)] Subview overflowed above top after resize cycle: \(sub.frame)"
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
                XCTFail("[\(context)] Expected unified sidebar NSTableView after resize cycle")
                return
            }

            XCTAssertEqual(
                scrollView.contentView.bounds.origin.y,
                -scrollView.contentInsets.top,
                accuracy: 1.0,
                "[\(context)] Sidebar must not gain scroll offset after resize cycle"
            )
            XCTAssertGreaterThanOrEqual(tableView.numberOfRows, AppNavigationTab.sidebarTabs.count)
            for row in 0..<tableView.numberOfRows {
                let rowInWin = tableView.convert(tableView.rect(ofRow: row), to: nil)
                XCTAssertGreaterThanOrEqual(rowInWin.minY, 0.0, "[\(context)] Sidebar row \(row) clipped below bottom: \(rowInWin)")
                XCTAssertLessThanOrEqual(rowInWin.maxY, 580.5, "[\(context)] Sidebar row \(row) clipped above top: \(rowInWin)")
            }
        }

        for tab in AppNavigationTab.allCases {
            verifyResizeCycle(tab: tab)
        }
    }

    // MARK: - 2. Sidebar Editing History Access & Source Coordination

    func testSidebarEditingHistoryToggleAndPresentationSourceCoordination() {
        let appState = makeIsolatedAppState()
        let undo = appState.undoCoordinator

        XCTAssertFalse(undo.isEditingHistoryPresented)
        XCTAssertEqual(undo.totalActiveHistoryCountAllContexts(), 0)

        // Open from sidebar footer
        undo.toggleEditingHistory(from: .sidebar)
        XCTAssertTrue(undo.isEditingHistoryPresented)
        XCTAssertEqual(undo.editingHistoryPresentationSource, .sidebar)

        // Toggling from toolbar switches anchor while keeping timeline presented
        undo.toggleEditingHistory(from: .toolbar)
        XCTAssertTrue(undo.isEditingHistoryPresented)
        XCTAssertEqual(undo.editingHistoryPresentationSource, .toolbar)

        // Toggling from toolbar again closes it
        undo.toggleEditingHistory(from: .toolbar)
        XCTAssertFalse(undo.isEditingHistoryPresented)

        // Re-open from sidebar then dismiss cleanly
        undo.toggleEditingHistory(from: .sidebar)
        XCTAssertTrue(undo.isEditingHistoryPresented)
        undo.dismissEditingHistory()
        XCTAssertFalse(undo.isEditingHistoryPresented)

        // Verify SidebarView renders cleanly in Light & Dark at 580pt height without overflow
        for appearanceName in [NSAppearance.Name.aqua, NSAppearance.Name.darkAqua] {
            let sidebar = SidebarView(
                initialTab: .convert,
                undoCoordinator: undo,
                preferredColorScheme: appearanceName == .darkAqua ? .dark : .light
            )
            .environmentObject(appState)

            let hosting = layoutHosting(
                sidebar,
                size: CGSize(width: AppTheme.Layout.mainSidebarMin, height: AppTheme.Layout.minWindowHeight - 52),
                appState: appState,
                context: "SidebarView.\(appearanceName.rawValue)"
            )
            hosting.appearance = NSAppearance(named: appearanceName)
            hosting.layoutSubtreeIfNeeded()
            XCTAssertLessThanOrEqual(hosting.fittingSize.width, 820)
        }
    }

    // MARK: - 3. AudioWorkspace 3-Pane Resize Transition (with Inspector Open)

    func testAudioWorkspaceThreePaneWithInspectorResizesCleanlyBetween820And1280() {
        let appState = makeIsolatedAppState()
        appState.audioWorkspace.isInspectorVisible = true

        for appearanceName in [NSAppearance.Name.aqua, NSAppearance.Name.darkAqua] {
            let rootView = AudioWorkspaceRootView(
                coordinator: appState.audioWorkspace,
                editorStore: appState.audioEditorStore,
                undoCoordinator: appState.undoCoordinator,
                undoMenu: UndoMenuController.shared
            ) {
                AudioToolboxView(hideEmbeddedAudioEditor: true)
            }
            .environmentObject(appState)
            .frame(minWidth: 0, maxWidth: .infinity, maxHeight: .infinity)

            let controller = NSHostingController(rootView: rootView)
            let detailWidth = AppTheme.Layout.minWindowWidth - AppTheme.Layout.mainSidebarMin
            let window = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: detailWidth, height: 580),
                styleMask: [.titled, .closable, .resizable],
                backing: .buffered,
                defer: false
            )
            window.isReleasedWhenClosed = false
            window.appearance = NSAppearance(named: appearanceName)
            window.contentViewController = controller
            defer { window.close() }

            window.setContentSize(NSSize(width: 1100, height: 820))
            window.layoutIfNeeded()
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05))

            window.setContentSize(NSSize(width: detailWidth, height: 580))
            window.layoutIfNeeded()
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05))

            let finalSize = window.contentView?.frame.size ?? .zero
            XCTAssertLessThanOrEqual(finalSize.width, detailWidth + 1.0, "[\(appearanceName.rawValue)] 3-pane AudioWorkspace must shrink cleanly back to \(detailWidth)pt")
            XCTAssertLessThanOrEqual(finalSize.height, 581.0, "[\(appearanceName.rawValue)] AudioWorkspace must not inflate above 580pt")
        }
    }

    // MARK: - 4. Global Feedback Toast & Modal Escape Blocking

    func testGlobalFeedbackToastAndFolderAnalyzerEscapeBlocking() {
        XCTAssertTrue(
            LocalConvertApp.isModalEscapeBlocked(
                monitorBlocked: false,
                isMediaViewerPresented: false,
                isShortcutsPresented: false,
                isQuickQRPresented: false,
                isDuplicateFinderPresented: false,
                isTextAndArchivePresented: false,
                isFolderAnalyzerPresented: true
            )
        )
        XCTAssertFalse(
            LocalConvertApp.isModalEscapeBlocked(
                monitorBlocked: false,
                isMediaViewerPresented: false,
                isShortcutsPresented: false,
                isQuickQRPresented: false,
                isDuplicateFinderPresented: false,
                isTextAndArchivePresented: false,
                isFolderAnalyzerPresented: false
            )
        )

        let appState = makeIsolatedAppState()
        appState.selectedTab = .history
        appState.dropFeedbackText = "Copied path for \"demo.m4a\""

        for appearanceName in [NSAppearance.Name.aqua, NSAppearance.Name.darkAqua] {
            let contentView = ContentView(
                undoCoordinator: appState.undoCoordinator,
                undoMenu: UndoMenuController.shared,
                commandPalette: CommandPaletteController.shared,
                metadataManager: MetadataManager.shared
            )
            .environmentObject(appState)
            .frame(width: 820, height: 580)

            let hosting = layoutHosting(
                contentView,
                size: CGSize(width: 820, height: 580),
                appState: appState,
                context: "ContentView.toast.\(appearanceName.rawValue)"
            )
            hosting.appearance = NSAppearance(named: appearanceName)
            hosting.layoutSubtreeIfNeeded()
            XCTAssertLessThanOrEqual(hosting.fittingSize.width, 820.5)
            XCTAssertLessThanOrEqual(hosting.fittingSize.height, 580.5)
        }
    }

    // MARK: - 5. Localization Parity (en + tr)

    func testMilestone19LocalizationKeysHaveEnglishAndTurkishParity() throws {
        let projectRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let catalogURL = projectRoot
            .appendingPathComponent("LocalConvert", isDirectory: true)
            .appendingPathComponent("Resources", isDirectory: true)
            .appendingPathComponent("Localizable.xcstrings", isDirectory: false)
        let data = try Data(contentsOf: catalogURL)
        let json = try XCTUnwrap(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        let strings = try XCTUnwrap(json["strings"] as? [String: [String: Any]])

        let requiredKeys = [
            "Changes",
            "Editing History & Undo/Redo (⌥⌘Z)",
            "Changes — Editing History",
            "Dismiss notification",
            "Completed",
            "Clip",
            "Effects",
            "Markers",
            "Analysis",
            "Waveform Editor",
            "Audio Tools",
            "Convert & Codec",
            "Quick Trim & Segments",
            "Audio Editor 2.0",
            "Merge Audio",
            "Adjust & Effects",
            "Tags & Cover Art",
            "Spotify Compatibility"
        ]

        for key in requiredKeys {
            let entry = try XCTUnwrap(strings[key], "Missing xcstrings key '\(key)'")
            let locs = try XCTUnwrap(entry["localizations"] as? [String: Any])
            for lang in ["en", "tr"] {
                let unit = (locs[lang] as? [String: Any])?["stringUnit"] as? [String: Any]
                XCTAssertEqual(unit?["state"] as? String, "translated", "Missing translated state for \(key) (\(lang))")
                let val = unit?["value"] as? String ?? ""
                XCTAssertFalse(val.isEmpty, "Empty value for \(key) (\(lang))")
            }
        }
    }
}
