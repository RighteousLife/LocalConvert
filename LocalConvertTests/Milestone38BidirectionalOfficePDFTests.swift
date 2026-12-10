import XCTest
import AppKit
import CoreGraphics
import PDFKit
import SwiftUI
import UniformTypeIdentifiers
@testable import LocalConvert

@MainActor
final class Milestone38BidirectionalOfficePDFTests: XCTestCase {

    private var sandbox: TestSandbox!
    private var previousAppState: AppState?

    override func setUp() async throws {
        continueAfterFailure = false
        previousAppState = AppState.shared
        sandbox = try TestSandbox(runID: "M38-OfficePDF-\(UUID().uuidString)")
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

    // MARK: - 1. OOXML .odttf XOR De-Obfuscation & Path Traversal Guard

    func testOOXMLEmbeddedFontExtractorDeobfuscatesODTTFAndRejectsTraversal() async throws {
        let guid = "12345678-9ABC-DEF0-1234-56789ABCDEF0"
        // Valid TrueType SFNT magic bytes + body (> 32 bytes)
        var originalTTF = Data([0x00, 0x01, 0x00, 0x00, 0x00, 0x0A, 0x00, 0x80, 0x00, 0x03, 0x00, 0x20])
        originalTTF.append(Data(repeating: 0x42, count: 52))
        XCTAssertTrue(OOXMLEmbeddedFontExtractor.isValidFontMagicBytes(originalTTF))

        // ECMA-376 XOR obfuscation is its own inverse
        let obfuscated = try XCTUnwrap(OOXMLEmbeddedFontExtractor.deobfuscateODTTF(originalTTF, guidString: guid))
        XCTAssertFalse(OOXMLEmbeddedFontExtractor.isValidFontMagicBytes(obfuscated))
        let roundtripped = try XCTUnwrap(OOXMLEmbeddedFontExtractor.deobfuscateODTTF(obfuscated, guidString: guid))
        XCTAssertEqual(roundtripped, originalTTF)

        // Build synthetic PPTX containing both valid GUID .odttf and traversal entry
        let zipWorkDir = sandbox.temporaryURL.appendingPathComponent("ooxml_font_zip", isDirectory: true)
        let pptFontsDir = zipWorkDir.appendingPathComponent("ppt/fonts", isDirectory: true)
        try FileManager.default.createDirectory(at: pptFontsDir, withIntermediateDirectories: true)
        try obfuscated.write(to: pptFontsDir.appendingPathComponent("{\(guid)}.odttf"))

        // Also craft a secondary raw ZIP entry using python3 zipfile to embed a literal ../evil.ttf entry
        let archiveURL = sandbox.temporaryURL.appendingPathComponent("embedded_fonts.pptx")
        let pyProcess = Process()
        pyProcess.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        pyProcess.arguments = [
            "-c",
            """
            import zipfile, sys
            out, odttf = sys.argv[1], sys.argv[2]
            with zipfile.ZipFile(out, 'w') as zf:
                zf.write(odttf, 'ppt/fonts/{12345678-9ABC-DEF0-1234-56789ABCDEF0}.odttf')
                zf.writestr('../../evil.ttf', b'\\x00\\x01\\x00\\x00' + b'X'*32)
            """,
            archiveURL.path,
            pptFontsDir.appendingPathComponent("{\(guid)}.odttf").path
        ]
        _ = try await AsyncProcessRunner.run(pyProcess, stdin: .nullDevice, timeout: 10.0)

        let extractedDir = sandbox.outputsURL.appendingPathComponent("extracted_fonts", isDirectory: true)
        let result = try await OOXMLEmbeddedFontExtractor.extractEmbeddedFonts(from: archiveURL, into: extractedDir)
        XCTAssertEqual(result.extractedCount, 1)
        XCTAssertEqual(result.skippedUnsafeEntries, 1)
        let extractedData = try Data(contentsOf: try XCTUnwrap(result.extractedFontURLs.first))
        XCTAssertEqual(extractedData, originalTTF)
        XCTAssertFalse(FileManager.default.fileExists(atPath: sandbox.outputsURL.appendingPathComponent("evil.ttf").path))
    }

    // MARK: - 2. FontConfig & Metric Substitution XML Generation

    func testOfficeFontConfigBuilderProducesValidFontConfigAndRegistryXML() throws {
        let tempRoot = sandbox.temporaryURL.appendingPathComponent("fc_root", isDirectory: true)
        let profileDir = tempRoot.appendingPathComponent("profile", isDirectory: true)
        let docFontsDir = tempRoot.appendingPathComponent("doc-fonts", isDirectory: true)
        try FileManager.default.createDirectory(at: profileDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: docFontsDir, withIntermediateDirectories: true)

        let fakeSoffice = "/Applications/LibreOffice.app/Contents/MacOS/soffice"
        let env = try OfficeFontConfigBuilder.prepareJobEnvironment(
            in: tempRoot,
            profileDirectory: profileDir,
            sofficePath: fakeSoffice,
            extractedFontDirectory: docFontsDir
        )

        XCTAssertEqual(env.environmentOverrides["FONTCONFIG_FILE"], env.fontConfigFileURL.path)
        XCTAssertEqual(env.environmentOverrides["XDG_CACHE_HOME"], env.cacheDirectoryURL.path)

        let fontConfigXML = try String(contentsOf: env.fontConfigFileURL, encoding: .utf8)
        let fontDoc = try XMLDocument(xmlString: fontConfigXML, options: .nodePrettyPrint)
        XCTAssertNotNil(fontDoc.rootElement())
        XCTAssertTrue(fontConfigXML.contains("<cachedir>"))
        XCTAssertTrue(fontConfigXML.contains("<family>Calibri</family>"))
        XCTAssertTrue(fontConfigXML.contains("<family>Carlito</family>"))
        XCTAssertTrue(fontConfigXML.contains("<family>Arial</family>"))
        XCTAssertTrue(fontConfigXML.contains("<family>Liberation Sans</family>"))

        let xcuXML = try String(contentsOf: env.registryModificationsURL, encoding: .utf8)
        let xcuDoc = try XMLDocument(xmlString: xcuXML, options: .nodePrettyPrint)
        XCTAssertNotNil(xcuDoc.rootElement())
        XCTAssertTrue(xcuXML.contains("/org.openoffice.Office.Common/Font/Substitution"))
        XCTAssertTrue(xcuXML.contains("<value>true</value>"))
    }

    // MARK: - 3. Forward Export Filters, Spreadsheet Fit-to-Width & Import Filters

    func testForwardFiltersAndStagedXLSXFitToWidthWithoutMutatingSource() async throws {
        XCTAssertTrue(OfficeForwardExportSupport.pdfExportFilterArgument(for: .pptx).hasPrefix("pdf:impress_pdf_Export:"))
        XCTAssertTrue(OfficeForwardExportSupport.pdfExportFilterArgument(for: .ppt).hasPrefix("pdf:impress_pdf_Export:"))
        XCTAssertTrue(OfficeForwardExportSupport.pdfExportFilterArgument(for: .odp).hasPrefix("pdf:impress_pdf_Export:"))
        XCTAssertTrue(OfficeForwardExportSupport.pdfExportFilterArgument(for: .docx).hasPrefix("pdf:writer_pdf_Export:"))
        XCTAssertTrue(OfficeForwardExportSupport.pdfExportFilterArgument(for: .doc).hasPrefix("pdf:writer_pdf_Export:"))
        XCTAssertTrue(OfficeForwardExportSupport.pdfExportFilterArgument(for: .odt).hasPrefix("pdf:writer_pdf_Export:"))
        XCTAssertTrue(OfficeForwardExportSupport.pdfExportFilterArgument(for: .rtf).hasPrefix("pdf:writer_pdf_Export:"))
        XCTAssertTrue(OfficeForwardExportSupport.pdfExportFilterArgument(for: .xlsx).hasPrefix("pdf:calc_pdf_Export:"))
        XCTAssertTrue(OfficeForwardExportSupport.pdfExportFilterArgument(for: .xls).hasPrefix("pdf:calc_pdf_Export:"))
        XCTAssertTrue(OfficeForwardExportSupport.pdfExportFilterArgument(for: .ods).hasPrefix("pdf:calc_pdf_Export:"))
        XCTAssertTrue(OfficeForwardExportSupport.pdfExportFilterArgument(for: .csv).hasPrefix("pdf:calc_pdf_Export:"))

        XCTAssertEqual(PDFToDocumentEngine.importFilterArgument(for: .docx), "writer_pdf_import")
        XCTAssertEqual(PDFToDocumentEngine.importFilterArgument(for: .doc), "writer_pdf_import")
        XCTAssertEqual(PDFToDocumentEngine.importFilterArgument(for: .odt), "writer_pdf_import")
        XCTAssertEqual(PDFToDocumentEngine.importFilterArgument(for: .rtf), "writer_pdf_import")
        XCTAssertEqual(PDFToDocumentEngine.importFilterArgument(for: .pptx), "impress_pdf_import")
        XCTAssertEqual(PDFToDocumentEngine.importFilterArgument(for: .ppt), "impress_pdf_import")
        XCTAssertEqual(PDFToDocumentEngine.importFilterArgument(for: .odp), "impress_pdf_import")

        let xlsxURL = try TestFixtureFactory.createXLSX(in: sandbox.temporaryURL, name: "fit_width_source.xlsx")
        let originalData = try Data(contentsOf: xlsxURL)

        let stageRoot = sandbox.temporaryURL.appendingPathComponent("fit_stage", isDirectory: true)
        try FileManager.default.createDirectory(at: stageRoot, withIntermediateDirectories: true)
        let stagedURL = try await OfficeForwardExportSupport.stageXLSXWithFitColumnsToPageWidth(
            from: xlsxURL,
            in: stageRoot
        )
        XCTAssertEqual(try Data(contentsOf: xlsxURL), originalData, "Source XLSX must remain untouched")

        let unzipSheet = Process()
        unzipSheet.executableURL = URL(fileURLWithPath: "/usr/bin/unzip")
        unzipSheet.arguments = ["-p", stagedURL.path, "xl/worksheets/sheet1.xml"]
        let out = try await AsyncProcessRunner.run(unzipSheet, stdin: .nullDevice, timeout: 10.0)
        let sheetXML = String(data: out.stdout, encoding: .utf8) ?? ""
        XCTAssertTrue(sheetXML.contains("fitToPage=\"1\""))
        XCTAssertTrue(sheetXML.contains("fitToWidth=\"1\""))
    }

    // MARK: - 4. End-to-End Forward Conversions (All Document Families -> PDF)

    func testForwardAllDocumentFamiliesToPDFEndToEnd() async throws {
        let engine = OfficeConversionEngine()
        guard await engine.isAvailable() else {
            throw XCTSkip("Bundled LibreOffice unavailable")
        }

        let existingTempDirs = Set(try temporaryDirs(withPrefix: "LocalConvert-Office-"))

        let docx = try TestFixtureFactory.createDOCX(in: sandbox.temporaryURL, name: "fwd_word.docx")
        let xlsx = try TestFixtureFactory.createXLSX(in: sandbox.temporaryURL, name: "fwd_sheet.xlsx")
        let pptx = try TestFixtureFactory.createPPTX(in: sandbox.temporaryURL, name: "fwd_slides.pptx")
        let rtf = sandbox.temporaryURL.appendingPathComponent("fwd_rich.rtf")
        try #"{\rtf1\ansi{\fonttbl\f0 Helvetica;}\f0 LocalConvert RTF Forward Test\par}"#.write(to: rtf, atomically: true, encoding: .utf8)
        let csv = sandbox.temporaryURL.appendingPathComponent("fwd_table.csv")
        try "ColA,ColB,ColC\nAlpha,100,Yes\nBeta,200,No\n".write(to: csv, atomically: true, encoding: .utf8)

        // Generate real legacy binary (.doc, .xls, .ppt) & EPUB roundtrip inputs via OfficeEngine
        let doc = (try await engine.convert(inputs: [docx], to: .doc, outputDirectory: sandbox.temporaryURL, options: .default) { _ in }).outputURL
        let xls = (try await engine.convert(inputs: [xlsx], to: .xls, outputDirectory: sandbox.temporaryURL, options: .default) { _ in }).outputURL
        let ppt = (try await engine.convert(inputs: [pptx], to: .ppt, outputDirectory: sandbox.temporaryURL, options: .default) { _ in }).outputURL
        let epub = (try await engine.convert(inputs: [docx], to: .epub, outputDirectory: sandbox.temporaryURL, options: .default) { _ in }).outputURL

        for inputURL in [pptx, ppt, docx, doc, rtf, xlsx, xls, csv, epub] {
            let res = try await engine.convert(
                inputs: [inputURL],
                to: .pdf,
                outputDirectory: sandbox.outputsURL,
                options: .default,
                progress: { _ in }
            )
            XCTAssertEqual(res.outputFormat, .pdf)
            let pdf = try XCTUnwrap(PDFDocument(url: res.outputURL), "Invalid PDF produced for \(inputURL.lastPathComponent)")
            XCTAssertGreaterThanOrEqual(pdf.pageCount, 1, "Expected >= 1 PDF page for \(inputURL.lastPathComponent)")
        }

        let remainingTempDirs = Set(try temporaryDirs(withPrefix: "LocalConvert-Office-"))
        XCTAssertEqual(remainingTempDirs.subtracting(existingTempDirs), [], "Office conversions must clean temp directories")
    }

    // MARK: - 5. End-to-End Reverse Conversions (PDF -> All Document Formats + Density/Table/Structure)

    func testReversePDFToAllDocumentFormatsAndScannedDetectionEndToEnd() async throws {
        let engine = OfficeConversionEngine()
        guard await engine.isAvailable() else {
            throw XCTSkip("Bundled LibreOffice unavailable")
        }

        // Verify capability registry & engine support across all bidirectional targets
        for target in PDFToDocumentEngine.supportedTargetFormats {
            XCTAssertTrue(engine.canConvert(from: .pdf, to: target), "Missing PDF -> \(target.rawValue)")
        }
        XCTAssertTrue(FormatCapabilityRegistry.shared.capability(for: .epub).canRead)

        // Check scanned-PDF text density analysis on an image-only PDF vs text PDF
        let blankPDF = sandbox.temporaryURL.appendingPathComponent("scanned_like.pdf")
        try makeBlankPDF(at: blankPDF, pageSize: CGSize(width: 400, height: 400))
        let blankDoc = try XCTUnwrap(PDFDocument(url: blankPDF))
        XCTAssertTrue(PDFToDocumentEngine.analyzeTextDensity(in: blankDoc).looksScanned)

        let richPDF = sandbox.temporaryURL.appendingPathComponent("structured_table.pdf")
        try makeStructuredAndTabularPDF(at: richPDF)
        let richDoc = try XCTUnwrap(PDFDocument(url: richPDF))
        XCTAssertFalse(PDFToDocumentEngine.analyzeTextDensity(in: richDoc).looksScanned)

        // Disable Vision OCR pre-pass cleanly when testing pure text-based reverse suite speed
        AppSettings.shared.pdfAutoOCRForReverseConversion = false

        let clusteredRows = PDFToDocumentEngine.extractClusteredTableRows(from: richDoc)
        XCTAssertGreaterThanOrEqual(clusteredRows.count, 2)
        XCTAssertTrue(clusteredRows.contains(where: { $0.count >= 2 }), "Multi-column table should preserve >= 2 columns: \(clusteredRows)")

        let targets: [FileFormat] = [
            .docx, .doc, .odt, .rtf,
            .pptx, .ppt, .odp,
            .xlsx, .xls, .ods, .csv, .tsv,
            .md, .html, .txt, .epub
        ]

        for target in targets {
            let out = try await engine.convert(
                inputs: [richPDF],
                to: target,
                outputDirectory: sandbox.outputsURL,
                options: .default,
                progress: { _ in }
            )
            XCTAssertEqual(out.outputFormat, target)
            XCTAssertTrue(FileManager.default.fileExists(atPath: out.outputURL.path), "Missing output for PDF -> \(target.fileExtension)")
            XCTAssertGreaterThan(out.fileSize, 0, "Empty output for PDF -> \(target.fileExtension)")

            switch target {
            case .md, .txt:
                let content = try String(contentsOf: out.outputURL, encoding: .utf8)
                XCTAssertTrue(content.contains("Quarterly Report") || content.contains("Item") || content.contains("Alpha"))
            case .html:
                let content = try String(contentsOf: out.outputURL, encoding: .utf8)
                XCTAssertTrue(content.contains("<html"))
                XCTAssertTrue(content.contains("Quarterly Report") || content.contains("Alpha"))
            case .csv:
                let content = try String(contentsOf: out.outputURL, encoding: .utf8)
                XCTAssertTrue(content.contains(","))
            case .tsv:
                let content = try String(contentsOf: out.outputURL, encoding: .utf8)
                XCTAssertTrue(content.contains("\t"))
            default:
                break
            }
        }
    }

    // MARK: - 6. Native Engine Router Guard & Settings Layout (820x580 EN & TR)

    func testNativeEngineRouterRespectsXCTestGuardAndSettingsRendersAt820x580ENAndTR() throws {
        let emptyApps = NativeOfficeAppsStatus(
            hasWord: false, hasExcel: false, hasPowerPoint: false,
            hasPages: false, hasNumbers: false, hasKeynote: false
        )
        let fullApps = NativeOfficeAppsStatus(
            hasWord: true, hasExcel: true, hasPowerPoint: true,
            hasPages: true, hasNumbers: true, hasKeynote: true
        )

        // Under XCTest live guard, routing always stays safe on enhancedLibreOffice
        XCTAssertEqual(
            OfficePDFEngineRouter.resolveEngineForForwardPDF(
                inputFormat: .docx,
                preference: .microsoftOfficeIfInstalled,
                installedApps: fullApps,
                isRunningUnderTests: true
            ),
            .enhancedLibreOffice
        )
        // Missing app falls back cleanly
        XCTAssertEqual(
            OfficePDFEngineRouter.resolveEngineForForwardPDF(
                inputFormat: .docx,
                preference: .microsoftOfficeIfInstalled,
                installedApps: emptyApps,
                isRunningUnderTests: false
            ),
            .enhancedLibreOffice
        )
        // Installed app + non-test mode resolves preferred suite
        XCTAssertEqual(
            OfficePDFEngineRouter.resolveEngineForForwardPDF(
                inputFormat: .pptx,
                preference: .appleIWorkIfInstalled,
                installedApps: fullApps,
                isRunningUnderTests: false
            ),
            .appleIWorkIfInstalled
        )

        // Settings Output tab (including OfficeConversionSettingsSection) at 820x580 in EN & TR
        for language in ["en", "tr"] {
            let window = NSWindow(
                contentRect: NSRect(x: 40, y: 40, width: 820, height: 580),
                styleMask: [.titled, .closable, .resizable],
                backing: .buffered,
                defer: false
            )
            window.isReleasedWhenClosed = false
            window.contentViewController = NSHostingController(
                rootView: SettingsView()
                    .environment(\.locale, Locale(identifier: language))
            )
            defer { window.close() }

            SettingsNavigationCoordinator.shared.requestedTab = .output
            window.setFrame(NSRect(x: 40, y: 40, width: 820, height: 580), display: true)
            window.contentView?.layoutSubtreeIfNeeded()
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.08))
            window.contentView?.layoutSubtreeIfNeeded()
            if let content = window.contentView {
                checkControlsWithinBounds(in: content, contentBounds: content.bounds, label: "\(language)/Settings/Output")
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

    private func makeBlankPDF(at url: URL, pageSize: CGSize) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        var box = CGRect(origin: .zero, size: pageSize)
        guard let pdfCtx = CGContext(url as CFURL, mediaBox: &box, nil) else {
            throw NSError(domain: "M38Tests", code: 1)
        }
        pdfCtx.beginPDFPage(nil)
        pdfCtx.setFillColor(.white)
        pdfCtx.fill(box)
        pdfCtx.endPDFPage()
        pdfCtx.closePDF()
    }

    private func makeStructuredAndTabularPDF(at url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let pageSize = CGSize(width: 612, height: 792)
        let printInfo = NSPrintInfo()
        printInfo.paperSize = pageSize
        printInfo.topMargin = 0
        printInfo.bottomMargin = 0
        printInfo.leftMargin = 0
        printInfo.rightMargin = 0

        let view = NSView(frame: CGRect(origin: .zero, size: pageSize))
        var box = CGRect(origin: .zero, size: pageSize)
        guard let pdfCtx = CGContext(url as CFURL, mediaBox: &box, nil) else {
            throw NSError(domain: "M38Tests", code: 2)
        }
        pdfCtx.beginPDFPage(nil)
        let nsCtx = NSGraphicsContext(cgContext: pdfCtx, flipped: false)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = nsCtx

        let headingAttrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.boldSystemFont(ofSize: 22),
            .foregroundColor: NSColor.black
        ]
        let bodyAttrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 12),
            .foregroundColor: NSColor.black
        ]

        NSAttributedString(string: "Quarterly Report", attributes: headingAttrs).draw(at: NSPoint(x: 60, y: 710))
        NSAttributedString(string: "- Revenue grew strongly this quarter.", attributes: bodyAttrs).draw(at: NSPoint(x: 60, y: 670))

        // Tabular multi-column block with wide X separation
        NSAttributedString(string: "Item", attributes: bodyAttrs).draw(at: NSPoint(x: 60, y: 610))
        NSAttributedString(string: "Qty", attributes: bodyAttrs).draw(at: NSPoint(x: 240, y: 610))
        NSAttributedString(string: "Amount", attributes: bodyAttrs).draw(at: NSPoint(x: 380, y: 610))

        NSAttributedString(string: "Alpha", attributes: bodyAttrs).draw(at: NSPoint(x: 60, y: 585))
        NSAttributedString(string: "10", attributes: bodyAttrs).draw(at: NSPoint(x: 240, y: 585))
        NSAttributedString(string: "$500", attributes: bodyAttrs).draw(at: NSPoint(x: 380, y: 585))

        NSAttributedString(string: "Beta", attributes: bodyAttrs).draw(at: NSPoint(x: 60, y: 560))
        NSAttributedString(string: "25", attributes: bodyAttrs).draw(at: NSPoint(x: 240, y: 560))
        NSAttributedString(string: "$1250", attributes: bodyAttrs).draw(at: NSPoint(x: 380, y: 560))

        NSGraphicsContext.restoreGraphicsState()
        pdfCtx.endPDFPage()
        pdfCtx.closePDF()
        _ = view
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
