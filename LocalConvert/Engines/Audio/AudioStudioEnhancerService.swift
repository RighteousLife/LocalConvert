import Foundation
import os.log

// MARK: - Studio Audio Enhancer & Lossless Mastering Models

enum AudioStudioPreset: String, CaseIterable, Identifiable, Codable, Sendable {
    case musicStudioMaster = "Music Studio Master (Balanced)"
    case vocalVoiceStudio = "Vocal & Voice Recording Studio"
    case restoreClippedDull = "Restore Clipped / Dull Track"
    case loudnessMatchOnly = "Loudness Match Only (Transparent)"

    var id: String { rawValue }

    var subtitle: String {
        switch self {
        case .musicStudioMaster:
            return String(localized: "De-clip, gentle warmth & air EQ, subtle harmonic clarity, EBU R128 loudness, and true-peak limiter.")
        case .vocalVoiceStudio:
            return String(localized: "80 Hz rumble cut, FFT noise reduction, vocal presence EQ, gentle compression, and -16 LUFS broadcast loudness.")
        case .restoreClippedDull:
            return String(localized: "De-clip peak restoration, dynamic headroom recovery, clarity EQ, and -14 LUFS loudness mastering.")
        case .loudnessMatchOnly:
            return String(localized: "Pure EBU R128 loudness normalization with zero EQ or tonal coloration.")
        }
    }
}

enum AudioNoiseReductionStrength: String, CaseIterable, Identifiable, Codable, Sendable {
    case off = "Off"
    case light = "Light"
    case medium = "Medium"
    case strong = "Strong"

    var id: String { rawValue }

    var afftdnNRValue: Int? {
        switch self {
        case .off: return nil
        case .light: return 6
        case .medium: return 12
        case .strong: return 20
        }
    }
}

enum AudioLoudnessTarget: String, CaseIterable, Identifiable, Codable, Sendable {
    case spotify = "Spotify (-14 LUFS)"
    case appleMusic = "Apple Music (-16 LUFS)"
    case clubCD = "Club / CD (-11 LUFS)"
    case voicePodcast = "Voice / Podcast (-16 LUFS)"

    var id: String { rawValue }

    var integratedLUFS: Double {
        switch self {
        case .spotify: return -14.0
        case .appleMusic: return -16.0
        case .clubCD: return -11.0
        case .voicePodcast: return -16.0
        }
    }

    var truePeakDBTP: Double {
        switch self {
        case .voicePodcast: return -1.5
        default: return -1.0
        }
    }

    var loudnessRangeLU: Double {
        switch self {
        case .clubCD, .voicePodcast: return 9.0
        default: return 11.0
        }
    }
}

enum AudioMasteringFormat: String, CaseIterable, Identifiable, Codable, Sendable {
    case flac24 = "FLAC (24-bit Lossless)"
    case alac24 = "ALAC (24-bit Apple Lossless)"
    case wav24 = "WAV (24-bit PCM)"
    case aiff24 = "AIFF (24-bit PCM)"
    case mp3_320 = "MP3 320 kbps (ID3v2.3)"
    case m4a_aac_256 = "M4A AAC 256 kbps"
    case m4a_aac_320 = "M4A AAC 320 kbps"
    case opus_192 = "Opus 192 kbps"
    case keepOriginalContainer = "Keep Original Container"
    case keepVideoReplaceAudio = "Keep Video Stream + Enhanced Audio"

    var id: String { rawValue }

    var isLossless: Bool {
        switch self {
        case .flac24, .alac24, .wav24, .aiff24:
            return true
        default:
            return false
        }
    }

    func resolvedExtension(for sourceURL: URL) -> String {
        switch self {
        case .flac24: return "flac"
        case .alac24: return "m4a"
        case .wav24: return "wav"
        case .aiff24: return "aiff"
        case .mp3_320: return "mp3"
        case .m4a_aac_256, .m4a_aac_320: return "m4a"
        case .opus_192: return "opus"
        case .keepOriginalContainer, .keepVideoReplaceAudio:
            let ext = sourceURL.pathExtension.lowercased()
            return ext.isEmpty ? "flac" : ext
        }
    }
}

enum AudioSampleRateOption: String, CaseIterable, Identifiable, Codable, Sendable {
    case preserveOriginal = "Preserve Original"
    case hz44100 = "44.1 kHz"
    case hz48000 = "48 kHz"
    case hz96000 = "96 kHz"

    var id: String { rawValue }

    var sampleRateHz: Int? {
        switch self {
        case .preserveOriginal: return nil
        case .hz44100: return 44_100
        case .hz48000: return 48_000
        case .hz96000: return 96_000
        }
    }
}

struct AudioStudioEnhancerOptions: Equatable, Codable, Sendable {
    var preset: AudioStudioPreset = .musicStudioMaster
    var declipEnabled: Bool = true
    var noiseReduction: AudioNoiseReductionStrength = .off
    var harmonicClarityEnabled: Bool = true
    var loudnessTarget: AudioLoudnessTarget = .spotify
    var customTargetLUFS: Double? = nil
    var customTruePeakDBTP: Double? = nil
    var silenceTrim: AudioSilenceTrimOptions = AudioSilenceTrimOptions()
    var outputFormat: AudioMasteringFormat = .flac24
    var sampleRate: AudioSampleRateOption = .preserveOriginal
    var outputMode: SpotifyOutputMode = .saveAsCopy

    var effectiveTargetLUFS: Double {
        let raw = customTargetLUFS ?? loudnessTarget.integratedLUFS
        return min(-5.0, max(-36.0, raw))
    }

    var effectiveTruePeakDBTP: Double {
        let raw = customTruePeakDBTP ?? loudnessTarget.truePeakDBTP
        return min(0.0, max(-9.0, raw))
    }

    var effectiveLoudnessRangeLU: Double {
        loudnessTarget.loudnessRangeLU
    }

    static func defaults(for preset: AudioStudioPreset) -> AudioStudioEnhancerOptions {
        switch preset {
        case .musicStudioMaster:
            return AudioStudioEnhancerOptions(
                preset: .musicStudioMaster,
                declipEnabled: true,
                noiseReduction: .off,
                harmonicClarityEnabled: true,
                loudnessTarget: .spotify,
                outputFormat: .flac24,
                sampleRate: .preserveOriginal,
                outputMode: .saveAsCopy
            )
        case .vocalVoiceStudio:
            return AudioStudioEnhancerOptions(
                preset: .vocalVoiceStudio,
                declipEnabled: true,
                noiseReduction: .medium,
                harmonicClarityEnabled: false,
                loudnessTarget: .voicePodcast,
                outputFormat: .flac24,
                sampleRate: .preserveOriginal,
                outputMode: .saveAsCopy
            )
        case .restoreClippedDull:
            return AudioStudioEnhancerOptions(
                preset: .restoreClippedDull,
                declipEnabled: true,
                noiseReduction: .light,
                harmonicClarityEnabled: true,
                loudnessTarget: .spotify,
                outputFormat: .flac24,
                sampleRate: .preserveOriginal,
                outputMode: .saveAsCopy
            )
        case .loudnessMatchOnly:
            return AudioStudioEnhancerOptions(
                preset: .loudnessMatchOnly,
                declipEnabled: false,
                noiseReduction: .off,
                harmonicClarityEnabled: false,
                loudnessTarget: .spotify,
                outputFormat: .flac24,
                sampleRate: .preserveOriginal,
                outputMode: .saveAsCopy
            )
        }
    }
}

struct AudioLossyUpscaleAdvisory: Equatable, Sendable {
    let sourceFormat: String
    let targetFormat: String
    let message: String
}

struct AudioStudioEnhanceResult: Equatable, Sendable {
    let sourceURL: URL
    let outputURL: URL
    let beforeInfo: AudioTechnicalInfo
    let afterInfo: AudioTechnicalInfo
    let beforeLUFS: Double?
    let afterLUFS: Double?
    let advisory: AudioLossyUpscaleAdvisory?
    let trashedOriginal: Bool
    let filterChainUsed: String
    let twoPassLoudnormApplied: Bool
    let beforeMeasurement: AudioLoudnessMeasurement?
    let afterMeasurement: AudioLoudnessMeasurement?
    let silenceTrimAdvisory: String?

    init(
        sourceURL: URL,
        outputURL: URL,
        beforeInfo: AudioTechnicalInfo,
        afterInfo: AudioTechnicalInfo,
        beforeLUFS: Double?,
        afterLUFS: Double?,
        advisory: AudioLossyUpscaleAdvisory?,
        trashedOriginal: Bool,
        filterChainUsed: String,
        twoPassLoudnormApplied: Bool = false,
        beforeMeasurement: AudioLoudnessMeasurement? = nil,
        afterMeasurement: AudioLoudnessMeasurement? = nil,
        silenceTrimAdvisory: String? = nil
    ) {
        self.sourceURL = sourceURL
        self.outputURL = outputURL
        self.beforeInfo = beforeInfo
        self.afterInfo = afterInfo
        self.beforeLUFS = beforeLUFS
        self.afterLUFS = afterLUFS
        self.advisory = advisory
        self.trashedOriginal = trashedOriginal
        self.filterChainUsed = filterChainUsed
        self.twoPassLoudnormApplied = twoPassLoudnormApplied
        self.beforeMeasurement = beforeMeasurement
        self.afterMeasurement = afterMeasurement
        self.silenceTrimAdvisory = silenceTrimAdvisory
    }
}

// MARK: - Studio Audio Enhancer & Lossless Mastering Engine

enum AudioStudioEnhancerService {
    private static let logger = Logger(subsystem: "com.localconvert.app", category: "AudioStudioEnhancerService")

    static let supportedVideoExtensions: Set<String> = ["mp4", "mov", "mkv", "m4v"]

    static var supportedInputExtensions: Set<String> {
        AudioTagMetadataService.supportedExtensions.union(supportedVideoExtensions)
    }

    static func isSupportedInput(_ url: URL) -> Bool {
        supportedInputExtensions.contains(url.pathExtension.lowercased())
    }

    static func isVideoInput(_ url: URL) -> Bool {
        supportedVideoExtensions.contains(url.pathExtension.lowercased())
    }

    /// Honest audio engineering advisory: never claim transcoding lossy audio to FLAC/ALAC/WAV recovers discarded bits.
    static func evaluateLossyUpscaleAdvisory(
        sourceInfo: AudioTechnicalInfo,
        targetFormat: AudioMasteringFormat
    ) -> AudioLossyUpscaleAdvisory? {
        guard sourceInfo.isLossySource && targetFormat.isLossless else {
            return nil
        }
        let msg = String(localized: "Source is a lossy \(sourceInfo.containerFormat) file. Exporting to \(targetFormat.rawValue) preserves your DSP mastering without further generation loss, but cannot recover audio frequencies already discarded during original lossy compression.")
        return AudioLossyUpscaleAdvisory(
            sourceFormat: sourceInfo.containerFormat,
            targetFormat: targetFormat.rawValue,
            message: msg
        )
    }

    // MARK: - Bundled FFmpeg Filter Capability Cache

    private actor FilterCapabilityCache {
        static let shared = FilterCapabilityCache()
        private var availableFilters: Set<String>? = nil

        func filters(ffmpegPath: String) async -> Set<String> {
            if let cached = availableFilters {
                return cached
            }
            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: ffmpegPath)
            proc.arguments = ["-hide_banner", "-filters"]
            guard let res = try? await AsyncProcessRunner.run(proc, stdin: .nullDevice, timeout: 15),
                  res.terminationStatus == 0,
                  let text = String(data: res.stdout, encoding: .utf8) else {
                // Safe conservative baseline verified on bundled FFmpeg 9.1
                let baseline: Set<String> = [
                    "adeclip", "afftdn", "aexciter", "acompressor", "alimiter",
                    "highpass", "equalizer", "treble", "bass", "loudnorm", "aresample"
                ]
                availableFilters = baseline
                return baseline
            }
            var parsed = Set<String>()
            for line in text.split(separator: "\n") {
                let cols = line.split(whereSeparator: { $0 == " " || $0 == "\t" })
                if cols.count >= 2 {
                    parsed.insert(String(cols[1]))
                }
            }
            availableFilters = parsed
            return parsed
        }
    }

    // MARK: - Filter Graph Builder

    /// Builds all pre-loudnorm DSP stages (silence trim + de-clip + denoise + EQ + exciter + dynamics)
    /// so Pass 1 EBU R128 measurement analyzes the exact pre-loudnorm filtered signal.
    static func buildPreLoudnormStages(
        options: AudioStudioEnhancerOptions,
        availableFilters: Set<String>,
        silenceTrimPlan: AudioSilenceTrimPlan? = nil
    ) -> [String] {
        var stages: [String] = []

        // 1. Silence trimming (deterministic onset-safe atrim for edge modes; safe guard for all-silent)
        if options.silenceTrim.enabled {
            if let plan = silenceTrimPlan {
                if !plan.isAllSilent {
                    if options.silenceTrim.scope == .all {
                        let thresh = String(format: "%.1fdB", options.silenceTrim.clampedThresholdDB)
                        let minDur = String(format: "%.2f", options.silenceTrim.clampedMinDurationSeconds)
                        stages.append("silenceremove=start_periods=1:start_duration=0.02:start_threshold=\(thresh):stop_periods=-1:stop_duration=\(minDur):stop_threshold=\(thresh)")
                    } else if plan.hasEdgeTrim {
                        var trimParts: [String] = []
                        if let s = plan.trimStartSeconds, s > 0.001 {
                            trimParts.append(String(format: "start=%.4f", s))
                        }
                        if let e = plan.trimEndSeconds, e > 0.001 {
                            trimParts.append(String(format: "end=%.4f", e))
                        }
                        if !trimParts.isEmpty {
                            stages.append("atrim=\(trimParts.joined(separator: ":"))")
                            stages.append("asetpts=PTS-STARTPTS")
                        }
                    }
                }
            } else {
                // Static filter-graph preview fallback when called without pre-analyzed plan
                let thresh = String(format: "%.1fdB", options.silenceTrim.clampedThresholdDB)
                let minDur = String(format: "%.2f", options.silenceTrim.clampedMinDurationSeconds)
                switch options.silenceTrim.scope {
                case .all:
                    stages.append("silenceremove=start_periods=1:start_duration=0.02:start_threshold=\(thresh):stop_periods=-1:stop_duration=\(minDur):stop_threshold=\(thresh)")
                case .edgesOnly:
                    stages.append("silenceremove=start_periods=1:start_duration=0.02:start_threshold=\(thresh)")
                    stages.append("areverse")
                    stages.append("silenceremove=start_periods=1:start_duration=0.02:start_threshold=\(thresh)")
                    stages.append("areverse")
                case .leadingOnly:
                    stages.append("silenceremove=start_periods=1:start_duration=0.02:start_threshold=\(thresh)")
                case .trailingOnly:
                    stages.append("areverse")
                    stages.append("silenceremove=start_periods=1:start_duration=0.02:start_threshold=\(thresh)")
                    stages.append("areverse")
                }
            }
        }

        // 2. Preset DSP restoration & tonal stages (before EBU R128 loudnorm)
        switch options.preset {
        case .loudnessMatchOnly:
            break

        case .musicStudioMaster:
            if options.declipEnabled && availableFilters.contains("adeclip") {
                stages.append("adeclip")
            }
            if let nr = options.noiseReduction.afftdnNRValue, availableFilters.contains("afftdn") {
                stages.append("afftdn=nr=\(nr):nf=-30")
            }
            if availableFilters.contains("bass") {
                stages.append("bass=g=1.2:f=95:w=0.6")
            }
            if availableFilters.contains("equalizer") {
                stages.append("equalizer=f=3200:t=q:w=1.2:g=1.0")
            }
            if availableFilters.contains("treble") {
                stages.append("treble=g=1.4:f=10000:w=0.7")
            }
            if options.harmonicClarityEnabled {
                if availableFilters.contains("aexciter") {
                    stages.append("aexciter=level_in=1:level_out=1:amount=1.4:drive=2.0:blend=0:freq=7500:ceil=16000")
                } else if availableFilters.contains("treble") {
                    stages.append("treble=g=1.2:f=11000:w=0.8")
                }
            }

        case .vocalVoiceStudio:
            if availableFilters.contains("highpass") {
                stages.append("highpass=f=80")
            }
            if options.declipEnabled && availableFilters.contains("adeclip") {
                stages.append("adeclip")
            }
            if let nr = options.noiseReduction.afftdnNRValue, availableFilters.contains("afftdn") {
                stages.append("afftdn=nr=\(nr):nf=-30")
            }
            if availableFilters.contains("equalizer") {
                stages.append("equalizer=f=240:t=q:w=1.2:g=-1.5")
                stages.append("equalizer=f=3200:t=q:w=1.1:g=2.5")
            }
            if options.harmonicClarityEnabled && availableFilters.contains("treble") {
                stages.append("treble=g=1.0:f=9500:w=0.7")
            }
            if availableFilters.contains("acompressor") {
                stages.append("acompressor=threshold=-18dB:ratio=2.5:attack=10:release=120:makeup=1")
            }

        case .restoreClippedDull:
            if options.declipEnabled && availableFilters.contains("adeclip") {
                stages.append("adeclip")
            }
            if let nr = options.noiseReduction.afftdnNRValue, availableFilters.contains("afftdn") {
                stages.append("afftdn=nr=\(nr):nf=-30")
            }
            if availableFilters.contains("equalizer") {
                stages.append("equalizer=f=2800:t=q:w=1.0:g=2.0")
            }
            if availableFilters.contains("treble") {
                stages.append("treble=g=2.5:f=9000:w=0.7")
            }
            if options.harmonicClarityEnabled && availableFilters.contains("aexciter") {
                stages.append("aexciter=level_in=1:level_out=1:amount=1.8:drive=2.2:blend=0:freq=6500:ceil=16000")
            }
        }

        return stages
    }

    static func buildFilterChain(
        options: AudioStudioEnhancerOptions,
        availableFilters: Set<String>,
        twoPassMeasurement: AudioLoudnessMeasurement? = nil,
        silenceTrimPlan: AudioSilenceTrimPlan? = nil,
        restoreSampleRateHz: Int? = nil
    ) -> String {
        var stages = buildPreLoudnormStages(
            options: options,
            availableFilters: availableFilters,
            silenceTrimPlan: silenceTrimPlan
        )

        let targetI = options.effectiveTargetLUFS
        let targetTP = options.effectiveTruePeakDBTP
        let targetLRA = options.effectiveLoudnessRangeLU

        // Authoritative two-pass EBU R128 loudnorm when valid Pass 1 measurement is present
        let loudnormStage: String
        if let m = twoPassMeasurement,
           let mI = m.loudnormMeasuredInputI, mI.isFinite, mI > -70.0,
           let mTP = m.loudnormMeasuredInputTP, mTP.isFinite,
           let mLRA = m.loudnormMeasuredInputLRA, mLRA.isFinite,
           let mThresh = m.loudnormMeasuredInputThresh, mThresh.isFinite,
           let mOffset = m.loudnormTargetOffset, mOffset.isFinite {
            loudnormStage = String(
                format: "loudnorm=I=%.1f:TP=%.1f:LRA=%.1f:measured_I=%.2f:measured_TP=%.2f:measured_LRA=%.2f:measured_thresh=%.2f:offset=%.2f:linear=true:print_format=json",
                targetI, targetTP, targetLRA, mI, mTP, mLRA, mThresh, mOffset
            )
        } else {
            loudnormStage = String(
                format: "loudnorm=I=%.1f:TP=%.1f:LRA=%.1f:print_format=json",
                targetI, targetTP, targetLRA
            )
        }
        stages.append(loudnormStage)

        if options.preset != .loudnessMatchOnly && availableFilters.contains("alimiter") {
            let limiterLinear = min(0.99, max(0.25, pow(10.0, targetTP / 20.0)))
            let limiterParam = String(format: "%.4f", limiterLinear)
            stages.append("alimiter=limit=\(limiterParam):level=false:attack=3:release=50")
        }

        // Restore sample rate after loudnorm's internal 192 kHz oversampling
        if let targetSR = options.sampleRate.sampleRateHz ?? restoreSampleRateHz,
           targetSR > 0,
           availableFilters.contains("aresample") {
            stages.append("aresample=\(targetSR)")
        }

        return stages.joined(separator: ",")
    }

    // MARK: - Enhance / Master Execution

    static func enhance(
        url: URL,
        options: AudioStudioEnhancerOptions,
        outputDirectory: URL? = nil,
        preserveFileMetadata: Bool = true,
        measureLoudness: Bool = false,
        trashHandler: @escaping @Sendable (URL) throws -> Void = AudioSafeFileCommit.defaultTrashHandler
    ) async throws -> AudioStudioEnhanceResult {
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw MetadataError.fileNotFound(url)
        }

        let provider = BundledFFmpegProvider(fallbackToSystem: BundledBinarySecurityPolicy.allowsSystemFallback)
        guard let ffmpegPath = await provider.findFFmpegPath() else {
            throw ConversionError.engineNotAvailable("Bundled FFmpeg is required for Studio Audio Mastering.")
        }

        let beforeInfo = try await AudioTechnicalInspector.shared.inspect(url: url, includeArtwork: true, bypassCache: true)
        let sourceIsVideo = beforeInfo.hasVideoStream
        let keepVideoStream = sourceIsVideo && (options.outputFormat == .keepVideoReplaceAudio || options.outputFormat == .keepOriginalContainer)
        let sourceChannels = (beforeInfo.channels ?? 0) > 0 ? beforeInfo.channels : nil

        let availableFilters = await FilterCapabilityCache.shared.filters(ffmpegPath: ffmpegPath)

        // Step 1: Deterministic silence trim planning (with all-silent / no-silence protection)
        var silenceTrimPlan: AudioSilenceTrimPlan? = nil
        if options.silenceTrim.enabled && !keepVideoStream {
            let analysis = AudioAnalysisService(provider: provider)
            let intervals = (try? await analysis.detectSilence(
                url: url,
                noiseThresholdDB: options.silenceTrim.clampedThresholdDB,
                minDuration: options.silenceTrim.clampedMinDurationSeconds
            )) ?? []
            let durationSec = beforeInfo.durationSeconds
            silenceTrimPlan = AudioFilterGraphBuilder.computeEdgeTrimPlan(
                duration: durationSec,
                intervals: intervals,
                scope: options.silenceTrim.scope,
                minDuration: options.silenceTrim.clampedMinDurationSeconds
            )
        }

        // Step 2: Authoritative Pass 1 EBU R128 measurement on exact pre-loudnorm filtered signal
        let preStages = buildPreLoudnormStages(
            options: options,
            availableFilters: availableFilters,
            silenceTrimPlan: silenceTrimPlan
        )
        let pass1Measurement = try? await measurePreLoudnormPass1(
            url: url,
            preStages: preStages,
            options: options,
            preserveChannels: sourceChannels,
            ffmpegPath: ffmpegPath
        )
        let hasValidTwoPass: Bool = {
            guard let m = pass1Measurement,
                  let mI = m.loudnormMeasuredInputI, mI.isFinite, mI > -70.0,
                  let mTP = m.loudnormMeasuredInputTP, mTP.isFinite,
                  let mLRA = m.loudnormMeasuredInputLRA, mLRA.isFinite,
                  let mThresh = m.loudnormMeasuredInputThresh, mThresh.isFinite,
                  let mOffset = m.loudnormTargetOffset, mOffset.isFinite else {
                return false
            }
            return true
        }()

        let beforeLUFS: Double?
        if let pass1I = pass1Measurement?.integratedLUFS {
            beforeLUFS = pass1I
        } else if measureLoudness {
            beforeLUFS = try? await measureIntegratedLUFS(url: url, ffmpegPath: ffmpegPath)
        } else {
            beforeLUFS = nil
        }
        let resolvedSampleRate = options.sampleRate.sampleRateHz ?? beforeInfo.sampleRateHz
        let filterChain = buildFilterChain(
            options: options,
            availableFilters: availableFilters,
            twoPassMeasurement: hasValidTwoPass ? pass1Measurement : nil,
            silenceTrimPlan: silenceTrimPlan,
            restoreSampleRateHz: resolvedSampleRate
        )

        let targetExt = keepVideoStream
            ? (url.pathExtension.lowercased().isEmpty ? "mp4" : url.pathExtension.lowercased())
            : options.outputFormat.resolvedExtension(for: url)

        let advisory = evaluateLossyUpscaleAdvisory(sourceInfo: beforeInfo, targetFormat: options.outputFormat)

        // Read existing tags & artwork for audio-to-audio outputs so cover art & rich metadata persist cleanly
        let existingTags: AudioTagRecord? = keepVideoStream ? nil : (try? await AudioTagMetadataService.readTags(from: url))

        let workDir = outputDirectory ?? url.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: workDir, withIntermediateDirectories: true)
        let tempOut = workDir.appendingPathComponent(".localconvert_master_\(UUID().uuidString).\(targetExt)")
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
        let targetSupportsArtwork = !keepVideoStream && ["mp3", "m4a", "mp4", "m4b", "flac"].contains(targetExt)
        if targetSupportsArtwork, let artwork = existingTags?.artwork {
            let (validatedData, artExt) = try AudioMetadataProvider.validateAndNormalizeArtwork(artwork.data)
            let artURL = workDir.appendingPathComponent(".localconvert_mart_\(UUID().uuidString).\(artExt)")
            try validatedData.write(to: artURL)
            tempArtworkURL = artURL
            args.append(contentsOf: ["-i", artURL.path])
            hasArtworkInput = true
        }

        args.append(contentsOf: ["-map_metadata", "0"])

        if keepVideoStream {
            args.append(contentsOf: ["-map", "0:v:0", "-c:v", "copy", "-map", "0:a:0"])
        } else {
            args.append(contentsOf: ["-map", "0:a:0"])
            if hasArtworkInput {
                args.append(contentsOf: ["-map", "1:v:0", "-c:v", "copy"])
            }
        }

        args.append(contentsOf: ["-af", filterChain])

        // Preserve mono / stereo channel layout explicitly (no unintended downmix/upmix)
        if let ch = sourceChannels {
            args.append(contentsOf: ["-ac", "\(ch)"])
        }

        // Output codec & sample rate arguments
        let codecArgs = buildOutputCodecArguments(
            format: options.outputFormat,
            targetExt: targetExt,
            keepVideoStream: keepVideoStream,
            sampleRateHz: resolvedSampleRate
        )
        args.append(contentsOf: codecArgs)

        if targetExt == "mp3" {
            args.append(contentsOf: ["-id3v2_version", "3", "-write_id3v1", "1"])
            if hasArtworkInput {
                args.append(contentsOf: [
                    "-metadata:s:v", "title=Album cover",
                    "-metadata:s:v", "comment=Cover (front)"
                ])
            }
        } else if ["m4a", "mp4", "mov", "m4v"].contains(targetExt) {
            args.append(contentsOf: ["-movflags", "+faststart"])
            if hasArtworkInput {
                args.append(contentsOf: ["-disposition:v", "attached_pic"])
            }
        } else if targetExt == "flac" && hasArtworkInput {
            args.append(contentsOf: [
                "-disposition:v", "attached_pic",
                "-metadata:s:v", "title=Album cover"
            ])
        }

        if let existingTags, !keepVideoStream {
            args.append(contentsOf: AudioTagMetadataService.buildMetadataArguments(for: existingTags, extension: targetExt))
        }

        args.append(tempOut.path)

        var proc = Process()
        proc.executableURL = URL(fileURLWithPath: ffmpegPath)
        proc.arguments = args
        var res = try await AsyncProcessRunner.run(proc, stdin: .nullDevice, timeout: 600)

        // Graceful fallback if AudioToolbox aac_at fails on unusual channel/rate inputs
        if res.terminationStatus != 0 && args.contains("aac_at") {
            try? FileManager.default.removeItem(at: tempOut)
            let fallbackArgs = args.map { $0 == "aac_at" ? "aac" : $0 }
            proc = Process()
            proc.executableURL = URL(fileURLWithPath: ffmpegPath)
            proc.arguments = fallbackArgs
            res = try await AsyncProcessRunner.run(proc, stdin: .nullDevice, timeout: 600)
        }

        guard res.terminationStatus == 0 else {
            let stderr = String(data: res.stderr, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines)
            throw MetadataError.writeFailure("Studio mastering FFmpeg pass failed (exit \(res.terminationStatus)).", underlying: stderr)
        }

        let (finalURL, trashedOriginal) = try await AudioSafeFileCommit.commitVerifiedTempFile(
            tempURL: tempOut,
            sourceURL: url,
            targetExtension: targetExt,
            overwriteOriginal: options.outputMode == .overwriteOriginal,
            copySuffix: "_mastered",
            outputDirectory: outputDirectory,
            preserveFileMetadata: preserveFileMetadata,
            requireVideoStream: keepVideoStream,
            trashHandler: trashHandler
        )

        await AudioTechnicalInspector.shared.invalidate(url: url)
        await AudioTechnicalInspector.shared.invalidate(url: finalURL)

        let afterInfo = try await AudioTechnicalInspector.shared.inspect(url: finalURL, includeArtwork: true, bypassCache: true)
        let afterMeasurement: AudioLoudnessMeasurement? = measureLoudness
            ? (try? await AudioAnalysisService(provider: provider).measureLoudness(
                url: finalURL,
                targetLUFS: options.effectiveTargetLUFS,
                targetTruePeakDB: options.effectiveTruePeakDBTP,
                includeTwoPassLoudnorm: false
            ))
            : nil
        let afterLUFS = afterMeasurement?.integratedLUFS

        logger.info("Mastered \(url.lastPathComponent, privacy: .public) -> \(finalURL.lastPathComponent, privacy: .public) [\(options.preset.rawValue, privacy: .public), twoPass=\(hasValidTwoPass)]")

        return AudioStudioEnhanceResult(
            sourceURL: url,
            outputURL: finalURL,
            beforeInfo: beforeInfo,
            afterInfo: afterInfo,
            beforeLUFS: beforeLUFS,
            afterLUFS: afterLUFS,
            advisory: advisory,
            trashedOriginal: trashedOriginal,
            filterChainUsed: filterChain,
            twoPassLoudnormApplied: hasValidTwoPass,
            beforeMeasurement: pass1Measurement,
            afterMeasurement: afterMeasurement,
            silenceTrimAdvisory: silenceTrimPlan?.advisory
        )
    }

    // MARK: - Helpers

    /// Pass 1 EBU R128 analysis on the exact pre-loudnorm filtered audio stream.
    static func measurePreLoudnormPass1(
        url: URL,
        preStages: [String],
        options: AudioStudioEnhancerOptions,
        preserveChannels: Int?,
        ffmpegPath: String
    ) async throws -> AudioLoudnessMeasurement {
        let loudnormMeasure = String(
            format: "loudnorm=I=%.1f:TP=%.1f:LRA=%.1f:print_format=json",
            options.effectiveTargetLUFS,
            options.effectiveTruePeakDBTP,
            options.effectiveLoudnessRangeLU
        )
        let fullFilter = (preStages + [loudnormMeasure]).joined(separator: ",")

        var args = ["-hide_banner", "-nostats", "-i", url.path, "-vn", "-af", fullFilter]
        if let ch = preserveChannels, ch > 0 {
            args.append(contentsOf: ["-ac", "\(ch)"])
        }
        args.append(contentsOf: ["-f", "null", "-"])

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: ffmpegPath)
        proc.arguments = args
        let out = try await AsyncProcessRunner.run(proc, stdin: .nullDevice, timeout: 120)
        let stderr = String(data: out.stderr, encoding: .utf8) ?? ""
        return AudioAnalysisService.parseLoudnessMeasurement(from: stderr)
    }

    /// Renders a non-destructive processed WAV copy for A/B preview comparison inside a caller-managed temp directory.
    static func renderABPreviewCopy(
        url: URL,
        options: AudioStudioEnhancerOptions,
        tempDirectory: URL
    ) async throws -> AudioStudioEnhanceResult {
        var previewOptions = options
        previewOptions.outputFormat = .wav24
        previewOptions.outputMode = .saveAsCopy
        return try await enhance(
            url: url,
            options: previewOptions,
            outputDirectory: tempDirectory,
            preserveFileMetadata: false,
            measureLoudness: true
        )
    }

    static func measureIntegratedLUFS(url: URL, ffmpegPath: String? = nil) async throws -> Double? {
        let resolvedPath: String
        if let ffmpegPath {
            resolvedPath = ffmpegPath
        } else {
            let provider = BundledFFmpegProvider(fallbackToSystem: BundledBinarySecurityPolicy.allowsSystemFallback)
            guard let found = await provider.findFFmpegPath() else { return nil }
            resolvedPath = found
        }

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: resolvedPath)
        proc.arguments = [
            "-hide_banner",
            "-i", url.path,
            "-af", "loudnorm=I=-14:TP=-1.0:LRA=11:print_format=json",
            "-f", "null", "-"
        ]
        let out = try await AsyncProcessRunner.run(proc, stdin: .nullDevice, timeout: 60)
        guard let stderr = String(data: out.stderr, encoding: .utf8),
              let start = stderr.range(of: "{", options: .backwards),
              let end = stderr.range(of: "}", options: .backwards),
              start.lowerBound < end.upperBound else {
            return nil
        }
        let jsonStr = String(stderr[start.lowerBound...end.lowerBound])
        guard let data = jsonStr.data(using: .utf8),
              let dict = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let inputI = dict["input_i"] as? String else {
            return nil
        }
        return Double(inputI)
    }

    private static func buildOutputCodecArguments(
        format: AudioMasteringFormat,
        targetExt: String,
        keepVideoStream: Bool,
        sampleRateHz: Int?
    ) -> [String] {
        var args: [String] = []

        if keepVideoStream {
            args.append(contentsOf: ["-c:a", "aac_at", "-b:a", "256k"])
            if let sr = sampleRateHz {
                args.append(contentsOf: ["-ar", "\(sr)"])
            }
            return args
        }

        switch format {
        case .flac24:
            args.append(contentsOf: ["-c:a", "flac", "-sample_fmt", "s32", "-compression_level", "8"])
        case .alac24:
            args.append(contentsOf: ["-c:a", "alac", "-sample_fmt", "s32p"])
        case .wav24:
            args.append(contentsOf: ["-c:a", "pcm_s24le"])
        case .aiff24:
            args.append(contentsOf: ["-c:a", "pcm_s24be"])
        case .mp3_320:
            args.append(contentsOf: ["-c:a", "libmp3lame", "-b:a", "320k"])
        case .m4a_aac_256:
            args.append(contentsOf: ["-c:a", "aac_at", "-b:a", "256k"])
        case .m4a_aac_320:
            args.append(contentsOf: ["-c:a", "aac_at", "-b:a", "320k"])
        case .opus_192:
            args.append(contentsOf: ["-c:a", "libopus", "-b:a", "192k"])
        case .keepOriginalContainer, .keepVideoReplaceAudio:
            switch targetExt {
            case "flac":
                args.append(contentsOf: ["-c:a", "flac", "-sample_fmt", "s32"])
            case "wav":
                args.append(contentsOf: ["-c:a", "pcm_s24le"])
            case "aiff", "aif":
                args.append(contentsOf: ["-c:a", "pcm_s24be"])
            case "mp3":
                args.append(contentsOf: ["-c:a", "libmp3lame", "-b:a", "320k"])
            case "opus":
                args.append(contentsOf: ["-c:a", "libopus", "-b:a", "192k"])
            default:
                args.append(contentsOf: ["-c:a", "aac_at", "-b:a", "256k"])
            }
        }

        if let sr = sampleRateHz, format != .opus_192 {
            args.append(contentsOf: ["-ar", "\(sr)"])
        } else if format == .opus_192 {
            args.append(contentsOf: ["-ar", "48000"])
        }

        return args
    }

    // MARK: - Batch LUFS & Silence Report Facade

    static func generateLoudnessSilenceReport(
        urls: [URL],
        options: AudioBatchReportOptions = AudioBatchReportOptions(),
        onProgress: (@Sendable (Int, Int, String) -> Void)? = nil
    ) async throws -> AudioBatchLoudnessSilenceReport {
        try await AudioLoudnessSilenceReportService.generateReport(
            urls: urls,
            options: options,
            onProgress: onProgress
        )
    }

    static func exportLoudnessSilenceReportPair(
        urls: [URL],
        baseOutputURL: URL,
        options: AudioBatchReportOptions = AudioBatchReportOptions(),
        onProgress: (@Sendable (Int, Int, String) -> Void)? = nil
    ) async throws -> AudioBatchReportExportResult {
        try await AudioLoudnessSilenceReportService.generateAndExportPairedReports(
            urls: urls,
            baseOutputURL: baseOutputURL,
            options: options,
            onProgress: onProgress
        )
    }
}
