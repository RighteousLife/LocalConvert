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
    @State private var pendingScrollSectionID: SettingsSectionID? = nil
    @State private var highlightedSectionID: SettingsSectionID? = nil
    @State private var headerWidth: CGFloat = 640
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
            pinnedHeaderBar
            AppDivider()

            ZStack {
                ForEach(SettingsTabSelection.allCases) { tab in
                    if tabMountState.isMounted(tab) {
                        let isSelected = (tabMountState.selectedTab == tab)
                        settingsTabForm(for: tab)
                            .opacity(isSelected ? 1 : 0)
                            .allowsHitTesting(isSelected)
                            .accessibilityHidden(!isSelected)
                            .zIndex(isSelected ? 1 : 0)
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .clipped()
            .transaction { $0.animation = nil }
            .accessibilityIdentifier("settings.tabView")
            .overlay(alignment: .top) {
                if !trimmedSearchQuery.isEmpty {
                    searchResultsOverlay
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
    private var pinnedHeaderBar: some View {
        Group {
            if headerWidth >= 740 {
                HStack(spacing: AppTheme.Spacing.md) {
                    tabSegmentedPicker
                    Spacer(minLength: 0)
                    settingsSearchField
                        .frame(width: 210)
                }
                .frame(maxWidth: .infinity)
            } else {
                VStack(spacing: AppTheme.Spacing.xs + 2) {
                    tabSegmentedPicker
                    settingsSearchField
                        .frame(maxWidth: 420)
                }
                .frame(maxWidth: .infinity)
            }
        }
        .padding(.horizontal, AppTheme.Spacing.lg)
        .padding(.vertical, AppTheme.Spacing.sm + 2)
        .background(AppTheme.Colors.subtleSurface)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { newWidth in
            if abs(headerWidth - newWidth) > 1 {
                headerWidth = newWidth
            }
        }
    }

    private var tabSegmentedPicker: some View {
        Picker("Settings", selection: selectedTabBinding) {
            ForEach(SettingsTabSelection.allCases) { tab in
                Text(tab.localizedTitle(locale: locale))
                    .tag(tab)
                    .accessibilityIdentifier("settings.tab.\(tab.rawValue.lowercased())")
            }
        }
        .labelsHidden()
        .pickerStyle(.segmented)
        .controlSize(.small)
        .accessibilityIdentifier("settings.tabPicker")
    }

    private var settingsSearchField: some View {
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
        .onExitCommand {
            searchQuery = ""
        }
    }

    @ViewBuilder
    private var searchResultsOverlay: some View {
        let matches = searchResults

        VStack(alignment: .leading, spacing: 0) {
            if matches.isEmpty {
                HStack(spacing: AppTheme.Spacing.sm) {
                    Image(systemName: "magnifyingglass")
                        .foregroundStyle(.secondary)
                    Text("No matching settings found")
                        .font(AppTheme.Typography.subheadline)
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal, AppTheme.Spacing.md)
                .padding(.vertical, AppTheme.Spacing.md)
                .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                if matches.count <= 4 {
                    searchResultsRows(matches)
                } else {
                    ScrollView {
                        searchResultsRows(matches)
                    }
                    .frame(maxHeight: 280)
                }
            }
        }
        .frame(maxWidth: 520)
        .frame(maxHeight: 280)
        .background(AppTheme.Colors.cardBackground)
        .clipShape(RoundedRectangle(cornerRadius: AppTheme.Radius.md))
        .overlay {
            RoundedRectangle(cornerRadius: AppTheme.Radius.md)
                .strokeBorder(AppTheme.Colors.cardBorder, lineWidth: 1)
        }
        .shadow(color: Color.black.opacity(0.16), radius: 12, x: 0, y: 6)
        .padding(.top, AppTheme.Spacing.xs)
        .padding(.horizontal, AppTheme.Spacing.lg)
        .accessibilityIdentifier("settings.searchResults")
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
                    selectSearchResult(entry)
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

    @ViewBuilder
    private func settingsTabForm(for tab: SettingsTabSelection) -> some View {
        ScrollViewReader { proxy in
            Form {
                tabFormContent(for: tab)
            }
            .formStyle(.grouped)
            .scrollContentBackground(.hidden)
            .frame(minWidth: 420, maxWidth: 780, maxHeight: .infinity, alignment: .topLeading)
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
            settingsSection(.general) {
                GeneralSettingsSection()
            }
            settingsSection(.sidebar) {
                SidebarSettingsContainer()
            }
            settingsSection(.updates) {
                UpdatesSettingsSection()
            }
            settingsSection(.about) {
                AboutSettingsSection(
                    showingLicensesSheet: $showingLicensesSheet,
                    showingFormatsSheet: $showingFormatsSheet
                )
            }

        case .output:
            settingsSection(.outputFiles) {
                OutputFilesSettingsSection()
            }
            settingsSection(.filenameTemplate) {
                Section("Output Filename Template") {
                    FilenameTemplateBuilderView()
                }
            }
            settingsSection(.conversionDefaults) {
                ConversionDefaultsSettingsSection()
            }
            settingsSection(.officeConversion) {
                OfficeConversionSettingsSection()
            }

        case .automation:
            settingsSection(.notifications) {
                NotificationsSettingsSection()
            }
            settingsSection(.jobsHistory) {
                JobsHistorySettingsSection()
            }
            settingsSection(.appleShortcuts) {
                AppleShortcutsSettingsSection()
            }

        case .shortcuts:
            settingsSection(.globalHotkeys) {
                GlobalHotkeysSettingsSection()
            }
            KeyboardShortcutsSettingsSection(isHighlighted: highlightedSectionID == .keyboardShortcuts)

        case .advanced:
            settingsSection(.performance) {
                PerformanceSettingsSection()
            }
            settingsSection(.undoEditingHistory) {
                UndoEditingHistorySettingsSection()
            }
            settingsSection(.terminalCLI) {
                TerminalCLISettingsSection()
            }
            settingsSection(.privacyDiagnostics) {
                PrivacyDiagnosticsSettingsSection()
            }
            settingsSection(.resetDefaults) {
                ResetDefaultsSettingsSection()
            }
        }
    }

    @ViewBuilder
    private func settingsSection<Content: View>(
        _ sectionID: SettingsSectionID,
        @ViewBuilder content: () -> Content
    ) -> some View {
        content()
            .id(sectionID.rawValue)
            .listRowBackground(highlightedSectionID == sectionID ? AppTheme.Colors.accentTint : nil)
    }

    private func selectSearchResult(_ entry: SettingsSearchEntry) {
        var transaction = Transaction()
        transaction.animation = nil
        withTransaction(transaction) {
            tabMountState.select(entry.tab)
            pendingScrollSectionID = entry.sectionID
            highlightedSectionID = entry.sectionID
            searchQuery = ""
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

// MARK: - Modular Settings Sections

private struct GeneralSettingsSection: View {
    @AppStorage("settings.appearanceMode", store: AppStoragePaths.userDefaults)
    private var appearanceModeRaw: String = AppearanceMode.system.rawValue

    @AppStorage("settings.showInDock", store: AppStoragePaths.userDefaults)
    private var showInDock: Bool = true

    @AppStorage("settings.showMenuBarExtra", store: AppStoragePaths.userDefaults)
    private var showMenuBarExtra: Bool = true

    @AppStorage("settings.keepAppOpenAfterConversion", store: AppStoragePaths.userDefaults)
    private var keepAppOpenAfterConversion: Bool = true

    @AppStorage("settings.dropShelfEnabled", store: AppStoragePaths.userDefaults)
    private var dropShelfEnabled: Bool = false

    @AppStorage("settings.audioAutoPauseArbitration", store: AppStoragePaths.userDefaults)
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
        Section("General") {
            Picker("Appearance Theme", selection: appearanceModeBinding) {
                ForEach(AppearanceMode.allCases, id: \.self) { mode in
                    Text(LocalizedStringKey(mode.rawValue)).tag(mode)
                }
            }
            .accessibilityLabel("Appearance Theme")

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

            Toggle("Keep app running when all windows are closed", isOn: $keepAppOpenAfterConversion)
                .accessibilityLabel("Keep app running when windows closed")

            Toggle(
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
                )
            )
            .accessibilityLabel("Show Floating Drop Shelf")
            .accessibilityHint("Shows an always-on-top drop shelf for pinned presets and automation pipelines")
            .accessibilityIdentifier("settings.dropShelf.enabled")

            Toggle(
                "Automatically pause other audio transport when playback starts",
                isOn: Binding(
                    get: { audioAutoPauseArbitration },
                    set: {
                        audioAutoPauseArbitration = $0
                        AppSettings.shared.audioAutoPauseArbitration = $0
                    }
                )
            )
            .accessibilityLabel("Automatically pause other audio transport when playback starts")
            .accessibilityHint("Pauses the Audio Library Player when Audio Editor plays, and vice versa, without losing queue or edit state")
            .accessibilityIdentifier("audioworkspace.settings.auto_pause_toggle")
        }
    }
}

private struct SidebarSettingsContainer: View {
    @AppStorage("settings.hiddenSidebarTabIDsJSON", store: AppStoragePaths.userDefaults)
    private var hiddenSidebarTabIDsJSON: String = "[]"

    @AppStorage("settings.sidebarTabOrderJSON", store: AppStoragePaths.userDefaults)
    private var sidebarTabOrderJSON: String = "[]"

    @AppStorage("settings.hiddenSidebarSubCategoriesJSON", store: AppStoragePaths.userDefaults)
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
    @AppStorage("settings.defaultOutputLocation", store: AppStoragePaths.userDefaults)
    private var defaultOutputLocationRaw: String = DefaultOutputLocation.sameFolder.rawValue

    @AppStorage("settings.customOutputDirectoryPath", store: AppStoragePaths.userDefaults)
    private var customOutputDirectoryPath: String = ""

    @AppStorage("settings.existingFileHandling", store: AppStoragePaths.userDefaults)
    private var existingFileHandlingRaw: String = ExistingFileHandling.createUnique.rawValue

    @AppStorage("settings.afterConversionAction", store: AppStoragePaths.userDefaults)
    private var afterConversionActionRaw: String = AfterConversionAction.revealInFinder.rawValue

    @AppStorage("settings.preserveFolderStructure", store: AppStoragePaths.userDefaults)
    private var preserveFolderStructure: Bool = false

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
        Section("Output & Files") {
            Picker("Default Output Location", selection: defaultOutputLocationBinding) {
                ForEach(DefaultOutputLocation.allCases, id: \.self) { loc in
                    Text(LocalizedStringKey(loc.rawValue)).tag(loc)
                }
            }
            .accessibilityLabel("Default Output Location")

            if defaultOutputLocationBinding.wrappedValue == .custom {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(customOutputDirectoryPath.isEmpty ? String(localized: "No custom folder selected") : customOutputDirectoryPath)
                            .font(.caption)
                            .foregroundStyle(customOutputDirectoryPath.isEmpty ? .secondary : .primary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }

                    Spacer()

                    Button("Choose Folder...") {
                        chooseCustomFolder()
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .fixedSize(horizontal: true, vertical: false)
                    .accessibilityLabel("Choose custom output folder")
                }
            }

            Picker("Existing File Name Collision", selection: existingFileHandlingBinding) {
                ForEach(ExistingFileHandling.allCases, id: \.self) { handling in
                    Text(LocalizedStringKey(handling.rawValue)).tag(handling)
                }
            }
            .accessibilityLabel("Existing File Name Collision")

            Picker("After Conversion Action", selection: afterConversionActionBinding) {
                ForEach(AfterConversionAction.allCases, id: \.self) { action in
                    Text(LocalizedStringKey(action.rawValue)).tag(action)
                }
            }
            .accessibilityLabel("After Conversion Action")

            Toggle(
                "Preserve folder structure when importing folders",
                isOn: Binding(
                    get: { preserveFolderStructure },
                    set: { newValue in
                        preserveFolderStructure = newValue
                        AppSettings.shared.preserveFolderStructure = newValue
                        AppState.shared?.preserveFolderStructure = newValue
                    }
                )
            )
            .accessibilityIdentifier("settings.output.preserveFolderStructure")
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
    @AppStorage("settings.showCompletionNotification", store: AppStoragePaths.userDefaults)
    private var showCompletionNotification: Bool = true

    @AppStorage("settings.notifyOnConversionCompleted", store: AppStoragePaths.userDefaults)
    private var notifyOnConversionCompleted: Bool = true

    @AppStorage("settings.notifyOnConversionFailed", store: AppStoragePaths.userDefaults)
    private var notifyOnConversionFailed: Bool = true

    @AppStorage("settings.notifyOnBatchCompleted", store: AppStoragePaths.userDefaults)
    private var notifyOnBatchCompleted: Bool = true

    @AppStorage("settings.playCompletionSound", store: AppStoragePaths.userDefaults)
    private var playCompletionSound: Bool = false

    var body: some View {
        Section("Notifications") {
            Toggle("Show system notifications on completion", isOn: $showCompletionNotification)
                .accessibilityLabel("Show system notifications on completion")
                .onChange(of: showCompletionNotification) { _, newValue in
                    if newValue {
                        AppNotificationManager.shared.requestAuthorizationIfNeeded()
                    }
                }

            if showCompletionNotification {
                Toggle("Notify on single conversion success", isOn: $notifyOnConversionCompleted)
                    .padding(.leading, 12)
                    .accessibilityLabel("Notify on single conversion success")

                Toggle("Notify on conversion failure", isOn: $notifyOnConversionFailed)
                    .padding(.leading, 12)
                    .accessibilityLabel("Notify on conversion failure")

                Toggle("Notify on batch completion", isOn: $notifyOnBatchCompleted)
                    .padding(.leading, 12)
                    .accessibilityLabel("Notify on batch completion")

                Toggle("Play sound effect on completion", isOn: $playCompletionSound)
                    .padding(.leading, 12)
                    .accessibilityLabel("Play sound effect on completion")
            }
        }
    }
}

private struct ConversionDefaultsSettingsSection: View {
    @AppStorage("settings.defaultImageQuality", store: AppStoragePaths.userDefaults)
    private var defaultImageQuality: Double = 0.90

    @AppStorage("settings.preserveMetadataByDefault", store: AppStoragePaths.userDefaults)
    private var preserveMetadataByDefault: Bool = true

    @AppStorage("settings.defaultPDFDPI", store: AppStoragePaths.userDefaults)
    private var defaultPDFDPI: Double = 150.0

    @AppStorage("settings.rememberLastUsedOptions", store: AppStoragePaths.userDefaults)
    private var rememberLastUsedOptions: Bool = true

    var body: some View {
        Section("Conversion Defaults") {
            VStack(alignment: .leading, spacing: 6) {
                let qualityPercent = Int((defaultImageQuality * 100).rounded())
                LabeledContent("Default Image Quality") {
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

                Text("Applied when exporting JPEG, WebP, and lossy image formats.")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }

            Toggle("Preserve metadata by default (GPS, EXIF, Camera info)", isOn: $preserveMetadataByDefault)
                .accessibilityLabel("Preserve metadata by default")

            LabeledContent("Default PDF Rasterization DPI") {
                TextField("DPI", value: $defaultPDFDPI, format: .number)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 84)
                    .multilineTextAlignment(.trailing)
                    .accessibilityLabel("Default PDF Rasterization DPI")
            }

            Toggle("Remember last used options for formats", isOn: $rememberLastUsedOptions)
                .accessibilityLabel("Remember last used options for formats")
        }
    }
}

private struct PerformanceSettingsSection: View {
    @AppStorage("settings.concurrentConversions", store: AppStoragePaths.userDefaults)
    private var concurrentConversionsRaw: String = ConcurrentConversionLimit.automatic.rawValue

    @AppStorage("settings.reduceConcurrencyOnBatteryOrLowPower", store: AppStoragePaths.userDefaults)
    private var reduceConcurrencyOnBatteryOrLowPower: Bool = true

    @AppStorage("settings.batteryModeMaxWorkers", store: AppStoragePaths.userDefaults)
    private var batteryModeMaxWorkers: Int = 2

    @AppStorage("settings.preventSleepWhileConverting", store: AppStoragePaths.userDefaults)
    private var preventSleepWhileConverting: Bool = true

    @AppStorage("settings.batchCompletionAction", store: AppStoragePaths.userDefaults)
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
        Section("Performance & Energy") {
            Picker("Maximum Concurrent Conversions", selection: concurrentConversionsBinding) {
                ForEach(ConcurrentConversionLimit.cachedAvailableCases, id: \.self) { limit in
                    Text(LocalizedStringKey(limit.rawValue)).tag(limit)
                }
            }
            .accessibilityLabel("Maximum Concurrent Conversions")
            .accessibilityIdentifier("settings.performance.maxWorkers")

            Toggle("Reduce concurrency on Battery or Low Power Mode", isOn: reduceOnBatteryBinding)
                .accessibilityLabel("Reduce concurrency on Battery or Low Power Mode")
                .accessibilityIdentifier("settings.performance.batteryThrottle")

            if reduceConcurrencyOnBatteryOrLowPower {
                Picker("Battery Mode Worker Cap", selection: batteryMaxWorkersBinding) {
                    Text("1 Worker").tag(1)
                    Text("2 Workers").tag(2)
                }
                .padding(.leading, 12)
                .accessibilityLabel("Battery Mode Worker Cap")
                .accessibilityIdentifier("settings.performance.batteryWorkerCap")
            }

            Toggle("Prevent Mac from sleeping while converting", isOn: preventSleepBinding)
                .accessibilityLabel("Prevent Mac from sleeping while converting")
                .accessibilityIdentifier("settings.performance.preventSleep")

            Picker("On Batch Completion", selection: batchCompletionActionBinding) {
                ForEach(BatchCompletionAction.allCases) { action in
                    Text(LocalizedStringKey(action.rawValue)).tag(action)
                }
            }
            .accessibilityLabel("On Batch Completion")
            .accessibilityIdentifier("settings.performance.batchCompletionAction")

            if batchCompletionActionBinding.wrappedValue == .putMacToSleep {
                Text("A 10-second cancellable countdown appears in Jobs before putting your Mac to sleep.")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

private struct JobsHistorySettingsSection: View {
    @AppStorage("settings.jobsRetentionPolicy", store: AppStoragePaths.userDefaults)
    private var jobsRetentionPolicyRaw: String = JobsRetentionPolicy.twentyFourHours.rawValue

    @AppStorage("settings.failedJobsRetentionPolicy", store: AppStoragePaths.userDefaults)
    private var failedJobsRetentionPolicyRaw: String = FailedJobsRetentionPolicy.sevenDays.rawValue

    @AppStorage("settings.saveConversionHistory", store: AppStoragePaths.userDefaults)
    private var saveConversionHistory: Bool = true

    @AppStorage("settings.historyAutoRemove", store: AppStoragePaths.userDefaults)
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
        Section("Jobs & History") {
            Picker("Keep Completed Jobs", selection: jobsRetentionBinding) {
                ForEach(JobsRetentionPolicy.allCases, id: \.self) { policy in
                    Text(LocalizedStringKey(policy.rawValue)).tag(policy)
                }
            }
            .accessibilityLabel("Keep Completed Jobs")

            Picker("Keep Failed Jobs", selection: failedJobsRetentionBinding) {
                ForEach(FailedJobsRetentionPolicy.allCases, id: \.self) { policy in
                    Text(LocalizedStringKey(policy.rawValue)).tag(policy)
                }
            }
            .accessibilityLabel("Keep Failed Jobs")

            Toggle("Save conversion history", isOn: $saveConversionHistory)
                .accessibilityLabel("Save conversion history")

            if saveConversionHistory {
                Picker("Auto-remove History Records", selection: historyAutoRemoveBinding) {
                    ForEach(HistoryAutoRemoveDuration.allCases, id: \.self) { duration in
                        Text(LocalizedStringKey(duration.rawValue)).tag(duration)
                    }
                }
                .accessibilityLabel("Auto-remove History Records")

                if !historyManager.items.isEmpty {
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
                }
            }
        }
    }
}

private struct AppleShortcutsSettingsSection: View {
    var body: some View {
        Section("Apple Shortcuts") {
            VStack(alignment: .leading, spacing: AppTheme.Spacing.xs) {
                Text("Available Native Actions")
                    .font(AppTheme.Typography.subheadline.weight(.medium))
                Text("Convert File, Reduce File Size, Compress PDF, Remove Image Background, Run Automation Pipeline, Run Saved Preset, and Generate Subtitles Offline.")
                    .font(AppTheme.Typography.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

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
        }
    }
}

private struct UndoEditingHistorySettingsSection: View {
    @AppStorage("settings.editingHistoryMaxEntries", store: AppStoragePaths.userDefaults)
    private var editingHistoryMaxEntriesRaw: Int = EditingHistoryLimitDefaults.defaultMaxEntries

    @AppStorage("settings.recoveryArtifactStorageLimitMB", store: AppStoragePaths.userDefaults)
    private var recoveryArtifactStorageLimitMBRaw: Int = EditingHistoryLimitDefaults.defaultRecoveryStorageLimitMB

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
        Section("Undo & Editing History") {
            Picker("Maximum Editing History Entries", selection: maxEntriesBinding) {
                ForEach(entryOptions, id: \.self) { count in
                    Text(count == EditingHistoryLimitDefaults.defaultMaxEntries
                        ? String(localized: "\(count) entries (Default)")
                        : String(localized: "\(count) entries"))
                        .tag(count)
                }
            }
            .accessibilityLabel("Maximum Editing History Entries")

            Picker("Recovery Artifact Storage Limit", selection: storageLimitBinding) {
                ForEach(storageOptions, id: \.self) { mb in
                    Text(Self.formattedStorageLabel(mb: mb))
                        .tag(mb)
                }
            }
            .accessibilityLabel("Recovery Artifact Storage Limit")

            HStack(spacing: AppTheme.Spacing.sm) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Recovery Storage Usage")
                        .font(AppTheme.Typography.body)
                    let usageFormatted = Self.cachedByteFormatter.string(fromByteCount: recoveryUsageBytes)
                    let limitFormatted = Self.formattedStorageLabel(mb: storageLimitBinding.wrappedValue)
                    Text("\(usageFormatted) of \(limitFormatted)")
                        .font(AppTheme.Typography.monoCaption)
                        .foregroundStyle(.secondary)
                }

                Spacer()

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

            Text("Active undo and redo operations remain protected from automatic cleanup until replaced or evicted.")
                .font(.caption2)
                .foregroundStyle(.secondary)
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

    private static func formattedStorageLabel(mb: Int) -> String {
        if mb >= 1024 && mb % 1024 == 0 {
            let gb = mb / 1024
            return mb == EditingHistoryLimitDefaults.defaultRecoveryStorageLimitMB
                ? String(localized: "\(gb) GB (Default)")
                : String(localized: "\(gb) GB")
        }
        return mb == EditingHistoryLimitDefaults.defaultRecoveryStorageLimitMB
            ? String(localized: "\(mb) MB (Default)")
            : String(localized: "\(mb) MB")
    }
}

private struct UpdatesSettingsSection: View {
    @ObservedObject private var updateService = UpdateCheckService.shared

    var body: some View {
        Section("Software Updates") {
            Text("LocalConvert never checks for updates automatically in the background. A single network request to GitHub Releases is made only when you click Check for Updates.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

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
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Spacer(minLength: 0)
            }

            if let error = updateService.lastError {
                AppInfoBanner(style: .error, message: error)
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
                } else {
                    AppInfoBanner(
                        style: .success,
                        message: String(localized: "You are up to date (v\(result.currentVersion)).")
                    )
                }
            }
        }
    }
}

private struct TerminalCLISettingsSection: View {
    @State private var cliStatus: CLIBridgeInstallStatus? = nil
    @State private var systemLinkStatus: CLISystemLinkStatus? = nil
    @State private var feedbackMessage: String? = nil
    @State private var errorMessage: String? = nil

    var body: some View {
        Section("Terminal CLI Helper") {
            HStack(alignment: .center, spacing: AppTheme.Spacing.sm) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Install ~/.local/bin/localconvert launcher")
                        .font(AppTheme.Typography.body)
                    Text("Run headless commands (`localconvert convert ...`, `pipeline`, `remove-bg`, `subtitles`) or open files from Terminal.")
                        .font(.caption)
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

            HStack(spacing: AppTheme.Spacing.sm) {
                cliActionButtons
                Spacer(minLength: 0)
            }

            if let systemLink = systemLinkStatus {
                HStack(alignment: .center, spacing: AppTheme.Spacing.sm) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Optional system symlink (/usr/local/bin/localconvert)")
                            .font(.caption.weight(.medium))
                        Text(systemLink.isLinked
                             ? String(localized: "Linked at /usr/local/bin/localconvert")
                             : (systemLink.isDirectoryWritable
                                ? String(localized: "Link for system-wide Terminal access without editing PATH.")
                                : String(localized: "Admin permissions may be required. Or run: \(systemLink.manualCommand)")))
                            .font(.caption2)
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
            }

            if let status = cliStatus, status.isInstalled && !status.isBinDirectoryInPATH && !(systemLinkStatus?.isLinked ?? false) {
                Text("Add ~/.local/bin to your shell PATH if `localconvert` is not found in Terminal.")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if let errorMessage {
                AppInfoBanner(style: .error, message: errorMessage, onDismiss: { self.errorMessage = nil })
            } else if let feedbackMessage {
                AppInfoBanner(style: .success, message: feedbackMessage, onDismiss: { self.feedbackMessage = nil })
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
    @AppStorage("settings.verboseLogging", store: AppStoragePaths.userDefaults)
    private var verboseLogging: Bool = false
    @ObservedObject private var navigationCoordinator = SettingsNavigationCoordinator.shared
    @State private var isExportingBundle: Bool = false
    @State private var exportSuccessURL: URL? = nil
    @State private var exportErrorMessage: String? = nil

    var body: some View {
        Section("Privacy & Diagnostics") {
            Text("All file conversions run 100% locally and offline on your Mac with zero background telemetry. Optional user-triggered tools (Update Check and URL-to-PDF) connect to the network only when you explicitly invoke them.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            Toggle("Enable Verbose Diagnostic Logging", isOn: $verboseLogging)
                .accessibilityLabel("Enable Verbose Diagnostic Logging")

            HStack(spacing: AppTheme.Spacing.sm) {
                diagnosticsActionButtons
                Spacer(minLength: 0)
            }

            Text("Exported diagnostic bundles automatically redact /Users/<username> paths, credentials, and GPS tags into a local .zip file.")
                .font(.caption2)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            if navigationCoordinator.diagnosticsExportPromptRequested {
                AppInfoBanner(
                    style: .info,
                    message: String(localized: "Click Export Redacted Diagnostics... above to save a sanitized .zip bundle."),
                    onDismiss: { navigationCoordinator.diagnosticsExportPromptRequested = false }
                )
            }

            if let exportErrorMessage {
                AppInfoBanner(
                    style: .error,
                    message: exportErrorMessage,
                    onDismiss: { self.exportErrorMessage = nil }
                )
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
    private static let cachedGroups = KeyboardShortcutsCatalog.groupedEntries()
    var isHighlighted: Bool = false

    var body: some View {
        ForEach(Array(Self.cachedGroups.enumerated()), id: \.element.category) { groupIndex, group in
            Section(LocalizedStringKey(group.category)) {
                VStack(spacing: 0) {
                    ForEach(Array(group.entries.enumerated()), id: \.element.id) { index, shortcut in
                        if index > 0 {
                            Divider()
                                .overlay(AppTheme.Colors.divider)
                        }
                        HStack(spacing: AppTheme.Spacing.md) {
                            Text(LocalizedStringKey(shortcut.action))
                                .font(AppTheme.Typography.subheadline)
                                .lineLimit(1)
                                .truncationMode(.tail)
                            Spacer(minLength: AppTheme.Spacing.sm)
                            Text(verbatim: shortcut.shortcut)
                                .font(AppTheme.Typography.badge.monospaced())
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
                        .padding(.vertical, AppTheme.Spacing.xs + 2)
                    }
                }
            }
            .listRowBackground(isHighlighted ? AppTheme.Colors.accentTint : nil)
            .id(groupIndex == 0 ? SettingsSectionID.keyboardShortcuts.rawValue : "keyboardShortcuts.\(group.category)")
        }
    }
}

private struct AboutSettingsSection: View {
    @Binding var showingLicensesSheet: Bool
    @Binding var showingFormatsSheet: Bool

    private static let cachedAppIcon: NSImage = {
        NSImage(named: "AppIcon")
            ?? NSImage(systemSymbolName: "arrow.triangle.2.circlepath.circle.fill", accessibilityDescription: "LocalConvert")
            ?? NSImage()
    }()

    private static let versionLine: String = {
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "2.1.0"
        let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "4"
        return String(localized: "Version \(version) (Build \(build)) · Apple Silicon (arm64)")
    }()

    var body: some View {
        Section("About") {
            HStack(spacing: AppTheme.Spacing.md + 2) {
                Image(nsImage: Self.cachedAppIcon)
                    .resizable()
                    .frame(width: 48, height: 48)
                    .clipShape(RoundedRectangle(cornerRadius: AppTheme.Radius.lg))

                VStack(alignment: .leading, spacing: AppTheme.Spacing.xxs) {
                    Text("LocalConvert")
                        .font(AppTheme.Typography.sectionTitle)

                    Text("Native macOS File Converter")
                        .font(AppTheme.Typography.caption)
                        .foregroundStyle(.secondary)

                    Text(Self.versionLine)
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                }
            }
            .padding(.vertical, AppTheme.Spacing.xs)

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
    @State private var showingResetAlert = false

    var body: some View {
        Section {
            Button(role: .destructive) {
                showingResetAlert = true
            } label: {
                Text("Reset All Settings to Defaults")
            }
            .accessibilityLabel("Reset All Settings to Defaults")
            .alert("Reset Settings", isPresented: $showingResetAlert) {
                Button("Cancel", role: .cancel) { }
                Button("Reset", role: .destructive) {
                    AppSettings.shared.resetToDefaults()
                }
            } message: {
                Text("Are you sure you want to reset all settings to their default values? This cannot be undone.")
            }
        }
    }
}

// MARK: - Native Application Visibility Control

struct ApplicationVisibilitySelector: View {
    @Binding var selection: ApplicationVisibilityMode

    var body: some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.xxs) {
            Picker("Application Visibility", selection: $selection) {
                ForEach(ApplicationVisibilityMode.allCases) { mode in
                    Label(LocalizedStringKey(mode.displayName), systemImage: mode.systemImage)
                        .tag(mode)
                }
            }
            .accessibilityLabel("Application Visibility")
            .accessibilityValue(LocalizedStringKey(selection.displayName))
            .accessibilityHint(String(localized: "Current visibility: \(String(localized: String.LocalizationValue(selection.popoverSubtitle)))"))

            Text(LocalizedStringKey(selection.shortDescription))
                .font(AppTheme.Typography.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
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
        3. FFmpeg & ffprobe (v9.0.2) — LGPLv3+ (FFmpeg Project)
        4. LibreOffice Runtime (v26.8.0.3) — MPL 2.0 (The Document Foundation)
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
