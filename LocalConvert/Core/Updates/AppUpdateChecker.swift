import Foundation

// MARK: - Update Check State

/// Represents the lifecycle state of an opt-in GitHub Releases update check.
enum AppUpdateCheckState: Equatable, Sendable {
    case idle
    case checking
    case upToDate(UpdateCheckResult)
    case updateAvailable(UpdateCheckResult)
    case failed(String)
}

// MARK: - URLSession Transport

/// Opt-in `URLSession` transport for GitHub Releases API checks with an explicit app User-Agent.
struct AppUpdateCheckURLSessionTransport: UpdateCheckTransport, Sendable {
    private let userAgent: String

    init(
        version: String = AppVersionInfo.current().marketingVersion
    ) {
        let trimmed = version.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedVersion = AppVersionInfo.resolve(
            from: ["CFBundleShortVersionString": trimmed]
        ).marketingVersion
        self.userAgent = "LocalConvert/\(resolvedVersion) (macOS; arm64)"
    }

    func fetchLatestReleaseData(from url: URL) async throws -> (Data, URLResponse) {
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.timeoutInterval = 12
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        return try await URLSession.shared.data(for: request)
    }
}

// MARK: - App Update Checker

/// Opt-in update checker that queries GitHub Releases only when explicitly requested by the user.
/// Never runs automatic background checks or timers.
@MainActor
final class AppUpdateChecker: ObservableObject {

    static let shared = AppUpdateChecker()
    static let defaultReleasesEndpoint = URL(string: "https://api.github.com/repos/RighteousLife/LocalConvert/releases/latest")!

    @Published private(set) var state: AppUpdateCheckState = .idle
    @Published private(set) var isChecking: Bool = false
    @Published private(set) var lastResult: UpdateCheckResult?
    @Published private(set) var lastErrorMessage: String?
    @Published private(set) var lastCheckedAt: Date?

    private let transport: any UpdateCheckTransport
    private let endpointURL: URL
    private let currentVersionProvider: @Sendable () -> String
    private let currentBuildProvider: @Sendable () -> String

    private var activeCheckTask: Task<UpdateCheckResult, Error>?
    private var activeCheckID: UUID?
    private var stateBeforeActiveCheck: AppUpdateCheckState = .idle

    init(
        transport: (any UpdateCheckTransport)? = nil,
        endpointURL: URL = AppUpdateChecker.defaultReleasesEndpoint,
        currentVersionProvider: @escaping @Sendable () -> String = {
            AppVersionInfo.current().marketingVersion
        },
        currentBuildProvider: @escaping @Sendable () -> String = {
            AppVersionInfo.current().buildVersion
        }
    ) {
        self.endpointURL = endpointURL
        self.currentVersionProvider = currentVersionProvider
        self.currentBuildProvider = currentBuildProvider
        self.transport = transport ?? AppUpdateCheckURLSessionTransport(version: currentVersionProvider())
    }

    var currentVersionString: String {
        Self.normalizedVersionString(currentVersionProvider())
    }

    var currentBuildString: String {
        let trimmed = currentBuildProvider().trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? AppVersionInfo.fallbackBuildVersion : trimmed
    }

    // MARK: - Version Comparison

    /// Compares two version strings using `SemanticVersion` with a safe numeric fallback.
    nonisolated static func compareVersions(_ lhs: String, _ rhs: String) -> ComparisonResult {
        if let lhsSemver = SemanticVersion(parsing: lhs),
           let rhsSemver = SemanticVersion(parsing: rhs) {
            if lhsSemver < rhsSemver { return .orderedAscending }
            if rhsSemver < lhsSemver { return .orderedDescending }
            return .orderedSame
        }

        if let lhsParts = numericDotComponents(from: lhs),
           let rhsParts = numericDotComponents(from: rhs) {
            return compareNumericComponents(lhsParts, rhsParts)
        }

        let cleanLHS = strippedVersionCore(lhs)
        let cleanRHS = strippedVersionCore(rhs)
        if cleanLHS.isEmpty && cleanRHS.isEmpty { return .orderedSame }
        if cleanLHS.isEmpty { return .orderedAscending }
        if cleanRHS.isEmpty { return .orderedDescending }
        return cleanLHS.compare(cleanRHS, options: [.numeric, .caseInsensitive])
    }

    /// Returns `true` only when `candidate` represents a strictly newer version than `current`.
    nonisolated static func isVersion(_ candidate: String, newerThan current: String) -> Bool {
        if let candidateSemver = SemanticVersion(parsing: candidate),
           let currentSemver = SemanticVersion(parsing: current) {
            return currentSemver < candidateSemver
        }

        if let candidateParts = numericDotComponents(from: candidate),
           let currentParts = numericDotComponents(from: current) {
            return compareNumericComponents(currentParts, candidateParts) == .orderedAscending
        }

        return false
    }

    nonisolated static func normalizedVersionString(_ raw: String) -> String {
        if let parsed = SemanticVersion(parsing: raw) {
            return parsed.normalizedString
        }
        return strippedVersionCore(raw)
    }

    // MARK: - Update Check Execution

    /// Performs a single user-initiated GitHub Releases check, cancelling any prior in-flight check.
    @discardableResult
    func checkForUpdates() async throws -> UpdateCheckResult {
        activeCheckTask?.cancel()
        activeCheckTask = nil

        if state != .checking {
            stateBeforeActiveCheck = state
        }

        let checkID = UUID()
        activeCheckID = checkID
        isChecking = true
        lastErrorMessage = nil
        state = .checking

        let transport = self.transport
        let endpointURL = self.endpointURL
        let rawCurrentVersion = self.currentVersionProvider()

        let task = Task<UpdateCheckResult, Error> {
            try Task.checkCancellation()
            let result = try await Self.fetchAndEvaluateRelease(
                transport: transport,
                endpointURL: endpointURL,
                rawCurrentVersion: rawCurrentVersion
            )
            try Task.checkCancellation()
            return result
        }
        activeCheckTask = task

        do {
            let result = try await withTaskCancellationHandler {
                try await task.value
            } onCancel: {
                task.cancel()
            }

            guard activeCheckID == checkID else {
                throw CancellationError()
            }

            activeCheckTask = nil
            activeCheckID = nil
            isChecking = false
            lastErrorMessage = nil
            lastResult = result
            lastCheckedAt = result.checkedAt
            state = result.isUpdateAvailable ? .updateAvailable(result) : .upToDate(result)
            stateBeforeActiveCheck = state
            return result
        } catch {
            let isCurrentCheck = (activeCheckID == checkID)
            if isCurrentCheck {
                activeCheckTask = nil
                activeCheckID = nil
                isChecking = false
            }

            if Self.isCancellationError(error) || Task.isCancelled {
                if isCurrentCheck {
                    lastErrorMessage = nil
                    state = stateBeforeActiveCheck
                }
                throw CancellationError()
            }

            if isCurrentCheck {
                let message = Self.localizedErrorMessage(for: error)
                lastErrorMessage = message
                state = .failed(message)
            }
            throw error
        }
    }

    /// Cancels any active update check and restores the previous non-checking state cleanly.
    func cancelCheck() {
        guard isChecking || activeCheckTask != nil else { return }
        activeCheckTask?.cancel()
        activeCheckTask = nil
        activeCheckID = nil
        isChecking = false
        lastErrorMessage = nil
        state = stateBeforeActiveCheck
    }

    // MARK: - Private Helpers

    private nonisolated static func fetchAndEvaluateRelease(
        transport: any UpdateCheckTransport,
        endpointURL: URL,
        rawCurrentVersion: String
    ) async throws -> UpdateCheckResult {
        guard endpointURL.scheme?.lowercased() == "https" else {
            throw UpdateCheckError.insecureReleaseURL(endpointURL.absoluteString)
        }

        let (data, response) = try await transport.fetchLatestReleaseData(from: endpointURL)
        try Task.checkCancellation()

        if let responseURL = response.url,
           let scheme = responseURL.scheme?.lowercased(),
           scheme != "https" {
            throw UpdateCheckError.insecureReleaseURL(responseURL.absoluteString)
        }

        if let http = response as? HTTPURLResponse,
           !(200...299).contains(http.statusCode) {
            throw UpdateCheckError.httpStatusError(http.statusCode)
        }

        let payload: GitHubReleasePayload
        do {
            payload = try JSONDecoder().decode(GitHubReleasePayload.self, from: data)
        } catch {
            throw UpdateCheckError.invalidReleasePayload(error.localizedDescription)
        }

        let trimmedTag = payload.tagName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedTag.isEmpty else {
            throw UpdateCheckError.invalidReleasePayload("Missing release tag.")
        }

        guard let releaseURL = URL(string: payload.htmlURL),
              releaseURL.scheme?.lowercased() == "https" else {
            throw UpdateCheckError.insecureReleaseURL(payload.htmlURL)
        }

        let normalizedCurrent = normalizedVersionString(rawCurrentVersion)
        let normalizedLatest = normalizedVersionString(trimmedTag)
        let updateAvailable = isVersion(trimmedTag, newerThan: rawCurrentVersion)
        let releaseNotes = formatReleaseNotesSummary(payload.body)

        return UpdateCheckResult(
            currentVersion: normalizedCurrent,
            latestVersion: normalizedLatest,
            isUpdateAvailable: updateAvailable,
            releaseURL: releaseURL,
            releaseNotesSummary: releaseNotes,
            checkedAt: Date()
        )
    }

    private nonisolated static func formatReleaseNotesSummary(_ body: String?) -> String? {
        guard let body else { return nil }
        let trimmed = body.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        let maxCharacters = 4000
        if trimmed.count <= maxCharacters {
            return trimmed
        }
        return String(trimmed.prefix(maxCharacters)) + "…"
    }

    private nonisolated static func strippedVersionCore(_ raw: String) -> String {
        var trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("v") || trimmed.hasPrefix("V") {
            trimmed.removeFirst()
        }
        if let plusIndex = trimmed.firstIndex(of: "+") {
            trimmed = String(trimmed[..<plusIndex])
        }
        return trimmed.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private nonisolated static func numericDotComponents(from raw: String) -> [Int]? {
        let core = strippedVersionCore(raw)
        guard !core.isEmpty else { return nil }
        let parts = core.split(separator: ".", omittingEmptySubsequences: false)
        guard !parts.isEmpty else { return nil }
        var values: [Int] = []
        values.reserveCapacity(parts.count)
        for part in parts {
            guard let num = Int(part), num >= 0 else { return nil }
            values.append(num)
        }
        return values
    }

    private nonisolated static func compareNumericComponents(_ lhs: [Int], _ rhs: [Int]) -> ComparisonResult {
        let count = max(lhs.count, rhs.count)
        for index in 0..<count {
            let l = index < lhs.count ? lhs[index] : 0
            let r = index < rhs.count ? rhs[index] : 0
            if l < r { return .orderedAscending }
            if l > r { return .orderedDescending }
        }
        return .orderedSame
    }

    private nonisolated static func isCancellationError(_ error: Error) -> Bool {
        if error is CancellationError {
            return true
        }
        if let urlError = error as? URLError, urlError.code == .cancelled {
            return true
        }
        return false
    }

    private nonisolated static func localizedErrorMessage(for error: Error) -> String {
        if let updateError = error as? UpdateCheckError {
            switch updateError {
            case .httpStatusError(403), .httpStatusError(429):
                return String(localized: "GitHub API rate limit reached. Please try again later or visit GitHub Releases directly.")
            default:
                return updateError.localizedDescription
            }
        }

        if let urlError = error as? URLError {
            switch urlError.code {
            case .notConnectedToInternet:
                return String(localized: "No internet connection. LocalConvert runs offline, and checking for updates requires an internet connection.")
            case .timedOut:
                return String(localized: "The update check timed out while contacting GitHub Releases. Please try again.")
            case .cannotFindHost, .cannotConnectToHost, .networkConnectionLost, .dnsLookupFailed:
                return String(localized: "Could not reach GitHub Releases. Please check your network connection and try again.")
            default:
                return urlError.localizedDescription
            }
        }

        return error.localizedDescription
    }
}

// MARK: - Sheet Controller

/// Coordinates presentation of `UpdateCheckSheetView` from menus, settings, or command palette.
@MainActor
final class UpdateCheckSheetController: ObservableObject {
    static let shared = UpdateCheckSheetController()

    @Published var isPresented: Bool = false

    private let checker: AppUpdateChecker

    init(checker: AppUpdateChecker = .shared) {
        self.checker = checker
    }

    /// Opens the update sheet and starts a user-initiated check for updates.
    func presentAndCheck() {
        isPresented = true
        Task { @MainActor [checker] in
            _ = try? await checker.checkForUpdates()
        }
    }
}
