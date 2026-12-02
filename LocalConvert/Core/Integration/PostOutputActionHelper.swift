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
    static func copyFileToPasteboard(_ url: URL, appState: AppState? = nil) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.writeObjects([url as NSURL])
        appState?.dropFeedbackText = String(localized: "Copied file \"\(url.lastPathComponent)\" to clipboard")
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
        Button {
            PostOutputActionHelper.copyFileToPasteboard(url, appState: appState)
        } label: {
            Label("Copy File (Paste to Share)", systemImage: "doc.on.clipboard")
        }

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
