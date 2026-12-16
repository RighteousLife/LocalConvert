import XCTest
import SwiftUI
import AppKit
import CoreGraphics
import CoreText
@testable import LocalConvert

@MainActor
final class Milestone51ShortcutsAccessibilityAndLocalizationTests: XCTestCase {

    private var sandbox: TestSandbox!
    private var previousAppState: AppState?

    override func setUp() async throws {
        continueAfterFailure = false
        previousAppState = AppState.shared
        sandbox = try TestSandbox(runID: "M51-Phase5-L10n-\(UUID().uuidString)")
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
            throw NSError(domain: "M51Phase5", code: 1)
        }
        ctx.beginPDFPage(nil)
        ctx.setFillColor(.white)
        ctx.fill(box)
        let font = CTFontCreateWithName("Helvetica" as CFString, 16, nil)
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: "M51 Layout Test", attributes: [.font: font]))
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

    // MARK: - 1. Shortcuts Conflict-Free, LC-016 Navigation Parity & App Menu Wiring

    func testM51ShortcutsAreConflictFreePreserveLC016AndWiredInLocalConvertApp() throws {
        XCTAssertFalse(KeyboardShortcutDescriptor.hasDuplicateShortcuts, "Keyboard shortcut catalog must not contain duplicates")

        // Preserve LC-016 1:1 Navigation ⌘1..⌘9 parity
        let navShortcuts = KeyboardShortcutDescriptor.defaultShortcuts
            .filter { $0.category == "Navigation" }
            .map(\.shortcut)
        XCTAssertEqual(navShortcuts, (1...9).map { "⌘\($0)" })

        let batchRename = try XCTUnwrap(KeyboardShortcutDescriptor.descriptor(forID: "batch_rename"))
        XCTAssertEqual(batchRename.shortcut, "⌥⌘B")
        XCTAssertEqual(batchRename.category, "Edit")
        XCTAssertNotNil(batchRename.swiftUIKeyboardShortcut)

        let appSource = try String(
            contentsOf: repoRootURL().appendingPathComponent("LocalConvert/App/LocalConvertApp.swift"),
            encoding: .utf8
        )
        XCTAssertTrue(appSource.contains("swiftUIShortcut(forID: \"batch_rename\")"))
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
        let nsExt = try XCTUnwrap(plist["NSExtension"] as? [String: Any])
        XCTAssertEqual(nsExt["NSExtensionPointIdentifier"] as? String, "com.apple.services")
    }

    // MARK: - 3. M51 EN + TR Localization Parity

    func testM51LocalizationKeysHaveFullENAndTRParity() throws {
        let xcstringsURL = repoRootURL().appendingPathComponent("LocalConvert/Resources/Localizable.xcstrings")
        let data = try Data(contentsOf: xcstringsURL)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let strings = try XCTUnwrap(json["strings"] as? [String: Any])

        let requiredKeys = [
            "Smart Template",
            "Use regular expression",
            "Auto-disambiguate collisions (_1, _2)",
            "Metadata Tokens",
            "Do not upscale smaller images",
            "Live Codec Comparison",
            "Compare Codecs",
            "Smallest",
            "Plain Text (.txt)",
            "Markdown (.md)",
            "Preserve original bytes if compressed output is larger",
            "Also export extracted text sidecar (.txt / .md)",
            "Sidecar Format:",
            "Keep Source File",
            "Move to Archive Subfolder",
            "Move to Trash",
            "After Conversion",
            "Archive Subfolder",
            "Allowed Extensions (e.g. png, jpg, wav)",
            "Output Filename Template (optional, e.g. {name}_{date})",
            "Batch Rename Files..."
        ]

        for key in requiredKeys {
            let entry = try XCTUnwrap(strings[key] as? [String: Any], "Missing key in Localizable.xcstrings: \(key)")
            let locs = try XCTUnwrap(entry["localizations"] as? [String: Any], "Missing localizations for: \(key)")
            let enUnit = try XCTUnwrap((locs["en"] as? [String: Any])?["stringUnit"] as? [String: Any])
            let trUnit = try XCTUnwrap((locs["tr"] as? [String: Any])?["stringUnit"] as? [String: Any])
            let enVal = (enUnit["value"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let trVal = (trUnit["value"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            XCTAssertFalse(enVal.isEmpty, "Empty EN value for \(key)")
            XCTAssertFalse(trVal.isEmpty, "Empty TR value for \(key)")
        }
    }

    // MARK: - 4. 820x580 EN & TR Layout Audit for All M51 Views

    func testAllM51ViewsRenderCleanlyAt820x580InENAndTR() throws {
        let appState = makeIsolatedAppState()
        defer { appState.watchFolderManager.stopAll() }

        let pdfURL = try makeTinyPDF(named: "m51_layout.pdf")
        let droppedPDF = DroppedFile(url: pdfURL, detectionResult: FileDetector().detect(url: pdfURL))
        appState.droppedFiles = [droppedPDF]

        for localeID in ["en", "tr"] {
            let locale = Locale(identifier: localeID)
            let windowSize = CGSize(width: 820, height: 580)
            let contentBounds = CGRect(origin: .zero, size: windowSize)

            let viewPairs: [(String, AnyView)] = [
                (
                    "BatchRenamerSheetView-\(localeID)",
                    AnyView(
                        BatchRenamerSheetView(controller: BatchRenamerSheetController(isPresented: true))
                            .environmentObject(appState)
                            .environment(\.locale, locale)
                    )
                ),
                (
                    "FilenameTemplateBuilderView-\(localeID)",
                    AnyView(
                        FilenameTemplateBuilderView()
                            .frame(width: 560)
                            .padding()
                            .environment(\.locale, locale)
                    )
                ),
                (
                    "ImageComparisonView-\(localeID)",
                    AnyView(
                        ImageComparisonView(
                            sourceURL: nil,
                            outputFormat: .webp,
                            config: ImageToolboxConfig(),
                            snapshot: nil,
                            isLoading: false,
                            statusText: "",
                            onRefresh: {},
                            onCancel: {}
                        )
                        .environment(\.locale, locale)
                    )
                ),
                (
                    "PDFCompressOptionsView-\(localeID)",
                    AnyView(
                        ScrollView {
                            PDFCompressOptionsView(
                                selectedFiles: [droppedPDF],
                                options: .constant(PDFCompressionOptions.forProfile(.balanced))
                            )
                            .padding()
                        }
                        .environment(\.locale, locale)
                    )
                ),
                (
                    "PDFOCRView-\(localeID)",
                    AnyView(
                        ScrollView {
                            PDFOCRView(
                                selectedFiles: [droppedPDF],
                                password: .constant(""),
                                onRunOCR: { _ in }
                            )
                            .padding()
                        }
                        .environmentObject(appState)
                        .environment(\.locale, locale)
                    )
                ),
                (
                    "WatchFolderEditSheetView-\(localeID)",
                    AnyView(
                        WatchFolderEditSheetView(
                            existingRule: nil,
                            manager: appState.watchFolderManager,
                            presetManager: PresetManager.shared,
                            defaultOutputLocation: .sameFolder,
                            customAppOutputDirectory: nil,
                            onSaved: { _ in }
                        )
                        .environment(\.locale, locale)
                    )
                )
            ]

            for (label, content) in viewPairs {
                let hosting = NSHostingView(rootView: content)
                hosting.frame = contentBounds

                let window = NSWindow(
                    contentRect: contentBounds,
                    styleMask: [.titled, .closable, .resizable],
                    backing: .buffered,
                    defer: false
                )
                window.contentView = hosting
                window.layoutIfNeeded()
                hosting.layoutSubtreeIfNeeded()
                RunLoop.current.run(until: Date().addingTimeInterval(0.03))

                verifyControlsWithinBounds(in: hosting, bounds: contentBounds, label: label)
                window.contentView = nil
            }
        }
    }
}
