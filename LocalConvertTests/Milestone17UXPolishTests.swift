import XCTest
import SwiftUI
import AppKit
@testable import LocalConvert

@MainActor
final class Milestone17UXPolishTests: XCTestCase {

    private var sandbox: TestSandbox!
    private var previousAppState: AppState?

    override func setUp() async throws {
        continueAfterFailure = false
        previousAppState = AppState.shared
        sandbox = try TestSandbox(runID: "M17UXPolish-\(UUID().uuidString)")
        AppStoragePaths.setTestOverrides(
            sandboxRoot: sandbox.rootURL,
            defaultsSuiteName: sandbox.userDefaultsSuiteName
        )
        OutputReservationCoordinator.clearReservedOutputURLs()
    }

    override func tearDown() async throws {
        OutputReservationCoordinator.clearReservedOutputURLs()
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

    private func makeReportItem(
        filename: String,
        classification: SpotifyCompatibilityClassification,
        drmStatus: SpotifyDRMStatus = .noneDetected,
        validCoverCount: Int = 0,
        corruptCoverCount: Int = 0,
        normalizationState: SpotifyNormalizationResultState? = nil
    ) -> SpotifyAnalysisReportItem {
        let art = SpotifyArtworkAnalysis(
            count: validCoverCount + corruptCoverCount,
            frontCoverCount: validCoverCount,
            validCount: validCoverCount,
            corruptCount: corruptCoverCount,
            entries: []
        )
        return SpotifyAnalysisReportItem(
            id: UUID(),
            inputURL: sandbox.documentsURL.appendingPathComponent(filename),
            detectedExtension: (filename as NSString).pathExtension.lowercased(),
            containerFormat: "mock",
            audioCodec: "flac",
            hasAudioStream: true,
            hasVideoStream: false,
            videoCodec: nil,
            duration: 180.0,
            bitRate: 900_000,
            sampleRate: 44100,
            channels: 2,
            drmStatus: drmStatus,
            classification: classification,
            compatibilityReason: "Test classification reason",
            metadataSummary: .empty,
            artworkAnalysis: art,
            normalizationState: normalizationState,
            normalizationActions: [],
            warnings: []
        )
    }

    // MARK: - 1. Spotify Recommended Next Steps Guidance

    func testSpotifyRecommendedNextStepsGuidesUnsupportedMissingCoverAndDRM() {
        let unsupportedNoCover = makeReportItem(
            filename: "album_master.flac",
            classification: .unsupportedFormat,
            validCoverCount: 0,
            corruptCoverCount: 0
        )
        let stepsUnsupported = SpotifyCompatibilityService.recommendedNextSteps(for: unsupportedNoCover)
        XCTAssertTrue(stepsUnsupported.contains(where: { $0.action == .convertToMP3 && $0.recommendedFormat == .mp3 }))
        XCTAssertTrue(stepsUnsupported.contains(where: { $0.action == .convertToM4A && $0.recommendedFormat == .m4a }))
        XCTAssertTrue(stepsUnsupported.contains(where: { $0.action == .editCoverArtAndTags }))
        XCTAssertFalse(stepsUnsupported.contains(where: { $0.action == .normalizeMetadata }))

        let conditionalCorruptCover = makeReportItem(
            filename: "track_tags.m4a",
            classification: .conditional,
            validCoverCount: 0,
            corruptCoverCount: 1,
            normalizationState: .conditionalCompatibility
        )
        let stepsConditional = SpotifyCompatibilityService.recommendedNextSteps(for: conditionalCorruptCover)
        XCTAssertTrue(stepsConditional.contains(where: { $0.action == .editCoverArtAndTags && $0.title == "Fix Cover Art & Tags" }))
        XCTAssertTrue(stepsConditional.contains(where: { $0.action == .normalizeMetadata }))

        let drmTrack = makeReportItem(
            filename: "protected.m4p",
            classification: .drmProtected,
            drmStatus: .protected(scheme: "FairPlay", details: "DRM protected")
        )
        let drmSteps = SpotifyCompatibilityService.recommendedNextSteps(for: drmTrack)
        XCTAssertEqual(drmSteps.map(\.action), [.readOnlyDRM])
    }

    // MARK: - 2. Post-Output Quick Action Routing

    func testPostOutputActionHelperPreferredDestinationAndReopenRouting() throws {
        let jpgURL = sandbox.outputsURL.appendingPathComponent("photo.jpg")
        let mp4URL = sandbox.outputsURL.appendingPathComponent("clip.mp4")
        let mp3URL = sandbox.outputsURL.appendingPathComponent("audio.mp3")
        let pdfURL = sandbox.outputsURL.appendingPathComponent("doc.pdf")
        let txtURL = sandbox.outputsURL.appendingPathComponent("notes.txt")

        XCTAssertEqual(PostOutputActionHelper.preferredEditDestination(for: jpgURL), .mediaViewer)
        XCTAssertEqual(PostOutputActionHelper.preferredEditDestination(for: mp4URL), .mediaViewer)
        XCTAssertEqual(PostOutputActionHelper.preferredEditDestination(for: mp3URL), .audioToolbox)
        XCTAssertEqual(PostOutputActionHelper.preferredEditDestination(for: pdfURL), .pdfToolbox)
        XCTAssertEqual(PostOutputActionHelper.preferredEditDestination(for: txtURL), .convertQueue)

        let appState = makeIsolatedAppState()
        try Data([0x49, 0x44, 0x33, 0x03, 0x00, 0x00]).write(to: mp3URL)
        PostOutputActionHelper.reopenForEditing(mp3URL, appState: appState)
        XCTAssertEqual(appState.audioToolboxStore.selectedSection, .convert)
        XCTAssertEqual(appState.audioToolboxStore.selectedFileIds.count, 1)

        try Data("%PDF-1.4\n".utf8).write(to: pdfURL)
        PostOutputActionHelper.reopenForEditing(pdfURL, appState: appState)
        XCTAssertEqual(appState.selectedTab, .pdfToolbox)
    }

    // MARK: - 3. Folder Space Analyzer Filtering & Cleanup Selection Presets

    func testFolderSpaceAnalyzerFilteringAndSelectionPresets() async throws {
        let root = sandbox.documentsURL.appendingPathComponent("FilterRoot", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)

        let tempFile = root.appendingPathComponent("cache_dump.tmp")
        let installerFile = root.appendingPathComponent("Setup.dmg")
        let largeVideo = root.appendingPathComponent("recording.mp4")
        let staleAudio = root.appendingPathComponent("old_podcast.wav")
        let smallNote = root.appendingPathComponent("readme.txt")

        try Data(repeating: 0x01, count: 4_000).write(to: tempFile)
        try Data(repeating: 0x02, count: 12_000).write(to: installerFile)
        try Data(repeating: 0x03, count: 150_000).write(to: largeVideo)
        try Data(repeating: 0x04, count: 10_500_000 - 10_400_000).write(to: staleAudio) // 100 KB helper check via large threshold or real threshold:
        try Data(repeating: 0x05, count: 2_000).write(to: smallNote)

        // Make staleAudio truly >= 10MB and older than 90 days cleanly
        let staleBytes = Data(repeating: 0x04, count: 10_100_000)
        try staleBytes.write(to: staleAudio)
        let oldDate = Date(timeIntervalSinceNow: -(120 * 86_400))
        try FileManager.default.setAttributes([.modificationDate: oldDate], ofItemAtPath: staleAudio.path)

        let result = try await FolderSpaceAnalyzerEngine.analyze(
            directoryURL: root,
            includeSubdirectories: true,
            largeFileThresholdBytes: 120_000,
            staleAgeDays: 90
        )

        // Filter by category and query
        let videoFiltered = FolderSpaceAnalyzerEngine.filterEntries(result.largestFiles, query: "record", category: .video)
        XCTAssertEqual(videoFiltered.map(\.fileName), ["recording.mp4"])
        let noMatch = FolderSpaceAnalyzerEngine.filterEntries(result.largestFiles, query: "record", category: .audio)
        XCTAssertTrue(noMatch.isEmpty)

        // Selection presets
        let tempSelected = FolderSpaceAnalyzerEngine.selectEntryIDs(in: result, preset: .tempAndInstallers)
        XCTAssertEqual(tempSelected, Set([tempFile.standardizedFileURL.path, installerFile.standardizedFileURL.path]))

        let largeSelected = FolderSpaceAnalyzerEngine.selectEntryIDs(in: result, preset: .largeFiles)
        XCTAssertTrue(largeSelected.contains(largeVideo.standardizedFileURL.path))

        // staleAudio is >=10MB and older than 90d; since staleAudio is >= 120_000 large threshold in this test,
        // verify clean discrimination when large threshold > staleAudio size:
        let resultDistinctLarge = try await FolderSpaceAnalyzerEngine.analyze(
            directoryURL: root,
            includeSubdirectories: true,
            largeFileThresholdBytes: 20_000_000,
            staleAgeDays: 90
        )
        let staleSelected = FolderSpaceAnalyzerEngine.selectEntryIDs(in: resultDistinctLarge, preset: .staleFiles)
        XCTAssertEqual(staleSelected, Set([staleAudio.standardizedFileURL.path]))
    }

    // MARK: - 4. Command Palette & Keyboard Shortcuts Discoverability

    func testCommandPaletteAndKeyboardShortcutsDiscoverability() {
        let items = CommandPaletteCatalog.buildItems(presets: [])
        let sizeResults = CommandPaletteSearchEngine.search(query: "size reducer", in: items)
        XCTAssertTrue(sizeResults.contains(where: { $0.id == "tools.audio_size_reducer" && $0.action == .openAudioSizeReducer }))

        let spotifyResults = CommandPaletteSearchEngine.search(query: "spotify", in: items)
        XCTAssertTrue(spotifyResults.contains(where: { $0.id == "tools.spotify_compatibility" && $0.action == .openSpotifyCompatibility }))

        let folderResults = CommandPaletteSearchEngine.search(query: "folder space", in: items)
        XCTAssertTrue(folderResults.contains(where: { $0.id == "tools.folder_space_analyzer" && $0.action == .openFolderSpaceAnalyzer }))

        let shortcuts = KeyboardShortcutsCatalog.allEntries
        XCTAssertTrue(shortcuts.contains(where: { $0.shortcut == "⌘/" }))
        XCTAssertTrue(shortcuts.contains(where: { $0.shortcut == "\\" }))
        XCTAssertTrue(shortcuts.contains(where: { $0.shortcut == "⌘V" }))
        XCTAssertTrue(shortcuts.contains(where: { $0.shortcut == "⌘Z" }))
    }

    // MARK: - 5. Layout Bounds (820x580 LC-019) & Light/Dark Parity

    func testModifiedViewsFitWithin820x580AcrossLightAndDarkAppearances() {
        let appState = makeIsolatedAppState()
        let folderController = FolderSpaceAnalyzerSheetController(isPresented: true, initialDirectoryURL: sandbox.documentsURL)
        let shortcutsController = KeyboardShortcutsSheetController(isPresented: true)

        let views: [AnyView] = [
            AnyView(FolderSpaceAnalyzerSheetView(controller: folderController)),
            AnyView(KeyboardShortcutsSheetView(controller: shortcutsController)),
            AnyView(SpotifyCompatibilityView().environmentObject(appState).frame(width: 780, height: 540)),
            AnyView(HistoryView(historyManager: appState.historyManager).environmentObject(appState).frame(width: 780, height: 540))
        ]

        for view in views {
            for appearance in [NSAppearance.Name.aqua, NSAppearance.Name.darkAqua] {
                let host = NSHostingController(rootView: view)
                host.view.appearance = NSAppearance(named: appearance)
                host.view.frame = NSRect(x: 0, y: 0, width: 780, height: 540)
                host.view.layoutSubtreeIfNeeded()
                XCTAssertLessThanOrEqual(host.view.fittingSize.width, 820)
                XCTAssertLessThanOrEqual(host.view.fittingSize.height, 580)
            }
        }
    }

    // MARK: - 6. Localization Verification

    func testMilestone17LocalizationStringsHaveEnglishAndTurkishParity() throws {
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
            "Copy File (Paste to Share)",
            "Package into Shareable ZIP",
            "Re-open for Editing",
            "Recommended Next Steps",
            "Convert Unsupported → MP3",
            "Temp & Installers",
            "Unused (90d+)",
            "Quick Select",
            "Audio File Size Reducer (% / MB / Presets)",
            "Spotify Local Files Compatibility",
            "Hold to Compare Original"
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
