import Foundation
import AppKit
import UniformTypeIdentifiers
import os.log

// MARK: - Custom Workflow Document Types

extension UTType {
    static let localConvertPipeline = UTType(exportedAs: "com.localconvert.pipeline", conformingTo: .json)
    static let localConvertPreset = UTType(exportedAs: "com.localconvert.preset", conformingTo: .json)
    static let localConvertWorkflow = UTType(exportedAs: "com.localconvert.workflow", conformingTo: .json)
}

// MARK: - Export Envelope Models

struct ExportedPresetEnvelope: Codable, Equatable, Sendable {
    let schemaVersion: Int
    let exportedAt: Date
    let appVersion: String
    let preset: SavedPreset

    init(
        schemaVersion: Int = WorkflowShareCoordinator.currentSchemaVersion,
        exportedAt: Date = Date(),
        appVersion: String = WorkflowShareCoordinator.currentAppVersion(),
        preset: SavedPreset
    ) {
        self.schemaVersion = schemaVersion
        self.exportedAt = exportedAt
        self.appVersion = appVersion
        self.preset = preset
    }
}

struct ExportedPipelineEnvelope: Codable, Equatable, Sendable {
    let schemaVersion: Int
    let exportedAt: Date
    let appVersion: String
    let pipeline: AutomationPipeline

    init(
        schemaVersion: Int = WorkflowShareCoordinator.currentSchemaVersion,
        exportedAt: Date = Date(),
        appVersion: String = WorkflowShareCoordinator.currentAppVersion(),
        pipeline: AutomationPipeline
    ) {
        self.schemaVersion = schemaVersion
        self.exportedAt = exportedAt
        self.appVersion = appVersion
        self.pipeline = pipeline
    }
}

// MARK: - Error & Import Result Models

enum WorkflowShareError: Error, LocalizedError, Equatable, Sendable {
    case fileTooLarge(Int64)
    case unreadableFile
    case invalidSchemaVersion(Int)
    case corruptedPayload(String)
    case emptyName
    case emptyPipelineSteps
    case unsupportedFileExtension(String)

    var errorDescription: String? {
        switch self {
        case .fileTooLarge(let byteCount):
            let formattedSize = ByteCountFormatter.string(fromByteCount: byteCount, countStyle: .file)
            let formattedLimit = ByteCountFormatter.string(
                fromByteCount: WorkflowShareCoordinator.maxImportFileSizeBytes,
                countStyle: .file
            )
            return String(localized: "The workflow file is too large (\(formattedSize)). Maximum allowed size is \(formattedLimit).")
        case .unreadableFile:
            return String(localized: "The selected workflow file could not be read or is not a valid regular file.")
        case .invalidSchemaVersion(let version):
            return String(localized: "Unsupported workflow schema version (\(version)). Please update LocalConvert to import this file.")
        case .corruptedPayload(let detail):
            return String(localized: "The workflow file is corrupted or does not match the expected format: \(detail)")
        case .emptyName:
            return String(localized: "The imported workflow cannot have an empty name.")
        case .emptyPipelineSteps:
            return String(localized: "The imported pipeline does not contain any steps.")
        case .unsupportedFileExtension(let ext):
            let label = ext.isEmpty ? "(none)" : ".\(ext)"
            return String(localized: "Unsupported workflow file extension '\(label)'. Expected .lcpreset, .lcpipeline, or .json.")
        }
    }
}

enum WorkflowImportedItem: Sendable, Equatable {
    case preset(SavedPreset)
    case pipeline(AutomationPipeline)
}

// MARK: - Workflow Share Coordinator

enum WorkflowShareCoordinator {

    private static let logger = Logger(subsystem: "com.localconvert.app", category: "WorkflowShareCoordinator")

    static let currentSchemaVersion: Int = 1
    static let maxImportFileSizeBytes: Int64 = 2 * 1024 * 1024
    static let presetFileExtension = "lcpreset"
    static let pipelineFileExtension = "lcpipeline"
    static let workflowBundleFileExtension = "lcworkflow"

    private struct EnvelopeSchemaProbe: Decodable {
        let schemaVersion: Int?
    }

    static func currentAppVersion() -> String {
        AppVersionInfo.current().marketingVersion
    }

    // MARK: - Encoding & Decoding

    private static func encodeEnvelope<T: Encodable>(_ envelope: T) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return try encoder.encode(envelope)
    }

    static func encodePreset(_ preset: SavedPreset, appVersion: String = currentAppVersion()) throws -> Data {
        let envelope = ExportedPresetEnvelope(
            schemaVersion: currentSchemaVersion,
            exportedAt: Date(),
            appVersion: appVersion,
            preset: preset
        )
        return try encodeEnvelope(envelope)
    }

    static func encodePipeline(_ pipeline: AutomationPipeline, appVersion: String = currentAppVersion()) throws -> Data {
        let envelope = ExportedPipelineEnvelope(
            schemaVersion: currentSchemaVersion,
            exportedAt: Date(),
            appVersion: appVersion,
            pipeline: pipeline
        )
        return try encodeEnvelope(envelope)
    }

    private static func decodeEnvelope<T: Decodable>(_ type: T.Type, from data: Data) throws -> T {
        guard Int64(data.count) <= maxImportFileSizeBytes else {
            throw WorkflowShareError.fileTooLarge(Int64(data.count))
        }

        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601

        if let probe = try? decoder.decode(EnvelopeSchemaProbe.self, from: data),
           let version = probe.schemaVersion,
           version != currentSchemaVersion {
            throw WorkflowShareError.invalidSchemaVersion(version)
        }

        do {
            return try decoder.decode(T.self, from: data)
        } catch let shareError as WorkflowShareError {
            throw shareError
        } catch {
            throw WorkflowShareError.corruptedPayload(ErrorDetailsFormatter.sanitize(error.localizedDescription))
        }
    }

    static func decodePreset(from data: Data, existingNames: Set<String> = []) throws -> SavedPreset {
        let envelope = try decodeEnvelope(ExportedPresetEnvelope.self, from: data)

        guard envelope.schemaVersion == currentSchemaVersion else {
            throw WorkflowShareError.invalidSchemaVersion(envelope.schemaVersion)
        }

        let trimmedName = envelope.preset.name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty else {
            throw WorkflowShareError.emptyName
        }

        var imported = envelope.preset
        imported.id = UUID()
        imported.name = resolveUniqueName(trimmedName, existingNames: existingNames)
        imported.isBuiltIn = false
        imported.isPinnedForQuickActions = false
        let now = Date()
        imported.createdAt = now
        imported.modifiedAt = now
        return imported
    }

    static func decodePipeline(from data: Data, existingNames: Set<String> = []) throws -> AutomationPipeline {
        let envelope = try decodeEnvelope(ExportedPipelineEnvelope.self, from: data)

        guard envelope.schemaVersion == currentSchemaVersion else {
            throw WorkflowShareError.invalidSchemaVersion(envelope.schemaVersion)
        }

        let trimmedName = envelope.pipeline.name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty else {
            throw WorkflowShareError.emptyName
        }

        guard !envelope.pipeline.steps.isEmpty else {
            throw WorkflowShareError.emptyPipelineSteps
        }

        var imported = envelope.pipeline
        imported.id = UUID()
        imported.name = resolveUniqueName(trimmedName, existingNames: existingNames)
        imported.isBuiltIn = false
        imported.isPinnedForQuickActions = false
        let now = Date()
        imported.createdAt = now
        imported.updatedAt = now
        imported.steps = imported.steps.map { step in
            var copy = step
            copy.id = UUID()
            return copy
        }
        return imported
    }

    // MARK: - File Export & Import

    static func exportPreset(_ preset: SavedPreset, to url: URL) throws {
        let data = try encodePreset(preset)
        try writeWorkflowData(data, to: url)
    }

    static func exportPipeline(_ pipeline: AutomationPipeline, to url: URL) throws {
        let data = try encodePipeline(pipeline)
        try writeWorkflowData(data, to: url)
    }

    // MARK: - Shareable Workflow Bundle (.lcworkflow)

    static func encodeWorkflowBundle(_ bundle: WorkflowBundleEnvelope) throws -> Data {
        try encodeEnvelope(bundle)
    }

    static func exportWorkflowBundle(_ bundle: WorkflowBundleEnvelope, to url: URL) throws {
        let data = try encodeWorkflowBundle(bundle)
        try writeWorkflowData(data, to: url)
    }

    static func inspectWorkflowBundleFile(
        from url: URL,
        localPresets: [SavedPreset] = [],
        localPipelines: [AutomationPipeline] = [],
        localWatchFolderTemplates: [PortableWatchFolderRuleTemplate] = [],
        localRenamePresets: [BatchRenameTemplatePreset] = []
    ) throws -> WorkflowBundleImportPreview {
        guard url.isFileURL else {
            throw WorkflowShareError.unreadableFile
        }
        let didStartScopedAccess = url.startAccessingSecurityScopedResource()
        defer {
            if didStartScopedAccess {
                url.stopAccessingSecurityScopedResource()
            }
        }
        let safeURL: URL
        switch FinderHandoffHandler.validateInputFileURL(url) {
        case .success(let validatedURL):
            safeURL = validatedURL
        case .failure:
            throw WorkflowShareError.unreadableFile
        }
        let values = try? safeURL.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
        guard values?.isRegularFile == true else {
            throw WorkflowShareError.unreadableFile
        }
        if let size = values?.fileSize, Int64(size) > maxImportFileSizeBytes {
            throw WorkflowShareError.fileTooLarge(Int64(size))
        }
        let data: Data
        do {
            data = try Data(contentsOf: safeURL)
        } catch {
            throw WorkflowShareError.unreadableFile
        }
        return try WorkflowBundleDecoder.decodePreview(
            from: data,
            sourceURL: safeURL,
            localPresets: localPresets,
            localPipelines: localPipelines,
            localWatchFolderTemplates: localWatchFolderTemplates,
            localRenamePresets: localRenamePresets
        )
    }

    @MainActor
    @discardableResult
    static func presentExportWorkflowBundlePanel(
        appState: AppState,
        presetManager: PresetManager = .shared,
        pipelineManager: PipelineManager = .shared,
        renamePresetStore: BatchRenameTemplatePresetStore = BatchRenameTemplatePresetStore()
    ) -> URL? {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.localConvertWorkflow]
        panel.canCreateDirectories = true
        panel.title = String(localized: "Export Workflow Bundle")
        panel.message = String(localized: "Save presets, pipelines, watch folder templates, and rename presets as a sanitized .\(workflowBundleFileExtension) bundle.")
        panel.nameFieldStringValue = "LocalConvert-Workflow.\(workflowBundleFileExtension)"

        guard panel.runModal() == .OK, let url = panel.url else {
            return nil
        }

        let bundle = WorkflowBundleSanitizer.sanitizeForExport(
            presets: presetManager.presets.filter { !$0.isBuiltIn },
            pipelines: pipelineManager.pipelines.filter { !$0.isBuiltIn },
            watchFolderRules: appState.watchFolderManager.rules,
            batchRenamePresets: renamePresetStore.loadCustomPresets()
        )
        do {
            try exportWorkflowBundle(bundle, to: url)
            appState.dropFeedbackText = String(localized: "Exported workflow bundle to \"\(url.lastPathComponent)\"")
            return url
        } catch {
            appState.showError(
                title: String(localized: "Export Failed"),
                message: error.localizedDescription
            )
            return nil
        }
    }

    @MainActor
    @discardableResult
    static func presentImportWorkflowBundlePanel(
        appState: AppState,
        presetManager: PresetManager = .shared,
        pipelineManager: PipelineManager = .shared,
        renamePresetStore: BatchRenameTemplatePresetStore = BatchRenameTemplatePresetStore()
    ) -> WorkflowBundleImportPreview? {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        panel.allowedContentTypes = [.localConvertWorkflow, .json]
        panel.title = String(localized: "Import Workflow Bundle")
        panel.message = String(localized: "Choose a .\(workflowBundleFileExtension) workflow bundle to preview before importing.")

        guard panel.runModal() == .OK, let url = panel.url else {
            return nil
        }

        do {
            let localWatchTemplates = WorkflowBundleSanitizer.portableWatchFolderTemplates(
                from: appState.watchFolderManager.rules
            )
            let preview = try inspectWorkflowBundleFile(
                from: url,
                localPresets: presetManager.presets,
                localPipelines: pipelineManager.pipelines,
                localWatchFolderTemplates: localWatchTemplates,
                localRenamePresets: renamePresetStore.loadCustomPresets()
            )
            appState.selectedTab = .presets
            appState.pendingWorkflowBundlePreview = preview
            return preview
        } catch {
            appState.showError(
                title: String(localized: "Import Failed"),
                message: error.localizedDescription
            )
            return nil
        }
    }

    static func importWorkflowFile(
        from url: URL,
        existingPresetNames: Set<String> = [],
        existingPipelineNames: Set<String> = []
    ) throws -> WorkflowImportedItem {
        guard url.isFileURL else {
            throw WorkflowShareError.unreadableFile
        }

        let didStartScopedAccess = url.startAccessingSecurityScopedResource()
        defer {
            if didStartScopedAccess {
                url.stopAccessingSecurityScopedResource()
            }
        }

        let safeURL: URL
        switch FinderHandoffHandler.validateInputFileURL(url) {
        case .success(let validatedURL):
            safeURL = validatedURL
        case .failure:
            throw WorkflowShareError.unreadableFile
        }

        let resourceValues = try? safeURL.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
        guard resourceValues?.isRegularFile == true else {
            throw WorkflowShareError.unreadableFile
        }

        let fileSize: Int64
        if let sizeInt = resourceValues?.fileSize {
            fileSize = Int64(sizeInt)
        } else if let attrs = try? FileManager.default.attributesOfItem(atPath: safeURL.path),
                  let sizeNum = attrs[.size] as? NSNumber {
            fileSize = sizeNum.int64Value
        } else {
            throw WorkflowShareError.unreadableFile
        }

        guard fileSize <= maxImportFileSizeBytes else {
            throw WorkflowShareError.fileTooLarge(fileSize)
        }

        let data: Data
        do {
            data = try Data(contentsOf: safeURL)
        } catch {
            throw WorkflowShareError.unreadableFile
        }

        guard Int64(data.count) <= maxImportFileSizeBytes else {
            throw WorkflowShareError.fileTooLarge(Int64(data.count))
        }

        let ext = safeURL.pathExtension.lowercased()
        switch ext {
        case presetFileExtension:
            return .preset(try decodePreset(from: data, existingNames: existingPresetNames))
        case pipelineFileExtension:
            return .pipeline(try decodePipeline(from: data, existingNames: existingPipelineNames))
        case "json":
            let rawObject: Any
            do {
                rawObject = try JSONSerialization.jsonObject(with: data, options: [])
            } catch {
                throw WorkflowShareError.corruptedPayload(ErrorDetailsFormatter.sanitize(error.localizedDescription))
            }
            guard let dictionary = rawObject as? [String: Any] else {
                throw WorkflowShareError.corruptedPayload(String(localized: "Expected a JSON object at the top level."))
            }
            if dictionary["pipeline"] != nil {
                return .pipeline(try decodePipeline(from: data, existingNames: existingPipelineNames))
            } else if dictionary["preset"] != nil {
                return .preset(try decodePreset(from: data, existingNames: existingPresetNames))
            } else {
                throw WorkflowShareError.corruptedPayload(String(localized: "JSON file does not contain a recognized preset or pipeline payload."))
            }
        default:
            throw WorkflowShareError.unsupportedFileExtension(safeURL.pathExtension)
        }
    }

    // MARK: - Helpers

    static func sanitizedFilename(for name: String, fallback: String) -> String {
        let cleaned = OutputManager.sanitizeFilenameComponent(name)
            .replacingOccurrences(of: "*", with: "_")
            .replacingOccurrences(of: "?", with: "_")
            .replacingOccurrences(of: "\"", with: "_")
            .replacingOccurrences(of: "<", with: "_")
            .replacingOccurrences(of: ">", with: "_")
            .replacingOccurrences(of: "|", with: "_")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return cleaned.isEmpty ? fallback : cleaned
    }

    private static func resolveUniqueName(_ baseName: String, existingNames: Set<String>) -> String {
        let trimmedBase = baseName.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalizedExisting = Set(
            existingNames.map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
        )

        if !normalizedExisting.contains(trimmedBase.lowercased()) {
            return trimmedBase
        }

        let firstCandidate = "\(trimmedBase)\(String(localized: " (Imported)"))"
        if !normalizedExisting.contains(firstCandidate.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()) {
            return firstCandidate
        }

        var counter = 2
        while true {
            let candidate = "\(trimmedBase)\(String(localized: " (Imported \(counter))"))"
            if !normalizedExisting.contains(candidate.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()) {
                return candidate
            }
            counter += 1
        }
    }

    private static func writeWorkflowData(_ data: Data, to url: URL) throws {
        guard url.isFileURL else {
            throw WorkflowShareError.unreadableFile
        }

        let didStartScopedAccess = url.startAccessingSecurityScopedResource()
        defer {
            if didStartScopedAccess {
                url.stopAccessingSecurityScopedResource()
            }
        }

        let parentDir = url.deletingLastPathComponent()
        try OutputReservationCoordinator.validateWritableDirectory(parentDir)

        var isDir: ObjCBool = false
        if FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir), isDir.boolValue {
            throw WorkflowShareError.unreadableFile
        }

        try data.write(to: url, options: .atomic)
    }

    // MARK: - AppKit Panels & Finder File Handling

    @MainActor
    @discardableResult
    static func presentExportPresetPanel(for preset: SavedPreset, appState: AppState) -> URL? {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.localConvertPreset]
        panel.canCreateDirectories = true
        panel.title = String(localized: "Export Preset")
        panel.message = String(localized: "Save this preset as a shareable .\(presetFileExtension) file.")
        let sanitized = sanitizedFilename(for: preset.name, fallback: "Preset")
        panel.nameFieldStringValue = "\(sanitized).\(presetFileExtension)"

        guard panel.runModal() == .OK, let url = panel.url else {
            return nil
        }

        do {
            try exportPreset(preset, to: url)
            appState.dropFeedbackText = String(localized: "Exported preset \"\(preset.name)\" to \"\(url.lastPathComponent)\"")
            logger.info("Exported preset '\(preset.name, privacy: .public)' to '\(url.lastPathComponent, privacy: .private)'")
            return url
        } catch {
            logger.error("Failed to export preset '\(preset.name, privacy: .public)': \(error.localizedDescription, privacy: .private)")
            appState.showError(
                title: String(localized: "Export Failed"),
                message: error.localizedDescription
            )
            return nil
        }
    }

    @MainActor
    @discardableResult
    static func presentImportPresetPanel(into presetManager: PresetManager = .shared, appState: AppState) -> SavedPreset? {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        panel.allowedContentTypes = [.localConvertPreset, .json]
        panel.title = String(localized: "Import Preset")
        panel.message = String(localized: "Choose a .\(presetFileExtension) or .json preset file to import.")

        guard panel.runModal() == .OK, let url = panel.url else {
            return nil
        }

        do {
            let existingNames = Set(presetManager.presets.map(\.name))
            let item = try importWorkflowFile(from: url, existingPresetNames: existingNames)
            switch item {
            case .preset(let imported):
                presetManager.save(preset: imported)
                presetManager.selectedPresetId = imported.id
                appState.dropFeedbackText = String(localized: "Imported preset \"\(imported.name)\"")
                logger.info("Imported preset '\(imported.name, privacy: .public)'")
                return imported
            case .pipeline:
                appState.showError(
                    title: String(localized: "Import Failed"),
                    message: String(localized: "The selected file contains an automation pipeline rather than a preset.")
                )
                return nil
            }
        } catch {
            logger.error("Failed to import preset from '\(url.lastPathComponent, privacy: .private)': \(error.localizedDescription, privacy: .private)")
            appState.showError(
                title: String(localized: "Import Failed"),
                message: error.localizedDescription
            )
            return nil
        }
    }

    @MainActor
    @discardableResult
    static func presentExportPipelinePanel(for pipeline: AutomationPipeline, appState: AppState) -> URL? {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.localConvertPipeline]
        panel.canCreateDirectories = true
        panel.title = String(localized: "Export Pipeline")
        panel.message = String(localized: "Save this automation pipeline as a shareable .\(pipelineFileExtension) file.")
        let sanitized = sanitizedFilename(for: pipeline.name, fallback: "Pipeline")
        panel.nameFieldStringValue = "\(sanitized).\(pipelineFileExtension)"

        guard panel.runModal() == .OK, let url = panel.url else {
            return nil
        }

        do {
            try exportPipeline(pipeline, to: url)
            appState.dropFeedbackText = String(localized: "Exported pipeline \"\(pipeline.name)\" to \"\(url.lastPathComponent)\"")
            logger.info("Exported pipeline '\(pipeline.name, privacy: .public)' to '\(url.lastPathComponent, privacy: .private)'")
            return url
        } catch {
            logger.error("Failed to export pipeline '\(pipeline.name, privacy: .public)': \(error.localizedDescription, privacy: .private)")
            appState.showError(
                title: String(localized: "Export Failed"),
                message: error.localizedDescription
            )
            return nil
        }
    }

    @MainActor
    @discardableResult
    static func presentImportPipelinePanel(into pipelineManager: PipelineManager = .shared, appState: AppState) -> AutomationPipeline? {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        panel.allowedContentTypes = [.localConvertPipeline, .json]
        panel.title = String(localized: "Import Pipeline")
        panel.message = String(localized: "Choose a .\(pipelineFileExtension) or .json pipeline file to import.")

        guard panel.runModal() == .OK, let url = panel.url else {
            return nil
        }

        do {
            let existingNames = Set(pipelineManager.pipelines.map(\.name))
            let item = try importWorkflowFile(from: url, existingPipelineNames: existingNames)
            switch item {
            case .pipeline(let imported):
                pipelineManager.save(imported)
                pipelineManager.selectedPipelineID = imported.id
                appState.dropFeedbackText = String(localized: "Imported pipeline \"\(imported.name)\"")
                logger.info("Imported pipeline '\(imported.name, privacy: .public)'")
                return imported
            case .preset:
                appState.showError(
                    title: String(localized: "Import Failed"),
                    message: String(localized: "The selected file contains a preset rather than an automation pipeline.")
                )
                return nil
            }
        } catch {
            logger.error("Failed to import pipeline from '\(url.lastPathComponent, privacy: .private)': \(error.localizedDescription, privacy: .private)")
            appState.showError(
                title: String(localized: "Import Failed"),
                message: error.localizedDescription
            )
            return nil
        }
    }

    @MainActor
    @discardableResult
    static func handleOpenedWorkflowURL(
        _ url: URL,
        presetManager: PresetManager = .shared,
        pipelineManager: PipelineManager = .shared,
        renamePresetStore: BatchRenameTemplatePresetStore = BatchRenameTemplatePresetStore(),
        appState: AppState
    ) -> Bool {
        do {
            if url.pathExtension.lowercased() == workflowBundleFileExtension {
                let localWatchTemplates = WorkflowBundleSanitizer.portableWatchFolderTemplates(
                    from: appState.watchFolderManager.rules
                )
                let preview = try inspectWorkflowBundleFile(
                    from: url,
                    localPresets: presetManager.presets,
                    localPipelines: pipelineManager.pipelines,
                    localWatchFolderTemplates: localWatchTemplates,
                    localRenamePresets: renamePresetStore.loadCustomPresets()
                )
                appState.pendingWorkflowBundlePreview = preview
                appState.selectedTab = .presets
                logger.info("Opened workflow bundle preview from '\(url.lastPathComponent, privacy: .private)' without mutating stores")
                return true
            }

            let existingPresetNames = Set(presetManager.presets.map(\.name))
            let existingPipelineNames = Set(pipelineManager.pipelines.map(\.name))
            let item = try importWorkflowFile(
                from: url,
                existingPresetNames: existingPresetNames,
                existingPipelineNames: existingPipelineNames
            )

            switch item {
            case .preset(let preset):
                presetManager.save(preset: preset)
                presetManager.selectedPresetId = preset.id
                presetManager.requestedSection = .presets
                appState.selectedTab = .presets
                appState.dropFeedbackText = String(localized: "Imported preset \"\(preset.name)\"")
                logger.info("Opened workflow preset '\(preset.name, privacy: .public)'")
            case .pipeline(let pipeline):
                pipelineManager.save(pipeline)
                pipelineManager.selectedPipelineID = pipeline.id
                presetManager.requestedSection = .pipelines
                appState.selectedTab = .presets
                appState.dropFeedbackText = String(localized: "Imported pipeline \"\(pipeline.name)\"")
                logger.info("Opened workflow pipeline '\(pipeline.name, privacy: .public)'")
            }

            return true
        } catch {
            logger.error("Failed to open workflow file '\(url.lastPathComponent, privacy: .private)': \(error.localizedDescription, privacy: .private)")
            appState.showError(
                title: String(localized: "Workflow Import Failed"),
                message: error.localizedDescription
            )
            return false
        }
    }
}
