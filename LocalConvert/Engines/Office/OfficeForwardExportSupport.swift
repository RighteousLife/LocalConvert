import Foundation

// MARK: - Forward & Cross-Office LibreOffice Export Support

enum OfficeForwardExportSupport: Sendable {

    private static let maxArchiveEntries = 4096
    private static let maxListingStdoutBytes = 2 * 1024 * 1024
    private static let maxSubprocessStderrBytes = 256 * 1024
    private static let maxStagedWorksheets = 64
    private static let maxWorksheetXMLBytes = 50 * 1024 * 1024
    private static let maxEPUBChapters = 128
    private static let maxEPUBMetadataXMLBytes = 2 * 1024 * 1024
    private static let maxEPUBSingleChapterBytes = 5 * 1024 * 1024
    private static let maxEPUBTotalHTMLBytes = 25 * 1024 * 1024
    private static let archiveListTimeoutSeconds: TimeInterval = 15.0
    private static let archiveProcessTimeoutSeconds: TimeInterval = 30.0

    // MARK: - Export Filter Arguments

    static func pdfExportFilterArgument(for inputFormat: FileFormat) -> String {
        switch inputFormat {
        case .pptx, .ppt, .potx, .pptm, .ppsx, .pps, .odp:
            return #"pdf:impress_pdf_Export:{"UseLosslessCompression":{"type":"boolean","value":"true"},"UseTaggedPDF":{"type":"boolean","value":"true"},"EmbedStandardFonts":{"type":"boolean","value":"true"},"ExportNotesPages":{"type":"boolean","value":"false"}}"#
        case .xlsx, .xls, .xltx, .xlsm, .xlsb, .ods, .csv, .tsv:
            return #"pdf:calc_pdf_Export:{"UseLosslessCompression":{"type":"boolean","value":"true"},"UseTaggedPDF":{"type":"boolean","value":"true"},"EmbedStandardFonts":{"type":"boolean","value":"true"},"SinglePageSheets":{"type":"boolean","value":"false"}}"#
        default:
            return #"pdf:writer_pdf_Export:{"UseLosslessCompression":{"type":"boolean","value":"true"},"UseTaggedPDF":{"type":"boolean","value":"true"},"EmbedStandardFonts":{"type":"boolean","value":"true"}}"#
        }
    }

    static func libreOfficeConvertToArgument(for outputFormat: FileFormat, inputFormat: FileFormat) -> String {
        if outputFormat == .pdf {
            return pdfExportFilterArgument(for: inputFormat)
        }
        if outputFormat == .tsv {
            return "csv:Text - txt - csv (StarCalc):9,34,76"
        }
        return outputFormat == .pdf ? "pdf" : outputFormat.fileExtension
    }

    // MARK: - XLSX Fit Columns to Page Width Staging

    static func stageXLSXWithFitColumnsToPageWidth(from sourceURL: URL, in tempRoot: URL) async throws -> URL {
        try Task.checkCancellation()
        try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)

        let stagedURL = tempRoot.appendingPathComponent("staged_fit.xlsx")
        try? FileManager.default.removeItem(at: stagedURL)
        try FileManager.default.copyItem(at: sourceURL, to: stagedURL)

        let stageWorkDir = tempRoot.appendingPathComponent("xlsx-fit-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: stageWorkDir, withIntermediateDirectories: true)
        defer {
            try? FileManager.default.removeItem(at: stageWorkDir)
        }

        let entries = try await listArchiveEntries(at: stagedURL, validationRoot: stageWorkDir)
        let sheetEntries = entries.filter { entry in
            entry.hasPrefix("xl/worksheets/")
                && entry.lowercased().hasSuffix(".xml")
                && !entry.dropFirst("xl/worksheets/".count).contains("/")
        }

        guard !sheetEntries.isEmpty else {
            throw ConversionError.invalidInput("XLSX workbook contains no worksheet XML entries.")
        }
        guard sheetEntries.count <= maxStagedWorksheets else {
            throw ConversionError.invalidInput("XLSX workbook exceeds the \(maxStagedWorksheets)-worksheet limit for page-width staging.")
        }

        let escapedSheetEntries = sheetEntries.map(SafeXMLParserFactory.escapeUnzipGlobPattern)
        let unpackProc = Process()
        unpackProc.executableURL = URL(fileURLWithPath: "/usr/bin/unzip")
        unpackProc.arguments = ["-q", "-o", stagedURL.path] + escapedSheetEntries + ["-d", stageWorkDir.path]
        let unpackOutput = try await AsyncProcessRunner.run(
            unpackProc,
            stdin: .nullDevice,
            timeout: archiveProcessTimeoutSeconds,
            maxStdoutBytes: 1 * 1024 * 1024,
            maxStderrBytes: maxSubprocessStderrBytes
        )
        guard unpackOutput.terminationStatus == 0 else {
            throw ConversionError.engineExecutionFailed(
                "Failed to unpack worksheet XML entries for page-width staging.",
                underlyingError: String(data: unpackOutput.stderr, encoding: .utf8)
            )
        }

        var totalWorksheetBytes = 0
        for entry in sheetEntries {
            try Task.checkCancellation()
            let sheetURL = try ArchiveInspectorEngine.validateEntryPath(entry, destinationRoot: stageWorkDir)
            let resourceValues = try sheetURL.resourceValues(forKeys: [.isSymbolicLinkKey, .isRegularFileKey, .fileSizeKey])
            let fileSize = resourceValues.fileSize ?? 0
            totalWorksheetBytes += fileSize
            guard resourceValues.isSymbolicLink != true,
                  resourceValues.isRegularFile == true,
                  fileSize <= maxWorksheetXMLBytes,
                  totalWorksheetBytes <= maxWorksheetXMLBytes else {
                throw ConversionError.invalidInput("Worksheet XML entry is invalid or exceeds size limits: \(entry)")
            }

            let xml = try String(contentsOf: sheetURL, encoding: .utf8)
            let patched = patchWorksheetXMLForFitToPageWidth(xml)
            try patched.write(to: sheetURL, atomically: true, encoding: .utf8)
        }

        let zipProc = Process()
        zipProc.executableURL = URL(fileURLWithPath: "/usr/bin/zip")
        zipProc.currentDirectoryURL = stageWorkDir
        zipProc.arguments = ["-q", stagedURL.path] + sheetEntries
        let zipOutput = try await AsyncProcessRunner.run(
            zipProc,
            stdin: .nullDevice,
            timeout: archiveProcessTimeoutSeconds,
            maxStdoutBytes: 1 * 1024 * 1024,
            maxStderrBytes: maxSubprocessStderrBytes
        )
        guard zipOutput.terminationStatus == 0 else {
            throw ConversionError.engineExecutionFailed(
                "Failed to repackage staged XLSX archive.",
                underlyingError: String(data: zipOutput.stderr, encoding: .utf8)
            )
        }

        return stagedURL
    }

    static func patchWorksheetXMLForFitToPageWidth(_ xml: String) -> String {
        var result = xml
        result = ensureSheetPrFitToPage(in: result)
        result = ensurePageSetupFitToWidth(in: result)
        return result
    }

    private static func ensureSheetPrFitToPage(in xml: String) -> String {
        // 1. Self-closing <sheetPr .../>
        if let selfClosingRange = firstMatchRange(pattern: #"<sheetPr\b([^>]*)/>"#, in: xml),
           let attrsRange = firstCaptureGroupRange(pattern: #"<sheetPr\b([^>]*)/>"#, in: xml, group: 1) {
            let rawAttrs = String(xml[attrsRange]).trimmingCharacters(in: .whitespacesAndNewlines)
            let attrPart = rawAttrs.isEmpty ? "" : " \(rawAttrs)"
            let replacement = "<sheetPr\(attrPart)><pageSetUpPr fitToPage=\"1\"/></sheetPr>"
            var updated = xml
            updated.replaceSubrange(selfClosingRange, with: replacement)
            return updated
        }

        // 2. Non-self-closing <sheetPr ...>...</sheetPr>
        if let openTagRange = firstMatchRange(pattern: #"<sheetPr\b[^>]*>"#, in: xml),
           let closeTagRange = firstMatchRange(pattern: #"</sheetPr>"#, in: xml, startingAt: openTagRange.upperBound) {
            let innerRange = openTagRange.upperBound..<closeTagRange.lowerBound
            let inner = String(xml[innerRange])
            let updatedInner: String
            if let pageSetUpMatch = firstMatchRange(pattern: #"<pageSetUpPr\b([^>]*?)(/?)>"#, in: inner),
               let attrsRange = firstCaptureGroupRange(pattern: #"<pageSetUpPr\b([^>]*?)(/?)>"#, in: inner, group: 1),
               let slashRange = firstCaptureGroupRange(pattern: #"<pageSetUpPr\b([^>]*?)(/?)>"#, in: inner, group: 2) {
                let attrs = upsertXMLAttribute(name: "fitToPage", value: "1", in: String(inner[attrsRange]))
                let slash = String(inner[slashRange])
                var copy = inner
                copy.replaceSubrange(pageSetUpMatch, with: "<pageSetUpPr\(attrs)\(slash)>")
                updatedInner = copy
            } else {
                updatedInner = inner + "<pageSetUpPr fitToPage=\"1\"/>"
            }

            var updated = xml
            updated.replaceSubrange(innerRange, with: updatedInner)
            return updated
        }

        // 3. No <sheetPr> element: insert right before <dimension, <sheetViews, <sheetFormatPr, <cols, or <sheetData
        let insertionTag = "<sheetPr><pageSetUpPr fitToPage=\"1\"/></sheetPr>"
        let anchorPatterns = [
            #"<dimension\b"#,
            #"<sheetViews\b"#,
            #"<sheetFormatPr\b"#,
            #"<cols\b"#,
            #"<sheetData\b"#
        ]
        var earliestAnchor: String.Index?
        for pattern in anchorPatterns {
            if let match = firstMatchRange(pattern: pattern, in: xml) {
                if earliestAnchor == nil || match.lowerBound < earliestAnchor! {
                    earliestAnchor = match.lowerBound
                }
            }
        }
        if let anchor = earliestAnchor {
            var updated = xml
            updated.insert(contentsOf: insertionTag, at: anchor)
            return updated
        }

        if let worksheetOpen = firstMatchRange(pattern: #"<worksheet\b[^>]*>"#, in: xml) {
            var updated = xml
            updated.insert(contentsOf: insertionTag, at: worksheetOpen.upperBound)
            return updated
        }

        return xml
    }

    private static func ensurePageSetupFitToWidth(in xml: String) -> String {
        if let fullRange = firstMatchRange(pattern: #"<pageSetup\b([^>]*?)(/?)>"#, in: xml),
           let attrsRange = firstCaptureGroupRange(pattern: #"<pageSetup\b([^>]*?)(/?)>"#, in: xml, group: 1),
           let slashRange = firstCaptureGroupRange(pattern: #"<pageSetup\b([^>]*?)(/?)>"#, in: xml, group: 2) {
            var attrs = String(xml[attrsRange])
            attrs = upsertXMLAttribute(name: "fitToWidth", value: "1", in: attrs)
            attrs = upsertXMLAttribute(name: "fitToHeight", value: "0", in: attrs)
            let slash = String(xml[slashRange])
            var updated = xml
            updated.replaceSubrange(fullRange, with: "<pageSetup\(attrs)\(slash)>")
            return updated
        }

        if let worksheetClose = xml.range(of: "</worksheet>") {
            var updated = xml
            updated.insert(contentsOf: "<pageSetup orientation=\"landscape\" fitToWidth=\"1\" fitToHeight=\"0\"/>", at: worksheetClose.lowerBound)
            return updated
        }

        return xml
    }

    private static func upsertXMLAttribute(name: String, value: String, in rawAttributes: String) -> String {
        let escapedName = NSRegularExpression.escapedPattern(for: name)
        let pattern = #"\b"# + escapedName + #"\s*=\s*(?:"[^"]*"|'[^']*')"#
        if let match = firstMatchRange(pattern: pattern, in: rawAttributes) {
            var updated = rawAttributes
            updated.replaceSubrange(match, with: "\(name)=\"\(value)\"")
            return updated
        }
        let trimmedRight = rawAttributes.replacingOccurrences(of: #"\s+$"#, with: "", options: .regularExpression)
        if trimmedRight.isEmpty {
            return " \(name)=\"\(value)\""
        }
        return "\(trimmedRight) \(name)=\"\(value)\""
    }

    // MARK: - EPUB to HTML Staging

    static func stageEPUBAsHTML(from epubURL: URL, in tempRoot: URL) async throws -> URL {
        try Task.checkCancellation()
        try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)

        let validationRoot = tempRoot.appendingPathComponent("epub-check-\(UUID().uuidString)", isDirectory: true)
        let allEntries = try await listArchiveEntries(at: epubURL, validationRoot: validationRoot)
        let fileEntries = allEntries.filter { !$0.hasSuffix("/") }
        let entrySet = Set(fileEntries)

        let opfPath = try await resolveEPUBOPFPath(from: epubURL, entries: fileEntries, entrySet: entrySet)
        let chapterEntries = try await resolveEPUBChapterEntries(
            from: epubURL,
            opfPath: opfPath,
            entries: fileEntries,
            entrySet: entrySet
        )

        guard !chapterEntries.isEmpty else {
            throw ConversionError.invalidInput("The EPUB archive does not contain readable HTML or XHTML chapters.")
        }

        var bodySections: [String] = []
        var totalExtractedBytes = 0
        var totalBodyBytes = 0

        for chapterEntry in chapterEntries.prefix(maxEPUBChapters) {
            try Task.checkCancellation()
            let remainingBudget = maxEPUBTotalHTMLBytes - totalExtractedBytes
            guard remainingBudget > 0 else {
                throw ConversionError.invalidInput("EPUB archive exceeded maximum aggregate extracted HTML budget.")
            }

            let chapterData = try await readArchiveEntryData(
                at: epubURL,
                entryPath: chapterEntry,
                maxBytes: min(maxEPUBSingleChapterBytes, remainingBudget)
            )
            guard !chapterData.isEmpty else { continue }
            totalExtractedBytes += chapterData.count

            let rawHTML = decodeHTMLString(from: chapterData)
            let bodyFragment = extractHTMLBodyFragment(from: rawHTML)
            let trimmed = bodyFragment.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }

            let section = "<section>\n\(trimmed)\n</section>"
            let sectionBytes = section.utf8.count
            if totalBodyBytes + sectionBytes > maxEPUBTotalHTMLBytes {
                throw ConversionError.invalidInput("EPUB archive exceeded maximum staged HTML size limit.")
            }
            bodySections.append(section)
            totalBodyBytes += sectionBytes
        }

        guard !bodySections.isEmpty else {
            throw ConversionError.invalidInput("The EPUB archive contains no readable text content.")
        }

        let stagedHTML = """
        <!DOCTYPE html>
        <html>
        <head>
        <meta charset="utf-8">
        <style>
        \(documentPrintStylesheetCSS)
        </style>
        </head>
        <body>
        \(bodySections.joined(separator: "\n"))
        </body>
        </html>
        """

        let stagedHTMLURL = tempRoot.appendingPathComponent("staged_epub.html")
        try stagedHTML.write(to: stagedHTMLURL, atomically: true, encoding: .utf8)
        return stagedHTMLURL
    }

    // MARK: - Markdown & HTML Typography Staging for PDF

    static let documentPrintStylesheetCSS: String = """
    @page {
        size: A4;
        margin: 20mm 18mm;
    }
    html, body {
        font-family: -apple-system, BlinkMacSystemFont, "SF Pro Text", "Helvetica Neue", "Liberation Sans", Arial, sans-serif;
        font-size: 11pt;
        line-height: 1.55;
        color: #1d1f23;
        background: #ffffff;
        margin: 0;
        padding: 0;
    }
    h1, h2, h3, h4, h5, h6 {
        font-weight: 600;
        line-height: 1.25;
        color: #111317;
        margin-top: 1.25em;
        margin-bottom: 0.45em;
        page-break-after: avoid;
    }
    h1 { font-size: 20pt; border-bottom: 1px solid #d8dee4; padding-bottom: 4pt; }
    h2 { font-size: 16pt; border-bottom: 1px solid #eaeef2; padding-bottom: 3pt; }
    h3 { font-size: 13pt; }
    h4 { font-size: 11.5pt; color: #374151; }
    p { margin: 0 0 0.7em 0; }
    a { color: #0969da; text-decoration: none; }
    code {
        font-family: "SF Mono", Menlo, Monaco, "Liberation Mono", monospace;
        font-size: 9.5pt;
        background-color: #f3f5f8;
        padding: 1pt 3.5pt;
        border-radius: 3pt;
    }
    pre {
        font-family: "SF Mono", Menlo, Monaco, "Liberation Mono", monospace;
        font-size: 9pt;
        line-height: 1.45;
        background-color: #f3f5f8;
        border: 1px solid #d8dee4;
        border-radius: 4pt;
        padding: 8pt 10pt;
        margin: 0.8em 0;
        white-space: pre-wrap;
        word-wrap: break-word;
    }
    pre code {
        background-color: transparent;
        padding: 0;
        font-size: 9pt;
    }
    blockquote {
        margin: 0.8em 0;
        padding: 4pt 10pt;
        border-left: 3pt solid #3b82f6;
        background-color: #f8fafc;
        color: #4b5563;
    }
    ul, ol { margin: 0.55em 0 0.75em 0; padding-left: 18pt; }
    li { margin: 0.2em 0; }
    hr { border: none; border-top: 1px solid #d8dee4; margin: 1.2em 0; }
    table {
        border-collapse: collapse;
        width: 100%;
        margin: 0.9em 0;
        font-size: 10pt;
    }
    th, td {
        border: 1px solid #cfd7df;
        padding: 5pt 8pt;
        text-align: left;
        vertical-align: top;
    }
    th {
        background-color: #f3f5f8;
        font-weight: 600;
        color: #111317;
    }
    img { max-width: 100%; height: auto; }
    section { margin-bottom: 1em; }
    """

    static func stageMarkdownAsHTML(from markdownURL: URL, in tempRoot: URL) throws -> URL {
        try Task.checkCancellation()
        try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)

        let rawData = try Data(contentsOf: markdownURL)
        var text = decodeHTMLString(from: rawData)
        if text.hasPrefix("\u{FEFF}") {
            text.removeFirst()
        }
        let title = markdownURL.deletingPathExtension().lastPathComponent
        let html = renderMarkdownToStyledHTML(text, title: title)
        let stagedURL = tempRoot.appendingPathComponent("staged_markdown.html")
        try html.write(to: stagedURL, atomically: true, encoding: .utf8)
        return stagedURL
    }

    static func stageHTMLForPDF(from htmlURL: URL, in tempRoot: URL) throws -> URL {
        try Task.checkCancellation()
        try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)

        let rawData = try Data(contentsOf: htmlURL)
        var html = decodeHTMLString(from: rawData)
        if html.hasPrefix("\u{FEFF}") {
            html.removeFirst()
        }

        let hasHead = firstMatchRange(pattern: #"<head\b[^>]*>"#, in: html, options: [.caseInsensitive]) != nil
        let hasCharset = firstMatchRange(pattern: #"<meta\b[^>]*charset\s*="#, in: html, options: [.caseInsensitive]) != nil
        let hasPageRule = html.range(of: "@page", options: [.caseInsensitive]) != nil

        let baseInjection: String = {
            var pieces: [String] = []
            if !hasCharset {
                pieces.append(#"<meta charset="utf-8">"#)
            }
            if !hasPageRule {
                pieces.append("""
                <style>
                @page { size: A4; margin: 20mm 18mm; }
                body { font-family: -apple-system, BlinkMacSystemFont, "SF Pro Text", "Helvetica Neue", "Liberation Sans", Arial, sans-serif; line-height: 1.55; }
                pre, code { font-family: "SF Mono", Menlo, Monaco, "Liberation Mono", monospace; }
                table { border-collapse: collapse; }
                </style>
                """)
            }
            return pieces.joined(separator: "\n")
        }()

        let stagedHTML: String
        if !hasHead {
            let trimmed = html.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.lowercased().hasPrefix("<!doctype") || trimmed.lowercased().hasPrefix("<html") {
                if let htmlOpen = firstMatchRange(pattern: #"<html\b[^>]*>"#, in: html, options: [.caseInsensitive]) {
                    var copy = html
                    copy.insert(contentsOf: "\n<head>\n\(baseInjection)\n</head>", at: htmlOpen.upperBound)
                    stagedHTML = copy
                } else {
                    stagedHTML = html
                }
            } else {
                stagedHTML = """
                <!DOCTYPE html>
                <html>
                <head>
                <meta charset="utf-8">
                <style>
                \(documentPrintStylesheetCSS)
                </style>
                </head>
                <body>
                \(html)
                </body>
                </html>
                """
            }
        } else if !baseInjection.isEmpty,
                  let headOpen = firstMatchRange(pattern: #"<head\b[^>]*>"#, in: html, options: [.caseInsensitive]) {
            var copy = html
            copy.insert(contentsOf: "\n\(baseInjection)\n", at: headOpen.upperBound)
            stagedHTML = copy
        } else {
            stagedHTML = html
        }

        let stagedURL = tempRoot.appendingPathComponent("staged_html.html")
        try stagedHTML.write(to: stagedURL, atomically: true, encoding: .utf8)
        return stagedURL
    }

    static func renderMarkdownToStyledHTML(_ markdown: String, title: String = "Document") -> String {
        let escapedTitle = escapeHTMLText(title)
        let bodyHTML = renderMarkdownBodyToHTML(markdown)
        return """
        <!DOCTYPE html>
        <html lang="en">
        <head>
        <meta charset="utf-8">
        <title>\(escapedTitle)</title>
        <style>
        \(documentPrintStylesheetCSS)
        </style>
        </head>
        <body>
        \(bodyHTML)
        </body>
        </html>
        """
    }

    private enum MarkdownExportListKind {
        case unordered
        case ordered
    }

    private static func renderMarkdownBodyToHTML(_ markdown: String) -> String {
        let normalized = markdown
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        let lines = normalized.components(separatedBy: "\n")

        var htmlParts: [String] = []
        var inCodeBlock = false
        var codeFenceLang = ""
        var codeLines: [String] = []
        var activeList: MarkdownExportListKind?
        var paragraphBuffer: [String] = []

        func flushParagraph() {
            guard !paragraphBuffer.isEmpty else { return }
            let joined = paragraphBuffer.joined(separator: " ")
            htmlParts.append("<p>\(renderMarkdownInlineToHTML(joined))</p>")
            paragraphBuffer.removeAll()
        }

        func closeList() {
            if let list = activeList {
                htmlParts.append(list == .unordered ? "</ul>" : "</ol>")
                activeList = nil
            }
        }

        var idx = 0
        while idx < lines.count {
            let line = lines[idx]
            let trimmed = line.trimmingCharacters(in: .whitespaces)

            if trimmed.hasPrefix("```") {
                flushParagraph()
                closeList()
                if !inCodeBlock {
                    inCodeBlock = true
                    codeFenceLang = String(trimmed.dropFirst(3)).trimmingCharacters(in: .whitespaces)
                    codeLines.removeAll()
                } else {
                    let classAttr = codeFenceLang.isEmpty ? "" : " class=\"language-\(escapeHTMLText(codeFenceLang))\""
                    htmlParts.append("<pre><code\(classAttr)>\(escapeHTMLText(codeLines.joined(separator: "\n")))</code></pre>")
                    inCodeBlock = false
                    codeFenceLang = ""
                    codeLines.removeAll()
                }
                idx += 1
                continue
            }

            if inCodeBlock {
                codeLines.append(line)
                idx += 1
                continue
            }

            if trimmed.isEmpty {
                flushParagraph()
                closeList()
                idx += 1
                continue
            }

            // Markdown pipe table (header row + separator row)
            if idx + 1 < lines.count,
               let headerCells = parseMarkdownTableRow(trimmed),
               let alignments = parseMarkdownTableSeparator(lines[idx + 1].trimmingCharacters(in: .whitespaces)),
               headerCells.count == alignments.count {
                flushParagraph()
                closeList()

                var tableHTML = "<table><thead><tr>"
                for (colIdx, cell) in headerCells.enumerated() {
                    let alignStyle = alignments[colIdx].map { " style=\"text-align:\($0);\"" } ?? ""
                    tableHTML += "<th\(alignStyle)>\(renderMarkdownInlineToHTML(cell))</th>"
                }
                tableHTML += "</tr></thead><tbody>"

                idx += 2
                while idx < lines.count {
                    let rowTrimmed = lines[idx].trimmingCharacters(in: .whitespaces)
                    guard !rowTrimmed.isEmpty,
                          rowTrimmed.contains("|"),
                          let rowCells = parseMarkdownTableRow(rowTrimmed) else {
                        break
                    }
                    tableHTML += "<tr>"
                    for colIdx in 0..<headerCells.count {
                        let cellText = colIdx < rowCells.count ? rowCells[colIdx] : ""
                        let alignStyle = alignments[colIdx].map { " style=\"text-align:\($0);\"" } ?? ""
                        tableHTML += "<td\(alignStyle)>\(renderMarkdownInlineToHTML(cellText))</td>"
                    }
                    tableHTML += "</tr>"
                    idx += 1
                }
                tableHTML += "</tbody></table>"
                htmlParts.append(tableHTML)
                continue
            }

            if trimmed == "---" || trimmed == "***" || trimmed == "___" {
                flushParagraph()
                closeList()
                htmlParts.append("<hr>")
                idx += 1
                continue
            }

            if let heading = parseMarkdownHeading(trimmed) {
                flushParagraph()
                closeList()
                htmlParts.append("<h\(heading.level)>\(renderMarkdownInlineToHTML(heading.text))</h\(heading.level)>")
                idx += 1
                continue
            }

            if trimmed.hasPrefix(">") {
                flushParagraph()
                closeList()
                let quoteText = String(trimmed.dropFirst()).trimmingCharacters(in: .whitespaces)
                htmlParts.append("<blockquote><p>\(renderMarkdownInlineToHTML(quoteText))</p></blockquote>")
                idx += 1
                continue
            }

            if let unorderedItem = parseMarkdownUnorderedListItem(trimmed) {
                flushParagraph()
                if activeList != .unordered {
                    closeList()
                    htmlParts.append("<ul>")
                    activeList = .unordered
                }
                htmlParts.append("<li>\(renderMarkdownInlineToHTML(unorderedItem))</li>")
                idx += 1
                continue
            }

            if let orderedItem = parseMarkdownOrderedListItem(trimmed) {
                flushParagraph()
                if activeList != .ordered {
                    closeList()
                    htmlParts.append("<ol>")
                    activeList = .ordered
                }
                htmlParts.append("<li>\(renderMarkdownInlineToHTML(orderedItem))</li>")
                idx += 1
                continue
            }

            closeList()
            paragraphBuffer.append(trimmed)
            idx += 1
        }

        if inCodeBlock {
            htmlParts.append("<pre><code>\(escapeHTMLText(codeLines.joined(separator: "\n")))</code></pre>")
        }
        flushParagraph()
        closeList()

        return htmlParts.joined(separator: "\n")
    }

    private static func parseMarkdownHeading(_ line: String) -> (level: Int, text: String)? {
        var hashes = 0
        for ch in line {
            if ch == "#" {
                hashes += 1
            } else {
                break
            }
        }
        guard (1...6).contains(hashes) else { return nil }
        let rest = line.dropFirst(hashes)
        guard rest.first == " " || rest.first == "\t" else { return nil }
        let title = rest.trimmingCharacters(in: .whitespaces)
        guard !title.isEmpty else { return nil }
        return (hashes, title)
    }

    private static func parseMarkdownUnorderedListItem(_ line: String) -> String? {
        for prefix in ["- ", "* ", "+ "] {
            if line.hasPrefix(prefix) {
                return String(line.dropFirst(prefix.count)).trimmingCharacters(in: .whitespaces)
            }
        }
        return nil
    }

    private static func parseMarkdownOrderedListItem(_ line: String) -> String? {
        guard let dotIdx = line.firstIndex(of: "."), dotIdx != line.startIndex else { return nil }
        let digits = line[..<dotIdx]
        guard digits.allSatisfy(\.isNumber) else { return nil }
        let afterDot = line.index(after: dotIdx)
        guard afterDot < line.endIndex, line[afterDot] == " " else { return nil }
        return String(line[line.index(after: afterDot)...]).trimmingCharacters(in: .whitespaces)
    }

    private static func parseMarkdownTableRow(_ line: String) -> [String]? {
        guard line.contains("|") else { return nil }
        var body = line
        if body.hasPrefix("|") { body.removeFirst() }
        if body.hasSuffix("|") { body.removeLast() }
        let cells = body.split(separator: "|", omittingEmptySubsequences: false)
            .map { $0.trimmingCharacters(in: .whitespaces) }
        return cells.count >= 2 ? cells : nil
    }

    private static func parseMarkdownTableSeparator(_ line: String) -> [String?]? {
        guard let cells = parseMarkdownTableRow(line) else { return nil }
        var alignments: [String?] = []
        alignments.reserveCapacity(cells.count)
        for cell in cells {
            let trimmed = cell.trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty else { return nil }
            let startsColon = trimmed.hasPrefix(":")
            let endsColon = trimmed.hasSuffix(":")
            let core = trimmed.trimmingCharacters(in: CharacterSet(charactersIn: ":"))
            guard core.count >= 3, core.allSatisfy({ $0 == "-" }) else { return nil }
            if startsColon && endsColon {
                alignments.append("center")
            } else if endsColon {
                alignments.append("right")
            } else if startsColon {
                alignments.append("left")
            } else {
                alignments.append(nil)
            }
        }
        return alignments
    }

    private static func renderMarkdownInlineToHTML(_ text: String) -> String {
        var result = escapeHTMLText(text)

        // Inline code `...`
        result = replacingRegex(pattern: #"`([^`]+)`"#, in: result, with: "<code>$1</code>")

        // Links [label](url) — allow only safe http/https/mailto schemes or relative anchors
        if let regex = try? NSRegularExpression(pattern: #"\[([^\]]+)\]\(([^)\s]+)\)"#) {
            let ns = result as NSString
            let matches = regex.matches(in: result, range: NSRange(location: 0, length: ns.length))
            if !matches.isEmpty {
                var rebuilt = result
                for match in matches.reversed() {
                    guard let fullRange = Range(match.range, in: rebuilt),
                          let labelRange = Range(match.range(at: 1), in: rebuilt),
                          let urlRange = Range(match.range(at: 2), in: rebuilt) else { continue }
                    let label = String(rebuilt[labelRange])
                    let rawURL = String(rebuilt[urlRange])
                    let lowerURL = rawURL.lowercased()
                    if lowerURL.hasPrefix("https://") || lowerURL.hasPrefix("http://") || lowerURL.hasPrefix("mailto:") || lowerURL.hasPrefix("#") {
                        rebuilt.replaceSubrange(fullRange, with: "<a href=\"\(rawURL)\">\(label)</a>")
                    } else {
                        rebuilt.replaceSubrange(fullRange, with: label)
                    }
                }
                result = rebuilt
            }
        }

        // Bold **...** and __...__
        result = replacingRegex(pattern: #"\*\*(.+?)\*\*"#, in: result, with: "<strong>$1</strong>")
        result = replacingRegex(pattern: #"__(.+?)__"#, in: result, with: "<strong>$1</strong>")

        // Strikethrough ~~...~~
        result = replacingRegex(pattern: #"~~(.+?)~~"#, in: result, with: "<del>$1</del>")

        // Italic *...*
        result = replacingRegex(pattern: #"(?<!\*)\*([^*]+?)\*(?!\*)"#, in: result, with: "<em>$1</em>")

        return result
    }

    private static func escapeHTMLText(_ raw: String) -> String {
        raw
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
    }

    private static func listArchiveEntries(at archiveURL: URL, validationRoot: URL) async throws -> [String] {
        let listProc = Process()
        listProc.executableURL = URL(fileURLWithPath: "/usr/bin/unzip")
        listProc.arguments = ["-Z1", archiveURL.path]

        let output: ProcessExecutionOutput
        do {
            output = try await AsyncProcessRunner.run(
                listProc,
                stdin: .nullDevice,
                timeout: archiveListTimeoutSeconds,
                maxStdoutBytes: maxListingStdoutBytes,
                maxStderrBytes: maxSubprocessStderrBytes
            )
        } catch let limitError as ProcessOutputLimitExceededError {
            throw ConversionError.invalidInput("Archive entry listing exceeded size limit: \(limitError.localizedDescription)")
        }

        guard output.terminationStatus == 0 else {
            throw ConversionError.engineExecutionFailed(
                "Failed to inspect archive entries.",
                underlyingError: String(data: output.stderr, encoding: .utf8)
            )
        }

        let listing = String(data: output.stdout, encoding: .utf8) ?? ""
        var entries: [String] = []
        for rawLine in listing.split(whereSeparator: \.isNewline) {
            let entry = String(rawLine).trimmingCharacters(in: CharacterSet(charactersIn: "\r"))
            guard !entry.isEmpty else { continue }
            if entries.count >= maxArchiveEntries {
                throw ConversionError.invalidInput("Archive exceeds maximum entry count (\(maxArchiveEntries)).")
            }
            _ = try ArchiveInspectorEngine.validateEntryPath(entry, destinationRoot: validationRoot)
            entries.append(entry)
        }
        return entries
    }

    static func readArchiveEntryData(
        at archiveURL: URL,
        entryPath: String,
        maxBytes: Int = maxEPUBSingleChapterBytes
    ) async throws -> Data {
        let escapedEntry = SafeXMLParserFactory.escapeUnzipGlobPattern(entryPath)
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/unzip")
        proc.arguments = ["-p", archiveURL.path, escapedEntry]
        let output: ProcessExecutionOutput
        do {
            output = try await AsyncProcessRunner.run(
                proc,
                stdin: .nullDevice,
                timeout: archiveListTimeoutSeconds,
                maxStdoutBytes: maxBytes,
                maxStderrBytes: maxSubprocessStderrBytes
            )
        } catch let limitError as ProcessOutputLimitExceededError {
            throw ConversionError.invalidInput("Archive entry '\(entryPath)' exceeded size limit: \(limitError.localizedDescription)")
        }
        guard output.terminationStatus == 0 else {
            throw ConversionError.engineExecutionFailed(
                "Failed to read archive entry: \(entryPath)",
                underlyingError: String(data: output.stderr, encoding: .utf8)
            )
        }
        return output.stdout
    }

    private static func resolveEPUBOPFPath(
        from epubURL: URL,
        entries: [String],
        entrySet: Set<String>
    ) async throws -> String? {
        if let containerEntry = entries.first(where: { $0.caseInsensitiveCompare("META-INF/container.xml") == .orderedSame }) {
            let containerData = try await readArchiveEntryData(
                at: epubURL,
                entryPath: containerEntry,
                maxBytes: maxEPUBMetadataXMLBytes
            )
            let delegate = EPUBContainerXMLDelegate()
            let outcome: SafeXMLParseOutcome
            do {
                outcome = try SafeXMLParserFactory.parse(data: containerData, delegate: delegate)
            } catch let xmlError as SafeXMLParsingError {
                throw ConversionError.invalidInput("Rejected unsafe EPUB container.xml: \(xmlError.localizedDescription)")
            }
            if outcome.parseSucceeded, let fullPath = delegate.rootfilePath {
                let normalized = fullPath.hasPrefix("/") ? String(fullPath.dropFirst()) : fullPath
                if entrySet.contains(normalized) {
                    return normalized
                }
                if let decoded = normalized.removingPercentEncoding, entrySet.contains(decoded) {
                    return decoded
                }
            }
        }

        return entries.first(where: { $0.lowercased().hasSuffix(".opf") })
    }

    private static func resolveEPUBChapterEntries(
        from epubURL: URL,
        opfPath: String?,
        entries: [String],
        entrySet: Set<String>
    ) async throws -> [String] {
        if let opfPath {
            let opfData = try await readArchiveEntryData(
                at: epubURL,
                entryPath: opfPath,
                maxBytes: maxEPUBMetadataXMLBytes
            )
            let delegate = EPUBOPFXMLDelegate()
            let outcome: SafeXMLParseOutcome
            do {
                outcome = try SafeXMLParserFactory.parse(data: opfData, delegate: delegate)
            } catch let xmlError as SafeXMLParsingError {
                throw ConversionError.invalidInput("Rejected unsafe EPUB OPF metadata: \(xmlError.localizedDescription)")
            }
            if outcome.parseSucceeded {
                let opfDirectory = (opfPath as NSString).deletingLastPathComponent
                var resolved: [String] = []
                var seen: Set<String> = []

                for idref in delegate.spineIdrefs {
                    guard let item = delegate.manifestItems[idref],
                          isHTMLManifestItem(href: item.href, mediaType: item.mediaType) else {
                        continue
                    }
                    if let resolvedEntry = resolveRelativeArchiveEntry(
                        href: item.href,
                        baseDirectory: opfDirectory,
                        entrySet: entrySet
                    ), seen.insert(resolvedEntry).inserted {
                        resolved.append(resolvedEntry)
                    }
                }

                if !resolved.isEmpty {
                    return resolved
                }
            }
        }

        // Fallback: sorted .xhtml/.html entries, excluding nav.xhtml only if multiple chapters exist
        let htmlCandidates = entries
            .filter { entry in
                let lower = entry.lowercased()
                return lower.hasSuffix(".xhtml") || lower.hasSuffix(".html") || lower.hasSuffix(".htm")
            }
            .sorted { $0.localizedStandardCompare($1) == .orderedAscending }

        if htmlCandidates.count > 1 {
            let filtered = htmlCandidates.filter { entry in
                URL(fileURLWithPath: entry).lastPathComponent.lowercased() != "nav.xhtml"
            }
            if !filtered.isEmpty {
                return filtered
            }
        }

        return htmlCandidates
    }

    private static func isHTMLManifestItem(href: String, mediaType: String?) -> Bool {
        if let mediaType = mediaType?.lowercased() {
            if mediaType == "application/xhtml+xml" || mediaType == "text/html" {
                return true
            }
        }
        let pathOnly = href.split(separator: "#", maxSplits: 1).first.map(String.init) ?? href
        let lower = pathOnly.lowercased()
        return lower.hasSuffix(".xhtml") || lower.hasSuffix(".html") || lower.hasSuffix(".htm")
    }

    private static func resolveRelativeArchiveEntry(
        href: String,
        baseDirectory: String,
        entrySet: Set<String>
    ) -> String? {
        let strippedFragment = href.split(separator: "#", maxSplits: 1).first.map(String.init) ?? href
        let strippedQuery = strippedFragment.split(separator: "?", maxSplits: 1).first.map(String.init) ?? strippedFragment
        let candidates = [
            strippedQuery.removingPercentEncoding ?? strippedQuery,
            strippedQuery
        ]

        let syntheticRoot = URL(fileURLWithPath: "/epub-root", isDirectory: true)
        let baseURL = baseDirectory.isEmpty
            ? syntheticRoot
            : syntheticRoot.appendingPathComponent(baseDirectory, isDirectory: true)

        for candidateHref in candidates {
            let cleanRelative = candidateHref.hasPrefix("/") ? String(candidateHref.dropFirst()) : candidateHref
            let resolved = (candidateHref.hasPrefix("/")
                ? syntheticRoot.appendingPathComponent(cleanRelative)
                : baseURL.appendingPathComponent(cleanRelative)
            ).standardizedFileURL

            let prefix = "/epub-root/"
            guard resolved.path.hasPrefix(prefix) else { continue }
            let relativePath = String(resolved.path.dropFirst(prefix.count))
            if entrySet.contains(relativePath) {
                return relativePath
            }
        }

        return nil
    }

    private static func decodeHTMLString(from data: Data) -> String {
        if let utf8 = String(data: data, encoding: .utf8) {
            return utf8
        }
        if let utf16 = String(data: data, encoding: .utf16) {
            return utf16
        }
        return String(data: data, encoding: .isoLatin1) ?? ""
    }

    private static func extractHTMLBodyFragment(from html: String) -> String {
        if let bodyRange = firstCaptureGroupRange(
            pattern: #"<body\b[^>]*>([\s\S]*?)</body>"#,
            in: html,
            group: 1,
            options: [.caseInsensitive]
        ) {
            return String(html[bodyRange])
        }

        var fragment = html
        let stripPatterns = [
            #"<\?xml[\s\S]*?\?>"#,
            #"<!DOCTYPE[^>]*>"#,
            #"<head\b[^>]*>[\s\S]*?</head>"#,
            #"</?html\b[^>]*>"#
        ]
        for pattern in stripPatterns {
            fragment = replacingRegex(pattern: pattern, in: fragment, with: "", options: [.caseInsensitive])
        }
        return fragment
    }

    // MARK: - Regex Helpers

    private static func firstMatchRange(
        pattern: String,
        in string: String,
        startingAt start: String.Index? = nil,
        options: NSRegularExpression.Options = []
    ) -> Range<String.Index>? {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: options) else { return nil }
        let startIndex = start ?? string.startIndex
        let searchRange = NSRange(startIndex..<string.endIndex, in: string)
        guard let match = regex.firstMatch(in: string, options: [], range: searchRange) else { return nil }
        return Range(match.range, in: string)
    }

    private static func firstCaptureGroupRange(
        pattern: String,
        in string: String,
        group: Int,
        options: NSRegularExpression.Options = []
    ) -> Range<String.Index>? {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: options) else { return nil }
        let searchRange = NSRange(string.startIndex..<string.endIndex, in: string)
        guard let match = regex.firstMatch(in: string, options: [], range: searchRange),
              group < match.numberOfRanges else {
            return nil
        }
        return Range(match.range(at: group), in: string)
    }

    private static func replacingRegex(
        pattern: String,
        in string: String,
        with replacement: String,
        options: NSRegularExpression.Options = []
    ) -> String {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: options) else { return string }
        let searchRange = NSRange(string.startIndex..<string.endIndex, in: string)
        return regex.stringByReplacingMatches(in: string, options: [], range: searchRange, withTemplate: replacement)
    }
}

// MARK: - Private XMLParser Delegates for EPUB Metadata

private final class EPUBContainerXMLDelegate: NSObject, XMLParserDelegate {
    var rootfilePath: String?

    func parser(
        _ parser: XMLParser,
        didStartElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?,
        attributes attributeDict: [String: String]
    ) {
        let localName = elementName.split(separator: ":").last.map(String.init) ?? elementName
        if localName == "rootfile",
           rootfilePath == nil,
           let fullPath = attributeDict["full-path"],
           !fullPath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            rootfilePath = fullPath
        }
    }
}

private final class EPUBOPFXMLDelegate: NSObject, XMLParserDelegate {
    struct ManifestItem {
        let href: String
        let mediaType: String?
    }

    var manifestItems: [String: ManifestItem] = [:]
    var spineIdrefs: [String] = []
    private var inManifest = false
    private var inSpine = false

    func parser(
        _ parser: XMLParser,
        didStartElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?,
        attributes attributeDict: [String: String]
    ) {
        let localName = (elementName.split(separator: ":").last.map(String.init) ?? elementName).lowercased()
        switch localName {
        case "manifest":
            inManifest = true
        case "spine":
            inSpine = true
        case "item" where inManifest:
            if let id = attributeDict["id"], let href = attributeDict["href"], !id.isEmpty, !href.isEmpty {
                manifestItems[id] = ManifestItem(href: href, mediaType: attributeDict["media-type"])
            }
        case "itemref" where inSpine:
            if let idref = attributeDict["idref"], !idref.isEmpty {
                spineIdrefs.append(idref)
            }
        default:
            break
        }
    }

    func parser(
        _ parser: XMLParser,
        didEndElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?
    ) {
        let localName = (elementName.split(separator: ":").last.map(String.init) ?? elementName).lowercased()
        if localName == "manifest" {
            inManifest = false
        } else if localName == "spine" {
            inSpine = false
        }
    }
}
