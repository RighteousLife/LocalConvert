import SwiftUI

struct WorkflowBundleImportPreviewSheet: View {
    let preview: WorkflowBundleImportPreview
    let onCancel: () -> Void
    let onConfirmImport: (WorkflowBundleEnvelope) throws -> Void

    @State private var importErrorMessage: String?

    var body: some View {
        VStack(spacing: 0) {
            headerBar
            AppDivider()

            ScrollView {
                VStack(alignment: .leading, spacing: AppTheme.Spacing.md) {
                    summaryCard

                    if !preview.detectedRedactionNotices.isEmpty {
                        AppInfoBanner(
                            style: .info,
                            message: String(localized: "\(preview.detectedRedactionNotices.count) sensitive or machine-local field(s) were stripped for portability."),
                            icon: "shield.lefthalf.filled"
                        )
                    }

                    if preview.envelope.isWatchFolderTemplateOnly {
                        AppInfoBanner(
                            style: .warning,
                            message: String(localized: "This bundle only contains Watch Folder templates. Watch Folder rules require selecting a local folder on this Mac and cannot be auto-applied during import."),
                            icon: "folder.badge.questionmark"
                        )
                    } else if !preview.envelope.watchFolderTemplates.isEmpty {
                        AppInfoBanner(
                            style: .info,
                            message: String(localized: "Watch Folder templates are shown for preview only and require local folder rebinding before activation."),
                            icon: "folder.badge.gearshape"
                        )
                    }

                    if !preview.skippedItems.isEmpty {
                        skippedItemsSection
                    }

                    diffSection

                    if let importErrorMessage {
                        AppInfoBanner(
                            style: .error,
                            message: importErrorMessage,
                            icon: "exclamationmark.triangle"
                        )
                    }
                }
                .padding(AppTheme.Spacing.lg)
            }

            AppDivider()
            footerBar
        }
        .frame(minWidth: 560, idealWidth: 660, minHeight: 420, idealHeight: 500)
        .appWorkspaceSurface()
    }

    private var headerBar: some View {
        HStack(spacing: AppTheme.Spacing.sm) {
            Image(systemName: "shippingbox")
                .font(.title3)
                .foregroundStyle(AppTheme.Colors.accent)
            VStack(alignment: .leading, spacing: 2) {
                Text("Import Workflow Bundle Preview")
                    .font(AppTheme.Typography.sectionHeader)
                Text(preview.sourceURL?.lastPathComponent ?? String(localized: "Workflow Bundle (.lcworkflow)"))
                    .font(AppTheme.Typography.rowSubtitle)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Spacer(minLength: AppTheme.Spacing.sm)
            Button("Cancel") {
                onCancel()
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .keyboardShortcut(.cancelAction)
        }
        .padding(.horizontal, AppTheme.Spacing.lg)
        .padding(.vertical, AppTheme.Spacing.md)
    }

    private var summaryCard: some View {
        HStack(spacing: AppTheme.Spacing.lg) {
            metricItem(title: String(localized: "Schema"), value: "v\(preview.envelope.schemaVersion)")
            metricItem(title: String(localized: "New"), value: "\(preview.diffReport.addedCount)")
            metricItem(title: String(localized: "Modified"), value: "\(preview.diffReport.modifiedCount)")
            metricItem(title: String(localized: "Unchanged"), value: "\(preview.diffReport.unchangedCount)")
            Spacer()
        }
        .padding(AppTheme.Spacing.md)
        .background(AppTheme.Colors.subtleSurface)
        .clipShape(RoundedRectangle(cornerRadius: AppTheme.Radius.md))
    }

    private func metricItem(title: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(AppTheme.Typography.caption)
                .foregroundStyle(.secondary)
            Text(verbatim: value)
                .font(AppTheme.Typography.sectionHeader.monospacedDigit())
        }
    }

    private var skippedItemsSection: some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.xs) {
            Text("Skipped Malformed Entries")
                .font(AppTheme.Typography.rowTitle)
            VStack(spacing: 0) {
                ForEach(Array(preview.skippedItems.enumerated()), id: \.element.id) { idx, skipped in
                    if idx > 0 { AppDivider() }
                    HStack(alignment: .top, spacing: AppTheme.Spacing.sm) {
                        AppStatusBadge(text: skipped.section.displayLabel, tint: AppTheme.Colors.warning)
                        Text(skipped.reason)
                            .font(AppTheme.Typography.rowSubtitle)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer()
                    }
                    .padding(AppTheme.Spacing.sm)
                }
            }
            .background(AppTheme.Colors.subtleSurface)
            .clipShape(RoundedRectangle(cornerRadius: AppTheme.Radius.md))
        }
    }

    private var diffSection: some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.xs) {
            Text("Semantic Diff")
                .font(AppTheme.Typography.rowTitle)
            if preview.diffReport.items.isEmpty {
                Text("No importable items found in this bundle.")
                    .font(AppTheme.Typography.rowSubtitle)
                    .foregroundStyle(.secondary)
            } else {
                VStack(spacing: 0) {
                    ForEach(Array(preview.diffReport.items.enumerated()), id: \.element.id) { idx, item in
                        if idx > 0 { AppDivider() }
                        HStack(alignment: .top, spacing: AppTheme.Spacing.sm) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(verbatim: item.name)
                                    .font(AppTheme.Typography.rowTitle)
                                HStack(spacing: AppTheme.Spacing.xs) {
                                    Text(item.entityKind.displayLabel)
                                        .font(AppTheme.Typography.caption)
                                        .foregroundStyle(.secondary)
                                    if item.entityKind == .watchFolderTemplate {
                                        AppStatusBadge(
                                            text: String(localized: "Template Preview Only (Requires Local Folder Rebinding)"),
                                            tint: AppTheme.Colors.warning
                                        )
                                    }
                                }
                                if !item.changedFields.isEmpty {
                                    Text(verbatim: item.changedFields.joined(separator: ", "))
                                        .font(AppTheme.Typography.monoCaption)
                                        .foregroundStyle(.secondary)
                                }
                            }
                            Spacer()
                            AppStatusBadge(
                                text: item.changeKind.displayLabel,
                                tint: badgeTint(for: item.changeKind)
                            )
                        }
                        .padding(AppTheme.Spacing.sm)
                    }
                }
                .background(AppTheme.Colors.subtleSurface)
                .clipShape(RoundedRectangle(cornerRadius: AppTheme.Radius.md))
            }
        }
    }

    private var footerBar: some View {
        HStack(spacing: AppTheme.Spacing.sm) {
            Text("No local data changes until you confirm.")
                .font(AppTheme.Typography.rowSubtitle)
                .foregroundStyle(.secondary)
            Spacer()
            Button("Cancel") {
                onCancel()
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            Button("Import Workflow Bundle") {
                do {
                    try onConfirmImport(preview.envelope)
                } catch {
                    importErrorMessage = error.localizedDescription
                }
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.small)
            .disabled(preview.envelope.applyableItemCount == 0)
            .accessibilityIdentifier("workflowBundle.confirmImportButton")
        }
        .padding(.horizontal, AppTheme.Spacing.lg)
        .padding(.vertical, AppTheme.Spacing.md)
    }

    private func badgeTint(for kind: WorkflowBundleDiffChangeKind) -> Color {
        switch kind {
        case .added: return AppTheme.Colors.success
        case .modified: return AppTheme.Colors.warning
        case .unchanged: return .secondary
        }
    }
}
