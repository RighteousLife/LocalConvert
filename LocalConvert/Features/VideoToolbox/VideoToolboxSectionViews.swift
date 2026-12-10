import SwiftUI
import AppKit
import UniformTypeIdentifiers

// MARK: - 1. Compress Section

struct VideoCompressSectionView: View {
    @ObservedObject var store: VideoToolboxStore
    let outputDirectory: URL
    let detailWidth: CGFloat

    @State private var codec: VideoCompressCodec = .hevcHardware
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
                    labeledPicker(title: "Encoder", wide: detailWidth >= 520) {
                        Picker("Encoder", selection: $codec) {
                            ForEach(availableCodecs) { item in
                                Text(item.localizedTitle).tag(item)
                            }
                        }
                        .labelsHidden()
                        .pickerStyle(.menu)
                    }

                    labeledPicker(title: "Rate Control", wide: detailWidth >= 520) {
                        Picker("Rate Control", selection: $rateMode) {
                            ForEach(VideoCompressRateMode.allCases) { item in
                                Text(item.localizedTitle).tag(item)
                            }
                        }
                        .labelsHidden()
                        .pickerStyle(.segmented)
                        .fixedSize(horizontal: true, vertical: false)
                    }

                    if rateMode == .targetSizeMB {
                        HStack(spacing: AppTheme.Spacing.sm) {
                            Text("Target Size (MB)")
                                .font(AppTheme.Typography.caption)
                                .foregroundStyle(.secondary)
                            Slider(value: $targetSizeMB, in: 2...500, step: 1)
                            Text("\(Int(targetSizeMB)) MB")
                                .font(AppTheme.Typography.monoCaption)
                                .frame(minWidth: 58, alignment: .trailing)
                        }
                        if let est = estimatedBitrateText {
                            Text(est)
                                .font(AppTheme.Typography.rowSubtitle)
                                .foregroundStyle(.secondary)
                        }
                    } else {
                        HStack(spacing: AppTheme.Spacing.sm) {
                            Text("Quality")
                                .font(AppTheme.Typography.caption)
                                .foregroundStyle(.secondary)
                            Slider(value: $qualityPercent, in: 25...95, step: 1)
                            Text("\(Int(qualityPercent))%")
                                .font(AppTheme.Typography.monoCaption)
                                .frame(minWidth: 44, alignment: .trailing)
                        }
                    }

                    labeledPicker(title: "Max Resolution", wide: detailWidth >= 520) {
                        Picker("Max Resolution", selection: $resolution) {
                            ForEach(VideoResolutionPreset.allCases) { item in
                                Text(item.localizedTitle).tag(item)
                            }
                        }
                        .labelsHidden()
                        .pickerStyle(.menu)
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

                                Button {
                                    guard idx + 1 < store.mergeClipURLs.count else { return }
                                    store.mergeClipURLs.swapAt(idx, idx + 1)
                                } label: {
                                    Image(systemName: "arrow.down")
                                }
                                .buttonStyle(.borderless)
                                .disabled(idx + 1 == store.mergeClipURLs.count)

                                Button {
                                    store.mergeClipURLs.remove(at: idx)
                                    store.mergeCompatibility = nil
                                } label: {
                                    Image(systemName: "xmark.circle")
                                }
                                .buttonStyle(.borderless)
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
                        .font(AppTheme.Typography.caption)

                    labeledPicker(title: "Output Name", wide: detailWidth >= 520) {
                        TextField("merged_video", text: $outputName)
                            .textFieldStyle(.roundedBorder)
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
                    labeledPicker(title: "Format", wide: detailWidth >= 520) {
                        Picker("Format", selection: $format) {
                            ForEach(VideoAnimationFormat.allCases) { item in
                                Text(item.localizedTitle).tag(item)
                            }
                        }
                        .labelsHidden()
                        .pickerStyle(.segmented)
                        .fixedSize(horizontal: true, vertical: false)
                    }

                    HStack(spacing: AppTheme.Spacing.sm) {
                        Text("Frame Rate (FPS)")
                            .font(AppTheme.Typography.caption)
                            .foregroundStyle(.secondary)
                        Slider(value: $fps, in: 10...30, step: 1)
                        Text("\(Int(fps)) fps")
                            .font(AppTheme.Typography.monoCaption)
                            .frame(minWidth: 52, alignment: .trailing)
                    }

                    labeledPicker(title: "Width Scale", wide: detailWidth >= 520) {
                        Picker("Width Scale", selection: $maxWidth) {
                            Text("320 px").tag(320)
                            Text("480 px").tag(480)
                            Text("640 px").tag(640)
                            Text("960 px").tag(960)
                        }
                        .labelsHidden()
                        .pickerStyle(.menu)
                    }

                    if format == .gif {
                        labeledPicker(title: "Palette Dithering", wide: detailWidth >= 520) {
                            Picker("Palette Dithering", selection: $ditherMode) {
                                ForEach(VideoGIFDitherMode.allCases) { item in
                                    Text(item.localizedTitle).tag(item)
                                }
                            }
                            .labelsHidden()
                            .pickerStyle(.menu)
                        }
                    } else {
                        HStack(spacing: AppTheme.Spacing.sm) {
                            Text("WebP Quality")
                                .font(AppTheme.Typography.caption)
                                .foregroundStyle(.secondary)
                            Slider(value: $webpQuality, in: 35...100, step: 1)
                            Text("\(Int(webpQuality))%")
                                .font(AppTheme.Typography.monoCaption)
                                .frame(minWidth: 44, alignment: .trailing)
                        }
                    }

                    labeledPicker(title: "Looping", wide: detailWidth >= 520) {
                        Picker("Looping", selection: $loopCount) {
                            Text("Infinite Loop").tag(0)
                            Text("Play Once").tag(1)
                            Text("Loop 3×").tag(3)
                        }
                        .labelsHidden()
                        .pickerStyle(.menu)
                    }

                    Toggle("Trim Clip Range (Seconds)", isOn: $useTrimRange)
                        .font(AppTheme.Typography.caption)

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
                    labeledPicker(title: "Operation", wide: detailWidth >= 520) {
                        Picker("Operation", selection: $action) {
                            ForEach(VideoAudioTrackAction.allCases) { item in
                                Text(item.localizedTitle).tag(item)
                            }
                        }
                        .labelsHidden()
                        .pickerStyle(.menu)
                    }

                    switch action {
                    case .extract:
                        labeledPicker(title: "Audio Format", wide: detailWidth >= 520) {
                            Picker("Audio Format", selection: $extractFormat) {
                                ForEach(VideoToolboxAudioExportFormat.allCases) { item in
                                    Text(item.rawValue).tag(item)
                                }
                            }
                            .labelsHidden()
                            .pickerStyle(.segmented)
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

                        labeledPicker(title: "Duration Handling", wide: detailWidth >= 520) {
                            Picker("Duration Handling", selection: $replaceTiming) {
                                ForEach(VideoReplaceAudioTiming.allCases) { item in
                                    Text(item.localizedTitle).tag(item)
                                }
                            }
                            .labelsHidden()
                            .pickerStyle(.menu)
                        }

                        Toggle("Mix with original video audio", isOn: $mixWithOriginal)
                            .font(AppTheme.Typography.caption)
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
                    labeledPicker(title: "Capture Mode", wide: detailWidth >= 520) {
                        Picker("Capture Mode", selection: $mode) {
                            ForEach(VideoFrameCaptureMode.allCases) { item in
                                Text(item.localizedTitle).tag(item)
                            }
                        }
                        .labelsHidden()
                        .pickerStyle(.menu)
                    }

                    labeledPicker(title: "Image Format", wide: detailWidth >= 520) {
                        Picker("Image Format", selection: $format) {
                            ForEach(VideoFrameCaptureFormat.allCases) { item in
                                Text(item.rawValue).tag(item)
                            }
                        }
                        .labelsHidden()
                        .pickerStyle(.segmented)
                        .fixedSize(horizontal: true, vertical: false)
                    }

                    switch mode {
                    case .singleFrame:
                        HStack(spacing: AppTheme.Spacing.sm) {
                            Text("Timestamp")
                                .font(AppTheme.Typography.caption)
                                .foregroundStyle(.secondary)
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
                    case .intervalBurst:
                        HStack(spacing: AppTheme.Spacing.sm) {
                            Text("Interval (seconds)")
                                .font(AppTheme.Typography.caption)
                                .foregroundStyle(.secondary)
                            TextField("2.0", value: $intervalSeconds, format: .number)
                                .textFieldStyle(.roundedBorder)
                                .frame(width: 72)
                            Spacer(minLength: 0)
                        }
                    case .contactSheet:
                        HStack(spacing: AppTheme.Spacing.sm) {
                            Text("Grid:")
                                .font(AppTheme.Typography.caption)
                                .foregroundStyle(.secondary)
                            Picker("Columns", selection: $contactColumns) {
                                Text("3 Columns").tag(3)
                                Text("4 Columns").tag(4)
                            }
                            .labelsHidden()
                            .pickerStyle(.menu)
                            Picker("Rows", selection: $contactRows) {
                                Text("2 Rows").tag(2)
                                Text("3 Rows").tag(3)
                                Text("4 Rows").tag(4)
                            }
                            .labelsHidden()
                            .pickerStyle(.menu)
                            Spacer(minLength: 0)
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

// MARK: - Responsive Form Helper

@ViewBuilder
private func labeledPicker<Content: View>(
    title: LocalizedStringKey,
    wide: Bool,
    @ViewBuilder content: () -> Content
) -> some View {
    if wide {
        HStack(spacing: AppTheme.Spacing.sm) {
            Text(title)
                .font(AppTheme.Typography.caption)
                .foregroundStyle(.secondary)
            Spacer(minLength: AppTheme.Spacing.xs)
            content()
        }
    } else {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.xxs) {
            Text(title)
                .font(AppTheme.Typography.caption)
                .foregroundStyle(.secondary)
            content()
        }
    }
}
