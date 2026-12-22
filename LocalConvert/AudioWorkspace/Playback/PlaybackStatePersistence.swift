import Foundation

struct PersistedPlaybackState: Codable, Equatable, Sendable {
    var schemaVersion: Int = 1
    var queue: PlaybackQueue
    var session: PlaybackSession
    var savedAt: Date
}

actor PlaybackStatePersistence {
    private let customStateURL: URL?
    private(set) var lastPersistenceError: String? = nil
    private(set) var lastQuarantinedBackupURL: URL? = nil

    init(stateFileURL: URL? = nil) {
        self.customStateURL = stateFileURL
    }

    var stateURL: URL {
        customStateURL ?? AppStoragePaths.audioPlayerStateURL
    }

    func save(queue: PlaybackQueue, session: PlaybackSession) throws {
        var sanitizedSession = session
        // Never persist `.playing` or `.loading` as an active launch trigger.
        if sanitizedSession.activeAssetID != nil {
            sanitizedSession.playbackState = .paused
        } else {
            sanitizedSession.playbackState = .stopped
        }

        let payload = PersistedPlaybackState(
            schemaVersion: 1,
            queue: queue,
            session: sanitizedSession,
            savedAt: Date()
        )

        let url = stateURL
        let parent = url.deletingLastPathComponent()
        let fm = FileManager.default
        try fm.createDirectory(at: parent, withIntermediateDirectories: true)

        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(payload)

        let tmp = parent.appendingPathComponent(".\(url.lastPathComponent)-\(UUID().uuidString).tmp")
        try data.write(to: tmp, options: .atomic)
        if fm.fileExists(atPath: url.path) {
            _ = try fm.replaceItemAt(url, withItemAt: tmp)
        } else {
            try fm.moveItem(at: tmp, to: url)
        }
    }

    /// Loads saved state and guarantees restored playbackState never causes unsolicited auto-playback.
    /// On unreadable/corrupt JSON or unsupported schema, quarantines the corrupt file safely (preserving
    /// the original file if quarantine fails) before returning `nil`.
    func loadRestoredState() -> PersistedPlaybackState? {
        let fm = FileManager.default
        let url = stateURL
        lastPersistenceError = nil
        lastQuarantinedBackupURL = nil

        guard fm.fileExists(atPath: url.path) else {
            return nil
        }

        do {
            let data = try Data(contentsOf: url)
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            var payload = try decoder.decode(PersistedPlaybackState.self, from: data)
            guard payload.schemaVersion >= 1 else {
                throw ConversionError.invalidInput("Unsupported playback state schema version (\(payload.schemaVersion)).")
            }
            if payload.session.activeAssetID != nil {
                payload.session.playbackState = .paused
            } else {
                payload.session.playbackState = .stopped
            }
            return payload
        } catch {
            let quarantineResult = CorruptStoreQuarantine.quarantine(fileURL: url, fileManager: fm)
            switch quarantineResult {
            case .quarantined(let backupURL):
                lastQuarantinedBackupURL = backupURL
                lastPersistenceError = "Corrupt playback state file was quarantined to \(backupURL.lastPathComponent)."
            case .failed(_, let reason):
                lastPersistenceError = "Playback state file could not be read and quarantine failed (\(reason)); original file preserved."
            }
            return nil
        }
    }

    func clear() {
        try? FileManager.default.removeItem(at: stateURL)
    }
}
