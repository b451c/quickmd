import SwiftUI
import AppKit

// MARK: - Export options (v1.17, T3)
//
// ONE value says how a Print or an Export as PDF looks. It is built once per
// command (`PDFExportManager.exportToPDF`, `PrintManager.printDocument`),
// travels with the prepared document (`PrintableDocument.options`) and is the
// only source of the theme, the fonts and every colour the page generator and
// the printable views use (MarkdownExport.swift). Print, and Export as PDF by
// default, draw the light print look of 1.0–1.16 (`standard`), byte for byte;
// Export as PDF can draw the theme the window shows instead (`documentTheme`).
// Here rather than in MarkdownExport.swift so the tests compile it: the export
// file stays out of the test target by design (pattern: `PrintableTableTests`).

struct ExportOptions {
    /// The parse's and every printable view's theme: the run colours the
    /// renderer stamps (text, links, inline code, task boxes, footnotes,
    /// rules, front-matter keys) and the fonts. Zoom is never part of it:
    /// print and PDF are always at 1.0 (constraints "Default zoom"), and
    /// neither is the window's line spacing: always compact (`init`).
    let theme: MarkdownTheme
    /// The colours the printable views and the page loop draw themselves.
    let palette: PrintPalette
    /// Page numbers in the bottom margin (`PageNumbers`): off unless the
    /// reader asks; never in Print.
    var pageNumbers = false
    /// The PDF outline from the headings (`PDFOutlinePlan`): always in
    /// Export as PDF (O6), never in Print.
    var outline = false
    /// The PDF's title (its info dictionary): the document's name in Export
    /// as PDF; none in Print.
    var title: String?
    /// Links that work in the PDF (`PrintedLinks`: web and mail links open,
    /// in-document links jump): always in Export as PDF, never in Print.
    var links = false

    /// Mermaid's theme and the side every dynamic colour resolves on.
    var isDark: Bool { theme.isDark }

    /// `theme` COMPACT whatever spacing it came with (Settings ▸ Spacing,
    /// `BodySpacing`): print and PDF keep the pages of every release before
    /// the setting — their `Text` draws neither the line height nor the
    /// raised runs, and print measures hanging paragraphs with their style
    /// (`PrintedText.measured`), so the window's would only move the cuts.
    /// The ONE place that decides it: every look is built here.
    init(theme: MarkdownTheme, palette: PrintPalette) {
        self.theme = theme.withSpacing(.compact)
        self.palette = palette
    }

    /// What the block views are rendered under (`ImageRenderer` uses the
    /// DEFAULT environment, which is light whatever the app's appearance:
    /// the Auto palettes' system colours resolve on this side only when the
    /// views are told).
    var colorScheme: ColorScheme { isDark ? .dark : .light }

    /// Print, and Export as PDF unless the reader asks for the theme: the
    /// Auto light palette with the Settings fonts (`exportTheme(for: .light)`
    /// when `fonts` are the stored ones) and the print colours of 1.0–1.16
    /// (`PrintPalette.standard`). The palette needs no floor of its own on
    /// paper: its every role reads on white and on the code box as written
    /// (1.17, `ReadableRolesTests`).
    static func standard(fonts: DocumentFonts = .fromUserDefaults()) -> ExportOptions {
        let theme = MarkdownTheme.cached(for: .light).resolvingFonts(defaults: fonts)
        return ExportOptions(theme: theme, palette: .standard(theme: theme))
    }

    /// Export as PDF in `theme` — the window's, colours and fonts as the
    /// window resolved them (`MarkdownView`'s theme, Settings fonts merged).
    static func documentTheme(_ theme: MarkdownTheme) -> ExportOptions {
        ExportOptions(theme: theme, palette: .themed(theme))
    }

    /// Export as PDF: the window's theme when the reader asked for it and the
    /// window could say which (it may have closed while the save panel was
    /// up and never told), the standard look otherwise; the outline always
    /// (it costs the reader nothing and stays hidden until the viewer's
    /// sidebar is opened); page numbers when asked; `title` as the PDF's.
    static func forExport(usesCurrentTheme: Bool, windowTheme: MarkdownTheme?, pageNumbers: Bool = false,
                          title: String? = nil) -> ExportOptions {
        var options: ExportOptions
        if usesCurrentTheme, let windowTheme {
            options = .documentTheme(windowTheme)
        } else {
            options = .standard()
        }
        options.outline = true
        options.links = true
        options.pageNumbers = pageNumbers
        options.title = title
        return options
    }

    /// The save panel's "Use the current theme" box, as the reader last
    /// SAVED it (`ExportPanelChoices`): a Bool in the defaults, off by
    /// default (`-exportPDFUsesCurrentTheme YES` on the command line, the
    /// argument domain, wins for a run).
    static let usesCurrentThemeKey = "exportPDFUsesCurrentTheme"

    static func usesCurrentTheme(in defaults: UserDefaults = .standard) -> Bool {
        defaults.bool(forKey: usesCurrentThemeKey)
    }

    /// The PDF's title (its info dictionary, shown by browser viewers in the
    /// tab): the name the reader gave the PDF in the save panel — the saved
    /// file's name without ".pdf". Never a path, never the SOURCE file's
    /// name (`salary-draft.md` saved as `Plan.pdf` says "Plan"; owner's rule,
    /// T3c review C2). CoreGraphics adds only its Producer (the macOS
    /// version) and the dates; no Author, no Creator.
    static func title(forSavedFile url: URL) -> String {
        url.pathExtension.lowercased() == "pdf" ? url.deletingPathExtension().lastPathComponent
            : url.lastPathComponent
    }

    /// The save panel's "Page numbers" box, as the reader last SAVED it
    /// (`ExportPanelChoices`), like `usesCurrentThemeKey`. Off by default.
    static let pageNumbersKey = "exportPDFPageNumbers"

    static func pageNumbers(in defaults: UserDefaults = .standard) -> Bool {
        defaults.bool(forKey: pageNumbersKey)
    }
}

// MARK: - Same preparation

// Export as PDF prepares its document while the save panel is up, from the
// options at the command; the reader may change them in the panel (a box),
// or the window's theme may change meanwhile. What a preparation makes
// depends on the THEME only — the parse stamps its colours and fonts, the
// diagrams render on its side — while the palette, page numbers, outline and
// title are applied when the pages are drawn. So Save always draws in the
// options at Save (never the early look), and prepares again only when their
// theme differs (`PrintPreparation.exportPreparation`).
extension ExportOptions {
    /// Would `other` prepare the same document: the same theme, every stored
    /// value of it (`MarkdownTheme.drawsLike`).
    func preparesLike(_ other: ExportOptions) -> Bool {
        theme.drawsLike(other.theme)
    }
}

extension MarkdownTheme {
    /// Every stored value of the theme, compared (`ExportOptions.preparesLike`;
    /// a test counts them, so a new one cannot be missed). Not `Equatable`:
    /// SwiftUI compares the views' inputs, and the theme stays out of that.
    func drawsLike(_ other: MarkdownTheme) -> Bool {
        name == other.name && isDark == other.isDark && fonts == other.fonts && spacing == other.spacing
            && textColor == other.textColor && secondaryTextColor == other.secondaryTextColor
            && linkColor == other.linkColor && blockquoteColor == other.blockquoteColor
            && backgroundColor == other.backgroundColor && codeBackgroundColor == other.codeBackgroundColor
            && headerBackgroundColor == other.headerBackgroundColor && borderColor == other.borderColor
            && keywordColor == other.keywordColor && stringColor == other.stringColor
            && commentColor == other.commentColor && numberColor == other.numberColor
            && typeColor == other.typeColor && checkboxColor == other.checkboxColor
    }
}

/// Tests compare a written look with the one asked for, role by role.
extension PrintPalette: Equatable {}

// MARK: - The page generator's decisions

// `PDFExportManager.generateMultiPagePDF` and `PrintManager` (MarkdownExport.swift,
// outside the test target) take these instead of deciding themselves, so a
// wrong call there is one `ExportOptionsTests` sees: the scan requires these
// call sites and forbids the raw ones (`testThePrintPathTakesItsDecisionsFromTheOptions`).
extension ExportOptions {

    /// Print's look, decided here and nowhere else (`PrintPreparation.preparePrint`
    /// builds it once per ⌘P): always the standard one, whatever the window
    /// shows — no theme, no page numbers, no outline.
    static func forPrint(fonts: DocumentFonts = .fromUserDefaults()) -> ExportOptions {
        .standard(fonts: fonts)
    }

    /// A printable block as BOTH passes of the page generator take it — the
    /// measuring one and the drawing one: at `width`, its own height, under
    /// the options' colour scheme. One function for both, so they cannot
    /// differ (`ImageRenderer` starts from a light environment: a pass
    /// without the scheme drew an Auto-dark export's system colours light).
    func printedBlock<Content: View>(_ content: Content, width: CGFloat) -> some View {
        content
            .frame(width: width)
            .fixedSize(horizontal: false, vertical: true)
            .environment(\.colorScheme, colorScheme)
    }

    /// Begins a PDF page and paints it (`PrintPalette.fillPage`): the
    /// generator begins its pages only here, so no page can miss its colour
    /// (a dark export with white margins, or white behind clear blocks).
    func beginPage(_ context: CGContext, mediaBox: CGRect) {
        context.beginPDFPage(nil)
        palette.fillPage(context, mediaBox: mediaBox)
    }
}

// MARK: - Print palette

/// Every colour print draws itself, by ROLE — never a literal at a drawing
/// site (`ExportOptionsTests` scans the print files for one). Two sources:
/// `standard`, the light print look of 1.0–1.16 kept value for value so the
/// default export stays byte for byte what it was; `themed`, the theme's own
/// roles as the screen uses them. Colours the renderer stamps on runs are not
/// here: they come from `ExportOptions.theme`.
struct PrintPalette {
    /// The page, margins included (the whole media box).
    let page: Color
    /// Behind every block. White in the standard look (on a white page);
    /// clear in a theme, so no block paints a band over the page.
    let blockBackground: Color
    /// Text without a colour of its own (a `Text` modifier: formula
    /// sources, summaries, the fallback for runs the renderer left bare).
    let text: Color
    /// Code-block language label, image placeholder and caption.
    let secondaryText: Color
    /// Code box, image placeholder box.
    let codeBackground: Color
    /// Code text (T3e adds the token colours on top, from the theme).
    let codeText: Color
    /// A quote's level bars, its body's fallback text and its box.
    let quoteBar: Color
    let quoteText: Color
    let quoteBackground: Color
    /// A quote prints in print's own box, in `quoteBackground` (the standard
    /// look of 1.0–1.16), or — false — as the window draws it: its bars
    /// only, the window's indent and padding (`BlockLayout.Quote`). Print's
    /// box lowered a themed quote's contrast (review of T3b: Solarized text
    /// on the code background 3.64, links 3.00), and "as in the window" is
    /// what the option promises. `PrintRhythm.row` reads it too, so the
    /// gaps follow the layout the quote really has.
    let quoteBox: Bool
    /// An alert's body fallback text (its accent: `alertAccent`).
    let alertText: Color
    /// Inside a table's outline; the rules and the header band.
    let tableBackground: Color
    let tableBorder: Color
    let tableHeaderBackground: Color
    /// Formulas (display and inline; a linked one takes the link's colour).
    let mathText: NSColor
    /// Which side of the alert palette and of dynamic colours.
    let isDark: Bool
    /// The appearance every SwiftUI colour handed to AppKit resolves under
    /// (`nsColor`); nil = whatever is current, as before 1.17 (standard).
    let appearanceName: NSAppearance.Name?
    /// The look's fonts (its theme's): a formula's source is printed in
    /// them as the window draws it (`PrintableMath.text`).
    let fonts: DocumentFonts

    /// The roles a test enumerates (`color(for:)`): every one is defined for
    /// the standard look, a light, a dark and a custom theme.
    enum Role: CaseIterable {
        case page, blockBackground, text, secondaryText, codeBackground, codeText
        case quoteBar, quoteText, quoteBackground, alertText
        case tableBackground, tableBorder, tableHeaderBackground
    }

    func color(for role: Role) -> Color {
        switch role {
        case .page: return page
        case .blockBackground: return blockBackground
        case .text: return text
        case .secondaryText: return secondaryText
        case .codeBackground: return codeBackground
        case .codeText: return codeText
        case .quoteBar: return quoteBar
        case .quoteText: return quoteText
        case .quoteBackground: return quoteBackground
        case .alertText: return alertText
        case .tableBackground: return tableBackground
        case .tableBorder: return tableBorder
        case .tableHeaderBackground: return tableHeaderBackground
        }
    }

    /// GitHub's alert accent on the palette's side (`AlertKind.accentColor`).
    func alertAccent(_ kind: AlertKind) -> Color { kind.accentColor(isDark: isDark) }
    /// An alert's title row: the accent, readable on its tint over the page
    /// (`AlertKind.titleColor`, as `AlertBlockView` draws it).
    func alertTitle(_ kind: AlertKind) -> Color {
        Color(nsColor: kind.titleColor(isDark: isDark, on: formulaAlert(kind)))
    }

    // What formulas are printed on (`MathGround`: the colour rule judges an
    // author's colours against it, and it is part of every picture's key):
    // the page; a table's header band and an alert's tint over the page —
    // the theme's in a themed export, white paper in the standard look.

    /// Paragraphs, headings, quotes, table body cells, `$$` blocks.
    var formulaPage: NSColor { nsColor(page) }
    /// A table's header band over the page.
    var formulaTableHeader: NSColor { MathGround.composite(nsColor(tableHeaderBackground), over: formulaPage) }
    /// A display formula as print draws it — a `$$` block, a quote's or an
    /// alert's, a footnote's (`PrintableMathBlockView`): the `$$` block's
    /// layout in a printed column `column` wide (`MathFormula.displayBlock`),
    /// typeset at `fontSize` (a note's are smaller,
    /// `BlockTextConverter.displayFormulaSize`) in the palette's formula ink
    /// — or `ink`, a note's text ink (`FormulaTextInkAttribute`, resolved by
    /// `nsColor`) — on `ground` (nil = the page; an alert's tint). The one
    /// place every printed display formula takes its ink and ground from.
    func displayFormula(_ latex: String, fontSize: CGFloat = BlockLayout.Math.fontSize, ink: NSColor? = nil,
                        ground: NSColor? = nil, column: CGFloat) -> (layout: MathFormula.Typeset, box: CGRect)? {
        MathFormula.displayBlock(latex, fontSize: fontSize, textColor: Self.inPageSpace(ink ?? mathText),
                                 background: Self.inPageSpace(ground ?? formulaPage), columnWidth: column)
    }

    /// Whether a display formula prints as a formula (else its source): the
    /// screen's test (`MathRendering.displayInText`), in this ink on `ground`.
    func drawsDisplayFormula(_ latex: String, ground: NSColor? = nil) -> Bool {
        MathRendering.displayInText(latex, fontSize: BlockLayout.Math.fontSize, textColor: mathText,
                                    ground: ground ?? formulaPage) != nil
    }

    /// An alert's body: its accent at the alert's tint over the page.
    func formulaAlert(_ kind: AlertKind) -> NSColor {
        let accent = nsColor(alertAccent(kind))
        return MathGround.composite(accent.withAlphaComponent(accent.alphaComponent * BlockLayout.Alert.tintOpacity),
                                    over: formulaPage)
    }

    /// `color` for AppKit drawing (a formula's ink): resolved on the
    /// palette's side. A system colour (`.blue`, `.gray` in the Auto
    /// palettes) is dynamic, and AppKit would resolve it under the app's
    /// appearance, not the page's. The standard look converts as before.
    func nsColor(_ color: Color) -> NSColor { Self.resolved(color, under: appearanceName) }

    /// `color` in sRGB, the space the page's text is written in: a formula
    /// printed in another (`.black` is generic gray) made the PDF carry that
    /// space's ICC profile too, 3–4 KB once per document.
    static func inPageSpace(_ color: NSColor) -> NSColor { color.usingColorSpace(.sRGB) ?? color }

    private static func resolved(_ color: Color, under appearanceName: NSAppearance.Name?) -> NSColor {
        let converted = NSColor(color)
        guard let appearanceName, let appearance = NSAppearance(named: appearanceName) else { return converted }
        var resolved = converted
        appearance.performAsCurrentDrawingAppearance {
            resolved = converted.usingColorSpace(.sRGB) ?? converted
        }
        return resolved
    }

    /// The page fill for CoreGraphics, in sRGB — the space SwiftUI fills in,
    /// so a page and a block of the same colour meet without a seam. White
    /// in the standard look, as `setFillColor(red: 1, green: 1, blue: 1,
    /// alpha: 1)` drew it.
    var pageFill: CGColor {
        let resolved = nsColor(page).usingColorSpace(.sRGB)
        return CGColor(srgbRed: resolved?.redComponent ?? 1, green: resolved?.greenComponent ?? 1,
                       blue: resolved?.blueComponent ?? 1, alpha: resolved?.alphaComponent ?? 1)
    }

    /// Paints the page before its blocks: the page colour over the WHOLE
    /// media box, margins included — a dark page with a white frame would
    /// look like a mistake. PDF has no page colour; this is a filled rect in
    /// the content stream, as the white one always was.
    func fillPage(_ context: CGContext, mediaBox: CGRect) {
        context.setFillColor(pageFill)
        context.fill(mediaBox)
    }

    /// The print look of 1.0–1.16, value for value (each was a literal in
    /// the printable view named): a white page and white blocks, black text,
    /// fixed greys, the light alert palette; the table's rules and header
    /// band from the light export theme, as they were. One change (1.17):
    /// the code label, placeholder and caption print in the theme's
    /// secondary colour, as the footnotes already did — 1.16's #808080 read
    /// at 3.56 : 1 on the code box.
    static func standard(theme: MarkdownTheme) -> PrintPalette {
        PrintPalette(
            page: .white,                                   // the page loop's white fill
            blockBackground: .white,                        // MarkdownPrintableBlockView
            text: .black,                                   // text, headings, summaries, formula sources
            secondaryText: theme.secondaryTextColor,        // code label, image placeholder, caption: as the footnotes
            codeBackground: Color(white: 0.95),             // code box, image placeholder box
            codeText: .black,                               // PrintableCodeBlockView
            quoteBar: Color.gray.opacity(0.4),              // PrintableBlockquoteView
            quoteText: Color(white: 0.3),
            quoteBackground: Color(white: 0.96),
            quoteBox: true,                                 // print's box, as always
            alertText: Color(white: 0.2),                   // PrintableAlertView
            tableBackground: .white,                        // PrintableTableView
            tableBorder: theme.borderColor,
            tableHeaderBackground: theme.headerBackgroundColor,
            mathText: .black,                               // PrintableMath
            isDark: false,
            appearanceName: nil,
            fonts: theme.fonts)
    }

    /// The theme's roles as the screen draws them: the page is the
    /// document background; text, code and formulas the text colour; the
    /// code language label, captions and placeholders the secondary colour;
    /// code boxes and placeholders the code background; quote bars the
    /// quote colour at the screen's half opacity; table rules and header
    /// band the theme's (the screen's table background IS the document's,
    /// so a printed table lets the page show through). A printed quote is
    /// the window's: bars only, no box (`quoteBox` false, so no background).
    static func themed(_ theme: MarkdownTheme) -> PrintPalette {
        let appearanceName: NSAppearance.Name = theme.isDark ? .darkAqua : .aqua
        return PrintPalette(
            page: theme.backgroundColor,
            blockBackground: .clear,
            text: theme.textColor,
            secondaryText: theme.secondaryTextColor,
            codeBackground: theme.codeBackgroundColor,
            codeText: theme.textColor,
            quoteBar: theme.blockquoteColor.opacity(0.5),
            quoteText: theme.textColor,
            quoteBackground: .clear,
            quoteBox: false,
            alertText: theme.textColor,
            tableBackground: .clear,
            tableBorder: theme.borderColor,
            tableHeaderBackground: theme.headerBackgroundColor,
            mathText: resolved(theme.textColor, under: appearanceName),
            isDark: theme.isDark,
            appearanceName: appearanceName,
            fonts: theme.fonts)
    }
}

// MARK: - Code blocks (T3e)

/// A code block's ink in Print and Export as PDF (v1.17, T3e; the owner's
/// O10 c): syntax-coloured as on screen. The tokens are the window's
/// (`BlockTextConverter.codeTokens`, the one highlighter), their colours the
/// ROLES of the theme the export uses (`ExportOptions.theme`): the light
/// syntax palette in the standard look (Print, and Export as PDF by
/// default), the theme's own in a themed export, resolved on the export's
/// side like every printed colour (`printedBlock`'s scheme). The rest of the
/// code keeps the palette's code colour, as before.
///
/// Ink only: the characters, the font (the `codeText` modifier, as before),
/// the lines and their boxes are the plain code's, so the code box and the
/// pages are what they were. What the window draws plain (a bare fence, a
/// plain-text word: `colorsCodeTokens`) prints `Text(code)` exactly as
/// before, and so does a diagram's fallback code (the window never shows it
/// as a coloured code block). A fenced block in a quote's or an alert's body
/// (1.17, `PrintedQuotedCodeBlock`) is a printed code block too, and takes
/// its tokens the same way (D52: "every exported PDF has the window's syntax
/// colours"; the window paints them with `BlockTextConverter
/// .paintingQuotedCode`, from the same token list).
enum PrintedCode {

    /// `code` with its tokens in `theme`'s roles (SwiftUI colours; nothing
    /// else set), or nil when it has none: then the block prints as before.
    /// One string, coloured token by token while ONE index walks forward
    /// over its unicode scalars (the tokens are in code order): never an
    /// NSRange converted into the string per token (a walk from the start
    /// each, tokens × length for a 3 000-line block), nor a string appended
    /// piece by piece (measured: 2.8× the walk).
    static func text(_ code: String, language: String, theme: MarkdownTheme) -> AttributedString? {
        let tokens = BlockTextConverter.codeTokens(code, language: language)
            .sorted { $0.range.location < $1.range.location }
        guard !tokens.isEmpty else { return nil }
        let source = code as NSString
        /// How many unicode scalars the UTF-16 range `from..<to` holds.
        func scalars(_ from: Int, _ to: Int) -> Int {
            source.substring(with: NSRange(location: from, length: to - from)).unicodeScalars.count
        }
        var colours: [CodeTokenRole: Color] = [:]
        var text = AttributedString(code)
        var index = text.startIndex
        var location = 0
        for token in tokens {
            let start = text.unicodeScalars.index(index, offsetBy: scalars(location, token.range.location))
            let end = text.unicodeScalars.index(start, offsetBy: scalars(token.range.location, NSMaxRange(token.range)))
            let colour = colours[token.role] ?? token.role.color(in: theme)
            colours[token.role] = colour
            text[start..<end][AttributeScopes.SwiftUIAttributes.ForegroundColorAttribute.self] = colour
            index = end
            location = NSMaxRange(token.range)
        }
        return text
    }

    /// `block`'s printed ink, or nil when it prints as before (not a code
    /// block, or no token to colour). The page generator makes it once per
    /// block, just before it measures the block, and hands it to that
    /// block's view alone: the renderer that measures the block draws every
    /// slice of it and holds the ink as long as it lives (J drops it with
    /// the block's last page). Built up front for every block and kept to
    /// the end, the strings of a long document's code stood beside the
    /// page-bounded renderers: 7.8 MB per 3 000-line Swift block, about
    /// 36x its source (review rev-pc).
    ///
    /// A quote or an alert: the colours of each fenced block of its body, in
    /// the body's order (`PrintedCodeInk.colours(ofBox:)`), read from the
    /// body's lines (`MarkdownRenderer.quotedBodyLines`, the reading the
    /// printed body's `.code` lines come from) — nil when none of them has
    /// a token. A body with no fence pays one byte scan.
    static func ink(for block: MarkdownBlock, options: ExportOptions) -> PrintedCodeInk? {
        switch block.content {
        case .codeBlock(let code, let language):
            return text(code, language: language, theme: options.theme).map { PrintedCodeInk($0) }
        case .blockquote(let content, _), .alert(_, let content):
            guard MarkdownRenderer.containsRun(of: UInt8(ascii: "`"), count: 3, in: content)
                    || MarkdownRenderer.containsRun(of: UInt8(ascii: "~"), count: 3, in: content) else { return nil }
            var boxes: [AttributedString?] = []
            for case .code(let lines, let language) in MarkdownRenderer.quotedBodyLines(content, definitions: .none) {
                let code = MarkdownRenderer.quotedCodeLines(lines).joined(separator: "\n")
                boxes.append(text(code, language: language, theme: options.theme))
            }
            guard boxes.contains(where: { $0 != nil }) else { return nil }
            return PrintedCodeInk(boxes: boxes)
        default:
            return nil
        }
    }

    /// The code text of a printed code box (`PrintableCodeBlockView`): the
    /// coloured string when there is one, else `code` as before — both in
    /// the options' code font and the palette's code colour, which the
    /// tokens' own colours override. In the window's line box of that font
    /// at print's size (`PrintedLines`, 1.17), as every printed text — with
    /// the face TextKit borrows for most of the code, if it borrows for most.
    static func codeText(_ code: String, colours: AttributedString?, options: ExportOptions) -> some View {
        let size = BlockLayout.PrintedCode.fontSize
        let font = options.theme.fonts.swiftUI(size: size, monospaced: true)
        let box = PrintedLineBox.of(appKit: options.theme.fonts.appKit(size: size, monospaced: true), swiftUI: font,
                                    text: String(code.unicodeScalars.prefix(PrintedLineBox.scanLimit)))
        return PrintedLines((colours.map { Text($0) } ?? Text(code)).font(font).foregroundColor(options.palette.codeText),
                            box: box)
    }
}

/// One block's printed ink (`PrintedCode.ink`): a class, so the block's
/// view and its renderer share the coloured strings and they go when the
/// renderer goes.
final class PrintedCodeInk {
    /// The coloured code of each code box the block prints, in order: a
    /// code block's one; each fenced block of a quote's or an alert's body
    /// (nil: that one prints plain).
    let boxes: [AttributedString?]

    /// A code block's coloured code.
    var text: AttributedString? { boxes.first ?? nil }

    /// The colours of box `box` (`PrintedQuoteLine.code`'s), nil to print
    /// it plain.
    func colours(ofBox box: Int) -> AttributedString? {
        boxes.indices.contains(box) ? boxes[box] : nil
    }

    convenience init(_ text: AttributedString) {
        self.init(boxes: [text])
    }

    init(boxes: [AttributedString?]) {
        self.boxes = boxes
        #if DEBUG
        PrintedCodeInk.made.record()
        PrintedCodeInk.alive.up()
        #endif
    }

    #if DEBUG
    deinit { PrintedCodeInk.alive.down() }

    /// Unit tests only: the inks made (one per coloured code block per
    /// export) and the most alive at once, as `PrintedLayout.keptRenderers`
    /// counts the renderers.
    static let made = PrintedLayout.Count()
    static let alive = Alive()

    final class Alive: @unchecked Sendable {
        private let lock = NSLock()
        private var value = 0
        private var highest = 0
        /// Alive now, and the most alive at once since `reset`.
        var count: Int { lock.lock(); defer { lock.unlock() }; return value }
        var most: Int { lock.lock(); defer { lock.unlock() }; return highest }
        func up() { lock.lock(); value += 1; highest = max(highest, value); lock.unlock() }
        func down() { lock.lock(); value -= 1; lock.unlock() }
        func reset() { lock.lock(); highest = value; lock.unlock() }
    }
    #endif
}
