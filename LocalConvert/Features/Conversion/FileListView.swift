import SwiftUI
import UniformTypeIdentifiers

struct FileListView: View {
    private struct ArchivePreviewItem: Identifiable {
        let id: URL
        var url: URL { id }
    }

    private struct OfficePreflightItem: Identifiable {
        let id: URL
        let targetFormat: FileFormat?
        var url: URL { id }
    }

    @EnvironmentObject var appState: AppState
    @ObservedObject private var batchRenamerController = BatchRenamerSheetController.shared
    @FilteredAppStorage("settings.moveOriginalsToTrashAfterSuccess", store: AppStoragePaths.userDefaults)
    private var moveOriginalsToTrashAfterSuccess: Bool = false
    @State private var isTargeted = false
    @State private var selectedFileID: UUID? = nil
    @State private var activeComparisonItem: BeforeAfterComparisonItem? = nil
    @State private var activeArchivePreview: ArchivePreviewItem? = nil
    @State private var activeOfficePreflightItem: OfficePreflightItem? = nil
    @StateObject private var quickLookCoordinator = QuickLookPanelCoordinator()
    
    var body: some View {
        VStack(spacing: 0) {
            toolbarArea
            
            if let notice = appState.folderRejectedNotice {
                folderNoticeArea(notice: notice)
            }
            
            if appState.isBatchCompleted {
                batchCompletionBanner
            }
            
            if !appState.isConverting && !appState.droppedFiles.isEmpty {
                AppDivider()
                ContextualSmartBarView()
            }
            
            AppDivider()
            
            fileListArea
            
            AppBottomActionBar {
                VStack(spacing: AppTheme.Spacing.sm) {
                    if appState.isConverting {
                        progressArea
                    }
                    bottomBarArea
                }
            }
            .onDrop(of: [.fileURL], isTargeted: .constant(false)) { providers in
                handleFolderDrop(providers: providers)
                return true
            }
        }
        .background {
            QuickLookKeyMonitorHost(
                coordinator: quickLookCoordinator,
                isBlocked: {
                    appState.showError
                        || activeComparisonItem != nil
                        || batchRenamerController.isPresented
                        || activeArchivePreview != nil
                        || activeOfficePreflightItem != nil
                },
                onSpaceKey: {
                    toggleQuickLookForSelectedFile()
                },
                onMoveSelection: { delta in
                    moveSelection(by: delta)
                }
            )
            .frame(width: 0, height: 0)
            .allowsHitTesting(false)

            if isTargeted {
                RoundedRectangle(cornerRadius: AppTheme.Radius.md)
                    .strokeBorder(AppTheme.Colors.accent, style: StrokeStyle(lineWidth: 2, dash: [8, 4]))
                    .padding(AppTheme.Spacing.xs)
            }
        }
        .sheet(item: $activeComparisonItem) { item in
            QuickLookAndCompareView(
                item: item,
                onQuickLook: { url in
                    quickLookCoordinator.togglePreviewPanel(urls: [url], selectedIndex: 0)
                }
            )
            .appPreferredColorScheme()
        }
        .sheet(item: $activeArchivePreview) { archiveItem in
            QuickLookAndCompareView(
                archiveURL: archiveItem.url,
                onQuickLook: { url in
                    quickLookCoordinator.togglePreviewPanel(urls: [url], selectedIndex: 0)
                }
            )
            .appPreferredColorScheme()
        }
        .sheet(isPresented: $batchRenamerController.isPresented) {
            BatchRenamerSheetView(controller: batchRenamerController)
                .environmentObject(appState)
                .appPreferredColorScheme()
        }
        .sheet(item: $activeOfficePreflightItem) { preflightItem in
            OfficePreflightSheetView(
                sourceURL: preflightItem.url,
                targetFormat: preflightItem.targetFormat
            )
            .appPreferredColorScheme()
        }
        .onChange(of: appState.droppedFiles.map(\.id)) { _, newIDs in
            if let current = selectedFileID, !newIDs.contains(current) {
                selectedFileID = newIDs.first
            } else if selectedFileID == nil {
                selectedFileID = newIDs.first
            }
            syncQuickLookSelection()
        }
        .onChange(of: selectedFileID) { _, _ in
            syncQuickLookSelection()
        }
        .onDisappear {
            quickLookCoordinator.closeIfControlling()
        }
    }
    
    // MARK: - Toolbar Area
    
    @ViewBuilder
    private var toolbarArea: some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .center, spacing: AppTheme.Spacing.sm) {
                toolbarCountAndProgress
                Spacer(minLength: AppTheme.Spacing.sm)
                if hasPreviewOrInspectControls {
                    toolbarPreviewAndInspectControls
                    AppDivider()
                        .frame(width: 1, height: 16)
                }
                toolbarActionControls
            }

            VStack(alignment: .leading, spacing: AppTheme.Spacing.xs + 2) {
                HStack(alignment: .center, spacing: AppTheme.Spacing.sm) {
                    toolbarCountAndProgress
                    Spacer(minLength: AppTheme.Spacing.sm)
                    if hasPreviewOrInspectControls {
                        toolbarPreviewAndInspectControls
                    }
                }
                HStack(spacing: AppTheme.Spacing.xs + 2) {
                    Spacer(minLength: 0)
                    toolbarActionControls
                }
            }
        }
        .padding(.horizontal, AppTheme.Spacing.lg)
        .padding(.vertical, AppTheme.Spacing.headerBarVerticalPadding)
    }

    @ViewBuilder
    private var toolbarCountAndProgress: some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.xxs) {
            Text(
                appState.droppedFiles.count == 1
                    ? String(localized: "1 file in queue")
                    : String(localized: "\(appState.droppedFiles.count) files in queue")
            )
                .font(AppTheme.Typography.sectionHeader)
                .lineLimit(1)
                .accessibilityIdentifier("filelist.countLabel")
            
            if appState.isConverting {
                Text(String(localized: "\(appState.activeJobCount) active • \(appState.completedJobCount) / \(appState.totalJobCount) completed"))
                    .font(AppTheme.Typography.monoCaption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
    }

    private var hasPreviewOrInspectControls: Bool {
        toolbarComparisonItem != nil
            || selectedInspectableArchiveURL != nil
            || selectedOfficePreflightTarget != nil
            || !resolvedQueueQuickLookItems.urls.isEmpty
    }

    @ViewBuilder
    private var toolbarPreviewAndInspectControls: some View {
        if hasPreviewOrInspectControls {
            HStack(spacing: AppTheme.Spacing.xs + 2) {
                if let compareTarget = toolbarComparisonItem {
                    Button(action: {
                        selectedFileID = compareTarget.id
                        activeComparisonItem = compareTarget
                    }) {
                        Label("Compare", systemImage: "square.split.2x1")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .fixedSize(horizontal: true, vertical: false)
                    .help(String(localized: "Compare before and after for \(compareTarget.fileName)"))
                    .accessibilityLabel("Compare before and after")
                    .accessibilityIdentifier("filelist.compareButton")
                }

                if let archiveURL = selectedInspectableArchiveURL {
                    Button(action: {
                        activeArchivePreview = ArchivePreviewItem(id: archiveURL)
                    }) {
                        Label("Inspect Archive", systemImage: "archivebox")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .fixedSize(horizontal: true, vertical: false)
                    .help("Inspect archive contents and extract files")
                    .accessibilityLabel("Inspect archive contents")
                    .accessibilityIdentifier("filelist.inspectArchiveButton")
                }

                if let preflightTarget = selectedOfficePreflightTarget {
                    Button(action: {
                        activeOfficePreflightItem = preflightTarget
                    }) {
                        Label("Pre-Flight", systemImage: "doc.text.magnifyingglass")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .fixedSize(horizontal: true, vertical: false)
                    .help("Check Office fonts, static page-count hint, and optional dry-render layout")
                    .accessibilityLabel("Office Pre-Flight Check")
                    .accessibilityIdentifier("filelist.officePreflightButton")
                }

                if !resolvedQueueQuickLookItems.urls.isEmpty {
                    Button(action: {
                        _ = toggleQuickLookForSelectedFile()
                    }) {
                        Image(systemName: "eye")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .fixedSize(horizontal: true, vertical: false)
                    .help("Quick Look selected file (Space)")
                    .accessibilityLabel("Quick Look selected file")
                    .accessibilityIdentifier("filelist.quickLookButton")
                }
            }
        }
    }

    @ViewBuilder
    private var toolbarActionControls: some View {
        HStack(spacing: AppTheme.Spacing.xs + 2) {
            if !appState.droppedFiles.isEmpty {
                Button(action: {
                    BatchRenamerSheetController.shared.open()
                }) {
                    Label("Batch Rename", systemImage: "character.cursor.ibeam")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .fixedSize(horizontal: true, vertical: false)
                .disabled(appState.isConverting)
                .help("Batch rename queued files with live preview")
                .accessibilityLabel("Batch rename queued files")
                .accessibilityIdentifier("filelist.batchRenameButton")
            }

            Menu {
                ForEach(PresetManager.shared.presets) { preset in
                    Button(action: {
                        PresetManager.shared.apply(preset: preset, to: appState)
                    }) {
                        Label(preset.name, systemImage: "wand.and.stars")
                    }
                }
            } label: {
                Label("Apply Preset", systemImage: "wand.and.stars")
            }
            .controlSize(.small)
            .fixedSize(horizontal: true, vertical: false)
            .disabled(appState.isConverting || appState.droppedFiles.isEmpty)
            .accessibilityLabel("Apply saved preset to queue")

            if hasQuickActionsContent {
                quickActionsMenu
            }
            
            Button(action: addMoreFiles) {
                Label("Add Files", systemImage: "plus")
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .fixedSize(horizontal: true, vertical: false)
            .disabled(appState.isConverting)
            .keyboardShortcut("o", modifiers: .command)
            .accessibilityLabel("Add files")
            
            Button(role: .destructive, action: { appState.removeAllFiles() }) {
                Label("Clear All", systemImage: "trash")
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .fixedSize(horizontal: true, vertical: false)
            .disabled(appState.isConverting)
            .accessibilityLabel("Clear all files")
            .accessibilityIdentifier("filelist.clearAll")
        }
    }
    
    // MARK: - Folder Rejection Notice
    
    @ViewBuilder
    private func folderNoticeArea(notice: String) -> some View {
        AppInfoBanner(
            style: .warning,
            message: notice,
            icon: "folder.badge.questionmark",
            actionTitle: appState.pendingFolderURLs.isEmpty ? nil : String(localized: "Import Files"),
            onAction: appState.pendingFolderURLs.isEmpty ? nil : { appState.importFilesFromPendingFolders() },
            onDismiss: {
                appState.folderRejectedNotice = nil
                appState.pendingFolderURLs = []
            }
        )
        .padding(.horizontal, AppTheme.Spacing.lg)
        .padding(.bottom, AppTheme.Spacing.sm)
    }
    
    // MARK: - Batch Completion Banner
    
    @ViewBuilder
    private var batchCompletionBanner: some View {
        AppCard {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: AppTheme.Spacing.md) {
                    batchCompletionSummaryContent
                    Spacer(minLength: AppTheme.Spacing.sm)
                    batchCompletionActionButtons
                }

                VStack(alignment: .leading, spacing: AppTheme.Spacing.xs + 2) {
                    HStack(spacing: AppTheme.Spacing.md) {
                        batchCompletionSummaryContent
                        Spacer(minLength: 0)
                    }
                    HStack(spacing: AppTheme.Spacing.sm) {
                        Spacer(minLength: 0)
                        batchCompletionActionButtons
                    }
                }
            }
        }
        .padding(.horizontal, AppTheme.Spacing.lg)
        .padding(.bottom, AppTheme.Spacing.sm)
    }

    private var batchCompletionSummaryDetail: String {
        var parts: [String] = [String(localized: "\(appState.completedJobCount) succeeded")]
        if appState.failedJobCount > 0 {
            parts.append(String(localized: "\(appState.failedJobCount) failed"))
        }
        if appState.cancelledJobCount > 0 {
            parts.append(String(localized: "\(appState.cancelledJobCount) cancelled"))
        }
        return parts.joined(separator: ", ")
    }

    @ViewBuilder
    private var batchCompletionSummaryContent: some View {
        HStack(spacing: AppTheme.Spacing.md) {
            ZStack {
                RoundedRectangle(cornerRadius: AppTheme.Radius.sm)
                    .fill(appState.failedJobCount == 0 ? AppTheme.Colors.successTint : AppTheme.Colors.warningTint)
                    .frame(width: 28, height: 28)

                Image(systemName: appState.failedJobCount == 0 ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(appState.failedJobCount == 0 ? AppTheme.Colors.success : AppTheme.Colors.warning)
            }
            .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: AppTheme.Spacing.xxs) {
                Text(appState.failedJobCount == 0 ? String(localized: "Batch Conversion Complete") : String(localized: "Batch Finished with Issues"))
                    .font(AppTheme.Typography.rowTitleMedium)
                    .lineLimit(1)
                    .accessibilityIdentifier("filelist.batchBannerTitle")

                Text(batchCompletionSummaryDetail)
                    .font(AppTheme.Typography.monoCaption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
    }

    @ViewBuilder
    private var batchCompletionActionButtons: some View {
        HStack(spacing: AppTheme.Spacing.sm) {
            Button(action: {
                appState.selectedTab = .jobs
            }) {
                Label("View in Jobs", systemImage: "tray.full")
            }
            .controlSize(.small)
            .buttonStyle(.bordered)
            .fixedSize(horizontal: true, vertical: false)
            .accessibilityLabel("View completed batch in Jobs Center")

            if let outputDir = resolvedOutputDirectoryForFirstFile() {
                Button(action: {
                    NSWorkspace.shared.activateFileViewerSelecting([outputDir])
                }) {
                    Label("Open Destination", systemImage: "folder")
                }
                .controlSize(.small)
                .buttonStyle(.bordered)
                .fixedSize(horizontal: true, vertical: false)
                .accessibilityLabel("Open destination folder")
            }
        }
        .fixedSize(horizontal: true, vertical: false)
    }
    
    // MARK: - Folded Quick Actions Menu

    private var hasQuickActionsContent: Bool {
        appState.lastConversionConfig != nil
            || !appState.quickConvertFormats.isEmpty
            || !appState.quickPresets.isEmpty
    }

    @ViewBuilder
    private var quickActionsMenu: some View {
        Menu {
            if let last = appState.lastConversionConfig {
                Button {
                    appState.repeatLastConversion()
                } label: {
                    Label(String(localized: "Repeat: \(last.summary)"), systemImage: "arrow.clockwise")
                }
                .disabled(!appState.isRepeatConversionCompatible)
                .keyboardShortcut("r", modifiers: [.command, .shift])
            }

            if !appState.quickConvertFormats.isEmpty {
                Section("Quick Convert:") {
                    ForEach(appState.quickConvertFormats, id: \.self) { format in
                        Button(format.displayName) {
                            appState.quickConvert(to: format)
                        }
                    }
                }
            }

            if !appState.quickPresets.isEmpty {
                Section("Quick Presets:") {
                    ForEach(appState.quickPresets) { preset in
                        Button {
                            PresetManager.shared.apply(preset: preset, to: appState)
                        } label: {
                            Label(preset.name, systemImage: "bolt.fill")
                        }
                    }
                }
            }
        } label: {
            Label("Quick Actions", systemImage: "bolt.circle")
        }
        .controlSize(.small)
        .fixedSize(horizontal: true, vertical: false)
        .disabled(appState.isConverting || appState.droppedFiles.isEmpty)
        .help("Quick Convert formats, Repeat Last Conversion, and compatible presets")
        .accessibilityLabel("Quick Actions")
        .accessibilityIdentifier("filelist.quickActionsMenu")
    }
    
    // MARK: - File List Area
    
    @ViewBuilder
    private var fileListArea: some View {
        ScrollView {
            LazyVStack(spacing: AppTheme.Spacing.sm) {
                ForEach(appState.droppedFiles) { file in
                    FileRowView(
                        file: file,
                        isSelected: file.id == effectiveSelectedFileID,
                        onSelect: {
                            selectedFileID = file.id
                            syncQuickLookSelection()
                        },
                        onQuickLook: {
                            triggerQuickLook(for: file)
                        },
                        onCompare: { item in
                            selectedFileID = file.id
                            activeComparisonItem = item
                        }
                    )
                }
            }
            .padding(AppTheme.Spacing.lg)
        }
        .onDrop(of: [.fileURL], isTargeted: $isTargeted) { providers in
            handleDrop(providers: providers)
            return true
        }
    }
    
    // MARK: - Overall Progress Area
    
    @ViewBuilder
    private var progressArea: some View {
        VStack(spacing: AppTheme.Spacing.xs) {
            HStack {
                let currentStep = min(appState.completedJobCount + 1, appState.totalJobCount)
                Text("Converting \(currentStep) of \(appState.totalJobCount)")
                    .font(AppTheme.Typography.badgeLabel)
                    .foregroundStyle(.secondary)
                
                Spacer()
                
                Text("\(Int(appState.batchProgress * 100))%")
                    .font(AppTheme.Typography.badgeLabel)
                    .foregroundStyle(.secondary)
            }
            
            ProgressView(value: appState.batchProgress)
                .progressViewStyle(.linear)
                .accessibilityLabel("Overall conversion progress")
                .accessibilityValue(String(localized: "\(Int(appState.batchProgress * 100)) percent"))
        }
    }
    
    // MARK: - Bottom Controls Bar
    
    @ViewBuilder
    private var bottomBarArea: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: AppTheme.Spacing.md + 2) {
                outputLocationControls
                Spacer(minLength: AppTheme.Spacing.sm)
                conversionActionButtons
            }
            VStack(alignment: .trailing, spacing: AppTheme.Spacing.sm) {
                HStack(spacing: AppTheme.Spacing.md) {
                    outputLocationControls
                    Spacer(minLength: 0)
                }
                conversionActionButtons
            }
            VStack(alignment: .leading, spacing: AppTheme.Spacing.sm) {
                HStack(spacing: AppTheme.Spacing.sm) {
                    outputPickerControl
                    if appState.outputLocation == .customFolder {
                        customFolderButton
                    }
                    Spacer(minLength: 0)
                }
                HStack(spacing: AppTheme.Spacing.md) {
                    if appState.hasFolderImportedFiles || appState.preserveFolderStructure {
                        preserveFolderStructureToggle
                    }
                    Spacer(minLength: AppTheme.Spacing.sm)
                    conversionActionButtons
                }
            }
        }
    }

    @ViewBuilder
    private var outputLocationControls: some View {
        outputDestinationMenuControl

        if appState.hasFolderImportedFiles || appState.preserveFolderStructure {
            preserveFolderStructureToggle
        }
    }

    private var activeOutputDestinationLabel: String {
        switch appState.outputLocation {
        case .sameFolder:
            return String(localized: "Same folder as original")
        case .lastUsedFolder:
            if let lastDir = OutputManager.lastUsedDirectory {
                return String(localized: "Last used: \(lastDir.lastPathComponent)")
            }
            return String(localized: "Last used folder")
        case .askEveryTime:
            return String(localized: "Ask every time")
        case .customFolder:
            return appState.customOutputDirectory?.lastPathComponent ?? String(localized: "Choose folder...")
        }
    }

    @ViewBuilder
    private var outputDestinationMenuControl: some View {
        HStack(spacing: AppTheme.Spacing.xs + 2) {
            Text("Output:")
                .font(AppTheme.Typography.rowTitle)
                .foregroundStyle(.secondary)
                .fixedSize()

            Menu {
                Section(String(localized: "Output Location")) {
                    ForEach(OutputLocation.allCases) { location in
                        Button {
                            if location == .customFolder && appState.customOutputDirectory == nil {
                                selectCustomFolder()
                            } else {
                                appState.outputLocation = location
                            }
                        } label: {
                            HStack {
                                Text(LocalizedStringKey(location.rawValue))
                                if appState.outputLocation == location {
                                    Image(systemName: "checkmark")
                                }
                            }
                        }
                    }

                    Button {
                        selectCustomFolder()
                    } label: {
                        Label("Choose Folder...", systemImage: "folder.badge.plus")
                    }
                }

                Divider()

                Section(String(localized: "After Conversion")) {
                    Button {
                        let next = !moveOriginalsToTrashAfterSuccess
                        moveOriginalsToTrashAfterSuccess = next
                        AppSettings.shared.moveOriginalsToTrashAfterSuccess = next
                    } label: {
                        HStack {
                            Label("Move original to Trash after success", systemImage: "trash")
                            if moveOriginalsToTrashAfterSuccess {
                                Image(systemName: "checkmark")
                            }
                        }
                    }
                    .accessibilityIdentifier("convert.moveOriginalToTrash")
                }
            } label: {
                HStack(spacing: AppTheme.Spacing.xs) {
                    Image(systemName: appState.outputLocation == .customFolder ? "folder.fill" : "folder")
                        .font(AppTheme.Typography.caption)
                        .foregroundStyle(AppTheme.Colors.accent)
                    Text(activeOutputDestinationLabel)
                        .font(AppTheme.Typography.rowSubtitle)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .frame(maxWidth: 180, alignment: .leading)
                    if moveOriginalsToTrashAfterSuccess {
                        Image(systemName: "trash.fill")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(AppTheme.Colors.warning)
                            .help(String(localized: "Original files will be moved to Trash after verified success"))
                    }
                }
            }
            .menuStyle(.borderedButton)
            .controlSize(.small)
            .fixedSize(horizontal: true, vertical: false)
            .help(
                appState.outputLocation == .customFolder
                    ? (appState.customOutputDirectory?.path ?? String(localized: "Click to choose custom output directory"))
                    : activeOutputDestinationLabel
            )
            .accessibilityLabel(String(localized: "Output destination: \(activeOutputDestinationLabel)"))
            .accessibilityIdentifier("convert.outputMenu")
        }
    }

    @ViewBuilder
    private var outputPickerControl: some View {
        outputDestinationMenuControl
    }

    @ViewBuilder
    private var customFolderButton: some View {
        Button(action: selectCustomFolder) {
            HStack(spacing: AppTheme.Spacing.xs) {
                Image(systemName: "folder")
                    .font(AppTheme.Typography.caption)
                Text(appState.customOutputDirectory?.lastPathComponent ?? String(localized: "Choose Folder..."))
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .frame(maxWidth: 170, alignment: .leading)
            }
        }
        .controlSize(.small)
        .help(appState.customOutputDirectory?.path ?? String(localized: "Click to choose custom output directory"))
        .accessibilityLabel("Choose custom output folder")
    }

    @ViewBuilder
    private var preserveFolderStructureToggle: some View {
        Toggle(isOn: $appState.preserveFolderStructure) {
            Text("Preserve Folder Structure")
                .font(AppTheme.Typography.rowSubtitle)
                .lineLimit(1)
        }
        .toggleStyle(.checkbox)
        .controlSize(.small)
        .fixedSize(horizontal: true, vertical: false)
        .disabled(appState.outputLocation == .sameFolder)
        .help(
            appState.outputLocation == .sameFolder
                ? String(localized: "Choose a destination folder other than Same Folder to preserve subfolder structure")
                : String(localized: "Mirror imported subfolder hierarchy inside the output folder")
        )
        .accessibilityLabel("Preserve Folder Structure")
        .accessibilityIdentifier("convert.preserveFolderStructure")
    }

    @ViewBuilder
    private var conversionActionButtons: some View {
        if appState.isConverting {
            Button("Cancel", role: .cancel) {
                appState.cancelConversion()
            }
            .buttonStyle(.bordered)
            .controlSize(.large)
            .fixedSize()
            .keyboardShortcut(.cancelAction)
            .accessibilityLabel("Cancel ongoing conversion")
        } else {
            Button(action: { appState.convertAll() }) {
                Label("Convert All", systemImage: "arrow.triangle.2.circlepath")
                    .frame(minWidth: 100)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .fixedSize()
            .disabled(!canConvert)
            .keyboardShortcut(.return, modifiers: .command)
            .accessibilityLabel("Convert all files")
            .accessibilityIdentifier("filelist.convertAll")
        }
    }
    
    // MARK: - Private Helpers

    private var effectiveSelectedFileID: UUID? {
        if let selectedFileID, appState.droppedFiles.contains(where: { $0.id == selectedFileID }) {
            return selectedFileID
        }
        return appState.droppedFiles.first?.id
    }

    private var statusesByFileID: [UUID: ConversionJobStatus] {
        var map: [UUID: ConversionJobStatus] = [:]
        for file in appState.droppedFiles {
            if let status = QueueQuickLookResolver.jobStatus(for: file, in: appState.conversionManager) {
                map[file.id] = status
            }
        }
        return map
    }

    private var resolvedQueueQuickLookItems: (urls: [URL], selectedIndex: Int) {
        QueueQuickLookResolver.resolveQueueItems(
            files: appState.droppedFiles,
            statusesByFileID: statusesByFileID,
            selectedFileID: effectiveSelectedFileID
        )
    }

    private var toolbarComparisonItem: BeforeAfterComparisonItem? {
        let statuses = statusesByFileID
        if let selectedID = effectiveSelectedFileID,
           let selectedFile = appState.droppedFiles.first(where: { $0.id == selectedID }),
           let item = BeforeAfterComparisonSupport.makeComparisonItem(for: selectedFile, status: statuses[selectedFile.id]) {
            return item
        }
        for file in appState.droppedFiles {
            if let item = BeforeAfterComparisonSupport.makeComparisonItem(for: file, status: statuses[file.id]) {
                return item
            }
        }
        return nil
    }

    private var selectedOfficePreflightTarget: OfficePreflightItem? {
        let candidateFile: DroppedFile?
        if let selectedID = effectiveSelectedFileID,
           let selected = appState.droppedFiles.first(where: { $0.id == selectedID }) {
            candidateFile = selected
        } else if appState.droppedFiles.count == 1 {
            candidateFile = appState.droppedFiles.first
        } else {
            candidateFile = nil
        }

        guard let file = candidateFile,
              OfficePreflightAnalyzer.isSupported(
                  sourceFormat: file.detectedFormat,
                  targetFormat: file.selectedOutputFormat
              ),
              QueueQuickLookResolver.isExistingRegularFile(at: file.url) else {
            return nil
        }
        return OfficePreflightItem(id: file.url, targetFormat: file.selectedOutputFormat)
    }

    private var selectedInspectableArchiveURL: URL? {
        let candidateFile: DroppedFile?
        if let selectedID = effectiveSelectedFileID,
           let selected = appState.droppedFiles.first(where: { $0.id == selectedID }) {
            candidateFile = selected
        } else if appState.droppedFiles.count == 1 {
            candidateFile = appState.droppedFiles.first
        } else {
            candidateFile = nil
        }

        guard let file = candidateFile,
              isInspectableArchive(url: file.url, format: file.detectedFormat),
              QueueQuickLookResolver.isExistingRegularFile(at: file.url) else {
            return nil
        }
        return file.url
    }

    private func isInspectableArchive(url: URL, format: FileFormat? = nil) -> Bool {
        if let format, [.zip, .tar, .tgz, .gz].contains(format) {
            return true
        }
        let lower = url.lastPathComponent.lowercased()
        return lower.hasSuffix(".zip")
            || lower.hasSuffix(".tar")
            || lower.hasSuffix(".tgz")
            || lower.hasSuffix(".tar.gz")
            || lower.hasSuffix(".gz")
    }

    @discardableResult
    private func toggleQuickLookForSelectedFile() -> Bool {
        let resolved = resolvedQueueQuickLookItems
        guard !resolved.urls.isEmpty else { return false }
        if selectedFileID == nil {
            selectedFileID = effectiveSelectedFileID
        }
        if resolved.urls.indices.contains(resolved.selectedIndex) {
            let previewURL = resolved.urls[resolved.selectedIndex]
            if isInspectableArchive(url: previewURL) {
                activeArchivePreview = ArchivePreviewItem(id: previewURL)
                return true
            }
        }
        quickLookCoordinator.togglePreviewPanel(urls: resolved.urls, selectedIndex: resolved.selectedIndex)
        return true
    }

    private func triggerQuickLook(for file: DroppedFile) {
        selectedFileID = file.id
        let resolved = QueueQuickLookResolver.resolveQueueItems(
            files: appState.droppedFiles,
            statusesByFileID: statusesByFileID,
            selectedFileID: file.id
        )
        guard !resolved.urls.isEmpty else { return }
        if resolved.urls.indices.contains(resolved.selectedIndex) {
            let previewURL = resolved.urls[resolved.selectedIndex]
            if isInspectableArchive(url: previewURL, format: file.detectedFormat) {
                activeArchivePreview = ArchivePreviewItem(id: previewURL)
                return
            }
        }
        quickLookCoordinator.togglePreviewPanel(urls: resolved.urls, selectedIndex: resolved.selectedIndex)
    }

    private func syncQuickLookSelection() {
        let resolved = resolvedQueueQuickLookItems
        quickLookCoordinator.updateItems(resolved.urls, selectedIndex: resolved.selectedIndex)
    }

    private func moveSelection(by delta: Int) -> Bool {
        let files = appState.droppedFiles
        guard !files.isEmpty else { return false }
        guard let currentID = effectiveSelectedFileID,
              let currentIdx = files.firstIndex(where: { $0.id == currentID }) else {
            selectedFileID = files.first?.id
            return true
        }
        let nextIdx = min(max(currentIdx + delta, 0), files.count - 1)
        selectedFileID = files[nextIdx].id
        return true
    }
    
    private var canConvert: Bool {
        appState.droppedFiles.contains { file in
            file.detectedFormat != nil && file.selectedOutputFormat != nil
        }
    }
    
    private func resolvedOutputDirectoryForFirstFile() -> URL? {
        guard let first = appState.droppedFiles.first else { return nil }
        return OutputManager.resolveOutputDirectory(
            for: first.url,
            preference: appState.outputLocation,
            customDirectory: appState.customOutputDirectory
        )
    }
    
    private func addMoreFiles() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        panel.prompt = String(localized: "Select")
        
        if panel.runModal() == .OK {
            appState.handleDroppedURLs(panel.urls)
        }
    }
    
    private func selectCustomFolder() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = String(localized: "Select Folder")
        
        if panel.runModal() == .OK, let selectedURL = panel.url {
            appState.customOutputDirectory = selectedURL
        }
    }
    
    private func handleDrop(providers: [NSItemProvider]) {
        Task {
            var droppedURLs: [URL] = []
            for provider in providers {
                if let item = try? await provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) {
                    if let url = item as? URL {
                        droppedURLs.append(url)
                    } else if let data = item as? Data, let url = URL(dataRepresentation: data, relativeTo: nil) {
                        droppedURLs.append(url)
                    }
                }
            }
            if !droppedURLs.isEmpty {
                await MainActor.run {
                    appState.handleDroppedURLs(droppedURLs)
                }
            }
        }
    }
    
    private func handleFolderDrop(providers: [NSItemProvider]) {
        Task {
            for provider in providers {
                if let item = try? await provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) {
                    var targetURL: URL?
                    if let url = item as? URL {
                        targetURL = url
                    } else if let data = item as? Data, let url = URL(dataRepresentation: data, relativeTo: nil) {
                        targetURL = url
                    }
                    if let url = targetURL {
                        var isDir: ObjCBool = false
                        if FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir), isDir.boolValue {
                            await MainActor.run {
                                appState.outputLocation = .customFolder
                                appState.customOutputDirectory = url
                            }
                            return
                        }
                    }
                }
            }
        }
    }
}
