import SwiftUI

// MARK: - GFM Alert Kinds

/// GitHub-flavored alert/admonition kinds, per the GitHub spec: a blockquote
/// whose first line is exactly `[!NOTE]` (or TIP/IMPORTANT/WARNING/CAUTION).
/// Colors are fixed semantic values from GitHub's palette (light/dark pairs),
/// deliberately theme-independent so alerts read the same in every theme.
enum AlertKind: String, Sendable, CaseIterable {
    case note, tip, important, warning, caution

    /// Parses a marker line (already stripped of `>` prefixes). The marker must
    /// be the only thing on the line — `[!NOTE] text` is a regular blockquote.
    /// Case-insensitive, matching GitHub's behavior.
    /// Spaces and tabs around the marker only (`MarkdownRenderer.markerWhitespace`):
    /// GitHub reads `[!NOTE]` + a no-break space as a plain quote.
    init?(markerLine: String) {
        let trimmed = markerLine.trimmingCharacters(in: MarkdownRenderer.markerWhitespace)
        guard trimmed.hasPrefix("[!"), trimmed.hasSuffix("]") else { return nil }
        let name = trimmed.dropFirst(2).dropLast().lowercased()
        self.init(rawValue: name)
    }

    var title: String { rawValue.capitalized }

    var symbolName: String {
        switch self {
        case .note: return "info.circle"
        case .tip: return "lightbulb"
        case .important: return "exclamationmark.bubble"
        case .warning: return "exclamationmark.triangle"
        case .caution: return "exclamationmark.octagon"
        }
    }

    /// GitHub's alert accent colors (fgColor-accent light / dark).
    func accentColor(isDark: Bool) -> Color {
        switch self {
        case .note: return Color(hex: isDark ? "4493F8" : "0969DA")
        case .tip: return Color(hex: isDark ? "3FB950" : "1A7F37")
        case .important: return Color(hex: isDark ? "AB7DF8" : "8250DF")
        case .warning: return Color(hex: isDark ? "D29922" : "9A6700")
        case .caution: return Color(hex: isDark ? "F85149" : "CF222E")
        }
    }

    /// The title row's colour (icon and word), drawn on `tint` — the alert's
    /// tint over its page (`MathGround.alert`, `PrintPalette.formulaAlert`):
    /// the accent where it reads there at 4.5 : 1, else the accent with only
    /// its lightness moved that far (`ReadableRoles.floored`). GitHub's
    /// accents are made for GitHub's pages (Nord's note read at 3.72 : 1,
    /// its caution at 3.52). The bar and the tint stay the accent.
    ///
    /// Resolved once per accent and tint (`AlertTitleColors`), never per
    /// draw: a SwiftUI body asks on every update, print for every alert it
    /// lays out.
    func titleColor(isDark: Bool, on tint: NSColor) -> NSColor {
        AlertTitleColors.shared.color(of: NSColor(accentColor(isDark: isDark)), on: tint)
    }
}

/// The alert titles' colours, each resolved the first time a kind is drawn on
/// a tint and kept: the floor (`ReadableRoles.floored`) is paid once per
/// theme, never per draw. Keyed by the two colours' sRGB components, so a
/// theme change (another page, another tint) resolves anew; at most five
/// accents per tint, a handful of tints per theme. The views and print use
/// `shared`; a test counting resolutions makes a cache of its own, which
/// no earlier draw has filled.
final class AlertTitleColors: @unchecked Sendable {
    static let shared = AlertTitleColors()

    private struct Key: Hashable {
        let accent: [CGFloat]
        let tint: [CGFloat]
    }

    private let lock = NSLock()
    private var resolved: [Key: NSColor] = [:]
    #if DEBUG
    private var resolutions = 0
    #endif

    func color(of accent: NSColor, on tint: NSColor) -> NSColor {
        guard let a = accent.usingColorSpace(.sRGB), let t = tint.usingColorSpace(.sRGB) else {
            return ReadableRoles.floored(accent, on: [tint])
        }
        let key = Key(accent: [a.redComponent, a.greenComponent, a.blueComponent, a.alphaComponent],
                      tint: [t.redComponent, t.greenComponent, t.blueComponent, t.alphaComponent])
        lock.lock()
        if let known = resolved[key] {
            lock.unlock()
            return known
        }
        lock.unlock()
        let made = ReadableRoles.floored(accent, on: [tint])
        lock.lock()
        resolved[key] = made
        #if DEBUG
        resolutions += 1
        #endif
        lock.unlock()
        return made
    }

    #if DEBUG
    /// Tests: titles this cache resolved so far (a work counter).
    var resolutionsForTesting: Int {
        lock.lock()
        defer { lock.unlock() }
        return resolutions
    }
    #endif
}

// MARK: - Image Width (HTML `<img width>`)

/// The author's requested display width of an image block — only HTML
/// `<img width="…">` can express one (`HTMLImageSyntax.width(from:)`).
///
/// Sizing (D4 + T-C): without a width an image is drawn at
/// `min(column cap, image.size.width × zoom)`. With one, the requested width
/// takes the place of `image.size.width` in that rule — so it may enlarge a
/// small bitmap (as GitHub does) but never exceeds the column; the aspect
/// ratio is always kept (`height` is ignored).
enum ImageWidth: Sendable, Equatable {
    /// `width="120"` / `"120px"`: points at 100 % zoom.
    case points(CGFloat)
    /// `width="50%"`: a fraction of the column cap (0.5).
    case fraction(CGFloat)

    /// Display width for a column cap that already includes the zoom
    /// (`BlockLayout.ImageBlock.displayWidth`, or the 500 pt print cap).
    func displayWidth(cap: CGFloat, fontScale: CGFloat) -> CGFloat {
        switch self {
        case .points(let points): return min(cap, points * fontScale)
        case .fraction(let fraction): return cap * min(fraction, 1)
        }
    }
}

// MARK: - Image Row

/// One picture of a paragraph made only of images (`BlockContent.imageRow`):
/// README badges one per line, `![a](x) ![b](y)`, consecutive image lines.
/// GitHub draws such a paragraph as inline pictures that wrap like words; so
/// does `ImageRowView`. Also `<img>` tags of HTML image lines in such a
/// paragraph (`<a href><img></a> <a href><img></a>`), with their `width`.
struct RowImage: Sendable, Equatable {
    /// What stands between this picture and the one before it in the source.
    enum Separator: Sendable, Equatable {
        /// Nothing (`![a](x)![b](y)`), and the first picture of the row.
        case none
        /// Whitespace or a soft line break: a space's width.
        case space
        /// A hard line break (two trailing spaces or a `\` at the end of the
        /// line before): this picture starts a new line of the row.
        case lineBreak
    }

    /// The image destination as written (or its reference definition's).
    let url: String
    /// Raw alt text, entities decoded.
    let alt: String
    /// `[![alt](img)](link)`: where a click goes (`handleLinkActivation`, the
    /// text links' handler). Nil for a plain image (click = preview).
    let link: URL?
    let separator: Separator
    /// HTML `<img width>` (nil for Markdown images) — `ImageWidth`.
    var width: ImageWidth? = nil
    /// The words a README's table writes under this picture (1.18, O28):
    /// nil for every row but a table row of pictures whose own table gives
    /// it captions (`MarkdownBlockParser.captionRow`). Drawn under the
    /// picture, wrapped to its column (`BlockLayout.ImageRow.columnWidth`).
    var caption: Caption? = nil

    /// A picture's caption: inline Markdown, rendered by the parse as the
    /// paragraph its cell drew before (fonts, links, notes), lined up as its
    /// cell's `align` says — centred where nothing says otherwise.
    struct Caption: Sendable, Equatable {
        /// The rendered text, its paragraph style already at `alignment`.
        let text: AttributedString
        let alignment: MarkdownBlock.Alignment
    }
}

// MARK: - Table Style

/// How a `.table` block is drawn. Every Markdown table is `.grid`; YAML front
/// matter that `FrontMatter` can read is a `.properties` table — two columns,
/// key | value, no header band, keys literal and in the secondary text colour
/// with a column only as wide as the widest key (capped at 40 %). A
/// text-only HTML table without a header row is a `.headerlessGrid` (#68,
/// the owner's O29): the front-matter table's look — no header band, the
/// first column as wide as its widest cell (the same 40 % cap) — with grid
/// cells (inline Markdown and formulas, no key colour), any column count.
/// One block kind for all three, so selection, copy, search and the
/// `.exact` measurement are the table pipeline's, not a parallel one.
enum TableStyle: Sendable, Equatable {
    case grid
    case properties
    case headerlessGrid

    /// Whether the cells are inline Markdown with formulas, as a Markdown
    /// table's (`.grid`, `.headerlessGrid`); a front-matter table's are its
    /// literal keys and YAML values.
    var hasGridCells: Bool { self != .properties }

    /// Whether the first column is as wide as its widest cell (capped at
    /// `BlockLayout.Table.keyColumnMaxFraction`), not an equal share.
    var fitsFirstColumn: Bool { self != .grid }
}

// MARK: - Content Block Types

/// Represents different types of Markdown content blocks
/// Used by MarkdownBlockParser to structure the document for rendering
///
/// Each block carries a stable `id` assigned during parsing to ensure
/// consistent identity across re-renders and theme changes.
/// The `id` is stored (not computed) because SwiftUI's LazyVStack calls
/// the Identifiable.id getter thousands of times during layout — a computed
/// property with switch + String interpolation + enum copy (containing
/// AttributedString) caused main-thread hangs.
struct MarkdownBlock: Identifiable, Sendable {
    let id: String
    let content: BlockContent
    /// 0-based index of this block's FIRST source line in the ORIGINAL document
    /// text — i.e. before the parser's definition-filtering pre-pass removes
    /// reference-link/footnote definitions (the parser maps it back through its
    /// `lineMap`, exactly as `.heading`'s associated `sourceLine` has always been).
    ///
    /// Stored (like `id`) so hot layout paths never pay for a switch over
    /// `BlockContent`. Used for scroll-anchor preservation across re-parses:
    /// when block identity can't be matched positionally, the anchor is the
    /// first row whose `sourceLine` is ≥ the old anchor's.
    ///
    /// For `.heading` this is always equal to the associated `sourceLine` in
    /// `.heading(level:title:sourceLine:)`, which section copy (`SectionExtractor`)
    /// reads — that associated value stays the authority there.
    let sourceLine: Int
    /// This row continues the block of the row before it: there is no block
    /// boundary between them, only a cut the parser made. Two cases:
    /// - a text run longer than `MarkdownBlockParser.textChunkLineLimit` lines,
    ///   cut to keep every row cheap to lay out;
    /// - the second and later nesting groups of ONE `>` run (`> a` then
    ///   `>> b`), which render as separate quote rows.
    ///
    /// Such a row gets no space above it (`BlockLayout.Spacing`), and a copy
    /// across the cut joins the two rows with a line break, not a blank line
    /// (`DocumentCopyBuilder`).
    let joinsPrevious: Bool
    /// The document's YAML front matter — as the properties table, or as the
    /// `yaml` code block it falls back to when `FrontMatter` cannot read it.
    /// Set by the parser alone (only it knows where the fence was): a user's
    /// own ```` ```yaml ```` fence on the first line is an ordinary code block.
    /// The rhythm gives it its own role (`BlockLayout.Spacing.Role.frontMatter`).
    let isFrontMatter: Bool
    /// A display formula the math engine cannot typeset, shown as its source
    /// in a ```` ```latex ```` code block
    /// (`MathRendering.substitutingUntypesettableMath`). Copied whole, it
    /// reads `$$…$$` again, as the formula it is (`SelectionRows`).
    let substitutesFormula: Bool
    /// Points from the column's leading edge to the text of the list item
    /// that OWNS this block (`ListNesting`): a block under a list item is
    /// drawn where the item's text starts, not at the margin, as GitHub draws
    /// it inside the `<li>`. 0 outside a list. Set by the parser alone
    /// (`renderPendingRows`) on the kinds `MarkdownBlockParser.startsAtItemText`
    /// names — code, pictures, picture rows, tables, quotes, alerts, `$$`,
    /// svg, diagrams, a `<details>` summary row, a definition list; a
    /// paragraph row carries its
    /// item's x in its paragraph style instead — in points at the parse's
    /// zoom (like every font size in the rendered strings: zoom re-parses).
    /// The view pads and the measurer narrows the block by
    /// `BlockLayout.ListInset` of it; print by
    /// `MarkdownRenderer.printedListIndent`.
    let listIndent: CGFloat
    /// The innermost HTML container (`<details>`, by `HTMLContainer.id`)
    /// this block is inside; nil outside any — every block of a document
    /// without one. The containers around that one are its `parent` chain.
    /// Only the innermost is stored: a block deep inside nested containers
    /// costs one number, not its ancestors (10 000 unclosed `<details>` made
    /// a whole chain per block quadratic). Whether the block is shown is the
    /// view's decision (`DocumentContainers.hiddenRows`, `RowPresentation`):
    /// the parser keeps every block, open or not, so search, copy and print
    /// see them all.
    let container: Int?
    /// The container this row is the header of: a `<details>`'s summary
    /// row (a `.text` block), which shows or hides the container's blocks.
    /// The row itself is inside the ENCLOSING container only: its
    /// `container` is this one's `parent`.
    let opensContainer: HTMLContainer?
    /// The document's footnote list: the synthetic `.text` block the parser
    /// appends after everything else (`[^id]:` definitions, numbered by
    /// first reference). Set by the parser alone, like `isFrontMatter`: only
    /// it knows which row that is. A folded section never takes it
    /// (`HeadingFolds`): the last section of a document ends before it.
    let isFootnoteList: Bool
    /// A `.heading` that is a list item's FIRST content (`- ## h`,
    /// `1. # Title`, `1. a⏎   ---`; 1.17): the item's marker as its
    /// list lays it out (`MarkdownRenderer.ItemHeadingRow`, by
    /// `MarkdownBlockParser.renderPendingRows`) — four values, not the drawn
    /// row: every view of the heading (its row, the measurer, print, search
    /// and copy) draws it when asked (`MarkdownRenderer.renderHeading`), as
    /// it draws every heading. Contents and the heading's id read the title
    /// alone. nil for every other block.
    let itemHeading: MarkdownRenderer.ItemHeadingRow?
    /// A quote's or an alert's body: the source line (0-based, in the
    /// ORIGINAL text, as `sourceLine`) of each line of its content string,
    /// as the parser built it — the body drops blank `>` lines before its
    /// text, a comment's lines and a definition's, makes a run of blank
    /// lines one and may join a paragraph's lines when it inlines a
    /// reference, so a body line's index is no offset from `sourceLine`.
    /// What a quoted heading's `sourceLine` is read from
    /// (`QuotedHeadings.of`; constraint 15: parser-assigned, never
    /// re-derived). Set for every quote and alert the parser
    /// builds. An HTML table's (#68): the source line each of its rows
    /// starts on, its header row first when it has one, then the line after
    /// its `</table>` — its rows are no line each, as a Markdown table's are
    /// (`SelectionRows.sourceLines(ofBand:in:block:)`). nil for every other
    /// block.
    let bodySourceLines: [Int]?
    /// How the HTML layout containers around this block line it up
    /// (`<p align="center">`, `<div align="right">`, `<center>`; #68 T3):
    /// the innermost container's `align`, inherited from the one around it
    /// when it has none. Set by the parser alone, for EVERY block inside
    /// such a container (`MarkdownBlockParser`'s layout stack), `.natural`
    /// outside any — every block of a document without layout tags. Stored,
    /// like `id`: views and print read it per row. What draws it today: a
    /// text row's plain paragraphs (their paragraph style,
    /// `MarkdownRenderer.aligned`); lists, code, tables, quotes, alerts,
    /// formulas and diagrams carry it and are never drawn centred, pictures
    /// and headings read it later (their look comes with its own board).
    let alignment: Alignment
    /// The names of the HTML anchors that stand right before this block and
    /// draw nothing of their own (v1.18, #68): a line `<a id="top"></a>`,
    /// whose row the parser leaves out (`removingRowsThatDrawNothing`), and
    /// an HTML heading's own `id` (`<h2 id="x">`, on the first block it
    /// makes). A link to one lands at this block's top, as on a heading
    /// (`HTMLAnchors`). Set by the parser alone; empty for every other
    /// block. Anchors inside drawn text are marks in it instead
    /// (`InlineAnchorAttribute`). Not part of any place (constraint 33).
    let anchorsAbove: [String]
    /// A block a list item owns (`listIndent`) whose list is drawn from the
    /// right edge (#83): the indent is taken off the right side. Set with
    /// `listIndent` by the parser alone.
    let isInRightToLeftList: Bool

    /// The ways a layout container lines its content up. `left`, `justify`
    /// and any other `align` value read as `.natural` (the text's own side:
    /// right for right-to-left text).
    enum Alignment: Sendable, Equatable {
        case natural, center, right
    }

    init(id: String, content: BlockContent, sourceLine: Int, joinsPrevious: Bool = false,
         isFrontMatter: Bool = false, substitutesFormula: Bool = false, listIndent: CGFloat = 0,
         container: Int? = nil, opensContainer: HTMLContainer? = nil, isFootnoteList: Bool = false,
         itemHeading: MarkdownRenderer.ItemHeadingRow? = nil, bodySourceLines: [Int]? = nil,
         alignment: Alignment = .natural, anchorsAbove: [String] = [], isInRightToLeftList: Bool = false) {
        self.id = id
        self.content = content
        self.sourceLine = sourceLine
        self.joinsPrevious = joinsPrevious
        self.isFrontMatter = isFrontMatter
        self.substitutesFormula = substitutesFormula
        self.listIndent = listIndent
        self.container = container
        self.opensContainer = opensContainer
        self.isFootnoteList = isFootnoteList
        self.itemHeading = itemHeading
        self.bodySourceLines = bodySourceLines
        self.alignment = alignment
        self.anchorsAbove = anchorsAbove
        self.isInRightToLeftList = isInRightToLeftList
    }

    /// This block drawn under a list item whose text starts `indent` points in.
    func withListIndent(_ indent: CGFloat, isInRightToLeftList: Bool = false) -> MarkdownBlock {
        MarkdownBlock(id: id, content: content, sourceLine: sourceLine, joinsPrevious: joinsPrevious,
                      isFrontMatter: isFrontMatter, substitutesFormula: substitutesFormula, listIndent: indent,
                      container: container, opensContainer: opensContainer, isFootnoteList: isFootnoteList,
                      itemHeading: itemHeading, bodySourceLines: bodySourceLines, alignment: alignment,
                      anchorsAbove: anchorsAbove, isInRightToLeftList: isInRightToLeftList)
    }

    /// This block as a list item's heading row, its marker laid out as
    /// `row` (`itemHeading`).
    func withItemHeading(_ row: MarkdownRenderer.ItemHeadingRow) -> MarkdownBlock {
        MarkdownBlock(id: id, content: content, sourceLine: sourceLine, joinsPrevious: joinsPrevious,
                      isFrontMatter: isFrontMatter, substitutesFormula: substitutesFormula, listIndent: listIndent,
                      container: container, opensContainer: opensContainer, isFootnoteList: isFootnoteList,
                      itemHeading: row, bodySourceLines: bodySourceLines, alignment: alignment,
                      anchorsAbove: anchorsAbove, isInRightToLeftList: isInRightToLeftList)
    }

    /// This row as the header of `container` (the same container, now
    /// knowing where it closes: `HTMLContainer.closed(at:)`).
    func opening(_ container: HTMLContainer) -> MarkdownBlock {
        MarkdownBlock(id: id, content: content, sourceLine: sourceLine, joinsPrevious: joinsPrevious,
                      isFrontMatter: isFrontMatter, substitutesFormula: substitutesFormula, listIndent: listIndent,
                      container: self.container, opensContainer: container, isFootnoteList: isFootnoteList,
                      itemHeading: itemHeading, bodySourceLines: bodySourceLines, alignment: alignment,
                      anchorsAbove: anchorsAbove, isInRightToLeftList: isInRightToLeftList)
    }

    /// This block inside the container `id` (its innermost one).
    func inContainer(_ id: Int) -> MarkdownBlock {
        MarkdownBlock(id: self.id, content: content, sourceLine: sourceLine, joinsPrevious: joinsPrevious,
                      isFrontMatter: isFrontMatter, substitutesFormula: substitutesFormula, listIndent: listIndent,
                      container: id, opensContainer: opensContainer, isFootnoteList: isFootnoteList,
                      itemHeading: itemHeading, bodySourceLines: bodySourceLines, alignment: alignment,
                      anchorsAbove: anchorsAbove, isInRightToLeftList: isInRightToLeftList)
    }

    /// This row continuing the row before it or not (`joinsPrevious`): a
    /// long paragraph's later row after its first was left out for drawing
    /// nothing (`MarkdownBlockParser.removingRowsThatDrawNothing`).
    func joiningPrevious(_ joins: Bool) -> MarkdownBlock {
        MarkdownBlock(id: id, content: content, sourceLine: sourceLine, joinsPrevious: joins,
                      isFrontMatter: isFrontMatter, substitutesFormula: substitutesFormula, listIndent: listIndent,
                      container: container, opensContainer: opensContainer, isFootnoteList: isFootnoteList,
                      itemHeading: itemHeading, bodySourceLines: bodySourceLines, alignment: alignment,
                      anchorsAbove: anchorsAbove, isInRightToLeftList: isInRightToLeftList)
    }

    /// This block lined up as `alignment` (the layout containers around
    /// it, `MarkdownBlockParser.stamping`).
    func aligned(_ alignment: Alignment) -> MarkdownBlock {
        MarkdownBlock(id: id, content: content, sourceLine: sourceLine, joinsPrevious: joinsPrevious,
                      isFrontMatter: isFrontMatter, substitutesFormula: substitutesFormula, listIndent: listIndent,
                      container: container, opensContainer: opensContainer, isFootnoteList: isFootnoteList,
                      itemHeading: itemHeading, bodySourceLines: bodySourceLines, alignment: alignment,
                      anchorsAbove: anchorsAbove, isInRightToLeftList: isInRightToLeftList)
    }

    /// This block with the HTML anchors `names` right before it
    /// (`anchorsAbove`, replaced).
    func withAnchorsAbove(_ names: [String]) -> MarkdownBlock {
        MarkdownBlock(id: id, content: content, sourceLine: sourceLine, joinsPrevious: joinsPrevious,
                      isFrontMatter: isFrontMatter, substitutesFormula: substitutesFormula, listIndent: listIndent,
                      container: container, opensContainer: opensContainer, isFootnoteList: isFootnoteList,
                      itemHeading: itemHeading, bodySourceLines: bodySourceLines, alignment: alignment,
                      anchorsAbove: names, isInRightToLeftList: isInRightToLeftList)
    }

    /// This block with another content, everything else kept — a formula
    /// shown as its source (`MathRendering.substitutingUntypesettableMath`)
    /// stays where the formula was: in its `<details>`, under its list item,
    /// joined to its row as parsed.
    func replacingContent(_ content: BlockContent, substitutesFormula: Bool) -> MarkdownBlock {
        MarkdownBlock(id: id, content: content, sourceLine: sourceLine, joinsPrevious: joinsPrevious,
                      isFrontMatter: isFrontMatter, substitutesFormula: substitutesFormula, listIndent: listIndent,
                      container: container, opensContainer: opensContainer, isFootnoteList: isFootnoteList,
                      itemHeading: itemHeading, bodySourceLines: bodySourceLines, alignment: alignment,
                      anchorsAbove: anchorsAbove, isInRightToLeftList: isInRightToLeftList)
    }

    /// The level of the document section this block opens — what a folded
    /// heading hides (`HeadingFolds`) runs to the next block with a level
    /// at or above its own, exactly as section copy (`SectionExtractor`)
    /// cuts sections from the parser's headings. A heading's level; nil for
    /// every other block, and for a heading a list item owns: that heading
    /// is the item's content, not the document's outline, so it neither
    /// opens a fold nor ends one. Owned blocks are drawn at the item's text
    /// (`listIndent` > 0, 1.17: `- a⏎⏎  ## h`); a heading that is an item's
    /// first content is the item's row (`itemHeading`: `- ## h`).
    var sectionLevel: Int? {
        guard case .heading(let level, _, _) = content, listIndent == 0, itemHeading == nil else { return nil }
        return level
    }

    /// A cheap content fingerprint of the block, to find the scroll anchor
    /// again after the document changed shape (`VirtualBlockList`). Neither
    /// identity the block already has can do that job:
    ///
    ///  * `id` is POSITIONAL (`text-17`), so inserting one block above
    ///    renumbers every block below it.
    ///  * `sourceLine` moves with any edit above it.
    ///
    /// The characters are what the reader was actually looking at, so they
    /// are the identity matched on. 80 characters distinguish paragraphs
    /// without copying the document, and the kind tag in front keeps a
    /// heading from matching a paragraph with the same words. A table is its
    /// header AND first row: a header-less table (blank header cells) and the
    /// front-matter properties table (no header) were only `b|<rows>|`, so
    /// any two of them with as many rows matched each other.
    var anchorSignature: String {
        func head(_ text: String) -> String { String(text.prefix(80)) }
        switch content {
        case .text(let attributed):
            return "t|" + head(String(attributed.characters))
        case .table(let headers, let rows, _, _):
            return "b|\(rows.count)|" + head((headers + (rows.first ?? [])).joined(separator: "\u{1F}"))
        case .codeBlock(let code, let language):
            return "c|\(language)|" + head(code)
        case .image(let url, let alt, _, _):
            return "i|\(head(url))|" + head(alt)
        case .imageRow(let images):
            return "r|\(images.count)|" + head(images.map(\.url).joined(separator: "\u{1F}"))
        case .blockquote(let content, let level):
            return "q|\(level)|" + head(content)
        case .alert(let kind, let content):
            return "a|\(kind.rawValue)|" + head(content)
        case .heading(let level, let title, _):
            return "h|\(level)|" + head(title)
        case .mathBlock(let latex):
            return "m|" + head(latex)
        case .mermaidDiagram(let source):
            return "d|" + head(source)
        case .svgImage(let source):
            return "s|" + head(source)
        }
    }

    enum BlockContent: Sendable {
        case text(AttributedString)
        /// `.properties` (front matter): `headers` empty, every row `[key, value]`.
        case table(headers: [String], rows: [[String]], alignments: [TextAlignment], style: TableStyle)
        case codeBlock(code: String, language: String)
        /// `width` comes from an HTML `<img width>` (nil for Markdown images,
        /// which have no width syntax): it replaces the image's own width in
        /// the D4 sizing rule — see `ImageWidth`. `link`: the picture is a
        /// link (`[![alt](img)](url)`, `<a href><img></a>` on one line) — a
        /// click follows it like a text link; nil = click opens the preview.
        case image(url: String, alt: String, width: ImageWidth?, link: URL?)
        /// A paragraph of two or more images and nothing else: one row of
        /// pictures that wraps like words (`ImageRowView`). At least two
        /// elements — a lone image is an `.image` block with its caption.
        case imageRow(images: [RowImage])
        case blockquote(content: String, level: Int)
        /// GFM alert: `> [!NOTE]` etc. `content` is the quote body without the
        /// marker line, still in raw Markdown (inline-rendered by the view).
        case alert(kind: AlertKind, content: String)
        /// `sourceLine` = 0-based line index of the heading in the raw document
        /// text. Section copy uses it as the authoritative boundary, so the view
        /// layer never has to re-scan the text with its own heading detection.
        case heading(level: Int, title: String, sourceLine: Int)
        case mathBlock(latex: String)
        case mermaidDiagram(source: String)
        /// Fenced ```svg block: the markup itself, decoded natively by NSImage
        /// (CoreSVG) in `SVGBlockView` — never through WebKit.
        case svgImage(source: String)
    }

    // Every factory takes `sourceLine` WITHOUT a default: the parser is the only
    // caller and it always knows the mapped original line. A default here would
    // silently produce 0-anchored blocks the moment a new parser branch forgets it.
    /// A text row never ends in a line break: the renderer ends every line
    /// with "\n", and a final one would lay out an extra, empty line under the
    /// row — in the system's default font, so it would not even scale with
    /// zoom. The space under a row is `BlockLayout.Spacing`'s job.
    static func text(index: Int, _ attributed: AttributedString, sourceLine: Int,
                     joinsPrevious: Bool = false) -> MarkdownBlock {
        var text = attributed
        while let last = text.characters.last, last == "\n" {
            text.removeSubrange(text.characters.index(before: text.endIndex)..<text.endIndex)
        }
        return MarkdownBlock(id: "text-\(index)", content: .text(text), sourceLine: sourceLine,
                             joinsPrevious: joinsPrevious)
    }
    /// The footnote list (`isFootnoteList`): a text row like any other.
    static func footnoteList(index: Int, _ attributed: AttributedString, sourceLine: Int) -> MarkdownBlock {
        let text = MarkdownBlock.text(index: index, attributed, sourceLine: sourceLine)
        return MarkdownBlock(id: text.id, content: text.content, sourceLine: sourceLine, isFootnoteList: true)
    }
    static func table(index: Int, headers: [String], rows: [[String]], alignments: [TextAlignment],
                      style: TableStyle, sourceLine: Int, isFrontMatter: Bool = false,
                      bodySourceLines: [Int]? = nil) -> MarkdownBlock {
        MarkdownBlock(id: "table-\(index)",
                      content: .table(headers: headers, rows: rows, alignments: alignments, style: style),
                      sourceLine: sourceLine, isFrontMatter: isFrontMatter, bodySourceLines: bodySourceLines)
    }
    static func codeBlock(index: Int, code: String, language: String, sourceLine: Int,
                          isFrontMatter: Bool = false) -> MarkdownBlock {
        MarkdownBlock(id: "code-\(index)", content: .codeBlock(code: code, language: language),
                      sourceLine: sourceLine, isFrontMatter: isFrontMatter)
    }
    static func image(index: Int, url: String, alt: String, width: ImageWidth?, link: URL? = nil,
                      sourceLine: Int) -> MarkdownBlock {
        MarkdownBlock(id: "image-\(index)", content: .image(url: url, alt: alt, width: width, link: link),
                      sourceLine: sourceLine)
    }
    static func imageRow(index: Int, images: [RowImage], sourceLine: Int) -> MarkdownBlock {
        MarkdownBlock(id: "imagerow-\(index)", content: .imageRow(images: images), sourceLine: sourceLine)
    }
    static func blockquote(index: Int, content: String, level: Int, sourceLine: Int,
                           joinsPrevious: Bool = false, bodySourceLines: [Int]? = nil) -> MarkdownBlock {
        MarkdownBlock(id: "blockquote-\(index)", content: .blockquote(content: content, level: level),
                      sourceLine: sourceLine, joinsPrevious: joinsPrevious, bodySourceLines: bodySourceLines)
    }
    static func alert(index: Int, kind: AlertKind, content: String, sourceLine: Int,
                      bodySourceLines: [Int]? = nil) -> MarkdownBlock {
        MarkdownBlock(id: "alert-\(index)", content: .alert(kind: kind, content: content), sourceLine: sourceLine,
                      bodySourceLines: bodySourceLines)
    }
    /// One `sourceLine` feeds both the stored property and the associated value —
    /// they are the same line by definition, so they can never drift apart.
    static func heading(index: Int, level: Int, title: String, sourceLine: Int) -> MarkdownBlock {
        MarkdownBlock(id: "heading-\(index)", content: .heading(level: level, title: title, sourceLine: sourceLine), sourceLine: sourceLine)
    }
    static func mathBlock(index: Int, latex: String, sourceLine: Int) -> MarkdownBlock {
        MarkdownBlock(id: "math-\(index)", content: .mathBlock(latex: latex), sourceLine: sourceLine)
    }
    static func mermaidDiagram(index: Int, source: String, sourceLine: Int) -> MarkdownBlock {
        MarkdownBlock(id: "mermaid-\(index)", content: .mermaidDiagram(source: source), sourceLine: sourceLine)
    }
    static func svgImage(index: Int, source: String, sourceLine: Int) -> MarkdownBlock {
        MarkdownBlock(id: "svg-\(index)", content: .svgImage(source: source), sourceLine: sourceLine)
    }
    /// The header row of an HTML container (`<details>`'s `<summary>`):
    /// text, drawn with the disclosure control BESIDE it, in a column of its
    /// own left of the caption (`BlockLayout.ContainerSummary`) — never in
    /// the text.
    static func containerSummary(index: Int, _ attributed: AttributedString, container: HTMLContainer,
                                 sourceLine: Int) -> MarkdownBlock {
        let text = MarkdownBlock.text(index: index, attributed, sourceLine: sourceLine)
        return MarkdownBlock(id: text.id, content: text.content, sourceLine: sourceLine, opensContainer: container)
    }
}
