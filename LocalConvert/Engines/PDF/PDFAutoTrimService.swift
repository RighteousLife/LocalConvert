import Foundation
import CoreGraphics
import PDFKit
import os.log

// MARK: - PDF Auto-Trim White Margins Models

enum PDFAutoTrimMode: String, CaseIterable, Identifiable, Codable, Sendable {
    case perPage = "Per-Page Tight"
    case uniform = "Uniform Across All Pages"

    var id: String { rawValue }

    var localizedTitle: String {
        switch self {
        case .perPage:
            return String(localized: "Per-Page Tight")
        case .uniform:
            return String(localized: "Uniform Across All Pages")
        }
    }
}

struct PDFAutoTrimOptions: Codable, Equatable, Sendable {
    static let optionKey = "pdf_auto_trim_options"
    static let minPaddingPoints: Double = 0
    static let maxPaddingPoints: Double = 36
    static let defaultPaddingPoints: Double = 12
    static let defaultLuminanceThreshold: UInt8 = 248
    static let defaultSampleDPI: Double = 72.0

    var marginPaddingPoints: Double
    var mode: PDFAutoTrimMode
    var luminanceThreshold: UInt8
    var sampleDPI: Double

    init(
        marginPaddingPoints: Double = PDFAutoTrimOptions.defaultPaddingPoints,
        mode: PDFAutoTrimMode = .perPage,
        luminanceThreshold: UInt8 = PDFAutoTrimOptions.defaultLuminanceThreshold,
        sampleDPI: Double = PDFAutoTrimOptions.defaultSampleDPI
    ) {
        self.marginPaddingPoints = min(max(marginPaddingPoints, Self.minPaddingPoints), Self.maxPaddingPoints)
        self.mode = mode
        self.luminanceThreshold = luminanceThreshold
        self.sampleDPI = min(max(sampleDPI, 36.0), 144.0)
    }

    func encodedOption() throws -> String {
        let data = try JSONEncoder().encode(self)
        guard let json = String(data: data, encoding: .utf8) else {
            throw ConversionError.invalidInput("Unable to encode PDF auto-trim options.")
        }
        return json
    }

    static func decode(from raw: String?) -> PDFAutoTrimOptions? {
        guard let raw, !raw.isEmpty, let data = raw.data(using: .utf8) else { return nil }
        return try? JSONDecoder().decode(PDFAutoTrimOptions.self, from: data)
    }
}

struct PDFAutoTrimAnalysis: Equatable, Sendable {
    let pageCount: Int
    let trimmedPageCount: Int
    let blankPageCount: Int
    let averageMarginTrimmedPercent: Double
    let pageCropRects: [CGRect?]

    var roundedAveragePercent: Int {
        Int(averageMarginTrimmedPercent.rounded())
    }

    var summaryText: String {
        if trimmedPageCount == 0 {
            return pageCount == 1
                ? String(localized: "No trimmable white margins found on 1 page")
                : String(localized: "No trimmable white margins found across \(pageCount) pages")
        }
        let pct = max(1, roundedAveragePercent)
        return pageCount == 1
            ? String(localized: "Trimmed \(pct)% avg. margin on 1 page")
            : String(localized: "Trimmed \(pct)% avg. margin across \(pageCount) pages")
    }
}

struct PDFAutoTrimResult: Sendable {
    let outputURL: URL
    let analysis: PDFAutoTrimAnalysis
    let duration: TimeInterval
}

// MARK: - Lossless Vector cropBox Auto-Trim Service

enum PDFAutoTrimService: Sendable {
    private static let logger = Logger(subsystem: "com.localconvert.app", category: "PDFAutoTrim")
    private static let maxSampleEdgePixels: Int = 1600
    private static let minCroppedDimensionPoints: CGFloat = 16.0

    /// Analyzes each PDF page via a fast bounded grayscale bitmap to compute lossless `.cropBox` rectangles.
    /// Does not mutate the source file.
    static func analyze(
        sourceURL: URL,
        options: PDFAutoTrimOptions = PDFAutoTrimOptions(),
        password: String? = nil
    ) throws -> PDFAutoTrimAnalysis {
        let doc = try openPDFDocument(at: sourceURL, password: password)
        return try analyze(document: doc, options: options)
    }

    /// Analyzes an already-open `PDFDocument`.
    static func analyze(
        document: PDFDocument,
        options: PDFAutoTrimOptions = PDFAutoTrimOptions()
    ) throws -> PDFAutoTrimAnalysis {
        let pageCount = document.pageCount
        guard pageCount > 0 else {
            throw ConversionError.invalidInput("The PDF file does not contain any pages.")
        }

        let clampedPadding = CGFloat(min(max(options.marginPaddingPoints, PDFAutoTrimOptions.minPaddingPoints), PDFAutoTrimOptions.maxPaddingPoints))
        let threshold = options.luminanceThreshold
        let sampleDPI = min(max(options.sampleDPI, 36.0), 144.0)

        var perPageBaseBoxes: [CGRect] = []
        var perPageMediaBoxes: [CGRect] = []
        var perPagePaddedRects: [CGRect?] = []
        perPageBaseBoxes.reserveCapacity(pageCount)
        perPageMediaBoxes.reserveCapacity(pageCount)
        perPagePaddedRects.reserveCapacity(pageCount)

        for index in 0..<pageCount {
            try Task.checkCancellation()
            guard let page = document.page(at: index) else {
                perPageBaseBoxes.append(.zero)
                perPageMediaBoxes.append(.zero)
                perPagePaddedRects.append(nil)
                continue
            }

            let mediaBox = page.bounds(for: .mediaBox).standardized
            let existingCrop = page.bounds(for: .cropBox).standardized
            let baseBox: CGRect = {
                let intersected = mediaBox.intersection(existingCrop)
                if !intersected.isNull, intersected.width >= minCroppedDimensionPoints, intersected.height >= minCroppedDimensionPoints {
                    return intersected
                }
                return mediaBox
            }()

            perPageMediaBoxes.append(mediaBox)
            perPageBaseBoxes.append(baseBox)

            guard baseBox.width >= minCroppedDimensionPoints,
                  baseBox.height >= minCroppedDimensionPoints,
                  let contentRect = detectContentBoundingBox(
                    page: page,
                    baseBox: baseBox,
                    sampleDPI: sampleDPI,
                    luminanceThreshold: threshold
                  ) else {
                perPagePaddedRects.append(nil)
                continue
            }

            let padded = contentRect
                .insetBy(dx: -clampedPadding, dy: -clampedPadding)
                .intersection(baseBox)
                .intersection(mediaBox)
                .standardized

            if !padded.isNull, padded.width >= minCroppedDimensionPoints, padded.height >= minCroppedDimensionPoints {
                perPagePaddedRects.append(padded)
            } else {
                perPagePaddedRects.append(nil)
            }
        }

        // Resolve final crop rects according to mode
        let resolvedRects: [CGRect?]
        switch options.mode {
        case .perPage:
            resolvedRects = perPagePaddedRects

        case .uniform:
            var unionRect: CGRect? = nil
            for rect in perPagePaddedRects.compactMap({ $0 }) {
                if let current = unionRect {
                    unionRect = current.union(rect)
                } else {
                    unionRect = rect
                }
            }
            if let uniformBox = unionRect {
                resolvedRects = (0..<pageCount).map { idx in
                    guard let perPageRect = perPagePaddedRects[idx] else { return nil }
                    let mediaBox = perPageMediaBoxes[idx]
                    let clamped = uniformBox.intersection(mediaBox).standardized
                    if !clamped.isNull, clamped.width >= minCroppedDimensionPoints, clamped.height >= minCroppedDimensionPoints {
                        return clamped
                    }
                    return perPageRect
                }
            } else {
                resolvedRects = perPagePaddedRects
            }
        }

        var trimmedCount = 0
        var blankCount = 0
        var totalTrimRatio: Double = 0.0
        var nonBlankCount = 0

        for idx in 0..<pageCount {
            let baseBox = perPageBaseBoxes[idx]
            guard let cropRect = resolvedRects[idx] else {
                blankCount += 1
                continue
            }
            nonBlankCount += 1
            let origArea = Double(baseBox.width * baseBox.height)
            let newArea = Double(cropRect.width * cropRect.height)
            if origArea > 0 {
                let reductionRatio = max(0.0, min(1.0, (origArea - newArea) / origArea))
                totalTrimRatio += reductionRatio
                if reductionRatio > 0.005 {
                    trimmedCount += 1
                }
            }
        }

        let avgPercent = nonBlankCount > 0 ? (totalTrimRatio / Double(nonBlankCount)) * 100.0 : 0.0

        return PDFAutoTrimAnalysis(
            pageCount: pageCount,
            trimmedPageCount: trimmedCount,
            blankPageCount: blankCount,
            averageMarginTrimmedPercent: avgPercent,
            pageCropRects: resolvedRects
        )
    }

    /// Applies lossless `.cropBox` trimming to a PDF document and atomically commits the result via `LC-001`.
    /// All vector text, links, outlines, and OCR text layers remain 100% vector-sharp with zero rasterization.
    static func autoTrim(
        sourceURL: URL,
        outputDirectory: URL,
        options: PDFAutoTrimOptions = PDFAutoTrimOptions(),
        password: String? = nil,
        policy: ExistingFileHandling = .createUnique,
        progress: @Sendable (ConversionProgress) -> Void = { _ in }
    ) async throws -> PDFAutoTrimResult {
        try OutputReservationCoordinator.validateWritableDirectory(outputDirectory)
        let baseName = sourceURL.deletingPathExtension().lastPathComponent + "_trimmed"
        let reservedURL = try OutputReservationCoordinator.reserveUniqueOutputURL(
            directory: outputDirectory,
            baseName: baseName,
            extension: "pdf",
            sourceURL: sourceURL,
            policy: policy
        )
        defer { OutputReservationCoordinator.releaseReservedOutputURL(reservedURL) }

        return try await autoTrim(
            sourceURL: sourceURL,
            reservedOutputURL: reservedURL,
            options: options,
            password: password,
            policy: policy,
            progress: progress
        )
    }

    /// Applies lossless `.cropBox` trimming and atomically commits to an already-reserved output URL.
    static func autoTrim(
        sourceURL: URL,
        reservedOutputURL: URL,
        options: PDFAutoTrimOptions = PDFAutoTrimOptions(),
        password: String? = nil,
        policy: ExistingFileHandling = .createUnique,
        progress: @Sendable (ConversionProgress) -> Void = { _ in }
    ) async throws -> PDFAutoTrimResult {
        let startTime = CFAbsoluteTimeGetCurrent()
        try Task.checkCancellation()

        progress(.determinate(0.1, message: "Analyzing PDF page margins..."))

        let doc = try openPDFDocument(at: sourceURL, password: password)
        let analysis = try analyze(document: doc, options: options)

        progress(.determinate(0.7, message: "Applying lossless vector crop boxes..."))

        for index in 0..<doc.pageCount {
            try Task.checkCancellation()
            guard let page = doc.page(at: index),
                  let cropRect = analysis.pageCropRects[index] else {
                // Leave blank pages untouched rather than producing zero-area boxes
                continue
            }
            let mediaBox = page.bounds(for: .mediaBox).standardized
            let safeCrop = cropRect.intersection(mediaBox).standardized
            guard !safeCrop.isNull,
                  safeCrop.width >= minCroppedDimensionPoints,
                  safeCrop.height >= minCroppedDimensionPoints else {
                continue
            }
            page.setBounds(safeCrop, for: .cropBox)
        }

        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("LocalConvert-PDFAutoTrim-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let tempPDFURL = tempDir.appendingPathComponent("trimmed.pdf")
        guard doc.write(to: tempPDFURL) else {
            throw ConversionError.engineExecutionFailed(
                "Failed to write trimmed PDF document.",
                underlyingError: nil
            )
        }

        try Task.checkCancellation()

        guard let verified = PDFDocument(url: tempPDFURL), verified.pageCount == doc.pageCount else {
            throw ConversionError.engineExecutionFailed(
                "Generated trimmed PDF failed integrity verification.",
                underlyingError: nil
            )
        }

        progress(.determinate(0.95, message: "Finalizing trimmed PDF..."))

        let finalURL = try OutputReservationCoordinator.moveOrReplaceTempFile(
            tempPDFURL,
            to: reservedOutputURL,
            policy: policy
        )

        FileMetadataPreservationHelper.copyTimestampsAndFinderTagsIfEnabled(from: sourceURL, to: finalURL)

        let duration = CFAbsoluteTimeGetCurrent() - startTime
        progress(.determinate(1.0, message: analysis.summaryText))
        logger.info("PDF auto-trim succeeded: \(sourceURL.lastPathComponent, privacy: .private) -> \(finalURL.lastPathComponent, privacy: .private) (\(analysis.summaryText, privacy: .public))")

        return PDFAutoTrimResult(
            outputURL: finalURL,
            analysis: analysis,
            duration: duration
        )
    }

    // MARK: - Private Bitmap Margin Detection

    private static func openPDFDocument(at url: URL, password: String?) throws -> PDFDocument {
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw ConversionError.inputFileNotFound(url)
        }
        guard let doc = PDFDocument(url: url) else {
            throw ConversionError.invalidInput("The PDF file could not be opened. It may be corrupted or invalid.")
        }
        if doc.isLocked {
            if let password, !password.isEmpty {
                guard doc.unlock(withPassword: password) else {
                    throw ConversionError.invalidInput("Incorrect password for protected PDF document.")
                }
            } else {
                throw ConversionError.invalidInput("The PDF file is password-protected. Please provide a password.")
            }
        }
        guard doc.pageCount > 0 else {
            throw ConversionError.invalidInput("The PDF file does not contain any pages.")
        }
        return doc
    }

    /// Samples a PDF page in native unrotated user space into a bounded 8-bit grayscale bitmap
    /// and returns the tight content bounding box in PDF points, or `nil` if the page is blank.
    private static func detectContentBoundingBox(
        page: PDFPage,
        baseBox: CGRect,
        sampleDPI: Double,
        luminanceThreshold: UInt8
    ) -> CGRect? {
        guard let cgPage = page.pageRef else { return nil }
        guard baseBox.width > 0, baseBox.height > 0 else { return nil }

        let requestedScale = CGFloat(sampleDPI / 72.0)
        let maxDimPoints = max(baseBox.width, baseBox.height)
        let maxAllowedScale = CGFloat(maxSampleEdgePixels) / maxDimPoints
        let scale = max(0.25, min(requestedScale, maxAllowedScale))

        let pixelWidth = max(1, Int((baseBox.width * scale).rounded(.up)))
        let pixelHeight = max(1, Int((baseBox.height * scale).rounded(.up)))

        var pixels = [UInt8](repeating: 255, count: pixelWidth * pixelHeight)
        let colorSpace = CGColorSpaceCreateDeviceGray()

        let rendered: Bool = pixels.withUnsafeMutableBytes { rawBuffer in
            guard let baseAddress = rawBuffer.baseAddress,
                  let ctx = CGContext(
                    data: baseAddress,
                    width: pixelWidth,
                    height: pixelHeight,
                    bitsPerComponent: 8,
                    bytesPerRow: pixelWidth,
                    space: colorSpace,
                    bitmapInfo: CGImageAlphaInfo.none.rawValue
                  ) else {
                return false
            }

            ctx.setFillColor(gray: 1.0, alpha: 1.0)
            ctx.fill(CGRect(x: 0, y: 0, width: pixelWidth, height: pixelHeight))

            // Draw native unrotated PDF user-space matching page.setBounds(_:for:.cropBox)
            ctx.saveGState()
            ctx.scaleBy(x: scale, y: scale)
            ctx.translateBy(x: -baseBox.minX, y: -baseBox.minY)
            ctx.interpolationQuality = .low
            ctx.drawPDFPage(cgPage)
            ctx.restoreGState()
            return true
        }

        guard rendered else { return nil }

        var minCol = pixelWidth
        var maxCol = -1
        var minRow = pixelHeight
        var maxRow = -1

        for row in 0..<pixelHeight {
            let rowOffset = row * pixelWidth
            var rowHasContent = false
            for col in 0..<pixelWidth {
                if pixels[rowOffset + col] < luminanceThreshold {
                    if col < minCol { minCol = col }
                    if col > maxCol { maxCol = col }
                    rowHasContent = true
                }
            }
            if rowHasContent {
                if row < minRow { minRow = row }
                if row > maxRow { maxRow = row }
            }
        }

        // Blank page: no non-white pixels detected
        guard maxCol >= minCol, maxRow >= minRow else {
            return nil
        }

        // Map bitmap pixel coordinates (row 0 = top / maxY in PDF coordinates) back to PDF points
        let minX = baseBox.minX + CGFloat(minCol) / scale
        let maxX = baseBox.minX + CGFloat(maxCol + 1) / scale
        let maxY = baseBox.minY + CGFloat(pixelHeight - minRow) / scale
        let minY = baseBox.minY + CGFloat(pixelHeight - 1 - maxRow) / scale

        let rect = CGRect(
            x: minX,
            y: minY,
            width: max(1.0, maxX - minX),
            height: max(1.0, maxY - minY)
        ).intersection(baseBox).standardized

        guard !rect.isNull, rect.width > 0, rect.height > 0 else {
            return nil
        }
        return rect
    }
}
