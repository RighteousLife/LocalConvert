import Foundation

enum OfficeFontConfigBuilder: Sendable {
    struct PreparedFontEnvironment: Sendable, Equatable {
        let fontConfigFileURL: URL
        let cacheDirectoryURL: URL
        let registryModificationsURL: URL
        let searchDirectories: [URL]
        let environmentOverrides: [String: String]
    }

    static let metricSubstitutionPairs: [(from: String, to: String)] = [
        ("Calibri", "Carlito"),
        ("Cambria", "Caladea"),
        ("Arial", "Liberation Sans"),
        ("Arial Narrow", "Liberation Sans Narrow"),
        ("Times New Roman", "Liberation Serif"),
        ("Courier New", "Liberation Mono"),
        ("Consolas", "Liberation Mono"),
        ("Aptos", "Carlito"),
        ("Segoe UI", "Liberation Sans")
    ]

    private static let hostMSOfficeDFontRelativePaths: [String] = [
        "/Applications/Microsoft Word.app/Contents/Resources/DFonts",
        "/Applications/Microsoft PowerPoint.app/Contents/Resources/DFonts",
        "/Applications/Microsoft Excel.app/Contents/Resources/DFonts"
    ]

    /// Returns the bundled LibreOffice TrueType font directory for `sofficePath` if it exists.
    static func bundledLibreOfficeFontDirectory(forSofficePath sofficePath: String) -> URL? {
        let candidate = URL(fileURLWithPath: sofficePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("Resources/fonts/truetype", isDirectory: true)
        return directoryExists(at: candidate) ? candidate : nil
    }

    /// Discovers existing read-only Microsoft Office `DFonts` directories installed under `/Applications`.
    static func discoverHostMicrosoftOfficeFontDirectories() -> [URL] {
        hostMSOfficeDFontRelativePaths.compactMap { path in
            let url = URL(fileURLWithPath: path, isDirectory: true)
            return directoryExists(at: url) ? url : nil
        }
    }

    /// Renders a Fontconfig XML configuration with existing font directories, cache directory,
    /// and metric-compatible family substitution aliases.
    static func renderFontConfigXML(fontDirectories: [URL], cacheDirectory: URL) -> String {
        var lines: [String] = [
            "<?xml version=\"1.0\"?>",
            "<!DOCTYPE fontconfig SYSTEM \"urn:fontconfig:fonts.dtd\">",
            "<fontconfig>"
        ]

        for directory in fontDirectories where directoryExists(at: directory) {
            lines.append("  <dir>\(escapeXML(directory.path))</dir>")
        }

        lines.append("  <cachedir>\(escapeXML(cacheDirectory.path))</cachedir>")

        for pair in metricSubstitutionPairs {
            lines.append("  <alias>")
            lines.append("    <family>\(escapeXML(pair.from))</family>")
            lines.append("    <prefer>")
            lines.append("      <family>\(escapeXML(pair.to))</family>")
            lines.append("    </prefer>")
            lines.append("  </alias>")
        }

        lines.append("</fontconfig>")
        return lines.joined(separator: "\n") + "\n"
    }

    /// Renders LibreOffice `registrymodifications.xcu` enabling font substitution and registering
    /// metric-compatible substitution pairs.
    static func renderRegistryModificationsXCU() -> String {
        var lines: [String] = [
            "<?xml version=\"1.0\" encoding=\"UTF-8\"?>",
            "<oor:items xmlns:oor=\"http://openoffice.org/2001/registry\" xmlns:xs=\"http://www.w3.org/2001/XMLSchema\">",
            "  <item oor:path=\"/org.openoffice.Office.Common/Font/Substitution\">",
            "    <prop oor:name=\"Replacement\" oor:op=\"fuse\">",
            "      <value>true</value>",
            "    </prop>",
            "  </item>",
            "  <item oor:path=\"/org.openoffice.Office.Common/Font/Substitution/FontPairs\">"
        ]

        for (index, pair) in metricSubstitutionPairs.enumerated() {
            let nodeName = "pair_\(index)"
            lines.append("    <node oor:name=\"\(escapeXML(nodeName))\" oor:op=\"replace\">")
            lines.append("      <prop oor:name=\"ReplaceFont\" oor:op=\"fuse\">")
            lines.append("        <value>\(escapeXML(pair.from))</value>")
            lines.append("      </prop>")
            lines.append("      <prop oor:name=\"SubstituteFont\" oor:op=\"fuse\">")
            lines.append("        <value>\(escapeXML(pair.to))</value>")
            lines.append("      </prop>")
            lines.append("      <prop oor:name=\"Always\" oor:op=\"fuse\">")
            lines.append("        <value>false</value>")
            lines.append("      </prop>")
            lines.append("      <prop oor:name=\"OnScreenOnly\" oor:op=\"fuse\">")
            lines.append("        <value>false</value>")
            lines.append("      </prop>")
            lines.append("    </node>")
        }

        lines.append("  </item>")
        lines.append("</oor:items>")
        return lines.joined(separator: "\n") + "\n"
    }

    /// Prepares an isolated Fontconfig and LibreOffice user-profile font substitution environment
    /// for a single conversion job.
    static func prepareJobEnvironment(
        in tempRoot: URL,
        profileDirectory: URL,
        sofficePath: String,
        extractedFontDirectory: URL? = nil
    ) throws -> PreparedFontEnvironment {
        var candidates: [URL] = []

        if let extractedFontDirectory,
           directoryExists(at: extractedFontDirectory),
           directoryHasContents(at: extractedFontDirectory) {
            candidates.append(extractedFontDirectory)
        }

        if let bundledDir = bundledLibreOfficeFontDirectory(forSofficePath: sofficePath) {
            candidates.append(bundledDir)
        }

        candidates.append(contentsOf: discoverHostMicrosoftOfficeFontDirectories())
        candidates.append(URL(fileURLWithPath: "/Library/Fonts", isDirectory: true))
        candidates.append(URL(fileURLWithPath: "/System/Library/Fonts", isDirectory: true))
        candidates.append(
            FileManager.default.homeDirectoryForCurrentUser
                .appendingPathComponent("Library/Fonts", isDirectory: true)
        )

        var seenPaths: Set<String> = []
        var searchDirectories: [URL] = []
        for dir in candidates {
            guard directoryExists(at: dir) else { continue }
            let standardized = dir.standardizedFileURL.path
            if seenPaths.insert(standardized).inserted {
                searchDirectories.append(dir)
            }
        }

        let cacheDirectory = tempRoot.appendingPathComponent("fc-cache", isDirectory: true)
        try FileManager.default.createDirectory(at: cacheDirectory, withIntermediateDirectories: true)

        let fontsConfURL = tempRoot.appendingPathComponent("fonts.conf")
        let fontConfigXML = renderFontConfigXML(
            fontDirectories: searchDirectories,
            cacheDirectory: cacheDirectory
        )
        try fontConfigXML.write(to: fontsConfURL, atomically: true, encoding: .utf8)

        let userProfileDirectory = profileDirectory.appendingPathComponent("user", isDirectory: true)
        try FileManager.default.createDirectory(at: userProfileDirectory, withIntermediateDirectories: true)

        let registryModificationsURL = userProfileDirectory.appendingPathComponent("registrymodifications.xcu")
        let registryXCU = renderRegistryModificationsXCU()
        try registryXCU.write(to: registryModificationsURL, atomically: true, encoding: .utf8)

        let environmentOverrides: [String: String] = [
            "FONTCONFIG_FILE": fontsConfURL.path,
            "XDG_CACHE_HOME": cacheDirectory.path
        ]

        return PreparedFontEnvironment(
            fontConfigFileURL: fontsConfURL,
            cacheDirectoryURL: cacheDirectory,
            registryModificationsURL: registryModificationsURL,
            searchDirectories: searchDirectories,
            environmentOverrides: environmentOverrides
        )
    }

    private static func directoryExists(at url: URL) -> Bool {
        var isDirectory: ObjCBool = false
        return FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) && isDirectory.boolValue
    }

    private static func directoryHasContents(at url: URL) -> Bool {
        guard let items = try? FileManager.default.contentsOfDirectory(atPath: url.path) else {
            return false
        }
        return !items.isEmpty
    }

    private static func escapeXML(_ string: String) -> String {
        string
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "'", with: "&apos;")
    }
}
