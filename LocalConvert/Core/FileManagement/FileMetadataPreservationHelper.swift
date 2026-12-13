import Foundation
import os.log

// MARK: - File Timestamp & Finder Tag Preservation

enum FileMetadataPreservationHelper: Sendable {
    static let settingsKey = "settings.preserveFileTimestampsAndTags"
    private static let logger = Logger(subsystem: "com.localconvert.app", category: "FileMetadataPreservation")

    static var isPreservationEnabled: Bool {
        AppStoragePaths.userDefaults.object(forKey: settingsKey) as? Bool ?? true
    }

    /// Best-effort copy of original creation date, modification date, and macOS Finder tags
    /// from `sourceURL` to `destinationURL` when the user preference is enabled.
    @discardableResult
    static func copyTimestampsAndFinderTagsIfEnabled(
        from sourceURL: URL,
        to destinationURL: URL,
        enabledOverride: Bool? = nil
    ) -> Bool {
        let enabled = enabledOverride ?? isPreservationEnabled
        guard enabled else { return false }
        return copyTimestampsAndFinderTags(from: sourceURL, to: destinationURL)
    }

    /// Best-effort, non-fatal copy of `creationDateKey`, `contentModificationDateKey`, and Finder `tagNamesKey`
    /// from `sourceURL` onto `destinationURL`.
    @discardableResult
    static func copyTimestampsAndFinderTags(
        from sourceURL: URL,
        to destinationURL: URL
    ) -> Bool {
        let stdSource = sourceURL.standardizedFileURL
        let stdDest = destinationURL.standardizedFileURL
        guard stdSource != stdDest else { return false }

        let fm = FileManager.default
        guard fm.fileExists(atPath: stdSource.path),
              fm.fileExists(atPath: stdDest.path) else {
            return false
        }

        let keys: Set<URLResourceKey> = [
            .creationDateKey,
            .contentModificationDateKey,
            .tagNamesKey
        ]

        let sourceValues = try? stdSource.resourceValues(forKeys: keys)
        let sourceAttributes = try? fm.attributesOfItem(atPath: stdSource.path)

        let creationDate = sourceValues?.creationDate ?? (sourceAttributes?[.creationDate] as? Date)
        let modificationDate = sourceValues?.contentModificationDate ?? (sourceAttributes?[.modificationDate] as? Date)
        let tagNames = sourceValues?.tagNames

        var copiedAny = false

        // 1. Copy Finder tags first so modifying extended attributes does not later bump mtime.
        if let tagNames, !tagNames.isEmpty {
            do {
                try (stdDest as NSURL).setResourceValue(tagNames, forKey: .tagNamesKey)
                copiedAny = true
            } catch {
                logger.debug("Skipped copying Finder tags to \(stdDest.lastPathComponent, privacy: .private): \(error.localizedDescription, privacy: .public)")
            }
        }

        // 2. Apply creation & modification timestamps via URLResourceValues and FileManager attributes.
        var dateResourceValues = URLResourceValues()
        if let creationDate {
            dateResourceValues.creationDate = creationDate
        }
        if let modificationDate {
            dateResourceValues.contentModificationDate = modificationDate
        }

        if creationDate != nil || modificationDate != nil {
            var mutableDest = stdDest
            do {
                try mutableDest.setResourceValues(dateResourceValues)
                copiedAny = true
            } catch {
                logger.debug("URLResourceValues timestamp copy fell back for \(stdDest.lastPathComponent, privacy: .private): \(error.localizedDescription, privacy: .public)")
            }

            var attrs: [FileAttributeKey: Any] = [:]
            if let creationDate {
                attrs[.creationDate] = creationDate
            }
            if let modificationDate {
                attrs[.modificationDate] = modificationDate
            }
            if !attrs.isEmpty {
                do {
                    try fm.setAttributes(attrs, ofItemAtPath: stdDest.path)
                    copiedAny = true
                } catch {
                    logger.debug("FileManager timestamp attribute copy skipped for \(stdDest.lastPathComponent, privacy: .private): \(error.localizedDescription, privacy: .public)")
                }
            }
        }

        return copiedAny
    }
}
