import Foundation
import SwiftUI

/// Descriptor for a single sub-category / section inside a multi-section studio workspace.
struct StudioSubCategoryDescriptor: Identifiable, Hashable, Sendable {
    let id: String
    let titleKey: String
    let systemImage: String

    var localizedTitle: String {
        String(localized: String.LocalizationValue(titleKey))
    }
}

/// Persisted customization state for primary and utility sidebar tabs:
/// explicit tab ordering, user-hidden optional tabs, and per-studio hidden sub-categories.
struct SidebarConfiguration: Codable, Equatable, Sendable {
    static let lockedTabIDs: Set<String> = [
        AppNavigationTab.convert.rawValue,
        AppNavigationTab.settings.rawValue
    ]

    static let defaultOrder: [String] = AppNavigationTab.sidebarTabs.map(\.rawValue)
    static let defaultTabOrderIDs: [String] = defaultOrder
    static let defaultConfiguration = SidebarConfiguration()
    static let multiSectionStudioTabs: [AppNavigationTab] = [
        .pdfToolbox,
        .imageToolbox,
        .videoToolbox,
        .audioWorkspace,
        .utilities,
        .presets
    ]

    private static let validTabIDs: Set<String> = Set(defaultOrder)
    private static let primaryTabSet: Set<AppNavigationTab> = Set(AppNavigationTab.primarySidebarTabs)
    private static let utilityTabSet: Set<AppNavigationTab> = Set(AppNavigationTab.utilitySidebarTabs)

    private static let pdfSubCategories: [StudioSubCategoryDescriptor] = [
        StudioSubCategoryDescriptor(id: "pageStudio", titleKey: "Page Studio", systemImage: "square.grid.2x2"),
        StudioSubCategoryDescriptor(id: "merge", titleKey: "Merge PDFs", systemImage: "doc.on.doc"),
        StudioSubCategoryDescriptor(id: "separatePages", titleKey: "Split Pages", systemImage: "square.split.2x2"),
        StudioSubCategoryDescriptor(id: "splitEveryPage", titleKey: "Split Every Page", systemImage: "arrow.up.doc"),
        StudioSubCategoryDescriptor(id: "splitRanges", titleKey: "Split by Ranges", systemImage: "scissors"),
        StudioSubCategoryDescriptor(id: "extract", titleKey: "Extract Pages", systemImage: "doc.text.magnifyingglass"),
        StudioSubCategoryDescriptor(id: "delete", titleKey: "Delete Pages", systemImage: "trash"),
        StudioSubCategoryDescriptor(id: "reorder", titleKey: "Reorder Pages", systemImage: "arrow.up.arrow.down.square"),
        StudioSubCategoryDescriptor(id: "rotate", titleKey: "Rotate Pages", systemImage: "rotate.right"),
        StudioSubCategoryDescriptor(id: "pdfToImages", titleKey: "PDF → Images", systemImage: "photo.on.rectangle"),
        StudioSubCategoryDescriptor(id: "imagesToPDF", titleKey: "Images → PDF", systemImage: "doc.append"),
        StudioSubCategoryDescriptor(id: "powerTools", titleKey: "Power Tools Studio", systemImage: "wand.and.rays"),
        StudioSubCategoryDescriptor(id: "annotate", titleKey: "Annotate & Edit", systemImage: "pencil.and.outline"),
        StudioSubCategoryDescriptor(id: "ocr", titleKey: "OCR & Searchable PDF", systemImage: "text.viewfinder"),
        StudioSubCategoryDescriptor(id: "pdfa", titleKey: "PDF/A & Archiving", systemImage: "archivebox"),
        StudioSubCategoryDescriptor(id: "redact", titleKey: "Redact", systemImage: "eye.slash.fill"),
        StudioSubCategoryDescriptor(id: "compare", titleKey: "Compare", systemImage: "doc.on.doc.fill"),
        StudioSubCategoryDescriptor(id: "compress", titleKey: "Compress PDF", systemImage: "arrow.down.right.and.arrow.up.left"),
        StudioSubCategoryDescriptor(id: "forms", titleKey: "Forms", systemImage: "list.bullet.rectangle"),
        StudioSubCategoryDescriptor(id: "inspectSecurity", titleKey: "Inspect & Security", systemImage: "lock.shield"),
        StudioSubCategoryDescriptor(id: "normalizePageSizes", titleKey: "Normalize Page Sizes", systemImage: "arrow.up.right.and.arrow.down.left.rectangle"),
        StudioSubCategoryDescriptor(id: "slidePrintPrep", titleKey: "Slides & Print Prep", systemImage: "rectangle.grid.2x2")
    ]

    private static let imageSubCategories: [StudioSubCategoryDescriptor] = ImageToolboxSection.allCases.map {
        StudioSubCategoryDescriptor(id: $0.rawValue, titleKey: $0.rawValue, systemImage: $0.iconName)
    }

    private static let videoSubCategories: [StudioSubCategoryDescriptor] = VideoToolboxSection.allCases.map {
        StudioSubCategoryDescriptor(id: $0.rawValue, titleKey: $0.rawValue, systemImage: $0.iconName)
    }

    private static let audioSubCategories: [StudioSubCategoryDescriptor] = AudioToolboxSection.allCases
        .filter { $0 != .audioEditor }
        .map {
            StudioSubCategoryDescriptor(id: $0.rawValue, titleKey: $0.rawValue, systemImage: $0.iconName)
        }

    private static let utilitySubCategories: [StudioSubCategoryDescriptor] = UtilityWorkspaceTool.allCases.map {
        StudioSubCategoryDescriptor(id: $0.rawValue, titleKey: $0.rawValue, systemImage: $0.systemImage)
    }

    private static let presetsSubCategories: [StudioSubCategoryDescriptor] = PresetsWorkspaceSection.allCases.map {
        let icon: String
        switch $0 {
        case .presets:
            icon = "slider.horizontal.3"
        case .pipelines:
            icon = "point.3.connected.trianglepath.dotted"
        case .watchFolders:
            icon = "folder.badge.gearshape"
        }
        return StudioSubCategoryDescriptor(id: $0.rawValue, titleKey: $0.rawValue, systemImage: icon)
    }

    static func subCategories(for tab: AppNavigationTab) -> [StudioSubCategoryDescriptor] {
        switch tab {
        case .pdfToolbox:
            return pdfSubCategories
        case .imageToolbox:
            return imageSubCategories
        case .videoToolbox:
            return videoSubCategories
        case .audioWorkspace:
            return audioSubCategories
        case .utilities:
            return utilitySubCategories
        case .presets:
            return presetsSubCategories
        default:
            return []
        }
    }

    static func essentialSubCategoryIDs(for tab: AppNavigationTab) -> [String] {
        switch tab {
        case .pdfToolbox:
            return ["pageStudio", "merge", "splitRanges", "extract", "pdfToImages", "imagesToPDF", "ocr", "compress"]
        case .imageToolbox:
            return [
                ImageToolboxSection.convert.rawValue,
                ImageToolboxSection.adjustments.rawValue,
                ImageToolboxSection.crop.rawValue,
                ImageToolboxSection.resize.rawValue,
                ImageToolboxSection.compression.rawValue,
                ImageToolboxSection.backgroundRemoval.rawValue
            ]
        case .videoToolbox:
            return [
                VideoToolboxSection.compress.rawValue,
                VideoToolboxSection.trim.rawValue,
                VideoToolboxSection.merge.rawValue,
                VideoToolboxSection.gifWebP.rawValue,
                VideoToolboxSection.audioTrack.rawValue,
                VideoToolboxSection.subtitles.rawValue
            ]
        case .audioWorkspace:
            return [
                AudioToolboxSection.convert.rawValue,
                AudioToolboxSection.trim.rawValue,
                AudioToolboxSection.effects.rawValue
            ]
        case .utilities:
            return [
                UtilityWorkspaceTool.folderCleanup.rawValue,
                UtilityWorkspaceTool.duplicates.rawValue,
                UtilityWorkspaceTool.archiveAndText.rawValue
            ]
        case .presets:
            return [
                PresetsWorkspaceSection.presets.rawValue,
                PresetsWorkspaceSection.watchFolders.rawValue
            ]
        default:
            return []
        }
    }

    static func totalSubCategoryCount(for tab: AppNavigationTab) -> Int {
        subCategories(for: tab).count
    }

    private enum CodingKeys: String, CodingKey {
        case orderedTabIDs
        case hiddenTabIDs
        case hiddenSubCategoryIDs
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

    var hiddenSubCategoryIDs: [String: Set<String>] = [:] {
        didSet {
            let sanitized = Self.sanitizeHiddenSubCategories(hiddenSubCategoryIDs)
            if sanitized != hiddenSubCategoryIDs {
                hiddenSubCategoryIDs = sanitized
            }
        }
    }

    init(
        orderedTabIDs: [String] = SidebarConfiguration.defaultOrder,
        hiddenTabIDs: Set<String> = [],
        hiddenSubCategoryIDs: [String: Set<String>] = [:]
    ) {
        self.orderedTabIDs = Self.sanitizeOrder(orderedTabIDs)
        self.hiddenTabIDs = Self.sanitizeHidden(hiddenTabIDs)
        self.hiddenSubCategoryIDs = Self.sanitizeHiddenSubCategories(hiddenSubCategoryIDs)
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let rawOrder = try container.decodeIfPresent([String].self, forKey: .orderedTabIDs) ?? Self.defaultOrder
        let rawHidden = try container.decodeIfPresent(Set<String>.self, forKey: .hiddenTabIDs) ?? []
        let rawHiddenSubCategories = try container.decodeIfPresent([String: Set<String>].self, forKey: .hiddenSubCategoryIDs) ?? [:]
        self.init(
            orderedTabIDs: rawOrder,
            hiddenTabIDs: rawHidden,
            hiddenSubCategoryIDs: rawHiddenSubCategories
        )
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

    var isDefault: Bool {
        orderedTabIDs == Self.defaultTabOrderIDs && hiddenTabIDs.isEmpty && hiddenSubCategoryIDs.isEmpty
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

    // MARK: - Sub-Category Visibility Helpers

    static func visibleSubCategories(
        for tab: AppNavigationTab,
        hiddenMap: [String: Set<String>]
    ) -> [StudioSubCategoryDescriptor] {
        let all = subCategories(for: tab)
        guard !all.isEmpty else { return [] }
        let hidden = hiddenMap[tab.rawValue] ?? []
        let filtered = all.filter { !hidden.contains($0.id) }
        return filtered.isEmpty ? [all[0]] : filtered
    }

    static func visibleSubCategoryIDs(
        for tab: AppNavigationTab,
        hiddenMap: [String: Set<String>]
    ) -> [String] {
        visibleSubCategories(for: tab, hiddenMap: hiddenMap).map(\.id)
    }

    func visibleSubCategories(for tab: AppNavigationTab) -> [StudioSubCategoryDescriptor] {
        Self.visibleSubCategories(for: tab, hiddenMap: hiddenSubCategoryIDs)
    }

    func visibleSubCategoryIDs(for tab: AppNavigationTab) -> [String] {
        visibleSubCategories(for: tab).map(\.id)
    }

    func visibleSubCategoryCount(for tab: AppNavigationTab) -> Int {
        visibleSubCategories(for: tab).count
    }

    func areAllSubCategoriesVisible(for tab: AppNavigationTab) -> Bool {
        visibleSubCategoryCount(for: tab) == Self.totalSubCategoryCount(for: tab)
    }

    func isUsingEssentialSubCategories(for tab: AppNavigationTab) -> Bool {
        let allIDs = Set(Self.subCategories(for: tab).map(\.id))
        let essentialIDs = Set(Self.essentialSubCategoryIDs(for: tab)).intersection(allIDs)
        guard !allIDs.isEmpty, !essentialIDs.isEmpty else { return false }
        return Set(visibleSubCategoryIDs(for: tab)) == essentialIDs
    }

    func matchesProfile(_ profile: OnboardingWorkflowProfile) -> Bool {
        Set(visibleTabs) == profile.visibleTabs
    }

    func firstVisibleSubCategoryID(for tab: AppNavigationTab) -> String? {
        visibleSubCategories(for: tab).first?.id
    }

    func isSubCategoryVisible(_ subID: String, in tab: AppNavigationTab) -> Bool {
        let all = Self.subCategories(for: tab)
        guard all.contains(where: { $0.id == subID }) else { return false }
        let hidden = hiddenSubCategoryIDs[tab.rawValue] ?? []
        if !hidden.contains(subID) {
            return true
        }
        let anyVisible = all.contains { !hidden.contains($0.id) }
        return !anyVisible && all.first?.id == subID
    }

    func canHideSubCategory(_ subID: String, in tab: AppNavigationTab) -> Bool {
        let all = Self.subCategories(for: tab)
        guard all.contains(where: { $0.id == subID }) else { return false }
        if !isSubCategoryVisible(subID, in: tab) {
            return true
        }
        return visibleSubCategories(for: tab).count > 1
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

    mutating func setSubCategory(_ subID: String, in tab: AppNavigationTab, visible: Bool) {
        let all = Self.subCategories(for: tab)
        guard all.contains(where: { $0.id == subID }) else { return }
        var hidden = hiddenSubCategoryIDs[tab.rawValue] ?? []
        if visible {
            hidden.remove(subID)
        } else {
            guard canHideSubCategory(subID, in: tab) else { return }
            hidden.insert(subID)
        }
        if hidden.isEmpty {
            hiddenSubCategoryIDs.removeValue(forKey: tab.rawValue)
        } else {
            hiddenSubCategoryIDs[tab.rawValue] = hidden
        }
    }

    mutating func showAllSubCategories(for tab: AppNavigationTab) {
        hiddenSubCategoryIDs.removeValue(forKey: tab.rawValue)
    }

    mutating func applyEssentialSubCategories(for tab: AppNavigationTab) {
        let allIDs = Set(Self.subCategories(for: tab).map(\.id))
        guard !allIDs.isEmpty else { return }
        let essentialIDs = Set(Self.essentialSubCategoryIDs(for: tab))
        let hidden = allIDs.subtracting(essentialIDs)
        if hidden.isEmpty {
            hiddenSubCategoryIDs.removeValue(forKey: tab.rawValue)
        } else {
            hiddenSubCategoryIDs[tab.rawValue] = hidden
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
        hiddenSubCategoryIDs = [:]
    }

    func sanitized() -> SidebarConfiguration {
        SidebarConfiguration(
            orderedTabIDs: orderedTabIDs,
            hiddenTabIDs: hiddenTabIDs,
            hiddenSubCategoryIDs: hiddenSubCategoryIDs
        )
    }

    static func encodeHiddenSubCategoryIDs(_ dict: [String: Set<String>]) -> String {
        let sanitized = sanitizeHiddenSubCategories(dict)
        guard !sanitized.isEmpty else { return "{}" }
        let sortedArrays = sanitized.mapValues { $0.sorted() }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(sortedArrays),
              let string = String(data: data, encoding: .utf8) else {
            return "{}"
        }
        return string
    }

    static func decodeHiddenSubCategoryIDs(from json: String) -> [String: Set<String>] {
        let trimmed = json.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              trimmed != "{}",
              let data = trimmed.data(using: .utf8),
              let decoded = try? JSONDecoder().decode([String: [String]].self, from: data) else {
            return [:]
        }
        return sanitizeHiddenSubCategories(decoded.mapValues { Set($0) })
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

    private static func sanitizeHiddenSubCategories(_ raw: [String: Set<String>]) -> [String: Set<String>] {
        guard !raw.isEmpty else { return [:] }
        var result: [String: Set<String>] = [:]

        for (tabID, rawSubIDs) in raw {
            guard let tab = AppNavigationTab(rawValue: tabID) else { continue }
            let descriptors = subCategories(for: tab)
            guard !descriptors.isEmpty else { continue }

            let validIDs = Set(descriptors.map(\.id))
            var filtered = rawSubIDs.intersection(validIDs)
            if filtered.count >= descriptors.count, let firstID = descriptors.first?.id {
                filtered.remove(firstID)
            }
            if !filtered.isEmpty {
                result[tab.rawValue] = filtered
            }
        }

        return result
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

    var localizedCompactTitle: String {
        switch self {
        case .fullStudio:
            return String(localized: "All Tools")
        case .imagesAndPDF:
            return String(localized: "Images & PDF")
        case .videoAndAudio:
            return String(localized: "Video & Audio")
        case .lightweightConverter:
            return String(localized: "Lightweight")
        }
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
