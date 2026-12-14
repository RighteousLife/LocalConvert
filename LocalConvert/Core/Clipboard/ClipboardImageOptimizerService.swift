import Foundation
import AppKit
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
import os.log

// MARK: - On-Demand Clipboard Image Optimizer (Zero Daemon)

struct ClipboardImageOptimizationResult: Sendable, Equatable {
    let originalBytes: Int64
    let optimizedBytes: Int64
    let percentSaved: Int
    let didDownscale: Bool
    let didReplacePasteboard: Bool
    let outputWidth: Int
    let outputHeight: Int
    let outputFormat: ClipboardImageOutputFormat
    let feedbackMessage: String
}

enum ClipboardImageOptimizerError: Error, LocalizedError, Equatable, Sendable {
    case noImageOnClipboard
    case imageDecodeFailed
    case encodingFailed(String)
    case pasteboardWriteFailed

    var errorDescription: String? {
        switch self {
        case .noImageOnClipboard:
            return String(localized: "No image found on clipboard")
        case .imageDecodeFailed:
            return String(localized: "The image on the clipboard could not be decoded.")
        case .encodingFailed(let reason):
            return String(localized: "Could not optimize clipboard image: \(reason)")
        case .pasteboardWriteFailed:
            return String(localized: "Could not write the optimized image to the clipboard.")
        }
    }
}

enum ClipboardImageOptimizerService: Sendable {

    private static let logger = Logger(subsystem: "com.localconvert.app", category: "ClipboardImageOptimizer")

    private struct PasteboardImagePayload: Sendable {
        let data: Data
        let fileURL: URL?
        let originalBytes: Int64
    }

    private struct EncodedOptimizationOutput: Sendable {
        let data: Data
        let format: ClipboardImageOutputFormat
        let width: Int
        let height: Int
        let didDownscale: Bool
    }

    /// Returns `true` when the pasteboard currently contains image data or a single copied image file URL.
    @MainActor
    static func hasOptimizableImage(on pasteboard: NSPasteboard = .general) -> Bool {
        let fileURLs = FinderHandoffHandler.extractPasteboardURLs(pasteboard)
        if !fileURLs.isEmpty {
            guard fileURLs.count == 1, let singleURL = fileURLs.first else { return false }
            return isImageFileURL(singleURL)
        }

        let types = pasteboard.types ?? []
        let jpegType = NSPasteboard.PasteboardType(UTType.jpeg.identifier)
        let webpType = NSPasteboard.PasteboardType("org.webmproject.webp")
        let heicType = NSPasteboard.PasteboardType(UTType.heic.identifier)
        if types.contains(.png)
            || types.contains(.tiff)
            || types.contains(jpegType)
            || types.contains(webpType)
            || types.contains(heicType) {
            return true
        }
        return pasteboard.canReadObject(forClasses: [NSImage.self], options: nil)
    }

    /// Compresses the image currently on `pasteboard` strictly on demand (no timers or background daemons).
    /// Replaces pasteboard contents only when `optimizedBytes < originalBytes` or `downscaleRetina` was applied.
    @MainActor
    static func optimizeClipboardImage(
        downscaleRetina: Bool = false,
        jpegQuality: Double = 0.82,
        pasteboard: NSPasteboard = .general
    ) async throws -> ClipboardImageOptimizationResult {
        let payload = try readImagePayload(from: pasteboard)
        try Task.checkCancellation()

        let clampedQuality = max(0.25, min(0.95, jpegQuality))
        let encoded = try await Task.detached(priority: .userInitiated) {
            try Task.checkCancellation()
            let sourceCG = try decodeCGImage(from: payload)
            try Task.checkCancellation()

            let targetCG: CGImage
            let didDownscale: Bool
            if downscaleRetina && sourceCG.width >= 2 && sourceCG.height >= 2 {
                let targetWidth = max(1, sourceCG.width / 2)
                let targetHeight = max(1, sourceCG.height / 2)
                targetCG = try downscaleCGImage(sourceCG, width: targetWidth, height: targetHeight)
                didDownscale = true
            } else {
                targetCG = sourceCG
                didDownscale = false
            }

            try Task.checkCancellation()
            let transparent = hasTransparentPixels(targetCG)
            let pngData = try encodePNG(targetCG)

            let bestData: Data
            let bestFormat: ClipboardImageOutputFormat
            if transparent {
                bestData = pngData
                bestFormat = .png
            } else {
                let jpegData = try encodeJPEG(targetCG, quality: clampedQuality)
                if jpegData.count < pngData.count {
                    bestData = jpegData
                    bestFormat = .jpeg
                } else {
                    bestData = pngData
                    bestFormat = .png
                }
            }

            return EncodedOptimizationOutput(
                data: bestData,
                format: bestFormat,
                width: targetCG.width,
                height: targetCG.height,
                didDownscale: didDownscale
            )
        }.value

        try Task.checkCancellation()

        let originalBytes = payload.originalBytes
        let optimizedBytes = Int64(encoded.data.count)
        let shouldReplace = optimizedBytes < originalBytes || encoded.didDownscale

        if shouldReplace {
            let primaryType = encoded.format.pasteboardType
            pasteboard.clearContents()
            pasteboard.declareTypes([primaryType], owner: nil)
            guard pasteboard.setData(encoded.data, forType: primaryType) else {
                throw ClipboardImageOptimizerError.pasteboardWriteFailed
            }
        }

        let effectiveOptimizedBytes = shouldReplace ? optimizedBytes : originalBytes
        let savedBytes = max(Int64(0), originalBytes - effectiveOptimizedBytes)
        let percentSaved: Int
        if originalBytes > 0 && savedBytes > 0 {
            percentSaved = min(99, max(1, Int(((Double(savedBytes) / Double(originalBytes)) * 100.0).rounded())))
        } else {
            percentSaved = 0
        }

        let feedback: String
        if shouldReplace && optimizedBytes < originalBytes {
            let beforeStr = ByteCountFormatter.string(fromByteCount: originalBytes, countStyle: .file)
            let afterStr = ByteCountFormatter.string(fromByteCount: optimizedBytes, countStyle: .file)
            feedback = String(localized: "Clipboard optimized: \(beforeStr) → \(afterStr) (-\(percentSaved)%)")
        } else if shouldReplace && encoded.didDownscale {
            feedback = String(localized: "Clipboard image downscaled to \(encoded.width)×\(encoded.height)")
        } else {
            feedback = String(localized: "Clipboard image is already optimized")
        }

        logger.info("Clipboard optimize finished: \(originalBytes)B -> \(effectiveOptimizedBytes)B (-\(percentSaved)%, downscale=\(encoded.didDownscale), replaced=\(shouldReplace))")

        return ClipboardImageOptimizationResult(
            originalBytes: originalBytes,
            optimizedBytes: effectiveOptimizedBytes,
            percentSaved: percentSaved,
            didDownscale: encoded.didDownscale,
            didReplacePasteboard: shouldReplace,
            outputWidth: encoded.width,
            outputHeight: encoded.height,
            outputFormat: encoded.format,
            feedbackMessage: feedback
        )
    }

    /// UI entry point for Menu Bar and Command Palette (`⌘K`) actions.
    @MainActor
    static func triggerOptimize(downscaleRetina: Bool = false, appState: AppState) {
        Task { @MainActor [weak appState] in
            do {
                let result = try await optimizeClipboardImage(downscaleRetina: downscaleRetina)
                appState?.dropFeedbackText = result.feedbackMessage
                AccessibilityAnnouncer.announce(result.feedbackMessage)
            } catch is CancellationError {
                // Ignore explicit cancellation.
            } catch {
                appState?.showError(
                    title: String(localized: "Clipboard Optimization Failed"),
                    message: error.localizedDescription
                )
            }
        }
    }

    // MARK: - Private Pasteboard & Image Helpers

    @MainActor
    private static func readImagePayload(from pasteboard: NSPasteboard) throws -> PasteboardImagePayload {
        // 1. Single copied image file URL
        let fileURLs = FinderHandoffHandler.extractPasteboardURLs(pasteboard)
        if !fileURLs.isEmpty {
            guard fileURLs.count == 1,
                  let singleURL = fileURLs.first,
                  isImageFileURL(singleURL) else {
                throw ClipboardImageOptimizerError.noImageOnClipboard
            }
            let stdURL = singleURL.standardizedFileURL
            var isDir: ObjCBool = false
            guard FileManager.default.fileExists(atPath: stdURL.path, isDirectory: &isDir),
                  !isDir.boolValue,
                  let data = try? Data(contentsOf: stdURL),
                  !data.isEmpty else {
                throw ClipboardImageOptimizerError.imageDecodeFailed
            }
            return PasteboardImagePayload(data: data, fileURL: stdURL, originalBytes: Int64(data.count))
        }

        // 2. Direct image pasteboard representations
        let candidateTypes: [NSPasteboard.PasteboardType] = [
            .png,
            NSPasteboard.PasteboardType(UTType.jpeg.identifier),
            NSPasteboard.PasteboardType("org.webmproject.webp"),
            NSPasteboard.PasteboardType(UTType.heic.identifier),
            .tiff
        ]
        for type in candidateTypes {
            if let data = pasteboard.data(forType: type), !data.isEmpty {
                return PasteboardImagePayload(data: data, fileURL: nil, originalBytes: Int64(data.count))
            }
        }

        // 3. Fallback via NSImage(pasteboard:)
        if let image = NSImage(pasteboard: pasteboard),
           let tiffData = image.tiffRepresentation,
           !tiffData.isEmpty {
            return PasteboardImagePayload(data: tiffData, fileURL: nil, originalBytes: Int64(tiffData.count))
        }

        throw ClipboardImageOptimizerError.noImageOnClipboard
    }

    private nonisolated static func isImageFileURL(_ url: URL) -> Bool {
        if FileDetector.detectFormat(url: url)?.category == .image {
            return true
        }
        let ext = url.pathExtension.lowercased()
        return OutputClipboardCopyHelper.supportedImageExtensions.contains(ext)
    }

    private nonisolated static func decodeCGImage(from payload: PasteboardImagePayload) throws -> CGImage {
        if let fileURL = payload.fileURL, fileURL.pathExtension.lowercased() == "jxl" {
            if let decoded = try? JPEGXLCodec.decode(url: fileURL, prefer16Bit: false, decodeAllFrames: false),
               let primary = decoded.primaryImage {
                return primary
            }
        }

        if let source = CGImageSourceCreateWithData(payload.data as CFData, nil),
           CGImageSourceGetCount(source) > 0,
           let cgImage = CGImageSourceCreateImageAtIndex(source, 0, nil) {
            return cgImage
        }

        if let nsImage = NSImage(data: payload.data),
           let cgImage = nsImage.cgImage(forProposedRect: nil, context: nil, hints: nil) {
            return cgImage
        }

        throw ClipboardImageOptimizerError.imageDecodeFailed
    }

    private nonisolated static func downscaleCGImage(_ cgImage: CGImage, width: Int, height: Int) throws -> CGImage {
        let colorSpace = cgImage.colorSpace ?? CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue
        guard let context = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: bitmapInfo
        ) ?? CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: bitmapInfo
        ) else {
            throw ClipboardImageOptimizerError.encodingFailed("Could not create downscale graphics context.")
        }

        context.interpolationQuality = .high
        context.draw(cgImage, in: CGRect(x: 0, y: 0, width: width, height: height))

        guard let resized = context.makeImage() else {
            throw ClipboardImageOptimizerError.encodingFailed("Could not finalize downscaled image.")
        }
        return resized
    }

    private nonisolated static func hasTransparentPixels(_ cgImage: CGImage) -> Bool {
        switch cgImage.alphaInfo {
        case .none, .noneSkipFirst, .noneSkipLast:
            return false
        default:
            break
        }

        // Bound inspection memory for very large images while still detecting transparency accurately.
        let maxDim = 2048
        let srcW = cgImage.width
        let srcH = cgImage.height
        let inspectW: Int
        let inspectH: Int
        if srcW > maxDim || srcH > maxDim {
            let scale = min(Double(maxDim) / Double(srcW), Double(maxDim) / Double(srcH))
            inspectW = max(1, Int((Double(srcW) * scale).rounded()))
            inspectH = max(1, Int((Double(srcH) * scale).rounded()))
        } else {
            inspectW = srcW
            inspectH = srcH
        }

        let bytesPerRow = inspectW * 4
        var buffer = [UInt8](repeating: 255, count: bytesPerRow * inspectH)
        let bitmapInfo = CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue
        let drawn = buffer.withUnsafeMutableBytes { rawBuf -> Bool in
            guard let base = rawBuf.baseAddress,
                  let ctx = CGContext(
                      data: base,
                      width: inspectW,
                      height: inspectH,
                      bitsPerComponent: 8,
                      bytesPerRow: bytesPerRow,
                      space: CGColorSpaceCreateDeviceRGB(),
                      bitmapInfo: bitmapInfo
                  ) else {
                return false
            }
            ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: inspectW, height: inspectH))
            return true
        }
        guard drawn else { return true }

        var idx = 3
        let total = buffer.count
        while idx < total {
            if buffer[idx] < 255 {
                return true
            }
            idx += 4
        }
        return false
    }

    private nonisolated static func encodePNG(_ cgImage: CGImage) throws -> Data {
        try encodeViaCGImageDestination(
            cgImage,
            utTypeIdentifier: UTType.png.identifier,
            properties: nil,
            formatName: "PNG"
        )
    }

    private nonisolated static func encodeJPEG(_ cgImage: CGImage, quality: Double) throws -> Data {
        let prepared = ImageProcessor.prepareImageForEncoding(cgImage, format: .jpg)
        let properties: [String: Any] = [
            kCGImageDestinationLossyCompressionQuality as String: quality
        ]
        return try encodeViaCGImageDestination(
            prepared,
            utTypeIdentifier: UTType.jpeg.identifier,
            properties: properties,
            formatName: "JPEG"
        )
    }

    private nonisolated static func encodeViaCGImageDestination(
        _ cgImage: CGImage,
        utTypeIdentifier: String,
        properties: [String: Any]?,
        formatName: String
    ) throws -> Data {
        let mutableData = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(
            mutableData as CFMutableData,
            utTypeIdentifier as CFString,
            1,
            nil
        ) else {
            throw ClipboardImageOptimizerError.encodingFailed("Could not initialize \(formatName) encoder.")
        }
        CGImageDestinationAddImage(destination, cgImage, properties as CFDictionary?)
        guard CGImageDestinationFinalize(destination), mutableData.length > 0 else {
            throw ClipboardImageOptimizerError.encodingFailed("Failed to finalize \(formatName) image data.")
        }
        return mutableData as Data
    }
}
