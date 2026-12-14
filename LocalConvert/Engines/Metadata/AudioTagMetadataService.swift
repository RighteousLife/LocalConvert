import Foundation
import AVFoundation
import AppKit
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
import os.log

// MARK: - Audio Tag & Artwork Models

enum AudioExplicitAdvisory: String, CaseIterable, Identifiable, Codable, Sendable {
    case none = "None"
    case explicit = "Explicit"
    case clean = "Clean"

    var id: String { rawValue }

    var mp4AtomValue: String {
        switch self {
        case .none: return "0"
        case .explicit: return "1"
        case .clean: return "2"
        }
    }

    static func parse(_ raw: String?) -> AudioExplicitAdvisory {
        guard let raw else { return .none }
        let norm = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        switch norm {
        case "1", "4", "explicit", "yes", "true":
            return .explicit
        case "2", "clean":
            return .clean
        default:
            return .none
        }
    }
}

struct AudioArtworkTechnicalInfo: Equatable, Hashable, Codable, Sendable {
    let width: Int
    let height: Int
    let byteSize: Int
    let format: String
    let mimeType: String
    let colorSpace: String
    let isProgressiveJPEG: Bool
    let isCMYK: Bool

    var formattedDimensions: String {
        "\(width)×\(height)"
    }

    var formattedByteSize: String {
        ByteCountFormatter.string(fromByteCount: Int64(byteSize), countStyle: .file)
    }

    var summaryBadge: String {
        var parts = [format, formattedDimensions, formattedByteSize, colorSpace]
        if isProgressiveJPEG {
            parts.append("Progressive")
        }
        return parts.joined(separator: " · ")
    }
}

struct AudioArtworkPayload: Equatable, Sendable {
    var data: Data
    var info: AudioArtworkTechnicalInfo

    var nsImage: NSImage? {
        NSImage(data: data)
    }
}

struct AudioTagRecord: Equatable, Sendable {
    // Core Tags
    var title: String = ""
    var artist: String = ""
    var album: String = ""
    var albumArtist: String = ""
    var releaseDate: String = ""
    var genre: String = ""
    var comment: String = ""

    // Album Structure
    var trackNumber: Int? = nil
    var trackTotal: Int? = nil
    var discNumber: Int? = nil
    var discTotal: Int? = nil
    var isCompilation: Bool = false
    var explicitAdvisory: AudioExplicitAdvisory = .none

    // Extended Credits & Catalog
    var composer: String = ""
    var publisher: String = ""
    var copyright: String = ""
    var grouping: String = ""
    var bpm: Int? = nil
    var initialKey: String = ""
    var isrc: String = ""

    // Lyrics & Artwork
    var lyrics: String = ""
    var artwork: AudioArtworkPayload? = nil

    var year: Int? {
        let trimmed = releaseDate.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 4 else { return nil }
        return Int(trimmed.prefix(4))
    }

    var formattedTrackPair: String {
        switch (trackNumber, trackTotal) {
        case (let n?, let t?) where t > 0: return "\(n)/\(t)"
        case (let n?, _): return "\(n)"
        default: return ""
        }
    }

    var formattedDiscPair: String {
        switch (discNumber, discTotal) {
        case (let d?, let t?) where t > 0: return "\(d)/\(t)"
        case (let d?, _): return "\(d)"
        default: return ""
        }
    }
}

// MARK: - Batch Patch & Multi-Selection Summary

enum AudioTagPatchValue<T: Equatable & Sendable>: Equatable, Sendable {
    case unchanged
    case set(T)
}

struct AudioTagBatchPatch: Equatable, Sendable {
    var title: AudioTagPatchValue<String> = .unchanged
    var artist: AudioTagPatchValue<String> = .unchanged
    var album: AudioTagPatchValue<String> = .unchanged
    var albumArtist: AudioTagPatchValue<String> = .unchanged
    var releaseDate: AudioTagPatchValue<String> = .unchanged
    var genre: AudioTagPatchValue<String> = .unchanged
    var comment: AudioTagPatchValue<String> = .unchanged
    var trackNumber: AudioTagPatchValue<Int?> = .unchanged
    var trackTotal: AudioTagPatchValue<Int?> = .unchanged
    var discNumber: AudioTagPatchValue<Int?> = .unchanged
    var discTotal: AudioTagPatchValue<Int?> = .unchanged
    var isCompilation: AudioTagPatchValue<Bool> = .unchanged
    var explicitAdvisory: AudioTagPatchValue<AudioExplicitAdvisory> = .unchanged
    var composer: AudioTagPatchValue<String> = .unchanged
    var publisher: AudioTagPatchValue<String> = .unchanged
    var copyright: AudioTagPatchValue<String> = .unchanged
    var grouping: AudioTagPatchValue<String> = .unchanged
    var bpm: AudioTagPatchValue<Int?> = .unchanged
    var initialKey: AudioTagPatchValue<String> = .unchanged
    var isrc: AudioTagPatchValue<String> = .unchanged
    var lyrics: AudioTagPatchValue<String> = .unchanged
    var artwork: AudioTagPatchValue<AudioArtworkPayload?> = .unchanged

    func applying(to record: AudioTagRecord) -> AudioTagRecord {
        var copy = record
        if case .set(let v) = title { copy.title = v }
        if case .set(let v) = artist { copy.artist = v }
        if case .set(let v) = album { copy.album = v }
        if case .set(let v) = albumArtist { copy.albumArtist = v }
        if case .set(let v) = releaseDate { copy.releaseDate = v }
        if case .set(let v) = genre { copy.genre = v }
        if case .set(let v) = comment { copy.comment = v }
        if case .set(let v) = trackNumber { copy.trackNumber = v }
        if case .set(let v) = trackTotal { copy.trackTotal = v }
        if case .set(let v) = discNumber { copy.discNumber = v }
        if case .set(let v) = discTotal { copy.discTotal = v }
        if case .set(let v) = isCompilation { copy.isCompilation = v }
        if case .set(let v) = explicitAdvisory { copy.explicitAdvisory = v }
        if case .set(let v) = composer { copy.composer = v }
        if case .set(let v) = publisher { copy.publisher = v }
        if case .set(let v) = copyright { copy.copyright = v }
        if case .set(let v) = grouping { copy.grouping = v }
        if case .set(let v) = bpm { copy.bpm = v }
        if case .set(let v) = initialKey { copy.initialKey = v }
        if case .set(let v) = isrc { copy.isrc = v }
        if case .set(let v) = lyrics { copy.lyrics = v }
        if case .set(let v) = artwork { copy.artwork = v }
        return copy
    }
}

enum AudioMultiFieldState<T: Equatable & Sendable>: Equatable, Sendable {
    case uniform(T)
    case multiple

    var uniformValue: T? {
        if case .uniform(let v) = self { return v }
        return nil
    }

    var isMultiple: Bool {
        if case .multiple = self { return true }
        return false
    }
}

struct AudioTagMultiSelectionSummary: Equatable, Sendable {
    let count: Int
    let title: AudioMultiFieldState<String>
    let artist: AudioMultiFieldState<String>
    let album: AudioMultiFieldState<String>
    let albumArtist: AudioMultiFieldState<String>
    let releaseDate: AudioMultiFieldState<String>
    let genre: AudioMultiFieldState<String>
    let comment: AudioMultiFieldState<String>
    let trackNumber: AudioMultiFieldState<Int?>
    let trackTotal: AudioMultiFieldState<Int?>
    let discNumber: AudioMultiFieldState<Int?>
    let discTotal: AudioMultiFieldState<Int?>
    let isCompilation: AudioMultiFieldState<Bool>
    let explicitAdvisory: AudioMultiFieldState<AudioExplicitAdvisory>
    let composer: AudioMultiFieldState<String>
    let publisher: AudioMultiFieldState<String>
    let copyright: AudioMultiFieldState<String>
    let grouping: AudioMultiFieldState<String>
    let bpm: AudioMultiFieldState<Int?>
    let initialKey: AudioMultiFieldState<String>
    let isrc: AudioMultiFieldState<String>
    let lyrics: AudioMultiFieldState<String>
    let artwork: AudioMultiFieldState<AudioArtworkPayload?>

    static func summarize(_ records: [AudioTagRecord]) -> AudioTagMultiSelectionSummary {
        func merge<T: Equatable & Sendable>(_ values: [T], fallback: T) -> AudioMultiFieldState<T> {
            guard let first = values.first else { return .uniform(fallback) }
            for v in values.dropFirst() where v != first {
                return .multiple
            }
            return .uniform(first)
        }
        return AudioTagMultiSelectionSummary(
            count: records.count,
            title: merge(records.map(\.title), fallback: ""),
            artist: merge(records.map(\.artist), fallback: ""),
            album: merge(records.map(\.album), fallback: ""),
            albumArtist: merge(records.map(\.albumArtist), fallback: ""),
            releaseDate: merge(records.map(\.releaseDate), fallback: ""),
            genre: merge(records.map(\.genre), fallback: ""),
            comment: merge(records.map(\.comment), fallback: ""),
            trackNumber: merge(records.map(\.trackNumber), fallback: nil),
            trackTotal: merge(records.map(\.trackTotal), fallback: nil),
            discNumber: merge(records.map(\.discNumber), fallback: nil),
            discTotal: merge(records.map(\.discTotal), fallback: nil),
            isCompilation: merge(records.map(\.isCompilation), fallback: false),
            explicitAdvisory: merge(records.map(\.explicitAdvisory), fallback: .none),
            composer: merge(records.map(\.composer), fallback: ""),
            publisher: merge(records.map(\.publisher), fallback: ""),
            copyright: merge(records.map(\.copyright), fallback: ""),
            grouping: merge(records.map(\.grouping), fallback: ""),
            bpm: merge(records.map(\.bpm), fallback: nil),
            initialKey: merge(records.map(\.initialKey), fallback: ""),
            isrc: merge(records.map(\.isrc), fallback: ""),
            lyrics: merge(records.map(\.lyrics), fallback: ""),
            artwork: merge(records.map(\.artwork), fallback: nil)
        )
    }
}

// MARK: - Artwork Inspection & Spotify-Safe Optimization

enum AudioArtworkHelper {
    static func inspectArtwork(data: Data) -> AudioArtworkTechnicalInfo? {
        guard !data.isEmpty,
              let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
              CGImageSourceGetCount(source) > 0,
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] else {
            return nil
        }

        let width = (props[kCGImagePropertyPixelWidth] as? Int) ?? 0
        let height = (props[kCGImagePropertyPixelHeight] as? Int) ?? 0
        guard width > 0, height > 0 else { return nil }

        let typeID = CGImageSourceGetType(source) as String? ?? ""
        let (format, mimeType) = resolveFormatAndMime(data: data, uti: typeID)

        let rawColorModel = (props[kCGImagePropertyColorModel] as? String) ?? ""
        var isCMYK = rawColorModel.uppercased() == "CMYK"
        var colorSpaceName = rawColorModel.isEmpty ? "RGB" : rawColorModel

        if let cgImage = CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCache: false] as CFDictionary),
           let cs = cgImage.colorSpace {
            switch cs.model {
            case .cmyk:
                isCMYK = true
                colorSpaceName = "CMYK"
            case .rgb:
                colorSpaceName = "sRGB"
            case .monochrome:
                colorSpaceName = "Grayscale"
            default:
                break
            }
        }

        let isProgressive = (format == "JPEG") && detectProgressiveJPEG(in: data)

        return AudioArtworkTechnicalInfo(
            width: width,
            height: height,
            byteSize: data.count,
            format: format,
            mimeType: mimeType,
            colorSpace: colorSpaceName,
            isProgressiveJPEG: isProgressive,
            isCMYK: isCMYK
        )
    }

    static func makePayload(from data: Data) throws -> AudioArtworkPayload {
        guard let info = inspectArtwork(data: data) else {
            throw MetadataError.invalidArtwork("Artwork bytes could not be decoded as a valid image.")
        }
        return AudioArtworkPayload(data: data, info: info)
    }

    /// Optimizes artwork to Baseline sRGB JPEG `<= maxDimension×maxDimension` and `< maxBytes` (Spotify-safe).
    static func optimizeForSpotify(
        data: Data,
        maxDimension: Int = 1000,
        maxBytes: Int = 350_000
    ) throws -> AudioArtworkPayload {
        guard !data.isEmpty,
              let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
              let cgImage = CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCache: false] as CFDictionary),
              cgImage.width > 0, cgImage.height > 0 else {
            throw MetadataError.invalidArtwork("Unable to decode artwork for optimization.")
        }

        let maxEdge = max(cgImage.width, cgImage.height)
        let targetW: Int
        let targetH: Int
        if maxEdge > maxDimension {
            let scale = Double(maxDimension) / Double(maxEdge)
            targetW = max(1, Int((Double(cgImage.width) * scale).rounded()))
            targetH = max(1, Int((Double(cgImage.height) * scale).rounded()))
        } else {
            targetW = cgImage.width
            targetH = cgImage.height
        }

        // Draw into an explicit 8-bit sRGB context (converts CMYK/Display-P3/alpha cleanly to opaque sRGB).
        let srgb = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: nil,
            width: targetW,
            height: targetH,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: srgb,
            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        ) else {
            throw MetadataError.invalidArtwork("Unable to allocate sRGB bitmap context for artwork.")
        }
        ctx.interpolationQuality = .high
        ctx.setFillColor(CGColor(colorSpace: srgb, components: [0, 0, 0, 1])!)
        ctx.fill(CGRect(x: 0, y: 0, width: targetW, height: targetH))
        ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: targetW, height: targetH))
        guard let rendered = ctx.makeImage() else {
            throw MetadataError.invalidArtwork("Unable to render sRGB artwork image.")
        }

        // Adaptive quality loop ensuring Baseline (non-progressive) RGB JPEG < maxBytes.
        let qualities: [CGFloat] = [0.88, 0.80, 0.72, 0.64, 0.56, 0.48, 0.40]
        var bestData: Data? = nil
        for q in qualities {
            let out = NSMutableData()
            guard let dest = CGImageDestinationCreateWithData(out as CFMutableData, UTType.jpeg.identifier as CFString, 1, nil) else {
                continue
            }
            let opts: [CFString: Any] = [
                kCGImageDestinationLossyCompressionQuality: q,
                kCGImagePropertyJFIFIsProgressive: false
            ]
            CGImageDestinationAddImage(dest, rendered, opts as CFDictionary)
            guard CGImageDestinationFinalize(dest) else { continue }
            let encoded = out as Data
            bestData = encoded
            if encoded.count < maxBytes {
                break
            }
        }

        guard let finalData = bestData, let finalInfo = inspectArtwork(data: finalData) else {
            throw MetadataError.invalidArtwork("Failed to encode optimized Baseline JPEG artwork.")
        }
        return AudioArtworkPayload(data: finalData, info: finalInfo)
    }

    static func exportArtwork(_ payload: AudioArtworkPayload, to url: URL) throws {
        try payload.data.write(to: url, options: .atomic)
    }

    static func detectProgressiveJPEG(in data: Data) -> Bool {
        let bytes = [UInt8](data)
        let n = bytes.count
        guard n >= 4, bytes[0] == 0xFF, bytes[1] == 0xD8 else { return false }
        var i = 2
        while i + 1 < n {
            if bytes[i] != 0xFF {
                i += 1
                continue
            }
            while i < n && bytes[i] == 0xFF { i += 1 }
            guard i < n else { break }
            let marker = bytes[i]
            i += 1
            if marker == 0xC2 || marker == 0xC6 || marker == 0xCA || marker == 0xCE {
                return true // SOF2 / Progressive DCT
            }
            if marker == 0xC0 || marker == 0xD9 || marker == 0xDA {
                return false // Baseline SOF0 / EOI / SOS reached
            }
            if marker == 0x01 || (marker >= 0xD0 && marker <= 0xD7) {
                continue // Standalone markers
            }
            guard i + 1 < n else { break }
            let length = (Int(bytes[i]) << 8) | Int(bytes[i + 1])
            guard length >= 2 else { break }
            i += length
        }
        return false
    }

    private static func resolveFormatAndMime(data: Data, uti: String) -> (String, String) {
        if data.count >= 3 && data[0] == 0xFF && data[1] == 0xD8 && data[2] == 0xFF {
            return ("JPEG", "image/jpeg")
        }
        if data.count >= 8 && data.prefix(8) == Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]) {
            return ("PNG", "image/png")
        }
        if data.count >= 12,
           String(data: data.prefix(4), encoding: .ascii) == "RIFF",
           String(data: data[8..<12], encoding: .ascii) == "WEBP" {
            return ("WebP", "image/webp")
        }
        let low = uti.lowercased()
        if low.contains("jpeg") || low.contains("jpg") { return ("JPEG", "image/jpeg") }
        if low.contains("png") { return ("PNG", "image/png") }
        if low.contains("webp") { return ("WebP", "image/webp") }
        if low.contains("heic") || low.contains("heif") { return ("HEIC", "image/heic") }
        return ("Image", "image/jpeg")
    }
}

// MARK: - Lyrics Import / Export Helper

enum AudioLyricsFileHelper {
    static func importLyrics(from url: URL) throws -> String {
        let data = try Data(contentsOf: url)
        if let utf8 = String(data: data, encoding: .utf8) {
            return utf8
        }
        if let latin = String(data: data, encoding: .isoLatin1) {
            return latin
        }
        throw MetadataError.readFailure("Unable to decode lyrics file as text.")
    }

    static func exportLyrics(_ lyrics: String, to url: URL) throws {
        guard let data = lyrics.data(using: .utf8) else {
            throw MetadataError.writeFailure("Unable to encode lyrics as UTF-8.")
        }
        try data.write(to: url, options: .atomic)
    }
}

// MARK: - Shared Atomic File Commit & Safe Overwrite Helper (LC-001)

enum AudioSafeFileCommit {
    static let defaultTrashHandler: @Sendable (URL) throws -> Void = { url in
        var resulting: NSURL?
        try FileManager.default.trashItem(at: url, resultingItemURL: &resulting)
    }

    /// Probes an output audio/media file to verify `size > 0` and at least one valid audio stream
    /// (and optionally a valid video stream when `requireVideoStream` is true).
    static func verifyProducedMedia(
        at url: URL,
        requireVideoStream: Bool = false
    ) async throws {
        let fm = FileManager.default
        guard fm.fileExists(atPath: url.path) else {
            throw MetadataError.writeFailure("Output file was not created.")
        }
        let size = (try? fm.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.int64Value ?? 0
        guard size > 0 else {
            throw MetadataError.writeFailure("Output file is empty (0 bytes).")
        }

        let provider = BundledFFmpegProvider(fallbackToSystem: BundledBinarySecurityPolicy.allowsSystemFallback)
        guard let ffprobePath = await provider.findFFprobePath() else {
            throw ConversionError.engineNotAvailable("Bundled ffprobe is required to verify audio output.")
        }

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: ffprobePath)
        proc.arguments = ["-v", "error", "-show_streams", "-of", "json", url.path]
        let output = try await AsyncProcessRunner.run(proc, stdin: .nullDevice, timeout: 20)
        guard output.terminationStatus == 0,
              let json = try? JSONSerialization.jsonObject(with: output.stdout) as? [String: Any],
              let streams = json["streams"] as? [[String: Any]] else {
            throw MetadataError.writeFailure("FFprobe verification failed on generated output.")
        }

        let hasAudio = streams.contains { ($0["codec_type"] as? String) == "audio" }
        guard hasAudio else {
            throw MetadataError.writeFailure("Verified output does not contain a valid audio stream.")
        }
        if requireVideoStream {
            let hasVideo = streams.contains {
                ($0["codec_type"] as? String) == "video"
                    && (($0["disposition"] as? [String: Any])?["attached_pic"] as? Int ?? 0) == 0
            }
            guard hasVideo else {
                throw MetadataError.writeFailure("Verified video output does not contain a valid video stream.")
            }
        }
    }

    /// Commits a verified temporary output file safely according to overwrite / copy rules:
    /// - Same-extension overwrite: copies timestamps & Finder tags to temp, atomically replaces source.
    /// - Different-extension overwrite: writes verified output beside source, copies timestamps/tags,
    ///   then moves old source safely to macOS Trash via `trashHandler` (NEVER permanent removeItem).
    /// - Save as copy: reserves collision-safe URL, atomically moves temp, copies timestamps/tags.
    static func commitVerifiedTempFile(
        tempURL: URL,
        sourceURL: URL,
        targetExtension: String,
        overwriteOriginal: Bool,
        copySuffix: String,
        outputDirectory: URL? = nil,
        preserveFileMetadata: Bool = true,
        requireVideoStream: Bool = false,
        trashHandler: @escaping @Sendable (URL) throws -> Void = AudioSafeFileCommit.defaultTrashHandler
    ) async throws -> (outputURL: URL, trashedOriginal: Bool) {
        try await verifyProducedMedia(at: tempURL, requireVideoStream: requireVideoStream)

        let cleanExt = targetExtension.trimmingCharacters(in: CharacterSet(charactersIn: ".")).lowercased()
        let sourceExt = sourceURL.pathExtension.lowercased()

        if overwriteOriginal {
            let sourceDir = sourceURL.deletingLastPathComponent()
            let sourceStem = sourceURL.deletingPathExtension().lastPathComponent

            if sourceExt == cleanExt {
                if preserveFileMetadata {
                    FileMetadataPreservationHelper.copyTimestampsAndFinderTagsIfEnabled(from: sourceURL, to: tempURL)
                }
                let finalURL = try OutputReservationCoordinator.moveOrReplaceTempFile(
                    tempURL,
                    to: sourceURL,
                    policy: .overwrite
                )
                return (finalURL, false)
            } else {
                // Different-extension overwrite: write beside source, verify, copy metadata, then trash original.
                let desiredTarget = sourceDir.appendingPathComponent(
                    OutputReservationCoordinator.makeOutputFilename(baseName: sourceStem, extension: cleanExt)
                )
                let finalURL: URL
                if FileManager.default.fileExists(atPath: desiredTarget.path) {
                    let uniqueTarget = try OutputReservationCoordinator.reserveUniqueOutputURL(
                        directory: sourceDir,
                        baseName: sourceStem,
                        extension: cleanExt,
                        sourceURL: sourceURL,
                        policy: .createUnique
                    )
                    defer { OutputReservationCoordinator.releaseReservedOutputURL(uniqueTarget) }
                    finalURL = try OutputReservationCoordinator.moveOrReplaceTempFile(
                        tempURL,
                        to: uniqueTarget,
                        policy: .createUnique
                    )
                } else {
                    finalURL = try OutputReservationCoordinator.moveOrReplaceTempFile(
                        tempURL,
                        to: desiredTarget,
                        policy: .createUnique
                    )
                }

                // Re-verify published file exists & is non-empty before trashing original
                let publishedSize = (try? FileManager.default.attributesOfItem(atPath: finalURL.path)[.size] as? NSNumber)?.int64Value ?? 0
                guard FileManager.default.fileExists(atPath: finalURL.path), publishedSize > 0 else {
                    throw MetadataError.writeFailure("Published replacement file failed existence verification; original file kept intact.")
                }

                if preserveFileMetadata {
                    FileMetadataPreservationHelper.copyTimestampsAndFinderTagsIfEnabled(from: sourceURL, to: finalURL)
                }

                try trashHandler(sourceURL)
                return (finalURL, true)
            }
        } else {
            let destDir = outputDirectory ?? sourceURL.deletingLastPathComponent()
            try FileManager.default.createDirectory(at: destDir, withIntermediateDirectories: true)
            let baseStem = sourceURL.deletingPathExtension().lastPathComponent
            let suffixedBase = copySuffix.isEmpty ? baseStem : "\(baseStem)\(copySuffix)"
            let finalURL = try OutputReservationCoordinator.finalizeOutputFile(
                from: tempURL,
                directory: destDir,
                baseName: suffixedBase,
                extension: cleanExt,
                sourceURL: sourceURL,
                policy: .createUnique
            )
            if preserveFileMetadata {
                FileMetadataPreservationHelper.copyTimestampsAndFinderTagsIfEnabled(from: sourceURL, to: finalURL)
            }
            return (finalURL, false)
        }
    }
}

// MARK: - Rich Audio Tag Metadata Service

enum AudioTagMetadataService {
    private static let logger = Logger(subsystem: "com.localconvert.app", category: "AudioTagMetadataService")

    static let supportedExtensions: Set<String> = [
        "mp3", "m4a", "mp4", "m4b", "flac", "wav", "aiff", "aif", "ogg", "opus", "wma", "alac"
    ]

    static func isAudioFile(_ url: URL) -> Bool {
        supportedExtensions.contains(url.pathExtension.lowercased())
    }

    static func discoverAudioFiles(in urls: [URL]) -> [URL] {
        let fm = FileManager.default
        var results: [URL] = []
        var seen = Set<String>()

        func appendIfValid(_ fileURL: URL) {
            let std = fileURL.standardizedFileURL
            guard isAudioFile(std), !seen.contains(std.path) else { return }
            seen.insert(std.path)
            results.append(std)
        }

        for url in urls {
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: url.path, isDirectory: &isDir) else { continue }
            if isDir.boolValue {
                guard let enumerator = fm.enumerator(
                    at: url,
                    includingPropertiesForKeys: [.isRegularFileKey],
                    options: [.skipsHiddenFiles]
                ) else { continue }
                var dirFiles: [URL] = []
                for case let child as URL in enumerator {
                    if isAudioFile(child) {
                        dirFiles.append(child)
                    }
                }
                dirFiles.sort {
                    $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending
                }
                for child in dirFiles {
                    appendIfValid(child)
                }
            } else {
                appendIfValid(url)
            }
        }
        return results
    }

    // MARK: - Read Tags

    static func readTags(from url: URL) async throws -> AudioTagRecord {
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw MetadataError.fileNotFound(url)
        }

        let provider = BundledFFmpegProvider(fallbackToSystem: BundledBinarySecurityPolicy.allowsSystemFallback)
        guard let ffprobePath = await provider.findFFprobePath() else {
            throw ConversionError.engineNotAvailable("Bundled ffprobe is required to read audio tags.")
        }

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: ffprobePath)
        proc.arguments = [
            "-v", "error",
            "-show_format",
            "-show_streams",
            "-of", "json",
            url.path
        ]
        let output = try await AsyncProcessRunner.run(proc, stdin: .nullDevice, timeout: 20)
        guard output.terminationStatus == 0,
              let json = try? JSONSerialization.jsonObject(with: output.stdout) as? [String: Any] else {
            throw MetadataError.readFailure("Unable to probe audio tags for \(url.lastPathComponent).")
        }

        var tags: [String: String] = [:]
        if let format = json["format"] as? [String: Any],
           let formatTags = format["tags"] as? [String: Any] {
            for (k, v) in formatTags {
                if let s = v as? String {
                    tags[k.lowercased()] = s
                }
            }
        }

        var hasAttachedPic = false
        if let streams = json["streams"] as? [[String: Any]] {
            for stream in streams {
                if (stream["codec_type"] as? String) == "audio",
                   let streamTags = stream["tags"] as? [String: Any] {
                    for (k, v) in streamTags {
                        if let s = v as? String, tags[k.lowercased()] == nil {
                            tags[k.lowercased()] = s
                        }
                    }
                }
                if ((stream["disposition"] as? [String: Any])?["attached_pic"] as? Int) == 1 {
                    hasAttachedPic = true
                }
            }
        }

        var record = AudioTagRecord()
        record.title = tags["title"] ?? ""
        record.artist = tags["artist"] ?? tags["author"] ?? ""
        record.album = tags["album"] ?? ""
        record.albumArtist = tags["album_artist"] ?? tags["albumartist"] ?? tags["aart"] ?? ""
        record.releaseDate = tags["date"] ?? tags["year"] ?? tags["tdrc"] ?? tags["tyer"] ?? ""
        record.genre = tags["genre"] ?? ""
        record.comment = tags["comment"] ?? tags["comment-eng"] ?? tags["comment-xxx"] ?? tags["description"] ?? ""

        let (trackNum, trackTot) = parsePair(
            primary: tags["track"] ?? tags["tracknumber"],
            totalTag: tags["tracktotal"] ?? tags["totaltracks"]
        )
        record.trackNumber = trackNum
        record.trackTotal = trackTot

        let (discNum, discTot) = parsePair(
            primary: tags["disc"] ?? tags["discnumber"],
            totalTag: tags["disctotal"] ?? tags["totaldiscs"]
        )
        record.discNumber = discNum
        record.discTotal = discTot

        let compRaw = (tags["compilation"] ?? tags["tcmp"] ?? tags["cpil"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        record.isCompilation = (compRaw == "1" || compRaw == "true" || compRaw == "yes")

        let explicitRaw = tags["itunesadvisory"] ?? tags["explicit"] ?? tags["rtng"] ?? tags["advisory"]
        record.explicitAdvisory = AudioExplicitAdvisory.parse(explicitRaw)

        record.composer = tags["composer"] ?? ""
        record.publisher = tags["publisher"] ?? tags["tpub"] ?? tags["organization"] ?? tags["label"] ?? ""
        record.copyright = tags["copyright"] ?? tags["tcop"] ?? ""
        record.grouping = tags["grouping"] ?? tags["tit1"] ?? tags["contentgroup"] ?? ""
        if let bpmRaw = tags["tbpm"] ?? tags["bpm"] ?? tags["tmpo"] {
            let digits = bpmRaw.trimmingCharacters(in: .whitespacesAndNewlines)
            if let intBPM = Int(digits) {
                record.bpm = intBPM
            } else if let dblBPM = Double(digits) {
                record.bpm = Int(dblBPM.rounded())
            }
        }
        record.initialKey = tags["tkey"] ?? tags["initialkey"] ?? tags["initial_key"] ?? tags["key"] ?? ""
        record.isrc = tags["tsrc"] ?? tags["isrc"] ?? ""

        record.lyrics = firstMatchingLyrics(in: tags) ?? ""

        // Extract embedded artwork bytes if present
        if hasAttachedPic, let ffmpegPath = await provider.findFFmpegPath() {
            let artProc = Process()
            artProc.executableURL = URL(fileURLWithPath: ffmpegPath)
            artProc.arguments = [
                "-v", "error",
                "-i", url.path,
                "-an",
                "-vcodec", "copy",
                "-f", "image2pipe",
                "-vframes", "1",
                "pipe:1"
            ]
            if let artRes = try? await AsyncProcessRunner.run(artProc, stdin: .nullDevice, timeout: 15),
               artRes.terminationStatus == 0,
               !artRes.stdout.isEmpty,
               let info = AudioArtworkHelper.inspectArtwork(data: artRes.stdout) {
                record.artwork = AudioArtworkPayload(data: artRes.stdout, info: info)
            }
        }

        // Fallback artwork via AVURLAsset (covers certain M4A files where ffprobe attached_pic isn't flagged)
        if record.artwork == nil {
            let asset = AVURLAsset(url: url)
            if let items = try? await asset.load(.metadata) {
                for item in items {
                    let keyStr = item.commonKey?.rawValue ?? (item.key as? String) ?? ""
                    if keyStr == AVMetadataKey.commonKeyArtwork.rawValue || keyStr == "APIC" || keyStr == "covr",
                       let data = try? await item.load(.dataValue),
                       let info = AudioArtworkHelper.inspectArtwork(data: data) {
                        record.artwork = AudioArtworkPayload(data: data, info: info)
                        break
                    }
                }
            }
        }

        return record
    }

    // MARK: - Write Tags (Lossless -c:a copy + Atomic Commit)

    @discardableResult
    static func writeTags(
        _ record: AudioTagRecord,
        to url: URL,
        preserveFileMetadata: Bool = true
    ) async throws -> URL {
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw MetadataError.fileNotFound(url)
        }

        let provider = BundledFFmpegProvider(fallbackToSystem: BundledBinarySecurityPolicy.allowsSystemFallback)
        guard let ffmpegPath = await provider.findFFmpegPath() else {
            throw ConversionError.engineNotAvailable("Bundled FFmpeg is required for lossless audio tag writes.")
        }

        let ext = url.pathExtension.lowercased()
        let parentDir = url.deletingLastPathComponent()
        let tempOut = parentDir.appendingPathComponent(".localconvert_tag_\(UUID().uuidString).\(ext)")
        var tempArtworkURL: URL? = nil

        defer {
            if FileManager.default.fileExists(atPath: tempOut.path) {
                try? FileManager.default.removeItem(at: tempOut)
            }
            if let artURL = tempArtworkURL {
                try? FileManager.default.removeItem(at: artURL)
            }
        }

        let supportsArtwork = ["mp3", "m4a", "mp4", "m4b", "alac", "flac"].contains(ext)
        var args = ["-y", "-hide_banner", "-v", "error", "-i", url.path]

        var hasArtworkInput = false
        if supportsArtwork, let artwork = record.artwork {
            let (validatedData, artExt) = try AudioMetadataProvider.validateAndNormalizeArtwork(artwork.data)
            let artURL = parentDir.appendingPathComponent(".localconvert_art_\(UUID().uuidString).\(artExt)")
            try validatedData.write(to: artURL)
            tempArtworkURL = artURL
            args.append(contentsOf: ["-i", artURL.path])
            hasArtworkInput = true
        }

        // Preserve unrelated custom tags while cleanly overwriting all managed fields
        args.append(contentsOf: ["-map_metadata", "0"])

        if hasArtworkInput {
            args.append(contentsOf: ["-map", "0:a:0", "-map", "1:v:0", "-c:a", "copy", "-c:v", "copy"])
            switch ext {
            case "mp3":
                args.append(contentsOf: [
                    "-metadata:s:v", "title=Album cover",
                    "-metadata:s:v", "comment=Cover (front)"
                ])
            case "m4a", "mp4", "m4b", "alac":
                args.append(contentsOf: ["-disposition:v", "attached_pic"])
            case "flac":
                args.append(contentsOf: [
                    "-disposition:v", "attached_pic",
                    "-metadata:s:v", "title=Album cover"
                ])
            default:
                break
            }
        } else {
            args.append(contentsOf: ["-map", "0:a:0", "-c:a", "copy"])
        }

        // Format-specific tag hygiene flags
        if ext == "mp3" {
            args.append(contentsOf: ["-id3v2_version", "3", "-write_id3v1", "1"])
        } else if ["m4a", "mp4", "m4b", "alac"].contains(ext) {
            args.append(contentsOf: ["-movflags", "+faststart"])
        }

        // Append tag metadata arguments
        args.append(contentsOf: buildMetadataArguments(for: record, extension: ext))
        args.append(tempOut.path)

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: ffmpegPath)
        proc.arguments = args
        let result = try await AsyncProcessRunner.run(proc, stdin: .nullDevice, timeout: 120)
        guard result.terminationStatus == 0 else {
            let stderr = String(data: result.stderr, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines)
            throw MetadataError.writeFailure("FFmpeg tag write failed (exit \(result.terminationStatus)).", underlying: stderr)
        }

        let (committed, _) = try await AudioSafeFileCommit.commitVerifiedTempFile(
            tempURL: tempOut,
            sourceURL: url,
            targetExtension: ext,
            overwriteOriginal: true,
            copySuffix: "",
            preserveFileMetadata: preserveFileMetadata
        )

        await AudioTechnicalInspector.shared.invalidate(url: committed)
        logger.info("Wrote audio tags losslessly to \(committed.lastPathComponent, privacy: .public)")
        return committed
    }

    /// Builds FFmpeg `-metadata` arguments for `record` tuned for the target container extension.
    static func buildMetadataArguments(for record: AudioTagRecord, extension ext: String) -> [String] {
        var args: [String] = []
        func add(_ key: String, _ value: String) {
            args.append(contentsOf: ["-metadata", "\(key)=\(value)"])
        }

        add("title", record.title)
        add("artist", record.artist)
        if ext == "wma" {
            add("author", record.artist)
        }
        add("album", record.album)
        add("album_artist", record.albumArtist)
        add("date", record.releaseDate)
        add("genre", record.genre)
        add("comment", record.comment)

        // Track & Disc numbers
        if ext == "flac" || ext == "ogg" || ext == "opus" {
            add("track", record.trackNumber.map(String.init) ?? "")
            add("tracktotal", record.trackTotal.map(String.init) ?? "")
            add("disc", record.discNumber.map(String.init) ?? "")
            add("disctotal", record.discTotal.map(String.init) ?? "")
        } else {
            add("track", record.formattedTrackPair)
            add("disc", record.formattedDiscPair)
        }

        add("compilation", record.isCompilation ? "1" : "0")

        // Explicit advisory
        if ext == "m4a" || ext == "mp4" || ext == "m4b" || ext == "alac" {
            add("itunesadvisory", record.explicitAdvisory.mp4AtomValue)
        } else {
            add("ITUNESADVISORY", record.explicitAdvisory == .none ? "" : record.explicitAdvisory.mp4AtomValue)
            add("explicit", record.explicitAdvisory == .none ? "" : record.explicitAdvisory.rawValue.lowercased())
        }

        // Extended Credits & Catalog
        add("composer", record.composer)
        add("publisher", record.publisher)
        add("copyright", record.copyright)
        add("grouping", record.grouping)
        add("TBPM", record.bpm.map(String.init) ?? "")
        if ext != "mp3" {
            add("bpm", record.bpm.map(String.init) ?? "")
        }
        add("TKEY", record.initialKey)
        if ext != "mp3" {
            add("initialkey", record.initialKey)
        }
        add("TSRC", record.isrc)
        if ext != "mp3" {
            add("isrc", record.isrc)
        }

        // Lyrics
        if ext == "mp3" {
            add("lyrics-eng", record.lyrics)
        } else {
            add("lyrics", record.lyrics)
        }

        return args
    }

    // MARK: - Private Parsing Helpers

    private static func parsePair(primary: String?, totalTag: String?) -> (Int?, Int?) {
        var num: Int? = nil
        var tot: Int? = nil
        if let primary = primary?.trimmingCharacters(in: .whitespacesAndNewlines), !primary.isEmpty {
            if primary.contains("/") {
                let parts = primary.split(separator: "/", maxSplits: 1)
                num = Int(parts[0].trimmingCharacters(in: .whitespaces))
                if parts.count > 1 {
                    tot = Int(parts[1].trimmingCharacters(in: .whitespaces))
                }
            } else {
                num = Int(primary)
            }
        }
        if tot == nil, let totalTag = totalTag?.trimmingCharacters(in: .whitespacesAndNewlines), !totalTag.isEmpty {
            tot = Int(totalTag)
        }
        return (num, tot)
    }

    private static func firstMatchingLyrics(in tags: [String: String]) -> String? {
        let preferredKeys = ["lyrics", "lyrics-eng", "lyrics-xxx", "unsyncedlyrics", "©lyr"]
        for key in preferredKeys {
            if let val = tags[key], !val.isEmpty {
                return val
            }
        }
        for (key, val) in tags where key.hasPrefix("lyrics") && !val.isEmpty {
            return val
        }
        return nil
    }
}
