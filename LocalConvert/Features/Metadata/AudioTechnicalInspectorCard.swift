import SwiftUI

/// Displays deep technical audio properties from `AudioTechnicalInfo` in a compact, responsive card.
struct AudioTechnicalInspectorCard: View {
    let info: AudioTechnicalInfo?
    let isLoading: Bool

    var body: some View {
        SettingsSectionContainer(title: "Audio Technical Inspector") {
            if isLoading && info == nil {
                HStack(spacing: AppTheme.Spacing.sm) {
                    ProgressView()
                        .controlSize(.small)
                    Text("Inspecting audio stream...")
                        .font(AppTheme.Typography.rowSubtitle)
                        .foregroundStyle(.secondary)
                }
                .padding(.vertical, AppTheme.Spacing.xs)
            } else if let info {
                VStack(alignment: .leading, spacing: AppTheme.Spacing.sm) {
                    // Top summary badges
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: AppTheme.Spacing.xs) {
                            summaryBadges(info)
                            Spacer(minLength: 0)
                        }
                        VStack(alignment: .leading, spacing: AppTheme.Spacing.xs) {
                            summaryBadges(info)
                        }
                    }

                    SettingsRowDivider()

                    // Responsive 2-column or 1-column spec grid
                    ViewThatFits(in: .horizontal) {
                        HStack(alignment: .top, spacing: AppTheme.Spacing.lg) {
                            leftSpecs(info)
                                .frame(maxWidth: .infinity, alignment: .leading)
                            rightSpecs(info)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }

                        VStack(alignment: .leading, spacing: AppTheme.Spacing.xs) {
                            leftSpecs(info)
                            rightSpecs(info)
                        }
                    }

                    if let art = info.artworkInfo {
                        SettingsRowDivider()
                        specRow(label: String(localized: "Embedded Cover"), value: art.summaryBadge)
                    }

                    if info.replayGainTrack != nil || info.replayGainAlbum != nil || info.lufs != nil {
                        SettingsRowDivider()
                        VStack(alignment: .leading, spacing: AppTheme.Spacing.xs) {
                            if let rgTrack = info.replayGainTrack {
                                specRow(label: String(localized: "ReplayGain (Track)"), value: rgTrack)
                            }
                            if let rgAlbum = info.replayGainAlbum {
                                specRow(label: String(localized: "ReplayGain (Album)"), value: rgAlbum)
                            }
                            if let lufs = info.lufs {
                                specRow(label: String(localized: "Loudness"), value: String(format: "%.1f LUFS", lufs))
                            }
                        }
                    }
                }
            } else {
                Text("Select a track to inspect codec, sample rate, bit depth, tag standard, and artwork details.")
                    .font(AppTheme.Typography.rowSubtitle)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .accessibilityIdentifier("metadata.audio.technicalInspector")
    }

    @ViewBuilder
    private func summaryBadges(_ info: AudioTechnicalInfo) -> some View {
        AppStatusBadge(text: info.containerFormat, tint: AppTheme.Colors.accent, style: .rounded)
        AppStatusBadge(
            text: info.isLossySource ? String(localized: "Lossy") : String(localized: "Lossless"),
            tint: info.isLossySource ? AppTheme.Colors.warning : AppTheme.Colors.success,
            style: .rounded
        )
        AppStatusBadge(text: info.tagStandard.rawValue, tint: .secondary, style: .rounded)
        if let bitDepth = info.bitDepth {
            AppStatusBadge(text: "\(bitDepth)-bit", tint: .secondary, style: .rounded)
        }
    }

    @ViewBuilder
    private func leftSpecs(_ info: AudioTechnicalInfo) -> some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.xs) {
            specRow(label: String(localized: "Codec"), value: info.codecName.uppercased())
            specRow(label: String(localized: "Bitrate"), value: info.formattedBitrate)
            specRow(label: String(localized: "Sample Rate"), value: info.formattedSampleRate)
            specRow(label: String(localized: "Bit Depth"), value: info.bitDepth.map { "\($0)-bit" } ?? "—")
        }
    }

    @ViewBuilder
    private func rightSpecs(_ info: AudioTechnicalInfo) -> some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.xs) {
            specRow(label: String(localized: "Channels"), value: info.formattedChannels)
            specRow(label: String(localized: "Duration"), value: info.formattedDuration)
            specRow(label: String(localized: "File Size"), value: info.formattedFileSize)
            specRow(label: String(localized: "Tag Standard"), value: info.tagStandard.rawValue)
        }
    }

    @ViewBuilder
    private func specRow(label: String, value: String) -> some View {
        HStack(spacing: AppTheme.Spacing.sm) {
            Text(label)
                .font(AppTheme.Typography.rowSubtitle)
                .foregroundStyle(.secondary)
                .lineLimit(1)
            Spacer(minLength: AppTheme.Spacing.xs)
            Text(value)
                .font(AppTheme.Typography.monoCaption)
                .foregroundStyle(.primary)
                .lineLimit(1)
                .truncationMode(.tail)
        }
    }
}
