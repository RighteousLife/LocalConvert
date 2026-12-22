import Foundation

// MARK: - Portable Watch Folder Rule Template

/// Sanitized, machine-independent template for a Watch Folder rule inside `.lcworkflow` bundles.
/// Never carries full local directory paths or security-scoped bookmark blobs.
struct PortableWatchFolderRuleTemplate: Identifiable, Codable, Equatable, Sendable {
    var id: UUID
    var name: String
    /// Non-path basename hint only (never `/Users/...` or absolute path).
    var folderDisplayNameHint: String
    var presetID: UUID
    var pipelineID: UUID?
    var includeSubdirectories: Bool
    var outputSubfolderName: String
    var collisionPolicy: ExistingFileHandling
    var settleDelaySeconds: TimeInterval
    var maxStabilityWaitSeconds: TimeInterval
    var allowedExtensions: [String]
    var filenameTemplate: String?
    var postAction: WatchFolderPostAction
    var maxAutoRetries: Int
    var retryBackoffSeconds: TimeInterval

    init(
        id: UUID = UUID(),
        name: String,
        folderDisplayNameHint: String = "Watched Folder",
        presetID: UUID,
        pipelineID: UUID? = nil,
        includeSubdirectories: Bool = false,
        outputSubfolderName: String = "Converted",
        collisionPolicy: ExistingFileHandling = .createUnique,
        settleDelaySeconds: TimeInterval = 1.5,
        maxStabilityWaitSeconds: TimeInterval = 30.0,
        allowedExtensions: [String] = [],
        filenameTemplate: String? = nil,
        postAction: WatchFolderPostAction = .keepSource,
        maxAutoRetries: Int = 0,
        retryBackoffSeconds: TimeInterval = 2.0
    ) {
        self.id = id
        self.name = name
        self.folderDisplayNameHint = folderDisplayNameHint
        self.presetID = presetID
        self.pipelineID = pipelineID
        self.includeSubdirectories = includeSubdirectories
        self.outputSubfolderName = WatchFolderOutputDestination.sanitizeSubfolderName(outputSubfolderName)
        self.collisionPolicy = collisionPolicy
        self.settleDelaySeconds = min(max(settleDelaySeconds, 0.05), 30.0)
        self.maxStabilityWaitSeconds = min(max(maxStabilityWaitSeconds, 0.2), 300.0)
        self.allowedExtensions = WatchFolderRule.normalizeExtensions(allowedExtensions)
        let trimmedTemplate = filenameTemplate?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.filenameTemplate = (trimmedTemplate?.isEmpty ?? true) ? nil : trimmedTemplate
        self.postAction = postAction
        self.maxAutoRetries = min(max(maxAutoRetries, 0), 5)
        self.retryBackoffSeconds = min(max(retryBackoffSeconds, 0.05), 60.0)
    }

    init(from rule: WatchFolderRule, redactionSummary: inout [String]) {
        let baseHint = URL(fileURLWithPath: rule.inputDirectoryPath).lastPathComponent
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if !rule.inputDirectoryPath.isEmpty {
            redactionSummary.append("Watch Folder '\(rule.name)': stripped local input path")
        }
        if rule.inputBookmarkData != nil {
            redactionSummary.append("Watch Folder '\(rule.name)': stripped security-scoped bookmark")
        }

        let subfolderName: String
        switch rule.outputDestination {
        case .subfolder(let name):
            subfolderName = name
        case .customDirectory(_, let bm):
            subfolderName = "Converted"
            redactionSummary.append("Watch Folder '\(rule.name)': stripped custom output directory")
            if bm != nil {
                redactionSummary.append("Watch Folder '\(rule.name)': stripped output bookmark")
            }
        case .presetDefault:
            subfolderName = "Converted"
        }

        self.init(
            id: rule.id,
            name: rule.name,
            folderDisplayNameHint: baseHint.isEmpty ? "Watched Folder" : baseHint,
            presetID: rule.presetID,
            pipelineID: rule.pipelineID,
            includeSubdirectories: rule.includeSubdirectories,
            outputSubfolderName: subfolderName,
            collisionPolicy: rule.collisionPolicy,
            settleDelaySeconds: rule.settleDelaySeconds,
            maxStabilityWaitSeconds: rule.maxStabilityWaitSeconds,
            allowedExtensions: rule.allowedExtensions,
            filenameTemplate: rule.filenameTemplate,
            postAction: rule.postAction,
            maxAutoRetries: rule.maxAutoRetries,
            retryBackoffSeconds: rule.retryBackoffSeconds
        )
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let id = try c.decode(UUID.self, forKey: .id)
        let name = try c.decode(String.self, forKey: .name)
        let rawHint = try c.decodeIfPresent(String.self, forKey: .folderDisplayNameHint) ?? "Watched Folder"
        let presetID = try c.decode(UUID.self, forKey: .presetID)
        let pipelineID = try c.decodeIfPresent(UUID.self, forKey: .pipelineID)
        let includeSubs = try c.decodeIfPresent(Bool.self, forKey: .includeSubdirectories) ?? false
        let outSub = try c.decodeIfPresent(String.self, forKey: .outputSubfolderName) ?? "Converted"
        let collision = try c.decodeIfPresent(ExistingFileHandling.self, forKey: .collisionPolicy) ?? .createUnique
        let settle = try c.decodeIfPresent(TimeInterval.self, forKey: .settleDelaySeconds) ?? 1.5
        let maxWait = try c.decodeIfPresent(TimeInterval.self, forKey: .maxStabilityWaitSeconds) ?? 30.0
        let exts = try c.decodeIfPresent([String].self, forKey: .allowedExtensions) ?? []
        let tmpl = try c.decodeIfPresent(String.self, forKey: .filenameTemplate)
        let postAction = try c.decodeIfPresent(WatchFolderPostAction.self, forKey: .postAction) ?? .keepSource
        let maxRetries = try c.decodeIfPresent(Int.self, forKey: .maxAutoRetries) ?? 0
        let backoff = try c.decodeIfPresent(TimeInterval.self, forKey: .retryBackoffSeconds) ?? 2.0

        self.init(
            id: id,
            name: name,
            folderDisplayNameHint: URL(fileURLWithPath: rawHint).lastPathComponent,
            presetID: presetID,
            pipelineID: pipelineID,
            includeSubdirectories: includeSubs,
            outputSubfolderName: outSub,
            collisionPolicy: collision,
            settleDelaySeconds: settle,
            maxStabilityWaitSeconds: maxWait,
            allowedExtensions: exts,
            filenameTemplate: tmpl,
            postAction: postAction,
            maxAutoRetries: maxRetries,
            retryBackoffSeconds: backoff
        )
    }
}

// MARK: - Workflow Bundle Envelope

struct WorkflowBundleEnvelope: Codable, Equatable, Sendable {
    static let expectedBundleKind = "localconvert.workflow"
    static let supportedSchemaVersion = 1

    let schemaVersion: Int
    let bundleKind: String
    let exportedAt: Date
    let appVersion: String
    var presets: [SavedPreset]
    var pipelines: [AutomationPipeline]
    var watchFolderTemplates: [PortableWatchFolderRuleTemplate]
    var batchRenamePresets: [BatchRenameTemplatePreset]
    var redactionSummary: [String]

    init(
        schemaVersion: Int = WorkflowBundleEnvelope.supportedSchemaVersion,
        bundleKind: String = WorkflowBundleEnvelope.expectedBundleKind,
        exportedAt: Date = Date(),
        appVersion: String = WorkflowShareCoordinator.currentAppVersion(),
        presets: [SavedPreset] = [],
        pipelines: [AutomationPipeline] = [],
        watchFolderTemplates: [PortableWatchFolderRuleTemplate] = [],
        batchRenamePresets: [BatchRenameTemplatePreset] = [],
        redactionSummary: [String] = []
    ) {
        self.schemaVersion = schemaVersion
        self.bundleKind = bundleKind
        self.exportedAt = exportedAt
        self.appVersion = appVersion
        self.presets = presets
        self.pipelines = pipelines
        self.watchFolderTemplates = watchFolderTemplates
        self.batchRenamePresets = batchRenamePresets
        self.redactionSummary = redactionSummary
    }

    var totalItemCount: Int {
        presets.count + pipelines.count + watchFolderTemplates.count + batchRenamePresets.count
    }

    var applyableItemCount: Int {
        presets.count + pipelines.count + batchRenamePresets.count
    }

    var isWatchFolderTemplateOnly: Bool {
        applyableItemCount == 0 && !watchFolderTemplates.isEmpty
    }
}

// MARK: - Skipped Entry & Semantic Diff Models

enum WorkflowBundleEntityKind: String, CaseIterable, Codable, Equatable, Sendable {
    case preset = "Preset"
    case pipeline = "Pipeline"
    case watchFolderTemplate = "Watch Folder Template"
    case batchRenamePreset = "Batch Rename Preset"

    var displayLabel: String {
        switch self {
        case .preset: return String(localized: "Preset")
        case .pipeline: return String(localized: "Pipeline")
        case .watchFolderTemplate: return String(localized: "Watch Folder Template")
        case .batchRenamePreset: return String(localized: "Batch Rename Preset")
        }
    }
}

struct WorkflowBundleSkippedItem: Identifiable, Equatable, Sendable {
    let id: UUID
    let section: WorkflowBundleEntityKind
    let index: Int
    let reason: String

    init(id: UUID = UUID(), section: WorkflowBundleEntityKind, index: Int, reason: String) {
        self.id = id
        self.section = section
        self.index = index
        self.reason = reason
    }
}

enum WorkflowBundleDiffChangeKind: String, Equatable, Sendable {
    case added
    case modified
    case unchanged

    var displayLabel: String {
        switch self {
        case .added: return String(localized: "New")
        case .modified: return String(localized: "Modified")
        case .unchanged: return String(localized: "Unchanged")
        }
    }
}

struct WorkflowBundleDiffItem: Identifiable, Equatable, Sendable {
    let id: String
    let entityKind: WorkflowBundleEntityKind
    let entityID: UUID
    let name: String
    let changeKind: WorkflowBundleDiffChangeKind
    let changedFields: [String]
}

struct WorkflowBundleDiffReport: Equatable, Sendable {
    let items: [WorkflowBundleDiffItem]

    var addedCount: Int { items.filter { $0.changeKind == .added }.count }
    var modifiedCount: Int { items.filter { $0.changeKind == .modified }.count }
    var unchangedCount: Int { items.filter { $0.changeKind == .unchanged }.count }
    var hasChanges: Bool { addedCount > 0 || modifiedCount > 0 }
}

struct WorkflowBundleImportPreview: Identifiable, Equatable, Sendable {
    let id: UUID
    let sourceURL: URL?
    let envelope: WorkflowBundleEnvelope
    let skippedItems: [WorkflowBundleSkippedItem]
    let diffReport: WorkflowBundleDiffReport
    let detectedRedactionNotices: [String]

    init(
        id: UUID = UUID(),
        sourceURL: URL? = nil,
        envelope: WorkflowBundleEnvelope,
        skippedItems: [WorkflowBundleSkippedItem],
        diffReport: WorkflowBundleDiffReport,
        detectedRedactionNotices: [String]
    ) {
        self.id = id
        self.sourceURL = sourceURL
        self.envelope = envelope
        self.skippedItems = skippedItems
        self.diffReport = diffReport
        self.detectedRedactionNotices = detectedRedactionNotices
    }
}

struct WorkflowBundleApplyResult: Equatable, Sendable {
    let appliedPresetCount: Int
    let appliedPipelineCount: Int
    let appliedRenamePresetCount: Int
    let retainedWatchFolderTemplateCount: Int

    var confirmationToastMessage: String {
        if retainedWatchFolderTemplateCount > 0 {
            return String(
                localized: "Imported workflow bundle (\(appliedPresetCount) presets, \(appliedPipelineCount) pipelines, \(appliedRenamePresetCount) rename presets; \(retainedWatchFolderTemplateCount) watch folder templates require local folder setup)."
            )
        }
        return String(
            localized: "Imported workflow bundle (\(appliedPresetCount) presets, \(appliedPipelineCount) pipelines, \(appliedRenamePresetCount) rename presets)."
        )
    }
}

// MARK: - Export Sanitizer

enum WorkflowBundleSanitizer: Sendable {
    private static let sensitiveOptionKeyFragments = [
        "password", "pwd", "secret", "token", "apikey", "api_key", "bookmark", "credential"
    ]

    static func sanitizeForExport(
        presets: [SavedPreset],
        pipelines: [AutomationPipeline],
        watchFolderRules: [WatchFolderRule],
        batchRenamePresets: [BatchRenameTemplatePreset],
        appVersion: String = WorkflowShareCoordinator.currentAppVersion(),
        exportedAt: Date = Date()
    ) -> WorkflowBundleEnvelope {
        var notices: [String] = []

        let sanitizedPresets = presets.map { sanitizePreset($0, notices: &notices) }
        let sanitizedPipelines = pipelines.map { sanitizePipeline($0, notices: &notices) }
        let sanitizedWatchTemplates = watchFolderRules.map { PortableWatchFolderRuleTemplate(from: $0, redactionSummary: &notices) }
        let sanitizedRenamePresets = batchRenamePresets.map { sanitizeRenamePreset($0, notices: &notices) }

        // Deduplicate notices deterministically
        var seenNotices = Set<String>()
        let uniqueNotices = notices.filter { seenNotices.insert($0).inserted }

        return WorkflowBundleEnvelope(
            schemaVersion: WorkflowBundleEnvelope.supportedSchemaVersion,
            bundleKind: WorkflowBundleEnvelope.expectedBundleKind,
            exportedAt: exportedAt,
            appVersion: appVersion,
            presets: sanitizedPresets,
            pipelines: sanitizedPipelines,
            watchFolderTemplates: sanitizedWatchTemplates,
            batchRenamePresets: sanitizedRenamePresets,
            redactionSummary: uniqueNotices
        )
    }

    static func portableWatchFolderTemplates(from rules: [WatchFolderRule]) -> [PortableWatchFolderRuleTemplate] {
        var ignoredNotices: [String] = []
        return rules.map { PortableWatchFolderRuleTemplate(from: $0, redactionSummary: &ignoredNotices) }
    }

    static func sanitizePreset(_ preset: SavedPreset, notices: inout [String]) -> SavedPreset {
        var copy = preset
        copy.isBuiltIn = false
        copy.isPinnedForQuickActions = false

        if case .customDirectory = copy.outputDestinationPolicy {
            copy.outputDestinationPolicy = .defaultLocation
            notices.append("Preset '\(preset.name)': stripped custom output directory")
        }

        var cleanCustomOptions: [String: String] = [:]
        for (key, value) in copy.options.customOptions {
            let lowerKey = key.lowercased()
            if sensitiveOptionKeyFragments.contains(where: { lowerKey.contains($0) }) {
                notices.append("Preset '\(preset.name)': stripped sensitive option '\(key)'")
                continue
            }
            if containsLocalUserPath(value) {
                notices.append("Preset '\(preset.name)': stripped local path in option '\(key)'")
                continue
            }
            cleanCustomOptions[key] = value
        }
        copy.options.customOptions = cleanCustomOptions

        if let desc = copy.description, containsLocalUserPath(desc) {
            copy.description = scrubUserPaths(in: desc)
            notices.append("Preset '\(preset.name)': redacted local path in description")
        }

        return copy
    }

    static func sanitizePipeline(_ pipeline: AutomationPipeline, notices: inout [String]) -> AutomationPipeline {
        var copy = pipeline
        copy.isBuiltIn = false
        copy.isPinnedForQuickActions = false
        if containsLocalUserPath(copy.name) {
            copy.name = scrubUserPaths(in: copy.name)
            notices.append("Pipeline '\(pipeline.name)': redacted local path in name")
        }
        if containsLocalUserPath(copy.description) {
            copy.description = scrubUserPaths(in: copy.description)
            notices.append("Pipeline '\(pipeline.name)': redacted local path in description")
        }
        copy.steps = copy.steps.map { step in
            var s = step
            if containsLocalUserPath(s.filenameTemplate) {
                s.filenameTemplate = scrubUserPaths(in: s.filenameTemplate)
                notices.append("Pipeline '\(pipeline.name)': redacted local path in rename template")
            }
            if containsLocalUserPath(s.audioExtractFormatRaw) {
                s.audioExtractFormatRaw = VideoToolboxAudioExportFormat.m4a.rawValue
                notices.append("Pipeline '\(pipeline.name)': redacted local path in audio extract option")
            }
            return s
        }
        return copy
    }

    static func sanitizeRenamePreset(_ preset: BatchRenameTemplatePreset, notices: inout [String]) -> BatchRenameTemplatePreset {
        var copy = preset
        copy.isBuiltIn = false
        if containsLocalUserPath(copy.name) {
            copy.name = scrubUserPaths(in: copy.name)
            notices.append("Batch Rename Preset '\(preset.name)': redacted local path in name")
        }
        if let tmpl = copy.rules.template, containsLocalUserPath(tmpl) {
            copy.rules.template = scrubUserPaths(in: tmpl)
            notices.append("Batch Rename Preset '\(preset.name)': redacted local path in template")
        }
        if containsLocalUserPath(copy.rules.findText) {
            copy.rules.findText = scrubUserPaths(in: copy.rules.findText)
            notices.append("Batch Rename Preset '\(preset.name)': redacted local path in findText")
        }
        if containsLocalUserPath(copy.rules.replaceText) {
            copy.rules.replaceText = scrubUserPaths(in: copy.rules.replaceText)
            notices.append("Batch Rename Preset '\(preset.name)': redacted local path in replaceText")
        }
        return copy
    }

    private static let localPathPattern = #"(?i)(?:file://[^\s'"\)\],;]+|(?:(?<![A-Za-z0-9])/(?:Users|Volumes|private|tmp)/[^\s:'"\)\],;]+|\\/(?:Users|Volumes|private|tmp)\\/[^\s:'"\)\],;]+))"#

    static func containsLocalUserPath(_ text: String) -> Bool {
        text.range(of: localPathPattern, options: .regularExpression) != nil
    }

    static func scrubUserPaths(in text: String) -> String {
        guard let regex = try? NSRegularExpression(pattern: localPathPattern) else {
            return text
        }
        return regex.stringByReplacingMatches(
            in: text,
            options: [],
            range: NSRange(location: 0, length: text.utf16.count),
            withTemplate: "<redacted>"
        )
    }
}

// MARK: - Resilient Decoder

enum WorkflowBundleDecoder: Sendable {
    static func decodePreview(
        from data: Data,
        sourceURL: URL? = nil,
        localPresets: [SavedPreset] = [],
        localPipelines: [AutomationPipeline] = [],
        localWatchFolderTemplates: [PortableWatchFolderRuleTemplate] = [],
        localRenamePresets: [BatchRenameTemplatePreset] = []
    ) throws -> WorkflowBundleImportPreview {
        guard Int64(data.count) <= WorkflowShareCoordinator.maxImportFileSizeBytes else {
            throw WorkflowShareError.fileTooLarge(Int64(data.count))
        }

        let rawObject: Any
        do {
            rawObject = try JSONSerialization.jsonObject(with: data, options: [])
        } catch {
            throw WorkflowShareError.corruptedPayload(ErrorDetailsFormatter.sanitize(error.localizedDescription))
        }

        guard let root = rawObject as? [String: Any] else {
            throw WorkflowShareError.corruptedPayload(String(localized: "Expected a JSON object at the top level."))
        }

        // Strict schemaVersion check BEFORE reading any section.
        guard let schemaVersion = root["schemaVersion"] as? Int else {
            throw WorkflowShareError.corruptedPayload(String(localized: "Missing or invalid schemaVersion."))
        }
        guard schemaVersion == WorkflowBundleEnvelope.supportedSchemaVersion else {
            throw WorkflowShareError.invalidSchemaVersion(schemaVersion)
        }

        if let kind = root["bundleKind"] as? String, kind != WorkflowBundleEnvelope.expectedBundleKind {
            throw WorkflowShareError.corruptedPayload(String(localized: "Unrecognized workflow bundle kind '\(kind)'."))
        }

        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601

        let appVersion = (root["appVersion"] as? String) ?? "unknown"
        let exportedAt: Date = {
            if let iso = root["exportedAt"] as? String {
                let fmt = ISO8601DateFormatter()
                return fmt.date(from: iso) ?? Date(timeIntervalSince1970: 0)
            }
            return Date(timeIntervalSince1970: 0)
        }()

        var skipped: [WorkflowBundleSkippedItem] = []
        var sanitizationNotices: [String] = (root["redactionSummary"] as? [String]) ?? []

        // Decode presets resiliently per item
        let decodedPresets: [SavedPreset] = decodeArray(
            root["presets"],
            kind: .preset,
            decoder: decoder,
            skipped: &skipped,
            validator: { preset in
                guard !preset.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                    return "Preset name is empty."
                }
                return nil
            }
        ).map { WorkflowBundleSanitizer.sanitizePreset($0, notices: &sanitizationNotices) }

        // Decode pipelines resiliently per item
        let decodedPipelines: [AutomationPipeline] = decodeArray(
            root["pipelines"],
            kind: .pipeline,
            decoder: decoder,
            skipped: &skipped,
            validator: { pipeline in
                guard !pipeline.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                    return "Pipeline name is empty."
                }
                guard !pipeline.steps.isEmpty else {
                    return "Pipeline '\(pipeline.name)' has no steps."
                }
                return nil
            }
        ).map { WorkflowBundleSanitizer.sanitizePipeline($0, notices: &sanitizationNotices) }

        // Decode portable watch folder templates resiliently per item
        let decodedWatchTemplates: [PortableWatchFolderRuleTemplate] = decodeArray(
            root["watchFolderTemplates"],
            kind: .watchFolderTemplate,
            decoder: decoder,
            skipped: &skipped,
            validator: { tmpl in
                guard !tmpl.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                    return "Watch Folder template name is empty."
                }
                return nil
            }
        )

        // Decode batch rename template presets resiliently per item
        let decodedRenamePresets: [BatchRenameTemplatePreset] = decodeArray(
            root["batchRenamePresets"],
            kind: .batchRenamePreset,
            decoder: decoder,
            skipped: &skipped,
            validator: { preset in
                guard !preset.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                    return "Batch Rename preset name is empty."
                }
                return nil
            }
        ).map { WorkflowBundleSanitizer.sanitizeRenamePreset($0, notices: &sanitizationNotices) }

        let envelope = WorkflowBundleEnvelope(
            schemaVersion: schemaVersion,
            bundleKind: WorkflowBundleEnvelope.expectedBundleKind,
            exportedAt: exportedAt,
            appVersion: appVersion,
            presets: decodedPresets,
            pipelines: decodedPipelines,
            watchFolderTemplates: decodedWatchTemplates,
            batchRenamePresets: decodedRenamePresets,
            redactionSummary: Array(Set(sanitizationNotices)).sorted()
        )

        let diffReport = WorkflowBundleDiffEngine.diff(
            bundle: envelope,
            againstLocalPresets: localPresets,
            localPipelines: localPipelines,
            localWatchFolderTemplates: localWatchFolderTemplates,
            localRenamePresets: localRenamePresets
        )

        return WorkflowBundleImportPreview(
            sourceURL: sourceURL,
            envelope: envelope,
            skippedItems: skipped,
            diffReport: diffReport,
            detectedRedactionNotices: envelope.redactionSummary
        )
    }

    private static func decodeArray<T: Decodable>(
        _ rawValue: Any?,
        kind: WorkflowBundleEntityKind,
        decoder: JSONDecoder,
        skipped: inout [WorkflowBundleSkippedItem],
        validator: (T) -> String?
    ) -> [T] {
        guard let rawValue else { return [] }
        guard let rawArray = rawValue as? [Any] else {
            skipped.append(WorkflowBundleSkippedItem(section: kind, index: 0, reason: "Section is not a JSON array."))
            return []
        }

        var results: [T] = []
        results.reserveCapacity(rawArray.count)
        for (index, element) in rawArray.enumerated() {
            guard JSONSerialization.isValidJSONObject(element),
                  let elemData = try? JSONSerialization.data(withJSONObject: element) else {
                skipped.append(WorkflowBundleSkippedItem(section: kind, index: index, reason: "Entry is not a valid JSON object."))
                continue
            }
            do {
                let decoded = try decoder.decode(T.self, from: elemData)
                if let validationIssue = validator(decoded) {
                    skipped.append(WorkflowBundleSkippedItem(section: kind, index: index, reason: validationIssue))
                    continue
                }
                results.append(decoded)
            } catch {
                skipped.append(
                    WorkflowBundleSkippedItem(
                        section: kind,
                        index: index,
                        reason: ErrorDetailsFormatter.sanitize(error.localizedDescription)
                    )
                )
            }
        }
        return results
    }
}

// MARK: - Deterministic Semantic Diff Engine

enum WorkflowBundleDiffEngine: Sendable {
    /// Fields explicitly excluded from semantic diff because they are ephemeral export metadata.
    /// Persistent cross-entity reference UUIDs (`id`, `presetID`, `pipelineID`) are PRESERVED.
    private static let ephemeralKeys: Set<String> = [
        "exportedAt", "appVersion", "createdAt", "modifiedAt", "updatedAt",
        "isPinnedForQuickActions", "isBuiltIn", "redactionSummary"
    ]

    static func diff(
        bundle: WorkflowBundleEnvelope,
        againstLocalPresets localPresets: [SavedPreset],
        localPipelines: [AutomationPipeline],
        localWatchFolderTemplates: [PortableWatchFolderRuleTemplate] = [],
        localRenamePresets: [BatchRenameTemplatePreset] = []
    ) -> WorkflowBundleDiffReport {
        var items: [WorkflowBundleDiffItem] = []

        let presetsByID = Dictionary(localPresets.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        for item in bundle.presets.sorted(by: { $0.id.uuidString < $1.id.uuidString }) {
            items.append(diffEntity(kind: .preset, id: item.id, name: item.name, incoming: item, existing: presetsByID[item.id]))
        }

        let pipelinesByID = Dictionary(localPipelines.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        for item in bundle.pipelines.sorted(by: { $0.id.uuidString < $1.id.uuidString }) {
            items.append(diffEntity(kind: .pipeline, id: item.id, name: item.name, incoming: item, existing: pipelinesByID[item.id]))
        }

        let watchByID = Dictionary(localWatchFolderTemplates.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        for item in bundle.watchFolderTemplates.sorted(by: { $0.id.uuidString < $1.id.uuidString }) {
            items.append(diffEntity(kind: .watchFolderTemplate, id: item.id, name: item.name, incoming: item, existing: watchByID[item.id]))
        }

        let renameByID = Dictionary(localRenamePresets.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        for item in bundle.batchRenamePresets.sorted(by: { $0.id.uuidString < $1.id.uuidString }) {
            items.append(diffEntity(kind: .batchRenamePreset, id: item.id, name: item.name, incoming: item, existing: renameByID[item.id]))
        }

        return WorkflowBundleDiffReport(items: items)
    }

    static func diffBundles(
        baseline: WorkflowBundleEnvelope,
        candidate: WorkflowBundleEnvelope
    ) -> WorkflowBundleDiffReport {
        diff(
            bundle: candidate,
            againstLocalPresets: baseline.presets,
            localPipelines: baseline.pipelines,
            localWatchFolderTemplates: baseline.watchFolderTemplates,
            localRenamePresets: baseline.batchRenamePresets
        )
    }

    private static func diffEntity<T: Encodable>(
        kind: WorkflowBundleEntityKind,
        id: UUID,
        name: String,
        incoming: T,
        existing: T?
    ) -> WorkflowBundleDiffItem {
        let key = "\(kind.rawValue):\(id.uuidString)"
        guard let existing else {
            return WorkflowBundleDiffItem(
                id: key,
                entityKind: kind,
                entityID: id,
                name: name,
                changeKind: .added,
                changedFields: []
            )
        }

        let incomingNorm = canonicalJSONDict(for: incoming)
        let existingNorm = canonicalJSONDict(for: existing)
        let allKeys = Set(incomingNorm.keys).union(existingNorm.keys).sorted()
        var changedFields: [String] = []
        for field in allKeys {
            let lhs = canonicalJSONString(incomingNorm[field])
            let rhs = canonicalJSONString(existingNorm[field])
            if lhs != rhs {
                changedFields.append(field)
            }
        }

        if changedFields.isEmpty {
            return WorkflowBundleDiffItem(
                id: key,
                entityKind: kind,
                entityID: id,
                name: name,
                changeKind: .unchanged,
                changedFields: []
            )
        }
        return WorkflowBundleDiffItem(
            id: key,
            entityKind: kind,
            entityID: id,
            name: name,
            changeKind: .modified,
            changedFields: changedFields
        )
    }

    private static func canonicalJSONDict<T: Encodable>(for value: T) -> [String: Any] {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(value),
              let raw = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return [:]
        }
        var filtered: [String: Any] = [:]
        for (k, v) in raw where !ephemeralKeys.contains(k) {
            filtered[k] = stripEphemeralRecursively(v)
        }
        return filtered
    }

    private static func stripEphemeralRecursively(_ value: Any) -> Any {
        if let dict = value as? [String: Any] {
            var out: [String: Any] = [:]
            for (k, v) in dict where !ephemeralKeys.contains(k) {
                out[k] = stripEphemeralRecursively(v)
            }
            return out
        }
        if let array = value as? [Any] {
            return array.map { stripEphemeralRecursively($0) }
        }
        return value
    }

    private static func canonicalJSONString(_ value: Any?) -> String {
        guard let value else { return "<nil>" }
        if value is NSNull { return "<null>" }
        if JSONSerialization.isValidJSONObject(value),
           let data = try? JSONSerialization.data(withJSONObject: value, options: [.sortedKeys]) {
            return String(decoding: data, as: UTF8.self)
        }
        return String(describing: value)
    }
}

// MARK: - Rollback-Safe Transaction Applier (Runtime-Failure Recovery)

enum WorkflowBundleTransactionError: Error, LocalizedError, Sendable {
    case commitFailed(storeName: String, underlyingError: String)
    case incompleteRollback(commitError: String, rollbackFailures: [String])

    var errorDescription: String? {
        switch self {
        case .commitFailed(let storeName, let underlyingError):
            return String(localized: "Workflow import failed while saving \(storeName); all prior store changes were rolled back. (\(underlyingError))")
        case .incompleteRollback(let commitError, let rollbackFailures):
            let details = rollbackFailures.joined(separator: "; ")
            return String(localized: "Workflow import failed (\(commitError)) and disk rollback was incomplete: \(details). Please verify your presets and pipelines.")
        }
    }
}

/// Applies a validated `.lcworkflow` bundle across `PresetStore`, `PipelineManager`, and
/// `BatchRenameTemplatePresetStore` with pre-serialization, full pre-commit raw-byte + POSIX-permission
/// snapshots, throwing atomic commits, and deterministic rollback on runtime failure.
///
/// **Explicit Crash Boundary (AUD-005):** This coordinator provides deterministic **runtime-failure recovery**
/// when any store write throws during execution. Multi-store commits across independent files are **NOT
/// crash-atomic** against sudden process termination or power loss mid-commit (which would require a durable
/// write-ahead transaction journal and startup recovery).
@MainActor
enum WorkflowBundleTransactionApplier {
    private struct FileStoreSnapshot {
        let existed: Bool
        let rawBytes: Data?
        let posixPermissions: Int?

        static func capture(at url: URL) throws -> FileStoreSnapshot {
            let fm = FileManager.default
            guard fm.fileExists(atPath: url.path) else {
                return FileStoreSnapshot(existed: false, rawBytes: nil, posixPermissions: nil)
            }
            let bytes = try Data(contentsOf: url)
            let perms = (try? fm.attributesOfItem(atPath: url.path)[.posixPermissions] as? NSNumber)?.intValue
            return FileStoreSnapshot(existed: true, rawBytes: bytes, posixPermissions: perms)
        }
    }

    static func apply(
        bundle: WorkflowBundleEnvelope,
        presetManager: PresetManager,
        pipelineManager: PipelineManager,
        renamePresetStore: BatchRenameTemplatePresetStore,
        beforeCommitHook: (() throws -> Void)? = nil,
        onAfterStoreCommitHook: ((String) -> Void)? = nil
    ) throws -> WorkflowBundleApplyResult {
        // 1. Capture complete pre-commit snapshots (in-memory + on-disk raw bytes + POSIX permissions).
        let presetsMemorySnapshot = presetManager.store.userPresets
        let pipelinesMemorySnapshot = pipelineManager.pipelines
        let renameRawSnapshot = renamePresetStore.rawPersistedData()

        let presetFileSnapshot = try FileStoreSnapshot.capture(at: presetManager.store.fileURL)
        let pipelineFileSnapshot = try FileStoreSnapshot.capture(at: pipelineManager.fileURL)

        // 2. Prepare and pre-serialize ALL new store payloads BEFORE touching any store on disk.
        var mergedPresets = presetsMemorySnapshot
        if !bundle.presets.isEmpty {
            let now = Date()
            for preset in bundle.presets {
                var copy = preset
                copy.isBuiltIn = false
                copy.isPinnedForQuickActions = false
                copy.modifiedAt = now
                if let idx = mergedPresets.firstIndex(where: { $0.id == copy.id }) {
                    mergedPresets[idx] = copy
                } else {
                    mergedPresets.append(copy)
                }
            }
        }
        let encodedPresetsData: Data? = bundle.presets.isEmpty
            ? nil
            : try presetManager.store.encodePayload(for: mergedPresets)

        var mergedPipelines = pipelinesMemorySnapshot
        if !bundle.pipelines.isEmpty {
            let now = Date()
            for pipeline in bundle.pipelines {
                var copy = pipeline
                copy.isBuiltIn = false
                copy.isPinnedForQuickActions = false
                copy.updatedAt = now
                if let idx = mergedPipelines.firstIndex(where: { $0.id == copy.id }) {
                    mergedPipelines[idx] = copy
                } else {
                    mergedPipelines.append(copy)
                }
            }
        }
        let encodedPipelinesData: Data? = bundle.pipelines.isEmpty
            ? nil
            : try pipelineManager.encodePayload(for: mergedPipelines)

        var mergedRename = renamePresetStore.loadCustomPresets()
        if !bundle.batchRenamePresets.isEmpty {
            for preset in bundle.batchRenamePresets {
                var copy = preset
                copy.isBuiltIn = false
                if let idx = mergedRename.firstIndex(where: { $0.id == copy.id }) {
                    mergedRename[idx] = copy
                } else {
                    mergedRename.append(copy)
                }
            }
        }
        let encodedRenameData: Data? = bundle.batchRenamePresets.isEmpty
            ? nil
            : try renamePresetStore.encodeCustomPresetsPayload(mergedRename)

        // 3. Commit touched stores in deterministic order via throwing atomic writers.
        var committedPresets = false
        var committedPipelines = false
        var committedRename = false

        do {
            if let encodedPresetsData {
                do {
                    try presetManager.store.replaceAllOrThrow(mergedPresets, preencodedData: encodedPresetsData)
                } catch {
                    throw WorkflowBundleTransactionError.commitFailed(
                        storeName: "PresetStore",
                        underlyingError: error.localizedDescription
                    )
                }
                committedPresets = true
                onAfterStoreCommitHook?("PresetStore")
            }

            if let encodedPipelinesData {
                do {
                    try pipelineManager.replaceAllOrThrow(mergedPipelines, preencodedData: encodedPipelinesData)
                } catch {
                    throw WorkflowBundleTransactionError.commitFailed(
                        storeName: "PipelineManager",
                        underlyingError: error.localizedDescription
                    )
                }
                committedPipelines = true
                onAfterStoreCommitHook?("PipelineManager")
            }

            if let encodedRenameData {
                do {
                    try renamePresetStore.replaceAllCustomPresetsOrThrow(mergedRename, preencodedData: encodedRenameData)
                } catch {
                    throw WorkflowBundleTransactionError.commitFailed(
                        storeName: "BatchRenameTemplatePresetStore",
                        underlyingError: error.localizedDescription
                    )
                }
                committedRename = true
                onAfterStoreCommitHook?("BatchRenameTemplatePresetStore")
            }

            if let beforeCommitHook {
                try beforeCommitHook()
            }

            presetManager.objectWillChange.send()
            return WorkflowBundleApplyResult(
                appliedPresetCount: bundle.presets.count,
                appliedPipelineCount: bundle.pipelines.count,
                appliedRenamePresetCount: bundle.batchRenamePresets.count,
                retainedWatchFolderTemplateCount: bundle.watchFolderTemplates.count
            )
        } catch let commitError {
            // 4. Deterministic reverse-order rollback restoring exact pre-commit bytes & POSIX permissions
            //    (or deleting files that did not previously exist). Surface explicit error if rollback fails.
            var rollbackFailures: [String] = []

            if committedRename {
                renamePresetStore.restoreRawPersistedData(renameRawSnapshot)
            }

            if committedPipelines {
                do {
                    try pipelineManager.restoreRawSnapshot(
                        existed: pipelineFileSnapshot.existed,
                        rawBytes: pipelineFileSnapshot.rawBytes,
                        posixPermissions: pipelineFileSnapshot.posixPermissions,
                        inMemoryPipelines: pipelinesMemorySnapshot
                    )
                } catch {
                    rollbackFailures.append("PipelineManager rollback failed: \(error.localizedDescription)")
                }
            }

            if committedPresets {
                do {
                    try presetManager.store.restoreRawSnapshot(
                        existed: presetFileSnapshot.existed,
                        rawBytes: presetFileSnapshot.rawBytes,
                        posixPermissions: presetFileSnapshot.posixPermissions,
                        inMemoryPresets: presetsMemorySnapshot
                    )
                } catch {
                    rollbackFailures.append("PresetStore rollback failed: \(error.localizedDescription)")
                }
            }

            presetManager.objectWillChange.send()

            if !rollbackFailures.isEmpty {
                throw WorkflowBundleTransactionError.incompleteRollback(
                    commitError: commitError.localizedDescription,
                    rollbackFailures: rollbackFailures
                )
            }
            throw commitError
        }
    }
}
