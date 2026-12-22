import SwiftUI
import AppKit

// MARK: - Command Palette Models

enum CommandPaletteCategory: String, CaseIterable, Identifiable, Sendable, Hashable {
    case navigation = "Navigation"
    case mediaViewer = "Media Viewer"
    case audioWorkspace = "Audio Workspace"
    case tools = "Tools"
    case preset = "Presets"
    case pdfTool = "PDF Toolbox"
    case imageTool = "Image Toolbox"
    case videoTool = "Video Toolbox"

    var id: String { rawValue }

    func localizedTitle(locale: Locale = .current) -> String {
        AppLocalization.string(rawValue, locale: locale)
    }

    var priority: Int {
        switch self {
        case .navigation: return 5
        case .mediaViewer: return 4
        case .audioWorkspace: return 4
        case .tools: return 4
        case .preset: return 3
        case .pdfTool: return 2
        case .imageTool: return 1
        case .videoTool: return 2
        }
    }

    var badgeTint: Color {
        switch self {
        case .navigation: return AppTheme.Colors.accent
        case .mediaViewer: return .teal
        case .audioWorkspace: return AppTheme.Colors.info
        case .tools: return .indigo
        case .preset: return AppTheme.Colors.success
        case .pdfTool: return AppTheme.Colors.warning
        case .imageTool: return .purple
        case .videoTool: return .orange
        }
    }
}

enum CommandPaletteAction: Equatable, Hashable, Sendable {
    case navigationTab(AppNavigationTab)
    case openMediaViewer
    case captureScreen(ScreenCaptureDelay)
    case openQuickQRGenerator
    case openKeyboardShortcuts
    case batchRenameFiles
    case findDuplicateFiles
    case openFolderSpaceAnalyzer
    case openReduceFileSize
    case openAudioSizeReducer
    case openSpotifyCompatibility
    case openArchiveInspector
    case openTextAndURLUtility
    case captureScreenTextOCR
    case clipboardOptimizeImage(downscaleRetina: Bool)
    case clipboardRemoveBackground
    case clipboardConvertImage(ClipboardImageOutputFormat)
    case clipboardExtractTextOCR
    case toggleDropShelf
    case showOnboardingWelcome
    case recordVoiceMemo
    case exportRedactedDiagnostics
    case pdfTool(operationID: String)
    case imageSection(ImageToolboxSection)
    case videoSection(VideoToolboxSection)
    case audioWorkspaceMode(AudioWorkspaceMode)
    case preset(SavedPreset)
    case pipeline(AutomationPipeline)
}

struct CommandPaletteItem: Identifiable, Equatable, Hashable, Sendable {
    let id: String
    let title: String
    let subtitle: String
    let category: CommandPaletteCategory
    let systemImage: String
    let keywords: [String]
    let shortcutHint: String?
    let action: CommandPaletteAction

    init(
        id: String,
        title: String,
        subtitle: String,
        category: CommandPaletteCategory,
        systemImage: String,
        keywords: [String] = [],
        shortcutHint: String? = nil,
        action: CommandPaletteAction
    ) {
        self.id = id
        self.title = title
        self.subtitle = subtitle
        self.category = category
        self.systemImage = systemImage
        self.keywords = keywords
        self.shortcutHint = shortcutHint
        self.action = action
    }
}

// MARK: - Command Palette Controller

@MainActor
final class CommandPaletteController: ObservableObject {
    static let shared = CommandPaletteController()

    @Published var isPresented: Bool = false

    init(isPresented: Bool = false) {
        self.isPresented = isPresented
    }

    func open() {
        isPresented = true
    }

    func dismiss() {
        isPresented = false
    }

    func toggle() {
        isPresented.toggle()
    }
}

// MARK: - Catalog Builder

enum CommandPaletteCatalog {

    private struct PDFToolDescriptor: Sendable {
        let operationID: String
        let title: String
        let subtitle: String
        let systemImage: String
        let keywords: [String]
    }

    private static let pdfTools: [PDFToolDescriptor] = [
        PDFToolDescriptor(
            operationID: "merge",
            title: "Merge PDFs",
            subtitle: "Combine multiple PDF documents into one sequential file",
            systemImage: "doc.on.doc",
            keywords: ["pdf", "combine", "join", "concatenate", "birleştir", "birlestir", "ekle"]
        ),
        PDFToolDescriptor(
            operationID: "separatePages",
            title: "Split Pages",
            subtitle: "Separate multi-up grid PDF pages into individual pages",
            systemImage: "square.split.2x2",
            keywords: ["pdf", "split", "grid", "separate", "multi-up", "böl", "bol", "sayfaları böl", "ayır"]
        ),
        PDFToolDescriptor(
            operationID: "splitEveryPage",
            title: "Split Every Page",
            subtitle: "Split each PDF page into a separate document",
            systemImage: "arrow.up.doc",
            keywords: ["pdf", "split", "burst", "all pages", "böl", "bol", "her sayfayı böl", "sayfa ayır"]
        ),
        PDFToolDescriptor(
            operationID: "splitRanges",
            title: "Split by Ranges",
            subtitle: "Extract custom page ranges into individual PDFs",
            systemImage: "scissors",
            keywords: ["pdf", "split", "ranges", "pages", "aralık", "aralığa göre böl", "sayfa aralığı"]
        ),
        PDFToolDescriptor(
            operationID: "extract",
            title: "Extract Pages",
            subtitle: "Extract specific pages from a PDF document",
            systemImage: "doc.text.magnifyingglass",
            keywords: ["pdf", "extract", "pages", "çıkar", "cikar", "sayfa çıkar"]
        ),
        PDFToolDescriptor(
            operationID: "delete",
            title: "Delete Pages",
            subtitle: "Remove specified pages from a PDF document",
            systemImage: "trash",
            keywords: ["pdf", "delete", "remove", "pages", "sil", "sayfa sil", "kaldır"]
        ),
        PDFToolDescriptor(
            operationID: "reorder",
            title: "Reorder Pages",
            subtitle: "Reorder PDF pages in a custom sequence",
            systemImage: "arrow.up.arrow.down.square",
            keywords: ["pdf", "reorder", "arrange", "sort", "sırala", "sirala", "sayfa sırala", "düzenle"]
        ),
        PDFToolDescriptor(
            operationID: "rotate",
            title: "Rotate Pages",
            subtitle: "Rotate pages in a PDF document by 90°, 180°, or 270°",
            systemImage: "rotate.right",
            keywords: ["pdf", "rotate", "orientation", "turn", "döndür", "dondur", "çevir", "sayfa döndür"]
        ),
        PDFToolDescriptor(
            operationID: "compress",
            title: "Compress PDF",
            subtitle: "Optimize and reduce PDF file size with DPI and quality profiles",
            systemImage: "arrow.down.right.and.arrow.up.left",
            keywords: ["pdf", "compress", "optimize", "shrink", "reduce size", "sıkıştır", "sikistir", "küçült", "boyut"]
        ),
        PDFToolDescriptor(
            operationID: "ocr",
            title: "OCR & Searchable PDF",
            subtitle: "Recognize scanned text via Apple Vision and embed searchable text",
            systemImage: "text.viewfinder",
            keywords: ["pdf", "ocr", "scan", "recognize text", "searchable", "vision", "metin tanıma", "tara", "aranabilir"]
        ),
        PDFToolDescriptor(
            operationID: "redact",
            title: "Redact PDF",
            subtitle: "Permanently purge selected text, regions, and annotations",
            systemImage: "eye.slash.fill",
            keywords: ["pdf", "redact", "censor", "purge", "privacy", "sansürle", "sansurle", "gizle", "karart", "gizlilik"]
        ),
        PDFToolDescriptor(
            operationID: "pdfToImages",
            title: "PDF → Images",
            subtitle: "Render PDF pages into high-resolution image files",
            systemImage: "photo.on.rectangle",
            keywords: ["pdf", "images", "png", "rasterize", "render", "export", "pdf to images", "görseller", "resim", "dışa aktar"]
        ),
        PDFToolDescriptor(
            operationID: "imagesToPDF",
            title: "Images → PDF",
            subtitle: "Combine image files into a single PDF document",
            systemImage: "doc.append",
            keywords: ["pdf", "images", "combine", "create pdf", "images to pdf", "görsellerden pdf", "resimden pdf", "birleştir"]
        ),
        PDFToolDescriptor(
            operationID: "inspectSecurity",
            title: "Inspect & Security",
            subtitle: "Inspect fonts, encryption, permissions, and PDF security",
            systemImage: "lock.shield",
            keywords: ["pdf", "security", "password", "encrypt", "decrypt", "permissions", "inspect", "güvenlik", "guvenlik", "şifre", "parola", "incele"]
        ),
        PDFToolDescriptor(
            operationID: "pageStudio",
            title: "Page Studio",
            subtitle: "Visually organize, duplicate, crop, resize, and split PDF pages",
            systemImage: "square.grid.2x2",
            keywords: ["pdf", "page studio", "organize", "visual", "sayfa stüdyosu", "sayfa düzeni", "kırp", "kirp"]
        ),
        PDFToolDescriptor(
            operationID: "annotate",
            title: "Annotate & Edit",
            subtitle: "Add highlights, notes, callouts, ink, and shapes to PDFs",
            systemImage: "pencil.and.outline",
            keywords: ["pdf", "annotate", "markup", "highlight", "edit", "not", "işaretle", "düzenle", "vurgula"]
        ),
        PDFToolDescriptor(
            operationID: "pdfa",
            title: "PDF/A & Archiving",
            subtitle: "Convert to archival ISO 19005 PDF/A profiles and verify compliance",
            systemImage: "archivebox",
            keywords: ["pdf", "pdfa", "pdf/a", "archiving", "iso", "arşiv", "arsiv", "arşivleme"]
        ),
        PDFToolDescriptor(
            operationID: "compare",
            title: "Compare PDFs",
            subtitle: "Inspect text and visual pixel diffs between two PDFs",
            systemImage: "doc.on.doc.fill",
            keywords: ["pdf", "compare", "diff", "karşılaştır", "karsilastir", "fark"]
        ),
        PDFToolDescriptor(
            operationID: "forms",
            title: "PDF Forms",
            subtitle: "Inspect, edit, and flatten AcroForm PDF fields",
            systemImage: "list.bullet.rectangle",
            keywords: ["pdf", "forms", "acroform", "flatten", "form", "formlar", "düzleştir"]
        ),
        PDFToolDescriptor(
            operationID: "normalizePageSizes",
            title: "Normalize Page Sizes",
            subtitle: "Fit every PDF page to a consistent target paper size",
            systemImage: "doc.text.magnifyingglass",
            keywords: ["pdf", "normalize", "a4", "letter", "paper size", "sayfa boyutu", "boyut", "standartlaştır"]
        ),
        PDFToolDescriptor(
            operationID: "slidePrintPrep",
            title: "Slides & Print Prep",
            subtitle: "Create N-up sheets, auto-crop white margins, or invert dark slides",
            systemImage: "rectangle.grid.2x2",
            keywords: ["pdf", "n-up", "2-up", "4-up", "6-up", "slides", "print prep", "crop margins", "auto-crop", "invert pdf", "grayscale", "slayt", "baskı", "baski", "kenar kırp", "kenar kirp", "renk ters çevir", "gri ton"]
        )
    ]

    static func buildItems(
        presets: [SavedPreset],
        pipelines: [AutomationPipeline] = [],
        locale: Locale = .current
    ) -> [CommandPaletteItem] {
        let bundle = AppLocalization.bundle(for: locale)
        func tr(_ key: String) -> String {
            AppLocalization.string(key, locale: locale)
        }

        var items: [CommandPaletteItem] = []

        // 1. Top-level navigation tabs
        for tab in AppNavigationTab.allCases {
            let meta = navigationMetadata(for: tab)
            let shortcut = meta.shortcutID.flatMap { KeyboardShortcutDescriptor.descriptor(forID: $0)?.shortcut }
            items.append(
                CommandPaletteItem(
                    id: "tab.\(tab.rawValue.lowercased().replacingOccurrences(of: " ", with: "_"))",
                    title: tr(tab.rawValue),
                    subtitle: tr(meta.subtitle),
                    category: .navigation,
                    systemImage: tab.iconName,
                    keywords: [tab.rawValue] + meta.keywords,
                    shortcutHint: shortcut,
                    action: .navigationTab(tab)
                )
            )
        }

        // 2. Unified Media Viewer & Quick Utilities
        items.append(
            CommandPaletteItem(
                id: "mediaviewer.open",
                title: tr("Open Media Viewer (Photo, Markup & Video Editor)"),
                subtitle: tr("Open an image or video to view, annotate, trim, or crop locally"),
                category: .mediaViewer,
                systemImage: "photo.on.rectangle.angled",
                keywords: ["Open Media Viewer", "media viewer", "photo", "image", "video", "markup", "annotate", "trim", "crop", "player", "preview", "medya görüntüleyici", "fotoğraf", "video", "kırp", "kirp", "düzenle"],
                shortcutHint: nil,
                action: .openMediaViewer
            )
        )

        items.append(
            CommandPaletteItem(
                id: "tools.capture.instant",
                title: tr("Capture Screen to Markup (Instant)"),
                subtitle: tr("Take an immediate screenshot and open it in Media Viewer"),
                category: .tools,
                systemImage: "camera.viewfinder",
                keywords: ["Capture Screen to Markup (Instant)", "capture", "screenshot", "screen", "markup", "instant", "snap", "ekran görüntüsü", "ekran yakala", "anında"],
                shortcutHint: nil,
                action: .captureScreen(.instant)
            )
        )

        items.append(
            CommandPaletteItem(
                id: "tools.capture.3s",
                title: tr("Capture Screen to Markup (3s Timer)"),
                subtitle: tr("Wait 3 seconds, capture screenshot, and open in Media Viewer"),
                category: .tools,
                systemImage: "timer",
                keywords: ["Capture Screen to Markup (3s Timer)", "capture", "screenshot", "screen", "timer", "3s", "delay", "markup", "ekran görüntüsü", "zamanlayıcı", "3 sn"],
                shortcutHint: nil,
                action: .captureScreen(.threeSeconds)
            )
        )

        items.append(
            CommandPaletteItem(
                id: "tools.capture.5s",
                title: tr("Capture Screen to Markup (5s Timer)"),
                subtitle: tr("Wait 5 seconds, capture screenshot, and open in Media Viewer"),
                category: .tools,
                systemImage: "timer",
                keywords: ["Capture Screen to Markup (5s Timer)", "capture", "screenshot", "screen", "timer", "5s", "delay", "markup", "ekran görüntüsü", "zamanlayıcı", "5 sn"],
                shortcutHint: nil,
                action: .captureScreen(.fiveSeconds)
            )
        )

        items.append(
            CommandPaletteItem(
                id: "tools.quick_qr",
                title: tr("Quick QR Generator"),
                subtitle: tr("Generate an offline QR code PNG for a URL, text, or Wi-Fi network"),
                category: .tools,
                systemImage: "qrcode",
                keywords: ["Quick QR Generator", "qr", "qr code", "wifi", "url", "barcode", "generator", "karekod", "qr kod", "oluşturucu"],
                shortcutHint: nil,
                action: .openQuickQRGenerator
            )
        )

        items.append(
            CommandPaletteItem(
                id: "tools.keyboard_shortcuts",
                title: tr("Keyboard Shortcuts Cheatsheet"),
                subtitle: tr("View all navigation, editing, conversion, and Media Viewer shortcuts"),
                category: .tools,
                systemImage: "keyboard",
                keywords: ["Keyboard Shortcuts Cheatsheet", "shortcuts", "cheatsheet", "hotkeys", "keys", "help", "kısayollar", "kisayollar", "klavye kısayolları", "tuşlar"],
                shortcutHint: "⌘/",
                action: .openKeyboardShortcuts
            )
        )

        items.append(
            CommandPaletteItem(
                id: "tools.batch_rename",
                title: tr("Batch Rename Files"),
                subtitle: tr("Rename queued files with live Before → After preview, numbering, and undo"),
                category: .tools,
                systemImage: "pencil.and.list.clipboard",
                keywords: ["Batch Rename Files", "batch", "rename", "files", "prefix", "suffix", "numbering", "replace", "case", "toplu yeniden adlandır", "yeniden adlandır", "dosya adı"],
                shortcutHint: nil,
                action: .batchRenameFiles
            )
        )

        items.append(
            CommandPaletteItem(
                id: "tools.duplicate_finder",
                title: tr("Find Duplicate Files (SHA-256)"),
                subtitle: tr("Scan a folder for byte-identical duplicates and move extras safely to Trash"),
                category: .tools,
                systemImage: "doc.on.doc.fill",
                keywords: ["Find Duplicate Files (SHA-256)", "duplicate", "finder", "sha256", "sha-256", "hash", "cleanup", "trash", "yineleme", "yinelenen", "kopya dosya", "temizlik"],
                shortcutHint: nil,
                action: .findDuplicateFiles
            )
        )

        items.append(
            CommandPaletteItem(
                id: "tools.reduce_file_size",
                title: tr("Reduce File Size..."),
                subtitle: tr("Shrink audio, images, PDFs, or videos by %, MB, or presets — or package into a Shareable ZIP"),
                category: .tools,
                systemImage: "arrow.down.right.and.arrow.up.left",
                keywords: ["Reduce File Size...", "reduce", "file", "size", "compress", "shrink", "mb", "percent", "smaller", "audio", "video", "image", "pdf", "zip", "email", "discord", "whatsapp", "boyut", "dosya boyutunu küçült", "küçült", "sıkıştır", "sikistir"],
                shortcutHint: nil,
                action: .openReduceFileSize
            )
        )

        items.append(
            CommandPaletteItem(
                id: "tools.folder_space_analyzer",
                title: tr("Folder Space Analyzer & Cleanup"),
                subtitle: tr("Find largest files, reclaimable space, move extras to Trash, or copy-organize by type"),
                category: .tools,
                systemImage: "chart.pie.fill",
                keywords: ["Folder Space Analyzer & Cleanup", "folder", "space", "disk", "analyzer", "cleanup", "largest", "trash", "organize", "klasör alanı", "disk alanı", "temizlik", "çözümleyici"],
                shortcutHint: nil,
                action: .openFolderSpaceAnalyzer
            )
        )

        items.append(
            CommandPaletteItem(
                id: "tools.audio_size_reducer",
                title: tr("Audio File Size Reducer (% / MB / Presets)"),
                subtitle: tr("Shrink audio by percentage, target MB, or Voice / Balanced / Compact presets"),
                category: .audioWorkspace,
                systemImage: "arrow.down.right.and.arrow.up.left",
                keywords: ["Audio File Size Reducer (% / MB / Presets)", "audio", "size", "reduce", "compress", "percent", "mb", "podcast", "voice", "compact", "bitrate", "ses boyutu", "ses sıkıştır", "boyut küçült"],
                shortcutHint: nil,
                action: .openAudioSizeReducer
            )
        )

        items.append(
            CommandPaletteItem(
                id: "tools.spotify_compatibility",
                title: tr("Spotify Local Files Compatibility"),
                subtitle: tr("Inspect audio tracks for Spotify compatibility, cover art, and safe normalization"),
                category: .audioWorkspace,
                systemImage: "checkmark.seal",
                keywords: ["Spotify Local Files Compatibility", "spotify", "local", "files", "cover", "art", "tags", "mp3", "m4a", "compatibility", "uyumluluk", "yerel dosyalar"],
                shortcutHint: nil,
                action: .openSpotifyCompatibility
            )
        )

        items.append(
            CommandPaletteItem(
                id: "tools.archive_inspector",
                title: tr("Archive Inspector & Encrypted ZIP"),
                subtitle: tr("Inspect .zip/.tar/.tgz contents, extract single files, or create shareable & encrypted ZIPs"),
                category: .tools,
                systemImage: "archivebox.fill",
                keywords: ["Archive Inspector & Encrypted ZIP", "archive", "zip", "tar", "tgz", "inspect", "extract", "encrypt", "password", "shareable", "package", "bundle", "arşiv", "arsiv", "şifreli zip", "aç"],
                shortcutHint: nil,
                action: .openArchiveInspector
            )
        )

        items.append(
            CommandPaletteItem(
                id: "tools.text_and_url_utility",
                title: tr("Markdown / JSON / Base64 / URL-to-PDF"),
                subtitle: tr("Convert or save Markdown/TXT/JSON, encode/decode Base64, or save a URL to PDF"),
                category: .tools,
                systemImage: "curlybraces",
                keywords: ["Markdown / JSON / Base64 / URL-to-PDF", "markdown", "json", "base64", "url", "pdf", "html", "txt", "md", "save", "export", "pretty", "minify", "encode", "decode", "metin", "biçimlendir"],
                shortcutHint: nil,
                action: .openTextAndURLUtility
            )
        )

        items.append(
            CommandPaletteItem(
                id: "tools.screen_text_ocr",
                title: tr("Capture Screen Text (OCR)"),
                subtitle: tr("Recognize text on screen locally with Apple Vision and copy to clipboard"),
                category: .tools,
                systemImage: "text.viewfinder",
                keywords: ["Capture Screen Text (OCR)", "ocr", "screen", "text", "clipboard", "textsniper", "capture", "vision", "ekran metni", "metin yakala", "pano"],
                shortcutHint: nil,
                action: .captureScreenTextOCR
            )
        )

        items.append(
            CommandPaletteItem(
                id: "tools.clipboard_optimize_image",
                title: tr("Optimize Clipboard Image"),
                subtitle: tr("Compress the image on your clipboard locally and replace it when smaller"),
                category: .tools,
                systemImage: "wand.and.stars",
                keywords: ["Optimize Clipboard Image", "clipboard", "optimize", "compress", "shrink", "clop", "image", "screenshot", "pano", "pano optimize", "sıkıştır", "sikistir", "küçült"],
                shortcutHint: nil,
                action: .clipboardOptimizeImage(downscaleRetina: false)
            )
        )

        items.append(
            CommandPaletteItem(
                id: "tools.clipboard_optimize_image_retina",
                title: tr("Optimize Clipboard Image (2× → 1× Retina)"),
                subtitle: tr("Halve Retina screenshot dimensions (2× → 1×) and compress on your clipboard"),
                category: .tools,
                systemImage: "arrow.down.right.and.arrow.up.left",
                keywords: ["Optimize Clipboard Image (2× → 1× Retina)", "clipboard", "optimize", "retina", "2x", "1x", "halve", "downscale", "screenshot", "pano", "retina", "yarıya indir", "küçült"],
                shortcutHint: nil,
                action: .clipboardOptimizeImage(downscaleRetina: true)
            )
        )

        items.append(
            CommandPaletteItem(
                id: "tools.clipboard_remove_bg",
                title: tr("Clipboard: Remove Background → Copy PNG"),
                subtitle: tr("Remove background from the image on your clipboard and copy transparent PNG back"),
                category: .tools,
                systemImage: "person.crop.rectangle.badge.plus",
                keywords: ["clipboard", "remove background", "cutout", "copy cutout", "transparent", "png", "vision", "pano", "arka plan kopyala", "dekupe"],
                shortcutHint: nil,
                action: .clipboardRemoveBackground
            )
        )

        items.append(
            CommandPaletteItem(
                id: "tools.clipboard_convert_webp",
                title: tr("Clipboard: Convert Image → WebP"),
                subtitle: tr("Convert the image on your clipboard to WebP and copy the result back"),
                category: .tools,
                systemImage: "photo.badge.arrow.down",
                keywords: ["clipboard", "clipboard webp", "convert", "webp", "copy", "pano", "pano webp", "dönüştür"],
                shortcutHint: nil,
                action: .clipboardConvertImage(.webp)
            )
        )

        items.append(
            CommandPaletteItem(
                id: "tools.clipboard_convert_png",
                title: tr("Clipboard: Convert Image → PNG"),
                subtitle: tr("Convert the image on your clipboard to PNG and copy the result back"),
                category: .tools,
                systemImage: "photo.badge.arrow.down",
                keywords: ["clipboard", "clipboard png", "convert", "png", "copy", "pano", "pano png", "dönüştür"],
                shortcutHint: nil,
                action: .clipboardConvertImage(.png)
            )
        )

        items.append(
            CommandPaletteItem(
                id: "tools.clipboard_convert_jpeg",
                title: tr("Clipboard: Convert Image → JPEG"),
                subtitle: tr("Convert the image on your clipboard to JPEG and copy the result back"),
                category: .tools,
                systemImage: "photo.badge.arrow.down",
                keywords: ["clipboard", "clipboard jpeg", "convert", "jpeg", "jpg", "copy", "pano", "pano jpeg", "dönüştür"],
                shortcutHint: nil,
                action: .clipboardConvertImage(.jpeg)
            )
        )

        items.append(
            CommandPaletteItem(
                id: "tools.clipboard_ocr",
                title: tr("Clipboard Image Text (OCR)"),
                subtitle: tr("Recognize text inside the clipboard image locally and copy text back"),
                category: .tools,
                systemImage: "doc.text.viewfinder",
                keywords: ["clipboard", "pano", "pano ocr", "clipboard ocr", "text", "vision", "metin kopyala"],
                shortcutHint: nil,
                action: .clipboardExtractTextOCR
            )
        )

        items.append(
            CommandPaletteItem(
                id: "tools.toggle_drop_shelf",
                title: tr("Toggle Floating Drop Shelf"),
                subtitle: tr("Show or hide the floating Drop Shelf for pinned presets and pipelines"),
                category: .tools,
                systemImage: "tray.and.arrow.down.fill",
                keywords: ["drop shelf", "floating", "shelf", "pinned", "bırakma rafı", "birakma rafi", "raf"],
                shortcutHint: nil,
                action: .toggleDropShelf
            )
        )

        items.append(
            CommandPaletteItem(
                id: "tools.welcome_guide",
                title: tr("Show Welcome Guide..."),
                subtitle: tr("Choose a starting sidebar workflow profile or tour core shortcuts"),
                category: .tools,
                systemImage: "sparkles.rectangle.stack",
                keywords: ["welcome guide", "onboarding", "sidebar", "profile", "karşılama", "karsilama", "rehber"],
                shortcutHint: nil,
                action: .showOnboardingWelcome
            )
        )

        items.append(
            CommandPaletteItem(
                id: "tools.voice_memo",
                title: tr("Record Voice Memo"),
                subtitle: tr("Record an on-device .m4a voice memo and queue it for conversion or transcription"),
                category: .tools,
                systemImage: "mic.fill",
                keywords: ["Record Voice Memo", "voice", "memo", "record", "audio", "microphone", "m4a", "transcribe", "sesli not", "ses kaydı", "mikrofon"],
                shortcutHint: nil,
                action: .recordVoiceMemo
            )
        )

        items.append(
            CommandPaletteItem(
                id: "tools.export_diagnostics",
                title: tr("Export Redacted Diagnostics"),
                subtitle: tr("Open Privacy & Diagnostics in Settings to export a redacted .zip bundle"),
                category: .tools,
                systemImage: "stethoscope",
                keywords: ["Export Redacted Diagnostics", "diagnostics", "logs", "export", "zip", "redact", "privacy", "support", "tanılama", "günlük", "dışa aktar"],
                shortcutHint: nil,
                action: .exportRedactedDiagnostics
            )
        )

        items.append(
            CommandPaletteItem(
                id: "tools.batch_metadata_exif",
                title: tr("Batch Metadata & EXIF Date Shift"),
                subtitle: tr("Shift capture timestamps and edit Author, Copyright, Title, or Keywords across multiple images"),
                category: .tools,
                systemImage: "calendar.badge.clock",
                keywords: [
                    "exif shift", "date shift", "metadata edit", "batch metadata", "copyright", "author", "keywords",
                    "tarih kaydır", "tarih kaydir", "telif", "metadata düzenle", "metadata duzenle", "toplu üst veri"
                ],
                shortcutHint: nil,
                action: .navigationTab(.metadata)
            )
        )

        items.append(
            CommandPaletteItem(
                id: "tools.screenshot_frame",
                title: tr("Shareable Screenshot Frame"),
                subtitle: tr("Frame a screenshot on a gradient backdrop with rounded corners and soft shadow"),
                category: .tools,
                systemImage: "sparkles.rectangle.stack",
                keywords: [
                    "screenshot frame", "frame screenshot", "shareable screenshot",
                    "mockup", "gradient", "shadow", "backdrop", "bezel",
                    "ekran görüntüsü çerçeve", "ekran goruntusu cerceve", "çerçevele", "cercevele", "ekran görüntüsü"
                ],
                shortcutHint: nil,
                action: .imageSection(.resize)
            )
        )

        // 3. Audio Workspace modes
        for mode in AudioWorkspaceMode.allCases {
            items.append(
                CommandPaletteItem(
                    id: "audioworkspace.\(mode.rawValue.lowercased().replacingOccurrences(of: " ", with: "_"))",
                    title: tr(mode.rawValue),
                    subtitle: tr(audioWorkspaceSubtitle(for: mode)),
                    category: .audioWorkspace,
                    systemImage: mode.systemImage,
                    keywords: [mode.rawValue] + audioWorkspaceKeywords(for: mode),
                    shortcutHint: nil,
                    action: .audioWorkspaceMode(mode)
                )
            )
        }

        // 3. Saved Presets
        for preset in presets {
            var keywords = [
                "preset",
                "ön ayar",
                preset.targetFormat.displayName,
                preset.targetFormat.fileExtension,
                preset.isBuiltIn ? "built-in" : "custom"
            ]
            if let source = preset.sourceConstraint {
                keywords.append(source.displayName)
                keywords.append(source.fileExtension)
            }
            if let category = preset.sourceCategoryConstraint {
                keywords.append(category.rawValue)
            }
            let fallbackSubtitle = String(
                localized: "Convert to \(preset.targetFormat.displayName)",
                bundle: bundle,
                locale: locale
            )
            items.append(
                CommandPaletteItem(
                    id: "preset.\(preset.id.uuidString)",
                    title: preset.name,
                    subtitle: preset.description ?? fallbackSubtitle,
                    category: .preset,
                    systemImage: presetIcon(for: preset.targetFormat.category),
                    keywords: keywords,
                    shortcutHint: nil,
                    action: .preset(preset)
                )
            )
        }

        // 3B. Multi-Step Automation Pipelines
        for pipeline in pipelines {
            let stepKeywords = pipeline.steps.map(\.kind.rawValue)
            items.append(
                CommandPaletteItem(
                    id: "pipeline.\(pipeline.id.uuidString)",
                    title: pipeline.name,
                    subtitle: pipeline.stepSummaryText.isEmpty ? pipeline.description : pipeline.stepSummaryText,
                    category: .preset,
                    systemImage: "point.3.connected.trianglepath.dotted",
                    keywords: [
                        "pipeline",
                        "workflow",
                        "chain",
                        "automation",
                        "zincir",
                        "iş akışı",
                        "is akisi",
                        "otomasyon",
                        pipeline.name
                    ] + stepKeywords,
                    shortcutHint: nil,
                    action: .pipeline(pipeline)
                )
            )
        }

        // 4. Key PDF Toolbox tools
        for tool in pdfTools {
            items.append(
                CommandPaletteItem(
                    id: "pdf.\(tool.operationID)",
                    title: tr(tool.title),
                    subtitle: tr(tool.subtitle),
                    category: .pdfTool,
                    systemImage: tool.systemImage,
                    keywords: [tool.title] + tool.keywords,
                    shortcutHint: nil,
                    action: .pdfTool(operationID: tool.operationID)
                )
            )
        }

        // 5. Image Toolbox sections
        for section in ImageToolboxSection.allCases {
            items.append(
                CommandPaletteItem(
                    id: "image.\(section.rawValue.lowercased().replacingOccurrences(of: " ", with: "_"))",
                    title: tr(section.rawValue),
                    subtitle: tr(section.summary),
                    category: .imageTool,
                    systemImage: section.iconName,
                    keywords: [section.rawValue] + imageSectionKeywords(for: section),
                    shortcutHint: nil,
                    action: .imageSection(section)
                )
            )
        }

        // 6. Video Toolbox hub & sections
        let vtMeta = navigationMetadata(for: .videoToolbox)
        items.append(
            CommandPaletteItem(
                id: "tab.video_toolbox",
                title: tr(AppNavigationTab.videoToolbox.rawValue),
                subtitle: tr(vtMeta.subtitle),
                category: .navigation,
                systemImage: AppNavigationTab.videoToolbox.iconName,
                keywords: [AppNavigationTab.videoToolbox.rawValue] + vtMeta.keywords,
                shortcutHint: nil,
                action: .navigationTab(.videoToolbox)
            )
        )

        for section in VideoToolboxSection.allCases {
            items.append(
                CommandPaletteItem(
                    id: "video.\(section.rawValue.lowercased().replacingOccurrences(of: " ", with: "_"))",
                    title: tr(section.rawValue),
                    subtitle: tr(section.summary),
                    category: .videoTool,
                    systemImage: section.iconName,
                    keywords: [section.rawValue] + videoSectionKeywords(for: section),
                    shortcutHint: nil,
                    action: .videoSection(section)
                )
            )
        }

        // 7. Utility sidebar workspaces (accessible via Command Palette even when hidden in sidebar)
        for utilityTab in [AppNavigationTab.utilities, .captureAndMedia, .changes] {
            let meta = navigationMetadata(for: utilityTab)
            let shortcut = meta.shortcutID.flatMap { KeyboardShortcutDescriptor.descriptor(forID: $0)?.shortcut }
            items.append(
                CommandPaletteItem(
                    id: "tab.\(utilityTab.rawValue.lowercased().replacingOccurrences(of: " ", with: "_"))",
                    title: tr(utilityTab.rawValue),
                    subtitle: tr(meta.subtitle),
                    category: .navigation,
                    systemImage: utilityTab.iconName,
                    keywords: [utilityTab.rawValue] + meta.keywords,
                    shortcutHint: shortcut,
                    action: .navigationTab(utilityTab)
                )
            )
        }

        return items
    }

    private static func navigationMetadata(
        for tab: AppNavigationTab
    ) -> (subtitle: String, shortcutID: String?, keywords: [String]) {
        switch tab {
        case .convert:
            return ("Drop and convert files between formats", "nav_convert", ["tab", "home", "queue", "batch", "dönüştür", "donustur", "kuyruk"])
        case .jobs:
            return ("Monitor active, waiting, and completed conversion jobs", "nav_jobs", ["tab", "jobs center", "queue", "progress", "işler", "isler", "iş merkezi", "görevler"])
        case .pdfToolbox:
            return ("Merge, split, compress, OCR, redact, and inspect PDFs", "nav_pdf", ["tab", "pdf", "document", "pdf araçları", "belge"])
        case .audioToolbox:
            return ("Convert, trim, normalize, and inspect audio files in Audio Workspace", "nav_audio_workspace", ["tab", "audio", "audio tools", "audio toolbox", "sound", "ses araçları"])
        case .audioWorkspace:
            return ("Local audio library, waveform editor, and audio tools", "nav_audio_workspace", ["tab", "audio workspace", "audio tools", "audio toolbox", "music", "waveform", "ses çalışma alanı", "ses", "müzik"])
        case .imageToolbox:
            return ("Convert, resize, crop, optimize, remove background, and watermark", "nav_image", ["tab", "image", "photo", "jxl", "webp", "görsel", "görsel araçları", "resim", "fotoğraf"])
        case .videoToolbox:
            return ("Compress, merge clips, create GIF/WebP, edit audio tracks, capture frames, and subtitles", nil, ["tab", "video", "video toolbox", "video araçları", "gif", "webp", "merge", "concat", "subtitle", "srt", "vtt", "burn-in", "frame", "altyazı", "birleştir", "kare", "ses ayır", "sıkıştır"])
        case .metadata:
            return ("Inspect, edit, and strip file metadata tags", "nav_metadata", ["tab", "exif", "exif shift", "date shift", "metadata edit", "copyright", "iptc", "xmp", "privacy", "üst veri", "ust veri", "tarih kaydır", "telif", "metadata düzenle", "etiket", "gizlilik"])
        case .presets:
            return ("Manage saved conversion presets and watch folders", "nav_presets", ["tab", "presets", "watch folders", "ön ayarlar", "on ayarlar", "izlenen klasörler"])
        case .history:
            return ("Browse past conversions and Watch Folder activity", "nav_history", ["tab", "history", "log", "geçmiş", "gecmis", "kayıtlar"])
        case .settings:
            return ("Configure output defaults, appearance, and keyboard shortcuts", "nav_settings", ["tab", "preferences", "shortcuts", "ayarlar", "tercihler", "kısayollar"])
        case .reduceFileSize:
            return ("Shrink audio, images, PDFs, videos, or package into a Shareable ZIP", nil, ["tab", "reduce", "compress", "zip", "boyut", "küçült", "sıkıştır", "sikistir"])
        case .utilities:
            return ("Clean up folders, find duplicates, inspect archives, format text, and generate QR codes", nil, ["tab", "tools", "utilities", "cleanup", "duplicates", "qr", "araçlar", "araclar", "yardımcı araçlar"])
        case .captureAndMedia:
            return ("Open Media Viewer, capture screen, OCR text, or record a voice memo", nil, ["tab", "capture", "media", "ocr", "voice", "yakala", "medya", "ekran"])
        case .changes:
            return ("Inspect reversible Undo/Redo editing history across modules", "editing_history", ["tab", "changes", "undo", "redo", "history", "değişiklikler", "degisiklikler", "geçmiş", "gecmis", "geri al"])
        }
    }

    private static func audioWorkspaceSubtitle(for mode: AudioWorkspaceMode) -> String {
        switch mode {
        case .library:
            return "Audio Workspace — Browse, search, and play your local audio library"
        case .waveformEditor:
            return "Audio Workspace — Multi-track waveform editor, trim, split, and effects"
        case .audioTools:
            return "Audio Workspace — Format conversion, loudness, and audio diagnostics"
        }
    }

    private static func audioWorkspaceKeywords(for mode: AudioWorkspaceMode) -> [String] {
        switch mode {
        case .library:
            return ["audio workspace", "library", "tracks", "playlists", "music", "kitaplık", "kitaplik", "parçalar", "çalma listesi", "müzik"]
        case .waveformEditor:
            return ["audio workspace", "waveform", "editor", "timeline", "trim", "cut", "mix", "dalga formu", "düzenleyici", "kırp", "kirp", "kes"]
        case .audioTools:
            return ["audio workspace", "audio tools", "audio toolbox", "toolbox", "convert", "trim", "normalize", "spotify", "ses araçları", "ses", "kırp", "kirp", "normalleştir"]
        }
    }

    private static func imageSectionKeywords(for section: ImageToolboxSection) -> [String] {
        switch section {
        case .convert:
            return ["image", "convert", "codec", "jxl", "webp", "avif", "heic", "png", "jpg", "dönüştür", "donustur", "biçim"]
        case .adjustments:
            return ["image", "color", "light", "exposure", "levels", "curves", "renk", "ışık", "ayarlar", "pozlama"]
        case .effects:
            return ["image", "effects", "filters", "blur", "sharpen", "grain", "efekt", "filtre", "bulanıklık", "keskinlik"]
        case .rawDevelop:
            return ["image", "raw", "camera", "dng", "cr2", "nef", "raw geliştir", "kamera"]
        case .crop:
            return ["image", "crop", "geometry", "rotate", "straighten", "flip", "kırp", "kirp", "döndür", "dondur", "çevir"]
        case .resize:
            return ["image", "resize", "dimensions", "scale", "width", "height", "screenshot frame", "mockup", "gradient", "yeniden boyutlandır", "boyut", "ölçek", "olcek", "ekran görüntüsü çerçeve"]
        case .upscale:
            return ["image", "upscale", "super resolution", "coreml", "neural", "enlarge", "2x", "4x", "büyüt", "buyut", "çözünürlük artır", "süper çözünürlük", "super cozunurluk"]
        case .targetSize:
            return ["image", "optimize file size", "target size", "budget", "kb", "mb", "compress", "hedef boyut", "dosya boyutu", "sıkıştır", "sikistir"]
        case .compression:
            return ["image", "compression", "quality", "lossless", "butteraugli", "sıkıştırma", "sikistirma", "sıkıştır", "sikistir", "kalite"]
        case .metadata:
            return ["image", "metadata", "exif", "gps", "privacy", "strip", "üst veri", "ust veri", "gizlilik", "konum"]
        case .watermark:
            return ["image", "watermark", "text", "logo", "overlay", "filigran", "damga", "yazı", "logo"]
        case .compare:
            return ["image", "compare", "before", "after", "diff", "karşılaştır", "karsilastir", "önce sonra"]
        case .colorManagement:
            return ["image", "icc", "srgb", "display p3", "color profile", "renk profili", "renk yönetimi"]
        case .backgroundRemoval:
            return ["image", "remove background", "background removal", "transparent", "cutout", "subject", "vision", "arka plan kaldır", "arka plan", "dekupe", "şeffaf", "seffaf", "saydam", "sil"]
        }
    }

    private static func videoSectionKeywords(for section: VideoToolboxSection) -> [String] {
        switch section {
        case .compress:
            return ["video", "compress", "hevc", "h264", "av1", "videotoolbox", "target size", "mb", "sıkıştır", "sikistir", "boyut", "küçült"]
        case .trim:
            return ["video", "trim", "cut", "clip", "start", "end", "stream copy", "frame accurate", "video kırp", "kirp", "kes"]
        case .merge:
            return ["video", "merge", "concat", "concatenate", "join", "clips", "lossless", "birleştir", "birlestir", "ekle", "klip"]
        case .gifWebP:
            return ["video", "gif", "webp", "animated", "loop", "palette", "dither", "hareketli", "animasyon"]
        case .audioTrack:
            return ["video", "audio", "extract", "mute", "replace", "mux", "sound", "ses ayır", "sesi kapat", "sessiz", "ses ekle", "ses değiştir"]
        case .frameCapture:
            return ["video", "frame", "capture", "snapshot", "still", "contact sheet", "burst", "timecode", "kare", "kare yakala", "ekran görüntüsü"]
        case .subtitles:
            return ["video", "subtitle", "subtitles", "captions", "srt", "vtt", "webvtt", "burn-in", "mux", "speech", "transcribe", "altyazı", "altyazi", "deşifre", "yazıya dök"]
        case .jumpCut:
            return ["video", "jump cut", "jump-cut", "silence", "remove silence", "trim silence", "sessizlik", "sessizlik sil", "sessizliği kes", "sessizligi kes", "kes"]
        case .autoReframe:
            return ["video", "reframe", "auto reframe", "auto-reframe", "9:16", "4:5", "1:1", "vertical", "reels", "shorts", "tiktok", "vision", "face track", "kadraj", "otomatik kadraj", "dikey"]
        case .split:
            return ["video", "split", "split video", "video chunks", "segment", "25 mb", "duration", "video böl", "video bol", "parçala", "parcala", "kes"]
        case .speed:
            return ["video", "speed", "speed control", "timelapse", "slow motion", "fast forward", "0.25x", "2x", "4x", "hız kontrolü", "hızlandır", "hizlandir", "yavaşlat", "yavaslat"]
        }
    }

    private static func presetIcon(for category: FormatCategory) -> String {
        switch category {
        case .image: return "photo"
        case .video: return "video"
        case .audio: return "music.note"
        case .document: return "doc.text"
        case .subtitle: return "captions.bubble"
        case .archive: return "archivebox"
        }
    }
}

// MARK: - Search & Ranking Engine

enum CommandPaletteSearchEngine {

    static func search(query: String, in items: [CommandPaletteItem]) -> [CommandPaletteItem] {
        let normalizedQuery = normalize(query)
        guard !normalizedQuery.isEmpty else {
            return items
        }

        let tokens = normalizedQuery
            .split(whereSeparator: \.isWhitespace)
            .map(String.init)

        var scored: [(item: CommandPaletteItem, score: Int)] = []
        scored.reserveCapacity(items.count)

        for item in items {
            if let score = scoreItem(item, fullQuery: normalizedQuery, tokens: tokens) {
                scored.append((item, score))
            }
        }

        scored.sort { lhs, rhs in
            if lhs.score != rhs.score {
                return lhs.score > rhs.score
            }
            if lhs.item.category.priority != rhs.item.category.priority {
                return lhs.item.category.priority > rhs.item.category.priority
            }
            if lhs.item.title.count != rhs.item.title.count {
                return lhs.item.title.count < rhs.item.title.count
            }
            return lhs.item.title.localizedCaseInsensitiveCompare(rhs.item.title) == .orderedAscending
        }

        return scored.map(\.item)
    }

    static func normalize(_ raw: String) -> String {
        raw
            .replacingOccurrences(of: "→", with: " to ")
            .replacingOccurrences(of: "->", with: " to ")
            .replacingOccurrences(of: "İ", with: "i")
            .replacingOccurrences(of: "ı", with: "i")
            .folding(options: [.diacriticInsensitive, .caseInsensitive], locale: .current)
            .split(whereSeparator: \.isWhitespace)
            .joined(separator: " ")
    }

    private static func scoreItem(
        _ item: CommandPaletteItem,
        fullQuery: String,
        tokens: [String]
    ) -> Int? {
        let normTitle = normalize(item.title)
        let normCategory = normalize(item.category.rawValue)
        let normLocalizedCategory = normalize(item.category.localizedTitle())
        let normSubtitle = normalize(item.subtitle)
        var normKeywords = item.keywords.map { normalize($0) }
        if normLocalizedCategory != normCategory {
            normKeywords.append(normLocalizedCategory)
        }

        // First score against the full query string on the primary title.
        var totalScore = 0
        var matchedAllTokens = true

        if tokens.count <= 1 {
            guard let singleScore = scoreToken(
                fullQuery,
                normTitle: normTitle,
                normCategory: normCategory,
                normSubtitle: normSubtitle,
                normKeywords: normKeywords
            ) else {
                return nil
            }
            totalScore = singleScore
        } else {
            // Multi-token query: every token must match at least one field, or full query fuzzy-matches title.
            var tokenScoreSum = 0
            for token in tokens {
                if let s = scoreToken(
                    token,
                    normTitle: normTitle,
                    normCategory: normCategory,
                    normSubtitle: normSubtitle,
                    normKeywords: normKeywords
                ) {
                    tokenScoreSum += s
                } else {
                    matchedAllTokens = false
                    break
                }
            }

            if matchedAllTokens {
                totalScore = tokenScoreSum + 150
                if normTitle == fullQuery {
                    totalScore += 600
                } else if normTitle.hasPrefix(fullQuery) {
                    totalScore += 450
                } else if normTitle.contains(fullQuery) {
                    totalScore += 300
                }
                if tokensMatchInOrder(tokens, in: normTitle) {
                    totalScore += 200
                }
            } else if let fullFuzzy = fuzzySubsequenceScore(query: fullQuery, target: normTitle) {
                totalScore = fullFuzzy
            } else {
                return nil
            }
        }

        return totalScore
    }

    private static func scoreToken(
        _ token: String,
        normTitle: String,
        normCategory: String,
        normSubtitle: String,
        normKeywords: [String]
    ) -> Int? {
        var best = 0

        if normTitle == token {
            best = max(best, 1000)
        } else if normTitle.hasPrefix(token) {
            best = max(best, 720)
        } else if hasWordBoundaryPrefix(token, in: normTitle) {
            best = max(best, 540)
        } else if normTitle.contains(token) {
            best = max(best, 380)
        }

        for kw in normKeywords {
            if kw == token {
                best = max(best, 260)
            } else if kw.hasPrefix(token) {
                best = max(best, 200)
            } else if kw.contains(token) {
                best = max(best, 130)
            }
        }

        if normCategory == token {
            best = max(best, 190)
        } else if normCategory.contains(token) {
            best = max(best, 110)
        }

        if normSubtitle.contains(token) {
            best = max(best, 75)
        }

        if best == 0 {
            if let fuzzy = fuzzySubsequenceScore(query: token, target: normTitle) {
                best = fuzzy
            } else {
                for kw in normKeywords {
                    if let kwFuzzy = fuzzySubsequenceScore(query: token, target: kw) {
                        best = max(best, max(20, kwFuzzy / 2))
                    }
                }
            }
        }

        return best > 0 ? best : nil
    }

    private static func hasWordBoundaryPrefix(_ query: String, in target: String) -> Bool {
        let words = target.split { !$0.isLetter && !$0.isNumber }
        return words.contains { $0.hasPrefix(query) }
    }

    private static func tokensMatchInOrder(_ tokens: [String], in normTitle: String) -> Bool {
        guard tokens.count >= 2 else { return false }
        var searchStart = normTitle.startIndex
        for token in tokens {
            guard !token.isEmpty else { continue }
            var foundBoundaryMatch = false
            var cursor = searchStart
            while cursor < normTitle.endIndex,
                  let range = normTitle.range(of: token, range: cursor..<normTitle.endIndex) {
                let isWordStart: Bool
                if range.lowerBound == normTitle.startIndex {
                    isWordStart = true
                } else {
                    let prev = normTitle[normTitle.index(before: range.lowerBound)]
                    isWordStart = !prev.isLetter && !prev.isNumber
                }
                if isWordStart {
                    searchStart = range.upperBound
                    foundBoundaryMatch = true
                    break
                }
                cursor = normTitle.index(after: range.lowerBound)
            }
            if !foundBoundaryMatch {
                return false
            }
        }
        return true
    }

    private static func fuzzySubsequenceScore(query: String, target: String) -> Int? {
        let qChars = Array(query.filter { !$0.isWhitespace })
        let tChars = Array(target)
        guard !qChars.isEmpty, qChars.count <= tChars.count else { return nil }
        if qChars.count == 1 && !tChars.contains(qChars[0]) {
            return nil
        }

        var qIdx = 0
        var lastMatchIdx: Int? = nil
        var consecutiveStreak = 0
        var wordStartHits = 0
        var totalGap = 0
        var score = 0

        for tIdx in tChars.indices {
            guard qIdx < qChars.count else { break }
            if tChars[tIdx] == qChars[qIdx] {
                score += 18
                let isWordStart = (tIdx == 0) || !tChars[tIdx - 1].isLetter && !tChars[tIdx - 1].isNumber
                if isWordStart {
                    wordStartHits += 1
                    score += 22
                }
                if let prev = lastMatchIdx {
                    let gap = tIdx - prev - 1
                    totalGap += gap
                    if gap == 0 {
                        consecutiveStreak += 1
                        score += 16 * consecutiveStreak
                    } else {
                        consecutiveStreak = 0
                        score -= min(gap * 2, 12)
                    }
                }
                lastMatchIdx = tIdx
                qIdx += 1
            }
        }

        guard qIdx == qChars.count else { return nil }

        // Prevent overly loose matches across long strings when query has >= 3 chars.
        if qChars.count >= 3 && totalGap > qChars.count * 4 && wordStartHits == 0 {
            return nil
        }

        return max(score, 10)
    }
}

// MARK: - Keyboard Selection Navigation Helper

enum CommandPaletteNavigation {
    static func movedSelectionID(
        currentID: String?,
        in items: [CommandPaletteItem],
        delta: Int
    ) -> String? {
        guard !items.isEmpty else { return nil }
        guard let currentID,
              let currentIndex = items.firstIndex(where: { $0.id == currentID }) else {
            return delta >= 0 ? items.first?.id : items.last?.id
        }
        let nextIndex = min(max(currentIndex + delta, 0), items.count - 1)
        return items[nextIndex].id
    }

    @MainActor
    static func shouldYieldToIME(firstResponder: NSResponder?) -> Bool {
        guard let inputClient = firstResponder as? any NSTextInputClient else {
            return false
        }
        return inputClient.hasMarkedText()
    }
}

// MARK: - Action Router

@MainActor
enum CommandPaletteRouter {
    static func execute(
        _ item: CommandPaletteItem,
        appState: AppState,
        presetManager: PresetManager = .shared
    ) {
        switch item.action {
        case .navigationTab(let tab):
            if tab == .audioToolbox {
                appState.openAudioTools()
            } else {
                appState.selectedTab = tab
            }

        case .openMediaViewer:
            appState.openMediaViewerEmpty()

        case .captureScreen(let delay):
            Task { @MainActor in
                do {
                    _ = try await ScreenCaptureService.shared.captureToMediaViewer(delay: delay, appState: appState)
                } catch {
                    appState.showError(
                        title: String(localized: "Screen Capture Failed"),
                        message: error.localizedDescription
                    )
                }
            }

        case .openQuickQRGenerator:
            appState.openUtilityTool(.qrCode)

        case .openKeyboardShortcuts:
            appState.openUtilityTool(.shortcuts)

        case .batchRenameFiles:
            appState.selectedTab = .convert
            if !appState.droppedFiles.isEmpty {
                BatchRenamerSheetController.shared.open()
            } else {
                appState.dropFeedbackText = String(localized: "Queue files in Convert first to use Batch Rename.")
            }

        case .findDuplicateFiles:
            appState.openUtilityTool(.duplicates, directoryURL: nil)

        case .openFolderSpaceAnalyzer:
            appState.openUtilityTool(.folderCleanup, directoryURL: nil)

        case .openReduceFileSize:
            appState.openReduceFileSize(initialURLs: appState.droppedFiles.map(\.url))

        case .openAudioSizeReducer:
            appState.audioToolboxStore.selectedSection = .convert
            appState.openAudioTools()

        case .openSpotifyCompatibility:
            appState.audioToolboxStore.selectedSection = .spotifyCompatibility
            appState.openAudioTools()

        case .openArchiveInspector:
            appState.openUtilityTool(.archiveAndText, archiveMode: .archive)

        case .openTextAndURLUtility:
            appState.openUtilityTool(.archiveAndText, archiveMode: .textTools)

        case .captureScreenTextOCR:
            ScreenTextOCRService.shared.triggerCaptureFromUI(appState: appState)

        case .clipboardOptimizeImage(let downscaleRetina):
            ClipboardImageOptimizerService.triggerOptimize(downscaleRetina: downscaleRetina, appState: appState)

        case .clipboardRemoveBackground:
            ClipboardQuickActionService.triggerRemoveBackground(appState: appState)

        case .clipboardConvertImage(let format):
            ClipboardQuickActionService.triggerConvert(to: format, appState: appState)

        case .clipboardExtractTextOCR:
            ClipboardQuickActionService.triggerOCR(appState: appState)

        case .toggleDropShelf:
            let next = !AppSettings.shared.dropShelfEnabled
            AppSettings.shared.dropShelfEnabled = next
            DropShelfPanelController.shared.syncVisibility(enabled: next, appState: appState)

        case .showOnboardingWelcome:
            OnboardingController.shared.present()

        case .recordVoiceMemo:
            QuickVoiceRecorderService.shared.toggleRecording(into: appState)

        case .exportRedactedDiagnostics:
            appState.selectedTab = .settings
            SettingsNavigationCoordinator.shared.openAdvancedDiagnostics()

        case .pdfTool(let operationID):
            appState.pdfToolboxStore.selectedOperation = operationID
            appState.selectedTab = .pdfToolbox

        case .imageSection(let section):
            appState.imageToolboxStore.selectedSection = section
            appState.selectedTab = .imageToolbox

        case .videoSection(let section):
            appState.openVideoToolbox(section: section)

        case .audioWorkspaceMode(let mode):
            appState.audioWorkspace.activeMode = mode
            appState.selectedTab = .audioWorkspace

        case .preset(let preset):
            presetManager.selectedPresetId = preset.id
            if !appState.droppedFiles.isEmpty {
                let validation = presetManager.apply(preset: preset, to: appState)
                if validation.hasCompatibleFiles {
                    appState.selectedTab = .convert
                    let count = validation.compatibleURLs.count
                    appState.dropFeedbackText = count == 1
                        ? String(localized: "Applied preset \"\(preset.name)\" to 1 file")
                        : String(localized: "Applied preset \"\(preset.name)\" to \(count) files")
                } else {
                    appState.selectedTab = .presets
                }
            } else {
                appState.selectedTab = .presets
            }

        case .pipeline(let pipeline):
            PipelineManager.shared.selectedPipelineID = pipeline.id
            presetManager.requestedSection = .pipelines
            appState.selectedTab = .presets
        }
    }
}

// MARK: - Command Palette View

struct CommandPaletteView: View {
    @Environment(\.locale) private var locale
    @EnvironmentObject private var appState: AppState
    @ObservedObject var controller: CommandPaletteController
    @ObservedObject private var presetManager = PresetManager.shared
    @ObservedObject private var pipelineManager = PipelineManager.shared
    private let initialQuery: String

    @State private var query: String
    @State private var selectedItemID: String? = nil
    @FocusState private var isSearchFocused: Bool

    init(controller: CommandPaletteController, initialQuery: String = "") {
        self.controller = controller
        self.initialQuery = initialQuery
        self._query = State(initialValue: initialQuery)
    }

    private var allItems: [CommandPaletteItem] {
        CommandPaletteCatalog.buildItems(
            presets: presetManager.presets,
            pipelines: pipelineManager.pipelines,
            locale: locale
        )
    }

    private var results: [CommandPaletteItem] {
        CommandPaletteSearchEngine.search(query: query, in: allItems)
    }

    var body: some View {
        ZStack(alignment: .top) {
            Color.black.opacity(0.24)
                .ignoresSafeArea()
                .contentShape(Rectangle())
                .onTapGesture {
                    controller.dismiss()
                }
                .accessibilityHidden(true)

            palettePanel
                .padding(.top, 36)
                .padding(.horizontal, AppTheme.Spacing.xl)
        }
        .background(
            CommandPaletteKeyMonitor(
                onMoveUp: { moveSelection(delta: -1) },
                onMoveDown: { moveSelection(delta: 1) },
                onConfirm: { confirmSelection() },
                onDismiss: { controller.dismiss() }
            )
        )
        .onExitCommand {
            controller.dismiss()
        }
        .onAppear {
            query = initialQuery
            selectedItemID = results.first?.id
            Task { @MainActor in
                isSearchFocused = true
            }
        }
        .onChange(of: query) { _, _ in
            selectedItemID = results.first?.id
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("commandPalette.container")
    }

    private var palettePanel: some View {
        VStack(spacing: 0) {
            searchHeader
            AppDivider()
            resultsBody
            AppDivider()
            footerBar
        }
        .frame(maxWidth: 580)
        .frame(maxHeight: 410)
        .background(.regularMaterial)
        .clipShape(RoundedRectangle(cornerRadius: AppTheme.Radius.xl))
        .overlay(
            RoundedRectangle(cornerRadius: AppTheme.Radius.xl)
                .strokeBorder(Color.primary.opacity(0.14), lineWidth: 1)
        )
        .compositingGroup()
        .shadow(color: .black.opacity(0.28), radius: 28, y: 12)
    }

    private var searchHeader: some View {
        HStack(spacing: AppTheme.Spacing.sm) {
            HStack(spacing: AppTheme.Spacing.sm + 2) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(isSearchFocused ? AppTheme.Colors.accent : Color.secondary)

                TextField("Jump to tab, PDF/Image tool, Audio mode, or preset...", text: $query)
                    .textFieldStyle(.plain)
                    .font(.title3)
                    .focused($isSearchFocused)
                    .onSubmit {
                        confirmSelection()
                    }
                    .accessibilityLabel("Command Palette Search")
                    .accessibilityIdentifier("commandPalette.searchField")

                if !query.isEmpty {
                    Button {
                        query = ""
                        selectedItemID = results.first?.id
                        isSearchFocused = true
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Clear Search")
                    .accessibilityIdentifier("commandPalette.clearButton")
                }
            }
            .padding(.horizontal, AppTheme.Spacing.sm + 2)
            .padding(.vertical, AppTheme.Spacing.xs + 3)
            .background(
                Color.primary.opacity(0.04),
                in: RoundedRectangle(cornerRadius: AppTheme.Radius.md)
            )
            .overlay(
                RoundedRectangle(cornerRadius: AppTheme.Radius.md)
                    .strokeBorder(
                        isSearchFocused ? AppTheme.Colors.accent.opacity(0.75) : Color.primary.opacity(0.10),
                        lineWidth: isSearchFocused ? 1.5 : 1
                    )
            )
            .animation(.easeOut(duration: 0.12), value: isSearchFocused)

            Button {
                controller.dismiss()
            } label: {
                CommandPaletteKeycapBadge(text: "Esc", isInverted: false)
            }
            .buttonStyle(.plain)
            .help("Dismiss Command Palette (Esc)")
            .accessibilityLabel("Dismiss Command Palette")
            .accessibilityIdentifier("commandPalette.dismissButton")
        }
        .padding(.horizontal, AppTheme.Spacing.md + 2)
        .padding(.vertical, AppTheme.Spacing.md)
    }

    @ViewBuilder
    private var resultsBody: some View {
        let matched = results
        if matched.isEmpty {
            VStack(spacing: AppTheme.Spacing.sm) {
                Image(systemName: "magnifyingglass")
                    .font(.title2)
                    .foregroundStyle(.secondary)
                Text("No matching commands")
                    .font(AppTheme.Typography.cardTitle)
                Text("Try searching for Convert, Merge PDFs, Resize, Waveform Editor, or a preset name.")
                    .font(AppTheme.Typography.caption)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
            .frame(maxWidth: .infinity, minHeight: 160, maxHeight: .infinity)
            .padding(AppTheme.Spacing.xl)
            .accessibilityIdentifier("commandPalette.emptyState")
        } else {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 2) {
                        ForEach(matched) { item in
                            Button {
                                execute(item)
                            } label: {
                                CommandPaletteRow(
                                    item: item,
                                    isSelected: item.id == effectiveSelectedID(in: matched)
                                )
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .id(item.id)
                            .accessibilityIdentifier("commandPalette.row.\(item.id)")
                        }
                    }
                    .padding(AppTheme.Spacing.sm)
                    .padding(.bottom, AppTheme.Spacing.xs)
                }
                .frame(maxHeight: 300)
                .accessibilityIdentifier("commandPalette.resultsList")
                .onChange(of: selectedItemID) { _, newID in
                    if let newID {
                        withAnimation(.easeOut(duration: 0.12)) {
                            proxy.scrollTo(newID, anchor: .center)
                        }
                    }
                }
            }
        }
    }

    private var footerBar: some View {
        HStack(spacing: AppTheme.Spacing.md) {
            HStack(spacing: AppTheme.Spacing.xs) {
                CommandPaletteKeycapBadge(text: "↑↓", isInverted: false)
                Text("Navigate")
            }
            HStack(spacing: AppTheme.Spacing.xs) {
                CommandPaletteKeycapBadge(text: "↩", isInverted: false)
                Text("Open")
            }
            HStack(spacing: AppTheme.Spacing.xs) {
                CommandPaletteKeycapBadge(text: "Esc", isInverted: false)
                Text("Dismiss")
            }
            Spacer(minLength: 0)
            let count = results.count
            Text(count == 1 ? LocalizedStringKey("1 result") : LocalizedStringKey("\(count) results"))
                .font(AppTheme.Typography.monoCaption)
        }
        .font(AppTheme.Typography.caption)
        .foregroundStyle(.secondary)
        .padding(.horizontal, AppTheme.Spacing.lg)
        .padding(.vertical, AppTheme.Spacing.sm)
        .background(Color.primary.opacity(0.03))
    }

    private func effectiveSelectedID(in items: [CommandPaletteItem]) -> String? {
        if let selectedItemID, items.contains(where: { $0.id == selectedItemID }) {
            return selectedItemID
        }
        return items.first?.id
    }

    private func moveSelection(delta: Int) {
        let currentResults = results
        let current = effectiveSelectedID(in: currentResults)
        selectedItemID = CommandPaletteNavigation.movedSelectionID(
            currentID: current,
            in: currentResults,
            delta: delta
        )
    }

    private func confirmSelection() {
        let currentResults = results
        guard let targetID = effectiveSelectedID(in: currentResults),
              let item = currentResults.first(where: { $0.id == targetID }) else {
            return
        }
        execute(item)
    }

    private func execute(_ item: CommandPaletteItem) {
        controller.dismiss()
        CommandPaletteRouter.execute(item, appState: appState, presetManager: presetManager)
    }
}

// MARK: - Command Palette Keycap & Row

private struct CommandPaletteKeycapBadge: View {
    let text: String
    let isInverted: Bool

    var body: some View {
        Text(verbatim: text)
            .font(.system(size: 11, weight: .medium, design: .monospaced))
            .padding(.horizontal, 6)
            .padding(.vertical, 2.5)
            .background(
                isInverted ? Color.white.opacity(0.22) : AppTheme.Colors.cardBackground.opacity(0.85),
                in: RoundedRectangle(cornerRadius: AppTheme.Radius.xs)
            )
            .overlay(
                RoundedRectangle(cornerRadius: AppTheme.Radius.xs)
                    .strokeBorder(
                        isInverted ? Color.white.opacity(0.32) : Color.primary.opacity(0.14),
                        lineWidth: 0.75
                    )
            )
            .foregroundStyle(isInverted ? Color.white : Color.secondary)
    }
}

private struct CommandPaletteRow: View {
    @Environment(\.locale) private var locale
    let item: CommandPaletteItem
    let isSelected: Bool
    @State private var isHovered = false

    var body: some View {
        HStack(spacing: AppTheme.Spacing.md) {
            Image(systemName: item.systemImage)
                .font(.system(size: 14, weight: .medium))
                .frame(width: 26, height: 26)
                .foregroundStyle(isSelected ? Color.white : item.category.badgeTint)
                .background(
                    (isSelected ? Color.white.opacity(0.18) : item.category.badgeTint.opacity(0.13)),
                    in: RoundedRectangle(cornerRadius: AppTheme.Radius.sm)
                )

            VStack(alignment: .leading, spacing: 2) {
                Text(item.title)
                    .font(AppTheme.Typography.subheadline.weight(.medium))
                    .foregroundStyle(isSelected ? Color.white : Color.primary)
                    .lineLimit(1)

                Text(item.subtitle)
                    .font(AppTheme.Typography.caption)
                    .foregroundStyle(isSelected ? Color.white.opacity(0.85) : Color.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }

            Spacer(minLength: AppTheme.Spacing.sm)

            Text(LocalizedStringKey(item.category.rawValue))
                .font(AppTheme.Typography.badge)
                .lineLimit(1)
                .padding(.horizontal, 7)
                .padding(.vertical, 2)
                .background(
                    isSelected ? Color.white.opacity(0.18) : item.category.badgeTint.opacity(0.14),
                    in: Capsule()
                )
                .foregroundStyle(isSelected ? Color.white : item.category.badgeTint)

            if let shortcutHint = item.shortcutHint {
                CommandPaletteKeycapBadge(text: shortcutHint, isInverted: isSelected)
            }
        }
        .padding(.horizontal, AppTheme.Spacing.md)
        .padding(.vertical, AppTheme.Spacing.sm)
        .background(
            isSelected
                ? AppTheme.Colors.accent
                : (isHovered ? Color.primary.opacity(0.06) : Color.clear),
            in: RoundedRectangle(cornerRadius: AppTheme.Radius.md)
        )
        .onHover { isHovered = $0 }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(item.title), \(item.category.localizedTitle(locale: locale))")
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : [.isButton])
    }
}

// MARK: - Local Key Monitor for Up/Down/Return/Escape

private struct CommandPaletteKeyMonitor: NSViewRepresentable {
    let onMoveUp: () -> Void
    let onMoveDown: () -> Void
    let onConfirm: () -> Void
    let onDismiss: () -> Void

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        context.coordinator.hostView = view
        context.coordinator.install()
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        context.coordinator.hostView = nsView
        context.coordinator.onMoveUp = onMoveUp
        context.coordinator.onMoveDown = onMoveDown
        context.coordinator.onConfirm = onConfirm
        context.coordinator.onDismiss = onDismiss
    }

    static func dismantleNSView(_ nsView: NSView, coordinator: Coordinator) {
        coordinator.uninstall()
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(
            onMoveUp: onMoveUp,
            onMoveDown: onMoveDown,
            onConfirm: onConfirm,
            onDismiss: onDismiss
        )
    }

    @MainActor
    final class Coordinator {
        var onMoveUp: () -> Void
        var onMoveDown: () -> Void
        var onConfirm: () -> Void
        var onDismiss: () -> Void
        weak var hostView: NSView?
        private var monitor: Any?

        init(
            onMoveUp: @escaping () -> Void,
            onMoveDown: @escaping () -> Void,
            onConfirm: @escaping () -> Void,
            onDismiss: @escaping () -> Void
        ) {
            self.onMoveUp = onMoveUp
            self.onMoveDown = onMoveDown
            self.onConfirm = onConfirm
            self.onDismiss = onDismiss
        }

        func install() {
            guard monitor == nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard let self else { return event }
                let hostWindow = self.hostView?.window
                guard let hostWindow, event.window === hostWindow, hostWindow.isKeyWindow else {
                    return event
                }

                if CommandPaletteNavigation.shouldYieldToIME(firstResponder: hostWindow.firstResponder) {
                    return event
                }

                let meaningfulModifiers = event.modifierFlags.intersection([.command, .option, .control, .shift])

                switch event.keyCode {
                case 126 where meaningfulModifiers.isEmpty: // Up Arrow
                    self.onMoveUp()
                    return nil
                case 125 where meaningfulModifiers.isEmpty: // Down Arrow
                    self.onMoveDown()
                    return nil
                case 36 where meaningfulModifiers.subtracting([.shift]).isEmpty,
                     76 where meaningfulModifiers.subtracting([.shift]).isEmpty: // Return / Keypad Enter
                    self.onConfirm()
                    return nil
                case 53 where meaningfulModifiers.isEmpty: // Escape
                    self.onDismiss()
                    return nil
                default:
                    return event
                }
            }
        }

        func uninstall() {
            if let monitor {
                NSEvent.removeMonitor(monitor)
            }
            monitor = nil
        }
    }
}
