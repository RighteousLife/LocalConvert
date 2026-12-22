import Foundation
import os.log

// MARK: - Sequential Multi-Step Automation Pipeline Runner

struct PipelineRunResult: Sendable {
    let inputURL: URL
    let outputURL: URL
    let outputFormat: FileFormat
    let executedStepsCount: Int
    let duration: TimeInterval
    let warnings: [String]
}

enum PipelineRunner {
    private static let logger = Logger(subsystem: "com.localconvert.app", category: "PipelineRunner")

    /// Executes an `AutomationPipeline` sequentially on `inputURL` inside an isolated staging folder,
    /// passing intermediate outputs from step N to step N+1, and commits ONLY the final output via LC-001 atomic reservation.
    static func run(
        pipeline: AutomationPipeline,
        inputURL: URL,
        outputDirectory: URL,
        collisionPolicy: ExistingFileHandling = .createUnique,
        progress: @Sendable (Double, String) -> Void = { _, _ in }
    ) async throws -> PipelineRunResult {
        try Task.checkCancellation()
        let startTime = CFAbsoluteTimeGetCurrent()

        guard FileManager.default.fileExists(atPath: inputURL.path) else {
            throw ConversionError.inputFileNotFound(inputURL)
        }
        try OutputReservationCoordinator.validateWritableDirectory(outputDirectory)

        let steps = pipeline.enabledSteps
        guard !steps.isEmpty else {
            throw ConversionError.invalidInput(String(localized: "Pipeline '\(pipeline.name)' has no enabled steps."))
        }

        let stagingRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("localconvert-pipeline-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: stagingRoot, withIntermediateDirectories: true)
        defer {
            try? FileManager.default.removeItem(at: stagingRoot)
        }

        var currentURL = inputURL
        var stripMetadataRequested = false
        var renameTemplate: String? = nil
        var warnings: [String] = []
        let detector = FileDetector()
        var currentFormat: FileFormat = detector.detect(url: inputURL).bestFormat ?? .png

        await MainActor.run {
            LocalConvertIntentSupport.ensureEnginesRegistered(in: .shared)
        }

        for (index, step) in steps.enumerated() {
            try Task.checkCancellation()
            let frac = Double(index) / Double(steps.count)
            progress(frac, String(localized: "Step \(index + 1)/\(steps.count): \(String(localized: String.LocalizationValue(step.kind.rawValue)))"))

            let stepDir = stagingRoot.appendingPathComponent("step-\(index)", isDirectory: true)
            try FileManager.default.createDirectory(at: stepDir, withIntermediateDirectories: true)

            switch step.kind {
            case .stripMetadata:
                stripMetadataRequested = true
                if currentFormat.category == .image {
                    let tempOut = stepDir.appendingPathComponent("stripped.\(currentFormat.fileExtension)")
                    var payload = ImageMetadataEditPayload()
                    payload.policy = .stripAll
                    payload.stripGPS = true
                    payload.stripCamera = true
                    payload.stripRights = true
                    payload.stripEXIF = true
                    payload.stripIPTC = true
                    payload.stripXMP = true
                    _ = try await ImageMetadataInspectorService.writeMetadataAndDPINonDestructively(
                        from: currentURL,
                        to: tempOut,
                        payload: payload,
                        dpi: nil
                    )
                    currentURL = tempOut
                } else if currentFormat == .pdf {
                    let tempOut = stepDir.appendingPathComponent("stripped.pdf")
                    let opts = PDFCompressionOptions(
                        profile: .maximumQuality,
                        strategy: .quartzOptimized,
                        targetDPI: 300,
                        imageQuality: 0.95,
                        imageCodec: .losslessFlate,
                        stripMetadata: true
                    )
                    _ = try await PDFCompressionService.compress(
                        inputURL: currentURL,
                        outputURL: tempOut,
                        options: opts,
                        progress: { _ in }
                    )
                    currentURL = tempOut
                }

            case .resizeImage:
                guard currentFormat.category == .image else {
                    warnings.append("Skipped image resize on non-image input (\(currentFormat.displayName)).")
                    continue
                }
                var cfg = ImageToolboxConfig()
                if step.maxWidth != nil && step.maxHeight == nil {
                    cfg.resizeStrategy = .maxWidth
                } else if step.maxHeight != nil && step.maxWidth == nil {
                    cfg.resizeStrategy = .maxHeight
                } else {
                    cfg.resizeStrategy = .fitInside
                }
                cfg.resizeWidth = step.maxWidth
                cfg.resizeHeight = step.maxHeight
                cfg.preserveAspectRatio = step.preserveAspectRatio
                if stripMetadataRequested {
                    cfg.metadataEdit.policy = .stripAll
                    cfg.metadataEdit.stripGPS = true
                    cfg.metadataEdit.stripEXIF = true
                }

                let res = try await ImageProcessingService.processToFile(
                    inputURL: currentURL,
                    outputFormat: currentFormat,
                    outputDirectory: stepDir,
                    config: cfg,
                    overwriteExisting: false,
                    existingFileHandling: .createUnique,
                    progress: { _ in }
                )
                currentURL = res.outputURL

            case .removeBackground:
                guard currentFormat.category == .image else {
                    warnings.append("Skipped background removal on non-image input (\(currentFormat.displayName)).")
                    continue
                }
                var bgCfg = ImageBackgroundRemovalConfig()
                bgCfg.enabled = true
                bgCfg.fillMode = step.backgroundFillMode
                bgCfg.blurRadius = step.backgroundBlurRadius
                bgCfg.cropToSubjectBounds = step.cropToSubjectBounds
                let targetFmt: FileFormat = (step.backgroundFillMode == .transparent && !FormatCapabilityRegistry.shared.capability(for: currentFormat).supportsTransparency)
                    ? .png
                    : currentFormat

                let cutout = try await VisionBackgroundRemovalEngine.exportCutout(
                    sourceURL: currentURL,
                    outputDirectory: stepDir,
                    outputFormat: targetFmt,
                    config: bgCfg,
                    quality: 0.95,
                    policy: .createUnique,
                    autoSwitchNonAlphaToPNG: true
                )
                currentURL = cutout.outputURL
                currentFormat = cutout.effectiveFormat

            case .convertFormat:
                if let targetMB = step.targetSizeMB, targetMB > 0 {
                    let targetBytes = Int64((targetMB * 1024.0 * 1024.0).rounded())
                    let compressed = try await TargetSizeCompressionCoordinator.compress(
                        inputURL: currentURL,
                        targetBytes: targetBytes,
                        outputDirectory: stepDir,
                        preferredOutputFormat: step.targetFormat,
                        existingFileHandling: .createUnique,
                        progress: { _ in }
                    )
                    currentURL = compressed.outputURL
                    currentFormat = detector.detect(url: currentURL).bestFormat ?? step.targetFormat
                } else if step.targetFormat.category == .image && currentFormat.category == .image {
                    var cfg = ImageToolboxConfig()
                    cfg.quality = max(0.05, min(1.0, step.quality))
                    if stripMetadataRequested {
                        cfg.metadataEdit.policy = .stripAll
                        cfg.metadataEdit.stripGPS = true
                        cfg.metadataEdit.stripEXIF = true
                    }
                    let res = try await ImageProcessingService.processToFile(
                        inputURL: currentURL,
                        outputFormat: step.targetFormat,
                        outputDirectory: stepDir,
                        config: cfg,
                        overwriteExisting: false,
                        existingFileHandling: .createUnique,
                        progress: { _ in }
                    )
                    currentURL = res.outputURL
                    currentFormat = step.targetFormat
                } else {
                    var opts = ConversionOptions.default
                    opts.preserveMetadata = !stripMetadataRequested
                    opts.imageQuality = step.quality
                    opts.overwriteExisting = false
                    let engine = await MainActor.run {
                        ConversionRegistry.shared.findEngine(from: currentFormat, to: step.targetFormat, options: opts)
                    }
                    guard let engine else {
                        throw ConversionError.unsupportedConversion(from: currentFormat, to: step.targetFormat)
                    }
                    let res = try await engine.convert(
                        inputs: [currentURL],
                        to: step.targetFormat,
                        outputDirectory: stepDir,
                        options: opts,
                        progress: { _ in }
                    )
                    currentURL = res.outputURL
                    currentFormat = res.outputFormat
                }

            case .compressPDF:
                guard currentFormat == .pdf else {
                    warnings.append("Skipped PDF compression on non-PDF input (\(currentFormat.displayName)).")
                    continue
                }
                let tempPDFOut = stepDir.appendingPathComponent("compressed.pdf")
                let opts = PDFCompressionOptions(
                    profile: step.pdfProfile,
                    strategy: .quartzOptimized,
                    stripMetadata: stripMetadataRequested
                )
                _ = try await PDFCompressionService.compress(
                    inputURL: currentURL,
                    outputURL: tempPDFOut,
                    options: opts,
                    progress: { _ in }
                )
                currentURL = tempPDFOut

            case .videoAction:
                guard currentFormat.category == .video else {
                    warnings.append("Skipped video tool on non-video input (\(currentFormat.displayName)).")
                    continue
                }
                switch step.videoOperation {
                case .targetSizeCompress:
                    let req = VideoCompressRequest(
                        inputURL: currentURL,
                        outputDirectory: stepDir,
                        codec: .hevcHardware,
                        rateMode: .targetSizeMB,
                        targetSizeMB: max(0.5, step.videoTargetSizeMB),
                        qualityPercent: 72,
                        resolution: .original,
                        audioBitrateKbps: 128,
                        existingFileHandling: .createUnique
                    )
                    let res = try await VideoToolboxEngine.compressVideo(req)
                    currentURL = res.primaryOutputURL
                    currentFormat = .mp4

                case .extractAudio:
                    let req = VideoAudioTrackRequest(
                        videoURL: currentURL,
                        outputDirectory: stepDir,
                        action: .extract,
                        extractFormat: step.audioExtractFormat,
                        replacementAudioURL: nil,
                        replaceTiming: .shortest,
                        mixWithOriginal: false,
                        existingFileHandling: .createUnique
                    )
                    let res = try await VideoToolboxEngine.processAudioTrack(req)
                    currentURL = res.primaryOutputURL
                    currentFormat = detector.detect(url: currentURL).bestFormat ?? .m4a

                case .autoSubtitlesSRT:
                    let cues = try await VideoSubtitleEngine.generateSubtitlesOffline(
                        from: currentURL,
                        localeIdentifier: Locale.current.identifier
                    )
                    let req = VideoSubtitleExportRequest(
                        videoURL: currentURL,
                        outputDirectory: stepDir,
                        cues: cues,
                        mode: .srt,
                        position: .bottom,
                        visualStyle: .minimal,
                        fontSize: .medium,
                        existingFileHandling: .createUnique
                    )
                    let res = try await VideoSubtitleEngine.exportSubtitles(req)
                    currentURL = res.primaryOutputURL
                    currentFormat = .srt
                }

            case .renameOutput:
                renameTemplate = step.filenameTemplate
            }
        }

        try Task.checkCancellation()

        // If no step actually wrote a new temp file (e.g., rename-only or skipped step), stage a safe copy first
        if currentURL.standardizedFileURL == inputURL.standardizedFileURL {
            let fallbackCopy = stagingRoot.appendingPathComponent("final.\(currentFormat.fileExtension)")
            try FileManager.default.copyItem(at: inputURL, to: fallbackCopy)
            currentURL = fallbackCopy
        }

        let finalExt = currentFormat.fileExtension
        let finalStem: String = {
            if let template = renameTemplate, !template.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return OutputManager.expandFilenameStem(
                    template,
                    inputURL: inputURL,
                    outputFormat: currentFormat,
                    presetName: pipeline.name
                )
            }
            return inputURL.deletingPathExtension().lastPathComponent
        }()

        let reservedFinal = try OutputReservationCoordinator.reserveUniqueOutputURL(
            directory: outputDirectory,
            baseName: finalStem,
            extension: finalExt,
            sourceURL: inputURL,
            policy: collisionPolicy
        )

        var reservationReleased = false
        func releaseReservationIfNeeded() {
            if !reservationReleased {
                reservationReleased = true
                OutputReservationCoordinator.releaseReservedOutputURL(reservedFinal)
            }
        }

        do {
            try Task.checkCancellation()
            let committedURL = try OutputReservationCoordinator.moveOrReplaceTempFile(
                currentURL,
                to: reservedFinal,
                policy: collisionPolicy
            )
            reservationReleased = true
            progress(1.0, String(localized: "Pipeline complete"))
            let elapsed = CFAbsoluteTimeGetCurrent() - startTime
            logger.info("Pipeline '\(pipeline.name, privacy: .public)' finished in \(elapsed, format: .fixed(precision: 2))s")
            return PipelineRunResult(
                inputURL: inputURL,
                outputURL: committedURL,
                outputFormat: currentFormat,
                executedStepsCount: steps.count,
                duration: elapsed,
                warnings: warnings
            )
        } catch {
            releaseReservationIfNeeded()
            throw error
        }
    }
}
