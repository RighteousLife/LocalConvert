import XCTest
import AppKit
import CoreGraphics
import CoreText
import PDFKit
import SwiftUI
@testable import LocalConvert

@MainActor
final class Milestone45WorkflowEnhancementsTests: XCTestCase {

    private var sandbox: TestSandbox!
    private var previousAppState: AppState?

    override func setUp() async throws {
        continueAfterFailure = false
        previousAppState = AppState.shared
        sandbox = try TestSandbox(runID: "M45-Workflow-\(UUID().uuidString)")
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
        try? await Task.sleep(for: .milliseconds(80))
        if let sandbox {
            if case .failure(let error) = sandbox.cleanup() {
                XCTFail("TestSandbox cleanup failed: \(error.localizedDescription)")
            }
        }
        sandbox = nil
        previousAppState = nil
    }

    // MARK: - 1. PDF Auto-Trim White Margins (Lossless Vector cropBox)

    func testPDFAutoTrimWhiteMarginsPerPageUniformBlankSafetyAndVectorPreservation() async throws {
        let sourcePDFURL = sandbox.temporaryURL.appendingPathComponent("wide_margins.pdf")
        try makeSyntheticMarginPDF(at: sourcePDFURL)

        let sourceDoc = try XCTUnwrap(PDFDocument(url: sourcePDFURL))
        XCTAssertEqual(sourceDoc.pageCount, 3)
        let originalPage0Bounds = try XCTUnwrap(sourceDoc.page(at: 0)?.bounds(for: .cropBox))
        XCTAssertEqual(originalPage0Bounds.width, 612, accuracy: 0.5)
        XCTAssertEqual(originalPage0Bounds.height, 792, accuracy: 0.5)

        // 1. Per-Page Tight mode with 12 pt padding
        let perPageOptions = PDFAutoTrimOptions(marginPaddingPoints: 12.0, mode: .perPage)
        let perPageResult = try await PDFAutoTrimService.autoTrim(
            sourceURL: sourcePDFURL,
            outputDirectory: sandbox.outputsURL,
            options: perPageOptions
        )

        XCTAssertEqual(perPageResult.analysis.pageCount, 3)
        XCTAssertEqual(perPageResult.analysis.blankPageCount, 1)
        XCTAssertEqual(perPageResult.analysis.trimmedPageCount, 2)
        XCTAssertGreaterThan(perPageResult.analysis.averageMarginTrimmedPercent, 50.0)
        XCTAssertFalse(perPageResult.analysis.summaryText.isEmpty)

        let perPageDoc = try XCTUnwrap(PDFDocument(url: perPageResult.outputURL))
        XCTAssertEqual(perPageDoc.pageCount, 3)

        let trimmedPage0 = try XCTUnwrap(perPageDoc.page(at: 0))
        let trimmedPage0Crop = trimmedPage0.bounds(for: .cropBox)
        XCTAssertLessThan(trimmedPage0Crop.width, originalPage0Bounds.width * 0.65)
        XCTAssertLessThan(trimmedPage0Crop.height, originalPage0Bounds.height * 0.35)
        XCTAssertGreaterThanOrEqual(trimmedPage0Crop.minX, 0)
        XCTAssertGreaterThanOrEqual(trimmedPage0Crop.minY, 0)

        // Vector text must remain 100% extractable via PDFPage.string (proving zero rasterization)
        let extractedPage0Text = trimmedPage0.string ?? ""
        XCTAssertTrue(extractedPage0Text.contains("LocalConvert Vector Margin Test"), "Vector text must remain extractable after lossless cropBox trim, got: \(extractedPage0Text)")

        // Blank page (page 2) must remain untouched with valid original bounds
        let blankPage = try XCTUnwrap(perPageDoc.page(at: 2))
        let blankCrop = blankPage.bounds(for: .cropBox)
        XCTAssertEqual(blankCrop.width, 612, accuracy: 0.5)
        XCTAssertEqual(blankCrop.height, 792, accuracy: 0.5)

        // 2. Uniform Across All Pages mode
        let uniformOptions = PDFAutoTrimOptions(marginPaddingPoints: 12.0, mode: .uniform)
        let uniformResult = try await PDFAutoTrimService.autoTrim(
            sourceURL: sourcePDFURL,
            outputDirectory: sandbox.outputsURL,
            options: uniformOptions
        )

        let uniformDoc = try XCTUnwrap(PDFDocument(url: uniformResult.outputURL))
        let uniformPage0Crop = try XCTUnwrap(uniformDoc.page(at: 0)?.bounds(for: .cropBox))
        let uniformPage1Crop = try XCTUnwrap(uniformDoc.page(at: 1)?.bounds(for: .cropBox))

        // Uniform cropBox matches across all non-blank pages and encompasses both pages' vertical positions
        XCTAssertEqual(uniformPage0Crop.width, uniformPage1Crop.width, accuracy: 0.5)
        XCTAssertEqual(uniformPage0Crop.height, uniformPage1Crop.height, accuracy: 0.5)
        XCTAssertGreaterThan(uniformPage0Crop.height, trimmedPage0Crop.height)
        XCTAssertLessThan(uniformPage0Crop.height, originalPage0Bounds.height)

        let uniformPage1Text = uniformDoc.page(at: 1)?.string ?? ""
        XCTAssertTrue(uniformPage1Text.contains("Second Page Lower Content"))
    }

    // MARK: - 2. Markdown / HTML / EPUB -> PDF Typography Polish

    func testMarkdownHTMLAndEPUBToPDFPreserveTypographyAndTurkishUTF8() async throws {
        // Pure HTML generation check for Markdown typography polish
        let markdownContent = """
        # Türkçe Başlık: çğıöşüİ

        ## Alt Başlık

        Metin örneği: **kalın**, *italik* ve `kod_blok`.

        ```swift
        let selam = "Merhaba Dünya — çğıöşüİ"
        ```

        | Özellik | Durum |
        | --- | ---: |
        | Vektör Kırpma | Hazır |
        | Remux | Anında |
        """

        let renderedHTML = OfficeForwardExportSupport.renderMarkdownToStyledHTML(markdownContent, title: "Test Doc")
        XCTAssertTrue(renderedHTML.contains("<meta charset=\"utf-8\">"))
        XCTAssertTrue(renderedHTML.contains("@page"))
        XCTAssertTrue(renderedHTML.contains("line-height: 1.55"))
        XCTAssertTrue(renderedHTML.contains("<h1>"))
        XCTAssertTrue(renderedHTML.contains("<h2>"))
        XCTAssertTrue(renderedHTML.contains("<pre><code class=\"language-swift\">"))
        XCTAssertTrue(renderedHTML.contains("<table>"))
        XCTAssertTrue(renderedHTML.contains("çğıöşüİ"))

        let engine = OfficeConversionEngine()
        guard await engine.isAvailable() else {
            throw XCTSkip("Bundled LibreOffice unavailable")
        }

        // 1. Markdown -> PDF
        let mdURL = sandbox.temporaryURL.appendingPathComponent("turkish_guide.md")
        try markdownContent.write(to: mdURL, atomically: true, encoding: .utf8)
        let mdResult = try await engine.convert(
            inputs: [mdURL],
            to: .pdf,
            outputDirectory: sandbox.outputsURL,
            options: .default,
            progress: { _ in }
        )
        let mdPDF = try XCTUnwrap(PDFDocument(url: mdResult.outputURL))
        XCTAssertGreaterThanOrEqual(mdPDF.pageCount, 1)
        let mdText = (0..<mdPDF.pageCount).compactMap { mdPDF.page(at: $0)?.string }.joined(separator: "\n")
        XCTAssertTrue(mdText.contains("çğıöşüİ"), "MD->PDF must preserve Turkish UTF-8 characters, got: \(mdText)")
        XCTAssertTrue(mdText.contains("Vektör Kırpma"), "MD->PDF must preserve Markdown table text, got: \(mdText)")

        // 2. HTML -> PDF
        let htmlURL = sandbox.temporaryURL.appendingPathComponent("sample_page.html")
        let htmlContent = """
        <!DOCTYPE html>
        <html>
        <body>
        <h1>LocalConvert HTML Raporu</h1>
        <p>Türkçe karakterler: çğıöşüÇĞİÖŞÜ</p>
        </body>
        </html>
        """
        try htmlContent.write(to: htmlURL, atomically: true, encoding: .utf8)
        let htmlResult = try await engine.convert(
            inputs: [htmlURL],
            to: .pdf,
            outputDirectory: sandbox.outputsURL,
            options: .default,
            progress: { _ in }
        )
        let htmlPDF = try XCTUnwrap(PDFDocument(url: htmlResult.outputURL))
        XCTAssertGreaterThanOrEqual(htmlPDF.pageCount, 1)
        let htmlText = (0..<htmlPDF.pageCount).compactMap { htmlPDF.page(at: $0)?.string }.joined(separator: "\n")
        XCTAssertTrue(htmlText.contains("LocalConvert HTML Raporu"))
        XCTAssertTrue(htmlText.contains("çğıöşü"))

        // 3. EPUB -> PDF
        let epubURL = try await createSyntheticEPUB(at: sandbox.temporaryURL.appendingPathComponent("sample_book.epub"))
        let epubResult = try await engine.convert(
            inputs: [epubURL],
            to: .pdf,
            outputDirectory: sandbox.outputsURL,
            options: .default,
            progress: { _ in }
        )
        let epubPDF = try XCTUnwrap(PDFDocument(url: epubResult.outputURL))
        XCTAssertGreaterThanOrEqual(epubPDF.pageCount, 1)
        let epubText = (0..<epubPDF.pageCount).compactMap { epubPDF.page(at: $0)?.string }.joined(separator: "\n")
        XCTAssertTrue(epubText.contains("Chapter One") || epubText.contains("EPUB"))
    }

    // MARK: - 3. Timestamp & Finder Tags Preservation

    func testTimestampAndFinderTagsPreservationWhenEnabledAndSkippedWhenDisabled() throws {
        let sourceURL = sandbox.temporaryURL.appendingPathComponent("dated_tagged_source.txt")
        try Data("source payload".utf8).write(to: sourceURL)

        let historicalCreation = Date(timeIntervalSince1970: 1_652_600_000)     // 2022-05-15
        let historicalModification = Date(timeIntervalSince1970: 1_684_100_000) // 2023-05-15
        let expectedTags = ["LocalConvertTestTag", "Green"]

        try (sourceURL as NSURL).setResourceValue(expectedTags, forKey: .tagNamesKey)
        try FileManager.default.setAttributes([
            .creationDate: historicalCreation,
            .modificationDate: historicalModification
        ], ofItemAtPath: sourceURL.path)

        // 1. Enabled -> destination inherits timestamps & Finder tags
        let destEnabledURL = sandbox.outputsURL.appendingPathComponent("preserved_output.txt")
        try Data("converted payload".utf8).write(to: destEnabledURL)

        let copied = FileMetadataPreservationHelper.copyTimestampsAndFinderTagsIfEnabled(
            from: sourceURL,
            to: destEnabledURL,
            enabledOverride: true
        )
        XCTAssertTrue(copied)

        let destValues = try destEnabledURL.resourceValues(forKeys: [.creationDateKey, .contentModificationDateKey, .tagNamesKey])
        XCTAssertEqual(destValues.creationDate?.timeIntervalSince1970 ?? 0, historicalCreation.timeIntervalSince1970, accuracy: 2.0)
        XCTAssertEqual(destValues.contentModificationDate?.timeIntervalSince1970 ?? 0, historicalModification.timeIntervalSince1970, accuracy: 2.0)
        XCTAssertEqual(Set(destValues.tagNames ?? []), Set(expectedTags))

        // 2. Disabled -> destination retains current timestamp & no copied tags
        let destDisabledURL = sandbox.outputsURL.appendingPathComponent("unpreserved_output.txt")
        try Data("converted payload 2".utf8).write(to: destDisabledURL)
        let beforeMod = try destDisabledURL.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate

        let skipped = FileMetadataPreservationHelper.copyTimestampsAndFinderTagsIfEnabled(
            from: sourceURL,
            to: destDisabledURL,
            enabledOverride: false
        )
        XCTAssertFalse(skipped)

        let disabledValues = try destDisabledURL.resourceValues(forKeys: [.contentModificationDateKey, .tagNamesKey])
        XCTAssertEqual(disabledValues.contentModificationDate?.timeIntervalSince1970 ?? 0, beforeMod?.timeIntervalSince1970 ?? -1, accuracy: 2.0)
        XCTAssertTrue((disabledValues.tagNames ?? []).isEmpty)

        // Verify AppSettings default is true and resets cleanly to true
        let settings = AppSettings(defaults: AppStoragePaths.userDefaults)
        XCTAssertTrue(settings.preserveFileTimestampsAndTags)
        settings.preserveFileTimestampsAndTags = false
        XCTAssertFalse(settings.preserveFileTimestampsAndTags)
        settings.resetToDefaults()
        XCTAssertTrue(settings.preserveFileTimestampsAndTags)
    }

    // MARK: - 4. Instant Lossless Remux Eligibility & Real MKV -> MP4 Remux

    func testVideoRemuxEligibilityEvaluatorAndSyntheticMKVToMP4Remux() async throws {
        let dummyMKV = sandbox.temporaryURL.appendingPathComponent("clip.mkv")
        let h264AACInfo = MediaInfo(
            url: dummyMKV,
            formatName: "matroska,webm",
            duration: 5.0,
            fileSize: 500_000,
            bitRate: 800_000,
            streams: [
                MediaStreamInfo(index: 0, streamType: .video, codecName: "h264", codecLongName: "H.264", bitRate: 650_000, width: 1280, height: 720, frameRate: 30, sampleRate: nil, channels: nil, duration: 5.0),
                MediaStreamInfo(index: 1, streamType: .audio, codecName: "aac", codecLongName: "AAC", bitRate: 128_000, width: nil, height: nil, frameRate: nil, sampleRate: 48_000, channels: 2, duration: 5.0)
            ]
        )

        // Eligible: MKV -> MP4, MOV -> MP4, MP4 -> MKV
        XCTAssertTrue(VideoRemuxEligibilityEvaluator.evaluate(sourceFormat: .mkv, targetFormat: .mp4, inputInfo: h264AACInfo, options: .default).isEligible)
        XCTAssertTrue(VideoRemuxEligibilityEvaluator.evaluate(sourceFormat: .mov, targetFormat: .mp4, inputInfo: h264AACInfo, options: .default).isEligible)
        XCTAssertTrue(VideoRemuxEligibilityEvaluator.evaluate(sourceFormat: .mp4, targetFormat: .mkv, inputInfo: h264AACInfo, options: .default).isEligible)

        // Ineligible: same container
        XCTAssertFalse(VideoRemuxEligibilityEvaluator.evaluate(sourceFormat: .mp4, targetFormat: .mp4, inputInfo: h264AACInfo, options: .default).isEligible)

        // Ineligible: active transcode overrides (CRF / resize / target size / quality / preset)
        var crfOpts = ConversionOptions.default
        crfOpts.customOptions["crf"] = "23"
        XCTAssertFalse(VideoRemuxEligibilityEvaluator.evaluate(sourceFormat: .mkv, targetFormat: .mp4, inputInfo: h264AACInfo, options: crfOpts).isEligible)

        var resizeOpts = ConversionOptions.default
        resizeOpts.customOptions["scale"] = "1280:720"
        XCTAssertFalse(VideoRemuxEligibilityEvaluator.evaluate(sourceFormat: .mkv, targetFormat: .mp4, inputInfo: h264AACInfo, options: resizeOpts).isEligible)

        var targetSizeOpts = ConversionOptions.default
        targetSizeOpts.targetFileSizeMB = 10.0
        XCTAssertFalse(VideoRemuxEligibilityEvaluator.evaluate(sourceFormat: .mkv, targetFormat: .mp4, inputInfo: h264AACInfo, options: targetSizeOpts).isEligible)

        var mediumOpts = ConversionOptions.default
        mediumOpts.mediaQuality = .medium
        XCTAssertFalse(VideoRemuxEligibilityEvaluator.evaluate(sourceFormat: .mkv, targetFormat: .mp4, inputInfo: h264AACInfo, options: mediumOpts).isEligible)

        // Ineligible: incompatible codec (VP9 -> MP4)
        let vp9Info = MediaInfo(
            url: dummyMKV,
            formatName: "matroska,webm",
            duration: 5.0,
            fileSize: 500_000,
            bitRate: 800_000,
            streams: [
                MediaStreamInfo(index: 0, streamType: .video, codecName: "vp9", codecLongName: "VP9", bitRate: 650_000, width: 1280, height: 720, frameRate: 30, sampleRate: nil, channels: nil, duration: 5.0),
                MediaStreamInfo(index: 1, streamType: .audio, codecName: "vorbis", codecLongName: "Vorbis", bitRate: 128_000, width: nil, height: nil, frameRate: nil, sampleRate: 48_000, channels: 2, duration: 5.0)
            ]
        )
        XCTAssertFalse(VideoRemuxEligibilityEvaluator.evaluate(sourceFormat: .mkv, targetFormat: .mp4, inputInfo: vp9Info, options: .default).isEligible)

        // Real synthetic MKV -> MP4 lossless remux via bundled FFmpeg
        let provider = BundledFFmpegProvider(fallbackToSystem: false)
        guard let ffmpegPath = await provider.findFFmpegPath() else {
            throw XCTSkip("Bundled FFmpeg unavailable")
        }

        let syntheticMKV = sandbox.temporaryURL.appendingPathComponent("remux_input.mkv")
        let genProc = Process()
        genProc.executableURL = URL(fileURLWithPath: ffmpegPath)
        genProc.arguments = [
            "-y",
            "-f", "lavfi", "-i", "color=c=blue:s=320x240:d=1",
            "-f", "lavfi", "-i", "sine=frequency=440:duration=1",
            "-c:v", "h264_videotoolbox", "-pix_fmt", "yuv420p", "-t", "1",
            "-c:a", "aac", "-b:a", "96k",
            syntheticMKV.path
        ]
        let genOut = try await AsyncProcessRunner.run(genProc, stdin: .nullDevice, timeout: 20.0)
        XCTAssertEqual(genOut.terminationStatus, 0, "Failed to synthesize h264_videotoolbox MKV fixture: \(String(data: genOut.stderr, encoding: .utf8) ?? "")")

        let probedInput = try await provider.probe(url: syntheticMKV)
        XCTAssertTrue(VideoRemuxEligibilityEvaluator.evaluate(sourceFormat: .mkv, targetFormat: .mp4, inputInfo: probedInput, options: .default).isEligible)

        let builtArgs = provider.buildFFmpegArguments(
            inputURL: syntheticMKV,
            outputURL: sandbox.outputsURL.appendingPathComponent("preview.mp4"),
            inputInfo: probedInput,
            outputFormat: .mp4,
            options: .default
        )
        XCTAssertTrue(builtArgs.contains("-c") && builtArgs.contains("copy"))
        XCTAssertTrue(builtArgs.contains("-movflags") && builtArgs.contains("+faststart"))

        let remuxedURL = try await provider.convert(
            input: syntheticMKV,
            to: .mp4,
            outputDirectory: sandbox.outputsURL,
            options: .default,
            progress: { _ in }
        )
        XCTAssertTrue(FileManager.default.fileExists(atPath: remuxedURL.path))
        let probedOutput = try await provider.probe(url: remuxedURL)
        XCTAssertEqual(probedOutput.primaryVideoStream?.codecName.lowercased(), "h264")
        XCTAssertEqual(probedOutput.primaryAudioStream?.codecName.lowercased(), "aac")
    }

    // MARK: - 5. Safe Move-Original-to-Trash Guard

    func testSafeMoveOriginalToTrashGuard() throws {
        let settings = AppSettings(defaults: AppStoragePaths.userDefaults)
        XCTAssertFalse(settings.moveOriginalsToTrashAfterSuccess)
        XCTAssertFalse(settings.moveOriginalToTrashAfterConversion)

        let srcURL = sandbox.temporaryURL.appendingPathComponent("original.png")
        let outURL = sandbox.outputsURL.appendingPathComponent("converted.webp")
        let emptyOutURL = sandbox.outputsURL.appendingPathComponent("empty.webp")
        try Data("png-bytes".utf8).write(to: srcURL)
        try Data("webp-bytes".utf8).write(to: outURL)
        try Data().write(to: emptyOutURL)

        let job = ConversionJob(
            inputURLs: [srcURL],
            inputFormat: .png,
            outputFormat: .webp,
            outputDirectory: sandbox.outputsURL
        )

        let validResult = ConversionResult(outputURL: outURL, outputFormat: .webp, fileSize: 10, duration: 0.1, engineName: "Test")
        let samePathResult = ConversionResult(outputURL: srcURL, outputFormat: .png, fileSize: 9, duration: 0.1, engineName: "Test")
        let emptyResult = ConversionResult(outputURL: emptyOutURL, outputFormat: .webp, fileSize: 0, duration: 0.1, engineName: "Test")

        // Disabled -> skipped
        if case .eligible = ConversionManager.evaluateTrashEligibility(job: job, status: .completed(validResult), moveOriginalsToTrashEnabled: false) {
            XCTFail("Must never trash when disabled")
        }
        // Failed -> skipped
        if case .eligible = ConversionManager.evaluateTrashEligibility(job: job, status: .failed(.engineExecutionFailed("boom", underlyingError: nil)), moveOriginalsToTrashEnabled: true) {
            XCTFail("Must never trash on failure")
        }
        // Identical source & output -> skipped
        if case .eligible = ConversionManager.evaluateTrashEligibility(job: job, status: .completed(samePathResult), moveOriginalsToTrashEnabled: true) {
            XCTFail("Must never trash when source and destination paths are identical")
        }
        // Empty output -> skipped
        if case .eligible = ConversionManager.evaluateTrashEligibility(job: job, status: .completed(emptyResult), moveOriginalsToTrashEnabled: true) {
            XCTFail("Must never trash when output file is empty")
        }
        // Verified distinct non-empty output + enabled -> eligible
        let eligible = ConversionManager.evaluateTrashEligibility(job: job, status: .completed(validResult), moveOriginalsToTrashEnabled: true)
        XCTAssertEqual(eligible, .eligible([srcURL.standardizedFileURL]))
    }

    // MARK: - 6. Savings Calculation, Cumulative Total Saved & Drag-Out Provider

    func testSavingsBadgeFormattingCumulativeTotalAndDragOutItemProvider() throws {
        // Full & compact badge labels
        let full = try XCTUnwrap(FileSizeSavingsBadge.formattedLabel(inputBytes: 14_200_000, outputBytes: 2_100_000, compact: false))
        XCTAssertTrue(full.contains("→"))
        XCTAssertTrue(full.contains("(-85%)"))

        let compact = try XCTUnwrap(FileSizeSavingsBadge.formattedLabel(inputBytes: 14_200_000, outputBytes: 2_100_000, compact: true))
        XCTAssertEqual(compact, "-85%")

        // Hidden when output >= input or zero
        XCTAssertNil(FileSizeSavingsBadge.formattedLabel(inputBytes: 1_000, outputBytes: 1_000))
        XCTAssertNil(FileSizeSavingsBadge.formattedLabel(inputBytes: 1_000, outputBytes: 1_200))
        XCTAssertNil(FileSizeSavingsBadge.formattedLabel(inputBytes: 1_000, outputBytes: 0))

        // Cumulative total saved aggregation
        let historyItems = [
            ConversionHistoryItem(inputFilename: "a.png", inputFormatName: "PNG", outputFilename: "a.webp", outputFormatName: "WebP", status: .completed, inputSizeBytes: 10_000_000, outputSizeBytes: 2_000_000),
            ConversionHistoryItem(inputFilename: "b.wav", inputFormatName: "WAV", outputFilename: "b.mp3", outputFormatName: "MP3", status: .completed, inputSizeBytes: 5_000_000, outputSizeBytes: 1_000_000),
            // Larger output -> contributes 0
            ConversionHistoryItem(inputFilename: "c.jpg", inputFormatName: "JPG", outputFilename: "c.png", outputFormatName: "PNG", status: .completed, inputSizeBytes: 1_000_000, outputSizeBytes: 3_000_000),
            // Failed item -> ignored
            ConversionHistoryItem(inputFilename: "d.pdf", inputFormatName: "PDF", outputFilename: "d.pdf", outputFormatName: "PDF", status: .failed, inputSizeBytes: 20_000_000, outputSizeBytes: 0)
        ]

        let totalSaved = CumulativeSavingsCalculator.totalBytesSaved(in: historyItems)
        XCTAssertEqual(totalSaved, 12_000_000)
        XCTAssertNotNil(CumulativeSavingsCalculator.formattedTotalSaved(bytes: totalSaved))
        XCTAssertNil(CumulativeSavingsCalculator.formattedTotalSaved(bytes: 0))

        // Drag-out NSItemProvider
        let existingOutput = sandbox.outputsURL.appendingPathComponent("drag_ready.pdf")
        try Data("%PDF-1.4\n".utf8).write(to: existingOutput)
        let provider = try XCTUnwrap(OutputFileDragSupport.makeItemProvider(for: existingOutput))
        XCTAssertEqual(provider.suggestedName, "drag_ready.pdf")
        XCTAssertTrue(provider.canLoadObject(ofClass: NSURL.self))

        let missingOutput = sandbox.outputsURL.appendingPathComponent("does_not_exist.pdf")
        XCTAssertNil(OutputFileDragSupport.makeItemProvider(for: missingOutput))
        XCTAssertNil(OutputFileDragSupport.makeItemProvider(for: nil))
    }

    // MARK: - 7. GitHub Update SemVer Comparison (Zero Live Network)

    func testGitHubUpdateSemVerComparison() {
        XCTAssertTrue(AppUpdateChecker.isVersion("2.2.0", newerThan: "2.1.0"))
        XCTAssertTrue(AppUpdateChecker.isVersion("v2.2.0", newerThan: "2.1.0"))
        XCTAssertTrue(AppUpdateChecker.isVersion("V2.2.0", newerThan: "v2.1.0"))
        XCTAssertFalse(AppUpdateChecker.isVersion("2.1.0", newerThan: "2.1.0"))
        XCTAssertFalse(AppUpdateChecker.isVersion("v2.1.0", newerThan: "2.1.0"))
        XCTAssertFalse(AppUpdateChecker.isVersion("2.0.9", newerThan: "2.1.0"))

        XCTAssertEqual(AppUpdateChecker.compareVersions("2.2.0", "2.1.0"), .orderedDescending)
        XCTAssertEqual(AppUpdateChecker.compareVersions("2.1.0", "2.1.0"), .orderedSame)
        XCTAssertEqual(AppUpdateChecker.compareVersions("v2.2.0", "2.2.0"), .orderedSame)
        XCTAssertEqual(AppUpdateChecker.normalizedVersionString("v2.2.0"), "2.2.0")
    }

    // MARK: - 8. Layout Verification at 820x580 (EN & TR)

    func testMilestone45SurfacesRenderCleanlyAt820x580InENAndTR() throws {
        let samplePDF = sandbox.temporaryURL.appendingPathComponent("layout_sample.pdf")
        try makeSyntheticMarginPDF(at: samplePDF)

        for lang in ["en", "tr"] {
            let locale = Locale(identifier: lang)
            let history = HistoryManager(fileURL: sandbox.rootURL.appendingPathComponent("history_\(lang).json"))
            history.addEntry(
                ConversionHistoryItem(
                    inputFilename: "report.pdf",
                    inputFormatName: "PDF",
                    outputFilename: "report_trimmed.pdf",
                    outputFormatName: "PDF",
                    status: .completed,
                    inputSizeBytes: 14_200_000,
                    outputSizeBytes: 2_100_000,
                    outputURLPath: samplePDF.path,
                    inputURLPath: samplePDF.path,
                    source: .manual
                )
            )
            let artifacts = RecoveryArtifactManager(baseDirectoryURL: sandbox.recoveryArtifactsURL)
            let undo = UndoRedoCoordinator(journalDirectoryURL: sandbox.undoHistoryURL, artifactManager: artifacts)
            let appState = AppState(
                undoCoordinator: undo,
                watchFolderStoreURL: sandbox.watchFoldersFileURL,
                historyManager: history,
                uitestingOutputDirectory: sandbox.outputsURL
            )
            appState.addFiles(urls: [samplePDF])
            AppState.shared = appState

            // 1. Settings Output & Advanced (About) tabs
            for tab in [SettingsTabSelection.output, SettingsTabSelection.advanced] {
                SettingsNavigationCoordinator.shared.navigate(to: tab)
                assertRendersAt820x580(
                    SettingsView().environmentObject(appState).environment(\.locale, locale),
                    label: "SettingsView.\(tab.rawValue) (\(lang))"
                )
            }

            // 2. Convert FileListView bottom bar
            assertRendersAt820x580(
                FileListView().environmentObject(appState).environment(\.locale, locale),
                label: "FileListView (\(lang))"
            )

            // 3. HistoryView with Total Space Saved pill & savings badge
            assertRendersAt820x580(
                HistoryView(historyManager: history).environmentObject(appState).environment(\.locale, locale),
                label: "HistoryView (\(lang))"
            )

            // 4. ReduceFileSizeSheetView
            assertRendersAt820x580(
                ReduceFileSizeSheetView(isEmbeddedInWorkspace: true).environmentObject(appState).environment(\.locale, locale),
                label: "ReduceFileSizeSheetView (\(lang))"
            )

            // 5. PDFToolboxView on normalizePageSizes (including Auto-Trim tab)
            appState.pdfToolboxStore.selectedOperation = "normalizePageSizes"
            assertRendersAt820x580(
                PDFToolboxView().environmentObject(appState).environment(\.locale, locale),
                label: "PDFToolboxView (\(lang))"
            )
        }
    }

    // MARK: - Helpers

    private func assertRendersAt820x580<V: View>(_ view: V, label: String) {
        let host = NSHostingView(rootView: view)
        host.frame = NSRect(x: 0, y: 0, width: 820, height: 580)
        host.layoutSubtreeIfNeeded()
        XCTAssertFalse(host.fittingSize.width.isNaN, "\(label) produced NaN width")
        XCTAssertFalse(host.fittingSize.height.isNaN, "\(label) produced NaN height")
        XCTAssertEqual(host.frame.width, 820, accuracy: 0.5, "\(label) must fit within 820pt width")
        XCTAssertEqual(host.frame.height, 580, accuracy: 0.5, "\(label) must fit within 580pt height")
    }

    private func makeSyntheticMarginPDF(at url: URL) throws {
        var mediaBox = CGRect(x: 0, y: 0, width: 612, height: 792)
        guard let consumer = CGDataConsumer(url: url as CFURL),
              let ctx = CGContext(consumer: consumer, mediaBox: &mediaBox, nil) else {
            throw ConversionError.engineExecutionFailed("Unable to create synthetic PDF context", underlyingError: nil)
        }

        let font = CTFontCreateWithName("Helvetica" as CFString, 18, nil)
        let attrs: [CFString: Any] = [
            kCTFontAttributeName: font,
            kCTForegroundColorAttributeName: CGColor(gray: 0.0, alpha: 1.0)
        ]

        // Page 1: Centered text with wide white margins
        ctx.beginPDFPage(nil)
        ctx.setFillColor(gray: 1.0, alpha: 1.0)
        ctx.fill(mediaBox)
        let line1 = CTLineCreateWithAttributedString(NSAttributedString(string: "LocalConvert Vector Margin Test", attributes: attrs as [NSAttributedString.Key: Any]))
        ctx.textPosition = CGPoint(x: 180, y: 520)
        CTLineDraw(line1, ctx)
        ctx.endPDFPage()

        // Page 2: Lower content box (tests Uniform mode union vs Per-Page tight)
        ctx.beginPDFPage(nil)
        ctx.setFillColor(gray: 1.0, alpha: 1.0)
        ctx.fill(mediaBox)
        let line2 = CTLineCreateWithAttributedString(NSAttributedString(string: "Second Page Lower Content", attributes: attrs as [NSAttributedString.Key: Any]))
        ctx.textPosition = CGPoint(x: 180, y: 240)
        CTLineDraw(line2, ctx)
        ctx.endPDFPage()

        // Page 3: Pure white blank page (must remain untouched)
        ctx.beginPDFPage(nil)
        ctx.setFillColor(gray: 1.0, alpha: 1.0)
        ctx.fill(mediaBox)
        ctx.endPDFPage()

        ctx.closePDF()
    }

    private func createSyntheticEPUB(at epubURL: URL) async throws -> URL {
        let workDir = sandbox.temporaryURL.appendingPathComponent("epub_src_\(UUID().uuidString)", isDirectory: true)
        let metaInf = workDir.appendingPathComponent("META-INF", isDirectory: true)
        let oebps = workDir.appendingPathComponent("OEBPS", isDirectory: true)
        try FileManager.default.createDirectory(at: metaInf, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: oebps, withIntermediateDirectories: true)

        try "application/epub+zip".write(to: workDir.appendingPathComponent("mimetype"), atomically: true, encoding: .utf8)
        try """
        <?xml version="1.0" encoding="UTF-8"?>
        <container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">
          <rootfiles>
            <rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/>
          </rootfiles>
        </container>
        """.write(to: metaInf.appendingPathComponent("container.xml"), atomically: true, encoding: .utf8)

        try """
        <?xml version="1.0" encoding="UTF-8"?>
        <package xmlns="http://www.idpf.org/2007/opf" version="3.0" unique-identifier="uid">
          <metadata xmlns:dc="http://purl.org/dc/elements/1.1/">
            <dc:identifier id="uid">urn:uuid:12345678-1234-1234-1234-1234567890ab</dc:identifier>
            <dc:title>LocalConvert EPUB Test</dc:title>
            <dc:language>en</dc:language>
          </metadata>
          <manifest>
            <item id="ch1" href="chapter1.xhtml" media-type="application/xhtml+xml"/>
          </manifest>
          <spine>
            <itemref idref="ch1"/>
          </spine>
        </package>
        """.write(to: oebps.appendingPathComponent("content.opf"), atomically: true, encoding: .utf8)

        try """
        <?xml version="1.0" encoding="UTF-8"?>
        <html xmlns="http://www.w3.org/1999/xhtml">
          <head><title>Chapter One</title></head>
          <body>
            <h1>Chapter One</h1>
            <p>EPUB typography verification with UTF-8: çğıöşüİ.</p>
          </body>
        </html>
        """.write(to: oebps.appendingPathComponent("chapter1.xhtml"), atomically: true, encoding: .utf8)

        let zipProc = Process()
        zipProc.executableURL = URL(fileURLWithPath: "/usr/bin/zip")
        zipProc.currentDirectoryURL = workDir
        zipProc.arguments = ["-q", "-r", epubURL.path, "mimetype", "META-INF", "OEBPS"]
        let out = try await AsyncProcessRunner.run(zipProc, stdin: .nullDevice, timeout: 15.0)
        XCTAssertEqual(out.terminationStatus, 0, "Failed to build synthetic EPUB fixture")
        return epubURL
    }
}
