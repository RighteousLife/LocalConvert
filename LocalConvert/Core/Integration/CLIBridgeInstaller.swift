import Foundation
import Darwin
import os.log

// MARK: - CLI Bridge Errors & Result

enum CLIBridgeError: Error, LocalizedError, Equatable, Sendable {
    case invalidBaseDirectory(URL)
    case writeFailed(String)
    case permissionUpdateFailed(String)
    case removalFailed(String)

    var errorDescription: String? {
        switch self {
        case .invalidBaseDirectory(let url):
            return String(localized: "Cannot install CLI helper into invalid directory: \(url.path)")
        case .writeFailed(let detail):
            return String(localized: "Failed to install localconvert CLI helper: \(detail)")
        case .permissionUpdateFailed(let detail):
            return String(localized: "Failed to mark localconvert CLI helper as executable: \(detail)")
        case .removalFailed(let detail):
            return String(localized: "Failed to remove localconvert CLI helper: \(detail)")
        }
    }
}

struct CLIBridgeInstallStatus: Equatable, Sendable {
    let scriptURL: URL
    let isInstalled: Bool
    let isExecutable: Bool
    let isBinDirectoryInPATH: Bool
    let resolvedAppPath: String
}

struct CLISystemLinkStatus: Equatable, Sendable {
    let linkURL: URL
    let isLinked: Bool
    let isDirectoryWritable: Bool
    let manualCommand: String
}

// MARK: - CLI Bridge Installer

/// Installs and removes a lightweight `~/.local/bin/localconvert` bash/zsh launcher script
/// that opens `LocalConvert.app` for GUI file queueing or executes headless CLI subcommands.
struct CLIBridgeInstaller: Sendable {

    static let shared = CLIBridgeInstaller()
    static let commandName = "localconvert"
    static let systemSymlinkURL = URL(fileURLWithPath: "/usr/local/bin/localconvert")
    private static let logger = Logger(subsystem: "com.localconvert.app", category: "CLIBridgeInstaller")

    let baseDirectory: URL
    let appBundlePathOverride: String?
    private let targetSystemSymlinkURL: URL

    init(
        baseDirectory: URL = FileManager.default.homeDirectoryForCurrentUser,
        appBundlePathOverride: String? = nil,
        systemSymlinkURL: URL = CLIBridgeInstaller.systemSymlinkURL
    ) {
        self.baseDirectory = baseDirectory.standardizedFileURL
        self.appBundlePathOverride = appBundlePathOverride
        self.targetSystemSymlinkURL = systemSymlinkURL.standardizedFileURL
    }

    var binDirectoryURL: URL {
        baseDirectory
            .appendingPathComponent(".local", isDirectory: true)
            .appendingPathComponent("bin", isDirectory: true)
    }

    var scriptURL: URL {
        binDirectoryURL.appendingPathComponent(Self.commandName, isDirectory: false)
    }

    var isInstalled: Bool {
        let fm = FileManager.default
        var isDirectory: ObjCBool = false
        guard fm.fileExists(atPath: scriptURL.path, isDirectory: &isDirectory),
              !isDirectory.boolValue else {
            return false
        }
        return fm.isExecutableFile(atPath: scriptURL.path)
    }

    func status(environment: [String: String] = ProcessInfo.processInfo.environment) -> CLIBridgeInstallStatus {
        let fm = FileManager.default
        var isDir: ObjCBool = false
        let exists = fm.fileExists(atPath: scriptURL.path, isDirectory: &isDir) && !isDir.boolValue
        let executable = exists && fm.isExecutableFile(atPath: scriptURL.path)
        let pathEntries = (environment["PATH"] ?? "")
            .split(separator: ":")
            .map { URL(fileURLWithPath: String($0), isDirectory: true).standardizedFileURL.path }
        let binPath = binDirectoryURL.standardizedFileURL.path
        let inPATH = pathEntries.contains(binPath)

        return CLIBridgeInstallStatus(
            scriptURL: scriptURL,
            isInstalled: exists && executable,
            isExecutable: executable,
            isBinDirectoryInPATH: inPATH,
            resolvedAppPath: resolvedAppBundlePath()
        )
    }

    func resolvedAppBundlePath() -> String {
        if let override = appBundlePathOverride?.trimmingCharacters(in: .whitespacesAndNewlines),
           !override.isEmpty {
            return override
        }

        let mainBundleURL = Bundle.main.bundleURL.standardizedFileURL
        if mainBundleURL.pathExtension == "app",
           !mainBundleURL.path.contains(".xctest") {
            return mainBundleURL.path
        }

        let applicationsPath = "/Applications/LocalConvert.app"
        if FileManager.default.fileExists(atPath: applicationsPath) {
            return applicationsPath
        }

        return "LocalConvert"
    }

    func renderLauncherScript() -> String {
        let escapedAppPath = Self.singleQuotedShellLiteral(resolvedAppBundlePath())
        return """
        #!/usr/bin/env bash
        set -euo pipefail

        usage() {
          printf "Usage: localconvert [--] [file ...]\\n"
          printf "       localconvert <command> [options] [file ...]\\n\\n"
          printf "Commands:\\n"
          printf "  convert     Batch-convert files or directories headlessly (--to, -o, --quality, --preserve-structure, --json)\\n"
          printf "  pipeline    Run a saved Automation Pipeline headlessly (<name-or-id>, -o, --json)\\n"
          printf "  remove-bg   Remove image backgrounds using Apple Vision (-o, --format, --crop, --json)\\n"
          printf "  subtitles   Generate offline SRT/VTT subtitles from video (--format, -o, --locale, --json)\\n"
          printf "  -v, --version  Show LocalConvert version\\n"
          printf "  -h, --help     Show this help message\\n\\n"
          printf "Passing file paths without a subcommand opens LocalConvert and queues them.\\n"
        }

        APP_TARGET=\(escapedAppPath)
        if [[ "$APP_TARGET" == /* && ! -d "$APP_TARGET" ]]; then
          APP_TARGET="LocalConvert"
        fi

        if [[ $# -gt 0 ]]; then
          case "$1" in
            convert|pipeline|remove-bg|subtitles|--cli|-v|--version)
              if [[ "$APP_TARGET" == "LocalConvert" ]]; then
                APP_EXEC="/Applications/LocalConvert.app/Contents/MacOS/LocalConvert"
              else
                APP_EXEC="${APP_TARGET%/}/Contents/MacOS/LocalConvert"
              fi
              if [[ ! -x "$APP_EXEC" ]]; then
                printf "localconvert: LocalConvert executable not found at '%s'\\n" "$APP_EXEC" >&2
                exit 1
              fi
              exec "$APP_EXEC" --cli "$@"
              ;;
          esac
        fi

        END_OF_OPTIONS=0
        FILTERED_ARGS=()

        for arg in "$@"; do
          if [[ "$END_OF_OPTIONS" -eq 0 ]]; then
            case "$arg" in
              -h|--help)
                usage
                exit 0
                ;;
              --)
                END_OF_OPTIONS=1
                continue
                ;;
              -*)
                printf "localconvert: unrecognized option '%s'\\n" "$arg" >&2
                exit 2
                ;;
            esac
          fi
          FILTERED_ARGS+=("$arg")
        done

        if [[ ${#FILTERED_ARGS[@]} -eq 0 ]]; then
          open -a "$APP_TARGET"
          exit 0
        fi

        RESOLVED_PATHS=()
        for arg in "${FILTERED_ARGS[@]}"; do
          if [[ "$arg" == localconvert://* ]]; then
            RESOLVED_PATHS+=("$arg")
          elif [[ -e "$arg" ]]; then
            DIR_PART="$(cd -- "$(dirname -- "$arg")" && pwd)"
            BASE_PART="$(basename -- "$arg")"
            RESOLVED_PATHS+=("${DIR_PART%/}/${BASE_PART}")
          else
            RESOLVED_PATHS+=("$arg")
          fi
        done

        open -a "$APP_TARGET" "${RESOLVED_PATHS[@]}"
        """
    }

    @discardableResult
    func install() throws -> CLIBridgeInstallStatus {
        let fm = FileManager.default
        do {
            try fm.createDirectory(at: binDirectoryURL, withIntermediateDirectories: true)
        } catch {
            throw CLIBridgeError.writeFailed(error.localizedDescription)
        }

        try OutputReservationCoordinator.validateWritableDirectory(binDirectoryURL)

        let tempURL = binDirectoryURL.appendingPathComponent(".LocalConvert-cli-\(UUID().uuidString).tmp", isDirectory: false)
        defer {
            try? fm.removeItem(at: tempURL)
        }

        let script = renderLauncherScript() + "\n"
        do {
            try script.write(to: tempURL, atomically: true, encoding: .utf8)
        } catch {
            throw CLIBridgeError.writeFailed(error.localizedDescription)
        }

        do {
            try fm.setAttributes([.posixPermissions: NSNumber(value: Int16(0o755))], ofItemAtPath: tempURL.path)
        } catch {
            throw CLIBridgeError.permissionUpdateFailed(error.localizedDescription)
        }

        let finalURL: URL
        do {
            finalURL = try OutputReservationCoordinator.moveOrReplaceTempFile(
                tempURL,
                to: scriptURL,
                policy: .overwrite
            )
        } catch {
            throw CLIBridgeError.writeFailed(error.localizedDescription)
        }

        do {
            try fm.setAttributes([.posixPermissions: NSNumber(value: Int16(0o755))], ofItemAtPath: finalURL.path)
        } catch {
            throw CLIBridgeError.permissionUpdateFailed(error.localizedDescription)
        }

        Self.logger.info("Installed localconvert CLI helper at \(finalURL.path, privacy: .private)")
        return status()
    }

    @discardableResult
    func remove() throws -> CLIBridgeInstallStatus {
        let fm = FileManager.default
        if fm.fileExists(atPath: scriptURL.path) {
            do {
                try fm.removeItem(at: scriptURL)
                Self.logger.info("Removed localconvert CLI helper from \(scriptURL.path, privacy: .private)")
            } catch {
                throw CLIBridgeError.removalFailed(error.localizedDescription)
            }
        }
        return status()
    }

    func systemLinkStatus() -> CLISystemLinkStatus {
        let fm = FileManager.default
        let linkURL = targetSystemSymlinkURL
        let parentDir = linkURL.deletingLastPathComponent()
        let manualCmd = Self.manualSystemLinkCommand(scriptURL: scriptURL, linkURL: linkURL)

        var isParentDir: ObjCBool = false
        let isDirectoryWritable: Bool
        if fm.fileExists(atPath: parentDir.path, isDirectory: &isParentDir) {
            isDirectoryWritable = isParentDir.boolValue && fm.isWritableFile(atPath: parentDir.path)
        } else {
            let grandParent = parentDir.deletingLastPathComponent()
            var isGrandDir: ObjCBool = false
            isDirectoryWritable = fm.fileExists(atPath: grandParent.path, isDirectory: &isGrandDir)
                && isGrandDir.boolValue
                && fm.isWritableFile(atPath: grandParent.path)
        }

        var isLinked = false
        var linkStat = Darwin.stat()
        if Darwin.lstat(linkURL.path, &linkStat) == 0,
           (linkStat.st_mode & S_IFMT) == S_IFLNK,
           let rawDestination = try? fm.destinationOfSymbolicLink(atPath: linkURL.path) {
            let resolvedDestination: URL
            if rawDestination.hasPrefix("/") {
                resolvedDestination = URL(fileURLWithPath: rawDestination).standardizedFileURL
            } else {
                resolvedDestination = URL(fileURLWithPath: rawDestination, relativeTo: parentDir).standardizedFileURL
            }
            if resolvedDestination.path == scriptURL.standardizedFileURL.path,
               fm.fileExists(atPath: linkURL.path) {
                isLinked = true
            }
        }

        return CLISystemLinkStatus(
            linkURL: linkURL,
            isLinked: isLinked,
            isDirectoryWritable: isDirectoryWritable,
            manualCommand: manualCmd
        )
    }

    @discardableResult
    func linkInUsrLocalBin() throws -> CLISystemLinkStatus {
        if !isInstalled {
            _ = try install()
        }

        let fm = FileManager.default
        let linkURL = targetSystemSymlinkURL
        let linkDir = linkURL.deletingLastPathComponent()
        let manualCmd = Self.manualSystemLinkCommand(scriptURL: scriptURL, linkURL: linkURL)

        var isDir: ObjCBool = false
        if !fm.fileExists(atPath: linkDir.path, isDirectory: &isDir) {
            do {
                try fm.createDirectory(at: linkDir, withIntermediateDirectories: true)
            } catch {
                throw CLIBridgeError.permissionUpdateFailed(
                    String(localized: "Cannot create \(linkDir.path). Run manually: \(manualCmd)")
                )
            }
        } else if !isDir.boolValue {
            throw CLIBridgeError.permissionUpdateFailed(
                String(localized: "\(linkDir.path) is not a directory. Run manually: \(manualCmd)")
            )
        }

        guard fm.isWritableFile(atPath: linkDir.path) else {
            throw CLIBridgeError.permissionUpdateFailed(
                String(localized: "Permission required for \(linkDir.path). Run manually: \(manualCmd)")
            )
        }

        let tempLinkURL = linkDir.appendingPathComponent(".localconvert-link-\(UUID().uuidString)", isDirectory: false)
        defer {
            try? fm.removeItem(at: tempLinkURL)
        }

        do {
            try fm.createSymbolicLink(atPath: tempLinkURL.path, withDestinationPath: scriptURL.path)
        } catch {
            throw CLIBridgeError.permissionUpdateFailed(
                String(localized: "Unable to create symlink in \(linkDir.path) (\(error.localizedDescription)). Run manually: \(manualCmd)")
            )
        }

        if Darwin.rename(tempLinkURL.path, linkURL.path) != 0 {
            let errMsg = String(cString: Darwin.strerror(errno))
            throw CLIBridgeError.permissionUpdateFailed(
                String(localized: "Unable to update \(linkURL.path) (\(errMsg)). Run manually: \(manualCmd)")
            )
        }

        Self.logger.info("Linked \(linkURL.path, privacy: .private) -> \(scriptURL.path, privacy: .private)")
        return systemLinkStatus()
    }

    private static func manualSystemLinkCommand(scriptURL: URL, linkURL: URL) -> String {
        let dirPath = linkURL.deletingLastPathComponent().path
        return "sudo mkdir -p \(singleQuotedShellLiteral(dirPath)) && sudo ln -sf \(singleQuotedShellLiteral(scriptURL.path)) \(singleQuotedShellLiteral(linkURL.path))"
    }

    private static func singleQuotedShellLiteral(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\"'\"'") + "'"
    }
}
