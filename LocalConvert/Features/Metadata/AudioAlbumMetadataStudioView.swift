import SwiftUI
import AVFoundation
import AppKit
import UniformTypeIdentifiers

// MARK: - Multi-Track Album Studio Model & Store

struct AudioAlbumTrackItem: Identifiable, Equatable {
    let id: UUID
    var url: URL
    var originalTags: AudioTagRecord
    var draftTags: AudioTagRecord
    var technicalInfo: AudioTechnicalInfo?
    var spotifyReport: SpotifyCompatibilityReport?
    var isLoading: Bool = false

    init(
        id: UUID = UUID(),
        url: URL,
        originalTags: AudioTagRecord = AudioTagRecord(),
        draftTags: AudioTagRecord? = nil,
        technicalInfo: AudioTechnicalInfo? = nil,
        spotifyReport: SpotifyCompatibilityReport? = nil,
        isLoading: Bool = false
    ) {
        self.id = id
        self.url = url
        self.originalTags = originalTags
        self.draftTags = draftTags ?? originalTags
        self.technicalInfo = technicalInfo
        self.spotifyReport = spotifyReport
        self.isLoading = isLoading
    }

    var isDirty: Bool {
        draftTags != originalTags
    }

    var displayTitle: String {
        let t = draftTags.title.trimmingCharacters(in: .whitespacesAndNewlines)
        return t.isEmpty ? url.deletingPathExtension().lastPathComponent : t
    }

    var formatLabel: String {
        let ext = url.pathExtension.uppercased()
        return ext.isEmpty ? "AUDIO" : ext
    }
}

@MainActor
final class AudioAlbumStudioStore: NSObject, ObservableObject, AVAudioPlayerDelegate {
    @Published var tracks: [AudioAlbumTrackItem] = []
    @Published var selectedIDs: Set<UUID> = []
    @Published var lastClickedID: UUID? = nil
    @Published var playingTrackID: UUID? = nil
    @Published var isBusy: Bool = false
    @Published var isOptimizingSpotify: Bool = false
    @Published var statusMessage: String? = nil
    @Published var spotifyStatusMessage: String? = nil
    @Published var errorMessage: String? = nil

    private var audioPlayer: AVAudioPlayer? = nil

    var selectedTracks: [AudioAlbumTrackItem] {
        tracks.filter { selectedIDs.contains($0.id) }
    }

    var primarySelectedTrack: AudioAlbumTrackItem? {
        if let last = lastClickedID, selectedIDs.contains(last),
           let found = tracks.first(where: { $0.id == last }) {
            return found
        }
        return selectedTracks.first
    }

    var dirtyTracksCount: Int {
        tracks.filter(\.isDirty).count
    }

    var selectedDirtyCount: Int {
        selectedTracks.filter(\.isDirty).count
    }

    var selectionSummary: AudioTagMultiSelectionSummary {
        AudioTagMultiSelectionSummary.summarize(selectedTracks.map(\.draftTags))
    }

    // MARK: - Loading & Selection

    func loadURLs(_ incomingURLs: [URL], replace: Bool = false) async {
        stopPlayback()
        let discovered = AudioTagMetadataService.discoverAudioFiles(in: incomingURLs)
        guard !discovered.isEmpty else {
            if replace {
                errorMessage = String(localized: "No supported audio files found in selection.")
            }
            return
        }

        errorMessage = nil
        statusMessage = nil

        if replace {
            tracks = []
            selectedIDs = []
        }

        let existingPaths = Set(tracks.map { $0.url.standardizedFileURL.path })
        var newlyAddedIDs: [UUID] = []

        for url in discovered {
            let key = url.standardizedFileURL.path
            guard !existingPaths.contains(key) else { continue }
            let item = AudioAlbumTrackItem(url: url, isLoading: true)
            tracks.append(item)
            newlyAddedIDs.append(item.id)
        }

        if selectedIDs.isEmpty, let first = tracks.first {
            selectedIDs = [first.id]
            lastClickedID = first.id
        }

        // Load tags, technical info, and Spotify compatibility concurrently per track
        for trackID in newlyAddedIDs {
            await reloadTrackMetadata(id: trackID)
        }
    }

    func reloadTrackMetadata(id: UUID) async {
        guard let idx = tracks.firstIndex(where: { $0.id == id }) else { return }
        let url = tracks[idx].url
        tracks[idx].isLoading = true

        do {
            async let tagsTask = AudioTagMetadataService.readTags(from: url)
            async let techTask = AudioTechnicalInspector.shared.inspect(url: url, includeArtwork: true, bypassCache: true)
            let tags = try await tagsTask
            let tech = try await techTask
            let report = try await SpotifyLocalFilesService.evaluate(url: url, tags: tags, techInfo: tech)

            guard let refreshedIdx = tracks.firstIndex(where: { $0.id == id }) else { return }
            tracks[refreshedIdx].originalTags = tags
            tracks[refreshedIdx].draftTags = tags
            tracks[refreshedIdx].technicalInfo = tech
            tracks[refreshedIdx].spotifyReport = report
            tracks[refreshedIdx].isLoading = false
        } catch {
            if let refreshedIdx = tracks.firstIndex(where: { $0.id == id }) {
                tracks[refreshedIdx].isLoading = false
            }
            errorMessage = error.localizedDescription
        }
    }

    func selectAll() {
        selectedIDs = Set(tracks.map(\.id))
    }

    func selectAdjacentTrack(delta: Int) {
        guard !tracks.isEmpty else { return }
        let currentIdx = primarySelectedTrack.flatMap { t in tracks.firstIndex(where: { $0.id == t.id }) } ?? 0
        let nextIdx = max(0, min(tracks.count - 1, currentIdx + delta))
        let target = tracks[nextIdx].id
        selectedIDs = [target]
        lastClickedID = target
    }

    func moveTracks(fromOffsets: IndexSet, toOffset: Int) {
        tracks.move(fromOffsets: fromOffsets, toOffset: toOffset)
    }

    func removeSelectedTracks() {
        if let playing = playingTrackID, selectedIDs.contains(playing) {
            stopPlayback()
        }
        tracks.removeAll { selectedIDs.contains($0.id) }
        selectedIDs = tracks.first.map { [$0.id] } ?? []
        lastClickedID = tracks.first?.id
    }

    func clearAllTracks() {
        stopPlayback()
        tracks = []
        selectedIDs = []
        lastClickedID = nil
        statusMessage = nil
        spotifyStatusMessage = nil
        errorMessage = nil
    }

    // MARK: - Playback Preview

    func togglePlay(track: AudioAlbumTrackItem) {
        if playingTrackID == track.id {
            stopPlayback()
            return
        }
        stopPlayback()
        do {
            let player = try AVAudioPlayer(contentsOf: track.url)
            player.delegate = self
            player.prepareToPlay()
            player.play()
            audioPlayer = player
            playingTrackID = track.id
        } catch {
            errorMessage = String(localized: "Unable to play preview for \(track.url.lastPathComponent): \(error.localizedDescription)")
        }
    }

    func stopPlayback() {
        audioPlayer?.stop()
        audioPlayer = nil
        playingTrackID = nil
    }

    nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        Task { @MainActor [weak self] in
            self?.playingTrackID = nil
            self?.audioPlayer = nil
        }
    }

    // MARK: - Patch & Batch Edits

    func applyPatchToSelected(_ patch: AudioTagBatchPatch) {
        let affected = selectedIDs
        for idx in tracks.indices where affected.contains(tracks[idx].id) {
            tracks[idx].draftTags = patch.applying(to: tracks[idx].draftTags)
        }
        statusMessage = nil
        errorMessage = nil
        Task { @MainActor [weak self] in
            await self?.refreshDraftSpotifyEvaluations(for: affected)
        }
    }

    func applyAlbumInfoAndCoverToAll() {
        guard let source = primarySelectedTrack?.draftTags else { return }
        let trimmedSourceAlbumArtist = source.albumArtist.trimmingCharacters(in: .whitespacesAndNewlines)
        let fallbackAlbumArtist = trimmedSourceAlbumArtist.isEmpty ? source.artist : source.albumArtist

        for idx in tracks.indices {
            tracks[idx].draftTags.artist = source.artist
            tracks[idx].draftTags.album = source.album
            // Fill albumArtist only when empty so an explicit distinct Album Artist is never clobbered.
            if tracks[idx].draftTags.albumArtist.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
               !fallbackAlbumArtist.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                tracks[idx].draftTags.albumArtist = fallbackAlbumArtist
            }
            tracks[idx].draftTags.releaseDate = source.releaseDate
            tracks[idx].draftTags.genre = source.genre
            tracks[idx].draftTags.discNumber = source.discNumber
            tracks[idx].draftTags.discTotal = source.discTotal
            tracks[idx].draftTags.isCompilation = source.isCompilation
            tracks[idx].draftTags.artwork = source.artwork
        }
        errorMessage = nil
        statusMessage = String(localized: "Applied album info & cover artwork to all \(tracks.count) tracks.")
        let allIDs = Set(tracks.map(\.id))
        Task { @MainActor [weak self] in
            await self?.refreshDraftSpotifyEvaluations(for: allIDs)
        }
    }

    private func refreshDraftSpotifyEvaluations(for ids: Set<UUID>) async {
        for idx in tracks.indices where ids.contains(tracks[idx].id) {
            guard let tech = tracks[idx].technicalInfo else { continue }
            let url = tracks[idx].url
            let draft = tracks[idx].draftTags
            if let report = try? await SpotifyLocalFilesService.evaluate(url: url, tags: draft, techInfo: tech) {
                if let currentIdx = tracks.firstIndex(where: { $0.id == tracks[idx].id }) {
                    tracks[currentIdx].spotifyReport = report
                }
            }
        }
    }

    func autoNumberAll() {
        let updated = AudioTagAutomationHelper.autoNumberTracks(tracks.map(\.draftTags), setTrackTotal: true)
        for idx in tracks.indices {
            tracks[idx].draftTags = updated[idx]
        }
        statusMessage = String(localized: "Auto-numbered \(tracks.count) tracks (1/\(tracks.count) … \(tracks.count)/\(tracks.count)).")
    }

    func parseFilenamesForSelected() {
        let targets = selectedIDs.isEmpty ? Set(tracks.map(\.id)) : selectedIDs
        for idx in tracks.indices where targets.contains(tracks[idx].id) {
            tracks[idx].draftTags = AudioTagAutomationHelper.applyingParsedFilename(
                to: tracks[idx].draftTags,
                filename: tracks[idx].url.lastPathComponent
            )
        }
        statusMessage = String(localized: "Parsed tags from filenames for \(targets.count) track(s).")
    }

    func cleanJunkTagsForSelected(applyTitleCase: Bool = false) {
        let targets = selectedIDs.isEmpty ? Set(tracks.map(\.id)) : selectedIDs
        for idx in tracks.indices where targets.contains(tracks[idx].id) {
            tracks[idx].draftTags = AudioTagAutomationHelper.cleanJunkTags(
                tracks[idx].draftTags,
                applyTitleCase: applyTitleCase
            )
        }
        statusMessage = String(localized: "Cleaned junk strings from \(targets.count) track(s).")
    }

    func renameSelectedFromTags() {
        stopPlayback()
        let targets = selectedIDs.isEmpty ? Set(tracks.map(\.id)) : selectedIDs
        var renamedCount = 0
        do {
            for idx in tracks.indices where targets.contains(tracks[idx].id) {
                let oldURL = tracks[idx].url
                let newURL = try AudioTagAutomationHelper.renameFileFromTags(
                    url: oldURL,
                    tags: tracks[idx].draftTags
                )
                if newURL != oldURL {
                    tracks[idx].url = newURL
                    renamedCount += 1
                }
            }
            statusMessage = String(localized: "Renamed \(renamedCount) file(s) safely from tags.")
            errorMessage = nil
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func revertSelected() {
        let targets = selectedIDs.isEmpty ? Set(tracks.map(\.id)) : selectedIDs
        for idx in tracks.indices where targets.contains(tracks[idx].id) {
            tracks[idx].draftTags = tracks[idx].originalTags
        }
        statusMessage = String(localized: "Reverted unsaved changes.")
    }

    // MARK: - Save Operations

    func saveSelected() async {
        let ids = tracks.filter { selectedIDs.contains($0.id) && $0.isDirty }.map(\.id)
        await saveTracks(ids: ids)
    }

    func saveAll() async {
        let ids = tracks.filter(\.isDirty).map(\.id)
        await saveTracks(ids: ids)
    }

    private func saveTracks(ids: [UUID]) async {
        guard !ids.isEmpty else { return }
        stopPlayback()
        isBusy = true
        errorMessage = nil
        statusMessage = nil

        var savedCount = 0
        for id in ids {
            guard let idx = tracks.firstIndex(where: { $0.id == id }) else { continue }
            let url = tracks[idx].url
            let draft = tracks[idx].draftTags
            do {
                let committedURL = try await AudioTagMetadataService.writeTags(draft, to: url)
                let refreshedTags = try await AudioTagMetadataService.readTags(from: committedURL)
                let refreshedTech = try await AudioTechnicalInspector.shared.inspect(url: committedURL, includeArtwork: true, bypassCache: true)
                let refreshedReport = try await SpotifyLocalFilesService.evaluate(url: committedURL, tags: refreshedTags, techInfo: refreshedTech)

                if let postIdx = tracks.firstIndex(where: { $0.id == id }) {
                    tracks[postIdx].url = committedURL
                    tracks[postIdx].originalTags = refreshedTags
                    tracks[postIdx].draftTags = refreshedTags
                    tracks[postIdx].technicalInfo = refreshedTech
                    tracks[postIdx].spotifyReport = refreshedReport
                }
                savedCount += 1
            } catch {
                errorMessage = String(localized: "Failed saving \(url.lastPathComponent): \(error.localizedDescription)")
                break
            }
        }

        isBusy = false
        if savedCount > 0 && errorMessage == nil {
            statusMessage = savedCount == 1
                ? String(localized: "Saved tags losslessly to 1 track.")
                : String(localized: "Saved tags losslessly to \(savedCount) tracks.")
        }
    }

    // MARK: - Spotify Local Files Optimization

    func makeSelectedSpotifyReady(
        targetFormat: SpotifyTargetFormat,
        overwriteOriginal: Bool
    ) async {
        let targets = selectedTracks
        guard !targets.isEmpty else { return }
        stopPlayback()
        isOptimizingSpotify = true
        errorMessage = nil
        spotifyStatusMessage = nil
        statusMessage = nil

        var successCount = 0
        var fastPathCount = 0
        var newlyCreatedIDs: [UUID] = []

        for item in targets {
            do {
                let res = try await SpotifyLocalFilesService.makeSpotifyReady(
                    url: item.url,
                    tags: item.draftTags,
                    targetFormat: targetFormat,
                    outputMode: overwriteOriginal ? .overwriteOriginal : .saveAsCopy
                )
                successCount += 1
                if res.usedFastPath { fastPathCount += 1 }

                if overwriteOriginal {
                    if let idx = tracks.firstIndex(where: { $0.id == item.id }) {
                        tracks[idx].url = res.outputURL
                        tracks[idx].spotifyReport = res.reportAfter
                        tracks[idx].technicalInfo = res.reportAfter.technicalInfo
                        await reloadTrackMetadata(id: item.id)
                    }
                } else {
                    if let idx = tracks.firstIndex(where: { $0.id == item.id }) {
                        let currentDraft = tracks[idx].draftTags
                        if let refreshedTech = try? await AudioTechnicalInspector.shared.inspect(url: item.url, includeArtwork: true, bypassCache: true) {
                            tracks[idx].technicalInfo = refreshedTech
                            tracks[idx].spotifyReport = try? await SpotifyLocalFilesService.evaluate(url: item.url, tags: currentDraft, techInfo: refreshedTech)
                        }
                    }
                    let createdID = await upsertAndReloadOutputTrack(outputURL: res.outputURL, afterTrackID: item.id)
                    if let createdID {
                        newlyCreatedIDs.append(createdID)
                    }
                }
            } catch {
                errorMessage = String(localized: "Spotify optimization failed for \(item.url.lastPathComponent): \(error.localizedDescription)")
                break
            }
        }

        if !overwriteOriginal, let firstCreated = newlyCreatedIDs.first {
            selectedIDs = Set(newlyCreatedIDs)
            lastClickedID = firstCreated
        }

        isOptimizingSpotify = false
        if successCount > 0 && errorMessage == nil {
            if fastPathCount == successCount {
                spotifyStatusMessage = String(localized: "Optimized \(successCount) track(s) for Spotify via lossless fast path (-c:a copy).")
            } else {
                spotifyStatusMessage = String(localized: "Created \(successCount) Spotify-ready track(s).")
            }
            statusMessage = spotifyStatusMessage
        }
    }

    func refreshAfterStudioEnhance(results: [AudioStudioEnhanceResult]) async {
        guard !results.isEmpty else { return }
        errorMessage = nil
        var newlyCreatedIDs: [UUID] = []

        for res in results {
            let sourceStd = res.sourceURL.standardizedFileURL
            let outputStd = res.outputURL.standardizedFileURL
            if let idx = tracks.firstIndex(where: { $0.url.standardizedFileURL == sourceStd }) {
                let sourceID = tracks[idx].id
                if res.trashedOriginal || outputStd == sourceStd {
                    tracks[idx].url = res.outputURL
                    tracks[idx].technicalInfo = res.afterInfo
                    await reloadTrackMetadata(id: sourceID)
                } else {
                    let currentDraft = tracks[idx].draftTags
                    if let refreshedTech = try? await AudioTechnicalInspector.shared.inspect(url: res.sourceURL, includeArtwork: true, bypassCache: true) {
                        tracks[idx].technicalInfo = refreshedTech
                        tracks[idx].spotifyReport = try? await SpotifyLocalFilesService.evaluate(url: res.sourceURL, tags: currentDraft, techInfo: refreshedTech)
                    }
                    let createdID = await upsertAndReloadOutputTrack(outputURL: res.outputURL, afterTrackID: sourceID)
                    if let createdID {
                        newlyCreatedIDs.append(createdID)
                    }
                }
            } else {
                let createdID = await upsertAndReloadOutputTrack(outputURL: res.outputURL, afterTrackID: nil)
                if let createdID {
                    newlyCreatedIDs.append(createdID)
                }
            }
        }

        if let firstCreated = newlyCreatedIDs.first {
            selectedIDs = Set(newlyCreatedIDs)
            lastClickedID = firstCreated
        }

        statusMessage = results.count == 1
            ? String(localized: "Mastered 1 file successfully.")
            : String(localized: "Mastered \(results.count) files successfully.")
    }

    @discardableResult
    private func upsertAndReloadOutputTrack(outputURL: URL, afterTrackID: UUID?) async -> UUID? {
        let stdOut = outputURL.standardizedFileURL
        if let existingIdx = tracks.firstIndex(where: { $0.url.standardizedFileURL == stdOut }) {
            let existingID = tracks[existingIdx].id
            await reloadTrackMetadata(id: existingID)
            return existingID
        }
        let newItem = AudioAlbumTrackItem(url: outputURL, isLoading: true)
        if let afterTrackID, let anchorIdx = tracks.firstIndex(where: { $0.id == afterTrackID }) {
            tracks.insert(newItem, at: anchorIdx + 1)
        } else {
            tracks.append(newItem)
        }
        await reloadTrackMetadata(id: newItem.id)
        return newItem.id
    }

    func handleDropProviders(_ providers: [NSItemProvider]) {
        Task { @MainActor in
            var dropped: [URL] = []
            for provider in providers {
                if let url = await Self.loadFileURL(from: provider) {
                    dropped.append(url)
                }
            }
            if !dropped.isEmpty {
                await loadURLs(dropped, replace: false)
            }
        }
    }

    static func loadFileURL(from provider: NSItemProvider) async -> URL? {
        if provider.canLoadObject(ofClass: NSURL.self) {
            return await withCheckedContinuation { continuation in
                _ = provider.loadObject(ofClass: NSURL.self) { object, _ in
                    guard let nsURL = object as? NSURL else {
                        continuation.resume(returning: nil)
                        return
                    }
                    let resolved = nsURL.isFileReferenceURL() ? (nsURL.filePathURL ?? (nsURL as URL)) : (nsURL as URL)
                    continuation.resume(returning: resolved)
                }
            }
        }
        return await withCheckedContinuation { continuation in
            provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                if let url = item as? URL {
                    continuation.resume(returning: url)
                } else if let data = item as? Data,
                          let url = URL(dataRepresentation: data, relativeTo: nil) {
                    continuation.resume(returning: url)
                } else {
                    continuation.resume(returning: nil)
                }
            }
        }
    }
}

// MARK: - Multi-Track Album Metadata Studio View

struct AudioAlbumMetadataStudioView: View {
    @ObservedObject var store: AudioAlbumStudioStore

    @FilteredAppStorage("settings.metadata.spotifyTargetFormat", store: AppStoragePaths.userDefaults)
    private var spotifyTargetFormatRaw: String = SpotifyTargetFormat.mp3_320.rawValue

    @FilteredAppStorage("settings.metadata.spotifyOverwriteOriginal", store: AppStoragePaths.userDefaults)
    private var spotifyOverwriteOriginal: Bool = false

    @State private var isDropTargeted = false
    @State private var isArtworkDropTargeted = false
    @State private var showStudioEnhancerSheet = false
    @State private var applyTitleCaseOnClean = false

    private var spotifyTargetFormatBinding: Binding<SpotifyTargetFormat> {
        Binding(
            get: { SpotifyTargetFormat(rawValue: spotifyTargetFormatRaw) ?? .mp3_320 },
            set: { spotifyTargetFormatRaw = $0.rawValue }
        )
    }

    var body: some View {
        Group {
            if store.tracks.isEmpty {
                emptyState
            } else {
                loadedStudioWorkspace
            }
        }
        .onDisappear {
            store.stopPlayback()
        }
        .sheet(isPresented: $showStudioEnhancerSheet) {
            VStack(spacing: 0) {
                HStack {
                    Text("Studio Audio Enhancer & Lossless Mastering")
                        .font(AppTheme.Typography.sectionHeader)
                    Spacer()
                    Button("Done") {
                        showStudioEnhancerSheet = false
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
                .padding(.horizontal, AppTheme.Spacing.lg)
                .padding(.vertical, AppTheme.Spacing.md)
                .background(AppTheme.Colors.subtleSurface)

                AppDivider()

                AudioStudioEnhancerView(
                    initialInputURLs: store.selectedTracks.map(\.url),
                    onCompleted: { results in
                        Task {
                            await store.refreshAfterStudioEnhance(results: results)
                        }
                    }
                )
            }
            .frame(minWidth: 560, idealWidth: 760, minHeight: 440, idealHeight: 600)
        }
    }

    // MARK: - Empty State

    private var emptyState: some View {
        AppEmptyStateView(
            icon: "music.note.list",
            title: "Drop an album folder or audio tracks",
            subtitle: "Edit tags across entire albums, inspect audio codecs & ID3 versions, optimize for Spotify Local Files, or master tracks offline.",
            isDropTargeted: isDropTargeted,
            primaryButtonTitle: "Add Audio Files or Folder...",
            primaryButtonIcon: "folder.badge.plus",
            onPrimaryAction: chooseAudioFilesOrFolder
        )
        .onDrop(of: [.fileURL], isTargeted: $isDropTargeted) { providers in
            store.handleDropProviders(providers)
            return true
        }
        .accessibilityIdentifier("metadata.album.emptyState")
    }

    // MARK: - Loaded Split Studio

    private var loadedStudioWorkspace: some View {
        HSplitView {
            AudioTrackListSidebarView(
                store: store,
                onAddFilesOrFolder: chooseAudioFilesOrFolder
            )
            .frame(minWidth: 205, idealWidth: 235, maxWidth: 280)

            VStack(spacing: 0) {
                ScrollView {
                    VStack(alignment: .leading, spacing: AppTheme.Spacing.md) {
                        if let err = store.errorMessage {
                            AppInfoBanner(style: .error, message: err, onDismiss: { store.errorMessage = nil })
                        }

                        if store.selectedTracks.count > 1 {
                            AppInfoBanner(
                                style: .info,
                                message: String(localized: "Editing \(store.selectedTracks.count) tracks — only modified fields apply. Untouched fields such as Title or Track # stay unchanged.")
                            )
                            .accessibilityIdentifier("metadata.album.multiSelectionBanner")
                        }

                        if store.selectedTracks.isEmpty {
                            Text("Select one or more tracks on the left to inspect and edit metadata.")
                                .font(AppTheme.Typography.rowSubtitle)
                                .foregroundStyle(.secondary)
                        } else {
                            let summary = store.selectionSummary

                            SpotifyCompatibilityCard(
                                reports: store.selectedTracks.compactMap(\.spotifyReport),
                                targetFormat: spotifyTargetFormatBinding,
                                overwriteOriginal: $spotifyOverwriteOriginal,
                                isOptimizing: store.isOptimizingSpotify,
                                statusMessage: store.spotifyStatusMessage,
                                onMakeSpotifyReady: {
                                    Task {
                                        await store.makeSelectedSpotifyReady(
                                            targetFormat: spotifyTargetFormatBinding.wrappedValue,
                                            overwriteOriginal: spotifyOverwriteOriginal
                                        )
                                    }
                                }
                            )

                            artworkCard(summary: summary)
                            coreTagsCard(summary: summary)
                            extendedMetadataAndLyricsCard(summary: summary)

                            if store.selectedTracks.count == 1, let single = store.primarySelectedTrack {
                                AudioTechnicalInspectorCard(
                                    info: single.technicalInfo,
                                    isLoading: single.isLoading
                                )
                            }

                            quickBatchToolsCard
                        }
                    }
                    .frame(maxWidth: AppTheme.Layout.readableDetailMaxWidth)
                    .padding(AppTheme.Spacing.lg)
                    .frame(maxWidth: .infinity, alignment: .center)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)

                // Pinned Bottom Save Bar
                AppBottomActionBar {
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: AppTheme.Spacing.sm) {
                            bottomStatusView
                            Spacer(minLength: AppTheme.Spacing.xs)
                            bottomSaveButtons
                        }

                        VStack(alignment: .leading, spacing: AppTheme.Spacing.xs) {
                            bottomStatusView
                            HStack {
                                Spacer(minLength: 0)
                                bottomSaveButtons
                            }
                        }
                    }
                    .frame(maxWidth: AppTheme.Layout.readableDetailMaxWidth)
                    .frame(maxWidth: .infinity, alignment: .center)
                }
            }
            .frame(minWidth: 0, maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    // MARK: - Artwork Card

    @ViewBuilder
    private func artworkCard(summary: AudioTagMultiSelectionSummary) -> some View {
        let uniformArtwork: AudioArtworkPayload? = summary.artwork.uniformValue ?? nil
        let isMixedArtwork = summary.artwork.isMultiple

        SettingsSectionContainer(title: "Album Artwork") {
            VStack(alignment: .leading, spacing: AppTheme.Spacing.sm) {
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .top, spacing: AppTheme.Spacing.md) {
                        artworkPreviewBox(payload: uniformArtwork, isMixed: isMixedArtwork)
                        artworkControlsColumn(payload: uniformArtwork, isMixed: isMixedArtwork)
                    }
                    VStack(alignment: .leading, spacing: AppTheme.Spacing.sm) {
                        artworkPreviewBox(payload: uniformArtwork, isMixed: isMixedArtwork)
                        artworkControlsColumn(payload: uniformArtwork, isMixed: isMixedArtwork)
                    }
                }
            }
        }
        .accessibilityIdentifier("metadata.album.artworkCard")
    }

    private func artworkPreviewBox(payload: AudioArtworkPayload?, isMixed: Bool) -> some View {
        ZStack {
            RoundedRectangle(cornerRadius: AppTheme.Radius.md)
                .fill(AppTheme.Colors.subtleSurface)
                .frame(width: 96, height: 96)
                .overlay(
                    RoundedRectangle(cornerRadius: AppTheme.Radius.md)
                        .stroke(
                            isArtworkDropTargeted ? AppTheme.Colors.accent : AppTheme.Colors.cardBorder,
                            lineWidth: isArtworkDropTargeted ? 2 : 1
                        )
                )

            if isMixed {
                VStack(spacing: 4) {
                    Image(systemName: "photo.stack")
                        .font(.title3)
                        .foregroundStyle(.secondary)
                    Text("<Multiple>")
                        .font(AppTheme.Typography.rowSubtitle)
                        .foregroundStyle(.secondary)
                }
            } else if let img = payload?.nsImage {
                Image(nsImage: img)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .frame(width: 88, height: 88)
                    .clipShape(RoundedRectangle(cornerRadius: AppTheme.Radius.sm))
            } else {
                VStack(spacing: 4) {
                    Image(systemName: "photo")
                        .font(.title3)
                        .foregroundStyle(.secondary)
                    Text("No Cover")
                        .font(AppTheme.Typography.rowSubtitle)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .onDrop(of: [.image, .fileURL], isTargeted: $isArtworkDropTargeted) { providers in
            handleArtworkDrop(providers)
            return true
        }
    }

    @ViewBuilder
    private func artworkControlsColumn(payload: AudioArtworkPayload?, isMixed: Bool) -> some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.xs + 2) {
            if isMixed {
                Text("<Multiple Cover Artworks>")
                    .font(AppTheme.Typography.rowSubtitle)
                    .foregroundStyle(.secondary)
            } else if let info = payload?.info {
                Text(info.summaryBadge)
                    .font(AppTheme.Typography.monoCaption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                Text("Drop an image, Browse, or Paste (⌘V) cover art.")
                    .font(AppTheme.Typography.rowSubtitle)
                    .foregroundStyle(.secondary)
            }

            ViewThatFits(in: .horizontal) {
                HStack(spacing: AppTheme.Spacing.xs) {
                    artworkPrimaryButtons
                    if let payload {
                        artworkSecondaryButtons(payload: payload)
                    }
                }

                VStack(alignment: .leading, spacing: AppTheme.Spacing.xs) {
                    HStack(spacing: AppTheme.Spacing.xs) {
                        artworkPrimaryButtons
                    }
                    if let payload {
                        HStack(spacing: AppTheme.Spacing.xs) {
                            artworkSecondaryButtons(payload: payload)
                        }
                    }
                }
            }

            if store.tracks.count > 1 {
                Button {
                    store.applyAlbumInfoAndCoverToAll()
                } label: {
                    Label("Apply Album Info & Cover to All", systemImage: "square.stack.3d.up")
                        .lineLimit(1)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .fixedSize(horizontal: true, vertical: false)
                .accessibilityIdentifier("metadata.album.applyAlbumToAll")
            }
        }
    }

    @ViewBuilder
    private var artworkPrimaryButtons: some View {
        Button("Browse...") { chooseArtworkFile() }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .fixedSize(horizontal: true, vertical: false)

        Button("Paste") { pasteArtworkFromClipboard() }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .fixedSize(horizontal: true, vertical: false)
    }

    @ViewBuilder
    private func artworkSecondaryButtons(payload: AudioArtworkPayload) -> some View {
        Button("Optimize") { optimizeArtworkForSelected(payload: payload) }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .fixedSize(horizontal: true, vertical: false)
            .help("Resize to ≤1000×1000 Baseline sRGB JPEG (<350 KB) for Spotify")

        Button("Export...") { exportArtwork(payload: payload) }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .fixedSize(horizontal: true, vertical: false)

        Button("Remove", role: .destructive) {
            var patch = AudioTagBatchPatch()
            patch.artwork = .set(nil)
            store.applyPatchToSelected(patch)
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
        .fixedSize(horizontal: true, vertical: false)
    }

    // MARK: - Core Tags Card

    @ViewBuilder
    private func coreTagsCard(summary: AudioTagMultiSelectionSummary) -> some View {
        SettingsSectionContainer(title: "Core Tags") {
            VStack(alignment: .leading, spacing: AppTheme.Spacing.sm) {
                multiStringRow(
                    label: String(localized: "Title"),
                    state: summary.title,
                    placeholder: String(localized: "Track Title"),
                    identifier: "metadata.album.field.title"
                ) { newVal in
                    var p = AudioTagBatchPatch()
                    p.title = .set(newVal)
                    store.applyPatchToSelected(p)
                }

                multiStringRow(
                    label: String(localized: "Artist"),
                    state: summary.artist,
                    placeholder: String(localized: "Artist Name"),
                    identifier: "metadata.album.field.artist"
                ) { newVal in
                    var p = AudioTagBatchPatch()
                    p.artist = .set(newVal)
                    store.applyPatchToSelected(p)
                }

                multiStringRow(
                    label: String(localized: "Album"),
                    state: summary.album,
                    placeholder: String(localized: "Album Name"),
                    identifier: "metadata.album.field.album"
                ) { newVal in
                    var p = AudioTagBatchPatch()
                    p.album = .set(newVal)
                    store.applyPatchToSelected(p)
                }

                multiStringRow(
                    label: String(localized: "Album Artist"),
                    state: summary.albumArtist,
                    placeholder: String(localized: "Album Artist"),
                    identifier: "metadata.album.field.albumArtist"
                ) { newVal in
                    var p = AudioTagBatchPatch()
                    p.albumArtist = .set(newVal)
                    store.applyPatchToSelected(p)
                }

                ViewThatFits(in: .horizontal) {
                    HStack(spacing: AppTheme.Spacing.md) {
                        multiStringRow(
                            label: String(localized: "Year / Date"),
                            state: summary.releaseDate,
                            placeholder: "YYYY-MM-DD",
                            identifier: "metadata.album.field.releaseDate"
                        ) { newVal in
                            var p = AudioTagBatchPatch()
                            p.releaseDate = .set(newVal)
                            store.applyPatchToSelected(p)
                        }
                        multiStringRow(
                            label: String(localized: "Genre"),
                            state: summary.genre,
                            placeholder: String(localized: "Genre"),
                            identifier: "metadata.album.field.genre"
                        ) { newVal in
                            var p = AudioTagBatchPatch()
                            p.genre = .set(newVal)
                            store.applyPatchToSelected(p)
                        }
                    }

                    VStack(spacing: AppTheme.Spacing.sm) {
                        multiStringRow(
                            label: String(localized: "Year / Date"),
                            state: summary.releaseDate,
                            placeholder: "YYYY-MM-DD",
                            identifier: "metadata.album.field.releaseDate"
                        ) { newVal in
                            var p = AudioTagBatchPatch()
                            p.releaseDate = .set(newVal)
                            store.applyPatchToSelected(p)
                        }
                        multiStringRow(
                            label: String(localized: "Genre"),
                            state: summary.genre,
                            placeholder: String(localized: "Genre"),
                            identifier: "metadata.album.field.genre"
                        ) { newVal in
                            var p = AudioTagBatchPatch()
                            p.genre = .set(newVal)
                            store.applyPatchToSelected(p)
                        }
                    }
                }

                // Track & Disc numbers
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: AppTheme.Spacing.md) {
                        pairIntRow(
                            label: String(localized: "Track"),
                            numState: summary.trackNumber,
                            totState: summary.trackTotal,
                            onNumChange: { v in var p = AudioTagBatchPatch(); p.trackNumber = .set(v); store.applyPatchToSelected(p) },
                            onTotChange: { v in var p = AudioTagBatchPatch(); p.trackTotal = .set(v); store.applyPatchToSelected(p) }
                        )
                        pairIntRow(
                            label: String(localized: "Disc"),
                            numState: summary.discNumber,
                            totState: summary.discTotal,
                            onNumChange: { v in var p = AudioTagBatchPatch(); p.discNumber = .set(v); store.applyPatchToSelected(p) },
                            onTotChange: { v in var p = AudioTagBatchPatch(); p.discTotal = .set(v); store.applyPatchToSelected(p) }
                        )
                    }
                    VStack(alignment: .leading, spacing: AppTheme.Spacing.xs) {
                        pairIntRow(
                            label: String(localized: "Track"),
                            numState: summary.trackNumber,
                            totState: summary.trackTotal,
                            onNumChange: { v in var p = AudioTagBatchPatch(); p.trackNumber = .set(v); store.applyPatchToSelected(p) },
                            onTotChange: { v in var p = AudioTagBatchPatch(); p.trackTotal = .set(v); store.applyPatchToSelected(p) }
                        )
                        pairIntRow(
                            label: String(localized: "Disc"),
                            numState: summary.discNumber,
                            totState: summary.discTotal,
                            onNumChange: { v in var p = AudioTagBatchPatch(); p.discNumber = .set(v); store.applyPatchToSelected(p) },
                            onTotChange: { v in var p = AudioTagBatchPatch(); p.discTotal = .set(v); store.applyPatchToSelected(p) }
                        )
                    }
                }

                SettingsRowDivider()

                SettingsLabeledRow("Content Advisory") {
                    SettingsPopUpPicker(
                        selection: Binding<AudioExplicitAdvisory>(
                            get: { summary.explicitAdvisory.uniformValue ?? .none },
                            set: { newVal in
                                var p = AudioTagBatchPatch()
                                p.explicitAdvisory = .set(newVal)
                                store.applyPatchToSelected(p)
                            }
                        ),
                        options: AudioExplicitAdvisory.allCases.map {
                            SettingsPopUpOption(value: $0, title: String(localized: String.LocalizationValue($0.rawValue)))
                        },
                        width: 170,
                        accessibilityLabel: String(localized: "Content advisory")
                    )
                }

                SettingsToggleRow(
                    "Part of a Compilation",
                    isOn: Binding<Bool>(
                        get: { summary.isCompilation.uniformValue ?? false },
                        set: { newVal in
                            var p = AudioTagBatchPatch()
                            p.isCompilation = .set(newVal)
                            store.applyPatchToSelected(p)
                        }
                    )
                )

                multiStringRow(
                    label: String(localized: "Comment"),
                    state: summary.comment,
                    placeholder: String(localized: "Comment or note"),
                    identifier: "metadata.album.field.comment"
                ) { newVal in
                    var p = AudioTagBatchPatch()
                    p.comment = .set(newVal)
                    store.applyPatchToSelected(p)
                }
            }
        }
    }

    // MARK: - Extended Credits & Lyrics Card

    @ViewBuilder
    private func extendedMetadataAndLyricsCard(summary: AudioTagMultiSelectionSummary) -> some View {
        SettingsSectionContainer(title: "Extended Credits & Lyrics") {
            VStack(alignment: .leading, spacing: AppTheme.Spacing.sm) {
                multiStringRow(
                    label: String(localized: "Composer"),
                    state: summary.composer,
                    placeholder: String(localized: "Composer"),
                    identifier: "metadata.album.field.composer"
                ) { newVal in
                    var p = AudioTagBatchPatch(); p.composer = .set(newVal); store.applyPatchToSelected(p)
                }

                multiStringRow(
                    label: String(localized: "Publisher"),
                    state: summary.publisher,
                    placeholder: String(localized: "Record Label / Publisher"),
                    identifier: "metadata.album.field.publisher"
                ) { newVal in
                    var p = AudioTagBatchPatch(); p.publisher = .set(newVal); store.applyPatchToSelected(p)
                }

                multiStringRow(
                    label: String(localized: "Copyright"),
                    state: summary.copyright,
                    placeholder: String(localized: "© Copyright"),
                    identifier: "metadata.album.field.copyright"
                ) { newVal in
                    var p = AudioTagBatchPatch(); p.copyright = .set(newVal); store.applyPatchToSelected(p)
                }

                multiStringRow(
                    label: String(localized: "Grouping"),
                    state: summary.grouping,
                    placeholder: String(localized: "Grouping / Work"),
                    identifier: "metadata.album.field.grouping"
                ) { newVal in
                    var p = AudioTagBatchPatch(); p.grouping = .set(newVal); store.applyPatchToSelected(p)
                }

                ViewThatFits(in: .horizontal) {
                    HStack(spacing: AppTheme.Spacing.sm) {
                        optionalIntRow(
                            label: String(localized: "BPM"),
                            state: summary.bpm,
                            placeholder: "120"
                        ) { v in
                            var p = AudioTagBatchPatch(); p.bpm = .set(v); store.applyPatchToSelected(p)
                        }
                        multiStringRow(
                            label: String(localized: "Key"),
                            state: summary.initialKey,
                            placeholder: "Am",
                            identifier: "metadata.album.field.initialKey"
                        ) { newVal in
                            var p = AudioTagBatchPatch(); p.initialKey = .set(newVal); store.applyPatchToSelected(p)
                        }
                    }

                    VStack(spacing: AppTheme.Spacing.xs) {
                        optionalIntRow(
                            label: String(localized: "BPM"),
                            state: summary.bpm,
                            placeholder: "120"
                        ) { v in
                            var p = AudioTagBatchPatch(); p.bpm = .set(v); store.applyPatchToSelected(p)
                        }
                        multiStringRow(
                            label: String(localized: "Key"),
                            state: summary.initialKey,
                            placeholder: "Am",
                            identifier: "metadata.album.field.initialKey"
                        ) { newVal in
                            var p = AudioTagBatchPatch(); p.initialKey = .set(newVal); store.applyPatchToSelected(p)
                        }
                    }
                }

                multiStringRow(
                    label: String(localized: "ISRC"),
                    state: summary.isrc,
                    placeholder: "USRC17607839",
                    identifier: "metadata.album.field.isrc"
                ) { newVal in
                    var p = AudioTagBatchPatch(); p.isrc = .set(newVal); store.applyPatchToSelected(p)
                }

                SettingsRowDivider()

                // Lyrics header + import/export
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: AppTheme.Spacing.xs) {
                        Text("Embedded Lyrics")
                            .font(AppTheme.Typography.rowTitleMedium)
                            .lineLimit(1)
                        Spacer(minLength: AppTheme.Spacing.xs)
                        lyricsActionButtons(summary: summary)
                    }

                    VStack(alignment: .leading, spacing: AppTheme.Spacing.xs) {
                        Text("Embedded Lyrics")
                            .font(AppTheme.Typography.rowTitleMedium)
                        HStack(spacing: AppTheme.Spacing.xs) {
                            lyricsActionButtons(summary: summary)
                        }
                    }
                }

                TextEditor(
                    text: Binding<String>(
                        get: { summary.lyrics.uniformValue ?? "" },
                        set: { newVal in
                            var p = AudioTagBatchPatch()
                            p.lyrics = .set(newVal)
                            store.applyPatchToSelected(p)
                        }
                    )
                )
                .font(AppTheme.Typography.rowTitle)
                .frame(minHeight: 84, maxHeight: 140)
                .padding(4)
                .background(AppTheme.Colors.subtleSurface)
                .clipShape(RoundedRectangle(cornerRadius: AppTheme.Radius.sm))
                .overlay(
                    RoundedRectangle(cornerRadius: AppTheme.Radius.sm)
                        .strokeBorder(AppTheme.Colors.cardBorder, lineWidth: 1)
                )
                .overlay(alignment: .topLeading) {
                    if summary.lyrics.isMultiple {
                        Text("<Multiple Values>")
                            .font(AppTheme.Typography.rowSubtitle)
                            .foregroundStyle(.secondary)
                            .padding(10)
                            .allowsHitTesting(false)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func lyricsActionButtons(summary: AudioTagMultiSelectionSummary) -> some View {
        Button("Import .lrc / .txt...") { importLyricsFile() }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .fixedSize(horizontal: true, vertical: false)
        Button("Export...") { exportLyricsFile(summary: summary) }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .fixedSize(horizontal: true, vertical: false)
            .disabled((summary.lyrics.uniformValue ?? "").isEmpty)
    }

    // MARK: - Quick Batch Tools & Studio Mastering Card

    private var quickBatchToolsCard: some View {
        SettingsSectionContainer(title: "Quick Batch Tools & Studio Mastering") {
            VStack(alignment: .leading, spacing: AppTheme.Spacing.sm) {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: AppTheme.Spacing.xs) {
                        batchToolButtons
                    }
                    VStack(alignment: .leading, spacing: AppTheme.Spacing.xs) {
                        HStack(spacing: AppTheme.Spacing.xs) {
                            Button("Auto-Number") { store.autoNumberAll() }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                                .fixedSize(horizontal: true, vertical: false)
                            Button("Parse Filename") { store.parseFilenamesForSelected() }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                                .fixedSize(horizontal: true, vertical: false)
                        }
                        HStack(spacing: AppTheme.Spacing.xs) {
                            Button("Rename from Tags") { store.renameSelectedFromTags() }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                                .fixedSize(horizontal: true, vertical: false)
                            Button("Clean Junk Tags") { store.cleanJunkTagsForSelected(applyTitleCase: applyTitleCaseOnClean) }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                                .fixedSize(horizontal: true, vertical: false)
                            Toggle("Title Case", isOn: $applyTitleCaseOnClean)
                                .controlSize(.small)
                                .fixedSize(horizontal: true, vertical: false)
                        }
                    }
                }

                SettingsRowDivider()

                ViewThatFits(in: .horizontal) {
                    HStack(spacing: AppTheme.Spacing.sm) {
                        studioEnhancerDescription
                        Spacer(minLength: AppTheme.Spacing.xs)
                        studioEnhancerOpenButton
                    }

                    VStack(alignment: .leading, spacing: AppTheme.Spacing.xs) {
                        studioEnhancerDescription
                        HStack {
                            Spacer(minLength: 0)
                            studioEnhancerOpenButton
                        }
                    }
                }
            }
        }
    }

    private var studioEnhancerDescription: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("Studio Audio Enhancer & Lossless Mastering")
                .font(AppTheme.Typography.rowTitleMedium)
            Text("Restore clipped peaks, reduce noise, match EBU R128 loudness, and export 24-bit FLAC/ALAC/WAV or 320 kbps MP3.")
                .font(AppTheme.Typography.rowSubtitle)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var studioEnhancerOpenButton: some View {
        Button {
            store.stopPlayback()
            showStudioEnhancerSheet = true
        } label: {
            Label("Studio Enhance / Master...", systemImage: "wand.and.stars")
                .lineLimit(1)
        }
        .buttonStyle(.borderedProminent)
        .controlSize(.small)
        .fixedSize(horizontal: true, vertical: false)
        .disabled(store.selectedTracks.isEmpty)
        .accessibilityIdentifier("metadata.album.openStudioEnhancer")
    }

    @ViewBuilder
    private var batchToolButtons: some View {
        Button("Auto-Number") { store.autoNumberAll() }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .fixedSize(horizontal: true, vertical: false)
        Button("Parse Filename") { store.parseFilenamesForSelected() }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .fixedSize(horizontal: true, vertical: false)
        Button("Rename from Tags") { store.renameSelectedFromTags() }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .fixedSize(horizontal: true, vertical: false)
        Button("Clean Junk Tags") { store.cleanJunkTagsForSelected(applyTitleCase: applyTitleCaseOnClean) }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .fixedSize(horizontal: true, vertical: false)
        Toggle("Title Case", isOn: $applyTitleCaseOnClean)
            .controlSize(.small)
            .fixedSize(horizontal: true, vertical: false)
    }

    // MARK: - Bottom Bar

    @ViewBuilder
    private var bottomStatusView: some View {
        if store.isBusy {
            HStack(spacing: AppTheme.Spacing.xs) {
                ProgressView().controlSize(.small)
                Text("Writing audio tags losslessly...")
                    .font(AppTheme.Typography.rowSubtitle)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .accessibilityIdentifier("metadata.album.statusBusy")
        } else if let err = store.errorMessage {
            Label(err, systemImage: "xmark.octagon.fill")
                .font(AppTheme.Typography.rowSubtitle)
                .foregroundStyle(AppTheme.Colors.error)
                .lineLimit(1)
                .truncationMode(.tail)
                .accessibilityIdentifier("metadata.album.statusError")
        } else if store.dirtyTracksCount > 0 {
            let dirtyText = store.dirtyTracksCount == 1
                ? String(localized: "1 track has unsaved tag edits")
                : String(localized: "\(store.dirtyTracksCount) tracks have unsaved tag edits")
            HStack(spacing: AppTheme.Spacing.xs) {
                Circle()
                    .fill(AppTheme.Colors.warning)
                    .frame(width: 7, height: 7)
                Text(dirtyText)
                    .font(AppTheme.Typography.rowSubtitle.weight(.medium))
                    .foregroundStyle(AppTheme.Colors.warning)
                    .lineLimit(1)
                if let msg = store.statusMessage {
                    Text("· \(msg)")
                        .font(AppTheme.Typography.rowSubtitle)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
            }
            .accessibilityIdentifier("metadata.album.statusDirty")
        } else if let msg = store.statusMessage {
            Label(msg, systemImage: "checkmark.circle.fill")
                .font(AppTheme.Typography.rowSubtitle)
                .foregroundStyle(AppTheme.Colors.success)
                .lineLimit(1)
                .truncationMode(.tail)
                .accessibilityIdentifier("metadata.album.statusSuccess")
        } else {
            Text("All tags up to date")
                .font(AppTheme.Typography.rowSubtitle)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .accessibilityIdentifier("metadata.album.statusClean")
        }
    }

    private var bottomSaveButtons: some View {
        HStack(spacing: AppTheme.Spacing.sm) {
            Button("Revert") {
                store.revertSelected()
            }
            .buttonStyle(.bordered)
            .controlSize(.regular)
            .fixedSize(horizontal: true, vertical: false)
            .disabled(store.selectedDirtyCount == 0 || store.isBusy)

            Button("Save Selected") {
                Task { await store.saveSelected() }
            }
            .buttonStyle(.bordered)
            .controlSize(.regular)
            .fixedSize(horizontal: true, vertical: false)
            .disabled(store.selectedDirtyCount == 0 || store.isBusy)
            .accessibilityIdentifier("metadata.album.saveSelected")

            Button("Save All") {
                Task { await store.saveAll() }
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.regular)
            .fixedSize(horizontal: true, vertical: false)
            .disabled(store.dirtyTracksCount == 0 || store.isBusy)
            .keyboardShortcut("s", modifiers: .command)
            .accessibilityIdentifier("metadata.album.saveAll")
        }
    }

    // MARK: - Field Helpers

    @ViewBuilder
    private func multiStringRow(
        label: String,
        state: AudioMultiFieldState<String>,
        placeholder: String,
        identifier: String,
        onCommitChange: @escaping (String) -> Void
    ) -> some View {
        let effectivePrompt = state.isMultiple ? String(localized: "<Multiple Values>") : placeholder
        let binding = Binding<String>(
            get: { state.uniformValue ?? "" },
            set: { newValue in
                if state.isMultiple && newValue.isEmpty {
                    return
                }
                onCommitChange(newValue)
            }
        )
        HStack(spacing: AppTheme.Spacing.sm) {
            Text(label)
                .font(AppTheme.Typography.rowSubtitle)
                .foregroundStyle(.secondary)
                .frame(width: 98, alignment: .trailing)
                .lineLimit(1)
                .truncationMode(.tail)

            TextField(effectivePrompt, text: binding)
                .textFieldStyle(.roundedBorder)
                .accessibilityLabel(label)
                .accessibilityIdentifier(identifier)
        }
    }

    @ViewBuilder
    private func pairIntRow(
        label: String,
        numState: AudioMultiFieldState<Int?>,
        totState: AudioMultiFieldState<Int?>,
        onNumChange: @escaping (Int?) -> Void,
        onTotChange: @escaping (Int?) -> Void
    ) -> some View {
        HStack(spacing: AppTheme.Spacing.xs) {
            Text(label)
                .font(AppTheme.Typography.rowSubtitle)
                .foregroundStyle(.secondary)
                .frame(width: 98, alignment: .trailing)
                .lineLimit(1)

            TextField(
                numState.isMultiple ? "<Multi>" : "#",
                text: Binding<String>(
                    get: {
                        if case .uniform(let val) = numState, let v = val { return "\(v)" }
                        return ""
                    },
                    set: { text in
                        let trimmed = text.trimmingCharacters(in: .whitespaces)
                        if trimmed.isEmpty { onNumChange(nil) }
                        else if let v = Int(trimmed) { onNumChange(v) }
                    }
                )
            )
            .textFieldStyle(.roundedBorder)
            .frame(width: 54)

            Text("/")
                .foregroundStyle(.secondary)

            TextField(
                totState.isMultiple ? "<Multi>" : "Total",
                text: Binding<String>(
                    get: {
                        if case .uniform(let val) = totState, let v = val { return "\(v)" }
                        return ""
                    },
                    set: { text in
                        let trimmed = text.trimmingCharacters(in: .whitespaces)
                        if trimmed.isEmpty { onTotChange(nil) }
                        else if let v = Int(trimmed) { onTotChange(v) }
                    }
                )
            )
            .textFieldStyle(.roundedBorder)
            .frame(width: 54)

            Spacer(minLength: 0)
        }
    }

    @ViewBuilder
    private func optionalIntRow(
        label: String,
        state: AudioMultiFieldState<Int?>,
        placeholder: String,
        onChange: @escaping (Int?) -> Void
    ) -> some View {
        HStack(spacing: AppTheme.Spacing.sm) {
            Text(label)
                .font(AppTheme.Typography.rowSubtitle)
                .foregroundStyle(.secondary)
                .frame(width: 98, alignment: .trailing)
                .lineLimit(1)

            TextField(
                state.isMultiple ? String(localized: "<Multiple Values>") : placeholder,
                text: Binding<String>(
                    get: {
                        if case .uniform(let val) = state, let v = val { return "\(v)" }
                        return ""
                    },
                    set: { text in
                        let trimmed = text.trimmingCharacters(in: .whitespaces)
                        if trimmed.isEmpty { onChange(nil) }
                        else if let v = Int(trimmed) { onChange(v) }
                    }
                )
            )
            .textFieldStyle(.roundedBorder)
        }
    }

    // MARK: - File Panels & Clipboard

    private func chooseAudioFilesOrFolder() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.prompt = String(localized: "Add Tracks")
        if panel.runModal() == .OK, !panel.urls.isEmpty {
            Task {
                await store.loadURLs(panel.urls, replace: false)
            }
        }
    }

    private func chooseArtworkFile() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.jpeg, .png, .heic, .webP]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.prompt = String(localized: "Select Cover")
        if panel.runModal() == .OK, let url = panel.url, let data = try? Data(contentsOf: url) {
            applyArtworkData(data)
        }
    }

    private func pasteArtworkFromClipboard() {
        let pb = NSPasteboard.general
        if let data = pb.data(forType: .png) ?? pb.data(forType: .tiff) {
            applyArtworkData(data)
        } else if let img = NSImage(pasteboard: pb), let tiff = img.tiffRepresentation {
            applyArtworkData(tiff)
        }
    }

    private func handleArtworkDrop(_ providers: [NSItemProvider]) {
        guard let provider = providers.first else { return }
        if provider.hasItemConformingToTypeIdentifier(UTType.image.identifier) {
            _ = provider.loadDataRepresentation(forTypeIdentifier: UTType.image.identifier) { data, _ in
                guard let data else { return }
                Task { @MainActor in
                    applyArtworkData(data)
                }
            }
        } else {
            Task { @MainActor in
                if let url = await AudioAlbumStudioStore.loadFileURL(from: provider),
                   let data = try? Data(contentsOf: url) {
                    applyArtworkData(data)
                }
            }
        }
    }

    private func applyArtworkData(_ data: Data) {
        do {
            let payload = try AudioArtworkHelper.makePayload(from: data)
            var p = AudioTagBatchPatch()
            p.artwork = .set(payload)
            store.applyPatchToSelected(p)
        } catch {
            store.errorMessage = error.localizedDescription
        }
    }

    private func optimizeArtworkForSelected(payload: AudioArtworkPayload) {
        do {
            let optimized = try AudioArtworkHelper.optimizeForSpotify(data: payload.data)
            var p = AudioTagBatchPatch()
            p.artwork = .set(optimized)
            store.applyPatchToSelected(p)
            store.statusMessage = String(localized: "Optimized artwork to \(optimized.info.summaryBadge).")
        } catch {
            store.errorMessage = error.localizedDescription
        }
    }

    private func exportArtwork(payload: AudioArtworkPayload) {
        let panel = NSSavePanel()
        let ext = payload.info.format == "PNG" ? "png" : "jpg"
        panel.nameFieldStringValue = "cover.\(ext)"
        panel.canCreateDirectories = true
        if panel.runModal() == .OK, let url = panel.url {
            do {
                try AudioArtworkHelper.exportArtwork(payload, to: url)
                store.statusMessage = String(localized: "Exported cover artwork to \(url.lastPathComponent).")
            } catch {
                store.errorMessage = error.localizedDescription
            }
        }
    }

    private func importLyricsFile() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.plainText]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        if panel.runModal() == .OK, let url = panel.url {
            do {
                let text = try AudioLyricsFileHelper.importLyrics(from: url)
                var p = AudioTagBatchPatch()
                p.lyrics = .set(text)
                store.applyPatchToSelected(p)
                store.statusMessage = String(localized: "Imported lyrics from \(url.lastPathComponent).")
            } catch {
                store.errorMessage = error.localizedDescription
            }
        }
    }

    private func exportLyricsFile(summary: AudioTagMultiSelectionSummary) {
        guard let lyrics = summary.lyrics.uniformValue, !lyrics.isEmpty else { return }
        let panel = NSSavePanel()
        let stem = store.primarySelectedTrack?.displayTitle ?? "lyrics"
        panel.nameFieldStringValue = "\(stem).lrc"
        panel.canCreateDirectories = true
        if panel.runModal() == .OK, let url = panel.url {
            do {
                try AudioLyricsFileHelper.exportLyrics(lyrics, to: url)
                store.statusMessage = String(localized: "Exported lyrics to \(url.lastPathComponent).")
            } catch {
                store.errorMessage = error.localizedDescription
            }
        }
    }
}
