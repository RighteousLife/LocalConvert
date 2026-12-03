import Foundation
import os.log

// MARK: - Quick Actions Pinned Favorites Shared Manifest

struct QuickActionPinnedEntry: Codable, Equatable, Hashable, Identifiable, Sendable {
    let id: UUID
    let name: String
    /// `"preset"` or `"pipeline"`
    let kind: String
    let icon: String
    let subtitle: String?
}

struct QuickActionsFavoritesManifest: Codable, Equatable, Sendable {
    var version: Int = 1
    var updatedAt: Date = Date()
    var items: [QuickActionPinnedEntry] = []
}

enum QuickActionsFavoritesManifestStore {
    private static let logger = Logger(subsystem: "com.localconvert.app", category: "QuickActionsManifest")
    static let quickActionsBundleIdentifier = "com.localconvert.app.quickactions"

    /// Container Application Support manifest readable by the sandboxed `LocalConvertQuickActions` extension
    /// without requiring paid-profile-only App Group entitlements.
    static var extensionContainerManifestURL: URL {
        let fm = FileManager.default
        let libraryDir = fm.urls(for: .libraryDirectory, in: .userDomainMask).first
            ?? fm.temporaryDirectory
        return libraryDir
            .appendingPathComponent("Containers", isDirectory: true)
            .appendingPathComponent(quickActionsBundleIdentifier, isDirectory: true)
            .appendingPathComponent("Data", isDirectory: true)
            .appendingPathComponent("Library", isDirectory: true)
            .appendingPathComponent("Application Support", isDirectory: true)
            .appendingPathComponent("LocalConvert", isDirectory: true)
            .appendingPathComponent("quick-actions-manifest.json", isDirectory: false)
    }

    static func save(
        _ manifest: QuickActionsFavoritesManifest,
        to url: URL = AppStoragePaths.quickActionsManifestURL,
        mirrorToExtensionContainer: Bool = !AppStoragePaths.isRunningUnderTests
    ) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(manifest)

        let dir = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try data.write(to: url, options: .atomic)

        if mirrorToExtensionContainer {
            let extURL = extensionContainerManifestURL
            do {
                try FileManager.default.createDirectory(at: extURL.deletingLastPathComponent(), withIntermediateDirectories: true)
                try data.write(to: extURL, options: .atomic)
            } catch {
                logger.debug("Skipped mirroring Quick Actions manifest to extension container: \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    static func load(from url: URL = AppStoragePaths.quickActionsManifestURL) -> QuickActionsFavoritesManifest {
        guard FileManager.default.fileExists(atPath: url.path),
              let data = try? Data(contentsOf: url) else {
            return QuickActionsFavoritesManifest()
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return (try? decoder.decode(QuickActionsFavoritesManifest.self, from: data)) ?? QuickActionsFavoritesManifest()
    }

    @MainActor
    static func syncPinnedItems(
        presets: [SavedPreset],
        pipelines: [AutomationPipeline],
        manifestURL: URL = AppStoragePaths.quickActionsManifestURL
    ) {
        var entries: [QuickActionPinnedEntry] = []

        for pipeline in pipelines where pipeline.isPinnedForQuickActions {
            entries.append(
                QuickActionPinnedEntry(
                    id: pipeline.id,
                    name: pipeline.name,
                    kind: "pipeline",
                    icon: "point.3.connected.trianglepath.dotted",
                    subtitle: pipeline.stepSummaryText
                )
            )
        }

        for preset in presets where preset.isPinnedForQuickActions {
            entries.append(
                QuickActionPinnedEntry(
                    id: preset.id,
                    name: preset.name,
                    kind: "preset",
                    icon: "slider.horizontal.3",
                    subtitle: preset.targetFormat.displayName
                )
            )
        }

        let manifest = QuickActionsFavoritesManifest(
            version: 1,
            updatedAt: Date(),
            items: Array(entries.prefix(10))
        )
        do {
            try save(manifest, to: manifestURL)
        } catch {
            logger.error("Failed to save Quick Actions favorites manifest: \(error.localizedDescription, privacy: .public)")
        }
    }
}
