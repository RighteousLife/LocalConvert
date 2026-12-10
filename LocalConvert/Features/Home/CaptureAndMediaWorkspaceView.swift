import SwiftUI
import UniformTypeIdentifiers

/// Main-pane Capture & Media workspace opened directly from the left sidebar.
struct CaptureAndMediaWorkspaceView: View {
    @EnvironmentObject var appState: AppState
    @ObservedObject private var voiceRecorder = QuickVoiceRecorderService.shared
    @State private var isDropTargeted = false
    @State private var showScreenshotFramingSheet = false
    @State private var clipboardSeedImage: CGImage? = nil

    private let columns = [
        GridItem(.adaptive(minimum: 270), spacing: AppTheme.Spacing.md, alignment: .top)
    ]

    var body: some View {
        VStack(spacing: 0) {
            headerBar
            AppDivider()

            ScrollView {
                LazyVGrid(columns: columns, alignment: .leading, spacing: AppTheme.Spacing.md) {
                    mediaViewerCard
                    screenCaptureCard
                    screenshotFramingCard
                    screenOCRCard
                    voiceMemoCard
                }
                .frame(maxWidth: AppTheme.Layout.readableWorkspaceMaxWidth, alignment: .leading)
                .padding(AppTheme.Spacing.lg)
                .frame(maxWidth: .infinity, alignment: .center)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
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

    private var headerBar: some View {
        HStack(spacing: AppTheme.Spacing.md) {
            Image(systemName: "camera.viewfinder")
                .font(AppTheme.Typography.sectionHeader)
                .foregroundStyle(AppTheme.Colors.accent)
                .frame(width: 28, height: 28)
                .background(AppTheme.Colors.accentTint, in: RoundedRectangle(cornerRadius: AppTheme.Radius.sm))
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 2) {
                Text("Capture & Media")
                    .font(AppTheme.Typography.pageTitle)
                    .lineLimit(1)

                Text("Open Media Viewer, capture screen to markup or OCR, or record a voice memo — 100% offline.")
                    .font(AppTheme.Typography.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Spacer(minLength: 0)
        }
        .frame(maxWidth: AppTheme.Layout.readableWorkspaceMaxWidth, alignment: .leading)
        .padding(.horizontal, AppTheme.Spacing.lg)
        .padding(.vertical, AppTheme.Spacing.headerBarVerticalPadding)
        .frame(maxWidth: .infinity, alignment: .center)
        .background(AppTheme.Colors.subtleSurface)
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
