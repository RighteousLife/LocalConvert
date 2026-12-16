import XCTest
import AppKit
import AVFoundation
import CoreGraphics
import ImageIO
import PDFKit
import SwiftUI
import UniformTypeIdentifiers
@testable import LocalConvert

private final class UnclampedAuditWindow: NSWindow {
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect {
        frameRect
    }
}

@MainActor
final class Milestone41FullVisualAuditTests: XCTestCase {

    enum AuditViewport: String, CaseIterable, Sendable {
        case s1Compact = "S1_compact"
        case s2SplitTall = "S2_split_tall"
        case s3Laptop13 = "S3_laptop13"
        case s4WideShort = "S4_wide_short"
        case s5Standard = "S5_standard"
        case s6Mbp16Full = "S6_mbp16_full"
        case s7ExternalQHD = "S7_external_qhd"
        case s8Ultrawide = "S8_ultrawide"

        var size: CGSize {
            switch self {
            case .s1Compact: return CGSize(width: 820, height: 580)
            case .s2SplitTall: return CGSize(width: 820, height: 1020)
            case .s3Laptop13: return CGSize(width: 1024, height: 700)
            case .s4WideShort: return CGSize(width: 1440, height: 640)
            case .s5Standard: return CGSize(width: 1280, height: 840)
            case .s6Mbp16Full: return CGSize(width: 1728, height: 1080)
            case .s7ExternalQHD: return CGSize(width: 2560, height: 1380)
            case .s8Ultrawide: return CGSize(width: 3000, height: 1200)
            }
        }

        static let tier2Breakpoints: [AuditViewport] = [
            .s1Compact, .s3Laptop13, .s5Standard, .s6Mbp16Full
        ]

        static let localeBreakpoints: [AuditViewport] = [
            .s1Compact, .s3Laptop13, .s5Standard
        ]
    }

    struct AuditManifestEntry: Codable {
        let partition: String
        let filename: String
        let viewport: String
        let requestedWidth: Int
        let requestedHeight: Int
        let pixelWidth: Int
        let pixelHeight: Int
        let locale: String
        let appearance: String
        let state: String
    }

    struct AuditManifest: Codable {
        let generatedAt: String
        let totalCaptures: Int
        let entries: [AuditManifestEntry]
    }

    private var sandbox: TestSandbox!
    private var previousAppState: AppState?
    private var manifestEntries: [AuditManifestEntry] = []

    override func setUp() async throws {
        continueAfterFailure = false
        previousAppState = AppState.shared
        sandbox = try TestSandbox(runID: "M41-\(UUID().uuidString)")
        AppStoragePaths.setTestOverrides(
            sandboxRoot: sandbox.rootURL,
            defaultsSuiteName: sandbox.userDefaultsSuiteName
        )
        OutputReservationCoordinator.clearReservedOutputURLs()
        SettingsNavigationCoordinator.shared.requestedTab = nil
        SettingsNavigationCoordinator.shared.requestedSectionID = nil
        SettingsNavigationCoordinator.shared.diagnosticsExportPromptRequested = false
        manifestEntries = []
    }

    override func tearDown() async throws {
        SettingsNavigationCoordinator.shared.requestedTab = nil
        SettingsNavigationCoordinator.shared.requestedSectionID = nil
        SettingsNavigationCoordinator.shared.diagnosticsExportPromptRequested = false
        OutputReservationCoordinator.clearReservedOutputURLs()
        AppStoragePaths.clearTestOverrides()
        AppState.shared = previousAppState
        if let sandbox {
            if case .failure(let error) = sandbox.cleanup() {
                XCTFail("TestSandbox cleanup failed: \(error.localizedDescription)")
            }
        }
        sandbox = nil
        previousAppState = nil
    }

    // MARK: - Smoke Test (Always Runs, Zero Disk Side Effects)

    func testViewportMatrixAndCoverageInventoriesMatchCompleteAppSurface() {
        XCTAssertEqual(AuditViewport.allCases.count, 8)
        XCTAssertEqual(AuditViewport.s7ExternalQHD.size, CGSize(width: 2560, height: 1380))
        XCTAssertEqual(AuditViewport.s8Ultrawide.size, CGSize(width: 3000, height: 1200))
        XCTAssertEqual(SettingsTabSelection.allCases.count, 5)
        XCTAssertEqual(AppNavigationTab.sidebarTabs.count, 14)
        XCTAssertEqual(SidebarConfiguration.subCategories(for: .pdfToolbox).count, 22)
        XCTAssertEqual(ImageToolboxSection.allCases.count, 14)
        XCTAssertEqual(VideoToolboxSection.allCases.count, 11)
        XCTAssertEqual(AudioToolboxSection.allCases.filter { $0 != .audioEditor }.count, 6)
        XCTAssertEqual(UtilityWorkspaceTool.allCases.count, 5)
        XCTAssertEqual(PresetsWorkspaceSection.allCases.count, 3)

        let window = UnclampedAuditWindow(
            contentRect: NSRect(origin: .zero, size: AuditViewport.s8Ultrawide.size),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        defer {
            window.orderOut(nil)
            window.close()
        }
        XCTAssertEqual(window.frame.size, AuditViewport.s8Ultrawide.size)
    }

    // MARK: - Full 8-Viewport Visual Audit Capture (Env-Gated)

    func testCaptureFull8ViewportVisualAuditWhenRequested() async throws {
        guard let outputRootPath = ProcessInfo.processInfo.environment["LOCALCONVERT_VISUAL_AUDIT_DIR"],
              !outputRootPath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return
        }

        let rootDir = URL(fileURLWithPath: outputRootPath, isDirectory: true)
        try FileManager.default.createDirectory(at: rootDir, withIntermediateDirectories: true)

        let fixtures = try await createFixtures()
        let appState = makeIsolatedAppState()
        let emptyAppState = makeIsolatedAppState()

        // Seed populated states for Convert, Jobs, History, Presets/Watch Folders, Metadata, Studios, Changes
        try await populateState(appState, fixtures: fixtures)
        await MetadataManager.shared.load(url: fixtures.jpgURL)

        // Ensure standard initial defaults for Dark EN capture
        AppSettings.shared.appearanceMode = .dark

        let rawPartitions = ProcessInfo.processInfo.environment["LOCALCONVERT_VISUAL_AUDIT_PARTITIONS"] ?? ""
        let selectedPartitions: Set<String> = {
            let trimmed = rawPartitions.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty {
                return ["1", "2", "3", "4", "5", "6"]
            }
            return Set(trimmed.split(separator: ",").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) })
        }()

        // Partition 1 — Settings & Overlays
        if selectedPartitions.contains("1") {
            try capturePartition1SettingsAndOverlays(rootDir: rootDir, appState: appState, fixtures: fixtures)
        }

        // Partition 2 — Core Workspaces
        if selectedPartitions.contains("2") {
            try capturePartition2CoreWorkspaces(rootDir: rootDir, appState: appState, emptyAppState: emptyAppState, fixtures: fixtures)
        }

        // Partition 3 — PDF Toolbox (all 22 tools)
        if selectedPartitions.contains("3") {
            try capturePartition3PDFToolbox(rootDir: rootDir, appState: appState, fixtures: fixtures)
        }

        // Partition 4 — Image Toolbox (all 14 tools)
        if selectedPartitions.contains("4") {
            try capturePartition4ImageToolbox(rootDir: rootDir, appState: appState, fixtures: fixtures)
        }

        // Partition 5 — Video & Audio
        if selectedPartitions.contains("5") {
            try capturePartition5VideoAndAudio(rootDir: rootDir, appState: appState, fixtures: fixtures)
        }

        // Partition 6 — Utilities, Viewers, Light Mode & Turkish (tr)
        if selectedPartitions.contains("6") {
            try capturePartition6UtilitiesViewersLightTR(rootDir: rootDir, appState: appState, emptyAppState: emptyAppState, fixtures: fixtures)
        }

        // Write manifest.json and assert S7/S8 true pixel dimensions
        let manifest = AuditManifest(
            generatedAt: ISO8601DateFormatter().string(from: Date()),
            totalCaptures: manifestEntries.count,
            entries: manifestEntries
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let manifestData = try encoder.encode(manifest)
        try manifestData.write(to: rootDir.appendingPathComponent("manifest.json"), options: .atomic)

        let s7Entries = manifestEntries.filter { $0.viewport == AuditViewport.s7ExternalQHD.rawValue }
        let s8Entries = manifestEntries.filter { $0.viewport == AuditViewport.s8Ultrawide.rawValue }
        XCTAssertFalse(s7Entries.isEmpty)
        XCTAssertFalse(s8Entries.isEmpty)
        XCTAssertTrue(s7Entries.allSatisfy { $0.pixelWidth == $0.requestedWidth && $0.pixelHeight == $0.requestedHeight })
        XCTAssertTrue(s7Entries.contains { $0.pixelWidth == 2560 && $0.pixelHeight == 1380 })
        XCTAssertTrue(s8Entries.allSatisfy { $0.pixelWidth == $0.requestedWidth && $0.pixelHeight == $0.requestedHeight })
        XCTAssertTrue(s8Entries.contains { $0.pixelWidth == 3000 && $0.pixelHeight == 1200 })
    }

    // MARK: - Partition 1: Settings & Overlays

    private func capturePartition1SettingsAndOverlays(
        rootDir: URL,
        appState: AppState,
        fixtures: AuditFixtures
    ) throws {
        let part = "01_settings_and_overlays"
        appState.selectedTab = .settings

        // 1A. All 5 Settings tabs across all 8 viewports S1-S8
        for tab in SettingsTabSelection.allCases {
            for vp in AuditViewport.allCases {
                try captureContentView(
                    appState: appState,
                    tab: .settings,
                    settingsTab: tab,
                    size: vp.size,
                    viewportName: vp.rawValue,
                    partition: part,
                    filename: "settings_\(tab.rawValue.lowercased())_\(vp.rawValue).png",
                    state: "settings_\(tab.rawValue)"
                )
            }
            // Full-height capture at S5 width so below-the-fold sections are 100% visible
            try captureView(
                SettingsView(initialTab: tab)
                    .environmentObject(appState),
                size: CGSize(width: 1280, height: 2000),
                viewportName: "S5_tall_full",
                partition: part,
                filename: "settings_\(tab.rawValue.lowercased())_fullheight.png",
                state: "settings_\(tab.rawValue)_fullheight"
            )
        }

        // 1B. Settings -> General with ALL 6 studio sub-category trays expanded
        let expandedSection = FormOrScrollWrapper {
            SidebarCustomizationSettingsSection(
                configuration: .constant(SidebarConfiguration()),
                initialExpandedTabs: Set(SidebarConfiguration.multiSectionStudioTabs)
            )
        }
        for (vp, height): (AuditViewport, CGFloat) in [
            (.s1Compact, 2900), (.s3Laptop13, 2900), (.s5Standard, 2200), (.s7ExternalQHD, 2200)
        ] {
            let detailWidth = max(580, vp.size.width - AppTheme.Layout.mainSidebarIdeal)
            try captureView(
                expandedSection,
                size: CGSize(width: detailWidth, height: height),
                viewportName: vp.rawValue,
                partition: part,
                filename: "settings_all_trays_expanded_\(vp.rawValue).png",
                state: "all_6_trays_expanded"
            )
        }

        // 1C. Sidebar-Collapsed Settings
        for vp in [AuditViewport.s1Compact, .s5Standard, .s7ExternalQHD] {
            SettingsNavigationCoordinator.shared.navigate(to: .general, sectionID: nil)
            try captureView(
                ContentView(initialColumnVisibility: .detailOnly)
                    .environmentObject(appState),
                size: vp.size,
                viewportName: vp.rawValue,
                partition: part,
                filename: "settings_sidebar_collapsed_\(vp.rawValue).png",
                state: "sidebar_collapsed"
            )
        }

        // 1D. Settings Live Search: active results + empty no-results state
        for vp in [AuditViewport.s1Compact, .s3Laptop13, .s5Standard, .s7ExternalQHD] {
            let detailWidth = vp.size.width - AppTheme.Layout.mainSidebarIdeal
            let detailSize = CGSize(width: detailWidth, height: vp.size.height - 40)
            try captureView(
                SettingsView(initialTab: .general, initialSearchQuery: "office")
                    .environmentObject(appState),
                size: detailSize,
                viewportName: vp.rawValue,
                partition: part,
                filename: "settings_search_results_\(vp.rawValue).png",
                state: "search_results_office"
            )
            try captureView(
                SettingsView(initialTab: .general, initialSearchQuery: "zzzz_no_match")
                    .environmentObject(appState),
                size: detailSize,
                viewportName: vp.rawValue,
                partition: part,
                filename: "settings_search_empty_\(vp.rawValue).png",
                state: "search_no_results"
            )
        }

        // 1E. CommandPalette empty, active, and no-results
        for (suffix, query) in [("empty", ""), ("results", "pdf"), ("no_results", "zzzz_no_match")] {
            try captureView(
                CommandPaletteView(controller: CommandPaletteController(isPresented: true), initialQuery: query)
                    .environmentObject(appState),
                size: CGSize(width: 900, height: 640),
                viewportName: AuditViewport.s5Standard.rawValue,
                partition: part,
                filename: "command_palette_\(suffix).png",
                state: "command_palette_\(suffix)"
            )
        }

        // 1F. Overlays: Onboarding, MenuBarDropPopover, DropShelf, KeyboardShortcuts, MenuBar
        try captureView(
            OnboardingWelcomeSheetView(controller: OnboardingController()),
            size: CGSize(width: 640, height: 480),
            viewportName: "overlay",
            partition: part,
            filename: "overlay_onboarding.png",
            state: "onboarding"
        )

        let dropSession = MenuBarDropSession()
        _ = dropSession.stageDroppedURLs(
            [fixtures.pngURL],
            presets: PresetManager.shared.presets,
            pipelines: PipelineManager.shared.pipelines
        )
        try captureView(
            MenuBarDropPopoverView(
                session: dropSession,
                onSelectPreset: { _ in },
                onSelectPipeline: { _ in },
                onOpenInConvertTab: {},
                onCancel: {}
            ),
            size: CGSize(width: 380, height: 440),
            viewportName: "overlay",
            partition: part,
            filename: "overlay_menubar_drop_popover.png",
            state: "menubar_drop_popover"
        )
        try captureView(
            DropShelfView(controller: DropShelfPanelController.shared, appState: appState),
            size: CGSize(width: 380, height: 460),
            viewportName: "overlay",
            partition: part,
            filename: "overlay_drop_shelf.png",
            state: "drop_shelf"
        )
        try captureView(
            KeyboardShortcutsSheetView(controller: KeyboardShortcutsSheetController(), isEmbeddedInWorkspace: false),
            size: CGSize(width: 720, height: 560),
            viewportName: "overlay",
            partition: part,
            filename: "overlay_keyboard_shortcuts.png",
            state: "keyboard_shortcuts"
        )
        try captureView(
            VStack(alignment: .leading, spacing: 6) {
                MenuBarView(appState: appState, dropSession: dropSession)
            }
            .padding(14)
            .background(AppTheme.Colors.cardBackground),
            size: CGSize(width: 340, height: 540),
            viewportName: "overlay",
            partition: part,
            filename: "overlay_menubar_menu.png",
            state: "menubar_view"
        )
    }

    // MARK: - Partition 2: Core Workspaces

    private func capturePartition2CoreWorkspaces(
        rootDir: URL,
        appState: AppState,
        emptyAppState: AppState,
        fixtures: AuditFixtures
    ) throws {
        let part = "02_core_workspaces"

        // Convert (Loaded across S1-S8 + Empty + Sidebar-Collapsed + Sub-sheets)
        for vp in AuditViewport.allCases {
            try captureContentView(
                appState: appState,
                tab: .convert,
                size: vp.size,
                viewportName: vp.rawValue,
                partition: part,
                filename: "convert_loaded_\(vp.rawValue).png",
                state: "convert_loaded"
            )
        }
        for vp in [AuditViewport.s1Compact, .s5Standard, .s7ExternalQHD] {
            try captureContentView(
                appState: emptyAppState,
                tab: .convert,
                size: vp.size,
                viewportName: vp.rawValue,
                partition: part,
                filename: "convert_empty_\(vp.rawValue).png",
                state: "convert_empty"
            )
            appState.selectedTab = .convert
            try captureView(
                ContentView(initialColumnVisibility: .detailOnly)
                    .environmentObject(appState),
                size: vp.size,
                viewportName: vp.rawValue,
                partition: part,
                filename: "convert_sidebar_collapsed_\(vp.rawValue).png",
                state: "convert_sidebar_collapsed"
            )
        }

        appState.dropFeedbackText = "Added 5 files to queue"
        try captureContentView(
            appState: appState,
            tab: .convert,
            size: AuditViewport.s5Standard.size,
            viewportName: AuditViewport.s5Standard.rawValue,
            partition: part,
            filename: "convert_toast_\(AuditViewport.s5Standard.rawValue).png",
            state: "convert_toast"
        )
        appState.dropFeedbackText = nil

        if let firstImage = appState.droppedFiles.first(where: { $0.detectedFormat?.category == .image }) {
            try captureView(
                FileOptionsView(
                    options: .constant(firstImage.options),
                    descriptors: firstImage.optionDescriptors,
                    fileName: firstImage.fileName,
                    inputFormat: firstImage.detectedFormat,
                    outputFormat: firstImage.selectedOutputFormat,
                    fileSizeBytes: firstImage.fileSize
                )
                .padding()
                .background(AppTheme.Colors.workspaceBackground),
                size: CGSize(width: 560, height: 520),
                viewportName: AuditViewport.s5Standard.rawValue,
                partition: part,
                filename: "convert_file_options.png",
                state: "file_options"
            )
            try captureView(
                ImageOptimizationSectionView(
                    options: .constant(firstImage.options),
                    isImageTarget: true,
                    descriptors: firstImage.optionDescriptors,
                    inputFormat: .png,
                    outputFormat: .webp
                )
                .padding()
                .background(AppTheme.Colors.workspaceBackground),
                size: CGSize(width: 560, height: 520),
                viewportName: AuditViewport.s5Standard.rawValue,
                partition: part,
                filename: "convert_image_optimization.png",
                state: "image_optimization"
            )
        }

        try captureView(
            BatchRenamerSheetView(controller: BatchRenamerSheetController())
                .environmentObject(appState),
            size: CGSize(width: 820, height: 580),
            viewportName: AuditViewport.s1Compact.rawValue,
            partition: part,
            filename: "convert_batch_renamer.png",
            state: "batch_renamer"
        )

        // Jobs (Populated across S1-S8 + Empty)
        for vp in AuditViewport.allCases {
            try captureContentView(
                appState: appState,
                tab: .jobs,
                size: vp.size,
                viewportName: vp.rawValue,
                partition: part,
                filename: "jobs_populated_\(vp.rawValue).png",
                state: "jobs_populated"
            )
        }
        for vp in [AuditViewport.s1Compact, .s5Standard] {
            try captureContentView(
                appState: emptyAppState,
                tab: .jobs,
                size: vp.size,
                viewportName: vp.rawValue,
                partition: part,
                filename: "jobs_empty_\(vp.rawValue).png",
                state: "jobs_empty"
            )
        }

        // History (Populated across S1-S8 + Empty)
        for vp in AuditViewport.allCases {
            try captureContentView(
                appState: appState,
                tab: .history,
                size: vp.size,
                viewportName: vp.rawValue,
                partition: part,
                filename: "history_populated_\(vp.rawValue).png",
                state: "history_populated"
            )
        }
        for vp in [AuditViewport.s1Compact, .s5Standard] {
            try captureContentView(
                appState: emptyAppState,
                tab: .history,
                size: vp.size,
                viewportName: vp.rawValue,
                partition: part,
                filename: "history_empty_\(vp.rawValue).png",
                state: "history_empty"
            )
        }

        // Presets (Presets, Pipelines, Watch Folders across S1-S8 + PresetEditView)
        for section in PresetsWorkspaceSection.allCases {
            let slug = section.rawValue.lowercased().replacingOccurrences(of: " ", with: "_")
            for vp in AuditViewport.allCases {
                PresetManager.shared.requestedSection = section
                try captureContentView(
                    appState: appState,
                    tab: .presets,
                    size: vp.size,
                    viewportName: vp.rawValue,
                    partition: part,
                    filename: "presets_\(slug)_\(vp.rawValue).png",
                    state: "presets_\(slug)"
                )
            }
        }
        try captureView(
            PresetEditView(preset: PresetManager.shared.presets.first),
            size: CGSize(width: 600, height: 640),
            viewportName: AuditViewport.s5Standard.rawValue,
            partition: part,
            filename: "presets_edit_sheet.png",
            state: "preset_edit"
        )

        // Metadata (Loaded across S1-S8 + Empty + BatchMetadataEditor + ArtworkEditor)
        for vp in AuditViewport.allCases {
            try captureContentView(
                appState: appState,
                tab: .metadata,
                size: vp.size,
                viewportName: vp.rawValue,
                partition: part,
                filename: "metadata_loaded_\(vp.rawValue).png",
                state: "metadata_loaded"
            )
        }
        for vp in [AuditViewport.s1Compact, .s5Standard] {
            try captureView(
                MetadataView(metadataManager: MetadataManager())
                    .environmentObject(emptyAppState),
                size: CGSize(width: vp.size.width - AppTheme.Layout.mainSidebarIdeal, height: vp.size.height),
                viewportName: vp.rawValue,
                partition: part,
                filename: "metadata_empty_\(vp.rawValue).png",
                state: "metadata_empty"
            )
            try captureView(
                BatchMetadataEditorSectionView(urls: .constant([fixtures.jpgURL]))
                    .environmentObject(appState)
                    .background(AppTheme.Colors.workspaceBackground),
                size: CGSize(width: vp.size.width - AppTheme.Layout.mainSidebarIdeal, height: vp.size.height),
                viewportName: vp.rawValue,
                partition: part,
                filename: "metadata_batch_editor_\(vp.rawValue).png",
                state: "metadata_batch_editor"
            )
        }
        try captureView(
            ArtworkEditorView(artwork: nil, isWritable: true, onArtworkChanged: { _ in })
                .padding()
                .background(AppTheme.Colors.workspaceBackground),
            size: CGSize(width: 520, height: 220),
            viewportName: AuditViewport.s5Standard.rawValue,
            partition: part,
            filename: "metadata_artwork_editor.png",
            state: "metadata_artwork_editor"
        )
    }

    // MARK: - Partition 3: PDF Toolbox (All 22 Sub-Categories)

    private func capturePartition3PDFToolbox(
        rootDir: URL,
        appState: AppState,
        fixtures: AuditFixtures
    ) throws {
        let part = "03_pdf_toolbox"
        let primaryPDFOps = ["pageStudio", "compress", "slidePrintPrep", "annotate", "inspectSecurity"]
        let allPDFOps = SidebarConfiguration.subCategories(for: .pdfToolbox).map(\.id)
        let secondaryPDFOps = allPDFOps.filter { !primaryPDFOps.contains($0) }

        for op in primaryPDFOps {
            appState.pdfToolboxStore.selectedOperation = op
            for vp in AuditViewport.allCases {
                try captureContentView(
                    appState: appState,
                    tab: .pdfToolbox,
                    size: vp.size,
                    viewportName: vp.rawValue,
                    partition: part,
                    filename: "pdf_\(op)_\(vp.rawValue).png",
                    state: "pdf_\(op)"
                )
            }
        }

        for op in secondaryPDFOps {
            appState.pdfToolboxStore.selectedOperation = op
            for vp in AuditViewport.tier2Breakpoints {
                try captureContentView(
                    appState: appState,
                    tab: .pdfToolbox,
                    size: vp.size,
                    viewportName: vp.rawValue,
                    partition: part,
                    filename: "pdf_\(op)_\(vp.rawValue).png",
                    state: "pdf_\(op)"
                )
            }
        }

        // Tall scroll captures for Compress and Slide Print Prep
        for op in ["compress", "slidePrintPrep"] {
            appState.pdfToolboxStore.selectedOperation = op
            try captureContentView(
                appState: appState,
                tab: .pdfToolbox,
                size: CGSize(width: 1280, height: 1500),
                viewportName: "S5_tall_full",
                partition: part,
                filename: "pdf_\(op)_fullheight.png",
                state: "pdf_\(op)_fullheight"
            )
        }
    }

    // MARK: - Partition 4: Image Toolbox (All 14 Sub-Categories + Sheets)

    private func capturePartition4ImageToolbox(
        rootDir: URL,
        appState: AppState,
        fixtures: AuditFixtures
    ) throws {
        let part = "04_image_toolbox"
        let primarySections: [ImageToolboxSection] = [.targetSize, .resize, .watermark, .crop, .backgroundRemoval]
        let secondarySections = ImageToolboxSection.allCases.filter { !primarySections.contains($0) }

        for section in primarySections {
            let slug = slugify(section.rawValue)
            appState.imageToolboxStore.selectedSection = section
            for vp in AuditViewport.allCases {
                try captureContentView(
                    appState: appState,
                    tab: .imageToolbox,
                    size: vp.size,
                    viewportName: vp.rawValue,
                    partition: part,
                    filename: "image_\(slug)_\(vp.rawValue).png",
                    state: "image_\(slug)"
                )
            }
        }

        for section in secondarySections {
            let slug = slugify(section.rawValue)
            appState.imageToolboxStore.selectedSection = section
            for vp in AuditViewport.tier2Breakpoints {
                try captureContentView(
                    appState: appState,
                    tab: .imageToolbox,
                    size: vp.size,
                    viewportName: vp.rawValue,
                    partition: part,
                    filename: "image_\(slug)_\(vp.rawValue).png",
                    state: "image_\(slug)"
                )
            }
        }

        let compareItem = BeforeAfterComparisonItem(
            id: UUID(),
            fileName: fixtures.pngURL.lastPathComponent,
            inputURL: fixtures.pngURL,
            outputURL: fixtures.webpURL,
            inputFormat: .png,
            outputFormat: .webp,
            inputBytes: 24_000,
            outputBytes: 9_600,
            sizeDelta: nil
        )
        for vp in [AuditViewport.s1Compact, .s5Standard] {
            try captureView(
                ScreenshotFramingSheetView(initialURL: fixtures.pngURL),
                size: vp.size,
                viewportName: vp.rawValue,
                partition: part,
                filename: "image_screenshot_framing_\(vp.rawValue).png",
                state: "screenshot_framing"
            )
            try captureView(
                QuickLookAndCompareView(item: compareItem),
                size: vp.size,
                viewportName: vp.rawValue,
                partition: part,
                filename: "image_quicklook_compare_\(vp.rawValue).png",
                state: "quicklook_compare"
            )
        }
    }

    // MARK: - Partition 5: Video & Audio

    private func capturePartition5VideoAndAudio(
        rootDir: URL,
        appState: AppState,
        fixtures: AuditFixtures
    ) throws {
        let part = "05_video_and_audio"
        let primaryVideo: [VideoToolboxSection] = [.compress, .jumpCut, .autoReframe, .split, .speed, .subtitles]
        let secondaryVideo = VideoToolboxSection.allCases.filter { !primaryVideo.contains($0) }

        for section in primaryVideo {
            let slug = slugify(section.rawValue)
            appState.videoToolboxStore.selectedSection = section
            for vp in AuditViewport.allCases {
                try captureContentView(
                    appState: appState,
                    tab: .videoToolbox,
                    size: vp.size,
                    viewportName: vp.rawValue,
                    partition: part,
                    filename: "video_\(slug)_\(vp.rawValue).png",
                    state: "video_\(slug)"
                )
            }
        }

        for section in secondaryVideo {
            let slug = slugify(section.rawValue)
            appState.videoToolboxStore.selectedSection = section
            for vp in AuditViewport.tier2Breakpoints {
                try captureContentView(
                    appState: appState,
                    tab: .videoToolbox,
                    size: vp.size,
                    viewportName: vp.rawValue,
                    partition: part,
                    filename: "video_\(slug)_\(vp.rawValue).png",
                    state: "video_\(slug)"
                )
            }
        }

        // Audio Workspace shell across all 8 viewports
        appState.audioWorkspace.activeMode = .library
        for vp in AuditViewport.allCases {
            try captureContentView(
                appState: appState,
                tab: .audioWorkspace,
                size: vp.size,
                viewportName: vp.rawValue,
                partition: part,
                filename: "audio_workspace_library_\(vp.rawValue).png",
                state: "audio_workspace_library"
            )
        }

        // All 6 Audio Toolbox sub-categories inside Audio Workspace Tools mode
        appState.audioWorkspace.activeMode = .audioTools
        for section in AudioToolboxSection.allCases where section != .audioEditor {
            let slug = slugify(section.rawValue)
            appState.audioToolboxStore.selectedSection = section
            for vp in AuditViewport.tier2Breakpoints {
                try captureContentView(
                    appState: appState,
                    tab: .audioWorkspace,
                    size: vp.size,
                    viewportName: vp.rawValue,
                    partition: part,
                    filename: "audio_tool_\(slug)_\(vp.rawValue).png",
                    state: "audio_tool_\(slug)"
                )
            }
        }
    }

    // MARK: - Partition 6: Utilities, Viewers, Light Mode & Turkish (tr)

    private func capturePartition6UtilitiesViewersLightTR(
        rootDir: URL,
        appState: AppState,
        emptyAppState: AppState,
        fixtures: AuditFixtures
    ) throws {
        let part = "06_utilities_viewers_light_tr"

        // Reduce File Size (loaded across S1-S8 + empty)
        ReduceFileSizeSheetController.shared.initialFileURLs = [fixtures.pdfURL, fixtures.pngURL]
        for vp in AuditViewport.allCases {
            try captureContentView(
                appState: appState,
                tab: .reduceFileSize,
                size: vp.size,
                viewportName: vp.rawValue,
                partition: part,
                filename: "reduce_filesize_loaded_\(vp.rawValue).png",
                state: "reduce_filesize_loaded"
            )
        }
        ReduceFileSizeSheetController.shared.initialFileURLs = []
        for vp in [AuditViewport.s1Compact, .s5Standard] {
            try captureContentView(
                appState: emptyAppState,
                tab: .reduceFileSize,
                size: vp.size,
                viewportName: vp.rawValue,
                partition: part,
                filename: "reduce_filesize_empty_\(vp.rawValue).png",
                state: "reduce_filesize_empty"
            )
        }

        // Tools & Utilities, Capture & Media, Changes (EditingHistoryView) across S1-S8
        for vp in AuditViewport.allCases {
            try captureContentView(
                appState: appState,
                tab: .utilities,
                size: vp.size,
                viewportName: vp.rawValue,
                partition: part,
                filename: "utilities_\(vp.rawValue).png",
                state: "utilities"
            )
            try captureContentView(
                appState: appState,
                tab: .captureAndMedia,
                size: vp.size,
                viewportName: vp.rawValue,
                partition: part,
                filename: "capture_media_\(vp.rawValue).png",
                state: "capture_media"
            )
            try captureContentView(
                appState: appState,
                tab: .changes,
                size: vp.size,
                viewportName: vp.rawValue,
                partition: part,
                filename: "changes_populated_\(vp.rawValue).png",
                state: "changes_populated"
            )
        }
        for vp in [AuditViewport.s1Compact, .s5Standard] {
            try captureContentView(
                appState: emptyAppState,
                tab: .changes,
                size: vp.size,
                viewportName: vp.rawValue,
                partition: part,
                filename: "changes_empty_\(vp.rawValue).png",
                state: "changes_empty"
            )
        }

        // Utility sheets at S1, S3, S5, S6
        for vp in AuditViewport.tier2Breakpoints {
            try captureView(
                DuplicateFinderSheetView(controller: DuplicateFinderSheetController(), isEmbeddedInWorkspace: false),
                size: vp.size,
                viewportName: vp.rawValue,
                partition: part,
                filename: "sheet_duplicate_finder_\(vp.rawValue).png",
                state: "duplicate_finder"
            )
            try captureView(
                FolderSpaceAnalyzerSheetView(controller: FolderSpaceAnalyzerSheetController(), isEmbeddedInWorkspace: false),
                size: vp.size,
                viewportName: vp.rawValue,
                partition: part,
                filename: "sheet_folder_analyzer_\(vp.rawValue).png",
                state: "folder_analyzer"
            )
            try captureView(
                QuickQRGeneratorSheetView(controller: QuickQRGeneratorController(), isEmbeddedInWorkspace: false),
                size: vp.size,
                viewportName: vp.rawValue,
                partition: part,
                filename: "sheet_qr_generator_\(vp.rawValue).png",
                state: "qr_generator"
            )
            try captureView(
                TextAndArchiveUtilitySheetView(controller: TextAndArchiveUtilityController(), isEmbeddedInWorkspace: false),
                size: vp.size,
                viewportName: vp.rawValue,
                partition: part,
                filename: "sheet_text_archive_\(vp.rawValue).png",
                state: "text_archive"
            )

            // Media Viewer Photo & Video modes
            appState.activeMediaViewerURL = fixtures.pngURL
            try captureView(
                MediaViewerSheetView().environmentObject(appState),
                size: vp.size,
                viewportName: vp.rawValue,
                partition: part,
                filename: "mediaviewer_photo_\(vp.rawValue).png",
                state: "mediaviewer_photo"
            )
            appState.activeMediaViewerURL = fixtures.mp4URL
            try captureView(
                MediaViewerSheetView().environmentObject(appState),
                size: vp.size,
                viewportName: vp.rawValue,
                partition: part,
                filename: "mediaviewer_video_\(vp.rawValue).png",
                state: "mediaviewer_video"
            )
        }
        appState.activeMediaViewerURL = nil

        // Light Mode EN & Dark Mode TR across Settings (all 5 tabs), Convert, PDF, Image, Video, Audio
        for (modeLabel, localeID, appearanceMode, nsApp): (String, String, AppearanceMode, NSAppearance.Name) in [
            ("light_en", "en", .light, .aqua),
            ("dark_tr", "tr", .dark, .darkAqua)
        ] {
            AppSettings.shared.appearanceMode = appearanceMode
            for vp in AuditViewport.localeBreakpoints {
                for sTab in SettingsTabSelection.allCases {
                    try captureContentView(
                        appState: appState,
                        tab: .settings,
                        settingsTab: sTab,
                        size: vp.size,
                        viewportName: vp.rawValue,
                        partition: part,
                        filename: "\(modeLabel)_settings_\(sTab.rawValue.lowercased())_\(vp.rawValue).png",
                        localeID: localeID,
                        appearanceName: nsApp,
                        state: "\(modeLabel)_settings_\(sTab.rawValue)"
                    )
                }

                try captureContentView(
                    appState: appState,
                    tab: .convert,
                    size: vp.size,
                    viewportName: vp.rawValue,
                    partition: part,
                    filename: "\(modeLabel)_convert_\(vp.rawValue).png",
                    localeID: localeID,
                    appearanceName: nsApp,
                    state: "\(modeLabel)_convert"
                )
                appState.pdfToolboxStore.selectedOperation = "compress"
                try captureContentView(
                    appState: appState,
                    tab: .pdfToolbox,
                    size: vp.size,
                    viewportName: vp.rawValue,
                    partition: part,
                    filename: "\(modeLabel)_pdf_\(vp.rawValue).png",
                    localeID: localeID,
                    appearanceName: nsApp,
                    state: "\(modeLabel)_pdf"
                )
                appState.imageToolboxStore.selectedSection = .resize
                try captureContentView(
                    appState: appState,
                    tab: .imageToolbox,
                    size: vp.size,
                    viewportName: vp.rawValue,
                    partition: part,
                    filename: "\(modeLabel)_image_\(vp.rawValue).png",
                    localeID: localeID,
                    appearanceName: nsApp,
                    state: "\(modeLabel)_image"
                )
                appState.videoToolboxStore.selectedSection = .compress
                try captureContentView(
                    appState: appState,
                    tab: .videoToolbox,
                    size: vp.size,
                    viewportName: vp.rawValue,
                    partition: part,
                    filename: "\(modeLabel)_video_\(vp.rawValue).png",
                    localeID: localeID,
                    appearanceName: nsApp,
                    state: "\(modeLabel)_video"
                )
                appState.audioWorkspace.activeMode = .audioTools
                appState.audioToolboxStore.selectedSection = .convert
                try captureContentView(
                    appState: appState,
                    tab: .audioWorkspace,
                    size: vp.size,
                    viewportName: vp.rawValue,
                    partition: part,
                    filename: "\(modeLabel)_audio_\(vp.rawValue).png",
                    localeID: localeID,
                    appearanceName: nsApp,
                    state: "\(modeLabel)_audio"
                )
            }
        }
        AppSettings.shared.appearanceMode = .dark
    }

    // MARK: - Capture Engine

    private func captureContentView(
        appState: AppState,
        tab: AppNavigationTab,
        settingsTab: SettingsTabSelection? = nil,
        size: CGSize,
        viewportName: String,
        partition: String,
        filename: String,
        localeID: String = "en",
        appearanceName: NSAppearance.Name = .darkAqua,
        state: String
    ) throws {
        if let settingsTab {
            SettingsNavigationCoordinator.shared.navigate(to: settingsTab, sectionID: nil)
        }
        appState.selectedTab = tab
        try captureView(
            ContentView().environmentObject(appState),
            size: size,
            viewportName: viewportName,
            partition: partition,
            filename: filename,
            localeID: localeID,
            appearanceName: appearanceName,
            state: state
        )
    }

    private func captureView<V: View>(
        _ view: V,
        size: CGSize,
        viewportName: String,
        partition: String,
        filename: String,
        localeID: String = "en",
        appearanceName: NSAppearance.Name = .darkAqua,
        state: String
    ) throws {
        guard let outputRootPath = ProcessInfo.processInfo.environment["LOCALCONVERT_VISUAL_AUDIT_DIR"] else {
            return
        }
        let partDir = URL(fileURLWithPath: outputRootPath, isDirectory: true)
            .appendingPathComponent(partition, isDirectory: true)
        try FileManager.default.createDirectory(at: partDir, withIntermediateDirectories: true)
        let outURL = partDir.appendingPathComponent(filename)

        let scheme: ColorScheme = (appearanceName == .darkAqua) ? .dark : .light
        let wrapped = view
            .environment(\.locale, Locale(identifier: localeID))
            .preferredColorScheme(scheme)
            .frame(width: size.width, height: size.height)

        var capturedPixels = (width: 0, height: 0)
        let targetAppearance = NSAppearance(named: appearanceName)
        let previousAppAppearance = NSApp.appearance
        NSApp.appearance = targetAppearance
        defer { NSApp.appearance = previousAppAppearance }

        try autoreleasepool {
            let window = UnclampedAuditWindow(
                contentRect: NSRect(origin: .zero, size: size),
                styleMask: [.borderless],
                backing: .buffered,
                defer: false
            )
            window.isReleasedWhenClosed = false
            window.appearance = targetAppearance
            window.backgroundColor = AppTheme.Colors.workspaceNSColor
            let hostingController = NSHostingController(rootView: wrapped)
            hostingController.sizingOptions = []
            window.contentViewController = hostingController
            window.setContentSize(size)
            window.setFrame(NSRect(origin: .zero, size: size), display: true)
            defer {
                window.orderOut(nil)
                window.contentViewController = nil
                window.close()
            }

            guard let contentView = window.contentView else {
                throw NSError(domain: "M41Capture", code: 1)
            }
            contentView.appearance = targetAppearance
            contentView.frame = NSRect(origin: .zero, size: size)

            let pxW = Int(size.width.rounded())
            let pxH = Int(size.height.rounded())
            let bounds = NSRect(x: 0, y: 0, width: size.width, height: size.height)
            guard let rep = NSBitmapImageRep(
                bitmapDataPlanes: nil,
                pixelsWide: pxW,
                pixelsHigh: pxH,
                bitsPerSample: 8,
                samplesPerPixel: 4,
                hasAlpha: true,
                isPlanar: false,
                colorSpaceName: .deviceRGB,
                bytesPerRow: 0,
                bitsPerPixel: 0
            ) else {
                throw NSError(domain: "M41Capture", code: 2)
            }
            rep.size = bounds.size

            targetAppearance?.performAsCurrentDrawingAppearance {
                contentView.layoutSubtreeIfNeeded()
            }
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.06))
            contentView.frame = NSRect(origin: .zero, size: size)

            let allViews = collectViews(in: contentView)
            let vevs = allViews.compactMap { $0 as? NSVisualEffectView }
            let savedVEVs = vevs.map { ($0, $0.blendingMode, $0.state, $0.appearance) }
            for vev in vevs {
                vev.blendingMode = .withinWindow
                vev.state = .active
                vev.appearance = targetAppearance
            }

            let leafBackdrops = allViews.filter { view in
                guard view.subviews.isEmpty else { return false }
                let cls = NSStringFromClass(type(of: view))
                return cls.contains("Glass") || cls.contains("Backdrop") || cls.contains("Pocket")
            }
            let savedHidden = leafBackdrops.map { ($0, $0.isHidden) }
            for v in leafBackdrops {
                v.isHidden = true
            }

            defer {
                for (vev, blending, state, app) in savedVEVs {
                    vev.blendingMode = blending
                    vev.state = state
                    vev.appearance = app
                }
                for (v, wasHidden) in savedHidden {
                    v.isHidden = wasHidden
                }
            }

            targetAppearance?.performAsCurrentDrawingAppearance {
                contentView.layoutSubtreeIfNeeded()
                window.displayIfNeeded()
                contentView.cacheDisplay(in: bounds, to: rep)
            }

            guard let pngData = rep.representation(using: .png, properties: [:]) else {
                throw NSError(domain: "M41Capture", code: 3)
            }
            try pngData.write(to: outURL, options: .atomic)
            capturedPixels = (rep.pixelsWide, rep.pixelsHigh)
        }
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.005))

        manifestEntries.append(
            AuditManifestEntry(
                partition: partition,
                filename: filename,
                viewport: viewportName,
                requestedWidth: Int(size.width.rounded()),
                requestedHeight: Int(size.height.rounded()),
                pixelWidth: capturedPixels.width,
                pixelHeight: capturedPixels.height,
                locale: localeID,
                appearance: appearanceName == .darkAqua ? "dark" : "light",
                state: state
            )
        )
    }

    private func collectViews(in root: NSView) -> [NSView] {
        var result: [NSView] = [root]
        for subview in root.subviews {
            result.append(contentsOf: collectViews(in: subview))
        }
        return result
    }

    // MARK: - Fixtures & State Seeding

    private struct AuditFixtures {
        let pdfURL: URL
        let pngURL: URL
        let jpgURL: URL
        let webpURL: URL
        let mp4URL: URL
        let wavURL: URL
        let docxURL: URL
    }

    private func makeIsolatedAppState() -> AppState {
        let artifacts = RecoveryArtifactManager(baseDirectoryURL: sandbox.recoveryArtifactsURL)
        let undo = UndoRedoCoordinator(
            journalDirectoryURL: sandbox.undoHistoryURL,
            artifactManager: artifacts
        )
        let history = HistoryManager(fileURL: sandbox.historyFileURL)
        return AppState(
            undoCoordinator: undo,
            watchFolderStoreURL: sandbox.watchFoldersFileURL,
            historyManager: history,
            uitestingOutputDirectory: sandbox.outputsURL
        )
    }

    private func createFixtures() async throws -> AuditFixtures {
        let docs = sandbox.documentsURL
        let pdfURL = docs.appendingPathComponent("Audit_Quarterly_Report.pdf")
        let pngURL = docs.appendingPathComponent("Audit_Product_Hero.png")
        let jpgURL = docs.appendingPathComponent("Audit_Camera_Photo.jpg")
        let webpURL = docs.appendingPathComponent("Audit_Product_Hero.webp")
        let mp4URL = docs.appendingPathComponent("Audit_Demo_Clip.mp4")
        let wavURL = docs.appendingPathComponent("Audit_Studio_Stem.wav")
        let docxURL = docs.appendingPathComponent("Audit_Brief_Notes.docx")

        try makeMultiPagePDF(at: pdfURL, pageCount: 3)
        try makePNG(at: pngURL, width: 400, height: 300)
        try makePNG(at: webpURL, width: 400, height: 300)
        try makeJPEGWithEXIF(at: jpgURL)
        _ = try await SyntheticAudioFixtureWriter.writeAudioFixture(
            to: wavURL,
            spec: SyntheticAudioFixtureWriter.Spec(format: .wav, sampleRate: 44_100, channelCount: 2, frameCount: 44_100)
        )
        try makeMinimalMP4(at: mp4URL)
        try Data("PK\u{03}\u{04}audit-docx".utf8).write(to: docxURL, options: .atomic)

        return AuditFixtures(
            pdfURL: pdfURL,
            pngURL: pngURL,
            jpgURL: jpgURL,
            webpURL: webpURL,
            mp4URL: mp4URL,
            wavURL: wavURL,
            docxURL: docxURL
        )
    }

    private func populateState(_ appState: AppState, fixtures: AuditFixtures) async throws {
        appState.addFiles(urls: [fixtures.pngURL, fixtures.pdfURL, fixtures.mp4URL, fixtures.docxURL, fixtures.wavURL])
        appState.videoToolboxStore.setPrimaryVideo(fixtures.mp4URL)

        // Jobs Center: running, completed, failed, batch group
        let batchID = UUID()
        let jobActive = ConversionJob(
            inputURLs: [fixtures.mp4URL],
            inputFormat: .mp4,
            outputFormat: .mov,
            outputDirectory: sandbox.outputsURL,
            batchID: batchID,
            presetName: "ProRes Export"
        )
        let jobCompleted = ConversionJob(
            inputURLs: [fixtures.pngURL],
            inputFormat: .png,
            outputFormat: .webp,
            outputDirectory: sandbox.outputsURL,
            batchID: batchID,
            presetName: "WebP 85%"
        )
        let jobFailed = ConversionJob(
            inputURLs: [fixtures.pdfURL],
            inputFormat: .pdf,
            outputFormat: .docx,
            outputDirectory: sandbox.outputsURL,
            source: .watchFolder,
            watchFolderRuleName: "Inbox PDFs"
        )
        let completedResult = ConversionResult(
            outputURL: fixtures.pngURL,
            outputFormat: .webp,
            fileSize: 12_400,
            duration: 0.42,
            engineName: "ImageEngine"
        )
        appState.conversionManager.activeJobs = [jobActive, jobCompleted, jobFailed]
        appState.conversionManager.jobStatuses[jobActive.id] = .converting(
            ConversionProgress.determinate(0.62, message: "Encoding video...")
        )
        appState.conversionManager.jobStatuses[jobCompleted.id] = .completed(completedResult)
        appState.conversionManager.jobResults[jobCompleted.id] = completedResult
        appState.conversionManager.jobStatuses[jobFailed.id] = .failed(
            ConversionError.engineExecutionFailed("Sample conversion failure for audit", underlyingError: nil)
        )
        appState.conversionManager.jobErrors[jobFailed.id] = ConversionError.engineExecutionFailed(
            "Sample conversion failure for audit",
            underlyingError: nil
        )

        // History items
        appState.historyManager.addEntry(
            ConversionHistoryItem(
                inputFilename: fixtures.docxURL.lastPathComponent,
                inputFormatName: "DOCX",
                outputFilename: fixtures.pdfURL.lastPathComponent,
                outputFormatName: "PDF",
                status: .completed,
                inputSizeBytes: 84_000,
                outputSizeBytes: 42_000,
                presetName: "Document PDF",
                outputURLPath: fixtures.pdfURL.path,
                inputURLPath: fixtures.docxURL.path,
                duration: 0.85,
                source: .manual
            )
        )
        appState.historyManager.addEntry(
            ConversionHistoryItem(
                inputFilename: fixtures.pngURL.lastPathComponent,
                inputFormatName: "PNG",
                outputFilename: fixtures.webpURL.lastPathComponent,
                outputFormatName: "WEBP",
                status: .completed,
                inputSizeBytes: 24_000,
                outputSizeBytes: 9_600,
                presetName: "Web Optimize",
                outputURLPath: fixtures.pngURL.path,
                inputURLPath: fixtures.pngURL.path,
                duration: 0.14,
                source: .watchFolder,
                watchFolderRuleID: UUID(),
                watchFolderRuleName: "Inbox Images"
            )
        )

        // Watch Folder sample rule
        if let preset = PresetManager.shared.presets.first {
            let wfDir = sandbox.temporaryURL.appendingPathComponent("WatchInbox", isDirectory: true)
            try FileManager.default.createDirectory(at: wfDir, withIntermediateDirectories: true)
            let rule = WatchFolderRule(
                name: "Inbox Images",
                inputDirectoryPath: wfDir.path,
                presetID: preset.id,
                isEnabled: false,
                lastStatus: .disabled
            )
            _ = appState.watchFolderManager.addRule(rule)
        }

        // Undo/Changes history entry
        await appState.undoCoordinator.record(
            SimpleAuditUndoCommand(title: "Adjust Compression Profile")
        )

        // Prevent initial file-add feedback toast from persisting across all audit workspaces.
        appState.dropFeedbackText = nil
    }

    private func makeMultiPagePDF(at url: URL, pageCount: Int) throws {
        let doc = PDFDocument()
        for i in 0..<pageCount {
            let page = PDFPage()
            doc.insert(page, at: i)
        }
        XCTAssertTrue(doc.write(to: url))
    }

    private func makePNG(at url: URL, width: Int, height: Int) throws {
        let cs = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        for y in 0..<height {
            for x in 0..<width {
                let idx = (y * width + x) * 4
                pixels[idx] = UInt8((x * 255) / max(1, width))
                pixels[idx + 1] = UInt8((y * 255) / max(1, height))
                pixels[idx + 2] = 210
                pixels[idx + 3] = 255
            }
        }
        guard let ctx = CGContext(
            data: &pixels,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: cs,
            bitmapInfo: CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue
        ),
        let img = ctx.makeImage(),
        let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else {
            throw NSError(domain: "M41Fixtures", code: 1)
        }
        CGImageDestinationAddImage(dest, img, nil)
        XCTAssertTrue(CGImageDestinationFinalize(dest))
    }

    private func makeJPEGWithEXIF(at url: URL) throws {
        let cs = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        var pixels = [UInt8](repeating: 140, count: 120 * 90 * 4)
        for i in stride(from: 3, to: pixels.count, by: 4) { pixels[i] = 255 }
        guard let ctx = CGContext(
            data: &pixels,
            width: 120,
            height: 90,
            bitsPerComponent: 8,
            bytesPerRow: 120 * 4,
            space: cs,
            bitmapInfo: CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue
        ),
        let img = ctx.makeImage(),
        let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil) else {
            throw NSError(domain: "M41Fixtures", code: 2)
        }
        let props: [CFString: Any] = [
            kCGImagePropertyExifDictionary: [
                kCGImagePropertyExifDateTimeOriginal: "2026:12:10 12:00:00",
                kCGImagePropertyExifISOSpeedRatings: [100]
            ],
            kCGImagePropertyTIFFDictionary: [
                kCGImagePropertyTIFFMake: "Apple",
                kCGImagePropertyTIFFModel: "iPhone 16 Pro"
            ]
        ]
        CGImageDestinationAddImage(dest, img, props as CFDictionary)
        XCTAssertTrue(CGImageDestinationFinalize(dest))
    }

    private func makeMinimalMP4(at url: URL) throws {
        let ftyp: [UInt8] = [
            0x00, 0x00, 0x00, 0x18, 0x66, 0x74, 0x79, 0x70,
            0x6D, 0x70, 0x34, 0x32, 0x00, 0x00, 0x00, 0x00,
            0x6D, 0x70, 0x34, 0x32, 0x69, 0x73, 0x6F, 0x6D
        ]
        try Data(ftyp).write(to: url, options: .atomic)
    }

    private func slugify(_ text: String) -> String {
        text.lowercased()
            .replacingOccurrences(of: " & ", with: "_")
            .replacingOccurrences(of: " ", with: "_")
            .replacingOccurrences(of: "/", with: "_")
    }
}

private struct FormOrScrollWrapper<Content: View>: View {
    @ViewBuilder var content: () -> Content

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: AppTheme.Spacing.sectionSpacing) {
                content()
            }
            .frame(maxWidth: AppTheme.Layout.contentColumnMaxWidth, alignment: .leading)
            .padding(.top, AppTheme.Spacing.scrollContentTopPadding)
            .padding(.bottom, AppTheme.Spacing.xxl)
            .padding(.horizontal, AppTheme.Spacing.lg)
            .frame(maxWidth: .infinity, alignment: .top)
        }
        .appWorkspaceSurface()
    }
}

@MainActor
private struct SimpleAuditUndoCommand: UndoableCommand {
    let id = UUID()
    let operationType: UndoOperationType = .conversionOptionsChange
    let title: String
    let timestamp = Date()
    let context: OperationContext = .convert
    let affectedURLs: [URL] = []
    let isReversible: Bool = true
    let survivesRestart: Bool = false
    let transactionGroupID: UUID? = nil

    func undo() async throws {}
    func redo() async throws {}
}
