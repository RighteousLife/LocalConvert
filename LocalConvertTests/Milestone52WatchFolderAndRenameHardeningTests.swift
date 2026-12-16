import XCTest
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
@testable import LocalConvert

@MainActor
final class Milestone52WatchFolderAndRenameHardeningTests: XCTestCase {

    private var sandbox: TestSandbox!

    override func setUp() async throws {
        continueAfterFailure = false
        sandbox = try TestSandbox(runID: "M52-Phase2-WatchFolderRename-\(UUID().uuidString)")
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

    private func makePNG(at url: URL, width: Int = 32, height: Int = 32) throws {
        let cs = CGColorSpaceCreateDeviceRGB()
        var pixels = [UInt8](repeating: 200, count: width * height * 4)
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
            throw NSError(domain: "M52Phase2", code: 1)
        }
        CGImageDestinationAddImage(dest, img, nil)
        XCTAssertTrue(CGImageDestinationFinalize(dest))
    }

    private func makeIsolatedStack() throws -> (
        presetManager: PresetManager,
        preset: SavedPreset,
        conversionManager: ConversionManager,
        queue: ConversionQueue,
        watchStore: WatchFolderStore,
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
            name: "WebJPEG",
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
        return (presetManager, preset, conversionManager, queue, watchStore, watchManager)
    }

    private struct DirectoryEntrySnapshot: Equatable {
        let relativePath: String
        let isDirectory: Bool
        let size: Int64
        let mtimeInterval: TimeInterval
    }

    private func snapshotFilesystem(under root: URL) throws -> [DirectoryEntrySnapshot] {
        let fm = FileManager.default
        let rootPath = root.standardizedFileURL.path
        guard let enumerator = fm.enumerator(
            at: root,
            includingPropertiesForKeys: [.isDirectoryKey, .fileSizeKey, .contentModificationDateKey],
            options: []
        ) else {
            return []
        }
        var entries: [DirectoryEntrySnapshot] = []
        for case let url as URL in enumerator {
            let values = try url.resourceValues(forKeys: [.isDirectoryKey, .fileSizeKey, .contentModificationDateKey])
            let stdPath = url.standardizedFileURL.path
            let rel = stdPath.hasPrefix(rootPath) ? String(stdPath.dropFirst(rootPath.count)) : stdPath
            entries.append(
                DirectoryEntrySnapshot(
                    relativePath: rel,
                    isDirectory: values.isDirectory ?? false,
                    size: Int64(values.fileSize ?? 0),
                    mtimeInterval: values.contentModificationDate?.timeIntervalSince1970 ?? 0
                )
            )
        }
        return entries.sorted { $0.relativePath < $1.relativePath }
    }

    // MARK: - 1. Pipeline-Backed Watch Folder Rule Validation

    func testPipelineBackedWatchFolderRuleValidatesAndStartsMonitoring() throws {
        let stack = try makeIsolatedStack()
        defer { stack.watchManager.stopAll() }

        let watchDir = sandbox.rootURL.appendingPathComponent("pipeline-inbox", isDirectory: true)
        let outDir = sandbox.rootURL.appendingPathComponent("pipeline-out", isDirectory: true)
        try FileManager.default.createDirectory(at: watchDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)

        let pipeline = AutomationPipeline(
            name: "WebP Optimize",
            steps: [PipelineStep(kind: .convertFormat, targetFormat: .webp, quality: 0.85)]
        )
        stack.watchManager.availablePipelinesProvider = { [pipeline] }

        var rule = WatchFolderRule(
            name: "Pipeline Rule",
            inputDirectoryPath: watchDir.path,
            presetID: stack.preset.id,
            pipelineID: pipeline.id,
            isEnabled: true,
            outputDestination: .customDirectory(path: outDir.path, bookmarkData: nil)
        )

        let addResult = stack.watchManager.addRule(rule)
        XCTAssertTrue(addResult.isValid, "Pipeline rule should validate when pipeline exists: \(addResult.errorMessage ?? "")")
        XCTAssertEqual(stack.watchManager.activeMonitorCount, 1)

        // Updating and re-enabling must also validate cleanly against availablePipelinesProvider
        rule.name = "Pipeline Rule Updated"
        let updateResult = stack.watchManager.updateRule(rule)
        XCTAssertTrue(updateResult.isValid, "Updating pipeline rule should succeed: \(updateResult.errorMessage ?? "")")

        let disableResult = stack.watchManager.setEnabled(false, for: rule.id)
        XCTAssertEqual(disableResult?.isValid, true)
        let reenableResult = stack.watchManager.setEnabled(true, for: rule.id)
        XCTAssertEqual(reenableResult?.isValid, true)
        XCTAssertEqual(stack.watchManager.activeMonitorCount, 1)

        // Missing pipeline ID must be rejected
        let missingRule = WatchFolderRule(
            name: "Missing Pipeline Rule",
            inputDirectoryPath: outDir.path,
            presetID: stack.preset.id,
            pipelineID: UUID(),
            isEnabled: true,
            outputDestination: .subfolder(name: "Done")
        )
        let invalidResult = stack.watchManager.addRule(missingRule)
        XCTAssertFalse(invalidResult.isValid)
    }

    // MARK: - 2. Strict Read-Only Dry-Run Preview Proof

    func testDryRunPreviewIsStrictlyReadOnlyWithZeroStateOrFilesystemMutations() throws {
        let stack = try makeIsolatedStack()
        defer { stack.watchManager.stopAll() }

        let watchDir = sandbox.rootURL.appendingPathComponent("dryrun-inbox", isDirectory: true)
        let archiveDir = watchDir.appendingPathComponent("Archive", isDirectory: true)
        try FileManager.default.createDirectory(at: watchDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: archiveDir, withIntermediateDirectories: true)

        let imgA = watchDir.appendingPathComponent("photo_a.png")
        let imgB = watchDir.appendingPathComponent("photo_b.png")
        let alreadyDone = watchDir.appendingPathComponent("already_done.png")
        let ignoredTxt = watchDir.appendingPathComponent("notes.txt")
        let archivedPNG = archiveDir.appendingPathComponent("old.png")

        try makePNG(at: imgA)
        try makePNG(at: imgB)
        try makePNG(at: alreadyDone)
        try Data("ignore".utf8).write(to: ignoredTxt)
        try makePNG(at: archivedPNG)

        let rule = WatchFolderRule(
            name: "Dry Run Rule",
            inputDirectoryPath: watchDir.path,
            presetID: stack.preset.id,
            isEnabled: false,
            includeSubdirectories: true,
            outputDestination: .subfolder(name: "Converted"),
            allowedExtensions: ["png"],
            filenameTemplate: "{name}_{index}",
            postAction: .moveToArchiveSubfolder(name: "Archive")
        )
        let addRes = stack.watchManager.addRule(rule)
        XCTAssertTrue(addRes.isValid)

        // Seed one previously processed fingerprint
        let doneCanonical = WatchFolderPathSafety.canonicalPath(for: alreadyDone)
        let doneFP = try XCTUnwrap(WatchFolderFileFingerprint.capture(for: alreadyDone))
        stack.watchStore.update { snap in
            snap.processedFingerprintsByRule[rule.id] = [doneCanonical: doneFP]
        }

        // Capture COMPLETE before-snapshots across filesystem, store, manager, and queue
        let fsBefore = try snapshotFilesystem(under: sandbox.rootURL)
        let rulesBefore = stack.watchManager.rules
        let recordsBefore = stack.watchManager.records
        let warningsBefore = stack.watchManager.scanWarningsByRuleID
        let monitorsBefore = stack.watchManager.activeMonitorCount
        let stabilityBefore = stack.watchManager.activeStabilityTaskCount
        let fingerprintsBefore = stack.watchStore.snapshot.processedFingerprintsByRule
        let queueCountBefore = stack.conversionManager.jobs.count

        // Execute dry-run preview (full)
        let fixedDate = Date(timeIntervalSince1970: 1_760_000_000)
        let preview = stack.watchManager.dryRunPreview(for: rule, maxFiles: 50, referenceDate: fixedDate)

        XCTAssertEqual(preview.ruleID, rule.id)
        XCTAssertFalse(preview.wasTruncated)
        XCTAssertEqual(preview.matchingItems.count, 2)
        XCTAssertEqual(preview.alreadyProcessedCount, 1)
        XCTAssertEqual(preview.skippedExtensionCount, 1)
        XCTAssertEqual(preview.postAction, WatchFolderPostAction.moveToArchiveSubfolder(name: "Archive"))
        // Archived file inside excluded Archive subfolder must not appear in preview
        XCTAssertFalse(preview.items.contains { $0.sourceFileName == "old.png" })

        let predictedNames = preview.matchingItems.compactMap { $0.predictedOutputFileName }
        XCTAssertEqual(predictedNames, ["photo_a_1.jpg", "photo_b_2.jpg"])

        // Execute truncated dry-run preview (maxFiles: 2) — must NOT populate scanWarningsByRuleID!
        let truncatedPreview = stack.watchManager.dryRunPreview(for: rule, maxFiles: 2, referenceDate: fixedDate)
        XCTAssertTrue(truncatedPreview.wasTruncated)
        XCTAssertEqual(truncatedPreview.scannedCount, 2)

        // Assert ZERO side effects across every dimension
        let fsAfter = try snapshotFilesystem(under: sandbox.rootURL)
        XCTAssertEqual(fsAfter, fsBefore, "Dry-run preview must not create, modify, move, or delete any file on disk")
        XCTAssertEqual(stack.watchManager.rules, rulesBefore)
        XCTAssertEqual(stack.watchManager.records, recordsBefore)
        XCTAssertEqual(stack.watchManager.scanWarningsByRuleID, warningsBefore)
        XCTAssertEqual(stack.watchManager.activeMonitorCount, monitorsBefore)
        XCTAssertEqual(stack.watchManager.activeStabilityTaskCount, stabilityBefore)
        XCTAssertEqual(stack.watchStore.snapshot.processedFingerprintsByRule, fingerprintsBefore)
        XCTAssertEqual(stack.conversionManager.jobs.count, queueCountBefore)
    }

    // MARK: - 3. Scan Truncation Warning Publication & Dismissal

    func testScanTruncationWarningSurfacesAndClearsCleanly() async throws {
        let stack = try makeIsolatedStack()
        defer { stack.watchManager.stopAll() }

        let watchDir = sandbox.rootURL.appendingPathComponent("scan-cap-inbox", isDirectory: true)
        try FileManager.default.createDirectory(at: watchDir, withIntermediateDirectories: true)
        for i in 1...4 {
            try Data("file-\(i)".utf8).write(to: watchDir.appendingPathComponent("item_\(i).txt"))
        }

        let rule = WatchFolderRule(
            name: "Cap Test",
            inputDirectoryPath: watchDir.path,
            presetID: stack.preset.id,
            isEnabled: true,
            outputDestination: .subfolder(name: "Out"),
            allowedExtensions: ["png"] // filter out txt so nothing actually converts
        )
        XCTAssertTrue(stack.watchManager.addRule(rule).isValid)

        stack.watchManager.performRescan(id: rule.id, maxFiles: 2)

        let deadline = Date().addingTimeInterval(3.0)
        while stack.watchManager.scanWarningsByRuleID[rule.id] == nil && Date() < deadline {
            try await Task.sleep(for: .milliseconds(30))
        }

        let warning = try XCTUnwrap(stack.watchManager.scanWarningsByRuleID[rule.id])
        XCTAssertTrue(warning.contains("2-file limit"))

        stack.watchManager.clearScanWarning(for: rule.id)
        XCTAssertNil(stack.watchManager.scanWarningsByRuleID[rule.id])
    }

    // MARK: - 4. BatchRenameTemplatePresetStore Isolation & Corruption Resilience

    func testBatchRenameTemplatePresetStoreIsolationAndCorruptedPayloadResilience() throws {
        let suiteName = "com.localconvert.tests.m52.presets.\(UUID().uuidString)"
        let isolatedDefaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { isolatedDefaults.removePersistentDomain(forName: suiteName) }

        let store = BatchRenameTemplatePresetStore(defaults: isolatedDefaults)
        XCTAssertEqual(BatchRenameTemplatePresetStore.builtInPresets.count, 4)
        XCTAssertTrue(store.loadCustomPresets().isEmpty)

        // Save, update case-insensitively, and reload
        let ruleA = BatchRenameRules(template: "{date}_{name}_{index}", autoDisambiguate: true, startIndex: 1, paddingDigits: 4)
        let savedA = try XCTUnwrap(store.saveCustomPreset(name: "Client Delivery", rules: ruleA))
        XCTAssertFalse(savedA.isBuiltIn)

        let ruleA2 = BatchRenameRules(template: "{name}_{preset}", autoDisambiguate: false)
        let updatedA = try XCTUnwrap(store.saveCustomPreset(name: "client delivery", rules: ruleA2))
        XCTAssertEqual(updatedA.id, savedA.id)
        XCTAssertEqual(store.loadCustomPresets().count, 1)
        XCTAssertEqual(store.loadCustomPresets().first?.rules, ruleA2)

        let savedB = try XCTUnwrap(store.saveCustomPreset(name: "Podcast Episode", rules: BatchRenameRules(template: "{artist} - {title}")))
        XCTAssertEqual(store.loadCustomPresets().count, 2)

        // Inject partial corruption: 2 valid entries + 1 corrupted dict + 1 wrong-type primitive
        let encoder = JSONEncoder()
        let objA = try JSONSerialization.jsonObject(with: encoder.encode(updatedA))
        let objB = try JSONSerialization.jsonObject(with: encoder.encode(savedB))
        let mixedPayload: [Any] = [
            objA,
            ["id": "not-a-uuid", "name": 12345, "rules": "corrupt"],
            "garbage-string",
            objB
        ]
        let mixedData = try JSONSerialization.data(withJSONObject: mixedPayload)
        isolatedDefaults.set(mixedData, forKey: BatchRenameTemplatePresetStore.storageKey)

        // Resilient decode returns BOTH valid presets and does NOT wipe UserDefaults on read
        let recovered = store.loadCustomPresets()
        XCTAssertEqual(recovered.count, 2)
        XCTAssertEqual(recovered.map(\.id), [updatedA.id, savedB.id])
        XCTAssertEqual(isolatedDefaults.data(forKey: BatchRenameTemplatePresetStore.storageKey), mixedData)

        // Deleting one custom preset preserves the remaining valid preset
        store.deleteCustomPreset(id: savedB.id)
        XCTAssertEqual(store.loadCustomPresets().map(\.id), [updatedA.id])

        // Total malformed non-JSON payload returns [] safely without crashing or wiping on read
        let totalGarbage = Data("{{{not-valid-json".utf8)
        isolatedDefaults.set(totalGarbage, forKey: BatchRenameTemplatePresetStore.storageKey)
        XCTAssertTrue(store.loadCustomPresets().isEmpty)
        XCTAssertEqual(isolatedDefaults.data(forKey: BatchRenameTemplatePresetStore.storageKey), totalGarbage)

        // Verify AppStoragePaths.userDefaults was never polluted by isolatedDefaults
        let globalStore = BatchRenameTemplatePresetStore(defaults: AppStoragePaths.userDefaults)
        XCTAssertTrue(globalStore.loadCustomPresets().isEmpty)
    }
}
