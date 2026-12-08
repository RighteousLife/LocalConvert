import Foundation
import SwiftUI

/// Persisted customization state for primary and utility sidebar tabs:
/// explicit tab ordering and user-hidden optional tabs.
struct SidebarConfiguration: Codable, Equatable, Sendable {
    static let lockedTabIDs: Set<String> = [
        AppNavigationTab.convert.rawValue,
        AppNavigationTab.settings.rawValue
    ]

    static let defaultOrder: [String] = AppNavigationTab.sidebarTabs.map(\.rawValue)

    private static let validTabIDs: Set<String> = Set(defaultOrder)
    private static let primaryTabSet: Set<AppNavigationTab> = Set(AppNavigationTab.primarySidebarTabs)
    private static let utilityTabSet: Set<AppNavigationTab> = Set(AppNavigationTab.utilitySidebarTabs)

    private enum CodingKeys: String, CodingKey {
        case orderedTabIDs
        case hiddenTabIDs
    }

    var orderedTabIDs: [String] {
        didSet {
            let sanitized = Self.sanitizeOrder(orderedTabIDs)
            if sanitized != orderedTabIDs {
                orderedTabIDs = sanitized
            }
        }
    }

    var hiddenTabIDs: Set<String> {
        didSet {
            let sanitized = Self.sanitizeHidden(hiddenTabIDs)
            if sanitized != hiddenTabIDs {
                hiddenTabIDs = sanitized
            }
        }
    }

    init(
        orderedTabIDs: [String] = SidebarConfiguration.defaultOrder,
        hiddenTabIDs: Set<String> = []
    ) {
        self.orderedTabIDs = Self.sanitizeOrder(orderedTabIDs)
        self.hiddenTabIDs = Self.sanitizeHidden(hiddenTabIDs)
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let rawOrder = try container.decodeIfPresent([String].self, forKey: .orderedTabIDs) ?? Self.defaultOrder
        let rawHidden = try container.decodeIfPresent(Set<String>.self, forKey: .hiddenTabIDs) ?? []
        self.init(orderedTabIDs: rawOrder, hiddenTabIDs: rawHidden)
    }

    // MARK: - Computed Properties

    var orderedTabs: [AppNavigationTab] {
        orderedTabIDs.compactMap { AppNavigationTab(rawValue: $0) }
    }

    var visibleTabs: [AppNavigationTab] {
        orderedTabs.filter { isTabVisible($0) }
    }

    var visiblePrimaryTabs: [AppNavigationTab] {
        visibleTabs.filter { Self.primaryTabSet.contains($0) }
    }

    var visibleUtilityTabs: [AppNavigationTab] {
        visibleTabs.filter { Self.utilityTabSet.contains($0) }
    }

    var isDefaultOrder: Bool {
        orderedTabIDs == Self.defaultOrder
    }

    func isTabVisible(_ tab: AppNavigationTab) -> Bool {
        if Self.lockedTabIDs.contains(tab.rawValue) {
            return true
        }
        return Self.validTabIDs.contains(tab.rawValue) && !hiddenTabIDs.contains(tab.rawValue)
    }

    func canHide(_ tab: AppNavigationTab) -> Bool {
        !Self.lockedTabIDs.contains(tab.rawValue)
    }

    // MARK: - Mutating Helpers

    mutating func setVisibility(_ visible: Bool, for tab: AppNavigationTab) {
        guard canHide(tab), Self.validTabIDs.contains(tab.rawValue) else { return }
        if visible {
            hiddenTabIDs.remove(tab.rawValue)
        } else {
            hiddenTabIDs.insert(tab.rawValue)
        }
    }

    mutating func moveTab(fromOffsets: IndexSet, toOffset: Int) {
        var updated = orderedTabIDs
        updated.move(fromOffsets: fromOffsets, toOffset: toOffset)
        orderedTabIDs = Self.sanitizeOrder(updated)
    }

    mutating func moveTab(_ tab: AppNavigationTab, by delta: Int) {
        guard delta != 0,
              let currentIndex = orderedTabIDs.firstIndex(of: tab.rawValue) else {
            return
        }
        let targetIndex = max(0, min(orderedTabIDs.count - 1, currentIndex + delta))
        guard targetIndex != currentIndex else { return }

        var updated = orderedTabIDs
        let movedID = updated.remove(at: currentIndex)
        updated.insert(movedID, at: targetIndex)
        orderedTabIDs = Self.sanitizeOrder(updated)
    }

    mutating func resetToDefault() {
        orderedTabIDs = Self.defaultOrder
        hiddenTabIDs = []
    }

    static func applying(
        profile: OnboardingWorkflowProfile,
        currentOrder: [String] = SidebarConfiguration.defaultOrder
    ) -> SidebarConfiguration {
        let profileVisibleTabs = profile.visibleTabs
        let hidden = Set(
            AppNavigationTab.sidebarTabs
                .filter { !profileVisibleTabs.contains($0) }
                .map(\.rawValue)
        )
        return SidebarConfiguration(orderedTabIDs: currentOrder, hiddenTabIDs: hidden)
    }

    // MARK: - Sanitization

    private static func sanitizeOrder(_ rawOrder: [String]) -> [String] {
        var seen = Set<String>()
        var sanitized: [String] = []
        sanitized.reserveCapacity(defaultOrder.count)

        for id in rawOrder where validTabIDs.contains(id) && !seen.contains(id) {
            seen.insert(id)
            sanitized.append(id)
        }

        for id in defaultOrder where !seen.contains(id) {
            seen.insert(id)
            sanitized.append(id)
        }

        return sanitized
    }

    private static func sanitizeHidden(_ rawHidden: Set<String>) -> Set<String> {
        rawHidden
            .intersection(validTabIDs)
            .subtracting(lockedTabIDs)
    }
}

// MARK: - Onboarding Workflow Profiles

enum OnboardingWorkflowProfile: String, CaseIterable, Identifiable, Sendable {
    case fullStudio = "Full Studio (All 14 Tools)"
    case imagesAndPDF = "Images & PDF Focus"
    case videoAndAudio = "Video & Audio Creator"
    case lightweightConverter = "Lightweight Converter"

    var id: String { rawValue }

    var localizedTitle: String {
        String(localized: String.LocalizationValue(rawValue))
    }

    var localizedSubtitle: String {
        switch self {
        case .fullStudio:
            return String(localized: "Show every conversion, toolbox, and utility workspace in the sidebar.")
        case .imagesAndPDF:
            return String(localized: "Focused on document, image, metadata, compression, and capture tools.")
        case .videoAndAudio:
            return String(localized: "Tailored for audio workspace, video editing, metadata, and capture tools.")
        case .lightweightConverter:
            return String(localized: "Minimal sidebar with Convert, Jobs, Presets, Reduce File Size, and History.")
        }
    }

    var systemImage: String {
        switch self {
        case .fullStudio:
            return "square.grid.2x2"
        case .imagesAndPDF:
            return "doc.richtext"
        case .videoAndAudio:
            return "film.stack"
        case .lightweightConverter:
            return "arrow.triangle.2.circlepath"
        }
    }

    var visibleTabs: Set<AppNavigationTab> {
        switch self {
        case .fullStudio:
            return Set(AppNavigationTab.sidebarTabs)
        case .imagesAndPDF:
            return [
                .convert,
                .jobs,
                .pdfToolbox,
                .imageToolbox,
                .metadata,
                .presets,
                .reduceFileSize,
                .captureAndMedia,
                .settings
            ]
        case .videoAndAudio:
            return [
                .convert,
                .jobs,
                .audioWorkspace,
                .videoToolbox,
                .metadata,
                .presets,
                .reduceFileSize,
                .captureAndMedia,
                .settings
            ]
        case .lightweightConverter:
            return [
                .convert,
                .jobs,
                .presets,
                .reduceFileSize,
                .history,
                .settings
            ]
        }
    }
}

// MARK: - Onboarding Sheet Presentation Controller

@MainActor
final class OnboardingController: ObservableObject {
    static let shared = OnboardingController()

    @Published var isPresented: Bool

    var onApplyProfile: ((OnboardingWorkflowProfile) -> Void)?
    var onMarkCompleted: (() -> Void)?

    init(isPresented: Bool = false) {
        self.isPresented = isPresented
    }

    nonisolated static func shouldAutoPresent(
        hasCompletedOnboarding: Bool,
        environment: [String: String] = ProcessInfo.processInfo.environment,
        arguments: [String] = CommandLine.arguments,
        isXCTestLoaded: Bool = (NSClassFromString("XCTestCase") != nil)
    ) -> Bool {
        if hasCompletedOnboarding {
            return false
        }
        if environment["XCTestConfigurationFilePath"] != nil {
            return false
        }
        if isXCTestLoaded {
            return false
        }
        if environment["LOCALCONVERT_UITEST"] == "1" {
            return false
        }
        if arguments.contains("--uitesting") {
            return false
        }
        return true
    }

    func present() {
        isPresented = true
    }

    func complete(
        with profile: OnboardingWorkflowProfile?,
        onApply: ((OnboardingWorkflowProfile) -> Void)? = nil,
        onMarkCompleted: (() -> Void)? = nil
    ) {
        if let profile {
            (onApply ?? self.onApplyProfile)?(profile)
        }
        (onMarkCompleted ?? self.onMarkCompleted)?()
        isPresented = false
    }

    func skip(onMarkCompleted: (() -> Void)? = nil) {
        (onMarkCompleted ?? self.onMarkCompleted)?()
        isPresented = false
    }
}
