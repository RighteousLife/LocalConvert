import SwiftUI
import PDFKit

struct PDFOCRView: View {
    @EnvironmentObject private var appState: AppState
    let selectedFiles: [DroppedFile]
    @Binding var password: String
    let onRunOCR: (PDFOCROptions) -> Void

    @State private var supportedLanguages: [String] = []
    @State private var previewStatus: String? = nil
    @State private var isAnalyzingPreview: Bool = false
    @State private var previewTask: Task<Void, Never>? = nil
    @State private var previewGeneration: UInt64 = 0
    @StateObject private var quickExtractController = PDFQuickTextExtractorController()

    private var ocrConfigKey: String {
        PDFToolboxStore.configKey(for: selectedFiles.map(\.url))
    }

    private var options: PDFOCROptions {
        appState.pdfToolboxStore.ocrConfig(for: ocrConfigKey)
    }

    private func ocrBinding<Value: Equatable>(
        title: String,
        coalesceKey: String? = nil,
        get: @escaping (PDFOCROptions) -> Value,
        set: @escaping (inout PDFOCROptions, Value) -> Void
    ) -> Binding<Value> {
        let key = ocrConfigKey
        let urls = selectedFiles.map(\.url)
        return Binding(
            get: { get(appState.pdfToolboxStore.ocrConfig(for: key)) },
            set: { newValue in
                appState.pdfToolboxStore.updateOCRConfig(
                    for: key,
                    affectedURLs: urls,
                    title: title,
                    coalesceKey: coalesceKey
                ) { cfg in
                    set(&cfg, newValue)
                }
            }
        )
    }

    private var primaryLanguageBinding: Binding<String> {
        ocrBinding(title: "Change OCR Primary Language", get: { $0.languageCodes.first ?? "en-US" }) { cfg, newPrimary in
            let currentSecondary = cfg.languageCodes.dropFirst().first
            var nextLangs = [newPrimary]
            if let currentSecondary, currentSecondary != newPrimary {
                nextLangs.append(currentSecondary)
            }
            cfg.languageCodes = nextLangs
        }
    }

    private var secondaryLanguageBinding: Binding<String> {
        ocrBinding(title: "Change OCR Secondary Language", get: { $0.languageCodes.dropFirst().first ?? "None" }) { cfg, newSecondary in
            let primary = cfg.languageCodes.first ?? "en-US"
            var nextLangs = [primary]
            if newSecondary != "None" && newSecondary != primary {
                nextLangs.append(newSecondary)
            }
            cfg.languageCodes = nextLangs
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.md) {
            AppCard(title: "Vision OCR Settings", icon: "text.viewfinder") {
                VStack(alignment: .leading, spacing: AppTheme.Spacing.sm) {
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: AppTheme.Spacing.md) {
                            recognitionLevelControl
                            primaryLanguageControl(maxWidth: AppTheme.Layout.settingsPickerWidth)
                            secondaryLanguageControl(maxWidth: AppTheme.Layout.settingsPickerWidth)
                        }

                        VStack(alignment: .leading, spacing: AppTheme.Spacing.sm) {
                            recognitionLevelControl
                            HStack(spacing: AppTheme.Spacing.md) {
                                primaryLanguageControl(maxWidth: .infinity)
                                secondaryLanguageControl(maxWidth: .infinity)
                            }
                        }

                        VStack(alignment: .leading, spacing: AppTheme.Spacing.sm) {
                            recognitionLevelControl
                            primaryLanguageControl(maxWidth: .infinity)
                            secondaryLanguageControl(maxWidth: .infinity)
                        }
                    }

                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: AppTheme.Spacing.lg) {
                            ocrPageRangeField
                                .frame(minWidth: 150, maxWidth: 220)
                            ocrDPISlider
                        }

                        VStack(alignment: .leading, spacing: AppTheme.Spacing.sm) {
                            ocrPageRangeField
                            ocrDPISlider
                        }
                    }

                    Group {
                        Toggle("Skip pages that already contain searchable text", isOn: ocrBinding(title: "Toggle Skip Searchable Pages", get: \.skipExistingTextPages, set: { $0.skipExistingTextPages = $1 }))
                        Toggle("Use Vision language correction", isOn: ocrBinding(title: "Toggle OCR Language Correction", get: \.usesLanguageCorrection, set: { $0.usesLanguageCorrection = $1 }))
                        Toggle("Auto-detect document languages (multi-script)", isOn: ocrBinding(title: "Toggle OCR Language Detection", get: \.automaticallyDetectsLanguage, set: { $0.automaticallyDetectsLanguage = $1 }))
                        Toggle("Sort multi-column reading order (left column then right)", isOn: ocrBinding(title: "Toggle Multi-Column OCR", get: \.multiColumnReadingOrder, set: { $0.multiColumnReadingOrder = $1 }))
                        Toggle("Auto-deskew tilted scanned pages", isOn: ocrBinding(title: "Toggle OCR Deskew", get: \.deskewPages, set: { $0.deskewPages = $1 }))
                        Toggle("Also export extracted text sidecar (.txt / .md)", isOn: ocrBinding(title: "Toggle OCR Text Sidecar", get: \.exportExtractedTextSidecar, set: { $0.exportExtractedTextSidecar = $1 }))
                            .accessibilityIdentifier("pdfOCR.exportSidecarToggle")

                        if options.exportExtractedTextSidecar {
                            HStack(spacing: AppTheme.Spacing.sm) {
                                Text("Sidecar Format:")
                                    .font(AppTheme.Typography.rowSubtitle)
                                    .foregroundStyle(.secondary)
                                AppSegmentedBar(
                                    "Sidecar Format",
                                    selection: ocrBinding(title: "Change OCR Sidecar Format", get: \.sidecarFormat, set: { $0.sidecarFormat = $1 }),
                                    controlSize: .small
                                ) {
                                    ForEach(PDFOCRSidecarFormat.allCases) { fmt in
                                        Text(LocalizedStringKey(fmt.rawValue)).tag(fmt)
                                    }
                                }
                                .frame(maxWidth: 280)
                                .accessibilityIdentifier("pdfOCR.sidecarFormatPicker")
                            }
                        }
                    }
                    .font(AppTheme.Typography.body)
                }
            }

            if selectedFiles.count == 1, let file = selectedFiles.first {
                VStack(alignment: .leading, spacing: AppTheme.Spacing.sm) {
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: AppTheme.Spacing.sm) {
                            inspectSearchableTextButton(url: file.url)
                            extractAndCopyTextButton(url: file.url)
                            Spacer(minLength: 0)
                        }

                        VStack(alignment: .leading, spacing: AppTheme.Spacing.xs) {
                            inspectSearchableTextButton(url: file.url)
                            extractAndCopyTextButton(url: file.url)
                        }
                    }

                    if let previewStatus {
                        AppInfoBanner(style: .info, message: previewStatus)
                    }

                    quickExtractStatusBanner
                }
            }

            ViewThatFits(in: .horizontal) {
                HStack(spacing: AppTheme.Spacing.md) {
                    Text("Generates a new PDF embedding an invisible CoreText layer over each OCR'd page, leaving your source PDF untouched. Batch selection supported.")
                        .font(AppTheme.Typography.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    runOCRButton
                }

                VStack(alignment: .leading, spacing: AppTheme.Spacing.sm) {
                    Text("Generates a new PDF embedding an invisible CoreText layer over each OCR'd page, leaving your source PDF untouched. Batch selection supported.")
                        .font(AppTheme.Typography.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    HStack {
                        Spacer(minLength: 0)
                        runOCRButton
                    }
                }
            }
        }
        .onAppear {
            loadLanguages()
            quickExtractController.handleSourceChange(to: selectedFiles.first?.url)
        }
        .onChange(of: options.recognitionLevel) {
            loadLanguages()
        }
        .onChange(of: selectedFiles.first?.url) { _, newURL in
            previewGeneration &+= 1
            previewTask?.cancel()
            previewTask = nil
            isAnalyzingPreview = false
            previewStatus = nil
            quickExtractController.handleSourceChange(to: newURL)
        }
        .onDisappear {
            previewGeneration &+= 1
            previewTask?.cancel()
            previewTask = nil
            isAnalyzingPreview = false
            quickExtractController.cancelAndInvalidate()
        }
    }

    private func inspectSearchableTextButton(url: URL) -> some View {
        Button {
            inspectExistingText(url: url)
        } label: {
            Label(isAnalyzingPreview ? "Inspecting..." : "Preview / Check Searchable Text", systemImage: "doc.text.magnifyingglass")
                .lineLimit(1)
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
        .disabled(isAnalyzingPreview)
    }

    @ViewBuilder
    private func extractAndCopyTextButton(url: URL) -> some View {
        if quickExtractController.isExtracting {
            HStack(spacing: AppTheme.Spacing.xs) {
                ProgressView()
                    .controlSize(.small)
                Button("Cancel") {
                    quickExtractController.cancelAndInvalidate()
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .accessibilityIdentifier("pdfOCR.cancelExtractCopyButton")
            }
        } else {
            Button {
                quickExtractController.startExtractAndCopy(sourceURL: url, options: resolvedOptions())
            } label: {
                Label("Extract & Copy Text", systemImage: "doc.on.clipboard")
                    .lineLimit(1)
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .accessibilityLabel("Extract text on-device and copy to clipboard")
            .accessibilityIdentifier("pdfOCR.extractAndCopyButton")
        }
    }

    @ViewBuilder
    private var quickExtractStatusBanner: some View {
        switch quickExtractController.state {
        case .idle:
            EmptyView()
        case .extracting(let progressText):
            AppInfoBanner(style: .info, message: progressText)
                .accessibilityIdentifier("pdfOCR.extractStatus.extracting")
        case .copied(let characters, let pages):
            AppInfoBanner(
                style: .success,
                message: pages == 1
                    ? String(localized: "Copied \(characters) characters from 1 page to clipboard.")
                    : String(localized: "Copied \(characters) characters from \(pages) pages to clipboard.")
            )
            .accessibilityIdentifier("pdfOCR.extractStatus.copied")
        case .empty(let pages):
            AppInfoBanner(
                style: .warning,
                message: pages == 1
                    ? String(localized: "No recognizable text was found on 1 page. Your clipboard was left unchanged.")
                    : String(localized: "No recognizable text was found across \(pages) pages. Your clipboard was left unchanged.")
            )
            .accessibilityIdentifier("pdfOCR.extractStatus.empty")
        case .failed(let message):
            AppInfoBanner(style: .error, message: message)
                .accessibilityIdentifier("pdfOCR.extractStatus.failed")
        }
    }

    private var ocrPageRangeField: some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.xxs) {
            Text("Page Ranges (Optional)")
                .font(AppTheme.Typography.caption)
                .foregroundStyle(.secondary)
            TextField("All pages (e.g. 1-3, 5)", text: ocrBinding(title: "Edit OCR Page Range", coalesceKey: "ocr_ranges", get: \.pageRanges, set: { $0.pageRanges = $1 }))
                .textFieldStyle(.roundedBorder)
        }
    }

    private var ocrDPISlider: some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.xxs) {
            Text("Rasterization DPI: \(Int(options.renderDPI))")
                .font(AppTheme.Typography.caption)
                .foregroundStyle(.secondary)
            Slider(value: ocrBinding(title: "Change OCR Resolution", coalesceKey: "ocr_dpi", get: \.renderDPI, set: { $0.renderDPI = $1 }), in: 120...300, step: 20)
                .frame(minWidth: 130, maxWidth: 180)
                .accessibilityLabel("OCR rasterization resolution")
                .accessibilityValue("\(Int(options.renderDPI)) DPI")
        }
    }

    private var runOCRButton: some View {
        Button {
            onRunOCR(resolvedOptions())
        } label: {
            Label(selectedFiles.count > 1 ? "Batch OCR (\(selectedFiles.count) PDFs)" : "Create Searchable PDF", systemImage: "text.viewfinder")
        }
        .buttonStyle(.borderedProminent)
        .controlSize(.large)
        .fixedSize(horizontal: true, vertical: false)
        .disabled(selectedFiles.isEmpty)
    }

    private var recognitionLevelControl: some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.xxs) {
            Text("Recognition Level")
                .font(AppTheme.Typography.caption)
                .foregroundStyle(.secondary)
            AppSegmentedBar("Recognition Level", selection: ocrBinding(title: "Change OCR Recognition Level", get: \.recognitionLevel, set: { $0.recognitionLevel = $1 })) {
                ForEach(PDFOCRRecognitionLevel.allCases) { level in
                    Text(level.displayName).tag(level)
                }
            }
            .frame(width: 170)
        }
    }

    @ViewBuilder
    private func primaryLanguageControl(maxWidth: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.xxs) {
            Text("Primary Language")
                .font(AppTheme.Typography.caption)
                .foregroundStyle(.secondary)
            Picker("Primary Language", selection: primaryLanguageBinding) {
                ForEach(supportedLanguages, id: \.self) { code in
                    Text(PDFOCRService.humanLanguageName(for: code)).tag(code)
                }
            }
            .labelsHidden()
            .frame(minWidth: 150, maxWidth: maxWidth, alignment: .leading)
        }
    }

    @ViewBuilder
    private func secondaryLanguageControl(maxWidth: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.xxs) {
            Text("Secondary Language")
                .font(AppTheme.Typography.caption)
                .foregroundStyle(.secondary)
            Picker("Secondary Language", selection: secondaryLanguageBinding) {
                Text("None").tag("None")
                ForEach(supportedLanguages, id: \.self) { code in
                    Text(PDFOCRService.humanLanguageName(for: code)).tag(code)
                }
            }
            .labelsHidden()
            .frame(minWidth: 140, maxWidth: maxWidth, alignment: .leading)
        }
    }

    private func loadLanguages() {
        supportedLanguages = PDFOCRService.supportedLanguages(for: options.recognitionLevel)
    }

    private func resolvedOptions() -> PDFOCROptions {
        var copy = options
        if copy.languageCodes.isEmpty {
            copy.languageCodes = ["en-US"]
        }
        copy.password = password.isEmpty ? nil : password
        return copy
    }

    private func inspectExistingText(url: URL) {
        previewGeneration &+= 1
        let token = previewGeneration
        let targetURL = url.standardizedFileURL
        previewTask?.cancel()
        isAnalyzingPreview = true
        previewStatus = nil
        let pwd = password.isEmpty ? nil : password
        previewTask = Task.detached {
            do {
                try Task.checkCancellation()
                let report = try PDFDocumentInspector.inspect(url: targetURL, password: pwd)
                try Task.checkCancellation()
                let summary: String
                if let doc = PDFDocument(url: targetURL) {
                    if doc.isLocked, let pwd { _ = doc.unlock(withPassword: pwd) }
                    let charCount = (doc.string ?? "").trimmingCharacters(in: .whitespacesAndNewlines).count
                    summary = charCount >= 12
                        ? "\(report.pageCount) page(s), already has ~\(charCount) selectable text characters."
                        : "\(report.pageCount) page(s), scanned/image-heavy (no searchable text layer detected)."
                } else {
                    summary = "Unable to inspect text."
                }
                await MainActor.run {
                    guard previewGeneration == token else { return }
                    previewStatus = summary
                    isAnalyzingPreview = false
                }
            } catch is CancellationError {
                await MainActor.run {
                    guard previewGeneration == token else { return }
                    isAnalyzingPreview = false
                }
            } catch {
                await MainActor.run {
                    guard previewGeneration == token else { return }
                    previewStatus = error.localizedDescription
                    isAnalyzingPreview = false
                }
            }
        }
    }
}
