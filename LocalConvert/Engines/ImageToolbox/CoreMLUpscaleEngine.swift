import Foundation
import CoreGraphics
import CoreImage
import CoreVideo
import CoreML

// MARK: - Tiled CoreML Super-Resolution Engine

enum CoreMLUpscaleEngine {

    struct TilePlan: Sendable, Equatable {
        let sourceRect: CGRect
        let outputRect: CGRect
        let featherLeft: Int
        let featherTop: Int
        let featherRight: Int
        let featherBottom: Int
    }

    /// Computes deterministic overlapping source/output tile rectangles with feather margins
    /// restricted to interior boundaries so outer edges remain full weight without seams.
    static func computeTileGrid(
        imageWidth: Int,
        imageHeight: Int,
        tileSize: Int = 512,
        overlap: Int = 32,
        scale: Int = 2
    ) -> [TilePlan] {
        guard imageWidth > 0, imageHeight > 0 else { return [] }
        let safeScale = max(1, scale)
        let safeTile = max(32, tileSize)
        let safeOverlap = max(0, min(overlap, safeTile / 4))
        let step = max(1, safeTile - (safeOverlap * 2))

        var xStarts: [Int] = []
        var x = 0
        while true {
            let maxStart = max(0, imageWidth - safeTile)
            let clamped = min(x, maxStart)
            if xStarts.last != clamped {
                xStarts.append(clamped)
            }
            if clamped + safeTile >= imageWidth || maxStart == 0 {
                break
            }
            x += step
        }

        var yStarts: [Int] = []
        var y = 0
        while true {
            let maxStart = max(0, imageHeight - safeTile)
            let clamped = min(y, maxStart)
            if yStarts.last != clamped {
                yStarts.append(clamped)
            }
            if clamped + safeTile >= imageHeight || maxStart == 0 {
                break
            }
            y += step
        }

        var plans: [TilePlan] = []
        plans.reserveCapacity(xStarts.count * yStarts.count)

        let outFeather = safeOverlap * safeScale
        for sy in yStarts {
            let sh = min(safeTile, imageHeight - sy)
            let hasTopNeighbor = sy > 0
            let hasBottomNeighbor = (sy + sh) < imageHeight

            for sx in xStarts {
                let sw = min(safeTile, imageWidth - sx)
                let hasLeftNeighbor = sx > 0
                let hasRightNeighbor = (sx + sw) < imageWidth

                let srcRect = CGRect(x: sx, y: sy, width: sw, height: sh)
                let outRect = CGRect(
                    x: sx * safeScale,
                    y: sy * safeScale,
                    width: sw * safeScale,
                    height: sh * safeScale
                )

                plans.append(
                    TilePlan(
                        sourceRect: srcRect,
                        outputRect: outRect,
                        featherLeft: hasLeftNeighbor ? outFeather : 0,
                        featherTop: hasTopNeighbor ? outFeather : 0,
                        featherRight: hasRightNeighbor ? outFeather : 0,
                        featherBottom: hasBottomNeighbor ? outFeather : 0
                    )
                )
            }
        }
        return plans
    }

    /// Computes normalized linear feathering blend weight for pixel `(x, y)` inside an output tile.
    static func blendWeight(
        x: Int,
        y: Int,
        width: Int,
        height: Int,
        featherLeft: Int,
        featherTop: Int,
        featherRight: Int,
        featherBottom: Int
    ) -> Float {
        var wx: Float = 1.0
        if featherLeft > 0, x < featherLeft {
            wx = min(wx, Float(x + 1) / Float(featherLeft + 1))
        }
        if featherRight > 0, (width - 1 - x) < featherRight {
            wx = min(wx, Float(width - x) / Float(featherRight + 1))
        }

        var wy: Float = 1.0
        if featherTop > 0, y < featherTop {
            wy = min(wy, Float(y + 1) / Float(featherTop + 1))
        }
        if featherBottom > 0, (height - 1 - y) < featherBottom {
            wy = min(wy, Float(height - y) / Float(featherBottom + 1))
        }
        return max(0.001, wx * wy)
    }

    /// Runs tiled CoreML inference (`computeUnits = .all`) with overlapping feathered blending and cancellation checks.
    static func upscale(
        cgImage: CGImage,
        descriptor: CoreMLUpscaleModelDescriptor,
        modelURL: URL,
        targetWidth: Int? = nil,
        targetHeight: Int? = nil,
        progress: (@Sendable (Double, String) -> Void)? = nil
    ) async throws -> CGImage {
        try Task.checkCancellation()
        guard cgImage.width > 0, cgImage.height > 0 else {
            throw ConversionError.invalidInput(String(localized: "Cannot upscale zero-sized image."))
        }

        let config = MLModelConfiguration()
        config.computeUnits = .all
        let model: MLModel
        do {
            model = try MLModel(contentsOf: modelURL, configuration: config)
        } catch {
            throw CoreMLUpscaleError.inferenceFailed(error.localizedDescription)
        }

        let scale = max(1, descriptor.scaleFactor)
        let preferredTile = min(
            descriptor.inputWidth ?? 512,
            descriptor.inputHeight ?? 512
        )
        let tileSize = max(64, min(512, preferredTile))
        let overlap = (descriptor.inputWidth != nil || descriptor.inputHeight != nil)
            ? max(8, min(32, tileSize / 8))
            : 32

        let plans = computeTileGrid(
            imageWidth: cgImage.width,
            imageHeight: cgImage.height,
            tileSize: tileSize,
            overlap: overlap,
            scale: scale
        )
        guard !plans.isEmpty else {
            throw CoreMLUpscaleError.inferenceFailed("Empty tile grid.")
        }

        let outW = cgImage.width * scale
        let outH = cgImage.height * scale
        let pixelCount = outW * outH
        var accumR = [Float](repeating: 0, count: pixelCount)
        var accumG = [Float](repeating: 0, count: pixelCount)
        var accumB = [Float](repeating: 0, count: pixelCount)
        var accumA = [Float](repeating: 0, count: pixelCount)
        var accumW = [Float](repeating: 0, count: pixelCount)

        for (index, plan) in plans.enumerated() {
            try Task.checkCancellation()
            progress?(
                Double(index) / Double(plans.count),
                String(localized: "Running CoreML super-resolution tile \(index + 1)/\(plans.count)...")
            )

            try autoreleasepool {
                guard let tileCrop = cgImage.cropping(to: plan.sourceRect) else {
                    throw CoreMLUpscaleError.inferenceFailed("Failed to extract source tile.")
                }

                let modelInW = descriptor.inputWidth ?? Int(plan.sourceRect.width)
                let modelInH = descriptor.inputHeight ?? Int(plan.sourceRect.height)
                let preparedInput: CGImage
                if tileCrop.width != modelInW || tileCrop.height != modelInH {
                    preparedInput = try ImageProcessor.resampleCGImage(
                        tileCrop,
                        width: modelInW,
                        height: modelInH,
                        method: .lanczos,
                        sharpenAmount: 0.0
                    )
                } else {
                    preparedInput = tileCrop
                }

                let inputBuffer = try Self.makePixelBuffer(from: preparedInput)
                let provider = try MLDictionaryFeatureProvider(dictionary: [
                    descriptor.inputFeatureName: MLFeatureValue(pixelBuffer: inputBuffer)
                ])
                let prediction = try model.prediction(from: provider)
                guard let outBuffer = prediction.featureValue(for: descriptor.outputFeatureName)?.imageBufferValue else {
                    throw CoreMLUpscaleError.incompatibleModelIO("Missing output pixel buffer.")
                }

                let expectedTileW = Int(plan.outputRect.width)
                let expectedTileH = Int(plan.outputRect.height)
                let rawOutTile = try Self.cgImage(from: outBuffer)
                let alignedOutTile: CGImage
                if rawOutTile.width != expectedTileW || rawOutTile.height != expectedTileH {
                    alignedOutTile = try ImageProcessor.resampleCGImage(
                        rawOutTile,
                        width: expectedTileW,
                        height: expectedTileH,
                        method: .lanczos,
                        sharpenAmount: 0.0
                    )
                } else {
                    alignedOutTile = rawOutTile
                }

                let rgbaBytes = try Self.extractRGBA8Bytes(from: alignedOutTile)
                let originX = Int(plan.outputRect.minX)
                let originY = Int(plan.outputRect.minY)
                let tw = alignedOutTile.width
                let th = alignedOutTile.height

                for ty in 0..<th {
                    let dy = originY + ty
                    guard dy >= 0 && dy < outH else { continue }
                    let dstRow = dy * outW
                    let srcRow = ty * tw * 4
                    for tx in 0..<tw {
                        let dx = originX + tx
                        guard dx >= 0 && dx < outW else { continue }
                        let w = blendWeight(
                            x: tx,
                            y: ty,
                            width: tw,
                            height: th,
                            featherLeft: plan.featherLeft,
                            featherTop: plan.featherTop,
                            featherRight: plan.featherRight,
                            featherBottom: plan.featherBottom
                        )
                        let sIdx = srcRow + (tx * 4)
                        let dIdx = dstRow + dx
                        accumR[dIdx] += Float(rgbaBytes[sIdx]) * w
                        accumG[dIdx] += Float(rgbaBytes[sIdx + 1]) * w
                        accumB[dIdx] += Float(rgbaBytes[sIdx + 2]) * w
                        accumA[dIdx] += Float(rgbaBytes[sIdx + 3]) * w
                        accumW[dIdx] += w
                    }
                }
            }
        }

        try Task.checkCancellation()
        var finalBytes = [UInt8](repeating: 0, count: pixelCount * 4)
        for i in 0..<pixelCount {
            let w = max(0.0001, accumW[i])
            let bIdx = i * 4
            finalBytes[bIdx] = UInt8(max(0, min(255, Int((accumR[i] / w).rounded()))))
            finalBytes[bIdx + 1] = UInt8(max(0, min(255, Int((accumG[i] / w).rounded()))))
            finalBytes[bIdx + 2] = UInt8(max(0, min(255, Int((accumB[i] / w).rounded()))))
            finalBytes[bIdx + 3] = UInt8(max(0, min(255, Int((accumA[i] / w).rounded()))))
        }

        let cs = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: &finalBytes,
            width: outW,
            height: outH,
            bitsPerComponent: 8,
            bytesPerRow: outW * 4,
            space: cs,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ), let stitched = ctx.makeImage() else {
            throw CoreMLUpscaleError.inferenceFailed("Failed to assemble stitched super-resolution image.")
        }

        progress?(1.0, String(localized: "CoreML super-resolution complete"))

        if let targetW = targetWidth, let targetH = targetHeight,
           (targetW != stitched.width || targetH != stitched.height) {
            return try ImageProcessor.resampleCGImage(
                stitched,
                width: targetW,
                height: targetH,
                method: .lanczos,
                sharpenAmount: 0.0
            )
        }
        return stitched
    }

    // MARK: - Pixel Buffer / CGImage Conversion Helpers

    private static func makePixelBuffer(from cgImage: CGImage) throws -> CVPixelBuffer {
        var pixelBuffer: CVPixelBuffer?
        let attrs: [CFString: Any] = [
            kCVPixelBufferCGImageCompatibilityKey: true,
            kCVPixelBufferCGBitmapContextCompatibilityKey: true
        ]
        let status = CVPixelBufferCreate(
            kCFAllocatorDefault,
            cgImage.width,
            cgImage.height,
            kCVPixelFormatType_32ARGB,
            attrs as CFDictionary,
            &pixelBuffer
        )
        guard status == kCVReturnSuccess, let buffer = pixelBuffer else {
            throw CoreMLUpscaleError.inferenceFailed("Unable to allocate CVPixelBuffer.")
        }

        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        guard let base = CVPixelBufferGetBaseAddress(buffer) else {
            throw CoreMLUpscaleError.inferenceFailed("Missing CVPixelBuffer base address.")
        }

        let cs = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: base,
            width: cgImage.width,
            height: cgImage.height,
            bitsPerComponent: 8,
            bytesPerRow: CVPixelBufferGetBytesPerRow(buffer),
            space: cs,
            bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue
        ) else {
            throw CoreMLUpscaleError.inferenceFailed("Unable to create pixel buffer CGContext.")
        }
        ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: cgImage.width, height: cgImage.height))
        return buffer
    }

    private static func cgImage(from pixelBuffer: CVPixelBuffer) throws -> CGImage {
        CVPixelBufferLockBaseAddress(pixelBuffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, .readOnly) }
        let width = CVPixelBufferGetWidth(pixelBuffer)
        let height = CVPixelBufferGetHeight(pixelBuffer)
        guard width > 0, height > 0 else {
            throw CoreMLUpscaleError.inferenceFailed("Output pixel buffer is empty.")
        }
        let ciImage = CIImage(cvPixelBuffer: pixelBuffer)
        let cs = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        let ctx = ImageProcessor.sharedCIContext(for: cs)
        guard let cg = ctx.createCGImage(ciImage, from: ciImage.extent, format: .RGBA8, colorSpace: cs) else {
            throw CoreMLUpscaleError.inferenceFailed("Failed to convert output CVPixelBuffer.")
        }
        return cg
    }

    private static func extractRGBA8Bytes(from cgImage: CGImage) throws -> [UInt8] {
        let w = cgImage.width
        let h = cgImage.height
        var bytes = [UInt8](repeating: 0, count: w * h * 4)
        let cs = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: &bytes,
            width: w,
            height: h,
            bitsPerComponent: 8,
            bytesPerRow: w * 4,
            space: cs,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            throw CoreMLUpscaleError.inferenceFailed("Failed to read output tile pixels.")
        }
        ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: w, height: h))
        return bytes
    }
}
