import SwiftUI
import AppKit
import UniformTypeIdentifiers

@MainActor
final class SettingsNavigationCoordinator: ObservableObject {
    static let shared = SettingsNavigationCoordinator()

    @Published var requestedTab: SettingsTabSelection? = nil
    @Published var requestedSectionID: SettingsSectionID? = nil
    @Published var diagnosticsExportPromptRequested: Bool = false

    func navigate(to tab: SettingsTabSelection, sectionID: SettingsSectionID? = nil) {
        requestedTab = tab
        requestedSectionID = sectionID
    }

    func openAdvancedDiagnostics() {
        requestedTab = .advanced
        requestedSectionID = .privacyDiagnostics
        diagnosticsExportPromptRequested = true
    }

    func consumeRequestedTab() -> SettingsTabSelection? {
        let tab = requestedTab
        requestedTab = nil
        return tab
    }

    func consumeRequestedSectionID() -> SettingsSectionID? {
        let section = requestedSectionID
        requestedSectionID = nil
        return section
    }
}

enum SettingsTabSelection: String, CaseIterable, Hashable, Identifiable, Sendable {
    case general = "General"
    case output = "Output"
    case automation = "Automation"
    case shortcuts = "Shortcuts"
    case advanced = "Advanced"

    var id: Self { self }

    var localizedTitle: String {
        localizedTitle(locale: .current)
    }

    func localizedTitle(locale: Locale) -> String {
        AppLocalization.string(rawValue, locale: locale)
    }

    var systemImage: String {
        switch self {
        case .general: return "gearshape"
        case .output: return "folder"
        case .automation: return "bell.badge"
        case .shortcuts: return "keyboard"
        case .advanced: return "slider.horizontal.3"
        }
    }
}

struct SettingsView: View {
    @ObservedObject private var navigationCoordinator = SettingsNavigationCoordinator.shared
    @Environment(\.locale) private var locale
    @State private var tabMountState: SettingsTabMountState
    @State private var searchQuery: String
    @State private var isCompactSearchExpanded: Bool = false
    @State private var pendingScrollSectionID: SettingsSectionID? = nil
    @State private var highlightedSectionID: SettingsSectionID? = nil
    @State private var showingLicensesSheet = false
    @State private var showingFormatsSheet = false

    init(initialTab: SettingsTabSelection = .general, initialSearchQuery: String = "") {
        _tabMountState = State(initialValue: SettingsTabMountState(initialTab: initialTab))
        _searchQuery = State(initialValue: initialSearchQuery)
    }

    private var selectedTabBinding: Binding<SettingsTabSelection> {
        Binding(
            get: { tabMountState.selectedTab },
            set: { newTab in
                var transaction = Transaction()
                transaction.animation = nil
                withTransaction(transaction) {
                    tabMountState.select(newTab)
                    highlightedSectionID = nil
                }
            }
        )
    }

    private var trimmedSearchQuery: String {
        searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var searchResults: [SettingsSearchEntry] {
        SettingsSearchIndex.search(trimmedSearchQuery, locale: locale)
    }

    var body: some View {
        VStack(spacing: 0) {
            SettingsPinnedHeaderBar(
                selectedTab: selectedTabBinding,
                searchQuery: $searchQuery,
                isCompactSearchExpanded: $isCompactSearchExpanded,
                locale: locale
            )

            let mountedTabs = SettingsTabSelection.allCases.filter { tabMountState.isMounted($0) }
            let selectedMountedIndex = mountedTabs.firstIndex(of: tabMountState.selectedTab) ?? 0
            SettingsTabHostLayout(selectedIndex: selectedMountedIndex) {
                ForEach(mountedTabs) { tab in
                    let isSelected = (tabMountState.selectedTab == tab)
                    settingsTabForm(for: tab)
                        .opacity(isSelected ? 1 : 0)
                        .allowsHitTesting(isSelected)
                        .accessibilityHidden(!isSelected)
                        .zIndex(isSelected ? 1 : 0)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .clipped()
            .transaction { $0.animation = nil }
            .accessibilityIdentifier("settings.tabView")
            .overlay(alignment: .top) {
                if !trimmedSearchQuery.isEmpty || isCompactSearchExpanded {
                    SettingsSearchOverlayView(
                        searchQuery: $searchQuery,
                        isCompactSearchExpanded: $isCompactSearchExpanded,
                        matches: searchResults,
                        locale: locale,
                        onSelect: selectSearchResult
                    )
                }
            }
        }
        .frame(minWidth: 460, maxWidth: .infinity, minHeight: 420, maxHeight: .infinity, alignment: .top)
        .appWorkspaceSurface()
        .navigationTitle("Settings")
        .task {
            syncNavigationRequest()
        }
        .onChange(of: navigationCoordinator.requestedTab) { _, _ in
            syncNavigationRequest()
        }
        .onChange(of: navigationCoordinator.requestedSectionID) { _, _ in
            syncNavigationRequest()
        }
        .task(id: highlightedSectionID) {
            guard let activeHighlight = highlightedSectionID else { return }
            try? await Task.sleep(for: .seconds(1.8))
            guard !Task.isCancelled, highlightedSectionID == activeHighlight else { return }
            highlightedSectionID = nil
        }
        .sheet(isPresented: $showingLicensesSheet) {
            LicensesSheetView(isPresented: $showingLicensesSheet)
                .appPreferredColorScheme()
        }
        .sheet(isPresented: $showingFormatsSheet) {
            SupportedFormatsView(isPresented: $showingFormatsSheet)
                .appPreferredColorScheme()
        }
    }

    @ViewBuilder
    private func settingsTabForm(for tab: SettingsTabSelection) -> some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: AppTheme.Spacing.sectionSpacing) {
                    tabFormContent(for: tab)
                }
                .frame(maxWidth: AppTheme.Layout.contentColumnMaxWidth, alignment: .leading)
                .padding(.top, AppTheme.Spacing.scrollContentTopPadding)
                .padding(.bottom, AppTheme.Spacing.xxl)
                .padding(.horizontal, AppTheme.Spacing.lg)
                .frame(maxWidth: .infinity, alignment: .top)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .onAppear {
                scrollIfNeeded(for: tab, proxy: proxy)
            }
            .onChange(of: pendingScrollSectionID) { _, _ in
                scrollIfNeeded(for: tab, proxy: proxy)
            }
            .onChange(of: tabMountState.selectedTab) { _, _ in
                scrollIfNeeded(for: tab, proxy: proxy)
            }
        }
    }

    @ViewBuilder
    private func tabFormContent(for tab: SettingsTabSelection) -> some View {
        switch tab {
        case .general:
            GeneralSettingsSection(
                sectionID: SettingsSectionID.general.rawValue,
                isHighlighted: highlightedSectionID == .general
            )
            SidebarSettingsContainer(
                sectionID: SettingsSectionID.sidebar.rawValue,
                isHighlighted: highlightedSectionID == .sidebar
            )
            UpdatesSettingsSection(
                sectionID: SettingsSectionID.updates.rawValue,
                isHighlighted: highlightedSectionID == .updates
            )
            AboutSettingsSection(
                showingLicensesSheet: $showingLicensesSheet,
                showingFormatsSheet: $showingFormatsSheet,
                sectionID: SettingsSectionID.about.rawValue,
                isHighlighted: highlightedSectionID == .about
            )

        case .output:
            OutputFilesSettingsSection(
                sectionID: SettingsSectionID.outputFiles.rawValue,
                isHighlighted: highlightedSectionID == .outputFiles
            )
            SettingsSectionContainer(
                title: "Output Filename Template",
                sectionID: SettingsSectionID.filenameTemplate.rawValue,
                isHighlighted: highlightedSectionID == .filenameTemplate
            ) {
                FilenameTemplateBuilderView()
            }
            ConversionDefaultsSettingsSection(
                sectionID: SettingsSectionID.conversionDefaults.rawValue,
                isHighlighted: highlightedSectionID == .conversionDefaults
            )
            OfficeConversionSettingsSection(
                sectionID: SettingsSectionID.officeConversion.rawValue,
                isHighlighted: highlightedSectionID == .officeConversion
            )

        case .automation:
            NotificationsSettingsSection(
                sectionID: SettingsSectionID.notifications.rawValue,
                isHighlighted: highlightedSectionID == .notifications
            )
            JobsHistorySettingsSection(
                sectionID: SettingsSectionID.jobsHistory.rawValue,
                isHighlighted: highlightedSectionID == .jobsHistory
            )
            AppleShortcutsSettingsSection(
                sectionID: SettingsSectionID.appleShortcuts.rawValue,
                isHighlighted: highlightedSectionID == .appleShortcuts
            )

        case .shortcuts:
            GlobalHotkeysSettingsSection(
                sectionID: SettingsSectionID.globalHotkeys.rawValue,
                isHighlighted: highlightedSectionID == .globalHotkeys
            )
            KeyboardShortcutsSettingsSection(
                sectionID: SettingsSectionID.keyboardShortcuts.rawValue,
                isHighlighted: highlightedSectionID == .keyboardShortcuts
            )

        case .advanced:
            PerformanceSettingsSection(
                sectionID: SettingsSectionID.performance.rawValue,
                isHighlighted: highlightedSectionID == .performance
            )
            UndoEditingHistorySettingsSection(
                sectionID: SettingsSectionID.undoEditingHistory.rawValue,
                isHighlighted: highlightedSectionID == .undoEditingHistory
            )
            TerminalCLISettingsSection(
                sectionID: SettingsSectionID.terminalCLI.rawValue,
                isHighlighted: highlightedSectionID == .terminalCLI
            )
            PrivacyDiagnosticsSettingsSection(
                sectionID: SettingsSectionID.privacyDiagnostics.rawValue,
                isHighlighted: highlightedSectionID == .privacyDiagnostics
            )
            ResetDefaultsSettingsSection(
                sectionID: SettingsSectionID.resetDefaults.rawValue,
                isHighlighted: highlightedSectionID == .resetDefaults
            )
        }
    }

    private func selectSearchResult(_ entry: SettingsSearchEntry) {
        var transaction = Transaction()
        transaction.animation = nil
        withTransaction(transaction) {
            tabMountState.select(entry.tab)
            pendingScrollSectionID = entry.sectionID
            highlightedSectionID = entry.sectionID
            searchQuery = ""
            isCompactSearchExpanded = false
        }
    }

    private func syncNavigationRequest() {
        let targetTab = navigationCoordinator.consumeRequestedTab()
        let targetSection = navigationCoordinator.consumeRequestedSectionID()
        guard targetTab != nil || targetSection != nil else { return }

        var transaction = Transaction()
        transaction.animation = nil
        withTransaction(transaction) {
            if let targetTab {
                tabMountState.select(targetTab)
            }
            if let targetSection {
                pendingScrollSectionID = targetSection
                highlightedSectionID = targetSection
            }
        }
    }

    private func scrollIfNeeded(for tab: SettingsTabSelection, proxy: ScrollViewProxy) {
        guard tabMountState.selectedTab == tab, let target = pendingScrollSectionID else { return }
        pendingScrollSectionID = nil
        DispatchQueue.main.async {
            var transaction = Transaction()
            transaction.animation = nil
            withTransaction(transaction) {
                proxy.scrollTo(target.rawValue, anchor: .top)
            }
        }
    }
}

// MARK: - Settings Pinned Header & Search Overlay

/// Keeps visited Settings tabs mounted (preserving M39 zero-stutter switching) while passing
/// a constant frozen size proposal to hidden tabs so window resize/zoom never re-runs
/// `StackLayout` or `ScrollView` layout across inactive tabs.
private struct SettingsTabHostLayout: Layout {
    let selectedIndex: Int

    struct Cache {
        var lastVisibleSize: CGSize = CGSize(width: AppTheme.Layout.contentColumnMaxWidth, height: 600)
    }

    func makeCache(subviews: Subviews) -> Cache {
        Cache()
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) -> CGSize {
        let size = proposal.replacingUnspecifiedDimensions(by: cache.lastVisibleSize)
        if size.width > 0, size.height > 0 {
            cache.lastVisibleSize = size
        }
        return size
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) {
        let liveSize = bounds.size
        if liveSize.width > 0, liveSize.height > 0 {
            cache.lastVisibleSize = liveSize
        }
        let liveProposal = ProposedViewSize(liveSize)
        let frozenProposal = ProposedViewSize(width: AppTheme.Layout.contentColumnMaxWidth, height: 600)
        for (index, subview) in subviews.enumerated() {
            if index == selectedIndex {
                subview.place(at: bounds.origin, anchor: .topLeading, proposal: liveProposal)
            } else {
                subview.place(at: bounds.origin, anchor: .topLeading, proposal: frozenProposal)
            }
        }
    }
}

private struct SettingsPinnedHeaderBar: View {
    @Binding var selectedTab: SettingsTabSelection
    @Binding var searchQuery: String
    @Binding var isCompactSearchExpanded: Bool
    let locale: Locale

    @Environment(\.windowTransitionState) private var windowTransitionState
    @State private var showsInlineSearchField: Bool = false
    @State private var pendingInlineSearchField: Bool? = nil

    var body: some View {
        AppWorkspaceHeader(
            maxContentWidth: AppTheme.Layout.contentColumnMaxWidth,
            showsDivider: true
        ) {
            HStack(spacing: AppTheme.Spacing.md) {
                AppSegmentedBar(
                    "Settings",
                    selection: $selectedTab,
                    controlSize: .regular,
                    accessibilityIdentifier: "settings.tabPicker"
                ) {
                    ForEach(SettingsTabSelection.allCases) { tab in
                        Text(tab.localizedTitle(locale: locale))
                            .lineLimit(1)
                            .tag(tab)
                            .accessibilityIdentifier("settings.tab.\(tab.rawValue.lowercased())")
                    }
                }
                .frame(minWidth: 0)

                Spacer(minLength: AppTheme.Spacing.sm)

                if showsInlineSearchField {
                    SettingsSearchField(
                        searchQuery: $searchQuery,
                        onDismiss: {
                            searchQuery = ""
                            isCompactSearchExpanded = false
                        }
                    )
                    .frame(width: 200)
                } else {
                    Button {
                        if isCompactSearchExpanded && searchQuery.isEmpty {
                            isCompactSearchExpanded = false
                        } else {
                            isCompactSearchExpanded = true
                        }
                    } label: {
                        Image(systemName: isCompactSearchExpanded || !searchQuery.isEmpty ? "xmark" : "magnifyingglass")
                            .font(.system(size: 12, weight: .medium))
                            .frame(width: 16, height: 16)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.regular)
                    .help(AppLocalization.string("Search settings...", locale: locale))
                    .accessibilityLabel(AppLocalization.string("Search settings", locale: locale))
                    .accessibilityIdentifier("settings.searchToggle")
                }
            }
        }
        .transaction { transaction in
            if windowTransitionState.isTransitioning {
                transaction.animation = nil
            }
        }
        .background {
            Color.clear
                .onGeometryChange(for: Bool.self) { $0.size.width >= 720 } action: { isWide in
                    if windowTransitionState.isTransitioning {
                        pendingInlineSearchField = isWide
                        return
                    }
                    applyInlineSearchField(isWide)
                }
            #if DEBUG
            SettingsHeaderBoundsProbe()
            #endif
        }
        .onWindowTransitionEnd {
            if let pending = pendingInlineSearchField {
                pendingInlineSearchField = nil
                applyInlineSearchField(pending)
            }
        }
    }

    private func applyInlineSearchField(_ isWide: Bool) {
        guard showsInlineSearchField != isWide else { return }
        #if DEBUG
        UIResizeInstrumentation.settingsHeaderBreakpointFlipCount += 1
        #endif
        var transaction = Transaction()
        transaction.animation = nil
        withTransaction(transaction) {
            showsInlineSearchField = isWide
            if isWide {
                isCompactSearchExpanded = false
            }
        }
    }
}

private struct SettingsSearchField: View {
    @Binding var searchQuery: String
    let onDismiss: () -> Void

    var body: some View {
        HStack(spacing: AppTheme.Spacing.xs + 2) {
            Image(systemName: "magnifyingglass")
                .font(.caption)
                .foregroundStyle(.secondary)

            TextField("Search settings...", text: $searchQuery)
                .textFieldStyle(.plain)
                .font(AppTheme.Typography.subheadline)
                .accessibilityIdentifier("settings.searchField")

            if !searchQuery.isEmpty {
                Button {
                    searchQuery = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Clear settings search")
                .accessibilityIdentifier("settings.searchClear")
            }
        }
        .padding(.horizontal, AppTheme.Spacing.sm)
        .padding(.vertical, AppTheme.Spacing.xs + 1)
        .background(AppTheme.Colors.cardBackground)
        .clipShape(RoundedRectangle(cornerRadius: AppTheme.Radius.sm))
        .overlay {
            RoundedRectangle(cornerRadius: AppTheme.Radius.sm)
                .strokeBorder(AppTheme.Colors.cardBorder, lineWidth: 1)
        }
        .onExitCommand(perform: onDismiss)
    }
}

private struct SettingsSearchOverlayView: View {
    @Binding var searchQuery: String
    @Binding var isCompactSearchExpanded: Bool
    let matches: [SettingsSearchEntry]
    let locale: Locale
    let onSelect: (SettingsSearchEntry) -> Void

    @State private var isWideLayout: Bool = true

    private var trimmedQuery: String {
        searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if !isWideLayout {
                HStack(spacing: AppTheme.Spacing.sm) {
                    SettingsSearchField(
                        searchQuery: $searchQuery,
                        onDismiss: {
                            searchQuery = ""
                            isCompactSearchExpanded = false
                        }
                    )

                    Button("Done") {
                        searchQuery = ""
                        isCompactSearchExpanded = false
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .fixedSize(horizontal: true, vertical: false)
                }
                .padding(AppTheme.Spacing.sm)

                if !trimmedQuery.isEmpty {
                    AppDivider()
                }
            }

            if !trimmedQuery.isEmpty {
                if matches.isEmpty {
                    HStack(spacing: AppTheme.Spacing.sm) {
                        Image(systemName: "magnifyingglass")
                            .foregroundStyle(.secondary)
                        Text("No matching settings found")
                            .font(AppTheme.Typography.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                } else if matches.count <= 4 {
                    searchResultsRows(matches)
                } else {
                    ScrollView {
                        searchResultsRows(matches)
                    }
                    .frame(maxHeight: 280)
                }
            }
        }
        .frame(width: isWideLayout ? 460 : nil)
        .frame(maxWidth: isWideLayout ? 460 : .infinity, alignment: .leading)
        .background(AppTheme.Colors.cardBackground)
        .clipShape(RoundedRectangle(cornerRadius: AppTheme.Radius.md))
        .overlay {
            RoundedRectangle(cornerRadius: AppTheme.Radius.md)
                .strokeBorder(AppTheme.Colors.cardBorder, lineWidth: 1)
        }
        .compositingGroup()
        .shadow(color: Color.black.opacity(0.16), radius: 12, x: 0, y: 6)
        .accessibilityIdentifier("settings.searchResults")
        .frame(
            maxWidth: AppTheme.Layout.contentColumnMaxWidth,
            alignment: isWideLayout ? .topTrailing : .top
        )
        .padding(.top, AppTheme.Spacing.sm)
        .padding(.horizontal, AppTheme.Spacing.lg)
        .frame(maxWidth: .infinity, alignment: .top)
        .onGeometryChange(for: Bool.self) { $0.size.width >= 720 } action: { isWide in
            if isWideLayout != isWide {
                isWideLayout = isWide
            }
        }
    }

    @ViewBuilder
    private func searchResultsRows(_ matches: [SettingsSearchEntry]) -> some View {
        VStack(spacing: 0) {
            ForEach(Array(matches.enumerated()), id: \.element.id) { index, entry in
                if index > 0 {
                    Divider()
                        .overlay(AppTheme.Colors.divider)
                }
                Button {
                    onSelect(entry)
                } label: {
                    HStack(spacing: AppTheme.Spacing.sm) {
                        Image(systemName: entry.systemImage)
                            .font(AppTheme.Typography.subheadline)
                            .foregroundStyle(.secondary)
                            .frame(width: 20, alignment: .center)

                        VStack(alignment: .leading, spacing: 2) {
                            Text(entry.localizedTitle(locale: locale))
                                .font(AppTheme.Typography.subheadline.weight(.medium))
                                .foregroundStyle(.primary)
                                .lineLimit(1)
                                .truncationMode(.tail)

                            Text(entry.localizedSubtitle(locale: locale))
                                .font(AppTheme.Typography.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .truncationMode(.tail)
                        }

                        Spacer(minLength: AppTheme.Spacing.sm)

                        Text(entry.tab.localizedTitle(locale: locale))
                            .font(AppTheme.Typography.badge)
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, AppTheme.Spacing.xs + 2)
                            .padding(.vertical, 2)
                            .background(AppTheme.Colors.neutralTint)
                            .clipShape(RoundedRectangle(cornerRadius: AppTheme.Radius.xs))
                            .fixedSize(horizontal: true, vertical: false)
                    }
                    .padding(.horizontal, AppTheme.Spacing.md)
                    .padding(.vertical, AppTheme.Spacing.sm)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("settings.searchResult.\(entry.id)")
            }
        }
    }
}

// MARK: - Modular Settings Sections

private struct GeneralSettingsSection: View {
    let sectionID: String
    let isHighlighted: Bool

    init(sectionID: String, isHighlighted: Bool) {
        self.sectionID = sectionID
        self.isHighlighted = isHighlighted
    }

    @Environment(\.locale) private var locale

    @FilteredAppStorage("settings.appearanceMode", store: AppStoragePaths.userDefaults)
    private var appearanceModeRaw: String = AppearanceMode.system.rawValue

    @FilteredAppStorage("settings.showInDock", store: AppStoragePaths.userDefaults)
    private var showInDock: Bool = true

    @FilteredAppStorage("settings.showMenuBarExtra", store: AppStoragePaths.userDefaults)
    private var showMenuBarExtra: Bool = true

    @FilteredAppStorage("settings.keepAppOpenAfterConversion", store: AppStoragePaths.userDefaults)
    private var keepAppOpenAfterConversion: Bool = true

    @FilteredAppStorage("settings.dropShelfEnabled", store: AppStoragePaths.userDefaults)
    private var dropShelfEnabled: Bool = false

    @FilteredAppStorage("settings.audioAutoPauseArbitration", store: AppStoragePaths.userDefaults)
    private var audioAutoPauseArbitration: Bool = true

    private var appearanceModeBinding: Binding<AppearanceMode> {
        Binding(
            get: { AppearanceMode(rawValue: appearanceModeRaw) ?? .system },
            set: { AppSettings.shared.appearanceMode = $0 }
        )
    }

    private var visibilityModeBinding: Binding<ApplicationVisibilityMode> {
        Binding(
            get: { ApplicationVisibilityMode(showInDock: showInDock, showInMenuBar: showMenuBarExtra) },
            set: { AppSettings.shared.applicationVisibilityMode = $0 }
        )
    }

    var body: some View {
        SettingsSectionContainer(
            title: "Appearance & Behavior",
            sectionID: sectionID,
            isHighlighted: isHighlighted
        ) {
            SettingsLabeledRow("Appearance Theme") {
                SettingsPopUpPicker(
                    selection: appearanceModeBinding,
                    options: AppearanceMode.allCases.map {
                        SettingsPopUpOption(value: $0, title: AppLocalization.string($0.rawValue, locale: locale))
                    },
                    accessibilityLabel: AppLocalization.string("Appearance Theme", locale: locale)
                )
                .frame(width: AppTheme.Layout.settingsPickerWidth)
            }

            SettingsRowDivider()

            VStack(alignment: .leading, spacing: AppTheme.Spacing.xs) {
                ApplicationVisibilitySelector(selection: visibilityModeBinding)

                if visibilityModeBinding.wrappedValue == .neither {
                    let guidance = String(localized: String.LocalizationValue(AppLifecycleManager.bothIconsHiddenGuidance))
                    AppInfoBanner(
                        style: .info,
                        message: guidance,
                        icon: "eye.slash.fill"
                    )
                    .padding(.top, AppTheme.Spacing.xxs)
                    .accessibilityLabel(String(localized: "Both Dock and Menu Bar icons hidden notice. \(guidance)"))
                }
            }

            SettingsRowDivider()

            SettingsToggleRow(
                "Keep app running when all windows are closed",
                isOn: Binding(
                    get: { keepAppOpenAfterConversion },
                    set: { newValue in
                        keepAppOpenAfterConversion = newValue
                        AppSettings.shared.keepAppOpenAfterConversion = newValue
                    }
                ),
                accessibilityLabel: String(localized: "Keep app running when windows closed")
            )

            SettingsRowDivider()

            SettingsToggleRow(
                "Show Floating Drop Shelf",
                isOn: Binding(
                    get: { dropShelfEnabled },
                    set: { newValue in
                        dropShelfEnabled = newValue
                        AppSettings.shared.dropShelfEnabled = newValue
                        if let appState = AppState.shared {
                            DropShelfPanelController.shared.syncVisibility(enabled: newValue, appState: appState)
                        }
                    }
                ),
                accessibilityIdentifier: "settings.dropShelf.enabled",
                accessibilityLabel: String(localized: "Show Floating Drop Shelf"),
                accessibilityHint: String(localized: "Shows an always-on-top drop shelf for pinned presets and automation pipelines")
            )

            SettingsRowDivider()

            SettingsToggleRow(
                "Automatically pause other audio transport when playback starts",
                isOn: Binding(
                    get: { audioAutoPauseArbitration },
                    set: {
                        audioAutoPauseArbitration = $0
                        AppSettings.shared.audioAutoPauseArbitration = $0
                    }
                ),
                accessibilityIdentifier: "audioworkspace.settings.auto_pause_toggle",
                accessibilityLabel: String(localized: "Automatically pause other audio transport when playback starts"),
                accessibilityHint: String(localized: "Pauses the Audio Library Player when Audio Editor plays, and vice versa, without losing queue or edit state")
            )
        }
    }
}

private struct SidebarSettingsContainer: View {
    let sectionID: String
    let isHighlighted: Bool

    init(sectionID: String, isHighlighted: Bool) {
        self.sectionID = sectionID
        self.isHighlighted = isHighlighted
    }

    @FilteredAppStorage("settings.hiddenSidebarTabIDsJSON", store: AppStoragePaths.userDefaults)
    private var hiddenSidebarTabIDsJSON: String = "[]"

    @FilteredAppStorage("settings.sidebarTabOrderJSON", store: AppStoragePaths.userDefaults)
    private var sidebarTabOrderJSON: String = "[]"

    @FilteredAppStorage("settings.hiddenSidebarSubCategoriesJSON", store: AppStoragePaths.userDefaults)
    private var hiddenSidebarSubCategoriesJSON: String = "{}"

    @State private var cachedConfiguration: SidebarConfiguration = SidebarConfiguration()

    private func reloadCachedConfiguration() {
        cachedConfiguration = SidebarConfiguration(
            orderedTabIDs: AppSettings.decodeSidebarTabOrder(from: sidebarTabOrderJSON),
            hiddenTabIDs: AppSettings.decodeHiddenSidebarTabIDs(from: hiddenSidebarTabIDsJSON),
            hiddenSubCategoryIDs: SidebarConfiguration.decodeHiddenSubCategoryIDs(from: hiddenSidebarSubCategoriesJSON)
        )
    }

    private var configurationBinding: Binding<SidebarConfiguration> {
        Binding(
            get: { cachedConfiguration },
            set: { newValue in
                let sanitized = newValue.sanitized()
                cachedConfiguration = sanitized
                sidebarTabOrderJSON = AppSettings.encodeStringArray(sanitized.orderedTabIDs)
                hiddenSidebarTabIDsJSON = AppSettings.encodeStringArray(Array(sanitized.hiddenTabIDs).sorted())
                hiddenSidebarSubCategoriesJSON = SidebarConfiguration.encodeHiddenSubCategoryIDs(sanitized.hiddenSubCategoryIDs)
                if AppSettings.shared.defaults === AppStoragePaths.userDefaults {
                    AppSettings.shared.sidebarConfiguration = sanitized
                }
            }
        )
    }

    var body: some View {
        SidebarCustomizationSettingsSection(
            configuration: configurationBinding,
            sectionID: sectionID,
            isHighlighted: isHighlighted,
            onReset: {
                let reset = SidebarConfiguration()
                cachedConfiguration = reset
                sidebarTabOrderJSON = "[]"
                hiddenSidebarTabIDsJSON = "[]"
                hiddenSidebarSubCategoriesJSON = "{}"
                if AppSettings.shared.defaults === AppStoragePaths.userDefaults {
                    AppSettings.shared.resetSidebarConfiguration()
                }
            },
            onShowWelcomeGuide: {
                OnboardingController.shared.present()
            }
        )
        .onAppear { reloadCachedConfiguration() }
        .onChange(of: sidebarTabOrderJSON) { _, _ in reloadCachedConfiguration() }
        .onChange(of: hiddenSidebarTabIDsJSON) { _, _ in reloadCachedConfiguration() }
        .onChange(of: hiddenSidebarSubCategoriesJSON) { _, _ in reloadCachedConfiguration() }
    }
}

private struct OutputFilesSettingsSection: View {
    let sectionID: String
    let isHighlighted: Bool

    init(sectionID: String, isHighlighted: Bool) {
        self.sectionID = sectionID
        self.isHighlighted = isHighlighted
    }

    @Environment(\.locale) private var locale

    @FilteredAppStorage("settings.defaultOutputLocation", store: AppStoragePaths.userDefaults)
    private var defaultOutputLocationRaw: String = DefaultOutputLocation.sameFolder.rawValue

    @FilteredAppStorage("settings.customOutputDirectoryPath", store: AppStoragePaths.userDefaults)
    private var customOutputDirectoryPath: String = ""

    @FilteredAppStorage("settings.existingFileHandling", store: AppStoragePaths.userDefaults)
    private var existingFileHandlingRaw: String = ExistingFileHandling.createUnique.rawValue

    @FilteredAppStorage("settings.afterConversionAction", store: AppStoragePaths.userDefaults)
    private var afterConversionActionRaw: String = AfterConversionAction.revealInFinder.rawValue

    @FilteredAppStorage("settings.preserveFolderStructure", store: AppStoragePaths.userDefaults)
    private var preserveFolderStructure: Bool = false

    @FilteredAppStorage("settings.preserveFileTimestampsAndTags", store: AppStoragePaths.userDefaults)
    private var preserveFileTimestampsAndTags: Bool = true

    @FilteredAppStorage("settings.moveOriginalsToTrashAfterSuccess", store: AppStoragePaths.userDefaults)
    private var moveOriginalsToTrashAfterSuccess: Bool = false

    private var defaultOutputLocationBinding: Binding<DefaultOutputLocation> {
        Binding(
            get: { DefaultOutputLocation(rawValue: defaultOutputLocationRaw) ?? .sameFolder },
            set: { newValue in
                AppSettings.shared.defaultOutputLocation = newValue
                let mapped = newValue.outputLocation
                AppState.shared?.outputLocation = mapped
                OutputManager.savePreferences(location: mapped, customDirectory: AppSettings.shared.customOutputDirectory)
            }
        )
    }

    private var existingFileHandlingBinding: Binding<ExistingFileHandling> {
        Binding(
            get: { ExistingFileHandling(rawValue: existingFileHandlingRaw) ?? .createUnique },
            set: { AppSettings.shared.existingFileHandling = $0 }
        )
    }

    private var afterConversionActionBinding: Binding<AfterConversionAction> {
        Binding(
            get: { AfterConversionAction(rawValue: afterConversionActionRaw) ?? .revealInFinder },
            set: { AppSettings.shared.afterConversionAction = $0 }
        )
    }

    var body: some View {
        SettingsSectionContainer(
            title: "Output & Files",
            sectionID: sectionID,
            isHighlighted: isHighlighted
        ) {
            SettingsLabeledRow("Default Output Location") {
                SettingsPopUpPicker(
                    selection: defaultOutputLocationBinding,
                    options: DefaultOutputLocation.allCases.map {
                        SettingsPopUpOption(value: $0, title: AppLocalization.string($0.rawValue, locale: locale))
                    },
                    accessibilityLabel: AppLocalization.string("Default Output Location", locale: locale)
                )
                .frame(width: AppTheme.Layout.settingsPickerWidth)
            }

            if defaultOutputLocationBinding.wrappedValue == .custom {
                SettingsRowDivider()

                HStack(spacing: AppTheme.Spacing.sm) {
                    Text(customOutputDirectoryPath.isEmpty ? String(localized: "No custom folder selected") : customOutputDirectoryPath)
                        .font(AppTheme.Typography.rowSubtitle)
                        .foregroundStyle(customOutputDirectoryPath.isEmpty ? .secondary : .primary)
                        .lineLimit(1)
                        .truncationMode(.middle)

                    Spacer(minLength: AppTheme.Spacing.sm)

                    Button("Choose Folder...") {
                        chooseCustomFolder()
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .fixedSize(horizontal: true, vertical: false)
                    .accessibilityLabel("Choose custom output folder")
                }
                .frame(minHeight: AppTheme.Layout.cardRowMinHeight)
            }

            SettingsRowDivider()

            SettingsLabeledRow("Existing File Name Collision") {
                SettingsPopUpPicker(
                    selection: existingFileHandlingBinding,
                    options: ExistingFileHandling.allCases.map {
                        SettingsPopUpOption(value: $0, title: AppLocalization.string($0.rawValue, locale: locale))
                    },
                    accessibilityLabel: AppLocalization.string("Existing File Name Collision", locale: locale)
                )
                .frame(width: AppTheme.Layout.settingsPickerWidth)
            }

            SettingsRowDivider()

            SettingsLabeledRow("After Conversion Action") {
                SettingsPopUpPicker(
                    selection: afterConversionActionBinding,
                    options: AfterConversionAction.allCases.map {
                        SettingsPopUpOption(value: $0, title: AppLocalization.string($0.rawValue, locale: locale))
                    },
                    accessibilityLabel: AppLocalization.string("After Conversion Action", locale: locale)
                )
                .frame(width: AppTheme.Layout.settingsPickerWidth)
            }

            SettingsRowDivider()

            SettingsToggleRow(
                "Preserve folder structure when importing folders",
                isOn: Binding(
                    get: { preserveFolderStructure },
                    set: { newValue in
                        preserveFolderStructure = newValue
                        AppSettings.shared.preserveFolderStructure = newValue
                        AppState.shared?.preserveFolderStructure = newValue
                    }
                ),
                accessibilityIdentifier: "settings.output.preserveFolderStructure"
            )

            SettingsRowDivider()

            SettingsToggleRow(
                "Preserve original file timestamps & Finder tags",
                subtitle: "Copy creation date, modification date, and Finder tags to converted files",
                isOn: Binding(
                    get: { preserveFileTimestampsAndTags },
                    set: { newValue in
                        preserveFileTimestampsAndTags = newValue
                        AppSettings.shared.preserveFileTimestampsAndTags = newValue
                    }
                ),
                accessibilityIdentifier: "settings.output.preserveTimestampsAndTags"
            )

            SettingsRowDivider()

            SettingsToggleRow(
                "Move original to Trash after success",
                subtitle: "Only moves the source file to macOS Trash after a verified non-empty output is written",
                isOn: Binding(
                    get: { moveOriginalsToTrashAfterSuccess },
                    set: { newValue in
                        moveOriginalsToTrashAfterSuccess = newValue
                        AppSettings.shared.moveOriginalsToTrashAfterSuccess = newValue
                    }
                ),
                accessibilityIdentifier: "settings.output.moveOriginalsToTrash"
            )
        }
    }

    private func chooseCustomFolder() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = String(localized: "Choose")
        panel.message = String(localized: "Select default destination folder for converted files")

        if panel.runModal() == .OK, let selectedURL = panel.url {
            let settings = AppSettings.shared
            settings.customOutputDirectory = selectedURL
            settings.defaultOutputLocation = .custom
            AppState.shared?.customOutputDirectory = selectedURL
            AppState.shared?.outputLocation = .customFolder
            OutputManager.savePreferences(location: .customFolder, customDirectory: selectedURL)
        }
    }
}

private struct NotificationsSettingsSection: View {
    let sectionID: String
    let isHighlighted: Bool

    init(sectionID: String, isHighlighted: Bool) {
        self.sectionID = sectionID
        self.isHighlighted = isHighlighted
    }

    @FilteredAppStorage("settings.showCompletionNotification", store: AppStoragePaths.userDefaults)
    private var showCompletionNotification: Bool = true

    @FilteredAppStorage("settings.notifyOnConversionCompleted", store: AppStoragePaths.userDefaults)
    private var notifyOnConversionCompleted: Bool = true

    @FilteredAppStorage("settings.notifyOnConversionFailed", store: AppStoragePaths.userDefaults)
    private var notifyOnConversionFailed: Bool = true

    @FilteredAppStorage("settings.notifyOnBatchCompleted", store: AppStoragePaths.userDefaults)
    private var notifyOnBatchCompleted: Bool = true

    @FilteredAppStorage("settings.playCompletionSound", store: AppStoragePaths.userDefaults)
    private var playCompletionSound: Bool = false

    var body: some View {
        SettingsSectionContainer(
            title: "Notifications",
            sectionID: sectionID,
            isHighlighted: isHighlighted
        ) {
            SettingsToggleRow(
                "Show system notifications on completion",
                isOn: $showCompletionNotification,
                accessibilityLabel: String(localized: "Show system notifications on completion")
            )
            .onChange(of: showCompletionNotification) { _, newValue in
                if newValue {
                    AppNotificationManager.shared.requestAuthorizationIfNeeded()
                }
            }

            if showCompletionNotification {
                SettingsRowDivider()

                SettingsToggleRow(
                    "Notify on single conversion success",
                    isOn: $notifyOnConversionCompleted,
                    accessibilityLabel: String(localized: "Notify on single conversion success")
                )

                SettingsRowDivider()

                SettingsToggleRow(
                    "Notify on conversion failure",
                    isOn: $notifyOnConversionFailed,
                    accessibilityLabel: String(localized: "Notify on conversion failure")
                )

                SettingsRowDivider()

                SettingsToggleRow(
                    "Notify on batch completion",
                    isOn: $notifyOnBatchCompleted,
                    accessibilityLabel: String(localized: "Notify on batch completion")
                )

                SettingsRowDivider()

                SettingsToggleRow(
                    "Play sound effect on completion",
                    isOn: $playCompletionSound,
                    accessibilityLabel: String(localized: "Play sound effect on completion")
                )
            }
        }
    }
}

private struct ConversionDefaultsSettingsSection: View {
    let sectionID: String
    let isHighlighted: Bool

    init(sectionID: String, isHighlighted: Bool) {
        self.sectionID = sectionID
        self.isHighlighted = isHighlighted
    }

    @FilteredAppStorage("settings.defaultImageQuality", store: AppStoragePaths.userDefaults)
    private var defaultImageQuality: Double = 0.90

    @FilteredAppStorage("settings.preserveMetadataByDefault", store: AppStoragePaths.userDefaults)
    private var preserveMetadataByDefault: Bool = true

    @FilteredAppStorage("settings.defaultPDFDPI", store: AppStoragePaths.userDefaults)
    private var defaultPDFDPI: Double = 150.0

    @FilteredAppStorage("settings.rememberLastUsedOptions", store: AppStoragePaths.userDefaults)
    private var rememberLastUsedOptions: Bool = true

    var body: some View {
        SettingsSectionContainer(
            title: "Conversion Defaults",
            sectionID: sectionID,
            isHighlighted: isHighlighted
        ) {
            let qualityPercent = Int((defaultImageQuality * 100).rounded())
            SettingsLabeledRow(
                "Default Image Quality",
                subtitle: "Applied when exporting JPEG, WebP, and lossy image formats."
            ) {
                HStack(spacing: AppTheme.Spacing.sm) {
                    Slider(value: $defaultImageQuality, in: 0.1...1.0, step: 0.05)
                        .frame(minWidth: 140, maxWidth: 220)
                        .accessibilityLabel("Default Image Quality")
                        .accessibilityValue("\(qualityPercent) percent")

                    Text("\(qualityPercent)%")
                        .font(AppTheme.Typography.monoCaption)
                        .foregroundStyle(.secondary)
                        .frame(width: 40, alignment: .trailing)
                }
            }

            SettingsRowDivider()

            SettingsToggleRow(
                "Preserve metadata by default (GPS, EXIF, Camera info)",
                isOn: $preserveMetadataByDefault,
                accessibilityLabel: String(localized: "Preserve metadata by default")
            )

            SettingsRowDivider()

            SettingsLabeledRow("Default PDF Rasterization DPI") {
                TextField("DPI", value: $defaultPDFDPI, format: .number)
                    .textFieldStyle(.roundedBorder)
                    .font(AppTheme.Typography.rowTitle)
                    .frame(width: 84)
                    .multilineTextAlignment(.trailing)
                    .accessibilityLabel("Default PDF Rasterization DPI")
            }

            SettingsRowDivider()

            SettingsToggleRow(
                "Remember last used options for formats",
                isOn: $rememberLastUsedOptions,
                accessibilityLabel: String(localized: "Remember last used options for formats")
            )
        }
    }
}

private struct PerformanceSettingsSection: View {
    let sectionID: String
    let isHighlighted: Bool

    init(sectionID: String, isHighlighted: Bool) {
        self.sectionID = sectionID
        self.isHighlighted = isHighlighted
    }

    @Environment(\.locale) private var locale

    @FilteredAppStorage("settings.concurrentConversions", store: AppStoragePaths.userDefaults)
    private var concurrentConversionsRaw: String = ConcurrentConversionLimit.automatic.rawValue

    @FilteredAppStorage("settings.reduceConcurrencyOnBatteryOrLowPower", store: AppStoragePaths.userDefaults)
    private var reduceConcurrencyOnBatteryOrLowPower: Bool = true

    @FilteredAppStorage("settings.batteryModeMaxWorkers", store: AppStoragePaths.userDefaults)
    private var batteryModeMaxWorkers: Int = 2

    @FilteredAppStorage("settings.preventSleepWhileConverting", store: AppStoragePaths.userDefaults)
    private var preventSleepWhileConverting: Bool = true

    @FilteredAppStorage("settings.batchCompletionAction", store: AppStoragePaths.userDefaults)
    private var batchCompletionActionRaw: String = BatchCompletionAction.none.rawValue

    private var concurrentConversionsBinding: Binding<ConcurrentConversionLimit> {
        Binding(
            get: { ConcurrentConversionLimit(rawValue: concurrentConversionsRaw) ?? .automatic },
            set: { AppSettings.shared.concurrentConversions = $0 }
        )
    }

    private var reduceOnBatteryBinding: Binding<Bool> {
        Binding(
            get: { reduceConcurrencyOnBatteryOrLowPower },
            set: { AppSettings.shared.reduceConcurrencyOnBatteryOrLowPower = $0 }
        )
    }

    private var batteryMaxWorkersBinding: Binding<Int> {
        Binding(
            get: { batteryModeMaxWorkers },
            set: { AppSettings.shared.batteryModeMaxWorkers = $0 }
        )
    }

    private var preventSleepBinding: Binding<Bool> {
        Binding(
            get: { preventSleepWhileConverting },
            set: { AppSettings.shared.preventSleepWhileConverting = $0 }
        )
    }

    private var batchCompletionActionBinding: Binding<BatchCompletionAction> {
        Binding(
            get: { BatchCompletionAction(rawValue: batchCompletionActionRaw) ?? .none },
            set: { AppSettings.shared.batchCompletionAction = $0 }
        )
    }

    var body: some View {
        SettingsSectionContainer(
            title: "Performance & Energy",
            sectionID: sectionID,
            isHighlighted: isHighlighted
        ) {
            SettingsLabeledRow("Maximum Concurrent Conversions") {
                SettingsPopUpPicker(
                    selection: concurrentConversionsBinding,
                    options: ConcurrentConversionLimit.cachedAvailableCases.map {
                        SettingsPopUpOption(value: $0, title: AppLocalization.string($0.rawValue, locale: locale))
                    },
                    accessibilityLabel: AppLocalization.string("Maximum Concurrent Conversions", locale: locale),
                    accessibilityIdentifier: "settings.performance.maxWorkers"
                )
                .frame(width: AppTheme.Layout.settingsPickerWidth)
            }

            SettingsRowDivider()

            SettingsToggleRow(
                "Reduce concurrency on Battery or Low Power Mode",
                isOn: reduceOnBatteryBinding,
                accessibilityIdentifier: "settings.performance.batteryThrottle",
                accessibilityLabel: String(localized: "Reduce concurrency on Battery or Low Power Mode")
            )

            if reduceConcurrencyOnBatteryOrLowPower {
                SettingsRowDivider()

                SettingsLabeledRow("Battery Mode Worker Cap") {
                    let bundle = AppLocalization.bundle(for: locale)
                    SettingsPopUpPicker(
                        selection: batteryMaxWorkersBinding,
                        options: [
                            SettingsPopUpOption(value: 1, title: String(localized: "1 Worker", bundle: bundle, locale: locale)),
                            SettingsPopUpOption(value: 2, title: String(localized: "2 Workers", bundle: bundle, locale: locale))
                        ],
                        accessibilityLabel: AppLocalization.string("Battery Mode Worker Cap", locale: locale),
                        accessibilityIdentifier: "settings.performance.batteryWorkerCap"
                    )
                    .frame(width: AppTheme.Layout.settingsPickerWidth)
                }
            }

            SettingsRowDivider()

            SettingsToggleRow(
                "Prevent Mac from sleeping while converting",
                isOn: preventSleepBinding,
                accessibilityIdentifier: "settings.performance.preventSleep",
                accessibilityLabel: String(localized: "Prevent Mac from sleeping while converting")
            )

            SettingsRowDivider()

            SettingsLabeledRow(
                LocalizedStringKey("On Batch Completion"),
                subtitle: batchCompletionActionBinding.wrappedValue == .putMacToSleep
                    ? LocalizedStringKey("A 10-second cancellable countdown appears in Jobs before putting your Mac to sleep.")
                    : nil
            ) {
                SettingsPopUpPicker(
                    selection: batchCompletionActionBinding,
                    options: BatchCompletionAction.allCases.map {
                        SettingsPopUpOption(value: $0, title: AppLocalization.string($0.rawValue, locale: locale))
                    },
                    accessibilityLabel: AppLocalization.string("On Batch Completion", locale: locale),
                    accessibilityIdentifier: "settings.performance.batchCompletionAction"
                )
                .frame(width: AppTheme.Layout.settingsPickerWidth)
            }
        }
    }
}

private struct JobsHistorySettingsSection: View {
    let sectionID: String
    let isHighlighted: Bool

    init(sectionID: String, isHighlighted: Bool) {
        self.sectionID = sectionID
        self.isHighlighted = isHighlighted
    }

    @Environment(\.locale) private var locale

    @FilteredAppStorage("settings.jobsRetentionPolicy", store: AppStoragePaths.userDefaults)
    private var jobsRetentionPolicyRaw: String = JobsRetentionPolicy.twentyFourHours.rawValue

    @FilteredAppStorage("settings.failedJobsRetentionPolicy", store: AppStoragePaths.userDefaults)
    private var failedJobsRetentionPolicyRaw: String = FailedJobsRetentionPolicy.sevenDays.rawValue

    @FilteredAppStorage("settings.saveConversionHistory", store: AppStoragePaths.userDefaults)
    private var saveConversionHistory: Bool = true

    @FilteredAppStorage("settings.historyAutoRemove", store: AppStoragePaths.userDefaults)
    private var historyAutoRemoveRaw: String = HistoryAutoRemoveDuration.never.rawValue

    @ObservedObject private var historyManager = HistoryManager.shared
    @State private var showingClearHistoryAlert = false

    private var jobsRetentionBinding: Binding<JobsRetentionPolicy> {
        Binding(
            get: { JobsRetentionPolicy(rawValue: jobsRetentionPolicyRaw) ?? .twentyFourHours },
            set: { AppSettings.shared.jobsRetentionPolicy = $0 }
        )
    }

    private var failedJobsRetentionBinding: Binding<FailedJobsRetentionPolicy> {
        Binding(
            get: { FailedJobsRetentionPolicy(rawValue: failedJobsRetentionPolicyRaw) ?? .sevenDays },
            set: { AppSettings.shared.failedJobsRetentionPolicy = $0 }
        )
    }

    private var historyAutoRemoveBinding: Binding<HistoryAutoRemoveDuration> {
        Binding(
            get: { HistoryAutoRemoveDuration(rawValue: historyAutoRemoveRaw) ?? .never },
            set: { newValue in
                AppSettings.shared.historyAutoRemove = newValue
                HistoryManager.shared.applyAutoRemovePolicy()
            }
        )
    }

    var body: some View {
        SettingsSectionContainer(
            title: "Jobs & History",
            sectionID: sectionID,
            isHighlighted: isHighlighted
        ) {
            SettingsLabeledRow("Keep Completed Jobs") {
                SettingsPopUpPicker(
                    selection: jobsRetentionBinding,
                    options: JobsRetentionPolicy.allCases.map {
                        SettingsPopUpOption(value: $0, title: AppLocalization.string($0.rawValue, locale: locale))
                    },
                    accessibilityLabel: AppLocalization.string("Keep Completed Jobs", locale: locale)
                )
                .frame(width: AppTheme.Layout.settingsPickerWidth)
            }

            SettingsRowDivider()

            SettingsLabeledRow("Keep Failed Jobs") {
                SettingsPopUpPicker(
                    selection: failedJobsRetentionBinding,
                    options: FailedJobsRetentionPolicy.allCases.map {
                        SettingsPopUpOption(value: $0, title: AppLocalization.string($0.rawValue, locale: locale))
                    },
                    accessibilityLabel: AppLocalization.string("Keep Failed Jobs", locale: locale)
                )
                .frame(width: AppTheme.Layout.settingsPickerWidth)
            }

            SettingsRowDivider()

            SettingsToggleRow(
                "Save conversion history",
                isOn: $saveConversionHistory,
                accessibilityLabel: String(localized: "Save conversion history")
            )

            if saveConversionHistory {
                SettingsRowDivider()

                SettingsLabeledRow("Auto-remove History Records") {
                    SettingsPopUpPicker(
                        selection: historyAutoRemoveBinding,
                        options: HistoryAutoRemoveDuration.allCases.map {
                            SettingsPopUpOption(value: $0, title: AppLocalization.string($0.rawValue, locale: locale))
                        },
                        accessibilityLabel: AppLocalization.string("Auto-remove History Records", locale: locale)
                    )
                    .frame(width: AppTheme.Layout.settingsPickerWidth)
                }

                if !historyManager.items.isEmpty {
                    SettingsRowDivider()

                    HStack {
                        Button(role: .destructive) {
                            if historyManager.items.count > 1 {
                                showingClearHistoryAlert = true
                            } else {
                                historyManager.clearHistory()
                            }
                        } label: {
                            Text("Clear Conversion History")
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .accessibilityLabel("Clear Conversion History")
                        .alert("Clear History", isPresented: $showingClearHistoryAlert) {
                            Button("Cancel", role: .cancel) { }
                            Button("Clear All", role: .destructive) {
                                historyManager.clearHistory()
                            }
                        } message: {
                            Text("Remove all \(historyManager.items.count) conversion records from history?")
                        }

                        Spacer(minLength: 0)
                    }
                    .frame(minHeight: AppTheme.Layout.cardRowMinHeight)
                }
            }
        }
    }
}

private struct AppleShortcutsSettingsSection: View {
    let sectionID: String
    let isHighlighted: Bool

    var body: some View {
        SettingsSectionContainer(
            title: "Apple Shortcuts",
            sectionID: sectionID,
            isHighlighted: isHighlighted
        ) {
            VStack(alignment: .leading, spacing: AppTheme.Spacing.xxs) {
                Text("Available Native Actions")
                    .font(AppTheme.Typography.rowTitle)
                Text("Convert File, Reduce File Size, Compress PDF, Remove Image Background, Run Automation Pipeline, Run Saved Preset, and Generate Subtitles Offline.")
                    .font(AppTheme.Typography.rowSubtitle)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            SettingsRowDivider()

            HStack {
                Button {
                    if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.shortcuts") {
                        NSWorkspace.shared.open(url)
                    } else if let scheme = URL(string: "shortcuts://") {
                        NSWorkspace.shared.open(scheme)
                    }
                } label: {
                    Label("Open Shortcuts App", systemImage: "square.stack.3d.up")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .fixedSize(horizontal: true, vertical: false)
                .accessibilityIdentifier("settings.automation.openShortcuts")

                Spacer(minLength: 0)
            }
            .frame(minHeight: AppTheme.Layout.cardRowMinHeight)
        }
    }
}

private struct UndoEditingHistorySettingsSection: View {
    let sectionID: String
    let isHighlighted: Bool

    init(sectionID: String, isHighlighted: Bool) {
        self.sectionID = sectionID
        self.isHighlighted = isHighlighted
    }

    @FilteredAppStorage("settings.editingHistoryMaxEntries", store: AppStoragePaths.userDefaults)
    private var editingHistoryMaxEntriesRaw: Int = EditingHistoryLimitDefaults.defaultMaxEntries

    @FilteredAppStorage("settings.recoveryArtifactStorageLimitMB", store: AppStoragePaths.userDefaults)
    private var recoveryArtifactStorageLimitMBRaw: Int = EditingHistoryLimitDefaults.defaultRecoveryStorageLimitMB

    @Environment(\.locale) private var locale
    @ObservedObject private var undoCoordinator = UndoRedoCoordinator.shared
    @State private var recoveryUsageBytes: Int64 = 0

    private static let cachedByteFormatter: ByteCountFormatter = {
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        return formatter
    }()

    private var maxEntriesBinding: Binding<Int> {
        Binding(
            get: { EditingHistoryLimitDefaults.clampedEntries(editingHistoryMaxEntriesRaw) },
            set: { AppSettings.shared.editingHistoryMaxEntries = $0 }
        )
    }

    private var storageLimitBinding: Binding<Int> {
        Binding(
            get: { EditingHistoryLimitDefaults.clampedStorageLimitMB(recoveryArtifactStorageLimitMBRaw) },
            set: { AppSettings.shared.recoveryArtifactStorageLimitMB = $0 }
        )
    }

    private var entryOptions: [Int] {
        let current = maxEntriesBinding.wrappedValue
        if EditingHistoryLimitDefaults.entryPresetChoices.contains(current) {
            return EditingHistoryLimitDefaults.entryPresetChoices
        }
        return Array(Set(EditingHistoryLimitDefaults.entryPresetChoices + [current])).sorted()
    }

    private var storageOptions: [Int] {
        let current = storageLimitBinding.wrappedValue
        if EditingHistoryLimitDefaults.storagePresetChoicesMB.contains(current) {
            return EditingHistoryLimitDefaults.storagePresetChoicesMB
        }
        return Array(Set(EditingHistoryLimitDefaults.storagePresetChoicesMB + [current])).sorted()
    }

    var body: some View {
        SettingsSectionContainer(
            title: "Undo & Editing History",
            sectionID: sectionID,
            isHighlighted: isHighlighted
        ) {
            SettingsLabeledRow("Maximum Editing History Entries") {
                let bundle = AppLocalization.bundle(for: locale)
                SettingsPopUpPicker(
                    selection: maxEntriesBinding,
                    options: entryOptions.map { count in
                        SettingsPopUpOption(
                            value: count,
                            title: count == EditingHistoryLimitDefaults.defaultMaxEntries
                                ? String(localized: "\(count) entries (Default)", bundle: bundle, locale: locale)
                                : String(localized: "\(count) entries", bundle: bundle, locale: locale)
                        )
                    },
                    accessibilityLabel: AppLocalization.string("Maximum Editing History Entries", locale: locale)
                )
                .frame(width: AppTheme.Layout.settingsPickerWidth)
            }

            SettingsRowDivider()

            SettingsLabeledRow("Recovery Artifact Storage Limit") {
                SettingsPopUpPicker(
                    selection: storageLimitBinding,
                    options: storageOptions.map { mb in
                        SettingsPopUpOption(
                            value: mb,
                            title: Self.formattedStorageLabel(mb: mb, locale: locale)
                        )
                    },
                    accessibilityLabel: AppLocalization.string("Recovery Artifact Storage Limit", locale: locale)
                )
                .frame(width: AppTheme.Layout.settingsPickerWidth)
            }

            SettingsRowDivider()

            VStack(alignment: .leading, spacing: AppTheme.Spacing.xs) {
                HStack(spacing: AppTheme.Spacing.sm) {
                    VStack(alignment: .leading, spacing: AppTheme.Spacing.xxs) {
                        Text("Recovery Storage Usage")
                            .font(AppTheme.Typography.rowTitle)
                        let usageFormatted = Self.cachedByteFormatter.string(fromByteCount: recoveryUsageBytes)
                        let limitFormatted = Self.formattedStorageLabel(mb: storageLimitBinding.wrappedValue)
                        Text("\(usageFormatted) of \(limitFormatted)")
                            .font(AppTheme.Typography.monoCaption)
                            .foregroundStyle(.secondary)
                    }

                    Spacer(minLength: AppTheme.Spacing.sm)

                    Button("Prune Unused Recovery Data") {
                        Task {
                            await undoCoordinator.pruneUnusedRecoveryArtifacts()
                            recoveryUsageBytes = await undoCoordinator.currentRecoveryUsageBytes()
                        }
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .fixedSize(horizontal: true, vertical: false)
                    .accessibilityLabel("Prune Unused Recovery Data")
                    .accessibilityHint("Removes orphaned or archived recovery files while protecting active undo and redo entries.")
                }
                .frame(minHeight: AppTheme.Layout.cardRowMinHeight)

                Text("Active undo and redo operations remain protected from automatic cleanup until replaced or evicted.")
                    .font(AppTheme.Typography.rowSubtitle)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .task {
            recoveryUsageBytes = await undoCoordinator.currentRecoveryUsageBytes()
        }
        .onChange(of: undoCoordinator.timelineRevision) {
            Task {
                recoveryUsageBytes = await undoCoordinator.currentRecoveryUsageBytes()
            }
        }
        .onChange(of: editingHistoryMaxEntriesRaw) {
            Task {
                await undoCoordinator.enforcePolicies()
                recoveryUsageBytes = await undoCoordinator.currentRecoveryUsageBytes()
            }
        }
        .onChange(of: recoveryArtifactStorageLimitMBRaw) {
            Task {
                await undoCoordinator.enforcePolicies()
                recoveryUsageBytes = await undoCoordinator.currentRecoveryUsageBytes()
            }
        }
    }

    private static func formattedStorageLabel(mb: Int, locale: Locale = .current) -> String {
        let bundle = AppLocalization.bundle(for: locale)
        if mb >= 1024 && mb % 1024 == 0 {
            let gb = mb / 1024
            return mb == EditingHistoryLimitDefaults.defaultRecoveryStorageLimitMB
                ? String(localized: "\(gb) GB (Default)", bundle: bundle, locale: locale)
                : String(localized: "\(gb) GB", bundle: bundle, locale: locale)
        }
        return mb == EditingHistoryLimitDefaults.defaultRecoveryStorageLimitMB
            ? String(localized: "\(mb) MB (Default)", bundle: bundle, locale: locale)
            : String(localized: "\(mb) MB", bundle: bundle, locale: locale)
    }
}

private struct UpdatesSettingsSection: View {
    let sectionID: String
    let isHighlighted: Bool

    init(sectionID: String, isHighlighted: Bool) {
        self.sectionID = sectionID
        self.isHighlighted = isHighlighted
    }

    @ObservedObject private var updateService = UpdateCheckService.shared

    var body: some View {
        SettingsSectionContainer(
            title: "Software Updates",
            sectionID: sectionID,
            isHighlighted: isHighlighted
        ) {
            Text("LocalConvert never checks for updates automatically in the background. A single network request to GitHub Releases is made only when you click Check for Updates.")
                .font(AppTheme.Typography.rowSubtitle)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            SettingsRowDivider()

            HStack(spacing: AppTheme.Spacing.sm) {
                Button {
                    Task { @MainActor in
                        _ = try? await updateService.checkForUpdates()
                    }
                } label: {
                    Label("Check for Updates", systemImage: "arrow.clockwise.circle")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(updateService.isChecking)
                .accessibilityIdentifier("settings.updates.checkButton")

                if updateService.isChecking {
                    ProgressView()
                        .controlSize(.small)
                    Text("Checking GitHub releases...")
                        .font(AppTheme.Typography.rowSubtitle)
                        .foregroundStyle(.secondary)
                }

                Spacer(minLength: 0)
            }
            .frame(minHeight: AppTheme.Layout.cardRowMinHeight)

            if let error = updateService.lastError {
                AppInfoBanner(style: .error, message: error)
                    .padding(.top, AppTheme.Spacing.sm)
            } else if let result = updateService.lastResult {
                if result.isUpdateAvailable {
                    AppInfoBanner(
                        style: .info,
                        message: String(localized: "Update available: v\(result.latestVersion) (current: v\(result.currentVersion))."),
                        actionTitle: result.releaseURL != nil ? String(localized: "View Release") : nil,
                        onAction: result.releaseURL.map { url in
                            { NSWorkspace.shared.open(url) }
                        }
                    )
                    .padding(.top, AppTheme.Spacing.sm)
                } else {
                    AppInfoBanner(
                        style: .success,
                        message: String(localized: "You are up to date (v\(result.currentVersion)).")
                    )
                    .padding(.top, AppTheme.Spacing.sm)
                }
            }
        }
    }
}

private struct TerminalCLISettingsSection: View {
    let sectionID: String
    let isHighlighted: Bool

    init(sectionID: String, isHighlighted: Bool) {
        self.sectionID = sectionID
        self.isHighlighted = isHighlighted
    }

    @State private var cliStatus: CLIBridgeInstallStatus? = nil
    @State private var systemLinkStatus: CLISystemLinkStatus? = nil
    @State private var feedbackMessage: String? = nil
    @State private var errorMessage: String? = nil

    var body: some View {
        SettingsSectionContainer(
            title: "Terminal CLI Helper",
            sectionID: sectionID,
            isHighlighted: isHighlighted
        ) {
            HStack(alignment: .center, spacing: AppTheme.Spacing.sm) {
                VStack(alignment: .leading, spacing: AppTheme.Spacing.xxs) {
                    Text("Install ~/.local/bin/localconvert launcher")
                        .font(AppTheme.Typography.rowTitle)
                    Text("Run headless commands (`localconvert convert ...`, `pipeline`, `remove-bg`, `subtitles`) or open files from Terminal.")
                        .font(AppTheme.Typography.rowSubtitle)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                Spacer(minLength: AppTheme.Spacing.sm)

                let installed = cliStatus?.isInstalled ?? false
                AppStatusBadge(
                    text: installed ? String(localized: "Installed") : String(localized: "Not Installed"),
                    tint: installed ? AppTheme.Colors.success : .secondary
                )
            }
            .frame(minHeight: AppTheme.Layout.cardRowMinHeight)

            HStack(spacing: AppTheme.Spacing.sm) {
                cliActionButtons
                Spacer(minLength: 0)
            }
            .padding(.top, AppTheme.Spacing.sm)

            if let systemLink = systemLinkStatus {
                SettingsRowDivider()

                HStack(alignment: .center, spacing: AppTheme.Spacing.sm) {
                    VStack(alignment: .leading, spacing: AppTheme.Spacing.xxs) {
                        Text("Optional system symlink (/usr/local/bin/localconvert)")
                            .font(AppTheme.Typography.rowTitle)
                        Text(systemLink.isLinked
                             ? String(localized: "Linked at /usr/local/bin/localconvert")
                             : (systemLink.isDirectoryWritable
                                ? String(localized: "Link for system-wide Terminal access without editing PATH.")
                                : String(localized: "Admin permissions may be required. Or run: \(systemLink.manualCommand)")))
                            .font(AppTheme.Typography.rowSubtitle)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    Spacer(minLength: AppTheme.Spacing.xs)

                    Button(systemLink.isLinked ? String(localized: "Relink") : String(localized: "Link in /usr/local/bin")) {
                        linkSystemCLI()
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .fixedSize(horizontal: true, vertical: false)
                    .accessibilityIdentifier("settings.cli.linkSystemButton")

                    if !systemLink.isLinked {
                        Button {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(systemLink.manualCommand, forType: .string)
                            feedbackMessage = String(localized: "Copied symlink command to clipboard.")
                        } label: {
                            Image(systemName: "doc.on.doc")
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .help("Copy ln -sf command")
                        .accessibilityLabel("Copy manual link command")
                    }
                }
                .frame(minHeight: AppTheme.Layout.cardRowMinHeight)
            }

            if let status = cliStatus, status.isInstalled && !status.isBinDirectoryInPATH && !(systemLinkStatus?.isLinked ?? false) {
                Text("Add ~/.local/bin to your shell PATH if `localconvert` is not found in Terminal.")
                    .font(AppTheme.Typography.rowSubtitle)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, AppTheme.Spacing.sm)
            }

            if let errorMessage {
                AppInfoBanner(style: .error, message: errorMessage, onDismiss: { self.errorMessage = nil })
                    .padding(.top, AppTheme.Spacing.sm)
            } else if let feedbackMessage {
                AppInfoBanner(style: .success, message: feedbackMessage, onDismiss: { self.feedbackMessage = nil })
                    .padding(.top, AppTheme.Spacing.sm)
            }
        }
        .task {
            let loaded = await Task.detached(priority: .utility) {
                (CLIBridgeInstaller.shared.status(), CLIBridgeInstaller.shared.systemLinkStatus())
            }.value
            cliStatus = loaded.0
            systemLinkStatus = loaded.1
        }
    }

    @ViewBuilder
    private var cliActionButtons: some View {
        let installed = cliStatus?.isInstalled ?? false
        Button(installed ? String(localized: "Reinstall CLI Helper") : String(localized: "Install CLI Helper")) {
            installCLI()
        }
        .buttonStyle(.borderedProminent)
        .controlSize(.small)
        .fixedSize(horizontal: true, vertical: false)
        .accessibilityIdentifier("settings.cli.installButton")

        Button(role: .destructive) {
            removeCLI()
        } label: {
            Text("Remove CLI Helper")
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
        .disabled(!installed)
        .fixedSize(horizontal: true, vertical: false)
        .accessibilityIdentifier("settings.cli.removeButton")
    }

    private func installCLI() {
        errorMessage = nil
        do {
            cliStatus = try CLIBridgeInstaller.shared.install()
            systemLinkStatus = CLIBridgeInstaller.shared.systemLinkStatus()
            feedbackMessage = String(localized: "Installed localconvert CLI helper at ~/.local/bin/localconvert.")
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func linkSystemCLI() {
        errorMessage = nil
        do {
            systemLinkStatus = try CLIBridgeInstaller.shared.linkInUsrLocalBin()
            cliStatus = CLIBridgeInstaller.shared.status()
            feedbackMessage = String(localized: "Linked localconvert at /usr/local/bin/localconvert.")
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func removeCLI() {
        errorMessage = nil
        do {
            cliStatus = try CLIBridgeInstaller.shared.remove()
            systemLinkStatus = CLIBridgeInstaller.shared.systemLinkStatus()
            feedbackMessage = String(localized: "Removed localconvert CLI helper.")
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

private struct PrivacyDiagnosticsSettingsSection: View {
    let sectionID: String
    let isHighlighted: Bool

    init(sectionID: String, isHighlighted: Bool) {
        self.sectionID = sectionID
        self.isHighlighted = isHighlighted
    }

    @FilteredAppStorage("settings.verboseLogging", store: AppStoragePaths.userDefaults)
    private var verboseLogging: Bool = false
    @ObservedObject private var navigationCoordinator = SettingsNavigationCoordinator.shared
    @State private var isExportingBundle: Bool = false
    @State private var exportSuccessURL: URL? = nil
    @State private var exportErrorMessage: String? = nil

    var body: some View {
        SettingsSectionContainer(
            title: "Privacy & Diagnostics",
            sectionID: sectionID,
            isHighlighted: isHighlighted
        ) {
            Text("All file conversions run 100% locally and offline on your Mac with zero background telemetry. Optional user-triggered tools (Update Check and URL-to-PDF) connect to the network only when you explicitly invoke them.")
                .font(AppTheme.Typography.rowSubtitle)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            SettingsRowDivider()

            SettingsToggleRow(
                "Enable Verbose Diagnostic Logging",
                isOn: $verboseLogging,
                accessibilityLabel: String(localized: "Enable Verbose Diagnostic Logging")
            )

            SettingsRowDivider()

            VStack(alignment: .leading, spacing: AppTheme.Spacing.xs) {
                HStack(spacing: AppTheme.Spacing.sm) {
                    diagnosticsActionButtons
                    Spacer(minLength: 0)
                }
                .frame(minHeight: AppTheme.Layout.cardRowMinHeight)

                Text("Exported diagnostic bundles automatically redact /Users/<username> paths, credentials, and GPS tags into a local .zip file.")
                    .font(AppTheme.Typography.rowSubtitle)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if navigationCoordinator.diagnosticsExportPromptRequested {
                AppInfoBanner(
                    style: .info,
                    message: String(localized: "Click Export Redacted Diagnostics... above to save a sanitized .zip bundle."),
                    onDismiss: { navigationCoordinator.diagnosticsExportPromptRequested = false }
                )
                .padding(.top, AppTheme.Spacing.sm)
            }

            if let exportErrorMessage {
                AppInfoBanner(
                    style: .error,
                    message: exportErrorMessage,
                    onDismiss: { self.exportErrorMessage = nil }
                )
                .padding(.top, AppTheme.Spacing.sm)
            } else if let exportSuccessURL {
                AppInfoBanner(
                    style: .success,
                    message: String(localized: "Exported redacted diagnostics: \(exportSuccessURL.lastPathComponent)"),
                    actionTitle: String(localized: "Reveal"),
                    onAction: {
                        NSWorkspace.shared.activateFileViewerSelecting([exportSuccessURL])
                    },
                    onDismiss: { self.exportSuccessURL = nil }
                )
                .padding(.top, AppTheme.Spacing.sm)
            }
        }
    }

    @ViewBuilder
    private var diagnosticsActionButtons: some View {
        Button("Export Redacted Diagnostics...") {
            exportRedactedDiagnostics()
        }
        .buttonStyle(.borderedProminent)
        .controlSize(.small)
        .disabled(isExportingBundle)
        .accessibilityLabel("Export Redacted Diagnostics")
        .accessibilityIdentifier("settings.diagnostics.exportButton")

        Button("Open Logs Folder") {
            DiagnosticLogManager.openLogsFolder()
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
        .accessibilityLabel("Open Logs Folder")

        Button(role: .destructive) {
            DiagnosticLogManager.clearDiagnosticLogs()
        } label: {
            Text("Clear Diagnostic Logs")
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
        .accessibilityLabel("Clear Diagnostic Logs")
    }

    private func exportRedactedDiagnostics() {
        navigationCoordinator.diagnosticsExportPromptRequested = false
        exportErrorMessage = nil
        exportSuccessURL = nil

        let panel = NSSavePanel()
        panel.allowedContentTypes = [.zip]
        panel.canCreateDirectories = true
        panel.nameFieldStringValue = DiagnosticBundleExporter.defaultExportFilename()
        panel.prompt = String(localized: "Export")

        guard panel.runModal() == .OK, let destinationURL = panel.url else {
            return
        }

        isExportingBundle = true
        Task {
            do {
                let result = try await Task.detached(priority: .userInitiated) {
                    try DiagnosticBundleExporter().exportBundle(to: destinationURL, policy: .overwrite)
                }.value
                await MainActor.run {
                    isExportingBundle = false
                    exportSuccessURL = result.outputURL
                }
            } catch {
                await MainActor.run {
                    isExportingBundle = false
                    exportErrorMessage = error.localizedDescription
                }
            }
        }
    }
}

private struct KeyboardShortcutsSettingsSection: View {
    let sectionID: String
    var isHighlighted: Bool = false

    private static let cachedGroups = KeyboardShortcutsCatalog.groupedEntries()

    var body: some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.sectionSpacing) {
            ForEach(Self.cachedGroups, id: \.category) { group in
                SettingsSectionContainer(
                    title: LocalizedStringKey(group.category),
                    sectionID: "keyboardShortcuts.\(group.category)",
                    isHighlighted: isHighlighted
                ) {
                    ForEach(Array(group.entries.enumerated()), id: \.element.id) { index, shortcut in
                        if index > 0 {
                            SettingsRowDivider()
                        }
                        HStack(spacing: AppTheme.Spacing.md) {
                            Text(LocalizedStringKey(shortcut.action))
                                .font(AppTheme.Typography.rowTitle)
                                .lineLimit(1)
                                .truncationMode(.tail)
                            Spacer(minLength: AppTheme.Spacing.sm)
                            Text(verbatim: shortcut.shortcut)
                                .font(AppTheme.Typography.badgeLabel.monospaced())
                                .padding(.horizontal, AppTheme.Spacing.xs + 3)
                                .padding(.vertical, 3)
                                .background(AppTheme.Colors.neutralTint)
                                .clipShape(RoundedRectangle(cornerRadius: AppTheme.Radius.xs))
                                .overlay(
                                    RoundedRectangle(cornerRadius: AppTheme.Radius.xs)
                                        .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
                                )
                                .fixedSize(horizontal: true, vertical: false)
                        }
                        .frame(minHeight: AppTheme.Layout.cardRowMinHeight)
                    }
                }
            }
        }
        .id(sectionID)
    }
}

private struct AboutSettingsSection: View {
    @Binding var showingLicensesSheet: Bool
    @Binding var showingFormatsSheet: Bool
    let sectionID: String
    let isHighlighted: Bool

    private static let cachedAppIcon: NSImage = {
        NSImage(named: "AppIcon")
            ?? NSImage(systemSymbolName: "arrow.triangle.2.circlepath.circle.fill", accessibilityDescription: "LocalConvert")
            ?? NSImage()
    }()

    private static let versionLine: String = {
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "2.3.0"
        let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "4"
        return String(localized: "Version \(version) (Build \(build)) · Apple Silicon (arm64)")
    }()

    var body: some View {
        SettingsSectionContainer(
            title: "About",
            sectionID: sectionID,
            isHighlighted: isHighlighted
        ) {
            HStack(spacing: AppTheme.Spacing.md + 2) {
                Image(nsImage: Self.cachedAppIcon)
                    .resizable()
                    .frame(width: 48, height: 48)
                    .clipShape(RoundedRectangle(cornerRadius: AppTheme.Radius.lg))

                VStack(alignment: .leading, spacing: AppTheme.Spacing.xxs) {
                    Text("LocalConvert")
                        .font(AppTheme.Typography.sectionHeader)

                    Text("Native macOS File Converter")
                        .font(AppTheme.Typography.rowSubtitle)
                        .foregroundStyle(.secondary)

                    Text(Self.versionLine)
                        .font(AppTheme.Typography.rowSubtitle)
                        .foregroundStyle(.tertiary)
                }
            }
            .padding(.vertical, AppTheme.Spacing.xs)

            SettingsRowDivider()

            ViewThatFits(in: .horizontal) {
                HStack(spacing: AppTheme.Spacing.sm) {
                    aboutCheckUpdatesButton
                    aboutGitHubButton
                    aboutLicensesButton
                    aboutFormatsButton
                    Spacer(minLength: 0)
                }

                VStack(alignment: .leading, spacing: AppTheme.Spacing.xs) {
                    HStack(spacing: AppTheme.Spacing.sm) {
                        aboutCheckUpdatesButton
                        aboutGitHubButton
                        Spacer(minLength: 0)
                    }
                    HStack(spacing: AppTheme.Spacing.sm) {
                        aboutLicensesButton
                        aboutFormatsButton
                        Spacer(minLength: 0)
                    }
                }
            }
        }
    }

    private var aboutCheckUpdatesButton: some View {
        Button {
            UpdateCheckSheetController.shared.presentAndCheck()
        } label: {
            Label("Check for Updates...", systemImage: "arrow.clockwise.circle")
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
        .fixedSize(horizontal: true, vertical: false)
        .accessibilityLabel("Check for updates on GitHub Releases")
        .accessibilityIdentifier("settings.about.checkUpdates")
    }

    private var aboutGitHubButton: some View {
        Button {
            if let url = URL(string: "https://github.com/RighteousLife/LocalConvert") {
                NSWorkspace.shared.open(url)
            }
        } label: {
            Label("GitHub", systemImage: "link")
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
        .fixedSize(horizontal: true, vertical: false)
        .accessibilityLabel("Open GitHub repository in browser")
    }

    private var aboutLicensesButton: some View {
        Button {
            showingLicensesSheet = true
        } label: {
            Label("Third-Party Licenses", systemImage: "doc.text")
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
        .fixedSize(horizontal: true, vertical: false)
        .accessibilityLabel("View Third-Party Licenses")
    }

    private var aboutFormatsButton: some View {
        Button {
            showingFormatsSheet = true
        } label: {
            Label("Supported Formats", systemImage: "square.grid.2x2")
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
        .fixedSize(horizontal: true, vertical: false)
        .accessibilityLabel("View Supported Formats Matrix")
    }
}

private struct ResetDefaultsSettingsSection: View {
    let sectionID: String
    let isHighlighted: Bool

    init(sectionID: String, isHighlighted: Bool) {
        self.sectionID = sectionID
        self.isHighlighted = isHighlighted
    }

    @State private var showingResetAlert = false

    var body: some View {
        SettingsSectionContainer(
            title: "Reset Settings",
            sectionID: sectionID,
            isHighlighted: isHighlighted
        ) {
            HStack {
                Button(role: .destructive) {
                    showingResetAlert = true
                } label: {
                    Text("Reset All Settings to Defaults")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .accessibilityLabel("Reset All Settings to Defaults")
                .alert("Reset Settings", isPresented: $showingResetAlert) {
                    Button("Cancel", role: .cancel) { }
                    Button("Reset", role: .destructive) {
                        AppSettings.shared.resetToDefaults()
                    }
                } message: {
                    Text("Are you sure you want to reset all settings to their default values? This cannot be undone.")
                }

                Spacer(minLength: 0)
            }
            .frame(minHeight: AppTheme.Layout.cardRowMinHeight)
        }
    }
}

// MARK: - Native Application Visibility Control

struct ApplicationVisibilitySelector: View {
    @Environment(\.locale) private var locale
    @Binding var selection: ApplicationVisibilityMode

    var body: some View {
        SettingsLabeledRow(
            LocalizedStringKey("Application Visibility"),
            subtitle: LocalizedStringKey(selection.shortDescription)
        ) {
            SettingsPopUpPicker(
                selection: $selection,
                options: ApplicationVisibilityMode.allCases.map { mode in
                    SettingsPopUpOption(
                        value: mode,
                        title: AppLocalization.string(mode.displayName, locale: locale),
                        symbolName: mode.systemImage
                    )
                },
                accessibilityLabel: AppLocalization.string("Application Visibility", locale: locale)
            )
            .frame(width: AppTheme.Layout.settingsPickerWidth)
            .accessibilityValue(LocalizedStringKey(selection.displayName))
            .accessibilityHint(String(localized: "Current visibility: \(String(localized: String.LocalizationValue(selection.popoverSubtitle)))"))
        }
    }
}

// MARK: - Licenses Sheet View

struct LicensesSheetView: View {
    @Binding var isPresented: Bool
    @State private var searchText = ""
    @State private var licenseText: String = Self.fallbackLicenseText

    nonisolated private static let fallbackLicenseText: String = """
        LocalConvert Third-Party Notices
        
        1. libwebp & libsharpyuv (v1.6.0 / v0.1.2) — BSD 3-Clause (Google LLC)
        2. libjxl (v0.13.0), brotli & highway — BSD 3-Clause / MIT / Apache-2.0
        3. FFmpeg & ffprobe (v9.1) — LGPLv3+ (FFmpeg Project)
        4. LibreOffice Runtime (v26.8.3) — MPL 2.0 (The Document Foundation)
        5. Apple macOS Frameworks — Operating System Library Exception
        """

    nonisolated private static func loadLicenseTextFromBundle() -> String {
        if let url = Bundle.main.url(forResource: "THIRD_PARTY_NOTICES", withExtension: "md"),
           let text = try? String(contentsOf: url, encoding: .utf8) {
            return text
        }
        if let resourceDir = Bundle.main.resourceURL,
           let text = try? String(contentsOf: resourceDir.appendingPathComponent("THIRD_PARTY_NOTICES.md"), encoding: .utf8) {
            return text
        }
        return fallbackLicenseText
    }

    private var filteredText: String {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return licenseText }
        
        let lines = licenseText.components(separatedBy: .newlines)
        let matching = lines.filter { $0.localizedCaseInsensitiveContains(query) }
        return matching.joined(separator: "\n")
    }
    
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Third-Party Licenses & Notices")
                        .font(.headline)
                    Text("Open-source components bundled with or utilized by LocalConvert.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button("Done") {
                    isPresented = false
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .controlSize(.small)
            }
            
            HStack {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(.secondary)
                TextField("Search license text...", text: $searchText)
                    .textFieldStyle(.plain)
                if !searchText.isEmpty {
                    Button {
                        searchText = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Clear license search")
                }
            }
            .padding(.horizontal, AppTheme.Spacing.sm)
            .padding(.vertical, AppTheme.Spacing.xs + 2)
            .background(AppTheme.Colors.cardBackground)
            .clipShape(RoundedRectangle(cornerRadius: AppTheme.Radius.sm))
            .overlay {
                RoundedRectangle(cornerRadius: AppTheme.Radius.sm)
                    .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
            }
            
            ScrollView {
                if filteredText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    AppEmptyStateView(
                        icon: "magnifyingglass",
                        title: "No Matching License Text",
                        subtitle: "Try a different keyword or clear the search field."
                    )
                    .frame(minHeight: 260)
                } else {
                    Text(filteredText)
                        .font(.system(.caption, design: .monospaced))
                        .textSelection(.enabled)
                        .padding(AppTheme.Spacing.md)
                        .frame(maxWidth: .infinity, alignment: .topLeading)
                }
            }
            .background(AppTheme.Colors.elevatedSurface)
            .clipShape(RoundedRectangle(cornerRadius: AppTheme.Radius.lg))
            .overlay {
                RoundedRectangle(cornerRadius: AppTheme.Radius.lg)
                    .stroke(Color.primary.opacity(0.08), lineWidth: 1)
            }
        }
        .padding(AppTheme.Spacing.xl)
        .frame(minWidth: 540, minHeight: 460)
        .appWorkspaceSurface()
        .task {
            licenseText = await Task.detached(priority: .utility) {
                Self.loadLicenseTextFromBundle()
            }.value
        }
        .onExitCommand { isPresented = false }
    }
}
