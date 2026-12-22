import XCTest
import AppKit
import CoreGraphics
import ImageIO
import PDFKit
import SwiftUI
import UniformTypeIdentifiers
@testable import LocalConvert

private final class M42UnclampedAuditWindow: NSWindow {
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect {
        frameRect
    }
}

@MainActor
final class Milestone42UIArchitectureLintTests: XCTestCase {
    private var sandbox: TestSandbox!
    private var previousAppState: AppState?

    static let resizeWidths: [CGFloat] = [
        820, 860, 900, 940, 980, 1020, 1080, 1120, 1200,
        1280, 1360, 1440, 1520, 1600, 1920, 2560, 3000
    ]

    static let thresholdCrossings: [CGFloat] = [
        900, 980, 920, 1000, 860, 1020
    ]

    override func setUp() async throws {
        continueAfterFailure = false
        previousAppState = AppState.shared
        sandbox = try TestSandbox(runID: "M42-\(UUID().uuidString)")
        AppStoragePaths.setTestOverrides(
            sandboxRoot: sandbox.rootURL,
            defaultsSuiteName: sandbox.userDefaultsSuiteName
        )
        SettingsNavigationCoordinator.shared.requestedTab = nil
        SettingsNavigationCoordinator.shared.requestedSectionID = nil
        SettingsNavigationCoordinator.shared.diagnosticsExportPromptRequested = false
    }

    override func tearDown() async throws {
        SettingsNavigationCoordinator.shared.requestedTab = nil
        SettingsNavigationCoordinator.shared.requestedSectionID = nil
        SettingsNavigationCoordinator.shared.diagnosticsExportPromptRequested = false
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

    private func pumpRunLoop(iterations: Int = 4, stepSeconds: TimeInterval = 0.01) {
        for _ in 0..<iterations {
            RunLoop.main.run(until: Date().addingTimeInterval(stepSeconds))
        }
    }

    private func repoRootURL() -> URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
    }

    /// Strips Swift comments (`//...`, `/*...*/`) and string literals (`"..."`, `"""..."""`)
    /// so lint checks match only active Swift source tokens.
    private func stripCommentsAndStrings(from source: String) -> String {
        let chars = Array(source)
        var out: [Character] = []
        out.reserveCapacity(chars.count)
        var i = 0
        let n = chars.count
        var blockCommentDepth = 0

        while i < n {
            if blockCommentDepth > 0 {
                if i + 1 < n && chars[i] == "/" && chars[i + 1] == "*" {
                    blockCommentDepth += 1
                    i += 2
                } else if i + 1 < n && chars[i] == "*" && chars[i + 1] == "/" {
                    blockCommentDepth -= 1
                    i += 2
                } else {
                    if chars[i] == "\n" { out.append("\n") }
                    i += 1
                }
                continue
            }

            if i + 1 < n && chars[i] == "/" && chars[i + 1] == "/" {
                while i < n && chars[i] != "\n" { i += 1 }
                continue
            }

            if i + 1 < n && chars[i] == "/" && chars[i + 1] == "*" {
                blockCommentDepth = 1
                i += 2
                continue
            }

            if i + 2 < n && chars[i] == "\"" && chars[i + 1] == "\"" && chars[i + 2] == "\"" {
                i += 3
                while i < n {
                    if chars[i] == "\\" && i + 1 < n {
                        i += 2
                        continue
                    }
                    if i + 2 < n && chars[i] == "\"" && chars[i + 1] == "\"" && chars[i + 2] == "\"" {
                        i += 3
                        break
                    }
                    if chars[i] == "\n" { out.append("\n") }
                    i += 1
                }
                continue
            }

            if chars[i] == "\"" {
                i += 1
                while i < n && chars[i] != "\n" {
                    if chars[i] == "\\" && i + 1 < n {
                        i += 2
                        continue
                    }
                    if chars[i] == "\"" {
                        i += 1
                        break
                    }
                    i += 1
                }
                continue
            }

            out.append(chars[i])
            i += 1
        }
        return String(out)
    }

    // MARK: - 1. Architecture Lint Test

    func testNoRawSegmentedPickersOrUnquantizedResizeHooksOutsideDesignSystem() throws {
        let root = repoRootURL()
        let scanDirs = [
            root.appendingPathComponent("LocalConvert/Features"),
            root.appendingPathComponent("LocalConvert/AudioWorkspace/UI")
        ]

        // Documented allowlists — kept intentionally empty because all segmented controls
        // use AppSegmentedBar and all geometry hooks use discrete Bool/enum breakpoints.
        let segmentedAllowlist: Set<String> = []
        let continuousGeometryAllowlist: Set<String> = []

        var segmentedViolations: [String] = []
        var geometryViolations: [String] = []
        var scannedFileCount = 0

        let fm = FileManager.default
        for dir in scanDirs {
            guard let enumerator = fm.enumerator(
                at: dir,
                includingPropertiesForKeys: [.isRegularFileKey],
                options: [.skipsHiddenFiles]
            ) else {
                XCTFail("Unable to enumerate \(dir.path)")
                return
            }

            for case let fileURL as URL in enumerator where fileURL.pathExtension == "swift" {
                let relPath = fileURL.path.replacingOccurrences(of: root.path + "/", with: "")
                if relPath == "LocalConvert/Features/Shared/DesignSystem.swift" {
                    continue
                }
                scannedFileCount += 1

                let rawSource = try String(contentsOf: fileURL, encoding: .utf8)
                let cleaned = stripCommentsAndStrings(from: rawSource)
                let lines = cleaned.components(separatedBy: .newlines)

                for (idx, line) in lines.enumerated() {
                    let lineNo = idx + 1
                    if !segmentedAllowlist.contains(relPath) && line.contains(".pickerStyle(.segmented)") {
                        segmentedViolations.append("\(relPath):\(lineNo)")
                    }
                    if !continuousGeometryAllowlist.contains(relPath) && line.contains(".onGeometryChange(for: CGFloat.self)") {
                        geometryViolations.append("\(relPath):\(lineNo)")
                    }
                }
            }
        }

        XCTAssertGreaterThan(scannedFileCount, 40, "Expected to scan all UI Swift files across Features and AudioWorkspace/UI")
        XCTAssertTrue(
            segmentedViolations.isEmpty,
            "Found raw .pickerStyle(.segmented) outside DesignSystem.swift (migrate to AppSegmentedBar): \(segmentedViolations)"
        )
        XCTAssertTrue(
            geometryViolations.isEmpty,
            "Found unquantized .onGeometryChange(for: CGFloat.self) layout hooks (quantize to Bool/enum): \(geometryViolations)"
        )
    }

    // MARK: - 1B. Audit Phase 3 Lint Shield (AUD-016 / AUD-022)

    func testNoRawAppStorageInFeaturesViewsWithSelfTests() throws {
        // Self-test: valid @FilteredAppStorage passes, raw @AppStorage fails.
        let validSnippet = """
        struct GoodView: View {
            @FilteredAppStorage("theme") private var theme = "system"
            // @AppStorage("commentedOut") var ignored = false
            let note = "@AppStorage should not be used"
            var body: some View { EmptyView() }
        }
        """
        XCTAssertTrue(UIArchitectureSourceLinter.findRawAppStorageViolations(in: validSnippet, relativePath: "Good.swift").isEmpty)

        let invalidSnippet = """
        struct BadView: View {
            @AppStorage("theme") private var theme = "system"
            var body: some View { EmptyView() }
        }
        """
        XCTAssertEqual(
            UIArchitectureSourceLinter.findRawAppStorageViolations(in: invalidSnippet, relativePath: "Bad.swift"),
            ["Bad.swift:2"]
        )

        let root = repoRootURL()
        let featuresDir = root.appendingPathComponent("LocalConvert/Features")
        var violations: [String] = []
        var scannedCount = 0
        for fileURL in try UIArchitectureSourceLinter.swiftFiles(under: featuresDir) {
            scannedCount += 1
            let relPath = fileURL.path.replacingOccurrences(of: root.path + "/", with: "")
            let source = try String(contentsOf: fileURL, encoding: .utf8)
            violations.append(contentsOf: UIArchitectureSourceLinter.findRawAppStorageViolations(in: source, relativePath: relPath))
        }
        XCTAssertGreaterThan(scannedCount, 40)
        XCTAssertTrue(violations.isEmpty, "Found raw @AppStorage in Features/ (use @FilteredAppStorage): \(violations)")
    }

    func testNoProcessOrBundledFFmpegProviderInstantiationsInFeaturesViewsWithSelfTests() throws {
        // Self-test: comments/strings & service facade pass; single-line & multiline instantiations fail.
        let validSnippet = """
        struct GoodMediaView: View {
            // Do not call Process() or BundledFFmpegProvider(fallbackToSystem: false) here
            let doc = "Use MediaProbe.probeBundledMedia instead of BundledFFmpegProvider()"
            func load(url: URL) async throws {
                _ = try await MediaProbe.probeBundledMedia(url: url)
            }
            var body: some View { EmptyView() }
        }
        """
        XCTAssertTrue(UIArchitectureSourceLinter.findLayerBoundaryViolations(in: validSnippet, relativePath: "Good.swift").isEmpty)

        let invalidSingleLine = """
        func bad() {
            let p = Process()
            let f = BundledFFmpegProvider(fallbackToSystem: false)
        }
        """
        XCTAssertEqual(
            UIArchitectureSourceLinter.findLayerBoundaryViolations(in: invalidSingleLine, relativePath: "Bad1.swift").count,
            2
        )

        let invalidMultiline = """
        func badMulti() {
            let p = Process
                ()
            let f = BundledFFmpegProvider
                (
                    fallbackToSystem: false
                )
        }
        """
        XCTAssertEqual(
            UIArchitectureSourceLinter.findLayerBoundaryViolations(in: invalidMultiline, relativePath: "Bad2.swift").count,
            2
        )

        let root = repoRootURL()
        let featuresDir = root.appendingPathComponent("LocalConvert/Features")
        var violations: [String] = []
        var scannedCount = 0
        for fileURL in try UIArchitectureSourceLinter.swiftFiles(under: featuresDir) {
            scannedCount += 1
            let relPath = fileURL.path.replacingOccurrences(of: root.path + "/", with: "")
            let source = try String(contentsOf: fileURL, encoding: .utf8)
            violations.append(contentsOf: UIArchitectureSourceLinter.findLayerBoundaryViolations(in: source, relativePath: relPath))
        }
        XCTAssertGreaterThan(scannedCount, 40)
        XCTAssertTrue(
            violations.isEmpty,
            "Found direct Process() or BundledFFmpegProvider(...) instantiations in Features/ views (move to Engines/): \(violations)"
        )
    }

    func testAllIconOnlyButtonsInFeaturesHaveExplicitAccessibilityLabelsWithSelfTests() throws {
        // Self-tests covering valid and invalid icon-only button patterns (.help alone MUST FAIL).
        let validSnippet = """
        struct GoodButtons: View {
            var body: some View {
                HStack {
                    Button { } label: { Label("Export", systemImage: "square.and.arrow.up") }
                    Button { } label: { Text("Cancel") }
                    Button("Done") { }
                    Button { } label: { Image(systemName: "trash") }
                        .buttonStyle(.plain)
                        .help("Delete")
                        .accessibilityLabel(String(localized: "Delete"))
                    Button(action: { }) {
                        Image(systemName: "plus")
                    }
                    .accessibilityLabel("Add item")
                }
            }
        }
        """
        XCTAssertTrue(UIArchitectureSourceLinter.findUnlabeledIconOnlyButtons(in: validSnippet, relativePath: "Good.swift").isEmpty)

        let invalidNeither = """
        struct BadNeither: View {
            var body: some View {
                Button { } label: { Image(systemName: "trash") }
                    .buttonStyle(.plain)
            }
        }
        """
        XCTAssertEqual(
            UIArchitectureSourceLinter.findUnlabeledIconOnlyButtons(in: invalidNeither, relativePath: "BadNeither.swift").count,
            1
        )

        let invalidHelpOnly = """
        struct BadHelpOnly: View {
            var body: some View {
                Button { } label: { Image(systemName: "eye") }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .help("Show password")
            }
        }
        """
        XCTAssertEqual(
            UIArchitectureSourceLinter.findUnlabeledIconOnlyButtons(in: invalidHelpOnly, relativePath: "BadHelpOnly.swift").count,
            1,
            ".help(...) alone MUST NOT satisfy .accessibilityLabel(...) for icon-only buttons"
        )

        let invalidMultilineChained = """
        struct BadChain: View {
            var iconName: String { "chevron.up" }
            var body: some View {
                Button(role: .destructive) {
                    remove()
                } label: {
                    Image(systemName: iconName)
                        .font(.caption)
                }
                .buttonStyle(.borderless)
                .disabled(false)
                .accessibilityIdentifier("bad.chain")
            }
        }
        """
        XCTAssertEqual(
            UIArchitectureSourceLinter.findUnlabeledIconOnlyButtons(in: invalidMultilineChained, relativePath: "BadChain.swift").count,
            1
        )

        let root = repoRootURL()
        let featuresDir = root.appendingPathComponent("LocalConvert/Features")
        var violations: [String] = []
        var scannedCount = 0
        for fileURL in try UIArchitectureSourceLinter.swiftFiles(under: featuresDir) {
            scannedCount += 1
            let relPath = fileURL.path.replacingOccurrences(of: root.path + "/", with: "")
            let source = try String(contentsOf: fileURL, encoding: .utf8)
            violations.append(contentsOf: UIArchitectureSourceLinter.findUnlabeledIconOnlyButtons(in: source, relativePath: relPath))
        }
        XCTAssertGreaterThan(scannedCount, 40)
        XCTAssertTrue(
            violations.isEmpty,
            "Found icon-only Button controls missing explicit .accessibilityLabel(...) in Features/: \(violations)"
        )
    }

    // MARK: - 2. Zero-Bounce Live Resize & Perf Regression Test

    func testSettingsLiveResizeZeroHeaderBounceAndSmoothLatency() throws {
        let appState = AppState()
        appState.selectedTab = .settings
        AppState.shared = appState

        let rootView = ContentView()
            .environmentObject(appState)
            .environment(\.locale, Locale(identifier: "en"))

        let window = M42UnclampedAuditWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1280, height: 840),
            styleMask: [.titled, .closable, .resizable, .miniaturizable],
            backing: .buffered,
            defer: false
        )
        window.appearance = NSAppearance(named: .darkAqua)
        let hostingView = NSHostingView(rootView: rootView)
        hostingView.frame = NSRect(x: 0, y: 0, width: 1280, height: 840)
        window.contentView = hostingView
        window.displayIfNeeded()
        pumpRunLoop(iterations: 8, stepSeconds: 0.015)

        // Mount all 5 Settings tabs so lazy-once ZStack holds every tab alive
        for tab in SettingsTabSelection.allCases {
            SettingsNavigationCoordinator.shared.navigate(to: tab)
            pumpRunLoop(iterations: 4, stepSeconds: 0.015)
        }
        SettingsNavigationCoordinator.shared.navigate(to: .general)
        pumpRunLoop(iterations: 6, stepSeconds: 0.015)

        // Warm-up sweep (not counted)
        for w in [CGFloat(1280), 900, 1440, 820] {
            window.setContentSize(NSSize(width: w, height: 840))
            hostingView.frame = NSRect(x: 0, y: 0, width: w, height: 840)
            hostingView.layoutSubtreeIfNeeded()
            window.displayIfNeeded()
            pumpRunLoop(iterations: 2, stepSeconds: 0.005)
        }

        UIResizeInstrumentation.reset()

        var lines: [String] = []
        var headerHeights: [CGFloat] = []
        var durationsMs: [Double] = []

        for outerW in Self.resizeWidths {
            let start = CFAbsoluteTimeGetCurrent()
            window.setContentSize(NSSize(width: outerW, height: 840))
            hostingView.frame = NSRect(x: 0, y: 0, width: outerW, height: 840)
            hostingView.layoutSubtreeIfNeeded()
            window.displayIfNeeded()
            pumpRunLoop(iterations: 3, stepSeconds: 0.004)
            hostingView.layoutSubtreeIfNeeded()
            window.displayIfNeeded()
            let elapsedMs = (CFAbsoluteTimeGetCurrent() - start) * 1000.0

            let bounds = UIResizeInstrumentation.lastSettingsHeaderBounds
            XCTAssertGreaterThan(bounds.height, 40, "Header height must be measured cleanly at outerW=\(outerW)")
            headerHeights.append(bounds.height)
            durationsMs.append(elapsedMs)
            lines.append(
                String(
                    format: "outer=%4.0f ws=%6.1f headerH=%5.1f dur=%.2fms",
                    outerW, bounds.width, bounds.height, elapsedMs
                )
            )
        }

        // Repeated threshold crossings over the old 940<->980 bounce boundary
        for outerW in Self.thresholdCrossings {
            window.setContentSize(NSSize(width: outerW, height: 840))
            hostingView.frame = NSRect(x: 0, y: 0, width: outerW, height: 840)
            hostingView.layoutSubtreeIfNeeded()
            window.displayIfNeeded()
            pumpRunLoop(iterations: 2, stepSeconds: 0.004)
            let bounds = UIResizeInstrumentation.lastSettingsHeaderBounds
            headerHeights.append(bounds.height)
        }

        let sortedDurations = durationsMs.sorted()
        let medianMs = sortedDurations[sortedDurations.count / 2]
        let p95Index = min(sortedDurations.count - 1, Int(Double(sortedDurations.count) * 0.95))
        let p95Ms = sortedDurations[p95Index]
        let maxMs = sortedDurations.last ?? 0
        let minH = headerHeights.min() ?? 0
        let maxH = headerHeights.max() ?? 0
        let deltaH = maxH - minH

        var report = "=== M42 AFTER RESIZE VERIFICATION ===\n"
        report += lines.joined(separator: "\n") + "\n"
        report += String(format: "headerH min=%.2f max=%.2f delta=%.2f\n", minH, maxH, deltaH)
        report += String(format: "duration median=%.2fms p95=%.2fms max=%.2fms\n", medianMs, p95Ms, maxMs)
        report += "popUpMenuRebuildCount=\(UIResizeInstrumentation.popUpMenuRebuildCount)\n"
        report += "popUpUpdateCallCount=\(UIResizeInstrumentation.popUpUpdateCallCount)\n"
        report += "popUpAccessibilitySyncCount=\(UIResizeInstrumentation.popUpAccessibilitySyncCount)\n"
        report += "windowChromeMutationCount=\(UIResizeInstrumentation.windowChromeMutationCount)\n"
        report += "windowChromeUpdateCallCount=\(UIResizeInstrumentation.windowChromeUpdateCallCount)\n"
        print(report)

        if let outputPath = ProcessInfo.processInfo.environment["LOCALCONVERT_M42_AFTER_LOG"],
           !outputPath.isEmpty {
            try report.write(toFile: outputPath, atomically: true, encoding: .utf8)
        }

        XCTAssertLessThanOrEqual(deltaH, 1.0, "Pinned Settings header must have zero 1-row<->2-row bounce across 820-3000pt (got delta=\(deltaH))")
        XCTAssertEqual(UIResizeInstrumentation.popUpMenuRebuildCount, 0, "SettingsPopUpPicker must perform 0 NSMenu rebuilds during unchanged live resize")
        XCTAssertEqual(UIResizeInstrumentation.popUpAccessibilitySyncCount, 0, "SettingsPopUpPicker must perform 0 redundant accessibility syncs during unchanged live resize")
        XCTAssertEqual(UIResizeInstrumentation.windowChromeMutationCount, 0, "OpaqueWindowChromeHost must perform 0 NSWindow chrome mutations during unchanged live resize")

        window.orderOut(nil)
    }

    // MARK: - 3. Canonical Primitive Unit Checks

    func testAppSegmentedBarBindingAndRendering() {
        enum SampleTab: String, CaseIterable, Identifiable {
            case first = "First"
            case second = "Second"
            case third = "Third"
            var id: String { rawValue }
        }

        var selected: SampleTab = .first
        let binding = Binding<SampleTab>(
            get: { selected },
            set: { selected = $0 }
        )

        let view = AppSegmentedBar(
            "Sample",
            selection: binding,
            controlSize: .regular,
            accessibilityLabel: "Sample Selector",
            accessibilityIdentifier: "test.segmentedBar"
        ) {
            ForEach(SampleTab.allCases) { tab in
                Text(tab.rawValue).tag(tab)
            }
        }

        let host = NSHostingView(rootView: view)
        host.frame = NSRect(x: 0, y: 0, width: 320, height: 48)
        host.layoutSubtreeIfNeeded()

        let segmentedControl = findSubview(ofType: NSSegmentedControl.self, in: host)
        XCTAssertNotNil(segmentedControl, "AppSegmentedBar must render a native NSSegmentedControl")
        XCTAssertEqual(segmentedControl?.segmentCount, 3)
        XCTAssertEqual(segmentedControl?.selectedSegment, 0)

        selected = .third
        host.rootView = AppSegmentedBar(
            "Sample",
            selection: binding,
            controlSize: .regular,
            accessibilityLabel: "Sample Selector",
            accessibilityIdentifier: "test.segmentedBar"
        ) {
            ForEach(SampleTab.allCases) { tab in
                Text(tab.rawValue).tag(tab)
            }
        }
        host.layoutSubtreeIfNeeded()
        XCTAssertEqual(segmentedControl?.selectedSegment, 2)
    }

    func testSettingsPopUpPickerSelectivePropertyUpdates() {
        final class HarnessModel: ObservableObject {
            @Published var selection: String = "a"
            @Published var options: [SettingsPopUpOption<String>] = [
                SettingsPopUpOption(value: "a", title: "Alpha"),
                SettingsPopUpOption(value: "b", title: "Beta")
            ]
            @Published var enabled: Bool = true
            @Published var axLabel: String = "Choice"
        }

        struct Harness: View {
            @ObservedObject var model: HarnessModel

            var body: some View {
                SettingsPopUpPicker(
                    selection: $model.selection,
                    options: model.options,
                    isEnabled: model.enabled,
                    accessibilityLabel: model.axLabel,
                    accessibilityIdentifier: "test.popup"
                )
            }
        }

        let model = HarnessModel()
        let window = M42UnclampedAuditWindow(
            contentRect: NSRect(x: 0, y: 0, width: 320, height: 80),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        let host = NSHostingView(rootView: Harness(model: model))
        host.frame = NSRect(x: 0, y: 0, width: 320, height: 80)
        window.contentView = host
        window.displayIfNeeded()
        host.layoutSubtreeIfNeeded()
        pumpRunLoop(iterations: 3, stepSeconds: 0.005)

        guard let popUp = findSubview(ofType: NSPopUpButton.self, in: host) else {
            XCTFail("Expected NSPopUpButton inside SettingsPopUpPicker")
            return
        }
        XCTAssertTrue(popUp.isEnabled)
        XCTAssertEqual(popUp.indexOfSelectedItem, 0)

        // Reset counters after initial mount
        UIResizeInstrumentation.reset()

        // 1. Toggle isEnabled ONLY -> must update button.isEnabled with 0 menu rebuilds & 0 AX syncs
        model.enabled = false
        pumpRunLoop(iterations: 3, stepSeconds: 0.005)
        host.layoutSubtreeIfNeeded()
        XCTAssertFalse(popUp.isEnabled)
        XCTAssertEqual(UIResizeInstrumentation.popUpMenuRebuildCount, 0)
        XCTAssertEqual(UIResizeInstrumentation.popUpEnabledSyncCount, 1)
        XCTAssertEqual(UIResizeInstrumentation.popUpAccessibilitySyncCount, 0)

        // 2. Change selection ONLY -> must update selected index with 0 menu rebuilds
        model.selection = "b"
        pumpRunLoop(iterations: 3, stepSeconds: 0.005)
        host.layoutSubtreeIfNeeded()
        XCTAssertEqual(popUp.indexOfSelectedItem, 1)
        XCTAssertEqual(UIResizeInstrumentation.popUpMenuRebuildCount, 0)

        // 3. Change options -> must rebuild menu exactly once
        model.options = [
            SettingsPopUpOption(value: "a", title: "Alpha"),
            SettingsPopUpOption(value: "b", title: "Beta"),
            SettingsPopUpOption(value: "c", title: "Gamma")
        ]
        model.enabled = true
        model.axLabel = "Updated Choice"
        pumpRunLoop(iterations: 3, stepSeconds: 0.005)
        host.layoutSubtreeIfNeeded()
        XCTAssertEqual(popUp.numberOfItems, 3)
        XCTAssertTrue(popUp.isEnabled)
        XCTAssertEqual(UIResizeInstrumentation.popUpMenuRebuildCount, 1)
        XCTAssertEqual(UIResizeInstrumentation.popUpAccessibilitySyncCount, 1)

        window.orderOut(nil)
    }

    func testOpaqueWindowChromeHostIdempotencyAndDetachReattach() {
        let window = M42UnclampedAuditWindow(
            contentRect: NSRect(x: 0, y: 0, width: 400, height: 300),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        let sentinel = OpaqueWindowChromeHost.OpaqueChromeSentinelView(preferredColorScheme: .dark)
        window.contentView?.addSubview(sentinel)
        XCTAssertEqual(sentinel.applyCount, 1)

        UIResizeInstrumentation.reset()
        // Same window, same scheme -> 0 mutations
        sentinel.applyOpaqueWindowChrome()
        sentinel.applyOpaqueWindowChrome()
        XCTAssertEqual(sentinel.applyCount, 1)
        XCTAssertEqual(UIResizeInstrumentation.windowChromeMutationCount, 0)

        // Changing color scheme -> exactly 1 mutation
        sentinel.preferredColorScheme = .light
        sentinel.applyOpaqueWindowChrome()
        XCTAssertEqual(sentinel.applyCount, 2)
        XCTAssertEqual(UIResizeInstrumentation.windowChromeMutationCount, 1)

        // Detach and reattach safely
        sentinel.removeFromSuperview()
        XCTAssertNil(sentinel.appliedWindowID)
        window.contentView?.addSubview(sentinel)
        XCTAssertEqual(sentinel.applyCount, 3)
        XCTAssertEqual(UIResizeInstrumentation.windowChromeMutationCount, 2)

        sentinel.removeFromSuperview()
        window.orderOut(nil)
    }

    func testWindowLiveResizeObserverLifecycleAndNotifications() {
        let baselineObservers = UIResizeInstrumentation.activeLiveResizeObserverCount
        var observedStates: [Bool] = []

        let ownedWindow = M42UnclampedAuditWindow(
            contentRect: NSRect(x: 0, y: 0, width: 400, height: 300),
            styleMask: [.titled, .resizable],
            backing: .buffered,
            defer: false
        )
        let otherWindow = M42UnclampedAuditWindow(
            contentRect: NSRect(x: 0, y: 0, width: 400, height: 300),
            styleMask: [.titled, .resizable],
            backing: .buffered,
            defer: false
        )

        let sentinel = WindowLiveResizeObserver.LiveResizeSentinelView { isLive in
            observedStates.append(isLive)
        }
        ownedWindow.contentView?.addSubview(sentinel)
        XCTAssertEqual(UIResizeInstrumentation.activeLiveResizeObserverCount, baselineObservers + 1)
        XCTAssertEqual(observedStates.last, false)

        // Notification on UNRELATED window must be ignored
        NotificationCenter.default.post(name: NSWindow.willStartLiveResizeNotification, object: otherWindow)
        pumpRunLoop(iterations: 1, stepSeconds: 0.005)
        XCTAssertEqual(observedStates.last, false)

        // Notification on OWNED window must update state
        NotificationCenter.default.post(name: NSWindow.willStartLiveResizeNotification, object: ownedWindow)
        pumpRunLoop(iterations: 1, stepSeconds: 0.005)
        XCTAssertEqual(observedStates.last, true)

        NotificationCenter.default.post(name: NSWindow.didEndLiveResizeNotification, object: ownedWindow)
        pumpRunLoop(iterations: 1, stepSeconds: 0.005)
        XCTAssertEqual(observedStates.last, false)

        // Detach must clean up observers cleanly
        sentinel.removeFromSuperview()
        XCTAssertEqual(UIResizeInstrumentation.activeLiveResizeObserverCount, baselineObservers)

        ownedWindow.orderOut(nil)
        otherWindow.orderOut(nil)
    }

    func testVideoToolboxEmptyVsLoadedState() throws {
        let appState = AppState()
        appState.selectedTab = .videoToolbox
        appState.videoToolboxStore.primaryVideoURL = nil
        appState.videoToolboxStore.mergeClipURLs = []
        AppState.shared = appState

        let window = M42UnclampedAuditWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1024, height: 700),
            styleMask: [.titled, .resizable],
            backing: .buffered,
            defer: false
        )
        let host = NSHostingView(rootView: VideoToolboxView().environmentObject(appState))
        host.frame = NSRect(x: 0, y: 0, width: 1024, height: 700)
        window.contentView = host
        window.displayIfNeeded()
        host.layoutSubtreeIfNeeded()
        pumpRunLoop(iterations: 4, stepSeconds: 0.01)

        // Empty state must NOT expose file-dependent controls (sliders / encoder popups)
        XCTAssertNil(
            findSubview(ofType: NSSlider.self, in: host),
            "VideoToolboxView empty state must display AppEmptyWorkspaceView without exposing file-dependent sliders"
        )
        XCTAssertNil(
            findSubview(ofType: NSPopUpButton.self, in: host),
            "VideoToolboxView empty state must not expose file-dependent encoder popups"
        )

        // Loading a synthetic video file must transition cleanly into loaded workspace controls
        let fakeVideoURL = sandbox.rootURL.appendingPathComponent("sample.mp4")
        try Data([0x00, 0x00, 0x00, 0x18]).write(to: fakeVideoURL)
        appState.videoToolboxStore.selectedSection = .compress
        appState.videoToolboxStore.setPrimaryVideo(fakeVideoURL)
        window.displayIfNeeded()
        host.layoutSubtreeIfNeeded()
        pumpRunLoop(iterations: 6, stepSeconds: 0.015)
        window.displayIfNeeded()
        host.layoutSubtreeIfNeeded()

        let hasLoadedControl = (findSubview(ofType: NSSlider.self, in: host) != nil)
            || (findSubview(ofType: NSPopUpButton.self, in: host) != nil)
        XCTAssertTrue(
            hasLoadedControl,
            "VideoToolboxView with a loaded video must render interactive compression controls"
        )

        window.orderOut(nil)
    }

    // MARK: - 4. Gated 4-Variant Composite Visual Strips (M42-B)

    func testCapture4VariantWorkspaceHeaderComparisonStripsWhenRequested() async throws {
        guard let stripDirPath = ProcessInfo.processInfo.environment["LOCALCONVERT_M42_STRIP_DIR"],
              !stripDirPath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return
        }

        let stripDir = URL(fileURLWithPath: stripDirPath, isDirectory: true)
        try FileManager.default.createDirectory(at: stripDir, withIntermediateDirectories: true)

        let rawLang = (Locale.current.language.languageCode?.identifier
            ?? Bundle.main.preferredLocalizations.first
            ?? "en").lowercased()
        let langTag = rawLang.hasPrefix("tr") ? "tr" : "en"

        // Create minimal local fixtures inside TestSandbox
        let docs = sandbox.documentsURL
        let pngURL = docs.appendingPathComponent("Strip_Sample_Hero.png")
        let pdfURL = docs.appendingPathComponent("Strip_Quarterly_Report.pdf")
        let docxURL = docs.appendingPathComponent("Strip_Meeting_Notes.docx")
        try makeStripPNG(at: pngURL, width: 320, height: 240)
        try makeStripPDF(at: pdfURL, pageCount: 2)
        try Data("PK\u{03}\u{04}strip-docx".utf8).write(to: docxURL, options: .atomic)

        let variants: [(suffix: String, appearanceMode: AppearanceMode, nsAppearance: NSAppearance.Name, colorScheme: ColorScheme)] = [
            ("dark", .dark, .darkAqua, .dark),
            ("light", .light, .aqua, .light)
        ]

        for variant in variants {
            AppSettings.shared.appearanceMode = variant.appearanceMode

            let appState = makeStripAppState()
            AppState.shared = appState
            seedStripAppState(appState, pngURL: pngURL, pdfURL: pdfURL, docxURL: docxURL)

            let panels: [(label: String, compositeEmptyCenter: Bool, configure: () -> Void)] = [
                ("01. Convert (Loaded)", false, {
                    appState.selectedTab = .convert
                }),
                ("02. Jobs (Populated)", false, {
                    appState.selectedTab = .jobs
                }),
                ("03. PDF Toolbox", false, {
                    appState.selectedTab = .pdfToolbox
                }),
                ("04. Audio Workspace", false, {
                    appState.selectedTab = .audioWorkspace
                }),
                ("05. Image Toolbox", false, {
                    appState.selectedTab = .imageToolbox
                }),
                ("06. Video Toolbox (Empty — Header + Center)", true, {
                    appState.videoToolboxStore.primaryVideoURL = nil
                    appState.videoToolboxStore.mergeClipURLs = []
                    appState.selectedTab = .videoToolbox
                }),
                ("07. Metadata", false, {
                    appState.selectedTab = .metadata
                }),
                ("08. Presets", false, {
                    appState.selectedTab = .presets
                }),
                ("09. History", false, {
                    appState.selectedTab = .history
                }),
                ("10. Settings → General", false, {
                    appState.selectedTab = .settings
                    SettingsNavigationCoordinator.shared.navigate(to: .general)
                }),
                ("11. Settings → Output", false, {
                    appState.selectedTab = .settings
                    SettingsNavigationCoordinator.shared.navigate(to: .output)
                }),
                ("12. Settings → Shortcuts", false, {
                    appState.selectedTab = .settings
                    SettingsNavigationCoordinator.shared.navigate(to: .shortcuts)
                }),
                ("13. Reduce File Size (Empty — Header + Center)", true, {
                    ReduceFileSizeSheetController.shared.initialFileURLs = []
                    appState.droppedFiles = []
                    appState.selectedTab = .reduceFileSize
                }),
                ("14. Tools & Utilities", false, {
                    appState.selectedTab = .utilities
                }),
                ("15. Capture & Media", false, {
                    appState.selectedTab = .captureAndMedia
                }),
                ("16. Changes", false, {
                    appState.selectedTab = .changes
                })
            ]

            let windowSize = CGSize(width: 1280, height: 840)
            let window = M42UnclampedAuditWindow(
                contentRect: NSRect(origin: .zero, size: windowSize),
                styleMask: [.titled, .closable, .resizable, .miniaturizable],
                backing: .buffered,
                defer: false
            )
            window.appearance = NSAppearance(named: variant.nsAppearance)

            let rootView = ContentView(
                undoCoordinator: appState.undoCoordinator
            )
            .environmentObject(appState)
            .environment(\.locale, Locale(identifier: langTag))
            .preferredColorScheme(variant.colorScheme)

            let hostingView = NSHostingView(rootView: rootView)
            hostingView.frame = NSRect(origin: .zero, size: windowSize)
            hostingView.appearance = NSAppearance(named: variant.nsAppearance)
            window.contentView = hostingView
            window.displayIfNeeded()
            pumpRunLoop(iterations: 6, stepSeconds: 0.015)

            var capturedPanels: [(label: String, image: CGImage)] = []
            for panel in panels {
                panel.configure()
                window.title = appState.selectedTab.localizedTitle
                hostingView.needsLayout = true
                hostingView.layoutSubtreeIfNeeded()
                window.displayIfNeeded()
                pumpRunLoop(iterations: 6, stepSeconds: 0.015)
                hostingView.layoutSubtreeIfNeeded()
                window.displayIfNeeded()

                let fullImage = try snapshotView(hostingView, size: windowSize)
                let cropped = try cropPanelImage(
                    from: fullImage,
                    targetWidth: 1248,
                    targetHeight: 360,
                    compositeEmptyCenter: panel.compositeEmptyCenter
                )
                capturedPanels.append((label: panel.label, image: cropped))
            }

            window.orderOut(nil)

            let outURL = stripDir.appendingPathComponent("strip_\(langTag)_\(variant.suffix).png")
            try writeCompositeStrip(
                panels: capturedPanels,
                title: "LocalConvert M42-B Visual Strip — \(langTag.uppercased()) / \(variant.suffix.capitalized) (1280×840)",
                isDark: variant.colorScheme == .dark,
                to: outURL
            )
            XCTAssertTrue(FileManager.default.fileExists(atPath: outURL.path))
        }
    }

    private func makeStripAppState() -> AppState {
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

    private func seedStripAppState(_ appState: AppState, pngURL: URL, pdfURL: URL, docxURL: URL) {
        appState.addFiles(urls: [pngURL, pdfURL, docxURL])

        let batchID = UUID()
        let jobCompleted = ConversionJob(
            inputURLs: [pngURL],
            inputFormat: .png,
            outputFormat: .webp,
            outputDirectory: sandbox.outputsURL,
            batchID: batchID,
            presetName: "WebP 85%"
        )
        let jobFailed = ConversionJob(
            inputURLs: [pdfURL],
            inputFormat: .pdf,
            outputFormat: .docx,
            outputDirectory: sandbox.outputsURL
        )
        let result = ConversionResult(
            outputURL: pngURL,
            outputFormat: .webp,
            fileSize: 12_400,
            duration: 0.42,
            engineName: "ImageEngine"
        )
        appState.conversionManager.activeJobs = [jobCompleted, jobFailed]
        appState.conversionManager.jobStatuses[jobCompleted.id] = .completed(result)
        appState.conversionManager.jobResults[jobCompleted.id] = result
        appState.conversionManager.jobStatuses[jobFailed.id] = .failed(
            ConversionError.engineExecutionFailed("Sample failure", underlyingError: nil)
        )

        appState.historyManager.addEntry(
            ConversionHistoryItem(
                inputFilename: docxURL.lastPathComponent,
                inputFormatName: "DOCX",
                outputFilename: pdfURL.lastPathComponent,
                outputFormatName: "PDF",
                status: .completed,
                inputSizeBytes: 84_000,
                outputSizeBytes: 42_000,
                presetName: "Document PDF",
                outputURLPath: pdfURL.path,
                inputURLPath: docxURL.path,
                duration: 0.85,
                source: .manual
            )
        )
    }

    private func makeStripPNG(at url: URL, width: Int, height: Int) throws {
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            throw NSError(domain: "M42Strip", code: 1)
        }
        ctx.setFillColor(CGColor(red: 0.16, green: 0.45, blue: 0.85, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        guard let image = ctx.makeImage(),
              let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else {
            throw NSError(domain: "M42Strip", code: 2)
        }
        CGImageDestinationAddImage(dest, image, nil)
        guard CGImageDestinationFinalize(dest) else {
            throw NSError(domain: "M42Strip", code: 3)
        }
    }

    private func makeStripPDF(at url: URL, pageCount: Int) throws {
        var box = CGRect(x: 0, y: 0, width: 612, height: 792)
        guard let ctx = CGContext(url as CFURL, mediaBox: &box, nil) else {
            throw NSError(domain: "M42Strip", code: 4)
        }
        for _ in 0..<pageCount {
            ctx.beginPDFPage(nil)
            ctx.setFillColor(CGColor(red: 0.96, green: 0.96, blue: 0.98, alpha: 1))
            ctx.fill(box)
            ctx.endPDFPage()
        }
        ctx.closePDF()
    }

    private func snapshotView(_ view: NSView, size: CGSize) throws -> CGImage {
        let width = Int(size.width.rounded())
        let height = Int(size.height.rounded())
        guard let rep = NSBitmapImageRep(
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
        ) else {
            throw NSError(domain: "M42Strip", code: 5)
        }
        rep.size = size
        view.cacheDisplay(in: NSRect(origin: .zero, size: size), to: rep)
        guard let cgImage = rep.cgImage else {
            throw NSError(domain: "M42Strip", code: 6)
        }
        return cgImage
    }

    private func cropPanelImage(
        from fullImage: CGImage,
        targetWidth: Int,
        targetHeight: Int,
        compositeEmptyCenter: Bool
    ) throws -> CGImage {
        let srcW = fullImage.width
        let srcH = fullImage.height
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: nil,
            width: targetWidth,
            height: targetHeight,
            bitsPerComponent: 8,
            bytesPerRow: targetWidth * 4,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            throw NSError(domain: "M42Strip", code: 7)
        }
        ctx.interpolationQuality = .high

        if compositeEmptyCenter && srcH >= 600 {
            // Left sidebar stays continuous top-aligned; detail area splices top 72pt header + centered 288pt empty state
            let sidebarSrcW = min(200, srcW)
            let detailSrcW = srcW - sidebarSrcW
            let sidebarDrawW = Int((CGFloat(sidebarSrcW) / CGFloat(srcW) * CGFloat(targetWidth)).rounded())
            let detailDrawW = targetWidth - sidebarDrawW

            let cropH = min(srcH, 368)
            if let sideCrop = fullImage.cropping(to: CGRect(x: 0, y: 0, width: sidebarSrcW, height: cropH)) {
                ctx.draw(sideCrop, in: CGRect(x: 0, y: 0, width: sidebarDrawW, height: targetHeight))
            }

            let headerSrcH = 72
            let centerSrcH = min(288, srcH - headerSrcH)
            let centerSrcY = max(headerSrcH, (srcH - centerSrcH) / 2)
            let drawHeaderH = Int((CGFloat(headerSrcH) / CGFloat(headerSrcH + centerSrcH) * CGFloat(targetHeight)).rounded())
            let drawCenterH = targetHeight - drawHeaderH

            if let headerCrop = fullImage.cropping(to: CGRect(x: sidebarSrcW, y: 0, width: detailSrcW, height: headerSrcH)) {
                ctx.draw(headerCrop, in: CGRect(x: sidebarDrawW, y: drawCenterH, width: detailDrawW, height: drawHeaderH))
            }
            if let centerCrop = fullImage.cropping(to: CGRect(x: sidebarSrcW, y: centerSrcY, width: detailSrcW, height: centerSrcH)) {
                ctx.draw(centerCrop, in: CGRect(x: sidebarDrawW, y: 0, width: detailDrawW, height: drawCenterH))
            }
        } else {
            let cropH = min(srcH, 368)
            if let topCrop = fullImage.cropping(to: CGRect(x: 0, y: 0, width: srcW, height: cropH)) {
                ctx.draw(topCrop, in: CGRect(x: 0, y: 0, width: targetWidth, height: targetHeight))
            }
        }

        guard let result = ctx.makeImage() else {
            throw NSError(domain: "M42Strip", code: 8)
        }
        return result
    }

    private func writeCompositeStrip(
        panels: [(label: String, image: CGImage)],
        title: String,
        isDark: Bool,
        to url: URL
    ) throws {
        let cols = 2
        let rows = (panels.count + cols - 1) / cols
        let pad = 16
        let labelH = 26
        let bannerH = 44
        let panelW = panels.first?.image.width ?? 1248
        let panelH = panels.first?.image.height ?? 360
        let cellH = labelH + panelH
        let totalW = pad + cols * (panelW + pad)
        let totalH = bannerH + pad + rows * (cellH + pad)

        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: totalW,
            pixelsHigh: totalH,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ) else {
            throw NSError(domain: "M42Strip", code: 9)
        }
        rep.size = NSSize(width: totalW, height: totalH)

        NSGraphicsContext.saveGraphicsState()
        guard let nsCtx = NSGraphicsContext(bitmapImageRep: rep) else {
            NSGraphicsContext.restoreGraphicsState()
            throw NSError(domain: "M42Strip", code: 10)
        }
        NSGraphicsContext.current = nsCtx
        let cg = nsCtx.cgContext

        let bg = isDark ? NSColor(calibratedRed: 0.09, green: 0.10, blue: 0.12, alpha: 1) : NSColor(calibratedRed: 0.88, green: 0.90, blue: 0.93, alpha: 1)
        let labelBg = isDark ? NSColor(calibratedRed: 0.15, green: 0.17, blue: 0.20, alpha: 1) : NSColor(calibratedRed: 0.95, green: 0.96, blue: 0.98, alpha: 1)
        let textCol = isDark ? NSColor.white : NSColor.black
        let borderCol = isDark ? NSColor(calibratedWhite: 0.30, alpha: 1) : NSColor(calibratedWhite: 0.72, alpha: 1)

        bg.setFill()
        NSBezierPath.fill(NSRect(x: 0, y: 0, width: totalW, height: totalH))

        let bannerAttrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 16, weight: .semibold),
            .foregroundColor: textCol
        ]
        (title as NSString).draw(at: NSPoint(x: pad, y: totalH - bannerH + 12), withAttributes: bannerAttrs)

        let labelAttrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 13, weight: .semibold),
            .foregroundColor: textCol
        ]

        for (index, panel) in panels.enumerated() {
            let col = index % cols
            let row = index / cols
            let x = pad + col * (panelW + pad)
            let topY = totalH - bannerH - pad - row * (cellH + pad)
            let panelRect = NSRect(x: x, y: topY - cellH, width: panelW, height: panelH)
            let labelRect = NSRect(x: x, y: topY - labelH, width: panelW, height: labelH)
            let fullCellRect = NSRect(x: x, y: topY - cellH, width: panelW, height: cellH)

            labelBg.setFill()
            NSBezierPath.fill(labelRect)
            (panel.label as NSString).draw(at: NSPoint(x: x + 10, y: topY - labelH + 5), withAttributes: labelAttrs)

            cg.draw(panel.image, in: panelRect)

            borderCol.setStroke()
            let border = NSBezierPath(rect: fullCellRect)
            border.lineWidth = 1
            border.stroke()
        }

        NSGraphicsContext.restoreGraphicsState()

        guard let pngData = rep.representation(using: .png, properties: [:]) else {
            throw NSError(domain: "M42Strip", code: 11)
        }
        try pngData.write(to: url, options: .atomic)
    }

    // MARK: - Helpers

    private func findSubview<T: NSView>(ofType type: T.Type, in root: NSView) -> T? {
        if let match = root as? T {
            return match
        }
        for subview in root.subviews {
            if let found = findSubview(ofType: type, in: subview) {
                return found
            }
        }
        return nil
    }
}

// MARK: - Shared Reusable Swift Source Linter (AUD-016 / AUD-022)

enum UIArchitectureSourceLinter {

    static func swiftFiles(under directory: URL) throws -> [URL] {
        guard let enumerator = FileManager.default.enumerator(
            at: directory,
            includingPropertiesForKeys: [.isRegularFileKey],
            options: [.skipsHiddenFiles]
        ) else {
            return []
        }
        var results: [URL] = []
        for case let fileURL as URL in enumerator where fileURL.pathExtension == "swift" {
            results.append(fileURL)
        }
        return results.sorted { $0.path < $1.path }
    }

    /// Strips Swift line/block comments and string literals (including multiline `"""..."""` and extended `#"..."#`)
    /// while preserving line breaks so reported line numbers match original source exactly.
    static func stripCommentsAndStrings(from source: String) -> String {
        strip(source: source, stripStrings: true)
    }

    /// Strips Swift comments while keeping string literals intact (useful when inspecting button labels).
    static func stripCommentsOnly(from source: String) -> String {
        strip(source: source, stripStrings: false)
    }

    private static func strip(source: String, stripStrings: Bool) -> String {
        let chars = Array(source)
        var out: [Character] = []
        out.reserveCapacity(chars.count)
        var i = 0
        let n = chars.count
        var blockCommentDepth = 0

        while i < n {
            if blockCommentDepth > 0 {
                if i + 1 < n && chars[i] == "/" && chars[i + 1] == "*" {
                    blockCommentDepth += 1
                    i += 2
                } else if i + 1 < n && chars[i] == "*" && chars[i + 1] == "/" {
                    blockCommentDepth -= 1
                    i += 2
                } else {
                    if chars[i] == "\n" { out.append("\n") }
                    i += 1
                }
                continue
            }

            if i + 1 < n && chars[i] == "/" && chars[i + 1] == "/" {
                while i < n && chars[i] != "\n" { i += 1 }
                continue
            }

            if i + 1 < n && chars[i] == "/" && chars[i + 1] == "*" {
                blockCommentDepth = 1
                i += 2
                continue
            }

            if stripStrings {
                // Extended raw string #"..."#
                if i + 1 < n && chars[i] == "#" && chars[i + 1] == "\"" {
                    i += 2
                    while i < n {
                        if i + 1 < n && chars[i] == "\"" && chars[i + 1] == "#" {
                            i += 2
                            break
                        }
                        if chars[i] == "\n" { out.append("\n") }
                        i += 1
                    }
                    continue
                }
                // Multiline string """..."""
                if i + 2 < n && chars[i] == "\"" && chars[i + 1] == "\"" && chars[i + 2] == "\"" {
                    i += 3
                    while i < n {
                        if chars[i] == "\\" && i + 1 < n {
                            i += 2
                            continue
                        }
                        if i + 2 < n && chars[i] == "\"" && chars[i + 1] == "\"" && chars[i + 2] == "\"" {
                            i += 3
                            break
                        }
                        if chars[i] == "\n" { out.append("\n") }
                        i += 1
                    }
                    continue
                }
                // Single-line string "..."
                if chars[i] == "\"" {
                    i += 1
                    while i < n && chars[i] != "\n" {
                        if chars[i] == "\\" && i + 1 < n {
                            i += 2
                            continue
                        }
                        if chars[i] == "\"" {
                            i += 1
                            break
                        }
                        i += 1
                    }
                    continue
                }
            }

            out.append(chars[i])
            i += 1
        }
        return String(out)
    }

    static func findRawAppStorageViolations(in source: String, relativePath: String) -> [String] {
        let cleaned = stripCommentsAndStrings(from: source)
        guard let rx = try? NSRegularExpression(pattern: #"@AppStorage\b"#) else { return [] }
        return lineNumbers(matching: rx, in: cleaned).map { "\(relativePath):\($0)" }
    }

    static func findLayerBoundaryViolations(in source: String, relativePath: String) -> [String] {
        let cleaned = stripCommentsAndStrings(from: source)
        var violations: [String] = []
        let patterns: [(String, String)] = [
            (#"\bProcess\s*\("#, "Process()"),
            (#"\bBundledFFmpegProvider\s*\("#, "BundledFFmpegProvider(...)"),
            (#"\bWKWebView\s*\("#, "WKWebView(...)")
        ]
        for (pattern, label) in patterns {
            if let rx = try? NSRegularExpression(pattern: pattern, options: [.dotMatchesLineSeparators]) {
                for line in lineNumbers(matching: rx, in: cleaned) {
                    violations.append("\(relativePath):\(line) [\(label)]")
                }
            }
        }
        return violations
    }

    static func findUnlabeledIconOnlyButtons(in source: String, relativePath: String) -> [String] {
        let noComments = stripCommentsOnly(from: source)
        let chars = Array(noComments)
        let n = chars.count
        var violations: [String] = []

        guard let buttonRegex = try? NSRegularExpression(pattern: #"\bButton\b"#),
              let visibleLabelRegex = try? NSRegularExpression(pattern: #"\b(?:Text|Label|AppStatusBadge|CommandPaletteRow)\s*[\(\{]|\btitleText\b"#),
              let iconExprRegex = try? NSRegularExpression(pattern: #"\bImage\s*\(|systemImage|icon"#),
              let a11yLabelRegex = try? NSRegularExpression(pattern: #"\.accessibilityLabel\s*\(\s*(?!"\s*"\s*\))"#) else {
            return []
        }

        let nsText = noComments as NSString
        let matches = buttonRegex.matches(in: noComments, range: NSRange(location: 0, length: nsText.length))

        for match in matches {
            let startUTF16 = match.range.location
            guard let swiftStart = Range(match.range, in: noComments)?.lowerBound else { continue }
            let startIndex = noComments.distance(from: noComments.startIndex, to: swiftStart)
            var j = startIndex + 6 // past "Button"

            // Skip whitespace
            while j < n && chars[j].isWhitespace { j += 1 }
            if j >= n { continue }

            // Track whether Button(...) uses action: parameter (so trailing closure IS the label)
            var isActionParameterForm = false
            var hasVisibleTitleArg = false

            if chars[j] == "(" {
                guard let closeParen = findMatching(open: "(", close: ")", in: chars, from: j) else { continue }
                let argsText = String(chars[(j + 1)..<closeParen]).trimmingCharacters(in: .whitespacesAndNewlines)
                if argsText.contains("action:") {
                    isActionParameterForm = true
                } else if !argsText.isEmpty && !argsText.hasPrefix("role:") {
                    hasVisibleTitleArg = true
                }
                j = closeParen + 1
                while j < n && chars[j].isWhitespace { j += 1 }
            }

            if hasVisibleTitleArg { continue }
            guard j < n && chars[j] == "{" else { continue }

            let labelStart: Int
            let labelEnd: Int
            var afterButton: Int

            if isActionParameterForm {
                // Button(action: ...) { <label> }
                guard let closeBrace = findMatching(open: "{", close: "}", in: chars, from: j) else { continue }
                labelStart = j + 1
                labelEnd = closeBrace
                afterButton = closeBrace + 1
            } else {
                // Button { <action> } label: { <label> }
                guard let closeAction = findMatching(open: "{", close: "}", in: chars, from: j) else { continue }
                var k = closeAction + 1
                while k < n && chars[k].isWhitespace { k += 1 }
                guard k + 5 <= n && String(chars[k..<(k + 5)]) == "label" else { continue }
                k += 5
                while k < n && chars[k].isWhitespace { k += 1 }
                guard k < n && chars[k] == ":" else { continue }
                k += 1
                while k < n && chars[k].isWhitespace { k += 1 }
                guard k < n && chars[k] == "{" else { continue }
                guard let closeLabel = findMatching(open: "{", close: "}", in: chars, from: k) else { continue }
                labelStart = k + 1
                labelEnd = closeLabel
                afterButton = closeLabel + 1
            }

            let labelBody = String(chars[labelStart..<labelEnd])
            let labelNS = labelBody as NSString
            let labelRange = NSRange(location: 0, length: labelNS.length)

            if visibleLabelRegex.firstMatch(in: labelBody, range: labelRange) != nil {
                continue
            }
            if iconExprRegex.firstMatch(in: labelBody, range: labelRange) == nil {
                continue
            }

            // Collect entire chained modifier sequence following the button closing brace.
            var cur = afterButton
            var modEnd = afterButton
            while cur < n {
                var ws = cur
                while ws < n && chars[ws].isWhitespace { ws += 1 }
                guard ws < n && chars[ws] == "." else { break }
                cur = ws + 1
                while cur < n && (chars[cur].isLetter || chars[cur].isNumber || chars[cur] == "_") {
                    cur += 1
                }
                while cur < n {
                    var sp = cur
                    while sp < n && (chars[sp] == " " || chars[sp] == "\t") { sp += 1 }
                    if sp < n && chars[sp] == "(" {
                        guard let closeP = findMatching(open: "(", close: ")", in: chars, from: sp) else {
                            cur = n
                            break
                        }
                        cur = closeP + 1
                    } else if sp < n && chars[sp] == "{" {
                        guard let closeB = findMatching(open: "{", close: "}", in: chars, from: sp) else {
                            cur = n
                            break
                        }
                        cur = closeB + 1
                    } else {
                        break
                    }
                }
                modEnd = cur
            }

            let modifiers = String(chars[afterButton..<modEnd])
            let modNS = modifiers as NSString
            let hasA11yLabel = a11yLabelRegex.firstMatch(
                in: modifiers,
                range: NSRange(location: 0, length: modNS.length)
            ) != nil
            if !hasA11yLabel {
                let lineNo = lineNumber(atUTF16Offset: startUTF16, in: noComments)
                violations.append("\(relativePath):\(lineNo)")
            }
        }
        return violations
    }

    private static func findMatching(open: Character, close: Character, in chars: [Character], from start: Int) -> Int? {
        var depth = 0
        var i = start
        let n = chars.count
        var inString = false
        while i < n {
            let c = chars[i]
            if inString {
                if c == "\\" && i + 1 < n {
                    i += 2
                    continue
                }
                if c == "\"" {
                    inString = false
                }
                i += 1
                continue
            }
            if c == "\"" {
                inString = true
                i += 1
                continue
            }
            if c == open {
                depth += 1
            } else if c == close {
                depth -= 1
                if depth == 0 {
                    return i
                }
            }
            i += 1
        }
        return nil
    }

    private static func lineNumbers(matching regex: NSRegularExpression, in text: String) -> [Int] {
        let ns = text as NSString
        return regex.matches(in: text, range: NSRange(location: 0, length: ns.length)).map {
            lineNumber(atUTF16Offset: $0.range.location, in: text)
        }
    }

    private static func lineNumber(atUTF16Offset offset: Int, in text: String) -> Int {
        let prefix = (text as NSString).substring(to: min(offset, (text as NSString).length))
        return prefix.reduce(into: 1) { count, ch in
            if ch == "\n" { count += 1 }
        }
    }
}
