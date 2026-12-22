import Foundation

/// Centralized, testable source of truth for LocalConvert's marketing and build versions.
/// Always prefers valid `Bundle` metadata and falls back to the current release constants
/// only when a key is missing, empty, or contains an unexpanded Xcode build placeholder (`$(...)`).
struct AppVersionInfo: Equatable, Sendable {

    static let fallbackMarketingVersion = "2.4.0"
    static let fallbackBuildVersion = "8"

    let marketingVersion: String
    let buildVersion: String

    var displayVersionString: String {
        "\(marketingVersion) (Build \(buildVersion))"
    }

    init(
        marketingVersion: String = fallbackMarketingVersion,
        buildVersion: String = fallbackBuildVersion
    ) {
        self.marketingVersion = Self.normalizedValue(marketingVersion, fallback: Self.fallbackMarketingVersion)
        self.buildVersion = Self.normalizedValue(buildVersion, fallback: Self.fallbackBuildVersion)
    }

    static func resolve(
        from infoDictionary: [String: Any]?,
        fallbackMarketing: String = fallbackMarketingVersion,
        fallbackBuild: String = fallbackBuildVersion
    ) -> AppVersionInfo {
        let rawMarketing = infoDictionary?["CFBundleShortVersionString"] as? String
        let rawBuild = infoDictionary?["CFBundleVersion"] as? String
        return AppVersionInfo(
            marketingVersion: normalizedValue(rawMarketing, fallback: fallbackMarketing),
            buildVersion: normalizedValue(rawBuild, fallback: fallbackBuild)
        )
    }

    static func resolve(from bundle: Bundle = .main) -> AppVersionInfo {
        resolve(from: bundle.infoDictionary)
    }

    static func current(bundle: Bundle = .main) -> AppVersionInfo {
        resolve(from: bundle)
    }

    static func marketingVersion(from bundle: Bundle = .main) -> String {
        resolve(from: bundle).marketingVersion
    }

    static func buildVersion(from bundle: Bundle = .main) -> String {
        resolve(from: bundle).buildVersion
    }

    private static func normalizedValue(_ raw: String?, fallback: String) -> String {
        guard let raw else { return fallback }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              !trimmed.hasPrefix("$("),
              !trimmed.contains("$("),
              !trimmed.contains("MARKETING_VERSION"),
              !trimmed.contains("CURRENT_PROJECT_VERSION") else {
            return fallback
        }
        return trimmed
    }
}
