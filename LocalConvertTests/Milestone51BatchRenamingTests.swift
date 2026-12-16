import XCTest
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
@testable import LocalConvert

final class Milestone51BatchRenamingTests: XCTestCase {

    private var sandbox: TestSandbox!

    override func setUp() async throws {
        continueAfterFailure = false
        sandbox = try TestSandbox(runID: "M51-Phase1-BatchRename-\(UUID().uuidString)")
        OutputReservationCoordinator.clearReservedOutputURLs()
    }

    override func tearDown() async throws {
        OutputReservationCoordinator.clearReservedOutputURLs()
        if let sandbox {
            if case .failure(let error) = sandbox.cleanup() {
                XCTFail("TestSandbox cleanup failed: \(error.localizedDescription)")
            }
        }
        sandbox = nil
    }

    private func makeFile(named name: String, contents: String = "sample") throws -> URL {
        let url = sandbox.documentsURL.appendingPathComponent(name)
        try Data(contents.utf8).write(to: url)
        return url
    }

    private func makePNG(named name: String, width: Int, height: Int) throws -> URL {
        let url = sandbox.documentsURL.appendingPathComponent(name)
        let cs = CGColorSpaceCreateDeviceRGB()
        var pixels = [UInt8](repeating: 140, count: width * height * 4)
        for idx in stride(from: 3, to: pixels.count, by: 4) { pixels[idx] = 255 }
        guard let ctx = CGContext(
            data: &pixels,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: cs,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ),
        let image = ctx.makeImage(),
        let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else {
            throw NSError(domain: "M51Phase1", code: 1)
        }
        CGImageDestinationAddImage(dest, image, nil)
        XCTAssertTrue(CGImageDestinationFinalize(dest))
        return url
    }

    // MARK: - 1. Token Expansion & Graceful Missing-Metadata Collapse

    func testTemplateTokenExpansionWithMetadataAndGracefulMissingCollapse() throws {
        let fixedDate = Date(timeIntervalSince1970: 1_765_843_200) // 2025-12-16 UTC
        let utc = TimeZone(secondsFromGMT: 0)!
        let imgURL = try makePNG(named: "track_demo.png", width: 320, height: 180)

        let fullMeta = FilenameTemplateMetadata(
            artist: "Ada Lovelace",
            title: "Analytical Engine",
            album: "Notes 1843",
            width: 320,
            height: 180
        )

        let expandedFull = OutputManager.expandFilenameTemplate(
            "{artist} - {album} - {title}_{width}x{height}_{preset}_{date}_{index}",
            inputURL: imgURL,
            outputFormat: .webp,
            date: fixedDate,
            timeZone: utc,
            presetName: "Web Fast",
            index: 7,
            indexPaddingDigits: 3,
            metadata: fullMeta
        )
        XCTAssertEqual(expandedFull, "Ada Lovelace - Notes 1843 - Analytical Engine_320x180_Web Fast_2025-12-16_007.webp")

        // Missing leading {artist}: must collapse cleanly with NO leading " - " or "- "
        let missingArtist = OutputManager.expandFilenameTemplate(
            "{artist} - {title}",
            inputURL: imgURL,
            outputFormat: .mp3,
            date: fixedDate,
            timeZone: utc,
            metadata: FilenameTemplateMetadata(artist: nil, title: "Solo Piece")
        )
        XCTAssertEqual(missingArtist, "Solo Piece.mp3")

        // Missing middle {album}: must collapse cleanly without duplicate separators
        let missingMiddle = OutputManager.expandFilenameTemplate(
            "{artist} - {album} - {title}",
            inputURL: imgURL,
            outputFormat: .mp3,
            date: fixedDate,
            timeZone: utc,
            metadata: FilenameTemplateMetadata(artist: "Bach", title: "Partita")
        )
        XCTAssertEqual(missingMiddle, "Bach - Partita.mp3")

        // All metadata tokens missing: falls back safely to sanitized source basename
        let allMissing = OutputManager.expandFilenameTemplate(
            "{artist} - {album} - {title}",
            inputURL: imgURL,
            outputFormat: .mp3,
            date: fixedDate,
            timeZone: utc,
            metadata: .empty
        )
        XCTAssertEqual(allMissing, "track_demo.mp3")

        // Lightweight metadata resolves real PNG dimensions automatically
        let autoMeta = OutputManager.resolveLightweightMetadata(for: imgURL)
        XCTAssertEqual(autoMeta.width, 320)
        XCTAssertEqual(autoMeta.height, 180)
    }

    // MARK: - 2. Regex Find/Replace, Invalid-Regex Handling & Strict Sanitization

    func testRegexFindReplaceInvalidRegexAndFilenameSanitization255ByteLimit() throws {
        let f1 = try makeFile(named: "IMG_2025_001_raw.png")
        let f2 = try makeFile(named: "IMG_2025_002_raw.png")

        // Valid regex capture replacement + template zero-padded index
        var regexRules = BatchRenameRules.default
        regexRules.useRegex = true
        regexRules.findText = "^IMG_(\\d{4})_(\\d+)_raw$"
        regexRules.replaceText = "Photo-$1-$2"
        regexRules.template = "{name}_{index}"
        regexRules.startIndex = 5
        regexRules.paddingDigits = 4

        let plan = BatchFileRenamerEngine.preview(urls: [f1, f2], rules: regexRules)
        XCTAssertFalse(plan.hasConflicts)
        XCTAssertEqual(plan.rows.map(\.afterName), ["Photo-2025-001_0005.png", "Photo-2025-002_0006.png"])

        // Invalid regex must report structured conflict and NEVER crash
        var badRegexRules = BatchRenameRules.default
        badRegexRules.useRegex = true
        badRegexRules.findText = "[unclosed(group"
        let badPlan = BatchFileRenamerEngine.preview(urls: [f1], rules: badRegexRules)
        XCTAssertTrue(badPlan.hasConflicts)
        if case .conflict(.invalidRegex(let msg)) = badPlan.rows.first?.status {
            XCTAssertFalse(msg.isEmpty)
        } else {
            XCTFail("Expected invalidRegex conflict, got \(String(describing: badPlan.rows.first?.status))")
        }
        XCTAssertThrowsError(try BatchFileRenamerEngine.apply(plan: badPlan))

        // Path separators (/ : \), NUL/control chars, .. traversal, leading dots, and >255-byte UTF-8 clamping
        var hostileRules = BatchRenameRules.default
        hostileRules.template = "{name}"
        hostileRules.prefix = "../a/b:c\0\n\t."
        hostileRules.suffix = ".." + String(repeating: "ü", count: 160) // 320 UTF-8 bytes
        let hostilePlan = BatchFileRenamerEngine.preview(urls: [f1], rules: hostileRules)
        XCTAssertFalse(hostilePlan.hasConflicts)
        let after = try XCTUnwrap(hostilePlan.rows.first?.afterName)
        XCTAssertFalse(after.contains("/"))
        XCTAssertFalse(after.contains(":"))
        XCTAssertFalse(after.contains("\\"))
        XCTAssertFalse(after.contains(".."))
        XCTAssertFalse(after.hasPrefix("."))
        XCTAssertTrue(after.hasSuffix(".png"), "Extension must be preserved after UTF-8 clamping")
        XCTAssertLessThanOrEqual(after.utf8.count, 255)
    }

    // MARK: - 3. Collision Detection, Auto-Disambiguation & Atomic Non-Overwriting Execution

    func testBatchAndDiskCollisionsAutoDisambiguateAndAtomicUndo() throws {
        let a = try makeFile(named: "alpha.txt", contents: "A")
        let b = try makeFile(named: "beta.txt", contents: "B")
        let existing = try makeFile(named: "target.txt", contents: "EXISTING_DO_NOT_OVERWRITE")

        // Default autoDisambiguate == false flags both batch and disk collisions
        var conflictRules = BatchRenameRules.default
        conflictRules.template = "target"
        let conflictPlan = BatchFileRenamerEngine.preview(urls: [a, b], rules: conflictRules)
        XCTAssertTrue(conflictPlan.hasConflicts)
        XCTAssertThrowsError(try BatchFileRenamerEngine.apply(plan: conflictPlan))

        // With autoDisambiguate == true, both resolve deterministically (_1, _2) without touching target.txt
        conflictRules.autoDisambiguate = true
        let resolvedPlan = BatchFileRenamerEngine.preview(urls: [a, b], rules: conflictRules)
        XCTAssertFalse(resolvedPlan.hasConflicts)
        XCTAssertEqual(resolvedPlan.rows.map(\.afterName), ["target_1.txt", "target_2.txt"])

        let journal = try BatchFileRenamerEngine.apply(plan: resolvedPlan)
        XCTAssertEqual(journal.appliedMoves.count, 2)
        XCTAssertEqual(try String(contentsOf: existing, encoding: .utf8), "EXISTING_DO_NOT_OVERWRITE")
        XCTAssertEqual(try String(contentsOf: sandbox.documentsURL.appendingPathComponent("target_1.txt"), encoding: .utf8), "A")
        XCTAssertEqual(try String(contentsOf: sandbox.documentsURL.appendingPathComponent("target_2.txt"), encoding: .utf8), "B")

        // Undo restores exact original filenames
        try journal.undo()
        XCTAssertTrue(FileManager.default.fileExists(atPath: a.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: b.path))
        XCTAssertEqual(try String(contentsOf: existing, encoding: .utf8), "EXISTING_DO_NOT_OVERWRITE")
    }

    // MARK: - 4. Strict Codable Contract (Safe Defaults on Missing Legacy Keys, Reject Corrupted Types)

    func testBatchRenameRulesStrictCodableContract() throws {
        let legacyJSON = """
        {
            "findText": "old",
            "replaceText": "new",
            "isCaseSensitive": false,
            "prefix": "",
            "suffix": "",
            "includeNumbering": false,
            "startIndex": 1,
            "step": 1,
            "paddingDigits": 3,
            "numberingSeparator": "_",
            "dateSource": "None",
            "datePlacement": "Suffix",
            "dateFormat": "yyyy-MM-dd",
            "caseTransform": "Original Case",
            "preserveExtension": true
        }
        """.data(using: .utf8)!

        let decoded = try JSONDecoder().decode(BatchRenameRules.self, from: legacyJSON)
        XCTAssertNil(decoded.template)
        XCTAssertFalse(decoded.useRegex)
        XCTAssertFalse(decoded.autoDisambiguate)

        // Wrong-type value must throw DecodingError rather than silently coercing
        let corruptedJSON = """
        {
            "findText": "",
            "replaceText": "",
            "isCaseSensitive": false,
            "useRegex": "not_a_boolean",
            "prefix": "",
            "suffix": "",
            "includeNumbering": false,
            "startIndex": 1,
            "step": 1,
            "paddingDigits": 3,
            "numberingSeparator": "_",
            "dateSource": "None",
            "datePlacement": "Suffix",
            "dateFormat": "yyyy-MM-dd",
            "caseTransform": "Original Case",
            "preserveExtension": true
        }
        """.data(using: .utf8)!

        XCTAssertThrowsError(try JSONDecoder().decode(BatchRenameRules.self, from: corruptedJSON))
    }

    // MARK: - 5. Concurrency-Safe Atomic {index} & Output Reservation (Binding Safeguard #3)

    func testAtomicTemplateIndexReservationConcurrencyFailureIsolationRetryAndRerun() async throws {
        let inputs = try (0..<12).map { idx in
            try makeFile(named: "clip_\(idx).png", contents: "img-\(idx)")
        }
        let scope = "m51-batch-\(UUID().uuidString)"
        let outDir = sandbox.outputsURL

        // 1. Concurrent reservations allocate strictly unique monotonic indices & unique URLs
        let reservations: [(url: URL, index: Int)] = try await withThrowingTaskGroup(of: (URL, Int).self) { group in
            for url in inputs {
                group.addTask {
                    let res = try OutputReservationCoordinator.reserveTemplateOutputURL(
                        for: url,
                        format: .jpg,
                        in: outDir,
                        template: "export_{index}",
                        batchScopeKey: scope,
                        startIndex: 1,
                        indexPaddingDigits: 3
                    )
                    return (res.url, res.allocatedIndex ?? -1)
                }
            }
            var collected: [(URL, Int)] = []
            for try await item in group {
                collected.append(item)
            }
            return collected
        }

        let indices = Set(reservations.map(\.index))
        let paths = Set(reservations.map { $0.url.standardizedFileURL.path })
        XCTAssertEqual(indices, Set(1...12))
        XCTAssertEqual(paths.count, 12)

        // 2. Failed job releases its URL — its index MUST NOT be reallocated to another active job
        let failedItem = reservations[0]
        OutputReservationCoordinator.releaseReservedOutputURL(failedItem.url)

        let nextJob = try OutputReservationCoordinator.reserveTemplateOutputURL(
            for: inputs[0],
            format: .jpg,
            in: outDir,
            template: "export_{index}",
            batchScopeKey: scope,
            startIndex: 1,
            indexPaddingDigits: 3
        )
        XCTAssertEqual(nextJob.allocatedIndex, 13, "Failed job index must never be recycled to another active job")
        XCTAssertEqual(nextJob.url.lastPathComponent, "export_013.jpg")

        // Write one existing file to disk and verify retry / batch re-run never silently overwrites it
        for res in reservations {
            OutputReservationCoordinator.releaseReservedOutputURL(res.url)
        }
        OutputReservationCoordinator.releaseReservedOutputURL(nextJob.url)

        let existingOnDisk = outDir.appendingPathComponent("export_001.jpg")
        try Data("PRESERVE_ME".utf8).write(to: existingOnDisk)

        // Re-running the same batch after resetting scope starts deterministically at 001,
        // detects existing export_001.jpg on disk, and allocates a collision-safe unique name without overwriting.
        OutputReservationCoordinator.resetBatchIndexCounter(forScope: scope)
        let rerunFirst = try OutputReservationCoordinator.reserveTemplateOutputURL(
            for: inputs[0],
            format: .jpg,
            in: outDir,
            template: "export_{index}",
            batchScopeKey: scope,
            startIndex: 1,
            indexPaddingDigits: 3
        )
        defer { OutputReservationCoordinator.releaseReservedOutputURL(rerunFirst.url) }
        XCTAssertEqual(rerunFirst.allocatedIndex, 1)
        XCTAssertNotEqual(rerunFirst.url.standardizedFileURL, existingOnDisk.standardizedFileURL)
        XCTAssertEqual(try String(contentsOf: existingOnDisk, encoding: .utf8), "PRESERVE_ME")
    }
}
