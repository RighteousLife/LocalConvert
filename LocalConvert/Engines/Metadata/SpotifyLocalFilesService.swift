import Foundation
import os.log

// MARK: - Spotify Local Files Models

enum SpotifyCompatibilityLevel: String, Codable, Sendable, Equatable {
    case ready = "Spotify Ready"
    case warnings = "Minor Issues"
    case incompatible = "Incompatible Format"
}

enum SpotifyIssueSeverity: String, Codable, Sendable, Equatable {
    case warning
    case error
}

struct SpotifyCompatibilityIssue: Identifiable, Equatable, Sendable {
    let id: String
    let severity: SpotifyIssueSeverity
    let message: String
}

struct SpotifyCompatibilityReport: Equatable, Sendable {
    let url: URL
    let level: SpotifyCompatibilityLevel
    let issues: [SpotifyCompatibilityIssue]
    let canUseLosslessFastPath: Bool
    let technicalInfo: AudioTechnicalInfo
}

enum SpotifyTargetFormat: String, CaseIterable, Identifiable, Codable, Sendable {
    case mp3_320 = "MP3 320 kbps (Recommended)"
    case m4a_aac_256 = "M4A AAC 256 kbps"

    var id: String { rawValue }

    var fileExtension: String {
        switch self {
        case .mp3_320: return "mp3"
        case .m4a_aac_256: return "m4a"
        }
    }
}

enum SpotifyOutputMode: String, CaseIterable, Identifiable, Codable, Sendable {
    case saveAsCopy = "Save as New Copy"
    case overwriteOriginal = "Overwrite / Replace Original"

    var id: String { rawValue }
}

struct SpotifyOptimizeResult: Equatable, Sendable {
    let sourceURL: URL
    let outputURL: URL
    let usedFastPath: Bool
    let trashedOriginal: Bool
    let reportAfter: SpotifyCompatibilityReport
}

// MARK: - Spotify Local Files Evaluator & 1-Click Optimizer

enum SpotifyLocalFilesService {
    private static let logger = Logger(subsystem: "com.localconvert.app", category: "SpotifyLocalFilesService")

    static func evaluate(
        url: URL,
        tags: AudioTagRecord? = nil,
        techInfo: AudioTechnicalInfo? = nil
    ) async throws -> SpotifyCompatibilityReport {
        let info: AudioTechnicalInfo
        if let provided = techInfo {
            info = provided
        } else {
            info = try await AudioTechnicalInspector.shared.inspect(url: url, includeArtwork: true)
        }

        let resolvedTags: AudioTagRecord
        if let providedTags = tags {
            resolvedTags = providedTags
        } else {
            resolvedTags = (try? await AudioTagMetadataService.readTags(from: url)) ?? AudioTagRecord()
        }

        let ext = url.pathExtension.lowercased()
        let codec = info.codecName.lowercased()
        var issues: [SpotifyCompatibilityIssue] = []

        // 1. Container & Codec Check (Mac + iPhone Spotify Local Files Sync)
        let isMP3 = (ext == "mp3" && codec == "mp3")
        let isM4AAAC = ((ext == "m4a" || ext == "mp4") && codec == "aac" && !info.hasVideoStream)
        let isCompatibleCodec = isMP3 || isM4AAAC

        if !isCompatibleCodec {
            let formatLabel = info.containerFormat
            issues.append(SpotifyCompatibilityIssue(
                id: "codec.incompatible",
                severity: .error,
                message: String(localized: "\(formatLabel) is not reliably supported by Spotify Local Files across Mac & iPhone. Convert to MP3 320 kbps or M4A AAC.")
            ))
        }

        // 2. MP3 ID3v2.3 Check
        if isMP3 && info.tagStandard != .id3v23 {
            issues.append(SpotifyCompatibilityIssue(
                id: "tag.id3version",
                severity: .warning,
                message: String(localized: "MP3 uses \(info.tagStandard.rawValue) tags instead of ID3v2.3 (Spotify requires ID3v2.3 for reliable cover art & Unicode display).")
            ))
        }

        // 3. Artwork Check (CMYK, Progressive JPEG, non-JPEG, >1000×1000, >500 KB)
        if let artInfo = resolvedTags.artwork?.info ?? info.artworkInfo {
            if artInfo.isCMYK {
                issues.append(SpotifyCompatibilityIssue(
                    id: "artwork.cmyk",
                    severity: .warning,
                    message: String(localized: "Cover art uses CMYK color space (convert to sRGB JPEG for Spotify).")
                ))
            }
            if artInfo.isProgressiveJPEG {
                issues.append(SpotifyCompatibilityIssue(
                    id: "artwork.progressive",
                    severity: .warning,
                    message: String(localized: "Cover art is a Progressive JPEG (Spotify prefers Baseline JPEG).")
                ))
            }
            if artInfo.format != "JPEG" {
                issues.append(SpotifyCompatibilityIssue(
                    id: "artwork.format",
                    severity: .warning,
                    message: String(localized: "Cover art is \(artInfo.format) instead of Baseline JPEG.")
                ))
            }
            if artInfo.width > 1000 || artInfo.height > 1000 {
                issues.append(SpotifyCompatibilityIssue(
                    id: "artwork.dimensions",
                    severity: .warning,
                    message: String(localized: "Cover art is \(artInfo.formattedDimensions) (recommended ≤ 1000×1000).")
                ))
            }
            if artInfo.byteSize > 500_000 {
                issues.append(SpotifyCompatibilityIssue(
                    id: "artwork.size",
                    severity: .warning,
                    message: String(localized: "Cover art is \(artInfo.formattedByteSize) (recommended < 500 KB).")
                ))
            }
        }

        // 4. Core Tags Check
        var missingFields: [String] = []
        if resolvedTags.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { missingFields.append("Title") }
        if resolvedTags.artist.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { missingFields.append("Artist") }
        if resolvedTags.album.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { missingFields.append("Album") }
        if resolvedTags.albumArtist.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { missingFields.append("Album Artist") }
        if !missingFields.isEmpty {
            issues.append(SpotifyCompatibilityIssue(
                id: "tags.missingCore",
                severity: .warning,
                message: String(localized: "Missing core Spotify tags: \(missingFields.joined(separator: ", ")).")
            ))
        }

        let level: SpotifyCompatibilityLevel
        if issues.contains(where: { $0.severity == .error }) {
            level = .incompatible
        } else if !issues.isEmpty {
            level = .warnings
        } else {
            level = .ready
        }

        return SpotifyCompatibilityReport(
            url: url,
            level: level,
            issues: issues,
            canUseLosslessFastPath: isCompatibleCodec,
            technicalInfo: info
        )
    }

    /// 1-Click "Make Spotify-Ready" with smart `-c:a copy` fast path and atomic safe commit.
    static func makeSpotifyReady(
        url: URL,
        tags: AudioTagRecord? = nil,
        targetFormat: SpotifyTargetFormat = .mp3_320,
        outputMode: SpotifyOutputMode = .saveAsCopy,
        outputDirectory: URL? = nil,
        preserveFileMetadata: Bool = true,
        trashHandler: @escaping @Sendable (URL) throws -> Void = AudioSafeFileCommit.defaultTrashHandler
    ) async throws -> SpotifyOptimizeResult {
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw MetadataError.fileNotFound(url)
        }

        let provider = BundledFFmpegProvider(fallbackToSystem: BundledBinarySecurityPolicy.allowsSystemFallback)
        guard let ffmpegPath = await provider.findFFmpegPath() else {
            throw ConversionError.engineNotAvailable("Bundled FFmpeg is required for Spotify Local Files optimization.")
        }

        let info = try await AudioTechnicalInspector.shared.inspect(url: url, includeArtwork: true, bypassCache: true)
        var effectiveTags: AudioTagRecord
        if let provided = tags {
            effectiveTags = provided
        } else {
            effectiveTags = (try? await AudioTagMetadataService.readTags(from: url)) ?? AudioTagRecord()
        }

        // Optimize artwork to Baseline sRGB JPEG <= 1000x1000 < 350 KB if artwork exists
        if let currentArt = effectiveTags.artwork {
            let needsArtOptimize = currentArt.info.format != "JPEG"
                || currentArt.info.isCMYK
                || currentArt.info.isProgressiveJPEG
                || currentArt.info.width > 1000
                || currentArt.info.height > 1000
                || currentArt.info.byteSize > 350_000
            if needsArtOptimize {
                effectiveTags.artwork = try AudioArtworkHelper.optimizeForSpotify(data: currentArt.data)
            }
        }

        let sourceExt = url.pathExtension.lowercased()
        let codec = info.codecName.lowercased()
        let targetExt = targetFormat.fileExtension

        // Determine if lossless `-c:a copy` fast path applies
        let canFastPath: Bool = {
            if targetFormat == .mp3_320 && sourceExt == "mp3" && codec == "mp3" && !info.hasVideoStream {
                return true
            }
            if targetFormat == .m4a_aac_256 && (sourceExt == "m4a" || sourceExt == "mp4") && codec == "aac" && !info.hasVideoStream {
                return true
            }
            return false
        }()

        let workDir = outputDirectory ?? url.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: workDir, withIntermediateDirectories: true)
        let tempOut = workDir.appendingPathComponent(".localconvert_spotify_\(UUID().uuidString).\(targetExt)")
        var tempArtworkURL: URL? = nil

        defer {
            if FileManager.default.fileExists(atPath: tempOut.path) {
                try? FileManager.default.removeItem(at: tempOut)
            }
            if let artURL = tempArtworkURL {
                try? FileManager.default.removeItem(at: artURL)
            }
        }

        var args = ["-y", "-hide_banner", "-v", "error", "-i", url.path]

        var hasArtworkInput = false
        if let art = effectiveTags.artwork {
            let artURL = workDir.appendingPathComponent(".localconvert_spart_\(UUID().uuidString).jpg")
            try art.data.write(to: artURL)
            tempArtworkURL = artURL
            args.append(contentsOf: ["-i", artURL.path])
            hasArtworkInput = true
        }

        args.append(contentsOf: ["-map_metadata", "0", "-map", "0:a:0"])
        if hasArtworkInput {
            args.append(contentsOf: ["-map", "1:v:0", "-c:v", "copy"])
        }

        if canFastPath {
            args.append(contentsOf: ["-c:a", "copy"])
        } else {
            switch targetFormat {
            case .mp3_320:
                args.append(contentsOf: [
                    "-c:a", "libmp3lame",
                    "-b:a", "320k",
                    "-ar", "44100",
                    "-ac", "2"
                ])
            case .m4a_aac_256:
                args.append(contentsOf: [
                    "-c:a", "aac_at",
                    "-b:a", "256k",
                    "-ar", "44100",
                    "-ac", "2"
                ])
            }
        }

        if targetExt == "mp3" {
            args.append(contentsOf: ["-id3v2_version", "3", "-write_id3v1", "1"])
            if hasArtworkInput {
                args.append(contentsOf: [
                    "-metadata:s:v", "title=Album cover",
                    "-metadata:s:v", "comment=Cover (front)"
                ])
            }
        } else {
            args.append(contentsOf: ["-movflags", "+faststart"])
            if hasArtworkInput {
                args.append(contentsOf: ["-disposition:v", "attached_pic"])
            }
        }

        args.append(contentsOf: AudioTagMetadataService.buildMetadataArguments(for: effectiveTags, extension: targetExt))
        args.append(tempOut.path)

        var proc = Process()
        proc.executableURL = URL(fileURLWithPath: ffmpegPath)
        proc.arguments = args
        var result = try await AsyncProcessRunner.run(proc, stdin: .nullDevice, timeout: 300)

        // Fallback from aac_at to native aac if AudioToolbox encoder fails on edge inputs
        if result.terminationStatus != 0 && !canFastPath && targetFormat == .m4a_aac_256 {
            try? FileManager.default.removeItem(at: tempOut)
            let fallbackArgs = args.map { $0 == "aac_at" ? "aac" : $0 }
            proc = Process()
            proc.executableURL = URL(fileURLWithPath: ffmpegPath)
            proc.arguments = fallbackArgs
            result = try await AsyncProcessRunner.run(proc, stdin: .nullDevice, timeout: 300)
        }

        guard result.terminationStatus == 0 else {
            let stderr = String(data: result.stderr, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines)
            throw MetadataError.writeFailure("Spotify optimization failed (exit \(result.terminationStatus)).", underlying: stderr)
        }

        let (finalURL, trashedOriginal) = try await AudioSafeFileCommit.commitVerifiedTempFile(
            tempURL: tempOut,
            sourceURL: url,
            targetExtension: targetExt,
            overwriteOriginal: outputMode == .overwriteOriginal,
            copySuffix: "_spotify",
            outputDirectory: outputDirectory,
            preserveFileMetadata: preserveFileMetadata,
            trashHandler: trashHandler
        )

        await AudioTechnicalInspector.shared.invalidate(url: url)
        await AudioTechnicalInspector.shared.invalidate(url: finalURL)

        let reportAfter = try await evaluate(url: finalURL, tags: effectiveTags)
        logger.info("Spotify-optimized \(url.lastPathComponent, privacy: .public) -> \(finalURL.lastPathComponent, privacy: .public) (fastPath=\(canFastPath))")

        return SpotifyOptimizeResult(
            sourceURL: url,
            outputURL: finalURL,
            usedFastPath: canFastPath,
            trashedOriginal: trashedOriginal,
            reportAfter: reportAfter
        )
    }
}
