import XCTest
import CoreGraphics
import ImageIO
import CryptoKit
@testable import LocalConvert

@MainActor
final class Milestone50VideoStudioTests: XCTestCase {

    private var sandbox: TestSandbox!

    override func setUp() async throws {
        continueAfterFailure = false
        sandbox = try TestSandbox(runID: "M50-Phase3-Video-\(UUID().uuidString)")
        AppStoragePaths.setTestOverrides(
            sandboxRoot: sandbox.rootURL,
            defaultsSuiteName: sandbox.userDefaultsSuiteName
        )
    }

    override func tearDown() async throws {
        AppStoragePaths.clearTestOverrides()
        if let sandbox {
            if case .failure(let error) = sandbox.cleanup() {
                XCTFail("TestSandbox cleanup failed: \(error.localizedDescription)")
            }
        }
        sandbox = nil
    }

    // MARK: - Helpers

    private func bundledTools() async throws -> (ffmpeg: String, ffprobe: String) {
        let provider = BundledFFmpegProvider(fallbackToSystem: BundledBinarySecurityPolicy.allowsSystemFallback)
        guard let ffmpeg = await provider.findFFmpegPath(),
              let ffprobe = await provider.findFFprobePath() else {
            XCTFail("Bundled FFmpeg and ffprobe must be available")
            throw ConversionError.engineNotAvailable("FFmpeg")
        }
        return (ffmpeg, ffprobe)
    }

    private func runExec(_ path: String, args: [String], timeout: TimeInterval = 60) async throws -> ProcessExecutionOutput {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: path)
        proc.arguments = args
        return try await AsyncProcessRunner.run(proc, stdin: .nullDevice, timeout: timeout)
    }

    /// Creates a 6-second 640x360 H.264/AAC MP4 with distinct color bands:
    /// 0–2s RED, 2–4s GREEN, 4–6s BLUE (for exact timestamp frame verification).
    private func makeColorBandMP4(named name: String) async throws -> URL {
        let (ffmpeg, _) = try await bundledTools()
        let url = sandbox.documentsURL.appendingPathComponent(name)
        let out = try await runExec(ffmpeg, args: [
            "-y", "-hide_banner", "-v", "error",
            "-f", "lavfi", "-i", "color=c=red:s=640x360:r=24:d=2",
            "-f", "lavfi", "-i", "color=c=green:s=640x360:r=24:d=2",
            "-f", "lavfi", "-i", "color=c=blue:s=640x360:r=24:d=2",
            "-f", "lavfi", "-i", "sine=frequency=440:sample_rate=48000:duration=6",
            "-filter_complex", "[0:v][1:v][2:v]concat=n=3:v=1:a=0[v]",
            "-map", "[v]", "-map", "3:a",
            "-c:v", "h264_videotoolbox", "-b:v", "1200k",
            "-pix_fmt", "yuv420p",
            "-c:a", "aac", "-b:a", "128k",
            "-movflags", "+faststart",
            url.path
        ])
        XCTAssertEqual(out.terminationStatus, 0, "Failed creating color-band MP4: \(String(data: out.stderr, encoding: .utf8) ?? "")")
        return url
    }

    private func centerPixelRGB(of cgImage: CGImage) -> (r: UInt8, g: UInt8, b: UInt8) {
        let w = cgImage.width
        let h = cgImage.height
        let cs = CGColorSpaceCreateDeviceRGB()
        var pixel = [UInt8](repeating: 0, count: 4)
        let ctx = CGContext(
            data: &pixel,
            width: 1,
            height: 1,
            bitsPerComponent: 8,
            bytesPerRow: 4,
            space: cs,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        ctx.draw(cgImage, in: CGRect(x: -CGFloat(w / 2), y: -CGFloat(h / 2), width: CGFloat(w), height: CGFloat(h)))
        return (pixel[0], pixel[1], pixel[2])
    }

    private func runningPIDs(matching needle: String) async -> [Int32] {
        guard let out = try? await runExec("/usr/bin/pgrep", args: ["-f", needle], timeout: 10),
              out.terminationStatus == 0 else {
            return []
        }
        let txt = String(data: out.stdout, encoding: .utf8) ?? ""
        return txt.split(whereSeparator: \.isNewline).compactMap { Int32($0.trimmingCharacters(in: .whitespaces)) }
    }

    private func vtTrimTempEntries() -> Set<String> {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: FileManager.default.temporaryDirectory.path)) ?? []
        return Set(names.filter { $0.hasPrefix("LocalConvert-VTTrim") })
    }

    private func sha256Hex(_ url: URL) throws -> String {
        let data = try Data(contentsOf: url, options: .mappedIfSafe)
        return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    // MARK: - Group 6: Video Trim Tests

    func testVideoTrimDurationAccuracyStreamPreservationInvalidRangeAndCancellationCleanup() async throws {
        let (_, ffprobe) = try await bundledTools()
        let srcMP4 = try await makeColorBandMP4(named: "trim_source_6s.mp4")
        let sourceSHA = try sha256Hex(srcMP4)

        // 1. Frame-accurate trim [1.5s ... 4.0s] -> ~2.5s duration, preserves H.264/video + AAC audio
        let frameAccReq = VideoTrimOperationRequest(
            inputURL: srcMP4,
            outputDirectory: sandbox.outputsURL,
            range: VideoTrimRange(startSeconds: 1.5, endSeconds: 4.0, mode: .frameAccurate)
        )
        let faResult = try await VideoToolboxEngine.trimVideo(frameAccReq)
        XCTAssertTrue(FileManager.default.fileExists(atPath: faResult.primaryOutputURL.path))
        let faInfo = try await MediaProbe.probe(url: faResult.primaryOutputURL, ffprobePath: ffprobe)
        XCTAssertTrue(faInfo.hasRealVideo)
        XCTAssertTrue(faInfo.hasAudio, "Trimmed video must preserve audio stream")
        XCTAssertEqual(faInfo.duration, 2.5, accuracy: 0.25)
        XCTAssertEqual(faInfo.primaryVideoStream?.width, 640)
        XCTAssertEqual(faInfo.primaryVideoStream?.height, 360)

        // 2. Stream copy trim [1.0s ... 4.5s] -> valid video + audio streams, source untouched
        let copyReq = VideoTrimOperationRequest(
            inputURL: srcMP4,
            outputDirectory: sandbox.outputsURL,
            range: VideoTrimRange(startSeconds: 1.0, endSeconds: 4.5, mode: .streamCopy)
        )
        let copyResult = try await VideoToolboxEngine.trimVideo(copyReq)
        let copyInfo = try await MediaProbe.probe(url: copyResult.primaryOutputURL, ffprobePath: ffprobe)
        XCTAssertTrue(copyInfo.hasRealVideo)
        XCTAssertTrue(copyInfo.hasAudio)
        XCTAssertGreaterThan(copyInfo.duration, 1.5)
        XCTAssertEqual(try sha256Hex(srcMP4), sourceSHA, "Original source video must never be modified")

        // 3. Invalid range rejection (start < 0, end <= start, end > duration, too short)
        let invalidRanges: [VideoTrimRange] = [
            VideoTrimRange(startSeconds: -1.0, endSeconds: 2.0, mode: .frameAccurate),
            VideoTrimRange(startSeconds: 3.0, endSeconds: 2.0, mode: .frameAccurate),
            VideoTrimRange(startSeconds: 2.0, endSeconds: 2.0, mode: .frameAccurate),
            VideoTrimRange(startSeconds: 0.0, endSeconds: 12.0, mode: .frameAccurate),
            VideoTrimRange(startSeconds: 1.0, endSeconds: 1.05, mode: .frameAccurate)
        ]
        for badRange in invalidRanges {
            do {
                _ = try await VideoToolboxEngine.trimVideo(VideoTrimOperationRequest(
                    inputURL: srcMP4,
                    outputDirectory: sandbox.outputsURL,
                    range: badRange
                ))
                XCTFail("Expected invalid range \(badRange.startSeconds)->\(badRange.endSeconds) to throw")
            } catch ConversionError.invalidInput {
                // Expected
            } catch {
                XCTFail("Expected ConversionError.invalidInput, got \(error)")
            }
        }

        // 4. Mid-flight cancellation & zero leaked temp dirs / zero orphaned ffmpeg PIDs
        let (ffmpeg, _) = try await bundledTools()
        let token = "lc_m50_vtrim_\(UUID().uuidString.prefix(10))"
        let longClip = sandbox.documentsURL.appendingPathComponent("\(token).mp4")
        let genLong = try await runExec(ffmpeg, args: [
            "-y", "-hide_banner", "-v", "error",
            "-f", "lavfi", "-i", "testsrc2=size=1280x720:rate=30:duration=20",
            "-f", "lavfi", "-i", "sine=frequency=440:duration=20",
            "-c:v", "h264_videotoolbox", "-b:v", "2500k",
            "-c:a", "aac", "-b:a", "128k",
            longClip.path
        ])
        XCTAssertEqual(genLong.terminationStatus, 0)
        let longSHA = try sha256Hex(longClip)
        let beforeTemp = vtTrimTempEntries()

        let cancelTask = Task {
            try await VideoToolboxEngine.trimVideo(VideoTrimOperationRequest(
                inputURL: longClip,
                outputDirectory: sandbox.outputsURL,
                range: VideoTrimRange(startSeconds: 0.5, endSeconds: 19.5, mode: .frameAccurate)
            ))
        }

        var observedPIDs: [Int32] = []
        let deadline = Date().addingTimeInterval(6.0)
        while Date() < deadline {
            let pids = await runningPIDs(matching: token)
            if !pids.isEmpty {
                observedPIDs = pids
                break
            }
            try await Task.sleep(for: .milliseconds(25))
        }
        cancelTask.cancel()

        var didCancel = false
        do {
            _ = try await cancelTask.value
        } catch is CancellationError {
            didCancel = true
        } catch ConversionError.cancelled {
            didCancel = true
        } catch {
            didCancel = cancelTask.isCancelled
        }
        XCTAssertTrue(didCancel, "Cancelled trim task must terminate cleanly (observedPIDs=\(observedPIDs))")

        try await Task.sleep(for: .milliseconds(250))
        let lingering = await runningPIDs(matching: token)
        XCTAssertTrue(lingering.isEmpty, "No orphaned FFmpeg processes may remain after cancel: \(lingering)")

        let leaked = vtTrimTempEntries().subtracting(beforeTemp)
        XCTAssertTrue(leaked.isEmpty, "No LocalConvert-VTTrim scratch directories may leak: \(leaked)")
        XCTAssertEqual(try sha256Hex(longClip), longSHA)
    }

    // MARK: - Group 7: Frame Capture Tests

    func testFrameCaptureExactTimestampResolutionAllFormatsAndInvalidTimestampRejection() async throws {
        let srcMP4 = try await makeColorBandMP4(named: "frame_bands_6s.mp4")

        // 1. Capture at t = 3.0s (GREEN band) in PNG -> verify exact timestamp (green dominant) + 640x360 native resolution
        let pngRes = try await VideoToolboxEngine.captureFrames(VideoFrameCaptureRequest(
            inputURL: srcMP4,
            outputDirectory: sandbox.outputsURL,
            mode: .singleFrame,
            format: .png,
            timestampSeconds: 3.0
        ))
        let pngSrc = try XCTUnwrap(CGImageSourceCreateWithURL(pngRes.primaryOutputURL as CFURL, nil))
        let pngImg = try XCTUnwrap(CGImageSourceCreateImageAtIndex(pngSrc, 0, nil))
        XCTAssertEqual(pngImg.width, 640)
        XCTAssertEqual(pngImg.height, 360)
        let rgbGreen = centerPixelRGB(of: pngImg)
        XCTAssertGreaterThan(Int(rgbGreen.g), Int(rgbGreen.r) + 60, "Frame at 3.0s should be green band, got RGB \(rgbGreen)")
        XCTAssertGreaterThan(Int(rgbGreen.g), Int(rgbGreen.b) + 60, "Frame at 3.0s should be green band, got RGB \(rgbGreen)")

        // 2. Capture at t = 5.0s (BLUE band) in JPG with explicit maxWidth = 320 -> 320x180 & blue dominant
        let jpgRes = try await VideoToolboxEngine.captureFrames(VideoFrameCaptureRequest(
            inputURL: srcMP4,
            outputDirectory: sandbox.outputsURL,
            mode: .singleFrame,
            format: .jpg,
            timestampSeconds: 5.0,
            maxWidth: 320
        ))
        let jpgSrc = try XCTUnwrap(CGImageSourceCreateWithURL(jpgRes.primaryOutputURL as CFURL, nil))
        let jpgImg = try XCTUnwrap(CGImageSourceCreateImageAtIndex(jpgSrc, 0, nil))
        XCTAssertEqual(jpgImg.width, 320)
        XCTAssertEqual(jpgImg.height, 180)
        let rgbBlue = centerPixelRGB(of: jpgImg)
        XCTAssertGreaterThan(Int(rgbBlue.b), Int(rgbBlue.r) + 60, "Frame at 5.0s should be blue band, got RGB \(rgbBlue)")

        // 3. WebP format validity & native resolution
        let webpRes = try await VideoToolboxEngine.captureFrames(VideoFrameCaptureRequest(
            inputURL: srcMP4,
            outputDirectory: sandbox.outputsURL,
            mode: .singleFrame,
            format: .webp,
            timestampSeconds: 1.0
        ))
        let webpData = try Data(contentsOf: webpRes.primaryOutputURL)
        XCTAssertTrue(WebPEncoder.validate(webpData))
        XCTAssertEqual(WebPEncoder.dimensions(of: webpData)?.width, 640)
        XCTAssertEqual(WebPEncoder.dimensions(of: webpData)?.height, 360)

        // 4. JXL format validity & native resolution via bundled libjxl
        let jxlRes = try await VideoToolboxEngine.captureFrames(VideoFrameCaptureRequest(
            inputURL: srcMP4,
            outputDirectory: sandbox.outputsURL,
            mode: .singleFrame,
            format: .jxl,
            timestampSeconds: 1.0
        ))
        XCTAssertEqual(jxlRes.primaryOutputURL.pathExtension.lowercased(), "jxl")
        let jxlData = try Data(contentsOf: jxlRes.primaryOutputURL)
        let jxlDecoded = try JPEGXLCodec.decode(data: jxlData)
        let jxlImg = try XCTUnwrap(jxlDecoded.primaryImage)
        XCTAssertEqual(jxlImg.width, 640)
        XCTAssertEqual(jxlImg.height, 360)

        // 5. Invalid timestamps rejected cleanly
        for badTS in [-0.5, 99.0, Double.nan] {
            do {
                _ = try await VideoToolboxEngine.captureFrames(VideoFrameCaptureRequest(
                    inputURL: srcMP4,
                    outputDirectory: sandbox.outputsURL,
                    mode: .singleFrame,
                    format: .png,
                    timestampSeconds: badTS
                ))
                XCTFail("Expected invalid timestamp \(badTS) to throw")
            } catch ConversionError.invalidInput {
                // Expected
            }
        }
    }
}
