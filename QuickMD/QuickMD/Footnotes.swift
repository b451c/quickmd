import Foundation

// MARK: - Footnotes (1.15): numbering and multi-line definitions
//
// What GitHub (cmark-gfm) does, every rule checked with `gh api markdown -f
// mode=markdown` on synthetic input (2026-11-11; the cases are the tests in
// `FootnoteTests`). The parser's definition pre-pass drives all of it:
// `FootnoteNumbering` decides the numbers, `FootnoteDefinitionBody` which
// lines belong to a definition; where its continuation lines start is the
// list item's content column the definition sits in (`ListNesting`).

/// The labels of the DEFINED footnotes a text references, in order, the
/// way `MarkdownRenderer.tryParseFootnoteRef` finds them in the text it
/// draws: a backslash escape is no reference, nor is anything in a code
/// span (CommonMark: a backtick run is closed by the next run of the SAME
/// length; an unclosed run is literal), a label runs to the first `]`, and
/// an undefined `[^x` moves on by one character — so `[^x [^a]` references
/// `a`. Emphasis and strikethrough do not hide a reference (GitHub numbers
/// `~~x[^a]~~`).
///
/// It decides "is this `[^x]` a reference" with the renderer's own code:
/// code spans through `InlineSyntaxScanner.CodeSpanTable`, a `<…>` autolink
/// (`angleAutolink`) skipped whole, the `]` from `NextClosingBracket`, and
/// links through the shared bracket stack (`LinkBrackets` + `linkTail`) — a
/// link's DESTINATION is skipped (`[t](x[^a])`: no reference, GitHub), its
/// text is not. A picture the renderer draws (`InlineSyntaxScanner.image`
/// at `![`, with the document's link definitions `references`, as
/// `tryParseImage`) is skipped whole: its alt is drawn as plain text
/// ("[Image: …]") or not at all, so `![x [^a]](y)` cites nothing (v1.17;
/// GitHub numbers it and its ↩ goes nowhere). A `![` that is no picture
/// opens like a link. Link tails are judged with the definitions too, as
/// the renderer judges them: a full reference's label is read whole, so a
/// backtick in it opens no code span (`[t][a`b] x[^1] `c` cites 1, never
/// hidden in a span), and so is a bare
/// URL (`http://a.com/`b x[^1] `c`). A formula is skipped
/// whole, as the renderer draws it before anything else
/// (`InlineMathSegmenter.Cursor`): `$x^{[^a]}$` cites nothing. So is an
/// inline HTML comment, which the renderer draws as nothing
/// (`HTMLBlockSyntax.skippingInlineComment`): `<!-- [^a] -->` cites nothing.
/// Linear in the text.
enum FootnoteReferenceScan {
    static func labels(in text: String, defined: Set<String>,
                       references: [String: String] = [:]) -> [String] {
        guard !defined.isEmpty, text.contains("[^") else { return [] }
        var labels: [String] = []
        InlineDrawnWalk.walk(text, references: references, footnote: { raw in
            let label = ReferenceLabel.normalized(raw)
            guard defined.contains(label) else { return false }
            labels.append(label)
            return true
        })
        return labels
    }
}

/// ONE walk over a text as the renderer's inline pass reads it
/// (`MarkdownRenderer.renderInlineFormatting`), for every pre-render scanner
/// that must agree with that pass on what is a reference or code: a
/// formula first (`InlineMathSegmenter.Cursor`), a backslash escape, a code
/// span (`InlineSyntaxScanner.CodeSpanTable`), an inline HTML comment
/// (`HTMLBlockSyntax.skippingInlineComment`, with the pass's own "once a
/// `<!--` finds no `-->`, none after it can"), a `<…>` autolink
/// (`angleAutolink`), a bare URL (`MarkdownRenderer.bareAutolink`, at
/// every `h` and `w` as the pass tries it: `http://a.com/`b` is the
/// link's, its backtick no code span's), a picture the renderer draws
/// (`InlineSyntaxScanner.image`, with the document's link definitions
/// `references`) — each read whole — and links through the shared bracket
/// stack (`LinkBrackets` + `linkTail`, with the same definitions): a
/// link's destination is read whole, and so is a full reference's label
/// (`[t][a`b]`, when `a`b` is defined), its text is not. Linear in the
/// text.
///
/// Its readers: the footnote references (`FootnoteReferenceScan`, which
/// answers `footnote` at each `[^`: the label up to the next `]`, true
/// when it is a reference, then read whole) and the code spans a
/// paragraph's line ends fall into (`codeSpans(in:definitions:)`: told the
/// UTF-8 offsets of each code span, its runs included; `MarkdownRenderer
/// .joinReadingCodeSpans`), which must read every unit as the renderer
/// that draws the text does — until 1.17's second round it read a full
/// reference's label, a defined footnote's label and a bare URL as text,
/// so a backtick in one paired with a later one across a hard break and
/// the break was drawn as `\`.
enum InlineDrawnWalk {
    /// What the document defines that the renderer's inline pass reads as
    /// ONE unit: its link definitions (`references`, ids as stored: a full
    /// reference's label, a reference picture) and the footnotes it
    /// numbers (`footnotes`: the listed ids, normalized, as
    /// `MarkdownRenderer.footnoteDefinitions` holds them; a `[^id]` of one
    /// is the number, read whole). The renderer that draws the text decides
    /// which: a paragraph's, a definition list's, a footnote's text and a
    /// heading's title are read with the document's (`MarkdownRenderer
    /// .inlineDefinitions`, the parser's own), a quote's or an alert's body
    /// as the definition-less renderer that draws it reads it (`none`: the
    /// parser inlined its references, `ReferenceLinks.inlined`). A
    /// footnote's number form (`[^<marker>N]`, `MarkdownRenderer
    /// .numberedFootnote`) is read whole with any.
    struct Definitions {
        let references: [String: String]
        let footnotes: Set<String>

        static let none = Definitions(references: [:], footnotes: [])

        #if DEBUG
        /// Tests: how many were built (`init`, each with its set of note
        /// ids) — a few per parse, never one per quote's body (one per
        /// body cost notes x quotes).
        static var builtForTesting = 0
        #endif

        init<Ids: Sequence>(references: [String: String], footnotes: Ids) where Ids.Element == String {
            #if DEBUG
            Self.builtForTesting += 1
            #endif
            self.references = references
            self.footnotes = Set(footnotes)
        }

        /// Whether `[^label]` is a footnote reference the renderer draws
        /// (`MarkdownRenderer.tryParseFootnoteRef`): a listed id or a
        /// number form.
        func citesFootnote(_ label: Substring) -> Bool {
            guard !label.isEmpty else { return false }
            return footnotes.contains(ReferenceLabel.normalized(label))
                || MarkdownRenderer.numberedFootnote(label) != nil
        }
    }

    /// The code spans of `text` as the renderer that reads it with
    /// `definitions` forms them, in order (UTF-8 offsets, runs included).
    static func codeSpans(in text: String, definitions: Definitions, _ codeSpan: (Range<Int>) -> Void) {
        withoutActuallyEscaping(codeSpan) { codeSpan in
            walk(text, references: definitions.references, footnote: definitions.citesFootnote, codeSpan: codeSpan)
        }
    }

    static func walk(_ text: String, references: [String: String],
                     footnote: ((Substring) -> Bool)? = nil,
                     codeSpan: ((Range<Int>) -> Void)? = nil) {
        var text = text
        text.makeContiguousUTF8()
        let utf8 = text.utf8
        let codeSpans = InlineSyntaxScanner.CodeSpanTable(text)
        let closing = InlineSyntaxScanner.NextClosingBracket(text)
        var brackets = InlineSyntaxScanner.LinkBrackets<Void>()
        var formulas = InlineMathSegmenter.Cursor(text, codeSpans: codeSpans)
        let pairs = InlineSyntaxScanner.PairTable(text, formulas: formulas.formulas)
        // The renderer keeps one per line (`InlineParse.autolinks`).
        let autolinks = MarkdownRenderer.AutolinkScan()
        // The renderer's own comment rule (`renderInlineFormatting`, `<`):
        // once a `<!--` finds no `-->`, none after it can.
        var commentCloserMissing = false
        var index = text.startIndex
        while index < text.endIndex {
            if !formulas.formulas.isEmpty,
               let formula = formulas.formula(at: utf8.distance(from: utf8.startIndex, to: index)) {
                formulas.pass()
                index = utf8.index(utf8.startIndex, offsetBy: formula.end)
                continue
            }
            let byte = utf8[index]
            let next = utf8.index(after: index)
            if byte == UInt8(ascii: "\\"), next < text.endIndex, isEscapable(utf8[next]) {
                index = utf8.index(after: next)
                continue
            }
            if byte == UInt8(ascii: "`") {
                let span = codeSpans.span(at: text[index...])
                if let codeSpan, span.content != nil {
                    codeSpan(utf8.distance(from: utf8.startIndex, to: index)..<utf8.distance(from: utf8.startIndex,
                                                                                               to: span.end))
                }
                index = span.end
                continue
            }
            if byte == UInt8(ascii: "<") {
                // An inline HTML comment is drawn as nothing: a `[^a]` in
                // it cites nothing (`HTMLBlockSyntax.skippingInlineComment`).
                if !commentCloserMissing, HTMLBlockSyntax.opensComment(text[index...]) {
                    if let rest = HTMLBlockSyntax.skippingInlineComment(text[index...]) {
                        index = rest.startIndex
                        continue
                    }
                    commentCloserMissing = true
                }
                if let autolink = InlineSyntaxScanner.angleAutolink(atStartOf: text[index...]) {
                    index = autolink.end
                    continue
                }
            }
            if byte == UInt8(ascii: "h") || byte == UInt8(ascii: "w"),
               let autolink = MarkdownRenderer.bareAutolink(text[index...], in: text, scan: autolinks) {
                index = autolink.end
                continue
            }
            if byte == UInt8(ascii: "!"), next < text.endIndex, utf8[next] == UInt8(ascii: "["),
               let image = InlineSyntaxScanner.image(atStartOf: text[index...], references: references, pairs: pairs) {
                index = image.end
                continue
            }
            if let footnote, byte == UInt8(ascii: "["), next < text.endIndex, utf8[next] == UInt8(ascii: "^") {
                let labelStart = utf8.index(after: next)
                if let close = closing.at(orAfter: labelStart), close > labelStart,
                   footnote(text[labelStart..<close]) {
                    index = utf8.index(after: close)
                    continue
                }
            }
            if byte == UInt8(ascii: "[") {
                // Opened as the renderer opens it, never as a picture's:
                // every picture it draws was taken whole above, so this `[`
                // (after a `!` too) is a link's, and a link formed inside
                // it turns it off (without that, `[t \![x](u)][a`b]` kept
                // the outer bracket and read `[a`b]` as its label, where the
                // renderer opens a code span at that backtick).
                brackets.open(labelStart: next, isImage: false, ())
            } else if byte == UInt8(ascii: "]"),
                      let (_, tail) = brackets.close(at: index, in: text, references: references, pairs: pairs) {
                switch tail {
                case .inline(_, let end), .reference(_, let end): index = end
                }
                continue
            }
            index = next
        }
    }

    /// ASCII punctuation (`MarkdownTheme.escapableChars`).
    private static func isEscapable(_ byte: UInt8) -> Bool {
        byte < 0x80 && MarkdownTheme.escapableChars.contains(Character(Unicode.Scalar(byte)))
    }
}

/// Footnote numbers by the order of each footnote's FIRST DRAWN reference
/// in the document — not by where or in which order the definitions
/// stand. A listed definition's own text is read where the definition
/// stands, so a reference inside it counts at that point (`[^a]: see[^c]`
/// above the paragraph that first cites `[^a]` gives c the lower number).
/// A reference the reader never sees counts for nothing (v1.17): one
/// inside a definition that is not listed (nothing drawn cites it, or a
/// duplicate, which is never shown) or in a picture's alt
/// (`FootnoteReferenceScan`). So a footnote cited only from such a place
/// is not listed — its ↩ would have nowhere to go. GitHub lists it (its ↩
/// points at a reference that is not on the page; checked 2026-11-27 with
/// `gh api markdown`). A footnote that is never referenced gets no number
/// and is not listed.
///
/// The parser hands it the document's kept lines (`keep`), the lines of
/// containers (`note`) and each definition's text (`noteDefinition`, with
/// its id, nil for a duplicate) in document order, and asks for the order
/// once all definitions are known — a reference may stand above its
/// definition, and a definition is listed only once something drawn cites
/// it. A paragraph is read as the renderer reads it, its soft
/// breaks joined (`MarkdownRenderer.joinSoftBreaks`): a code span may run
/// over a line break and hide a `[^a]` on the next line. A quote is read
/// as it is drawn (`keepQuoted`): its body's shown lines, so a display
/// formula's `[^b]` cites nothing (v1.17; QuickMD's rule for a `$$`
/// block and an inline formula, now in a quote too).
struct FootnoteNumbering {
    /// Where a text stands: drawn in the body, or the text of a definition
    /// (drawn only once listed; never, for a duplicate: nil).
    private enum Owner: Equatable {
        case body
        case definition(String?)
    }
    /// Texts that may hold references (`[^`), in document order.
    private var texts: [(text: String, owner: Owner)] = []
    /// The kept lines since the last break, joined when the run ends.
    private var run: [String] = []
    private var runHasReference = false
    /// The quote group being read (`keepQuoted`): its lines as the block
    /// loop's group gathers them, its level and which group it is.
    private var quote: (lines: [String], level: Int, group: Int)?
    private var quoteHasReference = false

    /// A line the block loop gets. Table rows are read alone (cells never
    /// share a code span); a blank line ends the run.
    mutating func keep(_ line: String) {
        flushQuote()
        if MarkdownRenderer.isBlankLine(line) || line.contains("|") {
            flush()
            add(line)
            return
        }
        run.append(line)
        if line.contains("[^") { runHasReference = true }
    }

    /// A line of a quote's body (`MarkdownBlockParser.DefinitionPlacement
    /// .quoteLine`): `text` as the block loop's group gathers it, the
    /// group's `level`, and which `group` it belongs to. A group is read
    /// when it ends, as the quote draws it (`quoteBodyDrawn`,
    /// `MarkdownRenderer.quotedBodyLines`): its lines of text, soft breaks
    /// joined, and its tables' cells (v1.18) — not its display formulas,
    /// which cite nothing.
    mutating func keepQuoted(_ text: String, level: Int, group: Int) {
        if quote?.group != group {
            flush()
            quote = ([], level, group)
        }
        quote?.lines.append(text)
        if text.contains("[^") { quoteHasReference = true }
    }

    /// A `<br>`-only line, which the block loop makes a hard break on the
    /// line above it: the run's last line ends in one, so nothing joins
    /// across it — the drawn rows split there too. No line of
    /// its own; nothing when the run is empty.
    mutating func lineBreak() {
        guard let last = run.indices.last else { return }
        run[last] += "  "
    }

    /// A text of the body read on its own (a container's line), after the
    /// run before it.
    mutating func note(_ text: String) {
        flush()
        add(text)
    }

    /// A drawn line of the definition of `id` (nil: a duplicate, never
    /// shown), after the run before it.
    mutating func noteDefinition(_ text: String, id: String?) {
        flush()
        add(text, owner: .definition(id))
    }

    /// The defined labels in the order of their first drawn reference;
    /// labels with none are left out. `references`: the document's link
    /// definitions (a reference picture is a picture).
    mutating func order(defined: Set<String>, references: [String: String] = [:]) -> [String] {
        flush()
        let cited = texts.map { FootnoteReferenceScan.labels(in: $0.text, defined: defined, references: references) }
        // Listed: cited by the body, then by a listed definition — one walk
        // over what each definition cites (a chain of any length is linear).
        var citedBy: [String: [String]] = [:]
        var listed = Set<String>()
        var reached: [String] = []
        for (text, labels) in zip(texts, cited) {
            switch text.owner {
            case .body: reached += labels
            case .definition(let id?): citedBy[id, default: []] += labels
            case .definition(nil): break
            }
        }
        while let label = reached.popLast() {
            if listed.insert(label).inserted { reached += citedBy[label] ?? [] }
        }
        var seen = Set<String>()
        var order: [String] = []
        for (text, labels) in zip(texts, cited) {
            switch text.owner {
            case .body: break
            case .definition(let id?) where listed.contains(id): break
            case .definition: continue
            }
            for label in labels where seen.insert(label).inserted {
                order.append(label)
            }
        }
        return order
    }

    private mutating func flush() {
        flushQuote()
        if runHasReference {
            for joined in MarkdownRenderer.joinSoftBreaks(run, definitions: .none) { add(joined) }
        }
        run.removeAll()
        runHasReference = false
    }

    private mutating func flushQuote() {
        guard let open = quote else { return }
        quote = nil
        defer { quoteHasReference = false }
        guard quoteHasReference else { return }
        let body = MarkdownBlockParser.quoteBodyDrawn(open.lines, level: open.level)
        let (raw, lines) = MarkdownRenderer.quotedBodyLinesIndexed(body, definitions: .none)
        for (line, first) in lines {
            switch line {
            case .text(let text), .heading(_, let text, _): add(text)
            case .table(let table) where table.isHTML:
                // One written in HTML: its cells, as the page notes them.
                for cell in table.headers { add(cell) }
                for row in table.rows { for cell in row { add(cell) } }
            case .table(let table):
                // A table (v1.18): its lines as the page reads a table's
                // (`keep`: each row line alone, whole) — the header line,
                // then the rows, in reading order; a reference in a cell
                // past the separator's columns counts there too.
                for index in first..<table.end { add(raw[index]) }
            default: break
            }
        }
    }

    private mutating func add(_ text: String, owner: Owner = .body) {
        if text.contains("[^") { texts.append((text, owner)) }
    }
}

// MARK: - Multi-line footnote definitions

/// The lines a footnote definition (`[^n]: text`) goes on with, read as
/// GitHub reads them (cmark-gfm's footnote container). Indents count from
/// the definition's container column — 0 at the top level, the content
/// column of the list item it sits in (`ListNesting`): GitHub counts a
/// definition's continuation indent (4) from there, so `  [^a]: x` at the
/// top level goes on at 4 columns, the same line under `- item` at 6:
/// - a line indented 4+ columns belongs to the definition, also after
///   blank lines (a new paragraph of the footnote). Inside it a fence or
///   an indented code block is code, an ATX heading, a rule or an HTML
///   block that may interrupt it (not one tag alone, kind 7) closes the
///   paragraph; at a paragraph's start a link definition
///   defines the link (as anywhere);
/// - a LAZY line — not blank, no `>`, no block starts on it
///   (`MarkdownBlockParser.startsNoBlock`; a line of `<br>` tags is inline
///   HTML, `isLineBreakLine`) — continues the footnote's OPEN
///   paragraph (also a list item's or a paragraph of link definitions
///   only). So does a `[x]: url` line under the text: a link definition
///   cannot interrupt a paragraph, it is footnote TEXT and defines nothing.
///   Nothing is lazy after an empty `[^n]:`, a code block or a heading;
/// - anything else ends the definition.
///
/// Inside the footnote the text keeps paragraph rules (soft breaks join,
/// hard breaks stay). Code lines are kept literally, one per drawn line;
/// lists and quotes nested in a footnote stay lines of text, not drawn as
/// those blocks.
struct FootnoteDefinitionBody {
    /// The content lines, indentation removed; "" separates paragraphs.
    /// A code line is backslash-escaped, ends in a hard break and keeps
    /// its indentation as no-break spaces (`codeLine`).
    private(set) var lines: [String]
    /// Columns a line needs to be the definition's (not a lazy line).
    private let contentColumn: Int
    /// The last line is paragraph text a lazy line may continue.
    private var paragraphOpen: Bool
    /// The open paragraph holds link definitions only, so far.
    private var onlyDefinitions = false
    /// A fence opened inside the footnote.
    private var fence: MarkdownBlockParser.Fence?
    /// The note's text opened a `<table>` it has not closed yet
    /// (`notesTable`): the table's own lines go on with it.
    private var tableOpen = false

    init(firstLine: String, containerColumn: Int = 0) {
        let empty = MarkdownRenderer.isBlankLine(firstLine)
        lines = empty ? [] : [firstLine]
        paragraphOpen = !empty
        contentColumn = containerColumn + 4
        notesTable(firstLine)
    }

    /// The footnote's text, paragraphs separated by an empty line.
    var content: String { lines.joined(separator: "\n") }

    enum Step: Equatable {
        /// The line is the footnote's.
        case taken
        /// The line defines a link inside the footnote (`text`: the line
        /// without the footnote's indentation, for the link pattern).
        case linkDefinition(String)
        /// The definition ended before this line; the line is the
        /// document's again.
        case ended
    }

    /// Takes the next NON-blank line. `afterBlank`: blank lines stand between
    /// it and the definition's previous line. `isLinkDefinition` records a
    /// link definition and says whether the text was one.
    mutating func take(_ line: String, afterBlank: Bool,
                       isLinkDefinition: (String) -> Bool) -> Step {
        guard MarkdownBlockParser.indentColumns(line) >= contentColumn else {
            // A lazy line, unless a block starts on it — a footnote
            // definition counted from the note's own container (an item's
            // text, `contentColumn - 4`), not the margin: `- i⏎⏎␣␣␣␣[^a]: A⏎
            // ␣␣␣␣[^b]: B` is two notes of the item (counted
            // from the margin, the second was the first one's text).
            // A `<br>` line is inline HTML in the paragraph
            // (`MarkdownBlockParser.isLineBreakLine`): more of it.
            // A line led by a table tag while the note's `<table>` is open
            // is that table's (#68 T9): `[^f]: <table>⏎<tr>…⏎</table>` is ONE
            // note, as written on one line or indented — GitHub ends the
            // note at `<tr>`, leaving it empty and the cells in the body.
            if tableOpen, !afterBlank, fence == nil, HTMLBlockSyntax.leadsWithAnyTableTag(line[...]) {
                lines.append(line)
                onlyDefinitions = false
                notesTable(line)
                return .taken
            }
            guard !afterBlank, fence == nil, paragraphOpen,
                  MarkdownBlockParser.startsNoBlock(line) || MarkdownBlockParser.isLineBreakLine(line),
                  MarkdownBlockParser.footnoteDefinitionStart(line, containerColumn: contentColumn - 4) == nil,
                  !MarkdownBlockParser.markerLine(line).hasPrefix(">") else {
                // Our cut where CommonMark goes on lazily (an `<img>` or `$$`
                // line): the backslash ending the note is a break
                // (`MarkdownBlockParser.breakBeforeCut`).
                if !afterBlank, fence == nil, paragraphOpen, !onlyDefinitions, let last = lines.indices.last,
                   lines[last].utf8.last == UInt8(ascii: "\\"), MarkdownBlockParser.cutsParagraph(line, references: [:]) {
                    MarkdownBlockParser.breakBeforeCut(&lines[last])
                }
                return .ended
            }
            if onlyDefinitions, isLinkDefinition(line) { return .linkDefinition(line) }
            lines.append(line)
            onlyDefinitions = false
            notesTable(line)
            return .taken
        }
        let text = MarkdownBlockParser.removingIndentation(line, upTo: contentColumn)
        let marker = MarkdownBlockParser.markerLine(text)
        if let open = fence {
            if afterBlank { lines.append(Self.codeLine("")) }
            if MarkdownBlockParser.closesFence(marker, open) {
                fence = nil
            } else {
                lines.append(Self.codeLine(text))
            }
            return .taken
        }
        let startsBlock = afterBlank || !paragraphOpen
        if afterBlank { separate() }
        let indent = MarkdownBlockParser.indentColumns(text)
        if startsBlock, indent >= 4 {
            // Indented code (a paragraph's own continuation never is).
            separate()
            lines.append(Self.codeLine(MarkdownBlockParser.removingIndentation(text, upTo: 4)))
            paragraphOpen = false
            onlyDefinitions = false
            return .taken
        }
        if indent < 4, let opening = MarkdownBlockParser.fenceOpening(marker) {
            separate()
            fence = opening
            paragraphOpen = false
            onlyDefinitions = false
            return .taken
        }
        if startsBlock || onlyDefinitions, isLinkDefinition(text) {
            paragraphOpen = true
            onlyDefinitions = true
            return .linkDefinition(text)
        }
        // A rule's shape four columns past the note's content is its text
        // (`MarkdownRenderer.indentedRuleAsText`).
        lines.append(MarkdownRenderer.indentedRuleAsText(text, containerColumn: 0) ?? text)
        notesTable(text)
        // A heading by the parser's one rule (`atxHeading`): up to three
        // columns past the note's own, `##` alone too; further in, the line
        // is more of the paragraph. An HTML block of kind 7 (one tag alone,
        // `<br>`) cannot interrupt the open paragraph (CommonMark): its text,
        // so a lazy line goes on after it (`[^1]: a⏎    <br>⏎b`).
        let closesParagraph = MarkdownBlockParser.atxHeading(text) != nil
            || MarkdownRenderer.isThematicBreak(text, containerColumn: 0)
            || MarkdownBlockParser.startsHTMLBlock(text, marker: marker, interruptingParagraph: !startsBlock)
        paragraphOpen = !closesParagraph
        onlyDefinitions = false
        return .taken
    }

    /// Notes whether the text line `line` the note took opens a `<table>`
    /// (`MarkdownBlockParser.leadsWithTableTag`) or closes one (`</table`,
    /// any case): what `tableOpen` says.
    private mutating func notesTable(_ line: String) {
        if !tableOpen, !MarkdownBlockParser.leadsWithTableTag(line) { return }
        let wasOpen = tableOpen
        tableOpen = line.range(of: "</table", options: .caseInsensitive) == nil
        // The table closed on a line below its opener: a line after
        // it is no lazy line of the note's paragraph (the body's, as on
        // GitHub and in 1.17): `…⏎</table>⏎See the table above.`.
        if wasOpen, !tableOpen { paragraphOpen = false }
    }

    /// A paragraph break before what comes next (none at the start).
    private mutating func separate() {
        if let last = lines.last, last != "" { lines.append("") }
    }

    /// A code line as the footnote list draws it: every character literal
    /// (ASCII punctuation backslash-escaped, so no Markdown and no footnote
    /// reference inside), the indentation as no-break spaces (the drawn
    /// lines lose their leading spaces), a hard break after it. An empty
    /// code line is dropped.
    private static func codeLine(_ text: String) -> String {
        guard !MarkdownRenderer.isBlankLine(text) else { return "" }
        var out = ""
        var leading = true
        for character in text {
            if leading, character == " " || character == "\t" {
                out += character == "\t" ? "\u{00A0}\u{00A0}\u{00A0}\u{00A0}" : "\u{00A0}"
                continue
            }
            leading = false
            if MarkdownTheme.escapableChars.contains(character) { out.append("\\") }
            out.append(character)
        }
        while out.last == " " || out.last == "\t" { out.removeLast() }
        return out + "  "
    }

    /// The footnote as the list draws it, one entry per paragraph: each
    /// paragraph's lines joined by the paragraph rules
    /// (`MarkdownRenderer.joinSoftBreaks`: a soft break is a space, a hard
    /// break the line ending the inline pass draws as the `<br>` atom),
    /// leading indentation dropped — or, for a paragraph made only of
    /// `$$…$$` formulas, each formula as a display formula (v1.17),
    /// read on the RAW lines as a quote's are
    /// (`MarkdownRenderer.quotedBodyLines`, one rule for both: a paragraph
    /// of only `<br>` lines is a line of space there, `.emptyLines`). A code
    /// line is never one: its `$` are escaped (`codeLine`). `definitions`:
    /// what the renderer drawing the note reads as one unit (the
    /// document's), so a code span the join reads is closed
    /// where that renderer closes it; `.none` while the definitions are
    /// still being read (the pre-pass's `FootnoteNumbering`, which reads
    /// the lines' references, never their separators).
    static func shownLines(of content: String,
                           definitions: InlineDrawnWalk.Definitions) -> [MarkdownRenderer.QuotedBodyLine] {
        MarkdownRenderer.quotedBodyLines(content, codeBlocks: false, definitions: definitions).compactMap { shown in
            // A note's rule line keeps the text it was: only a quote's and
            // an alert's body draws rules (1.17).
            var line = shown
            if case .rule(let source) = shown { line = .text(source) }
            guard case .text(let text) = line else { return line == .blank ? nil : line }
            guard !MarkdownRenderer.isBlankLine(text) else { return nil }
            return .text(String(text.drop(while: { $0 == " " || $0 == "\t" })))
        }
    }

    /// The footnote's drawn lines of TEXT (`shownLines` without its display
    /// formulas and lines of space): what may cite another footnote. A
    /// formula cites nothing, as a `$$` block or an inline formula does not
    /// (`FootnoteNumbering` reads these; the list draws `shownLines`).
    static func displayLines(of content: String, definitions: InlineDrawnWalk.Definitions) -> [String] {
        shownLines(of: content, definitions: definitions).compactMap { line in
            guard case .text(let text) = line else { return nil }
            return text
        }
    }
}
