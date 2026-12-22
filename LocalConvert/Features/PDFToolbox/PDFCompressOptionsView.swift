import SwiftUI

struct PDFCompressOptionsView: View {
    let selectedFiles: [DroppedFile]
    @Binding var options: PDFCompressionOptions
    var password: String? = nil

    @Environment(\.windowTransitionState) private var windowTransitionState
    @State private var hasActivatedPreview: Bool = false
    @State private var pendingPreviewAfterTransition: Bool = false
    @State private var previewResult: PreConversionPreviewService.LivePreviewComparisonResult? = nil
    @State private var isGeneratingPreview: Bool = false
    @State private var previewError: String? = nil
    @State private var pageIndex: Int = 0
    @State private var previewTask: Task<Void, Never>? = nil
    @State private var previewGenerationID: UUID = UUID()
    @State private var selectedPlatformTargetMB: Double = 0
    @State private var bloatReport: PDFBloatAnalysisReport? = nil
    @State private var isAnalyzingBloat: Bool = false
    @State private var bloatTask: Task<Void, Never>? = nil
    @State private var bloatGenerationID: UUID = UUID()

    private var primaryPDFURL: URL? {
        selectedFiles.first?.url
    }

    private var totalOriginalBytes: Int64 {
        selectedFiles.reduce(0) { sum, f in
            sum + f.fileSize
        }
    }

    @ViewBuilder
    private var compressionParameterControls: some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.xxs) {
            Text("Image Codec")
                .font(AppTheme.Typography.caption)
                .foregroundStyle(.secondary)
            Picker("Image Codec", selection: $options.imageCodec) {
                ForEach(PDFImageCompressionCodec.allCases) { codec in
                    Text(LocalizedStringKey(codec.rawValue)).tag(codec)
                }
            }
            .labelsHidden()
            .frame(minWidth: 170, maxWidth: 210)
            .accessibilityLabel("Image Codec")
            .onChange(of: options.imageCodec) { _, _ in options.profile = .custom }
        }

        let dpiAndQualityDisabled = (options.imageCodec == .losslessFlate || options.strategy == .losslessCleanup || options.strategy == .structurePreserving)

        VStack(alignment: .leading, spacing: AppTheme.Spacing.xxs) {
            Text("Target Resolution: \(Int(options.targetDPI)) DPI")
                .font(AppTheme.Typography.monoCaption)
                .foregroundStyle(.secondary)
            Slider(value: $options.targetDPI, in: 72...300, step: 12)
                .frame(minWidth: 140, maxWidth: 180)
                .disabled(dpiAndQualityDisabled)
                .accessibilityLabel("Target image resolution")
                .accessibilityValue("\(Int(options.targetDPI)) DPI")
                .onChange(of: options.targetDPI) { _, _ in options.profile = .custom }
        }

        VStack(alignment: .leading, spacing: AppTheme.Spacing.xxs) {
            Text("Quality: \(Int(options.imageQuality * 100))%")
                .font(AppTheme.Typography.monoCaption)
                .foregroundStyle(.secondary)
            Slider(value: $options.imageQuality, in: 0.25...0.98, step: 0.05)
                .frame(minWidth: 130, maxWidth: 170)
                .disabled(dpiAndQualityDisabled)
                .accessibilityLabel("Image compression quality")
                .accessibilityValue("\(Int(options.imageQuality * 100)) percent")
                .onChange(of: options.imageQuality) { _, _ in options.profile = .custom }
        }
    }

    /// Returns an inline advisory when `avoidBloatedOutput` is enabled alongside transforms
    /// (`stripMetadata` or `grayscale`) that intentionally require rewriting the PDF rather than
    /// falling back to unmodified original bytes.
    static func bloatFallbackAdvisory(for options: PDFCompressionOptions) -> String? {
        guard options.avoidBloatedOutput, (options.stripMetadata || options.grayscale) else {
            return nil
        }
        return String(
            localized: "Original-byte fallback is skipped when stripping metadata or converting to grayscale, because those transforms must rewrite the PDF."
        )
    }

    private var estimatedRangeText: String {
        guard let range = PDFCompressionService.estimateSizeRange(originalBytes: totalOriginalBytes, options: options) else {
            return "—"
        }
        let low = ByteCountFormatter.string(fromByteCount: range.lowerBound, countStyle: .file)
        let high = ByteCountFormatter.string(fromByteCount: range.upperBound, countStyle: .file)
        return "\(low) – \(high)"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.md) {
            AppCard(title: "Compression Profile", icon: "arrow.down.right.and.arrow.up.left") {
                VStack(alignment: .leading, spacing: AppTheme.Spacing.sm) {
                    compressionPickerRow("Preset") {
                        Picker("Preset", selection: $options.profile) {
                            ForEach(PDFCompressionProfile.allCases) { profile in
                                Text(LocalizedStringKey(profile.rawValue)).tag(profile)
                            }
                        }
                        .labelsHidden()
                        .onChange(of: options.profile) { _, newProfile in
                            if newProfile != .custom {
                                selectedPlatformTargetMB = 0
                                options = PDFCompressionOptions.forProfile(newProfile)
                            }
                        }
                    }

                    Text(LocalizedStringKey(options.profile.summary))
                        .font(AppTheme.Typography.caption)
                        .foregroundStyle(.secondary)

                    VStack(alignment: .leading, spacing: AppTheme.Spacing.xs) {
                        Text("Target Size")
                            .font(AppTheme.Typography.caption)
                            .foregroundStyle(.secondary)
                        PlatformTargetSizePresetBar(selectedMB: $selectedPlatformTargetMB) { preset in
                            applyPlatformTargetSizePreset(preset)
                        }
                    }

                    if options.profile == .custom || options.profile.isLossy {
                        AppDivider()
                        compressionPickerRow("Compression Strategy") {
                            Picker("Compression Strategy", selection: $options.strategy) {
                                ForEach(PDFCompressionStrategy.allCases) { strat in
                                    Text(LocalizedStringKey(strat.rawValue)).tag(strat)
                                }
                            }
                            .labelsHidden()
                            .onChange(of: options.strategy) { _, _ in options.profile = .custom }
                        }

                        ViewThatFits(in: .horizontal) {
                            HStack(spacing: AppTheme.Spacing.lg) {
                                compressionParameterControls
                            }
                            VStack(alignment: .leading, spacing: AppTheme.Spacing.md) {
                                compressionParameterControls
                            }
                        }

                        Toggle("Strip document metadata & embedded XMP streams", isOn: $options.stripMetadata)
                            .font(AppTheme.Typography.body)
                            .onChange(of: options.stripMetadata) { _, _ in options.profile = .custom }

                        if options.strategy == .rasterizePages {
                            Toggle("Convert rasterized pages to Grayscale", isOn: $options.grayscale)
                                .font(AppTheme.Typography.body)
                                .onChange(of: options.grayscale) { _, _ in options.profile = .custom }
                        }
                    }

                    Toggle("Preserve original bytes if compressed output is larger", isOn: $options.avoidBloatedOutput)
                        .font(AppTheme.Typography.body)
                        .accessibilityIdentifier("pdfCompress.avoidBloatedOutputToggle")

                    if let advisory = Self.bloatFallbackAdvisory(for: options) {
                        AppInfoBanner(style: .info, message: advisory)
                            .accessibilityIdentifier("pdfCompress.bloatFallbackAdvisory")
                    }
                }
            }

            AppCard {
                HStack(spacing: AppTheme.Spacing.xl) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Original Size")
                            .font(AppTheme.Typography.caption)
                            .foregroundStyle(.secondary)
                        Text(ByteCountFormatter.string(fromByteCount: totalOriginalBytes, countStyle: .file))
                            .font(AppTheme.Typography.sectionHeader)
                            .monospacedDigit()
                    }

                    VStack(alignment: .leading, spacing: 2) {
                        Text("Estimated Output Range")
                            .font(AppTheme.Typography.caption)
                            .foregroundStyle(.secondary)
                        Text(estimatedRangeText)
                            .font(AppTheme.Typography.sectionHeader)
                            .monospacedDigit()
                    }

                    Spacer()
                }
            }

            livePreviewSection

            bloatPreAnalyzerCard

            if options.imageCodec == .losslessFlate || options.profile == .maximumQuality || options.strategy == .losslessCleanup {
                AppInfoBanner(
                    style: .info,
                    message: "Lossless Structure Cleanup rewrites PDF streams without lossy image re-encoding, keeping vector text, links, outlines, and forms intact."
                )
            } else if options.strategy == .quartzOptimized {
                AppInfoBanner(
                    style: .info,
                    message: "Quartz Vector-Preserving mode downsamples embedded images to \(Int(options.targetDPI)) DPI (\(Int(options.imageQuality * 100))% JPEG) while keeping selectable vector text, links, annotations, and outlines. Interactive AcroForm fields are flattened; fonts are kept without glyph subsetting."
                )
            } else if options.strategy == .structurePreserving || options.profile == .webOptimized {
                AppInfoBanner(
                    style: .info,
                    message: "Structure-Preserving mode optimizes embedded screen images while keeping vector text, links, outlines, and forms intact. Note: byte-range /Linearized Fast Web View hint tables are not written by macOS PDFKit."
                )
            } else {
                let grayscalePrefix = options.grayscale ? String(localized: "Grayscale, ") : ""
                let codecName = String(localized: String.LocalizationValue(options.imageCodec.rawValue))
                AppInfoBanner(
                    style: .warning,
                    message: "Rasterize Pages mode re-renders each page at \(Int(options.targetDPI)) DPI (\(grayscalePrefix)\(codecName)), flattening vector text, links, outlines, annotations, and forms into pixels."
                )
            }
        }
        .onChange(of: options) { _, _ in
            if hasActivatedPreview {
                schedulePreviewGeneration(debounced: true)
            }
            if bloatReport != nil {
                scheduleBloatAnalysis()
            }
        }
        .onChange(of: pageIndex) { _, _ in
            guard hasActivatedPreview else { return }
            schedulePreviewGeneration(debounced: true)
        }
        .onChange(of: primaryPDFURL) { _, _ in
            resetPreviewState()
            bloatTask?.cancel()
            bloatTask = nil
            bloatGenerationID = UUID()
            bloatReport = nil
            isAnalyzingBloat = false
        }
        .onWindowTransitionEnd {
            if pendingPreviewAfterTransition {
                pendingPreviewAfterTransition = false
                schedulePreviewGeneration(debounced: false)
            }
        }
        .onDisappear {
            previewTask?.cancel()
            previewTask = nil
            bloatTask?.cancel()
            bloatTask = nil
        }
    }

    @ViewBuilder
    private var bloatPreAnalyzerCard: some View {
        AppCard(title: "PDF Bloat Pre-Analyzer", icon: "chart.bar.doc.horizontal") {
            VStack(alignment: .leading, spacing: AppTheme.Spacing.sm) {
                HStack(spacing: AppTheme.Spacing.sm) {
                    if let report = bloatReport {
                        AppStatusBadge(
                            text: report.completeness.displayLabel,
                            tint: bloatCompletenessTint(report.completeness)
                        )
                    }
                    Text("Inspects stream /Length headers only (no compression or source mutation).")
                        .font(AppTheme.Typography.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: AppTheme.Spacing.xs)
                    Button {
                        scheduleBloatAnalysis()
                    } label: {
                        if isAnalyzingBloat {
                            ProgressView()
                                .controlSize(.mini)
                        } else {
                            Label(
                                bloatReport == nil ? LocalizedStringKey("Analyze PDF") : LocalizedStringKey("Re-Analyze"),
                                systemImage: "magnifyingglass"
                            )
                        }
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(primaryPDFURL == nil || isAnalyzingBloat)
                    .accessibilityIdentifier("pdfCompress.analyzeBloatButton")
                }

                if let report = bloatReport {
                    if !report.categories.isEmpty {
                        VStack(spacing: 4) {
                            ForEach(report.categories) { item in
                                HStack(spacing: AppTheme.Spacing.sm) {
                                    Text(item.kind.displayLabel)
                                        .font(AppTheme.Typography.rowSubtitle)
                                        .foregroundStyle(.primary)
                                    Spacer()
                                    if let bytes = item.measuredBytes {
                                        Text(ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file))
                                            .font(AppTheme.Typography.monoCaption)
                                            .monospacedDigit()
                                    } else {
                                        Text("Unknown")
                                            .font(AppTheme.Typography.monoCaption)
                                            .foregroundStyle(.secondary)
                                    }
                                    if let pct = item.shareOfFilePercent {
                                        Text(String(format: "%.0f%%", pct))
                                            .font(AppTheme.Typography.monoCaption)
                                            .foregroundStyle(.secondary)
                                            .frame(width: 38, alignment: .trailing)
                                    }
                                }
                            }
                        }
                    }

                    AppDivider()

                    HStack(spacing: AppTheme.Spacing.lg) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Measured Stream Bytes")
                                .font(AppTheme.Typography.caption)
                                .foregroundStyle(.secondary)
                            if let total = report.totalMeasuredStreamBytes {
                                Text(ByteCountFormatter.string(fromByteCount: total, countStyle: .file))
                                    .font(AppTheme.Typography.rowTitle)
                                    .monospacedDigit()
                            } else {
                                Text("Unknown")
                                    .font(AppTheme.Typography.rowTitle)
                            }
                        }

                        VStack(alignment: .leading, spacing: 2) {
                            Text("Estimated Savings (Not Guaranteed)")
                                .font(AppTheme.Typography.caption)
                                .foregroundStyle(.secondary)
                            if let pctRange = report.estimatedSavingsPercentRange,
                               let bytesRange = report.estimatedSavingsBytesRange {
                                let low = ByteCountFormatter.string(fromByteCount: bytesRange.lowerBound, countStyle: .file)
                                let high = ByteCountFormatter.string(fromByteCount: bytesRange.upperBound, countStyle: .file)
                                Text("\(pctRange.lowerBound)%–\(pctRange.upperBound)% (\(low) – \(high))")
                                    .font(AppTheme.Typography.rowTitle)
                                    .monospacedDigit()
                            } else {
                                Text("Unavailable")
                                    .font(AppTheme.Typography.rowTitle)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }

                    if !report.notes.isEmpty {
                        VStack(alignment: .leading, spacing: 3) {
                            ForEach(Array(report.notes.enumerated()), id: \.offset) { _, note in
                                Text("• \(note)")
                                    .font(AppTheme.Typography.caption)
                                    .foregroundStyle(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    }
                }
            }
        }
    }

    private func bloatCompletenessTint(_ completeness: PDFBloatCompleteness) -> Color {
        switch completeness {
        case .complete: return AppTheme.Colors.success
        case .partial: return AppTheme.Colors.warning
        case .incomplete, .unknown: return AppTheme.Colors.error
        }
    }

    private func scheduleBloatAnalysis() {
        guard let url = primaryPDFURL else { return }
        bloatTask?.cancel()
        let generation = UUID()
        bloatGenerationID = generation
        let capturedOptions = options
        let capturedPassword = password
        isAnalyzingBloat = true

        bloatTask = Task {
            do {
                let result = try await PDFCompressionService.analyzeBloat(
                    url: url,
                    password: capturedPassword,
                    options: capturedOptions
                )
                await MainActor.run {
                    guard bloatGenerationID == generation, primaryPDFURL == url else { return }
                    bloatReport = result
                    isAnalyzingBloat = false
                }
            } catch {
                await MainActor.run {
                    guard bloatGenerationID == generation else { return }
                    isAnalyzingBloat = false
                }
            }
        }
    }

    @ViewBuilder
    private func compressionPickerRow<Control: View>(_ label: LocalizedStringKey, @ViewBuilder control: () -> Control) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: AppTheme.Spacing.md) {
                Text(label)
                    .font(AppTheme.Typography.body)
                    .frame(minWidth: 120, idealWidth: 148, maxWidth: 170, alignment: .leading)
                control()
                    .frame(minWidth: 180, idealWidth: 280, maxWidth: 320, alignment: .leading)
                Spacer(minLength: 0)
            }

            VStack(alignment: .leading, spacing: AppTheme.Spacing.xxs) {
                Text(label)
                    .font(AppTheme.Typography.caption)
                    .foregroundStyle(.secondary)
                control()
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    // MARK: - Live Pre-Conversion Preview

    @ViewBuilder
    private var livePreviewSection: some View {
        let totalPages = previewResult?.pageCount ?? 0

        Group {
            if totalPages > 1 {
                LiveSplitCompareSliderView(
                    title: "Live Compression Preview",
                    preview: previewResult,
                    isLoading: isGeneratingPreview,
                    errorMessage: previewError,
                    hasInputFile: primaryPDFURL != nil,
                    triggerAccessibilityIdentifier: "pdf.compress.livePreview.trigger",
                    onGenerateOrRefresh: {
                        hasActivatedPreview = true
                        schedulePreviewGeneration(debounced: false)
                    },
                    onCancel: {
                        cancelPreviewGeneration()
                    }
                ) {
                    pdfPageStepperControls(totalPages: totalPages)
                }
            } else {
                LiveSplitCompareSliderView(
                    title: "Live Compression Preview",
                    preview: previewResult,
                    isLoading: isGeneratingPreview,
                    errorMessage: previewError,
                    hasInputFile: primaryPDFURL != nil,
                    triggerAccessibilityIdentifier: "pdf.compress.livePreview.trigger",
                    onGenerateOrRefresh: {
                        hasActivatedPreview = true
                        schedulePreviewGeneration(debounced: false)
                    },
                    onCancel: {
                        cancelPreviewGeneration()
                    }
                )
            }
        }
        .accessibilityIdentifier("pdf.compress.livePreview")
    }

    private func pdfPageStepperControls(totalPages: Int) -> some View {
        HStack(spacing: AppTheme.Spacing.sm) {
            Text("Page \(pageIndex + 1) of \(totalPages)")
                .font(AppTheme.Typography.monoCaption)
                .foregroundStyle(.secondary)
                .lineLimit(1)

            Spacer(minLength: 0)

            HStack(spacing: AppTheme.Spacing.xs) {
                Button {
                    pageIndex = max(0, pageIndex - 1)
                } label: {
                    Image(systemName: "chevron.left")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(pageIndex <= 0)
                .accessibilityLabel("Previous Page")

                Button {
                    pageIndex = min(max(0, totalPages - 1), pageIndex + 1)
                } label: {
                    Image(systemName: "chevron.right")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(pageIndex >= totalPages - 1)
                .accessibilityLabel("Next Page")
            }
        }
    }

    private func schedulePreviewGeneration(debounced: Bool) {
        if windowTransitionState.isTransitioning {
            pendingPreviewAfterTransition = true
            return
        }
        previewTask?.cancel()
        previewTask = nil

        guard let url = primaryPDFURL else {
            isGeneratingPreview = false
            return
        }

        let generationID = UUID()
        previewGenerationID = generationID
        previewError = nil

        let capturedOptions = options
        let capturedPageIndex = pageIndex
        let capturedPassword = password ?? options.password

        previewTask = Task { @MainActor in
            if debounced {
                try? await Task.sleep(for: .milliseconds(500))
                guard !Task.isCancelled, previewGenerationID == generationID else { return }
            }

            isGeneratingPreview = true
            do {
                let result = try await PreConversionPreviewService.generatePDFCompressionPreview(
                    inputURL: url,
                    options: capturedOptions,
                    pageIndex: capturedPageIndex,
                    password: capturedPassword
                )
                guard !Task.isCancelled, previewGenerationID == generationID else { return }
                previewResult = result
                isGeneratingPreview = false
            } catch is CancellationError {
                guard previewGenerationID == generationID else { return }
                isGeneratingPreview = false
            } catch let convErr as ConversionError where convErr == .cancelled {
                guard previewGenerationID == generationID else { return }
                isGeneratingPreview = false
            } catch {
                guard !Task.isCancelled, previewGenerationID == generationID else { return }
                previewError = error.localizedDescription
                isGeneratingPreview = false
            }
        }
    }

    private func cancelPreviewGeneration() {
        previewTask?.cancel()
        previewTask = nil
        previewGenerationID = UUID()
        isGeneratingPreview = false
        if previewResult == nil {
            hasActivatedPreview = false
        }
    }

    private func applyPlatformTargetSizePreset(_ preset: PlatformTargetSizePreset) {
        options.profile = .custom
        options.strategy = .quartzOptimized
        options.imageCodec = .jpeg
        options.stripMetadata = true
        switch preset.megabytes {
        case ...2.5:
            options.targetDPI = 96.0
            options.imageQuality = 0.55
        case ...12.0:
            options.targetDPI = 120.0
            options.imageQuality = 0.70
        default:
            options.targetDPI = 150.0
            options.imageQuality = 0.80
        }
    }

    private func resetPreviewState() {
        previewTask?.cancel()
        previewTask = nil
        previewGenerationID = UUID()
        hasActivatedPreview = false
        previewResult = nil
        previewError = nil
        isGeneratingPreview = false
        pageIndex = 0
    }
}
