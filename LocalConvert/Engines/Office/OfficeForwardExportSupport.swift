import Foundation

// MARK: - Forward & Cross-Office LibreOffice Export Support

enum OfficeForwardExportSupport: Sendable {

    private static let maxStagedWorksheets = 64
    private static let maxWorksheetXMLBytes = 50 * 1024 * 1024
    private static let maxEPUBChapters = 128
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

        let unpackProc = Process()
        unpackProc.executableURL = URL(fileURLWithPath: "/usr/bin/unzip")
        unpackProc.arguments = ["-q", "-o", stagedURL.path] + sheetEntries + ["-d", stageWorkDir.path]
        let unpackOutput = try await AsyncProcessRunner.run(
            unpackProc,
            stdin: .nullDevice,
            timeout: archiveProcessTimeoutSeconds
        )
        guard unpackOutput.terminationStatus == 0 else {
            throw ConversionError.engineExecutionFailed(
                "Failed to unpack worksheet XML entries for page-width staging.",
                underlyingError: String(data: unpackOutput.stderr, encoding: .utf8)
            )
        }

        for entry in sheetEntries {
            try Task.checkCancellation()
            let sheetURL = try ArchiveInspectorEngine.validateEntryPath(entry, destinationRoot: stageWorkDir)
            let resourceValues = try sheetURL.resourceValues(forKeys: [.isSymbolicLinkKey, .isRegularFileKey, .fileSizeKey])
            guard resourceValues.isSymbolicLink != true,
                  resourceValues.isRegularFile == true,
                  (resourceValues.fileSize ?? 0) <= maxWorksheetXMLBytes else {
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
            timeout: archiveProcessTimeoutSeconds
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
        var totalBodyBytes = 0

        for chapterEntry in chapterEntries.prefix(maxEPUBChapters) {
            try Task.checkCancellation()
            let chapterData = try await readArchiveEntryData(at: epubURL, entryPath: chapterEntry)
            guard !chapterData.isEmpty else { continue }

            if totalBodyBytes == 0 && chapterData.count > maxEPUBTotalHTMLBytes {
                throw ConversionError.invalidInput("EPUB chapter exceeds the maximum supported HTML size.")
            }
            if totalBodyBytes + chapterData.count > maxEPUBTotalHTMLBytes {
                break
            }

            let rawHTML = decodeHTMLString(from: chapterData)
            let bodyFragment = extractHTMLBodyFragment(from: rawHTML)
            let trimmed = bodyFragment.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }

            let section = "<section>\n\(trimmed)\n</section>"
            let sectionBytes = section.utf8.count
            if totalBodyBytes > 0 && totalBodyBytes + sectionBytes > maxEPUBTotalHTMLBytes {
                break
            }
            bodySections.append(section)
            totalBodyBytes += sectionBytes
        }

        guard !bodySections.isEmpty else {
            throw ConversionError.invalidInput("The EPUB archive contains no readable text content.")
        }

        let stagedHTML = """
        <!DOCTYPE html>
        <html><head><meta charset="utf-8"><style>body{font-family:sans-serif;line-height:1.5;}</style></head><body>
        \(bodySections.joined(separator: "\n"))
        </body></html>
        """

        let stagedHTMLURL = tempRoot.appendingPathComponent("staged_epub.html")
        try stagedHTML.write(to: stagedHTMLURL, atomically: true, encoding: .utf8)
        return stagedHTMLURL
    }

    private static func listArchiveEntries(at archiveURL: URL, validationRoot: URL) async throws -> [String] {
        let listProc = Process()
        listProc.executableURL = URL(fileURLWithPath: "/usr/bin/unzip")
        listProc.arguments = ["-Z1", archiveURL.path]

        let output = try await AsyncProcessRunner.run(
            listProc,
            stdin: .nullDevice,
            timeout: archiveListTimeoutSeconds
        )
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
            _ = try ArchiveInspectorEngine.validateEntryPath(entry, destinationRoot: validationRoot)
            entries.append(entry)
        }
        return entries
    }

    private static func readArchiveEntryData(at archiveURL: URL, entryPath: String) async throws -> Data {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/unzip")
        proc.arguments = ["-p", archiveURL.path, entryPath]
        let output = try await AsyncProcessRunner.run(
            proc,
            stdin: .nullDevice,
            timeout: archiveListTimeoutSeconds
        )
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
        if let containerEntry = entries.first(where: { $0.caseInsensitiveCompare("META-INF/container.xml") == .orderedSame }),
           let containerData = try? await readArchiveEntryData(at: epubURL, entryPath: containerEntry) {
            let delegate = EPUBContainerXMLDelegate()
            let parser = XMLParser(data: containerData)
            parser.delegate = delegate
            if parser.parse(), let fullPath = delegate.rootfilePath {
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
        if let opfPath,
           let opfData = try? await readArchiveEntryData(at: epubURL, entryPath: opfPath) {
            let delegate = EPUBOPFXMLDelegate()
            let parser = XMLParser(data: opfData)
            parser.delegate = delegate
            if parser.parse() {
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
