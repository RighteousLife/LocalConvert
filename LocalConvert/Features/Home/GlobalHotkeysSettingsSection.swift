import SwiftUI
import AppKit

/// Settings section for configuring system-wide Carbon global hotkeys without Accessibility permissions.
struct GlobalHotkeysSettingsSection: View {
    let sectionID: String?
    let isHighlighted: Bool

    @FilteredAppStorage("settings.globalHotkeysJSON", store: AppStoragePaths.userDefaults)
    private var globalHotkeysJSON: String = ""
    @ObservedObject private var hotkeyManager = GlobalHotkeyManager.shared

    @State private var recordingAction: GlobalHotkeyAction? = nil
    @State private var keyDownMonitor: Any? = nil
    @State private var conflictMessage: String? = nil
    @State private var validationMessage: String? = nil
    @State private var isErrorBanner: Bool = false

    init(sectionID: String? = nil, isHighlighted: Bool = false) {
        self.sectionID = sectionID
        self.isHighlighted = isHighlighted
    }

    var body: some View {
        let _ = globalHotkeysJSON
        let bindings = AppSettings.shared.globalHotkeyBindings

        SettingsSectionContainer(
            title: "Global Hotkeys",
            sectionID: sectionID,
            isHighlighted: isHighlighted
        ) {
            VStack(alignment: .leading, spacing: AppTheme.Spacing.sm) {
                Text("Trigger clipboard actions or toggle the Floating Drop Shelf from any app.")
                    .font(AppTheme.Typography.rowSubtitle)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                VStack(spacing: 0) {
                    ForEach(Array(GlobalHotkeyAction.allCases.enumerated()), id: \.element.id) { index, action in
                        if index > 0 {
                            SettingsRowDivider()
                        }
                        hotkeyRow(for: action, binding: bindings[action])
                    }
                }

                if let conflictMessage {
                    AppInfoBanner(
                        style: isErrorBanner ? .error : .warning,
                        message: conflictMessage,
                        onDismiss: {
                            self.conflictMessage = nil
                            self.isErrorBanner = false
                        }
                    )
                } else if let validationMessage {
                    AppInfoBanner(
                        style: .info,
                        message: validationMessage,
                        onDismiss: {
                            self.validationMessage = nil
                        }
                    )
                }

                Text("System-wide hotkeys work via Carbon without Accessibility permissions.")
                    .font(AppTheme.Typography.rowSubtitle)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .onDisappear {
            stopRecording()
        }
    }

    // MARK: - Row Layout

    @ViewBuilder
    private func hotkeyRow(for action: GlobalHotkeyAction, binding: HotkeyBinding?) -> some View {
        let isRecording = (recordingAction == action)

        ViewThatFits(in: .horizontal) {
            HStack(spacing: AppTheme.Spacing.md) {
                Text(action.localizedTitle)
                    .font(AppTheme.Typography.rowTitle)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)

                Spacer(minLength: AppTheme.Spacing.sm)

                recorderControls(for: action, binding: binding, isRecording: isRecording)
            }

            VStack(alignment: .leading, spacing: AppTheme.Spacing.xs) {
                Text(action.localizedTitle)
                    .font(AppTheme.Typography.rowTitle)
                    .fixedSize(horizontal: false, vertical: true)

                HStack(spacing: AppTheme.Spacing.xs) {
                    Spacer(minLength: 0)
                    recorderControls(for: action, binding: binding, isRecording: isRecording)
                }
            }
        }
        .frame(minHeight: AppTheme.Layout.cardRowMinHeight)
    }

    @ViewBuilder
    private func recorderControls(
        for action: GlobalHotkeyAction,
        binding: HotkeyBinding?,
        isRecording: Bool
    ) -> some View {
        HStack(spacing: AppTheme.Spacing.xs) {
            Button {
                if isRecording {
                    stopRecording()
                } else {
                    startRecording(for: action)
                }
            } label: {
                Group {
                    if isRecording {
                        Text("Press shortcut...")
                            .foregroundStyle(AppTheme.Colors.accent)
                    } else if let binding {
                        Text(verbatim: binding.displayString)
                            .font(AppTheme.Typography.badge.monospaced())
                    } else {
                        Text("Record Shortcut")
                            .foregroundStyle(.secondary)
                    }
                }
                .font(AppTheme.Typography.caption.weight(.medium))
                .lineLimit(1)
                .padding(.horizontal, AppTheme.Spacing.sm)
                .padding(.vertical, 4)
                .background(isRecording ? AppTheme.Colors.accentTint : AppTheme.Colors.neutralTint)
                .clipShape(RoundedRectangle(cornerRadius: AppTheme.Radius.xs))
                .overlay(
                    RoundedRectangle(cornerRadius: AppTheme.Radius.xs)
                        .strokeBorder(
                            isRecording ? AppTheme.Colors.accent : Color.primary.opacity(0.1),
                            lineWidth: isRecording ? 1.25 : 1
                        )
                )
            }
            .buttonStyle(.plain)
            .fixedSize(horizontal: true, vertical: false)
            .accessibilityLabel(
                isRecording
                    ? String(localized: "Recording shortcut for \(action.localizedTitle). Press Escape to cancel.")
                    : String(localized: "Shortcut for \(action.localizedTitle): \(binding?.displayString ?? String(localized: "Not set"))")
            )
            .accessibilityHint("Click and press a key combination with Command, Option, or Control")
            .accessibilityIdentifier(action.settingsAccessibilityIdentifier)

            if let binding {
                Button {
                    clearBinding(for: action)
                } label: {
                    Image(systemName: "xmark.circle")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.borderless)
                .help("Clear shortcut (\(binding.displayString))")
                .accessibilityLabel("Clear shortcut for \(action.localizedTitle)")
                .accessibilityIdentifier("\(action.settingsAccessibilityIdentifier).clear")
            }
        }
        .fixedSize(horizontal: true, vertical: false)
    }

    // MARK: - Recording & Persistence

    private func startRecording(for action: GlobalHotkeyAction) {
        stopRecording()
        conflictMessage = nil
        validationMessage = nil
        isErrorBanner = false
        recordingAction = action

        keyDownMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            let keyCode = event.keyCode
            let modifierFlags = event.modifierFlags
            let consumed = MainActor.assumeIsolated {
                handleRecordedKeyEvent(keyCode: keyCode, modifierFlags: modifierFlags, for: action)
            }
            return consumed ? nil : event
        }
    }

    private func stopRecording() {
        if let monitor = keyDownMonitor {
            NSEvent.removeMonitor(monitor)
            keyDownMonitor = nil
        }
        recordingAction = nil
    }

    private func handleRecordedKeyEvent(
        keyCode: UInt16,
        modifierFlags: NSEvent.ModifierFlags,
        for action: GlobalHotkeyAction
    ) -> Bool {
        // Escape (keyCode 53) cancels shortcut capture without dismissing Settings.
        if keyCode == 53 {
            stopRecording()
            validationMessage = nil
            return true
        }

        guard let newBinding = HotkeyBinding.from(keyCode: keyCode, modifierFlags: modifierFlags) else {
            validationMessage = String(localized: "Include Command (⌘), Option (⌥), or Control (⌃) with a non-system key.")
            return true
        }

        stopRecording()
        validationMessage = nil

        var updatedBindings = AppSettings.shared.globalHotkeyBindings
        let result = hotkeyManager.updateBinding(
            newBinding,
            for: action,
            currentBindings: &updatedBindings,
            appState: AppState.shared
        )

        switch result {
        case .updated:
            AppSettings.shared.globalHotkeyBindings = updatedBindings
            conflictMessage = nil
            isErrorBanner = false
        case .cleared:
            AppSettings.shared.globalHotkeyBindings = updatedBindings
            conflictMessage = nil
            isErrorBanner = false
        case .conflict(let existingAction):
            isErrorBanner = false
            conflictMessage = String(
                localized: "\(newBinding.displayString) is already assigned to \"\(existingAction.localizedTitle)\"."
            )
        case .registrationFailed:
            isErrorBanner = true
            conflictMessage = String(
                localized: "Could not register \(newBinding.displayString) globally. It may already be reserved by macOS or another app."
            )
        }

        return true
    }

    private func clearBinding(for action: GlobalHotkeyAction) {
        if recordingAction == action {
            stopRecording()
        }
        conflictMessage = nil
        validationMessage = nil
        isErrorBanner = false

        var updatedBindings = AppSettings.shared.globalHotkeyBindings
        _ = hotkeyManager.updateBinding(
            nil,
            for: action,
            currentBindings: &updatedBindings,
            appState: AppState.shared
        )
        AppSettings.shared.globalHotkeyBindings = updatedBindings
    }
}
