import XCTest
import PDFKit
import CoreGraphics
import CoreText
import CryptoKit
import Darwin
@testable import LocalConvert

@MainActor
final class Milestone50PDFAndDocumentToolsTests: XCTestCase {

    private var sandbox: TestSandbox!

    override func setUp() async throws {
        continueAfterFailure = false
        sandbox = try TestSandbox(runID: "M50-Phase4-PDF-\(UUID().uuidString)")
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

    private func makeVectorPDF(
        named name: String,
        pages: [(text: String, size: CGSize)],
        title: String? = nil,
        author: String? = nil,
        addAnnotationOnPage: Int? = nil
    ) throws -> URL {
        let url = sandbox.documentsURL.appendingPathComponent(name)
        var info: [CFString: Any] = [:]
        if let title { info[kCGPDFContextTitle] = title }
        if let author { info[kCGPDFContextAuthor] = author }
        info[kCGPDFContextCreator] = "LocalConvert M50 Test Suite"

        var defaultBox = CGRect(origin: .zero, size: pages.first?.size ?? CGSize(width: 612, height: 792))
        guard let ctx = CGContext(url as CFURL, mediaBox: &defaultBox, info as CFDictionary) else {
            throw NSError(domain: "M50Phase4Tests", code: 1)
        }
        let font = CTFontCreateWithName("Helvetica" as CFString, 18, nil)

        for entry in pages {
            autoreleasepool {
                var box = CGRect(origin: .zero, size: entry.size)
                let pageInfo: [CFString: Any] = [
                    kCGPDFContextMediaBox: Data(bytes: &box, count: MemoryLayout<CGRect>.size) as CFData
                ]
                ctx.beginPDFPage(pageInfo as CFDictionary)
                ctx.setFillColor(.white)
                ctx.fill(box)
                let attr = NSAttributedString(string: entry.text, attributes: [.font: font])
                let line = CTLineCreateWithAttributedString(attr)
                ctx.textPosition = CGPoint(x: 48, y: entry.size.height - 80)
                CTLineDraw(line, ctx)
                ctx.endPDFPage()
            }
        }
        ctx.closePDF()

        if let annPageIdx = addAnnotationOnPage, let doc = PDFDocument(url: url), let page = doc.page(at: annPageIdx) {
            let note = PDFAnnotation(bounds: CGRect(x: 40, y: 40, width: 140, height: 40), forType: .freeText, withProperties: nil)
            note.contents = "M50-Annotation-Marker"
            page.addAnnotation(note)
            XCTAssertTrue(doc.write(to: url))
        }
        return url
    }

    private func sha256Hex(_ url: URL) throws -> String {
        let data = try Data(contentsOf: url, options: .mappedIfSafe)
        return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    private func physFootprintMB() -> Double {
        var vmInfo = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size) / 4
        let kr = withUnsafeMutablePointer(to: &vmInfo) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        guard kr == KERN_SUCCESS else { return 0 }
        return Double(vmInfo.phys_footprint) / (1024.0 * 1024.0)
    }

    // MARK: - Group 8: PDF Extraction Tests

    func testPDFExtractionOrderPreservationStrictValidationAndSourceProtection() async throws {
        let letter = CGSize(width: 612, height: 792)
        let src = try makeVectorPDF(
            named: "extract_src.pdf",
            pages: (1...6).map { ("EXTRACT_PAGE_\($0)", letter) },
            title: "Extraction Source"
        )
        let sourceSHA = try sha256Hex(src)

        // 1. Single & range parsing preserving exact requested order: "5,1-2,4" -> [5, 1, 2, 4]
        let parsed = try PageRangeParser.parseStrict("5, 1-2, 4", maxPages: 6)
        XCTAssertEqual(parsed, [5, 1, 2, 4])

        let outURL = sandbox.outputsURL.appendingPathComponent("extracted_ordered.pdf")
        let res = try await PDFPageManagementService.extractPages(
            input: src,
            pageRanges: "5,1-2,4",
            outputURL: outURL,
            progress: { _ in }
        )
        XCTAssertEqual(res.pageCount, 4)

        let outDoc = try XCTUnwrap(PDFDocument(url: outURL))
        XCTAssertEqual(outDoc.pageCount, 4)
        XCTAssertTrue(outDoc.page(at: 0)?.string?.contains("EXTRACT_PAGE_5") == true)
        XCTAssertTrue(outDoc.page(at: 1)?.string?.contains("EXTRACT_PAGE_1") == true)
        XCTAssertTrue(outDoc.page(at: 2)?.string?.contains("EXTRACT_PAGE_2") == true)
        XCTAssertTrue(outDoc.page(at: 3)?.string?.contains("EXTRACT_PAGE_4") == true)

        // Zero lingering same-directory temp staging files
        let outEntries = try FileManager.default.contentsOfDirectory(atPath: sandbox.outputsURL.path)
        XCTAssertFalse(outEntries.contains(where: { $0.hasPrefix(".localconvert_pdf_stage_") }))

        // 2. Strict rejection of empty, invalid, reversed, out-of-bounds, and duplicate ranges
        let badRanges = ["", "   ", "abc", "1,,3", "4-2", "0", "7", "1,1", "1-3,2-4"]
        for bad in badRanges {
            let badOut = sandbox.outputsURL.appendingPathComponent("bad_\(UUID().uuidString).pdf")
            do {
                _ = try await PDFPageManagementService.extractPages(
                    input: src,
                    pageRanges: bad,
                    outputURL: badOut,
                    progress: { _ in }
                )
                XCTFail("Expected invalid range '\(bad)' to throw")
            } catch ConversionError.invalidInput {
                XCTAssertFalse(FileManager.default.fileExists(atPath: badOut.path))
            }
        }

        // 3. Source-overwrite protection (direct + symlink)
        let symlink = sandbox.temporaryURL.appendingPathComponent("extract_symlink.pdf")
        try FileManager.default.createSymbolicLink(at: symlink, withDestinationURL: src)
        for forbiddenTarget in [src, symlink] {
            do {
                _ = try await PDFPageManagementService.extractPages(
                    input: src,
                    pageRanges: "1-2",
                    outputURL: forbiddenTarget,
                    progress: { _ in }
                )
                XCTFail("Expected source overwrite attempt at \(forbiddenTarget.lastPathComponent) to throw")
            } catch ConversionError.invalidInput {
                // Expected
            }
        }
        XCTAssertEqual(try sha256Hex(src), sourceSHA, "Source PDF must remain byte-identical")
    }

    // MARK: - Group 9: PDF Merge Tests

    func testPDFMergeOrderMetadataDuplicateSourceMergeAndSourceOverwriteProtection() async throws {
        let letter = CGSize(width: 612, height: 792)
        let pdfA = try makeVectorPDF(
            named: "merge_a.pdf",
            pages: [("MERGE_A_1", letter), ("MERGE_A_2", letter)],
            title: "Merge Title A",
            author: "LocalConvert Author"
        )
        let pdfB = try makeVectorPDF(
            named: "merge_b.pdf",
            pages: [("MERGE_B_1", letter)],
            title: "Merge Title B"
        )
        let shaA = try sha256Hex(pdfA)
        let shaB = try sha256Hex(pdfB)

        // 1. Standard merge preserving exact order & primary metadata
        let mergedAB = sandbox.outputsURL.appendingPathComponent("merged_ab.pdf")
        let abRes = try await PDFPageManagementService.merge(inputs: [pdfA, pdfB], outputURL: mergedAB, progress: { _ in })
        XCTAssertEqual(abRes.pageCount, 3)
        let abDoc = try XCTUnwrap(PDFDocument(url: mergedAB))
        XCTAssertTrue(abDoc.page(at: 0)?.string?.contains("MERGE_A_1") == true)
        XCTAssertTrue(abDoc.page(at: 1)?.string?.contains("MERGE_A_2") == true)
        XCTAssertTrue(abDoc.page(at: 2)?.string?.contains("MERGE_B_1") == true)
        XCTAssertEqual(abDoc.documentAttributes?[PDFDocumentAttribute.titleAttribute] as? String, "Merge Title A")
        XCTAssertEqual(abDoc.documentAttributes?[PDFDocumentAttribute.authorAttribute] as? String, "LocalConvert Author")

        // 2. Same source file merged multiple times safely ([pdfA, pdfA, pdfA] -> 6 pages)
        let mergedTriple = sandbox.outputsURL.appendingPathComponent("merged_same_3x.pdf")
        let tripleRes = try await PDFPageManagementService.merge(
            inputs: [pdfA, pdfA, pdfA],
            outputURL: mergedTriple,
            progress: { _ in }
        )
        XCTAssertEqual(tripleRes.pageCount, 6)
        let tripleDoc = try XCTUnwrap(PDFDocument(url: mergedTriple))
        XCTAssertEqual(tripleDoc.pageCount, 6)
        for repeatIdx in 0..<3 {
            XCTAssertTrue(tripleDoc.page(at: repeatIdx * 2)?.string?.contains("MERGE_A_1") == true)
            XCTAssertTrue(tripleDoc.page(at: repeatIdx * 2 + 1)?.string?.contains("MERGE_A_2") == true)
        }

        // 3. Source-overwrite prevention on merge target
        do {
            _ = try await PDFPageManagementService.merge(inputs: [pdfA, pdfB], outputURL: pdfB, progress: { _ in })
            XCTFail("Expected merge overwrite of source PDF B to be rejected")
        } catch ConversionError.invalidInput {
            // Expected
        }
        XCTAssertEqual(try sha256Hex(pdfA), shaA)
        XCTAssertEqual(try sha256Hex(pdfB), shaB)
    }

    // MARK: - Group 10: PDF Reorder Tests

    func testPDFReorderPreservesOrderContentAnnotationsAndRejectsInvalidIndices() async throws {
        let letter = CGSize(width: 612, height: 792)
        let src = try makeVectorPDF(
            named: "reorder_src.pdf",
            pages: [
                ("REORDER_P1", letter),
                ("REORDER_P2", letter),
                ("REORDER_P3", letter),
                ("REORDER_P4", letter)
            ],
            addAnnotationOnPage: 1 // page 2 (0-based index 1) has an annotation
        )

        let reorderedURL = sandbox.outputsURL.appendingPathComponent("reordered.pdf")
        let res = try await PDFPageManagementService.reorderPages(
            input: src,
            orderedOneBasedIndices: [4, 2, 1, 3],
            outputURL: reorderedURL,
            progress: { _ in }
        )
        XCTAssertEqual(res.pageCount, 4)

        let doc = try XCTUnwrap(PDFDocument(url: reorderedURL))
        XCTAssertEqual(doc.pageCount, 4)
        XCTAssertTrue(doc.page(at: 0)?.string?.contains("REORDER_P4") == true)
        XCTAssertTrue(doc.page(at: 1)?.string?.contains("REORDER_P2") == true)
        XCTAssertTrue(doc.page(at: 2)?.string?.contains("REORDER_P1") == true)
        XCTAssertTrue(doc.page(at: 3)?.string?.contains("REORDER_P3") == true)

        // Annotation originally on page 2 is now at index 1
        let movedAnnotations = doc.page(at: 1)?.annotations ?? []
        XCTAssertTrue(movedAnnotations.contains(where: { $0.contents == "M50-Annotation-Marker" }))

        // Invalid reorder inputs rejected (empty, out-of-bounds, duplicates)
        for badOrder in [[], [1, 5], [1, 2, 2]] {
            do {
                _ = try await PDFPageManagementService.reorderPages(
                    input: src,
                    orderedOneBasedIndices: badOrder,
                    outputURL: sandbox.outputsURL.appendingPathComponent("bad_reorder_\(UUID().uuidString).pdf"),
                    progress: { _ in }
                )
                XCTFail("Expected invalid reorder indices \(badOrder) to throw")
            } catch ConversionError.invalidInput {
                // Expected
            }
        }
    }

    // MARK: - Group 11: Document Inspection & Large Multi-Page Memory Bounds Tests

    func testDocumentInspectionMetadataTextThumbnailEncryptedCorruptAndLargePDFMemoryBounds() async throws {
        // 1. Standard multi-page PDF inspection (dimensions, metadata, text extraction, thumbnail)
        let samplePDF = try makeVectorPDF(
            named: "inspect_sample.pdf",
            pages: [
                ("Hello LocalConvert Quick Inspection Page One", CGSize(width: 612, height: 792)),
                ("Landscape Slide Page Two Content", CGSize(width: 792, height: 612))
            ],
            title: "Quarterly Architecture Brief",
            author: "LocalConvert QA"
        )

        let report = try PDFDocumentInspector.inspect(url: samplePDF)
        XCTAssertEqual(report.pageCount, 2)
        XCTAssertTrue(report.pageDimensionsSummary.contains("612×792 pt"))
        XCTAssertTrue(report.pageDimensionsSummary.contains("792×612 pt"))
        XCTAssertEqual(report.title, "Quarterly Architecture Brief")
        XCTAssertEqual(report.author, "LocalConvert QA")
        XCTAssertFalse(report.isEncrypted)
        XCTAssertTrue(report.hasExtractableText)
        XCTAssertGreaterThan(report.sampledTextCharacterCount, 20)
        XCTAssertTrue(report.extractedTextSample?.contains("Quarterly") == false || report.extractedTextSample != nil)
        XCTAssertTrue(report.extractedTextSample?.contains("Hello LocalConvert") == true)

        let thumb = try PDFDocumentInspector.renderPageThumbnail(url: samplePDF, pageIndex: 0, maxPixelDimension: 200)
        XCTAssertGreaterThan(thumb.width, 100)
        XCTAssertLessThanOrEqual(max(thumb.width, thumb.height), 200)

        // 2. Encrypted PDF handling (locked without password; unlocked with valid password)
        let encryptedURL = sandbox.documentsURL.appendingPathComponent("encrypted_doc.pdf")
        let srcDoc = try XCTUnwrap(PDFDocument(url: samplePDF))
        XCTAssertTrue(srcDoc.write(to: encryptedURL, withOptions: [
            .userPasswordOption: "secret123",
            .ownerPasswordOption: "owner456"
        ]))

        let lockedReport = try PDFDocumentInspector.inspect(url: encryptedURL)
        XCTAssertTrue(lockedReport.isEncrypted)
        XCTAssertTrue(lockedReport.isLocked)
        XCTAssertFalse(lockedReport.hasExtractableText)

        // Wrong password throws clear error
        XCTAssertThrowsError(try PDFDocumentInspector.inspect(url: encryptedURL, password: "wrong"))

        // Correct password unlocks full inspection and thumbnail
        let unlockedReport = try PDFDocumentInspector.inspect(url: encryptedURL, password: "secret123")
        XCTAssertTrue(unlockedReport.isEncrypted)
        XCTAssertFalse(unlockedReport.isLocked)
        XCTAssertEqual(unlockedReport.pageCount, 2)
        XCTAssertTrue(unlockedReport.hasExtractableText)
        let unlockedThumb = try PDFDocumentInspector.renderPageThumbnail(url: encryptedURL, pageIndex: 0, maxPixelDimension: 180, password: "secret123")
        XCTAssertGreaterThan(unlockedThumb.width, 80)

        // 3. Corrupt PDF handling
        let corruptURL = sandbox.documentsURL.appendingPathComponent("corrupt_doc.pdf")
        try Data("%PDF-1.7\nCORRUPT_GARBAGE_BYTES".utf8).write(to: corruptURL)
        XCTAssertThrowsError(try PDFDocumentInspector.inspect(url: corruptURL))
        XCTAssertThrowsError(try PDFDocumentInspector.renderPageThumbnail(url: corruptURL))

        // 4. Large 120-page PDF memory-bounded inspection, thumbnailing & extraction
        let largePDF = try makeVectorPDF(
            named: "large_120p.pdf",
            pages: (1...120).map { ("Large Document Bounded Memory Page \($0) payload text", CGSize(width: 612, height: 792)) },
            title: "120-Page Stress PDF"
        )
        let memBefore = physFootprintMB()
        let largeReport = try PDFDocumentInspector.inspect(url: largePDF)
        XCTAssertEqual(largeReport.pageCount, 120)
        XCTAssertLessThanOrEqual(largeReport.textSampledPageCount, 12, "Text inspection must remain page-bounded on huge PDFs")
        XCTAssertTrue(largeReport.hasExtractableText)
        _ = try PDFDocumentInspector.renderPageThumbnail(url: largePDF, pageIndex: 0, maxPixelDimension: 160)
        let largeExtractOut = sandbox.outputsURL.appendingPathComponent("large_extract.pdf")
        let largeExtract = try await PDFPageManagementService.extractPages(
            input: largePDF,
            pageRanges: "1-5,118-120",
            outputURL: largeExtractOut,
            progress: { _ in }
        )
        XCTAssertEqual(largeExtract.pageCount, 8)
        let memAfter = physFootprintMB()
        let memDeltaMB = memAfter - memBefore
        XCTAssertLessThan(memDeltaMB, 200.0, "Large 120-page PDF inspection + extract memory delta should remain bounded (delta=\(String(format: "%.1f", memDeltaMB)) MB)")
    }
}
