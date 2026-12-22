import SwiftUI
import AppKit
import UniformTypeIdentifiers

/// Reusable Studio Audio Enhancer & Lossless Mastering workspace view.
/// Supports audio (`MP3`, `M4A`, `FLAC`, `WAV`, `AIFF`, `OGG`, `OPUS`, `WMA`) and video (`MP4`, `MOV`, `MKV`, `M4V`).
struct AudioStudioEnhancerView: View {
    let externalInputURLs: [URL]?
    let isEmbeddedInScrollView: Bool
    let onCompleted: (([AudioStudioEnhanceResult]) -> Void)?

    @FilteredAppStorage("settings.studioEnhancer.preset", store: AppStoragePaths.userDefaults)
    private var presetRaw: String = AudioStudioPreset.musicStudioMaster.rawValue

    @FilteredAppStorage("settings.studioEnhancer.outputFormat", store: AppStoragePaths.userDefaults)
    private var outputFormatRaw: String = AudioMasteringFormat.flac24.rawValue

    @FilteredAppStorage("settings.studioEnhancer.loudnessTarget", store: AppStoragePaths.userDefaults)
    private var loudnessTargetRaw: String = AudioLoudnessTarget.spotify.rawValue

    @FilteredAppStorage("settings.studioEnhancer.sampleRate", store: AppStoragePaths.userDefaults)
    private var sampleRateRaw: String = AudioSampleRateOption.preserveOriginal.rawValue

    @FilteredAppStorage("settings.studioEnhancer.overwriteOriginal", store: AppStoragePaths.userDefaults)
    private var overwriteOriginal: Bool = false

    @State private var localInputURLs: [URL] = []
    @State private var declipEnabled: Bool = true
    @State private var noiseReduction: AudioNoiseReductionStrength = .off
    @State private var harmonicClarityEnabled: Bool = true
    @State private var useCustomLoudness: Bool = false
    @State private var customTargetLUFS: Double = -14.0
    @State private var customTruePeakDBTP: Double = -1.0
    @State private var silenceTrimEnabled: Bool = false
    @State private var silenceTrimScope: AudioSilenceTrimScope = .edgesOnly
    @State private var silenceThresholdDB: Double = AudioSilenceTrimOptions.defaultThresholdDB
    @State private var silenceMinDurationSeconds: Double = AudioSilenceTrimOptions.defaultMinDurationSeconds
    @StateObject private var abPreviewController = AudioPreviewController()
    @State private var isPreparingABPreview: Bool = false
    @State private var abPreviewTask: Task<Void, Never>? = nil
    @State private var abPreviewBeforeLUFS: Double? = nil
    @State private var abPreviewAfterLUFS: Double? = nil
    @State private var sourceInfos: [URL: AudioTechnicalInfo] = [:]
    @State private var isDropTargeted: Bool = false
    @State private var isProcessing: Bool = false
    @State private var progressCompleted: Int = 0
    @State private var progressTotal: Int = 0
    @State private var currentFileLabel: String = ""
    @State private var results: [AudioStudioEnhanceResult] = []
    @State private var errorMessage: String? = nil
    @State private var isGeneratingReport: Bool = false
    @State private var reportProgressText: String = ""
    @State private var reportStatusMessage: String? = nil
    @State private var reportTask: Task<Void, Never>? = nil

    init(
        initialInputURLs: [URL] = [],
        externalInputURLs: [URL]? = nil,
        isEmbeddedInScrollView: Bool = false,
        onCompleted: (([AudioStudioEnhanceResult]) -> Void)? = nil
    ) {
        self.externalInputURLs = externalInputURLs
        self.isEmbeddedInScrollView = isEmbeddedInScrollView
        self.onCompleted = onCompleted
        self._localInputURLs = State(initialValue: initialInputURLs)
    }

    private var activeURLs: [URL] {
        let raw = externalInputURLs ?? localInputURLs
        return raw.filter { AudioStudioEnhancerService.isSupportedInput($0) }
    }

    private var preset: AudioStudioPreset {
        AudioStudioPreset(rawValue: presetRaw) ?? .musicStudioMaster
    }

    private var outputFormat: AudioMasteringFormat {
        AudioMasteringFormat(rawValue: outputFormatRaw) ?? .flac24
    }

    private var loudnessTarget: AudioLoudnessTarget {
        AudioLoudnessTarget(rawValue: loudnessTargetRaw) ?? .spotify
    }

    private var sampleRate: AudioSampleRateOption {
        AudioSampleRateOption(rawValue: sampleRateRaw) ?? .preserveOriginal
    }

    private var hasAnyVideoInput: Bool {
        activeURLs.contains { url in
            sourceInfos[url]?.hasVideoStream ?? AudioStudioEnhancerService.isVideoInput(url)
        }
    }

    private var activeAdvisory: AudioLossyUpscaleAdvisory? {
        for url in activeURLs {
            if let info = sourceInfos[url],
               let adv = AudioStudioEnhancerService.evaluateLossyUpscaleAdvisory(sourceInfo: info, targetFormat: outputFormat) {
                return adv
            }
        }
        return nil
    }

    private var currentOptions: AudioStudioEnhancerOptions {
        AudioStudioEnhancerOptions(
            preset: preset,
            declipEnabled: declipEnabled,
            noiseReduction: noiseReduction,
            harmonicClarityEnabled: harmonicClarityEnabled,
            loudnessTarget: loudnessTarget,
            customTargetLUFS: useCustomLoudness ? customTargetLUFS : nil,
            customTruePeakDBTP: useCustomLoudness ? customTruePeakDBTP : nil,
            silenceTrim: AudioSilenceTrimOptions(
                enabled: silenceTrimEnabled,
                thresholdDB: silenceThresholdDB,
                minDurationSeconds: silenceMinDurationSeconds,
                scope: silenceTrimScope
            ),
            outputFormat: outputFormat,
            sampleRate: sampleRate,
            outputMode: overwriteOriginal ? .overwriteOriginal : .saveAsCopy
        )
    }

    private var availableFormats: [AudioMasteringFormat] {
        if hasAnyVideoInput {
            return AudioMasteringFormat.allCases
        }
        return AudioMasteringFormat.allCases.filter { $0 != .keepVideoReplaceAudio }
    }

    var body: some View {
        Group {
            if isEmbeddedInScrollView {
                VStack(alignment: .leading, spacing: AppTheme.Spacing.md) {
                    mainSectionsContent
                    SettingsSectionContainer {
                        ViewThatFits(in: .horizontal) {
                            HStack(spacing: AppTheme.Spacing.sm) {
                                bottomProgressView
                                Spacer(minLength: AppTheme.Spacing.xs)
                                lufsReportButton
                                runMasterButton
                            }
                            VStack(alignment: .leading, spacing: AppTheme.Spacing.xs) {
                                bottomProgressView
                                HStack(spacing: AppTheme.Spacing.xs) {
                                    Spacer(minLength: 0)
                                    lufsReportButton
                                    runMasterButton
                                }
                            }
                        }
                    }
                }
            } else {
                VStack(spacing: 0) {
                    ScrollView {
                        mainSectionsContent
                            .frame(maxWidth: AppTheme.Layout.readableDetailMaxWidth)
                            .padding(AppTheme.Spacing.lg)
                            .frame(maxWidth: .infinity, alignment: .center)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)

                    AppBottomActionBar {
                        ViewThatFits(in: .horizontal) {
                            HStack(spacing: AppTheme.Spacing.sm) {
                                bottomProgressView
                                Spacer(minLength: AppTheme.Spacing.xs)
                                lufsReportButton
                                runMasterButton
                            }
                            VStack(alignment: .leading, spacing: AppTheme.Spacing.xs) {
                                bottomProgressView
                                HStack(spacing: AppTheme.Spacing.xs) {
                                    Spacer(minLength: 0)
                                    lufsReportButton
                                    runMasterButton
                                }
                            }
                        }
                        .frame(maxWidth: AppTheme.Layout.readableDetailMaxWidth)
                        .frame(maxWidth: .infinity, alignment: .center)
                    }
                }
            }
        }
        .task(id: activeURLs) {
            await inspectActiveSources()
        }
        .onChange(of: presetRaw) { _, newRaw in
            let p = AudioStudioPreset(rawValue: newRaw) ?? .musicStudioMaster
            let defaults = AudioStudioEnhancerOptions.defaults(for: p)
            declipEnabled = defaults.declipEnabled
            noiseReduction = defaults.noiseReduction
            harmonicClarityEnabled = defaults.harmonicClarityEnabled
            loudnessTargetRaw = defaults.loudnessTarget.rawValue
        }
        .onDisappear {
            abPreviewTask?.cancel()
            reportTask?.cancel()
            abPreviewController.clearABSession()
        }
        .accessibilityIdentifier("audio.studioEnhancer.root")
    }

    @ViewBuilder
    private var mainSectionsContent: some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.md) {
            if let errorMessage {
                AppInfoBanner(style: .error, message: errorMessage, onDismiss: { self.errorMessage = nil })
            }

            if externalInputURLs == nil {
                sourceFilesCard
            }

            presetCard
            fineTuningCard
            silenceTrimCard
            if !activeURLs.isEmpty {
                abPreviewCard
            }
            outputMasteringCard

            if let advisory = activeAdvisory {
                AppInfoBanner(style: .info, message: advisory.message)
                    .accessibilityIdentifier("audio.studioEnhancer.lossyAdvisory")
            }

            if !results.isEmpty {
                resultsSummaryCard
            }
        }
    }

    // MARK: - Cards

    private var sourceFilesCard: some View {
        SettingsSectionContainer(title: "Source Audio / Video Files") {
            VStack(alignment: .leading, spacing: AppTheme.Spacing.sm) {
                HStack {
                    Text(
                        activeURLs.isEmpty
                            ? String(localized: "Drop audio or video files (MP3, FLAC, WAV, M4A, MP4, MOV, MKV).")
                            : String(localized: "\(activeURLs.count) file(s) ready for mastering")
                    )
                    .font(AppTheme.Typography.rowSubtitle)
                    .foregroundStyle(.secondary)
                    Spacer()
                    Button("Add Files...") { chooseFiles() }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    if !localInputURLs.isEmpty {
                        Button("Clear") {
                            localInputURLs = []
                            results = []
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                }

                if !activeURLs.isEmpty {
                    ForEach(activeURLs, id: \.self) { url in
                        HStack(spacing: AppTheme.Spacing.xs) {
                            Image(systemName: AudioStudioEnhancerService.isVideoInput(url) ? "film" : "waveform")
                                .font(.caption)
                                .foregroundStyle(AppTheme.Colors.accent)
                            Text(url.lastPathComponent)
                                .font(AppTheme.Typography.rowTitle)
                                .lineLimit(1)
                                .truncationMode(.middle)
                            Spacer()
                            if let info = sourceInfos[url] {
                                Text("\(info.containerFormat) · \(info.formattedSampleRate)")
                                    .font(AppTheme.Typography.monoCaption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }
            .onDrop(of: [.fileURL], isTargeted: $isDropTargeted) { providers in
                handleDrop(providers)
                return true
            }
        }
    }

    private var presetCard: some View {
        SettingsSectionContainer(title: "Studio Mastering Preset") {
            VStack(alignment: .leading, spacing: AppTheme.Spacing.sm) {
                SettingsLabeledRow("Preset") {
                    SettingsPopUpPicker(
                        selection: Binding<AudioStudioPreset>(
                            get: { preset },
                            set: { presetRaw = $0.rawValue }
                        ),
                        options: AudioStudioPreset.allCases.map {
                            SettingsPopUpOption(value: $0, title: String(localized: String.LocalizationValue($0.rawValue)))
                        },
                        width: 248,
                        accessibilityLabel: String(localized: "Studio mastering preset"),
                        accessibilityIdentifier: "audio.studioEnhancer.presetPicker"
                    )
                }

                Text(preset.subtitle)
                    .font(AppTheme.Typography.rowSubtitle)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var fineTuningCard: some View {
        SettingsSectionContainer(title: "DSP Restoration & Loudness") {
            VStack(alignment: .leading, spacing: AppTheme.Spacing.sm) {
                SettingsToggleRow(
                    "De-Clip Peak Restoration",
                    subtitle: "Repairs clipped digital transients before EQ and limiting.",
                    isOn: $declipEnabled,
                    accessibilityIdentifier: "audio.studioEnhancer.declipToggle"
                )

                SettingsRowDivider()

                ViewThatFits(in: .horizontal) {
                    HStack {
                        Text("Noise Reduction (FFT)")
                            .font(AppTheme.Typography.rowTitle)
                        Spacer()
                        noiseReductionBar
                    }
                    VStack(alignment: .leading, spacing: AppTheme.Spacing.xs) {
                        Text("Noise Reduction (FFT)")
                            .font(AppTheme.Typography.rowTitle)
                        noiseReductionBar
                    }
                }

                SettingsRowDivider()

                SettingsToggleRow(
                    "Harmonic Clarity & Air",
                    subtitle: "Adds subtle upper-harmonic sheen without harshness.",
                    isOn: $harmonicClarityEnabled,
                    accessibilityIdentifier: "audio.studioEnhancer.clarityToggle"
                )

                SettingsRowDivider()

                SettingsLabeledRow("EBU R128 Loudness Target") {
                    SettingsPopUpPicker(
                        selection: Binding<AudioLoudnessTarget>(
                            get: { loudnessTarget },
                            set: { loudnessTargetRaw = $0.rawValue }
                        ),
                        options: AudioLoudnessTarget.allCases.map {
                            SettingsPopUpOption(value: $0, title: String(localized: String.LocalizationValue($0.rawValue)))
                        },
                        width: 220,
                        accessibilityLabel: String(localized: "Loudness target"),
                        accessibilityIdentifier: "audio.studioEnhancer.loudnessPicker"
                    )
                }

                SettingsRowDivider()

                SettingsToggleRow(
                    "Custom LUFS & True Peak Target",
                    subtitle: "Override preset target loudness and true-peak ceiling for two-pass EBU R128 mastering.",
                    isOn: $useCustomLoudness,
                    accessibilityIdentifier: "audio.studioEnhancer.customLoudnessToggle"
                )

                if useCustomLoudness {
                    HStack(spacing: AppTheme.Spacing.sm) {
                        Text("Target LUFS")
                            .font(AppTheme.Typography.rowSubtitle)
                            .frame(width: 112, alignment: .leading)
                        Slider(value: $customTargetLUFS, in: -24...(-8), step: 0.5)
                            .accessibilityLabel("Target integrated loudness")
                        Text(String(format: "%.1f LUFS", customTargetLUFS))
                            .font(AppTheme.Typography.monoCaption)
                            .frame(width: 78, alignment: .trailing)
                    }

                    HStack(spacing: AppTheme.Spacing.sm) {
                        Text("True Peak Ceiling")
                            .font(AppTheme.Typography.rowSubtitle)
                            .frame(width: 112, alignment: .leading)
                        Slider(value: $customTruePeakDBTP, in: -3.0...(-0.2), step: 0.1)
                            .accessibilityLabel("True peak ceiling")
                        Text(String(format: "%.1f dBTP", customTruePeakDBTP))
                            .font(AppTheme.Typography.monoCaption)
                            .frame(width: 78, alignment: .trailing)
                    }
                }
            }
        }
    }

    private var silenceTrimCard: some View {
        SettingsSectionContainer(title: "Silence Trimming") {
            VStack(alignment: .leading, spacing: AppTheme.Spacing.sm) {
                SettingsToggleRow(
                    "Trim Silence Automatically",
                    subtitle: "Removes silence before two-pass loudness measurement while protecting all-silent inputs.",
                    isOn: $silenceTrimEnabled,
                    accessibilityIdentifier: "audio.studioEnhancer.silenceTrimToggle"
                )

                if silenceTrimEnabled {
                    SettingsRowDivider()

                    SettingsLabeledRow("Trim Scope") {
                        SettingsPopUpPicker(
                            selection: $silenceTrimScope,
                            options: AudioSilenceTrimScope.allCases.map {
                                SettingsPopUpOption(value: $0, title: String(localized: String.LocalizationValue($0.rawValue)))
                            },
                            width: 220,
                            accessibilityLabel: String(localized: "Silence trim scope"),
                            accessibilityIdentifier: "audio.studioEnhancer.silenceScopePicker"
                        )
                    }

                    HStack(spacing: AppTheme.Spacing.sm) {
                        Text("Threshold")
                            .font(AppTheme.Typography.rowSubtitle)
                            .frame(width: 112, alignment: .leading)
                        Slider(value: $silenceThresholdDB, in: -60...(-15), step: 1.0)
                            .accessibilityLabel("Silence threshold")
                        Text(String(format: "%.0f dB", silenceThresholdDB))
                            .font(AppTheme.Typography.monoCaption)
                            .frame(width: 72, alignment: .trailing)
                    }

                    HStack(spacing: AppTheme.Spacing.sm) {
                        Text("Min Duration")
                            .font(AppTheme.Typography.rowSubtitle)
                            .frame(width: 112, alignment: .leading)
                        Slider(value: $silenceMinDurationSeconds, in: 0.1...2.0, step: 0.05)
                            .accessibilityLabel("Minimum silence duration")
                        Text(String(format: "%.2fs", silenceMinDurationSeconds))
                            .font(AppTheme.Typography.monoCaption)
                            .frame(width: 72, alignment: .trailing)
                    }
                }
            }
        }
    }

    private var abPreviewCard: some View {
        SettingsSectionContainer(title: "A/B Preview Comparison") {
            VStack(alignment: .leading, spacing: AppTheme.Spacing.sm) {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: AppTheme.Spacing.sm) {
                        abSourcePicker
                        Spacer(minLength: AppTheme.Spacing.xs)
                        abTransportButtons
                    }

                    VStack(alignment: .leading, spacing: AppTheme.Spacing.xs) {
                        abSourcePicker
                        abTransportButtons
                    }
                }

                ViewThatFits(in: .horizontal) {
                    HStack(spacing: AppTheme.Spacing.md) {
                        Toggle("Loop", isOn: Binding(
                            get: { abPreviewController.isLooping },
                            set: { abPreviewController.setLooping($0) }
                        ))
                        .controlSize(.small)
                        .accessibilityIdentifier("audio.studioEnhancer.abLoopToggle")

                        Toggle("Loudness Match", isOn: Binding(
                            get: { abPreviewController.isLoudnessMatched },
                            set: { abPreviewController.setLoudnessMatched($0) }
                        ))
                        .controlSize(.small)
                        .help("Attenuates the louder side so Original (A) and Processed (B) compare at equal perceived loudness.")
                        .accessibilityIdentifier("audio.studioEnhancer.abLoudnessMatchToggle")

                        Spacer(minLength: 0)

                        if abPreviewController.abSessionReady {
                            Text("\(AudioWaveformView.formatTime(abPreviewController.currentTime)) / \(AudioWaveformView.formatTime(abPreviewController.activeABDuration))")
                                .font(AppTheme.Typography.monoCaption)
                                .foregroundStyle(.secondary)
                        }
                    }

                    VStack(alignment: .leading, spacing: AppTheme.Spacing.xs) {
                        HStack(spacing: AppTheme.Spacing.md) {
                            Toggle("Loop", isOn: Binding(
                                get: { abPreviewController.isLooping },
                                set: { abPreviewController.setLooping($0) }
                            ))
                            .controlSize(.small)
                            .accessibilityIdentifier("audio.studioEnhancer.abLoopToggle")

                            Toggle("Loudness Match", isOn: Binding(
                                get: { abPreviewController.isLoudnessMatched },
                                set: { abPreviewController.setLoudnessMatched($0) }
                            ))
                            .controlSize(.small)
                            .accessibilityIdentifier("audio.studioEnhancer.abLoudnessMatchToggle")
                        }
                        if abPreviewController.abSessionReady {
                            Text("\(AudioWaveformView.formatTime(abPreviewController.currentTime)) / \(AudioWaveformView.formatTime(abPreviewController.activeABDuration))")
                                .font(AppTheme.Typography.monoCaption)
                                .foregroundStyle(.secondary)
                        }
                    }
                }

                if let bLUFS = abPreviewBeforeLUFS, let aLUFS = abPreviewAfterLUFS {
                    Text(String(format: String(localized: "Measured: A %.1f LUFS · B %.1f LUFS"), bLUFS, aLUFS))
                        .font(AppTheme.Typography.monoCaption)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .accessibilityIdentifier("audio.studioEnhancer.abPreviewCard")
    }

    private var abSourcePicker: some View {
        AppSegmentedBar(
            "A/B Source",
            selection: Binding<AudioABPreviewSource>(
                get: { abPreviewController.activeABSelection },
                set: { abPreviewController.selectAB($0) }
            ),
            controlSize: .small,
            accessibilityLabel: String(localized: "Compare Original A or Processed B"),
            accessibilityIdentifier: "audio.studioEnhancer.abPicker"
        ) {
            ForEach(AudioABPreviewSource.allCases) { source in
                Text(LocalizedStringKey(source.rawValue)).tag(source)
            }
        }
        .fixedSize(horizontal: true, vertical: false)
        .disabled(!abPreviewController.abSessionReady)
    }

    private var abTransportButtons: some View {
        HStack(spacing: AppTheme.Spacing.xs) {
            Button {
                prepareABPreviewForFirstFile()
            } label: {
                if isPreparingABPreview {
                    ProgressView().controlSize(.mini)
                } else {
                    Label("Render Preview", systemImage: "waveform.badge.magnifyingglass")
                }
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .disabled(activeURLs.isEmpty || isPreparingABPreview)
            .accessibilityIdentifier("audio.studioEnhancer.abRenderButton")

            Button {
                abPreviewController.toggleABPlayPause()
            } label: {
                Image(systemName: abPreviewController.isPlaying ? "pause.fill" : "play.fill")
                    .frame(width: 14, height: 14)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.small)
            .disabled(!abPreviewController.abSessionReady)
            .accessibilityLabel(abPreviewController.isPlaying ? "Pause A/B preview" : "Play A/B preview")
            .accessibilityIdentifier("audio.studioEnhancer.abPlayPauseButton")
        }
    }

    private func prepareABPreviewForFirstFile() {
        guard let firstURL = activeURLs.first else { return }
        abPreviewTask?.cancel()
        isPreparingABPreview = true
        errorMessage = nil
        let opts = currentOptions

        abPreviewTask = Task {
            let previewDir = FileManager.default.temporaryDirectory
                .appendingPathComponent("LocalConvert-ABRender-\(UUID().uuidString)", isDirectory: true)
            do {
                try FileManager.default.createDirectory(at: previewDir, withIntermediateDirectories: true)
                defer { try? FileManager.default.removeItem(at: previewDir) }
                let previewResult = try await AudioStudioEnhancerService.renderABPreviewCopy(
                    url: firstURL,
                    options: opts,
                    tempDirectory: previewDir
                )
                try Task.checkCancellation()
                try await abPreviewController.loadABSession(
                    originalURL: firstURL,
                    processedURL: previewResult.outputURL,
                    originalLUFS: previewResult.beforeLUFS,
                    processedLUFS: previewResult.afterLUFS
                )
                abPreviewBeforeLUFS = previewResult.beforeLUFS
                abPreviewAfterLUFS = previewResult.afterLUFS
            } catch is CancellationError {
                // Cancelled cleanly
            } catch {
                errorMessage = String(localized: "A/B preview failed: \(error.localizedDescription)")
            }
            isPreparingABPreview = false
        }
    }

    private var noiseReductionBar: some View {
        AppSegmentedBar(
            "Noise Reduction",
            selection: $noiseReduction,
            controlSize: .small,
            accessibilityLabel: String(localized: "Noise reduction strength"),
            accessibilityIdentifier: "audio.studioEnhancer.noiseReduction"
        ) {
            ForEach(AudioNoiseReductionStrength.allCases) { level in
                Text(LocalizedStringKey(level.rawValue)).tag(level)
            }
        }
        .fixedSize(horizontal: true, vertical: false)
    }

    private var outputMasteringCard: some View {
        SettingsSectionContainer(title: "Output Quality & Format") {
            VStack(alignment: .leading, spacing: AppTheme.Spacing.sm) {
                SettingsLabeledRow("Mastering Format") {
                    SettingsPopUpPicker(
                        selection: Binding<AudioMasteringFormat>(
                            get: {
                                if !hasAnyVideoInput && outputFormat == .keepVideoReplaceAudio {
                                    return .flac24
                                }
                                return outputFormat
                            },
                            set: { outputFormatRaw = $0.rawValue }
                        ),
                        options: availableFormats.map {
                            SettingsPopUpOption(value: $0, title: String(localized: String.LocalizationValue($0.rawValue)))
                        },
                        width: 248,
                        accessibilityLabel: String(localized: "Mastering output format"),
                        accessibilityIdentifier: "audio.studioEnhancer.formatPicker"
                    )
                }

                SettingsRowDivider()

                SettingsLabeledRow("Sample Rate") {
                    SettingsPopUpPicker(
                        selection: Binding<AudioSampleRateOption>(
                            get: { sampleRate },
                            set: { sampleRateRaw = $0.rawValue }
                        ),
                        options: AudioSampleRateOption.allCases.map {
                            SettingsPopUpOption(value: $0, title: String(localized: String.LocalizationValue($0.rawValue)))
                        },
                        width: 190,
                        accessibilityLabel: String(localized: "Output sample rate"),
                        accessibilityIdentifier: "audio.studioEnhancer.sampleRatePicker"
                    )
                }

                SettingsRowDivider()

                SettingsToggleRow(
                    "Overwrite / Replace Original",
                    subtitle: "Same extension replaces atomically; different extension writes verified output and moves original to Trash.",
                    isOn: $overwriteOriginal,
                    accessibilityIdentifier: "audio.studioEnhancer.overwriteToggle"
                )
            }
        }
    }

    private var resultsSummaryCard: some View {
        SettingsSectionContainer(title: "Mastering Summary") {
            VStack(alignment: .leading, spacing: AppTheme.Spacing.sm) {
                ForEach(results, id: \.outputURL) { item in
                    HStack(spacing: AppTheme.Spacing.sm) {
                        Image(systemName: "checkmark.circle.fill")
                            .foregroundStyle(AppTheme.Colors.success)

                        VStack(alignment: .leading, spacing: 2) {
                            Text(item.outputURL.lastPathComponent)
                                .font(AppTheme.Typography.rowTitleMedium)
                                .lineLimit(1)
                                .truncationMode(.middle)
                            Text(beforeAfterLine(for: item))
                                .font(AppTheme.Typography.monoCaption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }

                        Spacer(minLength: AppTheme.Spacing.xs)

                        Button("Reveal") {
                            NSWorkspace.shared.activateFileViewerSelecting([item.outputURL])
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.mini)
                        .fixedSize(horizontal: true, vertical: false)
                    }
                }
            }
        }
    }

    private func beforeAfterLine(for item: AudioStudioEnhanceResult) -> String {
        let beforeFmt = "\(item.beforeInfo.containerFormat) \(item.beforeInfo.formattedSampleRate)"
        let afterFmt = "\(item.afterInfo.containerFormat) \(item.afterInfo.formattedSampleRate)"
        if let bLufs = item.beforeLUFS, let aLufs = item.afterLUFS {
            return String(format: "%@ → %@  |  %.1f → %.1f LUFS", beforeFmt, afterFmt, bLufs, aLufs)
        }
        return "\(beforeFmt) → \(afterFmt)"
    }

    // MARK: - Bottom Action Bar

    @ViewBuilder
    private var bottomProgressView: some View {
        if isGeneratingReport {
            HStack(spacing: AppTheme.Spacing.xs) {
                ProgressView()
                    .controlSize(.small)
                Text(reportProgressText)
                    .font(AppTheme.Typography.rowSubtitle)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
        } else if isProcessing {
            HStack(spacing: AppTheme.Spacing.xs) {
                ProgressView()
                    .controlSize(.small)
                Text("Mastering \(progressCompleted + 1)/\(max(1, progressTotal)): \(currentFileLabel)")
                    .font(AppTheme.Typography.rowSubtitle)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
        } else if let reportStatusMessage {
            Label(reportStatusMessage, systemImage: "doc.text.magnifyingglass")
                .font(AppTheme.Typography.rowSubtitle)
                .foregroundStyle(AppTheme.Colors.success)
                .lineLimit(1)
        } else if !results.isEmpty {
            Label(
                results.count == 1
                    ? String(localized: "Mastered 1 file successfully.")
                    : String(localized: "Mastered \(results.count) files successfully."),
                systemImage: "checkmark.circle.fill"
            )
            .font(AppTheme.Typography.rowSubtitle)
            .foregroundStyle(AppTheme.Colors.success)
            .lineLimit(1)
        } else {
            Text(
                activeURLs.isEmpty
                    ? String(localized: "Add audio or video files to start mastering.")
                    : String(localized: "100% offline FFmpeg DSP mastering — all tags & cover art preserved.")
            )
            .font(AppTheme.Typography.rowSubtitle)
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .truncationMode(.tail)
        }
    }

    @ViewBuilder
    private var lufsReportButton: some View {
        if isGeneratingReport {
            Button(String(localized: "Cancel Report")) {
                reportTask?.cancel()
                reportTask = nil
                isGeneratingReport = false
            }
            .buttonStyle(.bordered)
            .controlSize(.regular)
            .fixedSize(horizontal: true, vertical: false)
            .accessibilityIdentifier("audio.studioEnhancer.cancelReportButton")
        } else {
            Button {
                promptAndExportLUFSReport()
            } label: {
                Label(String(localized: "LUFS & Silence Report…"), systemImage: "doc.text.magnifyingglass")
                    .lineLimit(1)
            }
            .buttonStyle(.bordered)
            .controlSize(.regular)
            .fixedSize(horizontal: true, vertical: false)
            .disabled(activeURLs.isEmpty || isProcessing)
            .accessibilityIdentifier("audio.studioEnhancer.lufsReportButton")
        }
    }

    private func promptAndExportLUFSReport() {
        let targets = activeURLs
        guard !targets.isEmpty else { return }

        let panel = NSSavePanel()
        panel.title = String(localized: "Export LUFS & Silence Report (JSON + CSV)")
        panel.nameFieldStringValue = "lufs_silence_report.json"
        panel.allowedContentTypes = [.json]
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let baseURL = panel.url else { return }

        let opts = AudioBatchReportOptions(
            silenceThresholdDB: silenceThresholdDB,
            silenceMinDurationSeconds: silenceMinDurationSeconds
        )
        isGeneratingReport = true
        reportStatusMessage = nil
        errorMessage = nil
        reportProgressText = String(localized: "Measuring \(targets.count) files…")

        reportTask = Task {
            do {
                let result = try await AudioStudioEnhancerService.exportLoudnessSilenceReportPair(
                    urls: targets,
                    baseOutputURL: baseURL,
                    options: opts
                ) { done, total, name in
                    Task { @MainActor in
                        if !name.isEmpty {
                            reportProgressText = String(localized: "Measuring \(done + 1)/\(max(1, total)): \(name)")
                        }
                    }
                }
                await MainActor.run {
                    isGeneratingReport = false
                    reportTask = nil
                    reportStatusMessage = String(localized: "Exported JSON + CSV (\(result.report.measuredCount) measured).")
                }
            } catch is CancellationError {
                await MainActor.run {
                    isGeneratingReport = false
                    reportTask = nil
                }
            } catch {
                await MainActor.run {
                    isGeneratingReport = false
                    reportTask = nil
                    errorMessage = ErrorDetailsFormatter.sanitize(error.localizedDescription)
                }
            }
        }
    }

    private var runMasterButton: some View {
        Button {
            Task { await runEnhancementBatch() }
        } label: {
            HStack(spacing: AppTheme.Spacing.xs) {
                if isGeneratingReport {
            HStack(spacing: AppTheme.Spacing.xs) {
                ProgressView()
                    .controlSize(.small)
                Text(reportProgressText)
                    .font(AppTheme.Typography.rowSubtitle)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
        } else if isProcessing {
                    ProgressView().controlSize(.small)
                } else {
                    Image(systemName: "wand.and.stars")
                }
                Text(
                    activeURLs.count > 1
                        ? String(localized: "Master \(activeURLs.count) Files")
                        : String(localized: "Enhance & Master")
                )
                .fontWeight(.semibold)
                .lineLimit(1)
            }
        }
        .buttonStyle(.borderedProminent)
        .controlSize(.regular)
        .fixedSize(horizontal: true, vertical: false)
        .disabled(activeURLs.isEmpty || isProcessing)
        .accessibilityIdentifier("audio.studioEnhancer.runButton")
    }

    // MARK: - Execution & Helpers

    private func inspectActiveSources() async {
        for url in activeURLs {
            if sourceInfos[url] == nil {
                if let info = try? await AudioTechnicalInspector.shared.inspect(url: url, includeArtwork: false) {
                    sourceInfos[url] = info
                }
            }
        }
    }

    private func runEnhancementBatch() async {
        let targets = activeURLs
        guard !targets.isEmpty else { return }

        isProcessing = true
        errorMessage = nil
        results = []
        progressTotal = targets.count
        progressCompleted = 0

        let opts = currentOptions
        var completedResults: [AudioStudioEnhanceResult] = []

        for url in targets {
            currentFileLabel = url.lastPathComponent
            do {
                let res = try await AudioStudioEnhancerService.enhance(
                    url: url,
                    options: opts,
                    measureLoudness: targets.count <= 4
                )
                completedResults.append(res)
                progressCompleted += 1
            } catch {
                errorMessage = String(localized: "Failed mastering \(url.lastPathComponent): \(error.localizedDescription)")
                break
            }
        }

        results = completedResults
        isProcessing = false
        currentFileLabel = ""

        if !completedResults.isEmpty {
            onCompleted?(completedResults)
        }
    }

    private func chooseFiles() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        if panel.runModal() == .OK {
            let valid = panel.urls.filter { AudioStudioEnhancerService.isSupportedInput($0) }
            let existing = Set(localInputURLs.map(\.standardizedFileURL.path))
            for u in valid where !existing.contains(u.standardizedFileURL.path) {
                localInputURLs.append(u)
            }
        }
    }

    private func handleDrop(_ providers: [NSItemProvider]) {
        Task { @MainActor in
            var dropped: [URL] = []
            for provider in providers {
                if let url = await AudioAlbumStudioStore.loadFileURL(from: provider),
                   AudioStudioEnhancerService.isSupportedInput(url) {
                    dropped.append(url)
                }
            }
            let existing = Set(localInputURLs.map(\.standardizedFileURL.path))
            for u in dropped where !existing.contains(u.standardizedFileURL.path) {
                localInputURLs.append(u)
            }
        }
    }
}
