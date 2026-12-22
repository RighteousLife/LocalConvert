import Foundation

// MARK: - Batch Rename Models

enum BatchRenameCaseTransform: String, CaseIterable, Identifiable, Codable, Sendable {
    case none = "Original Case"
    case lowercase = "lowercase"
    case uppercase = "UPPERCASE"
    case titleCase = "Title Case"
    case kebabCase = "kebab-case"
    case snakeCase = "snake_case"

    var id: String { rawValue }
}

enum BatchRenameDateSource: String, CaseIterable, Identifiable, Codable, Sendable {
    case none = "None"
    case currentDate = "Today"
    case fileModificationDate = "Modified Date"
    case fileCreationDate = "Created Date"

    var id: String { rawValue }
}

enum BatchRenameDatePlacement: String, CaseIterable, Identifiable, Codable, Sendable {
    case prefix = "Prefix"
    case suffix = "Suffix"

    var id: String { rawValue }
}

struct BatchRenameRules: Equatable, Codable, Sendable {
    var findText: String = ""
    var replaceText: String = ""
    var isCaseSensitive: Bool = false
    var useRegex: Bool = false
    var template: String? = nil
    var presetName: String? = nil
    var autoDisambiguate: Bool = false
    var prefix: String = ""
    var suffix: String = ""
    var includeNumbering: Bool = false
    var startIndex: Int = 1
    var step: Int = 1
    var paddingDigits: Int = 3
    var numberingSeparator: String = "_"
    var dateSource: BatchRenameDateSource = .none
    var datePlacement: BatchRenameDatePlacement = .suffix
    var dateFormat: String = "yyyy-MM-dd"
    var caseTransform: BatchRenameCaseTransform = .none
    var preserveExtension: Bool = true

    static let `default` = BatchRenameRules()

    init(
        findText: String = "",
        replaceText: String = "",
        isCaseSensitive: Bool = false,
        useRegex: Bool = false,
        template: String? = nil,
        presetName: String? = nil,
        autoDisambiguate: Bool = false,
        prefix: String = "",
        suffix: String = "",
        includeNumbering: Bool = false,
        startIndex: Int = 1,
        step: Int = 1,
        paddingDigits: Int = 3,
        numberingSeparator: String = "_",
        dateSource: BatchRenameDateSource = .none,
        datePlacement: BatchRenameDatePlacement = .suffix,
        dateFormat: String = "yyyy-MM-dd",
        caseTransform: BatchRenameCaseTransform = .none,
        preserveExtension: Bool = true
    ) {
        self.findText = findText
        self.replaceText = replaceText
        self.isCaseSensitive = isCaseSensitive
        self.useRegex = useRegex
        self.template = template
        self.presetName = presetName
        self.autoDisambiguate = autoDisambiguate
        self.prefix = prefix
        self.suffix = suffix
        self.includeNumbering = includeNumbering
        self.startIndex = startIndex
        self.step = step
        self.paddingDigits = paddingDigits
        self.numberingSeparator = numberingSeparator
        self.dateSource = dateSource
        self.datePlacement = datePlacement
        self.dateFormat = dateFormat
        self.caseTransform = caseTransform
        self.preserveExtension = preserveExtension
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        findText = try c.decode(String.self, forKey: .findText)
        replaceText = try c.decode(String.self, forKey: .replaceText)
        isCaseSensitive = try c.decode(Bool.self, forKey: .isCaseSensitive)
        useRegex = try c.decodeIfPresent(Bool.self, forKey: .useRegex) ?? false
        template = try c.decodeIfPresent(String.self, forKey: .template)
        presetName = try c.decodeIfPresent(String.self, forKey: .presetName)
        autoDisambiguate = try c.decodeIfPresent(Bool.self, forKey: .autoDisambiguate) ?? false
        prefix = try c.decode(String.self, forKey: .prefix)
        suffix = try c.decode(String.self, forKey: .suffix)
        includeNumbering = try c.decode(Bool.self, forKey: .includeNumbering)
        startIndex = try c.decode(Int.self, forKey: .startIndex)
        step = try c.decode(Int.self, forKey: .step)
        paddingDigits = try c.decode(Int.self, forKey: .paddingDigits)
        numberingSeparator = try c.decode(String.self, forKey: .numberingSeparator)
        dateSource = try c.decode(BatchRenameDateSource.self, forKey: .dateSource)
        datePlacement = try c.decode(BatchRenameDatePlacement.self, forKey: .datePlacement)
        dateFormat = try c.decode(String.self, forKey: .dateFormat)
        caseTransform = try c.decode(BatchRenameCaseTransform.self, forKey: .caseTransform)
        preserveExtension = try c.decode(Bool.self, forKey: .preserveExtension)
    }
}

// MARK: - Batch Rename Template Presets & Resilient Store

struct BatchRenameTemplatePreset: Identifiable, Equatable, Codable, Sendable {
    let id: UUID
    var name: String
    var rules: BatchRenameRules
    var isBuiltIn: Bool

    init(
        id: UUID = UUID(),
        name: String,
        rules: BatchRenameRules,
        isBuiltIn: Bool = false
    ) {
        self.id = id
        self.name = name
        self.rules = rules
        self.isBuiltIn = isBuiltIn
    }
}

/// Persists reusable user Batch Rename template presets in an injectable `UserDefaults`
/// (defaulting to `AppStoragePaths.userDefaults`) with resilient per-entry decoding so
/// corrupted payloads never crash or wipe valid existing presets.
final class BatchRenameTemplatePresetStore {
    static let storageKey = "localconvert.batchRename.customTemplatePresets.v1"

    static var builtInPresets: [BatchRenameTemplatePreset] {
        [
            BatchRenameTemplatePreset(
                id: UUID(uuidString: "A1000001-5200-4000-8000-000000000001")!,
                name: String(localized: "Date + Name"),
                rules: BatchRenameRules(template: "{date}_{name}", autoDisambiguate: true),
                isBuiltIn: true
            ),
            BatchRenameTemplatePreset(
                id: UUID(uuidString: "A1000001-5200-4000-8000-000000000002")!,
                name: String(localized: "Music Track"),
                rules: BatchRenameRules(template: "{artist} - {title}", autoDisambiguate: true),
                isBuiltIn: true
            ),
            BatchRenameTemplatePreset(
                id: UUID(uuidString: "A1000001-5200-4000-8000-000000000003")!,
                name: String(localized: "Photo Dimensions"),
                rules: BatchRenameRules(template: "{name}_{width}x{height}", autoDisambiguate: true),
                isBuiltIn: true
            ),
            BatchRenameTemplatePreset(
                id: UUID(uuidString: "A1000001-5200-4000-8000-000000000004")!,
                name: String(localized: "Sequential"),
                rules: BatchRenameRules(template: "{name}_{index}", autoDisambiguate: true, startIndex: 1, paddingDigits: 3),
                isBuiltIn: true
            )
        ]
    }

    private let defaults: UserDefaults

    init(defaults: UserDefaults = AppStoragePaths.userDefaults) {
        self.defaults = defaults
    }

    var allPresets: [BatchRenameTemplatePreset] {
        Self.builtInPresets + loadCustomPresets()
    }

    /// Loads custom presets resiliently. Skips individual corrupted entries and falls back
    /// safely on malformed payloads WITHOUT mutating or wiping `UserDefaults`.
    func loadCustomPresets() -> [BatchRenameTemplatePreset] {
        guard let data = defaults.data(forKey: Self.storageKey), !data.isEmpty else {
            return []
        }
        guard let rawElements = try? JSONSerialization.jsonObject(with: data) as? [Any] else {
            return []
        }
        let decoder = JSONDecoder()
        var decoded: [BatchRenameTemplatePreset] = []
        decoded.reserveCapacity(rawElements.count)
        for element in rawElements {
            guard JSONSerialization.isValidJSONObject(element),
                  let elemData = try? JSONSerialization.data(withJSONObject: element),
                  var preset = try? decoder.decode(BatchRenameTemplatePreset.self, from: elemData) else {
                continue
            }
            let trimmedName = preset.name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmedName.isEmpty else { continue }
            preset.name = trimmedName
            preset.isBuiltIn = false
            decoded.append(preset)
        }
        return decoded
    }

    @discardableResult
    func saveCustomPreset(name: String, rules: BatchRenameRules) -> BatchRenameTemplatePreset? {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        var current = loadCustomPresets()
        let saved: BatchRenameTemplatePreset
        if let idx = current.firstIndex(where: { $0.name.localizedCaseInsensitiveCompare(trimmed) == .orderedSame }) {
            let updated = BatchRenameTemplatePreset(
                id: current[idx].id,
                name: trimmed,
                rules: rules,
                isBuiltIn: false
            )
            current[idx] = updated
            saved = updated
        } else {
            let created = BatchRenameTemplatePreset(
                name: trimmed,
                rules: rules,
                isBuiltIn: false
            )
            current.append(created)
            saved = created
        }
        persistCustomPresets(current)
        return saved
    }

    func deleteCustomPreset(id: UUID) {
        var current = loadCustomPresets()
        let beforeCount = current.count
        current.removeAll { $0.id == id }
        guard current.count != beforeCount else { return }
        persistCustomPresets(current)
    }

    func replaceAllCustomPresets(_ presets: [BatchRenameTemplatePreset]) {
        persistCustomPresets(presets.map { item in
            var copy = item
            copy.isBuiltIn = false
            return copy
        })
    }

    func encodeCustomPresetsPayload(_ presets: [BatchRenameTemplatePreset]) throws -> Data {
        let normalized = presets.map { item -> BatchRenameTemplatePreset in
            var copy = item
            copy.isBuiltIn = false
            return copy
        }
        return try JSONEncoder().encode(normalized)
    }

    func rawPersistedData() -> Data? {
        defaults.data(forKey: Self.storageKey)
    }

    func restoreRawPersistedData(_ rawData: Data?) {
        if let rawData {
            defaults.set(rawData, forKey: Self.storageKey)
        } else {
            defaults.removeObject(forKey: Self.storageKey)
        }
    }

    func replaceAllCustomPresetsOrThrow(
        _ presets: [BatchRenameTemplatePreset],
        preencodedData: Data? = nil
    ) throws {
        let data = try preencodedData ?? encodeCustomPresetsPayload(presets)
        defaults.set(data, forKey: Self.storageKey)
    }

    private func persistCustomPresets(_ presets: [BatchRenameTemplatePreset]) {
        guard let data = try? JSONEncoder().encode(presets) else { return }
        defaults.set(data, forKey: Self.storageKey)
    }
}

enum BatchRenameConflictReason: Equatable, Sendable {
    case emptyFilename
    case duplicateInBatch(String)
    case existingFileOnDisk(String)
    case sourceMissing
    case numberingOverflow
    case invalidRegex(String)

    var localizedDescription: String {
        switch self {
        case .emptyFilename:
            return String(localized: "Resulting filename cannot be empty")
        case .duplicateInBatch(let name):
            return String(localized: "Duplicate target name: \(name)")
        case .existingFileOnDisk(let name):
            return String(localized: "File already exists: \(name)")
        case .sourceMissing:
            return String(localized: "Source file is missing")
        case .numberingOverflow:
            return String(localized: "Sequential numbering value is out of range")
        case .invalidRegex(let detail):
            return String(localized: "Invalid regular expression: \(detail)")
        }
    }
}

enum BatchRenameRowStatus: Equatable, Sendable {
    case unchanged
    case ready
    case conflict(BatchRenameConflictReason)

    var isConflict: Bool {
        if case .conflict = self { return true }
        return false
    }

    var isReady: Bool {
        self == .ready
    }
}

struct BatchRenamePreviewRow: Identifiable, Equatable, Sendable {
    let id: UUID
    let index: Int
    let sourceURL: URL
    let destinationURL: URL
    let beforeName: String
    let afterName: String
    let status: BatchRenameRowStatus
}

struct BatchRenamePreviewPlan: Equatable, Sendable {
    let rows: [BatchRenamePreviewRow]

    var hasChanges: Bool {
        rows.contains { $0.status == .ready }
    }

    var hasConflicts: Bool {
        rows.contains { $0.status.isConflict }
    }

    var readyMoves: [(from: URL, to: URL)] {
        rows.compactMap { row in
            guard row.status == .ready else { return nil }
            return (from: row.sourceURL, to: row.destinationURL)
        }
    }

    var readyCount: Int {
        rows.filter { $0.status == .ready }.count
    }

    var conflictCount: Int {
        rows.filter { $0.status.isConflict }.count
    }
}

struct BatchRenameMove: Equatable, Codable, Sendable {
    let from: URL
    let to: URL
}

struct BatchRenameUndoJournal: Equatable, Sendable {
    let appliedMoves: [BatchRenameMove]
    let createdAt: Date

    var isEmpty: Bool {
        appliedMoves.isEmpty
    }

    func invertedMoves() -> [BatchRenameMove] {
        appliedMoves.reversed().map { BatchRenameMove(from: $0.to, to: $0.from) }
    }

    @discardableResult
    func undo(fileManager: FileManager = .default) throws -> [BatchRenameMove] {
        let moves = invertedMoves()
        guard !moves.isEmpty else {
            throw BatchFileRenamerError.noChangesToApply
        }
        return try BatchFileRenamerEngine.executeMoves(moves, fileManager: fileManager)
    }
}

enum BatchFileRenamerError: LocalizedError, Equatable, Sendable {
    case conflictsDetected(Int)
    case noChangesToApply
    case sourceMissing(String)
    case destinationAlreadyExists(String)
    case executionFailed(String)

    var errorDescription: String? {
        switch self {
        case .conflictsDetected(let count):
            return count == 1
                ? String(localized: "Cannot rename: 1 naming conflict detected.")
                : String(localized: "Cannot rename: \(count) naming conflicts detected.")
        case .noChangesToApply:
            return String(localized: "No filename changes to apply.")
        case .sourceMissing(let name):
            return String(localized: "Source file not found: \(name)")
        case .destinationAlreadyExists(let name):
            return String(localized: "A file named \"\(name)\" already exists at the destination.")
        case .executionFailed(let message):
            return message
        }
    }
}

// MARK: - Batch File Renamer Engine

enum BatchFileRenamerEngine: Sendable {

    static let maxAbsoluteStartIndex = 1_000_000_000
    static let maxAbsoluteStep = 1_000_000

    static func computeSequentialNumber(startIndex: Int, index: Int, step: Int) -> Int? {
        guard (-maxAbsoluteStartIndex...maxAbsoluteStartIndex).contains(startIndex),
              (-maxAbsoluteStep...maxAbsoluteStep).contains(step) else {
            return nil
        }
        let (product, mulOverflow) = index.multipliedReportingOverflow(by: step)
        guard !mulOverflow else { return nil }
        let (result, addOverflow) = startIndex.addingReportingOverflow(product)
        guard !addOverflow else { return nil }
        return result
    }

    private enum TransformedFilenameResult {
        case success(String)
        case emptyFilename
        case numberingOverflow
        case invalidRegex(String)
    }

    static func loadMetadata(for urls: [URL]) async -> [URL: FilenameTemplateMetadata] {
        var result: [URL: FilenameTemplateMetadata] = [:]
        for url in urls {
            let std = url.standardizedFileURL
            result[std] = await OutputManager.loadTemplateMetadata(for: std)
        }
        return result
    }

    static func preview(
        urls: [URL],
        rules: BatchRenameRules,
        referenceDate: Date = Date(),
        fileManager: FileManager = .default,
        metadataByURL: [URL: FilenameTemplateMetadata] = [:],
        suggestedStemsByURL: [URL: String] = [:]
    ) -> BatchRenamePreviewPlan {
        guard !urls.isEmpty else {
            return BatchRenamePreviewPlan(rows: [])
        }

        let compiledRegex: NSRegularExpression?
        let regexErrorMessage: String?
        if rules.useRegex && !rules.findText.isEmpty {
            let rxOptions: NSRegularExpression.Options = rules.isCaseSensitive ? [] : [.caseInsensitive]
            do {
                compiledRegex = try NSRegularExpression(pattern: rules.findText, options: rxOptions)
                regexErrorMessage = nil
            } catch {
                compiledRegex = nil
                regexErrorMessage = error.localizedDescription
            }
        } else {
            compiledRegex = nil
            regexErrorMessage = nil
        }

        struct DraftRow {
            let id: UUID
            let index: Int
            let sourceURL: URL
            var destinationURL: URL
            let beforeName: String
            var afterName: String
            let sourceKey: String
            var destKey: String
            let sourceExists: Bool
            let isValidName: Bool
            let failureReason: BatchRenameConflictReason?
            var isChanged: Bool
        }

        var drafts: [DraftRow] = []
        drafts.reserveCapacity(urls.count)
        var sourceKeys: Set<String> = []

        for (index, url) in urls.enumerated() {
            let stdSource = url.standardizedFileURL
            let beforeName = stdSource.lastPathComponent
            let sourceExists = fileManager.fileExists(atPath: stdSource.path)
            let resolvedMeta: FilenameTemplateMetadata? = {
                if let explicit = metadataByURL[stdSource] ?? metadataByURL[url] {
                    return explicit
                }
                if let tmpl = rules.template, OutputManager.templateReferencesMetadataTokens(tmpl) {
                    return OutputManager.resolveLightweightMetadata(for: stdSource)
                }
                return nil
            }()

            let transformResult: TransformedFilenameResult
            if let regexErrorMessage {
                transformResult = .invalidRegex(regexErrorMessage)
            } else {
                transformResult = buildTransformedFilename(
                    for: stdSource,
                    index: index,
                    rules: rules,
                    referenceDate: referenceDate,
                    fileManager: fileManager,
                    compiledRegex: compiledRegex,
                    metadata: resolvedMeta,
                    suggestedStemOverride: suggestedStemsByURL[stdSource] ?? suggestedStemsByURL[url]
                )
            }
            let transformed: String?
            let failureReason: BatchRenameConflictReason?
            switch transformResult {
            case .success(let name):
                transformed = name
                failureReason = nil
            case .emptyFilename:
                transformed = nil
                failureReason = .emptyFilename
            case .numberingOverflow:
                transformed = nil
                failureReason = .numberingOverflow
            case .invalidRegex(let msg):
                transformed = nil
                failureReason = .invalidRegex(msg)
            }

            let isValidName = transformed != nil
            let afterName = transformed ?? ""
            let destinationURL = isValidName
                ? stdSource.deletingLastPathComponent().appendingPathComponent(afterName)
                : stdSource
            let srcKey = normalizedComparisonKey(for: stdSource)
            let dstKey = isValidName ? normalizedComparisonKey(for: destinationURL) : ""
            sourceKeys.insert(srcKey)

            drafts.append(
                DraftRow(
                    id: UUID(),
                    index: index,
                    sourceURL: stdSource,
                    destinationURL: destinationURL,
                    beforeName: beforeName,
                    afterName: afterName,
                    sourceKey: srcKey,
                    destKey: dstKey,
                    sourceExists: sourceExists,
                    isValidName: isValidName,
                    failureReason: failureReason,
                    isChanged: isValidName && afterName != beforeName
                )
            )
        }

        // Optional deterministic collision disambiguation (_1, _2, ...) preserving extension and 240-byte UTF-8 budget.
        if rules.autoDisambiguate {
            var claimedKeys: Set<String> = []
            for idx in drafts.indices where drafts[idx].sourceExists && drafts[idx].isValidName && drafts[idx].failureReason == nil {
                var draft = drafts[idx]
                let parentDir = draft.sourceURL.deletingLastPathComponent()

                let collidesInBatch = claimedKeys.contains(draft.destKey)
                let collidesOnDisk = draft.isChanged
                    && draft.destKey != draft.sourceKey
                    && !sourceKeys.contains(draft.destKey)
                    && fileManager.fileExists(atPath: draft.destinationURL.path)

                if collidesInBatch || collidesOnDisk {
                    let ext = (rules.preserveExtension && !draft.sourceURL.pathExtension.isEmpty)
                        ? draft.sourceURL.pathExtension
                        : ""
                    let baseStem: String = {
                        if !ext.isEmpty && draft.afterName.lowercased().hasSuffix(".\(ext.lowercased())") {
                            return String(draft.afterName.dropLast(ext.count + 1))
                        }
                        return draft.afterName
                    }()

                    var counter = 1
                    while true {
                        let candidateName = disambiguatedFilename(baseStem: baseStem, counter: counter, extension: ext)
                        let candidateURL = parentDir.appendingPathComponent(candidateName)
                        let candidateKey = normalizedComparisonKey(for: candidateURL)
                        let diskTaken = candidateKey != draft.sourceKey
                            && !sourceKeys.contains(candidateKey)
                            && fileManager.fileExists(atPath: candidateURL.path)
                        if !claimedKeys.contains(candidateKey) && !diskTaken {
                            draft.afterName = candidateName
                            draft.destinationURL = candidateURL
                            draft.destKey = candidateKey
                            draft.isChanged = (candidateName != draft.beforeName)
                            break
                        }
                        counter += 1
                    }
                }

                claimedKeys.insert(draft.destKey)
                drafts[idx] = draft
            }
        }

        // Count target keys across all valid rows (including unchanged files still occupying their paths)
        var targetKeyCounts: [String: Int] = [:]
        for draft in drafts where draft.isValidName {
            targetKeyCounts[draft.destKey, default: 0] += 1
        }

        var rows: [BatchRenamePreviewRow] = []
        rows.reserveCapacity(drafts.count)

        for draft in drafts {
            let status: BatchRenameRowStatus
            if !draft.sourceExists {
                status = .conflict(.sourceMissing)
            } else if let failure = draft.failureReason {
                status = .conflict(failure)
            } else if !draft.isValidName {
                status = .conflict(.emptyFilename)
            } else if (targetKeyCounts[draft.destKey] ?? 0) > 1 {
                status = .conflict(.duplicateInBatch(draft.afterName))
            } else if !draft.isChanged {
                status = .unchanged
            } else if draft.destKey != draft.sourceKey,
                      !sourceKeys.contains(draft.destKey),
                      fileManager.fileExists(atPath: draft.destinationURL.path) {
                status = .conflict(.existingFileOnDisk(draft.afterName))
            } else {
                status = .ready
            }

            rows.append(
                BatchRenamePreviewRow(
                    id: draft.id,
                    index: draft.index,
                    sourceURL: draft.sourceURL,
                    destinationURL: draft.destinationURL,
                    beforeName: draft.beforeName,
                    afterName: draft.afterName,
                    status: status
                )
            )
        }

        return BatchRenamePreviewPlan(rows: rows)
    }

    private static func disambiguatedFilename(baseStem: String, counter: Int, extension ext: String) -> String {
        let cleanExt = ext.trimmingCharacters(in: CharacterSet(charactersIn: "."))
        let extPart = cleanExt.isEmpty ? "" : ".\(cleanExt)"
        let suffixPart = "_\(counter)"
        let maxBytes = OutputReservationCoordinator.maxFilenameUTF8Bytes
        let budget = max(1, maxBytes - suffixPart.utf8.count - extPart.utf8.count)
        let clampedStem = clampUTF8Bytes(baseStem.isEmpty ? "output" : baseStem, maxBytes: budget)
            .trimmingCharacters(in: CharacterSet(charactersIn: ". "))
        let finalStem = clampedStem.isEmpty ? "output" : clampedStem
        return "\(finalStem)\(suffixPart)\(extPart)"
    }

    static func apply(
        plan: BatchRenamePreviewPlan,
        fileManager: FileManager = .default
    ) throws -> BatchRenameUndoJournal {
        let conflicts = plan.conflictCount
        guard conflicts == 0 else {
            throw BatchFileRenamerError.conflictsDetected(conflicts)
        }

        let moves = plan.rows.compactMap { row -> BatchRenameMove? in
            guard row.status == .ready else { return nil }
            return BatchRenameMove(from: row.sourceURL, to: row.destinationURL)
        }
        guard !moves.isEmpty else {
            throw BatchFileRenamerError.noChangesToApply
        }

        let executed = try executeMoves(moves, fileManager: fileManager)
        return BatchRenameUndoJournal(appliedMoves: executed, createdAt: Date())
    }

    /// Executes moves atomically with a two-phase temporary staging pass so swap cycles
    /// (e.g. `a.png -> b.png`, `b.png -> a.png`), chains (`a -> b -> c`), and case-only
    /// renames on case-insensitive APFS (`Photo.png -> photo.png`) succeed cleanly.
    static func executeMoves(
        _ moves: [BatchRenameMove],
        fileManager: FileManager = .default
    ) throws -> [BatchRenameMove] {
        guard !moves.isEmpty else {
            throw BatchFileRenamerError.noChangesToApply
        }

        let sourceKeys = Set(moves.map { normalizedComparisonKey(for: $0.from) })
        var seenDestinations: Set<String> = []

        for move in moves {
            guard fileManager.fileExists(atPath: move.from.path) else {
                throw BatchFileRenamerError.sourceMissing(move.from.lastPathComponent)
            }
            let destKey = normalizedComparisonKey(for: move.to)
            guard seenDestinations.insert(destKey).inserted else {
                throw BatchFileRenamerError.destinationAlreadyExists(move.to.lastPathComponent)
            }
            if !sourceKeys.contains(destKey), fileManager.fileExists(atPath: move.to.path) {
                throw BatchFileRenamerError.destinationAlreadyExists(move.to.lastPathComponent)
            }
        }

        // Phase 1: Stage all source files to unique hidden sibling temp paths
        var staged: [(move: BatchRenameMove, tempURL: URL)] = []
        staged.reserveCapacity(moves.count)

        do {
            for move in moves {
                let parentDir = move.from.deletingLastPathComponent()
                let tempName = ".LocalConvert-rename-\(UUID().uuidString)"
                let tempURL = parentDir.appendingPathComponent(tempName)
                try fileManager.moveItem(at: move.from, to: tempURL)
                staged.append((move: move, tempURL: tempURL))
            }
        } catch {
            for item in staged.reversed() {
                try? fileManager.moveItem(at: item.tempURL, to: item.move.from)
            }
            throw BatchFileRenamerError.executionFailed(error.localizedDescription)
        }

        // Phase 2: Move staged temp files to final destination paths
        var completed: [(move: BatchRenameMove, tempURL: URL)] = []
        completed.reserveCapacity(staged.count)

        do {
            for idx in staged.indices {
                let item = staged[idx]
                if fileManager.fileExists(atPath: item.move.to.path) {
                    throw BatchFileRenamerError.destinationAlreadyExists(item.move.to.lastPathComponent)
                }
                try fileManager.moveItem(at: item.tempURL, to: item.move.to)
                completed.append(item)
            }
        } catch {
            // Rollback completed destinations back to their tempURLs, then all tempURLs back to original sources
            for item in completed.reversed() {
                try? fileManager.moveItem(at: item.move.to, to: item.tempURL)
            }
            for item in staged.reversed() {
                if fileManager.fileExists(atPath: item.tempURL.path) {
                    try? fileManager.moveItem(at: item.tempURL, to: item.move.from)
                }
            }
            if let renamerErr = error as? BatchFileRenamerError {
                throw renamerErr
            }
            throw BatchFileRenamerError.executionFailed(error.localizedDescription)
        }

        return moves
    }

    // MARK: - Filename Transformation Helpers

    static func makeTransformedFilename(
        for url: URL,
        index: Int,
        rules: BatchRenameRules,
        referenceDate: Date = Date(),
        fileManager: FileManager = .default,
        metadata: FilenameTemplateMetadata? = nil
    ) -> String? {
        let compiledRegex: NSRegularExpression?
        if rules.useRegex && !rules.findText.isEmpty {
            let rxOpts: NSRegularExpression.Options = rules.isCaseSensitive ? [] : [.caseInsensitive]
            guard let rx = try? NSRegularExpression(pattern: rules.findText, options: rxOpts) else {
                return nil
            }
            compiledRegex = rx
        } else {
            compiledRegex = nil
        }

        switch buildTransformedFilename(
            for: url,
            index: index,
            rules: rules,
            referenceDate: referenceDate,
            fileManager: fileManager,
            compiledRegex: compiledRegex,
            metadata: metadata,
            suggestedStemOverride: nil
        ) {
        case .success(let filename):
            return filename
        case .emptyFilename, .numberingOverflow, .invalidRegex:
            return nil
        }
    }

    private static func buildTransformedFilename(
        for url: URL,
        index: Int,
        rules: BatchRenameRules,
        referenceDate: Date = Date(),
        fileManager: FileManager = .default,
        compiledRegex: NSRegularExpression?,
        metadata: FilenameTemplateMetadata?,
        suggestedStemOverride: String?
    ) -> TransformedFilenameResult {
        let originalName = url.lastPathComponent
        guard !originalName.isEmpty else { return .emptyFilename }

        let rawExtension = rules.preserveExtension ? url.pathExtension : ""
        var stem: String
        if let overrideStem = suggestedStemOverride?.trimmingCharacters(in: .whitespacesAndNewlines),
           !overrideStem.isEmpty {
            stem = overrideStem
        } else if rules.preserveExtension && !rawExtension.isEmpty {
            stem = url.deletingPathExtension().lastPathComponent
        } else {
            stem = originalName
        }

        // 1. Find & Replace (literal or regex)
        if !rules.findText.isEmpty {
            if rules.useRegex {
                guard let compiledRegex else {
                    return .invalidRegex("Failed to compile regular expression.")
                }
                let nsRange = NSRange(stem.startIndex..<stem.endIndex, in: stem)
                stem = compiledRegex.stringByReplacingMatches(
                    in: stem,
                    options: [],
                    range: nsRange,
                    withTemplate: rules.replaceText
                )
            } else {
                let options: String.CompareOptions = rules.isCaseSensitive ? [] : [.caseInsensitive]
                stem = stem.replacingOccurrences(of: rules.findText, with: rules.replaceText, options: options)
            }
        }

        // 2. Case Transform
        stem = applyCaseTransform(rules.caseTransform, to: stem)

        // 2B. Optional Smart Template Expansion (reusing OutputManager shared template engine)
        let activeTemplate = rules.template?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !activeTemplate.isEmpty {
            guard let seqVal = computeSequentialNumber(
                startIndex: rules.startIndex,
                index: index,
                step: rules.step
            ) else {
                return .numberingOverflow
            }
            let clampedPadding = min(max(rules.paddingDigits, 1), 8)
            let resolvedDate = resolveDate(
                for: url,
                source: rules.dateSource == .none ? .currentDate : rules.dateSource,
                fallback: referenceDate,
                fileManager: fileManager
            )
            let syntheticName = rawExtension.isEmpty ? stem : "\(stem).\(rawExtension)"
            let syntheticURL = url.deletingLastPathComponent().appendingPathComponent(syntheticName)
            let format = FileDetector.detectFormat(url: url) ?? .txt
            let expanded = OutputManager.expandFilenameStem(
                activeTemplate,
                inputURL: syntheticURL,
                outputFormat: format,
                date: resolvedDate,
                timeZone: .current,
                presetName: rules.presetName,
                index: seqVal,
                indexPaddingDigits: clampedPadding,
                metadata: metadata
            )
            stem = expanded
        }

        // 3. Prefix & Suffix
        let safePrefix = sanitizeComponent(rules.prefix)
        let safeSuffix = sanitizeComponent(rules.suffix)
        stem = safePrefix + stem + safeSuffix

        // 4. Date Stamp (skipped if template already emitted {date})
        if rules.dateSource != .none && !activeTemplate.contains("{date}") {
            let resolvedDate = resolveDate(
                for: url,
                source: rules.dateSource,
                fallback: referenceDate,
                fileManager: fileManager
            )
            let formattedDate = formatDateStamp(resolvedDate, format: rules.dateFormat)
            if !formattedDate.isEmpty {
                switch rules.datePlacement {
                case .prefix:
                    stem = stem.isEmpty ? formattedDate : "\(formattedDate)_\(stem)"
                case .suffix:
                    stem = stem.isEmpty ? formattedDate : "\(stem)_\(formattedDate)"
                }
            }
        }

        // 5. Sequential Numbering (skipped if template already emitted {index}/{counter})
        if rules.includeNumbering && !activeTemplate.contains("{index}") && !activeTemplate.contains("{counter}") {
            guard let numberValue = computeSequentialNumber(
                startIndex: rules.startIndex,
                index: index,
                step: rules.step
            ) else {
                return .numberingOverflow
            }
            let clampedPadding = min(max(rules.paddingDigits, 1), 8)
            let formattedNumber = formatSequentialNumber(numberValue, paddingDigits: clampedPadding)
            let safeSep = sanitizeComponent(rules.numberingSeparator)
            stem = stem.isEmpty ? formattedNumber : "\(stem)\(safeSep)\(formattedNumber)"
        }

        // 6. Sanitize & Empty / Traversal Guard
        if !activeTemplate.isEmpty {
            stem = OutputManager.sanitizeFilenameComponent(stem)
        } else {
            stem = sanitizeComponent(stem)
        }
        let trimmed = stem.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed != ".", trimmed != ".." else {
            return .emptyFilename
        }
        if !activeTemplate.isEmpty {
            stem = trimmed
        }

        if rules.preserveExtension && !rawExtension.isEmpty {
            return .success(OutputReservationCoordinator.makeOutputFilename(
                baseName: stem,
                extension: rawExtension
            ))
        }
        return .success(clampUTF8Bytes(stem, maxBytes: OutputReservationCoordinator.maxFilenameUTF8Bytes))
    }

    static func applyCaseTransform(_ transform: BatchRenameCaseTransform, to text: String) -> String {
        switch transform {
        case .none:
            return text
        case .lowercase:
            return text.lowercased()
        case .uppercase:
            return text.uppercased()
        case .titleCase:
            let words = tokenizeWords(text)
            guard !words.isEmpty else { return "" }
            return words.map { word in
                guard let first = word.first else { return "" }
                return first.uppercased() + word.dropFirst().lowercased()
            }.joined(separator: " ")
        case .kebabCase:
            let words = tokenizeWords(text)
            return words.map { $0.lowercased() }.joined(separator: "-")
        case .snakeCase:
            let words = tokenizeWords(text)
            return words.map { $0.lowercased() }.joined(separator: "_")
        }
    }

    static func tokenizeWords(_ text: String) -> [String] {
        var tokens: [String] = []
        var current = ""
        let scalars = Array(text.unicodeScalars)

        for idx in scalars.indices {
            let scalar = scalars[idx]
            if CharacterSet.alphanumerics.contains(scalar) {
                if !current.isEmpty,
                   let prevScalar = current.unicodeScalars.last,
                   CharacterSet.lowercaseLetters.contains(prevScalar),
                   CharacterSet.uppercaseLetters.contains(scalar) {
                    tokens.append(current)
                    current = ""
                } else if current.unicodeScalars.count >= 2,
                          CharacterSet.uppercaseLetters.contains(scalar),
                          idx + 1 < scalars.count,
                          CharacterSet.lowercaseLetters.contains(scalars[idx + 1]),
                          CharacterSet.uppercaseLetters.contains(scalars[idx - 1]) {
                    tokens.append(current)
                    current = ""
                }
                current.unicodeScalars.append(scalar)
            } else if !current.isEmpty {
                tokens.append(current)
                current = ""
            }
        }
        if !current.isEmpty {
            tokens.append(current)
        }
        return tokens
    }

    static func sanitizeComponent(_ raw: String) -> String {
        var result = ""
        result.reserveCapacity(raw.count)
        for scalar in raw.unicodeScalars {
            switch scalar.value {
            case 0:
                continue
            case 0x2F, 0x5C, 0x3A: // '/', '\', ':'
                result.append("-")
            case 0x200D:
                result.unicodeScalars.append(scalar)
            default:
                if CharacterSet.controlCharacters.contains(scalar) {
                    continue
                }
                result.unicodeScalars.append(scalar)
            }
        }
        return result
    }

    private static func resolveDate(
        for url: URL,
        source: BatchRenameDateSource,
        fallback: Date,
        fileManager: FileManager
    ) -> Date {
        switch source {
        case .none, .currentDate:
            return fallback
        case .fileModificationDate:
            let attrs = try? fileManager.attributesOfItem(atPath: url.path)
            return (attrs?[.modificationDate] as? Date) ?? fallback
        case .fileCreationDate:
            let attrs = try? fileManager.attributesOfItem(atPath: url.path)
            return (attrs?[.creationDate] as? Date) ?? fallback
        }
    }

    private static func formatDateStamp(_ date: Date, format: String) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone.current
        let trimmedFormat = format.trimmingCharacters(in: .whitespacesAndNewlines)
        formatter.dateFormat = trimmedFormat.isEmpty ? "yyyy-MM-dd" : trimmedFormat
        return sanitizeComponent(formatter.string(from: date))
    }

    static func formatSequentialNumber(_ value: Int, paddingDigits: Int) -> String {
        let sign = value < 0 ? "-" : ""
        let magnitude = String(value.magnitude)
        if magnitude.count >= paddingDigits {
            return sign + magnitude
        }
        let zeros = String(repeating: "0", count: paddingDigits - magnitude.count)
        return sign + zeros + magnitude
    }

    private static func clampUTF8Bytes(_ string: String, maxBytes: Int) -> String {
        guard maxBytes > 0 else { return "" }
        if string.utf8.count <= maxBytes {
            return string
        }
        var result = ""
        var used = 0
        for ch in string {
            let count = ch.utf8.count
            if used + count > maxBytes { break }
            result.append(ch)
            used += count
        }
        return result
    }

    private static func normalizedComparisonKey(for url: URL) -> String {
        let std = url.standardizedFileURL
        let parent = std.deletingLastPathComponent()
        let isCaseSensitive = (try? parent.resourceValues(forKeys: [.volumeSupportsCaseSensitiveNamesKey]).volumeSupportsCaseSensitiveNames) ?? false
        return isCaseSensitive ? std.path : std.path.lowercased()
    }
}
