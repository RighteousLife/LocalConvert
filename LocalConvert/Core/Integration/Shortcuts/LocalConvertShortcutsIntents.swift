import Foundation
import AppIntents
import UniformTypeIdentifiers

// MARK: - Automation Pipeline AppEntity & EntityStringQuery

struct AutomationPipelineEntity: AppEntity, Sendable, Equatable, Hashable {
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Automation Pipeline"
    static let defaultQuery = AutomationPipelineEntityQuery()

    let id: UUID
    let name: String
    let summary: String

    var displayRepresentation: DisplayRepresentation {
        let subtitle = summary.isEmpty
            ? LocalizedStringResource("Multi-step workflow")
            : LocalizedStringResource(stringLiteral: summary)
        return DisplayRepresentation(
            title: LocalizedStringResource(stringLiteral: name),
            subtitle: subtitle
        )
    }

    init(pipeline: AutomationPipeline) {
        self.id = pipeline.id
        self.name = pipeline.name
        self.summary = pipeline.stepSummaryText
    }
}

struct AutomationPipelineEntityQuery: EntityStringQuery {
    private let pipelinesProvider: @Sendable () async -> [AutomationPipeline]

    init() {
        self.pipelinesProvider = {
            await MainActor.run {
                PipelineManager.shared.pipelines
            }
        }
    }

    init(pipelinesProvider: @escaping @Sendable () async -> [AutomationPipeline]) {
        self.pipelinesProvider = pipelinesProvider
    }

    func entities(for identifiers: [UUID]) async throws -> [AutomationPipelineEntity] {
        let pipelines = await pipelinesProvider()
        var byID: [UUID: AutomationPipeline] = [:]
        for pipe in pipelines where byID[pipe.id] == nil {
            byID[pipe.id] = pipe
        }
        return identifiers.compactMap { byID[$0].map(AutomationPipelineEntity.init(pipeline:)) }
    }

    func suggestedEntities() async throws -> [AutomationPipelineEntity] {
        let pipelines = await pipelinesProvider()
        return pipelines.map(AutomationPipelineEntity.init(pipeline:))
    }

    func entities(matching string: String) async throws -> [AutomationPipelineEntity] {
        let pipelines = await pipelinesProvider()
        let q = string.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else {
            return pipelines.map(AutomationPipelineEntity.init(pipeline:))
        }
        return pipelines.filter { pipe in
            pipe.name.localizedCaseInsensitiveContains(q)
                || pipe.description.localizedCaseInsensitiveContains(q)
                || pipe.stepSummaryText.localizedCaseInsensitiveContains(q)
        }.map(AutomationPipelineEntity.init(pipeline:))
    }
}

// MARK: - Additional Shortcuts AppEnums

enum IntentPDFCompressionProfile: String, AppEnum, CaseIterable, Sendable {
    case maximumQuality
    case balanced
    case smallFile
    case webOptimized
    case emailAttachment

    static let typeDisplayRepresentation: TypeDisplayRepresentation = "PDF Compression Profile"

    static let caseDisplayRepresentations: [IntentPDFCompressionProfile: DisplayRepresentation] = [
        .maximumQuality: "Maximum Quality",
        .balanced: "Balanced",
        .smallFile: "Small File",
        .webOptimized: "Web Optimized",
        .emailAttachment: "Email Attachment"
    ]

    var pdfProfile: PDFCompressionProfile {
        switch self {
        case .maximumQuality: return .maximumQuality
        case .balanced: return .balanced
        case .smallFile: return .smallFile
        case .webOptimized: return .webOptimized
        case .emailAttachment: return .emailAttachment
        }
    }
}

enum IntentSubtitleFormat: String, AppEnum, CaseIterable, Sendable {
    case srt
    case vtt

    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Subtitle Format"

    static let caseDisplayRepresentations: [IntentSubtitleFormat: DisplayRepresentation] = [
        .srt: "SRT (SubRip)",
        .vtt: "VTT (WebVTT)"
    ]
}

// MARK: - 1. Convert File Intent (Singular Alias / Wrapper)

struct ConvertFileIntent: AppIntent {
    static let title: LocalizedStringResource = "Convert File"
    static let description = IntentDescription("Converts a file or batch locally using LocalConvert without modifying the original source.")
    static let isDiscoverable: Bool = false

    @Parameter(title: "Files", description: "Files to convert.")
    var files: [IntentFile]

    @Parameter(title: "Target Format", description: "Target format to convert the files to.")
    var targetFormat: IntentTargetFormat

    @Parameter(title: "Quality", description: "Output quality preset for lossy conversions.", default: .high)
    var quality: IntentQualityPreset

    static var parameterSummary: some ParameterSummary {
        Summary("Convert \(\.$files) to \(\.$targetFormat)") {
            \.$quality
        }
    }

    init() {}

    init(files: [IntentFile], targetFormat: IntentTargetFormat, quality: IntentQualityPreset = .high) {
        self.init()
        self.files = files
        self.targetFormat = targetFormat
        self.quality = quality
    }

    func perform() async throws -> some IntentResult & ReturnsValue<[IntentFile]> {
        let outputs = try await execute()
        return .result(value: outputs)
    }

    func execute(
        destinationOverride: URL? = nil,
        conversionManager: ConversionManager? = nil,
        registry: ConversionRegistry = .shared
    ) async throws -> [IntentFile] {
        let delegate = ConvertFilesIntent(files: files, targetFormat: targetFormat, quality: quality)
        return try await delegate.execute(
            destinationOverride: destinationOverride,
            conversionManager: conversionManager,
            registry: registry
        )
    }
}

// MARK: - 2. Reduce File Size Intent

struct ReduceFileSizeIntent: AppIntent {
    static let title: LocalizedStringResource = "Reduce File Size"
    static let description = IntentDescription("Compresses images, PDFs, or videos toward a target file size in MB locally on your Mac.")

    @Parameter(title: "Files", description: "Image, PDF, or video files to compress.")
    var files: [IntentFile]

    @Parameter(title: "Target Size (MB)", description: "Maximum desired file size in megabytes.", default: 5.0)
    var targetSizeMB: Double

    static var parameterSummary: some ParameterSummary {
        Summary("Reduce size of \(\.$files) under \(\.$targetSizeMB) MB")
    }

    init() {}

    init(files: [IntentFile], targetSizeMB: Double = 5.0) {
        self.init()
        self.files = files
        self.targetSizeMB = targetSizeMB
    }

    func perform() async throws -> some IntentResult & ReturnsValue<[IntentFile]> {
        let outputs = try await execute()
        return .result(value: outputs)
    }

    func execute(destinationOverride: URL? = nil) async throws -> [IntentFile] {
        LocalConvertIntentSupport.ensureEnginesRegistered()
        let batch = try LocalConvertIntentSupport.validateAndStageIntentFiles(files)
        defer { batch.cleanup() }

        let targetBytes = max(10_240, Int64((max(0.1, targetSizeMB) * 1024.0 * 1024.0).rounded()))
        var outputs: [IntentFile] = []

        for item in batch.items {
            try Task.checkCancellation()
            let outputDir = try await LocalConvertIntentSupport.resolveOutputDirectory(
                for: item,
                destinationOverride: destinationOverride
            )
            let res = try await TargetSizeCompressionCoordinator.compress(
                inputURL: item.url,
                targetBytes: targetBytes,
                outputDirectory: outputDir,
                existingFileHandling: .createUnique
            )
            let outFmt = FileDetector.detectFormat(url: res.outputURL)
            outputs.append(
                IntentFile(
                    fileURL: res.outputURL,
                    filename: res.outputURL.lastPathComponent,
                    type: outFmt?.utType ?? .data
                )
            )
        }
        return outputs
    }
}

// MARK: - 3. Compress PDF Intent

struct CompressPDFIntent: AppIntent {
    static let title: LocalizedStringResource = "Compress PDF"
    static let description = IntentDescription("Compresses PDF files locally without altering original sources.")

    @Parameter(title: "PDF Files", description: "PDF documents to compress.")
    var files: [IntentFile]

    @Parameter(title: "Profile", description: "Compression balance between size and quality.", default: .balanced)
    var profile: IntentPDFCompressionProfile

    static var parameterSummary: some ParameterSummary {
        Summary("Compress \(\.$files) using \(\.$profile)")
    }

    init() {}

    init(files: [IntentFile], profile: IntentPDFCompressionProfile = .balanced) {
        self.init()
        self.files = files
        self.profile = profile
    }

    func perform() async throws -> some IntentResult & ReturnsValue<[IntentFile]> {
        let outputs = try await execute()
        return .result(value: outputs)
    }

    func execute(destinationOverride: URL? = nil) async throws -> [IntentFile] {
        let batch = try LocalConvertIntentSupport.validateAndStageIntentFiles(files)
        defer { batch.cleanup() }

        var outputs: [IntentFile] = []
        let detector = FileDetector()

        for item in batch.items {
            try Task.checkCancellation()
            guard detector.detect(url: item.url).bestFormat == .pdf else {
                throw LocalConvertIntentError.conversionFailed("Expected a PDF file: \(item.url.lastPathComponent)")
            }

            let outputDir = try await LocalConvertIntentSupport.resolveOutputDirectory(
                for: item,
                destinationOverride: destinationOverride
            )
            let baseName = "\(item.url.deletingPathExtension().lastPathComponent)_compressed"
            let reserved = try OutputReservationCoordinator.reserveUniqueOutputURL(
                directory: outputDir,
                baseName: baseName,
                extension: "pdf",
                sourceURL: item.url,
                policy: .createUnique
            )
            let tempOut = FileManager.default.temporaryDirectory
                .appendingPathComponent("lc-intent-pdf-\(UUID().uuidString).pdf")
            defer { try? FileManager.default.removeItem(at: tempOut) }

            do {
                _ = try await PDFCompressionService.compress(
                    inputURL: item.url,
                    outputURL: tempOut,
                    options: PDFCompressionOptions(profile: profile.pdfProfile),
                    progress: { _ in }
                )
                let committed = try OutputReservationCoordinator.moveOrReplaceTempFile(
                    tempOut,
                    to: reserved,
                    policy: .createUnique
                )
                outputs.append(IntentFile(fileURL: committed, filename: committed.lastPathComponent, type: .pdf))
            } catch {
                OutputReservationCoordinator.releaseReservedOutputURL(reserved)
                throw error
            }
        }
        return outputs
    }
}

// MARK: - 4. Remove Image Background Intent

struct RemoveImageBackgroundIntent: AppIntent {
    static let title: LocalizedStringResource = "Remove Image Background"
    static let description = IntentDescription("Extracts the foreground subject on-device using Apple Vision and saves transparent PNG cutouts.")

    @Parameter(title: "Images", description: "Image files to segment.")
    var files: [IntentFile]

    @Parameter(title: "Crop to Subject", description: "Tightly crop around the detected subject bounds.", default: false)
    var cropToSubject: Bool

    static var parameterSummary: some ParameterSummary {
        Summary("Remove background from \(\.$files)") {
            \.$cropToSubject
        }
    }

    init() {}

    init(files: [IntentFile], cropToSubject: Bool = false) {
        self.init()
        self.files = files
        self.cropToSubject = cropToSubject
    }

    func perform() async throws -> some IntentResult & ReturnsValue<[IntentFile]> {
        let outputs = try await execute()
        return .result(value: outputs)
    }

    func execute(destinationOverride: URL? = nil) async throws -> [IntentFile] {
        let batch = try LocalConvertIntentSupport.validateAndStageIntentFiles(files)
        defer { batch.cleanup() }

        var cfg = ImageBackgroundRemovalConfig()
        cfg.enabled = true
        cfg.fillMode = .transparent
        cfg.cropToSubjectBounds = cropToSubject

        var outputs: [IntentFile] = []
        for item in batch.items {
            try Task.checkCancellation()
            let outputDir = try await LocalConvertIntentSupport.resolveOutputDirectory(
                for: item,
                destinationOverride: destinationOverride
            )
            let exported = try await VisionBackgroundRemovalEngine.exportCutout(
                sourceURL: item.url,
                outputDirectory: outputDir,
                outputFormat: .png,
                config: cfg,
                quality: 1.0,
                policy: .createUnique,
                autoSwitchNonAlphaToPNG: true
            )
            outputs.append(
                IntentFile(
                    fileURL: exported.outputURL,
                    filename: exported.outputURL.lastPathComponent,
                    type: .png
                )
            )
        }
        return outputs
    }
}

// MARK: - 5. Run Automation Pipeline Intent

struct RunPipelineIntent: AppIntent {
    static let title: LocalizedStringResource = "Run Automation Pipeline"
    static let description = IntentDescription("Executes a multi-step LocalConvert automation pipeline sequentially on input files.")

    @Parameter(title: "Files", description: "Files to process with the pipeline.")
    var files: [IntentFile]

    @Parameter(title: "Pipeline", description: "Automation pipeline to run.")
    var pipeline: AutomationPipelineEntity

    static var parameterSummary: some ParameterSummary {
        Summary("Run \(\.$pipeline) on \(\.$files)")
    }

    init() {}

    init(files: [IntentFile], pipeline: AutomationPipelineEntity) {
        self.init()
        self.files = files
        self.pipeline = pipeline
    }

    func perform() async throws -> some IntentResult & ReturnsValue<[IntentFile]> {
        let outputs = try await execute()
        return .result(value: outputs)
    }

    func execute(
        pipelinesOverride: [AutomationPipeline]? = nil,
        destinationOverride: URL? = nil
    ) async throws -> [IntentFile] {
        let batch = try LocalConvertIntentSupport.validateAndStageIntentFiles(files)
        defer { batch.cleanup() }

        let available: [AutomationPipeline]
        if let pipelinesOverride {
            available = pipelinesOverride
        } else {
            available = await MainActor.run {
                PipelineManager.shared.pipelines
            }
        }

        guard let resolvedPipeline = available.first(where: { $0.id == pipeline.id }) else {
            throw LocalConvertIntentError.pipelineNotFound(pipeline.name)
        }

        var outputs: [IntentFile] = []
        for item in batch.items {
            try Task.checkCancellation()
            let outputDir = try await LocalConvertIntentSupport.resolveOutputDirectory(
                for: item,
                destinationOverride: destinationOverride
            )
            let res = try await PipelineRunner.run(
                pipeline: resolvedPipeline,
                inputURL: item.url,
                outputDirectory: outputDir,
                collisionPolicy: .createUnique
            )
            outputs.append(
                IntentFile(
                    fileURL: res.outputURL,
                    filename: res.outputURL.lastPathComponent,
                    type: res.outputFormat.utType
                )
            )
        }
        return outputs
    }
}

// MARK: - 6. Generate Video Subtitles Intent

struct GenerateVideoSubtitlesIntent: AppIntent {
    static let title: LocalizedStringResource = "Generate Subtitles Offline"
    static let description = IntentDescription("Transcribes speech locally on your Mac into timestamped .srt or .vtt subtitle files.")

    @Parameter(title: "Video or Audio Files", description: "Media files to transcribe offline.")
    var files: [IntentFile]

    @Parameter(title: "Subtitle Format", description: "Timestamped subtitle file format.", default: .srt)
    var format: IntentSubtitleFormat

    static var parameterSummary: some ParameterSummary {
        Summary("Generate \(\.$format) subtitles for \(\.$files)")
    }

    init() {}

    init(files: [IntentFile], format: IntentSubtitleFormat = .srt) {
        self.init()
        self.files = files
        self.format = format
    }

    func perform() async throws -> some IntentResult & ReturnsValue<[IntentFile]> {
        let outputs = try await execute()
        return .result(value: outputs)
    }

    func execute(destinationOverride: URL? = nil) async throws -> [IntentFile] {
        let localeID = Locale.current.identifier
        let availability = VideoSubtitleEngine.transcriptionAvailability(for: localeID)
        guard availability.available else {
            throw LocalConvertIntentError.conversionFailed(
                availability.message ?? String(localized: "On-device speech recognition is unavailable.")
            )
        }

        let batch = try LocalConvertIntentSupport.validateAndStageIntentFiles(files)
        defer { batch.cleanup() }

        let exportMode: VideoSubtitleExportMode = (format == .srt) ? .srt : .vtt
        let utType: UTType = (format == .srt)
            ? (UTType(filenameExtension: "srt") ?? .plainText)
            : (UTType(filenameExtension: "vtt") ?? .plainText)

        var outputs: [IntentFile] = []
        for item in batch.items {
            try Task.checkCancellation()
            let cues = try await VideoSubtitleEngine.generateSubtitlesOffline(
                from: item.url,
                localeIdentifier: localeID
            )
            let outputDir = try await LocalConvertIntentSupport.resolveOutputDirectory(
                for: item,
                destinationOverride: destinationOverride
            )
            let req = VideoSubtitleExportRequest(
                videoURL: item.url,
                outputDirectory: outputDir,
                cues: cues,
                mode: exportMode,
                position: .bottom,
                visualStyle: .minimal,
                fontSize: .medium,
                existingFileHandling: .createUnique
            )
            let res = try await VideoSubtitleEngine.exportSubtitles(req)
            outputs.append(
                IntentFile(
                    fileURL: res.primaryOutputURL,
                    filename: res.primaryOutputURL.lastPathComponent,
                    type: utType
                )
            )
        }
        return outputs
    }
}
