import SwiftUI

/// Stutter-free Settings section configuring Office-to-PDF engine routing,
/// spreadsheet PDF export width fitting, and automatic OCR for scanned PDF reverse conversions.
struct OfficeConversionSettingsSection: View {
    @AppStorage("settings.officePDFEnginePreference", store: AppStoragePaths.userDefaults)
    private var officePDFEnginePreferenceRaw: String = OfficePDFEnginePreference.enhancedLibreOffice.rawValue

    @AppStorage("settings.officeFitSpreadsheetsToPageWidth", store: AppStoragePaths.userDefaults)
    private var fitSpreadsheetsToPageWidth: Bool = true

    @AppStorage("settings.pdfAutoOCRForReverseConversion", store: AppStoragePaths.userDefaults)
    private var autoOCRForReverseConversion: Bool = true

    @State private var installedAppsStatus: NativeOfficeAppsStatus? = nil

    private var enginePreferenceBinding: Binding<OfficePDFEnginePreference> {
        Binding(
            get: {
                OfficePDFEnginePreference(rawValue: officePDFEnginePreferenceRaw) ?? .enhancedLibreOffice
            },
            set: { newValue in
                officePDFEnginePreferenceRaw = newValue.rawValue
            }
        )
    }

    var body: some View {
        Section("Office & Document Conversion") {
            VStack(alignment: .leading, spacing: AppTheme.Spacing.xxs) {
                Picker("Office to PDF Engine", selection: enginePreferenceBinding) {
                    ForEach(OfficePDFEnginePreference.allCases) { preference in
                        Text(preference.localizedTitle)
                            .tag(preference)
                    }
                }
                .accessibilityLabel("Office to PDF Engine")
                .accessibilityIdentifier("settings.office.engine")

                Text(enginePreferenceBinding.wrappedValue.localizedDescription)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            detectedNativeAppsRow

            Toggle(
                "Fit spreadsheet columns to page width on PDF export",
                isOn: $fitSpreadsheetsToPageWidth
            )
            .accessibilityLabel("Fit spreadsheet columns to page width on PDF export")
            .accessibilityIdentifier("settings.office.fitSpreadsheetsToWidth")

            Toggle(
                "Automatically run Vision OCR when converting scanned PDFs",
                isOn: $autoOCRForReverseConversion
            )
            .accessibilityLabel("Automatically run Vision OCR when converting scanned PDFs")
            .accessibilityIdentifier("settings.pdf.autoOCRReverseConversion")
        }
        .task {
            let detected = await Task.detached(priority: .utility) {
                OfficePDFEngineRouter.detectInstalledApps()
            }.value
            installedAppsStatus = detected
        }
    }

    @ViewBuilder
    private var detectedNativeAppsRow: some View {
        let statusSummary = nativeAppsSummary(for: installedAppsStatus)

        HStack(alignment: .center, spacing: AppTheme.Spacing.sm) {
            Text(statusSummary.caption)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            Spacer(minLength: AppTheme.Spacing.sm)

            AppStatusBadge(
                text: statusSummary.badgeTitle,
                tint: statusSummary.badgeTint
            )
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("settings.office.detectedAppsStatus")
    }

    private func nativeAppsSummary(
        for status: NativeOfficeAppsStatus?
    ) -> (caption: String, badgeTitle: String, badgeTint: Color) {
        guard let status else {
            return (
                caption: String(localized: "Checking installed Microsoft Office and iWork apps…"),
                badgeTitle: String(localized: "Checking…"),
                badgeTint: .secondary
            )
        }

        var detectedNames: [String] = []
        if status.hasWord { detectedNames.append("Word") }
        if status.hasExcel { detectedNames.append("Excel") }
        if status.hasPowerPoint { detectedNames.append("PowerPoint") }
        if status.hasPages { detectedNames.append("Pages") }
        if status.hasNumbers { detectedNames.append("Numbers") }
        if status.hasKeynote { detectedNames.append("Keynote") }

        guard !detectedNames.isEmpty else {
            return (
                caption: String(localized: "Using built-in Enhanced LibreOffice engine"),
                badgeTitle: String(localized: "Built-in Engine"),
                badgeTint: .secondary
            )
        }

        let appList = detectedNames.joined(separator: ", ")
        let currentPreference = enginePreferenceBinding.wrappedValue
        let selectedSuiteReady: Bool = switch currentPreference {
        case .enhancedLibreOffice:
            false
        case .appleIWorkIfInstalled:
            status.hasAnyIWork
        case .microsoftOfficeIfInstalled:
            status.hasAnyMicrosoftOffice
        }

        if currentPreference == .enhancedLibreOffice {
            return (
                caption: String(localized: "Detected native apps: \(appList). Currently using built-in Enhanced LibreOffice engine."),
                badgeTitle: String(localized: "Built-in Engine"),
                badgeTint: .secondary
            )
        } else if selectedSuiteReady {
            return (
                caption: String(localized: "Detected native apps: \(appList)"),
                badgeTitle: String(localized: "Native Apps Ready"),
                badgeTint: AppTheme.Colors.success
            )
        } else {
            return (
                caption: String(localized: "Detected native apps: \(appList). Selected suite not found; using built-in Enhanced LibreOffice engine."),
                badgeTitle: String(localized: "LibreOffice Fallback"),
                badgeTint: AppTheme.Colors.warning
            )
        }
    }
}
