import Foundation
import AppKit
import os
import IOKit.ps
import IOKit.pwr_mgt

// MARK: - Batch Completion Action

enum BatchCompletionAction: String, CaseIterable, Codable, Identifiable, Sendable {
    case none = "None"
    case sendNotification = "Send Notification"
    case revealOutputFolder = "Reveal Output Folder in Finder"
    case notifyAndReveal = "Notification + Reveal Output Folder"
    case putMacToSleep = "Put Mac to Sleep"

    var id: String { rawValue }

    var shortPillTitle: String {
        switch self {
        case .none: return "None"
        case .sendNotification: return "Notify"
        case .revealOutputFolder: return "Reveal"
        case .notifyAndReveal: return "Notify + Reveal"
        case .putMacToSleep: return "Sleep Mac"
        }
    }

    var systemImage: String {
        switch self {
        case .none: return "checkmark.circle"
        case .sendNotification: return "bell.badge"
        case .revealOutputFolder: return "folder"
        case .notifyAndReveal: return "bell.and.waves.left.and.right"
        case .putMacToSleep: return "moon.zzz"
        }
    }
}

// MARK: - Power & Energy Environment Snapshot

struct PowerEnvironmentSnapshot: Sendable, Equatable {
    let isOnBattery: Bool
    let isLowPowerModeEnabled: Bool
    let activeProcessorCount: Int

    var isEnergySavingConditionActive: Bool {
        isOnBattery || isLowPowerModeEnabled
    }

    static func live() -> PowerEnvironmentSnapshot {
        PowerEnvironmentSnapshot(
            isOnBattery: detectOnBatteryPower(),
            isLowPowerModeEnabled: ProcessInfo.processInfo.isLowPowerModeEnabled,
            activeProcessorCount: max(1, ProcessInfo.processInfo.activeProcessorCount)
        )
    }

    private static func detectOnBatteryPower() -> Bool {
        guard let snapshot = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let list = IOPSCopyPowerSourcesList(snapshot)?.takeRetainedValue() as? [CFTypeRef],
              !list.isEmpty else {
            return false
        }

        for ps in list {
            guard let desc = IOPSGetPowerSourceDescription(snapshot, ps)?.takeUnretainedValue() as? [String: Any] else {
                continue
            }
            if let isPresent = desc[kIOPSIsPresentKey as String] as? Bool, !isPresent {
                continue
            }
            if let state = desc[kIOPSPowerSourceStateKey as String] as? String {
                if state == kIOPSBatteryPowerValue {
                    return true
                }
            }
        }
        return false
    }
}

// MARK: - Effective Concurrency & QoS Resolution

struct EffectiveConcurrencyDecision: Sendable, Equatable {
    let maxWorkers: Int
    let isEnergyThrottled: Bool
    let prefersUtilityQoS: Bool

    var taskPriority: TaskPriority {
        prefersUtilityQoS ? .utility : .userInitiated
    }
}

enum QueuePowerController {

    static func resolveConcurrency(
        configured: ConcurrentConversionLimit,
        reduceOnBatteryOrLowPower: Bool,
        batteryWorkerCap: Int,
        environment: PowerEnvironmentSnapshot
    ) -> EffectiveConcurrencyDecision {
        let hardwareCap = min(8, max(1, environment.activeProcessorCount))
        let baseCap: Int = switch configured {
        case .automatic:
            max(1, min(hardwareCap, environment.activeProcessorCount / 2))
        default:
            max(1, min(configured.count, hardwareCap))
        }

        if reduceOnBatteryOrLowPower && environment.isEnergySavingConditionActive {
            let safeBatteryCap = max(1, min(2, batteryWorkerCap))
            let throttled = min(baseCap, safeBatteryCap)
            return EffectiveConcurrencyDecision(
                maxWorkers: max(1, throttled),
                isEnergyThrottled: true,
                prefersUtilityQoS: true
            )
        }

        return EffectiveConcurrencyDecision(
            maxWorkers: max(1, baseCap),
            isEnergyThrottled: false,
            prefersUtilityQoS: false
        )
    }

    @MainActor
    static func triggerSystemSleep() {
        let isAutomatedTest = ProcessInfo.processInfo.environment["LOCALCONVERT_UITEST"] == "1"
            || NSClassFromString("XCTestCase") != nil
            || ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
        guard !isAutomatedTest else { return }

        let rootPort = IOPMFindPowerManagement(mach_port_t(MACH_PORT_NULL))
        if rootPort != 0 {
            let result = IOPMSleepSystem(rootPort)
            IOServiceClose(rootPort)
            if result == KERN_SUCCESS {
                return
            }
        }

        let script = NSAppleScript(source: "tell application \"System Events\" to sleep")
        var errorDict: NSDictionary?
        _ = script?.executeAndReturnError(&errorDict)
    }
}

// MARK: - System Sleep Prevention Assertion Controller

protocol SleepAssertionBackend: Sendable {
    func createAssertion(reason: String) -> IOPMAssertionID?
    func releaseAssertion(_ id: IOPMAssertionID)
}

struct LiveIOPMSleepAssertionBackend: SleepAssertionBackend {
    func createAssertion(reason: String) -> IOPMAssertionID? {
        var assertionID: IOPMAssertionID = 0
        let status = IOPMAssertionCreateWithName(
            kIOPMAssertionTypePreventUserIdleSystemSleep as CFString,
            IOPMAssertionLevel(kIOPMAssertionLevelOn),
            reason as CFString,
            &assertionID
        )
        return (status == kIOReturnSuccess && assertionID != IOPMAssertionID(kIOPMNullAssertionID)) ? assertionID : nil
    }

    func releaseAssertion(_ id: IOPMAssertionID) {
        _ = IOPMAssertionRelease(id)
    }
}

@MainActor
final class SystemSleepAssertionController {

    private let backend: any SleepAssertionBackend
    private let assertionLock = OSAllocatedUnfairLock<IOPMAssertionID?>(initialState: nil)

    var activeAssertionID: IOPMAssertionID? {
        assertionLock.withLock { $0 }
    }

    var isAssertionHeld: Bool {
        activeAssertionID != nil
    }

    init(backend: any SleepAssertionBackend = LiveIOPMSleepAssertionBackend()) {
        self.backend = backend
    }

    deinit {
        let existing = assertionLock.withLock { current -> IOPMAssertionID? in
            let id = current
            current = nil
            return id
        }
        if let existing {
            backend.releaseAssertion(existing)
        }
    }

    @discardableResult
    func acquireIfNeeded(reason: String = "LocalConvert is actively converting files") -> Bool {
        if activeAssertionID != nil {
            return true
        }
        guard let newID = backend.createAssertion(reason: reason) else {
            return false
        }
        assertionLock.withLock { current in
            current = newID
        }
        return true
    }

    func releaseIfHeld() {
        let existing = assertionLock.withLock { current -> IOPMAssertionID? in
            let id = current
            current = nil
            return id
        }
        if let existing {
            backend.releaseAssertion(existing)
        }
    }
}

// MARK: - Process Activity & Automatic-Termination Suppression Controller

protocol ProcessActivityAssertionBackend: Sendable {
    func beginActivity(reason: String) -> (any NSObjectProtocol)?
    func endActivity(_ token: any NSObjectProtocol)
}

struct LiveProcessInfoActivityBackend: ProcessActivityAssertionBackend {
    func beginActivity(reason: String) -> (any NSObjectProtocol)? {
        ProcessInfo.processInfo.beginActivity(
            options: [.userInitiated, .automaticTerminationDisabled, .suddenTerminationDisabled],
            reason: reason
        )
    }

    func endActivity(_ token: any NSObjectProtocol) {
        ProcessInfo.processInfo.endActivity(token)
    }
}

@MainActor
final class ProcessActivityAssertionController {

    private final class TokenBox: @unchecked Sendable {
        let token: any NSObjectProtocol
        init(_ token: any NSObjectProtocol) {
            self.token = token
        }
    }

    private let backend: any ProcessActivityAssertionBackend
    private let tokenLock = OSAllocatedUnfairLock<TokenBox?>(initialState: nil)

    var isActivityHeld: Bool {
        tokenLock.withLock { $0 != nil }
    }

    init(backend: any ProcessActivityAssertionBackend = LiveProcessInfoActivityBackend()) {
        self.backend = backend
    }

    deinit {
        let existing = tokenLock.withLock { current -> TokenBox? in
            let box = current
            current = nil
            return box
        }
        if let existing {
            backend.endActivity(existing.token)
        }
    }

    @discardableResult
    func acquireIfNeeded(reason: String = "LocalConvert is actively converting files") -> Bool {
        if isActivityHeld {
            return true
        }
        guard let newToken = backend.beginActivity(reason: reason) else {
            return false
        }
        let box = TokenBox(newToken)
        tokenLock.withLock { current in
            current = box
        }
        return true
    }

    func releaseIfHeld() {
        let existing = tokenLock.withLock { current -> TokenBox? in
            let box = current
            current = nil
            return box
        }
        if let existing {
            backend.endActivity(existing.token)
        }
    }
}
