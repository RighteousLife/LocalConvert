import SwiftUI
import AppKit

struct PDFSlidePrintPrepSectionView: View {
    @EnvironmentObject var appState: AppState

    let inputURL: URL?
    let password: String?
    let outputDirectory: URL

    @State private var mode: PDFSlidePrintPrepMode = .nUp

    // N-Up state
    @State private var nupLayout: PDFNUpLayout = .twoUp
    @State private var sheetSize: PDFNUpSheetSize = .auto
    @State private var orientation: PDFNUpOrientation = .auto
    @State private var useOuterMargins: Bool = true
    @State private var drawHairlineBorder: Bool = true

    // Auto-Crop state
    @State private var uniformAcrossDocument: Bool = true
    @State private var paddingPoints: Double = 12.0
    @State private var luminanceThreshold: Double = 0.94

    // Invert / Grayscale state
    @State private var colorMode: PDFPrintColorMode = .invertAndGrayscale
    @State private var printDPI: Int = 200

    // Execution state
    @State private var isProcessing: Bool = false
    @State private var statusMessage: String? = nil
    @State private var errorMessage: String? = nil
    @State private var lastOutputURL: URL? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.md) {
            if inputURL == nil {
                AppInfoBanner(
                    style: .info,
                    message: String(localized: "Select a single PDF above to create N-up sheets, auto-crop white margins, or invert dark slides for clean printing.")
                )
            } else {
                ViewThatFits(in: .horizontal) {
                    Picker("", selection: $mode) {
                        ForEach(PDFSlidePrintPrepMode.allCases) { prepMode in
                            Text(LocalizedStringKey(prepMode.rawValue)).tag(prepMode)
                        }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .accessibilityIdentifier("pdf.printPrep.mode")

                    PDFFlowLayout(horizontalSpacing: 6, verticalSpacing: 6) {
                        ForEach(PDFSlidePrintPrepMode.allCases) { prepMode in
                            let isSelected = mode == prepMode
                            Button {
                                mode = prepMode
                            } label: {
                                Text(LocalizedStringKey(prepMode.rawValue))
                                    .font(AppTheme.Typography.caption)
                                    .lineLimit(1)
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                            .tint(isSelected ? AppTheme.Colors.accent : .secondary)
                            .fixedSize(horizontal: true, vertical: false)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityElement(children: .contain)
                    .accessibilityIdentifier("pdf.printPrep.mode")
                }

                if let errorMessage {
                    AppInfoBanner(style: .error, message: errorMessage)
                } else if let statusMessage {
                    AppInfoBanner(
                        style: .success,
                        message: statusMessage,
                        actionTitle: lastOutputURL != nil ? "Reveal in Finder" : nil,
                        onAction: lastOutputURL.map { url in
                            { NSWorkspace.shared.activateFileViewerSelecting([url]) }
                        }
                    )
                }

                switch mode {
                case .nUp:
                    nUpCard
                case .autoCrop:
                    autoCropCard
                case .invertGrayscale:
                    invertGrayscaleCard
                }

                HStack(spacing: AppTheme.Spacing.sm) {
                    if isProcessing {
                        ProgressView()
                            .controlSize(.small)
                        Text("Processing PDF...")
                            .font(AppTheme.Typography.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button(action: runSelectedOperation) {
                        Label(runButtonTitle, systemImage: runButtonIcon)
                    }
                    .buttonStyle(.borderedProminent)
                    .fixedSize(horizontal: true, vertical: false)
                    .disabled(inputURL == nil || isProcessing)
                    .accessibilityIdentifier("pdf.printPrep.run")
                }
            }
        }
        .onChange(of: inputURL) { _, _ in
            statusMessage = nil
            errorMessage = nil
            lastOutputURL = nil
        }
    }

    // MARK: - Mode Cards

    @ViewBuilder
    private var nUpCard: some View {
        AppCard(title: String(localized: "N-Up Sheet Layout"), icon: "square.grid.2x2") {
            VStack(alignment: .leading, spacing: AppTheme.Spacing.md) {
                VStack(alignment: .leading, spacing: AppTheme.Spacing.xs) {
                    Text("Pages per sheet")
                        .font(AppTheme.Typography.caption)
                        .foregroundStyle(.secondary)
                    Picker("Pages per sheet", selection: $nupLayout) {
                        ForEach(PDFNUpLayout.allCases) { layout in
                            Text(LocalizedStringKey(layout.rawValue)).tag(layout)
                        }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .accessibilityIdentifier("pdf.printPrep.nupLayout")
                }

                ViewThatFits(in: .horizontal) {
                    HStack(spacing: AppTheme.Spacing.md) {
                        sheetSizePicker
                        orientationPicker
                    }
                    VStack(alignment: .leading, spacing: AppTheme.Spacing.sm) {
                        sheetSizePicker
                        orientationPicker
                    }
                }

                VStack(alignment: .leading, spacing: AppTheme.Spacing.xs) {
                    Toggle("Include outer margins (24 pt)", isOn: $useOuterMargins)
                        .accessibilityIdentifier("pdf.printPrep.nupMargins")
                    Toggle("Draw hairline cell borders", isOn: $drawHairlineBorder)
                        .accessibilityIdentifier("pdf.printPrep.nupBorders")
                }
            }
        }
    }

    @ViewBuilder
    private var sheetSizePicker: some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.xxs) {
            Text("Sheet size")
                .font(AppTheme.Typography.caption)
                .foregroundStyle(.secondary)
            Picker("Sheet size", selection: $sheetSize) {
                ForEach(PDFNUpSheetSize.allCases) { size in
                    Text(LocalizedStringKey(size.rawValue)).tag(size)
                }
            }
            .labelsHidden()
            .frame(minWidth: 160, maxWidth: AppTheme.Layout.settingsPickerWidth)
            .accessibilityIdentifier("pdf.printPrep.sheetSize")
        }
    }

    @ViewBuilder
    private var orientationPicker: some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.xxs) {
            Text("Orientation")
                .font(AppTheme.Typography.caption)
                .foregroundStyle(.secondary)
            Picker("Orientation", selection: $orientation) {
                ForEach(PDFNUpOrientation.allCases) { item in
                    Text(LocalizedStringKey(item.rawValue)).tag(item)
                }
            }
            .labelsHidden()
            .frame(minWidth: 160, maxWidth: AppTheme.Layout.settingsPickerWidth)
            .accessibilityIdentifier("pdf.printPrep.orientation")
        }
    }

    @ViewBuilder
    private var autoCropCard: some View {
        AppCard(title: String(localized: "Vector-Safe Auto-Crop Margins"), icon: "crop") {
            VStack(alignment: .leading, spacing: AppTheme.Spacing.md) {
                Toggle("Uniform crop across document", isOn: $uniformAcrossDocument)
                    .accessibilityIdentifier("pdf.printPrep.autoCrop.uniform")

                VStack(alignment: .leading, spacing: AppTheme.Spacing.xs) {
                    HStack {
                        Text("Margin padding")
                            .font(AppTheme.Typography.caption)
                            .foregroundStyle(.secondary)
                        Spacer()
                        Text("\(Int(paddingPoints.rounded())) pt")
                            .font(AppTheme.Typography.monoCaption)
                            .foregroundStyle(.secondary)
                    }
                    Slider(value: $paddingPoints, in: 0...36, step: 2)
                        .accessibilityIdentifier("pdf.printPrep.autoCrop.padding")
                }

                VStack(alignment: .leading, spacing: AppTheme.Spacing.xs) {
                    HStack {
                        Text("White threshold")
                            .font(AppTheme.Typography.caption)
                            .foregroundStyle(.secondary)
                        Spacer()
                        Text("\(Int((luminanceThreshold * 100).rounded()))%")
                            .font(AppTheme.Typography.monoCaption)
                            .foregroundStyle(.secondary)
                    }
                    Slider(value: $luminanceThreshold, in: 0.80...0.99, step: 0.01)
                        .accessibilityIdentifier("pdf.printPrep.autoCrop.threshold")
                }

                Text("Adjusts PDF CropBox and TrimBox directly so text and vector graphics remain sharp.")
                    .font(AppTheme.Typography.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder
    private var invertGrayscaleCard: some View {
        AppCard(title: String(localized: "Dark-Slide Invert & Grayscale"), icon: "circle.lefthalf.filled") {
            VStack(alignment: .leading, spacing: AppTheme.Spacing.md) {
                VStack(alignment: .leading, spacing: AppTheme.Spacing.xs) {
                    Text("Color transform")
                        .font(AppTheme.Typography.caption)
                        .foregroundStyle(.secondary)
                    Picker("Color transform", selection: $colorMode) {
                        ForEach(PDFPrintColorMode.allCases) { item in
                            Text(LocalizedStringKey(item.rawValue)).tag(item)
                        }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .accessibilityIdentifier("pdf.printPrep.colorMode")
                }

                HStack(spacing: AppTheme.Spacing.md) {
                    Text("Print resolution")
                        .font(AppTheme.Typography.caption)
                        .foregroundStyle(.secondary)
                    Picker("Print resolution", selection: $printDPI) {
                        Text("150 DPI").tag(150)
                        Text("200 DPI").tag(200)
                        Text("300 DPI").tag(300)
                    }
                    .labelsHidden()
                    .frame(width: 160)
                    .accessibilityIdentifier("pdf.printPrep.dpi")
                    Spacer()
                }

                Text("Converts dark presentation slides to bright, ink-saving pages for clean printing.")
                    .font(AppTheme.Typography.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    // MARK: - Helpers & Execution

    private var runButtonTitle: LocalizedStringKey {
        switch mode {
        case .nUp: return "Create N-Up PDF"
        case .autoCrop: return "Auto-Crop Margins"
        case .invertGrayscale: return "Apply Print Colors"
        }
    }

    private var runButtonIcon: String {
        switch mode {
        case .nUp: return "square.grid.2x2"
        case .autoCrop: return "crop"
        case .invertGrayscale: return "printer"
        }
    }

    private func runSelectedOperation() {
        guard !isProcessing, let sourceURL = inputURL else { return }

        isProcessing = true
        errorMessage = nil
        statusMessage = nil
        lastOutputURL = nil

        let suffix: String
        let presetLabel: String
        switch mode {
        case .nUp:
            suffix = "_\(nupLayout.pagesPerSheet)up"
            presetLabel = String(localized: "N-Up Sheet")
        case .autoCrop:
            suffix = "_cropped"
            presetLabel = String(localized: "Auto-Crop Margins")
        case .invertGrayscale:
            suffix = "_print_ready"
            presetLabel = String(localized: "Invert / Grayscale")
        }

        let targetDir = outputDirectory
        let reservedOutURL: URL
        do {
            try OutputReservationCoordinator.validateWritableDirectory(targetDir)
            let baseName = FileFormat.baseNameByStrippingExtension(from: sourceURL) + suffix
            reservedOutURL = try OutputReservationCoordinator.reserveUniqueOutputURL(
                directory: targetDir,
                baseName: baseName,
                extension: "pdf",
                sourceURL: sourceURL,
                policy: .createUnique
            )
        } catch {
            isProcessing = false
            errorMessage = error.localizedDescription
            return
        }

        let selectedMode = mode
        let currentPassword = password
        let capturedLayout = nupLayout
        let capturedSheetSize = sheetSize
        let capturedOrientation = orientation
        let capturedOuterMargin = useOuterMargins ? 24.0 : 0.0
        let capturedBorder = drawHairlineBorder
        let capturedUniform = uniformAcrossDocument
        let capturedPadding = paddingPoints
        let capturedThreshold = luminanceThreshold
        let capturedColorMode = colorMode
        let capturedDPI = printDPI
        let inputSizeBytes = Self.fileSizeBytes(at: sourceURL)

        Task {
            defer { OutputReservationCoordinator.releaseReservedOutputURL(reservedOutURL) }
            do {
                let result: PDFSlidePrintPrepResult
                switch selectedMode {
                case .nUp:
                    let request = PDFNUpRequest(
                        inputURL: sourceURL,
                        outputURL: reservedOutURL,
                        layout: capturedLayout,
                        sheetSize: capturedSheetSize,
                        orientation: capturedOrientation,
                        outerMarginPoints: capturedOuterMargin,
                        cellGutterPoints: 14.0,
                        drawHairlineBorder: capturedBorder,
                        password: currentPassword
                    )
                    result = try await PDFSlidePrintPrepEngine.imposeNUp(request)

                case .autoCrop:
                    let request = PDFAutoCropRequest(
                        inputURL: sourceURL,
                        outputURL: reservedOutURL,
                        luminanceThreshold: capturedThreshold,
                        paddingPoints: capturedPadding,
                        uniformAcrossDocument: capturedUniform,
                        password: currentPassword
                    )
                    result = try await PDFSlidePrintPrepEngine.autoCropWhiteMargins(request)

                case .invertGrayscale:
                    let request = PDFPrintColorTransformRequest(
                        inputURL: sourceURL,
                        outputURL: reservedOutURL,
                        colorMode: capturedColorMode,
                        dpi: capturedDPI,
                        password: currentPassword
                    )
                    result = try await PDFSlidePrintPrepEngine.transformPrintColors(request)
                }

                let outputSizeBytes = Self.fileSizeBytes(at: result.outputURL)

                await MainActor.run {
                    isProcessing = false
                    lastOutputURL = result.outputURL
                    statusMessage = result.summary
                    if AppSettings.shared.saveConversionHistory {
                        appState.historyManager.addEntry(
                            ConversionHistoryItem(
                                inputFilename: sourceURL.lastPathComponent,
                                inputFormatName: FileFormat.pdf.displayName,
                                outputFilename: result.outputURL.lastPathComponent,
                                outputFormatName: FileFormat.pdf.displayName,
                                status: .completed,
                                inputSizeBytes: inputSizeBytes,
                                outputSizeBytes: outputSizeBytes,
                                presetName: presetLabel,
                                outputURLPath: result.outputURL.path,
                                inputURLPath: sourceURL.path,
                                source: .manual
                            )
                        )
                    }
                }
            } catch {
                await MainActor.run {
                    isProcessing = false
                    errorMessage = error.localizedDescription
                }
            }
        }
    }

    private static func fileSizeBytes(at url: URL) -> Int64 {
        (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.int64Value ?? 0
    }
}
