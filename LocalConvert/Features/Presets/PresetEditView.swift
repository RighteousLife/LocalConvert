import SwiftUI
import AppKit

struct PresetEditView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.locale) private var locale
    @ObservedObject var presetManager = PresetManager.shared
    
    let originalPreset: SavedPreset?
    
    @State private var name: String = ""
    @State private var presetDescription: String = ""
    @State private var targetFormat: FileFormat = .webp
    @State private var constraintMode: ConstraintMode = .category
    @State private var selectedCategoryConstraint: FormatCategory = .image
    @State private var selectedSourceFormat: FileFormat = .png
    
    @State private var imageQuality: Double = 0.85
    @State private var webpLossless: Bool = false
    @State private var pdfDPI: Double = 150.0
    @State private var mediaQuality: QualityPreset = .high
    @State private var preserveMetadata: Bool = true
    
    @State private var destinationMode: DestinationMode = .defaultLocation
    @State private var customDirectoryPath: String = ""
    
    @State private var namingMode: NamingMode = .standard
    @State private var namingText: String = ""
    
    @State private var errorMessage: String?
    
    enum ConstraintMode: String, CaseIterable, Identifiable {
        case any = "Any Convertible Format"
        case category = "Limit to Category"
        case specific = "Specific Source Format"
        var id: String { rawValue }
    }
    
    enum DestinationMode: String, CaseIterable, Identifiable {
        case defaultLocation = "Default Output Folder"
        case sameAsInput = "Same Folder as Source File"
        case customDirectory = "Custom Folder..."
        var id: String { rawValue }
    }
    
    enum NamingMode: String, CaseIterable, Identifiable {
        case standard = "Standard (filename.ext)"
        case addSuffix = "Add Suffix (e.g. _converted)"
        case addPrefix = "Add Prefix (e.g. converted_)"
        var id: String { rawValue }
    }
    
    init(preset: SavedPreset? = nil) {
        self.originalPreset = preset
        _name = State(initialValue: preset?.name ?? "")
        _presetDescription = State(initialValue: preset?.description ?? "")
        _targetFormat = State(initialValue: preset?.targetFormat ?? .webp)
        
        if let source = preset?.sourceConstraint {
            _constraintMode = State(initialValue: .specific)
            _selectedSourceFormat = State(initialValue: source)
        } else if let cat = preset?.sourceCategoryConstraint {
            _constraintMode = State(initialValue: .category)
            _selectedCategoryConstraint = State(initialValue: cat)
        } else {
            _constraintMode = State(initialValue: .any)
        }
        
        _imageQuality = State(initialValue: preset?.options.imageQuality ?? 0.85)
        _webpLossless = State(initialValue: preset?.options.webpLossless ?? false)
        _pdfDPI = State(initialValue: preset?.options.pdfDPI ?? 150.0)
        _mediaQuality = State(initialValue: preset?.options.mediaQuality ?? .high)
        _preserveMetadata = State(initialValue: preset?.options.preserveMetadata ?? true)
        
        if let dest = preset?.outputDestinationPolicy {
            switch dest {
            case .defaultLocation:
                _destinationMode = State(initialValue: .defaultLocation)
            case .sameAsInput:
                _destinationMode = State(initialValue: .sameAsInput)
            case .customDirectory(let path):
                _destinationMode = State(initialValue: .customDirectory)
                _customDirectoryPath = State(initialValue: path)
            }
        }
        
        if let naming = preset?.outputNamingPolicy {
            switch naming {
            case .standard:
                _namingMode = State(initialValue: .standard)
            case .addSuffix(let suffix):
                _namingMode = State(initialValue: .addSuffix)
                _namingText = State(initialValue: suffix)
            case .addPrefix(let prefix):
                _namingMode = State(initialValue: .addPrefix)
                _namingText = State(initialValue: prefix)
            }
        }
    }
    
    var body: some View {
        VStack(spacing: 0) {
            // Header
            HStack {
                Text(originalPreset == nil ? "Create Preset" : "Edit Preset")
                    .font(AppTheme.Typography.sectionHeader)
                Spacer()
                Button("Cancel") {
                    dismiss()
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .keyboardShortcut(.cancelAction)
            }
            .padding(.horizontal, AppTheme.Spacing.lg)
            .padding(.vertical, AppTheme.Spacing.headerBarVerticalPadding)
            
            AppDivider()

            ScrollView {
                VStack(alignment: .leading, spacing: 6) {
                    presetSheetSection(title: "General") {
                        VStack(alignment: .leading, spacing: 0) {
                            HStack(spacing: AppTheme.Spacing.sm) {
                                Text("Preset Name")
                                    .font(AppTheme.Typography.rowTitle)
                                    .frame(width: 92, alignment: .leading)
                                TextField("e.g. Web-Optimized WebP", text: $name)
                                    .textFieldStyle(.roundedBorder)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                            .frame(minHeight: 26)

                            SettingsRowDivider()

                            HStack(alignment: .firstTextBaseline, spacing: AppTheme.Spacing.sm) {
                                Text("Description")
                                    .font(AppTheme.Typography.rowTitle)
                                    .frame(width: 92, alignment: .leading)
                                TextField("Optional description", text: $presetDescription, axis: .vertical)
                                    .textFieldStyle(.roundedBorder)
                                    .lineLimit(1...2)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                            .frame(minHeight: 26)
                        }
                    }

                    presetSheetSection(title: "Target Format") {
                        SettingsLabeledRow("Convert To:") {
                            SettingsPopUpPicker(
                                selection: $targetFormat,
                                options: validTargetFormats.map { format in
                                    SettingsPopUpOption(
                                        value: format,
                                        title: "\(format.displayName) (\(format.fileExtension.uppercased()))"
                                    )
                                },
                                width: 220,
                                accessibilityLabel: AppLocalization.string("Convert To:", locale: locale)
                            )
                            .frame(width: 220)
                        }
                    }

                    presetSheetSection(title: "Source Compatibility") {
                        VStack(alignment: .leading, spacing: 0) {
                            SettingsLabeledRow("Input Files:") {
                                SettingsPopUpPicker(
                                    selection: $constraintMode,
                                    options: ConstraintMode.allCases.map { mode in
                                        SettingsPopUpOption(
                                            value: mode,
                                            title: AppLocalization.string(mode.rawValue, locale: locale)
                                        )
                                    },
                                    width: 220,
                                    accessibilityLabel: AppLocalization.string("Input Files:", locale: locale)
                                )
                                .frame(width: 220)
                            }

                            if constraintMode == .category {
                                SettingsRowDivider()
                                SettingsLabeledRow("Category:") {
                                    SettingsPopUpPicker(
                                        selection: $selectedCategoryConstraint,
                                        options: FormatCategory.allCases.map { category in
                                            SettingsPopUpOption(value: category, title: category.displayName)
                                        },
                                        width: 220,
                                        accessibilityLabel: AppLocalization.string("Category:", locale: locale)
                                    )
                                    .frame(width: 220)
                                }
                            } else if constraintMode == .specific {
                                SettingsRowDivider()
                                SettingsLabeledRow("Source Format:") {
                                    SettingsPopUpPicker(
                                        selection: $selectedSourceFormat,
                                        options: validSourceFormats.map { format in
                                            SettingsPopUpOption(
                                                value: format,
                                                title: "\(format.displayName) (\(format.fileExtension.uppercased()))"
                                            )
                                        },
                                        width: 220,
                                        accessibilityLabel: AppLocalization.string("Source Format:", locale: locale)
                                    )
                                    .frame(width: 220)
                                }
                            }
                        }
                    }

                    presetSheetSection(title: "Conversion Options") {
                        VStack(alignment: .leading, spacing: 0) {
                            SettingsToggleRow("Preserve Metadata", isOn: $preserveMetadata)

                            if targetFormat.category == .image || targetFormat == .pdf {
                                SettingsRowDivider()
                                HStack(spacing: AppTheme.Spacing.sm) {
                                    Text("Quality:")
                                        .font(AppTheme.Typography.rowTitle)
                                    Slider(value: $imageQuality, in: 0.1...1.0, step: 0.05)
                                    Text("\(Int(imageQuality * 100))%")
                                        .font(AppTheme.Typography.monoCaption)
                                        .foregroundStyle(.secondary)
                                        .frame(width: 36, alignment: .trailing)
                                }
                                .frame(minHeight: 28)
                            }

                            if targetFormat == .webp {
                                SettingsRowDivider()
                                SettingsToggleRow("WebP Lossless", isOn: $webpLossless)
                            }

                            if targetFormat == .pdf
                                || (constraintMode == .category && selectedCategoryConstraint == .document)
                                || (constraintMode == .specific && selectedSourceFormat == .pdf) {
                                SettingsRowDivider()
                                SettingsLabeledRow("PDF DPI:") {
                                    let bundle = AppLocalization.bundle(for: locale)
                                    SettingsPopUpPicker(
                                        selection: $pdfDPI,
                                        options: [
                                            SettingsPopUpOption(value: 72.0, title: String(localized: "72 DPI (Screen)", bundle: bundle, locale: locale)),
                                            SettingsPopUpOption(value: 150.0, title: String(localized: "150 DPI (Standard)", bundle: bundle, locale: locale)),
                                            SettingsPopUpOption(value: 300.0, title: String(localized: "300 DPI (High / Print)", bundle: bundle, locale: locale))
                                        ],
                                        width: 220,
                                        accessibilityLabel: AppLocalization.string("PDF DPI:", locale: locale)
                                    )
                                    .frame(width: 220)
                                }
                            }

                            if targetFormat.category == .video || targetFormat.category == .audio {
                                SettingsRowDivider()
                                SettingsLabeledRow("Media Quality:") {
                                    SettingsPopUpPicker(
                                        selection: $mediaQuality,
                                        options: QualityPreset.allCases.map { q in
                                            SettingsPopUpOption(
                                                value: q,
                                                title: AppLocalization.string(q.rawValue, locale: locale)
                                            )
                                        },
                                        width: 220,
                                        accessibilityLabel: AppLocalization.string("Media Quality:", locale: locale)
                                    )
                                    .frame(width: 220)
                                }
                            }
                        }
                    }

                    presetSheetSection(title: "Output Destination") {
                        VStack(alignment: .leading, spacing: 0) {
                            SettingsLabeledRow("Save To:") {
                                SettingsPopUpPicker(
                                    selection: $destinationMode,
                                    options: DestinationMode.allCases.map { mode in
                                        SettingsPopUpOption(
                                            value: mode,
                                            title: AppLocalization.string(mode.rawValue, locale: locale)
                                        )
                                    },
                                    width: 220,
                                    accessibilityLabel: AppLocalization.string("Save To:", locale: locale)
                                )
                                .frame(width: 220)
                            }

                            if destinationMode == .customDirectory {
                                SettingsRowDivider()
                                HStack(spacing: AppTheme.Spacing.sm) {
                                    TextField("Path:", text: $customDirectoryPath)
                                        .textFieldStyle(.roundedBorder)
                                    Button("Browse...") {
                                        chooseCustomDirectory()
                                    }
                                    .buttonStyle(.bordered)
                                    .controlSize(.small)
                                    .fixedSize(horizontal: true, vertical: false)
                                }
                            }
                        }
                    }

                    presetSheetSection(title: "Output Naming") {
                        VStack(alignment: .leading, spacing: 0) {
                            SettingsLabeledRow("Filename:") {
                                SettingsPopUpPicker(
                                    selection: $namingMode,
                                    options: NamingMode.allCases.map { mode in
                                        SettingsPopUpOption(
                                            value: mode,
                                            title: AppLocalization.string(mode.rawValue, locale: locale)
                                        )
                                    },
                                    width: 220,
                                    accessibilityLabel: AppLocalization.string("Filename:", locale: locale)
                                )
                                .frame(width: 220)
                            }

                            if namingMode == .addSuffix {
                                SettingsRowDivider()
                                TextField("Suffix:", text: $namingText, prompt: Text("_converted"))
                                    .textFieldStyle(.roundedBorder)
                            } else if namingMode == .addPrefix {
                                SettingsRowDivider()
                                TextField("Prefix:", text: $namingText, prompt: Text("converted_"))
                                    .textFieldStyle(.roundedBorder)
                            }
                        }
                    }

                    if let error = errorMessage {
                        AppInfoBanner(style: .error, message: error)
                    }
                }
                .padding(.horizontal, AppTheme.Spacing.lg)
                .padding(.vertical, 10)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .appWorkspaceSurface()
            
            AppDivider()
            
            // Footer Actions
            HStack {
                Spacer()
                Button("Save Preset") {
                    savePreset()
                }
                .buttonStyle(.borderedProminent)
                .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                .keyboardShortcut(.defaultAction)
            }
            .padding(.horizontal, AppTheme.Spacing.lg)
            .padding(.vertical, 10)
            .background(AppTheme.Colors.subtleSurface)
        }
        .frame(minWidth: 460, idealWidth: 500, maxWidth: 600, minHeight: 420, idealHeight: 490, maxHeight: 540)
        .appWorkspaceSurface()
    }

    @ViewBuilder
    private func presetSheetSection<Content: View>(
        title: LocalizedStringKey,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(AppTheme.Typography.settingsSectionHeader)
                .foregroundStyle(.primary)
                .lineLimit(1)
                .truncationMode(.tail)
                .padding(.leading, AppTheme.Spacing.xs)

            VStack(alignment: .leading, spacing: 0) {
                content()
            }
            .environment(\.controlSize, .regular)
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(AppTheme.Colors.cardBackground)
            .clipShape(RoundedRectangle(cornerRadius: AppTheme.Radius.cardCornerRadius))
            .overlay(
                RoundedRectangle(cornerRadius: AppTheme.Radius.cardCornerRadius)
                    .strokeBorder(AppTheme.Colors.cardBorder, lineWidth: 1)
            )
        }
    }
    
    // MARK: - Filtered Formats
    
    private var validTargetFormats: [FileFormat] {
        let registry = ConversionRegistry.shared
        return FileFormat.allCases.filter { target in
            FileFormat.allCases.contains { source in
                registry.canConvert(from: source, to: target)
            }
        }.sorted { $0.displayName < $1.displayName }
    }
    
    private var validSourceFormats: [FileFormat] {
        let registry = ConversionRegistry.shared
        return FileFormat.allCases.filter { source in
            registry.canConvert(from: source, to: targetFormat)
        }.sorted { $0.displayName < $1.displayName }
    }
    
    // MARK: - Actions
    
    private func chooseCustomDirectory() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.message = "Select Output Folder for Preset"
        
        if panel.runModal() == .OK, let url = panel.url {
            customDirectoryPath = url.path
        }
    }
    
    private func savePreset() {
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty else {
            errorMessage = "Preset name cannot be empty."
            return
        }
        
        let sourceConstraint: FileFormat? = (constraintMode == .specific) ? selectedSourceFormat : nil
        let categoryConstraint: FormatCategory? = (constraintMode == .category) ? selectedCategoryConstraint : nil
        
        let destinationPolicy: OutputDestinationPolicy
        switch destinationMode {
        case .defaultLocation:
            destinationPolicy = .defaultLocation
        case .sameAsInput:
            destinationPolicy = .sameAsInput
        case .customDirectory:
            destinationPolicy = .customDirectory(path: customDirectoryPath)
        }
        
        let namingPolicy: OutputNamingPolicy
        switch namingMode {
        case .standard:
            namingPolicy = .standard
        case .addSuffix:
            namingPolicy = .addSuffix(suffix: namingText.isEmpty ? "_converted" : namingText)
        case .addPrefix:
            namingPolicy = .addPrefix(prefix: namingText.isEmpty ? "converted_" : namingText)
        }
        
        var options = originalPreset?.options ?? ConversionOptions()
        options.preserveMetadata = preserveMetadata
        if targetFormat.category == .image || targetFormat == .pdf {
            options.imageQuality = imageQuality
        }
        if targetFormat == .webp {
            options.webpLossless = webpLossless
        }
        if targetFormat == .pdf || (constraintMode == .category && selectedCategoryConstraint == .document) || (constraintMode == .specific && selectedSourceFormat == .pdf) {
            options.pdfDPI = pdfDPI
        }
        if targetFormat.category == .video || targetFormat.category == .audio {
            options.mediaQuality = mediaQuality
        }
        
        let preset = SavedPreset(
            id: originalPreset?.id ?? UUID(),
            name: trimmedName,
            description: presetDescription.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : presetDescription.trimmingCharacters(in: .whitespacesAndNewlines),
            createdAt: originalPreset?.createdAt ?? Date(),
            modifiedAt: Date(),
            targetFormat: targetFormat,
            sourceConstraint: sourceConstraint,
            sourceCategoryConstraint: categoryConstraint,
            options: options,
            outputDestinationPolicy: destinationPolicy,
            outputNamingPolicy: namingPolicy,
            isBuiltIn: false
        )
        
        let validation = presetManager.validator.isPresetValid(preset)
        guard validation.isValid else {
            errorMessage = validation.reason ?? "Invalid preset configuration."
            return
        }
        
        presetManager.save(preset: preset)
        dismiss()
    }
}
