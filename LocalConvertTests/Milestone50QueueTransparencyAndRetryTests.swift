import XCTest
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
@testable import LocalConvert

@MainActor
final class Milestone50QueueTransparencyAndRetryTests: XCTestCase {

    private var sandbox: TestSandbox!

    override func setUp() async throws {
        continueAfterFailure = false
        sandbox = try TestSandbox(runID: "M50-Phase1-Queue-\(UUID().uuidString)")
        AppStoragePaths.setTestOverrides(
            sandboxRoot: sandbox.rootURL,
            defaultsSuiteName: sandbox.userDefaultsSuiteName
        )
    }

    override func tearDown() async throws {
        AppStoragePaths.clearTestOverrides()
        if let sandbox {
            if case .failure(let error) = sandbox.cleanup() {
                XCTFail("TestSandbox cleanup failed: \(error.localizedDescription)")
            }
        }
        sandbox = nil
    }

    // MARK: - Helpers

    private func makeManagerAndQueue(registry: ConversionRegistry = .shared) -> (ConversionManager, ConversionQueue) {
        let defaults = UserDefaults(suiteName: sandbox.userDefaultsSuiteName)!
        let settings = AppSettings(defaults: defaults)
        settings.saveConversionHistory = false
        settings.restoreUnfinishedQueueOnLaunch = false
        settings.preventSleepWhileConverting = false
        let manager = ConversionManager(
            registry: registry,
            historyManager: HistoryManager(fileURL: sandbox.historyFileURL),
            settings: settings,
            queueStore: PersistentQueueStore(fileURL: sandbox.rootURL.appendingPathComponent("queue.json")),
            restoreQueueOnInit: false
        )
        let queue = ConversionQueue(
            conversionManager: manager,
            settings: settings
        )
        return (manager, queue)
    }

    private func makeSamplePNG(named name: String, width: Int = 48, height: Int = 48) throws -> URL {
        let url = sandbox.documentsURL.appendingPathComponent(name)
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
            throw NSError(domain: "M50Phase1Tests", code: 1)
        }
        CGImageDestinationAddImage(dest, img, nil)
        XCTAssertTrue(CGImageDestinationFinalize(dest))
        return url
    }

    private func waitUntil(timeout: TimeInterval = 10.0, condition: @MainActor () -> Bool) async -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if condition() { return true }
            try? await Task.sleep(for: .milliseconds(25))
        }
        return condition()
    }

    // MARK: - Group 1: Queue Retry Tests

    func testRetryEnabledOnlyOnFailedJobsAndPreservesOrOverridesOptionsSnapshot() async throws {
        let (manager, queue) = makeManagerAndQueue()
        let srcURL = try makeSamplePNG(named: "retry_snapshot.png")

        var snapshotOpts = ConversionOptions.default
        snapshotOpts.imageQuality = 0.72
        let job = ConversionJob(
            inputURLs: [srcURL],
            inputFormat: .png,
            outputFormat: .jpg,
            outputDirectory: sandbox.outputsURL,
            options: snapshotOpts,
            presetName: "SnapshotPreset"
        )
        manager.registerPending(job: job)

        // Queued -> ineligible
        XCTAssertFalse(manager.retryEligibility(for: job.id).isEligible)
        XCTAssertNil(manager.retry(jobId: job.id, using: queue))

        // Running -> ineligible
        manager.jobStatuses[job.id] = .converting(.stage(.processing, fraction: 0.4, message: "Encoding..."))
        XCTAssertFalse(manager.retryEligibility(for: job.id).isEligible)
        XCTAssertNil(manager.retry(jobId: job.id, using: queue))

        // Completed -> ineligible
        let completedRes = ConversionResult(outputURL: sandbox.outputsURL.appendingPathComponent("done.jpg"), outputFormat: .jpg, fileSize: 100, duration: 0.1, engineName: "ImageEngine")
        manager.jobStatuses[job.id] = .completed(completedRes)
        XCTAssertFalse(manager.retryEligibility(for: job.id).isEligible)
        XCTAssertNil(manager.retry(jobId: job.id, using: queue))

        // Cancelled -> ineligible
        manager.jobStatuses[job.id] = .cancelled
        XCTAssertFalse(manager.retryEligibility(for: job.id).isEligible)
        XCTAssertNil(manager.retry(jobId: job.id, using: queue))

        // Failed (retryable transient failure) -> eligible and preserves snapshot by default
        manager.jobStatuses[job.id] = .failed(.engineExecutionFailed("Transient encoder error", underlyingError: nil))
        XCTAssertEqual(manager.retryEligibility(for: job.id), .eligible)

        let retried = try XCTUnwrap(manager.retry(jobId: job.id, using: queue))
        XCTAssertNotEqual(retried.id, job.id)
        XCTAssertEqual(retried.options.imageQuality, 0.72)
        XCTAssertEqual(retried.presetName, "SnapshotPreset")

        let finished = await waitUntil { !queue.isProcessing }
        XCTAssertTrue(finished)
        guard case .completed(let outRes) = manager.status(for: retried.id) else {
            return XCTFail("Expected retried job to succeed, got \(manager.status(for: retried.id))")
        }
        XCTAssertTrue(FileManager.default.fileExists(atPath: outRes.outputURL.path))

        // Explicit overrideOptions contract
        let failedForOverride = ConversionJob(
            inputURLs: [srcURL],
            inputFormat: .png,
            outputFormat: .jpg,
            outputDirectory: sandbox.outputsURL,
            options: snapshotOpts
        )
        manager.registerPending(job: failedForOverride)
        manager.jobStatuses[failedForOverride.id] = .failed(.engineExecutionFailed("Disk busy", underlyingError: nil))

        var editedOptions = ConversionOptions.default
        editedOptions.imageQuality = 0.95
        let overriddenRetry = try XCTUnwrap(manager.retry(jobId: failedForOverride.id, using: queue, overrideOptions: editedOptions))
        XCTAssertEqual(overriddenRetry.options.imageQuality, 0.95)
        let finishedOverride = await waitUntil { !queue.isProcessing }
        XCTAssertTrue(finishedOverride)
    }

    func testDuplicateRapidRetryRejectedAndPartialArtifactsCleanedBeforeRetry() async throws {
        let (manager, queue) = makeManagerAndQueue()
        let srcURL = try makeSamplePNG(named: "partial_cleanup.png")
        let failedJob = ConversionJob(
            inputURLs: [srcURL],
            inputFormat: .png,
            outputFormat: .jpg,
            outputDirectory: sandbox.outputsURL,
            options: .default
        )
        manager.registerPending(job: failedJob)
        manager.jobStatuses[failedJob.id] = .failed(.engineExecutionFailed("Interrupted write", underlyingError: nil))

        // Create both a tracked partial output and a 0-byte leftover file in outputDirectory
        let trackedPartial = sandbox.outputsURL.appendingPathComponent(".localconvert_partial_cleanup_stale.tmp")
        try Data("partial-bytes".utf8).write(to: trackedPartial)
        let zeroByteTarget = sandbox.outputsURL.appendingPathComponent("partial_cleanup.jpg")
        try Data().write(to: zeroByteTarget)
        manager.registerFailedAttemptArtifact(trackedPartial, for: failedJob.id)

        // Rapid double-click retry on the same job ID: first succeeds, second is rejected
        let firstRetry = manager.retry(jobId: failedJob.id, using: queue)
        let secondRetry = manager.retry(jobId: failedJob.id, using: queue)

        XCTAssertNotNil(firstRetry)
        XCTAssertNil(secondRetry, "Duplicate rapid retry for the same item must be blocked")

        // Stale partial artifacts cleaned up, original source untouched
        XCTAssertFalse(FileManager.default.fileExists(atPath: trackedPartial.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: srcURL.path))

        let finished = await waitUntil { !queue.isProcessing }
        XCTAssertTrue(finished)
        if let firstRetry, case .completed(let res) = manager.status(for: firstRetry.id) {
            XCTAssertGreaterThan(res.fileSize, 0)
            XCTAssertTrue(FileManager.default.fileExists(atPath: res.outputURL.path))
        } else {
            XCTFail("Expected retried job to complete cleanly")
        }
    }

    func testNonRetryableFailuresMissingSourceUnreadableAndUnsupportedBlockedWithClearReason() throws {
        let (manager, queue) = makeManagerAndQueue()

        // 1. Missing source file
        let missingURL = sandbox.documentsURL.appendingPathComponent("gone.png")
        let missingJob = ConversionJob(
            inputURLs: [missingURL],
            inputFormat: .png,
            outputFormat: .jpg,
            outputDirectory: sandbox.outputsURL
        )
        manager.registerPending(job: missingJob)
        manager.jobStatuses[missingJob.id] = .failed(.inputFileNotFound(missingURL))

        let missingEligibility = manager.retryEligibility(for: missingJob.id)
        XCTAssertFalse(missingEligibility.isEligible)
        XCTAssertEqual(
            missingEligibility.reason,
            String(localized: "Cannot retry: source file \"\(missingURL.lastPathComponent)\" is missing.")
        )
        XCTAssertNil(manager.retry(jobId: missingJob.id, using: queue))

        // 2. Unreadable source file (chmod 000)
        let unreadableURL = try makeSamplePNG(named: "locked_source.png")
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: unreadableURL.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: unreadableURL.path) }

        let unreadableJob = ConversionJob(
            inputURLs: [unreadableURL],
            inputFormat: .png,
            outputFormat: .jpg,
            outputDirectory: sandbox.outputsURL
        )
        manager.registerPending(job: unreadableJob)
        manager.jobStatuses[unreadableJob.id] = .failed(.engineExecutionFailed("Permission denied", underlyingError: nil))

        let unreadableEligibility = manager.retryEligibility(for: unreadableJob.id)
        XCTAssertFalse(unreadableEligibility.isEligible)
        XCTAssertEqual(
            unreadableEligibility.reason,
            String(localized: "Cannot retry: source file \"\(unreadableURL.lastPathComponent)\" is not readable.")
        )
        XCTAssertNil(manager.retry(jobId: unreadableJob.id, using: queue))

        // 3. Permanently unsupported conversion
        let validURL = try makeSamplePNG(named: "unsupported_target.png")
        let unsupportedJob = ConversionJob(
            inputURLs: [validURL],
            inputFormat: .png,
            outputFormat: .mp3,
            outputDirectory: sandbox.outputsURL
        )
        manager.registerPending(job: unsupportedJob)
        manager.jobStatuses[unsupportedJob.id] = .failed(.unsupportedConversion(from: .png, to: .mp3))

        let unsupportedEligibility = manager.retryEligibility(for: unsupportedJob.id)
        XCTAssertFalse(unsupportedEligibility.isEligible)
        XCTAssertEqual(
            unsupportedEligibility.reason,
            String(localized: "Cannot retry: this format conversion is not supported.")
        )
        XCTAssertNil(manager.retry(jobId: unsupportedJob.id, using: queue))

        // retryFailedJobs must skip all 3 ineligible jobs
        XCTAssertEqual(manager.retryableFailedJobsCount, 0)
        XCTAssertTrue(manager.retryFailedJobs(using: queue).isEmpty)
    }

    func testRevealOutputInFinderVerifiesFileExistence() throws {
        let existing = try makeSamplePNG(named: "reveal_exists.png")
        let missing = sandbox.outputsURL.appendingPathComponent("reveal_missing.png")

        var revealedURLs: [URL] = []
        let ok = ConversionManager.revealOutputInFinder(existing) { urls in
            revealedURLs = urls
        }
        XCTAssertTrue(ok)
        XCTAssertEqual(revealedURLs.map(\.standardizedFileURL), [existing.standardizedFileURL])

        var missingCalled = false
        let missingOK = ConversionManager.revealOutputInFinder(missing) { _ in
            missingCalled = true
        }
        XCTAssertFalse(missingOK)
        XCTAssertFalse(missingCalled)
    }

    // MARK: - Group 2: Pipeline Stage Tests

    func testPipelineStageSequenceForSuccessfulConversion() async throws {
        let (manager, queue) = makeManagerAndQueue()
        let srcURL = try makeSamplePNG(named: "stage_success.png")
        let job = ConversionJob(
            inputURLs: [srcURL],
            inputFormat: .png,
            outputFormat: .jpg,
            outputDirectory: sandbox.outputsURL
        )

        queue.enqueue(job: job)
        let done = await waitUntil { !queue.isProcessing }
        XCTAssertTrue(done)

        guard case .completed = manager.status(for: job.id) else {
            return XCTFail("Expected job completion, got \(manager.status(for: job.id))")
        }

        let history = manager.stageHistory(for: job.id)
        XCTAssertEqual(history.first, .queued)
        XCTAssertEqual(history.last, .completed)
        XCTAssertEqual(manager.pipelineStage(for: job.id), .completed)

        // Verify exact ordered milestone stages emitted by coordinator/engine
        let expectedCore: [ConversionPipelineStage] = [.queued, .validating, .preparing, .processing, .finalizing, .completed]
        var cursor = 0
        for stage in history {
            if cursor < expectedCore.count && stage == expectedCore[cursor] {
                cursor += 1
            }
        }
        XCTAssertEqual(cursor, expectedCore.count, "Expected ordered pipeline stages \(expectedCore), observed \(history)")
    }

    func testPipelineStagePropagationForValidationFailureAndExecutionFailure() async throws {
        let (manager, queue) = makeManagerAndQueue()

        // 1. Validation-stage failure (missing file)
        let missingURL = sandbox.documentsURL.appendingPathComponent("missing_stage.png")
        let missingJob = ConversionJob(
            inputURLs: [missingURL],
            inputFormat: .png,
            outputFormat: .jpg,
            outputDirectory: sandbox.outputsURL
        )

        // 2. Execution-stage failure (corrupt PNG payload reaches engine processing)
        let corruptURL = sandbox.documentsURL.appendingPathComponent("corrupt_stage.png")
        try Data("NOT_A_VALID_PNG_IMAGE".utf8).write(to: corruptURL)
        let corruptJob = ConversionJob(
            inputURLs: [corruptURL],
            inputFormat: .png,
            outputFormat: .jpg,
            outputDirectory: sandbox.outputsURL
        )

        queue.enqueue(jobs: [missingJob, corruptJob])
        let done = await waitUntil { !queue.isProcessing }
        XCTAssertTrue(done)

        // Missing file failed at validating stage without fabricating processing/finalizing
        XCTAssertEqual(manager.pipelineStage(for: missingJob.id), .failed)
        XCTAssertEqual(manager.stageHistory(for: missingJob.id), [.queued, .validating, .failed])
        if case .inputFileNotFound = manager.error(for: missingJob.id) {
            // Expected
        } else {
            XCTFail("Expected inputFileNotFound error, got \(String(describing: manager.error(for: missingJob.id)))")
        }

        // Corrupt file progressed through validating -> preparing -> processing -> failed
        XCTAssertEqual(manager.pipelineStage(for: corruptJob.id), .failed)
        let corruptHistory = manager.stageHistory(for: corruptJob.id)
        XCTAssertTrue(corruptHistory.contains(.validating))
        XCTAssertTrue(corruptHistory.contains(.preparing))
        XCTAssertTrue(corruptHistory.contains(.processing))
        XCTAssertEqual(corruptHistory.last, .failed)
        XCTAssertNotNil(manager.error(for: corruptJob.id))
    }
}
