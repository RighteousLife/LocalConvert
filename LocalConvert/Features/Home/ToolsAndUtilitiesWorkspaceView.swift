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
    @ObservedObject var folderAnalyzerController: FolderSpaceAnalyzerSheetController
    @ObservedObject var duplicateFinderController: DuplicateFinderSheetController
    @ObservedObject var textAndArchiveController: TextAndArchiveUtilityController
    @ObservedObject var quickQRController: QuickQRGeneratorController
    @ObservedObject var shortcutsController: KeyboardShortcutsSheetController

    @State private var selectedTool: UtilityWorkspaceTool

    init(
        initialTool: UtilityWorkspaceTool = .folderCleanup,
        folderAnalyzerController: FolderSpaceAnalyzerSheetController = .shared,
        duplicateFinderController: DuplicateFinderSheetController = .shared,
        textAndArchiveController: TextAndArchiveUtilityController = .shared,
        quickQRController: QuickQRGeneratorController = .shared,
        shortcutsController: KeyboardShortcutsSheetController = .shared
    ) {
        _selectedTool = State(initialValue: initialTool)
        self.folderAnalyzerController = folderAnalyzerController
        self.duplicateFinderController = duplicateFinderController
        self.textAndArchiveController = textAndArchiveController
        self.quickQRController = quickQRController
        self.shortcutsController = shortcutsController
    }

    var body: some View {
        VStack(spacing: 0) {
            toolSwitchBar
            Divider()

            Group {
                switch selectedTool {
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
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .appWorkspaceSurface()
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("workspace.toolsAndUtilities")
    }

    private var toolSwitchBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: AppTheme.Spacing.xs) {
                ForEach(UtilityWorkspaceTool.allCases) { tool in
                    let isSelected = (selectedTool == tool)
                    Button {
                        selectedTool = tool
                    } label: {
                        Label(tool.localizedTitle, systemImage: tool.systemImage)
                            .font(AppTheme.Typography.subheadline)
                            .lineLimit(1)
                            .padding(.horizontal, AppTheme.Spacing.sm + 2)
                            .padding(.vertical, 5)
                            .background(
                                isSelected ? AppTheme.Colors.accentTint : Color.clear,
                                in: RoundedRectangle(cornerRadius: AppTheme.Radius.sm, style: .continuous)
                            )
                            .foregroundStyle(isSelected ? AppTheme.Colors.accent : .primary)
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("toolsWorkspace.tab.\(tool.rawValue.lowercased().replacingOccurrences(of: " ", with: "_"))")
                }
            }
            .padding(.horizontal, AppTheme.Spacing.lg)
            .padding(.vertical, AppTheme.Spacing.sm)
        }
        .background(AppTheme.Colors.subtleSurface)
    }
}
