import XCTest
import AppKit
import CoreGraphics
import ImageIO
import SwiftUI
import UniformTypeIdentifiers
@testable import LocalConvert

@MainActor
final class Milestone34SpeedAndPersonalizationTests: XCTestCase {

    private var sandbox: TestSandbox!
    private var previousAppState: AppState?

    override func setUp() async throws {
        continueAfterFailure = false
        previousAppState = AppState.shared
        sandbox = try TestSandbox(runID: "M34-UX-\(UUID().uuidString)")
        AppStoragePaths.setTestOverrides(
            sandboxRoot: sandbox.rootURL,
            defaultsSuiteName: sandbox.userDefaultsSuiteName
        )
        OutputReservationCoordinator.clearReservedOutputURLs()
    }

    override func tearDown() async throws {
        DropShelfPanelController.shared.hide()
        OnboardingController.shared.isPresented = false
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

    private func makeIsolatedSettings() throws -> AppSettings {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: sandbox.userDefaultsSuiteName))
        return AppSettings(defaults: defaults)
    }

    private func makeSubjectPNGData(width: Int = 320, height: Int = 320) throws -> Data {
        let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: width,
            pixelsHigh: height,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        )
        guard let rep, let nsCtx = NSGraphicsContext(bitmapImageRep: rep) else {
            throw ConversionError.unknown("Failed to create bitmap graphics context")
        }

        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = nsCtx
        let cg = nsCtx.cgContext
        let fullRect = CGRect(x: 0, y: 0, width: width, height: height)

        // Studio background gradient
        let cs = CGColorSpace(name: CGColorSpace.sRGB)!
        if let bgGrad = CGGradient(
            colorsSpace: cs,
            colors: [
                NSColor(calibratedRed: 0.92, green: 0.94, blue: 0.97, alpha: 1.0).cgColor,
                NSColor(calibratedRed: 0.78, green: 0.83, blue: 0.90, alpha: 1.0).cgColor
            ] as CFArray,
            locations: [0.0, 1.0]
        ) {
            cg.drawLinearGradient(bgGrad, start: CGPoint(x: 0, y: CGFloat(height)), end: CGPoint(x: CGFloat(width), y: 0), options: [])
        }

        // Draw crisp foreground object (pet/animal symbol or rich shaded silhouette) for Vision instance mask
        if let symbol = NSImage(systemSymbolName: "dog.fill", accessibilityDescription: nil)?
            .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 180, weight: .regular)) {
            let tinted = NSImage(size: symbol.size, flipped: false) { rect in
                NSColor(calibratedRed: 0.28, green: 0.17, blue: 0.10, alpha: 1.0).setFill()
                rect.fill()
                symbol.draw(in: rect, from: .zero, operation: .destinationIn, fraction: 1.0)
                return true
            }
            let drawRect = CGRect(
                x: (CGFloat(width) - 180) * 0.5,
                y: (CGFloat(height) - 180) * 0.5,
                width: 180,
                height: 180
            )
            tinted.draw(in: drawRect)
        } else {
            cg.setFillColor(red: 0.15, green: 0.18, blue: 0.25, alpha: 1.0)
            cg.fillEllipse(in: CGRect(x: 70, y: 70, width: 180, height: 180))
        }
        NSGraphicsContext.restoreGraphicsState()

        guard let pngData = rep.representation(using: .png, properties: [:]) else {
            throw ConversionError.unknown("Failed to encode synthetic subject PNG")
        }
        return pngData
    }

    private func makeTextPNGData(text: String, width: Int = 520, height: Int = 160) throws -> Data {
        let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: width,
            pixelsHigh: height,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        )
        guard let rep, let nsCtx = NSGraphicsContext(bitmapImageRep: rep) else {
            throw ConversionError.unknown("Failed to create OCR bitmap context")
        }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = nsCtx
        NSColor.white.setFill()
        NSRect(x: 0, y: 0, width: width, height: height).fill()

        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 34, weight: .bold),
            .foregroundColor: NSColor.black
        ]
        let attrStr = NSAttributedString(string: text, attributes: attrs)
        attrStr.draw(in: NSRect(x: 24, y: 48, width: width - 48, height: 64))
        NSGraphicsContext.restoreGraphicsState()

        guard let data = rep.representation(using: .png, properties: [:]) else {
            throw ConversionError.unknown("Failed to encode OCR text PNG")
        }
        return data
    }

    private func writeSyntheticPNGFile(named name: String, width: Int = 120, height: Int = 90) throws -> URL {
        let url = sandbox.documentsURL.appendingPathComponent(name)
        let pngData = try makeSubjectPNGData(width: width, height: height)
        try pngData.write(to: url, options: .atomic)
        return url
    }

    // MARK: - 1. Customizable Sidebar & Onboarding Profiles

    func testSidebarCustomizationPersistenceLockedTabsAndOnboardingProfiles() throws {
        XCTAssertEqual(AppNavigationTab.allCases.count, 9)
        XCTAssertEqual(AppNavigationTab.primarySidebarTabs.count, 10)
        XCTAssertEqual(AppNavigationTab.utilitySidebarTabs.count, 4)
        XCTAssertEqual(AppNavigationTab.sidebarTabs.count, 14)

        let settings = try makeIsolatedSettings()
        XCTAssertEqual(settings.sidebarConfiguration.visibleTabs.count, 14)
        XCTAssertTrue(settings.sidebarConfiguration.isDefaultOrder)

        // Convert and Settings cannot be hidden
        var config = settings.sidebarConfiguration
        XCTAssertFalse(config.canHide(.convert))
        XCTAssertFalse(config.canHide(.settings))
        XCTAssertTrue(config.canHide(.history))

        config.setVisibility(false, for: .convert)
        config.setVisibility(false, for: .settings)
        config.setVisibility(false, for: .history)
        config.setVisibility(false, for: .utilities)
        config.moveTab(.presets, by: -2)
        settings.sidebarConfiguration = config

        // Reload via fresh AppSettings(defaults:) sharing same suite
        let reloaded = try makeIsolatedSettings()
        XCTAssertTrue(reloaded.sidebarConfiguration.isTabVisible(.convert))
        XCTAssertTrue(reloaded.sidebarConfiguration.isTabVisible(.settings))
        XCTAssertFalse(reloaded.sidebarConfiguration.isTabVisible(.history))
        XCTAssertFalse(reloaded.sidebarConfiguration.isTabVisible(.utilities))
        XCTAssertFalse(reloaded.sidebarConfiguration.isDefaultOrder)
        XCTAssertEqual(reloaded.sidebarConfiguration.orderedTabs.count, 14)

        // Onboarding workflow profiles apply exact visible sets while retaining Convert & Settings
        for profile in OnboardingWorkflowProfile.allCases {
            reloaded.applyOnboardingProfile(profile)
            let visibleSet = Set(reloaded.sidebarConfiguration.visibleTabs)
            XCTAssertEqual(visibleSet, profile.visibleTabs)
            XCTAssertTrue(visibleSet.contains(.convert))
            XCTAssertTrue(visibleSet.contains(.settings))
        }

        // Reset restores all 14 tabs in default order
        reloaded.resetSidebarConfiguration()
        XCTAssertTrue(reloaded.sidebarConfiguration.isDefaultOrder)
        XCTAssertEqual(reloaded.sidebarConfiguration.visibleTabs.count, 14)

        // XCTest guard MUST suppress auto-presentation, while non-test environment allows first launch
        XCTAssertFalse(OnboardingController.shouldAutoPresent(hasCompletedOnboarding: false))
        XCTAssertFalse(OnboardingController.shouldAutoPresent(hasCompletedOnboarding: true))
        XCTAssertFalse(
            OnboardingController.shouldAutoPresent(
                hasCompletedOnboarding: false,
                environment: ["LOCALCONVERT_UITEST": "1"],
                arguments: [],
                isXCTestLoaded: false
            )
        )
        XCTAssertTrue(
            OnboardingController.shouldAutoPresent(
                hasCompletedOnboarding: false,
                environment: [:],
                arguments: ["/Applications/LocalConvert.app/Contents/MacOS/LocalConvert"],
                isXCTestLoaded: false
            )
        )
    }

    // MARK: - 2. Unified Clipboard-to-Clipboard Quick Actions (Isolated Pasteboard)

    func testClipboardQuickActionsConvertRemoveBackgroundAndOCRUsingIsolatedPasteboard() async throws {
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }

        let subjectPNG = try makeSubjectPNGData()
        pasteboard.clearContents()
        XCTAssertTrue(pasteboard.setData(subjectPNG, forType: .png))
        XCTAssertTrue(ClipboardQuickActionService.hasImageOnPasteboard(pasteboard))

        // 2A. Convert clipboard image -> WebP and copy back
        let webpResult = try await ClipboardQuickActionService.convertImageAndCopy(
            to: .webp,
            quality: 0.85,
            pasteboard: pasteboard
        )
        XCTAssertEqual(webpResult.outputFormat, .webp)
        let webpData = try XCTUnwrap(pasteboard.data(forType: ClipboardImageOutputFormat.webp.pasteboardType))
        XCTAssertGreaterThan(webpData.count, 12)
        XCTAssertEqual(String(data: webpData.prefix(4), encoding: .ascii), "RIFF")
        XCTAssertEqual(String(data: webpData.subdata(in: 8..<12), encoding: .ascii), "WEBP")

        // 2B. Convert clipboard image -> PNG and JPEG
        pasteboard.clearContents()
        XCTAssertTrue(pasteboard.setData(subjectPNG, forType: .png))
        let pngResult = try await ClipboardQuickActionService.convertImageAndCopy(to: .png, pasteboard: pasteboard)
        XCTAssertEqual(pngResult.outputFormat, .png)
        let outPNG = try XCTUnwrap(pasteboard.data(forType: .png))
        XCTAssertEqual([UInt8](outPNG.prefix(4)), [0x89, 0x50, 0x4E, 0x47])

        let jpegResult = try await ClipboardQuickActionService.convertImageAndCopy(to: .jpeg, pasteboard: pasteboard)
        XCTAssertEqual(jpegResult.outputFormat, .jpeg)
        let outJPEG = try XCTUnwrap(pasteboard.data(forType: ClipboardImageOutputFormat.jpeg.pasteboardType))
        XCTAssertEqual([UInt8](outJPEG.prefix(2)), [0xFF, 0xD8])

        // 2C. Vision Remove Background -> Transparent PNG back to pasteboard
        pasteboard.clearContents()
        XCTAssertTrue(pasteboard.setData(subjectPNG, forType: .png))
        let cutoutResult = try await ClipboardQuickActionService.removeBackgroundAndCopy(pasteboard: pasteboard)
        XCTAssertEqual(cutoutResult.outputFormat, .png)
        let cutoutPNG = try XCTUnwrap(pasteboard.data(forType: .png))
        let cutoutSource = try XCTUnwrap(CGImageSourceCreateWithData(cutoutPNG as CFData, nil))
        let cutoutCG = try XCTUnwrap(CGImageSourceCreateImageAtIndex(cutoutSource, 0, nil))
        let alphaInfo = cutoutCG.alphaInfo
        XCTAssertTrue(
            alphaInfo == .premultipliedLast || alphaInfo == .last || alphaInfo == .premultipliedFirst || alphaInfo == .first,
            "Expected alpha channel on cutout PNG, got \(alphaInfo.rawValue)"
        )

        // 2D. Clipboard Image OCR -> Text back to pasteboard
        let ocrPNG = try makeTextPNGData(text: "HELLO LOCALCONVERT 2026")
        pasteboard.clearContents()
        XCTAssertTrue(pasteboard.setData(ocrPNG, forType: .png))
        let ocrResult = try await ClipboardQuickActionService.extractTextOCRAndCopy(pasteboard: pasteboard)
        let recognized = try XCTUnwrap(ocrResult.recognizedText)
        XCTAssertTrue(recognized.uppercased().contains("HELLO") || recognized.uppercased().contains("LOCALCONVERT"))
        XCTAssertEqual(pasteboard.string(forType: .string), recognized)

        // Verify zero temp files leaked in ClipboardIntake staging directory
        let stagingDir = ClipboardIntakeService.defaultStagingDirectory
        if FileManager.default.fileExists(atPath: stagingDir.path) {
            let remaining = try FileManager.default.contentsOfDirectory(atPath: stagingDir.path)
            XCTAssertTrue(remaining.isEmpty, "Clipboard staging files leaked: \(remaining)")
        }
    }

    // MARK: - 3. Menu Bar Pinned Pipelines & Optional Floating Drop Shelf

    func testMenuBarDropSessionIncludesPinnedPipelinesAndDropShelfExecutesCleanly() async throws {
        let appState = makeIsolatedAppState()
        let imageURL = try writeSyntheticPNGFile(named: "shelf_input.png")
        let originalData = try Data(contentsOf: imageURL)

        let pinnedPipeline = AutomationPipeline(
            name: "Pinned WebP Workflow",
            description: "Strip metadata and convert to WebP",
            isPinnedForQuickActions: true,
            steps: [
                PipelineStep(kind: .stripMetadata),
                PipelineStep(kind: .convertFormat, targetFormat: .webp, quality: 0.85)
            ]
        )
        let unpinnedPipeline = AutomationPipeline(
            name: "Unpinned PNG Workflow",
            isPinnedForQuickActions: false,
            steps: [
                PipelineStep(kind: .convertFormat, targetFormat: .png, quality: 0.9)
            ]
        )

        let session = MenuBarDropSession()
        let validation = session.stageDroppedURLs(
            [imageURL],
            presets: [],
            pipelines: [unpinnedPipeline, pinnedPipeline]
        )
        XCTAssertTrue(validation.hasValidFiles)
        XCTAssertEqual(session.compatiblePipelines.first?.pipeline.id, pinnedPipeline.id)
        XCTAssertTrue(session.compatiblePipelines.first?.isPinned == true)

        let outputs = await session.executePipeline(pinnedPipeline, appState: appState)
        XCTAssertEqual(outputs.count, 1)
        let producedURL = try XCTUnwrap(outputs.first)
        XCTAssertTrue(FileManager.default.fileExists(atPath: producedURL.path))
        XCTAssertEqual(producedURL.pathExtension.lowercased(), "webp")
        XCTAssertEqual(try Data(contentsOf: imageURL), originalData, "Source file must never be overwritten")

        // Drop Shelf controller visibility toggles safely in headless tests
        let shelf = DropShelfPanelController.shared
        shelf.syncVisibility(enabled: true, appState: appState)
        XCTAssertTrue(shelf.isVisible)
        shelf.toggle(appState: appState)
        XCTAssertFalse(shelf.isVisible)
    }

    // MARK: - 4. .lcpipeline / .lcpreset Import & Export Roundtrip and Validation

    func testWorkflowSharingRoundtripCollisionResolutionAndValidation() throws {
        // 4A. Preset export -> import roundtrip & collision handling
        let originalPreset = SavedPreset(
            name: "Studio WebP Share",
            description: "High quality WebP preset",
            targetFormat: .webp,
            sourceCategoryConstraint: .image,
            options: ConversionOptions(
                preserveMetadata: false,
                overwriteExisting: false,
                imageQuality: 0.87,
                webpLossless: false
            ),
            isBuiltIn: true,
            isPinnedForQuickActions: true
        )
        let presetURL = sandbox.documentsURL.appendingPathComponent("Studio_WebP_Share.lcpreset")
        try WorkflowShareCoordinator.exportPreset(originalPreset, to: presetURL)

        let importedItem = try WorkflowShareCoordinator.importWorkflowFile(
            from: presetURL,
            existingPresetNames: ["Studio WebP Share"],
            existingPipelineNames: []
        )
        guard case .preset(let importedPreset) = importedItem else {
            return XCTFail("Expected imported item to be a preset")
        }
        XCTAssertNotEqual(importedPreset.id, originalPreset.id)
        XCTAssertFalse(importedPreset.isBuiltIn)
        XCTAssertFalse(importedPreset.isPinnedForQuickActions)
        XCTAssertNotEqual(importedPreset.name, originalPreset.name)
        XCTAssertTrue(importedPreset.name.hasPrefix("Studio WebP Share"))
        XCTAssertEqual(importedPreset.targetFormat, .webp)
        XCTAssertEqual(importedPreset.options.imageQuality, 0.87)

        // 4B. Pipeline export -> import roundtrip & collision handling
        let originalPipeline = AutomationPipeline(
            name: "Social Clean Pipeline",
            description: "Strip + Resize + WebP",
            isPinnedForQuickActions: true,
            isBuiltIn: true,
            steps: [
                PipelineStep(kind: .stripMetadata),
                PipelineStep(kind: .resizeImage, maxWidth: 1600, maxHeight: nil, preserveAspectRatio: true),
                PipelineStep(kind: .convertFormat, targetFormat: .webp, quality: 0.82)
            ]
        )
        let pipelineURL = sandbox.documentsURL.appendingPathComponent("Social_Clean.lcpipeline")
        try WorkflowShareCoordinator.exportPipeline(originalPipeline, to: pipelineURL)

        let importedPipelineItem = try WorkflowShareCoordinator.importWorkflowFile(
            from: pipelineURL,
            existingPresetNames: [],
            existingPipelineNames: ["social clean pipeline"]
        )
        guard case .pipeline(let importedPipeline) = importedPipelineItem else {
            return XCTFail("Expected imported item to be a pipeline")
        }
        XCTAssertNotEqual(importedPipeline.id, originalPipeline.id)
        XCTAssertFalse(importedPipeline.isBuiltIn)
        XCTAssertFalse(importedPipeline.isPinnedForQuickActions)
        XCTAssertNotEqual(importedPipeline.name, originalPipeline.name)
        XCTAssertEqual(importedPipeline.steps.count, 3)
        XCTAssertNotEqual(importedPipeline.steps[0].id, originalPipeline.steps[0].id)

        // 4C. Reject malformed JSON, unsupported schemaVersion, empty steps, and oversized (> 2 MB) files
        XCTAssertThrowsError(try WorkflowShareCoordinator.decodePreset(from: Data("{not valid json".utf8)))

        let badVersionJSON = """
        {
          "schemaVersion": 99,
          "exportedAt": "2026-12-08T00:00:00Z",
          "appVersion": "2.1.0",
          "preset": {
            "id": "\(UUID().uuidString)",
            "name": "Future Preset",
            "targetFormat": "png",
            "options": {},
            "outputNamingPolicy": {"standard":{}},
            "isBuiltIn": false,
            "isPinnedForQuickActions": false,
            "createdAt": "2026-12-08T00:00:00Z",
            "modifiedAt": "2026-12-08T00:00:00Z"
          }
        }
        """
        XCTAssertThrowsError(try WorkflowShareCoordinator.decodePreset(from: Data(badVersionJSON.utf8))) { error in
            XCTAssertEqual(error as? WorkflowShareError, .invalidSchemaVersion(99))
        }

        let emptyStepsPipeline = AutomationPipeline(name: "Empty", steps: [])
        let emptyStepsData = try WorkflowShareCoordinator.encodePipeline(emptyStepsPipeline)
        XCTAssertThrowsError(try WorkflowShareCoordinator.decodePipeline(from: emptyStepsData)) { error in
            XCTAssertEqual(error as? WorkflowShareError, .emptyPipelineSteps)
        }

        let oversizedURL = sandbox.documentsURL.appendingPathComponent("huge.lcpipeline")
        let hugeData = Data(repeating: UInt8(ascii: " "), count: Int(WorkflowShareCoordinator.maxImportFileSizeBytes) + 128)
        try hugeData.write(to: oversizedURL)
        XCTAssertThrowsError(try WorkflowShareCoordinator.importWorkflowFile(from: oversizedURL)) { error in
            guard case .fileTooLarge = error as? WorkflowShareError else {
                return XCTFail("Expected .fileTooLarge error, got \(error)")
            }
        }
    }

    // MARK: - 5. 820x580 Layout & Localization (EN & TR, Light & Dark)

    func testNewViewsAndUpdatedWorkspacesFit820x580InEnglishAndTurkish() {
        let appState = makeIsolatedAppState()
        let detailSize = NSSize(
            width: AppTheme.Layout.minWindowWidth - AppTheme.Layout.mainSidebarMin,
            height: AppTheme.Layout.minWindowHeight - 52
        )
        let onboardingSize = NSSize(width: 640, height: 480)

        func verifyLayout<V: View>(_ view: V, size: NSSize, label: String, localeID: String) {
            for appearanceName in [NSAppearance.Name.aqua, NSAppearance.Name.darkAqua] {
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
                XCTAssertFalse(host.view.fittingSize.width.isNaN, "[\(localeID)/\(appearanceName.rawValue)] \(label) width NaN")
                XCTAssertFalse(host.view.fittingSize.height.isNaN, "[\(localeID)/\(appearanceName.rawValue)] \(label) height NaN")
                XCTAssertLessThanOrEqual(
                    host.view.fittingSize.width,
                    size.width + 1.0,
                    "[\(localeID)/\(appearanceName.rawValue)] \(label) overflowed width"
                )
            }
        }

        for localeID in ["en", "tr"] {
            verifyLayout(
                OnboardingWelcomeSheetView(controller: OnboardingController()),
                size: onboardingSize,
                label: "OnboardingWelcomeSheetView",
                localeID: localeID
            )
            verifyLayout(
                SettingsView(),
                size: detailSize,
                label: "SettingsView",
                localeID: localeID
            )
            verifyLayout(
                PresetManagerView().environmentObject(appState),
                size: detailSize,
                label: "PresetManagerView",
                localeID: localeID
            )
            verifyLayout(
                PipelinesWorkspaceView().environmentObject(appState),
                size: detailSize,
                label: "PipelinesWorkspaceView",
                localeID: localeID
            )
        }
    }
}
