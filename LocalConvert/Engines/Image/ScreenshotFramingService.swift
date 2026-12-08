import Foundation
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
import AppKit
import SwiftUI

// MARK: - Shareable Screenshot Framing Models

enum ScreenshotBackdropPreset: String, CaseIterable, Identifiable, Hashable, Codable, Sendable {
    case sunset = "Sunset"
    case ocean = "Ocean"
    case aurora = "Aurora"
    case graphite = "Graphite"
    case paper = "Paper"
    case customGradient = "Custom Gradient"

    var id: String { rawValue }

    var localizedTitle: String {
        switch self {
        case .sunset:
            return String(localized: "Sunset")
        case .ocean:
            return String(localized: "Ocean")
        case .aurora:
            return String(localized: "Aurora")
        case .graphite:
            return String(localized: "Graphite")
        case .paper:
            return String(localized: "Paper")
        case .customGradient:
            return String(localized: "Custom Gradient")
        }
    }

    var defaultStartColor: CodableRGBAColor {
        gradientStops.first ?? .white
    }

    var defaultEndColor: CodableRGBAColor {
        gradientStops.last ?? .black
    }

    var gradientStops: [CodableRGBAColor] {
        switch self {
        case .sunset:
            return [
                CodableRGBAColor(red: 1.00, green: 0.78, blue: 0.56, alpha: 1.0),
                CodableRGBAColor(red: 0.98, green: 0.45, blue: 0.45, alpha: 1.0),
                CodableRGBAColor(red: 0.74, green: 0.24, blue: 0.62, alpha: 1.0)
            ]
        case .ocean:
            return [
                CodableRGBAColor(red: 0.22, green: 0.82, blue: 0.92, alpha: 1.0),
                CodableRGBAColor(red: 0.13, green: 0.48, blue: 0.85, alpha: 1.0),
                CodableRGBAColor(red: 0.18, green: 0.19, blue: 0.58, alpha: 1.0)
            ]
        case .aurora:
            return [
                CodableRGBAColor(red: 0.32, green: 0.90, blue: 0.72, alpha: 1.0),
                CodableRGBAColor(red: 0.14, green: 0.64, blue: 0.68, alpha: 1.0),
                CodableRGBAColor(red: 0.44, green: 0.28, blue: 0.78, alpha: 1.0)
            ]
        case .graphite:
            return [
                CodableRGBAColor(red: 0.24, green: 0.27, blue: 0.32, alpha: 1.0),
                CodableRGBAColor(red: 0.14, green: 0.16, blue: 0.20, alpha: 1.0),
                CodableRGBAColor(red: 0.08, green: 0.09, blue: 0.11, alpha: 1.0)
            ]
        case .paper:
            return [
                CodableRGBAColor(red: 0.98, green: 0.97, blue: 0.95, alpha: 1.0),
                CodableRGBAColor(red: 0.94, green: 0.92, blue: 0.89, alpha: 1.0),
                CodableRGBAColor(red: 0.88, green: 0.86, blue: 0.83, alpha: 1.0)
            ]
        case .customGradient:
            return [
                CodableRGBAColor(red: 0.35, green: 0.55, blue: 0.95, alpha: 1.0),
                CodableRGBAColor(red: 0.62, green: 0.30, blue: 0.85, alpha: 1.0)
            ]
        }
    }

    var previewGradient: LinearGradient {
        LinearGradient(
            colors: gradientStops.map {
                Color(.sRGB, red: $0.red, green: $0.green, blue: $0.blue, opacity: $0.alpha)
            },
            startPoint: .topLeading,
            endPoint: .bottomTrailing
        )
    }
}

enum ScreenshotAspectPreset: String, CaseIterable, Identifiable, Hashable, Codable, Sendable {
    case auto = "Auto"
    case ratio16x9 = "16:9"
    case ratio4x3 = "4:3"
    case ratio1x1 = "1:1"
    case ratio9x16 = "9:16"

    var id: String { rawValue }

    var localizedTitle: String {
        switch self {
        case .auto:
            return String(localized: "Auto")
        case .ratio16x9:
            return "16:9"
        case .ratio4x3:
            return "4:3"
        case .ratio1x1:
            return "1:1"
        case .ratio9x16:
            return "9:16"
        }
    }

    var aspectRatio: CGFloat? {
        switch self {
        case .auto:
            return nil
        case .ratio16x9:
            return 16.0 / 9.0
        case .ratio4x3:
            return 4.0 / 3.0
        case .ratio1x1:
            return 1.0
        case .ratio9x16:
            return 9.0 / 16.0
        }
    }
}

struct ScreenshotFrameConfig: Codable, Equatable, Hashable, Sendable {
    var backdropPreset: ScreenshotBackdropPreset = .sunset
    var customStartColor: CodableRGBAColor = ScreenshotBackdropPreset.sunset.defaultStartColor
    var customEndColor: CodableRGBAColor = ScreenshotBackdropPreset.sunset.defaultEndColor
    var gradientAngleDegrees: Double = 135
    var paddingPercent: Double = 12
    var cornerRadius: Double = 16
    var shadowIntensity: Double = 0.45
    var shadowBlurRadius: Double = 28
    var showWindowBezel: Bool = true
    var aspectPreset: ScreenshotAspectPreset = .auto

    init(
        backdropPreset: ScreenshotBackdropPreset = .sunset,
        customStartColor: CodableRGBAColor = ScreenshotBackdropPreset.sunset.defaultStartColor,
        customEndColor: CodableRGBAColor = ScreenshotBackdropPreset.sunset.defaultEndColor,
        gradientAngleDegrees: Double = 135,
        paddingPercent: Double = 12,
        cornerRadius: Double = 16,
        shadowIntensity: Double = 0.45,
        shadowBlurRadius: Double = 28,
        showWindowBezel: Bool = true,
        aspectPreset: ScreenshotAspectPreset = .auto
    ) {
        self.backdropPreset = backdropPreset
        self.customStartColor = customStartColor
        self.customEndColor = customEndColor
        self.gradientAngleDegrees = gradientAngleDegrees
        self.paddingPercent = paddingPercent
        self.cornerRadius = cornerRadius
        self.shadowIntensity = shadowIntensity
        self.shadowBlurRadius = shadowBlurRadius
        self.showWindowBezel = showWindowBezel
        self.aspectPreset = aspectPreset
    }
}

// MARK: - Shareable Screenshot Framing Engine

enum ScreenshotFramingService: Sendable {

    /// Computes output canvas dimensions and the bottom-left CoreGraphics placement rect for the screenshot.
    static func computeOutputLayout(
        imageWidth: Int,
        imageHeight: Int,
        config: ScreenshotFrameConfig
    ) -> (canvasWidth: Int, canvasHeight: Int, imageRect: CGRect) {
        guard imageWidth > 0, imageHeight > 0 else {
            return (0, 0, .zero)
        }

        let clampedPaddingPercent = max(0.0, min(50.0, config.paddingPercent))
        let longestEdge = Double(max(imageWidth, imageHeight))
        let pad: Int = clampedPaddingPercent > 0
            ? max(16, Int((longestEdge * (clampedPaddingPercent / 100.0)).rounded()))
            : 0

        let minW = imageWidth + pad * 2
        let minH = imageHeight + pad * 2

        let canvasW: Int
        let canvasH: Int

        if let targetRatio = config.aspectPreset.aspectRatio, targetRatio > 0 {
            let ratio = Double(targetRatio)
            let currentRatio = Double(minW) / Double(minH)
            if currentRatio < ratio {
                canvasW = max(minW, Int(ceil(Double(minH) * ratio)))
                canvasH = minH
            } else if currentRatio > ratio {
                canvasW = minW
                canvasH = max(minH, Int(ceil(Double(minW) / ratio)))
            } else {
                canvasW = minW
                canvasH = minH
            }
        } else {
            canvasW = minW
            canvasH = minH
        }

        let originX = floor(Double(canvasW - imageWidth) * 0.5)
        let originY = floor(Double(canvasH - imageHeight) * 0.5)
        let imageRect = CGRect(
            x: originX,
            y: originY,
            width: CGFloat(imageWidth),
            height: CGFloat(imageHeight)
        )

        return (canvasW, canvasH, imageRect)
    }

    /// Renders a framed screenshot `CGImage` onto an sRGB gradient backdrop with rounded corners, soft elevation shadow, and optional glass bezel.
    static func renderFramedCGImage(
        from source: CGImage,
        config: ScreenshotFrameConfig
    ) throws -> CGImage {
        guard source.width > 0, source.height > 0 else {
            throw ConversionError.invalidInput(String(localized: "Cannot frame an empty image."))
        }

        let layout = computeOutputLayout(
            imageWidth: source.width,
            imageHeight: source.height,
            config: config
        )
        guard layout.canvasWidth > 0, layout.canvasHeight > 0 else {
            throw ConversionError.invalidInput(String(localized: "Computed screenshot frame canvas dimensions are invalid."))
        }

        let sRGB = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue

        guard let ctx = CGContext(
            data: nil,
            width: layout.canvasWidth,
            height: layout.canvasHeight,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: sRGB,
            bitmapInfo: bitmapInfo
        ) else {
            throw ConversionError.engineExecutionFailed(
                String(localized: "Failed to allocate screenshot framing buffer."),
                underlyingError: nil
            )
        }

        let canvasRect = CGRect(x: 0, y: 0, width: layout.canvasWidth, height: layout.canvasHeight)
        drawBackdropGradient(in: ctx, rect: canvasRect, colorSpace: sRGB, config: config)

        let imageRect = layout.imageRect
        let minEdge = min(imageRect.width, imageRect.height)
        let resScale = max(1.0, min(2.5, minEdge / 600.0))
        let maxRadius = minEdge * 0.5
        let effectiveRadius = min(maxRadius, max(0.0, CGFloat(config.cornerRadius)) * resScale)
        let roundedPath = CGPath(
            roundedRect: imageRect,
            cornerWidth: effectiveRadius,
            cornerHeight: effectiveRadius,
            transform: nil
        )

        let shadowIntensity = max(0.0, min(1.0, config.shadowIntensity))
        let shadowBlur = max(0.0, min(64.0, config.shadowBlurRadius))

        if shadowIntensity > 0.001 {
            let scaledBlur = CGFloat(shadowBlur) * resScale
            let shadowOffset = max(3.0, scaledBlur * 0.32)
            let shadowAlpha = CGFloat(shadowIntensity * 0.65)
            if let shadowColor = CGColor(colorSpace: sRGB, components: [0.0, 0.0, 0.0, shadowAlpha]) {
                ctx.saveGState()
                ctx.setShadow(
                    offset: CGSize(width: 0, height: -shadowOffset),
                    blur: scaledBlur,
                    color: shadowColor
                )
                ctx.setFillColor(red: 0.08, green: 0.09, blue: 0.11, alpha: 1.0)
                ctx.addPath(roundedPath)
                ctx.fillPath()
                ctx.restoreGState()
            }
        }

        ctx.saveGState()
        ctx.addPath(roundedPath)
        ctx.clip()
        ctx.interpolationQuality = .high
        ctx.draw(source, in: imageRect)
        ctx.restoreGState()

        if config.showWindowBezel {
            drawWindowBezel(
                in: ctx,
                imageRect: imageRect,
                cornerRadius: effectiveRadius,
                resScale: resScale,
                colorSpace: sRGB
            )
        }

        guard let output = ctx.makeImage() else {
            throw ConversionError.engineExecutionFailed(
                String(localized: "Failed to finalize framed screenshot image."),
                underlyingError: nil
            )
        }
        return output
    }

    /// Decodes `sourceURL` (with EXIF orientation normalization) and renders a framed `CGImage`.
    static func renderFramedImage(
        from sourceURL: URL,
        config: ScreenshotFrameConfig
    ) throws -> CGImage {
        let source = try decodeSourceCGImage(from: sourceURL)
        return try renderFramedCGImage(from: source, config: config)
    }

    /// Decodes `sourceURL`, applies screenshot framing, and atomically writes a PNG file to `destinationURL`.
    @discardableResult
    static func exportFramedPNG(
        from sourceURL: URL,
        to destinationURL: URL,
        config: ScreenshotFrameConfig,
        existingFileHandling: ExistingFileHandling = .createUnique
    ) throws -> URL {
        let source = try decodeSourceCGImage(from: sourceURL)
        let framed = try renderFramedCGImage(from: source, config: config)
        return try writeFramedPNG(
            framed,
            to: destinationURL,
            sourceURL: sourceURL,
            existingFileHandling: existingFileHandling
        )
    }

    /// Applies screenshot framing to `sourceImage` and atomically writes a PNG file to `destinationURL`.
    @discardableResult
    static func exportFramedPNG(
        from sourceImage: CGImage,
        to destinationURL: URL,
        config: ScreenshotFrameConfig,
        existingFileHandling: ExistingFileHandling = .createUnique
    ) throws -> URL {
        let framed = try renderFramedCGImage(from: sourceImage, config: config)
        return try writeFramedPNG(
            framed,
            to: destinationURL,
            sourceURL: nil,
            existingFileHandling: existingFileHandling
        )
    }

    /// Writes an already-rendered framed `CGImage` atomically as PNG via `OutputReservationCoordinator`.
    @discardableResult
    static func writeFramedPNG(
        _ framedImage: CGImage,
        to destinationURL: URL,
        sourceURL: URL? = nil,
        existingFileHandling: ExistingFileHandling = .createUnique
    ) throws -> URL {
        let directory = destinationURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

        let ext = destinationURL.pathExtension.isEmpty ? "png" : destinationURL.pathExtension
        let rawBase = FileFormat.baseNameByStrippingExtension(from: destinationURL)
        let baseName = rawBase.isEmpty ? "Framed-Screenshot" : rawBase

        let finalURL = try OutputReservationCoordinator.reserveUniqueOutputURL(
            directory: directory,
            baseName: baseName,
            extension: ext,
            sourceURL: sourceURL,
            policy: existingFileHandling
        )
        defer { OutputReservationCoordinator.releaseReservedOutputURL(finalURL) }

        let tempURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("LocalConvert-ScreenshotFrame-\(UUID().uuidString).png")
        defer { try? FileManager.default.removeItem(at: tempURL) }

        guard let destination = CGImageDestinationCreateWithURL(
            tempURL as CFURL,
            UTType.png.identifier as CFString,
            1,
            nil
        ) else {
            throw ConversionError.engineExecutionFailed(
                String(localized: "Failed to create PNG encoder for framed screenshot."),
                underlyingError: nil
            )
        }

        CGImageDestinationAddImage(destination, framedImage, nil)
        guard CGImageDestinationFinalize(destination) else {
            throw ConversionError.engineExecutionFailed(
                String(localized: "Failed to encode framed screenshot PNG."),
                underlyingError: nil
            )
        }

        return try OutputReservationCoordinator.moveOrReplaceTempFile(
            tempURL,
            to: finalURL,
            policy: existingFileHandling
        )
    }

    /// Decodes a local image file into an upright `CGImage` without blocking the caller's actor assumptions.
    static func decodeSourceCGImage(from url: URL) throws -> CGImage {
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw ConversionError.inputFileNotFound(url)
        }

        let detectedFormat = FileDetector.detectFormat(url: url)
        if detectedFormat == .jxl || url.pathExtension.lowercased() == "jxl" {
            if let decoded = try? JPEGXLCodec.decode(url: url, prefer16Bit: false, decodeAllFrames: false),
               let primary = decoded.primaryImage {
                return primary
            }
        }

        if let (decoded, _) = try? ImageSourcePipeline.decodeStandardOrRAW(url: url, detectedFormat: detectedFormat) {
            return decoded
        }

        if let nsImage = NSImage(contentsOf: url),
           let cgImage = nsImage.cgImage(forProposedRect: nil, context: nil, hints: nil) {
            return cgImage
        }

        throw ConversionError.invalidInput(String(localized: "The image file could not be decoded for screenshot framing."))
    }

    /// Downsamples a large source image to keep live interactive preview rendering fast and memory-bounded.
    static func downsampledPreviewImage(from cgImage: CGImage, maxPixelDimension: Int = 1400) -> CGImage {
        let longest = max(cgImage.width, cgImage.height)
        guard maxPixelDimension > 0, longest > maxPixelDimension else {
            return cgImage
        }
        let scale = Double(maxPixelDimension) / Double(longest)
        let targetW = max(1, Int((Double(cgImage.width) * scale).rounded()))
        let targetH = max(1, Int((Double(cgImage.height) * scale).rounded()))

        let sRGB = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue
        guard let ctx = CGContext(
            data: nil,
            width: targetW,
            height: targetH,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: sRGB,
            bitmapInfo: bitmapInfo
        ) else {
            return cgImage
        }
        ctx.interpolationQuality = .high
        ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: targetW, height: targetH))
        return ctx.makeImage() ?? cgImage
    }

    // MARK: - Pasteboard Integration

    /// Writes a `CGImage` to the pasteboard as PNG (plus TIFF fallback for broad macOS app compatibility).
    @MainActor
    static func copyCGImageToPasteboard(
        _ image: CGImage,
        pasteboard: NSPasteboard = .general
    ) throws {
        let pngData = try encodePNGData(from: image)
        let tiffFallback = NSBitmapImageRep(cgImage: image).tiffRepresentation

        var declaredTypes: [NSPasteboard.PasteboardType] = [.png]
        if tiffFallback != nil {
            declaredTypes.append(.tiff)
        }

        pasteboard.clearContents()
        pasteboard.declareTypes(declaredTypes, owner: nil)
        guard pasteboard.setData(pngData, forType: .png) else {
            throw ClipboardQuickActionError.pasteboardWriteFailed
        }
        if let tiffFallback {
            _ = pasteboard.setData(tiffFallback, forType: .tiff)
        }
    }

    /// Writes an already-framed `CGImage` to the pasteboard as PNG.
    @MainActor
    static func copyFramedImageToPasteboard(
        _ image: CGImage,
        pasteboard: NSPasteboard = .general
    ) throws {
        try copyCGImageToPasteboard(image, pasteboard: pasteboard)
    }

    /// Renders `source` with `config` and writes the framed PNG to `pasteboard`, returning the rendered `CGImage`.
    @MainActor
    @discardableResult
    static func renderAndCopyFramedImage(
        from source: CGImage,
        config: ScreenshotFrameConfig,
        pasteboard: NSPasteboard = .general
    ) throws -> CGImage {
        let framed = try renderFramedCGImage(from: source, config: config)
        try copyCGImageToPasteboard(framed, pasteboard: pasteboard)
        return framed
    }

    /// Loads an upright `CGImage` directly from image data or an image file URL on `pasteboard`.
    @MainActor
    static func loadClipboardCGImage(from pasteboard: NSPasteboard = .general) -> CGImage? {
        let urls = FinderHandoffHandler.extractPasteboardURLs(pasteboard)
        for url in urls where FileDetector.detectFormat(url: url)?.category == .image {
            if let decoded = try? decodeSourceCGImage(from: url) {
                return decoded
            }
        }

        for type in [NSPasteboard.PasteboardType.png, NSPasteboard.PasteboardType.tiff] {
            if let data = pasteboard.data(forType: type),
               let cg = decodeOrientedCGImage(from: data) {
                return cg
            }
        }

        if let nsImage = pasteboard.readObjects(forClasses: [NSImage.self], options: nil)?.first as? NSImage,
           let cgImage = nsImage.cgImage(forProposedRect: nil, context: nil, hints: nil) {
            return cgImage
        }

        return nil
    }

    // MARK: - Private Rendering & Encoding Helpers

    private static func drawBackdropGradient(
        in ctx: CGContext,
        rect: CGRect,
        colorSpace: CGColorSpace,
        config: ScreenshotFrameConfig
    ) {
        let stops: [CodableRGBAColor] = {
            if config.backdropPreset == .customGradient {
                return [config.customStartColor, config.customEndColor]
            }
            return config.backdropPreset.gradientStops
        }()

        let cgColors: [CGColor] = stops.compactMap { stop in
            CGColor(
                colorSpace: colorSpace,
                components: [
                    CGFloat(max(0, min(1, stop.red))),
                    CGFloat(max(0, min(1, stop.green))),
                    CGFloat(max(0, min(1, stop.blue))),
                    CGFloat(max(0, min(1, stop.alpha)))
                ]
            )
        }

        let locations: [CGFloat] = {
            guard cgColors.count > 1 else { return [0.0] }
            let denom = CGFloat(cgColors.count - 1)
            return (0..<cgColors.count).map { CGFloat($0) / denom }
        }()

        guard cgColors.count >= 2,
              let gradient = CGGradient(
                colorsSpace: colorSpace,
                colors: cgColors as CFArray,
                locations: locations
              ) else {
            let fallback = stops.first ?? .black
            ctx.setFillColor(red: fallback.red, green: fallback.green, blue: fallback.blue, alpha: fallback.alpha)
            ctx.fill(rect)
            return
        }

        let rad = CGFloat(config.gradientAngleDegrees) * .pi / 180.0
        let cosA = cos(rad)
        let sinA = sin(rad)
        let halfSpan = 0.5 * (abs(rect.width * cosA) + abs(rect.height * sinA))
        let center = CGPoint(x: rect.midX, y: rect.midY)
        let start = CGPoint(x: center.x - cosA * halfSpan, y: center.y - sinA * halfSpan)
        let end = CGPoint(x: center.x + cosA * halfSpan, y: center.y + sinA * halfSpan)

        ctx.drawLinearGradient(
            gradient,
            start: start,
            end: end,
            options: [.drawsBeforeStartLocation, .drawsAfterEndLocation]
        )
    }

    private static func drawWindowBezel(
        in ctx: CGContext,
        imageRect: CGRect,
        cornerRadius: CGFloat,
        resScale: CGFloat,
        colorSpace: CGColorSpace
    ) {
        if let darkBorder = CGColor(colorSpace: colorSpace, components: [0.0, 0.0, 0.0, 0.12]) {
            ctx.saveGState()
            let outerPath = CGPath(
                roundedRect: imageRect,
                cornerWidth: cornerRadius,
                cornerHeight: cornerRadius,
                transform: nil
            )
            ctx.addPath(outerPath)
            ctx.setStrokeColor(darkBorder)
            ctx.setLineWidth(1.0 * resScale)
            ctx.strokePath()
            ctx.restoreGState()
        }

        let inset = 0.75 * resScale
        let innerRect = imageRect.insetBy(dx: inset, dy: inset)
        guard innerRect.width > 2, innerRect.height > 2 else { return }
        let innerRadius = max(0.0, cornerRadius - inset)

        if let whiteHighlight = CGColor(colorSpace: colorSpace, components: [1.0, 1.0, 1.0, 0.28]) {
            ctx.saveGState()
            let innerPath = CGPath(
                roundedRect: innerRect,
                cornerWidth: innerRadius,
                cornerHeight: innerRadius,
                transform: nil
            )
            ctx.addPath(innerPath)
            ctx.setStrokeColor(whiteHighlight)
            ctx.setLineWidth(1.5 * resScale)
            ctx.strokePath()
            ctx.restoreGState()
        }
    }

    private static func encodePNGData(from image: CGImage) throws -> Data {
        let mutableData = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(
            mutableData as CFMutableData,
            UTType.png.identifier as CFString,
            1,
            nil
        ) else {
            throw ClipboardQuickActionError.encodingFailed("Could not initialize PNG encoder.")
        }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination), mutableData.length > 0 else {
            throw ClipboardQuickActionError.encodingFailed("Failed to encode framed screenshot PNG data.")
        }
        return mutableData as Data
    }

    private static func decodeOrientedCGImage(from data: Data) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              CGImageSourceGetCount(source) > 0,
              var img = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
            return nil
        }
        let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [String: Any]
        let orient = ImageSourcePipeline.orientation(from: props)
        if orient != .up {
            img = ImageProcessor.orientCGImage(img, orientation: orient)
        }
        return img
    }
}
