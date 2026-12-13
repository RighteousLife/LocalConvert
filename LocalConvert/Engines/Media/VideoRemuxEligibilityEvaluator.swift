import Foundation

// MARK: - Instant Lossless Remux Eligibility Evaluator

struct VideoRemuxEligibilityResult: Equatable, Sendable {
    let isEligible: Bool
    let reason: String?
    let videoCodec: String?
    let audioCodecs: [String]
    let sourceFormat: FileFormat?
    let targetFormat: FileFormat?
}

enum VideoRemuxEligibilityEvaluator: Sendable {

    static let supportedTargetContainers: Set<FileFormat> = [.mp4, .mov, .mkv, .m4v]

    private static let nonRemuxableVideoCodecs: Set<String> = [
        "gif", "apng", "png", "mjpeg", "webp", "bmp", "tiff", "jxl"
    ]

    private static let transcodeForcingCustomOptionKeys: Set<String> = [
        "vcodec",
        "acodec",
        "pix_fmt",
        "profile:v",
        "vf",
        "af",
        "scale",
        "resize",
        "crf",
        "video_bitrate",
        "audio_bitrate_kbps",
        "audio_sample_rate",
        "audio_channels",
        "fps",
        "filters"
    ]

    /// Evaluates whether the source video's streams can be copied losslessly into `targetFormat`
    /// without re-encoding (`-c copy`).
    static func areCodecsCompatibleForContainer(
        inputInfo: MediaInfo,
        targetFormat: FileFormat
    ) -> Bool {
        guard targetFormat.category == .video else { return false }
        guard let videoCodec = inputInfo.primaryVideoStream?.codecName.lowercased(),
              !videoCodec.isEmpty else {
            return false
        }
        if nonRemuxableVideoCodecs.contains(videoCodec) {
            return false
        }

        let audioCodecs = inputInfo.audioStreams.map { $0.codecName.lowercased() }

        switch targetFormat {
        case .mp4, .m4v:
            let videoOK = ["h264", "avc1", "hevc", "h265"].contains(videoCodec)
            let audioOK = audioCodecs.allSatisfy { ["aac", "mp3", "alac", "opus"].contains($0) }
            return videoOK && audioOK

        case .mov:
            let videoOK = ["h264", "avc1", "hevc", "h265", "prores"].contains(videoCodec)
            let audioOK = audioCodecs.allSatisfy { ["aac", "mp3", "alac", "opus", "pcm_s16le", "pcm_s24le"].contains($0) }
            return videoOK && audioOK

        case .mkv:
            // Matroska natively supports virtually every real video and audio codec via stream copy
            return true

        case .webm:
            let videoOK = ["vp8", "vp9", "av1"].contains(videoCodec)
            let audioOK = audioCodecs.allSatisfy { $0 == "opus" || $0 == "vorbis" }
            return videoOK && audioOK

        default:
            return false
        }
    }

    /// Evaluates whether a conversion qualifies for Instant Lossless Remux (`MKV ↔ MP4 ↔ MOV ↔ M4V`).
    static func evaluate(
        sourceFormat: FileFormat?,
        targetFormat: FileFormat?,
        inputInfo: MediaInfo,
        options: ConversionOptions = .default
    ) -> VideoRemuxEligibilityResult {
        let videoCodec = inputInfo.primaryVideoStream?.codecName.lowercased()
        let audioCodecs = inputInfo.audioStreams.map { $0.codecName.lowercased() }

        func ineligible(_ reason: String) -> VideoRemuxEligibilityResult {
            VideoRemuxEligibilityResult(
                isEligible: false,
                reason: reason,
                videoCodec: videoCodec,
                audioCodecs: audioCodecs,
                sourceFormat: sourceFormat,
                targetFormat: targetFormat
            )
        }

        guard let sourceFormat, let targetFormat else {
            return ineligible("Missing source or target format")
        }
        guard sourceFormat.category == .video, targetFormat.category == .video else {
            return ineligible("Only video-to-video container conversions support instant remux")
        }
        guard sourceFormat != targetFormat else {
            return ineligible("Source and target containers are identical")
        }
        guard supportedTargetContainers.contains(targetFormat) else {
            return ineligible("Target container does not support instant lossless remux")
        }

        if let trim = options.videoTrim {
            if trim.mode != .streamCopy {
                return ineligible("Frame-accurate video trim requires re-encoding")
            }
        }

        if options.effectiveTargetFileSizeBytes != nil {
            return ineligible("Target file size requires re-encoding")
        }
        if let mediaQuality = options.mediaQuality, mediaQuality != .high {
            return ineligible("Custom video quality requires re-encoding")
        }
        if options.effectivePreset != nil {
            return ineligible("Active smart preset requires re-encoding")
        }
        for key in transcodeForcingCustomOptionKeys {
            if let value = options.customOptions[key],
               !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return ineligible("Custom encoding option '\(key)' requires re-encoding")
            }
        }

        guard areCodecsCompatibleForContainer(inputInfo: inputInfo, targetFormat: targetFormat) else {
            return ineligible("Source codecs are not natively compatible with \(targetFormat.displayName)")
        }

        return VideoRemuxEligibilityResult(
            isEligible: true,
            reason: nil,
            videoCodec: videoCodec,
            audioCodecs: audioCodecs,
            sourceFormat: sourceFormat,
            targetFormat: targetFormat
        )
    }

    /// Bounded in-memory cache of probed `MediaInfo` keyed by `(path, mtime, size)` so SwiftUI rows
    /// can show Instant Lossless Remux badges without repeated `ffprobe` launches or MainActor I/O.
    private actor ProbeCache {
        static let shared = ProbeCache()
        private struct CacheKey: Hashable {
            let path: String
            let fileSize: Int64
            let modTime: TimeInterval
        }
        private var entries: [CacheKey: MediaInfo] = [:]
        private var order: [CacheKey] = []
        private let maxEntries = 64

        func mediaInfo(for url: URL) async -> MediaInfo? {
            let stdURL = url.standardizedFileURL
            guard let attrs = try? FileManager.default.attributesOfItem(atPath: stdURL.path) else {
                return nil
            }
            let size = (attrs[.size] as? NSNumber)?.int64Value ?? 0
            let modTime = (attrs[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
            let key = CacheKey(path: stdURL.path, fileSize: size, modTime: modTime)

            if let cached = entries[key] {
                return cached
            }

            let provider = BundledFFmpegProvider(fallbackToSystem: BundledBinarySecurityPolicy.allowsSystemFallback)
            guard let probed = try? await provider.probe(url: stdURL) else {
                return nil
            }

            entries[key] = probed
            order.append(key)
            if order.count > maxEntries {
                let evicted = order.removeFirst()
                entries.removeValue(forKey: evicted)
            }
            return probed
        }
    }

    static func cachedProbe(for url: URL) async -> MediaInfo? {
        await ProbeCache.shared.mediaInfo(for: url)
    }
}
