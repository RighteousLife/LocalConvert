import SwiftUI
import AppKit

// MARK: - Before / After & Objective Quality Inspector View

struct ImageComparisonView: View {
    let sourceURL: URL?
    let outputFormat: FileFormat
    let config: ImageToolboxConfig
    let snapshot: ImageComparisonSnapshot?
    let isLoading: Bool
    let statusText: String
    let onRefresh: () -> Void
    let onCancel: () -> Void
    var onSelectOutputFormat: ((FileFormat) -> Void)? = nil
    var onApplyRecommendation: ((ImageTargetSizeRecommendation) -> Void)? = nil

    @State private var showDifferenceMap: Bool = false
    @State private var selectedComparisonCodecs: Set<FileFormat> = [.jxl, .webp, .heic, .png, .jpg]
    @State private var targetSizeInput: String = "500"
    @State private var targetSizeUnitIsMB: Bool = false
    @StateObject private var codecController = ImageCodecComparisonController()

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: AppTheme.Spacing.md) {
                if let qr = snapshot?.qualityReport, qr.differenceMapImage != nil {
                    ViewThatFits(in: .horizontal) {
                        HStack {
                            comparisonModePicker
                            Spacer()
                            recomputeComparisonButton
                        }

                        VStack(alignment: .leading, spacing: AppTheme.Spacing.xs) {
                            comparisonModePicker
                            recomputeComparisonButton
                        }
                    }
                }

                if showDifferenceMap, let diffImg = snapshot?.qualityReport?.differenceMapImage {
                    AppCard(title: "Amplified Pixel Difference Heatmap (4× Gain)", icon: "waveform.path.ecg.rectangle") {
                        VStack(alignment: .leading, spacing: AppTheme.Spacing.sm) {
                            Image(nsImage: diffImg)
                                .resizable()
                                .scaledToFit()
                                .frame(minHeight: 280, maxHeight: 380)
                                .frame(maxWidth: .infinity)
                                .background(Color.black)
                                .clipShape(RoundedRectangle(cornerRadius: AppTheme.Radius.sm))
                            Text("Dark blue/black indicates near-zero delta; yellow/magenta highlights pixel shift or compression residuals.")
                                .font(AppTheme.Typography.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                } else {
                    ImageLivePreviewCanvas(
                        beforeImage: snapshot?.beforeImage,
                        afterImage: snapshot?.afterImage,
                        beforeFormat: snapshot?.beforeFormat ?? (sourceURL?.pathExtension.uppercased() ?? "INPUT"),
                        afterFormat: snapshot?.afterFormat ?? outputFormat.shortExtensionLabel,
                        telemetry: snapshot?.telemetry,
                        isLoading: isLoading,
                        statusText: statusText,
                        minCanvasHeight: 300,
                        showFullRenderButton: true,
                        fullRenderButtonTitle: "Render Full Comparison",
                        emptyTitle: "Full-Resolution Before / After Inspector",
                        emptySubtitle: "Click Render Full Comparison to encode full-resolution \(outputFormat.shortExtensionLabel) bytes in memory and measure PSNR, SSIM, MSE, MAE & visual difference map.",
                        onRenderFull: onRefresh,
                        onCancel: onCancel
                    )
                }

                if let qr = snapshot?.qualityReport {
                    AppCard(title: "Objective Image Quality Metrics (\(qr.comparedWidth)×\(qr.comparedHeight) sRGB)", icon: "chart.bar.xaxis") {
                        VStack(alignment: .leading, spacing: AppTheme.Spacing.sm) {
                            LazyVGrid(columns: [GridItem(.adaptive(minimum: 130), spacing: AppTheme.Spacing.md)], alignment: .leading, spacing: AppTheme.Spacing.sm) {
                                metricBox(
                                    label: "PSNR (Higher = Better)",
                                    value: qr.psnrDB.isInfinite ? "∞ dB (Exact)" : String(format: "%.2f dB", qr.psnrDB)
                                )
                                metricBox(
                                    label: "SSIM (1.0 = Identical)",
                                    value: String(format: "%.4f", qr.ssim)
                                )
                                metricBox(
                                    label: "MSE (Pixel Sq Err)",
                                    value: String(format: "%.2f", qr.mse)
                                )
                                metricBox(
                                    label: "MAE (Mean Abs Err)",
                                    value: String(format: "%.2f / 255", qr.mae)
                                )
                                metricBox(
                                    label: "Max Channel Delta",
                                    value: "\(qr.maxChannelDelta) / 255"
                                )
                            }

                            if qr.hadDimensionMismatch || qr.hadColorSpaceNormalization {
                                AppInfoBanner(
                                    style: .info,
                                    message: [
                                        qr.hadDimensionMismatch ? "Resolution differed; reference was bilinear-normalized to output dimensions for comparison." : nil,
                                        qr.hadColorSpaceNormalization ? "Color profiles were normalized to sRGB prior to metric calculation." : nil
                                    ].compactMap { $0 }.joined(separator: " ")
                                )
                            }

                            Text(qr.butteraugliNote)
                                .font(AppTheme.Typography.rowSubtitle)
                                .foregroundStyle(.secondary)
                        }
                    }
                }

                if let note = snapshot?.telemetry.note, !note.isEmpty {
                    AppInfoBanner(style: .info, message: note)
                }

                liveCodecComparisonCard
                targetSizeSelectorCard
            }
            .frame(maxWidth: AppTheme.Layout.readableWorkspaceMaxWidth, alignment: .leading)
            .padding(AppTheme.Spacing.lg)
            .frame(maxWidth: .infinity, alignment: .center)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onAppear {
            codecController.handleSourceChange(to: sourceURL)
        }
        .onChange(of: sourceURL) { _, newURL in
            codecController.handleSourceChange(to: newURL)
        }
        .onDisappear {
            codecController.cancelAndInvalidate()
        }
    }

    private var liveCodecComparisonCard: some View {
        AppCard(title: String(localized: "Live Codec Comparison"), icon: "square.grid.2x2") {
            VStack(alignment: .leading, spacing: AppTheme.Spacing.sm) {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: AppTheme.Spacing.sm) {
                        codecSelectionChips
                        Spacer(minLength: AppTheme.Spacing.xs)
                        codecCompareActionButtons
                    }
                    VStack(alignment: .leading, spacing: AppTheme.Spacing.xs) {
                        codecSelectionChips
                        codecCompareActionButtons
                    }
                }

                if let codecComparisonError = codecController.errorMessage {
                    AppInfoBanner(style: .error, message: codecComparisonError)
                }

                if let report = codecController.report {
                    let smallestID = report.smallestSuccessfulEntry?.id
                    let fastestID = report.fastestSuccessfulEntry?.id
                    let displayedEntries = report.sortedEntries(by: codecController.sortOrder)

                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: AppTheme.Spacing.sm) {
                            Text("Sort by:")
                                .font(AppTheme.Typography.caption)
                                .foregroundStyle(.secondary)
                            AppSegmentedBar("Sort Codecs", selection: $codecController.sortOrder, controlSize: .small) {
                                ForEach(ImageCodecComparisonSortOrder.allCases) { order in
                                    Text(LocalizedStringKey(order.rawValue)).tag(order)
                                }
                            }
                            .frame(maxWidth: 260)
                            .accessibilityIdentifier("imageComparison.codecSortBar")
                            Spacer(minLength: 0)
                        }

                        AppSegmentedBar("Sort Codecs", selection: $codecController.sortOrder, controlSize: .small) {
                            ForEach(ImageCodecComparisonSortOrder.allCases) { order in
                                Text(LocalizedStringKey(order.rawValue)).tag(order)
                            }
                        }
                        .accessibilityIdentifier("imageComparison.codecSortBar")
                    }

                    LazyVGrid(
                        columns: [GridItem(.adaptive(minimum: 165), spacing: AppTheme.Spacing.sm)],
                        alignment: .leading,
                        spacing: AppTheme.Spacing.sm
                    ) {
                        ForEach(displayedEntries) { entry in
                            codecComparisonTile(
                                entry: entry,
                                isSmallest: entry.id == smallestID,
                                isFastest: entry.id == fastestID
                            )
                        }
                    }
                } else if !codecController.isComparing {
                    Text("Compare actual encoded size, compression delta, and encode speed across JXL, WebP, HEIC, AVIF, PNG, and JPEG.")
                        .font(AppTheme.Typography.rowSubtitle)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("imageComparison.liveCodecComparisonCard")
    }

    private var codecSelectionChips: some View {
        HStack(spacing: AppTheme.Spacing.xs) {
            ForEach(ImageComparisonService.defaultComparisonCodecs, id: \.self) { fmt in
                let isSelected = selectedComparisonCodecs.contains(fmt)
                Button(fmt.shortExtensionLabel) {
                    if isSelected && selectedComparisonCodecs.count > 1 {
                        selectedComparisonCodecs.remove(fmt)
                    } else {
                        selectedComparisonCodecs.insert(fmt)
                    }
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .tint(isSelected ? AppTheme.Colors.accent : .secondary)
                .accessibilityLabel("Include \(fmt.shortExtensionLabel) in codec comparison")
            }
        }
    }

    @ViewBuilder
    private var codecCompareActionButtons: some View {
        if codecController.isComparing {
            HStack(spacing: AppTheme.Spacing.xs) {
                ProgressView()
                    .controlSize(.small)
                Button("Cancel") {
                    codecController.cancelAndInvalidate()
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
        } else {
            Button {
                runLiveCodecComparison()
            } label: {
                Label("Compare Codecs", systemImage: "chart.bar.doc.horizontal")
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.small)
            .disabled(sourceURL == nil || selectedComparisonCodecs.isEmpty)
            .accessibilityIdentifier("imageComparison.compareCodecsButton")
        }
    }

    private func codecComparisonTile(entry: ImageCodecComparisonEntry, isSmallest: Bool, isFastest: Bool) -> some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.xs) {
            HStack(spacing: AppTheme.Spacing.xs) {
                Text(entry.format.shortExtensionLabel)
                    .font(AppTheme.Typography.rowTitle)
                Spacer(minLength: 4)
                if isSmallest {
                    AppStatusBadge(text: String(localized: "Smallest"), tint: AppTheme.Colors.success, style: .rounded)
                } else if isFastest {
                    AppStatusBadge(text: String(localized: "Fastest"), tint: AppTheme.Colors.accent, style: .rounded)
                }
            }

            switch entry.status {
            case .success(let metrics):
                if let thumb = metrics.thumbnailImage {
                    Image(nsImage: thumb)
                        .resizable()
                        .scaledToFit()
                        .frame(maxWidth: .infinity, maxHeight: 72)
                        .background(AppTheme.Colors.subtleSurface)
                        .clipShape(RoundedRectangle(cornerRadius: AppTheme.Radius.xs))
                }
                Text(ByteCountFormatter.string(fromByteCount: metrics.outputBytes, countStyle: .file))
                    .font(AppTheme.Typography.sectionHeader.monospacedDigit())
                    .lineLimit(1)
                let sign = metrics.compressionDeltaPercent <= 0 ? "" : "+"
                Text("\(sign)\(String(format: "%.1f", metrics.compressionDeltaPercent))% · \(String(format: "%.0f", metrics.encodingDurationMs)) ms")
                    .font(AppTheme.Typography.monoCaption)
                    .foregroundStyle(metrics.compressionDeltaPercent <= 0 ? AppTheme.Colors.success : AppTheme.Colors.warning)
                    .lineLimit(1)

                if let onSelectOutputFormat {
                    if entry.format == outputFormat {
                        AppStatusBadge(text: String(localized: "Active Format"), tint: AppTheme.Colors.accent, style: .rounded)
                    } else {
                        Button("Use Format") {
                            onSelectOutputFormat(entry.format)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.mini)
                        .accessibilityLabel(String(localized: "Use \(entry.format.shortExtensionLabel) as output format"))
                        .accessibilityIdentifier("imageComparison.useFormat.\(entry.format.rawValue)")
                    }
                }

            case .unavailable(let reason):
                AppStatusBadge(text: String(localized: "Unavailable"), tint: AppTheme.Colors.warning, style: .rounded)
                Text(reason)
                    .font(AppTheme.Typography.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)

            case .failed(let errorMessage):
                AppStatusBadge(text: String(localized: "Failed"), tint: AppTheme.Colors.error, style: .rounded)
                Text(errorMessage)
                    .font(AppTheme.Typography.caption)
                    .foregroundStyle(AppTheme.Colors.error)
                    .lineLimit(2)
            }
        }
        .padding(AppTheme.Spacing.sm)
        .background(AppTheme.Colors.elevatedSurface)
        .clipShape(RoundedRectangle(cornerRadius: AppTheme.Radius.sm))
        .overlay(
            RoundedRectangle(cornerRadius: AppTheme.Radius.sm)
                .strokeBorder(isSmallest ? AppTheme.Colors.success.opacity(0.45) : AppTheme.Colors.cardBorder, lineWidth: 1)
        )
    }

    private var targetSizeSelectorCard: some View {
        AppCard(title: String(localized: "Target-Size Codec Selector"), icon: "target") {
            VStack(alignment: .leading, spacing: AppTheme.Spacing.sm) {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: AppTheme.Spacing.sm) {
                        targetSizeInputControls
                        Spacer(minLength: AppTheme.Spacing.xs)
                        targetSizeActionButtons
                    }
                    VStack(alignment: .leading, spacing: AppTheme.Spacing.xs) {
                        targetSizeInputControls
                        targetSizeActionButtons
                    }
                }

                targetSizeQuickChips

                if let targetErr = codecController.targetSizeErrorMessage {
                    AppInfoBanner(style: .error, message: targetErr)
                }

                if let targetReport = codecController.targetSizeReport {
                    if let rec = targetReport.recommendation {
                        targetRecommendationBanner(rec)
                    }

                    LazyVGrid(
                        columns: [GridItem(.adaptive(minimum: 165), spacing: AppTheme.Spacing.sm)],
                        alignment: .leading,
                        spacing: AppTheme.Spacing.sm
                    ) {
                        ForEach(targetReport.rankedCandidates) { candidate in
                            targetSizeCandidateTile(
                                candidate,
                                isRecommended: targetReport.recommendation?.candidate.id == candidate.id
                            )
                        }
                    }
                } else if !codecController.isSelectingForTargetSize {
                    Text(String(localized: "Find the best codec, quality, and resolution for a target file size."))
                        .font(AppTheme.Typography.rowSubtitle)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("imageComparison.targetSizeSelectorCard")
    }

    private var targetSizeInputControls: some View {
        HStack(spacing: AppTheme.Spacing.xs) {
            Text(String(localized: "Target Size"))
                .font(AppTheme.Typography.caption)
                .foregroundStyle(.secondary)
            TextField("500", text: $targetSizeInput)
                .textFieldStyle(.roundedBorder)
                .frame(width: 72)
                .multilineTextAlignment(.trailing)
                .accessibilityIdentifier("imageComparison.targetSizeInput")
            AppSegmentedBar("Unit", selection: $targetSizeUnitIsMB, controlSize: .small) {
                Text("KB").tag(false)
                Text("MB").tag(true)
            }
            .frame(maxWidth: 96)
            .accessibilityIdentifier("imageComparison.targetSizeUnitBar")
        }
    }

    private var targetSizeQuickChips: some View {
        HStack(spacing: AppTheme.Spacing.xs) {
            ForEach([("250 KB", "250", false), ("500 KB", "500", false), ("1 MB", "1", true), ("2 MB", "2", true)], id: \.0) { label, value, isMB in
                Button(label) {
                    targetSizeInput = value
                    targetSizeUnitIsMB = isMB
                }
                .buttonStyle(.bordered)
                .controlSize(.mini)
            }
        }
    }

    @ViewBuilder
    private var targetSizeActionButtons: some View {
        if codecController.isSelectingForTargetSize {
            HStack(spacing: AppTheme.Spacing.xs) {
                ProgressView()
                    .controlSize(.small)
                Button("Cancel") {
                    codecController.cancelTargetSizeSelection()
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
        } else {
            Button {
                runTargetSizeSelection()
            } label: {
                Label(String(localized: "Find Best Codec"), systemImage: "wand.and.stars")
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.small)
            .disabled(sourceURL == nil || selectedComparisonCodecs.isEmpty || parsedTargetBytes == nil)
            .accessibilityIdentifier("imageComparison.findBestCodecButton")
        }
    }

    private func targetRecommendationBanner(_ rec: ImageTargetSizeRecommendation) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: AppTheme.Spacing.sm) {
                targetRecommendationSummary(rec)
                Spacer(minLength: AppTheme.Spacing.xs)
                applyRecommendationButton(rec)
            }
            VStack(alignment: .leading, spacing: AppTheme.Spacing.xs) {
                targetRecommendationSummary(rec)
                applyRecommendationButton(rec)
            }
        }
        .padding(AppTheme.Spacing.sm)
        .background(AppTheme.Colors.elevatedSurface)
        .clipShape(RoundedRectangle(cornerRadius: AppTheme.Radius.sm))
        .overlay(
            RoundedRectangle(cornerRadius: AppTheme.Radius.sm)
                .strokeBorder((rec.targetMet ? AppTheme.Colors.success : AppTheme.Colors.warning).opacity(0.45), lineWidth: 1)
        )
    }

    private func targetRecommendationSummary(_ rec: ImageTargetSizeRecommendation) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: AppTheme.Spacing.xs) {
                AppStatusBadge(
                    text: rec.targetMet ? String(localized: "Recommended") : String(localized: "Target Not Met"),
                    tint: rec.targetMet ? AppTheme.Colors.success : AppTheme.Colors.warning,
                    style: .rounded
                )
                Text(rec.candidate.format.shortExtensionLabel)
                    .font(AppTheme.Typography.rowTitle)
                if rec.metrics.isDownscaled {
                    AppStatusBadge(text: String(localized: "Downscaled"), tint: AppTheme.Colors.warning, style: .rounded)
                }
            }
            Text("\(ByteCountFormatter.string(fromByteCount: rec.metrics.outputBytes, countStyle: .file)) · Q\(Int((rec.metrics.chosenQuality * 100).rounded())) · \(rec.metrics.outputWidth)×\(rec.metrics.outputHeight) · \(rec.metrics.ssim.map { String(format: "SSIM %.4f", $0) } ?? String(localized: "SSIM Unavailable"))")
                .font(AppTheme.Typography.monoCaption)
                .foregroundStyle(.secondary)
        }
    }

    private func applyRecommendationButton(_ rec: ImageTargetSizeRecommendation) -> some View {
        Button(String(localized: "Apply Recommendation")) {
            if let onApplyRecommendation {
                onApplyRecommendation(rec)
            } else {
                onSelectOutputFormat?(rec.candidate.format)
            }
        }
        .buttonStyle(.borderedProminent)
        .controlSize(.small)
        .accessibilityIdentifier("imageComparison.applyRecommendationButton")
    }

    private func targetSizeCandidateTile(_ candidate: ImageTargetSizeCandidate, isRecommended: Bool) -> some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.xs) {
            HStack(spacing: AppTheme.Spacing.xs) {
                Text(candidate.format.shortExtensionLabel)
                    .font(AppTheme.Typography.rowTitle)
                Spacer(minLength: 4)
                if isRecommended {
                    AppStatusBadge(text: String(localized: "Recommended"), tint: AppTheme.Colors.success, style: .rounded)
                } else if let m = candidate.status.metrics, m.isDownscaled {
                    AppStatusBadge(text: String(localized: "Downscaled"), tint: AppTheme.Colors.warning, style: .rounded)
                }
            }

            switch candidate.status {
            case .success(let m):
                Text(ByteCountFormatter.string(fromByteCount: m.outputBytes, countStyle: .file))
                    .font(AppTheme.Typography.sectionHeader.monospacedDigit())
                    .lineLimit(1)
                Text("Q\(Int((m.chosenQuality * 100).rounded())) · \(m.outputWidth)×\(m.outputHeight)")
                    .font(AppTheme.Typography.monoCaption)
                    .foregroundStyle(.secondary)
                Text(m.ssim.map { String(format: "SSIM %.4f", $0) } ?? String(localized: "SSIM Unavailable"))
                    .font(AppTheme.Typography.monoCaption)
                    .foregroundStyle(m.ssim != nil ? .primary : .secondary)
                if !m.targetMet {
                    Text(String(localized: "Over target by \(ByteCountFormatter.string(fromByteCount: max(0, m.bytesDeltaFromTarget), countStyle: .file))"))
                        .font(AppTheme.Typography.caption)
                        .foregroundStyle(AppTheme.Colors.warning)
                        .lineLimit(1)
                }
            case .unavailable(let reason):
                AppStatusBadge(text: String(localized: "Unavailable"), tint: AppTheme.Colors.warning, style: .rounded)
                Text(reason)
                    .font(AppTheme.Typography.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            case .failed(let errorMessage):
                AppStatusBadge(text: String(localized: "Failed"), tint: AppTheme.Colors.error, style: .rounded)
                Text(errorMessage)
                    .font(AppTheme.Typography.caption)
                    .foregroundStyle(AppTheme.Colors.error)
                    .lineLimit(2)
            }
        }
        .padding(AppTheme.Spacing.sm)
        .background(AppTheme.Colors.elevatedSurface)
        .clipShape(RoundedRectangle(cornerRadius: AppTheme.Radius.sm))
        .overlay(
            RoundedRectangle(cornerRadius: AppTheme.Radius.sm)
                .strokeBorder(isRecommended ? AppTheme.Colors.success.opacity(0.45) : AppTheme.Colors.cardBorder, lineWidth: 1)
        )
    }

    private var parsedTargetBytes: Int64? {
        let trimmed = targetSizeInput.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: ",", with: ".")
        guard let value = Double(trimmed), value.isFinite, value > 0 else { return nil }
        let multiplier: Double = targetSizeUnitIsMB ? 1_048_576.0 : 1_024.0
        let raw = value * multiplier
        guard raw.isFinite, raw >= 1, raw < Double(Int64.max / 2) else { return nil }
        return Int64(raw.rounded())
    }

    private func runTargetSizeSelection() {
        guard let url = sourceURL, let bytes = parsedTargetBytes else { return }
        let orderedCodecs = ImageComparisonService.defaultComparisonCodecs.filter { selectedComparisonCodecs.contains($0) }
        codecController.startTargetSizeSelection(
            sourceURL: url,
            codecs: orderedCodecs,
            targetBytes: bytes,
            config: config
        )
    }

    private func runLiveCodecComparison() {
        guard let url = sourceURL else { return }
        let orderedCodecs = ImageComparisonService.defaultComparisonCodecs.filter { selectedComparisonCodecs.contains($0) }
        codecController.startComparison(
            sourceURL: url,
            codecs: orderedCodecs,
            config: config
        )
    }

    private var comparisonModePicker: some View {
        AppSegmentedBar("Comparison View", selection: $showDifferenceMap) {
            Text("Before / After Canvas").tag(false)
            Text("Pixel Difference Map").tag(true)
        }
        .frame(maxWidth: 320)
    }

    private var recomputeComparisonButton: some View {
        Button { onRefresh() } label: {
            Label("Recompute", systemImage: "arrow.clockwise")
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
    }

    private func metricBox(label: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label).font(AppTheme.Typography.caption).foregroundStyle(.secondary)
            Text(value).font(AppTheme.Typography.sectionHeader.monospacedDigit())
        }
    }
}
