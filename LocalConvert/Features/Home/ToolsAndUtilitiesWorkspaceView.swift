import SwiftUI

enum UtilityWorkspaceTool: String, CaseIterable, Identifiable, Sendable {
    case folderCleanup = "Folder Cleanup"
    case duplicates = "Duplicates"
    case archiveAndText = "Archive & Text"
    case qrCode = "QR Code"
    case shortcuts = "Shortcuts"

    var id: String { rawValue }

    var localizedTitle: String {
        switch self {
        case .folderCleanup: return String(localized: "Folder Cleanup")
        case .duplicates: return String(localized: "Duplicates")
        case .archiveAndText: return String(localized: "Archive & Text")
        case .qrCode: return String(localized: "QR Code")
        case .shortcuts: return String(localized: "Shortcuts")
        }
    }

    var systemImage: String {
        switch self {
        case .folderCleanup: return "chart.pie.fill"
        case .duplicates: return "doc.on.doc.fill"
        case .archiveAndText: return "archivebox.fill"
        case .qrCode: return "qrcode"
        case .shortcuts: return "keyboard"
        }
    }
}

/// Main-pane container for Tools & Utilities selected from the left sidebar.
struct ToolsAndUtilitiesWorkspaceView: View {
    @EnvironmentObject private var appState: AppState
    @ObservedObject var folderAnalyzerController: FolderSpaceAnalyzerSheetController
    @ObservedObject var duplicateFinderController: DuplicateFinderSheetController
    @ObservedObject var textAndArchiveController: TextAndArchiveUtilityController
    @ObservedObject var quickQRController: QuickQRGeneratorController
    @ObservedObject var shortcutsController: KeyboardShortcutsSheetController

    private let initialToolOverride: UtilityWorkspaceTool?

    init(
        initialTool: UtilityWorkspaceTool? = nil,
        folderAnalyzerController: FolderSpaceAnalyzerSheetController = .shared,
        duplicateFinderController: DuplicateFinderSheetController = .shared,
        textAndArchiveController: TextAndArchiveUtilityController = .shared,
        quickQRController: QuickQRGeneratorController = .shared,
        shortcutsController: KeyboardShortcutsSheetController = .shared
    ) {
        self.initialToolOverride = initialTool
        if let initialTool {
            AppState.shared?.selectedUtilityTool = initialTool
        }
        self.folderAnalyzerController = folderAnalyzerController
        self.duplicateFinderController = duplicateFinderController
        self.textAndArchiveController = textAndArchiveController
        self.quickQRController = quickQRController
        self.shortcutsController = shortcutsController
    }

    private var activeTool: UtilityWorkspaceTool {
        initialToolOverride ?? appState.selectedUtilityTool
    }

    private var selectedToolBinding: Binding<UtilityWorkspaceTool> {
        Binding(
            get: { appState.selectedUtilityTool },
            set: { appState.selectedUtilityTool = $0 }
        )
    }

    var body: some View {
        VStack(spacing: 0) {
            toolSwitchBar
            Divider()

            Group {
                switch activeTool {
                case .folderCleanup:
                    FolderSpaceAnalyzerSheetView(
                        controller: folderAnalyzerController,
                        isEmbeddedInWorkspace: true
                    )
                case .duplicates:
                    DuplicateFinderSheetView(
                        controller: duplicateFinderController,
                        isEmbeddedInWorkspace: true
                    )
                case .archiveAndText:
                    TextAndArchiveUtilitySheetView(
                        controller: textAndArchiveController,
                        isEmbeddedInWorkspace: true
                    )
                case .qrCode:
                    QuickQRGeneratorSheetView(
                        controller: quickQRController,
                        isEmbeddedInWorkspace: true
                    )
                case .shortcuts:
                    KeyboardShortcutsSheetView(
                        controller: shortcutsController,
                        isEmbeddedInWorkspace: true
                    )
                }
            }
            .frame(minWidth: 0, maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(minWidth: 0, maxWidth: .infinity, maxHeight: .infinity)
        .onAppear {
            if let initialToolOverride, appState.selectedUtilityTool != initialToolOverride {
                appState.selectedUtilityTool = initialToolOverride
            }
        }
        .appWorkspaceSurface()
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("workspace.toolsAndUtilities")
    }

    private var toolSwitchBar: some View {
        Picker(String(localized: "Utilities"), selection: initialToolOverride == nil ? selectedToolBinding : .constant(activeTool)) {
            ForEach(UtilityWorkspaceTool.allCases) { tool in
                Text(tool.localizedTitle)
                    .lineLimit(1)
                    .tag(tool)
            }
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .controlSize(.regular)
        .accessibilityIdentifier("toolsWorkspace.picker")
        .frame(minWidth: 0, maxWidth: .infinity)
        .padding(.horizontal, AppTheme.Spacing.lg)
        .padding(.vertical, AppTheme.Spacing.sm)
    }
}
