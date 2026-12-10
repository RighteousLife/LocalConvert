import SwiftUI
import AppKit
import UniformTypeIdentifiers

// MARK: - Shareable Screenshot Framing Studio Sheet

struct ScreenshotFramingSheetView: View {
    @Environment(\.dismiss) private var dismiss

    private let initialURL: URL?
    private let initialCGImage: CGImage?
    private let onDismiss: (() -> Void)?

    @State private var config: ScreenshotFrameConfig
    @State private var currentSourceURL: URL?
    @State private var sourceCGImage: CGImage?
    @State private var previewSourceCGImage: CGImage?
    @State private var previewNSImage: NSImage?
    @State private var sourceGeneration: Int = 0
    @State private var isLoadingSource: Bool = false
    @State private var isRenderingPreview: Bool = false
    @State private var isExporting: Bool = false
    @State private var isDropTargeted: Bool = false
    @State private var feedbackBanner: (message: String, isError: Bool)?

    @State private var decodeTask: Task<Void, Never>?
    @State private var exportTask: Task<Void, Never>?

    init(
        initialURL: URL? = nil,
        initialCGImage: CGImage? = nil,
        initialConfig: ScreenshotFrameConfig = ScreenshotFrameConfig(),
        onDismiss: (() -> Void)? = nil
    ) {
        self.initialURL = initialURL
        self.initialCGImage = initialCGImage
        self.onDismiss = onDismiss
        _config = State(initialValue: initialConfig)
        _currentSourceURL = State(initialValue: initialURL)
    }

    private struct PreviewRenderKey: Equatable {
        let generation: Int
        let config: ScreenshotFrameConfig
    }

    private var outputDimensions: (width: Int, height: Int) {
        guard let sourceCGImage else { return (0, 0) }
        let layout = ScreenshotFramingService.computeOutputLayout(
            imageWidth: sourceCGImage.width,
            imageHeight: sourceCGImage.height,
            config: config
        )
        return (layout.canvasWidth, layout.canvasHeight)
    }

    var body: some View {
        VStack(spacing: 0) {
            headerBar
            AppDivider()

            GeometryReader { proxy in
                if proxy.size.width >= 660 {
                    HStack(alignment: .top, spacing: AppTheme.Spacing.md) {
                        previewPane
                            .frame(maxWidth: .infinity, maxHeight: .infinity)

                        ScrollView(.vertical) {
                            controlsPanel
                                .padding(AppTheme.Spacing.cardInnerPadding)
                        }
                        .frame(width: min(310, max(265, proxy.size.width * 0.39)))
                        .background(AppTheme.Colors.subtleSurface)
                        .clipShape(RoundedRectangle(cornerRadius: AppTheme.Radius.cardCornerRadius))
                        .overlay(
                            RoundedRectangle(cornerRadius: AppTheme.Radius.cardCornerRadius)
                                .strokeBorder(AppTheme.Colors.cardBorder, lineWidth: 1)
                        )
                    }
                    .padding(AppTheme.Spacing.md)
                } else {
                    ScrollView(.vertical) {
                        VStack(alignment: .leading, spacing: AppTheme.Spacing.md) {
                            previewPane
                                .frame(minHeight: 240, maxHeight: 320)

                            controlsPanel
                                .padding(AppTheme.Spacing.cardInnerPadding)
                                .background(AppTheme.Colors.subtleSurface)
                                .clipShape(RoundedRectangle(cornerRadius: AppTheme.Radius.cardCornerRadius))
                                .overlay(
                                    RoundedRectangle(cornerRadius: AppTheme.Radius.cardCornerRadius)
                                        .strokeBorder(AppTheme.Colors.cardBorder, lineWidth: 1)
                                )
                        }
                        .padding(AppTheme.Spacing.md)
                    }
                }
            }

            AppDivider()
            footerBar
        }
        .frame(
            minWidth: 620,
            idealWidth: 780,
            maxWidth: 980,
            minHeight: 470,
            idealHeight: 550,
            maxHeight: 740
        )
        .background(AppTheme.Colors.workspaceBackground)
        .onAppear {
            loadInitialSourceIfNeeded()
        }
        .onDisappear {
            decodeTask?.cancel()
            exportTask?.cancel()
        }
        .task(id: PreviewRenderKey(generation: sourceGeneration, config: config)) {
            await renderDebouncedPreview()
        }
    }

    // MARK: - Header & Footer

    private var headerBar: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: AppTheme.Spacing.sm) {
                headerTitleGroup
                Spacer(minLength: AppTheme.Spacing.sm)
                headerSourceActions
                doneButton
            }
            VStack(alignment: .leading, spacing: AppTheme.Spacing.xs) {
                HStack(spacing: AppTheme.Spacing.sm) {
                    headerTitleGroup
                    Spacer(minLength: AppTheme.Spacing.xs)
                    doneButton
                }
                HStack(spacing: AppTheme.Spacing.sm) {
                    headerSourceActions
                    Spacer(minLength: 0)
                }
            }
        }
        .padding(.horizontal, AppTheme.Spacing.md)
        .padding(.vertical, AppTheme.Spacing.headerBarVerticalPadding)
        .background(AppTheme.Colors.subtleSurface)
    }

    private var headerTitleGroup: some View {
        HStack(spacing: AppTheme.Spacing.xs + 2) {
            Image(systemName: "sparkles.rectangle.stack")
                .font(AppTheme.Typography.pageTitle)
                .foregroundStyle(AppTheme.Colors.accent)
            Text("Screenshot Framing Studio")
                .font(AppTheme.Typography.pageTitle)
                .lineLimit(1)
            if sourceCGImage != nil {
                AppStatusBadge(
                    text: "\(outputDimensions.width) × \(outputDimensions.height) px",
                    tint: AppTheme.Colors.accent
                )
            }
        }
    }

    @ViewBuilder
    private var headerSourceActions: some View {
        Button("Load Image...") {
            pickSourceImage()
        }
        .controlSize(.small)
        .buttonStyle(.bordered)

        Button("Paste Clipboard") {
            loadFromClipboard()
        }
        .controlSize(.small)
        .buttonStyle(.bordered)
    }

    private var doneButton: some View {
        Button("Done") {
            if let onDismiss {
                onDismiss()
            } else {
                dismiss()
            }
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
        .keyboardShortcut(.cancelAction)
    }

    private var footerBar: some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.sm) {
            if let banner = feedbackBanner {
                AppInfoBanner(
                    style: banner.isError ? .error : .success,
                    message: banner.message,
                    onDismiss: { feedbackBanner = nil }
                )
            }

            ViewThatFits(in: .horizontal) {
                HStack(spacing: AppTheme.Spacing.sm) {
                    sourceSubtitleText
                    Spacer(minLength: AppTheme.Spacing.sm)
                    footerActionButtons
                }
                VStack(alignment: .leading, spacing: AppTheme.Spacing.xs) {
                    sourceSubtitleText
                    HStack(spacing: AppTheme.Spacing.sm) {
                        footerActionButtons
                        Spacer(minLength: 0)
                    }
                }
            }
        }
        .padding(.horizontal, AppTheme.Spacing.md)
        .padding(.vertical, AppTheme.Spacing.sm)
        .background(AppTheme.Colors.surfaceBackground)
    }

    @ViewBuilder
    private var sourceSubtitleText: some View {
        if let url = currentSourceURL {
            Text(url.lastPathComponent)
                .font(AppTheme.Typography.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.middle)
        } else if let src = sourceCGImage {
            Text("Clipboard Image (\(src.width) × \(src.height) px)")
                .font(AppTheme.Typography.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        } else {
            Text("Load an image or paste a screenshot from the clipboard.")
                .font(AppTheme.Typography.caption)
                .foregroundStyle(.secondary)
                .lineLimit(2)
        }
    }

    @ViewBuilder
    private var footerActionButtons: some View {
        Button {
            saveFramedPNG()
        } label: {
            Label("Save Framed PNG...", systemImage: "square.and.arrow.down")
        }
        .buttonStyle(.bordered)
        .disabled(sourceCGImage == nil || isExporting)

        Button {
            copyFramedImageToClipboard()
        } label: {
            Label("Copy Framed Image", systemImage: "doc.on.clipboard")
        }
        .buttonStyle(.borderedProminent)
        .disabled(sourceCGImage == nil || isExporting)
        .accessibilityIdentifier("imageToolbox.screenshotFrame.copyClipboard")
    }

    // MARK: - Preview Pane

    private var previewPane: some View {
        ZStack {
            RoundedRectangle(cornerRadius: AppTheme.Radius.md)
                .fill(AppTheme.Colors.elevatedSurface)

            if isLoadingSource {
                ProgressView("Loading image...")
                    .controlSize(.regular)
            } else if let previewNSImage {
                Image(nsImage: previewNSImage)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .padding(AppTheme.Spacing.md)
                    .accessibilityLabel("Framed screenshot preview")
            } else if sourceCGImage != nil {
                ProgressView("Rendering preview...")
                    .controlSize(.regular)
            } else {
                VStack(spacing: AppTheme.Spacing.md) {
                    Image(systemName: "photo.on.rectangle.angled")
                        .font(.system(size: 36))
                        .foregroundStyle(.secondary)
                    Text("No Screenshot Loaded")
                        .font(AppTheme.Typography.cardTitle)
                    Text("Drop an image here, pick a file, or paste directly from your clipboard.")
                        .font(AppTheme.Typography.caption)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: 280)
                    HStack(spacing: AppTheme.Spacing.sm) {
                        Button("Load Image...") {
                            pickSourceImage()
                        }
                        .buttonStyle(.bordered)
                        Button("Paste Clipboard") {
                            loadFromClipboard()
                        }
                        .buttonStyle(.borderedProminent)
                    }
                }
                .padding(AppTheme.Spacing.lg)
            }

            if isRenderingPreview && previewNSImage != nil {
                VStack {
                    HStack {
                        Spacer()
                        ProgressView()
                            .controlSize(.small)
                            .padding(6)
                            .background(.regularMaterial, in: Circle())
                    }
                    Spacer()
                }
                .padding(AppTheme.Spacing.sm)
            }
        }
        .overlay(
            RoundedRectangle(cornerRadius: AppTheme.Radius.md)
                .strokeBorder(
                    isDropTargeted ? AppTheme.Colors.accent : AppTheme.Colors.cardBorder,
                    lineWidth: isDropTargeted ? 2 : 1
                )
        )
        .onDrop(of: [.fileURL], isTargeted: $isDropTargeted) { providers in
            handleDroppedProviders(providers)
        }
    }

    // MARK: - Controls Panel

    private var controlsPanel: some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.md) {
            VStack(alignment: .leading, spacing: AppTheme.Spacing.xs) {
                HStack {
                    Text("Backdrop Preset")
                        .font(AppTheme.Typography.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                }

                SettingsPopUpPicker(
                    selection: $config.backdropPreset,
                    options: ScreenshotBackdropPreset.allCases.map {
                        SettingsPopUpOption(value: $0, title: $0.localizedTitle)
                    },
                    width: AppTheme.Layout.settingsPickerWidth,
                    accessibilityLabel: "Backdrop Preset",
                    accessibilityIdentifier: "imageToolbox.screenshotFrame.preset"
                )

                LazyVGrid(
                    columns: [GridItem(.adaptive(minimum: 40), spacing: AppTheme.Spacing.xs)],
                    spacing: AppTheme.Spacing.xs
                ) {
                    ForEach(ScreenshotBackdropPreset.allCases) { preset in
                        let isSelected = config.backdropPreset == preset
                        Button {
                            config.backdropPreset = preset
                        } label: {
                            RoundedRectangle(cornerRadius: AppTheme.Radius.xs)
                                .fill(preset.previewGradient)
                                .frame(height: 24)
                                .overlay(
                                    RoundedRectangle(cornerRadius: AppTheme.Radius.xs)
                                        .strokeBorder(
                                            isSelected ? AppTheme.Colors.accent : AppTheme.Colors.cardBorder,
                                            lineWidth: isSelected ? 2 : 1
                                        )
                                )
                        }
                        .buttonStyle(.plain)
                        .help(preset.localizedTitle)
                        .accessibilityLabel(preset.localizedTitle)
                    }
                }
            }

            if config.backdropPreset == .customGradient {
                HStack(spacing: AppTheme.Spacing.md) {
                    ColorPicker(
                        "Start Color",
                        selection: Binding(
                            get: { config.customStartColor.swiftUIColor },
                            set: { config.customStartColor = CodableRGBAColor(swiftUIColor: $0) }
                        ),
                        supportsOpacity: false
                    )
                    ColorPicker(
                        "End Color",
                        selection: Binding(
                            get: { config.customEndColor.swiftUIColor },
                            set: { config.customEndColor = CodableRGBAColor(swiftUIColor: $0) }
                        ),
                        supportsOpacity: false
                    )
                }
                .font(AppTheme.Typography.caption)
            }

            AppDivider()

            VStack(alignment: .leading, spacing: AppTheme.Spacing.xs) {
                Text("Aspect Ratio")
                    .font(AppTheme.Typography.caption)
                    .foregroundStyle(.secondary)
                SettingsPopUpPicker(
                    selection: $config.aspectPreset,
                    options: ScreenshotAspectPreset.allCases.map {
                        SettingsPopUpOption(value: $0, title: $0.localizedTitle)
                    },
                    width: AppTheme.Layout.settingsPickerWidth,
                    accessibilityLabel: "Aspect Ratio"
                )
            }

            AppDivider()

            sliderRow(
                title: "Padding",
                valueText: "\(Int(config.paddingPercent.rounded()))%",
                value: $config.paddingPercent,
                range: 2...30,
                step: 1
            )

            sliderRow(
                title: "Corner Radius",
                valueText: "\(Int(config.cornerRadius.rounded())) px",
                value: $config.cornerRadius,
                range: 0...32,
                step: 1
            )

            sliderRow(
                title: "Drop Shadow",
                valueText: "\(Int((config.shadowIntensity * 100).rounded()))%",
                value: $config.shadowIntensity,
                range: 0...1,
                step: 0.05
            )

            if config.shadowIntensity > 0.001 {
                sliderRow(
                    title: "Shadow Blur",
                    valueText: "\(Int(config.shadowBlurRadius.rounded())) px",
                    value: $config.shadowBlurRadius,
                    range: 0...64,
                    step: 2
                )
            }

            sliderRow(
                title: "Gradient Angle",
                valueText: "\(Int(config.gradientAngleDegrees.rounded()))°",
                value: $config.gradientAngleDegrees,
                range: 0...360,
                step: 15
            )

            AppDivider()

            Toggle("Window Bezel", isOn: $config.showWindowBezel)
                .font(AppTheme.Typography.subheadline)
        }
    }

    private func sliderRow(
        title: LocalizedStringKey,
        valueText: String,
        value: Binding<Double>,
        range: ClosedRange<Double>,
        step: Double
    ) -> some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.xxs) {
            HStack {
                Text(title)
                    .font(AppTheme.Typography.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Text(valueText)
                    .font(AppTheme.Typography.monoCaption)
                    .foregroundStyle(.secondary)
            }
            Slider(value: value, in: range, step: step)
        }
    }

    // MARK: - Source Loading & Live Preview

    private func loadInitialSourceIfNeeded() {
        guard sourceCGImage == nil else { return }
        if let initialCGImage {
            setLoadedSourceImage(initialCGImage, url: initialURL)
        } else if let initialURL {
            loadSource(from: initialURL)
        }
    }

    private func setLoadedSourceImage(_ cgImage: CGImage, url: URL?) {
        currentSourceURL = url
        sourceCGImage = cgImage
        previewSourceCGImage = ScreenshotFramingService.downsampledPreviewImage(from: cgImage, maxPixelDimension: 1400)
        sourceGeneration &+= 1
        feedbackBanner = nil
    }

    private func loadSource(from url: URL) {
        decodeTask?.cancel()
        isLoadingSource = true
        feedbackBanner = nil
        currentSourceURL = url

        decodeTask = Task { @MainActor in
            do {
                let decoded = try await Task.detached(priority: .userInitiated) {
                    try Task.checkCancellation()
                    let full = try ScreenshotFramingService.decodeSourceCGImage(from: url)
                    let preview = ScreenshotFramingService.downsampledPreviewImage(from: full, maxPixelDimension: 1400)
                    return (full, preview)
                }.value
                guard !Task.isCancelled else { return }
                sourceCGImage = decoded.0
                previewSourceCGImage = decoded.1
                sourceGeneration &+= 1
                isLoadingSource = false
            } catch is CancellationError {
                isLoadingSource = false
            } catch {
                isLoadingSource = false
                feedbackBanner = (error.localizedDescription, true)
            }
        }
    }

    @MainActor
    private func renderDebouncedPreview() async {
        guard let previewSrc = previewSourceCGImage else {
            previewNSImage = nil
            isRenderingPreview = false
            return
        }

        let targetGen = sourceGeneration
        let activeConfig = config
        isRenderingPreview = true

        do {
            try await Task.sleep(for: .milliseconds(80))
            try Task.checkCancellation()

            let framed = try await Task.detached(priority: .userInitiated) {
                try Task.checkCancellation()
                return try ScreenshotFramingService.renderFramedCGImage(from: previewSrc, config: activeConfig)
            }.value

            guard !Task.isCancelled, targetGen == sourceGeneration else { return }
            previewNSImage = NSImage(
                cgImage: framed,
                size: NSSize(width: framed.width, height: framed.height)
            )
            isRenderingPreview = false
        } catch is CancellationError {
            isRenderingPreview = false
        } catch {
            guard targetGen == sourceGeneration else { return }
            isRenderingPreview = false
            feedbackBanner = (error.localizedDescription, true)
        }
    }

    // MARK: - Actions

    private func pickSourceImage() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        panel.allowedContentTypes = [.image]
        if panel.runModal() == .OK, let url = panel.url {
            loadSource(from: url)
        }
    }

    private func loadFromClipboard() {
        guard let clipboardImage = ScreenshotFramingService.loadClipboardCGImage() else {
            feedbackBanner = (String(localized: "No image was found on the clipboard."), true)
            return
        }
        setLoadedSourceImage(clipboardImage, url: nil)
    }

    private func copyFramedImageToClipboard() {
        guard let sourceCGImage else { return }
        let activeConfig = config
        exportTask?.cancel()
        isExporting = true
        feedbackBanner = nil

        exportTask = Task { @MainActor in
            do {
                let framed = try await Task.detached(priority: .userInitiated) {
                    try Task.checkCancellation()
                    return try ScreenshotFramingService.renderFramedCGImage(from: sourceCGImage, config: activeConfig)
                }.value
                try Task.checkCancellation()
                try ScreenshotFramingService.copyCGImageToPasteboard(framed)
                isExporting = false
                feedbackBanner = (String(localized: "Framed screenshot copied to clipboard."), false)
            } catch is CancellationError {
                isExporting = false
            } catch {
                isExporting = false
                feedbackBanner = (error.localizedDescription, true)
            }
        }
    }

    private func saveFramedPNG() {
        guard let sourceCGImage else { return }
        let activeConfig = config
        let sourceURL = currentSourceURL

        let panel = NSSavePanel()
        panel.allowedContentTypes = [.png]
        let suggestedBase = sourceURL.map { FileFormat.baseNameByStrippingExtension(from: $0) } ?? "Screenshot"
        panel.nameFieldStringValue = "\(suggestedBase)-Framed.png"
        panel.title = String(localized: "Save Framed Screenshot PNG")

        guard panel.runModal() == .OK, let destURL = panel.url else { return }

        exportTask?.cancel()
        isExporting = true
        feedbackBanner = nil

        exportTask = Task { @MainActor in
            do {
                let savedURL = try await Task.detached(priority: .userInitiated) {
                    try Task.checkCancellation()
                    let framed = try ScreenshotFramingService.renderFramedCGImage(from: sourceCGImage, config: activeConfig)
                    try Task.checkCancellation()
                    let safePolicy: ExistingFileHandling = {
                        if let src = sourceURL,
                           src.standardizedFileURL.resolvingSymlinksInPath().path == destURL.standardizedFileURL.resolvingSymlinksInPath().path {
                            return .createUnique
                        }
                        return .overwrite
                    }()
                    return try ScreenshotFramingService.writeFramedPNG(
                        framed,
                        to: destURL,
                        sourceURL: sourceURL,
                        existingFileHandling: safePolicy
                    )
                }.value
                guard !Task.isCancelled else { return }
                isExporting = false
                feedbackBanner = (String(localized: "Saved framed PNG to \(savedURL.lastPathComponent)."), false)
            } catch is CancellationError {
                isExporting = false
            } catch {
                isExporting = false
                feedbackBanner = (error.localizedDescription, true)
            }
        }
    }

    private func handleDroppedProviders(_ providers: [NSItemProvider]) -> Bool {
        guard let first = providers.first else { return false }
        Task { @MainActor in
            if let item = try? await first.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) {
                if let url = item as? URL {
                    loadSource(from: url)
                } else if let data = item as? Data, let url = URL(dataRepresentation: data, relativeTo: nil) {
                    loadSource(from: url)
                }
            }
        }
        return true
    }
}
