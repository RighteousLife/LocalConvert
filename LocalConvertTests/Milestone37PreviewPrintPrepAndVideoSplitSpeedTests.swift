import XCTest
import AppKit
import CoreGraphics
import ImageIO
import PDFKit
import SwiftUI
import UniformTypeIdentifiers
@testable import LocalConvert

@MainActor
final class Milestone37PreviewPrintPrepAndVideoSplitSpeedTests: XCTestCase {

    private var sandbox: TestSandbox!
    private var previousAppState: AppState?

    override func setUp() async throws {
        continueAfterFailure = false
        previousAppState = AppState.shared
        sandbox = try TestSandbox(runID: "M37-Studios-\(UUID().uuidString)")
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

    // MARK: - 1. Pre-Conversion Live Split-Slider Preview (PDF & Video)

    func testPDFCompressionLivePreviewGeneratesBeforeAfterAndCleansTemp() async throws {
        let pdfURL = sandbox.temporaryURL.appendingPathComponent("multipage_preview.pdf")
        try makeArtworkPDF(at: pdfURL, pageCount: 3, pageSize: CGSize(width: 612, height: 792), darkSlide: false)

        let existingPrevDirs = Set(try temporaryDirs(withPrefix: "LocalConvert-PDFPrev-"))

        var options = PDFCompressionOptions.forProfile(.balanced)
        options.strategy = .rasterizePages
        options.targetDPI = 110
        options.imageQuality = 0.65

        let result = try await PreConversionPreviewService.generatePDFCompressionPreview(
            inputURL: pdfURL,
            options: options,
            pageIndex: 1,
            password: nil,
            maxPreviewDimension: 900
        )

        XCTAssertGreaterThan(result.beforeImage.width, 100)
        XCTAssertGreaterThan(result.beforeImage.height, 100)
        XCTAssertGreaterThan(result.afterImage.width, 100)
        XCTAssertGreaterThan(result.afterImage.height, 100)
        XCTAssertGreaterThan(result.originalTotalBytes, 0)
        XCTAssertGreaterThan(result.estimatedOutputBytes, 0)
        XCTAssertEqual(result.pageCount, 3)
        XCTAssertEqual(result.sampledPageIndex, 1)

        let remainingPrevDirs = Set(try temporaryDirs(withPrefix: "LocalConvert-PDFPrev-"))
        XCTAssertEqual(remainingPrevDirs.subtracting(existingPrevDirs), [], "PDF preview must clean up temp directories")
    }

    func testVideoCompressionLivePreviewGeneratesBeforeAfterAndCleansTemp() async throws {
        let (ffmpeg, _) = try await VideoToolboxEngine.resolveTools()
        let videoURL = sandbox.temporaryURL.appendingPathComponent("preview_source.mp4")
        try await makeSyntheticVideo(at: videoURL, ffmpegPath: ffmpeg, durationSeconds: 2.0)

        let existingPrevDirs = Set(try temporaryDirs(withPrefix: "LocalConvert-VidPrev-"))

        let result = try await PreConversionPreviewService.generateVideoCompressionPreview(
            inputURL: videoURL,
            codec: .h264Hardware,
            rateMode: .quality,
            targetSizeMB: 10.0,
            qualityPercent: 60,
            resolution: .p480,
            audioBitrateKbps: 128,
            timestampSeconds: 0.25,
            snippetDurationSeconds: 1.0,
            maxPreviewWidth: 640
        )

        XCTAssertGreaterThan(result.beforeImage.width, 100)
        XCTAssertGreaterThan(result.beforeImage.height, 60)
        XCTAssertGreaterThan(result.afterImage.width, 100)
        XCTAssertGreaterThan(result.afterImage.height, 60)
        XCTAssertGreaterThan(result.originalTotalBytes, 0)
        XCTAssertGreaterThan(result.estimatedOutputBytes, 0)

        let remainingPrevDirs = Set(try temporaryDirs(withPrefix: "LocalConvert-VidPrev-"))
        XCTAssertEqual(remainingPrevDirs.subtracting(existingPrevDirs), [], "Video preview must clean up temp directories")
    }

    // MARK: - 2. PDF Slide & Print Prep (N-Up, Auto-Crop, Invert + Grayscale)

    func testPDFNUpImpositionAndVectorAutoCrop() async throws {
        // A. N-Up (4 pages -> 2-up = 2 pages, 4-up = 1 page)
        let fourPageURL = sandbox.temporaryURL.appendingPathComponent("four_slides.pdf")
        try makeArtworkPDF(at: fourPageURL, pageCount: 4, pageSize: CGSize(width: 612, height: 792), darkSlide: false)
        let originalFourData = try Data(contentsOf: fourPageURL)

        let twoUpOut = sandbox.outputsURL.appendingPathComponent("two_up.pdf")
        let twoUpRes = try await PDFSlidePrintPrepEngine.imposeNUp(
            PDFNUpRequest(
                inputURL: fourPageURL,
                outputURL: twoUpOut,
                layout: .twoUp,
                sheetSize: .a4,
                orientation: .auto
            )
        )
        XCTAssertEqual(twoUpRes.inputPageCount, 4)
        XCTAssertEqual(twoUpRes.outputPageCount, 2)
        XCTAssertEqual(PDFDocument(url: twoUpOut)?.pageCount, 2)
        XCTAssertEqual(try Data(contentsOf: fourPageURL), originalFourData)

        let fourUpOut = sandbox.outputsURL.appendingPathComponent("four_up.pdf")
        let fourUpRes = try await PDFSlidePrintPrepEngine.imposeNUp(
            PDFNUpRequest(
                inputURL: fourPageURL,
                outputURL: fourUpOut,
                layout: .fourUp,
                sheetSize: .letter,
                orientation: .landscape
            )
        )
        XCTAssertEqual(fourUpRes.outputPageCount, 1)
        XCTAssertEqual(PDFDocument(url: fourUpOut)?.pageCount, 1)

        // B. Auto-Crop Wide White Margins (preserving page count, tightening cropBox)
        let marginURL = sandbox.temporaryURL.appendingPathComponent("wide_margins.pdf")
        try makeWideMarginPDF(at: marginURL, pageSize: CGSize(width: 612, height: 792))
        let croppedOut = sandbox.outputsURL.appendingPathComponent("cropped_margins.pdf")

        let cropRes = try await PDFSlidePrintPrepEngine.autoCropWhiteMargins(
            PDFAutoCropRequest(
                inputURL: marginURL,
                outputURL: croppedOut,
                luminanceThreshold: 0.94,
                paddingPoints: 10.0,
                uniformAcrossDocument: true
            )
        )
        XCTAssertEqual(cropRes.inputPageCount, 1)
        XCTAssertEqual(cropRes.outputPageCount, 1)
        let croppedDoc = try XCTUnwrap(PDFDocument(url: croppedOut))
        let croppedPage = try XCTUnwrap(croppedDoc.page(at: 0))
        let croppedBox = croppedPage.bounds(for: .cropBox)
        XCTAssertLessThan(croppedBox.width, 500.0, "CropBox width should tighten around centered artwork")
        XCTAssertLessThan(croppedBox.height, 550.0, "CropBox height should tighten around centered artwork")
        XCTAssertGreaterThan(croppedBox.width, 180.0, "CropBox must keep centered 200pt artwork")
    }

    func testPDFInvertAndGrayscaleFlipsDarkSlideToLightPage() async throws {
        let darkURL = sandbox.temporaryURL.appendingPathComponent("dark_slide.pdf")
        try makeArtworkPDF(at: darkURL, pageCount: 1, pageSize: CGSize(width: 640, height: 360), darkSlide: true)

        let darkDoc = try XCTUnwrap(PDFDocument(url: darkURL))
        let darkImg = try renderPDFPageTopDown(try XCTUnwrap(darkDoc.page(at: 0)), size: CGSize(width: 160, height: 90))
        let darkLuma = meanLuminance(in: darkImg)
        XCTAssertLessThan(darkLuma, 80.0, "Fixture slide should start dark")

        let printOutURL = sandbox.outputsURL.appendingPathComponent("light_print.pdf")
        let res = try await PDFSlidePrintPrepEngine.transformPrintColors(
            PDFPrintColorTransformRequest(
                inputURL: darkURL,
                outputURL: printOutURL,
                colorMode: .invertAndGrayscale,
                dpi: 150
            )
        )
        XCTAssertEqual(res.inputPageCount, 1)
        XCTAssertEqual(res.outputPageCount, 1)

        let lightDoc = try XCTUnwrap(PDFDocument(url: printOutURL))
        let lightImg = try renderPDFPageTopDown(try XCTUnwrap(lightDoc.page(at: 0)), size: CGSize(width: 160, height: 90))
        let lightLuma = meanLuminance(in: lightImg)
        XCTAssertGreaterThan(lightLuma, 175.0, "Inverted print PDF must flip dark slide to light background")
    }

    // MARK: - 3. Video Split (Duration / Target MB) & Speed Control (0.25x-4.0x)

    func testChainedAtempoFilterAndSegmentDurationMath() throws {
        XCTAssertEqual(VideoSplitAndSpeedEngine.chainedAtempoFilter(for: 0.25), "atempo=0.5000,atempo=0.5000")
        XCTAssertEqual(VideoSplitAndSpeedEngine.chainedAtempoFilter(for: 0.5), "atempo=0.5000")
        XCTAssertEqual(VideoSplitAndSpeedEngine.chainedAtempoFilter(for: 1.0), "atempo=1.0000")
        XCTAssertEqual(VideoSplitAndSpeedEngine.chainedAtempoFilter(for: 1.5), "atempo=1.5000")
        XCTAssertEqual(VideoSplitAndSpeedEngine.chainedAtempoFilter(for: 2.0), "atempo=2.0000")
        XCTAssertEqual(VideoSplitAndSpeedEngine.chainedAtempoFilter(for: 3.0), "atempo=2.0000,atempo=1.5000")
        XCTAssertEqual(VideoSplitAndSpeedEngine.chainedAtempoFilter(for: 4.0), "atempo=2.0000,atempo=2.0000")

        let dummyURL = sandbox.temporaryURL.appendingPathComponent("math.mp4")
        let info = MediaInfo(
            url: dummyURL,
            formatName: "mp4",
            duration: 120.0,
            fileSize: 120_000_000, // 1 MB/s
            bitRate: 8_000_000,
            streams: []
        )
        let byDur = VideoSplitRequest(
            inputURL: dummyURL,
            outputDirectory: sandbox.outputsURL,
            mode: .byDuration,
            segmentDurationSeconds: 30.0
        )
        XCTAssertEqual(try VideoSplitAndSpeedEngine.computeSegmentDurationSeconds(for: byDur, mediaInfo: info), 30.0, accuracy: 0.01)

        let byMB = VideoSplitRequest(
            inputURL: dummyURL,
            outputDirectory: sandbox.outputsURL,
            mode: .byTargetSizeMB,
            targetChunkSizeMB: 25.0
        )
        let mbDur = try VideoSplitAndSpeedEngine.computeSegmentDurationSeconds(for: byMB, mediaInfo: info)
        XCTAssertGreaterThan(mbDur, 20.0)
        XCTAssertLessThan(mbDur, 26.0)
    }

    func testVideoSplitByDurationAndSpeedControlEndToEnd() async throws {
        let (ffmpeg, ffprobe) = try await VideoToolboxEngine.resolveTools()
        let srcURL = sandbox.temporaryURL.appendingPathComponent("split_speed_source.mp4")
        try await makeSyntheticVideo(at: srcURL, ffmpegPath: ffmpeg, durationSeconds: 4.0)
        let originalData = try Data(contentsOf: srcURL)

        // A. Split 4.0s clip into ~2.0s segments (frame-accurate keyframes ensure deterministic >= 2 parts)
        let splitOutDir = sandbox.outputsURL.appendingPathComponent("split_chunks", isDirectory: true)
        try FileManager.default.createDirectory(at: splitOutDir, withIntermediateDirectories: true)

        let splitRes = try await VideoSplitAndSpeedEngine.splitVideo(
            VideoSplitRequest(
                inputURL: srcURL,
                outputDirectory: splitOutDir,
                mode: .byDuration,
                segmentDurationSeconds: 2.0,
                frameAccurateReencode: true
            )
        )
        let allSegments = [splitRes.primaryOutputURL] + splitRes.additionalOutputURLs
        XCTAssertGreaterThanOrEqual(allSegments.count, 2)
        for segURL in allSegments {
            XCTAssertTrue(FileManager.default.fileExists(atPath: segURL.path))
            let segInfo = try await MediaProbe.probe(url: segURL, ffprobePath: ffprobe)
            XCTAssertTrue(segInfo.hasRealVideo)
            XCTAssertGreaterThan(segInfo.duration, 0.3)
        }
        XCTAssertEqual(try Data(contentsOf: srcURL), originalData, "Source video must remain intact")

        // B. Speed Control 2.0x -> ~2.0s output with video + audio & even dimensions
        let speedRes = try await VideoSplitAndSpeedEngine.adjustSpeed(
            VideoSpeedRequest(
                inputURL: srcURL,
                outputDirectory: sandbox.outputsURL,
                speedMultiplier: 2.0,
                muteAudio: false
            )
        )
        XCTAssertTrue(FileManager.default.fileExists(atPath: speedRes.primaryOutputURL.path))
        let speedInfo = try await MediaProbe.probe(url: speedRes.primaryOutputURL, ffprobePath: ffprobe)
        XCTAssertTrue(speedInfo.hasRealVideo)
        XCTAssertTrue(speedInfo.hasAudio)
        XCTAssertLessThan(speedInfo.duration, 2.55)
        XCTAssertGreaterThan(speedInfo.duration, 1.45)
        if let vStream = speedInfo.primaryVideoStream {
            XCTAssertEqual((vStream.width ?? 0) % 2, 0)
            XCTAssertEqual((vStream.height ?? 0) % 2, 0)
        }
    }

    // MARK: - 4. Sidebar Sub-Categories, Command Palette EN/TR & 820x580 Layout Parity

    func testSidebarCatalogAndCommandPaletteIncludeMilestone37Tools() {
        let pdfSubs = SidebarConfiguration.subCategories(for: .pdfToolbox).map(\.id)
        XCTAssertTrue(pdfSubs.contains("slidePrintPrep"))

        let videoSubs = SidebarConfiguration.subCategories(for: .videoToolbox).map(\.id)
        XCTAssertTrue(videoSubs.contains(VideoToolboxSection.split.rawValue))
        XCTAssertTrue(videoSubs.contains(VideoToolboxSection.speed.rawValue))

        let itemsEN = CommandPaletteCatalog.buildItems(presets: [], locale: Locale(identifier: "en"))
        let itemsTR = CommandPaletteCatalog.buildItems(presets: [], locale: Locale(identifier: "tr"))

        XCTAssertTrue(CommandPaletteSearchEngine.search(query: "n-up", in: itemsEN).contains(where: { $0.id == "pdf.slidePrintPrep" }))
        XCTAssertTrue(CommandPaletteSearchEngine.search(query: "slayt", in: itemsTR).contains(where: { $0.id == "pdf.slidePrintPrep" }))
        XCTAssertTrue(CommandPaletteSearchEngine.search(query: "split video", in: itemsEN).contains(where: { $0.action == .videoSection(.split) }))
        XCTAssertTrue(CommandPaletteSearchEngine.search(query: "video böl", in: itemsTR).contains(where: { $0.action == .videoSection(.split) }))
        XCTAssertTrue(CommandPaletteSearchEngine.search(query: "timelapse", in: itemsEN).contains(where: { $0.action == .videoSection(.speed) }))
        XCTAssertTrue(CommandPaletteSearchEngine.search(query: "hızlandır", in: itemsTR).contains(where: { $0.action == .videoSection(.speed) }))
    }

    func testMilestone37ViewsRenderCleanlyAt820x580InENAndTR() throws {
        let samplePDF = sandbox.temporaryURL.appendingPathComponent("layout_sample.pdf")
        try makeArtworkPDF(at: samplePDF, pageCount: 2, pageSize: CGSize(width: 612, height: 792), darkSlide: false)

        let pdfDetection = FileDetectionResult(
            url: samplePDF,
            detectedFormat: .pdf,
            extensionFormat: .pdf,
            utTypeFormat: .pdf,
            magicBytesFormat: .pdf,
            confidence: .high
        )
        let pdfFile = DroppedFile(url: samplePDF, detectionResult: pdfDetection)

        let artifacts = RecoveryArtifactManager(baseDirectoryURL: sandbox.recoveryArtifactsURL)
        let undo = UndoRedoCoordinator(journalDirectoryURL: sandbox.undoHistoryURL, artifactManager: artifacts)
        let history = HistoryManager(fileURL: sandbox.historyFileURL)
        let appState = AppState(
            undoCoordinator: undo,
            watchFolderStoreURL: sandbox.watchFoldersFileURL,
            historyManager: history,
            uitestingOutputDirectory: sandbox.outputsURL
        )
        AppState.shared = appState

        let appearances: [(String, NSAppearance.Name)] = [("Light", .aqua), ("Dark", .darkAqua)]

        for language in ["en", "tr"] {
            for (appName, appearanceName) in appearances {
                // A. PDFSlidePrintPrepSectionView at 820x580
                let printPrepWin = NSWindow(
                    contentRect: NSRect(x: 40, y: 40, width: 820, height: 580),
                    styleMask: [.titled, .closable, .resizable],
                    backing: .buffered,
                    defer: false
                )
                printPrepWin.isReleasedWhenClosed = false
                printPrepWin.appearance = NSAppearance(named: appearanceName)
                printPrepWin.contentViewController = NSHostingController(
                    rootView: PDFSlidePrintPrepSectionView(
                        inputURL: samplePDF,
                        password: nil,
                        outputDirectory: sandbox.outputsURL
                    )
                    .environmentObject(appState)
                    .environment(\.locale, Locale(identifier: language))
                    .padding()
                )
                printPrepWin.setFrame(NSRect(x: 40, y: 40, width: 820, height: 580), display: true)
                printPrepWin.contentView?.layoutSubtreeIfNeeded()
                RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.04))
                printPrepWin.contentView?.layoutSubtreeIfNeeded()
                if let content = printPrepWin.contentView {
                    checkControlsWithinBounds(in: content, contentBounds: content.bounds, label: "\(language)/\(appName)/PDFSlidePrintPrep")
                }
                printPrepWin.close()

                // B. PDFCompressOptionsView (with LiveSplitCompareSliderView) at 820x580
                let pdfCompressWin = NSWindow(
                    contentRect: NSRect(x: 40, y: 40, width: 820, height: 580),
                    styleMask: [.titled, .closable, .resizable],
                    backing: .buffered,
                    defer: false
                )
                pdfCompressWin.isReleasedWhenClosed = false
                pdfCompressWin.appearance = NSAppearance(named: appearanceName)
                pdfCompressWin.contentViewController = NSHostingController(
                    rootView: ScrollView {
                        PDFCompressOptionsView(
                            selectedFiles: [pdfFile],
                            options: .constant(PDFCompressionOptions.forProfile(.balanced))
                        )
                        .padding()
                    }
                    .environment(\.locale, Locale(identifier: language))
                )
                pdfCompressWin.setFrame(NSRect(x: 40, y: 40, width: 820, height: 580), display: true)
                pdfCompressWin.contentView?.layoutSubtreeIfNeeded()
                RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.04))
                pdfCompressWin.contentView?.layoutSubtreeIfNeeded()
                if let content = pdfCompressWin.contentView {
                    checkControlsWithinBounds(in: content, contentBounds: content.bounds, label: "\(language)/\(appName)/PDFCompressLivePreview")
                }
                pdfCompressWin.close()

                // C. VideoToolboxView (.compress, .split, .speed) inside ContentView at 820x580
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

                appState.selectedTab = AppNavigationTab.videoToolbox
                for section in [VideoToolboxSection.compress, .split, .speed] {
                    appState.videoToolboxStore.selectedSection = section
                    window.setFrame(NSRect(x: 40, y: 40, width: 820, height: 580), display: true)
                    window.contentView?.layoutSubtreeIfNeeded()
                    RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.04))
                    window.contentView?.layoutSubtreeIfNeeded()
                    if let content = window.contentView {
                        checkControlsWithinBounds(in: content, contentBounds: content.bounds, label: "\(language)/\(appName)/\(section.rawValue)")
                    }
                }
                window.close()
            }
        }
    }

    // MARK: - Helpers

    private func temporaryDirs(withPrefix prefix: String) throws -> [String] {
        let items = try FileManager.default.contentsOfDirectory(
            at: FileManager.default.temporaryDirectory,
            includingPropertiesForKeys: nil
        )
        return items.map(\.lastPathComponent).filter { $0.hasPrefix(prefix) }
    }

    private func makeSyntheticVideo(at url: URL, ffmpegPath: String, durationSeconds: Double) async throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let durStr = String(format: "%.2f", locale: Locale(identifier: "en_US_POSIX"), durationSeconds)
        let args = [
            "-y",
            "-f", "lavfi", "-i", "testsrc2=duration=\(durStr):size=320x240:rate=24",
            "-f", "lavfi", "-i", "sine=frequency=440:sample_rate=44100:duration=\(durStr)",
            "-c:v", "h264_videotoolbox", "-b:v", "450k", "-pix_fmt", "yuv420p",
            "-c:a", "aac", "-b:a", "96k",
            "-shortest",
            url.path
        ]
        try await VideoToolboxEngine.runFFmpeg(
            ffmpegPath: ffmpegPath,
            arguments: args,
            operationName: "Create M37 synthetic video"
        )
    }

    private func makeArtworkPDF(at url: URL, pageCount: Int, pageSize: CGSize, darkSlide: Bool) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        var box = CGRect(origin: .zero, size: pageSize)
        guard let pdfCtx = CGContext(url as CFURL, mediaBox: &box, nil) else {
            throw NSError(domain: "M37Tests", code: 1)
        }
        for idx in 0..<pageCount {
            pdfCtx.beginPDFPage(nil)
            if darkSlide {
                pdfCtx.setFillColor(red: 0.08, green: 0.09, blue: 0.12, alpha: 1.0)
                pdfCtx.fill(box)
                pdfCtx.setFillColor(red: 0.92, green: 0.94, blue: 0.96, alpha: 1.0)
                pdfCtx.fill(CGRect(x: 90, y: 120, width: pageSize.width - 180, height: 24))
            } else {
                pdfCtx.setFillColor(.white)
                pdfCtx.fill(box)
                pdfCtx.setFillColor(red: 0.18 + CGFloat(idx) * 0.12, green: 0.35, blue: 0.72, alpha: 1.0)
                pdfCtx.fill(CGRect(x: 72, y: 180, width: pageSize.width - 144, height: 260))
            }
            pdfCtx.endPDFPage()
        }
        pdfCtx.closePDF()
    }

    private func makeWideMarginPDF(at url: URL, pageSize: CGSize) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        var box = CGRect(origin: .zero, size: pageSize)
        guard let pdfCtx = CGContext(url as CFURL, mediaBox: &box, nil) else {
            throw NSError(domain: "M37Tests", code: 2)
        }
        pdfCtx.beginPDFPage(nil)
        pdfCtx.setFillColor(.white)
        pdfCtx.fill(box)
        pdfCtx.setFillColor(red: 0.1, green: 0.12, blue: 0.18, alpha: 1.0)
        pdfCtx.fill(CGRect(
            x: (pageSize.width - 200) / 2.0,
            y: (pageSize.height - 200) / 2.0,
            width: 200,
            height: 200
        ))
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
            throw NSError(domain: "M37Tests", code: 3)
        }
        ctx.setFillColor(.white)
        ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        page.draw(with: .cropBox, to: ctx)
        guard let img = ctx.makeImage() else {
            throw NSError(domain: "M37Tests", code: 4)
        }
        return img
    }

    private func meanLuminance(in cgImage: CGImage) -> Double {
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
            return 0
        }
        ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: w, height: h))
        var total = 0.0
        let count = Double(max(1, w * h))
        for i in stride(from: 0, to: buffer.count, by: 4) {
            total += 0.2126 * Double(buffer[i]) + 0.7152 * Double(buffer[i + 1]) + 0.0722 * Double(buffer[i + 2])
        }
        return total / count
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
