import Foundation

// MARK: - Folder Space Analyzer Models

enum FolderSpaceCategory: String, CaseIterable, Identifiable, Codable, Sendable {
    case video = "Video"
    case audio = "Audio"
    case images = "Images"
    case documents = "Documents & PDF"
    case archives = "Archives"
    case other = "Other"

    var id: String { rawValue }

    var localizedTitle: String {
        switch self {
        case .video: return String(localized: "Video")
        case .audio: return String(localized: "Audio")
        case .images: return String(localized: "Images")
        case .documents: return String(localized: "Documents & PDF")
        case .archives: return String(localized: "Archives")
        case .other: return String(localized: "Other")
        }
    }

    var folderName: String {
        switch self {
        case .video: return "Video"
        case .audio: return "Audio"
        case .images: return "Images"
        case .documents: return "Documents"
        case .archives: return "Archives"
        case .other: return "Other"
        }
    }

    var systemImage: String {
        switch self {
        case .video: return "film"
        case .audio: return "waveform"
        case .images: return "photo"
        case .documents: return "doc.richtext"
        case .archives: return "doc.zipper"
        case .other: return "doc"
        }
    }

    static func classify(url: URL) -> FolderSpaceCategory {
        if let detected = FileDetector.detectFormat(url: url) {
            switch detected.category {
            case .video: return .video
            case .audio: return .audio
            case .image: return .images
            case .document, .subtitle: return .documents
            case .archive: return .archives
            }
        }
        let ext = url.pathExtension.lowercased()
        switch ext {
        case "mp4", "mov", "m4v", "mkv", "avi", "webm", "wmv", "flv", "mpg", "mpeg":
            return .video
        case "mp3", "m4a", "wav", "flac", "aac", "ogg", "opus", "aiff", "caf", "alac", "wma", "m4b", "m4r":
            return .audio
        case "jpg", "jpeg", "png", "heic", "heif", "webp", "gif", "tiff", "tif", "bmp", "avif", "jxl", "svg":
            return .images
        case "pdf", "doc", "docx", "txt", "md", "rtf", "csv", "json", "xml", "xlsx", "pptx", "pages", "numbers", "key":
            return .documents
        case "zip", "tar", "gz", "tgz", "bz2", "xz", "7z", "rar", "dmg":
            return .archives
        default:
            return .other
        }
    }
}

enum FolderCleanupReasonKind: String, Codable, Equatable, Hashable, Sendable {
    case tempArtifact
    case installerPackage
    case largeFile
    case staleFile
}

enum FolderCleanupSelectionPreset: String, CaseIterable, Identifiable, Sendable {
    case tempAndInstallers = "Temp & Installers"
    case largeFiles = "Large Files"
    case staleFiles = "Unused (90d+)"

    var id: String { rawValue }

    var localizedTitle: String {
        switch self {
        case .tempAndInstallers: return String(localized: "Temp & Installers")
        case .largeFiles: return String(localized: "Large Files")
        case .staleFiles: return String(localized: "Unused (90d+)")
        }
    }
}

struct FolderSpaceFileEntry: Identifiable, Equatable, Hashable, Sendable {
    var id: String { url.standardizedFileURL.path }
    let url: URL
    let relativePath: String
    let fileName: String
    let fileSize: Int64
    let modificationDate: Date
    let category: FolderSpaceCategory
    let isCleanupCandidate: Bool
    let cleanupReason: String?
    let cleanupReasonKind: FolderCleanupReasonKind?

    init(
        url: URL,
        relativePath: String,
        fileName: String,
        fileSize: Int64,
        modificationDate: Date,
        category: FolderSpaceCategory,
        isCleanupCandidate: Bool,
        cleanupReason: String?,
        cleanupReasonKind: FolderCleanupReasonKind? = nil
    ) {
        self.url = url
        self.relativePath = relativePath
        self.fileName = fileName
        self.fileSize = fileSize
        self.modificationDate = modificationDate
        self.category = category
        self.isCleanupCandidate = isCleanupCandidate
        self.cleanupReason = cleanupReason
        self.cleanupReasonKind = cleanupReasonKind
    }
}

struct FolderSpaceCategoryBreakdown: Identifiable, Equatable, Sendable {
    var id: FolderSpaceCategory { category }
    let category: FolderSpaceCategory
    let fileCount: Int
    let totalBytes: Int64
    let shareOfTotal: Double
}

struct FolderSpaceAnalysisResult: Equatable, Sendable {
    let rootDirectory: URL
    let totalFileCount: Int
    let totalBytes: Int64
    let categories: [FolderSpaceCategoryBreakdown]
    let largestFiles: [FolderSpaceFileEntry]
    let cleanupCandidates: [FolderSpaceFileEntry]
    let reclaimableBytes: Int64
}

struct FolderOrganizeCopyResult: Equatable, Sendable {
    let copiedURLs: [URL]
    let destinationRoot: URL
    let totalCopiedBytes: Int64
    let skippedCount: Int
}

// MARK: - Folder Space Analyzer & Safe Cleanup Engine

enum FolderSpaceAnalyzerEngine: Sendable {

    static let defaultLargeFileThresholdBytes: Int64 = 50_000_000 // 50 MB
    static let defaultStaleFileMinimumBytes: Int64 = 10_000_000   // 10 MB
    static let defaultStaleAgeDays: Int = 90
    static let maxListedFiles: Int = 200

    private static let tempArtifactExtensions: Set<String> = [
        "tmp", "temp", "bak", "part", "crdownload", "download", "log", "cache"
    ]

    private static let installerExtensions: Set<String> = [
        "dmg", "pkg", "iso"
    ]

    static func analyze(
        directoryURL: URL,
        includeSubdirectories: Bool = true,
        largeFileThresholdBytes: Int64 = defaultLargeFileThresholdBytes,
        staleAgeDays: Int = defaultStaleAgeDays,
        referenceDate: Date = Date()
    ) async throws -> FolderSpaceAnalysisResult {
        try Task.checkCancellation()
        let worker = Task.detached(priority: .utility) {
            try analyzeSynchronously(
                directoryURL: directoryURL,
                includeSubdirectories: includeSubdirectories,
                largeFileThresholdBytes: largeFileThresholdBytes,
                staleAgeDays: staleAgeDays,
                referenceDate: referenceDate
            )
        }
        return try await withTaskCancellationHandler {
            try await worker.value
        } onCancel: {
            worker.cancel()
        }
    }

    static func analyzeSynchronously(
        directoryURL: URL,
        includeSubdirectories: Bool = true,
        largeFileThresholdBytes: Int64 = defaultLargeFileThresholdBytes,
        staleAgeDays: Int = defaultStaleAgeDays,
        referenceDate: Date = Date()
    ) throws -> FolderSpaceAnalysisResult {
        let fm = FileManager.default
        let rootStd = directoryURL.standardizedFileURL
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: rootStd.path, isDirectory: &isDir) else {
            throw DuplicateScannerError.directoryNotFound(rootStd)
        }
        guard isDir.boolValue else {
            throw DuplicateScannerError.notADirectory(rootStd)
        }

        let keys: [URLResourceKey] = [
            .isRegularFileKey,
            .isSymbolicLinkKey,
            .fileSizeKey,
            .contentModificationDateKey
        ]
        var enumOptions: FileManager.DirectoryEnumerationOptions = [
            .skipsHiddenFiles,
            .skipsPackageDescendants
        ]
        if !includeSubdirectories {
            enumOptions.insert(.skipsSubdirectoryDescendants)
        }

        let staleCutoff = referenceDate.addingTimeInterval(-Double(max(1, staleAgeDays)) * 86_400.0)
        let rootPrefix = rootStd.path.hasSuffix("/") ? rootStd.path : rootStd.path + "/"

        var allEntries: [FolderSpaceFileEntry] = []
        var countsByCategory: [FolderSpaceCategory: (count: Int, bytes: Int64)] = [:]
        var totalBytes: Int64 = 0

        if let enumerator = fm.enumerator(
            at: rootStd,
            includingPropertiesForKeys: keys,
            options: enumOptions
        ) {
            while let itemURL = enumerator.nextObject() as? URL {
                try Task.checkCancellation()
                guard let values = try? itemURL.resourceValues(forKeys: Set(keys)),
                      values.isSymbolicLink != true,
                      values.isRegularFile == true else {
                    continue
                }

                let fileSize = max(0, Int64(values.fileSize ?? 0))
                let modDate = values.contentModificationDate ?? .distantPast
                let stdURL = itemURL.standardizedFileURL
                let relativePath: String = stdURL.path.hasPrefix(rootPrefix)
                    ? String(stdURL.path.dropFirst(rootPrefix.count))
                    : stdURL.lastPathComponent

                let category = FolderSpaceCategory.classify(url: stdURL)
                let (isCandidate, reason, reasonKind) = evaluateCleanupCandidate(
                    url: stdURL,
                    fileSize: fileSize,
                    modificationDate: modDate,
                    largeFileThresholdBytes: largeFileThresholdBytes,
                    staleCutoff: staleCutoff
                )

                let entry = FolderSpaceFileEntry(
                    url: stdURL,
                    relativePath: relativePath,
                    fileName: stdURL.lastPathComponent,
                    fileSize: fileSize,
                    modificationDate: modDate,
                    category: category,
                    isCleanupCandidate: isCandidate,
                    cleanupReason: reason,
                    cleanupReasonKind: reasonKind
                )
                allEntries.append(entry)
                totalBytes += fileSize

                let existing = countsByCategory[category] ?? (count: 0, bytes: 0)
                countsByCategory[category] = (count: existing.count + 1, bytes: existing.bytes + fileSize)
            }
        }

        let sortedLargest = allEntries.sorted { lhs, rhs in
            if lhs.fileSize != rhs.fileSize {
                return lhs.fileSize > rhs.fileSize
            }
            return lhs.relativePath < rhs.relativePath
        }
        let cleanupCandidates = sortedLargest.filter(\.isCleanupCandidate)
        let reclaimableBytes = cleanupCandidates.reduce(Int64(0)) { $0 + $1.fileSize }

        let safeTotalDenominator = max(1.0, Double(totalBytes))
        let categories = FolderSpaceCategory.allCases.compactMap { cat -> FolderSpaceCategoryBreakdown? in
            guard let summary = countsByCategory[cat], summary.count > 0 else { return nil }
            return FolderSpaceCategoryBreakdown(
                category: cat,
                fileCount: summary.count,
                totalBytes: summary.bytes,
                shareOfTotal: Double(summary.bytes) / safeTotalDenominator
            )
        }.sorted { $0.totalBytes > $1.totalBytes }

        return FolderSpaceAnalysisResult(
            rootDirectory: rootStd,
            totalFileCount: allEntries.count,
            totalBytes: totalBytes,
            categories: categories,
            largestFiles: Array(sortedLargest.prefix(maxListedFiles)),
            cleanupCandidates: Array(cleanupCandidates.prefix(maxListedFiles)),
            reclaimableBytes: reclaimableBytes
        )
    }

    private static func evaluateCleanupCandidate(
        url: URL,
        fileSize: Int64,
        modificationDate: Date,
        largeFileThresholdBytes: Int64,
        staleCutoff: Date
    ) -> (Bool, String?, FolderCleanupReasonKind?) {
        let ext = url.pathExtension.lowercased()
        let name = url.lastPathComponent.lowercased()

        if tempArtifactExtensions.contains(ext) || name.hasSuffix("~") {
            return (true, String(localized: "Temporary or log artifact"), .tempArtifact)
        }
        if installerExtensions.contains(ext) && fileSize > 0 {
            return (true, String(localized: "Disk image or installer package"), .installerPackage)
        }
        if fileSize >= largeFileThresholdBytes {
            return (true, String(localized: "Large file (≥ \(ByteCountFormatter.string(fromByteCount: largeFileThresholdBytes, countStyle: .file)))"), .largeFile)
        }
        if fileSize >= defaultStaleFileMinimumBytes && modificationDate < staleCutoff {
            return (true, String(localized: "Unused for over 90 days"), .staleFile)
        }
        return (false, nil, nil)
    }

    static func filterEntries(
        _ entries: [FolderSpaceFileEntry],
        query: String,
        category: FolderSpaceCategory?
    ) -> [FolderSpaceFileEntry] {
        let trimmedQuery = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return entries.filter { entry in
            if let category, entry.category != category {
                return false
            }
            if !trimmedQuery.isEmpty {
                let matchesName = entry.fileName.localizedCaseInsensitiveContains(trimmedQuery)
                let matchesPath = entry.relativePath.localizedCaseInsensitiveContains(trimmedQuery)
                if !matchesName && !matchesPath {
                    return false
                }
            }
            return true
        }
    }

    static func selectEntryIDs(
        in result: FolderSpaceAnalysisResult,
        preset: FolderCleanupSelectionPreset
    ) -> Set<String> {
        let matched = result.cleanupCandidates.filter { entry in
            switch preset {
            case .tempAndInstallers:
                return entry.cleanupReasonKind == .tempArtifact || entry.cleanupReasonKind == .installerPackage
            case .largeFiles:
                return entry.cleanupReasonKind == .largeFile
            case .staleFiles:
                return entry.cleanupReasonKind == .staleFile
            }
        }
        return Set(matched.map(\.id))
    }

    /// Moves only regular files strictly inside `rootDirectory` to macOS Trash via `trashHandler`.
    static func moveItemsToTrash(
        urls: [URL],
        rootDirectory: URL,
        trashHandler: DuplicateFileScannerEngine.TrashHandler = DuplicateFileScannerEngine.liveTrashHandler
    ) throws -> DuplicateTrashResult {
        let rootStd = rootDirectory.standardizedFileURL
        let rootPrefix = rootStd.path.hasSuffix("/") ? rootStd.path : rootStd.path + "/"

        var uniqueURLs: [URL] = []
        var seenPaths: Set<String> = []
        for url in urls {
            let std = url.standardizedFileURL
            if seenPaths.insert(std.path).inserted {
                uniqueURLs.append(std)
            }
        }

        guard !uniqueURLs.isEmpty else {
            throw DuplicateScannerError.noFilesSelected
        }

        var trashed: [URL] = []
        var reclaimed: Int64 = 0
        var failures: [DuplicateTrashFailure] = []

        for url in uniqueURLs {
            guard url.path != rootStd.path, url.path.hasPrefix(rootPrefix) else {
                failures.append(
                    DuplicateTrashFailure(
                        url: url,
                        reason: String(localized: "Refused to trash path outside analyzed folder.")
                    )
                )
                continue
            }

            let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
            guard values?.isSymbolicLink != true, values?.isRegularFile == true else {
                failures.append(
                    DuplicateTrashFailure(
                        url: url,
                        reason: String(localized: "Only regular files can be moved to Trash.")
                    )
                )
                continue
            }

            let fileSize = max(0, Int64(values?.fileSize ?? 0))
            do {
                _ = try trashHandler(url)
                trashed.append(url)
                reclaimed += fileSize
            } catch {
                failures.append(DuplicateTrashFailure(url: url, reason: error.localizedDescription))
            }
        }

        return DuplicateTrashResult(
            trashedURLs: trashed,
            reclaimedBytes: reclaimed,
            failures: failures
        )
    }

    /// Non-destructively organizes selected entries by copying them into `<destinationRoot>/<Category>/`.
    /// Original files are preserved untouched and outputs are committed atomically via `OutputReservationCoordinator`.
    static func organizeByCategoryCopy(
        entries: [FolderSpaceFileEntry],
        destinationRoot: URL,
        policy: ExistingFileHandling = .createUnique
    ) throws -> FolderOrganizeCopyResult {
        guard !entries.isEmpty else {
            throw DuplicateScannerError.noFilesSelected
        }
        try OutputReservationCoordinator.validateWritableDirectory(destinationRoot)

        let fm = FileManager.default
        let destStd = destinationRoot.standardizedFileURL
        var copiedURLs: [URL] = []
        var totalCopiedBytes: Int64 = 0
        var skippedCount = 0

        for entry in entries {
            try Task.checkCancellation()
            guard fm.fileExists(atPath: entry.url.path) else {
                skippedCount += 1
                continue
            }

            let categoryDir = destStd.appendingPathComponent(entry.category.folderName, isDirectory: true)
            if !fm.fileExists(atPath: categoryDir.path) {
                try fm.createDirectory(at: categoryDir, withIntermediateDirectories: true)
            }

            let ext = entry.url.pathExtension
            let baseName = FileFormat.baseNameByStrippingExtension(from: entry.url)
            let reservedURL = try OutputReservationCoordinator.reserveUniqueOutputURL(
                directory: categoryDir,
                baseName: baseName,
                extension: ext,
                sourceURL: entry.url,
                policy: policy == .overwrite ? .createUnique : policy
            )
            defer {
                OutputReservationCoordinator.releaseReservedOutputURL(reservedURL)
            }

            let tempURL = categoryDir.appendingPathComponent(
                ".LocalConvert-org-\(UUID().uuidString).\(ext.isEmpty ? "tmp" : ext)",
                isDirectory: false
            )
            defer {
                try? fm.removeItem(at: tempURL)
            }

            try fm.copyItem(at: entry.url, to: tempURL)
            let finalURL = try OutputReservationCoordinator.moveOrReplaceTempFile(
                tempURL,
                to: reservedURL,
                policy: policy == .overwrite ? .createUnique : policy
            )
            copiedURLs.append(finalURL)
            totalCopiedBytes += max(0, entry.fileSize)
        }

        return FolderOrganizeCopyResult(
            copiedURLs: copiedURLs,
            destinationRoot: destStd,
            totalCopiedBytes: totalCopiedBytes,
            skippedCount: skippedCount
        )
    }
}
