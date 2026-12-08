import Foundation
import AppKit
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
import os.log

// MARK: - Clipboard Quick Action Types

enum ClipboardImageOutputFormat: String, CaseIterable, Identifiable, Sendable {
    case png = "PNG"
    case webp = "WebP"
    case jpeg = "JPEG"

    var id: String { rawValue }

    var fileFormat: FileFormat {
        switch self {
        case .png: return .png
        case .webp: return .webp
        case .jpeg: return .jpg
        }
    }

    var displayName: String {
        rawValue
    }

    var pasteboardType: NSPasteboard.PasteboardType {
        switch self {
        case .png:
            return .png
        case .webp:
            return NSPasteboard.PasteboardType("org.webmproject.webp")
        case .jpeg:
            return NSPasteboard.PasteboardType(UTType.jpeg.identifier)
        }
    }
}

struct ClipboardQuickActionResult: Sendable, Equatable {
    let outputFormat: ClipboardImageOutputFormat?
    let byteCount: Int
    let pixelWidth: Int
    let pixelHeight: Int
    let recognizedText: String?
    let feedbackMessage: String
}

enum ClipboardQuickActionError: Error, LocalizedError, Equatable, Sendable {
    case noImageOnClipboard
    case imageDecodeFailed
    case encodingFailed(String)
    case pasteboardWriteFailed
    case noTextRecognized

    var errorDescription: String? {
        switch self {
        case .noImageOnClipboard:
            return String(localized: "The clipboard does not contain an image or image file.")
        case .imageDecodeFailed:
            return String(localized: "The image on the clipboard could not be decoded.")
        case .encodingFailed(let reason):
            return String(localized: "Could not encode clipboard image: \(reason)")
        case .pasteboardWriteFailed:
            return String(localized: "Could not write the result to the clipboard.")
        case .noTextRecognized:
            return String(localized: "No recognizable text was found in the clipboard image.")
        }
    }
}

// MARK: - Unified Clipboard-to-Clipboard Quick Actions

enum ClipboardQuickActionService: Sendable {

    private static let logger = Logger(subsystem: "com.localconvert.app", category: "ClipboardQuickActionService")

    /// Returns `true` when the pasteboard contains image data or a copied image file URL.
    @MainActor
    static func hasImageOnPasteboard(_ pasteboard: NSPasteboard = .general) -> Bool {
        let fileURLs = FinderHandoffHandler.extractPasteboardURLs(pasteboard)
        if !fileURLs.isEmpty {
            return fileURLs.contains { FileDetector.detectFormat(url: $0)?.category == .image }
        }

        let types = pasteboard.types ?? []
        if types.contains(.png) || types.contains(.tiff) {
            return true
        }
        return pasteboard.canReadObject(forClasses: [NSImage.self], options: nil)
    }

    /// Removes the background of the clipboard image on-device via Vision and writes transparent PNG + TIFF back to the clipboard.
    @MainActor
    static func removeBackgroundAndCopy(
        pasteboard: NSPasteboard = .general
    ) async throws -> ClipboardQuickActionResult {
        let staged = try await intakeClipboardImageURL(from: pasteboard)
        defer { cleanupTempFiles(staged.tempFiles) }

        let sourceCG = try await decodeCGImageOffMainActor(from: staged.url)
        try Task.checkCancellation()

        let encoded: (png: Data, tiff: Data?, width: Int, height: Int) = try await Task.detached(priority: .userInitiated) {
            try Task.checkCancellation()
            let mask = try await VisionBackgroundRemovalEngine.computeSubjectMask(cgImage: sourceCG)
            try Task.checkCancellation()

            var config = ImageBackgroundRemovalConfig()
            config.enabled = true
            config.fillMode = .transparent

            let cutout = try VisionBackgroundRemovalEngine.composite(
                cgImage: sourceCG,
                rawMaskCGImage: mask,
                config: config
            )
            let pngData = try encodeCGImage(cutout.cgImage, to: .png, quality: 1.0)
            let tiffData = encodeTIFFFallback(cgImage: cutout.cgImage)
            return (pngData, tiffData, cutout.cgImage.width, cutout.cgImage.height)
        }.value

        try writeImageToPasteboard(
            pasteboard,
            primaryData: encoded.png,
            primaryType: .png,
            tiffFallback: encoded.tiff
        )

        let feedback = String(localized: "Cutout copied to clipboard")
        logger.info("Removed background on clipboard image (\(encoded.width)x\(encoded.height), \(encoded.png.count) bytes)")
        return ClipboardQuickActionResult(
            outputFormat: .png,
            byteCount: encoded.png.count,
            pixelWidth: encoded.width,
            pixelHeight: encoded.height,
            recognizedText: nil,
            feedbackMessage: feedback
        )
    }

    /// Converts the clipboard image to PNG, WebP, or JPEG in memory and writes the converted data + TIFF fallback back to the clipboard.
    @MainActor
    static func convertImageAndCopy(
        to format: ClipboardImageOutputFormat,
        quality: Double = 0.88,
        pasteboard: NSPasteboard = .general
    ) async throws -> ClipboardQuickActionResult {
        let staged = try await intakeClipboardImageURL(from: pasteboard)
        defer { cleanupTempFiles(staged.tempFiles) }

        let sourceCG = try await decodeCGImageOffMainActor(from: staged.url)
        try Task.checkCancellation()

        let encoded: (data: Data, tiff: Data?, width: Int, height: Int) = try await Task.detached(priority: .userInitiated) {
            try Task.checkCancellation()
            let outputData = try encodeCGImage(sourceCG, to: format, quality: quality)
            let tiffData = encodeTIFFFallback(cgImage: sourceCG)
            return (outputData, tiffData, sourceCG.width, sourceCG.height)
        }.value

        try writeImageToPasteboard(
            pasteboard,
            primaryData: encoded.data,
            primaryType: format.pasteboardType,
            tiffFallback: encoded.tiff
        )

        let feedback = String(localized: "Copied \(format.displayName) image to clipboard")
        logger.info("Converted clipboard image to \(format.displayName, privacy: .public) (\(encoded.data.count) bytes)")
        return ClipboardQuickActionResult(
            outputFormat: format,
            byteCount: encoded.data.count,
            pixelWidth: encoded.width,
            pixelHeight: encoded.height,
            recognizedText: nil,
            feedbackMessage: feedback
        )
    }

    /// Runs on-device Vision OCR on the clipboard image and copies the recognized text back to the clipboard.
    @MainActor
    static func extractTextOCRAndCopy(
        pasteboard: NSPasteboard = .general
    ) async throws -> ClipboardQuickActionResult {
        let staged = try await intakeClipboardImageURL(from: pasteboard)
        defer { cleanupTempFiles(staged.tempFiles) }

        let sourceCG = try await decodeCGImageOffMainActor(from: staged.url)
        try Task.checkCancellation()

        let recognizer = VisionScreenTextRecognizer()
        let rawText = try await recognizer.recognizeText(in: sourceCG)
        let trimmedText = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedText.isEmpty else {
            throw ClipboardQuickActionError.noTextRecognized
        }

        pasteboard.clearContents()
        guard pasteboard.setString(trimmedText, forType: .string) else {
            throw ClipboardQuickActionError.pasteboardWriteFailed
        }

        let feedback = String(localized: "Copied \(trimmedText.count) characters to clipboard.")
        logger.info("Extracted \(trimmedText.count, privacy: .public) characters via clipboard OCR")
        return ClipboardQuickActionResult(
            outputFormat: nil,
            byteCount: trimmedText.utf8.count,
            pixelWidth: sourceCG.width,
            pixelHeight: sourceCG.height,
            recognizedText: trimmedText,
            feedbackMessage: feedback
        )
    }

    // MARK: - UI Trigger Helpers

    @MainActor
    static func triggerRemoveBackground(appState: AppState) {
        runTriggerAction(
            appState: appState,
            errorTitle: String(localized: "Background Removal Failed")
        ) {
            try await removeBackgroundAndCopy()
        }
    }

    @MainActor
    static func triggerConvert(to format: ClipboardImageOutputFormat, appState: AppState) {
        runTriggerAction(
            appState: appState,
            errorTitle: String(localized: "Clipboard Conversion Failed")
        ) {
            try await convertImageAndCopy(to: format)
        }
    }

    @MainActor
    static func triggerOCR(appState: AppState) {
        runTriggerAction(
            appState: appState,
            errorTitle: String(localized: "Clipboard OCR Failed")
        ) {
            try await extractTextOCRAndCopy()
        }
    }

    // MARK: - Private Helpers

    @MainActor
    private static func runTriggerAction(
        appState: AppState,
        errorTitle: String,
        operation: @escaping @MainActor @Sendable () async throws -> ClipboardQuickActionResult
    ) {
        Task { @MainActor [weak appState] in
            do {
                let result = try await operation()
                appState?.dropFeedbackText = result.feedbackMessage
                AccessibilityAnnouncer.announce(result.feedbackMessage)
            } catch is CancellationError {
                // Ignore explicit task cancellation.
            } catch {
                appState?.showError(
                    title: errorTitle,
                    message: error.localizedDescription
                )
            }
        }
    }

    @MainActor
    private static func intakeClipboardImageURL(
        from pasteboard: NSPasteboard
    ) async throws -> (url: URL, tempFiles: [URL]) {
        let intake: ClipboardIntakeResult
        do {
            intake = try await ClipboardIntakeService.intake(from: pasteboard)
        } catch ClipboardIntakeError.emptyPasteboard, ClipboardIntakeError.unsupportedPasteboardContent {
            throw ClipboardQuickActionError.noImageOnClipboard
        } catch ClipboardIntakeError.invalidImageData {
            throw ClipboardQuickActionError.imageDecodeFailed
        }

        switch intake.sourceKind {
        case .image:
            guard let url = intake.stagedURLs.first else {
                cleanupTempFiles(intake.createdTempFiles)
                throw ClipboardQuickActionError.noImageOnClipboard
            }
            return (url, intake.createdTempFiles)

        case .fileURLs:
            guard let imageURL = intake.stagedURLs.first(where: {
                FileDetector.detectFormat(url: $0)?.category == .image
            }) else {
                cleanupTempFiles(intake.createdTempFiles)
                throw ClipboardQuickActionError.noImageOnClipboard
            }
            return (imageURL, intake.createdTempFiles)

        case .json, .xml, .plainText:
            cleanupTempFiles(intake.createdTempFiles)
            throw ClipboardQuickActionError.noImageOnClipboard
        }
    }

    private nonisolated static func decodeCGImageOffMainActor(from url: URL) async throws -> CGImage {
        try await Task.detached(priority: .userInitiated) {
            try Task.checkCancellation()

            let isJXL = FileDetector.detectFormat(url: url) == .jxl
                || url.pathExtension.lowercased() == "jxl"
            if isJXL {
                if let decoded = try? JPEGXLCodec.decode(url: url, prefer16Bit: false, decodeAllFrames: false),
                   let primary = decoded.primaryImage {
                    return primary
                }
            }

            if let decoded = try? await ImageProcessingService.decodeInputImage(url: url) {
                return decoded.cgImage
            }

            try Task.checkCancellation()
            if let source = CGImageSourceCreateWithURL(url as CFURL, nil),
               CGImageSourceGetCount(source) > 0,
               let cgImage = CGImageSourceCreateImageAtIndex(source, 0, nil) {
                return cgImage
            }

            if let nsImage = NSImage(contentsOf: url),
               let cgImage = nsImage.cgImage(forProposedRect: nil, context: nil, hints: nil) {
                return cgImage
            }

            throw ClipboardQuickActionError.imageDecodeFailed
        }.value
    }

    private nonisolated static func encodeCGImage(
        _ cgImage: CGImage,
        to format: ClipboardImageOutputFormat,
        quality: Double
    ) throws -> Data {
        let clampedQuality = max(0.01, min(1.0, quality))

        switch format {
        case .png:
            return try encodeViaCGImageDestination(
                cgImage,
                utTypeIdentifier: UTType.png.identifier,
                properties: nil,
                formatName: format.displayName
            )

        case .jpeg:
            let prepared = ImageProcessor.prepareImageForEncoding(cgImage, format: .jpg)
            let properties: [String: Any] = [
                kCGImageDestinationLossyCompressionQuality as String: clampedQuality
            ]
            return try encodeViaCGImageDestination(
                prepared,
                utTypeIdentifier: UTType.jpeg.identifier,
                properties: properties,
                formatName: format.displayName
            )

        case .webp:
            let encoder = WebPEncoder()
            let data = try encoder.encode(
                image: cgImage,
                mode: .lossy(quality: Float(clampedQuality * 100.0))
            )
            guard !data.isEmpty else {
                throw ClipboardQuickActionError.encodingFailed("WebP output was empty.")
            }
            return data
        }
    }

    private nonisolated static func encodeViaCGImageDestination(
        _ cgImage: CGImage,
        utTypeIdentifier: String,
        properties: [String: Any]?,
        formatName: String
    ) throws -> Data {
        let mutableData = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(
            mutableData as CFMutableData,
            utTypeIdentifier as CFString,
            1,
            nil
        ) else {
            throw ClipboardQuickActionError.encodingFailed("Could not initialize \(formatName) encoder.")
        }

        CGImageDestinationAddImage(destination, cgImage, properties as CFDictionary?)
        guard CGImageDestinationFinalize(destination), mutableData.length > 0 else {
            throw ClipboardQuickActionError.encodingFailed("Failed to finalize \(formatName) data.")
        }
        return mutableData as Data
    }

    private nonisolated static func encodeTIFFFallback(cgImage: CGImage) -> Data? {
        NSBitmapImageRep(cgImage: cgImage).tiffRepresentation
    }

    @MainActor
    private static func writeImageToPasteboard(
        _ pasteboard: NSPasteboard,
        primaryData: Data,
        primaryType: NSPasteboard.PasteboardType,
        tiffFallback: Data?
    ) throws {
        var declaredTypes: [NSPasteboard.PasteboardType] = [primaryType]
        if tiffFallback != nil && primaryType != .tiff {
            declaredTypes.append(.tiff)
        }

        pasteboard.clearContents()
        pasteboard.declareTypes(declaredTypes, owner: nil)
        guard pasteboard.setData(primaryData, forType: primaryType) else {
            throw ClipboardQuickActionError.pasteboardWriteFailed
        }
        if let tiffFallback, primaryType != .tiff {
            _ = pasteboard.setData(tiffFallback, forType: .tiff)
        }
    }

    private nonisolated static func cleanupTempFiles(_ urls: [URL]) {
        for url in urls {
            try? FileManager.default.removeItem(at: url)
        }
    }
}
