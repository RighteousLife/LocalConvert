import XCTest
import SwiftUI
import AppKit
import AVFoundation
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
@testable import LocalConvert

@MainActor
final class Milestone32UpdatesSmartBarRetryAndHardeningTests: XCTestCase {

    private var sandbox: TestSandbox!
    private var previousAppState: AppState?

    override func setUp() async throws {
        continueAfterFailure = false
        previousAppState = AppState.shared
        sandbox = try TestSandbox(runID: "M32-Hardening-\(UUID().uuidString)")
        AppStoragePaths.setTestOverrides(
            sandboxRoot: sandbox.rootURL,
            defaultsSuiteName: sandbox.userDefaultsSuiteName
        )
        OutputReservationCoordinator.clearReservedOutputURLs()
        PipelineManager.shared.resetStarterTemplates()
        PresetManager.shared.resetToDefaults()
    }

    override func tearDown() async throws {
        PipelineManager.shared.resetStarterTemplates()
        PresetManager.shared.resetToDefaults()
        AppUpdateChecker.shared.cancelCheck()
        UpdateCheckSheetController.shared.isPresented = false
        OutputReservationCoordinator.clearReservedOutputURLs()
        AppStoragePaths.clearTestOverrides()
        AppState.shared = previousAppState
        if let sandbox {
            _ = sandbox.cleanup()
        }
        sandbox = nil
        previousAppState = nil
    }

    // MARK: - Helpers

    private final class MockUpdateTransport: UpdateCheckTransport, @unchecked Sendable {
        var callCount = 0
        var requestedURLs: [URL] = []
        var nextResult: Result<(Data, Int), Error>

        init(result: Result<(Data, Int), Error>) {
            self.nextResult = result
        }

        func fetchLatestReleaseData(from url: URL) async throws -> (Data, URLResponse) {
            callCount += 1
            requestedURLs.append(url)
            switch nextResult {
            case .success(let (data, statusCode)):
                let response = HTTPURLResponse(
                    url: url,
                    statusCode: statusCode,
                    httpVersion: "HTTP/1.1",
                    headerFields: nil
                )!
                return (data, response)
            case .failure(let error):
                throw error
            }
        }
    }

    private func makeTestImage(name: String, width: Int = 120, height: Int = 90) throws -> URL {
        let url = sandbox.documentsURL.appendingPathComponent(name)
        let cs = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: cs,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            throw NSError(domain: "M32Test", code: 1)
        }
        ctx.setFillColor(NSColor.systemTeal.cgColor)
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        guard let image = ctx.makeImage(),
              let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else {
            throw NSError(domain: "M32Test", code: 2)
        }
        CGImageDestinationAddImage(dest, image, nil)
        XCTAssertTrue(CGImageDestinationFinalize(dest))
        return url
    }

    private func makeMockVideoURL(name: String) throws -> URL {
        let url = sandbox.documentsURL.appendingPathComponent(name)
        try Data("ftypmp42".utf8).write(to: url)
        return url
    }

    private func makeDroppedFile(url: URL, format: FileFormat) -> DroppedFile {
        let result = FileDetectionResult(
            url: url,
            detectedFormat: format,
            extensionFormat: format,
            utTypeFormat: format,
            magicBytesFormat: format,
            confidence: .high
        )
        return DroppedFile(url: url, detectionResult: result)
    }

    // MARK: - 1. AppUpdateChecker Semver, Mock JSON & Error Mapping

    func testAppUpdateCheckerSemverMockJSONAndOfflineRateLimitErrors() async throws {
        XCTAssertTrue(AppUpdateChecker.isVersion("2.1.0", newerThan: "2.0.1"))
        XCTAssertTrue(AppUpdateChecker.isVersion("v2.1.0", newerThan: "2.0.1"))
        XCTAssertFalse(AppUpdateChecker.isVersion("v2.1.0", newerThan: "2.1.0"))
        XCTAssertFalse(AppUpdateChecker.isVersion("2.0.1", newerThan: "2.1.0"))
        XCTAssertEqual(AppUpdateChecker.compareVersions("2.1.0", "v2.0.1"), .orderedDescending)
        XCTAssertEqual(AppUpdateChecker.compareVersions("v2.1.0", "2.1.0"), .orderedSame)

        let updatePayload = """
        {
          "tag_name": "v2.2.0",
          "name": "LocalConvert 2.2.0",
          "html_url": "https://github.com/RighteousLife/LocalConvert/releases/tag/v2.2.0",
          "published_at": "2026-12-04T12:00:00Z",
          "body": "Automation pipelines\\nAuto-subtitles\\nSmartBar shortcuts"
        }
        """.data(using: .utf8)!

        let transport = MockUpdateTransport(result: .success((updatePayload, 200)))
        let checker = AppUpdateChecker(
            transport: transport,
            currentVersionProvider: { "2.0.1" },
            currentBuildProvider: { "3" }
        )

        // Strict offline-first guarantee: init triggers zero requests
        XCTAssertEqual(transport.callCount, 0)
        XCTAssertEqual(checker.state, .idle)

        let result = try await checker.checkForUpdates()
        XCTAssertEqual(transport.callCount, 1)
        XCTAssertTrue(result.isUpdateAvailable)
        XCTAssertEqual(result.latestVersion, "2.2.0")
        XCTAssertEqual(result.releaseURL?.absoluteString, "https://github.com/RighteousLife/LocalConvert/releases/tag/v2.2.0")
        if case .updateAvailable(let st) = checker.state {
            XCTAssertEqual(st.latestVersion, "2.2.0")
        } else {
            XCTFail("Expected updateAvailable state")
        }

        // Up-to-date case
        let sameChecker = AppUpdateChecker(
            transport: MockUpdateTransport(result: .success((updatePayload, 200))),
            currentVersionProvider: { "2.2.0" },
            currentBuildProvider: { "4" }
        )
        let sameResult = try await sameChecker.checkForUpdates()
        XCTAssertFalse(sameResult.isUpdateAvailable)
        if case .upToDate(let st) = sameChecker.state {
            XCTAssertEqual(st.currentVersion, "2.2.0")
        } else {
            XCTFail("Expected upToDate state")
        }

        // Rate-limit HTTP 403 mapping
        let rateLimitChecker = AppUpdateChecker(
            transport: MockUpdateTransport(result: .success((Data(), 403))),
            currentVersionProvider: { "2.0.1" }
        )
        do {
            _ = try await rateLimitChecker.checkForUpdates()
            XCTFail("Expected rate-limit error")
        } catch {
            if case .failed(let msg) = rateLimitChecker.state {
                XCTAssertFalse(msg.isEmpty)
            } else {
                XCTFail("Expected failed state for 403")
            }
        }

        // Offline URLError mapping
        let offlineChecker = AppUpdateChecker(
            transport: MockUpdateTransport(result: .failure(URLError(.notConnectedToInternet))),
            currentVersionProvider: { "2.0.1" }
        )
        do {
            _ = try await offlineChecker.checkForUpdates()
            XCTFail("Expected offline error")
        } catch {
            if case .failed(let msg) = offlineChecker.state {
                XCTAssertFalse(msg.isEmpty)
            } else {
                XCTFail("Expected failed state for offline error")
            }
        }
    }

    // MARK: - 2. Contextual SmartBar M29-M31 Quick Actions & Routing

    func testSmartBarImageVideoAndPinnedPipelineSuggestionsAndRouting() throws {
        let artifacts = RecoveryArtifactManager(baseDirectoryURL: sandbox.recoveryArtifactsURL)
        let undo = UndoRedoCoordinator(journalDirectoryURL: sandbox.undoHistoryURL, artifactManager: artifacts)
        let history = HistoryManager(fileURL: sandbox.historyFileURL)
        let appState = AppState(
            undoCoordinator: undo,
            watchFolderStoreURL: sandbox.watchFoldersFileURL,
            historyManager: history,
            uitestingOutputDirectory: sandbox.outputsURL
        )

        let imageURL = try makeTestImage(name: "subject.png")
        let videoURL = try makeMockVideoURL(name: "clip.mp4")

        let imageFile = makeDroppedFile(url: imageURL, format: .png)
        let videoFile = makeDroppedFile(url: videoURL, format: .mp4)

        let pinnedImagePipeline = AutomationPipeline(
            name: "Cutout Studio",
            description: "Remove background and optimize",
            isPinnedForQuickActions: true,
            isBuiltIn: false,
            steps: [PipelineStep(kind: .removeBackground)]
        )
        PipelineManager.shared.save(pinnedImagePipeline)

        let imagePlan = SmartSuggestionEngine.suggest(
            for: [imageFile],
            pipelines: PipelineManager.shared.pipelines,
            locale: Locale(identifier: "en")
        )
        XCTAssertTrue(imagePlan.actions.contains(where: { $0.id == SmartSuggestionActionID.removeBackground }))
        XCTAssertTrue(imagePlan.actions.contains(where: { $0.id == SmartSuggestionActionID.runPipeline && $0.title.contains("Cutout Studio") }))

        let videoPlan = SmartSuggestionEngine.suggest(
            for: [videoFile],
            pipelines: PipelineManager.shared.pipelines,
            locale: Locale(identifier: "en")
        )
        XCTAssertTrue(videoPlan.actions.contains(where: { $0.id == SmartSuggestionActionID.videoGif }))
        XCTAssertTrue(videoPlan.actions.contains(where: { $0.id == SmartSuggestionActionID.videoSubtitles }))

        let mixedPlan = SmartSuggestionEngine.suggest(
            for: [imageFile, videoFile],
            pipelines: PipelineManager.shared.pipelines,
            locale: Locale(identifier: "en")
        )
        XCTAssertEqual(mixedPlan.actions.last?.id, SmartSuggestionActionID.convertAll)
        XCTAssertTrue(mixedPlan.actions.contains(where: { $0.id == SmartSuggestionActionID.videoGif }))
        XCTAssertTrue(mixedPlan.actions.contains(where: { $0.id == SmartSuggestionActionID.videoSubtitles }))

        // Route Image -> Image Toolbox Background Removal
        appState.addFiles(urls: [imageURL])
        SmartBarActionExecutor.routeToImageBackgroundRemoval(appState: appState)
        XCTAssertEqual(appState.selectedTab, .imageToolbox)
        XCTAssertEqual(appState.imageToolboxStore.selectedSection, .backgroundRemoval)

        // Route Video -> GIF & WebP + Auto-Subtitles
        appState.addFiles(urls: [videoURL])
        SmartBarActionExecutor.routeToVideoGifWebP(appState: appState)
        XCTAssertEqual(appState.selectedTab, .videoToolbox)
        XCTAssertEqual(appState.videoToolboxStore.selectedSection, .gifWebP)
        XCTAssertEqual(appState.videoToolboxStore.primaryVideoURL?.standardizedFileURL, videoURL.standardizedFileURL)

        SmartBarActionExecutor.routeToVideoAutoSubtitles(appState: appState)
        XCTAssertEqual(appState.selectedTab, .videoToolbox)
        XCTAssertEqual(appState.videoToolboxStore.selectedSection, .subtitles)
        XCTAssertEqual(appState.videoToolboxStore.primaryVideoURL?.standardizedFileURL, videoURL.standardizedFileURL)
    }

    // MARK: - 3. Batch Retry Failed & Power Assertion Balance

    func testRetryFailedJobsPreservesCompletedAndBalancesPowerAssertions() async throws {
        final class MockAssertionBackend: SleepAssertionBackend, @unchecked Sendable {
            var createdCount = 0
            var releasedCount = 0
            func createAssertion(reason: String) -> UInt32? {
                createdCount += 1
                return UInt32(createdCount)
            }
            func releaseAssertion(_ id: UInt32) {
                releasedCount += 1
            }
        }

        let defaults = try XCTUnwrap(UserDefaults(suiteName: sandbox.userDefaultsSuiteName))
        let settings = AppSettings(defaults: defaults)
        settings.preventSleepWhileConverting = true

        let registry = ConversionRegistry.shared
        let history = HistoryManager(fileURL: sandbox.historyFileURL)
        let queueStore = PersistentQueueStore(fileURL: sandbox.temporaryURL.appendingPathComponent("retry_queue.json"))
        let manager = ConversionManager(
            registry: registry,
            historyManager: history,
            settings: settings,
            queueStore: queueStore,
            restoreQueueOnInit: false
        )
        let backend = MockAssertionBackend()
        let sleepController = SystemSleepAssertionController(backend: backend)
        let queue = ConversionQueue(
            conversionManager: manager,
            settings: settings,
            sleepAssertionController: sleepController
        )

        let goodInput = try makeTestImage(name: "good.png", width: 48, height: 48)
        let recoverableInput = sandbox.documentsURL.appendingPathComponent("recoverable.png")
        let cancelledInput = try makeTestImage(name: "cancelled.png", width: 48, height: 48)

        let batchID = UUID()
        let goodJob = ConversionJob(
            inputURLs: [goodInput],
            inputFormat: .png,
            outputFormat: .jpg,
            outputDirectory: sandbox.outputsURL,
            options: ConversionOptions(),
            batchID: batchID
        )
        // Missing on disk first -> deterministically fails without corrupting filesystem
        let failJob = ConversionJob(
            inputURLs: [recoverableInput],
            inputFormat: .png,
            outputFormat: .jpg,
            outputDirectory: sandbox.outputsURL,
            options: ConversionOptions(),
            batchID: batchID,
            presetName: "Web Export"
        )
        let cancelledJob = ConversionJob(
            inputURLs: [cancelledInput],
            inputFormat: .png,
            outputFormat: .jpg,
            outputDirectory: sandbox.outputsURL,
            options: ConversionOptions(),
            batchID: batchID
        )

        let initialExp = expectation(description: "Initial batch finished")
        var didFulfillInitial = false
        queue.onQueueCompleted = {
            if !didFulfillInitial {
                didFulfillInitial = true
                initialExp.fulfill()
            }
        }

        queue.enqueue(jobs: [goodJob, failJob, cancelledJob])
        manager.cancel(jobId: cancelledJob.id)

        await fulfillment(of: [initialExp], timeout: 10.0)

        XCTAssertEqual(manager.completedJobs.map(\.id), [goodJob.id])
        XCTAssertEqual(manager.failedJobs.map(\.id), [failJob.id])
        XCTAssertEqual(manager.cancelledJobs.map(\.id), [cancelledJob.id])
        XCTAssertFalse(sleepController.isAssertionHeld)
        XCTAssertEqual(backend.createdCount, backend.releasedCount)

        // Materialize the previously missing input file, then retry only failed jobs
        _ = try makeTestImage(name: "recoverable.png", width: 48, height: 48)

        let retryExp = expectation(description: "Retry failed finished")
        var didFulfillRetry = false
        queue.onQueueCompleted = {
            if !didFulfillRetry {
                didFulfillRetry = true
                retryExp.fulfill()
            }
        }

        let retried = manager.retryFailedJobs(using: queue)
        XCTAssertEqual(retried.count, 1)
        let retriedJob = try XCTUnwrap(retried.first)
        XCTAssertNotEqual(retriedJob.id, failJob.id)
        XCTAssertEqual(retriedJob.outputDirectory.standardizedFileURL, sandbox.outputsURL.standardizedFileURL)
        XCTAssertEqual(retriedJob.presetName, "Web Export")
        XCTAssertEqual(retriedJob.batchID, batchID)

        await fulfillment(of: [retryExp], timeout: 10.0)

        // Completed & cancelled jobs remain untouched; failed list is now clear and retried output exists
        XCTAssertTrue(manager.failedJobs.isEmpty)
        XCTAssertTrue(manager.completedJobs.contains(where: { $0.id == goodJob.id }))
        XCTAssertTrue(manager.completedJobs.contains(where: { $0.id == retriedJob.id }))
        XCTAssertEqual(manager.cancelledJobs.map(\.id), [cancelledJob.id])
        XCTAssertFalse(sleepController.isAssertionHeld)
        XCTAssertEqual(backend.createdCount, backend.releasedCount)
    }

    // MARK: - 4. Hardening Checks (Manifest Container, AppIntents, Video Geometry, 820x580 EN & TR)

    func testHardeningManifestContainerPathAppIntentsVideoGeometryAnd820x580Layout() throws {
        // 4a. Sandboxed Quick Actions Manifest Path + No Pre-Creation of Missing Container
        let fakeLibrary = sandbox.temporaryURL.appendingPathComponent("FakeLibrary", isDirectory: true)
        try FileManager.default.createDirectory(at: fakeLibrary, withIntermediateDirectories: true)

        let expectedExtAppSupport = QuickActionsFavoritesManifestStore.extensionContainerDataAppSupportURL(libraryDirectory: fakeLibrary)
        let expectedExtManifest = QuickActionsFavoritesManifestStore.extensionContainerManifestURL(libraryDirectory: fakeLibrary)
        XCTAssertEqual(
            expectedExtManifest.path,
            fakeLibrary.path + "/Containers/com.localconvert.app.quickactions/Data/Library/Application Support/LocalConvert/quick-actions-manifest.json"
        )

        var preset = SavedPreset.defaultTemplates[0]
        preset.isPinnedForQuickActions = true
        let entry = QuickActionPinnedEntry(
            id: preset.id,
            name: preset.name,
            kind: "preset",
            icon: "slider.horizontal.3",
            subtitle: preset.description
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(QuickActionsFavoritesManifest(items: [entry]))

        try FileManager.default.createDirectory(at: expectedExtAppSupport, withIntermediateDirectories: true)
        QuickActionsFavoritesManifestStore.mirrorManifestData(data, toExtensionManifestURL: expectedExtManifest)
        XCTAssertEqual(QuickActionURLRouter.loadPinnedShortcuts(from: expectedExtManifest).count, 1)

        // When container does not exist, mirror must NOT pre-create Containers/<bundleID>
        let cleanLibrary = sandbox.temporaryURL.appendingPathComponent("CleanLibrary", isDirectory: true)
        try FileManager.default.createDirectory(at: cleanLibrary, withIntermediateDirectories: true)
        let missingContainerManifest = QuickActionsFavoritesManifestStore.extensionContainerManifestURL(libraryDirectory: cleanLibrary)
        QuickActionsFavoritesManifestStore.mirrorManifestData(data, toExtensionManifestURL: missingContainerManifest)
        XCTAssertFalse(
            FileManager.default.fileExists(
                atPath: cleanLibrary.appendingPathComponent("Containers").path
            )
        )

        // Reject symlinked manifest in reader
        let symlinkTarget = sandbox.temporaryURL.appendingPathComponent("symlink-target.json")
        try data.write(to: symlinkTarget)
        let symlinkPath = sandbox.temporaryURL.appendingPathComponent("primary-manifest-symlink.json")
        try FileManager.default.createSymbolicLink(at: symlinkPath, withDestinationURL: symlinkTarget)
        XCTAssertTrue(QuickActionURLRouter.loadPinnedShortcuts(from: symlinkPath).isEmpty)

        // 4b. AppIntents deduplication
        XCTAssertFalse(ConvertFileIntent.isDiscoverable)

        // 4c. Video geometry helpers: even dimensions & portrait rotation swap
        XCTAssertEqual(MediaStreamInfo.evenDimension(321), 320)
        XCTAssertEqual(MediaStreamInfo.evenDimension(1080), 1080)
        XCTAssertEqual(MediaStreamInfo.evenDimension(1), 2)

        let portraitStream = MediaStreamInfo(
            index: 0,
            streamType: .video,
            codecName: "hevc",
            codecLongName: nil,
            bitRate: nil,
            width: 1920,
            height: 1080,
            frameRate: nil,
            sampleRate: nil,
            channels: nil,
            duration: nil,
            isAttachedPic: false,
            rotationDegrees: 270
        )
        XCTAssertTrue(portraitStream.isQuarterTurnRotated)
        XCTAssertEqual(portraitStream.displayWidth, 1080)
        XCTAssertEqual(portraitStream.displayHeight, 1920)

        // 4d. 820x580 layout verification in EN & TR for JobsCenterView, SettingsView, and UpdateCheckSheetView
        let artifacts = RecoveryArtifactManager(baseDirectoryURL: sandbox.recoveryArtifactsURL)
        let undo = UndoRedoCoordinator(journalDirectoryURL: sandbox.undoHistoryURL, artifactManager: artifacts)
        let history = HistoryManager(fileURL: sandbox.historyFileURL)
        let appState = AppState(
            undoCoordinator: undo,
            watchFolderStoreURL: sandbox.watchFoldersFileURL,
            historyManager: history,
            uitestingOutputDirectory: sandbox.outputsURL
        )
        let failJob = ConversionJob(
            inputURLs: [sandbox.documentsURL.appendingPathComponent("missing.png")],
            inputFormat: .png,
            outputFormat: .jpg,
            outputDirectory: sandbox.outputsURL
        )
        appState.conversionManager.registerPending(job: failJob)
        appState.conversionManager.cancel(jobId: failJob.id)

        let detailWidth = AppTheme.Layout.minWindowWidth - AppTheme.Layout.mainSidebarMin
        let detailHeight = AppTheme.Layout.minWindowHeight - 52

        for language in ["en", "tr"] {
            let locale = Locale(identifier: language)
            let jobsHost = NSHostingView(
                rootView: JobsCenterView()
                    .environmentObject(appState)
                    .environment(\.locale, locale)
                    .frame(width: detailWidth, height: detailHeight)
            )
            jobsHost.layoutSubtreeIfNeeded()
            let jobsFit = jobsHost.fittingSize
            XCTAssertLessThanOrEqual(jobsFit.width, detailWidth + 1.0, "[\(language)] JobsCenterView width overflow")
            XCTAssertLessThanOrEqual(jobsFit.height, detailHeight + 1.0, "[\(language)] JobsCenterView height overflow")

            let settingsHost = NSHostingView(
                rootView: SettingsView()
                    .environmentObject(appState)
                    .environment(\.locale, locale)
                    .frame(width: detailWidth, height: detailHeight)
            )
            settingsHost.layoutSubtreeIfNeeded()
            let settingsFit = settingsHost.fittingSize
            XCTAssertLessThanOrEqual(settingsFit.width, detailWidth + 1.0, "[\(language)] SettingsView width overflow")
            XCTAssertLessThanOrEqual(settingsFit.height, detailHeight + 1.0, "[\(language)] SettingsView height overflow")

            let sheetHost = NSHostingView(
                rootView: UpdateCheckSheetView(checker: AppUpdateChecker(currentVersionProvider: { "2.0.1" }))
                    .environment(\.locale, locale)
            )
            sheetHost.layoutSubtreeIfNeeded()
            let sheetFit = sheetHost.fittingSize
            XCTAssertLessThanOrEqual(sheetFit.width, 540.0 + 1.0, "[\(language)] UpdateCheckSheetView width overflow")
            XCTAssertLessThanOrEqual(sheetFit.height, 500.0 + 1.0, "[\(language)] UpdateCheckSheetView height overflow")
        }
    }
}
