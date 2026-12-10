import Foundation
import AppKit
import SwiftUI

// MARK: - Post-Output Edit Routing Destination

enum PostOutputEditDestination: String, Equatable, Sendable {
    case mediaViewer
    case audioToolbox
    case pdfToolbox
    case convertQueue
}

enum PostOutputStudioDestination: String, Equatable, Sendable {
    case pdfToolbox
    case imageToolbox
    case videoToolbox

    var localizedActionTitle: String {
        switch self {
        case .pdfToolbox:
            return String(localized: "Open in PDF Toolbox")
        case .imageToolbox:
            return String(localized: "Open in Image Toolbox")
        case .videoToolbox:
            return String(localized: "Open in Video Toolbox")
        }
    }

    var systemImage: String {
        switch self {
        case .pdfToolbox:
            return "doc.viewfinder"
        case .imageToolbox:
            return "photo.stack"
        case .videoToolbox:
            return "film.stack"
        }
    }

    var accessibilityIdentifier: String {
        switch self {
        case .pdfToolbox:
            return "output.action.openInPDFToolbox"
        case .imageToolbox:
            return "output.action.openInImageToolbox"
        case .videoToolbox:
            return "output.action.openInVideoToolbox"
        }
    }
}

// MARK: - Shared Post-Output Quick Action Helper (LC-001 Safe)

enum PostOutputActionHelper {

    static func preferredEditDestination(for url: URL) -> PostOutputEditDestination {
        guard let fmt = FileDetector.detectFormat(url: url) else {
            return .convertQueue
        }
        switch fmt.category {
        case .image, .video:
            return .mediaViewer
        case .audio:
            return .audioToolbox
        case .document:
            return fmt == .pdf ? .pdfToolbox : .convertQueue
        case .subtitle, .archive:
            return .convertQueue
        }
    }

    static func studioDestination(for url: URL) -> PostOutputStudioDestination? {
        guard let fmt = FileDetector.detectFormat(url: url) ?? FileFormat.from(extension: url.pathExtension) else {
            return nil
        }
        if fmt == .pdf {
            return .pdfToolbox
        }
        switch fmt.category {
        case .image:
            return .imageToolbox
        case .video:
            return .videoToolbox
        case .document, .audio, .subtitle, .archive:
            return nil
        }
    }

    @MainActor
    @discardableResult
    static func openInStudio(_ url: URL, appState: AppState) -> PostOutputStudioDestination? {
        guard FileManager.default.fileExists(atPath: url.path) else {
            appState.dropFeedbackText = String(localized: "Output file is no longer available.")
            return nil
        }
        guard let destination = studioDestination(for: url) else {
            return nil
        }
        switch destination {
        case .pdfToolbox:
            appState.openPDFToolbox(fileURL: url)
        case .imageToolbox:
            appState.openImageToolbox(imageURL: url)
        case .videoToolbox:
            appState.openVideoToolbox(videoURL: url)
        }
        return destination
    }

    @MainActor
    static func revealInFinder(_ url: URL) {
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    @MainActor
    static func copyPathToPasteboard(_ url: URL, appState: AppState? = nil) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(url.path, forType: .string)
        appState?.dropFeedbackText = String(localized: "Copied path for \"\(url.lastPathComponent)\"")
    }

    @MainActor
    @discardableResult
    static func copyFileToPasteboard(_ url: URL, appState: AppState? = nil, pasteboard: NSPasteboard = .general) -> Bool {
        guard FileManager.default.fileExists(atPath: url.path) else {
            appState?.dropFeedbackText = String(localized: "Output file is no longer available.")
            return false
        }
        pasteboard.clearContents()
        let wrote = pasteboard.writeObjects([url as NSURL])
        if wrote {
            appState?.dropFeedbackText = String(localized: "Copied file \"\(url.lastPathComponent)\" to clipboard")
        }
        return wrote
    }

    @MainActor
    static func reopenForEditing(_ url: URL, appState: AppState) {
        switch preferredEditDestination(for: url) {
        case .mediaViewer:
            appState.openInMediaViewer(url)
        case .audioToolbox:
            appState.addFiles(urls: [url])
            let stdPath = url.standardizedFileURL.path
            if let match = appState.droppedFiles.first(where: { $0.url.standardizedFileURL.path == stdPath }) {
                appState.audioToolboxStore.selectedFileIds = [match.id]
            }
            appState.audioToolboxStore.selectedSection = .convert
            appState.openAudioTools()
        case .pdfToolbox:
            appState.addFiles(urls: [url])
            appState.selectedTab = .pdfToolbox
        case .convertQueue:
            appState.addFiles(urls: [url])
            appState.selectedTab = .convert
        }
    }

    /// Packages `url` non-destructively into a Shareable ZIP beside it using `OutputReservationCoordinator`.
    @MainActor
    static func packageIntoShareableZip(_ url: URL, appState: AppState) {
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        let destDir = url.deletingLastPathComponent()
        let baseName = FileFormat.baseNameByStrippingExtension(from: url) + "_Shareable"
        let inputSize = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.int64Value ?? 0
        let resolveAppState: @MainActor @Sendable () -> AppState? = { [weak appState] in appState }

        appState.dropFeedbackText = String(localized: "Packaging \"\(url.lastPathComponent)\" into Shareable ZIP...")

        Task {
            do {
                let zipURL = try await ArchiveInspectorEngine.createShareableZip(
                    inputs: [url],
                    outputDirectory: destDir,
                    archiveBaseName: baseName,
                    password: nil
                )
                guard let appState = resolveAppState() else { return }
                let zipBytes = (try? FileManager.default.attributesOfItem(atPath: zipURL.path)[.size] as? NSNumber)?.int64Value ?? 0
                let sizeStr = ByteCountFormatter.string(fromByteCount: zipBytes, countStyle: .file)
                appState.dropFeedbackText = String(localized: "Created shareable ZIP \"\(zipURL.lastPathComponent)\" (\(sizeStr))")

                if AppSettings.shared.saveConversionHistory {
                    appState.historyManager.addEntry(
                        ConversionHistoryItem(
                            inputFilename: url.lastPathComponent,
                            inputFormatName: FileDetector.detectFormat(url: url)?.displayName ?? url.pathExtension.uppercased(),
                            outputFilename: zipURL.lastPathComponent,
                            outputFormatName: FileFormat.zip.displayName,
                            status: .completed,
                            inputSizeBytes: inputSize,
                            outputSizeBytes: zipBytes,
                            presetName: "Shareable ZIP Package",
                            outputURLPath: zipURL.path,
                            inputURLPath: url.path,
                            source: .manual
                        )
                    )
                }
            } catch {
                resolveAppState()?.showError(message: error.localizedDescription)
            }
        }
    }
}

// MARK: - Reusable Post-Output Quick Actions Menu Items

struct PostOutputQuickActionsMenuItems: View {
    let url: URL
    let appState: AppState
    var includeCopyPath: Bool = false

    var body: some View {
        if let studio = PostOutputActionHelper.studioDestination(for: url) {
            Button {
                PostOutputActionHelper.openInStudio(url, appState: appState)
            } label: {
                Label(studio.localizedActionTitle, systemImage: studio.systemImage)
            }
            .accessibilityIdentifier(studio.accessibilityIdentifier)

            Divider()
        }

        Button {
            PostOutputActionHelper.copyFileToPasteboard(url, appState: appState)
        } label: {
            Label("Copy File to Clipboard", systemImage: "doc.on.clipboard")
        }
        .accessibilityIdentifier("output.action.copyFile")

        if includeCopyPath {
            Button {
                PostOutputActionHelper.copyPathToPasteboard(url, appState: appState)
            } label: {
                Label("Copy Path", systemImage: "doc.on.doc")
            }
        }

        Button {
            PostOutputActionHelper.packageIntoShareableZip(url, appState: appState)
        } label: {
            Label("Package into Shareable ZIP", systemImage: "shippingbox.fill")
        }

        Button {
            PostOutputActionHelper.reopenForEditing(url, appState: appState)
        } label: {
            Label("Re-open for Editing", systemImage: "slider.horizontal.3")
        }
    }
}
