import XCTest
import AppKit
import CoreGraphics
import CoreML
import ImageIO
import SwiftUI
@testable import LocalConvert

@MainActor
final class Milestone30SmartImageAndPowerQueueTests: XCTestCase {

    private var sandbox: TestSandbox!
    private var previousAppState: AppState?

    override func setUp() async throws {
        continueAfterFailure = false
        previousAppState = AppState.shared
        sandbox = try TestSandbox(runID: "M30-SmartImageQueue-\(UUID().uuidString)")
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
            _ = sandbox.cleanup()
        }
        sandbox = nil
        previousAppState = nil
    }

    // MARK: - Synthetic Fixture Helpers

    private func makeSolidCGImage(width: Int, height: Int, color: NSColor) throws -> CGImage {
        let cs = CGColorSpace(name: CGColorSpace.sRGB)!
        guard let ctx = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: cs,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            throw ConversionError.unknown("Failed to create CGContext")
        }
        ctx.setFillColor(color.usingColorSpace(.sRGB)?.cgColor ?? CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        guard let img = ctx.makeImage() else {
            throw ConversionError.unknown("Failed to create CGImage")
        }
        return img
    }

    private func makeSubjectAndMaskFixtures(width: Int = 200, height: Int = 160) throws -> (source: CGImage, mask: CGImage, expectedSubjectRect: CGRect) {
        let cs = CGColorSpace(name: CGColorSpace.sRGB)!
        guard let srcCtx = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: cs,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            throw ConversionError.unknown("Failed to create source CGContext")
        }
        // High-contrast noisy/checkered background + centered subject rect
        srcCtx.setFillColor(red: 0.12, green: 0.25, blue: 0.72, alpha: 1.0)
        srcCtx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        srcCtx.setFillColor(red: 0.96, green: 0.88, blue: 0.20, alpha: 1.0)
        srcCtx.fill(CGRect(x: 60, y: 40, width: 80, height: 80))

        guard let sourceCG = srcCtx.makeImage() else {
            throw ConversionError.unknown("Failed to create source CGImage")
        }

        let grayCS = CGColorSpaceCreateDeviceGray()
        guard let maskCtx = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width,
            space: grayCS,
            bitmapInfo: CGImageAlphaInfo.none.rawValue
        ) else {
            throw ConversionError.unknown("Failed to create mask CGContext")
        }
        maskCtx.setFillColor(gray: 0.0, alpha: 1.0)
        maskCtx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        maskCtx.setFillColor(gray: 1.0, alpha: 1.0)
        let subjectRect = CGRect(x: 60, y: 40, width: 80, height: 80)
        maskCtx.fill(subjectRect)
        guard let maskCG = maskCtx.makeImage() else {
            throw ConversionError.unknown("Failed to create mask CGImage")
        }
        return (sourceCG, maskCG, subjectRect)
    }

    private func writePNG(_ cgImage: CGImage, to url: URL) throws {
        let data = try ImageProcessor.encodeToMemory(
            cgImage: cgImage,
            format: .png,
            quality: 1.0,
            lossless: true,
            sourceProperties: nil,
            preserveMetadata: false
        )
        try data.write(to: url, options: .atomic)
    }

    private func alphaByte(in cgImage: CGImage, x: Int, y: Int) -> UInt8 {
        let w = cgImage.width
        let h = cgImage.height
        var bytes = [UInt8](repeating: 0, count: w * h * 4)
        let cs = CGColorSpace(name: CGColorSpace.sRGB)!
        guard let ctx = CGContext(
            data: &bytes,
            width: w,
            height: h,
            bitsPerComponent: 8,
            bytesPerRow: w * 4,
            space: cs,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return 255
        }
        ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: w, height: h))
        return bytes[(y * w + x) * 4 + 3]
    }

    private func rgbaBytes(in cgImage: CGImage, x: Int, y: Int) -> (r: UInt8, g: UInt8, b: UInt8, a: UInt8) {
        let w = cgImage.width
        let h = cgImage.height
        var bytes = [UInt8](repeating: 0, count: w * h * 4)
        let cs = CGColorSpace(name: CGColorSpace.sRGB)!
        guard let ctx = CGContext(
            data: &bytes,
            width: w,
            height: h,
            bitsPerComponent: 8,
            bytesPerRow: w * 4,
            space: cs,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return (0, 0, 0, 0)
        }
        ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: w, height: h))
        let idx = (y * w + x) * 4
        return (bytes[idx], bytes[idx + 1], bytes[idx + 2], bytes[idx + 3])
    }

    // MARK: - 1. Vision Background Removal Modes, Crop-to-Subject, Error Handling & LC-001 Export

    func testVisionBackgroundRemovalModesCropBoundsAndBlankImageError() async throws {
        let (sourceCG, maskCG, expectedBox) = try makeSubjectAndMaskFixtures()

        // 1A. Subject bounds detection
        let detectedBounds = VisionBackgroundRemovalEngine.subjectBoundingBox(in: maskCG)
        XCTAssertEqual(detectedBounds, expectedBox)

        // 1B. Transparent mode preserves subject alpha & clears outer background alpha
        var transparentCfg = ImageBackgroundRemovalConfig()
        transparentCfg.enabled = true
        transparentCfg.fillMode = .transparent
        transparentCfg.edgeRefinement = 0.0
        let transparentRes = try VisionBackgroundRemovalEngine.composite(
            cgImage: sourceCG,
            rawMaskCGImage: maskCG,
            config: transparentCfg
        )
        XCTAssertFalse(transparentRes.didCropToSubject)
        XCTAssertEqual(alphaByte(in: transparentRes.cgImage, x: 5, y: 5), 0)
        XCTAssertEqual(alphaByte(in: transparentRes.cgImage, x: 100, y: 80), 255)

        // 1C. Solid color mode fills background cleanly while preserving subject
        var solidCfg = ImageBackgroundRemovalConfig()
        solidCfg.enabled = true
        solidCfg.fillMode = .solidColor
        solidCfg.solidColor = CodableRGBAColor(red: 1, green: 0, blue: 0, alpha: 1)
        solidCfg.edgeRefinement = 0.0
        let solidRes = try VisionBackgroundRemovalEngine.composite(
            cgImage: sourceCG,
            rawMaskCGImage: maskCG,
            config: solidCfg
        )
        let cornerSolid = rgbaBytes(in: solidRes.cgImage, x: 5, y: 5)
        XCTAssertGreaterThan(cornerSolid.r, 200)
        XCTAssertLessThan(cornerSolid.g, 40)
        XCTAssertEqual(cornerSolid.a, 255)

        // 1D. Blurred background mode + Crop to subject bounds with padding
        var blurredCropCfg = ImageBackgroundRemovalConfig()
        blurredCropCfg.enabled = true
        blurredCropCfg.fillMode = .blurredBackground
        blurredCropCfg.blurRadius = 12.0
        blurredCropCfg.edgeRefinement = 1.5
        blurredCropCfg.cropToSubjectBounds = true
        blurredCropCfg.cropPaddingPixels = 8
        let croppedRes = try VisionBackgroundRemovalEngine.composite(
            cgImage: sourceCG,
            rawMaskCGImage: maskCG,
            config: blurredCropCfg
        )
        XCTAssertTrue(croppedRes.didCropToSubject)
        XCTAssertEqual(croppedRes.cgImage.width, 96)   // 80 + 2*8 padding
        XCTAssertEqual(croppedRes.cgImage.height, 96)  // 80 + 2*8 padding
        XCTAssertLessThan(croppedRes.cgImage.width, sourceCG.width)

        // 1E. Vision segmentation on a blank uniform image throws a localized "no subject detected" error
        let blankCG = try makeSolidCGImage(width: 128, height: 128, color: .white)
        do {
            _ = try await VisionBackgroundRemovalEngine.removeBackground(cgImage: blankCG, config: transparentCfg)
            XCTFail("Expected uniform blank image to report no detected foreground subject")
        } catch let error as ConversionError {
            XCTAssertFalse(error.localizedDescription.isEmpty)
        }

        // 1F. Backward-compatible Codable decode for saved presets/projects
        let legacyJSON = #"{"enabled":true,"fillMode":"Transparent","edgeRefinement":2.0}"#
        let decodedLegacy = try JSONDecoder().decode(ImageBackgroundRemovalConfig.self, from: Data(legacyJSON.utf8))
        XCTAssertEqual(decodedLegacy.fillMode, .transparent)
        XCTAssertEqual(decodedLegacy.blurRadius, 14.0)
        XCTAssertFalse(decodedLegacy.cropToSubjectBounds)
    }

    func testVisionExportNonDestructiveReservationDoesNotOverwriteSource() async throws {
        // Check that even when JPEG lacks alpha, autoSwitchNonAlphaToPNG switches safely and LC-001 keeps source untouched
        let sourceURL = sandbox.temporaryURL.appendingPathComponent("input_subject.png")
        let blankCG = try makeSolidCGImage(width: 64, height: 64, color: .white)
        try writePNG(blankCG, to: sourceURL)
        let originalData = try Data(contentsOf: sourceURL)

        var cfg = ImageBackgroundRemovalConfig()
        cfg.enabled = true
        cfg.fillMode = .transparent

        do {
            _ = try await VisionBackgroundRemovalEngine.exportCutout(
                sourceURL: sourceURL,
                outputDirectory: sandbox.outputsURL,
                outputFormat: .jpg,
                config: cfg
            )
            XCTFail("Expected no foreground subject error on uniform white input")
        } catch {
            // Confirm source file remains 100% intact and no partial files leaked into outputs
            let afterData = try Data(contentsOf: sourceURL)
            XCTAssertEqual(originalData, afterData)
            let outputs = try FileManager.default.contentsOfDirectory(atPath: sandbox.outputsURL.path)
            XCTAssertTrue(outputs.isEmpty)
        }
    }

    // MARK: - 2. Optional CoreML Super-Resolution Model Isolation, Tiling & Fallback

    func testCoreMLModelManagerExternalStorageAndInvalidRejection() async throws {
        let modelsDir = AppStoragePaths.coreMLUpscaleModelsDirectory
        XCTAssertTrue(CoreMLUpscaleModelManager.isOutsideAppBundle(modelsDir))

        let manager = CoreMLUpscaleModelManager(modelsDirectory: modelsDir)
        XCTAssertTrue(manager.installedModels.isEmpty)

        // Reject unsupported file extension (.txt)
        let txtFile = sandbox.temporaryURL.appendingPathComponent("fake_model.txt")
        try Data("not a model".utf8).write(to: txtFile)
        do {
            _ = try await manager.importModel(from: txtFile)
            XCTFail("Expected unsupportedModelFormat error")
        } catch CoreMLUpscaleError.unsupportedModelFormat {
            // Expected
        }

        // Reject corrupted .mlmodelc directory without leaving orphan copy
        let bogusModel = sandbox.temporaryURL.appendingPathComponent("Broken2x.mlmodelc", isDirectory: true)
        try FileManager.default.createDirectory(at: bogusModel, withIntermediateDirectories: true)
        try Data("bad".utf8).write(to: bogusModel.appendingPathComponent("model.espresso.net"))
        do {
            _ = try await manager.importModel(from: bogusModel)
            XCTFail("Expected incompatibleModelIO failure for invalid .mlmodelc")
        } catch {
            XCTAssertTrue(manager.installedModels.isEmpty)
        }
    }

    func testCoreMLTileGridCoverageFeatheringAndNoModelFallback() async throws {
        // Tile grid covers 1100x777 completely with zero outer-edge feather and continuous overlap blend weights
        let plans = CoreMLUpscaleEngine.computeTileGrid(
            imageWidth: 1100,
            imageHeight: 777,
            tileSize: 512,
            overlap: 32,
            scale: 2
        )
        XCTAssertGreaterThanOrEqual(plans.count, 4)

        let coveredMaxX = plans.map { Int($0.sourceRect.maxX) }.max() ?? 0
        let coveredMaxY = plans.map { Int($0.sourceRect.maxY) }.max() ?? 0
        XCTAssertEqual(coveredMaxX, 1100)
        XCTAssertEqual(coveredMaxY, 777)

        let topLeft = try XCTUnwrap(plans.first)
        XCTAssertEqual(topLeft.featherLeft, 0)
        XCTAssertEqual(topLeft.featherTop, 0)
        XCTAssertEqual(topLeft.featherRight, 64)

        let centerWeight = CoreMLUpscaleEngine.blendWeight(
            x: 256,
            y: 256,
            width: 512,
            height: 512,
            featherLeft: 64,
            featherTop: 64,
            featherRight: 64,
            featherBottom: 64
        )
        let edgeWeight = CoreMLUpscaleEngine.blendWeight(
            x: 0,
            y: 256,
            width: 512,
            height: 512,
            featherLeft: 64,
            featherTop: 64,
            featherRight: 64,
            featherBottom: 64
        )
        XCTAssertEqual(centerWeight, 1.0, accuracy: 0.001)
        XCTAssertGreaterThan(edgeWeight, 0.0)
        XCTAssertLessThan(edgeWeight, 0.2)

        // When no CoreML model is installed, ImageProcessingService falls back cleanly to Lanczos
        let srcURL = sandbox.temporaryURL.appendingPathComponent("upscale_src.png")
        let smallCG = try makeSolidCGImage(width: 48, height: 32, color: .systemTeal)
        try writePNG(smallCG, to: srcURL)

        var config = ImageToolboxConfig()
        config.upscale.enabled = true
        config.upscale.preset = .scale2x
        config.upscale.method = .coreMLSuperResolution

        let result = try await ImageProcessingService.processInMemory(
            url: srcURL,
            outputFormat: .png,
            config: config
        )
        XCTAssertEqual(result.telemetry.outputWidth, 96)
        XCTAssertEqual(result.telemetry.outputHeight, 64)
        XCTAssertTrue(result.telemetry.warnings.contains(where: { $0.contains("CoreML") }))
    }

    // MARK: - 3. Queue Concurrency, Battery/Low-Power Throttling, Sleep Assertion & Completion Actions

    func testQueuePowerControllerResolutionAndSleepAssertionBalance() {
        let acDecision = QueuePowerController.resolveConcurrency(
            configured: .six,
            reduceOnBatteryOrLowPower: true,
            batteryWorkerCap: 1,
            environment: PowerEnvironmentSnapshot(isOnBattery: false, isLowPowerModeEnabled: false, activeProcessorCount: 8)
        )
        XCTAssertEqual(acDecision.maxWorkers, 6)
        XCTAssertFalse(acDecision.isEnergyThrottled)
        XCTAssertEqual(acDecision.taskPriority, .userInitiated)

        let batteryDecision = QueuePowerController.resolveConcurrency(
            configured: .eight,
            reduceOnBatteryOrLowPower: true,
            batteryWorkerCap: 1,
            environment: PowerEnvironmentSnapshot(isOnBattery: true, isLowPowerModeEnabled: false, activeProcessorCount: 8)
        )
        XCTAssertEqual(batteryDecision.maxWorkers, 1)
        XCTAssertTrue(batteryDecision.isEnergyThrottled)
        XCTAssertTrue(batteryDecision.prefersUtilityQoS)
        XCTAssertEqual(batteryDecision.taskPriority, .utility)

        let lpmDisabledThrottle = QueuePowerController.resolveConcurrency(
            configured: .four,
            reduceOnBatteryOrLowPower: false,
            batteryWorkerCap: 1,
            environment: PowerEnvironmentSnapshot(isOnBattery: true, isLowPowerModeEnabled: true, activeProcessorCount: 8)
        )
        XCTAssertEqual(lpmDisabledThrottle.maxWorkers, 4)
        XCTAssertFalse(lpmDisabledThrottle.isEnergyThrottled)

        final class MockAssertionBackend: SleepAssertionBackend, @unchecked Sendable {
            var createdCount = 0
            var releasedIDs: [UInt32] = []
            func createAssertion(reason: String) -> UInt32? {
                createdCount += 1
                return UInt32(createdCount)
            }
            func releaseAssertion(_ id: UInt32) {
                releasedIDs.append(id)
            }
        }

        let backend = MockAssertionBackend()
        let controller = SystemSleepAssertionController(backend: backend)
        XCTAssertFalse(controller.isAssertionHeld)
        XCTAssertTrue(controller.acquireIfNeeded())
        XCTAssertTrue(controller.acquireIfNeeded()) // Idempotent
        XCTAssertEqual(backend.createdCount, 1)
        XCTAssertTrue(controller.isAssertionHeld)
        controller.releaseIfHeld()
        controller.releaseIfHeld() // Idempotent
        XCTAssertFalse(controller.isAssertionHeld)
        XCTAssertEqual(backend.releasedIDs, [1])
    }

    func testConversionQueueReleasesAssertionAndDispatchesCompletionOnlyWhenNotCancelled() async throws {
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

        let testDefaultsSuite = sandbox.userDefaultsSuiteName
        let testDefaults = try XCTUnwrap(UserDefaults(suiteName: testDefaultsSuite))
        let settings = AppSettings(defaults: testDefaults)
        settings.concurrentConversions = .four
        settings.reduceConcurrencyOnBatteryOrLowPower = true
        settings.batteryModeMaxWorkers = 1
        settings.preventSleepWhileConverting = true
        settings.batchCompletionAction = .notifyAndReveal

        let inputImg = try makeSolidCGImage(width: 32, height: 32, color: .systemBlue)
        let inputURL = sandbox.temporaryURL.appendingPathComponent("queue_item.png")
        try writePNG(inputImg, to: inputURL)

        let registry = ConversionRegistry.shared
        let history = HistoryManager(fileURL: sandbox.historyFileURL)
        let queueStore = PersistentQueueStore(fileURL: sandbox.temporaryURL.appendingPathComponent("queue.json"))
        let manager = ConversionManager(
            registry: registry,
            historyManager: history,
            settings: settings,
            queueStore: queueStore,
            restoreQueueOnInit: false
        )

        let backend = MockAssertionBackend()
        let sleepController = SystemSleepAssertionController(backend: backend)
        var dispatchedActions: [BatchCompletionAction] = []

        let queue = ConversionQueue(
            conversionManager: manager,
            undoCoordinator: UndoRedoCoordinator(
                journalDirectoryURL: sandbox.undoHistoryURL,
                artifactManager: RecoveryArtifactManager(baseDirectoryURL: sandbox.recoveryArtifactsURL)
            ),
            settings: settings,
            powerEnvironmentProvider: {
                PowerEnvironmentSnapshot(isOnBattery: true, isLowPowerModeEnabled: false, activeProcessorCount: 8)
            },
            sleepAssertionController: sleepController,
            completionActionHandler: { action, _, _, _, _ in
                dispatchedActions.append(action)
            },
            sleepCountdownSeconds: 2
        )

        XCTAssertTrue(queue.isEnergyThrottled)
        XCTAssertEqual(queue.effectiveWorkerLimit, 1)

        // 3A. Clean batch completion releases assertion and dispatches completion action
        let completeExp = expectation(description: "Batch completes cleanly")
        queue.onQueueCompleted = {
            completeExp.fulfill()
        }

        let job = ConversionJob(
            inputURLs: [inputURL],
            inputFormat: .png,
            outputFormat: .jpg,
            outputDirectory: sandbox.outputsURL
        )
        queue.enqueue(job: job)
        XCTAssertTrue(queue.isPreventingSystemSleep)
        await fulfillment(of: [completeExp], timeout: 10.0)

        XCTAssertFalse(queue.isPreventingSystemSleep)
        XCTAssertEqual(backend.createdCount, 1)
        XCTAssertEqual(backend.releasedCount, 1)
        XCTAssertEqual(dispatchedActions, [.notifyAndReveal])

        // 3B. Cancelled batch releases assertion and suppresses completion action
        dispatchedActions.removeAll()
        let sleepExpTriggered = expectation(description: "Sleep countdown started and cancelled")
        settings.batchCompletionAction = .putMacToSleep

        let cancelJob = ConversionJob(
            inputURLs: [inputURL],
            inputFormat: .png,
            outputFormat: .webp,
            outputDirectory: sandbox.outputsURL
        )
        queue.onQueueCompleted = nil
        queue.enqueue(job: cancelJob)
        queue.cancelAll()
        XCTAssertFalse(queue.isPreventingSystemSleep)
        XCTAssertTrue(dispatchedActions.isEmpty)

        // 3C. Put Mac to Sleep starts cancellable countdown on clean completion
        queue.onQueueCompleted = {
            sleepExpTriggered.fulfill()
        }
        let sleepJob = ConversionJob(
            inputURLs: [inputURL],
            inputFormat: .png,
            outputFormat: .jpg,
            outputDirectory: sandbox.outputsURL
        )
        queue.enqueue(job: sleepJob)
        await fulfillment(of: [sleepExpTriggered], timeout: 10.0)
        XCTAssertNotNil(queue.pendingSleepCountdownSeconds)
        queue.cancelPendingSleepCountdown()
        XCTAssertNil(queue.pendingSleepCountdownSeconds)
    }

    // MARK: - 4. Command Palette Deep-Links, Localization & 820x580 Layout Verification

    func testCommandPaletteDeepLinksLocalizationAndZeroBundleBloat() throws {
        let artifacts = RecoveryArtifactManager(baseDirectoryURL: sandbox.recoveryArtifactsURL)
        let undo = UndoRedoCoordinator(journalDirectoryURL: sandbox.undoHistoryURL, artifactManager: artifacts)
        let history = HistoryManager(fileURL: sandbox.historyFileURL)
        let appState = AppState(
            undoCoordinator: undo,
            watchFolderStoreURL: sandbox.watchFoldersFileURL,
            historyManager: history,
            uitestingOutputDirectory: sandbox.outputsURL
        )

        let items = CommandPaletteCatalog.buildItems(presets: [])
        let queries: [(String, ImageToolboxSection)] = [
            ("arka plan", .backgroundRemoval),
            ("dekupe", .backgroundRemoval),
            ("remove background", .backgroundRemoval),
            ("super resolution", .upscale)
        ]

        for (query, expectedSection) in queries {
            let results = CommandPaletteSearchEngine.search(query: query, in: items)
            let matched = results.first {
                if case .imageSection(expectedSection) = $0.action { return true }
                return false
            }
            XCTAssertNotNil(matched, "Expected query '\(query)' to match ImageToolboxSection.\(expectedSection.rawValue)")
            if let matched {
                CommandPaletteRouter.execute(matched, appState: appState)
                XCTAssertEqual(appState.selectedTab, .imageToolbox)
                XCTAssertEqual(appState.imageToolboxStore.selectedSection, expectedSection)
            }
        }

        // Verify zero CoreML weights bundled inside the running app bundle
        let appBundleURL = Bundle.main.bundleURL
        let enumerator = FileManager.default.enumerator(at: appBundleURL, includingPropertiesForKeys: nil)
        var bundledModels: [String] = []
        while let fileURL = enumerator?.nextObject() as? URL {
            let ext = fileURL.pathExtension.lowercased()
            if ext == "mlmodel" || ext == "mlmodelc" || ext == "mlpackage" {
                bundledModels.append(fileURL.path)
            }
        }
        XCTAssertTrue(bundledModels.isEmpty, "CoreML weights must NEVER be bundled inside .app: \(bundledModels)")
    }

    func testImageToolboxSettingsAndJobsRenderAt820x580WithoutOverflowInENAndTR() {
        let artifacts = RecoveryArtifactManager(baseDirectoryURL: sandbox.recoveryArtifactsURL)
        let undo = UndoRedoCoordinator(journalDirectoryURL: sandbox.undoHistoryURL, artifactManager: artifacts)
        let history = HistoryManager(fileURL: sandbox.historyFileURL)
        let appState = AppState(
            undoCoordinator: undo,
            watchFolderStoreURL: sandbox.watchFoldersFileURL,
            historyManager: history,
            uitestingOutputDirectory: sandbox.outputsURL
        )

        let imgURL = sandbox.temporaryURL.appendingPathComponent("layout_sample.png")
        if let cg = try? makeSolidCGImage(width: 64, height: 64, color: .systemOrange) {
            try? writePNG(cg, to: imgURL)
            appState.addFiles(urls: [imgURL])
        }

        for language in ["en", "tr"] {
            let root = ContentView(
                undoCoordinator: undo,
                undoMenu: UndoMenuController(coordinator: undo),
                commandPalette: CommandPaletteController(),
                shortcutsController: KeyboardShortcutsSheetController(isPresented: false),
                quickQRController: QuickQRGeneratorController(isPresented: false),
                duplicateFinderController: DuplicateFinderSheetController(isPresented: false),
                folderAnalyzerController: FolderSpaceAnalyzerSheetController(isPresented: false),
                reduceFileSizeController: ReduceFileSizeSheetController(isPresented: false),
                textAndArchiveController: TextAndArchiveUtilityController(isPresented: false),
                metadataManager: MetadataManager(undoCoordinator: undo, artifactManager: artifacts, historyManager: history)
            )
            .environmentObject(appState)
            .environment(\.locale, Locale(identifier: language))

            let window = NSWindow(
                contentRect: NSRect(x: 40, y: 40, width: 820, height: 580),
                styleMask: [.titled, .closable, .resizable, .fullSizeContentView],
                backing: .buffered,
                defer: false
            )
            window.isReleasedWhenClosed = false
            window.contentViewController = NSHostingController(rootView: root)
            defer { window.close() }

            let scenarios: [(String, () -> Void)] = [
                ("ImageToolbox-BgRemoval", {
                    appState.selectedTab = .imageToolbox
                    appState.imageToolboxStore.selectedSection = .backgroundRemoval
                }),
                ("ImageToolbox-Upscale", {
                    appState.selectedTab = .imageToolbox
                    appState.imageToolboxStore.selectedSection = .upscale
                }),
                ("JobsCenter", {
                    appState.selectedTab = .jobs
                }),
                ("Settings", {
                    SettingsNavigationCoordinator.shared.requestedTab = .advanced
                    appState.selectedTab = .settings
                })
            ]

            for (name, configure) in scenarios {
                configure()
                for sz in [CGSize(width: 820, height: 580), CGSize(width: 1240, height: 760)] {
                    var frame = window.frame
                    frame.size = sz
                    window.setFrame(frame, display: true)
                    window.contentView?.layoutSubtreeIfNeeded()
                    RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.04))
                    window.contentView?.layoutSubtreeIfNeeded()

                    guard let content = window.contentView else {
                        XCTFail("Missing window contentView")
                        continue
                    }
                    checkControlsWithinBounds(
                        in: content,
                        contentBounds: content.bounds,
                        label: "\(language)/\(name)@\(Int(sz.width))x\(Int(sz.height))"
                    )
                }
            }
        }
    }

    private func checkControlsWithinBounds(in view: NSView, contentBounds: CGRect, label: String) {
        guard !view.isHidden, view.alphaValue > 0.01 else { return }
        if (view is NSButton && !(view is NSPopUpButton)) || view is NSSegmentedControl {
            let rect = view.convert(view.bounds, to: nil)
            XCTAssertGreaterThan(rect.width, 1.0, "[\(label)] Collapsed control \(type(of: view))")
            XCTAssertLessThanOrEqual(rect.maxX, contentBounds.maxX + 2.0, "[\(label)] Control overflows right edge: \(rect) vs \(contentBounds)")
            XCTAssertGreaterThanOrEqual(rect.minX, contentBounds.minX - 2.0, "[\(label)] Control overflows left edge: \(rect) vs \(contentBounds)")
        }
        for sub in view.subviews {
            checkControlsWithinBounds(in: sub, contentBounds: contentBounds, label: label)
        }
    }
}
