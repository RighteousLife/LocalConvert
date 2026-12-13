import SwiftUI
import AppKit

private extension Color {
    static func adaptiveOpaque(dark: UInt32, light: UInt32) -> Color {
        Color(nsColor: NSColor.adaptiveOpaque(dark: dark, light: light))
    }
}

private extension NSColor {
    static func adaptiveOpaque(dark: UInt32, light: UInt32) -> NSColor {
        NSColor(name: nil) { appearance in
            let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            let hex = isDark ? dark : light
            let r = CGFloat((hex >> 16) & 0xFF) / 255.0
            let g = CGFloat((hex >> 8) & 0xFF) / 255.0
            let b = CGFloat(hex & 0xFF) / 255.0
            return NSColor(srgbRed: r, green: g, blue: b, alpha: 1.0)
        }
    }
}

// MARK: - Design System Tokens

enum AppTheme {
    enum Colors {
        // Core opaque architecture surfaces
        static let mainSidebarBackground = Color.adaptiveOpaque(dark: 0x292B2E, light: 0xEAEDF0)
        static let secondarySidebarBackground = Color.adaptiveOpaque(dark: 0x303337, light: 0xF2F4F7)
        static let workspaceBackground = Color.adaptiveOpaque(dark: 0x202225, light: 0xF7F8FA)
        static let surfaceBackground = workspaceBackground
        static let subtleSurface = Color.adaptiveOpaque(dark: 0x25282C, light: 0xEFF1F5)
        static let cardBackground = Color.adaptiveOpaque(dark: 0x282B2F, light: 0xFFFFFF)
        static let elevatedSurface = Color.adaptiveOpaque(dark: 0x1D1F22, light: 0xF3F5F8)

        // Opaque low-contrast neutral borders & separators
        static let cardBorder = Color.adaptiveOpaque(dark: 0x383B40, light: 0xD5DAE1)
        static let divider = Color.adaptiveOpaque(dark: 0x33363B, light: 0xDFE3E9)

        static let accent = Color.accentColor
        static let accentTint = Color.accentColor.opacity(0.14)
        static let success = Color.adaptiveOpaque(dark: 0x32D74B, light: 0x157F35)
        static let successTint = Color.green.opacity(0.14)
        static let warning = Color.adaptiveOpaque(dark: 0xFF9F0A, light: 0xA84B00)
        static let warningTint = Color.orange.opacity(0.14)
        static let error = Color.adaptiveOpaque(dark: 0xFF453A, light: 0xC62828)
        static let errorTint = Color.red.opacity(0.14)
        static let info = Color.adaptiveOpaque(dark: 0x0A84FF, light: 0x005EC4)
        static let infoTint = Color.blue.opacity(0.12)
        static let neutralTint = Color.adaptiveOpaque(dark: 0x32353A, light: 0xE6E9EE)

        static var workspaceNSColor: NSColor {
            NSColor.adaptiveOpaque(dark: 0x202225, light: 0xF7F8FA)
        }
    }

    enum Typography {
        static let pageTitle: Font = .system(size: 20, weight: .semibold)
        static let sectionHeader: Font = .system(size: 13, weight: .semibold)
        static let settingsSectionHeader: Font = sectionHeader
        static let sectionTitle: Font = sectionHeader
        static let rowTitle: Font = .system(size: 13, weight: .regular)
        static let rowTitleMedium: Font = .system(size: 13, weight: .medium)
        static let cardTitle: Font = .system(size: 13, weight: .medium)
        static let body: Font = rowTitle
        static let subheadline: Font = rowTitle
        static let rowSubtitle: Font = .system(size: 11, weight: .regular)
        static let helperCaption: Font = rowSubtitle
        static let caption: Font = rowSubtitle
        static let monoCaption: Font = .system(size: 11, weight: .regular).monospacedDigit()
        static let badgeLabel: Font = .system(size: 11, weight: .medium).monospacedDigit()
        static let badge: Font = badgeLabel
        static let sidebarHeader: Font = .system(size: 11, weight: .semibold)
        static let emptyWorkspaceTitle: Font = .system(size: 15, weight: .semibold)
        static let emptyTitle: Font = .system(size: 17, weight: .semibold)
        static let emptySubtitle: Font = rowTitle
    }

    enum Spacing {
        static let xxs: CGFloat = 2
        static let xs: CGFloat = 4
        static let sm: CGFloat = 8
        static let md: CGFloat = 12
        static let lg: CGFloat = 16
        static let xl: CGFloat = 20
        static let xxl: CGFloat = 24

        // Canonical macOS Settings & Studio Rhythm
        static let headerBarVerticalPadding: CGFloat = 12
        static let scrollContentTopPadding: CGFloat = 20
        static let sectionSpacing: CGFloat = 22
        static let sectionHeaderToCardSpacing: CGFloat = 8
        static let cardInnerPadding: CGFloat = 14
    }

    enum Radius {
        static let xs: CGFloat = 4
        static let sm: CGFloat = 6
        static let md: CGFloat = 8
        static let lg: CGFloat = 10
        static let xl: CGFloat = 12
        static let cardCornerRadius: CGFloat = 10
    }

    enum Layout {
        static let mainSidebarMin: CGFloat = 176
        static let mainSidebarIdeal: CGFloat = 192
        static let mainSidebarMax: CGFloat = 225

        static let toolboxSidebarMin: CGFloat = 208
        static let toolboxSidebarIdeal: CGFloat = 215
        static let toolboxSidebarMax: CGFloat = 235

        static let minWindowWidth: CGFloat = 820
        static let minWindowHeight: CGFloat = 580
        static let defaultWindowWidth: CGFloat = 1080
        static let defaultWindowHeight: CGFloat = 740

        static let contentColumnMaxWidth: CGFloat = 740
        static let settingsPickerWidth: CGFloat = 236
        static let readableWorkspaceMaxWidth: CGFloat = 1040
        static let readableDetailMaxWidth: CGFloat = 960
        static let cardRowMinHeight: CGFloat = 34
        static let workspaceHeaderHeight: CGFloat = 48
        static let studioSidebarRowHeight: CGFloat = 30
        static let studioSidebarIconWidth: CGFloat = 18

        static let emptyIconSize: CGFloat = 44
        static let actionBarHorizontalPadding: CGFloat = 14
        static let actionBarVerticalPadding: CGFloat = 10
    }
}

// MARK: - Bundle-Aware Localization Helper

enum AppLocalization {
    static func bundle(for locale: Locale = .current) -> Bundle {
        let candidates: [String] = [
            locale.identifier,
            locale.language.languageCode?.identifier ?? ""
        ].filter { !$0.isEmpty }
        for code in candidates {
            if let path = Bundle.main.path(forResource: code, ofType: "lproj"),
               let bundle = Bundle(path: path) {
                return bundle
            }
        }
        return .main
    }

    static func string(_ key: String, locale: Locale = .current) -> String {
        let resolvedBundle = bundle(for: locale)
        return String(localized: String.LocalizationValue(key), bundle: resolvedBundle, locale: locale)
    }
}

// MARK: - Reusable Design System Components

struct AppCard<Content: View>: View {
    private let titleText: Text?
    private let icon: String?
    private let padding: CGFloat
    @ViewBuilder private let content: Content

    init(
        title: LocalizedStringKey? = nil,
        icon: String? = nil,
        padding: CGFloat = AppTheme.Spacing.cardInnerPadding,
        @ViewBuilder content: () -> Content
    ) {
        self.titleText = title.map { Text($0) }
        self.icon = icon
        self.padding = padding
        self.content = content()
    }

    @_disfavoredOverload
    init<S: StringProtocol>(
        title: S,
        icon: String? = nil,
        padding: CGFloat = AppTheme.Spacing.cardInnerPadding,
        @ViewBuilder content: () -> Content
    ) {
        self.titleText = Text(verbatim: String(title))
        self.icon = icon
        self.padding = padding
        self.content = content()
    }

    init(
        verbatimTitle: String?,
        icon: String? = nil,
        padding: CGFloat = AppTheme.Spacing.cardInnerPadding,
        @ViewBuilder content: () -> Content
    ) {
        self.titleText = verbatimTitle.map { Text(verbatim: $0) }
        self.icon = icon
        self.padding = padding
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.sm) {
            if let titleText {
                HStack(spacing: AppTheme.Spacing.xs + 2) {
                    if let icon {
                        Image(systemName: icon)
                            .font(AppTheme.Typography.sectionHeader)
                            .foregroundStyle(AppTheme.Colors.accent)
                    }
                    titleText
                        .font(AppTheme.Typography.sectionHeader)
                        .foregroundStyle(.primary)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                }
                Divider()
                    .overlay(AppTheme.Colors.divider)
            }

            content
        }
        .padding(padding)
        .background(AppTheme.Colors.cardBackground)
        .clipShape(RoundedRectangle(cornerRadius: AppTheme.Radius.cardCornerRadius))
        .overlay(
            RoundedRectangle(cornerRadius: AppTheme.Radius.cardCornerRadius)
                .strokeBorder(AppTheme.Colors.cardBorder, lineWidth: 1)
        )
    }
}

struct AppSectionHeader: View {
    private let titleText: Text

    init(_ title: LocalizedStringKey) {
        self.titleText = Text(title)
    }

    @_disfavoredOverload
    init<S: StringProtocol>(_ title: S) {
        self.titleText = Text(verbatim: String(title))
    }

    var body: some View {
        titleText
            .font(AppTheme.Typography.sectionHeader)
            .foregroundStyle(.primary)
            .lineLimit(1)
            .truncationMode(.tail)
            .padding(.leading, AppTheme.Spacing.xs)
    }
}

struct SettingsSectionContainer<Content: View>: View {
    private let titleText: Text?
    private let sectionID: String?
    private let isHighlighted: Bool
    @ViewBuilder private let content: Content

    init(
        title: LocalizedStringKey? = nil,
        sectionID: String? = nil,
        isHighlighted: Bool = false,
        @ViewBuilder content: () -> Content
    ) {
        self.titleText = title.map { Text($0) }
        self.sectionID = sectionID
        self.isHighlighted = isHighlighted
        self.content = content()
    }

    @_disfavoredOverload
    init<S: StringProtocol>(
        title: S,
        sectionID: String? = nil,
        isHighlighted: Bool = false,
        @ViewBuilder content: () -> Content
    ) {
        self.titleText = Text(verbatim: String(title))
        self.sectionID = sectionID
        self.isHighlighted = isHighlighted
        self.content = content()
    }

    init(
        verbatimTitle: String?,
        sectionID: String? = nil,
        isHighlighted: Bool = false,
        @ViewBuilder content: () -> Content
    ) {
        self.titleText = verbatimTitle.map { Text(verbatim: $0) }
        self.sectionID = sectionID
        self.isHighlighted = isHighlighted
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.sectionHeaderToCardSpacing) {
            if let titleText {
                titleText
                    .font(AppTheme.Typography.settingsSectionHeader)
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .padding(.leading, AppTheme.Spacing.xs)
            }

            VStack(alignment: .leading, spacing: 0) {
                content
            }
            .padding(AppTheme.Spacing.cardInnerPadding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(isHighlighted ? AppTheme.Colors.accentTint : AppTheme.Colors.cardBackground)
            .clipShape(RoundedRectangle(cornerRadius: AppTheme.Radius.cardCornerRadius))
            .overlay(
                RoundedRectangle(cornerRadius: AppTheme.Radius.cardCornerRadius)
                    .strokeBorder(
                        isHighlighted ? AppTheme.Colors.accent : AppTheme.Colors.cardBorder,
                        lineWidth: isHighlighted ? 1.5 : 1
                    )
            )
        }
        .modifier(OptionalViewIDModifier(id: sectionID))
    }
}

private struct OptionalViewIDModifier: ViewModifier {
    let id: String?

    @ViewBuilder
    func body(content: Content) -> some View {
        if let id {
            content.id(id)
        } else {
            content
        }
    }
}

struct SettingsRowDivider: View {
    var body: some View {
        AppDivider()
            .padding(.vertical, AppTheme.Spacing.sm)
    }
}

struct SettingsToggleRow: View {
    private let titleText: Text
    private let subtitleText: Text?
    @Binding private var isOn: Bool
    private let accessibilityIdentifierValue: String?
    private let accessibilityLabelText: String?
    private let accessibilityHintText: String?

    init(
        _ title: LocalizedStringKey,
        subtitle: LocalizedStringKey? = nil,
        isOn: Binding<Bool>,
        accessibilityIdentifier: String? = nil,
        accessibilityLabel: String? = nil,
        accessibilityHint: String? = nil
    ) {
        self.titleText = Text(title)
        self.subtitleText = subtitle.map { Text($0) }
        self._isOn = isOn
        self.accessibilityIdentifierValue = accessibilityIdentifier
        self.accessibilityLabelText = accessibilityLabel
        self.accessibilityHintText = accessibilityHint
    }

    @_disfavoredOverload
    init<S: StringProtocol>(
        _ title: S,
        subtitle: String? = nil,
        isOn: Binding<Bool>,
        accessibilityIdentifier: String? = nil,
        accessibilityLabel: String? = nil,
        accessibilityHint: String? = nil
    ) {
        self.titleText = Text(verbatim: String(title))
        self.subtitleText = subtitle.map { Text(verbatim: $0) }
        self._isOn = isOn
        self.accessibilityIdentifierValue = accessibilityIdentifier
        self.accessibilityLabelText = accessibilityLabel
        self.accessibilityHintText = accessibilityHint
    }

    var body: some View {
        HStack(alignment: .center, spacing: AppTheme.Spacing.md) {
            VStack(alignment: .leading, spacing: AppTheme.Spacing.xxs) {
                titleText
                    .font(AppTheme.Typography.rowTitle)
                    .foregroundStyle(.primary)
                    .fixedSize(horizontal: false, vertical: true)

                if let subtitleText {
                    subtitleText
                        .font(AppTheme.Typography.rowSubtitle)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            Spacer(minLength: AppTheme.Spacing.sm)

            toggleControl
        }
        .frame(minHeight: AppTheme.Layout.cardRowMinHeight)
    }

    @ViewBuilder
    private var toggleControl: some View {
        let base = Toggle(isOn: $isOn) {
            titleText
        }
        .labelsHidden()
        .toggleStyle(.switch)
        .controlSize(.small)

        if let accessibilityIdentifierValue {
            if let accessibilityLabelText, let accessibilityHintText {
                base
                    .accessibilityLabel(accessibilityLabelText)
                    .accessibilityHint(accessibilityHintText)
                    .accessibilityIdentifier(accessibilityIdentifierValue)
            } else if let accessibilityLabelText {
                base
                    .accessibilityLabel(accessibilityLabelText)
                    .accessibilityIdentifier(accessibilityIdentifierValue)
            } else {
                base.accessibilityIdentifier(accessibilityIdentifierValue)
            }
        } else if let accessibilityLabelText, let accessibilityHintText {
            base
                .accessibilityLabel(accessibilityLabelText)
                .accessibilityHint(accessibilityHintText)
        } else if let accessibilityLabelText {
            base.accessibilityLabel(accessibilityLabelText)
        } else {
            base
        }
    }
}

struct SettingsLabeledRow<Control: View>: View {
    private let titleText: Text
    private let subtitleText: Text?
    @ViewBuilder private let control: Control

    init(
        _ title: LocalizedStringKey,
        subtitle: LocalizedStringKey? = nil,
        @ViewBuilder control: () -> Control
    ) {
        self.titleText = Text(title)
        self.subtitleText = subtitle.map { Text($0) }
        self.control = control()
    }

    @_disfavoredOverload
    init<S: StringProtocol>(
        _ title: S,
        subtitle: String? = nil,
        @ViewBuilder control: () -> Control
    ) {
        self.titleText = Text(verbatim: String(title))
        self.subtitleText = subtitle.map { Text(verbatim: $0) }
        self.control = control()
    }

    var body: some View {
        HStack(alignment: .center, spacing: AppTheme.Spacing.md) {
            VStack(alignment: .leading, spacing: AppTheme.Spacing.xxs) {
                titleText
                    .font(AppTheme.Typography.rowTitle)
                    .foregroundStyle(.primary)
                    .fixedSize(horizontal: false, vertical: true)

                if let subtitleText {
                    subtitleText
                        .font(AppTheme.Typography.rowSubtitle)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            Spacer(minLength: AppTheme.Spacing.sm)

            control
        }
        .frame(minHeight: AppTheme.Layout.cardRowMinHeight)
    }
}

struct SettingsPopUpOption<SelectionValue: Hashable>: Equatable {
    let value: SelectionValue
    let title: String
    let symbolName: String?

    init(value: SelectionValue, title: String, symbolName: String? = nil) {
        self.value = value
        self.title = title
        self.symbolName = symbolName
    }
}

#if DEBUG
@MainActor
enum UIResizeInstrumentation {
    static var popUpMenuRebuildCount: Int = 0
    static var popUpUpdateCallCount: Int = 0
    static var popUpAccessibilitySyncCount: Int = 0
    static var popUpEnabledSyncCount: Int = 0
    static var windowChromeMutationCount: Int = 0
    static var windowChromeUpdateCallCount: Int = 0
    static var windowChromeDeferredDuringTransitionCount: Int = 0
    static var activeLiveResizeObserverCount: Int = 0
    static var settingsHeaderBreakpointFlipCount: Int = 0
    static var lastSettingsHeaderBounds: CGRect = .zero
    static var contentViewBodyEvalCount: Int = 0
    static var sidebarViewBodyEvalCount: Int = 0
    static var dropZoneViewBodyEvalCount: Int = 0

    static func reset() {
        popUpMenuRebuildCount = 0
        popUpUpdateCallCount = 0
        popUpAccessibilitySyncCount = 0
        popUpEnabledSyncCount = 0
        windowChromeMutationCount = 0
        windowChromeUpdateCallCount = 0
        windowChromeDeferredDuringTransitionCount = 0
        settingsHeaderBreakpointFlipCount = 0
        contentViewBodyEvalCount = 0
        sidebarViewBodyEvalCount = 0
        dropZoneViewBodyEvalCount = 0
    }
}

struct SettingsHeaderBoundsProbe: NSViewRepresentable {
    final class ProbeView: NSView {
        override func layout() {
            super.layout()
            MainActor.assumeIsolated {
                UIResizeInstrumentation.lastSettingsHeaderBounds = bounds
            }
        }

        override func setFrameSize(_ newSize: NSSize) {
            super.setFrameSize(newSize)
            MainActor.assumeIsolated {
                UIResizeInstrumentation.lastSettingsHeaderBounds = CGRect(origin: .zero, size: newSize)
            }
        }
    }

    func makeNSView(context: Context) -> ProbeView {
        let view = ProbeView(frame: .zero)
        view.translatesAutoresizingMaskIntoConstraints = true
        return view
    }

    func updateNSView(_ nsView: ProbeView, context: Context) {
        UIResizeInstrumentation.lastSettingsHeaderBounds = nsView.bounds
    }
}
#endif

@MainActor
struct SettingsPopUpPicker<SelectionValue: Hashable>: NSViewRepresentable {
    @Binding var selection: SelectionValue
    let options: [SettingsPopUpOption<SelectionValue>]
    var width: CGFloat = AppTheme.Layout.settingsPickerWidth
    var controlSize: ControlSize = .regular
    var isEnabled: Bool = true
    let accessibilityLabel: String
    var accessibilityIdentifier: String? = nil

    func makeCoordinator() -> Coordinator {
        Coordinator(selection: $selection, options: options)
    }

    func makeNSView(context: Context) -> NSPopUpButton {
        let button = NSPopUpButton(frame: .zero, pullsDown: false)
        button.bezelStyle = .rounded
        button.target = context.coordinator
        button.action = #selector(Coordinator.handleSelectionChanged(_:))
        button.setContentHuggingPriority(.defaultLow, for: .horizontal)
        button.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        if let cell = button.cell as? NSPopUpButtonCell {
            cell.lineBreakMode = .byTruncatingTail
        }
        syncAllProperties(on: button, coordinator: context.coordinator, isEnabled: isEnabled && context.environment.isEnabled)
        return button
    }

    func updateNSView(_ nsView: NSPopUpButton, context: Context) {
        #if DEBUG
        UIResizeInstrumentation.popUpUpdateCallCount += 1
        #endif
        context.coordinator.selection = $selection
        context.coordinator.options = options
        syncAllProperties(on: nsView, coordinator: context.coordinator, isEnabled: isEnabled && context.environment.isEnabled)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSPopUpButton, context: Context) -> CGSize? {
        CGSize(width: width, height: max(24, nsView.intrinsicContentSize.height))
    }

    private func syncAllProperties(
        on button: NSPopUpButton,
        coordinator: Coordinator,
        isEnabled: Bool
    ) {
        let targetVisualConfig = VisualConfig(controlSize: nsControlSize(for: controlSize), width: width)
        if coordinator.lastVisualConfig != targetVisualConfig {
            if button.controlSize != targetVisualConfig.controlSize {
                button.controlSize = targetVisualConfig.controlSize
            }
            coordinator.lastVisualConfig = targetVisualConfig
        }

        let signatures = options.map { MenuItemSignature(title: $0.title, symbolName: $0.symbolName) }
        let menuRebuilt: Bool
        if signatures != coordinator.renderedSignatures {
            #if DEBUG
            UIResizeInstrumentation.popUpMenuRebuildCount += 1
            #endif
            button.removeAllItems()
            for option in options {
                button.addItem(withTitle: option.title)
                if let symbolName = option.symbolName,
                   let item = button.lastItem,
                   let image = NSImage(systemSymbolName: symbolName, accessibilityDescription: option.title) {
                    image.isTemplate = true
                    item.image = image
                }
            }
            coordinator.renderedSignatures = signatures
            coordinator.lastSelectedValue = nil
            menuRebuilt = true
        } else {
            menuRebuilt = false
        }

        if menuRebuilt || coordinator.lastSelectedValue != selection {
            if let selectedIndex = options.firstIndex(where: { $0.value == selection }) {
                if button.indexOfSelectedItem != selectedIndex {
                    button.selectItem(at: selectedIndex)
                }
            } else if !options.isEmpty && button.indexOfSelectedItem != 0 {
                button.selectItem(at: 0)
            }
            coordinator.lastSelectedValue = selection
        }

        if coordinator.lastIsEnabled != isEnabled || button.isEnabled != isEnabled {
            #if DEBUG
            UIResizeInstrumentation.popUpEnabledSyncCount += 1
            #endif
            button.isEnabled = isEnabled
            coordinator.lastIsEnabled = isEnabled
        }

        if coordinator.lastAccessibilityLabel != accessibilityLabel
            || coordinator.lastAccessibilityIdentifier != accessibilityIdentifier {
            #if DEBUG
            UIResizeInstrumentation.popUpAccessibilitySyncCount += 1
            #endif
            button.setAccessibilityLabel(accessibilityLabel)
            button.setAccessibilityIdentifier(accessibilityIdentifier)
            coordinator.lastAccessibilityLabel = accessibilityLabel
            coordinator.lastAccessibilityIdentifier = accessibilityIdentifier
        }
    }

    private func nsControlSize(for size: ControlSize) -> NSControl.ControlSize {
        switch size {
        case .mini: return .mini
        case .small: return .small
        case .regular: return .regular
        case .large: return .large
        case .extraLarge: return .large
        @unknown default: return .regular
        }
    }

    struct MenuItemSignature: Equatable {
        let title: String
        let symbolName: String?
    }

    struct VisualConfig: Equatable {
        let controlSize: NSControl.ControlSize
        let width: CGFloat
    }

    @MainActor
    final class Coordinator: NSObject {
        var selection: Binding<SelectionValue>
        var options: [SettingsPopUpOption<SelectionValue>]
        var renderedSignatures: [MenuItemSignature] = []
        var lastSelectedValue: SelectionValue? = nil
        var lastIsEnabled: Bool? = nil
        var lastAccessibilityLabel: String? = nil
        var lastAccessibilityIdentifier: String? = nil
        var lastVisualConfig: VisualConfig? = nil

        init(selection: Binding<SelectionValue>, options: [SettingsPopUpOption<SelectionValue>]) {
            self.selection = selection
            self.options = options
        }

        @objc func handleSelectionChanged(_ sender: NSPopUpButton) {
            let index = sender.indexOfSelectedItem
            guard options.indices.contains(index) else { return }
            let chosen = options[index].value
            lastSelectedValue = chosen
            if selection.wrappedValue != chosen {
                selection.wrappedValue = chosen
            }
        }
    }
}

// MARK: - Canonical Segmented Bar & Workspace Header

struct AppSegmentedBar<SelectionValue: Hashable, Content: View>: View {
    private let titleText: Text
    @Binding private var selection: SelectionValue
    private let controlSize: ControlSize
    private let accessibilityLabelText: String?
    private let accessibilityIdentifierValue: String?
    @ViewBuilder private let content: Content

    init(
        _ title: LocalizedStringKey,
        selection: Binding<SelectionValue>,
        controlSize: ControlSize = .regular,
        accessibilityLabel: String? = nil,
        accessibilityIdentifier: String? = nil,
        @ViewBuilder content: () -> Content
    ) {
        self.titleText = Text(title)
        self._selection = selection
        self.controlSize = controlSize
        self.accessibilityLabelText = accessibilityLabel
        self.accessibilityIdentifierValue = accessibilityIdentifier
        self.content = content()
    }

    @_disfavoredOverload
    init<S: StringProtocol>(
        _ title: S,
        selection: Binding<SelectionValue>,
        controlSize: ControlSize = .regular,
        accessibilityLabel: String? = nil,
        accessibilityIdentifier: String? = nil,
        @ViewBuilder content: () -> Content
    ) {
        self.titleText = Text(verbatim: String(title))
        self._selection = selection
        self.controlSize = controlSize
        self.accessibilityLabelText = accessibilityLabel
        self.accessibilityIdentifierValue = accessibilityIdentifier
        self.content = content()
    }

    var body: some View {
        configuredPicker
    }

    @ViewBuilder
    private var configuredPicker: some View {
        let base = Picker(selection: $selection) {
            content
        } label: {
            titleText
        }
        .labelsHidden()
        .pickerStyle(.segmented)
        .controlSize(controlSize)

        if let accessibilityLabelText, let accessibilityIdentifierValue {
            base
                .accessibilityLabel(accessibilityLabelText)
                .accessibilityIdentifier(accessibilityIdentifierValue)
        } else if let accessibilityLabelText {
            base.accessibilityLabel(accessibilityLabelText)
        } else if let accessibilityIdentifierValue {
            base.accessibilityIdentifier(accessibilityIdentifierValue)
        } else {
            base
        }
    }
}

struct AppWorkspaceHeader<Content: View>: View {
    private let maxContentWidth: CGFloat?
    private let horizontalPadding: CGFloat
    private let height: CGFloat
    private let showsDivider: Bool
    @ViewBuilder private let content: Content

    init(
        maxContentWidth: CGFloat? = nil,
        horizontalPadding: CGFloat = AppTheme.Spacing.lg,
        height: CGFloat = AppTheme.Layout.workspaceHeaderHeight,
        showsDivider: Bool = true,
        @ViewBuilder content: () -> Content
    ) {
        self.maxContentWidth = maxContentWidth
        self.horizontalPadding = horizontalPadding
        self.height = height
        self.showsDivider = showsDivider
        self.content = content()
    }

    var body: some View {
        VStack(spacing: 0) {
            content
                .frame(minWidth: 0, maxWidth: maxContentWidth, alignment: .leading)
                .padding(.horizontal, horizontalPadding)
                .frame(minWidth: 0, maxWidth: .infinity, minHeight: height, maxHeight: height, alignment: .center)
                .background(AppTheme.Colors.subtleSurface)

            if showsDivider {
                AppDivider()
            }
        }
    }
}

struct AppEmptyWorkspaceView<ExtraContent: View>: View {
    let icon: String
    private let titleText: Text
    private let subtitleText: Text
    private let dropHintText: Text?
    var isDropTargeted: Bool = false
    private let primaryButtonTitleText: Text?
    var primaryButtonIcon: String? = nil
    var primaryButtonAccessibilityIdentifier: String? = nil
    var onPrimaryAction: (() -> Void)? = nil
    @ViewBuilder var extraContent: ExtraContent

    init(
        icon: String,
        title: LocalizedStringKey,
        subtitle: LocalizedStringKey,
        dropHint: LocalizedStringKey? = nil,
        isDropTargeted: Bool = false,
        primaryButtonTitle: LocalizedStringKey? = nil,
        primaryButtonIcon: String? = nil,
        primaryButtonAccessibilityIdentifier: String? = nil,
        onPrimaryAction: (() -> Void)? = nil,
        @ViewBuilder extraContent: () -> ExtraContent = { EmptyView() }
    ) {
        self.icon = icon
        self.titleText = Text(title)
        self.subtitleText = Text(subtitle)
        self.dropHintText = dropHint.map { Text($0) }
        self.isDropTargeted = isDropTargeted
        self.primaryButtonTitleText = primaryButtonTitle.map { Text($0) }
        self.primaryButtonIcon = primaryButtonIcon
        self.primaryButtonAccessibilityIdentifier = primaryButtonAccessibilityIdentifier
        self.onPrimaryAction = onPrimaryAction
        self.extraContent = extraContent()
    }

    @_disfavoredOverload
    init<T: StringProtocol, U: StringProtocol>(
        icon: String,
        title: T,
        subtitle: U,
        dropHint: String? = nil,
        isDropTargeted: Bool = false,
        primaryButtonTitle: String? = nil,
        primaryButtonIcon: String? = nil,
        primaryButtonAccessibilityIdentifier: String? = nil,
        onPrimaryAction: (() -> Void)? = nil,
        @ViewBuilder extraContent: () -> ExtraContent = { EmptyView() }
    ) {
        self.icon = icon
        self.titleText = Text(verbatim: String(title))
        self.subtitleText = Text(verbatim: String(subtitle))
        self.dropHintText = dropHint.map { Text(verbatim: $0) }
        self.isDropTargeted = isDropTargeted
        self.primaryButtonTitleText = primaryButtonTitle.map { Text(verbatim: $0) }
        self.primaryButtonIcon = primaryButtonIcon
        self.primaryButtonAccessibilityIdentifier = primaryButtonAccessibilityIdentifier
        self.onPrimaryAction = onPrimaryAction
        self.extraContent = extraContent()
    }

    var body: some View {
        VStack(spacing: AppTheme.Spacing.lg) {
            Image(systemName: icon)
                .font(.system(size: AppTheme.Layout.emptyIconSize, weight: .light))
                .foregroundStyle(isDropTargeted ? AppTheme.Colors.accent : .secondary)

            VStack(spacing: AppTheme.Spacing.xs) {
                titleText
                    .font(AppTheme.Typography.emptyWorkspaceTitle)
                    .foregroundStyle(isDropTargeted ? AppTheme.Colors.accent : .primary)
                    .multilineTextAlignment(.center)

                subtitleText
                    .font(AppTheme.Typography.rowTitle)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 440)

                if let dropHintText {
                    dropHintText
                        .font(AppTheme.Typography.rowSubtitle)
                        .foregroundStyle(.tertiary)
                        .multilineTextAlignment(.center)
                        .padding(.top, AppTheme.Spacing.xxs)
                }
            }

            if let primaryButtonTitleText, let onPrimaryAction {
                primaryActionButton(titleText: primaryButtonTitleText, action: onPrimaryAction)
            }

            extraContent
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(AppTheme.Spacing.xxl)
        .overlay(
            RoundedRectangle(cornerRadius: AppTheme.Radius.xl)
                .strokeBorder(
                    isDropTargeted ? AppTheme.Colors.accent : Color.clear,
                    style: StrokeStyle(lineWidth: 2, dash: [8, 4])
                )
                .padding(AppTheme.Spacing.lg)
        )
    }

    @ViewBuilder
    private func primaryActionButton(titleText: Text, action: @escaping () -> Void) -> some View {
        let button = Button(action: action) {
            if let primaryButtonIcon {
                Label {
                    titleText
                } icon: {
                    Image(systemName: primaryButtonIcon)
                }
            } else {
                titleText
            }
        }
        .buttonStyle(.borderedProminent)
        .controlSize(.large)

        if let primaryButtonAccessibilityIdentifier {
            button.accessibilityIdentifier(primaryButtonAccessibilityIdentifier)
        } else {
            button
        }
    }
}

struct AppDivider: View {
    var body: some View {
        Rectangle()
            .fill(AppTheme.Colors.divider)
            .frame(height: 1)
    }
}

struct AppStatusBadge: View {
    enum ShapeStyle {
        case capsule
        case rounded
    }

    private let badgeText: Text
    var tint: Color = AppTheme.Colors.accent
    var style: ShapeStyle = .capsule

    init(text: LocalizedStringKey, tint: Color = AppTheme.Colors.accent, style: ShapeStyle = .capsule) {
        self.badgeText = Text(text)
        self.tint = tint
        self.style = style
    }

    @_disfavoredOverload
    init<S: StringProtocol>(text: S, tint: Color = AppTheme.Colors.accent, style: ShapeStyle = .capsule) {
        self.badgeText = Text(verbatim: String(text))
        self.tint = tint
        self.style = style
    }

    var body: some View {
        badgeText
            .font(AppTheme.Typography.badge)
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .background(tint.opacity(0.14))
            .foregroundStyle(tint)
            .clipShape(
                style == .capsule
                    ? AnyShape(Capsule())
                    : AnyShape(RoundedRectangle(cornerRadius: AppTheme.Radius.xs))
            )
    }
}

struct AppInfoBanner: View {
    enum BannerStyle {
        case info
        case warning
        case error
        case success

        var color: Color {
            switch self {
            case .info: return AppTheme.Colors.info
            case .warning: return AppTheme.Colors.warning
            case .error: return AppTheme.Colors.error
            case .success: return AppTheme.Colors.success
            }
        }

        var defaultIcon: String {
            switch self {
            case .info: return "info.circle.fill"
            case .warning: return "exclamationmark.triangle.fill"
            case .error: return "xmark.octagon.fill"
            case .success: return "checkmark.circle.fill"
            }
        }
    }

    let style: BannerStyle
    private let messageText: Text
    var icon: String? = nil
    private let actionTitleText: Text?
    var onAction: (() -> Void)? = nil
    var onDismiss: (() -> Void)? = nil

    init(
        style: BannerStyle,
        message: LocalizedStringKey,
        icon: String? = nil,
        actionTitle: LocalizedStringKey? = nil,
        onAction: (() -> Void)? = nil,
        onDismiss: (() -> Void)? = nil
    ) {
        self.style = style
        self.messageText = Text(message)
        self.icon = icon
        self.actionTitleText = actionTitle.map { Text($0) }
        self.onAction = onAction
        self.onDismiss = onDismiss
    }

    @_disfavoredOverload
    init<S: StringProtocol>(
        style: BannerStyle,
        message: S,
        icon: String? = nil,
        actionTitle: LocalizedStringKey? = nil,
        onAction: (() -> Void)? = nil,
        onDismiss: (() -> Void)? = nil
    ) {
        self.style = style
        self.messageText = Text(verbatim: String(message))
        self.icon = icon
        self.actionTitleText = actionTitle.map { Text($0) }
        self.onAction = onAction
        self.onDismiss = onDismiss
    }

    @_disfavoredOverload
    init<S: StringProtocol>(
        style: BannerStyle,
        message: S,
        icon: String? = nil,
        actionTitle: String?,
        onAction: (() -> Void)? = nil,
        onDismiss: (() -> Void)? = nil
    ) {
        self.style = style
        self.messageText = Text(verbatim: String(message))
        self.icon = icon
        self.actionTitleText = actionTitle.map { Text(verbatim: $0) }
        self.onAction = onAction
        self.onDismiss = onDismiss
    }

    @_disfavoredOverload
    init(
        style: BannerStyle,
        message: LocalizedStringKey,
        icon: String? = nil,
        actionTitle: String?,
        onAction: (() -> Void)? = nil,
        onDismiss: (() -> Void)? = nil
    ) {
        self.style = style
        self.messageText = Text(message)
        self.icon = icon
        self.actionTitleText = actionTitle.map { Text(verbatim: $0) }
        self.onAction = onAction
        self.onDismiss = onDismiss
    }

    var body: some View {
        HStack(spacing: AppTheme.Spacing.sm) {
            Image(systemName: icon ?? style.defaultIcon)
                .foregroundStyle(style.color)
                .font(.subheadline)

            messageText
                .font(AppTheme.Typography.caption)
                .foregroundStyle(.primary)
                .fixedSize(horizontal: false, vertical: true)

            Spacer(minLength: 0)

            if let actionTitleText, let onAction {
                Button(action: onAction) {
                    actionTitleText
                }
                .controlSize(.small)
                .buttonStyle(.borderedProminent)
                .fixedSize(horizontal: true, vertical: false)
            }

            if let onDismiss {
                Button(action: onDismiss) {
                    Image(systemName: "xmark")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Dismiss notice")
            }
        }
        .padding(.horizontal, AppTheme.Spacing.md)
        .padding(.vertical, AppTheme.Spacing.sm)
        .background(style.color.opacity(0.12))
        .clipShape(RoundedRectangle(cornerRadius: AppTheme.Radius.sm))
        .overlay(
            RoundedRectangle(cornerRadius: AppTheme.Radius.sm)
                .strokeBorder(style.color.opacity(0.28), lineWidth: 1)
        )
    }
}

struct AppEmptyStateView<ExtraContent: View>: View {
    let icon: String
    private let titleText: Text
    private let subtitleText: Text
    var isDropTargeted: Bool = false
    private let primaryButtonTitleText: Text?
    var primaryButtonIcon: String? = nil
    var onPrimaryAction: (() -> Void)? = nil
    @ViewBuilder var extraContent: ExtraContent

    init(
        icon: String,
        title: LocalizedStringKey,
        subtitle: LocalizedStringKey,
        isDropTargeted: Bool = false,
        primaryButtonTitle: LocalizedStringKey? = nil,
        primaryButtonIcon: String? = nil,
        onPrimaryAction: (() -> Void)? = nil,
        @ViewBuilder extraContent: () -> ExtraContent = { EmptyView() }
    ) {
        self.icon = icon
        self.titleText = Text(title)
        self.subtitleText = Text(subtitle)
        self.isDropTargeted = isDropTargeted
        self.primaryButtonTitleText = primaryButtonTitle.map { Text($0) }
        self.primaryButtonIcon = primaryButtonIcon
        self.onPrimaryAction = onPrimaryAction
        self.extraContent = extraContent()
    }

    @_disfavoredOverload
    init<T: StringProtocol, U: StringProtocol>(
        icon: String,
        title: T,
        subtitle: U,
        isDropTargeted: Bool = false,
        primaryButtonTitle: LocalizedStringKey? = nil,
        primaryButtonIcon: String? = nil,
        onPrimaryAction: (() -> Void)? = nil,
        @ViewBuilder extraContent: () -> ExtraContent = { EmptyView() }
    ) {
        self.icon = icon
        self.titleText = Text(verbatim: String(title))
        self.subtitleText = Text(verbatim: String(subtitle))
        self.isDropTargeted = isDropTargeted
        self.primaryButtonTitleText = primaryButtonTitle.map { Text($0) }
        self.primaryButtonIcon = primaryButtonIcon
        self.onPrimaryAction = onPrimaryAction
        self.extraContent = extraContent()
    }

    @_disfavoredOverload
    init<T: StringProtocol, U: StringProtocol>(
        icon: String,
        title: T,
        subtitle: U,
        isDropTargeted: Bool = false,
        primaryButtonTitle: String?,
        primaryButtonIcon: String? = nil,
        onPrimaryAction: (() -> Void)? = nil,
        @ViewBuilder extraContent: () -> ExtraContent = { EmptyView() }
    ) {
        self.icon = icon
        self.titleText = Text(verbatim: String(title))
        self.subtitleText = Text(verbatim: String(subtitle))
        self.isDropTargeted = isDropTargeted
        self.primaryButtonTitleText = primaryButtonTitle.map { Text(verbatim: $0) }
        self.primaryButtonIcon = primaryButtonIcon
        self.onPrimaryAction = onPrimaryAction
        self.extraContent = extraContent()
    }

    @_disfavoredOverload
    init<U: StringProtocol>(
        icon: String,
        title: LocalizedStringKey,
        subtitle: U,
        isDropTargeted: Bool = false,
        primaryButtonTitle: LocalizedStringKey? = nil,
        primaryButtonIcon: String? = nil,
        onPrimaryAction: (() -> Void)? = nil,
        @ViewBuilder extraContent: () -> ExtraContent = { EmptyView() }
    ) {
        self.icon = icon
        self.titleText = Text(title)
        self.subtitleText = Text(verbatim: String(subtitle))
        self.isDropTargeted = isDropTargeted
        self.primaryButtonTitleText = primaryButtonTitle.map { Text($0) }
        self.primaryButtonIcon = primaryButtonIcon
        self.onPrimaryAction = onPrimaryAction
        self.extraContent = extraContent()
    }

    var body: some View {
        VStack(spacing: AppTheme.Spacing.lg) {
            Image(systemName: icon)
                .font(.system(size: AppTheme.Layout.emptyIconSize, weight: .light))
                .foregroundStyle(isDropTargeted ? AppTheme.Colors.accent : .secondary)

            VStack(spacing: AppTheme.Spacing.xs) {
                titleText
                    .font(AppTheme.Typography.emptyTitle)
                    .foregroundStyle(isDropTargeted ? AppTheme.Colors.accent : .primary)

                subtitleText
                    .font(AppTheme.Typography.emptySubtitle)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 440)
            }

            if let primaryButtonTitleText, let onPrimaryAction {
                Button(action: onPrimaryAction) {
                    if let primaryButtonIcon {
                        Label {
                            primaryButtonTitleText
                        } icon: {
                            Image(systemName: primaryButtonIcon)
                        }
                    } else {
                        primaryButtonTitleText
                    }
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
            }

            extraContent
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(AppTheme.Spacing.xxl)
        .overlay(
            RoundedRectangle(cornerRadius: AppTheme.Radius.xl)
                .strokeBorder(
                    isDropTargeted ? AppTheme.Colors.accent : Color.clear,
                    style: StrokeStyle(lineWidth: 2, dash: [8, 4])
                )
                .padding(AppTheme.Spacing.lg)
        )
    }
}

struct AppStudioSidebarSectionHeader: View {
    private let titleText: Text

    init(_ title: LocalizedStringKey) {
        self.titleText = Text(title)
    }

    init(title: LocalizedStringKey) {
        self.titleText = Text(title)
    }

    @_disfavoredOverload
    init<S: StringProtocol>(_ title: S) {
        self.titleText = Text(verbatim: String(title))
    }

    @_disfavoredOverload
    init<S: StringProtocol>(title: S) {
        self.titleText = Text(verbatim: String(title))
    }

    var body: some View {
        titleText
            .font(AppTheme.Typography.sidebarHeader)
            .foregroundStyle(.secondary)
            .textCase(.uppercase)
            .lineLimit(1)
            .truncationMode(.tail)
    }
}

typealias AppSidebarSectionHeader = AppStudioSidebarSectionHeader

struct AppToolboxSidebarRow<Trailing: View>: View {
    private let titleText: Text
    let systemImage: String
    var isSelected: Bool = false
    @ViewBuilder var trailing: () -> Trailing

    @Environment(\.backgroundProminence) private var backgroundProminence

    init(
        _ title: LocalizedStringKey,
        systemImage: String,
        isSelected: Bool = false,
        @ViewBuilder trailing: @escaping () -> Trailing
    ) {
        self.titleText = Text(title)
        self.systemImage = systemImage
        self.isSelected = isSelected
        self.trailing = trailing
    }

    @_disfavoredOverload
    init<S: StringProtocol>(
        _ title: S,
        systemImage: String,
        isSelected: Bool = false,
        @ViewBuilder trailing: @escaping () -> Trailing
    ) {
        self.titleText = Text(verbatim: String(title))
        self.systemImage = systemImage
        self.isSelected = isSelected
        self.trailing = trailing
    }

    var body: some View {
        HStack(spacing: AppTheme.Spacing.sm) {
            Image(systemName: systemImage)
                .font(.system(size: 13, weight: .medium))
                .imageScale(.medium)
                .frame(width: AppTheme.Layout.studioSidebarIconWidth, alignment: .center)
                .foregroundStyle(backgroundProminence == .increased ? Color.white : AppTheme.Colors.accent)

            titleText
                .font(isSelected ? AppTheme.Typography.rowTitleMedium : AppTheme.Typography.rowTitle)
                .lineLimit(1)
                .truncationMode(.tail)

            Spacer(minLength: 0)

            trailing()
        }
        .frame(minHeight: AppTheme.Layout.studioSidebarRowHeight)
        .contentShape(Rectangle())
    }
}

extension AppToolboxSidebarRow where Trailing == EmptyView {
    init(
        _ title: LocalizedStringKey,
        systemImage: String,
        isSelected: Bool = false
    ) {
        self.init(title, systemImage: systemImage, isSelected: isSelected) {
            EmptyView()
        }
    }

    @_disfavoredOverload
    init<S: StringProtocol>(
        _ title: S,
        systemImage: String,
        isSelected: Bool = false
    ) {
        self.init(title, systemImage: systemImage, isSelected: isSelected) {
            EmptyView()
        }
    }
}

struct AppSidebarIndicatorDot: View {
    @Environment(\.backgroundProminence) private var backgroundProminence

    var body: some View {
        Circle()
            .fill(backgroundProminence == .increased ? Color.white.opacity(0.9) : AppTheme.Colors.accent)
            .frame(width: 6, height: 6)
    }
}

struct AppToolboxSidebarHeader: View {
    private let titleText: Text
    var badgeText: String? = nil

    init(title: LocalizedStringKey, badgeText: String? = nil) {
        self.titleText = Text(title)
        self.badgeText = badgeText
    }

    @_disfavoredOverload
    init<S: StringProtocol>(title: S, badgeText: String? = nil) {
        self.titleText = Text(verbatim: String(title))
        self.badgeText = badgeText
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: AppTheme.Spacing.xs + 2) {
                titleText
                    .font(AppTheme.Typography.sectionTitle)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Spacer(minLength: 0)
                if let badgeText {
                    AppStatusBadge(text: badgeText, tint: AppTheme.Colors.accent)
                }
            }
            .padding(.horizontal, AppTheme.Spacing.md + 2)
            .padding(.vertical, AppTheme.Spacing.md)

            AppDivider()
        }
    }
}

struct AppHeaderPill: View {
    private let pillText: Text
    var systemImage: String? = nil
    var tint: Color = .secondary

    init(text: LocalizedStringKey, systemImage: String? = nil, tint: Color = .secondary) {
        self.pillText = Text(text)
        self.systemImage = systemImage
        self.tint = tint
    }

    @_disfavoredOverload
    init<S: StringProtocol>(text: S, systemImage: String? = nil, tint: Color = .secondary) {
        self.pillText = Text(verbatim: String(text))
        self.systemImage = systemImage
        self.tint = tint
    }

    var body: some View {
        HStack(spacing: AppTheme.Spacing.xs) {
            if let systemImage {
                Image(systemName: systemImage)
                    .font(AppTheme.Typography.badge)
            }
            pillText
                .font(AppTheme.Typography.monoCaption)
                .lineLimit(1)
        }
        .padding(.horizontal, AppTheme.Spacing.sm)
        .padding(.vertical, 3)
        .background(tint == .secondary ? AppTheme.Colors.neutralTint : tint.opacity(0.14))
        .foregroundStyle(tint == .secondary ? Color.primary : tint)
        .clipShape(RoundedRectangle(cornerRadius: AppTheme.Radius.xs))
        .fixedSize(horizontal: true, vertical: false)
    }
}

struct AppLoadingStateView: View {
    private let messageText: Text

    init(message: LocalizedStringKey) {
        self.messageText = Text(message)
    }

    @_disfavoredOverload
    init<S: StringProtocol>(message: S) {
        self.messageText = Text(verbatim: String(message))
    }

    var body: some View {
        VStack(spacing: AppTheme.Spacing.md) {
            ProgressView()
            messageText
                .font(AppTheme.Typography.caption)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(AppTheme.Spacing.xxl)
    }
}

struct AppToolboxHeader<Accessory: View>: View {
    private let titleText: Text
    private let subtitleText: Text
    var metadataText: String? = nil
    @ViewBuilder var accessory: Accessory

    init(
        title: LocalizedStringKey,
        subtitle: LocalizedStringKey,
        metadataText: String? = nil,
        @ViewBuilder accessory: () -> Accessory = { EmptyView() }
    ) {
        self.titleText = Text(title)
        self.subtitleText = Text(subtitle)
        self.metadataText = metadataText
        self.accessory = accessory()
    }

    @_disfavoredOverload
    init<T: StringProtocol, U: StringProtocol>(
        title: T,
        subtitle: U,
        metadataText: String? = nil,
        @ViewBuilder accessory: () -> Accessory = { EmptyView() }
    ) {
        self.titleText = Text(verbatim: String(title))
        self.subtitleText = Text(verbatim: String(subtitle))
        self.metadataText = metadataText
        self.accessory = accessory()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.xs) {
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .center, spacing: AppTheme.Spacing.sm) {
                    titleText
                        .font(AppTheme.Typography.pageTitle)
                        .lineLimit(1)

                    Spacer(minLength: AppTheme.Spacing.sm)

                    accessory

                    if let metadataText, !metadataText.isEmpty {
                        AppHeaderPill(text: metadataText)
                    }
                }

                VStack(alignment: .leading, spacing: AppTheme.Spacing.xs) {
                    HStack(alignment: .center, spacing: AppTheme.Spacing.sm) {
                        titleText
                            .font(AppTheme.Typography.pageTitle)
                            .lineLimit(1)
                            .truncationMode(.tail)

                        Spacer(minLength: AppTheme.Spacing.xs)

                        accessory
                    }

                    if let metadataText, !metadataText.isEmpty {
                        AppHeaderPill(text: metadataText)
                    }
                }
            }

            subtitleText
                .font(AppTheme.Typography.caption)
                .foregroundStyle(.secondary)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, AppTheme.Spacing.xl)
        .padding(.vertical, AppTheme.Spacing.headerBarVerticalPadding)
    }
}

struct AppFileSelectionStripItem: Identifiable {
    let id: UUID
    let title: String
    let formatLabel: String
    let isSelected: Bool
}

struct AppFileSelectionStrip<Trailing: View>: View {
    private let titleText: Text
    let items: [AppFileSelectionStripItem]
    let onToggleItem: (UUID) -> Void
    @ViewBuilder var trailingControls: Trailing

    init(
        title: LocalizedStringKey,
        items: [AppFileSelectionStripItem],
        onToggleItem: @escaping (UUID) -> Void,
        @ViewBuilder trailingControls: () -> Trailing
    ) {
        self.titleText = Text(title)
        self.items = items
        self.onToggleItem = onToggleItem
        self.trailingControls = trailingControls()
    }

    @_disfavoredOverload
    init<S: StringProtocol>(
        title: S,
        items: [AppFileSelectionStripItem],
        onToggleItem: @escaping (UUID) -> Void,
        @ViewBuilder trailingControls: () -> Trailing
    ) {
        self.titleText = Text(verbatim: String(title))
        self.items = items
        self.onToggleItem = onToggleItem
        self.trailingControls = trailingControls()
    }

    var body: some View {
        VStack(spacing: 0) {
            AppDivider()
            VStack(alignment: .leading, spacing: AppTheme.Spacing.xs + 2) {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: AppTheme.Spacing.sm) {
                        titleText
                            .font(AppTheme.Typography.caption.weight(.medium))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                        Spacer(minLength: AppTheme.Spacing.sm)
                        trailingControls
                            .fixedSize(horizontal: true, vertical: false)
                    }

                    VStack(alignment: .leading, spacing: AppTheme.Spacing.xs) {
                        titleText
                            .font(AppTheme.Typography.caption.weight(.medium))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.tail)
                        HStack(spacing: AppTheme.Spacing.sm) {
                            Spacer(minLength: 0)
                            trailingControls
                                .fixedSize(horizontal: true, vertical: false)
                        }
                    }
                }

                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: AppTheme.Spacing.xs + 2) {
                        ForEach(items) { item in
                            Button {
                                onToggleItem(item.id)
                            } label: {
                                HStack(spacing: 5) {
                                    Image(systemName: item.isSelected ? "checkmark.circle.fill" : "circle")
                                        .foregroundStyle(item.isSelected ? AppTheme.Colors.accent : .secondary)
                                    Text(item.title)
                                        .lineLimit(1)
                                    if !item.formatLabel.isEmpty {
                                        Text(item.formatLabel)
                                            .font(.caption2.monospaced())
                                            .foregroundStyle(.secondary)
                                    }
                                }
                                .font(AppTheme.Typography.caption)
                                .padding(.horizontal, AppTheme.Spacing.sm)
                                .padding(.vertical, AppTheme.Spacing.xs)
                                .background(
                                    item.isSelected
                                        ? AppTheme.Colors.accentTint
                                        : AppTheme.Colors.cardBackground
                                )
                                .clipShape(RoundedRectangle(cornerRadius: AppTheme.Radius.sm))
                                .overlay(
                                    RoundedRectangle(cornerRadius: AppTheme.Radius.sm)
                                        .strokeBorder(
                                            item.isSelected ? AppTheme.Colors.accent.opacity(0.35) : AppTheme.Colors.cardBorder,
                                            lineWidth: 1
                                        )
                                )
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(item.formatLabel.isEmpty ? item.title : "\(item.title), \(item.formatLabel)")
                            .accessibilityValue(item.isSelected ? Text("Selected") : Text("Not selected"))
                        }
                    }
                }
            }
            .padding(.horizontal, AppTheme.Spacing.xl)
            .padding(.vertical, AppTheme.Spacing.sm)
            .background(AppTheme.Colors.subtleSurface)
            AppDivider()
        }
    }
}

struct AppBottomActionBar<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        VStack(spacing: 0) {
            AppDivider()
            content
                .padding(.horizontal, AppTheme.Layout.actionBarHorizontalPadding)
                .padding(.vertical, AppTheme.Layout.actionBarVerticalPadding)
                .background(AppTheme.Colors.subtleSurface)
        }
    }
}

// MARK: - System Appearance Monitor

@MainActor
final class SystemAppearanceMonitor: ObservableObject {
    static let shared = SystemAppearanceMonitor()

    @Published private(set) var colorScheme: ColorScheme

    private var appearanceObservation: NSKeyValueObservation?
    private var themeChangeObserver: NSObjectProtocol?

    init() {
        self.colorScheme = Self.detectSystemColorScheme()
        if let app = NSApp {
            appearanceObservation = app.observe(\.effectiveAppearance, options: [.new]) { [weak self] _, _ in
                Task { @MainActor [weak self] in
                    self?.refresh()
                }
            }
        }
        themeChangeObserver = DistributedNotificationCenter.default().addObserver(
            forName: NSNotification.Name("AppleInterfaceThemeChangedNotification"),
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.refresh()
            }
        }
    }

    func refresh() {
        let resolved = Self.detectSystemColorScheme()
        if colorScheme != resolved {
            colorScheme = resolved
        }
    }

    static func detectSystemColorScheme() -> ColorScheme {
        if let app = NSApp {
            return app.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? .dark : .light
        }
        let style = UserDefaults.standard.string(forKey: "AppleInterfaceStyle")
        return style == "Dark" ? .dark : .light
    }
}

// MARK: - Window Transition State Registry (Non-Retaining)

@MainActor
enum WindowTransitionStateRegistry {
    private static var fullScreenTransitionWindowIDs: Set<ObjectIdentifier> = []

    static func markFullScreenTransition(_ active: Bool, for window: NSWindow) {
        let id = ObjectIdentifier(window)
        if active {
            fullScreenTransitionWindowIDs.insert(id)
        } else {
            fullScreenTransitionWindowIDs.remove(id)
        }
    }

    static func clearFullScreenTransition(for windowID: ObjectIdentifier) {
        fullScreenTransitionWindowIDs.remove(windowID)
    }

    static func isInFullScreenTransition(_ window: NSWindow?) -> Bool {
        guard let window else { return false }
        return fullScreenTransitionWindowIDs.contains(ObjectIdentifier(window))
    }

    static var hasAnyActiveFullScreenTransition: Bool {
        !fullScreenTransitionWindowIDs.isEmpty
    }
}

// MARK: - Opaque Window & Surface Helpers

struct OpaqueWindowChromeHost: NSViewRepresentable {
    let preferredColorScheme: ColorScheme?

    func makeNSView(context: Context) -> OpaqueChromeSentinelView {
        OpaqueChromeSentinelView(preferredColorScheme: preferredColorScheme)
    }

    func updateNSView(_ nsView: OpaqueChromeSentinelView, context: Context) {
        #if DEBUG
        UIResizeInstrumentation.windowChromeUpdateCallCount += 1
        #endif
        if nsView.isInFullScreenTransition {
            if nsView.preferredColorScheme != preferredColorScheme {
                nsView.preferredColorScheme = preferredColorScheme
                nsView.markPendingReconcileAfterFullScreen()
            }
            return
        }
        if nsView.preferredColorScheme == preferredColorScheme,
           nsView.hasAppliedInitialChrome,
           let win = nsView.window,
           nsView.appliedWindowID == ObjectIdentifier(win) {
            return
        }
        nsView.preferredColorScheme = preferredColorScheme
        nsView.applyOpaqueWindowChrome()
    }

    static func neutralizeBehindWindowVibrancy(in rootView: NSView) {
        // Intentional no-op: preserve native macOS behind-window sidebar & material vibrancy.
    }

    final class OpaqueChromeSentinelView: NSView {
        var preferredColorScheme: ColorScheme?
        private(set) var appliedWindowID: ObjectIdentifier?
        private(set) var lastAppliedScheme: ColorScheme?
        private(set) var lastEffectiveAppearanceName: NSAppearance.Name?
        private(set) var hasAppliedInitialChrome: Bool = false
        private(set) var applyCount: Int = 0
        private(set) var vibrancyNeutralizationCount: Int = 0
        private(set) var isInFullScreenTransition: Bool = false
        private var needsReconcileAfterFullScreen: Bool = false
        private var isApplyingChrome: Bool = false
        private var observedFullScreenWindowID: ObjectIdentifier?
        nonisolated(unsafe) private var fullScreenObservers: [NSObjectProtocol] = []

        init(preferredColorScheme: ColorScheme?) {
            self.preferredColorScheme = preferredColorScheme
            super.init(frame: .zero)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) {
            nil
        }

        deinit {
            let tokens = fullScreenObservers
            for token in tokens {
                NotificationCenter.default.removeObserver(token)
            }
        }

        func markPendingReconcileAfterFullScreen() {
            needsReconcileAfterFullScreen = true
            #if DEBUG
            UIResizeInstrumentation.windowChromeDeferredDuringTransitionCount += 1
            #endif
        }

        private func attachFullScreenObservers(to window: NSWindow) {
            detachFullScreenObservers()
            let winID = ObjectIdentifier(window)
            observedFullScreenWindowID = winID
            let center = NotificationCenter.default

            let enterStart = center.addObserver(
                forName: NSWindow.willEnterFullScreenNotification,
                object: window,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.beginFullScreenTransition(window: window)
                }
            }
            let enterEnd = center.addObserver(
                forName: NSWindow.didEnterFullScreenNotification,
                object: window,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.endFullScreenTransition(window: window)
                }
            }
            let exitStart = center.addObserver(
                forName: NSWindow.willExitFullScreenNotification,
                object: window,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.beginFullScreenTransition(window: window)
                }
            }
            let exitEnd = center.addObserver(
                forName: NSWindow.didExitFullScreenNotification,
                object: window,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.endFullScreenTransition(window: window)
                }
            }
            fullScreenObservers = [enterStart, enterEnd, exitStart, exitEnd]
        }

        private func detachFullScreenObservers() {
            for token in fullScreenObservers {
                NotificationCenter.default.removeObserver(token)
            }
            fullScreenObservers.removeAll()
            if let oldID = observedFullScreenWindowID {
                WindowTransitionStateRegistry.clearFullScreenTransition(for: oldID)
                observedFullScreenWindowID = nil
            }
            isInFullScreenTransition = false
        }

        private func beginFullScreenTransition(window: NSWindow) {
            isInFullScreenTransition = true
            WindowTransitionStateRegistry.markFullScreenTransition(true, for: window)
        }

        private func endFullScreenTransition(window: NSWindow) {
            isInFullScreenTransition = false
            WindowTransitionStateRegistry.markFullScreenTransition(false, for: window)
            if needsReconcileAfterFullScreen {
                needsReconcileAfterFullScreen = false
                applyOpaqueWindowChrome(force: false)
            }
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard let win = window else {
                detachFullScreenObservers()
                appliedWindowID = nil
                hasAppliedInitialChrome = false
                lastEffectiveAppearanceName = nil
                return
            }
            let isSameWindow = (appliedWindowID == ObjectIdentifier(win))
            if observedFullScreenWindowID != ObjectIdentifier(win) {
                attachFullScreenObservers(to: win)
            }
            if isInFullScreenTransition || WindowTransitionStateRegistry.isInFullScreenTransition(win) {
                markPendingReconcileAfterFullScreen()
                return
            }
            applyOpaqueWindowChrome(force: !isSameWindow)
            Task { @MainActor in
                AppLifecycleManager.shared.registerWindow(win)
            }
        }

        override func viewDidChangeEffectiveAppearance() {
            super.viewDidChangeEffectiveAppearance()
            if isInFullScreenTransition || WindowTransitionStateRegistry.isInFullScreenTransition(window) {
                markPendingReconcileAfterFullScreen()
                return
            }
            if preferredColorScheme == nil {
                applyOpaqueWindowChrome()
            }
        }

        private func resolvedEffectiveAppearanceName(for window: NSWindow) -> NSAppearance.Name {
            switch preferredColorScheme {
            case .light:
                return .aqua
            case .dark:
                return .darkAqua
            case nil:
                let source = NSApp?.effectiveAppearance ?? window.effectiveAppearance
                return source.bestMatch(from: [.darkAqua, .aqua]) ?? .aqua
            @unknown default:
                return .aqua
            }
        }

        func applyOpaqueWindowChrome(force: Bool = false) {
            guard !isApplyingChrome else { return }
            guard let window else {
                appliedWindowID = nil
                hasAppliedInitialChrome = false
                lastEffectiveAppearanceName = nil
                return
            }

            if isInFullScreenTransition || WindowTransitionStateRegistry.isInFullScreenTransition(window) {
                markPendingReconcileAfterFullScreen()
                return
            }

            let windowID = ObjectIdentifier(window)
            let effectiveName = resolvedEffectiveAppearanceName(for: window)
            let windowChanged = (appliedWindowID != windowID)
            let schemeChanged = !hasAppliedInitialChrome || (lastAppliedScheme != preferredColorScheme)
            let effectiveChanged = (lastEffectiveAppearanceName != effectiveName)

            guard force || windowChanged || schemeChanged || effectiveChanged else {
                return
            }

            let targetAppearance: NSAppearance?
            switch preferredColorScheme {
            case .light:
                targetAppearance = NSAppearance(named: .aqua)
            case .dark:
                targetAppearance = NSAppearance(named: .darkAqua)
            case nil:
                targetAppearance = nil
            @unknown default:
                targetAppearance = nil
            }

            let needsWindowAppearanceUpdate = (window.appearance?.name != targetAppearance?.name)
            let needsContentAppearanceUpdate = (window.contentView?.appearance?.name != targetAppearance?.name)
            let needsBackgroundUpdate = (window.backgroundColor != .windowBackgroundColor)

            // Commit cache state before mutating window.appearance so synchronous
            // viewDidChangeEffectiveAppearance() callbacks cannot re-enter with stale state.
            appliedWindowID = windowID
            lastAppliedScheme = preferredColorScheme
            lastEffectiveAppearanceName = effectiveName
            hasAppliedInitialChrome = true

            guard force || needsWindowAppearanceUpdate || needsContentAppearanceUpdate || needsBackgroundUpdate else {
                return
            }

            isApplyingChrome = true
            defer { isApplyingChrome = false }

            applyCount += 1
            #if DEBUG
            UIResizeInstrumentation.windowChromeMutationCount += 1
            #endif

            CATransaction.begin()
            CATransaction.setDisableActions(true)
            if needsWindowAppearanceUpdate {
                window.appearance = targetAppearance
            }
            if needsContentAppearanceUpdate {
                window.contentView?.appearance = targetAppearance
            }
            if needsBackgroundUpdate {
                window.backgroundColor = .windowBackgroundColor
            }
            if needsWindowAppearanceUpdate || needsContentAppearanceUpdate || needsBackgroundUpdate {
                window.contentView?.needsDisplay = true
            }
            CATransaction.commit()
        }
    }
}

// MARK: - Window Live Resize, Full-Screen & Zoom/Fill Transition Observer

/// Non-invalidating reference-type transition coordinator injected via `\.windowTransitionState`.
/// Updating transition flags never mutates a root SwiftUI `@State` or `EnvironmentValues`, so
/// `ContentView`, `SidebarView`, `DropZoneView`, and mounted `SettingsPopUpPicker` views suffer
/// zero root environment invalidations during `performZoom:`, `_zoomFill:`, live resize, or Full Screen.
@MainActor
final class WindowTransitionState {
    nonisolated(unsafe) static let idle = WindowTransitionState()

    nonisolated init() {}

    private(set) var isInLiveResize: Bool = false
    private(set) var isInFullScreenTransition: Bool = false
    private(set) var isTransitioning: Bool = false

    private var endListeners: [UUID: @MainActor () -> Void] = [:]

    func update(liveResize: Bool, fullScreen: Bool, transitioning: Bool) {
        let wasTransitioning = isTransitioning
        isInLiveResize = liveResize
        isInFullScreenTransition = fullScreen
        isTransitioning = transitioning
        if wasTransitioning && !transitioning {
            let callbacks = Array(endListeners.values)
            for callback in callbacks {
                callback()
            }
        }
    }

    @discardableResult
    func addTransitionEndListener(_ listener: @escaping @MainActor () -> Void) -> UUID {
        let id = UUID()
        endListeners[id] = listener
        return id
    }

    func removeTransitionEndListener(_ id: UUID) {
        endListeners.removeValue(forKey: id)
    }
}

private struct WindowTransitionStateKey: EnvironmentKey {
    static let defaultValue: WindowTransitionState = .idle
}

private struct IsWindowInLiveResizeKey: EnvironmentKey {
    static let defaultValue: Bool = false
}

private struct IsWindowInFullScreenTransitionKey: EnvironmentKey {
    static let defaultValue: Bool = false
}

private struct IsWindowTransitioningKey: EnvironmentKey {
    static let defaultValue: Bool = false
}

extension EnvironmentValues {
    var windowTransitionState: WindowTransitionState {
        get { self[WindowTransitionStateKey.self] }
        set { self[WindowTransitionStateKey.self] = newValue }
    }

    var isWindowInLiveResize: Bool {
        get { self[IsWindowInLiveResizeKey.self] }
        set { self[IsWindowInLiveResizeKey.self] = newValue }
    }

    var isWindowInFullScreenTransition: Bool {
        get { self[IsWindowInFullScreenTransitionKey.self] }
        set { self[IsWindowInFullScreenTransitionKey.self] = newValue }
    }

    var isWindowTransitioning: Bool {
        get { self[IsWindowTransitioningKey.self] }
        set { self[IsWindowTransitioningKey.self] = newValue }
    }
}

// MARK: - Key-Filtered AppStorage (Eliminates NSWindow Autosave UserDefaults Storms)

protocol FilteredAppStorageValue: Equatable, Sendable {
    static func read(from store: UserDefaults, key: String, defaultValue: Self) -> Self
    func write(to store: UserDefaults, key: String)
}

extension String: FilteredAppStorageValue {
    static func read(from store: UserDefaults, key: String, defaultValue: String) -> String {
        store.string(forKey: key) ?? defaultValue
    }

    func write(to store: UserDefaults, key: String) {
        store.set(self, forKey: key)
    }
}

extension Bool: FilteredAppStorageValue {
    static func read(from store: UserDefaults, key: String, defaultValue: Bool) -> Bool {
        guard store.object(forKey: key) != nil else { return defaultValue }
        return store.bool(forKey: key)
    }

    func write(to store: UserDefaults, key: String) {
        store.set(self, forKey: key)
    }
}

extension Int: FilteredAppStorageValue {
    static func read(from store: UserDefaults, key: String, defaultValue: Int) -> Int {
        guard store.object(forKey: key) != nil else { return defaultValue }
        return store.integer(forKey: key)
    }

    func write(to store: UserDefaults, key: String) {
        store.set(self, forKey: key)
    }
}

extension Double: FilteredAppStorageValue {
    static func read(from store: UserDefaults, key: String, defaultValue: Double) -> Double {
        guard store.object(forKey: key) != nil else { return defaultValue }
        return store.double(forKey: key)
    }

    func write(to store: UserDefaults, key: String) {
        store.set(self, forKey: key)
    }
}

@MainActor
final class UserDefaultsKeyChangeDispatcher {
    static let shared = UserDefaultsKeyChangeDispatcher()

    private struct StoreSlot {
        nonisolated(unsafe) let token: NSObjectProtocol
        var subscribers: [UUID: @MainActor () -> Void]
    }

    private var slotsByStoreID: [ObjectIdentifier: StoreSlot] = [:]
    private var storeIDBySubscriber: [UUID: ObjectIdentifier] = [:]

    func subscribe(to store: UserDefaults, handler: @escaping @MainActor () -> Void) -> UUID {
        let subscriberID = UUID()
        let storeID = ObjectIdentifier(store)
        storeIDBySubscriber[subscriberID] = storeID

        if var slot = slotsByStoreID[storeID] {
            slot.subscribers[subscriberID] = handler
            slotsByStoreID[storeID] = slot
        } else {
            let token = NotificationCenter.default.addObserver(
                forName: UserDefaults.didChangeNotification,
                object: store,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.dispatch(for: storeID)
                }
            }
            slotsByStoreID[storeID] = StoreSlot(token: token, subscribers: [subscriberID: handler])
        }
        return subscriberID
    }

    func unsubscribe(_ subscriberID: UUID) {
        guard let storeID = storeIDBySubscriber.removeValue(forKey: subscriberID),
              var slot = slotsByStoreID[storeID] else {
            return
        }
        slot.subscribers.removeValue(forKey: subscriberID)
        if slot.subscribers.isEmpty {
            NotificationCenter.default.removeObserver(slot.token)
            slotsByStoreID.removeValue(forKey: storeID)
        } else {
            slotsByStoreID[storeID] = slot
        }
    }

    private func dispatch(for storeID: ObjectIdentifier) {
        guard let subscribers = slotsByStoreID[storeID]?.subscribers.values else { return }
        for callback in Array(subscribers) {
            callback()
        }
    }
}

/// Drop-in replacement for `@AppStorage` that filters `UserDefaults.didChangeNotification`
/// by exact key equality. Prevents macOS `NSWindow` frame autosave writes to `UserDefaults.standard`
/// from invalidating `LocalConvertApp`, `ContentView`, `SidebarView`, and `SettingsView` mid-zoom.
@MainActor
@propertyWrapper
struct FilteredAppStorage<Value: FilteredAppStorageValue>: DynamicProperty {
    @MainActor
    private final class Box: ObservableObject {
        private let key: String
        private let store: UserDefaults
        private let defaultValue: Value
        private var subscriptionID: UUID?
        private(set) var value: Value

        init(key: String, store: UserDefaults, defaultValue: Value) {
            self.key = key
            self.store = store
            self.defaultValue = defaultValue
            self.value = Value.read(from: store, key: key, defaultValue: defaultValue)
            self.subscriptionID = UserDefaultsKeyChangeDispatcher.shared.subscribe(to: store) { [weak self] in
                self?.refreshIfChanged()
            }
        }

        deinit {
            if let id = subscriptionID {
                Task { @MainActor in
                    UserDefaultsKeyChangeDispatcher.shared.unsubscribe(id)
                }
            }
        }

        func set(_ newValue: Value) {
            guard newValue != value else { return }
            value = newValue
            objectWillChange.send()
            newValue.write(to: store, key: key)
        }

        private func refreshIfChanged() {
            let latest = Value.read(from: store, key: key, defaultValue: defaultValue)
            if latest != value {
                value = latest
                objectWillChange.send()
            }
        }
    }

    @StateObject private var box: Box

    init(wrappedValue: Value, _ key: String, store: UserDefaults? = nil) {
        let resolvedStore = store ?? AppStoragePaths.userDefaults
        _box = StateObject(wrappedValue: Box(key: key, store: resolvedStore, defaultValue: wrappedValue))
    }

    var wrappedValue: Value {
        get { box.value }
        nonmutating set { box.set(newValue) }
    }

    var projectedValue: Binding<Value> {
        Binding(
            get: { box.value },
            set: { box.set($0) }
        )
    }
}

struct WindowLiveResizeObserver: NSViewRepresentable {
    private let transitionState: WindowTransitionState?
    @Binding var isInLiveResize: Bool
    @Binding var isInFullScreenTransition: Bool
    @Binding var isTransitioning: Bool

    init(
        isInLiveResize: Binding<Bool>,
        isInFullScreenTransition: Binding<Bool> = .constant(false),
        isTransitioning: Binding<Bool> = .constant(false)
    ) {
        self.transitionState = nil
        self._isInLiveResize = isInLiveResize
        self._isInFullScreenTransition = isInFullScreenTransition
        self._isTransitioning = isTransitioning
    }

    init(transitionState: WindowTransitionState) {
        self.transitionState = transitionState
        self._isInLiveResize = .constant(false)
        self._isInFullScreenTransition = .constant(false)
        self._isTransitioning = .constant(false)
    }

    func makeNSView(context: Context) -> LiveResizeSentinelView {
        if let transitionState {
            return LiveResizeSentinelView(
                onCombinedStateChanged: { live, fullScreen, transitioning in
                    transitionState.update(liveResize: live, fullScreen: fullScreen, transitioning: transitioning)
                }
            )
        }
        return LiveResizeSentinelView(
            onLiveResizeChanged: { active in
                if isInLiveResize != active {
                    isInLiveResize = active
                }
            },
            onFullScreenTransitionChanged: { active in
                if isInFullScreenTransition != active {
                    isInFullScreenTransition = active
                }
            },
            onTransitioningChanged: { active in
                if isTransitioning != active {
                    isTransitioning = active
                }
            }
        )
    }

    func updateNSView(_ nsView: LiveResizeSentinelView, context: Context) {
        if let transitionState {
            nsView.onCombinedStateChanged = { live, fullScreen, transitioning in
                transitionState.update(liveResize: live, fullScreen: fullScreen, transitioning: transitioning)
            }
            return
        }
        nsView.onLiveResizeChanged = { active in
            if isInLiveResize != active {
                isInLiveResize = active
            }
        }
        nsView.onFullScreenTransitionChanged = { active in
            if isInFullScreenTransition != active {
                isInFullScreenTransition = active
            }
        }
        nsView.onTransitioningChanged = { active in
            if isTransitioning != active {
                isTransitioning = active
            }
        }
    }

    final class LiveResizeSentinelView: NSView {
        var onLiveResizeChanged: (Bool) -> Void
        var onFullScreenTransitionChanged: (Bool) -> Void
        var onTransitioningChanged: (Bool) -> Void
        var onCombinedStateChanged: ((Bool, Bool, Bool) -> Void)?

        nonisolated(unsafe) private var observerTokens: [NSObjectProtocol] = []
        private var observedWindowID: ObjectIdentifier?
        private var isLiveResizing: Bool = false
        private var isFullScreenTransitioning: Bool = false
        private var isAnimatedZoomBurstActive: Bool = false
        private var lastNonLiveResizeTimestamp: CFAbsoluteTime = 0
        private var animatedBurstSettleWorkItem: DispatchWorkItem?
        private var lastPublishedLiveResize: Bool? = nil
        private var lastPublishedFullScreen: Bool? = nil
        private var lastPublishedTransitioning: Bool? = nil

        /// Burst window for detecting animated Zoom/Fill resize sequences without delaying single static resizes.
        static let animatedResizeBurstThresholdSeconds: TimeInterval = 0.12
        static let animatedResizeSettleDelaySeconds: TimeInterval = 0.14

        init(
            onLiveResizeChanged: @escaping (Bool) -> Void = { _ in },
            onFullScreenTransitionChanged: @escaping (Bool) -> Void = { _ in },
            onTransitioningChanged: @escaping (Bool) -> Void = { _ in },
            onCombinedStateChanged: ((Bool, Bool, Bool) -> Void)? = nil
        ) {
            self.onLiveResizeChanged = onLiveResizeChanged
            self.onFullScreenTransitionChanged = onFullScreenTransitionChanged
            self.onTransitioningChanged = onTransitioningChanged
            self.onCombinedStateChanged = onCombinedStateChanged
            super.init(frame: .zero)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) {
            nil
        }

        deinit {
            let tokens = observerTokens
            let hadObservers = !tokens.isEmpty
            for token in tokens {
                NotificationCenter.default.removeObserver(token)
            }
            #if DEBUG
            if hadObservers {
                Task { @MainActor in
                    UIResizeInstrumentation.activeLiveResizeObserverCount = max(0, UIResizeInstrumentation.activeLiveResizeObserverCount - 1)
                }
            }
            #endif
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            detachObservers()
            guard let win = window else {
                resetFlagsAndPublish()
                return
            }
            attachObservers(to: win)
        }

        private func attachObservers(to window: NSWindow) {
            observedWindowID = ObjectIdentifier(window)
            let center = NotificationCenter.default

            let liveStart = center.addObserver(
                forName: NSWindow.willStartLiveResizeNotification,
                object: window,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.isLiveResizing = true
                    self?.clearAnimatedBurst()
                    self?.publishState()
                }
            }

            let liveEnd = center.addObserver(
                forName: NSWindow.didEndLiveResizeNotification,
                object: window,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.isLiveResizing = false
                    self?.publishState()
                }
            }

            let fsWillEnter = center.addObserver(
                forName: NSWindow.willEnterFullScreenNotification,
                object: window,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.isFullScreenTransitioning = true
                    WindowTransitionStateRegistry.markFullScreenTransition(true, for: window)
                    self?.clearAnimatedBurst()
                    self?.publishState()
                }
            }

            let fsDidEnter = center.addObserver(
                forName: NSWindow.didEnterFullScreenNotification,
                object: window,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.isFullScreenTransitioning = false
                    WindowTransitionStateRegistry.markFullScreenTransition(false, for: window)
                    self?.publishState()
                }
            }

            let fsWillExit = center.addObserver(
                forName: NSWindow.willExitFullScreenNotification,
                object: window,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.isFullScreenTransitioning = true
                    WindowTransitionStateRegistry.markFullScreenTransition(true, for: window)
                    self?.clearAnimatedBurst()
                    self?.publishState()
                }
            }

            let fsDidExit = center.addObserver(
                forName: NSWindow.didExitFullScreenNotification,
                object: window,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.isFullScreenTransitioning = false
                    WindowTransitionStateRegistry.markFullScreenTransition(false, for: window)
                    self?.publishState()
                }
            }

            let didResize = center.addObserver(
                forName: NSWindow.didResizeNotification,
                object: window,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.handleWindowDidResize()
                }
            }

            observerTokens = [liveStart, liveEnd, fsWillEnter, fsDidEnter, fsWillExit, fsDidExit, didResize]
            #if DEBUG
            UIResizeInstrumentation.activeLiveResizeObserverCount += 1
            #endif
            isLiveResizing = window.inLiveResize
            isFullScreenTransitioning = WindowTransitionStateRegistry.isInFullScreenTransition(window)
            publishState()
        }

        private func handleWindowDidResize() {
            guard !isLiveResizing, !isFullScreenTransitioning else { return }
            let now = CFAbsoluteTimeGetCurrent()
            let delta = now - lastNonLiveResizeTimestamp
            lastNonLiveResizeTimestamp = now

            // Rapid consecutive non-live resize ticks indicate an animated Zoom / Fill frame transition.
            if delta <= Self.animatedResizeBurstThresholdSeconds {
                isAnimatedZoomBurstActive = true
                scheduleAnimatedBurstSettle()
                publishState()
            } else if isAnimatedZoomBurstActive {
                scheduleAnimatedBurstSettle()
            }
        }

        private func scheduleAnimatedBurstSettle() {
            animatedBurstSettleWorkItem?.cancel()
            let work = DispatchWorkItem { [weak self] in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.animatedBurstSettleWorkItem = nil
                    self.isAnimatedZoomBurstActive = false
                    self.publishState()
                }
            }
            animatedBurstSettleWorkItem = work
            DispatchQueue.main.asyncAfter(deadline: .now() + Self.animatedResizeSettleDelaySeconds, execute: work)
        }

        private func clearAnimatedBurst() {
            animatedBurstSettleWorkItem?.cancel()
            animatedBurstSettleWorkItem = nil
            isAnimatedZoomBurstActive = false
            lastNonLiveResizeTimestamp = 0
        }

        private func resetFlagsAndPublish() {
            clearAnimatedBurst()
            isLiveResizing = false
            isFullScreenTransitioning = false
            publishState()
        }

        private func publishState() {
            let transitioning = isLiveResizing || isFullScreenTransitioning || isAnimatedZoomBurstActive
            let anyChanged = (lastPublishedLiveResize != isLiveResizing)
                || (lastPublishedFullScreen != isFullScreenTransitioning)
                || (lastPublishedTransitioning != transitioning)
            guard anyChanged else { return }

            if lastPublishedLiveResize != isLiveResizing {
                lastPublishedLiveResize = isLiveResizing
                onLiveResizeChanged(isLiveResizing)
            }
            if lastPublishedFullScreen != isFullScreenTransitioning {
                lastPublishedFullScreen = isFullScreenTransitioning
                onFullScreenTransitionChanged(isFullScreenTransitioning)
            }
            if lastPublishedTransitioning != transitioning {
                lastPublishedTransitioning = transitioning
                onTransitioningChanged(transitioning)
            }
            onCombinedStateChanged?(isLiveResizing, isFullScreenTransitioning, transitioning)
        }

        private func detachObservers() {
            let hadObservers = !observerTokens.isEmpty
            for token in observerTokens {
                NotificationCenter.default.removeObserver(token)
            }
            observerTokens.removeAll()
            clearAnimatedBurst()
            if let oldID = observedWindowID {
                WindowTransitionStateRegistry.clearFullScreenTransition(for: oldID)
                observedWindowID = nil
            }
            #if DEBUG
            if hadObservers {
                UIResizeInstrumentation.activeLiveResizeObserverCount = max(0, UIResizeInstrumentation.activeLiveResizeObserverCount - 1)
            }
            #endif
        }
    }
}

private struct WindowLiveResizeObserverModifier: ViewModifier {
    @State private var transitionState = WindowTransitionState()

    func body(content: Content) -> some View {
        content
            .environment(\.windowTransitionState, transitionState)
            .background(
                WindowLiveResizeObserver(transitionState: transitionState)
                    .frame(width: 0, height: 0)
                    .allowsHitTesting(false)
            )
    }
}

private struct OnWindowTransitionEndModifier: ViewModifier {
    @Environment(\.windowTransitionState) private var transitionState
    let action: @MainActor () -> Void
    @State private var listenerID: UUID?

    func body(content: Content) -> some View {
        content
            .onAppear {
                if listenerID == nil {
                    listenerID = transitionState.addTransitionEndListener(action)
                }
            }
            .onDisappear {
                if let id = listenerID {
                    transitionState.removeTransitionEndListener(id)
                    listenerID = nil
                }
            }
    }
}

private struct AppPreferredColorSchemeModifier: ViewModifier {
    @FilteredAppStorage("settings.appearanceMode", store: AppStoragePaths.userDefaults)
    private var appearanceModeRaw: String = AppearanceMode.system.rawValue
    @ObservedObject private var systemAppearance = SystemAppearanceMonitor.shared

    private var resolvedColorScheme: ColorScheme {
        (AppearanceMode(rawValue: appearanceModeRaw) ?? .system)
            .resolvedColorScheme(system: systemAppearance.colorScheme)
    }

    func body(content: Content) -> some View {
        content.preferredColorScheme(resolvedColorScheme)
    }
}

extension View {
    func appMainSidebarSurface() -> some View {
        self
            .scrollContentBackground(.hidden)
            .background(AppTheme.Colors.mainSidebarBackground.ignoresSafeArea())
    }

    func appSecondarySidebarSurface() -> some View {
        self
            .scrollContentBackground(.hidden)
            .background(AppTheme.Colors.secondarySidebarBackground.ignoresSafeArea())
    }

    func appWorkspaceSurface() -> some View {
        self
            .scrollContentBackground(.hidden)
            .background(AppTheme.Colors.workspaceBackground.ignoresSafeArea())
    }

    func appOpaqueWindowChrome(preferredColorScheme: ColorScheme?) -> some View {
        self
            .background(OpaqueWindowChromeHost(preferredColorScheme: preferredColorScheme).frame(width: 0, height: 0))
    }

    func observeWindowLiveResize() -> some View {
        modifier(WindowLiveResizeObserverModifier())
    }

    func onWindowTransitionEnd(_ action: @escaping @MainActor () -> Void) -> some View {
        modifier(OnWindowTransitionEndModifier(action: action))
    }

    func appPreferredColorScheme() -> some View {
        modifier(AppPreferredColorSchemeModifier())
    }
}
