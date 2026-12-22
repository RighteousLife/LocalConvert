import Foundation
import AppKit
import UserNotifications
import os.log

// MARK: - VoiceOver Accessibility Announcer

@MainActor
enum AccessibilityAnnouncer {
    private(set) static var recentAnnouncements: [String] = []
    private static var lastAnnouncedMessage: String?
    private static var lastAnnouncedTime: TimeInterval = 0

    static func announce(_ message: String, priority: NSAccessibilityPriorityLevel = .medium) {
        let trimmed = message.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

        // Prevent duplicate consecutive VoiceOver announcement spam within 1.2s
        let now = CFAbsoluteTimeGetCurrent()
        if lastAnnouncedMessage == trimmed && (now - lastAnnouncedTime) < 1.2 {
            return
        }
        lastAnnouncedMessage = trimmed
        lastAnnouncedTime = now

        recentAnnouncements.append(trimmed)
        if recentAnnouncements.count > 32 {
            recentAnnouncements.removeFirst(recentAnnouncements.count - 32)
        }
        guard let app = NSApp else { return }
        NSAccessibility.post(
            element: app,
            notification: .announcementRequested,
            userInfo: [
                .announcement: trimmed,
                .priority: priority.rawValue
            ]
        )
    }

    static func resetRecentAnnouncements() {
        recentAnnouncements.removeAll()
        lastAnnouncedMessage = nil
        lastAnnouncedTime = 0
    }
}

// MARK: - App Notification Manager

@MainActor
final class AppNotificationManager: NSObject, Sendable, UNUserNotificationCenterDelegate {
    
    static let shared = AppNotificationManager()
    
    private let logger = Logger(subsystem: "com.localconvert.app", category: "AppNotificationManager")
    private let center = UNUserNotificationCenter.current()
    
    private var hasPromptedForAuthorization = false
    
    override init() {
        super.init()
        let isTesting = NSClassFromString("XCTestCase") != nil || ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
        if !isTesting {
            center.delegate = self
        }
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        completionHandler([.banner, .sound])
    }
    
    /// Requests user notification permissions on-demand only when needed
    func requestAuthorizationIfNeeded() {
        guard !hasPromptedForAuthorization else { return }
        hasPromptedForAuthorization = true
        
        center.getNotificationSettings { [weak self] settings in
            if settings.authorizationStatus == .notDetermined {
                Task { @MainActor [weak self] in
                    self?.requestAuthorization()
                }
            }
        }
    }
    
    /// Requests user notification permissions (alerts, sounds, badges)
    func requestAuthorization() {
        center.requestAuthorization(options: [.alert, .sound, .badge]) { granted, error in
            if let error = error {
                Task { @MainActor in
                    Logger(subsystem: "com.localconvert.app", category: "AppNotificationManager")
                        .error("Notification authorization error: \(error.localizedDescription, privacy: .public)")
                }
            } else {
                Task { @MainActor in
                    Logger(subsystem: "com.localconvert.app", category: "AppNotificationManager")
                        .info("Notification authorization granted: \(granted, privacy: .public)")
                }
            }
        }
    }
    
    /// Delivers completion notification for a single job
    func notifyJobCompleted(job: ConversionJob, result: ConversionResult) {
        if AppSettings.shared.notifyOnConversionCompleted {
            AccessibilityAnnouncer.announce(String(localized: "Conversion complete for \(job.sourceFilename)."), priority: .medium)
        }
        guard AppSettings.shared.showCompletionNotification,
              AppSettings.shared.notifyOnConversionCompleted else { return }
        
        requestAuthorizationIfNeeded()
        
        let content = UNMutableNotificationContent()
        content.title = String(localized: "Conversion Complete")
        content.body = String(localized: "\(job.sourceFilename) was converted successfully.")
        if AppSettings.shared.playCompletionSound {
            content.sound = .default
        }
        
        let request = UNNotificationRequest(
            identifier: "job-\(job.id.uuidString)",
            content: content,
            trigger: nil
        )
        
        center.add(request) { error in
            if let error = error {
                Task { @MainActor in
                    Logger(subsystem: "com.localconvert.app", category: "AppNotificationManager")
                        .error("Failed to post job completion notification: \(error.localizedDescription, privacy: .public)")
                }
            }
        }
    }
    
    /// Delivers failure notification for a single job
    func notifyJobFailed(job: ConversionJob, error: ConversionError) {
        AccessibilityAnnouncer.announce(
            String(localized: "Conversion failed for \(job.sourceFilename): \(error.userFacingMessage)"),
            priority: .high
        )
        guard AppSettings.shared.showCompletionNotification,
              AppSettings.shared.notifyOnConversionFailed else { return }
        
        requestAuthorizationIfNeeded()
        
        let content = UNMutableNotificationContent()
        content.title = String(localized: "Conversion Failed")
        content.body = String(localized: "\(job.sourceFilename) could not be converted.")
        if AppSettings.shared.playCompletionSound {
            content.sound = .default
        }
        
        let request = UNNotificationRequest(
            identifier: "job-fail-\(job.id.uuidString)",
            content: content,
            trigger: nil
        )
        
        center.add(request) { error in
            if let error = error {
                Task { @MainActor in
                    Logger(subsystem: "com.localconvert.app", category: "AppNotificationManager")
                        .error("Failed to post job failure notification: \(error.localizedDescription, privacy: .public)")
                }
            }
        }
    }
    
    /// Delivers aggregated batch notification avoiding notification spam
    func notifyBatchCompleted(total: Int, completed: Int, failed: Int, cancelled: Int = 0) {
        guard total > 1 else { return }
        if failed == 0 && cancelled == 0 {
            AccessibilityAnnouncer.announce(String(localized: "Batch conversion complete: \(completed) files succeeded."), priority: .high)
        } else if completed == 0 && failed == 0 && cancelled > 0 {
            AccessibilityAnnouncer.announce(String(localized: "Batch conversion cancelled: \(cancelled) conversions stopped."), priority: .high)
        } else {
            AccessibilityAnnouncer.announce(String(localized: "Batch conversion finished: \(completed) succeeded, \(failed) failed."), priority: .high)
        }

        guard AppSettings.shared.showCompletionNotification,
              AppSettings.shared.notifyOnBatchCompleted else { return }
        
        requestAuthorizationIfNeeded()
        
        let content = UNMutableNotificationContent()
        
        if failed == 0 && cancelled == 0 {
            content.title = String(localized: "Conversions Complete")
            content.body = String(localized: "\(completed) files were converted successfully.")
        } else if completed == 0 && failed == 0 && cancelled > 0 {
            content.title = String(localized: "Conversions Cancelled")
            content.body = String(localized: "\(cancelled) conversion(s) cancelled.")
        } else if completed == 0 {
            content.title = String(localized: "Conversions Failed")
            content.body = String(localized: "\(failed) files failed to convert.")
        } else {
            content.title = String(localized: "Conversions Finished")
            content.body = String(localized: "\(completed) completed, \(failed) failed.")
        }
        
        if AppSettings.shared.playCompletionSound {
            content.sound = .default
        }
        
        let request = UNNotificationRequest(
            identifier: "batch-\(UUID().uuidString)",
            content: content,
            trigger: nil
        )
        
        center.add(request) { error in
            if let error = error {
                Task { @MainActor in
                    Logger(subsystem: "com.localconvert.app", category: "AppNotificationManager")
                        .error("Failed to post batch completion notification: \(error.localizedDescription, privacy: .public)")
                }
            }
        }
    }

    /// Builds accurate localized title/body for Quick Action completion, partial failure, or total failure.
    static func quickActionNotificationContent(
        actionName: String,
        processedCount: Int,
        failedCount: Int
    ) -> (title: String, body: String) {
        if failedCount == 0 {
            let body = processedCount == 1
                ? String(localized: "\(actionName) finished processing 1 file.")
                : String(localized: "\(actionName) finished processing \(processedCount) files.")
            return (String(localized: "Quick Action Complete"), body)
        } else if processedCount == 0 {
            let body = failedCount == 1
                ? String(localized: "\(actionName) failed to process 1 file.")
                : String(localized: "\(actionName) failed to process \(failedCount) files.")
            return (String(localized: "Quick Action Failed"), body)
        } else {
            return (
                String(localized: "Quick Action Finished with Errors"),
                String(localized: "\(actionName) finished: \(processedCount) succeeded, \(failedCount) failed.")
            )
        }
    }

    /// Delivers a local completion notification for a non-activating Quick Actions background dispatch.
    func notifyQuickActionCompleted(actionName: String, processedCount: Int, failedCount: Int = 0) {
        let isTesting = NSClassFromString("XCTestCase") != nil
            || ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
        guard !isTesting else { return }

        guard AppSettings.shared.showCompletionNotification else { return }
        requestAuthorizationIfNeeded()

        let resolved = Self.quickActionNotificationContent(
            actionName: actionName,
            processedCount: processedCount,
            failedCount: failedCount
        )
        let content = UNMutableNotificationContent()
        content.title = resolved.title
        content.body = resolved.body
        if AppSettings.shared.playCompletionSound {
            content.sound = .default
        }

        let request = UNNotificationRequest(
            identifier: "quick-action-\(UUID().uuidString)",
            content: content,
            trigger: nil
        )
        center.add(request) { error in
            if let error = error {
                Task { @MainActor in
                    Logger(subsystem: "com.localconvert.app", category: "AppNotificationManager")
                        .error("Failed to post Quick Action completion notification: \(error.localizedDescription, privacy: .public)")
                }
            }
        }
    }
}
