import XCTest
import SwiftUI
import AppKit
import Combine
@testable import LocalConvert

/// Headless Milestone 21 regression suite verifying:
/// 1. Minimal Undo/Redo-only trailing toolbar (`toolbar.undo`, `toolbar.redo`), with no floating Tools / Media / Editing History items.
/// 2. Organized 4-row sidebar utility footer fitting cleanly at 820x580 (LC-019) in Light & Dark modes without clipping or scroll offset.
/// 3. Sidebar-relocated sheet/controller triggers and modal Escape blocking.
/// 4. English/Turkish localization parity for all Milestone 21 strings.
@MainActor
final class Milestone21SidebarMenusTests: XCTestCase {

    private var sandbox: TestSandbox!
    private var previousAppState: AppState?

    override func setUp() async throws {
        continueAfterFailure = true
        previousAppState = AppState.shared
        sandbox = try TestSandbox(runID: "M21-SidebarMenus-\(UUID().uuidString)")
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

    private func collectAccessibilityIdentifiers(in root: NSView) -> Set<String> {
        var ids = Set<String>()
        var visited = Set<ObjectIdentifier>()
        var stack: [AnyObject] = [root]

        while let obj = stack.popLast() {
            let oid = ObjectIdentifier(obj)
            guard visited.insert(oid).inserted else { continue }

            if let view = obj as? NSView {
                let id = view.accessibilityIdentifier()
                if !id.isEmpty { ids.insert(id) }
                stack.append(contentsOf: view.subviews)
                if let accChildren = view.accessibilityChildren() {
                    stack.append(contentsOf: accChildren.map { $0 as AnyObject })
                }
            } else if let elem = obj as? NSAccessibilityElement {
                if let id = elem.accessibilityIdentifier(), !id.isEmpty { ids.insert(id) }
                if let accChildren = elem.accessibilityChildren() {
                    stack.append(contentsOf: accChildren.map { $0 as AnyObject })
                }
            }
        }
        return ids
    }

    // MARK: - 1. Minimal Trailing Toolbar (Undo/Redo Only)

    func testTopToolbarContainsOnlyUndoAndRedoPrimaryActions() throws {
        XCTAssertEqual(ContentView.primaryToolbarIdentifiers, ["toolbar.undo", "toolbar.redo"])

        let appState = makeIsolatedAppState()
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
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.12))
        window.layoutIfNeeded()
        defer { window.close() }

        let allIDs = window.contentView?.superview.map { collectAccessibilityIdentifiers(in: $0) } ?? []
        XCTAssertFalse(allIDs.contains("toolbar.toolsMenu"), "Tools menu must be relocated out of top toolbar")
        XCTAssertFalse(allIDs.contains("toolbar.mediaViewer"), "Media Viewer button must be relocated out of top toolbar")
        XCTAssertFalse(allIDs.contains("toolbar.editingHistory"), "Editing History button must be relocated out of top toolbar")

        let toolbarIDs = allIDs.filter { $0.hasPrefix("toolbar.") }
        if !toolbarIDs.isEmpty {
            XCTAssertTrue(toolbarIDs.isSubset(of: Set(["toolbar.undo", "toolbar.redo"])), "Unexpected trailing toolbar items: \(toolbarIDs)")
        }

        let projectRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let contentViewURL = projectRoot
            .appendingPathComponent("LocalConvert", isDirectory: true)
            .appendingPathComponent("Features", isDirectory: true)
            .appendingPathComponent("Home", isDirectory: true)
            .appendingPathComponent("ContentView.swift", isDirectory: false)
        let source = try String(contentsOf: contentViewURL, encoding: .utf8)

        XCTAssertTrue(source.contains(".accessibilityIdentifier(\"toolbar.undo\")"), "Top toolbar must preserve Undo identifier")
        XCTAssertTrue(source.contains(".accessibilityIdentifier(\"toolbar.redo\")"), "Top toolbar must preserve Redo identifier")
        XCTAssertFalse(source.contains("toolbar.toolsMenu"), "Tools menu must be relocated out of top toolbar")
        XCTAssertFalse(source.contains("toolbar.mediaViewer"), "Media Viewer button must be relocated out of top toolbar")
        XCTAssertFalse(source.contains("toolbar.editingHistory"), "Editing History button must be relocated out of top toolbar")
        XCTAssertTrue(source.contains("config.visibleUtilityTabs"), "Sidebar should render utility tabs via SidebarConfiguration as real main-pane sections")
        XCTAssertTrue(source.contains("Section(\"Tools\")"), "Sidebar should group utility tabs in the native Tools section")
        XCTAssertEqual(SidebarConfiguration.defaultConfiguration.visibleUtilityTabs, AppNavigationTab.utilitySidebarTabs, "Default SidebarConfiguration must include all utility sidebar tabs")
        XCTAssertFalse(source.contains("sidebar.toolsMenu"), "Floating sidebar.toolsMenu should be removed")
        XCTAssertFalse(source.contains("sidebar.captureMenu"), "Floating sidebar.captureMenu should be removed")
        XCTAssertEqual(AppNavigationTab.reduceFileSize.sidebarAccessibilityIdentifier, "sidebar.tab.reduce_file_size")
        XCTAssertEqual(AppNavigationTab.utilities.sidebarAccessibilityIdentifier, "sidebar.tab.tools_and_utilities")
        XCTAssertEqual(AppNavigationTab.captureAndMedia.sidebarAccessibilityIdentifier, "sidebar.tab.capture_and_media")
        XCTAssertEqual(AppNavigationTab.changes.sidebarAccessibilityIdentifier, "sidebar.tab.changes")
    }

    // MARK: - 2. Sidebar Utility Footer 820x580 Bounds & Zero Scroll Offset (Light & Dark)

    func testSidebarUtilityFooterFitsWithoutClippingOrScrollOffsetAt820x580InLightAndDark() {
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

            window.setContentSize(NSSize(width: 820, height: 580))
            window.layoutIfNeeded()
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.08))
            window.layoutIfNeeded()
            let initialHeight = window.contentView?.frame.height ?? 580

            // Expand then shrink back to 820x580
            window.setContentSize(NSSize(width: 1280, height: 860))
            window.layoutIfNeeded()
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.06))
            window.layoutIfNeeded()

            window.setContentSize(NSSize(width: 820, height: 580))
            window.layoutIfNeeded()
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.1))
            window.layoutIfNeeded()

            let finalHeight = window.contentView?.frame.height ?? 580
            XCTAssertEqual(finalHeight, initialHeight, accuracy: 1.0)

            for sub in window.contentView?.subviews ?? [] where sub.frame.width > 1 {
                XCTAssertGreaterThanOrEqual(sub.frame.minY, -0.5, "[\(appearanceName.rawValue)] subview clipped at bottom")
                XCTAssertLessThanOrEqual(sub.frame.maxY, finalHeight + 0.5, "[\(appearanceName.rawValue)] subview clipped at top")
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
                XCTFail("[\(appearanceName.rawValue)] Expected unified sidebar NSTableView")
                continue
            }

            XCTAssertEqual(
                scrollView.contentView.bounds.origin.y,
                -scrollView.contentInsets.top,
                accuracy: 1.0,
                "[\(appearanceName.rawValue)] Sidebar list must not scroll vertically at 580pt"
            )
            XCTAssertGreaterThanOrEqual(tableView.numberOfRows, AppNavigationTab.sidebarTabs.count)
            for row in 0..<tableView.numberOfRows {
                let rowInWin = tableView.convert(tableView.rect(ofRow: row), to: nil)
                XCTAssertGreaterThanOrEqual(rowInWin.minY, 0.0, "[\(appearanceName.rawValue)] row \(row) clipped below bottom")
                XCTAssertLessThanOrEqual(rowInWin.maxY, 580.5, "[\(appearanceName.rawValue)] row \(row) clipped above top")
            }

            // Standalone SidebarView layout check with zero publish cycles
            var publishCount = 0
            let cancel = appState.objectWillChange.sink { _ in publishCount += 1 }
            let sidebar = SidebarView(
                initialTab: .convert,
                undoCoordinator: appState.undoCoordinator,
                preferredColorScheme: appearanceName == .darkAqua ? .dark : .light
            )
            .environmentObject(appState)
            let host = NSHostingView(rootView: sidebar)
            host.appearance = NSAppearance(named: appearanceName)
            host.frame = NSRect(origin: .zero, size: CGSize(width: AppTheme.Layout.mainSidebarMin, height: AppTheme.Layout.minWindowHeight - 52))
            host.layoutSubtreeIfNeeded()
            cancel.cancel()

            XCTAssertEqual(publishCount, 0)
            XCTAssertFalse(host.fittingSize.width.isNaN || host.fittingSize.height.isNaN)
            XCTAssertLessThanOrEqual(host.fittingSize.width, 820)
        }
    }

    // MARK: - 3. Relocated Controllers & Sidebar Editing History

    func testSidebarRelocatedControllersAndEditingHistoryTriggerCleanly() {
        let undo = UndoRedoCoordinator(
            journalDirectoryURL: sandbox.undoHistoryURL,
            artifactManager: RecoveryArtifactManager(baseDirectoryURL: sandbox.recoveryArtifactsURL)
        )
        let reduceController = ReduceFileSizeSheetController()
        let folderController = FolderSpaceAnalyzerSheetController()
        let duplicateController = DuplicateFinderSheetController()
        let textController = TextAndArchiveUtilityController()
        let qrController = QuickQRGeneratorController()
        let shortcutsController = KeyboardShortcutsSheetController()

        reduceController.open(urls: [])
        XCTAssertTrue(reduceController.isPresented)
        XCTAssertTrue(LocalConvertApp.isModalEscapeBlocked(
            monitorBlocked: false,
            isMediaViewerPresented: false,
            isShortcutsPresented: false,
            isQuickQRPresented: false,
            isDuplicateFinderPresented: false,
            isTextAndArchivePresented: false,
            isFolderAnalyzerPresented: false,
            isReduceFileSizePresented: reduceController.isPresented
        ))
        reduceController.dismiss()
        XCTAssertFalse(reduceController.isPresented)

        folderController.open(directoryURL: nil)
        XCTAssertTrue(folderController.isPresented)
        folderController.dismiss()
        XCTAssertFalse(folderController.isPresented)

        duplicateController.open(directoryURL: nil)
        XCTAssertTrue(duplicateController.isPresented)
        duplicateController.dismiss()
        XCTAssertFalse(duplicateController.isPresented)

        textController.open(mode: .archive)
        XCTAssertTrue(textController.isPresented)
        XCTAssertEqual(textController.selectedMode, .archive)
        textController.open(mode: .textTools)
        XCTAssertEqual(textController.selectedMode, .textTools)
        textController.dismiss()
        XCTAssertFalse(textController.isPresented)

        qrController.open()
        XCTAssertTrue(qrController.isPresented)
        qrController.dismiss()
        XCTAssertFalse(qrController.isPresented)

        shortcutsController.open()
        XCTAssertTrue(shortcutsController.isPresented)
        shortcutsController.dismiss()
        XCTAssertFalse(shortcutsController.isPresented)

        undo.toggleEditingHistory(from: .sidebar)
        XCTAssertTrue(undo.isEditingHistoryPresented)
        XCTAssertEqual(undo.editingHistoryPresentationSource, .sidebar)
        undo.dismissEditingHistory()
        XCTAssertFalse(undo.isEditingHistoryPresented)
    }

    // MARK: - 4. Localization Parity (en + tr)

    func testMilestone21LocalizationStringsHaveEnglishAndTurkishParity() throws {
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
            "Tools & Utilities",
            "Capture & Media",
            "Archive & Text",
            "Media Viewer...",
            "Open Tools & Utilities",
            "Open Capture & Media",
            "Shrink audio, images, PDFs, videos, or package into a Shareable ZIP",
            "Compress, clean up folders, find duplicates, inspect archives, and convert text or QR",
            "Open Media Viewer, capture screen to markup or OCR, or record a voice memo"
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
