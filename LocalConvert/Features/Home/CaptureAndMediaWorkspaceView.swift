import SwiftUI
import UniformTypeIdentifiers

/// Main-pane Capture & Media workspace opened directly from the left sidebar.
struct CaptureAndMediaWorkspaceView: View {
    private enum CaptureGridTier: Equatable {
        case singleColumn
        case primaryPlusTwoByTwo
        case threePlusTwo

        static func forWidth(_ width: CGFloat) -> CaptureGridTier {
            if width >= 860 { return .threePlusTwo }
            if width >= 580 { return .primaryPlusTwoByTwo }
            return .singleColumn
        }
    }

    @EnvironmentObject var appState: AppState
    @Environment(\.isWindowTransitioning) private var isWindowTransitioning
    @ObservedObject private var voiceRecorder = QuickVoiceRecorderService.shared
    @State private var isDropTargeted = false
    @State private var showScreenshotFramingSheet = false
    @State private var clipboardSeedImage: CGImage? = nil
    @State private var gridTier: CaptureGridTier = .primaryPlusTwoByTwo
    @State private var pendingGridTier: CaptureGridTier? = nil

    var body: some View {
        VStack(spacing: 0) {
            headerBar

            ScrollView {
                balancedCardGrid
                    .frame(maxWidth: AppTheme.Layout.readableWorkspaceMaxWidth, alignment: .leading)
                    .padding(AppTheme.Spacing.lg)
                    .frame(maxWidth: .infinity, alignment: .center)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .onGeometryChange(for: CaptureGridTier.self) { CaptureGridTier.forWidth($0.size.width) } action: { tier in
                if isWindowTransitioning {
                    pendingGridTier = tier
                    return
                }
                if gridTier != tier {
                    gridTier = tier
                }
            }
            .onChange(of: isWindowTransitioning) { _, transitioning in
                if !transitioning, let pending = pendingGridTier {
                    pendingGridTier = nil
                    if gridTier != pending {
                        var transaction = Transaction()
                        transaction.animation = nil
                        withTransaction(transaction) {
                            gridTier = pending
                        }
                    }
                }
            }
        }
        .sheet(isPresented: $showScreenshotFramingSheet) {
            ScreenshotFramingSheetView(
                initialCGImage: clipboardSeedImage,
                onDismiss: { showScreenshotFramingSheet = false }
            )
        }
        .appWorkspaceSurface()
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("workspace.captureAndMedia")
    }

    @ViewBuilder
    private var balancedCardGrid: some View {
        switch gridTier {
        case .threePlusTwo:
            VStack(alignment: .leading, spacing: AppTheme.Spacing.md) {
                HStack(alignment: .top, spacing: AppTheme.Spacing.md) {
                    mediaViewerCard
                    screenCaptureCard
                    screenshotFramingCard
                }
                HStack(alignment: .top, spacing: AppTheme.Spacing.md) {
                    screenOCRCard
                    voiceMemoCard
                }
            }
        case .primaryPlusTwoByTwo:
            VStack(alignment: .leading, spacing: AppTheme.Spacing.md) {
                mediaViewerCard
                HStack(alignment: .top, spacing: AppTheme.Spacing.md) {
                    screenCaptureCard
                    screenshotFramingCard
                }
                HStack(alignment: .top, spacing: AppTheme.Spacing.md) {
                    screenOCRCard
                    voiceMemoCard
                }
            }
        case .singleColumn:
            VStack(alignment: .leading, spacing: AppTheme.Spacing.md) {
                mediaViewerCard
                screenCaptureCard
                screenshotFramingCard
                screenOCRCard
                voiceMemoCard
            }
        }
    }

    private var headerBar: some View {
        AppWorkspaceHeader(
            maxContentWidth: AppTheme.Layout.readableWorkspaceMaxWidth,
            showsDivider: true
        ) {
            HStack(spacing: AppTheme.Spacing.sm) {
                Image(systemName: "camera.viewfinder")
                    .font(AppTheme.Typography.sectionHeader)
                    .foregroundStyle(AppTheme.Colors.accent)
                    .accessibilityHidden(true)

                Text("Open Media Viewer, capture screen to markup or OCR, or record a voice memo — 100% offline.")
                    .font(AppTheme.Typography.rowSubtitle)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)

                Spacer(minLength: 0)
            }
        }
    }

    private var mediaViewerCard: some View {
        workspaceCard(
            icon: "photo.on.rectangle.angled",
            title: String(localized: "Media Viewer"),
            subtitle: String(localized: "Inspect images, PDFs, audio, and video — or drop any supported file onto this card to annotate locally.")
        ) {
            Button {
                appState.openMediaViewerEmpty()
            } label: {
                Label("Open Media Viewer...", systemImage: "photo.on.rectangle.angled")
                    .lineLimit(1)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.small)
            .fixedSize(horizontal: true, vertical: false)
            .accessibilityIdentifier("captureWorkspace.openMediaViewer")
        }
        .overlay {
            if isDropTargeted {
                RoundedRectangle(cornerRadius: AppTheme.Radius.cardCornerRadius)
                    .strokeBorder(AppTheme.Colors.accent, style: StrokeStyle(lineWidth: 2, dash: [5, 3]))
            }
        }
        .onDrop(of: [.fileURL], isTargeted: $isDropTargeted) { providers in
            handleDroppedMediaProviders(providers)
        }
    }

    private var screenCaptureCard: some View {
        workspaceCard(
            icon: "camera.viewfinder",
            title: String(localized: "Capture Screen to Markup"),
            subtitle: String(localized: "Take a screenshot with an optional timer and open it immediately in Media Viewer.")
        ) {
            HStack(spacing: AppTheme.Spacing.xs) {
                Button("Instant") {
                    triggerScreenCapture(delay: .instant)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)

                Button("3s Timer") {
                    triggerScreenCapture(delay: .threeSeconds)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)

                Button("5s Timer") {
                    triggerScreenCapture(delay: .fiveSeconds)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
            }
            .accessibilityIdentifier("captureWorkspace.screenCaptureButtons")
        }
    }

    private var screenshotFramingCard: some View {
        workspaceCard(
            icon: "sparkles.rectangle.stack",
            title: String(localized: "Shareable Screenshot Frame"),
            subtitle: String(localized: "Place a screenshot on a gradient backdrop with rounded corners, soft shadow, and window bezel.")
        ) {
            Button {
                clipboardSeedImage = ScreenshotFramingService.loadClipboardCGImage()
                showScreenshotFramingSheet = true
            } label: {
                Label("Frame Screenshot...", systemImage: "sparkles.rectangle.stack")
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .accessibilityIdentifier("captureWorkspace.frameScreenshotButton")
        }
    }

    private var screenOCRCard: some View {
        workspaceCard(
            icon: "text.viewfinder",
            title: String(localized: "Capture Screen Text (OCR)"),
            subtitle: String(localized: "Recognize text on screen locally with Apple Vision and copy to clipboard.")
        ) {
            Button {
                ScreenTextOCRService.shared.triggerCaptureFromUI(appState: appState)
            } label: {
                Label("Capture Screen Text (OCR)", systemImage: "text.viewfinder")
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .accessibilityIdentifier("captureWorkspace.screenOCRButton")
        }
    }

    private var voiceMemoCard: some View {
        workspaceCard(
            icon: voiceRecorder.isRecording ? "stop.circle.fill" : "mic.fill",
            iconTint: voiceRecorder.isRecording ? AppTheme.Colors.error : AppTheme.Colors.accent,
            title: String(localized: "Voice Memo Recorder"),
            subtitle: String(localized: "Record an on-device .m4a voice memo and queue it for conversion or transcription.")
        ) {
            HStack(spacing: AppTheme.Spacing.sm) {
                Button {
                    QuickVoiceRecorderService.shared.toggleRecording(into: appState)
                } label: {
                    Label(
                        voiceRecorder.isRecording ? String(localized: "Stop Voice Memo Recording") : String(localized: "Record Voice Memo"),
                        systemImage: voiceRecorder.isRecording ? "stop.circle.fill" : "mic.fill"
                    )
                }
                .buttonStyle(.borderedProminent)
                .tint(voiceRecorder.isRecording ? AppTheme.Colors.error : nil)
                .controlSize(.small)
                .accessibilityIdentifier("captureWorkspace.voiceMemoButton")

                if voiceRecorder.isRecording {
                    AppStatusBadge(text: String(localized: "Recording"), tint: AppTheme.Colors.error)
                }
            }
        }
    }

    private func workspaceCard<Footer: View>(
        icon: String,
        iconTint: Color = AppTheme.Colors.accent,
        title: String,
        subtitle: String,
        @ViewBuilder footer: () -> Footer
    ) -> some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.sm) {
            HStack(spacing: AppTheme.Spacing.sm) {
                Image(systemName: icon)
                    .font(AppTheme.Typography.sectionHeader)
                    .foregroundStyle(iconTint)
                    .frame(width: 24, height: 24)
                    .background(iconTint.opacity(0.14), in: RoundedRectangle(cornerRadius: AppTheme.Radius.sm, style: .continuous))

                Text(title)
                    .font(AppTheme.Typography.cardTitle)
                    .lineLimit(1)
            }

            Text(subtitle)
                .font(AppTheme.Typography.caption)
                .foregroundStyle(.secondary)
                .lineLimit(3)
                .fixedSize(horizontal: false, vertical: true)

            Spacer(minLength: 0)

            footer()
        }
        .frame(maxWidth: .infinity, minHeight: 146, maxHeight: .infinity, alignment: .topLeading)
        .padding(AppTheme.Spacing.cardInnerPadding)
        .background(AppTheme.Colors.cardBackground, in: RoundedRectangle(cornerRadius: AppTheme.Radius.cardCornerRadius, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: AppTheme.Radius.cardCornerRadius, style: .continuous)
                .strokeBorder(AppTheme.Colors.cardBorder, lineWidth: 1)
        )
    }

    private func triggerScreenCapture(delay: ScreenCaptureDelay) {
        Task { @MainActor in
            do {
                _ = try await ScreenCaptureService.shared.captureToMediaViewer(delay: delay, appState: appState)
            } catch {
                appState.showError(
                    title: String(localized: "Screen Capture Failed"),
                    message: error.localizedDescription
                )
            }
        }
    }

    private func handleDroppedMediaProviders(_ providers: [NSItemProvider]) -> Bool {
        let matching = providers.filter { $0.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) }
        guard !matching.isEmpty else { return false }

        for provider in matching {
            provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                let rawURL: URL? = {
                    if let data = item as? Data {
                        return URL(dataRepresentation: data, relativeTo: nil)
                    }
                    if let url = item as? URL {
                        return url
                    }
                    return nil
                }()
                guard let fileURL = rawURL else { return }
                Task { @MainActor in
                    appState.openInMediaViewer(fileURL)
                }
            }
        }
        return true
    }
}
