import SwiftUI
import AppKit
import ImageIO
import UniformTypeIdentifiers

// MARK: - Reusable Output File Drag-Out Support

enum OutputFileDragSupport: Sendable {
    /// Creates an `NSItemProvider` for dragging a completed output file to Finder, Mail, Slack, or other apps.
    /// Returns `nil` when `url` is missing or the file no longer exists on disk.
    static func makeItemProvider(for url: URL?) -> NSItemProvider? {
        guard let url else { return nil }
        let stdURL = url.standardizedFileURL
        guard FileManager.default.fileExists(atPath: stdURL.path) else { return nil }
        let provider = NSItemProvider(object: stdURL as NSURL)
        provider.suggestedName = stdURL.lastPathComponent
        return provider
    }
}

private struct DraggableOutputFileModifier: ViewModifier {
    let url: URL?

    func body(content: Content) -> some View {
        if let url, FileManager.default.fileExists(atPath: url.standardizedFileURL.path) {
            content.onDrag {
                OutputFileDragSupport.makeItemProvider(for: url) ?? NSItemProvider()
            }
        } else {
            content
        }
    }
}

extension View {
    /// Makes a completed output row or card draggable into Finder or other macOS apps when the file exists on disk.
    func draggableOutputFile(_ url: URL?) -> some View {
        modifier(DraggableOutputFileModifier(url: url))
    }
}

// MARK: - Inline File Size Savings Badge

struct FileSizeSavingsBadge: View {
    let inputBytes: Int64?
    let outputBytes: Int64?
    var compact: Bool = false

    /// Formats concise savings text like `"14.2 MB → 2.1 MB (-85%)"` (or `"-85%"` when `compact == true`).
    /// Returns `nil` unless `outputBytes > 0 && outputBytes < inputBytes`.
    static func formattedLabel(
        inputBytes: Int64?,
        outputBytes: Int64?,
        compact: Bool = false
    ) -> String? {
        guard let inputBytes, let outputBytes,
              inputBytes > 0, outputBytes > 0, outputBytes < inputBytes else {
            return nil
        }

        let savedBytes = inputBytes - outputBytes
        let pct = Int(((Double(savedBytes) / Double(inputBytes)) * 100.0).rounded())
        let pctText = pct > 0 ? "-\(pct)%" : "-<1%"

        if compact {
            return pctText
        }

        let beforeStr = ByteCountFormatter.string(fromByteCount: inputBytes, countStyle: .file)
        let afterStr = ByteCountFormatter.string(fromByteCount: outputBytes, countStyle: .file)
        return "\(beforeStr) → \(afterStr) (\(pctText))"
    }

    var body: some View {
        if let text = Self.formattedLabel(inputBytes: inputBytes, outputBytes: outputBytes, compact: compact) {
            let fullText = Self.formattedLabel(inputBytes: inputBytes, outputBytes: outputBytes, compact: false) ?? text
            HStack(spacing: 3) {
                Image(systemName: "arrow.down.right")
                    .font(.system(size: 9, weight: .semibold))
                Text(verbatim: text)
                    .font(AppTheme.Typography.badgeLabel)
                    .lineLimit(1)
            }
            .fixedSize(horizontal: true, vertical: false)
            .padding(.horizontal, 7)
            .padding(.vertical, 2.5)
            .background(AppTheme.Colors.successTint)
            .foregroundStyle(AppTheme.Colors.success)
            .clipShape(RoundedRectangle(cornerRadius: AppTheme.Radius.xs))
            .overlay(
                RoundedRectangle(cornerRadius: AppTheme.Radius.xs)
                    .strokeBorder(AppTheme.Colors.success.opacity(0.28), lineWidth: 0.75)
            )
            .help(fullText)
            .accessibilityLabel(String(localized: "Saved size: \(fullText)"))
        }
    }
}

// MARK: - Cumulative Space Saved Calculator & Stat Pill

enum CumulativeSavingsCalculator: Sendable {
    /// Aggregates cumulative positive bytes saved across completed history records strictly in memory (zero disk I/O).
    static func totalBytesSaved(in items: [ConversionHistoryItem]) -> Int64 {
        var total: Int64 = 0
        for item in items where item.status == .completed {
            guard let input = item.inputSizeBytes,
                  let output = item.outputSizeBytes,
                  input > 0, output > 0, output < input else {
                continue
            }
            total += (input - output)
        }
        return total
    }

    /// Formats a localized label like `"Total Saved: 1.8 GB"`, or `nil` when `bytes <= 0`.
    static func formattedTotalSaved(bytes: Int64) -> String? {
        guard bytes > 0 else { return nil }
        let formattedSize = ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
        return String(localized: "Total Saved: \(formattedSize)")
    }
}

struct TotalSpaceSavedPill: View {
    let savedBytes: Int64

    var body: some View {
        if let label = CumulativeSavingsCalculator.formattedTotalSaved(bytes: savedBytes) {
            HStack(spacing: 4) {
                Image(systemName: "arrow.down.circle.fill")
                    .font(.system(size: 10, weight: .semibold))
                Text(label)
                    .font(AppTheme.Typography.badgeLabel)
                    .lineLimit(1)
            }
            .fixedSize(horizontal: true, vertical: false)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(AppTheme.Colors.successTint)
            .foregroundStyle(AppTheme.Colors.success)
            .clipShape(Capsule())
            .overlay(
                Capsule()
                    .strokeBorder(AppTheme.Colors.success.opacity(0.28), lineWidth: 0.75)
            )
            .accessibilityLabel(label)
            .accessibilityIdentifier("stats.totalSpaceSaved")
        }
    }
}

// MARK: - Instant Lossless Remux Badge

struct InstantLosslessRemuxBadge: View {
    var compact: Bool = true

    var body: some View {
        HStack(spacing: 3) {
            Image(systemName: "bolt.fill")
                .font(.system(size: 9, weight: .semibold))
            Text("Instant Lossless Remux")
                .font(AppTheme.Typography.badgeLabel)
                .lineLimit(1)
        }
        .fixedSize(horizontal: true, vertical: false)
        .padding(.horizontal, compact ? 6 : 8)
        .padding(.vertical, compact ? 2 : 3)
        .background(AppTheme.Colors.successTint)
        .foregroundStyle(AppTheme.Colors.success)
        .clipShape(Capsule())
        .overlay(
            Capsule()
                .strokeBorder(AppTheme.Colors.success.opacity(0.28), lineWidth: 0.75)
        )
        .help(String(localized: "Compatible streams will be remuxed losslessly without re-encoding."))
        .accessibilityLabel(String(localized: "Instant Lossless Remux"))
        .accessibilityIdentifier("filerow.instantLosslessRemuxBadge")
    }
}

// MARK: - 1-Click Copy Completed Output to Clipboard

enum OutputClipboardCopyHelper: Sendable {
    static let supportedImageExtensions: Set<String> = [
        "png", "jpg", "jpeg", "webp", "heic", "tiff", "tif", "gif"
    ]

    static func isImageFile(_ url: URL) -> Bool {
        supportedImageExtensions.contains(url.pathExtension.lowercased())
    }

    /// Copies a completed output file to `pasteboard`.
    /// Always writes the file URL so Finder/Mail/Slack/Telegram paste the file directly,
    /// and for supported image files also writes PNG/TIFF image representations so `⌘V` pastes inline in chat and note apps.
    @MainActor
    @discardableResult
    static func copyFileToPasteboard(_ url: URL, pasteboard: NSPasteboard = .general) -> Bool {
        let stdURL = url.standardizedFileURL
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: stdURL.path, isDirectory: &isDirectory),
              !isDirectory.boolValue else {
            return false
        }

        pasteboard.clearContents()

        guard isImageFile(stdURL) else {
            return pasteboard.writeObjects([stdURL as NSURL])
        }

        let item = NSPasteboardItem()
        item.setString(stdURL.absoluteString, forType: .fileURL)

        if let cgImage = loadCGImageForClipboard(from: stdURL) {
            if stdURL.pathExtension.lowercased() == "png",
               let rawPNG = try? Data(contentsOf: stdURL),
               !rawPNG.isEmpty {
                item.setData(rawPNG, forType: .png)
            } else if let pngData = encodePNGData(from: cgImage) {
                item.setData(pngData, forType: .png)
            }
            if let tiffData = NSBitmapImageRep(cgImage: cgImage).tiffRepresentation, !tiffData.isEmpty {
                item.setData(tiffData, forType: .tiff)
            }
        } else if let nsImage = NSImage(contentsOf: stdURL),
                  let tiffData = nsImage.tiffRepresentation,
                  !tiffData.isEmpty {
            item.setData(tiffData, forType: .tiff)
        }

        return pasteboard.writeObjects([item])
    }

    private nonisolated static func loadCGImageForClipboard(from url: URL) -> CGImage? {
        if let source = CGImageSourceCreateWithURL(url as CFURL, nil),
           CGImageSourceGetCount(source) > 0,
           let cgImage = CGImageSourceCreateImageAtIndex(source, 0, nil) {
            return cgImage
        }
        if let nsImage = NSImage(contentsOf: url),
           let cgImage = nsImage.cgImage(forProposedRect: nil, context: nil, hints: nil) {
            return cgImage
        }
        return nil
    }

    private nonisolated static func encodePNGData(from cgImage: CGImage) -> Data? {
        let mutableData = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(
            mutableData as CFMutableData,
            UTType.png.identifier as CFString,
            1,
            nil
        ) else {
            return nil
        }
        CGImageDestinationAddImage(destination, cgImage, nil)
        guard CGImageDestinationFinalize(destination), mutableData.length > 0 else {
            return nil
        }
        return mutableData as Data
    }
}

struct CopyOutputButton: View {
    let url: URL
    var compact: Bool = false
    var accessibilityID: String? = nil
    var onCopied: (() -> Void)? = nil

    @State private var didCopy: Bool = false
    @State private var resetTask: Task<Void, Never>? = nil

    var body: some View {
        Button {
            if OutputClipboardCopyHelper.copyFileToPasteboard(url) {
                didCopy = true
                onCopied?()
                resetTask?.cancel()
                resetTask = Task { @MainActor in
                    try? await Task.sleep(for: .seconds(1.5))
                    guard !Task.isCancelled else { return }
                    didCopy = false
                }
            }
        } label: {
            Image(systemName: didCopy ? "checkmark" : "doc.on.doc")
                .font(compact ? .system(size: 10, weight: .medium) : AppTheme.Typography.caption)
                .foregroundStyle(didCopy ? AppTheme.Colors.success : Color.primary)
                .frame(width: compact ? 20 : 24, height: compact ? 20 : 24)
                .contentShape(RoundedRectangle(cornerRadius: AppTheme.Radius.xs))
        }
        .buttonStyle(.borderless)
        .help(didCopy ? String(localized: "Copied to clipboard") : String(localized: "Copy output to clipboard"))
        .accessibilityLabel(String(localized: "Copy output to clipboard"))
        .accessibilityIdentifier(accessibilityID ?? "output.copyButton")
        .onDisappear {
            resetTask?.cancel()
            resetTask = nil
        }
    }
}

// MARK: - Platform Target-Size Preset Chips

struct PlatformTargetSizePreset: Identifiable, Equatable, Hashable, Sendable {
    let id: String
    let megabytes: Double
    let titleKey: String
    let systemImage: String

    var localizedTitle: String {
        String(localized: String.LocalizationValue(titleKey))
    }

    static let web2MB = PlatformTargetSizePreset(
        id: "web_2mb",
        megabytes: 2.0,
        titleKey: "Web (2 MB)",
        systemImage: "globe"
    )

    static let discordGitHub10MB = PlatformTargetSizePreset(
        id: "discord_github_10mb",
        megabytes: 10.0,
        titleKey: "Discord / GitHub (10 MB)",
        systemImage: "paperplane"
    )

    static let email25MB = PlatformTargetSizePreset(
        id: "email_25mb",
        megabytes: 25.0,
        titleKey: "Email (25 MB)",
        systemImage: "envelope"
    )

    static let defaults: [PlatformTargetSizePreset] = [
        .web2MB,
        .discordGitHub10MB,
        .email25MB
    ]
}

struct PlatformTargetSizePresetBar: View {
    @Binding var selectedMB: Double
    var presets: [PlatformTargetSizePreset] = PlatformTargetSizePreset.defaults
    var onSelect: ((PlatformTargetSizePreset) -> Void)? = nil

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: AppTheme.Spacing.xs) {
                ForEach(presets) { preset in
                    chipButton(for: preset)
                }
            }

            VStack(alignment: .leading, spacing: AppTheme.Spacing.xs) {
                HStack(spacing: AppTheme.Spacing.xs) {
                    ForEach(Array(presets.prefix(2))) { preset in
                        chipButton(for: preset)
                    }
                }
                if presets.count > 2 {
                    HStack(spacing: AppTheme.Spacing.xs) {
                        ForEach(Array(presets.dropFirst(2))) { preset in
                            chipButton(for: preset)
                        }
                    }
                }
            }

            VStack(alignment: .leading, spacing: AppTheme.Spacing.xs) {
                ForEach(presets) { preset in
                    chipButton(for: preset)
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("platformTargetSize.presetBar")
    }

    private func chipButton(for preset: PlatformTargetSizePreset) -> some View {
        let isSelected = abs(selectedMB - preset.megabytes) < 0.01
        return Button {
            selectedMB = preset.megabytes
            onSelect?(preset)
        } label: {
            HStack(spacing: 4) {
                Image(systemName: preset.systemImage)
                    .font(.system(size: 9.5, weight: .semibold))
                Text(LocalizedStringKey(preset.titleKey))
                    .font(AppTheme.Typography.badgeLabel)
                    .lineLimit(1)
            }
            .fixedSize(horizontal: true, vertical: false)
            .padding(.horizontal, 9)
            .padding(.vertical, 4)
            .background(
                isSelected ? AppTheme.Colors.accentTint : AppTheme.Colors.cardBackground,
                in: Capsule()
            )
            .foregroundStyle(isSelected ? AppTheme.Colors.accent : Color.primary)
            .overlay(
                Capsule()
                    .strokeBorder(
                        isSelected ? AppTheme.Colors.accent.opacity(0.55) : AppTheme.Colors.cardBorder,
                        lineWidth: 1
                    )
            )
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(preset.localizedTitle)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityIdentifier("platformTargetSize.chip.\(preset.id)")
    }
}
