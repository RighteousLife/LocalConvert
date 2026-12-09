import Foundation
import AppKit
import Carbon.HIToolbox
import Combine
import os.log

// MARK: - Global Hotkey Actions & Binding Model

enum GlobalHotkeyAction: String, CaseIterable, Identifiable, Codable, Hashable, Sendable {
    case clipboardRemoveBackground = "clipboardRemoveBackground"
    case clipboardOCR = "clipboardOCR"
    case toggleDropShelf = "toggleDropShelf"

    var id: String { rawValue }

    var localizedTitle: String {
        switch self {
        case .clipboardRemoveBackground:
            return String(localized: "Clipboard: Remove Background → Copy")
        case .clipboardOCR:
            return String(localized: "Clipboard: Extract Text (OCR) → Copy")
        case .toggleDropShelf:
            return String(localized: "Toggle Floating Drop Shelf")
        }
    }

    var eventSignatureID: UInt32 {
        switch self {
        case .clipboardRemoveBackground: return 1
        case .clipboardOCR: return 2
        case .toggleDropShelf: return 3
        }
    }

    var settingsAccessibilityIdentifier: String {
        switch self {
        case .clipboardRemoveBackground: return "settings.hotkeys.clipboardRemoveBg"
        case .clipboardOCR: return "settings.hotkeys.clipboardOCR"
        case .toggleDropShelf: return "settings.hotkeys.dropShelf"
        }
    }
}

struct HotkeyBinding: Codable, Equatable, Hashable, Sendable {
    let keyCode: UInt32
    let carbonModifiers: UInt32
    let displayString: String

    private static let modifierOnlyKeyCodes: ClosedRange<UInt16> = 54...63
    private static let disallowedKeyCodes: Set<UInt16> = [
        UInt16(kVK_Escape),
        UInt16(kVK_Delete),
        UInt16(kVK_ForwardDelete)
    ]

    static func from(event: NSEvent) -> HotkeyBinding? {
        from(keyCode: event.keyCode, modifierFlags: event.modifierFlags)
    }

    static func from(keyCode: UInt16, modifierFlags: NSEvent.ModifierFlags) -> HotkeyBinding? {
        guard !modifierOnlyKeyCodes.contains(keyCode),
              !disallowedKeyCodes.contains(keyCode) else {
            return nil
        }

        let flags = modifierFlags.intersection([.command, .option, .control, .shift])
        // Require at least one non-Shift modifier so global shortcuts do not intercept ordinary typing.
        guard !flags.intersection([.command, .option, .control]).isEmpty else {
            return nil
        }

        var carbonModifiers: UInt32 = 0
        var display = ""

        if flags.contains(.control) {
            carbonModifiers |= UInt32(controlKey)
            display += "⌃"
        }
        if flags.contains(.option) {
            carbonModifiers |= UInt32(optionKey)
            display += "⌥"
        }
        if flags.contains(.shift) {
            carbonModifiers |= UInt32(shiftKey)
            display += "⇧"
        }
        if flags.contains(.command) {
            carbonModifiers |= UInt32(cmdKey)
            display += "⌘"
        }

        guard let keyLabel = keyDisplayName(for: keyCode) else {
            return nil
        }
        display += keyLabel

        return HotkeyBinding(
            keyCode: UInt32(keyCode),
            carbonModifiers: carbonModifiers,
            displayString: display
        )
    }

    private static func keyDisplayName(for keyCode: UInt16) -> String? {
        switch Int(keyCode) {
        case kVK_ANSI_A: return "A"
        case kVK_ANSI_B: return "B"
        case kVK_ANSI_C: return "C"
        case kVK_ANSI_D: return "D"
        case kVK_ANSI_E: return "E"
        case kVK_ANSI_F: return "F"
        case kVK_ANSI_G: return "G"
        case kVK_ANSI_H: return "H"
        case kVK_ANSI_I: return "I"
        case kVK_ANSI_J: return "J"
        case kVK_ANSI_K: return "K"
        case kVK_ANSI_L: return "L"
        case kVK_ANSI_M: return "M"
        case kVK_ANSI_N: return "N"
        case kVK_ANSI_O: return "O"
        case kVK_ANSI_P: return "P"
        case kVK_ANSI_Q: return "Q"
        case kVK_ANSI_R: return "R"
        case kVK_ANSI_S: return "S"
        case kVK_ANSI_T: return "T"
        case kVK_ANSI_U: return "U"
        case kVK_ANSI_V: return "V"
        case kVK_ANSI_W: return "W"
        case kVK_ANSI_X: return "X"
        case kVK_ANSI_Y: return "Y"
        case kVK_ANSI_Z: return "Z"

        case kVK_ANSI_0: return "0"
        case kVK_ANSI_1: return "1"
        case kVK_ANSI_2: return "2"
        case kVK_ANSI_3: return "3"
        case kVK_ANSI_4: return "4"
        case kVK_ANSI_5: return "5"
        case kVK_ANSI_6: return "6"
        case kVK_ANSI_7: return "7"
        case kVK_ANSI_8: return "8"
        case kVK_ANSI_9: return "9"

        case kVK_ANSI_Keypad0: return "Num0"
        case kVK_ANSI_Keypad1: return "Num1"
        case kVK_ANSI_Keypad2: return "Num2"
        case kVK_ANSI_Keypad3: return "Num3"
        case kVK_ANSI_Keypad4: return "Num4"
        case kVK_ANSI_Keypad5: return "Num5"
        case kVK_ANSI_Keypad6: return "Num6"
        case kVK_ANSI_Keypad7: return "Num7"
        case kVK_ANSI_Keypad8: return "Num8"
        case kVK_ANSI_Keypad9: return "Num9"

        case kVK_ANSI_Minus: return "-"
        case kVK_ANSI_Equal: return "="
        case kVK_ANSI_LeftBracket: return "["
        case kVK_ANSI_RightBracket: return "]"
        case kVK_ANSI_Backslash: return "\\"
        case kVK_ANSI_Semicolon: return ";"
        case kVK_ANSI_Quote: return "'"
        case kVK_ANSI_Comma: return ","
        case kVK_ANSI_Period: return "."
        case kVK_ANSI_Slash: return "/"
        case kVK_ANSI_Grave: return "`"

        case kVK_Space: return "Space"
        case kVK_Return: return "↩"
        case kVK_ANSI_KeypadEnter: return "⌤"
        case kVK_Tab: return "⇥"
        case kVK_LeftArrow: return "←"
        case kVK_RightArrow: return "→"
        case kVK_UpArrow: return "↑"
        case kVK_DownArrow: return "↓"
        case kVK_Home: return "↖"
        case kVK_End: return "↘"
        case kVK_PageUp: return "⇞"
        case kVK_PageDown: return "⇟"

        case kVK_F1: return "F1"
        case kVK_F2: return "F2"
        case kVK_F3: return "F3"
        case kVK_F4: return "F4"
        case kVK_F5: return "F5"
        case kVK_F6: return "F6"
        case kVK_F7: return "F7"
        case kVK_F8: return "F8"
        case kVK_F9: return "F9"
        case kVK_F10: return "F10"
        case kVK_F11: return "F11"
        case kVK_F12: return "F12"
        case kVK_F13: return "F13"
        case kVK_F14: return "F14"
        case kVK_F15: return "F15"
        case kVK_F16: return "F16"
        case kVK_F17: return "F17"
        case kVK_F18: return "F18"
        case kVK_F19: return "F19"
        case kVK_F20: return "F20"

        default:
            return "Key\(keyCode)"
        }
    }
}

enum HotkeyUpdateResult: Equatable, Sendable {
    case updated
    case cleared
    case conflict(existingAction: GlobalHotkeyAction)
    case registrationFailed
}

// MARK: - Registration Abstraction & Carbon Implementation

@MainActor
protocol GlobalHotkeyRegistering {
    func register(id: UInt32, keyCode: UInt32, modifiers: UInt32, handler: @escaping @MainActor () -> Void) -> Bool
    func unregister(id: UInt32)
    func unregisterAll()
}

@MainActor
final class CarbonGlobalHotkeyRegistrar: GlobalHotkeyRegistering {
    nonisolated private static let signature: OSType = 0x4C43484B // 'LCHK'
    private static let logger = Logger(subsystem: "com.localconvert.app", category: "CarbonGlobalHotkeyRegistrar")

    private var eventHandlerRef: EventHandlerRef?
    private var hotKeyRefs: [UInt32: EventHotKeyRef] = [:]
    private var handlers: [UInt32: @MainActor () -> Void] = [:]

    func register(id: UInt32, keyCode: UInt32, modifiers: UInt32, handler: @escaping @MainActor () -> Void) -> Bool {
        guard installEventHandlerIfNeeded() else {
            return false
        }

        unregister(id: id)

        var hotKeyRef: EventHotKeyRef?
        let hotKeyID = EventHotKeyID(signature: Self.signature, id: id)
        let status = RegisterEventHotKey(
            keyCode,
            modifiers,
            hotKeyID,
            GetApplicationEventTarget(),
            0,
            &hotKeyRef
        )

        guard status == noErr, let hotKeyRef else {
            Self.logger.error("RegisterEventHotKey failed for id=\(id, privacy: .public) status=\(status, privacy: .public)")
            return false
        }

        hotKeyRefs[id] = hotKeyRef
        handlers[id] = handler
        return true
    }

    func unregister(id: UInt32) {
        if let existingRef = hotKeyRefs.removeValue(forKey: id) {
            UnregisterEventHotKey(existingRef)
        }
        handlers.removeValue(forKey: id)
    }

    func unregisterAll() {
        for (_, ref) in hotKeyRefs {
            UnregisterEventHotKey(ref)
        }
        hotKeyRefs.removeAll()
        handlers.removeAll()
        if let handlerRef = eventHandlerRef {
            RemoveEventHandler(handlerRef)
            eventHandlerRef = nil
        }
    }

    private func invokeHandler(for id: UInt32) {
        handlers[id]?()
    }

    private func installEventHandlerIfNeeded() -> Bool {
        if eventHandlerRef != nil {
            return true
        }

        var eventType = EventTypeSpec(
            eventClass: OSType(kEventClassKeyboard),
            eventKind: UInt32(kEventHotKeyPressed)
        )

        let callback: EventHandlerUPP = { _, event, userData in
            guard let event, let userData else {
                return OSStatus(eventNotHandledErr)
            }

            var hotKeyID = EventHotKeyID()
            let status = GetEventParameter(
                event,
                EventParamName(kEventParamDirectObject),
                EventParamType(typeEventHotKeyID),
                nil,
                MemoryLayout<EventHotKeyID>.size,
                nil,
                &hotKeyID
            )

            guard status == noErr, hotKeyID.signature == CarbonGlobalHotkeyRegistrar.signature else {
                return OSStatus(eventNotHandledErr)
            }

            let actionID = hotKeyID.id
            let rawAddress = UInt(bitPattern: userData)
            DispatchQueue.main.async {
                guard let ptr = UnsafeMutableRawPointer(bitPattern: rawAddress) else { return }
                let registrar = Unmanaged<CarbonGlobalHotkeyRegistrar>.fromOpaque(ptr).takeUnretainedValue()
                MainActor.assumeIsolated {
                    registrar.invokeHandler(for: actionID)
                }
            }
            return noErr
        }

        var installedRef: EventHandlerRef?
        let userData = Unmanaged.passUnretained(self).toOpaque()
        let status = InstallEventHandler(
            GetApplicationEventTarget(),
            callback,
            1,
            &eventType,
            userData,
            &installedRef
        )

        guard status == noErr, let installedRef else {
            Self.logger.error("InstallEventHandler failed with status=\(status, privacy: .public)")
            return false
        }

        eventHandlerRef = installedRef
        return true
    }
}

// MARK: - Global Hotkey Manager

@MainActor
final class GlobalHotkeyManager: ObservableObject {
    static let shared = GlobalHotkeyManager()

    private static let logger = Logger(subsystem: "com.localconvert.app", category: "GlobalHotkeyManager")

    @Published private(set) var activeBindings: [GlobalHotkeyAction: HotkeyBinding] = [:]
    @Published private(set) var registrationErrors: [GlobalHotkeyAction: String] = [:]

    private let registrar: any GlobalHotkeyRegistering
    private let usesDefaultCarbonRegistrar: Bool
    private let isTestEnvironment: Bool
    private weak var appState: AppState?

    init(
        registrar: (any GlobalHotkeyRegistering)? = nil,
        isTestEnvironment: Bool = (
            ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
                || NSClassFromString("XCTestCase") != nil
        )
    ) {
        if let registrar {
            self.registrar = registrar
            self.usesDefaultCarbonRegistrar = false
        } else {
            self.registrar = CarbonGlobalHotkeyRegistrar()
            self.usesDefaultCarbonRegistrar = true
        }
        self.isTestEnvironment = isTestEnvironment
    }

    private var shouldSkipCarbonRegistration: Bool {
        usesDefaultCarbonRegistrar && isTestEnvironment
    }

    var isLiveCarbonRegistrationSuppressed: Bool {
        shouldSkipCarbonRegistration
    }

    func sync(bindings: [GlobalHotkeyAction: HotkeyBinding], appState: AppState) {
        self.appState = appState
        self.activeBindings = bindings
        registrationErrors.removeAll()

        guard !shouldSkipCarbonRegistration else {
            return
        }

        registrar.unregisterAll()
        for action in GlobalHotkeyAction.allCases {
            guard let binding = bindings[action] else { continue }
            let registered = registrar.register(
                id: action.eventSignatureID,
                keyCode: binding.keyCode,
                modifiers: binding.carbonModifiers
            ) { [weak self] in
                self?.executeAction(action)
            }
            if !registered {
                registrationErrors[action] = String(localized: "Shortcut could not be registered globally (may already be in use).")
            }
        }
    }

    @discardableResult
    func updateBinding(
        _ binding: HotkeyBinding?,
        for action: GlobalHotkeyAction,
        currentBindings: inout [GlobalHotkeyAction: HotkeyBinding],
        appState: AppState?
    ) -> HotkeyUpdateResult {
        if let appState {
            self.appState = appState
        }

        guard let newBinding = binding else {
            currentBindings.removeValue(forKey: action)
            activeBindings = currentBindings
            registrationErrors.removeValue(forKey: action)
            if !shouldSkipCarbonRegistration {
                registrar.unregister(id: action.eventSignatureID)
            }
            return .cleared
        }

        if let conflictingAction = GlobalHotkeyAction.allCases.first(where: { other in
            other != action
                && currentBindings[other]?.keyCode == newBinding.keyCode
                && currentBindings[other]?.carbonModifiers == newBinding.carbonModifiers
        }) {
            return .conflict(existingAction: conflictingAction)
        }

        let previousBinding = currentBindings[action]
        if !shouldSkipCarbonRegistration {
            registrar.unregister(id: action.eventSignatureID)
            let ok = registrar.register(
                id: action.eventSignatureID,
                keyCode: newBinding.keyCode,
                modifiers: newBinding.carbonModifiers
            ) { [weak self] in
                self?.executeAction(action)
            }
            if !ok {
                if let previousBinding {
                    _ = registrar.register(
                        id: action.eventSignatureID,
                        keyCode: previousBinding.keyCode,
                        modifiers: previousBinding.carbonModifiers
                    ) { [weak self] in
                        self?.executeAction(action)
                    }
                }
                registrationErrors[action] = String(localized: "Shortcut could not be registered globally (may already be in use).")
                return .registrationFailed
            }
        }

        currentBindings[action] = newBinding
        activeBindings = currentBindings
        registrationErrors.removeValue(forKey: action)
        return .updated
    }

    func unregisterAll() {
        guard !shouldSkipCarbonRegistration else {
            return
        }
        registrar.unregisterAll()
    }

    static func encodeBindings(_ bindings: [GlobalHotkeyAction: HotkeyBinding]) -> String {
        let stringKeyed = Dictionary(uniqueKeysWithValues: bindings.map { ($0.key.rawValue, $0.value) })
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(stringKeyed),
              let json = String(data: data, encoding: .utf8) else {
            return "{}"
        }
        return json
    }

    static func decodeBindings(from json: String) -> [GlobalHotkeyAction: HotkeyBinding] {
        guard !json.isEmpty,
              let data = json.data(using: .utf8),
              let decoded = try? JSONDecoder().decode([String: HotkeyBinding].self, from: data) else {
            return [:]
        }
        var result: [GlobalHotkeyAction: HotkeyBinding] = [:]
        for (rawKey, binding) in decoded {
            if let action = GlobalHotkeyAction(rawValue: rawKey) {
                result[action] = binding
            }
        }
        return result
    }

    private func executeAction(_ action: GlobalHotkeyAction) {
        guard let targetState = appState ?? AppState.shared else {
            Self.logger.warning("Ignoring global hotkey \(action.rawValue, privacy: .public) because AppState is unavailable")
            return
        }

        switch action {
        case .clipboardRemoveBackground:
            ClipboardQuickActionService.triggerRemoveBackground(appState: targetState)
        case .clipboardOCR:
            ClipboardQuickActionService.triggerOCR(appState: targetState)
        case .toggleDropShelf:
            let next = !DropShelfPanelController.shared.isVisible
            AppSettings.shared.dropShelfEnabled = next
            DropShelfPanelController.shared.syncVisibility(enabled: next, appState: targetState)
        }
    }
}
