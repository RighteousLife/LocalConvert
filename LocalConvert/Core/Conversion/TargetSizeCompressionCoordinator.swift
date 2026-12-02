import Foundation
import CoreGraphics
import ImageIO
import PDFKit
import UniformTypeIdentifiers

// MARK: - Target Size Quick Presets

enum TargetSizeQuickPreset: String, CaseIterable, Identifiable, Sendable {
    case mb5 = "5 MB"
    case discord10MB = "10 MB Discord"
    case email25MB = "25 MB Email"

    var id: String { rawValue }

    var megabytes: Double {
        switch self {
        case .mb5: return 5.0
        case .discord10MB: return 10.0
        case .email25MB: return 25.0
        }
    }

    var targetBytes: Int64 {
        Int64(megabytes * 1_000_000.0)
    }

    var localizedTitle: String {
        switch self {
        case .mb5: return String(localized: "5 MB")
        case .discord10MB: return String(localized: "10 MB Discord")
        case .email25MB: return String(localized: "25 MB Email")
        }
    }
}

enum AudioSizeReductionPreset: String, CaseIterable, Identifiable, Sendable {
    case voicePodcast = "Voice / Podcast"
    case balancedMobile = "Balanced Mobile"
    case compact = "Compact"

    var id: String { rawValue }

    var localizedTitle: String {
        switch self {
        case .voicePodcast: return String(localized: "Voice / Podcast")
        case .balancedMobile: return String(localized: "Balanced Mobile")
        case .compact: return String(localized: "Compact")
        }
    }

    var shortSummary: String {
        switch self {
        case .voicePodcast: return String(localized: "64 kbps Mono · M4A · ~0.5 MB/min")
        case .balancedMobile: return String(localized: "128 kbps Stereo · M4A · ~1.0 MB/min")
        case .compact: return String(localized: "32 kbps · Opus · ~0.25 MB/min")
        }
    }

    var iconName: String {
        switch self {
        case .voicePodcast: return "mic.fill"
        case .balancedMobile: return "waveform.badge.magnifyingglass"
        case .compact: return "arrow.down.right.and.arrow.up.left"
        }
    }

    var outputFormat: FileFormat {
        switch self {
        case .voicePodcast, .balancedMobile: return .m4a
        case .compact: return .opus
        }
    }

    var codecID: AudioCodecID {
        switch self {
        case .voicePodcast, .balancedMobile: return .aacAT
        case .compact: return .opus
        }
    }

    var bitrateKbps: Int {
        switch self {
        case .voicePodcast: return 64
        case .balancedMobile: return 128
        case .compact: return 32
        }
    }

    var sampleRateHz: Int {
        switch self {
        case .voicePodcast: return 32000
        case .balancedMobile: return 44100
        case .compact: return 48000
        }
    }

    var channelMode: AudioChannelMode {
        switch self {
        case .voicePodcast: return .mono
        case .balancedMobile, .compact: return .stereo
        }
    }

    func estimatedOutputBytes(durationSeconds: Double) -> Int64 {
        guard durationSeconds > 0 else { return 0 }
        let bytesPerSecond = (Double(bitrateKbps) * 1000.0) / 8.0
        return Int64((bytesPerSecond * durationSeconds * 1.03).rounded())
    }

    func apply(to config: inout AudioToolboxConfig, targetFormat: inout FileFormat) {
        targetFormat = outputFormat
        config.preferStreamCopy = false
        config.codec = codecID
        config.bitrateMode = .cbr
        config.bitrateKbps = bitrateKbps
        config.sampleRateHz = sampleRateHz
        config.bitDepth = nil
        config.channelMode = channelMode
    }

    func matches(config: AudioToolboxConfig, targetFormat: FileFormat) -> Bool {
        targetFormat == outputFormat
            && !config.preferStreamCopy
            && config.resolvedCodec(for: targetFormat) == codecID
            && config.bitrateMode == .cbr
            && config.bitrateKbps == bitrateKbps
            && config.sampleRateHz == sampleRateHz
            && config.channelMode == channelMode
    }
}

enum TargetSizePercentagePreset: Int, CaseIterable, Identifiable, Sendable {
    case p25 = 25
    case p50 = 50
    case p75 = 75

    var id: Int { rawValue }

    var fraction: Double {
        Double(rawValue) / 100.0
    }

    var localizedTitle: String {
        switch self {
        case .p25: return String(localized: "25%")
        case .p50: return String(localized: "50%")
        case .p75: return String(localized: "75%")
        }
    }
}

enum FormatCompressionGuidanceKind: String, Sendable, Equatable {
    case lossless
    case compressible
    case alreadyCompressed
}

struct FormatCompressionGuidance: Sendable, Equatable {
    let kind: FormatCompressionGuidanceKind
    let headline: String
    let detail: String
    let shareTip: String?
}

// MARK: - Target Size Compression Models

struct TargetSizeCompressionResult: Sendable, Equatable {
    let outputURL: URL
    let outputFormat: FileFormat
    let originalBytes: Int64
    let finalBytes: Int64
    let targetBytes: Int64
    let targetReached: Bool
    let iterationsUsed: Int
    let finalQuality: Double?
    let finalScaleFactor: Double?
    let finalVideoBitrateBps: Int?
    let finalAudioBitrateBps: Int?
    let note: String?
}

struct TargetSizeReductionFeedback: Equatable, Sendable {
    let message: String
    let savedPercentage: Int?
    let isWarning: Bool
}

struct TargetSizeVideoBudget: Sendable, Equatable {
    let targetBytes: Int64
    let durationSeconds: Double
    let videoBitrateBps: Int
    let audioBitrateBps: Int
    let scaleMaxWidth: Int?

    var totalBitrateBps: Int {
        videoBitrateBps + audioBitrateBps
    }
}

struct TargetSizeAudioBudget: Sendable, Equatable {
    let targetBytes: Int64
    let durationSeconds: Double
    let bitrateBps: Int
    let sampleRateHz: Int
    let channels: Int
    let stripCoverArt: Bool

    var bitrateKbps: Int {
        max(16, bitrateBps / 1000)
    }
}

protocol TargetSizeVideoCompressionRunner: Sendable {
    func probeDurationSeconds(url: URL) async throws -> Double
    func transcode(
        inputURL: URL,
        tempOutputURL: URL,
        outputFormat: FileFormat,
        videoBitrateBps: Int,
        audioBitrateBps: Int,
        scaleMaxWidth: Int?,
        progress: @Sendable (Double) -> Void
    ) async throws
}

struct LiveTargetSizeVideoRunner: TargetSizeVideoCompressionRunner {
    let provider: BundledFFmpegProvider
    let encoderAvailabilityCheck: (@Sendable (String) async -> Bool)?

    init(
        provider: BundledFFmpegProvider = BundledFFmpegProvider(fallbackToSystem: BundledBinarySecurityPolicy.allowsSystemFallback),
        encoderAvailabilityCheck: (@Sendable (String) async -> Bool)? = nil
    ) {
        self.provider = provider
        self.encoderAvailabilityCheck = encoderAvailabilityCheck
    }

    static func resolveHardwareFallbackEncoder(
        outputFormat: FileFormat,
        isEncoderAvailable: @Sendable (String) async -> Bool
    ) async -> String? {
        guard outputFormat != .webm else { return nil }
        return await isEncoderAvailable("libx264") ? "libx264" : nil
    }

    func probeDurationSeconds(url: URL) async throws -> Double {
        guard let ffprobePath = await provider.findFFprobePath() else {
            throw ConversionError.engineNotAvailable("ffprobe is required to inspect video duration.")
        }
        let info = try await MediaProbe.probe(url: url, ffprobePath: ffprobePath)
        guard info.hasRealVideo else {
            throw ConversionError.invalidInput("The source file does not contain a video stream.")
        }
        return max(0.1, info.duration)
    }

    func transcode(
        inputURL: URL,
        tempOutputURL: URL,
        outputFormat: FileFormat,
        videoBitrateBps: Int,
        audioBitrateBps: Int,
        scaleMaxWidth: Int?,
        progress: @Sendable (Double) -> Void
    ) async throws {
        guard let ffmpegPath = await provider.findFFmpegPath(),
              let ffprobePath = await provider.findFFprobePath() else {
            throw ConversionError.engineNotAvailable("FFmpeg is required for video target-size compression.")
        }

        let scaleFilter: String
        if let maxW = scaleMaxWidth, maxW >= 160 {
            let evenW = (maxW / 2) * 2
            scaleFilter = "scale='min(\(evenW),iw)':-2:flags=lanczos,scale=trunc(iw/2)*2:trunc(ih/2)*2"
        } else {
            scaleFilter = "scale=trunc(iw/2)*2:trunc(ih/2)*2"
        }

        let useWebM = (outputFormat == .webm)
        let videoCodec = useWebM ? "libvpx-vp9" : "h264_videotoolbox"
        let audioCodec = useWebM ? "libopus" : "aac"
        let bufsize = max(videoBitrateBps * 2, 120_000)

        var args: [String] = [
            "-y",
            "-i", inputURL.path,
            "-map", "0:v:0",
            "-map", "0:a:0?",
            "-sn",
            "-c:v", videoCodec,
            "-pix_fmt", "yuv420p",
            "-vf", scaleFilter,
            "-b:v", "\(videoBitrateBps)",
            "-maxrate", "\(videoBitrateBps)",
            "-bufsize", "\(bufsize)",
            "-c:a", audioCodec,
            "-b:a", "\(audioBitrateBps)"
        ]
        if [.mp4, .mov, .m4v].contains(outputFormat) {
            args += ["-movflags", "+faststart"]
        }
        args.append(tempOutputURL.path)

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: ffmpegPath)
        proc.arguments = args
        let output = try await AsyncProcessRunner.run(
            proc,
            stdin: .nullDevice,
            timeout: BaseFFmpegProvider.defaultConversionTimeoutSeconds
        )

        if output.terminationStatus != 0 {
            let stderrText = String(data: output.stderr, encoding: .utf8) ?? ""
            if !useWebM && BaseFFmpegProvider.isVideoToolboxHardwareFailure(stderr: stderrText, arguments: args) {
                try? FileManager.default.removeItem(at: tempOutputURL)
                let availabilityCheck = encoderAvailabilityCheck
                let fallbackEncoder = await Self.resolveHardwareFallbackEncoder(outputFormat: outputFormat) { encoder in
                    if let availabilityCheck {
                        return await availabilityCheck(encoder)
                    }
                    return await provider.supportsVideoEncoder(encoder, ffmpegPath: ffmpegPath)
                }
                guard let fallbackEncoder else {
                    throw ConversionError.engineExecutionFailed(
                        "Hardware VideoToolbox H.264 encoding failed and no software H.264 encoder is available in the bundled FFmpeg build. Try WebM output or retry once GPU resources are available.",
                        underlyingError: BaseFFmpegProvider.videoToolboxDiagnosticSummary(from: stderrText)
                    )
                }
                var swArgs = args
                if let idx = swArgs.firstIndex(of: "h264_videotoolbox") {
                    swArgs[idx] = fallbackEncoder
                }
                let swProc = Process()
                swProc.executableURL = URL(fileURLWithPath: ffmpegPath)
                swProc.arguments = swArgs
                let swOut = try await AsyncProcessRunner.run(
                    swProc,
                    stdin: .nullDevice,
                    timeout: BaseFFmpegProvider.defaultConversionTimeoutSeconds
                )
                guard swOut.terminationStatus == 0 else {
                    let swErr = String(data: swOut.stderr, encoding: .utf8)
                    throw ConversionError.engineExecutionFailed(
                        "Target-size video compression failed.",
                        underlyingError: swErr
                    )
                }
            } else {
                throw ConversionError.engineExecutionFailed(
                    "Target-size video compression failed.",
                    underlyingError: stderrText
                )
            }
        }

        _ = try await MediaProbe.validate(outputURL: tempOutputURL, expectedFormat: outputFormat, ffprobePath: ffprobePath)
        progress(1.0)
    }
}

protocol TargetSizeAudioCompressionRunner: Sendable {
    func probeDuration(inputURL: URL) async throws -> Double
    func encodeAudio(
        inputURL: URL,
        tempOutputURL: URL,
        outputFormat: FileFormat,
        budget: TargetSizeAudioBudget,
        progress: @Sendable (Double) -> Void
    ) async throws
}

struct LiveTargetSizeAudioRunner: TargetSizeAudioCompressionRunner {
    private let provider: BundledFFmpegProvider

    init(provider: BundledFFmpegProvider = BundledFFmpegProvider()) {
        self.provider = provider
    }

    func probeDuration(inputURL: URL) async throws -> Double {
        guard let ffprobePath = await provider.findFFprobePath() else {
            throw ConversionError.engineNotAvailable("ffprobe is required to inspect audio duration.")
        }
        let info = try await MediaProbe.probe(url: inputURL, ffprobePath: ffprobePath)
        guard info.hasAudio else {
            throw ConversionError.invalidInput("The source file does not contain an audio stream.")
        }
        return max(0.5, info.duration)
    }

    func encodeAudio(
        inputURL: URL,
        tempOutputURL: URL,
        outputFormat: FileFormat,
        budget: TargetSizeAudioBudget,
        progress: @Sendable (Double) -> Void
    ) async throws {
        guard let ffmpegPath = await provider.findFFmpegPath(),
              let ffprobePath = await provider.findFFprobePath() else {
            throw ConversionError.engineNotAvailable("FFmpeg is required for audio target-size compression.")
        }

        var args: [String] = [
            "-y",
            "-i", inputURL.path,
            "-vn",
            "-sn",
            "-dn",
            "-map_metadata", "0"
        ]
        args += TargetSizeCompressionCoordinator.ffmpegAudioEncodingArguments(for: outputFormat, budget: budget)
        if outputFormat == .m4a || outputFormat == .m4b {
            args += ["-movflags", "+faststart"]
        }
        args.append(tempOutputURL.path)

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: ffmpegPath)
        proc.arguments = args

        let output = try await AsyncProcessRunner.run(
            proc,
            stdin: .nullDevice,
            timeout: BaseFFmpegProvider.defaultConversionTimeoutSeconds
        )

        guard output.terminationStatus == 0 else {
            let stderrText = String(data: output.stderr, encoding: .utf8) ?? ""
            throw ConversionError.engineExecutionFailed(
                "Target-size audio compression failed.",
                underlyingError: stderrText
            )
        }

        _ = try await MediaProbe.validate(outputURL: tempOutputURL, expectedFormat: outputFormat, ffprobePath: ffprobePath)
        progress(1.0)
    }
}

// MARK: - Target File-Size Auto-Compression Coordinator

/// Bounded max-4-iteration adaptive compression coordinator for Images, PDFs, Videos, and Audio.
/// Never overwrites source media by default and commits outputs atomically via `OutputReservationCoordinator`.
enum TargetSizeCompressionCoordinator {

    static let maxIterations = 4
    static let minimumVideoBitrateBps = 64_000
    static let minimumAudioBitrateBps = 48_000
    static let minimumTargetAudioBitrateBps = 24_000
    static let maximumTargetAudioBitrateBps = 320_000

    static let lossyAudioCompressionFormats: [FileFormat] = [
        .m4a, .mp3, .aac, .opus, .ogg, .m4b, .m4r, .wma, .ac3, .eac3
    ]

    // MARK: - Public Entry Points

    static func compress(
        inputURL: URL,
        targetBytes: Int64,
        outputDirectory: URL,
        preferredOutputFormat: FileFormat? = nil,
        existingFileHandling: ExistingFileHandling = .createUnique,
        videoRunner: any TargetSizeVideoCompressionRunner = LiveTargetSizeVideoRunner(),
        audioRunner: any TargetSizeAudioCompressionRunner = LiveTargetSizeAudioRunner(),
        progress: @Sendable (ConversionProgress) -> Void = { _ in }
    ) async throws -> TargetSizeCompressionResult {
        try Task.checkCancellation()

        guard targetBytes > 0 else {
            throw ConversionError.invalidInput("Target file size must be greater than zero bytes.")
        }
        guard FileManager.default.fileExists(atPath: inputURL.path) else {
            throw ConversionError.inputFileNotFound(inputURL)
        }
        try OutputReservationCoordinator.validateWritableDirectory(outputDirectory)

        guard let detectedFormat = FileDetector.detectFormat(url: inputURL) else {
            throw ConversionError.invalidInput("Could not detect format for '\(inputURL.lastPathComponent)'.")
        }

        if detectedFormat == .pdf {
            return try await compressPDF(
                inputURL: inputURL,
                targetBytes: targetBytes,
                outputDirectory: outputDirectory,
                existingFileHandling: existingFileHandling,
                progress: progress
            )
        }

        switch detectedFormat.category {
        case .image:
            let resolvedOutFormat: FileFormat = {
                if let preferredOutputFormat,
                   [.jpg, .heic, .webp, .png, .avif, .jxl].contains(preferredOutputFormat) {
                    return preferredOutputFormat
                }
                if [.jpg, .heic, .webp, .png].contains(detectedFormat) {
                    return detectedFormat
                }
                return .jpg
            }()
            return try await compressImage(
                inputURL: inputURL,
                targetFormat: resolvedOutFormat,
                targetBytes: targetBytes,
                outputDirectory: outputDirectory,
                existingFileHandling: existingFileHandling,
                progress: progress
            )

        case .video:
            let resolvedOutFormat: FileFormat = {
                if let preferredOutputFormat, preferredOutputFormat.category == .video {
                    return preferredOutputFormat
                }
                return detectedFormat == .webm ? .webm : .mp4
            }()
            return try await compressVideo(
                inputURL: inputURL,
                outputFormat: resolvedOutFormat,
                targetBytes: targetBytes,
                outputDirectory: outputDirectory,
                existingFileHandling: existingFileHandling,
                runner: videoRunner,
                progress: progress
            )

        case .audio:
            let resolvedOutFormat: FileFormat = {
                if let preferredOutputFormat,
                   lossyAudioCompressionFormats.contains(preferredOutputFormat) {
                    return preferredOutputFormat
                }
                if lossyAudioCompressionFormats.contains(detectedFormat) {
                    return detectedFormat
                }
                return .m4a
            }()
            return try await compressAudio(
                inputURL: inputURL,
                outputFormat: resolvedOutFormat,
                targetBytes: targetBytes,
                outputDirectory: outputDirectory,
                existingFileHandling: existingFileHandling,
                runner: audioRunner,
                progress: progress
            )

        default:
            throw ConversionError.invalidInput("Target file-size auto-compression supports images, PDFs, videos, and audio files.")
        }
    }

    // MARK: - Image Target-Size Compression (Max 4 Bounded Iterations)

    static func compressImage(
        inputURL: URL,
        targetFormat: FileFormat = .jpg,
        targetBytes: Int64,
        outputDirectory: URL,
        existingFileHandling: ExistingFileHandling = .createUnique,
        preserveMetadata: Bool = false,
        progress: @Sendable (ConversionProgress) -> Void = { _ in }
    ) async throws -> TargetSizeCompressionResult {
        try Task.checkCancellation()
        guard targetBytes > 0 else {
            throw ConversionError.invalidInput("Target file size must be greater than zero bytes.")
        }
        guard FileManager.default.fileExists(atPath: inputURL.path) else {
            throw ConversionError.inputFileNotFound(inputURL)
        }
        try OutputReservationCoordinator.validateWritableDirectory(outputDirectory)

        let originalBytes = fileSizeBytes(at: inputURL)
        progress(.determinate(0.1, message: String(localized: "Decoding image...")))

        let decoded = try await ImageProcessingService.decodeInputImage(url: inputURL)
        let sourceImage = decoded.cgImage

        let outputURL = try reserveTargetSizeOutputURL(
            inputURL: inputURL,
            format: targetFormat,
            directory: outputDirectory,
            policy: existingFileHandling
        )
        defer { OutputReservationCoordinator.releaseReservedOutputURL(outputURL) }

        let tempOut = FileManager.default.temporaryDirectory
            .appendingPathComponent("LocalConvert-TargetImg-\(UUID().uuidString).\(targetFormat.fileExtension)")
        defer { try? FileManager.default.removeItem(at: tempOut) }

        let isLosslessFormat = (targetFormat == .png || targetFormat == .tiff || targetFormat == .bmp || targetFormat == .tga)
        var currentQuality = isLosslessFormat ? 1.0 : 0.85
        var currentScale = 1.0
        var iterationsUsed = 0

        var bestUnderTarget: (data: Data, quality: Double, scale: Double)? = nil
        var smallestOverall: (data: Data, quality: Double, scale: Double)? = nil

        for iteration in 1...maxIterations {
            try Task.checkCancellation()
            iterationsUsed = iteration
            progress(.determinate(
                0.15 + (Double(iteration - 1) / Double(maxIterations)) * 0.75,
                message: String(localized: "Compressing image (pass \(iteration)/\(maxIterations))...")
            ))

            let candidateImage: CGImage
            if currentScale < 0.999 {
                let targetW = max(16, Int((Double(sourceImage.width) * currentScale).rounded()))
                let targetH = max(16, Int((Double(sourceImage.height) * currentScale).rounded()))
                candidateImage = try ImageProcessor.resampleCGImage(
                    sourceImage,
                    width: targetW,
                    height: targetH,
                    method: .lanczos
                )
            } else {
                candidateImage = sourceImage
            }

            let encoded = try ImageProcessor.encodeToMemory(
                cgImage: candidateImage,
                format: targetFormat,
                quality: currentQuality,
                lossless: isLosslessFormat,
                sourceProperties: preserveMetadata ? decoded.properties : nil,
                preserveMetadata: preserveMetadata
            )

            let candidateSize = Int64(encoded.count)
            if smallestOverall == nil || candidateSize < Int64(smallestOverall!.data.count) {
                smallestOverall = (encoded, currentQuality, currentScale)
            }

            if candidateSize <= targetBytes {
                if bestUnderTarget == nil || candidateSize > Int64(bestUnderTarget!.data.count) {
                    bestUnderTarget = (encoded, currentQuality, currentScale)
                }
                break
            }

            // Adapt quality and/or scale for next bounded iteration
            let ratio = Double(targetBytes) / Double(max(1, candidateSize))
            if isLosslessFormat {
                let nextScale = max(0.15, min(currentScale * 0.85, currentScale * sqrt(ratio) * 0.88))
                if abs(nextScale - currentScale) < 0.01 && currentScale <= 0.16 {
                    break
                }
                currentScale = nextScale
            } else {
                if currentQuality > 0.35 && ratio > 0.25 {
                    currentQuality = max(0.18, min(currentQuality - 0.15, currentQuality * pow(ratio, 0.75)))
                } else {
                    currentQuality = max(0.15, currentQuality * 0.72)
                    let scaleStep = max(0.20, min(0.85, sqrt(ratio) * 0.90))
                    currentScale = max(0.20, currentScale * scaleStep)
                }
            }
        }

        guard let chosen = bestUnderTarget ?? smallestOverall else {
            throw ConversionError.engineExecutionFailed("Image target-size compression produced no output.", underlyingError: nil)
        }

        try chosen.data.write(to: tempOut, options: .atomic)
        let committedURL = try OutputReservationCoordinator.moveOrReplaceTempFile(tempOut, to: outputURL, policy: existingFileHandling)
        let finalBytes = fileSizeBytes(at: committedURL)
        let reached = finalBytes <= targetBytes

        progress(.determinate(1.0, message: String(localized: "Complete")))

        return TargetSizeCompressionResult(
            outputURL: committedURL,
            outputFormat: targetFormat,
            originalBytes: originalBytes,
            finalBytes: finalBytes,
            targetBytes: targetBytes,
            targetReached: reached,
            iterationsUsed: iterationsUsed,
            finalQuality: isLosslessFormat ? nil : chosen.quality,
            finalScaleFactor: chosen.scale,
            finalVideoBitrateBps: nil,
            finalAudioBitrateBps: nil,
            note: reached ? nil : String(localized: "Reached minimum practical quality/scale after \(iterationsUsed) pass(es).")
        )
    }

    // MARK: - PDF Target-Size Compression (Max 4 Bounded Iterations)

    static func compressPDF(
        inputURL: URL,
        targetBytes: Int64,
        outputDirectory: URL,
        existingFileHandling: ExistingFileHandling = .createUnique,
        password: String? = nil,
        progress: @Sendable (ConversionProgress) -> Void = { _ in }
    ) async throws -> TargetSizeCompressionResult {
        try Task.checkCancellation()
        guard targetBytes > 0 else {
            throw ConversionError.invalidInput("Target file size must be greater than zero bytes.")
        }
        guard FileManager.default.fileExists(atPath: inputURL.path) else {
            throw ConversionError.inputFileNotFound(inputURL)
        }
        try OutputReservationCoordinator.validateWritableDirectory(outputDirectory)

        let originalBytes = fileSizeBytes(at: inputURL)
        let outputURL = try reserveTargetSizeOutputURL(
            inputURL: inputURL,
            format: .pdf,
            directory: outputDirectory,
            policy: existingFileHandling
        )
        defer { OutputReservationCoordinator.releaseReservedOutputURL(outputURL) }

        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("LocalConvert-TargetPDF-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        // 4 progressive compression passes from vector-preserving Quartz down to aggressive rasterization
        let tiers: [(strategy: PDFCompressionStrategy, dpi: Double, quality: Double, grayscale: Bool)] = [
            (.quartzOptimized, 150.0, 0.78, false),
            (.rasterizePages, 110.0, 0.58, false),
            (.rasterizePages, 84.0, 0.38, false),
            (.rasterizePages, 72.0, 0.22, false)
        ]

        var iterationsUsed = 0
        var bestUnderTargetURL: URL? = nil
        var bestUnderTargetBytes: Int64 = 0
        var bestUnderTargetQuality: Double = 0.78

        var smallestURL: URL? = nil
        var smallestBytes: Int64 = .max
        var smallestQuality: Double = 0.78

        for (index, tier) in tiers.enumerated() {
            try Task.checkCancellation()
            let passNumber = index + 1
            iterationsUsed = passNumber

            progress(.determinate(
                0.1 + (Double(index) / Double(maxIterations)) * 0.8,
                message: String(localized: "Optimizing PDF (pass \(passNumber)/\(maxIterations))...")
            ))

            let candidateURL = tempDir.appendingPathComponent("pass_\(passNumber).pdf")
            var opts = PDFCompressionOptions(
                profile: .custom,
                strategy: tier.strategy,
                targetDPI: tier.dpi,
                imageQuality: tier.quality,
                imageCodec: .jpeg,
                stripMetadata: true,
                grayscale: tier.grayscale,
                password: password
            )
            // Keep first pass non-lossy-destructive if possible unless size exceeds target
            if passNumber == 1 {
                opts.stripMetadata = false
            }

            let info = try await PDFCompressionService.compress(
                inputURL: inputURL,
                outputURL: candidateURL,
                options: opts,
                progress: { _ in }
            )

            let size = info.compressedBytes
            if size < smallestBytes {
                smallestBytes = size
                smallestURL = candidateURL
                smallestQuality = tier.quality
            }

            if size <= targetBytes {
                if bestUnderTargetURL == nil || size > bestUnderTargetBytes {
                    bestUnderTargetBytes = size
                    bestUnderTargetURL = candidateURL
                    bestUnderTargetQuality = tier.quality
                }
                break
            }
        }

        guard let winningTemp = bestUnderTargetURL ?? smallestURL else {
            throw ConversionError.engineExecutionFailed("PDF target-size compression produced no output.", underlyingError: nil)
        }

        let committedURL = try OutputReservationCoordinator.moveOrReplaceTempFile(winningTemp, to: outputURL, policy: existingFileHandling)
        let finalBytes = fileSizeBytes(at: committedURL)
        let reached = finalBytes <= targetBytes

        progress(.determinate(1.0, message: String(localized: "Complete")))

        return TargetSizeCompressionResult(
            outputURL: committedURL,
            outputFormat: .pdf,
            originalBytes: originalBytes,
            finalBytes: finalBytes,
            targetBytes: targetBytes,
            targetReached: reached,
            iterationsUsed: iterationsUsed,
            finalQuality: bestUnderTargetURL != nil ? bestUnderTargetQuality : smallestQuality,
            finalScaleFactor: nil,
            finalVideoBitrateBps: nil,
            finalAudioBitrateBps: nil,
            note: reached ? nil : String(localized: "Reached minimum PDF rasterization floor after \(iterationsUsed) pass(es).")
        )
    }

    // MARK: - Video Bitrate Budget & Compression (Max 4 Bounded Iterations)

    static func computeVideoBitrateBudget(
        targetBytes: Int64,
        durationSeconds: Double,
        containerOverheadRatio: Double = 0.92,
        scaleMaxWidth: Int? = nil
    ) -> TargetSizeVideoBudget {
        let safeDuration = max(0.25, durationSeconds.isFinite ? durationSeconds : 1.0)
        let safeTarget = max(16_384, targetBytes)
        let clampedOverhead = max(0.70, min(0.98, containerOverheadRatio))

        let totalBits = Double(safeTarget) * 8.0 * clampedOverhead
        let totalBps = totalBits / safeDuration

        let audioBps: Int
        if totalBps < 180_000 {
            audioBps = minimumAudioBitrateBps
        } else if totalBps < 400_000 {
            audioBps = 64_000
        } else if totalBps < 1_000_000 {
            audioBps = 96_000
        } else {
            audioBps = 128_000
        }

        let videoBps = max(minimumVideoBitrateBps, Int(totalBps) - audioBps)
        return TargetSizeVideoBudget(
            targetBytes: safeTarget,
            durationSeconds: safeDuration,
            videoBitrateBps: videoBps,
            audioBitrateBps: audioBps,
            scaleMaxWidth: scaleMaxWidth
        )
    }

    static func compressVideo(
        inputURL: URL,
        outputFormat: FileFormat = .mp4,
        targetBytes: Int64,
        outputDirectory: URL,
        existingFileHandling: ExistingFileHandling = .createUnique,
        runner: any TargetSizeVideoCompressionRunner = LiveTargetSizeVideoRunner(),
        progress: @Sendable (ConversionProgress) -> Void = { _ in }
    ) async throws -> TargetSizeCompressionResult {
        try Task.checkCancellation()
        guard targetBytes > 0 else {
            throw ConversionError.invalidInput("Target file size must be greater than zero bytes.")
        }
        guard FileManager.default.fileExists(atPath: inputURL.path) else {
            throw ConversionError.inputFileNotFound(inputURL)
        }
        try OutputReservationCoordinator.validateWritableDirectory(outputDirectory)

        let originalBytes = fileSizeBytes(at: inputURL)
        progress(.determinate(0.05, message: String(localized: "Analyzing video duration...")))
        let durationSeconds = try await runner.probeDurationSeconds(url: inputURL)

        let outputURL = try reserveTargetSizeOutputURL(
            inputURL: inputURL,
            format: outputFormat,
            directory: outputDirectory,
            policy: existingFileHandling
        )
        defer { OutputReservationCoordinator.releaseReservedOutputURL(outputURL) }

        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("LocalConvert-TargetVideo-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        var effectiveTargetBytes = targetBytes
        var scaleMaxWidth: Int? = nil
        var iterationsUsed = 0

        var bestUnderURL: URL? = nil
        var bestUnderBytes: Int64 = 0
        var bestUnderBudget: TargetSizeVideoBudget? = nil

        var smallestURL: URL? = nil
        var smallestBytes: Int64 = .max
        var smallestBudget: TargetSizeVideoBudget? = nil

        for iteration in 1...maxIterations {
            try Task.checkCancellation()
            iterationsUsed = iteration

            let budget = computeVideoBitrateBudget(
                targetBytes: effectiveTargetBytes,
                durationSeconds: durationSeconds,
                containerOverheadRatio: 0.92,
                scaleMaxWidth: scaleMaxWidth
            )

            progress(.determinate(
                0.1 + (Double(iteration - 1) / Double(maxIterations)) * 0.8,
                message: String(localized: "Encoding video at \(budget.videoBitrateBps / 1000) kbps (pass \(iteration)/\(maxIterations))...")
            ))

            let candidateURL = tempDir.appendingPathComponent("pass_\(iteration).\(outputFormat.fileExtension)")
            try await runner.transcode(
                inputURL: inputURL,
                tempOutputURL: candidateURL,
                outputFormat: outputFormat,
                videoBitrateBps: budget.videoBitrateBps,
                audioBitrateBps: budget.audioBitrateBps,
                scaleMaxWidth: budget.scaleMaxWidth,
                progress: { _ in }
            )

            let producedBytes = fileSizeBytes(at: candidateURL)
            if producedBytes > 0 && producedBytes < smallestBytes {
                smallestBytes = producedBytes
                smallestURL = candidateURL
                smallestBudget = budget
            }

            if producedBytes > 0 && producedBytes <= targetBytes {
                if bestUnderURL == nil || producedBytes > bestUnderBytes {
                    bestUnderBytes = producedBytes
                    bestUnderURL = candidateURL
                    bestUnderBudget = budget
                }
                break
            }

            // Tighten bitrate budget proportionally and downscale resolution if needed on later retries
            let overshootRatio = Double(targetBytes) / Double(max(1, producedBytes))
            effectiveTargetBytes = max(16_384, Int64(Double(effectiveTargetBytes) * min(0.88, overshootRatio * 0.90)))
            if iteration >= 2 && budget.videoBitrateBps < 700_000 {
                scaleMaxWidth = (iteration == 2) ? 1280 : 854
            }
        }

        guard let winningTemp = bestUnderURL ?? smallestURL,
              let winningBudget = bestUnderBudget ?? smallestBudget else {
            throw ConversionError.engineExecutionFailed("Video target-size compression produced no output.", underlyingError: nil)
        }

        let committedURL = try OutputReservationCoordinator.moveOrReplaceTempFile(winningTemp, to: outputURL, policy: existingFileHandling)
        let finalBytes = fileSizeBytes(at: committedURL)
        let reached = finalBytes <= targetBytes

        progress(.determinate(1.0, message: String(localized: "Complete")))

        return TargetSizeCompressionResult(
            outputURL: committedURL,
            outputFormat: outputFormat,
            originalBytes: originalBytes,
            finalBytes: finalBytes,
            targetBytes: targetBytes,
            targetReached: reached,
            iterationsUsed: iterationsUsed,
            finalQuality: nil,
            finalScaleFactor: nil,
            finalVideoBitrateBps: winningBudget.videoBitrateBps,
            finalAudioBitrateBps: winningBudget.audioBitrateBps,
            note: reached ? nil : String(localized: "Reached minimum video bitrate floor after \(iterationsUsed) pass(es).")
        )
    }

    // MARK: - Audio Target-Size Compression (Max 4 Bounded Iterations)

    static func ffmpegAudioEncodingArguments(
        for format: FileFormat,
        budget: TargetSizeAudioBudget
    ) -> [String] {
        let bitrateArg = "\(budget.bitrateKbps)k"
        var args: [String]
        switch format {
        case .mp3:
            args = ["-c:a", "libmp3lame", "-b:a", bitrateArg]
        case .opus, .ogg:
            args = ["-c:a", "libopus", "-b:a", bitrateArg]
        case .m4b:
            args = ["-c:a", "aac", "-b:a", bitrateArg, "-f", "mp4"]
        case .m4r:
            args = ["-c:a", "aac", "-b:a", bitrateArg, "-f", "ipod"]
        case .wma:
            args = ["-c:a", "wmav2", "-b:a", bitrateArg]
        case .ac3, .eac3:
            args = ["-c:a", format == .eac3 ? "eac3" : "ac3", "-b:a", bitrateArg]
        default:
            args = ["-c:a", "aac", "-b:a", bitrateArg]
        }
        args += ["-ar", "\(budget.sampleRateHz)", "-ac", "\(budget.channels)"]
        return args
    }

    static func computeAudioBitrateBudget(
        targetBytes: Int64,
        durationSeconds: Double,
        outputFormat: FileFormat
    ) -> TargetSizeAudioBudget {
        let safeDuration = max(0.5, durationSeconds)
        // Reserve 6% for container headers/tags so CBR output lands cleanly under targetBytes.
        let usableBits = Double(max(4_096, targetBytes)) * 8.0 * 0.94
        let rawBps = Int((usableBits / safeDuration).rounded(.down))
        let clampedKbps = max(
            minimumTargetAudioBitrateBps / 1000,
            min(maximumTargetAudioBitrateBps / 1000, rawBps / 1000)
        )
        let bitrateBps = clampedKbps * 1000
        let channels = (clampedKbps <= 64) ? 1 : 2
        let sampleRateHz: Int = {
            if [.opus, .ogg].contains(outputFormat) {
                return 48_000
            }
            return (clampedKbps <= 64) ? 32_000 : 44_100
        }()

        return TargetSizeAudioBudget(
            targetBytes: targetBytes,
            durationSeconds: safeDuration,
            bitrateBps: bitrateBps,
            sampleRateHz: sampleRateHz,
            channels: channels,
            stripCoverArt: true
        )
    }

    static func compressAudio(
        inputURL: URL,
        outputFormat: FileFormat = .m4a,
        targetBytes: Int64,
        outputDirectory: URL,
        existingFileHandling: ExistingFileHandling = .createUnique,
        runner: any TargetSizeAudioCompressionRunner = LiveTargetSizeAudioRunner(),
        progress: @Sendable (ConversionProgress) -> Void = { _ in }
    ) async throws -> TargetSizeCompressionResult {
        try Task.checkCancellation()
        let resolvedOutputFormat: FileFormat = lossyAudioCompressionFormats.contains(outputFormat)
            ? outputFormat
            : .m4a
        let originalBytes = fileSizeBytes(at: inputURL)
        let outputURL = try reserveTargetSizeOutputURL(
            inputURL: inputURL,
            format: resolvedOutputFormat,
            directory: outputDirectory,
            policy: existingFileHandling
        )
        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("LocalConvert-TargetAudio-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)

        defer {
            try? FileManager.default.removeItem(at: tempRoot)
        }

        do {
            return try await runBoundedAudioCompression(
                inputURL: inputURL,
                outputURL: outputURL,
                outputFormat: resolvedOutputFormat,
                targetBytes: targetBytes,
                originalBytes: originalBytes,
                existingFileHandling: existingFileHandling,
                tempRoot: tempRoot,
                runner: runner,
                progress: progress
            )
        } catch {
            OutputReservationCoordinator.releaseReservedOutputURL(outputURL)
            throw error
        }
    }

    static func compressAudioWithPreset(
        inputURL: URL,
        preset: AudioSizeReductionPreset,
        outputDirectory: URL,
        existingFileHandling: ExistingFileHandling = .createUnique,
        runner: any TargetSizeAudioCompressionRunner = LiveTargetSizeAudioRunner(),
        progress: @Sendable (ConversionProgress) -> Void = { _ in }
    ) async throws -> TargetSizeCompressionResult {
        try Task.checkCancellation()
        guard FileManager.default.fileExists(atPath: inputURL.path) else {
            throw ConversionError.inputFileNotFound(inputURL)
        }
        try OutputReservationCoordinator.validateWritableDirectory(outputDirectory)

        let originalBytes = fileSizeBytes(at: inputURL)
        let duration = (try? await runner.probeDuration(inputURL: inputURL)) ?? 0
        let estimatedBytes = duration > 0
            ? preset.estimatedOutputBytes(durationSeconds: duration)
            : max(16_384, originalBytes / 2)
        let budget = TargetSizeAudioBudget(
            targetBytes: estimatedBytes,
            durationSeconds: max(1.0, duration),
            bitrateBps: preset.bitrateKbps * 1000,
            sampleRateHz: preset.sampleRateHz,
            channels: preset.channelMode == .mono ? 1 : 2,
            stripCoverArt: preset == .compact
        )

        let outputURL = try reserveTargetSizeOutputURL(
            inputURL: inputURL,
            format: preset.outputFormat,
            directory: outputDirectory,
            policy: existingFileHandling
        )
        defer { OutputReservationCoordinator.releaseReservedOutputURL(outputURL) }

        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("LocalConvert-PresetAudio-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let tempOut = tempRoot.appendingPathComponent("candidate.\(preset.outputFormat.fileExtension)")
        let presetTitle = preset.localizedTitle
        try await runner.encodeAudio(
            inputURL: inputURL,
            tempOutputURL: tempOut,
            outputFormat: preset.outputFormat,
            budget: budget
        ) { frac in
            progress(.determinate(0.1 + frac * 0.85, message: presetTitle))
        }

        let committedURL = try OutputReservationCoordinator.moveOrReplaceTempFile(
            tempOut,
            to: outputURL,
            policy: existingFileHandling
        )
        let finalBytes = fileSizeBytes(at: committedURL)
        progress(.determinate(1.0, message: String(localized: "Complete")))

        return TargetSizeCompressionResult(
            outputURL: committedURL,
            outputFormat: preset.outputFormat,
            originalBytes: originalBytes,
            finalBytes: finalBytes,
            targetBytes: max(estimatedBytes, finalBytes),
            targetReached: true,
            iterationsUsed: 1,
            finalQuality: nil,
            finalScaleFactor: nil,
            finalVideoBitrateBps: nil,
            finalAudioBitrateBps: budget.bitrateBps,
            note: presetTitle
        )
    }

    private static func runBoundedAudioCompression(
        inputURL: URL,
        outputURL: URL,
        outputFormat: FileFormat,
        targetBytes: Int64,
        originalBytes: Int64,
        existingFileHandling: ExistingFileHandling,
        tempRoot: URL,
        runner: any TargetSizeAudioCompressionRunner,
        progress: @Sendable (ConversionProgress) -> Void
    ) async throws -> TargetSizeCompressionResult {
        progress(.determinate(0.05, message: String(localized: "Analyzing audio duration...")))
        let duration = max(0.5, try await runner.probeDuration(inputURL: inputURL))

        var effectiveTargetBytes = targetBytes
        var bestUnderURL: URL?
        var bestUnderBytes: Int64 = 0
        var bestUnderBudget: TargetSizeAudioBudget?
        var smallestURL: URL?
        var smallestBytes: Int64 = .max
        var smallestBudget: TargetSizeAudioBudget?
        var iterationsUsed = 0

        for iteration in 1...maxIterations {
            try Task.checkCancellation()
            iterationsUsed = iteration

            let budget = computeAudioBitrateBudget(
                targetBytes: effectiveTargetBytes,
                durationSeconds: duration,
                outputFormat: outputFormat
            )
            let candidateURL = tempRoot.appendingPathComponent("pass_\(iteration).\(outputFormat.fileExtension)")
            try? FileManager.default.removeItem(at: candidateURL)

            let baseProgress = Double(iteration - 1) / Double(maxIterations)
            progress(
                .determinate(
                    0.1 + baseProgress * 0.8,
                    message: String(localized: "Audio compression pass \(iteration)/\(maxIterations) (\(budget.bitrateKbps) kbps)...")
                )
            )

            try await runner.encodeAudio(
                inputURL: inputURL,
                tempOutputURL: candidateURL,
                outputFormat: outputFormat,
                budget: budget
            ) { passFraction in
                let mapped = 0.1 + (baseProgress + passFraction / Double(maxIterations)) * 0.8
                progress(.determinate(min(0.95, mapped), message: String(localized: "Encoding audio pass \(iteration)/\(maxIterations)...")))
            }

            let producedBytes = fileSizeBytes(at: candidateURL)
            if producedBytes > 0 && producedBytes < smallestBytes {
                smallestBytes = producedBytes
                smallestURL = candidateURL
                smallestBudget = budget
            }

            if producedBytes > 0 && producedBytes <= targetBytes {
                if bestUnderURL == nil || producedBytes > bestUnderBytes {
                    bestUnderBytes = producedBytes
                    bestUnderURL = candidateURL
                    bestUnderBudget = budget
                }
                break
            }

            if budget.bitrateBps <= minimumTargetAudioBitrateBps {
                break
            }

            let overshootRatio = Double(targetBytes) / Double(max(1, producedBytes))
            effectiveTargetBytes = max(4_096, Int64(Double(effectiveTargetBytes) * min(0.88, overshootRatio * 0.90)))
        }

        guard let winningTemp = bestUnderURL ?? smallestURL,
              let winningBudget = bestUnderBudget ?? smallestBudget else {
            throw ConversionError.engineExecutionFailed("Audio target-size compression produced no output.", underlyingError: nil)
        }

        let committedURL = try OutputReservationCoordinator.moveOrReplaceTempFile(winningTemp, to: outputURL, policy: existingFileHandling)
        let finalBytes = fileSizeBytes(at: committedURL)
        let reached = finalBytes <= targetBytes

        progress(.determinate(1.0, message: String(localized: "Complete")))

        return TargetSizeCompressionResult(
            outputURL: committedURL,
            outputFormat: outputFormat,
            originalBytes: originalBytes,
            finalBytes: finalBytes,
            targetBytes: targetBytes,
            targetReached: reached,
            iterationsUsed: iterationsUsed,
            finalQuality: nil,
            finalScaleFactor: nil,
            finalVideoBitrateBps: nil,
            finalAudioBitrateBps: winningBudget.bitrateBps,
            note: reached ? nil : String(localized: "Reached minimum audio bitrate floor after \(iterationsUsed) pass(es).")
        )
    }

    // MARK: - Percentage Target Calculation & Unified Size/Share Guidance

    static func targetBytes(forPercentage percent: Double, originalBytes: Int64) -> Int64? {
        guard percent.isFinite, percent >= 5.0, percent <= 95.0, originalBytes > 0 else {
            return nil
        }
        let rawTarget = Int64((Double(originalBytes) * (percent / 100.0)).rounded())
        let floorBytes = min(originalBytes, Int64(16_384))
        return max(floorBytes, min(originalBytes, rawTarget))
    }

    static func guidance(
        for format: FileFormat?,
        outputFormat: FileFormat? = nil,
        fileSizeBytes: Int64? = nil
    ) -> FormatCompressionGuidance {
        let shareTip: String? = {
            guard let bytes = fileSizeBytes, bytes > 0 else { return nil }
            if bytes > 25_000_000 {
                return String(localized: "Tip: Use 25 MB Email or 10 MB Discord for easy sharing.")
            }
            if bytes > 10_000_000 {
                return String(localized: "Tip: Use 10 MB Discord or 50% for messaging apps.")
            }
            if bytes > 5_000_000 {
                return String(localized: "Tip: Under 10 MB; use 5 MB or 50% for faster uploads.")
            }
            return String(localized: "Ready to share on most email and messaging apps.")
        }()

        let resolvedFormat = format ?? outputFormat
        switch resolvedFormat {
        case .wav, .flac, .aiff, .alac, .caf, .au, .wv, .mka:
            return FormatCompressionGuidance(
                kind: .lossless,
                headline: String(localized: "Uncompressed / Lossless Audio"),
                detail: String(localized: "Switching to M4A or Opus typically cuts size by 75–92%. Original files stay untouched."),
                shareTip: shareTip
            )
        case .mp3, .m4a, .aac, .opus, .ogg, .wma, .m4b, .m4r, .ac3, .eac3, .dts:
            return FormatCompressionGuidance(
                kind: .alreadyCompressed,
                headline: String(localized: "Already Compressed Audio"),
                detail: String(localized: "Lower bitrate, target %, or Voice / Podcast mono shrinks further without altering originals."),
                shareTip: shareTip
            )
        case .png, .tiff, .bmp, .psd, .dng, .cr2, .nef, .arw, .raf, .orf, .tga, .ico:
            return FormatCompressionGuidance(
                kind: .compressible,
                headline: String(localized: "High Savings Potential"),
                detail: String(localized: "Converting to JPG, HEIC, or WebP or setting a target % / MB yields large reductions. Originals remain untouched."),
                shareTip: shareTip
            )
        case .jpg, .webp, .heic, .avif, .jxl:
            return FormatCompressionGuidance(
                kind: .alreadyCompressed,
                headline: String(localized: "Already Compressed Image"),
                detail: String(localized: "Use target % / MB or lower quality for smaller shares; originals remain untouched."),
                shareTip: shareTip
            )
        case .mov, .avi, .mkv, .wmv, .flv, .mpg, .asf:
            return FormatCompressionGuidance(
                kind: .compressible,
                headline: String(localized: "Compressible Video"),
                detail: String(localized: "H.264 MP4 or target MB / % reduces bitrate cleanly without modifying originals."),
                shareTip: shareTip
            )
        case .mp4, .webm, .m4v:
            return FormatCompressionGuidance(
                kind: .alreadyCompressed,
                headline: String(localized: "Already Compressed Video"),
                detail: String(localized: "Target MB / % adjusts bitrate and resolution as needed; originals stay untouched."),
                shareTip: shareTip
            )
        case .pdf:
            return FormatCompressionGuidance(
                kind: .compressible,
                headline: String(localized: "Optimizable PDF"),
                detail: String(localized: "Target MB / % recompresses embedded images cleanly without altering the original PDF."),
                shareTip: shareTip
            )
        default:
            return FormatCompressionGuidance(
                kind: .compressible,
                headline: String(localized: "Non-Destructive Optimization"),
                detail: String(localized: "Converted outputs are always saved as new files; original sources are never overwritten."),
                shareTip: shareTip
            )
        }
    }

    // MARK: - Reduction Feedback Formatting

    static func formatReductionFeedback(
        for results: [TargetSizeCompressionResult],
        targetLabel: String
    ) -> TargetSizeReductionFeedback {
        guard let first = results.first else {
            return TargetSizeReductionFeedback(message: "", savedPercentage: nil, isWarning: false)
        }

        if results.count == 1 {
            let beforeStr = ByteCountFormatter.string(fromByteCount: first.originalBytes, countStyle: .file)
            let afterStr = ByteCountFormatter.string(fromByteCount: first.finalBytes, countStyle: .file)
            let savedPct: Int? = first.originalBytes > 0
                ? max(0, Int(((Double(first.originalBytes - first.finalBytes) / Double(first.originalBytes)) * 100.0).rounded()))
                : nil

            var detailParts: [String] = []
            if let pct = savedPct, pct > 0 {
                detailParts.append("-\(pct)%")
            }
            if let bps = first.finalAudioBitrateBps, bps > 0 {
                detailParts.append("\(bps / 1000) kbps")
            }

            var message = String(localized: "Reduced \(beforeStr) → \(afterStr)")
            if !detailParts.isEmpty {
                message += " (\(detailParts.joined(separator: " · ")))"
            }
            if !first.targetReached {
                message += " · " + String(localized: "Minimum floor reached")
            }

            return TargetSizeReductionFeedback(
                message: message,
                savedPercentage: savedPct,
                isWarning: !first.targetReached
            )
        }

        let totalOriginal = results.reduce(Int64(0)) { $0 + max(0, $1.originalBytes) }
        let totalFinal = results.reduce(Int64(0)) { $0 + max(0, $1.finalBytes) }
        let reached = results.filter(\.targetReached).count
        let savedPct: Int? = totalOriginal > 0
            ? max(0, Int(((Double(totalOriginal - totalFinal) / Double(totalOriginal)) * 100.0).rounded()))
            : nil

        var message = String(localized: "Reduced \(results.count) files (\(reached)/\(results.count) within \(targetLabel))")
        if let pct = savedPct, pct > 0 {
            message += " · -\(pct)%"
        }
        return TargetSizeReductionFeedback(
            message: message,
            savedPercentage: savedPct,
            isWarning: reached < results.count
        )
    }

    // MARK: - Helpers

    private static func reserveTargetSizeOutputURL(
        inputURL: URL,
        format: FileFormat,
        directory: URL,
        policy: ExistingFileHandling
    ) throws -> URL {
        let baseName = FileFormat.baseNameByStrippingExtension(from: inputURL) + "_compressed"
        return try OutputReservationCoordinator.reserveUniqueOutputURL(
            directory: directory,
            baseName: baseName,
            extension: format.fileExtension,
            sourceURL: inputURL,
            policy: policy == .overwrite ? .createUnique : policy
        )
    }

    private static func fileSizeBytes(at url: URL) -> Int64 {
        (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.int64Value ?? 0
    }
}
