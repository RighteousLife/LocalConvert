import XCTest
import AppKit
import CoreGraphics
import ImageIO
import SwiftUI
import UniformTypeIdentifiers
@testable import LocalConvert

final class Milestone53QuickActionsAndLayoutTests: XCTestCase {

    private var tempDir: URL!
    private var hostAuthURL: URL!
    private var manifestURL: URL!
    private var dispatchDir: URL!
    private var tokenStore: QuickActionDispatchTokenStore!

    override func setUpWithError() throws {
        try super.setUpWithError()
        let base = FileManager.default.temporaryDirectory
            .appendingPathComponent("Milestone53QuickActionsTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        tempDir = base
        hostAuthURL = base.appendingPathComponent("quick-actions-host-auth.json")
        manifestURL = base.appendingPathComponent("quick-actions-manifest.json")
        dispatchDir = base.appendingPathComponent("dispatch", isDirectory: true)
        try FileManager.default.createDirectory(
            at: dispatchDir,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        tokenStore = QuickActionDispatchTokenStore(storeURL: hostAuthURL)
    }

    override func tearDownWithError() throws {
        if let tempDir {
            try? FileManager.default.removeItem(at: tempDir)
        }
        tempDir = nil
        tokenStore = nil
        try super.tearDownWithError()
    }

    // MARK: - Helpers

    private func makePNG(named name: String) throws -> URL {
        let url = tempDir.appendingPathComponent(name)
        var px = [UInt8](repeating: 180, count: 16 * 16 * 4)
        let cs = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
        let cg: CGImage = try px.withUnsafeMutableBytes { ptr in
            let ctx = try XCTUnwrap(
                CGContext(
                    data: ptr.baseAddress,
                    width: 16,
                    height: 16,
                    bitsPerComponent: 8,
                    bytesPerRow: 16 * 4,
                    space: cs,
                    bitmapInfo: CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue
                )
            )
            return try XCTUnwrap(ctx.makeImage())
        }
        let dest = try XCTUnwrap(CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(dest, cg, nil)
        XCTAssertTrue(CGImageDestinationFinalize(dest))
        return url
    }

    private func writeManifest(token: QuickActionHostDispatchToken?, items: [QuickActionPinnedEntry] = []) throws {
        let manifest = QuickActionsFavoritesManifest(
            version: 1,
            updatedAt: Date(),
            items: items,
            dispatchToken: token
        )
        try QuickActionsFavoritesManifestStore.save(
            manifest,
            to: manifestURL,
            mirrorToExtensionContainer: false
        )
    }

    private func writeTicketJSON(_ ticket: QuickActionHostDispatchTicket) throws -> URL {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let data = try encoder.encode(ticket)
        let url = dispatchDir.appendingPathComponent("\(ticket.requestID.uuidString).json")
        try data.write(to: url, options: [.atomic])
        return URL(string: "localconvert://dispatch?req=\(ticket.requestID.uuidString)")!
    }

    @MainActor
    private func makeIsolatedAppState() -> AppState {
        let sandbox = tempDir.appendingPathComponent("AppStateSandbox-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: sandbox, withIntermediateDirectories: true)
        let history = HistoryManager(fileURL: sandbox.appendingPathComponent("history.json"))
        return AppState(
            watchFolderStoreURL: sandbox.appendingPathComponent("watch-folders.json"),
            historyManager: history
        )
    }

    // MARK: - 1. Non-Activating Config & Zero Raw Token in URL Query

    func testQuickActionDispatchConfigNonActivatingAndNoRawTokenInURL() throws {
        let bgConfig = QuickActionURLRouter.makeBackgroundOpenConfiguration()
        XCTAssertFalse(bgConfig.activates)
        XCTAssertFalse(bgConfig.addsToRecentItems)

        let hostToken = try tokenStore.ensureActiveToken()
        try writeManifest(token: hostToken)
        let fileA = try makePNG(named: "sample_a.png")

        var capturedURLs: [URL] = []
        var capturedConfigs: [NSWorkspace.OpenConfiguration] = []

        let result = QuickActionURLRouter.dispatchToHost(
            validURLs: [fileA],
            shortcut: nil,
            manifestURL: manifestURL,
            dispatchDirectory: dispatchDir,
            openURL: { url, config in
                capturedURLs.append(url)
                capturedConfigs.append(config)
            }
        )

        guard case .success(let urls) = result else {
            return XCTFail("Expected successful ticket dispatch, got \(result)")
        }
        XCTAssertEqual(urls.count, 1)
        XCTAssertEqual(capturedURLs.count, 1)
        XCTAssertEqual(capturedConfigs.count, 1)
        XCTAssertFalse(capturedConfigs[0].activates)
        XCTAssertFalse(capturedConfigs[0].addsToRecentItems)

        let dispatchURL = capturedURLs[0]
        XCTAssertEqual(dispatchURL.scheme, "localconvert")
        XCTAssertEqual(dispatchURL.host, "dispatch")
        XCTAssertFalse(dispatchURL.absoluteString.contains(hostToken.secretHex))
        XCTAssertFalse(dispatchURL.absoluteString.lowercased().contains("token="))
        XCTAssertFalse(dispatchURL.absoluteString.lowercased().contains("secret="))
        XCTAssertFalse(dispatchURL.absoluteString.lowercased().contains("bearer="))

        // Ticket file on disk must also contain ZERO raw secretHex
        let reqID = try XCTUnwrap(FinderHandoffHandler.dispatchRequestID(from: dispatchURL))
        let ticketFileURL = dispatchDir.appendingPathComponent("\(reqID.uuidString).json")
        let ticketRaw = try String(contentsOf: ticketFileURL, encoding: .utf8)
        XCTAssertFalse(ticketRaw.contains(hostToken.secretHex))

        // URL parser must explicitly reject raw token query parameters
        let forbiddenURL = try XCTUnwrap(URL(string: "localconvert://open?file=\(fileA.path)&token=\(hostToken.secretHex)"))
        if case .success = FinderHandoffHandler.parseAndValidateSchemeURL(forbiddenURL) {
            XCTFail("Expected URL containing raw token query param to be rejected")
        }
    }

    // MARK: - 2. Constant-Time Comparison, Atomic Rotation & LC-002 Fallback

    @MainActor
    func testDispatchTokenConstantTimeComparisonRotationAndLC002Fallback() throws {
        // Constant-time byte comparison
        let d1 = Data([0xAA, 0xBB, 0xCC, 0xDD])
        let d2 = Data([0xAA, 0xBB, 0xCC, 0xDD])
        let d3 = Data([0xAA, 0xBB, 0xCC, 0xDE])
        let d4 = Data([0xAA, 0xBB])
        XCTAssertTrue(QuickActionDispatchTokenStore.constantTimeEqual(d1, d2))
        XCTAssertFalse(QuickActionDispatchTokenStore.constantTimeEqual(d1, d3))
        XCTAssertFalse(QuickActionDispatchTokenStore.constantTimeEqual(d1, d4))
        XCTAssertFalse(QuickActionDispatchTokenStore.constantTimeEqual(Data(), Data()))

        let fileA = try makePNG(named: "auth_target.png")
        let canonicalPath = fileA.resolvingSymlinksInPath().standardizedFileURL.path
        let tokenV1 = try tokenStore.ensureActiveToken(ttl: 3600)

        let appState = makeIsolatedAppState()
        let coordinator = URLSchemeHandoffCoordinator()
        coordinator.tokenStore = tokenStore
        coordinator.dispatchDirectoryProvider = { [weak self] in self?.dispatchDir }

        var fallbackSignals = 0
        coordinator.onConfirmationFallbackRequested = { fallbackSignals += 1 }

        // (a) Missing token/MAC -> falls back to LC-002 confirmation
        let missingTicket = QuickActionHostDispatchTicket(
            version: 1, requestID: UUID(), tokenID: "", createdAtISO8601: ISO8601DateFormatter().string(from: Date()),
            action: "open", quickActionKind: nil, quickActionID: nil, filePaths: [canonicalPath], macHex: ""
        )
        coordinator.handleIncomingURL(try writeTicketJSON(missingTicket), appState: appState)
        XCTAssertEqual(coordinator.lastAuthFailureReason, .missing)
        XCTAssertTrue(coordinator.isConfirmationPresented)
        XCTAssertEqual(coordinator.pendingConversionRequest?.stagedURLs.count, 1)
        coordinator.cancelPendingConversion()

        // (b) Malformed MAC -> LC-002 fallback
        let malformedTicket = QuickActionHostDispatchTicket(
            version: 1, requestID: UUID(), tokenID: tokenV1.tokenID, createdAtISO8601: ISO8601DateFormatter().string(from: Date()),
            action: "open", quickActionKind: nil, quickActionID: nil, filePaths: [canonicalPath], macHex: "not-hex!"
        )
        coordinator.handleIncomingURL(try writeTicketJSON(malformedTicket), appState: appState)
        XCTAssertEqual(coordinator.lastAuthFailureReason, .malformed)
        XCTAssertTrue(coordinator.isConfirmationPresented)
        coordinator.cancelPendingConversion()

        // (c) Expired ticket timestamp -> LC-002 fallback
        let oldTimestamp = ISO8601DateFormatter().string(from: Date().addingTimeInterval(-3600))
        let expReqID = UUID()
        let expCanonical = QuickActionDispatchTokenStore.canonicalSigningString(
            requestID: expReqID, tokenID: tokenV1.tokenID, createdAtISO8601: oldTimestamp,
            action: "open", quickActionKind: nil, quickActionID: nil, filePaths: [canonicalPath]
        )
        let expMAC = try XCTUnwrap(QuickActionDispatchTokenStore.computeMAC(forCanonicalPayload: expCanonical, secretHex: tokenV1.secretHex))
        let expiredTicket = QuickActionHostDispatchTicket(
            version: 1, requestID: expReqID, tokenID: tokenV1.tokenID, createdAtISO8601: oldTimestamp,
            action: "open", quickActionKind: nil, quickActionID: nil, filePaths: [canonicalPath], macHex: expMAC
        )
        coordinator.handleIncomingURL(try writeTicketJSON(expiredTicket), appState: appState)
        XCTAssertEqual(coordinator.lastAuthFailureReason, .expired)
        XCTAssertTrue(coordinator.isConfirmationPresented)
        coordinator.cancelPendingConversion()

        // (d) Forged token minted outside host store -> rejected as rotatedOrUnknown -> LC-002 fallback
        let forgedID = UUID().uuidString
        let forgedSecret = String(repeating: "ab", count: 32)
        let forgedReqID = UUID()
        let nowISO = ISO8601DateFormatter().string(from: Date())
        let forgedCanonical = QuickActionDispatchTokenStore.canonicalSigningString(
            requestID: forgedReqID, tokenID: forgedID, createdAtISO8601: nowISO,
            action: "open", quickActionKind: nil, quickActionID: nil, filePaths: [canonicalPath]
        )
        let forgedMAC = try XCTUnwrap(QuickActionDispatchTokenStore.computeMAC(forCanonicalPayload: forgedCanonical, secretHex: forgedSecret))
        let forgedTicket = QuickActionHostDispatchTicket(
            version: 1, requestID: forgedReqID, tokenID: forgedID, createdAtISO8601: nowISO,
            action: "open", quickActionKind: nil, quickActionID: nil, filePaths: [canonicalPath], macHex: forgedMAC
        )
        coordinator.handleIncomingURL(try writeTicketJSON(forgedTicket), appState: appState)
        XCTAssertEqual(coordinator.lastAuthFailureReason, .rotatedOrUnknown)
        XCTAssertTrue(coordinator.isConfirmationPresented)
        coordinator.cancelPendingConversion()

        // (e) Rotate host token atomically -> old tokenV1 is rejected as rotatedOrUnknown
        let tokenV2 = try tokenStore.rotateToken(ttl: 3600)
        XCTAssertNotEqual(tokenV1.tokenID, tokenV2.tokenID)
        let rotatedReqID = UUID()
        let rotatedCanonical = QuickActionDispatchTokenStore.canonicalSigningString(
            requestID: rotatedReqID, tokenID: tokenV1.tokenID, createdAtISO8601: nowISO,
            action: "open", quickActionKind: nil, quickActionID: nil, filePaths: [canonicalPath]
        )
        let rotatedMAC = try XCTUnwrap(QuickActionDispatchTokenStore.computeMAC(forCanonicalPayload: rotatedCanonical, secretHex: tokenV1.secretHex))
        let rotatedTicket = QuickActionHostDispatchTicket(
            version: 1, requestID: rotatedReqID, tokenID: tokenV1.tokenID, createdAtISO8601: nowISO,
            action: "open", quickActionKind: nil, quickActionID: nil, filePaths: [canonicalPath], macHex: rotatedMAC
        )
        coordinator.handleIncomingURL(try writeTicketJSON(rotatedTicket), appState: appState)
        XCTAssertEqual(coordinator.lastAuthFailureReason, .rotatedOrUnknown)
        XCTAssertTrue(coordinator.isConfirmationPresented)
        coordinator.cancelPendingConversion()

        // (f) Tampered HMAC with active tokenV2 -> mismatch -> LC-002 fallback
        let badMAC = String(repeating: "00", count: 32)
        let mismatchTicket = QuickActionHostDispatchTicket(
            version: 1, requestID: UUID(), tokenID: tokenV2.tokenID, createdAtISO8601: nowISO,
            action: "open", quickActionKind: nil, quickActionID: nil, filePaths: [canonicalPath], macHex: badMAC
        )
        coordinator.handleIncomingURL(try writeTicketJSON(mismatchTicket), appState: appState)
        XCTAssertEqual(coordinator.lastAuthFailureReason, .mismatch)
        XCTAssertTrue(coordinator.isConfirmationPresented)
        coordinator.cancelPendingConversion()

        XCTAssertEqual(fallbackSignals, 6)
    }

    // MARK: - 3. Valid Token Never Bypasses Path / Symlink / Supported-Type Validation

    @MainActor
    func testValidTokenNeverBypassesPathSymlinkAndSupportedTypeValidation() throws {
        let validPNG = try makePNG(named: "good_image.png")
        let symlinkURL = tempDir.appendingPathComponent("evil_link.png")
        try FileManager.default.createSymbolicLink(at: symlinkURL, withDestinationURL: validPNG)
        let folderURL = tempDir.appendingPathComponent("subdir", isDirectory: true)
        try FileManager.default.createDirectory(at: folderURL, withIntermediateDirectories: true)
        let unsupportedURL = tempDir.appendingPathComponent("mystery.unsupportedxyz")
        try Data("opaque".utf8).write(to: unsupportedURL)
        let missingPath = tempDir.appendingPathComponent("does_not_exist.png").path
        let traversalPath = tempDir.path + "/../good_image.png"

        let token = try tokenStore.ensureActiveToken()
        let reqID = UUID()
        let nowISO = ISO8601DateFormatter().string(from: Date())
        let mixedPaths = [
            validPNG.resolvingSymlinksInPath().standardizedFileURL.path,
            symlinkURL.path,
            folderURL.path,
            unsupportedURL.resolvingSymlinksInPath().standardizedFileURL.path,
            missingPath,
            traversalPath
        ]
        let canonical = QuickActionDispatchTokenStore.canonicalSigningString(
            requestID: reqID, tokenID: token.tokenID, createdAtISO8601: nowISO,
            action: "open", quickActionKind: nil, quickActionID: nil, filePaths: mixedPaths
        )
        let mac = try XCTUnwrap(QuickActionDispatchTokenStore.computeMAC(forCanonicalPayload: canonical, secretHex: token.secretHex))
        let ticket = QuickActionHostDispatchTicket(
            version: 1, requestID: reqID, tokenID: token.tokenID, createdAtISO8601: nowISO,
            action: "open", quickActionKind: nil, quickActionID: nil, filePaths: mixedPaths, macHex: mac
        )

        let appState = makeIsolatedAppState()
        let coordinator = URLSchemeHandoffCoordinator()
        coordinator.tokenStore = tokenStore
        coordinator.dispatchDirectoryProvider = { [weak self] in self?.dispatchDir }

        coordinator.handleIncomingURL(try writeTicketJSON(ticket), appState: appState)

        XCTAssertNil(coordinator.lastAuthFailureReason)
        XCTAssertFalse(coordinator.isConfirmationPresented)
        XCTAssertEqual(appState.droppedFiles.count, 1)
        XCTAssertEqual(appState.droppedFiles[0].url.lastPathComponent, "good_image.png")
        XCTAssertEqual(coordinator.lastRejectedEntries.count, 5, "Symlink, folder, unsupported, missing, and traversal must all be rejected.")
    }

    // MARK: - 4. Cold-Launch Buffer, Exactly-Once Idempotent Drain, Cancellation & Zero Window Activation

    @MainActor
    func testColdLaunchBufferIdempotentDrainTerminationAndZeroWindowActivation() throws {
        let originalActivator = AppDelegate.windowActivationHandler
        defer {
            AppDelegate.windowActivationHandler = originalActivator
            AppDelegate.cancelBufferedDispatches()
        }

        var activationCount = 0
        AppDelegate.windowActivationHandler = { activationCount += 1 }
        AppDelegate.cancelBufferedDispatches()

        let file1 = try makePNG(named: "cold_1.png")
        let file2 = try makePNG(named: "cold_2.png")
        let token = try tokenStore.ensureActiveToken()
        let extToken = QuickActionManifestDispatchToken(
            tokenID: token.tokenID, secretHex: token.secretHex, issuedAt: token.issuedAt, expiresAt: token.expiresAt
        )

        guard case .success(let built1) = QuickActionURLRouter.writeSignedDispatchTicket(
            for: [file1], action: "open", token: extToken, dispatchDirectory: dispatchDir
        ),
              case .success(let built2) = QuickActionURLRouter.writeSignedDispatchTicket(
            for: [file2], action: "open", token: extToken, dispatchDirectory: dispatchDir
        ) else {
            return XCTFail("Failed to write signed dispatch tickets")
        }

        // Cold launch (appState == nil): buffer 2 distinct requests + duplicate of first
        AppDelegate.routeApplicationOpenURLs([built1.dispatchURL, built2.dispatchURL, built1.dispatchURL], appState: nil)
        XCTAssertEqual(activationCount, 0, "Cold-launch background dispatch must NOT activate window.")
        XCTAssertEqual(AppDelegate.pendingSchemeURLCount(), 2, "Duplicate dispatch reqID must be deduplicated in buffer.")

        let appState = makeIsolatedAppState()
        let coordinator = URLSchemeHandoffCoordinator()
        coordinator.tokenStore = tokenStore
        coordinator.dispatchDirectoryProvider = { [weak self] in self?.dispatchDir }

        // Drain once: both execute in original order, zero window activation
        let drainedFirst = AppDelegate.drainPendingSchemeURLs(into: appState, coordinator: coordinator)
        XCTAssertEqual(drainedFirst, 2)
        XCTAssertEqual(activationCount, 0)
        XCTAssertEqual(appState.droppedFiles.map { $0.url.lastPathComponent }, ["cold_1.png", "cold_2.png"])

        // Drain a second time -> idempotent (0)
        let drainedSecond = AppDelegate.drainPendingSchemeURLs(into: appState, coordinator: coordinator)
        XCTAssertEqual(drainedSecond, 0)
        XCTAssertEqual(appState.droppedFiles.count, 2)

        // Duplicate delivery directly to coordinator must be ignored
        coordinator.handleIncomingURL(built1.dispatchURL, appState: appState)
        XCTAssertEqual(appState.droppedFiles.count, 2)

        // Running dispatch must also NOT activate window
        let file3 = try makePNG(named: "running_3.png")
        guard case .success(let built3) = QuickActionURLRouter.writeSignedDispatchTicket(
            for: [file3], action: "open", token: extToken, dispatchDirectory: dispatchDir
        ) else {
            return XCTFail("Failed to write ticket 3")
        }
        AppDelegate.routeApplicationOpenURLs([built3.dispatchURL], appState: appState, coordinator: coordinator)
        XCTAssertEqual(activationCount, 0, "Already-running background dispatch must NOT activate window.")
        XCTAssertEqual(appState.droppedFiles.count, 3)

        // Non-dispatch URL DOES activate window as normal
        let openURL = try XCTUnwrap(QuickActionURLRouter.makeSafeOpenSchemeURL(for: [file1]))
        AppDelegate.routeApplicationOpenURLs([openURL], appState: appState, coordinator: coordinator)
        XCTAssertEqual(activationCount, 1)

        // Termination cleanup while buffered
        AppDelegate.routeApplicationOpenURLs([built1.dispatchURL], appState: nil)
        XCTAssertEqual(AppDelegate.pendingSchemeURLCount(), 1)
        AppDelegate.cancelBufferedDispatches(coordinator: coordinator)
        XCTAssertEqual(AppDelegate.pendingSchemeURLCount(), 0)
    }

    // MARK: - 5. Busy-Queue Counter/Tab Preservation & Tracked Pipeline Execution

    @MainActor
    func testBusyQueuePreservationSelectedTabAndTrackedPipelineDispatch() async throws {
        let appState = makeIsolatedAppState()
        appState.selectedTab = .history

        let fileA = try makePNG(named: "busy_a.png")
        let fileB = try makePNG(named: "busy_b.png")
        let token = try tokenStore.ensureActiveToken()
        let extToken = QuickActionManifestDispatchToken(
            tokenID: token.tokenID, secretHex: token.secretHex, issuedAt: token.issuedAt, expiresAt: token.expiresAt
        )

        // Register a temporary pinned pipeline
        let pipeline = AutomationPipeline(
            name: "WaveD Test Pipeline",
            isPinnedForQuickActions: true,
            steps: [PipelineStep(kind: .stripMetadata)]
        )
        PipelineManager.shared.save(pipeline)
        defer {
            PipelineManager.shared.delete(id: pipeline.id)
        }

        let coordinator = URLSchemeHandoffCoordinator()
        coordinator.tokenStore = tokenStore
        coordinator.dispatchDirectoryProvider = { [weak self] in self?.dispatchDir }

        // Gate pipeline execution so we can observe tracked task lifecycle and cancel or complete cleanly
        final class PipelineGate: @unchecked Sendable {
            private let lock = NSLock()
            private var continuation: CheckedContinuation<Void, Error>?
            var executedURLs: [URL] = []

            func record(_ url: URL) {
                lock.lock()
                executedURLs.append(url)
                lock.unlock()
            }

            func storeContinuation(_ cont: CheckedContinuation<Void, Error>) {
                lock.lock()
                continuation = cont
                lock.unlock()
            }

            func run(url: URL) async throws {
                record(url)
                try await withCheckedThrowingContinuation { cont in
                    storeContinuation(cont)
                }
            }

            func finish() {
                lock.lock()
                let cont = continuation
                continuation = nil
                lock.unlock()
                cont?.resume()
            }
        }

        let gate = PipelineGate()
        coordinator.pipelineRunnerOverride = { _, inputURL, _ in
            try await gate.run(url: inputURL)
            return PipelineRunResult(
                inputURL: inputURL,
                outputURL: inputURL,
                outputFormat: .png,
                executedStepsCount: 1,
                duration: 0.01,
                warnings: []
            )
        }

        var notifications: [(String, Int, Int)] = []
        coordinator.completionNotificationHandler = { name, ok, fail in
            notifications.append((name, ok, fail))
        }

        let shortcut = QuickActionPinnedShortcut(id: pipeline.id, name: pipeline.name, kind: "pipeline", icon: "bolt", subtitle: nil)
        guard case .success(let builtPipe) = QuickActionURLRouter.writeSignedDispatchTicket(
            for: [fileA], action: "pinned", shortcut: shortcut, token: extToken, dispatchDirectory: dispatchDir
        ) else {
            return XCTFail("Failed to create pinned pipeline ticket")
        }

        coordinator.handleIncomingURL(builtPipe.dispatchURL, appState: appState)
        try? await Task.sleep(nanoseconds: 40_000_000)

        // Tracked task is active, selectedTab is preserved (.history)
        XCTAssertEqual(coordinator.activePipelineTaskCount, 1)
        XCTAssertEqual(appState.selectedTab, .history)

        // Append general queue file while pipeline is active -> selectedTab still preserved
        guard case .success(let builtOpen) = QuickActionURLRouter.writeSignedDispatchTicket(
            for: [fileB], action: "open", token: extToken, dispatchDirectory: dispatchDir
        ) else {
            return XCTFail("Failed to create open ticket")
        }
        coordinator.handleIncomingURL(builtOpen.dispatchURL, appState: appState)
        XCTAssertEqual(appState.selectedTab, .history)
        XCTAssertEqual(appState.droppedFiles.count, 1)

        // Complete pipeline -> tracked task cleans up and completion notification fires
        gate.finish()
        try? await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertEqual(coordinator.activePipelineTaskCount, 0)
        XCTAssertTrue(notifications.contains { $0.0 == pipeline.name && $0.1 == 1 && $0.2 == 0 })
    }

    // MARK: - 6. <= 100 File Limit, UTF-8 Byte Bound Chunking & Canonical Symlink Dedup

    func testMultiFileLimitsUTF8ByteBoundsChunkingAndCanonicalDedup() throws {
        // Create 101 small files to test strict > 100 rejection (never silently truncate)
        var manyFiles: [URL] = []
        for idx in 0..<101 {
            let f = tempDir.appendingPathComponent("batch_\(idx).txt")
            try Data("x".utf8).write(to: f)
            manyFiles.append(f)
        }

        let overLimit = QuickActionURLRouter.makeChunkedSafeOpenSchemeURLs(for: manyFiles)
        XCTAssertEqual(overLimit, .failure(.tooManyFiles(count: 101, limit: 100)))

        // Deterministic chunking under conservative UTF-8 byte bound
        let sixFiles = Array(manyFiles.prefix(6))
        let singleURLBytes = try XCTUnwrap(QuickActionURLRouter.makeSafeOpenSchemeURL(for: [sixFiles[0]])).absoluteString.utf8.count
        let tightCap = singleURLBytes + 40 // fits 1 file per chunk, forcing 6 chunks
        let chunkedResult = QuickActionURLRouter.makeChunkedSafeOpenSchemeURLs(for: sixFiles, maxUTF8Bytes: tightCap)
        guard case .success(let chunks) = chunkedResult else {
            return XCTFail("Expected deterministic chunking to succeed, got \(chunkedResult)")
        }
        XCTAssertGreaterThan(chunks.count, 1)
        for chunkURL in chunks {
            XCTAssertLessThanOrEqual(chunkURL.absoluteString.utf8.count, tightCap)
        }

        // Single path exceeding cap -> explicit payloadTooLarge rejection
        let impossibleCap = QuickActionURLRouter.makeChunkedSafeOpenSchemeURLs(for: [sixFiles[0]], maxUTF8Bytes: 24)
        if case .failure(.payloadTooLarge) = impossibleCap {
            // Expected
        } else {
            XCTFail("Expected payloadTooLarge error, got \(impossibleCap)")
        }

        // Canonicalization deduplicates /tmp/... and /private/tmp/... aliases
        let tmpName = "lc-m53-dedup-\(UUID().uuidString).txt"
        let aliasA = URL(fileURLWithPath: "/tmp/\(tmpName)")
        let aliasB = URL(fileURLWithPath: "/private/tmp/\(tmpName)")
        try Data("dedup".utf8).write(to: aliasB)
        defer { try? FileManager.default.removeItem(at: aliasB) }

        let dedupBatch = QuickActionURLRouter.validateInputFileURLs([aliasA, aliasB])
        XCTAssertEqual(dedupBatch.validURLs.count, 1)
        XCTAssertEqual(dedupBatch.validURLs[0].path, aliasB.resolvingSymlinksInPath().standardizedFileURL.path)
    }

    // MARK: - 7. EN & TR 820x580 Compact Layout Verification

    @MainActor
    func testWaveDModifiedSurfacesRenderCleanlyAt820x580InENAndTR() {
        let locales = [Locale(identifier: "en_US"), Locale(identifier: "tr_TR")]
        let appState = makeIsolatedAppState()

        for locale in locales {
            let views: [AnyView] = [
                AnyView(
                    JobsCenterView()
                        .environmentObject(appState)
                        .environment(\.locale, locale)
                        .frame(width: 820, height: 580)
                ),
                AnyView(
                    PresetManagerView()
                        .environmentObject(appState)
                        .environment(\.locale, locale)
                        .frame(width: 820, height: 580)
                ),
                AnyView(
                    ImageComparisonView(
                        sourceURL: nil,
                        outputFormat: .jxl,
                        config: ImageToolboxConfig(),
                        snapshot: nil,
                        isLoading: false,
                        statusText: "",
                        onRefresh: {},
                        onCancel: {}
                    )
                    .environment(\.locale, locale)
                    .frame(width: 820, height: 580)
                ),
                AnyView(
                    AudioStudioEnhancerView()
                        .environment(\.locale, locale)
                        .frame(width: 820, height: 580)
                )
            ]

            for root in views {
                let host = NSHostingView(rootView: root)
                host.frame = NSRect(x: 0, y: 0, width: 820, height: 580)
                host.layoutSubtreeIfNeeded()
                XCTAssertGreaterThan(host.fittingSize.width, 0)
                XCTAssertGreaterThan(host.fittingSize.height, 0)
            }
        }
    }
}
