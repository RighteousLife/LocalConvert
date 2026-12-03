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
                    if detailWidth >= 520 {
                        HStack(spacing: AppTheme.Spacing.sm) {
                            Text("Recognition Language")
                                .font(AppTheme.Typography.caption)
                                .foregroundStyle(.secondary)
                            Spacer(minLength: AppTheme.Spacing.xs)
                            localePicker
                        }
                    } else {
                        VStack(alignment: .leading, spacing: AppTheme.Spacing.xxs) {
                            Text("Recognition Language")
                                .font(AppTheme.Typography.caption)
                                .foregroundStyle(.secondary)
                            localePicker
                        }
                    }

                    HStack(spacing: AppTheme.Spacing.xs) {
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

                        Button {
                            importSubtitleFile()
                        } label: {
                            Label("Import .srt / .vtt...", systemImage: "square.and.arrow.down")
                                .lineLimit(1)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .fixedSize(horizontal: true, vertical: false)

                        Button {
                            appendBlankCue()
                        } label: {
                            Label("Add Cue", systemImage: "plus")
                                .lineLimit(1)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .fixedSize(horizontal: true, vertical: false)

                        Spacer(minLength: 0)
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
                    if detailWidth >= 520 {
                        HStack(spacing: AppTheme.Spacing.sm) {
                            Text("Export Mode")
                                .font(AppTheme.Typography.caption)
                                .foregroundStyle(.secondary)
                            Spacer(minLength: AppTheme.Spacing.xs)
                            exportModePicker
                        }
                    } else {
                        VStack(alignment: .leading, spacing: AppTheme.Spacing.xxs) {
                            Text("Export Mode")
                                .font(AppTheme.Typography.caption)
                                .foregroundStyle(.secondary)
                            exportModePicker
                        }
                    }

                    if store.subtitleExportMode == .burnIn {
                        HStack(spacing: AppTheme.Spacing.sm) {
                            Picker("Position", selection: $store.subtitlePosition) {
                                ForEach(VideoSubtitlePosition.allCases) { item in
                                    Text(item.localizedTitle).tag(item)
                                }
                            }
                            .pickerStyle(.menu)

                            Picker("Size", selection: $store.subtitleFontSize) {
                                ForEach(VideoSubtitleFontSize.allCases) { item in
                                    Text(item.localizedTitle).tag(item)
                                }
                            }
                            .pickerStyle(.menu)

                            Picker("Style", selection: $store.subtitleVisualStyle) {
                                ForEach(VideoSubtitleVisualStyle.allCases) { item in
                                    Text(item.localizedTitle).tag(item)
                                }
                            }
                            .pickerStyle(.menu)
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
    private var localePicker: some View {
        Picker("Recognition Language", selection: $store.selectedLocaleID) {
            if localeChoices.isEmpty {
                Text(store.selectedLocaleID).tag(store.selectedLocaleID)
            } else {
                ForEach(localeChoices) { choice in
                    Text(choice.supportsOnDeviceRecognition ? choice.displayName : "\(choice.displayName) — Offline Unavailable")
                        .tag(choice.identifier)
                }
            }
        }
        .labelsHidden()
        .pickerStyle(.menu)
    }

    @ViewBuilder
    private var exportModePicker: some View {
        Picker("Export Mode", selection: $store.subtitleExportMode) {
            ForEach(VideoSubtitleExportMode.allCases) { item in
                Text(item.localizedTitle).tag(item)
            }
        }
        .labelsHidden()
        .pickerStyle(.menu)
        .accessibilityIdentifier("videoToolbox.subtitles.exportMode")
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
