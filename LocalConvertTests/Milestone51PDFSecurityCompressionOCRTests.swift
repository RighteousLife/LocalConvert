import XCTest
import PDFKit
import CoreGraphics
import CoreText
import AppKit
import ImageIO
import UniformTypeIdentifiers
@testable import LocalConvert

final class Milestone51PDFSecurityCompressionOCRTests: XCTestCase {

    private var sandbox: TestSandbox!

    override func setUp() async throws {
        continueAfterFailure = false
        sandbox = try TestSandbox(runID: "M51-Phase3-PDFSecCompOCR-\(UUID().uuidString)")
        OutputReservationCoordinator.clearReservedOutputURLs()
    }

    override func tearDown() async throws {
        OutputReservationCoordinator.clearReservedOutputURLs()
        if let sandbox {
            if case .failure(let error) = sandbox.cleanup() {
                XCTFail("TestSandbox cleanup failed: \(error.localizedDescription)")
            }
        }
        sandbox = nil
    }

    // MARK: - Helpers

    private func makeVectorPDF(named name: String, text: String = "LocalConvert Milestone 51 PDF") throws -> URL {
        let url = sandbox.documentsURL.appendingPathComponent(name)
        var box = CGRect(x: 0, y: 0, width: 612, height: 792)
        guard let ctx = CGContext(url as CFURL, mediaBox: &box, nil) else {
            throw NSError(domain: "M51Phase3", code: 1)
        }
        ctx.beginPDFPage(nil)
        ctx.setFillColor(.white)
        ctx.fill(box)
        let attr = NSAttributedString(
            string: text,
            attributes: [
                .font: NSFont.systemFont(ofSize: 24, weight: .semibold),
                .foregroundColor: NSColor.black
            ]
        )
        let line = CTLineCreateWithAttributedString(attr)
        ctx.textPosition = CGPoint(x: 72, y: 680)
        CTLineDraw(line, ctx)
        ctx.endPDFPage()
        ctx.closePDF()
        return url
    }

    private func makeImageHeavyPDF(named name: String) throws -> URL {
        let url = sandbox.documentsURL.appendingPathComponent(name)
        var box = CGRect(x: 0, y: 0, width: 612, height: 792)
        guard let ctx = CGContext(url as CFURL, mediaBox: &box, nil) else {
            throw NSError(domain: "M51Phase3", code: 2)
        }
        // Create a noisy 1200x1600 uncompressed raster image so downsampling shrinks dramatically
        let w = 1200, h = 1600
        var pixels = [UInt8](repeating: 0, count: w * h * 4)
        var seed: UInt32 = 0x12345678
        for i in stride(from: 0, to: pixels.count, by: 4) {
            seed = seed &* 1664525 &+ 1013904223
            pixels[i] = UInt8((seed >> 24) & 0xFF)
            pixels[i + 1] = UInt8((seed >> 16) & 0xFF)
            pixels[i + 2] = UInt8((seed >> 8) & 0xFF)
            pixels[i + 3] = 255
        }
        let cs = CGColorSpace(name: CGColorSpace.sRGB)!
        guard let bmp = CGContext(
            data: &pixels,
            width: w,
            height: h,
            bitsPerComponent: 8,
            bytesPerRow: w * 4,
            space: cs,
            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        ),
        let img = bmp.makeImage() else {
            throw NSError(domain: "M51Phase3", code: 3)
        }
        ctx.beginPDFPage(nil)
        ctx.draw(img, in: box)
        ctx.endPDFPage()
        ctx.closePDF()
        return url
    }

    private func renderSyntheticTextCGImage(lines: [String], width: Int = 1000, height: Int = 400) throws -> CGImage {
        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: width,
            pixelsHigh: height,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .calibratedRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ) else {
            throw NSError(domain: "M51Phase3", code: 4)
        }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        NSColor.white.setFill()
        NSRect(x: 0, y: 0, width: width, height: height).fill()

        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 44, weight: .bold),
            .foregroundColor: NSColor.black
        ]
        var y = CGFloat(height) - 110
        for line in lines {
            NSAttributedString(string: line, attributes: attrs)
                .draw(at: NSPoint(x: 60, y: y))
            y -= 78
        }
        NSGraphicsContext.restoreGraphicsState()
        guard let cg = rep.cgImage else {
            throw NSError(domain: "M51Phase3", code: 5)
        }
        return cg
    }

    private func writeImage(_ cgImage: CGImage, format: FileFormat, named name: String) throws -> URL {
        let url = sandbox.documentsURL.appendingPathComponent(name)
        let data = try ImageProcessor.encodeToMemory(
            cgImage: cgImage,
            format: format,
            quality: 0.92,
            lossless: format == .png,
            sourceProperties: nil,
            preserveMetadata: false
        )
        try data.write(to: url, options: .atomic)
        return url
    }

    private func makeScannedAndBlankTwoPagePDF(scannedImage: CGImage, named name: String) throws -> URL {
        let url = sandbox.documentsURL.appendingPathComponent(name)
        var box = CGRect(x: 0, y: 0, width: 612, height: 300)
        guard let ctx = CGContext(url as CFURL, mediaBox: &box, nil) else {
            throw NSError(domain: "M51Phase3", code: 6)
        }
        // Page 1: rasterized text image (no vector text layer)
        ctx.beginPDFPage(nil)
        ctx.setFillColor(.white)
        ctx.fill(box)
        ctx.draw(scannedImage, in: box)
        ctx.endPDFPage()

        // Page 2: pure blank white page
        ctx.beginPDFPage(nil)
        ctx.setFillColor(.white)
        ctx.fill(box)
        ctx.endPDFPage()

        ctx.closePDF()
        return url
    }

    // MARK: - 1. PDF Security: Encryption, Permissions, Wrong Password & Symlink Overwrite Protection

    func testPDFSecurityEncryptPermissionsDecryptWrongPasswordAndSymlinkSourceProtection() throws {
        let sourcePDF = try makeVectorPDF(named: "contract.pdf", text: "Confidential Agreement 2026")
        let encryptedPDF = sandbox.outputsURL.appendingPathComponent("contract_locked.pdf")
        let decryptedPDF = sandbox.outputsURL.appendingPathComponent("contract_unlocked.pdf")

        // Symlink pointing to sourcePDF MUST be rejected as source overwrite
        let symlinkURL = sandbox.outputsURL.appendingPathComponent("contract_alias.pdf")
        try FileManager.default.createSymbolicLink(at: symlinkURL, withDestinationURL: sourcePDF)
        var overwriteOpts = PDFSecurityOptions()
        overwriteOpts.mode = .encrypt
        overwriteOpts.userPassword = "user123"
        overwriteOpts.ownerPassword = "owner456"
        XCTAssertThrowsError(try PDFSecurityService.applySecurity(inputURL: sourcePDF, outputURL: symlinkURL, options: overwriteOpts))

        // Encrypt with explicit restricted permissions
        var encryptOpts = PDFSecurityOptions()
        encryptOpts.mode = .encrypt
        encryptOpts.userPassword = "user123"
        encryptOpts.ownerPassword = "owner456"
        encryptOpts.allowPrinting = false
        encryptOpts.allowHighQualityPrinting = false
        encryptOpts.allowCopying = false
        encryptOpts.allowDocumentChanges = false

        let encResult = try PDFSecurityService.applySecurity(inputURL: sourcePDF, outputURL: encryptedPDF, options: encryptOpts)
        XCTAssertTrue(encResult.isEncrypted)

        let lockedDoc = try XCTUnwrap(PDFDocument(url: encryptedPDF))
        XCTAssertTrue(lockedDoc.isEncrypted)
        XCTAssertTrue(lockedDoc.isLocked)
        XCTAssertFalse(lockedDoc.unlock(withPassword: "wrong_password"))
        XCTAssertTrue(lockedDoc.unlock(withPassword: "user123"))
        XCTAssertFalse(lockedDoc.allowsPrinting)
        XCTAssertFalse(lockedDoc.allowsCopying)

        // Wrong password decrypt must fail cleanly with structured error
        var wrongDecrypt = PDFSecurityOptions()
        wrongDecrypt.mode = .decrypt
        wrongDecrypt.currentPassword = "bad_password"
        XCTAssertThrowsError(try PDFSecurityService.applySecurity(inputURL: encryptedPDF, outputURL: decryptedPDF, options: wrongDecrypt))

        // Owner password decrypt succeeds and strips encryption completely
        var okDecrypt = PDFSecurityOptions()
        okDecrypt.mode = .decrypt
        okDecrypt.currentPassword = "owner456"
        let decResult = try PDFSecurityService.applySecurity(inputURL: encryptedPDF, outputURL: decryptedPDF, options: okDecrypt)
        XCTAssertFalse(decResult.isEncrypted)

        let unlockedDoc = try XCTUnwrap(PDFDocument(url: decryptedPDF))
        XCTAssertFalse(unlockedDoc.isEncrypted)
        XCTAssertFalse(unlockedDoc.isLocked)
        XCTAssertEqual(unlockedDoc.pageCount, 1)
    }

    // MARK: - 2. Smart PDF Compression: Downsampling Savings & Honest Anti-Bloat Guard

    func testPDFSmartCompressionDownsamplesImageHeavyPDFAndGuardsAgainstBloat() async throws {
        // 1. Image-heavy PDF shrinks dramatically under .smallFile preset
        let heavyPDF = try makeImageHeavyPDF(named: "heavy_scan.pdf")
        let compressedOut = sandbox.outputsURL.appendingPathComponent("heavy_scan_small.pdf")
        let smallOpts = PDFCompressionOptions.forProfile(.smallFile)
        let heavyResult = try await PDFCompressionService.compress(
            inputURL: heavyPDF,
            outputURL: compressedOut,
            options: smallOpts
        ) { _ in }
        XCTAssertTrue(heavyResult.validatedReadable)
        XCTAssertEqual(heavyResult.pageCount, 1)
        XCTAssertLessThan(heavyResult.compressedBytes, heavyResult.originalBytes)
        XCTAssertGreaterThan(heavyResult.reductionPercent, 25.0)

        // 2. Tiny compact vector PDF rasterized at high DPI would bloat -> avoidBloatedOutput preserves original bytes + advisory
        let tinyPDF = try makeVectorPDF(named: "tiny_vector.pdf", text: "Hi")
        let tinyOut = sandbox.outputsURL.appendingPathComponent("tiny_vector_opt.pdf")
        var bloatOpts = PDFCompressionOptions(
            profile: .custom,
            strategy: .rasterizePages,
            targetDPI: 240.0,
            imageQuality: 0.95,
            imageCodec: .jpeg,
            stripMetadata: false,
            grayscale: false,
            avoidBloatedOutput: true
        )
        let bloatResult = try await PDFCompressionService.compress(
            inputURL: tinyPDF,
            outputURL: tinyOut,
            options: bloatOpts
        ) { _ in }
        XCTAssertTrue(bloatResult.didIncreaseSize)
        XCTAssertTrue(bloatResult.keptOriginalDueToBloat)
        XCTAssertEqual(bloatResult.compressedBytes, bloatResult.originalBytes)
        let rawSizeStr = ByteCountFormatter.string(fromByteCount: bloatResult.rawCompressedBytes ?? 0, countStyle: .file)
        let origSizeStr = ByteCountFormatter.string(fromByteCount: bloatResult.originalBytes, countStyle: .file)
        let expectedWarning = String(
            localized: "Compressed output (\(rawSizeStr)) was larger than the original (\(origSizeStr)); preserved original PDF bytes to avoid file bloat."
        )
        XCTAssertTrue(bloatResult.warnings.contains(expectedWarning))

        // Same-file overwrite protection via symlink
        let alias = sandbox.outputsURL.appendingPathComponent("tiny_alias.pdf")
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: tinyPDF)
        bloatOpts.avoidBloatedOutput = false
        do {
            _ = try await PDFCompressionService.compress(inputURL: tinyPDF, outputURL: alias, options: bloatOpts) { _ in }
            XCTFail("Expected source-overwrite rejection via symlink")
        } catch {
            // Expected
        }
    }

    // MARK: - 3. Local Apple Vision OCR: Standalone Images (PNG/WebP/JXL), Scanned PDF, Markdown/TXT Atomic Export & Cancellation

    func testLocalVisionOCROnStandaloneImagesAndMultiPageScannedPDFWithAtomicExportAndCancellation() async throws {
        let textCG = try renderSyntheticTextCGImage(lines: [
            "LOCALCONVERT STUDIO 2026",
            "ISTANBUL MERHABA DUNYA"
        ])
        let pngURL = try writeImage(textCG, format: .png, named: "ocr_sample.png")
        let jxlURL = try writeImage(textCG, format: .jxl, named: "ocr_sample.jxl")

        var ocrOpts = PDFOCROptions.default
        ocrOpts.languageCodes = ["en-US", "tr-TR"]
        ocrOpts.recognitionLevel = .accurate
        ocrOpts.usesLanguageCorrection = true
        ocrOpts.exportExtractedTextSidecar = true
        ocrOpts.sidecarFormat = .markdown

        // 1. Standalone PNG -> atomic .txt export
        let pngTxtOut = sandbox.outputsURL.appendingPathComponent("ocr_sample.txt")
        let pngRes = try await PDFOCRService.recognizeImage(
            inputURL: pngURL,
            outputTextURL: pngTxtOut,
            format: .plainText,
            options: ocrOpts
        )
        XCTAssertEqual(pngRes.outputTextURL?.standardizedFileURL, pngTxtOut.standardizedFileURL)
        XCTAssertTrue(pngRes.extractedText.uppercased().contains("LOCALCONVERT"), "Recognized text: \(pngRes.extractedText)")
        XCTAssertTrue(pngRes.extractedText.uppercased().contains("ISTANBUL"), "Recognized text: \(pngRes.extractedText)")
        XCTAssertEqual(try String(contentsOf: pngTxtOut, encoding: .utf8), pngRes.extractedText)

        // 2. Standalone JXL (routed through ImageProcessingService / JPEGXLCodec!) -> atomic .md export
        let jxlMdOut = sandbox.outputsURL.appendingPathComponent("ocr_sample.md")
        let jxlRes = try await PDFOCRService.recognizeImage(
            inputURL: jxlURL,
            outputTextURL: jxlMdOut,
            format: .markdown,
            options: ocrOpts
        )
        XCTAssertTrue(jxlRes.extractedText.hasPrefix("# ocr_sample"))
        XCTAssertTrue(jxlRes.extractedText.uppercased().contains("LOCALCONVERT"))
        XCTAssertEqual(try String(contentsOf: jxlMdOut, encoding: .utf8), jxlRes.extractedText)

        // Source-overwrite rejection on standalone image OCR
        do {
            _ = try await PDFOCRService.recognizeImage(inputURL: pngURL, outputTextURL: pngURL, format: .plainText, options: ocrOpts)
            XCTFail("Expected source-overwrite rejection")
        } catch {
            // Expected
        }

        // 3. Multi-page scanned PDF (Page 1 text image + Page 2 blank page) with Markdown sidecar
        let scannedPDF = try makeScannedAndBlankTwoPagePDF(scannedImage: textCG, named: "scanned_doc.pdf")
        let ocrPDFOut = sandbox.outputsURL.appendingPathComponent("scanned_doc_ocr.pdf")
        let ocrMdSidecar = sandbox.outputsURL.appendingPathComponent("scanned_doc_ocr.md")
        let pdfOCRRes = try await PDFOCRService.runOCR(
            inputURL: scannedPDF,
            outputPDFURL: ocrPDFOut,
            sidecarTextURL: ocrMdSidecar,
            options: ocrOpts
        ) { _ in }

        XCTAssertEqual(pdfOCRRes.processedPages, 2)
        XCTAssertEqual(pdfOCRRes.skippedPages, 0)
        XCTAssertTrue(FileManager.default.fileExists(atPath: ocrPDFOut.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: ocrMdSidecar.path))
        let mdContents = try String(contentsOf: ocrMdSidecar, encoding: .utf8)
        XCTAssertTrue(mdContents.contains("## Page 1"))
        XCTAssertTrue(mdContents.uppercased().contains("LOCALCONVERT"))
        XCTAssertTrue(pdfOCRRes.warnings.contains { $0.contains("Page 2") }, "Blank page should emit clean warning without crashing")

        // Verify zero leftover hidden temp files in outputsURL
        let remainingEntries = try FileManager.default.contentsOfDirectory(atPath: sandbox.outputsURL.path)
        XCTAssertFalse(remainingEntries.contains { $0.hasPrefix(".LocalConvert-") }, "Leftover temp files found: \(remainingEntries)")

        // 4. Cancellation safety
        let cancelledOut = sandbox.outputsURL.appendingPathComponent("cancelled_ocr.pdf")
        let task = Task {
            try await PDFOCRService.runOCR(inputURL: scannedPDF, outputPDFURL: cancelledOut, options: ocrOpts) { _ in }
        }
        task.cancel()
        do {
            _ = try await task.value
            XCTFail("Expected CancellationError")
        } catch is CancellationError {
            XCTAssertFalse(FileManager.default.fileExists(atPath: cancelledOut.path))
        }
    }
}
