import SwiftUI

/// Settings section allowing users to show/hide optional sidebar tabs, reorder them,
/// customize studio sub-category visibility, reset to the default order, and reopen the onboarding welcome guide.
struct SidebarCustomizationSettingsSection: View {
    @Binding var configuration: SidebarConfiguration
    var sectionID: String? = nil
    var isHighlighted: Bool = false
    var onReset: () -> Void
    var onShowWelcomeGuide: () -> Void

    @Environment(\.isWindowTransitioning) private var isWindowTransitioning
    @State private var expandedTabs: Set<AppNavigationTab>
    @State private var usesSingleRowProfiles: Bool = true
    @State private var pendingSingleRowProfiles: Bool? = nil

    init(
        configuration: Binding<SidebarConfiguration>,
        initialExpandedTabs: Set<AppNavigationTab> = [],
        sectionID: String? = nil,
        isHighlighted: Bool = false,
        onReset: @escaping () -> Void = {},
        onShowWelcomeGuide: @escaping () -> Void = {}
    ) {
        self._configuration = configuration
        self._expandedTabs = State(initialValue: initialExpandedTabs)
        self.sectionID = sectionID
        self.isHighlighted = isHighlighted
        self.onReset = onReset
        self.onShowWelcomeGuide = onShowWelcomeGuide
    }

    var body: some View {
        let snapshot = configuration
        let orderedTabs = snapshot.orderedTabs

        SettingsSectionContainer(
            title: "Sidebar & Navigation",
            sectionID: sectionID,
            isHighlighted: isHighlighted
        ) {
            workspaceProfilesStrip(snapshot: snapshot)

            Text("Reorder sidebar destinations or hide tools you rarely use. Hidden tools stay accessible via ⌘K Command Palette.")
                .font(AppTheme.Typography.rowSubtitle)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, AppTheme.Spacing.sm)
                .padding(.bottom, AppTheme.Spacing.xs)

            VStack(alignment: .leading, spacing: 0) {
                ForEach(Array(orderedTabs.enumerated()), id: \.element.id) { index, tab in
                    if index > 0 {
                        SettingsRowDivider()
                    }
                    sidebarRowGroup(
                        for: tab,
                        at: index,
                        totalCount: orderedTabs.count,
                        snapshot: snapshot
                    )
                }
            }

            SettingsRowDivider()

            HStack(spacing: AppTheme.Spacing.sm) {
                footerButtons(snapshot: snapshot)
                Spacer(minLength: 0)
            }
        }
    }

    // MARK: - Workspace Profiles Strip

    @ViewBuilder
    private func workspaceProfilesStrip(snapshot: SidebarConfiguration) -> some View {
        let profiles = OnboardingWorkflowProfile.allCases

        VStack(alignment: .leading, spacing: AppTheme.Spacing.xs) {
            Text("Workspace Profiles")
                .font(AppTheme.Typography.rowSubtitle)
                .foregroundStyle(.secondary)

            if usesSingleRowProfiles {
                HStack(spacing: AppTheme.Spacing.sm) {
                    ForEach(profiles) { profile in
                        profileButton(for: profile, snapshot: snapshot)
                    }
                }
            } else {
                VStack(spacing: AppTheme.Spacing.sm) {
                    HStack(spacing: AppTheme.Spacing.sm) {
                        profileButton(for: profiles[0], snapshot: snapshot)
                        profileButton(for: profiles[1], snapshot: snapshot)
                    }
                    HStack(spacing: AppTheme.Spacing.sm) {
                        profileButton(for: profiles[2], snapshot: snapshot)
                        profileButton(for: profiles[3], snapshot: snapshot)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .onGeometryChange(for: Bool.self) { $0.size.width >= 560 } action: { isWide in
            if isWindowTransitioning {
                pendingSingleRowProfiles = isWide
                return
            }
            if usesSingleRowProfiles != isWide {
                usesSingleRowProfiles = isWide
            }
        }
        .onChange(of: isWindowTransitioning) { _, transitioning in
            if !transitioning, let pending = pendingSingleRowProfiles {
                pendingSingleRowProfiles = nil
                if usesSingleRowProfiles != pending {
                    usesSingleRowProfiles = pending
                }
            }
        }
    }

    @ViewBuilder
    private func profileButton(
        for profile: OnboardingWorkflowProfile,
        snapshot: SidebarConfiguration
    ) -> some View {
        let isActive = snapshot.matchesProfile(profile)

        Button {
            configuration = SidebarConfiguration.applying(
                profile: profile,
                currentOrder: configuration.orderedTabIDs
            )
        } label: {
            HStack(spacing: AppTheme.Spacing.xs) {
                Image(systemName: profile.systemImage)
                    .font(.caption)
                    .foregroundStyle(isActive ? AppTheme.Colors.accent : .secondary)

                Text(profile.localizedCompactTitle)
                    .font(AppTheme.Typography.rowSubtitle.weight(isActive ? .semibold : .medium))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            .padding(.horizontal, AppTheme.Spacing.sm)
            .frame(maxWidth: .infinity, minHeight: 30)
            .background(isActive ? AppTheme.Colors.accentTint : AppTheme.Colors.elevatedSurface)
            .clipShape(RoundedRectangle(cornerRadius: AppTheme.Radius.sm))
            .overlay(
                RoundedRectangle(cornerRadius: AppTheme.Radius.sm)
                    .strokeBorder(
                        isActive ? AppTheme.Colors.accent : AppTheme.Colors.cardBorder,
                        lineWidth: 1
                    )
            )
            .contentShape(RoundedRectangle(cornerRadius: AppTheme.Radius.sm))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(profile.localizedCompactTitle))
        .accessibilityAddTraits(isActive ? .isSelected : [])
        .accessibilityIdentifier("settings.sidebar.profile.\(profile.rawValue)")
    }

    // MARK: - Rows & Controls

    @ViewBuilder
    private func sidebarRowGroup(
        for tab: AppNavigationTab,
        at index: Int,
        totalCount: Int,
        snapshot: SidebarConfiguration
    ) -> some View {
        let subCategories = SidebarConfiguration.subCategories(for: tab)
        let hasSubCategories = !subCategories.isEmpty
        let isExpanded = hasSubCategories && expandedTabs.contains(tab)

        VStack(alignment: .leading, spacing: AppTheme.Spacing.xs) {
            sidebarRow(
                for: tab,
                at: index,
                totalCount: totalCount,
                snapshot: snapshot,
                hasSubCategories: hasSubCategories,
                isExpanded: isExpanded
            )

            if isExpanded {
                SubCategoryTrayView(
                    tab: tab,
                    subCategories: subCategories,
                    configuration: $configuration
                )
            }
        }
    }

    @ViewBuilder
    private func sidebarRow(
        for tab: AppNavigationTab,
        at index: Int,
        totalCount: Int,
        snapshot: SidebarConfiguration,
        hasSubCategories: Bool,
        isExpanded: Bool
    ) -> some View {
        let isLocked = !snapshot.canHide(tab)
        let isVisible = snapshot.isTabVisible(tab)

        HStack(spacing: AppTheme.Spacing.sm) {
            if hasSubCategories {
                Button {
                    if isExpanded {
                        expandedTabs.remove(tab)
                    } else {
                        expandedTabs.insert(tab)
                    }
                } label: {
                    Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 18, height: 20)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
                .accessibilityLabel(
                    isExpanded
                        ? String(localized: "Collapse \(tab.localizedTitle) tools")
                        : String(localized: "Expand \(tab.localizedTitle) tools")
                )
                .accessibilityIdentifier("settings.sidebar.expand.\(tab.rawValue)")
            } else {
                Color.clear
                    .frame(width: 18, height: 20)
                    .accessibilityHidden(true)
            }

            Image(systemName: tab.iconName)
                .foregroundStyle(.secondary)
                .frame(width: 18, alignment: .center)

            Text(tab.localizedTitle)
                .font(AppTheme.Typography.rowTitle)
                .lineLimit(1)
                .truncationMode(.tail)

            if hasSubCategories {
                let visibleCount = snapshot.visibleSubCategoryCount(for: tab)
                let subTotalCount = SidebarConfiguration.totalSubCategoryCount(for: tab)
                Text(verbatim: "\(visibleCount)/\(subTotalCount)")
                    .font(AppTheme.Typography.badgeLabel)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(AppTheme.Colors.neutralTint)
                    .clipShape(Capsule())
                    .accessibilityIdentifier("settings.sidebar.count.\(tab.rawValue)")
            }

            Spacer(minLength: AppTheme.Spacing.xs)

            if isLocked {
                Image(systemName: "lock.fill")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .accessibilityLabel(String(localized: "Required tab"))

                Toggle(isOn: .constant(true)) {
                    Text(tab.localizedTitle)
                }
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.small)
                .disabled(true)
                .accessibilityIdentifier("settings.sidebar.toggle.\(tab.rawValue)")
            } else {
                Toggle(
                    isOn: Binding(
                        get: { isVisible },
                        set: { newValue in
                            var updated = configuration
                            updated.setVisibility(newValue, for: tab)
                            configuration = updated
                        }
                    )
                ) {
                    Text(tab.localizedTitle)
                }
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.small)
                .accessibilityLabel(Text(tab.localizedTitle))
                .accessibilityIdentifier("settings.sidebar.toggle.\(tab.rawValue)")
            }

            HStack(spacing: AppTheme.Spacing.xxs) {
                Button {
                    var updated = configuration
                    updated.moveTab(tab, by: -1)
                    configuration = updated
                } label: {
                    Image(systemName: "arrow.up")
                        .frame(width: 20, height: 20)
                }
                .buttonStyle(.borderless)
                .disabled(index == 0)
                .accessibilityLabel(String(localized: "Move \(tab.localizedTitle) Up"))
                .accessibilityIdentifier("settings.sidebar.moveUp.\(tab.rawValue)")

                Button {
                    var updated = configuration
                    updated.moveTab(tab, by: 1)
                    configuration = updated
                } label: {
                    Image(systemName: "arrow.down")
                        .frame(width: 20, height: 20)
                }
                .buttonStyle(.borderless)
                .disabled(index >= totalCount - 1)
                .accessibilityLabel(String(localized: "Move \(tab.localizedTitle) Down"))
                .accessibilityIdentifier("settings.sidebar.moveDown.\(tab.rawValue)")
            }
        }
        .frame(minHeight: AppTheme.Layout.cardRowMinHeight)
    }

    @ViewBuilder
    private func footerButtons(snapshot: SidebarConfiguration) -> some View {
        Button("Reset to Default Order") {
            configuration = SidebarConfiguration()
            onReset()
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
        .lineLimit(1)
        .fixedSize(horizontal: true, vertical: false)
        .disabled(snapshot.isDefault)
        .accessibilityIdentifier("settings.sidebar.resetButton")

        Button("Show Welcome Guide...") {
            onShowWelcomeGuide()
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
        .lineLimit(1)
        .fixedSize(horizontal: true, vertical: false)
        .accessibilityIdentifier("settings.sidebar.showOnboardingButton")
    }
}

// MARK: - Sub-Category Tray

private struct SubCategoryTrayView: View {
    let tab: AppNavigationTab
    let subCategories: [StudioSubCategoryDescriptor]
    @Binding var configuration: SidebarConfiguration

    @Environment(\.isWindowTransitioning) private var isWindowTransitioning
    @State private var usesTwoColumns: Bool = false
    @State private var pendingTwoColumns: Bool? = nil

    var body: some View {
        let snapshot = configuration
        let visibleCount = snapshot.visibleSubCategoryCount(for: tab)
        let totalCount = subCategories.count

        VStack(alignment: .leading, spacing: AppTheme.Spacing.sm) {
            HStack(spacing: AppTheme.Spacing.sm) {
                Text("\(visibleCount) of \(totalCount) tools visible")
                    .font(AppTheme.Typography.rowSubtitle)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)

                Spacer(minLength: AppTheme.Spacing.xs)

                Button("Show All") {
                    var updated = configuration
                    updated.showAllSubCategories(for: tab)
                    configuration = updated
                }
                .buttonStyle(.bordered)
                .controlSize(.mini)
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
                .disabled(snapshot.areAllSubCategoriesVisible(for: tab))
                .accessibilityIdentifier("settings.sidebar.showAll.\(tab.rawValue)")

                Button("Essentials Only") {
                    var updated = configuration
                    updated.applyEssentialSubCategories(for: tab)
                    configuration = updated
                }
                .buttonStyle(.bordered)
                .controlSize(.mini)
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
                .disabled(snapshot.isUsingEssentialSubCategories(for: tab))
                .accessibilityIdentifier("settings.sidebar.essentials.\(tab.rawValue)")
            }

            AppDivider()

            if usesTwoColumns {
                VStack(alignment: .leading, spacing: AppTheme.Spacing.sm) {
                    ForEach(Array(stride(from: 0, to: subCategories.count, by: 2)), id: \.self) { startIndex in
                        HStack(spacing: AppTheme.Spacing.md) {
                            subCategoryRow(for: subCategories[startIndex], snapshot: snapshot)
                                .frame(maxWidth: .infinity)

                            if startIndex + 1 < subCategories.count {
                                subCategoryRow(for: subCategories[startIndex + 1], snapshot: snapshot)
                                    .frame(maxWidth: .infinity)
                            } else {
                                Color.clear
                                    .frame(maxWidth: .infinity, minHeight: 30)
                                    .accessibilityHidden(true)
                            }
                        }
                    }
                }
            } else {
                VStack(alignment: .leading, spacing: AppTheme.Spacing.sm) {
                    ForEach(subCategories) { subCategory in
                        subCategoryRow(for: subCategory, snapshot: snapshot)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .onGeometryChange(for: Bool.self) { $0.size.width >= 640 } action: { isWide in
            if isWindowTransitioning {
                pendingTwoColumns = isWide
                return
            }
            if usesTwoColumns != isWide {
                usesTwoColumns = isWide
            }
        }
        .onChange(of: isWindowTransitioning) { _, transitioning in
            if !transitioning, let pending = pendingTwoColumns {
                pendingTwoColumns = nil
                if usesTwoColumns != pending {
                    usesTwoColumns = pending
                }
            }
        }
        .padding(AppTheme.Spacing.md)
        .background(AppTheme.Colors.elevatedSurface)
        .clipShape(RoundedRectangle(cornerRadius: AppTheme.Radius.md))
        .overlay(
            RoundedRectangle(cornerRadius: AppTheme.Radius.md)
                .strokeBorder(AppTheme.Colors.cardBorder, lineWidth: 1)
        )
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("settings.sidebar.tray.\(tab.rawValue)")
    }

    @ViewBuilder
    private func subCategoryRow(
        for subCategory: StudioSubCategoryDescriptor,
        snapshot: SidebarConfiguration
    ) -> some View {
        let isVisible = snapshot.isSubCategoryVisible(subCategory.id, in: tab)
        let isLocked = !snapshot.canHideSubCategory(subCategory.id, in: tab)

        HStack(spacing: AppTheme.Spacing.sm) {
            Image(systemName: subCategory.systemImage)
                .font(.caption)
                .foregroundStyle(.secondary)
                .frame(width: 16, alignment: .center)

            Text(subCategory.localizedTitle)
                .font(AppTheme.Typography.rowTitle)
                .lineLimit(1)
                .truncationMode(.tail)

            Spacer(minLength: AppTheme.Spacing.xs)

            if isLocked {
                Image(systemName: "lock.fill")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .accessibilityLabel(String(localized: "At least one tool must remain visible"))

                Toggle(isOn: .constant(true)) {
                    Text(subCategory.localizedTitle)
                }
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.small)
                .disabled(true)
                .accessibilityIdentifier("settings.sidebar.subcategory.\(tab.rawValue).\(subCategory.id)")
            } else {
                Toggle(
                    isOn: Binding(
                        get: { isVisible },
                        set: { newValue in
                            var updated = configuration
                            updated.setSubCategory(subCategory.id, in: tab, visible: newValue)
                            configuration = updated
                        }
                    )
                ) {
                    Text(subCategory.localizedTitle)
                }
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.small)
                .accessibilityLabel(Text(subCategory.localizedTitle))
                .accessibilityIdentifier("settings.sidebar.subcategory.\(tab.rawValue).\(subCategory.id)")
            }
        }
        .padding(.horizontal, AppTheme.Spacing.xs + 2)
        .frame(minHeight: 30)
        .background(AppTheme.Colors.cardBackground.opacity(0.65))
        .clipShape(RoundedRectangle(cornerRadius: AppTheme.Radius.sm))
    }
}
