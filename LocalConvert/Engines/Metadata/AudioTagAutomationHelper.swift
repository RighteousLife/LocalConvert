import Foundation

// MARK: - Tag Hygiene & Automation Helper

struct ParsedFilenameTags: Equatable, Sendable {
    var discNumber: Int?
    var trackNumber: Int?
    var artist: String?
    var title: String
}

enum AudioTagAutomationHelper {

    // MARK: - 1. Filename -> Tags Parser

    /// Parses common track filename formats:
    /// - `1-03 Artist - Title`, `1-03. Title`, `1-03 Title`
    /// - `01 - Artist - Title`, `01. Artist - Title`
    /// - `01 - Title`, `01. Title`, `01 Title`
    /// - `Artist - Title`
    static func parseTagsFromFilename(_ filenameOrStem: String) -> ParsedFilenameTags {
        let stem: String = {
            let trimmed = filenameOrStem.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.contains(".") {
                let url = URL(fileURLWithPath: trimmed)
                let ext = url.pathExtension.lowercased()
                if AudioTagMetadataService.supportedExtensions.contains(ext) {
                    return url.deletingPathExtension().lastPathComponent
                }
            }
            return trimmed
        }()

        // Pattern A: Disc-Track prefix: `1-03 Artist - Title` or `1-03 - Title` or `1-03. Title`
        if let match = matchRegex(#"^(\d{1,2})-(\d{1,3})\s*(?:[-–—.]\s*|\s+)(.+)$"#, in: stem),
           match.count == 4,
           let disc = Int(match[1]),
           let track = Int(match[2]) {
            let remainder = match[3].trimmingCharacters(in: .whitespacesAndNewlines)
            let (artist, title) = splitArtistAndTitle(remainder)
            return ParsedFilenameTags(discNumber: disc, trackNumber: track, artist: artist, title: title)
        }

        // Pattern B: Track prefix: `01 - Artist - Title`, `01. Artist - Title`, `01 - Title`, `01. Title`, `01 Title`
        if let match = matchRegex(#"^(\d{1,3})\s*(?:[-–—.]\s*|\s+)(.+)$"#, in: stem),
           match.count == 3,
           let track = Int(match[1]) {
            let remainder = match[2].trimmingCharacters(in: .whitespacesAndNewlines)
            let (artist, title) = splitArtistAndTitle(remainder)
            return ParsedFilenameTags(discNumber: nil, trackNumber: track, artist: artist, title: title)
        }

        // Pattern C: `Artist - Title`
        let (artist, title) = splitArtistAndTitle(stem)
        return ParsedFilenameTags(discNumber: nil, trackNumber: nil, artist: artist, title: title)
    }

    static func applyingParsedFilename(to record: AudioTagRecord, filename: String) -> AudioTagRecord {
        let parsed = parseTagsFromFilename(filename)
        var copy = record
        if let disc = parsed.discNumber { copy.discNumber = disc }
        if let track = parsed.trackNumber { copy.trackNumber = track }
        if let artist = parsed.artist, !artist.isEmpty { copy.artist = artist }
        if !parsed.title.isEmpty { copy.title = parsed.title }
        return copy
    }

    // MARK: - 2. Tags -> Safe File Rename (LC-001 Collision-Safe)

    static let defaultRenameTemplate = "{track} - {artist} - {title}"

    static func buildFilenameStem(from tags: AudioTagRecord, template: String = defaultRenameTemplate, fallbackStem: String) -> String {
        let trackStr = tags.trackNumber.map { String(format: "%02d", $0) } ?? ""
        let discStr = tags.discNumber.map(String.init) ?? ""
        let yearStr = tags.year.map(String.init) ?? ""

        var rendered = template
            .replacingOccurrences(of: "{track}", with: trackStr)
            .replacingOccurrences(of: "{disc}", with: discStr)
            .replacingOccurrences(of: "{artist}", with: tags.artist)
            .replacingOccurrences(of: "{albumArtist}", with: tags.albumArtist)
            .replacingOccurrences(of: "{album}", with: tags.album)
            .replacingOccurrences(of: "{title}", with: tags.title)
            .replacingOccurrences(of: "{year}", with: yearStr)

        // Collapse empty placeholder separators like " -  - " or leading/trailing " - "
        rendered = collapseEmptySeparators(rendered)
        let sanitized = sanitizeFilenameComponent(rendered)
        return sanitized.isEmpty ? sanitizeFilenameComponent(fallbackStem) : sanitized
    }

    @discardableResult
    static func renameFileFromTags(
        url: URL,
        tags: AudioTagRecord,
        template: String = defaultRenameTemplate
    ) throws -> URL {
        let fm = FileManager.default
        guard fm.fileExists(atPath: url.path) else {
            throw MetadataError.fileNotFound(url)
        }

        let dir = url.deletingLastPathComponent()
        let ext = url.pathExtension
        let currentStem = url.deletingPathExtension().lastPathComponent
        let desiredStem = buildFilenameStem(from: tags, template: template, fallbackStem: currentStem)

        guard !desiredStem.isEmpty else { return url }

        let exactTarget = dir.appendingPathComponent(
            OutputReservationCoordinator.makeOutputFilename(baseName: desiredStem, extension: ext)
        )
        if exactTarget.standardizedFileURL == url.standardizedFileURL {
            return url
        }

        // Collision-safe reservation (LC-001)
        let reserved = try OutputReservationCoordinator.reserveUniqueOutputURL(
            directory: dir,
            baseName: desiredStem,
            extension: ext,
            sourceURL: url,
            policy: .createUnique
        )
        defer { OutputReservationCoordinator.releaseReservedOutputURL(reserved) }

        try fm.moveItem(at: url, to: reserved)
        return reserved
    }

    // MARK: - 3. 1-Click Smart Tag Cleaner

    private static let junkPatterns: [String] = [
        #"\s*[\(\[]\s*official\s+(?:music\s+|lyric\s+)?(?:video|audio)\s*[\)\]]"#,
        #"\s*[\(\[]\s*(?:lyric(?:s)?\s*video|lyrics|audio|visualizer|remastered(?:\s+\d{4})?)\s*[\)\]]"#,
        #"\s*[\(\[]\s*(?:320\s*kbps|256\s*kbps|192\s*kbps|128\s*kbps|flac|mp3|wav|alac|hq|hd|4k|uhd)\s*[\)\]]"#,
        #"\s*[\(\[]\s*free\s+download\s*[\)\]]"#
    ]

    static func cleanString(_ input: String, applyTitleCase: Bool = false) -> String {
        var result = input
        for pattern in junkPatterns {
            if let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) {
                let range = NSRange(result.startIndex..., in: result)
                result = regex.stringByReplacingMatches(in: result, options: [], range: range, withTemplate: "")
            }
        }
        // Collapse repeated spaces & trim stray dashes/whitespace
        result = result.replacingOccurrences(of: #"\s{2,}"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "-–—")))
            .trimmingCharacters(in: .whitespacesAndNewlines)

        if applyTitleCase && !result.isEmpty {
            result = smartTitleCase(result)
        }
        return result
    }

    static func cleanJunkTags(_ record: AudioTagRecord, applyTitleCase: Bool = false) -> AudioTagRecord {
        var copy = record
        copy.title = cleanString(copy.title, applyTitleCase: applyTitleCase)
        copy.artist = cleanString(copy.artist, applyTitleCase: applyTitleCase)
        copy.album = cleanString(copy.album, applyTitleCase: applyTitleCase)
        copy.albumArtist = cleanString(copy.albumArtist, applyTitleCase: applyTitleCase)
        copy.comment = copy.comment.trimmingCharacters(in: .whitespacesAndNewlines)
        return copy
    }

    // MARK: - 4. Auto-Number Tracks

    static func autoNumberTracks(
        _ records: [AudioTagRecord],
        setTrackTotal: Bool = true
    ) -> [AudioTagRecord] {
        let total = records.count
        return records.enumerated().map { index, record in
            var copy = record
            copy.trackNumber = index + 1
            if setTrackTotal {
                copy.trackTotal = total
            }
            return copy
        }
    }

    // MARK: - Private Helpers

    private static func splitArtistAndTitle(_ text: String) -> (String?, String) {
        let separators = [" - ", " – ", " — "]
        for sep in separators {
            if let range = text.range(of: sep) {
                let left = String(text[..<range.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
                let right = String(text[range.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
                if !left.isEmpty && !right.isEmpty {
                    return (left, right)
                }
            }
        }
        return (nil, text.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    private static func matchRegex(_ pattern: String, in text: String) -> [String]? {
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) else {
            return nil
        }
        var groups: [String] = []
        for idx in 0..<match.numberOfRanges {
            let r = match.range(at: idx)
            if r.location != NSNotFound, let swiftRange = Range(r, in: text) {
                groups.append(String(text[swiftRange]))
            } else {
                groups.append("")
            }
        }
        return groups
    }

    private static func collapseEmptySeparators(_ text: String) -> String {
        let parts = text
            .components(separatedBy: " - ")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        return parts.joined(separator: " - ")
    }

    private static func sanitizeFilenameComponent(_ raw: String) -> String {
        let invalid = CharacterSet(charactersIn: "/:\\*?\"<>|\0")
        let cleaned = raw.components(separatedBy: invalid).joined(separator: "_")
            .replacingOccurrences(of: "..", with: "_")
            .replacingOccurrences(of: #"\s{2,}"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: ".")))
        return cleaned
    }

    private static func smartTitleCase(_ input: String) -> String {
        let minorWords: Set<String> = ["a", "an", "and", "as", "at", "but", "by", "for", "in", "nor", "of", "on", "or", "the", "to", "ve", "ile"]
        let words = input.split(separator: " ", omittingEmptySubsequences: true)
        return words.enumerated().map { idx, token in
            let s = String(token)
            // Keep uppercase acronyms like DJ, EP, VIP, UK, USA
            if s.count >= 2 && s.count <= 4 && s == s.uppercased() && s.rangeOfCharacter(from: .letters) != nil {
                return s
            }
            let lower = s.lowercased(with: Locale.current)
            if idx > 0 && idx < words.count - 1 && minorWords.contains(lower) {
                return lower
            }
            return lower.prefix(1).uppercased(with: Locale.current) + lower.dropFirst()
        }.joined(separator: " ")
    }
}
