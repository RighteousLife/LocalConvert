import SwiftUI

struct FileRowView: View {
    @EnvironmentObject var appState: AppState
    let file: DroppedFile
    var isSelected: Bool = false
    var onSelect: (() -> Void)? = nil
    var onQuickLook: (() -> Void)? = nil
    var onCompare: ((BeforeAfterComparisonItem) -> Void)? = nil
    
    @State private var showOptionsSheet = false
    @State private var showTrimSheet = false
    @State private var showTechnicalDetails = false
    @State private var isHovered = false
    @State private var localComparisonItem: BeforeAfterComparisonItem? = nil
    @State private var probedMediaInfo: MediaInfo? = nil
    
    private var liveFile: DroppedFile {
        appState.file(for: file.id) ?? file
    }

    private var isInstantLosslessRemuxEligible: Bool {
        guard let probedMediaInfo else { return false }
        let current = liveFile
        return VideoRemuxEligibilityEvaluator.evaluate(
            sourceFormat: current.detectedFormat,
            targetFormat: current.selectedOutputFormat,
            inputInfo: probedMediaInfo,
            options: current.options
        ).isEligible
    }

    var body: some View {
        let currentFile = liveFile
        HStack(spacing: 12) {
            // File Icon / Bounded Thumbnail
            FileThumbnailView(file: currentFile)
            
            // File Name, Source Format, and File Size
            VStack(alignment: .leading, spacing: 2) {
                Text(currentFile.fileName)
                    .font(AppTheme.Typography.rowTitleMedium)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help(currentFile.url.path)
                
                HStack(spacing: AppTheme.Spacing.xs + 2) {
                    if let format = currentFile.detectedFormat {
                        AppStatusBadge(text: format.displayName, tint: .secondary, style: .rounded)
                        
                        if format.isReadOnly {
                            AppStatusBadge(text: "Read-Only", tint: AppTheme.Colors.warning, style: .rounded)
                                .help(format.capability.limitationNote ?? "Input format is read-only and cannot be selected as an output format.")
                        }
                    } else {
                        AppStatusBadge(text: "Unknown Format", tint: AppTheme.Colors.error, style: .rounded)
                    }
                    
                    Text("•")
                        .font(AppTheme.Typography.rowSubtitle)
                        .foregroundStyle(.tertiary)
                    
                    Text(currentFile.formattedFileSize)
                        .font(AppTheme.Typography.monoCaption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                    
                    if let inFmt = currentFile.detectedFormat,
                       let outFmt = currentFile.selectedOutputFormat,
                       let warning = ConversionRegistry.shared.routeWarning(from: inFmt, to: outFmt) {
                        Image(systemName: "info.circle")
                            .font(.caption2)
                            .foregroundStyle(AppTheme.Colors.warning)
                            .help(warning)
                            .accessibilityLabel(warning)
                    }

                    if let trim = currentFile.options.videoTrim {
                        AppStatusBadge(
                            text: "✂ \(trim.displaySummary)",
                            tint: AppTheme.Colors.accent,
                            style: .rounded
                        )
                        .help("Video Trim (\(String(localized: String.LocalizationValue(trim.mode.rawValue))))")
                        .accessibilityLabel("Video trim active: \(trim.displaySummary)")
                    }

                    if isInstantLosslessRemuxEligible {
                        InstantLosslessRemuxBadge(compact: true)
                    }
                }

                if let relativeSubdir = currentFile.relativeSubdirectoryPath, !relativeSubdir.isEmpty {
                    HStack(spacing: 4) {
                        Image(systemName: "folder")
                            .font(.system(size: 10, weight: .medium))
                        Text(relativeSubdir)
                            .font(AppTheme.Typography.rowSubtitle)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 1.5)
                    .background(AppTheme.Colors.subtleSurface)
                    .clipShape(RoundedRectangle(cornerRadius: AppTheme.Radius.xs))
                    .overlay(
                        RoundedRectangle(cornerRadius: AppTheme.Radius.xs)
                            .strokeBorder(AppTheme.Colors.cardBorder, lineWidth: 0.5)
                    )
                    .help(relativeSubdir)
                    .accessibilityLabel(String(localized: "Subfolder: \(relativeSubdir)"))
                    .accessibilityIdentifier("filerow.relativeSubdirectory")
                }
            }
            .frame(minWidth: 140, alignment: .leading)
            
            Spacer()
            
            // Right Side: Format Selection & Status
            HStack(spacing: 10) {
                // If currently in a running/completed job status, show Output Format Badge and Job Status
                if let jobStatus = findJobStatus(), isJobInProgressOrDone(jobStatus) {
                    if let format = currentFile.selectedOutputFormat {
                        HStack(spacing: 4) {
                            Image(systemName: "arrow.right")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                            Text(format.fileExtension.uppercased())
                                .font(AppTheme.Typography.badgeLabel)
                                .foregroundStyle(.secondary)
                        }
                    }
                    statusView(for: jobStatus)
                } else {
                    // Ready / Idle State
                    if !currentFile.availableOutputFormats.isEmpty {
                        HStack(spacing: AppTheme.Spacing.xs + 2) {
                            Image(systemName: "arrow.right")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            
                            Picker("", selection: outputFormatBinding) {
                                if !recentFormatsForFile.isEmpty {
                                    Section(header: Text("Recent")) {
                                        ForEach(recentFormatsForFile) { format in
                                            Text(format.shortExtensionLabel).tag(Optional(format))
                                        }
                                    }
                                }
                                ForEach(groupedOutputFormats, id: \.group) { section in
                                    Section(header: Text(LocalizedStringKey(section.group.rawValue))) {
                                        ForEach(section.formats) { format in
                                            Text(format.shortExtensionLabel).tag(Optional(format))
                                        }
                                    }
                                }
                            }
                            .labelsHidden()
                            .controlSize(.small)
                            .frame(width: 112)
                            .accessibilityLabel("Target format for \(currentFile.fileName)")
                            
                            // Trim button (for video inputs)
                            if currentFile.detectedFormat?.category == .video {
                                Button(action: { showTrimSheet = true }) {
                                    Image(systemName: currentFile.options.hasVideoTrim ? "scissors.circle.fill" : "scissors")
                                        .font(.caption)
                                        .foregroundStyle(currentFile.options.hasVideoTrim ? AppTheme.Colors.accent : .secondary)
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                                .help(currentFile.options.hasVideoTrim ? "Edit Video Trim..." : "Trim Video...")
                                .accessibilityLabel("Trim video \(currentFile.fileName)")
                                .accessibilityIdentifier("filerow.trimButton")
                            }

                            // Options button (only visible if configurable descriptors exist)
                            if !currentFile.optionDescriptors.isEmpty {
                                Button(action: { showOptionsSheet = true }) {
                                    Image(systemName: "slider.horizontal.3")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                                .help("Conversion options")
                                .accessibilityLabel("Options for \(currentFile.fileName)")
                                .popover(isPresented: $showOptionsSheet) {
                                    LiveFileOptionsPopoverView(
                                        fileID: currentFile.id,
                                        fallbackFile: currentFile,
                                        probedMediaInfo: probedMediaInfo,
                                        onOpenVideoTrim: {
                                            showOptionsSheet = false
                                            showTrimSheet = true
                                        }
                                    )
                                    .environmentObject(appState)
                                }
                            }
                        }
                    } else {
                        Text("No conversions available")
                            .font(AppTheme.Typography.rowSubtitle)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                    }
                    
                    // Ready badge
                    AppStatusBadge(text: "Ready", tint: .secondary)
                }
                
                // Remove File Button (disabled while converting)
                Button(action: { appState.removeFile(currentFile) }) {
                    Image(systemName: "xmark.circle.fill")
                        .font(AppTheme.Typography.subheadline)
                        .foregroundStyle(isHovered ? Color.secondary : Color.secondary.opacity(0.6))
                }
                .buttonStyle(.plain)
                .disabled(appState.isConverting)
                .help("Remove from queue")
                .accessibilityLabel("Remove \(currentFile.fileName)")
            }
        }
        .padding(.horizontal, AppTheme.Spacing.cardInnerPadding)
        .padding(.vertical, AppTheme.Spacing.sm + 2)
        .background {
            AppTheme.Colors.cardBackground
            if isSelected {
                AppTheme.Colors.accentTint.opacity(0.55)
            } else if isHovered {
                Color.primary.opacity(0.03)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: AppTheme.Radius.cardCornerRadius))
        .overlay(
            RoundedRectangle(cornerRadius: AppTheme.Radius.cardCornerRadius)
                .strokeBorder(
                    isSelected
                        ? AppTheme.Colors.accent.opacity(0.65)
                        : (isHovered ? AppTheme.Colors.accent.opacity(0.28) : AppTheme.Colors.cardBorder),
                    lineWidth: isSelected ? 1.5 : 1
                )
        )
        .contentShape(RoundedRectangle(cornerRadius: AppTheme.Radius.cardCornerRadius))
        .onHover { isHovered = $0 }
        .simultaneousGesture(
            TapGesture().onEnded {
                onSelect?()
            }
        )
        .sheet(item: $localComparisonItem) { comparisonItem in
            QuickLookAndCompareView(item: comparisonItem)
                .appPreferredColorScheme()
        }
        .sheet(isPresented: $showTrimSheet) {
            let sheetFile = appState.file(for: file.id) ?? currentFile
            VideoTrimSheetView(file: sheetFile) { trimRange, preferredFormat in
                appState.updateVideoTrim(
                    for: sheetFile.id,
                    trim: trimRange,
                    preferredOutputFormat: preferredFormat
                )
            }
            .appPreferredColorScheme()
        }
        .task(id: file.url) {
            guard file.detectedFormat?.category == .video else {
                probedMediaInfo = nil
                return
            }
            probedMediaInfo = await VideoRemuxEligibilityEvaluator.cachedProbe(for: file.url)
        }
        .draggableOutputFile(completedOutputURL)
    }
    
    // MARK: - Bindings & Helpers

    private var completedOutputURL: URL? {
        if case .completed(let result) = findJobStatus() {
            return result.outputURL
        }
        return nil
    }
    
    private var recentFormatsForFile: [FileFormat] {
        let current = liveFile
        let allowed = current.options.hasVideoTrim ? current.trimEligibleOutputFormats : current.availableOutputFormats
        let recents = AppSettings.shared.recentOutputFormats.filter { allowed.contains($0) }
        return Array(recents.prefix(4))
    }
    
    private var groupedOutputFormats: [(group: FormatGroup, formats: [FileFormat])] {
        let current = liveFile
        let sourceFormats = current.options.hasVideoTrim ? current.trimEligibleOutputFormats : current.availableOutputFormats
        let grouped = Dictionary(grouping: sourceFormats, by: { $0.group })
        return grouped
            .map { (group: $0.key, formats: $0.value.sorted { $0.displayName < $1.displayName }) }
            .sorted { $0.group.sortOrder < $1.group.sortOrder }
    }
    
    private var outputFormatBinding: Binding<FileFormat?> {
        Binding(
            get: { liveFile.selectedOutputFormat },
            set: { newFormat in
                if let format = newFormat {
                    appState.updateOutputFormat(for: file.id, format: format)
                }
            }
        )
    }
    
    private func findJobStatus() -> ConversionJobStatus? {
        QueueQuickLookResolver.jobStatus(for: liveFile, in: appState.conversionManager)
    }
    
    private func isJobInProgressOrDone(_ status: ConversionJobStatus) -> Bool {
        switch status {
        case .converting, .completed, .failed, .cancelled:
            return true
        case .waiting:
            return true
        }
    }
    
    // MARK: - Status View
    
    @ViewBuilder
    private func statusView(for status: ConversionJobStatus) -> some View {
        switch status {
        case .waiting:
            HStack(spacing: 4) {
                ProgressView()
                    .controlSize(.mini)
                Text("Waiting")
                    .font(AppTheme.Typography.rowSubtitle)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .fixedSize(horizontal: true, vertical: false)
            .accessibilityLabel("Waiting in queue")
        
        case .converting(let progress):
            HStack(spacing: 6) {
                if let fraction = progress.fractionCompleted {
                    ProgressView(value: fraction)
                        .frame(width: 70)
                        .controlSize(.small)
                        .accessibilityLabel("\(Int(fraction * 100)) percent converted")
                } else {
                    ProgressView()
                        .controlSize(.mini)
                }
                
                Text("Converting")
                    .font(AppTheme.Typography.badgeLabel)
                    .foregroundStyle(AppTheme.Colors.info)
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
            }
            .help(progress.statusMessage)
        
        case .completed(let result):
            let effectiveOutputBytes: Int64 = result.fileSize > 0
                ? result.fileSize
                : ((try? FileManager.default.attributesOfItem(atPath: result.outputURL.path)[.size] as? NSNumber)?.int64Value ?? 0)
            let savingsSummary = SizeSavingsFormatter.format(
                inputBytes: liveFile.fileSize,
                outputBytes: effectiveOutputBytes
            )
            let comparisonItem = BeforeAfterComparisonSupport.makeComparisonItem(
                for: liveFile,
                status: status
            )
            let previewURL = QueueQuickLookResolver.resolvePreviewURL(
                for: liveFile,
                status: status
            )
            ViewThatFits(in: .horizontal) {
                HStack(spacing: AppTheme.Spacing.xs + 2) {
                    completedStatusLabel(for: result)
                    if let savingsSummary {
                        SizeSavingsBadge(summary: savingsSummary)
                            .accessibilityIdentifier("filerow.sizeSavingsBadge")
                    }
                    completedQuickActionButtons(
                        result: result,
                        comparisonItem: comparisonItem,
                        previewURL: previewURL
                    )
                }

                VStack(alignment: .trailing, spacing: AppTheme.Spacing.xxs) {
                    HStack(spacing: AppTheme.Spacing.xs + 2) {
                        completedStatusLabel(for: result)
                        completedQuickActionButtons(
                            result: result,
                            comparisonItem: comparisonItem,
                            previewURL: previewURL
                        )
                    }
                    if let savingsSummary {
                        SizeSavingsBadge(summary: savingsSummary)
                            .accessibilityIdentifier("filerow.sizeSavingsBadge")
                    }
                }
            }
        
        case .failed(let error):
            HStack(spacing: AppTheme.Spacing.xs) {
                Label("Failed", systemImage: "exclamationmark.triangle.fill")
                    .font(AppTheme.Typography.badgeLabel)
                    .foregroundStyle(AppTheme.Colors.error)
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
                
                Text(error.userFacingMessage)
                    .font(AppTheme.Typography.rowSubtitle)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .truncationMode(.tail)
                    .frame(maxWidth: 210, alignment: .trailing)
                
                let hasExtraDetails = (error.technicalDetails?.isEmpty == false) || error.userFacingMessage.count > 48
                if hasExtraDetails {
                    Button(action: { showTechnicalDetails = true }) {
                        Image(systemName: "info.circle")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.borderless)
                    .help("Error & Diagnostic Details")
                    .accessibilityLabel("Show error details")
                    .popover(isPresented: $showTechnicalDetails) {
                        VStack(alignment: .leading, spacing: AppTheme.Spacing.sm) {
                            Text("Error Details")
                                .font(AppTheme.Typography.sectionHeader)
                            Text(error.userFacingMessage)
                                .font(AppTheme.Typography.rowSubtitle)
                                .foregroundStyle(.secondary)
                                .textSelection(.enabled)
                            if let details = error.technicalDetails, !details.isEmpty {
                                AppDivider()
                                Text("Technical Diagnostic Details")
                                    .font(AppTheme.Typography.rowTitleMedium)
                                ScrollView {
                                    Text(details)
                                        .font(AppTheme.Typography.rowSubtitle.monospaced())
                                        .textSelection(.enabled)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                }
                                .frame(height: 130)
                                .padding(AppTheme.Spacing.xs + 2)
                                .background(AppTheme.Colors.subtleSurface)
                                .clipShape(RoundedRectangle(cornerRadius: AppTheme.Radius.sm))
                            }
                        }
                        .frame(width: 340)
                        .padding(AppTheme.Spacing.lg)
                    }
                }
            }
            .help(error.userFacingMessage)
            .accessibilityLabel("Conversion failed: \(error.userFacingMessage)")
        
        case .cancelled:
            AppStatusBadge(text: "Cancelled", tint: .secondary)
                .accessibilityLabel("Conversion cancelled")
        }
    }

    @ViewBuilder
    private func completedStatusLabel(for result: ConversionResult) -> some View {
        Label("Completed", systemImage: "checkmark.circle.fill")
            .font(AppTheme.Typography.badgeLabel)
            .foregroundStyle(AppTheme.Colors.success)
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
            .help("Drag row to export \(result.outputURL.lastPathComponent)")
            .accessibilityLabel("Conversion completed: \(result.outputURL.lastPathComponent)")
    }

    @ViewBuilder
    private func completedQuickActionButtons(
        result: ConversionResult,
        comparisonItem: BeforeAfterComparisonItem?,
        previewURL: URL?
    ) -> some View {
        HStack(spacing: AppTheme.Spacing.xs) {
            if let comparisonItem {
                Button(action: {
                    onSelect?()
                    if let onCompare {
                        onCompare(comparisonItem)
                    } else {
                        localComparisonItem = comparisonItem
                    }
                }) {
                    Image(systemName: "square.split.2x1")
                        .font(AppTheme.Typography.caption)
                        .foregroundStyle(AppTheme.Colors.accent)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .help("Compare before & after")
                .accessibilityLabel("Compare before and after for \(liveFile.fileName)")
                .accessibilityIdentifier("filerow.compareButton")
            } else if previewURL != nil, let onQuickLook {
                Button(action: {
                    onSelect?()
                    onQuickLook()
                }) {
                    Image(systemName: "eye")
                        .font(AppTheme.Typography.caption)
                        .foregroundStyle(AppTheme.Colors.accent)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .help("Quick Look preview (Space)")
                .accessibilityLabel("Quick Look \(liveFile.fileName)")
                .accessibilityIdentifier("filerow.quickLookButton")
            }

            revealOutputButton(for: result)
        }
        .fixedSize(horizontal: true, vertical: false)
    }

    @ViewBuilder
    private func revealOutputButton(for result: ConversionResult) -> some View {
        Button(action: {
            NSWorkspace.shared.activateFileViewerSelecting([result.outputURL])
        }) {
            Image(systemName: "arrow.right.circle")
                .font(AppTheme.Typography.caption)
                .foregroundStyle(AppTheme.Colors.accent)
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
        .help("Show \(result.outputURL.lastPathComponent) in Finder")
        .accessibilityLabel("Show output in Finder")
    }
}

// MARK: - Size-Delta / Savings Formatter & Badge

enum SizeDeltaDirection: Equatable, Sendable {
    case smaller(percent: Int)
    case larger(percent: Int)
    case same

    var isSavings: Bool {
        if case .smaller = self { return true }
        return false
    }

    var isLarger: Bool {
        if case .larger = self { return true }
        return false
    }
}

struct SizeSavingsSummary: Equatable, Sendable {
    let inputBytes: Int64
    let outputBytes: Int64
    let beforeFormatted: String
    let afterFormatted: String
    let direction: SizeDeltaDirection
    let deltaText: String
    let badgeText: String

    var accessibilityDescription: String {
        "Size changed from \(beforeFormatted) to \(afterFormatted), \(deltaText)"
    }
}

enum SizeSavingsFormatter: Sendable {
    static func format(inputBytes: Int64?, outputBytes: Int64?) -> SizeSavingsSummary? {
        guard let inputBytes, let outputBytes, inputBytes > 0, outputBytes > 0 else {
            return nil
        }

        let beforeFormatted = ByteCountFormatter.string(fromByteCount: inputBytes, countStyle: .file)
        let afterFormatted = ByteCountFormatter.string(fromByteCount: outputBytes, countStyle: .file)

        let direction: SizeDeltaDirection
        let deltaText: String

        if outputBytes < inputBytes {
            let pct = Int(((Double(inputBytes - outputBytes) / Double(inputBytes)) * 100.0).rounded())
            direction = .smaller(percent: pct)
            deltaText = pct > 0 ? "\(pct)% smaller" : "<1% smaller"
        } else if outputBytes > inputBytes {
            let pct = Int(((Double(outputBytes - inputBytes) / Double(inputBytes)) * 100.0).rounded())
            direction = .larger(percent: pct)
            deltaText = pct > 0 ? "+\(pct)% larger" : "+<1% larger"
        } else {
            direction = .same
            deltaText = "0% same"
        }

        return SizeSavingsSummary(
            inputBytes: inputBytes,
            outputBytes: outputBytes,
            beforeFormatted: beforeFormatted,
            afterFormatted: afterFormatted,
            direction: direction,
            deltaText: deltaText,
            badgeText: "\(beforeFormatted) → \(afterFormatted) · \(deltaText)"
        )
    }
}

enum SizeSavingsBadgeTone: Equatable, Sendable {
    case reduction
    case increase
    case neutral
}

struct SizeSavingsBadge: View {
    let summary: SizeSavingsSummary

    static func tone(for direction: SizeDeltaDirection) -> SizeSavingsBadgeTone {
        if direction.isSavings {
            return .reduction
        } else if direction.isLarger {
            return .increase
        }
        return .neutral
    }

    private var tone: SizeSavingsBadgeTone {
        Self.tone(for: summary.direction)
    }

    private var tint: Color {
        switch tone {
        case .reduction: return AppTheme.Colors.success
        case .increase: return AppTheme.Colors.warning
        case .neutral: return .secondary
        }
    }

    private var backgroundFill: Color {
        switch tone {
        case .reduction: return AppTheme.Colors.successTint
        case .increase: return AppTheme.Colors.warningTint
        case .neutral: return AppTheme.Colors.neutralTint
        }
    }

    private var borderStroke: Color {
        switch tone {
        case .reduction: return AppTheme.Colors.success.opacity(0.28)
        case .increase: return AppTheme.Colors.warning.opacity(0.32)
        case .neutral: return AppTheme.Colors.cardBorder
        }
    }

    private var directionIconName: String? {
        switch tone {
        case .reduction: return "arrow.down.right"
        case .increase: return "arrow.up.right"
        case .neutral: return nil
        }
    }

    var body: some View {
        HStack(spacing: 3) {
            if let directionIconName {
                Image(systemName: directionIconName)
                    .font(.system(size: 9, weight: .semibold))
            }
            Text(summary.badgeText)
                .font(AppTheme.Typography.badgeLabel)
                .lineLimit(1)
        }
        .fixedSize(horizontal: true, vertical: false)
        .padding(.horizontal, 7)
        .padding(.vertical, 2.5)
        .background(backgroundFill)
        .foregroundStyle(tint)
        .clipShape(RoundedRectangle(cornerRadius: AppTheme.Radius.xs))
        .overlay(
            RoundedRectangle(cornerRadius: AppTheme.Radius.xs)
                .strokeBorder(borderStroke, lineWidth: 0.75)
        )
        .accessibilityLabel(summary.accessibilityDescription)
    }
}

// MARK: - Live Popover Host

private struct LiveFileOptionsPopoverView: View {
    @EnvironmentObject var appState: AppState
    let fileID: UUID
    let fallbackFile: DroppedFile
    var probedMediaInfo: MediaInfo? = nil
    var onOpenVideoTrim: (() -> Void)? = nil

    var body: some View {
        let current = appState.file(for: fileID) ?? fallbackFile
        FileOptionsView(
            options: appState.optionsBinding(for: fileID),
            descriptors: current.optionDescriptors,
            fileName: current.fileName,
            inputFormat: current.detectedFormat,
            outputFormat: current.selectedOutputFormat,
            fileSizeBytes: current.fileSize,
            probedMediaInfo: probedMediaInfo,
            onOpenVideoTrim: onOpenVideoTrim
        )
    }
}

// MARK: - File Thumbnail View

struct FileThumbnailView: View {
    let file: DroppedFile
    @State private var thumbnailImage: NSImage?
    
    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: AppTheme.Radius.sm)
                .fill(AppTheme.Colors.subtleSurface)
                .frame(width: 32, height: 32)
                .overlay(
                    RoundedRectangle(cornerRadius: AppTheme.Radius.sm)
                        .strokeBorder(AppTheme.Colors.cardBorder, lineWidth: 0.75)
                )

            if let image = thumbnailImage {
                Image(nsImage: image)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
                    .frame(width: 30, height: 30)
                    .clipShape(RoundedRectangle(cornerRadius: AppTheme.Radius.xs + 1))
            } else {
                Image(systemName: file.detectedFormat?.category.systemImage ?? "doc.questionmark")
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(file.detectedFormat != nil ? AppTheme.Colors.accent : Color.secondary)
            }
        }
        .accessibilityHidden(true)
        .task(id: file.url) {
            if file.detectedFormat?.category == .image {
                let url = file.url
                let image = await Task.detached(priority: .userInitiated) { () -> NSImage? in
                    if let cgImage = ImageProcessor.createThumbnail(from: url, maxPixelSize: 56) {
                        return NSImage(cgImage: cgImage, size: NSSize(width: 28, height: 28))
                    }
                    return nil
                }.value
                self.thumbnailImage = image
            }
        }
    }
}
