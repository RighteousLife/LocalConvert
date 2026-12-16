import XCTest
import SwiftUI
import AppKit
import AVFoundation
import PDFKit
import UniformTypeIdentifiers
@testable import LocalConvert

// MARK: - Milestone 27 Geometry & Visual Audit Harness + Permanent Regression Suite

@MainActor
final class Milestone27ResizeMatrixTests: XCTestCase {

    // MARK: - Configuration & Types

    static let passAWidths: [CGFloat] = [
        820, 840, 860, 880, 900, 920, 940, 960, 980, 1000,
        1040, 1080, 1120, 1160, 1200, 1280, 1360, 1440, 1520, 1600
    ]

    static let passASpecialSizes: [CGSize] = [
        CGSize(width: 1280, height: 580),
        CGSize(width: 820, height: 580),
        CGSize(width: 1600, height: 900),
        CGSize(width: 1060, height: 680),
        CGSize(width: 1600, height: 920)
    ]

    static let passBMatrix12: [CGSize] = [
        CGSize(width: 820, height: 580),
        CGSize(width: 850, height: 580),
        CGSize(width: 880, height: 600),
        CGSize(width: 910, height: 620),
        CGSize(width: 940, height: 640),
        CGSize(width: 980, height: 660),
        CGSize(width: 1020, height: 680),
        CGSize(width: 1060, height: 700),
        CGSize(width: 1120, height: 720),
        CGSize(width: 1240, height: 760),
        CGSize(width: 1440, height: 860),
        CGSize(width: 1600, height: 920)
    ]

    static let passBKeyTransition5: [CGSize] = [
        CGSize(width: 820, height: 580),
        CGSize(width: 910, height: 620),
        CGSize(width: 1020, height: 680),
        CGSize(width: 1120, height: 720),
        CGSize(width: 1440, height: 860)
    ]

    static let passBRemaining4: [CGSize] = [
        CGSize(width: 820, height: 580),
        CGSize(width: 940, height: 640),
        CGSize(width: 1080, height: 700),
        CGSize(width: 1440, height: 860)
    ]

    enum AuditDestination: String, CaseIterable {
        case folderCleanup = "folder_cleanup"
        case duplicates = "duplicates"
        case archiveAndText = "archive_and_text"
        case qrCode = "qr_code"
        case shortcuts = "shortcuts"
        case audioLibrary = "audio_library"
        case audioEditor = "audio_editor"
        case audioTools = "audio_tools"
        case convert = "convert"
        case jobs = "jobs"
        case pdfToolbox = "pdf_toolbox"
        case videoToolbox = "video_toolbox"
        case imageToolbox = "image_toolbox"
        case metadata = "metadata"
        case presets = "presets"
        case history = "history"
        case settings = "settings"
        case reduceFileSize = "reduce_file_size"
        case captureAndMedia = "capture"
        case changes = "changes"

        var isPrimary5: Bool {
            switch self {
            case .folderCleanup, .duplicates, .archiveAndText, .audioEditor, .audioLibrary:
                return true
            default:
                return false
            }
        }

        var isSecondary4: Bool {
            switch self {
            case .qrCode, .shortcuts, .audioTools:
                return true
            default:
                return false
            }
        }
    }

    struct AuditConfig: Codable {
        let outputDir: String
        let language: String
        let failOnViolations: Bool
    }

    enum ViolationType: String, Codable {
        case overlap
        case rightEdgeClipping = "right_edge_clipping"
        case bottomEdgeClipping = "bottom_edge_clipping"
        case collapsedControl = "collapsed_control"
        case clippedButtonOrSegment = "clipped_button_or_segment"
        case verticalWrapping = "vertical_wrapping"
        case missingRequiredControl = "missing_required_control"
        case collapsedScrubber = "collapsed_scrubber"
        case playerBarThrashing = "player_bar_thrashing"
        case windowTitleMismatch = "window_title_mismatch"
        case roundtripFailure = "roundtrip_failure"
    }

    struct GeometryViolation: Codable {
        let destination: String
        let width: Int
        let height: Int
        let language: String
        let appearance: String
        let control: String
        let measuredFrame: String
        let parentFrame: String
        let violationType: ViolationType
        let details: String
        var screenshotPath: String?
    }

    struct AXNodeInfo {
        let identifier: String
        let role: String
        let title: String
        let label: String
        let frameInWindow: CGRect
    }

    struct ControlLeafInfo {
        let kind: String
        let label: String
        let identifier: String
        let frameInWindow: CGRect
        let visibleClipInWindow: CGRect
        let intrinsicSize: CGSize
        let isInsideHorizontalScroll: Bool
        let isInsideVerticalScroll: Bool
        let isSegmentedControl: Bool
        let isButton: Bool
        let isLabelTextField: Bool
        let isTruncatingTailOrMiddle: Bool
    }

    // MARK: - Sandbox & Fixtures

    private var sandbox: TestSandbox!
    private var previousAppState: AppState?
    private var sampleAudioURL: URL!
    private var sampleImageURL: URL!
    private var samplePDFURL: URL!
    private var sampleFolderURL: URL!

    override func setUp() async throws {
        continueAfterFailure = true
        previousAppState = AppState.shared
        sandbox = try TestSandbox(runID: "M27-Resize-\(UUID().uuidString)")
        AppStoragePaths.setTestOverrides(
            sandboxRoot: sandbox.rootURL,
            defaultsSuiteName: sandbox.userDefaultsSuiteName
        )
        try await createSampleFixtures()
    }

    override func tearDown() async throws {
        AppStoragePaths.clearTestOverrides()
        AppState.shared = previousAppState
        if let sandbox {
            if case .failure(let error) = sandbox.cleanup() {
                XCTFail("TestSandbox cleanup failed: \(error.localizedDescription)")
            }
        }
        sandbox = nil
    }

    private func createSampleFixtures() async throws {
        let folder = sandbox.documentsURL.appendingPathComponent("SampleWorkspace", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        sampleFolderURL = folder

        // Synthetic WAV audio fixture
        let wavURL = folder.appendingPathComponent("Sample_Track_Master.wav")
        _ = try await SyntheticAudioFixtureWriter.writeAudioFixture(
            to: wavURL,
            spec: SyntheticAudioFixtureWriter.Spec(format: .wav, sampleRate: 44_100, channelCount: 2, frameCount: 44_100)
        )
        sampleAudioURL = wavURL

        // Synthetic PNG image fixture
        let pngURL = folder.appendingPathComponent("Sample_Artwork_Preview.png")
        try writeSyntheticPNG(to: pngURL, width: 320, height: 240)
        sampleImageURL = pngURL

        // Synthetic PDF fixture
        let pdfURL = folder.appendingPathComponent("Sample_Document_Deck.pdf")
        try writeSyntheticPDF(to: pdfURL)
        samplePDFURL = pdfURL
    }

    private func writeSyntheticPNG(to url: URL, width: Int, height: Int) throws {
        let cs = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            throw NSError(domain: "M27", code: 1)
        }
        ctx.setFillColor(red: 0.22, green: 0.45, blue: 0.78, alpha: 1.0)
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        guard let img = ctx.makeImage(),
              let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else {
            throw NSError(domain: "M27", code: 2)
        }
        CGImageDestinationAddImage(dest, img, nil)
        XCTAssertTrue(CGImageDestinationFinalize(dest))
    }

    private func writeSyntheticPDF(to url: URL) throws {
        let doc = PDFDocument()
        let img = NSImage(size: NSSize(width: 240, height: 320))
        img.lockFocus()
        NSColor.white.setFill()
        NSBezierPath(rect: NSRect(x: 0, y: 0, width: 240, height: 320)).fill()
        "LocalConvert M27 Sample PDF".draw(at: NSPoint(x: 20, y: 260), withAttributes: [.font: NSFont.systemFont(ofSize: 14)])
        img.unlockFocus()
        if let page = PDFPage(image: img) {
            doc.insert(page, at: 0)
        }
        XCTAssertTrue(doc.write(to: url))
    }

    // MARK: - Live Window Hosting

    private struct HostedApp {
        let window: NSWindow
        let appState: AppState
        let folderController: FolderSpaceAnalyzerSheetController
        let duplicateController: DuplicateFinderSheetController
        let textArchiveController: TextAndArchiveUtilityController
        let quickQRController: QuickQRGeneratorController
        let shortcutsController: KeyboardShortcutsSheetController
        let reduceController: ReduceFileSizeSheetController
    }

    private func makeHostedApp(
        language: String,
        appearance: NSAppearance.Name,
        initialSize: CGSize
    ) -> HostedApp {
        let artifacts = RecoveryArtifactManager(baseDirectoryURL: sandbox.recoveryArtifactsURL)
        let undo = UndoRedoCoordinator(
            journalDirectoryURL: sandbox.undoHistoryURL,
            artifactManager: artifacts
        )
        let history = HistoryManager(fileURL: sandbox.historyFileURL)
        let appState = AppState(
            undoCoordinator: undo,
            watchFolderStoreURL: sandbox.watchFoldersFileURL,
            historyManager: history,
            uitestingOutputDirectory: sandbox.outputsURL
        )
        AppState.shared = appState

        // Seed realistic non-empty states
        appState.addFiles(urls: [sampleImageURL, samplePDFURL, sampleAudioURL])
        appState.dropFeedbackText = nil
        appState.audioEditorStore.importAudioFiles(urls: [sampleAudioURL])
        appState.historyManager.addEntry(ConversionHistoryItem(
            inputFilename: sampleAudioURL.lastPathComponent,
            inputFormatName: "WAV Audio",
            outputFilename: "Sample_Track_Master.mp3",
            outputFormatName: "MP3 Audio",
            status: .completed,
            inputSizeBytes: 176_444,
            outputSizeBytes: 32_768,
            presetName: "Podcast MP3",
            outputURLPath: sandbox.outputsURL.appendingPathComponent("Sample_Track_Master.mp3").path,
            inputURLPath: sampleAudioURL.path,
            duration: 1.0,
            source: .manual
        ))

        let folderController = FolderSpaceAnalyzerSheetController(isPresented: false, initialDirectoryURL: sampleFolderURL)
        let duplicateController = DuplicateFinderSheetController(isPresented: false, initialDirectoryURL: sampleFolderURL)
        let textArchiveController = TextAndArchiveUtilityController(isPresented: false, selectedMode: .archive)
        let quickQRController = QuickQRGeneratorController(isPresented: false)
        let shortcutsController = KeyboardShortcutsSheetController(isPresented: false)
        let reduceController = ReduceFileSizeSheetController(isPresented: false, initialFileURLs: [samplePDFURL, sampleImageURL])

        let undoMenu = UndoMenuController(coordinator: undo)
        let commandPalette = CommandPaletteController()
        let metaManager = MetadataManager(
            undoCoordinator: undo,
            artifactManager: artifacts,
            historyManager: history
        )

        let colorScheme: ColorScheme = (appearance == .darkAqua) ? .dark : .light
        let rootView = ContentView(
            undoCoordinator: undo,
            undoMenu: undoMenu,
            commandPalette: commandPalette,
            shortcutsController: shortcutsController,
            quickQRController: quickQRController,
            duplicateFinderController: duplicateController,
            folderAnalyzerController: folderController,
            reduceFileSizeController: reduceController,
            textAndArchiveController: textArchiveController,
            metadataManager: metaManager
        )
        .environmentObject(appState)
        .environment(\.locale, Locale(identifier: language))
        .preferredColorScheme(colorScheme)
        .frame(minWidth: AppTheme.Layout.minWindowWidth, minHeight: AppTheme.Layout.minWindowHeight)

        let controller = NSHostingController(rootView: rootView)
        let window = NSWindow(
            contentRect: NSRect(x: 60, y: 60, width: initialSize.width, height: initialSize.height),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.minSize = NSSize(width: AppTheme.Layout.minWindowWidth, height: AppTheme.Layout.minWindowHeight)
        window.appearance = NSAppearance(named: appearance)
        window.contentViewController = controller
        window.setFrame(NSRect(x: 60, y: 60, width: initialSize.width, height: initialSize.height), display: true)
        window.layoutIfNeeded()
        stepRunLoop(0.06)
        _ = collectAXNodes(in: window)
        stepRunLoop(0.03)
        return HostedApp(
            window: window,
            appState: appState,
            folderController: folderController,
            duplicateController: duplicateController,
            textArchiveController: textArchiveController,
            quickQRController: quickQRController,
            shortcutsController: shortcutsController,
            reduceController: reduceController
        )
    }

    private func stepRunLoop(_ seconds: TimeInterval = 0.04) {
        RunLoop.main.run(until: Date(timeIntervalSinceNow: seconds))
    }

    private func resizeWindow(_ hosted: HostedApp, to size: CGSize, settle: TimeInterval = 0.04) {
        let window = hosted.window
        var frame = window.frame
        frame.size = size
        window.setFrame(frame, display: true)
        window.contentView?.layoutSubtreeIfNeeded()
        window.layoutIfNeeded()
        stepRunLoop(settle)
        window.contentView?.layoutSubtreeIfNeeded()
        window.layoutIfNeeded()
        window.displayIfNeeded()
        stepRunLoop(0.02)
        window.contentView?.layoutSubtreeIfNeeded()
        window.layoutIfNeeded()
    }

    private func navigate(_ hosted: HostedApp, to destination: AuditDestination, switchViaDuplicates: Bool = false) {
        switch destination {
        case .folderCleanup:
            hosted.appState.selectedTab = .utilities
            hosted.appState.selectedUtilityTool = .folderCleanup
        case .duplicates:
            hosted.appState.selectedTab = .utilities
            hosted.appState.selectedUtilityTool = .duplicates
        case .archiveAndText:
            if switchViaDuplicates {
                hosted.appState.selectedTab = .utilities
                hosted.appState.selectedUtilityTool = .duplicates
                hosted.window.layoutIfNeeded()
                stepRunLoop(0.04)
            }
            hosted.appState.selectedTab = .utilities
            hosted.appState.selectedUtilityTool = .archiveAndText
        case .qrCode:
            hosted.appState.selectedTab = .utilities
            hosted.appState.selectedUtilityTool = .qrCode
        case .shortcuts:
            hosted.appState.selectedTab = .utilities
            hosted.appState.selectedUtilityTool = .shortcuts
        case .audioLibrary:
            hosted.appState.selectedTab = .audioWorkspace
            hosted.appState.audioWorkspace.activeMode = .library
        case .audioEditor:
            hosted.appState.selectedTab = .audioWorkspace
            hosted.appState.audioWorkspace.activeMode = .waveformEditor
        case .audioTools:
            hosted.appState.selectedTab = .audioWorkspace
            hosted.appState.audioWorkspace.activeMode = .audioTools
        case .convert:
            hosted.appState.selectedTab = .convert
        case .jobs:
            hosted.appState.selectedTab = .jobs
        case .pdfToolbox:
            hosted.appState.selectedTab = .pdfToolbox
        case .videoToolbox:
            hosted.appState.selectedTab = .videoToolbox
        case .imageToolbox:
            hosted.appState.selectedTab = .imageToolbox
        case .metadata:
            hosted.appState.selectedTab = .metadata
        case .presets:
            hosted.appState.selectedTab = .presets
        case .history:
            hosted.appState.selectedTab = .history
        case .settings:
            hosted.appState.selectedTab = .settings
        case .reduceFileSize:
            hosted.appState.selectedTab = .reduceFileSize
        case .captureAndMedia:
            hosted.appState.selectedTab = .captureAndMedia
        case .changes:
            hosted.appState.selectedTab = .changes
        }
        hosted.window.contentView?.layoutSubtreeIfNeeded()
        hosted.window.layoutIfNeeded()
        stepRunLoop(0.08)
        hosted.window.contentView?.layoutSubtreeIfNeeded()
        hosted.window.layoutIfNeeded()
        stepRunLoop(0.03)
        _ = collectAXNodes(in: hosted.window)
        stepRunLoop(0.03)
    }

    // MARK: - Screenshot Capture

    private func captureWindowPNG(window: NSWindow, to url: URL) throws {
        guard let targetView = window.contentView?.superview ?? window.contentView else {
            throw NSError(domain: "M27Capture", code: 1)
        }
        targetView.layoutSubtreeIfNeeded()
        let bounds = targetView.bounds
        guard bounds.width > 1, bounds.height > 1,
              let rep = targetView.bitmapImageRepForCachingDisplay(in: bounds) else {
            throw NSError(domain: "M27Capture", code: 2)
        }
        targetView.cacheDisplay(in: bounds, to: rep)
        guard let pngData = rep.representation(using: .png, properties: [:]) else {
            throw NSError(domain: "M27Capture", code: 3)
        }
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try pngData.write(to: url, options: .atomic)
    }

    // MARK: - Geometry & Accessibility Tree Inspection

    private func collectAXNodes(in window: NSWindow) -> [AXNodeInfo] {
        var results: [AXNodeInfo] = []
        var visited = Set<ObjectIdentifier>()
        let winFrame = window.frame

        func walk(_ element: AnyObject) {
            let oid = ObjectIdentifier(element)
            guard visited.insert(oid).inserted else { return }

            if let view = element as? NSView {
                let id = view.accessibilityIdentifier().trimmingCharacters(in: .whitespacesAndNewlines)
                if !id.isEmpty {
                    let winRect = view.convert(view.bounds, to: nil)
                    results.append(AXNodeInfo(
                        identifier: id,
                        role: view.accessibilityRole()?.rawValue ?? "",
                        title: "",
                        label: "",
                        frameInWindow: winRect
                    ))
                }
                for sub in view.subviews {
                    walk(sub)
                }
                if let children = view.accessibilityChildren() {
                    for child in children {
                        walk(child as AnyObject)
                    }
                }
            } else {
                let id = (element.accessibilityIdentifier?() ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                let screenRect: CGRect
                if let axElem = element as? any NSAccessibilityElementProtocol {
                    screenRect = axElem.accessibilityFrame()
                } else {
                    screenRect = element.accessibilityFrame?() ?? .zero
                }
                if !id.isEmpty, screenRect.width >= 0, screenRect.height >= 0, !screenRect.isNull {
                    let winRect = CGRect(
                        x: screenRect.origin.x - winFrame.origin.x,
                        y: screenRect.origin.y - winFrame.origin.y,
                        width: screenRect.width,
                        height: screenRect.height
                    )
                    results.append(AXNodeInfo(
                        identifier: id,
                        role: "",
                        title: "",
                        label: "",
                        frameInWindow: winRect
                    ))
                }
                if let children = element.accessibilityChildren?() {
                    for child in children {
                        walk(child as AnyObject)
                    }
                }
            }
        }

        if let content = window.contentView {
            walk(content)
        }
        return results
    }

    private func collectControlLeaves(in window: NSWindow) -> [ControlLeafInfo] {
        guard let contentView = window.contentView else { return [] }
        var leaves: [ControlLeafInfo] = []

        func enclosingScrollInfo(for view: NSView) -> (horiz: Bool, vert: Bool, clipWinRect: CGRect) {
            var current: NSView? = view.superview
            var horiz = false
            var vert = false
            var clipRect = contentView.convert(contentView.bounds, to: nil)
            while let cur = current {
                if let clip = cur as? NSClipView, let sv = clip.superview as? NSScrollView {
                    let docSize = sv.documentView?.bounds.size ?? .zero
                    let clipSize = clip.bounds.size
                    if sv.hasHorizontalScroller || docSize.width > clipSize.width + 2.0 {
                        horiz = true
                    }
                    if sv.hasVerticalScroller || docSize.height > clipSize.height + 2.0 {
                        vert = true
                    }
                    let cWin = clip.convert(clip.bounds, to: nil)
                    clipRect = clipRect.intersection(cWin)
                }
                current = cur.superview
            }
            return (horiz, vert, clipRect)
        }

        func walk(_ view: NSView) {
            guard !view.isHidden, view.alphaValue > 0.01 else { return }

            let isButton = (view is NSButton) && !(view is NSPopUpButton)
            let isSeg = view is NSSegmentedControl
            let isSlider = view is NSSlider
            let isPopup = view is NSPopUpButton
            let isTextField = view is NSTextField

            if isButton || isSeg || isSlider || isPopup || isTextField {
                let winRect = view.convert(view.bounds, to: nil)
                let scrollInfo = enclosingScrollInfo(for: view)
                var label = ""
                var isLabelTF = false
                var isTruncating = false
                var intrinsic = view.intrinsicContentSize

                if let btn = view as? NSButton {
                    label = btn.title.isEmpty ? (btn.accessibilityLabel() ?? "") : btn.title
                    if let cell = btn.cell {
                        let cSize = cell.cellSize(forBounds: NSRect(x: 0, y: 0, width: 10000, height: 10000))
                        intrinsic = CGSize(width: max(intrinsic.width, cSize.width), height: max(intrinsic.height, cSize.height))
                    }
                } else if let seg = view as? NSSegmentedControl {
                    var segLabels: [String] = []
                    var totalSegWidth: CGFloat = 0
                    for idx in 0..<seg.segmentCount {
                        let t = seg.label(forSegment: idx) ?? ""
                        segLabels.append(t)
                        let attr = NSAttributedString(string: t, attributes: [.font: seg.font ?? NSFont.systemFont(ofSize: NSFont.smallSystemFontSize)])
                        totalSegWidth += attr.size().width + 18
                    }
                    label = segLabels.joined(separator: " | ")
                    intrinsic = CGSize(width: max(intrinsic.width, totalSegWidth), height: intrinsic.height)
                } else if let tf = view as? NSTextField {
                    label = tf.stringValue
                    isLabelTF = !tf.isEditable && !tf.isBezeled
                    if isLabelTF, let cell = tf.cell as? NSTextFieldCell {
                        isTruncating = cell.lineBreakMode == .byTruncatingTail
                            || cell.lineBreakMode == .byTruncatingMiddle
                            || cell.lineBreakMode == .byTruncatingHead
                    }
                } else {
                    label = view.accessibilityLabel() ?? ""
                }

                let axID = view.accessibilityIdentifier()
                let kind = String(describing: type(of: view))

                leaves.append(ControlLeafInfo(
                    kind: kind,
                    label: label,
                    identifier: axID,
                    frameInWindow: winRect,
                    visibleClipInWindow: scrollInfo.clipWinRect,
                    intrinsicSize: intrinsic,
                    isInsideHorizontalScroll: scrollInfo.horiz,
                    isInsideVerticalScroll: scrollInfo.vert,
                    isSegmentedControl: isSeg,
                    isButton: isButton,
                    isLabelTextField: isLabelTF,
                    isTruncatingTailOrMiddle: isTruncating
                ))
                // Do not descend into NSControl internals (like NSSegmentedControl subcells)
                return
            }

            for sub in view.subviews {
                walk(sub)
            }
        }

        walk(contentView)
        return leaves
    }

    private func inspectGeometry(
        hosted: HostedApp,
        destination: AuditDestination,
        size: CGSize,
        language: String,
        appearance: String
    ) -> [GeometryViolation] {
        var violations: [GeometryViolation] = []
        guard let contentView = hosted.window.contentView else { return violations }
        let contentBounds = contentView.convert(contentView.bounds, to: nil)
        let wInt = Int(size.width.rounded())
        let hInt = Int(size.height.rounded())

        let leaves = collectControlLeaves(in: hosted.window)
        let axNodes = collectAXNodes(in: hosted.window)
        let axByID = Dictionary(axNodes.map { ($0.identifier, $0) }, uniquingKeysWith: { first, _ in first })

        func addViolation(
            control: String,
            frame: CGRect,
            parent: CGRect,
            type: ViolationType,
            details: String
        ) {
            violations.append(GeometryViolation(
                destination: destination.rawValue,
                width: wInt,
                height: hInt,
                language: language,
                appearance: appearance,
                control: control,
                measuredFrame: String(format: "(%.1f, %.1f, %.1f, %.1f)", frame.origin.x, frame.origin.y, frame.width, frame.height),
                parentFrame: String(format: "(%.1f, %.1f, %.1f, %.1f)", parent.origin.x, parent.origin.y, parent.width, parent.height),
                violationType: type,
                details: details,
                screenshotPath: nil
            ))
        }

        // 1. Check leaves: clipping, collapse, vertical wrapping, compressed segments/buttons
        var visibleLeaves: [ControlLeafInfo] = []
        for leaf in leaves {
            let f = leaf.frameInWindow
            let visible = f.intersection(leaf.visibleClipInWindow)

            // Skip elements scrolled completely outside a vertical scroll view
            if leaf.isInsideVerticalScroll && (visible.isNull || visible.height <= 0.5) {
                continue
            }

            let controlName = [leaf.identifier, leaf.label, leaf.kind]
                .filter { !$0.isEmpty }
                .joined(separator: " | ")

            // Collapsed control
            if f.width <= 1.0 || f.height <= 1.0 {
                addViolation(
                    control: controlName,
                    frame: f,
                    parent: contentBounds,
                    type: .collapsedControl,
                    details: "Control collapsed to \(f.width)x\(f.height)"
                )
                continue
            }

            visibleLeaves.append(leaf)

            // Right-edge clipping (ignore elements inside an intentional horizontal chip scroller ONLY if inside AudioLibrary quick filter;
            // toolbar & utility panes must not clip horizontally)
            let isAudioToolbarOrUtility = destination == .folderCleanup
                || destination == .duplicates
                || destination == .archiveAndText
                || destination == .audioEditor
                || destination == .audioLibrary
                || destination == .audioTools

            if f.maxX > contentBounds.maxX + 1.5 {
                if !leaf.isInsideHorizontalScroll || isAudioToolbarOrUtility {
                    addViolation(
                        control: controlName,
                        frame: f,
                        parent: contentBounds,
                        type: .rightEdgeClipping,
                        details: "Control maxX=\(String(format: "%.1f", f.maxX)) exceeds window maxX=\(String(format: "%.1f", contentBounds.maxX))"
                    )
                }
            }

            // Bottom-edge clipping (only for non-vertically-scrolled elements)
            if !leaf.isInsideVerticalScroll && f.minY < contentBounds.minY - 1.5 {
                addViolation(
                    control: controlName,
                    frame: f,
                    parent: contentBounds,
                    type: .bottomEdgeClipping,
                    details: "Control minY=\(String(format: "%.1f", f.minY)) extends below window minY=\(String(format: "%.1f", contentBounds.minY))"
                )
            }

            // Single-character vertical wrapping check on static labels
            if leaf.isLabelTextField {
                let text = leaf.label.trimmingCharacters(in: .whitespacesAndNewlines)
                if text.count >= 3 && !text.contains("\n") {
                    if f.width < 28 && f.height > 30 {
                        addViolation(
                            control: controlName,
                            frame: f,
                            parent: contentBounds,
                            type: .verticalWrapping,
                            details: "Label '\(text)' wrapped vertically into width=\(String(format: "%.1f", f.width)), height=\(String(format: "%.1f", f.height))"
                        )
                    }
                }
            }

            // Compressed NSSegmentedControl (segments clipped or crowded)
            if leaf.isSegmentedControl && leaf.intrinsicSize.width > 0 {
                if f.width + 2.0 < leaf.intrinsicSize.width {
                    addViolation(
                        control: controlName,
                        frame: f,
                        parent: contentBounds,
                        type: .clippedButtonOrSegment,
                        details: "Segmented control width \(String(format: "%.1f", f.width)) < intrinsic \(String(format: "%.1f", leaf.intrinsicSize.width))"
                    )
                }
            }

            // Compressed button label/icon
            if leaf.isButton && !leaf.isTruncatingTailOrMiddle && leaf.intrinsicSize.width > 0 && leaf.intrinsicSize.width < 320 {
                if f.width + 3.0 < leaf.intrinsicSize.width {
                    addViolation(
                        control: controlName,
                        frame: f,
                        parent: contentBounds,
                        type: .clippedButtonOrSegment,
                        details: "Button width \(String(format: "%.1f", f.width)) < intrinsic \(String(format: "%.1f", leaf.intrinsicSize.width))"
                    )
                }
            }
        }

        // 2. Sibling frame overlap check among non-scrolling or co-planar visible controls
        for i in 0..<visibleLeaves.count {
            let a = visibleLeaves[i]
            // Skip labels inside sidebar/list rows or empty-state center overlay
            if a.frameInWindow.minX < 180 { continue }
            for j in (i + 1)..<visibleLeaves.count {
                let b = visibleLeaves[j]
                if b.frameInWindow.minX < 180 { continue }
                // Skip if both are inside different vertical scroll views or empty labels
                if a.label.isEmpty && b.label.isEmpty && !a.isButton && !b.isButton { continue }
                let inter = a.frameInWindow.intersection(b.frameInWindow)
                if !inter.isNull && inter.width > 3.0 && inter.height > 3.0 {
                    // Ignore minor checkbox-plus-label pairing if SwiftUI placed them tightly, ONLY if one contains the other? No, distinct controls shouldn't overlap > 3pt.
                    let nameA = a.identifier.isEmpty ? (a.label.isEmpty ? a.kind : a.label) : a.identifier
                    let nameB = b.identifier.isEmpty ? (b.label.isEmpty ? b.kind : b.label) : b.identifier
                    addViolation(
                        control: "\(nameA) <-> \(nameB)",
                        frame: a.frameInWindow,
                        parent: b.frameInWindow,
                        type: .overlap,
                        details: "Sibling overlap \(String(format: "%.1fx%.1f", inter.width, inter.height)) between '\(nameA)' and '\(nameB)'"
                    )
                }
            }
        }

        // 3. Destination-specific required controls & AX invariants
        switch destination {
        case .audioEditor:
            let requiredIDs = [
                "audioworkspace.editor.transport.beginning",
                "audioworkspace.editor.transport.skip_back",
                "audioworkspace.editor.transport.play_pause",
                "audioworkspace.editor.transport.stop",
                "audioworkspace.editor.transport.skip_forward",
                "audioworkspace.editor.transport.play_selection",
                "audioworkspace.editor.transport.loop",
                "audioworkspace.editor.snap_toggle",
                "audioworkspace.editor.inspector_toggle",
                "audioworkspace.editor.export",
                "audioworkspace.editor.split",
                "audioworkspace.editor.trim",
                "audioworkspace.player.scrubber"
            ]
            for reqID in requiredIDs {
                guard let node = axByID[reqID] else {
                    addViolation(
                        control: reqID,
                        frame: .zero,
                        parent: contentBounds,
                        type: .missingRequiredControl,
                        details: "Required control '\(reqID)' missing from accessibility hierarchy"
                    )
                    continue
                }
                if node.frameInWindow.width <= 1.0 || node.frameInWindow.height <= 1.0 {
                    addViolation(
                        control: reqID,
                        frame: node.frameInWindow,
                        parent: contentBounds,
                        type: .collapsedControl,
                        details: "Required control '\(reqID)' collapsed to \(node.frameInWindow.size)"
                    )
                }
                if node.frameInWindow.maxX > contentBounds.maxX + 1.5 {
                    addViolation(
                        control: reqID,
                        frame: node.frameInWindow,
                        parent: contentBounds,
                        type: .rightEdgeClipping,
                        details: "Required control '\(reqID)' clipped past right edge"
                    )
                }
            }
            if size.width >= 1060 {
                for wideID in ["audioworkspace.editor.delete", "audioworkspace.editor.ripple_delete"] {
                    if let node = axByID[wideID] {
                        if node.frameInWindow.width <= 1.0 || node.frameInWindow.height <= 1.0 {
                            addViolation(control: wideID, frame: node.frameInWindow, parent: contentBounds, type: .collapsedControl, details: "Collapsed \(wideID)")
                        }
                        if node.frameInWindow.maxX > contentBounds.maxX + 1.5 {
                            addViolation(control: wideID, frame: node.frameInWindow, parent: contentBounds, type: .rightEdgeClipping, details: "Right-clipped \(wideID)")
                        }
                    } else {
                        addViolation(control: wideID, frame: .zero, parent: contentBounds, type: .missingRequiredControl, details: "Missing \(wideID) at \(Int(size.width))pt")
                    }
                }
            } else if axByID["audioworkspace.editor.more_menu"] == nil {
                addViolation(control: "audioworkspace.editor.more_menu", frame: .zero, parent: contentBounds, type: .missingRequiredControl, details: "Missing overflow menu at narrow width \(Int(size.width))pt")
            }
            checkAudioScrubberAndTitle(axByID: axByID, window: hosted.window, contentBounds: contentBounds, language: language, addViolation: addViolation)

        case .audioLibrary, .audioTools:
            checkAudioScrubberAndTitle(axByID: axByID, window: hosted.window, contentBounds: contentBounds, language: language, addViolation: addViolation)

        case .duplicates:
            for reqID in ["duplicateFinder.chooseFolderButton", "duplicateFinder.policyPicker", "duplicateFinder.scanButton", "duplicateFinder.trashButton"] {
                if let node = axByID[reqID] {
                    if node.frameInWindow.width <= 1.0 || node.frameInWindow.height <= 1.0 {
                        addViolation(control: reqID, frame: node.frameInWindow, parent: contentBounds, type: .collapsedControl, details: "Collapsed \(reqID)")
                    }
                    if node.frameInWindow.maxX > contentBounds.maxX + 1.5 {
                        addViolation(control: reqID, frame: node.frameInWindow, parent: contentBounds, type: .rightEdgeClipping, details: "Right-clipped \(reqID)")
                    }
                } else {
                    addViolation(control: reqID, frame: .zero, parent: contentBounds, type: .missingRequiredControl, details: "Missing \(reqID)")
                }
            }

        case .folderCleanup:
            for reqID in ["folderAnalyzer.chooseFolderButton", "folderAnalyzer.tabPicker", "folderAnalyzer.scanButton", "folderAnalyzer.organizeButton", "folderAnalyzer.trashButton"] {
                if let node = axByID[reqID] {
                    if node.frameInWindow.maxX > contentBounds.maxX + 1.5 {
                        addViolation(control: reqID, frame: node.frameInWindow, parent: contentBounds, type: .rightEdgeClipping, details: "Right-clipped \(reqID)")
                    }
                } else {
                    addViolation(control: reqID, frame: .zero, parent: contentBounds, type: .missingRequiredControl, details: "Missing \(reqID)")
                }
            }

        case .archiveAndText:
            for reqID in ["textArchiveUtility.modePicker"] {
                if let node = axByID[reqID] {
                    if node.frameInWindow.maxX > contentBounds.maxX + 1.5 {
                        addViolation(control: reqID, frame: node.frameInWindow, parent: contentBounds, type: .rightEdgeClipping, details: "Right-clipped \(reqID)")
                    }
                } else {
                    addViolation(control: reqID, frame: .zero, parent: contentBounds, type: .missingRequiredControl, details: "Missing \(reqID)")
                }
            }

        default:
            break
        }

        return violations
    }

    private func checkAudioScrubberAndTitle(
        axByID: [String: AXNodeInfo],
        window: NSWindow,
        contentBounds: CGRect,
        language: String,
        addViolation: (String, CGRect, CGRect, ViolationType, String) -> Void
    ) {
        if let scrubber = axByID["audioworkspace.player.scrubber"] {
            // In single-row player bar, scrubber must be >= 160pt; in 2-row player bar, it spans nearly full detail width (>= 220pt).
            if scrubber.frameInWindow.width < 160.0 {
                addViolation(
                    "audioworkspace.player.scrubber",
                    scrubber.frameInWindow,
                    contentBounds,
                    .collapsedScrubber,
                    "Scrubber width \(String(format: "%.1f", scrubber.frameInWindow.width))pt < 160pt"
                )
            }
        }
        let expectedTitle = AppNavigationTab.audioWorkspace.localizedTitle
        let actualTitle = window.title
        if actualTitle == "Audio Toolbox" || actualTitle == "Ses Araçları" || (!actualTitle.isEmpty && actualTitle != expectedTitle) {
            addViolation(
                "NSWindow.title",
                .zero,
                contentBounds,
                .windowTitleMismatch,
                "Expected window title '\(expectedTitle)', got '\(actualTitle)'"
            )
        }
    }

    // MARK: - Phase 1 / Phase 3 Runtime Audit Driver

    func testRunM27VisualAndGeometryAuditIfConfigured() throws {
        let configURL = URL(fileURLWithPath: "/tmp/LocalConvert-M27-Visual/active-audit-config.json")
        guard FileManager.default.fileExists(atPath: configURL.path) else {
            // Normal regression test run — skipped cleanly (other test methods run all permanent checks).
            return
        }
        let data = try Data(contentsOf: configURL)
        let config = try JSONDecoder().decode(AuditConfig.self, from: data)
        let outRoot = URL(fileURLWithPath: config.outputDir, isDirectory: true)
        let passADir = outRoot.appendingPathComponent("passA", isDirectory: true)
        let passBDir = outRoot.appendingPathComponent("passB", isDirectory: true)
        try FileManager.default.createDirectory(at: passADir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: passBDir, withIntermediateDirectories: true)

        var allViolations: [GeometryViolation] = []
        var roundtripFailures = 0
        var thrashViolations = 0
        var anomalyCounter = 0

        let hosted = makeHostedApp(language: config.language, appearance: .darkAqua, initialSize: CGSize(width: 1080, height: 740))
        defer { hosted.window.close() }

        // 1. Pass A: All 20 widths + special sizes across critical + sidebar destinations on dark appearance
        let passADestinations: [AuditDestination] = AuditDestination.allCases
        for dest in passADestinations {
            navigate(hosted, to: dest, switchViaDuplicates: dest == .archiveAndText)

            var prevPlayerHeight: CGFloat?
            var playerHeightSwitches = 0

            for width in Self.passAWidths {
                let height: CGFloat = width <= 860 ? 580 : (width >= 1440 ? 860 : 700)
                let size = CGSize(width: width, height: height)
                resizeWindow(hosted, to: size, settle: width == Self.passAWidths.first ? 0.08 : 0.035)

                var vs = inspectGeometry(hosted: hosted, destination: dest, size: size, language: config.language, appearance: "dark")

                // Player bar height thrashing check in intermediate 820..1160pt range
                if dest == .audioLibrary || dest == .audioEditor || dest == .audioTools {
                    if let scrubber = collectAXNodes(in: hosted.window).first(where: { $0.identifier == "audioworkspace.player.track_info" }) {
                        let currentH = scrubber.frameInWindow.origin.y
                        if let prev = prevPlayerHeight, abs(currentH - prev) > 2.0 {
                            playerHeightSwitches += 1
                        }
                        prevPlayerHeight = currentH
                    }
                }

                if !vs.isEmpty {
                    anomalyCounter += 1
                    let pngPath = passADir.appendingPathComponent(String(format: "anomaly_%03d_%@_%dx%d_%@.png", anomalyCounter, dest.rawValue, Int(width), Int(height), config.language))
                    try? captureWindowPNG(window: hosted.window, to: pngPath)
                    for idx in vs.indices {
                        vs[idx].screenshotPath = pngPath.path
                    }
                    allViolations.append(contentsOf: vs)
                }
            }

            if playerHeightSwitches > 2 {
                thrashViolations += 1
                let pngPath = passADir.appendingPathComponent("thrash_\(dest.rawValue)_\(config.language).png")
                try? captureWindowPNG(window: hosted.window, to: pngPath)
                allViolations.append(GeometryViolation(
                    destination: dest.rawValue,
                    width: 980,
                    height: 700,
                    language: config.language,
                    appearance: "dark",
                    control: "AudioPlayerBarView",
                    measuredFrame: "switches=\(playerHeightSwitches)",
                    parentFrame: "820..1160",
                    violationType: .playerBarThrashing,
                    details: "Player bar layout oscillated \(playerHeightSwitches) times across 820..1160pt",
                    screenshotPath: pngPath.path
                ))
            }

            for special in Self.passASpecialSizes {
                resizeWindow(hosted, to: special, settle: 0.03)
                var vs = inspectGeometry(hosted: hosted, destination: dest, size: special, language: config.language, appearance: "dark")
                if !vs.isEmpty {
                    anomalyCounter += 1
                    let pngPath = passADir.appendingPathComponent(String(format: "anomaly_%03d_%@_%dx%d_%@.png", anomalyCounter, dest.rawValue, Int(special.width), Int(special.height), config.language))
                    try? captureWindowPNG(window: hosted.window, to: pngPath)
                    for idx in vs.indices { vs[idx].screenshotPath = pngPath.path }
                    allViolations.append(contentsOf: vs)
                }
            }
        }

        // 2. Sequential Roundtrips A & B (live continuous stepping 20pt increments on same hosted instance)
        for dest in [AuditDestination.audioEditor, .folderCleanup, .duplicates, .archiveAndText, .audioLibrary] {
            navigate(hosted, to: dest, switchViaDuplicates: dest == .archiveAndText)

            // Roundtrip A: 1600x900 -> 820x580 -> 1600x900
            resizeWindow(hosted, to: CGSize(width: 1600, height: 900), settle: 0.04)
            for w in stride(from: 1160, through: 820, by: -20) {
                resizeWindow(hosted, to: CGSize(width: CGFloat(w), height: 580), settle: 0.02)
            }
            resizeWindow(hosted, to: CGSize(width: 820, height: 580), settle: 0.04)
            for w in stride(from: 820, through: 1160, by: 20) {
                resizeWindow(hosted, to: CGSize(width: CGFloat(w), height: 680), settle: 0.02)
            }
            resizeWindow(hosted, to: CGSize(width: 1600, height: 900), settle: 0.05)

            var rtAViolations = inspectGeometry(hosted: hosted, destination: dest, size: CGSize(width: 1600, height: 900), language: config.language, appearance: "dark")
            if !rtAViolations.isEmpty {
                roundtripFailures += rtAViolations.count
                let pngPath = passADir.appendingPathComponent("roundtripA_fail_\(dest.rawValue)_\(config.language).png")
                try? captureWindowPNG(window: hosted.window, to: pngPath)
                for idx in rtAViolations.indices { rtAViolations[idx].screenshotPath = pngPath.path }
                allViolations.append(contentsOf: rtAViolations)
            }

            // Roundtrip B: 1060x680 -> 820x580 -> 1060x680
            resizeWindow(hosted, to: CGSize(width: 1060, height: 680), settle: 0.04)
            resizeWindow(hosted, to: CGSize(width: 820, height: 580), settle: 0.04)
            resizeWindow(hosted, to: CGSize(width: 1060, height: 680), settle: 0.05)
            var rtBViolations = inspectGeometry(hosted: hosted, destination: dest, size: CGSize(width: 1060, height: 680), language: config.language, appearance: "dark")
            if !rtBViolations.isEmpty {
                roundtripFailures += rtBViolations.count
                let pngPath = passADir.appendingPathComponent("roundtripB_fail_\(dest.rawValue)_\(config.language).png")
                try? captureWindowPNG(window: hosted.window, to: pngPath)
                for idx in rtBViolations.indices { rtBViolations[idx].screenshotPath = pngPath.path }
                allViolations.append(contentsOf: rtBViolations)
            }
        }

        // 3. Pass B Screenshot Matrix (Section 3.2 Budget) in Dark & Light
        for appearanceName in [NSAppearance.Name.darkAqua, NSAppearance.Name.aqua] {
            let appLabel = appearanceName == .darkAqua ? "dark" : "light"
            let appHosted = makeHostedApp(language: config.language, appearance: appearanceName, initialSize: CGSize(width: 1080, height: 740))
            defer { appHosted.window.close() }

            for dest in AuditDestination.allCases {
                let sizes: [CGSize]
                if dest.isPrimary5 {
                    sizes = (config.language == "en" && appLabel == "dark") ? Self.passBMatrix12 : Self.passBKeyTransition5
                } else if dest.isSecondary4 {
                    sizes = (config.language == "en" && appLabel == "dark") ? Self.passBKeyTransition5 : [CGSize(width: 820, height: 580), CGSize(width: 1020, height: 680)]
                } else {
                    sizes = (config.language == "en" && appLabel == "dark") ? Self.passBRemaining4 : [CGSize(width: 820, height: 580), CGSize(width: 1080, height: 700)]
                }

                navigate(appHosted, to: dest, switchViaDuplicates: dest == .archiveAndText)
                for sz in sizes {
                    resizeWindow(appHosted, to: sz, settle: 0.04)
                    let fileName = "\(dest.rawValue)_\(Int(sz.width))x\(Int(sz.height))_\(config.language)_\(appLabel).png"
                    try captureWindowPNG(window: appHosted.window, to: passBDir.appendingPathComponent(fileName))
                }

                if dest.isPrimary5 {
                    // Capture post-roundtrip 1600 -> 820 -> 1600
                    resizeWindow(appHosted, to: CGSize(width: 1600, height: 900), settle: 0.03)
                    resizeWindow(appHosted, to: CGSize(width: 820, height: 580), settle: 0.04)
                    resizeWindow(appHosted, to: CGSize(width: 1600, height: 900), settle: 0.05)
                    let rtFile = "\(dest.rawValue)_post_roundtrip_1600x900_\(config.language)_\(appLabel).png"
                    try captureWindowPNG(window: appHosted.window, to: passBDir.appendingPathComponent(rtFile))
                }
            }
        }

        // Write violations JSON + summary
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let vURL = outRoot.appendingPathComponent("violations_\(config.language).json")
        try encoder.encode(allViolations).write(to: vURL, options: .atomic)

        let summary: [String: Int] = [
            "total_violations": allViolations.count,
            "overlaps": allViolations.filter { $0.violationType == .overlap }.count,
            "right_edge_clipping": allViolations.filter { $0.violationType == .rightEdgeClipping }.count,
            "bottom_edge_clipping": allViolations.filter { $0.violationType == .bottomEdgeClipping }.count,
            "collapsed_controls": allViolations.filter { $0.violationType == .collapsedControl || $0.violationType == .missingRequiredControl || $0.violationType == .collapsedScrubber }.count,
            "clipped_buttons_or_segments": allViolations.filter { $0.violationType == .clippedButtonOrSegment }.count,
            "vertical_wrapping": allViolations.filter { $0.violationType == .verticalWrapping }.count,
            "title_mismatch": allViolations.filter { $0.violationType == .windowTitleMismatch }.count,
            "roundtrip_failures": roundtripFailures,
            "thrash_violations": thrashViolations
        ]
        try encoder.encode(summary).write(to: outRoot.appendingPathComponent("summary_\(config.language).json"), options: .atomic)

        if config.failOnViolations {
            XCTAssertTrue(allViolations.isEmpty, "M27 Post-fix audit found \(allViolations.count) violations in \(config.language): \(allViolations.prefix(5))")
        }
    }

    // MARK: - Permanent Regression Tests (Always Active)

    func testPassA20WidthsAndRoundtripsAcrossCriticalScreens() {
        runCriticalScreensWidthSweep(language: "en", appearance: .darkAqua)
    }

    func testPassA20WidthsAndRoundtripsAcrossCriticalScreensTurkishLight() {
        runCriticalScreensWidthSweep(language: "tr", appearance: .aqua)
    }

    private func runCriticalScreensWidthSweep(language: String, appearance: NSAppearance.Name) {
        let appLabel = appearance == .darkAqua ? "dark" : "light"
        let hosted = makeHostedApp(language: language, appearance: appearance, initialSize: CGSize(width: 1080, height: 740))
        defer { hosted.window.close() }

        let criticalDests: [AuditDestination] = [.folderCleanup, .duplicates, .archiveAndText, .qrCode, .shortcuts, .audioLibrary, .audioEditor, .audioTools]
        for dest in criticalDests {
            navigate(hosted, to: dest, switchViaDuplicates: dest == .archiveAndText)
            var prevPlayerY: CGFloat?
            var playerLayoutSwitches = 0
            for width in Self.passAWidths {
                let height: CGFloat = width <= 860 ? 580 : 700
                let size = CGSize(width: width, height: height)
                resizeWindow(hosted, to: size, settle: width == Self.passAWidths.first ? 0.08 : 0.035)
                let violations = inspectGeometry(hosted: hosted, destination: dest, size: size, language: language, appearance: appLabel)
                XCTAssertTrue(violations.isEmpty, "[\(dest.rawValue) \(language)/\(appLabel) @ \(Int(width))x\(Int(height))] Violations: \(violations)")

                if dest == .audioLibrary || dest == .audioEditor || dest == .audioTools {
                    if let trackInfo = collectAXNodes(in: hosted.window).first(where: { $0.identifier == "audioworkspace.player.track_info" }) {
                        let y = trackInfo.frameInWindow.origin.y
                        if let prev = prevPlayerY, abs(y - prev) > 2.0 {
                            playerLayoutSwitches += 1
                        }
                        prevPlayerY = y
                    }
                }
            }
            if dest == .audioLibrary || dest == .audioEditor || dest == .audioTools {
                XCTAssertLessThanOrEqual(playerLayoutSwitches, 2, "[\(dest.rawValue) \(language)] Player bar layout thrashed (\(playerLayoutSwitches) switches)")
            }
            for special in Self.passASpecialSizes {
                resizeWindow(hosted, to: special, settle: 0.04)
                let violations = inspectGeometry(hosted: hosted, destination: dest, size: special, language: language, appearance: appLabel)
                XCTAssertTrue(violations.isEmpty, "[\(dest.rawValue) \(language)/\(appLabel) @ \(Int(special.width))x\(Int(special.height))] Violations: \(violations)")
            }
        }
    }

    func testSequentialResizeRoundtripsPreserveAudioEditorTransportAndToolbar() {
        let hosted = makeHostedApp(language: "en", appearance: .darkAqua, initialSize: CGSize(width: 1600, height: 900))
        defer { hosted.window.close() }
        navigate(hosted, to: .audioEditor)

        // Roundtrip A: 1600x900 -> 820x580 (with 20pt intermediate steps) -> 1600x900
        for w in stride(from: 1160, through: 820, by: -20) {
            resizeWindow(hosted, to: CGSize(width: CGFloat(w), height: 580), settle: 0.02)
            let v = inspectGeometry(hosted: hosted, destination: .audioEditor, size: CGSize(width: CGFloat(w), height: 580), language: "en", appearance: "dark")
            XCTAssertTrue(v.isEmpty, "AudioEditor shrink step \(w)x580 violations: \(v)")
        }
        for w in stride(from: 820, through: 1160, by: 20) {
            resizeWindow(hosted, to: CGSize(width: CGFloat(w), height: 680), settle: 0.02)
            let v = inspectGeometry(hosted: hosted, destination: .audioEditor, size: CGSize(width: CGFloat(w), height: 680), language: "en", appearance: "dark")
            XCTAssertTrue(v.isEmpty, "AudioEditor expand step \(w)x680 violations: \(v)")
        }
        resizeWindow(hosted, to: CGSize(width: 1600, height: 900), settle: 0.04)
        let afterRT_A = inspectGeometry(hosted: hosted, destination: .audioEditor, size: CGSize(width: 1600, height: 900), language: "en", appearance: "dark")
        XCTAssertTrue(afterRT_A.isEmpty, "AudioEditor post-Roundtrip A violations: \(afterRT_A)")

        // Roundtrip B: 1060x680 -> 820x580 -> 1060x680
        resizeWindow(hosted, to: CGSize(width: 1060, height: 680), settle: 0.03)
        resizeWindow(hosted, to: CGSize(width: 820, height: 580), settle: 0.03)
        resizeWindow(hosted, to: CGSize(width: 1060, height: 680), settle: 0.04)
        let afterRT_B = inspectGeometry(hosted: hosted, destination: .audioEditor, size: CGSize(width: 1060, height: 680), language: "en", appearance: "dark")
        XCTAssertTrue(afterRT_B.isEmpty, "AudioEditor post-Roundtrip B violations: \(afterRT_B)")
    }

    func testAudioWorkspaceWindowTitleParityAcrossAllModes() {
        let hosted = makeHostedApp(language: "en", appearance: .darkAqua, initialSize: CGSize(width: 1060, height: 680))
        defer { hosted.window.close() }

        for mode in [AuditDestination.audioLibrary, .audioEditor, .audioTools] {
            navigate(hosted, to: mode)
            XCTAssertNotEqual(hosted.window.title, "Audio Toolbox", "Window title must not revert to Audio Toolbox in \(mode.rawValue)")
            XCTAssertEqual(hosted.window.title, AppNavigationTab.audioWorkspace.localizedTitle, "Window title must stay Audio Workspace in \(mode.rawValue)")
        }
    }

    func testRemainingSidebarDestinationsAtMinAndWideWidths() {
        let hosted = makeHostedApp(language: "en", appearance: .aqua, initialSize: CGSize(width: 820, height: 580))
        defer { hosted.window.close() }

        let otherDests: [AuditDestination] = [.convert, .jobs, .pdfToolbox, .videoToolbox, .imageToolbox, .metadata, .presets, .history, .settings, .reduceFileSize, .captureAndMedia, .changes]
        for dest in otherDests {
            navigate(hosted, to: dest)
            for sz in [CGSize(width: 820, height: 580), CGSize(width: 940, height: 640), CGSize(width: 1280, height: 580), CGSize(width: 1600, height: 920)] {
                resizeWindow(hosted, to: sz, settle: 0.025)
                let v = inspectGeometry(hosted: hosted, destination: dest, size: sz, language: "en", appearance: "light")
                XCTAssertTrue(v.isEmpty, "[\(dest.rawValue) @ \(Int(sz.width))x\(Int(sz.height))] Violations: \(v)")
            }
        }
    }

    func testMilestone29To32SurfacesMultiWidthAndRoundtripsInENAndTR() {
        let m29To32Sizes: [CGSize] = [
            CGSize(width: 820, height: 580),
            CGSize(width: 1020, height: 680),
            CGSize(width: 1440, height: 860)
        ]

        // 1. Video Toolbox (Compress & Auto-Subtitles): multi-width sweep + roundtrip in EN & TR, Dark & Light
        for (language, appearance) in [("en", NSAppearance.Name.darkAqua), ("en", NSAppearance.Name.aqua), ("tr", NSAppearance.Name.darkAqua), ("tr", NSAppearance.Name.aqua)] {
            let appLabel = appearance == .darkAqua ? "dark" : "light"
            let hosted = makeHostedApp(language: language, appearance: appearance, initialSize: CGSize(width: 1080, height: 740))
            defer { hosted.window.close() }

            for section in [VideoToolboxSection.compress, .subtitles] {
                hosted.appState.videoToolboxStore.selectedSection = section
                navigate(hosted, to: .videoToolbox)

                for sz in m29To32Sizes {
                    resizeWindow(hosted, to: sz, settle: 0.03)
                    let violations = inspectGeometry(hosted: hosted, destination: .videoToolbox, size: sz, language: language, appearance: appLabel)
                    XCTAssertTrue(violations.isEmpty, "[videoToolbox.\(section.rawValue) \(language)/\(appLabel) @ \(Int(sz.width))x\(Int(sz.height))] Violations: \(violations)")
                }

                // Roundtrip: 1600x900 -> 820x580 -> 1600x900
                resizeWindow(hosted, to: CGSize(width: 1600, height: 900), settle: 0.04)
                resizeWindow(hosted, to: CGSize(width: 820, height: 580), settle: 0.04)
                resizeWindow(hosted, to: CGSize(width: 1600, height: 900), settle: 0.04)
                let rtViolations = inspectGeometry(hosted: hosted, destination: .videoToolbox, size: CGSize(width: 1600, height: 900), language: language, appearance: appLabel)
                XCTAssertTrue(rtViolations.isEmpty, "[videoToolbox.\(section.rawValue) \(language)/\(appLabel) post-roundtrip] Violations: \(rtViolations)")
            }
        }

        // 2. M30-M32 surfaces in EN & TR at 820x580, 1020x680, 1440x860 + UpdateCheckSheetView
        let previousRequestedPresetSection = PresetManager.shared.requestedSection
        let previousSettingsTab = SettingsNavigationCoordinator.shared.requestedTab
        let previousPreventSleep = AppSettings.shared.preventSleepWhileConverting
        let previousBatteryThrottle = AppSettings.shared.reduceConcurrencyOnBatteryOrLowPower
        defer {
            PresetManager.shared.requestedSection = previousRequestedPresetSection
            SettingsNavigationCoordinator.shared.requestedTab = previousSettingsTab
            AppSettings.shared.preventSleepWhileConverting = previousPreventSleep
            AppSettings.shared.reduceConcurrencyOnBatteryOrLowPower = previousBatteryThrottle
        }

        for language in ["en", "tr"] {
            let hosted = makeHostedApp(language: language, appearance: .darkAqua, initialSize: CGSize(width: 1080, height: 740))
            defer { hosted.window.close() }

            AppSettings.shared.preventSleepWhileConverting = true
            AppSettings.shared.reduceConcurrencyOnBatteryOrLowPower = true

            // Seed a failed job so Jobs header renders Retry Failed, Clear Failed, and power status pills
            let missingJob = ConversionJob(
                inputURLs: [sandbox.documentsURL.appendingPathComponent("m33_missing_input.png")],
                inputFormat: .png,
                outputFormat: .jpg,
                outputDirectory: sandbox.rootURL.appendingPathComponent("Outputs", isDirectory: true)
            )
            hosted.appState.conversionQueue.enqueue(job: missingJob)
            stepRunLoop(0.25)

            for section in [ImageToolboxSection.backgroundRemoval, .upscale] {
                hosted.appState.imageToolboxStore.selectedSection = section
                navigate(hosted, to: .imageToolbox)
                for sz in m29To32Sizes {
                    resizeWindow(hosted, to: sz, settle: 0.03)
                    let v = inspectGeometry(hosted: hosted, destination: .imageToolbox, size: sz, language: language, appearance: "dark")
                    XCTAssertTrue(v.isEmpty, "[imageToolbox.\(section.rawValue) \(language) @ \(Int(sz.width))x\(Int(sz.height))] Violations: \(v)")
                }
            }

            PresetManager.shared.requestedSection = .pipelines
            navigate(hosted, to: .presets)
            for sz in m29To32Sizes {
                resizeWindow(hosted, to: sz, settle: 0.03)
                let v = inspectGeometry(hosted: hosted, destination: .presets, size: sz, language: language, appearance: "dark")
                XCTAssertTrue(v.isEmpty, "[presets.pipelines \(language) @ \(Int(sz.width))x\(Int(sz.height))] Violations: \(v)")
            }

            navigate(hosted, to: .jobs)
            for sz in m29To32Sizes {
                resizeWindow(hosted, to: sz, settle: 0.03)
                let v = inspectGeometry(hosted: hosted, destination: .jobs, size: sz, language: language, appearance: "dark")
                XCTAssertTrue(v.isEmpty, "[jobs \(language) @ \(Int(sz.width))x\(Int(sz.height))] Violations: \(v)")
            }

            for tab in [SettingsTabSelection.general, .advanced] {
                SettingsNavigationCoordinator.shared.requestedTab = tab
                navigate(hosted, to: .settings)
                for sz in m29To32Sizes {
                    resizeWindow(hosted, to: sz, settle: 0.03)
                    let v = inspectGeometry(hosted: hosted, destination: .settings, size: sz, language: language, appearance: "dark")
                    XCTAssertTrue(v.isEmpty, "[settings.\(tab.rawValue) \(language) @ \(Int(sz.width))x\(Int(sz.height))] Violations: \(v)")
                }
            }

            // UpdateCheckSheetView modal geometry check
            let sheetRoot = UpdateCheckSheetView(checker: AppUpdateChecker(currentVersionProvider: { "2.0.1" }))
                .environment(\.locale, Locale(identifier: language))
                .frame(width: 500, height: 420)
            let sheetWindow = NSWindow(
                contentRect: NSRect(x: 100, y: 100, width: 500, height: 420),
                styleMask: [.titled, .closable],
                backing: .buffered,
                defer: false
            )
            sheetWindow.isReleasedWhenClosed = false
            sheetWindow.appearance = NSAppearance(named: .darkAqua)
            sheetWindow.contentViewController = NSHostingController(rootView: sheetRoot)
            sheetWindow.setFrame(NSRect(x: 100, y: 100, width: 500, height: 420), display: true)
            sheetWindow.layoutIfNeeded()
            stepRunLoop(0.05)
            defer { sheetWindow.close() }

            if let sheetContent = sheetWindow.contentView {
                let sheetBounds = sheetContent.convert(sheetContent.bounds, to: nil)
                for leaf in collectControlLeaves(in: sheetWindow) {
                    let f = leaf.frameInWindow
                    if leaf.isInsideVerticalScroll && (f.intersection(leaf.visibleClipInWindow).isNull || f.intersection(leaf.visibleClipInWindow).height <= 0.5) {
                        continue
                    }
                    XCTAssertGreaterThan(f.width, 1.0, "[UpdateCheckSheetView \(language)] Collapsed control \(leaf.identifier) \(leaf.label)")
                    XCTAssertGreaterThan(f.height, 1.0, "[UpdateCheckSheetView \(language)] Collapsed control \(leaf.identifier) \(leaf.label)")
                    XCTAssertLessThanOrEqual(f.maxX, sheetBounds.maxX + 1.5, "[UpdateCheckSheetView \(language)] Right overflow \(leaf.identifier) \(leaf.label)")
                    if !leaf.isInsideVerticalScroll {
                        XCTAssertGreaterThanOrEqual(f.minY, sheetBounds.minY - 1.5, "[UpdateCheckSheetView \(language)] Bottom overflow \(leaf.identifier) \(leaf.label)")
                    }
                }
            }
        }
    }
}
