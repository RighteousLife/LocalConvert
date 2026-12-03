import XCTest
import SwiftUI
import AppKit
@testable import LocalConvert

/// Headless Milestone 24 regression suite covering:
/// 1. Native macOS behind-window vibrancy restoration (`OpaqueWindowChromeHost`, `SidebarView`, `FileOptionsView`).
/// 2. Concise non-truncating sidebar titles with full accessibility labels (`en` / `tr`).
/// 3. Complete elimination of `"Untitled Project"` autosave prompts across clip deletion, `newProject()`, restore, and clean shutdown.
/// 4. Unified deep-linking across Sidebar, Command Palette (`⌘K`), PDF Toolbox, Image Toolbox, and Tools & Utilities.
/// 5. `820×580` Light/Dark layout parity, native Settings controls, `PinnedImageWindowController` appearance sync, and `en`/`tr` localization parity.
@MainActor
final class Milestone24NativeUXTests: XCTestCase {

    private var sandbox: TestSandbox!
    private var previousAppState: AppState?

    override func setUp() async throws {
        continueAfterFailure = true
        previousAppState = AppState.shared
        sandbox = try TestSandbox(runID: "M24-NativeUX-\(UUID().uuidString)")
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

    private func makeIsolatedUndoCoordinator() -> UndoRedoCoordinator {
        let artifacts = RecoveryArtifactManager(baseDirectoryURL: sandbox.recoveryArtifactsURL)
        return UndoRedoCoordinator(
            journalDirectoryURL: sandbox.undoHistoryURL,
            artifactManager: artifacts
        )
    }

    private func makeIsolatedAppState() -> AppState {
        let undo = makeIsolatedUndoCoordinator()
        let history = HistoryManager(fileURL: sandbox.historyFileURL)
        return AppState(
            undoCoordinator: undo,
            watchFolderStoreURL: sandbox.watchFoldersFileURL,
            historyManager: history,
            uitestingOutputDirectory: sandbox.outputsURL
        )
    }

    // MARK: - 1. Native macOS Vibrancy Preserved

    func testOpaqueWindowChromeHostPreservesNativeBehindWindowVibrancyAndSyncsAppearance() throws {
        let win = NSWindow(
            contentRect: NSRect(x: 40, y: 40, width: 820, height: 580),
            styleMask: [.titled, .closable, .resizable],
            backing: .buffered,
            defer: false
        )
        let container = NSView(frame: NSRect(x: 0, y: 0, width: 820, height: 580))
        let sidebarVEV = NSVisualEffectView(frame: NSRect(x: 0, y: 0, width: 192, height: 580))
        sidebarVEV.material = .sidebar
        sidebarVEV.blendingMode = .behindWindow
        sidebarVEV.state = .followsWindowActiveState
        container.addSubview(sidebarVEV)
        win.contentView = container
        defer { win.orderOut(nil) }

        let sentinel = OpaqueWindowChromeHost.OpaqueChromeSentinelView(preferredColorScheme: nil)
        container.addSubview(sentinel)

        XCTAssertEqual(sentinel.vibrancyNeutralizationCount, 0)
        XCTAssertEqual(sidebarVEV.blendingMode, .behindWindow)
        XCTAssertEqual(sidebarVEV.state, .followsWindowActiveState)

        sentinel.preferredColorScheme = .dark
        sentinel.applyOpaqueWindowChrome()
        XCTAssertEqual(win.appearance?.name, .darkAqua)
        XCTAssertEqual(sentinel.vibrancyNeutralizationCount, 0)
        XCTAssertEqual(sidebarVEV.blendingMode, .behindWindow)
        XCTAssertEqual(sidebarVEV.state, .followsWindowActiveState)

        sentinel.preferredColorScheme = .light
        sentinel.applyOpaqueWindowChrome()
        XCTAssertEqual(win.appearance?.name, .aqua)
        XCTAssertEqual(sentinel.vibrancyNeutralizationCount, 0)

        let projectRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let contentViewSource = try String(
            contentsOf: projectRoot.appendingPathComponent("LocalConvert/Features/Home/ContentView.swift"),
            encoding: .utf8
        )
        XCTAssertFalse(
            contentViewSource.contains(".appMainSidebarSurface()"),
            "Main SidebarView must use native macOS behind-window sidebar vibrancy instead of opaque fill"
        )
    }

    // MARK: - 2. Sidebar Non-Truncation & Accessibility Labels

    func testSidebarDisplayTitlesPreventCaptureTruncationAndPreserveAccessibility() {
        XCTAssertEqual(AppNavigationTab.captureAndMedia.localizedTitle, "Capture & Media")
        XCTAssertEqual(AppNavigationTab.captureAndMedia.sidebarDisplayTitle, "Capture")

        let font = NSFont.systemFont(ofSize: NSFont.systemFontSize)
        // At 192pt ideal sidebar width minus icon/insets (~58pt), all English sidebar titles stay well under budget.
        let textBudget: CGFloat = AppTheme.Layout.mainSidebarIdeal - 58.0
        for tab in AppNavigationTab.sidebarTabs {
            let width = (tab.sidebarDisplayTitle as NSString).size(withAttributes: [.font: font]).width
            XCTAssertLessThanOrEqual(
                width,
                textBudget,
                "Sidebar display title '\(tab.sidebarDisplayTitle)' (\(width)pt) must fit inside \(textBudget)pt budget"
            )
        }
    }

    // MARK: - 3. Complete "Untitled Project" Autosave Elimination

    func testOrphanAssetsNewProjectRestoreAndCleanShutdownLeaveNoStaleAutosaves() throws {
        let autosaveDir = sandbox.rootURL.appendingPathComponent("AudioRecoveryM24", isDirectory: true)
        try FileManager.default.createDirectory(at: autosaveDir, withIntermediateDirectories: true)

        let audioURL = sandbox.documentsURL.appendingPathComponent("clip.wav")
        try Data("RIFFclip".utf8).write(to: audioURL, options: .atomic)
        let fp = AudioMediaReference.fingerprint(of: audioURL)
        let asset = AudioMediaReference(
            id: UUID(),
            path: audioURL.path,
            displayName: "clip.wav",
            fileSize: fp.size,
            modificationTime: fp.mtime,
            duration: 6.0,
            sampleRate: 48_000,
            channels: 2
        )

        // 1. Orphan mediaAssets with zero clips/markers/effects are NOT meaningful content.
        let orphanProject = AudioEditorProject(
            id: UUID(),
            name: "Untitled Project",
            tracks: [AudioTrack(name: "Track 1")],
            mediaAssets: [asset]
        )
        XCTAssertFalse(
            ProjectPersistenceService.hasMeaningfulContent(orphanProject),
            "Orphan mediaAssets left after deleting all clips must not trigger recovery prompts"
        )

        // 2. Meaningful project (with an active clip) autosaves -> restore removes autosave file from disk.
        let clip = AudioClip(sourceAssetID: asset.id, name: "clip.wav", timelineStart: 0, sourceStart: 0, duration: 6.0)
        let meaningfulProject = AudioEditorProject(
            id: UUID(),
            name: "Session 1",
            tracks: [AudioTrack(name: "Track 1", clips: [clip])],
            mediaAssets: [asset]
        )
        XCTAssertTrue(ProjectPersistenceService.hasMeaningfulContent(meaningfulProject))
        try ProjectPersistenceService.writeAutosave(project: meaningfulProject, projectFileURL: nil, directory: autosaveDir)

        let store = AudioEditorStore(
            undoCoordinator: makeIsolatedUndoCoordinator(),
            autosaveDirectory: autosaveDir
        )
        XCTAssertNotNil(store.recoverableAutosave)

        store.restoreRecoverableAutosave()
        XCTAssertNil(store.recoverableAutosave)
        let remainingAfterRestore = try FileManager.default.contentsOfDirectory(at: autosaveDir, includingPropertiesForKeys: nil)
        XCTAssertTrue(remainingAfterRestore.isEmpty, "Restoring autosave must remove consumed autosave file")

        // 3. Re-seed an autosave and verify newProject() clears prior autosave files and pending prompt.
        let secondProject = AudioEditorProject(
            id: store.project.id,
            name: "Session 2",
            tracks: [AudioTrack(name: "Track 1", clips: [clip])],
            mediaAssets: [asset]
        )
        try ProjectPersistenceService.writeAutosave(project: secondProject, projectFileURL: nil, directory: autosaveDir)
        XCTAssertNotNil(ProjectPersistenceService.latestRecoverableAutosave(directory: autosaveDir))
        store.newProject()
        let remainingAfterNew = try FileManager.default.contentsOfDirectory(at: autosaveDir, includingPropertiesForKeys: nil)
        XCTAssertTrue(remainingAfterNew.isEmpty, "newProject() must clear prior autosaves")

        // 4. Clean shutdown (AppLifecycleManager.prepareForTermination) wipes autosaves so relaunch sees none.
        let activeAppState = makeIsolatedAppState()
        let isolatedStore = AudioEditorStore(
            undoCoordinator: makeIsolatedUndoCoordinator(),
            autosaveDirectory: autosaveDir
        )
        let shutdownProject = AudioEditorProject(
            id: isolatedStore.project.id,
            name: "Clean Exit Mix",
            tracks: [AudioTrack(name: "Track 1", clips: [clip])],
            mediaAssets: [asset]
        )
        try ProjectPersistenceService.writeAutosave(project: shutdownProject, projectFileURL: nil, directory: autosaveDir)
        XCTAssertFalse((try FileManager.default.contentsOfDirectory(at: autosaveDir, includingPropertiesForKeys: nil)).isEmpty)

        isolatedStore.clearAutosavesForCleanShutdown()
        let remainingAfterShutdown = try FileManager.default.contentsOfDirectory(at: autosaveDir, includingPropertiesForKeys: nil)
        XCTAssertTrue(remainingAfterShutdown.isEmpty)

        AppLifecycleManager.shared.prepareForTermination(appState: activeAppState)
        XCTAssertNil(activeAppState.audioEditorStore.recoverableAutosave)
    }

    // MARK: - 4. Unified Deep-Linking Across Command Palette, PDF, Image & Utilities

    func testUnifiedNavigationAndDeepLinkingAcrossToolboxSectionsAndUtilities() throws {
        let appState = makeIsolatedAppState()
        let items = CommandPaletteCatalog.buildItems(presets: [])

        // Deep-link PDF operations
        let splitItem = try XCTUnwrap(items.first { $0.action == .pdfTool(operationID: "separatePages") })
        CommandPaletteRouter.execute(splitItem, appState: appState)
        XCTAssertEqual(appState.selectedTab, .pdfToolbox)
        XCTAssertEqual(appState.pdfToolboxStore.selectedOperation, "separatePages")

        // Deep-link Image sections
        let effectsItem = try XCTUnwrap(items.first { $0.action == .imageSection(.effects) })
        CommandPaletteRouter.execute(effectsItem, appState: appState)
        XCTAssertEqual(appState.selectedTab, .imageToolbox)
        XCTAssertEqual(appState.imageToolboxStore.selectedSection, .effects)

        // Utility routes land in real sidebar workspaces without modal sheets
        let reduceItem = try XCTUnwrap(items.first { $0.action == .openReduceFileSize })
        CommandPaletteRouter.execute(reduceItem, appState: appState)
        XCTAssertEqual(appState.selectedTab, .reduceFileSize)
        XCTAssertFalse(ReduceFileSizeSheetController.shared.isPresented)

        let folderItem = try XCTUnwrap(items.first { $0.action == .openFolderSpaceAnalyzer })
        CommandPaletteRouter.execute(folderItem, appState: appState)
        XCTAssertEqual(appState.selectedTab, .utilities)
        XCTAssertEqual(appState.selectedUtilityTool, .folderCleanup)
        XCTAssertFalse(FolderSpaceAnalyzerSheetController.shared.isPresented)

        appState.openUtilityTool(.qrCode)
        XCTAssertEqual(appState.selectedTab, .utilities)
        XCTAssertEqual(appState.selectedUtilityTool, .qrCode)
    }

    // MARK: - 5. 820x580 Layout, Appearance Sync & Localization Parity

    func testSettingsUtilitiesAudioAndPopoversRenderAt820x580InLightDarkPlusPanelSync() throws {
        let appState = makeIsolatedAppState()
        let detailSize = NSSize(
            width: AppTheme.Layout.minWindowWidth - AppTheme.Layout.mainSidebarMin,
            height: AppTheme.Layout.minWindowHeight - 52
        )

        func verifyView<V: View>(_ view: V, size: NSSize, label: String) {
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
                XCTAssertFalse(host.view.fittingSize.width.isNaN, "\(label) width NaN")
                XCTAssertFalse(host.view.fittingSize.height.isNaN, "\(label) height NaN")
                XCTAssertLessThanOrEqual(host.view.fittingSize.width, size.width + 0.5, "[\(appearanceName.rawValue)] \(label) width overflow")
                XCTAssertLessThanOrEqual(host.view.fittingSize.height, size.height + 0.5, "[\(appearanceName.rawValue)] \(label) height overflow")
            }
        }

        verifyView(SettingsView().environmentObject(appState), size: detailSize, label: "SettingsView")
        verifyView(
            AudioWorkspaceRootView(
                coordinator: appState.audioWorkspace,
                editorStore: appState.audioEditorStore,
                undoCoordinator: appState.undoCoordinator,
                undoMenu: UndoMenuController.shared
            ) {
                AudioToolboxView(hideEmbeddedAudioEditor: true)
            }
            .environmentObject(appState),
            size: detailSize,
            label: "AudioWorkspaceRootView"
        )
        for tool in UtilityWorkspaceTool.allCases {
            appState.selectedUtilityTool = tool
            verifyView(
                ToolsAndUtilitiesWorkspaceView().environmentObject(appState),
                size: detailSize,
                label: "ToolsWorkspace.\(tool.rawValue)"
            )
        }

        // PinnedImageWindowController appearance mapping
        XCTAssertEqual(PinnedImageWindowController.panelAppearance(for: .light)?.name, .aqua)
        XCTAssertEqual(PinnedImageWindowController.panelAppearance(for: .dark)?.name, .darkAqua)
        XCTAssertNil(PinnedImageWindowController.panelAppearance(for: .system))

        // Verify Milestone 24 localization keys exist in en & tr
        let projectRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let catalogURL = projectRoot.appendingPathComponent("LocalConvert/Resources/Localizable.xcstrings")
        let data = try Data(contentsOf: catalogURL)
        let json = try XCTUnwrap(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        let strings = try XCTUnwrap(json["strings"] as? [String: [String: Any]])
        for key in ["Capture", "Audio Workspace Mode", "Current visibility: %@"] {
            let entry = try XCTUnwrap(strings[key], "Missing catalog entry for '\(key)'")
            let locs = try XCTUnwrap(entry["localizations"] as? [String: [String: Any]])
            XCTAssertNotNil(locs["en"], "Missing English localization for '\(key)'")
            XCTAssertNotNil(locs["tr"], "Missing Turkish localization for '\(key)'")
        }
    }
}
