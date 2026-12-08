import SwiftUI

// MARK: - 7. Synchronized Video Jump-Cut Section

struct VideoJumpCutSectionView: View {
    @ObservedObject var store: VideoToolboxStore
    let outputDirectory: URL
    let detailWidth: CGFloat

    @State private var noiseThresholdDB: Double = -35.0
    @State private var minSilenceDurationSeconds: Double = 0.5
    @State private var paddingMarginSeconds: Double = 0.1
    @State private var analysis: VideoJumpCutAnalysis? = nil
    @State private var analyzedParameterSignature: String? = nil
    @State private var isAnalyzing: Bool = false
    @State private var analysisTask: Task<Void, Never>? = nil

    private var currentParameterSignature: String {
        "\(Int(noiseThresholdDB.rounded()))|\(String(format: "%.2f", minSilenceDurationSeconds))|\(String(format: "%.2f", paddingMarginSeconds))"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.md) {
            AppCard(title: "Silence Detection & Jump-Cut", icon: "scissors") {
                VStack(alignment: .leading, spacing: AppTheme.Spacing.sm) {
                    HStack(spacing: AppTheme.Spacing.sm) {
                        Text("Noise Threshold")
                            .font(AppTheme.Typography.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                        Slider(value: $noiseThresholdDB, in: -55...(-15), step: 1)
                        Text("\(Int(noiseThresholdDB.rounded())) dB")
                            .font(AppTheme.Typography.monoCaption)
                            .frame(minWidth: 58, alignment: .trailing)
                    }

                    HStack(spacing: AppTheme.Spacing.sm) {
                        Text("Min Silence Duration")
                            .font(AppTheme.Typography.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                        Slider(value: $minSilenceDurationSeconds, in: 0.2...3.0, step: 0.1)
                        Text(String(format: "%.1f s", minSilenceDurationSeconds))
                            .font(AppTheme.Typography.monoCaption)
                            .frame(minWidth: 58, alignment: .trailing)
                    }

                    HStack(spacing: AppTheme.Spacing.sm) {
                        Text("Padding Margin")
                            .font(AppTheme.Typography.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                        Slider(value: $paddingMarginSeconds, in: 0.0...0.5, step: 0.05)
                        Text(String(format: "%.2f s", paddingMarginSeconds))
                            .font(AppTheme.Typography.monoCaption)
                            .frame(minWidth: 58, alignment: .trailing)
                    }

                    HStack(spacing: AppTheme.Spacing.sm) {
                        Button {
                            analyzeSilence()
                        } label: {
                            Label(
                                isAnalyzing ? String(localized: "Analyzing...") : String(localized: "Analyze Silence"),
                                systemImage: "waveform.path.ecg"
                            )
                            .lineLimit(1)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .disabled(store.primaryVideoURL == nil || store.isRunning || isAnalyzing)
                        .fixedSize(horizontal: true, vertical: false)
                        .accessibilityIdentifier("videoToolbox.jumpCut.analyze")

                        if isAnalyzing {
                            ProgressView()
                                .controlSize(.small)
                        }

                        Spacer(minLength: 0)
                    }

                    if let analysis {
                        AppInfoBanner(
                            style: analysis.keptSegments.isEmpty ? .warning : .info,
                            message: analysisSummaryMessage(analysis)
                        )
                    }
                }
            }

            HStack {
                Spacer(minLength: 0)
                Button {
                    runJumpCutExport()
                } label: {
                    Label("Remove Silence (Jump-Cut)", systemImage: "scissors")
                        .lineLimit(1)
                }
                .buttonStyle(.borderedProminent)
                .disabled(store.primaryVideoURL == nil || store.isRunning || isAnalyzing)
                .fixedSize(horizontal: true, vertical: false)
                .accessibilityIdentifier("videoToolbox.jumpCut.run")
            }
        }
        .onChange(of: store.primaryVideoURL) { _, _ in
            analysisTask?.cancel()
            analysisTask = nil
            isAnalyzing = false
            analysis = nil
            analyzedParameterSignature = nil
        }
        .onDisappear {
            analysisTask?.cancel()
            analysisTask = nil
        }
    }

    private func analysisSummaryMessage(_ analysis: VideoJumpCutAnalysis) -> String {
        if analysis.keptSegments.isEmpty {
            return String(
                localized: "Found \(analysis.silenceIntervals.count) silence intervals and 0 speech segments. Lower the threshold or increase min silence duration."
            )
        }
        let saved = String(format: "%.1f", analysis.estimatedTimeSavedSeconds)
        let outputDur = String(format: "%.1f", analysis.estimatedOutputDurationSeconds)
        return String(
            localized: "\(analysis.keptSegments.count) speech segments kept · \(analysis.silenceIntervals.count) silences · ~\(saved)s saved (est. \(outputDur)s output)"
        )
    }

    private func analyzeSilence() {
        guard let inputURL = store.primaryVideoURL else { return }
        analysisTask?.cancel()
        store.errorMessage = nil
        isAnalyzing = true

        let threshold = noiseThresholdDB
        let minDur = minSilenceDurationSeconds
        let padding = paddingMarginSeconds
        let signature = currentParameterSignature

        analysisTask = Task { @MainActor in
            defer {
                isAnalyzing = false
                analysisTask = nil
            }
            do {
                let result = try await VideoJumpCutEngine.analyzeSilence(
                    inputURL: inputURL,
                    noiseThresholdDB: threshold,
                    minSilenceDurationSeconds: minDur,
                    paddingMarginSeconds: padding
                )
                analysis = result
                analyzedParameterSignature = signature
            } catch is CancellationError {
                // Cancelled by view lifecycle or replacement request.
            } catch let convErr as ConversionError where convErr == .cancelled {
                // Cancelled cleanly.
            } catch {
                store.errorMessage = error.localizedDescription
            }
        }
    }

    private func runJumpCutExport() {
        guard let inputURL = store.primaryVideoURL else { return }
        let cachedAnalysis = (analyzedParameterSignature == currentParameterSignature) ? analysis : nil
        let request = VideoJumpCutRequest(
            inputURL: inputURL,
            outputDirectory: outputDirectory,
            noiseThresholdDB: noiseThresholdDB,
            minSilenceDurationSeconds: minSilenceDurationSeconds,
            paddingMarginSeconds: paddingMarginSeconds,
            existingFileHandling: .createUnique
        )
        store.runOperation(title: String(localized: "Removing silence (Jump-Cut)...")) { progress in
            try await VideoJumpCutEngine.exportJumpCut(
                request,
                precomputedAnalysis: cachedAnalysis,
                progress: progress
            )
        }
    }
}

// MARK: - 8. Vision Auto-Reframe Section

struct VideoAutoReframeSectionView: View {
    @ObservedObject var store: VideoToolboxStore
    let outputDirectory: URL
    let detailWidth: CGFloat

    @State private var aspectPreset: VideoReframeAspectPreset = .vertical9x16
    @State private var sampleFPS: Double = 1.5
    @State private var smoothingFrames: Double = 5.0
    @State private var trajectory: VideoReframeTrajectory? = nil
    @State private var analyzedParameterSignature: String? = nil
    @State private var isAnalyzing: Bool = false
    @State private var analysisTask: Task<Void, Never>? = nil

    private var currentParameterSignature: String {
        "\(aspectPreset.rawValue)|\(String(format: "%.2f", sampleFPS))|\(Int(smoothingFrames.rounded()))"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.md) {
            AppCard(title: "Vision Subject Tracking & Reframe", icon: "crop.rotate") {
                VStack(alignment: .leading, spacing: AppTheme.Spacing.sm) {
                    labeledReframePicker(title: "Target Aspect Ratio", wide: detailWidth >= 520) {
                        aspectRatioPicker
                    }

                    HStack(spacing: AppTheme.Spacing.sm) {
                        Text("Sampling Rate")
                            .font(AppTheme.Typography.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                        Slider(value: $sampleFPS, in: 0.5...3.0, step: 0.25)
                        Text(String(format: "%.2f fps", sampleFPS))
                            .font(AppTheme.Typography.monoCaption)
                            .frame(minWidth: 64, alignment: .trailing)
                    }

                    HStack(spacing: AppTheme.Spacing.sm) {
                        Text("Smoothing")
                            .font(AppTheme.Typography.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                        Slider(value: $smoothingFrames, in: 1...9, step: 1)
                        Text("\(Int(smoothingFrames.rounded())) frames")
                            .font(AppTheme.Typography.monoCaption)
                            .frame(minWidth: 64, alignment: .trailing)
                    }

                    HStack(spacing: AppTheme.Spacing.sm) {
                        Button {
                            analyzeFraming()
                        } label: {
                            Label(
                                isAnalyzing ? String(localized: "Analyzing...") : String(localized: "Analyze Framing"),
                                systemImage: "viewfinder"
                            )
                            .lineLimit(1)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .disabled(store.primaryVideoURL == nil || store.isRunning || isAnalyzing)
                        .fixedSize(horizontal: true, vertical: false)
                        .accessibilityIdentifier("videoToolbox.reframe.analyze")

                        if isAnalyzing {
                            ProgressView()
                                .controlSize(.small)
                        }

                        Spacer(minLength: 0)
                    }

                    if let trajectory {
                        AppInfoBanner(
                            style: .info,
                            message: trajectorySummaryMessage(trajectory)
                        )
                    }
                }
            }

            HStack {
                Spacer(minLength: 0)
                Button {
                    runAutoReframeExport()
                } label: {
                    Label("Auto-Reframe Video", systemImage: "crop.rotate")
                        .lineLimit(1)
                }
                .buttonStyle(.borderedProminent)
                .disabled(store.primaryVideoURL == nil || store.isRunning || isAnalyzing)
                .fixedSize(horizontal: true, vertical: false)
                .accessibilityIdentifier("videoToolbox.reframe.run")
            }
        }
        .onChange(of: store.primaryVideoURL) { _, _ in
            resetAnalysis()
        }
        .onChange(of: aspectPreset) { _, _ in
            resetAnalysis()
        }
        .onDisappear {
            analysisTask?.cancel()
            analysisTask = nil
        }
    }

    @ViewBuilder
    private var aspectRatioPicker: some View {
        if detailWidth >= 520 {
            Picker("Target Aspect Ratio", selection: $aspectPreset) {
                ForEach(VideoReframeAspectPreset.allCases) { preset in
                    Text(preset.localizedTitle).tag(preset)
                }
            }
            .labelsHidden()
            .pickerStyle(.segmented)
            .fixedSize(horizontal: true, vertical: false)
            .accessibilityIdentifier("videoToolbox.reframe.aspect")
        } else {
            Picker("Target Aspect Ratio", selection: $aspectPreset) {
                ForEach(VideoReframeAspectPreset.allCases) { preset in
                    Text(preset.localizedTitle).tag(preset)
                }
            }
            .labelsHidden()
            .pickerStyle(.menu)
            .accessibilityIdentifier("videoToolbox.reframe.aspect")
        }
    }

    private func resetAnalysis() {
        analysisTask?.cancel()
        analysisTask = nil
        isAnalyzing = false
        trajectory = nil
        analyzedParameterSignature = nil
    }

    private func trajectorySummaryMessage(_ trajectory: VideoReframeTrajectory) -> String {
        let faceCount = trajectory.keyframes.filter(\.usedFaceDetection).count
        let saliencyCount = trajectory.keyframes.count - faceCount
        return String(
            localized: "\(trajectory.keyframes.count) keyframes (\(faceCount) face, \(saliencyCount) saliency) · Target crop \(trajectory.cropWidth)×\(trajectory.cropHeight)"
        )
    }

    private func analyzeFraming() {
        guard let inputURL = store.primaryVideoURL else { return }
        analysisTask?.cancel()
        store.errorMessage = nil
        isAnalyzing = true

        let preset = aspectPreset
        let fps = sampleFPS
        let window = Int(smoothingFrames.rounded())
        let signature = currentParameterSignature

        analysisTask = Task { @MainActor in
            defer {
                isAnalyzing = false
                analysisTask = nil
            }
            do {
                let result = try await VideoAutoReframeEngine.analyzeSubjectTrajectory(
                    inputURL: inputURL,
                    aspectPreset: preset,
                    sampleFPS: fps,
                    smoothingWindow: window
                )
                trajectory = result
                analyzedParameterSignature = signature
            } catch is CancellationError {
                // Cancelled cleanly.
            } catch let convErr as ConversionError where convErr == .cancelled {
                // Cancelled cleanly.
            } catch {
                store.errorMessage = error.localizedDescription
            }
        }
    }

    private func runAutoReframeExport() {
        guard let inputURL = store.primaryVideoURL else { return }
        let cachedTrajectory = (analyzedParameterSignature == currentParameterSignature) ? trajectory : nil
        let request = VideoReframeRequest(
            inputURL: inputURL,
            outputDirectory: outputDirectory,
            aspectPreset: aspectPreset,
            sampleFPS: sampleFPS,
            smoothingWindow: Int(smoothingFrames.rounded()),
            existingFileHandling: .createUnique
        )
        store.runOperation(title: String(localized: "Auto-reframing video...")) { progress in
            try await VideoAutoReframeEngine.exportReframedVideo(
                request,
                precomputedTrajectory: cachedTrajectory,
                progress: progress
            )
        }
    }
}

// MARK: - Responsive Form Helper

@ViewBuilder
private func labeledReframePicker<Content: View>(
    title: LocalizedStringKey,
    wide: Bool,
    @ViewBuilder content: () -> Content
) -> some View {
    if wide {
        HStack(spacing: AppTheme.Spacing.sm) {
            Text(title)
                .font(AppTheme.Typography.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
            Spacer(minLength: AppTheme.Spacing.xs)
            content()
        }
    } else {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.xxs) {
            Text(title)
                .font(AppTheme.Typography.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
            content()
        }
    }
}
