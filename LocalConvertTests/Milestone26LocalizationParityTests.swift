import XCTest
import SwiftUI
import AppKit
@testable import LocalConvert

@MainActor
final class Milestone26LocalizationParityTests: XCTestCase {

    private var sandbox: TestSandbox!
    private var previousAppState: AppState?

    override func setUp() async throws {
        continueAfterFailure = true
        previousAppState = AppState.shared
        sandbox = try TestSandbox(runID: "M26-Localization-\(UUID().uuidString)")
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

    // MARK: - 1. DesignSystem Localization-Aware APIs

    func testDesignSystemComponentsAcceptLocalizedStringKeyAndDynamicStrings() {
        let dynamicTitle = "dynamic-file.pdf"
        let dynamicError = "Sample runtime error message"
        let optionalAction: String? = "Reveal"

        let stack = VStack(spacing: 8) {
            AppCard(title: "Compression Profile", icon: "slider.horizontal.3") {
                Text("Preview Content")
            }
            AppCard(title: dynamicTitle) {
                Text("Dynamic Content")
            }
            AppCard(verbatimTitle: nil) {
                Text("Untitled Content")
            }
            AppInfoBanner(style: .info, message: "Dismiss notice", actionTitle: "OK", onAction: {}, onDismiss: {})
            AppInfoBanner(style: .error, message: dynamicError, actionTitle: optionalAction, onAction: {}, onDismiss: {})
            AppEmptyStateView(
                icon: "tray",
                title: "No Active or Recent Jobs",
                subtitle: "Try selecting 'All' to see all conversion jobs.",
                primaryButtonTitle: "Show All Jobs",
                primaryButtonIcon: "line.3.horizontal.decrease.circle",
                onPrimaryAction: {}
            )
            AppEmptyStateView(
                icon: "exclamationmark.triangle",
                title: dynamicTitle,
                subtitle: dynamicError,
                primaryButtonTitle: optionalAction,
                onPrimaryAction: {}
            )
            AppLoadingStateView(message: "Loading metadata...")
            AppLoadingStateView(message: dynamicTitle)
            AppToolboxHeader(title: "Page Studio", subtitle: "Convert, resize, crop, optimize, remove background, and watermark")
            AppSidebarSectionHeader(title: "Organize")
            AppToolboxSidebarRow("Merge PDFs", systemImage: "doc.on.doc")
        }

        let host = NSHostingController(
            rootView: stack
                .environment(\.locale, Locale(identifier: "tr"))
                .frame(width: 500, height: 600)
        )
        host.view.frame = NSRect(x: 0, y: 0, width: 500, height: 600)
        host.view.layoutSubtreeIfNeeded()
        XCTAssertFalse(host.view.fittingSize.width.isNaN)
        XCTAssertFalse(host.view.fittingSize.height.isNaN)
    }

    // MARK: - 2. Localizable.xcstrings Integrity & Milestone 26 Key Parity

    func testCatalogJSONParityAndMilestone26Keys() throws {
        let projectRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let catalogURL = projectRoot.appendingPathComponent("LocalConvert/Resources/Localizable.xcstrings")
        let data = try Data(contentsOf: catalogURL)
        let root = try XCTUnwrap(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(root["sourceLanguage"] as? String, "en")
        XCTAssertEqual(root["version"] as? String, "1.0")

        let strings = try XCTUnwrap(root["strings"] as? [String: [String: Any]])
        XCTAssertGreaterThanOrEqual(strings.count, 3000)

        let placeholderRegex = try NSRegularExpression(pattern: #"%(?:\d+\$)?(?:lld|@)"#)
        for (key, entry) in strings {
            let locs = try XCTUnwrap(entry["localizations"] as? [String: Any], "Missing localizations for '\(key)'")
            let enUnit = try XCTUnwrap((locs["en"] as? [String: Any])?["stringUnit"] as? [String: Any], "Missing en for '\(key)'")
            let trUnit = try XCTUnwrap((locs["tr"] as? [String: Any])?["stringUnit"] as? [String: Any], "Missing tr for '\(key)'")
            let enVal = try XCTUnwrap(enUnit["value"] as? String)
            let trVal = try XCTUnwrap(trUnit["value"] as? String)
            XCTAssertEqual(enUnit["state"] as? String, "translated", "Untranslated en for '\(key)'")
            XCTAssertEqual(trUnit["state"] as? String, "translated", "Untranslated tr for '\(key)'")
            XCTAssertFalse(enVal.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, "Empty en for '\(key)'")
            XCTAssertFalse(trVal.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, "Empty tr for '\(key)'")

            let enMatches = placeholderRegex.numberOfMatches(in: enVal, range: NSRange(enVal.startIndex..., in: enVal))
            let trMatches = placeholderRegex.numberOfMatches(in: trVal, range: NSRange(trVal.startIndex..., in: trVal))
            XCTAssertEqual(enMatches, trMatches, "Placeholder parity mismatch for '\(key)': '\(enVal)' vs '\(trVal)'")
        }

        let auditedKeys: [String] = [
            "Dismiss notice",
            "Convert File",
            "Convert %lld Files",
            "1 result",
            "%lld results",
            "Compress PDF",
            "WhatsApp / Discord (<10 MB)",
            "Batch Rename Files",
            "Keyboard Shortcuts Cheatsheet",
            "Basic Information",
            "Compression Profile Presets",
            "Vector-Preserving Quartz Optimization (DPI + JPEG)",
            "Entire Project Mix",
            "No Active or Recent Jobs",
            "Subfolder inside Watched Folder"
        ]
        for key in auditedKeys {
            XCTAssertNotNil(strings[key], "Expected Milestone 26 catalog key '\(key)'")
        }
    }

    // MARK: - 3. Command Palette Turkish Search Synonyms & Localized Catalog

    func testCommandPaletteTurkishSearchSynonymsAndEnglishParity() {
        let trLocale = Locale(identifier: "tr")
        let trItems = CommandPaletteCatalog.buildItems(presets: [], locale: trLocale)
        let enItems = CommandPaletteCatalog.buildItems(presets: [], locale: Locale(identifier: "en"))

        // Turkish queries must match expected actions accurately
        let sikistirResults = CommandPaletteSearchEngine.search(query: "Sıkıştır", in: trItems)
        XCTAssertTrue(sikistirResults.contains(where: { $0.action == .pdfTool(operationID: "compress") || $0.action == .openReduceFileSize }))

        let kirpResults = CommandPaletteSearchEngine.search(query: "Kırp", in: trItems)
        XCTAssertTrue(kirpResults.contains(where: { $0.action == .imageSection(.crop) }))

        let filigranResults = CommandPaletteSearchEngine.search(query: "Filigran", in: trItems)
        XCTAssertTrue(filigranResults.contains(where: { $0.action == .imageSection(.watermark) }))

        let boyutResults = CommandPaletteSearchEngine.search(query: "Boyut", in: trItems)
        XCTAssertTrue(boyutResults.contains(where: { $0.action == .openReduceFileSize || $0.action == .imageSection(.resize) }))

        let gecmisResults = CommandPaletteSearchEngine.search(query: "Geçmiş", in: trItems)
        XCTAssertTrue(gecmisResults.contains(where: { $0.action == .navigationTab(.history) }))

        let kisayollarResults = CommandPaletteSearchEngine.search(query: "Kısayollar", in: trItems)
        XCTAssertTrue(kisayollarResults.contains(where: { $0.action == .openKeyboardShortcuts }))

        // Turkish catalog renders localized Turkish titles when tr.lproj is present
        let trCompress = trItems.first(where: { $0.action == .pdfTool(operationID: "compress") })
        let enCompress = enItems.first(where: { $0.action == .pdfTool(operationID: "compress") })
        XCTAssertEqual(enCompress?.title, "Compress PDF")
        if AppLocalization.bundle(for: trLocale) != .main {
            XCTAssertNotEqual(trCompress?.title, enCompress?.title)
        }

        // English queries continue working against both catalogs
        XCTAssertEqual(CommandPaletteSearchEngine.search(query: "Resize", in: enItems).first?.action, .imageSection(.resize))
        XCTAssertEqual(CommandPaletteSearchEngine.search(query: "Merge PDFs", in: enItems).first?.action, .pdfTool(operationID: "merge"))
        XCTAssertEqual(CommandPaletteSearchEngine.search(query: "ocr", in: trItems).first?.action, .pdfTool(operationID: "ocr"))
    }

    // MARK: - 4. Contextual SmartBar Turkish Localization

    func testContextualSmartBarTurkishLocalizationAndEnglishParity() {
        let trLocale = Locale(identifier: "tr")
        let enLocale = Locale(identifier: "en")

        let enPDFPlan = SmartSuggestionEngine.suggest(for: [.pdf], locale: enLocale)
        let trPDFPlan = SmartSuggestionEngine.suggest(for: [.pdf], locale: trLocale)

        XCTAssertEqual(enPDFPlan.actions.first?.title, "Compress PDF")
        XCTAssertEqual(trPDFPlan.actions.map(\.id), enPDFPlan.actions.map(\.id))

        if AppLocalization.bundle(for: trLocale) != .main {
            XCTAssertNotEqual(trPDFPlan.actions.first?.title, enPDFPlan.actions.first?.title)
            XCTAssertNotEqual(trPDFPlan.actions.first?.helpText, enPDFPlan.actions.first?.helpText)
            XCTAssertNotEqual(
                SmartQueueCategory.image.localizedTitle(locale: trLocale),
                SmartQueueCategory.image.localizedTitle(locale: enLocale)
            )
        }
    }

    // MARK: - 5. 820x580 Bilingual (English & Turkish) Layout Smoke Check

    func testKeyViewsRenderWithoutOverflowAt820x580InEnglishAndTurkish() {
        let appState = makeIsolatedAppState()
        let detailSize = NSSize(
            width: AppTheme.Layout.minWindowWidth - AppTheme.Layout.mainSidebarMin,
            height: AppTheme.Layout.minWindowHeight - 52
        )

        func verifyLayout<V: View>(_ view: V, size: NSSize, label: String) {
            for lang in ["en", "tr"] {
                let host = NSHostingController(
                    rootView: view
                        .environment(\.locale, Locale(identifier: lang))
                        .frame(width: size.width, height: size.height)
                )
                host.view.frame = NSRect(origin: .zero, size: size)
                host.view.layoutSubtreeIfNeeded()
                XCTAssertFalse(host.view.fittingSize.width.isNaN, "[\(lang)] \(label) width NaN")
                XCTAssertFalse(host.view.fittingSize.height.isNaN, "[\(lang)] \(label) height NaN")
                XCTAssertLessThanOrEqual(host.view.fittingSize.width, size.width + 0.5, "[\(lang)] \(label) width overflow")
                XCTAssertLessThanOrEqual(host.view.fittingSize.height, size.height + 0.5, "[\(lang)] \(label) height overflow")
            }
        }

        verifyLayout(
            ContentView().environmentObject(appState),
            size: NSSize(width: AppTheme.Layout.minWindowWidth, height: AppTheme.Layout.minWindowHeight),
            label: "ContentView"
        )
        verifyLayout(ContextualSmartBarView().environmentObject(appState), size: detailSize, label: "ContextualSmartBarView")
        verifyLayout(CommandPaletteView(controller: CommandPaletteController()).environmentObject(appState), size: detailSize, label: "CommandPaletteView")
        verifyLayout(AudioToolboxView().environmentObject(appState), size: detailSize, label: "AudioToolboxView")
        verifyLayout(ImageToolboxView().environmentObject(appState), size: detailSize, label: "ImageToolboxView")
        verifyLayout(PDFToolboxView().environmentObject(appState), size: detailSize, label: "PDFToolboxView")
        verifyLayout(MetadataView(metadataManager: MetadataManager.shared).environmentObject(appState), size: detailSize, label: "MetadataView")
        verifyLayout(PresetManagerView(presetManager: PresetManager.shared).environmentObject(appState), size: detailSize, label: "PresetManagerView")
        verifyLayout(JobsCenterView().environmentObject(appState), size: detailSize, label: "JobsCenterView")
    }
}
