import AppKit
import SwiftUI

/// Modal sheet displaying opt-in GitHub Releases update status, release notes, and Gatekeeper guidance.
struct UpdateCheckSheetView: View {
    private static let gatekeeperCommand = "xattr -cr /Applications/LocalConvert.app"

    @ObservedObject var checker: AppUpdateChecker
    @ObservedObject var controller: UpdateCheckSheetController
    var currentVersionOverride: String? = nil

    @State private var copiedGatekeeperCommand = false
    @State private var copyFeedbackTask: Task<Void, Never>?

    init(
        checker: AppUpdateChecker = .shared,
        controller: UpdateCheckSheetController = .shared,
        currentVersionOverride: String? = nil
    ) {
        self.checker = checker
        self.controller = controller
        self.currentVersionOverride = currentVersionOverride
    }

    private var displayedVersion: String {
        if let override = currentVersionOverride?.trimmingCharacters(in: .whitespacesAndNewlines),
           !override.isEmpty {
            return AppUpdateChecker.normalizedVersionString(override)
        }
        return checker.currentVersionString
    }

    private var availableUpdateResult: UpdateCheckResult? {
        if case .updateAvailable(let result) = checker.state,
           let url = result.releaseURL,
           url.scheme?.lowercased() == "https" {
            return result
        }
        return nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.md) {
            headerView

            AppDivider()

            statusContentView

            privacyAndGatekeeperSection

            AppDivider()

            footerView
        }
        .padding(AppTheme.Spacing.lg)
        .frame(minWidth: 460, idealWidth: 500, maxWidth: 540, minHeight: 340, idealHeight: 420, maxHeight: 500)
        .appWorkspaceSurface()
        .appPreferredColorScheme()
        .accessibilityIdentifier("updates.sheet")
        .onExitCommand {
            controller.isPresented = false
        }
        .onDisappear {
            copyFeedbackTask?.cancel()
            copyFeedbackTask = nil
        }
    }

    // MARK: - Header

    private var headerView: some View {
        HStack(spacing: AppTheme.Spacing.md) {
            appIconView
                .frame(width: 44, height: 44)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 2) {
                Text("Check for Updates")
                    .font(AppTheme.Typography.pageTitle)
                    .foregroundStyle(.primary)

                Text(
                    String(
                        localized: "Current Version: v\(displayedVersion) (Build \(checker.currentBuildString))"
                    )
                )
                .font(AppTheme.Typography.caption)
                .foregroundStyle(.secondary)
            }

            Spacer(minLength: 0)
        }
    }

    @ViewBuilder
    private var appIconView: some View {
        if let iconImage = NSApp?.applicationIconImage {
            Image(nsImage: iconImage)
                .resizable()
                .interpolation(.high)
                .aspectRatio(contentMode: .fit)
        } else {
            Image(systemName: "arrow.triangle.2.circlepath.circle.fill")
                .resizable()
                .aspectRatio(contentMode: .fit)
                .foregroundStyle(AppTheme.Colors.accent)
        }
    }

    // MARK: - State Body

    @ViewBuilder
    private var statusContentView: some View {
        switch checker.state {
        case .checking:
            checkingStateView

        case .updateAvailable(let result):
            updateAvailableView(result)

        case .upToDate(let result):
            upToDateView(result)

        case .failed(let message):
            failedStateView(message)

        case .idle:
            idleStateView
        }
    }

    private var checkingStateView: some View {
        AppCard {
            HStack(spacing: AppTheme.Spacing.md) {
                ProgressView()
                    .controlSize(.regular)

                VStack(alignment: .leading, spacing: 2) {
                    Text("Checking GitHub Releases...")
                        .font(AppTheme.Typography.cardTitle)
                    Text("Waiting for a response from GitHub Releases.")
                        .font(AppTheme.Typography.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                Spacer(minLength: 0)

                Button("Cancel") {
                    checker.cancelCheck()
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
            .padding(.vertical, AppTheme.Spacing.xs)
        }
    }

    private func updateAvailableView(_ result: UpdateCheckResult) -> some View {
        AppCard {
            VStack(alignment: .leading, spacing: AppTheme.Spacing.sm) {
                HStack(spacing: AppTheme.Spacing.sm) {
                    AppStatusBadge(text: "Update Available", tint: AppTheme.Colors.accent)

                    Text(String(localized: "Update Available: v\(result.latestVersion)"))
                        .font(AppTheme.Typography.cardTitle)
                        .foregroundStyle(.primary)

                    Spacer(minLength: 0)
                }

                ScrollView {
                    Text(
                        result.releaseNotesSummary
                            ?? String(localized: "View the full release notes and download assets on GitHub Releases.")
                    )
                    .font(AppTheme.Typography.caption)
                    .foregroundStyle(.primary)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .topLeading)
                    .padding(AppTheme.Spacing.sm)
                }
                .frame(minHeight: 72, maxHeight: 132)
                .background(AppTheme.Colors.elevatedSurface)
                .clipShape(RoundedRectangle(cornerRadius: AppTheme.Radius.sm))
                .overlay {
                    RoundedRectangle(cornerRadius: AppTheme.Radius.sm)
                        .strokeBorder(AppTheme.Colors.cardBorder, lineWidth: 1)
                }
            }
        }
    }

    private func upToDateView(_ result: UpdateCheckResult) -> some View {
        AppCard {
            HStack(alignment: .top, spacing: AppTheme.Spacing.sm) {
                Image(systemName: "checkmark.circle.fill")
                    .font(.title3)
                    .foregroundStyle(AppTheme.Colors.success)

                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: AppTheme.Spacing.sm) {
                        AppStatusBadge(text: "Up to Date", tint: AppTheme.Colors.success)
                        Spacer(minLength: 0)
                    }

                    Text(String(localized: "You are up to date (v\(result.currentVersion))."))
                        .font(AppTheme.Typography.cardTitle)
                        .foregroundStyle(.primary)

                    Text(
                        String(
                            localized: "Last checked: \(formattedTimestamp(result.checkedAt))"
                        )
                    )
                    .font(AppTheme.Typography.caption)
                    .foregroundStyle(.secondary)
                }

                Spacer(minLength: 0)
            }
            .padding(.vertical, AppTheme.Spacing.xxs)
        }
    }

    private func failedStateView(_ message: String) -> some View {
        AppInfoBanner(
            style: .warning,
            message: message,
            actionTitle: String(localized: "Try Again"),
            onAction: {
                startCheck()
            }
        )
    }

    private var idleStateView: some View {
        AppCard {
            VStack(alignment: .leading, spacing: AppTheme.Spacing.sm) {
                Text("LocalConvert never checks for updates automatically in the background. A single network request to GitHub Releases is made only when you click Check for Updates.")
                    .font(AppTheme.Typography.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                HStack {
                    Button {
                        startCheck()
                    } label: {
                        Label("Check Now", systemImage: "arrow.clockwise.circle")
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)

                    Spacer(minLength: 0)
                }
            }
        }
    }

    // MARK: - Privacy & Gatekeeper Section

    private var privacyAndGatekeeperSection: some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.xs + 2) {
            HStack(alignment: .top, spacing: AppTheme.Spacing.xs + 2) {
                Image(systemName: "lock.shield")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.top, 1)

                Text("All conversions run 100% offline. Only this manual check contacts GitHub Releases.")
                    .font(AppTheme.Typography.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            VStack(alignment: .leading, spacing: AppTheme.Spacing.xs) {
                Text("If macOS Gatekeeper blocks a manually downloaded release:")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                HStack(spacing: AppTheme.Spacing.sm) {
                    Text(Self.gatekeeperCommand)
                        .font(.caption.monospaced())
                        .textSelection(.enabled)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .frame(maxWidth: .infinity, alignment: .leading)

                    Button {
                        copyGatekeeperCommand()
                    } label: {
                        Label(
                            copiedGatekeeperCommand ? String(localized: "Copied") : String(localized: "Copy"),
                            systemImage: copiedGatekeeperCommand ? "checkmark" : "doc.on.doc"
                        )
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
                    .accessibilityIdentifier("updates.sheet.copyGatekeeperCmd")
                }
                .padding(.horizontal, AppTheme.Spacing.sm)
                .padding(.vertical, AppTheme.Spacing.xs + 2)
                .background(AppTheme.Colors.elevatedSurface)
                .clipShape(RoundedRectangle(cornerRadius: AppTheme.Radius.sm))
                .overlay {
                    RoundedRectangle(cornerRadius: AppTheme.Radius.sm)
                        .strokeBorder(AppTheme.Colors.cardBorder, lineWidth: 1)
                }
            }
        }
    }

    // MARK: - Footer

    private var footerView: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: AppTheme.Spacing.sm) {
                checkAgainButton
                downloadButton
                Spacer(minLength: AppTheme.Spacing.sm)
                doneButton
            }

            VStack(alignment: .trailing, spacing: AppTheme.Spacing.xs) {
                HStack(spacing: AppTheme.Spacing.sm) {
                    checkAgainButton
                    Spacer(minLength: 0)
                    doneButton
                }
                if availableUpdateResult != nil {
                    HStack {
                        Spacer(minLength: 0)
                        downloadButton
                    }
                }
            }
        }
    }

    private var checkAgainButton: some View {
        Button("Check Again") {
            startCheck()
        }
        .buttonStyle(.bordered)
        .controlSize(.regular)
        .disabled(checker.isChecking)
        .accessibilityIdentifier("updates.sheet.checkAgain")
    }

    @ViewBuilder
    private var downloadButton: some View {
        if let result = availableUpdateResult,
           let url = result.releaseURL,
           url.scheme?.lowercased() == "https" {
            Button("Download on GitHub") {
                openReleaseURL(url)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.regular)
            .accessibilityIdentifier("updates.sheet.download")
        }
    }

    private var doneButton: some View {
        Group {
            if availableUpdateResult != nil {
                Button("Done") {
                    controller.isPresented = false
                }
                .buttonStyle(.bordered)
            } else {
                Button("Done") {
                    controller.isPresented = false
                }
                .buttonStyle(.borderedProminent)
            }
        }
        .controlSize(.regular)
        .keyboardShortcut(.defaultAction)
        .accessibilityIdentifier("updates.sheet.done")
    }

    // MARK: - Actions

    private func startCheck() {
        Task { @MainActor [checker] in
            _ = try? await checker.checkForUpdates()
        }
    }

    private func openReleaseURL(_ url: URL) {
        guard url.scheme?.lowercased() == "https" else { return }
        NSWorkspace.shared.open(url)
    }

    private func copyGatekeeperCommand() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(Self.gatekeeperCommand, forType: .string)
        copiedGatekeeperCommand = true
        copyFeedbackTask?.cancel()
        copyFeedbackTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled else { return }
            copiedGatekeeperCommand = false
        }
    }

    private func formattedTimestamp(_ date: Date) -> String {
        date.formatted(date: .abbreviated, time: .shortened)
    }
}
