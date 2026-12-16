import Foundation
import AppKit
import SwiftUI
import os.log

// MARK: - Automatic Termination Backend

protocol AutomaticTerminationBackend: Sendable {
    func disableAutomaticTermination(reason: String)
    func enableAutomaticTermination(reason: String)
}

struct LiveAutomaticTerminationBackend: AutomaticTerminationBackend {
    func disableAutomaticTermination(reason: String) {
        ProcessInfo.processInfo.disableAutomaticTermination(reason)
    }

    func enableAutomaticTermination(reason: String) {
        ProcessInfo.processInfo.enableAutomaticTermination(reason)
    }
}

// MARK: - Centralized Application Lifecycle & Visibility Manager

/// Single source of truth for macOS Dock (`NSApplication.ActivationPolicy`),
/// Menu Bar status item visibility (`MenuBarManager`), main window retention/restoration,
/// scoped background subprocess focus protection, and safe automatic-termination suppression.
@MainActor
final class AppLifecycleManager: ObservableObject {

    static let shared = AppLifecycleManager()

    /// Descriptive state for the 4 Dock / Menu Bar combinations.
    enum VisibilityCombination: String, Equatable, Sendable {
        case dockAndMenuBar = "Dock & Menu Bar"
        case dockOnly = "Dock Only"
        case menuBarOnly = "Menu Bar Only"
        case bothHidden = "Both Hidden"
    }

    struct BackgroundSubprocessSession: Equatable, Sendable {
        let token: UUID
        var pid: pid_t?
        /// True only if LocalConvert was frontmost with a visible, non-miniaturized main window
        /// immediately prior to the tracked subprocess activating (reset to `false` if the user switches apps).
        var wasLocalConvertActiveWithVisibleWindow: Bool
    }

    private static let residentAutomaticTerminationReason = "LocalConvert active conversions or resident background mode"

    private let logger = Logger(subsystem: "com.localconvert.app", category: "AppLifecycle")
    private let automaticTerminationBackend: any AutomaticTerminationBackend

    @Published private(set) var appliedActivationPolicy: NSApplication.ActivationPolicy = .regular
    @Published private(set) var currentCombination: VisibilityCombination = .dockAndMenuBar
    @Published private(set) var policyTransitionCount: Int = 0
    @Published private(set) var isMainWindowVisible: Bool = true
    @Published private(set) var isMainWindowMiniaturized: Bool = false
    @Published private(set) var isAutomaticTerminationDisabled: Bool = false
    private(set) var visibilityTransitionGeneration: UInt64 = 0
    private(set) var subprocessFocusReclaimCount: Int = 0

    private(set) weak var primaryWindow: NSWindow?
    private var windowObserverTokens: [any NSObjectProtocol] = []
    private var workspaceObserverTokens: [any NSObjectProtocol] = []
    private var activeAutomaticTerminationReason: String?
    private var activeSubprocessSessions: [UUID: BackgroundSubprocessSession] = [:]

    /// Controls whether live `NSApp.setActivationPolicy` is invoked when running under XCTest.
    var applyLiveNSAppPolicyInTests: Bool = false

    /// Test seams for deterministic focus-guard verification without altering live behavior.
    var isApplicationActiveProvider: @MainActor () -> Bool = { NSApp?.isActive ?? false }
    var reclaimFocusHandler: (@MainActor (NSWindow) -> Void)?

    private convenience init() {
        self.init(automaticTerminationBackend: LiveAutomaticTerminationBackend(), installSystemObservers: true)
    }

    init(
        automaticTerminationBackend: any AutomaticTerminationBackend,
        installSystemObservers: Bool = false
    ) {
        self.automaticTerminationBackend = automaticTerminationBackend
        if installSystemObservers {
            installWindowNotifications()
            installWorkspaceNotifications()
        }
    }

    // MARK: - Visibility & Activation Policy State Machine

    static func combination(showInDock: Bool, showInMenuBar: Bool) -> VisibilityCombination {
        switch (showInDock, showInMenuBar) {
        case (true, true): return .dockAndMenuBar
        case (true, false): return .dockOnly
        case (false, true): return .menuBarOnly
        case (false, false): return .bothHidden
        }
    }

    /// Maps Dock visibility preference to macOS activation policy. Never returns `.prohibited`.
    static func desiredActivationPolicy(showInDock: Bool) -> NSApplication.ActivationPolicy {
        showInDock ? .regular : .accessory
    }

    /// Applies both Dock and Menu Bar visibility settings atomically from `AppSettings`.
    func applyVisibilityPreferences(
        settings: AppSettings = .shared,
        forcePolicyRefresh: Bool = false
    ) {
        visibilityTransitionGeneration &+= 1
        let showDock = settings.showInDock
        let showMenu = settings.showInMenuBar
        let nextCombo = Self.combination(showInDock: showDock, showInMenuBar: showMenu)
        let targetPolicy = Self.desiredActivationPolicy(showInDock: showDock)
        let previousPolicy = appliedActivationPolicy

        if currentCombination != nextCombo {
            currentCombination = nextCombo
        }

        // 1. Update Menu Bar Extra first so transitioning to Menu Bar Only never briefly hides both surfaces.
        MenuBarManager.shared.updateVisibility(showInMenuBar: showMenu)

        // 2. Apply Dock Activation Policy (.regular vs .accessory).
        let policyChanged = (previousPolicy != targetPolicy) || forcePolicyRefresh
        if appliedActivationPolicy != targetPolicy {
            appliedActivationPolicy = targetPolicy
        }
        if policyChanged {
            policyTransitionCount += 1
        }

        let isTesting = NSClassFromString("XCTestCase") != nil
            || ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
        if (!isTesting || applyLiveNSAppPolicyInTests), let app = NSApp {
            if app.activationPolicy() != targetPolicy || forcePolicyRefresh {
                _ = app.setActivationPolicy(targetPolicy)
            }
            // When restoring Dock icon (.accessory -> .regular) or when both icons are hidden,
            // preserve and keep the existing main window accessible.
            if previousPolicy == .accessory && targetPolicy == .regular {
                if let window = resolvePrimaryWindow(), window.isVisible {
                    app.activate(ignoringOtherApps: true)
                    window.makeKeyAndOrderFront(nil)
                }
            } else if nextCombo == .bothHidden {
                // Ensure the user is not left without a visible window when disabling both icons.
                if let window = resolvePrimaryWindow(), !window.isVisible && !window.isMiniaturized {
                    window.makeKeyAndOrderFront(nil)
                }
            }
        }

        refreshWindowStateFlags()
        syncAutomaticTerminationPolicy(settings: settings)
        logger.info("Applied visibility combination: \(nextCombo.rawValue, privacy: .public) (Dock=\(showDock, privacy: .public), MenuBar=\(showMenu, privacy: .public))")
    }

    // MARK: - Window Registration, Deduplication & Reopening

    func registerWindow(_ window: NSWindow?, forcePrimary: Bool = false) {
        guard let window else { return }
        guard Self.isCandidateMainWindow(window) else { return }

        // Prevent AppKit from deallocating the window when the user clicks the red close button,
        // allowing instant reopening from Dock, Menu Bar, Finder, or Spotlight without state loss.
        window.isReleasedWhenClosed = false

        if forcePrimary || primaryWindow == nil || primaryWindow === window {
            primaryWindow = window
        } else if let existing = primaryWindow, existing !== window {
            if existing.contentView == nil {
                primaryWindow = window
            }
        }
        refreshWindowStateFlags()
    }

    func resolvePrimaryWindow() -> NSWindow? {
        if let primaryWindow, primaryWindow.contentView != nil {
            return primaryWindow
        }
        if let visibleCandidate = NSApp?.windows.first(where: { Self.isCandidateMainWindow($0) && $0.isVisible }) {
            visibleCandidate.isReleasedWhenClosed = false
            primaryWindow = visibleCandidate
            return visibleCandidate
        }
        if let found = NSApp?.windows.first(where: { Self.isCandidateMainWindow($0) }) {
            found.isReleasedWhenClosed = false
            primaryWindow = found
            return found
        }
        return nil
    }

    private static func isCandidateMainWindow(_ window: NSWindow) -> Bool {
        guard !(window is NSPanel) else { return false }
        guard window.styleMask.contains(.titled) else { return false }
        return window.canBecomeMain || window.contentView != nil
    }

    /// Restores (deminiaturizes / orders front) and activates the single main window without creating duplicates.
    @discardableResult
    func restoreOrActivateMainWindow(
        selectTab: AppNavigationTab? = nil,
        appState: AppState? = AppState.shared
    ) -> Bool {
        if let tab = selectTab {
            appState?.selectedTab = tab
        }
        NSApp?.activate(ignoringOtherApps: true)

        if let window = resolvePrimaryWindow() {
            if window.isMiniaturized {
                window.deminiaturize(nil)
            }
            window.makeKeyAndOrderFront(nil)
            refreshWindowStateFlags()
            return true
        }
        refreshWindowStateFlags()
        return false
    }

    func handleWindowClose(_ window: NSWindow? = nil) {
        let target = window ?? resolvePrimaryWindow()
        target?.orderOut(nil)
        refreshWindowStateFlags()
    }

    func handleWindowMiniaturize(_ window: NSWindow? = nil) {
        let target = window ?? resolvePrimaryWindow()
        target?.miniaturize(nil)
        refreshWindowStateFlags()
    }

    func refreshWindowStateFlags() {
        let nextMiniaturized: Bool
        let nextVisible: Bool
        if let win = primaryWindow {
            nextMiniaturized = win.isMiniaturized
            nextVisible = win.isVisible && !win.isMiniaturized
        } else {
            nextMiniaturized = false
            nextVisible = false
        }
        if isMainWindowMiniaturized != nextMiniaturized {
            isMainWindowMiniaturized = nextMiniaturized
        }
        if isMainWindowVisible != nextVisible {
            isMainWindowVisible = nextVisible
        }
    }

    // MARK: - Scoped Background Subprocess Focus Guard

    var activeBackgroundSubprocessCount: Int {
        activeSubprocessSessions.count
    }

    func activeBackgroundSubprocessPIDs() -> Set<pid_t> {
        Set(activeSubprocessSessions.values.compactMap(\.pid))
    }

    /// Captures pre-launch active/visible window state before spawning a headless helper subprocess
    /// (such as bundled LibreOffice `soffice`) that may check in as a foreground macOS process.
    @discardableResult
    func beginBackgroundSubprocessSession() -> UUID {
        let token = UUID()
        let eligible = hasVisibleNonMiniaturizedPrimaryWindow() && isApplicationActiveProvider()
        activeSubprocessSessions[token] = BackgroundSubprocessSession(
            token: token,
            pid: nil,
            wasLocalConvertActiveWithVisibleWindow: eligible
        )
        return token
    }

    /// Associates the spawned child PID with a previously opened subprocess session.
    func attachBackgroundSubprocess(pid: pid_t, to token: UUID) {
        guard pid > 0, var session = activeSubprocessSessions[token] else { return }
        session.pid = pid
        activeSubprocessSessions[token] = session
    }

    /// Deterministically releases tracking for a completed, failed, or cancelled subprocess session.
    func endBackgroundSubprocessSession(_ token: UUID) {
        activeSubprocessSessions.removeValue(forKey: token)
    }

    /// Clears all tracked subprocess sessions (used during shutdown or unit test teardown).
    func clearBackgroundSubprocessSessions() {
        activeSubprocessSessions.removeAll()
    }

    /// Called when macOS activates another application (`NSWorkspace.didActivateApplicationNotification`).
    /// Reclaims focus ONLY if:
    /// 1) `activatedPID` matches a currently tracked child subprocess spawned by this LocalConvert instance,
    /// 2) LocalConvert was just active with a visible window (user did not switch to another app), and
    /// 3) the primary window is currently visible and non-miniaturized (never reopens closed/hidden windows).
    @discardableResult
    func handleWorkspaceApplicationActivation(pid activatedPID: pid_t) -> Bool {
        let ownPID = ProcessInfo.processInfo.processIdentifier
        if activatedPID == ownPID {
            handleLocalConvertDidBecomeActive()
            return false
        }

        guard !activeSubprocessSessions.isEmpty else {
            return false
        }

        let matchingSessions = activeSubprocessSessions.values.filter { $0.pid == activatedPID }
        if matchingSessions.isEmpty {
            // The user (or an unrelated app) took focus — NEVER override user app switching.
            for token in activeSubprocessSessions.keys {
                activeSubprocessSessions[token]?.wasLocalConvertActiveWithVisibleWindow = false
            }
            return false
        }

        guard matchingSessions.contains(where: { $0.wasLocalConvertActiveWithVisibleWindow }),
              let window = resolvePrimaryWindow(),
              window.isVisible && !window.isMiniaturized else {
            return false
        }

        subprocessFocusReclaimCount += 1
        if let reclaimFocusHandler {
            reclaimFocusHandler(window)
        } else {
            NSApp?.activate(ignoringOtherApps: true)
            window.orderFrontRegardless()
        }
        refreshWindowStateFlags()
        logger.debug("Reclaimed focus after tracked background subprocess pid=\(activatedPID, privacy: .public) activated unexpectedly.")
        return true
    }

    func handleLocalConvertDidBecomeActive() {
        guard !activeSubprocessSessions.isEmpty else { return }
        let eligible = hasVisibleNonMiniaturizedPrimaryWindow()
        for token in activeSubprocessSessions.keys {
            activeSubprocessSessions[token]?.wasLocalConvertActiveWithVisibleWindow = eligible
        }
    }

    private func hasVisibleNonMiniaturizedPrimaryWindow() -> Bool {
        guard let window = resolvePrimaryWindow() else { return false }
        return window.isVisible && !window.isMiniaturized
    }

    // MARK: - Termination Safety & Automatic Termination Suppression

    /// Determines whether macOS Automatic Termination (TAL) should be suppressed.
    /// Always true during active conversions, when `keepAppOpenAfterConversion` is enabled,
    /// or while the Menu Bar resident surface is active.
    static func shouldSuppressAutomaticTermination(
        settings: AppSettings,
        hasActiveConversions: Bool
    ) -> Bool {
        hasActiveConversions || settings.keepAppOpenAfterConversion || settings.showInMenuBar
    }

    /// Maintains a balanced `ProcessInfo.disableAutomaticTermination` / `enableAutomaticTermination` guard
    /// so macOS TAL does not mark `_kLSApplicationWouldBeTerminatedByTALKey=1` during active jobs
    /// or resident background operation.
    func syncAutomaticTerminationPolicy(
        settings: AppSettings = .shared,
        hasActiveConversions: Bool? = nil
    ) {
        let activeConversions: Bool
        if let hasActiveConversions {
            activeConversions = hasActiveConversions
        } else if let appState = AppState.shared {
            activeConversions = appState.isConverting || appState.activeJobCount > 0
        } else {
            activeConversions = false
        }

        let shouldDisable = Self.shouldSuppressAutomaticTermination(
            settings: settings,
            hasActiveConversions: activeConversions
        )

        if shouldDisable {
            guard activeAutomaticTerminationReason == nil else { return }
            let reason = Self.residentAutomaticTerminationReason
            automaticTerminationBackend.disableAutomaticTermination(reason: reason)
            activeAutomaticTerminationReason = reason
            isAutomaticTerminationDisabled = true
        } else if let existingReason = activeAutomaticTerminationReason {
            activeAutomaticTerminationReason = nil
            isAutomaticTerminationDisabled = false
            automaticTerminationBackend.enableAutomaticTermination(reason: existingReason)
        }
    }

    /// Releases any held automatic-termination suppression assertion deterministically.
    func releaseAutomaticTerminationAssertion() {
        if let existingReason = activeAutomaticTerminationReason {
            activeAutomaticTerminationReason = nil
            isAutomaticTerminationDisabled = false
            automaticTerminationBackend.enableAutomaticTermination(reason: existingReason)
        }
    }

    /// Determines whether closing the last window should terminate the application.
    /// Always protects active conversions; otherwise respects `settings.keepAppOpenAfterConversion`
    /// independently of `ApplicationVisibilityMode`.
    func shouldTerminateAfterLastWindowClosed(
        settings: AppSettings = .shared,
        appState: AppState? = AppState.shared
    ) -> Bool {
        if let appState, appState.isConverting || appState.activeJobCount > 0 {
            return false
        }
        return !settings.keepAppOpenAfterConversion
    }

    /// Invoked on `Cmd+Q` or `NSApplication.shared.terminate`.
    /// Flushes persistent undo/recovery journals and cleans temporary scratch files safely.
    func prepareForTermination(appState: AppState? = AppState.shared) {
        clearBackgroundSubprocessSessions()
        releaseAutomaticTerminationAssertion()
        GlobalHotkeyManager.shared.unregisterAll()
        appState?.watchFolderManager.stopAll()
        appState?.conversionQueue.cancelAll()
        appState?.audioEditorStore.clearAutosavesForCleanShutdown()
        UndoRedoCoordinator.shared.flushPersistence()
        OutputManager.cleanupTemporaryFiles(in: FileManager.default.temporaryDirectory)
    }

    // MARK: - User Guidance for Both Icons Hidden

    static let bothIconsHiddenGuidance: String =
        "Both the Dock icon and Menu Bar icon are currently hidden. While LocalConvert stays open in the background, you can reopen its main window at any time by launching LocalConvert from Finder, Spotlight, or Launchpad. Press ⌘Q whenever you want to quit LocalConvert completely."

    // MARK: - Private Notifications

    private func installWindowNotifications() {
        let center = NotificationCenter.default
        let names: [Notification.Name] = [
            NSWindow.didBecomeMainNotification,
            NSWindow.willCloseNotification,
            NSWindow.didMiniaturizeNotification,
            NSWindow.didDeminiaturizeNotification,
            NSApplication.didBecomeActiveNotification
        ]
        for name in names {
            let token = center.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
                let win = note.object as? NSWindow
                let noteName = note.name
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    if noteName == NSWindow.didBecomeMainNotification, let win {
                        self.registerWindow(win)
                    } else if noteName == NSWindow.willCloseNotification, let win, win === self.primaryWindow {
                        for token in self.activeSubprocessSessions.keys {
                            self.activeSubprocessSessions[token]?.wasLocalConvertActiveWithVisibleWindow = false
                        }
                    } else if noteName == NSApplication.didBecomeActiveNotification {
                        self.handleLocalConvertDidBecomeActive()
                    }
                    self.refreshWindowStateFlags()
                }
            }
            windowObserverTokens.append(token)
        }
    }

    private func installWorkspaceNotifications() {
        let workspaceCenter = NSWorkspace.shared.notificationCenter
        let token = workspaceCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] note in
            let activatedPID = (note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?.processIdentifier
            guard let activatedPID, activatedPID > 0 else { return }
            Task { @MainActor [weak self] in
                _ = self?.handleWorkspaceApplicationActivation(pid: activatedPID)
            }
        }
        workspaceObserverTokens.append(token)
    }
}
