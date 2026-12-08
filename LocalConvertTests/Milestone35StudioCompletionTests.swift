import XCTest
import AppKit
import CoreGraphics
import ImageIO
import PDFKit
import SwiftUI
import UniformTypeIdentifiers
@testable import LocalConvert

@MainActor
final class Milestone35StudioCompletionTests: XCTestCase {

    private var sandbox: TestSandbox!
    private var previousAppState: AppState?

    override func setUp() async throws {
        continueAfterFailure = false
        previousAppState = AppState.shared
        sandbox = try TestSandbox(runID: "M35-Studio-\(UUID().uuidString)")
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

    // MARK: - 1. Synchronized Video Jump-Cut (Silence Removal)

    func testJumpCutSilenceLogParserProducesSynchronizedSegments() {
        let log = """
        [silencedetect @ 0x600001234] silence_start: 1.000
        [silencedetect @ 0x600001234] silence_end: 2.500 | silence_duration: 1.500
        [silencedetect @ 0x600001234] silence_start: 3.600
        """
        let analysis = VideoJumpCutEngine.parseSilenceDetectLog(
            log,
            totalDuration: 4.2,
            paddingMarginSeconds: 0.1
        )
        XCTAssertEqual(analysis.silenceIntervals.count, 2)
        XCTAssertEqual(analysis.keptSegments.count, 2)
        XCTAssertEqual(analysis.keptSegments[0].startSeconds, 0.0, accuracy: 0.01)
        XCTAssertEqual(analysis.keptSegments[0].endSeconds, 1.1, accuracy: 0.01)
        XCTAssertEqual(analysis.keptSegments[1].startSeconds, 2.4, accuracy: 0.01)
        XCTAssertEqual(analysis.keptSegments[1].endSeconds, 3.7, accuracy: 0.01)
        XCTAssertGreaterThan(analysis.estimatedTimeSavedSeconds, 1.5)
    }

    func testJumpCutRemovesSilenceEndToEndWithAudioVideoSync() async throws {
        let (ffmpeg, ffprobe) = try await VideoToolboxEngine.resolveTools()
        let srcURL = sandbox.temporaryURL.appendingPathComponent("jumpcut_source.mp4")

        // 1.0s 440Hz tone + 1.5s silence + 1.0s 440Hz tone = 3.5s
        let makeArgs = [
            "-y",
            "-f", "lavfi", "-i", "testsrc2=duration=3.5:size=320x240:rate=24",
            "-f", "lavfi", "-i", "sine=frequency=440:sample_rate=44100:duration=1.0",
            "-f", "lavfi", "-i", "aevalsrc=0:s=44100:d=1.5",
            "-f", "lavfi", "-i", "sine=frequency=440:sample_rate=44100:duration=1.0",
            "-filter_complex", "[1:a][2:a][3:a]concat=n=3:v=0:a=1[aout]",
            "-map", "0:v",
            "-map", "[aout]",
            "-c:v", "h264_videotoolbox", "-b:v", "450k", "-pix_fmt", "yuv420p",
            "-c:a", "aac", "-b:a", "128k",
            srcURL.path
        ]
        try await VideoToolboxEngine.runFFmpeg(
            ffmpegPath: ffmpeg,
            arguments: makeArgs,
            operationName: "Create jump-cut synthetic fixture"
        )
        let originalData = try Data(contentsOf: srcURL)

        let analysis = try await VideoJumpCutEngine.analyzeSilence(
            inputURL: srcURL,
            noiseThresholdDB: -35.0,
            minSilenceDurationSeconds: 0.5,
            paddingMarginSeconds: 0.1
        )
        XCTAssertEqual(analysis.silenceIntervals.count, 1)
        XCTAssertEqual(analysis.keptSegments.count, 2)
        XCTAssertGreaterThan(analysis.estimatedTimeSavedSeconds, 1.0)

        let req = VideoJumpCutRequest(
            inputURL: srcURL,
            outputDirectory: sandbox.outputsURL,
            noiseThresholdDB: -35.0,
            minSilenceDurationSeconds: 0.5,
            paddingMarginSeconds: 0.1,
            existingFileHandling: .createUnique
        )
        let result = try await VideoJumpCutEngine.exportJumpCut(req, precomputedAnalysis: analysis)
        XCTAssertTrue(FileManager.default.fileExists(atPath: result.primaryOutputURL.path))
        XCTAssertNotEqual(result.primaryOutputURL.standardizedFileURL, srcURL.standardizedFileURL)
        XCTAssertGreaterThan(result.outputBytes, 2048)
        XCTAssertEqual(try Data(contentsOf: srcURL), originalData, "Source video must never be modified")

        let outInfo = try await MediaProbe.probe(url: result.primaryOutputURL, ffprobePath: ffprobe)
        XCTAssertTrue(outInfo.hasRealVideo)
        XCTAssertTrue(outInfo.hasAudio)
        XCTAssertLessThan(outInfo.duration, 2.75)
        XCTAssertGreaterThan(outInfo.duration, 1.5)

        if let vDur = outInfo.primaryVideoStream?.duration,
           let aDur = outInfo.primaryAudioStream?.duration {
            XCTAssertLessThan(abs(vDur - aDur), 0.35, "Video and audio streams must stay synchronized")
        }
        if let vStream = outInfo.primaryVideoStream {
            XCTAssertEqual((vStream.width ?? 0) % 2, 0)
            XCTAssertEqual((vStream.height ?? 0) % 2, 0)
        }
    }

    // MARK: - 2. Apple Vision 16:9 -> 9:16 Auto-Reframe

    func testAutoReframeGeometrySmoothingAndExpressionHelpers() {
        let dims9x16 = VideoAutoReframeEngine.computeEvenCropDimensions(
            sourceWidth: 1920,
            sourceHeight: 1080,
            aspectPreset: .vertical9x16
        )
        XCTAssertEqual(dims9x16.width % 2, 0)
        XCTAssertEqual(dims9x16.height % 2, 0)
        XCTAssertEqual(dims9x16.height, 1080)
        XCTAssertEqual(dims9x16.width, 606)

        let keyframes = [
            VideoReframeKeyframe(timeSeconds: 0.0, normalizedCenterX: 0.85, confidence: 0.9, usedFaceDetection: false),
            VideoReframeKeyframe(timeSeconds: 0.5, normalizedCenterX: 0.86, confidence: 0.9, usedFaceDetection: false),
            VideoReframeKeyframe(timeSeconds: 1.0, normalizedCenterX: 0.20, confidence: 0.9, usedFaceDetection: false),
            VideoReframeKeyframe(timeSeconds: 1.5, normalizedCenterX: 0.99, confidence: 0.9, usedFaceDetection: false)
        ]
        let maxCropX = 640 - 202
        let points = VideoAutoReframeEngine.smoothTrajectory(
            keyframes: keyframes,
            sourceWidth: 640,
            cropWidth: 202,
            smoothingWindow: 3,
            deadbandFraction: 0.03
        )
        XCTAssertEqual(points.count, keyframes.count)
        for p in points {
            XCTAssertGreaterThanOrEqual(p.cropX, 0)
            XCTAssertLessThanOrEqual(p.cropX, maxCropX)
        }

        let expr = VideoAutoReframeEngine.buildFFmpegCropXExpression(points: points, maxCropX: maxCropX)
        XCTAssertFalse(expr.isEmpty)
        XCTAssertTrue(expr.contains("clip(") || Int(expr) != nil)
    }

    func testVisionAutoReframeEndToEndProducesVerticalEven9x16Output() async throws {
        let (ffmpeg, ffprobe) = try await VideoToolboxEngine.resolveTools()
        let srcURL = sandbox.temporaryURL.appendingPathComponent("reframe_source_16x9.mp4")

        // Dark background with bright off-center yellow subject on the right side (x ~ 0.81)
        let args = [
            "-y",
            "-f", "lavfi",
            "-i", "color=c=0x10141C:size=640x360:duration=1.6:rate=15,drawbox=x=460:y=60:w=120:h=240:color=yellow@1.0:t=fill",
            "-f", "lavfi",
            "-i", "sine=frequency=520:sample_rate=44100:duration=1.6",
            "-c:v", "h264_videotoolbox", "-b:v", "450k", "-pix_fmt", "yuv420p",
            "-c:a", "aac", "-b:a", "96k",
            srcURL.path
        ]
        try await VideoToolboxEngine.runFFmpeg(
            ffmpegPath: ffmpeg,
            arguments: args,
            operationName: "Create Vision auto-reframe synthetic clip"
        )

        let trajectory = try await VideoAutoReframeEngine.analyzeSubjectTrajectory(
            inputURL: srcURL,
            aspectPreset: .vertical9x16,
            sampleFPS: 2.0,
            smoothingWindow: 3,
            deadbandFraction: 0.02
        )
        XCTAssertEqual(trajectory.sourceWidth, 640)
        XCTAssertEqual(trajectory.sourceHeight, 360)
        XCTAssertEqual(trajectory.cropWidth % 2, 0)
        XCTAssertEqual(trajectory.cropHeight % 2, 0)
        XCTAssertGreaterThan(trajectory.cropHeight, trajectory.cropWidth)
        XCTAssertGreaterThanOrEqual(trajectory.keyframes.count, 2)

        // Vision saliency should detect the bright box in the right half of the frame
        let meanCropX = Double(trajectory.smoothedCropXPoints.map(\.cropX).reduce(0, +)) / Double(max(1, trajectory.smoothedCropXPoints.count))
        let centeredCropX = Double(640 - trajectory.cropWidth) / 2.0
        XCTAssertGreaterThan(meanCropX, centeredCropX, "Saliency reframe should shift crop toward right-aligned subject")

        let req = VideoReframeRequest(
            inputURL: srcURL,
            outputDirectory: sandbox.outputsURL,
            aspectPreset: .vertical9x16,
            sampleFPS: 2.0,
            smoothingWindow: 3,
            deadbandFraction: 0.02,
            existingFileHandling: .createUnique
        )
        let result = try await VideoAutoReframeEngine.exportReframedVideo(req, precomputedTrajectory: trajectory)
        XCTAssertTrue(FileManager.default.fileExists(atPath: result.primaryOutputURL.path))
        XCTAssertGreaterThan(result.outputBytes, 2048)

        let outInfo = try await MediaProbe.probe(url: result.primaryOutputURL, ffprobePath: ffprobe)
        XCTAssertTrue(outInfo.hasRealVideo)
        let outW = outInfo.primaryVideoStream?.displayWidth ?? outInfo.primaryVideoStream?.width ?? 0
        let outH = outInfo.primaryVideoStream?.displayHeight ?? outInfo.primaryVideoStream?.height ?? 0
        XCTAssertGreaterThan(outH, outW, "Reframed 9:16 output must be vertical")
        XCTAssertEqual(outW % 2, 0)
        XCTAssertEqual(outH % 2, 0)
        let aspect = Double(outW) / Double(max(1, outH))
        XCTAssertEqual(aspect, 9.0 / 16.0, accuracy: 0.03)
    }

    // MARK: - 3. PDF Image Signature & White-Background Knockout

    func testPDFImageSignatureWithKnockoutStampsAtExactNormalizedRect() async throws {
        // 1. Build white-background signature PNG with dark blue ink bar across the middle
        let whiteSigData = try makeWhiteSignaturePNGData(width: 120, height: 60)
        guard let knockedOut = PDFPowerToolsEngine.prepareSignatureCGImage(from: whiteSigData, knockoutWhiteBackground: true) else {
            return XCTFail("Failed to prepare knockout signature CGImage")
        }
        let cornerAlpha = sampleRGBAPixel(in: knockedOut, x: 2, y: 2).a
        let inkPixel = sampleRGBAPixel(in: knockedOut, x: 60, y: 30)
        XCTAssertEqual(cornerAlpha, 0, "White background corner must become transparent")
        XCTAssertGreaterThan(inkPixel.a, 200, "Dark signature ink must remain opaque")

        // 2. Create 1-page blank white PDF
        let srcPDF = sandbox.temporaryURL.appendingPathComponent("contract.pdf")
        try makeBlankPDF(at: srcPDF, pageSize: CGSize(width: 400, height: 500))
        let originalPDFData = try Data(contentsOf: srcPDF)

        // 3. Stamp image signature at custom normalized top-left rect (0.15, 0.25, 0.30, 0.12)
        let outPDF = sandbox.outputsURL.appendingPathComponent("contract_signed.pdf")
        let req = PDFSignatureStampRequest(
            pageIndex: 0,
            normalizedTopLeftRect: CGRect(x: 0.15, y: 0.25, width: 0.30, height: 0.12),
            imageData: whiteSigData,
            knockoutWhiteBackground: true
        )
        let summary = try await PDFPowerToolsEngine.stampSignature(inputURL: srcPDF, outputURL: outPDF, request: req)
        XCTAssertEqual(summary.pageCount, 1)
        XCTAssertTrue(FileManager.default.fileExists(atPath: outPDF.path))
        XCTAssertEqual(try Data(contentsOf: srcPDF), originalPDFData, "Source PDF must remain untouched")

        guard let outDoc = PDFDocument(url: outPDF), let page = outDoc.page(at: 0) else {
            return XCTFail("Stamped PDF could not be opened")
        }
        XCTAssertEqual(outDoc.pageCount, 1)

        // Render stamped page into top-down RGBA bitmap and check inside vs outside target rect
        let rendered = try renderPDFPageTopDown(page, size: CGSize(width: 400, height: 500))
        // Inside rect (0.15..0.45, 0.25..0.37) -> center ~ (0.30*400=120, 0.31*500=155)
        let insidePixel = sampleRGBAPixel(in: rendered, x: 120, y: 155)
        let outsidePixel = sampleRGBAPixel(in: rendered, x: 350, y: 50)
        XCTAssertLessThan(insidePixel.r, 120, "Stamped signature region should contain dark ink pixels")
        XCTAssertGreaterThan(outsidePixel.r, 240, "Unstamped page region should remain white")
    }

    // MARK: - 4. Shareable Screenshot Framing & Pasteboard

    func testScreenshotFramingGradientAspectRatioAndPasteboard() throws {
        let srcURL = sandbox.temporaryURL.appendingPathComponent("screenshot.png")
        try makeSolidPNG(at: srcURL, width: 800, height: 500, r: 30, g: 38, b: 50)

        let config = ScreenshotFrameConfig(
            backdropPreset: .sunset,
            gradientAngleDegrees: 135,
            paddingPercent: 12,
            cornerRadius: 20,
            shadowIntensity: 0.5,
            shadowBlurRadius: 24,
            showWindowBezel: true,
            aspectPreset: .ratio16x9
        )

        let destURL = sandbox.outputsURL.appendingPathComponent("framed_shot.png")
        let exportedURL = try ScreenshotFramingService.exportFramedPNG(
            from: srcURL,
            to: destURL,
            config: config,
            existingFileHandling: .overwrite
        )
        XCTAssertTrue(FileManager.default.fileExists(atPath: exportedURL.path))

        let framedCG = try ScreenshotFramingService.decodeSourceCGImage(from: exportedURL)
        let aspect = Double(framedCG.width) / Double(max(1, framedCG.height))
        XCTAssertEqual(aspect, 16.0 / 9.0, accuracy: 0.02)
        XCTAssertGreaterThan(framedCG.width, 800)
        XCTAssertGreaterThan(framedCG.height, 500)

        // Verify gradient backdrop corners differ smoothly
        let topLeft = sampleRGBAPixel(in: framedCG, x: 8, y: 8)
        let bottomRight = sampleRGBAPixel(in: framedCG, x: framedCG.width - 8, y: framedCG.height - 8)
        let colorDelta = abs(Int(topLeft.r) - Int(bottomRight.r))
            + abs(Int(topLeft.g) - Int(bottomRight.g))
            + abs(Int(topLeft.b) - Int(bottomRight.b))
        XCTAssertGreaterThan(colorDelta, 20, "Gradient backdrop corners should differ")

        // Verify isolated NSPasteboard PNG copy round-trip
        let testPasteboard = NSPasteboard.withUniqueName()
        defer { testPasteboard.releaseGlobally() }

        let copiedImage = try ScreenshotFramingService.renderAndCopyFramedImage(
            from: try ScreenshotFramingService.decodeSourceCGImage(from: srcURL),
            config: config,
            pasteboard: testPasteboard
        )
        guard let pngData = testPasteboard.data(forType: .png),
              let src = CGImageSourceCreateWithData(pngData as CFData, nil),
              let decoded = CGImageSourceCreateImageAtIndex(src, 0, nil) else {
            return XCTFail("Pasteboard did not receive valid PNG image data")
        }
        XCTAssertEqual(decoded.width, copiedImage.width)
        XCTAssertEqual(decoded.height, copiedImage.height)
    }

    // MARK: - 5. Command Palette EN/TR & 820x580 Layout Verification

    func testCommandPaletteRoutesNewStudioToolsInENAndTR() {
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

        let expectedVideo: [(String, VideoToolboxSection)] = [
            ("jump cut", .jumpCut),
            ("sessizlik", .jumpCut),
            ("9:16", .autoReframe),
            ("kadraj", .autoReframe)
        ]
        for (query, section) in expectedVideo {
            let results = CommandPaletteSearchEngine.search(query: query, in: items)
            let matched = results.first {
                if case .videoSection(section) = $0.action { return true }
                return false
            }
            XCTAssertNotNil(matched, "Expected Command Palette query '\(query)' to match VideoToolboxSection.\(section.rawValue)")
            if let matched {
                CommandPaletteRouter.execute(matched, appState: appState)
                XCTAssertEqual(appState.selectedTab, .videoToolbox)
                XCTAssertEqual(appState.videoToolboxStore.selectedSection, section)
            }
        }

        for query in ["screenshot frame", "ekran görüntüsü çerçeve"] {
            let results = CommandPaletteSearchEngine.search(query: query, in: items)
            let matched = results.first {
                if case .imageSection(.resize) = $0.action { return true }
                return false
            }
            XCTAssertNotNil(matched, "Expected Command Palette query '\(query)' to route to screenshot framing")
            if let matched {
                CommandPaletteRouter.execute(matched, appState: appState)
                XCTAssertEqual(appState.selectedTab, .imageToolbox)
                XCTAssertEqual(appState.imageToolboxStore.selectedSection, .resize)
            }
        }
    }

    func testNewStudioViewsFit820x580InENAndTRLightAndDark() throws {
        let artifacts = RecoveryArtifactManager(baseDirectoryURL: sandbox.recoveryArtifactsURL)
        let undo = UndoRedoCoordinator(journalDirectoryURL: sandbox.undoHistoryURL, artifactManager: artifacts)
        let history = HistoryManager(fileURL: sandbox.historyFileURL)
        let appState = AppState(
            undoCoordinator: undo,
            watchFolderStoreURL: sandbox.watchFoldersFileURL,
            historyManager: history,
            uitestingOutputDirectory: sandbox.outputsURL
        )

        let samplePDF = sandbox.temporaryURL.appendingPathComponent("layout_sample.pdf")
        try makeBlankPDF(at: samplePDF, pageSize: CGSize(width: 400, height: 500))
        let pdfDetection = FileDetectionResult(
            url: samplePDF,
            detectedFormat: .pdf,
            extensionFormat: .pdf,
            utTypeFormat: .pdf,
            magicBytesFormat: .pdf,
            confidence: .high
        )
        let pdfFile = DroppedFile(url: samplePDF, detectionResult: pdfDetection)

        let samplePNG = sandbox.temporaryURL.appendingPathComponent("layout_shot.png")
        try makeSolidPNG(at: samplePNG, width: 320, height: 200, r: 45, g: 90, b: 140)
        let shotCG = try ScreenshotFramingService.decodeSourceCGImage(from: samplePNG)

        let appearances: [(String, NSAppearance.Name)] = [("light", .aqua), ("dark", .darkAqua)]

        for language in ["en", "tr"] {
            for (appName, appearanceName) in appearances {
                // A. Video Jump-Cut & Auto-Reframe inside full ContentView at 820x580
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
                window.appearance = NSAppearance(named: appearanceName)
                window.contentViewController = NSHostingController(rootView: root)

                appState.selectedTab = .videoToolbox
                for section in [VideoToolboxSection.jumpCut, VideoToolboxSection.autoReframe] {
                    appState.videoToolboxStore.selectedSection = section
                    window.contentView?.layoutSubtreeIfNeeded()
                    RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.04))
                    window.contentView?.layoutSubtreeIfNeeded()
                    if let content = window.contentView {
                        checkControlsWithinBounds(
                            in: content,
                            contentBounds: content.bounds,
                            label: "\(language)/\(appName)/\(section.rawValue)"
                        )
                    }
                }
                window.close()

                // B. ScreenshotFramingSheetView at 820x580
                let framingWin = NSWindow(
                    contentRect: NSRect(x: 40, y: 40, width: 820, height: 580),
                    styleMask: [.titled, .closable, .resizable],
                    backing: .buffered,
                    defer: false
                )
                framingWin.isReleasedWhenClosed = false
                framingWin.appearance = NSAppearance(named: appearanceName)
                framingWin.contentViewController = NSHostingController(
                    rootView: ScreenshotFramingSheetView(initialURL: samplePNG, initialCGImage: shotCG)
                        .environment(\.locale, Locale(identifier: language))
                )
                framingWin.contentView?.layoutSubtreeIfNeeded()
                RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05))
                framingWin.contentView?.layoutSubtreeIfNeeded()
                if let content = framingWin.contentView {
                    checkControlsWithinBounds(in: content, contentBounds: content.bounds, label: "\(language)/\(appName)/ScreenshotFramingSheet")
                }
                framingWin.close()

                // C. PDFPageOrganizerAndSecurityView at 820x580
                let pdfWin = NSWindow(
                    contentRect: NSRect(x: 40, y: 40, width: 820, height: 580),
                    styleMask: [.titled, .closable, .resizable],
                    backing: .buffered,
                    defer: false
                )
                pdfWin.isReleasedWhenClosed = false
                pdfWin.appearance = NSAppearance(named: appearanceName)
                pdfWin.contentViewController = NSHostingController(
                    rootView: PDFPageOrganizerAndSecurityView(
                        selectedFiles: [pdfFile],
                        password: .constant("")
                    )
                    .environmentObject(appState)
                    .environment(\.locale, Locale(identifier: language))
                )
                pdfWin.contentView?.layoutSubtreeIfNeeded()
                RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05))
                pdfWin.contentView?.layoutSubtreeIfNeeded()
                if let content = pdfWin.contentView {
                    checkControlsWithinBounds(in: content, contentBounds: content.bounds, label: "\(language)/\(appName)/PDFPowerTools")
                }
                pdfWin.close()
            }
        }
    }

    // MARK: - Private Fixture & Pixel Helpers

    private func makeWhiteSignaturePNGData(width: Int, height: Int) throws -> Data {
        let cs = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: cs,
            bitmapInfo: CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            throw NSError(domain: "M35Tests", code: 1)
        }
        ctx.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        ctx.setFillColor(red: 0.05, green: 0.12, blue: 0.40, alpha: 1)
        ctx.fill(CGRect(x: 10, y: height / 3, width: width - 20, height: height / 3))

        guard let cgImg = ctx.makeImage() else {
            throw NSError(domain: "M35Tests", code: 2)
        }
        let mutable = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(mutable as CFMutableData, UTType.png.identifier as CFString, 1, nil) else {
            throw NSError(domain: "M35Tests", code: 3)
        }
        CGImageDestinationAddImage(dest, cgImg, nil)
        XCTAssertTrue(CGImageDestinationFinalize(dest))
        return mutable as Data
    }

    private func makeSolidPNG(at url: URL, width: Int, height: Int, r: UInt8, g: UInt8, b: UInt8) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let cs = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        var pixels = [UInt8](repeating: 255, count: width * height * 4)
        for i in stride(from: 0, to: pixels.count, by: 4) {
            pixels[i] = r
            pixels[i + 1] = g
            pixels[i + 2] = b
            pixels[i + 3] = 255
        }
        guard let ctx = CGContext(
            data: &pixels,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: cs,
            bitmapInfo: CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue
        ),
        let img = ctx.makeImage(),
        let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else {
            throw NSError(domain: "M35Tests", code: 4)
        }
        CGImageDestinationAddImage(dest, img, nil)
        XCTAssertTrue(CGImageDestinationFinalize(dest))
    }

    private func makeBlankPDF(at url: URL, pageSize: CGSize) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        var box = CGRect(origin: .zero, size: pageSize)
        guard let pdfCtx = CGContext(url as CFURL, mediaBox: &box, nil) else {
            throw NSError(domain: "M35Tests", code: 5)
        }
        pdfCtx.beginPDFPage(nil)
        pdfCtx.setFillColor(.white)
        pdfCtx.fill(box)
        pdfCtx.endPDFPage()
        pdfCtx.closePDF()
    }

    private func renderPDFPageTopDown(_ page: PDFPage, size: CGSize) throws -> CGImage {
        let w = Int(size.width)
        let h = Int(size.height)
        let cs = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: nil,
            width: w,
            height: h,
            bitsPerComponent: 8,
            bytesPerRow: w * 4,
            space: cs,
            bitmapInfo: CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            throw NSError(domain: "M35Tests", code: 6)
        }
        ctx.setFillColor(.white)
        ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        page.draw(with: .cropBox, to: ctx)
        guard let img = ctx.makeImage() else {
            throw NSError(domain: "M35Tests", code: 7)
        }
        return img
    }

    private func sampleRGBAPixel(in cgImage: CGImage, x: Int, y: Int) -> (r: UInt8, g: UInt8, b: UInt8, a: UInt8) {
        let w = cgImage.width
        let h = cgImage.height
        let cs = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        var buffer = [UInt8](repeating: 0, count: w * h * 4)
        guard let ctx = CGContext(
            data: &buffer,
            width: w,
            height: h,
            bitsPerComponent: 8,
            bytesPerRow: w * 4,
            space: cs,
            bitmapInfo: CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return (0, 0, 0, 0)
        }
        ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: w, height: h))
        // Note: CoreGraphics draws image right-side up in buffer where row 0 is top of visual image
        let clampedX = min(max(0, x), w - 1)
        let clampedY = min(max(0, y), h - 1)
        let offset = (clampedY * w + clampedX) * 4
        return (buffer[offset], buffer[offset + 1], buffer[offset + 2], buffer[offset + 3])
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
