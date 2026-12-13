import SwiftUI
import UniformTypeIdentifiers

struct ContentView: View {
    static let primaryToolbarIdentifiers: [String] = ["toolbar.undo", "toolbar.redo"]

    @EnvironmentObject var appState: AppState
    @FilteredAppStorage("settings.appearanceMode", store: AppStoragePaths.userDefaults) private var appearanceModeRaw: String = AppearanceMode.system.rawValue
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
    @ObservedObject var updateCheckController: UpdateCheckSheetController
    @ObservedObject var onboardingController: OnboardingController
    let metadataManager: MetadataManager
    @State private var columnVisibility: NavigationSplitViewVisibility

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
        updateCheckController: UpdateCheckSheetController = .shared,
        onboardingController: OnboardingController = .shared,
        metadataManager: MetadataManager = .shared,
        initialColumnVisibility: NavigationSplitViewVisibility = .all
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
        self.updateCheckController = updateCheckController
        self.onboardingController = onboardingController
        self.metadataManager = metadataManager
        self._columnVisibility = State(initialValue: initialColumnVisibility)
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
        #if DEBUG
        let _ = { UIResizeInstrumentation.contentViewBodyEvalCount += 1 }()
        #endif
        NavigationSplitView(columnVisibility: $columnVisibility) {
            SidebarView(
                initialTab: appState.selectedTab,
                undoCoordinator: undoCoordinator,
                preferredColorScheme: preferredColorScheme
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
        .observeWindowLiveResize()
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
        .sheet(isPresented: $updateCheckController.isPresented) {
            UpdateCheckSheetView(checker: .shared, controller: updateCheckController)
                .preferredColorScheme(preferredColorScheme)
        }
        .sheet(isPresented: $onboardingController.isPresented) {
            OnboardingWelcomeSheetView(
                controller: onboardingController,
                onApplyProfile: { profile in
                    AppSettings.shared.applyOnboardingProfile(profile)
                },
                onMarkCompleted: {
                    AppSettings.shared.hasCompletedOnboarding = true
                }
            )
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
        .clipShape(Capsule())
        .compositingGroup()
        .shadow(color: Color.black.opacity(0.14), radius: 8, y: 3)
        .frame(maxWidth: 520)
        .padding(.horizontal, AppTheme.Spacing.lg)
        .padding(.bottom, 58)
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
        case .videoToolbox:
            VideoToolboxView()
        case .metadata:
            MetadataView(metadataManager: metadataManager)
        case .presets:
            PresetManagerView()
        case .history:
            HistoryView(historyManager: appState.historyManager)
        case .settings:
            SettingsView()
        case .reduceFileSize:
            ReduceFileSizeSheetView(
                controller: reduceFileSizeController,
                isEmbeddedInWorkspace: true
            )
        case .utilities:
            ToolsAndUtilitiesWorkspaceView(
                folderAnalyzerController: folderAnalyzerController,
                duplicateFinderController: duplicateFinderController,
                textAndArchiveController: textAndArchiveController,
                quickQRController: quickQRController,
                shortcutsController: shortcutsController
            )
        case .captureAndMedia:
            CaptureAndMediaWorkspaceView()
        case .changes:
            EditingHistoryView(
                coordinator: undoCoordinator,
                isEmbeddedInWorkspace: true
            )
        }
    }
}

// MARK: - Sidebar

struct SidebarView: View {
    @EnvironmentObject var appState: AppState
    @ObservedObject var undoCoordinator: UndoRedoCoordinator
    @ObservedObject private var voiceRecorder = QuickVoiceRecorderService.shared
    @FilteredAppStorage("settings.hiddenSidebarTabIDsJSON", store: AppStoragePaths.userDefaults)
    private var hiddenSidebarTabIDsJSON: String = "[]"
    @FilteredAppStorage("settings.sidebarTabOrderJSON", store: AppStoragePaths.userDefaults)
    private var sidebarTabOrderJSON: String = "[]"
    var preferredColorScheme: ColorScheme?
    @State private var selection: AppNavigationTab?

    init(
        initialTab: AppNavigationTab,
        undoCoordinator: UndoRedoCoordinator = .shared,
        preferredColorScheme: ColorScheme? = nil
    ) {
        _selection = State(initialValue: initialTab)
        self.undoCoordinator = undoCoordinator
        self.preferredColorScheme = preferredColorScheme
    }
    
    private var activeJobCount: Int {
        appState.conversionManager.runningOrWaitingCount
    }

    private var activeEditingChangeCount: Int {
        _ = undoCoordinator.timelineRevision
        return undoCoordinator.totalActiveHistoryCountAllContexts()
    }
    
    private var sidebarConfiguration: SidebarConfiguration {
        SidebarConfiguration(
            orderedTabIDs: AppSettings.decodeSidebarTabOrder(from: sidebarTabOrderJSON),
            hiddenTabIDs: AppSettings.decodeHiddenSidebarTabIDs(from: hiddenSidebarTabIDsJSON)
        )
    }

    var body: some View {
        #if DEBUG
        let _ = { UIResizeInstrumentation.sidebarViewBodyEvalCount += 1 }()
        #endif
        let config = sidebarConfiguration

        List(selection: $selection) {
            if config.isDefaultOrder {
                Section {
                    ForEach(config.visiblePrimaryTabs) { tab in
                        sidebarRow(for: tab)
                    }
                }

                if !config.visibleUtilityTabs.isEmpty {
                    Section("Tools") {
                        ForEach(config.visibleUtilityTabs) { tab in
                            sidebarRow(for: tab)
                        }
                    }
                }
            } else {
                Section {
                    ForEach(config.visibleTabs) { tab in
                        sidebarRow(for: tab)
                    }
                }
            }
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
        // LC-019: keep all primary and Tools sidebar rows visible at 580pt height without clipping or scroll offset.
        .environment(\.defaultMinListRowHeight, 24)
        .contentMargins(.vertical, AppTheme.Spacing.xs, for: .scrollContent)
        .scrollBounceBehavior(.basedOnSize)
        .frame(maxHeight: .infinity)
        .accessibilityIdentifier("sidebar.list")
        .navigationSplitViewColumnWidth(
            min: AppTheme.Layout.mainSidebarMin,
            ideal: AppTheme.Layout.mainSidebarIdeal,
            max: AppTheme.Layout.mainSidebarMax
        )
    }

    @ViewBuilder
    private func sidebarRow(for tab: AppNavigationTab) -> some View {
        let iconName = (tab == .captureAndMedia && voiceRecorder.isRecording) ? "mic.fill" : tab.iconName
        let badgeCount: Int = {
            switch tab {
            case .jobs: return activeJobCount
            case .changes: return activeEditingChangeCount
            default: return 0
            }
        }()

        Label {
            Text(tab.sidebarDisplayTitle)
                .lineLimit(1)
                .truncationMode(.tail)
        } icon: {
            if tab == .captureAndMedia && voiceRecorder.isRecording {
                Image(systemName: iconName)
                    .imageScale(.medium)
                    .foregroundStyle(AppTheme.Colors.error)
            } else {
                Image(systemName: iconName)
                    .imageScale(.medium)
            }
        }
        .badge(badgeCount > 0 ? badgeCount : 0)
        .help(tab.localizedDescription)
        .tag(tab)
        .accessibilityLabel(tab.localizedTitle)
        .accessibilityIdentifier(tab.sidebarAccessibilityIdentifier)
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
