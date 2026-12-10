import SwiftUI

// MARK: - Smart Queue Categorization & Recommendation Engine

enum SmartQueueCategory: String, Codable, Equatable, Sendable {
    case empty
    case pdf
    case image
    case audioVideo
    case mixed

    var displayTitle: String {
        switch self {
        case .empty: return ""
        case .pdf: return "PDF"
        case .image: return "Images"
        case .audioVideo: return "Audio / Video"
        case .mixed: return "Mixed Batch"
        }
    }

    func localizedTitle(locale: Locale = .current) -> String {
        displayTitle.isEmpty ? "" : AppLocalization.string(displayTitle, locale: locale)
    }

    var systemImage: String {
        switch self {
        case .empty: return "sparkles"
        case .pdf: return "doc.richtext"
        case .image: return "photo.stack"
        case .audioVideo: return "film.stack"
        case .mixed: return "square.stack.3d.up"
        }
    }
}

enum SmartSuggestionActionID: String, CaseIterable, Identifiable, Codable, Sendable {
    // PDF
    case compressPDF = "compress_pdf"
    case convertToDOCX = "convert_to_docx"
    case pdfToImages = "pdf_to_images"
    case ocrPDF = "ocr_pdf"

    // Image
    case webpOptimize = "webp_optimize"
    case removeBackground = "remove_background"
    case stripMetadata = "strip_metadata"
    case resizeImages = "resize_images"
    case stitchImages = "stitch_images"

    // Audio / Video
    case extractMP3 = "extract_mp3"
    case compactMP4 = "compact_mp4"
    case iphoneRingtoneM4R = "iphone_ringtone_m4r"
    case trimMedia = "trim_media"
    case transcribeSRT = "transcribe_srt"
    case videoGif = "video_gif"
    case videoSubtitles = "video_subtitles"

    // Target Size Compression
    case targetSizeCompress = "target_size_compress"

    // Real-World Goals & File Management (Milestone 14A)
    case goalWhatsAppDiscord10MB = "goal_whatsapp_discord_10mb"
    case goalOfficialDocumentPDF5MB = "goal_official_document_pdf_5mb"
    case goalStripPrivacyMetadata = "goal_strip_privacy_metadata"
    case batchRename = "batch_rename"
    case shareablePackage = "shareable_package"

    // Automation Pipelines (Milestone 31)
    case runPipeline = "run_pipeline"

    // Mixed Batch
    case applySavedPreset = "apply_saved_preset"
    case convertAll = "convert_all"

    var id: String { rawValue }
}

struct ContextualSmartAction: Identifiable, Equatable, Sendable {
    let id: SmartSuggestionActionID
    let title: String
    let systemImage: String
    let helpText: String
    let isEnabled: Bool
    let isPrimary: Bool

    init(
        id: SmartSuggestionActionID,
        title: String,
        systemImage: String,
        helpText: String,
        isEnabled: Bool = true,
        isPrimary: Bool = false
    ) {
        self.id = id
        self.title = title
        self.systemImage = systemImage
        self.helpText = helpText
        self.isEnabled = isEnabled
        self.isPrimary = isPrimary
    }
}

struct SmartSuggestionPlan: Equatable, Sendable {
    let category: SmartQueueCategory
    let actions: [ContextualSmartAction]
}

enum SmartSuggestionEngine: Sendable {
    static func classify(formats: [FileFormat?]) -> SmartQueueCategory {
        guard !formats.isEmpty else { return .empty }

        let resolved = formats.compactMap { $0 }
        guard resolved.count == formats.count else {
            return .mixed
        }

        if resolved.allSatisfy({ $0 == .pdf }) {
            return .pdf
        }
        if resolved.allSatisfy({ $0.category == .image }) {
            return .image
        }
        if resolved.allSatisfy({ $0.category == .audio || $0.category == .video }) {
            return .audioVideo
        }
        return .mixed
    }

    static func suggest(for formats: [FileFormat?], locale: Locale = .current) -> SmartSuggestionPlan {
        let category = classify(formats: formats)
        let resolved = formats.compactMap { $0 }

        func action(
            id: SmartSuggestionActionID,
            title titleKey: String,
            systemImage: String,
            helpText helpKey: String,
            isEnabled: Bool = true,
            isPrimary: Bool = false
        ) -> ContextualSmartAction {
            ContextualSmartAction(
                id: id,
                title: AppLocalization.string(titleKey, locale: locale),
                systemImage: systemImage,
                helpText: AppLocalization.string(helpKey, locale: locale),
                isEnabled: isEnabled,
                isPrimary: isPrimary
            )
        }

        switch category {
        case .empty:
            return SmartSuggestionPlan(category: .empty, actions: [])

        case .pdf:
            return SmartSuggestionPlan(
                category: .pdf,
                actions: [
                    action(
                        id: .compressPDF,
                        title: "Compress PDF",
                        systemImage: "arrow.down.right.and.arrow.up.left",
                        helpText: "Optimize and reduce PDF file size"
                    ),
                    action(
                        id: .convertToDOCX,
                        title: "Convert to DOCX",
                        systemImage: "doc.text",
                        helpText: "Convert staged PDF files to editable Word (.docx) documents"
                    ),
                    action(
                        id: .pdfToImages,
                        title: "PDF → Images",
                        systemImage: "photo.on.rectangle",
                        helpText: "Render PDF pages as PNG images"
                    ),
                    action(
                        id: .ocrPDF,
                        title: "OCR",
                        systemImage: "text.viewfinder",
                        helpText: "Run on-device Vision OCR to create searchable PDFs"
                    )
                ]
            )

        case .image:
            return SmartSuggestionPlan(
                category: .image,
                actions: [
                    action(
                        id: .webpOptimize,
                        title: "WebP Optimize",
                        systemImage: "sparkles.rectangle.stack",
                        helpText: "Optimize staged images as web-ready WebP"
                    ),
                    action(
                        id: .removeBackground,
                        title: "Remove Background",
                        systemImage: "person.crop.rectangle",
                        helpText: "Isolate subject and remove image background on-device"
                    ),
                    action(
                        id: .stripMetadata,
                        title: "Strip Metadata/GPS",
                        systemImage: "shield.lefthalf.filled",
                        helpText: "Strip EXIF, GPS location, and camera metadata"
                    ),
                    action(
                        id: .resizeImages,
                        title: "Resize",
                        systemImage: "arrow.up.left.and.arrow.down.right",
                        helpText: "Resize staged images by percentage or target width"
                    )
                ]
            )

        case .audioVideo:
            let hasVideo = resolved.contains { $0.category == .video }
            let hasExtractableToMP3 = resolved.contains { $0 != .mp3 }
            let hasConvertibleToM4R = resolved.contains { $0 != .m4r }

            return SmartSuggestionPlan(
                category: .audioVideo,
                actions: [
                    action(
                        id: .extractMP3,
                        title: "Extract MP3",
                        systemImage: "music.note",
                        helpText: "Extract or convert audio tracks to MP3",
                        isEnabled: hasExtractableToMP3
                    ),
                    action(
                        id: .compactMP4,
                        title: "Compact MP4",
                        systemImage: "film",
                        helpText: "Transcode staged video to compact H.264/AAC MP4",
                        isEnabled: hasVideo
                    ),
                    action(
                        id: .iphoneRingtoneM4R,
                        title: "iPhone Ringtone (.m4r)",
                        systemImage: "bell.badge",
                        helpText: "Create an iPhone ringtone (.m4r, up to 30s)",
                        isEnabled: hasConvertibleToM4R
                    ),
                    action(
                        id: .trimMedia,
                        title: "Trim",
                        systemImage: "scissors",
                        helpText: hasVideo ? "Trim video range before conversion" : "Open Quick Trim in Audio Tools"
                    )
                ]
            )

        case .mixed:
            let hasConvertible = !resolved.isEmpty
            return SmartSuggestionPlan(
                category: .mixed,
                actions: [
                    action(
                        id: .applySavedPreset,
                        title: "Apply Saved Preset...",
                        systemImage: "wand.and.stars",
                        helpText: "Apply a saved conversion preset to compatible files in the queue"
                    ),
                    action(
                        id: .convertAll,
                        title: "Convert All",
                        systemImage: "arrow.triangle.2.circlepath",
                        helpText: "Start converting all staged files",
                        isEnabled: hasConvertible,
                        isPrimary: true
                    )
                ]
            )
        }
    }

    static func isPipeline(_ pipeline: AutomationPipeline, compatibleWith file: DroppedFile) -> Bool {
        let enabledSteps = pipeline.enabledSteps
        guard !enabledSteps.isEmpty, let format = file.detectedFormat else {
            return false
        }
        return enabledSteps.allSatisfy { step in
            switch step.kind {
            case .resizeImage, .removeBackground:
                return format.category == .image
            case .compressPDF:
                return format == .pdf
            case .videoAction:
                return format.category == .video
            case .stripMetadata:
                return format == .pdf
                    || format.category == .image
                    || format.category == .audio
                    || format.category == .video
            case .convertFormat:
                if step.targetSizeMB != nil {
                    return format == .pdf
                        || format.category == .image
                        || format.category == .video
                        || format.category == .audio
                }
                if format.category == .image && step.targetFormat.category == .image {
                    return true
                }
                return file.availableOutputFormats.contains(step.targetFormat) || step.targetFormat == format
            case .renameOutput:
                return true
            }
        }
    }

    static func matchingPipelines(
        for files: [DroppedFile],
        from pipelines: [AutomationPipeline]
    ) -> [AutomationPipeline] {
        guard !files.isEmpty, !pipelines.isEmpty else { return [] }
        let matched = pipelines.filter { pipeline in
            files.contains { file in
                isPipeline(pipeline, compatibleWith: file)
            }
        }
        let pinned = matched.filter(\.isPinnedForQuickActions)
        let unpinned = matched.filter { !$0.isPinnedForQuickActions }
        return pinned + unpinned
    }

    static func suggest(for files: [DroppedFile], locale: Locale = .current) -> SmartSuggestionPlan {
        suggest(for: files, pipelines: AutomationPipeline.starterTemplates, locale: locale)
    }

    static func suggest(
        for files: [DroppedFile],
        pipelines: [AutomationPipeline],
        locale: Locale = .current
    ) -> SmartSuggestionPlan {
        var plan = suggest(for: files.map(\.detectedFormat), locale: locale)
        guard !files.isEmpty else { return plan }

        func action(
            id: SmartSuggestionActionID,
            title titleKey: String,
            systemImage: String,
            helpText helpKey: String,
            isEnabled: Bool
        ) -> ContextualSmartAction {
            ContextualSmartAction(
                id: id,
                title: AppLocalization.string(titleKey, locale: locale),
                systemImage: systemImage,
                helpText: AppLocalization.string(helpKey, locale: locale),
                isEnabled: isEnabled
            )
        }

        let imageCount = files.filter { $0.detectedFormat?.category == .image }.count
        let hasVideo = files.contains { $0.detectedFormat?.category == .video }
        let hasTargetCompressible = files.contains { file in
            guard let fmt = file.detectedFormat else { return false }
            return fmt == .pdf || fmt.category == .image || fmt.category == .video || fmt.category == .audio
        }
        let hasOfficialPDFEligible = files.contains { file in
            file.detectedFormat == .pdf || file.availableOutputFormats.contains(.pdf)
        }
        let hasPrivacyMetadataEligible = files.contains { file in
            guard let fmt = file.detectedFormat else { return false }
            return fmt == .pdf || fmt.category == .image || fmt.category == .audio || fmt.category == .video
        }

        let videoGifAction = action(
            id: .videoGif,
            title: "Create GIF / WebP",
            systemImage: "sparkles.rectangle.stack",
            helpText: "Open Video Toolbox to create an animated GIF or WebP loop",
            isEnabled: hasVideo
        )
        let videoSubtitlesAction = action(
            id: .videoSubtitles,
            title: "Auto-Subtitles (.srt)",
            systemImage: "captions.bubble",
            helpText: "Open Video Toolbox Auto-Subtitles to generate, edit, or burn .srt subtitles",
            isEnabled: hasVideo
        )

        let matchedPipelines = matchingPipelines(for: files, from: pipelines)
        let runPipelineAction: ContextualSmartAction? = matchedPipelines.isEmpty ? nil : {
            let baseTitle = AppLocalization.string("Run Pipeline", locale: locale)
            let title: String
            if let topPinned = matchedPipelines.first(where: \.isPinnedForQuickActions) {
                title = "\(baseTitle): \(topPinned.name)"
            } else {
                title = baseTitle
            }
            return ContextualSmartAction(
                id: .runPipeline,
                title: title,
                systemImage: "point.3.connected.trianglepath.dotted",
                helpText: AppLocalization.string("Run a matching automation pipeline on queued files", locale: locale),
                isEnabled: true
            )
        }()

        let whatsAppGoal = action(
            id: .goalWhatsAppDiscord10MB,
            title: "WhatsApp / Discord (<10 MB)",
            systemImage: "paperplane.circle",
            helpText: "Compress queued media or PDFs to fit under 10 MB for WhatsApp and Discord",
            isEnabled: hasTargetCompressible
        )
        let officialPDFGoal = action(
            id: .goalOfficialDocumentPDF5MB,
            title: "Official Document PDF (<5 MB)",
            systemImage: "doc.badge.gearshape",
            helpText: "Convert or compress queued files to an official PDF under 5 MB",
            isEnabled: hasOfficialPDFEligible
        )
        let privacyGoal = action(
            id: .goalStripPrivacyMetadata,
            title: "Strip Privacy Metadata",
            systemImage: "shield.lefthalf.filled",
            helpText: "Strip EXIF, GPS location, and embedded metadata without overwriting originals",
            isEnabled: hasPrivacyMetadataEligible
        )
        let batchRenameAction = action(
            id: .batchRename,
            title: "Batch Rename...",
            systemImage: "character.cursor.ibeam",
            helpText: "Preview and apply batch filename rules to queued files",
            isEnabled: !files.isEmpty
        )
        let shareablePackageAction = action(
            id: .shareablePackage,
            title: "Shareable ZIP",
            systemImage: "shippingbox.fill",
            helpText: "Bundle queued files into a Shareable ZIP package (with optional password)",
            isEnabled: !files.isEmpty
        )

        if plan.category == .audioVideo {
            var updatedActions = plan.actions
            updatedActions.append(
                action(
                    id: .transcribeSRT,
                    title: "Transcribe (.srt)",
                    systemImage: "captions.bubble",
                    helpText: "Transcribe speech offline on-device (.srt, .txt, or .md)",
                    isEnabled: !files.isEmpty
                )
            )
            if hasVideo {
                updatedActions.append(videoGifAction)
                updatedActions.append(videoSubtitlesAction)
            }
            if hasTargetCompressible {
                updatedActions.append(
                    action(
                        id: .targetSizeCompress,
                        title: "Target Size",
                        systemImage: "arrow.down.right.and.arrow.up.left",
                        helpText: "Auto-compress queued files to fit a target file size (10 MB Discord, 25 MB Email, 5 MB, or custom MB)",
                        isEnabled: true
                    )
                )
                updatedActions.append(whatsAppGoal)
            }
            if hasPrivacyMetadataEligible {
                updatedActions.append(privacyGoal)
            }
            updatedActions.append(shareablePackageAction)
            updatedActions.append(batchRenameAction)
            if let runPipelineAction {
                updatedActions.append(runPipelineAction)
            }
            plan = SmartSuggestionPlan(category: .audioVideo, actions: updatedActions)
        } else if plan.category == .mixed {
            let canConvert = files.contains { $0.detectedFormat != nil && $0.selectedOutputFormat != nil }
            let hasAudioOrVideo = files.contains {
                $0.detectedFormat?.category == .audio || $0.detectedFormat?.category == .video
            }
            var updatedActions = plan.actions.map { action in
                if action.id == .convertAll {
                    return ContextualSmartAction(
                        id: action.id,
                        title: action.title,
                        systemImage: action.systemImage,
                        helpText: action.helpText,
                        isEnabled: canConvert,
                        isPrimary: action.isPrimary
                    )
                }
                return action
            }

            func insertBeforeConvertAll(_ action: ContextualSmartAction) {
                if let convertAllIdx = updatedActions.firstIndex(where: { $0.id == .convertAll }) {
                    updatedActions.insert(action, at: convertAllIdx)
                } else {
                    updatedActions.append(action)
                }
            }

            if imageCount >= 2 {
                insertBeforeConvertAll(
                    action(
                        id: .stitchImages,
                        title: "Stitch Images",
                        systemImage: "rectangle.split.2x1",
                        helpText: "Combine 2 or more queued images vertically or horizontally",
                        isEnabled: true
                    )
                )
            }
            if hasTargetCompressible {
                insertBeforeConvertAll(
                    action(
                        id: .targetSizeCompress,
                        title: "Target Size",
                        systemImage: "arrow.down.right.and.arrow.up.left",
                        helpText: "Auto-compress queued files to fit a target file size (10 MB Discord, 25 MB Email, 5 MB, or custom MB)",
                        isEnabled: true
                    )
                )
                insertBeforeConvertAll(whatsAppGoal)
            }
            if hasOfficialPDFEligible {
                insertBeforeConvertAll(officialPDFGoal)
            }
            if hasPrivacyMetadataEligible {
                insertBeforeConvertAll(privacyGoal)
            }
            if hasAudioOrVideo {
                insertBeforeConvertAll(
                    action(
                        id: .transcribeSRT,
                        title: "Transcribe (.srt)",
                        systemImage: "captions.bubble",
                        helpText: "Transcribe staged audio/video files offline on-device to SubRip subtitles (.srt)",
                        isEnabled: true
                    )
                )
            }
            if hasVideo {
                insertBeforeConvertAll(videoGifAction)
                insertBeforeConvertAll(videoSubtitlesAction)
            }
            insertBeforeConvertAll(shareablePackageAction)
            insertBeforeConvertAll(batchRenameAction)
            if let runPipelineAction {
                insertBeforeConvertAll(runPipelineAction)
            }
            plan = SmartSuggestionPlan(category: .mixed, actions: updatedActions)
        } else if plan.category == .image {
            var updatedActions = plan.actions
            if imageCount >= 2 {
                updatedActions.append(
                    action(
                        id: .stitchImages,
                        title: "Stitch Images",
                        systemImage: "rectangle.split.2x1",
                        helpText: "Combine 2 or more queued images vertically or horizontally",
                        isEnabled: true
                    )
                )
            }
            if hasTargetCompressible {
                updatedActions.append(
                    action(
                        id: .targetSizeCompress,
                        title: "Target Size",
                        systemImage: "arrow.down.right.and.arrow.up.left",
                        helpText: "Auto-compress queued images to fit a target file size (10 MB Discord, 25 MB Email, 5 MB, or custom MB)",
                        isEnabled: true
                    )
                )
                updatedActions.append(whatsAppGoal)
            }
            if hasOfficialPDFEligible {
                updatedActions.append(officialPDFGoal)
            }
            if hasPrivacyMetadataEligible {
                updatedActions.append(privacyGoal)
            }
            updatedActions.append(shareablePackageAction)
            updatedActions.append(batchRenameAction)
            if let runPipelineAction {
                updatedActions.append(runPipelineAction)
            }
            plan = SmartSuggestionPlan(category: .image, actions: updatedActions)
        } else if plan.category == .pdf {
            var updatedActions = plan.actions
            if hasTargetCompressible {
                updatedActions.append(
                    action(
                        id: .targetSizeCompress,
                        title: "Target Size",
                        systemImage: "arrow.down.right.and.arrow.up.left",
                        helpText: "Auto-compress queued PDFs to fit a target file size (10 MB Discord, 25 MB Email, 5 MB, or custom MB)",
                        isEnabled: true
                    )
                )
                updatedActions.append(whatsAppGoal)
            }
            if hasOfficialPDFEligible {
                updatedActions.append(officialPDFGoal)
            }
            if hasPrivacyMetadataEligible {
                updatedActions.append(privacyGoal)
            }
            updatedActions.append(shareablePackageAction)
            updatedActions.append(batchRenameAction)
            if let runPipelineAction {
                updatedActions.append(runPipelineAction)
            }
            plan = SmartSuggestionPlan(category: .pdf, actions: updatedActions)
        }
        return plan
    }
}

// MARK: - Smart Bar Resize Option

enum SmartResizeOption: String, CaseIterable, Identifiable, Sendable {
    case scale50 = "50% Scale"
    case maxWidth1920 = "Max Width 1920 px"
    case maxWidth1280 = "Max Width 1280 px"
    case maxWidth800 = "Max Width 800 px"

    var id: String { rawValue }
}

// MARK: - Smart Bar Action Execution

@MainActor
enum SmartBarActionExecutor {
    static func runPDFAction(_ actionID: SmartSuggestionActionID, appState: AppState) {
        let pdfFiles = appState.droppedFiles.filter { $0.detectedFormat == .pdf }
        guard !pdfFiles.isEmpty else { return }

        switch actionID {
        case .compressPDF:
            let key = PDFToolboxStore.configKey(for: pdfFiles.map(\.url))
            var cfg = appState.pdfToolboxStore.compressionConfig(for: key)
            cfg.password = nil
            var extra: [String: String] = [:]
            if let data = try? JSONEncoder().encode(cfg),
               let json = String(data: data, encoding: .utf8) {
                extra["pdf_compress_config"] = json
            }
            appState.executePDFOperation(operation: "compress", files: pdfFiles, extraOptions: extra)

        case .convertToDOCX:
            appState.quickConvert(to: .docx)

        case .pdfToImages:
            appState.executePDFOperation(operation: "pdfToImages", files: pdfFiles)

        case .ocrPDF:
            let key = PDFToolboxStore.configKey(for: pdfFiles.map(\.url))
            var ocrCfg = appState.pdfToolboxStore.ocrConfig(for: key)
            ocrCfg.password = nil
            var extra: [String: String] = [:]
            if let data = try? JSONEncoder().encode(ocrCfg),
               let json = String(data: data, encoding: .utf8) {
                extra["pdf_ocr_config"] = json
            }
            appState.executePDFOperation(operation: "ocr", files: pdfFiles, extraOptions: extra)

        default:
            break
        }
    }

    static func runWebPOptimize(appState: AppState) {
        let imageFiles = appState.droppedFiles.filter { $0.detectedFormat?.category == .image }
        guard !imageFiles.isEmpty else { return }

        let allCanUseStandardRoute = imageFiles.allSatisfy { $0.availableOutputFormats.contains(.webp) }
        if allCanUseStandardRoute {
            for file in imageFiles {
                appState.updateOutputFormat(for: file.id, format: .webp)
                appState.applyPreset(.web, for: file.id)
            }
            appState.convertAll()
            return
        }

        // Same-format WebP inputs use ImageToolbox pipeline safely without overwriting source
        var fallbackConfig = ImageToolboxConfig()
        fallbackConfig.compressionProfile = .webOptimized
        fallbackConfig.quality = 0.78
        fallbackConfig.webpLossless = false
        fallbackConfig.metadataEdit.policy = .stripAll

        for file in imageFiles {
            appState.imageToolboxStore.setTargetFormat(.webp, for: file.url)
            appState.imageToolboxStore.updateConfig(
                for: file.url,
                explicitTitle: "WebP Optimize"
            ) { cfg in
                cfg.compressionProfile = .webOptimized
                cfg.quality = 0.78
                cfg.webpLossless = false
                cfg.metadataEdit.policy = .stripAll
            }
        }
        appState.executeImageToolbox(
            inputs: imageFiles.map(\.url),
            outputFormat: .webp,
            config: fallbackConfig
        )
    }

    static func runRemoveBackground(appState: AppState) {
        let imageFiles = appState.droppedFiles.filter { $0.detectedFormat?.category == .image }
        guard !imageFiles.isEmpty else { return }

        let engine = ImageConversionEngine()
        var fallbackConfig = ImageToolboxConfig()
        fallbackConfig.backgroundRemoval.enabled = true
        fallbackConfig.backgroundRemoval.fillMode = .transparent

        for file in imageFiles {
            let currentTarget = file.selectedOutputFormat
            let alphaFormat: FileFormat
            if let currentTarget,
               FormatCapabilityRegistry.shared.capability(for: currentTarget).supportsTransparency,
               engine.supportedOutputFormats.contains(currentTarget) {
                alphaFormat = currentTarget
            } else {
                alphaFormat = .png
            }

            appState.imageToolboxStore.setTargetFormat(alphaFormat, for: file.url)
            appState.imageToolboxStore.updateConfig(
                for: file.url,
                explicitTitle: "Remove Background"
            ) { cfg in
                cfg.backgroundRemoval.enabled = true
                cfg.backgroundRemoval.fillMode = .transparent
            }
        }
        appState.executeImageToolbox(
            inputs: imageFiles.map(\.url),
            outputFormat: .png,
            config: fallbackConfig
        )
    }

    static func runStripMetadata(appState: AppState) {
        let imageFiles = appState.droppedFiles.filter { $0.detectedFormat?.category == .image }
        guard !imageFiles.isEmpty else { return }

        let engine = ImageConversionEngine()
        var fallbackConfig = ImageToolboxConfig()
        fallbackConfig.metadataEdit.policy = .stripAll
        fallbackConfig.metadataEdit.stripGPS = true

        for file in imageFiles {
            let targetFormat: FileFormat
            if let detected = file.detectedFormat,
               FormatCapabilityRegistry.shared.capability(for: detected).canWrite,
               engine.supportedOutputFormats.contains(detected) {
                targetFormat = detected
            } else {
                targetFormat = file.selectedOutputFormat ?? .png
            }

            appState.imageToolboxStore.setTargetFormat(targetFormat, for: file.url)
            appState.imageToolboxStore.updateConfig(
                for: file.url,
                explicitTitle: "Strip Metadata & GPS"
            ) { cfg in
                cfg.metadataEdit.policy = .stripAll
                cfg.metadataEdit.stripGPS = true
            }
        }
        appState.executeImageToolbox(
            inputs: imageFiles.map(\.url),
            outputFormat: .png,
            config: fallbackConfig
        )
    }

    static func applyResize(_ option: SmartResizeOption, appState: AppState, startConversion: Bool = true) {
        let imageFiles = appState.droppedFiles.filter { $0.detectedFormat?.category == .image }
        guard !imageFiles.isEmpty else { return }

        for index in appState.droppedFiles.indices {
            guard appState.droppedFiles[index].detectedFormat?.category == .image else { continue }
            var updated = appState.droppedFiles[index].options
            switch option {
            case .scale50:
                updated.resizeMode = .percentage
                updated.resizePercentage = 0.50
                updated.resizeWidth = nil
                updated.resizeHeight = nil
            case .maxWidth1920:
                updated.resizeMode = .exactWidth
                updated.resizeWidth = 1920
                updated.resizeHeight = nil
                updated.preserveAspectRatio = true
            case .maxWidth1280:
                updated.resizeMode = .exactWidth
                updated.resizeWidth = 1280
                updated.resizeHeight = nil
                updated.preserveAspectRatio = true
            case .maxWidth800:
                updated.resizeMode = .exactWidth
                updated.resizeWidth = 800
                updated.resizeHeight = nil
                updated.preserveAspectRatio = true
            }
            appState.updateOptions(for: appState.droppedFiles[index].id, options: updated)
        }

        if startConversion {
            appState.convertAll()
        }
    }

    static func runCompactMP4(appState: AppState) {
        let videoFiles = appState.droppedFiles.filter { $0.detectedFormat?.category == .video }
        guard !videoFiles.isEmpty else { return }

        let allSupportStandardRoute = videoFiles.allSatisfy { $0.availableOutputFormats.contains(.mp4) }
        if allSupportStandardRoute {
            for index in appState.droppedFiles.indices {
                guard appState.droppedFiles[index].detectedFormat?.category == .video else { continue }
                let id = appState.droppedFiles[index].id
                appState.updateOutputFormat(for: id, format: .mp4)
                appState.applyPreset(.videoMaximumCompatibility, for: id)
            }
            appState.convertAll()
            return
        }

        // Same-format MP4 inputs require an explicit MediaEngine job routed safely to a unique output URL
        let interactive = appState.resolveInteractiveOutputDirectoryIfNeeded()
        if interactive.cancelled {
            return
        }

        var jobs: [ConversionJob] = []
        let batchID = videoFiles.count > 1 ? UUID() : nil
        for file in videoFiles {
            guard let inFormat = file.detectedFormat else { continue }
            let outputDir = interactive.directory ?? OutputManager.resolveOutputDirectory(
                for: file.url,
                preference: appState.outputLocation,
                customDirectory: appState.customOutputDirectory
            )
            guard OutputManager.isOutputDirectoryValid(outputDir) else { continue }

            var opts = file.options
            opts.applyPreset(.videoMaximumCompatibility, inputFormat: inFormat, outputFormat: .mp4)
            if inFormat == .mp4 {
                opts.customOptions["audio_operation"] = "convert"
            }
            jobs.append(
                ConversionJob(
                    inputURLs: [file.url],
                    inputFormat: inFormat,
                    outputFormat: .mp4,
                    outputDirectory: outputDir,
                    options: opts,
                    batchID: batchID
                )
            )
        }

        guard !jobs.isEmpty else { return }
        appState.isConverting = true
        appState.conversionQueue.enqueue(jobs: jobs)
    }

    static func runTrim(appState: AppState, openVideoTrimSheet: (DroppedFile) -> Void) {
        if let firstVideo = appState.droppedFiles.first(where: { $0.detectedFormat?.category == .video }) {
            openVideoTrimSheet(firstVideo)
            return
        }
        if let firstAudio = appState.droppedFiles.first(where: { $0.detectedFormat?.category == .audio }) {
            appState.audioToolboxStore.selectedSection = .trim
            appState.audioToolboxStore.selectedFileIds = [firstAudio.id]
            appState.openAudioTools()
        }
    }

    static func runTranscribeSRT(
        appState: AppState,
        engine: OfflineSpeechTranscriptionEngine = .shared,
        coordinator: SmartBarTranscriptionCoordinator = .shared
    ) {
        coordinator.startTranscribeSRT(appState: appState, engine: engine)
    }

    static func runWhatsAppDiscord10MB(
        appState: AppState,
        coordinator: SmartBarTargetCompressionCoordinator = .shared
    ) {
        coordinator.startCompression(
            targetBytes: TargetSizeQuickPreset.discord10MB.targetBytes,
            appState: appState
        )
    }

    @discardableResult
    static func prepareOfficialDocumentPDF5MB(appState: AppState) -> (convertedToPDFCount: Int, pdfCompressionCount: Int) {
        var convertedCount = 0
        var existingPDFCount = 0

        for index in appState.droppedFiles.indices {
            let file = appState.droppedFiles[index]
            if file.detectedFormat == .pdf {
                existingPDFCount += 1
                var updated = file.options
                updated.targetFileSizeMB = TargetSizeQuickPreset.mb5.megabytes
                updated.targetFileSizeBytes = TargetSizeQuickPreset.mb5.targetBytes
                appState.updateOptions(for: file.id, options: updated)
            } else if file.availableOutputFormats.contains(.pdf) {
                appState.updateOutputFormat(for: file.id, format: .pdf)
                appState.applyPreset(.documentPDF, for: file.id)
                var updated = appState.droppedFiles[index].options
                updated.targetFileSizeMB = TargetSizeQuickPreset.mb5.megabytes
                updated.targetFileSizeBytes = TargetSizeQuickPreset.mb5.targetBytes
                updated.pdfDPI = min(updated.pdfDPI ?? 150.0, 150.0)
                updated.imageQuality = min(updated.imageQuality ?? 0.80, 0.80)
                appState.updateOptions(for: file.id, options: updated)
                convertedCount += 1
            }
        }
        return (convertedCount, existingPDFCount)
    }

    static func runOfficialDocumentPDF5MB(
        appState: AppState,
        coordinator: SmartBarTargetCompressionCoordinator = .shared
    ) {
        let prepared = prepareOfficialDocumentPDF5MB(appState: appState)
        if prepared.convertedToPDFCount > 0 {
            appState.convertAll()
        } else if prepared.pdfCompressionCount > 0 {
            coordinator.startCompression(
                targetBytes: TargetSizeQuickPreset.mb5.targetBytes,
                appState: appState
            )
        }
    }

    @discardableResult
    static func prepareStripPrivacyMetadataOptions(appState: AppState) -> Bool {
        var didModify = false
        for file in appState.droppedFiles {
            var updated = file.options
            if updated.preserveMetadata {
                updated.preserveMetadata = false
                appState.updateOptions(for: file.id, options: updated)
            }
            didModify = true
        }
        return didModify
    }

    static func routeToImageBackgroundRemoval(appState: AppState) {
        let firstImageURL = appState.droppedFiles.first(where: { $0.detectedFormat?.category == .image })?.url
        appState.openImageToolbox(section: .backgroundRemoval, imageURL: firstImageURL)
    }

    static func routeToVideoGifWebP(appState: AppState) {
        let firstVideoURL = appState.droppedFiles.first(where: { $0.detectedFormat?.category == .video })?.url
        appState.openVideoToolbox(section: .gifWebP, videoURL: firstVideoURL)
    }

    static func routeToVideoAutoSubtitles(appState: AppState) {
        let firstVideoURL = appState.droppedFiles.first(where: { $0.detectedFormat?.category == .video })?.url
        appState.openVideoToolbox(section: .subtitles, videoURL: firstVideoURL)
    }

    static func runPipeline(
        _ pipeline: AutomationPipeline,
        appState: AppState,
        coordinator: SmartBarPipelineCoordinator = .shared
    ) {
        coordinator.runPipeline(pipeline, appState: appState)
    }

    static func runStripPrivacyMetadata(appState: AppState) {
        guard prepareStripPrivacyMetadataOptions(appState: appState) else { return }

        let imageFiles = appState.droppedFiles.filter { $0.detectedFormat?.category == .image }
        if !imageFiles.isEmpty {
            runStripMetadata(appState: appState)
            return
        }

        let pdfFiles = appState.droppedFiles.filter { $0.detectedFormat == .pdf }
        if !pdfFiles.isEmpty {
            var pdfOpts = PDFCompressionOptions(
                profile: .maximumQuality,
                strategy: .quartzOptimized,
                stripMetadata: true
            )
            pdfOpts.password = nil
            var extra: [String: String] = [:]
            if let data = try? JSONEncoder().encode(pdfOpts),
               let json = String(data: data, encoding: .utf8) {
                extra["pdf_compress_config"] = json
            }
            appState.executePDFOperation(operation: "compress", files: pdfFiles, extraOptions: extra)
            return
        }

        appState.convertAll()
    }
}

@MainActor
final class SmartBarTranscriptionCoordinator: ObservableObject {
    static let shared = SmartBarTranscriptionCoordinator()

    @Published private(set) var isTranscribing = false
    private var activeTask: Task<Void, Never>?

    func startTranscribeSRT(
        appState: AppState,
        format: TranscriptionExportFormat = .srt,
        engine: OfflineSpeechTranscriptionEngine = .shared
    ) {
        guard !isTranscribing else { return }

        let mediaFiles = appState.droppedFiles.filter {
            $0.detectedFormat?.category == .audio || $0.detectedFormat?.category == .video
        }
        guard !mediaFiles.isEmpty else { return }

        let interactive = appState.resolveInteractiveOutputDirectoryIfNeeded()
        if interactive.cancelled {
            return
        }

        var targets: [(file: DroppedFile, outputDir: URL)] = []
        var unwritableDirs: [String] = []
        for file in mediaFiles {
            let outDir = interactive.directory ?? OutputManager.resolveOutputDirectory(
                for: file.url,
                preference: appState.outputLocation,
                customDirectory: appState.customOutputDirectory
            )
            if OutputManager.isOutputDirectoryValid(outDir) {
                targets.append((file, outDir))
            } else {
                unwritableDirs.append("\(file.url.lastPathComponent) → \(outDir.path)")
            }
        }

        if !unwritableDirs.isEmpty && targets.isEmpty {
            appState.showError(
                message: String(localized: "The destination folder is inaccessible or unwritable."),
                details: unwritableDirs.joined(separator: "\n")
            )
            return
        }

        guard !targets.isEmpty else { return }

        let snapshotTargets = targets
        let targetCount = snapshotTargets.count

        isTranscribing = true
        appState.dropFeedbackText = targetCount == 1
            ? String(localized: "Transcribing \(snapshotTargets[0].file.url.lastPathComponent) to \(format.shortLabel)...")
            : String(localized: "Transcribing \(targetCount) media files to \(format.shortLabel)...")

        let localeID = Locale.current.identifier
        let resolveAppState: @MainActor @Sendable () -> AppState? = { [weak appState] in appState }
        activeTask = Task { [weak self] in
            var outputs: [URL] = []
            var firstError: Error? = nil

            for (idx, item) in snapshotTargets.enumerated() {
                if Task.isCancelled { break }
                do {
                    let result = try await engine.transcribe(
                        inputURL: item.file.url,
                        to: format,
                        outputDirectory: item.outputDir,
                        localeIdentifier: localeID,
                        existingFileHandling: .createUnique
                    ) { progress in
                        Task { @MainActor in
                            guard let appState = resolveAppState() else { return }
                            if targetCount > 1 {
                                appState.dropFeedbackText = String(localized: "Transcribing \(idx + 1)/\(targetCount): \(progress.statusMessage)")
                            } else {
                                appState.dropFeedbackText = progress.statusMessage
                            }
                        }
                    }
                    outputs.append(result.outputURL)

                    if let appState = resolveAppState(), AppSettings.shared.saveConversionHistory {
                        let inFmt = item.file.detectedFormat?.displayName ?? item.file.url.pathExtension.uppercased()
                        let outSize = (try? FileManager.default.attributesOfItem(atPath: result.outputURL.path)[.size] as? Int64)
                        appState.historyManager.addEntry(
                            ConversionHistoryItem(
                                inputFilename: item.file.url.lastPathComponent,
                                inputFormatName: inFmt,
                                outputFilename: result.outputURL.lastPathComponent,
                                outputFormatName: format.fileFormat.displayName,
                                status: .completed,
                                inputSizeBytes: item.file.fileSize,
                                outputSizeBytes: outSize,
                                presetName: "Offline Speech-to-Text",
                                outputURLPath: result.outputURL.path,
                                inputURLPath: item.file.url.path,
                                duration: result.durationSeconds,
                                source: .manual
                            )
                        )
                    }
                } catch {
                    if firstError == nil {
                        firstError = error
                    }
                    break
                }
            }

            self?.isTranscribing = false
            self?.activeTask = nil

            guard let appState = resolveAppState() else { return }
            if let firstError {
                if let convErr = firstError as? ConversionError {
                    if case .cancelled = convErr {
                        appState.dropFeedbackText = String(localized: "Transcription cancelled")
                        return
                    }
                    appState.showError(
                        title: ErrorDetailsFormatter.title(for: convErr),
                        message: convErr.userFacingMessage,
                        suggestion: ErrorDetailsFormatter.suggestedAction(for: convErr),
                        details: convErr.technicalDetails
                    )
                } else {
                    appState.showError(message: firstError.localizedDescription)
                }
            } else if !outputs.isEmpty {
                appState.dropFeedbackText = outputs.count == 1
                    ? String(localized: "Saved subtitles: \(outputs[0].lastPathComponent)")
                    : String(localized: "Saved \(outputs.count) subtitle (.srt) files")
            }
        }
    }
}

@MainActor
final class SmartBarStitchCoordinator: ObservableObject {
    static let shared = SmartBarStitchCoordinator()

    @Published private(set) var isStitching = false

    func startStitch(
        direction: ImageStitchDirection,
        spacing: Int = 0,
        appState: AppState
    ) {
        guard !isStitching else { return }
        let imageFiles = appState.droppedFiles.filter { $0.detectedFormat?.category == .image }
        guard imageFiles.count >= 2, let first = imageFiles.first else { return }

        let interactive = appState.resolveInteractiveOutputDirectoryIfNeeded()
        if interactive.cancelled { return }

        let outputDir = interactive.directory ?? OutputManager.resolveOutputDirectory(
            for: first.url,
            preference: appState.outputLocation,
            customDirectory: appState.customOutputDirectory
        )
        guard OutputManager.isOutputDirectoryValid(outputDir) else {
            appState.showError(
                message: String(localized: "The destination folder is inaccessible or unwritable."),
                details: outputDir.path
            )
            return
        }

        let urls = imageFiles.map(\.url)
        let options = ImageStitchOptions(direction: direction, spacing: spacing)
        let resolveAppState: @MainActor @Sendable () -> AppState? = { [weak appState] in appState }

        isStitching = true
        appState.dropFeedbackText = String(localized: "Stitching \(urls.count) images...")

        Task { [weak self] in
            do {
                let result = try await ImageStitcherEngine.stitch(
                    inputURLs: urls,
                    outputDirectory: outputDir,
                    options: options
                )
                self?.isStitching = false
                guard let appState = resolveAppState() else { return }
                appState.dropFeedbackText = String(localized: "Stitched \(result.stitchedCount) images → \(result.outputURL.lastPathComponent)")
                if AppSettings.shared.saveConversionHistory {
                    appState.historyManager.addEntry(
                        ConversionHistoryItem(
                            inputFilename: first.url.lastPathComponent,
                            inputFormatName: first.detectedFormat?.displayName ?? "Image",
                            outputFilename: result.outputURL.lastPathComponent,
                            outputFormatName: options.outputFormat.displayName,
                            status: .completed,
                            inputSizeBytes: first.fileSize,
                            outputSizeBytes: result.fileSize,
                            presetName: "Stitch Images (\(direction.rawValue))",
                            outputURLPath: result.outputURL.path,
                            inputURLPath: first.url.path,
                            source: .manual
                        )
                    )
                }
            } catch {
                self?.isStitching = false
                guard let appState = resolveAppState() else { return }
                appState.showError(message: error.localizedDescription)
            }
        }
    }
}

@MainActor
final class SmartBarTargetCompressionCoordinator: ObservableObject {
    static let shared = SmartBarTargetCompressionCoordinator()

    @Published private(set) var isCompressing = false

    func startCompression(targetBytes: Int64, appState: AppState) {
        guard !isCompressing, targetBytes > 0 else { return }

        let targets = appState.droppedFiles.filter { file in
            guard let fmt = file.detectedFormat else { return false }
            return fmt == .pdf || fmt.category == .image || fmt.category == .video || fmt.category == .audio
        }
        guard !targets.isEmpty else { return }

        let targetLabel = ByteCountFormatter.string(fromByteCount: targetBytes, countStyle: .file)
        let pairs: [(file: DroppedFile, targetBytes: Int64)] = targets.map { ($0, targetBytes) }
        runTargetCompression(
            fileTargets: pairs,
            presetName: "Target Size (≤ \(targetLabel))",
            summaryTargetLabel: targetLabel,
            appState: appState
        )
    }

    func startPercentageCompression(percentage: Double, appState: AppState) {
        guard !isCompressing, percentage >= 5, percentage <= 95 else { return }

        let targets = appState.droppedFiles.filter { file in
            guard let fmt = file.detectedFormat else { return false }
            return fmt == .pdf || fmt.category == .image || fmt.category == .video || fmt.category == .audio
        }
        guard !targets.isEmpty else { return }

        let pairs: [(file: DroppedFile, targetBytes: Int64)] = targets.map { file in
            let computed = TargetSizeCompressionCoordinator.targetBytes(
                forPercentage: percentage,
                originalBytes: file.fileSize
            ) ?? TargetSizeQuickPreset.mb5.targetBytes
            return (file, computed)
        }
        let pctLabel = "\(Int(percentage.rounded()))%"
        runTargetCompression(
            fileTargets: pairs,
            presetName: "Target Size (\(pctLabel))",
            summaryTargetLabel: pctLabel,
            appState: appState
        )
    }

    private func runTargetCompression(
        fileTargets: [(file: DroppedFile, targetBytes: Int64)],
        presetName: String,
        summaryTargetLabel: String,
        appState: AppState
    ) {
        guard !fileTargets.isEmpty else { return }

        let interactive = appState.resolveInteractiveOutputDirectoryIfNeeded()
        if interactive.cancelled { return }

        var resolvedTargets: [(file: DroppedFile, outputDir: URL, targetBytes: Int64)] = []
        for entry in fileTargets {
            let dir = interactive.directory ?? OutputManager.resolveOutputDirectory(
                for: entry.file.url,
                preference: appState.outputLocation,
                customDirectory: appState.customOutputDirectory
            )
            if OutputManager.isOutputDirectoryValid(dir) {
                resolvedTargets.append((entry.file, dir, entry.targetBytes))
            }
        }

        guard !resolvedTargets.isEmpty else {
            appState.showError(message: String(localized: "The destination folder is inaccessible or unwritable."))
            return
        }

        let snapshotTargets = resolvedTargets
        let totalCount = snapshotTargets.count
        let resolveAppState: @MainActor @Sendable () -> AppState? = { [weak appState] in appState }

        isCompressing = true
        appState.dropFeedbackText = String(localized: "Compressing \(totalCount) file(s) (\(summaryTargetLabel))...")

        Task { [weak self] in
            var outputs: [TargetSizeCompressionResult] = []
            var firstError: Error? = nil

            for (index, item) in snapshotTargets.enumerated() {
                if Task.isCancelled { break }
                do {
                    let result = try await TargetSizeCompressionCoordinator.compress(
                        inputURL: item.file.url,
                        targetBytes: item.targetBytes,
                        outputDirectory: item.outputDir,
                        preferredOutputFormat: item.file.selectedOutputFormat
                    ) { progress in
                        let itemIndex = index
                        let statusMessage = progress.statusMessage
                        Task { @MainActor in
                            guard let appState = resolveAppState() else { return }
                            appState.dropFeedbackText = "(\(itemIndex + 1)/\(totalCount)) \(statusMessage)"
                        }
                    }
                    outputs.append(result)
                    if let appState = resolveAppState(), AppSettings.shared.saveConversionHistory {
                        appState.historyManager.addEntry(
                            ConversionHistoryItem(
                                inputFilename: item.file.url.lastPathComponent,
                                inputFormatName: item.file.detectedFormat?.displayName ?? "",
                                outputFilename: result.outputURL.lastPathComponent,
                                outputFormatName: result.outputFormat.displayName,
                                status: .completed,
                                inputSizeBytes: result.originalBytes,
                                outputSizeBytes: result.finalBytes,
                                presetName: presetName,
                                outputURLPath: result.outputURL.path,
                                inputURLPath: item.file.url.path,
                                source: .manual
                            )
                        )
                    }
                } catch {
                    if firstError == nil { firstError = error }
                    break
                }
            }

            self?.isCompressing = false
            guard let appState = resolveAppState() else { return }
            if let firstError {
                appState.showError(message: firstError.localizedDescription)
            } else if !outputs.isEmpty {
                let feedback = TargetSizeCompressionCoordinator.formatReductionFeedback(
                    for: outputs,
                    targetLabel: summaryTargetLabel
                )
                appState.dropFeedbackText = feedback.message
            }
        }
    }
}

@MainActor
final class SmartBarSharePackageCoordinator: ObservableObject {
    static let shared = SmartBarSharePackageCoordinator()

    @Published private(set) var isPackaging = false

    func createPackage(
        password: String?,
        archiveBaseName: String?,
        appState: AppState
    ) {
        guard !isPackaging, !appState.droppedFiles.isEmpty else { return }

        let inputs = appState.droppedFiles.map(\.url)
        let firstURL = inputs[0]
        let interactive = appState.resolveInteractiveOutputDirectoryIfNeeded()
        if interactive.cancelled { return }

        let destDir = interactive.directory ?? OutputManager.resolveOutputDirectory(
            for: firstURL,
            preference: appState.outputLocation,
            customDirectory: appState.customOutputDirectory
        )
        guard OutputManager.isOutputDirectoryValid(destDir) else {
            appState.showError(message: String(localized: "The destination folder is inaccessible or unwritable."))
            return
        }

        let baseName = archiveBaseName?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
            ? archiveBaseName!
            : (inputs.count == 1 ? FileFormat.baseNameByStrippingExtension(from: firstURL) + "_Shareable" : "ShareablePackage")
        let normalizedPassword = password?.isEmpty == true ? nil : password
        let totalInputBytes = appState.droppedFiles.reduce(Int64(0)) { $0 + $1.fileSize }
        let resolveAppState: @MainActor @Sendable () -> AppState? = { [weak appState] in appState }

        isPackaging = true
        appState.dropFeedbackText = String(localized: "Creating shareable ZIP package from \(inputs.count) file(s)...")

        Task { [weak self] in
            do {
                let zipURL = try await ArchiveInspectorEngine.createShareableZip(
                    inputs: inputs,
                    outputDirectory: destDir,
                    archiveBaseName: baseName,
                    password: normalizedPassword
                )
                self?.isPackaging = false
                guard let appState = resolveAppState() else { return }
                let zipBytes = (try? FileManager.default.attributesOfItem(atPath: zipURL.path)[.size] as? Int64) ?? 0
                let zipSizeLabel = ByteCountFormatter.string(fromByteCount: zipBytes, countStyle: .file)
                appState.dropFeedbackText = normalizedPassword != nil
                    ? String(localized: "Created encrypted package \"\(zipURL.lastPathComponent)\" (\(zipSizeLabel))")
                    : String(localized: "Created shareable ZIP \"\(zipURL.lastPathComponent)\" (\(zipSizeLabel))")

                if AppSettings.shared.saveConversionHistory {
                    appState.historyManager.addEntry(
                        ConversionHistoryItem(
                            inputFilename: firstURL.lastPathComponent,
                            inputFormatName: "\(inputs.count) item(s)",
                            outputFilename: zipURL.lastPathComponent,
                            outputFormatName: FileFormat.zip.displayName,
                            status: .completed,
                            inputSizeBytes: totalInputBytes,
                            outputSizeBytes: zipBytes,
                            presetName: normalizedPassword != nil ? "Encrypted Share Package" : "Shareable ZIP Package",
                            outputURLPath: zipURL.path,
                            inputURLPath: firstURL.path,
                            source: .manual
                        )
                    )
                }
            } catch {
                self?.isPackaging = false
                resolveAppState()?.showError(message: error.localizedDescription)
            }
        }
    }
}

@MainActor
final class SmartBarPipelineCoordinator: ObservableObject {
    static let shared = SmartBarPipelineCoordinator()

    @Published private(set) var isRunning = false
    private var activeTask: Task<Void, Never>?

    func runPipeline(_ pipeline: AutomationPipeline, appState: AppState) {
        guard !isRunning, !appState.droppedFiles.isEmpty else { return }

        let compatibleFiles = appState.droppedFiles.filter {
            SmartSuggestionEngine.isPipeline(pipeline, compatibleWith: $0)
        }
        guard !compatibleFiles.isEmpty else {
            appState.dropFeedbackText = String(localized: "No queued files are compatible with \"\(pipeline.name)\".")
            return
        }

        let interactive = appState.resolveInteractiveOutputDirectoryIfNeeded()
        if interactive.cancelled { return }

        var targets: [(file: DroppedFile, outputDir: URL)] = []
        var unwritableDirs: [String] = []
        for file in compatibleFiles {
            let outDir = interactive.directory ?? OutputManager.resolveOutputDirectory(
                for: file.url,
                preference: appState.outputLocation,
                customDirectory: appState.customOutputDirectory
            )
            if OutputManager.isOutputDirectoryValid(outDir) {
                targets.append((file, outDir))
            } else {
                unwritableDirs.append("\(file.url.lastPathComponent) → \(outDir.path)")
            }
        }

        if !unwritableDirs.isEmpty && targets.isEmpty {
            appState.showError(
                message: String(localized: "The destination folder is inaccessible or unwritable."),
                details: unwritableDirs.joined(separator: "\n")
            )
            return
        }

        guard !targets.isEmpty else { return }

        let snapshotTargets = targets
        let targetCount = snapshotTargets.count
        let resolveAppState: @MainActor @Sendable () -> AppState? = { [weak appState] in appState }

        isRunning = true
        appState.dropFeedbackText = targetCount == 1
            ? String(localized: "Running pipeline \"\(pipeline.name)\" on \(snapshotTargets[0].file.url.lastPathComponent)...")
            : String(localized: "Running pipeline \"\(pipeline.name)\" on \(targetCount) files...")

        activeTask = Task { [weak self] in
            var outputs: [URL] = []
            var firstError: Error? = nil

            for (idx, item) in snapshotTargets.enumerated() {
                if Task.isCancelled { break }
                do {
                    let result = try await PipelineRunner.run(
                        pipeline: pipeline,
                        inputURL: item.file.url,
                        outputDirectory: item.outputDir,
                        collisionPolicy: .createUnique
                    ) { _, stepMessage in
                        Task { @MainActor in
                            guard let appState = resolveAppState() else { return }
                            if targetCount > 1 {
                                appState.dropFeedbackText = "(\(idx + 1)/\(targetCount)) \(stepMessage)"
                            } else {
                                appState.dropFeedbackText = stepMessage
                            }
                        }
                    }
                    outputs.append(result.outputURL)

                    if let appState = resolveAppState(), AppSettings.shared.saveConversionHistory {
                        let inFmt = item.file.detectedFormat?.displayName ?? item.file.url.pathExtension.uppercased()
                        let outSize = (try? FileManager.default.attributesOfItem(atPath: result.outputURL.path)[.size] as? Int64)
                        appState.historyManager.addEntry(
                            ConversionHistoryItem(
                                inputFilename: item.file.url.lastPathComponent,
                                inputFormatName: inFmt,
                                outputFilename: result.outputURL.lastPathComponent,
                                outputFormatName: result.outputFormat.displayName,
                                status: .completed,
                                inputSizeBytes: item.file.fileSize,
                                outputSizeBytes: outSize,
                                presetName: pipeline.name,
                                outputURLPath: result.outputURL.path,
                                inputURLPath: item.file.url.path,
                                duration: result.duration,
                                source: .manual
                            )
                        )
                    }
                } catch {
                    if firstError == nil {
                        firstError = error
                    }
                    break
                }
            }

            self?.isRunning = false
            self?.activeTask = nil

            guard let appState = resolveAppState() else { return }
            if let firstError {
                if let convErr = firstError as? ConversionError {
                    if case .cancelled = convErr {
                        appState.dropFeedbackText = String(localized: "Pipeline cancelled")
                        return
                    }
                    appState.showError(
                        title: ErrorDetailsFormatter.title(for: convErr),
                        message: convErr.userFacingMessage,
                        suggestion: ErrorDetailsFormatter.suggestedAction(for: convErr),
                        details: convErr.technicalDetails
                    )
                } else {
                    appState.showError(message: firstError.localizedDescription)
                }
            } else if !outputs.isEmpty {
                appState.dropFeedbackText = outputs.count == 1
                    ? String(localized: "Pipeline saved: \(outputs[0].lastPathComponent)")
                    : String(localized: "Pipeline saved \(outputs.count) files")
            }
        }
    }
}

// MARK: - Contextual Smart Suggestion Bar View

struct ContextualSmartBarView: View {
    @Environment(\.locale) private var locale
    @EnvironmentObject private var appState: AppState
    @ObservedObject private var presetManager = PresetManager.shared
    @ObservedObject private var pipelineManager = PipelineManager.shared
    @ObservedObject private var transcriptionCoordinator = SmartBarTranscriptionCoordinator.shared
    @ObservedObject private var stitchCoordinator = SmartBarStitchCoordinator.shared
    @ObservedObject private var targetSizeCoordinator = SmartBarTargetCompressionCoordinator.shared
    @ObservedObject private var sharePackageCoordinator = SmartBarSharePackageCoordinator.shared
    @ObservedObject private var pipelineCoordinator = SmartBarPipelineCoordinator.shared
    @State private var trimSheetFile: DroppedFile?
    @State private var showCustomTargetPopover = false
    @State private var customTargetMBInput = "10"
    @State private var showSharePackagePopover = false
    @State private var packageArchiveName = "ShareablePackage"
    @State private var packagePassword = ""
    @State private var packageConfirmPassword = ""

    private var matchingPipelines: [AutomationPipeline] {
        SmartSuggestionEngine.matchingPipelines(
            for: appState.droppedFiles,
            from: pipelineManager.pipelines
        )
    }

    private var plan: SmartSuggestionPlan {
        SmartSuggestionEngine.suggest(
            for: appState.droppedFiles,
            pipelines: pipelineManager.pipelines,
            locale: locale
        )
    }

    var body: some View {
        if plan.category != .empty && !plan.actions.isEmpty {
            VStack(spacing: 0) {
                HStack(spacing: AppTheme.Spacing.sm) {
                    smartCategoryBadge

                    AppDivider()
                        .frame(width: 1, height: 16)

                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: AppTheme.Spacing.xs + 2) {
                            ForEach(Array(plan.actions.enumerated()), id: \.element.id) { idx, action in
                                if shouldInsertGroupDivider(at: idx, in: plan.actions) {
                                    AppDivider()
                                        .frame(width: 1, height: 14)
                                }
                                actionControl(for: action)
                            }
                        }
                        .padding(.vertical, 2)
                        .padding(.trailing, AppTheme.Spacing.lg)
                    }
                    .frame(minWidth: 0, maxWidth: .infinity)
                    .mask(
                        HStack(spacing: 0) {
                            Rectangle()
                                .fill(Color.black)
                            LinearGradient(
                                colors: [.black, .clear],
                                startPoint: .leading,
                                endPoint: .trailing
                            )
                            .frame(width: AppTheme.Spacing.xl)
                        }
                    )
                }
                .padding(.horizontal, AppTheme.Spacing.lg)
                .padding(.vertical, AppTheme.Spacing.xs + 2)
                .background(AppTheme.Colors.subtleSurface)

                AppDivider()
            }
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("filelist.smartBar")
            .sheet(item: $trimSheetFile) { file in
                let liveFile = appState.file(for: file.id) ?? file
                VideoTrimSheetView(file: liveFile) { trimRange, preferredFormat in
                    appState.updateVideoTrim(
                        for: liveFile.id,
                        trim: trimRange,
                        preferredOutputFormat: preferredFormat
                    )
                }
                .appPreferredColorScheme()
            }
        }
    }

    private static let utilityGroupActionIDs: Set<SmartSuggestionActionID> = [
        .targetSizeCompress,
        .goalWhatsAppDiscord10MB,
        .goalOfficialDocumentPDF5MB,
        .goalStripPrivacyMetadata,
        .shareablePackage,
        .batchRename,
        .runPipeline
    ]

    private func accessibilityIdentifier(for actionID: SmartSuggestionActionID) -> String {
        switch actionID {
        case .removeBackground:
            return "smartBar.quickAction.removeBackground"
        case .videoGif:
            return "smartBar.quickAction.videoGif"
        case .videoSubtitles:
            return "smartBar.quickAction.videoSubtitles"
        case .runPipeline:
            return "smartBar.quickAction.pipeline"
        default:
            return "smartbar.action.\(actionID.rawValue)"
        }
    }

    private func shouldInsertGroupDivider(at index: Int, in actions: [ContextualSmartAction]) -> Bool {
        guard index > 0 && index < actions.count else { return false }
        let currentIsUtility = Self.utilityGroupActionIDs.contains(actions[index].id)
        let prevIsUtility = Self.utilityGroupActionIDs.contains(actions[index - 1].id)
        return currentIsUtility && !prevIsUtility
    }

    private var smartCategoryBadge: some View {
        let localizedCategory = plan.category.localizedTitle(locale: locale)
        return HStack(spacing: AppTheme.Spacing.xs) {
            Image(systemName: "sparkles")
                .font(.caption2.weight(.semibold))
                .foregroundStyle(AppTheme.Colors.accent)
            Text(localizedCategory)
                .font(AppTheme.Typography.badgeLabel)
                .foregroundStyle(AppTheme.Colors.accent)
                .lineLimit(1)
        }
        .padding(.horizontal, AppTheme.Spacing.sm)
        .padding(.vertical, 4)
        .background(AppTheme.Colors.accentTint)
        .clipShape(Capsule())
        .overlay(
            Capsule()
                .strokeBorder(AppTheme.Colors.accent.opacity(0.28), lineWidth: 0.75)
        )
        .fixedSize(horizontal: true, vertical: false)
        .accessibilityLabel(String(localized: "Smart suggestions for \(localizedCategory)"))
        .accessibilityIdentifier("smartbar.categoryLabel")
    }

    @ViewBuilder
    private func actionControl(for action: ContextualSmartAction) -> some View {
        switch action.id {
        case .removeBackground:
            Menu {
                Button(AppLocalization.string("Open in Image Toolbox (Remove Background)", locale: locale)) {
                    SmartBarActionExecutor.routeToImageBackgroundRemoval(appState: appState)
                }
                Divider()
                Button(AppLocalization.string("Remove Background Now (Transparent PNG)", locale: locale)) {
                    SmartBarActionExecutor.runRemoveBackground(appState: appState)
                }
            } label: {
                Label(action.title, systemImage: action.systemImage)
                    .font(AppTheme.Typography.rowSubtitle)
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
            }
            .controlSize(.small)
            .fixedSize(horizontal: true, vertical: false)
            .disabled(!action.isEnabled || appState.isConverting)
            .help(action.helpText)
            .accessibilityLabel(action.title)
            .accessibilityIdentifier(accessibilityIdentifier(for: action.id))

        case .resizeImages:
            Menu {
                ForEach(SmartResizeOption.allCases) { option in
                    Button(LocalizedStringKey(option.rawValue)) {
                        SmartBarActionExecutor.applyResize(option, appState: appState)
                    }
                }
                Divider()
                Button("Open Image Toolbox Resize...") {
                    appState.selectedTab = .imageToolbox
                }
            } label: {
                Label(action.title, systemImage: action.systemImage)
                    .font(AppTheme.Typography.rowSubtitle)
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
            }
            .controlSize(.small)
            .fixedSize(horizontal: true, vertical: false)
            .disabled(!action.isEnabled || appState.isConverting)
            .help(action.helpText)
            .accessibilityLabel(action.title)
            .accessibilityIdentifier("smartbar.action.\(action.id.rawValue)")

        case .stitchImages:
            Menu {
                Button("Stitch Vertically") {
                    SmartBarStitchCoordinator.shared.startStitch(direction: .vertical, spacing: 0, appState: appState)
                }
                Button("Stitch Horizontally") {
                    SmartBarStitchCoordinator.shared.startStitch(direction: .horizontal, spacing: 0, appState: appState)
                }
                Divider()
                Button("Stitch Vertically (16 px Gap)") {
                    SmartBarStitchCoordinator.shared.startStitch(direction: .vertical, spacing: 16, appState: appState)
                }
                Button("Stitch Horizontally (16 px Gap)") {
                    SmartBarStitchCoordinator.shared.startStitch(direction: .horizontal, spacing: 16, appState: appState)
                }
            } label: {
                Label(
                    stitchCoordinator.isStitching ? String(localized: "Stitching...") : action.title,
                    systemImage: action.systemImage
                )
                .font(AppTheme.Typography.rowSubtitle)
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
            }
            .controlSize(.small)
            .fixedSize(horizontal: true, vertical: false)
            .disabled(!action.isEnabled || appState.isConverting || stitchCoordinator.isStitching)
            .help(action.helpText)
            .accessibilityLabel(action.title)
            .accessibilityIdentifier("smartbar.action.\(action.id.rawValue)")

        case .targetSizeCompress:
            Menu {
                ForEach(TargetSizeQuickPreset.allCases) { preset in
                    Button(preset.localizedTitle) {
                        SmartBarTargetCompressionCoordinator.shared.startCompression(
                            targetBytes: preset.targetBytes,
                            appState: appState
                        )
                    }
                }
                Divider()
                Section(String(localized: "By Percentage")) {
                    ForEach(TargetSizePercentagePreset.allCases) { pct in
                        Button(String(localized: "\(pct.localizedTitle) of Original")) {
                            SmartBarTargetCompressionCoordinator.shared.startPercentageCompression(
                                percentage: Double(pct.rawValue),
                                appState: appState
                            )
                        }
                    }
                }
                Divider()
                Button("Custom MB...") {
                    showCustomTargetPopover = true
                }
            } label: {
                Label(
                    targetSizeCoordinator.isCompressing ? String(localized: "Compressing...") : action.title,
                    systemImage: action.systemImage
                )
                .font(AppTheme.Typography.rowSubtitle)
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
            }
            .controlSize(.small)
            .fixedSize(horizontal: true, vertical: false)
            .disabled(!action.isEnabled || appState.isConverting || targetSizeCoordinator.isCompressing)
            .help(action.helpText)
            .accessibilityLabel(action.title)
            .accessibilityIdentifier("smartbar.action.\(action.id.rawValue)")
            .popover(isPresented: $showCustomTargetPopover) {
                let trimmedMB = customTargetMBInput.trimmingCharacters(in: .whitespacesAndNewlines)
                let normalizedMB = trimmedMB.replacingOccurrences(of: ",", with: ".")
                let parsedMB = Double(normalizedMB)
                let isValidMB = (parsedMB ?? 0) > 0

                VStack(alignment: .leading, spacing: AppTheme.Spacing.sm) {
                    Text("Custom Target File Size")
                        .font(AppTheme.Typography.rowTitleMedium)
                    HStack(spacing: AppTheme.Spacing.xs) {
                        TextField("e.g. 8", text: $customTargetMBInput)
                            .textFieldStyle(.roundedBorder)
                            .frame(width: 90)
                        Text("MB")
                            .font(AppTheme.Typography.rowSubtitle)
                            .foregroundStyle(.secondary)
                    }
                    if !trimmedMB.isEmpty && !isValidMB {
                        Text("> 0 MB")
                            .font(AppTheme.Typography.rowSubtitle)
                            .foregroundStyle(AppTheme.Colors.warning)
                    }
                    HStack {
                        Spacer()
                        Button("Cancel") {
                            showCustomTargetPopover = false
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)

                        Button("Compress") {
                            if let mb = parsedMB, mb > 0 {
                                showCustomTargetPopover = false
                                SmartBarTargetCompressionCoordinator.shared.startCompression(
                                    targetBytes: Int64((mb * 1_000_000.0).rounded()),
                                    appState: appState
                                )
                            }
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                        .disabled(!isValidMB)
                    }
                }
                .padding(AppTheme.Spacing.md)
                .frame(width: 240)
            }

        case .applySavedPreset:
            Menu {
                if presetManager.presets.isEmpty {
                    Text("No saved presets")
                } else {
                    ForEach(presetManager.presets) { preset in
                        Button {
                            let validation = presetManager.apply(preset: preset, to: appState)
                            let count = validation.compatibleURLs.count
                            if count == 0 {
                                appState.dropFeedbackText = String(localized: "No files compatible with \"\(preset.name)\"")
                            } else if count == 1 {
                                appState.dropFeedbackText = String(localized: "Applied preset \"\(preset.name)\" to 1 file")
                            } else {
                                appState.dropFeedbackText = String(localized: "Applied preset \"\(preset.name)\" to \(count) files")
                            }
                        } label: {
                            Label(preset.name, systemImage: "wand.and.stars")
                        }
                    }
                }
                Divider()
                Button("Manage Presets...") {
                    appState.selectedTab = .presets
                }
            } label: {
                Label(action.title, systemImage: action.systemImage)
                    .font(AppTheme.Typography.rowSubtitle)
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
            }
            .controlSize(.small)
            .fixedSize(horizontal: true, vertical: false)
            .disabled(!action.isEnabled || appState.isConverting)
            .help(action.helpText)
            .accessibilityLabel(action.title)
            .accessibilityIdentifier("smartbar.action.\(action.id.rawValue)")

        case .transcribeSRT:
            Menu {
                ForEach(TranscriptionExportFormat.allCases) { format in
                    Button(format.displayName) {
                        SmartBarTranscriptionCoordinator.shared.startTranscribeSRT(
                            appState: appState,
                            format: format
                        )
                    }
                }
            } label: {
                Label(
                    transcriptionCoordinator.isTranscribing ? String(localized: "Transcribing...") : action.title,
                    systemImage: action.systemImage
                )
                .font(AppTheme.Typography.rowSubtitle)
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
            }
            .controlSize(.small)
            .fixedSize(horizontal: true, vertical: false)
            .disabled(!action.isEnabled || appState.isConverting || transcriptionCoordinator.isTranscribing)
            .help(action.helpText)
            .accessibilityLabel(action.title)
            .accessibilityIdentifier("smartbar.action.\(action.id.rawValue)")

        case .shareablePackage:
            Menu {
                Button {
                    SmartBarSharePackageCoordinator.shared.createPackage(
                        password: nil,
                        archiveBaseName: nil,
                        appState: appState
                    )
                } label: {
                    Label("Create Shareable ZIP", systemImage: "shippingbox.fill")
                }

                Button {
                    packagePassword = ""
                    packageConfirmPassword = ""
                    showSharePackagePopover = true
                } label: {
                    Label("Password-Protected ZIP...", systemImage: "lock.doc")
                }
            } label: {
                Label(
                    sharePackageCoordinator.isPackaging ? String(localized: "Packaging...") : action.title,
                    systemImage: action.systemImage
                )
                .font(AppTheme.Typography.rowSubtitle)
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
            }
            .controlSize(.small)
            .fixedSize(horizontal: true, vertical: false)
            .disabled(!action.isEnabled || appState.isConverting || sharePackageCoordinator.isPackaging)
            .help(action.helpText)
            .accessibilityLabel(action.title)
            .accessibilityIdentifier("smartbar.action.\(action.id.rawValue)")
            .popover(isPresented: $showSharePackagePopover) {
                let hasMismatch = !packageConfirmPassword.isEmpty && packagePassword != packageConfirmPassword
                VStack(alignment: .leading, spacing: AppTheme.Spacing.sm) {
                    Text("Encrypted Shareable ZIP")
                        .font(AppTheme.Typography.rowTitleMedium)
                    TextField("Archive Name", text: $packageArchiveName)
                        .textFieldStyle(.roundedBorder)
                    SecureField("Password", text: $packagePassword)
                        .textFieldStyle(.roundedBorder)
                    SecureField("Confirm Password", text: $packageConfirmPassword)
                        .textFieldStyle(.roundedBorder)
                    if hasMismatch {
                        Text("Passwords do not match.")
                            .font(AppTheme.Typography.rowSubtitle)
                            .foregroundStyle(AppTheme.Colors.error)
                    }
                    HStack {
                        Spacer()
                        Button("Cancel") {
                            showSharePackagePopover = false
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)

                        Button("Create ZIP") {
                            let pwd = packagePassword
                            packagePassword = ""
                            packageConfirmPassword = ""
                            showSharePackagePopover = false
                            SmartBarSharePackageCoordinator.shared.createPackage(
                                password: pwd,
                                archiveBaseName: packageArchiveName,
                                appState: appState
                            )
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                        .disabled(packagePassword.isEmpty || packagePassword != packageConfirmPassword)
                    }
                }
                .padding(AppTheme.Spacing.md)
                .frame(width: 260)
            }

        case .runPipeline:
            let matched = matchingPipelines
            Menu {
                ForEach(matched) { pipeline in
                    Button {
                        SmartBarActionExecutor.runPipeline(pipeline, appState: appState)
                    } label: {
                        if pipeline.isPinnedForQuickActions {
                            Label(pipeline.name, systemImage: "pin.fill")
                        } else {
                            Label(pipeline.name, systemImage: "point.3.connected.trianglepath.dotted")
                        }
                    }
                }
                Divider()
                Button(AppLocalization.string("Open in Pipelines...", locale: locale)) {
                    if let top = matched.first {
                        pipelineManager.selectedPipelineID = top.id
                    }
                    presetManager.requestedSection = .pipelines
                    appState.selectedTab = .presets
                }
            } label: {
                Label(
                    pipelineCoordinator.isRunning
                        ? AppLocalization.string("Running Pipeline...", locale: locale)
                        : action.title,
                    systemImage: action.systemImage
                )
                .font(AppTheme.Typography.rowSubtitle)
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
            }
            .controlSize(.small)
            .fixedSize(horizontal: true, vertical: false)
            .disabled(!action.isEnabled || appState.isConverting || pipelineCoordinator.isRunning)
            .help(action.helpText)
            .accessibilityLabel(action.title)
            .accessibilityIdentifier(accessibilityIdentifier(for: action.id))

        default:
            if action.isPrimary {
                Button {
                    trigger(action.id)
                } label: {
                    Label(action.title, systemImage: action.systemImage)
                        .font(AppTheme.Typography.rowSubtitle)
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                }
                .controlSize(.small)
                .buttonStyle(.borderedProminent)
                .tint(.accentColor)
                .fixedSize(horizontal: true, vertical: false)
                .disabled(!action.isEnabled || appState.isConverting)
                .help(action.helpText)
                .accessibilityLabel(action.title)
                .accessibilityIdentifier(accessibilityIdentifier(for: action.id))
            } else {
                let isBusyTranscribing = (action.id == .transcribeSRT && transcriptionCoordinator.isTranscribing)
                let isBusyCompressing = (
                    (action.id == .goalWhatsAppDiscord10MB || action.id == .goalOfficialDocumentPDF5MB)
                    && targetSizeCoordinator.isCompressing
                )
                Button {
                    trigger(action.id)
                } label: {
                    Label(
                        isBusyTranscribing
                            ? String(localized: "Transcribing...")
                            : (isBusyCompressing ? String(localized: "Compressing...") : action.title),
                        systemImage: action.systemImage
                    )
                    .font(AppTheme.Typography.rowSubtitle)
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
                }
                .controlSize(.small)
                .buttonStyle(.bordered)
                .fixedSize(horizontal: true, vertical: false)
                .disabled(!action.isEnabled || appState.isConverting || isBusyTranscribing || isBusyCompressing)
                .help(action.helpText)
                .accessibilityLabel(action.title)
                .accessibilityIdentifier(accessibilityIdentifier(for: action.id))
            }
        }
    }

    private func trigger(_ actionID: SmartSuggestionActionID) {
        switch actionID {
        case .compressPDF, .convertToDOCX, .pdfToImages, .ocrPDF:
            SmartBarActionExecutor.runPDFAction(actionID, appState: appState)
        case .webpOptimize:
            SmartBarActionExecutor.runWebPOptimize(appState: appState)
        case .removeBackground:
            SmartBarActionExecutor.runRemoveBackground(appState: appState)
        case .stripMetadata:
            SmartBarActionExecutor.runStripMetadata(appState: appState)
        case .extractMP3:
            appState.quickConvert(to: .mp3)
        case .compactMP4:
            SmartBarActionExecutor.runCompactMP4(appState: appState)
        case .iphoneRingtoneM4R:
            appState.quickConvert(to: .m4r)
        case .trimMedia:
            SmartBarActionExecutor.runTrim(appState: appState) { videoFile in
                trimSheetFile = videoFile
            }
        case .transcribeSRT:
            SmartBarActionExecutor.runTranscribeSRT(appState: appState)
        case .videoGif:
            SmartBarActionExecutor.routeToVideoGifWebP(appState: appState)
        case .videoSubtitles:
            SmartBarActionExecutor.routeToVideoAutoSubtitles(appState: appState)
        case .goalWhatsAppDiscord10MB:
            SmartBarActionExecutor.runWhatsAppDiscord10MB(appState: appState)
        case .goalOfficialDocumentPDF5MB:
            SmartBarActionExecutor.runOfficialDocumentPDF5MB(appState: appState)
        case .goalStripPrivacyMetadata:
            SmartBarActionExecutor.runStripPrivacyMetadata(appState: appState)
        case .batchRename:
            BatchRenamerSheetController.shared.open()
        case .convertAll:
            appState.convertAll()
        case .resizeImages, .applySavedPreset, .stitchImages, .targetSizeCompress, .shareablePackage, .runPipeline:
            break
        }
    }
}
