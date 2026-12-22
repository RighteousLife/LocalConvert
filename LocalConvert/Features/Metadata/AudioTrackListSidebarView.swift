import SwiftUI
import AppKit
import UniformTypeIdentifiers

/// Left-pane multi-track list for the Multi-Track Album Metadata Studio.
struct AudioTrackListSidebarView: View {
    @ObservedObject var store: AudioAlbumStudioStore
    let onAddFilesOrFolder: () -> Void
    @State private var isDropTargeted = false

    var body: some View {
        VStack(spacing: 0) {
            // Header toolbar
            HStack(spacing: AppTheme.Spacing.xs) {
                Text(store.tracks.isEmpty ? String(localized: "Album Tracks") : String(localized: "Tracks (\(store.tracks.count))"))
                    .font(AppTheme.Typography.sectionHeader)
                    .lineLimit(1)

                if store.dirtyTracksCount > 0 {
                    AppStatusBadge(
                        text: "\(store.dirtyTracksCount)",
                        tint: AppTheme.Colors.warning,
                        style: .rounded
                    )
                    .help(
                        store.dirtyTracksCount == 1
                            ? String(localized: "1 track has unsaved tag edits")
                            : String(localized: "\(store.dirtyTracksCount) tracks have unsaved tag edits")
                    )
                    .accessibilityIdentifier("metadata.album.sidebarDirtyCount")
                }

                Spacer(minLength: 0)

                Button {
                    onAddFilesOrFolder()
                } label: {
                    Image(systemName: "plus")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .help("Add audio files or album folder")
                .accessibilityLabel("Add audio files or folder")
                .accessibilityIdentifier("metadata.album.addTracks")

                if !store.tracks.isEmpty {
                    Menu {
                        Button("Select All") {
                            store.selectAll()
                        }

                        Button("Remove Selected", role: .destructive) {
                            store.removeSelectedTracks()
                        }
                        .disabled(store.selectedIDs.isEmpty)

                        Divider()

                        Button("Clear All Tracks", role: .destructive) {
                            store.clearAllTracks()
                        }
                    } label: {
                        Image(systemName: "ellipsis.circle")
                    }
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.hidden)
                    .fixedSize(horizontal: true, vertical: false)
                    .accessibilityLabel("Track list actions")
                    .accessibilityIdentifier("metadata.album.listMenu")
                }
            }
            .padding(.horizontal, AppTheme.Spacing.md)
            .padding(.vertical, AppTheme.Spacing.sm)
            .background(AppTheme.Colors.subtleSurface)

            AppDivider()

            // Track list with multi-selection & reorder
            List(selection: $store.selectedIDs) {
                ForEach(store.tracks) { track in
                    trackRow(track)
                        .tag(track.id)
                        .contentShape(Rectangle())
                        .onTapGesture {
                            handleRowTap(track.id)
                        }
                        .accessibilityAddTraits(.isButton)
                        .accessibilityAction {
                            handleRowTap(track.id)
                        }
                }
                .onMove { indices, newOffset in
                    store.moveTracks(fromOffsets: indices, toOffset: newOffset)
                }
            }
            .listStyle(.sidebar)
            .onDrop(of: [.fileURL], isTargeted: $isDropTargeted) { providers in
                store.handleDropProviders(providers)
                return true
            }
            .overlay {
                if isDropTargeted {
                    RoundedRectangle(cornerRadius: AppTheme.Radius.sm)
                        .strokeBorder(AppTheme.Colors.accent, lineWidth: 2)
                        .padding(4)
                        .allowsHitTesting(false)
                }
            }

            // Hidden keyboard navigation helpers (⌘↑, ⌘↓); ⌘A is guarded against active text fields.
            HStack(spacing: 0) {
                Button("") { store.selectAdjacentTrack(delta: -1) }
                    .keyboardShortcut(.upArrow, modifiers: .command)
                Button("") { store.selectAdjacentTrack(delta: 1) }
                    .keyboardShortcut(.downArrow, modifiers: .command)
            }
            .frame(width: 0, height: 0)
            .opacity(0)
            .accessibilityHidden(true)
        }
        .background(
            AudioTrackListSelectAllKeyMonitor(
                hasTracks: !store.tracks.isEmpty,
                onSelectAll: { store.selectAll() }
            )
            .allowsHitTesting(false)
        )
        .appSecondarySidebarSurface()
    }

    private func handleRowTap(_ id: UUID) {
        let flags = NSApp.currentEvent?.modifierFlags ?? []
        if flags.contains(.command) {
            if store.selectedIDs.contains(id) {
                if store.selectedIDs.count > 1 {
                    store.selectedIDs.remove(id)
                }
            } else {
                store.selectedIDs.insert(id)
            }
        } else if flags.contains(.shift),
                  let anchorID = store.lastClickedID ?? store.selectedIDs.first,
                  let anchorIdx = store.tracks.firstIndex(where: { $0.id == anchorID }),
                  let targetIdx = store.tracks.firstIndex(where: { $0.id == id }) {
            let low = min(anchorIdx, targetIdx)
            let high = max(anchorIdx, targetIdx)
            store.selectedIDs = Set(store.tracks[low...high].map(\.id))
        } else {
            store.selectedIDs = [id]
            store.lastClickedID = id
        }
    }

    @ViewBuilder
    private func trackRow(_ track: AudioAlbumTrackItem) -> some View {
        let isPlaying = (store.playingTrackID == track.id)

        HStack(spacing: AppTheme.Spacing.xs + 2) {
            // Inline Play/Pause button over or beside mini artwork
            ZStack {
                if let img = track.draftTags.artwork?.nsImage {
                    Image(nsImage: img)
                        .resizable()
                        .aspectRatio(contentMode: .fill)
                        .frame(width: 28, height: 28)
                        .clipShape(RoundedRectangle(cornerRadius: AppTheme.Radius.xs))
                } else {
                    RoundedRectangle(cornerRadius: AppTheme.Radius.xs)
                        .fill(AppTheme.Colors.neutralTint)
                        .frame(width: 28, height: 28)
                        .overlay {
                            Image(systemName: "music.note")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                }
            }

            // Track # + Title/Filename + Format
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 4) {
                    if let num = track.draftTags.trackNumber {
                        Text(String(format: "%02d", num))
                            .font(AppTheme.Typography.monoCaption)
                            .foregroundStyle(.secondary)
                    }
                    Text(track.displayTitle)
                        .font(AppTheme.Typography.rowTitleMedium)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }

                HStack(spacing: 4) {
                    Text(track.formatLabel)
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 4)
                        .padding(.vertical, 1)
                        .background(AppTheme.Colors.neutralTint)
                        .clipShape(RoundedRectangle(cornerRadius: 3))

                    if let level = track.spotifyReport?.level {
                        Circle()
                            .fill(spotifyDotColor(for: level))
                            .frame(width: 6, height: 6)
                            .help(level.rawValue)
                    }

                    if track.isDirty {
                        Text("●")
                            .font(.system(size: 8))
                            .foregroundStyle(AppTheme.Colors.accent)
                            .help("Unsaved tag edits")
                    }
                }
            }

            Spacer(minLength: 2)

            Button {
                store.togglePlay(track: track)
            } label: {
                Image(systemName: isPlaying ? "pause.circle.fill" : "play.circle")
                    .font(.system(size: 15))
                    .foregroundStyle(isPlaying ? AppTheme.Colors.accent : .secondary)
            }
            .buttonStyle(.plain)
            .help(isPlaying ? "Pause preview" : "Play preview")
            .accessibilityLabel(isPlaying ? "Pause \(track.displayTitle)" : "Play \(track.displayTitle)")
            .accessibilityIdentifier("metadata.album.play.\(track.url.lastPathComponent)")
        }
        .padding(.vertical, 3)
    }

    private func spotifyDotColor(for level: SpotifyCompatibilityLevel) -> Color {
        switch level {
        case .ready: return AppTheme.Colors.success
        case .warnings: return AppTheme.Colors.warning
        case .incompatible: return AppTheme.Colors.error
        }
    }
}

/// Text-responder-guarded ⌘A handler for `AudioTrackListSidebarView` so editable metadata text fields
/// retain native Select All without shortcut collisions (AUD-013).
private struct AudioTrackListSelectAllKeyMonitor: NSViewRepresentable {
    let hasTracks: Bool
    let onSelectAll: () -> Void

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        context.coordinator.hostView = view
        context.coordinator.hasTracks = hasTracks
        context.coordinator.onSelectAll = onSelectAll
        context.coordinator.install()
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        context.coordinator.hostView = nsView
        context.coordinator.hasTracks = hasTracks
        context.coordinator.onSelectAll = onSelectAll
    }

    static func dismantleNSView(_ nsView: NSView, coordinator: Coordinator) {
        coordinator.uninstall()
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    @MainActor
    final class Coordinator {
        weak var hostView: NSView?
        var hasTracks = false
        var onSelectAll: () -> Void = {}
        private var monitor: Any?

        func install() {
            guard monitor == nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard let self,
                      let hostWindow = self.hostView?.window,
                      event.window === hostWindow,
                      hostWindow.isKeyWindow else {
                    return event
                }
                let mods = event.modifierFlags.intersection([.command, .option, .control, .shift])
                guard mods == .command,
                      event.charactersIgnoringModifiers?.lowercased() == "a" else {
                    return event
                }
                let isTextActive = MediaShortcutGuard.isTextInputResponderActive(in: hostWindow)
                guard MediaShortcutGuard.shouldDispatchTrackListSelectAll(
                    isTextInputActive: isTextActive,
                    hasTracks: self.hasTracks
                ) else {
                    return event
                }
                self.onSelectAll()
                return nil
            }
        }

        func uninstall() {
            if let monitor {
                NSEvent.removeMonitor(monitor)
                self.monitor = nil
            }
        }
    }
}
