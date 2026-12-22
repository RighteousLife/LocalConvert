import SwiftUI
import AppKit

// MARK: - Automation Pipelines Studio & Step Editor

struct PipelinesWorkspaceView: View {
    @ObservedObject var pipelineManager = PipelineManager.shared
    @EnvironmentObject var appState: AppState

    @State private var runStatusMessage: (text: String, isError: Bool, outputURLs: [URL])?
    @State private var isRunningPipeline: Bool = false
    @State private var runningProgressText: String = ""
    @State private var activeRunTask: Task<Void, Never>?
    @State private var pipelineToDelete: AutomationPipeline?
    @State private var showDeleteAlert: Bool = false

    private var selectedPipeline: AutomationPipeline? {
        if let id = pipelineManager.selectedPipelineID,
           let matched = pipelineManager.pipeline(id: id) {
            return matched
        }
        return pipelineManager.pipelines.first
    }

    var body: some View {
        HSplitView {
            pipelineListColumn
                .frame(
                    minWidth: AppTheme.Layout.toolboxSidebarMin,
                    idealWidth: AppTheme.Layout.toolboxSidebarIdeal,
                    maxWidth: AppTheme.Layout.toolboxSidebarMax
                )
                .appSecondarySidebarSurface()

            Group {
                if let pipeline = selectedPipeline {
                    PipelineDetailEditorView(
                        pipeline: pipeline,
                        isRunning: isRunningPipeline,
                        runningProgressText: runningProgressText,
                        runStatusMessage: $runStatusMessage,
                        onSave: { updated in
                            pipelineManager.save(updated)
                        },
                        onTogglePin: {
                            pipelineManager.togglePinForQuickActions(id: pipeline.id)
                        },
                        onDuplicate: {
                            _ = pipelineManager.duplicate(id: pipeline.id)
                        },
                        onDelete: {
                            pipelineToDelete = pipeline
                            showDeleteAlert = true
                        },
                        onRunOnFiles: {
                            runPipelineOnSelectedFiles(pipeline)
                        },
                        onExport: {
                            _ = WorkflowShareCoordinator.presentExportPipelinePanel(for: pipeline, appState: appState)
                        },
                        onCancelRun: {
                            activeRunTask?.cancel()
                            isRunningPipeline = false
                        }
                    )
                } else {
                    AppEmptyStateView(
                        icon: "point.3.connected.trianglepath.dotted",
                        title: "No Pipeline Selected",
                        subtitle: "Create a composable multi-step workflow to chain metadata removal, resizing, Vision cutouts, PDF compression, or video tools.",
                        primaryButtonTitle: "New Pipeline",
                        primaryButtonIcon: "plus",
                        onPrimaryAction: createNewPipeline
                    )
                }
            }
            .frame(minWidth: 0, maxWidth: .infinity, maxHeight: .infinity)
            .appWorkspaceSurface()
        }
        .onDisappear {
            activeRunTask?.cancel()
        }
        .confirmationDialog(
            "Delete Pipeline?",
            isPresented: $showDeleteAlert,
            presenting: pipelineToDelete
        ) { pipeline in
            Button("Delete", role: .destructive) {
                pipelineManager.delete(id: pipeline.id)
            }
            Button("Cancel", role: .cancel) {}
        } message: { pipeline in
            Text("Delete \"\(pipeline.name)\"? Watch Folders referencing this pipeline will pause until updated.")
        }
    }

    private var pipelineListColumn: some View {
        VStack(spacing: 0) {
            List(selection: $pipelineManager.selectedPipelineID) {
                let starters = pipelineManager.pipelines.filter(\.isBuiltIn)
                let custom = pipelineManager.pipelines.filter { !$0.isBuiltIn }

                if !starters.isEmpty {
                    Section("Starter Templates") {
                        ForEach(starters) { pipe in
                            pipelineRow(pipe)
                                .tag(pipe.id)
                        }
                    }
                }

                Section("My Pipelines") {
                    if custom.isEmpty {
                        Text("No custom pipelines yet")
                            .font(AppTheme.Typography.rowSubtitle)
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(custom) { pipe in
                            pipelineRow(pipe)
                                .tag(pipe.id)
                        }
                    }
                }
            }
            .listStyle(.sidebar)
            .appSecondarySidebarSurface()

            AppDivider()

            HStack(spacing: AppTheme.Spacing.xs) {
                Button(action: createNewPipeline) {
                    Label("New Pipeline", systemImage: "plus")
                }
                .buttonStyle(.borderless)
                .controlSize(.small)
                .accessibilityIdentifier("pipelines.create")

                Button {
                    _ = WorkflowShareCoordinator.presentImportPipelinePanel(into: pipelineManager, appState: appState)
                } label: {
                    Image(systemName: "square.and.arrow.down")
                        .font(.caption)
                }
                .buttonStyle(.borderless)
                .controlSize(.small)
                .help("Import Pipeline (.lcpipeline)")
                .accessibilityLabel("Import Pipeline")
                .accessibilityIdentifier("pipelines.import")

                Spacer(minLength: 0)

                Button {
                    pipelineManager.resetStarterTemplates()
                } label: {
                    Image(systemName: "arrow.counterclockwise")
                        .font(.caption)
                }
                .buttonStyle(.borderless)
                .help("Restore starter pipelines")
                .accessibilityLabel("Restore starter pipelines")
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
        }
    }

    private func pipelineRow(_ pipe: AutomationPipeline) -> some View {
        HStack(spacing: AppTheme.Spacing.xs) {
            Image(systemName: "point.3.connected.trianglepath.dotted")
                .font(AppTheme.Typography.rowTitleMedium)
                .foregroundStyle(AppTheme.Colors.accent)
                .frame(width: 20)

            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 4) {
                    Text(pipe.name)
                        .font(AppTheme.Typography.rowTitle)
                        .lineLimit(1)
                    if pipe.isPinnedForQuickActions {
                        Image(systemName: "pin.fill")
                            .font(.caption2)
                            .foregroundStyle(AppTheme.Colors.accent)
                    }
                }
                Text("\(pipe.enabledSteps.count) step(s)")
                    .font(AppTheme.Typography.rowSubtitle)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 2)
    }

    private func createNewPipeline() {
        let count = pipelineManager.pipelines.filter { !$0.isBuiltIn }.count + 1
        let created = AutomationPipeline(
            name: "Custom Pipeline \(count)",
            description: "Custom multi-step automation pipeline",
            steps: [
                PipelineStep(kind: .stripMetadata),
                PipelineStep(kind: .convertFormat, targetFormat: .webp, quality: 0.85)
            ]
        )
        pipelineManager.save(created)
    }

    private func runPipelineOnSelectedFiles(_ pipeline: AutomationPipeline) {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        panel.title = String(localized: "Select Files for Pipeline")
        guard panel.runModal() == .OK, !panel.urls.isEmpty else { return }

        let urls = panel.urls
        isRunningPipeline = true
        runStatusMessage = nil
        runningProgressText = String(localized: "Starting pipeline...")

        activeRunTask?.cancel()
        activeRunTask = Task {
            var createdURLs: [URL] = []
            do {
                for (fileIdx, inputURL) in urls.enumerated() {
                    try Task.checkCancellation()
                    let outDir = OutputManager.resolveOutputDirectory(
                        for: inputURL,
                        preference: appState.outputLocation,
                        customDirectory: appState.customOutputDirectory
                    )
                    let res = try await PipelineRunner.run(
                        pipeline: pipeline,
                        inputURL: inputURL,
                        outputDirectory: outDir
                    ) { _, stepMsg in
                        Task { @MainActor in
                            runningProgressText = "[\(fileIdx + 1)/\(urls.count)] \(stepMsg)"
                        }
                    }
                    createdURLs.append(res.outputURL)
                }
                await MainActor.run {
                    isRunningPipeline = false
                    runningProgressText = ""
                    runStatusMessage = (
                        String(localized: "Pipeline finished cleanly (\(createdURLs.count) file(s) created)."),
                        false,
                        createdURLs
                    )
                }
            } catch is CancellationError {
                await MainActor.run {
                    isRunningPipeline = false
                    runningProgressText = ""
                }
            } catch {
                await MainActor.run {
                    isRunningPipeline = false
                    runningProgressText = ""
                    runStatusMessage = (error.localizedDescription, true, [])
                }
            }
        }
    }
}

// MARK: - Detail Step Editor View

private struct PipelineDetailEditorView: View {
    let pipeline: AutomationPipeline
    let isRunning: Bool
    let runningProgressText: String
    @Binding var runStatusMessage: (text: String, isError: Bool, outputURLs: [URL])?
    let onSave: (AutomationPipeline) -> Void
    let onTogglePin: () -> Void
    let onDuplicate: () -> Void
    let onDelete: () -> Void
    let onRunOnFiles: () -> Void
    let onExport: () -> Void
    let onCancelRun: () -> Void

    @State private var draft: AutomationPipeline

    init(
        pipeline: AutomationPipeline,
        isRunning: Bool,
        runningProgressText: String,
        runStatusMessage: Binding<(text: String, isError: Bool, outputURLs: [URL])?>,
        onSave: @escaping (AutomationPipeline) -> Void,
        onTogglePin: @escaping () -> Void,
        onDuplicate: @escaping () -> Void,
        onDelete: @escaping () -> Void,
        onRunOnFiles: @escaping () -> Void,
        onExport: @escaping () -> Void = {},
        onCancelRun: @escaping () -> Void
    ) {
        self.pipeline = pipeline
        self.isRunning = isRunning
        self.runningProgressText = runningProgressText
        self._runStatusMessage = runStatusMessage
        self.onSave = onSave
        self.onTogglePin = onTogglePin
        self.onDuplicate = onDuplicate
        self.onDelete = onDelete
        self.onRunOnFiles = onRunOnFiles
        self.onExport = onExport
        self.onCancelRun = onCancelRun
        self._draft = State(initialValue: pipeline)
    }

    var body: some View {
        VStack(spacing: 0) {
            headerBar
            AppDivider()

            ScrollView {
                VStack(alignment: .leading, spacing: AppTheme.Spacing.lg) {
                    if let status = runStatusMessage {
                        AppInfoBanner(
                            style: status.isError ? .warning : .success,
                            message: status.text,
                            actionTitle: status.outputURLs.isEmpty ? nil : String(localized: "Reveal in Finder"),
                            onAction: status.outputURLs.isEmpty ? nil : {
                                NSWorkspace.shared.activateFileViewerSelecting(status.outputURLs)
                            },
                            onDismiss: { runStatusMessage = nil }
                        )
                    }

                    if isRunning {
                        AppCard {
                            HStack(spacing: AppTheme.Spacing.sm) {
                                ProgressView().controlSize(.small)
                                Text(runningProgressText.isEmpty ? String(localized: "Running pipeline...") : runningProgressText)
                                    .font(AppTheme.Typography.rowSubtitle)
                                Spacer(minLength: 0)
                                Button("Cancel", action: onCancelRun)
                                    .buttonStyle(.bordered)
                                    .controlSize(.small)
                                    .fixedSize(horizontal: true, vertical: false)
                            }
                        }
                    }

                    // Pipeline Metadata Card
                    AppCard(title: "Pipeline Info", icon: "point.3.connected.trianglepath.dotted") {
                        VStack(alignment: .leading, spacing: AppTheme.Spacing.sm) {
                            TextField("Pipeline Name", text: $draft.name)
                                .textFieldStyle(.roundedBorder)
                                .frame(maxWidth: .infinity, alignment: .leading)
                            TextField("Description (optional)", text: $draft.description, axis: .vertical)
                                .textFieldStyle(.roundedBorder)
                                .lineLimit(1...3)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }

                    // Ordered Steps Card
                    AppCard(title: "Pipeline Steps (\(draft.steps.count))", icon: "list.number") {
                        VStack(alignment: .leading, spacing: AppTheme.Spacing.md) {
                            if draft.steps.isEmpty {
                                Text("Add at least one step below to build this workflow.")
                                    .font(AppTheme.Typography.rowSubtitle)
                                    .foregroundStyle(.secondary)
                            } else {
                                ForEach(Array(draft.steps.enumerated()), id: \.element.id) { index, _ in
                                    stepCard(at: index)
                                    if index < draft.steps.count - 1 {
                                        AppDivider()
                                    }
                                }
                            }

                            AppDivider()

                            Menu {
                                ForEach(PipelineStepKind.allCases) { kind in
                                    Button {
                                        draft.steps.append(PipelineStep(kind: kind))
                                        onSave(draft)
                                    } label: {
                                        Label(LocalizedStringKey(kind.rawValue), systemImage: kind.systemImage)
                                    }
                                }
                            } label: {
                                Label("Add Step", systemImage: "plus")
                            }
                            .menuStyle(.borderedButton)
                            .controlSize(.small)
                            .fixedSize(horizontal: true, vertical: false)
                            .accessibilityIdentifier("pipelines.addStep")
                        }
                    }
                }
                .frame(maxWidth: AppTheme.Layout.readableDetailMaxWidth)
                .padding(AppTheme.Spacing.xl)
                .frame(maxWidth: .infinity, alignment: .center)
            }
        }
        .onChange(of: pipeline.id) { _, _ in
            draft = pipeline
        }
        .onChange(of: pipeline.isPinnedForQuickActions) { _, newVal in
            draft.isPinnedForQuickActions = newVal
        }
        .onChange(of: draft) { _, newValue in
            if newValue != pipeline {
                onSave(newValue)
            }
        }
    }

    private var headerBar: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: AppTheme.Spacing.sm) {
                titleBlock
                Spacer(minLength: AppTheme.Spacing.sm)
                actionButtons
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            VStack(alignment: .leading, spacing: AppTheme.Spacing.xs) {
                titleBlock
                actionButtons
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(maxWidth: AppTheme.Layout.readableDetailMaxWidth, alignment: .leading)
        .padding(.horizontal, AppTheme.Spacing.xl)
        .padding(.vertical, AppTheme.Spacing.headerBarVerticalPadding)
        .frame(maxWidth: .infinity, alignment: .center)
        .background(AppTheme.Colors.subtleSurface)
    }

    private var titleBlock: some View {
        HStack(spacing: AppTheme.Spacing.sm) {
            Text(draft.name.isEmpty ? String(localized: "Untitled Pipeline") : draft.name)
                .font(AppTheme.Typography.pageTitle)
                .lineLimit(1)
            if pipeline.isBuiltIn {
                AppStatusBadge(text: String(localized: "Starter"), tint: .secondary)
            }
        }
    }

    private var actionButtons: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: AppTheme.Spacing.xs) {
                pipelinePrimaryActionButtons
                pipelineSecondaryActionButtons
            }
            .fixedSize(horizontal: true, vertical: false)

            VStack(alignment: .leading, spacing: AppTheme.Spacing.xs) {
                HStack(spacing: AppTheme.Spacing.xs) {
                    pipelinePrimaryActionButtons
                }
                HStack(spacing: AppTheme.Spacing.xs) {
                    pipelineSecondaryActionButtons
                }
            }
        }
    }

    @ViewBuilder
    private var pipelinePrimaryActionButtons: some View {
        Button(action: onTogglePin) {
            Label(
                pipeline.isPinnedForQuickActions ? String(localized: "Pinned") : String(localized: "Pin Quick Action"),
                systemImage: pipeline.isPinnedForQuickActions ? "pin.fill" : "pin"
            )
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
        .fixedSize(horizontal: true, vertical: false)
        .accessibilityIdentifier("pipelines.pinQuickAction")
        .help("Pin this pipeline to Finder Quick Actions")

        Button("Duplicate", action: onDuplicate)
            .buttonStyle(.bordered)
            .controlSize(.small)
            .fixedSize(horizontal: true, vertical: false)

        if !pipeline.isBuiltIn {
            Button(role: .destructive, action: onDelete) {
                Image(systemName: "trash")
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .fixedSize(horizontal: true, vertical: false)
            .accessibilityLabel("Delete pipeline")
        }
    }

    @ViewBuilder
    private var pipelineSecondaryActionButtons: some View {
        Button(action: onExport) {
            Label("Export...", systemImage: "square.and.arrow.up")
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
        .fixedSize(horizontal: true, vertical: false)
        .help("Export this pipeline as a .lcpipeline file")
        .accessibilityIdentifier("pipelines.export")

        Button(action: onRunOnFiles) {
            Label("Run on Files...", systemImage: "play.fill")
        }
        .buttonStyle(.borderedProminent)
        .controlSize(.small)
        .fixedSize(horizontal: true, vertical: false)
        .disabled(isRunning || draft.enabledSteps.isEmpty)
        .accessibilityIdentifier("pipelines.run")
    }

    @ViewBuilder
    private func stepCard(at index: Int) -> some View {
        let stepBinding = $draft.steps[index]
        let kind = draft.steps[index].kind

        VStack(alignment: .leading, spacing: AppTheme.Spacing.xs) {
            HStack(spacing: AppTheme.Spacing.sm) {
                Toggle("", isOn: stepBinding.isEnabled)
                    .labelsHidden()
                    .toggleStyle(.checkbox)

                Image(systemName: kind.systemImage)
                    .foregroundStyle(AppTheme.Colors.accent)

                Text("\(index + 1). \(String(localized: String.LocalizationValue(kind.rawValue)))")
                    .font(AppTheme.Typography.rowTitleMedium)

                Spacer(minLength: 0)

                Button {
                    if index > 0 {
                        draft.steps.swapAt(index, index - 1)
                    }
                } label: {
                    Image(systemName: "chevron.up")
                }
                .buttonStyle(.bordered)
                .controlSize(.mini)
                .disabled(index == 0)
                .help(String(localized: "Move step up"))
                .accessibilityLabel(String(localized: "Move step up"))

                Button {
                    if index < draft.steps.count - 1 {
                        draft.steps.swapAt(index, index + 1)
                    }
                } label: {
                    Image(systemName: "chevron.down")
                }
                .buttonStyle(.bordered)
                .controlSize(.mini)
                .disabled(index >= draft.steps.count - 1)
                .help(String(localized: "Move step down"))
                .accessibilityLabel(String(localized: "Move step down"))

                Button(role: .destructive) {
                    draft.steps.remove(at: index)
                } label: {
                    Image(systemName: "xmark")
                }
                .buttonStyle(.bordered)
                .controlSize(.mini)
                .help(String(localized: "Remove step"))
                .accessibilityLabel(String(localized: "Remove step"))
            }

            stepParameters(step: stepBinding)
                .padding(.leading, 26)
        }
    }

    @ViewBuilder
    private func stepParameters(step: Binding<PipelineStep>) -> some View {
        switch step.wrappedValue.kind {
        case .stripMetadata:
            Text("Removes EXIF, GPS location, camera hardware, and XMP/IPTC tags cleanly.")
                .font(AppTheme.Typography.rowSubtitle)
                .foregroundStyle(.secondary)

        case .resizeImage:
            ViewThatFits(in: .horizontal) {
                HStack(spacing: AppTheme.Spacing.sm) {
                    Text("Max Width (px):")
                        .font(AppTheme.Typography.rowSubtitle)
                    TextField("1920", value: Binding(
                        get: { step.wrappedValue.maxWidth ?? 1920 },
                        set: { step.wrappedValue.maxWidth = max(16, $0) }
                    ), format: .number)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 80)

                    Toggle("Preserve Aspect Ratio", isOn: step.preserveAspectRatio)
                        .font(AppTheme.Typography.rowSubtitle)
                }
                VStack(alignment: .leading, spacing: AppTheme.Spacing.xs) {
                    HStack {
                        Text("Max Width (px):")
                            .font(AppTheme.Typography.rowSubtitle)
                        TextField("1920", value: Binding(
                            get: { step.wrappedValue.maxWidth ?? 1920 },
                            set: { step.wrappedValue.maxWidth = max(16, $0) }
                        ), format: .number)
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 80)
                    }
                    Toggle("Preserve Aspect Ratio", isOn: step.preserveAspectRatio)
                        .font(AppTheme.Typography.rowSubtitle)
                }
            }

        case .removeBackground:
            HStack(spacing: AppTheme.Spacing.sm) {
                Picker("Background", selection: step.backgroundFillMode) {
                    ForEach(ImageBackgroundFillMode.allCases) { m in
                        Text(LocalizedStringKey(m.rawValue)).tag(m)
                    }
                }
                .frame(maxWidth: 200)
                Toggle("Crop to Subject", isOn: step.cropToSubjectBounds)
                    .font(AppTheme.Typography.rowSubtitle)
            }

        case .convertFormat:
            let formatOptions: [SettingsPopUpOption<FileFormat>] = [
                FileFormat.webp, .png, .jpg, .jxl, .heic, .tiff, .pdf, .mp4, .mp3, .m4a
            ].map { fmt in
                SettingsPopUpOption(value: fmt, title: fmt.shortExtensionLabel)
            }
            ViewThatFits(in: .horizontal) {
                HStack(spacing: AppTheme.Spacing.sm) {
                    HStack(spacing: AppTheme.Spacing.xs) {
                        Text("Target Format")
                            .font(AppTheme.Typography.rowSubtitle)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: true, vertical: false)
                        SettingsPopUpPicker(
                            selection: step.targetFormat,
                            options: formatOptions,
                            width: 220,
                            accessibilityLabel: String(localized: "Target Format")
                        )
                        .frame(width: 220)
                    }

                    Slider(value: step.quality, in: 0.2...1.0, step: 0.05)
                        .frame(width: 110)
                    Text("\(Int((step.wrappedValue.quality * 100).rounded()))%")
                        .font(AppTheme.Typography.monoCaption)
                        .foregroundStyle(.secondary)
                }
                VStack(alignment: .leading, spacing: AppTheme.Spacing.xs) {
                    HStack(spacing: AppTheme.Spacing.xs) {
                        Text("Target Format")
                            .font(AppTheme.Typography.rowSubtitle)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: true, vertical: false)
                        SettingsPopUpPicker(
                            selection: step.targetFormat,
                            options: formatOptions,
                            width: 220,
                            accessibilityLabel: String(localized: "Target Format")
                        )
                        .frame(width: 220)
                    }
                    HStack {
                        Slider(value: step.quality, in: 0.2...1.0, step: 0.05)
                            .frame(maxWidth: 160)
                        Text("\(Int((step.wrappedValue.quality * 100).rounded()))%")
                            .font(AppTheme.Typography.monoCaption)
                    }
                }
            }

        case .compressPDF:
            Picker("PDF Profile", selection: step.pdfProfile) {
                ForEach(PDFCompressionProfile.allCases.filter { $0 != .custom }) { prof in
                    Text(LocalizedStringKey(prof.rawValue)).tag(prof)
                }
            }
            .frame(maxWidth: 260)

        case .videoAction:
            HStack(spacing: AppTheme.Spacing.sm) {
                Picker("Operation", selection: step.videoOperation) {
                    ForEach(PipelineVideoOperation.allCases) { op in
                        Text(LocalizedStringKey(op.rawValue)).tag(op)
                    }
                }
                .frame(maxWidth: 260)

                if step.wrappedValue.videoOperation == .targetSizeCompress {
                    TextField("MB", value: step.videoTargetSizeMB, format: .number)
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 64)
                    Text("MB")
                        .font(AppTheme.Typography.rowSubtitle)
                }
            }

        case .renameOutput:
            HStack(spacing: AppTheme.Spacing.sm) {
                Text("Filename Template:")
                    .font(AppTheme.Typography.rowSubtitle)
                    .fixedSize()
                TextField("{name}_optimized", text: step.filenameTemplate)
                    .textFieldStyle(.roundedBorder)
                    .frame(maxWidth: 240)
            }
        }
    }
}
