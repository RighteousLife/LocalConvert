import SwiftUI

// MARK: - Apple Vision Background Removal & Subject Extraction Section

struct ImageBackgroundRemovalSectionView: View {
    @Binding var config: ImageToolboxConfig
    @Binding var outputFormat: FileFormat
    let isGeneratingPreview: Bool
    let onGeneratePreview: () -> Void
    let onExportCopy: () -> Void

    @State private var usesSegmentedModePicker: Bool = true

    private var targetSupportsAlpha: Bool {
        FormatCapabilityRegistry.shared.capability(for: outputFormat).supportsTransparency
    }

    var body: some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.lg) {
            AppCard(title: "On-Device Foreground Subject Segmentation (Apple Vision)", icon: "person.crop.rectangle") {
                VStack(alignment: .leading, spacing: AppTheme.Spacing.md) {
                    Toggle("Enable Automatic Background Removal", isOn: $config.backgroundRemoval.enabled)
                        .accessibilityIdentifier("imageToolbox.bgRemoval.enable")

                    VStack(alignment: .leading, spacing: AppTheme.Spacing.xs) {
                        Text("Background Mode")
                            .font(AppTheme.Typography.caption)
                            .foregroundStyle(.secondary)

                        if usesSegmentedModePicker {
                            AppSegmentedBar(
                                "Background Mode",
                                selection: $config.backgroundRemoval.fillMode,
                                accessibilityIdentifier: "imageToolbox.bgRemoval.mode"
                            ) {
                                ForEach(ImageBackgroundFillMode.allCases) { mode in
                                    Text(LocalizedStringKey(mode.rawValue))
                                        .lineLimit(1)
                                        .tag(mode)
                                }
                            }
                        } else {
                            Picker("Background Mode", selection: $config.backgroundRemoval.fillMode) {
                                ForEach(ImageBackgroundFillMode.allCases) { mode in
                                    Text(LocalizedStringKey(mode.rawValue))
                                        .lineLimit(1)
                                        .tag(mode)
                                }
                            }
                            .labelsHidden()
                            .pickerStyle(.menu)
                            .accessibilityIdentifier("imageToolbox.bgRemoval.mode")
                        }
                    }

                    if config.backgroundRemoval.fillMode == .solidColor {
                        HStack(spacing: AppTheme.Spacing.sm) {
                            Text("Replacement Color:")
                                .fixedSize()
                            ColorPicker("Fill Color", selection: Binding(
                                get: { config.backgroundRemoval.solidColor.swiftUIColor },
                                set: { config.backgroundRemoval.solidColor = CodableRGBAColor(swiftUIColor: $0) }
                            ))
                            .labelsHidden()
                            Spacer(minLength: 0)
                        }
                    } else if config.backgroundRemoval.fillMode == .blurredBackground {
                        sliderRow(
                            title: String(localized: "Background Blur"),
                            valueText: "\(Int(config.backgroundRemoval.blurRadius.rounded())) px",
                            value: $config.backgroundRemoval.blurRadius,
                            range: 2.0...40.0,
                            step: 1.0,
                            axId: "imageToolbox.bgRemoval.blurRadius"
                        )
                    }

                    AppDivider()

                    sliderRow(
                        title: String(localized: "Edge Feathering"),
                        valueText: "\(String(format: "%.1f", config.backgroundRemoval.edgeRefinement)) px",
                        value: $config.backgroundRemoval.edgeRefinement,
                        range: 0.0...4.0,
                        step: 0.5,
                        axId: "imageToolbox.bgRemoval.feather"
                    )

                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: AppTheme.Spacing.md) {
                            Toggle("Crop to Subject Bounds", isOn: $config.backgroundRemoval.cropToSubjectBounds)
                                .accessibilityIdentifier("imageToolbox.bgRemoval.cropBounds")
                            if config.backgroundRemoval.cropToSubjectBounds {
                                Spacer(minLength: AppTheme.Spacing.sm)
                                cropPaddingControl
                            }
                        }
                        VStack(alignment: .leading, spacing: AppTheme.Spacing.xs) {
                            Toggle("Crop to Subject Bounds", isOn: $config.backgroundRemoval.cropToSubjectBounds)
                                .accessibilityIdentifier("imageToolbox.bgRemoval.cropBounds")
                            if config.backgroundRemoval.cropToSubjectBounds {
                                cropPaddingControl
                            }
                        }
                    }

                    if config.backgroundRemoval.fillMode == .transparent && !targetSupportsAlpha {
                        AppInfoBanner(
                            style: .warning,
                            message: String(localized: "\(outputFormat.shortExtensionLabel) does not support alpha transparency. Switch Output to PNG, WebP, or JPEG XL (.jxl) to keep a transparent background."),
                            actionTitle: String(localized: "Switch Output to PNG"),
                            onAction: {
                                outputFormat = .png
                            }
                        )
                    }

                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: AppTheme.Spacing.sm) {
                            runCutoutButton
                            saveCopyButton
                            Spacer(minLength: 0)
                        }
                        VStack(alignment: .leading, spacing: AppTheme.Spacing.xs) {
                            runCutoutButton
                            saveCopyButton
                        }
                    }
                }
                .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
                .onGeometryChange(for: Bool.self) { $0.size.width >= 430 } action: { isWide in
                    if usesSegmentedModePicker != isWide {
                        usesSegmentedModePicker = isWide
                    }
                }
            }
        }
    }

    private var cropPaddingControl: some View {
        HStack(spacing: AppTheme.Spacing.xs) {
            Text("Padding:")
                .font(AppTheme.Typography.caption)
                .foregroundStyle(.secondary)
                .fixedSize()
            Stepper(value: $config.backgroundRemoval.cropPaddingPixels, in: 0...120, step: 4) {
                Text("\(config.backgroundRemoval.cropPaddingPixels) px")
                    .font(AppTheme.Typography.monoCaption)
                    .monospacedDigit()
            }
            .fixedSize()
        }
    }

    private func sliderRow(
        title: String,
        valueText: String,
        value: Binding<Double>,
        range: ClosedRange<Double>,
        step: Double,
        axId: String
    ) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: AppTheme.Spacing.sm) {
                Text(title)
                    .font(AppTheme.Typography.caption)
                    .frame(width: 130, alignment: .leading)
                Slider(value: value, in: range, step: step)
                    .frame(minWidth: 120)
                    .accessibilityIdentifier(axId)
                Text(valueText)
                    .font(AppTheme.Typography.monoCaption)
                    .foregroundStyle(.secondary)
                    .frame(width: 54, alignment: .trailing)
            }
            VStack(alignment: .leading, spacing: AppTheme.Spacing.xs) {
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
                    .accessibilityIdentifier(axId)
            }
        }
    }

    private var runCutoutButton: some View {
        Button {
            config.backgroundRemoval.enabled = true
            onGeneratePreview()
        } label: {
            if isGeneratingPreview {
                ProgressView().controlSize(.small)
            } else {
                Label("Run Vision Cutout", systemImage: "person.crop.rectangle")
            }
        }
        .buttonStyle(.borderedProminent)
        .controlSize(.small)
        .fixedSize(horizontal: true, vertical: false)
        .disabled(isGeneratingPreview)
        .accessibilityIdentifier("imageToolbox.bgRemoval.run")
    }

    private var saveCopyButton: some View {
        Button {
            config.backgroundRemoval.enabled = true
            onExportCopy()
        } label: {
            Label("Save Cutout Copy...", systemImage: "square.and.arrow.up")
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
        .fixedSize(horizontal: true, vertical: false)
        .accessibilityIdentifier("imageToolbox.bgRemoval.export")
        .help("Save cutout to a separate file without modifying the original image")
    }
}
