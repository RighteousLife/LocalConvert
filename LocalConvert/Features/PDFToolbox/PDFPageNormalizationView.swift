import SwiftUI

struct PDFPageNormalizationView: View {
    enum WorkspaceMode: String, CaseIterable, Identifiable {
        case normalize = "Normalize Page Sizes"
        case autoTrim = "Auto-Trim Margins"

        var id: String { rawValue }

        var localizedTitle: String {
            switch self {
            case .normalize: return String(localized: "Normalize Page Sizes")
            case .autoTrim: return String(localized: "Auto-Trim Margins")
            }
        }
    }

    private enum TargetMode: String, CaseIterable, Identifiable {
        case firstPage
        case specificPage
        case largestPage
        case standard
        case custom

        var id: String { rawValue }

        var title: String {
            switch self {
            case .firstPage: "First page dimensions"
            case .specificPage: "Specific source page"
            case .largestPage: "Largest visible page"
            case .standard: "Standard paper size"
            case .custom: "Custom dimensions"
            }
        }
    }

    private struct Review: Identifiable {
        let id = UUID()
        let sourceURL: URL
        let request: PDFPageNormalizationRequest
        let resolvedSize: PDFResolvedPageSize
        let pageCount: Int
        let preflight: PDFNormalizationPreflight
    }

    let selectedFiles: [DroppedFile]
    @Binding var password: String
    let onSubmit: (PDFPageNormalizationRequest, String?) -> Void
    var onSubmitAutoTrim: ((PDFAutoTrimOptions, String?) -> Void)? = nil

    @State private var workspaceMode: WorkspaceMode = .normalize
    @State private var targetMode: TargetMode = .firstPage
    @State private var orientation: PDFPageTargetOrientation = .reference
    @State private var selectedCatalog: PDFPageSizeCatalog = .isoA
    @State private var selectedPaperID = "iso-a4"
    @State private var specificPageText = "1"
    @State private var customWidth = "210"
    @State private var customHeight = "297"
    @State private var customUnit: PDFMeasurementUnit = .millimeters
    @State private var isInspecting = false
    @State private var activeRequestID = UUID()
    @State private var review: Review?
    @State private var errorMessage: String?

    // Auto-Trim White Margins state
    @State private var autoTrimMode: PDFAutoTrimMode = .perPage
    @State private var autoTrimPaddingPoints: Double = PDFAutoTrimOptions.defaultPaddingPoints
    @State private var isAnalyzingMargins = false
    @State private var autoTrimAnalysis: PDFAutoTrimAnalysis?
    @State private var autoTrimErrorMessage: String?
    @State private var autoTrimRequestID = UUID()

    private var sourceURL: URL? { selectedFiles.count == 1 ? selectedFiles.first?.url : nil }
    private var paperSizes: [PDFStandardPaperSize] { PDFPageSizeCatalogData.sizes(in: selectedCatalog) }

    var body: some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.md) {
            AppSegmentedBar(
                "Page Layout Mode",
                selection: $workspaceMode,
                controlSize: .regular,
                accessibilityLabel: String(localized: "Page Layout Mode"),
                accessibilityIdentifier: "pdf.normalize.modeBar"
            ) {
                ForEach(WorkspaceMode.allCases) { mode in
                    Text(mode.localizedTitle).tag(mode)
                }
            }
            .frame(maxWidth: 420, alignment: .leading)

            if workspaceMode == .normalize {
                AppCard(title: "Normalize Page Sizes", icon: "arrow.up.right.and.arrow.down.left.rectangle") {
                    VStack(alignment: .leading, spacing: AppTheme.Spacing.md) {
                        if let sourceURL {
                            Label(sourceURL.lastPathComponent, systemImage: "doc.fill")
                                .font(AppTheme.Typography.body)
                                .lineLimit(1)
                        } else {
                            AppInfoBanner(style: .warning, message: "Select exactly one source PDF to normalize.")
                        }

                        normalizationControlRow("Target size") {
                            Picker("Target size", selection: $targetMode) {
                                ForEach(TargetMode.allCases) { mode in
                                    Text(mode.title).tag(mode)
                                }
                            }
                            .labelsHidden()
                        }

                        targetControls

                        VStack(alignment: .leading, spacing: AppTheme.Spacing.xs) {
                            Text("Each page is fitted proportionally and centered on a white page. Content is not cropped or stretched.")
                            Text("Review the resolved target size and source PDF inspection before adding the job to the queue.")
                        }
                        .font(AppTheme.Typography.caption)
                        .foregroundStyle(.secondary)

                        HStack {
                            Spacer()
                            Button(action: inspectAndReview) {
                                if isInspecting {
                                    ProgressView().controlSize(.small)
                                    Text("Inspecting PDF…")
                                } else {
                                    Label("Review Target & Normalize", systemImage: "arrow.up.doc")
                                }
                            }
                            .buttonStyle(.borderedProminent)
                            .fixedSize(horizontal: true, vertical: false)
                            .disabled(sourceURL == nil || isInspecting)
                        }
                    }
                }
            } else {
                autoTrimCard
            }
        }
        .onChange(of: selectedCatalog) { _, catalog in
            selectedPaperID = PDFPageSizeCatalogData.sizes(in: catalog).first?.id ?? ""
        }
        .onChange(of: targetMode) { _, mode in
            if mode == .standard, orientation == .reference {
                orientation = .portrait
            }
        }
        .onChange(of: selectedFiles.map(\.url)) { _, _ in
            activeRequestID = UUID()
            review = nil
            isInspecting = false
            autoTrimAnalysis = nil
            autoTrimErrorMessage = nil
            if workspaceMode == .autoTrim {
                refreshAutoTrimPreview()
            }
        }
        .onChange(of: workspaceMode) { _, newMode in
            if newMode == .autoTrim {
                refreshAutoTrimPreview()
            }
        }
        .onChange(of: autoTrimMode) { _, _ in
            if workspaceMode == .autoTrim {
                refreshAutoTrimPreview()
            }
        }
        .onChange(of: autoTrimPaddingPoints) { _, _ in
            if workspaceMode == .autoTrim {
                refreshAutoTrimPreview()
            }
        }
        .sheet(item: $review) { item in
            reviewSheet(item)
                .appPreferredColorScheme()
        }
        .alert("Could Not Prepare Normalization", isPresented: Binding(
            get: { errorMessage != nil },
            set: { if !$0 { errorMessage = nil } }
        )) {
            Button("OK", role: .cancel) { errorMessage = nil }
        } message: {
            Text(errorMessage ?? "The source PDF could not be inspected.")
        }
    }

    private var autoTrimCard: some View {
        AppCard(title: "Auto-Trim White Margins", icon: "crop") {
            VStack(alignment: .leading, spacing: AppTheme.Spacing.md) {
                if let sourceURL {
                    Label(sourceURL.lastPathComponent, systemImage: "doc.fill")
                        .font(AppTheme.Typography.body)
                        .lineLimit(1)
                } else {
                    AppInfoBanner(style: .warning, message: "Select exactly one source PDF to auto-trim white margins.")
                }

                VStack(alignment: .leading, spacing: AppTheme.Spacing.xs) {
                    Text("Crop Mode")
                        .font(AppTheme.Typography.rowTitleMedium)

                    AppSegmentedBar(
                        "Crop Mode",
                        selection: $autoTrimMode,
                        controlSize: .regular,
                        accessibilityLabel: String(localized: "Auto-Trim Crop Mode"),
                        accessibilityIdentifier: "pdf.autoTrim.cropMode"
                    ) {
                        ForEach(PDFAutoTrimMode.allCases) { mode in
                            Text(mode.localizedTitle).tag(mode)
                        }
                    }
                    .frame(maxWidth: 420, alignment: .leading)
                }

                VStack(alignment: .leading, spacing: AppTheme.Spacing.xs) {
                    HStack {
                        Text("Margin Padding")
                            .font(AppTheme.Typography.rowTitleMedium)
                        Spacer()
                        Text("\(Int(autoTrimPaddingPoints.rounded())) pt")
                            .font(AppTheme.Typography.monoCaption)
                            .foregroundStyle(.secondary)
                            .accessibilityIdentifier("pdf.autoTrim.paddingValue")
                    }

                    Slider(
                        value: $autoTrimPaddingPoints,
                        in: PDFAutoTrimOptions.minPaddingPoints...PDFAutoTrimOptions.maxPaddingPoints,
                        step: 1
                    )
                    .frame(maxWidth: 360)
                    .accessibilityLabel("Margin padding in points")
                    .accessibilityIdentifier("pdf.autoTrim.paddingSlider")
                }

                if isAnalyzingMargins {
                    HStack(spacing: AppTheme.Spacing.xs) {
                        ProgressView().controlSize(.small)
                        Text("Analyzing PDF margins…")
                            .font(AppTheme.Typography.caption)
                            .foregroundStyle(.secondary)
                    }
                } else if let autoTrimErrorMessage {
                    AppInfoBanner(style: .warning, message: autoTrimErrorMessage)
                } else if let analysis = autoTrimAnalysis {
                    AppInfoBanner(
                        style: analysis.trimmedPageCount > 0 ? .success : .info,
                        message: analysis.summaryText,
                        icon: analysis.trimmedPageCount > 0 ? "crop" : "info.circle"
                    )
                    .accessibilityIdentifier("pdf.autoTrim.liveFeedback")
                }

                Text("Losslessly updates each page's vector cropBox with zero rasterization. Text, links, and searchable OCR layers stay 100% sharp; blank pages remain untouched.")
                    .font(AppTheme.Typography.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                HStack {
                    Button {
                        refreshAutoTrimPreview()
                    } label: {
                        Label("Re-Analyze Margins", systemImage: "arrow.clockwise")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(sourceURL == nil || isAnalyzingMargins)

                    Spacer()

                    Button(action: submitAutoTrim) {
                        Label("Auto-Trim White Margins", systemImage: "crop")
                    }
                    .buttonStyle(.borderedProminent)
                    .fixedSize(horizontal: true, vertical: false)
                    .disabled(sourceURL == nil)
                    .accessibilityIdentifier("pdf.autoTrim.executeButton")
                }
            }
        }
    }

    private func refreshAutoTrimPreview() {
        guard let sourceURL, selectedFiles.count == 1 else {
            autoTrimAnalysis = nil
            autoTrimErrorMessage = nil
            isAnalyzingMargins = false
            return
        }
        let requestID = UUID()
        autoTrimRequestID = requestID
        isAnalyzingMargins = true
        autoTrimErrorMessage = nil

        let options = PDFAutoTrimOptions(
            marginPaddingPoints: autoTrimPaddingPoints.rounded(),
            mode: autoTrimMode
        )
        let suppliedPassword = password.isEmpty ? nil : password

        Task {
            do {
                let analysis = try await Task.detached(priority: .userInitiated) {
                    try PDFAutoTrimService.analyze(
                        sourceURL: sourceURL,
                        options: options,
                        password: suppliedPassword
                    )
                }.value
                guard autoTrimRequestID == requestID, self.sourceURL == sourceURL else { return }
                autoTrimAnalysis = analysis
                isAnalyzingMargins = false
            } catch {
                guard autoTrimRequestID == requestID else { return }
                autoTrimAnalysis = nil
                autoTrimErrorMessage = error.localizedDescription
                isAnalyzingMargins = false
            }
        }
    }

    private func submitAutoTrim() {
        guard selectedFiles.count == 1 else { return }
        let options = PDFAutoTrimOptions(
            marginPaddingPoints: autoTrimPaddingPoints.rounded(),
            mode: autoTrimMode
        )
        let suppliedPassword = password.isEmpty ? nil : password
        onSubmitAutoTrim?(options, suppliedPassword)
    }

    @ViewBuilder
    private func normalizationControlRow<Control: View>(_ label: LocalizedStringKey, @ViewBuilder control: () -> Control) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: AppTheme.Spacing.md) {
                Text(label)
                    .font(AppTheme.Typography.body)
                    .frame(width: 120, alignment: .leading)
                control()
                    .frame(width: AppTheme.Layout.settingsPickerWidth, alignment: .leading)
                Spacer(minLength: 0)
            }

            VStack(alignment: .leading, spacing: AppTheme.Spacing.xxs) {
                Text(label)
                    .font(AppTheme.Typography.caption)
                    .foregroundStyle(.secondary)
                control()
                    .frame(maxWidth: AppTheme.Layout.settingsPickerWidth, alignment: .leading)
            }
        }
    }

    @ViewBuilder
    private var targetControls: some View {
        switch targetMode {
        case .firstPage, .specificPage, .largestPage:
            if targetMode == .specificPage {
                normalizationControlRow("Source page") {
                    TextField("Source page number (1-based)", text: $specificPageText)
                        .textFieldStyle(.roundedBorder)
                        .accessibilityLabel("Specific source page number")
                }
            }
            normalizationControlRow("Orientation") {
                Picker("Orientation", selection: $orientation) {
                    Text("Match reference page").tag(PDFPageTargetOrientation.reference)
                    Text("Portrait").tag(PDFPageTargetOrientation.portrait)
                    Text("Landscape").tag(PDFPageTargetOrientation.landscape)
                }
                .labelsHidden()
            }
        case .standard:
            normalizationControlRow("Paper family") {
                Picker("Paper family", selection: $selectedCatalog) {
                    Text("ISO A").tag(PDFPageSizeCatalog.isoA)
                    Text("ISO B").tag(PDFPageSizeCatalog.isoB)
                    Text("JIS B").tag(PDFPageSizeCatalog.jisB)
                    Text("North American").tag(PDFPageSizeCatalog.northAmerican)
                }
                .labelsHidden()
            }
            normalizationControlRow("Paper format") {
                Picker("Paper format", selection: $selectedPaperID) {
                    ForEach(paperSizes) { paper in
                        Text(paper.name).tag(paper.id)
                    }
                }
                .labelsHidden()
            }
            normalizationControlRow("Orientation") {
                Picker("Orientation", selection: $orientation) {
                    Text("Portrait").tag(PDFPageTargetOrientation.portrait)
                    Text("Landscape").tag(PDFPageTargetOrientation.landscape)
                }
                .labelsHidden()
            }
        case .custom:
            ViewThatFits(in: .horizontal) {
                HStack(spacing: AppTheme.Spacing.sm) {
                    customDimensionFields
                    customUnitPicker
                }

                VStack(alignment: .leading, spacing: AppTheme.Spacing.xs) {
                    customDimensionFields
                    customUnitPicker
                }
            }
        }
    }

    @ViewBuilder
    private var customDimensionFields: some View {
        HStack(spacing: AppTheme.Spacing.sm) {
            TextField("Width", text: $customWidth)
                .textFieldStyle(.roundedBorder)
                .frame(maxWidth: 120)
                .accessibilityLabel("Custom page width")
            Text("×")
            TextField("Height", text: $customHeight)
                .textFieldStyle(.roundedBorder)
                .frame(maxWidth: 120)
                .accessibilityLabel("Custom page height")
        }
    }

    private var customUnitPicker: some View {
        Picker("Unit", selection: $customUnit) {
            ForEach(PDFMeasurementUnit.allCases) { unit in
                Text(LocalizedStringKey(unit.rawValue)).tag(unit)
            }
        }
        .labelsHidden()
        .frame(maxWidth: 100)
    }

    private func reviewSheet(_ item: Review) -> some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.md) {
            Text("Review Normalized PDF")
                .font(AppTheme.Typography.pageTitle)
            Text(item.sourceURL.lastPathComponent)
                .font(AppTheme.Typography.body)
                .foregroundStyle(.secondary)
            Text("Target: \(formatPoints(item.resolvedSize.widthPoints)) × \(formatPoints(item.resolvedSize.heightPoints)) pt")
            if let dimensions = formatMillimeters(item.resolvedSize) {
                Text("\(dimensions.width) × \(dimensions.height) mm")
                    .foregroundStyle(.secondary)
            }
            Text("\(item.pageCount) source page(s) will be processed in their original order.")

            if item.preflight.requiresConfirmation {
                Label("Detected structures may not survive this rewrite", systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(AppTheme.Colors.warning)
                    .font(AppTheme.Typography.body)
                ScrollView {
                    VStack(alignment: .leading, spacing: AppTheme.Spacing.xs) {
                        ForEach(item.preflight.detectedFeatures) { feature in
                            VStack(alignment: .leading, spacing: 2) {
                                Text(feature.title).fontWeight(.semibold)
                                Text(feature.detail).foregroundStyle(.secondary)
                            }
                            .font(AppTheme.Typography.caption)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxHeight: 160)
            } else {
                Text("No listed interactive or structural features were detected by this inspection.")
                    .foregroundStyle(.secondary)
            }

            Text("Normalization rewrites page appearance. Inspection is not exhaustive, and other PDF features may not be preserved.")
                .font(AppTheme.Typography.caption)
                .foregroundStyle(.secondary)

            HStack {
                Button("Cancel", role: .cancel) { review = nil }
                    .buttonStyle(.bordered)
                    .keyboardShortcut(.cancelAction)
                Spacer()
                Button("Continue to Queue") { submit(item) }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(AppTheme.Spacing.xl)
        .frame(minWidth: 460, idealWidth: 520, minHeight: 360)
        .appWorkspaceSurface()
    }

    private func inspectAndReview() {
        guard let sourceURL, selectedFiles.count == 1 else { return }
        let request: PDFPageNormalizationRequest
        do {
            request = PDFPageNormalizationRequest(target: try makeTarget())
        } catch {
            errorMessage = error.localizedDescription
            return
        }

        let requestID = UUID()
        activeRequestID = requestID
        isInspecting = true
        let suppliedPassword = password.isEmpty ? nil : password

        Task {
            do {
                let result = try await Task.detached(priority: .userInitiated) {
                    let size = try PDFPageNormalizationService.resolveTargetSize(
                        sourceURL: sourceURL,
                        target: request.target,
                        password: suppliedPassword
                    )
                    let report = try PDFDocumentInspector.inspect(url: sourceURL, password: suppliedPassword)
                    return (size, report.pageCount, PDFNormalizationPreflight.assess(report))
                }.value

                guard activeRequestID == requestID, self.sourceURL == sourceURL else { return }
                review = Review(
                    sourceURL: sourceURL,
                    request: request,
                    resolvedSize: result.0,
                    pageCount: result.1,
                    preflight: result.2
                )
                isInspecting = false
            } catch {
                guard activeRequestID == requestID else { return }
                errorMessage = error.localizedDescription
                isInspecting = false
            }
        }
    }

    private func submit(_ item: Review) {
        guard sourceURL == item.sourceURL,
              selectedFiles.count == 1 else {
            review = nil
            return
        }
        let suppliedPassword = password.isEmpty ? nil : password
        review = nil
        _ = item.preflight.submit(afterExplicitConfirmation: true) {
            onSubmit(item.request, suppliedPassword)
        }
    }

    private func makeTarget() throws -> PDFPageSizeTarget {
        switch targetMode {
        case .firstPage:
            return .firstPage(orientation: orientation)
        case .specificPage:
            guard let page = Int(specificPageText), page > 0 else {
                throw ConversionError.invalidInput("Enter a valid 1-based source page number.")
            }
            return .specificPage(pageNumber: page, orientation: orientation)
        case .largestPage:
            return .largestPage(orientation: orientation)
        case .standard:
            guard !selectedPaperID.isEmpty else {
                throw ConversionError.invalidInput("Choose a standard paper format.")
            }
            return .standard(paperID: selectedPaperID, orientation: orientation)
        case .custom:
            guard let width = parseMeasurement(customWidth), let height = parseMeasurement(customHeight) else {
                throw ConversionError.invalidInput("Enter valid custom width and height values.")
            }
            return .custom(width: width, height: height, unit: customUnit)
        }
    }

    private func parseMeasurement(_ text: String) -> Double? {
        let formatter = NumberFormatter()
        formatter.locale = .current
        formatter.numberStyle = .decimal
        return formatter.number(from: text)?.doubleValue
    }

    private func formatPoints(_ value: Double) -> String {
        value.formatted(.number.precision(.fractionLength(2)))
    }

    private func formatMillimeters(_ size: PDFResolvedPageSize) -> (width: String, height: String)? {
        guard let width = try? PDFMeasurementUnit.millimeters.value(fromPoints: size.widthPoints),
              let height = try? PDFMeasurementUnit.millimeters.value(fromPoints: size.heightPoints) else {
            return nil
        }
        return (
            width.formatted(.number.precision(.fractionLength(2))),
            height.formatted(.number.precision(.fractionLength(2)))
        )
    }
}
