import SwiftUI
import CoreGraphics

// MARK: - Reusable Pre-Conversion Split-Slider Comparison Card

@MainActor
private enum LiveSplitPreviewFormatters {
    static let byteFormatter: ByteCountFormatter = {
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        return formatter
    }()
}

struct LiveSplitCompareSliderView<ExtraControls: View>: View {
    let title: LocalizedStringKey
    let preview: PreConversionPreviewService.LivePreviewComparisonResult?
    let isLoading: Bool
    let errorMessage: String?
    let hasInputFile: Bool
    var accentBadge: String? = nil
    var triggerAccessibilityIdentifier: String? = nil
    let onGenerateOrRefresh: () -> Void
    let onCancel: () -> Void
    @ViewBuilder let extraControls: () -> ExtraControls

    @State private var splitRatio: Double = 0.5

    init(
        title: LocalizedStringKey,
        preview: PreConversionPreviewService.LivePreviewComparisonResult?,
        isLoading: Bool,
        errorMessage: String?,
        hasInputFile: Bool,
        accentBadge: String? = nil,
        triggerAccessibilityIdentifier: String? = nil,
        onGenerateOrRefresh: @escaping () -> Void,
        onCancel: @escaping () -> Void,
        @ViewBuilder extraControls: @escaping () -> ExtraControls
    ) {
        self.title = title
        self.preview = preview
        self.isLoading = isLoading
        self.errorMessage = errorMessage
        self.hasInputFile = hasInputFile
        self.accentBadge = accentBadge
        self.triggerAccessibilityIdentifier = triggerAccessibilityIdentifier
        self.onGenerateOrRefresh = onGenerateOrRefresh
        self.onCancel = onCancel
        self.extraControls = extraControls
    }

    var body: some View {
        AppCard(padding: 0) {
            VStack(alignment: .leading, spacing: 0) {
                headerBar
                AppDivider()

                if let result = preview {
                    splitCanvas(result: result)
                        .frame(height: 228)
                        .background(AppTheme.Colors.elevatedSurface)
                        .clipped()
                } else {
                    placeholderArea
                }

                if ExtraControls.self != EmptyView.self {
                    AppDivider()
                    extraControls()
                        .padding(.horizontal, AppTheme.Spacing.md)
                        .padding(.vertical, AppTheme.Spacing.sm)
                        .background(AppTheme.Colors.subtleSurface)
                }

                if let errorMessage, !errorMessage.isEmpty {
                    AppDivider()
                    AppInfoBanner(style: .error, message: errorMessage)
                        .padding(AppTheme.Spacing.sm)
                }
            }
        }
        .frame(minWidth: 0, maxWidth: .infinity)
    }

    // MARK: - Header

    private var headerBar: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: AppTheme.Spacing.sm) {
                titleCluster
                Spacer(minLength: AppTheme.Spacing.xs)
                if let preview {
                    sizeComparisonCluster(for: preview)
                }
                actionCluster
            }

            VStack(alignment: .leading, spacing: AppTheme.Spacing.xs) {
                HStack(spacing: AppTheme.Spacing.sm) {
                    titleCluster
                    Spacer(minLength: AppTheme.Spacing.xs)
                    actionCluster
                }
                if let preview {
                    sizeComparisonCluster(for: preview)
                }
            }
        }
        .padding(.horizontal, AppTheme.Spacing.md)
        .padding(.vertical, AppTheme.Spacing.sm)
        .background(AppTheme.Colors.subtleSurface)
    }

    private var titleCluster: some View {
        HStack(spacing: AppTheme.Spacing.xs + 2) {
            Image(systemName: "slider.horizontal.below.rectangle")
                .font(AppTheme.Typography.cardTitle)
                .foregroundStyle(AppTheme.Colors.accent)
            Text(title)
                .font(AppTheme.Typography.cardTitle)
                .lineLimit(1)
            if let badge = accentBadge ?? preview?.detailBadge, !badge.isEmpty {
                AppStatusBadge(text: badge, tint: AppTheme.Colors.info, style: .rounded)
            }
        }
    }

    private func sizeComparisonCluster(for result: PreConversionPreviewService.LivePreviewComparisonResult) -> some View {
        let beforeStr = LiveSplitPreviewFormatters.byteFormatter.string(fromByteCount: result.originalTotalBytes)
        let afterStr = LiveSplitPreviewFormatters.byteFormatter.string(fromByteCount: result.estimatedOutputBytes)
        let estText = String(localized: "Est. \(afterStr)")
        let roundedPct = Int(result.savingsPercent.rounded())
        let pctLabel: String = {
            if roundedPct > 0 { return "-\(roundedPct)%" }
            if roundedPct < 0 { return "+\(abs(roundedPct))%" }
            return "0%"
        }()
        let tint = result.savingsPercent >= 0 ? AppTheme.Colors.success : AppTheme.Colors.warning

        return HStack(spacing: AppTheme.Spacing.xs) {
            Text("\(beforeStr) → \(estText)")
                .font(AppTheme.Typography.monoCaption.weight(.medium))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .minimumScaleFactor(0.85)
            AppStatusBadge(text: pctLabel, tint: tint)
        }
    }

    @ViewBuilder
    private var actionCluster: some View {
        if isLoading {
            HStack(spacing: AppTheme.Spacing.xs) {
                ProgressView()
                    .controlSize(.small)
                if preview != nil {
                    Text("Updating preview...")
                        .font(AppTheme.Typography.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Button("Cancel", action: onCancel)
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .fixedSize(horizontal: true, vertical: false)
            }
        } else if preview != nil {
            Button(action: onGenerateOrRefresh) {
                Label("Refresh Preview", systemImage: "arrow.clockwise")
                    .lineLimit(1)
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .disabled(!hasInputFile)
            .fixedSize(horizontal: true, vertical: false)
            .modifier(OptionalAccessibilityIdentifier(id: triggerAccessibilityIdentifier))
        }
    }

    // MARK: - Placeholder State

    private var placeholderArea: some View {
        VStack(spacing: AppTheme.Spacing.sm) {
            if isLoading {
                ProgressView()
                Text("Generating preview...")
                    .font(AppTheme.Typography.caption)
                    .foregroundStyle(.secondary)
            } else {
                Image(systemName: "rectangle.split.2x1")
                    .font(.system(size: 24, weight: .light))
                    .foregroundStyle(.tertiary)
                Text("Generate a fast single-page / 1.5s preview to compare quality and estimated output size before converting.")
                    .font(AppTheme.Typography.caption)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 420)
                Button(action: onGenerateOrRefresh) {
                    Label("Generate Preview", systemImage: "sparkles.rectangle.stack")
                        .lineLimit(1)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.regular)
                .disabled(!hasInputFile)
                .fixedSize(horizontal: true, vertical: false)
                .modifier(OptionalAccessibilityIdentifier(id: triggerAccessibilityIdentifier))
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, AppTheme.Spacing.lg)
        .padding(.vertical, AppTheme.Spacing.lg)
    }

    // MARK: - Interactive Split-Slider Canvas

    private func splitCanvas(result: PreConversionPreviewService.LivePreviewComparisonResult) -> some View {
        GeometryReader { geo in
            let clamped = BeforeAfterComparisonMath.clampSplitRatio(splitRatio)
            let dividerX = geo.size.width * CGFloat(clamped)

            ZStack {
                Image(decorative: result.beforeImage, scale: 1.0)
                    .resizable()
                    .scaledToFit()
                    .frame(width: geo.size.width, height: geo.size.height)
                    .mask(alignment: .leading) {
                        Rectangle()
                            .frame(width: max(0, dividerX), height: geo.size.height)
                    }

                Image(decorative: result.afterImage, scale: 1.0)
                    .resizable()
                    .scaledToFit()
                    .frame(width: geo.size.width, height: geo.size.height)
                    .mask(alignment: .trailing) {
                        Rectangle()
                            .frame(width: max(0, geo.size.width - dividerX), height: geo.size.height)
                    }

                // Vertical Divider & Circular Handle
                HStack(spacing: 0) {
                    Spacer()
                        .frame(width: max(0, dividerX - 1))
                    Rectangle()
                        .fill(Color.white.opacity(0.95))
                        .frame(width: 2)
                        .shadow(color: Color.black.opacity(0.35), radius: 2, x: 0, y: 0)
                        .overlay {
                            Circle()
                                .fill(AppTheme.Colors.accent)
                                .frame(width: 26, height: 26)
                                .overlay {
                                    Circle()
                                        .strokeBorder(Color.white.opacity(0.9), lineWidth: 1.5)
                                }
                                .overlay {
                                    Image(systemName: "arrow.left.and.right")
                                        .font(.caption2.bold())
                                        .foregroundStyle(.white)
                                }
                                .shadow(color: Color.black.opacity(0.25), radius: 3, x: 0, y: 1)
                        }
                    Spacer(minLength: 0)
                }
                .allowsHitTesting(false)

                // Corner Material Pills
                VStack {
                    HStack {
                        cornerPill("Original")
                        Spacer()
                        cornerPill("Preview")
                    }
                    .padding(AppTheme.Spacing.sm)
                    Spacer()
                }
                .allowsHitTesting(false)
            }
            .coordinateSpace(name: "liveSplitCompareCanvas")
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0, coordinateSpace: .named("liveSplitCompareCanvas"))
                    .onChanged { value in
                        let width = max(1, geo.size.width)
                        splitRatio = BeforeAfterComparisonMath.clampSplitRatio(Double(value.location.x / width))
                    }
            )
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Before and after comparison slider")
            .accessibilityValue("\(Int((clamped * 100).rounded())) percent")
            .accessibilityHint("Drag left or right to compare original and compressed preview")
            .accessibilityAdjustableAction { direction in
                switch direction {
                case .increment:
                    splitRatio = BeforeAfterComparisonMath.clampSplitRatio(clamped + 0.1)
                case .decrement:
                    splitRatio = BeforeAfterComparisonMath.clampSplitRatio(clamped - 0.1)
                @unknown default:
                    break
                }
            }
        }
    }

    private func cornerPill(_ label: LocalizedStringKey) -> some View {
        Text(label)
            .font(AppTheme.Typography.badge)
            .padding(.horizontal, AppTheme.Spacing.sm)
            .padding(.vertical, AppTheme.Spacing.xs)
            .background(.regularMaterial, in: Capsule())
            .overlay(
                Capsule()
                    .strokeBorder(AppTheme.Colors.cardBorder, lineWidth: 1)
            )
            .shadow(color: Color.black.opacity(0.12), radius: 3, y: 1)
    }
}

extension LiveSplitCompareSliderView where ExtraControls == EmptyView {
    init(
        title: LocalizedStringKey,
        preview: PreConversionPreviewService.LivePreviewComparisonResult?,
        isLoading: Bool,
        errorMessage: String?,
        hasInputFile: Bool,
        accentBadge: String? = nil,
        triggerAccessibilityIdentifier: String? = nil,
        onGenerateOrRefresh: @escaping () -> Void,
        onCancel: @escaping () -> Void
    ) {
        self.init(
            title: title,
            preview: preview,
            isLoading: isLoading,
            errorMessage: errorMessage,
            hasInputFile: hasInputFile,
            accentBadge: accentBadge,
            triggerAccessibilityIdentifier: triggerAccessibilityIdentifier,
            onGenerateOrRefresh: onGenerateOrRefresh,
            onCancel: onCancel,
            extraControls: { EmptyView() }
        )
    }
}

private struct OptionalAccessibilityIdentifier: ViewModifier {
    let id: String?

    func body(content: Content) -> some View {
        if let id {
            content.accessibilityIdentifier(id)
        } else {
            content
        }
    }
}
