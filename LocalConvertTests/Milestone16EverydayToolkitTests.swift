import XCTest
import SwiftUI
import AppKit
@testable import LocalConvert

private final class M16MockAudioCompressionRunner: TargetSizeAudioCompressionRunner, @unchecked Sendable {
    let durationSeconds: Double
    init(durationSeconds: Double = 60.0) {
        self.durationSeconds = durationSeconds
    }

    func probeDuration(inputURL: URL) async throws -> Double {
        durationSeconds
    }

    func encodeAudio(
        inputURL: URL,
        tempOutputURL: URL,
        outputFormat: FileFormat,
        budget: TargetSizeAudioBudget,
        progress: @Sendable (Double) -> Void
    ) async throws {
        let count = max(128, Int(budget.targetBytes - 1024))
        try Data(repeating: 0x42, count: count).write(to: tempOutputURL, options: .atomic)
        progress(1.0)
    }
}

@MainActor
final class Milestone16EverydayToolkitTests: XCTestCase {

    private var sandbox: TestSandbox!
    private var previousAppState: AppState?

    override func setUp() async throws {
        continueAfterFailure = false
        previousAppState = AppState.shared
        sandbox = try TestSandbox(runID: "M16Toolkit-\(UUID().uuidString)")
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

    private func writeWAVHeaderFile(named filename: String, payloadBytes: Int = 200_000) throws -> URL {
        let url = sandbox.documentsURL.appendingPathComponent(filename)
        var data = Data([0x52, 0x49, 0x46, 0x46]) // "RIFF"
        var size = UInt32(payloadBytes + 36).littleEndian
        withUnsafeBytes(of: &size) { data.append(contentsOf: $0) }
        data.append(contentsOf: [0x57, 0x41, 0x56, 0x45, 0x66, 0x6D, 0x74, 0x20])
        data.append(Data(repeating: 0x11, count: payloadBytes))
        try data.write(to: url, options: .atomic)
        return url
    }

    // MARK: - 1. Percentage Target Calculation & Unified Guidance

    func testPercentageTargetBytesCalculationAndClamping() {
        XCTAssertEqual(TargetSizeCompressionCoordinator.targetBytes(forPercentage: 50, originalBytes: 10_000_000), 5_000_000)
        XCTAssertEqual(TargetSizeCompressionCoordinator.targetBytes(forPercentage: 25, originalBytes: 4_000_000), 1_000_000)
        XCTAssertEqual(TargetSizeCompressionCoordinator.targetBytes(forPercentage: 75, originalBytes: 2_000_000), 1_500_000)

        // Floor clamping preserves minimum usable target when file > 16_384 bytes
        XCTAssertEqual(TargetSizeCompressionCoordinator.targetBytes(forPercentage: 10, originalBytes: 50_000), 16_384)
        // Small file <= 16_384 clamps safely <= originalBytes
        XCTAssertEqual(TargetSizeCompressionCoordinator.targetBytes(forPercentage: 50, originalBytes: 8_000), 8_000)

        // Invalid percentage bounds return nil
        XCTAssertNil(TargetSizeCompressionCoordinator.targetBytes(forPercentage: 2, originalBytes: 1_000_000))
        XCTAssertNil(TargetSizeCompressionCoordinator.targetBytes(forPercentage: 99, originalBytes: 1_000_000))
        XCTAssertNil(TargetSizeCompressionCoordinator.targetBytes(forPercentage: 50, originalBytes: 0))
    }

    func testFormatCompressionGuidanceAndShareTipsCoverAllMediaKinds() {
        let wavGuidance = TargetSizeCompressionCoordinator.guidance(for: .wav, outputFormat: .m4a, fileSizeBytes: 30_000_000)
        XCTAssertEqual(wavGuidance.kind, .lossless)
        XCTAssertNotNil(wavGuidance.shareTip)
        XCTAssertTrue(wavGuidance.shareTip?.contains("25 MB") == true)

        let mp3Guidance = TargetSizeCompressionCoordinator.guidance(for: .mp3, outputFormat: .mp3, fileSizeBytes: 14_000_000)
        XCTAssertEqual(mp3Guidance.kind, .alreadyCompressed)
        XCTAssertTrue(mp3Guidance.shareTip?.contains("10 MB") == true)

        let pngGuidance = TargetSizeCompressionCoordinator.guidance(for: .png, outputFormat: .webp, fileSizeBytes: 6_000_000)
        XCTAssertEqual(pngGuidance.kind, .compressible)
        XCTAssertTrue(pngGuidance.shareTip?.contains("5 MB") == true)

        let pdfGuidance = TargetSizeCompressionCoordinator.guidance(for: .pdf, outputFormat: .pdf, fileSizeBytes: 2_000_000)
        XCTAssertEqual(pdfGuidance.kind, .compressible)
        XCTAssertNotNil(pdfGuidance.shareTip)
    }

    func testAudioPercentageTargetCompressionConvergesNonDestructively() async throws {
        let wavURL = try writeWAVHeaderFile(named: "interview_master.wav", payloadBytes: 200_000)
        let originalData = try Data(contentsOf: wavURL)
        let pctTarget = try XCTUnwrap(
            TargetSizeCompressionCoordinator.targetBytes(forPercentage: 50, originalBytes: Int64(originalData.count))
        )

        let result = try await TargetSizeCompressionCoordinator.compress(
            inputURL: wavURL,
            targetBytes: pctTarget,
            outputDirectory: sandbox.outputsURL,
            preferredOutputFormat: nil,
            existingFileHandling: .createUnique,
            audioRunner: M16MockAudioCompressionRunner(durationSeconds: 30.0)
        )

        XCTAssertTrue(result.targetReached)
        XCTAssertLessThanOrEqual(result.finalBytes, pctTarget)
        XCTAssertEqual(try Data(contentsOf: wavURL), originalData, "LC-001: original WAV must stay intact")
        XCTAssertTrue(FileManager.default.fileExists(atPath: result.outputURL.path))
    }

    // MARK: - 2. Folder Space Analyzer, Cleanup & Copy Organization

    func testFolderSpaceAnalyzerFindsLargestAndCleanupCandidatesAndTrashesSafely() async throws {
        let scanRoot = sandbox.documentsURL.appendingPathComponent("AnalyzeRoot", isDirectory: true)
        try FileManager.default.createDirectory(at: scanRoot, withIntermediateDirectories: true)

        let audioFile = scanRoot.appendingPathComponent("voice_clip.wav")
        let tempLog = scanRoot.appendingPathComponent("scratch_build.tmp")
        let oldDoc = scanRoot.appendingPathComponent("small_note.txt")
        let outsideFile = sandbox.documentsURL.appendingPathComponent("outside.txt")

        try Data(repeating: 0x01, count: 120_000).write(to: audioFile)
        try Data(repeating: 0x02, count: 40_000).write(to: tempLog)
        try Data(repeating: 0x03, count: 5_000).write(to: oldDoc)
        try Data(repeating: 0x04, count: 1_000).write(to: outsideFile)

        let result = try await FolderSpaceAnalyzerEngine.analyze(
            directoryURL: scanRoot,
            includeSubdirectories: true,
            largeFileThresholdBytes: 100_000
        )

        XCTAssertEqual(result.totalFileCount, 3)
        XCTAssertEqual(result.totalBytes, 165_000)
        XCTAssertEqual(result.largestFiles.first?.fileName, "voice_clip.wav")
        XCTAssertEqual(result.cleanupCandidates.count, 2) // >=100KB audioFile + .tmp file
        XCTAssertEqual(result.reclaimableBytes, 160_000)

        final class RecordedTrashBox: @unchecked Sendable {
            private let lock = NSLock()
            var urls: [URL] = []
            func append(_ url: URL) { lock.withLock { urls.append(url) } }
        }
        let recorded = RecordedTrashBox()
        let trashResult = try FolderSpaceAnalyzerEngine.moveItemsToTrash(
            urls: [tempLog, outsideFile, scanRoot],
            rootDirectory: scanRoot
        ) { url in
            recorded.append(url)
            return url
        }

        XCTAssertEqual(trashResult.trashedURLs.map(\.lastPathComponent), ["scratch_build.tmp"])
        XCTAssertEqual(trashResult.reclaimedBytes, 40_000)
        XCTAssertEqual(trashResult.failures.count, 2, "Must refuse outside file and root directory itself")
        XCTAssertEqual(recorded.urls.count, 1)
    }

    func testFolderSpaceAnalyzerNonDestructiveOrganizeByCategoryCopy() async throws {
        let scanRoot = sandbox.documentsURL.appendingPathComponent("MessyDownloads", isDirectory: true)
        let organizedDest = sandbox.outputsURL.appendingPathComponent("Organized", isDirectory: true)
        try FileManager.default.createDirectory(at: scanRoot, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: organizedDest, withIntermediateDirectories: true)

        let wav = try writeWAVHeaderFile(named: "sample.wav", payloadBytes: 2_000)
        let movedSrcWav = scanRoot.appendingPathComponent("sample.wav")
        try FileManager.default.moveItem(at: wav, to: movedSrcWav)
        let txt = scanRoot.appendingPathComponent("notes.md")
        try Data("# Hello\n".utf8).write(to: txt)

        let analysis = try await FolderSpaceAnalyzerEngine.analyze(directoryURL: scanRoot)
        let copyResult = try FolderSpaceAnalyzerEngine.organizeByCategoryCopy(
            entries: analysis.largestFiles,
            destinationRoot: organizedDest
        )

        XCTAssertEqual(copyResult.copiedURLs.count, 2)
        XCTAssertTrue(FileManager.default.fileExists(atPath: organizedDest.appendingPathComponent("Audio/sample.wav").path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: organizedDest.appendingPathComponent("Documents/notes.md").path))
        // Originals stay intact
        XCTAssertTrue(FileManager.default.fileExists(atPath: movedSrcWav.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: txt.path))
    }

    // MARK: - 3. Shareable & Encrypted ZIP Package Helper

    func testShareableZipCreatesStandardAndEncryptedPackagesAtomically() async throws {
        let doc1 = sandbox.documentsURL.appendingPathComponent("report.txt")
        let doc2 = sandbox.documentsURL.appendingPathComponent("summary.md")
        try Data("Hello report".utf8).write(to: doc1)
        try Data("# Summary\nBody".utf8).write(to: doc2)

        let plainZip = try await ArchiveInspectorEngine.createShareableZip(
            inputs: [doc1, doc2],
            outputDirectory: sandbox.outputsURL,
            archiveBaseName: "BundlePlain",
            password: nil
        )
        XCTAssertTrue(FileManager.default.fileExists(atPath: plainZip.path))
        let plainList = try await ArchiveInspectorEngine.listEntries(in: plainZip)
        XCTAssertFalse(plainList.hasEncryptedEntries)
        XCTAssertEqual(plainList.regularFileEntries.count, 2)

        let encryptedZip = try await ArchiveInspectorEngine.createShareableZip(
            inputs: [doc1],
            outputDirectory: sandbox.outputsURL,
            archiveBaseName: "BundleSecret",
            password: "m16-secret-pass"
        )
        XCTAssertTrue(FileManager.default.fileExists(atPath: encryptedZip.path))
        XCTAssertTrue(ArchiveInspectorEngine.isZipHeaderEncrypted(url: encryptedZip))
        XCTAssertTrue(FileManager.default.fileExists(atPath: doc1.path))
    }

    // MARK: - 4. Markdown Transcript Formatter & Text Export

    func testMarkdownTranscriptFormatterAndTextSaveOutput() throws {
        let segments = [
            TranscriptionSegment(text: "Hello", timestamp: 0.2, duration: 0.5),
            TranscriptionSegment(text: "team.", timestamp: 0.8, duration: 0.4),
            TranscriptionSegment(text: "Meeting", timestamp: 2.0, duration: 0.6),
            TranscriptionSegment(text: "notes.", timestamp: 2.7, duration: 0.5)
        ]

        let markdown = OfflineSpeechTranscriptionEngine.formatMarkdown(title: "Standup", segments: segments)
        XCTAssertTrue(markdown.hasPrefix("# Standup\n\n"))
        XCTAssertTrue(markdown.contains("**[00:00]**"))
        XCTAssertTrue(markdown.contains("Hello team."))

        let savedMD = try QuickTextToolsEngine.saveOutputData(
            Data(markdown.utf8),
            to: sandbox.outputsURL,
            baseName: "Standup",
            extension: "md"
        )
        XCTAssertEqual(savedMD.pathExtension, "md")
        XCTAssertEqual(try String(contentsOf: savedMD, encoding: .utf8), markdown)

        let savedTXT = try QuickTextToolsEngine.saveOutputData(
            Data("Plain output".utf8),
            to: sandbox.outputsURL,
            baseName: "Standup",
            extension: "txt"
        )
        XCTAssertEqual(savedTXT.pathExtension, "txt")
        XCTAssertEqual(try String(contentsOf: savedTXT, encoding: .utf8), "Plain output")
    }

    // MARK: - 5. Layout Bounds (820x580 LC-019) & Light/Dark Parity

    func testToolkitViewsRenderWithin820x580InLightAndDarkModes() {
        let folderController = FolderSpaceAnalyzerSheetController(isPresented: true, initialDirectoryURL: sandbox.documentsURL)
        let utilityController = TextAndArchiveUtilityController(isPresented: true, selectedMode: .textTools)

        let views: [AnyView] = [
            AnyView(FolderSpaceAnalyzerSheetView(controller: folderController)),
            AnyView(TextAndArchiveUtilitySheetView(controller: utilityController)),
            AnyView(
                AudioCodecOptionsView(
                    targetFormat: .constant(.m4a),
                    config: .constant(AudioToolboxConfig()),
                    preserveMetadata: .constant(true),
                    sourceInfo: nil,
                    validation: AudioValidationResult(errors: [], warnings: []),
                    sourceFormat: .wav,
                    primarySourceBytes: 12_500_000,
                    isCompressingTargetSize: false,
                    onReduceToTargetBytes: { _ in }
                )
                .frame(width: 440, height: 500)
            )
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

    func testMilestone16LocalizationStringsHaveEnglishAndTurkishParity() throws {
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
            "25%", "50%", "75%",
            "Reduce by Percentage (%)", "Reduce %",
            "Folder Space Analyzer & Cleanup",
            "Copy-Organize by Type...", "Move Selected to Trash",
            "Shareable / Encrypted ZIP", "Create Shareable ZIP...",
            "Offline Transcript Export", "Export Transcript...",
            "Save .md...", "Save .txt...", "Save .json..."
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
