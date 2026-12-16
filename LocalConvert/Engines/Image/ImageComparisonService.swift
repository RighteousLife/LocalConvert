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

/// Manages cancellable multi-codec comparison runs with monotonic generation-token
/// and source-URL identity guards so late-completing tasks from prior sources or
/// dismissed views can never overwrite active UI state.
@MainActor
final class ImageCodecComparisonController: ObservableObject {
    typealias Evaluator = @Sendable (URL, [FileFormat], ImageToolboxConfig) async throws -> ImageCodecComparisonReport

    @Published var sortOrder: ImageCodecComparisonSortOrder = .default
    @Published private(set) var report: ImageCodecComparisonReport? = nil
    @Published private(set) var isComparing: Bool = false
    @Published private(set) var errorMessage: String? = nil

    private(set) var generationToken: UInt64 = 0
    private(set) var activeSourceURL: URL? = nil
    private var activeTask: Task<Void, Never>? = nil
    private let evaluator: Evaluator

    init(
        evaluator: @escaping Evaluator = { url, codecs, config in
            try await ImageComparisonService.compareCodecs(
                sourceURL: url,
                codecs: codecs,
                config: config
            )
        }
    ) {
        self.evaluator = evaluator
    }

    func handleSourceChange(to newSourceURL: URL?) {
        let normalized = newSourceURL?.standardizedFileURL
        guard normalized != activeSourceURL else { return }
        generationToken &+= 1
        activeSourceURL = normalized
        activeTask?.cancel()
        activeTask = nil
        report = nil
        errorMessage = nil
        isComparing = false
    }

    func cancelAndInvalidate() {
        generationToken &+= 1
        activeTask?.cancel()
        activeTask = nil
        isComparing = false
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

    private static func decodeBoundedThumbnail(
        data: Data,
        format: FileFormat,
        fallback: CGImage,
        maxDimension: Int
    ) -> NSImage? {
        let decodedCG: CGImage?
        if format == .jxl {
            decodedCG = try? JPEGXLCodec.decode(data: data, prefer16Bit: false, decodeAllFrames: false).primaryImage
        } else if let src = CGImageSourceCreateWithData(data as CFData, nil) {
            let opts: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceThumbnailMaxPixelSize: maxDimension,
                kCGImageSourceCreateThumbnailWithTransform: true
            ]
            decodedCG = CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary)
                ?? CGImageSourceCreateImageAtIndex(src, 0, nil)
        } else {
            decodedCG = nil
        }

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
}
