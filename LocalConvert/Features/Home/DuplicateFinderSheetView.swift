import SwiftUI
import AppKit
import UniformTypeIdentifiers

// MARK: - Duplicate Finder Sheet Controller

@MainActor
final class DuplicateFinderSheetController: ObservableObject {
    static let shared = DuplicateFinderSheetController()

    @Published var isPresented: Bool = false
    @Published var initialDirectoryURL: URL?

    init(isPresented: Bool = false, initialDirectoryURL: URL? = nil) {
        self.isPresented = isPresented
        self.initialDirectoryURL = initialDirectoryURL
    }

    func open(directoryURL: URL? = nil) {
        if let directoryURL {
            initialDirectoryURL = directoryURL
        }
        isPresented = true
    }

    func dismiss() {
        isPresented = false
    }
}

// MARK: - Duplicate Finder Sheet View

struct DuplicateFinderSheetView: View {
    @ObservedObject var controller: DuplicateFinderSheetController

    private let directoryPicker: (@MainActor () -> URL?)?
    private let trashHandler: DuplicateFileScannerEngine.TrashHandler
    private let onRemoveTrashedURLs: ((Set<URL>) -> Void)?
    private let isEmbeddedInWorkspace: Bool

    @State private var selectedDirectoryURL: URL? = nil
    @State private var includeSubdirectories: Bool = true
    @State private var keepPolicy: DuplicateKeepPolicy = .newest
    @State private var isScanning: Bool = false
    @State private var scanProgress: DuplicateScanProgress? = nil
    @State private var scanResult: DuplicateScanResult? = nil
    @State private var selectedToTrash: Set<URL> = []
    @State private var statusBanner: String? = nil
    @State private var errorMessage: String? = nil
    @State private var isDropTargeted: Bool = false
    @State private var scanTask: Task<Void, Never>? = nil

    init(
        controller: DuplicateFinderSheetController = .shared,
        directoryPicker: (@MainActor () -> URL?)? = nil,
        trashHandler: @escaping DuplicateFileScannerEngine.TrashHandler = DuplicateFileScannerEngine.liveTrashHandler,
        onRemoveTrashedURLs: ((Set<URL>) -> Void)? = nil,
        isEmbeddedInWorkspace: Bool = false
    ) {
        self.controller = controller
        self.directoryPicker = directoryPicker
        self.trashHandler = trashHandler
        self.onRemoveTrashedURLs = onRemoveTrashedURLs
        self.isEmbeddedInWorkspace = isEmbeddedInWorkspace
        _selectedDirectoryURL = State(initialValue: controller.initialDirectoryURL)
    }

    private var groups: [DuplicateGroup] {
        scanResult?.groups ?? []
    }

    private var selectedReclaimableBytes: Int64 {
        var total: Int64 = 0
        for group in groups {
            for entry in group.entries where selectedToTrash.contains(entry.url.standardizedFileURL) {
                total += entry.fileSize
            }
        }
        return total
    }

    var body: some View {
        VStack(spacing: 0) {
            if !isEmbeddedInWorkspace {
                headerBar
                AppDivider()
            }
            controlsBar
            AppDivider()

            mainContentArea
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .onDrop(of: [.fileURL], isTargeted: $isDropTargeted) { providers in
                    handleFolderDrop(providers: providers)
                    return true
                }

            if let errorMessage {
                AppInfoBanner(
                    style: .error,
                    message: errorMessage,
                    onDismiss: { self.errorMessage = nil }
                )
                .frame(maxWidth: isEmbeddedInWorkspace ? AppTheme.Layout.readableWorkspaceMaxWidth : nil)
                .padding(.horizontal, AppTheme.Spacing.lg)
                .padding(.bottom, AppTheme.Spacing.sm)
                .frame(maxWidth: .infinity, alignment: .center)
            } else if let statusBanner {
                AppInfoBanner(
                    style: .success,
                    message: statusBanner,
                    onDismiss: { self.statusBanner = nil }
                )
                .frame(maxWidth: isEmbeddedInWorkspace ? AppTheme.Layout.readableWorkspaceMaxWidth : nil)
                .padding(.horizontal, AppTheme.Spacing.lg)
                .padding(.bottom, AppTheme.Spacing.sm)
                .frame(maxWidth: .infinity, alignment: .center)
            }

            AppDivider()
            footerBar
        }
        .frame(
            minWidth: isEmbeddedInWorkspace ? 0 : 660,
            idealWidth: isEmbeddedInWorkspace ? nil : 760,
            maxWidth: isEmbeddedInWorkspace ? .infinity : 800,
            minHeight: isEmbeddedInWorkspace ? 0 : 440,
            idealHeight: isEmbeddedInWorkspace ? nil : 520,
            maxHeight: isEmbeddedInWorkspace ? .infinity : 560
        )
        .appWorkspaceSurface()
        .onChange(of: controller.initialDirectoryURL) { _, newURL in
            if let newURL {
                selectedDirectoryURL = newURL
            }
        }
        .onChange(of: keepPolicy) { _, newPolicy in
            selectedToTrash = DuplicateFileScannerEngine.selectDuplicatesToTrash(in: groups, policy: newPolicy)
        }
        .onDisappear {
            scanTask?.cancel()
            scanTask = nil
        }
        .onExitCommand {
            if !isEmbeddedInWorkspace {
                controller.dismiss()
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("duplicateFinder.sheet")
    }

    // MARK: - Header

    private var headerBar: some View {
        HStack(spacing: AppTheme.Spacing.md) {
            ZStack {
                RoundedRectangle(cornerRadius: AppTheme.Radius.sm)
                    .fill(AppTheme.Colors.accentTint)
                    .frame(width: 32, height: 32)
                Image(systemName: "doc.on.doc")
                    .font(AppTheme.Typography.sectionHeader)
                    .foregroundStyle(AppTheme.Colors.accent)
            }
            .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 2) {
                Text("Duplicate File Finder")
                    .font(AppTheme.Typography.pageTitle)
                    .lineLimit(1)

                Text("Find exact byte-identical files using SHA-256 and move duplicates safely to Trash")
                    .font(AppTheme.Typography.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Spacer(minLength: AppTheme.Spacing.sm)

            if !isEmbeddedInWorkspace {
                Button("Done") {
                    controller.dismiss()
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .keyboardShortcut(.cancelAction)
                .accessibilityIdentifier("duplicateFinder.doneButton")
            }
        }
        .padding(.horizontal, AppTheme.Spacing.lg)
        .padding(.vertical, AppTheme.Spacing.headerBarVerticalPadding)
    }

    // MARK: - Controls Bar

    private var controlsBar: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: AppTheme.Spacing.sm) {
                chooseFolderControl
                subfoldersToggleControl
                Spacer(minLength: AppTheme.Spacing.xs)
                keepPolicyControl
                scanButtonControl
            }

            VStack(alignment: .leading, spacing: AppTheme.Spacing.xs) {
                HStack(spacing: AppTheme.Spacing.sm) {
                    chooseFolderControl
                    subfoldersToggleControl
                    Spacer(minLength: 0)
                }
                HStack(spacing: AppTheme.Spacing.sm) {
                    keepPolicyControl
                    Spacer(minLength: AppTheme.Spacing.xs)
                    scanButtonControl
                }
            }
        }
        .frame(maxWidth: isEmbeddedInWorkspace ? AppTheme.Layout.readableWorkspaceMaxWidth : nil, alignment: .leading)
        .padding(.horizontal, AppTheme.Spacing.lg)
        .padding(.vertical, AppTheme.Spacing.sm)
        .frame(maxWidth: .infinity, alignment: .center)
        .background(AppTheme.Colors.subtleSurface)
    }

    private var chooseFolderControl: some View {
        Button {
            chooseFolder()
        } label: {
            Label(
                selectedDirectoryURL?.lastPathComponent ?? String(localized: "Choose Folder..."),
                systemImage: "folder"
            )
            .lineLimit(1)
            .truncationMode(.middle)
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
        .frame(minWidth: 110, maxWidth: 200, alignment: .leading)
        .help(selectedDirectoryURL?.path ?? String(localized: "Choose a folder to scan for duplicate files"))
        .accessibilityIdentifier("duplicateFinder.chooseFolderButton")
    }

    private var subfoldersToggleControl: some View {
        Toggle("Subfolders", isOn: $includeSubdirectories)
            .toggleStyle(.checkbox)
            .font(AppTheme.Typography.caption)
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
            .disabled(isScanning)
    }

    private var keepPolicyControl: some View {
        HStack(spacing: AppTheme.Spacing.xs) {
            Text("Keep:")
                .font(AppTheme.Typography.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)

            AppSegmentedBar(
                "Keep:",
                selection: $keepPolicy,
                controlSize: .small,
                accessibilityLabel: String(localized: "Keep:"),
                accessibilityIdentifier: "duplicateFinder.policyPicker"
            ) {
                ForEach(DuplicateKeepPolicy.allCases) { policy in
                    Text(LocalizedStringKey(policy.rawValue))
                        .lineLimit(1)
                        .tag(policy)
                }
            }
            .fixedSize(horizontal: true, vertical: false)
        }
        .fixedSize(horizontal: true, vertical: false)
    }

    private var scanButtonControl: some View {
        Button {
            startScan()
        } label: {
            Label(
                isScanning ? String(localized: "Scanning...") : String(localized: "Scan"),
                systemImage: "magnifyingglass"
            )
            .lineLimit(1)
        }
        .buttonStyle(.borderedProminent)
        .controlSize(.small)
        .fixedSize(horizontal: true, vertical: false)
        .disabled(selectedDirectoryURL == nil || isScanning)
        .accessibilityIdentifier("duplicateFinder.scanButton")
    }

    // MARK: - Main Content

    @ViewBuilder
    private var mainContentArea: some View {
        if isScanning {
            VStack(spacing: AppTheme.Spacing.md) {
                ProgressView()
                    .controlSize(.large)
                Text("Scanning files and computing SHA-256 hashes...")
                    .font(AppTheme.Typography.rowTitle)
                    .foregroundStyle(.secondary)
                if let progress = scanProgress, progress.candidateFilesToHash > 0 {
                    Text(String(localized: "Hashed \(progress.hashedFiles) of \(progress.candidateFilesToHash) candidate files"))
                        .font(AppTheme.Typography.monoCaption)
                        .foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if let result = scanResult {
            if result.groups.isEmpty {
                let scannedCount = result.scannedFileCount
                AppEmptyStateView(
                    icon: "checkmark.seal",
                    title: String(localized: "No Duplicate Files Found"),
                    subtitle: scannedCount == 1
                        ? String(localized: "Scanned 1 file in this folder. All files have unique contents.")
                        : String(localized: "Scanned \(scannedCount) files in this folder. All files have unique contents.")
                )
            } else {
                resultsList(result: result)
            }
        } else {
            AppEmptyStateView(
                icon: "folder.badge.questionmark",
                title: String(localized: "Select a Folder to Scan"),
                subtitle: String(localized: "Choose or drop a folder here to detect exact SHA-256 duplicate files."),
                isDropTargeted: isDropTargeted,
                primaryButtonTitle: selectedDirectoryURL == nil
                    ? String(localized: "Choose Folder...")
                    : String(localized: "Scan Selected Folder"),
                primaryButtonIcon: selectedDirectoryURL == nil ? "folder" : "magnifyingglass",
                onPrimaryAction: {
                    if selectedDirectoryURL == nil {
                        chooseFolder()
                    } else {
                        startScan()
                    }
                }
            )
        }
    }

    private func resultsList(result: DuplicateScanResult) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: AppTheme.Spacing.md) {
                let groupCount = result.groups.count
                Text(
                    groupCount == 1
                        ? String(localized: "1 duplicate group")
                        : String(localized: "\(groupCount) duplicate groups")
                )
                .font(AppTheme.Typography.cardTitle)

                let totalReclaimable = ByteCountFormatter.string(fromByteCount: result.totalReclaimableBytes, countStyle: .file)
                AppStatusBadge(
                    text: String(localized: "Reclaimable: \(totalReclaimable)"),
                    tint: AppTheme.Colors.accent,
                    style: .capsule
                )

                Spacer()

                Text(
                    result.scannedFileCount == 1
                        ? String(localized: "1 file scanned")
                        : String(localized: "\(result.scannedFileCount) files scanned")
                )
                .font(AppTheme.Typography.caption)
                .foregroundStyle(.secondary)
            }
            .frame(maxWidth: isEmbeddedInWorkspace ? AppTheme.Layout.readableWorkspaceMaxWidth : nil, alignment: .leading)
            .padding(.horizontal, AppTheme.Spacing.lg)
            .padding(.vertical, AppTheme.Spacing.sm)
            .frame(maxWidth: .infinity, alignment: .center)

            ScrollView {
                LazyVStack(spacing: AppTheme.Spacing.sm) {
                    ForEach(result.groups) { group in
                        duplicateGroupCard(group)
                    }
                }
                .frame(maxWidth: isEmbeddedInWorkspace ? AppTheme.Layout.readableWorkspaceMaxWidth : nil, alignment: .leading)
                .padding(.horizontal, AppTheme.Spacing.lg)
                .padding(.bottom, AppTheme.Spacing.md)
                .frame(maxWidth: .infinity, alignment: .center)
            }
            .accessibilityIdentifier("duplicateFinder.groupsList")
        }
    }

    private func duplicateGroupCard(_ group: DuplicateGroup) -> some View {
        let sizeText = ByteCountFormatter.string(fromByteCount: group.fileSize, countStyle: .file)
        let reclaimText = ByteCountFormatter.string(fromByteCount: group.reclaimableBytes, countStyle: .file)
        let shortHash = String(group.sha256Hex.prefix(12))

        return AppCard {
            VStack(alignment: .leading, spacing: AppTheme.Spacing.xs) {
                HStack(spacing: AppTheme.Spacing.sm) {
                    AppStatusBadge(
                        text: String(localized: "\(group.entries.count) copies"),
                        tint: AppTheme.Colors.warning,
                        style: .rounded
                    )
                    Text(sizeText)
                        .font(AppTheme.Typography.monoCaption)
                        .foregroundStyle(.secondary)
                    Text("SHA-256: \(shortHash)…")
                        .font(AppTheme.Typography.monoCaption)
                        .foregroundStyle(.tertiary)
                    Spacer()
                    Text(String(localized: "Save \(reclaimText)"))
                        .font(AppTheme.Typography.caption.weight(.medium))
                        .foregroundStyle(AppTheme.Colors.success)
                }

                AppDivider()

                ForEach(group.entries) { entry in
                    duplicateEntryRow(entry, in: group)
                }
            }
        }
    }

    private func duplicateEntryRow(_ entry: DuplicateFileEntry, in group: DuplicateGroup) -> some View {
        let stdURL = entry.url.standardizedFileURL
        let isMarkedForTrash = selectedToTrash.contains(stdURL)
        let keptCount = group.entries.filter { !selectedToTrash.contains($0.url.standardizedFileURL) }.count
        let isLastKeptCopy = !isMarkedForTrash && keptCount <= 1

        return HStack(spacing: AppTheme.Spacing.sm) {
            Toggle(isOn: Binding(
                get: { isMarkedForTrash },
                set: { shouldTrash in
                    toggleSelection(for: entry, in: group, shouldTrash: shouldTrash)
                }
            )) {
                EmptyView()
            }
            .toggleStyle(.checkbox)
            .labelsHidden()
            .disabled(isLastKeptCopy)
            .help(isLastKeptCopy ? String(localized: "At least one copy must remain kept") : String(localized: "Select duplicate to move to Trash"))

            VStack(alignment: .leading, spacing: 1) {
                Text(entry.fileName)
                    .font(AppTheme.Typography.caption.weight(.medium))
                    .foregroundStyle(isMarkedForTrash ? .secondary : .primary)
                    .strikethrough(isMarkedForTrash)
                    .lineLimit(1)
                    .truncationMode(.middle)

                Text(entry.url.deletingLastPathComponent().path)
                    .font(AppTheme.Typography.rowSubtitle)
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
                    .truncationMode(.head)
            }

            Spacer(minLength: AppTheme.Spacing.xs)

            if !isMarkedForTrash {
                AppStatusBadge(text: String(localized: "Keep"), tint: AppTheme.Colors.success, style: .rounded)
            } else {
                AppStatusBadge(text: String(localized: "Trash"), tint: AppTheme.Colors.error, style: .rounded)
            }

            Text(entry.modificationDate, style: .date)
                .font(AppTheme.Typography.monoCaption)
                .foregroundStyle(.secondary)

            Button {
                NSWorkspace.shared.activateFileViewerSelecting([entry.url])
            } label: {
                Image(systemName: "arrow.right.circle")
                    .font(AppTheme.Typography.caption)
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .help("Show in Finder")
            .accessibilityLabel(String(localized: "Show in Finder"))
        }
        .padding(.vertical, 2)
    }

    // MARK: - Footer

    private var footerBar: some View {
        let selectedCount = selectedToTrash.count
        let formattedSelected = ByteCountFormatter.string(fromByteCount: selectedReclaimableBytes, countStyle: .file)
        let summaryText = selectedCount == 0
            ? String(localized: "No duplicates selected")
            : (selectedCount == 1
                ? String(localized: "1 duplicate selected (\(formattedSelected))")
                : String(localized: "\(selectedCount) duplicates selected (\(formattedSelected))"))

        let summaryView = Text(summaryText)
            .font(AppTheme.Typography.caption)
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .truncationMode(.tail)

        let trashButton = Button {
            trashSelectedDuplicates()
        } label: {
            Label("Move Duplicates to Trash", systemImage: "trash")
                .lineLimit(1)
        }
        .buttonStyle(.borderedProminent)
        .tint(AppTheme.Colors.error)
        .controlSize(.regular)
        .fixedSize(horizontal: true, vertical: false)
        .disabled(selectedToTrash.isEmpty || isScanning)
        .accessibilityIdentifier("duplicateFinder.trashButton")

        return ViewThatFits(in: .horizontal) {
            HStack(spacing: AppTheme.Spacing.sm) {
                summaryView
                Spacer(minLength: AppTheme.Spacing.xs)
                trashButton
            }

            VStack(alignment: .leading, spacing: AppTheme.Spacing.xs) {
                summaryView
                HStack {
                    Spacer(minLength: 0)
                    trashButton
                }
            }
        }
        .frame(maxWidth: isEmbeddedInWorkspace ? AppTheme.Layout.readableWorkspaceMaxWidth : nil, alignment: .leading)
        .padding(.horizontal, AppTheme.Spacing.lg)
        .padding(.vertical, AppTheme.Spacing.md)
        .frame(maxWidth: .infinity, alignment: .center)
    }

    // MARK: - Actions

    private func chooseFolder() {
        if let directoryPicker {
            if let picked = directoryPicker() {
                selectedDirectoryURL = picked
                errorMessage = nil
                statusBanner = nil
            }
            return
        }

        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = false
        panel.allowsMultipleSelection = false
        panel.prompt = String(localized: "Select Folder")
        if let current = selectedDirectoryURL {
            panel.directoryURL = current
        }
        if panel.runModal() == .OK, let url = panel.url {
            selectedDirectoryURL = url
            errorMessage = nil
            statusBanner = nil
        }
    }

    private func startScan() {
        guard let directory = selectedDirectoryURL else { return }
        scanTask?.cancel()
        errorMessage = nil
        statusBanner = nil
        isScanning = true
        scanProgress = nil
        let options = DuplicateScanOptions(includeSubdirectories: includeSubdirectories)
        let currentPolicy = keepPolicy

        scanTask = Task {
            do {
                let result = try await DuplicateFileScannerEngine.scan(
                    directoryURL: directory,
                    options: options
                ) { progress in
                    Task { @MainActor in
                        scanProgress = progress
                    }
                }
                guard !Task.isCancelled else { return }
                scanResult = result
                selectedToTrash = DuplicateFileScannerEngine.selectDuplicatesToTrash(
                    in: result.groups,
                    policy: currentPolicy
                )
                isScanning = false
            } catch is CancellationError {
                isScanning = false
            } catch {
                errorMessage = error.localizedDescription
                isScanning = false
            }
        }
    }

    private func toggleSelection(for entry: DuplicateFileEntry, in group: DuplicateGroup, shouldTrash: Bool) {
        let stdURL = entry.url.standardizedFileURL
        if shouldTrash {
            let remainingKept = group.entries.filter {
                $0.url.standardizedFileURL != stdURL && !selectedToTrash.contains($0.url.standardizedFileURL)
            }
            guard !remainingKept.isEmpty else {
                errorMessage = DuplicateScannerError.cannotTrashAllCopiesInGroup(group.sha256Hex).localizedDescription
                return
            }
            selectedToTrash.insert(stdURL)
        } else {
            selectedToTrash.remove(stdURL)
        }
    }

    private func trashSelectedDuplicates() {
        guard let result = scanResult else { return }
        errorMessage = nil
        statusBanner = nil

        do {
            let trashResult = try DuplicateFileScannerEngine.trashDuplicates(
                in: result.groups,
                selectedURLs: selectedToTrash,
                trashHandler: trashHandler
            )

            let trashedSet = Set(trashResult.trashedURLs.map(\.standardizedFileURL))
            selectedToTrash.subtract(trashedSet)

            let updatedGroups: [DuplicateGroup] = result.groups.compactMap { group in
                let remaining = group.entries.filter { !trashedSet.contains($0.url.standardizedFileURL) }
                guard remaining.count >= 2 else { return nil }
                return DuplicateGroup(fileSize: group.fileSize, sha256Hex: group.sha256Hex, entries: remaining)
            }

            scanResult = DuplicateScanResult(
                rootDirectory: result.rootDirectory,
                scannedFileCount: max(0, result.scannedFileCount - trashedSet.count),
                hashedFileCount: result.hashedFileCount,
                groups: updatedGroups
            )

            if !trashedSet.isEmpty {
                if let onRemoveTrashedURLs {
                    onRemoveTrashedURLs(trashedSet)
                } else {
                    AppState.shared?.removeFiles(matchingURLs: trashedSet, recordUndo: false)
                }
            }

            if !trashResult.failures.isEmpty {
                errorMessage = trashResult.failures.map { "\($0.url.lastPathComponent): \($0.reason)" }.joined(separator: "\n")
            }

            let trashedCount = trashResult.trashedURLs.count
            if trashedCount > 0 {
                let formatted = ByteCountFormatter.string(fromByteCount: trashResult.reclaimedBytes, countStyle: .file)
                statusBanner = trashedCount == 1
                    ? String(localized: "Moved 1 duplicate file to Trash (\(formatted) reclaimed).")
                    : String(localized: "Moved \(trashedCount) duplicate files to Trash (\(formatted) reclaimed).")
            }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func handleFolderDrop(providers: [NSItemProvider]) {
        Task {
            for provider in providers {
                if let item = try? await provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) {
                    var targetURL: URL?
                    if let url = item as? URL {
                        targetURL = url
                    } else if let data = item as? Data, let url = URL(dataRepresentation: data, relativeTo: nil) {
                        targetURL = url
                    }
                    if let url = targetURL {
                        var isDir: ObjCBool = false
                        if FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir), isDir.boolValue {
                            await MainActor.run {
                                selectedDirectoryURL = url
                                errorMessage = nil
                                statusBanner = nil
                            }
                            return
                        }
                    }
                }
            }
        }
    }
}
