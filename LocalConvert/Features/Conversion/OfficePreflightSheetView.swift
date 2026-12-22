import SwiftUI

struct OfficePreflightSheetView: View {
    let sourceURL: URL
    let targetFormat: FileFormat?

    @Environment(\.dismiss) private var dismiss

    @State private var report: OfficePreflightReport?
    @State private var isAnalyzing = true
    @State private var errorMessage: String?
    @State private var isDryRendering = false
    @State private var dryRenderError: String?
    @State private var dryRenderTask: Task<Void, Never>?

    var body: some View {
        VStack(spacing: 0) {
            headerBar
            AppDivider()

            ScrollView {
                VStack(alignment: .leading, spacing: AppTheme.Spacing.md) {
                    if isAnalyzing {
                        HStack(spacing: AppTheme.Spacing.sm) {
                            ProgressView()
                                .controlSize(.small)
                            Text("Inspecting fonts and document metadata…")
                                .font(AppTheme.Typography.rowSubtitle)
                                .foregroundStyle(.secondary)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.vertical, AppTheme.Spacing.lg)
                    } else if let errorMessage {
                        AppInfoBanner(
                            style: .error,
                            message: errorMessage,
                            icon: "exclamationmark.triangle"
                        )
                    } else if let report {
                        pageCountCard(report)
                        if let density = report.pdfAverageCharsPerPage {
                            pdfDensityCard(averageChars: density, looksScanned: report.pdfLooksScanned == true)
                        }
                        fontSummarySection(report)
                        if !report.advisories.isEmpty {
                            advisoriesSection(report.advisories)
                        }
                    }

                    if let dryRenderError {
                        AppInfoBanner(
                            style: .warning,
                            message: dryRenderError,
                            icon: "exclamationmark.triangle"
                        )
                    }
                }
                .padding(AppTheme.Spacing.lg)
            }

            AppDivider()
            footerBar
        }
        .frame(minWidth: 540, idealWidth: 640, minHeight: 420, idealHeight: 500)
        .task(id: sourceURL) {
            await runStaticInspection()
        }
        .onDisappear {
            dryRenderTask?.cancel()
            dryRenderTask = nil
        }
    }

    private var headerBar: some View {
        HStack(spacing: AppTheme.Spacing.sm) {
            Image(systemName: "doc.text.magnifyingglass")
                .font(.title3)
                .foregroundStyle(AppTheme.Colors.accent)
            VStack(alignment: .leading, spacing: 2) {
                Text("Office Pre-Flight Check")
                    .font(AppTheme.Typography.sectionHeader)
                Text(sourceURL.lastPathComponent)
                    .font(AppTheme.Typography.rowSubtitle)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Spacer(minLength: AppTheme.Spacing.sm)
            Button("Close") {
                dryRenderTask?.cancel()
                dismiss()
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .keyboardShortcut(.cancelAction)
        }
        .padding(.horizontal, AppTheme.Spacing.lg)
        .padding(.vertical, AppTheme.Spacing.md)
    }

    private func pageCountCard(_ report: OfficePreflightReport) -> some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.xs) {
            HStack {
                Label("Page Count", systemImage: "doc.on.doc")
                    .font(AppTheme.Typography.rowTitle)
                Spacer()
                AppStatusBadge(
                    text: report.pageCountHint.isVerifiedMeasurement
                        ? String(localized: "Measured")
                        : String(localized: "Static Hint"),
                    tint: report.pageCountHint.isVerifiedMeasurement
                        ? AppTheme.Colors.success
                        : AppTheme.Colors.warning
                )
            }

            Text(report.pageCountHint.displaySummary)
                .font(AppTheme.Typography.rowSubtitle)
                .foregroundStyle(.primary)

            if let dry = report.dryRenderResult {
                HStack(spacing: AppTheme.Spacing.sm) {
                    if let delta = dry.pageCountDelta {
                        let deltaText = delta == 0
                            ? String(localized: "Matches static metadata hint")
                            : String(localized: "Differs from static hint by \(delta > 0 ? "+" : "")\(delta) page(s)")
                        Text(deltaText)
                            .font(AppTheme.Typography.monoCaption)
                            .foregroundStyle(delta == 0 ? AppTheme.Colors.success : AppTheme.Colors.warning)
                    }
                    Text(String(format: "%.1fs", dry.elapsedSeconds))
                        .font(AppTheme.Typography.monoCaption)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .padding(AppTheme.Spacing.md)
        .background(AppTheme.Colors.subtleSurface)
        .clipShape(RoundedRectangle(cornerRadius: AppTheme.Radius.md))
    }

    private func pdfDensityCard(averageChars: Double, looksScanned: Bool) -> some View {
        HStack(spacing: AppTheme.Spacing.sm) {
            Image(systemName: looksScanned ? "doc.viewfinder" : "text.alignleft")
                .foregroundStyle(looksScanned ? AppTheme.Colors.warning : AppTheme.Colors.success)
            VStack(alignment: .leading, spacing: 2) {
                Text(looksScanned ? String(localized: "Scanned PDF Detected") : String(localized: "Selectable Text PDF"))
                    .font(AppTheme.Typography.rowTitle)
                Text(String(localized: "Average \(Int(averageChars.rounded())) selectable characters per sampled page."))
                    .font(AppTheme.Typography.rowSubtitle)
                    .foregroundStyle(.secondary)
            }
            Spacer()
        }
        .padding(AppTheme.Spacing.md)
        .background(AppTheme.Colors.subtleSurface)
        .clipShape(RoundedRectangle(cornerRadius: AppTheme.Radius.md))
    }

    private func fontSummarySection(_ report: OfficePreflightReport) -> some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.sm) {
            HStack {
                Text("Font Availability")
                    .font(AppTheme.Typography.rowTitle)
                Spacer()
                Text("\(report.fontFindings.count)")
                    .font(AppTheme.Typography.monoCaption)
                    .foregroundStyle(.secondary)
            }

            VStack(spacing: 0) {
                ForEach(Array(report.fontFindings.enumerated()), id: \.element.id) { index, finding in
                    if index > 0 {
                        AppDivider()
                    }
                    HStack(alignment: .top, spacing: AppTheme.Spacing.sm) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(verbatim: finding.familyName)
                                .font(AppTheme.Typography.rowTitle)
                                .lineLimit(1)
                            Text(finding.note)
                                .font(AppTheme.Typography.rowSubtitle)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        Spacer(minLength: AppTheme.Spacing.sm)
                        AppStatusBadge(
                            text: finding.status.displayLabel,
                            tint: badgeTint(for: finding.status)
                        )
                    }
                    .padding(.vertical, AppTheme.Spacing.xs + 2)
                    .padding(.horizontal, AppTheme.Spacing.sm)
                }
            }
            .background(AppTheme.Colors.subtleSurface)
            .clipShape(RoundedRectangle(cornerRadius: AppTheme.Radius.md))
        }
    }

    private func advisoriesSection(_ advisories: [String]) -> some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.xs) {
            Text("Advisories")
                .font(AppTheme.Typography.rowTitle)
            ForEach(Array(advisories.enumerated()), id: \.offset) { _, message in
                HStack(alignment: .top, spacing: AppTheme.Spacing.xs) {
                    Image(systemName: "info.circle")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .padding(.top, 2)
                    Text(message)
                        .font(AppTheme.Typography.rowSubtitle)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    private var footerBar: some View {
        HStack(spacing: AppTheme.Spacing.sm) {
            if isDryRendering {
                ProgressView()
                    .controlSize(.small)
                Text("Running isolated dry-render check…")
                    .font(AppTheme.Typography.rowSubtitle)
                    .foregroundStyle(.secondary)
                Spacer()
                Button("Cancel Dry-Render") {
                    dryRenderTask?.cancel()
                    isDryRendering = false
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            } else {
                Text("Static analysis never launches LibreOffice.")
                    .font(AppTheme.Typography.rowSubtitle)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Spacer()
                Button {
                    triggerDryRender()
                } label: {
                    Label("Run Dry-Render Layout Check", systemImage: "play.rectangle")
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .disabled(isAnalyzing || report == nil)
                .accessibilityIdentifier("officePreflight.runDryRender")
            }
        }
        .padding(.horizontal, AppTheme.Spacing.lg)
        .padding(.vertical, AppTheme.Spacing.md)
    }

    private func badgeTint(for status: OfficeFontAvailabilityStatus) -> Color {
        switch status {
        case .embedded, .installed:
            return AppTheme.Colors.success
        case .metricSubstituted:
            return AppTheme.Colors.warning
        case .missing:
            return AppTheme.Colors.error
        case .unknownOrUnverifiable:
            return .secondary
        }
    }

    private func runStaticInspection() async {
        isAnalyzing = true
        errorMessage = nil
        do {
            let result = try await OfficePreflightAnalyzer.analyze(
                url: sourceURL,
                targetFormat: targetFormat
            )
            await MainActor.run {
                report = result
                isAnalyzing = false
            }
        } catch is CancellationError {
            await MainActor.run {
                isAnalyzing = false
            }
        } catch {
            await MainActor.run {
                errorMessage = error.localizedDescription
                isAnalyzing = false
            }
        }
    }

    private func triggerDryRender() {
        guard let currentReport = report else { return }
        dryRenderError = nil
        isDryRendering = true
        dryRenderTask?.cancel()

        dryRenderTask = Task {
            do {
                let result = try await OfficePreflightAnalyzer.runDryRenderLayoutCheck(
                    url: sourceURL,
                    staticHint: currentReport.pageCountHint
                )
                await MainActor.run {
                    report = currentReport.withDryRenderResult(result)
                    isDryRendering = false
                }
            } catch is CancellationError {
                await MainActor.run {
                    isDryRendering = false
                }
            } catch {
                await MainActor.run {
                    dryRenderError = error.localizedDescription
                    isDryRendering = false
                }
            }
        }
    }
}
