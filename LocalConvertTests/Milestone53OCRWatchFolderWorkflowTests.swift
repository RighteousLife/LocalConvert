import AppKit
import SwiftUI
import XCTest
@testable import LocalConvert

final class Milestone53OCRWatchFolderWorkflowTests: XCTestCase {

    private var tempDir: URL!

    override func setUpWithError() throws {
        try super.setUpWithError()
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("LocalConvert-M53B-Tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let tempDir {
            try? FileManager.default.removeItem(at: tempDir)
        }
        try super.tearDownWithError()
    }

    // MARK: - 1. Feature #1: OCR + Auto-Rename Bridge

    func testOCRAutoRenamePIIScrubbingBidiAndRawImmutability() {
        let sourceURL = tempDir.appendingPathComponent("scan_001.pdf")
        let rawOCR = "\u{202E}Invoice Report/2026: user@example.org TR33 0006 1005 1978 6457 8413 26 4111-1111-1111-1111 123-45-6789 12345678901"
        let snapshotRaw = rawOCR

        let suggestion = OCRAutoRenameBridge.suggestFilename(for: sourceURL, fromRawOCRText: rawOCR)

        // Caller's OCR text must remain completely untouched.
        XCTAssertEqual(rawOCR, snapshotRaw)
        XCTAssertFalse(suggestion.usedFallbackToOriginal)
        XCTAssertTrue(suggestion.scrubbedPIICategories.contains(.email))
        XCTAssertTrue(suggestion.scrubbedPIICategories.contains(.iban))
        XCTAssertTrue(suggestion.scrubbedPIICategories.contains(.paymentCard))
        XCTAssertTrue(suggestion.scrubbedPIICategories.contains(.governmentID))
        XCTAssertFalse(suggestion.suggestedFilename.contains("user@example.org"))
        XCTAssertFalse(suggestion.suggestedFilename.contains("TR33"))
        XCTAssertFalse(suggestion.suggestedFilename.contains("4111"))
        XCTAssertFalse(suggestion.suggestedFilename.contains("123-45-6789"))
        XCTAssertFalse(suggestion.suggestedFilename.contains("12345678901"))
        XCTAssertFalse(suggestion.suggestedFilename.contains("\u{202E}"))
        XCTAssertFalse(suggestion.suggestedFilename.contains("/"))
        XCTAssertFalse(suggestion.suggestedFilename.contains(":"))
        XCTAssertTrue(suggestion.suggestedFilename.hasSuffix(".pdf"))
        XCTAssertTrue(suggestion.suggestedFilename.contains("Invoice Report"))
    }

    func testOCRAutoRenameGraphemeSafeUTF8ClampingAndEmptyFallback() {
        let sourceURL = tempDir.appendingPathComponent("original_keep.pdf")

        // Empty OCR -> preserves original filename
        let emptySuggestion = OCRAutoRenameBridge.suggestFilename(for: sourceURL, fromRawOCRText: "   \n\t  ")
        XCTAssertTrue(emptySuggestion.usedFallbackToOriginal)
        XCTAssertNil(emptySuggestion.suggestedStem)
        XCTAssertEqual(emptySuggestion.suggestedFilename, "original_keep.pdf")

        // PII-only OCR -> falls back to original filename while reporting scrubbed categories
        let piiOnly = OCRAutoRenameBridge.suggestFilename(for: sourceURL, fromRawOCRText: "alice@example.org 123-45-6789")
        XCTAssertTrue(piiOnly.usedFallbackToOriginal)
        XCTAssertEqual(piiOnly.suggestedFilename, "original_keep.pdf")
        XCTAssertTrue(piiOnly.scrubbedPIICategories.contains(.email))
        XCTAssertTrue(piiOnly.scrubbedPIICategories.contains(.governmentID))

        // Long string of multi-byte emoji ZWJ + combining accents -> clamped cleanly on grapheme boundaries <= 240 UTF-8 bytes
        let graphemeUnit = "👨‍👩‍👧‍👦e\u{0301}"
        let longText = String(repeating: graphemeUnit, count: 40)
        let clamped = OCRAutoRenameBridge.suggestFilename(for: sourceURL, fromRawOCRText: longText, maxUTF8Bytes: 240)
        XCTAssertFalse(clamped.usedFallbackToOriginal)
        XCTAssertTrue(clamped.wasTruncatedForUTF8Budget)
        XCTAssertLessThanOrEqual(clamped.suggestedFilename.utf8.count, 240)
        XCTAssertTrue(clamped.suggestedFilename.hasSuffix(".pdf"))
        // Round-trip UTF-8 integrity check (never splits mid-codepoint or mid-grapheme)
        XCTAssertEqual(String(decoding: Data(clamped.suggestedFilename.utf8), as: UTF8.self), clamped.suggestedFilename)
        let stem = String(clamped.suggestedFilename.dropLast(4))
        for ch in stem {
            XCTAssertTrue(["👨‍👩‍👧‍👦", "e\u{0301}"].contains(ch), "Grapheme cluster was corrupted: \(String(ch).debugDescription)")
        }
    }

    func testOCRAutoRenamePreviewApplyParityCollisionsRollbackAndUndo() throws {
        let fileA = tempDir.appendingPathComponent("a.pdf")
        let fileB = tempDir.appendingPathComponent("b.pdf")
        let existing = tempDir.appendingPathComponent("Quarterly Report.pdf")
        try Data("alpha".utf8).write(to: fileA)
        try Data("beta".utf8).write(to: fileB)
        try Data("existing".utf8).write(to: existing)

        let sugA = OCRAutoRenameBridge.suggestFilename(for: fileA, fromRawOCRText: "Quarterly Report")
        let sugB = OCRAutoRenameBridge.suggestFilename(for: fileB, fromRawOCRText: "Quarterly Report")

        let plan = OCRAutoRenameBridge.buildConfirmedPreviewPlan(
            urls: [fileA, fileB],
            suggestions: [sugA, sugB],
            rules: BatchRenameRules(autoDisambiguate: true)
        )
        XCTAssertFalse(plan.hasConflicts)
        XCTAssertEqual(plan.readyCount, 2)
        // Both collide with existing "Quarterly Report.pdf" -> disambiguated deterministically (_1, _2)
        let previewNames = plan.rows.map(\.afterName)
        XCTAssertEqual(previewNames, ["Quarterly Report_1.pdf", "Quarterly Report_2.pdf"])

        // Apply exact previewed plan
        let journal = try BatchFileRenamerEngine.apply(plan: plan)
        XCTAssertEqual(journal.appliedMoves.map { $0.to.lastPathComponent }, previewNames)
        XCTAssertTrue(FileManager.default.fileExists(atPath: tempDir.appendingPathComponent("Quarterly Report_1.pdf").path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: tempDir.appendingPathComponent("Quarterly Report_2.pdf").path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: existing.path))

        // Undo restores originals cleanly
        _ = try journal.undo()
        XCTAssertTrue(FileManager.default.fileExists(atPath: fileA.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: fileB.path))
        XCTAssertEqual(try Data(contentsOf: fileA), Data("alpha".utf8))
        XCTAssertEqual(try Data(contentsOf: fileB), Data("beta".utf8))

        // Partial-failure rollback safety: second move destination already exists -> first file remains unmoved
        let badMoves = [
            BatchRenameMove(from: fileA, to: tempDir.appendingPathComponent("should_not_exist.pdf")),
            BatchRenameMove(from: fileB, to: existing)
        ]
        XCTAssertThrowsError(try BatchFileRenamerEngine.executeMoves(badMoves))
        XCTAssertTrue(FileManager.default.fileExists(atPath: fileA.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: tempDir.appendingPathComponent("should_not_exist.pdf").path))
    }

    // MARK: - 2. Feature #2: Watch Folder Rule Pipelines

    func testWatchFolderMultiHopCycleDetection() throws {
        let dirA = tempDir.appendingPathComponent("dirA", isDirectory: true)
        let dirB = tempDir.appendingPathComponent("dirB", isDirectory: true)
        let dirC = tempDir.appendingPathComponent("dirC", isDirectory: true)
        let dirD = tempDir.appendingPathComponent("dirD", isDirectory: true)
        let dirOut = tempDir.appendingPathComponent("dirOut", isDirectory: true)
        for d in [dirA, dirB, dirC, dirD, dirOut] {
            try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        }

        let preset = SavedPreset.defaultTemplates[0]
        let ruleA = WatchFolderRule(name: "A", inputDirectoryPath: dirA.path, presetID: preset.id, outputDestination: .customDirectory(path: dirB.path, bookmarkData: nil))
        let ruleB = WatchFolderRule(name: "B", inputDirectoryPath: dirB.path, presetID: preset.id, outputDestination: .customDirectory(path: dirC.path, bookmarkData: nil))
        let ruleC = WatchFolderRule(name: "C", inputDirectoryPath: dirC.path, presetID: preset.id, outputDestination: .customDirectory(path: dirD.path, bookmarkData: nil))
        let ruleDClosing = WatchFolderRule(name: "D", inputDirectoryPath: dirD.path, presetID: preset.id, outputDestination: .customDirectory(path: dirA.path, bookmarkData: nil))
        let ruleDNonCyclic = WatchFolderRule(name: "D", inputDirectoryPath: dirD.path, presetID: preset.id, outputDestination: .customDirectory(path: dirOut.path, bookmarkData: nil))

        // 4-hop cycle A -> B -> C -> D -> A MUST be rejected
        let cycleResult = WatchFolderCycleDetector.detectCycle(
            candidateRule: ruleDClosing,
            existingRules: [ruleA, ruleB, ruleC],
            availablePresets: [preset]
        )
        XCTAssertTrue(cycleResult.hasCycle)
        XCTAssertEqual(cycleResult.cycleRuleIDs.count, 4)

        let validationRejected = WatchFolderValidator.validate(
            rule: ruleDClosing,
            existingRules: [ruleA, ruleB, ruleC],
            availablePresets: [preset]
        )
        XCTAssertFalse(validationRejected.isValid)
        XCTAssertTrue(validationRejected.errorMessage?.contains("cycle") == true)

        // Bulk validateRuleSet catches multi-hop cycles too
        XCTAssertFalse(WatchFolderValidator.validateRuleSet(rules: [ruleA, ruleB, ruleC, ruleDClosing]).isValid)

        // Non-cyclic chain A -> B -> C -> D -> Out passes
        let acyclicResult = WatchFolderValidator.validate(
            rule: ruleDNonCyclic,
            existingRules: [ruleA, ruleB, ruleC],
            availablePresets: [preset]
        )
        XCTAssertTrue(acyclicResult.isValid)
    }

    @MainActor
    func testWatchFolderGenerationIsolationCancellationBoundedRetryAndDryRunReadOnly() async throws {
        let watchDir = tempDir.appendingPathComponent("watch-pipe", isDirectory: true)
        let outDir = tempDir.appendingPathComponent("watch-out", isDirectory: true)
        try FileManager.default.createDirectory(at: watchDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)

        let inputFile = watchDir.appendingPathComponent("photo.png")
        try Data("pngdata".utf8).write(to: inputFile)

        let storeURL = tempDir.appendingPathComponent("wf-store.json")
        let store = WatchFolderStore(fileURL: storeURL)
        let presetStore = PresetStore(fileURL: tempDir.appendingPathComponent("presets-wf.json"))
        let presetManager = PresetManager(store: presetStore)
        let manager = ConversionManager(restoreQueueOnInit: false)
        let queue = ConversionQueue(conversionManager: manager)
        let wfManager = WatchFolderManager(
            store: store,
            presetManager: presetManager,
            conversionManager: manager,
            conversionQueue: queue
        )

        let pipeline = AutomationPipeline(
            name: "Test Pipe",
            steps: [PipelineStep(kind: .stripMetadata)]
        )
        wfManager.availablePipelinesProvider = { [pipeline] }

        let rule = WatchFolderRule(
            name: "Pipe Rule",
            inputDirectoryPath: watchDir.path,
            presetID: presetManager.presets.first?.id ?? UUID(),
            pipelineID: pipeline.id,
            outputDestination: .customDirectory(path: outDir.path, bookmarkData: nil),
            settleDelaySeconds: 0.05,
            maxStabilityWaitSeconds: 2.0,
            postAction: .moveToArchiveSubfolder(name: "Archive"),
            maxAutoRetries: 1,
            retryBackoffSeconds: 0.05
        )
        XCTAssertTrue(wfManager.addRule(rule).isValid)

        // 1. Read-only dryRunPreview snapshot test
        let beforeStoreSnap = wfManager.store.snapshot
        let beforeDirEntries = try FileManager.default.contentsOfDirectory(atPath: watchDir.path).sorted()
        let beforeOutEntries = try FileManager.default.contentsOfDirectory(atPath: outDir.path).sorted()
        let preview = wfManager.dryRunPreview(for: rule)
        XCTAssertEqual(preview.matchingItems.count, 1)
        XCTAssertEqual(wfManager.store.snapshot, beforeStoreSnap)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: watchDir.path).sorted(), beforeDirEntries)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: outDir.path).sorted(), beforeOutEntries)

        // 2. Generation isolation & end-to-end cancellation
        final class RunState: @unchecked Sendable {
            private let lock = NSLock()
            var attempts = 0
            var wasCancelled = false
            var failFirst = false
            func nextAttempt() -> Int {
                lock.lock(); defer { lock.unlock() }
                attempts += 1
                return attempts
            }
            func markCancelled() {
                lock.lock(); wasCancelled = true; lock.unlock()
            }
            func getCancelled() -> Bool {
                lock.lock(); defer { lock.unlock() }
                return wasCancelled
            }
            func getAttempts() -> Int {
                lock.lock(); defer { lock.unlock() }
                return attempts
            }
        }

        let cancelState = RunState()
        wfManager.pipelineExecutor = { _, inURL, destDir, _ in
            _ = cancelState.nextAttempt()
            do {
                try await Task.sleep(nanoseconds: 5_000_000_000)
            } catch is CancellationError {
                cancelState.markCancelled()
                throw CancellationError()
            }
            let out = destDir.appendingPathComponent("should_never_commit_\(inURL.lastPathComponent)")
            try Data("bad".utf8).write(to: out)
            return PipelineRunResult(inputURL: inURL, outputURL: out, outputFormat: .png, executedStepsCount: 1, duration: 0.1, warnings: [])
        }

        let genBefore = wfManager.currentGeneration(for: rule.id)
        wfManager.handleDetectedFiles([inputFile], for: rule.id)

        // Wait until pipeline task becomes active
        for _ in 0..<40 {
            if wfManager.activePipelineTaskCount > 0 { break }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        XCTAssertEqual(wfManager.activePipelineTaskCount, 1)

        // Updating rule advances generation and cancels stale active pipeline
        var updatedRule = rule
        updatedRule.name = "Pipe Rule v2"
        XCTAssertTrue(wfManager.updateRule(updatedRule).isValid)
        XCTAssertGreaterThan(wfManager.currentGeneration(for: rule.id), genBefore)

        for _ in 0..<40 {
            if cancelState.getCancelled() { break }
            try await Task.sleep(nanoseconds: 25_000_000)
        }
        XCTAssertTrue(cancelState.getCancelled(), "Updating rule must cancel stale active pipeline task")
        XCTAssertTrue(FileManager.default.fileExists(atPath: inputFile.path), "Source must remain untouched on cancelled pipeline")

        // 3. Bounded idempotent retry: fail once, succeed on attempt 2, archive source exactly once
        let retryState = RunState()
        let outFile = outDir.appendingPathComponent("retry_out.png")
        wfManager.pipelineExecutor = { _, inURL, _, _ in
            let n = retryState.nextAttempt()
            if n == 1 {
                throw ConversionError.engineExecutionFailed("transient glitch", underlyingError: nil)
            }
            try Data("converted-bytes".utf8).write(to: outFile)
            return PipelineRunResult(inputURL: inURL, outputURL: outFile, outputFormat: .png, executedStepsCount: 1, duration: 0.05, warnings: [])
        }
        wfManager.handleDetectedFiles([inputFile], for: rule.id, forceReprocess: true)

        for _ in 0..<80 {
            if FileManager.default.fileExists(atPath: outFile.path) { break }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        try await Task.sleep(nanoseconds: 150_000_000)

        XCTAssertEqual(retryState.getAttempts(), 2)
        XCTAssertTrue(FileManager.default.fileExists(atPath: outFile.path))
        let archiveDir = watchDir.appendingPathComponent("Archive", isDirectory: true)
        let archivedFiles = (try? FileManager.default.contentsOfDirectory(atPath: archiveDir.path)) ?? []
        XCTAssertEqual(archivedFiles.count, 1, "Archive post-action must execute exactly once")
        wfManager.stopAll()
    }

    // MARK: - 3. Feature #8: Shareable Workflow Bundle (.lcworkflow + Diff)

    func testWorkflowBundleSanitizationFutureSchemaResilientDecodeAndSemanticDiff() throws {
        let presetID = UUID(uuidString: "30000000-0000-0000-0000-000000000001")!
        let otherPresetID = UUID(uuidString: "30000000-0000-0000-0000-000000000099")!
        let pipelineID = UUID(uuidString: "40000000-0000-0000-0000-000000000001")!
        let watchID = UUID(uuidString: "50000000-0000-0000-0000-000000000001")!
        let renameID = UUID(uuidString: "60000000-0000-0000-0000-000000000001")!

        let dirtyPreset = SavedPreset(
            id: presetID,
            name: "Shareable WebP",
            description: "Saved by /Users/secretuser/Desktop",
            targetFormat: .webp,
            options: ConversionOptions(customOptions: ["pdf_password": "TopSecretPassword!", "quality_note": "ok"]),
            outputDestinationPolicy: .customDirectory(path: "/Users/secretuser/Outputs")
        )
        let pipeline = AutomationPipeline(
            id: pipelineID,
            name: "Clean Pipeline",
            description: "Clean image",
            steps: [PipelineStep(kind: .stripMetadata)]
        )
        let dirtyRule = WatchFolderRule(
            id: watchID,
            name: "Downloads Rule",
            inputDirectoryPath: "/Users/secretuser/Downloads",
            inputBookmarkData: Data("SECRET_BOOKMARK_BLOB".utf8),
            presetID: presetID,
            pipelineID: pipelineID,
            outputDestination: .customDirectory(path: "/Users/secretuser/CustomOut", bookmarkData: Data("OUT_BOOKMARK".utf8))
        )
        let renamePreset = BatchRenameTemplatePreset(
            id: renameID,
            name: "Date Template",
            rules: BatchRenameRules(template: "{date}_{name}")
        )

        // 1. Export sanitizer strips local paths, customDirectory, pdf_password, and bookmark blobs
        let sanitized = WorkflowBundleSanitizer.sanitizeForExport(
            presets: [dirtyPreset],
            pipelines: [pipeline],
            watchFolderRules: [dirtyRule],
            batchRenamePresets: [renamePreset],
            appVersion: "2.3.1",
            exportedAt: Date(timeIntervalSince1970: 100)
        )
        let encoded = try WorkflowShareCoordinator.encodeWorkflowBundle(sanitized)
        let encodedText = String(decoding: encoded, as: UTF8.self)
        XCTAssertFalse(encodedText.contains("secretuser"))
        XCTAssertFalse(encodedText.contains("TopSecretPassword"))
        XCTAssertFalse(encodedText.contains("SECRET_BOOKMARK_BLOB"))
        XCTAssertFalse(encodedText.contains("OUT_BOOKMARK"))
        XCTAssertFalse(sanitized.redactionSummary.isEmpty)
        XCTAssertEqual(sanitized.presets.first?.outputDestinationPolicy, .defaultLocation)
        XCTAssertNil(sanitized.presets.first?.options.customOptions["pdf_password"])
        XCTAssertEqual(sanitized.watchFolderTemplates.first?.folderDisplayNameHint, "Downloads")

        // 2. Round-trip decode & diff against identical bundle with changed timestamps -> unchanged
        var reordered = sanitized
        reordered.presets[0].createdAt = Date(timeIntervalSince1970: 99999)
        reordered.presets[0].modifiedAt = Date(timeIntervalSince1970: 99999)
        let unchangedDiff = WorkflowBundleDiffEngine.diffBundles(baseline: sanitized, candidate: reordered)
        XCTAssertEqual(unchangedDiff.addedCount, 0)
        XCTAssertEqual(unchangedDiff.modifiedCount, 0)
        XCTAssertEqual(unchangedDiff.unchangedCount, 4)

        // 3. Changing persistent cross-entity reference UUID (`presetID`) MUST show up as .modified
        var refChanged = sanitized
        refChanged.watchFolderTemplates[0].presetID = otherPresetID
        let refDiff = WorkflowBundleDiffEngine.diffBundles(baseline: sanitized, candidate: refChanged)
        XCTAssertEqual(refDiff.modifiedCount, 1)
        let modItem = try XCTUnwrap(refDiff.items.first { $0.changeKind == .modified })
        XCTAssertEqual(modItem.entityKind, .watchFolderTemplate)
        XCTAssertTrue(modItem.changedFields.contains("presetID"))

        // 4. Unsupported future schemaVersion MUST be rejected completely
        let futureJSON = Data(#"{"schemaVersion":99,"bundleKind":"localconvert.workflow","presets":[]}"#.utf8)
        XCTAssertThrowsError(try WorkflowBundleDecoder.decodePreview(from: futureJSON)) { err in
            XCTAssertEqual(err as? WorkflowShareError, .invalidSchemaVersion(99))
        }

        // 5. Resilient partial decoding skips malformed item and reports reason
        let validPresetObj = try JSONSerialization.jsonObject(with: JSONEncoder.iso8601Encoder.encode(sanitized.presets[0]))
        let partialObj: [String: Any] = [
            "schemaVersion": 1,
            "bundleKind": "localconvert.workflow",
            "presets": [validPresetObj, ["id": "not-a-uuid", "name": ""]],
            "pipelines": [["id": UUID().uuidString, "name": "Empty Pipe", "steps": []]]
        ]
        let partialData = try JSONSerialization.data(withJSONObject: partialObj)
        let partialPreview = try WorkflowBundleDecoder.decodePreview(from: partialData)
        XCTAssertEqual(partialPreview.envelope.presets.count, 1)
        XCTAssertEqual(partialPreview.skippedItems.count, 2)
    }

    @MainActor
    func testWorkflowBundleOpenRoutingIsNonMutatingAndTransactionRollsBack() throws {
        let presetStore = PresetStore(fileURL: tempDir.appendingPathComponent("presets-tx.json"))
        let presetManager = PresetManager(store: presetStore)
        let pipelineManager = PipelineManager(fileURL: tempDir.appendingPathComponent("pipelines-tx.json"))
        let suiteName = "LocalConvert-M53B-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let renameStore = BatchRenameTemplatePresetStore(defaults: defaults)

        let beforePresets = presetManager.store.userPresets
        let beforePipelines = pipelineManager.pipelines
        let beforeRenames = renameStore.loadCustomPresets()

        let incomingPreset = SavedPreset(name: "TX Preset", targetFormat: .webp)
        let incomingPipeline = AutomationPipeline(name: "TX Pipeline", steps: [PipelineStep(kind: .stripMetadata)])
        let incomingRename = BatchRenameTemplatePreset(name: "TX Rename", rules: BatchRenameRules(template: "{name}_tx"))
        let bundle = WorkflowBundleSanitizer.sanitizeForExport(
            presets: [incomingPreset],
            pipelines: [incomingPipeline],
            watchFolderRules: [],
            batchRenamePresets: [incomingRename]
        )

        let bundleURL = tempDir.appendingPathComponent("sample.lcworkflow")
        try WorkflowShareCoordinator.exportWorkflowBundle(bundle, to: bundleURL)

        // Opening .lcworkflow via URL router MUST NOT mutate stores before confirmation
        let appState = AppState(
            watchFolderStoreURL: tempDir.appendingPathComponent("wf-open-test.json"),
            historyManager: HistoryManager(fileURL: tempDir.appendingPathComponent("hist-open-test.json"))
        )
        let handled = WorkflowShareCoordinator.handleOpenedWorkflowURL(
            bundleURL,
            presetManager: presetManager,
            pipelineManager: pipelineManager,
            renamePresetStore: renameStore,
            appState: appState
        )
        XCTAssertTrue(handled)
        XCTAssertNotNil(appState.pendingWorkflowBundlePreview)
        XCTAssertEqual(presetManager.store.userPresets, beforePresets)
        XCTAssertEqual(pipelineManager.pipelines, beforePipelines)
        XCTAssertEqual(renameStore.loadCustomPresets(), beforeRenames)

        // Mid-transaction failure MUST roll back EVERY store cleanly
        enum SimulatedFailure: Error { case boom }
        XCTAssertThrowsError(
            try WorkflowBundleTransactionApplier.apply(
                bundle: bundle,
                presetManager: presetManager,
                pipelineManager: pipelineManager,
                renamePresetStore: renameStore,
                beforeCommitHook: { throw SimulatedFailure.boom }
            )
        )
        XCTAssertEqual(presetManager.store.userPresets, beforePresets)
        XCTAssertEqual(pipelineManager.pipelines, beforePipelines)
        XCTAssertEqual(renameStore.loadCustomPresets(), beforeRenames)

        // Confirmed commit applies cleanly
        let result = try WorkflowBundleTransactionApplier.apply(
            bundle: bundle,
            presetManager: presetManager,
            pipelineManager: pipelineManager,
            renamePresetStore: renameStore
        )
        XCTAssertEqual(result.appliedPresetCount, 1)
        XCTAssertEqual(result.appliedPipelineCount, 1)
        XCTAssertEqual(result.appliedRenamePresetCount, 1)
        XCTAssertTrue(presetManager.presets.contains(where: { $0.id == incomingPreset.id }))
        XCTAssertTrue(pipelineManager.pipelines.contains(where: { $0.id == incomingPipeline.id }))
        XCTAssertTrue(renameStore.loadCustomPresets().contains(where: { $0.id == incomingRename.id }))
    }

    func testBuiltAppInfoPlistRegistersLCWorkflowDocumentType() throws {
        let info = try XCTUnwrap(Bundle.main.infoDictionary)
        let docTypes = try XCTUnwrap(info["CFBundleDocumentTypes"] as? [[String: Any]])
        let workflowDoc = try XCTUnwrap(docTypes.first { dict in
            (dict["LSItemContentTypes"] as? [String])?.contains("com.localconvert.workflow") == true
        })
        XCTAssertEqual(workflowDoc["CFBundleTypeRole"] as? String, "Editor")

        let exportedUTIs = try XCTUnwrap(info["UTExportedTypeDeclarations"] as? [[String: Any]])
        let workflowUTI = try XCTUnwrap(exportedUTIs.first { $0["UTTypeIdentifier"] as? String == "com.localconvert.workflow" })
        let conforms = try XCTUnwrap(workflowUTI["UTTypeConformsTo"] as? [String])
        XCTAssertTrue(conforms.contains("public.json"))
        XCTAssertTrue(conforms.contains("public.data"))
        let tagSpec = try XCTUnwrap(workflowUTI["UTTypeTagSpecification"] as? [String: Any])
        let exts = try XCTUnwrap(tagSpec["public.filename-extension"] as? [String])
        XCTAssertTrue(exts.contains("lcworkflow"))
    }

    // MARK: - 4. EN / TR 820x580 Layout Smoke Tests

    @MainActor
    func testWaveBViewsRenderAt820x580InEnglishAndTurkish() {
        let bundle = WorkflowBundleEnvelope(
            presets: [SavedPreset(name: "Demo", targetFormat: .webp)]
        )
        let preview = WorkflowBundleImportPreview(
            envelope: bundle,
            skippedItems: [WorkflowBundleSkippedItem(section: .pipeline, index: 1, reason: "Empty steps")],
            diffReport: WorkflowBundleDiffEngine.diff(bundle: bundle, againstLocalPresets: [], localPipelines: []),
            detectedRedactionNotices: ["Stripped local path"]
        )

        for locale in [Locale(identifier: "en"), Locale(identifier: "tr")] {
            let previewHost = NSHostingView(
                rootView: WorkflowBundleImportPreviewSheet(
                    preview: preview,
                    onCancel: {},
                    onConfirmImport: { _ in }
                )
                .environment(\.locale, locale)
                .frame(width: 820, height: 580)
            )
            previewHost.frame = NSRect(x: 0, y: 0, width: 820, height: 580)
            previewHost.layoutSubtreeIfNeeded()
            XCTAssertFalse(previewHost.fittingSize.width.isNaN)
            XCTAssertFalse(previewHost.fittingSize.height.isNaN)
        }
    }
}

private extension JSONEncoder {
    static var iso8601Encoder: JSONEncoder {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601
        return e
    }
}
