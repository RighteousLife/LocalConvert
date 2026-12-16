import XCTest
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
@testable import LocalConvert

@MainActor
final class Milestone51WatchFoldersAutomationTests: XCTestCase {

    private var sandbox: TestSandbox!

    override func setUp() async throws {
        continueAfterFailure = false
        sandbox = try TestSandbox(runID: "M51-Phase4-WatchFolders-\(UUID().uuidString)")
        AppStoragePaths.setTestOverrides(
            sandboxRoot: sandbox.rootURL,
            defaultsSuiteName: sandbox.userDefaultsSuiteName
        )
        OutputReservationCoordinator.clearReservedOutputURLs()
    }

    override func tearDown() async throws {
        OutputReservationCoordinator.clearReservedOutputURLs()
        AppStoragePaths.clearTestOverrides()
        if let sandbox {
            if case .failure(let error) = sandbox.cleanup() {
                XCTFail("TestSandbox cleanup failed: \(error.localizedDescription)")
            }
        }
        sandbox = nil
    }

    // MARK: - Helpers

    private func makePNG(at url: URL, width: Int = 64, height: Int = 64) throws {
        let cs = CGColorSpaceCreateDeviceRGB()
        var pixels = [UInt8](repeating: 180, count: width * height * 4)
        for i in stride(from: 3, to: pixels.count, by: 4) { pixels[i] = 255 }
        guard let ctx = CGContext(
            data: &pixels,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: cs,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ),
        let img = ctx.makeImage(),
        let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else {
            throw NSError(domain: "M51Phase4", code: 1)
        }
        CGImageDestinationAddImage(dest, img, nil)
        XCTAssertTrue(CGImageDestinationFinalize(dest))
    }

    private func makeIsolatedStack() throws -> (
        presetManager: PresetManager,
        preset: SavedPreset,
        conversionManager: ConversionManager,
        queue: ConversionQueue,
        watchManager: WatchFolderManager
    ) {
        let defaults = UserDefaults(suiteName: sandbox.userDefaultsSuiteName)!
        let settings = AppSettings(defaults: defaults)
        settings.saveConversionHistory = false
        settings.restoreUnfinishedQueueOnLaunch = false
        settings.preventSleepWhileConverting = false

        let presetStore = PresetStore(fileURL: sandbox.rootURL.appendingPathComponent("presets.json"))
        let presetManager = PresetManager(store: presetStore)
        let preset = SavedPreset(
            name: "WatchJPEG",
            targetFormat: .jpg,
            sourceCategoryConstraint: .image,
            options: .default,
            outputDestinationPolicy: .defaultLocation,
            outputNamingPolicy: .standard
        )
        presetManager.save(preset: preset)

        let conversionManager = ConversionManager(
            registry: .shared,
            historyManager: HistoryManager(fileURL: sandbox.historyFileURL),
            settings: settings,
            queueStore: PersistentQueueStore(fileURL: sandbox.rootURL.appendingPathComponent("queue.json")),
            restoreQueueOnInit: false
        )
        let queue = ConversionQueue(conversionManager: conversionManager, settings: settings)
        let watchStore = WatchFolderStore(fileURL: sandbox.rootURL.appendingPathComponent("watchfolders.json"))
        let watchManager = WatchFolderManager(
            store: watchStore,
            presetManager: presetManager,
            conversionManager: conversionManager,
            conversionQueue: queue,
            defaultOutputLocationProvider: { (.sameFolder, nil) }
        )
        watchManager.monitorDebounceInterval = 0.05
        return (presetManager, preset, conversionManager, queue, watchManager)
    }

    private func waitUntil(timeout: TimeInterval = 12.0, condition: @MainActor () -> Bool) async -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if condition() { return true }
            try? await Task.sleep(for: .milliseconds(30))
        }
        return condition()
    }

    // MARK: - 1. Path-Component Boundary Check, Loop Prevention, Archive Sanitization & Strict Codable

    func testPathComponentBoundaryLoopGuardArchiveSanitizationAndStrictCodable() throws {
        // Path-component boundary: /Archive MUST NOT match /ArchiveBackup (Binding Safeguard #1)
        let rootDir = sandbox.documentsURL.appendingPathComponent("WatchRoot", isDirectory: true)
        let archiveDir = rootDir.appendingPathComponent("Archive", isDirectory: true)
        let archiveBackupDir = rootDir.appendingPathComponent("ArchiveBackup", isDirectory: true)
        try FileManager.default.createDirectory(at: archiveDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: archiveBackupDir, withIntermediateDirectories: true)

        let archiveCanon = WatchFolderPathSafety.canonicalPath(for: archiveDir)
        let insideArchive = WatchFolderPathSafety.canonicalPath(for: archiveDir.appendingPathComponent("doc.png"))
        let insideSibling = WatchFolderPathSafety.canonicalPath(for: archiveBackupDir.appendingPathComponent("doc.png"))

        XCTAssertTrue(WatchFolderPathSafety.isPath(archiveCanon, equalToOrInside: archiveCanon))
        XCTAssertTrue(WatchFolderPathSafety.isPath(insideArchive, equalToOrInside: archiveCanon))
        XCTAssertFalse(
            WatchFolderPathSafety.isPath(insideSibling, equalToOrInside: archiveCanon),
            "/Archive must NEVER match /ArchiveBackup via naive string prefix"
        )

        // Archive subfolder name sanitization
        XCTAssertEqual(WatchFolderPostAction.sanitizedArchiveSubfolderName("../bad:name/sub\0"), "_bad_name_sub")
        XCTAssertEqual(WatchFolderPostAction.sanitizedArchiveSubfolderName(".."), "Archive")
        XCTAssertEqual(WatchFolderPostAction.sanitizedArchiveSubfolderName("   "), "Archive")

        // Validator blocks output == input AND archive == output
        let (_, preset, _, _, _) = try makeIsolatedStack()
        let sameOutRule = WatchFolderRule(
            name: "LoopSelf",
            inputDirectoryPath: rootDir.path,
            presetID: preset.id,
            outputDestination: .customDirectory(path: rootDir.path, bookmarkData: nil)
        )
        XCTAssertFalse(WatchFolderValidator.validate(rule: sameOutRule, existingRules: [], availablePresets: [preset]).isValid)

        let archiveCollidesOutRule = WatchFolderRule(
            name: "ArchiveEqualsOut",
            inputDirectoryPath: rootDir.path,
            presetID: preset.id,
            outputDestination: .subfolder(name: "Converted"),
            postAction: .moveToArchiveSubfolder(name: "Converted")
        )
        XCTAssertFalse(WatchFolderValidator.validate(rule: archiveCollidesOutRule, existingRules: [], availablePresets: [preset]).isValid)

        // Strict Codable contract (Binding Safeguard #2): missing legacy keys default cleanly, corrupted types throw
        let legacyJSON = """
        {
            "id": "\(UUID().uuidString)",
            "name": "LegacyRule",
            "inputDirectoryPath": "/tmp",
            "presetID": "\(preset.id.uuidString)"
        }
        """.data(using: .utf8)!
        let decodedLegacy = try JSONDecoder().decode(WatchFolderRule.self, from: legacyJSON)
        XCTAssertEqual(decodedLegacy.allowedExtensions, [])
        XCTAssertNil(decodedLegacy.filenameTemplate)
        XCTAssertEqual(decodedLegacy.postAction, .keepSource)

        let badTypeJSON = """
        {
            "id": "\(UUID().uuidString)",
            "name": "BadRule",
            "inputDirectoryPath": "/tmp",
            "presetID": "\(preset.id.uuidString)",
            "allowedExtensions": "png"
        }
        """.data(using: .utf8)!
        XCTAssertThrowsError(try JSONDecoder().decode(WatchFolderRule.self, from: badTypeJSON))
    }

    // MARK: - 2. Extension Filter, Naming Template Reuse, Deduplication & Safe Archive Post-Action

    func testExtensionFilterTemplateNamingDeduplicationAndPostActionArchiveWithoutLoops() async throws {
        let (_, preset, _, _, watchManager) = try makeIsolatedStack()
        defer { watchManager.stopAll() }

        let watchDir = sandbox.documentsURL.appendingPathComponent("AutoIn", isDirectory: true)
        let outDir = sandbox.outputsURL.appendingPathComponent("AutoOut", isDirectory: true)
        try FileManager.default.createDirectory(at: watchDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)

        let rule = WatchFolderRule(
            name: "PNG Studio Rule",
            inputDirectoryPath: watchDir.path,
            presetID: preset.id,
            outputDestination: .customDirectory(path: outDir.path, bookmarkData: nil),
            settleDelaySeconds: 0.05,
            maxStabilityWaitSeconds: 5.0,
            allowedExtensions: [".PNG"],
            filenameTemplate: "{name}_{preset}_{index}",
            postAction: .moveToArchiveSubfolder(name: "DoneArchive")
        )
        let validation = watchManager.addRule(rule)
        XCTAssertTrue(validation.isValid, validation.errorMessage ?? "")
        XCTAssertEqual(watchManager.activeMonitorCount, 1)

        let pngURL = watchDir.appendingPathComponent("hero.png")
        let txtURL = watchDir.appendingPathComponent("notes.txt")
        try makePNG(at: pngURL)
        try Data("ignore me".utf8).write(to: txtURL)

        watchManager.handleDetectedFiles([pngURL, txtURL], for: rule.id)

        let finished = await waitUntil(timeout: 10.0) {
            let pngDone = watchManager.records.contains { $0.fileName == "hero.png" && $0.state == .completed }
            let txtIgnored = watchManager.records.contains { $0.fileName == "notes.txt" && $0.state == .ignored }
            return pngDone && txtIgnored
        }
        XCTAssertTrue(finished, "Expected PNG completed and TXT ignored; records=\(watchManager.records.map { "\($0.fileName):\($0.state.rawValue)" })")

        // Verify Phase 1 template expanded output filename in outDir
        let expectedOut = outDir.appendingPathComponent("hero_WatchJPEG_1.jpg")
        XCTAssertTrue(FileManager.default.fileExists(atPath: expectedOut.path), "Expected template output at \(expectedOut.lastPathComponent)")

        // Verify source PNG moved to DoneArchive subfolder and NOT left at root; ignored TXT untouched
        let archivedPNG = watchDir.appendingPathComponent("DoneArchive/hero.png")
        XCTAssertTrue(FileManager.default.fileExists(atPath: archivedPNG.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: pngURL.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: txtURL.path))

        // Feeding archived path back into detector MUST be ignored by excluded prefix (zero infinite loop!)
        let countBefore = watchManager.records.count
        watchManager.handleDetectedFiles([archivedPNG], for: rule.id)
        try? await Task.sleep(for: .milliseconds(120))
        XCTAssertEqual(watchManager.records.count, countBefore, "Archived file must be strictly excluded from re-triggering")

        // Clean shutdown leaves zero active monitors or stability tasks
        watchManager.stopAll()
        XCTAssertEqual(watchManager.activeMonitorCount, 0)
        XCTAssertEqual(watchManager.activeStabilityTaskCount, 0)
    }

    // MARK: - 3. Post-Action Trash Runs ONLY on Verified Completion (Never on Failed Conversion)

    func testPostActionTrashRunsOnlyOnVerifiedSuccessAndNeverOnFailedConversion() async throws {
        let (_, preset, _, _, watchManager) = try makeIsolatedStack()
        defer { watchManager.stopAll() }

        final class TrashRecorder: @unchecked Sendable {
            private let lock = NSLock()
            private var urls: [URL] = []
            func record(_ url: URL) { lock.withLock { urls.append(url) } }
            func all() -> [URL] { lock.withLock { urls } }
        }
        let trashRecorder = TrashRecorder()
        watchManager.trashSourceHandler = { url in
            trashRecorder.record(url)
        }

        let watchDir = sandbox.documentsURL.appendingPathComponent("TrashRuleIn", isDirectory: true)
        let outDir = sandbox.outputsURL.appendingPathComponent("TrashRuleOut", isDirectory: true)
        try FileManager.default.createDirectory(at: watchDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)

        let rule = WatchFolderRule(
            name: "Trash After Success",
            inputDirectoryPath: watchDir.path,
            presetID: preset.id,
            outputDestination: .customDirectory(path: outDir.path, bookmarkData: nil),
            settleDelaySeconds: 0.05,
            maxStabilityWaitSeconds: 5.0,
            allowedExtensions: ["png"],
            postAction: .moveToTrash
        )
        XCTAssertTrue(watchManager.addRule(rule).isValid)

        // 1. Corrupt PNG -> conversion FAILS -> source MUST NOT be trashed!
        let corruptPNG = watchDir.appendingPathComponent("broken.png")
        try Data("NOT_A_VALID_PNG".utf8).write(to: corruptPNG)
        watchManager.handleDetectedFiles([corruptPNG], for: rule.id)

        let failedDone = await waitUntil(timeout: 10.0) {
            watchManager.records.contains { $0.fileName == "broken.png" && $0.state == .failed }
        }
        XCTAssertTrue(failedDone)
        XCTAssertTrue(trashRecorder.all().isEmpty, "Failed conversion must NEVER trash source file")
        XCTAssertTrue(FileManager.default.fileExists(atPath: corruptPNG.path))

        // 2. Valid PNG -> conversion SUCCEEDS with non-empty output -> trash handler invoked for valid PNG only
        let validPNG = watchDir.appendingPathComponent("good.png")
        try makePNG(at: validPNG)
        watchManager.handleDetectedFiles([validPNG], for: rule.id)

        let okDone = await waitUntil(timeout: 10.0) {
            watchManager.records.contains { $0.fileName == "good.png" && $0.state == .completed }
        }
        XCTAssertTrue(okDone)
        XCTAssertEqual(trashRecorder.all().map(\.lastPathComponent), ["good.png"])

        // 3. Deduplication idempotency: re-detecting same unchanged good.png (still on disk since stubbed trash) is skipped
        let completedCountBefore = watchManager.records.filter { $0.fileName == "good.png" && $0.state == .completed }.count
        watchManager.handleDetectedFiles([validPNG], for: rule.id)
        try? await Task.sleep(for: .milliseconds(150))
        let completedCountAfter = watchManager.records.filter { $0.fileName == "good.png" && $0.state == .completed }.count
        XCTAssertEqual(completedCountAfter, completedCountBefore, "Unchanged processed file must be deduplicated")
    }

    // MARK: - 4. File-Stability Debounce Waits While File Actively Grows

    func testFileStabilityDetectorWaitsUntilActivelyGrowingFileFinishesWriting() async throws {
        let growingURL = sandbox.documentsURL.appendingPathComponent("copying.bin")
        try Data(repeating: 0x41, count: 64).write(to: growingURL)

        let detector = FileStabilityDetector(
            settleDelaySeconds: 0.08,
            maxWaitSeconds: 3.0,
            requiredStableObservations: 2
        )

        let writerTask = Task.detached {
            for step in 1...3 {
                try? await Task.sleep(for: .milliseconds(55))
                if let handle = try? FileHandle(forWritingTo: growingURL) {
                    handle.seekToEndOfFile()
                    handle.write(Data(repeating: UInt8(0x41 + step), count: 128))
                    try? handle.close()
                }
            }
        }

        let outcome = await detector.waitForStability(of: growingURL)
        await writerTask.value

        guard case .stable(let fp) = outcome else {
            return XCTFail("Expected .stable once writes finished, got \(outcome)")
        }
        XCTAssertEqual(fp.fileSize, Int64(64 + 3 * 128), "Detector must wait until all incremental chunks finish writing")
    }
}
