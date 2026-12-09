import Foundation
import CoreGraphics
import PDFKit

// MARK: - Pre-Conversion Live Preview & Size Estimation Service

enum PreConversionPreviewService: Sendable {

    struct LivePreviewComparisonResult: Sendable {
        let beforeImage: CGImage
        let afterImage: CGImage
        let originalTotalBytes: Int64
        let estimatedOutputBytes: Int64
        let savingsPercent: Double
        let pageCount: Int?
        let sampledPageIndex: Int?
        let sampledTimestampSeconds: Double?
        let detailBadge: String
    }

    // MARK: - PDF Compression Preview

    static func generatePDFCompressionPreview(
        inputURL: URL,
        options: PDFCompressionOptions,
        pageIndex: Int = 0,
        password: String? = nil,
        maxPreviewDimension: Int = 1200
    ) async throws -> LivePreviewComparisonResult {
        try Task.checkCancellation()

        guard FileManager.default.fileExists(atPath: inputURL.path) else {
            throw ConversionError.inputFileNotFound(inputURL)
        }

        let originalTotalBytes = fileSize(of: inputURL)

        let scratchDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("LocalConvert-PDFPrev-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: scratchDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: scratchDir) }

        let singleIn = scratchDir.appendingPathComponent("singleIn.pdf")
        let singleOut = scratchDir.appendingPathComponent("singleOut.pdf")

        let prep = try prepareSinglePagePDF(
            inputURL: inputURL,
            pageIndex: pageIndex,
            password: password,
            destinationURL: singleIn
        )

        try Task.checkCancellation()

        let originalPageBytes = max(1, fileSize(of: singleIn))

        var singleOpts = options
        singleOpts.password = nil

        _ = try await PDFCompressionService.compress(
            inputURL: singleIn,
            outputURL: singleOut,
            options: singleOpts,
            progress: { _ in }
        )

        try Task.checkCancellation()

        let compressedPageBytes = fileSize(of: singleOut)

        let beforeImage = try renderPDFPageToCGImage(url: singleIn, pageIndex: 0, maxDimension: maxPreviewDimension)
        try Task.checkCancellation()
        let afterImage = try renderPDFPageToCGImage(url: singleOut, pageIndex: 0, maxDimension: maxPreviewDimension)

        let estimatedOutputBytes: Int64
        if prep.pageCount == 1 {
            estimatedOutputBytes = compressedPageBytes
        } else {
            let ratio = min(1.25, max(0.05, Double(compressedPageBytes) / Double(originalPageBytes)))
            estimatedOutputBytes = max(512, Int64(Double(originalTotalBytes) * ratio))
        }

        let savingsPercent: Double
        if originalTotalBytes > 0 {
            savingsPercent = ((Double(originalTotalBytes) - Double(estimatedOutputBytes)) / Double(originalTotalBytes)) * 100.0
        } else {
            savingsPercent = 0.0
        }

        let detailBadge = buildPDFDetailBadge(
            options: options,
            pageCount: prep.pageCount,
            clampedIndex: prep.clampedPageIndex
        )

        return LivePreviewComparisonResult(
            beforeImage: beforeImage,
            afterImage: afterImage,
            originalTotalBytes: originalTotalBytes,
            estimatedOutputBytes: estimatedOutputBytes,
            savingsPercent: savingsPercent,
            pageCount: prep.pageCount,
            sampledPageIndex: prep.clampedPageIndex,
            sampledTimestampSeconds: nil,
            detailBadge: detailBadge
        )
    }

    // MARK: - Video Compression Preview

    static func generateVideoCompressionPreview(
        inputURL: URL,
        codec: VideoCompressCodec,
        rateMode: VideoCompressRateMode,
        targetSizeMB: Double,
        qualityPercent: Int,
        resolution: VideoResolutionPreset,
        audioBitrateKbps: Int,
        timestampSeconds: Double = 0.0,
        snippetDurationSeconds: Double = 1.5,
        maxPreviewWidth: Int = 960
    ) async throws -> LivePreviewComparisonResult {
        try Task.checkCancellation()

        guard FileManager.default.fileExists(atPath: inputURL.path) else {
            throw ConversionError.inputFileNotFound(inputURL)
        }

        let tools = try await VideoToolboxEngine.resolveTools()
        let info = try await MediaProbe.probe(url: inputURL, ffprobePath: tools.ffprobe)

        guard info.hasRealVideo, info.duration > 0, let vStream = info.primaryVideoStream else {
            throw ConversionError.invalidInput("'\(inputURL.lastPathComponent)' does not contain a valid video stream.")
        }

        let originalTotalBytes = info.fileSize ?? fileSize(of: inputURL)

        let scratchDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("LocalConvert-VidPrev-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: scratchDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: scratchDir) }

        let start = min(max(0.0, timestampSeconds), max(0.0, info.duration - 0.5))
        let snippetDuration = min(max(0.5, snippetDurationSeconds), max(0.5, info.duration - start))
        let frameTime = start + min(0.25, snippetDuration * 0.25)

        guard let beforeImage = try await VideoPreviewService.extractFrame(
            url: inputURL,
            atSeconds: frameTime,
            maxWidth: maxPreviewWidth,
            ffmpegPath: tools.ffmpeg
        ) else {
            throw ConversionError.engineExecutionFailed("Unable to extract original video preview frame.", underlyingError: nil)
        }

        try Task.checkCancellation()

        let encoders = await VideoToolboxEngine.availableVideoEncoders(ffmpegPath: tools.ffmpeg)
        let selectedEncoder: String
        if let match = codec.requiredFFmpegEncoderNames.first(where: { encoders.contains($0) }) {
            selectedEncoder = match
        } else if encoders.contains("h264_videotoolbox") {
            selectedEncoder = "h264_videotoolbox"
        } else if encoders.contains("libx264") {
            selectedEncoder = "libx264"
        } else {
            throw ConversionError.engineNotAvailable("No supported hardware or software video encoder is available.")
        }

        let snippetOut = scratchDir.appendingPathComponent("snippetOut.mp4")

        let primaryArgs = buildVideoSnippetArguments(
            inputURL: inputURL,
            outputURL: snippetOut,
            encoder: selectedEncoder,
            videoStream: vStream,
            info: info,
            rateMode: rateMode,
            targetSizeMB: targetSizeMB,
            qualityPercent: qualityPercent,
            resolution: resolution,
            audioBitrateKbps: audioBitrateKbps,
            startSeconds: start,
            snippetDurationSeconds: snippetDuration
        )

        do {
            try await VideoToolboxEngine.runFFmpeg(
                ffmpegPath: tools.ffmpeg,
                arguments: primaryArgs,
                operationName: "Video preview snippet",
                timeout: 60.0
            )
        } catch is CancellationError {
            throw ConversionError.cancelled
        } catch let convErr as ConversionError where convErr == .cancelled {
            throw convErr
        } catch {
            if selectedEncoder.contains("videotoolbox"), encoders.contains("libx264") {
                try? FileManager.default.removeItem(at: snippetOut)
                let fallbackArgs = buildVideoSnippetArguments(
                    inputURL: inputURL,
                    outputURL: snippetOut,
                    encoder: "libx264",
                    videoStream: vStream,
                    info: info,
                    rateMode: rateMode,
                    targetSizeMB: targetSizeMB,
                    qualityPercent: qualityPercent,
                    resolution: resolution,
                    audioBitrateKbps: audioBitrateKbps,
                    startSeconds: start,
                    snippetDurationSeconds: snippetDuration
                )
                try await VideoToolboxEngine.runFFmpeg(
                    ffmpegPath: tools.ffmpeg,
                    arguments: fallbackArgs,
                    operationName: "Video preview snippet (x264 fallback)",
                    timeout: 60.0
                )
            } else {
                throw error
            }
        }

        try Task.checkCancellation()

        let afterFrameTime = min(0.25, snippetDuration * 0.25)
        guard let afterImage = try await VideoPreviewService.extractFrame(
            url: snippetOut,
            atSeconds: afterFrameTime,
            maxWidth: maxPreviewWidth,
            ffmpegPath: tools.ffmpeg
        ) else {
            throw ConversionError.engineExecutionFailed("Unable to extract compressed video preview frame.", underlyingError: nil)
        }

        let snippetBytes = fileSize(of: snippetOut)
        let extrapolatedBytes = Int64(max(1024.0, Double(snippetBytes) * (info.duration / max(0.25, snippetDuration))))

        let estimatedOutputBytes: Int64
        switch rateMode {
        case .targetSizeMB:
            let targetBytes = Int64(max(1024.0, targetSizeMB * 1_048_576.0))
            if extrapolatedBytes < targetBytes {
                estimatedOutputBytes = max(1024, Int64((Double(targetBytes) * 0.4 + Double(extrapolatedBytes) * 0.6).rounded()))
            } else {
                estimatedOutputBytes = targetBytes
            }
        case .quality:
            estimatedOutputBytes = extrapolatedBytes
        }

        let savingsPercent: Double
        if originalTotalBytes > 0 {
            savingsPercent = ((Double(originalTotalBytes) - Double(estimatedOutputBytes)) / Double(originalTotalBytes)) * 100.0
        } else {
            savingsPercent = 0.0
        }

        let detailBadge = "\(resolution.localizedTitle) · \(formatTimestamp(start))"

        return LivePreviewComparisonResult(
            beforeImage: beforeImage,
            afterImage: afterImage,
            originalTotalBytes: originalTotalBytes,
            estimatedOutputBytes: estimatedOutputBytes,
            savingsPercent: savingsPercent,
            pageCount: nil,
            sampledPageIndex: nil,
            sampledTimestampSeconds: start,
            detailBadge: detailBadge
        )
    }

    // MARK: - Private PDF Helpers

    private struct PDFPreparationResult: Sendable {
        let pageCount: Int
        let clampedPageIndex: Int
    }

    private static func prepareSinglePagePDF(
        inputURL: URL,
        pageIndex: Int,
        password: String?,
        destinationURL: URL
    ) throws -> PDFPreparationResult {
        try autoreleasepool {
            let doc = try PDFPageManagementService.openAndUnlock(url: inputURL, password: password)
            let totalPages = doc.pageCount
            let clampedIndex = min(max(0, pageIndex), max(0, totalPages - 1))

            guard let page = doc.page(at: clampedIndex) else {
                throw ConversionError.invalidInput("Unable to read PDF page \(clampedIndex + 1).")
            }

            let singleDoc = PDFDocument()
            if let copied = page.copy() as? PDFPage {
                singleDoc.insert(copied, at: 0)
                if singleDoc.write(to: destinationURL),
                   let verify = PDFDocument(url: destinationURL),
                   verify.pageCount == 1 {
                    return PDFPreparationResult(pageCount: totalPages, clampedPageIndex: clampedIndex)
                }
            }

            try? FileManager.default.removeItem(at: destinationURL)

            let uSize = PDFCoordinateGeometry.uprightSize(for: page)
            var mediaBox = CGRect(origin: .zero, size: uSize)
            let pageInfo: [CFString: Any] = [
                kCGPDFContextMediaBox: Data(bytes: &mediaBox, count: MemoryLayout<CGRect>.size) as CFData
            ]
            guard let ctx = CGContext(destinationURL as CFURL, mediaBox: &mediaBox, nil) else {
                throw ConversionError.engineExecutionFailed("Failed to allocate single-page PDF preview context.", underlyingError: nil)
            }
            ctx.beginPDFPage(pageInfo as CFDictionary)
            ctx.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1))
            ctx.fill(mediaBox)
            page.draw(with: .cropBox, to: ctx)
            ctx.endPDFPage()
            ctx.closePDF()

            guard let verify = PDFDocument(url: destinationURL), verify.pageCount == 1 else {
                throw ConversionError.engineExecutionFailed("Failed to extract PDF preview page.", underlyingError: nil)
            }
            return PDFPreparationResult(pageCount: totalPages, clampedPageIndex: clampedIndex)
        }
    }

    private static func renderPDFPageToCGImage(url: URL, pageIndex: Int, maxDimension: Int) throws -> CGImage {
        try autoreleasepool {
            guard let doc = PDFDocument(url: url),
                  doc.pageCount > 0,
                  let page = doc.page(at: min(max(0, pageIndex), doc.pageCount - 1)) else {
                throw ConversionError.engineExecutionFailed("Unable to load rendered PDF page for preview.", underlyingError: nil)
            }

            let uSize = PDFCoordinateGeometry.uprightSize(for: page)
            let maxSide = max(1.0, max(uSize.width, uSize.height))
            let scale = min(2.0, CGFloat(max(120, maxDimension)) / maxSide)
            let pixelW = max(1, Int((uSize.width * scale).rounded()))
            let pixelH = max(1, Int((uSize.height * scale).rounded()))

            let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
            guard let ctx = CGContext(
                data: nil,
                width: pixelW,
                height: pixelH,
                bitsPerComponent: 8,
                bytesPerRow: 0,
                space: colorSpace,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else {
                throw ConversionError.engineExecutionFailed("Failed to allocate bitmap context for PDF preview.", underlyingError: nil)
            }

            ctx.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1))
            ctx.fill(CGRect(x: 0, y: 0, width: pixelW, height: pixelH))
            ctx.saveGState()
            ctx.scaleBy(x: CGFloat(pixelW) / max(1.0, uSize.width), y: CGFloat(pixelH) / max(1.0, uSize.height))
            page.draw(with: .cropBox, to: ctx)
            ctx.restoreGState()

            guard let cgImage = ctx.makeImage() else {
                throw ConversionError.engineExecutionFailed("Failed to render PDF page image for preview.", underlyingError: nil)
            }
            return cgImage
        }
    }

    private static func buildPDFDetailBadge(
        options: PDFCompressionOptions,
        pageCount: Int,
        clampedIndex: Int
    ) -> String {
        let modePart: String
        if options.profile == .maximumQuality || options.imageCodec == .losslessFlate || options.strategy == .losslessCleanup {
            modePart = String(localized: "Lossless")
        } else if options.strategy == .structurePreserving || options.profile == .webOptimized {
            modePart = String(localized: "Structure")
        } else {
            modePart = "\(Int(options.targetDPI)) DPI · \(Int(options.imageQuality * 100))%"
        }
        if pageCount > 1 {
            return String(localized: "Page \(clampedIndex + 1)/\(pageCount)") + " · " + modePart
        }
        return modePart
    }

    // MARK: - Private Video Helpers

    private static func buildVideoSnippetArguments(
        inputURL: URL,
        outputURL: URL,
        encoder: String,
        videoStream: MediaStreamInfo,
        info: MediaInfo,
        rateMode: VideoCompressRateMode,
        targetSizeMB: Double,
        qualityPercent: Int,
        resolution: VideoResolutionPreset,
        audioBitrateKbps: Int,
        startSeconds: Double,
        snippetDurationSeconds: Double
    ) -> [String] {
        let posix = Locale(identifier: "en_US_POSIX")
        let startArg = String(format: "%.3f", locale: posix, startSeconds)
        let durArg = String(format: "%.3f", locale: posix, snippetDurationSeconds)

        var args: [String] = [
            "-ss", startArg,
            "-t", durArg,
            "-i", inputURL.path
        ]

        let displayW = videoStream.displayWidth ?? videoStream.width
        let displayH = videoStream.displayHeight ?? videoStream.height

        var vfFilters: [String] = []
        if let maxH = resolution.maxHeight, let srcH = displayH, srcH > maxH {
            let evenMaxH = MediaStreamInfo.evenDimension(maxH)
            vfFilters.append("scale=-2:\(evenMaxH)")
        } else if let displayW, let displayH {
            if displayW % 2 != 0 || displayH % 2 != 0 {
                let evenW = MediaStreamInfo.evenDimension(displayW)
                let evenH = MediaStreamInfo.evenDimension(displayH)
                vfFilters.append("scale=\(evenW):\(evenH)")
            }
        } else {
            vfFilters.append("scale=trunc(iw/2)*2:trunc(ih/2)*2")
        }
        vfFilters.append("format=yuv420p")
        args += ["-vf", vfFilters.joined(separator: ",")]
        args += ["-pix_fmt", "yuv420p"]

        args += ["-c:v", encoder]
        if encoder == "hevc_videotoolbox" {
            args += ["-tag:v", "hvc1"]
        }

        switch rateMode {
        case .targetSizeMB:
            let effectiveAudioKbps = info.hasAudio ? max(64, audioBitrateKbps) : 0
            let videoKbps = VideoToolboxEngine.computeTargetVideoBitrateKbps(
                targetSizeMB: targetSizeMB,
                durationSeconds: info.duration,
                audioBitrateKbps: effectiveAudioKbps
            )
            args += [
                "-b:v", "\(videoKbps)k",
                "-maxrate", "\(Int(Double(videoKbps) * 1.35))k",
                "-bufsize", "\(videoKbps * 2)k"
            ]
        case .quality:
            if encoder.contains("videotoolbox") {
                let vtQuality = max(15, min(95, qualityPercent))
                args += ["-q:v", "\(vtQuality)"]
            } else if encoder == "libsvtav1" {
                let crf = max(18, min(50, Int((100 - qualityPercent) / 2 + 16)))
                args += ["-crf", "\(crf)"]
            } else {
                let crf = max(14, min(36, Int((100 - qualityPercent) / 3 + 14)))
                args += ["-crf", "\(crf)"]
            }
        }

        if info.hasAudio {
            args += ["-c:a", "aac", "-b:a", "\(max(64, audioBitrateKbps))k"]
        } else {
            args += ["-an"]
        }

        args += ["-movflags", "+faststart", "-y", outputURL.path]
        return args
    }

    private static func formatTimestamp(_ seconds: Double) -> String {
        let total = max(0, Int(seconds.rounded(.down)))
        let hrs = total / 3600
        let mins = (total % 3600) / 60
        let secs = total % 60
        let posix = Locale(identifier: "en_US_POSIX")
        if hrs > 0 {
            return String(format: "%d:%02d:%02d", locale: posix, hrs, mins, secs)
        }
        return String(format: "%d:%02d", locale: posix, mins, secs)
    }

    private static func fileSize(of url: URL) -> Int64 {
        (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.int64Value ?? 0
    }
}
