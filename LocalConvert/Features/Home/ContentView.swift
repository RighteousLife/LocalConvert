import SwiftUI
import UniformTypeIdentifiers

struct ContentView: View {
    static let primaryToolbarIdentifiers: [String] = ["toolbar.undo", "toolbar.redo"]

    @EnvironmentObject var appState: AppState
    @AppStorage("settings.appearanceMode", store: AppStoragePaths.userDefaults) private var appearanceModeRaw: String = AppearanceMode.system.rawValue
    @ObservedObject private var systemAppearance = SystemAppearanceMonitor.shared
    @ObservedObject var undoCoordinator: UndoRedoCoordinator
    @ObservedObject var undoMenu: UndoMenuController
    @ObservedObject var commandPalette: CommandPaletteController
    @ObservedObject var shortcutsController: KeyboardShortcutsSheetController
    @ObservedObject var quickQRController: QuickQRGeneratorController
    @ObservedObject var duplicateFinderController: DuplicateFinderSheetController
    @ObservedObject var folderAnalyzerController: FolderSpaceAnalyzerSheetController
    @ObservedObject var reduceFileSizeController: ReduceFileSizeSheetController
    @ObservedObject var textAndArchiveController: TextAndArchiveUtilityController
    let metadataManager: MetadataManager

    init(
        undoCoordinator: UndoRedoCoordinator = .shared,
        undoMenu: UndoMenuController = .shared,
        commandPalette: CommandPaletteController = .shared,
        shortcutsController: KeyboardShortcutsSheetController = .shared,
        quickQRController: QuickQRGeneratorController = .shared,
        duplicateFinderController: DuplicateFinderSheetController = .shared,
        folderAnalyzerController: FolderSpaceAnalyzerSheetController = .shared,
        reduceFileSizeController: ReduceFileSizeSheetController = .shared,
        textAndArchiveController: TextAndArchiveUtilityController = .shared,
        metadataManager: MetadataManager = .shared
    ) {
        self.undoCoordinator = undoCoordinator
        self.undoMenu = undoMenu
        self.commandPalette = commandPalette
        self.shortcutsController = shortcutsController
        self.quickQRController = quickQRController
        self.duplicateFinderController = duplicateFinderController
        self.folderAnalyzerController = folderAnalyzerController
        self.reduceFileSizeController = reduceFileSizeController
        self.textAndArchiveController = textAndArchiveController
        self.metadataManager = metadataManager
    }

    private var preferredColorScheme: ColorScheme {
        (AppearanceMode(rawValue: appearanceModeRaw) ?? .system)
            .resolvedColorScheme(system: systemAppearance.colorScheme)
    }
    
    private var shouldShowGlobalFeedbackToast: Bool {
        guard let feedback = appState.dropFeedbackText, !feedback.isEmpty else { return false }
        // DropZoneView already displays feedback inline when active on the empty Convert screen.
        return !(appState.selectedTab == .convert && appState.droppedFiles.isEmpty)
    }

    var body: some View {
        NavigationSplitView {
            SidebarView(
                initialTab: appState.selectedTab,
                undoCoordinator: undoCoordinator,
                preferredColorScheme: preferredColorScheme,
                reduceFileSizeController: reduceFileSizeController,
                folderAnalyzerController: folderAnalyzerController,
                duplicateFinderController: duplicateFinderController,
                textAndArchiveController: textAndArchiveController,
                quickQRController: quickQRController,
                shortcutsController: shortcutsController
            )
        } detail: {
            VStack(spacing: 0) {
                RestoredQueueBannerView(conversionManager: appState.conversionManager)
                detailView
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .overlay(alignment: .bottom) {
                if shouldShowGlobalFeedbackToast, let feedback = appState.dropFeedbackText {
                    globalFeedbackToast(feedback)
                }
            }
            .task(id: appState.dropFeedbackText) {
                guard let current = appState.dropFeedbackText,
                      !current.isEmpty,
                      !current.hasSuffix("...") else {
                    return
                }
                try? await Task.sleep(for: .seconds(4))
                if !Task.isCancelled && appState.dropFeedbackText == current {
                    appState.dropFeedbackText = nil
                }
            }
            .appWorkspaceSurface()
        }
        .appOpaqueWindowChrome(preferredColorScheme: preferredColorScheme)
        .navigationTitle(appState.selectedTab.localizedTitle)
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                Button {
                    undoMenu.performUndo()
                } label: {
                    Label(undoMenu.undoTitle, systemImage: "arrow.uturn.backward")
                }
                .disabled(!undoMenu.canUndo)
                .help(undoMenu.canUndo ? "\(undoMenu.undoTitle) (⌘Z)" : String(localized: "Nothing to Undo (⌘Z)"))
                .accessibilityLabel(undoMenu.undoTitle)
                .accessibilityHint("Reverses the most recent operation in the active editing context")
                .accessibilityIdentifier("toolbar.undo")

                Button {
                    undoMenu.performRedo()
                } label: {
                    Label(undoMenu.redoTitle, systemImage: "arrow.uturn.forward")
                }
                .disabled(!undoMenu.canRedo)
                .help(undoMenu.canRedo ? "\(undoMenu.redoTitle) (⇧⌘Z)" : String(localized: "Nothing to Redo (⇧⌘Z)"))
                .accessibilityLabel(undoMenu.redoTitle)
                .accessibilityHint("Reapplies the most recently undone operation")
                .accessibilityIdentifier("toolbar.redo")
            }
        }
        .alert(appState.errorTitle, isPresented: $appState.showError) {
            Button("OK") {}
                .accessibilityIdentifier("error.alert.ok")
        } message: {
            let parts = [
                appState.errorMessage,
                appState.errorSuggestion,
                appState.errorDetails
            ].compactMap { $0 }.filter { !$0.isEmpty }
            Text(parts.joined(separator: "\n\n"))
        }
        .overlay {
            if commandPalette.isPresented {
                CommandPaletteView(controller: commandPalette)
            }
        }
        .sheet(isPresented: $appState.isMediaViewerPresented) {
            MediaViewerSheetView()
                .environmentObject(appState)
                .preferredColorScheme(preferredColorScheme)
        }
        .sheet(isPresented: $shortcutsController.isPresented) {
            KeyboardShortcutsSheetView(controller: shortcutsController)
                .preferredColorScheme(preferredColorScheme)
        }
        .sheet(isPresented: $quickQRController.isPresented) {
            QuickQRGeneratorSheetView(controller: quickQRController)
                .preferredColorScheme(preferredColorScheme)
        }
        .sheet(isPresented: $duplicateFinderController.isPresented) {
            DuplicateFinderSheetView(controller: duplicateFinderController)
                .preferredColorScheme(preferredColorScheme)
        }
        .sheet(isPresented: $folderAnalyzerController.isPresented) {
            FolderSpaceAnalyzerSheetView(controller: folderAnalyzerController)
                .preferredColorScheme(preferredColorScheme)
        }
        .sheet(isPresented: $reduceFileSizeController.isPresented) {
            ReduceFileSizeSheetView(controller: reduceFileSizeController)
                .environmentObject(appState)
                .preferredColorScheme(preferredColorScheme)
        }
        .sheet(isPresented: $textAndArchiveController.isPresented) {
            TextAndArchiveUtilitySheetView(controller: textAndArchiveController)
                .preferredColorScheme(preferredColorScheme)
        }
    }

    @ViewBuilder
    private func globalFeedbackToast(_ feedback: String) -> some View {
        HStack(spacing: AppTheme.Spacing.sm) {
            if feedback.hasSuffix("...") {
                ProgressView()
                    .controlSize(.mini)
            } else {
                Image(systemName: "checkmark.circle.fill")
                    .foregroundStyle(AppTheme.Colors.success)
                    .font(AppTheme.Typography.caption)
            }

            Text(feedback)
                .font(AppTheme.Typography.caption)
                .foregroundStyle(.primary)
                .lineLimit(2)
                .truncationMode(.tail)

            Button {
                appState.dropFeedbackText = nil
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Dismiss notification")
            .accessibilityIdentifier("content.feedbackToast.dismiss")
        }
        .padding(.horizontal, AppTheme.Spacing.md)
        .padding(.vertical, AppTheme.Spacing.xs + 2)
        .background(AppTheme.Colors.cardBackground, in: Capsule())
        .overlay(
            Capsule()
                .strokeBorder(AppTheme.Colors.cardBorder, lineWidth: 1)
        )
        .shadow(color: Color.black.opacity(0.14), radius: 8, y: 3)
        .frame(maxWidth: 520)
        .padding(.horizontal, AppTheme.Spacing.lg)
        .padding(.bottom, AppTheme.Spacing.md)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("content.feedbackToast")
    }
    
    @ViewBuilder
    private var detailView: some View {
        switch appState.selectedTab {
        case .convert:
            if appState.droppedFiles.isEmpty {
                DropZoneView()
            } else {
                FileListView()
            }
        case .jobs:
            JobsCenterView()
        case .pdfToolbox:
            PDFToolboxView()
        case .audioToolbox, .audioWorkspace:
            AudioWorkspaceRootView(
                coordinator: appState.audioWorkspace,
                editorStore: appState.audioEditorStore,
                undoCoordinator: undoCoordinator,
                undoMenu: undoMenu
            ) {
                AudioToolboxView(hideEmbeddedAudioEditor: true)
            }
        case .imageToolbox:
            ImageToolboxView()
        case .metadata:
            MetadataView(metadataManager: metadataManager)
        case .presets:
            PresetManagerView()
        case .history:
            HistoryView(historyManager: appState.historyManager)
        case .settings:
            SettingsView()
        }
    }
}

// MARK: - Sidebar

struct SidebarView: View {
    @EnvironmentObject var appState: AppState
    @ObservedObject var undoCoordinator: UndoRedoCoordinator
    @ObservedObject var reduceFileSizeController: ReduceFileSizeSheetController
    @ObservedObject var folderAnalyzerController: FolderSpaceAnalyzerSheetController
    @ObservedObject var duplicateFinderController: DuplicateFinderSheetController
    @ObservedObject var textAndArchiveController: TextAndArchiveUtilityController
    @ObservedObject var quickQRController: QuickQRGeneratorController
    @ObservedObject var shortcutsController: KeyboardShortcutsSheetController
    @ObservedObject private var voiceRecorder = QuickVoiceRecorderService.shared
    var preferredColorScheme: ColorScheme?
    @State private var selection: AppNavigationTab?

    init(
        initialTab: AppNavigationTab,
        undoCoordinator: UndoRedoCoordinator = .shared,
        preferredColorScheme: ColorScheme? = nil,
        reduceFileSizeController: ReduceFileSizeSheetController = .shared,
        folderAnalyzerController: FolderSpaceAnalyzerSheetController = .shared,
        duplicateFinderController: DuplicateFinderSheetController = .shared,
        textAndArchiveController: TextAndArchiveUtilityController = .shared,
        quickQRController: QuickQRGeneratorController = .shared,
        shortcutsController: KeyboardShortcutsSheetController = .shared
    ) {
        _selection = State(initialValue: initialTab)
        self.undoCoordinator = undoCoordinator
        self.preferredColorScheme = preferredColorScheme
        self.reduceFileSizeController = reduceFileSizeController
        self.folderAnalyzerController = folderAnalyzerController
        self.duplicateFinderController = duplicateFinderController
        self.textAndArchiveController = textAndArchiveController
        self.quickQRController = quickQRController
        self.shortcutsController = shortcutsController
    }
    
    private var activeJobCount: Int {
        appState.conversionManager.runningOrWaitingCount
    }

    private var activeEditingChangeCount: Int {
        _ = undoCoordinator.timelineRevision
        return undoCoordinator.totalActiveHistoryCountAllContexts()
    }
    
    var body: some View {
        VStack(spacing: 0) {
            List(AppNavigationTab.allCases, id: \.self, selection: $selection) { tab in
                Label {
                    Text(tab.localizedTitle)
                        .lineLimit(1)
                        .truncationMode(.tail)
                } icon: {
                    Image(systemName: tab.iconName)
                        .imageScale(.medium)
                }
                .badge(tab == .jobs && activeJobCount > 0 ? activeJobCount : 0)
                .help(tab.localizedDescription)
                .tag(tab)
                .accessibilityIdentifier("sidebar.tab.\(tab.rawValue.lowercased().replacingOccurrences(of: " ", with: "_"))")
            }
            .onAppear {
                if selection != appState.selectedTab {
                    selection = appState.selectedTab
                }
            }
            .onChange(of: selection) { _, newSelection in
                if let newSelection, appState.selectedTab != newSelection {
                    appState.selectedTab = newSelection
                }
            }
            .onChange(of: appState.selectedTab) { _, newTab in
                if selection != newTab {
                    selection = newTab
                }
            }
            .listStyle(.sidebar)
            // LC-019: keep all 9 rows + compact utility footer visible at 580pt height without clipping or scroll offset.
            .environment(\.defaultMinListRowHeight, 28)
            .contentMargins(.vertical, AppTheme.Spacing.xs + 2, for: .scrollContent)
            .scrollBounceBehavior(.basedOnSize)
            .frame(maxHeight: .infinity)
            .accessibilityIdentifier("sidebar.list")

            AppDivider()

            sidebarUtilityFooter
        }
        .appMainSidebarSurface()
        .navigationSplitViewColumnWidth(
            min: AppTheme.Layout.mainSidebarMin,
            ideal: AppTheme.Layout.mainSidebarIdeal,
            max: AppTheme.Layout.mainSidebarMax
        )
    }

    private var sidebarUtilityFooter: some View {
        VStack(alignment: .leading, spacing: 2) {
            sidebarReduceFileSizeButton
            sidebarToolsMenu
            sidebarCaptureMenu
            sidebarChangesButton
        }
        .padding(.horizontal, AppTheme.Spacing.sm)
        .padding(.vertical, AppTheme.Spacing.xs + 2)
    }

    private var sidebarReduceFileSizeButton: some View {
        Button {
            reduceFileSizeController.open(urls: appState.droppedFiles.map(\.url))
        } label: {
            HStack(spacing: AppTheme.Spacing.sm) {
                Image(systemName: "arrow.down.right.and.arrow.up.left")
                    .imageScale(.small)
                    .foregroundStyle(AppTheme.Colors.accent)
                    .frame(width: 16)

                Text("Reduce File Size...")
                    .font(AppTheme.Typography.subheadline)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .foregroundStyle(Color.primary)

                Spacer(minLength: 0)
            }
            .padding(.horizontal, AppTheme.Spacing.sm + 2)
            .padding(.vertical, AppTheme.Spacing.xs + 1)
            .contentShape(RoundedRectangle(cornerRadius: AppTheme.Radius.sm))
        }
        .buttonStyle(.plain)
        .help("Shrink audio, images, PDFs, videos, or package into a Shareable ZIP")
        .accessibilityLabel("Reduce File Size...")
        .accessibilityIdentifier("sidebar.reduceFileSize")
    }

    private var sidebarToolsMenu: some View {
        Menu {
            Section("Compress & Clean") {
                Button {
                    reduceFileSizeController.open(urls: appState.droppedFiles.map(\.url))
                } label: {
                    Label("Reduce File Size...", systemImage: "arrow.down.right.and.arrow.up.left")
                }

                Button {
                    folderAnalyzerController.open(directoryURL: nil)
                } label: {
                    Label("Folder Space Analyzer & Cleanup...", systemImage: "chart.pie.fill")
                }

                Button {
                    duplicateFinderController.open(directoryURL: nil)
                } label: {
                    Label("Find Duplicate Files (SHA-256)...", systemImage: "doc.on.doc.fill")
                }
            }

            Section("Archive & Text") {
                Button {
                    textAndArchiveController.open(mode: .archive)
                } label: {
                    Label("Archive Inspector & Encrypted ZIP...", systemImage: "archivebox.fill")
                }

                Button {
                    textAndArchiveController.open(mode: .textTools)
                } label: {
                    Label("Markdown / JSON / Base64 / URL-to-PDF...", systemImage: "curlybraces")
                }

                Button {
                    quickQRController.open()
                } label: {
                    Label("Quick QR Generator...", systemImage: "qrcode")
                }
            }

            Divider()

            Button {
                shortcutsController.open()
            } label: {
                Label("Keyboard Shortcuts (⌘/)", systemImage: "keyboard")
            }
        } label: {
            HStack(spacing: AppTheme.Spacing.sm) {
                Image(systemName: "wrench.and.screwdriver")
                    .imageScale(.small)
                    .foregroundStyle(.secondary)
                    .frame(width: 16)

                Text("Tools & Utilities")
                    .font(AppTheme.Typography.subheadline)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .foregroundStyle(Color.primary.opacity(0.92))

                Spacer(minLength: 0)

                Image(systemName: "chevron.right")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.tertiary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, AppTheme.Spacing.sm + 2)
            .padding(.vertical, AppTheme.Spacing.xs + 1)
            .contentShape(RoundedRectangle(cornerRadius: AppTheme.Radius.sm))
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .help("Compress, clean up folders, find duplicates, inspect archives, and convert text or QR")
        .accessibilityLabel("Open Tools & Utilities")
        .accessibilityIdentifier("sidebar.toolsMenu")
    }

    private var sidebarCaptureMenu: some View {
        Menu {
            Button {
                appState.openMediaViewerEmpty()
            } label: {
                Label("Media Viewer...", systemImage: "photo.on.rectangle.angled")
            }

            Divider()

            Menu {
                Button("Instant") {
                    triggerScreenCapture(delay: .instant)
                }
                Button("3s Timer") {
                    triggerScreenCapture(delay: .threeSeconds)
                }
                Button("5s Timer") {
                    triggerScreenCapture(delay: .fiveSeconds)
                }
            } label: {
                Label("Capture Screen to Markup", systemImage: "camera.viewfinder")
            }

            Button {
                ScreenTextOCRService.shared.triggerCaptureFromUI(appState: appState)
            } label: {
                Label("Capture Screen Text (OCR)", systemImage: "text.viewfinder")
            }

            Button {
                QuickVoiceRecorderService.shared.toggleRecording(into: appState)
            } label: {
                Label(
                    voiceRecorder.isRecording ? String(localized: "Stop Voice Memo Recording") : String(localized: "Record Voice Memo"),
                    systemImage: voiceRecorder.isRecording ? "stop.circle.fill" : "mic.fill"
                )
            }
        } label: {
            HStack(spacing: AppTheme.Spacing.sm) {
                Image(systemName: voiceRecorder.isRecording ? "mic.fill" : "camera.viewfinder")
                    .imageScale(.small)
                    .foregroundStyle(voiceRecorder.isRecording ? AppTheme.Colors.error : .secondary)
                    .frame(width: 16)

                Text("Capture & Media")
                    .font(AppTheme.Typography.subheadline)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .foregroundStyle(Color.primary.opacity(0.92))

                Spacer(minLength: 0)

                if voiceRecorder.isRecording {
                    Circle()
                        .fill(AppTheme.Colors.error)
                        .frame(width: 6, height: 6)
                }

                Image(systemName: "chevron.right")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.tertiary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, AppTheme.Spacing.sm + 2)
            .padding(.vertical, AppTheme.Spacing.xs + 1)
            .contentShape(RoundedRectangle(cornerRadius: AppTheme.Radius.sm))
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .help("Open Media Viewer, capture screen to markup or OCR, or record a voice memo")
        .accessibilityLabel("Open Capture & Media")
        .accessibilityIdentifier("sidebar.captureMenu")
    }

    private var sidebarChangesButton: some View {
        let changeCount = activeEditingChangeCount
        let isChangesOpen = undoCoordinator.isEditingHistoryPresented

        return Button {
            undoCoordinator.toggleEditingHistory(from: .sidebar)
        } label: {
            HStack(spacing: AppTheme.Spacing.sm) {
                Image(systemName: "clock.arrow.2.circlepath")
                    .imageScale(.small)
                    .foregroundStyle(isChangesOpen ? AppTheme.Colors.accent : .secondary)
                    .frame(width: 16)

                Text("Changes")
                    .font(AppTheme.Typography.subheadline)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .foregroundStyle(isChangesOpen ? Color.primary : Color.primary.opacity(0.92))

                Spacer(minLength: 0)

                if changeCount > 0 {
                    Text("\(min(changeCount, 999))")
                        .font(AppTheme.Typography.monoCaption)
                        .monospacedDigit()
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1.5)
                        .background(
                            isChangesOpen ? AppTheme.Colors.accent.opacity(0.22) : AppTheme.Colors.neutralTint,
                            in: Capsule()
                        )
                        .foregroundStyle(isChangesOpen ? AppTheme.Colors.accent : .secondary)
                }
            }
            .padding(.horizontal, AppTheme.Spacing.sm + 2)
            .padding(.vertical, AppTheme.Spacing.xs + 1)
            .background(
                isChangesOpen ? AppTheme.Colors.accentTint : Color.clear,
                in: RoundedRectangle(cornerRadius: AppTheme.Radius.sm)
            )
            .contentShape(RoundedRectangle(cornerRadius: AppTheme.Radius.sm))
        }
        .buttonStyle(.plain)
        .help("Editing History & Undo/Redo (⌥⌘Z)")
        .accessibilityLabel("Changes — Editing History")
        .accessibilityIdentifier("sidebar.editingHistory")
        .popover(isPresented: $undoCoordinator.isEditingHistoryPresented, arrowEdge: .trailing) {
            let hasEntries = undoCoordinator.totalActiveHistoryCountAllContexts() > 0
                || !undoCoordinator.allChronologicalEntries(includeArchived: true).isEmpty
            let preferred = EditingHistoryView.preferredPopoverSize(hasEntries: hasEntries)
            EditingHistoryView(coordinator: undoCoordinator)
                .frame(
                    minWidth: hasEntries ? 500 : 480,
                    idealWidth: preferred.width,
                    maxWidth: hasEntries ? 620 : 560,
                    minHeight: hasEntries ? 320 : 248,
                    idealHeight: preferred.height,
                    maxHeight: hasEntries ? 450 : 320
                )
                .preferredColorScheme(preferredColorScheme)
        }
    }

    private func triggerScreenCapture(delay: ScreenCaptureDelay) {
        Task { @MainActor in
            do {
                _ = try await ScreenCaptureService.shared.captureToMediaViewer(delay: delay, appState: appState)
            } catch {
                appState.showError(
                    title: String(localized: "Screen Capture Failed"),
                    message: error.localizedDescription
                )
            }
        }
    }
}

// MARK: - Restored Queue Banner

private struct RestoredQueueBannerView: View {
    @EnvironmentObject var appState: AppState
    @ObservedObject var conversionManager: ConversionManager

    private var bannerMessage: String {
        let count = conversionManager.restoredQueueCount
        let base = count == 1
            ? String(localized: "1 unfinished conversion from your previous session was restored.")
            : String(localized: "\(count) unfinished conversions from your previous session were restored.")
        let skipped = conversionManager.restoredSkippedMissingCount
        if skipped > 0 {
            let skippedText = skipped == 1
                ? String(localized: "1 missing file was skipped.")
                : String(localized: "\(skipped) missing files were skipped.")
            return "\(base) \(skippedText)"
        }
        return base
    }

    var body: some View {
        if conversionManager.hasRestoredQueueBanner {
            VStack(spacing: 0) {
                AppInfoBanner(
                    style: .info,
                    message: bannerMessage,
                    icon: "clock.arrow.circlepath",
                    actionTitle: String(localized: "Go to Convert"),
                    onAction: {
                        restoreToConvertQueue()
                    },
                    onDismiss: {
                        conversionManager.dismissRestoredQueueBanner(clearRestoredJobs: true)
                    }
                )
                .lineLimit(2)
                .truncationMode(.tail)
                .help(bannerMessage)
                .padding(.horizontal, AppTheme.Spacing.lg)
                .padding(.vertical, AppTheme.Spacing.sm)
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("content.restoredQueueBanner")

                AppDivider()
            }
        }
    }

    private func restoreToConvertQueue() {
        let restoredJobs = conversionManager.consumeRestoredJobsForConvertTab()
        let urls = restoredJobs.flatMap(\.inputURLs)
        if !urls.isEmpty {
            appState.handleDroppedURLs(urls)
            for job in restoredJobs {
                guard let firstURL = job.inputURL else { continue }
                let resolvedTarget = firstURL.standardizedFileURL.resolvingSymlinksInPath()
                if let idx = appState.droppedFiles.firstIndex(where: {
                    $0.url.standardizedFileURL.resolvingSymlinksInPath() == resolvedTarget
                }) {
                    if appState.droppedFiles[idx].availableOutputFormats.contains(job.outputFormat) {
                        appState.droppedFiles[idx].selectedOutputFormat = job.outputFormat
                    }
                    appState.droppedFiles[idx].options = job.options
                }
            }
        }
        appState.selectedTab = .convert
    }
}
