import AppKit
import CoreGraphics
import CryptoKit
import PDFKit
import SwiftUI
import XCTest
@testable import LocalConvert

final class Milestone53DiagnosticsOfficePDFTests: XCTestCase {

    private var tempDir: URL!

    override func setUpWithError() throws {
        try super.setUpWithError()
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("LocalConvert-M53-Tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let tempDir {
            try? FileManager.default.removeItem(at: tempDir)
        }
        try super.tearDownWithError()
    }

    // MARK: - 1. AppVersionInfo & AsyncProcessRunner.awaitExit(onLaunch:)

    func testAppVersionInfoPrefersBundleAndFallsBackOnMissingOrPlaceholder() {
        let valid = AppVersionInfo.resolve(from: [
            "CFBundleShortVersionString": " 2.4.0 ",
            "CFBundleVersion": " 12 "
        ])
        XCTAssertEqual(valid.marketingVersion, "2.4.0")
        XCTAssertEqual(valid.buildVersion, "12")
        XCTAssertEqual(valid.displayVersionString, "2.4.0 (Build 12)")

        let missing = AppVersionInfo.resolve(from: [:])
        XCTAssertEqual(missing.marketingVersion, "2.4.0")
        XCTAssertEqual(missing.buildVersion, "8")

        let placeholder = AppVersionInfo.resolve(from: [
            "CFBundleShortVersionString": "$(MARKETING_VERSION)",
            "CFBundleVersion": "$(CURRENT_PROJECT_VERSION)"
        ])
        XCTAssertEqual(placeholder.marketingVersion, "2.4.0")
        XCTAssertEqual(placeholder.buildVersion, "8")
    }

    func testAsyncProcessRunnerAwaitExitOnLaunchFiresOnceAndNotOnFailure() async throws {
        final class CounterBox: @unchecked Sendable {
            private let lock = NSLock()
            private var pids: [pid_t] = []
            func append(_ pid: pid_t) {
                lock.lock()
                pids.append(pid)
                lock.unlock()
            }
            func snapshot() -> [pid_t] {
                lock.lock()
                defer { lock.unlock() }
                return pids
            }
        }

        // 1. Valid process: onLaunch fires exact once with pid > 0
        let box = CounterBox()
        let okProcess = Process()
        okProcess.executableURL = URL(fileURLWithPath: "/usr/bin/true")
        try await AsyncProcessRunner.awaitExit(of: okProcess, timeout: 5.0, onLaunch: { pid in
            box.append(pid)
        })
        let observed = box.snapshot()
        XCTAssertEqual(observed.count, 1)
        XCTAssertGreaterThan(observed[0], 0)

        // 2. Omitted onLaunch keeps existing behavior
        let okNoObserver = Process()
        okNoObserver.executableURL = URL(fileURLWithPath: "/usr/bin/true")
        try await AsyncProcessRunner.awaitExit(of: okNoObserver, timeout: 5.0)
        XCTAssertEqual(okNoObserver.terminationStatus, 0)

        // 3. Launch failure: onLaunch must NOT fire
        let failBox = CounterBox()
        let badProcess = Process()
        badProcess.executableURL = URL(fileURLWithPath: "/nonexistent/localconvert_m53_missing_binary")
        do {
            try await AsyncProcessRunner.awaitExit(of: badProcess, timeout: 5.0, onLaunch: { pid in
                failBox.append(pid)
            })
            XCTFail("Expected launch error for nonexistent executable")
        } catch {
            XCTAssertTrue(failBox.snapshot().isEmpty, "onLaunch must not fire on launch failure")
        }
    }

    // MARK: - 2. Feature #9 — Redacted Queue Diagnostic Bundle

    @MainActor
    func testRedactedQueueDiagnosticBundleCanaryAuditAndSaltUnlinkability() throws {
        let canaryUser = "canaryuser9876"
        let canaryFullName = "Canary Secretperson"
        let canaryHost = "canary-host-42.local"
        let canaryCustomPath = "/Volumes/CanaryVault/SecretProjectX"
        let canaryPassword = "SuperSecretPDFPwd99!"
        let canaryAPIKey = "sk-canary1234567890abcdef"
        let canaryBearer = "eyJhbGciOiJIUzI1NiJ9.canarytokenxyz"
        let canaryEmail = "canary.person@example.org"
        let canaryFilename = "tax_canary_2026_private.pdf"
        let canaryAuthor = "CanaryMetaAuthor"
        let canaryQuerySecret = "querysecret9988"

        let logsDir = tempDir.appendingPathComponent("logs", isDirectory: true)
        try FileManager.default.createDirectory(at: logsDir, withIntermediateDirectories: true)
        // Intentionally embed canary username in log filename to verify ZIP entry names are scrubbed!
        let canaryLogURL = logsDir.appendingPathComponent("\(canaryUser)-debug.log")
        let logText = """
        Opening /Users/\(canaryUser)/Documents/\(canaryFilename)
        Custom dir: \(canaryCustomPath)
        Escaped: \\/Users\\/\(canaryUser)\\/Docs\\/\(canaryFilename)
        Host: \(canaryHost) FullName: \(canaryFullName)
        URL: https://example.test/api?token=\(canaryQuerySecret)&x=1
        Authorization: Bearer \(canaryBearer)
        pdf_password=\(canaryPassword)
        api_key=\(canaryAPIKey)
        Contact: \(canaryEmail)
        Author: \(canaryAuthor)
        latitude: 41.0082
        """
        try logText.write(to: canaryLogURL, atomically: true, encoding: .utf8)

        let jobID = UUID()
        let snapshot = QueueDiagnosticInputSnapshot(
            capturedAt: Date(),
            pendingCount: 1,
            activeJobCount: 1,
            completedCount: 2,
            failedCount: 1,
            cancelledCount: 0,
            totalCount: 4,
            isEnergyThrottled: false,
            effectiveWorkerLimit: 2,
            isPreventingSystemSleep: false,
            isSuppressingAutomaticTermination: false,
            pendingSleepCountdownSeconds: nil,
            jobs: [
                QueueDiagnosticJobSnapshot(
                    jobID: jobID.uuidString,
                    inputFormat: "pdf",
                    outputFormat: "docx",
                    source: "manual",
                    statusTitle: "Failed",
                    pipelineStage: "failed",
                    stageHistory: ["queued", "failed"],
                    inputFilenames: [canaryFilename],
                    createdAt: Date(),
                    startedAt: Date(),
                    completedAt: Date(),
                    presetName: "Preset for \(canaryUser)",
                    watchFolderRuleID: nil,
                    watchFolderRuleName: "Watch \(canaryCustomPath)",
                    errorMessage: "Failed reading /Users/\(canaryUser)/\(canaryFilename) email=\(canaryEmail)",
                    customOptionKeys: ["pdf_password", "quality"]
                )
            ],
            recentHistory: [
                QueueDiagnosticHistorySnapshot(
                    id: UUID().uuidString,
                    inputFilename: canaryFilename,
                    outputFilename: "out_\(canaryUser).docx",
                    inputFormatName: "PDF",
                    outputFormatName: "DOCX",
                    status: "failed",
                    source: "manual",
                    date: Date(),
                    inputSizeBytes: 12_345,
                    outputSizeBytes: nil,
                    duration: 1.5,
                    presetName: nil,
                    watchFolderRuleID: nil,
                    errorMessage: "Token Bearer \(canaryBearer) pdf_password=\(canaryPassword)"
                )
            ],
            customOutputDirectory: canaryCustomPath
        )

        let extraPayload: [String: Any] = [
            "nested": [
                "pdf_password": canaryPassword,
                "customOutputDirectory": canaryCustomPath,
                "note": "See \(canaryCustomPath)/file.pdf and \(canaryAPIKey)",
                "Author": canaryAuthor
            ],
            "unclassified": URL(fileURLWithPath: "/Users/\(canaryUser)/secret.pdf")
        ]

        let exporter = DiagnosticBundleExporter(
            logsDirectoryOverride: logsDir,
            stagingParentDirectory: tempDir,
            currentUsernameOverride: canaryUser
        )

        let policy1 = DiagnosticRedactionPolicy.strict(
            username: canaryUser,
            fullUsername: canaryFullName,
            hostname: canaryHost,
            customPaths: [canaryCustomPath],
            extraSecrets: [canaryPassword, canaryAPIKey, canaryBearer, canaryQuerySecret, canaryAuthor, canaryFilename]
        )
        let policy2 = DiagnosticRedactionPolicy.strict(
            username: canaryUser,
            fullUsername: canaryFullName,
            hostname: canaryHost,
            customPaths: [canaryCustomPath],
            extraSecrets: [canaryPassword, canaryAPIKey, canaryBearer, canaryQuerySecret, canaryAuthor, canaryFilename]
        )

        let zip1 = tempDir.appendingPathComponent("export1.zip")
        let zip2 = tempDir.appendingPathComponent("export2.zip")

        let result1 = try exporter.exportQueueDiagnosticBundle(
            to: zip1,
            queueSnapshot: snapshot,
            redactionPolicy: policy1,
            policy: .overwrite,
            extraStructuredPayload: extraPayload
        )
        let result2 = try exporter.exportQueueDiagnosticBundle(
            to: zip2,
            queueSnapshot: snapshot,
            redactionPolicy: policy2,
            policy: .overwrite,
            extraStructuredPayload: extraPayload
        )

        XCTAssertEqual(result1.auditReport?.passedAllChecks, true)
        XCTAssertEqual(result2.auditReport?.passedAllChecks, true)

        let canaries = [
            canaryUser, canaryFullName, canaryHost, canaryCustomPath,
            canaryPassword, canaryAPIKey, canaryBearer, canaryEmail,
            canaryFilename, canaryAuthor, canaryQuerySecret, "41.0082"
        ]

        let entries1 = try listZipEntries(zip1)
        XCTAssertFalse(entries1.isEmpty)
        for entry in entries1 {
            for canary in canaries {
                XCTAssertFalse(entry.localizedCaseInsensitiveContains(canary), "Canary '\(canary)' leaked into ZIP entry name '\(entry)'")
            }
            if !entry.hasSuffix("/") {
                let text = try extractZipEntryText(zip1, entry: entry)
                for canary in canaries {
                    XCTAssertFalse(text.localizedCaseInsensitiveContains(canary), "Canary '\(canary)' leaked into ZIP entry '\(entry)'")
                }
            }
        }

        // Verify per-export random salt unlinkability between zip1 and zip2
        let queueText1 = try extractZipEntryText(zip1, entry: "LocalConvert-Diagnostics/queue-snapshot.json")
        let queueText2 = try extractZipEntryText(zip2, entry: "LocalConvert-Diagnostics/queue-snapshot.json")
        let pseudoRegex = try NSRegularExpression(pattern: "file_[0-9a-f]{12}\\.pdf")
        let match1 = pseudoRegex.firstMatch(in: queueText1, range: NSRange(queueText1.startIndex..., in: queueText1))
        let match2 = pseudoRegex.firstMatch(in: queueText2, range: NSRange(queueText2.startIndex..., in: queueText2))
        let pseudo1 = try XCTUnwrap(match1.flatMap { Range($0.range, in: queueText1).map { String(queueText1[$0]) } })
        let pseudo2 = try XCTUnwrap(match2.flatMap { Range($0.range, in: queueText2).map { String(queueText2[$0]) } })
        XCTAssertNotEqual(pseudo1, pseudo2, "Per-export salt must produce unlinkable pseudonyms across exports")

        // Verify fail-closed leak rejection
        XCTAssertThrowsError(try policy1.verifyNoLeaks(in: "leak \(canaryPassword)", context: "unit-test")) { err in
            guard case DiagnosticBundleExportError.redactionVerificationFailed = err else {
                XCTFail("Expected redactionVerificationFailed, got \(err)")
                return
            }
        }
    }

    @MainActor
    func testCaptureQueueSnapshotDoesNotMutateQueueState() {
        let manager = ConversionManager(restoreQueueOnInit: false)
        let queue = ConversionQueue(conversionManager: manager)
        let historyURL = tempDir.appendingPathComponent("history-ro.json")
        let history = HistoryManager(fileURL: historyURL)
        let sampleInput = tempDir.appendingPathComponent("sample.png")
        FileManager.default.createFile(atPath: sampleInput.path, contents: Data("img".utf8))
        let job = ConversionJob(
            inputURLs: [sampleInput],
            inputFormat: .png,
            outputFormat: .jpg,
            outputDirectory: tempDir
        )
        manager.activeJobs = [job]
        manager.jobStatuses[job.id] = .waiting

        let snapshot = DiagnosticBundleExporter.captureQueueSnapshot(
            queue: queue,
            manager: manager,
            historyManager: history
        )
        XCTAssertEqual(snapshot.jobs.count, 1)
        XCTAssertEqual(manager.activeJobs.count, 1)
        XCTAssertEqual(manager.jobStatuses[job.id], .waiting)
        XCTAssertEqual(queue.pendingJobs.count, 0)
        XCTAssertEqual(history.items.count, 0)
    }

    // MARK: - 3. Feature #7 — Pre-Flight Office Font/Layout Check

    func testOfficePreflightFiveFontStates() {
        let installed: Set<String> = ["helvetica", "carlito"]
        let pairs: [(from: String, to: String)] = [("Calibri", "Carlito")]

        XCTAssertEqual(
            OfficePreflightAnalyzer.classifyFont(familyName: "CustomEmbedded", isEmbedded: true, installedFamiliesLowercased: installed, substitutionPairs: pairs).status,
            .embedded
        )
        XCTAssertEqual(
            OfficePreflightAnalyzer.classifyFont(familyName: "Helvetica", isEmbedded: false, installedFamiliesLowercased: installed, substitutionPairs: pairs).status,
            .installed
        )
        let substituted = OfficePreflightAnalyzer.classifyFont(familyName: "Calibri", isEmbedded: false, installedFamiliesLowercased: installed, substitutionPairs: pairs)
        XCTAssertEqual(substituted.status, .metricSubstituted)
        XCTAssertEqual(substituted.substituteFamily, "Carlito")
        XCTAssertNotEqual(substituted.status, .installed)

        XCTAssertEqual(
            OfficePreflightAnalyzer.classifyFont(familyName: "TotallyUnknownFontXYZ", isEmbedded: false, installedFamiliesLowercased: installed, substitutionPairs: pairs).status,
            .missing
        )
        XCTAssertEqual(
            OfficePreflightAnalyzer.classifyFont(familyName: "LegacyFont", isEmbedded: false, installedFamiliesLowercased: installed, substitutionPairs: pairs, isUnverifiable: true).status,
            .unknownOrUnverifiable
        )
    }

    func testOfficePreflightXXEAndTraversalRejectionAndStaticHint() async throws {
        // Direct XXE rejection
        let xxeData = Data("""
        <?xml version="1.0"?>
        <!DOCTYPE foo [<!ENTITY xxe SYSTEM "file:///etc/passwd">]>
        <w:fonts><w:font w:name="&xxe;"/></w:fonts>
        """.utf8)
        XCTAssertThrowsError(try OfficePreflightAnalyzer.parseXMLSafely(data: xxeData, mode: .fontTable)) { err in
            guard case OfficePreflightError.unsafeXMLEntryRejected = err else {
                XCTFail("Expected unsafeXMLEntryRejected, got \(err)")
                return
            }
        }

        // Build synthetic .docx with fontTable, docProps/app.xml, XXE slide, and traversal entry
        let docxURL = tempDir.appendingPathComponent("preflight-test.docx")
        try createSyntheticDocxWithSecurityCases(at: docxURL)

        let report = try await OfficePreflightAnalyzer.analyze(
            url: docxURL,
            targetFormat: .pdf,
            installedFontFamiliesOverride: ["Helvetica", "Carlito"]
        )
        XCTAssertEqual(report.pageCountHint, .staticMetadataHint(7))
        XCTAssertFalse(report.pageCountHint.isVerifiedMeasurement)
        XCTAssertGreaterThanOrEqual(report.xxeRejectedEntries, 1)
        XCTAssertGreaterThanOrEqual(report.skippedUnsafeEntries, 1)
        XCTAssertEqual(report.fontFindings.first(where: { $0.familyName == "EmbeddedFace" })?.status, .embedded)
        XCTAssertEqual(report.fontFindings.first(where: { $0.familyName == "Helvetica" })?.status, .installed)
        XCTAssertEqual(report.fontFindings.first(where: { $0.familyName == "Calibri" })?.status, .metricSubstituted)
        XCTAssertEqual(report.fontFindings.first(where: { $0.familyName == "NoSuchFont99" })?.status, .missing)
    }

    func testOfficeStagingRejectsSymlinks() throws {
        let targetFile = tempDir.appendingPathComponent("real.docx")
        try Data("fake docx".utf8).write(to: targetFile)
        let symlinkURL = tempDir.appendingPathComponent("link.docx")
        try FileManager.default.createSymbolicLink(at: symlinkURL, withDestinationURL: targetFile)

        let stageRoot = tempDir.appendingPathComponent("stageRoot", isDirectory: true)
        XCTAssertThrowsError(try BaseLibreOfficeProvider.stageInputForLibreOfficeIfNeeded(symlinkURL, in: stageRoot)) { err in
            guard case ConversionError.invalidInput = err else {
                XCTFail("Expected ConversionError.invalidInput for symlink, got \(err)")
                return
            }
        }
    }

    func testOfficeDryRenderConcurrentIsolationAndCancellation() async throws {
        let inputDoc = tempDir.appendingPathComponent("concurrent.docx")
        try Data("dummy".utf8).write(to: inputDoc)

        // Create valid 2-page PDF template written by mock soffice
        let samplePDF = tempDir.appendingPathComponent("sample-out.pdf")
        try createSyntheticVectorPDF(at: samplePDF, pageCount: 2)

        let mockSoffice = tempDir.appendingPathComponent("mock-soffice.sh")
        let script = """
        #!/bin/sh
        OUTDIR=""
        PREV=""
        for ARG in "$@"; do
          if [ "$PREV" = "--outdir" ]; then OUTDIR="$ARG"; fi
          PREV="$ARG"
        done
        sleep 0.25
        cp "\(samplePDF.path)" "$OUTDIR/concurrent.pdf"
        exit 0
        """
        try script.write(to: mockSoffice, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: mockSoffice.path)

        let stagingParent = tempDir.appendingPathComponent("dry-staging", isDirectory: true)
        try FileManager.default.createDirectory(at: stagingParent, withIntermediateDirectories: true)

        async let runA = OfficePreflightAnalyzer.runDryRenderLayoutCheck(
            url: inputDoc,
            staticHint: .staticMetadataHint(1),
            sofficeExecutableOverride: mockSoffice.path,
            stagingParentDirectory: stagingParent,
            timeoutSeconds: 10.0
        )
        async let runB = OfficePreflightAnalyzer.runDryRenderLayoutCheck(
            url: inputDoc,
            staticHint: .staticMetadataHint(1),
            sofficeExecutableOverride: mockSoffice.path,
            stagingParentDirectory: stagingParent,
            timeoutSeconds: 10.0
        )

        let (resA, resB) = try await (runA, runB)
        XCTAssertNotEqual(resA.isolatedWorkspacePath, resB.isolatedWorkspacePath)
        XCTAssertEqual(resA.measuredPageCount, 2)
        XCTAssertEqual(resB.measuredPageCount, 2)
        XCTAssertEqual(resA.pageCountDelta, 1)
        XCTAssertTrue(resA.workspaceCleanedUp)
        XCTAssertTrue(resB.workspaceCleanedUp)
        XCTAssertNotNil(resA.observedChildPID)
        XCTAssertNotNil(resB.observedChildPID)
        let leftover = try FileManager.default.contentsOfDirectory(atPath: stagingParent.path)
        XCTAssertTrue(leftover.isEmpty, "Isolated dry-render workspaces must be cleaned up")

        // Cancellation + PID termination check
        let pidFile = tempDir.appendingPathComponent("sleep.pid")
        let slowMock = tempDir.appendingPathComponent("mock-slow.sh")
        let slowScript = """
        #!/bin/sh
        echo $$ > "\(pidFile.path)"
        sleep 30
        exit 0
        """
        try slowScript.write(to: slowMock, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: slowMock.path)

        let slowTask = Task {
            try await OfficePreflightAnalyzer.runDryRenderLayoutCheck(
                url: inputDoc,
                staticHint: .unavailable,
                sofficeExecutableOverride: slowMock.path,
                stagingParentDirectory: stagingParent,
                timeoutSeconds: 30.0
            )
        }

        // Wait until child PID file exists
        for _ in 0..<40 {
            if FileManager.default.fileExists(atPath: pidFile.path) { break }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        let pidStr = try? String(contentsOf: pidFile, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)
        let childPID = pidStr.flatMap(pid_t.init)
        XCTAssertNotNil(childPID)

        slowTask.cancel()
        do {
            _ = try await slowTask.value
            XCTFail("Expected cancellation error")
        } catch {
            // Expected cancellation
        }

        if let childPID {
            try await Task.sleep(nanoseconds: 250_000_000)
            let alive = kill(childPID, 0) == 0
            XCTAssertFalse(alive, "Cancelled dry-render child PID must be terminated")
        }
        let leftoverAfterCancel = try FileManager.default.contentsOfDirectory(atPath: stagingParent.path)
        XCTAssertTrue(leftoverAfterCancel.isEmpty, "Cancelled dry-render workspace must be cleaned up")
    }

    // MARK: - 4. Feature #3 — PDF Bloat Pre-Analyzer

    func testPDFBloatPreAnalyzerImageVectorCompactAndImmutability() async throws {
        // 1. Image-heavy PDF
        let imagePDF = tempDir.appendingPathComponent("image-heavy.pdf")
        try createSyntheticImagePDF(at: imagePDF, width: 640, height: 480)
        let hashBefore = try sha256Hex(of: imagePDF)

        let imgReport = try await PDFCompressionService.analyzeBloat(url: imagePDF, options: .forProfile(.balanced))
        let hashAfter = try sha256Hex(of: imagePDF)
        XCTAssertEqual(hashBefore, hashAfter, "Bloat pre-analyzer must never modify source PDF")
        XCTAssertEqual(imgReport.pageCount, 1)
        let imgCat = try XCTUnwrap(imgReport.categories.first(where: { $0.kind == .images }))
        XCTAssertGreaterThan(imgCat.measuredBytes ?? 0, 0)
        XCTAssertGreaterThan(imgReport.totalMeasuredStreamBytes ?? 0, 0)
        XCTAssertNotNil(imgReport.estimatedSavingsBytesRange)

        // 2. Compact vector-only PDF
        let vectorPDF = tempDir.appendingPathComponent("compact-vector.pdf")
        try createSyntheticVectorPDF(at: vectorPDF, pageCount: 1)
        let vecReport = try await PDFCompressionService.analyzeBloat(url: vectorPDF, options: .forProfile(.balanced))
        XCTAssertTrue(vecReport.isAlreadyCompact)
        XCTAssertEqual(vecReport.completeness, .complete)
    }

    func testPDFBloatPreAnalyzerObjStmXRefIncrementalMalformedAndEncrypted() async throws {
        // 1. PDF with /ObjStm, /XRef, and 2 %%EOF markers (partial)
        let partialPDF = tempDir.appendingPathComponent("partial-markers.pdf")
        try createSyntheticVectorPDF(at: partialPDF, pageCount: 1)
        var bytes = try Data(contentsOf: partialPDF)
        bytes.append(Data("\n% /ObjStm /XRef test marker\n%%EOF\n".utf8))
        try bytes.write(to: partialPDF)

        let partialReport = try await PDFCompressionService.analyzeBloat(url: partialPDF)
        XCTAssertTrue(partialReport.hasObjectStreams)
        XCTAssertTrue(partialReport.hasXRefStreams)
        XCTAssertGreaterThanOrEqual(partialReport.eofMarkerCount, 2)
        XCTAssertEqual(partialReport.completeness, .partial)

        // 2. Malformed /Length exceeding physical file size -> incomplete
        let malformedPDF = tempDir.appendingPathComponent("malformed-length.pdf")
        try writeMalformedLengthPDF(at: malformedPDF)
        let malformedReport = try await PDFCompressionService.analyzeBloat(url: malformedPDF)
        XCTAssertEqual(malformedReport.completeness, .incomplete)
        XCTAssertGreaterThanOrEqual(malformedReport.malformedStreamCount, 1)

        // 3. Password-protected / locked PDF -> unknown when locked, readable when unlocked
        let encryptedPDF = tempDir.appendingPathComponent("locked.pdf")
        try createEncryptedPDF(at: encryptedPDF, password: "m53password")
        let lockedReport = try await PDFCompressionService.analyzeBloat(url: encryptedPDF, password: nil)
        XCTAssertTrue(lockedReport.isEncrypted)
        XCTAssertTrue(lockedReport.isLocked)
        XCTAssertEqual(lockedReport.completeness, .unknown)

        let unlockedReport = try await PDFCompressionService.analyzeBloat(url: encryptedPDF, password: "m53password")
        XCTAssertFalse(unlockedReport.isLocked)
        XCTAssertEqual(unlockedReport.pageCount, 1)
    }

    // MARK: - 5. EN / TR 820x580 Layout Smoke Tests

    @MainActor
    func testWaveAViewsRenderAt820x580InEnglishAndTurkish() {
        let sampleURL = tempDir.appendingPathComponent("sample.docx")
        FileManager.default.createFile(atPath: sampleURL.path, contents: Data("x".utf8))

        let locales = [Locale(identifier: "en"), Locale(identifier: "tr")]
        for locale in locales {
            let preflightHost = NSHostingView(
                rootView: OfficePreflightSheetView(sourceURL: sampleURL, targetFormat: .pdf)
                    .environment(\.locale, locale)
                    .frame(width: 820, height: 580)
            )
            preflightHost.frame = NSRect(x: 0, y: 0, width: 820, height: 580)
            preflightHost.layoutSubtreeIfNeeded()
            XCTAssertFalse(preflightHost.fittingSize.width.isNaN)
            XCTAssertFalse(preflightHost.fittingSize.height.isNaN)

            let pdfOptions = PDFCompressionOptions.forProfile(.balanced)
            let pdfHost = NSHostingView(
                rootView: PDFCompressOptionsView(selectedFiles: [], options: .constant(pdfOptions))
                    .environment(\.locale, locale)
                    .frame(width: 820, height: 580)
            )
            pdfHost.frame = NSRect(x: 0, y: 0, width: 820, height: 580)
            pdfHost.layoutSubtreeIfNeeded()
            XCTAssertFalse(pdfHost.fittingSize.width.isNaN)
            XCTAssertFalse(pdfHost.fittingSize.height.isNaN)
        }
    }

    // MARK: - Helpers

    private func listZipEntries(_ zipURL: URL) throws -> [String] {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/unzip")
        proc.arguments = ["-Z1", zipURL.path]
        let pipe = Pipe()
        proc.standardOutput = pipe
        try proc.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        proc.waitUntilExit()
        XCTAssertEqual(proc.terminationStatus, 0)
        return String(decoding: data, as: UTF8.self)
            .split(whereSeparator: \.isNewline)
            .map(String.init)
            .filter { !$0.isEmpty }
    }

    private func extractZipEntryText(_ zipURL: URL, entry: String) throws -> String {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/unzip")
        proc.arguments = ["-p", zipURL.path, entry]
        let pipe = Pipe()
        proc.standardOutput = pipe
        try proc.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        proc.waitUntilExit()
        XCTAssertEqual(proc.terminationStatus, 0)
        return String(decoding: data, as: UTF8.self)
    }

    private func sha256Hex(of url: URL) throws -> String {
        let data = try Data(contentsOf: url)
        return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    private func createSyntheticDocxWithSecurityCases(at url: URL) throws {
        let py = """
        import zipfile
        with zipfile.ZipFile(r"\(url.path)", "w", zipfile.ZIP_DEFLATED) as z:
            z.writestr("docProps/app.xml", '<?xml version="1.0"?><Properties><Pages>7</Pages></Properties>')
            z.writestr("word/fontTable.xml", '''<?xml version="1.0"?>
            <w:fonts xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main">
              <w:font w:name="EmbeddedFace"><w:embedRegular/></w:font>
              <w:font w:name="Helvetica"/>
              <w:font w:name="Calibri"/>
              <w:font w:name="NoSuchFont99"/>
            </w:fonts>''')
            z.writestr("word/document.xml", '<?xml version="1.0"?><!DOCTYPE x [<!ENTITY bomb "abc">]><w:document/>')
            z.writestr("../traversal.xml", '<evil/>')
        """
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        proc.arguments = ["-c", py]
        try proc.run()
        proc.waitUntilExit()
        XCTAssertEqual(proc.terminationStatus, 0)
    }

    private func createSyntheticVectorPDF(at url: URL, pageCount: Int) throws {
        var box = CGRect(x: 0, y: 0, width: 300, height: 400)
        let ctx = try XCTUnwrap(CGContext(url as CFURL, mediaBox: &box, nil))
        for _ in 0..<pageCount {
            ctx.beginPDFPage(nil)
            ctx.setStrokeColor(CGColor(red: 0, green: 0, blue: 1, alpha: 1))
            ctx.stroke(CGRect(x: 20, y: 20, width: 100, height: 100))
            ctx.endPDFPage()
        }
        ctx.closePDF()
    }

    private func createSyntheticImagePDF(at url: URL, width: Int, height: Int) throws {
        var box = CGRect(x: 0, y: 0, width: CGFloat(width), height: CGFloat(height))
        let ctx = try XCTUnwrap(CGContext(url as CFURL, mediaBox: &box, nil))
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        for i in stride(from: 0, to: pixels.count, by: 4) {
            pixels[i] = UInt8((i * 17) % 255)
            pixels[i + 1] = UInt8((i * 31) % 255)
            pixels[i + 2] = UInt8((i * 47) % 255)
            pixels[i + 3] = 255
        }
        let provider = try XCTUnwrap(CGDataProvider(data: Data(pixels) as CFData))
        let cgImage = try XCTUnwrap(CGImage(
            width: width,
            height: height,
            bitsPerComponent: 8,
            bitsPerPixel: 32,
            bytesPerRow: width * 4,
            space: colorSpace,
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
            provider: provider,
            decode: nil,
            shouldInterpolate: false,
            intent: .defaultIntent
        ))
        ctx.beginPDFPage(nil)
        ctx.draw(cgImage, in: box)
        ctx.endPDFPage()
        ctx.closePDF()
    }

    private func writeMalformedLengthPDF(at url: URL) throws {
        var data = Data("%PDF-1.4\n".utf8)
        let objects = [
            "1 0 obj\n<< /Type /Catalog /Pages 2 0 R >>\nendobj\n",
            "2 0 obj\n<< /Type /Pages /Kids [3 0 R] /Count 1 >>\nendobj\n",
            "3 0 obj\n<< /Type /Page /Parent 2 0 R /MediaBox [0 0 200 200] /Contents 4 0 R >>\nendobj\n",
            "4 0 obj\n<< /Length 9999999 >>\nstream\nq Q\nendstream\nendobj\n"
        ]
        var offsets: [Int] = [0]
        for obj in objects {
            offsets.append(data.count)
            data.append(Data(obj.utf8))
        }
        let xrefOffset = data.count
        var xref = "xref\n0 \(objects.count + 1)\n"
        xref += "0000000000 65535 f \n"
        for off in offsets.dropFirst() {
            xref += String(format: "%010d 00000 n \n", off)
        }
        xref += "trailer\n<< /Size \(objects.count + 1) /Root 1 0 R >>\n"
        xref += "startxref\n\(xrefOffset)\n%%EOF\n"
        data.append(Data(xref.utf8))
        try data.write(to: url)
    }

    private func createEncryptedPDF(at url: URL, password: String) throws {
        let plainURL = tempDir.appendingPathComponent("plain-for-enc-\(UUID().uuidString).pdf")
        try createSyntheticVectorPDF(at: plainURL, pageCount: 1)
        let doc = try XCTUnwrap(PDFDocument(url: plainURL))
        let wrote = doc.write(to: url, withOptions: [
            .userPasswordOption: password,
            .ownerPasswordOption: password
        ])
        XCTAssertTrue(wrote)
    }
}
