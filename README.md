# LocalConvert

<p align="center">
  <img src="LocalConvert/Assets.xcassets/AppIcon.appiconset/icon_512x512.png" alt="LocalConvert icon" width="128" height="128" />
</p>

<p align="center">
  <strong>Native, private, offline file conversion for Apple Silicon Macs.</strong><br />
  Convert, optimize, edit, and organize your files entirely on your Mac.
</p>

<p align="center">
  <a href="https://github.com/RighteousLife/LocalConvert/releases/latest">Latest Release</a> ·
  <a href="https://github.com/RighteousLife/LocalConvert/releases/tag/v2.3.1">v2.3.1</a> ·
  <a href="#whats-new-in-v231">What's New</a> ·
  <a href="#showcase">Showcase</a> ·
  <a href="#features">Features</a> ·
  <a href="#supported-formats">Formats</a> ·
  <a href="#installation">Installation</a> ·
  <a href="#building-from-source">Build</a>
</p>

---

## Why LocalConvert?

LocalConvert is a native macOS application built with **Swift and SwiftUI** for converting, inspecting, editing, optimizing, and automating workflows across images, PDFs, Office/iWork/Apple data documents, audio, video, subtitles, and archives.

Your files stay on your Mac. All file conversions, OCR, speech transcription, Vision background removal, redaction, pipelines, and metadata workflows run **100% locally offline** with **zero background telemetry or analytics**, and the released application does not require Homebrew, Python, or separate command-line tools. Network access is strictly **opt-in** and occurs only when you explicitly click **Check for Updates** or confirm rendering an `http`/`https` web page in **URL to PDF**.

**LocalConvert v2.3.1 (Build 7)** ships as a self-contained Apple Silicon (`arm64`, macOS 15.0+) bundle powered by **FFmpeg 9.1**, **LibreOffice 26.8.3.1**, **libjxl 0.13.0**, **libwebp 1.6.0**, and native Apple **Vision / PDFKit / CoreImage / AVFoundation**.

## What's New in v2.3.1

- **Zero Swift 6 Compiler Warnings**: Eliminated every Swift 6 compiler warning across production targets (`LocalConvert`, `LocalConvertQuickActions`) and test targets (`LocalConvertTests`, `LocalConvertUITests`) with idiomatic strict-concurrency fixes (`withUnsafeBytes` CoreText pointer scoping, weak-capture consistency, and `nonisolated` layout rules).
- **Watch Folders Hardening & Read-Only Match Preview**: Fixed pipeline-backed Watch Folder rule validation against `PipelineManager`, surfaced dismissible scan-cap truncation warning banners in the UI, and added a strictly read-only **Preview Matches** dry-run view showing matched files, skipped/processed counts, predicted output names, and post-actions with zero disk or queue mutations.
- **Reusable Batch Rename Template Presets**: Added built-in quick templates (`Date + Name`, `Music Track`, `Photo Dimensions`, `Sequential`) plus save/delete custom user presets backed by a resilient `UserDefaults` preset store that safely recovers from malformed payloads without wiping valid presets.
- **Image Studio Pro Codec Comparison Polish**: Added `AppSegmentedBar` codec sorting (`Default`, `Smallest`, `Fastest`), generation-token + source-identity stale-result protection on source switches and view dismissal, and 1-click **Use Format** selection directly from any winning codec tile.
- **PDF Compression Clarity & On-Device OCR Text Copy**: Made anti-bloat original-byte preservation visible across all PDF compression presets with an honest inline advisory when metadata stripping or grayscale conversion requires rewriting the PDF, and added cancellable on-device **Extract & Copy Text** (`VNRecognizeTextRequest`) that preserves `NSPasteboard` untouched when no text is recognized.
- **Bilingual EN/TR & `820x580` Layout Polish**: Added 42 new English and Turkish localization strings with full placeholder parity and verified `820x580` overflow-free layout across EN and TR.

### Previously Added in v2.3.0

- **Queue Stage Transparency & Safe Retry**: Live conversion pipeline stages (`queued` → `validating` → `preparing` → `processing` → `finalizing` → `completed`/`failed`/`cancelled`), idempotent failed-job retry with partial-output cleanup & source verification, and safe Reveal in Finder.
- **Audio Studio Pro**: Synchronized A/B Original vs. Processed preview (preserving playback position, loop state, and loudness-matched comparison), configurable leading/trailing silence trimming, and true two-pass EBU R128 `loudnorm` loudness normalization with true-peak ceiling compliance and mono/stereo parity.
- **Video Studio Enhancements**: Validated video trimming (`0 <= start < end <= duration`) with stream-copy/re-encode fallback, prompt subprocess cancellation hygiene, and frame-accurate still capture to `PNG`, `JPEG`, `WebP`, or `JPEG XL (JXL)`.
- **PDF Inspector, Security, Anti-Bloat Compression & Local Apple Vision OCR**: Quick inspection (page count, dimensions, metadata, encryption, local text summary, bounded-memory thumbnails), password/permission encryption & decryption, smart DPI/quality compression with honest anti-bloat advisories, and strictly on-device Apple Vision OCR (`en-US` + `tr-TR`) for both scanned PDFs and standalone images with atomic `.txt`/`.md` export.
- **Smart Batch Renaming & Metadata Templates**: Reusable token engine (`{name}`, `{ext}`, `{preset}`, `{date}`, `{index}`, `{artist}`, `{title}`, `{album}`, `{width}`, `{height}`), literal/regex find-and-replace, strict macOS 255-byte UTF-8 filename sanitization, live preview, and APFS case-insensitive collision disambiguation.
- **Image Studio Pro**: Aspect-locked batch resize & canvas padding (`doNotUpscale`, EXIF orientation & alpha preservation), non-destructive text & logo watermarking, and live cancellable multi-codec comparison (`JXL`, `WebP`, `HEIC`, `PNG`, `JPEG`) with exact byte-size and compression-delta reporting.
- **Smart Watch Folders & Safe Automation**: Extension filtering, naming templates, canonical path-component infinite-loop guards, file-stability debouncing & signature deduplication, and post-success-only actions (`keepSource`, `moveToArchiveSubfolder`, `moveToTrash` — never silent permanent deletion).
- **Office / LibreOffice Window & Lifecycle Stability**: Isolated temp-directory staging for Office inputs, full non-interactive headless `soffice` flags, a strictly scoped child-subprocess focus guard, and balanced `ProcessInfo` automatic-termination/activity assertions while conversions run or resident menu-bar mode is active.

## Download

### LocalConvert v2.3.1 (Build 7)

- **[Download the Apple Silicon ZIP (`LocalConvert-2.3.1-arm64.zip`)](https://github.com/RighteousLife/LocalConvert/releases/download/v2.3.1/LocalConvert-2.3.1-arm64.zip)**
- **[Verify the SHA-256 Checksum (`LocalConvert-2.3.1-arm64.zip.sha256`)](https://github.com/RighteousLife/LocalConvert/releases/download/v2.3.1/LocalConvert-2.3.1-arm64.zip.sha256)**
- **[View the v2.3.1 Release](https://github.com/RighteousLife/LocalConvert/releases/tag/v2.3.1)**

**Requirements:** Apple Silicon Mac (`arm64`), macOS 15.0 or later.  
**Bundled Offline Stack:** `FFmpeg 9.1` (static LGPLv3+), `LibreOffice 26.8.3.1`, `libjxl 0.13.0`, `libwebp 1.6.0` / `libsharpyuv 0.1.2`.

> **Distribution & Signing Note:** GitHub releases are **ad-hoc signed (`NOT NOTARIZED` by Apple)**. macOS Gatekeeper may therefore prompt on first launch until you approve it via Right-Click → Open or clear quarantine with `xattr -cr /Applications/LocalConvert.app`. See [Installation](#installation).

## Showcase

| Convert Workspace (Dark) | Convert Workspace (Light) |
|---|---|
| ![Convert Workspace Dark](docs/screenshots/convert-dark.png) | ![Convert Workspace Light](docs/screenshots/convert-light.png) |

| Video Toolbox Studio & Offline Auto-Subtitles | Image Toolbox — Apple Vision Background Removal |
|---|---|
| ![Video Toolbox Auto-Subtitles](docs/screenshots/video-toolbox-subtitles.png) | ![Image Toolbox Background Removal](docs/screenshots/image-toolbox-bg-removal.png) |

| Multi-Step Automation Pipelines & Quick Actions | Command Palette (`⌘K`) |
|---|---|
| ![Multi-Step Automation Pipelines](docs/screenshots/presets-pipelines.png) | ![Command Palette](docs/screenshots/command-palette.png) |

## Features

### Image Toolbox Pro (`⌘5`) & Media Viewer

- **Image Toolbox Pro (`⌘5`)**:
  - **Universal JPEG XL (`libjxl 0.13.0`)**: Full read & write (`* ↔ JXL`), lossy/lossless encoding, compression effort `1–9`, 8/16-bit precision, alpha, animated JXL (`GIF/APNG ↔ JXL`), embedded ICC/EXIF/XMP container boxes, and lossless `JPEG ↔ JXL` bitstream transcoding & bit-exact JPEG reconstruction
  - **On-Device Vision Background Removal & Subject Cutout**: Apple Vision foreground instance mask segmentation (`Transparent`, `Solid Color`, or `Blurred Background`), edge feathering/refinement, subject-bounds cropping, alpha-strip safeguards, and split-slider / side-by-side Before/After zoom inspector
  - **Optional User-Imported CoreML Super-Resolution**: Zero model weights bundled — import local CoreML `.mlmodelc` / `.mlpackage` upscalers into Application Support for feathered tiled on-device super-resolution alongside bicubic/Lanczos resampling
  - **Batch Resize & Resampling**: Exact dimensions, percentage, max width/height, fit inside, fill (crop-to-fit), Nearest / Bilinear / Bicubic / Lanczos resampling, post-resize sharpening, and multi-size preset export
  - **Crop, Rotate & Flip**: Aspect presets, custom pixel size, 3×3 anchor positioning, normalized rectangle crop, `90°`/`180°` rotation, and horizontal/vertical mirror
  - **Optimize File Size & Compression Profiles**: Target max file size search (KB/MB presets + honest quality-floor tradeoff reporting) and 6 compression profiles (`Maximum Quality`, `Balanced`, `Small File`, `Web Optimized`, `Archive / Lossless`, `Custom`)
  - **Metadata & Privacy Cleaner**: EXIF/IPTC/TIFF/XMP/GPS/camera audit, 1-click GPS or full metadata strip, selective scrub, and inline edit across ImageIO formats and JXL containers
  - **Watermark & Color Management**: Positioned (9-anchor) or tiled text/logo image watermarks with opacity/rotation/margin; ICC inspection plus `sRGB` and `Display P3` conversion
- **Media Viewer & Studio Editors**:
  - **Photo Viewer & Quick Photo Editor**: Crop, rotate/flip, color adjustments, annotations, pinned floating image window, and 1-click handoff to Convert queue
  - **Video Viewer & Quick Video Cutter**: Frame-accurate trim, stream copy or re-encode, and subtitle overlay (`QuickVideoCutterEngine`)
  - **Screen Capture & Clipboard Paste (`⌘V`)**: Capture screen (`instant`, `3s`, or `5s` delay) or paste images/media directly from the macOS clipboard into Media Viewer or the queue
- Additional supported image formats: PNG, JPG/JPEG, WebP (lossy/lossless), HEIC, TIFF, BMP, GIF, APNG, AVIF, JP2, PSD, EXR, PPM, HDR, QOI, PCX, WBMP, TGA, ICO, ICNS, SVG, and RAW/DNG (read-only)
- Batch processing and image-to-PDF conversion

### PDF Toolbox Pro (`⌘3`) & URL to PDF

- **Organize**: Merge, split pages/ranges, multi-up slide splitter (1–5 grid), extract, delete, reorder, rotate, page normalization (ISO/JIS/North American), PDF ↔ images, PDF → DOCX/PPTX/XLSX
- **OCR & Searchable PDF**: Apple Vision (`VNRecognizeTextRequest`) Accurate/Fast OCR with dynamically queried recognition languages, invisible CoreText selectable text layer preserving visual fidelity, skip-searchable-page detection, page ranges, and optional `.txt` sidecar export
- **PDF/A & Archiving**: Genuine archival export (`PDF/A-1b`, `PDF/A-2b`, `PDF/A-3b`, `PDF/A-4`) via bundled LibreOffice `draw_pdf_Export`, plus XMP `pdfaid` / `/OutputIntents` / font-embedding / encryption / transparency validation (`PDF/A-2u` generation explicitly marked unsupported)
- **Permanent Redaction**: Text-search matches, interactive region boxes, and whole pages permanently rasterized & sanitized (zero text-stream residual, overlapping annotation removal, metadata scrubbing, and independent post-redaction verification; never overwrites source files)
- **Compare**: LCS page alignment (insert/remove/modify), normalized line-level text diff, dimensions/rotation diff, and normalized pixel diff + red overlay highlight
- **Advanced Compression**: 6 profiles (`Maximum Quality` lossless, `Balanced`, `Small File`, `Web Optimized`, `Email Attachment`, `Custom`) with configurable DPI, JPEG / JPEG 2000 / Lossless Flate, metadata stripping, size estimate range, and integrity validation
- **Forms**: AcroForm inspection, inline editing, JSON export/import, and burn-in flattening (`PDFAnnotation` → static content), plus explicit read-only `/XFA` detection
- **Inspect & Security**: Deep `CGPDFDocument`/`PDFKit` structure inspector plus password encryption, granular `CGPDFAccessPermissions`, and owner-verified decryption
- **URL to PDF (Opt-In)**: Convert local `file://` HTML files offline, or explicitly confirm rendering an `http`/`https` URL via WebKit to PDF

### Office, iWork & Apple Data Formats

- **Office & Documents**: DOCX, DOC, DOTX, DOCM (macros dropped), XLSX, XLS, XLTX, XLSM, XLSB (read-only), PPTX, PPT, POTX, PPTM, PPSX/PPS (read-only), ODT, ODS, ODP, RTF, TXT, MD, HTML, EPUB (export)
- **Apple iWork (`IWorkConversionBridge`)**: Read-only `.pages`, `.numbers`, and `.key` conversion to PDF, DOCX, XLSX, PPTX, RTF, TXT, or CSV when Apple Pages, Numbers, or Keynote are installed (plus embedded PDF preview extraction)
- **Apple Data & Structured Formats**: Binary/XML `.plist` ↔ `JSON` / `XML`, `.webloc` → `JSON` / `TXT` / `MD` / `CSV`, `.ics` (iCalendar) & `.vcf` (vCard) → `JSON` / `CSV` / `TXT`, plus native RFC 4180 `CSV ↔ TSV`

### Audio Workspace (`⌘4`), Speech-to-Text & Video Toolbox Studio

- **Video Toolbox Studio & Offline Auto-Subtitles**:
  - **Hardware-Accelerated Target-Size Compression**: Apple Silicon `VideoToolbox` HEVC/AV1 target-size encoding and quality controls
  - **Lossless Concatenation (`Merge Clips`)**: Stream-copy and normalized concatenation of video clips
  - **GIF & Animated WebP Export**: Palette-optimized GIF and animated WebP creation with FPS, width, and loop controls
  - **Audio Track & Frame Capture**: Extract, replace, or mute video audio tracks cleanly; capture frame-accurate stills
  - **Offline Auto-Subtitles**: Generate timestamped `.srt` / `.vtt` subtitles offline with inline cue editing, soft-muxing, and burned-in subtitle export
- **Unified Audio Workspace (`⌘4`)**:
  - **Audio Library**: SQLite FTS5 indexed library, metadata/artwork extraction, duplicate detection, and inline audio playback
  - **Waveform & Multitrack Audio Editor**: Disk-cached waveform pyramid (`.lcwave`), non-destructive range trim, multi-segment extraction, heterogeneous merge, speed/pitch scaling, fades, reverse, silence removal, and CoreAudio preview
  - **Audio Toolbox DSP**: Per-container codec controls (`aac`, `aac_at` VBR, `alac`, `libmp3lame` CBR/VBR, `flac` 16/24-bit, PCM 16/24/32/f32 LE/BE, `libopus`, `vorbis`, `ac3`, `eac3`, `dca`, `wmav2`, `wavpack`, stream copy), 5-band parametric EQ, high/low-pass filters, compressor, limiter, channel balance/stereo width, EBU R128 `loudnorm` & peak normalization, `afftdn` noise reduction, and de-click
  - **Quick Voice Memo**: Record local microphone audio directly in-app for instant conversion or transcription
  - **Offline Speech-to-Text**: On-device Apple `SFSpeechRecognizer` transcription (`TXT` and `SRT`, with `SubtitleConversionEngine` support to convert `SRT` → `VTT` / `ASS` / `SSA`) — zero audio leaves your Mac
  - **Spotify Compatibility & Safe Normalization**: Inspect MP3, M4A, MP4, M4B, M4P, FLAC, WAV, OGG, and Opus tracks against Spotify Desktop Local Files compatibility rules (`Officially Documented`, `Conditional Compatibility`, `Unsupported Format`, `DRM Protected`, `Unknown`, `Incompatible Video Container`), validate JPEG/PNG cover art magic bytes, and write safe normalized copies (ID3v2.3.0 UTF-16 + `USLT` lyrics + `APIC` Front Cover for MP3; native `moov.udta.meta.ilst` atoms + `stco`/`co64` offset shifting for AAC M4A/MP4) while preserving bit-exact compressed audio packets verified via SHA-256 `streamhash`
- **Audio formats**: MP3, WAV, FLAC, M4A, M4B, M4R (iPhone ringtone), AAC, OGG, OPUS, AIFF, CAF, ALAC, AC-3, E-AC-3, DTS, WMA, AU, WV, MKA (plus read-only AMR, APE)
- **Video**: MP4, MOV, MKV, WebM, AVI, WMV, M4V, 3GP, 3G2, MPG, TS, FLV, F4V, VOB, M2V (plus read-only OGV, MTS, M2TS)

### Metadata (`⌘6`), Jobs (`⌘2`), Pipelines (`⌘7`) & History (`⌘8`)

- **Metadata Editor (`⌘6`)**: View, edit, validate cover artwork, and strip EXIF/IPTC/TIFF/XMP, ID3, Vorbis, QuickTime/MP4 atoms, lyrics, and PDF metadata
- **Contextual Smart Bar & Target Presets**: One-click target-size compression (`WhatsApp/Discord 10MB`, `Official Document PDF 5MB`), strip privacy metadata, transcribe to SRT, and live savings metrics with Savings Goals
- **Archive Inspector & File Utilities**: Browse & safely extract ZIP, 7Z, TAR, TGZ, TBZ2, TXZ (with Zip-Slip path validation and encrypted ZIP support), Text Tools (Markdown/JSON/Base64), Quick QR Generator, Batch File Renamer with Filename Token Builder, and Duplicate File Scanner
- **Energy-Aware Batch Queue & Jobs Center (`⌘2`)**: Configurable concurrency with automatic battery / macOS Low Power Mode throttling, `IOPMAssertion` sleep prevention during active batches, post-batch completion actions (sound, notification, Reveal in Finder, or cancellable sleep countdown), undo/redo (`⌘Z` / `⇧⌘Z` / `⌥⌘Z`), and diagnostics bundle export
- **Presets, Multi-Step Automation Pipelines & Watch Folders (`⌘7`)**: Compose ordered multi-step automation workflows (`Strip Metadata` → `Resize` → `Remove Background` → `Compress PDF` → `Target File Size` → `Video Operation` → `Convert / Optimize`) executed inside an isolated staging directory with atomic final output; trigger saved presets or pipelines automatically from Watch Folders

### macOS Integration & Localization

- **Apple Shortcuts (`AppIntents`)**: Native automation actions (`ConvertFileIntent`, `ReduceFileSizeIntent`, `CompressPDFIntent`, `RemoveImageBackgroundIntent`, `RunPipelineIntent`, `GenerateVideoSubtitlesIntent`, `ConvertFilesIntent`, and `RunSavedPresetIntent`) managed from **Settings → Automation**
- **Finder Quick Actions (`LocalConvertQuickActions.appex`) & Services**: Right-click files in Finder to launch LocalConvert, or choose from your pinned Favorite Presets & Pipelines directly inside the Finder Quick Action chooser
- **Command Palette (`⌘K`)** & Keyboard Shortcuts reference (`⌘/`): Fuzzy search across workspaces, Video/Image/PDF tools, audio DSP modes, presets, pipelines, and quick actions
- **Bilingual Localization**: Full English (`en`) and Turkish (`tr`) interface localization (`Localizable.xcstrings`)
- Drag-and-drop files/folders, smart folder import, `localconvert://` URL scheme, optional menu bar mode, Light/Dark appearance, and full accessibility identifiers

## Supported Formats

| Category | Input | Output |
|---|---|---|
| **Images** | PNG, JPG/JPEG, WebP, HEIC, TIFF, BMP, GIF, APNG, AVIF, JPEG XL (JXL), JP2, PSD, EXR, PPM, HDR, QOI, PCX, WBMP, TGA, ICO, ICNS, SVG, SGI (read-only), XPM (read-only), Camera RAW (DNG, CR2, CR3, NEF, NRW, ARW, RAF, RW2, ORF, PEF, SRW — read-only) | PNG, JPG/JPEG, WebP, HEIC, TIFF, BMP, GIF, APNG, AVIF, JPEG XL (JXL), JP2, PSD, EXR, PPM, HDR, QOI, PCX, WBMP, TGA, ICO, ICNS, PDF |
| **PDF** | PDF, supported image formats | PDF, PNG, JPG, TIFF, DOCX, PPTX, XLSX |
| **Office & Documents** | DOCX, DOC, DOTX, DOCM (macros dropped), ODT, RTF, TXT, MD, HTML, XLSX, XLS, XLTX, XLSM, XLSB (read-only), ODS, CSV, TSV, PPTX, PPT, POTX, PPTM, PPSX/PPS (read-only), ODP, Apple iWork (`.pages`, `.numbers`, `.key` read-only via installed iWork apps), PLIST, JSON, XML, WEBLOC, ICS, VCF | DOCX, DOC, DOTX, ODT, RTF, TXT, MD, HTML, EPUB (export from Writer/MD/HTML), PDF, XLSX, XLS, XLTX, ODS, CSV, TSV, PPTX, PPT, POTX, ODP, PLIST, JSON, XML |
| **Audio** | MP3, WAV, FLAC, M4A, M4B, M4R, AAC, OGG, OPUS, AIFF, CAF, ALAC, AC-3, E-AC-3, DTS, WMA, AU, WV, MKA, AMR (read-only), APE (read-only) | MP3, WAV, FLAC, M4A (AAC / ALAC), M4B, M4R (ringtone), AAC, OGG, OPUS, AIFF, CAF, ALAC, AC-3, E-AC-3, DTS, WMA, AU, WV, MKA |
| **Video** | MP4, MOV, MKV, WebM, AVI, WMV, ASF, M4V, 3GP, 3G2, MPG/MPEG, TS, FLV, F4V, VOB, M2V, MTS (read-only), M2TS (read-only), OGV (read-only) | MP4, MOV, MKV, WebM, AVI, WMV, ASF, M4V, 3GP, 3G2, MPG, TS, FLV, F4V, VOB, M2V, GIF, APNG, supported audio outputs, text subtitles |
| **Subtitles & Speech** | SRT, VTT, ASS, SSA, SUB (MicroDVD read-only), text subtitle streams inside video, plus audio/video input for offline Speech-to-Text | SRT, VTT, ASS, SSA (and `TXT` / `SRT` directly from offline Speech-to-Text, convertible to `VTT`) |
| **Archives** | ZIP, 7Z, TAR, TAR.GZ (TGZ), TAR.BZ2 (TBZ2), TAR.XZ (TXZ), GZ, BZ2, RAR (read-only; encrypted RAR not supported); `ArchiveInspectorEngine` browsing & encrypted ZIP extraction | ZIP, 7Z, TAR, TAR.GZ (TGZ), TAR.BZ2 (TBZ2), TAR.XZ (TXZ), GZ, BZ2 |

See [docs/FORMAT_COMPATIBILITY.md](docs/FORMAT_COMPATIBILITY.md) for full read/write capability flags, codec behavior, and route warnings.

> LocalConvert intentionally focuses on **consumer and Apple-ecosystem formats**. Professional/broadcast formats such as ProRes RAW, REDCODE RAW, XAVC/XDCAM, and broadcast MXF are outside the project's scope.

## Installation

1. Download `LocalConvert-2.3.1-arm64.zip` (and optional `LocalConvert-2.3.1-arm64.zip.sha256`) from [GitHub Releases](https://github.com/RighteousLife/LocalConvert/releases/latest).
2. *(Optional)* Verify integrity: `shasum -a 256 -c LocalConvert-2.3.1-arm64.zip.sha256`.
3. Unzip `LocalConvert-2.3.1-arm64.zip` and move **LocalConvert.app** into **Applications** (`/Applications/LocalConvert.app`).
4. Open LocalConvert from Applications or Spotlight.

Because releases are **ad-hoc signed and `NOT NOTARIZED` by Apple**, macOS Gatekeeper may quarantine the downloaded bundle on first launch.

If that happens, either:

1. Right-click (or Control-click) **LocalConvert.app** in Applications, choose **Open**, and confirm **Open**, **or**
2. Clear the quarantine extended attribute in Terminal:

```bash
xattr -cr /Applications/LocalConvert.app
```

This is expected for the current open-source distribution model. The release should not be interpreted as Apple-notarized or Gatekeeper-approved.

## Keyboard Shortcuts

| Shortcut | Action |
|---|---|
| `⌘O` | Add Files |
| `⌘↩` | Start Conversion |
| `Esc` | Cancel Active Conversion |
| `⌘⇧R` | Repeat Last Conversion |
| `⌥⌘R` | Retry Failed Jobs |
| `⌥⌘B` | Batch Rename Files |
| `⌘Z` / `⇧⌘Z` | Undo / Redo |
| `⌥⌘Z` | Editing History |
| `⌘K` | Command Palette |
| `⌘/` | Keyboard Shortcuts Reference |
| `⌘1` | Convert |
| `⌘2` | Jobs Center |
| `⌘3` | PDF Toolbox |
| `⌘4` | Audio Workspace |
| `⌘5` | Image Toolbox |
| `⌘6` | Metadata Editor |
| `⌘7` | Presets |
| `⌘8` | History |
| `⌘9` | Settings |
| `⌘,` | Open Settings |
| `⌘Q` | Quit |

## Privacy & Security

- **100% Local Offline File Processing**: All file conversions, OCR, on-device speech transcription (`SFSpeechRecognizer`), redaction, and metadata workflows execute locally on your Mac.
- **Explicit Opt-In-Only Network Boundary**: LocalConvert makes **zero** background network calls, telemetry pings, or analytics uploads. Network access occurs solely when you explicitly click **Check for Updates** (`UpdateCheckService` → GitHub Releases API) or explicitly confirm rendering an `http`/`https` web page in **URL to PDF**.
- The released application has **no Homebrew runtime dependency**.
- FFmpeg/ffprobe, `libwebp`, `libjxl`, and LibreOffice runtimes are bundled with the distribution.
- Office subprocesses use isolated temporary profiles and watchdogs; Finder Quick Actions runs in a sandboxed `.appex` with strict path/symlink validation.
- Sensitive values are redacted from technical error details.
- Password-protected PDF and encrypted ZIP credentials are handled ephemerally and are not persisted.

## Building from Source

### Prerequisites

- macOS 15.0+
- Xcode 16.0+
- Apple Silicon Mac
- XcodeGen

XcodeGen can be installed separately with Homebrew:

```bash
brew install xcodegen
```

### Build & test

```bash
git clone https://github.com/RighteousLife/LocalConvert.git
cd LocalConvert

./scripts/verify-dependencies.sh
xcodegen generate

xcodebuild test \
  -project LocalConvert.xcodeproj \
  -scheme LocalConvert \
  -destination 'platform=macOS,arch=arm64'

xcodebuild -project LocalConvert.xcodeproj \
  -scheme LocalConvert \
  -configuration Release \
  -destination 'platform=macOS,arch=arm64' build
```

The source repository intentionally does **not** track the large LibreOffice runtime. See [docs/DEPENDENCIES.md](docs/DEPENDENCIES.md) and [scripts/setup-runtime.sh](scripts/setup-runtime.sh) for the development/runtime setup.

## Architecture

LocalConvert is organized around capability-driven conversion and shared application services:

- `ConversionRegistry` — actual source/target conversion capabilities
- `ConversionManager` / `ConversionQueue` — jobs, progress, cancellation, and concurrency
- `OutputManager` — output destinations and collision handling
- `PresetManager` — saved preset persistence and validation
- `HistoryManager` — conversion history
- `MetadataManager` — metadata providers and capability discovery
- Native ImageIO/CoreGraphics/PDFKit where appropriate
- Bundled FFmpeg/ffprobe for media conversion
- Bundled LibreOffice for Office conversion

For more detail, see [ARCHITECTURE.md](ARCHITECTURE.md).

## Licensing

LocalConvert source code is licensed under the **MIT License**.

Third-party components retain their respective licenses:

- **libwebp / libsharpyuv** — BSD 3-Clause
- **libjxl / highway / brotli** — BSD 3-Clause / Apache-2.0 / MIT
- **FFmpeg / ffprobe** — LGPLv3+
- **LibreOffice** — MPL 2.0 plus applicable third-party licenses

See [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md) and [docs/DEPENDENCIES.md](docs/DEPENDENCIES.md) for license texts, build information, and attribution details.

## Release Notes & Changelog

- [CHANGELOG.md](CHANGELOG.md)
- [LocalConvert 2.0.0](docs/RELEASE_NOTES_2.0.0.md)
- [LocalConvert 1.0.0](docs/RELEASE_NOTES_1.0.0.md)
