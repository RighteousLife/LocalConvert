import XCTest
import SwiftUI
import AppKit
@testable import LocalConvert

// MARK: - Deterministic Mock Audio Runner (Headless, Zero Subprocess)

private final class MockTargetSizeAudioRunner: TargetSizeAudioCompressionRunner, @unchecked Sendable {
    private let lock = NSLock()
    let durationSeconds: Double
    let bytesForPass: @Sendable (_ passIndex: Int, _ budget: TargetSizeAudioBudget, _ format: FileFormat) -> Int
    private(set) var recordedPasses: [(budget: TargetSizeAudioBudget, format: FileFormat)] = []

    init(
        durationSeconds: Double = 60.0,
        bytesForPass: @escaping @Sendable (_ passIndex: Int, _ budget: TargetSizeAudioBudget, _ format: FileFormat) -> Int
    ) {
        self.durationSeconds = durationSeconds
        self.bytesForPass = bytesForPass
    }

    func probeDuration(inputURL: URL) async throws -> Double {
        durationSeconds
    }

    func encodeAudio(
        inputURL: URL,
        tempOutputURL: URL,
        outputFormat: FileFormat,
        budget: TargetSizeAudioBudget,
        progress: @Sendable (Double) -> Void
    ) async throws {
        let passIndex = lock.withLock {
            recordedPasses.append((budget: budget, format: outputFormat))
            return recordedPasses.count
        }
        let count = max(128, bytesForPass(passIndex, budget, outputFormat))
        try Data(repeating: 0x41, count: count).write(to: tempOutputURL, options: .atomic)
        progress(1.0)
    }
}

// MARK: - Milestone 15 Audio Size Reducer Tests

@MainActor
final class Milestone15AudioSizeReducerTests: XCTestCase {

    private var sandbox: TestSandbox!
    private var previousAppState: AppState?

    override func setUp() async throws {
        continueAfterFailure = false
        previousAppState = AppState.shared
        sandbox = try TestSandbox(runID: "M15AudioSize-\(UUID().uuidString)")
        AppStoragePaths.setTestOverrides(
            sandboxRoot: sandbox.rootURL,
            defaultsSuiteName: sandbox.userDefaultsSuiteName
        )
        OutputReservationCoordinator.clearReservedOutputURLs()
    }

    override func tearDown() async throws {
        OutputReservationCoordinator.clearReservedOutputURLs()
        AppStoragePaths.clearTestOverrides()
        AppState.shared = previousAppState
        if let sandbox {
            if case .failure(let error) = sandbox.cleanup() {
                XCTFail("TestSandbox cleanup failed: \(error.localizedDescription)")
            }
        }
        sandbox = nil
    }

    private func makeDummyWAVHeaderFile(named filename: String, payloadBytes: Int = 8192) throws -> URL {
        let url = sandbox.documentsURL.appendingPathComponent(filename)
        var data = Data()
        data.append(contentsOf: [0x52, 0x49, 0x46, 0x46]) // "RIFF"
        var chunkSize = UInt32(max(36, payloadBytes + 36)).littleEndian
        withUnsafeBytes(of: &chunkSize) { data.append(contentsOf: $0) }
        data.append(contentsOf: [0x57, 0x41, 0x56, 0x45]) // "WAVE"
        data.append(contentsOf: [0x66, 0x6D, 0x74, 0x20]) // "fmt "
        var subchunk1Size = UInt32(16).littleEndian
        withUnsafeBytes(of: &subchunk1Size) { data.append(contentsOf: $0) }
        data.append(Data(repeating: 0x00, count: max(16, payloadBytes)))
        try data.write(to: url, options: .atomic)
        return url
    }

    func testAudioSizeReductionPresetsValidateCleanlyAndOrderEstimatedSizes() {
        for preset in AudioSizeReductionPreset.allCases {
            var config = AudioToolboxConfig()
            var targetFormat: FileFormat = .wav
            preset.apply(to: &config, targetFormat: &targetFormat)

            XCTAssertTrue(preset.matches(config: config, targetFormat: targetFormat), "Preset \(preset.rawValue) should match right after apply")

            let validation = AudioConversionValidator.validate(
                config: config,
                outputFormat: targetFormat
            )
            XCTAssertTrue(
                validation.errors.isEmpty,
                "Preset \(preset.rawValue) failed validation: \(validation.errors)"
            )
        }

        let compactEst = AudioSizeReductionPreset.compact.estimatedOutputBytes(durationSeconds: 60)
        let voiceEst = AudioSizeReductionPreset.voicePodcast.estimatedOutputBytes(durationSeconds: 60)
        let balancedEst = AudioSizeReductionPreset.balancedMobile.estimatedOutputBytes(durationSeconds: 60)

        XCTAssertGreaterThan(compactEst, 0)
        XCTAssertLessThan(compactEst, voiceEst)
        XCTAssertLessThan(voiceEst, balancedEst)
    }

    func testComputeAudioBitrateBudgetClampsBitrateAndDownmixesLowTargets() {
        let highBudget = TargetSizeCompressionCoordinator.computeAudioBitrateBudget(
            targetBytes: 25_000_000,
            durationSeconds: 60.0,
            outputFormat: .m4a
        )
        XCTAssertEqual(highBudget.bitrateBps, 320_000)
        XCTAssertEqual(highBudget.channels, 2)
        XCTAssertEqual(highBudget.sampleRateHz, 44_100)

        let tightVoiceBudget = TargetSizeCompressionCoordinator.computeAudioBitrateBudget(
            targetBytes: 400_000,
            durationSeconds: 120.0,
            outputFormat: .m4a
        )
        XCTAssertLessThanOrEqual(tightVoiceBudget.bitrateKbps, 32)
        XCTAssertGreaterThanOrEqual(tightVoiceBudget.bitrateBps, TargetSizeCompressionCoordinator.minimumTargetAudioBitrateBps)
        XCTAssertEqual(tightVoiceBudget.channels, 1)
        XCTAssertEqual(tightVoiceBudget.sampleRateHz, 32_000)

        let opusBudget = TargetSizeCompressionCoordinator.computeAudioBitrateBudget(
            targetBytes: 500_000,
            durationSeconds: 100.0,
            outputFormat: .opus
        )
        XCTAssertEqual(opusBudget.sampleRateHz, 48_000)
        XCTAssertEqual(opusBudget.channels, 1)
    }

    func testCompressAudioConvergesWithinBoundedIterationsWithoutModifyingSource() async throws {
        let inputURL = try makeDummyWAVHeaderFile(named: "podcast_master.wav", payloadBytes: 64_000)
        let originalData = try Data(contentsOf: inputURL)

        let targetBytes: Int64 = 1_000_000
        let runner = MockTargetSizeAudioRunner(durationSeconds: 90.0) { passIndex, _, _ in
            if passIndex == 1 {
                return Int(targetBytes + 85_000) // overshoot -> triggers pass 2
            }
            return Int(targetBytes - 42_000)     // converges under target on pass 2
        }

        let result = try await TargetSizeCompressionCoordinator.compress(
            inputURL: inputURL,
            targetBytes: targetBytes,
            outputDirectory: sandbox.outputsURL,
            preferredOutputFormat: nil,
            existingFileHandling: .createUnique,
            audioRunner: runner
        )

        XCTAssertEqual(result.outputFormat, .m4a, "Lossless WAV input with nil preference must auto-select lossy M4A")
        XCTAssertTrue(result.targetReached)
        XCTAssertEqual(result.iterationsUsed, 2)
        XCTAssertLessThanOrEqual(result.finalBytes, targetBytes)
        XCTAssertEqual(result.originalBytes, Int64(originalData.count))
        XCTAssertNotEqual(result.outputURL.standardizedFileURL, inputURL.standardizedFileURL)
        XCTAssertTrue(FileManager.default.fileExists(atPath: result.outputURL.path))
        XCTAssertEqual(try Data(contentsOf: inputURL), originalData, "LC-001: Source audio must never be modified")
        XCTAssertEqual(runner.recordedPasses.count, 2)
        XCTAssertLessThan(
            runner.recordedPasses[1].budget.bitrateBps,
            runner.recordedPasses[0].budget.bitrateBps
        )
    }

    func testFFmpegAudioEncodingArgumentsUseTargetBitrateBudgetWhenSet() {
        var opts = ConversionOptions.default
        opts.targetFileSizeBytes = 500_000
        let provider = BundledFFmpegProvider()
        let args = provider.audioEncodingArguments(for: .mp3, options: opts, duration: 120.0)

        XCTAssertTrue(args.contains("libmp3lame"))
        XCTAssertTrue(args.contains("-b:a"))
        XCTAssertTrue(args.contains("-ac"))
        XCTAssertTrue(args.contains("1"), "Tight target budget <=64 kbps should automatically select mono")
    }

    func testSmartSuggestionEnablesTargetSizeForAudioFiles() throws {
        let wavURL = try makeDummyWAVHeaderFile(named: "voice_note.wav")
        let detection = FileDetector().detect(url: wavURL)
        let dropped = DroppedFile(url: wavURL, detectionResult: detection)
        let plan = SmartSuggestionEngine.suggest(for: [dropped])
        XCTAssertEqual(plan.category, .audioVideo)
        XCTAssertTrue(plan.actions.contains(where: { $0.id == .targetSizeCompress && $0.isEnabled }))
    }

    func testAudioCodecOptionsRendersCleanlyWithin820x580InLightAndDarkModes() throws {
        let sampleInfo = MediaInfo(
            url: sandbox.documentsURL.appendingPathComponent("sample.m4a"),
            formatName: "m4a",
            duration: 95.0,
            fileSize: 3_100_000,
            bitRate: 256_000,
            streams: [
                MediaStreamInfo(
                    index: 0,
                    streamType: .audio,
                    codecName: "aac",
                    codecLongName: "AAC (Advanced Audio Coding)",
                    bitRate: 256_000,
                    width: nil,
                    height: nil,
                    frameRate: nil,
                    sampleRate: 44100,
                    channels: 2,
                    duration: 95.0
                )
            ]
        )

        var targetFormat: FileFormat = .m4a
        var config = AudioToolboxConfig()
        AudioSizeReductionPreset.voicePodcast.apply(to: &config, targetFormat: &targetFormat)

        let view = AudioCodecOptionsView(
            targetFormat: .constant(targetFormat),
            config: .constant(config),
            preserveMetadata: .constant(true),
            sourceInfo: sampleInfo,
            validation: AudioValidationResult(errors: [], warnings: []),
            primarySourceBytes: 3_100_000,
            isCompressingTargetSize: false,
            onReduceToTargetBytes: { _ in }
        )
        .frame(width: 440, height: 500)

        for appearanceName in [NSAppearance.Name.aqua, NSAppearance.Name.darkAqua] {
            let host = NSHostingController(rootView: view)
            host.view.appearance = NSAppearance(named: appearanceName)
            host.view.frame = NSRect(x: 0, y: 0, width: 440, height: 500)
            host.view.layoutSubtreeIfNeeded()
            XCTAssertGreaterThanOrEqual(host.view.fittingSize.width, 0)
            XCTAssertLessThanOrEqual(host.view.fittingSize.width, 820)
        }
    }

    func testAudioSizeReducerStringsExistInEnglishAndTurkish() throws {
        let projectRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let catalogURL = projectRoot
            .appendingPathComponent("LocalConvert", isDirectory: true)
            .appendingPathComponent("Resources", isDirectory: true)
            .appendingPathComponent("Localizable.xcstrings", isDirectory: false)
        let data = try Data(contentsOf: catalogURL)
        let json = try XCTUnwrap(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        let strings = try XCTUnwrap(json["strings"] as? [String: [String: Any]])

        let requiredKeys = [
            "Audio File Size Reducer",
            "Voice / Podcast",
            "Balanced Mobile",
            "Compact",
            "Quick Size Presets",
            "Reduce Now to Target File Size",
            "Reduce",
            "Reducing audio size..."
        ]

        for key in requiredKeys {
            let entry = try XCTUnwrap(strings[key], "Missing xcstrings key '\(key)'")
            let locs = try XCTUnwrap(entry["localizations"] as? [String: Any])
            for lang in ["en", "tr"] {
                let unit = ((locs[lang] as? [String: Any])?["stringUnit"] as? [String: Any])
                XCTAssertEqual(unit?["state"] as? String, "translated")
                let val = unit?["value"] as? String ?? ""
                XCTAssertFalse(val.isEmpty)
            }
        }
    }
}
