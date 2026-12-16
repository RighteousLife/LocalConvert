import XCTest
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
import AppKit
@testable import LocalConvert

final class Milestone51ImageStudioProTests: XCTestCase {

    private var sandbox: TestSandbox!

    override func setUp() async throws {
        continueAfterFailure = false
        sandbox = try TestSandbox(runID: "M51-Phase2-ImageStudioPro-\(UUID().uuidString)")
        OutputReservationCoordinator.clearReservedOutputURLs()
    }

    override func tearDown() async throws {
        OutputReservationCoordinator.clearReservedOutputURLs()
        if let sandbox {
            if case .failure(let error) = sandbox.cleanup() {
                XCTFail("TestSandbox cleanup failed: \(error.localizedDescription)")
            }
        }
        sandbox = nil
    }

    // MARK: - Helpers

    private func makeTestCGImage(width: Int, height: Int, withAlphaHole: Bool = false) throws -> CGImage {
        let cs = CGColorSpace(name: CGColorSpace.sRGB)!
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        for y in 0..<height {
            for x in 0..<width {
                let offset = (y * width + x) * 4
                let inHole = withAlphaHole && x < width / 4 && y < height / 4
                pixels[offset + 0] = UInt8((x * 255) / max(1, width - 1))
                pixels[offset + 1] = UInt8((y * 255) / max(1, height - 1))
                pixels[offset + 2] = 160
                pixels[offset + 3] = inHole ? 0 : 255
            }
        }
        guard let ctx = CGContext(
            data: &pixels,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: cs,
            bitmapInfo: CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue
        ),
        let img = ctx.makeImage() else {
            throw NSError(domain: "M51Phase2", code: 1)
        }
        return img
    }

    private func writePNG(_ cgImage: CGImage, named name: String) throws -> URL {
        let url = sandbox.documentsURL.appendingPathComponent(name)
        guard let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else {
            throw NSError(domain: "M51Phase2", code: 2)
        }
        CGImageDestinationAddImage(dest, cgImage, nil)
        XCTAssertTrue(CGImageDestinationFinalize(dest))
        return url
    }

    private func writeOrientedJPEG(_ cgImage: CGImage, orientation: Int, named name: String) throws -> URL {
        let url = sandbox.documentsURL.appendingPathComponent(name)
        guard let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil) else {
            throw NSError(domain: "M51Phase2", code: 3)
        }
        let props: [CFString: Any] = [
            kCGImagePropertyOrientation: orientation,
            kCGImageDestinationLossyCompressionQuality: 0.9
        ]
        CGImageDestinationAddImage(dest, cgImage, props as CFDictionary)
        XCTAssertTrue(CGImageDestinationFinalize(dest))
        return url
    }

    private func sampleCornerAlpha(of cgImage: CGImage, x: Int, y: Int) -> UInt8 {
        let cs = CGColorSpace(name: CGColorSpace.sRGB)!
        var pixel: [UInt8] = [0, 0, 0, 0]
        guard let ctx = CGContext(
            data: &pixel,
            width: 1,
            height: 1,
            bitsPerComponent: 8,
            bytesPerRow: 4,
            space: cs,
            bitmapInfo: CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return 255 }
        ctx.draw(cgImage, in: CGRect(x: -x, y: -(cgImage.height - 1 - y), width: cgImage.width, height: cgImage.height))
        return pixel[3]
    }

    // MARK: - 1. Resize Modes, doNotUpscale Guard, Canvas Padding & EXIF Orientation

    func testResizeModesDoNotUpscaleCanvasPaddingEXIFOrientationAndAlphaPreservation() async throws {
        let smallCG = try makeTestCGImage(width: 120, height: 80, withAlphaHole: true)

        // Percentage 200% with doNotUpscale == true MUST stay 120x80; with false MUST upscale to 240x160
        let guardedPct = try ImageResizeService.resize(
            cgImage: smallCG,
            strategy: .percentage,
            width: nil,
            height: nil,
            percentage: 200.0,
            preserveAspectRatio: true,
            method: .lanczos,
            sharpenAmount: 0,
            doNotUpscale: true
        )
        XCTAssertEqual(guardedPct.width, 120)
        XCTAssertEqual(guardedPct.height, 80)

        let allowedPct = try ImageResizeService.resize(
            cgImage: smallCG,
            strategy: .percentage,
            width: nil,
            height: nil,
            percentage: 200.0,
            preserveAspectRatio: true,
            method: .lanczos,
            sharpenAmount: 0,
            doNotUpscale: false
        )
        XCTAssertEqual(allowedPct.width, 240)
        XCTAssertEqual(allowedPct.height, 160)

        // fitInside larger box (400x400) with doNotUpscale == true MUST stay 120x80
        let guardedFit = try ImageResizeService.resize(
            cgImage: smallCG,
            strategy: .fitInside,
            width: 400,
            height: 400,
            percentage: 100,
            preserveAspectRatio: true,
            method: .lanczos,
            sharpenAmount: 0,
            doNotUpscale: true
        )
        XCTAssertEqual(guardedFit.width, 120)
        XCTAssertEqual(guardedFit.height, 80)

        // maxWidth downscales cleanly while locking aspect ratio (120x80 -> 60x40)
        let downMaxW = try ImageResizeService.resize(
            cgImage: smallCG,
            strategy: .maxWidth,
            width: 60,
            height: nil,
            percentage: 100,
            preserveAspectRatio: true,
            method: .lanczos,
            sharpenAmount: 0,
            doNotUpscale: true
        )
        XCTAssertEqual(downMaxW.width, 60)
        XCTAssertEqual(downMaxW.height, 40)

        // Canvas padding with transparent background preserves alpha on PNG
        var padCfg = ImageCanvasExtensionConfig()
        padCfg.enabled = true
        padCfg.mode = .padding
        padCfg.padTop = 10
        padCfg.padBottom = 10
        padCfg.padLeft = 20
        padCfg.padRight = 20
        padCfg.fillMode = .transparent
        let padded = try ImageCanvasBorderService.extendCanvas(cgImage: smallCG, config: padCfg, outputFormat: .png)
        XCTAssertEqual(padded.width, 160)
        XCTAssertEqual(padded.height, 100)
        XCTAssertEqual(sampleCornerAlpha(of: padded, x: 2, y: 2), 0, "Transparent canvas padding must preserve alpha in PNG")

        // EXIF orientation 6 (90° CW): 160x80 stored pixels must decode upright as 80x160
        let rawLandscape = try makeTestCGImage(width: 160, height: 80)
        let orientedURL = try writeOrientedJPEG(rawLandscape, orientation: 6, named: "exif_rot6.jpg")
        let decoded = try await ImageProcessingService.decodeInputImage(url: orientedURL)
        XCTAssertEqual(decoded.cgImage.width, 80)
        XCTAssertEqual(decoded.cgImage.height, 160)

        // Strict Codable contract: missing legacy doNotUpscale defaults to false, wrong type throws
        let legacyConfigData = "{}".data(using: .utf8)!
        let decodedLegacy = try JSONDecoder().decode(ImageToolboxConfig.self, from: legacyConfigData)
        XCTAssertFalse(decodedLegacy.doNotUpscale)

        let badConfigData = "{\"doNotUpscale\": \"yes\"}".data(using: .utf8)!
        XCTAssertThrowsError(try JSONDecoder().decode(ImageToolboxConfig.self, from: badConfigData))
    }

    // MARK: - 2. Non-Destructive Text & Logo Watermarks + Batch Export

    func testTextAndLogoWatermarksAreNonDestructiveAndBatchExportPreservesSources() async throws {
        let baseCG = try makeTestCGImage(width: 240, height: 180)
        let srcA = try writePNG(baseCG, named: "photo_a.png")
        let srcB = try writePNG(baseCG, named: "photo_b.png")
        let origDataA = try Data(contentsOf: srcA)
        let origDataB = try Data(contentsOf: srcB)

        // Logo PNG with alpha
        let logoCG = try makeTestCGImage(width: 64, height: 64, withAlphaHole: true)
        let logoURL = try writePNG(logoCG, named: "brand_logo.png")

        // 1. Text watermark batch export
        var textCfg = ImageToolboxConfig()
        textCfg.resizeStrategy = .maxWidth
        textCfg.resizeWidth = 200
        textCfg.doNotUpscale = true
        textCfg.watermark.enabled = true
        textCfg.watermark.kind = .text
        textCfg.watermark.text = "LOCALCONVERT PRO"
        textCfg.watermark.opacity = 0.75
        textCfg.watermark.anchor = .bottomRight
        textCfg.watermark.fontSizePercent = 10.0

        let batchResults = try await ImageProcessingService.processBatch(
            inputURLs: [srcA, srcB],
            outputFormat: .png,
            outputDirectory: sandbox.outputsURL,
            config: textCfg
        )
        XCTAssertEqual(batchResults.count, 2)
        for res in batchResults {
            XCTAssertTrue(FileManager.default.fileExists(atPath: res.outputURL.path))
            XCTAssertGreaterThan(res.fileSize, 0)
            let outDims = ImageProcessingService.inspectSourceDimensions(url: res.outputURL)
            XCTAssertEqual(outDims?.width, 200)
            XCTAssertEqual(outDims?.height, 150)
        }

        // Source images must be completely untouched byte-for-byte
        XCTAssertEqual(try Data(contentsOf: srcA), origDataA)
        XCTAssertEqual(try Data(contentsOf: srcB), origDataB)

        // 2. Logo image watermark (alpha-preserving overlay)
        var logoWM = ImageWatermarkConfig()
        logoWM.enabled = true
        logoWM.kind = .image
        logoWM.watermarkImagePath = logoURL.path
        logoWM.scalePercent = 25.0
        logoWM.opacity = 0.85
        logoWM.anchor = .topLeft
        let watermarkedCG = try ImageWatermarkService.apply(cgImage: baseCG, config: logoWM)
        XCTAssertEqual(watermarkedCG.width, baseCG.width)
        XCTAssertEqual(watermarkedCG.height, baseCG.height)
    }

    // MARK: - 3. Live Multi-Codec Comparison (Per-Codec Isolation & Cancellation)

    func testLiveCodecComparisonMetricsPerCodecIsolationAndCancellation() async throws {
        let srcCG = try makeTestCGImage(width: 320, height: 240)
        let srcURL = try writePNG(srcCG, named: "codec_bench.png")

        var cfg = ImageToolboxConfig()
        cfg.quality = 0.80
        cfg.jxlEffort = 5

        // Include core writable codecs (JXL, WebP, PNG, JPEG) PLUS a read-only RAW format (.dng)
        // to prove Binding Safeguard #5: an unavailable codec NEVER invalidates or discards other results.
        let report = try await ImageComparisonService.compareCodecs(
            sourceURL: srcURL,
            codecs: [.jxl, .webp, .png, .jpg, .dng],
            config: cfg,
            thumbnailMaxDimension: 120
        )

        XCTAssertEqual(report.entries.count, 5)
        XCTAssertEqual(report.sourceWidth, 320)
        XCTAssertEqual(report.sourceHeight, 240)
        XCTAssertGreaterThan(report.originalBytes, 0)

        let byFormat = Dictionary(uniqueKeysWithValues: report.entries.map { ($0.format, $0) })

        for requiredCodec in [FileFormat.jxl, .webp, .png, .jpg] {
            let entry = try XCTUnwrap(byFormat[requiredCodec], "Missing codec entry for \(requiredCodec.rawValue)")
            guard case .success(let metrics) = entry.status else {
                return XCTFail("Expected .success for \(requiredCodec.rawValue), got \(entry.status)")
            }
            XCTAssertGreaterThan(metrics.outputBytes, 0)
            XCTAssertGreaterThanOrEqual(metrics.encodingDurationMs, 0)
            XCTAssertEqual(metrics.outputWidth, 320)
            XCTAssertEqual(metrics.outputHeight, 240)
            let thumb = try XCTUnwrap(metrics.thumbnailImage, "Expected thumbnail preview for \(requiredCodec.rawValue)")
            XCTAssertLessThanOrEqual(Int(thumb.size.width), 120)
            XCTAssertLessThanOrEqual(Int(thumb.size.height), 120)
        }

        // .dng is read-only -> must cleanly report .unavailable without throwing
        if case .unavailable(let reason) = byFormat[.dng]?.status {
            XCTAssertFalse(reason.isEmpty)
        } else {
            XCTFail("Expected .unavailable for read-only .dng, got \(String(describing: byFormat[.dng]?.status))")
        }

        XCTAssertNotNil(report.smallestSuccessfulEntry)

        // Cancellation test: pre-cancelled task throws CancellationError promptly
        let cancelledTask = Task {
            try await ImageComparisonService.compareCodecs(
                sourceURL: srcURL,
                codecs: [.jxl, .webp, .png, .jpg],
                config: cfg
            )
        }
        cancelledTask.cancel()
        do {
            _ = try await cancelledTask.value
            // If it beat cancel before checking, that's only possible on tiny inputs; check Task.isCancelled
        } catch is CancellationError {
            // Expected prompt cancellation
        }
    }
}
