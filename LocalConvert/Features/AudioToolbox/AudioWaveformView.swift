import SwiftUI
import AVFoundation
import os

// MARK: - Audio A/B Preview Selection

enum AudioABPreviewSource: String, CaseIterable, Identifiable, Sendable {
    case original = "Original (A)"
    case processed = "Processed (B)"

    var id: String { rawValue }
}

// MARK: - Audio Preview Player (Single-Track + Synchronized A/B Preview)

@MainActor
final class AudioPreviewController: ObservableObject {
    @Published var isPlaying: Bool = false
    @Published var currentTime: Double = 0
    @Published var activeABSelection: AudioABPreviewSource = .original
    @Published var isLooping: Bool = false
    @Published var isLoudnessMatched: Bool = true
    @Published private(set) var abSessionReady: Bool = false
    @Published private(set) var abDurationA: Double = 0
    @Published private(set) var abDurationB: Double = 0
    @Published private(set) var abGainA: Float = 1.0
    @Published private(set) var abGainB: Float = 1.0
    @Published private(set) var abSourceURL: URL? = nil
    @Published private(set) var abErrorMessage: String? = nil

    private var player: AVAudioPlayer?
    private var playerA: AVAudioPlayer?
    private var playerB: AVAudioPlayer?
    private var timer: Timer?
    private var stopAtTime: Double?

    private let arbitrationCenter: PlaybackArbitrationCenter
    private let cleanupLock: OSAllocatedUnfairLock<(center: PlaybackArbitrationCenter, token: PlaybackArbitrationRegistrationToken?, tempDirs: [URL])>

    init(arbitrationCenter: PlaybackArbitrationCenter = .shared) {
        self.arbitrationCenter = arbitrationCenter
        self.cleanupLock = OSAllocatedUnfairLock(initialState: (center: arbitrationCenter, token: nil, tempDirs: []))
        let token = arbitrationCenter.registerClient(.audioStudioPreview) { [weak self] in
            self?.pauseFromArbitration()
        }
        cleanupLock.withLock { $0.token = token }
    }

    deinit {
        let state = cleanupLock.withLock { box -> (PlaybackArbitrationCenter, PlaybackArbitrationRegistrationToken?, [URL]) in
            let copy = (box.center, box.token, box.tempDirs)
            box.token = nil
            box.tempDirs = []
            return copy
        }
        for dir in state.2 {
            try? FileManager.default.removeItem(at: dir)
        }
        if let token = state.1 {
            let center = state.0
            Task { @MainActor in
                center.unregisterClient(token)
            }
        }
    }

    // MARK: - Loudness Match Math (Attenuation-Only, Zero Clipping)

    nonisolated static func computeLoudnessMatchGains(
        originalLUFS: Double?,
        processedLUFS: Double?
    ) -> (gainA: Float, gainB: Float) {
        guard let a = originalLUFS, a.isFinite, a > -70.0,
              let b = processedLUFS, b.isFinite, b > -70.0 else {
            return (1.0, 1.0)
        }
        let reference = min(a, b)
        let diffA = reference - a // <= 0 dB
        let diffB = reference - b // <= 0 dB
        let linA = Float(min(1.0, max(0.05, pow(10.0, diffA / 20.0))))
        let linB = Float(min(1.0, max(0.05, pow(10.0, diffB / 20.0))))
        return (linA, linB)
    }

    nonisolated static func clampedSwitchTimestamp(
        currentTime: Double,
        targetDuration: Double
    ) -> Double {
        let safeCurrent = currentTime.isFinite ? max(0, currentTime) : 0
        let safeMax = max(0, targetDuration - 0.05)
        return max(0, min(safeCurrent, safeMax))
    }

    // MARK: - Single-Track Preview (Legacy AudioToolbox Trim Preview)

    func togglePlay(url: URL, startTime: Double, endTime: Double?) {
        if isPlaying {
            stop()
            return
        }
        do {
            arbitrationCenter.notifyPlaybackStarted(by: .audioStudioPreview)
            let audioPlayer = try AVAudioPlayer(contentsOf: url)
            audioPlayer.prepareToPlay()
            let clampedStart = Self.clampedSwitchTimestamp(currentTime: startTime, targetDuration: audioPlayer.duration)
            audioPlayer.currentTime = clampedStart
            audioPlayer.numberOfLoops = isLooping ? -1 : 0
            audioPlayer.play()

            self.player = audioPlayer
            self.stopAtTime = endTime
            self.currentTime = clampedStart
            self.isPlaying = true
            startTickTimer()
        } catch {
            stop()
        }
    }

    // MARK: - Synchronized A/B Preview Session

    func loadABSession(
        originalURL: URL,
        processedURL: URL,
        originalLUFS: Double? = nil,
        processedLUFS: Double? = nil,
        tempDirectoryRoot: URL? = nil
    ) async throws {
        clearABSession()
        abErrorMessage = nil

        let sessionTempDir = (tempDirectoryRoot ?? FileManager.default.temporaryDirectory)
            .appendingPathComponent("LocalConvert-ABPreview-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: sessionTempDir, withIntermediateDirectories: true)
        cleanupLock.withLock { $0.tempDirs.append(sessionTempDir) }

        do {
            let pA = try await makeCompatibleAVAudioPlayer(for: originalURL, label: "orig_a", tempDir: sessionTempDir)
            try Task.checkCancellation()
            let pB = try await makeCompatibleAVAudioPlayer(for: processedURL, label: "proc_b", tempDir: sessionTempDir)
            try Task.checkCancellation()

            let (gA, gB) = Self.computeLoudnessMatchGains(
                originalLUFS: originalLUFS,
                processedLUFS: processedLUFS
            )
            pA.prepareToPlay()
            pB.prepareToPlay()
            pA.numberOfLoops = isLooping ? -1 : 0
            pB.numberOfLoops = isLooping ? -1 : 0
            pA.volume = isLoudnessMatched ? gA : 1.0
            pB.volume = isLoudnessMatched ? gB : 1.0

            self.playerA = pA
            self.playerB = pB
            self.abDurationA = pA.duration
            self.abDurationB = pB.duration
            self.abGainA = gA
            self.abGainB = gB
            self.abSourceURL = originalURL
            self.activeABSelection = .original
            self.currentTime = 0
            self.abSessionReady = true
        } catch {
            clearABSession()
            abErrorMessage = error.localizedDescription
            throw error
        }
    }

    var activeABPlayer: AVAudioPlayer? {
        activeABSelection == .original ? playerA : playerB
    }

    var activeABDuration: Double {
        activeABSelection == .original ? abDurationA : abDurationB
    }

    func playAB() {
        guard abSessionReady, let target = activeABPlayer else { return }
        arbitrationCenter.notifyPlaybackStarted(by: .audioStudioPreview)
        let clamped = Self.clampedSwitchTimestamp(currentTime: currentTime, targetDuration: target.duration)
        target.numberOfLoops = isLooping ? -1 : 0
        target.volume = appliedGain(for: activeABSelection)
        target.currentTime = clamped
        target.play()
        self.player = target
        self.stopAtTime = nil
        self.currentTime = clamped
        self.isPlaying = true
        startTickTimer()
    }

    func pauseAB() {
        if let active = activeABPlayer {
            currentTime = active.currentTime
            active.pause()
        }
        timer?.invalidate()
        timer = nil
        isPlaying = false
    }

    func toggleABPlayPause() {
        if isPlaying {
            pauseAB()
        } else {
            playAB()
        }
    }

    func seekAB(to seconds: Double) {
        guard abSessionReady, let active = activeABPlayer else { return }
        let clamped = Self.clampedSwitchTimestamp(currentTime: seconds, targetDuration: active.duration)
        active.currentTime = clamped
        currentTime = clamped
    }

    /// Switches seamlessly between Original (A) and Processed (B) while preserving exact clamped playback
    /// timestamp, loop state, and loudness-match gain without interrupting active playback.
    func selectAB(_ selection: AudioABPreviewSource) {
        guard abSessionReady else {
            activeABSelection = selection
            return
        }
        guard selection != activeABSelection else { return }

        let wasPlaying = isPlaying
        let previousPlayer = activeABPlayer
        let capturedTime = previousPlayer?.currentTime ?? currentTime
        previousPlayer?.pause()

        activeABSelection = selection
        guard let nextPlayer = activeABPlayer else {
            isPlaying = false
            return
        }

        let clampedTime = Self.clampedSwitchTimestamp(
            currentTime: capturedTime,
            targetDuration: nextPlayer.duration
        )
        nextPlayer.numberOfLoops = isLooping ? -1 : 0
        nextPlayer.volume = appliedGain(for: selection)
        nextPlayer.currentTime = clampedTime
        self.player = nextPlayer
        self.currentTime = clampedTime

        if wasPlaying {
            nextPlayer.play()
            self.isPlaying = true
            startTickTimer()
        }
    }

    func setLooping(_ looping: Bool) {
        isLooping = looping
        let loops = looping ? -1 : 0
        player?.numberOfLoops = loops
        playerA?.numberOfLoops = loops
        playerB?.numberOfLoops = loops
    }

    func setLoudnessMatched(_ matched: Bool) {
        isLoudnessMatched = matched
        playerA?.volume = appliedGain(for: .original)
        playerB?.volume = appliedGain(for: .processed)
    }

    func clearABSession() {
        stop()
        playerA?.stop()
        playerB?.stop()
        playerA = nil
        playerB = nil
        abSessionReady = false
        abDurationA = 0
        abDurationB = 0
        abGainA = 1.0
        abGainB = 1.0
        abSourceURL = nil
        currentTime = 0

        let dirs = cleanupLock.withLock { box -> [URL] in
            let copy = box.tempDirs
            box.tempDirs = []
            return copy
        }
        for dir in dirs {
            try? FileManager.default.removeItem(at: dir)
        }
    }

    var trackedTempDirectoriesForTesting: [URL] {
        cleanupLock.withLock { $0.tempDirs }
    }

    // MARK: - Internal Helpers

    private func appliedGain(for source: AudioABPreviewSource) -> Float {
        guard isLoudnessMatched else { return 1.0 }
        return source == .original ? abGainA : abGainB
    }

    private func pauseFromArbitration() {
        if abSessionReady {
            pauseAB()
        } else {
            stop()
        }
    }

    private func startTickTimer() {
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 0.04, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.tick()
            }
        }
    }

    private func tick() {
        guard let player else {
            stop()
            return
        }
        if !player.isPlaying {
            if isLooping && abSessionReady {
                player.currentTime = 0
                player.play()
                currentTime = 0
                return
            }
            stop()
            return
        }
        currentTime = player.currentTime
        if let limit = stopAtTime, limit > 0, player.currentTime >= limit {
            stop()
        }
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        player?.stop()
        player = nil
        isPlaying = false
    }

    /// Loads an `AVAudioPlayer`, transparently decoding non-CoreAudio containers (e.g., Opus/Ogg/WMA)
    /// into a temporary PCM WAV inside `tempDir` via bundled FFmpeg 9.1.
    private func makeCompatibleAVAudioPlayer(
        for url: URL,
        label: String,
        tempDir: URL
    ) async throws -> AVAudioPlayer {
        if let direct = try? AVAudioPlayer(contentsOf: url), direct.duration > 0 {
            return direct
        }
        let provider = BundledFFmpegProvider(fallbackToSystem: BundledBinarySecurityPolicy.allowsSystemFallback)
        guard let ffmpegPath = await provider.findFFmpegPath() else {
            throw ConversionError.engineNotAvailable("Bundled FFmpeg is required to decode '\(url.lastPathComponent)' for A/B preview.")
        }
        let decodedWAV = tempDir.appendingPathComponent("\(label)_\(UUID().uuidString).wav")
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: ffmpegPath)
        proc.arguments = [
            "-y", "-hide_banner", "-v", "error",
            "-i", url.path,
            "-vn",
            "-c:a", "pcm_s16le",
            decodedWAV.path
        ]
        let out = try await AsyncProcessRunner.run(proc, stdin: .nullDevice, timeout: 60)
        guard out.terminationStatus == 0,
              FileManager.default.fileExists(atPath: decodedWAV.path) else {
            let err = String(data: out.stderr, encoding: .utf8) ?? "FFmpeg decode failed"
            throw ConversionError.engineExecutionFailed("Unable to prepare A/B preview audio.", underlyingError: err)
        }
        return try AVAudioPlayer(contentsOf: decodedWAV)
    }
}

// MARK: - Interactive Waveform View

struct AudioWaveformView: View {
    let waveform: AudioWaveformData
    @Binding var trimStart: Double
    @Binding var trimEnd: Double
    let segments: [AudioTrimSegment]
    let silenceIntervals: [AudioSilenceInterval]
    let currentTime: Double

    @State private var zoomScale: CGFloat = 1.0

    var body: some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.xs + 2) {
            HStack(spacing: 6) {
                Text("Zoom:")
                    .font(AppTheme.Typography.rowSubtitle)
                    .foregroundStyle(.secondary)
                ForEach([CGFloat(1.0), CGFloat(2.0), CGFloat(4.0)], id: \.self) { z in
                    Button("\(Int(z))×") { zoomScale = z }
                        .buttonStyle(.bordered)
                        .controlSize(.mini)
                        .tint(zoomScale == z ? .accentColor : .secondary)
                }
                Spacer()
                if zoomScale > 1.0 {
                    Text("Scroll horizontally to inspect zoomed waveform")
                        .font(AppTheme.Typography.rowSubtitle)
                        .foregroundStyle(.secondary)
                }
            }

            GeometryReader { outerGeo in
                let baseWidth = max(1, outerGeo.size.width)
                let width = baseWidth * zoomScale
                let height = max(1, outerGeo.size.height)
                let duration = max(0.01, waveform.duration)

                ScrollView(.horizontal, showsIndicators: zoomScale > 1.0) {
                    ZStack(alignment: .leading) {
                        // Background track
                        RoundedRectangle(cornerRadius: AppTheme.Radius.sm)
                            .fill(AppTheme.Colors.cardBackground)

                        // Detected silence regions
                        ForEach(silenceIntervals) { interval in
                            let x0 = CGFloat(interval.start / duration) * width
                            let w = max(2, CGFloat(interval.duration / duration) * width)
                            Rectangle()
                                .fill(AppTheme.Colors.warning.opacity(0.22))
                                .frame(width: w, height: height)
                                .offset(x: x0)
                        }

                        // Active multi-segments highlight (if present)
                        ForEach(segments) { seg in
                            let x0 = CGFloat(seg.startTime / duration) * width
                            let w = max(2, CGFloat(seg.duration / duration) * width)
                            Rectangle()
                                .fill(Color.green.opacity(0.18))
                                .frame(width: w, height: height)
                                .offset(x: x0)
                        }

                        // Waveform Peak + RMS bars rendered cleanly via Canvas
                        Canvas { context, size in
                            let count = waveform.peaks.count
                            guard count > 0 else { return }
                            let step = size.width / CGFloat(count)
                            let midY = size.height / 2.0
                            let maxHalf = max(4, (size.height - 12) / 2.0)

                            for idx in 0..<count {
                                let binTime = (Double(idx) + 0.5) / Double(count) * duration
                                let inSelection = binTime >= trimStart && binTime <= trimEnd

                                let peakAmp = CGFloat(max(0.03, waveform.peaks[idx]))
                                let rmsAmp = idx < waveform.rms.count ? CGFloat(waveform.rms[idx]) : peakAmp * 0.65

                                let x = CGFloat(idx) * step
                                let barW = max(1.2, step - 0.8)

                                let peakH = peakAmp * maxHalf * 2.0
                                let peakRect = CGRect(x: x, y: midY - peakH / 2.0, width: barW, height: peakH)
                                context.fill(
                                    Path(roundedRect: peakRect, cornerRadius: 0.8),
                                    with: .color(inSelection ? Color.accentColor.opacity(0.45) : Color.secondary.opacity(0.25))
                                )

                                let rmsH = max(2.0, rmsAmp * maxHalf * 2.0)
                                let rmsRect = CGRect(x: x, y: midY - rmsH / 2.0, width: barW, height: rmsH)
                                context.fill(
                                    Path(roundedRect: rmsRect, cornerRadius: 0.8),
                                    with: .color(inSelection ? Color.accentColor : Color.secondary.opacity(0.45))
                                )
                            }
                        }

                        // Playhead line
                        if currentTime > 0 && currentTime <= duration {
                            let px = CGFloat(currentTime / duration) * width
                            Rectangle()
                                .fill(Color.primary)
                                .frame(width: 1.5, height: height)
                                .offset(x: px)
                        }

                        // Start Handle
                        let startX = CGFloat(min(trimStart, trimEnd) / duration) * width
                        trimHandle(color: .accentColor, alignmentLeft: true)
                            .offset(x: max(0, min(width - 10, startX - 5)))
                            .gesture(
                                DragGesture(minimumDistance: 0)
                                    .onChanged { val in
                                        let ratio = max(0, min(1, val.location.x / width))
                                        let newTime = Double(ratio) * duration
                                        trimStart = min(newTime, max(0, trimEnd - 0.05))
                                    }
                            )

                        // End Handle
                        let endX = CGFloat(max(trimStart, trimEnd) / duration) * width
                        trimHandle(color: .accentColor, alignmentLeft: false)
                            .offset(x: max(0, min(width - 10, endX - 5)))
                            .gesture(
                                DragGesture(minimumDistance: 0)
                                    .onChanged { val in
                                        let ratio = max(0, min(1, val.location.x / width))
                                        let newTime = Double(ratio) * duration
                                        trimEnd = max(newTime, min(duration, trimStart + 0.05))
                                    }
                            )
                    }
                    .frame(width: width, height: height)
                    .clipShape(RoundedRectangle(cornerRadius: 6))
                    .overlay(
                        RoundedRectangle(cornerRadius: 6)
                            .stroke(Color(nsColor: .separatorColor), lineWidth: 1)
                    )
                }
            }
            .frame(height: zoomScale > 1.0 ? 102 : 88)

            HStack {
                Text("Start: \(Self.formatTime(trimStart))")
                    .font(AppTheme.Typography.monoCaption)
                    .foregroundStyle(.secondary)
                Spacer()
                Text("Selection: \(Self.formatTime(max(0, trimEnd - trimStart)))")
                    .font(AppTheme.Typography.monoCaption)
                    .fontWeight(.medium)
                Spacer()
                Text("Total: \(Self.formatTime(waveform.duration)) · End: \(Self.formatTime(trimEnd))")
                    .font(AppTheme.Typography.monoCaption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder
    private func trimHandle(color: Color, alignmentLeft: Bool) -> some View {
        ZStack {
            Rectangle()
                .fill(Color.clear)
                .frame(width: 14)
            Rectangle()
                .fill(color)
                .frame(width: 3)
            RoundedRectangle(cornerRadius: 2)
                .fill(color)
                .frame(width: 8, height: 18)
        }
        .contentShape(Rectangle())
        .accessibilityLabel(alignmentLeft ? "Trim start handle" : "Trim end handle")
    }

    static func formatTime(_ seconds: Double) -> String {
        let clamped = max(0, seconds)
        let mins = Int(clamped) / 60
        let secs = clamped.truncatingRemainder(dividingBy: 60)
        return String(format: "%d:%05.2f", mins, secs)
    }
}
