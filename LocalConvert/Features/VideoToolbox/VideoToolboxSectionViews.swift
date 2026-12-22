import SwiftUI
import AppKit
import UniformTypeIdentifiers

// MARK: - 1. Compress Section

struct VideoCompressSectionView: View {
    @ObservedObject var store: VideoToolboxStore
    let outputDirectory: URL
    let detailWidth: CGFloat

    @Environment(\.windowTransitionState) private var windowTransitionState
    @State private var codec: VideoCompressCodec = .hevcHardware
    @State private var pendingPreviewAfterTransition: Bool = false
    @State private var availableCodecs: [VideoCompressCodec] = [.hevcHardware, .h264Hardware]
    @State private var rateMode: VideoCompressRateMode = .targetSizeMB
    @State private var targetSizeMB: Double = 25.0
    @State private var qualityPercent: Double = 72
    @State private var resolution: VideoResolutionPreset = .p1080
    @State private var audioBitrateKbps: Int = 128

    @State private var hasActivatedPreview: Bool = false
    @State private var previewResult: PreConversionPreviewService.LivePreviewComparisonResult? = nil
    @State private var isGeneratingPreview: Bool = false
    @State private var previewError: String? = nil
    @State private var previewTimestampSeconds: Double = 0.0
    @State private var previewTask: Task<Void, Never>? = nil
    @State private var previewGenerationID: UUID = UUID()

    private struct PreviewParamsKey: Equatable {
        let codec: VideoCompressCodec
        let rateMode: VideoCompressRateMode
        let targetSizeMB: Double
        let qualityPercent: Int
        let resolution: VideoResolutionPreset
        let audioBitrateKbps: Int
        let timestampSeconds: Double
    }

    private var previewParamsKey: PreviewParamsKey {
        PreviewParamsKey(
            codec: codec,
            rateMode: rateMode,
            targetSizeMB: targetSizeMB,
            qualityPercent: Int(qualityPercent),
            resolution: resolution,
            audioBitrateKbps: audioBitrateKbps,
            timestampSeconds: previewTimestampSeconds
        )
    }

    private var maxPreviewTimestamp: Double {
        guard let duration = store.primaryMediaInfo?.duration, duration > 1.5 else {
            return 0.0
        }
        return max(0.0, duration - 1.5)
    }

    private var estimatedBitrateText: String? {
        guard rateMode == .targetSizeMB, let info = store.primaryMediaInfo else { return nil }
        let kbps = VideoToolboxEngine.computeTargetVideoBitrateKbps(
            targetSizeMB: targetSizeMB,
            durationSeconds: info.duration,
            audioBitrateKbps: info.hasAudio ? audioBitrateKbps : 0
        )
        return String(localized: "Estimated video bitrate: \(kbps) kbps")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.md) {
            AppCard(title: "Compression Settings", icon: "slider.horizontal.3") {
                VStack(alignment: .leading, spacing: AppTheme.Spacing.sm) {
                    let pickerWidth = videoPickerWidth(for: detailWidth)

                    videoLabeledControl(title: "Encoder", wide: detailWidth >= 520) {
                        SettingsPopUpPicker(
                            selection: $codec,
                            options: availableCodecs.map {
                                SettingsPopUpOption(value: $0, title: $0.localizedTitle)
                            },
                            width: pickerWidth,
                            accessibilityLabel: String(localized: "Encoder")
                        )
                    }

                    videoLabeledControl(title: "Rate Control", wide: detailWidth >= 520) {
                        AppSegmentedBar("Rate Control", selection: $rateMode) {
                            ForEach(VideoCompressRateMode.allCases) { item in
                                Text(item.localizedTitle).tag(item)
                            }
                        }
                        .fixedSize(horizontal: true, vertical: false)
                    }

                    if rateMode == .targetSizeMB {
                        videoSliderRow(
                            title: "Target Size (MB)",
                            wide: detailWidth >= 520,
                            value: $targetSizeMB,
                            range: 2...500,
                            step: 1,
                            formatted: "\(Int(targetSizeMB)) MB"
                        )
                        PlatformTargetSizePresetBar(selectedMB: $targetSizeMB)
                        if let est = estimatedBitrateText {
                            Text(est)
                                .font(AppTheme.Typography.rowSubtitle)
                                .foregroundStyle(.secondary)
                        }
                    } else {
                        videoSliderRow(
                            title: "Quality",
                            wide: detailWidth >= 520,
                            value: $qualityPercent,
                            range: 25...95,
                            step: 1,
                            formatted: "\(Int(qualityPercent))%"
                        )
                    }

                    videoLabeledControl(title: "Max Resolution", wide: detailWidth >= 520) {
                        SettingsPopUpPicker(
                            selection: $resolution,
                            options: VideoResolutionPreset.allCases.map {
                                SettingsPopUpOption(value: $0, title: $0.localizedTitle)
                            },
                            width: pickerWidth,
                            accessibilityLabel: String(localized: "Max Resolution")
                        )
                    }
                }
            }

            livePreviewSection

            HStack {
                Spacer(minLength: 0)
                Button {
                    guard let inputURL = store.primaryVideoURL else { return }
                    let req = VideoCompressRequest(
                        inputURL: inputURL,
                        outputDirectory: outputDirectory,
                        codec: codec,
                        rateMode: rateMode,
                        targetSizeMB: targetSizeMB,
                        qualityPercent: Int(qualityPercent),
                        resolution: resolution,
                        audioBitrateKbps: audioBitrateKbps,
                        existingFileHandling: .createUnique
                    )
                    store.runOperation(title: String(localized: "Compressing video...")) { progress in
                        try await VideoToolboxEngine.compressVideo(req, progress: progress)
                    }
                } label: {
                    Label("Compress Video", systemImage: "arrow.down.right.and.arrow.up.left")
                        .lineLimit(1)
                }
                .buttonStyle(.borderedProminent)
                .disabled(store.primaryVideoURL == nil || store.isRunning)
                .fixedSize(horizontal: true, vertical: false)
                .accessibilityIdentifier("videoToolbox.compress.run")
            }
        }
        .task {
            let detected = await VideoToolboxEngine.availableCompressCodecs()
            availableCodecs = detected
            if !detected.contains(codec), let first = detected.first {
                codec = first
            }
        }
        .onChange(of: previewParamsKey) { _, _ in
            guard hasActivatedPreview else { return }
            schedulePreviewGeneration(debounced: true)
        }
        .onChange(of: store.primaryVideoURL) { _, _ in
            resetPreviewState()
        }
        .onWindowTransitionEnd {
            if pendingPreviewAfterTransition {
                pendingPreviewAfterTransition = false
                schedulePreviewGeneration(debounced: false)
            }
        }
        .onDisappear {
            previewTask?.cancel()
            previewTask = nil
        }
    }

    // MARK: - Live Pre-Conversion Preview

    @ViewBuilder
    private var livePreviewSection: some View {
        let maxTimestamp = maxPreviewTimestamp

        Group {
            if maxTimestamp > 0 {
                LiveSplitCompareSliderView(
                    title: "Live Compression Preview",
                    preview: previewResult,
                    isLoading: isGeneratingPreview,
                    errorMessage: previewError,
                    hasInputFile: store.primaryVideoURL != nil,
                    accentBadge: String(localized: "1.5s Snippet"),
                    onGenerateOrRefresh: {
                        hasActivatedPreview = true
                        schedulePreviewGeneration(debounced: false)
                    },
                    onCancel: {
                        cancelPreviewGeneration()
                    }
                ) {
                    timestampScrubControls(maxTimestamp: maxTimestamp)
                }
            } else {
                LiveSplitCompareSliderView(
                    title: "Live Compression Preview",
                    preview: previewResult,
                    isLoading: isGeneratingPreview,
                    errorMessage: previewError,
                    hasInputFile: store.primaryVideoURL != nil,
                    accentBadge: String(localized: "1.5s Snippet"),
                    onGenerateOrRefresh: {
                        hasActivatedPreview = true
                        schedulePreviewGeneration(debounced: false)
                    },
                    onCancel: {
                        cancelPreviewGeneration()
                    }
                )
            }
        }
        .accessibilityIdentifier("videoToolbox.compress.livePreview")
    }

    private func timestampScrubControls(maxTimestamp: Double) -> some View {
        let clampedBinding = Binding<Double>(
            get: { min(max(0.0, previewTimestampSeconds), maxTimestamp) },
            set: { previewTimestampSeconds = min(max(0.0, $0), maxTimestamp) }
        )
        return HStack(spacing: AppTheme.Spacing.sm) {
            Text("Preview Time")
                .font(AppTheme.Typography.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
            Slider(value: clampedBinding, in: 0...maxTimestamp, step: 0.5)
                .accessibilityLabel("Preview Timestamp")
                .accessibilityValue(formatPreviewTimestamp(clampedBinding.wrappedValue))
            Text(formatPreviewTimestamp(clampedBinding.wrappedValue))
                .font(AppTheme.Typography.monoCaption)
                .foregroundStyle(.secondary)
                .frame(minWidth: 42, alignment: .trailing)
        }
    }

    private func formatPreviewTimestamp(_ seconds: Double) -> String {
        let total = max(0, Int(seconds.rounded(.down)))
        let hrs = total / 3600
        let mins = (total % 3600) / 60
        let secs = total % 60
        let posix = Locale(identifier: "en_US_POSIX")
        if hrs > 0 {
            return String(format: "%d:%02d:%02d", locale: posix, hrs, mins, secs)
        }
        return String(format: "%d:%02d", locale: posix, mins, secs)
    }

    private func schedulePreviewGeneration(debounced: Bool) {
        if windowTransitionState.isTransitioning {
            pendingPreviewAfterTransition = true
            return
        }
        previewTask?.cancel()
        previewTask = nil

        guard let url = store.primaryVideoURL else {
            isGeneratingPreview = false
            return
        }

        let generationID = UUID()
        previewGenerationID = generationID
        previewError = nil

        let capturedCodec = codec
        let capturedRateMode = rateMode
        let capturedTargetSizeMB = targetSizeMB
        let capturedQuality = Int(qualityPercent)
        let capturedResolution = resolution
        let capturedAudioBitrate = audioBitrateKbps
        let capturedTimestamp = min(max(0.0, previewTimestampSeconds), maxPreviewTimestamp > 0 ? maxPreviewTimestamp : 0.0)

        previewTask = Task { @MainActor in
            if debounced {
                try? await Task.sleep(for: .milliseconds(500))
                guard !Task.isCancelled, previewGenerationID == generationID else { return }
            }

            isGeneratingPreview = true
            do {
                let result = try await PreConversionPreviewService.generateVideoCompressionPreview(
                    inputURL: url,
                    codec: capturedCodec,
                    rateMode: capturedRateMode,
                    targetSizeMB: capturedTargetSizeMB,
                    qualityPercent: capturedQuality,
                    resolution: capturedResolution,
                    audioBitrateKbps: capturedAudioBitrate,
                    timestampSeconds: capturedTimestamp
                )
                guard !Task.isCancelled, previewGenerationID == generationID else { return }
                previewResult = result
                isGeneratingPreview = false
            } catch is CancellationError {
                guard previewGenerationID == generationID else { return }
                isGeneratingPreview = false
            } catch let convErr as ConversionError where convErr == .cancelled {
                guard previewGenerationID == generationID else { return }
                isGeneratingPreview = false
            } catch {
                guard !Task.isCancelled, previewGenerationID == generationID else { return }
                previewError = error.localizedDescription
                isGeneratingPreview = false
            }
        }
    }

    private func cancelPreviewGeneration() {
        previewTask?.cancel()
        previewTask = nil
        previewGenerationID = UUID()
        isGeneratingPreview = false
        if previewResult == nil {
            hasActivatedPreview = false
        }
    }

    private func resetPreviewState() {
        previewTask?.cancel()
        previewTask = nil
        previewGenerationID = UUID()
        hasActivatedPreview = false
        previewResult = nil
        previewError = nil
        isGeneratingPreview = false
        previewTimestampSeconds = 0.0
    }
}

// MARK: - 1B. Video Trim Section

struct VideoTrimSectionView: View {
    @ObservedObject var store: VideoToolboxStore
    let outputDirectory: URL
    let detailWidth: CGFloat

    @State private var startSeconds: Double = 0.0
    @State private var endSeconds: Double = 10.0
    @State private var trimMode: VideoTrimMode = .frameAccurate

    private var videoDuration: Double {
        max(0.2, store.primaryMediaInfo?.duration ?? 10.0)
    }

    private var currentRange: VideoTrimRange {
        VideoTrimRange(startSeconds: startSeconds, endSeconds: endSeconds, mode: trimMode)
    }

    private var validation: VideoTrimValidationResult {
        VideoTrimValidator.validate(
            range: currentRange,
            sourceDurationSeconds: store.primaryMediaInfo?.duration,
            inputInfo: store.primaryMediaInfo
        )
    }

    var body: some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.md) {
            AppCard(title: "Trim Video", icon: "timeline.selection") {
                VStack(alignment: .leading, spacing: AppTheme.Spacing.sm) {
                    videoLabeledControl(title: "Trim Mode", wide: detailWidth >= 520) {
                        AppSegmentedBar(
                            "Trim Mode",
                            selection: $trimMode,
                            controlSize: .small,
                            accessibilityLabel: String(localized: "Video trim mode"),
                            accessibilityIdentifier: "videoToolbox.trim.modePicker"
                        ) {
                            ForEach(VideoTrimMode.allCases) { mode in
                                Text(LocalizedStringKey(mode.shortLabel)).tag(mode)
                            }
                        }
                        .fixedSize(horizontal: true, vertical: false)
                    }

                    Text(LocalizedStringKey(trimMode.explanation))
                        .font(AppTheme.Typography.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)

                    videoSliderRow(
                        title: "Start Time",
                        wide: detailWidth >= 520,
                        value: $startSeconds,
                        range: 0...max(0.1, videoDuration - 0.1),
                        step: 0.05,
                        formatted: VideoTrimTimestamp.formatDisplay(seconds: startSeconds),
                        accessibilityIdentifier: "videoToolbox.trim.startSlider"
                    )

                    videoSliderRow(
                        title: "End Time",
                        wide: detailWidth >= 520,
                        value: $endSeconds,
                        range: 0.1...videoDuration,
                        step: 0.05,
                        formatted: VideoTrimTimestamp.formatDisplay(seconds: endSeconds),
                        accessibilityIdentifier: "videoToolbox.trim.endSlider"
                    )

                    HStack {
                        Text("Selection: \(currentRange.displaySummary)")
                            .font(AppTheme.Typography.monoCaption)
                            .foregroundStyle(.secondary)
                        Spacer(minLength: 0)
                    }

                    if let err = validation.errorMessage {
                        AppInfoBanner(style: .error, message: err)
                    } else if let warn = validation.warningMessage {
                        AppInfoBanner(style: .warning, message: warn)
                    }
                }
            }

            HStack {
                Spacer()
                Button {
                    guard let inputURL = store.primaryVideoURL else { return }
                    let request = VideoTrimOperationRequest(
                        inputURL: inputURL,
                        outputDirectory: outputDirectory,
                        range: currentRange,
                        existingFileHandling: AppSettings.shared.existingFileHandling
                    )
                    store.runOperation(title: String(localized: "Trimming video...")) { progress in
                        try await VideoToolboxEngine.trimVideo(request, progress: progress)
                    }
                } label: {
                    Label("Trim Video", systemImage: "scissors")
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.regular)
                .disabled(store.primaryVideoURL == nil || store.isRunning || !validation.isValid)
                .accessibilityIdentifier("videoToolbox.trim.run")
            }
        }
        .onAppear {
            syncBoundsFromMediaInfo()
        }
        .onChange(of: store.primaryMediaInfo?.duration) { _, _ in
            syncBoundsFromMediaInfo()
        }
    }

    private func syncBoundsFromMediaInfo() {
        guard let dur = store.primaryMediaInfo?.duration, dur > 0.2 else { return }
        startSeconds = 0.0
        endSeconds = dur
    }
}

// MARK: - 2. Merge Clips Section

struct VideoMergeSectionView: View {
    @ObservedObject var store: VideoToolboxStore
    let outputDirectory: URL
    let detailWidth: CGFloat
    let onAddClips: () -> Void

    @State private var outputName: String = ""
    @State private var normalizeIfMismatched: Bool = false

    var body: some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.md) {
            AppCard(title: "Clip Sequence", icon: "film.stack") {
                VStack(alignment: .leading, spacing: AppTheme.Spacing.sm) {
                    HStack(spacing: AppTheme.Spacing.xs) {
                        Button {
                            onAddClips()
                        } label: {
                            Label("Add Clips...", systemImage: "plus")
                                .lineLimit(1)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .fixedSize(horizontal: true, vertical: false)

                        Button("Clear") {
                            store.mergeClipURLs.removeAll()
                            store.mergeCompatibility = nil
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .disabled(store.mergeClipURLs.isEmpty)
                        .fixedSize(horizontal: true, vertical: false)

                        Spacer(minLength: 0)
                    }

                    if store.mergeClipURLs.isEmpty {
                        Text("Add two or more video clips in playback order to concatenate.")
                            .font(AppTheme.Typography.caption)
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(Array(store.mergeClipURLs.enumerated()), id: \.element) { idx, clipURL in
                            HStack(spacing: AppTheme.Spacing.xs) {
                                Text("\(idx + 1).")
                                    .font(AppTheme.Typography.monoCaption)
                                    .foregroundStyle(.secondary)
                                Text(clipURL.lastPathComponent)
                                    .font(AppTheme.Typography.caption)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                                Spacer(minLength: 0)

                                Button {
                                    guard idx > 0 else { return }
                                    store.mergeClipURLs.swapAt(idx, idx - 1)
                                } label: {
                                    Image(systemName: "arrow.up")
                                }
                                .buttonStyle(.borderless)
                                .disabled(idx == 0)
                                .help(String(localized: "Move clip up"))
                                .accessibilityLabel(String(localized: "Move clip up"))

                                Button {
                                    guard idx + 1 < store.mergeClipURLs.count else { return }
                                    store.mergeClipURLs.swapAt(idx, idx + 1)
                                } label: {
                                    Image(systemName: "arrow.down")
                                }
                                .buttonStyle(.borderless)
                                .disabled(idx + 1 == store.mergeClipURLs.count)
                                .help(String(localized: "Move clip down"))
                                .accessibilityLabel(String(localized: "Move clip down"))

                                Button {
                                    store.mergeClipURLs.remove(at: idx)
                                    store.mergeCompatibility = nil
                                } label: {
                                    Image(systemName: "xmark.circle")
                                }
                                .buttonStyle(.borderless)
                                .help(String(localized: "Remove clip"))
                                .accessibilityLabel(String(localized: "Remove clip"))
                            }
                            .padding(.vertical, 2)
                        }
                    }

                    if let compat = store.mergeCompatibility {
                        AppInfoBanner(
                            style: compat.isLosslessCompatible ? .success : .warning,
                            message: compat.summary
                        )
                    }

                    Toggle("Auto-normalize mismatched clips (re-encodes if codecs/sizes differ)", isOn: $normalizeIfMismatched)
                        .font(AppTheme.Typography.rowTitle)

                    videoLabeledControl(title: "Output Name", wide: detailWidth >= 520) {
                        TextField("merged_video", text: $outputName)
                            .textFieldStyle(.roundedBorder)
                            .frame(maxWidth: detailWidth >= 520 ? videoPickerWidth(for: detailWidth) : .infinity)
                    }
                }
            }

            HStack {
                Spacer(minLength: 0)
                Button {
                    let req = VideoMergeRequest(
                        clipURLs: store.mergeClipURLs,
                        outputDirectory: outputDirectory,
                        outputBaseName: outputName,
                        normalizeIfMismatched: normalizeIfMismatched,
                        existingFileHandling: .createUnique
                    )
                    store.runOperation(title: String(localized: "Merging video clips...")) { progress in
                        try await VideoToolboxEngine.mergeClips(req, progress: progress)
                    }
                } label: {
                    Label("Merge Clips", systemImage: "film.stack")
                        .lineLimit(1)
                }
                .buttonStyle(.borderedProminent)
                .disabled(store.mergeClipURLs.count < 2 || store.isRunning)
                .fixedSize(horizontal: true, vertical: false)
                .accessibilityIdentifier("videoToolbox.merge.run")
            }
        }
        .task(id: store.mergeClipURLs) {
            guard store.mergeClipURLs.count >= 2 else {
                store.mergeCompatibility = nil
                return
            }
            store.mergeCompatibility = try? await VideoToolboxEngine.inspectMergeCompatibility(clipURLs: store.mergeClipURLs)
        }
    }
}

// MARK: - 3. GIF & Animated WebP Section

struct VideoGIFWebPSectionView: View {
    @ObservedObject var store: VideoToolboxStore
    let outputDirectory: URL
    let detailWidth: CGFloat

    @State private var format: VideoAnimationFormat = .gif
    @State private var fps: Double = 15
    @State private var maxWidth: Int = 640
    @State private var loopCount: Int = 0
    @State private var ditherMode: VideoGIFDitherMode = .sierra2_4a
    @State private var webpQuality: Float = 82
    @State private var useTrimRange: Bool = false
    @State private var trimStart: Double = 0
    @State private var trimEnd: Double = 5

    var body: some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.md) {
            AppCard(title: "Animation Export", icon: "sparkles.rectangle.stack") {
                VStack(alignment: .leading, spacing: AppTheme.Spacing.sm) {
                    let pickerWidth = videoPickerWidth(for: detailWidth)

                    videoLabeledControl(title: "Format", wide: detailWidth >= 520) {
                        AppSegmentedBar("Format", selection: $format) {
                            ForEach(VideoAnimationFormat.allCases) { item in
                                Text(item.localizedTitle).tag(item)
                            }
                        }
                        .fixedSize(horizontal: true, vertical: false)
                    }

                    videoSliderRow(
                        title: "Frame Rate (FPS)",
                        wide: detailWidth >= 520,
                        value: $fps,
                        range: 10...30,
                        step: 1,
                        formatted: "\(Int(fps)) fps"
                    )

                    videoLabeledControl(title: "Width Scale", wide: detailWidth >= 520) {
                        SettingsPopUpPicker(
                            selection: $maxWidth,
                            options: [
                                SettingsPopUpOption(value: 320, title: "320 px"),
                                SettingsPopUpOption(value: 480, title: "480 px"),
                                SettingsPopUpOption(value: 640, title: "640 px"),
                                SettingsPopUpOption(value: 960, title: "960 px")
                            ],
                            width: pickerWidth,
                            accessibilityLabel: String(localized: "Width Scale")
                        )
                    }

                    if format == .gif {
                        videoLabeledControl(title: "Palette Dithering", wide: detailWidth >= 520) {
                            SettingsPopUpPicker(
                                selection: $ditherMode,
                                options: VideoGIFDitherMode.allCases.map {
                                    SettingsPopUpOption(value: $0, title: $0.localizedTitle)
                                },
                                width: pickerWidth,
                                accessibilityLabel: String(localized: "Palette Dithering")
                            )
                        }
                    } else {
                        videoSliderRow(
                            title: "WebP Quality",
                            wide: detailWidth >= 520,
                            value: Binding(
                                get: { Double(webpQuality) },
                                set: { webpQuality = Float($0) }
                            ),
                            range: 35...100,
                            step: 1,
                            formatted: "\(Int(webpQuality))%"
                        )
                    }

                    videoLabeledControl(title: "Looping", wide: detailWidth >= 520) {
                        SettingsPopUpPicker(
                            selection: $loopCount,
                            options: [
                                SettingsPopUpOption(value: 0, title: String(localized: "Infinite Loop")),
                                SettingsPopUpOption(value: 1, title: String(localized: "Play Once")),
                                SettingsPopUpOption(value: 3, title: String(localized: "Loop 3×"))
                            ],
                            width: pickerWidth,
                            accessibilityLabel: String(localized: "Looping")
                        )
                    }

                    Toggle("Trim Clip Range (Seconds)", isOn: $useTrimRange)
                        .font(AppTheme.Typography.rowTitle)

                    if useTrimRange {
                        HStack(spacing: AppTheme.Spacing.sm) {
                            Text("Start:")
                                .font(AppTheme.Typography.caption)
                                .foregroundStyle(.secondary)
                            TextField("0", value: $trimStart, format: .number)
                                .textFieldStyle(.roundedBorder)
                                .frame(width: 68)
                            Text("End:")
                                .font(AppTheme.Typography.caption)
                                .foregroundStyle(.secondary)
                            TextField("5", value: $trimEnd, format: .number)
                                .textFieldStyle(.roundedBorder)
                                .frame(width: 68)
                            Spacer(minLength: 0)
                        }
                    }
                }
            }

            HStack {
                Spacer(minLength: 0)
                Button {
                    guard let inputURL = store.primaryVideoURL else { return }
                    let req = VideoAnimationExportRequest(
                        inputURL: inputURL,
                        outputDirectory: outputDirectory,
                        format: format,
                        fps: Int(fps),
                        maxWidth: maxWidth,
                        loopCount: loopCount,
                        ditherMode: ditherMode,
                        webpQuality: webpQuality,
                        trimStartSeconds: useTrimRange ? trimStart : nil,
                        trimEndSeconds: useTrimRange ? trimEnd : nil,
                        existingFileHandling: .createUnique
                    )
                    store.runOperation(title: String(localized: "Exporting animation...")) { progress in
                        try await VideoToolboxEngine.exportAnimation(req, progress: progress)
                    }
                } label: {
                    Label("Export Animation", systemImage: "sparkles.rectangle.stack")
                        .lineLimit(1)
                }
                .buttonStyle(.borderedProminent)
                .disabled(store.primaryVideoURL == nil || store.isRunning)
                .fixedSize(horizontal: true, vertical: false)
                .accessibilityIdentifier("videoToolbox.gif.run")
            }
        }
    }
}

// MARK: - 4. Audio Track Section

struct VideoAudioTrackSectionView: View {
    @ObservedObject var store: VideoToolboxStore
    let outputDirectory: URL
    let detailWidth: CGFloat

    @State private var action: VideoAudioTrackAction = .extract
    @State private var extractFormat: VideoToolboxAudioExportFormat = .m4a
    @State private var replacementAudioURL: URL? = nil
    @State private var replaceTiming: VideoReplaceAudioTiming = .shortest
    @State private var mixWithOriginal: Bool = false

    var body: some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.md) {
            AppCard(title: "Audio Track Operations", icon: "waveform.badge.minus") {
                VStack(alignment: .leading, spacing: AppTheme.Spacing.sm) {
                    let pickerWidth = videoPickerWidth(for: detailWidth)

                    videoLabeledControl(title: "Operation", wide: detailWidth >= 520) {
                        SettingsPopUpPicker(
                            selection: $action,
                            options: VideoAudioTrackAction.allCases.map {
                                SettingsPopUpOption(value: $0, title: $0.localizedTitle)
                            },
                            width: pickerWidth,
                            accessibilityLabel: String(localized: "Operation")
                        )
                    }

                    switch action {
                    case .extract:
                        videoLabeledControl(title: "Audio Format", wide: detailWidth >= 520) {
                            AppSegmentedBar("Audio Format", selection: $extractFormat) {
                                ForEach(VideoToolboxAudioExportFormat.allCases) { item in
                                    Text(item.rawValue).tag(item)
                                }
                            }
                            .fixedSize(horizontal: true, vertical: false)
                        }
                    case .mute:
                        Text("Losslessly copies the video stream while removing all audio tracks.")
                            .font(AppTheme.Typography.caption)
                            .foregroundStyle(.secondary)
                    case .replace:
                        HStack(spacing: AppTheme.Spacing.sm) {
                            Button {
                                pickReplacementAudio()
                            } label: {
                                Label("Choose Audio...", systemImage: "music.note")
                                    .lineLimit(1)
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                            .fixedSize(horizontal: true, vertical: false)

                            Text(replacementAudioURL?.lastPathComponent ?? String(localized: "No audio selected"))
                                .font(AppTheme.Typography.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                            Spacer(minLength: 0)
                        }

                        videoLabeledControl(title: "Duration Handling", wide: detailWidth >= 520) {
                            SettingsPopUpPicker(
                                selection: $replaceTiming,
                                options: VideoReplaceAudioTiming.allCases.map {
                                    SettingsPopUpOption(value: $0, title: $0.localizedTitle)
                                },
                                width: pickerWidth,
                                accessibilityLabel: String(localized: "Duration Handling")
                            )
                        }

                        Toggle("Mix with original video audio", isOn: $mixWithOriginal)
                            .font(AppTheme.Typography.rowTitle)
                    }
                }
            }

            HStack {
                Spacer(minLength: 0)
                Button {
                    guard let videoURL = store.primaryVideoURL else { return }
                    let req = VideoAudioTrackRequest(
                        videoURL: videoURL,
                        outputDirectory: outputDirectory,
                        action: action,
                        extractFormat: extractFormat,
                        replacementAudioURL: replacementAudioURL,
                        replaceTiming: replaceTiming,
                        mixWithOriginal: mixWithOriginal,
                        existingFileHandling: .createUnique
                    )
                    store.runOperation(title: String(localized: "Processing audio track...")) { progress in
                        try await VideoToolboxEngine.processAudioTrack(req, progress: progress)
                    }
                } label: {
                    Label(action.localizedTitle, systemImage: "waveform")
                        .lineLimit(1)
                }
                .buttonStyle(.borderedProminent)
                .disabled(
                    store.primaryVideoURL == nil
                        || store.isRunning
                        || (action == .replace && replacementAudioURL == nil)
                )
                .fixedSize(horizontal: true, vertical: false)
                .accessibilityIdentifier("videoToolbox.audioTrack.run")
            }
        }
    }

    private func pickReplacementAudio() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [.audio, .mp3, .wav, .mpeg4Audio]
        if panel.runModal() == .OK {
            replacementAudioURL = panel.url
        }
    }
}

// MARK: - 5. Frame Capture Section

struct VideoFrameCaptureSectionView: View {
    @ObservedObject var store: VideoToolboxStore
    let outputDirectory: URL
    let detailWidth: CGFloat

    @State private var mode: VideoFrameCaptureMode = .singleFrame
    @State private var format: VideoFrameCaptureFormat = .png
    @State private var timestampSeconds: Double = 0.0
    @State private var timecodeText: String = "00:00:00.000"
    @State private var intervalSeconds: Double = 2.0
    @State private var contactColumns: Int = 3
    @State private var contactRows: Int = 3

    private var maxDuration: Double {
        max(0.5, store.primaryMediaInfo?.duration ?? 10.0)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.md) {
            AppCard(title: "Frame Capture", icon: "camera.metering.center.weighted") {
                VStack(alignment: .leading, spacing: AppTheme.Spacing.sm) {
                    let pickerWidth = videoPickerWidth(for: detailWidth)

                    videoLabeledControl(title: "Capture Mode", wide: detailWidth >= 520) {
                        SettingsPopUpPicker(
                            selection: $mode,
                            options: VideoFrameCaptureMode.allCases.map {
                                SettingsPopUpOption(value: $0, title: $0.localizedTitle)
                            },
                            width: pickerWidth,
                            accessibilityLabel: String(localized: "Capture Mode")
                        )
                    }

                    videoLabeledControl(title: "Image Format", wide: detailWidth >= 520) {
                        AppSegmentedBar("Image Format", selection: $format) {
                            ForEach(VideoFrameCaptureFormat.allCases) { item in
                                Text(item.rawValue).tag(item)
                            }
                        }
                        .fixedSize(horizontal: true, vertical: false)
                    }

                    switch mode {
                    case .singleFrame:
                        if detailWidth >= 520 {
                            HStack(spacing: AppTheme.Spacing.sm) {
                                Text("Timestamp")
                                    .font(AppTheme.Typography.rowTitle)
                                    .foregroundStyle(.primary)
                                    .lineLimit(1)
                                    .frame(width: 148, alignment: .leading)
                                Slider(value: $timestampSeconds, in: 0...maxDuration)
                                    .onChange(of: timestampSeconds) { _, newVal in
                                        timecodeText = VideoSubtitleEngine.formatVTTTimestamp(newVal)
                                    }
                                TextField("00:00:00.000", text: $timecodeText)
                                    .textFieldStyle(.roundedBorder)
                                    .font(AppTheme.Typography.monoCaption)
                                    .frame(width: 104)
                                    .onSubmit {
                                        if let parsed = VideoSubtitleEngine.parseTimestamp(timecodeText) {
                                            timestampSeconds = min(maxDuration, max(0, parsed))
                                        }
                                    }
                            }
                        } else {
                            VStack(alignment: .leading, spacing: AppTheme.Spacing.xs) {
                                HStack {
                                    Text("Timestamp")
                                        .font(AppTheme.Typography.rowTitle)
                                        .foregroundStyle(.primary)
                                        .lineLimit(1)
                                    Spacer(minLength: 0)
                                    TextField("00:00:00.000", text: $timecodeText)
                                        .textFieldStyle(.roundedBorder)
                                        .font(AppTheme.Typography.monoCaption)
                                        .frame(width: 104)
                                        .onSubmit {
                                            if let parsed = VideoSubtitleEngine.parseTimestamp(timecodeText) {
                                                timestampSeconds = min(maxDuration, max(0, parsed))
                                            }
                                        }
                                }
                                Slider(value: $timestampSeconds, in: 0...maxDuration)
                                    .onChange(of: timestampSeconds) { _, newVal in
                                        timecodeText = VideoSubtitleEngine.formatVTTTimestamp(newVal)
                                    }
                            }
                        }
                    case .intervalBurst:
                        videoLabeledControl(title: "Interval (seconds)", wide: detailWidth >= 520) {
                            TextField("2.0", value: $intervalSeconds, format: .number)
                                .textFieldStyle(.roundedBorder)
                                .frame(width: 84)
                        }
                    case .contactSheet:
                        videoLabeledControl(title: "Grid", wide: detailWidth >= 520) {
                            HStack(spacing: AppTheme.Spacing.sm) {
                                SettingsPopUpPicker(
                                    selection: $contactColumns,
                                    options: [
                                        SettingsPopUpOption(value: 3, title: String(localized: "3 Columns")),
                                        SettingsPopUpOption(value: 4, title: String(localized: "4 Columns"))
                                    ],
                                    width: 114,
                                    accessibilityLabel: String(localized: "Columns")
                                )
                                SettingsPopUpPicker(
                                    selection: $contactRows,
                                    options: [
                                        SettingsPopUpOption(value: 2, title: String(localized: "2 Rows")),
                                        SettingsPopUpOption(value: 3, title: String(localized: "3 Rows")),
                                        SettingsPopUpOption(value: 4, title: String(localized: "4 Rows"))
                                    ],
                                    width: 114,
                                    accessibilityLabel: String(localized: "Rows")
                                )
                            }
                        }
                    }
                }
            }

            HStack {
                Spacer(minLength: 0)
                Button {
                    guard let inputURL = store.primaryVideoURL else { return }
                    let parsedTS = VideoSubtitleEngine.parseTimestamp(timecodeText) ?? timestampSeconds
                    let req = VideoFrameCaptureRequest(
                        inputURL: inputURL,
                        outputDirectory: outputDirectory,
                        mode: mode,
                        format: format,
                        timestampSeconds: parsedTS,
                        intervalSeconds: intervalSeconds,
                        contactSheetColumns: contactColumns,
                        contactSheetRows: contactRows,
                        existingFileHandling: .createUnique
                    )
                    store.runOperation(title: String(localized: "Capturing frames...")) { progress in
                        try await VideoToolboxEngine.captureFrames(req, progress: progress)
                    }
                } label: {
                    Label("Capture Frames", systemImage: "camera")
                        .lineLimit(1)
                }
                .buttonStyle(.borderedProminent)
                .disabled(store.primaryVideoURL == nil || store.isRunning)
                .fixedSize(horizontal: true, vertical: false)
                .accessibilityIdentifier("videoToolbox.frameCapture.run")
            }
        }
    }
}

// MARK: - Shared Responsive Form Helpers

func videoPickerWidth(for detailWidth: CGFloat) -> CGFloat {
    detailWidth >= 520
        ? AppTheme.Layout.settingsPickerWidth
        : min(AppTheme.Layout.settingsPickerWidth, max(180, detailWidth - 68))
}

@ViewBuilder
func videoLabeledControl<Content: View>(
    title: LocalizedStringKey,
    wide: Bool,
    @ViewBuilder content: () -> Content
) -> some View {
    if wide {
        HStack(alignment: .center, spacing: AppTheme.Spacing.md) {
            Text(title)
                .font(AppTheme.Typography.rowTitle)
                .foregroundStyle(.primary)
                .lineLimit(1)
            Spacer(minLength: AppTheme.Spacing.sm)
            content()
        }
        .frame(minHeight: AppTheme.Layout.cardRowMinHeight)
    } else {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.xs) {
            Text(title)
                .font(AppTheme.Typography.rowTitle)
                .foregroundStyle(.primary)
                .lineLimit(1)
            content()
        }
    }
}

@ViewBuilder
func videoSliderRow(
    title: LocalizedStringKey,
    wide: Bool,
    value: Binding<Double>,
    range: ClosedRange<Double>,
    step: Double,
    formatted: String,
    valueWidth: CGFloat = 68,
    accessibilityIdentifier: String? = nil
) -> some View {
    if wide {
        HStack(spacing: AppTheme.Spacing.sm) {
            Text(title)
                .font(AppTheme.Typography.rowTitle)
                .foregroundStyle(.primary)
                .lineLimit(1)
                .frame(width: 148, alignment: .leading)
            if let accessibilityIdentifier {
                Slider(value: value, in: range, step: step)
                    .accessibilityIdentifier(accessibilityIdentifier)
            } else {
                Slider(value: value, in: range, step: step)
            }
            Text(formatted)
                .font(AppTheme.Typography.monoCaption)
                .foregroundStyle(.secondary)
                .frame(minWidth: valueWidth, alignment: .trailing)
        }
        .frame(minHeight: AppTheme.Layout.cardRowMinHeight)
    } else {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.xxs) {
            HStack(spacing: AppTheme.Spacing.sm) {
                Text(title)
                    .font(AppTheme.Typography.rowTitle)
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                Spacer(minLength: 0)
                Text(formatted)
                    .font(AppTheme.Typography.monoCaption)
                    .foregroundStyle(.secondary)
            }
            if let accessibilityIdentifier {
                Slider(value: value, in: range, step: step)
                    .accessibilityIdentifier(accessibilityIdentifier)
            } else {
                Slider(value: value, in: range, step: step)
            }
        }
    }
}
