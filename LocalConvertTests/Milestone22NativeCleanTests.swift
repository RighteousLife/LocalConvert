import XCTest
import SwiftUI
import AppKit
import Combine
@testable import LocalConvert

/// Headless Milestone 22 regression suite covering:
/// 1. Empty/unmodified `"Untitled Project"` never triggers autosave writes or recovery banners, and stale empty JSONs are auto-cleaned on launch.
/// 2. Meaningful project edits autosave & recover, and `discardRecoverableAutosave()` clears all orphaned autosaves so dismissed prompts never recur.
/// 3. Native macOS Sidebar footer menus (`.menuIndicator(.visible)`), minimal Undo/Redo top toolbar, and `EditingHistoryView` (`ContentUnavailableView`) fit `820x580` (`LC-019`) cleanly in Light and Dark appearances.
/// 4. English/Turkish localization parity for Milestone 22 strings.
@MainActor
final class Milestone22NativeCleanTests: XCTestCase {

    private var sandbox: TestSandbox!
    private var previousAppState: AppState?

    override func setUp() async throws {
        continueAfterFailure = true
        previousAppState = AppState.shared
        sandbox = try TestSandbox(runID: "M22-NativeClean-\(UUID().uuidString)")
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

    // MARK: - 1. Empty "Untitled Project" Autosave Suppression & Stale Cleanup

    func testEmptyUntitledProjectNeverAutosavesAndStaleEmptyAutosaveIsCleanedOnLaunch() throws {
        let autosaveDir = sandbox.rootURL.appendingPathComponent("AudioRecovery", isDirectory: true)
        try FileManager.default.createDirectory(at: autosaveDir, withIntermediateDirectories: true)

        var emptyProject = AudioEditorProject()
        emptyProject.tracks = [AudioTrack(name: "Track 1")]
        XCTAssertFalse(ProjectPersistenceService.hasMeaningfulContent(emptyProject))

        // Writing an empty default project must not persist an autosave file.
        try ProjectPersistenceService.writeAutosave(
            project: emptyProject,
            projectFileURL: nil,
            directory: autosaveDir
        )
        let filesAfterEmptyWrite = try FileManager.default.contentsOfDirectory(at: autosaveDir, includingPropertiesForKeys: nil)
        XCTAssertTrue(filesAfterEmptyWrite.isEmpty, "Empty Untitled Project must not create an autosave file")
        XCTAssertNil(ProjectPersistenceService.latestRecoverableAutosave(directory: autosaveDir))

        // Simulate a legacy stale empty "Untitled Project" autosave already on disk.
        let legacyID = UUID()
        var staleEmptyProject = AudioEditorProject(id: legacyID, name: "Untitled Project")
        staleEmptyProject.tracks = [AudioTrack(name: "Track 1")]
        let legacySnapshot = AudioAutosaveSnapshot(
            projectID: legacyID,
            savedAt: Date().addingTimeInterval(-120),
            projectFileURLPath: nil,
            project: staleEmptyProject
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted]
        encoder.dateEncodingStrategy = .iso8601
        let legacyURL = autosaveDir.appendingPathComponent("autosave-\(legacyID.uuidString).json")
        try encoder.encode(legacySnapshot).write(to: legacyURL, options: .atomic)
        XCTAssertTrue(FileManager.default.fileExists(atPath: legacyURL.path))

        // Launching AudioEditorStore against that directory must ignore & remove the stale empty file.
        let store = AudioEditorStore(
            undoCoordinator: makeIsolatedUndoCoordinator(),
            autosaveDirectory: autosaveDir
        )
        XCTAssertNil(store.recoverableAutosave, "Empty Untitled Project must never surface an unsaved session banner")
        XCTAssertFalse(
            FileManager.default.fileExists(atPath: legacyURL.path),
            "Stale empty autosave JSON should be removed during recovery scan"
        )
    }

    // MARK: - 2. Meaningful Project Recovery & Complete Discard Cleanup

    func testMeaningfulProjectAutosavesRecoversAndDiscardClearsAllOrphanedAutosaves() throws {
        let autosaveDir = sandbox.rootURL.appendingPathComponent("AudioRecoveryMeaningful", isDirectory: true)
        try FileManager.default.createDirectory(at: autosaveDir, withIntermediateDirectories: true)

        let audioURL = sandbox.documentsURL.appendingPathComponent("take.wav")
        try Data("RIFFtake".utf8).write(to: audioURL, options: .atomic)
        let fp = AudioMediaReference.fingerprint(of: audioURL)
        let asset = AudioMediaReference(
            id: UUID(),
            path: audioURL.path,
            displayName: "take.wav",
            fileSize: fp.size,
            modificationTime: fp.mtime,
            duration: 8.0,
            sampleRate: 48_000,
            channels: 2
        )

        let olderClip = AudioClip(sourceAssetID: asset.id, name: "take-old.wav", timelineStart: 0, sourceStart: 0, duration: 4.0)
        let olderProject = AudioEditorProject(
            id: UUID(),
            name: "Older Mix",
            tracks: [AudioTrack(name: "Track 1", clips: [olderClip])],
            mediaAssets: [asset]
        )

        let newerClip = AudioClip(sourceAssetID: asset.id, name: "take.wav", timelineStart: 0, sourceStart: 0, duration: 8.0)
        let newerProject = AudioEditorProject(
            id: UUID(),
            name: "Podcast Episode 1",
            tracks: [AudioTrack(name: "Voice", clips: [newerClip])],
            mediaAssets: [asset]
        )

        XCTAssertTrue(ProjectPersistenceService.hasMeaningfulContent(olderProject))
        XCTAssertTrue(ProjectPersistenceService.hasMeaningfulContent(newerProject))

        try ProjectPersistenceService.writeAutosave(project: olderProject, projectFileURL: nil, directory: autosaveDir)
        try ProjectPersistenceService.writeAutosave(project: newerProject, projectFileURL: nil, directory: autosaveDir)

        let store = AudioEditorStore(
            undoCoordinator: makeIsolatedUndoCoordinator(),
            autosaveDirectory: autosaveDir
        )
        let recovered = try XCTUnwrap(store.recoverableAutosave, "Meaningful project edit should surface recoverable autosave")
        XCTAssertTrue([olderProject.id, newerProject.id].contains(recovered.projectID))

        // Dismissing recovery must wipe ALL orphaned autosave files so the banner cannot reappear on next launch.
        store.discardRecoverableAutosave()
        XCTAssertNil(store.recoverableAutosave)

        let remaining = try FileManager.default.contentsOfDirectory(at: autosaveDir, includingPropertiesForKeys: nil)
        XCTAssertTrue(remaining.isEmpty, "Dismissing recovery must clear all autosave files, found: \(remaining)")

        let relaunchedStore = AudioEditorStore(
            undoCoordinator: makeIsolatedUndoCoordinator(),
            autosaveDirectory: autosaveDir
        )
        XCTAssertNil(relaunchedStore.recoverableAutosave, "Dismissed prompt must never return on relaunch")
    }

    // MARK: - 3. Native Sidebar Menus, Popover Proportions & 820x580 Light/Dark Layout

    func testNativeSidebarAndEditingHistoryLayoutFit820x580InLightAndDark() throws {
        XCTAssertEqual(ContentView.primaryToolbarIdentifiers, ["toolbar.undo", "toolbar.redo"])

        let emptySize = EditingHistoryView.preferredPopoverSize(hasEntries: false)
        let populatedSize = EditingHistoryView.preferredPopoverSize(hasEntries: true)
        XCTAssertLessThanOrEqual(emptySize.height, 260)
        XCTAssertLessThan(emptySize.height, populatedSize.height)

        let appState = makeIsolatedAppState()

        for appearanceName in [NSAppearance.Name.aqua, NSAppearance.Name.darkAqua] {
            let colorScheme: ColorScheme = (appearanceName == .darkAqua) ? .dark : .light

            // EditingHistoryView empty & populated proportions
            for (size, label) in [(emptySize, "empty"), (populatedSize, "populated")] {
                let historyHost = NSHostingController(
                    rootView: EditingHistoryView(coordinator: appState.undoCoordinator)
                        .frame(width: size.width, height: size.height)
                        .preferredColorScheme(colorScheme)
                )
                historyHost.view.appearance = NSAppearance(named: appearanceName)
                historyHost.view.frame = NSRect(origin: .zero, size: size)
                historyHost.view.layoutSubtreeIfNeeded()
                XCTAssertFalse(historyHost.view.fittingSize.width.isNaN, "[\(appearanceName.rawValue)] \(label) width NaN")
                XCTAssertFalse(historyHost.view.fittingSize.height.isNaN, "[\(appearanceName.rawValue)] \(label) height NaN")
                XCTAssertLessThanOrEqual(historyHost.view.fittingSize.width, 820)
                XCTAssertLessThanOrEqual(historyHost.view.fittingSize.height, 580)
            }

            // Full ContentView at 820x580 after resize cycle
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
        }

        // Source contracts for native macOS UI controls
        let projectRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let contentViewSource = try String(
            contentsOf: projectRoot.appendingPathComponent("LocalConvert/Features/Home/ContentView.swift"),
            encoding: .utf8
        )
        XCTAssertTrue(contentViewSource.contains("config.visibleUtilityTabs"), "Sidebar should integrate utility sections natively into the sidebar List via SidebarConfiguration")
        XCTAssertEqual(SidebarConfiguration.defaultConfiguration.visibleUtilityTabs, AppNavigationTab.utilitySidebarTabs, "Default SidebarConfiguration must include all utility sidebar tabs")
        XCTAssertFalse(contentViewSource.contains("chevron.right"), "Manual fake chevrons must not exist in sidebar")

        let editingHistorySource = try String(
            contentsOf: projectRoot.appendingPathComponent("LocalConvert/Features/History/EditingHistoryView.swift"),
            encoding: .utf8
        )
        XCTAssertTrue(editingHistorySource.contains("ContentUnavailableView"), "EditingHistoryView empty state should use native ContentUnavailableView")
    }

    // MARK: - 4. Localization Parity (en + tr)

    func testLocalizationParityEnAndTr() throws {
        let projectRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let catalogURL = projectRoot.appendingPathComponent("LocalConvert/Resources/Localizable.xcstrings")
        let data = try Data(contentsOf: catalogURL)
        let json = try XCTUnwrap(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        let strings = try XCTUnwrap(json["strings"] as? [String: [String: Any]])

        let requiredKeys = [
            "Reduce File Size...",
            "Tools & Utilities",
            "Capture & Media",
            "Changes",
            "Editing History",
            "Prune Unpinned",
            "Active Context",
            "All Contexts",
            "Jump Here",
            "Reversible Undo/Redo editing operations stored separately from Conversion History.",
            "No Active Editing Stack",
            "No Editing Operations Yet",
            "No Editing History Recorded",
            "⌘Z Undo · ⇧⌘Z Redo · ⌥⌘Z History",
            "Recover",
            "Dismiss",
            "Unsaved session found for \"%@\" (%@)."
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
