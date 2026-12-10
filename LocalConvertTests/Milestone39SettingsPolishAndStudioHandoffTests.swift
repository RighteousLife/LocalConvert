import XCTest
import AppKit
import CoreGraphics
import ImageIO
import PDFKit
import SwiftUI
import UniformTypeIdentifiers
@testable import LocalConvert

@MainActor
final class Milestone39SettingsPolishAndStudioHandoffTests: XCTestCase {

    private var sandbox: TestSandbox!
    private var previousAppState: AppState?

    override func setUp() async throws {
        continueAfterFailure = false
        previousAppState = AppState.shared
        sandbox = try TestSandbox(runID: "M39-\(UUID().uuidString)")
        AppStoragePaths.setTestOverrides(
            sandboxRoot: sandbox.rootURL,
            defaultsSuiteName: sandbox.userDefaultsSuiteName
        )
        OutputReservationCoordinator.clearReservedOutputURLs()
        SettingsNavigationCoordinator.shared.requestedTab = nil
        SettingsNavigationCoordinator.shared.requestedSectionID = nil
        SettingsNavigationCoordinator.shared.diagnosticsExportPromptRequested = false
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

    // MARK: - Helpers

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

    private func makeDummyPDF(at url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let doc = PDFDocument()
        let page = PDFPage()
        doc.insert(page, at: 0)
        XCTAssertTrue(doc.write(to: url), "Failed to write dummy PDF at \(url.path)")
    }

    private func makeDummyPNG(at url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let cs = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        var pixels = [UInt8](repeating: 200, count: 32 * 32 * 4)
        for i in stride(from: 3, to: pixels.count, by: 4) { pixels[i] = 255 }
        guard let ctx = CGContext(
            data: &pixels,
            width: 32,
            height: 32,
            bitsPerComponent: 8,
            bytesPerRow: 32 * 4,
            space: cs,
            bitmapInfo: CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue
        ),
        let img = ctx.makeImage(),
        let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else {
            throw NSError(domain: "M39Tests", code: 1)
        }
        CGImageDestinationAddImage(dest, img, nil)
        XCTAssertTrue(CGImageDestinationFinalize(dest))
    }

    private func makeDummyFile(at url: URL, bytes: [UInt8] = [0x00, 0x00, 0x00, 0x18, 0x66, 0x74, 0x79, 0x70]) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(bytes).write(to: url, options: .atomic)
    }

    // MARK: - 1. Lazy-Once Settings Tab Host & Bilingual Search

    func testLazyOnceTabMountStateAndBilingualSettingsSearchIndex() {
        var mountState = SettingsTabMountState(initialTab: .general)
        XCTAssertEqual(mountState.selectedTab, .general)
        XCTAssertEqual(mountState.mountedTabs, [.general])
        XCTAssertTrue(mountState.isMounted(.general))
        XCTAssertFalse(mountState.isMounted(.output))

        let visitOrder: [SettingsTabSelection] = [.output, .automation, .shortcuts, .advanced, .general, .output]
        for tab in visitOrder {
            mountState.select(tab)
            XCTAssertEqual(mountState.selectedTab, tab)
            XCTAssertTrue(mountState.isMounted(tab))
        }
        XCTAssertEqual(mountState.mountedTabs, Set(SettingsTabSelection.allCases))
        XCTAssertEqual(mountState.mountedTabs.count, 5)

        // Verify EN and TR search queries resolve accurately to expected tabs and sections
        let expectations: [(query: String, tab: SettingsTabSelection, section: SettingsSectionID)] = [
            ("office", .output, .officeConversion),
            ("pdf", .output, .officeConversion),
            ("hotkey", .shortcuts, .globalHotkeys),
            ("kısayol", .shortcuts, .globalHotkeys),
            ("cli", .advanced, .terminalCLI),
            ("sidebar", .general, .sidebar),
            ("yan menü", .general, .sidebar),
            ("energy", .advanced, .performance),
            ("pil", .advanced, .performance),
            ("drop shelf", .general, .general),
            ("update", .general, .updates),
            ("güncelleme", .general, .updates)
        ]

        for localeID in ["en", "tr"] {
            let locale = Locale(identifier: localeID)
            for item in expectations {
                let results = SettingsSearchIndex.search(item.query, locale: locale)
                XCTAssertFalse(results.isEmpty, "[\(localeID)] Expected results for '\(item.query)'")
                XCTAssertTrue(
                    results.contains(where: { $0.tab == item.tab && $0.sectionID == item.section }),
                    "[\(localeID)] Expected (\(item.tab), \(item.section)) in results for '\(item.query)', got \(results.map(\.id))"
                )
            }
            XCTAssertTrue(SettingsSearchIndex.search("   ", locale: locale).isEmpty)
        }
    }

    // MARK: - 2. Sub-Category Essentials, Show All & Workspace Profiles

    func testSubCategoryEssentialsShowAllCountsAndWorkspaceProfiles() {
        XCTAssertEqual(
            Set(SidebarConfiguration.multiSectionStudioTabs),
            Set([.pdfToolbox, .imageToolbox, .videoToolbox, .audioWorkspace, .utilities, .presets])
        )

        var config = SidebarConfiguration()
        for tab in SidebarConfiguration.multiSectionStudioTabs {
            let total = SidebarConfiguration.totalSubCategoryCount(for: tab)
            XCTAssertGreaterThanOrEqual(total, 3, "Expected >= 3 sub-categories for \(tab.rawValue)")
            XCTAssertEqual(config.visibleSubCategoryCount(for: tab), total)
            XCTAssertTrue(config.areAllSubCategoriesVisible(for: tab))

            let essentials = SidebarConfiguration.essentialSubCategoryIDs(for: tab)
            XCTAssertFalse(essentials.isEmpty, "Expected non-empty essentials for \(tab.rawValue)")

            config.applyEssentialSubCategories(for: tab)
            let visibleAfterEssentials = config.visibleSubCategoryCount(for: tab)
            XCTAssertGreaterThanOrEqual(visibleAfterEssentials, 1)
            XCTAssertEqual(visibleAfterEssentials, essentials.count)
            XCTAssertTrue(config.isUsingEssentialSubCategories(for: tab))
            XCTAssertFalse(config.areAllSubCategoriesVisible(for: tab))

            // Attempting to hide all remaining essentials keeps >= 1 visible
            for id in essentials {
                config.setSubCategory(id, in: tab, visible: false)
            }
            XCTAssertEqual(config.visibleSubCategoryCount(for: tab), 1)

            // Show All restores full count
            config.showAllSubCategories(for: tab)
            XCTAssertEqual(config.visibleSubCategoryCount(for: tab), total)
            XCTAssertTrue(config.areAllSubCategoriesVisible(for: tab))
        }

        // All 4 workspace profiles apply cleanly and match matchesProfile(_:)
        for profile in OnboardingWorkflowProfile.allCases {
            let applied = SidebarConfiguration.applying(profile: profile)
            XCTAssertTrue(applied.matchesProfile(profile))
            XCTAssertEqual(Set(applied.visibleTabs), profile.visibleTabs)
        }
    }

    // MARK: - 3. History & Jobs Studio Routing and Copy File to Clipboard

    func testPostOutputStudioHandoffRoutingAndCopyFileToPasteboard() throws {
        let appState = makeIsolatedAppState()
        let pdfURL = sandbox.outputsURL.appendingPathComponent("report.pdf")
        let pngURL = sandbox.outputsURL.appendingPathComponent("cover.png")
        let mp4URL = sandbox.outputsURL.appendingPathComponent("clip.mp4")
        let txtURL = sandbox.outputsURL.appendingPathComponent("notes.txt")

        try makeDummyPDF(at: pdfURL)
        try makeDummyPNG(at: pngURL)
        try makeDummyFile(at: mp4URL)
        try makeDummyFile(at: txtURL, bytes: Array("hello".utf8))

        XCTAssertEqual(PostOutputActionHelper.studioDestination(for: pdfURL), .pdfToolbox)
        XCTAssertEqual(PostOutputActionHelper.studioDestination(for: pngURL), .imageToolbox)
        XCTAssertEqual(PostOutputActionHelper.studioDestination(for: mp4URL), .videoToolbox)
        XCTAssertNil(PostOutputActionHelper.studioDestination(for: txtURL))

        // Route PDF -> PDF Toolbox
        XCTAssertEqual(PostOutputActionHelper.openInStudio(pdfURL, appState: appState), .pdfToolbox)
        XCTAssertEqual(appState.selectedTab, .pdfToolbox)
        XCTAssertTrue(appState.droppedFiles.contains(where: { $0.url.standardizedFileURL == pdfURL.standardizedFileURL }))

        // Route PNG -> Image Toolbox
        XCTAssertEqual(PostOutputActionHelper.openInStudio(pngURL, appState: appState), .imageToolbox)
        XCTAssertEqual(appState.selectedTab, .imageToolbox)
        XCTAssertTrue(appState.droppedFiles.contains(where: { $0.url.standardizedFileURL == pngURL.standardizedFileURL }))

        // Route MP4 -> Video Toolbox
        XCTAssertEqual(PostOutputActionHelper.openInStudio(mp4URL, appState: appState), .videoToolbox)
        XCTAssertEqual(appState.selectedTab, .videoToolbox)
        XCTAssertEqual(appState.videoToolboxStore.primaryVideoURL?.standardizedFileURL, mp4URL.standardizedFileURL)

        // Missing file fails gracefully without mutating tab
        let missingPDF = sandbox.outputsURL.appendingPathComponent("missing.pdf")
        appState.selectedTab = .history
        XCTAssertNil(PostOutputActionHelper.openInStudio(missingPDF, appState: appState))
        XCTAssertEqual(appState.selectedTab, .history)

        // Isolated pasteboard copy file verification
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }

        XCTAssertFalse(PostOutputActionHelper.copyFileToPasteboard(missingPDF, appState: appState, pasteboard: pasteboard))
        XCTAssertTrue(PostOutputActionHelper.copyFileToPasteboard(pngURL, appState: appState, pasteboard: pasteboard))
        let copiedURLs = pasteboard.readObjects(forClasses: [NSURL.self], options: nil) as? [URL]
        XCTAssertEqual(copiedURLs?.first?.standardizedFileURL, pngURL.standardizedFileURL)
    }

    // MARK: - 4. Visual & Layout Verification (820x580 & 1240x760, EN & TR, Light & Dark)

    func testSettingsSidebarTraysSearchAndRowQuickActionsLayoutAcrossWindowSizes() throws {
        let appState = makeIsolatedAppState()
        let pdfURL = sandbox.outputsURL.appendingPathComponent("layout_sample.pdf")
        let pngURL = sandbox.outputsURL.appendingPathComponent("layout_sample.png")
        try makeDummyPDF(at: pdfURL)
        try makeDummyPNG(at: pngURL)

        let historyItem = ConversionHistoryItem(
            inputFilename: "source.docx",
            inputFormatName: "DOCX",
            outputFilename: "layout_sample.pdf",
            outputFormatName: "PDF",
            status: .completed,
            inputSizeBytes: 24_000,
            outputSizeBytes: 12_000,
            outputURLPath: pdfURL.path,
            inputURLPath: pdfURL.path,
            source: .manual
        )
        let job = ConversionJob(
            inputURLs: [pngURL],
            inputFormat: .png,
            outputFormat: .png,
            outputDirectory: sandbox.outputsURL
        )
        let jobResult = ConversionResult(
            outputURL: pngURL,
            outputFormat: .png
        )
        appState.conversionManager.activeJobs = [job]
        appState.conversionManager.jobStatuses[job.id] = .completed(jobResult)
        appState.conversionManager.jobResults[job.id] = jobResult

        let windowSizes: [(label: String, detailSize: NSSize)] = [
            ("820x580", NSSize(width: AppTheme.Layout.minWindowWidth - AppTheme.Layout.mainSidebarMin, height: AppTheme.Layout.minWindowHeight - 52)),
            ("1240x760", NSSize(width: 1240 - AppTheme.Layout.mainSidebarIdeal, height: 760 - 52))
        ]

        func assertCleanRender<V: View>(_ view: V, size: NSSize, label: String) {
            for appearanceName in [NSAppearance.Name.aqua, NSAppearance.Name.darkAqua] {
                let scheme: ColorScheme = (appearanceName == .darkAqua) ? .dark : .light
                let host = NSHostingController(
                    rootView: view
                        .environment(\.locale, Locale(identifier: label.hasPrefix("tr/") ? "tr" : "en"))
                        .frame(width: size.width, height: size.height)
                        .preferredColorScheme(scheme)
                )
                host.view.appearance = NSAppearance(named: appearanceName)
                host.view.frame = NSRect(origin: .zero, size: size)
                host.view.layoutSubtreeIfNeeded()

                XCTAssertFalse(host.view.fittingSize.width.isNaN, "[\(label)/\(appearanceName.rawValue)] width NaN")
                XCTAssertFalse(host.view.fittingSize.height.isNaN, "[\(label)/\(appearanceName.rawValue)] height NaN")
                XCTAssertLessThanOrEqual(
                    host.view.fittingSize.width,
                    size.width + 2.0,
                    "[\(label)/\(appearanceName.rawValue)] overflowed width \(host.view.fittingSize.width) > \(size.width)"
                )
                assertVisibleControlsWithinBounds(in: host.view, bounds: host.view.bounds, label: "\(label)/\(appearanceName.rawValue)")
            }
        }

        for localeID in ["en", "tr"] {
            for windowSize in windowSizes {
                for tab in SettingsTabSelection.allCases {
                    assertCleanRender(
                        SettingsView(initialTab: tab),
                        size: windowSize.detailSize,
                        label: "\(localeID)/\(windowSize.label)/Settings/\(tab.rawValue)"
                    )
                }

                assertCleanRender(
                    SettingsView(initialTab: .general, initialSearchQuery: "office"),
                    size: windowSize.detailSize,
                    label: "\(localeID)/\(windowSize.label)/SettingsSearch"
                )

                assertCleanRender(
                    Form {
                        SidebarCustomizationSettingsSection(
                            configuration: .constant(SidebarConfiguration()),
                            initialExpandedTabs: [.pdfToolbox, .imageToolbox]
                        )
                    }
                    .formStyle(.grouped)
                    .frame(maxWidth: 780),
                    size: windowSize.detailSize,
                    label: "\(localeID)/\(windowSize.label)/SidebarExpandedTrays"
                )

                assertCleanRender(
                    VStack(spacing: 12) {
                        HistoryRowView(item: historyItem).environmentObject(appState)
                        JobRowView(job: job).environmentObject(appState)
                    }
                    .padding(),
                    size: windowSize.detailSize,
                    label: "\(localeID)/\(windowSize.label)/HistoryAndJobRows"
                )
            }
        }
    }

    private func assertVisibleControlsWithinBounds(in view: NSView, bounds: CGRect, label: String) {
        guard !view.isHidden, view.alphaValue > 0.01 else { return }
        if (view is NSButton && !(view is NSPopUpButton)) || view is NSSegmentedControl {
            let rect = view.convert(view.bounds, to: nil)
            XCTAssertGreaterThan(rect.width, 1.0, "[\(label)] Collapsed control \(type(of: view))")
            XCTAssertLessThanOrEqual(rect.maxX, bounds.maxX + 2.0, "[\(label)] Control overflows right edge: \(rect) vs \(bounds)")
            XCTAssertGreaterThanOrEqual(rect.minX, bounds.minX - 2.0, "[\(label)] Control overflows left edge: \(rect) vs \(bounds)")
        }
        for sub in view.subviews {
            assertVisibleControlsWithinBounds(in: sub, bounds: bounds, label: label)
        }
    }
}
