import SwiftUI

struct PDFArchivalView: View {
    let selectedFiles: [DroppedFile]
    @Binding var password: String
    let onConvertPDFA: (PDFAProfile) -> Void

    @State private var selectedProfile: PDFAProfile = .pdfa2b
    @State private var validationReport: PDFAValidationReport? = nil
    @State private var validationError: String? = nil
    @State private var isValidating: Bool = false

    static func profilePickerLabel(for profile: PDFAProfile) -> String {
        profile.isGenerationSupported
            ? profile.rawValue
            : String(localized: "\(profile.rawValue) (Unsupported for Generation)")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.md) {
            AppCard(title: "Archival Conformance Profile", icon: "archivebox") {
                VStack(alignment: .leading, spacing: AppTheme.Spacing.sm) {
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: AppTheme.Spacing.md) {
                            Text("Target Profile")
                                .font(AppTheme.Typography.body)
                                .frame(width: 110, alignment: .leading)
                            targetProfilePicker
                                .frame(width: 280, alignment: .leading)
                            Spacer(minLength: 0)
                        }

                        VStack(alignment: .leading, spacing: AppTheme.Spacing.xxs) {
                            Text("Target Profile")
                                .font(AppTheme.Typography.caption)
                                .foregroundStyle(.secondary)
                            targetProfilePicker
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }

                    Text("Standard: \(selectedProfile.isoStandard)")
                        .font(AppTheme.Typography.caption)
                        .foregroundStyle(.secondary)

                    if let note = selectedProfile.limitationNote {
                        AppInfoBanner(
                            style: selectedProfile.isGenerationSupported ? .info : .warning,
                            message: note
                        )
                    }
                }
            }

            AppCard(title: "PDF/A Compliance Validator", icon: "checkmark.shield") {
                VStack(alignment: .leading, spacing: AppTheme.Spacing.sm) {
                    HStack {
                        Button {
                            validateSelectedFile()
                        } label: {
                            Label {
                                Text(
                                    isValidating
                                        ? LocalizedStringKey("Validating...")
                                        : LocalizedStringKey("Validate Current PDF Against \(selectedProfile.rawValue)")
                                )
                            } icon: {
                                Image(systemName: "checkmark.shield")
                            }
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .disabled(selectedFiles.count != 1 || isValidating)

                        Spacer()
                    }

                    if let validationError {
                        AppInfoBanner(style: .error, message: validationError)
                    } else if let report = validationReport {
                        HStack(spacing: AppTheme.Spacing.xs) {
                            Image(systemName: report.isCompliant ? "checkmark.circle.fill" : "xmark.octagon.fill")
                                .foregroundStyle(report.isCompliant ? AppTheme.Colors.success : AppTheme.Colors.error)
                            Text(
                                report.isCompliant
                                    ? LocalizedStringKey("Passed checks for \(report.profile.rawValue)")
                                    : LocalizedStringKey("Failed \(report.failedRequirements.count) requirement(s) for \(report.profile.rawValue)")
                            )
                                .font(AppTheme.Typography.sectionHeader)
                            Spacer()
                            AppStatusBadge(
                                text: report.isCompliant ? "COMPLIANT" : "NON-COMPLIANT",
                                tint: report.isCompliant ? AppTheme.Colors.success : AppTheme.Colors.error
                            )
                        }

                        ForEach(report.checks) { check in
                            HStack(alignment: .top, spacing: AppTheme.Spacing.xs) {
                                Image(systemName: check.passed ? "checkmark" : "xmark")
                                    .foregroundStyle(check.passed ? AppTheme.Colors.success : AppTheme.Colors.error)
                                    .font(AppTheme.Typography.caption)
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(check.requirement)
                                        .font(AppTheme.Typography.caption)
                                        .fontWeight(.medium)
                                    Text(check.detail)
                                        .font(AppTheme.Typography.rowSubtitle)
                                        .foregroundStyle(.secondary)
                                    if let obj = check.objectPath, !obj.isEmpty {
                                        Text("Object: \(obj)")
                                            .font(AppTheme.Typography.rowSubtitle)
                                            .foregroundStyle(.tertiary)
                                    }
                                }
                            }
                        }

                        AppInfoBanner(style: .info, message: report.validationScopeNote)

                        ForEach(report.warnings, id: \.self) { warn in
                            AppInfoBanner(style: .warning, message: warn)
                        }
                    }
                }
            }

            ViewThatFits(in: .horizontal) {
                HStack(spacing: AppTheme.Spacing.md) {
                    Text("Uses bundled LibreOffice archival PDF export (embedded fonts, ICC OutputIntents, XMP pdfaid) followed by structural validation.")
                        .font(AppTheme.Typography.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    convertPDFAButton
                }

                VStack(alignment: .leading, spacing: AppTheme.Spacing.sm) {
                    Text("Uses bundled LibreOffice archival PDF export (embedded fonts, ICC OutputIntents, XMP pdfaid) followed by structural validation.")
                        .font(AppTheme.Typography.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    HStack {
                        Spacer(minLength: 0)
                        convertPDFAButton
                    }
                }
            }
        }
    }

    private var targetProfilePicker: some View {
        Picker("Target Profile", selection: $selectedProfile) {
            ForEach(PDFAProfile.allCases) { profile in
                Text(Self.profilePickerLabel(for: profile))
                    .tag(profile)
            }
        }
        .labelsHidden()
    }

    private var convertPDFAButton: some View {
        Button {
            onConvertPDFA(selectedProfile)
        } label: {
            Label("Convert to \(selectedProfile.rawValue)", systemImage: "archivebox.fill")
        }
        .buttonStyle(.borderedProminent)
        .controlSize(.large)
        .fixedSize(horizontal: true, vertical: false)
        .disabled(selectedFiles.isEmpty || !selectedProfile.isGenerationSupported)
    }

    private func validateSelectedFile() {
        guard let file = selectedFiles.first else { return }
        isValidating = true
        validationError = nil
        let profile = selectedProfile
        let pwd = password.isEmpty ? nil : password
        Task.detached {
            do {
                let res = try PDFDocumentInspector.validatePDFA(url: file.url, expectedProfile: profile, password: pwd)
                await MainActor.run {
                    validationReport = res
                    isValidating = false
                }
            } catch {
                await MainActor.run {
                    validationError = error.localizedDescription
                    isValidating = false
                }
            }
        }
    }
}
