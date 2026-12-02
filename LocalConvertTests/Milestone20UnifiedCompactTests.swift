import XCTest
import SwiftUI
import AppKit
@testable import LocalConvert

/// Headless Milestone 20 regression suite covering unified "Reduce File Size..." planning & preset execution,
/// Command Palette discovery, SizeSavingsBadge tone distinction, compact HistoryView & EditingHistoryView
/// 820x580 Light/Dark rendering, and English/Turkish localization parity.
@MainActor
final class Milestone20UnifiedCompactTests: XCTestCase {

    private var sandbox: TestSandbox!
    private var previousAppState: AppState?

    override func setUp() async throws {
        continueAfterFailure = false
        previousAppState = AppState.shared
        sandbox = try TestSandbox(runID: "M20-Unified-\(UUID().uuidString)")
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

    private struct MockAudioPresetRunner: TargetSizeAudioCompressionRunner {
        let probedDurationSeconds: Double
        let encodedByteCount: Int

        func probeDuration(inputURL: URL) async throws -> Double {
            probedDurationSeconds
        }

        func encodeAudio(
            inputURL: URL,
            tempOutputURL: URL,
            outputFormat: FileFormat,
            budget: TargetSizeAudioBudget,
            progress: @Sendable (Double) -> Void
        ) async throws {
            progress(0.5)
            try Data(repeating: 0xAB, count: encodedByteCount).write(to: tempOutputURL, options: .atomic)
            progress(1.0)
        }
    }

    // MARK: - 1. Unified Reduce File Size Planner

    func testReduceFileSizePlannerClassificationModesAndTargetCalculations() throws {
        let wavURL = sandbox.documentsURL.appendingPathComponent("voice_take.wav")
        let jpgURL = sandbox.documentsURL.appendingPathComponent("photo.jpg")
        let pdfURL = sandbox.documentsURL.appendingPathComponent("scan.pdf")
        let zipURL = sandbox.documentsURL.appendingPathComponent("bundle.zip")

        try Data(repeating: 1, count: 2_000_000).write(to: wavURL, options: .atomic)
        try Data(repeating: 2, count: 1_000_000).write(to: jpgURL, options: .atomic)
        try Data("%PDF-1.4".utf8).write(to: pdfURL, options: .atomic)
        try Data(repeating: 3, count: 500_000).write(to: zipURL, options: .atomic)

        let audioOnly = ReduceFileSizePlanner.inspect(urls: [wavURL])
        XCTAssertEqual(audioOnly.count, 1)
        XCTAssertEqual(audioOnly.first?.capability, .audio)
        XCTAssertEqual(ReduceFileSizePlanner.recommendedMode(for: audioOnly), .audioPresets)

        let zipOnly = ReduceFileSizePlanner.inspect(urls: [zipURL])
        XCTAssertEqual(zipOnly.count, 1)
        XCTAssertEqual(zipOnly.first?.capability, .archiveOrOther)
        XCTAssertEqual(ReduceFileSizePlanner.recommendedMode(for: zipOnly), .shareableZip)

        let mixed = ReduceFileSizePlanner.inspect(urls: [wavURL, jpgURL, pdfURL, zipURL, wavURL])
        XCTAssertEqual(mixed.count, 4, "Duplicate URLs must be deduplicated cleanly")
        XCTAssertEqual(ReduceFileSizePlanner.recommendedMode(for: mixed), .percentage)

        let direct = ReduceFileSizePlanner.directCompressibleCandidates(from: mixed)
        XCTAssertEqual(direct.map(\.capability), [.audio, .image, .pdf])

        XCTAssertEqual(
            ReduceFileSizePlanner.resolvedTargetBytes(mode: .percentage, percentage: 50, targetMB: nil, candidateBytes: 2_000_000),
            1_000_000
        )
        XCTAssertNil(
            ReduceFileSizePlanner.resolvedTargetBytes(mode: .percentage, percentage: 2, targetMB: nil, candidateBytes: 2_000_000)
        )
        XCTAssertEqual(
            ReduceFileSizePlanner.resolvedTargetBytes(mode: .targetMB, percentage: nil, targetMB: 5.0, candidateBytes: 2_000_000),
            5_000_000
        )
        XCTAssertNil(
            ReduceFileSizePlanner.resolvedTargetBytes(mode: .targetMB, percentage: nil, targetMB: 0, candidateBytes: 2_000_000)
        )
    }

    // MARK: - 2. Audio Preset Atomic Compression Helper (Mocked, Headless)

    func testAudioPresetCompressionHelperProducesAtomicOutputWithoutModifyingSource() async throws {
        let inputURL = sandbox.documentsURL.appendingPathComponent("interview_raw.wav")
        let sourceData = Data(repeating: 0x55, count: 4_000_000)
        try sourceData.write(to: inputURL, options: .atomic)

        let runner = MockAudioPresetRunner(probedDurationSeconds: 120.0, encodedByteCount: 950_000)
        let result = try await TargetSizeCompressionCoordinator.compressAudioWithPreset(
            inputURL: inputURL,
            preset: .voicePodcast,
            outputDirectory: sandbox.outputsURL,
            runner: runner
        )

        XCTAssertEqual(try Data(contentsOf: inputURL), sourceData, "Original source audio must never be modified")
        XCTAssertTrue(FileManager.default.fileExists(atPath: result.outputURL.path))
        XCTAssertEqual(result.outputFormat, .m4a)
        XCTAssertEqual(result.outputURL.pathExtension.lowercased(), "m4a")
        XCTAssertEqual(result.finalAudioBitrateBps, 64_000)
        XCTAssertEqual(result.originalBytes, 4_000_000)
        XCTAssertEqual(result.finalBytes, 950_000)

        let feedback = TargetSizeCompressionCoordinator.formatReductionFeedback(
            for: [result],
            targetLabel: AudioSizeReductionPreset.voicePodcast.localizedTitle
        )
        XCTAssertFalse(feedback.isWarning)
        XCTAssertEqual(feedback.savedPercentage, 76)
        XCTAssertTrue(feedback.message.contains("64 kbps"))
    }

    // MARK: - 3. Command Palette & Modal Escape Guard

    func testCommandPaletteIncludesUnifiedReduceFileSizeAndModalEscapeBlocks() {
        let items = CommandPaletteCatalog.buildItems(presets: [])
        let results = CommandPaletteSearchEngine.search(query: "reduce file size", in: items)
        XCTAssertTrue(
            results.contains(where: { $0.id == "tools.reduce_file_size" && $0.action == .openReduceFileSize }),
            "Command Palette must expose unified tools.reduce_file_size action"
        )

        let audioResults = CommandPaletteSearchEngine.search(query: "audio file size reducer", in: items)
        XCTAssertTrue(
            audioResults.contains(where: { $0.id == "tools.audio_size_reducer" && $0.action == .openAudioSizeReducer }),
            "Existing tools.audio_size_reducer entry must remain discoverable"
        )

        XCTAssertTrue(
            LocalConvertApp.isModalEscapeBlocked(
                monitorBlocked: false,
                isMediaViewerPresented: false,
                isShortcutsPresented: false,
                isQuickQRPresented: false,
                isDuplicateFinderPresented: false,
                isTextAndArchivePresented: false,
                isFolderAnalyzerPresented: false,
                isReduceFileSizePresented: true
            )
        )
    }

    // MARK: - 4. SizeSavingsBadge Direction & Increase Visual Distinction

    func testSizeSavingsBadgeDistinguishesReductionIncreaseAndNeutral() throws {
        let smaller = try XCTUnwrap(SizeSavingsFormatter.format(inputBytes: 10_000_000, outputBytes: 2_000_000))
        XCTAssertEqual(smaller.direction, .smaller(percent: 80))
        XCTAssertEqual(SizeSavingsBadge.tone(for: smaller.direction), .reduction)

        let larger = try XCTUnwrap(SizeSavingsFormatter.format(inputBytes: 1_000_000, outputBytes: 7_440_000))
        XCTAssertEqual(larger.direction, .larger(percent: 644))
        XCTAssertEqual(larger.deltaText, "+644% larger")
        XCTAssertEqual(SizeSavingsBadge.tone(for: larger.direction), .increase)

        let same = try XCTUnwrap(SizeSavingsFormatter.format(inputBytes: 5_000_000, outputBytes: 5_000_000))
        XCTAssertEqual(same.direction, .same)
        XCTAssertEqual(SizeSavingsBadge.tone(for: same.direction), .neutral)
    }

    // MARK: - 5. Compact 820x580 Light & Dark Layout Verification

    func testCompactHistoryEditingHistoryAndReduceSheetRenderCleanlyAt820x580InLightAndDark() throws {
        let appState = makeIsolatedAppState()
        appState.historyManager.addEntry(
            ConversionHistoryItem(
                inputFilename: "photo_heic.heic",
                inputFormatName: "HEIC",
                outputFilename: "photo_heic.png",
                outputFormatName: "PNG",
                status: .completed,
                inputSizeBytes: 1_000_000,
                outputSizeBytes: 7_440_000,
                presetName: "Lossless PNG",
                source: .manual
            )
        )
        appState.historyManager.addEntry(
            ConversionHistoryItem(
                inputFilename: "voice_note.wav",
                inputFormatName: "WAV",
                outputFilename: "voice_note.m4a",
                outputFormatName: "M4A",
                status: .completed,
                inputSizeBytes: 10_000_000,
                outputSizeBytes: 1_500_000,
                presetName: "Voice / Podcast",
                source: .watchFolder,
                watchFolderRuleName: "Podcasts"
            )
        )

        let emptySize = EditingHistoryView.preferredPopoverSize(hasEntries: false)
        let populatedSize = EditingHistoryView.preferredPopoverSize(hasEntries: true)
        XCTAssertLessThan(emptySize.height, populatedSize.height)
        XCTAssertLessThanOrEqual(emptySize.height, 300)

        let sampleWav = sandbox.documentsURL.appendingPathComponent("clip.wav")
        try Data(repeating: 0x01, count: 64_000).write(to: sampleWav, options: .atomic)

        let emptyController = ReduceFileSizeSheetController(isPresented: true, initialFileURLs: [])
        let populatedController = ReduceFileSizeSheetController(isPresented: true, initialFileURLs: [sampleWav])

        let detailWidth = AppTheme.Layout.minWindowWidth - AppTheme.Layout.mainSidebarMin
        let detailHeight = AppTheme.Layout.minWindowHeight - 52

        func verifyBounds<V: View>(_ view: V, bounds: NSSize, label: String) {
            for appearanceName in [NSAppearance.Name.aqua, NSAppearance.Name.darkAqua] {
                let host = NSHostingController(rootView: view)
                host.view.appearance = NSAppearance(named: appearanceName)
                host.view.frame = NSRect(origin: .zero, size: bounds)
                host.view.layoutSubtreeIfNeeded()
                XCTAssertFalse(host.view.fittingSize.width.isNaN, "[\(label)] width NaN")
                XCTAssertFalse(host.view.fittingSize.height.isNaN, "[\(label)] height NaN")
                XCTAssertLessThanOrEqual(host.view.fittingSize.width, 820, "[\(label)] exceeds 820pt width")
                XCTAssertLessThanOrEqual(host.view.fittingSize.height, 580, "[\(label)] exceeds 580pt height")
            }
        }

        verifyBounds(
            HistoryView(historyManager: appState.historyManager)
                .environmentObject(appState)
                .frame(width: detailWidth, height: detailHeight),
            bounds: NSSize(width: detailWidth, height: detailHeight),
            label: "HistoryView"
        )
        verifyBounds(
            EditingHistoryView(coordinator: appState.undoCoordinator)
                .frame(width: emptySize.width, height: emptySize.height),
            bounds: emptySize,
            label: "EditingHistoryView.empty"
        )
        verifyBounds(
            EditingHistoryView(coordinator: appState.undoCoordinator)
                .frame(width: populatedSize.width, height: populatedSize.height),
            bounds: populatedSize,
            label: "EditingHistoryView.populated"
        )
        verifyBounds(
            ReduceFileSizeSheetView(controller: emptyController, filePicker: { [] })
                .environmentObject(appState),
            bounds: NSSize(width: 720, height: 510),
            label: "ReduceFileSizeSheetView.empty"
        )
        verifyBounds(
            ReduceFileSizeSheetView(controller: populatedController, filePicker: { [] })
                .environmentObject(appState),
            bounds: NSSize(width: 720, height: 510),
            label: "ReduceFileSizeSheetView.populated"
        )
    }

    // MARK: - 6. Localization Parity (en + tr)

    func testMilestone20LocalizationStringsHaveEnglishAndTurkishParity() throws {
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
            "Reduce File Size...",
            "Reduce File Size",
            "Compress & Clean",
            "Capture",
            "Utilities",
            "Target %",
            "Target MB",
            "Audio Presets",
            "Shareable ZIP",
            "Use Queue",
            "Reduce Size",
            "Create Shareable ZIP",
            "Original files are never overwritten.",
            "ZIP Package",
            "Estimated target: ~%@",
            "⌘Z Undo · ⇧⌘Z Redo · ⌥⌘Z History",
            "Reset"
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
