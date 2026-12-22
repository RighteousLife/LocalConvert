import Foundation
import CoreML
import Combine

// MARK: - Optional Local CoreML Super-Resolution Model Manager (Zero Bundled Weights)

enum CoreMLUpscaleError: LocalizedError, Sendable, Equatable {
    case unsupportedModelFormat(String)
    case incompatibleModelIO(String)
    case modelNotFound(String)
    case compilationFailed(String)
    case inferenceFailed(String)

    var errorDescription: String? {
        switch self {
        case .unsupportedModelFormat(let ext):
            return String(localized: "Unsupported CoreML model format (\(ext)). Select a .mlpackage or .mlmodelc super-resolution model.")
        case .incompatibleModelIO(let detail):
            return String(localized: "Incompatible CoreML super-resolution model: \(detail)")
        case .modelNotFound(let name):
            return String(localized: "CoreML upscale model not found: \(name)")
        case .compilationFailed(let detail):
            return String(localized: "Failed to compile CoreML model: \(detail)")
        case .inferenceFailed(let detail):
            return String(localized: "CoreML super-resolution inference failed: \(detail)")
        }
    }
}

struct CoreMLUpscaleModelDescriptor: Codable, Sendable, Identifiable, Equatable, Hashable {
    let id: String
    var displayName: String
    var compiledFolderName: String
    var scaleFactor: Int
    var inputWidth: Int?
    var inputHeight: Int?
    var inputFeatureName: String
    var outputFeatureName: String
    var diskSizeBytes: Int64
    var importedAt: Date
}

@MainActor
final class CoreMLUpscaleModelManager: ObservableObject {

    static let shared = CoreMLUpscaleModelManager()

    @Published private(set) var installedModels: [CoreMLUpscaleModelDescriptor] = []
    @Published private(set) var lastPersistenceError: String? = nil
    @Published private(set) var lastQuarantinedBackupURL: URL? = nil

    let modelsDirectory: URL
    private let manifestFilename = "models-manifest.json"

    init(modelsDirectory: URL = AppStoragePaths.coreMLUpscaleModelsDirectory) {
        self.modelsDirectory = modelsDirectory.standardizedFileURL
        reloadInstalledModels()
    }

    /// Safety invariant: user-installed CoreML models must NEVER reside inside LocalConvert.app.
    nonisolated static func isOutsideAppBundle(_ url: URL) -> Bool {
        let targetPath = url.standardizedFileURL.resolvingSymlinksInPath().path
        let appBundlePath = Bundle.main.bundleURL.standardizedFileURL.resolvingSymlinksInPath().path
        guard !appBundlePath.isEmpty else { return true }
        return targetPath != appBundlePath && !targetPath.hasPrefix(appBundlePath + "/")
    }

    var manifestURL: URL {
        modelsDirectory.appendingPathComponent(manifestFilename, isDirectory: false)
    }

    func reloadInstalledModels() {
        let fm = FileManager.default
        lastPersistenceError = nil
        lastQuarantinedBackupURL = nil

        guard fm.fileExists(atPath: manifestURL.path) else {
            installedModels = []
            return
        }

        do {
            let data = try Data(contentsOf: manifestURL)
            let decoded = try JSONDecoder().decode([CoreMLUpscaleModelDescriptor].self, from: data)
            let valid = decoded.filter { descriptor in
                let url = modelsDirectory.appendingPathComponent(descriptor.compiledFolderName, isDirectory: true)
                return fm.fileExists(atPath: url.path)
            }
            installedModels = valid.sorted { $0.displayName.localizedCaseInsensitiveCompare($1.displayName) == .orderedAscending }
            if valid.count != decoded.count {
                try? persistManifest(installedModels)
            }
        } catch {
            installedModels = []
            let quarantineResult = CorruptStoreQuarantine.quarantine(fileURL: manifestURL, fileManager: fm)
            switch quarantineResult {
            case .quarantined(let backupURL):
                lastQuarantinedBackupURL = backupURL
                lastPersistenceError = "Corrupt CoreML model manifest was quarantined to \(backupURL.lastPathComponent)."
                try? persistManifest([])
            case .failed(_, let reason):
                // Strictly preserve original corrupt manifest untouched on disk when quarantine fails.
                lastPersistenceError = "CoreML model manifest could not be read and quarantine failed (\(reason)); original file preserved."
            }
        }
    }

    func descriptor(for id: String?) -> CoreMLUpscaleModelDescriptor? {
        if let id, let matched = installedModels.first(where: { $0.id == id }) {
            return matched
        }
        return installedModels.first
    }

    func compiledModelURL(for id: String?) -> URL? {
        guard let desc = descriptor(for: id) else { return nil }
        let candidate = modelsDirectory.appendingPathComponent(desc.compiledFolderName, isDirectory: true).standardizedFileURL
        guard candidate.path.hasPrefix(modelsDirectory.standardizedFileURL.path + "/"),
              FileManager.default.fileExists(atPath: candidate.path),
              Self.isOutsideAppBundle(candidate) else {
            return nil
        }
        return candidate
    }

    /// Imports a user-supplied `.mlpackage` or `.mlmodelc` directory into external Application Support storage,
    /// compiling `.mlpackage` on demand and verifying image-to-image CoreML IO compatibility.
    @discardableResult
    func importModel(from sourceURL: URL) async throws -> CoreMLUpscaleModelDescriptor {
        let ext = sourceURL.pathExtension.lowercased()
        guard ext == "mlpackage" || ext == "mlmodelc" else {
            throw CoreMLUpscaleError.unsupportedModelFormat(ext.isEmpty ? "unknown" : ext)
        }

        let fm = FileManager.default
        guard fm.fileExists(atPath: sourceURL.path) else {
            throw CoreMLUpscaleError.modelNotFound(sourceURL.lastPathComponent)
        }

        try fm.createDirectory(at: modelsDirectory, withIntermediateDirectories: true)

        let modelID = UUID().uuidString
        let compiledFolderName = "\(modelID).mlmodelc"
        let destinationURL = modelsDirectory.appendingPathComponent(compiledFolderName, isDirectory: true).standardizedFileURL
        guard Self.isOutsideAppBundle(destinationURL) else {
            throw CoreMLUpscaleError.compilationFailed("Refused internal app bundle destination.")
        }

        let displayName = sourceURL.deletingPathExtension().lastPathComponent
        let compiledTempURL: URL
        if ext == "mlpackage" {
            do {
                compiledTempURL = try await Self.compileModelOffMain(at: sourceURL)
            } catch {
                throw CoreMLUpscaleError.compilationFailed(error.localizedDescription)
            }
        } else {
            compiledTempURL = sourceURL
        }

        defer {
            if ext == "mlpackage" {
                try? fm.removeItem(at: compiledTempURL)
            }
        }

        if fm.fileExists(atPath: destinationURL.path) {
            try? fm.removeItem(at: destinationURL)
        }
        try fm.copyItem(at: compiledTempURL, to: destinationURL)

        do {
            let inspection = try await Self.inspectCompiledModel(at: destinationURL, filenameHint: displayName)
            let sizeBytes = Self.directorySize(at: destinationURL)
            let descriptor = CoreMLUpscaleModelDescriptor(
                id: modelID,
                displayName: displayName,
                compiledFolderName: compiledFolderName,
                scaleFactor: inspection.scaleFactor,
                inputWidth: inspection.inputWidth,
                inputHeight: inspection.inputHeight,
                inputFeatureName: inspection.inputFeatureName,
                outputFeatureName: inspection.outputFeatureName,
                diskSizeBytes: sizeBytes,
                importedAt: Date()
            )
            var updated = installedModels
            updated.append(descriptor)
            updated.sort { $0.displayName.localizedCaseInsensitiveCompare($1.displayName) == .orderedAscending }
            try persistManifest(updated)
            installedModels = updated
            return descriptor
        } catch {
            try? fm.removeItem(at: destinationURL)
            throw error
        }
    }

    func removeModel(id: String) throws {
        guard let idx = installedModels.firstIndex(where: { $0.id == id }) else {
            throw CoreMLUpscaleError.modelNotFound(id)
        }
        let target = installedModels[idx]
        let folderURL = modelsDirectory.appendingPathComponent(target.compiledFolderName, isDirectory: true)
        if FileManager.default.fileExists(atPath: folderURL.path) {
            try FileManager.default.removeItem(at: folderURL)
        }
        var updated = installedModels
        updated.remove(at: idx)
        try persistManifest(updated)
        installedModels = updated
    }

    private func persistManifest(_ models: [CoreMLUpscaleModelDescriptor]) throws {
        try FileManager.default.createDirectory(at: modelsDirectory, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(models)
        try data.write(to: manifestURL, options: .atomic)
    }

    // MARK: - Off-Main CoreML Inspection & Compilation

    private struct ModelInspection: Sendable {
        let inputFeatureName: String
        let outputFeatureName: String
        let inputWidth: Int?
        let inputHeight: Int?
        let scaleFactor: Int
    }

    private nonisolated static func compileModelOffMain(at packageURL: URL) async throws -> URL {
        try await Task.detached(priority: .userInitiated) {
            try await MLModel.compileModel(at: packageURL)
        }.value
    }

    private nonisolated static func inspectCompiledModel(at compiledURL: URL, filenameHint: String) async throws -> ModelInspection {
        try await Task.detached(priority: .userInitiated) {
            let config = MLModelConfiguration()
            config.computeUnits = .all
            let model: MLModel
            do {
                model = try MLModel(contentsOf: compiledURL, configuration: config)
            } catch {
                throw CoreMLUpscaleError.incompatibleModelIO(error.localizedDescription)
            }

            let desc = model.modelDescription
            guard let inputEntry = desc.inputDescriptionsByName.first(where: { $0.value.type == .image }),
                  let outputEntry = desc.outputDescriptionsByName.first(where: { $0.value.type == .image }) else {
                throw CoreMLUpscaleError.incompatibleModelIO(
                    String(localized: "Model must expose an image input and an image output feature.")
                )
            }

            let inConstraint = inputEntry.value.imageConstraint
            let outConstraint = outputEntry.value.imageConstraint

            let inW = inConstraint?.pixelsWide ?? 0
            let inH = inConstraint?.pixelsHigh ?? 0
            let outW = outConstraint?.pixelsWide ?? 0
            let outH = outConstraint?.pixelsHigh ?? 0

            let inferredScale: Int = {
                if inW > 0, outW >= inW, outW % inW == 0 {
                    return max(1, min(8, outW / inW))
                }
                if inH > 0, outH >= inH, outH % inH == 0 {
                    return max(1, min(8, outH / inH))
                }
                let lower = filenameHint.lowercased()
                if lower.contains("4x") || lower.contains("x4") { return 4 }
                if lower.contains("3x") || lower.contains("x3") { return 3 }
                if lower.contains("2x") || lower.contains("x2") { return 2 }
                return 2
            }()

            return ModelInspection(
                inputFeatureName: inputEntry.key,
                outputFeatureName: outputEntry.key,
                inputWidth: inW > 0 ? inW : nil,
                inputHeight: inH > 0 ? inH : nil,
                scaleFactor: inferredScale
            )
        }.value
    }

    nonisolated static func directorySize(at url: URL) -> Int64 {
        let fm = FileManager.default
        guard let enumerator = fm.enumerator(
            at: url,
            includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey],
            options: [.skipsHiddenFiles]
        ) else {
            return 0
        }
        var total: Int64 = 0
        for case let fileURL as URL in enumerator {
            guard let vals = try? fileURL.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
                  vals.isRegularFile == true else {
                continue
            }
            total += Int64(vals.fileSize ?? 0)
        }
        return total
    }
}
