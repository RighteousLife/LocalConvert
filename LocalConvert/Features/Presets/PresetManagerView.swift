import SwiftUI
import AppKit

struct PresetManagerView: View {
    typealias PresetSection = PresetsWorkspaceSection

    @ObservedObject var presetManager = PresetManager.shared
    @EnvironmentObject var appState: AppState
    @FilteredAppStorage("settings.hiddenSidebarSubCategoriesJSON", store: AppStoragePaths.userDefaults)
    private var hiddenSubCategoriesJSON: String = "{}"

    @State private var selectedSection: PresetsWorkspaceSection = .presets
    @State private var selectedPresetId: UUID?
    @State private var isShowingCreateSheet = false
    @State private var presetToEdit: SavedPreset?
    @State private var showDeleteConfirmation = false
    @State private var showResetConfirmation = false
    @State private var presetToDelete: SavedPreset?
    @State private var applyFeedbackMessage: String?
    @State private var usesSegmentedSectionPicker: Bool = true
    
    private var visibleSections: [PresetsWorkspaceSection] {
        let hidden = SidebarConfiguration.decodeHiddenSubCategoryIDs(from: hiddenSubCategoriesJSON)
        let visibleIDs = Set(SidebarConfiguration.visibleSubCategoryIDs(for: .presets, hiddenMap: hidden))
        let filtered = PresetsWorkspaceSection.allCases.filter { visibleIDs.contains($0.rawValue) }
        return filtered.isEmpty ? [PresetsWorkspaceSection.allCases[0]] : filtered
    }

    private var selectedPreset: SavedPreset? {
        if let id = selectedPresetId {
            return presetManager.presets.first { $0.id == id }
        }
        return presetManager.presets.first
    }
    
    private var builtInPresets: [SavedPreset] {
        presetManager.presets.filter { $0.isBuiltIn }
    }
    
    private var customPresets: [SavedPreset] {
        presetManager.presets.filter { !$0.isBuiltIn }
    }
    
    var body: some View {
        VStack(spacing: 0) {
            sectionHeaderBar

            Group {
                switch selectedSection {
                case .presets:
                    presetsSplitView
                case .pipelines:
                    PipelinesWorkspaceView()
                case .watchFolders:
                    WatchFoldersSectionView(manager: appState.watchFolderManager, presetManager: presetManager)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .navigationTitle("Presets")
        .onAppear {
            if let req = presetManager.requestedSection {
                selectedSection = req
                presetManager.requestedSection = nil
            } else {
                ensureVisibleSectionSelected()
            }
            ensureValidSelectedPreset()
        }
        .onChange(of: presetManager.presets.map(\.id)) { _, _ in
            ensureValidSelectedPreset()
        }
        .onChange(of: hiddenSubCategoriesJSON) { _, _ in
            ensureVisibleSectionSelected()
        }
        .onChange(of: presetManager.requestedSection) { _, newSec in
            if let req = newSec {
                selectedSection = req
                presetManager.requestedSection = nil
            }
        }
        .sheet(isPresented: $isShowingCreateSheet) {
            PresetEditView()
                .appPreferredColorScheme()
        }
        .sheet(item: $presetToEdit) { preset in
            PresetEditView(preset: preset)
                .appPreferredColorScheme()
        }
        .sheet(item: $appState.pendingWorkflowBundlePreview) { preview in
            WorkflowBundleImportPreviewSheet(
                preview: preview,
                onCancel: {
                    appState.pendingWorkflowBundlePreview = nil
                },
                onConfirmImport: { bundle in
                    let result = try WorkflowBundleTransactionApplier.apply(
                        bundle: bundle,
                        presetManager: presetManager,
                        pipelineManager: .shared,
                        renamePresetStore: BatchRenameTemplatePresetStore()
                    )
                    appState.pendingWorkflowBundlePreview = nil
                    appState.dropFeedbackText = result.confirmationToastMessage
                }
            )
            .appPreferredColorScheme()
        }
        .confirmationDialog(
            "Delete Preset?",
            isPresented: $showDeleteConfirmation,
            presenting: presetToDelete
        ) { preset in
            Button("Delete '\(preset.name)'", role: .destructive) {
                presetManager.delete(id: preset.id)
                if selectedPresetId == preset.id {
                    selectedPresetId = presetManager.presets.first?.id
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: { preset in
            Text("Are you sure you want to delete this preset? This action cannot be undone.")
        }
    }

    private func ensureVisibleSectionSelected() {
        let visible = visibleSections
        if !visible.contains(selectedSection), let first = visible.first {
            selectedSection = first
        }
    }

    private func ensureValidSelectedPreset() {
        if let id = selectedPresetId, presetManager.presets.contains(where: { $0.id == id }) {
            return
        }
        selectedPresetId = presetManager.presets.first?.id
    }

    private var sectionHeaderBar: some View {
        AppWorkspaceHeader(showsDivider: true) {
            HStack(spacing: AppTheme.Spacing.md) {
                if usesSegmentedSectionPicker {
                    AppSegmentedBar(
                        "Presets Section",
                        selection: $selectedSection,
                        controlSize: .regular,
                        accessibilityLabel: String(localized: "Presets, Pipelines, and Watch Folders"),
                        accessibilityIdentifier: "presets.sectionPicker"
                    ) {
                        ForEach(visibleSections) { section in
                            Text(LocalizedStringKey(section.rawValue))
                                .lineLimit(1)
                                .tag(section)
                        }
                    }
                    .fixedSize(horizontal: true, vertical: false)
                } else {
                    Picker("Presets Section", selection: $selectedSection) {
                        ForEach(visibleSections) { section in
                            Text(LocalizedStringKey(section.rawValue))
                                .lineLimit(1)
                                .tag(section)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.menu)
                    .frame(maxWidth: 200)
                    .accessibilityLabel("Presets, Pipelines, and Watch Folders")
                    .accessibilityIdentifier("presets.sectionPicker")
                }

                Spacer(minLength: 0)

                Menu {
                    Button {
                        _ = WorkflowShareCoordinator.presentExportWorkflowBundlePanel(
                            appState: appState,
                            presetManager: presetManager
                        )
                    } label: {
                        Label("Export Workflow Bundle…", systemImage: "square.and.arrow.up")
                    }
                    Button {
                        _ = WorkflowShareCoordinator.presentImportWorkflowBundlePanel(
                            appState: appState,
                            presetManager: presetManager
                        )
                    } label: {
                        Label("Import Workflow Bundle…", systemImage: "square.and.arrow.down")
                    }
                } label: {
                    Label("Bundle", systemImage: "shippingbox")
                }
                .menuStyle(.borderedButton)
                .controlSize(.small)
                .fixedSize(horizontal: true, vertical: false)
                .accessibilityIdentifier("presets.workflowBundleMenu")

                if !appState.watchFolderManager.rules.isEmpty {
                    let activeCount = appState.watchFolderManager.rules.filter {
                        $0.isEnabled && !$0.isPaused && !$0.lastStatus.isError && !appState.watchFolderManager.isGloballyPaused
                    }.count
                    AppStatusBadge(
                        text: appState.watchFolderManager.isGloballyPaused
                            ? "Watch Folders Paused"
                            : "\(activeCount) Watch Folder\(activeCount == 1 ? "" : "s") Active",
                        tint: appState.watchFolderManager.isGloballyPaused ? AppTheme.Colors.warning : AppTheme.Colors.success
                    )
                }
            }
        }
        .onGeometryChange(for: Bool.self) { $0.size.width >= 520 } action: { isWide in
            if usesSegmentedSectionPicker != isWide {
                usesSegmentedSectionPicker = isWide
            }
        }
    }

    private var presetsSplitView: some View {
        HSplitView {
            // Left Column: Preset List
            presetListColumn
                .frame(
                    minWidth: AppTheme.Layout.toolboxSidebarMin,
                    idealWidth: AppTheme.Layout.toolboxSidebarIdeal,
                    maxWidth: AppTheme.Layout.toolboxSidebarMax,
                    maxHeight: .infinity
                )
                .appSecondarySidebarSurface()
            
            // Right Column: Preset Detail (Expands to fill all remaining width)
            Group {
                if let preset = selectedPreset {
                    presetDetailView(preset)
                } else {
                    AppEmptyStateView(
                        icon: "slider.horizontal.3",
                        title: "No Preset Selected",
                        subtitle: "Select a preset from the list or create a new one.",
                        primaryButtonTitle: "Create New Preset...",
                        primaryButtonIcon: "plus",
                        onPrimaryAction: { isShowingCreateSheet = true }
                    )
                }
            }
            .frame(minWidth: 0, maxWidth: .infinity, maxHeight: .infinity)
            .appWorkspaceSurface()
        }
    }
    
    // MARK: - Preset List Column
    
    private var presetListColumn: some View {
        VStack(spacing: 0) {
            List(selection: $selectedPresetId) {
                if !builtInPresets.isEmpty {
                    Section("Built-in Presets") {
                        ForEach(builtInPresets) { preset in
                            PresetRow(preset: preset, isSelected: selectedPreset?.id == preset.id)
                                .tag(preset.id)
                                .listRowBackground(
                                    selectedPresetId == nil && selectedPreset?.id == preset.id
                                        ? AppTheme.Colors.accentTint
                                        : Color?.none
                                )
                        }
                    }
                }
                
                Section("My Presets") {
                    if customPresets.isEmpty {
                        Text("No custom presets")
                            .font(AppTheme.Typography.rowSubtitle)
                            .foregroundStyle(.secondary)
                            .padding(.vertical, 2)
                    } else {
                        ForEach(customPresets) { preset in
                            PresetRow(preset: preset, isSelected: selectedPreset?.id == preset.id)
                                .tag(preset.id)
                                .listRowBackground(
                                    selectedPresetId == nil && selectedPreset?.id == preset.id
                                        ? AppTheme.Colors.accentTint
                                        : Color?.none
                                )
                                .contextMenu {
                                    Button("Edit...") {
                                        presetToEdit = preset
                                    }
                                    Button("Duplicate") {
                                        _ = presetManager.duplicate(id: preset.id)
                                    }
                                    Divider()
                                    Button("Delete", role: .destructive) {
                                        presetToDelete = preset
                                        showDeleteConfirmation = true
                                    }
                                }
                        }
                    }
                }
            }
            .listStyle(.sidebar)
            .frame(minHeight: 0, maxHeight: .infinity)
            .appSecondarySidebarSurface()
            
            AppDivider()
            
            // Bottom Action Bar
            HStack(spacing: AppTheme.Spacing.xs) {
                Button(action: { isShowingCreateSheet = true }) {
                    Label("New Preset", systemImage: "plus")
                }
                .buttonStyle(.borderless)
                .controlSize(.small)

                Button {
                    if let imported = WorkflowShareCoordinator.presentImportPresetPanel(into: presetManager, appState: appState) {
                        selectedPresetId = imported.id
                    }
                } label: {
                    Image(systemName: "square.and.arrow.down")
                        .font(.caption)
                }
                .buttonStyle(.borderless)
                .controlSize(.small)
                .help("Import Preset (.lcpreset)")
                .accessibilityLabel("Import Preset")
                .accessibilityIdentifier("presets.import")
                
                Spacer()
                
                Button(action: { showResetConfirmation = true }) {
                    Image(systemName: "arrow.counterclockwise")
                        .font(.caption)
                        .help("Reset default presets")
                }
                .buttonStyle(.borderless)
                .accessibilityLabel("Reset default presets")
                .alert("Reset Default Presets?", isPresented: $showResetConfirmation) {
                    Button("Cancel", role: .cancel) {}
                    Button("Reset Defaults", role: .destructive) {
                        presetManager.resetToDefaults()
                    }
                } message: {
                    Text("This restores built-in presets to factory settings while keeping custom presets unchanged.")
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
        }
    }
    
    // MARK: - Detail View (Native macOS Inspector Style)
    
    private func presetDetailView(_ preset: SavedPreset) -> some View {
        VStack(spacing: 0) {
            // Compact Header Bar
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .center, spacing: 10) {
                    presetHeaderTitleBlock(preset)
                    Spacer(minLength: AppTheme.Spacing.sm)
                    presetHeaderActions(preset)
                }

                VStack(alignment: .leading, spacing: AppTheme.Spacing.xs) {
                    presetHeaderTitleBlock(preset)

                    HStack(spacing: AppTheme.Spacing.xs + 2) {
                        presetPrimaryActionButtons(preset)
                        presetSecondaryActionButtons(preset)
                        Spacer(minLength: 0)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxWidth: AppTheme.Layout.readableDetailMaxWidth, alignment: .leading)
            .padding(.horizontal, AppTheme.Spacing.xl)
            .padding(.vertical, AppTheme.Spacing.headerBarVerticalPadding)
            .frame(maxWidth: .infinity, alignment: .center)
            .background(AppTheme.Colors.subtleSurface)
            
            AppDivider()
            
            // Queue Compatibility Banner (if files exist in queue)
            if !appState.droppedFiles.isEmpty {
                let urls = appState.droppedFiles.map { $0.url }
                let validation = presetManager.validator.validateBatch(preset: preset, urls: urls)
                let feedbackSuffix = applyFeedbackMessage.map { " — \($0)" } ?? ""
                
                AppInfoBanner(
                    style: validation.hasCompatibleFiles ? .success : .info,
                    message: validation.summary + feedbackSuffix,
                    icon: validation.hasCompatibleFiles ? "checkmark.circle.fill" : "info.circle",
                    actionTitle: validation.hasCompatibleFiles ? String(localized: "Apply to Queue") : nil,
                    onAction: validation.hasCompatibleFiles ? {
                        presetManager.apply(preset: preset, to: appState)
                        applyFeedbackMessage = String(localized: "Applied!")
                    } : nil
                )
                .frame(maxWidth: AppTheme.Layout.readableDetailMaxWidth)
                .padding(.horizontal, AppTheme.Spacing.xl)
                .padding(.top, AppTheme.Spacing.md)
                .frame(maxWidth: .infinity, alignment: .center)
            }
            
            ScrollView {
                VStack(alignment: .leading, spacing: AppTheme.Spacing.sectionSpacing) {
                    VStack(alignment: .leading, spacing: AppTheme.Spacing.sectionHeaderToCardSpacing) {
                        AppSectionHeader("Conversion")
                        AppCard {
                            VStack(spacing: AppTheme.Spacing.xs + 2) {
                                inspectorRow(
                                    title: "Output Target",
                                    value: "\(preset.targetFormat.displayName) (.\(preset.targetFormat.fileExtension))"
                                )
                                Divider()
                                inspectorRow(
                                    title: "Input Compatibility",
                                    value: compatibilityDescription(for: preset)
                                )
                                Divider()
                                inspectorRow(
                                    title: "Output Location",
                                    value: preset.outputDestinationPolicy.displayName
                                )
                                Divider()
                                inspectorRow(
                                    title: "File Naming",
                                    value: preset.outputNamingPolicy.displayName
                                )
                            }
                        }
                    }

                    VStack(alignment: .leading, spacing: AppTheme.Spacing.sectionHeaderToCardSpacing) {
                        AppSectionHeader("Options")
                        AppCard {
                            VStack(spacing: AppTheme.Spacing.xs + 2) {
                                inspectorRow(
                                    title: "Preserve Metadata",
                                    value: preset.options.preserveMetadata ? "Yes" : "No"
                                )
                                
                                if let q = preset.options.imageQuality {
                                    Divider()
                                    inspectorRow(
                                        title: "Image Quality",
                                        value: "\(Int(q * 100))%"
                                    )
                                }
                                
                                if preset.options.webpLossless {
                                    Divider()
                                    inspectorRow(
                                        title: "WebP Lossless",
                                        value: "Enabled"
                                    )
                                }
                                
                                if let dpi = preset.options.pdfDPI {
                                    Divider()
                                    inspectorRow(
                                        title: "PDF Rasterization",
                                        value: "\(Int(dpi)) DPI"
                                    )
                                }
                                
                                if let mq = preset.options.mediaQuality {
                                    Divider()
                                    inspectorRow(
                                        title: "Media Quality",
                                        value: mq.rawValue
                                    )
                                }
                            }
                        }
                    }
                }
                .frame(maxWidth: AppTheme.Layout.readableDetailMaxWidth)
                .padding(AppTheme.Spacing.xl)
                .frame(maxWidth: .infinity, alignment: .center)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
    
    @ViewBuilder
    private func presetHeaderTitleBlock(_ preset: SavedPreset) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(alignment: .center, spacing: AppTheme.Spacing.sm) {
                Text(preset.name)
                    .font(AppTheme.Typography.pageTitle)
                    .lineLimit(1)
                    .truncationMode(.tail)

                AppStatusBadge(text: preset.targetFormat.displayName, tint: AppTheme.Colors.accent)

                if preset.isBuiltIn {
                    AppStatusBadge(text: "Built-in", tint: .secondary)
                }
            }

            if let desc = preset.description, !desc.isEmpty {
                Text(desc)
                    .font(AppTheme.Typography.rowTitle)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    @ViewBuilder
    private func presetHeaderActions(_ preset: SavedPreset) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: AppTheme.Spacing.xs + 2) {
                presetPrimaryActionButtons(preset)
                presetSecondaryActionButtons(preset)
            }
            .fixedSize(horizontal: true, vertical: false)

            VStack(alignment: .trailing, spacing: AppTheme.Spacing.xs) {
                HStack(spacing: AppTheme.Spacing.xs + 2) {
                    presetPrimaryActionButtons(preset)
                }
                HStack(spacing: AppTheme.Spacing.xs + 2) {
                    presetSecondaryActionButtons(preset)
                }
            }
        }
    }

    @ViewBuilder
    private func presetPrimaryActionButtons(_ preset: SavedPreset) -> some View {
        if !preset.isBuiltIn {
            Button("Edit...") {
                presetToEdit = preset
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .fixedSize(horizontal: true, vertical: false)

            Button(role: .destructive) {
                presetToDelete = preset
                showDeleteConfirmation = true
            } label: {
                Image(systemName: "trash")
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .fixedSize(horizontal: true, vertical: false)
            .accessibilityLabel("Delete preset")
        }

        Button {
            presetManager.togglePinForQuickActions(id: preset.id)
        } label: {
            Label(
                preset.isPinnedForQuickActions ? String(localized: "Pinned") : String(localized: "Pin Quick Action"),
                systemImage: preset.isPinnedForQuickActions ? "pin.fill" : "pin"
            )
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
        .fixedSize(horizontal: true, vertical: false)
        .accessibilityIdentifier("presets.pinQuickAction")
        .help("Pin this preset to Finder Quick Actions")
    }

    @ViewBuilder
    private func presetSecondaryActionButtons(_ preset: SavedPreset) -> some View {
        Button("Duplicate") {
            if let dup = presetManager.duplicate(id: preset.id) {
                selectedPresetId = dup.id
            }
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
        .fixedSize(horizontal: true, vertical: false)

        Button {
            _ = WorkflowShareCoordinator.presentExportPresetPanel(for: preset, appState: appState)
        } label: {
            Label("Export...", systemImage: "square.and.arrow.up")
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
        .fixedSize(horizontal: true, vertical: false)
        .help("Export this preset as a .lcpreset file")
        .accessibilityIdentifier("presets.export")
    }

    private func inspectorRow(title: LocalizedStringKey, value: String) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(title)
                .font(AppTheme.Typography.rowTitle)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
            
            Spacer(minLength: 20)
            
            Text(value)
                .font(AppTheme.Typography.rowTitle)
                .foregroundStyle(.primary)
                .multilineTextAlignment(.trailing)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.vertical, 4)
    }
    
    // MARK: - Helpers
    
    private func compatibilityDescription(for preset: SavedPreset) -> String {
        if let source = preset.sourceConstraint {
            return "Only \(source.displayName)"
        }
        if let category = preset.sourceCategoryConstraint {
            return "All \(category.rawValue.capitalized) Files"
        }
        return "All Convertible Formats"
    }
}

// MARK: - Preset Row

struct PresetRow: View {
    let preset: SavedPreset
    var isSelected: Bool = false

    @Environment(\.backgroundProminence) private var backgroundProminence
    
    var body: some View {
        HStack(spacing: AppTheme.Spacing.sm) {
            Image(systemName: iconName(for: preset.targetFormat.category))
                .font(AppTheme.Typography.rowTitleMedium)
                .frame(width: 22, alignment: .center)
                .foregroundStyle(backgroundProminence == .increased ? Color.white : AppTheme.Colors.accent)
            
            VStack(alignment: .leading, spacing: 1) {
                Text(preset.name)
                    .font(isSelected ? AppTheme.Typography.rowTitleMedium : AppTheme.Typography.rowTitle)
                    .lineLimit(1)
                
                Text(preset.targetFormat.displayName)
                    .font(AppTheme.Typography.rowSubtitle)
                    .foregroundStyle(backgroundProminence == .increased ? Color.white.opacity(0.85) : .secondary)
                    .lineLimit(1)
            }
        }
        .padding(.vertical, 2)
    }
    
    private func iconName(for category: FormatCategory) -> String {
        switch category {
        case .image: return "photo"
        case .video: return "video"
        case .audio: return "music.note"
        case .document: return "doc.text"
        case .subtitle: return "captions.bubble"
        case .archive: return "archivebox"
        }
    }
}
