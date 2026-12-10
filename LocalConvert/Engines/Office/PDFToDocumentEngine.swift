import Foundation
import PDFKit
import CoreGraphics
import ImageIO
import AppKit
import OSLog
import UniformTypeIdentifiers

// MARK: - Bidirectional Reverse Pipeline (PDF -> All Document Formats)

enum PDFToDocumentEngine: Sendable {

    private static let logger = Logger(subsystem: "com.localconvert.app", category: "PDFToDocumentEngine")

    static let supportedTargetFormats: Set<FileFormat> = [
        .docx, .doc, .dotx, .odt, .rtf,
        .pptx, .ppt, .potx, .odp,
        .xlsx, .xls, .xltx, .ods, .csv, .tsv,
        .md, .html, .txt, .epub
    ]

    struct PDFTextDensityReport: Sendable, Equatable {
        let pageCount: Int
        let sampledPages: Int
        let averageCharactersPerPage: Double
        let looksScanned: Bool
    }

    // MARK: - Import Filter Mapping

    static func importFilterArgument(for targetFormat: FileFormat) -> String? {
        switch targetFormat {
        case .docx, .doc, .dotx, .odt, .rtf, .html, .txt:
            return "writer_pdf_import"
        case .pptx, .ppt, .potx, .odp:
            return "impress_pdf_import"
        default:
            return nil
        }
    }

    // MARK: - Text Density & Scanned-PDF Detection

    static func analyzeTextDensity(in pdfDocument: PDFDocument, maxSampledPages: Int = 8) -> PDFTextDensityReport {
        let pageCount = pdfDocument.pageCount
        guard pageCount > 0 else {
            return PDFTextDensityReport(
                pageCount: 0,
                sampledPages: 0,
                averageCharactersPerPage: 0.0,
                looksScanned: false
            )
        }

        let targetSampleCount = max(1, min(pageCount, maxSampledPages))
        let sampledIndices: [Int]
        if targetSampleCount == pageCount {
            sampledIndices = Array(0..<pageCount)
        } else if targetSampleCount == 1 {
            sampledIndices = [0]
        } else {
            var indices: [Int] = []
            indices.reserveCapacity(targetSampleCount)
            var seen = Set<Int>()
            for step in 0..<targetSampleCount {
                let rawIndex = Int((Double(step) * Double(pageCount - 1) / Double(targetSampleCount - 1)).rounded())
                let clamped = max(0, min(pageCount - 1, rawIndex))
                if seen.insert(clamped).inserted {
                    indices.append(clamped)
                }
            }
            sampledIndices = indices
        }

        var totalNonWhitespaceChars = 0
        for pageIndex in sampledIndices {
            autoreleasepool {
                guard let page = pdfDocument.page(at: pageIndex),
                      let pageString = page.string else {
                    return
                }
                let nonWhitespaceCount = pageString.unicodeScalars.reduce(into: 0) { count, scalar in
                    if !CharacterSet.whitespacesAndNewlines.contains(scalar) {
                        count += 1
                    }
                }
                totalNonWhitespaceChars += nonWhitespaceCount
            }
        }

        let sampledCount = max(1, sampledIndices.count)
        let average = Double(totalNonWhitespaceChars) / Double(sampledCount)
        let looksScanned = pageCount > 0 && average < 15.0

        return PDFTextDensityReport(
            pageCount: pageCount,
            sampledPages: sampledIndices.count,
            averageCharactersPerPage: average,
            looksScanned: looksScanned
        )
    }

    // MARK: - Main Conversion Entry Point

    static func convertPDF(
        input: URL,
        to outputFormat: FileFormat,
        outputDirectory: URL,
        options: ConversionOptions,
        progress: @escaping @Sendable (ConversionProgress) -> Void,
        sofficePath: String,
        tempRoot: URL,
        tempOut: URL,
        tempProfile: URL,
        fontEnvironmentOverrides: [String: String],
        autoOCRScannedPDFs: Bool,
        libreOfficeFormatName: @escaping @Sendable (FileFormat) -> String,
        runLibreOfficeWithEnv: @escaping @Sendable ([String], [String: String]) async throws -> Void,
        validateGeneratedDocument: @escaping @Sendable (URL, FileFormat) async throws -> Void
    ) async throws -> URL {
        _ = sofficePath
        try Task.checkCancellation()

        guard supportedTargetFormats.contains(outputFormat) else {
            throw ConversionError.unsupportedConversion(from: .pdf, to: outputFormat)
        }

        // 1. Validate, decrypt/unlock, and inspect initial text density synchronously (no PDFDocument across awaits)
        let unlocked = try BaseLibreOfficeProvider.prepareUnlockedEditablePDF(
            at: input,
            options: options,
            in: tempRoot
        )
        defer {
            if let cleanupDirectory = unlocked.cleanupDirectory {
                try? FileManager.default.removeItem(at: cleanupDirectory)
            }
        }

        var workingPDFURL = unlocked.sourceURL
        let initialDensity = try inspectTextDensity(at: workingPDFURL)
        let effectiveMode = options.effectivePDFOfficeMode
        let baseName = input.deletingPathExtension().lastPathComponent

        // 2. Best-effort Scanned-PDF Auto-OCR Pre-Pass
        let targetsPureVisualRaster = (effectiveMode == .visual) && (isWordOrRichText(outputFormat) || isPresentation(outputFormat))
        if autoOCRScannedPDFs && initialDensity.looksScanned && !targetsPureVisualRaster {
            progress(.determinate(0.15, message: "Running offline OCR on scanned PDF..."))
            let ocrURL = tempRoot.appendingPathComponent("ocr_searchable.pdf")
            if let _ = try? await PDFOCRService.runOCR(
                inputURL: workingPDFURL,
                outputPDFURL: ocrURL,
                sidecarTextURL: nil,
                options: .default,
                progress: { _ in }
            ) {
                try Task.checkCancellation()
                if let ocrDensity = try? inspectTextDensity(at: ocrURL),
                   ocrDensity.averageCharactersPerPage >= 10.0 {
                    workingPDFURL = ocrURL
                }
            }
        }

        try Task.checkCancellation()

        let generatedTempURL: URL
        let userInstallArg = BaseLibreOfficeProvider.userInstallationArgument(for: tempProfile)

        // 3. Dispatch to Target Family Branch
        if isWordOrRichText(outputFormat) {
            generatedTempURL = try await convertToWordOrRichText(
                workingPDFURL: workingPDFURL,
                baseName: baseName,
                outputFormat: outputFormat,
                options: options,
                progress: progress,
                tempRoot: tempRoot,
                tempOut: tempOut,
                userInstallArg: userInstallArg,
                fontEnvironmentOverrides: fontEnvironmentOverrides,
                libreOfficeFormatName: libreOfficeFormatName,
                runLibreOfficeWithEnv: runLibreOfficeWithEnv
            )
        } else if isPresentation(outputFormat) {
            generatedTempURL = try await convertToPresentation(
                workingPDFURL: workingPDFURL,
                baseName: baseName,
                outputFormat: outputFormat,
                options: options,
                progress: progress,
                tempRoot: tempRoot,
                tempOut: tempOut,
                userInstallArg: userInstallArg,
                fontEnvironmentOverrides: fontEnvironmentOverrides,
                libreOfficeFormatName: libreOfficeFormatName,
                runLibreOfficeWithEnv: runLibreOfficeWithEnv
            )
        } else if isSpreadsheet(outputFormat) {
            generatedTempURL = try await convertToSpreadsheet(
                workingPDFURL: workingPDFURL,
                baseName: baseName,
                outputFormat: outputFormat,
                progress: progress,
                tempRoot: tempRoot,
                tempOut: tempOut,
                userInstallArg: userInstallArg,
                fontEnvironmentOverrides: fontEnvironmentOverrides,
                libreOfficeFormatName: libreOfficeFormatName,
                runLibreOfficeWithEnv: runLibreOfficeWithEnv
            )
        } else {
            generatedTempURL = try await convertToStructuredTextOrEBook(
                workingPDFURL: workingPDFURL,
                baseName: baseName,
                outputFormat: outputFormat,
                progress: progress,
                tempRoot: tempRoot,
                tempOut: tempOut,
                userInstallArg: userInstallArg,
                fontEnvironmentOverrides: fontEnvironmentOverrides,
                libreOfficeFormatName: libreOfficeFormatName,
                runLibreOfficeWithEnv: runLibreOfficeWithEnv
            )
        }

        try Task.checkCancellation()
        progress(.determinate(0.85, message: "Verifying output document..."))

        try await validateGeneratedDocument(generatedTempURL, outputFormat)

        let finalOutput = try ConversionManager.finalizeOutputFile(
            from: generatedTempURL,
            for: input,
            format: outputFormat,
            in: outputDirectory,
            options: options
        )

        progress(.determinate(1.0, message: "Complete"))
        logger.info("PDF -> \(outputFormat.rawValue) conversion succeeded: \(input.lastPathComponent) -> \(finalOutput.lastPathComponent)")
        return finalOutput
    }

    // MARK: - Format Classification Helpers

    private static func isWordOrRichText(_ format: FileFormat) -> Bool {
        switch format {
        case .docx, .doc, .dotx, .odt, .rtf:
            return true
        default:
            return false
        }
    }

    private static func isPresentation(_ format: FileFormat) -> Bool {
        switch format {
        case .pptx, .ppt, .potx, .odp:
            return true
        default:
            return false
        }
    }

    private static func isSpreadsheet(_ format: FileFormat) -> Bool {
        switch format {
        case .xlsx, .xls, .xltx, .ods, .csv, .tsv:
            return true
        default:
            return false
        }
    }

    private static func inspectTextDensity(at pdfURL: URL) throws -> PDFTextDensityReport {
        guard let pdfDoc = PDFDocument(url: pdfURL), pdfDoc.pageCount > 0 else {
            throw ConversionError.invalidInput("The PDF file could not be opened or contains no pages.")
        }
        return analyzeTextDensity(in: pdfDoc)
    }

    // MARK: - Branch 1: Word & Rich Text Targets

    private static func convertToWordOrRichText(
        workingPDFURL: URL,
        baseName: String,
        outputFormat: FileFormat,
        options: ConversionOptions,
        progress: @escaping @Sendable (ConversionProgress) -> Void,
        tempRoot: URL,
        tempOut: URL,
        userInstallArg: String,
        fontEnvironmentOverrides: [String: String],
        libreOfficeFormatName: @escaping @Sendable (FileFormat) -> String,
        runLibreOfficeWithEnv: @escaping @Sendable ([String], [String: String]) async throws -> Void
    ) async throws -> URL {
        if options.effectivePDFOfficeMode == .visual {
            progress(.determinate(0.28, message: "Rendering PDF pages for visual \(outputFormat.displayName) layout..."))
            let htmlURL = try renderPDFAsVisualHTML(
                from: workingPDFURL,
                baseName: baseName,
                dpi: options.effectivePDFDPI,
                in: tempRoot
            )
            let convertArg = (outputFormat == .docx)
                ? "docx:MS Word 2007 XML"
                : libreOfficeFormatName(outputFormat)

            progress(.determinate(0.55, message: "Packaging \(outputFormat.displayName) document..."))
            let args = [
                userInstallArg,
                "--headless",
                "--norestore",
                "--nolockcheck",
                "--infilter=HTML (StarWriter)",
                "--convert-to", convertArg,
                "--outdir", tempOut.path,
                htmlURL.path
            ]
            try await runLibreOfficeWithEnv(args, fontEnvironmentOverrides)
            return try locateLibreOfficeOutput(
                sourceURL: htmlURL,
                outputFormat: outputFormat,
                in: tempOut
            )
        }

        progress(.determinate(0.35, message: "Converting PDF to editable \(outputFormat.displayName) document..."))
        let convertArg = libreOfficeFormatName(outputFormat)
        let infilter = importFilterArgument(for: outputFormat) ?? "writer_pdf_import"
        return try await runLibreOfficeWithInfilterFallback(
            sourceURL: workingPDFURL,
            outputFormat: outputFormat,
            convertArg: convertArg,
            infilter: infilter,
            tempOut: tempOut,
            userInstallArg: userInstallArg,
            fontEnvironmentOverrides: fontEnvironmentOverrides,
            runLibreOfficeWithEnv: runLibreOfficeWithEnv
        )
    }

    // MARK: - Branch 2: Presentation Targets

    private static func convertToPresentation(
        workingPDFURL: URL,
        baseName: String,
        outputFormat: FileFormat,
        options: ConversionOptions,
        progress: @escaping @Sendable (ConversionProgress) -> Void,
        tempRoot: URL,
        tempOut: URL,
        userInstallArg: String,
        fontEnvironmentOverrides: [String: String],
        libreOfficeFormatName: @escaping @Sendable (FileFormat) -> String,
        runLibreOfficeWithEnv: @escaping @Sendable ([String], [String: String]) async throws -> Void
    ) async throws -> URL {
        let sourcePDFURL: URL
        if options.effectivePDFOfficeMode == .visual {
            progress(.determinate(0.28, message: "Rasterizing PDF pages for visual slide fidelity..."))
            sourcePDFURL = try renderPDFAsRasterizedPDF(
                from: workingPDFURL,
                baseName: baseName,
                dpi: options.effectivePDFDPI,
                in: tempRoot
            )
        } else {
            sourcePDFURL = workingPDFURL
        }

        progress(.determinate(0.5, message: "Converting PDF to \(outputFormat.displayName) presentation..."))
        let convertArg = libreOfficeFormatName(outputFormat)
        let infilter = importFilterArgument(for: outputFormat) ?? "impress_pdf_import"
        return try await runLibreOfficeWithInfilterFallback(
            sourceURL: sourcePDFURL,
            outputFormat: outputFormat,
            convertArg: convertArg,
            infilter: infilter,
            tempOut: tempOut,
            userInstallArg: userInstallArg,
            fontEnvironmentOverrides: fontEnvironmentOverrides,
            runLibreOfficeWithEnv: runLibreOfficeWithEnv
        )
    }

    // MARK: - Branch 3: Spreadsheet Targets

    private static func convertToSpreadsheet(
        workingPDFURL: URL,
        baseName: String,
        outputFormat: FileFormat,
        progress: @escaping @Sendable (ConversionProgress) -> Void,
        tempRoot: URL,
        tempOut: URL,
        userInstallArg: String,
        fontEnvironmentOverrides: [String: String],
        libreOfficeFormatName: @escaping @Sendable (FileFormat) -> String,
        runLibreOfficeWithEnv: @escaping @Sendable ([String], [String: String]) async throws -> Void
    ) async throws -> URL {
        progress(.determinate(0.28, message: "Extracting clustered table rows from PDF..."))
        let rows = try extractTableRows(from: workingPDFURL)

        if outputFormat == .csv || outputFormat == .tsv {
            progress(.determinate(0.65, message: "Writing \(outputFormat.displayName) table..."))
            let separator: Character = (outputFormat == .tsv) ? "\t" : ","
            let serialized = AppleDataFormatConverter.generateRFC4180CSV(rows: rows, separator: separator)
            let directURL = tempOut.appendingPathComponent("\(baseName).\(outputFormat.fileExtension)")
            try serialized.write(to: directURL, atomically: true, encoding: .utf8)
            return directURL
        }

        // Write UTF-8 BOM + RFC-4180 comma CSV for LibreOffice Calc import
        let csvBody = AppleDataFormatConverter.generateRFC4180CSV(rows: rows, separator: ",")
        var csvData = Data([0xEF, 0xBB, 0xBF])
        csvData.append(Data(csvBody.utf8))
        let tableCSVURL = tempRoot.appendingPathComponent("extracted_table.csv")
        try csvData.write(to: tableCSVURL, options: .atomic)

        progress(.determinate(0.55, message: "Converting table to \(outputFormat.displayName)..."))
        let convertArg = libreOfficeFormatName(outputFormat)
        return try await runLibreOfficeWithInfilterFallback(
            sourceURL: tableCSVURL,
            outputFormat: outputFormat,
            convertArg: convertArg,
            infilter: "Text - txt - csv (StarCalc):44,34,76",
            tempOut: tempOut,
            userInstallArg: userInstallArg,
            fontEnvironmentOverrides: fontEnvironmentOverrides,
            runLibreOfficeWithEnv: runLibreOfficeWithEnv
        )
    }

    private static func extractTableRows(from pdfURL: URL) throws -> [[String]] {
        guard let pdfDoc = PDFDocument(url: pdfURL), pdfDoc.pageCount > 0 else {
            throw ConversionError.invalidInput("The PDF file could not be opened or contains no pages.")
        }
        return extractClusteredTableRows(from: pdfDoc)
    }

    // MARK: - Branch 4: Structured Text, Web & E-Book Targets

    private static func convertToStructuredTextOrEBook(
        workingPDFURL: URL,
        baseName: String,
        outputFormat: FileFormat,
        progress: @escaping @Sendable (ConversionProgress) -> Void,
        tempRoot: URL,
        tempOut: URL,
        userInstallArg: String,
        fontEnvironmentOverrides: [String: String],
        libreOfficeFormatName: @escaping @Sendable (FileFormat) -> String,
        runLibreOfficeWithEnv: @escaping @Sendable ([String], [String: String]) async throws -> Void
    ) async throws -> URL {
        progress(.determinate(0.32, message: "Reconstructing structured document from PDF..."))
        let reconstructed = try reconstructDocument(from: workingPDFURL, title: baseName)

        switch outputFormat {
        case .md:
            let payload = reconstructed.markdown.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ? "# \(baseName)\n"
                : reconstructed.markdown
            let mdURL = tempOut.appendingPathComponent("\(baseName).md")
            try payload.write(to: mdURL, atomically: true, encoding: .utf8)
            return mdURL

        case .html:
            let htmlURL = tempOut.appendingPathComponent("\(baseName).html")
            try reconstructed.html.write(to: htmlURL, atomically: true, encoding: .utf8)
            return htmlURL

        case .txt:
            let payload = reconstructed.plainText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ? "\(baseName)\n"
                : reconstructed.plainText
            let txtURL = tempOut.appendingPathComponent("\(baseName).txt")
            try payload.write(to: txtURL, atomically: true, encoding: .utf8)
            return txtURL

        case .epub:
            let htmlSourceURL = tempRoot.appendingPathComponent("\(baseName).html")
            try reconstructed.html.write(to: htmlSourceURL, atomically: true, encoding: .utf8)

            progress(.determinate(0.58, message: "Packaging EPUB e-book..."))
            let args = [
                userInstallArg,
                "--headless",
                "--norestore",
                "--nolockcheck",
                "--infilter=HTML (StarWriter)",
                "--convert-to", libreOfficeFormatName(.epub),
                "--outdir", tempOut.path,
                htmlSourceURL.path
            ]
            try await runLibreOfficeWithEnv(args, fontEnvironmentOverrides)
            return try locateLibreOfficeOutput(
                sourceURL: htmlSourceURL,
                outputFormat: .epub,
                in: tempOut
            )

        default:
            throw ConversionError.unsupportedConversion(from: .pdf, to: outputFormat)
        }
    }

    private static func reconstructDocument(
        from pdfURL: URL,
        title: String
    ) throws -> (markdown: String, html: String, plainText: String) {
        guard let pdfDoc = PDFDocument(url: pdfURL), pdfDoc.pageCount > 0 else {
            throw ConversionError.invalidInput("The PDF file could not be opened or contains no pages.")
        }
        return reconstructStructuredDocument(from: pdfDoc, title: title)
    }

    // MARK: - LibreOffice Execution Helpers

    private static func runLibreOfficeWithInfilterFallback(
        sourceURL: URL,
        outputFormat: FileFormat,
        convertArg: String,
        infilter: String,
        tempOut: URL,
        userInstallArg: String,
        fontEnvironmentOverrides: [String: String],
        runLibreOfficeWithEnv: @escaping @Sendable ([String], [String: String]) async throws -> Void
    ) async throws -> URL {
        let withFilterArgs = [
            userInstallArg,
            "--headless",
            "--norestore",
            "--nolockcheck",
            "--infilter=\(infilter)",
            "--convert-to", convertArg,
            "--outdir", tempOut.path,
            sourceURL.path
        ]

        var primaryError: Error?
        do {
            try await runLibreOfficeWithEnv(withFilterArgs, fontEnvironmentOverrides)
            if let located = try? locateLibreOfficeOutput(
                sourceURL: sourceURL,
                outputFormat: outputFormat,
                in: tempOut
            ) {
                return located
            }
        } catch {
            primaryError = error
            logger.debug("LibreOffice with --infilter=\(infilter, privacy: .public) failed for \(outputFormat.rawValue, privacy: .public); retrying without --infilter.")
        }

        try Task.checkCancellation()

        let fallbackArgs = [
            userInstallArg,
            "--headless",
            "--norestore",
            "--nolockcheck",
            "--convert-to", convertArg,
            "--outdir", tempOut.path,
            sourceURL.path
        ]

        do {
            try await runLibreOfficeWithEnv(fallbackArgs, fontEnvironmentOverrides)
        } catch {
            throw primaryError ?? error
        }

        return try locateLibreOfficeOutput(
            sourceURL: sourceURL,
            outputFormat: outputFormat,
            in: tempOut
        )
    }

    private static func locateLibreOfficeOutput(
        sourceURL: URL,
        outputFormat: FileFormat,
        in tempOut: URL
    ) throws -> URL {
        let expectedExt = outputFormat.fileExtension.lowercased()
        let expectedBase = sourceURL.deletingPathExtension().lastPathComponent
        let exactURL = tempOut.appendingPathComponent("\(expectedBase).\(outputFormat.fileExtension)")
        if FileManager.default.fileExists(atPath: exactURL.path) {
            return exactURL
        }

        if let contents = try? FileManager.default.contentsOfDirectory(
            at: tempOut,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        ),
           let matched = contents.first(where: { $0.pathExtension.lowercased() == expectedExt }) {
            return matched
        }

        throw ConversionError.engineExecutionFailed(
            "PDF conversion finished, but the \(outputFormat.displayName) file was not created.",
            underlyingError: nil
        )
    }

    // MARK: - Visual PDF Rasterization Helpers

    private static func renderPDFAsVisualHTML(
        from pdfURL: URL,
        baseName: String,
        dpi: Double,
        in directory: URL
    ) throws -> URL {
        guard let pdfDoc = PDFDocument(url: pdfURL), pdfDoc.pageCount > 0 else {
            throw ConversionError.invalidInput("The PDF file could not be opened or contains no pages.")
        }

        var imageTags: [String] = []

        for pageIndex in 0..<pdfDoc.pageCount {
            autoreleasepool {
                guard let page = pdfDoc.page(at: pageIndex),
                      let cgImage = renderUprightPageImage(page: page, dpi: dpi) else {
                    return
                }
                let pngData = NSMutableData()
                guard let dest = CGImageDestinationCreateWithData(
                    pngData as CFMutableData,
                    UTType.png.identifier as CFString,
                    1,
                    nil
                ) else {
                    return
                }
                CGImageDestinationAddImage(dest, cgImage, nil)
                guard CGImageDestinationFinalize(dest) else { return }

                let base64 = (pngData as Data).base64EncodedString()
                let isLast = (pageIndex == pdfDoc.pageCount - 1)
                let style = isLast
                    ? "display:block;width:100%;height:auto;"
                    : "display:block;width:100%;height:auto;page-break-after:always;"
                imageTags.append("<p style=\"margin:0;padding:0;\"><img src=\"data:image/png;base64,\(base64)\" style=\"\(style)\"/></p>")
            }
        }

        let html = """
        <!DOCTYPE html>
        <html>
        <head><meta charset="utf-8"><title>\(escapeHTML(baseName))</title></head>
        <body style="margin:0;padding:0;">
        \(imageTags.joined(separator: "\n"))
        </body>
        </html>
        """
        let htmlURL = directory.appendingPathComponent("\(baseName).html")
        try html.write(to: htmlURL, atomically: true, encoding: .utf8)
        return htmlURL
    }

    private static func renderPDFAsRasterizedPDF(
        from pdfURL: URL,
        baseName: String,
        dpi: Double,
        in directory: URL
    ) throws -> URL {
        guard let pdfDoc = PDFDocument(url: pdfURL), pdfDoc.pageCount > 0 else {
            throw ConversionError.invalidInput("The PDF file could not be opened or contains no pages.")
        }

        let rasterPDFURL = directory.appendingPathComponent("rasterized.pdf")
        let firstSize = pdfDoc.page(at: 0).map { PDFCoordinateGeometry.uprightSize(for: $0) }
            ?? CGSize(width: 792, height: 612)
        var defaultBox = CGRect(origin: .zero, size: firstSize)

        guard let pdfConsumer = CGDataConsumer(url: rasterPDFURL as CFURL),
              let pdfContext = CGContext(consumer: pdfConsumer, mediaBox: &defaultBox, nil) else {
            throw ConversionError.engineExecutionFailed(
                "Failed to create rasterized PDF context for \(baseName).",
                underlyingError: nil
            )
        }

        for pageIndex in 0..<pdfDoc.pageCount {
            autoreleasepool {
                guard let page = pdfDoc.page(at: pageIndex),
                      let rendered = renderUprightPageImage(page: page, dpi: dpi) else {
                    return
                }
                let uprightSize = PDFCoordinateGeometry.uprightSize(for: page)
                var pageBox = CGRect(origin: .zero, size: uprightSize)

                pdfContext.beginPDFPage([
                    kCGPDFContextMediaBox: Data(bytes: &pageBox, count: MemoryLayout<CGRect>.size) as CFData
                ] as CFDictionary)
                pdfContext.draw(rendered, in: pageBox)
                pdfContext.endPDFPage()
            }
        }
        pdfContext.closePDF()
        return rasterPDFURL
    }

    private static func renderUprightPageImage(
        page: PDFPage,
        dpi: Double,
        maxPixelDimension: CGFloat = 2400.0
    ) -> CGImage? {
        let cappedDPI = min(max(dpi, 96.0), 220.0)
        let baseScale = CGFloat(cappedDPI / 72.0)
        let uprightSize = PDFCoordinateGeometry.uprightSize(for: page)
        let maxSide = max(uprightSize.width, uprightSize.height, 1.0)
        let scale = min(baseScale, maxPixelDimension / maxSide)
        let pixelW = max(1, Int((uprightSize.width * scale).rounded(.up)))
        let pixelH = max(1, Int((uprightSize.height * scale).rounded(.up)))

        guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(
                  data: nil,
                  width: pixelW,
                  height: pixelH,
                  bitsPerComponent: 8,
                  bytesPerRow: 0,
                  space: colorSpace,
                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
              ) else {
            return nil
        }

        ctx.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 0, width: pixelW, height: pixelH))
        ctx.saveGState()
        ctx.scaleBy(x: scale, y: scale)
        drawPageUpright(page: page, targetRect: CGRect(origin: .zero, size: uprightSize), into: ctx)
        ctx.restoreGState()
        return ctx.makeImage()
    }

    private static func drawPageUpright(page: PDFPage, targetRect: CGRect, into context: CGContext) {
        context.saveGState()
        context.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
        context.fill(targetRect)
        context.clip(to: targetRect)
        if let cgPage = page.pageRef {
            let transform = cgPage.getDrawingTransform(.cropBox, rect: targetRect, rotate: 0, preserveAspectRatio: true)
            context.concatenate(transform)
            context.drawPDFPage(cgPage)
        } else {
            page.draw(with: .cropBox, to: context)
        }
        context.restoreGState()
    }

    // MARK: - Geometric Table Clustering (PDF -> Spreadsheet)

    private struct TableFragment {
        let rect: CGRect
        let text: String
    }

    private struct TableRowGroup {
        var rowY: CGFloat
        var items: [TableFragment]
    }

    static func extractClusteredTableRows(from pdfDocument: PDFDocument) -> [[String]] {
        var allRows: [[String]] = []

        for pageIndex in 0..<pdfDocument.pageCount {
            autoreleasepool {
                guard let page = pdfDocument.page(at: pageIndex) else { return }
                let pageRows = extractClusteredTableRows(from: page)
                allRows.append(contentsOf: pageRows)
            }
        }

        if allRows.isEmpty {
            let fallbackRows = extractPlainTextTableFallback(from: pdfDocument)
            return fallbackRows.isEmpty ? [[""]] : fallbackRows
        }

        return allRows
    }

    private static func extractClusteredTableRows(from page: PDFPage) -> [[String]] {
        let selectionBox = selectionBox(for: page)
        let lineSelections = page.selection(for: selectionBox)?.selectionsByLine() ?? []
        let nsPageText = (page.string ?? "") as NSString
        let totalPageChars = Int(page.numberOfCharacters)

        var fragments: [TableFragment] = []
        fragments.reserveCapacity(lineSelections.count)

        for lineSel in lineSelections {
            let rawString = lineSel.string ?? ""
            let trimmedLine = rawString.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmedLine.isEmpty else { continue }

            let rawBounds = lineSel.bounds(for: page)
            let lineRect = uprightRect(rawBounds, page: page)
            guard !lineRect.isEmpty else { continue }

            let charFragments = splitLineSelectionUsingCharacterBounds(
                lineSelection: lineSel,
                on: page,
                nsPageText: nsPageText,
                totalPageChars: totalPageChars,
                fallbackLineRect: lineRect
            )

            if !charFragments.isEmpty {
                fragments.append(contentsOf: charFragments)
                continue
            }

            let textFragments = splitLineStringProportionally(trimmedLine, lineRect: lineRect)
            fragments.append(contentsOf: textFragments)
        }

        guard !fragments.isEmpty else {
            return []
        }

        // Median fragment height determines row & column clustering tolerances
        let sortedHeights = fragments.map { max(4.0, $0.rect.height) }.sorted()
        let medianHeight = sortedHeights[sortedHeights.count / 2]
        let yTolerance = max(3.5, medianHeight * 0.45)

        // Sort top-to-bottom (descending PDF midY), then left-to-right
        let sortedByY = fragments.sorted { lhs, rhs in
            if abs(lhs.rect.midY - rhs.rect.midY) > 0.5 {
                return lhs.rect.midY > rhs.rect.midY
            }
            return lhs.rect.minX < rhs.rect.minX
        }

        var rowGroups: [TableRowGroup] = []
        for fragment in sortedByY {
            let yCenter = fragment.rect.midY
            if let lastIndex = rowGroups.indices.last,
               abs(yCenter - rowGroups[lastIndex].rowY) <= yTolerance {
                let count = CGFloat(rowGroups[lastIndex].items.count)
                rowGroups[lastIndex].rowY = (rowGroups[lastIndex].rowY * count + yCenter) / (count + 1.0)
                rowGroups[lastIndex].items.append(fragment)
            } else {
                rowGroups.append(TableRowGroup(rowY: yCenter, items: [fragment]))
            }
        }

        for idx in rowGroups.indices {
            rowGroups[idx].items.sort { $0.rect.minX < $1.rect.minX }
        }
        rowGroups.sort { $0.rowY > $1.rowY }

        // 1D clustering of column X-anchors
        let xTolerance = max(12.0, medianHeight * 1.1)
        let sortedXs = fragments.map { $0.rect.minX }.sorted()
        var columnClusters: [(mean: CGFloat, count: Int)] = []

        for x in sortedXs {
            if let lastIdx = columnClusters.indices.last,
               abs(x - columnClusters[lastIdx].mean) <= xTolerance {
                let c = columnClusters[lastIdx].count
                let newMean = (columnClusters[lastIdx].mean * CGFloat(c) + x) / CGFloat(c + 1)
                columnClusters[lastIdx] = (newMean, c + 1)
            } else {
                columnClusters.append((x, 1))
            }
        }

        let columnAnchors = columnClusters.map(\.mean)
        guard !columnAnchors.isEmpty else {
            return []
        }

        var rows: [[String]] = []
        rows.reserveCapacity(rowGroups.count)

        for group in rowGroups {
            var rowCells = Array(repeating: "", count: columnAnchors.count)
            for item in group.items {
                var bestCol = 0
                var bestDistance = abs(item.rect.minX - columnAnchors[0])
                for colIdx in 1..<columnAnchors.count {
                    let dist = abs(item.rect.minX - columnAnchors[colIdx])
                    if dist < bestDistance {
                        bestDistance = dist
                        bestCol = colIdx
                    }
                }

                if rowCells[bestCol].isEmpty {
                    rowCells[bestCol] = item.text
                } else {
                    rowCells[bestCol] += " \(item.text)"
                }
            }

            while rowCells.last?.isEmpty == true {
                rowCells.removeLast()
            }
            if !rowCells.isEmpty {
                rows.append(rowCells)
            }
        }

        return rows
    }

    private static func splitLineSelectionUsingCharacterBounds(
        lineSelection: PDFSelection,
        on page: PDFPage,
        nsPageText: NSString,
        totalPageChars: Int,
        fallbackLineRect: CGRect
    ) -> [TableFragment] {
        let rangeCount = lineSelection.numberOfTextRanges(on: page)
        guard rangeCount > 0, nsPageText.length > 0, totalPageChars > 0 else {
            return []
        }

        let fontHeight = max(6.0, fallbackLineRect.height)
        let xGapThreshold = max(6.0, fontHeight * 0.75)

        var output: [TableFragment] = []
        var currentText = ""
        var currentRect = CGRect.null
        var lastNonWhitespaceMaxX: CGFloat?
        var sawUsableBounds = false

        func flushCurrent() {
            let trimmed = currentText.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                let rect = currentRect.isNull ? fallbackLineRect : currentRect
                output.append(TableFragment(rect: rect, text: trimmed))
            }
            currentText = ""
            currentRect = .null
            lastNonWhitespaceMaxX = nil
        }

        for rIdx in 0..<rangeCount {
            let nsRange = lineSelection.range(at: rIdx, on: page)
            guard nsRange.location != NSNotFound,
                  nsRange.length > 0,
                  nsRange.location >= 0,
                  nsRange.location + nsRange.length <= nsPageText.length,
                  nsRange.location + nsRange.length <= totalPageChars else {
                continue
            }

            var cursor = nsRange.location
            let end = nsRange.location + nsRange.length

            while cursor < end {
                // Consume separator characters between word tokens while tracking tabs / multi-space breaks
                var sawNewline = false
                var sawTab = false
                var spaceCount = 0

                while cursor < end {
                    let ch = nsPageText.character(at: cursor)
                    if ch == 0x0A || ch == 0x0D { // \n or \r
                        sawNewline = true
                        cursor += 1
                    } else if ch == 0x09 { // \t
                        sawTab = true
                        cursor += 1
                    } else if ch == 0x20 || ch == 0xA0 { // space / nbsp
                        spaceCount += 1
                        cursor += 1
                    } else if let scalar = UnicodeScalar(ch), CharacterSet.whitespacesAndNewlines.contains(scalar) {
                        spaceCount += 1
                        cursor += 1
                    } else {
                        break
                    }
                }

                if sawNewline || sawTab || spaceCount >= 2 {
                    flushCurrent()
                }

                guard cursor < end else { break }

                // Collect contiguous non-whitespace word range
                let wordStart = cursor
                while cursor < end {
                    let ch = nsPageText.character(at: cursor)
                    if let scalar = UnicodeScalar(ch), CharacterSet.whitespacesAndNewlines.contains(scalar) {
                        break
                    }
                    cursor += 1
                }

                let wordRange = NSRange(location: wordStart, length: cursor - wordStart)
                guard wordRange.length > 0 else { continue }
                let wordText = nsPageText.substring(with: wordRange)

                let rawWordRect = page.selection(for: wordRange)?.bounds(for: page) ?? .null
                let wordRect = uprightRect(rawWordRect, page: page)
                let hasValidWordRect = !wordRect.isNull && !wordRect.isEmpty && wordRect.width > 0.05 && wordRect.height > 0.05
                if hasValidWordRect {
                    sawUsableBounds = true
                }

                var shouldSplitByGap = false
                if hasValidWordRect, let prevMaxX = lastNonWhitespaceMaxX {
                    let gap = wordRect.minX - prevMaxX
                    if gap >= xGapThreshold || gap < -xGapThreshold {
                        shouldSplitByGap = true
                    }
                }
                if hasValidWordRect, !currentRect.isNull,
                   abs(wordRect.midY - currentRect.midY) > max(4.0, fontHeight * 0.55) {
                    shouldSplitByGap = true
                }

                if shouldSplitByGap {
                    flushCurrent()
                } else if !currentText.isEmpty && (spaceCount == 1 || !sawNewline) {
                    currentText.append(" ")
                }

                currentText.append(wordText)
                if hasValidWordRect {
                    currentRect = currentRect.isNull ? wordRect : currentRect.union(wordRect)
                    lastNonWhitespaceMaxX = wordRect.maxX
                }
            }
        }

        flushCurrent()

        if !sawUsableBounds {
            return []
        }

        return output
    }

    private static func splitLineStringProportionally(_ line: String, lineRect: CGRect) -> [TableFragment] {
        let tokens: [String]
        if line.contains("\t") {
            tokens = line.split(separator: "\t", omittingEmptySubsequences: false)
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty }
        } else {
            tokens = splitWideWhitespaceTokens(line)
        }

        guard tokens.count > 1 else {
            return [TableFragment(rect: lineRect, text: line)]
        }

        let totalChars = max(1, tokens.reduce(0) { $0 + $1.count })
        var cursorX = lineRect.minX
        var fragments: [TableFragment] = []
        fragments.reserveCapacity(tokens.count)

        for token in tokens {
            let fraction = CGFloat(token.count) / CGFloat(totalChars)
            let width = max(4.0, lineRect.width * fraction)
            let rect = CGRect(x: cursorX, y: lineRect.minY, width: width, height: lineRect.height)
            fragments.append(TableFragment(rect: rect, text: token))
            cursorX += width
        }
        return fragments
    }

    private static func splitWideWhitespaceTokens(_ line: String) -> [String] {
        var cells: [String] = []
        var current = ""
        var spaceRun = 0

        for ch in line {
            if ch == " " {
                spaceRun += 1
            } else {
                if spaceRun == 1 && !current.isEmpty {
                    current.append(" ")
                } else if spaceRun >= 2 && !current.isEmpty {
                    let trimmed = current.trimmingCharacters(in: .whitespaces)
                    if !trimmed.isEmpty {
                        cells.append(trimmed)
                    }
                    current = ""
                }
                spaceRun = 0
                current.append(ch)
            }
        }

        let trailing = current.trimmingCharacters(in: .whitespaces)
        if !trailing.isEmpty {
            cells.append(trailing)
        }
        return cells
    }

    private static func extractPlainTextTableFallback(from pdfDocument: PDFDocument) -> [[String]] {
        var rows: [[String]] = []
        for pageIndex in 0..<pdfDocument.pageCount {
            autoreleasepool {
                guard let page = pdfDocument.page(at: pageIndex),
                      let text = page.string,
                      !text.isEmpty else {
                    return
                }
                for rawLine in text.components(separatedBy: .newlines) {
                    let trimmed = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !trimmed.isEmpty else { continue }
                    if trimmed.contains("\t") {
                        let cols = trimmed.split(separator: "\t", omittingEmptySubsequences: false)
                            .map { $0.trimmingCharacters(in: .whitespaces) }
                        rows.append(cols)
                    } else {
                        let cols = splitWideWhitespaceTokens(trimmed)
                        rows.append(cols.isEmpty ? [trimmed] : cols)
                    }
                }
            }
        }
        return rows
    }

    // MARK: - Structured Document Reconstruction (Markdown / HTML / EPUB / Text)

    private struct ReconstructedLine {
        let text: String
        let rect: CGRect
        let fontSize: Double
        let pageIndex: Int
    }

    private enum SemanticBlock {
        case heading(level: Int, text: String)
        case unorderedList([String])
        case orderedList([String])
        case paragraph(String)
    }

    static func reconstructStructuredDocument(
        from pdfDocument: PDFDocument,
        title: String
    ) -> (markdown: String, html: String, plainText: String) {
        var orderedPagesLines: [[ReconstructedLine]] = []
        orderedPagesLines.reserveCapacity(pdfDocument.pageCount)

        for pageIndex in 0..<pdfDocument.pageCount {
            autoreleasepool {
                guard let page = pdfDocument.page(at: pageIndex) else { return }
                let pageSize = PDFCoordinateGeometry.uprightSize(for: page)
                let box = selectionBox(for: page)
                let lineSelections = page.selection(for: box)?.selectionsByLine() ?? []

                var pageLines: [ReconstructedLine] = []
                for lineSel in lineSelections {
                    let raw = (lineSel.string ?? "")
                        .replacingOccurrences(of: "\r\n", with: " ")
                        .replacingOccurrences(of: "\r", with: " ")
                        .replacingOccurrences(of: "\n", with: " ")
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !raw.isEmpty else { continue }

                    let rect = uprightRect(lineSel.bounds(for: page), page: page)
                    let fontSize = averageFontSize(for: lineSel) ?? 12.0
                    pageLines.append(ReconstructedLine(
                        text: raw,
                        rect: rect,
                        fontSize: fontSize,
                        pageIndex: pageIndex
                    ))
                }

                if pageLines.isEmpty, let fallbackText = page.string {
                    let rawLines = fallbackText.components(separatedBy: .newlines)
                    var yCursor = pageSize.height - 36.0
                    for rawLine in rawLines {
                        let trimmed = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
                        guard !trimmed.isEmpty else { continue }
                        let rect = CGRect(x: 36.0, y: max(0, yCursor), width: max(20.0, pageSize.width - 72.0), height: 12.0)
                        pageLines.append(ReconstructedLine(text: trimmed, rect: rect, fontSize: 12.0, pageIndex: pageIndex))
                        yCursor -= 16.0
                    }
                }

                if !pageLines.isEmpty {
                    let ordered = orderLinesWithColumnDetection(pageLines, pageWidth: pageSize.width)
                    orderedPagesLines.append(ordered)
                }
            }
        }

        let allLines = orderedPagesLines.flatMap { $0 }
        let bodyFontSize = estimateBodyFontSize(from: allLines)
        let blocks = buildSemanticBlocks(from: orderedPagesLines, bodyFontSize: bodyFontSize)

        let markdown = renderMarkdown(from: blocks)
        let html = renderHTML(from: blocks, title: title)
        let plainText = renderPlainText(from: blocks)
        return (markdown: markdown, html: html, plainText: plainText)
    }

    private static func orderLinesWithColumnDetection(
        _ lines: [ReconstructedLine],
        pageWidth: CGFloat
    ) -> [ReconstructedLine] {
        guard lines.count >= 2, pageWidth > 1.0 else {
            return sortTopToBottomLeftToRight(lines)
        }

        let midX = pageWidth * 0.5
        let leftLines = lines.filter { $0.rect.maxX <= midX }
        let rightLines = lines.filter { $0.rect.minX >= midX }

        if !leftLines.isEmpty && !rightLines.isEmpty && (leftLines.count + rightLines.count == lines.count) {
            return sortTopToBottomLeftToRight(leftLines) + sortTopToBottomLeftToRight(rightLines)
        }

        return sortTopToBottomLeftToRight(lines)
    }

    private static func sortTopToBottomLeftToRight(_ lines: [ReconstructedLine]) -> [ReconstructedLine] {
        lines.sorted { lhs, rhs in
            let rowBandTol = max(3.5, min(lhs.rect.height, rhs.rect.height) * 0.45)
            if abs(lhs.rect.midY - rhs.rect.midY) > rowBandTol {
                return lhs.rect.midY > rhs.rect.midY
            }
            return lhs.rect.minX < rhs.rect.minX
        }
    }

    private static func averageFontSize(for selection: PDFSelection) -> Double? {
        guard let attributed = selection.attributedString, attributed.length > 0 else {
            return nil
        }

        var weightedSizeSum = 0.0
        var totalAttributedChars = 0

        attributed.enumerateAttribute(
            .font,
            in: NSRange(location: 0, length: attributed.length),
            options: []
        ) { value, range, _ in
            guard let font = value as? NSFont, font.pointSize > 0 else { return }
            weightedSizeSum += Double(font.pointSize) * Double(range.length)
            totalAttributedChars += range.length
        }

        guard totalAttributedChars > 0 else {
            return nil
        }
        return weightedSizeSum / Double(totalAttributedChars)
    }

    private static func estimateBodyFontSize(from lines: [ReconstructedLine]) -> Double {
        guard !lines.isEmpty else { return 12.0 }

        var counts: [Double: Int] = [:]
        for line in lines {
            let bucket = (line.fontSize * 2.0).rounded() / 2.0
            counts[bucket, default: 0] += max(1, line.text.count)
        }

        if let mode = counts.max(by: { lhs, rhs in
            if lhs.value != rhs.value {
                return lhs.value < rhs.value
            }
            return lhs.key > rhs.key
        })?.key, mode > 0 {
            return mode
        }

        let sorted = lines.map(\.fontSize).sorted()
        return max(6.0, sorted[sorted.count / 2])
    }

    private static func buildSemanticBlocks(
        from pages: [[ReconstructedLine]],
        bodyFontSize: Double
    ) -> [SemanticBlock] {
        var blocks: [SemanticBlock] = []
        var activeParagraph = ""
        var activeUnorderedItems: [String] = []
        var activeOrderedItems: [String] = []
        var previousLine: ReconstructedLine?

        func flushParagraph() {
            let trimmed = activeParagraph.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                blocks.append(.paragraph(trimmed))
            }
            activeParagraph = ""
        }

        func flushLists() {
            if !activeUnorderedItems.isEmpty {
                blocks.append(.unorderedList(activeUnorderedItems))
                activeUnorderedItems.removeAll()
            }
            if !activeOrderedItems.isEmpty {
                blocks.append(.orderedList(activeOrderedItems))
                activeOrderedItems.removeAll()
            }
        }

        for pageLines in pages {
            for line in pageLines {
                let text = line.text

                if line.fontSize >= bodyFontSize * 1.45 {
                    flushParagraph()
                    flushLists()
                    blocks.append(.heading(level: 1, text: text))
                    previousLine = line
                    continue
                }

                if line.fontSize >= bodyFontSize * 1.20 {
                    flushParagraph()
                    flushLists()
                    blocks.append(.heading(level: 2, text: text))
                    previousLine = line
                    continue
                }

                if let bulletItem = parseUnorderedListItem(text) {
                    flushParagraph()
                    if !activeOrderedItems.isEmpty {
                        blocks.append(.orderedList(activeOrderedItems))
                        activeOrderedItems.removeAll()
                    }
                    activeUnorderedItems.append(bulletItem)
                    previousLine = line
                    continue
                }

                if let orderedItem = parseOrderedListItem(text) {
                    flushParagraph()
                    if !activeUnorderedItems.isEmpty {
                        blocks.append(.unorderedList(activeUnorderedItems))
                        activeUnorderedItems.removeAll()
                    }
                    activeOrderedItems.append(orderedItem)
                    previousLine = line
                    continue
                }

                flushLists()

                var startsNewParagraph = false
                if let prev = previousLine {
                    if prev.pageIndex != line.pageIndex {
                        if let lastChar = activeParagraph.last, ".!?:".contains(lastChar) {
                            startsNewParagraph = true
                        }
                    } else {
                        let verticalGap = prev.rect.minY - line.rect.maxY
                        let lineGapThreshold = max(bodyFontSize * 1.15, 12.0)
                        let jumpedColumn = line.rect.midY > prev.rect.midY + max(20.0, bodyFontSize * 2.0)
                        if verticalGap > lineGapThreshold || jumpedColumn {
                            startsNewParagraph = true
                        }
                    }
                }

                if startsNewParagraph {
                    flushParagraph()
                }

                if activeParagraph.isEmpty {
                    activeParagraph = text
                } else {
                    activeParagraph += " \(text)"
                }

                previousLine = line
            }
        }

        flushParagraph()
        flushLists()
        return blocks
    }

    private static func parseUnorderedListItem(_ line: String) -> String? {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        let glyphBullets = ["•", "◦", "▪"]
        for glyph in glyphBullets {
            if trimmed.hasPrefix(glyph) {
                let rest = String(trimmed.dropFirst(glyph.count)).trimmingCharacters(in: .whitespaces)
                return rest.isEmpty ? nil : rest
            }
        }
        for prefix in ["- ", "* "] {
            if trimmed.hasPrefix(prefix) {
                let rest = String(trimmed.dropFirst(prefix.count)).trimmingCharacters(in: .whitespaces)
                return rest.isEmpty ? nil : rest
            }
        }
        return nil
    }

    private static func parseOrderedListItem(_ line: String) -> String? {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        var digitCount = 0
        var idx = trimmed.startIndex
        while idx < trimmed.endIndex, trimmed[idx].isNumber {
            digitCount += 1
            idx = trimmed.index(after: idx)
        }
        guard digitCount > 0, idx < trimmed.endIndex else {
            return nil
        }
        let delimiter = trimmed[idx]
        guard delimiter == "." || delimiter == ")" else {
            return nil
        }
        let afterDelimiter = trimmed.index(after: idx)
        guard afterDelimiter < trimmed.endIndex, trimmed[afterDelimiter] == " " else {
            return nil
        }
        let rest = String(trimmed[trimmed.index(after: afterDelimiter)...]).trimmingCharacters(in: .whitespaces)
        return rest.isEmpty ? nil : rest
    }

    private static func renderMarkdown(from blocks: [SemanticBlock]) -> String {
        var chunks: [String] = []
        chunks.reserveCapacity(blocks.count)

        for block in blocks {
            switch block {
            case .heading(let level, let text):
                let prefix = (level == 1) ? "#" : "##"
                chunks.append("\(prefix) \(text)")
            case .unorderedList(let items):
                chunks.append(items.map { "- \($0)" }.joined(separator: "\n"))
            case .orderedList(let items):
                let lines = items.enumerated().map { "\($0.offset + 1). \($0.element)" }
                chunks.append(lines.joined(separator: "\n"))
            case .paragraph(let text):
                chunks.append(text)
            }
        }

        return chunks.isEmpty ? "" : chunks.joined(separator: "\n\n") + "\n"
    }

    private static func renderHTML(from blocks: [SemanticBlock], title: String) -> String {
        var bodyParts: [String] = []
        bodyParts.reserveCapacity(blocks.count)

        for block in blocks {
            switch block {
            case .heading(let level, let text):
                let tag = (level == 1) ? "h1" : "h2"
                bodyParts.append("<\(tag)>\(escapeHTML(text))</\(tag)>")
            case .unorderedList(let items):
                let li = items.map { "<li>\(escapeHTML($0))</li>" }.joined(separator: "\n")
                bodyParts.append("<ul>\n\(li)\n</ul>")
            case .orderedList(let items):
                let li = items.map { "<li>\(escapeHTML($0))</li>" }.joined(separator: "\n")
                bodyParts.append("<ol>\n\(li)\n</ol>")
            case .paragraph(let text):
                bodyParts.append("<p>\(escapeHTML(text))</p>")
            }
        }

        let bodyHTML = bodyParts.joined(separator: "\n")
        return """
        <!DOCTYPE html>
        <html>
        <head>
        <meta charset="utf-8">
        <title>\(escapeHTML(title))</title>
        <style>
        body { font-family: -apple-system, BlinkMacSystemFont, "Helvetica Neue", sans-serif; line-height: 1.6; max-width: 780px; margin: 2rem auto; padding: 0 1.25rem; color: #1d1d1f; }
        h1, h2 { line-height: 1.25; margin-top: 1.5em; }
        p { margin: 0.8em 0; }
        ul, ol { margin: 0.8em 0; padding-left: 1.5em; }
        </style>
        </head>
        <body>
        \(bodyHTML)
        </body>
        </html>
        """
    }

    private static func renderPlainText(from blocks: [SemanticBlock]) -> String {
        var chunks: [String] = []
        chunks.reserveCapacity(blocks.count)

        for block in blocks {
            switch block {
            case .heading(_, let text):
                chunks.append(text)
            case .unorderedList(let items):
                chunks.append(items.map { "- \($0)" }.joined(separator: "\n"))
            case .orderedList(let items):
                let lines = items.enumerated().map { "\($0.offset + 1). \($0.element)" }
                chunks.append(lines.joined(separator: "\n"))
            case .paragraph(let text):
                chunks.append(text)
            }
        }

        return chunks.isEmpty ? "" : chunks.joined(separator: "\n\n") + "\n"
    }

    private static func escapeHTML(_ string: String) -> String {
        string
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
    }

    // MARK: - Geometry Helpers

    private static func selectionBox(for page: PDFPage) -> CGRect {
        let crop = page.bounds(for: .cropBox)
        if !crop.isEmpty && !crop.isInfinite {
            return crop
        }
        return page.bounds(for: .mediaBox)
    }

    private static func uprightRect(_ rect: CGRect, page: PDFPage) -> CGRect {
        guard !rect.isNull && !rect.isEmpty else { return rect }
        let raw = page.bounds(for: .mediaBox)
        let rot = PDFCoordinateGeometry.normalizedRotation(page.rotation)
        let tx = rect.minX - raw.minX
        let ty = rect.minY - raw.minY
        switch rot {
        case 90:
            return CGRect(x: ty, y: raw.width - (tx + rect.width), width: rect.height, height: rect.width)
        case 180:
            return CGRect(x: raw.width - (tx + rect.width), y: raw.height - (ty + rect.height), width: rect.width, height: rect.height)
        case 270:
            return CGRect(x: raw.height - (ty + rect.height), y: tx, width: rect.height, height: rect.width)
        default:
            return CGRect(x: tx, y: ty, width: rect.width, height: rect.height)
        }
    }
}
