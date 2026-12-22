import SwiftUI

/// First-launch welcome sheet allowing users to pick a starting sidebar workflow profile
/// while preserving access to every tool via Command Palette and Settings.
struct OnboardingWelcomeSheetView: View {
    @ObservedObject var controller: OnboardingController
    @State private var selectedProfile: OnboardingWorkflowProfile = .fullStudio

    var onApplyProfile: ((OnboardingWorkflowProfile) -> Void)?
    var onMarkCompleted: (() -> Void)?

    init(
        controller: OnboardingController = .shared,
        onApplyProfile: ((OnboardingWorkflowProfile) -> Void)? = nil,
        onMarkCompleted: (() -> Void)? = nil
    ) {
        self.controller = controller
        self.onApplyProfile = onApplyProfile
        self.onMarkCompleted = onMarkCompleted
    }

    private let profileColumns: [GridItem] = [
        GridItem(.flexible(), spacing: AppTheme.Spacing.sm),
        GridItem(.flexible(), spacing: AppTheme.Spacing.sm)
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.md) {
            headerView

            AppDivider()

            ScrollView {
                VStack(alignment: .leading, spacing: AppTheme.Spacing.md) {
                    LazyVGrid(columns: profileColumns, spacing: AppTheme.Spacing.sm) {
                        ForEach(OnboardingWorkflowProfile.allCases) { profile in
                            profileCard(for: profile)
                        }
                    }

                    AppInfoBanner(
                        style: .info,
                        message: LocalizedStringKey(
                            "Tip: Press ⌘K anytime to jump to any tool in the Command Palette, and use the Contextual SmartBar to adjust format settings in-place."
                        ),
                        icon: "command"
                    )
                }
            }

            AppDivider()

            footerView
        }
        .padding(AppTheme.Spacing.lg)
        .frame(minWidth: 580, idealWidth: 640, maxWidth: 680, minHeight: 420, idealHeight: 480, maxHeight: 520)
        .appWorkspaceSurface()
        .appPreferredColorScheme()
        .accessibilityIdentifier("onboarding.welcomeSheet")
        .onExitCommand {
            controller.skip(onMarkCompleted: onMarkCompleted)
        }
    }

    // MARK: - Subviews

    private var headerView: some View {
        HStack(spacing: AppTheme.Spacing.md) {
            ZStack {
                RoundedRectangle(cornerRadius: AppTheme.Radius.md)
                    .fill(AppTheme.Colors.accentTint)
                    .frame(width: 44, height: 44)
                Image(systemName: "arrow.triangle.2.circlepath.circle.fill")
                    .font(.title2)
                    .foregroundStyle(AppTheme.Colors.accent)
            }
            .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: AppTheme.Spacing.xxs) {
                Text("Welcome to LocalConvert")
                    .font(AppTheme.Typography.pageTitle)
                    .foregroundStyle(.primary)

                Text("Choose a starting workspace layout. All tools remain available anytime via ⌘K Command Palette or Settings.")
                    .font(AppTheme.Typography.subheadline)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Spacer(minLength: 0)
        }
    }

    private func profileCard(for profile: OnboardingWorkflowProfile) -> some View {
        let isSelected = selectedProfile == profile
        let toolCountText = String(localized: "\(profile.visibleTabs.count) tools")

        return Button {
            selectedProfile = profile
        } label: {
            VStack(alignment: .leading, spacing: AppTheme.Spacing.xs) {
                HStack(spacing: AppTheme.Spacing.xs) {
                    Image(systemName: profile.systemImage)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(isSelected ? AppTheme.Colors.accent : .secondary)
                        .frame(width: 20, alignment: .leading)

                    Spacer(minLength: 0)

                    AppStatusBadge(
                        text: toolCountText,
                        tint: isSelected ? AppTheme.Colors.accent : .secondary,
                        style: .capsule
                    )

                    if isSelected {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.subheadline)
                            .foregroundStyle(AppTheme.Colors.accent)
                    }
                }

                Text(profile.localizedTitle)
                    .font(AppTheme.Typography.cardTitle)
                    .foregroundStyle(.primary)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)

                Text(profile.localizedSubtitle)
                    .font(AppTheme.Typography.caption)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)

                Spacer(minLength: 0)
            }
            .padding(AppTheme.Spacing.md)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(isSelected ? AppTheme.Colors.accentTint.opacity(0.6) : AppTheme.Colors.cardBackground)
            .clipShape(RoundedRectangle(cornerRadius: AppTheme.Radius.md))
            .overlay(
                RoundedRectangle(cornerRadius: AppTheme.Radius.md)
                    .strokeBorder(
                        isSelected ? AppTheme.Colors.accent : AppTheme.Colors.cardBorder,
                        lineWidth: isSelected ? 1.5 : 1
                    )
            )
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(profile.localizedTitle)
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : [.isButton])
        .help(profile.localizedSubtitle)
        .accessibilityIdentifier("onboarding.profile.\(profile.rawValue)")
    }

    private var footerView: some View {
        HStack(spacing: AppTheme.Spacing.sm) {
            Spacer(minLength: 0)

            Button("Skip") {
                controller.skip(onMarkCompleted: onMarkCompleted)
            }
            .buttonStyle(.bordered)
            .accessibilityIdentifier("onboarding.skipButton")

            Button("Get Started") {
                controller.complete(
                    with: selectedProfile,
                    onApply: onApplyProfile,
                    onMarkCompleted: onMarkCompleted
                )
            }
            .buttonStyle(.borderedProminent)
            .keyboardShortcut(.defaultAction)
            .accessibilityIdentifier("onboarding.getStartedButton")
        }
    }
}
