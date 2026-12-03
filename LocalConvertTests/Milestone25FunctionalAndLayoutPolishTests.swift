import XCTest
import SwiftUI
import AppKit
@testable import LocalConvert

/// Headless Milestone 25 regression suite covering:
/// 1. Destructive-action confirmation guards (`MetadataView`, `AudioToolboxView`, `PDFPageOrganizerAndSecurityView`) and explicit alert verbs (`HistoryView`, `JobsSummaryHeaderView`).
/// 2. `QuickQRGeneratorSheetView` clean empty initial state & `KeyboardShortcutsCatalog.groupedEntries` localized English/Turkish search.
/// 3. `PDFArchivalView.profilePickerLabel(for:)` single-string formatting & `AudioWorkspaceRootView.shouldShowLibraryInspector` width threshold (`680pt`).
/// 4. `MultitrackTimelineView` with 6 tracks + all updated views rendering cleanly at `820×580` in Light & Dark modes with zero NaN/overflow.
/// 5. `Localizable.xcstrings` `en`/`tr` parity for Milestone 25 strings.
@MainActor
final class Milestone25FunctionalAndLayoutPolishTests: XCTestCase {

    private var sandbox: TestSandbox!
    private var previousAppState: AppState?

    override func setUp() async throws {
        continueAfterFailure = true
        previousAppState = AppState.shared
        sandbox = try TestSandbox(runID: "M25-Polish-\(UUID().uuidString)")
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

    // MARK: - 1. Destructive Confirmations & Alert Verbs

    func testDestructiveConfirmationsAndAlertVerbsPresentInSource() throws {
        let projectRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()

        let metadataViewSource = try String(
            contentsOf: projectRoot.appendingPathComponent("LocalConvert/Features/Metadata/MetadataView.swift"),
            encoding: .utf8
        )
        XCTAssertTrue(metadataViewSource.contains("showingSaveInPlaceConfirmation"))
        XCTAssertTrue(metadataViewSource.contains("\"Overwrite Original File?\""))
        XCTAssertTrue(metadataViewSource.contains("\"Overwrite Original\""))

        let audioToolboxSource = try String(
            contentsOf: projectRoot.appendingPathComponent("LocalConvert/Features/AudioToolbox/AudioToolboxView.swift"),
            encoding: .utf8
        )
        XCTAssertTrue(audioToolboxSource.contains("showingSaveInPlaceConfirmation"))
        XCTAssertTrue(audioToolboxSource.contains("\"Overwrite Original File?\""))

        let pdfOrganizerSource = try String(
            contentsOf: projectRoot.appendingPathComponent("LocalConvert/Features/PDFToolbox/PDFPageOrganizerAndSecurityView.swift"),
            encoding: .utf8
        )
        XCTAssertTrue(pdfOrganizerSource.contains("showingRedactionConfirmation"))
        XCTAssertTrue(pdfOrganizerSource.contains("\"Confirm Permanent Redaction\""))
        XCTAssertTrue(pdfOrganizerSource.contains("\"Permanently Redact to New PDF\""))

        let historyViewSource = try String(
            contentsOf: projectRoot.appendingPathComponent("LocalConvert/Features/History/HistoryView.swift"),
            encoding: .utf8
        )
        XCTAssertTrue(historyViewSource.contains("Button(\"Clear Completed\", role: .destructive)"))
        XCTAssertTrue(historyViewSource.contains("Button(\"Clear Failed\", role: .destructive)"))

        let jobsSummarySource = try String(
            contentsOf: projectRoot.appendingPathComponent("LocalConvert/Features/Jobs/JobsSummaryHeaderView.swift"),
            encoding: .utf8
        )
        XCTAssertTrue(jobsSummarySource.contains("Button(\"Clear Completed\", role: .destructive)"))
        XCTAssertTrue(jobsSummarySource.contains("Button(\"Clear Failed\", role: .destructive)"))
    }

    // MARK: - 2. Quick QR Empty Initial State & Localized Shortcut Search

    func testQuickQRInitialEmptyStateAndKeyboardShortcutsLocalizedSearch() throws {
        let projectRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let qrSource = try String(
            contentsOf: projectRoot.appendingPathComponent("LocalConvert/Features/Home/QuickQRGeneratorSheetView.swift"),
            encoding: .utf8
        )
        XCTAssertTrue(
            qrSource.contains("@State private var urlOrText: String = \"\""),
            "QuickQRGeneratorSheetView should start with an empty urlOrText string rather than 'https://'"
        )
        XCTAssertNil(QuickQRGenerator.renderQRCodeCGImage(payload: QuickQRGenerator.makePayload(kind: .url, urlOrText: "", wifiSSID: "", wifiPassword: "", wifiEncryption: .wpa, wifiHidden: false)))

        // English search still works
        let enResults = KeyboardShortcutsCatalog.groupedEntries(matching: "Audio Workspace", locale: Locale(identifier: "en"))
        XCTAssertFalse(enResults.isEmpty)

        // Turkish localized category & action search works
        let trCategoryResults = KeyboardShortcutsCatalog.groupedEntries(matching: "Ses Çalışma Alanı", locale: Locale(identifier: "tr"))
        XCTAssertFalse(trCategoryResults.isEmpty, "Turkish category query must match localized shortcut entries")

        let trActionResults = KeyboardShortcutsCatalog.groupedEntries(matching: "Oynat / Duraklat", locale: Locale(identifier: "tr"))
        XCTAssertFalse(trActionResults.isEmpty, "Turkish action query must match localized shortcut entries")
    }

    // MARK: - 3. PDFArchival Label & Audio Library Inspector Auto-Collapse

    func testPDFArchivalProfileLabelAndAudioInspectorThreshold() {
        for profile in PDFAProfile.allCases {
            let label = PDFArchivalView.profilePickerLabel(for: profile)
            XCTAssertTrue(label.contains(profile.rawValue))
            if !profile.isGenerationSupported {
                XCTAssertTrue(label.contains("Unsupported for Generation"))
            }
        }

        XCTAssertFalse(AudioWorkspaceRootView<EmptyView>.shouldShowLibraryInspector(userRequested: true, availableWidth: 644))
        XCTAssertFalse(AudioWorkspaceRootView<EmptyView>.shouldShowLibraryInspector(userRequested: true, availableWidth: 679.5))
        XCTAssertTrue(AudioWorkspaceRootView<EmptyView>.shouldShowLibraryInspector(userRequested: true, availableWidth: 680))
        XCTAssertFalse(AudioWorkspaceRootView<EmptyView>.shouldShowLibraryInspector(userRequested: false, availableWidth: 900))
    }

    // MARK: - 4. MultitrackTimeline 6-Track & 820x580 Light/Dark Layout Bounds

    func testUpdatedViewsAndSixTrackTimelineFitCleanlyAt820x580InLightAndDark() throws {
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

        // Seed 6 tracks in AudioEditorStore to exercise shared vertical timeline scrolling
        for _ in 0..<5 {
            appState.audioEditorStore.addTrack()
        }
        XCTAssertGreaterThanOrEqual(appState.audioEditorStore.project.tracks.count, 6)

        verifyView(
            MultitrackTimelineView(store: appState.audioEditorStore, viewportWidth: .constant(440)),
            size: detailSize,
            label: "MultitrackTimelineView6Tracks"
        )
        verifyView(MetadataView(metadataManager: MetadataManager.shared).environmentObject(appState), size: detailSize, label: "MetadataView")
        verifyView(AudioToolboxView().environmentObject(appState), size: detailSize, label: "AudioToolboxView")
        verifyView(HistoryView(historyManager: appState.historyManager).environmentObject(appState), size: detailSize, label: "HistoryView")
        verifyView(FileListView().environmentObject(appState), size: detailSize, label: "FileListView")
        verifyView(QuickQRGeneratorSheetView(controller: QuickQRGeneratorController(), isEmbeddedInWorkspace: true), size: detailSize, label: "QuickQRGeneratorEmbedded")
        verifyView(DuplicateFinderSheetView(controller: DuplicateFinderSheetController(), isEmbeddedInWorkspace: true), size: detailSize, label: "DuplicateFinderEmbedded")
        verifyView(FolderSpaceAnalyzerSheetView(controller: FolderSpaceAnalyzerSheetController(), isEmbeddedInWorkspace: true), size: detailSize, label: "FolderSpaceAnalyzerEmbedded")
        verifyView(KeyboardShortcutsSheetView(controller: KeyboardShortcutsSheetController(), isEmbeddedInWorkspace: true), size: detailSize, label: "KeyboardShortcutsEmbedded")
        verifyView(TextAndArchiveUtilitySheetView(controller: TextAndArchiveUtilityController(), isEmbeddedInWorkspace: true), size: detailSize, label: "TextAndArchiveEmbedded")
        verifyView(PDFToolboxView().environmentObject(appState), size: detailSize, label: "PDFToolboxView")
        verifyView(PDFArchivalView(selectedFiles: [], password: .constant(""), onConvertPDFA: { _ in }), size: detailSize, label: "PDFArchivalView")
        verifyView(PDFPageNormalizationView(selectedFiles: [], password: .constant(""), onSubmit: { _, _ in }), size: detailSize, label: "PDFPageNormalizationView")
        verifyView(CaptureAndMediaWorkspaceView().environmentObject(appState), size: detailSize, label: "CaptureAndMediaWorkspaceView")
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

        // Verify Milestone 25 strings exist in en & tr
        let projectRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let catalogURL = projectRoot.appendingPathComponent("LocalConvert/Resources/Localizable.xcstrings")
        let data = try Data(contentsOf: catalogURL)
        let json = try XCTUnwrap(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        let strings = try XCTUnwrap(json["strings"] as? [String: [String: Any]])
        for key in [
            "Overwrite Original File?",
            "Overwrite Original",
            "Clear Completed",
            "Clear Failed",
            "Clip Timing & Pitch / Time Stretch",
            "%@ (Unsupported for Generation)",
            "Quick Actions",
            "Native Camera RAW (CIRAWFilter) Develop"
        ] {
            let entry = try XCTUnwrap(strings[key], "Missing catalog entry for '\(key)'")
            let locs = try XCTUnwrap(entry["localizations"] as? [String: [String: Any]])
            XCTAssertNotNil(locs["en"], "Missing English localization for '\(key)'")
            XCTAssertNotNil(locs["tr"], "Missing Turkish localization for '\(key)'")
        }
    }
}
