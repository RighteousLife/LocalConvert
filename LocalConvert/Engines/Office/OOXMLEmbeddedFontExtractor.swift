import Foundation

enum OOXMLEmbeddedFontExtractor: Sendable {
    struct ExtractedFontsResult: Sendable, Equatable {
        let fontDirectoryURL: URL
        let extractedFontURLs: [URL]
        let extractedCount: Int
        let skippedUnsafeEntries: Int
    }

    static let supportedOOXMLExtensions: Set<String> = [
        "pptx", "docx", "xlsx", "potx", "dotx", "xltx", "ppsx", "pptm", "docm", "xlsm"
    ]

    private static let unzipExecutablePath = "/usr/bin/unzip"
    private static let processTimeoutSeconds: TimeInterval = 15.0
    private static let maxFontEntries = 64
    private static let maxSingleFontBytes = 25 * 1024 * 1024
    private static let maxTotalFontBytes = 100 * 1024 * 1024
    private static let candidateFontExtensions: Set<String> = [
        "odttf", "fntdata", "ttf", "otf", "ttc"
    ]

    /// De-obfuscates an ECMA-376 Part 2 §14.2.1 `.odttf` font payload using the reversed 16-byte GUID key
    /// XORed across the first up to 32 bytes.
    static func deobfuscateODTTF(_ data: Data, guidString: String) -> Data? {
        let hexChars = guidString.filter { ch in
            ("0"..."9").contains(ch) || ("a"..."f").contains(ch) || ("A"..."F").contains(ch)
        }
        guard hexChars.count == 32 else {
            return nil
        }

        var parsedBytes: [UInt8] = []
        parsedBytes.reserveCapacity(16)

        var index = hexChars.startIndex
        while index < hexChars.endIndex {
            let nextIndex = hexChars.index(index, offsetBy: 2)
            let pair = hexChars[index..<nextIndex]
            guard let byte = UInt8(pair, radix: 16) else {
                return nil
            }
            parsedBytes.append(byte)
            index = nextIndex
        }

        guard parsedBytes.count == 16 else {
            return nil
        }

        let key = Array(parsedBytes.reversed())
        var bytes = Array(data)
        let xorLimit = min(32, bytes.count)
        for i in 0..<xorLimit {
            bytes[i] ^= key[i % 16]
        }
        return Data(bytes)
    }

    /// Validates that `data` begins with a supported TrueType/OpenType/TTC font header magic sequence.
    static func isValidFontMagicBytes(_ data: Data) -> Bool {
        guard data.count >= 12 else {
            return false
        }
        let header = Array(data.prefix(4))
        return header == [0x00, 0x01, 0x00, 0x00] // TrueType SFNT
            || header == [0x74, 0x72, 0x75, 0x65] // "true"
            || header == [0x4F, 0x54, 0x54, 0x4F] // "OTTO" (OpenType CFF)
            || header == [0x74, 0x74, 0x63, 0x66] // "ttcf" (TrueType Collection)
    }

    /// Extracts embedded fonts from an OOXML package into `destinationDirectory`, validating entry paths,
    /// bounding entry counts and sizes, and de-obfuscating `.odttf` payloads when required.
    static func extractEmbeddedFonts(
        from archiveURL: URL,
        into destinationDirectory: URL
    ) async throws -> ExtractedFontsResult {
        try FileManager.default.createDirectory(
            at: destinationDirectory,
            withIntermediateDirectories: true
        )

        let ext = archiveURL.pathExtension.lowercased()
        guard supportedOOXMLExtensions.contains(ext),
              FileManager.default.fileExists(atPath: archiveURL.path),
              FileManager.default.isExecutableFile(atPath: unzipExecutablePath) else {
            return ExtractedFontsResult(
                fontDirectoryURL: destinationDirectory,
                extractedFontURLs: [],
                extractedCount: 0,
                skippedUnsafeEntries: 0
            )
        }

        try Task.checkCancellation()

        let listProcess = Process()
        listProcess.executableURL = URL(fileURLWithPath: unzipExecutablePath)
        listProcess.arguments = ["-Z1", archiveURL.path]

        let listOutput = try await AsyncProcessRunner.run(
            listProcess,
            timeout: processTimeoutSeconds
        )

        guard listOutput.terminationStatus == 0,
              let listingString = String(data: listOutput.stdout, encoding: .utf8) else {
            return ExtractedFontsResult(
                fontDirectoryURL: destinationDirectory,
                extractedFontURLs: [],
                extractedCount: 0,
                skippedUnsafeEntries: 0
            )
        }

        let candidateEntries = listingString
            .split(whereSeparator: \.isNewline)
            .map(String.init)
            .filter { entry in
                guard !entry.isEmpty, !entry.hasSuffix("/") else {
                    return false
                }
                return isCandidateFontEntry(entry)
            }
            .prefix(maxFontEntries)

        var extractedFontURLs: [URL] = []
        var skippedUnsafeEntries = 0
        var totalExtractedBytes = 0

        for entry in candidateEntries {
            try Task.checkCancellation()

            do {
                _ = try ArchiveInspectorEngine.validateEntryPath(entry, destinationRoot: destinationDirectory)
            } catch {
                skippedUnsafeEntries += 1
                continue
            }

            if entry.hasPrefix("-") {
                skippedUnsafeEntries += 1
                continue
            }

            if totalExtractedBytes >= maxTotalFontBytes {
                break
            }

            let extractProcess = Process()
            extractProcess.executableURL = URL(fileURLWithPath: unzipExecutablePath)
            extractProcess.arguments = ["-p", archiveURL.path, entry]

            let extractOutput = try await AsyncProcessRunner.run(
                extractProcess,
                timeout: processTimeoutSeconds
            )

            guard extractOutput.terminationStatus == 0 else {
                continue
            }

            let rawData = extractOutput.stdout
            guard !rawData.isEmpty,
                  rawData.count <= maxSingleFontBytes,
                  totalExtractedBytes + rawData.count <= maxTotalFontBytes else {
                continue
            }

            let entryURL = URL(fileURLWithPath: entry)
            let entryExt = entryURL.pathExtension.lowercased()
            let stem = entryURL.deletingPathExtension().lastPathComponent
            let cleanedStem = stem
                .replacingOccurrences(of: "{", with: "")
                .replacingOccurrences(of: "}", with: "")

            let finalData: Data
            if entryExt == "odttf" || !isValidFontMagicBytes(rawData) {
                if let deobfuscated = deobfuscateODTTF(rawData, guidString: cleanedStem),
                   isValidFontMagicBytes(deobfuscated) {
                    finalData = deobfuscated
                } else if isValidFontMagicBytes(rawData) {
                    finalData = rawData
                } else {
                    continue
                }
            } else {
                finalData = rawData
            }

            let outputExt = resolvedFontExtension(for: finalData)
            let outputURL = uniqueFontFileURL(
                in: destinationDirectory,
                preferredStem: cleanedStem,
                fileExtension: outputExt
            )

            try finalData.write(to: outputURL, options: .atomic)
            totalExtractedBytes += finalData.count
            extractedFontURLs.append(outputURL)
        }

        return ExtractedFontsResult(
            fontDirectoryURL: destinationDirectory,
            extractedFontURLs: extractedFontURLs,
            extractedCount: extractedFontURLs.count,
            skippedUnsafeEntries: skippedUnsafeEntries
        )
    }

    private static func isCandidateFontEntry(_ entry: String) -> Bool {
        let lowercased = entry.lowercased()
        if lowercased.contains("/fonts/") || lowercased.hasPrefix("fonts/") {
            return true
        }
        let ext = (lowercased as NSString).pathExtension
        return candidateFontExtensions.contains(ext)
    }

    private static func resolvedFontExtension(for data: Data) -> String {
        let header = Array(data.prefix(4))
        if header == [0x4F, 0x54, 0x54, 0x4F] {
            return "otf"
        }
        if header == [0x74, 0x74, 0x63, 0x66] {
            return "ttc"
        }
        return "ttf"
    }

    private static func uniqueFontFileURL(
        in directory: URL,
        preferredStem: String,
        fileExtension: String
    ) -> URL {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_"))
        let sanitized = preferredStem
            .unicodeScalars
            .map { allowed.contains($0) ? Character($0) : "_" }
        let baseName = String(sanitized).trimmingCharacters(in: CharacterSet(charactersIn: "_"))
        let stem = baseName.isEmpty ? "embedded-font" : baseName

        var candidate = directory.appendingPathComponent("\(stem).\(fileExtension)")
        var suffix = 1
        while FileManager.default.fileExists(atPath: candidate.path) {
            candidate = directory.appendingPathComponent("\(stem)-\(suffix).\(fileExtension)")
            suffix += 1
        }
        return candidate
    }
}
