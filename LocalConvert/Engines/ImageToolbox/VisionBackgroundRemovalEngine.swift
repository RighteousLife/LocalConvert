import Foundation
import CoreGraphics
import CoreImage
@preconcurrency import Vision

// MARK: - Apple Vision Background Removal Engine (On-Device Foreground Instance Segmentation)

enum VisionBackgroundRemovalEngine {

    struct CutoutResult: Sendable {
        let cgImage: CGImage
        let subjectBounds: CGRect
        let didCropToSubject: Bool
    }

    struct ExportResult: Sendable {
        let outputURL: URL
        let cutout: CutoutResult
        let effectiveFormat: FileFormat
    }

    /// Generates an L8 foreground mask via Apple Vision (`VNGenerateForegroundInstanceMaskRequest`).
    static func computeSubjectMask(cgImage: CGImage) async throws -> CGImage {
        try Task.checkCancellation()
        guard cgImage.width > 0, cgImage.height > 0 else {
            throw ConversionError.invalidInput(String(localized: "Cannot remove background from a zero-sized image."))
        }

        let request = VNGenerateForegroundInstanceMaskRequest()
        let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])
        try handler.perform([request])

        try Task.checkCancellation()
        guard let observation = request.results?.first, !observation.allInstances.isEmpty else {
            throw ConversionError.engineExecutionFailed(
                String(localized: "No foreground subject could be detected for background removal."),
                underlyingError: nil
            )
        }

        let maskBuffer = try observation.generateScaledMaskForImage(
            forInstances: observation.allInstances,
            from: handler
        )
        let ciMask = CIImage(cvPixelBuffer: maskBuffer)
        let maskCS = CGColorSpaceCreateDeviceGray()
        let ciContext = ImageProcessor.sharedCIContext(for: maskCS)
        let renderedMask = autoreleasepool {
            ciContext.createCGImage(ciMask, from: ciMask.extent, format: .L8, colorSpace: maskCS)
        }
        guard let renderedMask else {
            throw ConversionError.engineExecutionFailed(
                String(localized: "Failed to rasterize foreground segmentation mask."),
                underlyingError: nil
            )
        }
        return renderedMask
    }

    /// Computes tight foreground bounding box in top-left pixel coordinates matching `CGImage.cropping(to:)`.
    static func subjectBoundingBox(
        in maskCGImage: CGImage,
        alphaThreshold: UInt8 = 16
    ) -> CGRect? {
        let width = maskCGImage.width
        let height = maskCGImage.height
        guard width > 0, height > 0 else { return nil }

        let bytesPerRow = width
        var pixels = [UInt8](repeating: 0, count: width * height)
        let grayCS = CGColorSpaceCreateDeviceGray()
        guard let ctx = CGContext(
            data: &pixels,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: bytesPerRow,
            space: grayCS,
            bitmapInfo: CGImageAlphaInfo.none.rawValue
        ) else {
            return nil
        }

        ctx.interpolationQuality = .none
        ctx.draw(maskCGImage, in: CGRect(x: 0, y: 0, width: width, height: height))

        var minX = width
        var minY = height
        var maxX = -1
        var maxY = -1

        for y in 0..<height {
            let rowOffset = y * bytesPerRow
            for x in 0..<width where pixels[rowOffset + x] >= alphaThreshold {
                if x < minX { minX = x }
                if x > maxX { maxX = x }
                if y < minY { minY = y }
                if y > maxY { maxY = y }
            }
        }

        guard maxX >= minX, maxY >= minY else { return nil }
        return CGRect(
            x: minX,
            y: minY,
            width: (maxX - minX) + 1,
            height: (maxY - minY) + 1
        )
    }

    /// Composites a foreground subject mask with Transparent, Solid Color, or Blurred Background modes,
    /// optional edge feathering (0...4px+), and optional Crop-to-Subject-Bounds with padding.
    static func composite(
        cgImage: CGImage,
        rawMaskCGImage: CGImage,
        config: ImageBackgroundRemovalConfig
    ) throws -> CutoutResult {
        guard cgImage.width > 0, cgImage.height > 0 else {
            throw ConversionError.invalidInput(String(localized: "Cannot remove background from a zero-sized image."))
        }

        let fullExtent = CGRect(x: 0, y: 0, width: cgImage.width, height: cgImage.height)
        guard config.enabled else {
            return CutoutResult(cgImage: cgImage, subjectBounds: fullExtent, didCropToSubject: false)
        }

        let ciInput = CIImage(cgImage: cgImage)
        var ciMask = CIImage(cgImage: rawMaskCGImage)

        if ciMask.extent.size != ciInput.extent.size {
            let sx = ciInput.extent.width / max(1.0, ciMask.extent.width)
            let sy = ciInput.extent.height / max(1.0, ciMask.extent.height)
            ciMask = ciMask.transformed(by: CGAffineTransform(scaleX: sx, y: sy))
        }

        // Edge feathering / softness (0.0 ... 8.0 px)
        let featherRadius = max(0.0, min(8.0, config.edgeRefinement))
        if featherRadius > 0.05 {
            ciMask = ciMask
                .clampedToExtent()
                .applyingGaussianBlur(sigma: featherRadius * 0.55)
                .cropped(to: ciInput.extent)
        }

        let background: CIImage
        switch config.fillMode {
        case .transparent:
            background = CIImage(color: CIColor(red: 0, green: 0, blue: 0, alpha: 0))
                .cropped(to: ciInput.extent)
        case .solidColor:
            let c = config.solidColor
            background = CIImage(color: CIColor(red: c.red, green: c.green, blue: c.blue, alpha: c.alpha))
                .cropped(to: ciInput.extent)
        case .blurredBackground:
            let sigma = max(1.0, min(50.0, config.blurRadius))
            background = ciInput
                .clampedToExtent()
                .applyingGaussianBlur(sigma: sigma)
                .cropped(to: ciInput.extent)
        }

        guard let blend = CIFilter(name: "CIBlendWithMask") else {
            throw ConversionError.engineExecutionFailed("CoreImage CIBlendWithMask filter is unavailable.", underlyingError: nil)
        }
        blend.setValue(ciInput, forKey: kCIInputImageKey)
        blend.setValue(background, forKey: kCIInputBackgroundImageKey)
        blend.setValue(ciMask, forKey: kCIInputMaskImageKey)

        guard let outputCI = blend.outputImage?.cropped(to: ciInput.extent) else {
            throw ConversionError.engineExecutionFailed(
                String(localized: "Failed to composite foreground segmentation mask."),
                underlyingError: nil
            )
        }

        let cs = (cgImage.colorSpace?.model == .rgb ? cgImage.colorSpace : nil)
            ?? CGColorSpace(name: CGColorSpace.sRGB)!
        let targetFormat = ImageProcessor.ciRenderFormat(for: cgImage)
        var outputCG = autoreleasepool { () -> CGImage? in
            let ciContext = ImageProcessor.sharedCIContext(for: cs)
            let rendered = ciContext.createCGImage(outputCI, from: ciInput.extent, format: targetFormat, colorSpace: cs)
            if cgImage.width * cgImage.height >= 16_000_000 {
                ciContext.clearCaches()
            }
            return rendered
        }
        guard var renderedCG = outputCG else {
            throw ConversionError.engineExecutionFailed(
                String(localized: "Failed to render background-removed image."),
                underlyingError: nil
            )
        }

        let maskBoxInMaskCoords = subjectBoundingBox(in: rawMaskCGImage) ?? CGRect(
            x: 0,
            y: 0,
            width: rawMaskCGImage.width,
            height: rawMaskCGImage.height
        )
        let sx = Double(cgImage.width) / Double(max(1, rawMaskCGImage.width))
        let sy = Double(cgImage.height) / Double(max(1, rawMaskCGImage.height))
        let subjectInImage = CGRect(
            x: (maskBoxInMaskCoords.minX * sx).rounded(.down),
            y: (maskBoxInMaskCoords.minY * sy).rounded(.down),
            width: max(1.0, (maskBoxInMaskCoords.width * sx).rounded(.up)),
            height: max(1.0, (maskBoxInMaskCoords.height * sy).rounded(.up))
        ).intersection(fullExtent)

        var didCrop = false
        if config.cropToSubjectBounds, !subjectInImage.isEmpty {
            let pad = CGFloat(max(0, min(200, config.cropPaddingPixels)))
            let paddedRect = subjectInImage
                .insetBy(dx: -pad, dy: -pad)
                .intersection(fullExtent)
                .integral
            if paddedRect.width >= 1, paddedRect.height >= 1,
               paddedRect != fullExtent,
               let cropped = renderedCG.cropping(to: paddedRect) {
                renderedCG = cropped
                didCrop = true
            }
        }
        outputCG = renderedCG

        return CutoutResult(
            cgImage: outputCG ?? renderedCG,
            subjectBounds: subjectInImage,
            didCropToSubject: didCrop
        )
    }

    /// Runs full on-device Vision foreground segmentation and compositing asynchronously with cancellation checks.
    static func removeBackground(
        cgImage: CGImage,
        config: ImageBackgroundRemovalConfig
    ) async throws -> CutoutResult {
        try Task.checkCancellation()
        guard config.enabled else {
            return CutoutResult(
                cgImage: cgImage,
                subjectBounds: CGRect(x: 0, y: 0, width: cgImage.width, height: cgImage.height),
                didCropToSubject: false
            )
        }
        let rawMask = try await computeSubjectMask(cgImage: cgImage)
        try Task.checkCancellation()
        return try composite(cgImage: cgImage, rawMaskCGImage: rawMask, config: config)
    }

    /// Non-destructive standalone cutout export using LC-001 atomic temp staging + reservation commit.
    static func exportCutout(
        sourceURL: URL,
        outputDirectory: URL,
        outputFormat: FileFormat,
        config: ImageBackgroundRemovalConfig,
        quality: Double = 0.92,
        policy: ExistingFileHandling = .createUnique,
        autoSwitchNonAlphaToPNG: Bool = true
    ) async throws -> ExportResult {
        try Task.checkCancellation()
        guard FileManager.default.isWritableFile(atPath: outputDirectory.path) else {
            throw ConversionError.outputDirectoryNotWritable(outputDirectory)
        }

        let effectiveFormat: FileFormat = {
            if config.fillMode == .transparent,
               autoSwitchNonAlphaToPNG,
               !FormatCapabilityRegistry.shared.capability(for: outputFormat).supportsTransparency {
                return .png
            }
            return outputFormat
        }()

        let decoded = try await ImageProcessingService.decodeInputImageWithRAW(url: sourceURL)
        try Task.checkCancellation()

        var effectiveConfig = config
        effectiveConfig.enabled = true
        let cutout = try await removeBackground(cgImage: decoded.cgImage, config: effectiveConfig)
        try Task.checkCancellation()

        let encodedData = try ImageProcessor.encodeToMemory(
            cgImage: cutout.cgImage,
            format: effectiveFormat,
            quality: quality,
            lossless: (effectiveFormat == .png || effectiveFormat == .tiff),
            sourceProperties: nil,
            preserveMetadata: false
        )

        let baseName = "\(sourceURL.deletingPathExtension().lastPathComponent)_cutout"
        let reservedURL = try OutputReservationCoordinator.reserveUniqueOutputURL(
            directory: outputDirectory,
            baseName: baseName,
            extension: effectiveFormat.fileExtension,
            sourceURL: sourceURL,
            policy: policy
        )

        let tempURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("localconvert-cutout-\(UUID().uuidString)")
            .appendingPathExtension(effectiveFormat.fileExtension)
        defer { try? FileManager.default.removeItem(at: tempURL) }

        do {
            try encodedData.write(to: tempURL, options: .atomic)
            let committedURL = try OutputReservationCoordinator.moveOrReplaceTempFile(
                tempURL,
                to: reservedURL,
                policy: policy
            )
            return ExportResult(outputURL: committedURL, cutout: cutout, effectiveFormat: effectiveFormat)
        } catch {
            OutputReservationCoordinator.releaseReservedOutputURL(reservedURL)
            throw error
        }
    }
}
