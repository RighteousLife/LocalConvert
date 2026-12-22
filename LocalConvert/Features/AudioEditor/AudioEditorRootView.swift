import SwiftUI
import UniformTypeIdentifiers
import AppKit

struct AudioEditorRootView: View {
    @ObservedObject var store: AudioEditorStore
    var isEmbeddedInAudioWorkspace: Bool = false
    var externalInspectorToggleToken: UInt64 = 0
    var undoCoordinator: UndoRedoCoordinator = .shared
    var undoMenu: UndoMenuController = .shared
    @State private var timelineViewportWidth: Double = 720
    @State private var showInspector = true
    private enum ToolbarWidthTier: Equatable {
        case compact        // < 760
        case narrow         // 760..<850
        case withDelete     // 850..<1020
        case withClipboard  // 1020..<1240
        case withClipOps    // 1240..<1400
        case full           // >= 1400

        static func forWidth(_ width: CGFloat) -> ToolbarWidthTier {
            if width >= 1400 { return .full }
            if width >= 1240 { return .withClipOps }
            if width >= 1020 { return .withClipboard }
            if width >= 850 { return .withDelete }
            if width >= 760 { return .narrow }
            return .compact
        }

        var showDeleteCluster: Bool {
            switch self {
            case .withDelete, .withClipboard, .withClipOps, .full: return true
            case .compact, .narrow: return false
            }
        }
        var showClipboardCluster: Bool {
            switch self {
            case .withClipboard, .withClipOps, .full: return true
            default: return false
            }
        }
        var showClipOpsCluster: Bool { self == .withClipOps || self == .full }
        var showNudgeCluster: Bool { self == .full }
        var projectMenuMaxWidth: CGFloat { self == .compact ? 128 : 185 }
    }

    @State private var toolbarTier: ToolbarWidthTier = .narrow

    var body: some View {
        VStack(spacing: 0) {
            // Project & Editing Toolbar
            projectAndEditToolbar

            Divider()

            // Autosave Recovery Banner
            if let snap = store.recoverableAutosave {
                HStack(spacing: AppTheme.Spacing.sm) {
                    Image(systemName: "arrow.clockwise.circle.fill")
                        .foregroundStyle(AppTheme.Colors.warning)
                    Text("Unsaved session found for \"\(snap.project.name)\" (\(snap.savedAt.formatted(date: .abbreviated, time: .shortened))).")
                        .font(AppTheme.Typography.caption)
                    Spacer()
                    Button("Recover") {
                        store.restoreRecoverableAutosave()
                    }
                    .controlSize(.small)
                    .buttonStyle(.borderedProminent)
                    .fixedSize(horizontal: true, vertical: false)
                    Button("Dismiss") {
                        store.discardRecoverableAutosave()
                    }
                    .controlSize(.small)
                    .fixedSize(horizontal: true, vertical: false)
                }
                .padding(.horizontal, AppTheme.Spacing.md)
                .padding(.vertical, 6)
                .background(AppTheme.Colors.warningTint)
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("audioworkspace.editor.recovery_banner")
            }

            // Missing-Source Warning Banner
            if !store.missingAssets.isEmpty {
                HStack(spacing: AppTheme.Spacing.sm) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(AppTheme.Colors.error)
                    Text("\(store.missingAssets.count) source audio file(s) missing.")
                        .font(AppTheme.Typography.caption)
                    Spacer()
                    Button("Relink Missing Files...") {
                        store.showMissingRelinkSheet = true
                    }
                    .controlSize(.small)
                    .fixedSize(horizontal: true, vertical: false)
                    .accessibilityIdentifier("audioworkspace.editor.missing_relink_button")
                }
                .padding(.horizontal, AppTheme.Spacing.md)
                .padding(.vertical, 6)
                .background(AppTheme.Colors.errorTint)
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("audioworkspace.editor.missing_banner")
            }

            // Transport Bar
            TransportBarView(store: store, timelineViewportWidth: timelineViewportWidth)

            Divider()

            // Main Workspace: Timeline + Collapsible Inspector
            if store.project.tracks.allSatisfy({ $0.clips.isEmpty }) && store.project.tracks.count <= 1 {
                ZStack {
                    MultitrackTimelineView(store: store, viewportWidth: $timelineViewportWidth)
                    // Empty-state prompt lives strictly inside the lane area (right of the fixed
                    // track-header column and below the ruler + Track 1 lane) so it never overlaps
                    // the Track 1 / M / S controls or the time ruler.
                    HStack(spacing: 0) {
                        Color.clear
                            .frame(width: MultitrackTimelineView.headerColumnWidth)
                            .allowsHitTesting(false)
                        emptyTimelinePrompt
                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                            .padding(.top, MultitrackTimelineView.rulerHeight + MultitrackTimelineView.laneRowHeight + AppTheme.Spacing.md)
                            .padding(.horizontal, AppTheme.Spacing.md)
                    }
                }
            } else {
                HStack(spacing: 0) {
                    MultitrackTimelineView(store: store, viewportWidth: $timelineViewportWidth)
                    if showInspector {
                        Divider()
                        AudioEditorInspectorView(store: store)
                    }
                }
            }

            // Footer Status Bar
            if let status = store.playbackEngine.lastError ?? store.errorMessage ?? store.statusMessage {
                Divider()
                HStack {
                    Text(status)
                        .font(AppTheme.Typography.caption)
                        .foregroundStyle(store.errorMessage != nil || store.playbackEngine.lastError != nil ? AppTheme.Colors.error : .secondary)
                    Spacer()
                    if store.errorMessage != nil || store.playbackEngine.lastError != nil {
                        Button("Clear") {
                            store.errorMessage = nil
                            store.playbackEngine.lastError = nil
                        }
                        .controlSize(.mini)
                    }
                }
                .padding(.horizontal, AppTheme.Spacing.md)
                .padding(.vertical, 4)
                .background(AppTheme.Colors.subtleSurface)
            }
        }
        .onAppear { store.setEditorFocused(true) }
        .onDisappear { store.setEditorFocused(false) }
        .onChange(of: externalInspectorToggleToken) { _, _ in
            showInspector.toggle()
        }
        .sheet(isPresented: $store.showExportSheet) {
            AudioEditorExportSheet(store: store)
                .appPreferredColorScheme()
        }
        .sheet(isPresented: $store.showMissingRelinkSheet) {
            MissingSourceRelinkSheet(store: store)
                .appPreferredColorScheme()
        }
        .background(
            Group {
                if !isEmbeddedInAudioWorkspace {
                    AudioEditorKeyMonitor(
                        store: store,
                        viewportWidth: timelineViewportWidth,
                        undoCoordinator: undoCoordinator,
                        undoMenu: undoMenu,
                        onToggleInspector: { showInspector.toggle() }
                    )
                }
            }
        )
    }

    // MARK: - Empty Timeline Prompt

    private var emptyTimelinePrompt: some View {
        HStack(spacing: AppTheme.Spacing.md) {
            Image(systemName: "waveform.path.ecg.rectangle")
                .font(.system(size: 26))
                .foregroundStyle(.secondary)

            VStack(alignment: .leading, spacing: 2) {
                Text("Drop Audio Files onto the Timeline or Import to Start Editing")
                    .font(AppTheme.Typography.cardTitle)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                Text("Non-destructive multitrack editing: original files are never modified.")
                    .font(AppTheme.Typography.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            Button("Import Audio Files...") {
                openAudioImportPanel()
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.small)
            .fixedSize(horizontal: true, vertical: false)
            .accessibilityIdentifier("audioworkspace.editor.empty_import_button")
        }
        .padding(AppTheme.Spacing.md)
        .frame(maxWidth: 520)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: AppTheme.Radius.md))
        .overlay(
            RoundedRectangle(cornerRadius: AppTheme.Radius.md)
                .strokeBorder(AppTheme.Colors.cardBorder, lineWidth: 1)
        )
    }

    // MARK: - Top Toolbar

    private var projectAndEditToolbar: some View {
        let showDeleteCluster = toolbarTier.showDeleteCluster
        let showClipboardCluster = toolbarTier.showClipboardCluster
        let showClipOpsCluster = toolbarTier.showClipOpsCluster
        let showNudgeCluster = toolbarTier.showNudgeCluster
        let showOverflowMenu = !showNudgeCluster

        return HStack(spacing: AppTheme.Spacing.sm) {
            HStack(spacing: AppTheme.Spacing.xs + 2) {
                // Project Actions
                Menu {
                    Button("New Project") { store.newProject() }
                    Button("Open Project...") { openProjectPanel() }
                    Divider()
                    Button("Save Project") { saveProject(saveAs: false) }
                    Button("Save Project As...") { saveProject(saveAs: true) }
                    Button("Save Self-Contained Package...") { savePackagePanel() }
                } label: {
                    Label(store.project.name + (store.isDirty ? " •" : ""), systemImage: "folder")
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                .menuStyle(.borderlessButton)
                .controlSize(.small)
                .frame(maxWidth: toolbarTier.projectMenuMaxWidth, alignment: .leading)
                .accessibilityIdentifier("audioworkspace.editor.project_menu")

                Button {
                    openAudioImportPanel()
                } label: {
                    Label("Import Audio", systemImage: "plus.circle")
                        .lineLimit(1)
                }
                .controlSize(.small)
                .fixedSize(horizontal: true, vertical: false)
                .accessibilityIdentifier("audioworkspace.editor.import_audio")

                Divider().frame(height: 18)

                // Primary Editing Operations (always inline)
                Button {
                    store.splitAtPlayhead()
                } label: {
                    Label("Split", systemImage: "scissors")
                        .lineLimit(1)
                }
                .controlSize(.small)
                .fixedSize(horizontal: true, vertical: false)
                .help("Split at Playhead (⌘E / B / S)")
                .accessibilityIdentifier("audioworkspace.editor.split")

                Button {
                    store.trimToSelection()
                } label: {
                    Label("Trim", systemImage: "crop")
                        .lineLimit(1)
                }
                .controlSize(.small)
                .fixedSize(horizontal: true, vertical: false)
                .disabled(store.timeline.selectionRange == nil)
                .help("Trim to Selection (⌘T)")
                .accessibilityIdentifier("audioworkspace.editor.trim")

                if showClipboardCluster {
                    Button {
                        store.copySelectedClips()
                    } label: {
                        Image(systemName: "doc.on.doc")
                    }
                    .controlSize(.small)
                    .fixedSize()
                    .disabled(store.selectedClipIDs.isEmpty)
                    .help("Copy Selected Clips")
                    .accessibilityLabel(String(localized: "Copy Selected Clips"))

                    Button {
                        store.cutSelectedClips()
                    } label: {
                        Image(systemName: "scissors.badge.ellipsis")
                    }
                    .controlSize(.small)
                    .fixedSize()
                    .disabled(store.selectedClipIDs.isEmpty)
                    .help("Cut Selected Clips")
                    .accessibilityLabel(String(localized: "Cut Selected Clips"))

                    Button {
                        store.pasteAtPlayhead()
                    } label: {
                        Image(systemName: "doc.on.clipboard")
                    }
                    .controlSize(.small)
                    .fixedSize()
                    .disabled(store.clipboard.isEmpty)
                    .help("Paste at Playhead")
                    .accessibilityLabel(String(localized: "Paste at Playhead"))

                    Button {
                        store.duplicateSelectedClips()
                    } label: {
                        Image(systemName: "plus.square.on.square")
                    }
                    .controlSize(.small)
                    .fixedSize()
                    .disabled(store.selectedClipIDs.isEmpty)
                    .help("Duplicate Selected Clips")
                    .accessibilityLabel(String(localized: "Duplicate Selected Clips"))
                }

                if showClipOpsCluster {
                    Button {
                        store.consolidateSelectedClips()
                    } label: {
                        Label("Consolidate", systemImage: "rectangle.compress.vertical")
                            .lineLimit(1)
                    }
                    .controlSize(.small)
                    .fixedSize(horizontal: true, vertical: false)
                    .disabled(store.selectedClipIDs.count < 2)
                    .help("Consolidate Adjacent Clips")

                    Button {
                        store.insertSilence(duration: 1.0)
                    } label: {
                        Label("Silence", systemImage: "waveform.path.badge.minus")
                            .lineLimit(1)
                    }
                    .controlSize(.small)
                    .fixedSize(horizontal: true, vertical: false)
                    .help("Insert 1s Silence at Playhead")

                    Button {
                        _ = store.addMarkerAtPlayhead()
                    } label: {
                        Label("Marker", systemImage: "bookmark.fill")
                            .lineLimit(1)
                    }
                    .controlSize(.small)
                    .fixedSize(horizontal: true, vertical: false)
                    .help("Add Marker at Playhead (M)")
                    .accessibilityLabel("Add Marker at Playhead")
                }

                if showNudgeCluster {
                    Divider().frame(height: 18)

                    HStack(spacing: 2) {
                        Button {
                            store.nudgeSelectedClips(direction: -1)
                        } label: {
                            Image(systemName: "chevron.left")
                        }
                        .controlSize(.small)
                        .fixedSize()
                        .disabled(store.selectedClipIDs.isEmpty)
                        .help("Nudge Left")
                        .accessibilityLabel(String(localized: "Nudge Left"))

                        Picker("", selection: $store.nudgeIncrement) {
                            Text("10ms").tag(0.01)
                            Text("50ms").tag(0.05)
                            Text("100ms").tag(0.1)
                            Text("500ms").tag(0.5)
                            Text("1s").tag(1.0)
                        }
                        .controlSize(.small)
                        .frame(width: 68)
                        .labelsHidden()

                        Button {
                            store.nudgeSelectedClips(direction: 1)
                        } label: {
                            Image(systemName: "chevron.right")
                        }
                        .controlSize(.small)
                        .fixedSize()
                        .disabled(store.selectedClipIDs.isEmpty)
                        .help("Nudge Right")
                        .accessibilityLabel(String(localized: "Nudge Right"))
                    }
                    .fixedSize(horizontal: true, vertical: false)
                }

                if showDeleteCluster {
                    Divider().frame(height: 18)

                    Button {
                        store.deleteSelectionOrClips(ripple: false)
                    } label: {
                        Image(systemName: "trash")
                    }
                    .controlSize(.small)
                    .fixedSize()
                    .disabled(store.selectedClipIDs.isEmpty && store.timeline.selectionRange == nil)
                    .help("Delete Selection / Clips (Delete)")
                    .accessibilityLabel("Delete Selection or Clips")
                    .accessibilityIdentifier("audioworkspace.editor.delete")

                    Button {
                        store.deleteSelectionOrClips(ripple: true)
                    } label: {
                        Label("Ripple Delete", systemImage: "arrow.left.to.line")
                            .lineLimit(1)
                    }
                    .controlSize(.small)
                    .fixedSize(horizontal: true, vertical: false)
                    .disabled(store.selectedClipIDs.isEmpty && store.timeline.selectionRange == nil)
                    .help("Ripple Delete (⌥Delete)")
                    .accessibilityIdentifier("audioworkspace.editor.ripple_delete")
                }

                if showOverflowMenu {
                    Menu {
                        if !showClipboardCluster {
                            Button("Copy Selected Clips") { store.copySelectedClips() }
                                .disabled(store.selectedClipIDs.isEmpty)
                            Button("Cut Selected Clips") { store.cutSelectedClips() }
                                .disabled(store.selectedClipIDs.isEmpty)
                            Button("Paste at Playhead") { store.pasteAtPlayhead() }
                                .disabled(store.clipboard.isEmpty)
                            Button("Duplicate Selected Clips") { store.duplicateSelectedClips() }
                                .disabled(store.selectedClipIDs.isEmpty)
                            Divider()
                        }
                        if !showClipOpsCluster {
                            Button("Consolidate Adjacent Clips") { store.consolidateSelectedClips() }
                                .disabled(store.selectedClipIDs.count < 2)
                            Button("Insert 1s Silence at Playhead") { store.insertSilence(duration: 1.0) }
                            Button("Add Marker at Playhead") { _ = store.addMarkerAtPlayhead() }
                            Divider()
                        }
                        if !showNudgeCluster {
                            Button("Nudge Left") { store.nudgeSelectedClips(direction: -1) }
                                .disabled(store.selectedClipIDs.isEmpty)
                            Button("Nudge Right") { store.nudgeSelectedClips(direction: 1) }
                                .disabled(store.selectedClipIDs.isEmpty)
                        }
                        if !showDeleteCluster {
                            Divider()
                            Button("Delete Selection or Clips", role: .destructive) {
                                store.deleteSelectionOrClips(ripple: false)
                            }
                            .disabled(store.selectedClipIDs.isEmpty && store.timeline.selectionRange == nil)
                            Button("Ripple Delete", role: .destructive) {
                                store.deleteSelectionOrClips(ripple: true)
                            }
                            .disabled(store.selectedClipIDs.isEmpty && store.timeline.selectionRange == nil)
                        }
                    } label: {
                        Image(systemName: "ellipsis.circle")
                    }
                    .menuStyle(.borderlessButton)
                    .controlSize(.small)
                    .fixedSize()
                    .help("More Editing Actions")
                    .accessibilityLabel("More Editing Actions")
                    .accessibilityIdentifier("audioworkspace.editor.more_menu")
                }
            }

            Spacer(minLength: AppTheme.Spacing.xs)

            Divider().frame(height: 18)

            // Pinned trailing cluster — always fully visible, never clipped at the right edge.
            HStack(spacing: AppTheme.Spacing.sm) {
                Toggle(isOn: $showInspector) {
                    Image(systemName: "sidebar.right")
                }
                .toggleStyle(.button)
                .controlSize(.small)
                .fixedSize()
                .help("Toggle Inspector (⌘I)")
                .accessibilityLabel("Toggle Editor Inspector")
                .accessibilityValue(showInspector ? "Shown" : "Hidden")
                .accessibilityIdentifier("audioworkspace.editor.inspector_toggle")

                Button {
                    store.showExportSheet = true
                } label: {
                    Label("Export...", systemImage: "square.and.arrow.up")
                        .lineLimit(1)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .fixedSize(horizontal: true, vertical: false)
                .disabled(store.project.duration <= 0)
                .accessibilityIdentifier("audioworkspace.editor.export")
            }
            .fixedSize(horizontal: true, vertical: false)
        }
        .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, AppTheme.Spacing.md)
        .padding(.vertical, 6)
        .background(AppTheme.Colors.cardBackground)
        .onGeometryChange(for: ToolbarWidthTier.self) { ToolbarWidthTier.forWidth($0.size.width) } action: { tier in
            if toolbarTier != tier {
                toolbarTier = tier
            }
        }
    }

    // MARK: - Panels

    private func openAudioImportPanel() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.allowedContentTypes = [.audio, .movie]
        if panel.runModal() == .OK {
            store.importAudioFiles(urls: panel.urls)
        }
    }

    private func openProjectPanel() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = true
        panel.allowedContentTypes = [
            UTType(filenameExtension: ProjectPersistenceService.fileExtension) ?? .json,
            UTType(filenameExtension: ProjectPersistenceService.packageExtension) ?? .folder
        ]
        if panel.runModal() == .OK, let url = panel.url {
            store.openProject(from: url)
        }
    }

    private func saveProject(saveAs: Bool) {
        if !saveAs, let existing = store.currentProjectURL {
            store.saveProject(to: existing)
            return
        }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "\(store.project.name).\(ProjectPersistenceService.fileExtension)"
        if panel.runModal() == .OK, let url = panel.url {
            store.saveProject(to: url)
        }
    }

    private func savePackagePanel() {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "\(store.project.name).\(ProjectPersistenceService.packageExtension)"
        if panel.runModal() == .OK, let url = panel.url {
            store.saveProject(to: url, selfContainedPackage: true)
        }
    }
}

// MARK: - Missing Source Relink Sheet

private struct MissingSourceRelinkSheet: View {
    @ObservedObject var store: AudioEditorStore
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.md) {
            Text("Missing Source Audio Files")
                .font(AppTheme.Typography.pageTitle)
            Text("Original audio files referenced by this project could not be found at their saved locations.")
                .font(AppTheme.Typography.caption)
                .foregroundStyle(.secondary)

            List(store.missingAssets) { asset in
                HStack {
                    VStack(alignment: .leading) {
                        Text(asset.displayName).font(AppTheme.Typography.cardTitle)
                        Text(asset.path).font(AppTheme.Typography.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("Locate...") {
                        let panel = NSOpenPanel()
                        panel.allowsMultipleSelection = false
                        panel.allowedContentTypes = [.audio, .movie]
                        if panel.runModal() == .OK, let url = panel.url {
                            store.relinkMissingAsset(assetID: asset.id, newURL: url)
                        }
                    }
                }
            }

            HStack {
                Spacer()
                Button("Done") { dismiss() }
            }
        }
        .padding(AppTheme.Spacing.lg)
        .frame(minWidth: 380, idealWidth: 480, maxWidth: 560, minHeight: 280, idealHeight: 320, maxHeight: 420)
    }
}

// MARK: - Safe Keyboard Navigation (respects active text fields)

struct AudioEditorKeyMonitor: NSViewRepresentable {
    let store: AudioEditorStore
    var viewportWidth: Double = 720
    var undoCoordinator: UndoRedoCoordinator = .shared
    var undoMenu: UndoMenuController = .shared
    var onToggleInspector: () -> Void = {}

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        context.coordinator.hostView = view
        context.coordinator.viewportWidth = viewportWidth
        context.coordinator.undoCoordinator = undoCoordinator
        context.coordinator.undoMenu = undoMenu
        context.coordinator.onToggleInspector = onToggleInspector
        context.coordinator.install()
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        context.coordinator.hostView = nsView
        context.coordinator.store = store
        context.coordinator.viewportWidth = viewportWidth
        context.coordinator.undoCoordinator = undoCoordinator
        context.coordinator.undoMenu = undoMenu
        context.coordinator.onToggleInspector = onToggleInspector
    }

    static func dismantleNSView(_ nsView: NSView, coordinator: Coordinator) {
        coordinator.uninstall()
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(
            store: store,
            viewportWidth: viewportWidth,
            undoCoordinator: undoCoordinator,
            undoMenu: undoMenu,
            onToggleInspector: onToggleInspector
        )
    }

    @MainActor
    static func shouldHandleKeyDown(
        isTextEditing: Bool,
        isModalPresented: Bool,
        eventMatchesHostWindow: Bool
    ) -> Bool {
        !isTextEditing && !isModalPresented && eventMatchesHostWindow
    }

    @MainActor
    final class Coordinator {
        var store: AudioEditorStore
        var viewportWidth: Double
        var undoCoordinator: UndoRedoCoordinator
        var undoMenu: UndoMenuController
        var onToggleInspector: () -> Void
        weak var hostView: NSView?
        private var monitor: Any?

        init(
            store: AudioEditorStore,
            viewportWidth: Double,
            undoCoordinator: UndoRedoCoordinator,
            undoMenu: UndoMenuController,
            onToggleInspector: @escaping () -> Void
        ) {
            self.store = store
            self.viewportWidth = viewportWidth
            self.undoCoordinator = undoCoordinator
            self.undoMenu = undoMenu
            self.onToggleInspector = onToggleInspector
        }

        func install() {
            monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard let self else { return event }
                let hostWindow = self.hostView?.window
                let eventMatchesHostWindow = hostWindow != nil && event.window === hostWindow && hostWindow?.isKeyWindow == true
                let isModalPresented = self.store.showExportSheet
                    || self.store.showMissingRelinkSheet
                    || self.undoCoordinator.isEditingHistoryPresented
                    || !(hostWindow?.sheets.isEmpty ?? true)
                let isTextEditing = UndoMenuController.activeEditableTextResponder(from: hostWindow?.firstResponder) != nil

                guard AudioEditorKeyMonitor.shouldHandleKeyDown(
                    isTextEditing: isTextEditing,
                    isModalPresented: isModalPresented,
                    eventMatchesHostWindow: eventMatchesHostWindow
                ) else {
                    return event
                }

                guard let action = AudioWorkspaceShortcutRouter.resolve(
                    keyCode: event.keyCode,
                    charactersIgnoringModifiers: event.charactersIgnoringModifiers,
                    modifiers: event.modifierFlags,
                    mode: .waveformEditor,
                    isTextEditing: false,
                    isModalPresented: false
                ) else {
                    return event
                }

                switch action {
                case .togglePlayPause:
                    self.store.togglePlayPause()
                case .splitAtPlayhead:
                    self.store.splitAtPlayhead()
                case .trimToSelection:
                    self.store.trimToSelection()
                case .deleteSelection:
                    self.store.deleteSelectionOrClips(ripple: false)
                case .rippleDeleteSelection:
                    self.store.deleteSelectionOrClips(ripple: true)
                case .zoomIn:
                    self.store.zoomIn(viewportWidth: self.viewportWidth)
                case .zoomOut:
                    self.store.zoomOut(viewportWidth: self.viewportWidth)
                case .zoomFit:
                    self.store.fitProjectToWindow(viewportWidth: self.viewportWidth)
                case .toggleInspector:
                    self.onToggleInspector()
                case .stepPlayheadLeft:
                    self.store.skip(by: -1.0)
                case .stepPlayheadRight:
                    self.store.skip(by: 1.0)
                case .nudgeLeft:
                    self.store.nudgeSelectedClips(direction: -1)
                case .nudgeRight:
                    self.store.nudgeSelectedClips(direction: 1)
                case .toggleLoop:
                    self.store.toggleLoopSelection()
                case .addMarker:
                    _ = self.store.addMarkerAtPlayhead()
                case .returnToBeginning:
                    self.store.returnToBeginning()
                case .undo:
                    self.undoMenu.performUndo()
                case .redo:
                    self.undoMenu.performRedo()
                case .focusSearch, .previousTrack, .nextTrack:
                    return event
                }
                return nil
            }
        }

        func uninstall() {
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
        }
    }
}
