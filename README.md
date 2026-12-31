# QuickMD

<div align="center">

<img src="QuickMD/AppIcon/quickmd-icon.svg" width="128" height="128" alt="QuickMD app icon">

**Lightning-fast native macOS Markdown viewer**

[![Platform](https://img.shields.io/badge/platform-macOS%2013%2B-lightgrey.svg)](https://www.apple.com/macos)
[![Swift](https://img.shields.io/badge/Swift-5.9-orange.svg)](https://swift.org)
[![Build & Test](https://github.com/b451c/quickmd/actions/workflows/build.yml/badge.svg)](https://github.com/b451c/quickmd/actions/workflows/build.yml)
[![License](https://img.shields.io/badge/license-MIT-green.svg)](LICENSE)

[Features](#features) • [Installation](#installation) • [Usage](#usage) • [Under the Hood](#under-the-hood) • [Support](#support)

[![Donation goal](https://qmd.app/api/donation-goal.svg)](https://qmd.app/#support-goal)

**QuickMD is free. Donations help pay for the qmd.app server - [Buy Me a Coffee or Ko-fi](#support-development).**

</div>

---

## Overview

**QuickMD** is a fast, elegant, fully native Markdown viewer for macOS. Double-click any `.md` file and instantly see beautifully rendered content. No Electron bloat, no loading screens—just pure native macOS performance.

Perfect for developers, writers, students, and anyone who works with Markdown daily. Think of it as the **Preview.app equivalent for Markdown files**.

## Features

### Blazing Fast
- A typical README opens in milliseconds, with no loading screen
- Native SwiftUI + AppKit app—lightweight, zero dependencies
- Huge documents (10,000+ lines) scroll smoothly, Table of Contents and search jumps land exactly, and QuickMD keeps your place through zoom, theme changes, resizes and auto-reload

### Fix It in Place
- **Source Edit (`⌥⌘E`)** — switch the window to the raw Markdown at the line you are reading, fix it, `⌘S`, `Esc`, and you are back in the rendered view at the same place. Select a word first and it is already selected in the source
- **Side by side (`⌥⇧⌘E`)** — the editor and the rendered document next to each other; the rendered side follows what you type, and only `⌘S` writes the file
- **Byte-faithful saves** — the file keeps its encoding (UTF-8, UTF-8 with BOM, UTF-16, Latin-1), line endings, permissions, Finder tags and symlinks; only what you typed changes
- **Nothing lost, nothing overwritten** — closing a tab, a window or the app with unsaved text always asks; if another app changes the file while you edit, QuickMD offers both versions instead of picking one
- **A real text editor underneath** — undo, system find and replace, indentation that follows the line, a light syntax tint from the same parser that renders the document
- Limits: files up to 2 MB are edited in place (larger ones open in your editor with `⌘E`), the syntax tint covers documents up to about 100 KB, read-only files are not edited, and a file with mixed line endings is saved with its dominant style
- Still a viewer first: no WYSIWYG, no formatting toolbar

### Works with Your Editor
- **Auto-reload** — the document refreshes the moment another app saves it. Turn on auto-save in VS Code, Cursor or Zed, or let an AI agent write the file, and QuickMD is a live preview
- **Reload (`⌘R`)** — re-read the file on demand, for the rare change auto-reload misses (network volumes, unusual save strategies)
- **Open in External Editor (`⌘E`)** — for longer writing sessions: hands the file to your editor (auto-detected, configurable in Settings). VS Code, BBEdit, TextMate and Nova open at the line you are reading

### Complete Markdown Support
- Headings (ATX `#`, setext and HTML `<h1>`–`<h6>`; also inside list items, quotes and alerts, where they are listed in the Table of Contents), bold, italic, strikethrough, horizontal rules
- Lists — nested, ordered, task lists (`- [ ]` / `- [x]`), definition lists (`Term` + `: definition`); code blocks and further paragraphs inside list items; lists, task items, code blocks and rules inside quotes and alerts
- Tables with column alignment (headerless `| | |` tables too), also inside quotes and alerts
- Code blocks (fenced, or indented by four spaces) with lightweight syntax highlighting for the language named after the fence (keywords, strings, comments, numbers, types; a block without one stays plain) and a copy button; a terminal session is copied as its commands, without prompts and output
- **GitHub-flavored alerts** — `[!NOTE]`, `[!TIP]`, `[!IMPORTANT]`, `[!WARNING]`, `[!CAUTION]` as native callouts in GitHub's palette
- **LaTeX math** — display (`$$...$$`) and inline (`$...$`) with TeX-quality rendering, also in tables, quotes, alerts, headings and footnotes; `align`, `cases`, colours and more, and a display formula too wide for the window breaks into lines
- **Mermaid diagrams** — flowcharts, sequence, pie, class diagrams and more; click any diagram or image for a window-filling preview (diagrams with pinch-to-zoom)
- **Inline SVG** — fenced ```svg blocks and `.svg` image links render natively (no web view), scale with the text and print as vectors
- Images — local files, remote URLs, embedded `data:` images, reference-style `![alt][ref]`, and HTML `<img>` tags with `width` (the logo/screenshot idiom of GitHub READMEs); a line of badges is a row of pictures, and an image that is a link opens it
- Links (inline, reference-style, autolinks), footnotes (`[^id]`, numbered as cited, linked both ways), nested blockquotes; `#heading` links jump within the document, using GitHub's heading ids
- **HTML inside Markdown** — `<b>`, `<strong>`, `<i>`, `<em>`, `<code>` and `<a href>` are drawn like their Markdown twins, `<kbd>` as a key in an outline, `<sub>` and `<sup>` as subscripts and superscripts (H₂O, x²); `align="center"`, `align="right"` and `<center>` line up paragraphs, pictures and headings; `<table>` is a table, also inside quotes and alerts; collapsible `<details>` sections, `<br>` breaks the line, comments are hidden
- YAML front matter as a table of its fields (title, tags, dates); anything more complex stays a code block
- Hebrew and Arabic paragraphs, headings and lists read from the right, in the window, print and PDF
- CommonMark soft breaks; Windows (CRLF) and legacy line endings; UTF-16 and Latin-1 files
- **TextBundles** (`.textbundle`) open like Markdown files, with their pictures; Source Edit fixes their text in place

### Navigation & Search
- Zoom the whole document (`⌘+` / `⌘-` / `⌘0`) — per window, everything scales; set the size every document opens at in Settings → Fonts
- Find in document (`⌘F`) with match count and per-word navigation; `H2O` finds H₂O too
- Word-level highlighting across all block types (text, code, tables, blockquotes)
- Table of Contents sidebar (`⌘⇧T`) — auto-generated from headings; right-click it to list every level or stop at H2, H3 or H4
- **Fold sections** — point at a heading and the chevron beside it hides everything under it; View → Fold All Sections / Unfold All Sections (`⌥⇧⌘←` / `⌥⇧⌘→`)
- **Back and Forward** (`⌘[` / `⌘]`) — after a jump from the Table of Contents, a heading link or a footnote, go back to where you were reading
- A document reopens where you stopped reading
- **Open Folder** (`⇧⌘O`) — the Documents sidebar lists the Markdown files and TextBundles of a folder, subfolders included, above your recent documents; a click opens the file in a tab
- Reading mode (`⌘⇧R`) — hides both sidebars and the hover buttons and centres the text in a comfortable column (720 pt at 100 %, growing with zoom); `Esc` brings everything back. Documents (`⌘⇧D`) and the Table of Contents (`⌘⇧T`) can be shown there too, and Settings → General can open every document in it
- **Select across the whole document** — drag through paragraphs, headings, lists, quotes, code and tables (a word, a cell or a range of cells), it scrolls for you, Shift-click to extend, `⌘A` / `⌘C` to copy clean text (table cells as tab-separated values, math as LaTeX). Every copy shows how many characters and words were copied; optional auto-copy of selections in Settings → General
- Copy entire document (`⌘⇧C`) or individual sections (hover heading → copy icon)
- Documents open as tabs of one window, or each in its own window (Settings → General)
- Export as PDF (`⌘⇧E`) — **vector text** (selectable, searchable) with **rendered Mermaid diagrams**, an outline of the headings, working web, mail and in-document links, optional page numbers and, if you like, the theme you read in — and Print (`⌘P`); both draw diagrams, syntax colours and formulas as in the window

### Custom Themes & Fonts
- 7 built-in themes: Auto, Solarized Light/Dark, Dracula, GitHub, Gruvbox Dark, Nord
- **User themes from disk** — drop a JSON file into `~/Library/Application Support/QuickMD/Themes/` (GitHub and Homebrew builds; the Mac App Store build keeps the same folder inside its container, `~/Library/Containers/pl.falami.studio.QuickMD/Data/`), or use the **Import Theme…** button in Settings. Live reload, no restart. See [docs/themes/](docs/themes/) for the schema and examples.
- **Custom font families** — pick any installed font for body text and another for code in Settings → Fonts (JetBrains Mono for code, a serif for reading…). Applies to the document, print and PDF. Themes can set their own with `bodyFontFamily` / `codeFontFamily`.
- **Spacing** — Comfortable (the default: more space between lines and list items) or Compact (the look of earlier versions), in Settings → Fonts; Print and PDF always use Compact
- Theme colours that could not be read on their background are adjusted just far enough to read, in built-in and custom themes
- Settings panel (`⌘,`) with color and font previews
- Dark mode follows the system, or pick a fixed theme; theme and fonts persist across restarts

### In Your Language
- The interface follows the language of your Mac: English, Spanish, French, Polish or Simplified Chinese. System Settings → General → Language & Region → Applications sets a language for QuickMD alone
- Corrections and new languages are welcome: see [Translations](#translations)

### Privacy Focused
- No analytics, no tracking
- Works completely offline (except for remote images and, in the GitHub and Homebrew version, update checks: on demand, or once a week if you say yes)
- Your files stay on your device
- Open source—see exactly what the code does

## Screenshots

<div align="center">
<table>
<tr>
<td><img src="QuickMD/Screenshots/screenshot-1.png" width="400" alt="Light Mode (GitHub theme)"></td>
<td><img src="QuickMD/Screenshots/screenshot-2.png" width="400" alt="Dark Mode (Dracula theme)"></td>
</tr>
<tr>
<td align="center"><em>Light Mode (GitHub theme)</em></td>
<td align="center"><em>Dark Mode (Dracula theme)</em></td>
</tr>
<tr>
<td><img src="QuickMD/Screenshots/screenshot-3.png" width="400" alt="GitHub-flavored alerts"></td>
<td><img src="QuickMD/Screenshots/screenshot-4.png" width="400" alt="Mermaid diagrams"></td>
</tr>
<tr>
<td align="center"><em>GitHub-flavored alerts</em></td>
<td align="center"><em>Mermaid diagrams, rendered natively</em></td>
</tr>
</table>
</div>

<details>
<summary><strong>More screenshots</strong></summary>

<div align="center">
<table>
<tr>
<td align="center"><img src="QuickMD/Screenshots/screenshot-5.png" width="400" alt="Diagrams in Dark Mode (Gruvbox theme)"></td>
<td align="center"><img src="QuickMD/Screenshots/screenshot-6.png" width="188" alt="Theme Picker"></td>
</tr>
<tr>
<td align="center"><em>Diagrams in Dark Mode</em></td>
<td align="center"><em>Theme Picker</em></td>
</tr>
<tr>
<td align="center"><img src="QuickMD/Screenshots/screenshot-7.png" width="400" alt="Table of Contents and search"></td>
<td align="center"><img src="QuickMD/Screenshots/screenshot-8.png" width="400" alt="Edit side by side"></td>
</tr>
<tr>
<td align="center"><em>Table of Contents and search</em></td>
<td align="center"><em>Edit side by side</em></td>
</tr>
</table>
</div>

</details>

## Installation

### Homebrew (Recommended)

```bash
brew install --cask b451c/quickmd/quickmd
```

Installed earlier with `brew tap` and `brew upgrade` now reports an "untrusted tap" (Homebrew 7)? Run `brew upgrade --cask b451c/quickmd/quickmd` once.

### Direct Download

Download the latest notarized `QuickMD-vX.Y.Z.zip` from [GitHub Releases](https://github.com/b451c/quickmd/releases/latest), unzip, and move QuickMD to Applications.

### Mac App Store

Get [QuickMD on the Mac App Store](https://apps.apple.com/app/quickmd/id6757681819). It is the same app as the GitHub and Homebrew versions; App Store updates arrive after Apple's review.

### Build from Source

Requires macOS 13.0 (Ventura) or later and Xcode 15+. See [Development](#development).

## Usage

### Set as Default Markdown Viewer

1. Right-click any `.md` file in Finder
2. Select **Get Info** (⌘I)
3. Under **Open with**, select **QuickMD**
4. Click **Change All...**

Now all your Markdown files will open instantly with QuickMD!

### Keyboard Shortcuts

| Shortcut | Action |
|----------|--------|
| `⌘O` | Open file |
| `⇧⌘O` | Open Folder |
| `⌘W` | Close tab (or window if last tab) |
| `⌘R` | Reload the document from disk |
| `⌥⌘E` | Edit the Markdown source in place / done editing |
| `⌥⇧⌘E` | Edit side by side with the rendered document |
| `⌘S` | Save (while editing the source) |
| `⌘E` | Open in External Editor (at the line you are reading, where supported) |
| `⌘F` | Find in document |
| `⌘G` / `⇧⌘G` | Next / previous match |
| `Esc` | Close the search bar or a preview, leave reading mode or Source Edit |
| `⌘A` / `⌘C` | Select the whole document / copy the selection |
| `⌘⇧C` | Copy Markdown source |
| `⌘[` / `⌘]` | Back / Forward after a jump |
| `⌥⇧⌘←` / `⌥⇧⌘→` | Fold / unfold all sections |
| `⌘⇧T` | Toggle Table of Contents |
| `⌘⇧D` | Toggle the Documents sidebar (open folder and recent documents) |
| `⌘⇧R` | Reading mode (distraction-free) |
| `⌃⇥` / `⌃⇧⇥` | Switch between tabs |
| `⌘⇧E` | Export as PDF |
| `⌘P` | Print |
| `⌘,` | Settings (general, themes, fonts and spacing, external editor) |
| `⌘+` / `⌘-` / `⌘0` | Zoom in / out / back to the default size |

## Under the Hood

- Swift 5.9, SwiftUI + AppKit, macOS 13.0+, Apple Silicon and Intel. Zero package dependencies: math rendering is vendored ([SwiftMath](https://github.com/mgriebling/SwiftMath)), [Mermaid.js](https://mermaid.js.org/) is bundled and runs offline
- Its own Markdown parser (block-level, with a YAML frontmatter and reference-link pre-pass) and a single inline scanner shared by parser and renderer
- Text is drawn by native `NSTextView`s hosted in a virtualized `NSTableView`; row heights are measured exactly, off the main thread, so scrolling and jumps stay exact on documents of any size
- A per-document file watcher (`DispatchSource`) drives auto-reload, including editors that save atomically
- One image loader and cache for local, remote and embedded images, on screen and in PDF
- Per-block **vector PDF export** — selectable text, embedded fonts, formulas as vector drawings, Mermaid diagrams as images, an outline and working links, multi-page pagination
- Source Edit writes the file in place (inode, permissions and extended attributes survive) and re-encodes exactly what it decoded; the unsaved-changes guard sits in front of the window's own delegate, so the system's document machinery is untouched
- The interface is localized with String Catalogs (English keys, one lookup); the tests check every shipped language for missing texts and plural forms
- The Mac App Store build runs in the App Sandbox (security-scoped bookmarks for the folders you allow or open and, read-only, for your recent documents); the GitHub and Homebrew build is Developer ID signed and notarized, not sandboxed
- 3,500+ unit tests; GitHub Actions builds every flavor on each push to main and each pull request

### Where Things Live

```
QuickMD/
├── QuickMD/                    # App sources
│   ├── MarkdownBlockParser, MarkdownRenderer, InlineSyntaxScanner   # parsing and inline rendering
│   ├── MarkdownView, Views/VirtualBlockList                         # document window and the virtualized list
│   ├── Views/                                                       # block views, sidebars, settings, hover buttons
│   ├── SourceEdit*, DocumentFile*, EditCloseGuard                   # Source Edit (session, editor, file format, close guard)
│   ├── MarkdownExport, ImageLoader, FileWatchManager, ...           # PDF/print, images, auto-reload
│   ├── L10n, Localizable.xcstrings, InfoPlist.xcstrings              # interface languages (String Catalogs)
│   ├── SwiftMath/                                                   # vendored math rendering
│   └── Resources/                                                   # bundled Mermaid.js + template, acknowledgements
├── AppIcon/                    # App icon sources (SVG)
├── QuickMDTests/               # Unit tests
└── CHANGELOG.md                # Version history
Translations/                   # Interface texts, one table per language
docs/themes/                    # Custom theme schema + starter themes
```

## Development

```bash
git clone https://github.com/b451c/quickmd.git
open quickmd/QuickMD/QuickMD.xcodeproj   # then ⌘R
```

### Building for Release

**GitHub version** (default — donation links, no Tip Jar):

```bash
xcodebuild -project QuickMD/QuickMD.xcodeproj -scheme QuickMD -configuration Release archive
```

Or simply build in Xcode with `⌘B`.

**App Store version** (Tip Jar IAP):

```bash
xcodebuild -project QuickMD/QuickMD.xcodeproj -scheme QuickMD -configuration Release \
  OTHER_SWIFT_FLAGS="-DAPPSTORE" archive
```

The `APPSTORE` flag enables Tip Jar IAP and the App Store rating prompt, and removes the GitHub-only update checker and donation links.

### Running Tests

```bash
xcodebuild -project QuickMD/QuickMD.xcodeproj -scheme QuickMD \
  -destination 'platform=macOS' test
```

CI runs the test suite plus Release builds of both flavors on every push and pull request to main.

## Support

### Get Help

- [Report a Bug](https://github.com/b451c/quickmd/issues)
- [Request a Feature](https://github.com/b451c/quickmd/issues)
- [Report a security problem privately](SECURITY.md)

### Support Development

QuickMD is **free and open source**. If you find it useful, consider supporting development.

Donations help pay for the qmd.app server - [see the goal on qmd.app](https://qmd.app/#support-goal).

[![Donation goal](https://qmd.app/api/donation-goal.svg)](https://qmd.app/#support-goal)


<a href="https://buymeacoffee.com/bsroczynskh" target="_blank"><img src="https://cdn.buymeacoffee.com/buttons/v2/default-yellow.png" alt="Buy Me A Coffee" style="height: 40px !important;width: 145px !important;" ></a>
<a href="https://ko-fi.com/quickmd" target="_blank"><img src="https://storage.ko-fi.com/cdn/kofi2.png?v=6" alt="Support on Ko-fi" style="height: 40px !important;width: 145px !important;" ></a>

## Roadmap

What has shipped, release by release, is in the [CHANGELOG](QuickMD/CHANGELOG.md). What is planned for the next version is listed in [this issue](https://github.com/b451c/quickmd/issues/76): comment there, or open a new issue if something is missing for you.

## Translations

QuickMD's interface follows the language of your Mac: English, Spanish, French, Polish or Simplified Chinese.

Spanish, French and Simplified Chinese are first editions. They were translated with Claude, follow the terms macOS itself uses, and have not been proofread by a native speaker yet. If a wording reads unnaturally, please suggest a better one in [#69](https://github.com/b451c/quickmd/issues/69).

简体中文界面为首个版本，由 Claude 协助翻译，尚未经母语者审校。如有不自然之处，欢迎在 [#69](https://github.com/b451c/quickmd/issues/69) 中提出建议。

La interfaz en español es una primera edición, traducida con Claude y todavía sin revisar por un hablante nativo. Si algo no suena natural, propón una alternativa en [#69](https://github.com/b451c/quickmd/issues/69).

L'interface en français est une première édition, traduite avec Claude et pas encore relue par un francophone. Si une formulation sonne faux, proposez-en une meilleure dans [#69](https://github.com/b451c/quickmd/issues/69).

Every text, its translation and the place where it appears is listed in one table per language: [Translations](Translations/README.md). A few corrections fit in a comment; for more, edit the table right on GitHub, or download it and send it back. New languages are welcome the same way.

## Contributing

Contributions are welcome! Please feel free to submit a Pull Request. Everyone who has contributed code or a report is credited in the [CHANGELOG](QuickMD/CHANGELOG.md).

1. Fork the repository
2. Create your feature branch (`git checkout -b feature/amazing-feature`)
3. Commit your changes (`git commit -m 'Add amazing feature'`)
4. Push to the branch (`git push origin feature/amazing-feature`)
5. Open a Pull Request

## License

This project is licensed under the **MIT License** - see the [LICENSE](LICENSE) file for details.

## Privacy

QuickMD respects your privacy. See the [Privacy Policy](PRIVACY.md) for details.

**TL;DR:** No data collection, no analytics, no tracking. Everything runs locally on your device.

---

<div align="center">

**Built with Swift and SwiftUI. No dependencies, no compromises.**

If QuickMD is useful to you, a star helps others find it.

</div>
