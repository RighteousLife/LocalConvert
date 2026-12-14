import XCTest
import AppKit
import CoreGraphics
import ImageIO
import SwiftUI
import UniformTypeIdentifiers
@testable import LocalConvert

@MainActor
final class Milestone46QuickClipboardAndPresetsTests: XCTestCase {

    private var tempDir: URL!

    override func setUp() async throws {
        continueAfterFailure = false
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("LocalConvert-M46-Tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        if let tempDir {
            try? FileManager.default.removeItem(at: tempDir)
        }
        tempDir = nil
    }

    // MARK: - Helpers

    /// Generates a noisy high-entropy opaque PNG image so PNG encoding is large and JPEG optimization clearly reduces size.
    private func makeNoisyPNGData(width: Int, height: Int) throws -> Data {
        let bytesPerRow = width * 4
        var pixels = [UInt8](repeating: 255, count: bytesPerRow * height)
        var state: UInt64 = 0x5EED_CAFE_BEEF_1234
        for y in 0..<height {
            for x in 0..<width {
                state = state &* 6364136223846793005 &+ 1442695040888963407
                let r = UInt8((state >> 16) & 0xFF)
                let g = UInt8(((state >> 24) ^ UInt64(x & 0xFF)) & 0xFF)
                let b = UInt8(((state >> 32) ^ UInt64(y & 0xFF)) & 0xFF)
                let idx = y * bytesPerRow + x * 4
                pixels[idx] = r
                pixels[idx + 1] = g
                pixels[idx + 2] = b
                pixels[idx + 3] = 255
            }
        }

        let bitmapInfo = CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue
        guard let ctx = CGContext(
            data: &pixels,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: bytesPerRow,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: bitmapInfo
        ), let cgImage = ctx.makeImage() else {
            throw NSError(domain: "M46Test", code: 1, userInfo: [NSLocalizedDescriptionKey: "Failed to build CGImage"])
        }

        let mutableData = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(
            mutableData as CFMutableData,
            UTType.png.identifier as CFString,
            1,
            nil
        ) else {
            throw NSError(domain: "M46Test", code: 2, userInfo: [NSLocalizedDescriptionKey: "Failed to create PNG destination"])
        }
        CGImageDestinationAddImage(dest, cgImage, nil)
        guard CGImageDestinationFinalize(dest), mutableData.length > 0 else {
            throw NSError(domain: "M46Test", code: 3, userInfo: [NSLocalizedDescriptionKey: "Failed to finalize PNG"])
        }
        return mutableData as Data
    }

    private func decodePixelDimensions(from pasteboard: NSPasteboard) -> (width: Int, height: Int)? {
        let jpegType = NSPasteboard.PasteboardType(UTType.jpeg.identifier)
        let data = pasteboard.data(forType: jpegType)
            ?? pasteboard.data(forType: .png)
            ?? pasteboard.data(forType: .tiff)
        guard let data,
              let source = CGImageSourceCreateWithData(data as CFData, nil),
              let cgImage = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
            return nil
        }
        return (cgImage.width, cgImage.height)
    }

    // MARK: - 1. ClipboardImageOptimizerService Tests

    func testOptimizeClipboardImageCompressesLargePNGAndWritesValidImage() async throws {
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }

        let pngData = try makeNoisyPNGData(width: 640, height: 480)
        pasteboard.clearContents()
        pasteboard.declareTypes([.png], owner: nil)
        XCTAssertTrue(pasteboard.setData(pngData, forType: .png))

        let result = try await ClipboardImageOptimizerService.optimizeClipboardImage(
            downscaleRetina: false,
            pasteboard: pasteboard
        )

        XCTAssertEqual(result.originalBytes, Int64(pngData.count))
        XCTAssertLessThan(result.optimizedBytes, result.originalBytes)
        XCTAssertGreaterThan(result.percentSaved, 0)
        XCTAssertFalse(result.didDownscale)
        XCTAssertTrue(result.didReplacePasteboard)
        XCTAssertEqual(result.outputWidth, 640)
        XCTAssertEqual(result.outputHeight, 480)
        XCTAssertFalse(result.feedbackMessage.isEmpty)

        // Verify a valid decodable image was written back to the isolated pasteboard
        let dims = decodePixelDimensions(from: pasteboard)
        XCTAssertEqual(dims?.width, 640)
        XCTAssertEqual(dims?.height, 480)
        XCTAssertNotNil(NSImage(pasteboard: pasteboard))
    }

    func testOptimizeClipboardImageRetinaDownscaleHalvesDimensions() async throws {
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }

        let pngData = try makeNoisyPNGData(width: 800, height: 600)
        pasteboard.clearContents()
        pasteboard.declareTypes([.png], owner: nil)
        XCTAssertTrue(pasteboard.setData(pngData, forType: .png))

        let result = try await ClipboardImageOptimizerService.optimizeClipboardImage(
            downscaleRetina: true,
            pasteboard: pasteboard
        )

        XCTAssertTrue(result.didDownscale)
        XCTAssertTrue(result.didReplacePasteboard)
        XCTAssertEqual(result.outputWidth, 400)
        XCTAssertEqual(result.outputHeight, 300)
        XCTAssertLessThan(result.optimizedBytes, result.originalBytes)

        let dims = decodePixelDimensions(from: pasteboard)
        XCTAssertEqual(dims?.width, 400)
        XCTAssertEqual(dims?.height, 300)
    }

    func testOptimizeClipboardImageEmptyPasteboardReturnsGracefulError() async {
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        pasteboard.clearContents()

        do {
            _ = try await ClipboardImageOptimizerService.optimizeClipboardImage(
                downscaleRetina: false,
                pasteboard: pasteboard
            )
            XCTFail("Expected ClipboardImageOptimizerError.noImageOnClipboard")
        } catch let error as ClipboardImageOptimizerError {
            XCTAssertEqual(error, .noImageOnClipboard)
            XCTAssertFalse((error.errorDescription ?? "").isEmpty)
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
    }

    // MARK: - 2. OutputClipboardCopyHelper Tests

    func testOutputClipboardCopyHelperNonImageWritesFileURL() throws {
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }

        let txtURL = tempDir.appendingPathComponent("sample.txt")
        try Data("LocalConvert M46 output".utf8).write(to: txtURL)

        let ok = OutputClipboardCopyHelper.copyFileToPasteboard(txtURL, pasteboard: pasteboard)
        XCTAssertTrue(ok)

        let readURLs = pasteboard.readObjects(
            forClasses: [NSURL.self],
            options: [.urlReadingFileURLsOnly: true]
        ) as? [URL]
        XCTAssertEqual(readURLs?.first?.standardizedFileURL, txtURL.standardizedFileURL)
        XCTAssertNil(pasteboard.data(forType: .png))
    }

    func testOutputClipboardCopyHelperImageWritesFileURLAndImageRepresentation() throws {
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }

        let pngURL = tempDir.appendingPathComponent("output.png")
        let pngData = try makeNoisyPNGData(width: 120, height: 80)
        try pngData.write(to: pngURL)

        let ok = OutputClipboardCopyHelper.copyFileToPasteboard(pngURL, pasteboard: pasteboard)
        XCTAssertTrue(ok)

        let readURLs = pasteboard.readObjects(
            forClasses: [NSURL.self],
            options: [.urlReadingFileURLsOnly: true]
        ) as? [URL]
        XCTAssertEqual(readURLs?.first?.standardizedFileURL, pngURL.standardizedFileURL)

        let readImages = pasteboard.readObjects(forClasses: [NSImage.self], options: nil) as? [NSImage]
        XCTAssertNotNil(readImages?.first)
        XCTAssertNotNil(pasteboard.data(forType: .png))
    }

    func testOutputClipboardCopyHelperMissingFileReturnsFalse() {
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }

        let missingURL = tempDir.appendingPathComponent("does-not-exist.png")
        XCTAssertFalse(OutputClipboardCopyHelper.copyFileToPasteboard(missingURL, pasteboard: pasteboard))
    }

    // MARK: - 3. PlatformTargetSizePresetBar & Command Palette Tests

    func testPlatformTargetSizePresetMappingsAndLayoutInEnglishAndTurkish() {
        let defaults = PlatformTargetSizePreset.defaults
        XCTAssertEqual(defaults.map(\.megabytes), [2.0, 10.0, 25.0])

        var currentMB: Double = 0
        let binding = Binding<Double>(
            get: { currentMB },
            set: { currentMB = $0 }
        )

        for preset in defaults {
            binding.wrappedValue = preset.megabytes
            XCTAssertEqual(currentMB, preset.megabytes, accuracy: 0.001)
        }

        for localeID in ["en", "tr"] {
            let view = PlatformTargetSizePresetBar(selectedMB: binding)
                .padding()
                .frame(width: 820, height: 580, alignment: .topLeading)
                .environment(\.locale, Locale(identifier: localeID))

            let host = NSHostingController(rootView: view)
            host.view.frame = NSRect(x: 0, y: 0, width: 820, height: 580)
            host.view.layoutSubtreeIfNeeded()
            XCTAssertFalse(host.view.fittingSize.width.isNaN)
            XCTAssertFalse(host.view.fittingSize.height.isNaN)
            XCTAssertLessThanOrEqual(host.view.fittingSize.width, 820.5)
        }
    }

    func testCommandPaletteCatalogRegistersClipboardOptimizerActions() {
        let items = CommandPaletteCatalog.buildItems(presets: [], pipelines: [], locale: Locale(identifier: "en"))
        XCTAssertTrue(items.contains { $0.action == .clipboardOptimizeImage(downscaleRetina: false) })
        XCTAssertTrue(items.contains { $0.action == .clipboardOptimizeImage(downscaleRetina: true) })
    }
}
