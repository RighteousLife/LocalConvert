import SwiftUI

// MARK: - Jobs Filter

enum JobsFilter: String, CaseIterable, Identifiable {
    case all = "All"
    case active = "Active"
    case completed = "Completed"
    case failed = "Failed"
    
    var id: String { rawValue }
}

// MARK: - Jobs Summary Header View

struct JobsSummaryHeaderView: View {
    @EnvironmentObject var appState: AppState
    @Binding var filter: JobsFilter
    
    private var manager: ConversionManager {
        appState.conversionManager
    }
    
    private var runningCount: Int { manager.runningJobs.count }
    private var queuedCount: Int { manager.queuedJobs.count }
    private var completedCount: Int { manager.completedJobs.count }
    private var failedCount: Int { manager.failedJobs.count }
    private var totalActiveCount: Int { runningCount + queuedCount }
    private var hasActiveJobs: Bool { totalActiveCount > 0 }
    private var hasCompletedJobs: Bool { completedCount + failedCount + manager.cancelledJobs.count > 0 }
    
    @State private var showingClearCompletedAlert = false
    @State private var showingClearFailedAlert = false
    @State private var isExportingDiagnostics = false
    @State private var diagnosticsExportError: String? = nil
    @State private var showingDiagnosticsExportError = false
    
    var body: some View {
        VStack(spacing: 0) {
            AppWorkspaceHeader(
                maxContentWidth: AppTheme.Layout.readableWorkspaceMaxWidth,
                showsDivider: true
            ) {
                HStack(alignment: .center, spacing: AppTheme.Spacing.md) {
                    filterPicker
                    Spacer(minLength: AppTheme.Spacing.sm)
                    if hasActiveJobs || hasCompletedJobs {
                        ViewThatFits(in: .horizontal) {
                            headerActionButtons
                            compactHeaderActionsMenu
                        }
                    }
                }
            }

            // Status Metrics & Scope Clarification
            ViewThatFits(in: .horizontal) {
                HStack(spacing: AppTheme.Spacing.lg) {
                    statusMetricsRow
                    Spacer(minLength: AppTheme.Spacing.md)
                    historyScopeNoteAndLink
                }

                VStack(alignment: .leading, spacing: AppTheme.Spacing.xs) {
                    statusMetricsRow
                    historyScopeNoteAndLink
                }
            }
            .frame(maxWidth: AppTheme.Layout.readableWorkspaceMaxWidth, alignment: .leading)
            .padding(.horizontal, AppTheme.Spacing.lg)
            .padding(.vertical, AppTheme.Spacing.sm)
            .frame(maxWidth: .infinity, alignment: .center)
            .background(AppTheme.Colors.subtleSurface)
        }
        .alert("Clear Completed Jobs", isPresented: $showingClearCompletedAlert) {
            Button("Cancel", role: .cancel) { }
            Button("Clear Completed", role: .destructive) {
                appState.conversionManager.clearCompletedJobs()
            }
        } message: {
            Text("Remove \(completedCount) completed jobs from the list?")
        }
        .alert("Clear Failed Jobs", isPresented: $showingClearFailedAlert) {
            Button("Cancel", role: .cancel) { }
            Button("Clear Failed", role: .destructive) {
                appState.conversionManager.clearFailedJobs()
            }
        } message: {
            Text("Remove \(failedCount) failed jobs from the list?")
        }
        .alert("Diagnostic Export Failed", isPresented: $showingDiagnosticsExportError) {
            Button("OK", role: .cancel) { }
        } message: {
            Text(diagnosticsExportError ?? String(localized: "Failed to export redacted queue diagnostics."))
        }
    }

    private var statusMetricsRow: some View {
        HStack(spacing: AppTheme.Spacing.lg) {
            summaryItem(
                title: "Active",
                count: totalActiveCount,
                color: totalActiveCount > 0 ? AppTheme.Colors.accent : .secondary
            )

            Text("·")
                .foregroundStyle(.tertiary)
                .font(AppTheme.Typography.rowSubtitle)

            summaryItem(
                title: "Completed",
                count: completedCount,
                color: completedCount > 0 ? AppTheme.Colors.success : .secondary
            )

            Text("·")
                .foregroundStyle(.tertiary)
                .font(AppTheme.Typography.rowSubtitle)

            summaryItem(
                title: "Failed",
                count: failedCount,
                color: failedCount > 0 ? AppTheme.Colors.error : .secondary
            )

            JobsPowerStatusPills(queue: appState.conversionQueue)
        }
    }

    private var historyScopeNoteAndLink: some View {
        HStack(spacing: AppTheme.Spacing.sm) {
            Text("Live execution queue and recent session jobs. Persistent records live in Conversion History.")
                .font(AppTheme.Typography.rowSubtitle)
                .foregroundStyle(.secondary)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("jobs.surfaceDescription")

            Spacer(minLength: AppTheme.Spacing.xs)

            ViewThatFits(in: .horizontal) {
                HStack(spacing: AppTheme.Spacing.xs) {
                    exportDiagnosticsButton(compact: false)
                    historyLinkButton
                }
                HStack(spacing: AppTheme.Spacing.xs) {
                    exportDiagnosticsButton(compact: true)
                    historyLinkButton
                }
            }
        }
    }

    private var historyLinkButton: some View {
        Button {
            appState.openConversionHistory()
        } label: {
            Label("Conversion History", systemImage: "clock")
                .lineLimit(1)
        }
        .controlSize(.small)
        .buttonStyle(.bordered)
        .fixedSize(horizontal: true, vertical: false)
        .help("Open persistent Conversion History archive")
        .accessibilityLabel("Open Conversion History")
        .accessibilityIdentifier("jobs.openHistory")
    }

    private func exportDiagnosticsButton(compact: Bool) -> some View {
        Button {
            exportRedactedQueueDiagnostics()
        } label: {
            if isExportingDiagnostics {
                ProgressView()
                    .controlSize(.mini)
            } else {
                Label(
                    compact ? LocalizedStringKey("Diagnostics…") : LocalizedStringKey("Export Redacted Queue Diagnostics…"),
                    systemImage: "lock.doc"
                )
                .lineLimit(1)
            }
        }
        .controlSize(.small)
        .buttonStyle(.bordered)
        .disabled(isExportingDiagnostics)
        .fixedSize(horizontal: true, vertical: false)
        .help("Export Redacted Queue Diagnostics…")
        .accessibilityLabel("Export Redacted Queue Diagnostics…")
        .accessibilityIdentifier("jobs.exportDiagnostics")
    }

    private func exportRedactedQueueDiagnostics() {
        guard let destinationURL = DiagnosticBundleExportCoordinator.promptDestinationURL() else {
            return
        }
        isExportingDiagnostics = true
        Task {
            do {
                let result = try await DiagnosticBundleExportCoordinator.exportQueueBundle(
                    to: destinationURL,
                    appState: appState
                )
                await MainActor.run {
                    isExportingDiagnostics = false
                    NSWorkspace.shared.activateFileViewerSelecting([result.outputURL])
                }
            } catch {
                await MainActor.run {
                    isExportingDiagnostics = false
                    diagnosticsExportError = error.localizedDescription
                    showingDiagnosticsExportError = true
                }
            }
        }
    }

    private var filterPicker: some View {
        AppSegmentedBar(
            "Filter",
            selection: $filter,
            controlSize: .regular,
            accessibilityLabel: String(localized: "Filter conversion jobs")
        ) {
            ForEach(JobsFilter.allCases) { item in
                Text(LocalizedStringKey(item.rawValue))
                    .lineLimit(1)
                    .tag(item)
            }
        }
        .fixedSize()
    }

    @ViewBuilder
    private var compactHeaderActionsMenu: some View {
        HStack(spacing: AppTheme.Spacing.xs) {
            retryFailedButton
            Menu {
                if completedCount > 0, let firstOutput = manager.completedJobs.compactMap({ manager.result(for: $0.id)?.outputURL }).first {
                    Button {
                        NSWorkspace.shared.activateFileViewerSelecting([firstOutput.deletingLastPathComponent()])
                    } label: {
                        Label("Open Output Folder", systemImage: "folder")
                    }
                }
                if hasActiveJobs {
                    Button(role: .destructive) {
                        appState.cancelConversion()
                    } label: {
                        Label("Cancel All", systemImage: "xmark.circle")
                    }
                }
                if completedCount > 0 {
                    Button {
                        if completedCount > 1 {
                            showingClearCompletedAlert = true
                        } else {
                            appState.conversionManager.clearCompletedJobs()
                        }
                    } label: {
                        Label("Clear Completed", systemImage: "checkmark.circle")
                    }
                }
                if failedCount > 0 {
                    Button(role: .destructive) {
                        if failedCount > 1 {
                            showingClearFailedAlert = true
                        } else {
                            appState.conversionManager.clearFailedJobs()
                        }
                    } label: {
                        Label("Clear Failed", systemImage: "trash")
                    }
                }
            } label: {
                Label("Actions", systemImage: "ellipsis.circle")
            }
            .controlSize(.small)
            .fixedSize(horizontal: true, vertical: false)
        }
    }

    @ViewBuilder
    private var headerActionButtons: some View {
        HStack(spacing: AppTheme.Spacing.sm) {
            openOutputFolderButton
            cancelAllButton
            clearCompletedButton
            retryFailedButton
            clearFailedButton
        }
        .fixedSize(horizontal: true, vertical: false)
    }

    @ViewBuilder
    private var openOutputFolderButton: some View {
        if completedCount > 0, let firstOutput = manager.completedJobs.compactMap({ manager.result(for: $0.id)?.outputURL }).first {
            Button {
                NSWorkspace.shared.activateFileViewerSelecting([firstOutput.deletingLastPathComponent()])
            } label: {
                Label("Open Output Folder", systemImage: "folder")
            }
            .controlSize(.small)
            .buttonStyle(.bordered)
            .fixedSize(horizontal: true, vertical: false)
            .help("Open directory containing completed files")
            .accessibilityLabel("Open output folder")
        }
    }

    @ViewBuilder
    private var cancelAllButton: some View {
        if hasActiveJobs {
            Button(role: .destructive) {
                appState.cancelConversion()
            } label: {
                Label("Cancel All", systemImage: "xmark.circle")
            }
            .controlSize(.small)
            .buttonStyle(.bordered)
            .fixedSize(horizontal: true, vertical: false)
            .help("Cancel all active conversions")
            .accessibilityLabel("Cancel all active conversions")
        }
    }

    @ViewBuilder
    private var clearCompletedButton: some View {
        if completedCount > 0 {
            Button {
                if completedCount > 1 {
                    showingClearCompletedAlert = true
                } else {
                    appState.conversionManager.clearCompletedJobs()
                }
            } label: {
                Label("Clear Completed", systemImage: "checkmark.circle")
            }
            .controlSize(.small)
            .buttonStyle(.bordered)
            .fixedSize(horizontal: true, vertical: false)
            .help("Clear completed jobs from list")
            .accessibilityLabel("Clear completed jobs")
        }
    }

    @ViewBuilder
    private var retryFailedButton: some View {
        if failedCount > 0 {
            let eligibleCount = manager.retryableFailedJobsCount
            Button {
                appState.conversionManager.retryFailedJobs(using: appState.conversionQueue)
            } label: {
                Label("Retry Failed", systemImage: "arrow.clockwise")
            }
            .controlSize(.small)
            .buttonStyle(.borderedProminent)
            .disabled(eligibleCount == 0)
            .fixedSize(horizontal: true, vertical: false)
            .help(eligibleCount > 0 ? String(localized: "Re-enqueue retryable failed jobs") : String(localized: "No failed jobs are currently eligible for retry"))
            .accessibilityLabel("Retry failed jobs")
            .accessibilityIdentifier("jobs.retryFailed")
        }
    }

    @ViewBuilder
    private var clearFailedButton: some View {
        if failedCount > 0 {
            Button {
                if failedCount > 1 {
                    showingClearFailedAlert = true
                } else {
                    appState.conversionManager.clearFailedJobs()
                }
            } label: {
                Label("Clear Failed", systemImage: "xmark.circle")
            }
            .controlSize(.small)
            .buttonStyle(.bordered)
            .fixedSize(horizontal: true, vertical: false)
            .help("Clear failed and cancelled jobs from list")
            .accessibilityLabel("Clear failed jobs")
        }
    }
    
    private func summaryItem(title: LocalizedStringKey, count: Int, color: Color) -> some View {
        HStack(spacing: AppTheme.Spacing.xs) {
            Text(title)
                .font(AppTheme.Typography.rowTitle)
                .foregroundStyle(.secondary)
            
            Text("\(count)")
                .font(AppTheme.Typography.sectionHeader.monospacedDigit())
                .foregroundStyle(color)
        }
    }
}

private struct JobsPowerStatusPills: View {
    @ObservedObject var queue: ConversionQueue
    @FilteredAppStorage("settings.batchCompletionAction", store: AppStoragePaths.userDefaults)
    private var batchCompletionActionRaw: String = BatchCompletionAction.none.rawValue

    private var batchAction: BatchCompletionAction {
        BatchCompletionAction(rawValue: batchCompletionActionRaw) ?? .none
    }

    var body: some View {
        HStack(spacing: AppTheme.Spacing.xs) {
            if queue.isEnergyThrottled {
                let workersText = queue.effectiveWorkerLimit == 1
                    ? String(localized: "Energy Saver · 1 worker")
                    : String(localized: "Energy Saver · \(queue.effectiveWorkerLimit) workers")
                AppStatusBadge(text: workersText, tint: AppTheme.Colors.warning)
                    .help("Battery or Low Power Mode active: capping concurrency and running on efficiency QoS")
                    .accessibilityIdentifier("jobs.powerStatusPill")
            }

            if batchAction != .none {
                let shortTitle = String(localized: String.LocalizationValue(batchAction.shortPillTitle))
                AppStatusBadge(text: shortTitle, tint: AppTheme.Colors.accent)
                    .help(String(localized: "On batch completion: \(String(localized: String.LocalizationValue(batchAction.rawValue)))"))
                    .accessibilityIdentifier("jobs.completionActionPill")
            }
        }
    }
}
