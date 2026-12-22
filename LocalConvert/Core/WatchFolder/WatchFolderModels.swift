import Foundation

// MARK: - Watch Folder Output Destination

enum WatchFolderOutputDestination: Codable, Sendable, Equatable, Hashable {
    case subfolder(name: String)
    case customDirectory(path: String, bookmarkData: Data?)
    case presetDefault

    static let defaultSubfolder = WatchFolderOutputDestination.subfolder(name: "Converted")

    var displayName: String {
        switch self {
        case .subfolder(let name):
            return "Subfolder '\(name)'"
        case .customDirectory(let path, _):
            return URL(fileURLWithPath: path).lastPathComponent
        case .presetDefault:
            return "Preset / App Default"
        }
    }

    func resolvedDirectory(
        for inputDirectory: URL,
        preset: SavedPreset?,
        defaultOutputLocation: OutputLocation,
        customAppOutputDirectory: URL?
    ) -> URL {
        switch self {
        case .subfolder(let rawName):
            let sanitized = Self.sanitizeSubfolderName(rawName)
            return inputDirectory.appendingPathComponent(sanitized, isDirectory: true).standardizedFileURL

        case .customDirectory(let rawPath, _):
            return URL(fileURLWithPath: rawPath, isDirectory: true).standardizedFileURL

        case .presetDefault:
            if let preset {
                switch preset.outputDestinationPolicy {
                case .customDirectory(let path):
                    return URL(fileURLWithPath: path, isDirectory: true).standardizedFileURL
                case .sameAsInput:
                    return inputDirectory.standardizedFileURL
                case .defaultLocation:
                    break
                }
            }
            let sampleFile = inputDirectory.appendingPathComponent("sample.tmp")
            return OutputManager.resolveOutputDirectory(
                for: sampleFile,
                preference: defaultOutputLocation,
                customDirectory: customAppOutputDirectory
            ).standardizedFileURL
        }
    }

    static func sanitizeSubfolderName(_ rawName: String) -> String {
        let stripped = String(rawName.unicodeScalars.filter { $0.value != 0 && !CharacterSet.controlCharacters.contains($0) })
        var cleaned = stripped.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "\\", with: "_")
            .replacingOccurrences(of: ":", with: "_")
        while cleaned.contains("..") {
            cleaned = cleaned.replacingOccurrences(of: "..", with: "")
        }
        cleaned = cleaned.trimmingCharacters(in: CharacterSet(charactersIn: ". "))
        return cleaned.isEmpty ? "Converted" : cleaned
    }
}

// MARK: - Watch Folder Post-Processing Source Action

enum WatchFolderPostAction: Codable, Sendable, Equatable, Hashable {
    case keepSource
    case moveToArchiveSubfolder(name: String)
    case moveToTrash

    static let defaultArchiveSubfolderName = "Archive"

    static func sanitizedArchiveSubfolderName(_ rawName: String) -> String {
        let stripped = String(rawName.unicodeScalars.filter { $0.value != 0 && !CharacterSet.controlCharacters.contains($0) })
        var cleaned = stripped.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "\\", with: "_")
            .replacingOccurrences(of: ":", with: "_")
        while cleaned.contains("..") {
            cleaned = cleaned.replacingOccurrences(of: "..", with: "")
        }
        cleaned = cleaned.trimmingCharacters(in: CharacterSet(charactersIn: ". "))
        return cleaned.isEmpty ? defaultArchiveSubfolderName : cleaned
    }

    func resolvedArchiveDirectory(for inputDirectory: URL) -> URL? {
        guard case .moveToArchiveSubfolder(let rawName) = self else { return nil }
        let safeName = Self.sanitizedArchiveSubfolderName(rawName)
        return inputDirectory.appendingPathComponent(safeName, isDirectory: true).standardizedFileURL
    }

    var displayName: String {
        switch self {
        case .keepSource:
            return String(localized: "Keep Source File")
        case .moveToArchiveSubfolder(let name):
            let safe = Self.sanitizedArchiveSubfolderName(name)
            return String(localized: "Move Source to '\(safe)'")
        case .moveToTrash:
            return String(localized: "Move Source to Trash")
        }
    }
}

// MARK: - Watch Folder Monitoring Status

enum WatchFolderMonitoringStatus: Codable, Sendable, Equatable, Hashable {
    case disabled
    case active
    case paused
    case error(String)

    var displayLabel: String {
        switch self {
        case .disabled: return "Disabled"
        case .active: return "Monitoring Active"
        case .paused: return "Paused"
        case .error: return "Error"
        }
    }

    var shortBadgeText: String {
        switch self {
        case .disabled: return "Disabled"
        case .active: return "Active"
        case .paused: return "Paused"
        case .error: return "Error"
        }
    }

    var isError: Bool {
        if case .error = self { return true }
        return false
    }

    var errorMessage: String? {
        if case .error(let msg) = self { return msg }
        return nil
    }
}

// MARK: - File State Machine

enum WatchFolderFileState: String, Codable, Sendable, CaseIterable, Hashable {
    case pending = "Pending"
    case stabilizing = "Waiting for Stability"
    case queued = "Queued"
    case processing = "Processing"
    case completed = "Completed"
    case failed = "Failed"
    case ignored = "Ignored"

    func canTransition(to next: WatchFolderFileState) -> Bool {
        if self == next { return true }
        switch self {
        case .pending:
            return [.stabilizing, .ignored, .failed].contains(next)
        case .stabilizing:
            return [.queued, .ignored, .failed].contains(next)
        case .queued:
            return [.processing, .completed, .failed, .ignored].contains(next)
        case .processing:
            return [.completed, .failed].contains(next)
        case .completed:
            return [.pending, .ignored].contains(next)
        case .failed:
            return [.pending, .stabilizing, .ignored].contains(next)
        case .ignored:
            return [.pending].contains(next)
        }
    }
}

// MARK: - Stable File Fingerprint & Activity Record

struct WatchFolderFileFingerprint: Codable, Sendable, Equatable, Hashable {
    let standardizedPath: String
    let resourceIdentifierBase64: String?
    let fileSize: Int64
    let modificationTimeInterval: TimeInterval

    static func capture(for url: URL) -> WatchFolderFileFingerprint? {
        let std = url.standardizedFileURL
        let keys: Set<URLResourceKey> = [
            .isRegularFileKey,
            .isSymbolicLinkKey,
            .fileSizeKey,
            .contentModificationDateKey,
            .fileResourceIdentifierKey
        ]
        guard let values = try? std.resourceValues(forKeys: keys),
              values.isSymbolicLink != true,
              values.isRegularFile == true else {
            return nil
        }

        let size = Int64(values.fileSize ?? 0)
        let mtime = values.contentModificationDate?.timeIntervalSince1970 ?? 0

        let resourceIDBase64: String?
        if let nsObj = values.fileResourceIdentifier {
            resourceIDBase64 = (try? NSKeyedArchiver.archivedData(withRootObject: nsObj, requiringSecureCoding: false))?.base64EncodedString()
        } else {
            resourceIDBase64 = nil
        }

        return WatchFolderFileFingerprint(
            standardizedPath: std.path,
            resourceIdentifierBase64: resourceIDBase64,
            fileSize: size,
            modificationTimeInterval: mtime
        )
    }

    func matchesContent(of other: WatchFolderFileFingerprint) -> Bool {
        guard fileSize == other.fileSize,
              abs(modificationTimeInterval - other.modificationTimeInterval) < 0.001 else {
            return false
        }
        if let a = resourceIdentifierBase64, let b = other.resourceIdentifierBase64 {
            return a == b
        }
        return true
    }
}

struct WatchFolderFileRecord: Identifiable, Codable, Sendable, Equatable {
    let id: UUID
    let ruleID: UUID
    var filePath: String
    var fileName: String
    var state: WatchFolderFileState
    var fingerprint: WatchFolderFileFingerprint?
    var jobID: UUID?
    var outputPaths: [String]
    var reason: String?
    var updatedAt: Date
    var retryCount: Int

    init(
        id: UUID = UUID(),
        ruleID: UUID,
        filePath: String,
        fileName: String,
        state: WatchFolderFileState = .pending,
        fingerprint: WatchFolderFileFingerprint? = nil,
        jobID: UUID? = nil,
        outputPaths: [String] = [],
        reason: String? = nil,
        updatedAt: Date = Date(),
        retryCount: Int = 0
    ) {
        self.id = id
        self.ruleID = ruleID
        self.filePath = filePath
        self.fileName = fileName
        self.state = state
        self.fingerprint = fingerprint
        self.jobID = jobID
        self.outputPaths = outputPaths
        self.reason = reason
        self.updatedAt = updatedAt
        self.retryCount = retryCount
    }

    var canRetry: Bool {
        state == .failed || state == .ignored
    }
}

// MARK: - Watch Folder Configuration Rule

struct WatchFolderRule: Identifiable, Codable, Sendable, Equatable {
    let id: UUID
    var name: String
    var inputDirectoryPath: String
    var inputBookmarkData: Data?
    var presetID: UUID
    var pipelineID: UUID?
    var isEnabled: Bool
    var isPaused: Bool
    var includeSubdirectories: Bool
    var outputDestination: WatchFolderOutputDestination
    var collisionPolicy: ExistingFileHandling
    var settleDelaySeconds: TimeInterval
    var maxStabilityWaitSeconds: TimeInterval
    var allowedExtensions: [String]
    var filenameTemplate: String?
    var postAction: WatchFolderPostAction
    var maxAutoRetries: Int
    var retryBackoffSeconds: TimeInterval
    var createdAt: Date
    var modifiedAt: Date
    var lastExecutionAt: Date?
    var lastStatus: WatchFolderMonitoringStatus
    var lastErrorMessage: String?

    init(
        id: UUID = UUID(),
        name: String,
        inputDirectoryPath: String,
        inputBookmarkData: Data? = nil,
        presetID: UUID,
        pipelineID: UUID? = nil,
        isEnabled: Bool = true,
        isPaused: Bool = false,
        includeSubdirectories: Bool = false,
        outputDestination: WatchFolderOutputDestination = .defaultSubfolder,
        collisionPolicy: ExistingFileHandling = .createUnique,
        settleDelaySeconds: TimeInterval = 1.5,
        maxStabilityWaitSeconds: TimeInterval = 30.0,
        allowedExtensions: [String] = [],
        filenameTemplate: String? = nil,
        postAction: WatchFolderPostAction = .keepSource,
        maxAutoRetries: Int = 0,
        retryBackoffSeconds: TimeInterval = 2.0,
        createdAt: Date = Date(),
        modifiedAt: Date = Date(),
        lastExecutionAt: Date? = nil,
        lastStatus: WatchFolderMonitoringStatus = .disabled,
        lastErrorMessage: String? = nil
    ) {
        self.id = id
        self.name = name
        self.inputDirectoryPath = inputDirectoryPath
        self.inputBookmarkData = inputBookmarkData
        self.presetID = presetID
        self.pipelineID = pipelineID
        self.isEnabled = isEnabled
        self.isPaused = isPaused
        self.includeSubdirectories = includeSubdirectories
        self.outputDestination = outputDestination
        self.collisionPolicy = collisionPolicy
        self.settleDelaySeconds = min(max(settleDelaySeconds, 0.05), 30.0)
        self.maxStabilityWaitSeconds = min(max(maxStabilityWaitSeconds, 0.2), 300.0)
        self.allowedExtensions = Self.normalizeExtensions(allowedExtensions)
        let trimmedTemplate = filenameTemplate?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.filenameTemplate = (trimmedTemplate?.isEmpty ?? true) ? nil : trimmedTemplate
        self.postAction = postAction
        self.maxAutoRetries = min(max(maxAutoRetries, 0), 5)
        self.retryBackoffSeconds = min(max(retryBackoffSeconds, 0.05), 60.0)
        self.createdAt = createdAt
        self.modifiedAt = modifiedAt
        self.lastExecutionAt = lastExecutionAt
        self.lastStatus = lastStatus
        self.lastErrorMessage = lastErrorMessage
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        inputDirectoryPath = try c.decode(String.self, forKey: .inputDirectoryPath)
        inputBookmarkData = try c.decodeIfPresent(Data.self, forKey: .inputBookmarkData)
        presetID = try c.decode(UUID.self, forKey: .presetID)
        pipelineID = try c.decodeIfPresent(UUID.self, forKey: .pipelineID)
        isEnabled = try c.decodeIfPresent(Bool.self, forKey: .isEnabled) ?? true
        isPaused = try c.decodeIfPresent(Bool.self, forKey: .isPaused) ?? false
        includeSubdirectories = try c.decodeIfPresent(Bool.self, forKey: .includeSubdirectories) ?? false
        outputDestination = try c.decodeIfPresent(WatchFolderOutputDestination.self, forKey: .outputDestination) ?? .defaultSubfolder
        collisionPolicy = try c.decodeIfPresent(ExistingFileHandling.self, forKey: .collisionPolicy) ?? .createUnique
        settleDelaySeconds = min(max(try c.decodeIfPresent(TimeInterval.self, forKey: .settleDelaySeconds) ?? 1.5, 0.05), 30.0)
        maxStabilityWaitSeconds = min(max(try c.decodeIfPresent(TimeInterval.self, forKey: .maxStabilityWaitSeconds) ?? 30.0, 0.2), 300.0)
        let decodedExts = try c.decodeIfPresent([String].self, forKey: .allowedExtensions) ?? []
        allowedExtensions = Self.normalizeExtensions(decodedExts)
        let decodedTemplate = try c.decodeIfPresent(String.self, forKey: .filenameTemplate)?.trimmingCharacters(in: .whitespacesAndNewlines)
        filenameTemplate = (decodedTemplate?.isEmpty ?? true) ? nil : decodedTemplate
        postAction = try c.decodeIfPresent(WatchFolderPostAction.self, forKey: .postAction) ?? .keepSource
        maxAutoRetries = min(max(try c.decodeIfPresent(Int.self, forKey: .maxAutoRetries) ?? 0, 0), 5)
        retryBackoffSeconds = min(max(try c.decodeIfPresent(TimeInterval.self, forKey: .retryBackoffSeconds) ?? 2.0, 0.05), 60.0)
        createdAt = try c.decodeIfPresent(Date.self, forKey: .createdAt) ?? Date()
        modifiedAt = try c.decodeIfPresent(Date.self, forKey: .modifiedAt) ?? Date()
        lastExecutionAt = try c.decodeIfPresent(Date.self, forKey: .lastExecutionAt)
        lastStatus = try c.decodeIfPresent(WatchFolderMonitoringStatus.self, forKey: .lastStatus) ?? .disabled
        lastErrorMessage = try c.decodeIfPresent(String.self, forKey: .lastErrorMessage)
    }

    var inputDirectoryURL: URL {
        URL(fileURLWithPath: inputDirectoryPath, isDirectory: true).standardizedFileURL
    }

    static func normalizeExtensions(_ raw: [String]) -> [String] {
        var seen = Set<String>()
        var result: [String] = []
        for item in raw {
            let cleaned = item
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .trimmingCharacters(in: CharacterSet(charactersIn: "."))
                .lowercased()
            guard !cleaned.isEmpty, seen.insert(cleaned).inserted else { continue }
            result.append(cleaned)
        }
        return result
    }

    func matchesExtensionFilter(url: URL) -> Bool {
        guard !allowedExtensions.isEmpty else { return true }
        let ext = url.pathExtension.lowercased()
        guard !ext.isEmpty else { return false }
        return allowedExtensions.contains(ext)
    }
}

// MARK: - Path Safety & Loop Exclusion Helpers

enum WatchFolderPathSafety: Sendable {
    static let excludedTempExtensions: Set<String> = [
        "tmp", "temp", "part", "crdownload", "download", "partial",
        "filepart", "opdownload", "swp", "swo", "lock", "lck"
    ]

    static func canonicalPath(for url: URL) -> String {
        let resolved = url.resolvingSymlinksInPath().standardizedFileURL.path
        if resolved.count > 1 && resolved.hasSuffix("/") {
            return String(resolved.dropLast())
        }
        return resolved
    }

    static func canonicalPathComponents(for path: String) -> [String] {
        URL(fileURLWithPath: path)
            .resolvingSymlinksInPath()
            .standardizedFileURL
            .pathComponents
            .filter { $0 != "/" || path == "/" }
    }

    /// Strict path-component boundary containment check (never naive string `hasPrefix`).
    /// Guarantees `/Archive` never matches `/ArchiveBackup` and accounts for symlink escapes.
    static func isPath(_ child: String, equalToOrInside parent: String) -> Bool {
        let childURL = URL(fileURLWithPath: child).resolvingSymlinksInPath().standardizedFileURL
        let parentURL = URL(fileURLWithPath: parent).resolvingSymlinksInPath().standardizedFileURL
        let childComps = childURL.pathComponents
        let parentComps = parentURL.pathComponents
        guard childComps.count >= parentComps.count else { return false }

        let caseSensitive = (try? parentURL.resourceValues(forKeys: [.volumeSupportsCaseSensitiveNamesKey]).volumeSupportsCaseSensitiveNames) ?? false
        for idx in 0..<parentComps.count {
            let a = caseSensitive ? childComps[idx] : childComps[idx].lowercased()
            let b = caseSensitive ? parentComps[idx] : parentComps[idx].lowercased()
            if a != b { return false }
        }
        return true
    }

    static func isTemporaryOrHiddenFile(_ url: URL) -> Bool {
        let name = url.lastPathComponent
        if name.isEmpty || name.hasPrefix(".") || name.hasPrefix("~$") || name.hasPrefix(".~") {
            return true
        }
        if name.hasPrefix("LocalConvert-") || name.hasPrefix("LocalConvertAudio_") || name.hasPrefix(".localconvert_") {
            return true
        }
        let ext = url.pathExtension.lowercased()
        if excludedTempExtensions.contains(ext) {
            return true
        }
        let ignoredComponents: Set<String> = [".TemporaryItems", "TemporaryItems", ".Trashes", ".fseventsd", "__MACOSX"]
        if url.pathComponents.contains(where: { ignoredComponents.contains($0) }) {
            return true
        }
        return false
    }

    /// Resolves a bookmark or direct URL and returns canonical directory path if accessible.
    static func isExistingReadableDirectory(_ url: URL) -> Bool {
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir),
              isDir.boolValue,
              FileManager.default.isReadableFile(atPath: url.path) else {
            return false
        }
        return true
    }
}

// MARK: - Directed Multi-Hop Cycle Detector

struct WatchFolderCycleDetectionResult: Equatable, Sendable {
    let hasCycle: Bool
    let cycleRuleIDs: [UUID]
    let cycleRuleNames: [String]
    let description: String?

    static let none = WatchFolderCycleDetectionResult(
        hasCycle: false,
        cycleRuleIDs: [],
        cycleRuleNames: [],
        description: nil
    )
}

enum WatchFolderCycleDetector: Sendable {
    /// Detects arbitrary-length directed cycles (`A -> A`, `A -> B -> A`, `A -> B -> C -> D -> A`)
    /// where rule `U`'s canonical output directory feeds rule `V`'s canonical input directory.
    static func detectCycle(
        candidateRule: WatchFolderRule? = nil,
        existingRules: [WatchFolderRule],
        availablePresets: [SavedPreset] = [],
        defaultOutputLocation: OutputLocation = .sameFolder,
        customAppOutputDirectory: URL? = nil,
        includeDisabledRules: Bool = false
    ) -> WatchFolderCycleDetectionResult {
        var combined: [WatchFolderRule]
        if let candidateRule {
            combined = existingRules.filter { $0.id != candidateRule.id }
            combined.append(candidateRule)
        } else {
            combined = existingRules
        }

        let activeRules = includeDisabledRules ? combined : combined.filter(\.isEnabled)
        guard !activeRules.isEmpty else { return .none }

        let presetsByID = Dictionary(availablePresets.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let ruleNodes: [(rule: WatchFolderRule, inPath: String, outPath: String)] = activeRules.map { r in
            let preset = r.pipelineID == nil ? presetsByID[r.presetID] : nil
            let outURL = r.outputDestination.resolvedDirectory(
                for: r.inputDirectoryURL,
                preset: preset,
                defaultOutputLocation: defaultOutputLocation,
                customAppOutputDirectory: customAppOutputDirectory
            )
            return (
                rule: r,
                inPath: WatchFolderPathSafety.canonicalPath(for: r.inputDirectoryURL),
                outPath: WatchFolderPathSafety.canonicalPath(for: outURL)
            )
        }

        // Build adjacency list: edge i -> j means rule i writes into folder watched by rule j.
        var adjacency: [Int: [Int]] = [:]
        for i in ruleNodes.indices {
            var targets: [Int] = []
            for j in ruleNodes.indices {
                let outI = ruleNodes[i].outPath
                let inJ = ruleNodes[j].inPath
                let feedsIntoJ: Bool
                if outI == inJ {
                    feedsIntoJ = true
                } else if ruleNodes[j].rule.includeSubdirectories && WatchFolderPathSafety.isPath(outI, equalToOrInside: inJ) {
                    // Self-loop into an excluded subfolder is already prevented by WatchFolderPathSafety;
                    // cross-rule nesting still creates a directed edge.
                    feedsIntoJ = (i != j)
                } else if WatchFolderPathSafety.isPath(inJ, equalToOrInside: outI) {
                    feedsIntoJ = true
                } else {
                    feedsIntoJ = false
                }
                if feedsIntoJ {
                    targets.append(j)
                }
            }
            adjacency[i] = targets
        }

        // 3-color DFS: 0 = unvisited, 1 = visiting (on stack), 2 = visited
        var color = Array(repeating: 0, count: ruleNodes.count)
        var stack: [Int] = []

        func dfs(_ u: Int) -> WatchFolderCycleDetectionResult? {
            color[u] = 1
            stack.append(u)

            for v in adjacency[u] ?? [] {
                if color[v] == 1 {
                    if let startIdx = stack.firstIndex(of: v) {
                        let cycleIndices = Array(stack[startIdx...])
                        let ids = cycleIndices.map { ruleNodes[$0].rule.id }
                        var names = cycleIndices.map { ruleNodes[$0].rule.name }
                        if let first = names.first {
                            names.append(first)
                        }
                        let chain = names.joined(separator: " → ")
                        return WatchFolderCycleDetectionResult(
                            hasCycle: true,
                            cycleRuleIDs: ids,
                            cycleRuleNames: cycleIndices.map { ruleNodes[$0].rule.name },
                            description: "Watch Folder rule pipeline cycle detected: \(chain)"
                        )
                    }
                } else if color[v] == 0 {
                    if let found = dfs(v) {
                        return found
                    }
                }
            }

            stack.removeLast()
            color[u] = 2
            return nil
        }

        for idx in ruleNodes.indices where color[idx] == 0 {
            if let cycle = dfs(idx) {
                return cycle
            }
        }
        return .none
    }
}

// MARK: - Watch Folder Validation

struct WatchFolderValidationResult: Sendable, Equatable {
    let isValid: Bool
    let errorMessage: String?
    let warningMessage: String?
}

enum WatchFolderValidator: Sendable {
    static func validateRuleSet(
        rules: [WatchFolderRule],
        availablePresets: [SavedPreset] = [],
        defaultOutputLocation: OutputLocation = .sameFolder,
        customAppOutputDirectory: URL? = nil,
        includeDisabledRules: Bool = true
    ) -> WatchFolderValidationResult {
        let cycle = WatchFolderCycleDetector.detectCycle(
            candidateRule: nil,
            existingRules: rules,
            availablePresets: availablePresets,
            defaultOutputLocation: defaultOutputLocation,
            customAppOutputDirectory: customAppOutputDirectory,
            includeDisabledRules: includeDisabledRules
        )
        if cycle.hasCycle {
            return WatchFolderValidationResult(
                isValid: false,
                errorMessage: cycle.description,
                warningMessage: nil
            )
        }
        return WatchFolderValidationResult(isValid: true, errorMessage: nil, warningMessage: nil)
    }

    static func validate(
        rule: WatchFolderRule,
        existingRules: [WatchFolderRule],
        availablePresets: [SavedPreset],
        availablePipelines: [AutomationPipeline] = [],
        defaultOutputLocation: OutputLocation = .sameFolder,
        customAppOutputDirectory: URL? = nil
    ) -> WatchFolderValidationResult {
        let trimmedName = rule.name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty else {
            return WatchFolderValidationResult(
                isValid: false,
                errorMessage: "Enter a name for this Watch Folder.",
                warningMessage: nil
            )
        }

        let inputURL = rule.inputDirectoryURL
        var isDir: ObjCBool = false
        guard !rule.inputDirectoryPath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              FileManager.default.fileExists(atPath: inputURL.path, isDirectory: &isDir),
              isDir.boolValue else {
            return WatchFolderValidationResult(
                isValid: false,
                errorMessage: "Watched folder does not exist or its volume is unavailable.",
                warningMessage: nil
            )
        }

        guard FileManager.default.isReadableFile(atPath: inputURL.path) else {
            return WatchFolderValidationResult(
                isValid: false,
                errorMessage: "LocalConvert does not have read permission for the selected watched folder.",
                warningMessage: nil
            )
        }

        let preset: SavedPreset?
        if let targetPipelineID = rule.pipelineID {
            guard availablePipelines.contains(where: { $0.id == targetPipelineID }) else {
                return WatchFolderValidationResult(
                    isValid: false,
                    errorMessage: "Selected pipeline no longer exists. Choose a valid automation pipeline.",
                    warningMessage: nil
                )
            }
            preset = availablePresets.first(where: { $0.id == rule.presetID })
        } else {
            guard let matchedPreset = availablePresets.first(where: { $0.id == rule.presetID }) else {
                return WatchFolderValidationResult(
                    isValid: false,
                    errorMessage: "Selected preset no longer exists. Choose a valid saved preset.",
                    warningMessage: nil
                )
            }
            preset = matchedPreset
        }

        let inCanonical = WatchFolderPathSafety.canonicalPath(for: inputURL)

        // Check duplicate or overlapping Watch Folder rules
        for other in existingRules where other.id != rule.id {
            let otherCanonical = WatchFolderPathSafety.canonicalPath(for: other.inputDirectoryURL)
            if otherCanonical == inCanonical {
                return WatchFolderValidationResult(
                    isValid: false,
                    errorMessage: "A Watch Folder rule for '\(inputURL.lastPathComponent)' already exists ('\(other.name)').",
                    warningMessage: nil
                )
            }
            if rule.isEnabled && other.isEnabled {
                if other.includeSubdirectories && WatchFolderPathSafety.isPath(inCanonical, equalToOrInside: otherCanonical) {
                    return WatchFolderValidationResult(
                        isValid: false,
                        errorMessage: "Folder overlaps with recursive Watch Folder '\(other.name)'.",
                        warningMessage: nil
                    )
                }
                if rule.includeSubdirectories && WatchFolderPathSafety.isPath(otherCanonical, equalToOrInside: inCanonical) {
                    return WatchFolderValidationResult(
                        isValid: false,
                        errorMessage: "Recursive watch would overlap with existing Watch Folder '\(other.name)'.",
                        warningMessage: nil
                    )
                }
            }
        }

        // Loop prevention checks against resolved output directory
        let resolvedOutputDir = rule.outputDestination.resolvedDirectory(
            for: inputURL,
            preset: preset,
            defaultOutputLocation: defaultOutputLocation,
            customAppOutputDirectory: customAppOutputDirectory
        )
        let outCanonical = WatchFolderPathSafety.canonicalPath(for: resolvedOutputDir)

        if outCanonical == inCanonical {
            return WatchFolderValidationResult(
                isValid: false,
                errorMessage: "Output folder cannot be the same as the watched input folder. Choose a dedicated subfolder (e.g. 'Converted') or another folder to prevent infinite conversion loops.",
                warningMessage: nil
            )
        }

        if WatchFolderPathSafety.isPath(inCanonical, equalToOrInside: outCanonical) {
            return WatchFolderValidationResult(
                isValid: false,
                errorMessage: "Watched folder cannot be nested inside its own output folder.",
                warningMessage: nil
            )
        }

        // Loop prevention for archive post-action subfolder
        if let archiveDir = rule.postAction.resolvedArchiveDirectory(for: inputURL) {
            let archiveCanonical = WatchFolderPathSafety.canonicalPath(for: archiveDir)
            if archiveCanonical == inCanonical || WatchFolderPathSafety.isPath(inCanonical, equalToOrInside: archiveCanonical) {
                return WatchFolderValidationResult(
                    isValid: false,
                    errorMessage: "Archive subfolder must be a dedicated folder distinct from the watched root.",
                    warningMessage: nil
                )
            }
            if archiveCanonical == outCanonical {
                return WatchFolderValidationResult(
                    isValid: false,
                    errorMessage: "Archive subfolder cannot be the same folder as the conversion output folder.",
                    warningMessage: nil
                )
            }
        }

        var warning: String? = nil
        if case .customDirectory(let customPath, _) = rule.outputDestination {
            var outIsDir: ObjCBool = false
            let customURL = URL(fileURLWithPath: customPath, isDirectory: true)
            if FileManager.default.fileExists(atPath: customURL.path, isDirectory: &outIsDir) && !outIsDir.boolValue {
                return WatchFolderValidationResult(
                    isValid: false,
                    errorMessage: "Selected output path points to a file instead of a folder.",
                    warningMessage: nil
                )
            }
        }

        // Multi-hop directed cycle check across all enabled Watch Folder rules (A -> B -> ... -> A)
        if rule.isEnabled {
            let cycle = WatchFolderCycleDetector.detectCycle(
                candidateRule: rule,
                existingRules: existingRules,
                availablePresets: availablePresets,
                defaultOutputLocation: defaultOutputLocation,
                customAppOutputDirectory: customAppOutputDirectory,
                includeDisabledRules: false
            )
            if cycle.hasCycle {
                return WatchFolderValidationResult(
                    isValid: false,
                    errorMessage: cycle.description ?? "Watch Folder rules form a cyclic pipeline.",
                    warningMessage: nil
                )
            }
        }

        if WatchFolderPathSafety.isPath(outCanonical, equalToOrInside: inCanonical) {
            warning = "Converted files in '\(resolvedOutputDir.lastPathComponent)' are automatically excluded from watching to prevent loops."
        }

        return WatchFolderValidationResult(
            isValid: true,
            errorMessage: nil,
            warningMessage: warning
        )
    }
}
