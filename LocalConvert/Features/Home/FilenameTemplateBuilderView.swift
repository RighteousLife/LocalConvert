import SwiftUI

struct FilenameTemplateBuilderView: View {
    @FilteredAppStorage(OutputManager.filenameTemplateKey, store: AppStoragePaths.userDefaults)
    private var storedTemplate: String = OutputManager.defaultFilenameTemplate

    private let externalTemplateBinding: Binding<String>?

    init(template: Binding<String>? = nil) {
        self.externalTemplateBinding = template
    }

    private var templateBinding: Binding<String> {
        if let externalTemplateBinding {
            return externalTemplateBinding
        }
        return $storedTemplate
    }

    private var currentTemplate: String {
        templateBinding.wrappedValue
    }

    private var livePreviewFilename: String {
        OutputManager.previewFilename(for: currentTemplate)
    }

    private var isCustomTemplate: Bool {
        currentTemplate.trimmingCharacters(in: .whitespacesAndNewlines) != OutputManager.defaultFilenameTemplate
    }

    var body: some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.sm) {
            HStack(alignment: .center, spacing: AppTheme.Spacing.sm) {
                Text("Template Pattern")
                    .font(AppTheme.Typography.rowTitle)
                    .lineLimit(1)

                Spacer(minLength: AppTheme.Spacing.xs)

                if isCustomTemplate {
                    Button("Reset") {
                        templateBinding.wrappedValue = OutputManager.defaultFilenameTemplate
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .fixedSize(horizontal: true, vertical: false)
                    .accessibilityLabel("Reset filename template to default")
                    .accessibilityIdentifier("settings.filenameTemplate.resetButton")
                }
            }

            TextField(OutputManager.defaultFilenameTemplate, text: templateBinding)
                .font(AppTheme.Typography.monoCaption)
                .textFieldStyle(.roundedBorder)
                .accessibilityLabel("Output Filename Template")
                .accessibilityHint("Use tokens such as {name}, {date}, or {resolution} to customize output filenames.")
                .accessibilityIdentifier("settings.filenameTemplate.field")

            VStack(alignment: .leading, spacing: AppTheme.Spacing.xs) {
                Text("Insert Token")
                    .font(AppTheme.Typography.rowSubtitle)
                    .foregroundStyle(.secondary)

                let allTokens = FilenameTemplateToken.allCases
                let columnCount = 3
                let rowStarts = Array(stride(from: 0, to: allTokens.count, by: columnCount))

                VStack(alignment: .leading, spacing: AppTheme.Spacing.xs) {
                    ForEach(rowStarts, id: \.self) { startIndex in
                        let endIndex = min(startIndex + columnCount, allTokens.count)
                        HStack(spacing: AppTheme.Spacing.xs) {
                            ForEach(allTokens[startIndex..<endIndex]) { token in
                                FilenameTokenChipButton(
                                    label: token.chipLabel,
                                    rawValue: token.rawValue,
                                    description: token.shortDescription,
                                    accessibilityKey: token.accessibilityKey
                                ) {
                                    templateBinding.wrappedValue = OutputManager.appendingToken(
                                        token,
                                        to: currentTemplate
                                    )
                                }
                            }
                            if endIndex - startIndex < columnCount {
                                ForEach(0..<(columnCount - (endIndex - startIndex)), id: \.self) { _ in
                                    Color.clear
                                        .frame(maxWidth: .infinity, maxHeight: 1)
                                        .accessibilityHidden(true)
                                }
                            }
                        }
                    }

                    Text("Metadata Tokens")
                        .font(AppTheme.Typography.rowSubtitle)
                        .foregroundStyle(.secondary)
                        .padding(.top, AppTheme.Spacing.xxs)

                    let metaTokens = FilenameMetadataTemplateToken.allCases
                    let metaRowStarts = Array(stride(from: 0, to: metaTokens.count, by: columnCount))
                    ForEach(metaRowStarts, id: \.self) { startIndex in
                        let endIndex = min(startIndex + columnCount, metaTokens.count)
                        HStack(spacing: AppTheme.Spacing.xs) {
                            ForEach(metaTokens[startIndex..<endIndex]) { token in
                                FilenameTokenChipButton(
                                    label: token.chipLabel,
                                    rawValue: token.rawValue,
                                    description: token.shortDescription,
                                    accessibilityKey: token.accessibilityKey
                                ) {
                                    templateBinding.wrappedValue = OutputManager.appendingMetadataToken(
                                        token,
                                        to: currentTemplate
                                    )
                                }
                            }
                            if endIndex - startIndex < columnCount {
                                ForEach(0..<(columnCount - (endIndex - startIndex)), id: \.self) { _ in
                                    Color.clear
                                        .frame(maxWidth: .infinity, maxHeight: 1)
                                        .accessibilityHidden(true)
                                }
                            }
                        }
                    }
                }
            }

            VStack(alignment: .leading, spacing: AppTheme.Spacing.xs) {
                HStack(alignment: .center, spacing: AppTheme.Spacing.xs) {
                    Image(systemName: "doc.text.magnifyingglass")
                        .font(AppTheme.Typography.caption)
                        .foregroundStyle(AppTheme.Colors.accent)

                    Text("Live Preview")
                        .font(AppTheme.Typography.rowSubtitle)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)

                    Spacer(minLength: AppTheme.Spacing.xs)

                    AppStatusBadge(
                        text: "\(livePreviewFilename.utf8.count)/\(OutputManager.maxFilenameUTF8Bytes) B",
                        tint: livePreviewFilename.utf8.count >= OutputManager.maxFilenameUTF8Bytes
                            ? AppTheme.Colors.warning
                            : AppTheme.Colors.info,
                        style: .rounded
                    )
                }

                Text(livePreviewFilename)
                    .font(AppTheme.Typography.monoCaption)
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityLabel("Live filename preview: \(livePreviewFilename)")
                    .accessibilityIdentifier("settings.filenameTemplate.preview")
            }
            .padding(AppTheme.Spacing.cardInnerPadding)
            .background(AppTheme.Colors.elevatedSurface)
            .clipShape(RoundedRectangle(cornerRadius: AppTheme.Radius.cardCornerRadius))
            .overlay(
                RoundedRectangle(cornerRadius: AppTheme.Radius.cardCornerRadius)
                    .strokeBorder(AppTheme.Colors.cardBorder, lineWidth: 1)
            )

            Text("Path separators (/ and :) are sanitized automatically and filenames are clamped to 240 UTF-8 bytes.")
                .font(AppTheme.Typography.rowSubtitle)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.vertical, AppTheme.Spacing.xxs)
    }
}

private struct FilenameTokenChipButton: View {
    let label: String
    let rawValue: String
    let description: String
    let accessibilityKey: String
    let action: () -> Void

    @State private var isHovered: Bool = false

    var body: some View {
        Button(action: action) {
            Text(label)
                .font(AppTheme.Typography.monoCaption)
                .foregroundStyle(.primary)
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, AppTheme.Spacing.sm)
                .padding(.vertical, AppTheme.Spacing.xs + 1)
                .background(AppTheme.Colors.accent.opacity(isHovered ? 0.22 : 0.14))
                .clipShape(RoundedRectangle(cornerRadius: AppTheme.Radius.sm))
                .overlay(
                    RoundedRectangle(cornerRadius: AppTheme.Radius.sm)
                        .strokeBorder(AppTheme.Colors.accent.opacity(isHovered ? 0.45 : 0.25), lineWidth: 1)
                )
                .contentShape(RoundedRectangle(cornerRadius: AppTheme.Radius.sm))
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            isHovered = hovering
        }
        .help(description)
        .accessibilityLabel("Insert \(rawValue) token")
        .accessibilityHint(description)
        .accessibilityIdentifier("settings.filenameTemplate.chip.\(accessibilityKey)")
    }
}
