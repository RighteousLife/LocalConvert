import SwiftUI

/// Settings section allowing users to show/hide optional sidebar tabs, reorder them,
/// customize studio sub-category visibility, reset to the default order, and reopen the onboarding welcome guide.
struct SidebarCustomizationSettingsSection: View {
    @Binding var configuration: SidebarConfiguration
    var onReset: () -> Void
    var onShowWelcomeGuide: () -> Void

    @State private var expandedTabs: Set<AppNavigationTab> = []

    init(
        configuration: Binding<SidebarConfiguration>,
        onReset: @escaping () -> Void = {},
        onShowWelcomeGuide: @escaping () -> Void = {}
    ) {
        self._configuration = configuration
        self.onReset = onReset
        self.onShowWelcomeGuide = onShowWelcomeGuide
    }

    var body: some View {
        let snapshot = configuration
        let orderedTabs = snapshot.orderedTabs

        Section("Sidebar & Navigation") {
            Text("Reorder sidebar destinations or hide tools you rarely use. Hidden tools stay accessible via ⌘K Command Palette.")
                .font(AppTheme.Typography.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            ForEach(Array(orderedTabs.enumerated()), id: \.element.id) { index, tab in
                sidebarRowGroup(
                    for: tab,
                    at: index,
                    totalCount: orderedTabs.count,
                    snapshot: snapshot
                )
            }

            HStack(spacing: AppTheme.Spacing.sm) {
                footerButtons(snapshot: snapshot)
                Spacer(minLength: 0)
            }
        }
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
                VStack(alignment: .leading, spacing: AppTheme.Spacing.xxs) {
                    ForEach(subCategories) { subCategory in
                        subCategoryRow(for: subCategory, in: tab, snapshot: snapshot)
                    }
                }
                .padding(.leading, 26)
                .padding(.top, AppTheme.Spacing.xxs)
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
                .font(AppTheme.Typography.body)
                .lineLimit(1)
                .truncationMode(.tail)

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
    }

    @ViewBuilder
    private func subCategoryRow(
        for subCategory: StudioSubCategoryDescriptor,
        in tab: AppNavigationTab,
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
                .font(AppTheme.Typography.subheadline)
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
                .controlSize(.mini)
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
                .controlSize(.mini)
                .accessibilityLabel(Text(subCategory.localizedTitle))
                .accessibilityIdentifier("settings.sidebar.subcategory.\(tab.rawValue).\(subCategory.id)")
            }
        }
        .padding(.vertical, 1)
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
