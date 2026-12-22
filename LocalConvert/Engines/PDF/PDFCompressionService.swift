import Foundation
import PDFKit
import CoreGraphics
import Quartz
import ImageIO
import UniformTypeIdentifiers
import AppKit

// MARK: - Advanced PDF Compression Service

enum PDFCompressionService {

    /// Estimates approximate compressed output size without misleading guarantees.
    static func estimateSizeRange(originalBytes: Int64, options: PDFCompressionOptions) -> ClosedRange<Int64>? {
        guard originalBytes > 0 else { return nil }
        let factorRange: ClosedRange<Double>
        switch options.profile {
        case .maximumQuality:
            factorRange = 0.85...1.02
        case .balanced:
            factorRange = 0.35...0.75
        case .smallFile:
            factorRange = 0.20...0.55
        case .webOptimized:
            factorRange = 0.30...0.70
        case .emailAttachment:
            factorRange = 0.15...0.45
        case .custom:
            if options.imageCodec == .losslessFlate {
                factorRange = 0.80...1.02
            } else {
                let scaleFactor = min(1.0, options.targetDPI / 220.0) * options.imageQuality
                let low = max(0.12, scaleFactor * 0.35)
                let high = min(0.95, scaleFactor * 0.90)
                factorRange = low...max(low + 0.05, high)
            }
        }
        return Int64(Double(originalBytes) * factorRange.lowerBound)...Int64(Double(originalBytes) * factorRange.upperBound)
    }

    // MARK: - Read-Only PDF Bloat Pre-Analyzer

    /// Inspects PDF stream `/Length` metadata and structural markers without decompressing streams
    /// or modifying the source file. Clearly separates measured values from heuristic savings estimates.
    static func analyzeBloat(
        url: URL,
        password: String? = nil,
        options: PDFCompressionOptions = .forProfile(.balanced)
    ) async throws -> PDFBloatAnalysisReport {
        try Task.checkCancellation()
        return try await Task.detached(priority: .utility) {
            try Task.checkCancellation()
            return analyzeBloatSync(url: url, password: password, options: options)
        }.value
    }

    private nonisolated static func analyzeBloatSync(
        url: URL,
        password: String?,
        options: PDFCompressionOptions
    ) -> PDFBloatAnalysisReport {
        let fm = FileManager.default
        let fileSizeBytes = (try? fm.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.int64Value ?? 0
        guard fileSizeBytes > 0, fm.fileExists(atPath: url.path) else {
            return PDFBloatAnalysisReport(
                sourceURL: url,
                fileSizeBytes: 0,
                pageCount: nil,
                completeness: .unknown,
                categories: [],
                totalMeasuredStreamBytes: nil,
                estimatedSavingsBytesRange: nil,
                estimatedSavingsPercentRange: nil,
                hasObjectStreams: false,
                hasXRefStreams: false,
                eofMarkerCount: 0,
                isEncrypted: false,
                isLocked: false,
                isAlreadyCompact: false,
                malformedStreamCount: 0,
                embeddedFileCount: 0,
                notes: [String(localized: "PDF file could not be read or is empty.")]
            )
        }

        // Bounded raw marker scan (up to 4 MB across file without inflating streams).
        let markers = scanBoundedPDFMarkers(at: url, fileSizeBytes: fileSizeBytes)

        guard let cgDoc = CGPDFDocument(url as CFURL) else {
            return PDFBloatAnalysisReport(
                sourceURL: url,
                fileSizeBytes: fileSizeBytes,
                pageCount: nil,
                completeness: .unknown,
                categories: [],
                totalMeasuredStreamBytes: nil,
                estimatedSavingsBytesRange: nil,
                estimatedSavingsPercentRange: nil,
                hasObjectStreams: markers.hasObjStm,
                hasXRefStreams: markers.hasXRefStream,
                eofMarkerCount: markers.eofCount,
                isEncrypted: markers.hasEncryptMarker,
                isLocked: false,
                isAlreadyCompact: false,
                malformedStreamCount: 0,
                embeddedFileCount: 0,
                notes: [String(localized: "PDF structure could not be parsed by CoreGraphics.")]
            )
        }

        var isEncrypted = cgDoc.isEncrypted || markers.hasEncryptMarker
        var isLocked = !cgDoc.isUnlocked
        if isLocked, let pwd = password, !pwd.isEmpty {
            let unlocked = pwd.withCString { cgDoc.unlockWithPassword($0) }
            isLocked = !unlocked
            if unlocked {
                isEncrypted = true
            }
        }

        if isLocked {
            return PDFBloatAnalysisReport(
                sourceURL: url,
                fileSizeBytes: fileSizeBytes,
                pageCount: nil,
                completeness: .unknown,
                categories: [],
                totalMeasuredStreamBytes: nil,
                estimatedSavingsBytesRange: nil,
                estimatedSavingsPercentRange: nil,
                hasObjectStreams: markers.hasObjStm,
                hasXRefStreams: markers.hasXRefStream,
                eofMarkerCount: markers.eofCount,
                isEncrypted: true,
                isLocked: true,
                isAlreadyCompact: false,
                malformedStreamCount: 0,
                embeddedFileCount: 0,
                notes: [String(localized: "PDF is password-protected; unlock it to inspect stream categories.")]
            )
        }

        let pageCount = cgDoc.numberOfPages
        var visitedStreams = Set<CGPDFStreamRef>()
        var visitedFormDicts = Set<CGPDFDictionaryRef>()
        var visitedFontDicts = Set<CGPDFDictionaryRef>()

        var imageBytes: Int64 = 0
        var imageCount = 0
        var fontBytes: Int64 = 0
        var fontCount = 0
        var vectorBytes: Int64 = 0
        var vectorCount = 0
        var metadataBytes: Int64 = 0
        var metadataCount = 0
        var embeddedBytes: Int64 = 0
        var embeddedCount = 0
        var malformedStreamCount = 0

        func recordStream(_ stream: CGPDFStreamRef, into bytes: inout Int64, count: inout Int) {
            guard visitedStreams.insert(stream).inserted else { return }
            count += 1
            guard let dict = CGPDFStreamGetDictionary(stream) else {
                malformedStreamCount += 1
                return
            }
            var lengthVal: CGPDFInteger = 0
            if CGPDFDictionaryGetInteger(dict, "Length", &lengthVal),
               lengthVal >= 0,
               Int64(lengthVal) <= fileSizeBytes {
                bytes += Int64(lengthVal)
            } else {
                malformedStreamCount += 1
            }
        }

        func inspectFontDictionary(_ fontDict: CGPDFDictionaryRef, depth: Int) {
            guard depth <= 4, visitedFontDicts.insert(fontDict).inserted else { return }

            var descriptor: CGPDFDictionaryRef?
            if CGPDFDictionaryGetDictionary(fontDict, "FontDescriptor", &descriptor), let descriptor {
                for key in ["FontFile", "FontFile2", "FontFile3"] {
                    var fontStream: CGPDFStreamRef?
                    if CGPDFDictionaryGetStream(descriptor, key, &fontStream), let fontStream {
                        recordStream(fontStream, into: &fontBytes, count: &fontCount)
                    }
                }
            }

            var descendants: CGPDFArrayRef?
            if CGPDFDictionaryGetArray(fontDict, "DescendantFonts", &descendants), let descendants {
                let dCount = CGPDFArrayGetCount(descendants)
                for idx in 0..<min(dCount, 16) {
                    var childDict: CGPDFDictionaryRef?
                    if CGPDFArrayGetDictionary(descendants, idx, &childDict), let childDict {
                        inspectFontDictionary(childDict, depth: depth + 1)
                    }
                }
            }
        }

        func inspectResources(_ resources: CGPDFDictionaryRef, depth: Int) {
            guard depth <= 8 else { return }

            var xObjects: CGPDFDictionaryRef?
            if CGPDFDictionaryGetDictionary(resources, "XObject", &xObjects), let xObjects {
                var collectedStreams: [(stream: CGPDFStreamRef, subtype: String)] = []
                withUnsafeMutablePointer(to: &collectedStreams) { ptr in
                    CGPDFDictionaryApplyFunction(xObjects, { _, object, info in
                        guard let info else { return }
                        var stream: CGPDFStreamRef?
                        if CGPDFObjectGetValue(object, .stream, &stream), let stream {
                            var subtypeName: UnsafePointer<CChar>?
                            let subtype: String
                            if let dict = CGPDFStreamGetDictionary(stream),
                               CGPDFDictionaryGetName(dict, "Subtype", &subtypeName),
                               let subtypeName {
                                subtype = String(cString: subtypeName)
                            } else {
                                subtype = ""
                            }
                            let listPtr = info.assumingMemoryBound(to: [(stream: CGPDFStreamRef, subtype: String)].self)
                            if listPtr.pointee.count < 512 {
                                listPtr.pointee.append((stream, subtype))
                            }
                        }
                    }, ptr)
                }

                for entry in collectedStreams {
                    if entry.subtype == "Image" {
                        recordStream(entry.stream, into: &imageBytes, count: &imageCount)
                    } else if entry.subtype == "Form" {
                        recordStream(entry.stream, into: &vectorBytes, count: &vectorCount)
                        if let formDict = CGPDFStreamGetDictionary(entry.stream),
                           visitedFormDicts.insert(formDict).inserted {
                            var nestedResources: CGPDFDictionaryRef?
                            if CGPDFDictionaryGetDictionary(formDict, "Resources", &nestedResources), let nestedResources {
                                inspectResources(nestedResources, depth: depth + 1)
                            }
                        }
                    } else {
                        recordStream(entry.stream, into: &vectorBytes, count: &vectorCount)
                    }
                }
            }

            var fonts: CGPDFDictionaryRef?
            if CGPDFDictionaryGetDictionary(resources, "Font", &fonts), let fonts {
                var collectedFonts: [CGPDFDictionaryRef] = []
                withUnsafeMutablePointer(to: &collectedFonts) { ptr in
                    CGPDFDictionaryApplyFunction(fonts, { _, object, info in
                        guard let info else { return }
                        var fontDict: CGPDFDictionaryRef?
                        if CGPDFObjectGetValue(object, .dictionary, &fontDict), let fontDict {
                            let listPtr = info.assumingMemoryBound(to: [CGPDFDictionaryRef].self)
                            if listPtr.pointee.count < 256 {
                                listPtr.pointee.append(fontDict)
                            }
                        }
                    }, ptr)
                }
                for fontDict in collectedFonts {
                    inspectFontDictionary(fontDict, depth: 0)
                }
            }
        }

        // Catalog metadata & embedded files
        if let catalog = cgDoc.catalog {
            var metaStream: CGPDFStreamRef?
            if CGPDFDictionaryGetStream(catalog, "Metadata", &metaStream), let metaStream {
                recordStream(metaStream, into: &metadataBytes, count: &metadataCount)
            }

            var namesDict: CGPDFDictionaryRef?
            if CGPDFDictionaryGetDictionary(catalog, "Names", &namesDict), let namesDict {
                var embeddedFilesDict: CGPDFDictionaryRef?
                if CGPDFDictionaryGetDictionary(namesDict, "EmbeddedFiles", &embeddedFilesDict), let embeddedFilesDict {
                    func walkNameTree(_ node: CGPDFDictionaryRef, depth: Int) {
                        guard depth <= 6 else { return }
                        var namesArr: CGPDFArrayRef?
                        if CGPDFDictionaryGetArray(node, "Names", &namesArr), let namesArr {
                            let total = CGPDFArrayGetCount(namesArr)
                            var idx = 1
                            while idx < total {
                                var fileSpec: CGPDFDictionaryRef?
                                if CGPDFArrayGetDictionary(namesArr, idx, &fileSpec), let fileSpec {
                                    var efDict: CGPDFDictionaryRef?
                                    if CGPDFDictionaryGetDictionary(fileSpec, "EF", &efDict), let efDict {
                                        var stream: CGPDFStreamRef?
                                        if CGPDFDictionaryGetStream(efDict, "UF", &stream), let stream {
                                            recordStream(stream, into: &embeddedBytes, count: &embeddedCount)
                                        } else if CGPDFDictionaryGetStream(efDict, "F", &stream), let stream {
                                            recordStream(stream, into: &embeddedBytes, count: &embeddedCount)
                                        }
                                    }
                                }
                                idx += 2
                            }
                        }
                        var kids: CGPDFArrayRef?
                        if CGPDFDictionaryGetArray(node, "Kids", &kids), let kids {
                            let kCount = CGPDFArrayGetCount(kids)
                            for i in 0..<min(kCount, 64) {
                                var kidDict: CGPDFDictionaryRef?
                                if CGPDFArrayGetDictionary(kids, i, &kidDict), let kidDict {
                                    walkNameTree(kidDict, depth: depth + 1)
                                }
                            }
                        }
                    }
                    walkNameTree(embeddedFilesDict, depth: 0)
                }
            }
        }

        // Walk all pages inside autoreleasepool
        if pageCount > 0 {
            for pageNumber in 1...pageCount {
                if Task.isCancelled { break }
                autoreleasepool {
                    guard let page = cgDoc.page(at: pageNumber),
                          let pageDict = page.dictionary else { return }

                    var metaStream: CGPDFStreamRef?
                    if CGPDFDictionaryGetStream(pageDict, "Metadata", &metaStream), let metaStream {
                        recordStream(metaStream, into: &metadataBytes, count: &metadataCount)
                    }

                    var singleContent: CGPDFStreamRef?
                    if CGPDFDictionaryGetStream(pageDict, "Contents", &singleContent), let singleContent {
                        recordStream(singleContent, into: &vectorBytes, count: &vectorCount)
                    } else {
                        var contentArray: CGPDFArrayRef?
                        if CGPDFDictionaryGetArray(pageDict, "Contents", &contentArray), let contentArray {
                            let cCount = CGPDFArrayGetCount(contentArray)
                            for i in 0..<min(cCount, 256) {
                                var stream: CGPDFStreamRef?
                                if CGPDFArrayGetStream(contentArray, i, &stream), let stream {
                                    recordStream(stream, into: &vectorBytes, count: &vectorCount)
                                }
                            }
                        }
                    }

                    var resources: CGPDFDictionaryRef?
                    if CGPDFDictionaryGetDictionary(pageDict, "Resources", &resources), let resources {
                        inspectResources(resources, depth: 0)
                    }
                }
            }
        }

        let measuredSum = imageBytes + fontBytes + vectorBytes + metadataBytes + embeddedBytes
        let exceedsFileSize = measuredSum > fileSizeBytes
        let overheadBytes: Int64? = exceedsFileSize ? nil : max(0, fileSizeBytes - measuredSum)

        func share(_ bytes: Int64?) -> Double? {
            guard let bytes, fileSizeBytes > 0 else { return nil }
            return (Double(bytes) / Double(fileSizeBytes)) * 100.0
        }

        var categories: [PDFBloatCategoryBreakdown] = [
            PDFBloatCategoryBreakdown(kind: .images, measuredBytes: imageBytes, objectCount: imageCount, shareOfFilePercent: share(imageBytes), isEstimated: false),
            PDFBloatCategoryBreakdown(kind: .fonts, measuredBytes: fontBytes, objectCount: fontCount, shareOfFilePercent: share(fontBytes), isEstimated: false),
            PDFBloatCategoryBreakdown(kind: .vectors, measuredBytes: vectorBytes, objectCount: vectorCount, shareOfFilePercent: share(vectorBytes), isEstimated: false),
            PDFBloatCategoryBreakdown(kind: .metadata, measuredBytes: metadataBytes, objectCount: metadataCount, shareOfFilePercent: share(metadataBytes), isEstimated: false),
            PDFBloatCategoryBreakdown(kind: .embeddedFiles, measuredBytes: embeddedBytes, objectCount: embeddedCount, shareOfFilePercent: share(embeddedBytes), isEstimated: false),
            PDFBloatCategoryBreakdown(kind: .overheadAndUnaccounted, measuredBytes: overheadBytes, objectCount: 0, shareOfFilePercent: share(overheadBytes), isEstimated: false)
        ]
        // Keep order deterministic; drop empty zero categories except images & overhead for clean display.
        categories = categories.filter { item in
            item.kind == .images || item.kind == .overheadAndUnaccounted || (item.measuredBytes ?? 0) > 0 || item.objectCount > 0
        }

        let completeness: PDFBloatCompleteness
        if malformedStreamCount > 0 || exceedsFileSize {
            completeness = .incomplete
        } else if markers.hasObjStm || markers.hasXRefStream || markers.eofCount > 1 || isEncrypted {
            completeness = .partial
        } else {
            completeness = .complete
        }

        var notes: [String] = []
        if exceedsFileSize {
            notes.append(String(localized: "Measured stream /Length total exceeded physical file size; PDF may contain malformed /Length entries or overlapping objects. Totals are marked incomplete."))
        }
        if malformedStreamCount > 0 {
            notes.append(String(localized: "\(malformedStreamCount) stream(s) had missing or invalid /Length metadata and could not be measured without decompression."))
        }
        if markers.hasObjStm {
            notes.append(String(localized: "PDF uses compressed object streams (/ObjStm); internal object overhead cannot be fully separated without parsing compressed streams."))
        }
        if markers.hasXRefStream {
            notes.append(String(localized: "PDF uses cross-reference streams (/XRef); exact table overhead is grouped under PDF structure."))
        }
        if markers.eofCount > 1 {
            notes.append(String(localized: "Detected \(markers.eofCount) %%EOF markers (incremental updates present). Rewriting may reclaim superseded revisions."))
        }
        if embeddedCount > 0 {
            notes.append(String(localized: "PDF contains \(embeddedCount) embedded attachment(s); standard image compression does not remove attachments."))
        }

        // Heuristic savings estimate strictly separate from measured bytes
        let imageShare = Double(imageBytes) / Double(max(1, fileSizeBytes))
        let isAlreadyCompact = (fileSizeBytes < 200 * 1024) && imageShare < 0.25 && markers.eofCount <= 1 && metadataBytes < 16 * 1024
        if isAlreadyCompact {
            notes.append(String(localized: "This PDF already appears compact. Lossy compression may yield minimal savings or slightly increase file size."))
        }

        let estimatedSavingsRange: ClosedRange<Int64>?
        let estimatedSavingsPercentRange: ClosedRange<Int>?
        if exceedsFileSize {
            estimatedSavingsRange = nil
            estimatedSavingsPercentRange = nil
        } else {
            let imageReducibleFactor: ClosedRange<Double>
            if options.profile == .maximumQuality || options.imageCodec == .losslessFlate || options.strategy == .losslessCleanup {
                imageReducibleFactor = 0.0...0.10
            } else {
                let qualityScale = max(0.15, min(1.0, (options.targetDPI / 220.0) * options.imageQuality))
                let low = max(0.05, 0.25 * (1.0 - qualityScale))
                let high = min(0.75, 0.78 * (1.0 - qualityScale * 0.6))
                imageReducibleFactor = low...max(low + 0.05, high)
            }
            let metaReducible = options.stripMetadata ? metadataBytes : 0
            let revBonus = markers.eofCount > 1 ? Int64(Double(fileSizeBytes) * 0.05) : 0
            let lowBytes = max(0, Int64(Double(imageBytes) * imageReducibleFactor.lowerBound) + (metaReducible / 2))
            let highBytes = min(fileSizeBytes, Int64(Double(imageBytes) * imageReducibleFactor.upperBound) + metaReducible + revBonus)
            let safeHigh = max(lowBytes, highBytes)
            estimatedSavingsRange = lowBytes...safeHigh
            let lowPct = Int((Double(lowBytes) / Double(max(1, fileSizeBytes)) * 100.0).rounded())
            let highPct = Int((Double(safeHigh) / Double(max(1, fileSizeBytes)) * 100.0).rounded())
            estimatedSavingsPercentRange = lowPct...max(lowPct, highPct)
        }

        return PDFBloatAnalysisReport(
            sourceURL: url,
            fileSizeBytes: fileSizeBytes,
            pageCount: pageCount,
            completeness: completeness,
            categories: categories,
            totalMeasuredStreamBytes: measuredSum,
            estimatedSavingsBytesRange: estimatedSavingsRange,
            estimatedSavingsPercentRange: estimatedSavingsPercentRange,
            hasObjectStreams: markers.hasObjStm,
            hasXRefStreams: markers.hasXRefStream,
            eofMarkerCount: markers.eofCount,
            isEncrypted: isEncrypted,
            isLocked: false,
            isAlreadyCompact: isAlreadyCompact,
            malformedStreamCount: malformedStreamCount,
            embeddedFileCount: embeddedCount,
            notes: notes
        )
    }

    private struct RawPDFMarkers {
        let hasObjStm: Bool
        let hasXRefStream: Bool
        let eofCount: Int
        let hasEncryptMarker: Bool
    }

    private nonisolated static func scanBoundedPDFMarkers(at url: URL, fileSizeBytes: Int64) -> RawPDFMarkers {
        guard let handle = try? FileHandle(forReadingFrom: url) else {
            return RawPDFMarkers(hasObjStm: false, hasXRefStream: false, eofCount: 0, hasEncryptMarker: false)
        }
        defer { try? handle.close() }

        let maxScanBytes: Int64 = 4 * 1024 * 1024
        let chunkSize = 256 * 1024
        var windows: [(offset: UInt64, length: Int)] = []

        if fileSizeBytes <= maxScanBytes {
            windows.append((0, Int(fileSizeBytes)))
        } else {
            let headLen = Int(2 * 1024 * 1024)
            let tailLen = Int(2 * 1024 * 1024)
            windows.append((0, headLen))
            windows.append((UInt64(max(0, fileSizeBytes - Int64(tailLen))), tailLen))
        }

        var hasObjStm = false
        var hasXRefStream = false
        var hasEncrypt = false
        var eofCount = 0

        let objStmToken = Data("/ObjStm".utf8)
        let xrefToken = Data("/XRef".utf8)
        let encryptToken = Data("/Encrypt".utf8)
        let eofToken = Data("%%EOF".utf8)

        for window in windows {
            try? handle.seek(toOffset: window.offset)
            var remaining = window.length
            var overlap = Data()

            while remaining > 0 {
                let toRead = min(chunkSize, remaining)
                guard let chunk = try? handle.read(upToCount: toRead), !chunk.isEmpty else { break }
                remaining -= chunk.count
                var buffer = overlap
                buffer.append(chunk)

                if !hasObjStm, buffer.range(of: objStmToken) != nil { hasObjStm = true }
                if !hasXRefStream, buffer.range(of: xrefToken) != nil { hasXRefStream = true }
                if !hasEncrypt, buffer.range(of: encryptToken) != nil { hasEncrypt = true }

                var searchStart = buffer.startIndex
                while let found = buffer.range(of: eofToken, options: [], in: searchStart..<buffer.endIndex) {
                    eofCount += 1
                    searchStart = found.upperBound
                }

                // Retain trailing bytes so tokens spanning chunk boundaries are counted once.
                let overlapLen = min(16, chunk.count)
                overlap = chunk.suffix(overlapLen)
            }
        }

        return RawPDFMarkers(
            hasObjStm: hasObjStm,
            hasXRefStream: hasXRefStream,
            eofCount: eofCount,
            hasEncryptMarker: hasEncrypt
        )
    }

    static func compress(
        inputURL: URL,
        outputURL: URL,
        options: PDFCompressionOptions,
        progress: @Sendable (ConversionProgress) -> Void
    ) async throws -> PDFCompressionResultInfo {
        try Task.checkCancellation()

        guard FileManager.default.fileExists(atPath: inputURL.path) else {
            throw ConversionError.inputFileNotFound(inputURL)
        }
        guard !PDFPageManagementService.pathsReferToSameFile(inputURL, outputURL) else {
            throw ConversionError.invalidInput("Compression output cannot overwrite the source PDF.")
        }

        let originalSize = (try? FileManager.default.attributesOfItem(atPath: inputURL.path)[.size] as? Int64) ?? 0

        guard let doc = PDFDocument(url: inputURL) else {
            throw ConversionError.invalidInput("Unable to open PDF '\(inputURL.lastPathComponent)'.")
        }
        if doc.isLocked {
            if let pwd = options.password, !pwd.isEmpty {
                guard doc.unlock(withPassword: pwd) else {
                    throw ConversionError.invalidInput("Incorrect password for protected PDF '\(inputURL.lastPathComponent)'.")
                }
            } else {
                throw ConversionError.invalidInput("The PDF '\(inputURL.lastPathComponent)' is password-protected.")
            }
        }

        let pageCount = doc.pageCount
        guard pageCount > 0 else {
            throw ConversionError.invalidInput("The PDF contains no pages.")
        }

        let outputDir = outputURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: outputDir, withIntermediateDirectories: true)
        let tempOut = outputDir.appendingPathComponent(".LocalConvert-Compress-\(UUID().uuidString).pdf")
        defer { try? FileManager.default.removeItem(at: tempOut) }

        let preInspect = try? PDFDocumentInspector.inspect(url: inputURL, password: options.password)
        let preOutlinesCount = countOutlineItems(doc.outlineRoot)

        // Determine effective optimization tier
        enum EffectiveTier {
            case losslessCleanup
            case quartzOptimized
            case structurePreservingScreen
            case rasterizePages
        }

        let effectiveTier: EffectiveTier
        if options.profile == .maximumQuality || options.imageCodec == .losslessFlate || options.strategy == .losslessCleanup {
            effectiveTier = .losslessCleanup
        } else if options.profile == .webOptimized || options.strategy == .structurePreserving {
            effectiveTier = .structurePreservingScreen
        } else if options.strategy == .quartzOptimized {
            effectiveTier = .quartzOptimized
        } else {
            effectiveTier = .rasterizePages
        }

        var extraWarnings: [String] = []
        if effectiveTier == .quartzOptimized || effectiveTier == .rasterizePages {
            if (preInspect?.hasAcroForm ?? false) || (preInspect?.formFieldCount ?? 0) > 0 {
                extraWarnings.append(effectiveTier == .quartzOptimized
                    ? "Quartz vector optimization flattens interactive AcroForm fields; use Structure-Preserving (PDFKit) to retain editable widgets."
                    : "Rasterize Pages flattens interactive AcroForm fields into page pixels.")
            }
            if preInspect?.hasDigitalSignatures == true {
                extraWarnings.append("Source PDF contains digital signatures; rewriting or optimizing invalidates cryptographic signatures.")
            }
        } else if preInspect?.hasDigitalSignatures == true {
            extraWarnings.append("Source PDF contains digital signatures; modifying or rewriting invalidates cryptographic signatures.")
        }

        switch effectiveTier {
        case .losslessCleanup:
            progress(.determinate(0.35, message: "Rewriting PDF streams losslessly..."))
            if options.stripMetadata {
                doc.documentAttributes = [:]
            }
            guard doc.write(to: tempOut) else {
                throw ConversionError.engineExecutionFailed("Failed to write lossless optimized PDF.", underlyingError: nil)
            }

        case .structurePreservingScreen:
            progress(.determinate(0.35, message: "Optimizing embedded images while preserving structure & forms..."))
            if options.stripMetadata {
                doc.documentAttributes = [:]
            }
            let writeOpts: [PDFDocumentWriteOption: Any] = [
                .saveImagesAsJPEGOption: true,
                .optimizeImagesForScreenOption: true
            ]
            guard doc.write(to: tempOut, withOptions: writeOpts) else {
                throw ConversionError.engineExecutionFailed("Failed to write structure-preserving optimized PDF.", underlyingError: nil)
            }

        case .quartzOptimized:
            try performQuartzVectorPreservingPass(
                sourceDoc: doc,
                sourceURL: inputURL,
                tempOut: tempOut,
                options: options,
                progress: progress
            )

        case .rasterizePages:
            let targetDPI = max(72.0, min(300.0, options.targetDPI))
            let quality = max(0.15, min(1.0, options.imageQuality))
            let scale = CGFloat(targetDPI / 72.0)

            var dummyBox = CGRect(x: 0, y: 0, width: 612, height: 792)
            var auxInfo: [CFString: Any] = [:]
            if !options.stripMetadata, let attrs = doc.documentAttributes {
                if let t = attrs[PDFDocumentAttribute.titleAttribute] as? String { auxInfo[kCGPDFContextTitle] = t as CFString }
                if let a = attrs[PDFDocumentAttribute.authorAttribute] as? String { auxInfo[kCGPDFContextAuthor] = a as CFString }
            }

            guard let pdfCtx = CGContext(tempOut as CFURL, mediaBox: &dummyBox, auxInfo as CFDictionary) else {
                throw ConversionError.engineExecutionFailed("Failed to allocate PDF compression context.", underlyingError: nil)
            }

            let targetColorSpace: CGColorSpace = options.grayscale
                ? CGColorSpaceCreateDeviceGray()
                : CGColorSpaceCreateDeviceRGB()
            let bitmapInfo: UInt32 = options.grayscale
                ? CGImageAlphaInfo.none.rawValue
                : CGImageAlphaInfo.noneSkipLast.rawValue

            for idx in 0..<pageCount {
                try Task.checkCancellation()
                progress(.determinate(
                    Double(idx) / Double(pageCount),
                    message: "Rasterizing page \(idx + 1) of \(pageCount) at \(Int(targetDPI)) DPI..."
                ))

                autoreleasepool {
                    guard let page = doc.page(at: idx) else { return }
                    let uSize = PDFCoordinateGeometry.uprightSize(for: page)
                    let uBox = CGRect(origin: .zero, size: uSize)
                    var pageMediaBox = uBox
                    let pageInfo: [CFString: Any] = [
                        kCGPDFContextMediaBox: Data(bytes: &pageMediaBox, count: MemoryLayout<CGRect>.size) as CFData
                    ]

                    let pxW = max(1, Int((uSize.width * scale).rounded()))
                    let pxH = max(1, Int((uSize.height * scale).rounded()))
                    guard let bmpCtx = CGContext(
                        data: nil,
                        width: pxW,
                        height: pxH,
                        bitsPerComponent: 8,
                        bytesPerRow: 0,
                        space: targetColorSpace,
                        bitmapInfo: bitmapInfo
                    ) else {
                        return
                    }
                    bmpCtx.setFillColor(.white)
                    bmpCtx.fill(CGRect(x: 0, y: 0, width: pxW, height: pxH))
                    bmpCtx.saveGState()
                    bmpCtx.scaleBy(x: scale, y: scale)
                    page.draw(with: .cropBox, to: bmpCtx)
                    bmpCtx.restoreGState()

                    if let rendered = bmpCtx.makeImage(),
                       let encodedImage = reencodeRaster(rendered, codec: options.imageCodec, quality: quality) {
                        pdfCtx.beginPDFPage(pageInfo as CFDictionary)
                        pdfCtx.draw(encodedImage, in: uBox)
                        pdfCtx.endPDFPage()
                    }
                }
            }

            try Task.checkCancellation()
            pdfCtx.closePDF()
        }

        // Metadata / XMP deep cleanup & verification
        if options.stripMetadata {
            PDFMetadataProvider.stripEmbeddedXMPStreamsPreservingOffsets(at: tempOut)
        }

        // Independent integrity validation before moving to destination
        guard FileManager.default.fileExists(atPath: tempOut.path),
              let verifyDoc = PDFDocument(url: tempOut),
              verifyDoc.pageCount == pageCount else {
            throw ConversionError.engineExecutionFailed("Compressed PDF failed post-write integrity validation.", underlyingError: nil)
        }

        let rawCompressedSize = (try? FileManager.default.attributesOfItem(atPath: tempOut.path)[.size] as? Int64) ?? 0
        var keptOriginalDueToBloat = false

        if originalSize > 0 && rawCompressedSize > originalSize {
            if options.avoidBloatedOutput && !options.stripMetadata && !options.grayscale {
                try? FileManager.default.removeItem(at: tempOut)
                try FileManager.default.copyItem(at: inputURL, to: tempOut)
                keptOriginalDueToBloat = true
                extraWarnings.append(
                    String(
                        localized: "Compressed output (\(ByteCountFormatter.string(fromByteCount: rawCompressedSize, countStyle: .file))) was larger than the original (\(ByteCountFormatter.string(fromByteCount: originalSize, countStyle: .file))); preserved original PDF bytes to avoid file bloat."
                    )
                )
            } else {
                extraWarnings.append(
                    String(
                        localized: "Advisory: output size (\(ByteCountFormatter.string(fromByteCount: rawCompressedSize, countStyle: .file))) exceeded original (\(ByteCountFormatter.string(fromByteCount: originalSize, countStyle: .file))) because the source PDF is already compact."
                    )
                )
            }
        }

        _ = try OutputReservationCoordinator.moveOrReplaceTempFile(tempOut, to: outputURL, policy: .overwrite)

        let postInspect = try? PDFDocumentInspector.inspect(url: outputURL)
        let compressedSize = (try? FileManager.default.attributesOfItem(atPath: outputURL.path)[.size] as? Int64) ?? 0

        var metadataVerified = false
        var xmpNote: String? = nil
        if options.stripMetadata {
            let userKeys: [PDFDocumentAttribute] = [
                .titleAttribute, .authorAttribute, .subjectAttribute, .keywordsAttribute, .creatorAttribute
            ]
            let remainingUserAttrs: [Any] = userKeys.compactMap { key -> Any? in
                guard let val = verifyDoc.documentAttributes?[key] else { return nil }
                if let arr = val as? [String] {
                    return arr.isEmpty ? nil : arr
                }
                let s = String(describing: val).trimmingCharacters(in: .whitespacesAndNewlines)
                return s.isEmpty ? nil : s
            }
            let residualXMP = (postInspect?.xmpSummary != nil)
            if remainingUserAttrs.isEmpty && !residualXMP {
                metadataVerified = true
                xmpNote = "Verified: user document info metadata and catalog XMP metadata stream removed (PDFKit retains generator timestamps/Producer)."
            } else {
                metadataVerified = false
                xmpNote = residualXMP
                    ? "Notice: compressed XMP /ObjStm packet could not be byte-patched by PDFKit; user info attributes cleared."
                    : "Notice: some read-only creator attributes remain after PDFKit write."
            }
        }

        let preservesVectors = (effectiveTier != .rasterizePages)
        var preserved: [String] = []
        var discarded: [String] = []
        if preservesVectors {
            preserved.append("Vector Text & Typography")
            if (postInspect?.annotationCount ?? 0) > 0 { preserved.append("Links & Annotations") }
            if (postInspect?.formFieldCount ?? 0) > 0 { preserved.append("AcroForm Fields") }
            if countOutlineItems(verifyDoc.outlineRoot) > 0 { preserved.append("Bookmarks / Outlines") }
            if preInspect?.hasDigitalSignatures == true && (postInspect?.hasDigitalSignatures == false) {
                discarded.append("Digital Signatures (invalidated by rewrite)")
            }
            if effectiveTier == .quartzOptimized && (preInspect?.formFieldCount ?? 0) > 0 {
                discarded.append("AcroForm Fields (flattened by Quartz pass)")
            }
        } else {
            if !(doc.string ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                discarded.append("Selectable Vector Text")
            }
            if (preInspect?.annotationCount ?? 0) > 0 { discarded.append("Links & Annotations (\(preInspect!.annotationCount))") }
            if (preInspect?.formFieldCount ?? 0) > 0 { discarded.append("AcroForm Fields (\(preInspect!.formFieldCount))") }
            if preOutlinesCount > 0 { discarded.append("Bookmarks / Outlines (\(preOutlinesCount))") }
            if preInspect?.hasDigitalSignatures == true { discarded.append("Digital Signatures") }
            if preInspect?.hasStructureTree == true { discarded.append("Accessibility StructTree") }
            if preInspect?.hasEmbeddedFiles == true { discarded.append("Embedded Files") }
        }

        let isLinearized = postInspect?.isLinearized ?? false
        let linNote = isLinearized
            ? "Linearized Fast Web View dictionary detected."
            : "Not byte-range linearized (macOS PDFKit does not write /Linearized hint tables)."

        let tradeOff: String
        switch effectiveTier {
        case .losslessCleanup:
            tradeOff = "Lossless structure rewrite; vector typography, images, and forms preserved without lossy re-encoding."
        case .quartzOptimized:
            tradeOff = "Vector-preserving Quartz optimization (\(Int(options.targetDPI)) DPI, \(Int(options.imageQuality * 100))% JPEG); vector text, outlines, and markup kept."
        case .structurePreservingScreen:
            tradeOff = "Structure-preserving screen image optimization (JPEG); vector typography, links, outlines, and forms kept."
        case .rasterizePages:
            tradeOff = "Rasterized pages at \(Int(options.targetDPI)) DPI (\(options.grayscale ? "Grayscale, " : "")\(options.imageCodec.rawValue), \(Int(options.imageQuality * 100))%). Vector text and interactive layers flattened."
        }

        let fontNote = "Font streams kept intact (\(postInspect?.fonts.count ?? 0) font descriptor(s)); native macOS PDFKit/Quartz does not perform glyph-level font subsetting."

        progress(.determinate(1.0, message: "Optimization Complete"))
        return PDFCompressionResultInfo(
            outputURL: outputURL,
            originalBytes: originalSize,
            compressedBytes: compressedSize,
            wasLossyApplied: (effectiveTier != .losslessCleanup),
            validatedReadable: true,
            pageCount: pageCount,
            tradeOffNote: tradeOff,
            preservedStructures: preserved,
            discardedStructures: discarded,
            isLinearized: isLinearized,
            linearizationNote: linNote,
            metadataStrippedVerified: metadataVerified,
            xmpVerificationNote: xmpNote,
            preImageCount: preInspect?.images.count ?? 0,
            postImageCount: postInspect?.images.count ?? 0,
            fontCount: postInspect?.fonts.count ?? 0,
            fontNote: fontNote,
            warnings: extraWarnings,
            rawCompressedBytes: rawCompressedSize,
            keptOriginalDueToBloat: keptOriginalDueToBloat
        )
    }

    private static func performQuartzVectorPreservingPass(
        sourceDoc: PDFDocument,
        sourceURL: URL,
        tempOut: URL,
        options: PDFCompressionOptions,
        progress: @Sendable (ConversionProgress) -> Void
    ) throws {
        let intermediateURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("LocalConvert-QuartzPass-\(UUID().uuidString).pdf")
        defer { try? FileManager.default.removeItem(at: intermediateURL) }

        let targetDPI = max(72, min(300, Int(options.targetDPI.rounded())))
        let quality = max(0.15, min(0.98, options.imageQuality))
        let filterProps: [String: Any] = [
            "FilterType": 1,
            "Name": "LocalConvert-PDFOptimize",
            "Domains": ["Applications": true, "Printing": true],
            "FilterData": [
                "ColorSettings": [
                    "ImageSettings": [
                        "Compression Quality": NSNumber(value: quality),
                        "ImageCompression": "ImageJPEGCompress",
                        "ImageScaleSettings": [
                            "ImageResolution": NSNumber(value: targetDPI),
                            "ImageScaleInterpolate": NSNumber(value: 1),
                            "ImageSizeMax": NSNumber(value: 4096),
                            "ImageSizeMin": NSNumber(value: 0)
                        ]
                    ]
                ]
            ]
        ]

        var dummyBox = CGRect(x: 0, y: 0, width: 612, height: 792)
        var auxInfo: [CFString: Any] = [:]
        if !options.stripMetadata, let attrs = sourceDoc.documentAttributes {
            if let t = attrs[PDFDocumentAttribute.titleAttribute] as? String { auxInfo[kCGPDFContextTitle] = t as CFString }
            if let a = attrs[PDFDocumentAttribute.authorAttribute] as? String { auxInfo[kCGPDFContextAuthor] = a as CFString }
            if let s = attrs[PDFDocumentAttribute.subjectAttribute] as? String { auxInfo[kCGPDFContextSubject] = s as CFString }
            if let c = attrs[PDFDocumentAttribute.creatorAttribute] as? String { auxInfo[kCGPDFContextCreator] = c as CFString }
        }

        guard let pdfCtx = CGContext(intermediateURL as CFURL, mediaBox: &dummyBox, auxInfo as CFDictionary) else {
            throw ConversionError.engineExecutionFailed("Failed to create Quartz optimization context.", underlyingError: nil)
        }
        if let qFilter = QuartzFilter(properties: filterProps) {
            _ = qFilter.apply(to: pdfCtx)
        }

        let pageCount = sourceDoc.pageCount
        // Snapshot non-widget annotations before drawing clean copies (in case PDFPage.copy shares any state).
        var savedAnnotationsByPage: [[PDFAnnotation]] = Array(repeating: [], count: pageCount)
        for idx in 0..<pageCount {
            guard let page = sourceDoc.page(at: idx) else { continue }
            savedAnnotationsByPage[idx] = page.annotations.filter { ann in
                let rawType = (ann.type ?? "").replacingOccurrences(of: "/", with: "")
                return rawType != "Widget" && rawType != "Popup"
            }
        }

        for idx in 0..<pageCount {
            try Task.checkCancellation()
            progress(.determinate(
                Double(idx) / Double(max(1, pageCount)) * 0.85,
                message: "Optimizing page \(idx + 1) of \(pageCount) at \(targetDPI) DPI..."
            ))

            autoreleasepool {
                guard let page = sourceDoc.page(at: idx) else { return }
                let uSize = PDFCoordinateGeometry.uprightSize(for: page)
                var uBox = CGRect(origin: .zero, size: uSize)
                let pageInfo: [CFString: Any] = [
                    kCGPDFContextMediaBox: Data(bytes: &uBox, count: MemoryLayout<CGRect>.size) as CFData
                ]

                // Draw a copy without non-widget annotations so editable markup/links are restored cleanly without doubling
                pdfCtx.beginPDFPage(pageInfo as CFDictionary)
                if let cleanPage = page.copy() as? PDFPage {
                    for ann in cleanPage.annotations {
                        let rawType = (ann.type ?? "").replacingOccurrences(of: "/", with: "")
                        if rawType != "Widget" {
                            cleanPage.removeAnnotation(ann)
                        }
                    }
                    cleanPage.draw(with: .cropBox, to: pdfCtx)
                } else {
                    page.draw(with: .cropBox, to: pdfCtx)
                }
                pdfCtx.endPDFPage()
            }
        }
        pdfCtx.closePDF()

        try Task.checkCancellation()
        progress(.determinate(0.90, message: "Restoring outlines and interactive links..."))

        guard let quartzDoc = PDFDocument(url: intermediateURL), quartzDoc.pageCount == pageCount else {
            throw ConversionError.engineExecutionFailed("Quartz optimization pass produced an unreadable intermediate PDF.", underlyingError: nil)
        }

        let targetDoc = PDFDocument()
        var targetPageBySourceKey: [PDFOutlineRemapper.RemapKey: PDFPage] = [:]
        var copiedPagesByIndex: [Int: PDFPage] = [:]

        for idx in 0..<pageCount {
            guard let qPage = quartzDoc.page(at: idx),
                  let copied = qPage.copy() as? PDFPage else { continue }
            targetDoc.insert(copied, at: idx)
            let insertedPage = targetDoc.page(at: idx) ?? copied
            targetPageBySourceKey[PDFOutlineRemapper.RemapKey(url: sourceURL, pageIndex: idx)] = insertedPage
            copiedPagesByIndex[idx] = insertedPage
        }

        // Restore non-widget annotations (markup + clickable Link annotations) mapped cleanly to upright coordinates
        for idx in 0..<pageCount {
            guard let srcPage = sourceDoc.page(at: idx),
                  let dstPage = targetDoc.page(at: idx) ?? copiedPagesByIndex[idx] else { continue }
            let dstSize = PDFCoordinateGeometry.uprightSize(for: dstPage)
            for ann in savedAnnotationsByPage[idx] {
                let rawType = (ann.type ?? "").replacingOccurrences(of: "/", with: "")

                var targetBounds = ann.bounds
                if PDFCoordinateGeometry.normalizedRotation(srcPage.rotation) != 0 ||
                    PDFCoordinateGeometry.effectiveDisplayBox(for: srcPage).origin != .zero {
                    let n1 = PDFCoordinateGeometry.rawPagePointToUprightNormalized(CGPoint(x: ann.bounds.minX, y: ann.bounds.minY), on: srcPage)
                    let n2 = PDFCoordinateGeometry.rawPagePointToUprightNormalized(CGPoint(x: ann.bounds.maxX, y: ann.bounds.maxY), on: srcPage)
                    let vx1 = min(n1.x, n2.x) * dstSize.width
                    let vx2 = max(n1.x, n2.x) * dstSize.width
                    let vy1 = (1.0 - max(n1.y, n2.y)) * dstSize.height
                    let vy2 = (1.0 - min(n1.y, n2.y)) * dstSize.height
                    targetBounds = CGRect(x: vx1, y: vy1, width: max(4, vx2 - vx1), height: max(4, vy2 - vy1))
                }

                if rawType == "Link" {
                    let restoredLink = PDFAnnotation(bounds: targetBounds, forType: .link, withProperties: nil)
                    if let url = ann.url {
                        restoredLink.url = url
                    } else if let dest = ann.destination, let destPage = dest.page {
                        let destIdx = sourceDoc.index(for: destPage)
                        if destIdx >= 0, let mappedDestPage = targetDoc.page(at: destIdx) ?? copiedPagesByIndex[destIdx] {
                            restoredLink.destination = PDFDestination(page: mappedDestPage, at: dest.point)
                        }
                    } else if let act = ann.action {
                        restoredLink.action = act
                    }
                    dstPage.addAnnotation(restoredLink)
                } else if let cloned = ann.copy() as? PDFAnnotation {
                    cloned.bounds = targetBounds
                    dstPage.addAnnotation(cloned)
                }
            }
        }

        let outlineRes = PDFOutlineRemapper.remapOutlines(
            sources: [(url: sourceURL, document: sourceDoc)],
            targetPageLookup: targetPageBySourceKey,
            into: targetDoc
        )
        if let root = outlineRes.outlineRoot {
            targetDoc.outlineRoot = root
        }

        if options.stripMetadata {
            targetDoc.documentAttributes = [:]
        } else if let attrs = sourceDoc.documentAttributes {
            targetDoc.documentAttributes = attrs
        }

        guard targetDoc.write(to: tempOut) else {
            throw ConversionError.engineExecutionFailed("Failed to finalize Quartz-optimized PDF.", underlyingError: nil)
        }
    }

    private static func countOutlineItems(_ node: PDFOutline?) -> Int {
        guard let node else { return 0 }
        var total = (node.label?.isEmpty == false) ? 1 : 0
        for i in 0..<node.numberOfChildren {
            total += countOutlineItems(node.child(at: i))
        }
        return total
    }

    private static func reencodeRaster(_ cgImage: CGImage, codec: PDFImageCompressionCodec, quality: Double) -> CGImage? {
        if codec == .losslessFlate {
            return cgImage
        }
        let typeID: CFString = (codec == .jpeg2000)
            ? ("public.jpeg-2000" as CFString)
            : (UTType.jpeg.identifier as CFString)
        let mutableData = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(mutableData, typeID, 1, nil) else {
            return cgImage
        }
        let props: [CFString: Any] = [
            kCGImageDestinationLossyCompressionQuality: quality as CFNumber
        ]
        CGImageDestinationAddImage(dest, cgImage, props as CFDictionary)
        guard CGImageDestinationFinalize(dest) else {
            return cgImage
        }
        if codec == .jpeg,
           let provider = CGDataProvider(data: mutableData as CFData),
           let directJPEG = CGImage(jpegDataProviderSource: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent) {
            return directJPEG
        }
        guard let src = CGImageSourceCreateWithData(mutableData, nil),
              let decoded = CGImageSourceCreateImageAtIndex(src, 0, nil) else {
            return cgImage
        }
        return decoded
    }
}
