import Foundation
import os.log

// MARK: - Persistent Automation Pipeline Manager

@MainActor
final class PipelineManager: ObservableObject {

    static let shared = PipelineManager()

    private let logger = Logger(subsystem: "com.localconvert.app", category: "PipelineManager")
    let fileURL: URL

    @Published private(set) var pipelines: [AutomationPipeline] = []
    @Published var selectedPipelineID: UUID?
    @Published private(set) var lastPersistenceError: String?

    init(fileURL: URL = AppStoragePaths.pipelinesFileURL) {
        self.fileURL = fileURL.standardizedFileURL
        load()
        selectedPipelineID = pipelines.first?.id
    }

    func clearPersistenceError() {
        lastPersistenceError = nil
    }

    func pipeline(id: UUID) -> AutomationPipeline? {
        pipelines.first { $0.id == id }
    }

    func load() {
        let fm = FileManager.default
        guard fm.fileExists(atPath: fileURL.path) else {
            // First run: populate starter templates and persist cleanly.
            pipelines = AutomationPipeline.starterTemplates
            lastPersistenceError = nil
            saveToDisk()
            return
        }

        do {
            let data = try Data(contentsOf: fileURL)
            let decoded = try JSONDecoder().decode([AutomationPipeline].self, from: data)
            guard !decoded.isEmpty else {
                throw NSError(
                    domain: "com.localconvert.pipelines",
                    code: 1,
                    userInfo: [NSLocalizedDescriptionKey: "Pipelines store contained an empty collection."]
                )
            }
            pipelines = decoded
            lastPersistenceError = nil
        } catch {
            let sanitizedError = ErrorDetailsFormatter.sanitize(error.localizedDescription)
            logger.error("Failed to load pipelines from \(self.fileURL.path, privacy: .private): \(error.localizedDescription, privacy: .private)")

            let dir = fileURL.deletingLastPathComponent()
            let timestamp = Int(Date().timeIntervalSince1970)
            var backupURL = dir.appendingPathComponent("pipelines.corrupted.\(timestamp).json")
            if fm.fileExists(atPath: backupURL.path) {
                backupURL = dir.appendingPathComponent("pipelines.corrupted.\(timestamp).\(UUID().uuidString.prefix(8)).json")
            }

            do {
                try fm.copyItem(at: fileURL, to: backupURL)
                pipelines = AutomationPipeline.starterTemplates
                let persisted = saveToDisk()
                if persisted {
                    lastPersistenceError = String(
                        localized: "Failed to load automation pipelines; corrupt file backed up as '\(backupURL.lastPathComponent)'."
                    )
                }
                StructuredDiagnostics.record(
                    category: .fileAccess,
                    severity: .internalError,
                    stage: "loadPipelines",
                    filename: fileURL.lastPathComponent,
                    message: "Corrupt pipelines file quarantined to \(backupURL.lastPathComponent): \(sanitizedError)"
                )
            } catch let quarantineError {
                // Quarantine failed: NEVER overwrite the original corrupt pipelines.json on disk.
                let sanitizedQuarantineError = ErrorDetailsFormatter.sanitize(quarantineError.localizedDescription)
                pipelines = AutomationPipeline.starterTemplates
                lastPersistenceError = String(
                    localized: "Failed to load automation pipelines and could not quarantine the corrupt file (\(sanitizedQuarantineError)); original file was preserved on disk."
                )
                logger.error("Quarantine failed for corrupt pipelines.json; preserving original file on disk: \(quarantineError.localizedDescription, privacy: .private)")
                StructuredDiagnostics.record(
                    category: .fileAccess,
                    severity: .internalError,
                    stage: "loadPipelinesQuarantineFailed",
                    filename: fileURL.lastPathComponent,
                    message: "Quarantine failed (\(sanitizedQuarantineError)); preserved corrupt pipelines.json: \(sanitizedError)"
                )
            }
        }
    }

    func save(_ pipeline: AutomationPipeline) {
        var copy = pipeline
        copy.updatedAt = Date()
        if let idx = pipelines.firstIndex(where: { $0.id == copy.id }) {
            pipelines[idx] = copy
        } else {
            pipelines.append(copy)
        }
        selectedPipelineID = copy.id
        saveToDisk()
        syncQuickActionsManifest()
    }

    func delete(id: UUID) {
        pipelines.removeAll { $0.id == id && !$0.isBuiltIn }
        if selectedPipelineID == id {
            selectedPipelineID = pipelines.first?.id
        }
        saveToDisk()
        syncQuickActionsManifest()
    }

    @discardableResult
    func duplicate(id: UUID) -> AutomationPipeline? {
        guard let original = pipeline(id: id) else { return nil }
        var copy = original
        copy.id = UUID()
        copy.name = "\(original.name) Copy"
        copy.isBuiltIn = false
        copy.isPinnedForQuickActions = false
        copy.createdAt = Date()
        copy.updatedAt = Date()
        copy.steps = original.steps.map { step in
            var s = step
            s.id = UUID()
            return s
        }
        pipelines.append(copy)
        selectedPipelineID = copy.id
        saveToDisk()
        syncQuickActionsManifest()
        return copy
    }

    func togglePinForQuickActions(id: UUID) {
        guard let idx = pipelines.firstIndex(where: { $0.id == id }) else { return }
        pipelines[idx].isPinnedForQuickActions.toggle()
        pipelines[idx].updatedAt = Date()
        saveToDisk()
        syncQuickActionsManifest()
    }

    func resetStarterTemplates() {
        let custom = pipelines.filter { !$0.isBuiltIn }
        pipelines = AutomationPipeline.starterTemplates + custom
        if selectedPipelineID == nil || pipeline(id: selectedPipelineID!) == nil {
            selectedPipelineID = pipelines.first?.id
        }
        saveToDisk()
        syncQuickActionsManifest()
    }

    func replaceAll(_ newPipelines: [AutomationPipeline]) {
        pipelines = newPipelines
        reconcileSelectedPipelineID()
        saveToDisk()
        syncQuickActionsManifest()
    }

    func encodePayload(for items: [AutomationPipeline]) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(items)
    }

    /// Atomically persists `newPipelines` to disk first and updates in-memory state only on success.
    func replaceAllOrThrow(_ newPipelines: [AutomationPipeline], preencodedData: Data? = nil) throws {
        let data = try preencodedData ?? encodePayload(for: newPipelines)
        try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: fileURL, options: .atomic)
        pipelines = newPipelines
        reconcileSelectedPipelineID()
        lastPersistenceError = nil
        syncQuickActionsManifest()
    }

    /// Restores exact pre-commit disk state (deleting file if it did not previously exist, or restoring
    /// raw bytes + POSIX permissions) and restores in-memory pipelines.
    func restoreRawSnapshot(
        existed: Bool,
        rawBytes: Data?,
        posixPermissions: Int?,
        inMemoryPipelines: [AutomationPipeline]
    ) throws {
        let fm = FileManager.default
        if existed {
            guard let rawBytes else {
                throw NSError(
                    domain: "com.localconvert.pipelines",
                    code: 2,
                    userInfo: [NSLocalizedDescriptionKey: "Missing raw snapshot bytes for PipelineManager rollback."]
                )
            }
            try fm.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try rawBytes.write(to: fileURL, options: .atomic)
            if let perms = posixPermissions {
                try fm.setAttributes([.posixPermissions: perms], ofItemAtPath: fileURL.path)
            }
        } else if fm.fileExists(atPath: fileURL.path) {
            try fm.removeItem(at: fileURL)
        }
        pipelines = inMemoryPipelines
        reconcileSelectedPipelineID()
        syncQuickActionsManifest()
    }

    private func reconcileSelectedPipelineID() {
        if let selected = selectedPipelineID, !pipelines.contains(where: { $0.id == selected }) {
            selectedPipelineID = pipelines.first?.id
        } else if selectedPipelineID == nil {
            selectedPipelineID = pipelines.first?.id
        }
    }

    @discardableResult
    private func saveToDisk() -> Bool {
        do {
            try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            let data = try encodePayload(for: pipelines)
            try data.write(to: fileURL, options: .atomic)
            lastPersistenceError = nil
            return true
        } catch {
            let sanitized = ErrorDetailsFormatter.sanitize(error.localizedDescription)
            lastPersistenceError = "Failed to save automation pipelines: \(sanitized)"
            logger.error("Failed to persist automation pipelines: \(error.localizedDescription, privacy: .public)")
            return false
        }
    }

    private func syncQuickActionsManifest() {
        QuickActionsFavoritesManifestStore.syncPinnedItems(
            presets: PresetManager.shared.presets,
            pipelines: pipelines
        )
    }
}
