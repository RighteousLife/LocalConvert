import SwiftUI

/// Settings section allowing users to show/hide optional sidebar tabs, reorder them,
/// reset to the default order, and reopen the onboarding welcome guide.
struct SidebarCustomizationSettingsSection: View {
    @Binding var configuration: SidebarConfiguration
    var onReset: () -> Void
    var onShowWelcomeGuide: () -> Void

    init(
        configuration: Binding<SidebarConfiguration>,
        onReset: @escaping () -> Void = {},
        onShowWelcomeGuide: @escaping () -> Void = {}
    ) {
        self._configuration = configuration
        self.onReset = onReset
        self.onShowWelcomeGuide = onShowWelcomeGuide
    }

    private var isAlreadyDefault: Bool {
        configuration.isDefaultOrder && configuration.hiddenTabIDs.isEmpty
    }

    var body: some View {
        let orderedTabs = configuration.orderedTabs

        Section("Sidebar & Navigation") {
            Text("Reorder sidebar destinations or hide tools you rarely use. Hidden tools stay accessible via ⌘K Command Palette.")
                .font(AppTheme.Typography.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            ForEach(Array(orderedTabs.enumerated()), id: \.element.id) { index, tab in
                sidebarRow(for: tab, at: index, totalCount: orderedTabs.count)
            }

            ViewThatFits(in: .horizontal) {
                HStack(spacing: AppTheme.Spacing.sm) {
                    footerButtons
                }
                VStack(alignment: .leading, spacing: AppTheme.Spacing.xs) {
                    footerButtons
                }
            }
        }
    }

    // MARK: - Rows & Controls

    @ViewBuilder
    private func sidebarRow(for tab: AppNavigationTab, at index: Int, totalCount: Int) -> some View {
        let isLocked = !configuration.canHide(tab)

        HStack(spacing: AppTheme.Spacing.sm) {
            Image(systemName: tab.iconName)
                .foregroundStyle(.secondary)
                .frame(width: 18, alignment: .center)

            Text(tab.localizedTitle)
                .font(AppTheme.Typography.body)
                .lineLimit(1)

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
                        get: { configuration.isTabVisible(tab) },
                        set: { configuration.setVisibility($0, for: tab) }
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
                    configuration.moveTab(tab, by: -1)
                } label: {
                    Image(systemName: "arrow.up")
                        .frame(width: 20, height: 20)
                }
                .buttonStyle(.borderless)
                .disabled(index == 0)
                .accessibilityLabel(String(localized: "Move \(tab.localizedTitle) Up"))
                .accessibilityIdentifier("settings.sidebar.moveUp.\(tab.rawValue)")

                Button {
                    configuration.moveTab(tab, by: 1)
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
    private var footerButtons: some View {
        Button("Reset to Default Order") {
            configuration.resetToDefault()
            onReset()
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
        .disabled(isAlreadyDefault)
        .accessibilityIdentifier("settings.sidebar.resetButton")

        Button("Show Welcome Guide...") {
            onShowWelcomeGuide()
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
        .accessibilityIdentifier("settings.sidebar.showOnboardingButton")
    }
}
