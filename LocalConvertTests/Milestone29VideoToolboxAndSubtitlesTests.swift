import XCTest
import AppKit
import ImageIO
import SwiftUI
@testable import LocalConvert

@MainActor
final class Milestone29VideoToolboxAndSubtitlesTests: XCTestCase {

    private var sandbox: TestSandbox!
    private var previousAppState: AppState?

    override func setUp() async throws {
        continueAfterFailure = false
        previousAppState = AppState.shared
        sandbox = try TestSandbox(runID: "M29-VideoToolbox-\(UUID().uuidString)")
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
            _ = sandbox.cleanup()
        }
        sandbox = nil
        previousAppState = nil
    }

    // MARK: - Synthetic Fixture Helpers

    private func makeSyntheticVideo(
        name: String,
        duration: Double = 1.2,
        width: Int = 320,
        height: Int = 240,
        frequency: Int = 440
    ) async throws -> URL {
        let (ffmpeg, _) = try await VideoToolboxEngine.resolveTools()
        let outURL = sandbox.temporaryURL.appendingPathComponent(name)
        let durStr = String(format: "%.2f", duration)
        let args = [
            "-y",
            "-f", "lavfi", "-i", "testsrc=duration=\(durStr):size=\(width)x\(height):rate=15",
            "-f", "lavfi", "-i", "sine=frequency=\(frequency):sample_rate=44100:duration=\(durStr)",
            "-c:v", "h264_videotoolbox",
            "-b:v", "400k",
            "-pix_fmt", "yuv420p",
            "-c:a", "aac",
            "-b:a", "96k",
            "-shortest",
            outURL.path
        ]
        try await VideoToolboxEngine.runFFmpeg(ffmpegPath: ffmpeg, arguments: args, operationName: "Synthetic test video")
        return outURL
    }

    private func makeSyntheticAudio(name: String, duration: Double = 1.0, frequency: Int = 660) async throws -> URL {
        let (ffmpeg, _) = try await VideoToolboxEngine.resolveTools()
        let outURL = sandbox.temporaryURL.appendingPathComponent(name)
        let args = [
            "-y",
            "-f", "lavfi", "-i", "sine=frequency=\(frequency):sample_rate=44100:duration=\(String(format: "%.2f", duration))",
            "-c:a", "pcm_s16le",
            outURL.path
        ]
        try await VideoToolboxEngine.runFFmpeg(ffmpegPath: ffmpeg, arguments: args, operationName: "Synthetic audio")
        return outURL
    }

    // MARK: - 1. Target-Size Bitrate Calculation & Compression

    func testBitrateCalculationAndVideoCompressionProducesValidOutput() async throws {
        let kbps10MB = VideoToolboxEngine.computeTargetVideoBitrateKbps(
            targetSizeMB: 10.0,
            durationSeconds: 20.0,
            audioBitrateKbps: 128
        )
        XCTAssertGreaterThan(kbps10MB, 3500)
        XCTAssertLessThan(kbps10MB, 4000)

        let minFloor = VideoToolboxEngine.computeTargetVideoBitrateKbps(
            targetSizeMB: 0.5,
            durationSeconds: 300.0,
            audioBitrateKbps: 128
        )
        XCTAssertEqual(minFloor, 150)

        let availableCodecs = await VideoToolboxEngine.availableCompressCodecs()
        XCTAssertTrue(availableCodecs.contains(.hevcHardware) || availableCodecs.contains(.h264Hardware))

        let videoURL = try await makeSyntheticVideo(name: "compress_src.mp4", duration: 1.4, width: 320, height: 240)
        let req = VideoCompressRequest(
            inputURL: videoURL,
            outputDirectory: sandbox.outputsURL,
            codec: .hevcHardware,
            rateMode: .targetSizeMB,
            targetSizeMB: 2.0,
            qualityPercent: 70,
            resolution: .original,
            audioBitrateKbps: 128,
            existingFileHandling: .createUnique
        )
        let res = try await VideoToolboxEngine.compressVideo(req)
        XCTAssertTrue(FileManager.default.fileExists(atPath: res.primaryOutputURL.path))
        XCTAssertGreaterThan(res.outputBytes, 0)

        let (_, ffprobe) = try await VideoToolboxEngine.resolveTools()
        let probed = try await MediaProbe.probe(url: res.primaryOutputURL, ffprobePath: ffprobe)
        XCTAssertTrue(probed.hasRealVideo)
        XCTAssertTrue(probed.hasAudio)
    }

    // MARK: - 2. Lossless Concatenation (Merge)

    func testLosslessConcatOfCompatibleClipsCombinesDuration() async throws {
        let clipA = try await makeSyntheticVideo(name: "clipA.mp4", duration: 1.0)
        let clipB = try await makeSyntheticVideo(name: "clipB.mp4", duration: 1.0)

        let compat = try await VideoToolboxEngine.inspectMergeCompatibility(clipURLs: [clipA, clipB])
        XCTAssertTrue(compat.isLosslessCompatible, "Identical synthetic clips should support lossless concat: \(compat.summary)")

        let req = VideoMergeRequest(
            clipURLs: [clipA, clipB],
            outputDirectory: sandbox.outputsURL,
            outputBaseName: "joined_output",
            normalizeIfMismatched: false,
            existingFileHandling: .createUnique
        )
        let res = try await VideoToolboxEngine.mergeClips(req)
        XCTAssertTrue(FileManager.default.fileExists(atPath: res.primaryOutputURL.path))

        let (_, ffprobe) = try await VideoToolboxEngine.resolveTools()
        let probed = try await MediaProbe.probe(url: res.primaryOutputURL, ffprobePath: ffprobe)
        XCTAssertTrue(probed.hasRealVideo)
        XCTAssertGreaterThanOrEqual(probed.duration, 1.8)
    }

    // MARK: - 3. High-Quality GIF & Animated WebP Export

    func testHighQualityGIFAndAnimatedWebPExportsProduceValidAnimatedFiles() async throws {
        let videoURL = try await makeSyntheticVideo(name: "anim_src.mp4", duration: 1.0, width: 240, height: 180)

        let gifReq = VideoAnimationExportRequest(
            inputURL: videoURL,
            outputDirectory: sandbox.outputsURL,
            format: .gif,
            fps: 10,
            maxWidth: 160,
            loopCount: 0,
            ditherMode: .sierra2_4a,
            webpQuality: 80,
            trimStartSeconds: nil,
            trimEndSeconds: nil,
            existingFileHandling: .createUnique
        )
        let gifRes = try await VideoToolboxEngine.exportAnimation(gifReq)
        XCTAssertEqual(gifRes.primaryOutputURL.pathExtension.lowercased(), "gif")
        XCTAssertGreaterThan(gifRes.outputBytes, 512)
        if let src = CGImageSourceCreateWithURL(gifRes.primaryOutputURL as CFURL, nil) {
            XCTAssertGreaterThanOrEqual(CGImageSourceGetCount(src), 2)
        } else {
            XCTFail("Expected valid GIF CGImageSource")
        }

        let webpReq = VideoAnimationExportRequest(
            inputURL: videoURL,
            outputDirectory: sandbox.outputsURL,
            format: .webp,
            fps: 10,
            maxWidth: 160,
            loopCount: 0,
            ditherMode: .sierra2_4a,
            webpQuality: 78,
            trimStartSeconds: nil,
            trimEndSeconds: nil,
            existingFileHandling: .createUnique
        )
        let webpRes = try await VideoToolboxEngine.exportAnimation(webpReq)
        XCTAssertEqual(webpRes.primaryOutputURL.pathExtension.lowercased(), "webp")
        let webpData = try Data(contentsOf: webpRes.primaryOutputURL)
        let validWebP = webpData.withUnsafeBytes { buf -> Int32 in
            guard let ptr = buf.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return 0 }
            return WebPBridgeValidate(ptr, webpData.count)
        }
        XCTAssertEqual(validWebP, 1)
        if let animSrc = CGImageSourceCreateWithData(webpData as CFData, nil) {
            XCTAssertGreaterThanOrEqual(CGImageSourceGetCount(animSrc), 2)
        }
    }

    // MARK: - 4. Audio Extract, Mute & Replace

    func testAudioExtractMuteAndReplaceTrackOperations() async throws {
        let videoURL = try await makeSyntheticVideo(name: "audio_ops_src.mp4", duration: 1.0)
        let replaceAudioURL = try await makeSyntheticAudio(name: "replacement.wav", duration: 0.6)
        let (_, ffprobe) = try await VideoToolboxEngine.resolveTools()

        // Extract M4A
        let extractRes = try await VideoToolboxEngine.processAudioTrack(
            VideoAudioTrackRequest(
                videoURL: videoURL,
                outputDirectory: sandbox.outputsURL,
                action: .extract,
                extractFormat: .m4a,
                replacementAudioURL: nil,
                replaceTiming: .shortest,
                mixWithOriginal: false,
                existingFileHandling: .createUnique
            )
        )
        let extractedInfo = try await MediaProbe.probe(url: extractRes.primaryOutputURL, ffprobePath: ffprobe)
        XCTAssertTrue(extractedInfo.hasAudio)
        XCTAssertFalse(extractedInfo.hasRealVideo)

        // Mute lossless
        let muteRes = try await VideoToolboxEngine.processAudioTrack(
            VideoAudioTrackRequest(
                videoURL: videoURL,
                outputDirectory: sandbox.outputsURL,
                action: .mute,
                extractFormat: .m4a,
                replacementAudioURL: nil,
                replaceTiming: .shortest,
                mixWithOriginal: false,
                existingFileHandling: .createUnique
            )
        )
        let mutedInfo = try await MediaProbe.probe(url: muteRes.primaryOutputURL, ffprobePath: ffprobe)
        XCTAssertTrue(mutedInfo.hasRealVideo)
        XCTAssertEqual(mutedInfo.audioStreams.count, 0)

        // Replace audio on muted video
        let replaceRes = try await VideoToolboxEngine.processAudioTrack(
            VideoAudioTrackRequest(
                videoURL: muteRes.primaryOutputURL,
                outputDirectory: sandbox.outputsURL,
                action: .replace,
                extractFormat: .m4a,
                replacementAudioURL: replaceAudioURL,
                replaceTiming: .loopAudio,
                mixWithOriginal: false,
                existingFileHandling: .createUnique
            )
        )
        let replacedInfo = try await MediaProbe.probe(url: replaceRes.primaryOutputURL, ffprobePath: ffprobe)
        XCTAssertTrue(replacedInfo.hasRealVideo)
        XCTAssertEqual(replacedInfo.audioStreams.count, 1)
    }

    // MARK: - 5. Frame Capture

    func testFrameCaptureSingleFrameProducesExpectedDimensions() async throws {
        let videoURL = try await makeSyntheticVideo(name: "frame_src.mp4", duration: 1.0, width: 320, height: 240)
        let res = try await VideoToolboxEngine.captureFrames(
            VideoFrameCaptureRequest(
                inputURL: videoURL,
                outputDirectory: sandbox.outputsURL,
                mode: .singleFrame,
                format: .png,
                timestampSeconds: 0.35,
                intervalSeconds: 1.0,
                contactSheetColumns: 3,
                contactSheetRows: 2,
                existingFileHandling: .createUnique
            )
        )
        XCTAssertTrue(FileManager.default.fileExists(atPath: res.primaryOutputURL.path))
        let src = try XCTUnwrap(CGImageSourceCreateWithURL(res.primaryOutputURL as CFURL, nil))
        let img = try XCTUnwrap(CGImageSourceCreateImageAtIndex(src, 0, nil))
        XCTAssertEqual(img.width, 320)
        XCTAssertEqual(img.height, 240)
    }

    // MARK: - 6. Subtitle Serialization, Soft-Mux & Burn-In

    func testSRTAndVTTSerializationRoundtripWithTurkishUTF8Characters() throws {
        let cues = [
            VideoSubtitleCue(startSeconds: 0.25, endSeconds: 1.85, text: "Merhaba dünya\nİstanbul güzelmiş"),
            VideoSubtitleCue(startSeconds: 2.10, endSeconds: 4.50, text: "Çevrimdışı altyazı: ğüşıöçĞÜŞİÖÇ")
        ]

        let srt = VideoSubtitleEngine.serializeSRT(cues: cues)
        XCTAssertTrue(srt.contains("00:00:00,250 --> 00:00:01,850"))
        XCTAssertTrue(srt.contains("ğüşıöçĞÜŞİÖÇ"))
        let parsedSRT = VideoSubtitleEngine.parseSRT(srt)
        XCTAssertEqual(parsedSRT.count, 2)
        XCTAssertEqual(parsedSRT[0].text, cues[0].text)
        XCTAssertEqual(parsedSRT[1].text, cues[1].text)
        XCTAssertEqual(parsedSRT[0].startSeconds, 0.25, accuracy: 0.005)
        XCTAssertEqual(parsedSRT[1].endSeconds, 4.50, accuracy: 0.005)

        let vtt = VideoSubtitleEngine.serializeVTT(cues: cues)
        XCTAssertTrue(vtt.hasPrefix("WEBVTT\n\n"))
        XCTAssertTrue(vtt.contains("00:00:02.100 --> 00:00:04.500"))
        let parsedVTT = VideoSubtitleEngine.parseVTT(vtt)
        XCTAssertEqual(parsedVTT.count, 2)
        XCTAssertEqual(parsedVTT[1].text, cues[1].text)
    }

    func testSoftMuxAndBurnInSubtitleExport() async throws {
        let videoURL = try await makeSyntheticVideo(name: "sub_src.mp4", duration: 1.5, width: 320, height: 240)
        let cues = [
            VideoSubtitleCue(startSeconds: 0.1, endSeconds: 1.2, text: "LocalConvert Türkçe Altyazı")
        ]
        let (_, ffprobe) = try await VideoToolboxEngine.resolveTools()

        // Soft-mux lossless
        let softRes = try await VideoSubtitleEngine.exportSubtitles(
            VideoSubtitleExportRequest(
                videoURL: videoURL,
                outputDirectory: sandbox.outputsURL,
                cues: cues,
                mode: .softMux,
                position: .bottom,
                visualStyle: .backdropBox,
                fontSize: .medium,
                existingFileHandling: .createUnique
            )
        )
        let softInfo = try await MediaProbe.probe(url: softRes.primaryOutputURL, ffprobePath: ffprobe)
        XCTAssertTrue(softInfo.hasRealVideo)
        XCTAssertTrue(softInfo.hasSubtitles)

        // Burn-in styled video
        let burnRes = try await VideoSubtitleEngine.exportSubtitles(
            VideoSubtitleExportRequest(
                videoURL: videoURL,
                outputDirectory: sandbox.outputsURL,
                cues: cues,
                mode: .burnIn,
                position: .bottom,
                visualStyle: .backdropBox,
                fontSize: .medium,
                existingFileHandling: .createUnique
            )
        )
        let burnInfo = try await MediaProbe.probe(url: burnRes.primaryOutputURL, ffprobePath: ffprobe)
        XCTAssertTrue(burnInfo.hasRealVideo)
        XCTAssertGreaterThan(burnRes.outputBytes, 1024)
    }

    // MARK: - 7. Command Palette Deep Links & 820x580 Multi-Locale Layout

    func testCommandPaletteDeepLinksENAndTRRouteToExactVideoToolboxSections() {
        let artifacts = RecoveryArtifactManager(baseDirectoryURL: sandbox.recoveryArtifactsURL)
        let undo = UndoRedoCoordinator(journalDirectoryURL: sandbox.undoHistoryURL, artifactManager: artifacts)
        let history = HistoryManager(fileURL: sandbox.historyFileURL)
        let appState = AppState(
            undoCoordinator: undo,
            watchFolderStoreURL: sandbox.watchFoldersFileURL,
            historyManager: history,
            uitestingOutputDirectory: sandbox.outputsURL
        )

        let items = CommandPaletteCatalog.buildItems(presets: [])

        let expectedRoutes: [(query: String, section: VideoToolboxSection)] = [
            ("altyazı", .subtitles),
            ("subtitles", .subtitles),
            ("gif", .gifWebP),
            ("birleştir", .merge)
        ]

        for (query, expectedSection) in expectedRoutes {
            let results = CommandPaletteSearchEngine.search(query: query, in: items)
            let matched = results.first {
                if case .videoSection(expectedSection) = $0.action { return true }
                return false
            }
            XCTAssertNotNil(matched, "Expected Command Palette query '\(query)' to match VideoToolboxSection.\(expectedSection.rawValue)")
            if let matched {
                CommandPaletteRouter.execute(matched, appState: appState)
                XCTAssertEqual(appState.selectedTab, .videoToolbox)
                XCTAssertEqual(appState.videoToolboxStore.selectedSection, expectedSection)
            }
        }
    }

    func testVideoToolboxRendersAt820x580And1240x760WithoutOverflowInENAndTR() {
        let artifacts = RecoveryArtifactManager(baseDirectoryURL: sandbox.recoveryArtifactsURL)
        let undo = UndoRedoCoordinator(journalDirectoryURL: sandbox.undoHistoryURL, artifactManager: artifacts)
        let history = HistoryManager(fileURL: sandbox.historyFileURL)
        let appState = AppState(
            undoCoordinator: undo,
            watchFolderStoreURL: sandbox.watchFoldersFileURL,
            historyManager: history,
            uitestingOutputDirectory: sandbox.outputsURL
        )

        for language in ["en", "tr"] {
            let root = ContentView(
                undoCoordinator: undo,
                undoMenu: UndoMenuController(coordinator: undo),
                commandPalette: CommandPaletteController(),
                shortcutsController: KeyboardShortcutsSheetController(isPresented: false),
                quickQRController: QuickQRGeneratorController(isPresented: false),
                duplicateFinderController: DuplicateFinderSheetController(isPresented: false),
                folderAnalyzerController: FolderSpaceAnalyzerSheetController(isPresented: false),
                reduceFileSizeController: ReduceFileSizeSheetController(isPresented: false),
                textAndArchiveController: TextAndArchiveUtilityController(isPresented: false),
                metadataManager: MetadataManager(undoCoordinator: undo, artifactManager: artifacts, historyManager: history)
            )
            .environmentObject(appState)
            .environment(\.locale, Locale(identifier: language))

            let window = NSWindow(
                contentRect: NSRect(x: 40, y: 40, width: 820, height: 580),
                styleMask: [.titled, .closable, .resizable, .fullSizeContentView],
                backing: .buffered,
                defer: false
            )
            window.isReleasedWhenClosed = false
            window.contentViewController = NSHostingController(rootView: root)
            defer { window.close() }

            appState.selectedTab = .videoToolbox

            for section in VideoToolboxSection.allCases {
                appState.videoToolboxStore.selectedSection = section
                for sz in [CGSize(width: 820, height: 580), CGSize(width: 1240, height: 760)] {
                    var frame = window.frame
                    frame.size = sz
                    window.setFrame(frame, display: true)
                    window.contentView?.layoutSubtreeIfNeeded()
                    RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.04))
                    window.contentView?.layoutSubtreeIfNeeded()

                    guard let content = window.contentView else {
                        XCTFail("Missing window contentView")
                        continue
                    }
                    let bounds = content.bounds
                    checkControlsWithinBounds(in: content, contentBounds: bounds, label: "\(language)/\(section.rawValue)@\(Int(sz.width))x\(Int(sz.height))")
                }
            }
        }
    }

    private func checkControlsWithinBounds(in view: NSView, contentBounds: CGRect, label: String) {
        guard !view.isHidden, view.alphaValue > 0.01 else { return }
        if (view is NSButton && !(view is NSPopUpButton)) || view is NSSegmentedControl {
            let rect = view.convert(view.bounds, to: nil)
            XCTAssertGreaterThan(rect.width, 1.0, "[\(label)] Collapsed control \(type(of: view))")
            XCTAssertLessThanOrEqual(rect.maxX, contentBounds.maxX + 2.0, "[\(label)] Control overflows right edge: \(rect) vs \(contentBounds)")
            XCTAssertGreaterThanOrEqual(rect.minX, contentBounds.minX - 2.0, "[\(label)] Control overflows left edge: \(rect) vs \(contentBounds)")
        }
        for sub in view.subviews {
            checkControlsWithinBounds(in: sub, contentBounds: contentBounds, label: label)
        }
    }
}
