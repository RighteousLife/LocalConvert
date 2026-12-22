import SwiftUI
import AppKit
import UniformTypeIdentifiers

// MARK: - Folder Space Analyzer Sheet Controller

@MainActor
final class FolderSpaceAnalyzerSheetController: ObservableObject {
    static let shared = FolderSpaceAnalyzerSheetController()

    @Published var isPresented: Bool = false
    @Published var initialDirectoryURL: URL?

    init(isPresented: Bool = false, initialDirectoryURL: URL? = nil) {
        self.isPresented = isPresented
        self.initialDirectoryURL = initialDirectoryURL
    }

    func open(directoryURL: URL? = nil) {
        if let directoryURL {
            initialDirectoryURL = directoryURL
        }
        isPresented = true
    }

    func dismiss() {
        isPresented = false
    }
}

// MARK: - Folder Space Analyzer & Quick Cleanup Sheet View

struct FolderSpaceAnalyzerSheetView: View {
    enum ViewTab: String, CaseIterable, Identifiable {
        case cleanup = "Cleanup Candidates"
        case largest = "Largest Files"
        case categories = "By Category"

        var id: String { rawValue }

        var localizedTitle: String {
            switch self {
            case .cleanup: return String(localized: "Cleanup Candidates")
            case .largest: return String(localized: "Largest Files")
            case .categories: return String(localized: "By Category")
            }
        }
    }

    @ObservedObject var controller: FolderSpaceAnalyzerSheetController

    private let directoryPicker: (@MainActor () -> URL?)?
    private let destinationPicker: (@MainActor () -> URL?)?
    private let trashHandler: DuplicateFileScannerEngine.TrashHandler
    private let isEmbeddedInWorkspace: Bool

    @State private var selectedDirectoryURL: URL?
    @State private var includeSubdirectories: Bool = true
    @State private var selectedTab: ViewTab = .cleanup
    @State private var searchQuery: String = ""
    @State private var categoryFilter: FolderSpaceCategory? = nil
    @State private var isAnalyzing: Bool = false
    @State private var analysisResult: FolderSpaceAnalysisResult?
    @State private var selectedFileIDs: Set<String> = []
    @State private var statusBanner: String?
    @State private var errorMessage: String?
    @State private var isDropTargeted: Bool = false
    @State private var analyzeTask: Task<Void, Never>?
    private enum KPIStripTier: Equatable {
        case compact    // < 560
        case medium     // 560..<660
        case wide       // >= 660

        static func forWidth(_ width: CGFloat) -> KPIStripTier {
            if width >= 660 { return .wide }
            if width >= 560 { return .medium }
            return .compact
        }
    }

    @State private var kpiStripTier: KPIStripTier = .wide

    init(
        controller: FolderSpaceAnalyzerSheetController = .shared,
        directoryPicker: (@MainActor () -> URL?)? = nil,
        destinationPicker: (@MainActor () -> URL?)? = nil,
        trashHandler: @escaping DuplicateFileScannerEngine.TrashHandler = DuplicateFileScannerEngine.liveTrashHandler,
        isEmbeddedInWorkspace: Bool = false
    ) {
        self.controller = controller
        self.directoryPicker = directoryPicker
        self.destinationPicker = destinationPicker
        self.trashHandler = trashHandler
        self.isEmbeddedInWorkspace = isEmbeddedInWorkspace
        _selectedDirectoryURL = State(initialValue: controller.initialDirectoryURL)
    }

    private var activeEntries: [FolderSpaceFileEntry] {
        guard let analysisResult else { return [] }
        switch selectedTab {
        case .cleanup:
            return analysisResult.cleanupCandidates
        case .largest, .categories:
            return analysisResult.largestFiles
        }
    }

    private var filteredActiveEntries: [FolderSpaceFileEntry] {
        FolderSpaceAnalyzerEngine.filterEntries(
            activeEntries,
            query: searchQuery,
            category: categoryFilter
        )
    }

    private var selectedEntries: [FolderSpaceFileEntry] {
        guard let analysisResult else { return [] }
        var seen: Set<String> = []
        var items: [FolderSpaceFileEntry] = []
        for entry in (analysisResult.largestFiles + analysisResult.cleanupCandidates) {
            if selectedFileIDs.contains(entry.id), seen.insert(entry.id).inserted {
                items.append(entry)
            }
        }
        return items
    }

    private var selectedBytes: Int64 {
        selectedEntries.reduce(0) { $0 + $1.fileSize }
    }

    var body: some View {
        VStack(spacing: 0) {
            if !isEmbeddedInWorkspace {
                headerBar
                AppDivider()
            }
            controlsBar
            AppDivider()

            mainContentArea
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .onDrop(of: [.fileURL], isTargeted: $isDropTargeted) { providers in
                    handleFolderDrop(providers: providers)
                    return true
                }

            if let errorMessage {
                AppInfoBanner(
                    style: .error,
                    message: errorMessage,
                    onDismiss: { self.errorMessage = nil }
                )
                .frame(maxWidth: isEmbeddedInWorkspace ? AppTheme.Layout.readableWorkspaceMaxWidth : nil)
                .padding(.horizontal, AppTheme.Spacing.lg)
                .padding(.bottom, AppTheme.Spacing.sm)
                .frame(maxWidth: .infinity, alignment: .center)
            } else if let statusBanner {
                AppInfoBanner(
                    style: .success,
                    message: statusBanner,
                    onDismiss: { self.statusBanner = nil }
                )
                .frame(maxWidth: isEmbeddedInWorkspace ? AppTheme.Layout.readableWorkspaceMaxWidth : nil)
                .padding(.horizontal, AppTheme.Spacing.lg)
                .padding(.bottom, AppTheme.Spacing.sm)
                .frame(maxWidth: .infinity, alignment: .center)
            }

            AppDivider()
            footerBar
        }
        .frame(
            minWidth: isEmbeddedInWorkspace ? 0 : 660,
            idealWidth: isEmbeddedInWorkspace ? nil : 760,
            maxWidth: isEmbeddedInWorkspace ? .infinity : 800,
            minHeight: isEmbeddedInWorkspace ? 0 : 460,
            idealHeight: isEmbeddedInWorkspace ? nil : 520,
            maxHeight: isEmbeddedInWorkspace ? .infinity : 560
        )
        .appWorkspaceSurface()
        .onChange(of: controller.initialDirectoryURL) { _, newURL in
            if let newURL {
                selectedDirectoryURL = newURL
            }
        }
        .onDisappear {
            analyzeTask?.cancel()
            analyzeTask = nil
        }
        .onExitCommand {
            if !isEmbeddedInWorkspace {
                controller.dismiss()
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("folderAnalyzer.sheet")
    }

    // MARK: - Header & Controls

    private var headerBar: some View {
        HStack(spacing: AppTheme.Spacing.md) {
            ZStack {
                RoundedRectangle(cornerRadius: AppTheme.Radius.sm)
                    .fill(AppTheme.Colors.accentTint)
                    .frame(width: 32, height: 32)
                Image(systemName: "chart.pie.fill")
                    .font(AppTheme.Typography.sectionHeader)
                    .foregroundStyle(AppTheme.Colors.accent)
            }
            .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 2) {
                Text("Folder Space Analyzer & Cleanup")
                    .font(AppTheme.Typography.pageTitle)
                    .lineLimit(1)

                Text("Find largest files, reclaimable space, move extras to Trash, or copy-organize by type")
                    .font(AppTheme.Typography.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Spacer(minLength: AppTheme.Spacing.sm)

            if !isEmbeddedInWorkspace {
                Button("Done") {
                    controller.dismiss()
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .keyboardShortcut(.cancelAction)
                .accessibilityIdentifier("folderAnalyzer.doneButton")
            }
        }
        .padding(.horizontal, AppTheme.Spacing.lg)
        .padding(.vertical, AppTheme.Spacing.headerBarVerticalPadding)
    }

    private var controlsBar: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: AppTheme.Spacing.sm) {
                chooseFolderAndOptions
                Spacer(minLength: AppTheme.Spacing.xs)
                tabPickerControl
                analyzeButtonControl
            }

            VStack(alignment: .leading, spacing: AppTheme.Spacing.xs) {
                HStack(spacing: AppTheme.Spacing.sm) {
                    chooseFolderAndOptions
                    Spacer(minLength: AppTheme.Spacing.xs)
                    analyzeButtonControl
                }
                HStack(spacing: AppTheme.Spacing.sm) {
                    tabPickerControl
                    Spacer(minLength: 0)
                }
            }
        }
        .frame(maxWidth: isEmbeddedInWorkspace ? AppTheme.Layout.readableWorkspaceMaxWidth : nil, alignment: .leading)
        .padding(.horizontal, AppTheme.Spacing.lg)
        .padding(.vertical, AppTheme.Spacing.sm)
        .frame(maxWidth: .infinity, alignment: .center)
        .background(AppTheme.Colors.subtleSurface)
    }

    @ViewBuilder
    private var chooseFolderAndOptions: some View {
        Button {
            chooseFolder()
        } label: {
            Label(
                selectedDirectoryURL?.lastPathComponent ?? String(localized: "Choose Folder..."),
                systemImage: "folder"
            )
            .lineLimit(1)
            .truncationMode(.middle)
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
        .frame(minWidth: 110, maxWidth: 190, alignment: .leading)
        .help(selectedDirectoryURL?.path ?? String(localized: "Choose a folder to analyze disk usage"))
        .accessibilityIdentifier("folderAnalyzer.chooseFolderButton")

        Toggle("Subfolders", isOn: $includeSubdirectories)
            .toggleStyle(.checkbox)
            .font(AppTheme.Typography.caption)
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
            .disabled(isAnalyzing)
    }

    private var tabPickerControl: some View {
        AppSegmentedBar(
            "View:",
            selection: $selectedTab,
            controlSize: .small,
            accessibilityLabel: String(localized: "View:"),
            accessibilityIdentifier: "folderAnalyzer.tabPicker"
        ) {
            ForEach(ViewTab.allCases) { tab in
                Text(tab.localizedTitle)
                    .lineLimit(1)
                    .tag(tab)
            }
        }
        .fixedSize(horizontal: true, vertical: false)
    }

    private var analyzeButtonControl: some View {
        Button {
            startAnalysis()
        } label: {
            Label(
                isAnalyzing ? String(localized: "Analyzing...") : String(localized: "Analyze"),
                systemImage: "magnifyingglass"
            )
            .lineLimit(1)
        }
        .buttonStyle(.borderedProminent)
        .controlSize(.small)
        .fixedSize(horizontal: true, vertical: false)
        .disabled(selectedDirectoryURL == nil || isAnalyzing)
        .accessibilityIdentifier("folderAnalyzer.scanButton")
    }

    // MARK: - Main Content

    @ViewBuilder
    private var mainContentArea: some View {
        if isAnalyzing {
            VStack(spacing: AppTheme.Spacing.md) {
                ProgressView()
                    .controlSize(.large)
                Text("Calculating folder space and identifying cleanup candidates...")
                    .font(AppTheme.Typography.rowTitle)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if let result = analysisResult {
            VStack(spacing: 0) {
                summaryKPIStrip(for: result)
                AppDivider()

                if selectedTab == .categories {
                    categoryBreakdownList(result.categories)
                } else if filteredActiveEntries.isEmpty {
                    AppEmptyStateView(
                        icon: "checkmark.seal",
                        title: String(localized: "No Items Found"),
                        subtitle: !searchQuery.isEmpty || categoryFilter != nil
                            ? String(localized: "No analyzed files match the current search or category filter.")
                            : (selectedTab == .cleanup
                                ? String(localized: "No large, temporary, or stale cleanup candidates were found in this folder.")
                                : String(localized: "No regular files were found in this folder."))
                    )
                } else {
                    fileEntriesList(filteredActiveEntries)
                }
            }
        } else {
            AppEmptyStateView(
                icon: "folder.badge.questionmark",
                title: String(localized: "Analyze Folder Space"),
                subtitle: String(localized: "Drop a folder here or click Choose Folder to see largest files, temporary/stale space hogs, and organize copies by category."),
                isDropTargeted: isDropTargeted
            )
        }
    }

    private func summaryKPIStrip(for result: FolderSpaceAnalysisResult) -> some View {
        let singleKPIRow = kpiStripTier == .wide
        let singleFilterRow = kpiStripTier != .compact

        return VStack(alignment: .leading, spacing: AppTheme.Spacing.xs) {
            if singleKPIRow {
                HStack(spacing: AppTheme.Spacing.md) {
                    kpiPillsRow(for: result)
                    Spacer(minLength: 0)
                    activeFilterControls
                }
            } else {
                VStack(alignment: .leading, spacing: AppTheme.Spacing.xs) {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: AppTheme.Spacing.sm) {
                            kpiPillsRow(for: result)
                        }
                    }
                    activeFilterControls
                }
            }

            if selectedTab != .categories && !activeEntries.isEmpty {
                if singleFilterRow {
                    HStack(spacing: AppTheme.Spacing.sm) {
                        filterSearchControl
                        categoryFilterPicker
                        quickSelectMenu(for: result)
                    }
                } else {
                    VStack(alignment: .leading, spacing: AppTheme.Spacing.xs) {
                        filterSearchControl
                        HStack(spacing: AppTheme.Spacing.sm) {
                            categoryFilterPicker
                            Spacer(minLength: 0)
                            quickSelectMenu(for: result)
                        }
                    }
                }
            }
        }
        .frame(maxWidth: isEmbeddedInWorkspace ? AppTheme.Layout.readableWorkspaceMaxWidth : nil, alignment: .leading)
        .padding(.horizontal, AppTheme.Spacing.lg)
        .padding(.vertical, AppTheme.Spacing.sm)
        .frame(maxWidth: .infinity, alignment: .center)
        .onGeometryChange(for: KPIStripTier.self) { KPIStripTier.forWidth($0.size.width) } action: { tier in
            if kpiStripTier != tier {
                kpiStripTier = tier
            }
        }
    }

    private var filterSearchControl: some View {
        HStack(spacing: 5) {
            Image(systemName: "magnifyingglass")
                .font(AppTheme.Typography.rowSubtitle)
                .foregroundStyle(.secondary)
            TextField("Filter filename or path...", text: $searchQuery)
                .textFieldStyle(.plain)
                .font(AppTheme.Typography.rowSubtitle)
                .accessibilityIdentifier("folderAnalyzer.searchField")
            if !searchQuery.isEmpty {
                Button {
                    searchQuery = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(AppTheme.Typography.rowSubtitle)
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .help(String(localized: "Clear search"))
                .accessibilityLabel(String(localized: "Clear search"))
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(AppTheme.Colors.cardBackground, in: RoundedRectangle(cornerRadius: AppTheme.Radius.sm))
        .overlay(
            RoundedRectangle(cornerRadius: AppTheme.Radius.sm)
                .strokeBorder(AppTheme.Colors.cardBorder, lineWidth: 1)
        )
        .frame(minWidth: 160, maxWidth: .infinity)
    }

    private var categoryFilterPicker: some View {
        Picker("Type", selection: $categoryFilter) {
            Text("All Types").tag(FolderSpaceCategory?.none)
            ForEach(FolderSpaceCategory.allCases) { cat in
                Text(cat.localizedTitle).tag(FolderSpaceCategory?.some(cat))
            }
        }
        .labelsHidden()
        .controlSize(.small)
        .frame(width: 150)
        .accessibilityIdentifier("folderAnalyzer.categoryFilter")
    }

    private func quickSelectMenu(for result: FolderSpaceAnalysisResult) -> some View {
        Menu {
            ForEach(FolderCleanupSelectionPreset.allCases) { preset in
                Button(preset.localizedTitle) {
                    selectedFileIDs = FolderSpaceAnalyzerEngine.selectEntryIDs(in: result, preset: preset)
                }
            }
            Divider()
            Button(String(localized: "Select Filtered (\(filteredActiveEntries.count))")) {
                selectedFileIDs.formUnion(filteredActiveEntries.map(\.id))
            }
            Button(String(localized: "Clear Selection")) {
                selectedFileIDs.removeAll()
            }
        } label: {
            Label("Quick Select", systemImage: "checklist")
                .font(AppTheme.Typography.rowSubtitle)
                .lineLimit(1)
        }
        .controlSize(.small)
        .fixedSize(horizontal: true, vertical: false)
        .accessibilityIdentifier("folderAnalyzer.quickSelectMenu")
    }

    private func kpiPill(title: String, value: String, tint: Color) -> some View {
        HStack(spacing: 5) {
            Text(title)
                .font(AppTheme.Typography.rowSubtitle)
                .foregroundStyle(.secondary)
            Text(value)
                .font(AppTheme.Typography.badgeLabel)
                .foregroundStyle(tint)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 3)
        .background(AppTheme.Colors.subtleSurface, in: Capsule())
    }

    @ViewBuilder
    private func kpiPillsRow(for result: FolderSpaceAnalysisResult) -> some View {
        kpiPill(
            title: String(localized: "Total Size"),
            value: ByteCountFormatter.string(fromByteCount: result.totalBytes, countStyle: .file),
            tint: AppTheme.Colors.accent
        )
        kpiPill(
            title: String(localized: "Files"),
            value: "\(result.totalFileCount)",
            tint: .secondary
        )
        kpiPill(
            title: String(localized: "Reclaimable"),
            value: ByteCountFormatter.string(fromByteCount: result.reclaimableBytes, countStyle: .file),
            tint: result.reclaimableBytes > 0 ? AppTheme.Colors.warning : AppTheme.Colors.success
        )
    }

    @ViewBuilder
    private var activeFilterControls: some View {
        if !searchQuery.isEmpty || categoryFilter != nil {
            HStack(spacing: AppTheme.Spacing.sm) {
                Text(String(localized: "Showing \(filteredActiveEntries.count) of \(activeEntries.count)"))
                    .font(AppTheme.Typography.monoCaption)
                    .foregroundStyle(.secondary)
                Button("Clear Filters") {
                    searchQuery = ""
                    categoryFilter = nil
                }
                .buttonStyle(.borderless)
                .font(AppTheme.Typography.rowSubtitle)
                .accessibilityIdentifier("folderAnalyzer.clearFiltersButton")
            }
        }
    }

    private func categoryBreakdownList(_ categories: [FolderSpaceCategoryBreakdown]) -> some View {
        ScrollView {
            LazyVStack(spacing: AppTheme.Spacing.sm) {
                ForEach(categories) { item in
                    Button {
                        categoryFilter = item.category
                        selectedTab = .largest
                    } label: {
                        VStack(alignment: .leading, spacing: 5) {
                            HStack {
                                Label(item.category.localizedTitle, systemImage: item.category.systemImage)
                                    .font(AppTheme.Typography.rowTitleMedium)
                                Spacer()
                                Text("\(item.fileCount) · \(ByteCountFormatter.string(fromByteCount: item.totalBytes, countStyle: .file)) (\(Int((item.shareOfTotal * 100).rounded()))%)")
                                    .font(AppTheme.Typography.monoCaption)
                                    .foregroundStyle(.secondary)
                            }
                            GeometryReader { geo in
                                ZStack(alignment: .leading) {
                                    RoundedRectangle(cornerRadius: 4)
                                        .fill(AppTheme.Colors.subtleSurface)
                                    RoundedRectangle(cornerRadius: 4)
                                        .fill(AppTheme.Colors.accent)
                                        .frame(width: max(4, geo.size.width * CGFloat(item.shareOfTotal)))
                                }
                            }
                            .frame(height: 7)
                        }
                        .padding(AppTheme.Spacing.sm)
                        .background(AppTheme.Colors.cardBackground, in: RoundedRectangle(cornerRadius: AppTheme.Radius.sm))
                        .overlay(
                            RoundedRectangle(cornerRadius: AppTheme.Radius.sm)
                                .strokeBorder(AppTheme.Colors.cardBorder, lineWidth: 1)
                        )
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help(String(localized: "Inspect largest \(item.category.localizedTitle) files"))
                }
            }
            .frame(maxWidth: isEmbeddedInWorkspace ? AppTheme.Layout.readableWorkspaceMaxWidth : nil, alignment: .leading)
            .padding(AppTheme.Spacing.lg)
            .frame(maxWidth: .infinity, alignment: .center)
        }
    }

    private func fileEntriesList(_ entries: [FolderSpaceFileEntry]) -> some View {
        ScrollView {
            LazyVStack(spacing: AppTheme.Spacing.xs) {
                ForEach(entries) { entry in
                    let isSelected = selectedFileIDs.contains(entry.id)
                    HStack(spacing: AppTheme.Spacing.sm) {
                        Toggle("", isOn: Binding(
                            get: { isSelected },
                            set: { checked in
                                if checked {
                                    selectedFileIDs.insert(entry.id)
                                } else {
                                    selectedFileIDs.remove(entry.id)
                                }
                            }
                        ))
                        .labelsHidden()
                        .toggleStyle(.checkbox)

                        Image(systemName: entry.category.systemImage)
                            .font(AppTheme.Typography.rowSubtitle)
                            .foregroundStyle(.secondary)
                            .frame(width: 16)

                        VStack(alignment: .leading, spacing: 2) {
                            Text(entry.fileName)
                                .font(AppTheme.Typography.rowTitle)
                                .lineLimit(1)
                                .truncationMode(.middle)
                            Text(entry.cleanupReason.map { "\(entry.relativePath) · \($0)" } ?? entry.relativePath)
                                .font(AppTheme.Typography.rowSubtitle)
                                .foregroundStyle(entry.isCleanupCandidate ? AppTheme.Colors.warning : .secondary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }

                        Spacer(minLength: AppTheme.Spacing.xs)

                        Text(ByteCountFormatter.string(fromByteCount: entry.fileSize, countStyle: .file))
                            .font(AppTheme.Typography.monoCaption)
                            .foregroundStyle(.secondary)

                        Button {
                            NSWorkspace.shared.activateFileViewerSelecting([entry.url])
                        } label: {
                            Image(systemName: "magnifyingglass.circle")
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                        .help(String(localized: "Reveal in Finder"))
                        .accessibilityLabel(String(localized: "Reveal in Finder"))
                    }
                    .padding(.horizontal, AppTheme.Spacing.sm)
                    .padding(.vertical, 6)
                    .background(AppTheme.Colors.cardBackground, in: RoundedRectangle(cornerRadius: AppTheme.Radius.sm))
                    .overlay(
                        RoundedRectangle(cornerRadius: AppTheme.Radius.sm)
                            .strokeBorder(AppTheme.Colors.cardBorder, lineWidth: 1)
                    )
                }
            }
            .frame(maxWidth: isEmbeddedInWorkspace ? AppTheme.Layout.readableWorkspaceMaxWidth : nil, alignment: .leading)
            .padding(.horizontal, AppTheme.Spacing.lg)
            .padding(.vertical, AppTheme.Spacing.sm)
            .frame(maxWidth: .infinity, alignment: .center)
        }
    }

    // MARK: - Footer

    private var footerBar: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: AppTheme.Spacing.sm) {
                selectedCountSummary
                Spacer(minLength: AppTheme.Spacing.xs)
                footerActionButtons
            }

            VStack(alignment: .leading, spacing: AppTheme.Spacing.xs) {
                selectedCountSummary
                HStack(spacing: AppTheme.Spacing.sm) {
                    Spacer(minLength: 0)
                    footerActionButtons
                }
            }
        }
        .frame(maxWidth: isEmbeddedInWorkspace ? AppTheme.Layout.readableWorkspaceMaxWidth : nil, alignment: .leading)
        .padding(.horizontal, AppTheme.Spacing.lg)
        .padding(.vertical, AppTheme.Spacing.sm)
        .frame(maxWidth: .infinity, alignment: .center)
        .background(AppTheme.Colors.subtleSurface)
    }

    private var selectedCountSummary: some View {
        Group {
            if selectedEntries.isEmpty {
                Label("Originals untouched until you explicitly Trash selected items", systemImage: "lock.shield")
            } else {
                let bytesLabel = ByteCountFormatter.string(fromByteCount: selectedBytes, countStyle: .file)
                Text(String(localized: "\(selectedEntries.count) selected (\(bytesLabel))"))
            }
        }
        .font(AppTheme.Typography.caption)
        .foregroundStyle(.secondary)
        .lineLimit(1)
    }

    @ViewBuilder
    private var footerActionButtons: some View {
        Button {
            organizeSelectedByCopy()
        } label: {
            Label("Copy-Organize by Type...", systemImage: "folder.badge.plus")
                .lineLimit(1)
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
        .fixedSize(horizontal: true, vertical: false)
        .disabled(selectedEntries.isEmpty || isAnalyzing)
        .help(String(localized: "Copies selected files into categorized subfolders without deleting originals"))
        .accessibilityIdentifier("folderAnalyzer.organizeButton")

        Button(role: .destructive) {
            trashSelectedItems()
        } label: {
            Label("Move Selected to Trash", systemImage: "trash")
                .lineLimit(1)
        }
        .buttonStyle(.borderedProminent)
        .tint(AppTheme.Colors.error)
        .controlSize(.small)
        .fixedSize(horizontal: true, vertical: false)
        .disabled(selectedEntries.isEmpty || isAnalyzing)
        .accessibilityIdentifier("folderAnalyzer.trashButton")
    }

    // MARK: - Actions

    private func chooseFolder() {
        if let directoryPicker {
            if let url = directoryPicker() {
                selectedDirectoryURL = url
                errorMessage = nil
                statusBanner = nil
            }
            return
        }

        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = String(localized: "Analyze")
        if panel.runModal() == .OK, let url = panel.url {
            selectedDirectoryURL = url
            errorMessage = nil
            statusBanner = nil
        }
    }

    private func chooseDestinationDirectory() -> URL? {
        if let destinationPicker {
            return destinationPicker()
        }
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.directoryURL = selectedDirectoryURL
        panel.prompt = String(localized: "Copy Here")
        return panel.runModal() == .OK ? panel.url : nil
    }

    private func startAnalysis() {
        guard let dir = selectedDirectoryURL, !isAnalyzing else { return }
        analyzeTask?.cancel()
        isAnalyzing = true
        errorMessage = nil
        statusBanner = nil
        selectedFileIDs.removeAll()

        let includeSub = includeSubdirectories
        analyzeTask = Task {
            do {
                let result = try await FolderSpaceAnalyzerEngine.analyze(
                    directoryURL: dir,
                    includeSubdirectories: includeSub
                )
                guard !Task.isCancelled else { return }
                analysisResult = result
                selectedFileIDs = Set(result.cleanupCandidates.prefix(25).map(\.id))
                isAnalyzing = false
            } catch {
                guard !Task.isCancelled else { return }
                errorMessage = error.localizedDescription
                isAnalyzing = false
            }
        }
    }

    private func organizeSelectedByCopy() {
        let targets = selectedEntries
        guard !targets.isEmpty else { return }
        errorMessage = nil
        statusBanner = nil

        guard let destDir = chooseDestinationDirectory() else { return }
        do {
            let copyResult = try FolderSpaceAnalyzerEngine.organizeByCategoryCopy(
                entries: targets,
                destinationRoot: destDir
            )
            let sizeStr = ByteCountFormatter.string(fromByteCount: copyResult.totalCopiedBytes, countStyle: .file)
            statusBanner = String(localized: "Copied \(copyResult.copiedURLs.count) files (\(sizeStr)) into categorized folders.")
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func trashSelectedItems() {
        guard let result = analysisResult else { return }
        let urls = selectedEntries.map(\.url)
        guard !urls.isEmpty else { return }
        errorMessage = nil
        statusBanner = nil

        do {
            let trashResult = try FolderSpaceAnalyzerEngine.moveItemsToTrash(
                urls: urls,
                rootDirectory: result.rootDirectory,
                trashHandler: trashHandler
            )
            let trashedSet = Set(trashResult.trashedURLs.map(\.standardizedFileURL.path))
            selectedFileIDs.subtract(trashedSet)

            if !trashedSet.isEmpty {
                startAnalysis()
                let reclaimedStr = ByteCountFormatter.string(fromByteCount: trashResult.reclaimedBytes, countStyle: .file)
                statusBanner = String(localized: "Moved \(trashResult.trashedURLs.count) file(s) to Trash (\(reclaimedStr) reclaimed).")
            }
            if !trashResult.failures.isEmpty {
                errorMessage = trashResult.failures.map { "\($0.url.lastPathComponent): \($0.reason)" }.joined(separator: "\n")
            }
        } catch {
            errorMessage = error.localizedDescription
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
                                selectedDirectoryURL = url
                                errorMessage = nil
                                statusBanner = nil
                            }
                            return
                        }
                    }
                }
            }
        }
    }
}
