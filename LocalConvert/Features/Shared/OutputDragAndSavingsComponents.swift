import SwiftUI
import AppKit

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
