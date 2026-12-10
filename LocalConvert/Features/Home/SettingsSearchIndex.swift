import Foundation

enum SettingsSectionID: String, CaseIterable, Hashable, Sendable {
    // General
    case general
    case sidebar
    case updates
    case about

    // Output
    case outputFiles
    case filenameTemplate
    case conversionDefaults
    case officeConversion

    // Automation
    case notifications
    case jobsHistory
    case appleShortcuts

    // Shortcuts
    case globalHotkeys
    case keyboardShortcuts

    // Advanced
    case performance
    case undoEditingHistory
    case terminalCLI
    case privacyDiagnostics
    case resetDefaults
}

struct SettingsTabMountState: Equatable, Sendable {
    var selectedTab: SettingsTabSelection
    private(set) var mountedTabs: Set<SettingsTabSelection>

    init(initialTab: SettingsTabSelection = .general) {
        self.selectedTab = initialTab
        self.mountedTabs = [initialTab]
    }

    mutating func select(_ tab: SettingsTabSelection) {
        selectedTab = tab
        mountedTabs.insert(tab)
    }

    func isMounted(_ tab: SettingsTabSelection) -> Bool {
        mountedTabs.contains(tab)
    }
}

struct SettingsSearchEntry: Identifiable, Hashable, Sendable {
    let id: String
    let tab: SettingsTabSelection
    let sectionID: SettingsSectionID
    let titleKey: String
    let subtitleKey: String
    let systemImage: String
    let keywords: [String]

    func localizedTitle(locale: Locale = .current) -> String {
        AppLocalization.string(titleKey, locale: locale)
    }

    func localizedSubtitle(locale: Locale = .current) -> String {
        AppLocalization.string(subtitleKey, locale: locale)
    }
}

enum SettingsSearchIndex {
    static let entries: [SettingsSearchEntry] = [
        // MARK: - General
        SettingsSearchEntry(
            id: "general.section",
            tab: .general,
            sectionID: .general,
            titleKey: "General",
            subtitleKey: "Appearance Theme",
            systemImage: "gearshape",
            keywords: [
                "general", "genel", "appearance", "appearance & behavior", "behavior",
                "görünüm ve davranış", "davranış", "tema", "theme", "dark", "light",
                "dock", "menu bar", "visibility", "drop shelf", "bırakma rafı",
                "audio", "ses", "window", "pencere"
            ]
        ),
        SettingsSearchEntry(
            id: "general.appearance",
            tab: .general,
            sectionID: .general,
            titleKey: "Appearance Theme",
            subtitleKey: "General",
            systemImage: "paintbrush",
            keywords: [
                "appearance", "appearance & behavior", "behavior", "görünüm ve davranış",
                "davranış", "theme", "tema", "görünüm", "dark mode", "light mode",
                "system", "koyu", "açık"
            ]
        ),
        SettingsSearchEntry(
            id: "general.visibility",
            tab: .general,
            sectionID: .general,
            titleKey: "Application Visibility",
            subtitleKey: "General",
            systemImage: "macwindow",
            keywords: [
                "dock", "menu bar", "menü çubuğu", "visibility", "görünürlük",
                "icon", "simge", "hide", "gizle"
            ]
        ),
        SettingsSearchEntry(
            id: "general.keepOpen",
            tab: .general,
            sectionID: .general,
            titleKey: "Keep app running when all windows are closed",
            subtitleKey: "General",
            systemImage: "app.badge.checkmark",
            keywords: [
                "keep app running", "windows", "close", "background", "pencere",
                "arka plan", "kapat", "açık tut"
            ]
        ),
        SettingsSearchEntry(
            id: "general.dropShelf",
            tab: .general,
            sectionID: .general,
            titleKey: "Show Floating Drop Shelf",
            subtitleKey: "General",
            systemImage: "tray.and.arrow.down",
            keywords: [
                "drop shelf", "bırakma rafı", "birakma rafi", "floating", "yüzen",
                "shelf", "raf", "preset", "pipeline"
            ]
        ),
        SettingsSearchEntry(
            id: "general.audioAutoPause",
            tab: .general,
            sectionID: .general,
            titleKey: "Automatically pause other audio transport when playback starts",
            subtitleKey: "General",
            systemImage: "speaker.wave.2",
            keywords: [
                "audio", "pause", "playback", "transport", "player", "editor",
                "ses", "duraklat", "oynatma"
            ]
        ),
        SettingsSearchEntry(
            id: "general.sidebar",
            tab: .general,
            sectionID: .sidebar,
            titleKey: "Sidebar & Navigation",
            subtitleKey: "General",
            systemImage: "sidebar.left",
            keywords: [
                "sidebar", "yan menü", "yan menu", "kenar çubuğu", "navigation",
                "gezinme", "profile", "profil", "workspace", "hide", "reorder",
                "welcome guide", "onboarding"
            ]
        ),
        SettingsSearchEntry(
            id: "general.updates",
            tab: .general,
            sectionID: .updates,
            titleKey: "Software Updates",
            subtitleKey: "General",
            systemImage: "arrow.clockwise.circle",
            keywords: [
                "update", "updates", "güncelleme", "guncelleme", "yazılım",
                "github", "release", "version", "sürüm", "check for updates"
            ]
        ),
        SettingsSearchEntry(
            id: "general.about",
            tab: .general,
            sectionID: .about,
            titleKey: "About",
            subtitleKey: "General",
            systemImage: "info.circle",
            keywords: [
                "about", "hakkında", "hakkinda", "version", "sürüm", "github",
                "licenses", "lisans", "formats", "biçimler"
            ]
        ),
        SettingsSearchEntry(
            id: "general.licenses",
            tab: .general,
            sectionID: .about,
            titleKey: "Third-Party Licenses",
            subtitleKey: "About",
            systemImage: "doc.text",
            keywords: [
                "licenses", "license", "lisans", "lisanslar", "notices",
                "ffmpeg", "libreoffice", "libjxl", "libwebp", "open source"
            ]
        ),
        SettingsSearchEntry(
            id: "general.formats",
            tab: .general,
            sectionID: .about,
            titleKey: "Supported Formats",
            subtitleKey: "About",
            systemImage: "square.grid.2x2",
            keywords: [
                "formats", "format", "biçimler", "desteklenen", "matrix",
                "codecs", "kodek", "extensions"
            ]
        ),

        // MARK: - Output
        SettingsSearchEntry(
            id: "output.files.section",
            tab: .output,
            sectionID: .outputFiles,
            titleKey: "Output & Files",
            subtitleKey: "Output",
            systemImage: "folder",
            keywords: [
                "output", "çıktı", "cikti", "files", "dosyalar", "folder",
                "klasör", "klasor", "destination", "collision", "overwrite", "finder"
            ]
        ),
        SettingsSearchEntry(
            id: "output.location",
            tab: .output,
            sectionID: .outputFiles,
            titleKey: "Default Output Location",
            subtitleKey: "Output & Files",
            systemImage: "folder.badge.gearshape",
            keywords: [
                "output", "çıktı", "folder", "klasör", "destination", "konum",
                "directory", "custom folder", "same folder"
            ]
        ),
        SettingsSearchEntry(
            id: "output.collision",
            tab: .output,
            sectionID: .outputFiles,
            titleKey: "Existing File Name Collision",
            subtitleKey: "Output & Files",
            systemImage: "doc.on.doc",
            keywords: [
                "collision", "çakışma", "existing", "overwrite", "unique", "rename",
                "output", "çıktı"
            ]
        ),
        SettingsSearchEntry(
            id: "output.afterAction",
            tab: .output,
            sectionID: .outputFiles,
            titleKey: "After Conversion Action",
            subtitleKey: "Output & Files",
            systemImage: "sparkles",
            keywords: [
                "after conversion", "finder", "reveal", "eylem", "dönüşüm sonrası",
                "output", "çıktı"
            ]
        ),
        SettingsSearchEntry(
            id: "output.preserveStructure",
            tab: .output,
            sectionID: .outputFiles,
            titleKey: "Preserve folder structure when importing folders",
            subtitleKey: "Output & Files",
            systemImage: "folder.fill.badge.plus",
            keywords: [
                "folder", "klasör", "structure", "yapı", "mirror", "subfolder",
                "import", "output", "çıktı"
            ]
        ),
        SettingsSearchEntry(
            id: "output.filenameTemplate",
            tab: .output,
            sectionID: .filenameTemplate,
            titleKey: "Output Filename Template",
            subtitleKey: "Output",
            systemImage: "textformat.abc",
            keywords: [
                "template", "şablon", "sablon", "filename", "dosya adı", "tokens",
                "belirteç", "naming", "output", "çıktı"
            ]
        ),
        SettingsSearchEntry(
            id: "output.conversionDefaults",
            tab: .output,
            sectionID: .conversionDefaults,
            titleKey: "Conversion Defaults",
            subtitleKey: "Output",
            systemImage: "slider.horizontal.3",
            keywords: [
                "quality", "kalite", "dpi", "metadata", "exif", "gps", "pdf",
                "image", "jpeg", "webp", "defaults", "varsayılan"
            ]
        ),
        SettingsSearchEntry(
            id: "output.imageQuality",
            tab: .output,
            sectionID: .conversionDefaults,
            titleKey: "Default Image Quality",
            subtitleKey: "Conversion Defaults",
            systemImage: "photo",
            keywords: [
                "quality", "kalite", "jpeg", "webp", "image", "görsel", "compression"
            ]
        ),
        SettingsSearchEntry(
            id: "output.metadata",
            tab: .output,
            sectionID: .conversionDefaults,
            titleKey: "Preserve metadata by default (GPS, EXIF, Camera info)",
            subtitleKey: "Conversion Defaults",
            systemImage: "tag",
            keywords: [
                "metadata", "exif", "gps", "camera", "üst veri", "bilgi", "privacy"
            ]
        ),
        SettingsSearchEntry(
            id: "output.pdfDPI",
            tab: .output,
            sectionID: .conversionDefaults,
            titleKey: "Default PDF Rasterization DPI",
            subtitleKey: "Conversion Defaults",
            systemImage: "doc.richtext",
            keywords: [
                "dpi", "pdf", "rasterization", "resolution", "çözünürlük", "pikselleştirme"
            ]
        ),
        SettingsSearchEntry(
            id: "output.rememberOptions",
            tab: .output,
            sectionID: .conversionDefaults,
            titleKey: "Remember last used options for formats",
            subtitleKey: "Conversion Defaults",
            systemImage: "clock.arrow.circlepath",
            keywords: [
                "remember", "last used", "options", "hatırla", "seçenekler", "formats"
            ]
        ),
        SettingsSearchEntry(
            id: "output.officeConversion.section",
            tab: .output,
            sectionID: .officeConversion,
            titleKey: "Office & Document Conversion",
            subtitleKey: "Output",
            systemImage: "doc.text.magnifyingglass",
            keywords: [
                "office", "pdf", "word", "excel", "powerpoint", "libreoffice",
                "ocr", "ofis", "belge", "document", "docx", "xlsx", "pptx", "pages",
                "keynote", "numbers", "spreadsheet"
            ]
        ),
        SettingsSearchEntry(
            id: "output.officeEngine",
            tab: .output,
            sectionID: .officeConversion,
            titleKey: "Office to PDF Engine",
            subtitleKey: "Office & Document Conversion",
            systemImage: "cpu",
            keywords: [
                "office", "pdf", "word", "excel", "powerpoint", "libreoffice",
                "engine", "motor", "microsoft", "iwork"
            ]
        ),
        SettingsSearchEntry(
            id: "output.officeFitWidth",
            tab: .output,
            sectionID: .officeConversion,
            titleKey: "Fit spreadsheet columns to page width on PDF export",
            subtitleKey: "Office & Document Conversion",
            systemImage: "tablecells",
            keywords: [
                "excel", "spreadsheet", "tablo", "fit", "width", "genişlik",
                "office", "pdf", "xlsx", "ods", "csv"
            ]
        ),
        SettingsSearchEntry(
            id: "output.officeAutoOCR",
            tab: .output,
            sectionID: .officeConversion,
            titleKey: "Automatically run Vision OCR when converting scanned PDFs",
            subtitleKey: "Office & Document Conversion",
            systemImage: "text.viewfinder",
            keywords: [
                "ocr", "vision", "pdf", "scanned", "taranmış", "office", "word",
                "text recognition", "metin tanıma"
            ]
        ),

        // MARK: - Automation
        SettingsSearchEntry(
            id: "automation.notifications",
            tab: .automation,
            sectionID: .notifications,
            titleKey: "Notifications",
            subtitleKey: "Automation",
            systemImage: "bell.badge",
            keywords: [
                "notification", "notifications", "bildirim", "bildirimler", "sound",
                "ses", "alert", "completion", "uyarı"
            ]
        ),
        SettingsSearchEntry(
            id: "automation.jobsHistory",
            tab: .automation,
            sectionID: .jobsHistory,
            titleKey: "Jobs & History",
            subtitleKey: "Automation",
            systemImage: "clock.arrow.trianglehead.counterclockwise.rotate.90",
            keywords: [
                "jobs", "işler", "isler", "history", "geçmiş", "gecmis",
                "retention", "clear", "temizle", "failed", "completed"
            ]
        ),
        SettingsSearchEntry(
            id: "automation.saveHistory",
            tab: .automation,
            sectionID: .jobsHistory,
            titleKey: "Save conversion history",
            subtitleKey: "Jobs & History",
            systemImage: "list.bullet.rectangle",
            keywords: [
                "history", "geçmiş", "gecmis", "jobs", "işler", "save", "record",
                "auto-remove", "clear"
            ]
        ),
        SettingsSearchEntry(
            id: "automation.appleShortcuts",
            tab: .automation,
            sectionID: .appleShortcuts,
            titleKey: "Apple Shortcuts",
            subtitleKey: "Automation",
            systemImage: "square.stack.3d.up",
            keywords: [
                "apple shortcuts", "kestirmeler", "kestirme", "shortcuts",
                "siri", "automation", "otomasyon", "actions"
            ]
        ),

        // MARK: - Shortcuts
        SettingsSearchEntry(
            id: "shortcuts.globalHotkeys",
            tab: .shortcuts,
            sectionID: .globalHotkeys,
            titleKey: "Global Hotkeys",
            subtitleKey: "Shortcuts",
            systemImage: "command",
            keywords: [
                "hotkey", "hotkeys", "global hotkey", "kısayol", "kisayol",
                "shortcuts", "carbon", "clipboard", "pano", "drop shelf", "bırakma rafı"
            ]
        ),
        SettingsSearchEntry(
            id: "shortcuts.keyboardShortcuts",
            tab: .shortcuts,
            sectionID: .keyboardShortcuts,
            titleKey: "Keyboard Shortcuts",
            subtitleKey: "Shortcuts",
            systemImage: "keyboard",
            keywords: [
                "shortcuts", "keyboard", "klavye", "kısayol", "kisayol",
                "kısayollar", "keybinding", "hotkey"
            ]
        ),

        // MARK: - Advanced
        SettingsSearchEntry(
            id: "advanced.performance.section",
            tab: .advanced,
            sectionID: .performance,
            titleKey: "Performance & Energy",
            subtitleKey: "Advanced",
            systemImage: "bolt",
            keywords: [
                "performance", "performans", "energy", "enerji", "pil", "battery",
                "low power", "düşük güç", "sleep", "uyku", "workers", "concurrency",
                "işlemci", "cpu"
            ]
        ),
        SettingsSearchEntry(
            id: "advanced.performance.maxWorkers",
            tab: .advanced,
            sectionID: .performance,
            titleKey: "Maximum Concurrent Conversions",
            subtitleKey: "Performance & Energy",
            systemImage: "gauge.with.dots.needle.67percent",
            keywords: [
                "performance", "performans", "concurrency", "workers", "eşzamanlı",
                "parallel", "threads"
            ]
        ),
        SettingsSearchEntry(
            id: "advanced.performance.battery",
            tab: .advanced,
            sectionID: .performance,
            titleKey: "Reduce concurrency on Battery or Low Power Mode",
            subtitleKey: "Performance & Energy",
            systemImage: "battery.50percent",
            keywords: [
                "battery", "pil", "energy", "enerji", "low power", "düşük güç",
                "performance", "performans", "throttle", "worker cap"
            ]
        ),
        SettingsSearchEntry(
            id: "advanced.performance.preventSleep",
            tab: .advanced,
            sectionID: .performance,
            titleKey: "Prevent Mac from sleeping while converting",
            subtitleKey: "Performance & Energy",
            systemImage: "moon.zzz",
            keywords: [
                "sleep", "uyku", "wake", "energy", "enerji", "performance", "performans"
            ]
        ),
        SettingsSearchEntry(
            id: "advanced.performance.batchCompletion",
            tab: .advanced,
            sectionID: .performance,
            titleKey: "On Batch Completion",
            subtitleKey: "Performance & Energy",
            systemImage: "power",
            keywords: [
                "batch", "sleep", "uyku", "quit", "energy", "enerji", "completion"
            ]
        ),
        SettingsSearchEntry(
            id: "advanced.undoHistory.section",
            tab: .advanced,
            sectionID: .undoEditingHistory,
            titleKey: "Undo & Editing History",
            subtitleKey: "Advanced",
            systemImage: "arrow.uturn.backward.circle",
            keywords: [
                "undo", "redo", "geri al", "yinele", "recovery", "kurtarma",
                "editing history", "storage", "prune", "depolama"
            ]
        ),
        SettingsSearchEntry(
            id: "advanced.undoHistory.maxEntries",
            tab: .advanced,
            sectionID: .undoEditingHistory,
            titleKey: "Maximum Editing History Entries",
            subtitleKey: "Undo & Editing History",
            systemImage: "list.number",
            keywords: [
                "undo", "geri al", "history", "geçmiş", "entries", "limit"
            ]
        ),
        SettingsSearchEntry(
            id: "advanced.undoHistory.storageLimit",
            tab: .advanced,
            sectionID: .undoEditingHistory,
            titleKey: "Recovery Artifact Storage Limit",
            subtitleKey: "Undo & Editing History",
            systemImage: "internaldrive",
            keywords: [
                "recovery", "kurtarma", "storage", "depolama", "undo", "geri al",
                "prune", "artifacts"
            ]
        ),
        SettingsSearchEntry(
            id: "advanced.terminalCLI",
            tab: .advanced,
            sectionID: .terminalCLI,
            titleKey: "Terminal CLI Helper",
            subtitleKey: "Advanced",
            systemImage: "terminal",
            keywords: [
                "cli", "terminal", "command line", "komut satırı", "launcher",
                "localconvert", "path", "symlink", "usr/local/bin", "local/bin"
            ]
        ),
        SettingsSearchEntry(
            id: "advanced.privacyDiagnostics.section",
            tab: .advanced,
            sectionID: .privacyDiagnostics,
            titleKey: "Privacy & Diagnostics",
            subtitleKey: "Advanced",
            systemImage: "hand.raised",
            keywords: [
                "privacy", "gizlilik", "diagnostics", "tanılama", "logs", "log",
                "günlük", "offline", "çevrimdışı", "redact", "export", "zip"
            ]
        ),
        SettingsSearchEntry(
            id: "advanced.privacyDiagnostics.verboseLogging",
            tab: .advanced,
            sectionID: .privacyDiagnostics,
            titleKey: "Enable Verbose Diagnostic Logging",
            subtitleKey: "Privacy & Diagnostics",
            systemImage: "doc.text.magnifyingglass",
            keywords: [
                "logs", "logging", "günlük", "verbose", "diagnostics", "tanılama",
                "privacy", "gizlilik"
            ]
        ),
        SettingsSearchEntry(
            id: "advanced.privacyDiagnostics.export",
            tab: .advanced,
            sectionID: .privacyDiagnostics,
            titleKey: "Export Redacted Diagnostics...",
            subtitleKey: "Privacy & Diagnostics",
            systemImage: "square.and.arrow.up",
            keywords: [
                "diagnostics", "tanılama", "export", "dışa aktar", "redact",
                "privacy", "gizlilik", "logs", "zip"
            ]
        ),
        SettingsSearchEntry(
            id: "advanced.resetDefaults",
            tab: .advanced,
            sectionID: .resetDefaults,
            titleKey: "Reset All Settings to Defaults",
            subtitleKey: "Advanced",
            systemImage: "arrow.counterclockwise",
            keywords: [
                "reset", "sıfırla", "sifirla", "defaults", "varsayılan", "restore"
            ]
        )
    ]

    static func normalize(_ text: String) -> String {
        text
            .replacingOccurrences(of: "İ", with: "i")
            .replacingOccurrences(of: "I", with: "i")
            .replacingOccurrences(of: "ı", with: "i")
            .folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "tr"))
    }

    static func search(
        _ query: String,
        locale: Locale = .current,
        limit: Int = 8
    ) -> [SettingsSearchEntry] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, limit > 0 else { return [] }

        let tokens = normalize(trimmed)
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
        guard !tokens.isEmpty else { return [] }

        let normalizedPhrase = tokens.joined(separator: " ")

        var scored: [(index: Int, score: Int, entry: SettingsSearchEntry)] = []
        scored.reserveCapacity(entries.count)

        for (index, entry) in entries.enumerated() {
            let title = normalize(entry.localizedTitle(locale: locale))
            let subtitle = normalize(entry.localizedSubtitle(locale: locale))
            let tabLocalized = normalize(entry.tab.localizedTitle(locale: locale))
            let tabEnglish = normalize(entry.tab.rawValue)
            let keywords = entry.keywords.map { normalize($0) }

            let matchesAllTokens = tokens.allSatisfy { token in
                title.contains(token)
                    || subtitle.contains(token)
                    || tabLocalized.contains(token)
                    || tabEnglish.contains(token)
                    || keywords.contains(where: { $0.contains(token) })
            }
            guard matchesAllTokens else { continue }

            var score = 0
            if title == normalizedPhrase {
                score += 1000
            } else if title.hasPrefix(normalizedPhrase) {
                score += 600
            } else if title.contains(normalizedPhrase) {
                score += 300
            }

            let titleWords = title
                .components(separatedBy: CharacterSet.alphanumerics.inverted)
                .filter { !$0.isEmpty }

            for token in tokens {
                if titleWords.contains(token) {
                    score += 140
                } else if titleWords.contains(where: { $0.hasPrefix(token) }) {
                    score += 100
                } else if title.contains(token) {
                    score += 70
                }

                if keywords.contains(token) {
                    score += 55
                } else if keywords.contains(where: { $0.hasPrefix(token) }) {
                    score += 35
                } else if keywords.contains(where: { $0.contains(token) }) {
                    score += 20
                }

                if subtitle.contains(token) {
                    score += 15
                }
                if tabLocalized.contains(token) || tabEnglish.contains(token) {
                    score += 10
                }
            }

            if entry.id.hasSuffix(".section") {
                score += 5
            }

            scored.append((index: index, score: score, entry: entry))
        }

        scored.sort { lhs, rhs in
            if lhs.score != rhs.score {
                return lhs.score > rhs.score
            }
            return lhs.index < rhs.index
        }

        return scored.prefix(limit).map(\.entry)
    }
}
