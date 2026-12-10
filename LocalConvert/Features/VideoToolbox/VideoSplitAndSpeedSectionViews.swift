import SwiftUI

// MARK: - 9. Split Video Section

struct VideoSplitSectionView: View {
    @ObservedObject var store: VideoToolboxStore
    let outputDirectory: URL
    let detailWidth: CGFloat

    @State private var mode: VideoSplitMode = .byDuration
    @State private var segmentDurationSeconds: Double = 30.0
    @State private var targetChunkSizeMB: Double = 25.0
    @State private var frameAccurateReencode: Bool = false

    private static let durationPresets: [Double] = [15, 30, 60, 120]
    private static let sizeMBPresets: [Double] = [10, 25, 50, 100]

    private var estimateSummary: String? {
        guard let info = store.primaryMediaInfo,
              let inputURL = store.primaryVideoURL,
              info.duration.isFinite, info.duration > 0 else {
            return nil
        }

        let probeRequest = VideoSplitRequest(
            inputURL: inputURL,
            outputDirectory: outputDirectory,
            mode: mode,
            segmentDurationSeconds: segmentDurationSeconds,
            targetChunkSizeMB: targetChunkSizeMB,
            frameAccurateReencode: frameAccurateReencode
        )
        guard let segDuration = try? VideoSplitAndSpeedEngine.computeSegmentDurationSeconds(
            for: probeRequest,
            mediaInfo: info
        ), segDuration > 0 else {
            return nil
        }

        let chunkCount = max(1, Int(ceil(info.duration / segDuration)))
        let segText = String(format: "%.1f", segDuration)
        return String(localized: "Estimated ~\(chunkCount) segments (~\(segText)s each)")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.md) {
            AppCard(title: "Split Video", icon: "square.split.2x1") {
                VStack(alignment: .leading, spacing: AppTheme.Spacing.sm) {
                    videoLabeledControl(title: "Split Mode", wide: detailWidth >= 520) {
                        modePicker
                    }

                    if mode == .byDuration {
                        LazyVGrid(
                            columns: [GridItem(.adaptive(minimum: 68, maximum: 110), spacing: AppTheme.Spacing.xs)],
                            alignment: .leading,
                            spacing: AppTheme.Spacing.xs
                        ) {
                            ForEach(Self.durationPresets, id: \.self) { seconds in
                                let isSelected = abs(segmentDurationSeconds - seconds) < 0.5
                                Button {
                                    segmentDurationSeconds = seconds
                                } label: {
                                    Text("\(Int(seconds))s")
                                        .lineLimit(1)
                                        .frame(maxWidth: .infinity)
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                                .tint(isSelected ? AppTheme.Colors.accent : nil)
                            }
                        }

                        if detailWidth >= 520 {
                            HStack(spacing: AppTheme.Spacing.sm) {
                                Text("Segment Duration")
                                    .font(AppTheme.Typography.rowTitle)
                                    .foregroundStyle(.primary)
                                    .lineLimit(1)
                                    .frame(width: 148, alignment: .leading)
                                Slider(value: $segmentDurationSeconds, in: 2...1800, step: 1)
                                Stepper("", value: $segmentDurationSeconds, in: 2...1800, step: 5)
                                    .labelsHidden()
                                    .controlSize(.small)
                                Text("\(Int(segmentDurationSeconds.rounded())) s")
                                    .font(AppTheme.Typography.monoCaption)
                                    .foregroundStyle(.secondary)
                                    .frame(minWidth: 54, alignment: .trailing)
                            }
                            .frame(minHeight: AppTheme.Layout.cardRowMinHeight)
                        } else {
                            VStack(alignment: .leading, spacing: AppTheme.Spacing.xxs) {
                                HStack(spacing: AppTheme.Spacing.sm) {
                                    Text("Segment Duration")
                                        .font(AppTheme.Typography.rowTitle)
                                        .foregroundStyle(.primary)
                                        .lineLimit(1)
                                    Spacer(minLength: 0)
                                    Stepper("", value: $segmentDurationSeconds, in: 2...1800, step: 5)
                                        .labelsHidden()
                                        .controlSize(.small)
                                    Text("\(Int(segmentDurationSeconds.rounded())) s")
                                        .font(AppTheme.Typography.monoCaption)
                                        .foregroundStyle(.secondary)
                                        .frame(minWidth: 48, alignment: .trailing)
                                }
                                Slider(value: $segmentDurationSeconds, in: 2...1800, step: 1)
                            }
                        }
                    } else {
                        LazyVGrid(
                            columns: [GridItem(.adaptive(minimum: 72, maximum: 115), spacing: AppTheme.Spacing.xs)],
                            alignment: .leading,
                            spacing: AppTheme.Spacing.xs
                        ) {
                            ForEach(Self.sizeMBPresets, id: \.self) { mb in
                                let isSelected = abs(targetChunkSizeMB - mb) < 0.5
                                Button {
                                    targetChunkSizeMB = mb
                                } label: {
                                    Text("\(Int(mb)) MB")
                                        .lineLimit(1)
                                        .frame(maxWidth: .infinity)
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                                .tint(isSelected ? AppTheme.Colors.accent : nil)
                            }
                        }

                        if detailWidth >= 520 {
                            HStack(spacing: AppTheme.Spacing.sm) {
                                Text("Target Chunk Size")
                                    .font(AppTheme.Typography.rowTitle)
                                    .foregroundStyle(.primary)
                                    .lineLimit(1)
                                    .frame(width: 148, alignment: .leading)
                                Slider(value: $targetChunkSizeMB, in: 2...2000, step: 1)
                                Stepper("", value: $targetChunkSizeMB, in: 2...2000, step: 5)
                                    .labelsHidden()
                                    .controlSize(.small)
                                Text("\(Int(targetChunkSizeMB.rounded())) MB")
                                    .font(AppTheme.Typography.monoCaption)
                                    .foregroundStyle(.secondary)
                                    .frame(minWidth: 64, alignment: .trailing)
                            }
                            .frame(minHeight: AppTheme.Layout.cardRowMinHeight)
                        } else {
                            VStack(alignment: .leading, spacing: AppTheme.Spacing.xxs) {
                                HStack(spacing: AppTheme.Spacing.sm) {
                                    Text("Target Chunk Size")
                                        .font(AppTheme.Typography.rowTitle)
                                        .foregroundStyle(.primary)
                                        .lineLimit(1)
                                    Spacer(minLength: 0)
                                    Stepper("", value: $targetChunkSizeMB, in: 2...2000, step: 5)
                                        .labelsHidden()
                                        .controlSize(.small)
                                    Text("\(Int(targetChunkSizeMB.rounded())) MB")
                                        .font(AppTheme.Typography.monoCaption)
                                        .foregroundStyle(.secondary)
                                        .frame(minWidth: 56, alignment: .trailing)
                                }
                                Slider(value: $targetChunkSizeMB, in: 2...2000, step: 1)
                            }
                        }
                    }

                    Toggle("Frame-accurate re-encode (slower)", isOn: $frameAccurateReencode)
                        .font(AppTheme.Typography.rowTitle)
                        .accessibilityIdentifier("videoToolbox.split.reencode")

                    Text(
                        frameAccurateReencode
                            ? LocalizedStringKey("Forces keyframes at each split point for exact cuts.")
                            : LocalizedStringKey("Fast lossless stream copy aligned to nearest keyframe.")
                    )
                    .font(AppTheme.Typography.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                    if let estimateSummary {
                        AppInfoBanner(style: .info, message: estimateSummary)
                    }
                }
            }

            HStack {
                Spacer(minLength: 0)
                Button {
                    runSplit()
                } label: {
                    Label("Split Video", systemImage: "square.split.2x1")
                        .lineLimit(1)
                }
                .buttonStyle(.borderedProminent)
                .disabled(store.primaryVideoURL == nil || store.isRunning)
                .fixedSize(horizontal: true, vertical: false)
                .accessibilityIdentifier("videoToolbox.split.run")
            }
        }
    }

    @ViewBuilder
    private var modePicker: some View {
        if detailWidth >= 520 {
            Picker("Split Mode", selection: $mode) {
                ForEach(VideoSplitMode.allCases) { item in
                    Text(item.localizedTitle).tag(item)
                }
            }
            .labelsHidden()
            .pickerStyle(.segmented)
            .fixedSize(horizontal: true, vertical: false)
            .accessibilityIdentifier("videoToolbox.split.mode")
        } else {
            SettingsPopUpPicker(
                selection: $mode,
                options: VideoSplitMode.allCases.map {
                    SettingsPopUpOption(value: $0, title: $0.localizedTitle)
                },
                width: videoPickerWidth(for: detailWidth),
                accessibilityLabel: String(localized: "Split Mode"),
                accessibilityIdentifier: "videoToolbox.split.mode"
            )
        }
    }

    private func runSplit() {
        guard let inputURL = store.primaryVideoURL else { return }
        let request = VideoSplitRequest(
            inputURL: inputURL,
            outputDirectory: outputDirectory,
            mode: mode,
            segmentDurationSeconds: segmentDurationSeconds,
            targetChunkSizeMB: targetChunkSizeMB,
            frameAccurateReencode: frameAccurateReencode,
            existingFileHandling: .createUnique
        )
        store.runOperation(title: String(localized: "Splitting video...")) { progress in
            try await VideoSplitAndSpeedEngine.splitVideo(request, progress: progress)
        }
    }
}

// MARK: - 10. Speed Control Section

struct VideoSpeedSectionView: View {
    @ObservedObject var store: VideoToolboxStore
    let outputDirectory: URL
    let detailWidth: CGFloat

    @State private var speedMultiplier: Double = 2.0
    @State private var muteAudio: Bool = false

    private static let speedPresets: [Double] = [0.25, 0.5, 1.5, 2.0, 3.0, 4.0]

    private var estimatedDurationMessage: String? {
        guard let info = store.primaryMediaInfo,
              info.duration.isFinite, info.duration > 0 else {
            return nil
        }
        let clampedSpeed = min(4.0, max(0.25, speedMultiplier))
        let newDuration = info.duration / clampedSpeed
        let srcStr = String(format: "%.1f", info.duration)
        let dstStr = String(format: "%.1f", newDuration)
        return String(localized: "Estimated duration: \(dstStr)s (from \(srcStr)s)")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.md) {
            AppCard(title: "Playback Speed", icon: "gauge.with.dots.needle.67percent") {
                VStack(alignment: .leading, spacing: AppTheme.Spacing.sm) {
                    LazyVGrid(
                        columns: [GridItem(.adaptive(minimum: 64, maximum: 96), spacing: AppTheme.Spacing.xs)],
                        alignment: .leading,
                        spacing: AppTheme.Spacing.xs
                    ) {
                        ForEach(Self.speedPresets, id: \.self) { preset in
                            let isSelected = abs(speedMultiplier - preset) < 0.01
                            Button {
                                speedMultiplier = preset
                            } label: {
                                Text(formatMultiplier(preset))
                                    .lineLimit(1)
                                    .frame(maxWidth: .infinity)
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                            .tint(isSelected ? AppTheme.Colors.accent : nil)
                        }
                    }

                    videoSliderRow(
                        title: "Speed Multiplier",
                        wide: detailWidth >= 520,
                        value: $speedMultiplier,
                        range: 0.25...4.0,
                        step: 0.05,
                        formatted: formatMultiplier(speedMultiplier),
                        valueWidth: 54,
                        accessibilityIdentifier: "videoToolbox.speed.multiplier"
                    )

                    Toggle("Mute audio track", isOn: $muteAudio)
                        .font(AppTheme.Typography.rowTitle)
                        .accessibilityIdentifier("videoToolbox.speed.mute")

                    if let estimatedDurationMessage {
                        AppInfoBanner(style: .info, message: estimatedDurationMessage)
                    }
                }
            }

            HStack {
                Spacer(minLength: 0)
                Button {
                    runSpeedAdjustment()
                } label: {
                    Label("Export Speed Video", systemImage: "gauge.with.dots.needle.67percent")
                        .lineLimit(1)
                }
                .buttonStyle(.borderedProminent)
                .disabled(store.primaryVideoURL == nil || store.isRunning)
                .fixedSize(horizontal: true, vertical: false)
                .accessibilityIdentifier("videoToolbox.speed.run")
            }
        }
    }

    private func formatMultiplier(_ value: Double) -> String {
        let hundredths = Int((value * 100.0).rounded())
        let posix = Locale(identifier: "en_US_POSIX")
        if hundredths % 10 == 0 {
            return String(format: "%.1fx", locale: posix, value)
        }
        return String(format: "%.2fx", locale: posix, value)
    }

    private func runSpeedAdjustment() {
        guard let inputURL = store.primaryVideoURL else { return }
        let request = VideoSpeedRequest(
            inputURL: inputURL,
            outputDirectory: outputDirectory,
            speedMultiplier: speedMultiplier,
            muteAudio: muteAudio,
            existingFileHandling: .createUnique
        )
        store.runOperation(title: String(localized: "Adjusting video speed...")) { progress in
            try await VideoSplitAndSpeedEngine.adjustSpeed(request, progress: progress)
        }
    }
}
