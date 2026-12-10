import Foundation
import PDFKit
import os.log

// MARK: - Office PDF Engine Preference

/// User preference controlling which engine handles forward Office-to-PDF exports.
/// Reverse conversions (PDF -> DOCX/PPTX/XLSX) and fallback paths always use Enhanced LibreOffice.
enum OfficePDFEnginePreference: String, CaseIterable, Identifiable, Codable, Sendable {
    case enhancedLibreOffice = "enhancedLibreOffice"
    case appleIWorkIfInstalled = "appleIWorkIfInstalled"
    case microsoftOfficeIfInstalled = "microsoftOfficeIfInstalled"

    var id: String { rawValue }

    var localizedTitle: String {
        switch self {
        case .enhancedLibreOffice:
            return String(localized: "Enhanced LibreOffice (Built-in)")
        case .appleIWorkIfInstalled:
            return String(localized: "Apple iWork (Pages / Numbers / Keynote)")
        case .microsoftOfficeIfInstalled:
            return String(localized: "Microsoft Office (Word / Excel / PowerPoint)")
        }
    }

    var localizedDescription: String {
        switch self {
        case .enhancedLibreOffice:
            return String(localized: "Uses the built-in offline LibreOffice engine with no external application dependencies.")
        case .appleIWorkIfInstalled:
            return String(localized: "Exports supported documents via Pages, Numbers, or Keynote when installed, falling back to LibreOffice.")
        case .microsoftOfficeIfInstalled:
            return String(localized: "Exports supported documents via Microsoft Word, Excel, or PowerPoint when installed, falling back to LibreOffice.")
        }
    }
}

// MARK: - Native Office App Availability

/// Snapshot of native Office and iWork application bundles discovered via pure filesystem checks.
struct NativeOfficeAppsStatus: Sendable, Equatable {
    let hasWord: Bool
    let hasExcel: Bool
    let hasPowerPoint: Bool
    let hasPages: Bool
    let hasNumbers: Bool
    let hasKeynote: Bool

    init(
        hasWord: Bool = false,
        hasExcel: Bool = false,
        hasPowerPoint: Bool = false,
        hasPages: Bool = false,
        hasNumbers: Bool = false,
        hasKeynote: Bool = false
    ) {
        self.hasWord = hasWord
        self.hasExcel = hasExcel
        self.hasPowerPoint = hasPowerPoint
        self.hasPages = hasPages
        self.hasNumbers = hasNumbers
        self.hasKeynote = hasKeynote
    }

    var hasAnyMicrosoftOffice: Bool {
        hasWord || hasExcel || hasPowerPoint
    }

    var hasAnyIWork: Bool {
        hasPages || hasNumbers || hasKeynote
    }
}

// MARK: - Office PDF Engine Router

/// Routes forward Office-to-PDF exports to user-opted native apps when installed,
/// silently falling back to Enhanced LibreOffice on any error, timeout, or test run.
enum OfficePDFEngineRouter: Sendable {

    private static let logger = Logger(subsystem: "com.localconvert.app", category: "OfficePDFEngineRouter")
    private static let nativeExportTimeoutSeconds: TimeInterval = 90.0

    private enum NativePDFTarget: Sendable {
        case iWork(IWorkApplication)
        case word
        case excel
        case powerPoint

        var displayName: String {
            switch self {
            case .iWork(let app): return app.appName
            case .word: return "Microsoft Word"
            case .excel: return "Microsoft Excel"
            case .powerPoint: return "Microsoft PowerPoint"
            }
        }

        var requiresEmptyDestinationFile: Bool {
            if case .powerPoint = self { return true }
            return false
        }
    }

    // MARK: - App Detection & Routing

    /// Pure `FileManager` bundle check across candidate application directories.
    /// Executes zero subprocesses, zero AppleScript, and zero LaunchServices queries.
    static func detectInstalledApps(
        in directories: [URL] = IWorkConversionBridge.defaultCandidateApplicationDirectories()
    ) -> NativeOfficeAppsStatus {
        let fm = FileManager.default

        func bundleExists(_ bundleName: String) -> Bool {
            directories.contains { directory in
                var isDirectory: ObjCBool = false
                let candidate = directory.appendingPathComponent(bundleName, isDirectory: true)
                return fm.fileExists(atPath: candidate.path, isDirectory: &isDirectory) && isDirectory.boolValue
            }
        }

        return NativeOfficeAppsStatus(
            hasWord: bundleExists("Microsoft Word.app"),
            hasExcel: bundleExists("Microsoft Excel.app"),
            hasPowerPoint: bundleExists("Microsoft PowerPoint.app"),
            hasPages: bundleExists("Pages.app"),
            hasNumbers: bundleExists("Numbers.app"),
            hasKeynote: bundleExists("Keynote.app")
        )
    }

    /// Resolves the effective forward Office-to-PDF engine without launching any external app.
    static func resolveEngineForForwardPDF(
        inputFormat: FileFormat,
        preference: OfficePDFEnginePreference,
        installedApps: NativeOfficeAppsStatus,
        isRunningUnderTests: Bool = AppStoragePaths.isRunningUnderTests
    ) -> OfficePDFEnginePreference {
        guard !isRunningUnderTests else {
            return .enhancedLibreOffice
        }

        switch preference {
        case .enhancedLibreOffice:
            return .enhancedLibreOffice

        case .appleIWorkIfInstalled:
            switch inputFormat {
            case .docx, .doc, .rtf, .txt:
                return installedApps.hasPages ? .appleIWorkIfInstalled : .enhancedLibreOffice
            case .xlsx, .xls, .csv, .tsv:
                return installedApps.hasNumbers ? .appleIWorkIfInstalled : .enhancedLibreOffice
            case .pptx, .ppt:
                return installedApps.hasKeynote ? .appleIWorkIfInstalled : .enhancedLibreOffice
            default:
                return .enhancedLibreOffice
            }

        case .microsoftOfficeIfInstalled:
            switch inputFormat {
            case .docx, .doc, .odt, .rtf:
                return installedApps.hasWord ? .microsoftOfficeIfInstalled : .enhancedLibreOffice
            case .xlsx, .xls, .ods, .csv:
                return installedApps.hasExcel ? .microsoftOfficeIfInstalled : .enhancedLibreOffice
            case .pptx, .ppt, .odp:
                return installedApps.hasPowerPoint ? .microsoftOfficeIfInstalled : .enhancedLibreOffice
            default:
                return .enhancedLibreOffice
            }
        }
    }

    // MARK: - Native Export Execution

    /// Attempts a forward PDF export using the user's preferred native app via argv-only `osascript`.
    /// Returns `nil` silently under tests or on any error/timeout so `OfficeConversionEngine` falls back cleanly to LibreOffice.
    static func tryNativeExportToPDF(
        input: URL,
        inputFormat: FileFormat,
        outputDirectory: URL,
        options: ConversionOptions,
        preference: OfficePDFEnginePreference,
        iWorkBridge: IWorkConversionBridge,
        progress: @escaping @Sendable (ConversionProgress) -> Void
    ) async -> URL? {
        guard !AppStoragePaths.isRunningUnderTests,
              preference != .enhancedLibreOffice else {
            return nil
        }

        guard FileManager.default.fileExists(atPath: input.path),
              (try? OutputReservationCoordinator.validateWritableDirectory(outputDirectory)) != nil else {
            return nil
        }

        let installedApps = detectInstalledApps()
        let resolvedEngine = resolveEngineForForwardPDF(
            inputFormat: inputFormat,
            preference: preference,
            installedApps: installedApps
        )

        guard resolvedEngine != .enhancedLibreOffice,
              let target = nativeTarget(for: inputFormat, resolvedEngine: resolvedEngine) else {
            return nil
        }

        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("LocalConvert-NativeOffice-\(UUID().uuidString)", isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
        } catch {
            logger.debug("Failed to create temp directory for native PDF export: \(error.localizedDescription, privacy: .public)")
            return nil
        }
        defer {
            try? FileManager.default.removeItem(at: tempRoot)
        }

        let safeBase = OutputReservationCoordinator.sanitizedOutputBaseName(for: input, options: options)
        let stagedFilename = OutputReservationCoordinator.makeOutputFilename(
            baseName: safeBase,
            extension: FileFormat.pdf.fileExtension
        )
        let tempPDF = tempRoot.appendingPathComponent(stagedFilename)

        if target.requiresEmptyDestinationFile {
            _ = FileManager.default.createFile(atPath: tempPDF.path, contents: nil)
        }

        let resolvedBundleID: String? = {
            guard case .iWork(let app) = target,
                  let appURL = iWorkBridge.applicationURL(for: app) else {
                return nil
            }
            return iWorkBridge.environment.readBundleIdentifier(appURL)
        }()

        let script = appleScriptTemplate(for: target, resolvedBundleIdentifier: resolvedBundleID)
        let args = ["-e", script, input.path, tempPDF.path]

        progress(.determinate(0.25, message: "Exporting to PDF with \(target.displayName)..."))

        do {
            let output = try await iWorkBridge.environment.runProcess(
                IWorkConversionBridge.osascriptExecutablePath,
                args,
                nativeExportTimeoutSeconds
            )

            guard output.terminationStatus == 0 else {
                logger.debug("Native PDF export exited \(output.terminationStatus) via \(target.displayName, privacy: .public); falling back to LibreOffice.")
                return nil
            }

            try Task.checkCancellation()

            guard let pdfDocument = PDFDocument(url: tempPDF), pdfDocument.pageCount > 0 else {
                logger.debug("Native PDF export produced empty or unreadable PDF via \(target.displayName, privacy: .public); falling back to LibreOffice.")
                return nil
            }

            progress(.determinate(0.85, message: "Finalizing PDF output..."))

            let finalOutput = try ConversionManager.finalizeOutputFile(
                from: tempPDF,
                for: input,
                format: .pdf,
                in: outputDirectory,
                options: options
            )

            progress(.determinate(1.0, message: "Complete"))
            logger.info("Native PDF export succeeded via \(target.displayName, privacy: .public): \(input.lastPathComponent) -> \(finalOutput.lastPathComponent)")
            return finalOutput
        } catch {
            logger.debug("Native PDF export failed via \(target.displayName, privacy: .public): \(error.localizedDescription, privacy: .public); falling back to LibreOffice.")
            return nil
        }
    }

    // MARK: - Target & Static AppleScript Templates (Argv-Only, Zero Interpolation)

    private static func nativeTarget(
        for inputFormat: FileFormat,
        resolvedEngine: OfficePDFEnginePreference
    ) -> NativePDFTarget? {
        switch resolvedEngine {
        case .enhancedLibreOffice:
            return nil
        case .appleIWorkIfInstalled:
            switch inputFormat {
            case .docx, .doc, .rtf, .txt: return .iWork(.pages)
            case .xlsx, .xls, .csv, .tsv: return .iWork(.numbers)
            case .pptx, .ppt: return .iWork(.keynote)
            default: return nil
            }
        case .microsoftOfficeIfInstalled:
            switch inputFormat {
            case .docx, .doc, .odt, .rtf: return .word
            case .xlsx, .xls, .ods, .csv: return .excel
            case .pptx, .ppt, .odp: return .powerPoint
            default: return nil
            }
        }
    }

    private static func appleScriptTemplate(
        for target: NativePDFTarget,
        resolvedBundleIdentifier: String?
    ) -> String {
        switch target {
        case .iWork(.pages):
            return resolvedBundleIdentifier == "com.apple.Pages" ? pagesModernPDFScript : pagesLegacyPDFScript
        case .iWork(.numbers):
            return resolvedBundleIdentifier == "com.apple.Numbers" ? numbersModernPDFScript : numbersLegacyPDFScript
        case .iWork(.keynote):
            return resolvedBundleIdentifier == "com.apple.Keynote" ? keynoteModernPDFScript : keynoteLegacyPDFScript
        case .word:
            return wordPDFScript
        case .excel:
            return excelPDFScript
        case .powerPoint:
            return powerPointPDFScript
        }
    }

    private static let pagesLegacyPDFScript = #"""
    on run argv
        set inputPath to item 1 of argv
        set outputPath to item 2 of argv
        set inputFile to (POSIX file inputPath) as alias
        set outputFile to POSIX file outputPath
        tell application id "com.apple.iWork.Pages"
            set targetDoc to open inputFile
            try
                export targetDoc to outputFile as PDF
            on error errMsg number errNum
                try
                    close targetDoc saving no
                end try
                error errMsg number errNum
            end try
            try
                close targetDoc saving no
            end try
        end tell
    end run
    """#

    private static let pagesModernPDFScript = #"""
    on run argv
        set inputPath to item 1 of argv
        set outputPath to item 2 of argv
        set inputFile to (POSIX file inputPath) as alias
        set outputFile to POSIX file outputPath
        tell application id "com.apple.Pages"
            set targetDoc to open inputFile
            try
                export targetDoc to outputFile as PDF
            on error errMsg number errNum
                try
                    close targetDoc saving no
                end try
                error errMsg number errNum
            end try
            try
                close targetDoc saving no
            end try
        end tell
    end run
    """#

    private static let numbersLegacyPDFScript = #"""
    on run argv
        set inputPath to item 1 of argv
        set outputPath to item 2 of argv
        set inputFile to (POSIX file inputPath) as alias
        set outputFile to POSIX file outputPath
        tell application id "com.apple.iWork.Numbers"
            set targetDoc to open inputFile
            try
                export targetDoc to outputFile as PDF
            on error errMsg number errNum
                try
                    close targetDoc saving no
                end try
                error errMsg number errNum
            end try
            try
                close targetDoc saving no
            end try
        end tell
    end run
    """#

    private static let numbersModernPDFScript = #"""
    on run argv
        set inputPath to item 1 of argv
        set outputPath to item 2 of argv
        set inputFile to (POSIX file inputPath) as alias
        set outputFile to POSIX file outputPath
        tell application id "com.apple.Numbers"
            set targetDoc to open inputFile
            try
                export targetDoc to outputFile as PDF
            on error errMsg number errNum
                try
                    close targetDoc saving no
                end try
                error errMsg number errNum
            end try
            try
                close targetDoc saving no
            end try
        end tell
    end run
    """#

    private static let keynoteLegacyPDFScript = #"""
    on run argv
        set inputPath to item 1 of argv
        set outputPath to item 2 of argv
        set inputFile to (POSIX file inputPath) as alias
        set outputFile to POSIX file outputPath
        tell application id "com.apple.iWork.Keynote"
            set targetDoc to open inputFile
            try
                export targetDoc to outputFile as PDF
            on error errMsg number errNum
                try
                    close targetDoc saving no
                end try
                error errMsg number errNum
            end try
            try
                close targetDoc saving no
            end try
        end tell
    end run
    """#

    private static let keynoteModernPDFScript = #"""
    on run argv
        set inputPath to item 1 of argv
        set outputPath to item 2 of argv
        set inputFile to (POSIX file inputPath) as alias
        set outputFile to POSIX file outputPath
        tell application id "com.apple.Keynote"
            set targetDoc to open inputFile
            try
                export targetDoc to outputFile as PDF
            on error errMsg number errNum
                try
                    close targetDoc saving no
                end try
                error errMsg number errNum
            end try
            try
                close targetDoc saving no
            end try
        end tell
    end run
    """#

    private static let wordPDFScript = #"""
    on run argv
        set inputPath to item 1 of argv
        set outputPath to item 2 of argv
        set inputFile to (POSIX file inputPath) as alias
        tell application id "com.microsoft.Word"
            open inputFile
            set targetDoc to active document
            try
                save as targetDoc file name outputPath file format format PDF
            on error errMsg number errNum
                try
                    close targetDoc saving no
                end try
                error errMsg number errNum
            end try
            try
                close targetDoc saving no
            end try
        end tell
    end run
    """#

    private static let excelPDFScript = #"""
    on run argv
        set inputPath to item 1 of argv
        set outputPath to item 2 of argv
        set inputFile to (POSIX file inputPath) as alias
        tell application id "com.microsoft.Excel"
            open inputFile
            set targetBook to active workbook
            try
                save workbook as targetBook filename outputPath file format PDF file format with overwrite
            on error errMsg number errNum
                try
                    close targetBook saving no
                end try
                error errMsg number errNum
            end try
            try
                close targetBook saving no
            end try
        end tell
    end run
    """#

    private static let powerPointPDFScript = #"""
    on run argv
        set inputPath to item 1 of argv
        set outputPath to item 2 of argv
        set inputFile to (POSIX file inputPath) as alias
        set outputFile to POSIX file outputPath
        tell application id "com.microsoft.Powerpoint"
            open inputFile
            set targetPres to active presentation
            try
                save targetPres in outputFile as save as PDF
            on error errMsg number errNum
                try
                    close targetPres saving no
                end try
                error errMsg number errNum
            end try
            try
                close targetPres saving no
            end try
        end tell
    end run
    """#
}
