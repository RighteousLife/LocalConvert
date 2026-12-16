import XCTest
import AppKit
import Carbon.HIToolbox
import CoreGraphics
import ImageIO
import SwiftUI
import UniformTypeIdentifiers
@testable import LocalConvert

@MainActor
private final class MockGlobalHotkeyRegistrar: GlobalHotkeyRegistering {
    var registered: [UInt32: (keyCode: UInt32, modifiers: UInt32, handler: @MainActor () -> Void)] = [:]
    var unregisterCalls: [UInt32] = []
    var unregisterAllCount: Int = 0
    var shouldSucceed: Bool = true

    func register(id: UInt32, keyCode: UInt32, modifiers: UInt32, handler: @escaping @MainActor () -> Void) -> Bool {
        guard shouldSucceed else { return false }
        registered[id] = (keyCode, modifiers, handler)
        return true
    }

    func unregister(id: UInt32) {
        unregisterCalls.append(id)
        registered.removeValue(forKey: id)
    }

    func unregisterAll() {
        unregisterAllCount += 1
        registered.removeAll()
    }
}

@MainActor
final class Milestone36CLIFolderMirrorHotkeysMetadataAndSettingsTests: XCTestCase {

    private var sandbox: TestSandbox!
    private var previousAppState: AppState?

    override func setUp() async throws {
        continueAfterFailure = false
        previousAppState = AppState.shared
        sandbox = try TestSandbox(runID: "M36-\(UUID().uuidString)")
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

    // MARK: - 1. Headless CLI & Installer

    func testHeadlessCLIParserAndCLIBridgeInstallerContracts() throws {
        // Guard suppresses CLI auto-entry under XCTest
        XCTAssertFalse(
            HeadlessCLIParser.shouldHandleProcessArguments(
                ["/Applications/LocalConvert.app/Contents/MacOS/LocalConvert", "--cli", "--help"],
                environment: ["XCTestConfigurationFilePath": "/tmp/test.xctestconfiguration"]
            )
        )
        XCTAssertTrue(
            HeadlessCLIParser.shouldHandleProcessArguments(
                ["/Applications/LocalConvert.app/Contents/MacOS/LocalConvert", "--cli", "--help"],
                environment: [:]
            )
        )
        XCTAssertFalse(
            HeadlessCLIParser.shouldHandleProcessArguments(
                ["/Applications/LocalConvert.app/Contents/MacOS/LocalConvert"],
                environment: [:]
            )
        )

        let cwd = sandbox.temporaryURL
        let convertCmd = try HeadlessCLIParser.parse(
            arguments: ["localconvert", "--cli", "convert", "photo.png", "--to", "webp", "--quality", "82", "--preserve-structure", "--json"],
            currentDirectoryURL: cwd
        )
        if case let .convert(inputs, target, _, quality, preserve, json) = convertCmd {
            XCTAssertEqual(inputs.map(\.lastPathComponent), ["photo.png"])
            XCTAssertEqual(target, "webp")
            XCTAssertEqual(quality, 82)
            XCTAssertTrue(preserve)
            XCTAssertTrue(json)
        } else {
            XCTFail("Expected .convert command")
        }

        let pipeCmd = try HeadlessCLIParser.parse(
            arguments: ["localconvert", "pipeline", "Social Pack", "clip.mp4", "--json"],
            currentDirectoryURL: cwd
        )
        if case let .pipeline(identifier, inputs, _, json) = pipeCmd {
            XCTAssertEqual(identifier, "Social Pack")
            XCTAssertEqual(inputs.map(\.lastPathComponent), ["clip.mp4"])
            XCTAssertTrue(json)
        } else {
            XCTFail("Expected .pipeline command")
        }

        XCTAssertThrowsError(try HeadlessCLIParser.parse(arguments: ["localconvert", "convert", "a.png", "--quality", "105"], currentDirectoryURL: cwd))
        XCTAssertThrowsError(try HeadlessCLIParser.parse(arguments: ["localconvert", "convert", "a.png"], currentDirectoryURL: cwd))

        // Installer script & /usr/local/bin symlink test in sandbox
        let sysLink = sandbox.temporaryURL.appendingPathComponent("usr-local-bin/localconvert")
        try FileManager.default.createDirectory(at: sysLink.deletingLastPathComponent(), withIntermediateDirectories: true)
        let installer = CLIBridgeInstaller(
            baseDirectory: sandbox.temporaryURL,
            appBundlePathOverride: "/Applications/LocalConvert.app",
            systemSymlinkURL: sysLink
        )
        let script = installer.renderLauncherScript()
        XCTAssertTrue(script.hasPrefix("#!/usr/bin/env bash"))
        XCTAssertFalse(script.contains("--args"))
        XCTAssertTrue(script.contains("open -a \"$APP_TARGET\""))
        XCTAssertTrue(script.contains("exec \"$APP_EXEC\" --cli \"$@\""))

        let linkStatus = try installer.linkInUsrLocalBin()
        XCTAssertTrue(linkStatus.isLinked)
        let dest = try FileManager.default.destinationOfSymbolicLink(atPath: sysLink.path)
        XCTAssertEqual(dest, installer.scriptURL.path)
    }

    func testHeadlessCLIRunnerEndToEndConvertAndRemoveBackground() async throws {
        let helpRes = await HeadlessCLIRunner.run(arguments: ["localconvert", "--cli", "--help"], currentDirectoryURL: sandbox.temporaryURL)
        XCTAssertEqual(helpRes.exitCode, 0)
        XCTAssertTrue(helpRes.stdout.contains("Usage: localconvert"))

        let verRes = await HeadlessCLIRunner.run(arguments: ["localconvert", "--cli", "--version"], currentDirectoryURL: sandbox.temporaryURL)
        XCTAssertEqual(verRes.exitCode, 0)
        XCTAssertTrue(verRes.stdout.contains("LocalConvert"))

        let srcPNG = sandbox.temporaryURL.appendingPathComponent("cli_sample.png")
        try makeSolidPNG(at: srcPNG, width: 64, height: 64, r: 40, g: 130, b: 220)
        let cliOutDir = sandbox.outputsURL.appendingPathComponent("cli-out", isDirectory: true)
        try FileManager.default.createDirectory(at: cliOutDir, withIntermediateDirectories: true)

        let convertRes = await HeadlessCLIRunner.run(
            arguments: ["localconvert", "--cli", "convert", srcPNG.path, "--to", "webp", "--quality", "80", "--output", cliOutDir.path, "--json"],
            currentDirectoryURL: sandbox.temporaryURL
        )
        XCTAssertEqual(convertRes.exitCode, 0, "stderr: \(convertRes.stderr)")
        let jsonObj = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(convertRes.stdout.utf8)) as? [String: Any])
        XCTAssertEqual(jsonObj["ok"] as? Bool, true)
        XCTAssertTrue(FileManager.default.fileExists(atPath: cliOutDir.appendingPathComponent("cli_sample.webp").path))

        // Remove-bg headless
        let subjectPNG = sandbox.temporaryURL.appendingPathComponent("cli_subject.png")
        try makeForegroundPNG(at: subjectPNG, width: 120, height: 120)
        let bgOutDir = sandbox.outputsURL.appendingPathComponent("cli-bg", isDirectory: true)
        try FileManager.default.createDirectory(at: bgOutDir, withIntermediateDirectories: true)

        let bgRes = await HeadlessCLIRunner.run(
            arguments: ["localconvert", "--cli", "remove-bg", subjectPNG.path, "--format", "png", "--output", bgOutDir.path, "--json"],
            currentDirectoryURL: sandbox.temporaryURL
        )
        XCTAssertEqual(bgRes.exitCode, 0, "stderr: \(bgRes.stderr)")
        let bgJson = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(bgRes.stdout.utf8)) as? [String: Any])
        XCTAssertEqual(bgJson["ok"] as? Bool, true)
        let bgOutputs = try XCTUnwrap(bgJson["outputs"] as? [String])
        XCTAssertEqual(bgOutputs.count, 1)
        XCTAssertTrue(FileManager.default.fileExists(atPath: bgOutputs[0]))
    }

    // MARK: - 2. Recursive Folder Mirroring & Traversal Guards

    func testRecursiveFolderMirroringPreservesHierarchyAndRejectsTraversal() async throws {
        XCTAssertTrue(OutputManager.sanitizedRelativeSubdirectoryComponents(from: "../escape").isEmpty)
        XCTAssertTrue(OutputManager.sanitizedRelativeSubdirectoryComponents(from: "safe/../escape").isEmpty)
        XCTAssertTrue(OutputManager.sanitizedRelativeSubdirectoryComponents(from: "/abs/path").isEmpty)
        XCTAssertEqual(OutputManager.sanitizedRelativeSubdirectoryComponents(from: "2026/Trip"), ["2026", "Trip"])

        let importRoot = sandbox.temporaryURL.appendingPathComponent("AlbumRoot", isDirectory: true)
        let dirA = importRoot.appendingPathComponent("A", isDirectory: true)
        let dirB = dirA.appendingPathComponent("B", isDirectory: true)
        try FileManager.default.createDirectory(at: dirB, withIntermediateDirectories: true)

        let file1 = dirA.appendingPathComponent("x.png")
        let file2 = dirB.appendingPathComponent("y.png")
        try makeSolidPNG(at: file1, width: 32, height: 32, r: 200, g: 50, b: 50)
        try makeSolidPNG(at: file2, width: 32, height: 32, r: 50, g: 200, b: 50)

        // Outside symlink inside importRoot must be excluded
        let outsideFile = sandbox.temporaryURL.appendingPathComponent("outside.png")
        try makeSolidPNG(at: outsideFile, width: 16, height: 16, r: 10, g: 10, b: 10)
        let escapeLink = dirA.appendingPathComponent("escape_link.png")
        try? FileManager.default.createSymbolicLink(atPath: escapeLink.path, withDestinationPath: outsideFile.path)

        let artifacts = RecoveryArtifactManager(baseDirectoryURL: sandbox.recoveryArtifactsURL)
        let undo = UndoRedoCoordinator(journalDirectoryURL: sandbox.undoHistoryURL, artifactManager: artifacts)
        let history = HistoryManager(fileURL: sandbox.historyFileURL)
        let appState = AppState(
            undoCoordinator: undo,
            watchFolderStoreURL: sandbox.watchFoldersFileURL,
            historyManager: history
        )

        appState.pendingFolderURLs = [importRoot]
        appState.importFilesFromPendingFolders()
        XCTAssertEqual(appState.droppedFiles.count, 2)

        for idx in appState.droppedFiles.indices {
            appState.droppedFiles[idx].selectedOutputFormat = .webp
        }

        let mirrorOutRoot = sandbox.outputsURL.appendingPathComponent("MirrorOut", isDirectory: true)
        try FileManager.default.createDirectory(at: mirrorOutRoot, withIntermediateDirectories: true)
        appState.outputLocation = .customFolder
        appState.customOutputDirectory = mirrorOutRoot
        appState.preserveFolderStructure = true

        appState.convertAll()
        let deadline = Date().addingTimeInterval(15)
        while appState.isConverting && Date() < deadline {
            try await Task.sleep(nanoseconds: 50_000_000)
        }

        XCTAssertTrue(FileManager.default.fileExists(atPath: mirrorOutRoot.appendingPathComponent("A/x.webp").path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: mirrorOutRoot.appendingPathComponent("A/B/y.webp").path))
        XCTAssertEqual(
            OutputManager.lastUsedDirectory?.resolvingSymlinksInPath().standardizedFileURL,
            mirrorOutRoot.resolvingSymlinksInPath().standardizedFileURL
        )
    }

    // MARK: - 3. System-Wide Global Hotkeys

    func testGlobalHotkeyManagerConflictsPersistenceAndTestGuard() throws {
        let mock = MockGlobalHotkeyRegistrar()
        let manager = GlobalHotkeyManager(registrar: mock, isTestEnvironment: true)

        let defaults = UserDefaults(suiteName: sandbox.userDefaultsSuiteName)!
        let settings = AppSettings(defaults: defaults)
        var bindings = settings.globalHotkeyBindings
        XCTAssertTrue(bindings.isEmpty)

        let bindingA = HotkeyBinding(
            keyCode: UInt32(kVK_ANSI_B),
            carbonModifiers: UInt32(optionKey | shiftKey),
            displayString: "⌥⇧B"
        )
        let res1 = manager.updateBinding(bindingA, for: .clipboardRemoveBackground, currentBindings: &bindings, appState: nil)
        XCTAssertEqual(res1, .updated)
        XCTAssertEqual(mock.registered.count, 1)

        // Duplicate binding conflict against another action
        let conflictRes = manager.updateBinding(bindingA, for: .clipboardOCR, currentBindings: &bindings, appState: nil)
        XCTAssertEqual(conflictRes, .conflict(existingAction: .clipboardRemoveBackground))

        // Persist & reload in AppSettings
        settings.globalHotkeyBindings = bindings
        let reloaded = AppSettings(defaults: defaults).globalHotkeyBindings
        XCTAssertEqual(reloaded[.clipboardRemoveBackground], bindingA)

        manager.unregisterAll()
        XCTAssertTrue(mock.registered.isEmpty)

        // Default Carbon registrar in XCTest environment suppresses live OS hotkey registration
        let guardedLive = GlobalHotkeyManager(registrar: nil, isTestEnvironment: true)
        XCTAssertTrue(guardedLive.isLiveCarbonRegistrationSuppressed)
        var guardBindings: [GlobalHotkeyAction: HotkeyBinding] = [:]
        let guardRes = guardedLive.updateBinding(bindingA, for: .toggleDropShelf, currentBindings: &guardBindings, appState: nil)
        XCTAssertEqual(guardRes, .updated)

        // Registrar failure path returns .registrationFailed cleanly
        mock.shouldSucceed = false
        let failRes = manager.updateBinding(
            HotkeyBinding(keyCode: UInt32(kVK_ANSI_O), carbonModifiers: UInt32(optionKey | shiftKey), displayString: "⌥⇧O"),
            for: .clipboardOCR,
            currentBindings: &bindings,
            appState: nil
        )
        XCTAssertEqual(failRes, .registrationFailed)
    }

    // MARK: - 4. Batch Metadata & EXIF Date Shifting

    func testBatchMetadataEditorShiftsEXIFDatesAndWritesTagsPreservingCameraInfo() async throws {
        let srcJPG = sandbox.temporaryURL.appendingPathComponent("camera_photo.jpg")
        try makeJPEGWithEXIF(
            at: srcJPG,
            dateTimeOriginal: "2024:06:15 10:00:00",
            make: "LocalConvertCam",
            model: "LC-M36"
        )
        let originalData = try Data(contentsOf: srcJPG)

        let shift = EXIFDateShift(days: 1, hours: 2, minutes: 15)
        let previews = await BatchMetadataEditorService.preview(urls: [srcJPG], dateShift: shift)
        XCTAssertEqual(previews.count, 1)
        XCTAssertNotNil(previews[0].originalDate)
        XCTAssertNotNil(previews[0].shiftedDate)
        if let orig = previews[0].originalDate, let shifted = previews[0].shiftedDate {
            XCTAssertEqual(shifted.timeIntervalSince(orig), shift.totalOffsetSeconds, accuracy: 1.0)
        }

        let outDir = sandbox.outputsURL.appendingPathComponent("batch-meta", isDirectory: true)
        let request = BatchMetadataEditRequest(
            dateShift: shift,
            author: "Ada Lovelace",
            copyright: "© 2026 LocalConvert",
            title: "Batch Edited Photo",
            descriptionText: "Calibrated timestamp",
            keywords: ["studio", "exif"],
            stripGPS: true
        )
        let results = try await BatchMetadataEditorService.applyBatch(
            urls: [srcJPG],
            request: request,
            outputDirectory: outDir
        )
        XCTAssertEqual(results.count, 1)
        let outURL = results[0].outputURL
        XCTAssertTrue(FileManager.default.fileExists(atPath: outURL.path))
        XCTAssertEqual(try Data(contentsOf: srcJPG), originalData, "Original JPEG must never be modified")

        guard let imgSource = CGImageSourceCreateWithURL(outURL as CFURL, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(imgSource, 0, nil) as? [String: Any] else {
            return XCTFail("Could not read metadata from output JPEG")
        }
        let exif = props[kCGImagePropertyExifDictionary as String] as? [String: Any]
        let tiff = props[kCGImagePropertyTIFFDictionary as String] as? [String: Any]
        let iptc = props[kCGImagePropertyIPTCDictionary as String] as? [String: Any]

        XCTAssertEqual(exif?[kCGImagePropertyExifDateTimeOriginal as String] as? String, "2024:06:16 12:15:00")
        XCTAssertEqual(tiff?[kCGImagePropertyTIFFDateTime as String] as? String, "2024:06:16 12:15:00")
        XCTAssertEqual(tiff?[kCGImagePropertyTIFFMake as String] as? String, "LocalConvertCam")
        XCTAssertEqual(tiff?[kCGImagePropertyTIFFModel as String] as? String, "LC-M36")
        XCTAssertEqual(tiff?[kCGImagePropertyTIFFArtist as String] as? String, "Ada Lovelace")
        XCTAssertEqual(tiff?[kCGImagePropertyTIFFCopyright as String] as? String, "© 2026 LocalConvert")
        XCTAssertEqual(iptc?[kCGImagePropertyIPTCObjectName as String] as? String, "Batch Edited Photo")
        XCTAssertNil(props[kCGImagePropertyGPSDictionary as String])
    }

    // MARK: - 5. Sub-Category Visibility & 820x580 Settings 5-Tab EN/TR Layout

    func testSubCategoryVisibilityInvariantBackwardCompatAndCommandPalette() throws {
        // Legacy SidebarConfiguration JSON without hiddenSubCategoryIDs decodes cleanly
        let legacyJSON = #"{"orderedTabIDs":["Convert","Settings"],"hiddenTabIDs":["Changes"]}"#
        let decodedLegacy = try JSONDecoder().decode(SidebarConfiguration.self, from: Data(legacyJSON.utf8))
        XCTAssertTrue(decodedLegacy.hiddenSubCategoryIDs.isEmpty)

        // All 6 multi-section studios keep at least 1 visible sub-category
        var config = SidebarConfiguration()
        for tab in [AppNavigationTab.pdfToolbox, .imageToolbox, .videoToolbox, .audioWorkspace, .utilities, .presets] {
            let subs = SidebarConfiguration.subCategories(for: tab)
            XCTAssertGreaterThanOrEqual(subs.count, 3)
            for sub in subs.dropLast() {
                config.setSubCategory(sub.id, in: tab, visible: false)
            }
            let remaining = config.visibleSubCategories(for: tab)
            XCTAssertEqual(remaining.count, 1)
            XCTAssertFalse(config.canHideSubCategory(remaining[0].id, in: tab))
            // Attempting to hide last item must be ignored
            config.setSubCategory(remaining[0].id, in: tab, visible: false)
            XCTAssertEqual(config.visibleSubCategories(for: tab).count, 1)
        }

        // Round-trip encode/decode via AppSettings
        let defaults = UserDefaults(suiteName: sandbox.userDefaultsSuiteName)!
        let settings = AppSettings(defaults: defaults)
        settings.sidebarConfiguration = config
        XCTAssertEqual(AppSettings(defaults: defaults).sidebarConfiguration.hiddenSubCategoryIDs, config.hiddenSubCategoryIDs)

        settings.resetSidebarConfiguration()
        XCTAssertTrue(settings.sidebarConfiguration.isDefault)
        XCTAssertTrue(settings.sidebarConfiguration.hiddenSubCategoryIDs.isEmpty)

        // Command Palette EN/TR routing for batch metadata / EXIF shift
        let items = CommandPaletteCatalog.buildItems(presets: [])
        for query in ["exif shift", "tarih kaydır", "metadata edit"] {
            let matches = CommandPaletteSearchEngine.search(query: query, in: items)
            XCTAssertTrue(matches.contains(where: { $0.action == .navigationTab(.metadata) }), "Missing metadata route for '\(query)'")
        }
    }

    func testSettingsAll5TabsRenderCleanlyAt820x580InENAndTR() {
        for language in ["en", "tr"] {
            let window = NSWindow(
                contentRect: NSRect(x: 40, y: 40, width: 820, height: 580),
                styleMask: [.titled, .closable, .resizable],
                backing: .buffered,
                defer: false
            )
            window.isReleasedWhenClosed = false
            window.contentViewController = NSHostingController(
                rootView: SettingsView()
                    .environment(\.locale, Locale(identifier: language))
            )
            // Assigning contentViewController shrinks the window to the view's minimum size
            // (460x420); explicitly restore the target 820x580 LC-019 window content size.
            window.setContentSize(NSSize(width: 820, height: 580))
            window.layoutIfNeeded()
            defer { window.close() }

            for tab in SettingsTabSelection.allCases {
                SettingsNavigationCoordinator.shared.requestedTab = tab
                window.setContentSize(NSSize(width: 820, height: 580))
                window.contentView?.layoutSubtreeIfNeeded()
                RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05))
                window.contentView?.layoutSubtreeIfNeeded()
                if let content = window.contentView {
                    XCTAssertEqual(content.bounds.width, 820, accuracy: 1.0, "[\(language)/Settings/\(tab.rawValue)] Expected 820pt window content width")
                    checkControlsWithinBounds(in: content, contentBounds: content.bounds, label: "\(language)/Settings/\(tab.rawValue)")
                }
            }
        }
    }

    // MARK: - Helpers

    private func makeSolidPNG(at url: URL, width: Int, height: Int, r: UInt8, g: UInt8, b: UInt8) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let cs = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        var pixels = [UInt8](repeating: 255, count: width * height * 4)
        for i in stride(from: 0, to: pixels.count, by: 4) {
            pixels[i] = r
            pixels[i + 1] = g
            pixels[i + 2] = b
            pixels[i + 3] = 255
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
            throw NSError(domain: "M36Tests", code: 1)
        }
        CGImageDestinationAddImage(dest, img, nil)
        XCTAssertTrue(CGImageDestinationFinalize(dest))
    }

    private func makeForegroundPNG(at url: URL, width: Int, height: Int) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let cs = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: cs,
            bitmapInfo: CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            throw NSError(domain: "M36Tests", code: 2)
        }
        ctx.setFillColor(red: 0.96, green: 0.96, blue: 0.97, alpha: 1.0)
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        ctx.setFillColor(red: 0.15, green: 0.25, blue: 0.72, alpha: 1.0)
        ctx.fillEllipse(in: CGRect(x: width / 4, y: height / 4, width: width / 2, height: height / 2))
        guard let img = ctx.makeImage(),
              let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else {
            throw NSError(domain: "M36Tests", code: 3)
        }
        CGImageDestinationAddImage(dest, img, nil)
        XCTAssertTrue(CGImageDestinationFinalize(dest))
    }

    private func makeJPEGWithEXIF(at url: URL, dateTimeOriginal: String, make: String, model: String) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let cs = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        var pixels = [UInt8](repeating: 140, count: 64 * 64 * 4)
        for i in stride(from: 3, to: pixels.count, by: 4) { pixels[i] = 255 }
        guard let ctx = CGContext(
            data: &pixels,
            width: 64,
            height: 64,
            bitsPerComponent: 8,
            bytesPerRow: 64 * 4,
            space: cs,
            bitmapInfo: CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue
        ),
        let img = ctx.makeImage(),
        let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil) else {
            throw NSError(domain: "M36Tests", code: 4)
        }
        let props: [CFString: Any] = [
            kCGImagePropertyExifDictionary: [
                kCGImagePropertyExifDateTimeOriginal: dateTimeOriginal,
                kCGImagePropertyExifDateTimeDigitized: dateTimeOriginal
            ],
            kCGImagePropertyTIFFDictionary: [
                kCGImagePropertyTIFFDateTime: dateTimeOriginal,
                kCGImagePropertyTIFFMake: make,
                kCGImagePropertyTIFFModel: model
            ],
            kCGImagePropertyGPSDictionary: [
                kCGImagePropertyGPSLatitude: 37.7749,
                kCGImagePropertyGPSLongitude: 122.4194
            ]
        ]
        CGImageDestinationAddImage(dest, img, props as CFDictionary)
        XCTAssertTrue(CGImageDestinationFinalize(dest))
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
