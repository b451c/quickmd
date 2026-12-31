import AppKit

// MARK: - HTML in Markdown (v1.17)
//
// QuickMD draws documents natively and never hands HTML to a web view, so
// raw HTML is not rendered by a browser engine. Instead, a few HTML
// constructs that READMEs actually use are recognised here and turned into
// the parser's own blocks. Anything not recognised stays text, as before.
//
// This file is where block-level HTML syntax lives: one entry point per
// construct, all built on the same small helpers. To support another tag,
// add its recognizer here and call it from `MarkdownBlockParser.parse` (see
// "HTML blocks" there).
//
//  * Comments (`<!-- … -->`, CommonMark HTML block kind 2, and inline raw
//    HTML): drawn as nothing, like GitHub. Text after a block's `-->` on
//    its last line is shown, as a paragraph of its own.
//  * Containers: an element whose content is more Markdown blocks. The
//    parser keeps every block of the document in one flat list and tags
//    each with the innermost container it is inside (`MarkdownBlock.container`;
//    the ones around it through `HTMLContainer.parent`); the view decides
//    what that means (`ContainerPresentation.swift`). The one
//    container today is `<details>`, whose `<summary>` becomes a header
//    row that shows or hides the blocks inside. A new container tag is one
//    entry in `containerTags` and one `HTMLContainerKind` case.
//  * A line that is one complete tag (HTML block kind 7, `isCompleteTag`,
//    1.18): one byte reading of the language QuickMD has always read it
//    with — any text after the name's white space, not the grammar below
//    (taking that one would change what is an HTML block).
//
// The tag grammar (`tags(in:)`) follows CommonMark's raw HTML: tag names
// `[A-Za-z][A-Za-z0-9-]*`, attribute names `[A-Za-z_:][A-Za-z0-9_.:-]*`,
// quoted or unquoted values, case-insensitive names.
//
// `HTMLImageSyntax` (the `<img>` line idiom) predates this file and keeps
// its own byte scanner.

// MARK: - Containers

/// What kind of HTML container a block is in — the extension point for
/// container tags (`HTMLBlockSyntax.containerTags`).
enum HTMLContainerKind: Sendable, Equatable {
    /// `<details>` / `<details open>`: a summary row that shows or hides the
    /// blocks inside, closed unless the tag has `open`. Print and PDF always
    /// show them.
    case details(isOpenByDefault: Bool)

    /// Whether the container's blocks are shown before the reader toggles it.
    var isOpenByDefault: Bool {
        switch self {
        case .details(let isOpen): return isOpen
        }
    }
}

/// One HTML container of a parsed document, as its summary row carries it
/// (`MarkdownBlock.opensContainer`).
///
/// A class, immutable: every block of every document has that optional
/// field, and a reference keeps it one pointer wide whatever the container
/// describes (a caption key is a string).
final class HTMLContainer: Sendable, Equatable, CustomStringConvertible {
    /// 0-based, in order of the opening tags in the document — an outer
    /// container's id is lower than its inner ones'. Positional, like block
    /// ids: what the parse's rows (`MarkdownBlock.container`) and the
    /// summary's toggle link (`HTMLBlockSyntax.toggleURL`) name. Never what
    /// the reader's open / closed choice is remembered by (`key`): a
    /// `<details>` added above renumbers every container below it.
    let id: Int
    let kind: HTMLContainerKind
    /// The container this one is inside — the innermost one open at its
    /// opening tag — or nil at the top level. Its id is lower than this one's.
    let parent: Int?
    /// What the reader's choice is remembered by across re-parses
    /// (`DocumentContainers`): the caption as written plus its ordinal among
    /// the containers with the same caption (`key(caption:ordinal:)`). It
    /// survives edits elsewhere in the file — a container added above, an
    /// auto-reload, typing side by side — which `id` does not.
    let key: String
    /// The source line of the tag that closes it (`</details>`); nil for
    /// one left open, which runs to the end of the document. Set by the
    /// parser once the tag is read (`closed(at:)`). Section copy cuts a
    /// section that ends with its container here, so the copied text never
    /// carries a stray closing tag (`SectionBounds`).
    let closingLine: Int?

    init(id: Int, kind: HTMLContainerKind, parent: Int?, key: String, closingLine: Int? = nil) {
        self.id = id
        self.kind = kind
        self.parent = parent
        self.key = key
        self.closingLine = closingLine
    }

    /// This container, closed by a tag on source line `line`.
    func closed(at line: Int) -> HTMLContainer {
        HTMLContainer(id: id, kind: kind, parent: parent, key: key, closingLine: line)
    }

    /// The key of the `ordinal`-th container (0-based, in document order)
    /// whose caption is `caption`. The ordinal comes first, so no caption
    /// can make two keys equal.
    static func key(caption: String, ordinal: Int) -> String { "\(ordinal):\(caption)" }

    static func == (lhs: HTMLContainer, rhs: HTMLContainer) -> Bool {
        lhs.id == rhs.id && lhs.kind == rhs.kind && lhs.parent == rhs.parent && lhs.key == rhs.key
            && lhs.closingLine == rhs.closingLine
    }

    var description: String {
        "HTMLContainer(id: \(id), kind: \(kind), parent: \(parent.map(String.init) ?? "nil"), key: \(key), "
            + "closingLine: \(closingLine.map(String.init) ?? "nil"))"
    }
}

enum HTMLBlockSyntax {

    // MARK: Container lines

    /// What a container line says, in source order. One line can say
    /// several things: `<details><summary>More</summary>` opens a container
    /// and gives its summary.
    enum ContainerEvent: Equatable {
        /// An opening container tag, with its `id` (`anchorName(ofValue:)`,
        /// v1.18): a target of `#id` links, standing before the container's
        /// summary row (`MarkdownBlockParser.anchorPositions`).
        case open(HTMLContainerKind, id: String?)
        /// The container's caption (`<summary>…</summary>`), as Markdown
        /// inline text (`summaryText`).
        case summary(String)
        /// Other text on the line, outside any recognised tag (a one-line
        /// `<details><summary>a</summary>body</details>`): paragraph text.
        case text(String)
        /// A closing container tag.
        case close
        /// A layout tag (`<p align="center">`, `</div>`, `<center>`; #68
        /// T3): it moves the page's alignment (`LayoutStack`) and ends the
        /// paragraph above, as the HTML block it starts does.
        case layout(LayoutTag)
        /// A line that is one `<hr>` tag: the rule `---` draws.
        case rule
    }

    /// A layout tag as the alignment stack reads it.
    struct LayoutTag: Equatable {
        /// `p`, `div` or `center` (`layoutTags`).
        let name: String
        let isClosing: Bool
        /// What an opening tag asks for: its `align` (`alignment(ofValue:)`),
        /// `.center` for `<center>`; nil without one (the tag takes the
        /// alignment around it) and for a closing tag.
        let alignment: MarkdownBlock.Alignment?
        /// An opening tag's `id` (`anchorName(ofValue:)`, v1.18), read with
        /// its `align`: a target of `#id` links, standing before the first
        /// block inside the tag (`MarkdownBlockParser.anchorPositions`; what
        /// follows when it holds none). Nil for a closing tag.
        var id: String? = nil
    }

    /// The tags that line a page's content up: their own lines are
    /// paragraph boundaries and push or pop the alignment (`LayoutStack`).
    /// `<center>` is no tag on GitHub (its sanitizer drops it); browsers
    /// centre it, and so do we. `HTMLImageSyntax` reads the same names on
    /// the lines it takes (`HTMLImageSyntax.Layout`). The table tags
    /// (`tableTags`) are layout tags too.
    static let layoutTags: Set<String> = Set(["p", "div", "center"]).union(tableTags)

    /// An HTML table read as LAYOUT, not as a grid (#68 T9, the owner's O7:
    /// READMEs lay screenshots out with `<table><tr><td><img …></td>`):
    /// each tag is a layout tag (its `align` read as `<div>`'s), each cell
    /// is a paragraph boundary — the text of every cell is its own
    /// paragraph, in reading order, and a row of picture cells is one
    /// picture row (`MarkdownBlockParser.imageParagraph`). No grid, no
    /// borders, no spans: columns are not kept. A table tag never shows
    /// as text (`HTMLInlineTag.Meaning.table`). `<caption>` is a cell of
    /// its own, centred (`layoutTag`): its text a centred paragraph, as a
    /// browser draws it; `<colgroup>` and `<col>` only size columns, which
    /// the layout has none of: they draw nothing (D2).
    static let tableTags: Set<String> = ["table", "thead", "tbody", "tfoot", "tr", "td", "th",
                                         "caption", "colgroup", "col"]

    /// The tags a cell starts or ends with, and the tags that bound a row
    /// (`tr`, `table` and the sections): what a picture row may go on
    /// across, and what ends it (`MarkdownBlockParser.imageParagraph`).
    static func isCellTag(_ name: String) -> Bool { name == "td" || name == "th" }

    /// `tableTags.contains(name)`, answered by the first byte for every
    /// other name (`<a>`, `<br>`, `<img>`: asked per tag of every scan).
    static func isTableTag(_ name: String) -> Bool {
        switch name.utf8.first {
        case UInt8(ascii: "t"), UInt8(ascii: "c"): return tableTags.contains(name)
        default: return false
        }
    }
    /// Whether `text` starts, after at most three spaces, with a table
    /// tag (`tableTags`), opening or closing, any case: `<tr>`, `</TD>`,
    /// `<tbody class="x">` - a line of an HTML table's source.
    static func leadsWithAnyTableTag(_ text: Substring) -> Bool {
        var rest = text.utf8.dropFirst(0)
        var spaces = 0
        while rest.first == UInt8(ascii: " "), spaces < 3 {
            rest = rest.dropFirst()
            spaces += 1
        }
        guard rest.first == UInt8(ascii: "<") else { return false }
        rest = rest.dropFirst()
        if rest.first == UInt8(ascii: "/") { rest = rest.dropFirst() }
        var name = ""
        while let byte = rest.first, name.utf8.count < 9,
              (UInt8(ascii: "a")...UInt8(ascii: "z")).contains(byte | 0x20) {
            name.unicodeScalars.append(Unicode.Scalar(byte | 0x20))
            rest = rest.dropFirst()
        }
        guard isTableTag(name) else { return false }
        guard let after = rest.first else { return true }
        return after == UInt8(ascii: ">") || after == UInt8(ascii: " ") || after == UInt8(ascii: "\t")
            || after == UInt8(ascii: "/")
    }

    static func isRowBoundaryTag(_ name: String) -> Bool {
        name == "tr" || name == "table" || name == "tbody" || name == "thead" || name == "tfoot"
    }

    /// A rule's tag: a line that is only it is the rule row (`.rule`).
    private static let ruleTag = "hr"

    /// The layout tag `tag` is, nil for any other tag.
    static func layoutTag(_ tag: HTMLTag) -> LayoutTag? {
        guard layoutTags.contains(tag.name) else { return nil }
        let alignment: MarkdownBlock.Alignment?
        if tag.isClosing {
            alignment = nil
        } else if tag.name == "center" || tag.name == "caption" {
            alignment = .center
        } else {
            alignment = tag.attributes["align"].map { Self.alignment(ofValue: $0.utf8) }
        }
        return LayoutTag(name: tag.name, isClosing: tag.isClosing, alignment: alignment,
                         id: tag.isClosing ? nil : tag.attributes["id"].flatMap(anchorName(ofValue:)))
    }

    /// An `id` value as a link target reads it (v1.18, `HTMLAnchors`):
    /// character references decoded (GitHub: `id="caf&eacute;"` is
    /// `user-content-café`); nil when it can be no anchor's name
    /// (`InlineAnchorAttribute.isName`: empty, or holding the mark's
    /// separators). The ONE reading for the tags the block readers take:
    /// an HTML heading's (`headingOpener`), a layout tag's (`layoutTag`), a
    /// container's opener (`ContainerEvent.open`), `HTMLImageSyntax`'s
    /// layout wrappers and pictures.
    static func anchorName(ofValue value: String) -> String? {
        let decoded = HTMLEntities.decode(value)
        return InlineAnchorAttribute.isName(decoded) ? decoded : nil
    }

    /// The alignment an `align` value asks for: `center` and `right`, in
    /// any case, quoted or not (GitHub, `gh api markdown` 2026-12-15:
    /// `<p align="CENTER">` and `<p align=center>` are centred); `left`,
    /// `justify` and anything else are `.natural`. The ONE reading of the
    /// value, for this reader and `HTMLImageSyntax`'s bytes alike.
    static func alignment<Bytes: Collection>(ofValue value: Bytes) -> MarkdownBlock.Alignment
        where Bytes.Element == UInt8 {
        func equals(_ word: StaticString) -> Bool {
            guard value.count == word.utf8CodeUnitCount else { return false }
            let expected = UnsafeBufferPointer(start: word.utf8Start, count: word.utf8CodeUnitCount)
            return zip(value, expected).allSatisfy { ($0 | 0x20) == $1 }
        }
        if equals("center") { return .center }
        if equals("right") { return .right }
        return .natural
    }

    /// The opening tag of an HTML heading at the start of `text` (`<h1>` …
    /// `<h6>`, any case, attributes as every tag here is read): its level,
    /// the alignment its own `align` asks for (`alignment(ofValue:)`, so
    /// `left` is `.natural`; nil without one), its `id` and the index after
    /// its `>`.
    /// Nil for anything else (`<h7>`, `<header>`, `<hr>`, a closer, a tag
    /// not ended on the line). Read by `MarkdownBlockParser.htmlHeading`
    /// only, on a line its byte test let through (#68 T4).
    static func headingOpener(_ text: Substring)
        -> (level: Int, alignment: MarkdownBlock.Alignment?, id: String?, end: Substring.Index)? {
        guard text.first == "<", let (tag, end) = tag(in: text, at: text.startIndex), !tag.isClosing,
              let level = headingLevel(of: tag.name) else { return nil }
        // Its `id` as written, references decoded (v1.18: a target of
        // `#id` links, as an `<a id>` is; `MarkdownBlock.anchorsAbove`).
        let id = tag.attributes["id"].flatMap(anchorName(ofValue:))
        return (level, tag.attributes["align"].map { alignment(ofValue: $0.utf8) }, id, end)
    }

    /// Whether `text` starts with a container or layout tag, opening or
    /// closing (`<div`, `</p>`, `<details>`, `<summary>`, `<hr>`, …: the
    /// names `leadingName` takes) — a line an HTML heading's look-ahead
    /// stops at (`MarkdownBlockParser.htmlHeading`).
    static func leadsWithContainerOrLayoutName(_ text: Substring) -> Bool {
        leadingName(text) != nil
    }

    /// 1 … 6 for the lowercased tag names `h1` … `h6`, nil for any other.
    private static func headingLevel(of name: String) -> Int? {
        let bytes = Array(name.utf8)
        guard bytes.count == 2, bytes[0] == UInt8(ascii: "h"),
              (UInt8(ascii: "1")...UInt8(ascii: "6")).contains(bytes[1]) else { return nil }
        return Int(bytes[1] - UInt8(ascii: "0"))
    }

    /// Container tags: name → the kind its opening tag makes.
    private static let containerTags: [String: (HTMLTag) -> HTMLContainerKind] = [
        "details": { .details(isOpenByDefault: $0.hasAttribute("open")) },
    ]

    /// The caption tag of a container (`<details>`'s).
    private static let summaryTag = "summary"

    /// A `<summary>` spread over several lines is joined at most this many
    /// lines down (like `HTMLImageSyntax`'s multi-line `<img`), so a stray
    /// `<summary>` never makes a scan run to the end of the document.
    private static let summaryLineLimit = 10

    /// Inline elements (`<b>`, `<i>`, `<code>`, …) open at once in a summary
    /// that still get markers (`summaryText`).
    private static let summaryNestingLimit = 16

    /// The container line starting at `lines[index]` — its events and the
    /// line after it — or nil when the line is not one.
    ///
    /// A container line starts (after any spaces or tabs) with a container
    /// tag, opening or closing, or with `<summary>`. The rest of the line is
    /// read too: more container tags, a summary, text. A `<summary>` that
    /// its line leaves open takes the following lines up to the one that
    /// ends it (at most `summaryLineLimit`): the line with `</summary>`, or
    /// one with a container tag — a container tag ends an open summary
    /// (`events`), as `</details>` does in a browser, so neither it nor what
    /// follows it is ever swallowed into the caption. A blank line or a
    /// fence ends the look-ahead (GitHub's HTML block ends at the blank
    /// line; a fence is code, its `<details>` no tag). Without an end, the
    /// summary is the rest of its own line. `firstLine`: read in place of
    /// `lines[index]` (the rest of a comment's last line, `CommentBlockReader
    /// .Line.containerTail`).
    ///
    /// Text that ends in a `<!--` with no `-->` after it opens a comment
    /// block (`ContainerLine.opensComment`), as a line start would and as
    /// `CommentBlockReader` reopens one after text: the lines after the
    /// container line are that comment's up to its `-->`
    /// (`openCommentBlock`). GitHub: `<details> <!-- note⏎more⏎-->⏎
    /// <summary>X</summary>` captions "X".
    ///
    /// A layout line (#68 T3) starts with a layout tag (`layoutTags`) that
    /// `HTMLImageSyntax` does not take (a line of pictures and wrappers
    /// stays on the image path, which reports the same tags): its tags are
    /// `.layout` events, and its text is ONE `.text` event, the line as
    /// written, tags and all, where the text starts — the inline pass
    /// draws a pair as its content and a lone tag as text (K12), as it drew
    /// that line before, so `<p align="center">Hello⏎world</p>` still pairs
    /// across the soft break. A line that is one `<hr>` tag is `.rule`.
    /// `readsLayout` false (a line inside a raw-text block, `ListNesting
    /// .lineIsRawText`): a layout line is no container line, but text.
    static func containerLine(in lines: [String], at index: Int,
                              firstLine: Substring? = nil, readsLayout: Bool = true) -> ContainerLine? {
        let first = (firstLine ?? lines[index][...]).drop(while: { $0 == " " || $0 == "\t" })
        guard let reading = firstReading(of: first, readsLayout: readsLayout) else { return nil }
        var lexed: (pieces: [Piece], opensComment: Bool)
        switch reading {
        case .rule:
            // `endsInText`: the HTML block GitHub opens there goes on to the
            // blank line (kind 6), as the base read the line.
            return ContainerLine(events: [.rule], end: index + 1, opensComment: false, endsInText: true)
        case .layout(let events):
            return ContainerLine(events: events, end: index + 1, opensComment: false,
                                 endsInText: events.contains { if case .text = $0 { return true } else { return false } })
        case .container(let tags):
            lexed = tags
        }
        var end = index + 1
        if leavesSummaryOpen(lexed.pieces) {
            var next = index + 1
            while next < lines.count, next <= index + summaryLineLimit {
                let line = lines[next]
                if MarkdownRenderer.isBlankLine(line)
                    || MarkdownBlockParser.fenceOpening(MarkdownBlockParser.markerLine(line)) != nil { break }
                // A line without `<` holds no tag: not lexed.
                if line.utf8.contains(UInt8(ascii: "<")), endsSummary(tags(in: line[...]).pieces) {
                    // Lexed again as one text: a tag may run over a line break.
                    let text = ([String(first)] + lines[(index + 1)...next]).joined(separator: "\n")
                    lexed = tags(in: text[...])
                    end = next + 1
                    break
                }
                next += 1
            }
        }
        let events = events(in: lexed.pieces)
        let endsInText: Bool
        if case .text = events.last { endsInText = true } else { endsInText = false }
        return ContainerLine(events: events, end: end, opensComment: lexed.opensComment, endsInText: endsInText)
    }

    /// Whether `text` (white space before it taken off) is a container line
    /// `containerLine` reads, from the same first reading (`firstReading`):
    /// the ONE answer for the rest of a comment's last line
    /// (`CommentBlockReader`). A rest it refuses (`<p align="center">x</p>
    /// tail`, `<hr> tail`) is that comment's text to show; handed on as a
    /// container line it was dropped by both readers, which got no line
    /// back (review M2).
    static func readsAsContainerLine(_ text: Substring) -> Bool {
        firstReading(of: text.drop(while: { $0 == " " || $0 == "\t" }), readsLayout: true) != nil
    }

    /// What `containerLine` makes of a line's first line, before an open
    /// `<summary>` takes the lines below: nil when it is no container line.
    private enum FirstReading {
        /// One `<hr>` tag, white space around it.
        case rule
        /// A layout line (`layoutEvents`): its events.
        case layout([ContainerEvent])
        /// Any other container line, lexed: read by `events` (a layout-led
        /// line holding a container or summary tag, or ending in an
        /// unclosed `<!--`, too).
        case container((pieces: [Piece], opensComment: Bool))
    }

    /// The first reading of `first` (white space before it already taken
    /// off), for `containerLine` and `readsAsContainerLine` alike. Whether
    /// the line is one is decided here and nowhere else: an open summary's
    /// look-ahead only adds lines to a line already taken (its events are
    /// a container line's whatever it finds).
    private static func firstReading(of first: Substring, readsLayout: Bool) -> FirstReading? {
        guard let start = lineStart(first), readsLayout || start != .layout else { return nil }
        let lexed = tags(in: first)
        switch start {
        case .rule:
            // Only the tag (white space around it): `<hr>text` stays text.
            let onlyTheTag = !lexed.opensComment && lexed.pieces.allSatisfy { piece in
                if case .text(let text) = piece { return text.allSatisfy(\.isWhitespace) }
                return true
            } && lexed.pieces.filter({ if case .tag = $0 { return true } else { return false } }).count == 1
            return onlyTheTag ? .rule : nil
        case .layout:
            if !lexed.opensComment, let reading = layoutEvents(in: lexed.pieces, line: first) {
                // Text after a pair the line opens and closes (`<p
                // align="center">x</p> tail`): one text drawn wholly inside
                // the pair would centre what a browser leaves outside it, so
                // the line is read as it was before the tags were read
                // (review N1).
                return reading.textAfterPair ? nil : .layout(reading.events)
            }
            return .container(lexed)
        case .container:
            return .container(lexed)
        }
    }

    /// What a line starts with, for `containerLine`.
    private enum LineStart {
        /// A container tag or an opening `<summary>`.
        case container
        /// A layout tag on a line `HTMLImageSyntax` does not take.
        case layout
        /// An opening `<hr>`.
        case rule
    }

    private static func lineStart(_ text: Substring) -> LineStart? {
        guard let name = leadingName(text) else { return nil }
        // `layoutTags`, compared: no second lookup for the commonest names.
        if name == "div" || name == "p" || name == "center" || isTableTag(name) {
            // The order rule: pictures and wrapper-only lines (`<p
            // align="center">`, `<p …><img></p>`, an `<img` that goes on
            // below) are the image path's. Asked BEFORE the tag's attributes
            // are read, and a closing tag alone on its line (`</div>`, the
            // commonest layout line) is answered by its bytes: such a line
            // costs what it cost before layout tags were read (the image
            // path reads it next, as it did; review C1).
            if isLoneClosingTag(text, name: name) { return nil }
            switch HTMLImageSyntax.scan(text) {
            case .tags?, .unterminatedImage?: return nil
            case nil:
                #if DEBUG
                layoutTagReadsForTesting.add()
                #endif
                return tag(in: text, at: text.startIndex) != nil ? .layout : nil
            }
        }
        guard let tag = tag(in: text, at: text.startIndex)?.0 else { return nil }
        if containerTags[tag.name] != nil || (tag.name == summaryTag && !tag.isClosing) { return .container }
        if tag.name == ruleTag { return tag.isClosing ? nil : .rule }
        return nil
    }

    #if DEBUG
    /// Layout-led lines whose tag `lineStart` read with its attributes, per
    /// thread: none for a line the image path takes (`</div>`, `<div
    /// align="center">` alone), one for a layout line with text.
    static let layoutTagReadsForTesting = MarkdownBlockParser.ThreadCounter()
    #endif

    /// Whether `text` is `</name>` alone: spaces or tabs before the `>`
    /// and after it, nothing else. `HTMLImageSyntax.scan` reads such a line
    /// as a wrapper-only line (`.tags`) for every layout name — what
    /// `lineStart` would ask it — so it is not asked (pinned by
    /// `HTMLLayoutTests`). Any other spelling goes the long way.
    private static func isLoneClosingTag(_ text: Substring, name: String) -> Bool {
        // A bridged string has no contiguous bytes: the long way.
        text.utf8.withContiguousStorageIfAvailable { bytes -> Bool in
            func isBlank(_ byte: UInt8) -> Bool { byte == UInt8(ascii: " ") || byte == UInt8(ascii: "\t") }
            var index = 2 + name.utf8.count
            guard bytes.count > index, bytes[0] == UInt8(ascii: "<"), bytes[1] == UInt8(ascii: "/") else { return false }
            while index < bytes.count, isBlank(bytes[index]) { index += 1 }
            guard index < bytes.count, bytes[index] == UInt8(ascii: ">") else { return false }
            index += 1
            while index < bytes.count, isBlank(bytes[index]) { index += 1 }
            return index == bytes.count
        } ?? false
    }

    /// A layout line's events (`containerLine`): its layout tags, and its
    /// text — the line as written — once, where the text starts; and
    /// whether text (or an inline tag) follows a layout tag that closes one
    /// the line opened (`textAfterPair`). Nil when the line holds a
    /// container or summary tag too: such a line is read as every container
    /// line is (`events`).
    ///
    /// A table tag (`tableTags`) is a CELL BOUNDARY: the text after it is
    /// a text of its own (`cellSegments`), so each cell is its own
    /// paragraph — every layout event flushes the text above it — with the
    /// alignment of its cell, and `<td>A</td><td>B</td>` never reads "AB".
    ///
    /// Blocks side by side on a line without a table tag (`<p>one</p><p>
    /// two</p>`, v1.18): where all the line opened is closed and a layout
    /// tag opens again, the next block starts. Two of them with text are
    /// read as if written on two lines (`<p>one</p>⏎<p>two</p>`): each
    /// one's text is a text event of its own, its part of the line as
    /// written (`blockTexts`), so the close event between them ends the
    /// paragraph and two words never run into one ("onetwo"). A line with
    /// text after a pair inside a block (`<p align="center">x</p> tail`,
    /// review N1) or a picture (the image path's) is read as before; so is
    /// one with text in a single block (`<p></p><p>two</p>`: nothing runs
    /// together there). Any other line has one text, the whole line.
    private static func layoutEvents(in pieces: [Piece], line: Substring)
        -> (events: [ContainerEvent], textAfterPair: Bool)? {
        var events: [ContainerEvent] = []
        var hasText = false
        // Layout tags the line opened and has not closed yet; a pair closed.
        var openedHere = 0
        var closedPair = false
        var textAfterPair = false
        // The line's texts between its table tags; nil: no table tag, the
        // one text is the whole line. `segment`: the one being read.
        let segments = cellSegments(of: line, pieces: pieces)
        var segment = 0
        // Without a table tag: the blocks after the first, by the number of
        // the tag each starts at; each text event with its block; the
        // openers of those blocks.
        var tagNumber = 0
        var blocks: [Int] = []
        var texts: [(event: Int, block: Int)] = []
        var openers: [(event: Int, block: Int)] = []
        var holdsPicture = false
        for piece in pieces {
            switch piece {
            case .tag(let tag):
                if containerTags[tag.name] != nil || tag.name == summaryTag { return nil }
                let number = tagNumber
                tagNumber += 1
                if let layout = layoutTag(tag) {
                    if segments != nil, tableTags.contains(tag.name) {
                        // The next cell: a new text, and a pair closed in the
                        // cell before is no pair of this one.
                        segment += 1
                        hasText = false
                        openedHere = 0
                        closedPair = false
                    } else if !layout.isClosing {
                        if segments == nil, closedPair, openedHere == 0 {
                            blocks.append(number)
                            closedPair = false
                            hasText = false
                        }
                        openedHere += 1
                        if !blocks.isEmpty { openers.append((events.count, blocks.count)) }
                    } else if openedHere > 0 {
                        openedHere -= 1
                        closedPair = true
                    }
                    events.append(.layout(layout))
                    continue
                }
                if tag.name == "img" || tag.name == "picture" { holdsPicture = true }
            case .text(let text):
                if text.allSatisfy(\.isWhitespace) { continue }
            }
            if closedPair { textAfterPair = true }
            // Text, or an inline tag (`<b>`, `<a href>`, `<br>`): the line's text.
            if !hasText {
                hasText = true
                if let segments {
                    events.append(.text(segments[segment].trimmingCharacters(in: .whitespaces)))
                } else {
                    texts.append((events.count, blocks.count))
                    events.append(.text(texts.count == 1 ? line.trimmingCharacters(in: .whitespaces) : ""))
                }
            }
        }
        // No text after the first block: the line as it was always read.
        guard let last = texts.last, last.block > 0 else { return (events, textAfterPair) }
        // Text in a later block follows a closed pair: as before, unless the
        // blocks part (above).
        guard texts.count > 1, !textAfterPair, !holdsPicture,
              let parts = blockTexts(of: line, blocks: blocks, texts: texts.map(\.block))
        else { return (events, true) }
        for (text, part) in zip(texts, parts) { events[text.event] = .text(part) }
        // The `id` of a block after the first with text is that text's: the
        // inline pass marks it where the block's pair closes in it, or in
        // the lines it goes on to (`InlineAnchorAttribute`); read on the
        // line, it would stand before the line's first block
        // (`anchorPositions`). Never closed, it is no target, as before.
        for opener in openers where opener.block > texts[0].block {
            if case .layout(var tag) = events[opener.event], tag.id != nil {
                tag.id = nil
                events[opener.event] = .layout(tag)
            }
        }
        return (events, false)
    }

    /// The texts of a layout line's blocks with text (`layoutEvents`), as
    /// written: a block's from where the one before it with text ends — a
    /// block between them with no text is the next one's, as a wrapper
    /// line above it would be (and the last's, those after it) — white
    /// space around each taken off. `blocks`: the number of the tag each
    /// block after the first starts at; `texts`: the blocks with text, in
    /// order. Nil if a tag is not where the first reading found it.
    private static func blockTexts(of line: Substring, blocks: [Int], texts: [Int]) -> [String]? {
        var places: [Range<Substring.Index>]? = []
        _ = lex(line, tagRanges: &places)
        guard let places, let lastTag = blocks.last, lastTag < places.count else { return nil }
        var parts: [String] = []
        var from = line.startIndex
        for (k, block) in texts.enumerated() {
            let to = k + 1 < texts.count ? places[blocks[block]].lowerBound : line.endIndex
            parts.append(line[from..<to].trimmingCharacters(in: .whitespaces))
            from = to
        }
        return parts
    }

    /// The texts of a layout line between its table tags (`tableTags`), as
    /// written — every other tag kept for the inline pass, as a layout
    /// line's text keeps them — one more than the line has table tags; nil
    /// when `pieces` (the line's, `tags(in:)`) hold no table tag. Only such
    /// a line is lexed a second time, for the tags' places.
    private static func cellSegments(of line: Substring, pieces: [Piece]) -> [Substring]? {
        guard pieces.contains(where: { piece in
            if case .tag(let tag) = piece { return isTableTag(tag.name) }
            return false
        }) else { return nil }
        var places: [Range<Substring.Index>]? = []
        let relexed = lex(line, tagRanges: &places)
        let ranges = places ?? []
        var segments: [Substring] = []
        var start = line.startIndex
        var tagNumber = 0
        for piece in relexed.pieces {
            guard case .tag(let tag) = piece else { continue }
            defer { tagNumber += 1 }
            guard tableTags.contains(tag.name), tagNumber < ranges.count else { continue }
            segments.append(line[start..<ranges[tagNumber].lowerBound])
            start = ranges[tagNumber].upperBound
        }
        segments.append(line[start...])
        return segments
    }

    /// A container line as `containerLine` reads it.
    struct ContainerLine {
        let events: [ContainerEvent]
        /// The line after it (after the lines an open `<summary>` took).
        let end: Int
        /// Its text ends in a `<!--` with no `-->` after it: that comment
        /// goes on from `end` (`openCommentBlock`).
        let opensComment: Bool

        /// Its last event is text — a layout line: it has text — so the
        /// line ends in paragraph text (a layout line's text is read as the
        /// line was before, an HTML block's start: `ListNesting.text`). An
        /// `<hr>` line too: it is drawn as the rule, and the lines under it
        /// are read as under the HTML block start it was at the base (GitHub
        /// reads them as that block's text up to the blank line: `<hr>⏎text⏎
        /// ===` is the rule and "text ===", never a heading). The ONE answer
        /// both passes give the list nesting (`ListNesting.containerLine`) —
        /// decided by the line alone, never by what the block loop's buffer
        /// holds.
        let endsInText: Bool

        /// A layout line (`layoutEvents`): layout tags and its text, no
        /// container, summary or rule.
        var isLayoutLine: Bool {
            var sawLayout = false
            for event in events {
                switch event {
                case .layout: sawLayout = true
                case .text: continue
                default: return false
                }
            }
            return sawLayout
        }
    }

    /// Whether `line` is a container line proper (`containerLine`): it
    /// starts, after spaces and tabs, with a container tag or an opening
    /// `<summary>` (`readsAsContainerLine` answers for a text that may also
    /// be a layout or `<hr>` line). A layout line
    /// (`<p align="center">Hello`) and an `<hr>` line are read by
    /// `containerLine` too, but they start HTML blocks GitHub reads on to
    /// the blank line (kind 6), so they are no line the page takes whole
    /// (`MarkdownBlockParser.takesHTMLLine`): the text under them is that
    /// block's, never a Setext heading's — on the page, in an item, in a
    /// quote or an alert alike, as at the base.
    static func startsContainerTagLine(_ line: Substring) -> Bool {
        lineStart(line.drop(while: { $0 == " " || $0 == "\t" })) == .container
    }

    /// Whether a summary starts on the line: what `containerLine` would read
    /// as `.summary` first. The parser asks it to know whether a container
    /// still gets its caption.
    static func startsSummary(_ line: String) -> Bool {
        guard let tag = leadingTag(line.drop(while: { $0 == " " || $0 == "\t" })) else { return false }
        return tag.name == summaryTag && !tag.isClosing
    }

    /// The container or summary tag `text` starts with, nil for anything
    /// else. The name is checked before the tag is read: a line of other
    /// HTML (a multi-megabyte `<img src="data:…">`) is rejected after a few
    /// characters.
    private static func leadingTag(_ text: Substring) -> HTMLTag? {
        guard leadingName(text) != nil else { return nil }
        return tag(in: text, at: text.startIndex)?.0
    }

    /// The name of the container, summary, layout or `<hr>` tag `text`
    /// starts with, lowercased — nil for any other start, after a few
    /// characters (no tag is read).
    private static func leadingName(_ text: Substring) -> String? {
        guard text.hasPrefix("<") else { return nil }
        var nameStart = text.index(after: text.startIndex)
        if nameStart < text.endIndex, text[nameStart] == "/" { nameStart = text.index(after: nameStart) }
        let name = text[nameStart...].prefix(while: { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") })
            .lowercased()
        return leadingNames.contains(name) ? name : nil
    }

    /// The names `leadingName` takes, asked in ONE lookup per line.
    private static let leadingNames = Set(containerTags.keys).union([summaryTag, ruleTag]).union(layoutTags)

    /// Whether `pieces` leave a `<summary>` open at their end, read as
    /// `events` reads them: `</summary>` and any container tag end it.
    private static func leavesSummaryOpen(_ pieces: [Piece]) -> Bool {
        var open = false
        for case .tag(let tag) in pieces {
            if tag.name == summaryTag {
                open = !tag.isClosing
            } else if containerTags[tag.name] != nil {
                open = false
            }
        }
        return open
    }

    /// Whether a line's `pieces` end an open summary: `</summary>`, or a
    /// container tag (`leavesSummaryOpen`).
    private static func endsSummary(_ pieces: [Piece]) -> Bool {
        pieces.contains { piece in
            guard case .tag(let tag) = piece else { return false }
            return (tag.name == summaryTag && tag.isClosing) || containerTags[tag.name] != nil
        }
    }

    private static func events(in pieces: [Piece]) -> [ContainerEvent] {
        var events: [ContainerEvent] = []
        var summary: [Piece]?
        func addText(_ text: String) {
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty { events.append(.text(trimmed)) }
        }
        var pending = ""
        for piece in pieces {
            // Never bound to a local while open: a copy of the array would
            // make every append below copy it (quadratic on 100 000 tags).
            if summary != nil {
                guard case .tag(let tag) = piece, tag.name == summaryTag || containerTags[tag.name] != nil else {
                    summary!.append(piece)
                    continue
                }
                // `</summary>` closes the caption. A container tag ends it
                // too (a browser closes an open summary at `</details>`) and
                // is then read as itself below; a `<summary>` inside one is
                // more caption, as before.
                if tag.name == summaryTag, !tag.isClosing {
                    summary!.append(piece)
                    continue
                }
                events.append(.summary(summaryText(summary!)))
                summary = nil
                if tag.name == summaryTag { continue }
            }
            switch piece {
            case .text(let text):
                pending += text
            case .tag(let tag):
                if tag.name == summaryTag {
                    // A stray `</summary>` says nothing.
                    guard !tag.isClosing else { continue }
                    addText(pending)
                    pending = ""
                    summary = []
                } else if let kind = containerTags[tag.name] {
                    addText(pending)
                    pending = ""
                    events.append(tag.isClosing ? .close
                                  : .open(kind(tag), id: tag.attributes["id"].flatMap(anchorName(ofValue:))))
                } else if let layout = layoutTag(tag) {
                    // A layout tag beside a container tag (`<div
                    // align="center"><details>`): it moves the alignment too.
                    addText(pending)
                    pending = ""
                    events.append(.layout(layout))
                } else if tag.name == "sup" || tag.name == "sub" {
                    // A sub- or superscript stays one (#68 T2): written back,
                    // the inline pass draws it (dropped, "H<sub>2</sub>O"
                    // read "H 2 O").
                    pending += tag.isClosing ? "</\(tag.name)>" : "<\(tag.name)>"
                } else {
                    // Another tag between them (`<p>`, `<br>`) is dropped; its
                    // text is kept, as a browser shows it.
                    pending += " "
                }
            }
        }
        // A summary left open at the end: the rest is its text.
        if let summary { events.append(.summary(summaryText(summary))) }
        addText(pending)
        return events
    }

    /// A summary's content as Markdown inline text: the inline elements
    /// Markdown can say are said its way (`<b>`/`<strong>` `**`, `<i>`/`<em>`
    /// `*`, `<code>` a code span), `<sup>` / `<sub>` and a `<br>` are written
    /// back as themselves (the inline pass draws a script and a line break,
    /// #68 T2: dropped, "2<sup>nd</sup>" read "2 nd"; a script is written
    /// around its content as it stands, spaces and all),
    /// which the inline pass draws as a line break (as GitHub; inside
    /// `<code>` a space), any other tag is dropped and its text kept. Line
    /// breaks are spaces; runs of whitespace are one.
    ///
    /// An element is written around its TRIMMED content, its outer white
    /// space outside the markers (`<b> x </b>` is ` **x** `: `** x **` is
    /// not emphasis and drew its asterisks), and not at all when it holds
    /// nothing but white space. A code span's backtick run is longer than
    /// any run in its content and padded with a space when the content
    /// starts or ends with a backtick (CommonMark strips that space), so
    /// `<code>a`b</code>` stays one span. Inside `<code>` other elements add
    /// no markers. A closing tag closes the elements opened after its own
    /// (a browser does); a stray one is dropped; elements still open at the
    /// end are closed there.
    ///
    /// Linear: at most `summaryNestingLimit` elements are open at once
    /// (deeper ones add no markers, their closing tags are absorbed), so the
    /// stack searches and the copy of an element's text into its parent are
    /// bounded — 100 000 nested `<b>` were quadratic.
    static func summaryText(_ pieces: [Piece]) -> String {
        // The open elements, innermost last: name and the text written
        // inside it so far. The bottom entry is the caption itself.
        var open: [(name: String, text: String)] = [("", "")]
        var inCode = false
        // Opening tags past the limit or inside `<code>`, by name: their
        // closing tags close nothing.
        var ignored: [String: Int] = [:]
        func closeInnermost() {
            let element = open.removeLast()
            if element.name == "code" { inCode = false }
            open[open.count - 1].text += wrapped(element.text, in: element.name)
        }
        for piece in pieces {
            switch piece {
            case .text(let text):
                open[open.count - 1].text += text
            case .tag(let tag):
                switch tag.name {
                case "b", "strong", "i", "em", "code", "sup", "sub":
                    if !tag.isClosing {
                        if inCode || open.count > summaryNestingLimit {
                            ignored[tag.name, default: 0] += 1
                        } else {
                            open.append((tag.name, ""))
                            if tag.name == "code" { inCode = true }
                        }
                    } else if let count = ignored[tag.name], count > 0 {
                        ignored[tag.name] = count - 1
                    } else if let at = open.lastIndex(where: { $0.name == tag.name }), at > 0 {
                        while open.count > at { closeInnermost() }
                    }
                case "br" where !inCode:   // `</br>` too (`lineBreakEnd`)
                    open[open.count - 1].text += " <br> "
                default:
                    open[open.count - 1].text += " "
                }
            }
        }
        while open.count > 1 { closeInnermost() }
        return open[0].text.split(whereSeparator: { $0 == " " || $0 == "\t" || $0 == "\n" || $0 == "\r" })
            .joined(separator: " ")
    }

    /// `content` as the Markdown of the inline element `name` (`summaryText`).
    private static func wrapped(_ content: String, in name: String) -> String {
        func isSpace(_ c: Character) -> Bool { c == " " || c == "\t" || c == "\n" || c == "\r" }
        guard let first = content.firstIndex(where: { !isSpace($0) }),
              let last = content.lastIndex(where: { !isSpace($0) }) else { return content }
        if name == "sup" || name == "sub" { return "<\(name)>" + content + "</\(name)>" }
        let core = content[first...last]
        let lead = content[..<first], trail = content[content.index(after: last)...]
        let open: String, close: String
        switch name {
        case "b", "strong":
            (open, close) = ("**", "**")
        case "i", "em":
            (open, close) = ("*", "*")
        default:
            var longest = 0, run = 0
            for c in core {
                run = c == "`" ? run + 1 : 0
                longest = max(longest, run)
            }
            let fence = String(repeating: "`", count: longest + 1)
            let pad = core.first == "`" || core.last == "`" ? " " : ""
            (open, close) = (fence + pad, pad + fence)
        }
        return lead + open + core + close + trail
    }

    // MARK: Tags

    /// A piece of HTML text: a tag, or the text between tags.
    enum Piece: Equatable {
        case tag(HTMLTag)
        case text(String)
    }

    /// `text` cut into tags and the text between them. A `<` that does not
    /// start a well-formed tag is text. A complete HTML comment is nothing
    /// (`skippingInlineComment`): a tag inside it is no tag, and a container
    /// line holding only a comment beside its tags has no text
    /// (`<details> <!-- note -->`). A `<!--` with no `-->` after it ends the
    /// text (`opensComment`): what follows is that comment's, never a tag or
    /// text. Only called on container lines (they start with a container
    /// tag), never on paragraph text.
    static func tags(in text: Substring) -> (pieces: [Piece], opensComment: Bool) {
        var ranges: [Range<Substring.Index>]?
        return lex(text, tagRanges: &ranges)
    }

    /// The tags of `line` (`tags(in:)`) with where each stands, for the
    /// data-table reader (`MarkdownBlockParser.htmlDataTable`): a cell's
    /// text is the source between two table tags, its inline tags kept as
    /// written, as a Markdown cell holds them.
    static func placedTags(in line: Substring)
        -> (tags: [(tag: HTMLTag, range: Range<Substring.Index>)], opensComment: Bool) {
        var places: [Range<Substring.Index>]? = []
        let lexed = lex(line, tagRanges: &places)
        let ranges = places ?? []
        var placed: [(tag: HTMLTag, range: Range<Substring.Index>)] = []
        for piece in lexed.pieces {
            guard case .tag(let tag) = piece, placed.count < ranges.count else { continue }
            placed.append((tag: tag, range: ranges[placed.count]))
        }
        return (placed, lexed.opensComment)
    }

    /// `tags(in:)`, and — when `tagRanges` is not nil — where each tag
    /// stands in `text` (one range per `.tag` piece, in order), for a layout
    /// line's cells (`cellSegments`) and blocks (`blockTexts`), the readers
    /// that need the places.
    private static func lex(_ text: Substring, tagRanges: inout [Range<Substring.Index>]?)
        -> (pieces: [Piece], opensComment: Bool) {
        var pieces: [Piece] = []
        var plain = ""
        var opensComment = false
        var i = text.startIndex
        while i < text.endIndex {
            if text[i] == "<", Self.opensComment(text[i...]) {
                guard let rest = skippingInlineComment(text[i...]) else {
                    opensComment = true
                    break
                }
                i = rest.startIndex
                continue
            }
            if text[i] == "<", let (tag, next) = tag(in: text, at: i) {
                if !plain.isEmpty { pieces.append(.text(plain)); plain = "" }
                pieces.append(.tag(tag))
                tagRanges?.append(i..<next)
                i = next
            } else {
                plain.append(text[i])
                i = text.index(after: i)
            }
        }
        if !plain.isEmpty { pieces.append(.text(plain)) }
        return (pieces, opensComment)
    }

    /// The tag starting at `start` (a `<`) and the index after its `>`.
    ///
    /// Linear over all the tags `tags(in:)` tries, unclosed quotes included
    /// (`<details>` + 100 000 `<a b="`, pinned by `HTMLBlockParsingTests
    /// .testTheTagLexerIsLinearOnUnclosedQuotes`): a `<` outside a quoted
    /// value ends a tag, so a scan crosses another tag's start only inside
    /// a value, and a value that never closes can only start after the
    /// text's last quote of its kind.
    private static func tag(in text: Substring, at start: Substring.Index) -> (HTMLTag, Substring.Index)? {
        var i = text.index(after: start)
        func peek() -> Character? { i < text.endIndex ? text[i] : nil }
        func advance() { i = text.index(after: i) }
        func skipWhitespace() -> Bool {
            let before = i
            while let c = peek(), c == " " || c == "\t" || c == "\n" || c == "\r" { advance() }
            return i > before
        }
        func isNameStart(_ c: Character) -> Bool { c.isASCII && c.isLetter }

        let isClosing = peek() == "/"
        if isClosing { advance() }
        guard let c = peek(), isNameStart(c) else { return nil }
        let nameStart = i
        while let c = peek(), c.isASCII && (c.isLetter || c.isNumber || c == "-") { advance() }
        let name = text[nameStart..<i].lowercased()

        if isClosing {
            _ = skipWhitespace()
            guard peek() == ">" else { return nil }
            advance()
            return (HTMLTag(name: name, isClosing: true, attributes: [:]), i)
        }

        var attributes: [String: String] = [:]
        while true {
            let spaced = skipWhitespace()
            guard let c = peek() else { return nil }
            if c == ">" { advance(); break }
            if c == "/" {
                advance()
                guard peek() == ">" else { return nil }
                advance()
                break
            }
            // Attributes are separated from the name and each other by whitespace.
            guard spaced, c.isASCII, c.isLetter || c == "_" || c == ":" else { return nil }
            let attrStart = i
            while let c = peek(), c.isASCII && (c.isLetter || c.isNumber || "_.:-".contains(c)) { advance() }
            let attrName = text[attrStart..<i].lowercased()
            var value = ""
            let beforeValue = i
            _ = skipWhitespace()
            if peek() == "=" {
                advance()
                _ = skipWhitespace()
                guard let quote = peek() else { return nil }
                if quote == "\"" || quote == "'" {
                    advance()
                    let valueStart = i
                    while let c = peek(), c != quote { advance() }
                    guard peek() == quote else { return nil }
                    value = String(text[valueStart..<i])
                    advance()
                } else {
                    let valueStart = i
                    while let c = peek(), !(c == " " || c == "\t" || c == "\n" || c == "\r"
                                            || "\"'=<>`".contains(c)) { advance() }
                    guard i > valueStart else { return nil }
                    value = String(text[valueStart..<i])
                }
            } else {
                i = beforeValue
            }
            // The first occurrence wins, as in HTML.
            if attributes[attrName] == nil { attributes[attrName] = value }
        }
        return (HTMLTag(name: name, isClosing: false, attributes: attributes), i)
    }

    // MARK: Toggle links

    /// The link a container's summary text carries: a click on it toggles
    /// the container, through the text rows' ordinary link path
    /// (`MarkdownView.handleLinkActivation`). Never opened as a URL.
    static func toggleURL(for container: Int) -> URL {
        URL(string: "\(toggleScheme):\(container)")!
    }

    /// The container a `toggleURL` names; nil for any other URL.
    static func toggledContainer(_ url: URL) -> Int? {
        guard url.scheme?.lowercased() == toggleScheme else { return nil }
        return Int(url.absoluteString.dropFirst(toggleScheme.count + 1))
    }

    private static let toggleScheme = "x-quickmd-container"

    /// An `NSAttributedString` `.link` value (a URL or a string) as a URL.
    static func url(fromLink value: Any?) -> URL? {
        (value as? URL) ?? (value as? String).flatMap(URL.init(string:))
    }

    /// `text` without its toggle links (print: SwiftUI `Text` would draw
    /// them as links); every other link kept.
    static func removingToggleLinks(_ text: AttributedString) -> AttributedString {
        var text = text
        for (link, range) in text.runs[\.link] {
            if let link, toggledContainer(link) != nil { text[range].link = nil }
        }
        return text
    }

    /// The same for a copy's string (`DocumentCopyBuilder`).
    static func removeToggleLinks(from text: NSMutableAttributedString) {
        var ranges: [NSRange] = []
        text.enumerateAttribute(.link, in: NSRange(location: 0, length: text.length)) { value, range, _ in
            if let url = url(fromLink: value), toggledContainer(url) != nil { ranges.append(range) }
        }
        for range in ranges { text.removeAttribute(.link, range: range) }
    }

    // MARK: Comments

    /// The HTML comment block that starts on `lines[index]`, or nil when no
    /// comment block starts there. `contentColumn`: the content column of
    /// the list item that owns the line (`ListNesting`), 0 outside a list.
    ///
    /// CommonMark HTML block kind 2: the line starts a comment block
    /// (`commentStart`); the block ends with the first line that contains
    /// `-->` (the start line included: `<!-- note -->`, `<!-->`), or before
    /// the first line its item does not reach when no later line holds a
    /// `-->` (`CommentBlockReader.endsBefore`; `closerFollows(i)`: a line at
    /// `i` or after it holds one). A comment that never closes otherwise
    /// runs to the end of the document, as it does on GitHub.
    static func commentBlock(in lines: [String], at index: Int, contentColumn: Int = 0,
                             closerFollows: (Int) -> Bool) -> CommentBlock? {
        var reader = CommentBlockReader()
        guard let first = reader.read(lines[index], contentColumn: contentColumn) else { return nil }
        var block = CommentBlock(end: index + 1, shown: [], containerTail: nil)
        block.take(first, at: index)
        readOn(&reader, into: &block, in: lines, from: index + 1, closerFollows: closerFollows)
        return block
    }

    /// The rest of a comment block a container line left open
    /// (`ContainerLine.opensComment`), from `lines[index]` on, read as
    /// `commentBlock` reads the lines after a start. `contentColumn`: the
    /// container line's item's (`ListNesting.contentColumn(owning:)`).
    static func openCommentBlock(in lines: [String], from index: Int, contentColumn: Int,
                                 closerFollows: (Int) -> Bool) -> CommentBlock {
        var reader = CommentBlockReader(openIn: contentColumn)
        var block = CommentBlock(end: index, shown: [], containerTail: nil)
        readOn(&reader, into: &block, in: lines, from: index, closerFollows: closerFollows)
        return block
    }

    /// The lines of an open comment block from `lines[index]` on, up to the
    /// line that closes it or before the one that ends it with its item.
    private static func readOn(_ reader: inout CommentBlockReader, into block: inout CommentBlock,
                               in lines: [String], from index: Int, closerFollows: (Int) -> Bool) {
        var next = index
        while reader.isOpen, next < lines.count {
            // `read` returns nil only for a line the block does not reach;
            // the block is open, so its column is not asked.
            guard !reader.endsBefore(lines[next], closerFollows: { closerFollows(next) }),
                  let line = reader.read(lines[next], contentColumn: 0) else { break }
            block.take(line, at: next)
            next += 1
        }
        if reader.isOpen { block.end = lines.count }
    }

    /// A comment block as the block loop takes it (`commentBlock`).
    struct CommentBlock {
        /// The line after the block.
        var end: Int
        /// The text its lines show outside the comments (`CommentBlockReader
        /// .Line.shown`), by line index, each a paragraph of its own.
        var shown: [(line: Int, text: Substring)]
        /// The block's last line goes on with a container line
        /// (`CommentBlockReader.Line.containerTail`).
        var containerTail: Substring?

        fileprivate mutating func take(_ line: CommentBlockReader.Line, at position: Int) {
            if let shown = line.shown { self.shown.append((line: position, text: shown)) }
            containerTail = line.containerTail
            end = position + 1
        }
    }

    /// A comment block read line by line: the ONE rule for what starts,
    /// continues and ends one, asked by the block loop (`commentBlock`) and
    /// by the definitions pre-pass (`MarkdownBlockParser.VerbatimRegions`).
    /// Two predicates once disagreed: the pre-pass took `    <!--` (four
    /// spaces) for a comment the block loop did not see, and swallowed every
    /// link definition after it.
    ///
    /// After a closing `-->` the rest of the line is read as GitHub's HTML
    /// block holds it: complete comments and white space are nothing; a
    /// `<!--` that does not close on the line opens the block again, as a
    /// line start would (`<!-- a --> t <!-- b`); what is left is text to
    /// show (`shown`), unless the container line reader takes it
    /// (`readsAsContainerLine`: a container, summary, layout or `<hr>`
    /// line), which then reads it (`containerTail`).
    struct CommentBlockReader {
        /// What a line of a comment block holds besides its comments.
        struct Line: Equatable {
            /// Text outside the comments, drawn as a paragraph of its own
            /// (complete comments inside it are hidden by the inline pass).
            var shown: Substring?
            /// The block ended on this line and the rest is a container
            /// line (`<!-- x --><details>`, `readsAsContainerLine`).
            var containerTail: Substring?
        }

        /// A comment block is open: the next line is its text or its end.
        private(set) var isOpen = false
        /// The content column of the item that owns the open block.
        private var column = 0

        init() {}

        /// A block a container line left open, in the item whose content
        /// column is `column` (`openCommentBlock`, `VerbatimRegions`).
        init(openIn column: Int) {
            isOpen = true
            self.column = column
        }

        /// Whether the open block ends BEFORE `line`: a line that is not
        /// blank and does not reach the owning item's content column closes
        /// the item, and with it the HTML block (CommonMark: no laziness for
        /// HTML blocks) — unless `line` or a line after it holds a `-->`
        /// (`closerFollows`, asked only then): the comment then runs to the
        /// FIRST such line, whatever that line is — an arrow in prose
        /// (`Use x --> y`), `A --> B` inside a Mermaid fence (the fence's
        /// closing line then opens a code block for the rest of the
        /// document, as GitHub does after a TOP-LEVEL comment) — and the
        /// text after that `-->` is drawn (`- one⏎  <!--⏎- two⏎-->` hides
        /// "two"; with no later `-->`, `1. Step⏎    <!-- TODO⏎2. Step two`
        /// keeps item 2). A deliberate deviation: GitHub hides EVERYTHING
        /// after a comment left open in an item or a quote (its sanitizer
        /// drops the unclosed comment to the end), which would turn one
        /// forgotten `-->` into a blank rest of the document. Closes the
        /// block when it ends.
        mutating func endsBefore(_ line: String, closerFollows: () -> Bool) -> Bool {
            guard isOpen, column > 0, !MarkdownRenderer.isBlankLine(line),
                  MarkdownBlockParser.indentColumns(line) < column, !closerFollows() else { return false }
            isOpen = false
            return true
        }

        /// The line as part of a comment block, or nil when it is none (no
        /// block open, none starts). `contentColumn`: the content column of
        /// the item that owns the line, for a block that starts on it.
        /// Call `endsBefore` first for a line after an open block's.
        mutating func read(_ line: String, contentColumn: Int) -> Line? {
            let from: String.Index
            if isOpen {
                from = line.startIndex
            } else {
                guard let start = HTMLBlockSyntax.commentStart(in: line, contentColumn: contentColumn) else {
                    return nil
                }
                column = contentColumn
                // The closer may overlap the opener's dashes (`<!-->`, `<!--->`).
                from = line.utf8.index(start, offsetBy: 2)
            }
            guard let end = HTMLBlockSyntax.commentCloserEnd(in: line[...], from: from) else {
                isOpen = true
                return Line()
            }
            return rest(line[end...])
        }

        /// The rest of a line after a `-->` that closed the block.
        private mutating func rest(_ text: Substring) -> Line {
            isOpen = false
            var rest = text.drop(while: { $0 == " " || $0 == "\t" })
            while HTMLBlockSyntax.opensComment(rest) {
                guard let after = HTMLBlockSyntax.skippingInlineComment(rest) else {
                    isOpen = true   // opens again and goes on
                    return Line()
                }
                rest = after.drop(while: { $0 == " " || $0 == "\t" })
            }
            if rest.isEmpty { return Line() }
            // The container line reader's own answer (`readsAsContainerLine`):
            // a rest it would refuse is shown below, never dropped.
            if HTMLBlockSyntax.readsAsContainerLine(rest) { return Line(containerTail: rest) }
            if let opener = HTMLBlockSyntax.unclosedCommentStart(in: rest) {
                isOpen = true
                var shown = rest[..<opener]
                while let last = shown.last, last == " " || last == "\t" { shown = shown.dropLast() }
                return Line(shown: shown.isEmpty ? nil : shown)
            }
            return Line(shown: rest)
        }
    }

    /// Where `<!--` starts on `line` when the line starts a comment block —
    /// the ONE test: at most three columns of indentation past
    /// `contentColumn`, then `<!--`. The block loop and the definitions
    /// pre-pass pass the content column of the item that owns the line
    /// (`ListNesting.contentColumn(owning:)`), so `- item⏎⏎    <!--` is a
    /// comment, as on GitHub; context-free callers (`MarkdownBlockParser
    /// .startsHTMLBlock`: laziness, table and paragraph ends, footnote
    /// bodies) pass 0 — they ask about the line as given. Four columns more
    /// (a tab counts to the next multiple of 4) are indented code in
    /// CommonMark; such a line stays text here. A byte scan: a line that
    /// does not start with white space or `<` costs one byte read.
    static func commentStart(in line: String, contentColumn: Int = 0) -> String.Index? {
        let utf8 = line.utf8
        var index = utf8.startIndex
        var columns = 0
        while index < utf8.endIndex {
            let byte = utf8[index]
            if byte == UInt8(ascii: " ") {
                columns += 1
            } else if byte == UInt8(ascii: "\t") {
                columns += 4 - columns % 4
            } else {
                break
            }
            guard columns <= contentColumn + 3 else { return nil }
            index = utf8.index(after: index)
        }
        return opensComment(line[index...]) ? index : nil
    }

    /// Where the first `<!--` of `text` that has no `-->` after it starts,
    /// as the renderer's inline pass reads the text: formulas, escapes, code
    /// spans and complete comments are passed over. Nil when there is none.
    static func unclosedCommentStart(in text: Substring) -> String.Index? {
        guard text.utf8.contains(UInt8(ascii: "<")) else { return nil }
        let string = String(text)
        let utf8 = string.utf8
        let codeSpans = InlineSyntaxScanner.CodeSpanTable(string)
        var formulas = InlineMathSegmenter.Cursor(string, codeSpans: codeSpans)
        var index = string.startIndex
        while index < string.endIndex {
            let offset = utf8.distance(from: utf8.startIndex, to: index)
            if !formulas.formulas.isEmpty, let formula = formulas.formula(at: offset) {
                formulas.pass()
                index = utf8.index(utf8.startIndex, offsetBy: formula.end)
                continue
            }
            let byte = utf8[index]
            let next = utf8.index(after: index)
            if byte == UInt8(ascii: "\\"), next < string.endIndex, utf8[next] < 0x80,
               MarkdownTheme.escapableChars.contains(Character(Unicode.Scalar(utf8[next]))) {
                index = utf8.index(after: next)
                continue
            }
            if byte == UInt8(ascii: "`") {
                index = codeSpans.span(at: string[index...]).end
                continue
            }
            if byte == UInt8(ascii: "<"), opensComment(string[index...]) {
                guard let after = skippingInlineComment(string[index...]) else {
                    return text.utf8.index(text.startIndex, offsetBy: offset)
                }
                index = after.startIndex
                continue
            }
            index = next
        }
        return nil
    }

    /// Whether `line` holds a `-->` anywhere (a byte scan): a comment open
    /// before it would close there (`CommentBlockReader.endsBefore`).
    static func holdsCommentCloser(_ line: String) -> Bool {
        commentCloserEnd(in: line[...], from: line.startIndex) != nil
    }

    /// The index after an inline line break tag at the start of `text`, nil
    /// for anything else. A break is CommonMark's open tag named `br`,
    /// any case: `<br>`, `<br/>`, `<br />`, `<BR>`, with attributes
    /// (`<br class="x">`, `<br clear=all>`), white space before the `>`.
    /// Text, as on GitHub: `< br>`, `<br/ >`, `<br =x>`, `<brx>`, an
    /// unclosed tag. A closing `</br>` (`</BR>`, `</br >`) is a break too:
    /// browsers read it as `<br>` and GitHub draws one; a closing tag takes
    /// no attributes and no `/`, so `</br x>` and `</br/>` stay text.
    ///
    /// The tag is read by THE inline tag lexer, `HTMLInlineTag.scan` (one
    /// grammar for every inline tag): a tag holding a byte
    /// another inline scanner has already read on the line — `[` `]` `(`
    /// `)` a backtick, `$`, `\`, `<` — is text (constraint 23), and no scan
    /// reaches past the next `<`, so a line of unfinished tags is linear.
    /// `reach` counts the bytes looked at.
    static func lineBreakEnd(_ text: Substring, reach: inout Int) -> Substring.Index? {
        guard let tag = HTMLInlineTag.scan(text, reach: &reach), tag.meaning == .lineBreak else { return nil }
        return tag.end
    }

    /// How many `<br>` tags (`lineBreakEnd`'s) `line` holds when it holds
    /// nothing else but spaces and tabs; nil otherwise (no tag, or anything
    /// else on the line). Linear, as `lineBreakEnd` is.
    static func lineBreakCount(_ line: Substring) -> Int? {
        var count = 0
        var rest = line
        while true {
            rest = rest.drop(while: { $0 == " " || $0 == "\t" })
            guard !rest.isEmpty else { return count > 0 ? count : nil }
            guard let end = lineBreakEnd(rest) else { return nil }
            count += 1
            rest = rest[end...]
        }
    }

    static func lineBreakEnd(_ text: Substring) -> Substring.Index? {
        var reach = 0
        return lineBreakEnd(text, reach: &reach)
    }

    /// Whether `text` starts with `<!--` (bytes).
    static func opensComment(_ text: Substring) -> Bool {
        var bytes = text.utf8.makeIterator()
        return bytes.next() == UInt8(ascii: "<") && bytes.next() == UInt8(ascii: "!")
            && bytes.next() == UInt8(ascii: "-") && bytes.next() == UInt8(ascii: "-")
    }

    /// The index right after the first `-->` of `text` at or after `from`,
    /// nil when there is none. A scan over the UTF-8 bytes, linear and
    /// copy-free: it runs in the renderer's inline pass for every `<!--`.
    static func commentCloserEnd(in text: Substring, from: String.Index) -> String.Index? {
        let utf8 = text.utf8
        var index = from
        var dashes = 0
        while index < utf8.endIndex {
            let byte = utf8[index]
            index = utf8.index(after: index)
            if byte == UInt8(ascii: ">"), dashes >= 2 { return index }
            dashes = byte == UInt8(ascii: "-") ? dashes + 1 : 0
        }
        return nil
    }

    /// The `-->` searches of one text, remembered (the renderer's inline
    /// pass meets its comments left to right). A
    /// search that starts inside the stretch an earlier one crossed gets
    /// that answer without scanning again, and "no `-->` after here" holds
    /// for every later start, so searches made left to right stay linear.
    struct CommentCloserCache {
        private var from: String.Index?
        /// The end of the closer found from `from`; nil: none after `from`.
        private var end: String.Index?

        /// `commentCloserEnd(in: text, from: start)`; `text` is always the
        /// same whole text.
        mutating func closerEnd(in text: Substring, from start: String.Index) -> String.Index? {
            if let from, start >= from {
                guard let end else { return nil }
                if start <= text.utf8.index(end, offsetBy: -3) { return end }
            }
            let found = HTMLBlockSyntax.commentCloserEnd(in: text, from: start)
            from = start
            end = found
            return found
        }
    }

    /// The text after an inline HTML comment at the start of `text`, or nil
    /// when `text` does not start with a complete one.
    ///
    /// CommonMark 0.31 inline raw HTML: `<!-->`, `<!--->`, or `<!--`, then
    /// text, then the first `-->`. An unclosed `<!--` is literal text. The
    /// renderer's inline pass and `FootnoteReferenceScan` both skip a
    /// comment through it, so a `[^a]` inside one cites nothing.
    static func skippingInlineComment(_ text: Substring) -> Substring? {
        guard opensComment(text),
              let end = commentCloserEnd(in: text, from: text.utf8.index(text.startIndex, offsetBy: 2))
        else { return nil }
        return text[end...]
    }

    // MARK: - A line that is one complete tag (HTML block kind 7)

    /// Whether `marker` — a line without the spaces and tabs around it
    /// (`MarkdownBlockParser.markerLine`) — is ONE complete open or closing
    /// tag and nothing more: CommonMark's HTML block kind 7 as QuickMD has
    /// always read it (`MarkdownBlockParser.startsHTMLBlock`). Its language
    /// is the pattern it replaces, `^</?[A-Za-z][A-Za-z0-9-]*(\s[^<>]*)?/?>
    /// [ \t]*$`: `<`, an optional `/`, an ASCII letter, ASCII letters, digits
    /// and `-`; then `>`, `/>`, or ONE white-space scalar followed by
    /// anything but `<` and `>` up to the first `>`; after that `>` nothing.
    ///
    /// One byte reading, never the pattern (1.18), for two reasons:
    /// - cost: a quote whose lines alternate a lone tag and text asked the
    ///   pattern once per tag and parsed 26-32 % slower than 1.17;
    /// - one answer on every system: the pattern's depended on the regex
    ///   engine behind `String.range(of:options:.regularExpression)`. Where
    ///   this Mac's two engines (that one and `NSRegularExpression`, ICU)
    ///   agreed — every input but the two classes below, over every Unicode
    ///   scalar in each part of a tag — this answers as both. Where they
    ///   disagreed it is ONE reading over code points, with the end of the
    ///   line as the end, the same on every system:
    ///   * a line terminator after the tag (VT, FF, NEL, U+2028, U+2029;
    ///     spaces or tabs around it) makes no lone tag, as CommonMark's
    ///     condition 7 (4.6: nothing but spaces and tabs after the tag) and
    ///     as 1.17 read it on macOS 27.2 (ICU's `$` matches before one final
    ///     terminator). A CR reads so too, but no line holds one: every
    ///     entry point normalizes line endings;
    ///   * a `<` or `>` is one wherever it stands, also where it shares a
    ///     Character with its neighbour (a combining mark after it, a
    ///     prepended concatenation mark such as U+0600 before it), which
    ///     the other engine read as one Character that is neither: `<a x>
    ///     ◌́>` is no tag, `<a x؀>` is one. CommonMark makes `<a x؀>` no
    ///     tag (6.6: an attribute name is ASCII), so a Prepend scalar before
    ///     the closing `>` IS a lone tag here where it is none there: the 27
    ///     of them could only be told apart by a table, which would follow
    ///     the Unicode version.
    ///   White space after the name is the 25 scalars both engines read as
    ///   `\s` (`isTagSpace`). `HTMLBlockParsingTests
    ///   .testALoneTagIsOneCompleteTagByOneReadingOnEverySystem` pins each
    ///   part with literal answers.
    static func isCompleteTag(_ marker: Substring) -> Bool {
        let utf8 = marker.utf8
        var index = utf8.startIndex
        func byte(at index: Substring.UTF8View.Index) -> UInt8? { index < utf8.endIndex ? utf8[index] : nil }
        func isNameByte(_ byte: UInt8) -> Bool {
            (byte | 0x20) >= UInt8(ascii: "a") && (byte | 0x20) <= UInt8(ascii: "z")
                || (UInt8(ascii: "0")...UInt8(ascii: "9")).contains(byte) || byte == UInt8(ascii: "-")
        }
        guard byte(at: index) == UInt8(ascii: "<") else { return false }
        utf8.formIndex(after: &index)
        if byte(at: index) == UInt8(ascii: "/") { utf8.formIndex(after: &index) }
        guard let first = byte(at: index), (first | 0x20) >= UInt8(ascii: "a"), (first | 0x20) <= UInt8(ascii: "z")
        else { return false }
        while let next = byte(at: index), isNameByte(next) { utf8.formIndex(after: &index) }
        guard let afterName = byte(at: index) else { return false }
        switch afterName {
        case UInt8(ascii: ">"):
            break
        case UInt8(ascii: "/"):
            utf8.formIndex(after: &index)
            guard byte(at: index) == UInt8(ascii: ">") else { return false }
        default:
            // ONE white-space scalar, then up to the first `>`, never past a
            // `<` (neither byte occurs inside a multi-byte scalar).
            let scalar = marker.unicodeScalars[index]
            guard isTagSpace(scalar) else { return false }
            index = utf8.index(index, offsetBy: UTF8.width(scalar))
            while let next = byte(at: index), next != UInt8(ascii: ">") {
                guard next != UInt8(ascii: "<") else { return false }
                utf8.formIndex(after: &index)
            }
            guard index < utf8.endIndex else { return false }
        }
        utf8.formIndex(after: &index)
        while let next = byte(at: index), next == UInt8(ascii: " ") || next == UInt8(ascii: "\t") {
            utf8.formIndex(after: &index)
        }
        return index == utf8.endIndex
    }

    /// White space between a tag's name and its attributes, as
    /// `isCompleteTag` reads it: Unicode's White_Space, listed rather than
    /// asked of the OS's Unicode tables so the answer never moves — the
    /// scalars both regex engines read as `\s`.
    private static func isTagSpace(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0x09...0x0D, 0x20, 0x85, 0xA0, 0x1680, 0x2000...0x200A, 0x2028, 0x2029, 0x202F, 0x205F, 0x3000:
            return true
        default:
            return false
        }
    }
}

/// One HTML tag as written: `<name attr="value">`, `<name/>`, `</name>`.
struct HTMLTag: Equatable {
    /// Lowercased.
    let name: String
    let isClosing: Bool
    /// Lowercased attribute names → their values as written ("" for a bare
    /// attribute like `open`). Character references are not decoded.
    let attributes: [String: String]

    func hasAttribute(_ name: String) -> Bool { attributes[name] != nil }
}

/// The HTML layout containers open at a point of the page (`<p
/// align="center">`, `<div align="right">`, `<center>`; #68 T3): what the
/// block loop stamps on every block it appends there (`MarkdownBlock
/// .alignment`). Block loop only — it draws, and tells the list nesting
/// and footnote numbering nothing, so the pre-pass needs none.
///
/// HTML's rules, bounded: an opener pushes its alignment (its own `align`,
/// or the one around it); a closer pops back to the innermost open tag of
/// its name (a stray one does nothing); a block start (`<p>`, `<div>`,
/// `<center>`, `<hr>`) closes an open `<p>`, and so does the end of the
/// HTML block it is in (a blank line, `closeParagraph`: GitHub, `gh api
/// markdown` 2026-12-15: an unclosed `<p align="center">` ends there), so a
/// forgotten `</p>` never centres the rest of the document; `<div>` and
/// `<center>` stay open to their closer or the document's end. At most
/// `depthLimit` are open: deeper openers are counted per name and their
/// closers absorbed, so no closer searches more than `depthLimit` entries
/// (4000 unclosed `<div>`s cost what 16 do per line).
struct LayoutStack {
    static let depthLimit = 16
    /// `cells`: for a `<tr>`, the cells opened in it so far (O28 review:
    /// a row of pictures with captions starts at its row's FIRST cell).
    private var open: [(name: String, alignment: MarkdownBlock.Alignment, cells: Int, isStated: Bool)] = []
    private var ignored: [String: Int] = [:]

    /// The alignment of what is appended now.
    var alignment: MarkdownBlock.Alignment { open.last?.alignment ?? .natural }

    /// Something open here has an `align` of its own: its text stands where
    /// it says (`left`: at the left), never by its first letter (#83).
    var isAlignmentStated: Bool { open.last?.isStated ?? false }

    /// A table row (`<tr>`) is the innermost thing open and no cell of it
    /// has been opened yet: a row of pictures over their captions may start
    /// here (`MarkdownBlockParser.picturesOverCaptions`), so it is tried
    /// once per row, never from a later cell (O28 review: a row's
    /// captions are all its cells, and a cell after a text cell is none).
    var innermostIsFreshRow: Bool { open.last.map { $0.name == "tr" && $0.cells == 0 } ?? false }

    /// What is appended now stands in a table cell (`<td>`, `<th>`), the
    /// innermost thing open, and that cell is its row's FIRST: a picture
    /// row whose first picture is in it spans the whole row, so the row
    /// below may hold its captions (`MarkdownBlockParser.captionRow`).
    var innermostIsRowsFirstCell: Bool {
        guard open.count >= 2, let cell = open.last, HTMLBlockSyntax.isCellTag(cell.name) else { return false }
        let row = open[open.count - 2]
        return row.name == "tr" && row.cells == 1
    }

    /// A `<p>` is open (always the innermost: every block start closes it):
    /// the block loop closes it at the next blank line.
    var paragraphIsOpen: Bool {
        // Asked on every line of every document: an empty table is not hashed into.
        open.last?.name == Self.paragraph || (!ignored.isEmpty && ignored[Self.paragraph] != nil)
    }

    private static let paragraph = "p"
    private static let column = "col"

    mutating func apply(_ tag: HTMLBlockSyntax.LayoutTag) {
        // `<col>` has no closing tag (a void element): it opens nothing.
        if tag.name == Self.column { return }
        guard tag.isClosing else {
            closeParagraph()
            closeImplied(by: tag.name)
            if open.count < Self.depthLimit {
                if HTMLBlockSyntax.isCellTag(tag.name), let row = open.indices.last, open[row].name == "tr" {
                    open[row].cells += 1
                }
                open.append((tag.name, tag.alignment ?? alignment, 0, tag.alignment != nil || isAlignmentStated))
            } else {
                ignored[tag.name, default: 0] += 1
            }
            return
        }
        if let count = ignored[tag.name] {
            ignored[tag.name] = count > 1 ? count - 1 : nil
            return
        }
        guard let index = open.lastIndex(where: { $0.name == tag.name }) else { return }
        open.removeSubrange(index...)
        // Every opener past the depth limit is inside what closed (review N4).
        if !ignored.isEmpty { ignored.removeAll() }
    }

    /// HTML's omitted end tags of a table (#68 T9; `</td>` and `</tr>` may
    /// be left out, and READMEs do): a cell opener closes the open cell of
    /// its row, a row opener the open row of its table (with its cell), a
    /// section opener (`<thead>`, `<tbody>`, `<tfoot>`) the open section —
    /// each only when nothing that bounds it (the row, the table) is nearer.
    /// So a forgotten `</td>` never hands one cell's alignment to the next
    /// cell or row. The stack holds at most `depthLimit`: bounded.
    private mutating func closeImplied(by name: String) {
        let ended: (String) -> Bool
        let bounds: (String) -> Bool
        switch name {
        case "td", "th":
            ended = HTMLBlockSyntax.isCellTag
            bounds = HTMLBlockSyntax.isRowBoundaryTag
        case "tr":
            ended = { $0 == "tr" }
            bounds = { $0 == "table" || $0 == "tbody" || $0 == "thead" || $0 == "tfoot" }
        case "tbody", "thead", "tfoot":
            ended = { $0 == "tbody" || $0 == "thead" || $0 == "tfoot" }
            bounds = { $0 == "table" }
        default:
            return
        }
        guard let index = open.lastIndex(where: { ended($0.name) || bounds($0.name) }),
              ended(open[index].name) else { return }
        open.removeSubrange(index...)
    }

    /// An open `<p>` ends: at a block start (`apply`, a rule) or at the end
    /// of its HTML block (a blank line).
    mutating func closeParagraph() {
        ignored[Self.paragraph] = nil
        if open.last?.name == Self.paragraph { open.removeLast() }
    }
}
