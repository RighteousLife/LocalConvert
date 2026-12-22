import SwiftUI

/// Stutter-free Settings section configuring Office-to-PDF engine routing,
/// spreadsheet PDF export width fitting, and automatic OCR for scanned PDF reverse conversions.
struct OfficeConversionSettingsSection: View {
    let sectionID: String?
    let isHighlighted: Bool

    @Environment(\.locale) private var locale

    @FilteredAppStorage("settings.officePDFEnginePreference", store: AppStoragePaths.userDefaults)
    private var officePDFEnginePreferenceRaw: String = OfficePDFEnginePreference.enhancedLibreOffice.rawValue

    @FilteredAppStorage("settings.officeFitSpreadsheetsToPageWidth", store: AppStoragePaths.userDefaults)
    private var fitSpreadsheetsToPageWidth: Bool = true

    @FilteredAppStorage("settings.pdfAutoOCRForReverseConversion", store: AppStoragePaths.userDefaults)
    private var autoOCRForReverseConversion: Bool = true

    @State private var installedAppsStatus: NativeOfficeAppsStatus? = nil

    init(sectionID: String? = nil, isHighlighted: Bool = false) {
        self.sectionID = sectionID
        self.isHighlighted = isHighlighted
    }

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
        SettingsSectionContainer(
            title: "Office & Document Conversion",
            sectionID: sectionID,
            isHighlighted: isHighlighted
        ) {
            SettingsLabeledRow(
                LocalizedStringKey("Office to PDF Engine"),
                subtitle: LocalizedStringKey(enginePreferenceBinding.wrappedValue.localizedDescription)
            ) {
                SettingsPopUpPicker(
                    selection: enginePreferenceBinding,
                    options: OfficePDFEnginePreference.allCases.map { preference in
                        let titleKey: String = switch preference {
                        case .enhancedLibreOffice: "Enhanced LibreOffice (Built-in)"
                        case .appleIWorkIfInstalled: "Apple iWork (Pages / Numbers / Keynote)"
                        case .microsoftOfficeIfInstalled: "Microsoft Office (Word / Excel / PowerPoint)"
                        }
                        return SettingsPopUpOption(
                            value: preference,
                            title: AppLocalization.string(titleKey, locale: locale)
                        )
                    },
                    accessibilityLabel: AppLocalization.string("Office to PDF Engine", locale: locale),
                    accessibilityIdentifier: "settings.office.engine"
                )
                .frame(width: AppTheme.Layout.settingsPickerWidth)
            }

            SettingsRowDivider()

            detectedNativeAppsRow

            SettingsRowDivider()

            SettingsToggleRow(
                "Fit spreadsheet columns to page width on PDF export",
                isOn: $fitSpreadsheetsToPageWidth,
                accessibilityIdentifier: "settings.office.fitSpreadsheetsToWidth",
                accessibilityLabel: String(localized: "Fit spreadsheet columns to page width on PDF export")
            )

            SettingsRowDivider()

            SettingsToggleRow(
                "Automatically run Vision OCR when converting scanned PDFs",
                isOn: $autoOCRForReverseConversion,
                accessibilityIdentifier: "settings.pdf.autoOCRReverseConversion",
                accessibilityLabel: String(localized: "Automatically run Vision OCR when converting scanned PDFs")
            )

            SettingsRowDivider()

            HStack(spacing: AppTheme.Spacing.xs) {
                Image(systemName: "doc.text.magnifyingglass")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Text("Select an Office file in the queue and click Pre-Flight to inspect font availability, static page-count hints, or run an isolated dry-render check.")
                    .font(AppTheme.Typography.rowSubtitle)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(minHeight: AppTheme.Layout.cardRowMinHeight)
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
                .font(AppTheme.Typography.rowSubtitle)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            Spacer(minLength: AppTheme.Spacing.sm)

            AppStatusBadge(
                text: statusSummary.badgeTitle,
                tint: statusSummary.badgeTint
            )
        }
        .frame(minHeight: AppTheme.Layout.cardRowMinHeight)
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
