import XCTest
import AppKit
import CoreGraphics
import CryptoKit
import ImageIO
import SwiftUI
import UniformTypeIdentifiers
@testable import LocalConvert

final class Milestone53MediaStudioTests: XCTestCase {

    private var tempDir: URL!

    override func setUpWithError() throws {
        try super.setUpWithError()
        let base = FileManager.default.temporaryDirectory
            .appendingPathComponent("Milestone53MediaStudioTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        tempDir = base
    }

    override func tearDownWithError() throws {
        if let tempDir {
            try? FileManager.default.removeItem(at: tempDir)
        }
        tempDir = nil
        try super.tearDownWithError()
    }

    // MARK: - Helpers

    private func makeNoisyPNG(width: Int = 512, height: Int = 512) throws -> URL {
        let url = tempDir.appendingPathComponent("noisy_\(width)x\(height).png")
        var pixels = [UInt8](repeating: 255, count: width * height * 4)
        var state: UInt64 = 0x5EED_CAFE_1234_5678
        for i in 0..<(width * height) {
            state = state &* 6364136223846793005 &+ 1442695040888963407
            let r = UInt8((state >> 56) & 0xFF)
            let g = UInt8(((i * 3) ^ Int((state >> 48) & 0xFF)) & 0xFF)
            let b = UInt8(((i / max(1, width)) * 5 ^ Int((state >> 40) & 0xFF)) & 0xFF)
            let o = i * 4
            pixels[o] = r
            pixels[o + 1] = g
            pixels[o + 2] = b
            pixels[o + 3] = 255
        }
        let cs = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
        let cg: CGImage = try pixels.withUnsafeMutableBytes { ptr in
            let ctx = try XCTUnwrap(
                CGContext(
                    data: ptr.baseAddress,
                    width: width,
                    height: height,
                    bitsPerComponent: 8,
                    bytesPerRow: width * 4,
                    space: cs,
                    bitmapInfo: CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue
                )
            )
            return try XCTUnwrap(ctx.makeImage())
        }
        let dest = try XCTUnwrap(CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(dest, cg, nil)
        XCTAssertTrue(CGImageDestinationFinalize(dest))
        return url
    }

    private func sha256Hex(of url: URL) throws -> String {
        let data = try Data(contentsOf: url)
        return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    private func bundledFFmpegPath() async throws -> String {
        let provider = BundledFFmpegProvider(fallbackToSystem: false)
        let path = await provider.findFFmpegPath()
        return try XCTUnwrap(path, "Bundled FFmpeg must be available for Milestone 53 Media Studio tests.")
    }

    private func runFFmpeg(arguments: [String]) async throws {
        let ffmpeg = try await bundledFFmpegPath()
        let process = Process()
        process.executableURL = URL(fileURLWithPath: ffmpeg)
        process.arguments = arguments
        let output = try await AsyncProcessRunner.run(process, stdin: .nullDevice, timeout: 30.0)
        XCTAssertEqual(
            output.terminationStatus,
            0,
            "FFmpeg failed: \(String(data: output.stderr, encoding: .utf8) ?? "")"
        )
    }

    private func makeToneWithSilenceWAV(name: String) async throws -> URL {
        let url = tempDir.appendingPathComponent(name)
        // 1.0s silence + 1.0s 1kHz sine + 1.0s silence + 1.0s 440Hz sine + 1.2s silence = 5.2s
        let filter = "anullsrc=r=48000:cl=mono:d=1.0[s1];"
            + "sine=f=1000:r=48000:d=1.0,volume=0.5[t1];"
            + "anullsrc=r=48000:cl=mono:d=1.0[s2];"
            + "sine=f=440:r=48000:d=1.0,volume=0.4[t2];"
            + "anullsrc=r=48000:cl=mono:d=1.2[s3];"
            + "[s1][t1][s2][t2][s3]concat=n=5:v=0:a=1[out]"
        try await runFFmpeg(arguments: [
            "-y", "-hide_banner", "-loglevel", "error",
            "-filter_complex", filter,
            "-map", "[out]",
            "-c:a", "pcm_s16le",
            url.path
        ])
        return url
    }

    private func makeAllSilentWAV(name: String) async throws -> URL {
        let url = tempDir.appendingPathComponent(name)
        try await runFFmpeg(arguments: [
            "-y", "-hide_banner", "-loglevel", "error",
            "-f", "lavfi", "-i", "anullsrc=r=48000:cl=mono:d=2.0",
            "-c:a", "pcm_s16le",
            url.path
        ])
        return url
    }

    private func makeMultiSceneVideo(name: String) async throws -> URL {
        let url = tempDir.appendingPathComponent(name)
        // 3 distinct solid-color scenes (red -> green -> blue) at 1.0s each
        let filter = "color=c=red:s=320x180:r=15:d=1.0[c0];"
            + "color=c=green:s=320x180:r=15:d=1.0[c1];"
            + "color=c=blue:s=320x180:r=15:d=1.0[c2];"
            + "[c0][c1][c2]concat=n=3:v=1:a=0[out]"
        try await runFFmpeg(arguments: [
            "-y", "-hide_banner", "-loglevel", "error",
            "-filter_complex", filter,
            "-map", "[out]",
            "-c:v", "mpeg4", "-pix_fmt", "yuv420p", "-q:v", "3",
            url.path
        ])
        return url
    }

    // MARK: - Feature #4: Target-Size Multi-Codec Selector

    func testTargetSizeMonotonicQualitySearchAndDownscaleFloorTransition() async throws {
        let srcURL = try makeNoisyPNG(width: 512, height: 512)

        // Generous target should stay at full resolution and probe <= 4 qualities
        let generousRequest = ImageTargetSizeSelectionRequest(
            sourceURL: srcURL,
            codecs: [.jpg, .webp, .jxl],
            targetBytes: 250_000,
            config: ImageToolboxConfig(),
            minQuality: 0.35,
            maxQuality: 0.95
        )
        let generousReport = try await ImageComparisonService.selectCodecForTargetSize(request: generousRequest)
        XCTAssertEqual(generousReport.rankedCandidates.count, 3)
        let top = try XCTUnwrap(generousReport.recommendation)
        XCTAssertTrue(top.targetMet)
        XCTAssertEqual(top.metrics.scaleFactor, 1.0, accuracy: 0.0001)
        XCTAssertFalse(top.metrics.isDownscaled)
        XCTAssertLessThanOrEqual(top.metrics.qualityIterations, 4)
        XCTAssertNotNil(top.metrics.ssim)
        if let ssim = top.metrics.ssim {
            XCTAssertGreaterThan(ssim, 0.5)
            XCTAssertLessThanOrEqual(ssim, 1.0)
        }

        // Ultra-tight target on noisy PNG must exhaust quality floor before entering downscale
        let tightRequest = ImageTargetSizeSelectionRequest(
            sourceURL: srcURL,
            codecs: [.jpg],
            targetBytes: 4_000,
            config: ImageToolboxConfig(),
            minQuality: 0.35,
            maxQuality: 0.95
        )
        let tightReport = try await ImageComparisonService.selectCodecForTargetSize(request: tightRequest)
        let jpgMetrics = try XCTUnwrap(tightReport.rankedCandidates.first?.status.metrics)
        XCTAssertLessThanOrEqual(jpgMetrics.qualityIterations, 4)
        XCTAssertTrue(jpgMetrics.downscaleAttempted, "Must attempt downscale only after quality floor fails.")
        XCTAssertEqual(jpgMetrics.qualityProbes.first, 0.95)
        XCTAssertEqual(jpgMetrics.qualityProbes.dropFirst().first, 0.35)
    }

    func testTargetSizeDeterministicRankingAndTieBreaker() {
        func makeCandidate(
            format: FileFormat,
            targetBytes: Int64 = 100_000,
            outputBytes: Int64,
            scale: Double = 1.0,
            width: Int = 1000,
            height: Int = 1000,
            quality: Double = 0.80,
            ssim: Double? = 0.95,
            ms: Double = 10.0
        ) -> ImageTargetSizeCandidate {
            ImageTargetSizeCandidate(
                format: format,
                status: .success(
                    ImageTargetSizeCandidateMetrics(
                        outputBytes: outputBytes,
                        targetBytes: targetBytes,
                        originalBytes: 200_000,
                        targetMet: outputBytes <= targetBytes,
                        bytesDeltaFromTarget: outputBytes - targetBytes,
                        chosenQuality: quality,
                        scaleFactor: scale,
                        outputWidth: width,
                        outputHeight: height,
                        isLossless: false,
                        ssim: ssim,
                        ssimUnavailableReason: ssim == nil ? "Unavailable" : nil,
                        encodingDurationMs: ms,
                        qualityIterations: 2,
                        downscaleAttempted: scale < 1.0,
                        qualityProbes: [0.95, quality],
                        thumbnailImage: nil
                    )
                )
            )
        }

        let failed = ImageTargetSizeCandidate(format: .png, status: .failed(errorMessage: "err"))
        let unavail = ImageTargetSizeCandidate(format: .avif, status: .unavailable(reason: "no enc"))
        let metDownscaledSmall = makeCandidate(format: .jpg, outputBytes: 40_000, scale: 0.65, width: 650, height: 650, ssim: 0.99)
        let metFullHighSSIM = makeCandidate(format: .jxl, outputBytes: 85_000, scale: 1.0, width: 1000, height: 1000, ssim: 0.97)
        let metFullLowSSIM = makeCandidate(format: .webp, outputBytes: 70_000, scale: 1.0, width: 1000, height: 1000, ssim: 0.92)
        let unmetClose = makeCandidate(format: .heic, outputBytes: 110_000, scale: 1.0, ssim: 0.98)

        let rankedA = ImageComparisonService.rankTargetSizeCandidates([failed, unmetClose, metDownscaledSmall, metFullLowSSIM, unavail, metFullHighSSIM])
        let rankedB = ImageComparisonService.rankTargetSizeCandidates([metFullLowSSIM, unavail, metFullHighSSIM, failed, metDownscaledSmall, unmetClose])

        XCTAssertEqual(rankedA.map(\.format), [.jxl, .webp, .jpg, .heic, .avif, .png])
        XCTAssertEqual(rankedA.map(\.format), rankedB.map(\.format))

        // Canonical rawValue tie-breaker when all metrics tie
        let tie1 = makeCandidate(format: .webp, outputBytes: 50_000, ssim: 0.95, ms: 5.0)
        let tie2 = makeCandidate(format: .jpg, outputBytes: 50_000, ssim: 0.95, ms: 5.0)
        XCTAssertEqual(
            ImageComparisonService.rankTargetSizeCandidates([tie1, tie2]).map(\.format),
            ImageComparisonService.rankTargetSizeCandidates([tie2, tie1]).map(\.format)
        )

        // When any candidate lacks SSIM, ranking remains strictly transitive using chosenQuality
        let noSSIMHighQ = makeCandidate(format: .webp, outputBytes: 80_000, quality: 0.90, ssim: nil)
        let withSSIMLowQ = makeCandidate(format: .jpg, outputBytes: 80_000, quality: 0.50, ssim: 0.99)
        let mixedRanked = ImageComparisonService.rankTargetSizeCandidates([withSSIMLowQ, noSSIMHighQ])
        XCTAssertEqual(mixedRanked.first?.format, .webp)
    }

    @MainActor
    func testTargetSizeControllerStaleWriteRejectionAndCancellation() async {
        final class GateBox: @unchecked Sendable {
            private let lock = NSLock()
            private var continuations: [Int64: CheckedContinuation<ImageTargetSizeComparisonReport, Error>] = [:]

            func wait(for targetBytes: Int64) async throws -> ImageTargetSizeComparisonReport {
                try await withCheckedThrowingContinuation { cont in
                    lock.lock()
                    continuations[targetBytes] = cont
                    lock.unlock()
                }
            }

            func resume(targetBytes: Int64, with report: ImageTargetSizeComparisonReport) {
                lock.lock()
                let cont = continuations.removeValue(forKey: targetBytes)
                lock.unlock()
                cont?.resume(returning: report)
            }
        }

        let gates = GateBox()
        let controller = ImageCodecComparisonController(
            targetSizeEvaluator: { request in
                try await gates.wait(for: request.targetBytes)
            }
        )

        let urlA = URL(fileURLWithPath: "/tmp/a.png")
        let urlB = URL(fileURLWithPath: "/tmp/b.png")
        let reportA = ImageTargetSizeComparisonReport(
            sourceURL: urlA, targetBytes: 100_000, originalBytes: 200_000,
            sourceWidth: 100, sourceHeight: 100, candidates: [], rankedCandidates: [],
            recommendation: nil, ssimPolicyDescription: "sRGB"
        )
        let reportB = ImageTargetSizeComparisonReport(
            sourceURL: urlB, targetBytes: 50_000, originalBytes: 200_000,
            sourceWidth: 100, sourceHeight: 100, candidates: [], rankedCandidates: [],
            recommendation: nil, ssimPolicyDescription: "sRGB"
        )

        controller.startTargetSizeSelection(sourceURL: urlA, codecs: [.jpg], targetBytes: 100_000, config: ImageToolboxConfig())
        controller.startTargetSizeSelection(sourceURL: urlB, codecs: [.jpg], targetBytes: 50_000, config: ImageToolboxConfig())

        try? await Task.sleep(nanoseconds: 30_000_000)
        // Late completion of A must be rejected
        gates.resume(targetBytes: 100_000, with: reportA)
        try? await Task.sleep(nanoseconds: 30_000_000)
        XCTAssertNil(controller.targetSizeReport)
        XCTAssertTrue(controller.isSelectingForTargetSize)

        // Completion of B must apply
        gates.resume(targetBytes: 50_000, with: reportB)
        try? await Task.sleep(nanoseconds: 30_000_000)
        XCTAssertEqual(controller.targetSizeReport?.sourceURL, urlB)
        XCTAssertEqual(controller.targetSizeReport?.targetBytes, 50_000)
        XCTAssertFalse(controller.isSelectingForTargetSize)

        // Changing targetBytes on same source rejects stale result
        controller.startTargetSizeSelection(sourceURL: urlB, codecs: [.jpg], targetBytes: 25_000, config: ImageToolboxConfig())
        controller.startTargetSizeSelection(sourceURL: urlB, codecs: [.jpg], targetBytes: 12_500, config: ImageToolboxConfig())
        try? await Task.sleep(nanoseconds: 30_000_000)
        gates.resume(targetBytes: 25_000, with: ImageTargetSizeComparisonReport(
            sourceURL: urlB, targetBytes: 25_000, originalBytes: 200_000,
            sourceWidth: 100, sourceHeight: 100, candidates: [], rankedCandidates: [],
            recommendation: nil, ssimPolicyDescription: "sRGB"
        ))
        try? await Task.sleep(nanoseconds: 30_000_000)
        XCTAssertEqual(controller.targetSizeReport?.targetBytes, 50_000)
        controller.cancelAndInvalidate()
        XCTAssertFalse(controller.isSelectingForTargetSize)
    }

    // MARK: - Feature #5: Batch LUFS & Silence Report

    func testBatchReportReadOnlyArgumentsAndSourceImmutability() async throws {
        let wav = try await makeToneWithSilenceWAV(name: "tone_silence.wav")
        let args = AudioLoudnessSilenceReportService.buildReadOnlyMeasurementArguments(
            inputURL: wav,
            silenceThresholdDB: -40.0,
            silenceMinDurationSeconds: 0.5
        )
        XCTAssertTrue(args.contains("-f"))
        XCTAssertTrue(args.contains("null"))
        XCTAssertEqual(args.last, "-")
        XCTAssertFalse(args.contains("-metadata"))
        XCTAssertFalse(args.contains("-map_metadata"))

        let shaBefore = try sha256Hex(of: wav)
        let mtimeBefore = try FileManager.default.attributesOfItem(atPath: wav.path)[.modificationDate] as? Date

        let report = try await AudioStudioEnhancerService.generateLoudnessSilenceReport(
            urls: [wav],
            options: AudioBatchReportOptions(silenceThresholdDB: -40.0, silenceMinDurationSeconds: 0.4)
        )

        let shaAfter = try sha256Hex(of: wav)
        let mtimeAfter = try FileManager.default.attributesOfItem(atPath: wav.path)[.modificationDate] as? Date
        XCTAssertEqual(shaBefore, shaAfter)
        XCTAssertEqual(mtimeBefore, mtimeAfter)

        XCTAssertEqual(report.entries.count, 1)
        let entry = report.entries[0]
        XCTAssertEqual(entry.status, .measured)
        XCTAssertNotNil(entry.integratedLUFS)
        XCTAssertGreaterThanOrEqual(entry.silenceCount, 2)
        XCTAssertGreaterThan(entry.totalSilenceSeconds, 1.5)
    }

    func testBatchReportEOFSilenceClampingAndAllSilentNonFinite() async throws {
        // EOF-unterminated trailing silence_start clamped to sourceDuration
        let trailingStderr = """
        [silencedetect @ 0x1] silence_start: 0.0
        [silencedetect @ 0x1] silence_end: 0.75 | silence_duration: 0.75
        [silencedetect @ 0x1] silence_start: 2.5
        """
        let intervals = AudioAnalysisService.parseSilenceIntervals(from: trailingStderr, sourceDuration: 4.0)
        XCTAssertEqual(intervals.count, 2)
        XCTAssertEqual(intervals[1].start, 2.5, accuracy: 0.001)
        XCTAssertEqual(intervals[1].end, 4.0, accuracy: 0.001)
        XCTAssertEqual(intervals[1].duration, 1.5, accuracy: 0.001)

        // Partial/empty stderr must NOT be marked .measured
        let partial = AudioLoudnessSilenceReportService.parseEntry(
            id: "0", fileName: "bad.wav", displayPath: "bad.wav", stderr: "random log without loudness", sourceDuration: 3.0
        )
        XCTAssertEqual(partial.status, .failed)
        XCTAssertNotNil(partial.errorReason)

        // Synthetic -inf/NaN stderr must serialize non-finite values as JSON null and CSV empty cell
        let nonFiniteStderr = """
        [Parsed_ebur128_1 @ 0x1] Summary:
            I:         -inf LUFS
            LRA:        0.0 LU
            Peak:      -inf dBFS
        [Parsed_volumedetect_2 @ 0x1] mean_volume: -inf dB
        [Parsed_volumedetect_2 @ 0x1] max_volume: -inf dB
        {
            "input_i" : "-inf",
            "input_tp" : "-inf",
            "input_lra" : "0.00",
            "input_thresh" : "-inf",
            "output_i" : "-inf",
            "output_tp" : "-inf",
            "target_offset" : "inf"
        }
        """
        let nonFiniteEntry = AudioLoudnessSilenceReportService.parseEntry(
            id: "nf", fileName: "nf.wav", displayPath: "nf.wav", stderr: nonFiniteStderr, sourceDuration: 2.0
        )
        XCTAssertEqual(nonFiniteEntry.status, .measured)
        XCTAssertNil(nonFiniteEntry.integratedLUFS)
        XCTAssertNil(nonFiniteEntry.truePeakDBTP)
        XCTAssertNil(nonFiniteEntry.maxVolumeDB)
        XCTAssertNil(nonFiniteEntry.meanVolumeDB)
        let nfReport = AudioBatchLoudnessSilenceReport(
            schemaVersion: 1, generatedAtISO8601: "2026-01-01T00:00:00Z",
            silenceThresholdDB: -40.0, silenceMinDurationSeconds: 0.5, entries: [nonFiniteEntry]
        )
        let nfJSON = try XCTUnwrap(String(data: AudioLoudnessSilenceReportService.encodeJSON(nfReport), encoding: .utf8))
        XCTAssertFalse(nfJSON.lowercased().contains("inf"))
        XCTAssertFalse(nfJSON.lowercased().contains("nan"))
        XCTAssertTrue(nfJSON.contains("\"integratedLUFS\" : null"))
        let nfCSV = try XCTUnwrap(String(data: AudioLoudnessSilenceReportService.encodeCSV(nfReport), encoding: .utf8))
        XCTAssertFalse(nfCSV.lowercased().contains("inf"))
        XCTAssertTrue(nfCSV.contains("nf.wav,measured,2.000,,,0.00,,"))

        // Real all-silent WAV fixture: FFmpeg ebur128 clamps digital zero to -70.0 LUFS while detecting full silence
        let silentWAV = try await makeAllSilentWAV(name: "all_silent.wav")
        let report = try await AudioLoudnessSilenceReportService.generateReport(urls: [silentWAV])
        let entry = try XCTUnwrap(report.entries.first)
        XCTAssertEqual(entry.status, .measured)
        XCTAssertGreaterThanOrEqual(entry.silenceCount, 1)
        XCTAssertGreaterThan(entry.totalSilenceSeconds, 1.8)
        let jsonStr = try XCTUnwrap(String(data: AudioLoudnessSilenceReportService.encodeJSON(report), encoding: .utf8))
        XCTAssertFalse(jsonStr.lowercased().contains("inf"))
        XCTAssertFalse(jsonStr.lowercased().contains("nan"))
        let csvStr = try XCTUnwrap(String(data: AudioLoudnessSilenceReportService.encodeCSV(report), encoding: .utf8))
        XCTAssertFalse(csvStr.lowercased().contains("-inf"))
    }

    func testBatchReportPOSIXDecimalsCSVFormulaInjectionAndDeterministicJSON() throws {
        let hostileName = "=cmd|'/C calc'!A0.wav"
        let plusName = "+SUM(A1:A2).wav"
        let minusName = "-2+3.wav"
        let atName = "@evil.wav"
        let tabName = "\tlead.wav"
        let commaName = "song, \"remix\".wav"

        XCTAssertEqual(AudioLoudnessSilenceReportService.escapeCSVTextCell(hostileName), "'=cmd|'/C calc'!A0.wav")
        XCTAssertEqual(AudioLoudnessSilenceReportService.escapeCSVTextCell(plusName), "'+SUM(A1:A2).wav")
        XCTAssertEqual(AudioLoudnessSilenceReportService.escapeCSVTextCell(minusName), "'-2+3.wav")
        XCTAssertEqual(AudioLoudnessSilenceReportService.escapeCSVTextCell(atName), "'@evil.wav")
        XCTAssertEqual(AudioLoudnessSilenceReportService.escapeCSVTextCell(tabName), "'\tlead.wav")
        XCTAssertEqual(AudioLoudnessSilenceReportService.escapeCSVTextCell(commaName), "\"song, \"\"remix\"\".wav\"")

        let e1 = AudioBatchLoudnessSilenceEntry(
            id: "1", fileName: hostileName, relativeOrDisplayPath: hostileName,
            status: .measured, durationSeconds: 10.125, integratedLUFS: -14.20,
            truePeakDBTP: -1.05, loudnessRangeLU: 7.50, maxVolumeDB: -0.90, meanVolumeDB: -16.40,
            silenceCount: 1, totalSilenceSeconds: 0.750,
            silenceIntervals: [AudioSilenceIntervalRecord(startSeconds: 0.0, endSeconds: 0.75, durationSeconds: 0.75)],
            errorReason: nil
        )
        let e2 = AudioBatchLoudnessSilenceEntry(
            id: "2", fileName: "z_track.wav", relativeOrDisplayPath: "z_track.wav",
            status: .measured, durationSeconds: 5.0, integratedLUFS: -16.0,
            truePeakDBTP: -1.5, loudnessRangeLU: 5.0, maxVolumeDB: -1.2, meanVolumeDB: -18.0,
            silenceCount: 0, totalSilenceSeconds: 0.0, silenceIntervals: [], errorReason: nil
        )

        let reportA = AudioBatchLoudnessSilenceReport(
            schemaVersion: 1, generatedAtISO8601: "2026-01-01T00:00:00Z",
            silenceThresholdDB: -40.0, silenceMinDurationSeconds: 0.5, entries: [e1, e2]
        )
        let reportB = AudioBatchLoudnessSilenceReport(
            schemaVersion: 1, generatedAtISO8601: "2026-12-31T23:59:59Z",
            silenceThresholdDB: -40.0, silenceMinDurationSeconds: 0.5, entries: [e2, e1]
        )

        let detA = try AudioLoudnessSilenceReportService.encodeDeterministicJSON(reportA)
        let detB = try AudioLoudnessSilenceReportService.encodeDeterministicJSON(reportB)
        XCTAssertEqual(detA, detB)

        // Numeric negative LUFS stays raw POSIX decimal (-14.20), never prefixed with '
        let csv = try XCTUnwrap(String(data: AudioLoudnessSilenceReportService.encodeCSV(reportA), encoding: .utf8))
        XCTAssertTrue(csv.contains(",-14.20,-1.05,7.50,"))
        XCTAssertTrue(csv.contains("'=cmd|'/C calc'!A0.wav"))
    }

    func testBatchReportPairedRollbackOnSimulatedCommitFailure() throws {
        let jsonURL = tempDir.appendingPathComponent("pair.json")
        let csvURL = tempDir.appendingPathComponent("pair.csv")
        let origJSON = Data("{\"orig\":true}".utf8)
        let origCSV = Data("orig\n".utf8)
        try origJSON.write(to: jsonURL)
        try origCSV.write(to: csvURL)

        let report = AudioBatchLoudnessSilenceReport(
            schemaVersion: 1, generatedAtISO8601: "2026-01-01T00:00:00Z",
            silenceThresholdDB: -40.0, silenceMinDurationSeconds: 0.5, entries: []
        )

        struct SimulatedFailure: Error {}
        XCTAssertThrowsError(
            try AudioLoudnessSilenceReportService.writePairedReportsAtomically(
                report: report,
                jsonURL: jsonURL,
                csvURL: csvURL,
                beforeSecondCommitHook: { throw SimulatedFailure() }
            )
        )

        // Original pair preserved & no staged/backup files leaked
        XCTAssertEqual(try Data(contentsOf: jsonURL), origJSON)
        XCTAssertEqual(try Data(contentsOf: csvURL), origCSV)
        let leftovers = try FileManager.default.contentsOfDirectory(atPath: tempDir.path)
        XCTAssertFalse(leftovers.contains { $0.contains(".stage-") || $0.contains(".bak-") })
    }

    func testBatchReportMidBatchCancellation() async throws {
        let wav = try await makeToneWithSilenceWAV(name: "cancel_target.wav")
        let task = Task {
            try await AudioLoudnessSilenceReportService.generateReport(urls: [wav, wav, wav])
        }
        task.cancel()
        do {
            _ = try await task.value
            XCTFail("Expected CancellationError")
        } catch is CancellationError {
            // Expected
        }
    }

    // MARK: - Feature #6: Video Scene Cut + JXL Contact Sheet

    func testVideoSceneBoundaryNormalizationZeroCutAndSparsePolicies() {
        let vfrStderr = """
        [Parsed_showinfo_1 @ 0x1] n:   0 pts:  1234 pts_time:0.041   pos:100
        [Parsed_showinfo_1 @ 0x1] n:   1 pts: 45678 pts_time:1.733   pos:200
        [Parsed_showinfo_1 @ 0x1] n:   2 pts: 99999 pts_time=3.912   pos:300
        [Parsed_showinfo_1 @ 0x1] n:   3 pts:   nan pts_time:NaN     pos:400
        [Parsed_showinfo_1 @ 0x1] n:   4 pts:  -100 pts_time:-1.0    pos:500
        """
        let pts = VideoSceneCutContactSheetService.parseShowinfoPTSTimes(from: vfrStderr)
        XCTAssertEqual(pts.count, 3)
        XCTAssertEqual(pts[0], 0.041, accuracy: 0.0001)
        XCTAssertEqual(pts[1], 1.733, accuracy: 0.0001)
        XCTAssertEqual(pts[2], 3.912, accuracy: 0.0001)

        // Too-close cuts filtered to guarantee minimumSegmentDuration (0.10s) and non-overlap
        let norm = VideoSceneCutContactSheetService.normalizeSceneBoundaries(
            rawCutTimestamps: [0.02, 1.00, 1.04, 1.08, 3.00, 5.96],
            durationSeconds: 6.0,
            minimumSegmentDuration: 0.10
        )
        XCTAssertEqual(norm.normalizedCutTimestamps, [1.00, 3.00])
        XCTAssertEqual(norm.segments.first?.startSeconds, 0.0)
        XCTAssertEqual(norm.segments.last?.endSeconds, 6.0)
        for i in 0..<norm.segments.count {
            XCTAssertGreaterThanOrEqual(norm.segments[i].durationSeconds, 0.10)
            if i + 1 < norm.segments.count {
                XCTAssertEqual(norm.segments[i].endSeconds, norm.segments[i + 1].startSeconds, accuracy: 0.00001)
            }
        }

        // Zero-cut fallback
        let zero = VideoSceneCutContactSheetService.normalizeSceneBoundaries(
            rawCutTimestamps: [], durationSeconds: 8.0
        )
        XCTAssertEqual(zero.samplingPolicy, .uniformFallbackZeroCuts)
        XCTAssertGreaterThanOrEqual(zero.sampledFrameTimestamps.count, 4)

        // Sparse-cut (1 and 2 cuts)
        let one = VideoSceneCutContactSheetService.normalizeSceneBoundaries(
            rawCutTimestamps: [2.5], durationSeconds: 8.0
        )
        XCTAssertEqual(one.samplingPolicy, .sparseCutsAugmented)
        XCTAssertTrue(one.sampledFrameTimestamps.contains { abs($0 - 2.5) < 0.001 })

        let two = VideoSceneCutContactSheetService.normalizeSceneBoundaries(
            rawCutTimestamps: [2.0, 5.0], durationSeconds: 8.0
        )
        XCTAssertEqual(two.samplingPolicy, .sparseCutsAugmented)
        XCTAssertGreaterThanOrEqual(two.sampledFrameTimestamps.count, 4)

        // 3+ cuts
        let many = VideoSceneCutContactSheetService.normalizeSceneBoundaries(
            rawCutTimestamps: [1.0, 2.0, 3.0], durationSeconds: 5.0
        )
        XCTAssertEqual(many.samplingPolicy, .detectedScenes)
    }

    func testVideoContactSheetMemoryAndCanvasCaps() {
        let bounded = VideoSceneCutContactSheetService.computeBoundedFrameSize(sourceWidth: 7680, sourceHeight: 4320)
        XCTAssertLessThanOrEqual(max(bounded.width, bounded.height), VideoContactSheetLimits.default.maxSourceFrameDimension)
        XCTAssertLessThanOrEqual(bounded.width * bounded.height, VideoContactSheetLimits.default.maxSourceFramePixels)

        let layout = VideoSceneCutContactSheetService.computeCanvasLayout(frameCount: 36, tileAspectRatio: 16.0 / 9.0)
        XCTAssertLessThanOrEqual(layout.canvasWidth, VideoContactSheetLimits.default.maxCanvasDimension)
        XCTAssertLessThanOrEqual(layout.canvasHeight, VideoContactSheetLimits.default.maxCanvasDimension)
        XCTAssertLessThanOrEqual(layout.canvasWidth * layout.canvasHeight, VideoContactSheetLimits.default.maxCanvasPixels)
    }

    func testVideoSceneCutJXLContactSheetEndToEndAndCancellation() async throws {
        let videoURL = try await makeMultiSceneVideo(name: "three_scenes.mp4")
        let outURL = tempDir.appendingPathComponent("sheet.jxl")

        final class PIDRecorder: @unchecked Sendable {
            private let lock = NSLock()
            private var pids: [pid_t] = []
            func append(_ pid: pid_t) {
                lock.lock(); pids.append(pid); lock.unlock()
            }
            func all() -> [pid_t] {
                lock.lock(); defer { lock.unlock() }; return pids
            }
        }
        let recorder = PIDRecorder()

        let result = try await QuickVideoCutterEngine.generateSceneContactSheetJXL(
            from: videoURL,
            destinationURL: outURL,
            sceneThreshold: 0.30,
            jxlQuality: 0.80,
            onProcessLaunch: { pid in recorder.append(pid) }
        )

        XCTAssertFalse(recorder.all().isEmpty, "Expected onLaunch PIDs to be recorded.")
        XCTAssertTrue(FileManager.default.fileExists(atPath: outURL.path))
        XCTAssertGreaterThan(result.encodedBytes, 0)

        let decoded = try JPEGXLCodec.decode(data: Data(contentsOf: outURL), prefer16Bit: false, decodeAllFrames: false)
        let primary = try XCTUnwrap(decoded.primaryImage)
        XCTAssertEqual(primary.width, result.layout.canvasWidth)
        XCTAssertEqual(primary.height, result.layout.canvasHeight)
        XCTAssertEqual(result.verifiedDecodedWidth, primary.width)
        XCTAssertEqual(result.verifiedDecodedHeight, primary.height)

        // Verify cancelled run commits no file and leaks no staged artifact
        let cancelledOut = tempDir.appendingPathComponent("cancelled_sheet.jxl")
        let cancelTask = Task {
            try await QuickVideoCutterEngine.generateSceneContactSheetJXL(
                from: videoURL,
                destinationURL: cancelledOut
            )
        }
        cancelTask.cancel()
        do {
            _ = try await cancelTask.value
            XCTFail("Expected cancellation error")
        } catch is CancellationError {
            // Expected
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: cancelledOut.path))
        let leftovers = try FileManager.default.contentsOfDirectory(atPath: tempDir.path)
        XCTAssertFalse(leftovers.contains { $0.contains(".stage-") })
    }

    // MARK: - EN / TR 820x580 Compact Layout Smoke Checks

    @MainActor
    func testWaveCViewsLayoutAt820x580() {
        let compareView = ImageComparisonView(
            sourceURL: nil,
            outputFormat: .jxl,
            config: ImageToolboxConfig(),
            snapshot: nil,
            isLoading: false,
            statusText: "",
            onRefresh: {},
            onCancel: {}
        )
        let compareHost = NSHostingView(rootView: compareView.frame(width: 820, height: 580))
        compareHost.frame = NSRect(x: 0, y: 0, width: 820, height: 580)
        compareHost.layoutSubtreeIfNeeded()
        XCTAssertGreaterThan(compareHost.fittingSize.width, 0)
        XCTAssertGreaterThan(compareHost.fittingSize.height, 0)

        let audioView = AudioStudioEnhancerView()
        let audioHost = NSHostingView(rootView: audioView.frame(width: 820, height: 580))
        audioHost.frame = NSRect(x: 0, y: 0, width: 820, height: 580)
        audioHost.layoutSubtreeIfNeeded()
        XCTAssertGreaterThan(audioHost.fittingSize.width, 0)
        XCTAssertGreaterThan(audioHost.fittingSize.height, 0)
    }
}
