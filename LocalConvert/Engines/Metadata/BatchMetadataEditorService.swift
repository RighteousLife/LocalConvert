import Foundation
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
import os.log

// MARK: - Batch Metadata & EXIF Date Shift Models

struct EXIFDateShift: Equatable, Hashable, Sendable {
    var days: Int = 0
    var hours: Int = 0
    var minutes: Int = 0

    var isZero: Bool {
        days == 0 && hours == 0 && minutes == 0
    }

    var totalOffsetSeconds: TimeInterval {
        TimeInterval(days) * 86_400 + TimeInterval(hours) * 3_600 + TimeInterval(minutes) * 60
    }

    func apply(to date: Date) -> Date {
        date.addingTimeInterval(totalOffsetSeconds)
    }
}

struct BatchMetadataEditRequest: Equatable, Sendable {
    var dateShift: EXIFDateShift = .init()
    var author: String? = nil
    var copyright: String? = nil
    var title: String? = nil
    var descriptionText: String? = nil
    var keywords: [String]? = nil
    var stripGPS: Bool = false
}

struct BatchMetadataFilePreview: Identifiable, Equatable, Sendable {
    let id: URL
    let url: URL
    let originalDate: Date?
    let shiftedDate: Date?
    let existingAuthor: String?
    let existingCopyright: String?
    let isSupported: Bool
}

struct BatchMetadataResult: Equatable, Sendable {
    let sourceURL: URL
    let outputURL: URL
    let updatedEXIFDate: Date?
    let appliedFields: [String]
}

// MARK: - Thread-Safe EXIF Date Formatter

private final class EXIFDateFormatterBox: @unchecked Sendable {
    static let shared = EXIFDateFormatterBox()
    private let lock = NSLock()

    private let primaryFormatter: DateFormatter = {
        let df = DateFormatter()
        df.locale = Locale(identifier: "en_US_POSIX")
        df.timeZone = TimeZone(secondsFromGMT: 0)
        df.calendar = Calendar(identifier: .gregorian)
        df.dateFormat = "yyyy:MM:dd HH:mm:ss"
        return df
    }()

    private let fallbackFormatter: DateFormatter = {
        let df = DateFormatter()
        df.locale = Locale(identifier: "en_US_POSIX")
        df.timeZone = TimeZone(secondsFromGMT: 0)
        df.calendar = Calendar(identifier: .gregorian)
        df.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return df
    }()

    func parse(_ raw: String) -> Date? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        lock.lock()
        defer { lock.unlock() }
        return primaryFormatter.date(from: trimmed) ?? fallbackFormatter.date(from: trimmed)
    }

    func format(_ date: Date) -> String {
        lock.lock()
        defer { lock.unlock() }
        return primaryFormatter.string(from: date)
    }
}

// MARK: - Batch Metadata Editor Service

enum BatchMetadataEditorService: Sendable {
    private static let logger = Logger(subsystem: "com.localconvert.app", category: "BatchMetadataEditorService")

    static let supportedFormats: Set<FileFormat> = [.jpg, .png, .heic, .tiff, .webp]

    static func isSupportedFormat(url: URL) -> Bool {
        guard let format = FileDetector.detectFormat(url: url) else { return false }
        return supportedFormats.contains(format)
    }

    static func parseEXIFDate(_ raw: String) -> Date? {
        EXIFDateFormatterBox.shared.parse(raw)
    }

    static func formatEXIFDate(_ date: Date) -> String {
        EXIFDateFormatterBox.shared.format(date)
    }

    // MARK: - Preview

    static func preview(urls: [URL], dateShift: EXIFDateShift) async -> [BatchMetadataFilePreview] {
        await Task.detached(priority: .userInitiated) {
            urls.map { url in
                inspectPreview(for: url, dateShift: dateShift)
            }
        }.value
    }

    private static func inspectPreview(for url: URL, dateShift: EXIFDateShift) -> BatchMetadataFilePreview {
        guard let format = FileDetector.detectFormat(url: url),
              supportedFormats.contains(format),
              FileManager.default.fileExists(atPath: url.path),
              let src = CGImageSourceCreateWithURL(url as CFURL, nil),
              CGImageSourceGetCount(src) > 0 else {
            return BatchMetadataFilePreview(
                id: url,
                url: url,
                originalDate: nil,
                shiftedDate: nil,
                existingAuthor: nil,
                existingCopyright: nil,
                isSupported: false
            )
        }

        let props = (CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [String: Any]) ?? [:]
        let exif = props[kCGImagePropertyExifDictionary as String] as? [String: Any]
        let tiff = props[kCGImagePropertyTIFFDictionary as String] as? [String: Any]
        let iptc = props[kCGImagePropertyIPTCDictionary as String] as? [String: Any]

        let rawDateString = nonEmptyString(exif?[kCGImagePropertyExifDateTimeOriginal as String])
            ?? nonEmptyString(exif?[kCGImagePropertyExifDateTimeDigitized as String])
            ?? nonEmptyString(tiff?[kCGImagePropertyTIFFDateTime as String])

        let originalDate = rawDateString.flatMap { parseEXIFDate($0) }
        let shiftedDate = originalDate.map { dateShift.apply(to: $0) }

        let author = nonEmptyString(tiff?[kCGImagePropertyTIFFArtist as String])
            ?? nonEmptyString(iptc?[kCGImagePropertyIPTCByline as String])
        let copyright = nonEmptyString(tiff?[kCGImagePropertyTIFFCopyright as String])
            ?? nonEmptyString(iptc?[kCGImagePropertyIPTCCopyrightNotice as String])

        return BatchMetadataFilePreview(
            id: url,
            url: url,
            originalDate: originalDate,
            shiftedDate: shiftedDate,
            existingAuthor: author,
            existingCopyright: copyright,
            isSupported: true
        )
    }

    // MARK: - Batch Apply

    static func applyBatch(
        urls: [URL],
        request: BatchMetadataEditRequest,
        outputDirectory: URL,
        existingFileHandling: ExistingFileHandling = .createUnique
    ) async throws -> [BatchMetadataResult] {
        guard !urls.isEmpty else {
            throw ConversionError.invalidInput("No image files selected for batch metadata editing.")
        }

        try FileManager.default.createDirectory(at: outputDirectory, withIntermediateDirectories: true)
        try OutputReservationCoordinator.validateWritableDirectory(outputDirectory)

        // Validate all inputs up front so unsupported/missing files fail fast before writing copies.
        var validatedInputs: [(url: URL, format: FileFormat)] = []
        validatedInputs.reserveCapacity(urls.count)
        for url in urls {
            guard FileManager.default.fileExists(atPath: url.path) else {
                throw MetadataError.fileNotFound(url)
            }
            guard let format = FileDetector.detectFormat(url: url),
                  supportedFormats.contains(format) else {
                let detected = FileDetector.detectFormat(url: url) ?? .txt
                throw MetadataError.unsupportedFormat(detected)
            }
            validatedInputs.append((url, format))
        }

        return try await Task.detached(priority: .userInitiated) {
            var results: [BatchMetadataResult] = []
            results.reserveCapacity(validatedInputs.count)

            for (sourceURL, format) in validatedInputs {
                try Task.checkCancellation()
                if let result = try processSingleFile(
                    sourceURL: sourceURL,
                    format: format,
                    request: request,
                    outputDirectory: outputDirectory,
                    existingFileHandling: existingFileHandling
                ) {
                    results.append(result)
                }
            }
            return results
        }.value
    }

    // MARK: - Single File Pipeline

    private static func processSingleFile(
        sourceURL: URL,
        format: FileFormat,
        request: BatchMetadataEditRequest,
        outputDirectory: URL,
        existingFileHandling: ExistingFileHandling
    ) throws -> BatchMetadataResult? {
        guard let src = CGImageSourceCreateWithURL(sourceURL as CFURL, nil),
              CGImageSourceGetCount(src) > 0 else {
            throw MetadataError.readFailure("Could not open image source for \(sourceURL.lastPathComponent).")
        }

        let existing = (CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [String: Any]) ?? [:]
        let built = buildUpdatedProperties(from: existing, request: request)

        let ext = sourceURL.pathExtension.isEmpty ? format.fileExtension : sourceURL.pathExtension
        let baseName = FileFormat.baseNameByStrippingExtension(from: sourceURL)

        let sameParent = outputDirectory.standardizedFileURL.resolvingSymlinksInPath().path
            == sourceURL.deletingLastPathComponent().standardizedFileURL.resolvingSymlinksInPath().path
        let safePolicy: ExistingFileHandling = (sameParent && existingFileHandling == .overwrite)
            ? .createUnique
            : existingFileHandling

        let reservedURL: URL
        do {
            reservedURL = try OutputReservationCoordinator.reserveUniqueOutputURL(
                directory: outputDirectory,
                baseName: baseName,
                extension: ext,
                sourceURL: sourceURL,
                policy: safePolicy
            )
        } catch ConversionError.outputFileAlreadyExists where safePolicy == .skip {
            return nil
        }
        defer { OutputReservationCoordinator.releaseReservedOutputURL(reservedURL) }

        let tempURL = outputDirectory.appendingPathComponent(".lc-batchmeta-\(UUID().uuidString).\(ext)")
        defer { try? FileManager.default.removeItem(at: tempURL) }

        try writeUpdatedImage(
            src: src,
            format: format,
            tempURL: tempURL,
            existingProperties: existing,
            update: built
        )

        try verifyReadableImage(at: tempURL, format: format, originalFilename: sourceURL.lastPathComponent)

        let finalURL = try OutputReservationCoordinator.moveOrReplaceTempFile(
            tempURL,
            to: reservedURL,
            policy: safePolicy
        )

        logger.info("Batch metadata updated copy saved: \(finalURL.lastPathComponent, privacy: .public)")
        return BatchMetadataResult(
            sourceURL: sourceURL,
            outputURL: finalURL,
            updatedEXIFDate: built.resultingEXIFDate,
            appliedFields: built.appliedFields
        )
    }

    private struct BuiltMetadataUpdate {
        let modifiedExif: [(CFString, CFTypeRef)]
        let modifiedTiff: [(CFString, CFTypeRef)]
        let modifiedIptc: [(CFString, CFTypeRef)]
        let stripGPS: Bool
        let mergedProperties: [String: Any]
        let resultingEXIFDate: Date?
        let appliedFields: [String]
    }

    private static func buildUpdatedProperties(
        from existing: [String: Any],
        request: BatchMetadataEditRequest
    ) -> BuiltMetadataUpdate {
        var modifiedExif: [(CFString, CFTypeRef)] = []
        var modifiedTiff: [(CFString, CFTypeRef)] = []
        var modifiedIptc: [(CFString, CFTypeRef)] = []
        var merged = existing
        var appliedFields: [String] = []

        var exif = (existing[kCGImagePropertyExifDictionary as String] as? [String: Any]) ?? [:]
        var tiff = (existing[kCGImagePropertyTIFFDictionary as String] as? [String: Any]) ?? [:]
        var iptc = (existing[kCGImagePropertyIPTCDictionary as String] as? [String: Any]) ?? [:]

        var exifModified = false
        var tiffModified = false
        var iptcModified = false

        var resultingEXIFDate = nonEmptyString(exif[kCGImagePropertyExifDateTimeOriginal as String])
            .flatMap { parseEXIFDate($0) }
            ?? nonEmptyString(exif[kCGImagePropertyExifDateTimeDigitized as String]).flatMap { parseEXIFDate($0) }
            ?? nonEmptyString(tiff[kCGImagePropertyTIFFDateTime as String]).flatMap { parseEXIFDate($0) }

        // 1. EXIF & TIFF Date Shifting (only when existing date tags are present)
        if !request.dateShift.isZero {
            var anyDateShifted = false
            var shiftedOriginal: Date? = nil
            var shiftedFallback: Date? = nil

            if let rawOriginal = nonEmptyString(exif[kCGImagePropertyExifDateTimeOriginal as String]),
               let parsedOriginal = parseEXIFDate(rawOriginal) {
                let shifted = request.dateShift.apply(to: parsedOriginal)
                let formatted = formatEXIFDate(shifted)
                exif[kCGImagePropertyExifDateTimeOriginal as String] = formatted
                modifiedExif.append((kCGImagePropertyExifDateTimeOriginal, formatted as CFString))
                exifModified = true
                anyDateShifted = true
                shiftedOriginal = shifted
            }

            if let rawDigitized = nonEmptyString(exif[kCGImagePropertyExifDateTimeDigitized as String]),
               let parsedDigitized = parseEXIFDate(rawDigitized) {
                let shifted = request.dateShift.apply(to: parsedDigitized)
                let formatted = formatEXIFDate(shifted)
                exif[kCGImagePropertyExifDateTimeDigitized as String] = formatted
                modifiedExif.append((kCGImagePropertyExifDateTimeDigitized, formatted as CFString))
                exifModified = true
                anyDateShifted = true
                if shiftedFallback == nil { shiftedFallback = shifted }
            }

            if let rawTIFFDate = nonEmptyString(tiff[kCGImagePropertyTIFFDateTime as String]),
               let parsedTIFFDate = parseEXIFDate(rawTIFFDate) {
                let shifted = request.dateShift.apply(to: parsedTIFFDate)
                let formatted = formatEXIFDate(shifted)
                tiff[kCGImagePropertyTIFFDateTime as String] = formatted
                modifiedTiff.append((kCGImagePropertyTIFFDateTime, formatted as CFString))
                tiffModified = true
                anyDateShifted = true
                if shiftedFallback == nil { shiftedFallback = shifted }
            }

            if anyDateShifted {
                resultingEXIFDate = shiftedOriginal ?? shiftedFallback
                appliedFields.append("EXIF Dates")
            }
        }

        // 2. Non-empty Batch Tag Updates (blank fields leave existing tags untouched)
        if let author = nonEmptyString(request.author) {
            tiff[kCGImagePropertyTIFFArtist as String] = author
            iptc[kCGImagePropertyIPTCByline as String] = author
            modifiedTiff.append((kCGImagePropertyTIFFArtist, author as CFString))
            modifiedIptc.append((kCGImagePropertyIPTCByline, author as CFString))
            tiffModified = true
            iptcModified = true
            appliedFields.append("Author")
        }

        if let copyright = nonEmptyString(request.copyright) {
            tiff[kCGImagePropertyTIFFCopyright as String] = copyright
            iptc[kCGImagePropertyIPTCCopyrightNotice as String] = copyright
            modifiedTiff.append((kCGImagePropertyTIFFCopyright, copyright as CFString))
            modifiedIptc.append((kCGImagePropertyIPTCCopyrightNotice, copyright as CFString))
            tiffModified = true
            iptcModified = true
            appliedFields.append("Copyright")
        }

        if let title = nonEmptyString(request.title) {
            iptc[kCGImagePropertyIPTCObjectName as String] = title
            modifiedIptc.append((kCGImagePropertyIPTCObjectName, title as CFString))
            iptcModified = true
            appliedFields.append("Title")
        }

        if let descriptionText = nonEmptyString(request.descriptionText) {
            tiff[kCGImagePropertyTIFFImageDescription as String] = descriptionText
            iptc[kCGImagePropertyIPTCCaptionAbstract as String] = descriptionText
            modifiedTiff.append((kCGImagePropertyTIFFImageDescription, descriptionText as CFString))
            modifiedIptc.append((kCGImagePropertyIPTCCaptionAbstract, descriptionText as CFString))
            tiffModified = true
            iptcModified = true
            appliedFields.append("Description")
        }

        if let rawKeywords = request.keywords {
            let cleanedKeywords = rawKeywords
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
            if !cleanedKeywords.isEmpty {
                iptc[kCGImagePropertyIPTCKeywords as String] = cleanedKeywords
                modifiedIptc.append((kCGImagePropertyIPTCKeywords, cleanedKeywords as CFArray))
                iptcModified = true
                appliedFields.append("Keywords")
            }
        }

        if exifModified {
            merged[kCGImagePropertyExifDictionary as String] = exif
        }
        if tiffModified {
            merged[kCGImagePropertyTIFFDictionary as String] = tiff
        }
        if iptcModified {
            merged[kCGImagePropertyIPTCDictionary as String] = iptc
        }

        if request.stripGPS {
            merged.removeValue(forKey: kCGImagePropertyGPSDictionary as String)
            appliedFields.append("Strip GPS")
        }

        return BuiltMetadataUpdate(
            modifiedExif: modifiedExif,
            modifiedTiff: modifiedTiff,
            modifiedIptc: modifiedIptc,
            stripGPS: request.stripGPS,
            mergedProperties: merged,
            resultingEXIFDate: resultingEXIFDate,
            appliedFields: appliedFields
        )
    }

    private static func writeUpdatedImage(
        src: CGImageSource,
        format: FileFormat,
        tempURL: URL,
        existingProperties: [String: Any],
        update: BuiltMetadataUpdate
    ) throws {
        // 1. Primary path: lossless metadata copy without pixel recompression for JPEG, HEIC, TIFF.
        // Note: PNG ignores kCGImageDestinationMetadata on CGImageDestinationCopyImageSource for some tags/GPS,
        // so PNG uses lossless image destination fallback #3 below.
        if format != .webp,
           format != .png,
           let typeID = CGImageSourceGetType(src) ?? format.utType?.identifier as CFString?,
           let dest = CGImageDestinationCreateWithURL(tempURL as CFURL, typeID, 1, nil) {
            let mutableMetadata = CGImageSourceCopyMetadataAtIndex(src, 0, nil)
                .flatMap { CGImageMetadataCreateMutableCopy($0) }
                ?? CGImageMetadataCreateMutable()

            for (key, value) in update.modifiedExif {
                CGImageMetadataSetValueMatchingImageProperty(mutableMetadata, kCGImagePropertyExifDictionary, key, value)
            }
            for (key, value) in update.modifiedTiff {
                CGImageMetadataSetValueMatchingImageProperty(mutableMetadata, kCGImagePropertyTIFFDictionary, key, value)
            }
            for (key, value) in update.modifiedIptc {
                CGImageMetadataSetValueMatchingImageProperty(mutableMetadata, kCGImagePropertyIPTCDictionary, key, value)
            }

            var copyOptions: [CFString: Any] = [
                kCGImageDestinationMetadata: mutableMetadata,
                kCGImageDestinationMergeMetadata: true
            ]
            if update.stripGPS {
                copyOptions[kCGImageMetadataShouldExcludeGPS] = true
            }

            var errorRef: Unmanaged<CFError>?
            if CGImageDestinationCopyImageSource(dest, src, copyOptions as CFDictionary, &errorRef) {
                return
            }
            _ = errorRef?.takeRetainedValue()
            try? FileManager.default.removeItem(at: tempURL)
        }

        // 2. WebP encode fallback using WebPEncoder + serialized EXIF/XMP chunks.
        if format == .webp {
            guard let cgImage = CGImageSourceCreateImageAtIndex(src, 0, nil) else {
                throw MetadataError.readFailure("Could not decode WebP pixel data.")
            }

            let orient = ImageSourcePipeline.orientation(from: existingProperties)
            let uprightImage = (orient != .up) ? ImageProcessor.orientCGImage(cgImage, orientation: orient) : cgImage

            var cfProps: [CFString: Any] = [:]
            for (k, v) in update.mergedProperties {
                cfProps[k as CFString] = v
            }
            cfProps.removeValue(forKey: kCGImagePropertyOrientation)
            if var tiff = cfProps[kCGImagePropertyTIFFDictionary] as? [String: Any] {
                tiff.removeValue(forKey: kCGImagePropertyTIFFOrientation as String)
                cfProps[kCGImagePropertyTIFFDictionary] = tiff
            }

            let serialized = JPEGXLCodec.serializeMetadataBoxes(from: cfProps)
            let iccData = uprightImage.colorSpace?.copyICCData() as Data?
            let webpData = try WebPEncoder().encode(
                image: uprightImage,
                mode: .lossless,
                iccProfile: iccData,
                exifData: serialized.exifTIFF,
                xmpData: serialized.xmp
            )
            try webpData.write(to: tempURL, options: .atomic)
            return
        }

        // 3. Fallback ImageIO destination write when CopyImageSource is unsupported by the container.
        guard let fallbackType = format.utType?.identifier as CFString? ?? CGImageSourceGetType(src) else {
            throw MetadataError.unsupportedFormat(format)
        }
        let frameCount = max(1, CGImageSourceGetCount(src))
        guard let dest = CGImageDestinationCreateWithURL(tempURL as CFURL, fallbackType, frameCount, nil) else {
            throw MetadataError.writeFailure("Could not initialize image destination for \(format.displayName).")
        }

        var fallbackProps: [CFString: Any] = [:]
        for (k, v) in update.mergedProperties {
            fallbackProps[k as CFString] = v
        }
        if update.stripGPS {
            fallbackProps[kCGImagePropertyGPSDictionary] = kCFNull as Any
        }

        for index in 0..<frameCount {
            if let cgImage = CGImageSourceCreateImageAtIndex(src, index, nil) {
                CGImageDestinationAddImage(dest, cgImage, fallbackProps as CFDictionary)
            } else {
                CGImageDestinationAddImageFromSource(dest, src, index, fallbackProps as CFDictionary)
            }
        }

        guard CGImageDestinationFinalize(dest) else {
            throw MetadataError.writeFailure("Failed to finalize updated \(format.displayName) image.")
        }
    }

    private static func verifyReadableImage(at url: URL, format: FileFormat, originalFilename: String) throws {
        guard FileManager.default.fileExists(atPath: url.path),
              let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
              let size = attrs[.size] as? Int64,
              size > 0 else {
            throw MetadataError.writeFailure("Written file was empty for \(originalFilename).")
        }

        if format == .webp {
            let data = try Data(contentsOf: url, options: .mappedIfSafe)
            guard WebPEncoder.validate(data) else {
                throw MetadataError.writeFailure("Generated WebP bitstream failed validation for \(originalFilename).")
            }
        }

        guard let verifySource = CGImageSourceCreateWithURL(url as CFURL, nil),
              CGImageSourceGetCount(verifySource) > 0 else {
            throw MetadataError.writeFailure("Written file could not be verified as a readable image for \(originalFilename).")
        }
    }

    private static func nonEmptyString(_ value: Any?) -> String? {
        guard let str = value as? String else { return nil }
        let trimmed = str.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}
