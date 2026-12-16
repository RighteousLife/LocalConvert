import XCTest
import AVFoundation
@testable import LocalConvert

@MainActor
final class Milestone50AudioStudioTests: XCTestCase {

    private var sandbox: TestSandbox!

    override func setUp() async throws {
        continueAfterFailure = false
        sandbox = try TestSandbox(runID: "M50-Phase2-Audio-\(UUID().uuidString)")
        AppStoragePaths.setTestOverrides(
            sandboxRoot: sandbox.rootURL,
            defaultsSuiteName: sandbox.userDefaultsSuiteName
        )
        await AudioTechnicalInspector.shared.clearCache()
    }

    override func tearDown() async throws {
        await AudioTechnicalInspector.shared.clearCache()
        AppStoragePaths.clearTestOverrides()
        if let sandbox {
            if case .failure(let error) = sandbox.cleanup() {
                XCTFail("TestSandbox cleanup failed: \(error.localizedDescription)")
            }
        }
        sandbox = nil
    }

    // MARK: - Helpers (Bundled FFmpeg 9.1)

    private func bundledTools() async throws -> (ffmpeg: String, ffprobe: String) {
        let provider = BundledFFmpegProvider(fallbackToSystem: BundledBinarySecurityPolicy.allowsSystemFallback)
        guard let ffmpeg = await provider.findFFmpegPath(),
              let ffprobe = await provider.findFFprobePath() else {
            XCTFail("Bundled FFmpeg and ffprobe must be available")
            throw ConversionError.engineNotAvailable("FFmpeg")
        }
        return (ffmpeg, ffprobe)
    }

    private func runFFmpeg(_ args: [String]) async throws {
        let (ffmpeg, _) = try await bundledTools()
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: ffmpeg)
        proc.arguments = ["-y", "-hide_banner", "-v", "error"] + args
        let res = try await AsyncProcessRunner.run(proc, stdin: .nullDevice, timeout: 60)
        if res.terminationStatus != 0 {
            let err = String(data: res.stderr, encoding: .utf8) ?? ""
            XCTFail("FFmpeg fixture generation failed (\(res.terminationStatus)): \(err)")
        }
    }

    private func makeToneWAV(
        named name: String,
        durationSeconds: Double,
        channels: Int = 2,
        frequencyHz: Int = 440,
        volumeLinear: Double = 0.20,
        sampleRate: Int = 48_000
    ) async throws -> URL {
        let url = sandbox.documentsURL.appendingPathComponent(name)
        let layout = channels == 1 ? "mono" : "stereo"
        try await runFFmpeg([
            "-f", "lavfi",
            "-i", "sine=frequency=\(frequencyHz):sample_rate=\(sampleRate):duration=\(durationSeconds)",
            "-af", "volume=\(volumeLinear),aformat=channel_layouts=\(layout)",
            "-ac", "\(channels)",
            "-ar", "\(sampleRate)",
            "-c:a", "pcm_s16le",
            url.path
        ])
        return url
    }

    /// Creates: [leadingSilence] + [tone] + [trailingSilence] WAV
    private func makePaddedSilenceWAV(
        named name: String,
        leadingSilence: Double,
        toneDuration: Double,
        trailingSilence: Double,
        channels: Int = 2
    ) async throws -> URL {
        let url = sandbox.documentsURL.appendingPathComponent(name)
        let layout = channels == 1 ? "mono" : "stereo"
        var inputs: [String] = []
        var concatLabels: [String] = []
        var idx = 0

        if leadingSilence > 0 {
            inputs += ["-f", "lavfi", "-t", String(format: "%.3f", leadingSilence), "-i", "anullsrc=channel_layout=\(layout):sample_rate=48000"]
            concatLabels.append("[\(idx):a]")
            idx += 1
        }
        if toneDuration > 0 {
            inputs += ["-f", "lavfi", "-t", String(format: "%.3f", toneDuration), "-i", "sine=frequency=440:sample_rate=48000"]
            concatLabels.append("[\(idx):a]")
            idx += 1
        }
        if trailingSilence > 0 {
            inputs += ["-f", "lavfi", "-t", String(format: "%.3f", trailingSilence), "-i", "anullsrc=channel_layout=\(layout):sample_rate=48000"]
            concatLabels.append("[\(idx):a]")
            idx += 1
        }

        let filter = "\(concatLabels.joined())concat=n=\(idx):v=0:a=1,volume=0.25[out]"
        try await runFFmpeg(inputs + [
            "-filter_complex", filter,
            "-map", "[out]",
            "-ac", "\(channels)",
            "-ar", "48000",
            "-c:a", "pcm_s16le",
            url.path
        ])
        return url
    }

    private func probeDurationAndChannels(_ url: URL) async throws -> (duration: Double, channels: Int) {
        let (_, ffprobe) = try await bundledTools()
        let info = try await MediaProbe.probe(url: url, ffprobePath: ffprobe)
        return (info.duration, info.primaryAudioStream?.channels ?? 0)
    }

    // MARK: - Group 3: A/B Preview Tests

    func testABPreviewPositionSyncClampingLoopPreservationLoudnessMatchAndOpusTempCleanup() async throws {
        // Original A = 4.0s padded tone; Processed B = shorter 2.0s trimmed & louder tone (Opus container!)
        let origA = try await makeToneWAV(named: "ab_orig_4s.wav", durationSeconds: 4.0, volumeLinear: 0.12)
        let procB_Opus = sandbox.documentsURL.appendingPathComponent("ab_proc_2s.opus")
        try await runFFmpeg([
            "-f", "lavfi", "-i", "sine=frequency=440:sample_rate=48000:duration=2.0",
            "-af", "volume=0.45",
            "-ac", "2", "-ar", "48000",
            "-c:a", "libopus", "-b:a", "128k",
            procB_Opus.path
        ])

        let arbCenter = PlaybackArbitrationCenter()
        var peerLibraryPaused = false
        let peerToken = arbCenter.registerClient(.audioLibraryPlayer) {
            peerLibraryPaused = true
        }
        defer { arbCenter.unregisterClient(peerToken) }

        let tempPreviewRoot = sandbox.temporaryURL.appendingPathComponent("ab_preview_root", isDirectory: true)
        try FileManager.default.createDirectory(at: tempPreviewRoot, withIntermediateDirectories: true)

        let controller = AudioPreviewController(arbitrationCenter: arbCenter)
        try await controller.loadABSession(
            originalURL: origA,
            processedURL: procB_Opus,
            originalLUFS: -22.0,
            processedLUFS: -14.0,
            tempDirectoryRoot: tempPreviewRoot
        )

        XCTAssertTrue(controller.abSessionReady)
        XCTAssertEqual(controller.abDurationA, 4.0, accuracy: 0.15)
        XCTAssertEqual(controller.abDurationB, 2.0, accuracy: 0.15)
        XCTAssertFalse(controller.trackedTempDirectoriesForTesting.isEmpty)

        // Loudness matching attenuates louder B (-14 LUFS) down toward quieter A (-22 LUFS -> -8 dB = ~0.398 linear), A stays 1.0
        XCTAssertEqual(controller.abGainA, 1.0, accuracy: 0.001)
        XCTAssertLessThan(controller.abGainB, 0.50)
        XCTAssertGreaterThan(controller.abGainB, 0.30)

        // Enable loop, seek to 1.2s on A, switch to B -> timestamp preserved cleanly
        controller.setLooping(true)
        controller.seekAB(to: 1.2)
        controller.selectAB(.processed)
        XCTAssertEqual(controller.activeABSelection, .processed)
        XCTAssertEqual(controller.currentTime, 1.2, accuracy: 0.08)
        XCTAssertTrue(controller.isLooping)
        XCTAssertEqual(controller.activeABPlayer?.numberOfLoops, -1)

        // Switch back to A, seek to 3.5s (beyond B's 2.0s duration!), switch to B -> clamped safely to <= B.duration - 0.05
        controller.selectAB(.original)
        controller.seekAB(to: 3.5)
        controller.selectAB(.processed)
        XCTAssertLessThanOrEqual(controller.currentTime, controller.abDurationB - 0.04)
        XCTAssertGreaterThan(controller.currentTime, 1.5)
        XCTAssertTrue(controller.isLooping)

        // Toggle loudness match off -> both players at unity gain (1.0)
        controller.setLoudnessMatched(false)
        XCTAssertEqual(controller.activeABPlayer?.volume ?? 0, 1.0, accuracy: 0.001)
        controller.setLoudnessMatched(true)
        XCTAssertEqual(controller.activeABPlayer?.volume ?? 0, controller.abGainB, accuracy: 0.001)

        // Starting playback triggers arbitration to pause peer player without blocking a background conversion
        controller.playAB()
        XCTAssertTrue(peerLibraryPaused)

        // Run a real background conversion concurrently while A/B preview switches
        let bgIn = try await makeToneWAV(named: "bg_concurrent.wav", durationSeconds: 1.0)
        let bgTask = Task {
            try await AudioStudioEnhancerService.enhance(
                url: bgIn,
                options: AudioStudioEnhancerOptions.defaults(for: .loudnessMatchOnly),
                outputDirectory: sandbox.outputsURL
            )
        }
        controller.selectAB(.original)
        controller.selectAB(.processed)
        let bgResult = try await bgTask.value
        XCTAssertTrue(FileManager.default.fileExists(atPath: bgResult.outputURL.path))

        // Cleanup removes all decoded Opus temp WAV files
        let trackedDirs = controller.trackedTempDirectoriesForTesting
        controller.clearABSession()
        XCTAssertFalse(controller.abSessionReady)
        for dir in trackedDirs {
            XCTAssertFalse(FileManager.default.fileExists(atPath: dir.path), "A/B preview temp directory leaked: \(dir.path)")
        }
    }

    // MARK: - Group 4: Silence Trim Tests

    func testSilenceTrimLeadingTrailingBothAllSilentAndNoSilenceEdgeCases() async throws {
        // 1.0s leading silence + 2.0s tone + 1.0s trailing silence = 4.0s total
        let padded = try await makePaddedSilenceWAV(
            named: "padded_4s.wav",
            leadingSilence: 1.0,
            toneDuration: 2.0,
            trailingSilence: 1.0
        )

        // 1) Leading-only trim -> ~3.0s (keeps trailing silence)
        var leadingOpts = AudioStudioEnhancerOptions.defaults(for: .loudnessMatchOnly)
        leadingOpts.outputFormat = .wav24
        leadingOpts.silenceTrim = AudioSilenceTrimOptions(enabled: true, thresholdDB: -40.0, minDurationSeconds: 0.3, scope: .leadingOnly)
        let leadOutDir = sandbox.outputsURL.appendingPathComponent("trim_lead", isDirectory: true)
        let leadRes = try await AudioStudioEnhancerService.enhance(url: padded, options: leadingOpts, outputDirectory: leadOutDir)
        let (leadDur, _) = try await probeDurationAndChannels(leadRes.outputURL)
        XCTAssertEqual(leadDur, 3.0, accuracy: 0.25, "Leading-only trim should remove ~1.0s leading silence and keep trailing silence")

        // 2) Trailing-only trim -> ~3.0s (keeps leading silence)
        var trailingOpts = leadingOpts
        trailingOpts.silenceTrim.scope = .trailingOnly
        let trailOutDir = sandbox.outputsURL.appendingPathComponent("trim_trail", isDirectory: true)
        let trailRes = try await AudioStudioEnhancerService.enhance(url: padded, options: trailingOpts, outputDirectory: trailOutDir)
        let (trailDur, _) = try await probeDurationAndChannels(trailRes.outputURL)
        XCTAssertEqual(trailDur, 3.0, accuracy: 0.25, "Trailing-only trim should remove ~1.0s trailing silence and keep leading silence")

        // 3) Both-sides (edgesOnly) trim -> ~2.0s
        var bothOpts = leadingOpts
        bothOpts.silenceTrim.scope = .edgesOnly
        let bothOutDir = sandbox.outputsURL.appendingPathComponent("trim_both", isDirectory: true)
        let bothRes = try await AudioStudioEnhancerService.enhance(url: padded, options: bothOpts, outputDirectory: bothOutDir)
        let (bothDur, _) = try await probeDurationAndChannels(bothRes.outputURL)
        XCTAssertEqual(bothDur, 2.0, accuracy: 0.25, "Both-edges trim should remove both leading and trailing silence (~2.0s left)")

        // 4) All-silent edge case -> safe non-zero valid file + advisory (never corrupt/0-byte)
        let allSilent = try await makePaddedSilenceWAV(named: "all_silent_2s.wav", leadingSilence: 2.0, toneDuration: 0, trailingSilence: 0)
        let silentOutDir = sandbox.outputsURL.appendingPathComponent("trim_allsilent", isDirectory: true)
        let silentRes = try await AudioStudioEnhancerService.enhance(url: allSilent, options: bothOpts, outputDirectory: silentOutDir)
        XCTAssertNotNil(silentRes.silenceTrimAdvisory)
        let silentSize = (try FileManager.default.attributesOfItem(atPath: silentRes.outputURL.path)[.size] as? Int64) ?? 0
        XCTAssertGreaterThan(silentSize, 1000, "All-silent trim must never produce a 0-byte or corrupt file")
        let (silentDur, _) = try await probeDurationAndChannels(silentRes.outputURL)
        XCTAssertGreaterThan(silentDur, 1.5)

        // 5) No-silence edge case -> intact ~2.0s duration
        let continuous = try await makeToneWAV(named: "no_silence_2s.wav", durationSeconds: 2.0)
        let contOutDir = sandbox.outputsURL.appendingPathComponent("trim_nosilence", isDirectory: true)
        let contRes = try await AudioStudioEnhancerService.enhance(url: continuous, options: bothOpts, outputDirectory: contOutDir)
        let (contDur, _) = try await probeDurationAndChannels(contRes.outputURL)
        XCTAssertEqual(contDur, 2.0, accuracy: 0.15, "No-silence input must remain intact")
    }

    // MARK: - Group 5: Two-Pass EBU R128 Loudness Normalization Tests

    func testTwoPassLoudnessConvergenceTruePeakAccuracyAndMonoStereoParity() async throws {
        // Test BOTH Mono (1 ch) at -16 LUFS and Stereo (2 ch) at -14 LUFS (including pre-loudnorm silence trim!)
        let quietMono = try await makeToneWAV(named: "quiet_mono.wav", durationSeconds: 3.5, channels: 1, volumeLinear: 0.05)
        let quietStereoPadded = try await makePaddedSilenceWAV(
            named: "quiet_stereo_padded.wav",
            leadingSilence: 1.0,
            toneDuration: 3.5,
            trailingSilence: 1.0,
            channels: 2
        )

        // 1) Mono -> -16.0 LUFS / -1.0 dBTP (verify channel preservation = 1 ch!)
        var monoOpts = AudioStudioEnhancerOptions.defaults(for: .loudnessMatchOnly)
        monoOpts.outputFormat = .wav24
        monoOpts.customTargetLUFS = -16.0
        monoOpts.customTruePeakDBTP = -1.0
        let monoOutDir = sandbox.outputsURL.appendingPathComponent("loudnorm_mono", isDirectory: true)
        let monoRes = try await AudioStudioEnhancerService.enhance(
            url: quietMono,
            options: monoOpts,
            outputDirectory: monoOutDir,
            measureLoudness: true
        )

        XCTAssertTrue(monoRes.twoPassLoudnormApplied, "Authoritative two-pass EBU R128 loudnorm must be used")
        XCTAssertTrue(monoRes.filterChainUsed.contains("measured_I="))
        XCTAssertTrue(monoRes.filterChainUsed.contains("linear=true"))

        let (_, monoOutCh) = try await probeDurationAndChannels(monoRes.outputURL)
        XCTAssertEqual(monoOutCh, 1, "Mono input must remain 1-channel mono without unintended upmix")

        let monoAfterI = try XCTUnwrap(monoRes.afterMeasurement?.integratedLUFS)
        let monoAfterTP = try XCTUnwrap(monoRes.afterMeasurement?.truePeakDBTP)
        XCTAssertEqual(monoAfterI, -16.0, accuracy: 1.2, "Mono two-pass output should converge near -16.0 LUFS")
        XCTAssertLessThanOrEqual(monoAfterTP, -0.8, "True peak must respect -1.0 dBTP ceiling")

        // 2) Stereo with pre-loudnorm silence trimming -> -14.0 LUFS / -1.0 dBTP
        // Pass 1 MUST measure pre-loudnorm trimmed audio so Pass 2 converges accurately!
        var stereoOpts = AudioStudioEnhancerOptions.defaults(for: .loudnessMatchOnly)
        stereoOpts.outputFormat = .wav24
        stereoOpts.customTargetLUFS = -14.0
        stereoOpts.customTruePeakDBTP = -1.0
        stereoOpts.silenceTrim = AudioSilenceTrimOptions(enabled: true, thresholdDB: -40.0, minDurationSeconds: 0.3, scope: .edgesOnly)
        let stereoOutDir = sandbox.outputsURL.appendingPathComponent("loudnorm_stereo", isDirectory: true)
        let stereoRes = try await AudioStudioEnhancerService.enhance(
            url: quietStereoPadded,
            options: stereoOpts,
            outputDirectory: stereoOutDir,
            measureLoudness: true
        )

        XCTAssertTrue(stereoRes.twoPassLoudnormApplied)
        let (stereoDur, stereoOutCh) = try await probeDurationAndChannels(stereoRes.outputURL)
        XCTAssertEqual(stereoOutCh, 2, "Stereo input must remain 2-channel stereo without downmix")
        XCTAssertEqual(stereoDur, 3.5, accuracy: 0.3, "Pre-loudnorm silence trim must have been applied before Pass 1 & Pass 2")

        let stereoAfterI = try XCTUnwrap(stereoRes.afterMeasurement?.integratedLUFS)
        let stereoAfterTP = try XCTUnwrap(stereoRes.afterMeasurement?.truePeakDBTP)
        XCTAssertEqual(stereoAfterI, -14.0, accuracy: 1.2, "Stereo two-pass output should converge near -14.0 LUFS")
        XCTAssertLessThanOrEqual(stereoAfterTP, -0.8, "True peak must respect -1.0 dBTP ceiling")

        // Integrated loudness measurement accuracy: independent probe matches reported afterLUFS within 0.2 LU
        let independent = try await AudioAnalysisService().measureLoudness(url: stereoRes.outputURL)
        let indI = try XCTUnwrap(independent.integratedLUFS)
        XCTAssertEqual(indI, stereoAfterI, accuracy: 0.2)
    }
}
