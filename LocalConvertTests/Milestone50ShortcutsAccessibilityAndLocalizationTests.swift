import XCTest
import SwiftUI
import AppKit
import CoreGraphics
import CoreText
@testable import LocalConvert

@MainActor
final class Milestone50ShortcutsAccessibilityAndLocalizationTests: XCTestCase {

    private var sandbox: TestSandbox!
    private var previousAppState: AppState?

    override func setUp() async throws {
        continueAfterFailure = false
        previousAppState = AppState.shared
        sandbox = try TestSandbox(runID: "M50-Phase5-L10n-\(UUID().uuidString)")
        AppStoragePaths.setTestOverrides(
            sandboxRoot: sandbox.rootURL,
            defaultsSuiteName: sandbox.userDefaultsSuiteName
        )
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
        previousAppState = nil
    }

    private func repoRootURL() -> URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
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

    private func makeTinyPDF(named name: String) throws -> URL {
        let url = sandbox.documentsURL.appendingPathComponent(name)
        var box = CGRect(x: 0, y: 0, width: 612, height: 792)
        guard let ctx = CGContext(url as CFURL, mediaBox: &box, nil) else {
            throw NSError(domain: "M50Phase5Tests", code: 1)
        }
        ctx.beginPDFPage(nil)
        ctx.setFillColor(.white)
        ctx.fill(box)
        let font = CTFontCreateWithName("Helvetica" as CFString, 16, nil)
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: "M50 Layout & Inspection Test", attributes: [.font: font]))
        ctx.textPosition = CGPoint(x: 40, y: 720)
        CTLineDraw(line, ctx)
        ctx.endPDFPage()
        ctx.closePDF()
        return url
    }

    private func verifyControlsWithinBounds(in view: NSView, bounds: CGRect, label: String) {
        guard !view.isHidden, view.alphaValue > 0.01 else { return }
        if (view is NSButton && !(view is NSPopUpButton)) || view is NSSegmentedControl {
            let rect = view.convert(view.bounds, to: nil)
            if rect.width > 1 && rect.height > 1 {
                XCTAssertLessThanOrEqual(rect.maxX, bounds.maxX + 2.0, "[\(label)] Control overflows right edge: \(rect) vs \(bounds)")
                XCTAssertGreaterThanOrEqual(rect.minX, bounds.minX - 2.0, "[\(label)] Control overflows left edge: \(rect) vs \(bounds)")
            }
        }
        for sub in view.subviews {
            verifyControlsWithinBounds(in: sub, bounds: bounds, label: label)
        }
    }

    // MARK: - 1. Keyboard Shortcuts Conflict-Free & Menu Wiring

    func testNewShortcutsAreConflictFreeAndWiredInLocalConvertApp() throws {
        XCTAssertFalse(KeyboardShortcutDescriptor.hasDuplicateShortcuts, "Keyboard shortcut catalog must not contain duplicate shortcuts")

        let retryDesc = try XCTUnwrap(KeyboardShortcutDescriptor.descriptor(forID: "retry_failed"))
        XCTAssertEqual(retryDesc.shortcut, "⌥⌘R")
        XCTAssertNotNil(retryDesc.swiftUIKeyboardShortcut)

        let videoDesc = try XCTUnwrap(KeyboardShortcutDescriptor.descriptor(forID: "nav_video"))
        XCTAssertEqual(videoDesc.shortcut, "⌥⌘V")
        XCTAssertNotNil(videoDesc.swiftUIKeyboardShortcut)

        let appSource = try String(
            contentsOf: repoRootURL().appendingPathComponent("LocalConvert/App/LocalConvertApp.swift"),
            encoding: .utf8
        )
        XCTAssertTrue(appSource.contains("swiftUIShortcut(forID: \"retry_failed\")"))
        XCTAssertTrue(appSource.contains("swiftUIShortcut(forID: \"nav_video\")"))
    }

    // MARK: - 2. Quick Actions Compatibility

    func testQuickActionsBundleAndRouterRemainIntact() throws {
        let root = repoRootURL()
        let handlerURL = root.appendingPathComponent("LocalConvertQuickActions/ActionRequestHandler.swift")
        let plistURL = root.appendingPathComponent("LocalConvertQuickActions/Info.plist")
        XCTAssertTrue(FileManager.default.fileExists(atPath: handlerURL.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: plistURL.path))

        let plistData = try Data(contentsOf: plistURL)
        let plist = try XCTUnwrap(PropertyListSerialization.propertyList(from: plistData, format: nil) as? [String: Any])
        XCTAssertEqual(plist["CFBundlePackageType"] as? String, "XPC!")
        XCTAssertNotNil(plist["NSExtension"])
    }

    // MARK: - 3. M50 EN + TR Localization Parity & Zero Placeholder Mismatches

    func testM50LocalizationKeysHaveFullENAndTRParity() throws {
        let catalogURL = repoRootURL().appendingPathComponent("LocalConvert/Resources/Localizable.xcstrings")
        let data = try Data(contentsOf: catalogURL)
        let root = try XCTUnwrap(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        let strings = try XCTUnwrap(root["strings"] as? [String: [String: Any]])

        let requiredKeys = [
            "Validating",
            "Preparing",
            "Processing",
            "Finalizing",
            "Only failed conversions can be retried.",
            "Cannot retry: source file \"%@\" is missing.",
            "Leading Only",
            "Trailing Only",
            "Original (A)",
            "Processed (B)",
            "A/B Preview Comparison",
            "Loudness Match",
            "Silence Trimming",
            "Custom LUFS & True Peak Target",
            "Trim Video",
            "Trim Mode",
            "Start Time",
            "End Time",
            "Page range cannot be empty.",
            "Duplicate page number %lld is not allowed.",
            "Text Layer",
            "Available (%lld chars sampled across %lld page(s))",
            "Retry Failed Jobs",
            "Switch to Video Toolbox"
        ]

        let placeholderRegex = try NSRegularExpression(pattern: #"%(?:\d+\$)?(?:lld|@|(?:\.\d+)?f)"#)

        for key in requiredKeys {
            let entry = try XCTUnwrap(strings[key], "Missing xcstrings key '\(key)'")
            let locs = try XCTUnwrap(entry["localizations"] as? [String: Any], "Missing localizations for '\(key)'")
            let enUnit = try XCTUnwrap((locs["en"] as? [String: Any])?["stringUnit"] as? [String: Any], "Missing en for '\(key)'")
            let trUnit = try XCTUnwrap((locs["tr"] as? [String: Any])?["stringUnit"] as? [String: Any], "Missing tr for '\(key)'")

            XCTAssertEqual(enUnit["state"] as? String, "translated", "EN not translated for '\(key)'")
            XCTAssertEqual(trUnit["state"] as? String, "translated", "TR not translated for '\(key)'")

            let enVal = try XCTUnwrap(enUnit["value"] as? String)
            let trVal = try XCTUnwrap(trUnit["value"] as? String)
            XCTAssertFalse(enVal.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            XCTAssertFalse(trVal.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

            let enCount = placeholderRegex.numberOfMatches(in: enVal, range: NSRange(enVal.startIndex..<enVal.endIndex, in: enVal))
            let trCount = placeholderRegex.numberOfMatches(in: trVal, range: NSRange(trVal.startIndex..<trVal.endIndex, in: trVal))
            XCTAssertEqual(enCount, trCount, "Placeholder count mismatch for '\(key)': EN=\(enCount) TR=\(trCount)")
        }
    }

    // MARK: - 4. 820x580 EN & TR Layout Audit for All New/Updated Views

    func testAllM50ViewsRenderCleanlyAt820x580InENAndTR() throws {
        let pdfURL = try makeTinyPDF(named: "m50_layout.pdf")
        let pdfDet = FileDetector().detect(url: pdfURL)
        let pdfFile = DroppedFile(url: pdfURL, detectionResult: pdfDet)

        let audioURL = sandbox.documentsURL.appendingPathComponent("m50_dummy.wav")
        try Data("RIFF0000WAVE".utf8).write(to: audioURL)

        let videoURL = sandbox.documentsURL.appendingPathComponent("m50_dummy.mp4")
        try Data("00000000ftyp".utf8).write(to: videoURL)

        for lang in ["en", "tr"] {
            let appState = makeIsolatedAppState()
            let failedJob = ConversionJob(
                inputURLs: [sandbox.documentsURL.appendingPathComponent("missing_for_ui.png")],
                inputFormat: .png,
                outputFormat: .jpg,
                outputDirectory: sandbox.outputsURL
            )
            appState.conversionManager.registerPending(job: failedJob)
            appState.conversionManager.jobStatuses[failedJob.id] = .failed(.inputFileNotFound(failedJob.inputURLs[0]))
            appState.videoToolboxStore.setPrimaryVideo(videoURL)
            appState.videoToolboxStore.selectedSection = .trim

            let views: [(String, AnyView)] = [
                ("JobsCenterView", AnyView(JobsCenterView().environmentObject(appState))),
                ("AudioStudioEnhancerView", AnyView(AudioStudioEnhancerView(initialInputURLs: [audioURL]))),
                ("VideoToolboxView.trim", AnyView(VideoToolboxView().environmentObject(appState))),
                ("PDFInspectorSecurityView", AnyView(PDFInspectorSecurityView(selectedFiles: [pdfFile], password: .constant(""), onApplySecurity: { _ in })))
            ]

            for (name, view) in views {
                let localeView = view.environment(\.locale, Locale(identifier: lang))
                let controller = NSHostingController(rootView: localeView)
                let window = NSWindow(
                    contentRect: NSRect(x: 0, y: 0, width: 820, height: 580),
                    styleMask: [.titled, .closable, .resizable],
                    backing: .buffered,
                    defer: false
                )
                window.isReleasedWhenClosed = false
                window.contentViewController = controller
                window.setContentSize(NSSize(width: 820, height: 580))
                window.layoutIfNeeded()
                RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.04))
                window.layoutIfNeeded()

                let constrained = controller.sizeThatFits(in: CGSize(width: 820, height: 580))
                XCTAssertFalse(constrained.width.isNaN || constrained.height.isNaN, "[\(lang)/\(name)] non-finite size")
                XCTAssertLessThanOrEqual(constrained.width, 820.5, "[\(lang)/\(name)] constrained width exceeds 820pt")

                if let content = window.contentView {
                    verifyControlsWithinBounds(in: content, bounds: content.bounds, label: "\(lang)/\(name)")
                }
                window.close()
            }
        }
    }
}
