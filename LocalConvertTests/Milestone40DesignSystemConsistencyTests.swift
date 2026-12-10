import XCTest
import AppKit
import SwiftUI
@testable import LocalConvert

@MainActor
final class Milestone40DesignSystemConsistencyTests: XCTestCase {

    private var sandbox: TestSandbox!
    private var previousAppState: AppState?

    override func setUp() async throws {
        continueAfterFailure = false
        previousAppState = AppState.shared
        sandbox = try TestSandbox(runID: "M40-\(UUID().uuidString)")
        AppStoragePaths.setTestOverrides(
            sandboxRoot: sandbox.rootURL,
            defaultsSuiteName: sandbox.userDefaultsSuiteName
        )
        OutputReservationCoordinator.clearReservedOutputURLs()
    }

    override func tearDown() async throws {
        OutputReservationCoordinator.clearReservedOutputURLs()
        AppStoragePaths.clearTestOverrides()
        AppState.shared = previousAppState
        try? await Task.sleep(for: .milliseconds(150))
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

    private func assertCleanLayout<V: View>(
        _ view: V,
        size: NSSize,
        localeID: String,
        appearanceName: NSAppearance.Name,
        label: String
    ) {
        let scheme: ColorScheme = (appearanceName == .darkAqua) ? .dark : .light
        let host = NSHostingController(
            rootView: view
                .environment(\.locale, Locale(identifier: localeID))
                .frame(width: size.width, height: size.height)
                .preferredColorScheme(scheme)
        )
        host.view.appearance = NSAppearance(named: appearanceName)
        host.view.frame = NSRect(origin: .zero, size: size)
        host.view.layoutSubtreeIfNeeded()

        XCTAssertFalse(host.view.fittingSize.width.isNaN, "[\(label)] width NaN")
        XCTAssertFalse(host.view.fittingSize.height.isNaN, "[\(label)] height NaN")
        XCTAssertLessThanOrEqual(
            host.view.fittingSize.width,
            size.width + 2.0,
            "[\(label)] width overflow \(host.view.fittingSize.width) > \(size.width)"
        )
        assertVisibleControlsWithinBounds(in: host.view, bounds: host.view.bounds, label: label)
    }

    private func assertVisibleControlsWithinBounds(in view: NSView, bounds: CGRect, label: String) {
        guard !view.isHidden, view.alphaValue > 0.01 else { return }
        if (view is NSButton && !(view is NSPopUpButton)) || view is NSSegmentedControl {
            let rect = view.convert(view.bounds, to: nil)
            XCTAssertGreaterThan(rect.width, 1.0, "[\(label)] Collapsed control \(type(of: view))")
            XCTAssertLessThanOrEqual(rect.maxX, bounds.maxX + 2.0, "[\(label)] Right overflow: \(rect) vs \(bounds)")
            XCTAssertGreaterThanOrEqual(rect.minX, bounds.minX - 2.0, "[\(label)] Left overflow: \(rect) vs \(bounds)")
        }
        for sub in view.subviews {
            assertVisibleControlsWithinBounds(in: sub, bounds: bounds, label: label)
        }
    }

    // MARK: - 1. Canonical Design System Token Invariants

    func testCanonicalDesignSystemTokensAndPrimitives() {
        XCTAssertEqual(AppTheme.Layout.contentColumnMaxWidth, 740)
        XCTAssertEqual(AppTheme.Layout.cardRowMinHeight, 34)
        XCTAssertEqual(AppTheme.Spacing.headerBarVerticalPadding, 12)
        XCTAssertEqual(AppTheme.Spacing.scrollContentTopPadding, 20)
        XCTAssertEqual(AppTheme.Spacing.sectionSpacing, 22)
        XCTAssertEqual(AppTheme.Spacing.sectionHeaderToCardSpacing, 8)
        XCTAssertEqual(AppTheme.Spacing.cardInnerPadding, 14)
        XCTAssertEqual(AppTheme.Radius.cardCornerRadius, 10)

        let previewStack = VStack(alignment: .leading, spacing: AppTheme.Spacing.sectionSpacing) {
            SettingsSectionContainer(title: "Appearance & Behavior", sectionID: "test.section") {
                SettingsToggleRow(
                    "Keep app running when all windows are closed",
                    subtitle: "General",
                    isOn: .constant(true),
                    accessibilityIdentifier: "test.toggle"
                )
                SettingsRowDivider()
                SettingsLabeledRow("Appearance Theme") {
                    Text("System")
                        .font(AppTheme.Typography.rowTitle)
                }
            }
            AppCard(title: "Preview Card", icon: "sparkles") {
                Text("Content")
                    .font(AppTheme.Typography.rowSubtitle)
            }
        }
        .padding()

        for localeID in ["en", "tr"] {
            for appearance in [NSAppearance.Name.aqua, .darkAqua] {
                assertCleanLayout(
                    previewStack,
                    size: NSSize(width: 640, height: 480),
                    localeID: localeID,
                    appearanceName: appearance,
                    label: "Primitives/\(localeID)/\(appearance.rawValue)"
                )
            }
        }
    }

    // MARK: - 2. Settings 5 Tabs Across 3 Aspect Ratios (820x580, 980x1100, 1440x900)

    func testSettingsAll5TabsRenderCleanlyAcross3AspectRatiosInENAndTR() {
        let aspectRatios: [(label: String, detailSize: NSSize)] = [
            ("820x580", NSSize(width: AppTheme.Layout.minWindowWidth - AppTheme.Layout.mainSidebarMin, height: AppTheme.Layout.minWindowHeight - 52)),
            ("980x1100", NSSize(width: 980 - AppTheme.Layout.mainSidebarIdeal, height: 1100 - 52)),
            ("1440x900", NSSize(width: 1440 - AppTheme.Layout.mainSidebarIdeal, height: 900 - 52))
        ]

        // Lazy-once mount state remains strictly additive across tab switches
        var mountState = SettingsTabMountState(initialTab: .general)
        for tab in SettingsTabSelection.allCases {
            mountState.select(tab)
            XCTAssertTrue(mountState.isMounted(tab))
        }
        XCTAssertEqual(mountState.mountedTabs.count, 5)

        for localeID in ["en", "tr"] {
            for ratio in aspectRatios {
                for appearance in [NSAppearance.Name.aqua, .darkAqua] {
                    for tab in SettingsTabSelection.allCases {
                        assertCleanLayout(
                            SettingsView(initialTab: tab),
                            size: ratio.detailSize,
                            localeID: localeID,
                            appearanceName: appearance,
                            label: "Settings/\(tab.rawValue)/\(ratio.label)/\(localeID)/\(appearance.rawValue)"
                        )
                    }
                    assertCleanLayout(
                        SettingsView(initialTab: .general, initialSearchQuery: "behavior"),
                        size: ratio.detailSize,
                        localeID: localeID,
                        appearanceName: appearance,
                        label: "SettingsSearch/\(ratio.label)/\(localeID)/\(appearance.rawValue)"
                    )
                }
            }
        }
    }

    // MARK: - 3. All Core & Studio Workspaces at 820x580 and 1240x760 (EN & TR)

    func testAllWorkspacesRenderCleanlyAtCompactAndStandardBoundsInENAndTR() {
        let appState = makeIsolatedAppState()
        let sizes: [(label: String, window: NSSize, detail: NSSize)] = [
            (
                "820x580",
                NSSize(width: AppTheme.Layout.minWindowWidth, height: AppTheme.Layout.minWindowHeight),
                NSSize(width: AppTheme.Layout.minWindowWidth - AppTheme.Layout.mainSidebarMin, height: AppTheme.Layout.minWindowHeight - 52)
            ),
            (
                "1240x760",
                NSSize(width: 1240, height: 760),
                NSSize(width: 1240 - AppTheme.Layout.mainSidebarIdeal, height: 760 - 52)
            )
        ]

        for localeID in ["en", "tr"] {
            for sizeCase in sizes {
                for appearance in [NSAppearance.Name.aqua, .darkAqua] {
                    let suffix = "\(sizeCase.label)/\(localeID)/\(appearance.rawValue)"

                    assertCleanLayout(
                        ContentView().environmentObject(appState),
                        size: sizeCase.window,
                        localeID: localeID,
                        appearanceName: appearance,
                        label: "Convert/\(suffix)"
                    )
                    assertCleanLayout(
                        JobsCenterView().environmentObject(appState),
                        size: sizeCase.detail,
                        localeID: localeID,
                        appearanceName: appearance,
                        label: "Jobs/\(suffix)"
                    )
                    assertCleanLayout(
                        PDFToolboxView().environmentObject(appState),
                        size: sizeCase.detail,
                        localeID: localeID,
                        appearanceName: appearance,
                        label: "PDFToolbox/\(suffix)"
                    )
                    assertCleanLayout(
                        ImageToolboxView().environmentObject(appState),
                        size: sizeCase.detail,
                        localeID: localeID,
                        appearanceName: appearance,
                        label: "ImageToolbox/\(suffix)"
                    )
                    assertCleanLayout(
                        VideoToolboxView().environmentObject(appState),
                        size: sizeCase.detail,
                        localeID: localeID,
                        appearanceName: appearance,
                        label: "VideoToolbox/\(suffix)"
                    )
                    assertCleanLayout(
                        AudioWorkspaceRootView(
                            coordinator: appState.audioWorkspace,
                            editorStore: appState.audioEditorStore,
                            undoCoordinator: appState.undoCoordinator,
                            undoMenu: UndoMenuController.shared
                        ).environmentObject(appState),
                        size: sizeCase.detail,
                        localeID: localeID,
                        appearanceName: appearance,
                        label: "AudioWorkspace/\(suffix)"
                    )
                    assertCleanLayout(
                        PresetManagerView().environmentObject(appState),
                        size: sizeCase.detail,
                        localeID: localeID,
                        appearanceName: appearance,
                        label: "Presets/\(suffix)"
                    )
                    assertCleanLayout(
                        MetadataView(metadataManager: MetadataManager.shared).environmentObject(appState),
                        size: sizeCase.detail,
                        localeID: localeID,
                        appearanceName: appearance,
                        label: "Metadata/\(suffix)"
                    )
                    assertCleanLayout(
                        HistoryView().environmentObject(appState),
                        size: sizeCase.detail,
                        localeID: localeID,
                        appearanceName: appearance,
                        label: "History/\(suffix)"
                    )
                    assertCleanLayout(
                        CaptureAndMediaWorkspaceView().environmentObject(appState),
                        size: sizeCase.detail,
                        localeID: localeID,
                        appearanceName: appearance,
                        label: "Capture/\(suffix)"
                    )
                    assertCleanLayout(
                        ToolsAndUtilitiesWorkspaceView().environmentObject(appState),
                        size: sizeCase.detail,
                        localeID: localeID,
                        appearanceName: appearance,
                        label: "Utilities/\(suffix)"
                    )
                    assertCleanLayout(
                        ReduceFileSizeSheetView(isEmbeddedInWorkspace: true).environmentObject(appState),
                        size: sizeCase.detail,
                        localeID: localeID,
                        appearanceName: appearance,
                        label: "ReduceFileSize/\(suffix)"
                    )
                }
            }
        }
    }
}
