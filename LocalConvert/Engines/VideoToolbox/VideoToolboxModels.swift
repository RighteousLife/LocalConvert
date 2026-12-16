import Foundation
import SwiftUI

// MARK: - Video Toolbox Section

enum VideoToolboxSection: String, CaseIterable, Identifiable, Hashable, Sendable {
    case compress = "Compress"
    case trim = "Trim Video"
    case merge = "Merge Clips"
    case gifWebP = "GIF & WebP"
    case audioTrack = "Audio Track"
    case frameCapture = "Frame Capture"
    case subtitles = "Auto-Subtitles"
    case jumpCut = "Jump-Cut Silence"
    case autoReframe = "Auto-Reframe"
    case split = "Split Video"
    case speed = "Speed Control"

    var id: String { rawValue }

    var localizedTitle: String {
        switch self {
        case .compress: return String(localized: "Compress")
        case .trim: return String(localized: "Trim Video")
        case .merge: return String(localized: "Merge Clips")
        case .gifWebP: return String(localized: "GIF & WebP")
        case .audioTrack: return String(localized: "Audio Track")
        case .frameCapture: return String(localized: "Frame Capture")
        case .subtitles: return String(localized: "Auto-Subtitles")
        case .jumpCut: return String(localized: "Jump-Cut Silence")
        case .autoReframe: return String(localized: "Auto-Reframe")
        case .split: return String(localized: "Split Video")
        case .speed: return String(localized: "Speed Control")
        }
    }

    var summary: String {
        switch self {
        case .compress:
            return "Compress video to a target MB size or quality using Apple Silicon hardware acceleration."
        case .trim:
            return "Trim video start and end timestamps with lossless stream copy or frame-accurate re-encoding."
        case .merge:
            return "Concatenate multiple video clips losslessly or normalize mismatched streams automatically."
        case .gifWebP:
            return "Create crisp palette-optimized animated GIFs or animated WebP loops from video clips."
        case .audioTrack:
            return "Extract audio tracks, strip sound losslessly, or mux replacement audio onto video."
        case .frameCapture:
            return "Extract exact-timecode still frames, timed bursts, or grid contact sheets."
        case .subtitles:
            return "Generate editable .srt / .vtt subtitles offline, soft-mux tracks, or burn subtitles into video."
        case .jumpCut:
            return "Detect silent gaps automatically and cut video and audio together in lockstep."
        case .autoReframe:
            return "Track faces or salient subjects with Apple Vision to reframe landscape clips into 9:16, 4:5, or 1:1."
        case .split:
            return "Split long videos into equal duration or target MB chunks"
        case .speed:
            return "Speed up timelapses or slow down clips (0.25x–4.0x)"
        }
    }

    var localizedSummary: String {
        String(localized: String.LocalizationValue(summary))
    }

    var iconName: String {
        switch self {
        case .compress: return "arrow.down.right.and.arrow.up.left"
        case .trim: return "timeline.selection"
        case .merge: return "film.stack"
        case .gifWebP: return "sparkles.rectangle.stack"
        case .audioTrack: return "waveform.badge.minus"
        case .frameCapture: return "camera.metering.center.weighted"
        case .subtitles: return "captions.bubble"
        case .jumpCut: return "scissors"
        case .autoReframe: return "crop.rotate"
        case .split: return "square.split.2x1"
        case .speed: return "gauge.with.dots.needle.67percent"
        }
    }

    var accessibilityIdentifier: String {
        switch self {
        case .compress: return "videoToolbox.section.compress"
        case .trim: return "videoToolbox.section.trim"
        case .merge: return "videoToolbox.section.merge"
        case .gifWebP: return "videoToolbox.section.gif_webp"
        case .audioTrack: return "videoToolbox.section.audio_track"
        case .frameCapture: return "videoToolbox.section.frame_capture"
        case .subtitles: return "videoToolbox.section.subtitles"
        case .jumpCut: return "videoToolbox.section.jump_cut"
        case .autoReframe: return "videoToolbox.section.auto_reframe"
        case .split: return "videoToolbox.section.split"
        case .speed: return "videoToolbox.section.speed"
        }
    }
}

// MARK: - Compression Models

enum VideoCompressCodec: String, CaseIterable, Identifiable, Hashable, Sendable {
    case hevcHardware = "HEVC (VideoToolbox)"
    case h264Hardware = "H.264 (VideoToolbox)"
    case av1 = "AV1 (SVT-AV1)"

    var id: String { rawValue }

    var localizedTitle: String {
        switch self {
        case .hevcHardware: return String(localized: "HEVC (VideoToolbox)")
        case .h264Hardware: return String(localized: "H.264 (VideoToolbox)")
        case .av1: return String(localized: "AV1 (SVT-AV1)")
        }
    }

    var requiredFFmpegEncoderNames: [String] {
        switch self {
        case .hevcHardware: return ["hevc_videotoolbox"]
        case .h264Hardware: return ["h264_videotoolbox"]
        case .av1: return ["libsvtav1", "libaom-av1"]
        }
    }
}

enum VideoCompressRateMode: String, CaseIterable, Identifiable, Hashable, Sendable {
    case targetSizeMB = "Target Size (MB)"
    case quality = "Quality"

    var id: String { rawValue }

    var localizedTitle: String {
        switch self {
        case .targetSizeMB: return String(localized: "Target Size (MB)")
        case .quality: return String(localized: "Quality")
        }
    }
}

enum VideoResolutionPreset: String, CaseIterable, Identifiable, Hashable, Sendable {
    case original = "Original"
    case p1080 = "1080p"
    case p720 = "720p"
    case p480 = "480p"

    var id: String { rawValue }

    var localizedTitle: String {
        switch self {
        case .original: return String(localized: "Original")
        case .p1080: return String(localized: "1080p")
        case .p720: return String(localized: "720p")
        case .p480: return String(localized: "480p")
        }
    }

    var maxHeight: Int? {
        switch self {
        case .original: return nil
        case .p1080: return 1080
        case .p720: return 720
        case .p480: return 480
        }
    }
}

struct VideoCompressRequest: Sendable, Equatable {
    let inputURL: URL
    let outputDirectory: URL
    let codec: VideoCompressCodec
    let rateMode: VideoCompressRateMode
    let targetSizeMB: Double
    let qualityPercent: Int
    let resolution: VideoResolutionPreset
    let audioBitrateKbps: Int
    let existingFileHandling: ExistingFileHandling
}

// MARK: - Merge Models

struct VideoMergeCompatibility: Sendable, Equatable {
    let isLosslessCompatible: Bool
    let summary: String
    let clipInfos: [MediaInfo]
}

struct VideoMergeRequest: Sendable, Equatable {
    let clipURLs: [URL]
    let outputDirectory: URL
    let outputBaseName: String
    let normalizeIfMismatched: Bool
    let existingFileHandling: ExistingFileHandling
}

// MARK: - GIF & Animated WebP Models

enum VideoAnimationFormat: String, CaseIterable, Identifiable, Hashable, Sendable {
    case gif = "GIF"
    case webp = "Animated WebP"

    var id: String { rawValue }

    var localizedTitle: String {
        switch self {
        case .gif: return String(localized: "GIF")
        case .webp: return String(localized: "Animated WebP")
        }
    }

    var fileExtension: String {
        switch self {
        case .gif: return "gif"
        case .webp: return "webp"
        }
    }
}

enum VideoGIFDitherMode: String, CaseIterable, Identifiable, Hashable, Sendable {
    case sierra2_4a = "Sierra 2-4A"
    case floydSteinberg = "Floyd-Steinberg"
    case bayer = "Bayer (Smooth)"
    case none = "None"

    var id: String { rawValue }

    var localizedTitle: String {
        switch self {
        case .sierra2_4a: return String(localized: "Sierra 2-4A")
        case .floydSteinberg: return String(localized: "Floyd-Steinberg")
        case .bayer: return String(localized: "Bayer (Smooth)")
        case .none: return String(localized: "None")
        }
    }

    var ffmpegValue: String {
        switch self {
        case .sierra2_4a: return "sierra2_4a"
        case .floydSteinberg: return "floyd_steinberg"
        case .bayer: return "bayer:bayer_scale=3"
        case .none: return "none"
        }
    }
}

struct VideoAnimationExportRequest: Sendable, Equatable {
    let inputURL: URL
    let outputDirectory: URL
    let format: VideoAnimationFormat
    let fps: Int
    let maxWidth: Int
    let loopCount: Int
    let ditherMode: VideoGIFDitherMode
    let webpQuality: Float
    let trimStartSeconds: Double?
    let trimEndSeconds: Double?
    let existingFileHandling: ExistingFileHandling
}

// MARK: - Audio Track Models

enum VideoAudioTrackAction: String, CaseIterable, Identifiable, Hashable, Sendable {
    case extract = "Extract Audio"
    case mute = "Mute Video"
    case replace = "Replace Audio"

    var id: String { rawValue }

    var localizedTitle: String {
        switch self {
        case .extract: return String(localized: "Extract Audio")
        case .mute: return String(localized: "Mute Video")
        case .replace: return String(localized: "Replace Audio")
        }
    }
}

enum VideoToolboxAudioExportFormat: String, CaseIterable, Identifiable, Hashable, Sendable {
    case m4a = "M4A"
    case mp3 = "MP3"
    case wav = "WAV"
    case flac = "FLAC"

    var id: String { rawValue }

    var fileExtension: String {
        rawValue.lowercased()
    }
}

enum VideoReplaceAudioTiming: String, CaseIterable, Identifiable, Hashable, Sendable {
    case shortest = "Stop at Shortest"
    case loopAudio = "Loop Audio to Fit"

    var id: String { rawValue }

    var localizedTitle: String {
        switch self {
        case .shortest: return String(localized: "Stop at Shortest")
        case .loopAudio: return String(localized: "Loop Audio to Fit")
        }
    }
}

struct VideoAudioTrackRequest: Sendable, Equatable {
    let videoURL: URL
    let outputDirectory: URL
    let action: VideoAudioTrackAction
    let extractFormat: VideoToolboxAudioExportFormat
    let replacementAudioURL: URL?
    let replaceTiming: VideoReplaceAudioTiming
    let mixWithOriginal: Bool
    let existingFileHandling: ExistingFileHandling
}

// MARK: - Video Trim Request

struct VideoTrimOperationRequest: Sendable, Equatable {
    let inputURL: URL
    let outputDirectory: URL
    let range: VideoTrimRange
    let existingFileHandling: ExistingFileHandling
    let timeoutSeconds: TimeInterval

    init(
        inputURL: URL,
        outputDirectory: URL,
        range: VideoTrimRange,
        existingFileHandling: ExistingFileHandling = .createUnique,
        timeoutSeconds: TimeInterval = 300.0
    ) {
        self.inputURL = inputURL
        self.outputDirectory = outputDirectory
        self.range = range
        self.existingFileHandling = existingFileHandling
        self.timeoutSeconds = timeoutSeconds
    }
}

// MARK: - Frame Capture Models

enum VideoFrameCaptureFormat: String, CaseIterable, Identifiable, Hashable, Sendable {
    case png = "PNG"
    case jpg = "JPG"
    case webp = "WebP"
    case jxl = "JXL"

    var id: String { rawValue }

    var fileExtension: String {
        rawValue.lowercased()
    }
}

enum VideoFrameCaptureMode: String, CaseIterable, Identifiable, Hashable, Sendable {
    case singleFrame = "Single Frame"
    case intervalBurst = "Interval Burst"
    case contactSheet = "Contact Sheet"

    var id: String { rawValue }

    var localizedTitle: String {
        switch self {
        case .singleFrame: return String(localized: "Single Frame")
        case .intervalBurst: return String(localized: "Interval Burst")
        case .contactSheet: return String(localized: "Contact Sheet")
        }
    }
}

struct VideoFrameCaptureRequest: Sendable, Equatable {
    let inputURL: URL
    let outputDirectory: URL
    let mode: VideoFrameCaptureMode
    let format: VideoFrameCaptureFormat
    let timestampSeconds: Double
    let intervalSeconds: Double
    let contactSheetColumns: Int
    let contactSheetRows: Int
    let maxWidth: Int?
    let existingFileHandling: ExistingFileHandling

    init(
        inputURL: URL,
        outputDirectory: URL,
        mode: VideoFrameCaptureMode,
        format: VideoFrameCaptureFormat,
        timestampSeconds: Double,
        intervalSeconds: Double = 2.0,
        contactSheetColumns: Int = 3,
        contactSheetRows: Int = 3,
        maxWidth: Int? = nil,
        existingFileHandling: ExistingFileHandling = .createUnique
    ) {
        self.inputURL = inputURL
        self.outputDirectory = outputDirectory
        self.mode = mode
        self.format = format
        self.timestampSeconds = timestampSeconds
        self.intervalSeconds = intervalSeconds
        self.contactSheetColumns = contactSheetColumns
        self.contactSheetRows = contactSheetRows
        self.maxWidth = maxWidth
        self.existingFileHandling = existingFileHandling
    }
}

// MARK: - Subtitle Models

struct VideoSubtitleCue: Identifiable, Codable, Equatable, Hashable, Sendable {
    let id: UUID
    var startSeconds: Double
    var endSeconds: Double
    var text: String

    init(id: UUID = UUID(), startSeconds: Double, endSeconds: Double, text: String) {
        self.id = id
        self.startSeconds = startSeconds
        self.endSeconds = endSeconds
        self.text = text
    }
}

enum VideoSubtitleExportMode: String, CaseIterable, Identifiable, Hashable, Sendable {
    case srt = "SRT File (.srt)"
    case vtt = "WebVTT File (.vtt)"
    case softMux = "Soft-Mux Video"
    case burnIn = "Burn-In Video"

    var id: String { rawValue }

    var localizedTitle: String {
        switch self {
        case .srt: return String(localized: "SRT File (.srt)")
        case .vtt: return String(localized: "WebVTT File (.vtt)")
        case .softMux: return String(localized: "Soft-Mux Video")
        case .burnIn: return String(localized: "Burn-In Video")
        }
    }
}

enum VideoSubtitlePosition: String, CaseIterable, Identifiable, Hashable, Sendable {
    case bottom = "Bottom"
    case top = "Top"

    var id: String { rawValue }

    var localizedTitle: String {
        switch self {
        case .bottom: return String(localized: "Bottom")
        case .top: return String(localized: "Top")
        }
    }
}

enum VideoSubtitleVisualStyle: String, CaseIterable, Identifiable, Hashable, Sendable {
    case backdropBox = "Dark Backdrop Box"
    case outline = "Crisp Outline"
    case minimal = "Minimal Drop Shadow"

    var id: String { rawValue }

    var localizedTitle: String {
        switch self {
        case .backdropBox: return String(localized: "Dark Backdrop Box")
        case .outline: return String(localized: "Crisp Outline")
        case .minimal: return String(localized: "Minimal Drop Shadow")
        }
    }
}

enum VideoSubtitleFontSize: String, CaseIterable, Identifiable, Hashable, Sendable {
    case small = "Small"
    case medium = "Medium"
    case large = "Large"

    var id: String { rawValue }

    var localizedTitle: String {
        switch self {
        case .small: return String(localized: "Small")
        case .medium: return String(localized: "Medium")
        case .large: return String(localized: "Large")
        }
    }

    var stripHeightRatio: Double {
        switch self {
        case .small: return 0.16
        case .medium: return 0.20
        case .large: return 0.25
        }
    }
}

struct VideoSubtitleExportRequest: Sendable, Equatable {
    let videoURL: URL?
    let outputDirectory: URL
    let cues: [VideoSubtitleCue]
    let mode: VideoSubtitleExportMode
    let position: VideoSubtitlePosition
    let visualStyle: VideoSubtitleVisualStyle
    let fontSize: VideoSubtitleFontSize
    let existingFileHandling: ExistingFileHandling
}

// MARK: - Operation Result

struct VideoToolboxOperationResult: Sendable, Equatable {
    let primaryOutputURL: URL
    let additionalOutputURLs: [URL]
    let summary: String
    let outputBytes: Int64
}

// MARK: - Video Toolbox Store

@MainActor
final class VideoToolboxStore: ObservableObject {
    @Published var selectedSection: VideoToolboxSection = .compress
    @Published var primaryVideoURL: URL? = nil
    @Published var primaryMediaInfo: MediaInfo? = nil
    @Published var mergeClipURLs: [URL] = []
    @Published var mergeCompatibility: VideoMergeCompatibility? = nil

    // Auto-Subtitles state
    @Published var subtitleCues: [VideoSubtitleCue] = []
    @Published var selectedLocaleID: String = Locale.current.identifier
    @Published var subtitleExportMode: VideoSubtitleExportMode = .srt
    @Published var subtitlePosition: VideoSubtitlePosition = .bottom
    @Published var subtitleVisualStyle: VideoSubtitleVisualStyle = .backdropBox
    @Published var subtitleFontSize: VideoSubtitleFontSize = .medium

    // Execution state
    @Published var customOutputDirectory: URL? = nil
    @Published var isRunning: Bool = false
    @Published var progressFraction: Double = 0
    @Published var progressMessage: String = ""
    @Published var lastResult: VideoToolboxOperationResult? = nil
    @Published var errorMessage: String? = nil

    private var activeTask: Task<Void, Never>? = nil

    func setPrimaryVideo(_ url: URL?) {
        primaryVideoURL = url
        primaryMediaInfo = nil
        lastResult = nil
        errorMessage = nil
        guard let url else { return }
        if !mergeClipURLs.contains(url) {
            mergeClipURLs.append(url)
        }
    }

    func addMergeClips(_ urls: [URL]) {
        for url in urls where !mergeClipURLs.contains(url) {
            mergeClipURLs.append(url)
        }
        if primaryVideoURL == nil, let first = mergeClipURLs.first {
            primaryVideoURL = first
        }
        mergeCompatibility = nil
    }

    func cancelActiveOperation() {
        activeTask?.cancel()
        activeTask = nil
        isRunning = false
        progressFraction = 0
        progressMessage = ""
    }

    func runOperation(
        title: String,
        work: @escaping @Sendable (@escaping @Sendable (ConversionProgress) -> Void) async throws -> VideoToolboxOperationResult
    ) {
        activeTask?.cancel()
        isRunning = true
        progressFraction = 0.02
        progressMessage = title
        errorMessage = nil
        lastResult = nil

        activeTask = Task { @MainActor [weak self] in
            do {
                let result = try await work { [weak self] prog in
                    Task { @MainActor [weak self] in
                        guard let self, self.isRunning else { return }
                        if let frac = prog.fractionCompleted {
                            self.progressFraction = frac
                        }
                        if !prog.statusMessage.isEmpty {
                            self.progressMessage = prog.statusMessage
                        }
                    }
                }
                guard let self else { return }
                self.isRunning = false
                self.progressFraction = 1.0
                self.lastResult = result
                self.activeTask = nil
            } catch is CancellationError {
                guard let self else { return }
                self.isRunning = false
                self.progressFraction = 0
                self.progressMessage = String(localized: "Operation cancelled.")
                self.activeTask = nil
            } catch let convErr as ConversionError where convErr == .cancelled {
                guard let self else { return }
                self.isRunning = false
                self.progressFraction = 0
                self.progressMessage = String(localized: "Operation cancelled.")
                self.activeTask = nil
            } catch {
                guard let self else { return }
                self.isRunning = false
                self.progressFraction = 0
                self.errorMessage = error.localizedDescription
                self.activeTask = nil
            }
        }
    }
}
