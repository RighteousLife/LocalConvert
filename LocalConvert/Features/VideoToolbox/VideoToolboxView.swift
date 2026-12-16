import SwiftUI
import AppKit
import UniformTypeIdentifiers

// MARK: - Video Toolbox Studio View

struct VideoToolboxView: View {
    private enum DetailWidthTier: Equatable {
        case compact
        case medium
        case wide

        static func forWidth(_ width: CGFloat) -> DetailWidthTier {
            if width >= 560 { return .wide }
            if width >= 520 { return .medium }
            return .compact
        }

        var representativeWidth: CGFloat {
            switch self {
            case .compact: return 460
            case .medium: return 540
            case .wide: return 640
            }
        }
    }

    @EnvironmentObject private var appState: AppState
    @FilteredAppStorage("settings.hiddenSidebarSubCategoriesJSON", store: AppStoragePaths.userDefaults)
    private var hiddenSubCategoriesJSON: String = "{}"

    @State private var detailWidthTier: DetailWidthTier = .wide
    @State private var isDropTargeted: Bool = false

    private var detailWidth: CGFloat {
        detailWidthTier.representativeWidth
    }

    private var hasLoadedVideo: Bool {
        store.primaryVideoURL != nil || (store.selectedSection == .merge && !store.mergeClipURLs.isEmpty)
    }

    private var visibleSections: [VideoToolboxSection] {
        let hidden = SidebarConfiguration.decodeHiddenSubCategoryIDs(from: hiddenSubCategoriesJSON)
        let visibleIDs = Set(SidebarConfiguration.visibleSubCategoryIDs(for: .videoToolbox, hiddenMap: hidden))
        let filtered = VideoToolboxSection.allCases.filter { visibleIDs.contains($0.rawValue) }
        return filtered.isEmpty ? [VideoToolboxSection.allCases[0]] : filtered
    }

    private var store: VideoToolboxStore {
        appState.videoToolboxStore
    }

    private var selectedSectionBinding: Binding<VideoToolboxSection> {
        Binding(
            get: { appState.videoToolboxStore.selectedSection },
            set: { appState.videoToolboxStore.selectedSection = $0 }
        )
    }

    private var queuedVideoFiles: [DroppedFile] {
        appState.droppedFiles.filter { $0.detectedFormat?.category == .video }
    }

    private var effectiveOutputDirectory: URL {
        if let custom = store.customOutputDirectory {
            return custom
        }
        if let primary = store.primaryVideoURL {
            return primary.deletingLastPathComponent()
        }
        if let firstMerge = store.mergeClipURLs.first {
            return firstMerge.deletingLastPathComponent()
        }
        return appState.customOutputDirectory ?? FileManager.default.urls(for: .desktopDirectory, in: .userDomainMask).first ?? FileManager.default.temporaryDirectory
    }

    private var metadataLine: String? {
        guard let info = store.primaryMediaInfo else {
            return store.primaryVideoURL?.lastPathComponent
        }
        let durationStr = String(format: "%.1fs", info.duration)
        if let v = info.primaryVideoStream, let w = v.width, let h = v.height {
            return "\(w)×\(h) · \(v.codecName.uppercased()) · \(durationStr)"
        }
        return "\(info.formatName.uppercased()) · \(durationStr)"
    }

    var body: some View {
        HSplitView {
            List(visibleSections, selection: selectedSectionBinding) { section in
                AppToolboxSidebarRow(
                    LocalizedStringKey(section.rawValue),
                    systemImage: section.iconName,
                    isSelected: store.selectedSection == section
                )
                .accessibilityIdentifier(section.accessibilityIdentifier)
                .tag(section)
            }
            .listStyle(.sidebar)
            .frame(minWidth: AppTheme.Layout.toolboxSidebarMin, maxWidth: AppTheme.Layout.toolboxSidebarMax)
            .appSecondarySidebarSurface()

            VStack(spacing: 0) {
                if !hasLoadedVideo {
                    emptyVideoWorkspaceView
                } else {
                    AppToolboxHeader(
                        title: LocalizedStringKey(store.selectedSection.rawValue),
                        subtitle: LocalizedStringKey(store.selectedSection.summary),
                        metadataText: metadataLine
                    ) {
                        headerActions
                    }
                    .frame(maxWidth: AppTheme.Layout.readableDetailMaxWidth, alignment: .leading)
                    .frame(maxWidth: .infinity, alignment: .center)

                    AppDivider()

                    videoSourceBar

                    AppDivider()

                    ScrollView {
                        VStack(alignment: .leading, spacing: AppTheme.Spacing.md) {
                            if let err = store.errorMessage {
                                AppInfoBanner(
                                    style: .error,
                                    message: err,
                                    onDismiss: { store.errorMessage = nil }
                                )
                            }

                            if store.isRunning {
                                progressBanner
                            }

                            if let result = store.lastResult {
                                resultBanner(result)
                            }

                            activeSectionContent
                        }
                        .padding(AppTheme.Spacing.lg)
                        .frame(minWidth: 0, maxWidth: AppTheme.Layout.readableDetailMaxWidth, alignment: .leading)
                        .frame(maxWidth: .infinity, alignment: .center)
                    }
                }
            }
            .frame(minWidth: 0, maxWidth: .infinity, maxHeight: .infinity)
            .appWorkspaceSurface()
            .onGeometryChange(for: DetailWidthTier.self) { DetailWidthTier.forWidth($0.size.width) } action: { tier in
                if detailWidthTier != tier {
                    detailWidthTier = tier
                }
            }
        }
        .navigationTitle(String(localized: "Video Toolbox"))
        .onDrop(of: [.fileURL], isTargeted: $isDropTargeted) { providers in
            handleDroppedProviders(providers)
        }
        .onAppear {
            ensureVisibleSectionSelected()
            syncFromQueueIfNeeded()
        }
        .onChange(of: hiddenSubCategoriesJSON) { _, _ in
            ensureVisibleSectionSelected()
        }
        .onChange(of: queuedVideoFiles.map(\.url)) { _, _ in
            syncFromQueueIfNeeded()
        }
        .task(id: store.primaryVideoURL) {
            await probePrimaryVideo()
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("videoToolbox.root")
    }

    @ViewBuilder
    private var emptyVideoWorkspaceView: some View {
        AppEmptyWorkspaceView(
            icon: "film.stack",
            title: "No Video Loaded",
            subtitle: "Drop MP4, MOV, MKV, WebM, or GIF files anywhere, or choose a video to use Video Toolbox.",
            dropHint: "Original files are never overwritten.",
            isDropTargeted: isDropTargeted,
            primaryButtonTitle: "Choose Video...",
            primaryButtonIcon: "plus.rectangle.on.folder",
            primaryButtonAccessibilityIdentifier: "videoToolbox.chooseVideo",
            onPrimaryAction: chooseVideoFiles
        ) {
            if !queuedVideoFiles.isEmpty {
                Button {
                    syncFromQueueIfNeeded()
                } label: {
                    Label("Load From Queue", systemImage: "tray.and.arrow.down")
                }
                .buttonStyle(.bordered)
                .controlSize(.regular)
                .accessibilityIdentifier("videoToolbox.loadFromQueue")
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("videoToolbox.emptyState")
    }

    @ViewBuilder
    private var headerActions: some View {
        HStack(spacing: AppTheme.Spacing.xs) {
            Button {
                chooseVideoFiles()
            } label: {
                Label("Choose Video...", systemImage: "plus.rectangle.on.folder")
                    .lineLimit(1)
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .fixedSize(horizontal: true, vertical: false)
            .accessibilityIdentifier("videoToolbox.chooseVideo")
        }
    }

    @ViewBuilder
    private var videoSourceBar: some View {
        let useSingleRow = detailWidth >= 560
        let containerLayout = useSingleRow
            ? AnyLayout(HStackLayout(alignment: .center, spacing: AppTheme.Spacing.sm))
            : AnyLayout(VStackLayout(alignment: .leading, spacing: AppTheme.Spacing.xs))

        containerLayout {
            HStack(spacing: AppTheme.Spacing.xs) {
                Image(systemName: store.primaryVideoURL == nil ? "film" : "checkmark.circle.fill")
                    .foregroundStyle(store.primaryVideoURL == nil ? Color.secondary : AppTheme.Colors.success)

                if let primary = store.primaryVideoURL {
                    Text(primary.lastPathComponent)
                        .font(AppTheme.Typography.rowTitleMedium)
                        .lineLimit(1)
                        .truncationMode(.middle)
                } else {
                    Text("Drop a video or click Choose Video... (non-destructive Save Copy output)")
                        .font(AppTheme.Typography.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
                Spacer(minLength: 0)
            }

            HStack(spacing: AppTheme.Spacing.xs) {
                if !queuedVideoFiles.isEmpty {
                    Menu {
                        ForEach(queuedVideoFiles) { queued in
                            Button(queued.fileName) {
                                store.setPrimaryVideo(queued.url)
                            }
                        }
                    } label: {
                        Label("From Queue", systemImage: "tray.and.arrow.down")
                            .lineLimit(1)
                    }
                    .controlSize(.small)
                    .fixedSize(horizontal: true, vertical: false)
                }

                Button {
                    chooseOutputFolder()
                } label: {
                    Label(
                        store.customOutputDirectory?.lastPathComponent ?? String(localized: "Same Folder"),
                        systemImage: "folder"
                    )
                    .lineLimit(1)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .fixedSize(horizontal: true, vertical: false)
                .help("Choose output folder (originals are never overwritten)")
                .accessibilityIdentifier("videoToolbox.outputFolder")
            }
        }
        .frame(maxWidth: AppTheme.Layout.readableDetailMaxWidth, alignment: .leading)
        .padding(.horizontal, AppTheme.Spacing.lg)
        .padding(.vertical, AppTheme.Spacing.sm)
        .frame(maxWidth: .infinity, alignment: .center)
        .background(AppTheme.Colors.subtleSurface)
    }

    @ViewBuilder
    private var progressBanner: some View {
        AppCard {
            VStack(alignment: .leading, spacing: AppTheme.Spacing.xs) {
                HStack(spacing: AppTheme.Spacing.sm) {
                    ProgressView(value: store.progressFraction, total: 1.0)
                        .progressViewStyle(.linear)

                    Button("Cancel", role: .cancel) {
                        store.cancelActiveOperation()
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .fixedSize(horizontal: true, vertical: false)
                    .accessibilityIdentifier("videoToolbox.cancelOperation")
                }

                Text(store.progressMessage)
                    .font(AppTheme.Typography.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder
    private func resultBanner(_ result: VideoToolboxOperationResult) -> some View {
        let sizeText = ByteCountFormatter.string(fromByteCount: result.outputBytes, countStyle: .file)
        AppCard {
            VStack(alignment: .leading, spacing: AppTheme.Spacing.xs) {
                HStack(spacing: AppTheme.Spacing.xs) {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(AppTheme.Colors.success)
                    Text("\(result.summary) (\(sizeText))")
                        .font(AppTheme.Typography.rowTitleMedium)
                        .lineLimit(2)
                    Spacer(minLength: 0)
                }

                HStack(spacing: AppTheme.Spacing.sm) {
                    Button {
                        NSWorkspace.shared.activateFileViewerSelecting([result.primaryOutputURL] + result.additionalOutputURLs)
                    } label: {
                        Label("Reveal in Finder", systemImage: "folder")
                            .lineLimit(1)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .fixedSize(horizontal: true, vertical: false)
                    .accessibilityIdentifier("videoToolbox.revealResult")

                    Button {
                        NSWorkspace.shared.open(result.primaryOutputURL)
                    } label: {
                        Label("Open", systemImage: "arrow.up.forward.app")
                            .lineLimit(1)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .fixedSize(horizontal: true, vertical: false)
                }
            }
        }
    }

    @ViewBuilder
    private var activeSectionContent: some View {
        switch store.selectedSection {
        case .compress:
            VideoCompressSectionView(
                store: store,
                outputDirectory: effectiveOutputDirectory,
                detailWidth: detailWidth
            )
        case .trim:
            VideoTrimSectionView(
                store: store,
                outputDirectory: effectiveOutputDirectory,
                detailWidth: detailWidth
            )
        case .merge:
            VideoMergeSectionView(
                store: store,
                outputDirectory: effectiveOutputDirectory,
                detailWidth: detailWidth,
                onAddClips: chooseVideoFiles
            )
        case .gifWebP:
            VideoGIFWebPSectionView(
                store: store,
                outputDirectory: effectiveOutputDirectory,
                detailWidth: detailWidth
            )
        case .audioTrack:
            VideoAudioTrackSectionView(
                store: store,
                outputDirectory: effectiveOutputDirectory,
                detailWidth: detailWidth
            )
        case .frameCapture:
            VideoFrameCaptureSectionView(
                store: store,
                outputDirectory: effectiveOutputDirectory,
                detailWidth: detailWidth
            )
        case .subtitles:
            VideoSubtitlesSectionView(
                store: store,
                outputDirectory: effectiveOutputDirectory,
                detailWidth: detailWidth
            )
        case .jumpCut:
            VideoJumpCutSectionView(
                store: store,
                outputDirectory: effectiveOutputDirectory,
                detailWidth: detailWidth
            )
        case .autoReframe:
            VideoAutoReframeSectionView(
                store: store,
                outputDirectory: effectiveOutputDirectory,
                detailWidth: detailWidth
            )
        case .split:
            VideoSplitSectionView(
                store: store,
                outputDirectory: effectiveOutputDirectory,
                detailWidth: detailWidth
            )
        case .speed:
            VideoSpeedSectionView(
                store: store,
                outputDirectory: effectiveOutputDirectory,
                detailWidth: detailWidth
            )
        }
    }

    // MARK: - Helpers

    private func ensureVisibleSectionSelected() {
        let visible = visibleSections
        if !visible.contains(store.selectedSection), let first = visible.first {
            store.selectedSection = first
        }
    }

    private func syncFromQueueIfNeeded() {
        if store.primaryVideoURL == nil, let first = queuedVideoFiles.first {
            store.setPrimaryVideo(first.url)
        }
        for queued in queuedVideoFiles where !store.mergeClipURLs.contains(queued.url) {
            store.mergeClipURLs.append(queued.url)
        }
    }

    private func probePrimaryVideo() async {
        guard let url = store.primaryVideoURL else {
            store.primaryMediaInfo = nil
            return
        }
        guard let tools = try? await VideoToolboxEngine.resolveTools(),
              let info = try? await MediaProbe.probe(url: url, ffprobePath: tools.ffprobe) else {
            return
        }
        if store.primaryVideoURL == url {
            store.primaryMediaInfo = info
        }
    }

    private func chooseVideoFiles() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = (store.selectedSection == .merge)
        panel.allowedContentTypes = [.movie, .video, .mpeg4Movie, .quickTimeMovie]
        if panel.runModal() == .OK, !panel.urls.isEmpty {
            if store.selectedSection == .merge {
                store.addMergeClips(panel.urls)
            } else if let first = panel.urls.first {
                store.setPrimaryVideo(first)
            }
        }
    }

    private func chooseOutputFolder() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        if panel.runModal() == .OK, let url = panel.url {
            store.customOutputDirectory = url
        }
    }

    private func handleDroppedProviders(_ providers: [NSItemProvider]) -> Bool {
        var accepted = false
        for provider in providers where provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
            accepted = true
            provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                guard let data = item as? Data,
                      let url = URL(dataRepresentation: data, relativeTo: nil) else { return }
                Task { @MainActor in
                    let detected = FileDetector.detectFormat(url: url)
                    if detected?.category == .video {
                        if store.selectedSection == .merge {
                            store.addMergeClips([url])
                        } else {
                            store.setPrimaryVideo(url)
                        }
                    } else if detected == .srt || detected == .vtt {
                        if let text = try? String(contentsOf: url, encoding: .utf8) {
                            let parsed = detected == .vtt ? VideoSubtitleEngine.parseVTT(text) : VideoSubtitleEngine.parseSRT(text)
                            if !parsed.isEmpty {
                                store.subtitleCues = parsed
                                store.selectedSection = .subtitles
                            }
                        }
                    }
                }
            }
        }
        return accepted
    }
}
