import SwiftUI
import AppKit
import UniformTypeIdentifiers

// MARK: - Unified Reduce File Size Controller

@MainActor
final class ReduceFileSizeSheetController: ObservableObject {
    static let shared = ReduceFileSizeSheetController()

    @Published var isPresented: Bool = false
    @Published var initialFileURLs: [URL] = []

    init(isPresented: Bool = false, initialFileURLs: [URL] = []) {
        self.isPresented = isPresented
        self.initialFileURLs = initialFileURLs
    }

    func open(urls: [URL] = []) {
        if !urls.isEmpty {
            initialFileURLs = urls
        }
        isPresented = true
    }

    func dismiss() {
        isPresented = false
    }
}

// MARK: - Planner Models & Pure Logic

enum ReduceFileSizeCapability: String, Equatable, Sendable {
    case audio
    case image
    case video
    case pdf
    case archiveOrOther

    var localizedLabel: String {
        switch self {
        case .audio: return String(localized: "Audio")
        case .image: return String(localized: "Image")
        case .video: return String(localized: "Video")
        case .pdf: return String(localized: "PDF")
        case .archiveOrOther: return String(localized: "ZIP Package")
        }
    }

    var systemImage: String {
        switch self {
        case .audio: return "waveform"
        case .image: return "photo"
        case .video: return "film"
        case .pdf: return "doc.richtext"
        case .archiveOrOther: return "archivebox"
        }
    }
}

struct ReduceFileSizeCandidate: Identifiable, Equatable, Sendable {
    let id: String
    let url: URL
    let filename: String
    let format: FileFormat?
    let fileSizeBytes: Int64
    let capability: ReduceFileSizeCapability
    let guidance: FormatCompressionGuidance
}

enum ReduceFileSizeMode: String, CaseIterable, Identifiable, Sendable {
    case percentage = "Target %"
    case targetMB = "Target MB"
    case audioPresets = "Audio Presets"
    case shareableZip = "Shareable ZIP"

    var id: String { rawValue }

    var localizedTitle: String {
        switch self {
        case .percentage: return String(localized: "Target %")
        case .targetMB: return String(localized: "Target MB")
        case .audioPresets: return String(localized: "Audio Presets")
        case .shareableZip: return String(localized: "Shareable ZIP")
        }
    }
}

enum ReduceFileSizePlanner {
    static func capability(for format: FileFormat?) -> ReduceFileSizeCapability {
        guard let format else { return .archiveOrOther }
        if format == .pdf { return .pdf }
        switch format.category {
        case .audio: return .audio
        case .image: return .image
        case .video: return .video
        case .document, .subtitle, .archive: return .archiveOrOther
        }
    }

    static func inspect(urls: [URL]) -> [ReduceFileSizeCandidate] {
        var seenPaths = Set<String>()
        var output: [ReduceFileSizeCandidate] = []
        let fm = FileManager.default

        for url in urls {
            let resolved = url.standardizedFileURL.resolvingSymlinksInPath()
            let path = resolved.path
            guard seenPaths.insert(path).inserted else { continue }
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: path, isDirectory: &isDir), !isDir.boolValue else { continue }
            let attrs = try? fm.attributesOfItem(atPath: path)
            let bytes = (attrs?[.size] as? NSNumber)?.int64Value ?? 0
            let fmt = FileDetector.detectFormat(url: resolved)
            let cap = capability(for: fmt)
            let guidance = TargetSizeCompressionCoordinator.guidance(for: fmt, fileSizeBytes: bytes)
            output.append(
                ReduceFileSizeCandidate(
                    id: path,
                    url: resolved,
                    filename: resolved.lastPathComponent,
                    format: fmt,
                    fileSizeBytes: bytes,
                    capability: cap,
                    guidance: guidance
                )
            )
        }
        return output
    }

    static func recommendedMode(for candidates: [ReduceFileSizeCandidate]) -> ReduceFileSizeMode {
        guard !candidates.isEmpty else { return .percentage }
        if candidates.allSatisfy({ $0.capability == .archiveOrOther }) {
            return .shareableZip
        }
        if candidates.allSatisfy({ $0.capability == .audio }) {
            return .audioPresets
        }
        return .percentage
    }

    static func directCompressibleCandidates(from candidates: [ReduceFileSizeCandidate]) -> [ReduceFileSizeCandidate] {
        candidates.filter { $0.capability != .archiveOrOther }
    }

    static func resolvedTargetBytes(
        mode: ReduceFileSizeMode,
        percentage: Double?,
        targetMB: Double?,
        candidateBytes: Int64
    ) -> Int64? {
        switch mode {
        case .percentage:
            guard let percentage else { return nil }
            return TargetSizeCompressionCoordinator.targetBytes(
                forPercentage: percentage,
                originalBytes: candidateBytes
            )
        case .targetMB:
            guard let targetMB, targetMB.isFinite, targetMB > 0 else { return nil }
            return max(16_384, Int64((targetMB * 1_000_000.0).rounded()))
        case .audioPresets, .shareableZip:
            return nil
        }
    }
}

// MARK: - Unified Reduce File Size Sheet View

struct ReduceFileSizeSheetView: View {
    @ObservedObject var controller: ReduceFileSizeSheetController
    @EnvironmentObject var appState: AppState

    private let filePicker: (@MainActor () -> [URL])?
    private let isEmbeddedInWorkspace: Bool

    @State private var candidates: [ReduceFileSizeCandidate] = []
    @State private var selectedMode: ReduceFileSizeMode = .percentage
    @State private var percentageInput: String = "50"
    @State private var targetMBInput: String = "10"
    @State private var selectedAudioPreset: AudioSizeReductionPreset = .balancedMobile
    @State private var zipArchiveName: String = "Reduced_Package"
    @State private var zipPassword: String = ""
    @State private var zipConfirmPassword: String = ""
    @State private var isRunning: Bool = false
    @State private var progressText: String = ""
    @State private var results: [TargetSizeCompressionResult] = []
    @State private var zipOutputURL: URL? = nil
    @State private var feedbackBanner: TargetSizeReductionFeedback? = nil
    @State private var errorMessage: String? = nil
    @State private var isDropTargeted: Bool = false
    @State private var runTask: Task<Void, Never>? = nil

    init(
        controller: ReduceFileSizeSheetController = .shared,
        filePicker: (@MainActor () -> [URL])? = nil,
        isEmbeddedInWorkspace: Bool = false
    ) {
        self.controller = controller
        self.filePicker = filePicker
        self.isEmbeddedInWorkspace = isEmbeddedInWorkspace
    }

    private var parsedPercentage: Double? {
        let normalized = percentageInput
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "%", with: "")
            .replacingOccurrences(of: ",", with: ".")
        guard let val = Double(normalized), val.isFinite, val >= 5, val <= 95 else {
            return nil
        }
        return val
    }

    private var parsedTargetMB: Double? {
        let normalized = targetMBInput
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: ",", with: ".")
        guard let val = Double(normalized), val.isFinite, val > 0 else {
            return nil
        }
        return val
    }

    private var audioCandidates: [ReduceFileSizeCandidate] {
        candidates.filter { $0.capability == .audio }
    }

    private var directCandidates: [ReduceFileSizeCandidate] {
        ReduceFileSizePlanner.directCompressibleCandidates(from: candidates)
    }

    private var hasNonDirectFiles: Bool {
        candidates.contains { $0.capability == .archiveOrOther }
    }

    private var totalCandidateBytes: Int64 {
        candidates.reduce(0) { $0 + max(0, $1.fileSizeBytes) }
    }

    private var canRunAction: Bool {
        guard !isRunning, !candidates.isEmpty else { return false }
        switch selectedMode {
        case .percentage:
            return !directCandidates.isEmpty && parsedPercentage != nil
        case .targetMB:
            return !directCandidates.isEmpty && parsedTargetMB != nil
        case .audioPresets:
            return !audioCandidates.isEmpty
        case .shareableZip:
            return zipConfirmPassword.isEmpty || zipPassword == zipConfirmPassword
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            headerBar
            AppDivider()

            mainContentArea
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .onDrop(of: [.fileURL], isTargeted: $isDropTargeted) { providers in
                    handleDroppedProviders(providers)
                }

            AppDivider()
            footerBar
        }
        .frame(
            minWidth: isEmbeddedInWorkspace ? 0 : 640,
            idealWidth: isEmbeddedInWorkspace ? nil : 720,
            maxWidth: isEmbeddedInWorkspace ? .infinity : 780,
            minHeight: isEmbeddedInWorkspace ? 0 : 450,
            idealHeight: isEmbeddedInWorkspace ? nil : 510,
            maxHeight: isEmbeddedInWorkspace ? .infinity : 550
        )
        .appWorkspaceSurface()
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("reduceSize.sheet")
        .onAppear {
            loadInitialURLsIfNeeded()
        }
        .onChange(of: controller.initialFileURLs) { _, newURLs in
            if !newURLs.isEmpty {
                addFileURLs(newURLs, replaceExisting: true)
            }
        }
        .onDisappear {
            runTask?.cancel()
            runTask = nil
        }
    }

    // MARK: - Header & Footer

    private var headerBar: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: AppTheme.Spacing.md) {
                headerTitleGroup
                Spacer(minLength: AppTheme.Spacing.sm)
                headerButtonsGroup
            }

            VStack(alignment: .leading, spacing: AppTheme.Spacing.xs) {
                headerTitleGroup
                HStack(spacing: AppTheme.Spacing.xs) {
                    Spacer(minLength: 0)
                    headerButtonsGroup
                }
            }
        }
        .frame(maxWidth: isEmbeddedInWorkspace ? AppTheme.Layout.readableDetailMaxWidth : nil, alignment: .leading)
        .padding(.horizontal, AppTheme.Spacing.lg)
        .padding(.vertical, AppTheme.Spacing.headerBarVerticalPadding)
        .frame(maxWidth: .infinity, alignment: .center)
        .background(AppTheme.Colors.subtleSurface)
    }

    private var headerTitleGroup: some View {
        HStack(spacing: AppTheme.Spacing.sm) {
            Image(systemName: "arrow.down.right.and.arrow.up.left")
                .font(AppTheme.Typography.pageTitle)
                .foregroundStyle(AppTheme.Colors.accent)

            VStack(alignment: .leading, spacing: 2) {
                Text("Reduce File Size")
                    .font(AppTheme.Typography.pageTitle)
                    .lineLimit(1)

                Text("Shrink audio, images, PDFs, or videos by %, MB, or presets — or package any file into a Shareable ZIP.")
                    .font(AppTheme.Typography.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var headerButtonsGroup: some View {
        HStack(spacing: AppTheme.Spacing.xs) {
            if candidates.isEmpty && !appState.droppedFiles.isEmpty {
                Button("Use Queue") {
                    addFileURLs(appState.droppedFiles.map(\.url), replaceExisting: true)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .fixedSize(horizontal: true, vertical: false)
                .accessibilityIdentifier("reduceSize.useQueueButton")
            }

            Button("Add Files...") {
                openFilePicker()
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .fixedSize(horizontal: true, vertical: false)
            .disabled(isRunning)
            .accessibilityIdentifier("reduceSize.addFilesButton")

            if !isEmbeddedInWorkspace {
                Button("Close") {
                    controller.dismiss()
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .fixedSize(horizontal: true, vertical: false)
                .keyboardShortcut(.cancelAction)
                .accessibilityIdentifier("reduceSize.closeButton")
            }
        }
    }

    private var footerBar: some View {
        HStack(spacing: AppTheme.Spacing.md) {
            if isRunning {
                HStack(spacing: AppTheme.Spacing.xs) {
                    ProgressView().controlSize(.small)
                    Text(progressText.isEmpty ? String(localized: "Reducing file size...") : progressText)
                        .font(AppTheme.Typography.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
            } else {
                Label("Original files are never overwritten.", systemImage: "lock.shield")
                    .font(AppTheme.Typography.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }

            Spacer(minLength: AppTheme.Spacing.sm)

            if isRunning {
                Button("Cancel", role: .destructive) {
                    runTask?.cancel()
                    runTask = nil
                    isRunning = false
                    progressText = ""
                }
                .buttonStyle(.bordered)
                .controlSize(.regular)
                .fixedSize(horizontal: true, vertical: false)
                .accessibilityIdentifier("reduceSize.cancelButton")
            } else {
                Button(action: runReduction) {
                    Text(selectedMode == .shareableZip ? String(localized: "Create Shareable ZIP") : String(localized: "Reduce Size"))
                        .fontWeight(.semibold)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.regular)
                .fixedSize(horizontal: true, vertical: false)
                .disabled(!canRunAction)
                .accessibilityIdentifier("reduceSize.runButton")
            }
        }
        .frame(maxWidth: isEmbeddedInWorkspace ? AppTheme.Layout.readableDetailMaxWidth : nil, alignment: .leading)
        .padding(.horizontal, AppTheme.Spacing.lg)
        .padding(.vertical, AppTheme.Spacing.headerBarVerticalPadding)
        .frame(maxWidth: .infinity, alignment: .center)
        .background(AppTheme.Colors.subtleSurface)
    }

    // MARK: - Content

    @ViewBuilder
    private var mainContentArea: some View {
        if candidates.isEmpty {
            emptyStateContent
        } else {
            ScrollView {
                VStack(alignment: .leading, spacing: AppTheme.Spacing.md) {
                    filesSummaryCard
                    if hasNonDirectFiles && selectedMode != .shareableZip {
                        AppInfoBanner(
                            style: .info,
                            message: String(localized: "Archives and other formats can be packaged safely using Shareable ZIP.")
                        )
                    }
                    modeSelectionSection
                    modeControlsCard

                    if let errorMessage {
                        AppInfoBanner(
                            style: .error,
                            message: errorMessage,
                            onDismiss: { self.errorMessage = nil }
                        )
                    }

                    if !results.isEmpty || zipOutputURL != nil {
                        outputsCard
                    }
                }
                .frame(maxWidth: isEmbeddedInWorkspace ? AppTheme.Layout.readableDetailMaxWidth : nil, alignment: .leading)
                .padding(AppTheme.Spacing.lg)
                .frame(maxWidth: .infinity, alignment: .center)
            }
        }
    }

    private var emptyStateContent: some View {
        VStack(spacing: AppTheme.Spacing.md) {
            AppCard {
                VStack(spacing: AppTheme.Spacing.sm + 2) {
                    Image(systemName: isDropTargeted ? "arrow.down.doc.fill" : "arrow.down.right.and.arrow.up.left")
                        .font(.system(size: 30, weight: .light))
                        .foregroundStyle(AppTheme.Colors.accent)

                    Text("Audio · Images · PDF · Video · Shareable ZIP")
                        .font(AppTheme.Typography.sectionTitle)
                        .multilineTextAlignment(.center)

                    Text("Drop files here or choose files to reduce their size without modifying originals.")
                        .font(AppTheme.Typography.caption)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: 420)

                    HStack(spacing: AppTheme.Spacing.sm) {
                        Button {
                            openFilePicker()
                        } label: {
                            Label("Add Files...", systemImage: "plus")
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.regular)

                        if !appState.droppedFiles.isEmpty {
                            Button("Use Queue") {
                                addFileURLs(appState.droppedFiles.map(\.url), replaceExisting: true)
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.regular)
                        }
                    }
                    .padding(.top, AppTheme.Spacing.xs)
                }
                .frame(maxWidth: .infinity)
            }
            .frame(maxWidth: 500)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(AppTheme.Spacing.lg)
    }

    private var filesSummaryCard: some View {
        let totalSizeStr = ByteCountFormatter.string(fromByteCount: totalCandidateBytes, countStyle: .file)
        return AppCard(
            title: candidates.count == 1
                ? candidates[0].filename
                : String(localized: "\(candidates.count) files selected"),
            icon: candidates.first?.capability.systemImage ?? "doc.on.doc"
        ) {
            VStack(alignment: .leading, spacing: AppTheme.Spacing.xs + 2) {
                ForEach(candidates) { candidate in
                    HStack(spacing: AppTheme.Spacing.sm) {
                        Image(systemName: candidate.capability.systemImage)
                            .font(AppTheme.Typography.caption)
                            .foregroundStyle(.secondary)
                            .frame(width: 16)

                        Text(candidate.filename)
                            .font(AppTheme.Typography.rowTitle)
                            .lineLimit(1)
                            .truncationMode(.middle)

                        AppStatusBadge(
                            text: candidate.format?.shortExtensionLabel ?? candidate.capability.localizedLabel,
                            tint: .secondary,
                            style: .rounded
                        )

                        Spacer(minLength: AppTheme.Spacing.sm)

                        Text(ByteCountFormatter.string(fromByteCount: candidate.fileSizeBytes, countStyle: .file))
                            .font(AppTheme.Typography.monoCaption)
                            .foregroundStyle(.secondary)

                        Button {
                            candidates.removeAll { $0.id == candidate.id }
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.borderless)
                        .disabled(isRunning)
                        .accessibilityLabel(String(localized: "Remove \(candidate.filename)"))
                    }
                }

                if let first = candidates.first {
                    AppDivider()
                        .padding(.vertical, AppTheme.Spacing.xxs)

                    HStack(alignment: .top, spacing: AppTheme.Spacing.sm) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(first.guidance.headline)
                                .font(AppTheme.Typography.caption.weight(.semibold))
                            Text(first.guidance.detail)
                                .font(AppTheme.Typography.caption)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                            if let tip = first.guidance.shareTip {
                                Text(tip)
                                    .font(AppTheme.Typography.caption)
                                    .foregroundStyle(AppTheme.Colors.accent)
                            }
                        }

                        Spacer(minLength: AppTheme.Spacing.sm)

                        if candidates.count > 1 {
                            AppHeaderPill(text: totalSizeStr)
                        }

                        Button("Clear") {
                            candidates.removeAll()
                            results.removeAll()
                            zipOutputURL = nil
                            feedbackBanner = nil
                            errorMessage = nil
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.mini)
                        .fixedSize(horizontal: true, vertical: false)
                        .disabled(isRunning)
                    }
                }
            }
        }
    }

    private var modeSelectionSection: some View {
        Picker("Reduction Mode", selection: $selectedMode) {
            ForEach(ReduceFileSizeMode.allCases) { mode in
                Text(mode.localizedTitle)
                    .lineLimit(1)
                    .tag(mode)
            }
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .frame(minWidth: 0, maxWidth: .infinity)
        .accessibilityLabel("Reduction Mode")
        .accessibilityIdentifier("reduceSize.modePicker")
    }

    @ViewBuilder
    private var modeControlsCard: some View {
        AppCard {
            switch selectedMode {
            case .percentage:
                percentageControls
            case .targetMB:
                targetMBControls
            case .audioPresets:
                audioPresetControls
            case .shareableZip:
                shareableZipControls
            }
        }
    }

    private var percentageControls: some View {
        let trimmed = percentageInput.trimmingCharacters(in: .whitespacesAndNewlines)
        let previewTarget: Int64? = {
            guard let pct = parsedPercentage, let first = directCandidates.first else { return nil }
            return TargetSizeCompressionCoordinator.targetBytes(forPercentage: pct, originalBytes: first.fileSizeBytes)
        }()

        return VStack(alignment: .leading, spacing: AppTheme.Spacing.sm) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: AppTheme.Spacing.xs) {
                    percentageButtonsRow
                    Spacer(minLength: AppTheme.Spacing.sm)
                    percentageFieldRow
                }

                VStack(alignment: .leading, spacing: AppTheme.Spacing.xs) {
                    percentageButtonsRow
                    percentageFieldRow
                }
            }

            if !trimmed.isEmpty && parsedPercentage == nil {
                Text("5–95%")
                    .font(AppTheme.Typography.caption)
                    .foregroundStyle(AppTheme.Colors.warning)
            } else if let previewTarget {
                let targetStr = ByteCountFormatter.string(fromByteCount: previewTarget, countStyle: .file)
                Text("Estimated target: ~\(targetStr)")
                    .font(AppTheme.Typography.monoCaption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var percentageButtonsRow: some View {
        HStack(spacing: AppTheme.Spacing.xs) {
            ForEach(TargetSizePercentagePreset.allCases) { preset in
                let isSelected = Int(parsedPercentage?.rounded() ?? -1) == preset.rawValue
                Button(preset.localizedTitle) {
                    percentageInput = "\(preset.rawValue)"
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .tint(isSelected ? AppTheme.Colors.accent : nil)
            }
        }
    }

    private var percentageFieldRow: some View {
        HStack(spacing: AppTheme.Spacing.xs) {
            TextField("50", text: $percentageInput)
                .textFieldStyle(.roundedBorder)
                .frame(width: 64)
            Text("%")
                .font(AppTheme.Typography.caption)
                .foregroundStyle(.secondary)
        }
    }

    private var targetMBControls: some View {
        let trimmed = targetMBInput.trimmingCharacters(in: .whitespacesAndNewlines)
        return VStack(alignment: .leading, spacing: AppTheme.Spacing.sm) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: AppTheme.Spacing.xs) {
                    targetMBPresetsRow
                    Spacer(minLength: AppTheme.Spacing.sm)
                    targetMBFieldRow
                }

                VStack(alignment: .leading, spacing: AppTheme.Spacing.xs) {
                    targetMBPresetsRow
                    targetMBFieldRow
                }
            }

            if !trimmed.isEmpty && parsedTargetMB == nil {
                Text("> 0 MB")
                    .font(AppTheme.Typography.caption)
                    .foregroundStyle(AppTheme.Colors.warning)
            }
        }
    }

    private var targetMBPresetsRow: some View {
        HStack(spacing: AppTheme.Spacing.xs) {
            ForEach(TargetSizeQuickPreset.allCases) { preset in
                let isSelected = parsedTargetMB.map { abs($0 - preset.megabytes) < 0.01 } ?? false
                Button(preset.localizedTitle) {
                    targetMBInput = preset.megabytes == floor(preset.megabytes)
                        ? String(Int(preset.megabytes))
                        : String(preset.megabytes)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .tint(isSelected ? AppTheme.Colors.accent : nil)
            }
        }
    }

    private var targetMBFieldRow: some View {
        HStack(spacing: AppTheme.Spacing.xs) {
            TextField("10", text: $targetMBInput)
                .textFieldStyle(.roundedBorder)
                .frame(width: 72)
            Text("MB")
                .font(AppTheme.Typography.caption)
                .foregroundStyle(.secondary)
        }
    }

    @ViewBuilder
    private var audioPresetControls: some View {
        if audioCandidates.isEmpty {
            AppInfoBanner(
                style: .warning,
                message: String(localized: "Select at least one audio file to use Audio Presets.")
            )
        } else {
            VStack(alignment: .leading, spacing: AppTheme.Spacing.xs + 2) {
                ForEach(AudioSizeReductionPreset.allCases) { preset in
                    let isSelected = selectedAudioPreset == preset
                    Button {
                        selectedAudioPreset = preset
                    } label: {
                        HStack(spacing: AppTheme.Spacing.sm) {
                            Image(systemName: preset.iconName)
                                .foregroundStyle(isSelected ? AppTheme.Colors.accent : .secondary)
                                .frame(width: 18)

                            VStack(alignment: .leading, spacing: 1) {
                                Text(preset.localizedTitle)
                                    .font(AppTheme.Typography.rowTitleMedium)
                                    .foregroundStyle(.primary)
                                Text(preset.shortSummary)
                                    .font(AppTheme.Typography.caption)
                                    .foregroundStyle(.secondary)
                            }

                            Spacer(minLength: 0)

                            if isSelected {
                                Image(systemName: "checkmark.circle.fill")
                                    .foregroundStyle(AppTheme.Colors.accent)
                            }
                        }
                        .padding(.horizontal, AppTheme.Spacing.sm + 2)
                        .padding(.vertical, AppTheme.Spacing.xs + 2)
                        .background(
                            isSelected ? AppTheme.Colors.accentTint : AppTheme.Colors.subtleSurface,
                            in: RoundedRectangle(cornerRadius: AppTheme.Radius.sm)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: AppTheme.Radius.sm)
                                .strokeBorder(
                                    isSelected ? AppTheme.Colors.accent.opacity(0.45) : AppTheme.Colors.cardBorder,
                                    lineWidth: 1
                                )
                        )
                        .contentShape(RoundedRectangle(cornerRadius: AppTheme.Radius.sm))
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    private var shareableZipControls: some View {
        let hasMismatch = !zipConfirmPassword.isEmpty && zipPassword != zipConfirmPassword
        return VStack(alignment: .leading, spacing: AppTheme.Spacing.sm) {
            TextField("Archive Name", text: $zipArchiveName)
                .textFieldStyle(.roundedBorder)

            ViewThatFits(in: .horizontal) {
                HStack(spacing: AppTheme.Spacing.sm) {
                    SecureField("Password (optional)", text: $zipPassword)
                        .textFieldStyle(.roundedBorder)
                    SecureField("Confirm Password", text: $zipConfirmPassword)
                        .textFieldStyle(.roundedBorder)
                }

                VStack(alignment: .leading, spacing: AppTheme.Spacing.xs) {
                    SecureField("Password (optional)", text: $zipPassword)
                        .textFieldStyle(.roundedBorder)
                    SecureField("Confirm Password", text: $zipConfirmPassword)
                        .textFieldStyle(.roundedBorder)
                }
            }

            if hasMismatch {
                Text("Passwords do not match.")
                    .font(AppTheme.Typography.caption)
                    .foregroundStyle(AppTheme.Colors.error)
            }
        }
    }

    @ViewBuilder
    private var outputsCard: some View {
        AppCard(title: String(localized: "Reduced Outputs"), icon: "checkmark.circle.fill") {
            VStack(alignment: .leading, spacing: AppTheme.Spacing.sm) {
                if let feedbackBanner {
                    AppInfoBanner(
                        style: feedbackBanner.isWarning ? .warning : .success,
                        message: feedbackBanner.message
                    )
                }

                ForEach(results, id: \.outputURL) { res in
                    let savings = SizeSavingsFormatter.format(inputBytes: res.originalBytes, outputBytes: res.finalBytes)
                    HStack(spacing: AppTheme.Spacing.sm) {
                        Text(res.outputURL.lastPathComponent)
                            .font(AppTheme.Typography.rowTitle)
                            .lineLimit(1)
                            .truncationMode(.middle)

                        if let savings {
                            SizeSavingsBadge(summary: savings)
                        }

                        Spacer(minLength: AppTheme.Spacing.xs)

                        outputRowActions(url: res.outputURL)
                    }
                }

                if let zipOutputURL {
                    let zipBytes = (try? FileManager.default.attributesOfItem(atPath: zipOutputURL.path)[.size] as? NSNumber)?.int64Value
                    let savings = SizeSavingsFormatter.format(inputBytes: totalCandidateBytes, outputBytes: zipBytes)
                    HStack(spacing: AppTheme.Spacing.sm) {
                        Text(zipOutputURL.lastPathComponent)
                            .font(AppTheme.Typography.rowTitle)
                            .lineLimit(1)
                            .truncationMode(.middle)

                        if let savings {
                            SizeSavingsBadge(summary: savings)
                        }

                        Spacer(minLength: AppTheme.Spacing.xs)

                        outputRowActions(url: zipOutputURL)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func outputRowActions(url: URL) -> some View {
        HStack(spacing: AppTheme.Spacing.xs) {
            Button("Reveal") {
                PostOutputActionHelper.revealInFinder(url)
            }
            .buttonStyle(.bordered)
            .controlSize(.mini)
            .fixedSize(horizontal: true, vertical: false)

            Button("Copy Path") {
                PostOutputActionHelper.copyPathToPasteboard(url, appState: appState)
            }
            .buttonStyle(.bordered)
            .controlSize(.mini)
            .fixedSize(horizontal: true, vertical: false)

            Menu {
                PostOutputQuickActionsMenuItems(url: url, appState: appState, includeCopyPath: false)
            } label: {
                Image(systemName: "ellipsis.circle")
                    .font(AppTheme.Typography.caption)
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize(horizontal: true, vertical: false)
            .help("More output actions (Copy file, Shareable ZIP, Re-open)")
        }
    }

    // MARK: - Actions & Execution

    private func loadInitialURLsIfNeeded() {
        let initial = controller.initialFileURLs
        if !initial.isEmpty {
            addFileURLs(initial, replaceExisting: true)
            controller.initialFileURLs = []
        } else if candidates.isEmpty && !appState.droppedFiles.isEmpty {
            addFileURLs(appState.droppedFiles.map(\.url), replaceExisting: true)
        }
    }

    private func addFileURLs(_ urls: [URL], replaceExisting: Bool) {
        let merged = replaceExisting ? urls : (candidates.map(\.url) + urls)
        let inspected = ReduceFileSizePlanner.inspect(urls: merged)
        candidates = inspected
        if replaceExisting || candidates.count == inspected.count {
            selectedMode = ReduceFileSizePlanner.recommendedMode(for: inspected)
        }
        errorMessage = nil
    }

    private func openFilePicker() {
        if let filePicker {
            let picked = filePicker()
            if !picked.isEmpty {
                addFileURLs(picked, replaceExisting: false)
            }
            return
        }
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = true
        panel.prompt = String(localized: "Select Files")
        if panel.runModal() == .OK, !panel.urls.isEmpty {
            addFileURLs(panel.urls, replaceExisting: false)
        }
    }

    private func handleDroppedProviders(_ providers: [NSItemProvider]) -> Bool {
        guard !providers.isEmpty else { return false }
        let typeIdentifier = UTType.fileURL.identifier
        Task {
            var collected: [URL] = []
            for provider in providers where provider.hasItemConformingToTypeIdentifier(typeIdentifier) {
                if let url = await Self.loadFileURL(from: provider, typeIdentifier: typeIdentifier) {
                    collected.append(url)
                }
            }
            if !collected.isEmpty {
                addFileURLs(collected, replaceExisting: false)
            }
        }
        return true
    }

    private static func loadFileURL(from provider: NSItemProvider, typeIdentifier: String) async -> URL? {
        await withCheckedContinuation { continuation in
            provider.loadItem(forTypeIdentifier: typeIdentifier, options: nil) { item, _ in
                let resolved: URL?
                if let url = item as? URL {
                    resolved = url
                } else if let data = item as? Data {
                    resolved = URL(dataRepresentation: data, relativeTo: nil)
                } else if let str = item as? String {
                    resolved = URL(string: str)
                } else {
                    resolved = nil
                }
                continuation.resume(returning: resolved)
            }
        }
    }

    private func runReduction() {
        guard canRunAction else { return }

        let interactive = appState.resolveInteractiveOutputDirectoryIfNeeded()
        if interactive.cancelled { return }

        let mode = selectedMode
        let pctValue = parsedPercentage
        let mbValue = parsedTargetMB
        let audioPreset = selectedAudioPreset
        let archiveBase = zipArchiveName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? "Reduced_Package"
            : zipArchiveName
        let rawPassword = zipPassword.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedPassword: String? = rawPassword.isEmpty ? nil : rawPassword
        if mode == .shareableZip {
            zipPassword = ""
            zipConfirmPassword = ""
        }

        let targetCandidates: [ReduceFileSizeCandidate]
        switch mode {
        case .percentage, .targetMB:
            targetCandidates = directCandidates
        case .audioPresets:
            targetCandidates = audioCandidates
        case .shareableZip:
            targetCandidates = candidates
        }
        guard !targetCandidates.isEmpty else { return }

        let resolvedOutputs: [(candidate: ReduceFileSizeCandidate, outputDir: URL)] = targetCandidates.compactMap { cand in
            let dir = interactive.directory ?? OutputManager.resolveOutputDirectory(
                for: cand.url,
                preference: appState.outputLocation,
                customDirectory: appState.customOutputDirectory
            )
            return OutputManager.isOutputDirectoryValid(dir) ? (cand, dir) : nil
        }

        guard !resolvedOutputs.isEmpty else {
            errorMessage = String(localized: "The destination folder is inaccessible or unwritable.")
            return
        }

        isRunning = true
        progressText = mode == .shareableZip
            ? String(localized: "Creating Shareable ZIP...")
            : String(localized: "Reducing file size...")
        errorMessage = nil
        feedbackBanner = nil
        results = []
        zipOutputURL = nil

        let resolveAppState: @MainActor @Sendable () -> AppState? = { [weak appState] in appState }

        runTask = Task {
            do {
                if mode == .shareableZip {
                    let inputs = resolvedOutputs.map(\.candidate.url)
                    let outDir = resolvedOutputs[0].outputDir
                    let totalInBytes = resolvedOutputs.reduce(Int64(0)) { $0 + $1.candidate.fileSizeBytes }
                    let zipURL = try await ArchiveInspectorEngine.createShareableZip(
                        inputs: inputs,
                        outputDirectory: outDir,
                        archiveBaseName: archiveBase,
                        password: resolvedPassword
                    )
                    let zipBytes = (try? FileManager.default.attributesOfItem(atPath: zipURL.path)[.size] as? NSNumber)?.int64Value ?? 0
                    let sizeStr = ByteCountFormatter.string(fromByteCount: zipBytes, countStyle: .file)
                    let msg = String(localized: "Created shareable ZIP \"\(zipURL.lastPathComponent)\" (\(sizeStr))")

                    await MainActor.run {
                        self.isRunning = false
                        self.progressText = ""
                        self.zipOutputURL = zipURL
                        self.feedbackBanner = TargetSizeReductionFeedback(message: msg, savedPercentage: nil, isWarning: false)
                        if let st = resolveAppState() {
                            st.dropFeedbackText = msg
                            if AppSettings.shared.saveConversionHistory {
                                st.historyManager.addEntry(
                                    ConversionHistoryItem(
                                        inputFilename: inputs.count == 1 ? inputs[0].lastPathComponent : String(localized: "\(inputs.count) files"),
                                        inputFormatName: inputs.count == 1 ? (resolvedOutputs[0].candidate.format?.displayName ?? "File") : "Batch",
                                        outputFilename: zipURL.lastPathComponent,
                                        outputFormatName: FileFormat.zip.displayName,
                                        status: .completed,
                                        inputSizeBytes: totalInBytes,
                                        outputSizeBytes: zipBytes,
                                        presetName: resolvedPassword != nil ? "Encrypted Shareable ZIP" : "Shareable ZIP Package",
                                        outputURLPath: zipURL.path,
                                        inputURLPath: inputs.first?.path,
                                        source: .manual
                                    )
                                )
                            }
                        }
                    }
                    return
                }

                var produced: [TargetSizeCompressionResult] = []
                let totalCount = resolvedOutputs.count
                for (index, item) in resolvedOutputs.enumerated() {
                    try Task.checkCancellation()
                    let cand = item.candidate
                    let result: TargetSizeCompressionResult
                    switch mode {
                    case .percentage, .targetMB:
                        guard let bytesTarget = ReduceFileSizePlanner.resolvedTargetBytes(
                            mode: mode,
                            percentage: pctValue,
                            targetMB: mbValue,
                            candidateBytes: cand.fileSizeBytes
                        ) else { continue }
                        result = try await TargetSizeCompressionCoordinator.compress(
                            inputURL: cand.url,
                            targetBytes: bytesTarget,
                            outputDirectory: item.outputDir
                        ) { progress in
                            let stepMsg = "(\(index + 1)/\(totalCount)) \(progress.statusMessage)"
                            Task { @MainActor in
                                self.progressText = stepMsg
                            }
                        }
                    case .audioPresets:
                        result = try await TargetSizeCompressionCoordinator.compressAudioWithPreset(
                            inputURL: cand.url,
                            preset: audioPreset,
                            outputDirectory: item.outputDir
                        ) { progress in
                            let stepMsg = "(\(index + 1)/\(totalCount)) \(progress.statusMessage)"
                            Task { @MainActor in
                                self.progressText = stepMsg
                            }
                        }
                    case .shareableZip:
                        continue
                    }

                    produced.append(result)

                    if let st = resolveAppState(), AppSettings.shared.saveConversionHistory {
                        let presetTitle: String = {
                            switch mode {
                            case .percentage: return "Reduce Size (\(Int(pctValue ?? 50))%)"
                            case .targetMB: return "Reduce Size (\(targetMBInput) MB)"
                            case .audioPresets: return audioPreset.rawValue
                            case .shareableZip: return "Shareable ZIP"
                            }
                        }()
                        st.historyManager.addEntry(
                            ConversionHistoryItem(
                                inputFilename: cand.filename,
                                inputFormatName: cand.format?.displayName ?? cand.capability.localizedLabel,
                                outputFilename: result.outputURL.lastPathComponent,
                                outputFormatName: result.outputFormat.displayName,
                                status: .completed,
                                inputSizeBytes: result.originalBytes,
                                outputSizeBytes: result.finalBytes,
                                presetName: presetTitle,
                                outputURLPath: result.outputURL.path,
                                inputURLPath: cand.url.path,
                                source: .manual
                            )
                        )
                    }
                }

                let targetLabel: String = {
                    switch mode {
                    case .percentage:
                        return "\(Int(pctValue ?? 50))%"
                    case .targetMB:
                        return "\(targetMBInput) MB"
                    case .audioPresets:
                        return audioPreset.localizedTitle
                    case .shareableZip:
                        return "ZIP"
                    }
                }()

                let summary = TargetSizeCompressionCoordinator.formatReductionFeedback(
                    for: produced,
                    targetLabel: targetLabel
                )

                await MainActor.run {
                    self.isRunning = false
                    self.progressText = ""
                    self.results = produced
                    if !summary.message.isEmpty {
                        self.feedbackBanner = summary
                        resolveAppState()?.dropFeedbackText = summary.message
                    }
                }
            } catch is CancellationError {
                await MainActor.run {
                    self.isRunning = false
                    self.progressText = ""
                }
            } catch {
                await MainActor.run {
                    self.isRunning = false
                    self.progressText = ""
                    self.errorMessage = error.localizedDescription
                }
            }
        }
    }
}
