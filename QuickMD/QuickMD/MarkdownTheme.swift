import AppKit
import SwiftUI

// MARK: - Theme Name (built-in identifiers)

/// String identifiers for built-in themes. Custom themes use arbitrary names.
enum ThemeName {
    static let auto = "Auto"
    static let solarizedLight = "Solarized Light"
    static let solarizedDark = "Solarized Dark"
    static let dracula = "Dracula"
    static let github = "GitHub"
    static let gruvboxDark = "Gruvbox Dark"
    static let nord = "Nord"

    /// Display order for the built-in section of the picker
    static let allBuiltIn: [String] = [
        auto, solarizedLight, solarizedDark, dracula, github, gruvboxDark, nord
    ]

    /// What a theme is CALLED on screen. The names are stored ids (defaults,
    /// the custom-theme collision check, export) and names are never
    /// translated; only "Auto" is a word, so only its label is looked up,
    /// here, for every place that shows a theme's name.
    static func displayName(_ name: String) -> String {
        name == auto ? L10n.tr("Auto") : name
    }
}

// MARK: - Theme

/// Shared theme for consistent colors across all markdown views.
/// Use `MarkdownTheme.theme(named:colorScheme:)` to resolve by name (built-in or custom).
struct MarkdownTheme: Sendable, Identifiable {
    let name: String
    let isDark: Bool

    var id: String { name }

    // MARK: - Text Colors

    let textColor: Color
    let secondaryTextColor: Color
    let linkColor: Color
    let blockquoteColor: Color

    // MARK: - Background Colors

    let backgroundColor: Color
    let codeBackgroundColor: Color
    let headerBackgroundColor: Color

    // MARK: - Border Colors

    let borderColor: Color

    // MARK: - Syntax Highlighting Colors

    let keywordColor: Color
    let stringColor: Color
    let commentColor: Color
    let numberColor: Color
    let typeColor: Color
    let checkboxColor: Color

    // MARK: - Fonts

    /// Document font families (body / code). Built-in themes leave both nil
    /// (system fonts); custom themes may set them in their JSON. Views and
    /// export merge the user's Settings choice in via `resolvingFonts(defaults:)`.
    var fonts: DocumentFonts = .system

    // MARK: - Spacing

    /// How far apart the lines of body text are (`BodySpacing`): the user's
    /// Settings choice, set by `MarkdownView` (`withSpacing`), never by a
    /// theme's JSON. Every theme starts compact — the look of every release
    /// before the setting — and print and PDF stay compact (`ExportOptions`).
    var spacing: BodySpacing = .compact

    /// Copy of this theme with `spacing`.
    func withSpacing(_ spacing: BodySpacing) -> MarkdownTheme {
        var copy = self
        copy.spacing = spacing
        return copy
    }

    // MARK: - Factory

    /// Resolves a theme by name. Order: built-in → custom store → fallback (auto).
    /// Auto resolves to its light/dark variant based on `colorScheme`.
    static func theme(named name: String, colorScheme: ColorScheme) -> MarkdownTheme {
        if name == ThemeName.auto {
            return colorScheme == .dark ? _autoDark : _autoLight
        }
        if let builtIn = _builtInByName[name] {
            return builtIn
        }
        if let custom = CustomThemeStore.shared.theme(named: name) {
            return custom
        }
        return colorScheme == .dark ? _autoDark : _autoLight
    }

    /// The light/dark scheme a document window needs for the theme called
    /// `name`: nil for Auto and for a name that no longer resolves (both follow
    /// the system, exactly as `theme(named:colorScheme:)` does), otherwise the
    /// palette's own. The document background runs under the title bar, so the
    /// title, the window buttons, the tab bar and every control in the window
    /// must take the theme's side — with the system's, a light theme on a dark
    /// Mac drew a white title and dark window buttons on a light background
    /// (and the reverse).
    static func windowColorScheme(forThemeNamed name: String) -> ColorScheme? {
        guard name != ThemeName.auto else { return nil }
        guard let resolved = _builtInByName[name] ?? CustomThemeStore.shared.theme(named: name) else { return nil }
        return resolved.isDark ? .dark : .light
    }

    /// The Auto palette for a color scheme, system fonts — the neutral baseline
    /// (unit tests, and the palette half of `exportTheme(for:)`).
    static func cached(for colorScheme: ColorScheme) -> MarkdownTheme {
        theme(named: ThemeName.auto, colorScheme: colorScheme)
    }

    /// The standard print / PDF theme: the Auto palette for the given scheme
    /// (white-page safe) plus the user's Settings fonts, never a theme's own
    /// fonts. Export as PDF in the window's theme does not come through here
    /// (`ExportOptions.documentTheme`).
    static func exportTheme(for colorScheme: ColorScheme) -> MarkdownTheme {
        cached(for: colorScheme).resolvingFonts(defaults: .fromUserDefaults())
    }

    /// Copy of this theme with the font families it leaves unset filled from
    /// `defaults` (the user's Settings choice) — theme-specific fonts win.
    func resolvingFonts(defaults: DocumentFonts) -> MarkdownTheme {
        var copy = self
        copy.fonts = fonts.resolving(defaults: defaults)
        return copy
    }

    /// All built-in themes for picker display (Auto resolved to light variant for preview).
    static var allBuiltInThemes: [MarkdownTheme] {
        [_autoLight, _solarizedLight, _solarizedDark, _dracula, _github, _gruvboxDark, _nord]
    }

    private static let _builtInByName: [String: MarkdownTheme] = [
        ThemeName.solarizedLight: _solarizedLight,
        ThemeName.solarizedDark: _solarizedDark,
        ThemeName.dracula: _dracula,
        ThemeName.github: _github,
        ThemeName.gruvboxDark: _gruvboxDark,
        ThemeName.nord: _nord,
    ]

    // MARK: - Static Theme Instances

    // Every text role reads on each ground it is drawn on, as hand-picked
    // values: the floor never runs for a built-in palette (`ReadableRoles`,
    // pinned). Where a palette's published colour did not read (audit of
    // 2026-11-27), the palette's own published tone that does (Gruvbox's
    // fg3, GitHub's gray-6), else the same hue with only its lightness moved
    // (Nord's muted roles, Dracula's comment, the system blue of Auto, the
    // checked box of Auto light and Solarized Light on the alert tints);
    // Solarized Dark's body is its own base1. No text role is a system
    // colour (Auto dark's muted grey was `.gray`, the OS's systemGray:
    // #98989D on macOS 27 read 4.40 : 1 on the header band, an older
    // #8E8E93 would read 4.17 on the code box): what reads cannot change
    // with the OS. The quote colour draws the bars only and is left as the
    // palette has it.

    private static let _autoLight = MarkdownTheme(
        name: ThemeName.auto,
        isDark: false,
        textColor: .black,
        secondaryTextColor: Color(white: 0.4),
        linkColor: Color(hex: "0066C3"),
        blockquoteColor: .gray,
        backgroundColor: Color(white: 0.98),
        codeBackgroundColor: Color(white: 0.95),
        headerBackgroundColor: Color(white: 0.9),
        borderColor: Color.gray.opacity(0.3),
        keywordColor: Color(red: 0.6, green: 0.1, blue: 0.6),
        stringColor: Color(red: 0.6, green: 0.3, blue: 0.1),
        commentColor: Color(white: 0.4),
        numberColor: Color(hex: "317D31"),
        typeColor: Color(red: 0.1, green: 0.4, blue: 0.6),
        checkboxColor: Color(hex: "00A03C")
    )

    private static let _autoDark = MarkdownTheme(
        name: ThemeName.auto,
        isDark: true,
        textColor: .white,
        secondaryTextColor: Color(hex: "9A9A9F"),
        linkColor: Color(hex: "3A9EFF"),
        blockquoteColor: .gray,
        backgroundColor: Color(white: 0.12),
        codeBackgroundColor: Color(white: 0.18),
        headerBackgroundColor: Color(white: 0.2),
        borderColor: Color.gray.opacity(0.5),
        keywordColor: Color(hex: "D46ED4"),
        stringColor: Color(red: 0.8, green: 0.6, blue: 0.4),
        commentColor: Color(hex: "98989D"),
        numberColor: Color(red: 0.6, green: 0.8, blue: 0.6),
        typeColor: Color(red: 0.5, green: 0.8, blue: 0.9),
        checkboxColor: .green
    )

    // Solarized Light — cream background (#FDF6E3), dark blue-gray text
    private static let _solarizedLight = MarkdownTheme(
        name: ThemeName.solarizedLight,
        isDark: false,
        textColor: Color(hex: "516C75"),
        secondaryTextColor: Color(hex: "5E6B6B"),
        linkColor: Color(hex: "006DAD"),
        blockquoteColor: Color(hex: "93A1A1"),
        backgroundColor: Color(hex: "FDF6E3"),
        codeBackgroundColor: Color(hex: "EEE8D5"),
        headerBackgroundColor: Color(hex: "EEE8D5"),
        borderColor: Color(hex: "93A1A1").opacity(0.3),
        keywordColor: Color(hex: "606F00"),
        stringColor: Color(hex: "00756E"),
        commentColor: Color(hex: "5E6B6B"),
        numberColor: Color(hex: "C22374"),
        typeColor: Color(hex: "846300"),
        checkboxColor: Color(hex: "7D9000")
    )

    // Solarized Dark — dark blue background (#002B36), light text
    private static let _solarizedDark = MarkdownTheme(
        name: ThemeName.solarizedDark,
        isDark: true,
        textColor: Color(hex: "93A1A1"),
        secondaryTextColor: Color(hex: "869DA4"),
        linkColor: Color(hex: "3E9FE7"),
        blockquoteColor: Color(hex: "586E75"),
        backgroundColor: Color(hex: "002B36"),
        codeBackgroundColor: Color(hex: "073642"),
        headerBackgroundColor: Color(hex: "073642"),
        borderColor: Color(hex: "586E75").opacity(0.5),
        keywordColor: Color(hex: "8DA218"),
        stringColor: Color(hex: "35A99F"),
        commentColor: Color(hex: "869DA4"),
        numberColor: Color(hex: "FD5FA4"),
        typeColor: Color(hex: "BE9218"),
        checkboxColor: Color(hex: "859900")
    )

    // Dracula — purple-tinted dark background (#282A36), pastel syntax colors
    private static let _dracula = MarkdownTheme(
        name: ThemeName.dracula,
        isDark: true,
        textColor: Color(hex: "F8F8F2"),
        secondaryTextColor: Color(hex: "A3B6EC"),
        linkColor: Color(hex: "8BE9FD"),
        blockquoteColor: Color(hex: "6272A4"),
        backgroundColor: Color(hex: "282A36"),
        codeBackgroundColor: Color(hex: "44475A"),
        headerBackgroundColor: Color(hex: "44475A"),
        borderColor: Color(hex: "6272A4").opacity(0.5),
        keywordColor: Color(hex: "FF94CF"),
        stringColor: Color(hex: "F1FA8C"),
        commentColor: Color(hex: "A3B6EC"),
        numberColor: Color(hex: "C9A6FF"),
        typeColor: Color(hex: "8BE9FD"),
        checkboxColor: Color(hex: "50FA7B")
    )

    // GitHub — clean white background, blue links, familiar GitHub style
    private static let _github = MarkdownTheme(
        name: ThemeName.github,
        isDark: false,
        textColor: Color(hex: "24292F"),
        secondaryTextColor: Color(hex: "57606A"),
        linkColor: Color(hex: "0969DA"),
        blockquoteColor: Color(hex: "57606A"),
        backgroundColor: .white,
        codeBackgroundColor: Color(hex: "F6F8FA"),
        headerBackgroundColor: Color(hex: "F6F8FA"),
        borderColor: Color(hex: "D0D7DE"),
        keywordColor: Color(hex: "CF222E"),
        stringColor: Color(hex: "0A3069"),
        commentColor: Color(hex: "57606A"),
        numberColor: Color(hex: "0550AE"),
        typeColor: Color(hex: "8250DF"),
        checkboxColor: Color(hex: "1A7F37")
    )

    // Gruvbox Dark — warm earthy tones (#282828), retro feel
    private static let _gruvboxDark = MarkdownTheme(
        name: ThemeName.gruvboxDark,
        isDark: true,
        textColor: Color(hex: "EBDBB2"),
        secondaryTextColor: Color(hex: "BDAE93"),
        linkColor: Color(hex: "87AA9D"),
        blockquoteColor: Color(hex: "A89984"),
        backgroundColor: Color(hex: "282828"),
        codeBackgroundColor: Color(hex: "3C3836"),
        headerBackgroundColor: Color(hex: "3C3836"),
        borderColor: Color(hex: "504945").opacity(0.7),
        keywordColor: Color(hex: "FF7A65"),
        stringColor: Color(hex: "B8BB26"),
        commentColor: Color(hex: "BDAE93"),
        numberColor: Color(hex: "DA8CA1"),
        typeColor: Color(hex: "FABD2F"),
        checkboxColor: Color(hex: "B8BB26")
    )

    // Nord — arctic blue palette (#2E3440), cool and calming
    private static let _nord = MarkdownTheme(
        name: ThemeName.nord,
        isDark: true,
        textColor: Color(hex: "D8DEE9"),
        secondaryTextColor: Color(hex: "A3AFC5"),
        linkColor: Color(hex: "88C0D0"),
        blockquoteColor: Color(hex: "4C566A"),
        backgroundColor: Color(hex: "2E3440"),
        codeBackgroundColor: Color(hex: "3B4252"),
        headerBackgroundColor: Color(hex: "3B4252"),
        borderColor: Color(hex: "4C566A").opacity(0.5),
        keywordColor: Color(hex: "91B2D2"),
        stringColor: Color(hex: "A3BE8C"),
        commentColor: Color(hex: "A0AFCB"),
        numberColor: Color(hex: "CAA3C2"),
        typeColor: Color(hex: "8FBCBB"),
        checkboxColor: Color(hex: "A3BE8C")
    )

    // MARK: - Regex Patterns (shared constants)

    /// Matches table separator row: |---|---|---| or variants with alignment colons
    /// Examples: |:---|:---:|---:|, |---|---|
    static let tableSeparatorPattern = #"^\|?[ \t]*:?-+:?[ \t]*(\|[ \t]*:?-+:?[ \t]*)*\|?[ \t]*$"#

    /// Matches ATX-style headers: # H1, ## H2, ... ###### H6
    /// Captures: (1) hash marks, (2) header text
    static let headerPattern = #"^(#{1,6})[ \t]+(.*)$"#

    // MARK: - Escape Characters

    /// Characters that can be escaped with backslash in markdown
    /// Example: \* renders as literal asterisk instead of italic marker.
    /// CommonMark's full list — every ASCII punctuation character (`\&amp;`
    /// shows "&amp;", `\<` shows "<", `\$5` shows "$5", as on GitHub). An
    /// escaped `$` never opens or closes a formula: formulas are decided on
    /// the source, where the escape is still there
    /// (`InlineMathSegmenter.formulas`, which uses the same set).
    static let escapableChars: Set<Character> = [
        "!", "\"", "#", "$", "%", "&", "'", "(", ")", "*", "+", ",", "-", ".", "/", ":", ";", "<", "=", ">",
        "?", "@", "[", "\\", "]", "^", "_", "`", "{", "|", "}", "~",
    ]

    // MARK: - Reference Link Definitions

    /// Matches reference link definitions: [id]: url or [id]: <url> with optional title
    /// Captures: (1) reference ID, (2) URL
    /// The label: no unescaped bracket, backslash escapes kept as written
    /// (`[a\]b]:` defines `a\]b`, `[a[b]:` is text — CommonMark, GitHub).
    static let referenceLinkDefinitionPattern = #"^[ \t]*\[((?:[^\[\]\\]|\\.)+)\]:[ \t]+<?([^\s>]+)>?"#

    /// Matches footnote definitions: [^id]: text
    /// Captures: (1) footnote ID, (2) content
    /// The label is cmark-gfm's: one or more characters but `]`, spaces,
    /// tabs and line breaks (`[^ m]: url` is a LINK definition on GitHub);
    /// the text may follow the colon directly, or be empty.
    static let footnoteDefinitionPattern = #"^[ \t]*\[\^([^\] \t\r\n]+)\]:[ \t]*(.*)"#

    // Setext underlines (`===`, `---`, since 1.17 also `-` and `--`) are read
    // by one byte scan, `MarkdownBlockParser.SetextUnderline` (v1.17).
}

// MARK: - Readable roles (v1.17)

/// A theme's colour roles as they must be drawn to read: every role that
/// draws TEXT at WCAG AA (4.5 : 1) on each ground it is drawn on, the
/// checked box glyph at 3 : 1 (WCAG's non-text contrast).
///
/// A role's uses grew over the releases while its colour stayed the one a
/// palette chose for muted chrome: the secondary colour draws the whole
/// footnotes list, done task items, captions, image placeholders, the code
/// label and front-matter keys (audit of 2026-11-27: Nord's #4C566A read at
/// 1.69 : 1 on its page, Solarized Light's body text at 4.13). One rule
/// for "a colour that does not read on its ground", the one a formula's
/// author colours follow (`MathColorRule.adjusted`):
/// the colour keeps its hue and only its OKLCH lightness moves,
/// exactly as far as the ground needs; a colour that reads is drawn as
/// written.
///
/// The grounds are the ones the views paint (`grounds(of:in:)`), the
/// role's PRIMARY ground first: the page for the text roles, the code box
/// for the token colours. The primary ground wins; another ground is
/// served only by a move that keeps every ground the colour reads on
/// reading (a light theme's dark code box never drags its body text off
/// the page). The quote colour is not a role here: it draws the quote bars
/// (decorative, left as written) and Source Edit's tint, which the editor
/// makes readable itself.
enum ReadableRoles {
    /// The roles a reader reads (and the checked box, which shows a state).
    enum Role: CaseIterable {
        case text, secondaryText, link, keyword, string, comment, number, type, checkbox
    }

    /// What `role` must reach on each of its grounds.
    static func minimumContrast(of role: Role) -> CGFloat {
        role == .checkbox ? 3 : MathColorRule.minimumContrast
    }

    /// What `role` is drawn on in `theme`, its primary ground first:
    /// - text: paragraphs, headings, quotes, table cells (page), code blocks
    ///   and inline code (code background), header cells (band), alert
    ///   bodies (each kind's tint);
    /// - secondary text: footnotes, done items, captions, keys, rules, the
    ///   fold arrow (page); the code label, image placeholders, the folded
    ///   hint (code background); an image placeholder in a header cell
    ///   (band); done items, placeholders and rules inside an alert (tints,
    ///   1.17: lists in alerts);
    /// - link: the page, a linked `code` chip (code background), the header
    ///   band, the alert tints;
    /// - the five token colours: the code background only (Source Edit's
    ///   heading tint is the keyword colour on the page, floored by the
    ///   editor itself, `SourceEditorController.Style.tintColors`);
    /// - the checked box: the page, the alert tints (task lists in alerts,
    ///   1.17).
    /// A quote paints no ground of its own (its lists, code and headings sit
    /// on the page or the code box); the footnotes list is on the page.
    static func grounds(of role: Role, in theme: MarkdownTheme) -> [NSColor] {
        let page = MathGround.page(theme)
        let code = MathGround.composite(NSColor(theme.codeBackgroundColor), over: page)
        let header = MathGround.tableHeader(theme)
        let alerts = AlertKind.allCases.map { MathGround.alert($0, theme: theme) }
        switch role {
        case .text, .secondaryText, .link: return [page, code, header] + alerts
        case .keyword, .string, .comment, .number, .type: return [code]
        case .checkbox: return [page] + alerts
        }
    }

    static func color(of role: Role, in theme: MarkdownTheme) -> Color {
        switch role {
        case .text: return theme.textColor
        case .secondaryText: return theme.secondaryTextColor
        case .link: return theme.linkColor
        case .keyword: return theme.keywordColor
        case .string: return theme.stringColor
        case .comment: return theme.commentColor
        case .number: return theme.numberColor
        case .type: return theme.typeColor
        case .checkbox: return theme.checkboxColor
        }
    }

    /// `color` as it must be drawn to reach `minimum` on `grounds`, the
    /// first of them its PRIMARY ground: the very object when it reads on
    /// all of them. Else, in order:
    /// 1. the primary ground wins: a colour that does not read there is
    ///    moved until it does (`move`), whatever that costs elsewhere;
    /// 2. each other ground it does not read on, in turn, by a move from the
    ///    colour as it now is — KEPT only if every ground the colour reads on
    ///    still reads after it (the primary first), and never to less
    ///    contrast on the primary when that one cannot read at all. A ground
    ///    that cannot be served without failing another stays as the colour
    ///    reads there (a light theme's dark code box: the body text stays as
    ///    it reads on the page).
    /// So a colour that reads on its primary ground never ends below the
    /// floor on a ground it read on as written.
    static func floored(_ color: NSColor, on grounds: [NSColor],
                        minimum: CGFloat = MathColorRule.minimumContrast) -> NSColor {
        guard let primary = grounds.first else { return color }
        func ratio(_ drawn: NSColor, _ ground: NSColor) -> CGFloat? { MathColorRule.contrast(drawn, on: ground) }
        // A colour or ground with no sRGB value (a pattern) is left alone, as it reads.
        func reads(_ drawn: NSColor, _ ground: NSColor) -> Bool { (ratio(drawn, ground) ?? .infinity) >= minimum }
        var drawn = color
        if let moved = move(drawn, toward: primary, minimum: minimum) { drawn = moved }
        for ground in grounds.dropFirst() where !reads(drawn, ground) {
            guard let moved = move(drawn, toward: ground, minimum: minimum) else { continue }
            let keepsReading = grounds.allSatisfy { !reads(drawn, $0) || reads(moved, $0) }
            let primaryNoWorse = reads(drawn, primary) || (ratio(moved, primary) ?? 0) >= (ratio(drawn, primary) ?? 0)
            if keepsReading && primaryNoWorse { drawn = moved }
        }
        return drawn
    }

    /// `color` moved just far enough to read at `minimum` on `ground`; nil
    /// when it reads there already or no move gives it more contrast there.
    /// A translucent colour (a theme file may say `#RRGGBBAA`) whose opaque
    /// self reads there keeps its own sRGB and only gains alpha, exactly as
    /// far as needed: its COMPOSITED colour reaches the floor, so a muted
    /// translucent grey never ends brighter than the text it was muted
    /// against. Any other colour keeps its hue and moves its OKLCH
    /// lightness (`MathColorRule.adjusted`, which draws it opaque).
    private static func move(_ color: NSColor, toward ground: NSColor, minimum: CGFloat) -> NSColor? {
        guard let ratio = MathColorRule.contrast(color, on: ground), ratio < minimum,
              let srgb = color.usingColorSpace(.sRGB), let back = ground.usingColorSpace(.sRGB) else { return nil }
        func reaches(_ candidate: NSColor) -> Bool { (MathColorRule.contrast(candidate, on: back) ?? 0) >= minimum }
        if srgb.alphaComponent < 1, reaches(srgb.withAlphaComponent(1)) {
            var fails = srgb.alphaComponent, holds: CGFloat = 1
            for _ in 0..<MathColorRule.lightnessBisections {
                let middle = (fails + holds) / 2
                if reaches(srgb.withAlphaComponent(middle)) { holds = middle } else { fails = middle }
            }
            return srgb.withAlphaComponent(holds)
        }
        let groundIsDark = (MathColorRule.contrast(.white, on: back) ?? 0)
            > (MathColorRule.contrast(.black, on: back) ?? 0)
        let made = MathColorRule.adjusted(srgb, on: back, lighter: groundIsDark, target: minimum)
        return (MathColorRule.contrast(made, on: back) ?? 0) > ratio ? made : nil
    }

    #if DEBUG
    /// Tests: how many themes `readable` resolved ON THE CALLING THREAD (it
    /// runs once per theme load, never per block or per draw). Per thread:
    /// a custom theme may load off the main thread (`CustomThemeStore`'s
    /// first use from a background `theme(named:)`), and a test reads the
    /// count of its own loads only.
    static var resolutionsForTesting: Int {
        Thread.current.threadDictionary[resolutionsKey] as? Int ?? 0
    }
    private static let resolutionsKey = "QuickMD.ReadableRoles.resolutions"
    #endif

    /// `theme` with every role that does not read moved until it does
    /// (`floored`); a role that reads comes back as the very `Color` it was,
    /// and every other field — the grounds, the border, the quote colour,
    /// the fonts, the name — as it is.
    static func readable(_ theme: MarkdownTheme) -> MarkdownTheme {
        #if DEBUG
        Thread.current.threadDictionary[resolutionsKey] = resolutionsForTesting + 1
        #endif
        func resolved(_ role: Role) -> Color {
            let written = color(of: role, in: theme)
            let ns = NSColor(written)
            let drawn = floored(ns, on: grounds(of: role, in: theme), minimum: minimumContrast(of: role))
            return drawn === ns ? written : Color(nsColor: drawn)
        }
        return MarkdownTheme(
            name: theme.name,
            isDark: theme.isDark,
            textColor: resolved(.text),
            secondaryTextColor: resolved(.secondaryText),
            linkColor: resolved(.link),
            blockquoteColor: theme.blockquoteColor,
            backgroundColor: theme.backgroundColor,
            codeBackgroundColor: theme.codeBackgroundColor,
            headerBackgroundColor: theme.headerBackgroundColor,
            borderColor: theme.borderColor,
            keywordColor: resolved(.keyword),
            stringColor: resolved(.string),
            commentColor: resolved(.comment),
            numberColor: resolved(.number),
            typeColor: resolved(.type),
            checkboxColor: resolved(.checkbox),
            fonts: theme.fonts
        )
    }
}

// MARK: - Color Hex Extension

extension Color {
    /// Initialize Color from a hex string. Supports 6-char (RRGGBB) and 8-char (RRGGBBAA) hex,
    /// with or without leading "#". Invalid input falls back to black.
    init(hex: String) {
        let trimmed = hex.trimmingCharacters(in: CharacterSet(charactersIn: "#").union(.whitespaces))
        var rgb: UInt64 = 0
        let scanned = Scanner(string: trimmed).scanHexInt64(&rgb)
        guard scanned, trimmed.count == 6 || trimmed.count == 8 else {
            self.init(red: 0, green: 0, blue: 0)
            return
        }
        if trimmed.count == 8 {
            self.init(
                .sRGB,
                red: Double((rgb >> 24) & 0xFF) / 255.0,
                green: Double((rgb >> 16) & 0xFF) / 255.0,
                blue: Double((rgb >> 8) & 0xFF) / 255.0,
                opacity: Double(rgb & 0xFF) / 255.0
            )
        } else {
            self.init(
                .sRGB,
                red: Double((rgb >> 16) & 0xFF) / 255.0,
                green: Double((rgb >> 8) & 0xFF) / 255.0,
                blue: Double(rgb & 0xFF) / 255.0,
                opacity: 1.0
            )
        }
    }
}
