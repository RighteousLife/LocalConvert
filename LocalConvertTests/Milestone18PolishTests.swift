import XCTest
import SwiftUI
import AppKit
@testable import LocalConvert

@MainActor
final class Milestone18PolishTests: XCTestCase {

    private var sandbox: TestSandbox!
    private var previousAppState: AppState?

    override func setUp() async throws {
        continueAfterFailure = false
        previousAppState = AppState.shared
        sandbox = try TestSandbox(runID: "M18Polish-\(UUID().uuidString)")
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

    // MARK: - 1. Reduction Feedback Formatting

    func testFormatReductionFeedbackSingleAndBatchWithSavingsAndFloorWarning() {
        let reachedSingle = TargetSizeCompressionResult(
            outputURL: sandbox.outputsURL.appendingPathComponent("voice_compressed.m4a"),
            outputFormat: .m4a,
            originalBytes: 10_000_000,
            finalBytes: 3_500_000,
            targetBytes: 5_000_000,
            targetReached: true,
            iterationsUsed: 1,
            finalQuality: nil,
            finalScaleFactor: nil,
            finalVideoBitrateBps: nil,
            finalAudioBitrateBps: 64_000,
            note: nil
        )

        let singleFeedback = TargetSizeCompressionCoordinator.formatReductionFeedback(
            for: [reachedSingle],
            targetLabel: "5 MB"
        )
        XCTAssertEqual(singleFeedback.savedPercentage, 65)
        XCTAssertFalse(singleFeedback.isWarning)
        XCTAssertTrue(singleFeedback.message.contains("-65%"))
        XCTAssertTrue(singleFeedback.message.contains("64 kbps"))

        let floorSingle = TargetSizeCompressionResult(
            outputURL: sandbox.outputsURL.appendingPathComponent("floor_compressed.m4a"),
            outputFormat: .m4a,
            originalBytes: 10_000_000,
            finalBytes: 6_000_000,
            targetBytes: 1_000_000,
            targetReached: false,
            iterationsUsed: 4,
            finalQuality: nil,
            finalScaleFactor: nil,
            finalVideoBitrateBps: nil,
            finalAudioBitrateBps: 24_000,
            note: "Floor"
        )
        let floorFeedback = TargetSizeCompressionCoordinator.formatReductionFeedback(
            for: [floorSingle],
            targetLabel: "1 MB"
        )
        XCTAssertTrue(floorFeedback.isWarning)
        XCTAssertTrue(floorFeedback.message.contains("Minimum floor reached"))

        let batchFeedback = TargetSizeCompressionCoordinator.formatReductionFeedback(
            for: [reachedSingle, floorSingle],
            targetLabel: "5 MB"
        )
        XCTAssertTrue(batchFeedback.isWarning)
        XCTAssertEqual(batchFeedback.savedPercentage, 53)
        XCTAssertTrue(batchFeedback.message.contains("(1/2 within 5 MB)"))
    }

    // MARK: - 2. Post-Output Copy Confirmation

    func testPostOutputCopyFeedbackUpdatesAppState() throws {
        let appState = makeIsolatedAppState()
        let outURL = sandbox.outputsURL.appendingPathComponent("master_reduced.m4a")
        try Data("audio-bytes".utf8).write(to: outURL, options: .atomic)

        PostOutputActionHelper.copyPathToPasteboard(outURL, appState: appState)
        XCTAssertEqual(appState.dropFeedbackText, "Copied path for \"master_reduced.m4a\"")
        XCTAssertEqual(NSPasteboard.general.string(forType: .string), outURL.path)

        PostOutputActionHelper.copyFileToPasteboard(outURL, appState: appState)
        XCTAssertEqual(appState.dropFeedbackText, "Copied file \"master_reduced.m4a\" to clipboard")
    }

    // MARK: - 3. Narrow 820x580 Split-Pane Layout Parity (Light & Dark)

    func testNarrow820x580PolishViewsRenderWithoutOverflowInLightAndDark() {
        let appState = makeIsolatedAppState()
        let folderController = FolderSpaceAnalyzerSheetController(isPresented: true, initialDirectoryURL: sandbox.documentsURL)

        let narrowViews: [(view: AnyView, size: NSSize)] = [
            (
                AnyView(SpotifyCompatibilityView().environmentObject(appState).frame(width: 420, height: 520)),
                NSSize(width: 420, height: 520)
            ),
            (
                AnyView(
                    AudioCodecOptionsView(
                        targetFormat: .constant(.m4a),
                        config: .constant(AudioToolboxConfig()),
                        preserveMetadata: .constant(true),
                        sourceInfo: nil,
                        validation: AudioValidationResult(errors: [], warnings: []),
                        sourceFormat: .wav,
                        primarySourceBytes: 8_000_000,
                        isCompressingTargetSize: false,
                        onReduceToTargetBytes: { _ in }
                    )
                    .frame(width: 420, height: 520)
                ),
                NSSize(width: 420, height: 520)
            ),
            (
                AnyView(FolderSpaceAnalyzerSheetView(controller: folderController)),
                NSSize(width: 660, height: 480)
            ),
            (
                AnyView(AudioToolboxView(hideEmbeddedAudioEditor: true).environmentObject(appState).frame(width: 580, height: 520)),
                NSSize(width: 580, height: 520)
            )
        ]

        for (view, size) in narrowViews {
            for appearance in [NSAppearance.Name.aqua, NSAppearance.Name.darkAqua] {
                let host = NSHostingController(rootView: view)
                host.view.appearance = NSAppearance(named: appearance)
                host.view.frame = NSRect(origin: .zero, size: size)
                host.view.layoutSubtreeIfNeeded()
                XCTAssertLessThanOrEqual(host.view.fittingSize.width, 820)
                XCTAssertLessThanOrEqual(host.view.fittingSize.height, 580)
            }
        }
    }

    // MARK: - 4. Localization Parity

    func testMilestone18LocalizationStringsHaveEnglishAndTurkishParity() throws {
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
            "Reduced %@ → %@",
            "Minimum floor reached",
            "Reduced %lld files (%lld/%lld within %@)",
            "5–95%",
            "> 0 MB",
            "Showing %lld of %lld",
            "Clear Filters",
            "Copied path for \"%@\"",
            "Copied file \"%@\" to clipboard"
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
