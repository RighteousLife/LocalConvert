import Foundation

// MARK: - Deep Audio Technical Info Models

enum AudioDetectedBitrateMode: String, Codable, Sendable, Equatable {
    case cbr = "CBR"
    case vbr = "VBR"
    case lossless = "Lossless"
    case unknown = "Unknown"
}

enum AudioTagStandard: String, Codable, Sendable, Equatable {
    case id3v23 = "ID3v2.3"
    case id3v24 = "ID3v2.4"
    case id3v22 = "ID3v2.2"
    case id3v1 = "ID3v1"
    case mp4Atoms = "MP4 Atoms"
    case vorbisComment = "Vorbis Comment"
    case riffInfo = "RIFF INFO"
    case asf = "ASF"
    case none = "None"
}

struct AudioTechnicalInfo: Equatable, Sendable {
    let url: URL
    let fileSizeBytes: Int64
    let containerFormat: String
    let rawFormatName: String
    let codecName: String
    let codecLongName: String
    let bitrateKbps: Int?
    let bitrateMode: AudioDetectedBitrateMode
    let isLossySource: Bool
    let sampleRateHz: Int?
    let bitDepth: Int?
    let channels: Int?
    let channelLayout: String
    let durationSeconds: Double
    let tagStandard: AudioTagStandard
    let artworkInfo: AudioArtworkTechnicalInfo?
    let replayGainTrack: String?
    let replayGainAlbum: String?
    let lufs: Double?
    let hasVideoStream: Bool
    let videoCodecName: String?

    var formattedDuration: String {
        guard durationSeconds.isFinite, durationSeconds >= 0 else { return "00:00.00" }
        let totalCentiseconds = Int((durationSeconds * 100.0).rounded())
        let mins = totalCentiseconds / 6000
        let secs = (totalCentiseconds % 6000) / 100
        let cs = totalCentiseconds % 100
        return String(format: "%02d:%02d.%02d", mins, secs, cs)
    }

    var formattedFileSize: String {
        ByteCountFormatter.string(fromByteCount: fileSizeBytes, countStyle: .file)
    }

    var formattedSampleRate: String {
        guard let sr = sampleRateHz, sr > 0 else { return "—" }
        let khz = Double(sr) / 1000.0
        if sr % 1000 == 0 {
            return "\(sr / 1000) kHz"
        }
        return String(format: "%.1f kHz", khz)
    }

    var formattedBitrate: String {
        if let kbps = bitrateKbps, kbps > 0 {
            if bitrateMode == .lossless {
                return "\(kbps) kbps (Lossless)"
            } else if bitrateMode == .unknown {
                return "\(kbps) kbps"
            }
            return "\(kbps) kbps (\(bitrateMode.rawValue))"
        }
        return bitrateMode == .lossless ? "Lossless" : "—"
    }

    var formattedChannels: String {
        switch channels {
        case 1: return "Mono (1 ch)"
        case 2: return "Stereo (2 ch)"
        case let n? where n > 0:
            return channelLayout.isEmpty ? "\(n) ch" : "\(channelLayout) (\(n) ch)"
        default:
            return "—"
        }
    }
}

// MARK: - Async Cached Deep Audio Technical Inspector

actor AudioTechnicalInspector {
    static let shared = AudioTechnicalInspector()

    private struct CacheKey: Hashable {
        let path: String
        let fileSize: Int64
        let modifiedEpochMs: Int64
        let includeArtwork: Bool
    }

    private var cache: [CacheKey: AudioTechnicalInfo] = [:]

    func invalidate(url: URL) {
        let targetPath = url.standardizedFileURL.path
        cache = cache.filter { $0.key.path != targetPath }
    }

    func clearCache() {
        cache.removeAll()
    }

    func inspect(
        url: URL,
        includeArtwork: Bool = true,
        bypassCache: Bool = false
    ) async throws -> AudioTechnicalInfo {
        let stdURL = url.standardizedFileURL
        guard FileManager.default.fileExists(atPath: stdURL.path) else {
            throw MetadataError.fileNotFound(stdURL)
        }

        let attrs = (try? FileManager.default.attributesOfItem(atPath: stdURL.path)) ?? [:]
        let fileSize = (attrs[.size] as? NSNumber)?.int64Value ?? 0
        let modDate = (attrs[.modificationDate] as? Date) ?? Date(timeIntervalSince1970: 0)
        let modMs = Int64((modDate.timeIntervalSince1970 * 1000.0).rounded())

        let key = CacheKey(
            path: stdURL.path,
            fileSize: fileSize,
            modifiedEpochMs: modMs,
            includeArtwork: includeArtwork
        )

        if !bypassCache, let cached = cache[key] {
            return cached
        }

        let info = try await probeUncached(url: stdURL, fileSize: fileSize, includeArtwork: includeArtwork)
        cache[key] = info
        return info
    }

    private func probeUncached(
        url: URL,
        fileSize: Int64,
        includeArtwork: Bool
    ) async throws -> AudioTechnicalInfo {
        let provider = BundledFFmpegProvider(fallbackToSystem: BundledBinarySecurityPolicy.allowsSystemFallback)
        guard let ffprobePath = await provider.findFFprobePath() else {
            throw ConversionError.engineNotAvailable("Bundled ffprobe is required to inspect audio files.")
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
            throw MetadataError.readFailure("FFprobe could not inspect \(url.lastPathComponent).")
        }

        let formatDict = json["format"] as? [String: Any] ?? [:]
        let streams = json["streams"] as? [[String: Any]] ?? []
        let audioStream = streams.first { ($0["codec_type"] as? String) == "audio" }
        let realVideoStream = streams.first {
            ($0["codec_type"] as? String) == "video"
                && ((($0["disposition"] as? [String: Any])?["attached_pic"] as? Int) ?? 0) == 0
        }
        let hasAttachedPic = streams.contains {
            (($0["disposition"] as? [String: Any])?["attached_pic"] as? Int) == 1
        }

        let rawFormatName = (formatDict["format_name"] as? String) ?? url.pathExtension.lowercased()
        let codecName = (audioStream?["codec_name"] as? String)?.lowercased() ?? "unknown"
        let codecLongName = (audioStream?["codec_long_name"] as? String) ?? codecName.uppercased()
        let durationSeconds = Double(formatDict["duration"] as? String ?? "")
            ?? Double(audioStream?["duration"] as? String ?? "")
            ?? 0.0

        let sampleRateHz = Int(audioStream?["sample_rate"] as? String ?? "")
        let channels = audioStream?["channels"] as? Int
        let channelLayout = (audioStream?["channel_layout"] as? String) ?? ""

        let rawBitDepth: Int? = {
            if let b = audioStream?["bits_per_raw_sample"] as? String, let v = Int(b), v > 0 { return v }
            if let b = audioStream?["bits_per_sample"] as? Int, b > 0 { return b }
            if let sf = audioStream?["sample_fmt"] as? String {
                if sf.contains("s32") || sf.contains("flt") { return 24 }
                if sf.contains("s16") { return 16 }
            }
            return nil
        }()

        let streamBitrateBps = Int(audioStream?["bit_rate"] as? String ?? "")
        let formatBitrateBps = Int(formatDict["bit_rate"] as? String ?? "")
        let effectiveBps = streamBitrateBps ?? formatBitrateBps
        let bitrateKbps = effectiveBps.map { max(1, ($0 + 500) / 1000) }

        let losslessCodecs: Set<String> = [
            "flac", "alac", "wavpack", "ape", "tta", "tak"
        ]
        let isPCM = codecName.hasPrefix("pcm_")
        let isLossless = isPCM || losslessCodecs.contains(codecName)
        let isLossySource = !isLossless

        let bitrateMode = Self.detectBitrateMode(
            url: url,
            codecName: codecName,
            isLossless: isLossless,
            bitrateKbps: bitrateKbps
        )

        // Merge tags for ReplayGain / LUFS & tag presence detection
        var mergedTags: [String: String] = [:]
        if let fTags = formatDict["tags"] as? [String: Any] {
            for (k, v) in fTags {
                if let s = v as? String { mergedTags[k.lowercased()] = s }
            }
        }
        if let sTags = audioStream?["tags"] as? [String: Any] {
            for (k, v) in sTags {
                if let s = v as? String, mergedTags[k.lowercased()] == nil { mergedTags[k.lowercased()] = s }
            }
        }

        let tagStandard = Self.detectTagStandard(
            url: url,
            rawFormatName: rawFormatName,
            hasAnyTags: !mergedTags.isEmpty
        )

        let containerFormat = Self.displayContainerName(
            extension: url.pathExtension.lowercased(),
            rawFormatName: rawFormatName,
            codecName: codecName
        )

        let replayGainTrack = mergedTags["replaygain_track_gain"] ?? mergedTags["r128_track_gain"]
        let replayGainAlbum = mergedTags["replaygain_album_gain"] ?? mergedTags["r128_album_gain"]
        let lufs: Double? = {
            if let raw = mergedTags["loudness_integrated"] ?? mergedTags["itunesnorm_lufs"] ?? mergedTags["lufs"] {
                let cleaned = raw.replacingOccurrences(of: "LUFS", with: "", options: .caseInsensitive)
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                return Double(cleaned)
            }
            return nil
        }()

        var artworkInfo: AudioArtworkTechnicalInfo? = nil
        if includeArtwork && hasAttachedPic, let ffmpegPath = await provider.findFFmpegPath() {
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
               !artRes.stdout.isEmpty {
                artworkInfo = AudioArtworkHelper.inspectArtwork(data: artRes.stdout)
            }
        }

        return AudioTechnicalInfo(
            url: url,
            fileSizeBytes: fileSize,
            containerFormat: containerFormat,
            rawFormatName: rawFormatName,
            codecName: codecName,
            codecLongName: codecLongName,
            bitrateKbps: bitrateKbps,
            bitrateMode: bitrateMode,
            isLossySource: isLossySource,
            sampleRateHz: sampleRateHz,
            bitDepth: rawBitDepth,
            channels: channels,
            channelLayout: channelLayout,
            durationSeconds: durationSeconds,
            tagStandard: tagStandard,
            artworkInfo: artworkInfo,
            replayGainTrack: replayGainTrack,
            replayGainAlbum: replayGainAlbum,
            lufs: lufs,
            hasVideoStream: realVideoStream != nil,
            videoCodecName: realVideoStream?["codec_name"] as? String
        )
    }

    // MARK: - Binary Inspection Helpers

    private static func detectTagStandard(
        url: URL,
        rawFormatName: String,
        hasAnyTags: Bool
    ) -> AudioTagStandard {
        let ext = url.pathExtension.lowercased()

        // Direct ID3 binary header inspection for MP3 (accurate v2.3 vs v2.4 vs v2.2 vs v1)
        if ext == "mp3" || rawFormatName.contains("mp3") {
            if let handle = try? FileHandle(forReadingFrom: url) {
                defer { try? handle.close() }
                if let header = try? handle.read(upToCount: 10), header.count >= 5,
                   header[0] == 0x49, header[1] == 0x44, header[2] == 0x33 { // "ID3"
                    switch header[3] {
                    case 3: return .id3v23
                    case 4: return .id3v24
                    case 2: return .id3v22
                    default: break
                    }
                }
                if let end = try? handle.seekToEnd(), end >= 128 {
                    try? handle.seek(toOffset: end - 128)
                    if let tail = try? handle.read(upToCount: 3), tail.count == 3,
                       tail[0] == 0x54, tail[1] == 0x41, tail[2] == 0x47 { // "TAG"
                        return .id3v1
                    }
                }
            }
            return .none
        }

        if ["m4a", "mp4", "m4b", "alac", "mov", "m4v"].contains(ext) || rawFormatName.contains("mp4") || rawFormatName.contains("m4a") {
            return .mp4Atoms
        }
        if ["flac", "ogg", "opus"].contains(ext) || rawFormatName.contains("flac") || rawFormatName.contains("ogg") {
            return .vorbisComment
        }
        if ext == "wav" || rawFormatName.contains("wav") {
            return hasAnyTags ? .riffInfo : .none
        }
        if ext == "aiff" || ext == "aif" || rawFormatName.contains("aiff") {
            return hasAnyTags ? .id3v23 : .none
        }
        if ext == "wma" || rawFormatName.contains("asf") {
            return .asf
        }
        return hasAnyTags ? .vorbisComment : .none
    }

    private static func detectBitrateMode(
        url: URL,
        codecName: String,
        isLossless: Bool,
        bitrateKbps: Int?
    ) -> AudioDetectedBitrateMode {
        if isLossless {
            return .lossless
        }
        if codecName == "opus" || codecName == "vorbis" {
            return .vbr
        }
        if codecName == "mp3", let handle = try? FileHandle(forReadingFrom: url) {
            defer { try? handle.close() }
            // Skip ID3v2 header if present and scan first 4 KB for Xing / VBRI (VBR) vs Info (CBR)
            var offset: UInt64 = 0
            if let head = try? handle.read(upToCount: 10), head.count == 10,
               head[0] == 0x49, head[1] == 0x44, head[2] == 0x33 {
                let sz = (Int(head[6] & 0x7F) << 21)
                    | (Int(head[7] & 0x7F) << 14)
                    | (Int(head[8] & 0x7F) << 7)
                    | Int(head[9] & 0x7F)
                offset = UInt64(10 + sz)
            }
            try? handle.seek(toOffset: offset)
            if let chunk = try? handle.read(upToCount: 4096) {
                if chunk.range(of: Data("Xing".utf8)) != nil || chunk.range(of: Data("VBRI".utf8)) != nil {
                    return .vbr
                }
                if chunk.range(of: Data("Info".utf8)) != nil {
                    return .cbr
                }
            }
            if let kbps = bitrateKbps, [64, 96, 128, 160, 192, 224, 256, 320].contains(kbps) {
                return .cbr
            }
            return .vbr
        }
        if codecName == "aac" {
            return .cbr
        }
        return .unknown
    }

    private static func displayContainerName(extension ext: String, rawFormatName: String, codecName: String) -> String {
        switch ext {
        case "mp3": return "MP3"
        case "flac": return "FLAC"
        case "wav": return "WAV"
        case "aiff", "aif": return "AIFF"
        case "ogg": return "OGG"
        case "opus": return "OPUS"
        case "wma": return "WMA"
        case "m4a", "m4b":
            return codecName == "alac" ? "M4A (ALAC)" : "M4A (AAC)"
        case "mp4": return "MP4"
        case "mov": return "MOV"
        case "mkv": return "MKV"
        case "m4v": return "M4V"
        default:
            return rawFormatName.uppercased()
        }
    }
}
