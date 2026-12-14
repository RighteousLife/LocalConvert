import SwiftUI

/// Compact Spotify Local Files compatibility diagnostic and 1-click optimizer card.
struct SpotifyCompatibilityCard: View {
    let reports: [SpotifyCompatibilityReport]
    @Binding var targetFormat: SpotifyTargetFormat
    @Binding var overwriteOriginal: Bool
    let isOptimizing: Bool
    let statusMessage: String?
    let onMakeSpotifyReady: () -> Void

    private var aggregateLevel: SpotifyCompatibilityLevel {
        if reports.contains(where: { $0.level == .incompatible }) {
            return .incompatible
        }
        if reports.contains(where: { $0.level == .warnings }) {
            return .warnings
        }
        return .ready
    }

    private var tintColor: Color {
        switch aggregateLevel {
        case .ready: return AppTheme.Colors.success
        case .warnings: return AppTheme.Colors.warning
        case .incompatible: return AppTheme.Colors.error
        }
    }

    private var allIssues: [SpotifyCompatibilityIssue] {
        var seen = Set<String>()
        var merged: [SpotifyCompatibilityIssue] = []
        for report in reports {
            for issue in report.issues {
                let key = "\(issue.id):\(issue.message)"
                if !seen.contains(key) {
                    seen.insert(key)
                    merged.append(issue)
                }
            }
        }
        return merged
    }

    private var allCanUseFastPath: Bool {
        guard !reports.isEmpty else { return false }
        return reports.allSatisfy { report in
            let ext = report.url.pathExtension.lowercased()
            let codec = report.technicalInfo.codecName.lowercased()
            if targetFormat == .mp3_320 {
                return ext == "mp3" && codec == "mp3" && !report.technicalInfo.hasVideoStream
            } else {
                return (ext == "m4a" || ext == "mp4") && codec == "aac" && !report.technicalInfo.hasVideoStream
            }
        }
    }

    var body: some View {
        SettingsSectionContainer(title: "Spotify Local Files") {
            VStack(alignment: .leading, spacing: AppTheme.Spacing.sm) {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: AppTheme.Spacing.sm) {
                        statusSummaryRow
                        Spacer(minLength: AppTheme.Spacing.xs)
                        optimizeActionButton
                    }

                    VStack(alignment: .leading, spacing: AppTheme.Spacing.xs) {
                        statusSummaryRow
                        HStack {
                            Spacer(minLength: 0)
                            optimizeActionButton
                        }
                    }
                }

                if !allIssues.isEmpty {
                    VStack(alignment: .leading, spacing: AppTheme.Spacing.xs) {
                        ForEach(allIssues.prefix(5)) { issue in
                            HStack(alignment: .top, spacing: AppTheme.Spacing.xs) {
                                Image(systemName: issue.severity == .error ? "xmark.circle.fill" : "exclamationmark.triangle.fill")
                                    .font(.caption)
                                    .foregroundStyle(issue.severity == .error ? AppTheme.Colors.error : AppTheme.Colors.warning)
                                Text(issue.message)
                                    .font(AppTheme.Typography.rowSubtitle)
                                    .foregroundStyle(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    }
                } else if !reports.isEmpty {
                    Text("Ready for Spotify Local Files playback on Mac & iPhone with clean tags and cover art.")
                        .font(AppTheme.Typography.rowSubtitle)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                SettingsRowDivider()

                SettingsLabeledRow("Target Format") {
                    SettingsPopUpPicker(
                        selection: $targetFormat,
                        options: SpotifyTargetFormat.allCases.map {
                            SettingsPopUpOption(value: $0, title: String(localized: String.LocalizationValue($0.rawValue)))
                        },
                        width: 224,
                        accessibilityLabel: String(localized: "Spotify target format"),
                        accessibilityIdentifier: "metadata.spotify.targetFormat"
                    )
                }

                SettingsToggleRow(
                    "Overwrite / Replace Original",
                    subtitle: "Same extension replaces atomically; different extension moves old file safely to Trash.",
                    isOn: $overwriteOriginal,
                    accessibilityIdentifier: "metadata.spotify.overwriteToggle"
                )

                if allCanUseFastPath && !reports.isEmpty {
                    AppInfoBanner(
                        style: .info,
                        message: "Smart Fast Path active: audio stream will be remuxed losslessly (-c:a copy) without re-encoding."
                    )
                }

                if let statusMessage {
                    AppInfoBanner(style: .success, message: statusMessage)
                }
            }
        }
        .accessibilityIdentifier("metadata.audio.spotifyCard")
    }

    private var statusSummaryRow: some View {
        HStack(spacing: AppTheme.Spacing.xs) {
            Circle()
                .fill(tintColor)
                .frame(width: 8, height: 8)
            AppStatusBadge(
                text: String(localized: String.LocalizationValue(aggregateLevel.rawValue)),
                tint: tintColor,
                style: .rounded
            )
            if reports.count > 1 {
                Text("\(reports.count) selected")
                    .font(AppTheme.Typography.rowSubtitle)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var optimizeActionButton: some View {
        Button(action: onMakeSpotifyReady) {
            HStack(spacing: AppTheme.Spacing.xs) {
                if isOptimizing {
                    ProgressView()
                        .controlSize(.small)
                } else {
                    Image(systemName: "checkmark.seal.fill")
                }
                Text("Make Spotify-Ready")
                    .fontWeight(.semibold)
                    .lineLimit(1)
            }
        }
        .buttonStyle(.borderedProminent)
        .controlSize(.small)
        .fixedSize(horizontal: true, vertical: false)
        .disabled(reports.isEmpty || isOptimizing)
        .accessibilityIdentifier("metadata.spotify.optimizeButton")
    }
}
