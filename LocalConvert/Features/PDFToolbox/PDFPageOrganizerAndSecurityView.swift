import SwiftUI
import PDFKit
import AppKit
import UniformTypeIdentifiers

struct PDFPageOrganizerAndSecurityView: View {
    @EnvironmentObject private var appState: AppState

    let selectedFiles: [DroppedFile]
    @Binding var password: String

    enum PowerToolSection: String, CaseIterable, Identifiable {
        case organizer = "Organizer"
        case redact = "Redact"
        case signature = "Signature"
        case stampFlatten = "Stamp & Flatten"
        case security = "Lock / Unlock"

        var id: String { rawValue }
    }

    @State private var activeSection: PowerToolSection = .organizer
    @State private var isProcessing: Bool = false
    @State private var statusMessage: String? = nil
    @State private var errorMessage: String? = nil
    @State private var lastOutputURL: URL? = nil

    // 1. Page Organizer State
    @State private var thumbnails: [PDFPowerThumbnailItem] = []
    @State private var isLoadingThumbnails: Bool = false
    @State private var pageSpecs: [PDFPowerPageSpec] = []
    @State private var selectedSpecIDs: Set<UUID> = []

    // 2. True Destructive Redaction State
    @State private var redactPageIndex: Int = 0
    @State private var redactRegions: [PDFPowerRedactionRegion] = []
    @State private var redactSearchTermsInput: String = ""
    @State private var redactDragStartNorm: CGPoint? = nil
    @State private var redactDragCurrentNorm: CGPoint? = nil
    @State private var showingRedactionConfirmation: Bool = false
    @State private var pendingRedactionFile: DroppedFile? = nil

    // 3. Signature Canvas & Image Placement State
    enum SignatureSourceMode: String, CaseIterable, Identifiable {
        case draw = "Draw Signature"
        case image = "Image Signature"
        var id: String { rawValue }
    }

    @State private var signatureSourceMode: SignatureSourceMode = .draw
    @State private var signatureStrokes: [[CGPoint]] = []
    @State private var activeSignatureStroke: [CGPoint] = []
    @State private var signaturePageIndex: Int = 0
    @State private var signatureColorHex: String = "#0A2463"
    @State private var signatureLineWidth: Double = 2.5
    @State private var signatureNormalizedRect: CGRect = SignaturePlacementPreset.bottomRight.normalizedRect
    @State private var signatureDragStartRect: CGRect? = nil
    @State private var signatureResizeStartRect: CGRect? = nil
    @State private var importedSignatureData: Data? = nil
    @State private var importedSignatureFilename: String? = nil
    @State private var knockoutWhiteBackground: Bool = true
    @State private var preparedSignatureCGImage: CGImage? = nil
    @State private var signatureImagePrepGeneration: Int = 0

    enum SignaturePlacementPreset: String, CaseIterable, Identifiable {
        case bottomRight = "Bottom Right"
        case bottomLeft = "Bottom Left"
        case center = "Center"
        var id: String { rawValue }

        var normalizedRect: CGRect {
            switch self {
            case .bottomRight: return CGRect(x: 0.62, y: 0.80, width: 0.30, height: 0.12)
            case .bottomLeft: return CGRect(x: 0.08, y: 0.80, width: 0.30, height: 0.12)
            case .center: return CGRect(x: 0.32, y: 0.44, width: 0.36, height: 0.14)
            }
        }
    }

    // 4. Stamp & Flatten State
    @State private var pageNumberPosition: PDFPageNumberPosition = .bottomCenter
    @State private var pageNumberFormat: PDFPageNumberFormat = .pageOfTotal
    @State private var pageNumberFontSize: Double = 11.0
    @State private var watermarkText: String = "CONFIDENTIAL"
    @State private var watermarkOpacity: Double = 0.25
    @State private var watermarkAngle: Double = -45.0

    // 5. Security State
    @State private var newUserPassword: String = ""
    @State private var newOwnerPassword: String = ""
    @State private var decryptPassword: String = ""

    private var activeFile: DroppedFile? {
        selectedFiles.count == 1 ? selectedFiles.first : nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.md) {
            if selectedFiles.count != 1 {
                AppInfoBanner(
                    style: .info,
                    message: String(localized: "Select a single PDF above to organize pages, redact, sign, flatten, stamp, or lock/unlock.")
                )
            } else if let file = activeFile {
                ViewThatFits(in: .horizontal) {
                    AppSegmentedBar(
                        "",
                        selection: $activeSection,
                        accessibilityIdentifier: "pdfPowerTools.sectionPicker"
                    ) {
                        ForEach(PowerToolSection.allCases) { section in
                            Text(LocalizedStringKey(section.rawValue)).tag(section)
                        }
                    }

                    PDFFlowLayout(horizontalSpacing: 6, verticalSpacing: 6) {
                        ForEach(PowerToolSection.allCases) { section in
                            let isSelected = activeSection == section
                            Button {
                                activeSection = section
                            } label: {
                                Text(LocalizedStringKey(section.rawValue))
                                    .font(AppTheme.Typography.caption)
                                    .lineLimit(1)
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                            .tint(isSelected ? AppTheme.Colors.accent : .secondary)
                            .fixedSize(horizontal: true, vertical: false)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityElement(children: .contain)
                    .accessibilityIdentifier("pdfPowerTools.sectionPicker")
                }

                if let errorMessage {
                    AppInfoBanner(style: .error, message: errorMessage)
                } else if let statusMessage {
                    AppInfoBanner(
                        style: .success,
                        message: statusMessage,
                        actionTitle: lastOutputURL != nil ? String(localized: "Reveal") : nil,
                        onAction: lastOutputURL.map { url in
                            { NSWorkspace.shared.activateFileViewerSelecting([url]) }
                        }
                    )
                }

                switch activeSection {
                case .organizer:
                    organizerPanel(for: file)
                case .redact:
                    redactionPanel(for: file)
                case .signature:
                    signaturePanel(for: file)
                case .stampFlatten:
                    stampAndFlattenPanel(for: file)
                case .security:
                    securityPanel(for: file)
                }
            }
        }
        .task(id: "\(activeFile?.url.path ?? "")|\(password)") {
            await reloadThumbnailsForActiveFile()
        }
        .onChange(of: activeFile?.id) { _, _ in
            selectedSpecIDs.removeAll()
            redactRegions.removeAll()
            redactPageIndex = 0
            signaturePageIndex = 0
            signatureDragStartRect = nil
            signatureResizeStartRect = nil
            statusMessage = nil
            errorMessage = nil
            lastOutputURL = nil
        }
    }

    // MARK: - 1. Organizer Panel

    @ViewBuilder
    private func organizerPanel(for file: DroppedFile) -> some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.sm) {
            PDFFlowLayout(horizontalSpacing: AppTheme.Spacing.xs, verticalSpacing: AppTheme.Spacing.xs) {
                Button { moveSelectedSpec(offset: -1) } label: {
                    Label("Move Left", systemImage: "arrow.left")
                }
                .fixedSize(horizontal: true, vertical: false)
                .disabled(selectedSpecIDs.isEmpty || isProcessing)

                Button { moveSelectedSpec(offset: 1) } label: {
                    Label("Move Right", systemImage: "arrow.right")
                }
                .fixedSize(horizontal: true, vertical: false)
                .disabled(selectedSpecIDs.isEmpty || isProcessing)

                Button { rotateSelectedSpecs(delta: 270) } label: {
                    Label("Rotate 90° CCW", systemImage: "rotate.left")
                }
                .fixedSize(horizontal: true, vertical: false)
                .disabled(pageSpecs.isEmpty || isProcessing)

                Button { rotateSelectedSpecs(delta: 90) } label: {
                    Label("Rotate 90° CW", systemImage: "rotate.right")
                }
                .fixedSize(horizontal: true, vertical: false)
                .disabled(pageSpecs.isEmpty || isProcessing)

                Button(role: .destructive) { deleteSelectedSpecs() } label: {
                    Label("Delete", systemImage: "trash")
                }
                .fixedSize(horizontal: true, vertical: false)
                .disabled(selectedSpecIDs.isEmpty || selectedSpecIDs.count >= pageSpecs.count || isProcessing)

                Button {
                    runExtractSelected(from: file)
                } label: {
                    Label("Extract Selected", systemImage: "doc.badge.plus")
                }
                .fixedSize(horizontal: true, vertical: false)
                .disabled(selectedSpecIDs.isEmpty || isProcessing)

                Button {
                    runSaveOrganized(from: file)
                } label: {
                    Label("Save Organized PDF", systemImage: "square.and.arrow.down")
                }
                .buttonStyle(.borderedProminent)
                .fixedSize(horizontal: true, vertical: false)
                .disabled(pageSpecs.isEmpty || isProcessing)
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .frame(maxWidth: .infinity, alignment: .leading)

            if pageSpecs.isEmpty {
                AppCard(title: String(localized: "Pages"), icon: "square.grid.2x2") {
                    Text("Unlock or load the PDF to inspect page thumbnails.")
                        .font(AppTheme.Typography.caption)
                        .foregroundStyle(.secondary)
                }
            } else {
                LazyVGrid(
                    columns: [GridItem(.adaptive(minimum: 110, maximum: 136), spacing: AppTheme.Spacing.sm)],
                    spacing: AppTheme.Spacing.sm
                ) {
                    ForEach(Array(pageSpecs.enumerated()), id: \.element.id) { idx, spec in
                        organizerThumbnailTile(displayNumber: idx + 1, spec: spec)
                    }
                }
                .padding(AppTheme.Spacing.sm)
                .background(AppTheme.Colors.subtleSurface)
                .clipShape(RoundedRectangle(cornerRadius: AppTheme.Radius.md))
                .overlay(
                    RoundedRectangle(cornerRadius: AppTheme.Radius.md)
                        .strokeBorder(AppTheme.Colors.cardBorder, lineWidth: 1)
                )
            }
        }
    }

    @ViewBuilder
    private func organizerThumbnailTile(displayNumber: Int, spec: PDFPowerPageSpec) -> some View {
        let isSelected = selectedSpecIDs.contains(spec.id)
        let item = thumbnails.first(where: { $0.sourcePageIndex == spec.sourcePageIndex })

        Button {
            if selectedSpecIDs.contains(spec.id) {
                selectedSpecIDs.remove(spec.id)
            } else {
                selectedSpecIDs.insert(spec.id)
            }
        } label: {
            VStack(spacing: 4) {
                ZStack(alignment: .topTrailing) {
                    Group {
                        if let item {
                            Image(nsImage: NSImage(cgImage: item.cgImage, size: NSSize(width: item.cgImage.width, height: item.cgImage.height)))
                                .resizable()
                                .scaledToFit()
                                .rotationEffect(.degrees(Double(spec.rotationDeltaDegrees)))
                        } else {
                            RoundedRectangle(cornerRadius: 4)
                                .fill(Color.secondary.opacity(0.12))
                        }
                    }
                    .frame(width: 96, height: 120)
                    .background(Color.white)
                    .clipShape(RoundedRectangle(cornerRadius: 4))
                    .overlay(
                        RoundedRectangle(cornerRadius: 4)
                            .strokeBorder(isSelected ? AppTheme.Colors.accent : AppTheme.Colors.cardBorder, lineWidth: isSelected ? 2 : 1)
                    )

                    if spec.rotationDeltaDegrees != 0 {
                        Text("\(spec.rotationDeltaDegrees)°")
                            .font(AppTheme.Typography.badgeLabel)
                            .padding(.horizontal, 4)
                            .padding(.vertical, 1)
                            .background(AppTheme.Colors.warning)
                            .foregroundStyle(.white)
                            .clipShape(Capsule())
                            .padding(4)
                    }
                }

                Text("Page \(displayNumber)")
                    .font(AppTheme.Typography.caption)
                    .foregroundStyle(isSelected ? AppTheme.Colors.accent : .primary)
            }
            .padding(4)
            .background(isSelected ? AppTheme.Colors.accentTint : Color.clear)
            .clipShape(RoundedRectangle(cornerRadius: AppTheme.Radius.sm))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(String(localized: "Page \(displayNumber)"))
    }

    // MARK: - 2. True Destructive Redaction Panel

    @ViewBuilder
    private func redactionPanel(for file: DroppedFile) -> some View {
        let totalPages = max(1, thumbnails.count)
        let currentThumb = thumbnails.first(where: { $0.sourcePageIndex == redactPageIndex })

        ViewThatFits(in: .horizontal) {
            HStack(alignment: .top, spacing: AppTheme.Spacing.md) {
                redactCanvasColumn(totalPages: totalPages, currentThumb: currentThumb)
                    .frame(minWidth: 210, maxWidth: .infinity)
                redactControlsColumn(file: file)
                    .frame(minWidth: 210, maxWidth: 240)
            }
            VStack(alignment: .leading, spacing: AppTheme.Spacing.md) {
                redactCanvasColumn(totalPages: totalPages, currentThumb: currentThumb)
                redactControlsColumn(file: file)
            }
        }
    }

    @ViewBuilder
    private func redactCanvasColumn(totalPages: Int, currentThumb: PDFPowerThumbnailItem?) -> some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.xs) {
            ViewThatFits(in: .horizontal) {
                HStack {
                    redactPageNavControls(totalPages: totalPages)
                    Spacer(minLength: AppTheme.Spacing.sm)
                    Text("Drag to mark solid redaction bars")
                        .font(AppTheme.Typography.rowSubtitle)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                VStack(alignment: .leading, spacing: AppTheme.Spacing.xxs) {
                    redactPageNavControls(totalPages: totalPages)
                    Text("Drag to mark solid redaction bars")
                        .font(AppTheme.Typography.rowSubtitle)
                        .foregroundStyle(.secondary)
                }
            }

            GeometryReader { geo in
                let pageAspect: CGFloat = {
                    guard let t = currentThumb, t.uprightSize.height > 0 else { return 612.0 / 792.0 }
                    return t.uprightSize.width / t.uprightSize.height
                }()
                let fitW = max(80, min(geo.size.width, geo.size.height * pageAspect))
                let fitH = max(80, fitW / max(0.1, pageAspect))

                ZStack(alignment: .topLeading) {
                    if let t = currentThumb {
                        Image(nsImage: NSImage(cgImage: t.cgImage, size: NSSize(width: t.cgImage.width, height: t.cgImage.height)))
                            .resizable()
                            .frame(width: fitW, height: fitH)
                            .background(Color.white)
                    } else {
                        Rectangle()
                            .fill(Color.secondary.opacity(0.1))
                            .frame(width: fitW, height: fitH)
                    }

                    ForEach(redactRegions.filter { $0.pageIndex == redactPageIndex }) { reg in
                        Rectangle()
                            .fill(Color.black.opacity(0.75))
                            .overlay(Rectangle().stroke(Color.red, lineWidth: 1))
                            .frame(width: reg.rect.width * fitW, height: reg.rect.height * fitH)
                            .offset(x: reg.rect.origin.x * fitW, y: reg.rect.origin.y * fitH)
                    }

                    if let start = redactDragStartNorm, let end = redactDragCurrentNorm {
                        let minX = min(start.x, end.x) * fitW
                        let maxX = max(start.x, end.x) * fitW
                        let minY = min(start.y, end.y) * fitH
                        let maxY = max(start.y, end.y) * fitH
                        Rectangle()
                            .fill(Color.black.opacity(0.45))
                            .overlay(Rectangle().stroke(Color.red, lineWidth: 1.5))
                            .frame(width: max(2, maxX - minX), height: max(2, maxY - minY))
                            .offset(x: minX, y: minY)
                    }
                }
                .frame(width: fitW, height: fitH)
                .clipShape(RoundedRectangle(cornerRadius: AppTheme.Radius.sm))
                .overlay(RoundedRectangle(cornerRadius: AppTheme.Radius.sm).strokeBorder(AppTheme.Colors.cardBorder, lineWidth: 1))
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 4)
                        .onChanged { val in
                            guard fitW > 10, fitH > 10 else { return }
                            redactDragStartNorm = CGPoint(
                                x: min(1, max(0, val.startLocation.x / fitW)),
                                y: min(1, max(0, val.startLocation.y / fitH))
                            )
                            redactDragCurrentNorm = CGPoint(
                                x: min(1, max(0, val.location.x / fitW)),
                                y: min(1, max(0, val.location.y / fitH))
                            )
                        }
                        .onEnded { val in
                            defer { redactDragStartNorm = nil; redactDragCurrentNorm = nil }
                            guard fitW > 10, fitH > 10 else { return }
                            let sx = min(1, max(0, val.startLocation.x / fitW))
                            let sy = min(1, max(0, val.startLocation.y / fitH))
                            let cx = min(1, max(0, val.location.x / fitW))
                            let cy = min(1, max(0, val.location.y / fitH))
                            let rect = CGRect(x: min(sx, cx), y: min(sy, cy), width: abs(cx - sx), height: abs(cy - sy))
                            guard rect.width >= 0.015, rect.height >= 0.015 else { return }
                            redactRegions.append(PDFPowerRedactionRegion(pageIndex: redactPageIndex, normalizedTopLeftRect: rect))
                        }
                )
            }
            .frame(minHeight: 200, maxHeight: 260)
            .padding(AppTheme.Spacing.xs)
            .background(AppTheme.Colors.subtleSurface)
            .clipShape(RoundedRectangle(cornerRadius: AppTheme.Radius.md))
            .overlay(
                RoundedRectangle(cornerRadius: AppTheme.Radius.md)
                    .strokeBorder(AppTheme.Colors.cardBorder, lineWidth: 1)
            )
        }
    }

    @ViewBuilder
    private func redactPageNavControls(totalPages: Int) -> some View {
        HStack(spacing: AppTheme.Spacing.xs) {
            Button {
                if redactPageIndex > 0 { redactPageIndex -= 1 }
            } label: {
                Image(systemName: "chevron.left")
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .disabled(redactPageIndex <= 0)
            .help(String(localized: "Previous page"))
            .accessibilityLabel(String(localized: "Previous page"))

            Text("Page \(redactPageIndex + 1) / \(totalPages)")
                .font(AppTheme.Typography.monoCaption)
                .fixedSize(horizontal: true, vertical: false)

            Button {
                if redactPageIndex + 1 < totalPages { redactPageIndex += 1 }
            } label: {
                Image(systemName: "chevron.right")
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .disabled(redactPageIndex + 1 >= totalPages)
            .help(String(localized: "Next page"))
            .accessibilityLabel(String(localized: "Next page"))
        }
    }

    @ViewBuilder
    private func redactControlsColumn(file: DroppedFile) -> some View {
        AppCard(title: String(localized: "True Destructive Redaction"), icon: "eye.slash.fill") {
            VStack(alignment: .leading, spacing: AppTheme.Spacing.sm) {
                Text("Redacted pages are rasterized with solid bars so underlying text cannot be recovered.")
                    .font(AppTheme.Typography.rowSubtitle)
                    .foregroundStyle(.secondary)

                TextField("Terms to purge (comma-separated)", text: $redactSearchTermsInput)
                    .textFieldStyle(.roundedBorder)

                HStack {
                    Text("\(redactRegions.count) box(es) marked")
                        .font(AppTheme.Typography.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("Clear") {
                        redactRegions.removeAll()
                        redactSearchTermsInput = ""
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(redactRegions.isEmpty && redactSearchTermsInput.isEmpty)
                }

                Button {
                    pendingRedactionFile = file
                    showingRedactionConfirmation = true
                } label: {
                    Label("Apply True Redaction", systemImage: "eye.slash.fill")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .tint(.red)
                .disabled((redactRegions.isEmpty && redactSearchTermsInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty) || isProcessing)
                .alert("Confirm Permanent Redaction", isPresented: $showingRedactionConfirmation) {
                    Button("Cancel", role: .cancel) {
                        pendingRedactionFile = nil
                    }
                    Button("Permanently Redact to New PDF", role: .destructive) {
                        if let targetFile = pendingRedactionFile {
                            runTrueRedaction(on: targetFile)
                        }
                        pendingRedactionFile = nil
                    }
                } message: {
                    Text("All underlying text, hidden layers, pixels, and intersecting annotations inside \(redactRegions.count) region(s) and specified search terms will be permanently stripped from the new output PDF. Your original PDF will not be modified.")
                }
            }
        }
    }

    // MARK: - 3. Signature Canvas & Image Stamp Panel

    @ViewBuilder
    private func signaturePanel(for file: DroppedFile) -> some View {
        let totalPages = max(1, thumbnails.count)
        let currentThumb = thumbnails.first(where: { $0.sourcePageIndex == signaturePageIndex })

        ViewThatFits(in: .horizontal) {
            HStack(alignment: .top, spacing: AppTheme.Spacing.md) {
                signaturePlacementPreviewColumn(totalPages: totalPages, currentThumb: currentThumb)
                    .frame(minWidth: 220, maxWidth: .infinity)
                signatureControlsColumn(file: file)
                    .frame(minWidth: 230, maxWidth: 270)
            }
            VStack(alignment: .leading, spacing: AppTheme.Spacing.md) {
                signaturePlacementPreviewColumn(totalPages: totalPages, currentThumb: currentThumb)
                signatureControlsColumn(file: file)
            }
        }
        .onChange(of: knockoutWhiteBackground) { _, _ in
            reprocessImportedSignatureImage()
        }
    }

    @ViewBuilder
    private func signaturePlacementPreviewColumn(totalPages: Int, currentThumb: PDFPowerThumbnailItem?) -> some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.xs) {
            HStack(spacing: AppTheme.Spacing.xs) {
                Button {
                    if signaturePageIndex > 0 { signaturePageIndex -= 1 }
                } label: {
                    Image(systemName: "chevron.left")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(signaturePageIndex <= 0)
                .help(String(localized: "Previous page"))
                .accessibilityLabel(String(localized: "Previous page"))

                Text("Page \(signaturePageIndex + 1) / \(totalPages)")
                    .font(AppTheme.Typography.monoCaption)

                Button {
                    if signaturePageIndex + 1 < totalPages { signaturePageIndex += 1 }
                } label: {
                    Image(systemName: "chevron.right")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(signaturePageIndex + 1 >= totalPages)
                .help(String(localized: "Next page"))
                .accessibilityLabel(String(localized: "Next page"))

                Spacer(minLength: 4)

                Text("Drag to place • Corner to resize")
                    .font(AppTheme.Typography.rowSubtitle)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }

            GeometryReader { geo in
                let pageAspect: CGFloat = {
                    guard let t = currentThumb, t.uprightSize.height > 0 else { return 612.0 / 792.0 }
                    return t.uprightSize.width / t.uprightSize.height
                }()
                let fitW = max(80, min(geo.size.width, geo.size.height * pageAspect))
                let fitH = max(80, fitW / max(0.1, pageAspect))
                let boxW = max(16, signatureNormalizedRect.width * fitW)
                let boxH = max(12, signatureNormalizedRect.height * fitH)
                let boxX = signatureNormalizedRect.origin.x * fitW
                let boxY = signatureNormalizedRect.origin.y * fitH

                ZStack(alignment: .topLeading) {
                    if let t = currentThumb {
                        Image(nsImage: NSImage(cgImage: t.cgImage, size: NSSize(width: t.cgImage.width, height: t.cgImage.height)))
                            .resizable()
                            .frame(width: fitW, height: fitH)
                            .background(Color.white)
                    } else {
                        ZStack {
                            Rectangle()
                                .fill(Color.secondary.opacity(0.1))
                            VStack(spacing: 6) {
                                if isLoadingThumbnails {
                                    ProgressView()
                                        .controlSize(.small)
                                    Text("Loading page preview...")
                                        .font(AppTheme.Typography.rowSubtitle)
                                        .foregroundStyle(.secondary)
                                } else {
                                    Image(systemName: "doc.richtext")
                                        .font(.title3)
                                        .foregroundStyle(.secondary)
                                    Text("Unlock or load the PDF to inspect page thumbnails.")
                                        .font(AppTheme.Typography.rowSubtitle)
                                        .foregroundStyle(.secondary)
                                        .multilineTextAlignment(.center)
                                        .padding(.horizontal, 12)
                                }
                            }
                        }
                        .frame(width: fitW, height: fitH)
                    }

                    signaturePreviewOverlayBox(
                        fitW: fitW,
                        fitH: fitH,
                        boxW: boxW,
                        boxH: boxH,
                        uprightPageWidth: currentThumb?.uprightSize.width ?? 612.0
                    )
                    .offset(x: boxX, y: boxY)
                }
                .frame(width: fitW, height: fitH)
                .clipShape(RoundedRectangle(cornerRadius: AppTheme.Radius.sm))
                .overlay(
                    RoundedRectangle(cornerRadius: AppTheme.Radius.sm)
                        .strokeBorder(AppTheme.Colors.cardBorder, lineWidth: 1)
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
            }
            .frame(minHeight: 200, maxHeight: 250)
            .padding(AppTheme.Spacing.xs)
            .background(AppTheme.Colors.subtleSurface)
            .clipShape(RoundedRectangle(cornerRadius: AppTheme.Radius.md))
            .overlay(
                RoundedRectangle(cornerRadius: AppTheme.Radius.md)
                    .strokeBorder(AppTheme.Colors.cardBorder, lineWidth: 1)
            )

            HStack(spacing: AppTheme.Spacing.sm) {
                Text("Size")
                    .font(AppTheme.Typography.caption)
                    .foregroundStyle(.secondary)
                Slider(value: signatureWidthBinding, in: 0.08...0.65)
                    .accessibilityIdentifier("pdf.signature.scale")
                Text("\(Int((signatureNormalizedRect.width * 100).rounded()))%")
                    .font(AppTheme.Typography.monoCaption)
                    .foregroundStyle(.secondary)
                    .frame(minWidth: 36, alignment: .trailing)
            }

            ViewThatFits(in: .horizontal) {
                HStack(spacing: AppTheme.Spacing.xs) {
                    Text("Placement")
                        .font(AppTheme.Typography.caption)
                        .foregroundStyle(.secondary)
                    Spacer(minLength: 4)
                    signaturePresetButtons
                }
                VStack(alignment: .leading, spacing: AppTheme.Spacing.xs) {
                    Text("Placement")
                        .font(AppTheme.Typography.caption)
                        .foregroundStyle(.secondary)
                    signaturePresetButtons
                }
            }
        }
    }

    @ViewBuilder
    private func signaturePreviewOverlayBox(
        fitW: CGFloat,
        fitH: CGFloat,
        boxW: CGFloat,
        boxH: CGFloat,
        uprightPageWidth: CGFloat
    ) -> some View {
        let previewStrokeScale = fitW / max(1.0, uprightPageWidth)

        ZStack(alignment: .topLeading) {
            RoundedRectangle(cornerRadius: 2)
                .fill(AppTheme.Colors.accent.opacity(0.06))

            Group {
                switch signatureSourceMode {
                case .draw:
                    let allStrokes = signatureStrokes + (activeSignatureStroke.isEmpty ? [] : [activeSignatureStroke])
                    if allStrokes.isEmpty {
                        Text("Signature")
                            .font(AppTheme.Typography.badgeLabel)
                            .foregroundStyle(AppTheme.Colors.accent.opacity(0.85))
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    } else {
                        Canvas { ctx, size in
                            let inkColor = Self.signatureColor(fromHex: signatureColorHex)
                            let scaledWidth = max(1.0, signatureLineWidth * previewStrokeScale)
                            for stroke in allStrokes where !stroke.isEmpty {
                                var path = Path()
                                let first = CGPoint(x: stroke[0].x * size.width, y: stroke[0].y * size.height)
                                path.move(to: first)
                                for pt in stroke.dropFirst() {
                                    path.addLine(to: CGPoint(x: pt.x * size.width, y: pt.y * size.height))
                                }
                                ctx.stroke(
                                    path,
                                    with: .color(inkColor),
                                    style: StrokeStyle(lineWidth: scaledWidth, lineCap: .round, lineJoin: .round)
                                )
                            }
                        }
                    }
                case .image:
                    if let cgImg = preparedSignatureCGImage {
                        Image(nsImage: NSImage(cgImage: cgImg, size: NSSize(width: cgImg.width, height: cgImg.height)))
                            .resizable()
                            .scaledToFit()
                            .frame(width: boxW, height: boxH)
                    } else {
                        Text("Image Signature")
                            .font(AppTheme.Typography.badgeLabel)
                            .foregroundStyle(AppTheme.Colors.accent.opacity(0.85))
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                }
            }
            .frame(width: boxW, height: boxH)

            RoundedRectangle(cornerRadius: 2)
                .strokeBorder(AppTheme.Colors.accent, style: StrokeStyle(lineWidth: 1.5, dash: [4, 3]))
                .frame(width: boxW, height: boxH)
                .allowsHitTesting(false)

            // Move hit area covering box body
            Color.clear
                .frame(width: boxW, height: boxH)
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 2)
                        .onChanged { val in
                            guard fitW > 10, fitH > 10 else { return }
                            if signatureDragStartRect == nil {
                                signatureDragStartRect = signatureNormalizedRect
                            }
                            guard let startRect = signatureDragStartRect else { return }
                            let dxNorm = val.translation.width / fitW
                            let dyNorm = val.translation.height / fitH
                            let clampedX = max(0.0, min(1.0 - startRect.width, startRect.minX + dxNorm))
                            let clampedY = max(0.0, min(1.0 - startRect.height, startRect.minY + dyNorm))
                            signatureNormalizedRect = CGRect(
                                x: clampedX,
                                y: clampedY,
                                width: startRect.width,
                                height: startRect.height
                            )
                        }
                        .onEnded { _ in
                            signatureDragStartRect = nil
                        }
                )

            // Bottom-right resize handle (stays inside box bounds so edge placement remains resizable)
            ZStack {
                Circle()
                    .fill(AppTheme.Colors.accent)
                    .frame(width: 10, height: 10)
                    .overlay(Circle().stroke(Color.white, lineWidth: 1.5))
            }
            .frame(width: 20, height: 20)
            .contentShape(Rectangle())
            .offset(x: max(0, boxW - 14), y: max(0, boxH - 14))
            .accessibilityIdentifier("pdf.signature.resizeHandle")
            .highPriorityGesture(
                DragGesture(minimumDistance: 1)
                    .onChanged { val in
                        guard fitW > 10, fitH > 10 else { return }
                        if signatureResizeStartRect == nil {
                            signatureResizeStartRect = signatureNormalizedRect
                        }
                        guard let startRect = signatureResizeStartRect else { return }
                        let startAspect = max(0.2, startRect.width / max(0.02, startRect.height))
                        let dxNorm = val.translation.width / fitW
                        let dyNorm = val.translation.height / fitH
                        let proposedFromX = startRect.width + dxNorm
                        let proposedFromY = (startRect.height + dyNorm) * startAspect
                        let rawW = abs(dxNorm) >= abs(dyNorm) ? proposedFromX : proposedFromY
                        let maxWByX = max(0.08, 1.0 - startRect.minX)
                        let maxWByY = max(0.08, (1.0 - startRect.minY) * startAspect)
                        let clampedW = max(0.08, min(0.85, min(maxWByX, maxWByY, rawW)))
                        let clampedH = max(0.03, min(1.0 - startRect.minY, clampedW / startAspect))
                        signatureNormalizedRect = CGRect(
                            x: startRect.minX,
                            y: startRect.minY,
                            width: clampedW,
                            height: clampedH
                        )
                    }
                    .onEnded { _ in
                        signatureResizeStartRect = nil
                    }
            )
        }
        .frame(width: boxW, height: boxH)
    }

    private var signaturePresetButtons: some View {
        HStack(spacing: AppTheme.Spacing.xs) {
            ForEach(SignaturePlacementPreset.allCases) { preset in
                Button {
                    applySignaturePreset(preset)
                } label: {
                    Text(LocalizedStringKey(preset.rawValue))
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
        }
    }

    @ViewBuilder
    private func signatureControlsColumn(file: DroppedFile) -> some View {
        AppCard(title: String(localized: "Signature"), icon: "signature") {
            VStack(alignment: .leading, spacing: AppTheme.Spacing.sm) {
                AppSegmentedBar("", selection: $signatureSourceMode, controlSize: .small) {
                    ForEach(SignatureSourceMode.allCases) { mode in
                        Text(LocalizedStringKey(mode.rawValue)).tag(mode)
                    }
                }

                switch signatureSourceMode {
                case .draw:
                    drawSignatureControls
                case .image:
                    imageSignatureControls
                }

                Button {
                    runStampSignature(on: file)
                } label: {
                    Label("Stamp Signature to PDF", systemImage: "signature")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .disabled(!canApplySignature || isProcessing)
            }
        }
    }

    @ViewBuilder
    private var drawSignatureControls: some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.xs) {
            GeometryReader { geo in
                let w = max(1, geo.size.width)
                let h = max(1, geo.size.height)

                Canvas { ctx, size in
                    let strokeColor = Self.signatureColor(fromHex: signatureColorHex)
                    let allStrokes = signatureStrokes + (activeSignatureStroke.isEmpty ? [] : [activeSignatureStroke])
                    for stroke in allStrokes where !stroke.isEmpty {
                        var path = Path()
                        let first = CGPoint(x: stroke[0].x * size.width, y: stroke[0].y * size.height)
                        path.move(to: first)
                        for pt in stroke.dropFirst() {
                            path.addLine(to: CGPoint(x: pt.x * size.width, y: pt.y * size.height))
                        }
                        ctx.stroke(
                            path,
                            with: .color(strokeColor),
                            style: StrokeStyle(lineWidth: signatureLineWidth, lineCap: .round, lineJoin: .round)
                        )
                    }
                }
                .background(Color.white)
                .clipShape(RoundedRectangle(cornerRadius: AppTheme.Radius.sm))
                .overlay(
                    RoundedRectangle(cornerRadius: AppTheme.Radius.sm)
                        .strokeBorder(AppTheme.Colors.cardBorder, lineWidth: 1)
                )
                .overlay(alignment: .bottomLeading) {
                    if signatureStrokes.isEmpty && activeSignatureStroke.isEmpty {
                        Text("Sign here using trackpad or mouse")
                            .font(AppTheme.Typography.rowSubtitle)
                            .foregroundStyle(Color.black.opacity(0.45))
                            .padding(6)
                            .allowsHitTesting(false)
                    }
                }
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { val in
                            let nx = min(1, max(0, val.location.x / w))
                            let ny = min(1, max(0, val.location.y / h))
                            activeSignatureStroke.append(CGPoint(x: nx, y: ny))
                        }
                        .onEnded { _ in
                            if !activeSignatureStroke.isEmpty {
                                signatureStrokes.append(activeSignatureStroke)
                                activeSignatureStroke.removeAll()
                            }
                        }
                )
            }
            .frame(height: 112)

            HStack(spacing: AppTheme.Spacing.xs) {
                Text("Color")
                    .font(AppTheme.Typography.caption)
                    .foregroundStyle(.secondary)

                ForEach(["#0A2463", "#111827", "#1D4ED8", "#991B1B"], id: \.self) { hex in
                    Button {
                        signatureColorHex = hex
                    } label: {
                        Circle()
                            .fill(Self.signatureColor(fromHex: hex))
                            .frame(width: 15, height: 15)
                            .overlay(
                                Circle().stroke(
                                    signatureColorHex == hex ? AppTheme.Colors.accent : Color.secondary.opacity(0.35),
                                    lineWidth: signatureColorHex == hex ? 2 : 0.75
                                )
                            )
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(String(localized: "Select color \(hex)"))
                    .help(String(localized: "Select color \(hex)"))
                }

                ColorPicker("", selection: signatureColorBinding, supportsOpacity: false)
                    .labelsHidden()

                Spacer(minLength: 4)

                Button("Clear Pad") {
                    signatureStrokes.removeAll()
                    activeSignatureStroke.removeAll()
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(signatureStrokes.isEmpty && activeSignatureStroke.isEmpty)
            }

            HStack(spacing: AppTheme.Spacing.xs) {
                Text("Stroke Width: \(String(format: "%.1f", signatureLineWidth)) pt")
                    .font(AppTheme.Typography.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Slider(value: $signatureLineWidth, in: 1.0...6.0, step: 0.5)
            }
        }
    }

    @ViewBuilder
    private var imageSignatureControls: some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.xs) {
            ZStack {
                signatureCheckerboardBackground
                if let cgImg = preparedSignatureCGImage {
                    Image(nsImage: NSImage(cgImage: cgImg, size: NSSize(width: cgImg.width, height: cgImg.height)))
                        .resizable()
                        .scaledToFit()
                        .padding(6)
                } else {
                    VStack(spacing: 4) {
                        Image(systemName: "signature")
                            .font(.title3)
                            .foregroundStyle(.secondary)
                        Text("PNG, HEIC, TIFF, JPEG, WebP")
                            .font(AppTheme.Typography.rowSubtitle)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .frame(height: 96)
            .clipShape(RoundedRectangle(cornerRadius: AppTheme.Radius.sm))
            .overlay(
                RoundedRectangle(cornerRadius: AppTheme.Radius.sm)
                    .strokeBorder(AppTheme.Colors.cardBorder, lineWidth: 1)
            )

            if let filename = importedSignatureFilename {
                Text(filename)
                    .font(AppTheme.Typography.rowSubtitle)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }

            Toggle("Remove white background", isOn: $knockoutWhiteBackground)
                .toggleStyle(.checkbox)
                .controlSize(.small)
                .font(AppTheme.Typography.caption)

            ViewThatFits(in: .horizontal) {
                HStack(spacing: AppTheme.Spacing.xs) {
                    Button {
                        importSignatureImage()
                    } label: {
                        Label("Import Signature Image...", systemImage: "photo.badge.plus")
                            .lineLimit(1)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .accessibilityIdentifier("pdf.signature.importImage")

                    Spacer(minLength: 4)

                    Button("Clear Image") {
                        clearImportedSignatureImage()
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(importedSignatureData == nil)
                }

                VStack(alignment: .leading, spacing: AppTheme.Spacing.xs) {
                    Button {
                        importSignatureImage()
                    } label: {
                        Label("Import Signature Image...", systemImage: "photo.badge.plus")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .accessibilityIdentifier("pdf.signature.importImage")

                    Button("Clear Image") {
                        clearImportedSignatureImage()
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .frame(maxWidth: .infinity)
                    .disabled(importedSignatureData == nil)
                }
            }
        }
    }

    private var signatureCheckerboardBackground: some View {
        Canvas { ctx, size in
            let tile: CGFloat = 8
            ctx.fill(Path(CGRect(origin: .zero, size: size)), with: .color(Color.white))
            let cols = Int(ceil(size.width / tile))
            let rows = Int(ceil(size.height / tile))
            for r in 0..<rows {
                for c in 0..<cols where (r + c).isMultiple(of: 2) {
                    ctx.fill(
                        Path(CGRect(x: CGFloat(c) * tile, y: CGFloat(r) * tile, width: tile, height: tile)),
                        with: .color(Color.black.opacity(0.06))
                    )
                }
            }
        }
    }

    private var canApplySignature: Bool {
        switch signatureSourceMode {
        case .draw:
            return !signatureStrokes.isEmpty
        case .image:
            return importedSignatureData != nil && preparedSignatureCGImage != nil
        }
    }

    private var signatureWidthBinding: Binding<Double> {
        Binding(
            get: { Double(signatureNormalizedRect.width) },
            set: { newWidthDouble in
                let newW = CGFloat(max(0.08, min(0.65, newWidthDouble)))
                let currentAspect = max(0.2, signatureNormalizedRect.width / max(0.02, signatureNormalizedRect.height))
                let newH = max(0.03, min(0.85, newW / currentAspect))
                let clampedX = max(0.0, min(1.0 - newW, signatureNormalizedRect.minX))
                let clampedY = max(0.0, min(1.0 - newH, signatureNormalizedRect.minY))
                signatureNormalizedRect = CGRect(x: clampedX, y: clampedY, width: newW, height: newH)
            }
        )
    }

    private var signatureColorBinding: Binding<Color> {
        Binding(
            get: { Self.signatureColor(fromHex: signatureColorHex) },
            set: { newColor in
                signatureColorHex = Self.hexString(from: newColor)
            }
        )
    }

    private func applySignaturePreset(_ preset: SignaturePlacementPreset) {
        var target = preset.normalizedRect
        if signatureSourceMode == .image, let cgImg = preparedSignatureCGImage {
            target = adaptedSignatureRect(baseRect: target, for: cgImg)
        }
        signatureNormalizedRect = target
    }

    private func adaptedSignatureRect(baseRect: CGRect, for cgImage: CGImage) -> CGRect {
        let thumbSize = thumbnails.first(where: { $0.sourcePageIndex == signaturePageIndex })?.uprightSize
            ?? CGSize(width: 612, height: 792)
        let pageAspect = max(0.1, thumbSize.width / max(1.0, thumbSize.height))
        let imgAspect = max(0.15, CGFloat(cgImage.width) / CGFloat(max(1, cgImage.height)))
        let normW = max(0.08, min(0.65, baseRect.width))
        let normH = max(0.04, min(0.55, (normW * pageAspect) / imgAspect))
        let clampedX = max(0.0, min(1.0 - normW, baseRect.minX))
        let clampedY = max(0.0, min(1.0 - normH, baseRect.minY))
        return CGRect(x: clampedX, y: clampedY, width: normW, height: normH)
    }

    private func clearImportedSignatureImage() {
        signatureImagePrepGeneration += 1
        importedSignatureData = nil
        importedSignatureFilename = nil
        preparedSignatureCGImage = nil
    }

    private func importSignatureImage() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.png, .heic, .tiff, .jpeg, .webP]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        guard panel.runModal() == .OK, let url = panel.url else { return }

        let knockout = knockoutWhiteBackground
        signatureImagePrepGeneration += 1
        let generation = signatureImagePrepGeneration
        errorMessage = nil

        Task {
            let result = await Self.loadAndPrepareSignatureImage(at: url, knockoutWhiteBackground: knockout)
            guard generation == signatureImagePrepGeneration else { return }
            switch result {
            case let .success((data, cgImage)):
                importedSignatureData = data
                importedSignatureFilename = url.lastPathComponent
                preparedSignatureCGImage = cgImage
                signatureNormalizedRect = adaptedSignatureRect(baseRect: signatureNormalizedRect, for: cgImage)
            case let .failure(err):
                errorMessage = err.localizedDescription
            }
        }
    }

    private func reprocessImportedSignatureImage() {
        guard let data = importedSignatureData else {
            preparedSignatureCGImage = nil
            return
        }
        let knockout = knockoutWhiteBackground
        signatureImagePrepGeneration += 1
        let generation = signatureImagePrepGeneration

        Task {
            let cgImage = await Self.prepareSignatureCGImageAsync(from: data, knockoutWhiteBackground: knockout)
            guard generation == signatureImagePrepGeneration else { return }
            if let cgImage {
                preparedSignatureCGImage = cgImage
            }
        }
    }

    private nonisolated static func loadAndPrepareSignatureImage(
        at url: URL,
        knockoutWhiteBackground: Bool
    ) async -> Result<(Data, CGImage), Error> {
        let fileSize = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.int64Value ?? 0
        guard fileSize > 0, fileSize <= 50 * 1024 * 1024 else {
            return .failure(ConversionError.invalidInput("Selected image file is empty or exceeds the 50 MB limit."))
        }
        guard let data = try? Data(contentsOf: url),
              let cgImage = PDFPowerToolsEngine.prepareSignatureCGImage(
                from: data,
                knockoutWhiteBackground: knockoutWhiteBackground
              ) else {
            return .failure(ConversionError.invalidInput("Unable to decode the selected signature image."))
        }
        return .success((data, cgImage))
    }

    private nonisolated static func prepareSignatureCGImageAsync(
        from data: Data,
        knockoutWhiteBackground: Bool
    ) async -> CGImage? {
        PDFPowerToolsEngine.prepareSignatureCGImage(
            from: data,
            knockoutWhiteBackground: knockoutWhiteBackground
        )
    }

    private static func signatureColor(fromHex hex: String) -> Color {
        let cleaned = hex.trimmingCharacters(in: CharacterSet.alphanumerics.inverted)
        guard cleaned.count == 6, let value = UInt64(cleaned, radix: 16) else {
            return Color(nsColor: NSColor(red: 0.04, green: 0.14, blue: 0.39, alpha: 1.0))
        }
        let r = Double((value >> 16) & 0xFF) / 255.0
        let g = Double((value >> 8) & 0xFF) / 255.0
        let b = Double(value & 0xFF) / 255.0
        return Color(red: r, green: g, blue: b)
    }

    private static func hexString(from color: Color) -> String {
        let nsColor = NSColor(color).usingColorSpace(.sRGB) ?? NSColor(red: 0.04, green: 0.14, blue: 0.39, alpha: 1.0)
        let r = max(0, min(255, Int((nsColor.redComponent * 255.0).rounded())))
        let g = max(0, min(255, Int((nsColor.greenComponent * 255.0).rounded())))
        let b = max(0, min(255, Int((nsColor.blueComponent * 255.0).rounded())))
        return String(format: "#%02X%02X%02X", r, g, b)
    }

    // MARK: - 4. Stamp & Flatten Panel

    @ViewBuilder
    private func stampAndFlattenPanel(for file: DroppedFile) -> some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.md) {
            AppCard(title: String(localized: "Flatten PDF Annotations & Forms"), icon: "square.stack.3d.down.right") {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: AppTheme.Spacing.sm) {
                        Text("Permanently bakes interactive annotations and AcroForm widgets into static page graphics.")
                            .font(AppTheme.Typography.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                        Spacer()
                        flattenActionButton(for: file)
                    }

                    VStack(alignment: .leading, spacing: AppTheme.Spacing.xs) {
                        Text("Permanently bakes interactive annotations and AcroForm widgets into static page graphics.")
                            .font(AppTheme.Typography.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(3)
                            .fixedSize(horizontal: false, vertical: true)
                        HStack {
                            Spacer(minLength: 0)
                            flattenActionButton(for: file)
                        }
                    }
                }
            }

            AppCard(title: String(localized: "Page Numbers (1 / N)"), icon: "number") {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: AppTheme.Spacing.md) {
                        Picker("Position", selection: $pageNumberPosition) {
                            ForEach(PDFPageNumberPosition.allCases) { pos in
                                Text(LocalizedStringKey(pos.rawValue)).tag(pos)
                            }
                        }
                        .frame(width: 185)

                        Picker("Format", selection: $pageNumberFormat) {
                            ForEach(PDFPageNumberFormat.allCases) { fmt in
                                Text(LocalizedStringKey(fmt.rawValue)).tag(fmt)
                            }
                        }
                        .frame(width: 160)

                        Spacer()

                        addPageNumbersButton(for: file)
                    }

                    VStack(alignment: .leading, spacing: AppTheme.Spacing.xs) {
                        Picker("Position", selection: $pageNumberPosition) {
                            ForEach(PDFPageNumberPosition.allCases) { pos in
                                Text(LocalizedStringKey(pos.rawValue)).tag(pos)
                            }
                        }
                        .frame(maxWidth: AppTheme.Layout.settingsPickerWidth)
                        Picker("Format", selection: $pageNumberFormat) {
                            ForEach(PDFPageNumberFormat.allCases) { fmt in
                                Text(LocalizedStringKey(fmt.rawValue)).tag(fmt)
                            }
                        }
                        .frame(maxWidth: AppTheme.Layout.settingsPickerWidth)
                        HStack {
                            Spacer(minLength: 0)
                            addPageNumbersButton(for: file)
                        }
                    }
                }
            }

            AppCard(title: String(localized: "Diagonal Translucent Watermark"), icon: "textformat.alt") {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: AppTheme.Spacing.md) {
                        TextField("Watermark text", text: $watermarkText)
                            .textFieldStyle(.roundedBorder)
                            .frame(minWidth: 140, maxWidth: 200)

                        Text("Opacity \(Int((watermarkOpacity * 100).rounded()))%")
                            .font(AppTheme.Typography.monoCaption)
                            .foregroundStyle(.secondary)
                        Slider(value: $watermarkOpacity, in: 0.1...0.75, step: 0.05)
                            .frame(maxWidth: 120)

                        Spacer()

                        Button {
                            runAddWatermark(on: file)
                        } label: {
                            Label("Apply Watermark", systemImage: "sparkles")
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .fixedSize(horizontal: true, vertical: false)
                        .disabled(watermarkText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || isProcessing)
                    }

                    VStack(alignment: .leading, spacing: AppTheme.Spacing.xs) {
                        TextField("Watermark text", text: $watermarkText)
                            .textFieldStyle(.roundedBorder)
                        HStack(spacing: AppTheme.Spacing.sm) {
                            Text("Opacity \(Int((watermarkOpacity * 100).rounded()))%")
                                .font(AppTheme.Typography.monoCaption)
                                .foregroundStyle(.secondary)
                            Slider(value: $watermarkOpacity, in: 0.1...0.75, step: 0.05)
                            Button {
                                runAddWatermark(on: file)
                            } label: {
                                Label("Apply Watermark", systemImage: "sparkles")
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                            .fixedSize(horizontal: true, vertical: false)
                            .disabled(watermarkText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || isProcessing)
                        }
                    }
                }
            }
        }
    }

    // MARK: - 5. Lock / Unlock Panel

    @ViewBuilder
    private func securityPanel(for file: DroppedFile) -> some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.md) {
            AppCard(title: String(localized: "Encrypt PDF with Password"), icon: "lock.fill") {
                VStack(alignment: .leading, spacing: AppTheme.Spacing.sm) {
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: AppTheme.Spacing.md) {
                            SecureField("User / Open Password", text: $newUserPassword)
                                .textFieldStyle(.roundedBorder)
                            SecureField("Owner / Permissions Password", text: $newOwnerPassword)
                                .textFieldStyle(.roundedBorder)
                        }
                        VStack(spacing: AppTheme.Spacing.xs) {
                            SecureField("User / Open Password", text: $newUserPassword)
                                .textFieldStyle(.roundedBorder)
                            SecureField("Owner / Permissions Password", text: $newOwnerPassword)
                                .textFieldStyle(.roundedBorder)
                        }
                    }
                    HStack {
                        Spacer()
                        Button {
                            runEncryptPDF(on: file)
                        } label: {
                            Label("Encrypt to New PDF", systemImage: "lock.fill")
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                        .fixedSize(horizontal: true, vertical: false)
                        .disabled((newUserPassword.isEmpty && newOwnerPassword.isEmpty) || isProcessing)
                    }
                }
            }

            AppCard(title: String(localized: "Unlock / Decrypt PDF"), icon: "lock.open.fill") {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: AppTheme.Spacing.md) {
                        SecureField("Current PDF Password", text: $decryptPassword)
                            .textFieldStyle(.roundedBorder)
                            .frame(maxWidth: 280)
                        Spacer(minLength: AppTheme.Spacing.sm)
                        unlockPDFButton(for: file)
                    }

                    VStack(alignment: .leading, spacing: AppTheme.Spacing.xs) {
                        SecureField("Current PDF Password", text: $decryptPassword)
                            .textFieldStyle(.roundedBorder)
                        HStack {
                            Spacer(minLength: 0)
                            unlockPDFButton(for: file)
                        }
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func flattenActionButton(for file: DroppedFile) -> some View {
        Button {
            runFlattenPDF(on: file)
        } label: {
            Label("Flatten PDF", systemImage: "square.stack.3d.down.right")
        }
        .buttonStyle(.borderedProminent)
        .controlSize(.small)
        .fixedSize(horizontal: true, vertical: false)
        .disabled(isProcessing)
    }

    @ViewBuilder
    private func addPageNumbersButton(for file: DroppedFile) -> some View {
        Button {
            runAddPageNumbers(on: file)
        } label: {
            Label("Add Page Numbers", systemImage: "number")
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
        .fixedSize(horizontal: true, vertical: false)
        .disabled(isProcessing)
    }

    @ViewBuilder
    private func unlockPDFButton(for file: DroppedFile) -> some View {
        Button {
            runDecryptPDF(on: file)
        } label: {
            Label("Unlock to New PDF", systemImage: "lock.open.fill")
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
        .fixedSize(horizontal: true, vertical: false)
        .disabled(isProcessing)
    }

    // MARK: - Organizer Mutations

    private func reloadThumbnailsForActiveFile() async {
        guard let file = activeFile else {
            thumbnails = []
            pageSpecs = []
            isLoadingThumbnails = false
            return
        }
        isLoadingThumbnails = true
        defer { isLoadingThumbnails = false }
        let pwd = password.isEmpty ? nil : password
        do {
            let items = try await PDFPowerToolsEngine.renderThumbnails(url: file.url, maxDimension: 280, password: pwd)
            thumbnails = items
            pageSpecs = items.map { PDFPowerPageSpec(sourcePageIndex: $0.sourcePageIndex, rotationDeltaDegrees: 0) }
            let maxIndex = max(0, items.count - 1)
            if redactPageIndex > maxIndex { redactPageIndex = maxIndex }
            if signaturePageIndex > maxIndex { signaturePageIndex = maxIndex }
        } catch {
            thumbnails = []
            pageSpecs = []
        }
    }

    private func moveSelectedSpec(offset: Int) {
        let indices = pageSpecs.indices.filter { selectedSpecIDs.contains(pageSpecs[$0].id) }
        guard !indices.isEmpty else { return }
        if offset < 0 {
            for idx in indices where idx > 0 && !selectedSpecIDs.contains(pageSpecs[idx - 1].id) {
                pageSpecs.swapAt(idx, idx - 1)
            }
        } else {
            for idx in indices.reversed() where idx + 1 < pageSpecs.count && !selectedSpecIDs.contains(pageSpecs[idx + 1].id) {
                pageSpecs.swapAt(idx, idx + 1)
            }
        }
    }

    private func rotateSelectedSpecs(delta: Int) {
        let applyAll = selectedSpecIDs.isEmpty
        for idx in pageSpecs.indices where applyAll || selectedSpecIDs.contains(pageSpecs[idx].id) {
            pageSpecs[idx].rotationDeltaDegrees = PDFCoordinateGeometry.normalizedRotation(pageSpecs[idx].rotationDeltaDegrees + delta)
        }
    }

    private func deleteSelectedSpecs() {
        let remaining = pageSpecs.filter { !selectedSpecIDs.contains($0.id) }
        guard !remaining.isEmpty else { return }
        pageSpecs = remaining
        selectedSpecIDs.removeAll()
    }

    // MARK: - Execution Helpers

    private func reserveOutputURL(for inputURL: URL, suffix: String) throws -> URL {
        let outDir = OutputManager.resolveOutputDirectory(
            for: inputURL,
            preference: appState.outputLocation,
            customDirectory: appState.customOutputDirectory
        )
        try OutputReservationCoordinator.validateWritableDirectory(outDir)
        let baseName = FileFormat.baseNameByStrippingExtension(from: inputURL) + suffix
        return try OutputReservationCoordinator.reserveUniqueOutputURL(
            directory: outDir,
            baseName: baseName,
            extension: "pdf",
            sourceURL: inputURL,
            policy: .createUnique
        )
    }

    private func runSaveOrganized(from file: DroppedFile) {
        let specs = pageSpecs
        let pwd = password.isEmpty ? nil : password
        executePDFPowerTask(sourceFile: file, suffix: "_organized", operationLabel: String(localized: "Organized PDF")) { outURL in
            let res = try await PDFPowerToolsEngine.organizePages(inputURL: file.url, outputURL: outURL, specs: specs, password: pwd)
            return (res.outputURL, res.fileSize, String(localized: "Saved organized PDF (\(res.pageCount) pages)"))
        }
    }

    private func runExtractSelected(from file: DroppedFile) {
        let indices = pageSpecs.filter { selectedSpecIDs.contains($0.id) }.map(\.sourcePageIndex)
        let pwd = password.isEmpty ? nil : password
        executePDFPowerTask(sourceFile: file, suffix: "_extracted", operationLabel: String(localized: "Extract Pages")) { outURL in
            let res = try await PDFPowerToolsEngine.extractPages(inputURL: file.url, zeroBasedIndices: indices, outputURL: outURL, password: pwd)
            return (res.outputURL, res.fileSize, String(localized: "Extracted \(res.pageCount) page(s)"))
        }
    }

    private func runTrueRedaction(on file: DroppedFile) {
        let regions = redactRegions
        let terms = redactSearchTermsInput.split(separator: ",").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        let pwd = password.isEmpty ? nil : password
        executePDFPowerTask(sourceFile: file, suffix: "_redacted", operationLabel: String(localized: "True Redaction")) { outURL in
            let res = try await PDFPowerToolsEngine.applyTrueDestructiveRedaction(
                inputURL: file.url,
                outputURL: outURL,
                regions: regions,
                searchTerms: terms,
                password: pwd
            )
            return (res.outputURL, res.fileSize, String(localized: "Redacted \(res.redactedPageIndices.count) page(s) permanently"))
        }
    }

    private func runStampSignature(on file: DroppedFile) {
        let req: PDFSignatureStampRequest
        switch signatureSourceMode {
        case .draw:
            req = PDFSignatureStampRequest(
                pageIndex: signaturePageIndex,
                normalizedTopLeftRect: signatureNormalizedRect,
                strokes: signatureStrokes,
                strokeColorHex: signatureColorHex,
                lineWidth: CGFloat(signatureLineWidth)
            )
        case .image:
            guard let imageData = importedSignatureData else { return }
            req = PDFSignatureStampRequest(
                pageIndex: signaturePageIndex,
                normalizedTopLeftRect: signatureNormalizedRect,
                imageData: imageData,
                knockoutWhiteBackground: knockoutWhiteBackground
            )
        }
        let pwd = password.isEmpty ? nil : password
        executePDFPowerTask(sourceFile: file, suffix: "_signed", operationLabel: String(localized: "Signature Stamp")) { outURL in
            let res = try await PDFPowerToolsEngine.stampSignature(inputURL: file.url, outputURL: outURL, request: req, password: pwd)
            return (res.outputURL, res.fileSize, String(localized: "Stamped signature on page \(req.pageIndex + 1)"))
        }
    }

    private func runFlattenPDF(on file: DroppedFile) {
        let pwd = password.isEmpty ? nil : password
        executePDFPowerTask(sourceFile: file, suffix: "_flattened", operationLabel: String(localized: "Flatten PDF")) { outURL in
            let res = try await PDFPowerToolsEngine.flattenPDF(inputURL: file.url, outputURL: outURL, password: pwd)
            return (res.outputURL, res.fileSize, String(localized: "Flattened \(res.flattenedAnnotationCount) annotation(s)"))
        }
    }

    private func runAddPageNumbers(on file: DroppedFile) {
        let opts = PDFPageNumberingOptions(
            position: pageNumberPosition,
            format: pageNumberFormat,
            fontSize: CGFloat(pageNumberFontSize)
        )
        let pwd = password.isEmpty ? nil : password
        executePDFPowerTask(sourceFile: file, suffix: "_numbered", operationLabel: String(localized: "Page Numbers")) { outURL in
            let res = try await PDFPowerToolsEngine.addPageNumbers(inputURL: file.url, outputURL: outURL, options: opts, password: pwd)
            return (res.outputURL, res.fileSize, String(localized: "Added page numbers to \(res.pageCount) page(s)"))
        }
    }

    private func runAddWatermark(on file: DroppedFile) {
        let opts = PDFWatermarkOptions(
            text: watermarkText,
            opacity: watermarkOpacity,
            angleDegrees: watermarkAngle
        )
        let pwd = password.isEmpty ? nil : password
        executePDFPowerTask(sourceFile: file, suffix: "_watermarked", operationLabel: String(localized: "Watermark")) { outURL in
            let res = try await PDFPowerToolsEngine.addDiagonalWatermark(inputURL: file.url, outputURL: outURL, options: opts, password: pwd)
            return (res.outputURL, res.fileSize, String(localized: "Applied watermark to \(res.pageCount) page(s)"))
        }
    }

    private func runEncryptPDF(on file: DroppedFile) {
        let userPwd = newUserPassword
        let ownerPwd = newOwnerPassword
        let currentPwd = password.isEmpty ? nil : password
        newUserPassword = ""
        newOwnerPassword = ""
        executePDFPowerTask(sourceFile: file, suffix: "_encrypted", operationLabel: String(localized: "Encrypt PDF")) { outURL in
            let res = try await PDFPowerToolsEngine.encryptPDF(
                inputURL: file.url,
                outputURL: outURL,
                userPassword: userPwd,
                ownerPassword: ownerPwd,
                currentPassword: currentPwd
            )
            return (res.outputURL, res.fileSize, String(localized: "Encrypted PDF saved"))
        }
    }

    private func runDecryptPDF(on file: DroppedFile) {
        let pwd = decryptPassword.isEmpty ? password : decryptPassword
        decryptPassword = ""
        executePDFPowerTask(sourceFile: file, suffix: "_unlocked", operationLabel: String(localized: "Unlock PDF")) { outURL in
            let res = try await PDFPowerToolsEngine.decryptPDF(inputURL: file.url, outputURL: outURL, password: pwd)
            return (res.outputURL, res.fileSize, String(localized: "Unlocked PDF saved"))
        }
    }

    private func executePDFPowerTask(
        sourceFile: DroppedFile,
        suffix: String,
        operationLabel: String,
        work: @escaping @Sendable (URL) async throws -> (URL, Int64, String)
    ) {
        guard !isProcessing else { return }
        isProcessing = true
        errorMessage = nil
        statusMessage = nil
        lastOutputURL = nil

        let outURL: URL
        do {
            outURL = try reserveOutputURL(for: sourceFile.url, suffix: suffix)
        } catch {
            isProcessing = false
            errorMessage = error.localizedDescription
            return
        }

        Task {
            defer { OutputReservationCoordinator.releaseReservedOutputURL(outURL) }
            do {
                let (committedURL, fileSize, message) = try await work(outURL)
                await MainActor.run {
                    isProcessing = false
                    lastOutputURL = committedURL
                    statusMessage = message
                    if AppSettings.shared.saveConversionHistory {
                        appState.historyManager.addEntry(
                            ConversionHistoryItem(
                                inputFilename: sourceFile.url.lastPathComponent,
                                inputFormatName: FileFormat.pdf.displayName,
                                outputFilename: committedURL.lastPathComponent,
                                outputFormatName: FileFormat.pdf.displayName,
                                status: .completed,
                                inputSizeBytes: sourceFile.fileSize,
                                outputSizeBytes: fileSize,
                                presetName: operationLabel,
                                outputURLPath: committedURL.path,
                                inputURLPath: sourceFile.url.path,
                                source: .manual
                            )
                        )
                    }
                }
            } catch {
                await MainActor.run {
                    isProcessing = false
                    errorMessage = error.localizedDescription
                }
            }
        }
    }
}
