import Foundation

// MARK: - OCR Auto-Rename Models

enum OCRPIICategory: String, CaseIterable, Equatable, Codable, Sendable {
    case email
    case iban
    case paymentCard
    case governmentID
    case phoneNumber
}

struct OCRFilenameSuggestion: Identifiable, Equatable, Sendable {
    var id: URL { sourceURL.standardizedFileURL }
    let sourceURL: URL
    let originalFilename: String
    /// Sanitized filename stem derived from OCR text, or `nil` when falling back to original filename.
    let suggestedStem: String?
    /// Full filename including preserved extension (or original filename on fallback).
    let suggestedFilename: String
    let usedFallbackToOriginal: Bool
    let scrubbedPIICategories: [OCRPIICategory]
    let wasTruncatedForUTF8Budget: Bool
}

// MARK: - OCR + Auto-Rename Bridge

/// Bridges read-only Vision OCR extraction (`PDFOCRService.extractText`) with safe,
/// PII-scrubbed, grapheme-safe filename suggestions fed into `BatchFileRenamerEngine`
/// for explicit user confirmation prior to any rename mutation.
enum OCRAutoRenameBridge: Sendable {

    typealias OCRExtractor = @Sendable (URL, PDFOCROptions, @Sendable (ConversionProgress) -> Void) async throws -> PDFExtractedTextResult

    private static let supportedExtensions: Set<String> = [
        "pdf", "png", "jpg", "jpeg", "tiff", "tif", "heic", "heif", "webp", "bmp", "gif", "jxl"
    ]

    /// Extracts unmodified raw OCR text without mutating it or renaming any file.
    static func extractRawOCRText(
        from url: URL,
        options: PDFOCROptions = .default,
        progress: @Sendable (ConversionProgress) -> Void = { _ in }
    ) async throws -> PDFExtractedTextResult {
        try await PDFOCRService.extractText(from: url, options: options, progress: progress)
    }

    static func isSupportedFile(_ url: URL) -> Bool {
        supportedExtensions.contains(url.pathExtension.lowercased())
    }

    /// Derives a safe filename suggestion from `rawText` WITHOUT modifying the caller's OCR text.
    /// Scrubs sensitive PII patterns, strips bidi controls and unsafe path characters, preserves
    /// Unicode extended grapheme clusters, and enforces `maxUTF8Bytes` (default 240 bytes).
    static func suggestFilename(
        for sourceURL: URL,
        fromRawOCRText rawText: String,
        maxUTF8Bytes: Int = OutputReservationCoordinator.maxFilenameUTF8Bytes
    ) -> OCRFilenameSuggestion {
        let stdURL = sourceURL.standardizedFileURL
        let originalFilename = stdURL.lastPathComponent
        let rawExtension = stdURL.pathExtension

        func fallback(_ scrubbed: [OCRPIICategory]) -> OCRFilenameSuggestion {
            OCRFilenameSuggestion(
                sourceURL: stdURL,
                originalFilename: originalFilename,
                suggestedStem: nil,
                suggestedFilename: originalFilename,
                usedFallbackToOriginal: true,
                scrubbedPIICategories: scrubbed,
                wasTruncatedForUTF8Budget: false
            )
        }

        let trimmedInput = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedInput.isEmpty else {
            return fallback([])
        }

        // Work on a separate copy; caller's raw OCR text is never mutated.
        var scrubbedCategories: [OCRPIICategory] = []
        let scrubbedText = scrubPII(from: trimmedInput, detectedCategories: &scrubbedCategories)

        // Pick first meaningful line after scrubbing & stripping unsafe characters.
        let candidateLines = scrubbedText
            .components(separatedBy: .newlines)
            .map { sanitizeFilenameFragment($0) }
            .filter { isMeaningfulStem($0) }

        guard let chosenRaw = candidateLines.first else {
            return fallback(scrubbedCategories)
        }

        let effectiveMaxBytes = max(1, min(maxUTF8Bytes, OutputReservationCoordinator.maxFilenameUTF8Bytes))
        let extSuffix = rawExtension.isEmpty ? "" : ".\(rawExtension)"
        let stemByteBudget = max(1, effectiveMaxBytes - extSuffix.utf8.count)

        let wasTruncated = chosenRaw.utf8.count > stemByteBudget
        var clampedStem = clampGraphemeClusters(chosenRaw, maxUTF8Bytes: stemByteBudget)
            .trimmingCharacters(in: CharacterSet(charactersIn: ". -_"))

        guard isMeaningfulStem(clampedStem) else {
            return fallback(scrubbedCategories)
        }

        // Reject traversal names defensively
        if clampedStem == "." || clampedStem == ".." {
            return fallback(scrubbedCategories)
        }

        let finalFilename: String
        if !rawExtension.isEmpty {
            finalFilename = OutputReservationCoordinator.makeOutputFilename(
                baseName: clampedStem,
                extension: rawExtension,
                maxUTF8Bytes: effectiveMaxBytes
            )
            if finalFilename.lowercased().hasSuffix(".\(rawExtension.lowercased())") {
                clampedStem = String(finalFilename.dropLast(rawExtension.count + 1))
            }
        } else {
            finalFilename = clampGraphemeClusters(clampedStem, maxUTF8Bytes: effectiveMaxBytes)
        }

        guard !finalFilename.isEmpty, finalFilename != ".", finalFilename != ".." else {
            return fallback(scrubbedCategories)
        }

        return OCRFilenameSuggestion(
            sourceURL: stdURL,
            originalFilename: originalFilename,
            suggestedStem: clampedStem,
            suggestedFilename: finalFilename,
            usedFallbackToOriginal: false,
            scrubbedPIICategories: scrubbedCategories,
            wasTruncatedForUTF8Budget: wasTruncated
        )
    }

    /// Generates cancellable OCR filename suggestions for a batch of files without touching disk.
    static func suggestBatch(
        for urls: [URL],
        options: PDFOCROptions = .default,
        extractor: @escaping OCRExtractor = { url, opts, progress in
            try await PDFOCRService.extractText(from: url, options: opts, progress: progress)
        },
        progress: @Sendable (Int, Int) -> Void = { _, _ in }
    ) async throws -> [OCRFilenameSuggestion] {
        var results: [OCRFilenameSuggestion] = []
        results.reserveCapacity(urls.count)

        for (index, rawURL) in urls.enumerated() {
            try Task.checkCancellation()
            let url = rawURL.standardizedFileURL
            progress(index, urls.count)

            guard isSupportedFile(url), FileManager.default.fileExists(atPath: url.path) else {
                results.append(
                    OCRFilenameSuggestion(
                        sourceURL: url,
                        originalFilename: url.lastPathComponent,
                        suggestedStem: nil,
                        suggestedFilename: url.lastPathComponent,
                        usedFallbackToOriginal: true,
                        scrubbedPIICategories: [],
                        wasTruncatedForUTF8Budget: false
                    )
                )
                continue
            }

            do {
                let extracted = try await extractor(url, options) { _ in }
                results.append(suggestFilename(for: url, fromRawOCRText: extracted.extractedText))
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                // Keep original filename safely if OCR fails on a single item.
                results.append(
                    OCRFilenameSuggestion(
                        sourceURL: url,
                        originalFilename: url.lastPathComponent,
                        suggestedStem: nil,
                        suggestedFilename: url.lastPathComponent,
                        usedFallbackToOriginal: true,
                        scrubbedPIICategories: [],
                        wasTruncatedForUTF8Budget: false
                    )
                )
            }
        }
        progress(urls.count, urls.count)
        return results
    }

    /// Converts confirmed suggestions into a `BatchRenamePreviewPlan` via `BatchFileRenamerEngine`
    /// so preview and apply reserve/use the exact same filename decisions and collision handling.
    static func buildConfirmedPreviewPlan(
        urls: [URL],
        suggestions: [OCRFilenameSuggestion],
        rules: BatchRenameRules = BatchRenameRules(autoDisambiguate: true),
        referenceDate: Date = Date(),
        fileManager: FileManager = .default
    ) -> BatchRenamePreviewPlan {
        var stemsByURL: [URL: String] = [:]
        for item in suggestions where !item.usedFallbackToOriginal {
            if let stem = item.suggestedStem, !stem.isEmpty {
                stemsByURL[item.sourceURL.standardizedFileURL] = stem
            }
        }
        return BatchFileRenamerEngine.preview(
            urls: urls,
            rules: rules,
            referenceDate: referenceDate,
            fileManager: fileManager,
            suggestedStemsByURL: stemsByURL
        )
    }

    // MARK: - PII Scrubbing & Unicode-Safe Sanitization

    static func scrubPII(from text: String, detectedCategories: inout [OCRPIICategory]) -> String {
        var result = text
        var seen = Set<OCRPIICategory>()

        func redactPattern(_ pattern: String, category: OCRPIICategory, validator: ((String) -> Bool)? = nil) {
            guard let regex = try? NSRegularExpression(pattern: pattern, options: []) else { return }
            let matches = regex.matches(in: result, options: [], range: NSRange(result.startIndex..., in: result))
            guard !matches.isEmpty else { return }
            for match in matches.reversed() {
                guard let range = Range(match.range, in: result) else { continue }
                let token = String(result[range])
                if let validator, !validator(token) { continue }
                result.replaceSubrange(range, with: " ")
                if seen.insert(category).inserted {
                    detectedCategories.append(category)
                }
            }
        }

        // 1. Emails
        redactPattern(
            #"[A-Za-z0-9._%+\-]+@[A-Za-z0-9.\-]+\.[A-Za-z]{2,}"#,
            category: .email
        )

        // 2. IBANs (e.g. TR33 0006 1005 1978 6457 8413 26, DE89370400440532013000)
        redactPattern(
            #"(?i)\b[A-Z]{2}\d{2}(?:[\s\-]?[A-Z0-9]){11,30}\b"#,
            category: .iban,
            validator: { raw in
                let compact = raw.filter { $0.isASCII && ($0.isLetter || $0.isNumber) }
                let digitCount = compact.filter(\.isNumber).count
                return (15...34).contains(compact.count) && digitCount >= 8
            }
        )

        // 3. Payment card numbers (13-19 digits, optionally grouped by space or hyphen)
        redactPattern(
            #"(?<!\d)(?:\d[\s\-]?){12,18}\d(?!\d)"#,
            category: .paymentCard,
            validator: { raw in
                let digits = raw.filter(\.isNumber)
                return (13...19).contains(digits.count)
            }
        )

        // 4. Government / National ID tokens (SSN, labeled ID/TCKN, standalone 11-digit TCKN)
        redactPattern(
            #"\b\d{3}-\d{2}-\d{4}\b"#,
            category: .governmentID
        )
        redactPattern(
            #"(?i)\b(?:SSN|TCKN|TC\s*NO|ID\s*#|ID\s*NO|PASSPORT)\s*[:=#\-]?\s*[A-Z0-9\-]{5,20}\b"#,
            category: .governmentID
        )
        redactPattern(
            #"(?<!\d)\d{11}(?!\d)"#,
            category: .governmentID
        )

        // 5. Phone numbers
        redactPattern(
            #"(?<!\d)(?:\+\d{1,3}[\s\-\.]?)?(?:\(\d{2,4}\)[\s\-\.]?|\d{2,4}[\s\-\.])\d{3}[\s\-\.]\d{2,4}(?:[\s\-\.]\d{2,4})?(?!\d)"#,
            category: .phoneNumber,
            validator: { raw in
                let digits = raw.filter(\.isNumber)
                return (7...15).contains(digits.count)
            }
        )

        return result
    }

    static func sanitizeFilenameFragment(_ raw: String) -> String {
        var cleaned = ""
        cleaned.reserveCapacity(raw.count)

        for scalar in raw.unicodeScalars {
            let v = scalar.value
            // Preserve U+200D (ZWJ) so multi-codepoint emoji grapheme clusters stay intact.
            if v == 0x200D {
                cleaned.unicodeScalars.append(scalar)
                continue
            }
            // Strip NUL, C0/C1 control characters, Unicode bidirectional override/isolate controls, and zero-width invisibles.
            if v == 0
                || v < 0x20
                || (0x7F...0x9F).contains(v)
                || (0x202A...0x202E).contains(v)
                || (0x2066...0x2069).contains(v)
                || v == 0x200E || v == 0x200F || v == 0x061C
                || v == 0x200B || v == 0x200C || v == 0xFEFF {
                continue
            }
            // Replace path separators and forbidden filename symbols with spaces.
            switch v {
            case 0x2F, 0x5C, 0x3A, 0x2A, 0x3F, 0x22, 0x3C, 0x3E, 0x7C: // / \ : * ? " < > |
                cleaned.append(" ")
            default:
                cleaned.unicodeScalars.append(scalar)
            }
        }

        // Collapse whitespace runs into a single ASCII space and trim leading/trailing punctuation.
        let collapsed = cleaned
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        return collapsed.trimmingCharacters(in: CharacterSet(charactersIn: ". -_,;:"))
    }

    /// Clamps a string strictly along Swift extended grapheme cluster (`Character`) boundaries
    /// so combining marks and emoji ZWJ sequences are never split mid-grapheme or mid-UTF-8.
    static func clampGraphemeClusters(_ string: String, maxUTF8Bytes: Int) -> String {
        guard maxUTF8Bytes > 0 else { return "" }
        if string.utf8.count <= maxUTF8Bytes {
            return string
        }
        var result = ""
        var used = 0
        for grapheme in string {
            let byteCount = grapheme.utf8.count
            if used + byteCount > maxUTF8Bytes {
                break
            }
            result.append(grapheme)
            used += byteCount
        }
        return result
    }

    private static func isMeaningfulStem(_ stem: String) -> Bool {
        let trimmed = stem.trimmingCharacters(in: CharacterSet(charactersIn: ". -_,;:"))
        guard !trimmed.isEmpty, trimmed != ".", trimmed != ".." else { return false }
        let alnumCount = trimmed.unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) }.count
        return alnumCount >= 2
    }
}
