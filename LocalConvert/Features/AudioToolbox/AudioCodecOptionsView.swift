import SwiftUI

// MARK: - Audio Codec & Container Configuration View

struct AudioCodecOptionsView: View {
    @Binding var targetFormat: FileFormat
    @Binding var config: AudioToolboxConfig
    @Binding var preserveMetadata: Bool
    let sourceInfo: MediaInfo?
    let validation: AudioValidationResult
    var sourceFormat: FileFormat? = nil
    var primarySourceBytes: Int64? = nil
    var isCompressingTargetSize: Bool = false
    var onReduceToTargetBytes: ((Int64) -> Void)? = nil

    @State private var customTargetMBInput: String = "5"
    @State private var customPercentInput: String = "50"

    static let writableAudioFormats: [FileFormat] = FormatCapabilityRegistry.shared
        .writableFormats(in: .audio)
        .sorted { $0.displayName < $1.displayName }

    private static let quickTargetSizesMB: [Double] = [1.0, 2.0, 5.0, 10.0]

    private var supportedCodecs: [AudioCodecID] {
        AudioCodecRegistry.supportedCodecs(for: targetFormat)
    }

    private var activeCodec: AudioCodecID {
        let resolved = config.resolvedCodec(for: targetFormat)
        return supportedCodecs.contains(resolved) ? resolved : AudioCodecRegistry.defaultCodec(for: targetFormat)
    }

    private var spec: AudioCodecSpec {
        AudioCodecRegistry.spec(for: activeCodec)
    }

    private var estimatedEncodedBytes: Int64? {
        guard let duration = sourceInfo?.duration, duration > 0 else { return nil }
        if activeCodec == .streamCopy, let primarySourceBytes, primarySourceBytes > 0 {
            return primarySourceBytes
        }
        if let kbps = config.bitrateKbps ?? spec.defaultBitrateKbps {
            let bytesPerSecond = (Double(kbps) * 1000.0) / 8.0
            return Int64((bytesPerSecond * duration * 1.03).rounded())
        }
        if let fixedDepth = spec.fixedBitDepth ?? config.bitDepth {
            let sr = Double(config.sampleRateHz ?? Int(sourceInfo?.primaryAudioStream?.sampleRate ?? 44100))
            let ch = Double(config.channelMode.channelCount ?? sourceInfo?.primaryAudioStream?.channels ?? 2)
            let rawPCMBytes = sr * ch * Double(fixedDepth / 8) * duration
            if [AudioCodecID.flac, .alac].contains(activeCodec) {
                return Int64((rawPCMBytes * 0.60).rounded())
            }
            return Int64(rawPCMBytes.rounded())
        }
        return nil
    }

    private var parsedCustomTargetBytes: Int64? {
        let normalized = customTargetMBInput
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: ",", with: ".")
        guard let mb = Double(normalized), mb.isFinite, mb > 0 else { return nil }
        return max(16_384, Int64((mb * 1_000_000.0).rounded()))
    }

    private var parsedCustomPercentageBytes: Int64? {
        guard let sourceBytes = primarySourceBytes, sourceBytes > 0 else { return nil }
        let normalized = customPercentInput
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: ",", with: ".")
            .replacingOccurrences(of: "%", with: "")
        guard let pct = Double(normalized) else { return nil }
        return TargetSizeCompressionCoordinator.targetBytes(forPercentage: pct, originalBytes: sourceBytes)
    }

    private var compressionGuidance: FormatCompressionGuidance {
        TargetSizeCompressionCoordinator.guidance(
            for: sourceFormat,
            outputFormat: targetFormat,
            fileSizeBytes: primarySourceBytes
        )
    }

    var body: some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.md) {
            audioSizeReducerCard

            AppCard(title: "Encoding & Format Profile", icon: "waveform.path.ecg") {
                VStack(alignment: .leading, spacing: AppTheme.Spacing.md) {
                    // Output Format
                    responsiveSettingRow("Output Format") {
                        SettingsPopUpPicker(
                            selection: $targetFormat,
                            options: Self.writableAudioFormats.map {
                                SettingsPopUpOption(value: $0, title: "\($0.displayName) (.\($0.fileExtension))")
                            },
                            accessibilityLabel: String(localized: "Output Format")
                        )
                        .onChange(of: targetFormat) { _, newFormat in
                            sanitizeConfig(for: newFormat)
                        }
                    }

                    // Dynamic Codec Selection
                    responsiveSettingRow("Codec") {
                        SettingsPopUpPicker(
                            selection: Binding(
                                get: { activeCodec },
                                set: { newCodec in
                                    if newCodec == .streamCopy {
                                        config.preferStreamCopy = true
                                        config.codec = .streamCopy
                                    } else {
                                        config.preferStreamCopy = false
                                        config.codec = newCodec
                                    }
                                    sanitizeParamsForCodec(newCodec)
                                }
                            ),
                            options: supportedCodecs.map {
                                SettingsPopUpOption(value: $0, title: $0.displayName)
                            },
                            accessibilityLabel: String(localized: "Codec")
                        )
                    }

                    if let note = spec.note {
                        Text(note)
                            .font(AppTheme.Typography.rowSubtitle)
                            .foregroundStyle(.secondary)
                    }

                    if activeCodec == .streamCopy {
                        let compatible = AudioCodecRegistry.isStreamCopyCompatible(
                            sourceCodecName: sourceInfo?.primaryAudioStream?.codecName,
                            targetFormat: targetFormat
                        )
                        HStack(spacing: 6) {
                            Image(systemName: compatible ? "checkmark.seal.fill" : "exclamationmark.triangle.fill")
                                .foregroundStyle(compatible ? .green : .orange)
                            Text(compatible
                                 ? "Source codec (\(sourceInfo?.primaryAudioStream?.codecName ?? "unknown")) can be stream-copied cleanly without re-encoding."
                                 : "Stream copy requires compatible container codec (\(sourceInfo?.primaryAudioStream?.codecName ?? "none") → .\(targetFormat.fileExtension)) and no active DSP filters.")
                                .font(AppTheme.Typography.rowSubtitle)
                                .foregroundStyle(.secondary)
                        }
                    } else {
                        AppDivider()

                        // Rate Control: CBR / VBR
                        if spec.supportsCBR || spec.supportsVBR {
                            if spec.supportsCBR && spec.supportsVBR {
                                responsiveSettingRow("Bitrate Mode") {
                                    Picker("", selection: $config.bitrateMode) {
                                        ForEach(AudioBitrateMode.allCases) { mode in
                                            Text(LocalizedStringKey(mode.rawValue)).tag(mode)
                                        }
                                    }
                                    .labelsHidden()
                                    .pickerStyle(.segmented)
                                    .frame(width: AppTheme.Layout.settingsPickerWidth)
                                }
                            }

                            if config.bitrateMode == .vbr && spec.supportsVBR {
                                if let range = spec.vbrQualityRange {
                                    HStack {
                                        Text(spec.vbrLabel ?? "VBR Quality")
                                            .font(AppTheme.Typography.rowTitle)
                                            .frame(width: 130, alignment: .leading)
                                        let currentQ = config.vbrQuality ?? ((range.lowerBound + range.upperBound) / 2)
                                        Slider(
                                            value: Binding(
                                                get: { Double(currentQ) },
                                                set: { config.vbrQuality = Int($0.rounded()) }
                                            ),
                                            in: Double(range.lowerBound)...Double(range.upperBound),
                                            step: 1
                                        )
                                        Text("\(currentQ)")
                                            .font(AppTheme.Typography.monoCaption)
                                            .frame(width: 36, alignment: .trailing)
                                    }
                                    .frame(minHeight: AppTheme.Layout.cardRowMinHeight)
                                } else if !spec.bitrateOptionsKbps.isEmpty {
                                    bitratePickerRow
                                }
                            } else if spec.supportsCBR && !spec.bitrateOptionsKbps.isEmpty {
                                bitratePickerRow
                            }
                        }

                        // Lossless Compression Level
                        if spec.supportsCompressionLevel, let range = spec.compressionLevelRange {
                            HStack {
                                Text("Compression Level")
                                    .font(AppTheme.Typography.rowTitle)
                                    .frame(width: 130, alignment: .leading)
                                let current = config.compressionLevel ?? 5
                                Slider(
                                    value: Binding(
                                        get: { Double(current) },
                                        set: { config.compressionLevel = Int($0.rounded()) }
                                    ),
                                    in: Double(range.lowerBound)...Double(range.upperBound),
                                    step: 1
                                )
                                Text("\(current)")
                                    .font(AppTheme.Typography.monoCaption)
                                    .frame(width: 36, alignment: .trailing)
                            }
                            .frame(minHeight: AppTheme.Layout.cardRowMinHeight)
                        }

                        // Sample Rate
                        if !spec.supportedSampleRates.isEmpty {
                            let sampleRateOptions: [SettingsPopUpOption<Int?>] = [
                                SettingsPopUpOption(value: nil, title: String(localized: "Original (Auto)"))
                            ] + spec.supportedSampleRates.map { rate in
                                let label = (rate % 1000 == 0) ? "\(rate / 1000) kHz" : String(format: "%.1f kHz", Double(rate) / 1000.0)
                                return SettingsPopUpOption(value: rate, title: label)
                            }
                            responsiveSettingRow("Sample Rate") {
                                SettingsPopUpPicker(
                                    selection: $config.sampleRateHz,
                                    options: sampleRateOptions,
                                    accessibilityLabel: String(localized: "Sample Rate")
                                )
                            }
                        }

                        // Bit Depth
                        if let fixed = spec.fixedBitDepth {
                            SettingsLabeledRow("Bit Depth") {
                                Text("\(fixed)-bit (\(activeCodec.shortLabel))")
                                    .font(AppTheme.Typography.rowTitle)
                                    .foregroundStyle(.secondary)
                            }
                        } else if !spec.supportedBitDepths.isEmpty {
                            let bitDepthOptions: [SettingsPopUpOption<Int?>] = [
                                SettingsPopUpOption(value: nil, title: String(localized: "Auto"))
                            ] + spec.supportedBitDepths.map { bd in
                                SettingsPopUpOption(value: bd, title: "\(bd)-bit")
                            }
                            responsiveSettingRow("Bit Depth") {
                                SettingsPopUpPicker(
                                    selection: $config.bitDepth,
                                    options: bitDepthOptions,
                                    accessibilityLabel: String(localized: "Bit Depth")
                                )
                            }
                        }

                        // Channels
                        if !spec.supportedChannelCounts.isEmpty {
                            let channelOptions: [SettingsPopUpOption<AudioChannelMode>] = {
                                var list = [SettingsPopUpOption(value: AudioChannelMode.original, title: String(localized: "Original"))]
                                if spec.supportedChannelCounts.contains(1) {
                                    list.append(SettingsPopUpOption(value: .mono, title: String(localized: "Mono (1 ch)")))
                                }
                                if spec.supportedChannelCounts.contains(2) {
                                    list.append(SettingsPopUpOption(value: .stereo, title: String(localized: "Stereo (2 ch)")))
                                }
                                if spec.supportedChannelCounts.contains(3) {
                                    list.append(SettingsPopUpOption(value: .surround21, title: String(localized: "Surround 2.1 (3 ch)")))
                                }
                                if spec.supportedChannelCounts.contains(6) {
                                    list.append(SettingsPopUpOption(value: .surround51, title: String(localized: "Surround 5.1 (6 ch)")))
                                }
                                if spec.supportedChannelCounts.contains(8) {
                                    list.append(SettingsPopUpOption(value: .surround71, title: String(localized: "Surround 7.1 (8 ch)")))
                                }
                                return list
                            }()
                            responsiveSettingRow("Channels") {
                                SettingsPopUpPicker(
                                    selection: $config.channelMode,
                                    options: channelOptions,
                                    accessibilityLabel: String(localized: "Channels")
                                )
                            }
                        }

                        // Resampler & Dithering Precision
                        responsiveSettingRow("Resampler") {
                            SettingsPopUpPicker(
                                selection: $config.resamplerEngine,
                                options: AudioResamplerEngine.allCases.map {
                                    SettingsPopUpOption(value: $0, title: String(localized: String.LocalizationValue($0.rawValue)))
                                },
                                accessibilityLabel: String(localized: "Resampler")
                            )
                        }

                        if config.bitDepth == 16 || activeCodec == .pcmS16LE || activeCodec == .pcmS16BE || activeCodec == .flac {
                            responsiveSettingRow("Dithering (16-bit)") {
                                SettingsPopUpPicker(
                                    selection: $config.ditherMethod,
                                    options: AudioDitherMethod.allCases.map {
                                        SettingsPopUpOption(value: $0, title: String(localized: String.LocalizationValue($0.rawValue)))
                                    },
                                    accessibilityLabel: String(localized: "Dithering (16-bit)")
                                )
                            }
                        }
                    }

                    SettingsToggleRow("Preserve Source Metadata Tags", isOn: $preserveMetadata)
                }
            }

            // Validation Messages
            if !validation.errors.isEmpty || !validation.warnings.isEmpty {
                VStack(alignment: .leading, spacing: AppTheme.Spacing.sm) {
                    ForEach(validation.errors, id: \.self) { err in
                        AppInfoBanner(style: .error, message: err)
                    }
                    ForEach(validation.warnings, id: \.self) { warn in
                        AppInfoBanner(style: .warning, message: warn)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var audioSizeReducerCard: some View {
        AppCard(
            title: String(localized: "Audio File Size Reducer"),
            icon: "arrow.down.right.and.arrow.up.left"
        ) {
            VStack(alignment: .leading, spacing: AppTheme.Spacing.sm) {
                HStack(spacing: AppTheme.Spacing.sm) {
                    Text("Shrink audio cleanly for messaging, voice notes, or podcasts without altering originals.")
                        .font(AppTheme.Typography.rowSubtitle)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                    if let sourceBytes = primarySourceBytes, sourceBytes > 0 {
                        let sourceStr = ByteCountFormatter.string(fromByteCount: sourceBytes, countStyle: .file)
                        if let est = estimatedEncodedBytes, est > 0 {
                            let estStr = ByteCountFormatter.string(fromByteCount: est, countStyle: .file)
                            Text("\(sourceStr) → ~\(estStr)")
                                .font(AppTheme.Typography.badgeLabel)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 3)
                                .background(
                                    (est < sourceBytes ? AppTheme.Colors.success : AppTheme.Colors.accent).opacity(0.14),
                                    in: Capsule()
                                )
                                .foregroundStyle(est < sourceBytes ? AppTheme.Colors.success : AppTheme.Colors.accent)
                                .lineLimit(1)
                        } else {
                            Text(sourceStr)
                                .font(AppTheme.Typography.monoCaption)
                                .foregroundStyle(.secondary)
                        }
                    }
                }

                formatGuidanceStrip

                VStack(alignment: .leading, spacing: 6) {
                    Text("Quick Size Presets")
                        .font(AppTheme.Typography.badgeLabel)
                        .foregroundStyle(.secondary)

                    LazyVGrid(
                        columns: [GridItem(.adaptive(minimum: 155, maximum: 260), spacing: AppTheme.Spacing.sm)],
                        alignment: .leading,
                        spacing: AppTheme.Spacing.xs
                    ) {
                        ForEach(AudioSizeReductionPreset.allCases) { preset in
                            let isSelected = preset.matches(config: config, targetFormat: targetFormat)
                            Button {
                                var updatedConfig = config
                                var updatedFormat = targetFormat
                                preset.apply(to: &updatedConfig, targetFormat: &updatedFormat)
                                targetFormat = updatedFormat
                                config = updatedConfig
                            } label: {
                                VStack(alignment: .leading, spacing: 2) {
                                    HStack(spacing: 5) {
                                        Image(systemName: preset.iconName)
                                            .font(AppTheme.Typography.rowSubtitle.weight(.semibold))
                                        Text(preset.localizedTitle)
                                            .font(AppTheme.Typography.rowSubtitle.weight(.semibold))
                                            .lineLimit(1)
                                    }
                                    Text(preset.shortSummary)
                                        .font(AppTheme.Typography.rowSubtitle)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(2)
                                        .fixedSize(horizontal: false, vertical: true)
                                    if let duration = sourceInfo?.duration, duration > 0 {
                                        let estBytes = preset.estimatedOutputBytes(durationSeconds: duration)
                                        let estLabel = ByteCountFormatter.string(fromByteCount: estBytes, countStyle: .file)
                                        Text("Est. ~\(estLabel)")
                                            .font(AppTheme.Typography.monoCaption)
                                            .foregroundStyle(isSelected ? AppTheme.Colors.accent : .secondary)
                                    }
                                }
                                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 7)
                                .background(
                                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                                        .fill(isSelected ? AppTheme.Colors.accentTint : AppTheme.Colors.subtleSurface)
                                )
                                .overlay(
                                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                                        .strokeBorder(isSelected ? AppTheme.Colors.accent : AppTheme.Colors.divider, lineWidth: isSelected ? 1.5 : 1)
                                )
                            }
                            .buttonStyle(.plain)
                            .accessibilityIdentifier("audio.sizeReducer.preset.\(preset.rawValue)")
                        }
                    }
                }

                if let onReduceToTargetBytes {
                    AppDivider()

                    if let sourceBytes = primarySourceBytes, sourceBytes > 0 {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("Reduce by Percentage (%)")
                                .font(AppTheme.Typography.badgeLabel)
                                .foregroundStyle(.secondary)

                            ViewThatFits(in: .horizontal) {
                                HStack(spacing: AppTheme.Spacing.xs) {
                                    quickPercentageButtons(sourceBytes: sourceBytes, action: onReduceToTargetBytes)
                                    Spacer(minLength: 4)
                                    customPercentageControls(action: onReduceToTargetBytes)
                                }

                                VStack(alignment: .leading, spacing: 6) {
                                    HStack(spacing: AppTheme.Spacing.xs) {
                                        quickPercentageButtons(sourceBytes: sourceBytes, action: onReduceToTargetBytes)
                                    }
                                    HStack(spacing: AppTheme.Spacing.xs) {
                                        customPercentageControls(action: onReduceToTargetBytes)
                                    }
                                }
                            }
                        }

                        AppDivider()
                    }

                    VStack(alignment: .leading, spacing: 6) {
                        Text("Reduce Now to Target File Size")
                            .font(AppTheme.Typography.badgeLabel)
                            .foregroundStyle(.secondary)

                        ViewThatFits(in: .horizontal) {
                            HStack(spacing: AppTheme.Spacing.xs) {
                                quickTargetSizeButtons
                                Spacer(minLength: 4)
                                customTargetSizeControls
                            }

                            VStack(alignment: .leading, spacing: 6) {
                                HStack(spacing: AppTheme.Spacing.xs) {
                                    quickTargetSizeButtons
                                }
                                HStack(spacing: AppTheme.Spacing.xs) {
                                    customTargetSizeControls
                                }
                            }
                        }
                    }
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("audio.sizeReducer.card")
    }

    @ViewBuilder
    private var formatGuidanceStrip: some View {
        let g = compressionGuidance
        let tint: Color = (g.kind == .alreadyCompressed) ? AppTheme.Colors.warning : AppTheme.Colors.success
        HStack(alignment: .top, spacing: AppTheme.Spacing.xs) {
            Image(systemName: g.kind == .alreadyCompressed ? "info.circle.fill" : "sparkles")
                .font(AppTheme.Typography.rowSubtitle)
                .foregroundStyle(tint)
                .padding(.top, 1)
            VStack(alignment: .leading, spacing: 2) {
                Text(g.headline)
                    .font(AppTheme.Typography.rowSubtitle.weight(.semibold))
                    .foregroundStyle(.primary)
                Text(g.shareTip.map { "\(g.detail) \($0)" } ?? g.detail)
                    .font(AppTheme.Typography.rowSubtitle)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 6)
        .background(tint.opacity(0.08), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("audio.sizeReducer.guidanceStrip")
    }

    @ViewBuilder
    private func quickPercentageButtons(sourceBytes: Int64, action: @escaping (Int64) -> Void) -> some View {
        ForEach(TargetSizePercentagePreset.allCases) { pct in
            if let computedBytes = TargetSizeCompressionCoordinator.targetBytes(
                forPercentage: Double(pct.rawValue),
                originalBytes: sourceBytes
            ) {
                let targetStr = ByteCountFormatter.string(fromByteCount: computedBytes, countStyle: .file)
                Button {
                    customPercentInput = "\(pct.rawValue)"
                    action(computedBytes)
                } label: {
                    Text(pct.localizedTitle)
                        .font(AppTheme.Typography.badgeLabel)
                        .lineLimit(1)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .fixedSize(horizontal: true, vertical: false)
                .disabled(isCompressingTargetSize)
                .help(String(localized: "Target ~\(targetStr) (\(pct.localizedTitle))"))
                .accessibilityIdentifier("audio.sizeReducer.percent.\(pct.rawValue)")
            }
        }
    }

    @ViewBuilder
    private func customPercentageControls(action: @escaping (Int64) -> Void) -> some View {
        TextField("50", text: $customPercentInput)
            .textFieldStyle(.roundedBorder)
            .frame(width: 48)
            .multilineTextAlignment(.trailing)
            .controlSize(.small)
            .accessibilityIdentifier("audio.sizeReducer.customPercentField")

        Text("%")
            .font(AppTheme.Typography.rowSubtitle)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: true, vertical: false)

        if let previewBytes = parsedCustomPercentageBytes {
            let sizeStr = ByteCountFormatter.string(fromByteCount: previewBytes, countStyle: .file)
            if let duration = sourceInfo?.duration, duration > 0 {
                let budget = TargetSizeCompressionCoordinator.computeAudioBitrateBudget(
                    targetBytes: previewBytes,
                    durationSeconds: duration,
                    outputFormat: targetFormat
                )
                Text("(~\(sizeStr) · ~\(budget.bitrateKbps) kbps)")
                    .font(AppTheme.Typography.monoCaption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: true, vertical: false)
            } else {
                Text("(~\(sizeStr))")
                    .font(AppTheme.Typography.monoCaption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: true, vertical: false)
            }
        } else if !customPercentInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            Text("5–95%")
                .font(AppTheme.Typography.rowSubtitle)
                .foregroundStyle(AppTheme.Colors.warning)
                .fixedSize(horizontal: true, vertical: false)
                .accessibilityIdentifier("audio.sizeReducer.percentValidationHint")
        }

        Button {
            if let targetBytes = parsedCustomPercentageBytes {
                action(targetBytes)
            }
        } label: {
            Label("Reduce %", systemImage: "arrow.down.forward.and.arrow.up.backward")
                .font(AppTheme.Typography.rowSubtitle.weight(.semibold))
                .lineLimit(1)
        }
        .buttonStyle(.borderedProminent)
        .controlSize(.small)
        .fixedSize(horizontal: true, vertical: false)
        .disabled(isCompressingTargetSize || parsedCustomPercentageBytes == nil)
        .accessibilityIdentifier("audio.sizeReducer.reducePercentButton")
    }

    @ViewBuilder
    private var quickTargetSizeButtons: some View {
        ForEach(Self.quickTargetSizesMB, id: \.self) { mb in
            let bytes = Int64((mb * 1_000_000.0).rounded())
            Button {
                customTargetMBInput = mb.truncatingRemainder(dividingBy: 1) == 0 ? "\(Int(mb))" : "\(mb)"
                onReduceToTargetBytes?(bytes)
            } label: {
                Text("\(Int(mb)) MB")
                    .font(AppTheme.Typography.badgeLabel)
                    .lineLimit(1)
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .fixedSize(horizontal: true, vertical: false)
            .disabled(isCompressingTargetSize)
            .accessibilityIdentifier("audio.sizeReducer.targetMB.\(Int(mb))")
        }
    }

    @ViewBuilder
    private var customTargetSizeControls: some View {
        TextField("MB", text: $customTargetMBInput)
            .textFieldStyle(.roundedBorder)
            .frame(width: 56)
            .multilineTextAlignment(.trailing)
            .controlSize(.small)
            .accessibilityIdentifier("audio.sizeReducer.customMBField")

        Text("MB")
            .font(AppTheme.Typography.rowSubtitle)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: true, vertical: false)

        if parsedCustomTargetBytes == nil,
           !customTargetMBInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            Text("> 0 MB")
                .font(AppTheme.Typography.rowSubtitle)
                .foregroundStyle(AppTheme.Colors.warning)
                .fixedSize(horizontal: true, vertical: false)
        }

        Button {
            if let targetBytes = parsedCustomTargetBytes {
                onReduceToTargetBytes?(targetBytes)
            }
        } label: {
            Label("Reduce", systemImage: "arrow.down.circle.fill")
                .font(AppTheme.Typography.rowSubtitle.weight(.semibold))
                .lineLimit(1)
        }
        .buttonStyle(.borderedProminent)
        .controlSize(.small)
        .fixedSize(horizontal: true, vertical: false)
        .disabled(isCompressingTargetSize || parsedCustomTargetBytes == nil)
        .accessibilityIdentifier("audio.sizeReducer.reduceButton")
    }

    @ViewBuilder
    private func responsiveSettingRow<Control: View>(
        _ title: LocalizedStringKey,
        @ViewBuilder control: @escaping () -> Control
    ) -> some View {
        ViewThatFits(in: .horizontal) {
            SettingsLabeledRow(title) {
                control()
            }

            VStack(alignment: .leading, spacing: AppTheme.Spacing.xs) {
                Text(title)
                    .font(AppTheme.Typography.rowTitle)
                    .foregroundStyle(.primary)
                control()
            }
        }
    }

    @ViewBuilder
    private var bitratePickerRow: some View {
        let bitrateOptions: [SettingsPopUpOption<Int?>] = [
            SettingsPopUpOption(value: nil, title: String(localized: "Auto (\(spec.defaultBitrateKbps ?? 192) kbps)"))
        ] + spec.bitrateOptionsKbps.map { kbps in
            SettingsPopUpOption(value: kbps, title: "\(kbps) kbps")
        }
        responsiveSettingRow("Bitrate") {
            SettingsPopUpPicker(
                selection: $config.bitrateKbps,
                options: bitrateOptions,
                accessibilityLabel: String(localized: "Bitrate")
            )
        }
    }

    private func sanitizeConfig(for format: FileFormat) {
        let supported = AudioCodecRegistry.supportedCodecs(for: format)
        if config.preferStreamCopy {
            config.codec = .streamCopy
        } else if let current = config.codec, !supported.contains(current) {
            config.codec = AudioCodecRegistry.defaultCodec(for: format)
        } else if config.codec == nil {
            config.codec = AudioCodecRegistry.defaultCodec(for: format)
        }
        sanitizeParamsForCodec(config.resolvedCodec(for: format))
    }

    private func sanitizeParamsForCodec(_ codec: AudioCodecID) {
        let s = AudioCodecRegistry.spec(for: codec)
        if !s.supportsVBR && config.bitrateMode == .vbr {
            config.bitrateMode = .cbr
        }
        if !s.supportsCBR && s.supportsVBR {
            config.bitrateMode = .vbr
        }
        if let sr = config.sampleRateHz, !s.supportedSampleRates.isEmpty, !s.supportedSampleRates.contains(sr) {
            config.sampleRateHz = nil
        }
        if let bd = config.bitDepth, !s.supportedBitDepths.isEmpty, !s.supportedBitDepths.contains(bd) {
            config.bitDepth = nil
        } else if s.supportedBitDepths.isEmpty {
            config.bitDepth = nil
        }
        if let ch = config.channelMode.channelCount, !s.supportedChannelCounts.isEmpty, !s.supportedChannelCounts.contains(ch) {
            config.channelMode = .original
        }
        if let br = config.bitrateKbps, !s.bitrateOptionsKbps.contains(br) {
            config.bitrateKbps = nil
        }
    }
}
