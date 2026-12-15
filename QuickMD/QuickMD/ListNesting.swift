import Foundation

// MARK: - List nesting (v1.15)
//
// The block list is flat: one row per block, no tree. A list item still OWNS
// the blocks under it (CommonMark): a code block indented to the item's text,
// a second paragraph, a nested list. Only the first two need to know it — a
// nested list is drawn by the list's own text rows already — and what they
// need is WHERE the item's text starts, so they line up with it and the
// numbering goes on past them.
//
// `ListNesting` is the part of CommonMark's container model that answers
// "which item does this line belong to": a stack of the open items and their
// content columns, fed every line the block loop reads, in order. The parser
// records the answer per block (`MarkdownBlockParser.renderPendingRows` turns
// it into points once the list's widest marker is known).

/// The open list items at the line the block loop is on:
/// - an item line is nested under the nearest open item whose MARKER starts
///   two or more columns to its left, closes the others and opens itself
///   (`items`: QuickMD's drawing rule, which differs from CommonMark under a
///   parent whose text starts more than two columns after its marker);
/// - a line that starts a paragraph or a block (after a blank line, after
///   another block) belongs to the deepest open item whose content column
///   its indent reaches, and closes the deeper ones (CommonMark);
/// - a line that continues an open paragraph (soft break, lazy line, a line
///   after a hard break) changes nothing: it is in the paragraph's item.
///
/// ONE tree answers both "whom is this item line drawn under" and "who owns
/// this line or block" (1.17): what follows a nested item at its
/// parent's text is the parent's, as the drawing has it open.
///
/// O(1) per line, apart from closing items (each one closed once).
///
/// What the parser records as a block's or a paragraph's OWNER is an
/// item's `Owner`: its item line and the depth of its marker on that line
/// (`- - a` opens two items on one line, and a paragraph indented to the
/// outer one's content is the OUTER item's, at its text, not the inner
/// one's).
struct ListNesting {
    /// The item a block or a paragraph belongs to, as the parser records
    /// it: the ORIGINAL source line of its item line (how the parser finds
    /// the item's row again) and the depth of its marker on that line — 0
    /// for the line's own marker, 1… for a marker nested on it. A type of
    /// its own, never a bare line number: only
    /// `MarkdownBlockParser.renderPendingRows`'s `ownedItem` reads it.
    struct Owner: Hashable, Sendable {
        let line: Int
        let depth: Int
    }

    /// An open list item: where its marker and its content start, the
    /// ORIGINAL source line of its item line and its marker's depth on that
    /// line.
    struct Item: Equatable {
        let markerColumn: Int
        let contentColumn: Int
        let sourceLine: Int
        var depth = 0

        /// What the parser records for it.
        var owner: Owner { Owner(line: sourceLine, depth: depth) }
    }

    /// The open items, outermost first. An item line closes them by
    /// MARKER (it is nested under the nearest one whose marker starts two or
    /// more columns to its left, whatever that marker's width — `1. a⏎  - x`,
    /// two columns under `1.` and short of its text, is a sub-list, as
    /// QuickMD always drew it and counted on past it, where CommonMark ends
    /// the numbered list); every other line closes them by CONTENT column
    /// (`close(deeperThan:)`). The two rules differ under any parent whose
    /// text starts more than two columns after its marker's start: an
    /// ordered one (`1.`: three, `10.`: four) or a bullet with a wide gap
    /// (`-   a`, `-⇥a`: four), whose child `  - b` CommonMark puts after the
    /// list. Under `- a` (text two columns in) they agree. One column is a
    /// sibling (`1. a⏎ 1. b⏎  1. c` counts 1 2 3). The content columns along
    /// the stack need not grow (`100. a⏎  - x`: 5, then 4): nothing may
    /// assume they do.
    private(set) var items: [Item] = []

    #if DEBUG
    /// Tests: how many lines were read (`read(_:sourceLine:)`), every
    /// nesting counted — the work counter of the quote readers' cost.
    static var linesReadForTesting = 0
    #endif

    /// A paragraph goes on into the next line: it is not closed by a blank
    /// line or a block. A hard break does not close it (CommonMark).
    private(set) var paragraphOpen = false
    /// The open paragraph is not an item's own: only a bullet or an item
    /// numbered 1 may interrupt it (`MarkdownRenderer.canInterruptParagraph`;
    /// `joinSoftBreaks` makes any other item line its text).
    private var plainParagraph = false
    /// The item the open paragraph belongs to.
    private var paragraphOwner: Owner?
    /// The content column of the item the open paragraph is in — the item
    /// whose own paragraph it is, or the item a plain paragraph's first
    /// line reached (0: no item): what an empty item line is measured by
    /// (`MarkdownRenderer.emptyItemContinuesParagraph`).
    private var paragraphItemColumn = 0
    /// The item line whose text the open paragraph started with; nil for a
    /// plain paragraph, an empty item's first text and a definition's
    /// paragraph (`paragraphTakesItems`).
    private var paragraphItemLine: String? {
        didSet {
            paragraphItemEndsBlock = nil
            paragraphItemAwaitsDestination = false
        }
    }
    /// `MarkdownBlockParser.itemTextEndsBlock(paragraphItemLine)` once asked:
    /// a list of 20 000 `2. b` lines under `1. a` asks it once, not per line.
    private var paragraphItemEndsBlock: Bool?
    /// The open paragraph's item text is a link label alone (`1. [x]:`) and
    /// its next line is still to come: that line may hold the definition's
    /// destination (`1. [x]:⏎   http://u`), so the answer above is taken
    /// again with it (`itemTextEndsBlock(_:next:)`). A flag, not the line:
    /// this struct is copied per line read, a stored string costs every
    /// copy (+1 % on a long definition list).
    private var paragraphItemAwaitsDestination = false
    /// The source line the open paragraph started on (an item's: its item
    /// line).
    private var paragraphStart = 0
    /// The last item opened is EMPTY (`-`, `1.`) and nothing has come after
    /// it yet: its content column, line and owner. Its first text is the
    /// next line indented to that column; a blank line first ends it
    /// (CommonMark: an item may begin with at most one blank line).
    private var emptyItem: (contentColumn: Int, sourceLine: Int, owner: Owner)?

    /// The last line read opened an empty item, which has no content yet
    /// (the definitions pre-pass: no paragraph is open after it).
    var awaitsItemContent: Bool { emptyItem != nil }

    /// An HTML block runs on: CommonMark kinds 1, 6 and 7 end at the next
    /// blank line, and a line indented four columns in one is the block's,
    /// never top-level code — the README logo `<p align="center">⏎
    /// <picture>⏎    <source …>` stays a picture, `<details>⏎    x` and an
    /// MDX `<Card …>⏎    text` stay as they were (GitHub keeps the raw
    /// lines). Set by `readIndentedCode`
    /// (`MarkdownBlockParser.htmlBlockStart`), cleared by `blank`. Read by
    /// the definitions pre-pass too: a link definition that is an item's
    /// first content inside such a block is the block's raw text, never
    /// defined (`<div>⏎- [x]: u⏎</div>`, as its plain twin; GitHub,
    /// markdown-it-py keep both raw).
    private(set) var htmlBlockOpen = false

    /// The last line `readIndentedCode` read is inside a raw-text HTML
    /// block — CommonMark kind 1, `<pre>`, `<script>`, `<style>`,
    /// `<textarea>` — opened on an earlier line, whose closing tag no
    /// earlier line held: its tags are that block's text, so no layout tag
    /// is read on it (`HTMLBlockSyntax.containerLine`'s `readsLayout`, the
    /// block loop's `applyLayout`): `<pre>⏎<div align="center">⏎</pre>`
    /// centres nothing after it (review F5). Kept with `htmlBlockOpen`, by
    /// every walker that reads that, so the block loop and the pre-passes
    /// agree. Only its closing tag ends it, or the end of the item holding
    /// it (`rawTextColumn`), never a blank line (CommonMark ends kind 1
    /// there alone; GitHub keeps every line up to it raw, where QuickMD
    /// draws the lines after a blank one as Markdown), so after one left
    /// open on the page no layout tag is read to the document's end.
    private(set) var lineIsRawText = false

    /// The tag whose raw-text block is open (`lineIsRawText`), nil for none.
    private var rawTextTag: String?

    /// The content column of the item that holds the open raw-text block
    /// (0 on the page): a non-blank line that does not reach it closes the
    /// item, and the block with it (`- a⏎  <pre>⏎⏎<div align="center">`:
    /// the `<div>` line is the page's again). An HTML block has no lazy
    /// lines.
    private var rawTextColumn = 0

    /// The last line `readIndentedCode` read starts an HTML block right
    /// under paragraph text, which ends that paragraph (CommonMark kinds 1
    /// and 6 may interrupt one): the block loop ends its text run before
    /// the line — the joining (`MarkdownRenderer.joinSoftBreaksIndexed`)
    /// would make it more of that text.
    private(set) var htmlBlockEndedParagraph = false

    /// The open paragraph is an HTML block's text from one of its lines on
    /// (`MarkdownBlockParser.makesHTMLBlockText`: its first line opens any
    /// HTML block, a later one one that may interrupt a paragraph — CommonMark
    /// kinds 1 and 6). A Setext underline under it is that block's next
    /// line, never a heading's (`setextParagraph`, `itemSetextParagraph`,
    /// the quote join), so no tag is ever a heading's text: `<hr>⏎===` is the
    /// text "<hr> ===", `text⏎<hr>⏎===` "text" and that text, while
    /// `text⏎<span>⏎===` stays the heading "text <span>" (kind 7 cannot
    /// interrupt a paragraph). Set by `text` where a paragraph starts or goes
    /// on, cleared where one starts otherwise.
    private(set) var paragraphIsHTML = false

    /// The line `text` read last is an HTML block that ends on its own line
    /// (`MarkdownBlockParser.endsHTMLBlockOnItsLine`: `<pre>x</pre>`): a
    /// block of its own, so no paragraph is open after it. The block loop
    /// ends its text row with that line and the definitions pre-pass ends
    /// its run there, so the next line starts afresh in both.
    private(set) var endedHTMLBlockOnItsLine = false

    /// A line short of the open item paragraph's text column goes on with
    /// that paragraph as a lazy line (CommonMark), so an HTML line there is
    /// read as one under paragraph text — `</pre>` and a lone `<span>`
    /// (kind 7) go on with it. Set by the quote join
    /// (`MarkdownRenderer.joinSoftBreaksIndexed`), which joins such a line
    /// into the item's paragraph, as `QuoteTip` reads it. Off, such a line
    /// is read as a paragraph's first line, as the block loop starts one
    /// there (`- a⏎<span>⏎  ===` is "a", then the text "<span> ===").
    /// Without it, `> - a⏎> </pre>⏎>   ===` lost the item's heading
    /// "a </pre>" (markdown-it's too). Every nesting of a quote's body sets
    /// it — the join's, `QuoteBodyItems` (its indented code) and the body's
    /// lists — and `read` then reads such a line as that paragraph's too:
    /// without that the code reader took `</pre>` in `> 1.
    /// one⏎>\t</pre>⏎>     ===` for a block, so the underline was code where
    /// the join drew the heading "one </pre>", and `> text⏎> <span>⏎>     x`
    /// drew "x" as code (the page's twin: the text "text <span> x").
    var lazyLinesGoOn = false

    /// The item the item line `text` read last is drawn nested under — the
    /// nearest open item whose marker starts two or more columns to its left
    /// (`items`; `1. a⏎  - b`, `1. a⏎   - b`: `a`) — nil when that line was
    /// no item line or is at the top. A nested item's marker never starts
    /// left of its parent's text (`MarkdownBlockParser.ListOwners.itemParents`).
    private(set) var itemParent: Owner?

    /// The depth of the item line `text` read last — how many items it is
    /// drawn nested in (`items`; 0: a list at the top, however indented) —
    /// nil when that line was no item line. An item's list level is this
    /// depth, never its indentation over two (`ListOwners.itemLevels`): a
    /// list under `10.`, indented two, three or four columns, is as deep as
    /// one under `9.`, and four-space indents nest as two-space ones.
    private(set) var itemDepth: Int?

    /// A blank line: closes the open paragraph, never an item — but an empty
    /// item with nothing in it yet is over (`-⏎⏎  b`: `b` is no item's).
    mutating func blank() {
        paragraphOpen = false
        htmlBlockOpen = false
        lineIsRawText = false
        if emptyItem != nil, !items.isEmpty {
            items.removeLast()
        }
        emptyItem = nil
    }

    /// A line the block loop keeps as text (not blank). Returns the owner
    /// (`Item.owner`) of the item a NON-item line belongs to — the item that
    /// owns the paragraph it starts or continues — or nil: for an item line
    /// (it draws itself), a thematic break, or text outside any list.
    ///
    /// The lines are read as `MarkdownRenderer.joinSoftBreaksIndexed` joins
    /// them (change both together): an empty item opens no paragraph, the
    /// next line indented to its content column is its first text (it
    /// belongs to the item), and an empty item cannot interrupt a paragraph
    /// (`emptyItemContinuesParagraph`). A line holding nested markers
    /// (`- - x`) opens one item per marker.
    ///
    /// `opensHTMLText`: the line is an `<a href>` line the image path did
    /// not take (`MarkdownBlockParser.opensLinkAlone`; text stands between
    /// it and its `</a>`): the paragraph it starts or goes on in is an HTML
    /// block's text (`paragraphIsHTML`) — what `makesHTMLBlockText` answers
    /// for any other HTML line, which it cannot for this one: only the
    /// caller knows the image path refused it (review F2: `<a href="w">⏎
    /// text⏎</a>⏎---` is the linked text and a rule, never a heading). Asked
    /// only where it can matter.
    mutating func text(_ line: String, sourceLine: Int, opensHTMLText: @autoclosure () -> Bool = false) -> Owner? {
        // A rule's shape four columns past the content of the item the line
        // reaches is no rule (`isThematicBreak(_:containerColumn:)`).
        text(line, sourceLine: sourceLine,
             isRule: MarkdownRenderer.isThematicBreak(line, containerColumn: contentColumn(owning: line)),
             markers: MarkdownRenderer.itemMarkers(line), opensHTMLText: opensHTMLText())
    }

    /// `text(_:sourceLine:)` for a caller that has read the line already
    /// (`MarkdownRenderer.joinSoftBreaksIndexed`): whether it is a thematic
    /// break, and its `itemMarkers` — both scan the whole line, and a line
    /// can be as long as the document.
    mutating func text(_ line: String, sourceLine: Int, isRule: Bool,
                       markers readMarkers: @autoclosure () -> [ListMarker],
                       opensHTMLText: @autoclosure () -> Bool = false) -> Owner? {
        let indent = MarkdownBlockParser.indentColumns(line)
        let awaiting = emptyItem
        emptyItem = nil
        itemParent = nil
        itemDepth = nil
        endedHTMLBlockOnItsLine = false
        if isRule {
            close(deeperThan: indent)
            paragraphOpen = false
            return nil
        }
        let markers = readMarkers()
        // An HTML block that ends on its line (`<pre>x</pre>`): it ends the
        // open paragraph (kind 1 interrupts one, also where no block loop
        // ended it first: the quote join), is no paragraph's text, and no
        // paragraph is open after it. In the item its indent reaches — an
        // empty item's first content too (`-⏎  <pre>x</pre>`).
        if markers.isEmpty,
           MarkdownBlockParser.endsHTMLBlockOnItsLine(line, contentColumn: contentColumn(owning: line)) {
            let owner = block(startingAt: line)
            endedHTMLBlockOnItsLine = true
            return owner
        }
        if markers.isEmpty, let awaiting, indent >= awaiting.contentColumn {
            // The empty item's first text: its own paragraph.
            paragraphOpen = true
            plainParagraph = false
            paragraphOwner = awaiting.owner
            paragraphItemColumn = awaiting.contentColumn
            paragraphItemLine = nil
            paragraphStart = awaiting.sourceLine
            paragraphIsHTML = MarkdownBlockParser.makesHTMLBlockText(line, contentColumn: awaiting.contentColumn,
                                                                     paragraphOpen: false) || opensHTMLText()
            return paragraphOwner
        }
        let isItem: Bool
        if let outer = markers.first {
            isItem = outer.isEmpty
                ? !MarkdownRenderer.emptyItemContinuesParagraph(indent: indent, inParagraph: paragraphOpen,
                                                                ownerColumn: paragraphItemColumn)
                // Only a bullet or an item numbered 1 may interrupt a
                // paragraph the line is inside (`itemLeavesParagraph`) — a
                // plain one or an item's own (`1. a⏎   2. b` is "a 2. b",
                // CommonMark; the joining reads it so too) — if it is one
                // (`paragraphTakesItems`: `1. > q⏎   2. b` nests).
                : !(paragraphOpen && indent >= paragraphItemColumn
                    && !MarkdownRenderer.canInterruptParagraph(line) && readParagraphTakesItems())
        } else {
            isItem = false
        }
        if isItem, let innermost = markers.last {
            // Nested under the nearest marker two columns left (`items`):
            // whom the line is drawn under, and so who is open for what
            // follows it.
            while let last = items.last, last.markerColumn + 2 > indent { items.removeLast() }
            itemParent = items.last?.owner
            itemDepth = items.count
            for (depth, marker) in markers.enumerated() {
                items.append(Item(markerColumn: marker.column, contentColumn: marker.contentColumn,
                                  sourceLine: sourceLine, depth: depth))
            }
            let owner = Owner(line: sourceLine, depth: markers.count - 1)
            if innermost.isEmpty {
                paragraphOpen = false
                emptyItem = (innermost.contentColumn, sourceLine, owner)
            } else if MarkdownBlockParser.itemHeading(line) != nil {
                // Its first content is a heading (`- ## h`): a block,
                // no paragraph — nothing goes on from it lazily.
                paragraphOpen = false
            } else {
                paragraphOpen = true
                plainParagraph = false
                paragraphOwner = owner
                paragraphItemColumn = innermost.contentColumn
                paragraphItemLine = line
                paragraphItemAwaitsDestination = MarkdownBlockParser.itemTextIsLabelAlone(
                    line, textStart: innermost.textStart)
                paragraphStart = sourceLine
                paragraphIsHTML = MarkdownBlockParser.itemTextMakesHTMLBlock(line, innermost)
            }
            return nil
        }
        if paragraphOpen {
            // A line opening an HTML block that may interrupt the paragraph
            // (where no block loop ended it first: the quote join).
            if !paragraphIsHTML, opensHTMLText()
                || MarkdownBlockParser.makesHTMLBlockText(line, contentColumn: contentColumn(owning: line),
                                                          paragraphOpen: lazyLinesGoOn || indent >= paragraphItemColumn) {
                paragraphIsHTML = true
            }
            if paragraphItemAwaitsDestination, let itemLine = paragraphItemLine {
                paragraphItemAwaitsDestination = false
                paragraphItemEndsBlock = MarkdownBlockParser.itemTextEndsBlock(itemLine, next: line)
            }
            return paragraphOwner
        }
        close(deeperThan: indent)
        paragraphOpen = true
        plainParagraph = true
        paragraphOwner = items.last?.owner
        paragraphItemColumn = items.last?.contentColumn ?? 0
        paragraphItemLine = nil
        paragraphStart = sourceLine
        paragraphIsHTML = MarkdownBlockParser.makesHTMLBlockText(line, contentColumn: contentColumn(owning: line),
                                                                 paragraphOpen: false) || opensHTMLText()
        return paragraphOwner
    }

    /// The paragraph `line` (on `sourceLine`, read next) is in, as a Setext
    /// underline under it sees it: the line it started on and the content
    /// column of the item it is in (0: none). Nil when that is no paragraph
    /// a Setext underline may make a heading: an item's own text (its item
    /// line, lazy lines, an empty item's first text — headings inside items
    /// are not drawn), an empty item (`-⏎b⏎-`: `b` starts afresh), a rule,
    /// an HTML block's text (`paragraphIsHTML`: `text⏎<hr>⏎===`).
    /// Asks only: reads `line` on a copy (`opensHTMLText` as `text` takes it).
    func setextParagraph(endingWith line: String, sourceLine: Int,
                         opensHTMLText: Bool = false) -> (start: Int, ownerColumn: Int)? {
        var reading = self
        _ = reading.text(line, sourceLine: sourceLine, opensHTMLText: opensHTMLText)
        guard reading.paragraphOpen, reading.plainParagraph, !reading.paragraphIsHTML else { return nil }
        return (reading.paragraphStart, reading.paragraphItemColumn)
    }

    /// The open paragraph `line` (on `sourceLine`, read next) ends, as a
    /// Setext underline under it sees it, when that paragraph is a list
    /// item's FIRST content — the text of its item line with the lines that
    /// go on with it, or an empty item's first text: the item's line and its
    /// content column. An underline there makes the paragraph the item's
    /// heading row (`1. a⏎   ---`). Nil for every other paragraph
    /// (`setextParagraph` answers for those) and for an HTML block's text
    /// (`paragraphIsHTML`: `-⏎  <hr>⏎  ===`). Asks only (`opensHTMLText`
    /// as `text` takes it).
    func itemSetextParagraph(endingWith line: String, sourceLine: Int,
                             opensHTMLText: Bool = false) -> (itemLine: Int, contentColumn: Int)? {
        var reading = self
        _ = reading.text(line, sourceLine: sourceLine, opensHTMLText: opensHTMLText)
        guard reading.paragraphOpen, !reading.plainParagraph, !reading.paragraphIsHTML, let owner = reading.paragraphOwner,
              reading.paragraphStart == owner.line else { return nil }
        return (owner.line, reading.paragraphItemColumn)
    }

    /// Whether `line` (on `sourceLine`, read next) is an item line — no
    /// text of the open paragraph (`1. a⏎   2. b`), no rule: what the table
    /// branch and the definitions pre-pass ask before reading a header row on
    /// an item's line as that item's table (`MarkdownBlockParser
    /// .markerTable`). Asks only: reads `line` on a copy.
    func opensItem(_ line: String, sourceLine: Int) -> Bool {
        var reading = self
        return reading.text(line, sourceLine: sourceLine) == nil && reading.itemDepth != nil
    }

    /// The open paragraph became a heading (an item's first paragraph over
    /// its underline): it is over, the item goes on.
    mutating func headingEndsParagraph() {
        paragraphOpen = false
    }

    /// The content column of the item the open paragraph is in, 0 when no
    /// paragraph is open or it is in no item: what a Setext underline under
    /// it must reach (`MarkdownBlockParser.SetextUnderline`; the definitions
    /// pre-pass asks before it reads the line).
    var openParagraphColumn: Int { paragraphOpen ? paragraphItemColumn : 0 }

    /// A paragraph is open and it is an HTML block's text
    /// (`paragraphIsHTML`): an underline under it is no heading's. The
    /// definitions readers ask it before they read a line
    /// (`DefinitionPlacement.kept`), so they end a paragraph where the block
    /// loop does.
    var openParagraphIsHTML: Bool { paragraphOpen && paragraphIsHTML }

    /// Whether an item that may not interrupt a paragraph (`2. b`), at the
    /// open paragraph's item text or right of it, is that paragraph's text
    /// (`1. a⏎   2. b` is "a 2. b", CommonMark): not when the item line's
    /// text is a block that ends on its line (`MarkdownBlockParser
    /// .itemTextEndsBlock`, the one test the soft-break join and a quote's
    /// reading ask too). After `1. > q`, `1. ***`, `1.     code`,
    /// `1. [x]: u`, `1. [^n]: n` or `1. <!-- c -->` no paragraph is open:
    /// `   2. b` is a nested list from 2 (GitHub, markdown-it-py),
    /// though QuickMD draws that block as the item's text. Asked only of
    /// such an item line; true when no paragraph is open (nothing for the
    /// item to be the text of).
    var paragraphTakesItems: Bool {
        guard paragraphOpen, let itemLine = paragraphItemLine else { return true }
        return !(paragraphItemEndsBlock ?? MarkdownBlockParser.itemTextEndsBlock(itemLine))
    }

    /// `paragraphTakesItems`, keeping the answer for the next line.
    private mutating func readParagraphTakesItems() -> Bool {
        guard paragraphOpen, let itemLine = paragraphItemLine else { return true }
        let endsBlock = paragraphItemEndsBlock ?? MarkdownBlockParser.itemTextEndsBlock(itemLine)
        paragraphItemEndsBlock = endsBlock
        return !endsBlock
    }

    /// Whether `line` is an item that may not interrupt a paragraph (an
    /// empty one, or one numbered other than 1) and that the open PLAIN
    /// paragraph's item does not reach (`- a⏎⏎  b⏎1.`, `1. a⏎⏎   b⏎2. x`):
    /// the line is outside that item, so the paragraph is not there to
    /// interrupt and the line is the next item (GitHub). The block loop ends
    /// the text run before such a line (the run's own joining,
    /// `MarkdownRenderer.joinSoftBreaksIndexed`, sees only the items opened
    /// in the run), and the joining asks it of the items it reads. Asks
    /// only.
    func itemLeavesParagraph(_ line: String) -> Bool {
        guard paragraphOpen, plainParagraph, emptyItem == nil, paragraphItemColumn > 0,
              let marker = MarkdownRenderer.listMarker(line), marker.column < paragraphItemColumn else { return false }
        return !MarkdownRenderer.canInterruptParagraph(line)
    }

    /// Any line of the document, classified by itself: blank, an item or
    /// paragraph text (`text`), or the start of a block (`block`) — a
    /// fence, `$$`, heading, rule, HTML block or quote. For a quote's or an
    /// alert's body (`MarkdownRenderer.renderedQuotedBodyLines`), whose lines
    /// no block loop reads, and for the few lines of the definitions
    /// pre-pass no branch of the block loop takes apart (a quote's comment
    /// line): every other line it reports as the block loop's branch for
    /// that line reports it (`MarkdownBlockParser`'s `readKeptLine`; else
    /// this classification called a table's rows
    /// paragraph text). Returns the item the line belongs to: the one that owns
    /// the paragraph it starts or goes on with, or the one a block starting
    /// on it is in — nil for a blank line, an item line (it draws itself)
    /// and a line outside every item.
    @discardableResult
    mutating func read(_ line: String, sourceLine: Int) -> Owner? {
        #if DEBUG
        Self.linesReadForTesting += 1
        #endif
        if MarkdownRenderer.isBlankLine(line) {
            blank()
            return nil
        } else if MarkdownRenderer.isThematicBreak(line, containerColumn: contentColumn(owning: line))
                    || MarkdownBlockParser.fenceOpening(line, containerColumn: contentColumn(owning: line)) != nil {
            // A rule or a fence in the item its indent reaches (`- a⏎    ***`,
            // `1. a⏎    ````), which `startsNoBlock`, read against the margin,
            // takes for text.
            return block(startingAt: line)
        } else if MarkdownRenderer.isListItem(line)
                    || (MarkdownBlockParser.startsNoBlock(line, contentColumn: contentColumn(owning: line),
                                                          underParagraph: lazyLinesGoOn && paragraphOpen)
                        && !MarkdownBlockParser.markerLine(line).hasPrefix(">")) {
            // A quote's body (`lazyLinesGoOn`): a line opening an HTML block
            // that may not interrupt the open paragraph (kind 7: `</pre>`,
            // `<span>`) is more of it, as the join reads it, lazy or not.
            return text(line, sourceLine: sourceLine)
        } else {
            return block(startingAt: line)
        }
    }

    /// A container line (`HTMLBlockSyntax.containerLine`), read the same
    /// way by the block loop and the definitions pre-pass: a block starts on
    /// it, and when its text ends the line (`ContainerLine.endsInText`) a
    /// paragraph is open after it, which the next line goes on with (lazily
    /// too) and under which an indented line is no code. Returns the item it
    /// belongs to.
    ///
    /// A layout line an item owns (`isLayoutLine`, `ContainerLine
    /// .isLayoutLine`) moves no alignment, so the block loop's text run goes
    /// on across it (review F3). One with no text of its own
    /// (`<p align="center"><!-- c -->`) ends no paragraph here either: the
    /// items its indent does not reach close as for any line, the open
    /// paragraph goes on, as the image path's wrapper twin
    /// (`<p align="center">` alone) leaves it. Read as a block start, it
    /// closed the paragraph here while the run went on: an item under it
    /// that may not interrupt a paragraph (`5. y`) was then the run's lazy
    /// text, never ended by `itemLeavesParagraph` (review M3). One with
    /// text is a block start whose text opens a plain paragraph, as before:
    /// an outer item after it leaves that paragraph (`1. x⏎   1. a⏎
    /// <p align="center">b</p>⏎2. y`), which an item's own text would not.
    @discardableResult
    mutating func containerLine(_ line: String, sourceLine: Int, endsInText: Bool,
                                isLayoutLine: Bool) -> Owner? {
        if isLayoutLine, !endsInText {
            close(deeperThan: MarkdownBlockParser.indentColumns(line))
            if let owner = items.last?.owner { return owner }
        }
        let owner = block(startingAt: line)
        if endsInText { _ = text(line, sourceLine: sourceLine) }
        return owner
    }

    /// A link definition taken out of the text: a block start
    /// for ownership — at the margin it ends a list (`block(startingAt:)`) —
    /// and the opening text of a paragraph (CommonMark reads definitions off
    /// a paragraph's start): the next line goes on with that paragraph, so
    /// `[x]: /u⏎    code` is the text "code" (GitHub), never indented code,
    /// and the paragraph is in the item the definition stands in. Read the
    /// same by the definitions pre-pass and the block loop (constraint 21).
    mutating func definition(startingAt line: String, sourceLine: Int) {
        block(startingAt: line)
        paragraphOpen = true
        plainParagraph = true
        paragraphOwner = items.last?.owner
        paragraphItemColumn = items.last?.contentColumn ?? 0
        paragraphItemLine = nil
        paragraphStart = sourceLine
        paragraphIsHTML = false
    }

    /// A non-text block (fenced code, `$$`, heading, picture, table, quote,
    /// definition list) starting on `line`. Returns the item it belongs to.
    @discardableResult
    mutating func block(startingAt line: String) -> Owner? {
        close(deeperThan: MarkdownBlockParser.indentColumns(line))
        paragraphOpen = false
        // Inside an empty item the block is its content (it is no longer
        // empty); outside, `close` has ended the item.
        emptyItem = nil
        return items.last?.owner
    }

    /// Whether `line` opens an INDENTED code block (CommonMark): no
    /// paragraph is open (indented code cannot interrupt one: an indented
    /// line after text is more of that text), and
    /// - an open item's content column is reached by the line's indentation
    ///   (`item(reachedBy:)`, the ONE ownership rule): the line is that
    ///   item's — code only four or more columns past its content column
    ///   (`- a⏎⏎      code`); `- a⏎⏎    - x` is a nested item, not code;
    /// - no open item reaches it (no list, or the list has ended): the top
    ///   level (1.17) — four or more columns make code, whatever
    ///   the line looks like (`Intro⏎⏎    - item` is code, as on GitHub),
    ///   unless an HTML block runs on (`htmlBlockOpen`).
    /// Returns the owning item (nil at the top level) and the columns to
    /// take off every code line. When the line is no code, notes whether it
    /// opens an HTML block (`htmlBlockOpen`), which the next lines' answer
    /// depends on, and ends the items (and paragraph) it stands outside. The block loop and the definitions pre-pass both read
    /// every line they may start a block on through this, so they agree on
    /// every code block and every HTML block: a definition in such code
    /// stays code in both.
    mutating func readIndentedCode(_ line: String) -> (owner: Owner?, columns: Int)? {
        htmlBlockEndedParagraph = false
        if rawTextTag != nil, rawTextColumn > 0, MarkdownBlockParser.indentColumns(line) < rawTextColumn,
           line.utf8.contains(where: { $0 != UInt8(ascii: " ") && $0 != UInt8(ascii: "\t") }) {
            rawTextTag = nil
        }
        lineIsRawText = rawTextTag != nil
        if let tag = rawTextTag, MarkdownBlockParser.closesRawText(line, tag: tag) { rawTextTag = nil }
        if let code = indentedCode(line) { return code }
        // Kind 7 (one complete tag alone on its line) may not interrupt a
        // paragraph the line stands INSIDE: a top-level one, or an item's
        // under a line indented to that item's text. At the margin right
        // after an item's text it may, and the list ends (GitHub: cmark
        // reads that lazy line against the item's parent). A
        // `<br>`-only line under paragraph text is no HTML block start here:
        // it is that paragraph's line break (`HTMLBlockSyntax
        // .lineBreakCount`), so `- one⏎<br>⏎- two` stays one list.
        let insideParagraph = paragraphOpen && MarkdownBlockParser.indentColumns(line) >= paragraphItemColumn
        if !htmlBlockOpen, !(paragraphOpen && HTMLBlockSyntax.lineBreakCount(line[...]) != nil),
           let runsToBlankLine = MarkdownBlockParser.htmlBlockStart(line, contentColumn: contentColumn(owning: line),
                                                                    paragraphOpen: insideParagraph) {
            htmlBlockOpen = runsToBlankLine
            if runsToBlankLine, let tag = MarkdownBlockParser.rawTextOpener(line) {
                rawTextTag = tag
                rawTextColumn = contentColumn(owning: line)
            }
            // The HTML block is a block of its own: it ends the open
            // paragraph (`htmlBlockEndedParagraph`; where kind 7 may not
            // interrupt it, `htmlBlockStart` refuses it) and the items its
            // indent does not reach — `- a⏎⏎<div>` and
            // `- a⏎<div>`: the list ends, GitHub. The block loop
            // draws a line of layout tags as nothing and told the nesting
            // nothing, so a `<div>` kept the item open where a comment, a
            // picture or a table closed it; right under the item's text it
            // was joined to that text.
            htmlBlockEndedParagraph = paragraphOpen
            block(startingAt: line)
        }
        return nil
    }

    /// `readIndentedCode`'s decision alone — no HTML block is read: the
    /// columns every line of the indented code block `line` would open
    /// takes off, nil when it opens none. A quote's or an alert's body asks
    /// it (1.17, `MarkdownBlockParser.QuoteBodyItems`; it draws no HTML
    /// block). Asks only.
    func indentedCodeColumns(_ line: String) -> Int? {
        indentedCode(line)?.columns
    }

    /// The decision of `readIndentedCode`, which alone asks it.
    private func indentedCode(_ line: String) -> (owner: Owner?, columns: Int)? {
        guard !paragraphOpen, !MarkdownRenderer.isBlankLine(line) else { return nil }
        let indent = MarkdownBlockParser.indentColumns(line)
        guard let item = item(reachedBy: indent) else {
            return indent >= 4 && !htmlBlockOpen ? (nil, 4) : nil
        }
        guard indent >= item.contentColumn + 4 else { return nil }
        return (item.owner, item.contentColumn + 4)
    }

    /// The content column of the item a block starting on `line` would
    /// belong to (`item(reachedBy:)`), 0 outside every item: what an HTML
    /// comment's indentation counts from (`HTMLBlockSyntax.commentStart`),
    /// asked by the block loop and the definitions pre-pass alike, each of
    /// its own nesting, and what a definition's `: ` counts from
    /// (`MarkdownBlockParser.definitionText`). Asks only: nothing is opened
    /// or closed.
    func contentColumn(owning line: String) -> Int {
        guard !items.isEmpty else { return 0 }
        return item(reachedBy: MarkdownBlockParser.indentColumns(line))?.contentColumn ?? 0
    }

    /// The deepest open item whose content column `indent` reaches: the
    /// item a line starting a block at that indentation belongs to. The ONE
    /// "which item owns this line" rule, asked by `readIndentedCode` and
    /// `contentColumn(owning:)` (`close(deeperThan:)` leaves exactly this
    /// item last). A search from the end, never a binary one: the content
    /// columns along `items` need not grow.
    private func item(reachedBy indent: Int) -> Item? {
        items.last(where: { $0.contentColumn <= indent })
    }

    /// Items whose content the column `indent` does not reach are over —
    /// for what a paragraph, a rule or a block starting there sees, and for
    /// the item lines after it.
    private mutating func close(deeperThan indent: Int) {
        while let last = items.last, last.contentColumn > indent {
            items.removeLast()
        }
    }
}

// MARK: - List item markers (v1.17)

/// One list item marker on a line, read as CommonMark reads it: up to the
/// line's (or the outer marker's) white space, a bullet (`-`, `*`, `+`) or an
/// ordered marker (one to nine ASCII digits, then `.` or `)`), then a space,
/// a tab or the end of the line.
///
/// The ONE reader of item markers: "is this line an item, of which kind,
/// where does its marker end, where does its content start, is it empty?"
/// is answered here for the renderer (`classify` and so `isListItem`,
/// `listMarker`, `itemMarkers`, `renderLine` with its task box `taskBox`
/// (once `parseTaskList`), `orderedItem` and so `orderedMarkers`,
/// `canInterruptParagraph`, `asParagraphText`, `listItemColumn`,
/// `joinSoftBreaksIndexed`), the nesting (`ListNesting.text`) and the
/// parser (`isTermCandidate`,
/// `startsNoBlock` through `isListItem`, the row split in
/// `flushTextBuffer`, `QuoteTip`). Until 1.16 each had its own pattern:
/// bullets needed a space (not a tab), the term test knew no `)` and no
/// nine-digit cap, and a marker at the end of the line (`-`, `1.`) was no
/// item at all, so an empty item drew a literal `-` or nothing.
///
/// A hand-written scan over the UTF-8 bytes, never a regular expression:
/// it is asked about every line of a document (the parse-time budget; the
/// patterns it replaced ran on every line). A thematic break (`- - -`,
/// `* * *`) reads as a bullet here: every caller tests `isRuleRun` FIRST
/// (`MarkdownRenderer.itemMarkers` does it for the whole chain).
struct ListMarker: Equatable {
    enum Kind: Equatable {
        case bullet
        /// The number as written (leading zeros dropped) and `.` or `)`.
        case ordered(number: Int, delimiter: Character)
    }

    let kind: Kind
    /// The marker's first character.
    let start: String.Index
    /// Right after the marker (the bullet, or the digits and the delimiter).
    let end: String.Index
    /// The column the marker starts at (a tab runs to the next multiple of 4).
    let column: Int
    /// The column the item's content starts at (CommonMark): the marker's
    /// column, the marker, and the one to four columns of white space after
    /// it. Five or more (or none before the end of the line) count as one:
    /// the rest is the content's own indentation (indented code). A task
    /// item's `[ ]` is content — the box sits where the text would.
    let contentColumn: Int
    /// The first character after the white space that follows the marker:
    /// where the content starts when it is within four columns (CommonMark),
    /// the line's end when nothing follows.
    let contentStart: String.Index
    /// Where the drawn text starts (`MarkdownRenderer.drawnItem`): at the
    /// content when it is within four columns of the marker — that white
    /// space is the marker's ONE space, whatever was written (`-   a` draws
    /// as `- a`, GitHub; until 1.17 the extra spaces were drawn) — else
    /// after the marker and one space or tab: five or more columns are the
    /// content's own indentation (indented code), drawn as written.
    /// Only the drawing: `contentColumn` decides what belongs to the item.
    let textStart: String.Index
    /// Nothing but spaces and tabs after the marker: an empty item. It
    /// draws its marker, counts in its list, cannot interrupt a paragraph
    /// and opens none (CommonMark).
    let isEmpty: Bool

    /// The marker at the start of `line` (after its spaces and tabs), or nil.
    static func read(_ line: String) -> ListMarker? {
        read(line, from: line.startIndex, column: 0)
    }

    /// The marker after the spaces and tabs at `from`, which is at `column`.
    static func read(_ line: String, from: String.Index, column startColumn: Int) -> ListMarker? {
        let bytes = line.utf8
        var index = from
        var column = startColumn
        while index < bytes.endIndex, bytes[index] == space || bytes[index] == tab {
            column += bytes[index] == tab ? 4 - column % 4 : 1
            bytes.formIndex(after: &index)
        }
        guard index < bytes.endIndex else { return nil }
        let start = index
        let markerColumn = column
        let kind: Kind
        let first = bytes[index]
        if first == UInt8(ascii: "-") || first == UInt8(ascii: "*") || first == UInt8(ascii: "+") {
            kind = .bullet
            bytes.formIndex(after: &index)
            column += 1
        } else if first >= zero && first <= nine {
            // `[0-9]`, never `\d` (Unicode digits are text, GitHub).
            var number = 0
            var digits = 0
            while index < bytes.endIndex, bytes[index] >= zero, bytes[index] <= nine {
                digits += 1
                guard digits <= 9 else { return nil }
                number = number * 10 + Int(bytes[index] - zero)
                bytes.formIndex(after: &index)
            }
            guard index < bytes.endIndex,
                  bytes[index] == UInt8(ascii: ".") || bytes[index] == UInt8(ascii: ")") else { return nil }
            kind = .ordered(number: number, delimiter: bytes[index] == UInt8(ascii: ".") ? "." : ")")
            bytes.formIndex(after: &index)
            column += digits + 1
        } else {
            return nil
        }
        let end = index
        let endColumn = column
        // A marker is followed by white space or ends the line.
        guard index == bytes.endIndex || bytes[index] == space || bytes[index] == tab else { return nil }
        let afterOneSpace = index == bytes.endIndex ? index : bytes.index(after: index)
        while index < bytes.endIndex, bytes[index] == space || bytes[index] == tab {
            column += bytes[index] == tab ? 4 - column % 4 : 1
            bytes.formIndex(after: &index)
        }
        let isEmpty = index == bytes.endIndex
        let gapIsCode = column - endColumn > 4
        let contentColumn = isEmpty || gapIsCode ? endColumn + 1 : column
        return ListMarker(kind: kind, start: start, end: end, column: markerColumn, contentColumn: contentColumn,
                          contentStart: index, textStart: isEmpty || gapIsCode ? afterOneSpace : index,
                          isEmpty: isEmpty,
                          contentIsAtContentColumn: !isEmpty && !gapIsCode)
    }

    /// The content starts at `contentColumn`: one to four columns of white
    /// space after the marker, not five or more (indented code), and not
    /// an empty item.
    private let contentIsAtContentColumn: Bool

    /// The marker the item's content starts with (`- - x`, `1. - x`, `* *`:
    /// CommonMark nests a list there, drawn on the same line), or nil: when
    /// the item is empty, when its content is indented five or more columns
    /// (indented code), and when the content is a thematic break
    /// (`- * * *` is a rule inside the item; it stays the item's text here).
    func nested(in line: String) -> ListMarker? {
        guard contentIsAtContentColumn, !MarkdownRenderer.isRuleRun(line[contentStart...]) else { return nil }
        return Self.read(line, from: contentStart, column: contentColumn)
    }

    private static let space = UInt8(ascii: " ")
    private static let tab = UInt8(ascii: "\t")
    private static let zero = UInt8(ascii: "0")
    private static let nine = UInt8(ascii: "9")
}
