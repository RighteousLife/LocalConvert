import Foundation
import AppKit
import CoreGraphics
import ImageIO

// MARK: - Before / After Comparison Model & Service

struct ImageComparisonSnapshot: Sendable {
    let beforeImage: NSImage
    let afterImage: NSImage
    let beforeFormat: String
    let afterFormat: String
    let telemetry: ImageProcessingTelemetry
    let qualityReport: ImageComparisonQualityReport?
}

// MARK: - Live Multi-Codec Comparison Models (Per-Codec Isolated Outcomes)

struct ImageCodecComparisonMetrics: Sendable {
    let outputBytes: Int64
    let originalBytes: Int64
    let compressionDeltaPercent: Double
    let encodingDurationMs: Double
    let outputWidth: Int
    let outputHeight: Int
    let isLossless: Bool
    let thumbnailImage: NSImage?
}

enum ImageCodecComparisonStatus: Sendable {
    case success(ImageCodecComparisonMetrics)
    case unavailable(reason: String)
    case failed(errorMessage: String)

    var isSuccess: Bool {
        if case .success = self { return true }
        return false
    }

    var metrics: ImageCodecComparisonMetrics? {
        if case .success(let m) = self { return m }
        return nil
    }
}

struct ImageCodecComparisonEntry: Identifiable, Sendable {
    let format: FileFormat
    let status: ImageCodecComparisonStatus

    var id: String { format.rawValue }
}

enum ImageCodecComparisonSortOrder: String, CaseIterable, Identifiable, Sendable {
    case `default` = "Default"
    case smallest = "Smallest"
    case fastest = "Fastest"

    var id: String { rawValue }
}

struct ImageCodecComparisonReport: Sendable {
    let sourceURL: URL
    let originalBytes: Int64
    let sourceWidth: Int
    let sourceHeight: Int
    let entries: [ImageCodecComparisonEntry]

    var smallestSuccessfulEntry: ImageCodecComparisonEntry? {
        entries
            .compactMap { entry -> (ImageCodecComparisonEntry, Int64)? in
                guard let m = entry.status.metrics else { return nil }
                return (entry, m.outputBytes)
            }
            .min { $0.1 < $1.1 }?.0
    }

    var fastestSuccessfulEntry: ImageCodecComparisonEntry? {
        entries
            .compactMap { entry -> (ImageCodecComparisonEntry, Double)? in
                guard let m = entry.status.metrics else { return nil }
                return (entry, m.encodingDurationMs)
            }
            .min { $0.1 < $1.1 }?.0
    }

    func sortedEntries(by sortOrder: ImageCodecComparisonSortOrder) -> [ImageCodecComparisonEntry] {
        switch sortOrder {
        case .default:
            return entries
        case .smallest:
            let indexed = Array(entries.enumerated())
            return indexed.sorted { lhs, rhs in
                switch (lhs.element.status.metrics, rhs.element.status.metrics) {
                case let (lm?, rm?):
                    if lm.outputBytes != rm.outputBytes {
                        return lm.outputBytes < rm.outputBytes
                    }
                    return lhs.offset < rhs.offset
                case (_?, nil):
                    return true
                case (nil, _?):
                    return false
                case (nil, nil):
                    return lhs.offset < rhs.offset
                }
            }.map(\.element)
        case .fastest:
            let indexed = Array(entries.enumerated())
            return indexed.sorted { lhs, rhs in
                switch (lhs.element.status.metrics, rhs.element.status.metrics) {
                case let (lm?, rm?):
                    if lm.encodingDurationMs != rm.encodingDurationMs {
                        return lm.encodingDurationMs < rm.encodingDurationMs
                    }
                    return lhs.offset < rhs.offset
                case (_?, nil):
                    return true
                case (nil, _?):
                    return false
                case (nil, nil):
                    return lhs.offset < rhs.offset
                }
            }.map(\.element)
        }
    }
}

// MARK: - Target-Size Multi-Codec Selection Models

struct ImageTargetSizeSelectionRequest: Sendable {
    let sourceURL: URL
    let codecs: [FileFormat]
    let targetBytes: Int64
    let config: ImageToolboxConfig
    let minQuality: Double
    let maxQuality: Double
    let maxQualityIterations: Int
    let downscaleFactors: [Double]
    let minDimension: Int
    let thumbnailMaxDimension: Int
    let ssimMaxDimension: Int

    init(
        sourceURL: URL,
        codecs: [FileFormat] = ImageComparisonService.defaultComparisonCodecs,
        targetBytes: Int64,
        config: ImageToolboxConfig = ImageToolboxConfig(),
        minQuality: Double = 0.35,
        maxQuality: Double = 0.95,
        maxQualityIterations: Int = 4,
        downscaleFactors: [Double] = [0.80, 0.65, 0.50, 0.35],
        minDimension: Int = 32,
        thumbnailMaxDimension: Int = 240,
        ssimMaxDimension: Int = 512
    ) {
        self.sourceURL = sourceURL
        self.codecs = codecs
        self.targetBytes = max(1, targetBytes)
        self.config = config
        let clampedMax = max(0.05, min(1.0, maxQuality))
        let clampedMin = max(0.05, min(clampedMax, minQuality))
        self.minQuality = clampedMin
        self.maxQuality = clampedMax
        self.maxQualityIterations = max(1, min(4, maxQualityIterations))
        self.downscaleFactors = downscaleFactors
            .filter { $0.isFinite && $0 > 0.0 && $0 < 1.0 }
            .sorted(by: >)
        self.minDimension = max(1, minDimension)
        self.thumbnailMaxDimension = max(32, min(512, thumbnailMaxDimension))
        self.ssimMaxDimension = max(64, min(1024, ssimMaxDimension))
    }
}

struct ImageTargetSizeCandidateMetrics: Sendable {
    let outputBytes: Int64
    let targetBytes: Int64
    let originalBytes: Int64
    let targetMet: Bool
    let bytesDeltaFromTarget: Int64
    let chosenQuality: Double
    let scaleFactor: Double
    let outputWidth: Int
    let outputHeight: Int
    let isLossless: Bool
    let ssim: Double?
    let ssimUnavailableReason: String?
    let encodingDurationMs: Double
    let qualityIterations: Int
    let downscaleAttempted: Bool
    let qualityProbes: [Double]
    let thumbnailImage: NSImage?

    var isDownscaled: Bool {
        scaleFactor < 0.999
    }

    var pixelCount: Int {
        outputWidth * outputHeight
    }
}

enum ImageTargetSizeCandidateStatus: Sendable {
    case success(ImageTargetSizeCandidateMetrics)
    case unavailable(reason: String)
    case failed(errorMessage: String)

    var isSuccess: Bool {
        if case .success = self { return true }
        return false
    }

    var metrics: ImageTargetSizeCandidateMetrics? {
        if case .success(let m) = self { return m }
        return nil
    }
}

struct ImageTargetSizeCandidate: Identifiable, Sendable {
    let format: FileFormat
    let status: ImageTargetSizeCandidateStatus

    var id: String { format.rawValue }
}

struct ImageTargetSizeRecommendation: Sendable {
    let candidate: ImageTargetSizeCandidate
    let targetMet: Bool
    let metrics: ImageTargetSizeCandidateMetrics
    let reason: String
}

struct ImageTargetSizeComparisonReport: Sendable {
    let sourceURL: URL
    let targetBytes: Int64
    let originalBytes: Int64
    let sourceWidth: Int
    let sourceHeight: Int
    let candidates: [ImageTargetSizeCandidate]
    let rankedCandidates: [ImageTargetSizeCandidate]
    let recommendation: ImageTargetSizeRecommendation?
    let ssimPolicyDescription: String
}

/// Manages cancellable multi-codec comparison runs with monotonic generation-token
/// and source-URL identity guards so late-completing tasks from prior sources or
/// dismissed views can never overwrite active UI state.
@MainActor
final class ImageCodecComparisonController: ObservableObject {
    typealias Evaluator = @Sendable (URL, [FileFormat], ImageToolboxConfig) async throws -> ImageCodecComparisonReport
    typealias TargetSizeEvaluator = @Sendable (ImageTargetSizeSelectionRequest) async throws -> ImageTargetSizeComparisonReport

    @Published var sortOrder: ImageCodecComparisonSortOrder = .default
    @Published private(set) var report: ImageCodecComparisonReport? = nil
    @Published private(set) var isComparing: Bool = false
    @Published private(set) var errorMessage: String? = nil

    @Published private(set) var targetSizeReport: ImageTargetSizeComparisonReport? = nil
    @Published private(set) var isSelectingForTargetSize: Bool = false
    @Published private(set) var targetSizeErrorMessage: String? = nil

    private(set) var generationToken: UInt64 = 0
    private(set) var activeSourceURL: URL? = nil
    private(set) var activeTargetBytes: Int64? = nil
    private var activeTask: Task<Void, Never>? = nil
    private var activeTargetTask: Task<Void, Never>? = nil
    private let evaluator: Evaluator
    private let targetSizeEvaluator: TargetSizeEvaluator

    init(
        evaluator: @escaping Evaluator = { url, codecs, config in
            try await ImageComparisonService.compareCodecs(
                sourceURL: url,
                codecs: codecs,
                config: config
            )
        },
        targetSizeEvaluator: @escaping TargetSizeEvaluator = { request in
            try await ImageComparisonService.selectCodecForTargetSize(request: request)
        }
    ) {
        self.evaluator = evaluator
        self.targetSizeEvaluator = targetSizeEvaluator
    }

    func handleSourceChange(to newSourceURL: URL?) {
        let normalized = newSourceURL?.standardizedFileURL
        guard normalized != activeSourceURL else { return }
        generationToken &+= 1
        activeSourceURL = normalized
        activeTargetBytes = nil
        activeTask?.cancel()
        activeTask = nil
        activeTargetTask?.cancel()
        activeTargetTask = nil
        report = nil
        errorMessage = nil
        isComparing = false
        targetSizeReport = nil
        targetSizeErrorMessage = nil
        isSelectingForTargetSize = false
    }

    func cancelAndInvalidate() {
        generationToken &+= 1
        activeTask?.cancel()
        activeTask = nil
        activeTargetTask?.cancel()
        activeTargetTask = nil
        isComparing = false
        isSelectingForTargetSize = false
    }

    func cancelTargetSizeSelection() {
        generationToken &+= 1
        activeTargetTask?.cancel()
        activeTargetTask = nil
        isSelectingForTargetSize = false
    }

    func startComparison(
        sourceURL: URL,
        codecs: [FileFormat],
        config: ImageToolboxConfig
    ) {
        let normalized = sourceURL.standardizedFileURL
        generationToken &+= 1
        let requestToken = generationToken
        activeSourceURL = normalized
        activeTask?.cancel()
        activeTargetTask?.cancel()
        activeTargetTask = nil
        isSelectingForTargetSize = false
        isComparing = true
        errorMessage = nil

        let runEvaluator = evaluator
        activeTask = Task { [weak self] in
            do {
                let result = try await runEvaluator(normalized, codecs, config)
                guard !Task.isCancelled else { return }
                await MainActor.run { [weak self] in
                    guard let self,
                          self.generationToken == requestToken,
                          self.activeSourceURL == normalized else {
                        return
                    }
                    self.report = result
                    self.isComparing = false
                    self.activeTask = nil
                }
            } catch is CancellationError {
                await MainActor.run { [weak self] in
                    guard let self, self.generationToken == requestToken else { return }
                    self.isComparing = false
                    self.activeTask = nil
                }
            } catch {
                await MainActor.run { [weak self] in
                    guard let self,
                          self.generationToken == requestToken,
                          self.activeSourceURL == normalized else {
                        return
                    }
                    self.errorMessage = ErrorDetailsFormatter.sanitize(error.localizedDescription)
                    self.isComparing = false
                    self.activeTask = nil
                }
            }
        }
    }

    func startTargetSizeSelection(
        sourceURL: URL,
        codecs: [FileFormat],
        targetBytes: Int64,
        config: ImageToolboxConfig,
        minQuality: Double = 0.35,
        maxQuality: Double = 0.95
    ) {
        let normalized = sourceURL.standardizedFileURL
        let clampedTarget = max(1, targetBytes)
        generationToken &+= 1
        let requestToken = generationToken
        activeSourceURL = normalized
        activeTargetBytes = clampedTarget
        activeTask?.cancel()
        activeTask = nil
        activeTargetTask?.cancel()
        isComparing = false
        isSelectingForTargetSize = true
        targetSizeErrorMessage = nil

        let request = ImageTargetSizeSelectionRequest(
            sourceURL: normalized,
            codecs: codecs,
            targetBytes: clampedTarget,
            config: config,
            minQuality: minQuality,
            maxQuality: maxQuality
        )
        let runTargetEvaluator = targetSizeEvaluator
        activeTargetTask = Task { [weak self] in
            do {
                let result = try await runTargetEvaluator(request)
                guard !Task.isCancelled else { return }
                await MainActor.run { [weak self] in
                    guard let self,
                          self.generationToken == requestToken,
                          self.activeSourceURL == normalized,
                          self.activeTargetBytes == clampedTarget else {
                        return
                    }
                    self.targetSizeReport = result
                    self.isSelectingForTargetSize = false
                    self.activeTargetTask = nil
                }
            } catch is CancellationError {
                await MainActor.run { [weak self] in
                    guard let self, self.generationToken == requestToken else { return }
                    self.isSelectingForTargetSize = false
                    self.activeTargetTask = nil
                }
            } catch {
                await MainActor.run { [weak self] in
                    guard let self,
                          self.generationToken == requestToken,
                          self.activeSourceURL == normalized,
                          self.activeTargetBytes == clampedTarget else {
                        return
                    }
                    self.targetSizeErrorMessage = ErrorDetailsFormatter.sanitize(error.localizedDescription)
                    self.isSelectingForTargetSize = false
                    self.activeTargetTask = nil
                }
            }
        }
    }
}

enum ImageComparisonService {

    static let defaultComparisonCodecs: [FileFormat] = [.jxl, .webp, .heic, .avif, .png, .jpg]

    /// Generates an authentic, non-destructive Before/After comparison by running the actual Image Toolbox
    /// pipeline in memory (using actual encoded output bytes for the "After" view) plus objective quality metrics.
    static func buildComparison(
        sourceURL: URL,
        outputFormat: FileFormat,
        config: ImageToolboxConfig
    ) async throws -> ImageComparisonSnapshot {
        let decodedBefore = try await ImageProcessingService.decodeInputImage(url: sourceURL)
        let beforeNS = NSImage(
            cgImage: decodedBefore.cgImage,
            size: NSSize(width: decodedBefore.cgImage.width, height: decodedBefore.cgImage.height)
        )

        let afterResult = try await ImageProcessingService.processInMemory(
            url: sourceURL,
            outputFormat: outputFormat,
            config: config,
            previewMaxDimension: nil
        )
        let afterNS = NSImage(
            cgImage: afterResult.previewCGImage,
            size: NSSize(width: afterResult.previewCGImage.width, height: afterResult.previewCGImage.height)
        )

        let qualityReport = ImageQualityMetricsService.analyze(
            reference: decodedBefore.cgImage,
            candidate: afterResult.previewCGImage
        )

        return ImageComparisonSnapshot(
            beforeImage: beforeNS,
            afterImage: afterNS,
            beforeFormat: decodedBefore.format?.shortExtensionLabel ?? sourceURL.pathExtension.uppercased(),
            afterFormat: outputFormat.shortExtensionLabel,
            telemetry: afterResult.telemetry,
            qualityReport: qualityReport
        )
    }

    /// Compares multiple codecs on the exact same decoded source image using the authoritative
    /// `ImageProcessor.encodeToMemory` pipeline. Each codec is evaluated inside its own `autoreleasepool`
    /// with an independent status (`success` / `unavailable` / `failed`) so an unavailable optional codec
    /// never invalidates or discards the rest of the report.
    static func compareCodecs(
        sourceURL: URL,
        codecs: [FileFormat] = defaultComparisonCodecs,
        config: ImageToolboxConfig = ImageToolboxConfig(),
        thumbnailMaxDimension: Int = 240
    ) async throws -> ImageCodecComparisonReport {
        try Task.checkCancellation()

        // Decode once and apply any active non-destructive visual transforms once.
        let prepared = try await ImageProcessingService.processInMemory(
            url: sourceURL,
            outputFormat: .png,
            config: config,
            previewMaxDimension: nil,
            encodeOutput: false
        )
        try Task.checkCancellation()

        let baseCG = prepared.previewCGImage
        let originalBytes = prepared.telemetry.originalBytes
        let preserveMeta = (config.metadataEdit.policy != .stripAll) || config.dpiConfig.enabled
        let clampedThumbMax = max(32, min(512, thumbnailMaxDimension))

        var entries: [ImageCodecComparisonEntry] = []
        entries.reserveCapacity(codecs.count)

        for codec in codecs {
            try Task.checkCancellation()

            let cap = FormatCapabilityRegistry.shared.capability(for: codec)
            guard cap.canWrite else {
                entries.append(
                    ImageCodecComparisonEntry(
                        format: codec,
                        status: .unavailable(
                            reason: cap.limitationNote ?? String(localized: "\(codec.shortExtensionLabel) encoding is not available on this macOS host.")
                        )
                    )
                )
                continue
            }

            let entry: ImageCodecComparisonEntry = autoreleasepool {
                let isLossless: Bool = {
                    if [.png, .tiff, .bmp, .tga].contains(codec) { return true }
                    if codec == .webp { return config.webpLossless || config.compressionProfile.prefersLossless }
                    if codec == .jxl { return config.jxlLossless || config.compressionProfile.prefersLossless }
                    return false
                }()

                let startTime = CFAbsoluteTimeGetCurrent()
                do {
                    let encodedData = try ImageProcessor.encodeToMemory(
                        cgImage: baseCG,
                        format: codec,
                        quality: config.quality,
                        lossless: isLossless,
                        sourceProperties: nil,
                        preserveMetadata: preserveMeta,
                        jxlEffort: config.jxlEffort,
                        jxlBitDepth: config.jxlBitDepth,
                        jxlDistance: config.jxlDistance
                    )
                    let durationMs = max(0.0, (CFAbsoluteTimeGetCurrent() - startTime) * 1000.0)
                    let outBytes = Int64(encodedData.count)
                    let deltaPct: Double = originalBytes > 0
                        ? ((Double(outBytes) - Double(originalBytes)) / Double(originalBytes)) * 100.0
                        : 0.0

                    let thumbNS = decodeBoundedThumbnail(
                        data: encodedData,
                        format: codec,
                        fallback: baseCG,
                        maxDimension: clampedThumbMax
                    )

                    return ImageCodecComparisonEntry(
                        format: codec,
                        status: .success(
                            ImageCodecComparisonMetrics(
                                outputBytes: outBytes,
                                originalBytes: originalBytes,
                                compressionDeltaPercent: deltaPct,
                                encodingDurationMs: durationMs,
                                outputWidth: baseCG.width,
                                outputHeight: baseCG.height,
                                isLossless: isLossless,
                                thumbnailImage: thumbNS
                            )
                        )
                    )
                } catch {
                    return ImageCodecComparisonEntry(
                        format: codec,
                        status: .failed(errorMessage: ErrorDetailsFormatter.sanitize(error.localizedDescription))
                    )
                }
            }
            entries.append(entry)
        }

        try Task.checkCancellation()

        return ImageCodecComparisonReport(
            sourceURL: sourceURL,
            originalBytes: originalBytes,
            sourceWidth: baseCG.width,
            sourceHeight: baseCG.height,
            entries: entries
        )
    }

    private static func decodeCGImage(
        data: Data,
        format: FileFormat,
        maxDimension: Int?
    ) -> CGImage? {
        if format == .jxl {
            return try? JPEGXLCodec.decode(data: data, prefer16Bit: false, decodeAllFrames: false).primaryImage
        }
        guard let src = CGImageSourceCreateWithData(data as CFData, nil) else {
            return nil
        }
        if let maxDimension {
            let opts: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceThumbnailMaxPixelSize: maxDimension,
                kCGImageSourceCreateThumbnailWithTransform: true
            ]
            return CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary)
                ?? CGImageSourceCreateImageAtIndex(src, 0, nil)
        }
        return CGImageSourceCreateImageAtIndex(src, 0, nil)
    }

    private static func decodeBoundedThumbnail(
        data: Data,
        format: FileFormat,
        fallback: CGImage,
        maxDimension: Int
    ) -> NSImage? {
        let decodedCG = decodeCGImage(data: data, format: format, maxDimension: maxDimension)
        let source = decodedCG ?? fallback
        let longest = max(source.width, source.height)
        let finalCG: CGImage
        if longest > maxDimension {
            let scale = Double(maxDimension) / Double(longest)
            let tw = max(1, Int((Double(source.width) * scale).rounded()))
            let th = max(1, Int((Double(source.height) * scale).rounded()))
            finalCG = (try? ImageProcessor.resampleCGImage(source, width: tw, height: th, method: .bilinear)) ?? source
        } else {
            finalCG = source
        }
        return NSImage(cgImage: finalCG, size: NSSize(width: finalCG.width, height: finalCG.height))
    }

    // MARK: - Target-Size Multi-Codec Selector (Bounded Monotonic Search + Deterministic Ranking)

    private struct EncodedAttempt {
        let data: Data
        let bytes: Int64
        let quality: Double
        let scaleFactor: Double
        let width: Int
        let height: Int
        let durationMs: Double
        let targetMet: Bool
    }

    /// Deterministically ranks target-size candidates with a strictly transitive comparator:
    /// - Target-met candidates always precede target-unmet candidates, which always precede unavailable/failed.
    /// - Target-met: highest `scaleFactor` -> highest pixel count -> highest SSIM (when all successes provide SSIM) or `chosenQuality` -> smallest `outputBytes` -> fastest encode -> canonical `format.rawValue`.
    /// - Target-unmet: smallest excess over `targetBytes` -> highest `scaleFactor` -> highest pixel count -> highest SSIM/quality -> smallest `outputBytes` -> fastest encode -> canonical `format.rawValue`.
    static func rankTargetSizeCandidates(_ candidates: [ImageTargetSizeCandidate]) -> [ImageTargetSizeCandidate] {
        let allSuccessesHaveSSIM = candidates.compactMap(\.status.metrics).allSatisfy { $0.ssim != nil }

        return candidates.sorted { lhs, rhs in
            switch (lhs.status.metrics, rhs.status.metrics) {
            case let (lm?, rm?):
                if lm.targetMet != rm.targetMet {
                    return lm.targetMet
                }
                if !lm.targetMet {
                    let lExcess = lm.outputBytes - lm.targetBytes
                    let rExcess = rm.outputBytes - rm.targetBytes
                    if lExcess != rExcess {
                        return lExcess < rExcess
                    }
                }
                if abs(lm.scaleFactor - rm.scaleFactor) > 1e-6 {
                    return lm.scaleFactor > rm.scaleFactor
                }
                if lm.pixelCount != rm.pixelCount {
                    return lm.pixelCount > rm.pixelCount
                }
                if allSuccessesHaveSSIM, let ls = lm.ssim, let rs = rm.ssim, abs(ls - rs) > 1e-9 {
                    return ls > rs
                }
                if abs(lm.chosenQuality - rm.chosenQuality) > 1e-6 {
                    return lm.chosenQuality > rm.chosenQuality
                }
                if lm.outputBytes != rm.outputBytes {
                    return lm.outputBytes < rm.outputBytes
                }
                if abs(lm.encodingDurationMs - rm.encodingDurationMs) > 1e-6 {
                    return lm.encodingDurationMs < rm.encodingDurationMs
                }
                return lhs.format.rawValue < rhs.format.rawValue
            case (_?, nil):
                return true
            case (nil, _?):
                return false
            case (nil, nil):
                return lhs.format.rawValue < rhs.format.rawValue
            }
        }
    }

    /// Selects the optimal codec/quality/resolution combination for a target byte budget.
    /// Decodes the source once, uses at most 4 monotonic quality probes per codec, enters downscaling
    /// only after the quality floor fails to satisfy `targetBytes`, and releases non-winning encoded buffers immediately.
    static func selectCodecForTargetSize(
        request: ImageTargetSizeSelectionRequest
    ) async throws -> ImageTargetSizeComparisonReport {
        try Task.checkCancellation()

        let prepared = try await ImageProcessingService.processInMemory(
            url: request.sourceURL,
            outputFormat: .png,
            config: request.config,
            previewMaxDimension: nil,
            encodeOutput: false
        )
        try Task.checkCancellation()

        let baseCG = prepared.previewCGImage
        let originalBytes = prepared.telemetry.originalBytes
        let preserveMeta = (request.config.metadataEdit.policy != .stripAll) || request.config.dpiConfig.enabled
        let policyDescription = "sRGB RGBA8 premultipliedLast"

        var candidates: [ImageTargetSizeCandidate] = []
        candidates.reserveCapacity(request.codecs.count)

        for codec in request.codecs {
            try Task.checkCancellation()

            let cap = FormatCapabilityRegistry.shared.capability(for: codec)
            guard cap.canWrite else {
                candidates.append(
                    ImageTargetSizeCandidate(
                        format: codec,
                        status: .unavailable(
                            reason: cap.limitationNote ?? String(localized: "\(codec.shortExtensionLabel) encoding is not available on this macOS host.")
                        )
                    )
                )
                continue
            }

            let candidate = try evaluateCodecForTargetSize(
                codec: codec,
                baseCG: baseCG,
                originalBytes: originalBytes,
                preserveMeta: preserveMeta,
                request: request
            )
            candidates.append(candidate)
        }

        try Task.checkCancellation()
        let ranked = rankTargetSizeCandidates(candidates)
        let recommendation: ImageTargetSizeRecommendation? = ranked.first.flatMap { top in
            guard let m = top.status.metrics else { return nil }
            let reason: String
            if m.targetMet {
                reason = m.isDownscaled
                    ? "Meets target size with downscaled resolution (\(m.outputWidth)×\(m.outputHeight))."
                    : "Meets target size at full resolution."
            } else {
                reason = "No codec met the target size; closest candidate exceeds target by \(m.bytesDeltaFromTarget) bytes."
            }
            return ImageTargetSizeRecommendation(
                candidate: top,
                targetMet: m.targetMet,
                metrics: m,
                reason: reason
            )
        }

        return ImageTargetSizeComparisonReport(
            sourceURL: request.sourceURL,
            targetBytes: request.targetBytes,
            originalBytes: originalBytes,
            sourceWidth: baseCG.width,
            sourceHeight: baseCG.height,
            candidates: candidates,
            rankedCandidates: ranked,
            recommendation: recommendation,
            ssimPolicyDescription: policyDescription
        )
    }

    private static func evaluateCodecForTargetSize(
        codec: FileFormat,
        baseCG: CGImage,
        originalBytes: Int64,
        preserveMeta: Bool,
        request: ImageTargetSizeSelectionRequest
    ) throws -> ImageTargetSizeCandidate {
        let isLosslessOnly = [.png, .tiff, .bmp, .tga].contains(codec)
        let configRequestsLossless: Bool = {
            if codec == .webp { return request.config.webpLossless || request.config.compressionProfile.prefersLossless }
            if codec == .jxl { return request.config.jxlLossless || request.config.compressionProfile.prefersLossless }
            return isLosslessOnly
        }()
        let isLossless = isLosslessOnly || configRequestsLossless

        var qualityProbes: [Double] = []
        var bestAttempt: EncodedAttempt? = nil
        var downscaleAttempted = false
        var lastError: Error? = nil

        func encodeSingle(cg: CGImage, scale: Double, quality: Double, lossless: Bool) -> EncodedAttempt? {
            var encoded: Data?
            let startTime = CFAbsoluteTimeGetCurrent()
            do {
                encoded = try ImageProcessor.encodeToMemory(
                    cgImage: cg,
                    format: codec,
                    quality: quality,
                    lossless: lossless,
                    sourceProperties: nil,
                    preserveMetadata: preserveMeta,
                    jxlEffort: request.config.jxlEffort,
                    jxlBitDepth: request.config.jxlBitDepth,
                    jxlDistance: lossless ? 0.0 : max(0.0, (1.0 - quality) * 10.0)
                )
            } catch {
                lastError = error
                encoded = nil
                return nil
            }
            guard let data = encoded else { return nil }
            let durationMs = max(0.0, (CFAbsoluteTimeGetCurrent() - startTime) * 1000.0)
            let bytes = Int64(data.count)
            let met = bytes <= request.targetBytes
            encoded = nil
            return EncodedAttempt(
                data: data,
                bytes: bytes,
                quality: quality,
                scaleFactor: scale,
                width: cg.width,
                height: cg.height,
                durationMs: durationMs,
                targetMet: met
            )
        }

        func consider(_ attempt: EncodedAttempt) {
            if let existing = bestAttempt {
                if attempt.targetMet && !existing.targetMet {
                    bestAttempt = attempt
                } else if attempt.targetMet && existing.targetMet {
                    if abs(attempt.scaleFactor - existing.scaleFactor) > 1e-6 {
                        if attempt.scaleFactor > existing.scaleFactor { bestAttempt = attempt }
                    } else if attempt.quality > existing.quality + 1e-6 {
                        bestAttempt = attempt
                    } else if abs(attempt.quality - existing.quality) <= 1e-6 && attempt.bytes < existing.bytes {
                        bestAttempt = attempt
                    }
                } else if !attempt.targetMet && !existing.targetMet {
                    if attempt.bytes < existing.bytes {
                        bestAttempt = attempt
                    }
                }
            } else {
                bestAttempt = attempt
            }
        }

        if isLossless {
            try Task.checkCancellation()
            qualityProbes.append(1.0)
            if let attempt = encodeSingle(cg: baseCG, scale: 1.0, quality: 1.0, lossless: true) {
                consider(attempt)
            }
        } else {
            let low = request.minQuality
            let high = request.maxQuality
            let maxIter = request.maxQualityIterations

            // Probe 1: highest quality. If it already satisfies targetBytes, keep it immediately.
            try Task.checkCancellation()
            qualityProbes.append(high)
            if let highAttempt = encodeSingle(cg: baseCG, scale: 1.0, quality: high, lossless: false) {
                consider(highAttempt)
            }

            if bestAttempt?.targetMet != true && maxIter >= 2 && high - low > 1e-4 {
                // Probe 2: quality floor. Only continue binary search if floor fits; otherwise move to downscaling.
                try Task.checkCancellation()
                qualityProbes.append(low)
                if let lowAttempt = encodeSingle(cg: baseCG, scale: 1.0, quality: low, lossless: false) {
                    consider(lowAttempt)
                }

                if bestAttempt?.targetMet == true && maxIter > 2 {
                    var lo = low
                    var hi = high
                    for _ in 2..<maxIter {
                        try Task.checkCancellation()
                        let mid = (lo + hi) * 0.5
                        qualityProbes.append(mid)
                        if let midAttempt = encodeSingle(cg: baseCG, scale: 1.0, quality: mid, lossless: false) {
                            consider(midAttempt)
                            if midAttempt.targetMet {
                                lo = mid
                            } else {
                                hi = mid
                            }
                        } else {
                            break
                        }
                    }
                }
            }
        }

        // Enter downscale stage ONLY after the configured quality floor cannot satisfy targetBytes.
        if bestAttempt?.targetMet != true && bestAttempt != nil {
            for factor in request.downscaleFactors {
                try Task.checkCancellation()
                let tw = Int((Double(baseCG.width) * factor).rounded())
                let th = Int((Double(baseCG.height) * factor).rounded())
                guard tw >= request.minDimension && th >= request.minDimension,
                      tw < baseCG.width || th < baseCG.height else {
                    continue
                }
                downscaleAttempted = true
                let scaledCG: CGImage? = autoreleasepool {
                    try? ImageProcessor.resampleCGImage(baseCG, width: tw, height: th, method: .lanczos)
                }
                guard let scaled = scaledCG else { continue }
                let probeQuality = isLossless ? 1.0 : request.minQuality
                let attempt = autoreleasepool {
                    encodeSingle(cg: scaled, scale: factor, quality: probeQuality, lossless: isLossless)
                }
                if let attempt {
                    consider(attempt)
                    if attempt.targetMet {
                        break
                    }
                }
            }
        }

        guard let winning = bestAttempt else {
            let errMsg = lastError.map { ErrorDetailsFormatter.sanitize($0.localizedDescription) }
                ?? String(localized: "Encoding failed for \(codec.shortExtensionLabel).")
            return ImageTargetSizeCandidate(format: codec, status: .failed(errorMessage: errMsg))
        }

        // Compute SSIM & thumbnail, then release winning encoded Data immediately.
        var winningData: Data? = winning.data
        let (ssimValue, ssimReason, thumbNS): (Double?, String?, NSImage?) = autoreleasepool {
            guard let data = winningData else {
                return (nil, "Encoded output buffer unavailable.", nil)
            }
            let decodedForSSIM = decodeCGImage(data: data, format: codec, maxDimension: nil)
            let ssim: Double?
            let reason: String?
            if let decodedForSSIM {
                if let qr = ImageQualityMetricsService.analyze(
                    reference: baseCG,
                    candidate: decodedForSSIM,
                    maxComparisonDimension: request.ssimMaxDimension
                ) {
                    ssim = qr.ssim
                    reason = nil
                } else {
                    ssim = nil
                    reason = "SSIM metric computation unavailable for this image."
                }
            } else {
                ssim = nil
                reason = "Decoded output unavailable for SSIM measurement."
            }

            let thumb = decodeBoundedThumbnail(
                data: data,
                format: codec,
                fallback: baseCG,
                maxDimension: request.thumbnailMaxDimension
            )
            return (ssim, reason, thumb)
        }
        winningData = nil

        let metrics = ImageTargetSizeCandidateMetrics(
            outputBytes: winning.bytes,
            targetBytes: request.targetBytes,
            originalBytes: originalBytes,
            targetMet: winning.targetMet,
            bytesDeltaFromTarget: winning.bytes - request.targetBytes,
            chosenQuality: winning.quality,
            scaleFactor: winning.scaleFactor,
            outputWidth: winning.width,
            outputHeight: winning.height,
            isLossless: isLossless,
            ssim: ssimValue,
            ssimUnavailableReason: ssimReason,
            encodingDurationMs: winning.durationMs,
            qualityIterations: qualityProbes.count,
            downscaleAttempted: downscaleAttempted,
            qualityProbes: qualityProbes,
            thumbnailImage: thumbNS
        )
        return ImageTargetSizeCandidate(format: codec, status: .success(metrics))
    }
}
