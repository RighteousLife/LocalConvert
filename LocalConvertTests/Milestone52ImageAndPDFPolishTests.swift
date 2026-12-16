import XCTest
import AppKit
import PDFKit
import CoreGraphics
import CoreText
@testable import LocalConvert

@MainActor
final class Milestone52ImageAndPDFPolishTests: XCTestCase {

    private var tempDir: URL!

    override func setUp() async throws {
        continueAfterFailure = false
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("LocalConvert-M52-Phase3-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        if let tempDir {
            try? FileManager.default.removeItem(at: tempDir)
        }
        tempDir = nil
    }

    // MARK: - Helpers

    private func makeReport(
        sourceURL: URL,
        entries: [ImageCodecComparisonEntry]
    ) -> ImageCodecComparisonReport {
        ImageCodecComparisonReport(
            sourceURL: sourceURL,
            originalBytes: 100_000,
            sourceWidth: 800,
            sourceHeight: 600,
            entries: entries
        )
    }

    private func makeMetrics(bytes: Int64, durationMs: Double) -> ImageCodecComparisonMetrics {
        ImageCodecComparisonMetrics(
            outputBytes: bytes,
            originalBytes: 100_000,
            compressionDeltaPercent: (Double(bytes - 100_000) / 100_000.0) * 100.0,
            encodingDurationMs: durationMs,
            outputWidth: 800,
            outputHeight: 600,
            isLossless: false,
            thumbnailImage: nil
        )
    }

    private func makeScannedTextPDF(at url: URL, text: String?) throws {
        var mediaBox = CGRect(x: 0, y: 0, width: 612, height: 220)
        guard let ctx = CGContext(url as CFURL, mediaBox: &mediaBox, nil) else {
            throw NSError(domain: "M52Phase3", code: 1)
        }

        // Rasterize into an offscreen bitmap so the PDF contains ONLY an image (true scanned PDF)
        let bmpW = 1224
        let bmpH = 440
        let cs = CGColorSpaceCreateDeviceRGB()
        guard let bmpCtx = CGContext(
            data: nil,
            width: bmpW,
            height: bmpH,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: cs,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            throw NSError(domain: "M52Phase3", code: 2)
        }
        bmpCtx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        bmpCtx.fill(CGRect(x: 0, y: 0, width: bmpW, height: bmpH))

        if let text, !text.isEmpty {
            let font = CTFontCreateWithName("Helvetica-Bold" as CFString, 56, nil)
            let attrs: [CFString: Any] = [
                kCTFontAttributeName: font,
                kCTForegroundColorAttributeName: CGColor(red: 0, green: 0, blue: 0, alpha: 1)
            ]
            let attrStr = CFAttributedStringCreate(kCFAllocatorDefault, text as CFString, attrs as CFDictionary)!
            let line = CTLineCreateWithAttributedString(attrStr)
            bmpCtx.textPosition = CGPoint(x: 60, y: 200)
            CTLineDraw(line, bmpCtx)
        }

        guard let raster = bmpCtx.makeImage() else {
            throw NSError(domain: "M52Phase3", code: 3)
        }

        ctx.beginPDFPage(nil)
        ctx.draw(raster, in: mediaBox)
        ctx.endPDFPage()
        ctx.closePDF()
    }

    // MARK: - 1. Image Codec Comparison Sorting & Winner Badges

    func testCodecComparisonSortModesOrderEntriesDeterministically() {
        let src = tempDir.appendingPathComponent("sample.png")
        let report = makeReport(sourceURL: src, entries: [
            ImageCodecComparisonEntry(format: .jxl, status: .success(makeMetrics(bytes: 32_000, durationMs: 42))),
            ImageCodecComparisonEntry(format: .webp, status: .success(makeMetrics(bytes: 28_000, durationMs: 18))),
            ImageCodecComparisonEntry(format: .avif, status: .unavailable(reason: "Unavailable on host")),
            ImageCodecComparisonEntry(format: .png, status: .success(makeMetrics(bytes: 95_000, durationMs: 9))),
            ImageCodecComparisonEntry(format: .jpg, status: .failed(errorMessage: "Encoder error"))
        ])

        XCTAssertEqual(report.smallestSuccessfulEntry?.format, .webp)
        XCTAssertEqual(report.fastestSuccessfulEntry?.format, .png)

        XCTAssertEqual(
            report.sortedEntries(by: .default).map(\.format),
            [.jxl, .webp, .avif, .png, .jpg]
        )
        XCTAssertEqual(
            report.sortedEntries(by: .smallest).map(\.format),
            [.webp, .jxl, .png, .avif, .jpg]
        )
        XCTAssertEqual(
            report.sortedEntries(by: .fastest).map(\.format),
            [.png, .webp, .jxl, .avif, .jpg]
        )
    }

    // MARK: - 2. Image Codec Comparison Source-Switch & Stale-Result Guard

    func testCodecComparisonRejectsStaleCompletionAfterSourceSwitchAndDisappear() async throws {
        let urlA = tempDir.appendingPathComponent("a.png")
        let urlB = tempDir.appendingPathComponent("b.png")

        let reportA = makeReport(sourceURL: urlA, entries: [
            ImageCodecComparisonEntry(format: .webp, status: .success(makeMetrics(bytes: 12_000, durationMs: 10)))
        ])
        let reportB = makeReport(sourceURL: urlB, entries: [
            ImageCodecComparisonEntry(format: .jxl, status: .success(makeMetrics(bytes: 9_000, durationMs: 15)))
        ])

        final class GateBox: @unchecked Sendable {
            var releaseA: CheckedContinuation<Void, Never>?
        }
        let gate = GateBox()

        let controller = ImageCodecComparisonController { url, _, _ in
            if url.lastPathComponent == "a.png" {
                // Intentionally ignore cancellation to prove generation token + source identity guard blocks late results
                await withCheckedContinuation { cont in
                    gate.releaseA = cont
                }
                return reportA
            }
            return reportB
        }

        controller.startComparison(sourceURL: urlA, codecs: [.webp], config: ImageToolboxConfig())
        XCTAssertTrue(controller.isComparing)

        // Wait briefly for evaluator A to reach continuation
        let waitDeadline = Date().addingTimeInterval(2.0)
        while gate.releaseA == nil && Date() < waitDeadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertNotNil(gate.releaseA)

        // Switch source to urlB before A finishes
        controller.handleSourceChange(to: urlB)
        XCTAssertNil(controller.report)
        XCTAssertFalse(controller.isComparing)

        // Start & finish comparison for B
        controller.startComparison(sourceURL: urlB, codecs: [.jxl], config: ImageToolboxConfig())
        let bDeadline = Date().addingTimeInterval(2.0)
        while controller.report == nil && Date() < bDeadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertEqual(controller.report?.sourceURL.lastPathComponent, "b.png")

        // Now allow stale task A to finish late — MUST NOT overwrite B's report!
        gate.releaseA?.resume()
        try await Task.sleep(for: .milliseconds(60))
        XCTAssertEqual(controller.report?.sourceURL.lastPathComponent, "b.png")
        XCTAssertFalse(controller.isComparing)

        // Verify .onDisappear invalidation cancels & blocks late completion
        final class DisappearGate: @unchecked Sendable {
            var release: CheckedContinuation<Void, Never>?
        }
        let disappearGate = DisappearGate()
        let disappearController = ImageCodecComparisonController { _, _, _ in
            await withCheckedContinuation { cont in
                disappearGate.release = cont
            }
            return reportA
        }
        disappearController.startComparison(sourceURL: urlA, codecs: [.webp], config: ImageToolboxConfig())
        let dWait = Date().addingTimeInterval(2.0)
        while disappearGate.release == nil && Date() < dWait {
            try await Task.sleep(for: .milliseconds(10))
        }
        disappearController.cancelAndInvalidate()
        XCTAssertFalse(disappearController.isComparing)
        disappearGate.release?.resume()
        try await Task.sleep(for: .milliseconds(60))
        XCTAssertNil(disappearController.report, "Stale completion after onDisappear must never populate report")
    }

    func testImageComparisonViewAcceptsOnSelectOutputFormatCallback() {
        var selected: FileFormat? = nil
        let view = ImageComparisonView(
            sourceURL: tempDir.appendingPathComponent("src.png"),
            outputFormat: .png,
            config: ImageToolboxConfig(),
            snapshot: nil,
            isLoading: false,
            statusText: "",
            onRefresh: {},
            onCancel: {},
            onSelectOutputFormat: { selected = $0 }
        )
        view.onSelectOutputFormat?(.jxl)
        XCTAssertEqual(selected, .jxl)
    }

    // MARK: - 3. PDF Compression Bloat Fallback Advisory Conditions

    func testPDFCompressBloatFallbackAdvisoryConditions() {
        // Default maximumQuality (avoidBloatedOutput = true, stripMetadata = false, grayscale = false) -> no advisory
        var maxQuality = PDFCompressionOptions.forProfile(.maximumQuality)
        maxQuality.avoidBloatedOutput = true
        maxQuality.stripMetadata = false
        maxQuality.grayscale = false
        XCTAssertNil(PDFCompressOptionsView.bloatFallbackAdvisory(for: maxQuality))

        // Enabling stripMetadata alongside avoidBloatedOutput -> advisory shown
        var stripOpts = maxQuality
        stripOpts.stripMetadata = true
        XCTAssertNotNil(PDFCompressOptionsView.bloatFallbackAdvisory(for: stripOpts))

        // Enabling grayscale alongside avoidBloatedOutput -> advisory shown
        var grayOpts = PDFCompressionOptions.forProfile(.custom)
        grayOpts.strategy = .rasterizePages
        grayOpts.avoidBloatedOutput = true
        grayOpts.stripMetadata = false
        grayOpts.grayscale = true
        XCTAssertNotNil(PDFCompressOptionsView.bloatFallbackAdvisory(for: grayOpts))

        // Disabling avoidBloatedOutput -> no advisory even when stripMetadata & grayscale are enabled
        var noFallback = grayOpts
        noFallback.avoidBloatedOutput = false
        noFallback.stripMetadata = true
        XCTAssertNil(PDFCompressOptionsView.bloatFallbackAdvisory(for: noFallback))
    }

    // MARK: - 4. PDF On-Device Extract & Copy Text (Real OCR, Empty Clipboard Preservation, Stale Guard)

    func testRealOnDeviceExtractTextFromScannedPDFWritesNoFilesToDisk() async throws {
        let scannedURL = tempDir.appendingPathComponent("scanned_hello.pdf")
        try makeScannedTextPDF(at: scannedURL, text: "LOCALCONVERT OCR 2026")

        let beforeFiles = try FileManager.default.contentsOfDirectory(atPath: tempDir.path).sorted()
        let result = try await PDFOCRService.extractText(
            from: scannedURL,
            options: PDFOCROptions(languageCodes: ["en-US"], recognitionLevel: .accurate, renderDPI: 180)
        )
        let afterFiles = try FileManager.default.contentsOfDirectory(atPath: tempDir.path).sorted()

        XCTAssertEqual(beforeFiles, afterFiles, "extractText must not create any temporary or output files in source dir")
        XCTAssertEqual(result.processedPages, 1)
        XCTAssertGreaterThan(result.recognizedCharacters, 0)
        XCTAssertTrue(
            result.extractedText.uppercased().contains("LOCALCONVERT") || result.extractedText.uppercased().contains("2026"),
            "Expected Vision OCR to recognize rendered text, got: \(result.extractedText)"
        )
    }

    func testQuickTextExtractorPreservesClipboardOnEmptyResultAndDistinguishesFromFailure() async throws {
        let blankURL = tempDir.appendingPathComponent("blank.pdf")
        try makeScannedTextPDF(at: blankURL, text: nil)

        var clipboardContents = "ORIGINAL_USER_CLIPBOARD_SENTINEL"
        var writeCount = 0

        let emptyController = PDFQuickTextExtractorController(
            extractor: { url, options, progress in
                try await PDFOCRService.extractText(from: url, options: options, progress: progress)
            },
            clipboardWriter: { text in
                writeCount += 1
                clipboardContents = text
            }
        )

        emptyController.startExtractAndCopy(sourceURL: blankURL, options: .default)
        let deadline = Date().addingTimeInterval(10.0)
        while emptyController.isExtracting && Date() < deadline {
            try await Task.sleep(for: .milliseconds(25))
        }

        XCTAssertEqual(emptyController.state, .empty(pages: 1))
        XCTAssertEqual(writeCount, 0, "Clipboard must NOT be written when OCR finds no text")
        XCTAssertEqual(clipboardContents, "ORIGINAL_USER_CLIPBOARD_SENTINEL")

        // Distinct failure state must also leave clipboard untouched
        let failingController = PDFQuickTextExtractorController(
            extractor: { _, _, _ in
                throw ConversionError.invalidInput("Simulated corrupt PDF")
            },
            clipboardWriter: { text in
                writeCount += 1
                clipboardContents = text
            }
        )
        failingController.startExtractAndCopy(sourceURL: blankURL, options: .default)
        let failDeadline = Date().addingTimeInterval(2.0)
        while failingController.isExtracting && Date() < failDeadline {
            try await Task.sleep(for: .milliseconds(15))
        }

        guard case .failed(let msg) = failingController.state else {
            return XCTFail("Expected .failed state, got \(failingController.state)")
        }
        XCTAssertTrue(msg.contains("Simulated corrupt PDF"))
        XCTAssertEqual(writeCount, 0)
        XCTAssertEqual(clipboardContents, "ORIGINAL_USER_CLIPBOARD_SENTINEL")
    }

    func testQuickTextExtractorBlocksStaleCompletionsAfterSourceSwitchAndDisappear() async throws {
        let urlA = tempDir.appendingPathComponent("docA.pdf")
        let urlB = tempDir.appendingPathComponent("docB.pdf")
        var clipboardContents = "INITIAL_CLIPBOARD"

        final class GateBox: @unchecked Sendable {
            var releaseA: CheckedContinuation<Void, Never>?
        }
        let gate = GateBox()

        let controller = PDFQuickTextExtractorController(
            extractor: { url, _, _ in
                if url.lastPathComponent == "docA.pdf" {
                    await withCheckedContinuation { cont in
                        gate.releaseA = cont
                    }
                    return PDFExtractedTextResult(
                        sourceURL: url,
                        extractedText: "STALE_TEXT_FROM_A",
                        recognizedCharacters: 17,
                        processedPages: 1,
                        totalPages: 1,
                        usedLanguages: ["en-US"],
                        warnings: []
                    )
                }
                return PDFExtractedTextResult(
                    sourceURL: url,
                    extractedText: "FRESH_TEXT_FROM_B",
                    recognizedCharacters: 17,
                    processedPages: 1,
                    totalPages: 1,
                    usedLanguages: ["en-US"],
                    warnings: []
                )
            },
            clipboardWriter: { text in
                clipboardContents = text
            }
        )

        controller.startExtractAndCopy(sourceURL: urlA, options: .default)
        let w1 = Date().addingTimeInterval(2.0)
        while gate.releaseA == nil && Date() < w1 {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertNotNil(gate.releaseA)

        // Switch source to urlB and run B
        controller.handleSourceChange(to: urlB)
        XCTAssertEqual(controller.state, .idle)

        controller.startExtractAndCopy(sourceURL: urlB, options: .default)
        let w2 = Date().addingTimeInterval(2.0)
        while controller.isExtracting && Date() < w2 {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertEqual(controller.state, .copied(characters: 17, pages: 1))
        XCTAssertEqual(clipboardContents, "FRESH_TEXT_FROM_B")

        // Release stale A — must NOT overwrite state or clipboard!
        gate.releaseA?.resume()
        try await Task.sleep(for: .milliseconds(60))
        XCTAssertEqual(clipboardContents, "FRESH_TEXT_FROM_B")
        XCTAssertEqual(controller.state, .copied(characters: 17, pages: 1))

        // Verify onDisappear cancellation blocks late writes
        final class DisappearGate: @unchecked Sendable {
            var release: CheckedContinuation<Void, Never>?
        }
        let dGate = DisappearGate()
        let dController = PDFQuickTextExtractorController(
            extractor: { url, _, _ in
                await withCheckedContinuation { cont in
                    dGate.release = cont
                }
                return PDFExtractedTextResult(
                    sourceURL: url,
                    extractedText: "LATE_AFTER_DISAPPEAR",
                    recognizedCharacters: 20,
                    processedPages: 1,
                    totalPages: 1,
                    usedLanguages: ["en-US"],
                    warnings: []
                )
            },
            clipboardWriter: { text in
                clipboardContents = text
            }
        )
        dController.startExtractAndCopy(sourceURL: urlA, options: .default)
        let w3 = Date().addingTimeInterval(2.0)
        while dGate.release == nil && Date() < w3 {
            try await Task.sleep(for: .milliseconds(10))
        }
        dController.cancelAndInvalidate()
        XCTAssertEqual(dController.state, .idle)
        dGate.release?.resume()
        try await Task.sleep(for: .milliseconds(60))
        XCTAssertEqual(dController.state, .idle)
        XCTAssertEqual(clipboardContents, "FRESH_TEXT_FROM_B", "Stale completion after onDisappear must never overwrite clipboard")
    }
}
