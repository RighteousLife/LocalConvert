import AppKit
import SwiftUI
import UniformTypeIdentifiers
import os.log

// MARK: - Floating Drop Shelf Panel Controller

@MainActor
final class DropShelfPanelController: NSObject, ObservableObject, NSWindowDelegate {

    static let shared = DropShelfPanelController()

    private static let logger = Logger(subsystem: "com.localconvert.app", category: "DropShelf")
    private static let defaultPanelSize = NSSize(width: 272, height: 384)
    private static let screenRightMargin: CGFloat = 18

    @Published private(set) var isVisible: Bool = false
    @Published private(set) var statusMessage: String? = nil
    @Published private(set) var isRunningTask: Bool = false
    @Published private(set) var recentCompletedOutputs: [URL] = []

    var allowLivePanelInTests: Bool = false

    private var panel: NSPanel?
    private weak var appState: AppState?
    private var statusResetTask: Task<Void, Never>?
    private var appearanceTask: Task<Void, Never>?
    private var activePipelineTask: Task<Void, Never>?
    private let fileDetector = FileDetector()

    private override init() {
        super.init()
    }

    deinit {
        statusResetTask?.cancel()
        appearanceTask?.cancel()
        activePipelineTask?.cancel()
    }

    // MARK: - Visibility Lifecycle

    func syncVisibility(enabled: Bool, appState: AppState) {
        self.appState = appState
        if enabled {
            show(appState: appState)
        } else {
            hide()
        }
    }

    func show(appState: AppState) {
        let appStateChanged = self.appState !== appState
        self.appState = appState
        isVisible = true

        guard shouldCreateLivePanel else { return }

        let targetPanel = ensurePanel(appState: appState, forceRefreshContent: appStateChanged)
        targetPanel.orderFront(nil)
    }

    func hide() {
        isVisible = false
        panel?.orderOut(nil)
    }

    func toggle(appState: AppState) {
        if isVisible {
            hide()
        } else {
            show(appState: appState)
        }
    }

    // MARK: - NSWindowDelegate

    func windowWillClose(_ notification: Notification) {
        isVisible = false
        if AppSettings.shared.dropShelfEnabled {
            AppSettings.shared.dropShelfEnabled = false
        }
    }

    // MARK: - Drop & Click Slot Actions

    func handleConvertDrop(urls: [URL], appState overrideAppState: AppState? = nil) {
        guard let targetState = overrideAppState ?? appState else { return }
        guard !urls.isEmpty else { return }

        let validation = MenuBarDropSession.validateDroppedURLs(urls, fileDetector: fileDetector)
        let acceptedCount = validation.validURLs.count

        targetState.handleDroppedURLs(urls)
        targetState.selectedTab = .convert
        _ = AppLifecycleManager.shared.restoreOrActivateMainWindow(selectTab: .convert, appState: targetState)

        if acceptedCount > 0 {
            let msg = acceptedCount == 1
                ? String(localized: "Added 1 file to Convert Queue")
                : String(localized: "Added \(acceptedCount) files to Convert Queue")
            setStatus(msg)
        } else if let reason = validation.rejectedEntries.first?.reason {
            setStatus(reason)
        }
    }

    func handlePresetDrop(urls: [URL], preset: SavedPreset, appState overrideAppState: AppState? = nil) {
        guard let targetState = overrideAppState ?? appState else { return }
        guard !urls.isEmpty else { return }

        let validation = MenuBarDropSession.validateDroppedURLs(urls, fileDetector: fileDetector)
        guard !validation.validURLs.isEmpty else {
            let reason = validation.rejectedEntries.first?.reason
                ?? String(localized: "No supported files were dropped.")
            setStatus(reason)
            targetState.showError(title: String(localized: "Drop Rejected"), message: reason)
            return
        }

        let report = PresetExecutor().execute(
            preset: preset,
            inputURLs: validation.validURLs,
            conversionManager: targetState.conversionManager,
            conversionQueue: targetState.conversionQueue,
            destinationOverride: nil,
            defaultOutputLocation: targetState.outputLocation,
            customOutputDirectory: targetState.customOutputDirectory,
            source: .manual,
            fileDetector: fileDetector
        )

        if report.enqueuedJobs.isEmpty {
            let message = String(localized: "No dropped files are compatible with \"\(preset.name)\".")
            setStatus(message)
            targetState.dropFeedbackText = message
        } else {
            let count = report.successEnqueuedCount
            let message = count == 1
                ? String(localized: "Running \"\(preset.name)\" on 1 file")
                : String(localized: "Running \"\(preset.name)\" on \(count) files")
            setStatus(message)
            targetState.dropFeedbackText = message
            AccessibilityAnnouncer.announce(message)
        }
    }

    @discardableResult
    func handlePipelineDrop(
        urls: [URL],
        pipeline: AutomationPipeline,
        appState overrideAppState: AppState? = nil
    ) -> Task<Void, Never>? {
        guard let targetState = overrideAppState ?? appState else { return nil }
        guard !urls.isEmpty else { return nil }

        guard !isRunningTask else {
            setStatus(String(localized: "Another pipeline task is already running."))
            return nil
        }

        let validation = MenuBarDropSession.validateDroppedURLs(urls, fileDetector: fileDetector)
        guard !validation.validURLs.isEmpty else {
            let reason = validation.rejectedEntries.first?.reason
                ?? String(localized: "No supported files were dropped.")
            setStatus(reason)
            targetState.showError(title: String(localized: "Drop Rejected"), message: reason)
            return nil
        }

        let compatibleFiles: [DroppedFile] = validation.validURLs.compactMap { url in
            let dropped = DroppedFile(
                url: url,
                detectionResult: fileDetector.detect(url: url),
                options: AppSettings.shared.defaultConversionOptions
            )
            return SmartSuggestionEngine.isPipeline(pipeline, compatibleWith: dropped) ? dropped : nil
        }

        guard !compatibleFiles.isEmpty else {
            let message = String(localized: "No dropped files are compatible with \"\(pipeline.name)\".")
            setStatus(message)
            targetState.dropFeedbackText = message
            return nil
        }

        let interactive = targetState.resolveInteractiveOutputDirectoryIfNeeded()
        if interactive.cancelled { return nil }

        var targets: [(file: DroppedFile, outputDir: URL)] = []
        var unwritableDirs: [String] = []
        for file in compatibleFiles {
            let outDir = interactive.directory ?? OutputManager.resolveOutputDirectory(
                for: file.url,
                preference: targetState.outputLocation,
                customDirectory: targetState.customOutputDirectory
            )
            if OutputManager.isOutputDirectoryValid(outDir) {
                targets.append((file, outDir))
            } else {
                unwritableDirs.append("\(file.url.lastPathComponent) → \(outDir.path)")
            }
        }

        if !unwritableDirs.isEmpty && targets.isEmpty {
            targetState.showError(
                message: String(localized: "The destination folder is inaccessible or unwritable."),
                details: unwritableDirs.joined(separator: "\n")
            )
            return nil
        }

        guard !targets.isEmpty else { return nil }

        let snapshotTargets = targets
        let targetCount = snapshotTargets.count

        statusResetTask?.cancel()
        isRunningTask = true
        let initialStatus = targetCount == 1
            ? String(localized: "Running \"\(pipeline.name)\" on \(snapshotTargets[0].file.url.lastPathComponent)...")
            : String(localized: "Running \"\(pipeline.name)\" on \(targetCount) files...")
        statusMessage = initialStatus
        targetState.dropFeedbackText = initialStatus

        let task = Task { @MainActor [weak self, weak targetState] in
            guard let controller = self else { return }
            var outputs: [URL] = []
            var firstError: Error? = nil

            for (idx, item) in snapshotTargets.enumerated() {
                if Task.isCancelled { break }
                do {
                    let result = try await PipelineRunner.run(
                        pipeline: pipeline,
                        inputURL: item.file.url,
                        outputDirectory: item.outputDir,
                        collisionPolicy: .createUnique
                    ) { [weak controller] _, stepMessage in
                        Task { @MainActor [weak controller] in
                            guard let controller else { return }
                            controller.statusMessage = targetCount > 1
                                ? "(\(idx + 1)/\(targetCount)) \(stepMessage)"
                                : stepMessage
                        }
                    }
                    outputs.append(result.outputURL)

                    if let state = targetState, AppSettings.shared.saveConversionHistory {
                        let inFmt = item.file.detectedFormat?.displayName ?? item.file.url.pathExtension.uppercased()
                        let outSize = (try? FileManager.default.attributesOfItem(atPath: result.outputURL.path)[.size] as? Int64)
                        state.historyManager.addEntry(
                            ConversionHistoryItem(
                                inputFilename: item.file.url.lastPathComponent,
                                inputFormatName: inFmt,
                                outputFilename: result.outputURL.lastPathComponent,
                                outputFormatName: result.outputFormat.displayName,
                                status: .completed,
                                inputSizeBytes: item.file.fileSize,
                                outputSizeBytes: outSize,
                                presetName: pipeline.name,
                                outputURLPath: result.outputURL.path,
                                inputURLPath: item.file.url.path,
                                duration: result.duration,
                                source: .manual
                            )
                        )
                    }
                } catch {
                    if firstError == nil {
                        firstError = error
                    }
                    break
                }
            }

            controller.isRunningTask = false
            controller.activePipelineTask = nil

            if let firstError {
                if let convErr = firstError as? ConversionError {
                    if case .cancelled = convErr {
                        let cancelledMsg = String(localized: "Pipeline cancelled")
                        controller.setStatus(cancelledMsg)
                        targetState?.dropFeedbackText = cancelledMsg
                        return
                    }
                    controller.setStatus(convErr.userFacingMessage)
                    targetState?.showError(
                        title: ErrorDetailsFormatter.title(for: convErr),
                        message: convErr.userFacingMessage,
                        suggestion: ErrorDetailsFormatter.suggestedAction(for: convErr),
                        details: convErr.technicalDetails
                    )
                } else {
                    controller.setStatus(firstError.localizedDescription)
                    targetState?.showError(message: firstError.localizedDescription)
                }
            } else if !outputs.isEmpty {
                for url in outputs {
                    controller.recordCompletedOutput(url)
                }
                let doneMsg = outputs.count == 1
                    ? String(localized: "Pipeline saved: \(outputs[0].lastPathComponent)")
                    : String(localized: "Pipeline saved \(outputs.count) files")
                controller.setStatus(doneMsg)
                targetState?.dropFeedbackText = doneMsg
                AccessibilityAnnouncer.announce(doneMsg)
            }
        }

        activePipelineTask = task
        return task
    }

    // MARK: - Panel Construction & Helpers

    private var shouldCreateLivePanel: Bool {
        let isTesting = NSClassFromString("XCTestCase") != nil
            || ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
        return !isTesting || allowLivePanelInTests
    }

    private func ensurePanel(appState: AppState, forceRefreshContent: Bool) -> NSPanel {
        if let existing = panel {
            if forceRefreshContent || existing.contentView == nil {
                existing.contentView = makeHostingView(appState: appState)
            }
            return existing
        }

        let initialRect = Self.initialContentRect()
        let floatingPanel = NSPanel(
            contentRect: initialRect,
            styleMask: [.nonactivatingPanel, .titled, .closable, .utilityWindow, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        floatingPanel.level = .floating
        floatingPanel.isFloatingPanel = true
        floatingPanel.hidesOnDeactivate = false
        floatingPanel.isReleasedWhenClosed = false
        floatingPanel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        floatingPanel.title = String(localized: "Drop Shelf")
        floatingPanel.titleVisibility = .hidden
        floatingPanel.titlebarAppearsTransparent = true
        floatingPanel.isMovableByWindowBackground = true
        floatingPanel.backgroundColor = .clear
        floatingPanel.isOpaque = false
        floatingPanel.standardWindowButton(.closeButton)?.isHidden = true
        floatingPanel.standardWindowButton(.miniaturizeButton)?.isHidden = true
        floatingPanel.standardWindowButton(.zoomButton)?.isHidden = true
        floatingPanel.minSize = NSSize(width: 240, height: 240)
        floatingPanel.appearance = PinnedImageWindowController.panelAppearance(for: AppSettings.shared.appearanceMode)
        floatingPanel.delegate = self
        floatingPanel.contentView = makeHostingView(appState: appState)

        self.panel = floatingPanel
        startObservingAppearanceChanges()
        Self.logger.debug("Created floating Drop Shelf panel")
        return floatingPanel
    }

    private func makeHostingView(appState: AppState) -> NSHostingView<AnyView> {
        let root = DropShelfView(controller: self, appState: appState)
            .appPreferredColorScheme()
        return NSHostingView(rootView: AnyView(root))
    }

    private func startObservingAppearanceChanges() {
        appearanceTask?.cancel()
        appearanceTask = Task { @MainActor [weak self] in
            for await _ in NotificationCenter.default.notifications(named: UserDefaults.didChangeNotification) {
                guard !Task.isCancelled, let self, let panel = self.panel else { break }
                let targetAppearance = PinnedImageWindowController.panelAppearance(for: AppSettings.shared.appearanceMode)
                if panel.appearance?.name != targetAppearance?.name {
                    panel.appearance = targetAppearance
                }
            }
        }
    }

    func recordCompletedOutput(_ url: URL) {
        let std = url.standardizedFileURL
        recentCompletedOutputs.removeAll { $0.standardizedFileURL == std }
        recentCompletedOutputs.insert(std, at: 0)
        if recentCompletedOutputs.count > 5 {
            recentCompletedOutputs = Array(recentCompletedOutputs.prefix(5))
        }
    }

    private func setStatus(_ message: String) {
        statusMessage = message
        statusResetTask?.cancel()
        statusResetTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 4_000_000_000)
            guard !Task.isCancelled, let self, !self.isRunningTask else { return }
            if self.statusMessage == message {
                self.statusMessage = nil
            }
        }
    }

    private static func initialContentRect() -> NSRect {
        let size = defaultPanelSize
        if let screenFrame = NSScreen.main?.visibleFrame {
            let x = max(screenFrame.minX + 12, screenFrame.maxX - size.width - screenRightMargin)
            let y = max(screenFrame.minY + 12, screenFrame.midY - size.height / 2.0)
            return NSRect(x: x, y: y, width: size.width, height: size.height)
        }
        return NSRect(x: 960, y: 260, width: size.width, height: size.height)
    }
}

// MARK: - Drop Shelf SwiftUI View

struct DropShelfView: View {
    @ObservedObject var controller: DropShelfPanelController
    @ObservedObject var appState: AppState
    @ObservedObject private var presetManager = PresetManager.shared
    @ObservedObject private var pipelineManager = PipelineManager.shared
    @ObservedObject private var historyManager = HistoryManager.shared

    private var pinnedPresets: [SavedPreset] {
        presetManager.presets.filter(\.isPinnedForQuickActions)
    }

    private var pinnedPipelines: [AutomationPipeline] {
        pipelineManager.pipelines.filter(\.isPinnedForQuickActions)
    }

    private var draggableRecentOutputs: [URL] {
        var seen = Set<String>()
        var urls: [URL] = []
        let candidates = controller.recentCompletedOutputs
            + historyManager.items.compactMap { $0.status == .completed ? $0.outputURL : nil }
        for url in candidates {
            let std = url.standardizedFileURL
            guard seen.insert(std.path).inserted,
                  FileManager.default.fileExists(atPath: std.path) else {
                continue
            }
            urls.append(std)
            if urls.count >= 3 { break }
        }
        return urls
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            headerView

            AppDivider()

            if controller.isRunningTask || controller.statusMessage != nil {
                statusBarView
                AppDivider()
            }

            ScrollView {
                VStack(alignment: .leading, spacing: AppTheme.Spacing.sm) {
                    DropShelfSlotCard(
                        title: String(localized: "Convert Queue"),
                        subtitle: String(localized: "Drop files to add & open Convert"),
                        systemImage: "arrow.down.doc.fill",
                        badgeText: nil,
                        accessibilityIdentifier: "dropShelf.slot.convert",
                        onURLsReceived: { urls in
                            controller.handleConvertDrop(urls: urls, appState: appState)
                        }
                    )

                    if !pinnedPresets.isEmpty {
                        AppSidebarSectionHeader(title: "Pinned Presets")
                            .padding(.top, AppTheme.Spacing.xs)

                        ForEach(pinnedPresets) { preset in
                            DropShelfSlotCard(
                                title: preset.name,
                                subtitle: String(localized: "Drop to convert immediately"),
                                systemImage: "bolt.fill",
                                badgeText: "→ \(preset.targetFormat.displayName)",
                                accessibilityIdentifier: "dropShelf.slot.preset.\(preset.id.uuidString)",
                                onURLsReceived: { urls in
                                    controller.handlePresetDrop(urls: urls, preset: preset, appState: appState)
                                }
                            )
                        }
                    }

                    if !pinnedPipelines.isEmpty {
                        AppSidebarSectionHeader(title: "Pinned Pipelines")
                            .padding(.top, AppTheme.Spacing.xs)

                        ForEach(pinnedPipelines) { pipeline in
                            let stepCount = pipeline.enabledSteps.count
                            DropShelfSlotCard(
                                title: pipeline.name,
                                subtitle: pipeline.stepSummaryText.isEmpty
                                    ? String(localized: "Drop to run workflow")
                                    : pipeline.stepSummaryText,
                                systemImage: "flowchart.fill",
                                badgeText: stepCount == 1
                                    ? String(localized: "1 step")
                                    : String(localized: "\(stepCount) steps"),
                                accessibilityIdentifier: "dropShelf.slot.pipeline.\(pipeline.id.uuidString)",
                                onURLsReceived: { urls in
                                    controller.handlePipelineDrop(urls: urls, pipeline: pipeline, appState: appState)
                                }
                            )
                        }
                    }

                    if !draggableRecentOutputs.isEmpty {
                        AppSidebarSectionHeader(title: "Recent Outputs")
                            .padding(.top, AppTheme.Spacing.xs)

                        ForEach(draggableRecentOutputs, id: \.path) { outputURL in
                            HStack(spacing: AppTheme.Spacing.xs) {
                                Button {
                                    NSWorkspace.shared.activateFileViewerSelecting([outputURL])
                                } label: {
                                    HStack(spacing: AppTheme.Spacing.xs + 2) {
                                        Image(systemName: "doc.fill")
                                            .font(AppTheme.Typography.caption)
                                            .foregroundStyle(AppTheme.Colors.success)
                                        Text(outputURL.lastPathComponent)
                                            .font(AppTheme.Typography.caption)
                                            .foregroundStyle(.primary)
                                            .lineLimit(1)
                                            .truncationMode(.middle)
                                        Spacer(minLength: 0)
                                        Image(systemName: "arrow.up.right.square")
                                            .font(.system(size: 10))
                                            .foregroundStyle(.secondary)
                                    }
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .help(String(localized: "Drag out or click to reveal \(outputURL.lastPathComponent) in Finder"))

                                CopyOutputButton(
                                    url: outputURL,
                                    compact: true,
                                    accessibilityID: "dropShelf.copyOutput.\(outputURL.lastPathComponent)"
                                ) {
                                    appState.dropFeedbackText = String(localized: "Copied \"\(outputURL.lastPathComponent)\" to clipboard")
                                }
                            }
                            .padding(.horizontal, AppTheme.Spacing.sm)
                            .padding(.vertical, AppTheme.Spacing.xs + 2)
                            .background(AppTheme.Colors.cardBackground.opacity(0.75))
                            .clipShape(RoundedRectangle(cornerRadius: AppTheme.Radius.sm))
                            .overlay(
                                RoundedRectangle(cornerRadius: AppTheme.Radius.sm)
                                    .strokeBorder(AppTheme.Colors.cardBorder, lineWidth: 1)
                            )
                            .draggableOutputFile(outputURL)
                            .accessibilityIdentifier("dropShelf.recentOutput.\(outputURL.lastPathComponent)")
                        }
                    }

                    if pinnedPresets.isEmpty && pinnedPipelines.isEmpty {
                        Text("Pin presets or pipelines in Presets to show quick drop slots here.")
                            .font(AppTheme.Typography.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(.horizontal, AppTheme.Spacing.xs)
                            .padding(.top, AppTheme.Spacing.xs)
                            .accessibilityIdentifier("dropShelf.emptyPinsHint")
                    }
                }
                .padding(AppTheme.Spacing.md)
            }
        }
        .frame(minWidth: 240, minHeight: 240)
        .background(.regularMaterial)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("dropShelf.root")
    }

    private var headerView: some View {
        HStack(spacing: AppTheme.Spacing.sm) {
            ZStack {
                RoundedRectangle(cornerRadius: AppTheme.Radius.sm)
                    .fill(AppTheme.Colors.accentTint)
                    .frame(width: 24, height: 24)

                Image(systemName: "tray.and.arrow.down.fill")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(AppTheme.Colors.accent)
            }
            .accessibilityHidden(true)

            Text("Drop Shelf")
                .font(AppTheme.Typography.sectionTitle)
                .lineLimit(1)

            Spacer(minLength: AppTheme.Spacing.xs)

            if controller.isRunningTask {
                ProgressView()
                    .controlSize(.small)
                    .accessibilityLabel("Running drop shelf task")
            }

            Button {
                AppSettings.shared.dropShelfEnabled = false
                controller.hide()
            } label: {
                Image(systemName: "xmark.circle.fill")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.borderless)
            .help("Hide Drop Shelf")
            .accessibilityLabel("Close Drop Shelf")
            .accessibilityIdentifier("dropShelf.close")
        }
        .padding(.horizontal, AppTheme.Spacing.md)
        .padding(.vertical, AppTheme.Spacing.sm + 2)
    }

    private var statusBarView: some View {
        HStack(spacing: AppTheme.Spacing.xs + 2) {
            if controller.isRunningTask {
                Image(systemName: "gearshape.2.fill")
                    .font(.caption)
                    .foregroundStyle(AppTheme.Colors.accent)
            } else {
                Image(systemName: "checkmark.circle.fill")
                    .font(.caption)
                    .foregroundStyle(AppTheme.Colors.success)
            }

            Text(controller.statusMessage ?? String(localized: "Working..."))
                .font(AppTheme.Typography.caption)
                .foregroundStyle(.primary)
                .lineLimit(2)
                .truncationMode(.tail)

            Spacer(minLength: 0)
        }
        .padding(.horizontal, AppTheme.Spacing.md)
        .padding(.vertical, AppTheme.Spacing.xs + 2)
        .background(AppTheme.Colors.subtleSurface.opacity(0.65))
        .accessibilityIdentifier("dropShelf.status")
    }
}

// MARK: - Drop Shelf Slot Card

private struct DropShelfSlotCard: View {
    let title: String
    let subtitle: String
    let systemImage: String
    let badgeText: String?
    let accessibilityIdentifier: String
    let onURLsReceived: ([URL]) -> Void

    @State private var isTargeted: Bool = false
    @State private var isHovered: Bool = false

    var body: some View {
        Button {
            chooseFilesWithPanel()
        } label: {
            HStack(alignment: .center, spacing: AppTheme.Spacing.sm) {
                ZStack {
                    RoundedRectangle(cornerRadius: AppTheme.Radius.sm)
                        .fill(isTargeted ? AppTheme.Colors.accent.opacity(0.2) : AppTheme.Colors.accentTint)
                        .frame(width: 28, height: 28)

                    Image(systemName: systemImage)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(AppTheme.Colors.accent)
                }
                .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: AppTheme.Spacing.xs) {
                        Text(title)
                            .font(AppTheme.Typography.cardTitle)
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                            .truncationMode(.tail)

                        Spacer(minLength: 0)

                        if let badgeText, !badgeText.isEmpty {
                            AppStatusBadge(text: badgeText, tint: AppTheme.Colors.accent, style: .rounded)
                        }
                    }

                    Text(isTargeted ? String(localized: "Release to run") : subtitle)
                        .font(AppTheme.Typography.caption)
                        .foregroundStyle(isTargeted ? AppTheme.Colors.accent : .secondary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
            }
            .padding(AppTheme.Spacing.sm + 2)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(slotBackground)
            .clipShape(RoundedRectangle(cornerRadius: AppTheme.Radius.md))
            .overlay(
                RoundedRectangle(cornerRadius: AppTheme.Radius.md)
                    .strokeBorder(
                        isTargeted
                            ? AppTheme.Colors.accent
                            : (isHovered ? AppTheme.Colors.accent.opacity(0.45) : AppTheme.Colors.cardBorder),
                        style: isTargeted
                            ? StrokeStyle(lineWidth: 1.5, dash: [5, 3])
                            : StrokeStyle(lineWidth: 1)
                    )
            )
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .onDrop(of: [.fileURL], isTargeted: $isTargeted) { providers in
            handleDrop(providers: providers)
            return true
        }
        .help("Drop files here or click to choose files")
        .accessibilityLabel(title)
        .accessibilityHint("Drop files onto this slot or click to pick files")
        .accessibilityIdentifier(accessibilityIdentifier)
    }

    private var slotBackground: Color {
        if isTargeted {
            return AppTheme.Colors.accentTint
        }
        if isHovered {
            return AppTheme.Colors.accentTint.opacity(0.45)
        }
        return AppTheme.Colors.cardBackground.opacity(0.75)
    }

    private func chooseFilesWithPanel() {
        NSApp.activate(ignoringOtherApps: true)
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        if panel.runModal() == .OK, !panel.urls.isEmpty {
            onURLsReceived(panel.urls)
        }
    }

    private func handleDrop(providers: [NSItemProvider]) {
        Task { @MainActor in
            var droppedURLs: [URL] = []
            for provider in providers where provider.canLoadObject(ofClass: NSURL.self) {
                if let url = await loadFileURL(from: provider) {
                    droppedURLs.append(url)
                }
            }
            if !droppedURLs.isEmpty {
                onURLsReceived(droppedURLs)
            }
        }
    }

    private func loadFileURL(from provider: NSItemProvider) async -> URL? {
        await withCheckedContinuation { continuation in
            _ = provider.loadObject(ofClass: NSURL.self) { object, _ in
                guard let nsURL = object as? NSURL else {
                    continuation.resume(returning: nil)
                    return
                }
                let resolved = nsURL.isFileReferenceURL() ? (nsURL.filePathURL ?? (nsURL as URL)) : (nsURL as URL)
                continuation.resume(returning: resolved)
            }
        }
    }
}
