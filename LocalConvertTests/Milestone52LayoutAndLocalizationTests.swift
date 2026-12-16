import XCTest
import SwiftUI
import AppKit
@testable import LocalConvert

@MainActor
final class Milestone52LayoutAndLocalizationTests: XCTestCase {

    private var sandbox: TestSandbox!

    override func setUp() async throws {
        continueAfterFailure = false
        sandbox = try TestSandbox(runID: "M52-Phase4-LayoutLoc-\(UUID().uuidString)")
        AppStoragePaths.setTestOverrides(
            sandboxRoot: sandbox.rootURL,
            defaultsSuiteName: sandbox.userDefaultsSuiteName
        )
    }

    override func tearDown() async throws {
        AppStoragePaths.clearTestOverrides()
        if let sandbox {
            if case .failure(let error) = sandbox.cleanup() {
                XCTFail("TestSandbox cleanup failed: \(error.localizedDescription)")
            }
        }
        sandbox = nil
    }

    private func repoRootURL() -> URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
    }

    private func hostView<V: View>(
        _ view: V,
        size: CGSize = CGSize(width: 820, height: 580),
        localeIdentifier: String
    ) -> (window: NSWindow, hosting: NSView) {
        let localized = view.environment(\.locale, Locale(identifier: localeIdentifier))
        let hosting = NSHostingView(rootView: localized)
        hosting.frame = CGRect(origin: .zero, size: size)
        let window = NSWindow(
            contentRect: CGRect(origin: .zero, size: size),
            styleMask: [.titled, .closable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.contentView = hosting
        hosting.layoutSubtreeIfNeeded()
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.05))
        hosting.layoutSubtreeIfNeeded()
        return (window, hosting)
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

    // MARK: - 1. M52 EN + TR Localization Parity & Placeholder Integrity

    func testM52LocalizationKeysHaveFullENAndTRParityAndMatchingPlaceholders() throws {
        let xcstringsURL = repoRootURL().appendingPathComponent("LocalConvert/Resources/Localizable.xcstrings")
        let data = try Data(contentsOf: xcstringsURL)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let strings = try XCTUnwrap(json["strings"] as? [String: Any])

        let requiredKeys = [
            "Extension filtered out",
            "Generated output excluded",
            "Currently processing",
            "Already processed (unchanged)",
            "Preview Matches",
            "Hide Preview",
            "Preview matching files for %@",
            "Dry-Run Preview (%lld ready)",
            "%lld ready",
            "%lld processed",
            "%lld filtered",
            "Preview limited to the first %lld visible files. No files were modified or queued.",
            "No new matching files would be queued right now.",
            "…and %lld more matching files",
            "Date + Name",
            "Music Track",
            "Photo Dimensions",
            "Sequential",
            "Built-In Presets",
            "Saved Presets",
            "Delete Saved Preset",
            "Template Presets",
            "Save current rules as a reusable preset",
            "Save template preset",
            "Save Template Preset",
            "Preset name",
            "Saved template preset \"%@\".",
            "Default",
            "Fastest",
            "Sort by:",
            "Sort Codecs",
            "Active Format",
            "Use Format",
            "Use %@ as output format",
            "Original-byte fallback is skipped when stripping metadata or converting to grayscale, because those transforms must rewrite the PDF.",
            "Running on-device OCR...",
            "Extracting text from page %lld of %lld...",
            "Text extraction complete",
            "Extract & Copy Text",
            "Extract text on-device and copy to clipboard",
            "Copied %lld characters from 1 page to clipboard.",
            "Copied %lld characters from %lld pages to clipboard.",
            "No recognizable text was found on 1 page. Your clipboard was left unchanged.",
            "No recognizable text was found across %lld pages. Your clipboard was left unchanged."
        ]

        let placeholderRegex = try NSRegularExpression(pattern: #"%(?:\d+\$)?(?:lld|@)"#)

        for key in requiredKeys {
            let entry = try XCTUnwrap(strings[key] as? [String: Any], "Missing M52 key in Localizable.xcstrings: \(key)")
            let locs = try XCTUnwrap(entry["localizations"] as? [String: Any], "Missing localizations for \(key)")
            let enUnit = try XCTUnwrap((locs["en"] as? [String: Any])?["stringUnit"] as? [String: Any], "Missing EN unit for \(key)")
            let trUnit = try XCTUnwrap((locs["tr"] as? [String: Any])?["stringUnit"] as? [String: Any], "Missing TR unit for \(key)")
            let enVal = try XCTUnwrap(enUnit["value"] as? String)
            let trVal = try XCTUnwrap(trUnit["value"] as? String)

            XCTAssertEqual(enUnit["state"] as? String, "translated", "Untranslated EN for \(key)")
            XCTAssertEqual(trUnit["state"] as? String, "translated", "Untranslated TR for \(key)")
            XCTAssertFalse(enVal.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            XCTAssertFalse(trVal.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            XCTAssertNotEqual(enVal, trVal, "Turkish localization should be translated, not copied verbatim from English for '\(key)'")

            let enCount = placeholderRegex.numberOfMatches(in: enVal, range: NSRange(enVal.startIndex..., in: enVal))
            let trCount = placeholderRegex.numberOfMatches(in: trVal, range: NSRange(trVal.startIndex..., in: trVal))
            XCTAssertEqual(enCount, trCount, "Placeholder count mismatch for '\(key)'")
        }
    }

    // MARK: - 2. Shortcuts & LC-016 Navigation Invariant Preservation

    func testShortcutsAndLC016NavigationParityRemainIntact() {
        XCTAssertFalse(KeyboardShortcutDescriptor.hasDuplicateShortcuts)
        let navShortcuts = KeyboardShortcutDescriptor.defaultShortcuts
            .filter { $0.category == "Navigation" }
            .map(\.shortcut)
        XCTAssertEqual(navShortcuts, (1...9).map { "⌘\($0)" })
    }

    // MARK: - 3. 820x580 EN & TR Layout Fit Across All M52 Updated Views

    func testM52UpdatedViewsFit820x580WithoutHorizontalOverflowInENAndTR() throws {
        let samplePDF = sandbox.rootURL.appendingPathComponent("sample.pdf")
        let samplePNG = sandbox.rootURL.appendingPathComponent("sample.png")
        try Data("%PDF-1.4\n".utf8).write(to: samplePDF)
        try Data([0x89, 0x50, 0x4E, 0x47]).write(to: samplePNG)

        let detector = FileDetector()
        let droppedPDF = DroppedFile(url: samplePDF, detectionResult: detector.detect(url: samplePDF))
        let droppedPNG = DroppedFile(url: samplePNG, detectionResult: detector.detect(url: samplePNG))
        let appState = AppState()
        appState.droppedFiles = [droppedPNG]

        let targetSize = CGSize(width: 820, height: 580)
        let bounds = CGRect(origin: .zero, size: targetSize)

        for locale in ["en", "tr"] {
            // 1. BatchRenamerSheetView (with Template Presets menu + Save Preset button)
            let batchRenamer = BatchRenamerSheetView(
                controller: BatchRenamerSheetController(isPresented: true),
                presetStore: BatchRenameTemplatePresetStore(defaults: UserDefaults(suiteName: sandbox.userDefaultsSuiteName)!)
            )
            .environmentObject(appState)
            let (w1, h1) = hostView(batchRenamer, size: targetSize, localeIdentifier: locale)
            verifyControlsWithinBounds(in: h1, bounds: bounds, label: "BatchRenamerSheetView-\(locale)")
            w1.orderOut(nil)

            // 2. ImageComparisonView (with Sort AppSegmentedBar + Use Format callback)
            let imgCompare = ImageComparisonView(
                sourceURL: samplePNG,
                outputFormat: .webp,
                config: ImageToolboxConfig(),
                snapshot: nil,
                isLoading: false,
                statusText: "",
                onRefresh: {},
                onCancel: {},
                onSelectOutputFormat: { _ in }
            )
            let (w2, h2) = hostView(imgCompare, size: targetSize, localeIdentifier: locale)
            verifyControlsWithinBounds(in: h2, bounds: bounds, label: "ImageComparisonView-\(locale)")
            w2.orderOut(nil)

            // 3. PDFCompressOptionsView (with avoidBloatedOutput + advisory banner visible)
            var compressOpts = PDFCompressionOptions.forProfile(.maximumQuality)
            compressOpts.avoidBloatedOutput = true
            compressOpts.stripMetadata = true
            let pdfCompress = PDFCompressOptionsView(
                selectedFiles: [droppedPDF],
                options: .constant(compressOpts)
            )
            let (w3, h3) = hostView(pdfCompress, size: targetSize, localeIdentifier: locale)
            verifyControlsWithinBounds(in: h3, bounds: bounds, label: "PDFCompressOptionsView-\(locale)")
            w3.orderOut(nil)

            // 4. PDFOCRView (with Extract & Copy Text button + Inspect Searchable Text button)
            let pdfOCR = PDFOCRView(
                selectedFiles: [droppedPDF],
                password: .constant(""),
                onRunOCR: { _ in }
            )
            .environmentObject(appState)
            let (w4, h4) = hostView(pdfOCR, size: targetSize, localeIdentifier: locale)
            verifyControlsWithinBounds(in: h4, bounds: bounds, label: "PDFOCRView-\(locale)")
            w4.orderOut(nil)
        }
    }
}
