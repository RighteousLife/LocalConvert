import XCTest
import AppKit
import AppIntents
import CoreGraphics
import ImageIO
import PDFKit
import SwiftUI
@testable import LocalConvert

@MainActor
final class Milestone31AutomationShortcutsAndQuickActionsTests: XCTestCase {

    private var sandbox: TestSandbox!
    private var previousAppState: AppState?

    override func setUp() async throws {
        continueAfterFailure = false
        previousAppState = AppState.shared
        sandbox = try TestSandbox(runID: "M31-Automation-\(UUID().uuidString)")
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
        if let sandbox {
            _ = sandbox.cleanup()
        }
        sandbox = nil
        previousAppState = nil
    }

    // MARK: - Synthetic Fixture Helpers

    private func makeTestImageWithEXIF(name: String, width: Int = 240, height: Int = 160) throws -> URL {
        let cs = CGColorSpace(name: CGColorSpace.sRGB)!
        guard let ctx = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: cs,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            throw ConversionError.unknown("Unable to create test bitmap context")
        }
        ctx.setFillColor(red: 0.18, green: 0.45, blue: 0.85, alpha: 1.0)
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        ctx.setFillColor(red: 0.96, green: 0.72, blue: 0.14, alpha: 1.0)
        ctx.fillEllipse(in: CGRect(x: 40, y: 30, width: width - 80, height: height - 60))
        guard let cg = ctx.makeImage() else {
            throw ConversionError.unknown("Unable to render test image")
        }

        let url = sandbox.documentsURL.appendingPathComponent(name)
        guard let dest = CGImageDestinationCreateWithURL(url as CFURL, "public.jpeg" as CFString, 1, nil) else {
            throw ConversionError.unknown("Unable to create JPEG destination")
        }
        let props: [CFString: Any] = [
            kCGImagePropertyExifDictionary: [
                kCGImagePropertyExifUserComment: "Secret Test Camera Comment"
            ],
            kCGImagePropertyGPSDictionary: [
                kCGImagePropertyGPSLatitude: 41.0082,
                kCGImagePropertyGPSLongitude: 28.9784
            ]
        ]
        CGImageDestinationAddImage(dest, cg, props as CFDictionary)
        XCTAssertTrue(CGImageDestinationFinalize(dest))
        return url
    }

    private func makeSamplePDF(name: String) throws -> URL {
        let doc = PDFDocument()
        let pageRect = CGRect(x: 0, y: 0, width: 320, height: 240)
        let img = NSImage(size: pageRect.size, flipped: false) { rect in
            NSColor.systemBlue.setFill()
            rect.fill()
            return true
        }
        if let page = PDFPage(image: img) {
            doc.insert(page, at: 0)
        }
        let url = sandbox.documentsURL.appendingPathComponent(name)
        XCTAssertTrue(doc.write(to: url))
        return url
    }

    // MARK: - 1. Multi-Step Pipeline Runner & Temp Staging Cleanup

    func testPipelineRunnerExecutesSequentialStepsAtomicallyAndStripsMetadata() async throws {
        let inputURL = try makeTestImageWithEXIF(name: "vacation_photo.jpg", width: 240, height: 160)
        let originalData = try Data(contentsOf: inputURL)

        let pipeline = AutomationPipeline(
            name: "Web Clean & Shrink",
            description: "Strip EXIF -> Max 120px -> PNG -> Rename",
            steps: [
                PipelineStep(kind: .stripMetadata),
                PipelineStep(kind: .resizeImage, maxWidth: 120, maxHeight: nil, preserveAspectRatio: true),
                PipelineStep(kind: .convertFormat, targetFormat: .png, quality: 0.9),
                PipelineStep(kind: .renameOutput, filenameTemplate: "{name}_clean")
            ]
        )

        let res = try await PipelineRunner.run(
            pipeline: pipeline,
            inputURL: inputURL,
            outputDirectory: sandbox.outputsURL
        )

        XCTAssertEqual(res.executedStepsCount, 4)
        XCTAssertEqual(res.outputFormat, .png)
        XCTAssertTrue(FileManager.default.fileExists(atPath: res.outputURL.path))
        XCTAssertTrue(res.outputURL.lastPathComponent.hasPrefix("vacation_photo_clean"))
        XCTAssertEqual(res.outputURL.pathExtension.lowercased(), "png")
        XCTAssertNotEqual(res.outputURL.standardizedFileURL, inputURL.standardizedFileURL)

        // Original source file untouched
        XCTAssertEqual(try Data(contentsOf: inputURL), originalData)

        // Verify resized dimensions (240x160 -> 120x80) and stripped GPS/EXIF metadata
        let src = try XCTUnwrap(CGImageSourceCreateWithURL(res.outputURL as CFURL, nil))
        let props = try XCTUnwrap(CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any])
        XCTAssertEqual(props[kCGImagePropertyPixelWidth] as? Int, 120)
        XCTAssertEqual(props[kCGImagePropertyPixelHeight] as? Int, 80)
        XCTAssertNil(props[kCGImagePropertyGPSDictionary])
        XCTAssertNil((props[kCGImagePropertyExifDictionary] as? [CFString: Any])?[kCGImagePropertyExifUserComment])

        // Verify no intermediate localconvert-pipeline-* staging folders left in temp dir
        let leftover = (try? FileManager.default.contentsOfDirectory(atPath: FileManager.default.temporaryDirectory.path))?
            .filter { $0.hasPrefix("localconvert-pipeline-") } ?? []
        XCTAssertTrue(leftover.isEmpty, "Temporary staging directories leaked: \(leftover)")
    }

    // MARK: - 2. Watch Folder Backward Compatibility & Pipeline Validation

    func testWatchFolderLegacyDecodingAndPipelineValidation() throws {
        // Legacy JSON missing pipelineID decodes cleanly with pipelineID == nil
        let legacyRuleID = UUID()
        let presetID = SavedPreset.defaultTemplates[0].id
        let legacyJSON = """
        {
          "id": "\(legacyRuleID.uuidString)",
          "name": "Legacy Rule",
          "inputDirectoryPath": "\(sandbox.documentsURL.path)",
          "presetID": "\(presetID.uuidString)",
          "isEnabled": true,
          "isPaused": false,
          "includeSubdirectories": false,
          "outputDestination": { "subfolder": { "name": "Converted" } },
          "collisionPolicy": "Create Unique Filename",
          "settleDelaySeconds": 1.5,
          "maxStabilityWaitSeconds": 30.0,
          "createdAt": 0,
          "modifiedAt": 0,
          "lastStatus": { "disabled": {} }
        }
        """
        let decoded = try JSONDecoder().decode(WatchFolderRule.self, from: Data(legacyJSON.utf8))
        XCTAssertEqual(decoded.id, legacyRuleID)
        XCTAssertNil(decoded.pipelineID)

        // Pipeline-bound rule validates successfully when pipeline exists
        let starterPipeline = AutomationPipeline.starterTemplates[0]
        let pipeRule = WatchFolderRule(
            name: "Pipeline Rule",
            inputDirectoryPath: sandbox.documentsURL.path,
            presetID: UUID(), // Intentionally unrelated preset ID
            pipelineID: starterPipeline.id
        )
        let validation = WatchFolderValidator.validate(
            rule: pipeRule,
            existingRules: [],
            availablePresets: SavedPreset.defaultTemplates,
            availablePipelines: [starterPipeline]
        )
        XCTAssertTrue(validation.isValid, "Expected pipeline rule to validate cleanly: \(validation.errorMessage ?? "")")

        // Missing pipeline fails cleanly
        let brokenRule = WatchFolderRule(
            name: "Missing Pipeline Rule",
            inputDirectoryPath: sandbox.documentsURL.path,
            presetID: presetID,
            pipelineID: UUID()
        )
        let invalidResult = WatchFolderValidator.validate(
            rule: brokenRule,
            existingRules: [],
            availablePresets: SavedPreset.defaultTemplates,
            availablePipelines: [starterPipeline]
        )
        XCTAssertFalse(invalidResult.isValid)
    }

    // MARK: - 3. Native Apple Shortcuts (AppIntents) Execution & Entity Query

    func testAppIntentsPipelineQueryAndDirectExecution() async throws {
        let manager = PipelineManager(fileURL: AppStoragePaths.pipelinesFileURL)
        XCTAssertFalse(manager.pipelines.isEmpty)

        let query = AutomationPipelineEntityQuery(pipelinesProvider: {
            await MainActor.run { manager.pipelines }
        })
        let suggested = try await query.suggestedEntities()
        XCTAssertGreaterThanOrEqual(suggested.count, 4)

        let matched = try await query.entities(matching: "Web Photo")
        XCTAssertEqual(matched.first?.name, "Web Photo Optimizer")

        // Run RunPipelineIntent on synthetic photo
        let inputURL = try makeTestImageWithEXIF(name: "intent_photo.jpg", width: 180, height: 120)
        let webPipe = try XCTUnwrap(manager.pipelines.first(where: { $0.name == "Web Photo Optimizer" }))
        let runIntent = RunPipelineIntent(
            files: [IntentFile(fileURL: inputURL)],
            pipeline: AutomationPipelineEntity(pipeline: webPipe)
        )
        let pipelineOutputs = try await runIntent.execute(
            pipelinesOverride: manager.pipelines,
            destinationOverride: sandbox.outputsURL
        )
        XCTAssertEqual(pipelineOutputs.count, 1)
        XCTAssertEqual(pipelineOutputs.first?.fileURL?.pathExtension.lowercased(), "webp")

        // Run ConvertFileIntent
        let convIntent = ConvertFileIntent(
            files: [IntentFile(fileURL: inputURL)],
            targetFormat: .png,
            quality: .high
        )
        let convOutputs = try await convIntent.execute(destinationOverride: sandbox.outputsURL)
        XCTAssertEqual(convOutputs.count, 1)
        XCTAssertEqual(convOutputs.first?.fileURL?.pathExtension.lowercased(), "png")

        // Run CompressPDFIntent
        let pdfURL = try makeSamplePDF(name: "intent_doc.pdf")
        let pdfIntent = CompressPDFIntent(files: [IntentFile(fileURL: pdfURL)], profile: .balanced)
        let pdfOutputs = try await pdfIntent.execute(destinationOverride: sandbox.outputsURL)
        XCTAssertEqual(pdfOutputs.count, 1)
        XCTAssertTrue(FileManager.default.fileExists(atPath: try XCTUnwrap(pdfOutputs.first?.fileURL?.path)))
    }

    // MARK: - 4. Finder Quick Actions Manifest Roundtrip & URL Scheme Handoff

    func testQuickActionsPinnedManifestRoundtripAndSchemeRouting() throws {
        let inputURL = try makeTestImageWithEXIF(name: "finder_item.jpg", width: 80, height: 60)

        var preset = SavedPreset.defaultTemplates[0]
        preset.isPinnedForQuickActions = true
        var pipeline = AutomationPipeline.starterTemplates[0]
        pipeline.isPinnedForQuickActions = true

        QuickActionsFavoritesManifestStore.syncPinnedItems(
            presets: [preset],
            pipelines: [pipeline],
            manifestURL: AppStoragePaths.quickActionsManifestURL
        )

        let shortcuts = QuickActionURLRouter.loadPinnedShortcuts(from: AppStoragePaths.quickActionsManifestURL)
        XCTAssertEqual(shortcuts.count, 2)
        XCTAssertTrue(shortcuts.contains(where: { $0.kind == "pipeline" && $0.id == pipeline.id }))
        XCTAssertTrue(shortcuts.contains(where: { $0.kind == "preset" && $0.id == preset.id }))

        // Verify pinned URL passes LC-002 FinderHandoffHandler validation cleanly
        let pipeShortcut = try XCTUnwrap(shortcuts.first(where: { $0.kind == "pipeline" }))
        let pinnedSchemeURL = try XCTUnwrap(
            QuickActionURLRouter.makeSafePinnedActionSchemeURL(for: [inputURL], shortcut: pipeShortcut)
        )
        let parsed = FinderHandoffHandler.parseAndValidateSchemeURL(pinnedSchemeURL, allowPartialSuccess: true)
        guard case .success(let batch) = parsed else {
            return XCTFail("Expected valid parsed Quick Action URL")
        }
        XCTAssertEqual(batch.action, .open)
        XCTAssertEqual(batch.quickActionKind, "pipeline")
        XCTAssertEqual(batch.quickActionID, pipeline.id)
        XCTAssertEqual(batch.validURLs.map(\.standardizedFileURL), [inputURL.standardizedFileURL])
    }

    // MARK: - 5. Command Palette EN/TR, Localization & 820x580 Layout Verification

    func testCommandPalettePipelineSearchENAndTRAnd820x580Layout() throws {
        let artifacts = RecoveryArtifactManager(baseDirectoryURL: sandbox.recoveryArtifactsURL)
        let undo = UndoRedoCoordinator(journalDirectoryURL: sandbox.undoHistoryURL, artifactManager: artifacts)
        let history = HistoryManager(fileURL: sandbox.historyFileURL)
        let appState = AppState(
            undoCoordinator: undo,
            watchFolderStoreURL: sandbox.watchFoldersFileURL,
            historyManager: history,
            uitestingOutputDirectory: sandbox.outputsURL
        )

        let pipelines = PipelineManager.shared.pipelines
        let items = CommandPaletteCatalog.buildItems(presets: PresetManager.shared.presets, pipelines: pipelines)

        for query in ["pipeline", "zincir", "iş akışı", "Web Photo Optimizer"] {
            let results = CommandPaletteSearchEngine.search(query: query, in: items)
            let matchedPipe = results.first {
                if case .pipeline = $0.action { return true }
                return false
            }
            XCTAssertNotNil(matchedPipe, "Expected Command Palette query '\(query)' to match an AutomationPipeline")
            if let matchedPipe {
                CommandPaletteRouter.execute(matchedPipe, appState: appState)
                XCTAssertEqual(appState.selectedTab, .presets)
                XCTAssertEqual(PresetManager.shared.requestedSection, .pipelines)
            }
        }

        for language in ["en", "tr"] {
            let root = ContentView(
                undoCoordinator: undo,
                undoMenu: UndoMenuController(coordinator: undo),
                commandPalette: CommandPaletteController(),
                shortcutsController: KeyboardShortcutsSheetController(isPresented: false),
                quickQRController: QuickQRGeneratorController(isPresented: false),
                duplicateFinderController: DuplicateFinderSheetController(isPresented: false),
                folderAnalyzerController: FolderSpaceAnalyzerSheetController(isPresented: false),
                reduceFileSizeController: ReduceFileSizeSheetController(isPresented: false),
                textAndArchiveController: TextAndArchiveUtilityController(isPresented: false),
                metadataManager: MetadataManager(undoCoordinator: undo, artifactManager: artifacts, historyManager: history)
            )
            .environmentObject(appState)
            .environment(\.locale, Locale(identifier: language))

            let window = NSWindow(
                contentRect: NSRect(x: 40, y: 40, width: 820, height: 580),
                styleMask: [.titled, .closable, .resizable, .fullSizeContentView],
                backing: .buffered,
                defer: false
            )
            window.isReleasedWhenClosed = false
            window.contentViewController = NSHostingController(rootView: root)
            defer { window.close() }

            let steps: [(String, () -> Void)] = [
                ("Presets", {
                    PresetManager.shared.requestedSection = .presets
                    appState.selectedTab = .presets
                }),
                ("Pipelines", {
                    PresetManager.shared.requestedSection = .pipelines
                    appState.selectedTab = .presets
                }),
                ("WatchFolders", {
                    PresetManager.shared.requestedSection = .watchFolders
                    appState.selectedTab = .presets
                }),
                ("SettingsAutomation", {
                    SettingsNavigationCoordinator.shared.requestedTab = .automation
                    appState.selectedTab = .settings
                })
            ]

            for (label, action) in steps {
                action()
                for sz in [CGSize(width: 820, height: 580), CGSize(width: 1240, height: 760)] {
                    var frame = window.frame
                    frame.size = sz
                    window.setFrame(frame, display: true)
                    window.contentView?.layoutSubtreeIfNeeded()
                    RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.04))
                    window.contentView?.layoutSubtreeIfNeeded()

                    guard let content = window.contentView else {
                        XCTFail("Missing window contentView")
                        continue
                    }
                    checkControlsWithinBounds(
                        in: content,
                        contentBounds: content.bounds,
                        label: "\(language)/\(label)@\(Int(sz.width))x\(Int(sz.height))"
                    )
                }
            }
        }
    }

    // MARK: - Optional README Showcase Screenshot Exporter (Only Runs when LOCALCONVERT_CAPTURE_README_SHOTS=1)

    func testCaptureREADMEShowcaseScreenshotsWhenRequested() throws {
        guard ProcessInfo.processInfo.environment["LOCALCONVERT_CAPTURE_README_SHOTS"] == "1" else {
            return
        }

        let repoRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let outDir = repoRoot
            .appendingPathComponent("docs", isDirectory: true)
            .appendingPathComponent("screenshots", isDirectory: true)
        try FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)

        let artifacts = RecoveryArtifactManager(baseDirectoryURL: sandbox.recoveryArtifactsURL)
        let undo = UndoRedoCoordinator(journalDirectoryURL: sandbox.undoHistoryURL, artifactManager: artifacts)
        let history = HistoryManager(fileURL: sandbox.historyFileURL)
        let appState = AppState(
            undoCoordinator: undo,
            watchFolderStoreURL: sandbox.watchFoldersFileURL,
            historyManager: history,
            uitestingOutputDirectory: sandbox.outputsURL
        )

        let photoURL = try makeTestImageWithEXIF(name: "studio_sample.jpg", width: 800, height: 540)
        let pdfURL = try makeSamplePDF(name: "quarterly_report.pdf")
        appState.addFiles(urls: [photoURL, pdfURL])
        appState.dropFeedbackText = nil
        appState.videoToolboxStore.selectedSection = .subtitles
        appState.imageToolboxStore.selectedSection = .backgroundRemoval
        PresetManager.shared.requestedSection = .pipelines

        let defaults = AppStoragePaths.userDefaults
        let previousAppearanceMode = defaults.object(forKey: "settings.appearanceMode")
        defer {
            if let previousAppearanceMode {
                defaults.set(previousAppearanceMode, forKey: "settings.appearanceMode")
            } else {
                defaults.removeObject(forKey: "settings.appearanceMode")
            }
        }

        let paletteController = CommandPaletteController()
        let root = ContentView(
            undoCoordinator: undo,
            undoMenu: UndoMenuController(coordinator: undo),
            commandPalette: paletteController,
            shortcutsController: KeyboardShortcutsSheetController(isPresented: false),
            quickQRController: QuickQRGeneratorController(isPresented: false),
            duplicateFinderController: DuplicateFinderSheetController(isPresented: false),
            folderAnalyzerController: FolderSpaceAnalyzerSheetController(isPresented: false),
            reduceFileSizeController: ReduceFileSizeSheetController(isPresented: false),
            textAndArchiveController: TextAndArchiveUtilityController(isPresented: false),
            metadataManager: MetadataManager(undoCoordinator: undo, artifactManager: artifacts, historyManager: history)
        )
        .environmentObject(appState)
        .environment(\.locale, Locale(identifier: "en"))

        let targetFrame = NSRect(x: 80, y: 80, width: 1180, height: 700)
        let window = NSWindow(
            contentRect: targetFrame,
            styleMask: [.titled, .closable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.isReleasedWhenClosed = false
        let hosting = NSHostingController(rootView: root)
        hosting.sizingOptions = []
        window.contentViewController = hosting
        window.setFrame(targetFrame, display: true)
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        defer { window.close() }

        func collectViews(in view: NSView) -> [NSView] {
            var result: [NSView] = [view]
            for sub in view.subviews {
                result.append(contentsOf: collectViews(in: sub))
            }
            return result
        }

        func findSplitViewController(in vc: NSViewController) -> NSSplitViewController? {
            if let svc = vc as? NSSplitViewController {
                return svc
            }
            for child in vc.children {
                if let found = findSplitViewController(in: child) {
                    return found
                }
            }
            return nil
        }

        func snap(name: String, appearance: NSAppearance.Name, settleDelay: TimeInterval = 0.25, setup: () -> Void) throws {
            let mode = appearance == .darkAqua ? AppearanceMode.dark.rawValue : AppearanceMode.light.rawValue
            defaults.set(mode, forKey: "settings.appearanceMode")
            let nsAppearance = NSAppearance(named: appearance)
            window.appearance = nsAppearance
            window.backgroundColor = appearance == .darkAqua
                ? NSColor(calibratedRed: 0.11, green: 0.11, blue: 0.12, alpha: 1.0)
                : NSColor(calibratedRed: 0.96, green: 0.96, blue: 0.97, alpha: 1.0)
            setup()
            appState.dropFeedbackText = nil
            window.setFrame(targetFrame, display: true)
            RunLoop.main.run(until: Date(timeIntervalSinceNow: settleDelay))
            appState.dropFeedbackText = nil
            window.setFrame(targetFrame, display: true)
            window.contentView?.layoutSubtreeIfNeeded()
            window.displayIfNeeded()
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.15))

            let fileURL = outDir.appendingPathComponent(name)
            try? FileManager.default.removeItem(at: fileURL)

            if window.windowNumber > 0 {
                let proc = Process()
                proc.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
                proc.arguments = ["-x", "-o", "-l", String(window.windowNumber), fileURL.path]
                proc.standardOutput = FileHandle.nullDevice
                proc.standardError = FileHandle.nullDevice
                if (try? proc.run()) != nil {
                    proc.waitUntilExit()
                    if proc.terminationStatus == 0,
                       let attrs = try? FileManager.default.attributesOfItem(atPath: fileURL.path),
                       let size = attrs[.size] as? NSNumber,
                       size.intValue > 1024 {
                        return
                    }
                }
            }

            if ProcessInfo.processInfo.environment["LOCALCONVERT_COLLAPSE_SIDEBAR_SHOTS"] == "1",
               let svc = findSplitViewController(in: hosting) {
                svc.splitViewItems.first?.isCollapsed = true
                window.setFrame(targetFrame, display: true)
                window.contentView?.layoutSubtreeIfNeeded()
                RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.12))
            }

            guard let targetView = window.contentView?.superview ?? window.contentView else {
                XCTFail("Failed to locate window root view for \(name)")
                return
            }

            let allViews = collectViews(in: targetView)
            let vevs = allViews.compactMap { $0 as? NSVisualEffectView }
            let savedVEVs = vevs.map { ($0, $0.blendingMode, $0.state, $0.appearance) }
            for vev in vevs {
                vev.blendingMode = .withinWindow
                vev.state = .active
                vev.appearance = nsAppearance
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

            targetView.layoutSubtreeIfNeeded()
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.08))
            guard let rep = targetView.bitmapImageRepForCachingDisplay(in: targetView.bounds) else {
                XCTFail("Failed to capture bitmap for \(name)")
                return
            }
            targetView.cacheDisplay(in: targetView.bounds, to: rep)
            guard let pngData = rep.representation(using: .png, properties: [:]) else {
                XCTFail("Failed to encode PNG for \(name)")
                return
            }
            try pngData.write(to: fileURL, options: .atomic)
        }

        try snap(name: "convert-dark.png", appearance: .darkAqua) {
            appState.selectedTab = .convert
        }
        try snap(name: "convert-light.png", appearance: .aqua) {
            appState.selectedTab = .convert
        }
        try snap(name: "video-toolbox-subtitles.png", appearance: .darkAqua) {
            appState.selectedTab = .videoToolbox
            appState.videoToolboxStore.selectedSection = .subtitles
        }
        try snap(name: "image-toolbox-bg-removal.png", appearance: .darkAqua, settleDelay: 0.7) {
            appState.selectedTab = .imageToolbox
            appState.imageToolboxStore.selectedSection = .backgroundRemoval
        }
        try snap(name: "presets-pipelines.png", appearance: .darkAqua) {
            PresetManager.shared.requestedSection = .pipelines
            appState.selectedTab = .presets
        }
        try snap(name: "command-palette.png", appearance: .darkAqua) {
            appState.selectedTab = .convert
            paletteController.isPresented = true
        }
        paletteController.isPresented = false
    }

    private func checkControlsWithinBounds(in view: NSView, contentBounds: CGRect, label: String) {
        guard !view.isHidden, view.alphaValue > 0.01 else { return }
        if (view is NSButton && !(view is NSPopUpButton)) || view is NSSegmentedControl {
            let rect = view.convert(view.bounds, to: nil)
            XCTAssertGreaterThan(rect.width, 1.0, "[\(label)] Collapsed control \(type(of: view))")
            XCTAssertLessThanOrEqual(rect.maxX, contentBounds.maxX + 2.0, "[\(label)] Control overflows right edge: \(rect) vs \(contentBounds)")
            XCTAssertGreaterThanOrEqual(rect.minX, contentBounds.minX - 2.0, "[\(label)] Control overflows left edge: \(rect) vs \(contentBounds)")
        }
        for sub in view.subviews {
            checkControlsWithinBounds(in: sub, contentBounds: contentBounds, label: label)
        }
    }
}
