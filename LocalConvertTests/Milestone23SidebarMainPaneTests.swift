import XCTest
import SwiftUI
import AppKit
import Combine
@testable import LocalConvert

/// Headless Milestone 23 regression suite covering:
/// 1. Preserving the 9 primary `⌘1`–`⌘9` `AppNavigationTab.allCases` (`LC-016`) plus the 4 main-pane sidebar utility tabs.
/// 2. Removing floating sidebar menus, bottom utility strip clutter, and popover chrome in `ContentView.swift` / `SidebarView`.
/// 3. Rendering all 4 new sidebar workspaces (`.reduceFileSize`, `.utilities`, `.captureAndMedia`, `.changes`) and all 5 `UtilityWorkspaceTool` sub-views cleanly at `820x580` (`LC-019`) in Light & Dark modes with zero clipping or sidebar scroll offset.
/// 4. Preserving active `OperationContext` and Undo/Redo state when switching to the `Changes` main-pane sidebar view.
/// 5. English/Turkish localization parity for Milestone 23 strings.
@MainActor
final class Milestone23SidebarMainPaneTests: XCTestCase {

    private var sandbox: TestSandbox!
    private var previousAppState: AppState?

    override func setUp() async throws {
        continueAfterFailure = true
        previousAppState = AppState.shared
        sandbox = try TestSandbox(runID: "M23-SidebarPane-\(UUID().uuidString)")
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

    // MARK: - 1. LC-016 Nine Primary Tabs + Four Utility Sidebar Tabs

    func testAppNavigationTabPreservesLC016NinePrimaryTabsAndExposesFourUtilitySidebarTabs() {
        XCTAssertEqual(AppNavigationTab.allCases.count, 9)
        XCTAssertEqual(AppNavigationTab.primarySidebarTabs.count, 10)
        XCTAssertTrue(AppNavigationTab.primarySidebarTabs.contains(.videoToolbox))
        XCTAssertEqual(
            AppNavigationTab.utilitySidebarTabs,
            [.reduceFileSize, .utilities, .captureAndMedia, .changes]
        )
        XCTAssertEqual(
            AppNavigationTab.sidebarTabs.count,
            AppNavigationTab.primarySidebarTabs.count + AppNavigationTab.utilitySidebarTabs.count
        )
        XCTAssertEqual(AppNavigationTab.sidebarTabs.count, 14)

        let ids = AppNavigationTab.sidebarTabs.map(\.sidebarAccessibilityIdentifier)
        XCTAssertEqual(Set(ids).count, 14, "Every sidebar row must have a unique accessibility identifier")

        for tab in AppNavigationTab.utilitySidebarTabs {
            XCTAssertFalse(tab.localizedTitle.isEmpty)
            XCTAssertFalse(tab.localizedDescription.isEmpty)
            XCTAssertFalse(tab.iconName.isEmpty)
        }
    }

    // MARK: - 2. Zero Floating Sidebar Menus/Popover & 820x580 Scroll-Free Layout

    func testSidebarContainsNoFloatingMenusOrPopoverAndFits820x580WithoutScrollOffset() throws {
        let projectRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let contentViewSource = try String(
            contentsOf: projectRoot.appendingPathComponent("LocalConvert/Features/Home/ContentView.swift"),
            encoding: .utf8
        )

        XCTAssertEqual(ContentView.primaryToolbarIdentifiers, ["toolbar.undo", "toolbar.redo"])
        XCTAssertFalse(contentViewSource.contains("sidebarUtilityFooter"), "Bottom sidebar utility strip must be removed")
        XCTAssertFalse(contentViewSource.contains("sidebar.toolsMenu"), "Floating Tools menu must be removed from sidebar")
        XCTAssertFalse(contentViewSource.contains("sidebar.captureMenu"), "Floating Capture menu must be removed from sidebar")
        XCTAssertFalse(
            contentViewSource.contains(".popover(isPresented: $undoCoordinator.isEditingHistoryPresented"),
            "Floating Editing History popover must be replaced by the main-pane Changes sidebar section"
        )
        XCTAssertTrue(contentViewSource.contains("Section(\"Tools\")"))
        XCTAssertTrue(contentViewSource.contains("ToolsAndUtilitiesWorkspaceView"))
        XCTAssertTrue(contentViewSource.contains("CaptureAndMediaWorkspaceView"))

        let appState = makeIsolatedAppState()

        for appearanceName in [NSAppearance.Name.aqua, NSAppearance.Name.darkAqua] {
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
            window.appearance = NSAppearance(named: appearanceName)
            window.contentViewController = controller
            defer { window.close() }

            window.setContentSize(NSSize(width: 1280, height: 860))
            window.layoutIfNeeded()
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05))
            window.setContentSize(NSSize(width: 820, height: 580))
            window.layoutIfNeeded()
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.1))
            window.layoutIfNeeded()

            let finalHeight = window.contentView?.frame.height ?? 580
            for sub in window.contentView?.subviews ?? [] where sub.frame.width > 1 {
                XCTAssertGreaterThanOrEqual(sub.frame.minY, -0.5, "[\(appearanceName.rawValue)] subview clipped below bottom")
                XCTAssertLessThanOrEqual(sub.frame.maxY, finalHeight + 0.5, "[\(appearanceName.rawValue)] subview clipped above top")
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
                XCTFail("[\(appearanceName.rawValue)] Expected unified sidebar NSTableView with >= \(AppNavigationTab.sidebarTabs.count) rows")
                continue
            }

            XCTAssertEqual(
                scrollView.contentView.bounds.origin.y,
                -scrollView.contentInsets.top,
                accuracy: 1.0,
                "[\(appearanceName.rawValue)] Unified sidebar must fit cleanly at 580pt without vertical scroll offset"
            )
            for row in 0..<tableView.numberOfRows {
                let rowInWin = tableView.convert(tableView.rect(ofRow: row), to: nil)
                XCTAssertGreaterThanOrEqual(rowInWin.minY, 0.0, "[\(appearanceName.rawValue)] row \(row) clipped below bottom")
                XCTAssertLessThanOrEqual(rowInWin.maxY, 580.5, "[\(appearanceName.rawValue)] row \(row) clipped above top")
            }
        }
    }

    // MARK: - 3. All Main-Pane Utility Views Render Cleanly at 820x580 (Light & Dark)

    func testAllFourUtilitySidebarTabsAndAllFiveUtilitiesSubToolsRenderCleanlyAt820x580InLightAndDark() {
        let appState = makeIsolatedAppState()
        let detailSize = NSSize(
            width: AppTheme.Layout.minWindowWidth - AppTheme.Layout.mainSidebarMin,
            height: AppTheme.Layout.minWindowHeight - 52
        )

        func verifyLayout<V: View>(_ view: V, size: NSSize, label: String) {
            for appearanceName in [NSAppearance.Name.aqua, NSAppearance.Name.darkAqua] {
                let scheme: ColorScheme = (appearanceName == .darkAqua) ? .dark : .light
                let host = NSHostingController(
                    rootView: view
                        .frame(width: size.width, height: size.height)
                        .preferredColorScheme(scheme)
                )
                host.view.appearance = NSAppearance(named: appearanceName)
                host.view.frame = NSRect(origin: .zero, size: size)
                host.view.layoutSubtreeIfNeeded()
                XCTAssertFalse(host.view.fittingSize.width.isNaN, "[\(appearanceName.rawValue)] \(label) width NaN")
                XCTAssertFalse(host.view.fittingSize.height.isNaN, "[\(appearanceName.rawValue)] \(label) height NaN")
                XCTAssertLessThanOrEqual(host.view.fittingSize.width, size.width + 0.5, "[\(appearanceName.rawValue)] \(label) overflowed detail width")
                XCTAssertLessThanOrEqual(host.view.fittingSize.height, size.height + 0.5, "[\(appearanceName.rawValue)] \(label) overflowed detail height")
            }
        }

        for tab in AppNavigationTab.utilitySidebarTabs {
            appState.selectedTab = tab
            verifyLayout(
                ContentView(
                    undoCoordinator: appState.undoCoordinator,
                    undoMenu: UndoMenuController.shared,
                    commandPalette: CommandPaletteController.shared,
                    metadataManager: MetadataManager.shared
                )
                .environmentObject(appState),
                size: NSSize(width: AppTheme.Layout.minWindowWidth, height: AppTheme.Layout.minWindowHeight),
                label: "ContentView.\(tab.rawValue)"
            )
        }

        for tool in UtilityWorkspaceTool.allCases {
            verifyLayout(
                ToolsAndUtilitiesWorkspaceView(initialTool: tool)
                    .environmentObject(appState),
                size: detailSize,
                label: "ToolsWorkspace.\(tool.rawValue)"
            )
        }
    }

    // MARK: - 4. Navigating to Changes Preserves Active Editing Context

    func testNavigatingToChangesTabPreservesActiveEditingContext() async {
        let appState = makeIsolatedAppState()
        appState.selectedTab = .convert

        let sampleFile = sandbox.documentsURL.appendingPathComponent("note.txt")
        try? Data("hello".utf8).write(to: sampleFile, options: .atomic)
        let cmd = DroppedFilesUndoCommand(
            operationType: .queueAddFiles,
            title: "Add 1 file",
            beforeFiles: [],
            afterFiles: [],
            applyFiles: { _ in }
        )
        await appState.undoCoordinator.record(cmd)

        XCTAssertEqual(appState.undoCoordinator.activeContext, .convert)
        XCTAssertTrue(appState.undoCoordinator.canUndo)

        // Switching to the main-pane Changes section must keep `.convert` active for Undo/Redo & filtering.
        appState.selectedTab = .changes
        try? await Task.sleep(for: .milliseconds(25))

        XCTAssertEqual(appState.undoCoordinator.activeContext, .convert)
        XCTAssertTrue(appState.undoCoordinator.canUndo)
    }

    // MARK: - 5. Localization Parity (en + tr)

    func testMilestone23LocalizationParityEnAndTr() throws {
        let projectRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let catalogURL = projectRoot.appendingPathComponent("LocalConvert/Resources/Localizable.xcstrings")
        let data = try Data(contentsOf: catalogURL)
        let json = try XCTUnwrap(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        let strings = try XCTUnwrap(json["strings"] as? [String: [String: Any]])

        let requiredKeys = [
            "Tools",
            "Reduce File Size",
            "Tools & Utilities",
            "Capture & Media",
            "Changes",
            "Clean up folders, find duplicates, inspect archives, format text, and generate QR codes",
            "Open Media Viewer, capture screen to markup or OCR, or record a voice memo",
            "Inspect reversible Undo/Redo editing history across modules",
            "Folder Cleanup",
            "Duplicates",
            "Archive & Text",
            "QR Code",
            "Shortcuts",
            "Open Media Viewer, capture screen to markup or OCR, or record a voice memo — 100% offline.",
            "Media Viewer",
            "Inspect images, PDFs, audio, and video or drop a file here to annotate locally.",
            "Open Media Viewer...",
            "Or drop any image, video, audio, or PDF file onto this card.",
            "Take a screenshot with an optional timer and open it immediately in Media Viewer.",
            "Recognize text on screen locally with Apple Vision and copy to clipboard.",
            "Voice Memo Recorder",
            "Record an on-device .m4a voice memo and queue it for conversion or transcription.",
            "Recording"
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
