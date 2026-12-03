import Foundation

// MARK: - Multi-Step Automation Pipeline Models

enum PipelineStepKind: String, CaseIterable, Codable, Identifiable, Sendable {
    case stripMetadata = "Strip Metadata / Privacy Clean"
    case resizeImage = "Resize Image"
    case removeBackground = "Remove Background"
    case convertFormat = "Convert Format / Optimize"
    case compressPDF = "Compress PDF"
    case videoAction = "Video Tool"
    case renameOutput = "Rename Output"

    var id: String { rawValue }

    var systemImage: String {
        switch self {
        case .stripMetadata: return "shield.lefthalf.filled"
        case .resizeImage: return "arrow.up.left.and.arrow.down.right"
        case .removeBackground: return "person.crop.rectangle"
        case .convertFormat: return "arrow.triangle.2.circlepath"
        case .compressPDF: return "doc.zipper"
        case .videoAction: return "film"
        case .renameOutput: return "character.cursor.ibeam"
        }
    }

    static var defaultForCreation: PipelineStep {
        PipelineStep(kind: .stripMetadata)
    }
}

enum PipelineVideoOperation: String, CaseIterable, Codable, Identifiable, Sendable {
    case targetSizeCompress = "Compress Video to Target Size"
    case extractAudio = "Extract Audio Track"
    case autoSubtitlesSRT = "Generate Subtitles (.srt)"

    var id: String { rawValue }
}

struct PipelineStep: Identifiable, Codable, Equatable, Hashable, Sendable {
    var id: UUID
    var kind: PipelineStepKind
    var isEnabled: Bool

    // Resize Image
    var maxWidth: Int?
    var maxHeight: Int?
    var preserveAspectRatio: Bool

    // Remove Background
    var backgroundFillMode: ImageBackgroundFillMode
    var backgroundBlurRadius: Double
    var cropToSubjectBounds: Bool

    // Convert Format
    var targetFormat: FileFormat
    var quality: Double
    var targetSizeMB: Double?

    // Compress PDF
    var pdfProfile: PDFCompressionProfile

    // Video Tool
    var videoOperation: PipelineVideoOperation
    var videoTargetSizeMB: Double
    var audioExtractFormatRaw: String

    // Rename Output
    var filenameTemplate: String

    var audioExtractFormat: VideoToolboxAudioExportFormat {
        get { VideoToolboxAudioExportFormat(rawValue: audioExtractFormatRaw) ?? .m4a }
        set { audioExtractFormatRaw = newValue.rawValue }
    }

    init(
        id: UUID = UUID(),
        kind: PipelineStepKind,
        isEnabled: Bool = true,
        maxWidth: Int? = 1920,
        maxHeight: Int? = nil,
        preserveAspectRatio: Bool = true,
        backgroundFillMode: ImageBackgroundFillMode = .transparent,
        backgroundBlurRadius: Double = 14.0,
        cropToSubjectBounds: Bool = false,
        targetFormat: FileFormat = .webp,
        quality: Double = 0.82,
        targetSizeMB: Double? = nil,
        pdfProfile: PDFCompressionProfile = .balanced,
        videoOperation: PipelineVideoOperation = .targetSizeCompress,
        videoTargetSizeMB: Double = 10.0,
        audioExtractFormat: VideoToolboxAudioExportFormat = .m4a,
        filenameTemplate: String = "{name}_pipeline"
    ) {
        self.id = id
        self.kind = kind
        self.isEnabled = isEnabled
        self.maxWidth = maxWidth
        self.maxHeight = maxHeight
        self.preserveAspectRatio = preserveAspectRatio
        self.backgroundFillMode = backgroundFillMode
        self.backgroundBlurRadius = backgroundBlurRadius
        self.cropToSubjectBounds = cropToSubjectBounds
        self.targetFormat = targetFormat
        self.quality = quality
        self.targetSizeMB = targetSizeMB
        self.pdfProfile = pdfProfile
        self.videoOperation = videoOperation
        self.videoTargetSizeMB = videoTargetSizeMB
        self.audioExtractFormatRaw = audioExtractFormat.rawValue
        self.filenameTemplate = filenameTemplate
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        kind = try c.decodeIfPresent(PipelineStepKind.self, forKey: .kind) ?? .convertFormat
        isEnabled = try c.decodeIfPresent(Bool.self, forKey: .isEnabled) ?? true
        maxWidth = try c.decodeIfPresent(Int.self, forKey: .maxWidth)
        maxHeight = try c.decodeIfPresent(Int.self, forKey: .maxHeight)
        preserveAspectRatio = try c.decodeIfPresent(Bool.self, forKey: .preserveAspectRatio) ?? true
        backgroundFillMode = try c.decodeIfPresent(ImageBackgroundFillMode.self, forKey: .backgroundFillMode) ?? .transparent
        backgroundBlurRadius = try c.decodeIfPresent(Double.self, forKey: .backgroundBlurRadius) ?? 14.0
        cropToSubjectBounds = try c.decodeIfPresent(Bool.self, forKey: .cropToSubjectBounds) ?? false
        targetFormat = try c.decodeIfPresent(FileFormat.self, forKey: .targetFormat) ?? .webp
        quality = try c.decodeIfPresent(Double.self, forKey: .quality) ?? 0.82
        targetSizeMB = try c.decodeIfPresent(Double.self, forKey: .targetSizeMB)
        pdfProfile = try c.decodeIfPresent(PDFCompressionProfile.self, forKey: .pdfProfile) ?? .balanced
        videoOperation = try c.decodeIfPresent(PipelineVideoOperation.self, forKey: .videoOperation) ?? .targetSizeCompress
        videoTargetSizeMB = try c.decodeIfPresent(Double.self, forKey: .videoTargetSizeMB) ?? 10.0
        audioExtractFormatRaw = try c.decodeIfPresent(String.self, forKey: .audioExtractFormatRaw) ?? VideoToolboxAudioExportFormat.m4a.rawValue
        filenameTemplate = try c.decodeIfPresent(String.self, forKey: .filenameTemplate) ?? "{name}_pipeline"
    }

    var shortSummary: String {
        switch kind {
        case .stripMetadata:
            return String(localized: "Strip EXIF/GPS/XMP")
        case .resizeImage:
            if let w = maxWidth, let h = maxHeight {
                return "\(w)×\(h) px"
            } else if let w = maxWidth {
                return String(localized: "Max \(w)px W")
            } else if let h = maxHeight {
                return String(localized: "Max \(h)px H")
            }
            return String(localized: "Fit Bounds")
        case .removeBackground:
            return String(localized: String.LocalizationValue(backgroundFillMode.rawValue))
        case .convertFormat:
            if let mb = targetSizeMB {
                return "\(targetFormat.shortExtensionLabel) (≤\(String(format: "%.1f", mb)) MB)"
            }
            return "\(targetFormat.shortExtensionLabel) (\(Int((quality * 100).rounded()))%)"
        case .compressPDF:
            return String(localized: String.LocalizationValue(pdfProfile.rawValue))
        case .videoAction:
            return String(localized: String.LocalizationValue(videoOperation.rawValue))
        case .renameOutput:
            return filenameTemplate
        }
    }
}

struct AutomationPipeline: Identifiable, Codable, Equatable, Hashable, Sendable {
    var id: UUID
    var name: String
    var description: String
    var isPinnedForQuickActions: Bool
    var isBuiltIn: Bool
    var steps: [PipelineStep]
    var createdAt: Date
    var updatedAt: Date

    init(
        id: UUID = UUID(),
        name: String,
        description: String = "",
        isPinnedForQuickActions: Bool = false,
        isBuiltIn: Bool = false,
        steps: [PipelineStep],
        createdAt: Date = Date(),
        updatedAt: Date = Date()
    ) {
        self.id = id
        self.name = name
        self.description = description
        self.isPinnedForQuickActions = isPinnedForQuickActions
        self.isBuiltIn = isBuiltIn
        self.steps = steps
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? "Untitled Pipeline"
        description = try c.decodeIfPresent(String.self, forKey: .description) ?? ""
        isPinnedForQuickActions = try c.decodeIfPresent(Bool.self, forKey: .isPinnedForQuickActions) ?? false
        isBuiltIn = try c.decodeIfPresent(Bool.self, forKey: .isBuiltIn) ?? false
        steps = try c.decodeIfPresent([PipelineStep].self, forKey: .steps) ?? []
        createdAt = try c.decodeIfPresent(Date.self, forKey: .createdAt) ?? Date()
        updatedAt = try c.decodeIfPresent(Date.self, forKey: .updatedAt) ?? Date()
    }

    var enabledSteps: [PipelineStep] {
        steps.filter(\.isEnabled)
    }

    var stepSummaryText: String {
        enabledSteps.map(\.shortSummary).joined(separator: " → ")
    }

    static var starterTemplates: [AutomationPipeline] {
        [
            AutomationPipeline(
                id: UUID(uuidString: "20000000-0000-0000-0000-000000000001")!,
                name: "Web Photo Optimizer",
                description: "Strip GPS/EXIF metadata, fit within 1920px width, and convert to lightweight WebP.",
                isPinnedForQuickActions: false,
                isBuiltIn: true,
                steps: [
                    PipelineStep(kind: .stripMetadata),
                    PipelineStep(kind: .resizeImage, maxWidth: 1920, maxHeight: nil, preserveAspectRatio: true),
                    PipelineStep(kind: .convertFormat, targetFormat: .webp, quality: 0.82)
                ]
            ),
            AutomationPipeline(
                id: UUID(uuidString: "20000000-0000-0000-0000-000000000002")!,
                name: "Clean Transparent Cutout",
                description: "Segment foreground subject with Apple Vision and save as transparent PNG.",
                isPinnedForQuickActions: false,
                isBuiltIn: true,
                steps: [
                    PipelineStep(kind: .removeBackground, backgroundFillMode: .transparent, cropToSubjectBounds: true),
                    PipelineStep(kind: .convertFormat, targetFormat: .png, quality: 1.0)
                ]
            ),
            AutomationPipeline(
                id: UUID(uuidString: "20000000-0000-0000-0000-000000000003")!,
                name: "Shareable PDF",
                description: "Compress PDF pages cleanly and append a clean shareable suffix.",
                isPinnedForQuickActions: false,
                isBuiltIn: true,
                steps: [
                    PipelineStep(kind: .compressPDF, pdfProfile: .balanced),
                    PipelineStep(kind: .renameOutput, filenameTemplate: "{name}_share")
                ]
            ),
            AutomationPipeline(
                id: UUID(uuidString: "20000000-0000-0000-0000-000000000004")!,
                name: "Social Video Clip",
                description: "Hardware-compress video under 10 MB using Apple Silicon VideoToolbox and tag the filename.",
                isPinnedForQuickActions: false,
                isBuiltIn: true,
                steps: [
                    PipelineStep(kind: .videoAction, videoOperation: .targetSizeCompress, videoTargetSizeMB: 10.0),
                    PipelineStep(kind: .renameOutput, filenameTemplate: "{name}_social")
                ]
            )
        ]
    }
}
