import SwiftUI
import UniformTypeIdentifiers

// MARK: - Audio Toolbox Navigation Sections

enum AudioToolboxSection: String, CaseIterable, Identifiable {
    case convert = "Convert & Codec"
    case trim = "Quick Trim & Segments"
    case audioEditor = "Audio Editor 2.0"
    case merge = "Merge Audio"
    case effects = "Adjust & Effects"
    case metadata = "Tags & Cover Art"
    case spotifyCompatibility = "Spotify Compatibility"

    var id: String { rawValue }

    var iconName: String {
        switch self {
        case .convert: return "waveform.badge.plus"
        case .trim: return "scissors"
        case .audioEditor: return "slider.horizontal.below.rectangle"
        case .merge: return "arrow.triangle.merge"
        case .effects: return "slider.vertical.3"
        case .metadata: return "music.note.list"
        case .spotifyCompatibility: return "checkmark.seal"
        }
    }

    var summary: String {
        switch self {
        case .convert: return "Choose container format, codec, bitrate/VBR, sample rate, bit depth, channels, or lossless stream copy."
        case .trim: return "Inspect real audio waveforms, trim non-destructively, extract multiple segments, or remove silence."
        case .audioEditor: return "Non-destructive multitrack audio editor with timeline, scrubbing, fades, crossfades, effects, and mixdown."
        case .merge: return "Combine multiple audio tracks seamlessly in custom order across differing sample rates or formats."
        case .effects: return "Apply non-destructive EQ, fade-in/out, volume gain, speed/pitch scaling, noise reduction, compression, and EBU R128 normalization."
        case .metadata: return "Edit ID3 / Vorbis / MP4 tags, multi-line lyrics, and embedded album artwork."
        case .spotifyCompatibility: return "Inspect MP3, M4A, MP4, lossless, and DRM tracks for Spotify local-file playback and safely normalize metadata."
        }
    }
}

enum AudioEffectsSubMode: String, CaseIterable, Identifiable {
    case effectsChain = "Effects Chain"
    case studioMaster = "Studio Master"

    var id: String { rawValue }
}

// MARK: - Audio Toolbox View

struct AudioToolboxView: View {
    @EnvironmentObject var appState: AppState
    @ObservedObject private var metadataManager = MetadataManager.shared
    @StateObject private var previewPlayer = AudioPreviewController()
    @FilteredAppStorage("settings.hiddenSidebarSubCategoriesJSON", store: AppStoragePaths.userDefaults)
    private var hiddenSubCategoriesJSON: String = "{}"

    var hideEmbeddedAudioEditor: Bool = false

    @State private var primaryInfo: MediaInfo?
    @State private var waveform: AudioWaveformData?
    @State private var isLoadingWaveform = false
    @State private var waveformError: String?
    @State private var primaryDetailsTask: Task<Void, Never>?

    @State private var silenceIntervals: [AudioSilenceInterval] = []
    @State private var isDetectingSilence = false

    @State private var showSavePresetPopover = false
    @State private var presetName = ""
    @State private var presetDescription = ""
    @State private var statusBanner: String?
    @State private var statusBannerIsWarning = false
    @State private var lastOutputURL: URL? = nil
    @State private var isReducingToTargetSize = false
    @State private var isTranscribingAudio = false
    @State private var transcriptExportFormat: TranscriptionExportFormat = .md
    @State private var isDropTargeted = false
    @State private var showingSaveInPlaceConfirmation = false
    @State private var effectsSubMode: AudioEffectsSubMode = .effectsChain

    private var visibleSections: [AudioToolboxSection] {
        let base = hideEmbeddedAudioEditor
            ? AudioToolboxSection.allCases.filter { $0 != .audioEditor }
            : AudioToolboxSection.allCases
        let hidden = SidebarConfiguration.decodeHiddenSubCategoryIDs(from: hiddenSubCategoriesJSON)
        let visibleIDs = Set(SidebarConfiguration.visibleSubCategoryIDs(for: .audioWorkspace, hiddenMap: hidden))
        let filtered = base.filter { $0 == .audioEditor || visibleIDs.contains($0.rawValue) }
        return filtered.isEmpty ? [base[0]] : filtered
    }

    private var selectedSection: AudioToolboxSection {
        let current = appState.audioToolboxStore.selectedSection
        if hideEmbeddedAudioEditor && current == .audioEditor {
            return visibleSections.first ?? .convert
        }
        return current
    }

    private var selectedSectionBinding: Binding<AudioToolboxSection> {
        Binding(
            get: { appState.audioToolboxStore.selectedSection },
            set: { appState.audioToolboxStore.selectedSection = $0 }
        )
    }

    private var selectedFileIds: Set<UUID> {
        appState.audioToolboxStore.selectedFileIds
    }

    private var orderedMergeIDs: [UUID] {
        appState.audioToolboxStore.orderedMergeIDs
    }

    private var candidateFiles: [DroppedFile] {
        appState.droppedFiles.filter { file in
            guard let fmt = file.detectedFormat else { return false }
            return fmt.category == .audio || fmt.category == .video
        }
    }

    private var selectedFiles: [DroppedFile] {
        if selectedSection == .merge {
            let map = Dictionary(uniqueKeysWithValues: candidateFiles.map { ($0.id, $0) })
            let ordered = orderedMergeIDs.compactMap { map[$0] }
            let selectedSet = selectedFileIds
            return ordered.filter { selectedSet.contains($0.id) }
        }
        return candidateFiles.filter { selectedFileIds.contains($0.id) }
    }

    private var primaryURL: URL? {
        selectedFiles.first?.url ?? candidateFiles.first?.url
    }

    private var targetFormat: FileFormat {
        appState.audioToolboxStore.targetFormat(for: primaryURL)
    }

    private var targetFormatBinding: Binding<FileFormat> {
        appState.audioToolboxStore.targetFormatBinding(for: primaryURL)
    }

    private var config: AudioToolboxConfig {
        appState.audioToolboxStore.config(for: primaryURL)
    }

    private var configBinding: Binding<AudioToolboxConfig> {
        appState.audioToolboxStore.configBinding(for: primaryURL)
    }

    private var preserveMetadata: Bool {
        appState.audioToolboxStore.preserveMetadata(for: primaryURL)
    }

    private var preserveMetadataBinding: Binding<Bool> {
        appState.audioToolboxStore.preserveMetadataBinding(for: primaryURL)
    }

    private var trimStart: Double {
        appState.audioToolboxStore.trimStart(for: primaryURL)
    }

    private var trimStartBinding: Binding<Double> {
        appState.audioToolboxStore.trimStartBinding(for: primaryURL)
    }

    private var trimEnd: Double {
        appState.audioToolboxStore.trimEnd(for: primaryURL)
    }

    private var trimEndBinding: Binding<Double> {
        appState.audioToolboxStore.trimEndBinding(for: primaryURL)
    }

    private var currentValidation: AudioValidationResult {
        var effective = config
        syncOperationAndTrim(into: &effective)
        return AudioConversionValidator.validate(
            config: effective,
            outputFormat: targetFormat,
            sourceInfo: primaryInfo
        )
    }

    var body: some View {
        HSplitView {
            // Left Toolbox Sidebar
            List(visibleSections, selection: selectedSectionBinding) { section in
                AppToolboxSidebarRow(
                    String(localized: String.LocalizationValue(section.rawValue)),
                    systemImage: section.iconName,
                    isSelected: selectedSection == section
                )
                .tag(section)
            }
            .listStyle(.sidebar)
            .frame(minWidth: AppTheme.Layout.toolboxSidebarMin, maxWidth: AppTheme.Layout.toolboxSidebarMax)
            .appSecondarySidebarSurface()

            // Main Workspace
            VStack(spacing: 0) {
                if selectedSection == .audioEditor {
                    AudioEditorRootView(store: appState.audioEditorStore)
                } else if candidateFiles.isEmpty && selectedSection != .spotifyCompatibility {
                    emptyDropView
                } else {
                    workspaceContent
                }
            }
            .frame(minWidth: 0, maxWidth: .infinity, maxHeight: .infinity)
            .appWorkspaceSurface()
        }
        .navigationTitle(hideEmbeddedAudioEditor ? String(localized: "Audio Workspace") : String(localized: "Audio Toolbox"))
        .onDrop(of: [.fileURL], isTargeted: $isDropTargeted) { providers in
            handleDroppedProviders(providers)
        }
        .onAppear {
            ensureVisibleSectionSelected()
            syncCandidateSelection()
        }
        .onChange(of: hiddenSubCategoriesJSON) { _, _ in
            ensureVisibleSectionSelected()
        }
        .onChange(of: candidateFiles.map(\.id)) { _, _ in syncCandidateSelection() }
        .onChange(of: selectedFileIds) { _, _ in loadPrimaryDetails() }
        .onChange(of: selectedSection) { _, newSec in
            if newSec == .metadata, let url = primaryURL {
                Task { await metadataManager.load(url: url) }
            } else if newSec == .trim, waveform == nil {
                loadPrimaryDetails()
            }
        }
        .onDisappear {
            primaryDetailsTask?.cancel()
            previewPlayer.stop()
        }
    }

    // MARK: - Empty Drop Zone

    @ViewBuilder
    private var emptyDropView: some View {
        AppEmptyStateView(
            icon: "waveform.circle",
            title: "No Audio Files Loaded",
            subtitle: "Drop audio or video files anywhere, or add tracks to use Audio Toolbox.",
            isDropTargeted: isDropTargeted,
            primaryButtonTitle: "Add Audio Files...",
            primaryButtonIcon: "plus",
            onPrimaryAction: openFilePicker
        )
    }

    // MARK: - Workspace Content

    @ViewBuilder
    private var workspaceContent: some View {
        let audioMetadataText: String? = primaryInfo.flatMap { info in
            guard let audio = info.primaryAudioStream else { return nil }
            let rateStr = audio.sampleRate.map { "\($0 / 1000)kHz" } ?? ""
            let chStr = audio.channels == 1 ? "Mono" : (audio.channels == 2 ? "Stereo" : "\(audio.channels ?? 0)ch")
            return "\(audio.codecName.uppercased()) · \(rateStr) · \(chStr) · \(AudioWaveformView.formatTime(info.duration))"
        }

        VStack(spacing: 0) {
            AppToolboxHeader(
                title: LocalizedStringKey(selectedSection.rawValue),
                subtitle: LocalizedStringKey(selectedSection.summary),
                metadataText: selectedSection == .spotifyCompatibility ? nil : audioMetadataText
            )
            .frame(maxWidth: AppTheme.Layout.readableDetailMaxWidth, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .center)

            // File Selection Header Strip
            if selectedSection != .spotifyCompatibility {
                fileSelectionStrip
                    .frame(maxWidth: AppTheme.Layout.readableDetailMaxWidth)
                    .frame(maxWidth: .infinity, alignment: .center)
                    .background(AppTheme.Colors.subtleSurface)
                    .overlay(alignment: .top) { AppDivider() }
                    .overlay(alignment: .bottom) { AppDivider() }
            }

            // Scrollable Main Section View
            ScrollView {
                VStack(alignment: .leading, spacing: AppTheme.Spacing.lg) {
                    switch selectedSection {
                    case .convert:
                        AudioCodecOptionsView(
                            targetFormat: targetFormatBinding,
                            config: configBinding,
                            preserveMetadata: preserveMetadataBinding,
                            sourceInfo: primaryInfo,
                            validation: currentValidation,
                            sourceFormat: selectedFiles.first?.detectedFormat,
                            primarySourceBytes: selectedFiles.first?.fileSize,
                            isCompressingTargetSize: isReducingToTargetSize,
                            onReduceToTargetBytes: selectedFiles.isEmpty ? nil : { targetBytes in
                                reduceSelectedAudioToTargetSize(targetBytes: targetBytes)
                            }
                        )

                    case .trim:
                        trimAndSegmentsSection

                    case .audioEditor:
                        EmptyView()

                    case .merge:
                        mergeOrderSection
                        AudioCodecOptionsView(
                            targetFormat: targetFormatBinding,
                            config: configBinding,
                            preserveMetadata: preserveMetadataBinding,
                            sourceInfo: primaryInfo,
                            validation: currentValidation
                        )

                    case .effects:
                        VStack(alignment: .leading, spacing: AppTheme.Spacing.md) {
                            HStack {
                                Spacer(minLength: 0)
                                AppSegmentedBar(
                                    "Audio Effects Mode",
                                    selection: $effectsSubMode,
                                    controlSize: .regular,
                                    accessibilityLabel: String(localized: "Audio effects mode"),
                                    accessibilityIdentifier: "audio.effects.modePicker"
                                ) {
                                    ForEach(AudioEffectsSubMode.allCases) { mode in
                                        Text(LocalizedStringKey(mode.rawValue))
                                            .lineLimit(1)
                                            .tag(mode)
                                    }
                                }
                                .fixedSize(horizontal: true, vertical: false)
                                Spacer(minLength: 0)
                            }

                            switch effectsSubMode {
                            case .effectsChain:
                                AudioEffectsView(config: configBinding, primaryInputURL: primaryURL)
                            case .studioMaster:
                                AudioStudioEnhancerView(
                                    externalInputURLs: selectedFiles.map(\.url),
                                    isEmbeddedInScrollView: true
                                )
                            }
                        }

                    case .metadata:
                        embeddedMetadataSection

                    case .spotifyCompatibility:
                        SpotifyCompatibilityView()
                    }
                }
                .padding(AppTheme.Spacing.lg)
                .frame(minWidth: 0, maxWidth: AppTheme.Layout.readableDetailMaxWidth, alignment: .leading)
                .frame(maxWidth: .infinity, alignment: .center)
            }

            // Bottom Action Bar
            if selectedSection != .spotifyCompatibility && !(selectedSection == .effects && effectsSubMode == .studioMaster) {
                AppBottomActionBar {
                    bottomActionBar
                        .frame(maxWidth: AppTheme.Layout.readableDetailMaxWidth, alignment: .leading)
                        .frame(maxWidth: .infinity, alignment: .center)
                }
            }
        }
    }

    // MARK: - File Strip

    @ViewBuilder
    private var fileSelectionStrip: some View {
        let items = candidateFiles.map { file in
            AppFileSelectionStripItem(
                id: file.id,
                title: file.url.lastPathComponent,
                formatLabel: file.detectedFormat?.shortExtensionLabel ?? "",
                isSelected: selectedFileIds.contains(file.id)
            )
        }

        AppFileSelectionStrip(
            title: "Tracks (\(selectedFiles.count) of \(candidateFiles.count) selected)",
            items: items,
            onToggleItem: { id in
                if appState.audioToolboxStore.selectedFileIds.contains(id) {
                    appState.audioToolboxStore.selectedFileIds.remove(id)
                } else {
                    appState.audioToolboxStore.selectedFileIds.insert(id)
                }
            }
        ) {
            Button("Add More...") { openFilePicker() }
                .controlSize(.small)
            Button("Select All") { appState.audioToolboxStore.selectedFileIds = Set(candidateFiles.map(\.id)) }
                .controlSize(.small)
            Button("None") { appState.audioToolboxStore.selectedFileIds.removeAll() }
                .controlSize(.small)
        }
    }

    // MARK: - Trim, Segments & Silence Section

    @ViewBuilder
    private var trimAndSegmentsSection: some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.md) {
            AppCard(title: "Waveform & Range Selector", icon: "waveform") {
                VStack(alignment: .leading, spacing: AppTheme.Spacing.sm + 2) {
                    HStack {
                        Spacer()
                        if let url = primaryURL {
                            Button {
                                previewPlayer.togglePlay(
                                    url: url,
                                    startTime: trimStart,
                                    endTime: trimEnd > trimStart ? trimEnd : nil
                                )
                            } label: {
                                Label(previewPlayer.isPlaying ? "Stop Preview" : "Play Selection", systemImage: previewPlayer.isPlaying ? "stop.fill" : "play.fill")
                            }
                            .controlSize(.small)
                        }
                    }

                    if isLoadingWaveform {
                        HStack(spacing: 8) {
                            ProgressView().controlSize(.small)
                            Text("Extracting real PCM waveform...")
                                .font(AppTheme.Typography.rowSubtitle)
                                .foregroundStyle(.secondary)
                        }
                        .frame(maxWidth: .infinity, minHeight: 88)
                    } else if let wf = waveform {
                        AudioWaveformView(
                            waveform: wf,
                            trimStart: trimStartBinding,
                            trimEnd: trimEndBinding,
                            segments: config.segments,
                            silenceIntervals: silenceIntervals,
                            currentTime: previewPlayer.currentTime
                        )
                    } else if let err = waveformError {
                        Text(err)
                            .font(AppTheme.Typography.rowSubtitle)
                            .foregroundStyle(.red)
                    }

                    // Numeric Trim Controls
                    let numericFields = HStack(spacing: 12) {
                        HStack(spacing: 6) {
                            Text("Start (s):")
                                .font(AppTheme.Typography.rowSubtitle)
                                .fixedSize(horizontal: true, vertical: false)
                            TextField("0.0", value: trimStartBinding, format: .number.precision(.fractionLength(2)))
                                .textFieldStyle(.roundedBorder)
                                .frame(width: 74)
                        }
                        HStack(spacing: 6) {
                            Text("End (s):")
                                .font(AppTheme.Typography.rowSubtitle)
                                .fixedSize(horizontal: true, vertical: false)
                            TextField("0.0", value: trimEndBinding, format: .number.precision(.fractionLength(2)))
                                .textFieldStyle(.roundedBorder)
                                .frame(width: 74)
                        }
                    }

                    let segmentButtons = HStack(spacing: 8) {
                        Button("Add Segment") {
                            let endVal = trimEnd > trimStart ? trimEnd : (primaryInfo?.duration ?? trimStart + 1.0)
                            let seg = AudioTrimSegment(
                                startTime: max(0, trimStart),
                                endTime: max(trimStart + 0.1, endVal),
                                label: "seg\(config.segments.count + 1)"
                            )
                            appState.audioToolboxStore.updateConfig(
                                for: primaryURL,
                                explicitType: .audioToolboxSegmentEdit,
                                explicitTitle: "Add Audio Segment",
                                transactionGroupID: UUID()
                            ) { $0.segments.append(seg) }
                        }
                        .controlSize(.small)
                        .fixedSize(horizontal: true, vertical: false)
                        .disabled(trimEnd <= trimStart)

                        if let wf = waveform {
                            Button("Reset Bounds") {
                                appState.audioToolboxStore.setTrimBounds(start: 0, end: wf.duration, for: primaryURL)
                            }
                            .controlSize(.small)
                            .fixedSize(horizontal: true, vertical: false)
                        }
                    }

                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 12) {
                            numericFields
                            Spacer(minLength: AppTheme.Spacing.xs)
                            segmentButtons
                        }

                        VStack(alignment: .leading, spacing: AppTheme.Spacing.xs + 2) {
                            HStack(spacing: 12) {
                                numericFields
                                Spacer(minLength: 0)
                            }
                            HStack(spacing: AppTheme.Spacing.sm) {
                                segmentButtons
                                Spacer(minLength: 0)
                            }
                        }
                    }
                }
            }

            // Multi-Segment List
            AppCard(title: "Multi-Segment Extraction (\(config.segments.count) segments)", icon: "scissors") {
                VStack(alignment: .leading, spacing: AppTheme.Spacing.sm) {
                    HStack {
                        Spacer()
                        if !config.segments.isEmpty {
                            Button("Clear Segments", role: .destructive) {
                                appState.audioToolboxStore.updateConfig(
                                    for: primaryURL,
                                    explicitType: .audioToolboxSegmentEdit,
                                    explicitTitle: "Clear Audio Segments",
                                    transactionGroupID: UUID()
                                ) { $0.segments.removeAll() }
                            }
                            .controlSize(.small)
                            .fixedSize(horizontal: true, vertical: false)
                        }
                    }

                    if config.segments.isEmpty {
                        Text("When no segments are listed, single-range trim (Start → End) applies. Add multiple segments above to export separate clips.")
                            .font(AppTheme.Typography.rowSubtitle)
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(configBinding.segments) { $seg in
                            ViewThatFits(in: .horizontal) {
                                HStack(spacing: 8) {
                                    TextField("Label", text: $seg.label)
                                        .textFieldStyle(.roundedBorder)
                                        .frame(minWidth: 80, maxWidth: 110)
                                    Text("Start:")
                                        .font(AppTheme.Typography.rowSubtitle)
                                        .fixedSize(horizontal: true, vertical: false)
                                    TextField("0.0", value: $seg.startTime, format: .number.precision(.fractionLength(2)))
                                        .textFieldStyle(.roundedBorder)
                                        .frame(width: 66)
                                    Text("End:")
                                        .font(AppTheme.Typography.rowSubtitle)
                                        .fixedSize(horizontal: true, vertical: false)
                                    TextField("0.0", value: $seg.endTime, format: .number.precision(.fractionLength(2)))
                                        .textFieldStyle(.roundedBorder)
                                        .frame(width: 66)
                                    Text("(\(String(format: "%.2fs", seg.duration)))")
                                        .font(AppTheme.Typography.monoCaption)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                        .fixedSize(horizontal: true, vertical: false)
                                    Spacer(minLength: 0)
                                    Button(role: .destructive) {
                                        appState.audioToolboxStore.updateConfig(
                                            for: primaryURL,
                                            explicitType: .audioToolboxSegmentEdit,
                                            explicitTitle: "Remove Audio Segment",
                                            transactionGroupID: UUID()
                                        ) { $0.segments.removeAll { $0.id == seg.id } }
                                    } label: {
                                        Image(systemName: "trash")
                                    }
                                    .buttonStyle(.plain)
                                    .accessibilityLabel("Remove segment")
                                }

                                VStack(alignment: .leading, spacing: AppTheme.Spacing.xs) {
                                    HStack(spacing: 8) {
                                        TextField("Label", text: $seg.label)
                                            .textFieldStyle(.roundedBorder)
                                            .frame(minWidth: 100, maxWidth: 180)
                                        Text("(\(String(format: "%.2fs", seg.duration)))")
                                            .font(AppTheme.Typography.monoCaption)
                                            .foregroundStyle(.secondary)
                                            .lineLimit(1)
                                            .fixedSize(horizontal: true, vertical: false)
                                        Spacer(minLength: 0)
                                        Button(role: .destructive) {
                                            appState.audioToolboxStore.updateConfig(
                                                for: primaryURL,
                                                explicitType: .audioToolboxSegmentEdit,
                                                explicitTitle: "Remove Audio Segment",
                                                transactionGroupID: UUID()
                                            ) { $0.segments.removeAll { $0.id == seg.id } }
                                        } label: {
                                            Image(systemName: "trash")
                                        }
                                        .buttonStyle(.plain)
                                        .accessibilityLabel("Remove segment")
                                    }
                                    HStack(spacing: 8) {
                                        Text("Start:")
                                            .font(AppTheme.Typography.rowSubtitle)
                                            .fixedSize(horizontal: true, vertical: false)
                                        TextField("0.0", value: $seg.startTime, format: .number.precision(.fractionLength(2)))
                                            .textFieldStyle(.roundedBorder)
                                            .frame(width: 72)
                                        Text("End:")
                                            .font(AppTheme.Typography.rowSubtitle)
                                            .fixedSize(horizontal: true, vertical: false)
                                        TextField("0.0", value: $seg.endTime, format: .number.precision(.fractionLength(2)))
                                            .textFieldStyle(.roundedBorder)
                                            .frame(width: 72)
                                    }
                                }
                            }
                        }
                    }
                }
            }

            // Silence Detection & Removal
            AppCard(title: "Silence Detection & Trimming", icon: "waveform.slash") {
                VStack(alignment: .leading, spacing: AppTheme.Spacing.sm + 2) {
                    ViewThatFits(in: .horizontal) {
                        HStack {
                            Toggle("Auto-Remove Silence", isOn: configBinding.removeSilence)
                                .fixedSize(horizontal: true, vertical: false)
                            Spacer()
                            silenceScopeAndDetectControls
                        }

                        VStack(alignment: .leading, spacing: AppTheme.Spacing.xs) {
                            Toggle("Auto-Remove Silence", isOn: configBinding.removeSilence)
                            HStack(spacing: AppTheme.Spacing.sm) {
                                silenceScopeAndDetectControls
                                Spacer(minLength: 0)
                            }
                        }
                    }

                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 16) {
                            silenceThresholdSlider
                            silenceMinDurationSlider
                        }

                        VStack(alignment: .leading, spacing: AppTheme.Spacing.xs) {
                            silenceThresholdSlider
                            silenceMinDurationSlider
                        }
                    }

                    if !silenceIntervals.isEmpty {
                        AppInfoBanner(
                            style: .warning,
                            message: "Detected \(silenceIntervals.count) silence interval(s): " + silenceIntervals.prefix(4).map {
                                "\(String(format: "%.1f–%.1fs", $0.start, $0.end))"
                            }.joined(separator: ", ") + (silenceIntervals.count > 4 ? "…" : "")
                        )
                    }
                }
            }

            // Offline Transcript Export (.srt / .txt / .md)
            AppCard(
                title: String(localized: "Offline Transcript Export"),
                icon: "text.quote"
            ) {
                VStack(alignment: .leading, spacing: AppTheme.Spacing.sm) {
                    Text("Export speech from selected audio offline as SubRip (.srt), Plain Text (.txt), or Markdown (.md). Originals remain untouched.")
                        .font(AppTheme.Typography.rowSubtitle)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)

                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: AppTheme.Spacing.sm) {
                            transcriptFormatPicker
                            Spacer(minLength: 4)
                            exportTranscriptButton
                        }

                        VStack(alignment: .leading, spacing: AppTheme.Spacing.xs) {
                            transcriptFormatPicker
                            exportTranscriptButton
                        }
                    }
                }
            }
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("audio.transcript.card")
        }
    }

    private var transcriptFormatPicker: some View {
        AppSegmentedBar(
            "Transcript Format",
            selection: $transcriptExportFormat,
            accessibilityIdentifier: "audio.transcript.formatPicker"
        ) {
            ForEach(TranscriptionExportFormat.allCases) { fmt in
                Text(fmt.shortLabel.uppercased()).tag(fmt)
            }
        }
        .frame(maxWidth: 210)
    }

    private var exportTranscriptButton: some View {
        Button {
            exportSelectedAudioTranscript()
        } label: {
            Label(
                isTranscribingAudio ? String(localized: "Transcribing...") : String(localized: "Export Transcript..."),
                systemImage: "captions.bubble"
            )
            .lineLimit(1)
        }
        .buttonStyle(.borderedProminent)
        .controlSize(.small)
        .fixedSize(horizontal: true, vertical: false)
        .disabled(selectedFiles.isEmpty || isTranscribingAudio)
        .accessibilityIdentifier("audio.transcript.exportButton")
    }

    // MARK: - Merge Section

    @ViewBuilder
    private var mergeOrderSection: some View {
        AppCard(title: "Merge Order", icon: "list.number") {
            VStack(alignment: .leading, spacing: AppTheme.Spacing.sm) {
                Text("Tracks are resampled cleanly and concatenated in top-to-bottom order.")
                    .font(AppTheme.Typography.caption)
                    .foregroundStyle(.secondary)

                let files = selectedFiles
                if files.count < 2 {
                    AppInfoBanner(style: .warning, message: "Select at least 2 tracks above to merge.")
                } else {
                    ForEach(Array(files.enumerated()), id: \.element.id) { index, file in
                        HStack {
                            Text("\(index + 1).")
                                .font(AppTheme.Typography.monoCaption)
                                .foregroundStyle(.secondary)
                                .frame(width: 24)
                            Text(file.url.lastPathComponent)
                                .lineLimit(1)
                            Spacer()
                            Button { moveMergeItem(at: index, direction: -1) } label: {
                                Image(systemName: "arrow.up")
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.mini)
                            .disabled(index == 0)
                            .accessibilityLabel("Move track up")

                            Button { moveMergeItem(at: index, direction: 1) } label: {
                                Image(systemName: "arrow.down")
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.mini)
                            .disabled(index == files.count - 1)
                            .accessibilityLabel("Move track down")
                        }
                        .padding(.vertical, 2)
                    }

                    AppDivider()
                    HStack {
                        Text("Crossfade Overlap")
                            .font(AppTheme.Typography.rowTitle)
                            .frame(width: 130, alignment: .leading)
                        Slider(value: configBinding.mergeCrossfadeSeconds, in: 0.0...5.0, step: 0.25)
                            .accessibilityLabel("Merge crossfade overlap")
                            .accessibilityValue(config.mergeCrossfadeSeconds > 0.05 ? String(format: "%.2f seconds", config.mergeCrossfadeSeconds) : "Off")
                        Text(config.mergeCrossfadeSeconds > 0.05 ? String(format: "%.2fs (qsin)", config.mergeCrossfadeSeconds) : "Off (Gapless)")
                            .font(AppTheme.Typography.monoCaption)
                            .frame(width: 90, alignment: .trailing)
                    }
                }
            }
        }
    }

    // MARK: - Embedded Metadata Section

    @ViewBuilder
    private var embeddedMetadataSection: some View {
        if metadataManager.isLoading {
            AppLoadingStateView(message: "Reading audio tags...")
        } else if let doc = metadataManager.document, let caps = metadataManager.capabilities {
            VStack(alignment: .leading, spacing: AppTheme.Spacing.md) {
                if caps.canRemoveArtwork {
                    AppCard(title: "Cover Artwork", icon: "photo") {
                        ArtworkEditorView(
                            artwork: doc.artwork,
                            isWritable: caps.canWrite,
                            onArtworkChanged: { metadataManager.updateArtwork(data: $0) }
                        )
                    }
                }

                let editableFields = caps.fields.filter { $0.id != "artwork" && $0.valueType != .readOnlyTechnical }
                AppCard(title: "Audio Tags & Lyrics", icon: "tag") {
                    VStack(spacing: AppTheme.Spacing.xs + 2) {
                        ForEach(editableFields) { field in
                            MetadataFieldView(
                                descriptor: field,
                                value: doc.value(for: field.id),
                                onValueChanged: { metadataManager.updateField(id: field.id, value: $0) }
                            )
                        }
                    }
                }

                if let note = doc.technical["metadataNote"] {
                    AppInfoBanner(style: .info, message: note)
                }

                if let err = metadataManager.errorMessage {
                    AppInfoBanner(style: .error, message: err)
                } else if metadataManager.showSuccessToast {
                    AppInfoBanner(style: .success, message: "Tags saved without re-encoding audio")
                }

                ViewThatFits(in: .horizontal) {
                    HStack(spacing: AppTheme.Spacing.sm) {
                        Spacer()
                        metadataSaveActionButtons(canWrite: caps.canWrite)
                    }

                    VStack(alignment: .trailing, spacing: AppTheme.Spacing.xs) {
                        HStack(spacing: AppTheme.Spacing.sm) {
                            Spacer(minLength: 0)
                            metadataSaveActionButtons(canWrite: caps.canWrite)
                        }
                    }
                }
            }
        } else {
            AppInfoBanner(style: .info, message: "Select an audio track to edit embedded tags, lyrics, and cover art.")
        }
    }

    @ViewBuilder
    private func metadataSaveActionButtons(canWrite: Bool) -> some View {
        Button("Revert") { metadataManager.revert() }
            .fixedSize(horizontal: true, vertical: false)
            .disabled(!metadataManager.isDirty || metadataManager.isSaving)
        Button("Save In-Place") {
            showingSaveInPlaceConfirmation = true
        }
        .buttonStyle(.bordered)
        .fixedSize(horizontal: true, vertical: false)
        .disabled(!metadataManager.isDirty || metadataManager.isSaving || !canWrite)
        .help("Overwrite tags in the original audio file (supports Undo)")
        .confirmationDialog(
            "Overwrite Original File?",
            isPresented: $showingSaveInPlaceConfirmation,
            titleVisibility: .visible
        ) {
            Button("Overwrite Original", role: .destructive) {
                Task { _ = await metadataManager.saveInPlace(context: .audioToolbox) }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This updates audio tags directly inside the original file on disk (Undo is supported). Choose \"Save Copy...\" to keep the original untouched.")
        }
        Button("Save Copy...") {
            presentAudioMetadataSaveCopyPanel()
        }
        .buttonStyle(.borderedProminent)
        .fixedSize(horizontal: true, vertical: false)
        .disabled(!metadataManager.isDirty || metadataManager.isSaving || !canWrite)
        .help("Save updated tags to a new audio file copy without modifying the original")
    }

    private func presentAudioMetadataSaveCopyPanel() {
        guard let suggestedURL = metadataManager.suggestedSaveCopyURL() else { return }
        let panel = NSSavePanel()
        panel.canCreateDirectories = true
        panel.directoryURL = suggestedURL.deletingLastPathComponent()
        panel.nameFieldStringValue = suggestedURL.lastPathComponent
        panel.prompt = "Save Tagged Audio Copy"
        if panel.runModal() == .OK, let targetURL = panel.url {
            Task {
                _ = await metadataManager.saveCopy(to: targetURL, context: .audioToolbox)
            }
        }
    }

    // MARK: - Bottom Action Bar

    @ViewBuilder
    private var bottomActionBar: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: AppTheme.Spacing.md) {
                bottomStatusOrProgressContent
                Spacer(minLength: AppTheme.Spacing.sm)
                bottomTrailingActionButtons
            }

            VStack(alignment: .leading, spacing: AppTheme.Spacing.xs) {
                bottomStatusOrProgressContent
                HStack(spacing: AppTheme.Spacing.md) {
                    Spacer(minLength: 0)
                    bottomTrailingActionButtons
                }
            }
        }
        .popover(isPresented: $showSavePresetPopover) {
            saveAudioPresetPopoverContent
        }
    }

    @ViewBuilder
    private var saveAudioPresetPopoverContent: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Save Audio Toolbox Preset")
                .font(AppTheme.Typography.sectionHeader)
            TextField("Preset Name", text: $presetName)
                .textFieldStyle(.roundedBorder)
            TextField("Description (optional)", text: $presetDescription)
                .textFieldStyle(.roundedBorder)
            HStack {
                Spacer()
                Button("Cancel") { showSavePresetPopover = false }
                Button("Save") {
                    var cfg = config
                    syncOperationAndTrim(into: &cfg)
                    appState.saveAudioToolboxPreset(
                        name: presetName,
                        description: presetDescription.isEmpty ? nil : presetDescription,
                        targetFormat: targetFormat,
                        config: cfg,
                        preserveMetadata: preserveMetadata
                    )
                    showSavePresetPopover = false
                    statusBannerIsWarning = false
                    statusBanner = "Saved preset '\(presetName)'"
                }
                .buttonStyle(.borderedProminent)
                .disabled(presetName.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(AppTheme.Spacing.cardInnerPadding)
        .frame(width: 280)
    }

    @ViewBuilder
    private var bottomStatusOrProgressContent: some View {
        if isReducingToTargetSize || isTranscribingAudio {
            HStack(spacing: AppTheme.Spacing.xs) {
                ProgressView().controlSize(.small)
                Text(isTranscribingAudio ? String(localized: "Transcribing audio offline...") : String(localized: "Reducing audio size..."))
                    .font(AppTheme.Typography.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        } else if let statusBanner {
            HStack(spacing: AppTheme.Spacing.xs) {
                Label(
                    statusBanner,
                    systemImage: statusBannerIsWarning ? "exclamationmark.triangle.fill" : "checkmark.circle.fill"
                )
                .font(AppTheme.Typography.caption)
                .foregroundStyle(statusBannerIsWarning ? AppTheme.Colors.warning : AppTheme.Colors.success)
                .lineLimit(1)
                .truncationMode(.tail)

                if let outURL = lastOutputURL, FileManager.default.fileExists(atPath: outURL.path) {
                    Button("Reveal") {
                        PostOutputActionHelper.revealInFinder(outURL)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
                    .fixedSize(horizontal: true, vertical: false)

                    Menu {
                        PostOutputQuickActionsMenuItems(url: outURL, appState: appState, includeCopyPath: true)
                    } label: {
                        Image(systemName: "ellipsis.circle")
                            .font(AppTheme.Typography.caption)
                    }
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.hidden)
                    .fixedSize(horizontal: true, vertical: false)
                    .help("More output actions (Copy file, Copy path, Shareable ZIP, Re-open)")
                    .accessibilityLabel("More output actions")
                    .accessibilityIdentifier("audio.postOutputMenu")
                }
            }
        } else if appState.isConverting {
            HStack(spacing: AppTheme.Spacing.xs) {
                ProgressView().controlSize(.small)
                Text("Processing in Jobs Center...")
                    .font(AppTheme.Typography.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        } else {
            EmptyView()
        }
    }

    @ViewBuilder
    private var bottomTrailingActionButtons: some View {
        Button("Save Preset...") {
            presetName = "Audio \(targetFormat.displayName)"
            presetDescription = ""
            showSavePresetPopover = true
        }
        .fixedSize(horizontal: true, vertical: false)

        if selectedSection != .metadata {
            Button(action: runAction) {
                Text(primaryButtonTitle)
                    .fontWeight(.semibold)
                    .lineLimit(1)
            }
            .buttonStyle(.borderedProminent)
            .fixedSize(horizontal: true, vertical: false)
            .disabled(!canRunPrimaryAction)
        }
    }

    @ViewBuilder
    private var silenceScopeAndDetectControls: some View {
        let scopePicker = SettingsPopUpPicker(
            selection: configBinding.silenceTrimScope,
            options: AudioSilenceTrimScope.allCases.map {
                SettingsPopUpOption(value: $0, title: String(localized: String.LocalizationValue($0.rawValue)))
            },
            width: AppTheme.Layout.settingsPickerWidth,
            accessibilityLabel: String(localized: "Scope")
        )

        ViewThatFits(in: .horizontal) {
            HStack(spacing: AppTheme.Spacing.sm) {
                scopePicker
                if let url = primaryURL {
                    detectSilenceButton(for: url)
                }
            }

            VStack(alignment: .leading, spacing: AppTheme.Spacing.xs) {
                scopePicker
                if let url = primaryURL {
                    detectSilenceButton(for: url)
                }
            }
        }
    }

    @ViewBuilder
    private func detectSilenceButton(for url: URL) -> some View {
        Button {
            runSilenceDetection(url: url)
        } label: {
            if isDetectingSilence {
                ProgressView().controlSize(.small)
            } else {
                Label("Detect Silence", systemImage: "ear.badge.waveform")
                    .lineLimit(1)
            }
        }
        .controlSize(.small)
        .fixedSize(horizontal: true, vertical: false)
        .disabled(isDetectingSilence)
    }

    @ViewBuilder
    private var silenceThresholdSlider: some View {
        HStack {
            Text("Threshold:")
                .font(AppTheme.Typography.rowSubtitle)
                .fixedSize(horizontal: true, vertical: false)
            Slider(value: configBinding.silenceThresholdDB, in: -70...(-15), step: 1)
                .accessibilityLabel("Silence threshold")
                .accessibilityValue("\(Int(config.silenceThresholdDB)) decibels")
            Text("\(Int(config.silenceThresholdDB)) dB")
                .font(AppTheme.Typography.monoCaption)
                .frame(width: 52, alignment: .trailing)
        }
    }

    @ViewBuilder
    private var silenceMinDurationSlider: some View {
        HStack {
            Text("Min Duration:")
                .font(AppTheme.Typography.rowSubtitle)
                .fixedSize(horizontal: true, vertical: false)
            Slider(value: configBinding.silenceMinDurationSeconds, in: 0.1...5.0, step: 0.1)
                .accessibilityLabel("Minimum silence duration")
                .accessibilityValue(String(format: "%.1f seconds", config.silenceMinDurationSeconds))
            Text(String(format: "%.1fs", config.silenceMinDurationSeconds))
                .font(AppTheme.Typography.monoCaption)
                .frame(width: 44, alignment: .trailing)
        }
    }

    private var primaryButtonTitle: String {
        switch selectedSection {
        case .merge:
            return selectedFiles.count == 1
                ? String(localized: "Merge 1 Track")
                : String(localized: "Merge \(selectedFiles.count) Tracks")
        case .trim:
            if !config.segments.isEmpty {
                return config.segments.count == 1
                    ? String(localized: "Extract 1 Segment")
                    : String(localized: "Extract \(config.segments.count) Segments")
            }
            return config.removeSilence ? String(localized: "Trim & Clean Audio") : String(localized: "Export Trimmed Audio")
        default:
            return selectedFiles.count > 1
                ? String(localized: "Batch Process (\(selectedFiles.count))")
                : String(localized: "Process Audio")
        }
    }

    private var canRunPrimaryAction: Bool {
        guard !selectedFiles.isEmpty && currentValidation.isValid else { return false }
        if selectedSection == .merge { return selectedFiles.count >= 2 }
        return true
    }

    // MARK: - Actions & Sync

    private func runAction() {
        var effective = config
        syncOperationAndTrim(into: &effective)
        let enqueued = appState.executeAudioToolbox(
            inputs: selectedFiles.map(\.url),
            outputFormat: targetFormat,
            config: effective,
            preserveMetadata: preserveMetadata
        )
        if enqueued {
            statusBannerIsWarning = false
            statusBanner = "Queued \(selectedFiles.count) job(s) in Jobs Center"
        }
    }

    private func reduceSelectedAudioToTargetSize(targetBytes: Int64) {
        guard !isReducingToTargetSize, targetBytes > 0, !selectedFiles.isEmpty else { return }

        let interactive = appState.resolveInteractiveOutputDirectoryIfNeeded()
        if interactive.cancelled { return }

        var resolvedTargets: [(file: DroppedFile, outputDir: URL)] = []
        for file in selectedFiles {
            let dir = interactive.directory ?? OutputManager.resolveOutputDirectory(
                for: file.url,
                preference: appState.outputLocation,
                customDirectory: appState.customOutputDirectory
            )
            if OutputManager.isOutputDirectoryValid(dir) {
                resolvedTargets.append((file, dir))
            }
        }

        guard !resolvedTargets.isEmpty else {
            appState.showError(message: String(localized: "The destination folder is inaccessible or unwritable."))
            return
        }

        let snapshotTargets = resolvedTargets
        let totalCount = snapshotTargets.count
        let preferredLossyFormat: FileFormat? = TargetSizeCompressionCoordinator.lossyAudioCompressionFormats.contains(targetFormat)
            ? targetFormat
            : nil
        let targetLabel = ByteCountFormatter.string(fromByteCount: targetBytes, countStyle: .file)
        let resolveAppState: @MainActor @Sendable () -> AppState? = { [weak appState] in appState }

        isReducingToTargetSize = true
        statusBanner = nil
        statusBannerIsWarning = false
        lastOutputURL = nil

        Task {
            var results: [TargetSizeCompressionResult] = []
            var firstError: Error?

            for (index, item) in snapshotTargets.enumerated() {
                if Task.isCancelled { break }
                do {
                    let result = try await TargetSizeCompressionCoordinator.compress(
                        inputURL: item.file.url,
                        targetBytes: targetBytes,
                        outputDirectory: item.outputDir,
                        preferredOutputFormat: preferredLossyFormat
                    ) { progress in
                        let itemIndex = index
                        let statusMessage = progress.statusMessage
                        Task { @MainActor in
                            guard let appState = resolveAppState() else { return }
                            appState.dropFeedbackText = "(\(itemIndex + 1)/\(totalCount)) \(statusMessage)"
                        }
                    }
                    results.append(result)
                    if let appState = resolveAppState(), AppSettings.shared.saveConversionHistory {
                        appState.historyManager.addEntry(
                            ConversionHistoryItem(
                                inputFilename: item.file.url.lastPathComponent,
                                inputFormatName: item.file.detectedFormat?.displayName ?? "Audio",
                                outputFilename: result.outputURL.lastPathComponent,
                                outputFormatName: result.outputFormat.displayName,
                                status: .completed,
                                inputSizeBytes: result.originalBytes,
                                outputSizeBytes: result.finalBytes,
                                presetName: "Audio Target Size (≤ \(targetLabel))",
                                outputURLPath: result.outputURL.path,
                                inputURLPath: item.file.url.path,
                                source: .manual
                            )
                        )
                    }
                } catch {
                    if firstError == nil { firstError = error }
                    break
                }
            }

            isReducingToTargetSize = false
            if let firstError {
                resolveAppState()?.showError(message: firstError.localizedDescription)
            } else if let first = results.first {
                lastOutputURL = first.outputURL
                let feedback = TargetSizeCompressionCoordinator.formatReductionFeedback(
                    for: results,
                    targetLabel: targetLabel
                )
                statusBanner = feedback.message
                statusBannerIsWarning = feedback.isWarning
                resolveAppState()?.dropFeedbackText = feedback.message
            }
        }
    }

    private func exportSelectedAudioTranscript() {
        guard !isTranscribingAudio, !selectedFiles.isEmpty else { return }

        let interactive = appState.resolveInteractiveOutputDirectoryIfNeeded()
        if interactive.cancelled { return }

        var resolvedTargets: [(file: DroppedFile, outputDir: URL)] = []
        for file in selectedFiles {
            let dir = interactive.directory ?? OutputManager.resolveOutputDirectory(
                for: file.url,
                preference: appState.outputLocation,
                customDirectory: appState.customOutputDirectory
            )
            if OutputManager.isOutputDirectoryValid(dir) {
                resolvedTargets.append((file, dir))
            }
        }

        guard !resolvedTargets.isEmpty else {
            appState.showError(message: String(localized: "The destination folder is inaccessible or unwritable."))
            return
        }

        let snapshotTargets = resolvedTargets
        let exportFmt = transcriptExportFormat
        let localeID = Locale.current.identifier
        let resolveAppState: @MainActor @Sendable () -> AppState? = { [weak appState] in appState }

        isTranscribingAudio = true
        statusBanner = nil
        statusBannerIsWarning = false
        lastOutputURL = nil

        Task {
            var outputs: [TranscriptionResult] = []
            var firstError: Error?

            for (index, item) in snapshotTargets.enumerated() {
                if Task.isCancelled { break }
                do {
                    let result = try await OfflineSpeechTranscriptionEngine.shared.transcribe(
                        inputURL: item.file.url,
                        to: exportFmt,
                        outputDirectory: item.outputDir,
                        localeIdentifier: localeID,
                        existingFileHandling: .createUnique
                    ) { progress in
                        let idx = index
                        let msg = progress.statusMessage
                        Task { @MainActor in
                            resolveAppState()?.dropFeedbackText = "(\(idx + 1)/\(snapshotTargets.count)) \(msg)"
                        }
                    }
                    outputs.append(result)

                    if let appState = resolveAppState(), AppSettings.shared.saveConversionHistory {
                        let outSize = (try? FileManager.default.attributesOfItem(atPath: result.outputURL.path)[.size] as? Int64)
                        appState.historyManager.addEntry(
                            ConversionHistoryItem(
                                inputFilename: item.file.url.lastPathComponent,
                                inputFormatName: item.file.detectedFormat?.displayName ?? "Audio",
                                outputFilename: result.outputURL.lastPathComponent,
                                outputFormatName: exportFmt.fileFormat.displayName,
                                status: .completed,
                                inputSizeBytes: item.file.fileSize,
                                outputSizeBytes: outSize,
                                presetName: "Offline Speech-to-Text (\(exportFmt.shortLabel))",
                                outputURLPath: result.outputURL.path,
                                inputURLPath: item.file.url.path,
                                duration: result.durationSeconds,
                                source: .manual
                            )
                        )
                    }
                } catch {
                    if firstError == nil { firstError = error }
                    break
                }
            }

            isTranscribingAudio = false
            if let firstError {
                resolveAppState()?.showError(message: firstError.localizedDescription)
            } else if let first = outputs.first {
                lastOutputURL = first.outputURL
                let bannerText = outputs.count == 1
                    ? String(localized: "Saved transcript \"\(first.outputURL.lastPathComponent)\"")
                    : String(localized: "Exported \(outputs.count) transcript files (\(exportFmt.shortLabel))")
                statusBanner = bannerText
                resolveAppState()?.dropFeedbackText = bannerText
            }
        }
    }

    private func handleDroppedProviders(_ providers: [NSItemProvider]) -> Bool {
        guard !providers.isEmpty else { return false }
        Task {
            var urls: [URL] = []
            for provider in providers {
                if let item = try? await provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) {
                    if let url = item as? URL {
                        urls.append(url)
                    } else if let data = item as? Data, let url = URL(dataRepresentation: data, relativeTo: nil) {
                        urls.append(url)
                    }
                }
            }
            if !urls.isEmpty {
                await MainActor.run {
                    appState.addFiles(urls: urls)
                }
            }
        }
        return true
    }

    private func syncOperationAndTrim(into cfg: inout AudioToolboxConfig) {
        switch selectedSection {
        case .merge:
            cfg.operation = .merge
        case .trim:
            if !cfg.segments.isEmpty {
                cfg.operation = .extractSegments
            } else if cfg.removeSilence {
                cfg.operation = .removeSilence
            } else {
                cfg.operation = .trim
            }
            let totalDur = primaryInfo?.duration ?? 0
            cfg.trimStartSeconds = trimStart > 0.01 ? trimStart : nil
            cfg.trimEndSeconds = (trimEnd > 0.01 && (totalDur == 0 || trimEnd < totalDur - 0.02)) ? trimEnd : nil
        default:
            cfg.operation = cfg.removeSilence ? .removeSilence : .convert
            let totalDur = primaryInfo?.duration ?? 0
            cfg.trimStartSeconds = trimStart > 0.01 ? trimStart : nil
            cfg.trimEndSeconds = (trimEnd > 0.01 && (totalDur == 0 || trimEnd < totalDur - 0.02)) ? trimEnd : nil
        }
    }

    private func ensureVisibleSectionSelected() {
        let visible = visibleSections
        if !visible.contains(appState.audioToolboxStore.selectedSection), let first = visible.first {
            appState.audioToolboxStore.selectedSection = first
        }
    }

    private func syncCandidateSelection() {
        let validIDs = Set(candidateFiles.map(\.id))
        var updatedSelected = appState.audioToolboxStore.selectedFileIds.intersection(validIDs)
        if updatedSelected.isEmpty, let first = candidateFiles.first {
            updatedSelected.insert(first.id)
        }
        appState.audioToolboxStore.selectedFileIds = updatedSelected

        var updatedMerge = appState.audioToolboxStore.orderedMergeIDs.filter { validIDs.contains($0) }
        for f in candidateFiles where !updatedMerge.contains(f.id) {
            updatedMerge.append(f.id)
        }
        appState.audioToolboxStore.orderedMergeIDs = updatedMerge
        loadPrimaryDetails()
    }

    private func loadPrimaryDetails() {
        primaryDetailsTask?.cancel()

        guard let url = primaryURL, selectedSection != .spotifyCompatibility else {
            primaryInfo = nil
            waveform = nil
            isLoadingWaveform = false
            return
        }

        let needsWaveform = (selectedSection == .trim)
        isLoadingWaveform = needsWaveform
        waveformError = nil
        if !needsWaveform {
            waveform = nil
        }
        silenceIntervals = []

        let activeURL = url
        let section = selectedSection
        primaryDetailsTask = Task {
            do {
                let provider = BundledFFmpegProvider(fallbackToSystem: BundledBinarySecurityPolicy.allowsSystemFallback)
                let info = try await provider.probe(url: activeURL)
                if Task.isCancelled { return }

                let wf: AudioWaveformData?
                if needsWaveform {
                    wf = try await AudioAnalysisService.shared.extractWaveform(url: activeURL, bins: 180)
                } else {
                    wf = nil
                }
                if Task.isCancelled { return }

                await MainActor.run {
                    if self.primaryURL == activeURL {
                        self.primaryInfo = info
                        if let wf {
                            self.waveform = wf
                        }
                        let dur = info.duration > 0 ? info.duration : (wf?.duration ?? 0)
                        self.appState.audioToolboxStore.hydrateTrimBoundsIfNeeded(for: activeURL, duration: dur)
                        self.isLoadingWaveform = false
                    }
                }
                if section == .metadata && !Task.isCancelled {
                    await metadataManager.load(url: activeURL)
                }
            } catch is CancellationError {
                return
            } catch {
                await MainActor.run {
                    if self.primaryURL == activeURL {
                        if needsWaveform {
                            self.waveformError = error.localizedDescription
                        }
                        self.isLoadingWaveform = false
                    }
                }
            }
        }
    }

    private func runSilenceDetection(url: URL) {
        isDetectingSilence = true
        let thresh = config.silenceThresholdDB
        let minDur = config.silenceMinDurationSeconds
        Task {
            do {
                let detected = try await AudioAnalysisService.shared.detectSilence(
                    url: url,
                    noiseThresholdDB: thresh,
                    minDuration: minDur
                )
                await MainActor.run {
                    self.silenceIntervals = detected
                    self.isDetectingSilence = false
                }
            } catch {
                await MainActor.run {
                    self.waveformError = error.localizedDescription
                    self.isDetectingSilence = false
                }
            }
        }
    }

    private func moveMergeItem(at selectedIdx: Int, direction: Int) {
        let currentSelected = selectedFiles
        let destSelected = selectedIdx + direction
        guard destSelected >= 0 && destSelected < currentSelected.count else { return }
        let idA = currentSelected[selectedIdx].id
        let idB = currentSelected[destSelected].id
        if let idxA = appState.audioToolboxStore.orderedMergeIDs.firstIndex(of: idA),
           let idxB = appState.audioToolboxStore.orderedMergeIDs.firstIndex(of: idB) {
            appState.audioToolboxStore.orderedMergeIDs.swapAt(idxA, idxB)
        }
    }

    private func openFilePicker() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        if panel.runModal() == .OK {
            appState.addFiles(urls: panel.urls)
        }
    }
}
