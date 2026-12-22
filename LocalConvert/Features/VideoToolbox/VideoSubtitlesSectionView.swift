import SwiftUI
import AppKit
import UniformTypeIdentifiers

// MARK: - 6. Offline Auto-Subtitles Section

struct VideoSubtitlesSectionView: View {
    @ObservedObject var store: VideoToolboxStore
    let outputDirectory: URL
    let detailWidth: CGFloat

    @State private var localeChoices: [SpeechLocaleChoice] = []

    private var availability: (available: Bool, authorizationDenied: Bool, message: String?) {
        VideoSubtitleEngine.transcriptionAvailability(for: store.selectedLocaleID)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.md) {
            if let message = availability.message {
                AppInfoBanner(
                    style: .warning,
                    message: message,
                    actionTitle: LocalizedStringKey("Open Speech Settings"),
                    onAction: {
                        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_SpeechRecognition") {
                            NSWorkspace.shared.open(url)
                        }
                    }
                )
            }

            AppCard(title: "Offline Subtitle Generation", icon: "waveform.and.mic") {
                VStack(alignment: .leading, spacing: AppTheme.Spacing.sm) {
                    videoLabeledControl(title: "Recognition Language", wide: detailWidth >= 520) {
                        localePicker
                    }

                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: AppTheme.Spacing.xs) {
                            generateSubtitlesButton
                            importSubtitlesButton
                            addCueButton
                            Spacer(minLength: 0)
                        }

                        VStack(alignment: .leading, spacing: AppTheme.Spacing.xs) {
                            generateSubtitlesButton
                            HStack(spacing: AppTheme.Spacing.xs) {
                                importSubtitlesButton
                                addCueButton
                                Spacer(minLength: 0)
                            }
                        }
                    }
                }
            }

            AppCard(title: "Subtitle Cues", icon: "list.bullet.rectangle") {
                if store.subtitleCues.isEmpty {
                    Text("No subtitle cues yet. Generate offline from video audio, import an .srt/.vtt file, or click Add Cue.")
                        .font(AppTheme.Typography.caption)
                        .foregroundStyle(.secondary)
                        .padding(.vertical, AppTheme.Spacing.xs)
                } else {
                    VStack(alignment: .leading, spacing: AppTheme.Spacing.xs) {
                        ForEach($store.subtitleCues) { $cue in
                            cueEditorRow(cue: $cue)
                            AppDivider()
                        }
                    }
                }
            }

            AppCard(title: "Subtitle Export", icon: "square.and.arrow.up") {
                VStack(alignment: .leading, spacing: AppTheme.Spacing.sm) {
                    videoLabeledControl(title: "Export Mode", wide: detailWidth >= 520) {
                        exportModePicker
                    }

                    if store.subtitleExportMode == .burnIn {
                        ViewThatFits(in: .horizontal) {
                            HStack(spacing: AppTheme.Spacing.sm) {
                                burnInStylePickers
                            }

                            VStack(alignment: .leading, spacing: AppTheme.Spacing.xs) {
                                burnInStylePickers
                            }
                        }
                    }

                    HStack {
                        Spacer(minLength: 0)
                        Button {
                            exportSubtitles()
                        } label: {
                            Label("Export Subtitles", systemImage: "captions.bubble")
                                .lineLimit(1)
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(
                            store.subtitleCues.isEmpty
                                || store.isRunning
                                || ((store.subtitleExportMode == .softMux || store.subtitleExportMode == .burnIn) && store.primaryVideoURL == nil)
                        )
                        .fixedSize(horizontal: true, vertical: false)
                        .accessibilityIdentifier("videoToolbox.subtitles.export")
                    }
                }
            }
        }
        .onAppear {
            if localeChoices.isEmpty {
                localeChoices = OfflineSpeechTranscriptionEngine.shared.supportedLocaleChoices()
                if let first = localeChoices.first, !localeChoices.contains(where: { $0.identifier == store.selectedLocaleID }) {
                    store.selectedLocaleID = first.identifier
                }
            }
        }
    }

    @ViewBuilder
    private var generateSubtitlesButton: some View {
        Button {
            generateOfflineSubtitles()
        } label: {
            Label("Generate Subtitles Offline", systemImage: "captions.bubble.fill")
                .lineLimit(1)
        }
        .buttonStyle(.borderedProminent)
        .controlSize(.small)
        .disabled(store.primaryVideoURL == nil || store.isRunning)
        .fixedSize(horizontal: true, vertical: false)
        .accessibilityIdentifier("videoToolbox.subtitles.generate")
    }

    @ViewBuilder
    private var importSubtitlesButton: some View {
        Button {
            importSubtitleFile()
        } label: {
            Label("Import .srt / .vtt...", systemImage: "square.and.arrow.down")
                .lineLimit(1)
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
        .fixedSize(horizontal: true, vertical: false)
    }

    @ViewBuilder
    private var addCueButton: some View {
        Button {
            appendBlankCue()
        } label: {
            Label("Add Cue", systemImage: "plus")
                .lineLimit(1)
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
        .fixedSize(horizontal: true, vertical: false)
    }

    @ViewBuilder
    private var burnInStylePickers: some View {
        let pickerWidth = min(156, videoPickerWidth(for: detailWidth))
        SettingsPopUpPicker(
            selection: $store.subtitlePosition,
            options: VideoSubtitlePosition.allCases.map {
                SettingsPopUpOption(value: $0, title: $0.localizedTitle)
            },
            width: pickerWidth,
            accessibilityLabel: String(localized: "Position")
        )
        SettingsPopUpPicker(
            selection: $store.subtitleFontSize,
            options: VideoSubtitleFontSize.allCases.map {
                SettingsPopUpOption(value: $0, title: $0.localizedTitle)
            },
            width: pickerWidth,
            accessibilityLabel: String(localized: "Size")
        )
        SettingsPopUpPicker(
            selection: $store.subtitleVisualStyle,
            options: VideoSubtitleVisualStyle.allCases.map {
                SettingsPopUpOption(value: $0, title: $0.localizedTitle)
            },
            width: pickerWidth,
            accessibilityLabel: String(localized: "Style")
        )
    }

    @ViewBuilder
    private var localePicker: some View {
        let options: [SettingsPopUpOption<String>] = localeChoices.isEmpty
            ? [SettingsPopUpOption(value: store.selectedLocaleID, title: store.selectedLocaleID)]
            : localeChoices.map { choice in
                SettingsPopUpOption(
                    value: choice.identifier,
                    title: choice.supportsOnDeviceRecognition
                        ? choice.displayName
                        : "\(choice.displayName) — Offline Unavailable"
                )
            }
        SettingsPopUpPicker(
            selection: $store.selectedLocaleID,
            options: options,
            width: videoPickerWidth(for: detailWidth),
            accessibilityLabel: String(localized: "Recognition Language")
        )
    }

    @ViewBuilder
    private var exportModePicker: some View {
        SettingsPopUpPicker(
            selection: $store.subtitleExportMode,
            options: VideoSubtitleExportMode.allCases.map {
                SettingsPopUpOption(value: $0, title: $0.localizedTitle)
            },
            width: videoPickerWidth(for: detailWidth),
            accessibilityLabel: String(localized: "Export Mode"),
            accessibilityIdentifier: "videoToolbox.subtitles.exportMode"
        )
    }

    @ViewBuilder
    private func cueEditorRow(cue: Binding<VideoSubtitleCue>) -> some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.xxs) {
            HStack(spacing: AppTheme.Spacing.xs) {
                TextField(
                    "00:00:00.000",
                    text: Binding(
                        get: { VideoSubtitleEngine.formatVTTTimestamp(cue.wrappedValue.startSeconds) },
                        set: { if let v = VideoSubtitleEngine.parseTimestamp($0) { cue.wrappedValue.startSeconds = v } }
                    )
                )
                .textFieldStyle(.roundedBorder)
                .font(AppTheme.Typography.monoCaption)
                .frame(width: 98)

                Text("→")
                    .foregroundStyle(.secondary)

                TextField(
                    "00:00:02.000",
                    text: Binding(
                        get: { VideoSubtitleEngine.formatVTTTimestamp(cue.wrappedValue.endSeconds) },
                        set: { if let v = VideoSubtitleEngine.parseTimestamp($0) { cue.wrappedValue.endSeconds = v } }
                    )
                )
                .textFieldStyle(.roundedBorder)
                .font(AppTheme.Typography.monoCaption)
                .frame(width: 98)

                Spacer(minLength: 0)

                Button(role: .destructive) {
                    let targetID = cue.wrappedValue.id
                    store.subtitleCues.removeAll { $0.id == targetID }
                } label: {
                    Image(systemName: "trash")
                }
                .buttonStyle(.borderless)
                .help(String(localized: "Remove subtitle cue"))
                .accessibilityLabel(String(localized: "Remove subtitle cue"))
            }

            TextField("Subtitle text...", text: cue.text, axis: .vertical)
                .textFieldStyle(.roundedBorder)
                .lineLimit(1...3)
        }
        .padding(.vertical, 2)
    }

    // MARK: - Actions

    private func generateOfflineSubtitles() {
        guard let videoURL = store.primaryVideoURL else { return }
        let localeID = store.selectedLocaleID
        let position = store.subtitlePosition
        let style = store.subtitleVisualStyle
        let fontSize = store.subtitleFontSize
        let outDir = outputDirectory
        store.runOperation(title: String(localized: "Generating offline subtitles...")) { progress in
            let cues = try await VideoSubtitleEngine.generateSubtitlesOffline(
                from: videoURL,
                localeIdentifier: localeID,
                progress: progress
            )
            await MainActor.run {
                store.subtitleCues = cues
            }
            let req = VideoSubtitleExportRequest(
                videoURL: videoURL,
                outputDirectory: outDir,
                cues: cues,
                mode: .srt,
                position: position,
                visualStyle: style,
                fontSize: fontSize,
                existingFileHandling: .createUnique
            )
            return try await VideoSubtitleEngine.exportSubtitles(req, progress: progress)
        }
    }

    private func exportSubtitles() {
        let req = VideoSubtitleExportRequest(
            videoURL: store.primaryVideoURL,
            outputDirectory: outputDirectory,
            cues: store.subtitleCues,
            mode: store.subtitleExportMode,
            position: store.subtitlePosition,
            visualStyle: store.subtitleVisualStyle,
            fontSize: store.subtitleFontSize,
            existingFileHandling: .createUnique
        )
        store.runOperation(title: String(localized: "Exporting subtitles...")) { progress in
            try await VideoSubtitleEngine.exportSubtitles(req, progress: progress)
        }
    }

    private func appendBlankCue() {
        let nextStart = store.subtitleCues.map(\.endSeconds).max() ?? 0
        store.subtitleCues.append(
            VideoSubtitleCue(startSeconds: nextStart, endSeconds: nextStart + 2.5, text: "")
        )
    }

    private func importSubtitleFile() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [UTType(filenameExtension: "srt") ?? .plainText, UTType(filenameExtension: "vtt") ?? .plainText]
        if panel.runModal() == .OK,
           let url = panel.url,
           let text = try? String(contentsOf: url, encoding: .utf8) {
            let parsed = url.pathExtension.lowercased() == "vtt"
                ? VideoSubtitleEngine.parseVTT(text)
                : VideoSubtitleEngine.parseSRT(text)
            if !parsed.isEmpty {
                store.subtitleCues = parsed
            }
        }
    }
}
