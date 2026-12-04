import Foundation
import Darwin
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

    static func extensionContainerDataAppSupportURL(libraryDirectory: URL) -> URL {
        libraryDirectory
            .appendingPathComponent("Containers", isDirectory: true)
            .appendingPathComponent(quickActionsBundleIdentifier, isDirectory: true)
            .appendingPathComponent("Data", isDirectory: true)
            .appendingPathComponent("Library", isDirectory: true)
            .appendingPathComponent("Application Support", isDirectory: true)
    }

    static func extensionContainerManifestURL(libraryDirectory: URL) -> URL {
        extensionContainerDataAppSupportURL(libraryDirectory: libraryDirectory)
            .appendingPathComponent("LocalConvert", isDirectory: true)
            .appendingPathComponent("quick-actions-manifest.json", isDirectory: false)
    }

    /// Container Application Support manifest readable by the sandboxed `LocalConvertQuickActions` extension
    /// without requiring paid-profile-only App Group entitlements.
    static var extensionContainerManifestURL: URL? {
        FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask).first.map {
            extensionContainerManifestURL(libraryDirectory: $0)
        }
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

        if mirrorToExtensionContainer, let extURL = extensionContainerManifestURL {
            mirrorManifestData(data, toExtensionManifestURL: extURL)
        }
    }

    static func mirrorManifestData(_ data: Data, toExtensionManifestURL extURL: URL) {
        let extLocalConvertDir = extURL.deletingLastPathComponent()
        let extAppSupportDir = extLocalConvertDir.deletingLastPathComponent()
        let extLibraryDir = extAppSupportDir.deletingLastPathComponent()
        let extDataDir = extLibraryDir.deletingLastPathComponent()
        let extContainerDir = extDataDir.deletingLastPathComponent()
        let containersDir = extContainerDir.deletingLastPathComponent()

        // Only mirror if containermanagerd has already initialized Data/Library/Application Support
        // as genuine non-symlink directories. Never pre-create the container directory tree.
        for ancestor in [containersDir, extContainerDir, extDataDir, extLibraryDir, extAppSupportDir] {
            var st = Darwin.stat()
            guard Darwin.lstat(ancestor.path, &st) == 0 else {
                return
            }
            let fileType = st.st_mode & S_IFMT
            guard fileType == S_IFDIR else {
                if fileType == S_IFLNK {
                    logger.warning("Refusing to mirror Quick Actions manifest: extension container path component is a symlink.")
                } else {
                    logger.warning("Refusing to mirror Quick Actions manifest: extension container path component is not a directory.")
                }
                return
            }
        }

        var localConvertStat = Darwin.stat()
        if Darwin.lstat(extLocalConvertDir.path, &localConvertStat) == 0 {
            let dirType = localConvertStat.st_mode & S_IFMT
            guard dirType == S_IFDIR else {
                logger.warning("Refusing to mirror Quick Actions manifest: extension LocalConvert directory is a symlink or non-directory.")
                return
            }
        } else if errno == ENOENT {
            do {
                try FileManager.default.createDirectory(at: extLocalConvertDir, withIntermediateDirectories: false)
            } catch {
                logger.warning("Failed to create extension LocalConvert manifest directory: \(error.localizedDescription, privacy: .public)")
                return
            }
        } else {
            logger.warning("Failed to stat extension LocalConvert manifest directory (errno \(errno, privacy: .public)).")
            return
        }

        var fileStat = Darwin.stat()
        if Darwin.lstat(extURL.path, &fileStat) == 0 {
            let fileType = fileStat.st_mode & S_IFMT
            guard fileType == S_IFREG else {
                logger.warning("Refusing to mirror Quick Actions manifest: target file is a symlink or non-regular file.")
                return
            }
        } else if errno != ENOENT {
            logger.warning("Failed to stat extension Quick Actions manifest file (errno \(errno, privacy: .public)).")
            return
        }

        do {
            try data.write(to: extURL, options: .atomic)
        } catch {
            logger.warning("Failed to mirror Quick Actions manifest to extension container: \(error.localizedDescription, privacy: .public)")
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
