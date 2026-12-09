import Foundation
import Darwin
import os.log

// MARK: - Headless CLI Models & Errors

enum HeadlessCLICommand: Equatable, Sendable {
    case convert(
        inputs: [URL],
        targetFormatRaw: String,
        outputDirectory: URL?,
        quality: Int?,
        preserveStructure: Bool,
        jsonOutput: Bool
    )
    case pipeline(
        identifier: String,
        inputs: [URL],
        outputDirectory: URL?,
        jsonOutput: Bool
    )
    case removeBackground(
        inputs: [URL],
        outputDirectory: URL?,
        formatRaw: String,
        cropToSubject: Bool,
        jsonOutput: Bool
    )
    case subtitles(
        input: URL,
        formatRaw: String,
        outputDirectory: URL?,
        localeIdentifier: String?,
        jsonOutput: Bool
    )
    case help
    case version
}

enum HeadlessCLIParseError: Error, LocalizedError, Equatable, Sendable {
    case missingSubcommand
    case unknownSubcommand(String)
    case unknownFlag(String)
    case missingFlagValue(String)
    case invalidQuality(String)
    case missingInputFiles(String)
    case missingTargetFormat
    case missingPipelineIdentifier
    case tooManyInputs(String)
    case invalidPath(String)

    var errorDescription: String? {
        switch self {
        case .missingSubcommand:
            return String(localized: "Missing CLI subcommand. Run 'localconvert --help' for usage.")
        case .unknownSubcommand(let cmd):
            return String(localized: "Unknown CLI command '\(cmd)'. Run 'localconvert --help' for usage.")
        case .unknownFlag(let flag):
            return String(localized: "Unknown option '\(flag)'. Run 'localconvert --help' for usage.")
        case .missingFlagValue(let flag):
            return String(localized: "Option '\(flag)' requires a value.")
        case .invalidQuality(let raw):
            return String(localized: "Invalid quality '\(raw)'. Expected an integer between 1 and 100.")
        case .missingInputFiles(let command):
            return String(localized: "Command '\(command)' requires at least one input file.")
        case .missingTargetFormat:
            return String(localized: "Command 'convert' requires '--to <format>'.")
        case .missingPipelineIdentifier:
            return String(localized: "Command 'pipeline' requires a pipeline name or UUID.")
        case .tooManyInputs(let command):
            return String(localized: "Command '\(command)' accepts exactly one input file.")
        case .invalidPath(let path):
            return String(localized: "Invalid file path '\(path)'.")
        }
    }
}

struct HeadlessCLIExecutionResult: Equatable, Sendable {
    let exitCode: Int32
    let stdout: String
    let stderr: String
}

// MARK: - Headless CLI Parser

enum HeadlessCLIParser: Sendable {

    private static let subcommandNames: Set<String> = [
        "convert",
        "pipeline",
        "remove-bg",
        "subtitles"
    ]

    private static let triggerTokens: Set<String> = [
        "--cli",
        "convert",
        "pipeline",
        "remove-bg",
        "subtitles",
        "--help",
        "-h",
        "--version",
        "-v"
    ]

    static func shouldHandleProcessArguments(
        _ arguments: [String],
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> Bool {
        if environment["XCTestConfigurationFilePath"] != nil {
            return false
        }
        let tokens = stripLeadingExecutable(from: arguments)
        guard let first = tokens.first else {
            return false
        }
        return triggerTokens.contains(first)
    }

    static func parse(
        arguments: [String],
        currentDirectoryURL: URL = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
    ) throws -> HeadlessCLICommand {
        var tokens = stripLeadingExecutable(from: arguments)
        while tokens.first == "--cli" {
            tokens.removeFirst()
        }

        guard let head = tokens.first else {
            throw HeadlessCLIParseError.missingSubcommand
        }

        switch head {
        case "--help", "-h":
            return .help
        case "--version", "-v":
            return .version
        case "convert":
            return try parseConvert(Array(tokens.dropFirst()), currentDirectoryURL: currentDirectoryURL)
        case "pipeline":
            return try parsePipeline(Array(tokens.dropFirst()), currentDirectoryURL: currentDirectoryURL)
        case "remove-bg":
            return try parseRemoveBackground(Array(tokens.dropFirst()), currentDirectoryURL: currentDirectoryURL)
        case "subtitles":
            return try parseSubtitles(Array(tokens.dropFirst()), currentDirectoryURL: currentDirectoryURL)
        default:
            if head.hasPrefix("-") {
                throw HeadlessCLIParseError.unknownFlag(head)
            }
            throw HeadlessCLIParseError.unknownSubcommand(head)
        }
    }

    // MARK: - Subcommand Parsers

    private static func parseConvert(
        _ args: [String],
        currentDirectoryURL: URL
    ) throws -> HeadlessCLICommand {
        var rawInputs: [String] = []
        var targetFormatRaw: String?
        var outputDirRaw: String?
        var quality: Int?
        var preserveStructure = false
        var jsonOutput = false
        var endOfOptions = false

        var index = 0
        while index < args.count {
            let arg = args[index]
            if !endOfOptions {
                if arg == "--" {
                    endOfOptions = true
                    index += 1
                    continue
                }
                if arg == "--help" || arg == "-h" {
                    return .help
                }
                if let (flag, inlineValue) = splitInlineFlag(arg) {
                    switch flag {
                    case "--to":
                        let value = try consumeFlagValue(flag: "--to", inlineValue: inlineValue, args: args, index: &index)
                        targetFormatRaw = value
                    case "--output", "-o":
                        let value = try consumeFlagValue(flag: flag, inlineValue: inlineValue, args: args, index: &index)
                        outputDirRaw = value
                    case "--quality":
                        let value = try consumeFlagValue(flag: "--quality", inlineValue: inlineValue, args: args, index: &index)
                        guard let parsedQuality = Int(value), (1...100).contains(parsedQuality) else {
                            throw HeadlessCLIParseError.invalidQuality(value)
                        }
                        quality = parsedQuality
                    default:
                        throw HeadlessCLIParseError.unknownFlag(flag)
                    }
                    index += 1
                    continue
                }
                switch arg {
                case "--to":
                    targetFormatRaw = try consumeFlagValue(flag: arg, inlineValue: nil, args: args, index: &index)
                    index += 1
                    continue
                case "--output", "-o":
                    outputDirRaw = try consumeFlagValue(flag: arg, inlineValue: nil, args: args, index: &index)
                    index += 1
                    continue
                case "--quality":
                    let value = try consumeFlagValue(flag: arg, inlineValue: nil, args: args, index: &index)
                    guard let parsedQuality = Int(value), (1...100).contains(parsedQuality) else {
                        throw HeadlessCLIParseError.invalidQuality(value)
                    }
                    quality = parsedQuality
                    index += 1
                    continue
                case "--preserve-structure":
                    preserveStructure = true
                    index += 1
                    continue
                case "--json":
                    jsonOutput = true
                    index += 1
                    continue
                default:
                    if arg.hasPrefix("-") {
                        throw HeadlessCLIParseError.unknownFlag(arg)
                    }
                }
            }
            rawInputs.append(arg)
            index += 1
        }

        let trimmedTarget = targetFormatRaw?.trimmingCharacters(in: CharacterSet(charactersIn: ". \t\n")) ?? ""
        guard !trimmedTarget.isEmpty else {
            throw HeadlessCLIParseError.missingTargetFormat
        }
        guard !rawInputs.isEmpty else {
            throw HeadlessCLIParseError.missingInputFiles("convert")
        }

        let inputURLs = try rawInputs.map { try resolvePathURL($0, currentDirectoryURL: currentDirectoryURL) }
        let outputDirectory = try outputDirRaw.map {
            try resolvePathURL($0, currentDirectoryURL: currentDirectoryURL, isDirectory: true)
        }

        return .convert(
            inputs: inputURLs,
            targetFormatRaw: trimmedTarget,
            outputDirectory: outputDirectory,
            quality: quality,
            preserveStructure: preserveStructure,
            jsonOutput: jsonOutput
        )
    }

    private static func parsePipeline(
        _ args: [String],
        currentDirectoryURL: URL
    ) throws -> HeadlessCLICommand {
        var positionals: [String] = []
        var outputDirRaw: String?
        var jsonOutput = false
        var endOfOptions = false

        var index = 0
        while index < args.count {
            let arg = args[index]
            if !endOfOptions {
                if arg == "--" {
                    endOfOptions = true
                    index += 1
                    continue
                }
                if arg == "--help" || arg == "-h" {
                    return .help
                }
                if let (flag, inlineValue) = splitInlineFlag(arg) {
                    switch flag {
                    case "--output", "-o":
                        outputDirRaw = try consumeFlagValue(flag: flag, inlineValue: inlineValue, args: args, index: &index)
                    default:
                        throw HeadlessCLIParseError.unknownFlag(flag)
                    }
                    index += 1
                    continue
                }
                switch arg {
                case "--output", "-o":
                    outputDirRaw = try consumeFlagValue(flag: arg, inlineValue: nil, args: args, index: &index)
                    index += 1
                    continue
                case "--json":
                    jsonOutput = true
                    index += 1
                    continue
                default:
                    if arg.hasPrefix("-") {
                        throw HeadlessCLIParseError.unknownFlag(arg)
                    }
                }
            }
            positionals.append(arg)
            index += 1
        }

        guard let rawIdentifier = positionals.first?.trimmingCharacters(in: .whitespacesAndNewlines),
              !rawIdentifier.isEmpty else {
            throw HeadlessCLIParseError.missingPipelineIdentifier
        }

        let rawInputs = Array(positionals.dropFirst())
        guard !rawInputs.isEmpty else {
            throw HeadlessCLIParseError.missingInputFiles("pipeline")
        }

        let inputURLs = try rawInputs.map { try resolvePathURL($0, currentDirectoryURL: currentDirectoryURL) }
        let outputDirectory = try outputDirRaw.map {
            try resolvePathURL($0, currentDirectoryURL: currentDirectoryURL, isDirectory: true)
        }

        return .pipeline(
            identifier: rawIdentifier,
            inputs: inputURLs,
            outputDirectory: outputDirectory,
            jsonOutput: jsonOutput
        )
    }

    private static func parseRemoveBackground(
        _ args: [String],
        currentDirectoryURL: URL
    ) throws -> HeadlessCLICommand {
        var rawInputs: [String] = []
        var outputDirRaw: String?
        var formatRaw = "png"
        var cropToSubject = false
        var jsonOutput = false
        var endOfOptions = false

        var index = 0
        while index < args.count {
            let arg = args[index]
            if !endOfOptions {
                if arg == "--" {
                    endOfOptions = true
                    index += 1
                    continue
                }
                if arg == "--help" || arg == "-h" {
                    return .help
                }
                if let (flag, inlineValue) = splitInlineFlag(arg) {
                    switch flag {
                    case "--output", "-o":
                        outputDirRaw = try consumeFlagValue(flag: flag, inlineValue: inlineValue, args: args, index: &index)
                    case "--format":
                        formatRaw = try consumeFlagValue(flag: flag, inlineValue: inlineValue, args: args, index: &index)
                    default:
                        throw HeadlessCLIParseError.unknownFlag(flag)
                    }
                    index += 1
                    continue
                }
                switch arg {
                case "--output", "-o":
                    outputDirRaw = try consumeFlagValue(flag: arg, inlineValue: nil, args: args, index: &index)
                    index += 1
                    continue
                case "--format":
                    formatRaw = try consumeFlagValue(flag: arg, inlineValue: nil, args: args, index: &index)
                    index += 1
                    continue
                case "--crop":
                    cropToSubject = true
                    index += 1
                    continue
                case "--json":
                    jsonOutput = true
                    index += 1
                    continue
                default:
                    if arg.hasPrefix("-") {
                        throw HeadlessCLIParseError.unknownFlag(arg)
                    }
                }
            }
            rawInputs.append(arg)
            index += 1
        }

        guard !rawInputs.isEmpty else {
            throw HeadlessCLIParseError.missingInputFiles("remove-bg")
        }

        let inputURLs = try rawInputs.map { try resolvePathURL($0, currentDirectoryURL: currentDirectoryURL) }
        let outputDirectory = try outputDirRaw.map {
            try resolvePathURL($0, currentDirectoryURL: currentDirectoryURL, isDirectory: true)
        }
        let cleanedFormat = formatRaw.trimmingCharacters(in: CharacterSet(charactersIn: ". \t\n"))

        return .removeBackground(
            inputs: inputURLs,
            outputDirectory: outputDirectory,
            formatRaw: cleanedFormat,
            cropToSubject: cropToSubject,
            jsonOutput: jsonOutput
        )
    }

    private static func parseSubtitles(
        _ args: [String],
        currentDirectoryURL: URL
    ) throws -> HeadlessCLICommand {
        var rawInputs: [String] = []
        var formatRaw = "srt"
        var outputDirRaw: String?
        var localeIdentifier: String?
        var jsonOutput = false
        var endOfOptions = false

        var index = 0
        while index < args.count {
            let arg = args[index]
            if !endOfOptions {
                if arg == "--" {
                    endOfOptions = true
                    index += 1
                    continue
                }
                if arg == "--help" || arg == "-h" {
                    return .help
                }
                if let (flag, inlineValue) = splitInlineFlag(arg) {
                    switch flag {
                    case "--format":
                        formatRaw = try consumeFlagValue(flag: flag, inlineValue: inlineValue, args: args, index: &index)
                    case "--output", "-o":
                        outputDirRaw = try consumeFlagValue(flag: flag, inlineValue: inlineValue, args: args, index: &index)
                    case "--locale":
                        localeIdentifier = try consumeFlagValue(flag: flag, inlineValue: inlineValue, args: args, index: &index)
                    default:
                        throw HeadlessCLIParseError.unknownFlag(flag)
                    }
                    index += 1
                    continue
                }
                switch arg {
                case "--format":
                    formatRaw = try consumeFlagValue(flag: arg, inlineValue: nil, args: args, index: &index)
                    index += 1
                    continue
                case "--output", "-o":
                    outputDirRaw = try consumeFlagValue(flag: arg, inlineValue: nil, args: args, index: &index)
                    index += 1
                    continue
                case "--locale":
                    localeIdentifier = try consumeFlagValue(flag: arg, inlineValue: nil, args: args, index: &index)
                    index += 1
                    continue
                case "--json":
                    jsonOutput = true
                    index += 1
                    continue
                default:
                    if arg.hasPrefix("-") {
                        throw HeadlessCLIParseError.unknownFlag(arg)
                    }
                }
            }
            rawInputs.append(arg)
            index += 1
        }

        guard !rawInputs.isEmpty else {
            throw HeadlessCLIParseError.missingInputFiles("subtitles")
        }
        guard rawInputs.count == 1 else {
            throw HeadlessCLIParseError.tooManyInputs("subtitles")
        }

        let inputURL = try resolvePathURL(rawInputs[0], currentDirectoryURL: currentDirectoryURL)
        let outputDirectory = try outputDirRaw.map {
            try resolvePathURL($0, currentDirectoryURL: currentDirectoryURL, isDirectory: true)
        }
        let cleanedFormat = formatRaw.trimmingCharacters(in: CharacterSet(charactersIn: ". \t\n"))

        return .subtitles(
            input: inputURL,
            formatRaw: cleanedFormat,
            outputDirectory: outputDirectory,
            localeIdentifier: localeIdentifier?.trimmingCharacters(in: .whitespacesAndNewlines),
            jsonOutput: jsonOutput
        )
    }

    // MARK: - Token Helpers

    private static func stripLeadingExecutable(from arguments: [String]) -> [String] {
        guard let first = arguments.first else { return [] }
        if !first.hasPrefix("-"), !subcommandNames.contains(first) {
            return Array(arguments.dropFirst())
        }
        return arguments
    }

    private static func splitInlineFlag(_ token: String) -> (flag: String, value: String)? {
        guard token.hasPrefix("-"), let eqIndex = token.firstIndex(of: "=") else {
            return nil
        }
        let flag = String(token[..<eqIndex])
        let value = String(token[token.index(after: eqIndex)...])
        return (flag, value)
    }

    private static func consumeFlagValue(
        flag: String,
        inlineValue: String?,
        args: [String],
        index: inout Int
    ) throws -> String {
        if let inlineValue {
            guard !inlineValue.isEmpty else {
                throw HeadlessCLIParseError.missingFlagValue(flag)
            }
            return inlineValue
        }
        let nextIndex = index + 1
        guard nextIndex < args.count else {
            throw HeadlessCLIParseError.missingFlagValue(flag)
        }
        let value = args[nextIndex]
        if value.isEmpty {
            throw HeadlessCLIParseError.missingFlagValue(flag)
        }
        index = nextIndex
        return value
    }

    private static func resolvePathURL(
        _ rawPath: String,
        currentDirectoryURL: URL,
        isDirectory: Bool? = nil
    ) throws -> URL {
        guard !rawPath.isEmpty, !rawPath.contains("\0") else {
            throw HeadlessCLIParseError.invalidPath(rawPath)
        }

        let expanded = (rawPath as NSString).expandingTildeInPath
        let baseDir = URL(fileURLWithPath: currentDirectoryURL.path, isDirectory: true)

        let resolved: URL
        if expanded.hasPrefix("/") {
            if let isDirectory {
                resolved = URL(fileURLWithPath: expanded, isDirectory: isDirectory)
            } else {
                resolved = URL(fileURLWithPath: expanded)
            }
        } else {
            if let isDirectory {
                resolved = URL(fileURLWithPath: expanded, isDirectory: isDirectory, relativeTo: baseDir)
            } else {
                resolved = URL(fileURLWithPath: expanded, relativeTo: baseDir)
            }
        }
        return resolved.standardizedFileURL
    }
}

// MARK: - Headless CLI Runner

enum HeadlessCLIRunner: Sendable {

    private static let logger = Logger(subsystem: "com.localconvert.app", category: "HeadlessCLI")

    private struct JSONResponse: Encodable {
        let ok: Bool
        let command: String?
        let outputs: [String]?
        let error: String?
    }

    private struct ResolvedConvertItem: Sendable {
        let fileURL: URL
        let relativeSubpathComponents: [String]
    }

    static func usageText() -> String {
        """
        Usage: localconvert [--] [file ...]
               localconvert <command> [options] [file ...]

        Commands:
          convert <inputs...> --to <format> [options]
              Convert files or directories locally in headless mode.
              Options:
                --to <format>           Target format extension (e.g. webp, png, pdf, mp4)
                -o, --output <dir>      Output directory (defaults to each input's folder)
                --quality <1-100>       Lossy quality percentage (1-100)
                --preserve-structure    Mirror relative subdirectories under --output
                --json                  Emit structured JSON output

          pipeline <name-or-id> <inputs...> [options]
              Run a saved Automation Pipeline sequentially.
              Options:
                -o, --output <dir>      Output directory (defaults to each input's folder)
                --json                  Emit structured JSON output

          remove-bg <inputs...> [options]
              Remove image backgrounds on-device using Apple Vision.
              Options:
                -o, --output <dir>      Output directory (defaults to each input's folder)
                --format <fmt>          Output format: png (default) or webp
                --crop                  Crop tightly to detected subject bounds
                --json                  Emit structured JSON output

          subtitles <video> [options]
              Generate offline subtitles using on-device speech recognition.
              Options:
                --format <fmt>          Subtitle format: srt (default) or vtt
                -o, --output <dir>      Output directory (defaults to video's folder)
                --locale <id>           Speech locale identifier (defaults to system locale)
                --json                  Emit structured JSON output

          -v, --version               Print LocalConvert version and build
          -h, --help                  Show this help message
        """
    }

    static func versionText(bundle: Bundle = .main) -> String {
        let rawShort = (bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let rawBuild = (bundle.object(forInfoDictionaryKey: "CFBundleVersion") as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let shortVersion = (rawShort?.isEmpty == false) ? rawShort! : "1.0"
        let buildVersion = (rawBuild?.isEmpty == false) ? rawBuild! : "1"
        return "LocalConvert \(shortVersion) (\(buildVersion))"
    }

    static func run(
        arguments: [String],
        currentDirectoryURL: URL = URL(fileURLWithPath: FileManager.default.currentDirectoryPath),
        pipelinesFileURL: URL = AppStoragePaths.pipelinesFileURL
    ) async -> HeadlessCLIExecutionResult {
        let wantsJSONFallback = arguments.contains("--json")

        let command: HeadlessCLICommand
        do {
            command = try HeadlessCLIParser.parse(
                arguments: arguments,
                currentDirectoryURL: currentDirectoryURL
            )
        } catch {
            if wantsJSONFallback {
                return failureResult(
                    commandName: inferCommandName(from: arguments),
                    message: error.localizedDescription,
                    jsonOutput: true,
                    exitCode: 1
                )
            }
            return HeadlessCLIExecutionResult(
                exitCode: 2,
                stdout: "",
                stderr: "localconvert: \(error.localizedDescription)\n\n\(usageText())\n"
            )
        }

        switch command {
        case .help:
            return HeadlessCLIExecutionResult(
                exitCode: 0,
                stdout: usageText() + "\n",
                stderr: ""
            )
        case .version:
            return HeadlessCLIExecutionResult(
                exitCode: 0,
                stdout: versionText() + "\n",
                stderr: ""
            )
        default:
            break
        }

        await MainActor.run {
            LocalConvertIntentSupport.ensureEnginesRegistered(in: .shared)
        }

        switch command {
        case .convert(let inputs, let targetFormatRaw, let outputDirectory, let quality, let preserveStructure, let jsonOutput):
            do {
                let outputs = try await executeConvert(
                    inputs: inputs,
                    targetFormatRaw: targetFormatRaw,
                    outputDirectory: outputDirectory,
                    quality: quality,
                    preserveStructure: preserveStructure,
                    currentDirectoryURL: currentDirectoryURL
                )
                return successResult(commandName: "convert", outputs: outputs, jsonOutput: jsonOutput)
            } catch {
                return failureResult(commandName: "convert", message: error.localizedDescription, jsonOutput: jsonOutput)
            }

        case .pipeline(let identifier, let inputs, let outputDirectory, let jsonOutput):
            do {
                let outputs = try await executePipeline(
                    identifier: identifier,
                    inputs: inputs,
                    outputDirectory: outputDirectory,
                    pipelinesFileURL: pipelinesFileURL
                )
                return successResult(commandName: "pipeline", outputs: outputs, jsonOutput: jsonOutput)
            } catch {
                return failureResult(commandName: "pipeline", message: error.localizedDescription, jsonOutput: jsonOutput)
            }

        case .removeBackground(let inputs, let outputDirectory, let formatRaw, let cropToSubject, let jsonOutput):
            do {
                let outputs = try await executeRemoveBackground(
                    inputs: inputs,
                    outputDirectory: outputDirectory,
                    formatRaw: formatRaw,
                    cropToSubject: cropToSubject
                )
                return successResult(commandName: "remove-bg", outputs: outputs, jsonOutput: jsonOutput)
            } catch {
                return failureResult(commandName: "remove-bg", message: error.localizedDescription, jsonOutput: jsonOutput)
            }

        case .subtitles(let input, let formatRaw, let outputDirectory, let localeIdentifier, let jsonOutput):
            do {
                let outputs = try await executeSubtitles(
                    input: input,
                    formatRaw: formatRaw,
                    outputDirectory: outputDirectory,
                    localeIdentifier: localeIdentifier
                )
                return successResult(commandName: "subtitles", outputs: outputs, jsonOutput: jsonOutput)
            } catch {
                return failureResult(commandName: "subtitles", message: error.localizedDescription, jsonOutput: jsonOutput)
            }

        case .help, .version:
            return HeadlessCLIExecutionResult(exitCode: 0, stdout: "", stderr: "")
        }
    }

    // MARK: - Subcommand Executors

    private static func executeConvert(
        inputs: [URL],
        targetFormatRaw: String,
        outputDirectory: URL?,
        quality: Int?,
        preserveStructure: Bool,
        currentDirectoryURL: URL
    ) async throws -> [URL] {
        guard let targetFormat = FileFormat.from(extension: targetFormatRaw) else {
            throw ConversionError.invalidInput("Unsupported target format '\(targetFormatRaw)'.")
        }

        if let outputDirectory {
            try ensureWritableDirectory(outputDirectory)
        }

        let resolvedItems = try expandConvertInputs(
            inputs,
            preserveStructure: preserveStructure,
            currentDirectoryURL: currentDirectoryURL
        )
        guard !resolvedItems.isEmpty else {
            throw ConversionError.invalidInput("No valid input files found for conversion.")
        }

        let suiteName = "com.localconvert.cli.\(UUID().uuidString)"
        let tempQueueDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("LocalConvertCLIQueue-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempQueueDir, withIntermediateDirectories: true)
        defer {
            UserDefaults.standard.removePersistentDomain(forName: suiteName)
            try? FileManager.default.removeItem(at: tempQueueDir)
        }

        let manager = await MainActor.run { () -> ConversionManager in
            let isolatedDefaults = UserDefaults(suiteName: suiteName) ?? UserDefaults()
            let isolatedSettings = AppSettings(defaults: isolatedDefaults)
            isolatedSettings.moveOriginalsToTrashAfterSuccess = false
            isolatedSettings.saveConversionHistory = false
            isolatedSettings.showCompletionNotification = false
            isolatedSettings.playCompletionSound = false
            isolatedSettings.afterConversionAction = .doNothing
            isolatedSettings.existingFileHandling = .createUnique

            let transientStore = PersistentQueueStore(
                fileURL: tempQueueDir.appendingPathComponent(PersistentQueueStore.defaultFilename, isDirectory: false)
            )
            return ConversionManager(
                registry: .shared,
                historyManager: .shared,
                settings: isolatedSettings,
                queueStore: transientStore,
                restoreQueueOnInit: false
            )
        }

        var options = ConversionOptions.default
        options.overwriteExisting = false
        if let quality {
            let clamped = max(1, min(100, quality))
            options.imageQuality = Double(clamped) / 100.0
            options.mediaQuality = mappedQualityPreset(for: clamped)
        }

        let detector = FileDetector()
        var outputURLs: [URL] = []

        for item in resolvedItems {
            try Task.checkCancellation()
            let detection = detector.detect(url: item.fileURL)
            guard let inputFormat = detection.bestFormat else {
                throw ConversionError.invalidInput("Could not determine format for '\(item.fileURL.lastPathComponent)'.")
            }

            let destinationDir: URL
            if let outputDirectory {
                if preserveStructure, !item.relativeSubpathComponents.isEmpty {
                    destinationDir = try createMirroredSubdirectory(
                        components: item.relativeSubpathComponents,
                        under: outputDirectory
                    )
                } else {
                    destinationDir = outputDirectory
                }
            } else {
                destinationDir = item.fileURL.deletingLastPathComponent()
                try OutputReservationCoordinator.validateWritableDirectory(destinationDir)
            }

            let job = ConversionJob(
                inputURLs: [item.fileURL],
                inputFormat: inputFormat,
                outputFormat: targetFormat,
                outputDirectory: destinationDir,
                options: options,
                source: .manual
            )

            let result = try await LocalConvertIntentSupport.runJob(job, conversionManager: manager)
            outputURLs.append(contentsOf: result.allOutputURLs)
        }

        return outputURLs
    }

    private static func executePipeline(
        identifier: String,
        inputs: [URL],
        outputDirectory: URL?,
        pipelinesFileURL: URL
    ) async throws -> [URL] {
        if let outputDirectory {
            try ensureWritableDirectory(outputDirectory)
        }

        let pipelines: [AutomationPipeline] = await MainActor.run {
            let manager = PipelineManager(fileURL: pipelinesFileURL)
            return manager.pipelines.isEmpty ? AutomationPipeline.starterTemplates : manager.pipelines
        }

        let trimmedID = identifier.trimmingCharacters(in: .whitespacesAndNewlines)
        let matchedPipeline: AutomationPipeline? = {
            if let uuid = UUID(uuidString: trimmedID) {
                return pipelines.first(where: { $0.id == uuid })
                    ?? AutomationPipeline.starterTemplates.first(where: { $0.id == uuid })
            }
            let lower = trimmedID.lowercased()
            return pipelines.first(where: { $0.name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == lower })
                ?? AutomationPipeline.starterTemplates.first(where: { $0.name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == lower })
        }()

        guard let pipeline = matchedPipeline else {
            throw ConversionError.invalidInput("Automation pipeline '\(identifier)' was not found.")
        }

        var outputURLs: [URL] = []
        for rawInput in inputs {
            try Task.checkCancellation()
            let validatedInput = try validateSingleInputFile(rawInput)
            let destinationDir = outputDirectory ?? validatedInput.deletingLastPathComponent()
            try OutputReservationCoordinator.validateWritableDirectory(destinationDir)

            let result = try await PipelineRunner.run(
                pipeline: pipeline,
                inputURL: validatedInput,
                outputDirectory: destinationDir
            )
            outputURLs.append(result.outputURL)
        }

        return outputURLs
    }

    private static func executeRemoveBackground(
        inputs: [URL],
        outputDirectory: URL?,
        formatRaw: String,
        cropToSubject: Bool
    ) async throws -> [URL] {
        guard let outputFormat = FileFormat.from(extension: formatRaw),
              outputFormat == .png || outputFormat == .webp else {
            throw ConversionError.invalidInput("Unsupported remove-bg format '\(formatRaw)'. Supported formats: png, webp.")
        }

        if let outputDirectory {
            try ensureWritableDirectory(outputDirectory)
        }

        var config = ImageBackgroundRemovalConfig()
        config.enabled = true
        config.fillMode = .transparent
        config.cropToSubjectBounds = cropToSubject

        var outputURLs: [URL] = []
        for rawInput in inputs {
            try Task.checkCancellation()
            let validatedInput = try validateSingleInputFile(rawInput)
            let destinationDir = outputDirectory ?? validatedInput.deletingLastPathComponent()
            try OutputReservationCoordinator.validateWritableDirectory(destinationDir)

            let result = try await VisionBackgroundRemovalEngine.exportCutout(
                sourceURL: validatedInput,
                outputDirectory: destinationDir,
                outputFormat: outputFormat,
                config: config,
                policy: .createUnique,
                autoSwitchNonAlphaToPNG: false
            )
            outputURLs.append(result.outputURL)
        }

        return outputURLs
    }

    private static func executeSubtitles(
        input: URL,
        formatRaw: String,
        outputDirectory: URL?,
        localeIdentifier: String?
    ) async throws -> [URL] {
        let normalizedFormat = formatRaw
            .trimmingCharacters(in: CharacterSet(charactersIn: ". \t\n"))
            .lowercased()

        let exportMode: VideoSubtitleExportMode
        switch normalizedFormat {
        case "srt":
            exportMode = .srt
        case "vtt":
            exportMode = .vtt
        default:
            throw ConversionError.invalidInput("Unsupported subtitle format '\(formatRaw)'. Supported formats: srt, vtt.")
        }

        let validatedInput = try validateSingleInputFile(input)
        let destinationDir: URL
        if let outputDirectory {
            try ensureWritableDirectory(outputDirectory)
            destinationDir = outputDirectory
        } else {
            destinationDir = validatedInput.deletingLastPathComponent()
            try OutputReservationCoordinator.validateWritableDirectory(destinationDir)
        }

        let trimmedLocale = localeIdentifier?.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedLocale = (trimmedLocale?.isEmpty == false) ? trimmedLocale! : Locale.current.identifier

        let cues = try await VideoSubtitleEngine.generateSubtitlesOffline(
            from: validatedInput,
            localeIdentifier: resolvedLocale
        )
        let request = VideoSubtitleExportRequest(
            videoURL: validatedInput,
            outputDirectory: destinationDir,
            cues: cues,
            mode: exportMode,
            position: .bottom,
            visualStyle: .minimal,
            fontSize: .medium,
            existingFileHandling: .createUnique
        )
        let result = try await VideoSubtitleEngine.exportSubtitles(request)
        return [result.primaryOutputURL]
    }

    // MARK: - Path & Directory Helpers

    private static func validateSingleInputFile(_ url: URL) throws -> URL {
        switch FinderHandoffHandler.validateInputFileURL(url) {
        case .success(let safeURL):
            return safeURL
        case .failure(.folderRejected(let path)):
            let folderURL = URL(fileURLWithPath: path, isDirectory: true).standardizedFileURL
            if FileDetector.isIWorkPackageBundle(url: folderURL),
               FileManager.default.isReadableFile(atPath: folderURL.path),
               Darwin.access(folderURL.path, R_OK) == 0 {
                return folderURL
            }
            throw ConversionError.invalidInput("Input path is a directory, not a file: \(folderURL.lastPathComponent)")
        case .failure(let error):
            throw ConversionError.invalidInput(error.localizedDescription)
        }
    }

    private static func expandConvertInputs(
        _ inputs: [URL],
        preserveStructure: Bool,
        currentDirectoryURL: URL
    ) throws -> [ResolvedConvertItem] {
        let fm = FileManager.default
        let canonicalCwd = currentDirectoryURL.resolvingSymlinksInPath().standardizedFileURL
        var results: [ResolvedConvertItem] = []
        var seenPaths = Set<String>()

        for rawURL in inputs {
            let stdURL = rawURL.standardizedFileURL
            var statBuf = Darwin.stat()
            guard Darwin.lstat(stdURL.path, &statBuf) == 0 else {
                throw ConversionError.inputFileNotFound(stdURL)
            }

            if (statBuf.st_mode & S_IFMT) == S_IFLNK {
                throw ConversionError.invalidInput("Symbolic link inputs are not allowed: \(stdURL.lastPathComponent)")
            }

            if (statBuf.st_mode & S_IFMT) == S_IFDIR && !FileDetector.isIWorkPackageBundle(url: stdURL) {
                let canonicalRoot = stdURL.resolvingSymlinksInPath().standardizedFileURL
                let canonicalRootPrefix = canonicalRoot.path.hasSuffix("/") ? canonicalRoot.path : canonicalRoot.path + "/"

                guard let enumerator = fm.enumerator(
                    at: stdURL,
                    includingPropertiesForKeys: [.isRegularFileKey, .isDirectoryKey, .isSymbolicLinkKey],
                    options: [.skipsHiddenFiles, .skipsPackageDescendants]
                ) else {
                    throw ConversionError.invalidInput("Unable to enumerate directory '\(stdURL.lastPathComponent)'.")
                }

                var discoveredFiles: [URL] = []
                while let nextObject = enumerator.nextObject() {
                    guard let entryURL = nextObject as? URL else { continue }
                    let values = try? entryURL.resourceValues(forKeys: [.isRegularFileKey, .isDirectoryKey, .isSymbolicLinkKey])
                    if values?.isSymbolicLink == true {
                        if values?.isDirectory == true {
                            enumerator.skipDescendants()
                        }
                        continue
                    }

                    let canonicalEntry = entryURL.resolvingSymlinksInPath().standardizedFileURL
                    guard canonicalEntry.path == canonicalRoot.path || canonicalEntry.path.hasPrefix(canonicalRootPrefix) else {
                        if values?.isDirectory == true {
                            enumerator.skipDescendants()
                        }
                        continue
                    }

                    if values?.isDirectory == true, FileDetector.isIWorkPackageBundle(url: entryURL) {
                        enumerator.skipDescendants()
                        discoveredFiles.append(entryURL.standardizedFileURL)
                        continue
                    }

                    if values?.isRegularFile == true {
                        discoveredFiles.append(entryURL.standardizedFileURL)
                    }
                }

                discoveredFiles.sort { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
                for fileURL in discoveredFiles {
                    guard let safeFile = try? validateSingleInputFile(fileURL) else {
                        continue
                    }
                    let dedupKey = safeFile.standardizedFileURL.path
                    guard seenPaths.insert(dedupKey).inserted else { continue }

                    let relComponents: [String]
                    if preserveStructure {
                        relComponents = relativeDirectoryComponents(
                            ofFile: safeFile.resolvingSymlinksInPath().standardizedFileURL,
                            underRoot: canonicalRoot
                        )
                    } else {
                        relComponents = []
                    }
                    results.append(ResolvedConvertItem(fileURL: safeFile, relativeSubpathComponents: relComponents))
                }
            } else {
                let safeFile = try validateSingleInputFile(stdURL)
                let dedupKey = safeFile.standardizedFileURL.path
                guard seenPaths.insert(dedupKey).inserted else { continue }

                let relComponents: [String]
                if preserveStructure, canonicalCwd.path != "/" {
                    relComponents = relativeDirectoryComponents(
                        ofFile: safeFile.resolvingSymlinksInPath().standardizedFileURL,
                        underRoot: canonicalCwd
                    )
                } else {
                    relComponents = []
                }
                results.append(ResolvedConvertItem(fileURL: safeFile, relativeSubpathComponents: relComponents))
            }
        }

        return results
    }

    private static func relativeDirectoryComponents(ofFile fileURL: URL, underRoot rootURL: URL) -> [String] {
        let parentComponents = fileURL.deletingLastPathComponent().pathComponents
        let rootComponents = rootURL.pathComponents
        guard parentComponents.count > rootComponents.count,
              Array(parentComponents.prefix(rootComponents.count)) == rootComponents else {
            return []
        }
        return Array(parentComponents.dropFirst(rootComponents.count))
    }

    private static func createMirroredSubdirectory(components: [String], under baseDirectory: URL) throws -> URL {
        let canonicalBase = baseDirectory.resolvingSymlinksInPath().standardizedFileURL
        let basePrefix = canonicalBase.path.hasSuffix("/") ? canonicalBase.path : canonicalBase.path + "/"

        var target = baseDirectory
        for component in components {
            guard !component.isEmpty,
                  component != ".",
                  component != "..",
                  !component.contains("/"),
                  !component.contains("\0") else {
                throw ConversionError.invalidInput("Unsafe relative directory component '\(component)'.")
            }
            target = target.appendingPathComponent(component, isDirectory: true)
        }

        try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
        let canonicalTarget = target.resolvingSymlinksInPath().standardizedFileURL
        guard canonicalTarget.path == canonicalBase.path || canonicalTarget.path.hasPrefix(basePrefix) else {
            throw ConversionError.invalidInput("Resolved subdirectory escaped output root.")
        }
        guard OutputManager.isOutputDirectoryValid(target) else {
            throw ConversionError.outputDirectoryNotWritable(target)
        }
        return target
    }

    private static func ensureWritableDirectory(_ directory: URL) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try OutputReservationCoordinator.validateWritableDirectory(directory)
    }

    private static func mappedQualityPreset(for quality: Int) -> QualityPreset {
        switch quality {
        case ...55:
            return .low
        case 56...80:
            return .medium
        case 81...95:
            return .high
        default:
            return .maximum
        }
    }

    // MARK: - Formatting Helpers

    private static func successResult(
        commandName: String,
        outputs: [URL],
        jsonOutput: Bool
    ) -> HeadlessCLIExecutionResult {
        if jsonOutput {
            let payload = JSONResponse(
                ok: true,
                command: commandName,
                outputs: outputs.map(\.path),
                error: nil
            )
            return HeadlessCLIExecutionResult(
                exitCode: 0,
                stdout: encodeJSON(payload) + "\n",
                stderr: ""
            )
        }
        let body = outputs.map(\.path).joined(separator: "\n")
        return HeadlessCLIExecutionResult(
            exitCode: 0,
            stdout: body.isEmpty ? "" : body + "\n",
            stderr: ""
        )
    }

    private static func failureResult(
        commandName: String?,
        message: String,
        jsonOutput: Bool,
        exitCode: Int32 = 1
    ) -> HeadlessCLIExecutionResult {
        logger.error("CLI command failed (\(commandName ?? "unknown", privacy: .public)): \(message, privacy: .private)")
        if jsonOutput {
            let payload = JSONResponse(
                ok: false,
                command: commandName,
                outputs: nil,
                error: message
            )
            return HeadlessCLIExecutionResult(
                exitCode: exitCode,
                stdout: "",
                stderr: encodeJSON(payload) + "\n"
            )
        }
        return HeadlessCLIExecutionResult(
            exitCode: exitCode,
            stdout: "",
            stderr: "Error: \(message)\n"
        )
    }

    private static func encodeJSON(_ response: JSONResponse) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        guard let data = try? encoder.encode(response),
              let string = String(data: data, encoding: .utf8) else {
            return "{\"ok\":false,\"error\":\"Failed to encode JSON response\"}"
        }
        return string
    }

    private static func inferCommandName(from arguments: [String]) -> String? {
        for token in arguments {
            if ["convert", "pipeline", "remove-bg", "subtitles"].contains(token) {
                return token
            }
        }
        return nil
    }
}
