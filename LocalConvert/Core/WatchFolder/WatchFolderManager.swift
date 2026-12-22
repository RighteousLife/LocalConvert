import Foundation
import AppKit
import Combine
import os.log

// MARK: - Watch Folder Dry-Run Preview Models

enum WatchFolderDryRunItemStatus: Equatable, Sendable {
    case willProcess
    case alreadyProcessed
    case excludedByExtension
    case excludedOutputProvenance
    case inFlight
}

struct WatchFolderDryRunItem: Identifiable, Equatable, Sendable {
    let id: String
    let sourceURL: URL
    let sourceFileName: String
    let predictedOutputFileName: String?
    let status: WatchFolderDryRunItemStatus
    let detail: String?
}

struct WatchFolderDryRunPreview: Equatable, Sendable {
    let ruleID: UUID
    let scannedCount: Int
    let wasTruncated: Bool
    let maxFiles: Int
    let items: [WatchFolderDryRunItem]
    let postAction: WatchFolderPostAction
    let resolvedOutputDirectoryPath: String

    var matchingItems: [WatchFolderDryRunItem] {
        items.filter { $0.status == .willProcess }
    }

    var alreadyProcessedCount: Int {
        items.filter { $0.status == .alreadyProcessed }.count
    }

    var skippedExtensionCount: Int {
        items.filter { $0.status == .excludedByExtension }.count
    }

    var excludedProvenanceCount: Int {
        items.filter { $0.status == .excludedOutputProvenance }.count
    }

    var inFlightCount: Int {
        items.filter { $0.status == .inFlight }.count
    }
}

// MARK: - Watch Folder Manager

@MainActor
final class WatchFolderManager: ObservableObject {

    static let maxConcurrentStabilityChecks = 8
    static let maxKnownOutputProvenance = 2_000

    private let logger = Logger(subsystem: "com.localconvert.app", category: "WatchFolderManager")

    let store: WatchFolderStore
    private let presetManager: PresetManager
    private let pipelineManager: PipelineManager
    private let conversionManager: ConversionManager
    private let conversionQueue: ConversionQueue
    private let presetExecutor: PresetExecutor
    var defaultOutputLocationProvider: @MainActor () -> (OutputLocation, URL?)
    var availablePipelinesProvider: @MainActor () -> [AutomationPipeline]

    @Published private(set) var rules: [WatchFolderRule] = []
    @Published private(set) var records: [WatchFolderFileRecord] = []
    @Published private(set) var scanWarningsByRuleID: [UUID: String] = [:]
    @Published var isGloballyPaused: Bool = false

    typealias PipelineExecutorHandler = @Sendable (AutomationPipeline, URL, URL, ExistingFileHandling) async throws -> PipelineRunResult
    typealias StabilityCheckHandler = @Sendable (FileStabilityDetector, URL) async -> FileStabilityOutcome
    typealias RescanExecutorHandler = @Sendable (WatchFolderMonitor, [String], Int) async -> WatchFolderScanResult

    private var monitors: [UUID: WatchFolderMonitor] = [:]
    private var securityScopedURLs: [UUID: [URL]] = [:]
    private var ruleGenerations: [UUID: UInt64] = [:]
    private var stabilityTasks: [String: Task<Void, Never>] = [:]
    private var activeRescanTasks: [UUID: (generation: UInt64, task: Task<Void, Never>)] = [:]
    private var activePipelineTasks: [String: (ruleID: UUID, generation: UInt64, task: Task<Void, Never>)] = [:]
    private var scheduledRetryTasks: [String: (ruleID: UUID, generation: UInt64, task: Task<Void, Never>)] = [:]
    private var pendingStabilityQueue: [(ruleID: UUID, generation: UInt64, url: URL, fileKey: String, recordID: UUID, forceReprocess: Bool, attempt: Int)] = []
    private var inFlightFileKeys: Set<String> = []
    private var trackedJobs: [UUID: (ruleID: UUID, generation: UInt64, recordID: UUID, fileKey: String, sourceURL: URL, canonicalPath: String, fingerprint: WatchFolderFileFingerprint, attempt: Int)] = [:]
    private var completedPostActionKeys: Set<String> = []
    private var knownGeneratedOutputPaths: [String] = []
    private var knownGeneratedResourceIDs: [String] = []
    private var cancellables = Set<AnyCancellable>()
    private var workspaceObservers: [NSObjectProtocol] = []

    /// Test / diagnostics override for FSEvents debounce interval.
    var monitorDebounceInterval: TimeInterval = 0.15

    /// Optional test injection for pipeline execution. Defaults to `PipelineRunner.run`.
    var pipelineExecutor: PipelineExecutorHandler? = nil

    /// Optional test injection for `.moveToTrash` post-action. Defaults to `FileManager.default.trashItem`.
    var trashSourceHandler: (@Sendable (URL) throws -> Void)? = nil

    /// Optional test injection for cooperative stability polling (AUD-007).
    var stabilityCheckHandler: StabilityCheckHandler? = nil

    /// Optional test injection for tracked rescan execution (AUD-007).
    var rescanExecutorHandler: RescanExecutorHandler? = nil

    /// Optional test injection for security-scoped bookmark resolution & refresh (AUD-019).
    var bookmarkResolver: (@Sendable (Data) -> (url: URL, isStale: Bool)?)? = nil
    var bookmarkCreator: (@Sendable (URL) -> Data?)? = nil

    var activeMonitorCount: Int {
        monitors.values.filter(\.isRunning).count
    }

    var activeStabilityTaskCount: Int {
        stabilityTasks.count
    }

    var activeRescanTaskCount: Int {
        activeRescanTasks.count
    }

    var activePipelineTaskCount: Int {
        activePipelineTasks.count
    }

    func currentGeneration(for ruleID: UUID) -> UInt64 {
        ruleGenerations[ruleID] ?? 0
    }

    @discardableResult
    private func advanceGeneration(for ruleID: UUID) -> UInt64 {
        let next = (ruleGenerations[ruleID] ?? 0) &+ 1
        ruleGenerations[ruleID] = next
        return next
    }

    init(
        store: WatchFolderStore = WatchFolderStore(),
        presetManager: PresetManager = .shared,
        pipelineManager: PipelineManager = .shared,
        conversionManager: ConversionManager,
        conversionQueue: ConversionQueue,
        presetExecutor: PresetExecutor = PresetExecutor(),
        defaultOutputLocationProvider: @escaping @MainActor () -> (OutputLocation, URL?) = {
            (AppSettings.shared.defaultOutputLocation.outputLocation, AppSettings.shared.customOutputDirectory)
        }
    ) {
        self.store = store
        self.presetManager = presetManager
        self.pipelineManager = pipelineManager
        self.conversionManager = conversionManager
        self.conversionQueue = conversionQueue
        self.presetExecutor = presetExecutor
        self.defaultOutputLocationProvider = defaultOutputLocationProvider
        self.availablePipelinesProvider = { [weak pipelineManager] in
            pipelineManager?.pipelines ?? []
        }

        self.rules = store.snapshot.rules
        self.records = store.snapshot.recentRecords

        observeDependencies()
    }

    // MARK: - Lifecycle & Startup Reconciliation

    func reconcileAndStartEnabledRules() {
        _ = store.reconcileStaleInProgressRecords()
        syncFromStore()

        for rule in rules {
            guard rule.isEnabled else {
                setRuleStatus(ruleID: rule.id, status: .disabled, error: nil)
                continue
            }
            if rule.isPaused || isGloballyPaused {
                setRuleStatus(ruleID: rule.id, status: .paused, error: nil)
                continue
            }
            _ = startMonitoring(ruleID: rule.id)
        }
    }

    func stopAll() {
        for ruleID in Array(Set(Array(monitors.keys) + rules.map(\.id))) {
            _ = advanceGeneration(for: ruleID)
            stopMonitorAndReleaseResources(for: ruleID)
            cancelPendingWork(for: ruleID)
        }
        for (_, task) in stabilityTasks {
            task.cancel()
        }
        stabilityTasks.removeAll()
        for (_, entry) in activePipelineTasks {
            entry.task.cancel()
        }
        activePipelineTasks.removeAll()
        for (_, entry) in scheduledRetryTasks {
            entry.task.cancel()
        }
        scheduledRetryTasks.removeAll()
        pendingStabilityQueue.removeAll()
        inFlightFileKeys.removeAll()
        trackedJobs.removeAll()
        let wsCenter = NSWorkspace.shared.notificationCenter
        for token in workspaceObservers {
            wsCenter.removeObserver(token)
        }
        workspaceObservers.removeAll()
        store.persist()
    }

    // MARK: - CRUD & Rule Lifecycle

    @discardableResult
    func addRule(_ candidate: WatchFolderRule) -> WatchFolderValidationResult {
        var rule = candidate
        let now = Date()
        rule.createdAt = now
        rule.modifiedAt = now
        let (defaultLoc, customDir) = defaultOutputLocationProvider()

        let validation = WatchFolderValidator.validate(
            rule: rule,
            existingRules: rules,
            availablePresets: presetManager.presets,
            availablePipelines: availablePipelinesProvider(),
            defaultOutputLocation: defaultLoc,
            customAppOutputDirectory: customDir
        )
        guard validation.isValid else {
            return validation
        }

        if rule.inputBookmarkData == nil {
            rule.inputBookmarkData = WatchFolderBookmarkManager.createBookmark(for: rule.inputDirectoryURL)
        }
        if !rule.isEnabled {
            rule.lastStatus = .disabled
        } else if rule.isPaused || isGloballyPaused {
            rule.lastStatus = .paused
        } else {
            rule.lastStatus = .disabled
        }

        store.update { snap in
            snap.rules.append(rule)
        }
        syncFromStore()

        if rule.isEnabled && !rule.isPaused && !isGloballyPaused {
            _ = startMonitoring(ruleID: rule.id)
        }
        return validation
    }

    @discardableResult
    func updateRule(_ updatedCandidate: WatchFolderRule) -> WatchFolderValidationResult {
        var rule = updatedCandidate
        rule.modifiedAt = Date()
        let (defaultLoc, customDir) = defaultOutputLocationProvider()

        let validation = WatchFolderValidator.validate(
            rule: rule,
            existingRules: rules,
            availablePresets: presetManager.presets,
            availablePipelines: availablePipelinesProvider(),
            defaultOutputLocation: defaultLoc,
            customAppOutputDirectory: customDir
        )
        guard validation.isValid else {
            return validation
        }

        _ = advanceGeneration(for: rule.id)
        stopMonitorAndReleaseResources(for: rule.id)
        cancelPendingWork(for: rule.id)

        if !rule.isEnabled {
            rule.lastStatus = .disabled
            rule.lastErrorMessage = nil
        } else if rule.isPaused || isGloballyPaused {
            rule.lastStatus = .paused
            rule.lastErrorMessage = nil
        } else {
            rule.lastErrorMessage = nil
        }

        store.update { snap in
            if let idx = snap.rules.firstIndex(where: { $0.id == rule.id }) {
                snap.rules[idx] = rule
            }
        }
        syncFromStore()

        if rule.isEnabled && !rule.isPaused && !isGloballyPaused {
            _ = startMonitoring(ruleID: rule.id)
        }
        return validation
    }

    func removeRule(id: UUID) {
        _ = advanceGeneration(for: id)
        stopMonitorAndReleaseResources(for: id)
        cancelPendingWork(for: id)
        scanWarningsByRuleID.removeValue(forKey: id)

        store.update { snap in
            snap.rules.removeAll { $0.id == id }
            snap.processedFingerprintsByRule.removeValue(forKey: id)
            snap.recentRecords.removeAll { $0.ruleID == id }
        }
        syncFromStore()
    }

    func clearScanWarning(for ruleID: UUID) {
        scanWarningsByRuleID.removeValue(forKey: ruleID)
    }

    @discardableResult
    func setEnabled(_ enabled: Bool, for ruleID: UUID) -> WatchFolderValidationResult? {
        guard let existing = rules.first(where: { $0.id == ruleID }) else { return nil }
        if !enabled {
            _ = advanceGeneration(for: ruleID)
            stopMonitorAndReleaseResources(for: ruleID)
            cancelPendingWork(for: ruleID)
            store.update { snap in
                if let idx = snap.rules.firstIndex(where: { $0.id == ruleID }) {
                    snap.rules[idx].isEnabled = false
                    snap.rules[idx].lastStatus = .disabled
                    snap.rules[idx].lastErrorMessage = nil
                    snap.rules[idx].modifiedAt = Date()
                }
            }
            syncFromStore()
            return WatchFolderValidationResult(isValid: true, errorMessage: nil, warningMessage: nil)
        }

        var candidate = existing
        candidate.isEnabled = true
        let (defaultLoc, customDir) = defaultOutputLocationProvider()
        let validation = WatchFolderValidator.validate(
            rule: candidate,
            existingRules: rules,
            availablePresets: presetManager.presets,
            availablePipelines: availablePipelinesProvider(),
            defaultOutputLocation: defaultLoc,
            customAppOutputDirectory: customDir
        )

        guard validation.isValid else {
            setRuleStatus(
                ruleID: ruleID,
                status: .error(validation.errorMessage ?? "Invalid Watch Folder configuration."),
                error: validation.errorMessage
            )
            return validation
        }

        store.update { snap in
            if let idx = snap.rules.firstIndex(where: { $0.id == ruleID }) {
                snap.rules[idx].isEnabled = true
                snap.rules[idx].modifiedAt = Date()
            }
        }
        syncFromStore()

        if !existing.isPaused && !isGloballyPaused {
            _ = startMonitoring(ruleID: ruleID)
        } else {
            setRuleStatus(ruleID: ruleID, status: .paused, error: nil)
        }
        return validation
    }

    func setPaused(_ paused: Bool, for ruleID: UUID) {
        guard let existing = rules.first(where: { $0.id == ruleID }) else { return }
        store.update { snap in
            if let idx = snap.rules.firstIndex(where: { $0.id == ruleID }) {
                snap.rules[idx].isPaused = paused
                snap.rules[idx].modifiedAt = Date()
                if !snap.rules[idx].isEnabled {
                    snap.rules[idx].lastStatus = .disabled
                } else if paused || isGloballyPaused {
                    snap.rules[idx].lastStatus = .paused
                }
            }
        }
        syncFromStore()

        if paused {
            _ = advanceGeneration(for: ruleID)
            stopMonitorAndReleaseResources(for: ruleID)
            cancelPendingWork(for: ruleID)
        } else if existing.isEnabled && !isGloballyPaused {
            _ = startMonitoring(ruleID: ruleID)
        }
    }

    func pauseAll() {
        guard !isGloballyPaused else { return }
        isGloballyPaused = true
        for rule in rules where rule.isEnabled {
            _ = advanceGeneration(for: rule.id)
            stopMonitorAndReleaseResources(for: rule.id)
            cancelPendingWork(for: rule.id)
            setRuleStatus(ruleID: rule.id, status: .paused, error: nil)
        }
    }

    func resumeAll() {
        guard isGloballyPaused else { return }
        isGloballyPaused = false
        for rule in rules where rule.isEnabled && !rule.isPaused {
            _ = startMonitoring(ruleID: rule.id)
        }
    }

    // MARK: - Monitoring Execution

    @discardableResult
    func startMonitoring(ruleID: UUID) -> Bool {
        guard let rule = rules.first(where: { $0.id == ruleID }),
              rule.isEnabled,
              !rule.isPaused,
              !isGloballyPaused else {
            return false
        }

        stopMonitorAndReleaseResources(for: ruleID)

        var activeURL = rule.inputDirectoryURL
        var scopedList: [URL] = []

        let resolveBookmarkFn = bookmarkResolver ?? { WatchFolderBookmarkManager.resolveBookmark($0) }
        let createBookmarkFn = bookmarkCreator ?? { WatchFolderBookmarkManager.createBookmark(for: $0) }

        if let bmData = rule.inputBookmarkData {
            if let resolved = resolveBookmarkFn(bmData) {
                activeURL = resolved.url.standardizedFileURL
                if activeURL.startAccessingSecurityScopedResource() {
                    scopedList.append(activeURL)
                }
                if resolved.isStale {
                    if let refreshed = createBookmarkFn(activeURL) {
                        store.update { snap in
                            if let idx = snap.rules.firstIndex(where: { $0.id == ruleID }) {
                                snap.rules[idx].inputDirectoryPath = activeURL.path
                                snap.rules[idx].inputBookmarkData = refreshed
                            }
                        }
                        syncFromStore()
                    } else {
                        for url in scopedList {
                            url.stopAccessingSecurityScopedResource()
                        }
                        let inName = activeURL.lastPathComponent
                        let msg = "Could not refresh security-scoped access for watched folder '\(inName)'. Re-select the folder."
                        logger.error("Failed to refresh stale input bookmark for rule \(ruleID.uuidString, privacy: .public) at \(activeURL.path, privacy: .private)")
                        StructuredDiagnostics.record(
                            category: .watchFolder,
                            severity: .validation,
                            stage: "refreshInputBookmark",
                            operationID: ruleID.uuidString,
                            filename: inName,
                            message: msg
                        )
                        setRuleStatus(ruleID: ruleID, status: .error(msg), error: msg)
                        return false
                    }
                }
            } else {
                let msg = "Security-scoped access to '\(activeURL.lastPathComponent)' expired or permission was revoked. Re-select the folder."
                setRuleStatus(ruleID: ruleID, status: .error(msg), error: msg)
                return false
            }
        }

        if case .customDirectory(let outPath, let outBookmark?) = rule.outputDestination {
            if let resolvedOut = resolveBookmarkFn(outBookmark) {
                let resolvedOutURL = resolvedOut.url.standardizedFileURL
                if resolvedOutURL.startAccessingSecurityScopedResource() {
                    scopedList.append(resolvedOutURL)
                }
                if resolvedOut.isStale {
                    if let refreshedOut = createBookmarkFn(resolvedOutURL) {
                        store.update { snap in
                            if let idx = snap.rules.firstIndex(where: { $0.id == ruleID }) {
                                snap.rules[idx].outputDestination = .customDirectory(
                                    path: resolvedOutURL.path,
                                    bookmarkData: refreshedOut
                                )
                            }
                        }
                        syncFromStore()
                    } else {
                        for url in scopedList {
                            url.stopAccessingSecurityScopedResource()
                        }
                        let outName = resolvedOutURL.lastPathComponent
                        let msg = "Could not refresh security-scoped access for output folder '\(outName)'. Re-select the output folder."
                        logger.error("Failed to refresh stale output bookmark for rule \(ruleID.uuidString, privacy: .public) at \(resolvedOutURL.path, privacy: .private)")
                        StructuredDiagnostics.record(
                            category: .watchFolder,
                            severity: .validation,
                            stage: "refreshOutputBookmark",
                            operationID: ruleID.uuidString,
                            filename: outName,
                            message: msg
                        )
                        setRuleStatus(ruleID: ruleID, status: .error(msg), error: msg)
                        return false
                    }
                }
            } else {
                for url in scopedList {
                    url.stopAccessingSecurityScopedResource()
                }
                let outName = URL(fileURLWithPath: outPath).lastPathComponent
                let msg = "Security-scoped access to output folder '\(outName)' expired or permission was revoked. Re-select the output folder."
                logger.error("Failed to resolve output bookmark for rule \(ruleID.uuidString, privacy: .public) at \(outPath, privacy: .private)")
                StructuredDiagnostics.record(
                    category: .watchFolder,
                    severity: .validation,
                    stage: "resolveOutputBookmark",
                    operationID: ruleID.uuidString,
                    filename: outName,
                    message: msg
                )
                setRuleStatus(ruleID: ruleID, status: .error(msg), error: msg)
                return false
            }
        }

        if !scopedList.isEmpty {
            securityScopedURLs[ruleID] = scopedList
        }

        guard let refreshedRule = rules.first(where: { $0.id == ruleID }) else { return false }
        let (defaultLoc, customDir) = defaultOutputLocationProvider()
        let validation = WatchFolderValidator.validate(
            rule: refreshedRule,
            existingRules: rules,
            availablePresets: presetManager.presets,
            availablePipelines: availablePipelinesProvider(),
            defaultOutputLocation: defaultLoc,
            customAppOutputDirectory: customDir
        )

        guard validation.isValid else {
            stopMonitorAndReleaseResources(for: ruleID)
            let msg = validation.errorMessage ?? "Invalid Watch Folder configuration."
            setRuleStatus(ruleID: ruleID, status: .error(msg), error: msg)
            return false
        }

        let excludedPrefixes = computeExcludedCanonicalPrefixes(for: refreshedRule)
        let monitor = WatchFolderMonitor(
            directoryURL: activeURL,
            includeSubdirectories: refreshedRule.includeSubdirectories,
            excludedCanonicalPrefixes: excludedPrefixes,
            debounceInterval: monitorDebounceInterval,
            onFilesChanged: { [weak self] changedURLs in
                Task { @MainActor [weak self] in
                    self?.handleDetectedFiles(changedURLs, for: ruleID)
                }
            },
            onError: { [weak self] errMsg in
                Task { @MainActor [weak self] in
                    self?.handleMonitorError(errMsg, for: ruleID)
                }
            },
            onWarning: { [weak self] warningMsg in
                Task { @MainActor [weak self] in
                    self?.scanWarningsByRuleID[ruleID] = warningMsg
                }
            }
        )

        guard monitor.start() else {
            stopMonitorAndReleaseResources(for: ruleID)
            let msg = "Could not start filesystem monitor for '\(activeURL.lastPathComponent)'."
            setRuleStatus(ruleID: ruleID, status: .error(msg), error: msg)
            return false
        }

        monitors[ruleID] = monitor
        setRuleStatus(ruleID: ruleID, status: .active, error: nil)
        logger.info("Started Watch Folder '\(refreshedRule.name, privacy: .public)' on '\(activeURL.lastPathComponent, privacy: .public)'")
        return true
    }

    /// Scans visible eligible files in a rule's directory off the main actor and feeds them through the normal detection pipeline.
    func rescanRule(id ruleID: UUID) {
        performRescan(id: ruleID, maxFiles: 500)
    }

    func performRescan(id ruleID: UUID, maxFiles: Int = 500) {
        guard let rule = rules.first(where: { $0.id == ruleID }),
              rule.isEnabled,
              !rule.isPaused,
              !isGloballyPaused else {
            return
        }

        activeRescanTasks.removeValue(forKey: ruleID)?.task.cancel()

        let generation = currentGeneration(for: ruleID)
        let excludedPrefixes = computeExcludedCanonicalPrefixes(for: rule)
        let dirURL = rule.inputDirectoryURL
        let includeSubs = rule.includeSubdirectories
        let tempMonitor = WatchFolderMonitor(
            directoryURL: dirURL,
            includeSubdirectories: includeSubs,
            excludedCanonicalPrefixes: excludedPrefixes,
            onFilesChanged: { _ in },
            onError: { _ in }
        )
        let rescanOverride = rescanExecutorHandler

        let task = Task { @MainActor [weak self] in
            let scanResult = await Self.executeRescanOffMainActor(
                monitor: tempMonitor,
                excludedPrefixes: excludedPrefixes,
                maxFiles: maxFiles,
                override: rescanOverride
            )
            guard let self else { return }
            if self.activeRescanTasks[ruleID]?.generation == generation {
                self.activeRescanTasks.removeValue(forKey: ruleID)
            }
            guard !Task.isCancelled,
                  generation == self.currentGeneration(for: ruleID),
                  let liveRule = self.rules.first(where: { $0.id == ruleID }),
                  liveRule.isEnabled,
                  !liveRule.isPaused,
                  !self.isGloballyPaused else {
                return
            }
            if let warning = scanResult.warningMessage {
                self.scanWarningsByRuleID[ruleID] = warning
                self.logger.warning("Watch Folder rescan truncated for rule \(ruleID.uuidString, privacy: .public): \(warning, privacy: .private)")
            } else {
                self.scanWarningsByRuleID.removeValue(forKey: ruleID)
            }
            guard !scanResult.urls.isEmpty else { return }
            self.handleDetectedFiles(scanResult.urls, for: ruleID)
        }
        activeRescanTasks[ruleID] = (generation: generation, task: task)
    }

    private nonisolated static func executeRescanOffMainActor(
        monitor: WatchFolderMonitor,
        excludedPrefixes: [String],
        maxFiles: Int,
        override: RescanExecutorHandler?
    ) async -> WatchFolderScanResult {
        if Task.isCancelled {
            return WatchFolderScanResult(urls: [], wasTruncated: false, maxFiles: maxFiles, warningMessage: nil)
        }
        if let override {
            return await override(monitor, excludedPrefixes, maxFiles)
        }
        return monitor.scanVisibleFilesWithStatus(excludedPrefixes: excludedPrefixes, maxFiles: maxFiles)
    }

    private struct DryRunComputationInput: Sendable {
        let rule: WatchFolderRule
        let excludedPrefixes: [String]
        let resolvedOutputDirectoryPath: String
        let targetFormat: FileFormat?
        let effectiveTemplate: String
        let presetDisplayName: String?
        let processedMap: [String: WatchFolderFileFingerprint]
        let knownGeneratedOutputPaths: Set<String>
        let knownGeneratedResourceIDs: Set<String>
        let inFlightFileKeys: Set<String>
        let maxFiles: Int
        let referenceDate: Date
    }

    private func makeDryRunInput(
        for rule: WatchFolderRule,
        maxFiles: Int,
        referenceDate: Date
    ) -> DryRunComputationInput {
        let excludedPrefixes = computeExcludedCanonicalPrefixes(for: rule)
        let (defaultLoc, customDir) = defaultOutputLocationProvider()
        let preset = presetManager.presets.first { $0.id == rule.presetID }
        let pipeline = rule.pipelineID.flatMap { pid in
            availablePipelinesProvider().first { $0.id == pid }
        }
        let resolvedOutputDir = rule.outputDestination.resolvedDirectory(
            for: rule.inputDirectoryURL,
            preset: pipeline == nil ? preset : nil,
            defaultOutputLocation: defaultLoc,
            customAppOutputDirectory: customDir
        )

        let targetFormat: FileFormat? = {
            if let pipeline {
                return pipeline.enabledSteps.last?.targetFormat
            }
            return preset?.targetFormat
        }()
        let templateToUse = rule.filenameTemplate?.trimmingCharacters(in: .whitespacesAndNewlines)
        let effectiveTemplate = (templateToUse?.isEmpty == false ? templateToUse : nil) ?? OutputManager.defaultFilenameTemplate
        let presetDisplayName = pipeline?.name ?? preset?.name
        let processedMap = store.snapshot.processedFingerprintsByRule[rule.id] ?? [:]

        return DryRunComputationInput(
            rule: rule,
            excludedPrefixes: excludedPrefixes,
            resolvedOutputDirectoryPath: resolvedOutputDir.path,
            targetFormat: targetFormat,
            effectiveTemplate: effectiveTemplate,
            presetDisplayName: presetDisplayName,
            processedMap: processedMap,
            knownGeneratedOutputPaths: Set(knownGeneratedOutputPaths),
            knownGeneratedResourceIDs: Set(knownGeneratedResourceIDs),
            inFlightFileKeys: inFlightFileKeys,
            maxFiles: maxFiles,
            referenceDate: referenceDate
        )
    }

    /// Strictly read-only dry-run preview executed off `@MainActor` (filesystem enumeration, `stat` fingerprinting,
    /// and lightweight metadata header reads run on the cooperative pool without blocking the UI thread).
    func dryRunPreviewAsync(
        for rule: WatchFolderRule,
        maxFiles: Int = 200,
        referenceDate: Date = Date(),
        onWorkerThreadObserved: (@Sendable (Bool) -> Void)? = nil
    ) async -> WatchFolderDryRunPreview {
        let input = makeDryRunInput(for: rule, maxFiles: maxFiles, referenceDate: referenceDate)
        return await Self.computeDryRunPreviewOffMainActor(
            input: input,
            onWorkerThreadObserved: onWorkerThreadObserved
        )
    }

    /// Synchronous read-only dry-run preview retained for backward-compatible callers/tests; delegates to
    /// the shared nonisolated `computeDryRunPreview` implementation.
    func dryRunPreview(
        for rule: WatchFolderRule,
        maxFiles: Int = 200,
        referenceDate: Date = Date()
    ) -> WatchFolderDryRunPreview {
        let input = makeDryRunInput(for: rule, maxFiles: maxFiles, referenceDate: referenceDate)
        return Self.computeDryRunPreview(input: input)
    }

    private nonisolated static func computeDryRunPreviewOffMainActor(
        input: DryRunComputationInput,
        onWorkerThreadObserved: (@Sendable (Bool) -> Void)?
    ) async -> WatchFolderDryRunPreview {
        onWorkerThreadObserved?(pthread_main_np() != 0)
        return computeDryRunPreview(input: input)
    }

    private nonisolated static func computeDryRunPreview(input: DryRunComputationInput) -> WatchFolderDryRunPreview {
        let rule = input.rule
        let scan = WatchFolderMonitor.enumerateVisibleFilesReadOnly(
            in: rule.inputDirectoryURL,
            includeSubdirectories: rule.includeSubdirectories,
            excludedPrefixes: input.excludedPrefixes,
            maxFiles: input.maxFiles
        )

        var items: [WatchFolderDryRunItem] = []
        items.reserveCapacity(scan.urls.count)
        var matchSequenceIndex = 1

        for rawURL in scan.urls {
            if Task.isCancelled { break }
            let url = rawURL.standardizedFileURL
            let canonical = WatchFolderPathSafety.canonicalPath(for: url)
            let fileName = url.lastPathComponent

            if !rule.matchesExtensionFilter(url: url) {
                items.append(
                    WatchFolderDryRunItem(
                        id: canonical,
                        sourceURL: url,
                        sourceFileName: fileName,
                        predictedOutputFileName: nil,
                        status: .excludedByExtension,
                        detail: String(localized: "Extension filtered out")
                    )
                )
                continue
            }

            let currentFP = WatchFolderFileFingerprint.capture(for: url)
            let isKnownOutput = input.knownGeneratedOutputPaths.contains(canonical)
                || (currentFP?.resourceIdentifierBase64.map { input.knownGeneratedResourceIDs.contains($0) } ?? false)
            if isKnownOutput {
                items.append(
                    WatchFolderDryRunItem(
                        id: canonical,
                        sourceURL: url,
                        sourceFileName: fileName,
                        predictedOutputFileName: nil,
                        status: .excludedOutputProvenance,
                        detail: String(localized: "Generated output excluded")
                    )
                )
                continue
            }

            let fileKey = "\(rule.id.uuidString)|\(canonical)"
            if input.inFlightFileKeys.contains(fileKey) {
                items.append(
                    WatchFolderDryRunItem(
                        id: canonical,
                        sourceURL: url,
                        sourceFileName: fileName,
                        predictedOutputFileName: nil,
                        status: .inFlight,
                        detail: String(localized: "Currently processing")
                    )
                )
                continue
            }

            if let fp = currentFP,
               let prev = input.processedMap[canonical],
               prev.matchesContent(of: fp) {
                items.append(
                    WatchFolderDryRunItem(
                        id: canonical,
                        sourceURL: url,
                        sourceFileName: fileName,
                        predictedOutputFileName: nil,
                        status: .alreadyProcessed,
                        detail: String(localized: "Already processed (unchanged)")
                    )
                )
                continue
            }

            let predictedName: String?
            if let targetFormat = input.targetFormat {
                let metadata = OutputManager.templateReferencesMetadataTokens(input.effectiveTemplate)
                    ? OutputManager.resolveLightweightMetadata(for: url)
                    : nil
                predictedName = OutputManager.expandFilenameTemplate(
                    input.effectiveTemplate,
                    inputURL: url,
                    outputFormat: targetFormat,
                    date: input.referenceDate,
                    presetName: input.presetDisplayName,
                    index: matchSequenceIndex,
                    metadata: metadata
                )
            } else {
                predictedName = nil
            }
            matchSequenceIndex += 1

            items.append(
                WatchFolderDryRunItem(
                    id: canonical,
                    sourceURL: url,
                    sourceFileName: fileName,
                    predictedOutputFileName: predictedName,
                    status: .willProcess,
                    detail: nil
                )
            )
        }

        return WatchFolderDryRunPreview(
            ruleID: rule.id,
            scannedCount: scan.urls.count,
            wasTruncated: scan.wasTruncated,
            maxFiles: input.maxFiles,
            items: items,
            postAction: rule.postAction,
            resolvedOutputDirectoryPath: input.resolvedOutputDirectoryPath
        )
    }

    // MARK: - Event Handling, Duplicate Suppression & Execution

    func handleDetectedFiles(_ urls: [URL], for ruleID: UUID, forceReprocess: Bool = false) {
        enqueueDetectedFiles(urls, for: ruleID, forceReprocess: forceReprocess, attempt: 0, existingRecordID: nil)
    }

    private func enqueueDetectedFiles(
        _ urls: [URL],
        for ruleID: UUID,
        forceReprocess: Bool,
        attempt: Int,
        existingRecordID: UUID?
    ) {
        guard !isGloballyPaused,
              let rule = rules.first(where: { $0.id == ruleID }),
              rule.isEnabled,
              !rule.isPaused else {
            return
        }

        let activeGeneration = currentGeneration(for: ruleID)
        let excludedPrefixes = computeExcludedCanonicalPrefixes(for: rule)

        for rawURL in urls {
            let url = rawURL.standardizedFileURL
            guard !WatchFolderPathSafety.isTemporaryOrHiddenFile(url) else { continue }

            let canonical = WatchFolderPathSafety.canonicalPath(for: url)
            if excludedPrefixes.contains(where: { WatchFolderPathSafety.isPath(canonical, equalToOrInside: $0) }) {
                continue
            }

            if !rule.includeSubdirectories {
                let rootCanonical = WatchFolderPathSafety.canonicalPath(for: rule.inputDirectoryURL)
                let parentCanonical = WatchFolderPathSafety.canonicalPath(for: url.deletingLastPathComponent())
                if parentCanonical != rootCanonical {
                    continue
                }
            }

            // Per-rule extension filter
            if !rule.matchesExtensionFilter(url: url) {
                upsertRecord(
                    ruleID: ruleID,
                    url: url,
                    state: .ignored,
                    fingerprint: nil,
                    reason: String(localized: "Skipped: file extension does not match Watch Folder filter.")
                )
                continue
            }

            // Provenance loop guard: never reprocess outputs generated by LocalConvert
            let currentFP = WatchFolderFileFingerprint.capture(for: url)
            if isKnownGeneratedOutput(canonicalPath: canonical, resourceID: currentFP?.resourceIdentifierBase64) {
                upsertRecord(
                    ruleID: ruleID,
                    url: url,
                    state: .ignored,
                    fingerprint: currentFP,
                    reason: "Excluded output file generated by LocalConvert."
                )
                continue
            }

            let fileKey = Self.fileKey(ruleID: ruleID, canonicalPath: canonical)
            if inFlightFileKeys.contains(fileKey) {
                continue
            }

            // Idempotency guard against previously completed unchanged files
            if !forceReprocess,
               let fp = currentFP,
               let prevCompleted = store.snapshot.processedFingerprintsByRule[ruleID]?[canonical],
               prevCompleted.matchesContent(of: fp) {
                continue
            }

            inFlightFileKeys.insert(fileKey)
            let recordID: UUID
            if let existingRecordID {
                recordID = existingRecordID
                transitionRecord(id: recordID, to: .pending, fingerprint: currentFP, retryCount: attempt, reason: "Retrying (attempt \(attempt))...")
            } else {
                recordID = upsertRecord(
                    ruleID: ruleID,
                    url: url,
                    state: .pending,
                    fingerprint: currentFP,
                    reason: nil
                )
            }

            pendingStabilityQueue.append((
                ruleID: ruleID,
                generation: activeGeneration,
                url: url,
                fileKey: fileKey,
                recordID: recordID,
                forceReprocess: forceReprocess,
                attempt: attempt
            ))
        }

        drainPendingStabilityChecks()
    }

    func retryRecord(id recordID: UUID) {
        guard let record = records.first(where: { $0.id == recordID }), record.canRetry else { return }
        let url = URL(fileURLWithPath: record.filePath).standardizedFileURL
        guard FileManager.default.fileExists(atPath: url.path) else {
            transitionRecord(
                id: recordID,
                to: .failed,
                reason: "Source file no longer exists on disk."
            )
            return
        }
        handleDetectedFiles([url], for: record.ruleID, forceReprocess: true)
    }

    func clearRecords(for ruleID: UUID? = nil) {
        store.update { snap in
            if let ruleID {
                snap.recentRecords.removeAll { $0.ruleID == ruleID }
            } else {
                snap.recentRecords.removeAll()
            }
        }
        syncFromStore()
    }

    // MARK: - Stability Task Pump

    private func drainPendingStabilityChecks() {
        while stabilityTasks.count < Self.maxConcurrentStabilityChecks, !pendingStabilityQueue.isEmpty {
            let item = pendingStabilityQueue.removeFirst()
            guard item.generation == currentGeneration(for: item.ruleID),
                  let rule = rules.first(where: { $0.id == item.ruleID }),
                  rule.isEnabled,
                  !rule.isPaused,
                  !isGloballyPaused else {
                inFlightFileKeys.remove(item.fileKey)
                transitionRecord(
                    id: item.recordID,
                    to: .ignored,
                    reason: "Watch Folder paused, disabled, or updated before processing."
                )
                continue
            }

            transitionRecord(id: item.recordID, to: .stabilizing, reason: "Checking file write completion...")

            let detector = FileStabilityDetector(
                settleDelaySeconds: rule.settleDelaySeconds,
                maxWaitSeconds: rule.maxStabilityWaitSeconds,
                requiredStableObservations: 2
            )

            let stabilityOverride = stabilityCheckHandler
            let task = Task { @MainActor [weak self] in
                guard let self else { return }
                let outcome = await Self.runStabilityCheckOffMainActor(
                    detector: detector,
                    url: item.url,
                    override: stabilityOverride
                )

                self.stabilityTasks.removeValue(forKey: item.fileKey)
                guard !Task.isCancelled, item.generation == self.currentGeneration(for: item.ruleID) else {
                    self.inFlightFileKeys.remove(item.fileKey)
                    return
                }
                self.handleStabilityResult(
                    outcome: outcome,
                    item: item
                )
                self.drainPendingStabilityChecks()
            }

            stabilityTasks[item.fileKey] = task
        }
    }

    /// Runs `FileStabilityDetector.waitForStability` on the cooperative concurrent pool while
    /// preserving direct structured cancellation propagation from the parent `stabilityTasks[key]`.
    private nonisolated static func runStabilityCheckOffMainActor(
        detector: FileStabilityDetector,
        url: URL,
        override: StabilityCheckHandler?
    ) async -> FileStabilityOutcome {
        if let override {
            return await override(detector, url)
        }
        return await detector.waitForStability(of: url)
    }

    private func handleStabilityResult(
        outcome: FileStabilityOutcome,
        item: (ruleID: UUID, generation: UInt64, url: URL, fileKey: String, recordID: UUID, forceReprocess: Bool, attempt: Int)
    ) {
        guard item.generation == currentGeneration(for: item.ruleID) else {
            inFlightFileKeys.remove(item.fileKey)
            return
        }
        switch outcome {
        case .ignored(let reason):
            inFlightFileKeys.remove(item.fileKey)
            transitionRecord(id: item.recordID, to: .ignored, reason: reason)

        case .timedOut(let reason), .unreadable(let reason):
            inFlightFileKeys.remove(item.fileKey)
            transitionRecord(id: item.recordID, to: .failed, reason: ErrorDetailsFormatter.sanitize(reason))

        case .stable(let fingerprint):
            guard let rule = rules.first(where: { $0.id == item.ruleID }),
                  rule.isEnabled,
                  !rule.isPaused,
                  !isGloballyPaused else {
                inFlightFileKeys.remove(item.fileKey)
                transitionRecord(id: item.recordID, to: .ignored, reason: "Watch Folder paused before queueing.")
                return
            }

            let canonical = WatchFolderPathSafety.canonicalPath(for: item.url)
            if isKnownGeneratedOutput(canonicalPath: canonical, resourceID: fingerprint.resourceIdentifierBase64) {
                inFlightFileKeys.remove(item.fileKey)
                transitionRecord(
                    id: item.recordID,
                    to: .ignored,
                    fingerprint: fingerprint,
                    reason: "Excluded output file generated by LocalConvert."
                )
                return
            }

            if !item.forceReprocess,
               let prev = store.snapshot.processedFingerprintsByRule[item.ruleID]?[canonical],
               prev.matchesContent(of: fingerprint) {
                inFlightFileKeys.remove(item.fileKey)
                transitionRecord(
                    id: item.recordID,
                    to: .completed,
                    fingerprint: fingerprint,
                    reason: "Already converted (unchanged)."
                )
                return
            }

            if let targetPipelineID = rule.pipelineID {
                guard let pipeline = availablePipelinesProvider().first(where: { $0.id == targetPipelineID }) else {
                    inFlightFileKeys.remove(item.fileKey)
                    let msg = "Selected pipeline was deleted or is unavailable."
                    transitionRecord(id: item.recordID, to: .failed, fingerprint: fingerprint, reason: msg)
                    pauseRuleOnMissingPreset(ruleID: rule.id, message: msg)
                    return
                }

                let (defaultLoc, customDir) = defaultOutputLocationProvider()
                let outputDir = rule.outputDestination.resolvedDirectory(
                    for: rule.inputDirectoryURL,
                    preset: nil,
                    defaultOutputLocation: defaultLoc,
                    customAppOutputDirectory: customDir
                )
                let inCanonical = WatchFolderPathSafety.canonicalPath(for: rule.inputDirectoryURL)
                let outCanonical = WatchFolderPathSafety.canonicalPath(for: outputDir)
                guard outCanonical != inCanonical,
                      !WatchFolderPathSafety.isPath(inCanonical, equalToOrInside: outCanonical) else {
                    inFlightFileKeys.remove(item.fileKey)
                    let msg = "Blocked execution to prevent output directory loop."
                    transitionRecord(id: item.recordID, to: .failed, fingerprint: fingerprint, reason: msg)
                    stopMonitorAndReleaseResources(for: rule.id)
                    setRuleStatus(ruleID: rule.id, status: .error(msg), error: msg)
                    return
                }

                transitionRecord(
                    id: item.recordID,
                    to: .processing,
                    fingerprint: fingerprint,
                    reason: "Running pipeline '\(pipeline.name)'"
                )
                let capturedGen = item.generation
                let capturedAttempt = item.attempt
                let runner = self.pipelineExecutor ?? { p, inURL, outDir, policy in
                    try await PipelineRunner.run(
                        pipeline: p,
                        inputURL: inURL,
                        outputDirectory: outDir,
                        collisionPolicy: policy
                    )
                }
                let pipeTask = Task { @MainActor [weak self] in
                    guard let self else { return }
                    do {
                        try Task.checkCancellation()
                        let result = try await runner(
                            pipeline,
                            item.url,
                            outputDir,
                            rule.collisionPolicy
                        )
                        self.activePipelineTasks.removeValue(forKey: item.fileKey)
                        guard !Task.isCancelled, capturedGen == self.currentGeneration(for: rule.id) else {
                            self.inFlightFileKeys.remove(item.fileKey)
                            return
                        }
                        self.recordGeneratedOutputProvenance(result.outputURL)
                        self.inFlightFileKeys.remove(item.fileKey)
                        self.store.update { snap in
                            var ruleMap = snap.processedFingerprintsByRule[rule.id] ?? [:]
                            ruleMap[canonical] = fingerprint
                            snap.processedFingerprintsByRule[rule.id] = ruleMap
                        }
                        self.applyPostActionIfNeeded(
                            ruleID: rule.id,
                            sourceURL: item.url,
                            fingerprint: fingerprint,
                            verifiedOutputs: [result.outputURL]
                        )
                        self.transitionRecord(
                            id: item.recordID,
                            to: .completed,
                            fingerprint: fingerprint,
                            outputPaths: [result.outputURL.path],
                            reason: "Pipeline '\(pipeline.name)' finished"
                        )
                    } catch is CancellationError {
                        self.activePipelineTasks.removeValue(forKey: item.fileKey)
                        self.inFlightFileKeys.remove(item.fileKey)
                        if capturedGen == self.currentGeneration(for: rule.id) {
                            self.transitionRecord(
                                id: item.recordID,
                                to: .failed,
                                fingerprint: fingerprint,
                                reason: "Pipeline cancelled."
                            )
                        }
                    } catch {
                        self.activePipelineTasks.removeValue(forKey: item.fileKey)
                        self.inFlightFileKeys.remove(item.fileKey)
                        guard capturedGen == self.currentGeneration(for: rule.id) else { return }
                        self.transitionRecord(
                            id: item.recordID,
                            to: .failed,
                            fingerprint: fingerprint,
                            retryCount: capturedAttempt,
                            reason: ErrorDetailsFormatter.sanitize(error.localizedDescription)
                        )
                        self.scheduleBoundedRetryIfEligible(
                            rule: rule,
                            generation: capturedGen,
                            sourceURL: item.url,
                            fileKey: item.fileKey,
                            recordID: item.recordID,
                            currentAttempt: capturedAttempt,
                            error: error
                        )
                    }
                }
                activePipelineTasks[item.fileKey] = (ruleID: rule.id, generation: capturedGen, task: pipeTask)
                return
            }

            guard let preset = presetManager.presets.first(where: { $0.id == rule.presetID }) else {
                inFlightFileKeys.remove(item.fileKey)
                let msg = "Selected preset was deleted or is unavailable."
                transitionRecord(id: item.recordID, to: .failed, fingerprint: fingerprint, reason: msg)
                pauseRuleOnMissingPreset(ruleID: rule.id, message: msg)
                return
            }

            let (defaultLoc, customDir) = defaultOutputLocationProvider()
            let outputDir = rule.outputDestination.resolvedDirectory(
                for: rule.inputDirectoryURL,
                preset: preset,
                defaultOutputLocation: defaultLoc,
                customAppOutputDirectory: customDir
            )

            // Final runtime loop safety check before invoking PresetExecutor
            let inCanonical = WatchFolderPathSafety.canonicalPath(for: rule.inputDirectoryURL)
            let outCanonical = WatchFolderPathSafety.canonicalPath(for: outputDir)
            guard outCanonical != inCanonical,
                  !WatchFolderPathSafety.isPath(inCanonical, equalToOrInside: outCanonical) else {
                inFlightFileKeys.remove(item.fileKey)
                let msg = "Blocked execution to prevent output directory loop."
                transitionRecord(id: item.recordID, to: .failed, fingerprint: fingerprint, reason: msg)
                stopMonitorAndReleaseResources(for: rule.id)
                setRuleStatus(ruleID: rule.id, status: .error(msg), error: msg)
                return
            }

            let report = presetExecutor.execute(
                preset: preset,
                inputURLs: [item.url],
                conversionManager: conversionManager,
                conversionQueue: conversionQueue,
                destinationOverride: outputDir,
                defaultOutputLocation: defaultLoc,
                customOutputDirectory: customDir,
                collisionPolicyOverride: rule.collisionPolicy,
                filenameTemplateOverride: rule.filenameTemplate,
                source: .watchFolder,
                watchFolderRuleID: rule.id,
                watchFolderRuleName: rule.name
            )

            if let job = report.enqueuedJobs.first {
                trackedJobs[job.id] = (
                    ruleID: rule.id,
                    generation: item.generation,
                    recordID: item.recordID,
                    fileKey: item.fileKey,
                    sourceURL: item.url,
                    canonicalPath: canonical,
                    fingerprint: fingerprint,
                    attempt: item.attempt
                )
                transitionRecord(
                    id: item.recordID,
                    to: .queued,
                    fingerprint: fingerprint,
                    jobID: job.id,
                    reason: "Queued with preset '\(preset.name)'"
                )
            } else {
                inFlightFileKeys.remove(item.fileKey)
                let skipReason = report.skippedURLs.first?.reason ?? "File incompatible with preset '\(preset.name)'."
                transitionRecord(
                    id: item.recordID,
                    to: .ignored,
                    fingerprint: fingerprint,
                    reason: ErrorDetailsFormatter.sanitize(skipReason)
                )
            }
        }
    }

    // MARK: - Dependency & System Notifications

    private func observeDependencies() {
        conversionManager.$jobStatuses
            .sink { [weak self] statuses in
                self?.processJobStatusUpdates(statuses)
            }
            .store(in: &cancellables)

        presetManager.objectWillChange
            .sink { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.validateActivePresetsAfterChange()
                }
            }
            .store(in: &cancellables)

        pipelineManager.objectWillChange
            .sink { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.validateActivePresetsAfterChange()
                }
            }
            .store(in: &cancellables)

        let wsCenter = NSWorkspace.shared.notificationCenter
        let wakeToken = wsCenter.addObserver(
            forName: NSWorkspace.didWakeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.handleSystemWakeOrVolumeChange()
            }
        }
        let mountToken = wsCenter.addObserver(
            forName: NSWorkspace.didMountNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.handleSystemWakeOrVolumeChange()
            }
        }
        let unmountToken = wsCenter.addObserver(
            forName: NSWorkspace.didUnmountNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.handleSystemWakeOrVolumeChange()
            }
        }
        workspaceObservers = [wakeToken, mountToken, unmountToken]
    }

    private func processJobStatusUpdates(_ statuses: [UUID: ConversionJobStatus]) {
        for (jobID, meta) in trackedJobs {
            guard let status = statuses[jobID] else { continue }
            switch status {
            case .waiting:
                break
            case .converting:
                transitionRecord(id: meta.recordID, to: .processing)
            case .completed(let result):
                guard meta.generation == currentGeneration(for: meta.ruleID) else {
                    inFlightFileKeys.remove(meta.fileKey)
                    trackedJobs.removeValue(forKey: jobID)
                    continue
                }
                let allOutputs = result.allOutputURLs
                for outURL in allOutputs {
                    recordGeneratedOutputProvenance(outURL)
                }
                inFlightFileKeys.remove(meta.fileKey)
                trackedJobs.removeValue(forKey: jobID)

                store.update { snap in
                    var map = snap.processedFingerprintsByRule[meta.ruleID] ?? [:]
                    map[meta.canonicalPath] = meta.fingerprint
                    snap.processedFingerprintsByRule[meta.ruleID] = map
                    if let rIdx = snap.rules.firstIndex(where: { $0.id == meta.ruleID }) {
                        snap.rules[rIdx].lastExecutionAt = Date()
                    }
                }
                syncFromStore()
                let postActionSummary = applyPostActionIfNeeded(
                    ruleID: meta.ruleID,
                    sourceURL: meta.sourceURL,
                    fingerprint: meta.fingerprint,
                    verifiedOutputs: allOutputs
                )
                let baseReason = "Converted -> \(result.outputURL.lastPathComponent)"
                let fullReason = postActionSummary.map { "\(baseReason) · \($0)" } ?? baseReason
                transitionRecord(
                    id: meta.recordID,
                    to: .completed,
                    outputPaths: allOutputs.map(\.path),
                    reason: fullReason
                )

            case .failed(let error):
                inFlightFileKeys.remove(meta.fileKey)
                trackedJobs.removeValue(forKey: jobID)
                guard meta.generation == currentGeneration(for: meta.ruleID) else { continue }
                StructuredDiagnostics.record(
                    category: .watchFolder,
                    severity: StructuredDiagnostics.severity(for: error),
                    stage: "executeRuleJob",
                    operationID: jobID.uuidString,
                    message: error.userFacingMessage
                )
                transitionRecord(
                    id: meta.recordID,
                    to: .failed,
                    retryCount: meta.attempt,
                    reason: ErrorDetailsFormatter.sanitize(error.userFacingMessage)
                )
                if let rule = rules.first(where: { $0.id == meta.ruleID }),
                   StructuredDiagnostics.severity(for: error) == .internalError {
                    scheduleBoundedRetryIfEligible(
                        rule: rule,
                        generation: meta.generation,
                        sourceURL: meta.sourceURL,
                        fileKey: meta.fileKey,
                        recordID: meta.recordID,
                        currentAttempt: meta.attempt,
                        error: error
                    )
                }

            case .cancelled:
                inFlightFileKeys.remove(meta.fileKey)
                trackedJobs.removeValue(forKey: jobID)
                transitionRecord(
                    id: meta.recordID,
                    to: .failed,
                    reason: "Conversion was cancelled."
                )
            }
        }
    }

    func validateActivePresetsAfterChange() {
        let validIDs = Set(presetManager.presets.map(\.id))
        let validPipelineIDs = Set(availablePipelinesProvider().map(\.id))
        for rule in rules where rule.isEnabled {
            if let pid = rule.pipelineID {
                if !validPipelineIDs.contains(pid) {
                    pauseRuleOnMissingPreset(
                        ruleID: rule.id,
                        message: "Selected pipeline was deleted. Edit this Watch Folder to select another pipeline or preset."
                    )
                }
            } else if !validIDs.contains(rule.presetID) {
                pauseRuleOnMissingPreset(
                    ruleID: rule.id,
                    message: "Selected preset was deleted. Edit this Watch Folder to select another preset."
                )
            }
        }
    }

    func handleSystemWakeOrVolumeChange() {
        for rule in rules where rule.isEnabled {
            if !WatchFolderPathSafety.isExistingReadableDirectory(rule.inputDirectoryURL) {
                stopMonitorAndReleaseResources(for: rule.id)
                cancelPendingWork(for: rule.id)
                setRuleStatus(
                    ruleID: rule.id,
                    status: .error("Watched folder or external volume is currently unavailable."),
                    error: "Watched folder or external volume is currently unavailable."
                )
            } else if !rule.isPaused && !isGloballyPaused && monitors[rule.id] == nil {
                _ = startMonitoring(ruleID: rule.id)
            }
        }
    }

    // MARK: - Internal Helpers

    private func pauseRuleOnMissingPreset(ruleID: UUID, message: String) {
        stopMonitorAndReleaseResources(for: ruleID)
        cancelPendingWork(for: ruleID)
        store.update { snap in
            if let idx = snap.rules.firstIndex(where: { $0.id == ruleID }) {
                snap.rules[idx].isPaused = true
                snap.rules[idx].lastStatus = .error(message)
                snap.rules[idx].lastErrorMessage = message
                snap.rules[idx].modifiedAt = Date()
            }
        }
        syncFromStore()
    }

    private func handleMonitorError(_ message: String, for ruleID: UUID) {
        stopMonitorAndReleaseResources(for: ruleID)
        cancelPendingWork(for: ruleID)
        setRuleStatus(ruleID: ruleID, status: .error(message), error: message)
    }

    private func stopMonitorAndReleaseResources(for ruleID: UUID) {
        if let monitor = monitors.removeValue(forKey: ruleID) {
            monitor.stop()
        }
        if let scoped = securityScopedURLs.removeValue(forKey: ruleID) {
            for url in scoped {
                url.stopAccessingSecurityScopedResource()
            }
        }
    }

    private func cancelPendingWork(for ruleID: UUID) {
        let prefix = "\(ruleID.uuidString)|"
        if let rescanEntry = activeRescanTasks.removeValue(forKey: ruleID) {
            rescanEntry.task.cancel()
        }
        for (key, task) in stabilityTasks where key.hasPrefix(prefix) {
            task.cancel()
            stabilityTasks.removeValue(forKey: key)
        }
        for (key, entry) in activePipelineTasks where entry.ruleID == ruleID {
            entry.task.cancel()
            activePipelineTasks.removeValue(forKey: key)
        }
        for (key, entry) in scheduledRetryTasks where entry.ruleID == ruleID {
            entry.task.cancel()
            scheduledRetryTasks.removeValue(forKey: key)
        }
        for (jobID, meta) in trackedJobs where meta.ruleID == ruleID {
            conversionManager.cancel(jobId: jobID)
            trackedJobs.removeValue(forKey: jobID)
        }
        pendingStabilityQueue.removeAll { $0.ruleID == ruleID }
        inFlightFileKeys = inFlightFileKeys.filter { !$0.hasPrefix(prefix) }
    }

    private func scheduleBoundedRetryIfEligible(
        rule: WatchFolderRule,
        generation: UInt64,
        sourceURL: URL,
        fileKey: String,
        recordID: UUID,
        currentAttempt: Int,
        error: Error
    ) {
        guard !(error is CancellationError),
              currentAttempt < rule.maxAutoRetries,
              generation == currentGeneration(for: rule.id),
              rule.isEnabled,
              !rule.isPaused,
              !isGloballyPaused,
              FileManager.default.fileExists(atPath: sourceURL.path),
              scheduledRetryTasks[fileKey] == nil else {
            return
        }

        let nextAttempt = currentAttempt + 1
        let delaySeconds = max(0.05, rule.retryBackoffSeconds)
        let retryTask = Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                try await Task.sleep(nanoseconds: UInt64(delaySeconds * 1_000_000_000))
            } catch {
                self.scheduledRetryTasks.removeValue(forKey: fileKey)
                return
            }
            self.scheduledRetryTasks.removeValue(forKey: fileKey)
            guard !Task.isCancelled,
                  generation == self.currentGeneration(for: rule.id),
                  let liveRule = self.rules.first(where: { $0.id == rule.id }),
                  liveRule.isEnabled,
                  !liveRule.isPaused,
                  !self.isGloballyPaused,
                  FileManager.default.fileExists(atPath: sourceURL.path) else {
                return
            }
            self.enqueueDetectedFiles(
                [sourceURL],
                for: rule.id,
                forceReprocess: true,
                attempt: nextAttempt,
                existingRecordID: recordID
            )
        }
        scheduledRetryTasks[fileKey] = (ruleID: rule.id, generation: generation, task: retryTask)
    }

    private func computeExcludedCanonicalPrefixes(for rule: WatchFolderRule) -> [String] {
        var prefixes: [String] = []
        let (defaultLoc, customDir) = defaultOutputLocationProvider()
        let preset = presetManager.presets.first { $0.id == rule.presetID }
        let outDir = rule.outputDestination.resolvedDirectory(
            for: rule.inputDirectoryURL,
            preset: preset,
            defaultOutputLocation: defaultLoc,
            customAppOutputDirectory: customDir
        )
        let outCanonical = WatchFolderPathSafety.canonicalPath(for: outDir)
        let inCanonical = WatchFolderPathSafety.canonicalPath(for: rule.inputDirectoryURL)
        if outCanonical != inCanonical {
            prefixes.append(outCanonical)
        }

        // Exclude managed archive subfolder so post-action archival never triggers an infinite loop
        if let archiveDir = rule.postAction.resolvedArchiveDirectory(for: rule.inputDirectoryURL) {
            let archiveCanonical = WatchFolderPathSafety.canonicalPath(for: archiveDir)
            if archiveCanonical != inCanonical && !prefixes.contains(archiveCanonical) {
                prefixes.append(archiveCanonical)
            }
        }

        // Also exclude other enabled Watch Folder roots nested inside this rule to avoid duplicate work
        for other in rules where other.id != rule.id && other.isEnabled {
            let otherCanonical = WatchFolderPathSafety.canonicalPath(for: other.inputDirectoryURL)
            if otherCanonical != inCanonical && WatchFolderPathSafety.isPath(otherCanonical, equalToOrInside: inCanonical) {
                prefixes.append(otherCanonical)
            }
        }
        return prefixes
    }

    /// Executes the rule's configured source post-action ONLY AFTER verifying that the conversion
    /// completed and produced at least one non-empty output file on disk.
    /// NEVER deletes permanently (`removeItem`/`unlink`); only moves to an excluded archive subfolder or Trash.
    @discardableResult
    private func applyPostActionIfNeeded(
        ruleID: UUID,
        sourceURL: URL,
        fingerprint: WatchFolderFileFingerprint? = nil,
        verifiedOutputs: [URL]
    ) -> String? {
        guard let rule = rules.first(where: { $0.id == ruleID }) else { return nil }
        guard rule.postAction != .keepSource else { return nil }

        let canonicalKey = WatchFolderPathSafety.canonicalPath(for: sourceURL)
        let idempotencyKey: String
        if let fp = fingerprint {
            idempotencyKey = "\(ruleID.uuidString)|\(canonicalKey)|\(fp.fileSize)|\(fp.modificationTimeInterval)"
        } else {
            idempotencyKey = "\(ruleID.uuidString)|\(canonicalKey)"
        }
        if completedPostActionKeys.contains(idempotencyKey) {
            return String(localized: "Source post-action already completed")
        }

        let fm = FileManager.default
        // Strict verification: at least one output file MUST exist on disk with size > 0 before touching source
        let hasVerifiedNonEmptyOutput = verifiedOutputs.contains { outURL in
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: outURL.path, isDirectory: &isDir), !isDir.boolValue else {
                return false
            }
            let size = (try? fm.attributesOfItem(atPath: outURL.path)[.size] as? Int64) ?? 0
            return size > 0
        }
        guard hasVerifiedNonEmptyOutput else {
            return String(localized: "Source kept (output verification failed)")
        }

        // Never move/trash if source is missing or matches any generated output
        guard fm.fileExists(atPath: sourceURL.path) else { return nil }
        let sourceCanonical = WatchFolderPathSafety.canonicalPath(for: sourceURL)
        if verifiedOutputs.contains(where: { WatchFolderPathSafety.canonicalPath(for: $0) == sourceCanonical }) {
            return String(localized: "Source kept (matches output path)")
        }

        switch rule.postAction {
        case .keepSource:
            return nil

        case .moveToArchiveSubfolder:
            guard let archiveDir = rule.postAction.resolvedArchiveDirectory(for: rule.inputDirectoryURL) else {
                return nil
            }
            // Register archive subfolder exclusion BEFORE creating or moving any file into it
            let updatedPrefixes = computeExcludedCanonicalPrefixes(for: rule)
            monitors[ruleID]?.updateExcludedPrefixes(updatedPrefixes)

            do {
                try fm.createDirectory(at: archiveDir, withIntermediateDirectories: true)
                let baseName = sourceURL.deletingPathExtension().lastPathComponent
                let ext = sourceURL.pathExtension
                var destURL = archiveDir.appendingPathComponent(sourceURL.lastPathComponent)
                var counter = 1
                while fm.fileExists(atPath: destURL.path) {
                    let uniqueName = ext.isEmpty ? "\(baseName)_\(counter)" : "\(baseName)_\(counter).\(ext)"
                    destURL = archiveDir.appendingPathComponent(uniqueName)
                    counter += 1
                }
                try fm.moveItem(at: sourceURL, to: destURL)
                completedPostActionKeys.insert(idempotencyKey)
                return String(localized: "Archived to '\(archiveDir.lastPathComponent)'")
            } catch {
                logger.error("Failed to archive watch folder source: \(error.localizedDescription, privacy: .public)")
                return String(localized: "Source kept (archive failed)")
            }

        case .moveToTrash:
            do {
                if let trashSourceHandler {
                    try trashSourceHandler(sourceURL)
                } else {
                    try fm.trashItem(at: sourceURL, resultingItemURL: nil)
                }
                completedPostActionKeys.insert(idempotencyKey)
                return String(localized: "Source moved to Trash")
            } catch {
                logger.error("Failed to trash watch folder source: \(error.localizedDescription, privacy: .public)")
                return String(localized: "Source kept (move to Trash failed)")
            }
        }
    }

    private func recordGeneratedOutputProvenance(_ outputURL: URL) {
        let canonical = WatchFolderPathSafety.canonicalPath(for: outputURL)
        if !knownGeneratedOutputPaths.contains(canonical) {
            knownGeneratedOutputPaths.append(canonical)
            if knownGeneratedOutputPaths.count > Self.maxKnownOutputProvenance {
                knownGeneratedOutputPaths.removeFirst(knownGeneratedOutputPaths.count - Self.maxKnownOutputProvenance)
            }
        }
        if let fp = WatchFolderFileFingerprint.capture(for: outputURL),
           let resID = fp.resourceIdentifierBase64,
           !knownGeneratedResourceIDs.contains(resID) {
            knownGeneratedResourceIDs.append(resID)
            if knownGeneratedResourceIDs.count > Self.maxKnownOutputProvenance {
                knownGeneratedResourceIDs.removeFirst(knownGeneratedResourceIDs.count - Self.maxKnownOutputProvenance)
            }
        }
    }

    private func isKnownGeneratedOutput(canonicalPath: String, resourceID: String?) -> Bool {
        if knownGeneratedOutputPaths.contains(canonicalPath) {
            return true
        }
        if let resourceID, knownGeneratedResourceIDs.contains(resourceID) {
            return true
        }
        return false
    }

    private func setRuleStatus(ruleID: UUID, status: WatchFolderMonitoringStatus, error: String?) {
        store.update { snap in
            if let idx = snap.rules.firstIndex(where: { $0.id == ruleID }) {
                snap.rules[idx].lastStatus = status
                snap.rules[idx].lastErrorMessage = error
            }
        }
        syncFromStore()
    }

    @discardableResult
    private func upsertRecord(
        ruleID: UUID,
        url: URL,
        state: WatchFolderFileState,
        fingerprint: WatchFolderFileFingerprint?,
        reason: String?
    ) -> UUID {
        let stdPath = url.standardizedFileURL.path
        let newID = UUID()
        let record = WatchFolderFileRecord(
            id: newID,
            ruleID: ruleID,
            filePath: stdPath,
            fileName: url.lastPathComponent,
            state: state,
            fingerprint: fingerprint,
            reason: reason,
            updatedAt: Date()
        )
        store.update { snap in
            snap.recentRecords.insert(record, at: 0)
        }
        syncFromStore()
        return newID
    }

    private func transitionRecord(
        id: UUID,
        to nextState: WatchFolderFileState,
        fingerprint: WatchFolderFileFingerprint? = nil,
        jobID: UUID? = nil,
        outputPaths: [String]? = nil,
        retryCount: Int? = nil,
        reason: String? = nil
    ) {
        store.update { snap in
            guard let idx = snap.recentRecords.firstIndex(where: { $0.id == id }) else { return }
            let cur = snap.recentRecords[idx].state
            guard cur.canTransition(to: nextState) else { return }
            snap.recentRecords[idx].state = nextState
            if let fingerprint {
                snap.recentRecords[idx].fingerprint = fingerprint
            }
            if let jobID {
                snap.recentRecords[idx].jobID = jobID
            }
            if let outputPaths {
                snap.recentRecords[idx].outputPaths = outputPaths
            }
            if let retryCount {
                snap.recentRecords[idx].retryCount = retryCount
            }
            if let reason {
                snap.recentRecords[idx].reason = reason
            }
            snap.recentRecords[idx].updatedAt = Date()
        }
        syncFromStore()
    }

    private func syncFromStore() {
        rules = store.snapshot.rules
        records = store.snapshot.recentRecords
    }

    private static func fileKey(ruleID: UUID, canonicalPath: String) -> String {
        "\(ruleID.uuidString)|\(canonicalPath)"
    }
}
