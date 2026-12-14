import XCTest
import SwiftUI
import AppKit
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
@testable import LocalConvert

@MainActor
final class Milestone47AudioMetadataAndStudioEnhancerTests: XCTestCase {
    private var sandbox: TestSandbox!
    private var previousAppState: AppState?

    override func setUp() async throws {
        continueAfterFailure = false
        previousAppState = AppState.shared
        sandbox = try TestSandbox(runID: "M47-\(UUID().uuidString)")
        AppStoragePaths.setTestOverrides(
            sandboxRoot: sandbox.rootURL,
            defaultsSuiteName: sandbox.userDefaultsSuiteName
        )
        await AudioTechnicalInspector.shared.clearCache()
    }

    override func tearDown() async throws {
        await AudioTechnicalInspector.shared.clearCache()
        AppStoragePaths.clearTestOverrides()
        AppState.shared = previousAppState
        if let sandbox {
            if case .failure(let error) = sandbox.cleanup() {
                XCTFail("TestSandbox cleanup failed: \(error.localizedDescription)")
            }
        }
        sandbox = nil
        previousAppState = nil
    }

    // MARK: - Fixture Generators (Bundled FFmpeg)

    private func bundledFFmpegPath() async throws -> String {
        let provider = BundledFFmpegProvider(fallbackToSystem: BundledBinarySecurityPolicy.allowsSystemFallback)
        guard let path = await provider.findFFmpegPath() else {
            throw XCTSkip("Bundled ffmpeg not available")
        }
        return path
    }

    private func runFFmpeg(_ args: [String]) async throws {
        let ffmpeg = try await bundledFFmpegPath()
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: ffmpeg)
        proc.arguments = ["-y", "-hide_banner", "-v", "error"] + args
        let res = try await AsyncProcessRunner.run(proc, stdin: .nullDevice, timeout: 60)
        if res.terminationStatus != 0 {
            let err = String(data: res.stderr, encoding: .utf8) ?? ""
            XCTFail("FFmpeg fixture creation failed (\(res.terminationStatus)): \(err)")
        }
    }

    private func makeTestImageData(width: Int, height: Int, asPNG: Bool) throws -> Data {
        let cs = CGColorSpace(name: CGColorSpace.sRGB)!
        let ctx = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: cs,
            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        )!
        ctx.setFillColor(CGColor(colorSpace: cs, components: [0.18, 0.42, 0.78, 1.0])!)
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let img = ctx.makeImage()!
        let out = NSMutableData()
        let uti = (asPNG ? UTType.png.identifier : UTType.jpeg.identifier) as CFString
        let dest = CGImageDestinationCreateWithData(out as CFMutableData, uti, 1, nil)!
        CGImageDestinationAddImage(dest, img, [kCGImageDestinationLossyCompressionQuality: 0.85] as CFDictionary)
        XCTAssertTrue(CGImageDestinationFinalize(dest))
        return out as Data
    }

    private func makeSyntheticAudio(
        named filename: String,
        codecArgs: [String],
        durationSeconds: Double = 2.0,
        frequencyHz: Int = 440,
        volumeLinear: Double = 0.25
    ) async throws -> URL {
        let url = sandbox.documentsURL.appendingPathComponent(filename)
        try await runFFmpeg([
            "-f", "lavfi",
            "-i", "sine=frequency=\(frequencyHz):sample_rate=44100:duration=\(durationSeconds)",
            "-af", "volume=\(volumeLinear)",
            "-ac", "2"
        ] + codecArgs + [url.path])
        return url
    }

    private func makeSyntheticMP4Video(named filename: String) async throws -> URL {
        let url = sandbox.documentsURL.appendingPathComponent(filename)
        try await runFFmpeg([
            "-f", "lavfi", "-i", "color=c=blue:s=320x240:r=24:d=2",
            "-f", "lavfi", "-i", "sine=frequency=440:sample_rate=44100:duration=2",
            "-af", "volume=0.15",
            "-t", "2",
            "-c:v", "mpeg4", "-pix_fmt", "yuv420p",
            "-c:a", "aac", "-b:a", "128k",
            "-shortest",
            url.path
        ])
        return url
    }

    // MARK: - 1. Full Audio Tag Round-Trip (MP3 ID3v2.3, M4A, FLAC)

    func testFullAudioTagRoundTripAcrossMP3M4AAndFLAC() async throws {
        let coverJPEG = try makeTestImageData(width: 500, height: 500, asPNG: false)
        let coverPayload = try AudioArtworkHelper.makePayload(from: coverJPEG)

        let expected = AudioTagRecord(
            title: "İstanbul Şarkısı (Çğıöşüİ)",
            artist: "Özgür Şahin",
            album: "Güneş Doğarken",
            albumArtist: "Özgür Şahin Band",
            releaseDate: "2026-05-14",
            genre: "Anatolian Rock",
            comment: "Studio Master Copy",
            trackNumber: 3,
            trackTotal: 10,
            discNumber: 1,
            discTotal: 2,
            isCompilation: true,
            explicitAdvisory: .explicit,
            composer: "Çağrı Yılmaz",
            publisher: "Boğaziçi Records",
            copyright: "© 2026 Boğaziçi",
            grouping: "LP Edition",
            bpm: 124,
            initialKey: "Am",
            isrc: "TRABC2600003",
            lyrics: "[00:01.00] İstanbul rüzgârı çğıöşüİ\n[00:05.00] İkinci satır",
            artwork: coverPayload
        )

        let mp3URL = try await makeSyntheticAudio(named: "roundtrip.mp3", codecArgs: ["-c:a", "libmp3lame", "-b:a", "192k"])
        let m4aURL = try await makeSyntheticAudio(named: "roundtrip.m4a", codecArgs: ["-c:a", "aac", "-b:a", "192k"])
        let flacURL = try await makeSyntheticAudio(named: "roundtrip.flac", codecArgs: ["-c:a", "flac"])

        for (label, url) in [("MP3", mp3URL), ("M4A", m4aURL), ("FLAC", flacURL)] {
            try await AudioTagMetadataService.writeTags(expected, to: url)
            let readBack = try await AudioTagMetadataService.readTags(from: url)

            XCTAssertEqual(readBack.title, expected.title, "\(label) title mismatch")
            XCTAssertEqual(readBack.artist, expected.artist, "\(label) artist mismatch")
            XCTAssertEqual(readBack.album, expected.album, "\(label) album mismatch")
            XCTAssertEqual(readBack.albumArtist, expected.albumArtist, "\(label) albumArtist mismatch")
            XCTAssertEqual(readBack.genre, expected.genre, "\(label) genre mismatch")
            XCTAssertEqual(readBack.comment, expected.comment, "\(label) comment mismatch")
            XCTAssertEqual(readBack.trackNumber, 3, "\(label) trackNumber mismatch")
            XCTAssertEqual(readBack.trackTotal, 10, "\(label) trackTotal mismatch")
            XCTAssertEqual(readBack.discNumber, 1, "\(label) discNumber mismatch")
            XCTAssertEqual(readBack.discTotal, 2, "\(label) discTotal mismatch")
            XCTAssertEqual(readBack.composer, expected.composer, "\(label) composer mismatch")
            XCTAssertEqual(readBack.copyright, expected.copyright, "\(label) copyright mismatch")
            XCTAssertEqual(readBack.grouping, expected.grouping, "\(label) grouping mismatch")
            XCTAssertTrue(readBack.lyrics.contains("çğıöşüİ"), "\(label) Turkish lyrics mismatch: \(readBack.lyrics)")
            XCTAssertNotNil(readBack.artwork, "\(label) artwork missing after round-trip")
            XCTAssertEqual(readBack.artwork?.info.width, 500, "\(label) artwork width mismatch")

            if label == "MP3" {
                let tech = try await AudioTechnicalInspector.shared.inspect(url: url, bypassCache: true)
                XCTAssertEqual(tech.tagStandard, .id3v23, "MP3 must write clean ID3v2.3 tags")
                XCTAssertEqual(readBack.publisher, expected.publisher)
                XCTAssertEqual(readBack.bpm, 124)
                XCTAssertEqual(readBack.initialKey, "Am")
                XCTAssertEqual(readBack.isrc, "TRABC2600003")
            } else if label == "FLAC" {
                XCTAssertEqual(readBack.publisher, expected.publisher)
                XCTAssertEqual(readBack.bpm, 124)
                XCTAssertEqual(readBack.initialKey, "Am")
                XCTAssertEqual(readBack.isrc, "TRABC2600003")
            }
        }
    }

    // MARK: - 2. Multi-Track Mixed-Value Batch Edit

    func testMultiTrackBatchEditPreservesUniqueFieldsWhileUpdatingSharedFields() async throws {
        let t1 = try await makeSyntheticAudio(named: "track01.flac", codecArgs: ["-c:a", "flac"])
        let t2 = try await makeSyntheticAudio(named: "track02.flac", codecArgs: ["-c:a", "flac"])
        let t3 = try await makeSyntheticAudio(named: "track03.flac", codecArgs: ["-c:a", "flac"])

        try await AudioTagMetadataService.writeTags(AudioTagRecord(title: "Intro", artist: "Artist A", trackNumber: 1), to: t1)
        try await AudioTagMetadataService.writeTags(AudioTagRecord(title: "Verse", artist: "Artist B", trackNumber: 2), to: t2)
        try await AudioTagMetadataService.writeTags(AudioTagRecord(title: "Finale", artist: "Artist A", trackNumber: 3), to: t3)

        let store = AudioAlbumStudioStore()
        await store.loadURLs([t1, t2, t3])
        XCTAssertEqual(store.tracks.count, 3)

        store.selectAll()
        let summaryBefore = store.selectionSummary
        XCTAssertTrue(summaryBefore.title.isMultiple, "Unique titles must summarize as <Multiple Values>")
        XCTAssertTrue(summaryBefore.trackNumber.isMultiple, "Unique track numbers must summarize as <Multiple Values>")

        let cover = try AudioArtworkHelper.makePayload(from: try makeTestImageData(width: 400, height: 400, asPNG: false))
        var patch = AudioTagBatchPatch()
        patch.album = .set("Shared Album Title")
        patch.albumArtist = .set("Shared Album Artist")
        patch.artwork = .set(cover)
        store.applyPatchToSelected(patch)

        XCTAssertEqual(store.dirtyTracksCount, 3)
        await store.saveAll()
        XCTAssertEqual(store.dirtyTracksCount, 0)

        let r1 = try await AudioTagMetadataService.readTags(from: t1)
        let r2 = try await AudioTagMetadataService.readTags(from: t2)
        let r3 = try await AudioTagMetadataService.readTags(from: t3)

        // Unique fields untouched
        XCTAssertEqual([r1.title, r2.title, r3.title], ["Intro", "Verse", "Finale"])
        XCTAssertEqual([r1.trackNumber, r2.trackNumber, r3.trackNumber], [1, 2, 3])
        // Shared fields updated across all 3
        for rec in [r1, r2, r3] {
            XCTAssertEqual(rec.album, "Shared Album Title")
            XCTAssertEqual(rec.albumArtist, "Shared Album Artist")
            XCTAssertEqual(rec.artwork?.info.width, 400)
        }

        // Apply Album Info & Cover to All propagates Artist, fills empty Album Artist, and preserves explicit distinct Album Artist + unique Title & Track #
        store.selectedIDs = [store.tracks[0].id]
        store.lastClickedID = store.tracks[0].id
        var artistPatch = AudioTagBatchPatch()
        artistPatch.artist = .set("Propagated Album Artist")
        artistPatch.albumArtist = .set("Primary Album Artist")
        artistPatch.genre = .set("Electronic")
        store.applyPatchToSelected(artistPatch)

        // Track 2 has empty albumArtist -> should be filled; Track 3 keeps explicit distinct albumArtist
        store.selectedIDs = [store.tracks[1].id]
        var clearAlbumArtist = AudioTagBatchPatch()
        clearAlbumArtist.albumArtist = .set("")
        store.applyPatchToSelected(clearAlbumArtist)

        store.selectedIDs = [store.tracks[2].id]
        var customAlbumArtist = AudioTagBatchPatch()
        customAlbumArtist.albumArtist = .set("Featured Guest Collab")
        store.applyPatchToSelected(customAlbumArtist)

        store.selectedIDs = [store.tracks[0].id]
        store.lastClickedID = store.tracks[0].id
        store.applyAlbumInfoAndCoverToAll()

        XCTAssertEqual(store.tracks.map(\.draftTags.artist), ["Propagated Album Artist", "Propagated Album Artist", "Propagated Album Artist"])
        XCTAssertEqual(store.tracks.map(\.draftTags.albumArtist), ["Primary Album Artist", "Primary Album Artist", "Featured Guest Collab"])
        XCTAssertEqual(store.tracks.map(\.draftTags.genre), ["Electronic", "Electronic", "Electronic"])
        XCTAssertEqual(store.tracks.map(\.draftTags.title), ["Intro", "Verse", "Finale"])
        XCTAssertEqual(store.tracks.map(\.draftTags.trackNumber), [1, 2, 3])
        XCTAssertEqual(store.dirtyTracksCount, 3)
        XCTAssertNotNil(store.statusMessage)
    }

    // MARK: - 3. Deep Audio Technical Inspector

    func testDeepAudioTechnicalInspectorAcrossWAVFLACMP3AndM4A() async throws {
        let wavURL = try await makeSyntheticAudio(named: "inspect.wav", codecArgs: ["-c:a", "pcm_s16le"])
        let flacURL = try await makeSyntheticAudio(named: "inspect.flac", codecArgs: ["-c:a", "flac"])
        let mp3URL = try await makeSyntheticAudio(named: "inspect.mp3", codecArgs: ["-c:a", "libmp3lame", "-b:a", "320k"])
        let m4aURL = try await makeSyntheticAudio(named: "inspect.m4a", codecArgs: ["-c:a", "aac", "-b:a", "256k"])

        let cover = try AudioArtworkHelper.makePayload(from: try makeTestImageData(width: 600, height: 600, asPNG: true))
        try await AudioTagMetadataService.writeTags(AudioTagRecord(title: "Cover Test", artwork: cover), to: flacURL)
        try await AudioTagMetadataService.writeTags(AudioTagRecord(title: "MP3 Tag"), to: mp3URL)

        let wavInfo = try await AudioTechnicalInspector.shared.inspect(url: wavURL)
        XCTAssertEqual(wavInfo.containerFormat, "WAV")
        XCTAssertEqual(wavInfo.sampleRateHz, 44_100)
        XCTAssertEqual(wavInfo.channels, 2)
        XCTAssertFalse(wavInfo.isLossySource)
        XCTAssertEqual(wavInfo.bitrateMode, .lossless)
        XCTAssertGreaterThan(wavInfo.durationSeconds, 1.5)

        let flacInfo = try await AudioTechnicalInspector.shared.inspect(url: flacURL)
        XCTAssertEqual(flacInfo.codecName, "flac")
        XCTAssertFalse(flacInfo.isLossySource)
        XCTAssertEqual(flacInfo.tagStandard, .vorbisComment)
        XCTAssertEqual(flacInfo.artworkInfo?.format, "PNG")
        XCTAssertEqual(flacInfo.artworkInfo?.width, 600)

        let mp3Info = try await AudioTechnicalInspector.shared.inspect(url: mp3URL)
        XCTAssertEqual(mp3Info.codecName, "mp3")
        XCTAssertTrue(mp3Info.isLossySource)
        XCTAssertEqual(mp3Info.tagStandard, .id3v23)

        let m4aInfo = try await AudioTechnicalInspector.shared.inspect(url: m4aURL)
        XCTAssertEqual(m4aInfo.codecName, "aac")
        XCTAssertTrue(m4aInfo.isLossySource)
        XCTAssertEqual(m4aInfo.tagStandard, .mp4Atoms)
    }

    // MARK: - 4. Spotify Compatibility, 1-Click Optimizer, Fast Path & Safe Trash Overwrite

    func testSpotifyCompatibilityOptimizerFastPathAndInjectableTrashOverwrite() async throws {
        // A. FLAC with oversized PNG cover -> flagged incompatible + artwork warnings
        let flacURL = try await makeSyntheticAudio(named: "album_track.flac", codecArgs: ["-c:a", "flac"])
        let bigPNG = try makeTestImageData(width: 1200, height: 1200, asPNG: true)
        let flacTags = AudioTagRecord(
            title: "Midnight Run",
            artist: "Synth Wave",
            album: "Neon Nights",
            albumArtist: "Synth Wave",
            artwork: try AudioArtworkHelper.makePayload(from: bigPNG)
        )
        try await AudioTagMetadataService.writeTags(flacTags, to: flacURL)

        let flacReport = try await SpotifyLocalFilesService.evaluate(url: flacURL)
        XCTAssertEqual(flacReport.level, .incompatible)
        XCTAssertTrue(flacReport.issues.contains(where: { $0.id == "codec.incompatible" }))
        XCTAssertTrue(flacReport.issues.contains(where: { $0.id == "artwork.format" }))
        XCTAssertTrue(flacReport.issues.contains(where: { $0.id == "artwork.dimensions" }))

        // Convert FLAC -> MP3 320k with Overwrite Original using injectable trash handler (never touches real macOS Trash!)
        final class TrashRecorder: @unchecked Sendable {
            var trashedURLs: [URL] = []
        }
        let recorder = TrashRecorder()

        let optResult = try await SpotifyLocalFilesService.makeSpotifyReady(
            url: flacURL,
            targetFormat: .mp3_320,
            outputMode: .overwriteOriginal,
            trashHandler: { url in
                recorder.trashedURLs.append(url)
                try FileManager.default.removeItem(at: url)
            }
        )

        XCTAssertFalse(optResult.usedFastPath)
        XCTAssertTrue(optResult.trashedOriginal)
        XCTAssertEqual(recorder.trashedURLs.map(\.lastPathComponent), ["album_track.flac"])
        XCTAssertEqual(optResult.outputURL.pathExtension.lowercased(), "mp3")
        XCTAssertEqual(optResult.reportAfter.level, .ready, "Converted MP3 with optimized JPEG cover & core tags must be Spotify Ready: \(optResult.reportAfter.issues)")
        XCTAssertEqual(optResult.reportAfter.technicalInfo.tagStandard, .id3v23)
        XCTAssertEqual(optResult.reportAfter.technicalInfo.artworkInfo?.format, "JPEG")
        XCTAssertLessThanOrEqual(optResult.reportAfter.technicalInfo.artworkInfo?.width ?? 9999, 1000)

        // B. MP3 with ID3v2.4 -> Smart Fast Path (-c:a copy) upgrades to ID3v2.3 without re-encoding
        let v24URL = sandbox.documentsURL.appendingPathComponent("id3v24_source.mp3")
        try await runFFmpeg([
            "-f", "lavfi", "-i", "sine=frequency=520:sample_rate=44100:duration=2",
            "-c:a", "libmp3lame", "-b:a", "192k",
            "-id3v2_version", "4",
            "-metadata", "title=V24 Track",
            "-metadata", "artist=V24 Artist",
            "-metadata", "album=V24 Album",
            "-metadata", "album_artist=V24 Artist",
            v24URL.path
        ])

        let v24Report = try await SpotifyLocalFilesService.evaluate(url: v24URL)
        XCTAssertEqual(v24Report.level, .warnings)
        XCTAssertEqual(v24Report.technicalInfo.tagStandard, .id3v24)
        XCTAssertTrue(v24Report.canUseLosslessFastPath)

        let fastRes = try await SpotifyLocalFilesService.makeSpotifyReady(
            url: v24URL,
            targetFormat: .mp3_320,
            outputMode: .saveAsCopy
        )
        XCTAssertTrue(fastRes.usedFastPath, "MP3 ID3v2.4 -> ID3v2.3 must use lossless -c:a copy fast path")
        XCTAssertEqual(fastRes.reportAfter.technicalInfo.tagStandard, .id3v23)
        XCTAssertEqual(fastRes.reportAfter.level, .ready)
    }

    // MARK: - 5. Tag Automation (Filename->Tags, Rename, Junk Cleaner, Auto-Number, .lrc)

    func testTagAutomationAndLyricsImportExport() throws {
        // Filename -> Tags
        let p1 = AudioTagAutomationHelper.parseTagsFromFilename("01 - Daft Punk - Digital Love.mp3")
        XCTAssertEqual(p1.trackNumber, 1)
        XCTAssertEqual(p1.artist, "Daft Punk")
        XCTAssertEqual(p1.title, "Digital Love")

        let p2 = AudioTagAutomationHelper.parseTagsFromFilename("1-03. Stairway to Heaven.flac")
        XCTAssertEqual(p2.discNumber, 1)
        XCTAssertEqual(p2.trackNumber, 3)
        XCTAssertEqual(p2.title, "Stairway to Heaven")

        let p3 = AudioTagAutomationHelper.parseTagsFromFilename("Sezen Aksu - Gülümse.mp3")
        XCTAssertNil(p3.trackNumber)
        XCTAssertEqual(p3.artist, "Sezen Aksu")
        XCTAssertEqual(p3.title, "Gülümse")

        // Junk Cleaner
        let dirty = AudioTagRecord(
            title: "midnight   city (Official Video) [320kbps]  ",
            artist: "M83 [FLAC] (Official Audio)",
            album: "Hurry Up (Lyrics)"
        )
        let cleaned = AudioTagAutomationHelper.cleanJunkTags(dirty, applyTitleCase: true)
        XCTAssertEqual(cleaned.title, "Midnight City")
        XCTAssertEqual(cleaned.artist, "M83")
        XCTAssertEqual(cleaned.album, "Hurry Up")

        // Auto-Number
        let numbered = AudioTagAutomationHelper.autoNumberTracks([AudioTagRecord(title: "A"), AudioTagRecord(title: "B"), AudioTagRecord(title: "C")])
        XCTAssertEqual(numbered.map(\.trackNumber), [1, 2, 3])
        XCTAssertEqual(numbered.map(\.trackTotal), [3, 3, 3])

        // Collision-safe Rename from Tags
        let rawFile = sandbox.documentsURL.appendingPathComponent("unnamed.mp3")
        try Data("stub".utf8).write(to: rawFile)
        let renamed = try AudioTagAutomationHelper.renameFileFromTags(
            url: rawFile,
            tags: AudioTagRecord(title: "Digital Love", artist: "Daft Punk", trackNumber: 3)
        )
        XCTAssertEqual(renamed.lastPathComponent, "03 - Daft Punk - Digital Love.mp3")
        XCTAssertTrue(FileManager.default.fileExists(atPath: renamed.path))

        // .lrc Import & Export
        let lrcURL = sandbox.documentsURL.appendingPathComponent("sample.lrc")
        let lrcContent = "[00:00.50] Çiçekler açar İstanbul'da\n[00:04.20] Şarkı devam eder"
        try AudioLyricsFileHelper.exportLyrics(lrcContent, to: lrcURL)
        let imported = try AudioLyricsFileHelper.importLyrics(from: lrcURL)
        XCTAssertEqual(imported, lrcContent)
    }

    // MARK: - 6. Studio Audio Enhancer & Lossless Mastering (Audio + Video + Safe Overwrite)

    func testStudioAudioEnhancerAudioPresetsVideoRemuxAndSafeOverwrite() async throws {
        // A. Synthetic quiet MP3 with tags & cover -> Music Studio Master -> FLAC 24-bit
        let mp3Source = try await makeSyntheticAudio(
            named: "quiet_demo.mp3",
            codecArgs: ["-c:a", "libmp3lame", "-b:a", "192k"],
            durationSeconds: 3.0,
            volumeLinear: 0.05
        )
        let cover = try AudioArtworkHelper.makePayload(from: try makeTestImageData(width: 400, height: 400, asPNG: false))
        try await AudioTagMetadataService.writeTags(
            AudioTagRecord(title: "Master Track", artist: "Local Studio", album: "Masters", artwork: cover),
            to: mp3Source
        )

        var musicOpts = AudioStudioEnhancerOptions.defaults(for: .musicStudioMaster)
        musicOpts.outputFormat = .flac24
        musicOpts.outputMode = .saveAsCopy

        let flacMaster = try await AudioStudioEnhancerService.enhance(
            url: mp3Source,
            options: musicOpts,
            measureLoudness: true
        )

        XCTAssertEqual(flacMaster.outputURL.pathExtension.lowercased(), "flac")
        XCTAssertEqual(flacMaster.afterInfo.codecName, "flac")
        XCTAssertEqual(flacMaster.afterInfo.bitDepth, 24)
        XCTAssertNotNil(flacMaster.advisory, "Lossy MP3 -> Lossless FLAC must emit honest advisory")
        if let beforeLUFS = flacMaster.beforeLUFS, let afterLUFS = flacMaster.afterLUFS {
            XCTAssertGreaterThan(afterLUFS, beforeLUFS + 3.0, "Loudnorm mastering should raise quiet track loudness toward -14 LUFS")
        }
        let masteredTags = try await AudioTagMetadataService.readTags(from: flacMaster.outputURL)
        XCTAssertEqual(masteredTags.title, "Master Track")
        XCTAssertEqual(masteredTags.artist, "Local Studio")
        XCTAssertNotNil(masteredTags.artwork, "Cover art must survive Studio Mastering into FLAC")

        // B. Synthetic WAV -> Vocal & Voice Studio -> MP3 320k with Overwrite Original (injectable trash)
        let wavSource = try await makeSyntheticAudio(
            named: "voice_memo.wav",
            codecArgs: ["-c:a", "pcm_s16le"],
            durationSeconds: 3.0,
            volumeLinear: 0.1
        )
        var vocalOpts = AudioStudioEnhancerOptions.defaults(for: .vocalVoiceStudio)
        vocalOpts.outputFormat = .mp3_320
        vocalOpts.outputMode = .overwriteOriginal

        final class TrashBox: @unchecked Sendable { var trashed: [URL] = [] }
        let trashBox = TrashBox()

        let mp3Master = try await AudioStudioEnhancerService.enhance(
            url: wavSource,
            options: vocalOpts,
            trashHandler: { url in
                trashBox.trashed.append(url)
                try FileManager.default.removeItem(at: url)
            }
        )
        XCTAssertEqual(mp3Master.outputURL.pathExtension.lowercased(), "mp3")
        XCTAssertEqual(mp3Master.afterInfo.codecName, "mp3")
        XCTAssertEqual(mp3Master.afterInfo.tagStandard, .id3v23)
        XCTAssertNil(mp3Master.advisory, "WAV -> MP3 should NOT show lossy-to-lossless advisory")
        XCTAssertTrue(mp3Master.trashedOriginal)
        XCTAssertEqual(trashBox.trashed.map(\.lastPathComponent), ["voice_memo.wav"])

        // C. Synthetic MP4 Video -> keepVideoReplaceAudio (-c:v copy) preserves video stream while enhancing audio
        let mp4Source = try await makeSyntheticMP4Video(named: "clip_demo.mp4")
        let beforeVideo = try await AudioTechnicalInspector.shared.inspect(url: mp4Source, includeArtwork: false)
        XCTAssertTrue(beforeVideo.hasVideoStream)

        var videoOpts = AudioStudioEnhancerOptions.defaults(for: .vocalVoiceStudio)
        videoOpts.outputFormat = .keepVideoReplaceAudio
        videoOpts.outputMode = .saveAsCopy

        let enhancedVideo = try await AudioStudioEnhancerService.enhance(
            url: mp4Source,
            options: videoOpts
        )
        XCTAssertEqual(enhancedVideo.outputURL.pathExtension.lowercased(), "mp4")
        XCTAssertTrue(enhancedVideo.afterInfo.hasVideoStream)
        XCTAssertEqual(enhancedVideo.afterInfo.videoCodecName, beforeVideo.videoCodecName, "Video stream must remain bit-copied (-c:v copy)")
        XCTAssertEqual(enhancedVideo.afterInfo.durationSeconds, beforeVideo.durationSeconds, accuracy: 0.4)
    }

    // MARK: - 7. UI Layout Check (820×580 EN & TR — Zero Clipping)

    func testMetadataAlbumStudioAndStudioEnhancerRenderCleanlyAt820x580InENAndTR() async throws {
        let cover = try AudioArtworkHelper.makePayload(from: try makeTestImageData(width: 400, height: 400, asPNG: false))
        let trackURL = try await makeSyntheticAudio(named: "ui_layout_track.flac", codecArgs: ["-c:a", "flac"], durationSeconds: 1.0)
        let trackURL2 = try await makeSyntheticAudio(named: "ui_layout_track2.mp3", codecArgs: ["-c:a", "libmp3lame", "-b:a", "192k"], durationSeconds: 1.0)
        try await AudioTagMetadataService.writeTags(
            AudioTagRecord(title: "Layout Check", artist: "Studio Test", album: "Test LP", albumArtist: "Studio Test", trackNumber: 1, artwork: cover),
            to: trackURL
        )
        try await AudioTagMetadataService.writeTags(
            AudioTagRecord(title: "Second Track", artist: "Studio Test", album: "Test LP", albumArtist: "Studio Test", trackNumber: 2, artwork: cover),
            to: trackURL2
        )

        let store = AudioAlbumStudioStore()
        await store.loadURLs([trackURL, trackURL2])

        // Verify store Spotify optimization & mastering status refresh immediately
        store.selectedIDs = [store.tracks[0].id]
        await store.makeSelectedSpotifyReady(targetFormat: .mp3_320, overwriteOriginal: false)
        XCTAssertEqual(store.tracks.count, 3, "Save-as-copy Spotify optimization should add & select the ready MP3 track")
        XCTAssertEqual(store.selectedTracks.first?.spotifyReport?.level, .ready)
        XCTAssertNotNil(store.spotifyStatusMessage)
        XCTAssertNotNil(store.statusMessage)

        let detailSize = NSSize(
            width: AppTheme.Layout.minWindowWidth - AppTheme.Layout.mainSidebarMin,
            height: AppTheme.Layout.minWindowHeight - 52
        )

        func verify<V: View>(_ view: V, label: String) {
            for lang in ["en", "tr"] {
                let host = NSHostingController(
                    rootView: view
                        .environment(\.locale, Locale(identifier: lang))
                        .frame(width: detailSize.width, height: detailSize.height)
                )
                host.view.frame = NSRect(origin: .zero, size: detailSize)
                host.view.layoutSubtreeIfNeeded()
                XCTAssertFalse(host.view.fittingSize.width.isNaN, "[\(lang)] \(label) width NaN")
                XCTAssertFalse(host.view.fittingSize.height.isNaN, "[\(lang)] \(label) height NaN")
                XCTAssertLessThanOrEqual(host.view.fittingSize.width, detailSize.width + 0.5, "[\(lang)] \(label) width overflow")
                XCTAssertLessThanOrEqual(host.view.fittingSize.height, detailSize.height + 0.5, "[\(lang)] \(label) height overflow")
            }
        }

        verify(
            MetadataView(
                metadataManager: MetadataManager.shared,
                initialMode: .audioAlbum,
                audioAlbumStore: store
            ),
            label: "MetadataView(AudioAlbumStudio)"
        )
        verify(
            AudioStudioEnhancerView(initialInputURLs: [trackURL]),
            label: "AudioStudioEnhancerView"
        )
    }
}
