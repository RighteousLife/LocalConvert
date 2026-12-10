import SwiftUI
import AppKit
import UniformTypeIdentifiers

/// Multi-file batch metadata editor and EXIF timestamp shifter for JPEG, PNG, HEIC, TIFF, and WebP images.
struct BatchMetadataEditorSectionView: View {
    @Binding var urls: [URL]

    @State private var previews: [BatchMetadataFilePreview] = []
    @State private var dateShift = EXIFDateShift()
    @State private var author: String = ""
    @State private var copyright: String = ""
    @State private var title: String = ""
    @State private var descriptionText: String = ""
    @State private var keywordsText: String = ""
    @State private var stripGPS: Bool = false

    @State private var isLoadingPreviews: Bool = false
    @State private var isApplying: Bool = false
    @State private var isDropTargeted: Bool = false
    @State private var lastResults: [BatchMetadataResult] = []
    @State private var errorMessage: String? = nil

    private struct PreviewTaskKey: Equatable {
        let urls: [URL]
        let dateShift: EXIFDateShift
    }

    private static let previewDateFormatter: DateFormatter = {
        let df = DateFormatter()
        df.locale = Locale(identifier: "en_US_POSIX")
        df.timeZone = TimeZone(secondsFromGMT: 0)
        df.calendar = Calendar(identifier: .gregorian)
        df.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return df
    }()

    private var supportedURLs: [URL] {
        previews.filter(\.isSupported).map(\.url)
    }

    private var hasAnyEdits: Bool {
        !dateShift.isZero
            || !author.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || !copyright.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || !descriptionText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || !keywordsText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || stripGPS
    }

    private var canApply: Bool {
        !supportedURLs.isEmpty && hasAnyEdits && !isApplying
    }

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: AppTheme.Spacing.md) {
                    if let errorMessage {
                        AppInfoBanner(
                            style: .error,
                            message: errorMessage,
                            onDismiss: { self.errorMessage = nil }
                        )
                    } else if !lastResults.isEmpty {
                        let count = lastResults.count
                        let summary = count == 1
                            ? String(localized: "Saved updated metadata copy for 1 image.")
                            : String(localized: "Saved updated metadata copies for \(count) images.")
                        AppInfoBanner(
                            style: .success,
                            message: summary,
                            actionTitle: String(localized: "Reveal in Finder"),
                            onAction: {
                                NSWorkspace.shared.activateFileViewerSelecting(lastResults.map(\.outputURL))
                            },
                            onDismiss: {
                                lastResults = []
                            }
                        )
                    }

                    filesSelectionCard
                    dateShiftCard
                    batchTagsCard
                }
                .frame(maxWidth: AppTheme.Layout.readableDetailMaxWidth)
                .padding(.horizontal, AppTheme.Spacing.xl)
                .padding(.vertical, AppTheme.Spacing.md)
                .frame(maxWidth: .infinity, alignment: .center)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .layoutPriority(0)

            AppBottomActionBar {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: AppTheme.Spacing.sm) {
                        bottomStatusText
                        Spacer(minLength: AppTheme.Spacing.sm)
                        saveCopiesButton
                    }

                    VStack(alignment: .leading, spacing: AppTheme.Spacing.xs) {
                        bottomStatusText
                        HStack(spacing: AppTheme.Spacing.sm) {
                            Spacer(minLength: 0)
                            saveCopiesButton
                        }
                    }
                }
                .frame(maxWidth: AppTheme.Layout.readableDetailMaxWidth)
                .frame(maxWidth: .infinity, alignment: .center)
            }
            .fixedSize(horizontal: false, vertical: true)
            .layoutPriority(1)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .task(id: PreviewTaskKey(urls: urls, dateShift: dateShift)) {
            await refreshPreviews()
        }
    }

    // MARK: - Cards

    private var filesSelectionCard: some View {
        AppCard(
            verbatimTitle: urls.isEmpty
                ? String(localized: "Batch Images")
                : String(localized: "Batch Images (\(urls.count))"),
            icon: "photo.stack"
        ) {
            VStack(alignment: .leading, spacing: AppTheme.Spacing.sm) {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: AppTheme.Spacing.sm) {
                        Text("Supports JPEG, PNG, HEIC, TIFF, and WebP.")
                            .font(AppTheme.Typography.rowSubtitle)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.tail)
                        Spacer(minLength: AppTheme.Spacing.xs)
                        fileActionButtons
                    }

                    VStack(alignment: .leading, spacing: AppTheme.Spacing.xs) {
                        Text("Supports JPEG, PNG, HEIC, TIFF, and WebP.")
                            .font(AppTheme.Typography.rowSubtitle)
                            .foregroundStyle(.secondary)
                        fileActionButtons
                    }
                }

                if urls.isEmpty {
                    VStack(spacing: AppTheme.Spacing.xs) {
                        Image(systemName: "photo.on.rectangle.angled")
                            .font(.title2)
                            .foregroundStyle(isDropTargeted ? AppTheme.Colors.accent : .secondary)
                        Text("Drop multiple images here or click Add Images...")
                            .font(AppTheme.Typography.rowTitle)
                            .foregroundStyle(isDropTargeted ? AppTheme.Colors.accent : .primary)
                            .multilineTextAlignment(.center)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, AppTheme.Spacing.lg)
                    .padding(.horizontal, AppTheme.Spacing.md)
                    .background(isDropTargeted ? AppTheme.Colors.accentTint : AppTheme.Colors.subtleSurface)
                    .clipShape(RoundedRectangle(cornerRadius: AppTheme.Radius.sm))
                    .overlay(
                        RoundedRectangle(cornerRadius: AppTheme.Radius.sm)
                            .strokeBorder(
                                isDropTargeted ? AppTheme.Colors.accent : AppTheme.Colors.cardBorder,
                                style: StrokeStyle(lineWidth: isDropTargeted ? 1.5 : 1, dash: [5, 3])
                            )
                    )
                } else {
                    if isLoadingPreviews && previews.isEmpty {
                        HStack(spacing: AppTheme.Spacing.sm) {
                            ProgressView()
                                .controlSize(.small)
                            Text("Inspecting EXIF dates and tags...")
                                .font(AppTheme.Typography.rowSubtitle)
                                .foregroundStyle(.secondary)
                        }
                        .padding(.vertical, AppTheme.Spacing.xs)
                    }

                    LazyVStack(spacing: 0) {
                        ForEach(Array(previews.enumerated()), id: \.element.id) { index, preview in
                            if index > 0 {
                                AppDivider()
                            }
                            previewRow(preview)
                        }
                    }
                    .background(AppTheme.Colors.subtleSurface.opacity(0.6))
                    .clipShape(RoundedRectangle(cornerRadius: AppTheme.Radius.sm))
                    .overlay(
                        RoundedRectangle(cornerRadius: AppTheme.Radius.sm)
                            .strokeBorder(
                                isDropTargeted ? AppTheme.Colors.accent : AppTheme.Colors.cardBorder,
                                lineWidth: isDropTargeted ? 1.5 : 1
                            )
                    )
                }
            }
            .onDrop(of: [.fileURL], isTargeted: $isDropTargeted) { providers in
                handleDrop(providers: providers)
                return true
            }
        }
    }

    private var fileActionButtons: some View {
        HStack(spacing: AppTheme.Spacing.xs) {
            Button {
                chooseImages()
            } label: {
                Label("Add Images...", systemImage: "plus")
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .fixedSize(horizontal: true, vertical: false)
            .accessibilityIdentifier("metadata.batch.addFiles")

            if !urls.isEmpty {
                Button("Clear") {
                    urls = []
                    previews = []
                    lastResults = []
                    errorMessage = nil
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .fixedSize(horizontal: true, vertical: false)
                .accessibilityIdentifier("metadata.batch.clearFiles")
            }
        }
        .fixedSize(horizontal: true, vertical: false)
    }

    @ViewBuilder
    private func previewRow(_ preview: BatchMetadataFilePreview) -> some View {
        HStack(alignment: .center, spacing: AppTheme.Spacing.sm) {
            Image(systemName: preview.isSupported ? "photo" : "exclamationmark.triangle")
                .font(.caption)
                .foregroundStyle(preview.isSupported ? AppTheme.Colors.accent : AppTheme.Colors.warning)
                .frame(width: 18)

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: AppTheme.Spacing.xs) {
                    Text(preview.url.lastPathComponent)
                        .font(AppTheme.Typography.rowTitleMedium)
                        .lineLimit(1)
                        .truncationMode(.middle)

                    if !preview.isSupported {
                        AppStatusBadge(text: "Unsupported", tint: AppTheme.Colors.warning, style: .rounded)
                    }
                }

                HStack(spacing: AppTheme.Spacing.sm) {
                    Text(datePreviewText(for: preview))
                        .font(AppTheme.Typography.rowSubtitle.monospaced())
                        .foregroundStyle(
                            (!dateShift.isZero && preview.originalDate != nil)
                                ? AppTheme.Colors.accent
                                : .secondary
                        )
                        .lineLimit(1)
                        .truncationMode(.tail)

                    if let existingSummary = authorCopyrightSummary(for: preview) {
                        Text(existingSummary)
                            .font(AppTheme.Typography.rowSubtitle)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }
                }
            }

            Spacer(minLength: AppTheme.Spacing.xs)

            Button {
                urls.removeAll { $0 == preview.url }
            } label: {
                Image(systemName: "xmark")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Remove \(preview.url.lastPathComponent) from batch")
        }
        .padding(.horizontal, AppTheme.Spacing.sm)
        .padding(.vertical, AppTheme.Spacing.xs + 2)
    }

    private var dateShiftCard: some View {
        AppCard(title: "EXIF Date Shift", icon: "clock.arrow.2.circlepath") {
            VStack(alignment: .leading, spacing: AppTheme.Spacing.sm) {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: AppTheme.Spacing.md) {
                        shiftControl(
                            title: String(localized: "Days"),
                            value: $dateShift.days,
                            range: -36_500...36_500,
                            identifier: "metadata.batch.shiftDays"
                        )
                        shiftControl(
                            title: String(localized: "Hours"),
                            value: $dateShift.hours,
                            range: -8_760...8_760,
                            identifier: "metadata.batch.shiftHours"
                        )
                        shiftControl(
                            title: String(localized: "Minutes"),
                            value: $dateShift.minutes,
                            range: -525_600...525_600,
                            identifier: "metadata.batch.shiftMinutes"
                        )
                        Spacer(minLength: 0)
                        if !dateShift.isZero {
                            resetShiftButton
                        }
                    }

                    VStack(alignment: .leading, spacing: AppTheme.Spacing.xs) {
                        HStack(spacing: AppTheme.Spacing.sm) {
                            shiftControl(
                                title: String(localized: "Days"),
                                value: $dateShift.days,
                                range: -36_500...36_500,
                                identifier: "metadata.batch.shiftDays"
                            )
                            shiftControl(
                                title: String(localized: "Hours"),
                                value: $dateShift.hours,
                                range: -8_760...8_760,
                                identifier: "metadata.batch.shiftHours"
                            )
                        }
                        HStack(spacing: AppTheme.Spacing.sm) {
                            shiftControl(
                                title: String(localized: "Minutes"),
                                value: $dateShift.minutes,
                                range: -525_600...525_600,
                                identifier: "metadata.batch.shiftMinutes"
                            )
                            Spacer(minLength: 0)
                            if !dateShift.isZero {
                                resetShiftButton
                            }
                        }
                    }
                }

                Text("Shifts existing EXIF DateTimeOriginal, DateTimeDigitized, and TIFF DateTime tags (positive = forward, negative = backward).")
                    .font(AppTheme.Typography.rowSubtitle)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var resetShiftButton: some View {
        Button("Reset") {
            dateShift = EXIFDateShift()
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
        .fixedSize(horizontal: true, vertical: false)
        .accessibilityLabel("Reset EXIF date shift")
    }

    private func shiftControl(
        title: String,
        value: Binding<Int>,
        range: ClosedRange<Int>,
        identifier: String
    ) -> some View {
        HStack(spacing: AppTheme.Spacing.xs) {
            Text(title)
                .font(AppTheme.Typography.rowSubtitle)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: true, vertical: false)

            TextField("0", value: value, format: .number)
                .textFieldStyle(.roundedBorder)
                .controlSize(.small)
                .monospacedDigit()
                .frame(width: 60)
                .accessibilityLabel("\(title) offset")
                .accessibilityIdentifier(identifier)

            Stepper("", value: value, in: range)
                .labelsHidden()
                .controlSize(.small)
                .accessibilityLabel("Adjust \(title)")
                .accessibilityIdentifier("\(identifier).stepper")
        }
        .fixedSize(horizontal: true, vertical: false)
    }

    private var batchTagsCard: some View {
        AppCard(title: "Batch Tags & Privacy", icon: "tag.square") {
            VStack(alignment: .leading, spacing: AppTheme.Spacing.sm) {
                tagFieldRow(
                    label: String(localized: "Author"),
                    prompt: String(localized: "Photographer or creator (optional)"),
                    text: $author,
                    identifier: "metadata.batch.author"
                )
                tagFieldRow(
                    label: String(localized: "Copyright"),
                    prompt: String(localized: "© Copyright notice (optional)"),
                    text: $copyright,
                    identifier: "metadata.batch.copyright"
                )
                tagFieldRow(
                    label: String(localized: "Title"),
                    prompt: String(localized: "Title / Object Name (optional)"),
                    text: $title,
                    identifier: "metadata.batch.title"
                )
                tagFieldRow(
                    label: String(localized: "Description"),
                    prompt: String(localized: "Caption or description (optional)"),
                    text: $descriptionText,
                    identifier: "metadata.batch.description"
                )
                tagFieldRow(
                    label: String(localized: "Keywords"),
                    prompt: String(localized: "Comma-separated keywords (optional)"),
                    text: $keywordsText,
                    identifier: "metadata.batch.keywords"
                )

                AppDivider()

                Toggle("Strip GPS Location", isOn: $stripGPS)
                    .font(AppTheme.Typography.rowTitle)
                    .accessibilityIdentifier("metadata.batch.stripGPS")

                Text("Blank fields leave each file's existing tags unchanged. Original source files are never modified.")
                    .font(AppTheme.Typography.rowSubtitle)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func tagFieldRow(
        label: String,
        prompt: String,
        text: Binding<String>,
        identifier: String
    ) -> some View {
        HStack(alignment: .center, spacing: AppTheme.Spacing.md) {
            Text(label)
                .font(AppTheme.Typography.rowSubtitle)
                .foregroundStyle(.secondary)
                .frame(width: 96, alignment: .trailing)

            TextField(prompt, text: text)
                .textFieldStyle(.roundedBorder)
                .accessibilityLabel(label)
                .accessibilityIdentifier(identifier)
        }
    }

    // MARK: - Bottom Action Bar Views

    @ViewBuilder
    private var bottomStatusText: some View {
        let supportedCount = supportedURLs.count
        if isApplying {
            HStack(spacing: AppTheme.Spacing.xs) {
                ProgressView()
                    .controlSize(.small)
                Text("Writing updated copies...")
                    .font(AppTheme.Typography.rowSubtitle)
                    .foregroundStyle(.secondary)
            }
        } else if urls.isEmpty {
            Text("Add images to edit tags or shift EXIF timestamps.")
                .font(AppTheme.Typography.rowSubtitle)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.tail)
        } else if supportedCount == 0 {
            Text("No supported images (JPEG, PNG, HEIC, TIFF, WebP) in batch.")
                .font(AppTheme.Typography.rowSubtitle)
                .foregroundStyle(AppTheme.Colors.warning)
                .lineLimit(1)
                .truncationMode(.tail)
        } else {
            Text(
                supportedCount == 1
                    ? String(localized: "1 supported image ready")
                    : String(localized: "\(supportedCount) supported images ready")
            )
            .font(AppTheme.Typography.rowSubtitle)
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .truncationMode(.tail)
        }
    }

    private var saveCopiesButton: some View {
        Button {
            presentSaveFolderPanel()
        } label: {
            HStack(spacing: AppTheme.Spacing.xs + 2) {
                if isApplying {
                    ProgressView()
                        .controlSize(.small)
                }
                Text("Save Updated Copies...")
                    .fontWeight(.semibold)
                    .lineLimit(1)
            }
        }
        .buttonStyle(.borderedProminent)
        .controlSize(.regular)
        .fixedSize(horizontal: true, vertical: false)
        .disabled(!canApply)
        .help("Choose an output folder to save updated copies without touching the originals")
        .accessibilityIdentifier("metadata.batch.apply")
    }

    // MARK: - Helpers & Actions

    private func datePreviewText(for preview: BatchMetadataFilePreview) -> String {
        guard let original = preview.originalDate else {
            return String(localized: "No EXIF date")
        }
        let oldString = Self.previewDateFormatter.string(from: original)
        if let shifted = preview.shiftedDate, !dateShift.isZero {
            let newString = Self.previewDateFormatter.string(from: shifted)
            return "\(oldString) → \(newString)"
        }
        return oldString
    }

    private func authorCopyrightSummary(for preview: BatchMetadataFilePreview) -> String? {
        var parts: [String] = []
        if let author = preview.existingAuthor {
            parts.append(author)
        }
        if let copyright = preview.existingCopyright {
            parts.append(copyright)
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    private func refreshPreviews() async {
        guard !urls.isEmpty else {
            previews = []
            isLoadingPreviews = false
            return
        }
        isLoadingPreviews = true
        let currentURLs = urls
        let currentShift = dateShift
        let loaded = await BatchMetadataEditorService.preview(urls: currentURLs, dateShift: currentShift)
        guard !Task.isCancelled, urls == currentURLs else { return }
        previews = loaded
        isLoadingPreviews = false
    }

    private func chooseImages() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        panel.allowedContentTypes = [.jpeg, .png, .heic, .tiff, .webP]
        panel.prompt = String(localized: "Add")
        if panel.runModal() == .OK, !panel.urls.isEmpty {
            appendUniqueURLs(panel.urls)
        }
    }

    private func presentSaveFolderPanel() {
        let targets = supportedURLs
        guard !targets.isEmpty else { return }

        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.directoryURL = targets.first?.deletingLastPathComponent()
        panel.prompt = String(localized: "Save Copies Here")
        panel.message = String(localized: "Choose a destination folder for updated metadata copies. Original files remain untouched.")

        guard panel.runModal() == .OK, let outputDirectory = panel.url else {
            return
        }

        let parsedKeywords = keywordsText
            .split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }

        let request = BatchMetadataEditRequest(
            dateShift: dateShift,
            author: author.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : author,
            copyright: copyright.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : copyright,
            title: title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : title,
            descriptionText: descriptionText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : descriptionText,
            keywords: parsedKeywords.isEmpty ? nil : parsedKeywords,
            stripGPS: stripGPS
        )

        isApplying = true
        errorMessage = nil
        lastResults = []

        Task { @MainActor in
            do {
                let results = try await BatchMetadataEditorService.applyBatch(
                    urls: targets,
                    request: request,
                    outputDirectory: outputDirectory,
                    existingFileHandling: AppSettings.shared.existingFileHandling
                )
                lastResults = results
                isApplying = false
            } catch is CancellationError {
                isApplying = false
            } catch {
                errorMessage = error.localizedDescription
                isApplying = false
            }
        }
    }

    private func appendUniqueURLs(_ incoming: [URL]) {
        var seen = Set(urls.map { $0.standardizedFileURL.path })
        var updated = urls
        for url in incoming {
            let key = url.standardizedFileURL.path
            if !seen.contains(key) {
                seen.insert(key)
                updated.append(url)
            }
        }
        urls = updated
        lastResults = []
        errorMessage = nil
    }

    private func handleDrop(providers: [NSItemProvider]) {
        Task { @MainActor in
            var dropped: [URL] = []
            for provider in providers {
                if let url = await loadFileURL(from: provider) {
                    dropped.append(url)
                }
            }
            if !dropped.isEmpty {
                appendUniqueURLs(dropped)
            }
        }
    }

    private func loadFileURL(from provider: NSItemProvider) async -> URL? {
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
