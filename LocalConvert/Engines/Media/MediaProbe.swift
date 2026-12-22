import Foundation
import os.log

// MARK: - Media Probe

/// Uses ffprobe to inspect audio and video media files
struct MediaProbe: Sendable {
    
    private static let logger = Logger(subsystem: "com.localconvert.app", category: "MediaProbe")
    static let defaultProbeTimeoutSeconds: TimeInterval = 30.0
    
    /// Authoritative facade for UI layers to probe audio/video metadata via the app's configured
    /// bundled FFmpeg/FFprobe provider without instantiating providers directly in view files (AUD-016).
    static func probeBundledMedia(
        url: URL,
        fallbackToSystem: Bool = BundledBinarySecurityPolicy.allowsSystemFallback
    ) async throws -> MediaInfo {
        let provider = BundledFFmpegProvider(fallbackToSystem: fallbackToSystem)
        return try await provider.probe(url: url)
    }

    /// Probes a media file using ffprobe and extracts comprehensive container & stream information
    static func probe(
        url: URL,
        ffprobePath: String,
        timeout: TimeInterval = defaultProbeTimeoutSeconds
    ) async throws -> MediaInfo {
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw ConversionError.inputFileNotFound(url)
        }
        
        let process = Process()
        process.executableURL = URL(fileURLWithPath: ffprobePath)
        process.arguments = [
            "-v", "quiet",
            "-print_format", "json",
            "-show_format",
            "-show_streams",
            url.path
        ]
        
        let output: ProcessExecutionOutput
        do {
            output = try await AsyncProcessRunner.run(process, stdin: .nullDevice, timeout: timeout)
        } catch is CancellationError {
            throw CancellationError()
        } catch let timeoutErr as ProcessTimeoutError {
            throw ConversionError.engineExecutionFailed(
                "Media inspection timed out after \(Int(timeoutErr.timeoutSeconds)) seconds.",
                underlyingError: timeoutErr.localizedDescription
            )
        } catch {
            throw ConversionError.engineExecutionFailed(
                "Failed to execute ffprobe: \(error.localizedDescription)",
                underlyingError: error.localizedDescription
            )
        }
        let outputData = output.stdout
        let errorData = output.stderr
        
        guard output.terminationStatus == 0 else {
            let errorMsg = String(data: errorData, encoding: .utf8) ?? "Unknown ffprobe error"
            throw ConversionError.invalidInput("The media file could not be read or parsed by ffprobe: \(errorMsg)")
        }
        
        guard !outputData.isEmpty else {
            throw ConversionError.invalidInput("ffprobe returned empty output for \(url.lastPathComponent)")
        }
        
        let decoder = JSONDecoder()
        let dto: FFprobeOutputDTO
        do {
            dto = try decoder.decode(FFprobeOutputDTO.self, from: outputData)
        } catch {
            throw ConversionError.engineExecutionFailed(
                "Failed to parse ffprobe JSON metadata.",
                underlyingError: error.localizedDescription
            )
        }
        
        // Parse streams
        var streams: [MediaStreamInfo] = []
        if let rawStreams = dto.streams {
            for rawStream in rawStreams {
                let streamType: MediaStreamType
                switch rawStream.codec_type?.lowercased() {
                case "video": streamType = .video
                case "audio": streamType = .audio
                case "subtitle": streamType = .subtitle
                default: streamType = .other
                }
                
                // Parse frame rate (e.g. "30/1" or "29.97")
                var frameRate: Double? = nil
                if let rFr = rawStream.r_frame_rate, !rFr.isEmpty {
                    let parts = rFr.split(separator: "/")
                    if parts.count == 2, let num = Double(parts[0]), let den = Double(parts[1]), den > 0 {
                        frameRate = num / den
                    } else if let val = Double(rFr) {
                        frameRate = val
                    }
                }
                
                let streamDuration = rawStream.duration.flatMap { Double($0) }
                let bitRate = rawStream.bit_rate.flatMap { Int64($0) }
                let sampleRate = rawStream.sample_rate.flatMap { Int($0) }
                let isAttachedPic = (rawStream.disposition?["attached_pic"] == 1)
                let rotationDegrees = parseRotationDegrees(from: rawStream)
                
                let streamInfo = MediaStreamInfo(
                    index: rawStream.index,
                    streamType: streamType,
                    codecName: rawStream.codec_name ?? "unknown",
                    codecLongName: rawStream.codec_long_name,
                    bitRate: bitRate,
                    width: rawStream.width,
                    height: rawStream.height,
                    frameRate: frameRate,
                    sampleRate: sampleRate,
                    channels: rawStream.channels,
                    duration: streamDuration,
                    isAttachedPic: isAttachedPic,
                    rotationDegrees: rotationDegrees
                )
                streams.append(streamInfo)
            }
        }
        
        let formatDuration = dto.format?.duration.flatMap { Double($0) } ?? 0.0
        let formatName = dto.format?.format_name ?? "unknown"
        let fileSize = dto.format?.size.flatMap { Int64($0) }
            ?? (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int64)
        let bitRate = dto.format?.bit_rate.flatMap { Int64($0) }
        
        return MediaInfo(
            url: url,
            formatName: formatName,
            duration: formatDuration,
            fileSize: fileSize,
            bitRate: bitRate,
            streams: streams
        )
    }

    static func parseRotationDegrees(from rawStream: FFprobeStreamDTO) -> Int {
        let sideDataRotation = rawStream.side_data_list?.compactMap(\.rotation).first
        let tagRotation: Double? = rawStream.tags?["rotate"].flatMap { Double($0.trimmingCharacters(in: .whitespacesAndNewlines)) }
            ?? rawStream.tags?.first(where: { $0.key.lowercased() == "rotate" }).flatMap {
                Double($0.value.trimmingCharacters(in: .whitespacesAndNewlines))
            }
        return normalizedRotationDegrees(sideDataRotation ?? tagRotation)
    }

    static func normalizedRotationDegrees(_ rawRotation: Double?) -> Int {
        guard let rawRotation, rawRotation.isFinite else { return 0 }
        let snapped = Int((rawRotation / 90.0).rounded()) * 90
        return ((snapped % 360) + 360) % 360
    }
    
    /// Validates an output file created by FFmpeg to ensure it has valid media streams and non-zero duration
    static func validate(outputURL: URL, expectedFormat: FileFormat, ffprobePath: String) async throws -> MediaInfo {
        guard FileManager.default.fileExists(atPath: outputURL.path) else {
            throw ConversionError.engineExecutionFailed(
                "Conversion output file does not exist at \(outputURL.lastPathComponent).",
                underlyingError: nil
            )
        }
        
        let attributes = try FileManager.default.attributesOfItem(atPath: outputURL.path)
        let fileSize = (attributes[.size] as? Int64) ?? 0
        guard fileSize > 0 else {
            throw ConversionError.engineExecutionFailed(
                "Conversion output file is 0 bytes: \(outputURL.lastPathComponent).",
                underlyingError: nil
            )
        }
        
        let info = try await probe(url: outputURL, ffprobePath: ffprobePath)
        
        if expectedFormat.category == .video {
            guard info.hasVideo else {
                throw ConversionError.engineExecutionFailed(
                    "Generated video file \(outputURL.lastPathComponent) contains no video stream.",
                    underlyingError: "Streams found: \(info.streams.map { $0.codecName }.joined(separator: ", "))"
                )
            }
        } else if expectedFormat.category == .audio {
            guard info.hasAudio else {
                throw ConversionError.engineExecutionFailed(
                    "Generated audio file \(outputURL.lastPathComponent) contains no audio stream.",
                    underlyingError: "Streams found: \(info.streams.map { $0.codecName }.joined(separator: ", "))"
                )
            }
        } else if expectedFormat == .gif || expectedFormat == .apng {
            guard info.hasVideo else {
                throw ConversionError.engineExecutionFailed(
                    "Generated animated image \(outputURL.lastPathComponent) contains no visual frames.",
                    underlyingError: "Streams found: \(info.streams.map { $0.codecName }.joined(separator: ", "))"
                )
            }
        }
        
        return info
    }
}
