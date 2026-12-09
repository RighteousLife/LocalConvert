import Foundation
import PDFKit
import CoreGraphics
import CoreImage

// MARK: - Slide & Print Prep Models

enum PDFSlidePrintPrepMode: String, CaseIterable, Identifiable, Sendable {
    case nUp = "N-Up Sheet"
    case autoCrop = "Auto-Crop Margins"
    case invertGrayscale = "Invert / Grayscale"

    var id: String { rawValue }
}

enum PDFNUpLayout: String, CaseIterable, Identifiable, Sendable {
    case twoUp = "2-Up"
    case fourUp = "4-Up"
    case sixUp = "6-Up"

    var id: String { rawValue }

    var pagesPerSheet: Int {
        switch self {
        case .twoUp: return 2
        case .fourUp: return 4
        case .sixUp: return 6
        }
    }
}

enum PDFNUpSheetSize: String, CaseIterable, Identifiable, Sendable {
    case auto = "Auto"
    case a4 = "A4"
    case letter = "US Letter"

    var id: String { rawValue }
}

enum PDFNUpOrientation: String, CaseIterable, Identifiable, Sendable {
    case auto = "Auto"
    case portrait = "Portrait"
    case landscape = "Landscape"

    var id: String { rawValue }
}

enum PDFPrintColorMode: String, CaseIterable, Identifiable, Sendable {
    case invertOnly = "Invert Colors"
    case grayscaleOnly = "Grayscale"
    case invertAndGrayscale = "Invert + Grayscale"

    var id: String { rawValue }
}

struct PDFNUpRequest: Sendable {
    let inputURL: URL
    let outputURL: URL
    let layout: PDFNUpLayout
    let sheetSize: PDFNUpSheetSize
    let orientation: PDFNUpOrientation
    let outerMarginPoints: Double
    let cellGutterPoints: Double
    let drawHairlineBorder: Bool
    let password: String?

    init(
        inputURL: URL,
        outputURL: URL,
        layout: PDFNUpLayout,
        sheetSize: PDFNUpSheetSize = .auto,
        orientation: PDFNUpOrientation = .auto,
        outerMarginPoints: Double = 24,
        cellGutterPoints: Double = 14,
        drawHairlineBorder: Bool = true,
        password: String? = nil
    ) {
        self.inputURL = inputURL
        self.outputURL = outputURL
        self.layout = layout
        self.sheetSize = sheetSize
        self.orientation = orientation
        self.outerMarginPoints = outerMarginPoints
        self.cellGutterPoints = cellGutterPoints
        self.drawHairlineBorder = drawHairlineBorder
        self.password = password
    }
}

struct PDFAutoCropRequest: Sendable {
    let inputURL: URL
    let outputURL: URL
    let luminanceThreshold: Double
    let paddingPoints: Double
    let uniformAcrossDocument: Bool
    let password: String?

    init(
        inputURL: URL,
        outputURL: URL,
        luminanceThreshold: Double = 0.94,
        paddingPoints: Double = 12,
        uniformAcrossDocument: Bool = true,
        password: String? = nil
    ) {
        self.inputURL = inputURL
        self.outputURL = outputURL
        self.luminanceThreshold = luminanceThreshold
        self.paddingPoints = paddingPoints
        self.uniformAcrossDocument = uniformAcrossDocument
        self.password = password
    }
}

struct PDFPrintColorTransformRequest: Sendable {
    let inputURL: URL
    let outputURL: URL
    let colorMode: PDFPrintColorMode
    let dpi: Int
    let password: String?

    init(
        inputURL: URL,
        outputURL: URL,
        colorMode: PDFPrintColorMode,
        dpi: Int = 200,
        password: String? = nil
    ) {
        self.inputURL = inputURL
        self.outputURL = outputURL
        self.colorMode = colorMode
        self.dpi = dpi
        self.password = password
    }
}

struct PDFSlidePrintPrepResult: Sendable, Equatable {
    let outputURL: URL
    let inputPageCount: Int
    let outputPageCount: Int
    let summary: String
}

// MARK: - Slide & Print Prep Engine

/// Offline PDFKit + CoreGraphics + CoreImage engine for N-Up imposition, vector-safe margin cropping,
/// and ink-saving dark-slide color transforms with atomic staging and zero source overwrite.
enum PDFSlidePrintPrepEngine: Sendable {

    // MARK: - 1. N-Up Sheet Imposition

    static func imposeNUp(_ request: PDFNUpRequest) async throws -> PDFSlidePrintPrepResult {
        try Task.checkCancellation()
        try validateDistinctNonEmptyDestination(inputURL: request.inputURL, outputURL: request.outputURL)

        let doc = try PDFPageManagementService.openAndUnlock(url: request.inputURL, password: request.password)
        let inputPageCount = doc.pageCount
        guard inputPageCount > 0, let firstPage = doc.page(at: 0) else {
            throw ConversionError.invalidInput("The PDF '\(request.inputURL.lastPathComponent)' contains no pages.")
        }

        let firstUpright = PDFCoordinateGeometry.uprightSize(for: firstPage)
        let isLandscape = resolveLandscapeOrientation(
            requested: request.orientation,
            layout: request.layout,
            firstPageSize: firstUpright
        )
        let grid = gridDimensions(for: request.layout, isLandscape: isLandscape)
        let sheetSize = resolveSheetSize(preset: request.sheetSize, isLandscape: isLandscape)

        let outerMargin = CGFloat(max(0.0, min(144.0, request.outerMarginPoints)))
        let gutter = CGFloat(max(0.0, min(72.0, request.cellGutterPoints)))

        let totalHorizontalMargin = outerMargin * 2.0 + CGFloat(max(0, grid.columns - 1)) * gutter
        let totalVerticalMargin = outerMargin * 2.0 + CGFloat(max(0, grid.rows - 1)) * gutter
        let effectiveOuterMarginX = totalHorizontalMargin < sheetSize.width - 20.0 ? outerMargin : max(0, (sheetSize.width - 20.0) * 0.1)
        let effectiveOuterMarginY = totalVerticalMargin < sheetSize.height - 20.0 ? outerMargin : max(0, (sheetSize.height - 20.0) * 0.1)
        let effectiveGutterX = totalHorizontalMargin < sheetSize.width - 20.0 ? gutter : 4.0
        let effectiveGutterY = totalVerticalMargin < sheetSize.height - 20.0 ? gutter : 4.0

        let usableWidth = max(10.0, sheetSize.width - 2.0 * effectiveOuterMarginX - CGFloat(max(0, grid.columns - 1)) * effectiveGutterX)
        let usableHeight = max(10.0, sheetSize.height - 2.0 * effectiveOuterMarginY - CGFloat(max(0, grid.rows - 1)) * effectiveGutterY)
        let cellWidth = usableWidth / CGFloat(grid.columns)
        let cellHeight = usableHeight / CGFloat(grid.rows)

        let perSheet = request.layout.pagesPerSheet
        let sheetCount = Int(ceil(Double(inputPageCount) / Double(perSheet)))

        let tempOut = FileManager.default.temporaryDirectory
            .appendingPathComponent("LocalConvert-NUp-\(UUID().uuidString).pdf")
        defer { try? FileManager.default.removeItem(at: tempOut) }

        var sheetBox = CGRect(origin: .zero, size: sheetSize)
        let auxInfo = pdfAuxInfo(from: doc)
        guard let pdfCtx = CGContext(tempOut as CFURL, mediaBox: &sheetBox, auxInfo as CFDictionary) else {
            throw ConversionError.engineExecutionFailed("Failed to create PDF output context for N-Up imposition.", underlyingError: nil)
        }

        let pageInfo: [CFString: Any] = [
            kCGPDFContextMediaBox: Data(bytes: &sheetBox, count: MemoryLayout<CGRect>.size) as CFData
        ]
        let borderColor = CGColor(gray: 0.72, alpha: 1.0)

        for sheetIdx in 0..<sheetCount {
            try Task.checkCancellation()
            autoreleasepool {
                pdfCtx.beginPDFPage(pageInfo as CFDictionary)
                pdfCtx.saveGState()
                pdfCtx.setFillColor(.white)
                pdfCtx.fill(sheetBox)
                pdfCtx.restoreGState()

                let startIdx = sheetIdx * perSheet
                let endIdx = min(inputPageCount, startIdx + perSheet)

                for slot in 0..<(endIdx - startIdx) {
                    let pageIdx = startIdx + slot
                    guard let page = doc.page(at: pageIdx) else { continue }

                    let row = slot / grid.columns
                    let col = slot % grid.columns

                    let cellX = effectiveOuterMarginX + CGFloat(col) * (cellWidth + effectiveGutterX)
                    let cellY = sheetSize.height - effectiveOuterMarginY - CGFloat(row + 1) * cellHeight - CGFloat(row) * effectiveGutterY
                    let cellRect = CGRect(x: cellX, y: cellY, width: cellWidth, height: cellHeight)

                    let upright = PDFCoordinateGeometry.uprightSize(for: page)
                    let scale = min(cellRect.width / max(1.0, upright.width), cellRect.height / max(1.0, upright.height))
                    let drawnW = upright.width * scale
                    let drawnH = upright.height * scale
                    let fitRect = CGRect(
                        x: cellRect.minX + (cellRect.width - drawnW) * 0.5,
                        y: cellRect.minY + (cellRect.height - drawnH) * 0.5,
                        width: drawnW,
                        height: drawnH
                    )

                    pdfCtx.saveGState()
                    pdfCtx.clip(to: fitRect)
                    pdfCtx.translateBy(x: fitRect.minX, y: fitRect.minY)
                    pdfCtx.scaleBy(x: scale, y: scale)
                    page.draw(with: .cropBox, to: pdfCtx)
                    pdfCtx.restoreGState()

                    if request.drawHairlineBorder {
                        pdfCtx.saveGState()
                        pdfCtx.setStrokeColor(borderColor)
                        pdfCtx.setLineWidth(0.5)
                        pdfCtx.stroke(fitRect)
                        pdfCtx.restoreGState()
                    }
                }

                pdfCtx.endPDFPage()
            }
        }

        pdfCtx.closePDF()

        guard FileManager.default.fileExists(atPath: tempOut.path),
              let verify = PDFDocument(url: tempOut),
              verify.pageCount == sheetCount else {
            throw ConversionError.engineExecutionFailed("N-Up PDF output failed structural verification.", underlyingError: nil)
        }

        let committedURL = try OutputReservationCoordinator.moveOrReplaceTempFile(tempOut, to: request.outputURL, policy: .overwrite)
        return PDFSlidePrintPrepResult(
            outputURL: committedURL,
            inputPageCount: inputPageCount,
            outputPageCount: sheetCount,
            summary: "\(request.layout.rawValue): \(inputPageCount) page(s) imposed onto \(sheetCount) sheet(s)."
        )
    }

    // MARK: - 2. Vector-Safe Auto-Crop White Margins

    static func autoCropWhiteMargins(_ request: PDFAutoCropRequest) async throws -> PDFSlidePrintPrepResult {
        try Task.checkCancellation()
        try validateDistinctNonEmptyDestination(inputURL: request.inputURL, outputURL: request.outputURL)

        let doc = try PDFPageManagementService.openAndUnlock(url: request.inputURL, password: request.password)
        let pageCount = doc.pageCount
        guard pageCount > 0 else {
            throw ConversionError.invalidInput("The PDF '\(request.inputURL.lastPathComponent)' contains no pages.")
        }

        let clampedThreshold = max(0.80, min(0.99, request.luminanceThreshold))
        let threshold255 = clampedThreshold * 255.0
        let paddingPoints = max(0.0, min(72.0, request.paddingPoints))

        struct NormalizedBox {
            let minX: Double
            let minY: Double
            let maxX: Double
            let maxY: Double
        }

        var pageBoxes: [NormalizedBox?] = Array(repeating: nil, count: pageCount)
        var pageUprightSizes: [CGSize] = Array(repeating: .zero, count: pageCount)

        for idx in 0..<pageCount {
            try Task.checkCancellation()
            let scanned: (NormalizedBox?, CGSize) = autoreleasepool {
                guard let page = doc.page(at: idx) else { return (nil, .zero) }
                let upright = PDFCoordinateGeometry.uprightSize(for: page)
                let rawBox = detectContentBoundingBox(
                    on: page,
                    uprightSize: upright,
                    threshold255: threshold255
                )
                let box = rawBox.map {
                    NormalizedBox(minX: $0.minX, minY: $0.minY, maxX: $0.maxX, maxY: $0.maxY)
                }
                return (box, upright)
            }
            pageBoxes[idx] = scanned.0
            pageUprightSizes[idx] = scanned.1
        }

        var unionBox: NormalizedBox? = nil
        if request.uniformAcrossDocument {
            for box in pageBoxes {
                guard let box else { continue }
                if let existing = unionBox {
                    unionBox = NormalizedBox(
                        minX: min(existing.minX, box.minX),
                        minY: min(existing.minY, box.minY),
                        maxX: max(existing.maxX, box.maxX),
                        maxY: max(existing.maxY, box.maxY)
                    )
                } else {
                    unionBox = box
                }
            }
        }

        var croppedPages = 0
        for idx in 0..<pageCount {
            try Task.checkCancellation()
            guard let page = doc.page(at: idx) else { continue }
            let targetBox = request.uniformAcrossDocument ? unionBox : pageBoxes[idx]
            guard let box = targetBox else { continue }

            let upright = pageUprightSizes[idx]
            let padX = paddingPoints / max(1.0, Double(upright.width))
            let padY = paddingPoints / max(1.0, Double(upright.height))

            let left = max(0.0, box.minX - padX)
            let top = max(0.0, box.minY - padY)
            let right = min(1.0, box.maxX + padX)
            let bottom = min(1.0, box.maxY + padY)

            let rawWidth = max(0.0, right - left)
            let rawHeight = max(0.0, bottom - top)
            let adjustedX = rawWidth < 0.05 ? max(0.0, min(0.95, left - (0.05 - rawWidth) * 0.5)) : left
            let adjustedY = rawHeight < 0.05 ? max(0.0, min(0.95, top - (0.05 - rawHeight) * 0.5)) : top

            let normRect = NormalizedPDFCropRect(
                x: adjustedX,
                y: adjustedY,
                width: max(0.05, rawWidth),
                height: max(0.05, rawHeight)
            )

            if !normRect.isFullPage {
                let rawCrop = PDFCoordinateGeometry.uprightNormalizedRectToRawPage(normRect, on: page)
                page.setBounds(rawCrop, for: .cropBox)
                page.setBounds(rawCrop, for: .trimBox)
                croppedPages += 1
            }
        }

        try PDFPageManagementService.writeAtomicallyAndVerify(
            document: doc,
            to: request.outputURL,
            expectedPageCount: pageCount
        )

        return PDFSlidePrintPrepResult(
            outputURL: request.outputURL,
            inputPageCount: pageCount,
            outputPageCount: pageCount,
            summary: "Auto-cropped \(croppedPages) of \(pageCount) page(s) (vector-safe)."
        )
    }

    // MARK: - 3. Dark-Slide Invert / Grayscale Transform

    static func transformPrintColors(_ request: PDFPrintColorTransformRequest) async throws -> PDFSlidePrintPrepResult {
        try Task.checkCancellation()
        try validateDistinctNonEmptyDestination(inputURL: request.inputURL, outputURL: request.outputURL)

        let doc = try PDFPageManagementService.openAndUnlock(url: request.inputURL, password: request.password)
        let pageCount = doc.pageCount
        guard pageCount > 0 else {
            throw ConversionError.invalidInput("The PDF '\(request.inputURL.lastPathComponent)' contains no pages.")
        }

        let clampedDPI = max(72, min(300, request.dpi))
        let requestedScale = CGFloat(clampedDPI) / 72.0
        let ciContext = CIContext()
        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue

        let tempOut = FileManager.default.temporaryDirectory
            .appendingPathComponent("LocalConvert-PrintColor-\(UUID().uuidString).pdf")
        defer { try? FileManager.default.removeItem(at: tempOut) }

        var dummyBox = CGRect(x: 0, y: 0, width: 612, height: 792)
        let auxInfo = pdfAuxInfo(from: doc)
        guard let pdfCtx = CGContext(tempOut as CFURL, mediaBox: &dummyBox, auxInfo as CFDictionary) else {
            throw ConversionError.engineExecutionFailed("Failed to create PDF output context for color transformation.", underlyingError: nil)
        }

        for idx in 0..<pageCount {
            try Task.checkCancellation()
            try autoreleasepool {
                guard let page = doc.page(at: idx) else { return }
                let upright = PDFCoordinateGeometry.uprightSize(for: page)
                let maxUprightDim = max(1.0, max(upright.width, upright.height))
                let effectiveScale = (maxUprightDim * requestedScale) > 4096.0
                    ? (4096.0 / maxUprightDim)
                    : requestedScale

                let pxW = max(1, Int((upright.width * effectiveScale).rounded()))
                let pxH = max(1, Int((upright.height * effectiveScale).rounded()))

                guard let bmpCtx = CGContext(
                    data: nil,
                    width: pxW,
                    height: pxH,
                    bitsPerComponent: 8,
                    bytesPerRow: pxW * 4,
                    space: colorSpace,
                    bitmapInfo: bitmapInfo
                ) else {
                    throw ConversionError.engineExecutionFailed("Failed to allocate render buffer for page \(idx + 1).", underlyingError: nil)
                }

                bmpCtx.setFillColor(.white)
                bmpCtx.fill(CGRect(x: 0, y: 0, width: pxW, height: pxH))
                bmpCtx.saveGState()
                bmpCtx.scaleBy(x: effectiveScale, y: effectiveScale)
                page.draw(with: .cropBox, to: bmpCtx)
                bmpCtx.restoreGState()

                guard let sourceCG = bmpCtx.makeImage() else {
                    throw ConversionError.engineExecutionFailed("Failed to snapshot rendered page \(idx + 1).", underlyingError: nil)
                }

                let transformedCG = try applyColorTransform(
                    to: sourceCG,
                    mode: request.colorMode,
                    ciContext: ciContext
                )

                var pageBox = CGRect(origin: .zero, size: upright)
                let pageInfo: [CFString: Any] = [
                    kCGPDFContextMediaBox: Data(bytes: &pageBox, count: MemoryLayout<CGRect>.size) as CFData
                ]
                pdfCtx.beginPDFPage(pageInfo as CFDictionary)
                pdfCtx.draw(transformedCG, in: pageBox)
                pdfCtx.endPDFPage()
            }
        }

        pdfCtx.closePDF()

        guard FileManager.default.fileExists(atPath: tempOut.path),
              let verify = PDFDocument(url: tempOut),
              verify.pageCount == pageCount else {
            throw ConversionError.engineExecutionFailed("Color-transformed PDF failed structural verification.", underlyingError: nil)
        }

        let committedURL = try OutputReservationCoordinator.moveOrReplaceTempFile(tempOut, to: request.outputURL, policy: .overwrite)
        return PDFSlidePrintPrepResult(
            outputURL: committedURL,
            inputPageCount: pageCount,
            outputPageCount: pageCount,
            summary: "\(request.colorMode.rawValue) applied to \(pageCount) page(s) at \(clampedDPI) DPI."
        )
    }

    // MARK: - Private Helpers

    private static func validateDistinctNonEmptyDestination(inputURL: URL, outputURL: URL) throws {
        guard FileManager.default.fileExists(atPath: inputURL.path) else {
            throw ConversionError.inputFileNotFound(inputURL)
        }
        let inResolved = inputURL.standardizedFileURL.resolvingSymlinksInPath()
        let outResolved = outputURL.standardizedFileURL.resolvingSymlinksInPath()
        guard inResolved != outResolved else {
            throw ConversionError.invalidInput("Slide & Print Prep never overwrites the source PDF directly.")
        }
        try OutputReservationCoordinator.validateWritableDirectory(outputURL.deletingLastPathComponent())
    }

    private static func resolveLandscapeOrientation(
        requested: PDFNUpOrientation,
        layout: PDFNUpLayout,
        firstPageSize: CGSize
    ) -> Bool {
        switch requested {
        case .landscape:
            return true
        case .portrait:
            return false
        case .auto:
            switch layout {
            case .twoUp, .sixUp:
                return true
            case .fourUp:
                return firstPageSize.width > firstPageSize.height
            }
        }
    }

    private static func gridDimensions(for layout: PDFNUpLayout, isLandscape: Bool) -> (columns: Int, rows: Int) {
        switch layout {
        case .twoUp:
            return isLandscape ? (2, 1) : (1, 2)
        case .fourUp:
            return (2, 2)
        case .sixUp:
            return isLandscape ? (3, 2) : (2, 3)
        }
    }

    private static func resolveSheetSize(preset: PDFNUpSheetSize, isLandscape: Bool) -> CGSize {
        let basePortrait: CGSize
        switch preset {
        case .auto, .a4:
            basePortrait = CGSize(width: 595.28, height: 841.89)
        case .letter:
            basePortrait = CGSize(width: 612.0, height: 792.0)
        }
        return isLandscape
            ? CGSize(width: basePortrait.height, height: basePortrait.width)
            : basePortrait
    }

    private static func pdfAuxInfo(from doc: PDFDocument) -> [CFString: Any] {
        var auxInfo: [CFString: Any] = [:]
        if let attrs = doc.documentAttributes {
            if let title = attrs[PDFDocumentAttribute.titleAttribute] as? String {
                auxInfo[kCGPDFContextTitle] = title as CFString
            }
            if let author = attrs[PDFDocumentAttribute.authorAttribute] as? String {
                auxInfo[kCGPDFContextAuthor] = author as CFString
            }
        }
        return auxInfo
    }

    private static func detectContentBoundingBox(
        on page: PDFPage,
        uprightSize: CGSize,
        threshold255: Double
    ) -> (minX: Double, minY: Double, maxX: Double, maxY: Double)? {
        let maxUpright = max(1.0, max(uprightSize.width, uprightSize.height))
        let scale: CGFloat
        if maxUpright > 1200.0 {
            scale = 1200.0 / maxUpright
        } else if maxUpright < 32.0 {
            scale = 32.0 / maxUpright
        } else {
            scale = 1.0
        }

        let pxW = max(1, Int((uprightSize.width * scale).rounded()))
        let pxH = max(1, Int((uprightSize.height * scale).rounded()))
        let bytesPerRow = pxW * 4
        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue

        guard let ctx = CGContext(
            data: nil,
            width: pxW,
            height: pxH,
            bitsPerComponent: 8,
            bytesPerRow: bytesPerRow,
            space: colorSpace,
            bitmapInfo: bitmapInfo
        ), let buffer = ctx.data else {
            return nil
        }

        ctx.setFillColor(.white)
        ctx.fill(CGRect(x: 0, y: 0, width: pxW, height: pxH))
        ctx.saveGState()
        ctx.scaleBy(x: scale, y: scale)
        page.draw(with: .cropBox, to: ctx)
        ctx.restoreGState()

        let pixels = buffer.bindMemory(to: UInt8.self, capacity: bytesPerRow * pxH)

        var minX = pxW
        var minY = pxH
        var maxX = -1
        var maxY = -1

        for y in 0..<pxH {
            let rowStart = y * bytesPerRow
            for x in 0..<pxW {
                let offset = rowStart + x * 4
                let r = Double(pixels[offset])
                let g = Double(pixels[offset + 1])
                let b = Double(pixels[offset + 2])
                let luma = 0.2126 * r + 0.7152 * g + 0.0722 * b

                if r < threshold255 || g < threshold255 || b < threshold255 || luma < threshold255 {
                    if x < minX { minX = x }
                    if x > maxX { maxX = x }
                    if y < minY { minY = y }
                    if y > maxY { maxY = y }
                }
            }
        }

        guard maxX >= minX, maxY >= minY else {
            return nil
        }

        return (
            minX: Double(minX) / Double(pxW),
            minY: Double(minY) / Double(pxH),
            maxX: Double(maxX + 1) / Double(pxW),
            maxY: Double(maxY + 1) / Double(pxH)
        )
    }

    private static func applyColorTransform(
        to image: CGImage,
        mode: PDFPrintColorMode,
        ciContext: CIContext
    ) throws -> CGImage {
        var ciImage = CIImage(cgImage: image)

        switch mode {
        case .invertOnly:
            guard let invert = CIFilter(name: "CIColorInvert") else {
                throw ConversionError.engineExecutionFailed("Color inversion filter is unavailable.", underlyingError: nil)
            }
            invert.setValue(ciImage, forKey: kCIInputImageKey)
            if let output = invert.outputImage {
                ciImage = output
            }

        case .grayscaleOnly:
            guard let mono = CIFilter(name: "CIPhotoEffectMono") else {
                throw ConversionError.engineExecutionFailed("Grayscale filter is unavailable.", underlyingError: nil)
            }
            mono.setValue(ciImage, forKey: kCIInputImageKey)
            if let output = mono.outputImage {
                ciImage = output
            }

        case .invertAndGrayscale:
            guard let invert = CIFilter(name: "CIColorInvert"),
                  let mono = CIFilter(name: "CIPhotoEffectMono") else {
                throw ConversionError.engineExecutionFailed("Color transform filters are unavailable.", underlyingError: nil)
            }
            invert.setValue(ciImage, forKey: kCIInputImageKey)
            if let inverted = invert.outputImage {
                mono.setValue(inverted, forKey: kCIInputImageKey)
                if let output = mono.outputImage {
                    ciImage = output
                }
            }
        }

        guard let result = ciContext.createCGImage(ciImage, from: ciImage.extent) else {
            throw ConversionError.engineExecutionFailed("Failed to render color-transformed PDF image.", underlyingError: nil)
        }
        return result
    }
}
