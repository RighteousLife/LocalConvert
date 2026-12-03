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

    init(fileURL: URL = AppStoragePaths.pipelinesFileURL) {
        self.fileURL = fileURL.standardizedFileURL
        load()
        selectedPipelineID = pipelines.first?.id
    }

    func pipeline(id: UUID) -> AutomationPipeline? {
        pipelines.first { $0.id == id }
    }

    func load() {
        let fm = FileManager.default
        if fm.fileExists(atPath: fileURL.path),
           let data = try? Data(contentsOf: fileURL),
           let decoded = try? JSONDecoder().decode([AutomationPipeline].self, from: data),
           !decoded.isEmpty {
            pipelines = decoded
            return
        }
        pipelines = AutomationPipeline.starterTemplates
        saveToDisk()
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

    private func saveToDisk() {
        do {
            try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            let data = try encoder.encode(pipelines)
            try data.write(to: fileURL, options: .atomic)
        } catch {
            logger.error("Failed to persist automation pipelines: \(error.localizedDescription, privacy: .public)")
        }
    }

    private func syncQuickActionsManifest() {
        QuickActionsFavoritesManifestStore.syncPinnedItems(
            presets: PresetManager.shared.presets,
            pipelines: pipelines
        )
    }
}
