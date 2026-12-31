import SwiftUI

// MARK: - Block Parser

/// Parses Markdown text into discrete blocks for rendering
/// Handles: fenced code blocks, tables, images, setext headers, and text paragraphs
struct MarkdownBlockParser: Sendable {
    let theme: MarkdownTheme
    /// ⌘+ / ⌘- zoom multiplier, forwarded to the renderer.
    let fontScale: CGFloat

    // Cached renderer instance - created once per parser, not per flushTextBuffer call
    private let renderer: MarkdownRenderer

    // Static precompiled regex (avoid recompilation per parse call). An ATX
    // heading has none: `atxHeading` reads it, for every reader.
    private static let refLinkDefRegex = try! NSRegularExpression(pattern: MarkdownTheme.referenceLinkDefinitionPattern)
    private static let footnoteDefRegex = try! NSRegularExpression(pattern: MarkdownTheme.footnoteDefinitionPattern)

    init(theme: MarkdownTheme, fontScale: CGFloat = 1.0) {
        self.theme = theme
        self.fontScale = fontScale
        self.renderer = MarkdownRenderer(theme: theme, fontScale: fontScale)
    }

    /// Print/PDF convenience: Auto palette + the user's Settings fonts.
    init(colorScheme: ColorScheme) {
        self.theme = MarkdownTheme.exportTheme(for: colorScheme)
        self.fontScale = 1.0
        self.renderer = MarkdownRenderer(theme: self.theme)
    }

    /// Parse markdown text into an array of MarkdownBlock elements
    /// - Parameter markdown: Raw markdown string
    /// - Returns: Array of parsed blocks ready for rendering
    func parse(_ markdown: String) -> [MarkdownBlock] {
        parse(markdown, notCounting: [])
    }

    /// The parse, footnote references on the source lines `picturedLines`
    /// left out of the numbering. A picture draws no reference (v1.17):
    /// whatever the block loop turns into `.image` / `.imageRow`
    /// — Markdown or HTML, a linked picture, a row, a `<picture>` — is known
    /// only once the loop has decided it, after the numbering was needed.
    /// So the loop notes each pictured line whose text holds a reference to
    /// a defined footnote (an HTML alt; a Markdown picture is skipped by the
    /// scan already), and when it found one not left out yet, the document
    /// is parsed once more with it left out: the numbers then follow the
    /// first DRAWN reference. Pictures do not depend on the numbering, so
    /// the second parse draws the same pictures; a document with no such
    /// line is parsed once.
    private func parse(_ markdown: String, notCounting picturedLines: Set<Int>) -> [MarkdownBlock] {
        var blocks: [MarkdownBlock] = []
        var blockIndex = 0  // Stable index for block identity
        let allLines = markdown.components(separatedBy: "\n")
        // Whether anything here can read right to left (#83): without such
        // a character no line's side is ever looked for.
        let findsSides = TextDirection.mayHoldRightToLeft(markdown)

        // YAML frontmatter (Jekyll/Hugo/Obsidian convention): a "---" fence on
        // the VERY FIRST line, closed by "---" or "...". Rendered as a
        // properties table when `FrontMatter` reads it (flat keys, scalar
        // lists), otherwise as a neutral yaml code block — lossless. Without
        // this step the setext-H2 rule would promote the first frontmatter key
        // to a giant heading.
        var firstContentLine = 0
        if allLines.first.map(Self.markerLine) == "---" {
            var closingIndex: Int?
            var j = 1
            while j < allLines.count {
                let t = Self.markerLine(allLines[j])
                if t == "---" || t == "..." { closingIndex = j; break }
                j += 1
            }
            if let closingIndex {
                let yaml = allLines[1..<closingIndex].joined(separator: "\n")
                if !yaml.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    // Front matter starts at the opening `---`, which the branch
                    // condition pins to line 0 of the original document.
                    if let properties = FrontMatter.properties(fromYAML: yaml) {
                        // Rows built here never pass `parseTableRow`, so a `|`
                        // in a value is already one cell — nothing to escape.
                        blocks.append(.table(index: blockIndex, headers: [],
                                             rows: properties.map { [$0.key, $0.value] },
                                             alignments: [.leading, .leading], style: .properties,
                                             sourceLine: 0, isFrontMatter: true))
                    } else {
                        blocks.append(.codeBlock(index: blockIndex, code: yaml, language: "yaml", sourceLine: 0,
                                                 isFrontMatter: true))
                    }
                    blockIndex += 1
                }
                firstContentLine = closingIndex + 1
            }
        }

        // Pre-pass: collect reference link definitions and footnote definitions, filter them out
        var referenceDefinitions: [String: String] = [:]
        // In DEFINITION order here; renumbered by first reference after the
        // pre-pass (`FootnoteNumbering`).
        var footnoteDefinitions: [(id: String, content: String)] = []
        var footnoteIds = Set<String>()
        // Every text drawn as Markdown, in document order, for the numbering.
        var footnoteNumbering = FootnoteNumbering()
        // The list items open at each line (`ListNesting`, fed as the block
        // loop reads the lines, near enough for these two questions): where a
        // footnote definition's continuation lines start (the item's content
        // column), and which lines are an item's indented code — verbatim,
        // so a `[x]: url` in it stays code (GitHub).
        var definitionNesting = ListNesting()
        #if DEBUG
        // Only this parse records: one it makes on the way (a footnote's or
        // a quote's text, the second pass at the end) finds no trace.
        let nestingTrace = Self.activeNestingTrace
        if nestingTrace != nil { Self.setActiveNestingTrace(nil) }
        defer { if let nestingTrace { Self.setActiveNestingTrace(nestingTrace) } }
        #endif
        // The columns an item's indented code takes off its lines, while in it.
        var indentedCodeColumns: Int?
        // The footnote definition whose lines may go on
        // (`FootnoteDefinitionBody`): its id (nil for a duplicate, whose text
        // is not shown), its line, and the blank lines read since its last
        // line, which are the document's again if the definition ends after
        // them.
        var openFootnote: (id: String?, line: Int, body: FootnoteDefinitionBody)?
        var blanksAfterFootnote: [Int] = []
        var lines: [String] = []
        // Maps index in the filtered `lines` back to the index in `allLines`.
        // Headings carry the original line number so section copy can slice the
        // raw text without re-detecting headings itself.
        var lineMap: [Int] = []
        // Indices in `lines` of quote lines a link or footnote definition was
        // taken out of: kept as markers without text, so the block loop knows
        // the quote's paragraph they open (`DefinitionPlacement.definitionTaken`).
        var definitionLines = Set<Int>()
        // Source lines of items whose first content is a link definition the
        // pre-pass defined (`markerLinkDefinition`), and the line kept for
        // each: whole, so both nestings and the join read the item it is,
        // and drawn as its marker (`drawingItemDefinitions`).
        var itemDefinitionLines: [Int: String] = [:]
        // Whether the source line `index` or a later one holds a `-->`: a
        // comment open in an item (or a quote) then runs on to the first
        // such line, whatever it is (an arrow in prose, `A --> B` in a
        // Mermaid fence), instead of ending with its container — where
        // GitHub hides everything after it (`CommentBlockReader.endsBefore`).
        // Both passes ask it in source lines. The last line holding one is
        // found once, when first asked, so any number of comments costs one
        // scan (most documents never ask).
        var lastCommentCloserLine: Int??
        func commentCloserFollows(_ index: Int) -> Bool {
            if lastCommentCloserLine == nil {
                lastCommentCloserLine = .some(allLines.lastIndex(where: HTMLBlockSyntax.holdsCommentCloser))
            }
            guard let last = lastCommentCloserLine ?? nil else { return false }
            return last >= index
        }
        // Fenced code and `$$` blocks, read as the block loop reads them: a
        // definition inside one is that block's text (GitHub).
        var verbatim = VerbatimRegions()
        // Every fence this pass reads, by the source line it opens on: where
        // it stops — a closing line (consumed) or the end of the item that
        // holds it (the line is read afresh); none when it runs to the
        // document's end. The block loop's reader follows the record of a
        // fence it reads (`takeFencedBlock`) — ONE decision of where a fence
        // ends, the pre-pass's, also where it took a definition out or a
        // footnote's end put a blank line in the lines the loop reads. The
        // two nestings agree on every line (`NestingTrace`), so the item
        // that holds the fence is the same for both.
        var fences: [Int: FenceRecord] = [:]
        // The opening line of the fence open now.
        var openFence: Int?
        // The source line after the last row of the table this pass read
        // last (`tableEnd`): its separator and body rows are the table's,
        // reported to the nesting with its header only, as the block loop's
        // table branch reports them.
        var tableBodyEnd = 0
        // The source line after the last one a block this pass read takes
        // with its first line in the block loop — a definition list's, a
        // picture tag's spread over lines, a run of `<br>` lines: the loop's
        // nesting hears nothing of them, nor does this pass's.
        var nestingQuietUntil = 0
        // A definition list is read over the lines the
        // block loop will get — a definition this pass takes out is not
        // there, the blank it puts for a footnote's end is — and so runs
        // across them as the loop's does (`DefinitionListReader`). What is
        // taken out among a list's lines, and among the lines read past its
        // end to find it, is decided by the reader: every
        // line read as text by its own nesting, whatever list it is in —
        // so the answer never depends on where the list ends — and this
        // pass follows the reader's answers for the lines it read
        // (`DefinitionListReader.takes`), heard or not.
        var listReader: DefinitionListReader?
        // The last line the block loop keeps as paragraph text (its text
        // buffer's last line that is not blank), and the blank lines read
        // since: a `: ` line under a term there starts a definition list
        // (`trailingTermRun`). Nil after anything the loop does not keep as
        // text; a line taken out (a definition) or one the loop skips (a
        // layout tag) leaves it.
        var textAbove: String?
        var blanksBelowText = 0
        // The line over a Setext underline whose paragraph draws nothing
        // (`setextTitleDrawsNothing`): read as text, and its paragraph ends
        // with it, as the block loop's does (`titleDrewNothing`).
        var definitionTitleDrewNothing: Int?
        // `setextTitleDrawsNothing`'s answers in this parse, by title: the
        // pre-pass asks first, the block loop asks again of the same title.
        var setextTitleVerdicts = SetextTitleVerdicts()
        // `htmlHeading`'s readings in this parse, by source line: the
        // pre-pass reads an opener, the block loop takes its reading.
        var htmlHeadingReads = HTMLHeadingReads()
        // `imageParagraph` is not tried again before this line, as in the
        // block loop (its `imageParagraphSkip`).
        var picturesTriedUntil = 0
        let allNextMath = Self.nextMathLines(allLines)
        // A link definition cannot interrupt a paragraph (`DefinitionPlacement`).
        var placement = DefinitionPlacement()
        #if DEBUG
        placement.trace = nestingTrace
        #endif
        // The source line after the last one a link definition took: its
        // destination or title may stand on the lines below it
        // (`linkDefinitionLines`).
        var linkDefinitionEnd = 0
        // Those lines: the definition's paragraph text, never a block start
        // (a lazy one at the margin keeps its item open, GitHub), so the
        // block loop skips them where it tells the nesting about the lines
        // this pass took out.
        var definitionContinuations = Set<Int>()
        // The lines a footnote definition goes on with (its text, read into
        // `FootnoteDefinitionBody`): no block starts on them, for this
        // pass's nesting as for the block loop's.
        var footnoteContinuations = Set<Int>()
        // The source lines of footnote definitions the pre-pass put a blank
        // line in place of (`closeFootnote`): each started a block there.
        var footnoteBlanks = Set<Int>()
        // The source lines of the link definitions taken out (not a quote's,
        // which stay as markers): each opens the paragraph the definition is
        // read from (`ListNesting.definition`), so the block loop tells the
        // nesting the same where it reports the lines this pass took out.
        var linkDefinitionStarts = Set<Int>()
        // Where a definition this pass took out (a line without `>`) ended an
        // open quote (`DefinitionPlacement.definition`): the index in `lines`
        // of the line kept next. The block loop never sees the definition's
        // line, so it ends the quote's group there too — `> ```⏎> x⏎[r]: u⏎
        // > y` is two quotes, `[r]` defined between them (CommonMark: no
        // lazy line goes on with a fence; a footnote definition interrupts a
        // paragraph, GitHub). A link definition never ends a quote's open
        // paragraph: there it is lazy text (`linkDefinitionText`).
        var quoteEndsBefore = Set<Int>()
        // A link definition: the FIRST of a label wins (CommonMark, GitHub),
        // character references in the destination decoded, as in an inline
        // link's (`InlineSyntaxScanner.unescaped`). False when `text` is none.
        func defineLink(_ text: String) -> Bool {
            guard let link = Self.linkDefinition(in: text) else { return false }
            if referenceDefinitions[link.label] == nil {
                referenceDefinitions[link.label] = HTMLEntities.decode(String(link.destination))
            }
            return true
        }
        // The open footnote definition is complete: store its text (first
        // definition of an id only; its references count once it is listed,
        // a duplicate's never), give the blank lines after it back.
        // `ending`: the line that ended it.
        func closeFootnote(ending: String?) {
            guard let open = openFootnote else { return }
            if let id = open.id {
                footnoteDefinitions.append((id: id, content: open.body.content))
            }
            for drawn in FootnoteDefinitionBody.displayLines(of: open.body.content, definitions: .none) {
                footnoteNumbering.noteDefinition(drawn, id: open.id)
            }
            openFootnote = nil
            // A definition that interrupted a paragraph ends it (GitHub): the
            // line after it must not continue that paragraph as a Setext
            // underline (`---`), an item that cannot interrupt one
            // (`1984. y`), or text after an empty `[^n]:`. A blank line
            // where the definition stood says so to the block loop.
            if blanksAfterFootnote.isEmpty, let ending, let previous = lines.last,
               !MarkdownRenderer.isBlankLine(previous), Self.wouldContinueParagraph(ending) {
                blanksAfterFootnote.append(open.line)
                footnoteBlanks.insert(open.line)
            }
            for blank in blanksAfterFootnote {
                lines.append(blank == open.line ? "" : allLines[blank])
                lineMap.append(blank)
                placement.kept("")
                footnoteNumbering.keep("")
                // A blank among the lines of a block that started above
                // (a definition list's, `nestingQuietUntil`) is that block's:
                // the block loop's nesting hears nothing of it (when only
                // the pre-pass's heard it, an indented item line
                // after the list was code for it, an item for the loop).
                if blank >= nestingQuietUntil { definitionNesting.blank() }
                blanksBelowText += 1
            }
            blanksAfterFootnote.removeAll()
        }
        // A footnote definition starts: the FIRST definition of an id wins
        // (GitHub drops a later one from the list too).
        // `column`: the content column a definition list's reader decided
        // (`DefinitionListReader.takes`).
        func startFootnote(id: String, firstLine: String, at index: Int, column decided: Int? = nil) {
            closeFootnote(ending: allLines[index])
            let isNew = footnoteIds.insert(id).inserted
            definitionNesting.block(startingAt: allLines[index])
            let column = decided ?? definitionNesting.items.last?.contentColumn ?? 0
            openFootnote = (id: isNew ? id : nil, line: index,
                            body: FootnoteDefinitionBody(firstLine: firstLine, containerColumn: column))
        }
        // A container line counts what it DRAWS (`HTMLBlockSyntax
        // .containerLine`): its caption and its text, as the block loop
        // renders them — never its raw tags, so a `[^b]` in a summary's
        // `<code>` cites nothing. The lines a summary takes below it are
        // noted as nothing (`containerLinesNotedUntil`).
        var containerLinesNotedUntil = 0
        // The last line of the HTML heading read last (`htmlHeading`): kept,
        // it ends the heading row for `placement` as an ATX heading's line
        // does (`DefinitionPlacement.headingRow`).
        var htmlHeadingLastLine = -1
        // The data tables written in HTML this pass read (`htmlDataTable`),
        // by their opener's source line: the block loop takes THIS reading,
        // so each opener is read once for both passes.
        var htmlTables: [Int: HTMLDataTable] = [:]
        // Where a `</table>` ends a line, as far as this pass has looked
        // (`TableCloserSearch`): an opener with none before its blank line
        // is no data table, and is never read as one.
        var tableClosers = TableCloserSearch()
        // A container line's text ended in an unclosed `<!--`: the comment
        // block opens at that line, in the line's item (as the block loop's
        // `takeContainerLine` reads it).
        var commentOpensAt: (line: Int, column: Int)?
        // A container line, read as the block loop reads it: what it draws
        // is noted, the nesting is told as `takeContainerLine` tells its own
        // (`ListNesting.containerLine`), and a comment its text leaves open
        // opens where that one does. False when `line` is none.
        func readContainerLine(at index: Int, line: String, firstLine: Substring? = nil,
                               readsLayout: Bool = true) -> Bool {
            guard let html = HTMLBlockSyntax.containerLine(in: allLines, at: index, firstLine: firstLine,
                                                           readsLayout: readsLayout) else {
                return false
            }
            footnoteNumbering.note("")
            // Asked first, as the block loop asks it (the numbering never
            // reads the nesting): a layout line no item owns draws its
            // pictures, never their attributes (`takeContainerLine`, D2).
            let isLayoutLine = html.isLayoutLine
            let owner = definitionNesting.containerLine(line, sourceLine: index, endsInText: html.endsInText,
                                                        isLayoutLine: isLayoutLine)
            for event in html.events {
                switch event {
                case .summary(let caption): footnoteNumbering.note(caption)
                case .text(let text):
                    if owner == nil, isLayoutLine, let pieces = HTMLImageSyntax.pictureSplit(text[...]) {
                        for case .text(let part) in pieces {
                            footnoteNumbering.note(MarkdownRenderer.asParagraphLine(part))
                        }
                    } else {
                        footnoteNumbering.note(MarkdownRenderer.asParagraphLine(text))
                    }
                default: break
                }
            }
            containerLinesNotedUntil = html.end
            if html.opensComment {
                commentOpensAt = (html.end, definitionNesting.contentColumn(owning: line))
            }
            return true
        }
        // The block loop's Setext branches take `line` (on `index`) with the
        // underline below it (`nextUnderline`): an item's first paragraph
        // over an underline at its text, any other paragraph over one it
        // reaches — not one or two dashes under a definition with a term
        // above (`Term⏎: def⏎-`, `termAbove`), which the definition-list
        // branch takes. The same questions of the same nesting.
        func setextTakes(_ line: String, at index: Int, column: Int, termAbove: () -> Bool) -> Bool {
            // The underline first: a byte scan of the next line, which ends
            // the question for nearly every line.
            guard index + 1 < allLines.count, let underline = SetextUnderline(allLines[index + 1]) else { return false }
            let marker = Self.markerLine(line)
            guard !marker.isEmpty, !marker.utf8.contains(UInt8(ascii: "|")), !marker.hasPrefix(">") else { return false }
            if let item = definitionNesting.itemSetextParagraph(endingWith: line, sourceLine: index,
                                                                opensHTMLText: Self.opensLinkAlone(line)),
               underline.underlines(ownerColumn: item.contentColumn),
               Self.itemTextIsParagraph(allLines[item.itemLine]) {
                return true
            }
            guard let paragraph = definitionNesting.setextParagraph(endingWith: line, sourceLine: index,
                                                                    opensHTMLText: Self.opensLinkAlone(line)),
                  underline.underlines(ownerColumn: paragraph.ownerColumn) else { return false }
            guard !(underline.level == 2 && underline.length < 3
                    && Self.definitionText(of: line, itemColumn: { column }) != nil && termAbove()) else { return false }
            let titleStart = Self.setextTitleStart(paragraph.start, through: index) {
                linkDefinitionStarts.contains($0) || definitionContinuations.contains($0)
            }
            if Self.setextTitleDrawsNothing(allLines[titleStart...index], renderer: renderer,
                                            verdicts: &setextTitleVerdicts) {
                definitionTitleDrewNothing = index
                return false
            }
            return true
        }
        // A line the block loop reads at the start of a turn, past every
        // definition, verbatim and indented code block, reported to this
        // pass's nesting as the branch that takes it in the loop reports it
        // to its own (constraint 21), in the loop's order:
        // - an ATX heading: a block;
        // - a line of Markdown pictures: paragraph text;
        // - an HTML picture line: paragraph text, its tag possibly spread
        //   over the lines below; a run of `<br>` lines standing alone a
        //   paragraph of empty lines; a layout tag or a `<br>` under text
        //   tells nothing;
        // - a paragraph's line over a Setext underline (`setextTakes`): more
        //   of the paragraph, which the underline ends — the underline is
        //   the heading's;
        // - a table's header row (`tableEnd`): a block, the table's other
        //   lines its own (`tableBodyEnd`);
        // - the first line of a quote run: a block (the run's other lines
        //   are read above, `inQuoteRun`);
        // - a `: ` line under a term: a block, the definition list's other
        //   lines its own (`scanDefinitionList`, `nestingQuietUntil`);
        // - every other line — text, an item, a rule, `$$` that opens no
        //   formula, an HTML line that is no picture, layout tag, comment or
        //   container (the HTML block it starts was told by
        //   `readIndentedCode`): the text branch.
        func readKeptLine(_ line: String, at index: Int) {
            if MarkdownRenderer.isBlankLine(line) {
                definitionNesting.blank()
                blanksBelowText += 1
                return
            }
            let column = definitionNesting.contentColumn(owning: line)
            if Self.atxHeading(line, contentColumn: column) != nil {
                definitionNesting.block(startingAt: line)
                textAbove = nil
                return
            }
            // Where no paragraph goes on (`noParagraphOpen`: nothing kept as
            // text above, or a blank line or a rule last), a paragraph made
            // only of pictures (`imageParagraph`): its first line is
            // paragraph text, its other lines its own — no HTML block starts
            // on an `<img>` line among them. Asked only of a line that may
            // be pictures (its first character `!`, `[` or `<`): for any
            // other the answer is no, and the loop's skip does not move.
            if index >= picturesTriedUntil,
               textAbove.map({ blanksBelowText > 0 || MarkdownRenderer.isThematicBreak($0) }) ?? true,
               let first = line.utf8.first(where: { $0 != UInt8(ascii: " ") && $0 != UInt8(ascii: "\t") }),
               first == UInt8(ascii: "!") || first == UInt8(ascii: "[") || first == UInt8(ascii: "<") {
                switch imageParagraph(at: index, in: allLines, references: referenceDefinitions, containerColumn: column) {
                case .images(_, let end, _, _):
                    _ = definitionNesting.text(line, sourceLine: index)
                    nestingQuietUntil = end
                    textAbove = nil
                    return
                case .notImages(let checkedUntil):
                    picturesTriedUntil = checkedUntil
                }
            }
            if InlineSyntaxScanner.standaloneImages(in: line[...], references: referenceDefinitions) != nil {
                _ = definitionNesting.text(line, sourceLine: index)
                textAbove = nil
                return
            }
            if let html = htmlImageLine(allLines, at: index) {
                nestingQuietUntil = html.end
                if !html.images.isEmpty {
                    _ = definitionNesting.text(line, sourceLine: index)
                    textAbove = nil
                } else if html.lineBreakOnly,
                          let run = Self.standingLineBreaks(allLines, at: index, sourceLine: { $0 },
                                                            allLines: allLines, firstContentLine: firstContentLine) {
                    _ = definitionNesting.text(line, sourceLine: index)
                    nestingQuietUntil = run.end
                    textAbove = nil
                }
                return
            }
            let termAbove = {
                textAbove.map { blanksBelowText <= 1
                    && self.isTermCandidate($0, references: referenceDefinitions, itemColumn: column) } ?? false
            }
            if setextTakes(line, at: index, column: column, termAbove: termAbove) {
                _ = definitionNesting.text(line, sourceLine: index)
                definitionNesting.headingEndsParagraph()
                nestingQuietUntil = index + 2
                textAbove = nil
                return
            }
            if let end = Self.tableEnd(allLines, at: index) {
                if let held = Self.markerTable(line), definitionNesting.opensItem(line, sourceLine: index) {
                    // An item whose first content is the header row: the
                    // item, then the table at its content column, as the
                    // block loop reads it (`markerTable`).
                    _ = definitionNesting.text(line, sourceLine: index)
                    definitionNesting.block(startingAt: held.header)
                } else {
                    definitionNesting.block(startingAt: line)
                }
                tableBodyEnd = end
                textAbove = nil
                // A header row with `>` (`> | a | b |`) is the table's, which
                // the table branch takes before the quote branch: no quote
                // run goes on below the table.
                placement.endQuote()
                return
            }
            if Self.markerLine(line).hasPrefix(">") {
                definitionNesting.block(startingAt: line)
                textAbove = nil
                return
            }
            if let definition = Self.definitionText(of: line, itemColumn: { column }), termAbove() {
                // A list past the lines the last reader read gets a reader
                // of its own, from this pass's state here — its nesting has
                // read the `: ` line as text; one among them
                // (heard: the list the loop reads there ended before it)
                // reads on with that reader.
                if listReader.map({ index >= $0.next }) ?? true {
                    var textNesting = definitionNesting
                    textNesting.read(line, sourceLine: index)
                    listReader = DefinitionListReader(
                        from: index + 1, allLines: allLines, nextMath: allNextMath,
                        closerFollows: { commentCloserFollows($0) }, nesting: textNesting, placement: placement,
                        verbatim: verbatim, commentOpensAt: commentOpensAt,
                        containerLinesNotedUntil: containerLinesNotedUntil, last: lines.last,
                        definitionColumn: Self.definitionTextColumn(of: line, itemColumn: column))
                }
                definitionNesting.block(startingAt: line)
                let itemColumn = definitionNesting.items.last?.contentColumn ?? 0
                if let reader = listReader {
                    // The list over the lines the block loop will get after
                    // this one; its end, as a source line, ends the lines the
                    // nesting hears nothing of.
                    let view = DefinitionListLines(reader: reader, first: reader.firstLine(after: index),
                                                   bound: 2 * allLines.count + 2)
                    // Only its end is read here: the text of its definitions
                    // (which line ends are code, `definitions`) is not.
                    let end = scanDefinitionList(view, terms: [], firstDefinition: definition, from: 0,
                                                 references: referenceDefinitions, definitions: .none,
                                                 itemColumn: itemColumn).end
                    nestingQuietUntil = reader.source(of: view.first + end)
                }
                textAbove = nil
                return
            }
            // An `<a href>` line here is one the image path refused
            // (`htmlImageLine` above): as the block loop's text branch reads it.
            _ = definitionNesting.text(line, sourceLine: index, opensHTMLText: Self.opensLinkAlone(line))
            if definitionTitleDrewNothing == index {
                // A paragraph that draws nothing over a Setext underline:
                // it ends here, as in the block loop, and the underline
                // starts afresh (`setextTitleDrawsNothing`).
                definitionNesting.headingEndsParagraph()
                footnoteNumbering.note("")
                textAbove = nil
                blanksBelowText = 0
                return
            }
            if definitionNesting.endedHTMLBlockOnItsLine {
                // An HTML block that ends on its line (`<pre>x</pre>`): the
                // block loop's text row ends with it, so the run ends here too
                // (references above and below it counted apart), and no text
                // is kept above the next line.
                footnoteNumbering.note("")
                textAbove = nil
                blanksBelowText = 0
                return
            }
            // An item whose first content is a heading is a block row of its
            // own (`- ## h`): nothing is kept as text after it.
            textAbove = definitionNesting.itemDepth != nil && Self.itemHeading(line) != nil ? nil : line
            blanksBelowText = 0
            // The nesting knows whether the line is an empty item or
            // text that goes on with a paragraph (`- a⏎-` vs `a⏎1.`).
            if definitionNesting.awaitsItemContent { placement.emptyItemOpened() }
            // An item whose first content is a fence (`1. ```bash`):
            // its code from the next line on, as the block loop reads
            // the fence it puts where this line stood.
            if definitionNesting.itemDepth != nil, let fenced = Self.markerFence(line),
               let opening = Self.fenceOpening(Self.markerLine(fenced.fence)) {
                verbatim.open(opening, endsBelow: Self.indentColumns(fenced.fence))
                fences[index] = FenceRecord()
                openFence = index
                definitionNesting.block(startingAt: fenced.fence)
                placement.verbatim()
                textAbove = nil
            }
        }
        for originalIndex in firstContentLine..<allLines.count {
            #if DEBUG
            nestingTrace?.prePass[originalIndex] = definitionNesting.items.map(\.owner)
            placement.tracedLine = originalIndex
            #endif
            let line = allLines[originalIndex]
            // A line a link definition took (its destination or title): gone
            // like the definition's first line. It is that definition's
            // paragraph text, so the nesting is told nothing — nor by the
            // block loop (`definitionContinuations`).
            if originalIndex < linkDefinitionEnd {
                definitionContinuations.insert(originalIndex)
                footnoteNumbering.note("")
                continue
            }
            // The lines a footnote definition goes on with are its text, read
            // before anything else (an indented fence in it opens no code).
            if openFootnote != nil {
                if MarkdownRenderer.isBlankLine(line) {
                    blanksAfterFootnote.append(originalIndex)
                    continue
                }
                // Taken in place: a copy of the open note (`if var`) copied
                // its lines at every line it took — a note of 20 000 lazy
                // lines parsed in 0.8 s.
                let step = openFootnote!.body.take(line, afterBlank: !blanksAfterFootnote.isEmpty,
                                                   isLinkDefinition: { defineLink($0) })
                if step != .ended {
                    blanksAfterFootnote.removeAll()
                    // The definition's text, never a block start — a lazy
                    // line at the margin keeps the item the definition is
                    // in open (GitHub) — so the nesting is told nothing, nor
                    // by the block loop (`footnoteContinuations`).
                    footnoteContinuations.insert(originalIndex)
                    continue
                }
                closeFootnote(ending: line)
            }
            // A quote line's markers as CommonMark reads them (`quoteMarkerLine`).
            let trimmed = Self.quoteMarkerLine(line)
            if let open = commentOpensAt, open.line == originalIndex {
                verbatim.openComment(column: open.column)
                commentOpensAt = nil
            }
            // A quote's comment that runs on past its group (`QuoteTip`,
            // `DefinitionPlacement.continuesQuoteComment`): the line is its
            // text, whatever it looks like — as the block loop's quote
            // branch takes it.
            placement.commentRunsOn = placement.inQuoteComment && commentCloserFollows(originalIndex)
            if placement.continuesQuoteComment {
                lines.append(line)
                lineMap.append(originalIndex)
                let quoteComment = placement.kept(line)
                // Outside the quote (`QuoteTip.endsQuote`), a container tag
                // after the `-->` is a container line, as the block loop
                // reads it; inside, it shows as text.
                if !placement.inQuote, quoteComment?.shown == nil, let tail = quoteComment?.containerTail {
                    let kept = String(line.prefix(while: { $0 == " " || $0 == "\t" })) + tail
                    placement.kept(kept)
                    if !readContainerLine(at: originalIndex, line: kept, firstLine: tail) {
                        definitionNesting.read(kept, sourceLine: originalIndex)
                    }
                    continue
                }
                footnoteNumbering.note((quoteComment?.shown ?? quoteComment?.containerTail)
                    .map { MarkdownRenderer.asParagraphLine(String($0)) } ?? "")
                continue
            }
            // A comment block open in an item ends before a line the item
            // does not reach, unless a later line holds its `-->`; that line
            // is then read like any other.
            verbatim.endComment(before: line, closerFollows: { commentCloserFollows(originalIndex) })
            if verbatim.endItemFence(before: line, containerColumn: { definitionNesting.contentColumn(owning: line) }),
               let open = openFence {
                fences[open]?.stop = (line: originalIndex, consumed: false)
                openFence = nil
            }
            if originalIndex < tableBodyEnd {
                // A table's separator or body row (`tableEnd`): the block
                // loop's table branch takes it with the header and tells its
                // nesting nothing — no indented code, no paragraph text. It
                // is the text of no definition either: a row starts no block
                // (`interruptsTable`) and goes on with the table, which a
                // link definition may not interrupt (`DefinitionPlacement`).
                lines.append(line)
                lineMap.append(originalIndex)
                placement.kept(line, ownerColumn: definitionNesting.openParagraphColumn,
                               containerColumn: definitionNesting.contentColumn(owning: line))
                footnoteNumbering.keep(line)
                textAbove = nil
                continue
            }
            // A picture line ends a quote's paragraph run in the block loop
            // (`continuesQuoteLazily`): never a lazy line of it here either.
            // A `<br>` line goes on with its paragraph (`isLineBreakLine`).
            if placement.inQuote, !trimmed.hasPrefix(">"),
               !(Self.isLineBreakLine(line) && placement.continuesQuoteLazily(line)),
               htmlImageLine(allLines, at: originalIndex) != nil
                || InlineSyntaxScanner.standaloneImages(in: line[...], references: referenceDefinitions) != nil {
                placement.endQuote()
            }
            // The line goes on with the quote run above it — a line with `>`,
            // a lazy line of its paragraph: the block loop's quote branch
            // takes it with the run's first line and tells its nesting
            // nothing of it (no indented code starts there either).
            let inQuoteRun = placement.inQuote && (trimmed.hasPrefix(">") || placement.continuesQuoteLazily(line))
            // What the block loop's nesting hears of this line: nothing for a
            // line of a run or of a block that started above it (a
            // definition list, a picture's tag over several lines, a run of
            // `<br>` lines, `nestingQuietUntil`).
            let nestingHearsLine = !inQuoteRun && originalIndex >= nestingQuietUntil
            if !nestingHearsLine { textAbove = nil }
            // Among the lines a definition list's reader read, it decided
            // what is taken out (`DefinitionListReader.takes`): a definition
            // it took is taken whatever the line reads as here — no indented
            // code or comment holds it — and no other line is. A quote's
            // line keeps its own reading (its definitions stay as markers).
            let inListRegion = listReader.map { originalIndex < $0.next } ?? false && !trimmed.hasPrefix(">")
            let regionTake = inListRegion ? listReader?.takes[originalIndex] : nil
            // Indented code, under a list item or at the top level, read as
            // the block loop reads it (`ListNesting.readIndentedCode`): its lines
            // are code, a definition in them too. Not inside a fence or `$$`
            // block.
            if !verbatim.isOpen {
                if let columns = indentedCodeColumns, regionTake != nil
                    || !(MarkdownRenderer.isBlankLine(line) || Self.indentColumns(line) >= columns) {
                    indentedCodeColumns = nil
                }
                // A line of a quote run (a lazy line of its paragraph too, as
                // the quote branch takes it, `DefinitionPlacement
                // .continuesQuoteLazily`) or of a block above: no indented
                // code starts there (`nestingHearsLine`).
                if indentedCodeColumns == nil, nestingHearsLine, regionTake == nil {
                    if let code = definitionNesting.readIndentedCode(line) {
                        definitionNesting.block(startingAt: line)
                        indentedCodeColumns = code.columns
                    } else if definitionNesting.htmlBlockEndedParagraph {
                        // An HTML block right under paragraph text ends that
                        // paragraph, as the block loop's text run ends there
                        // too: the references above and below it are
                        // counted apart, so a code span never joins them
                        // (constraint 22). Nothing is kept as text
                        // above the line any more (`textAbove`).
                        footnoteNumbering.note("")
                        textAbove = nil
                    }
                }
                if indentedCodeColumns != nil {
                    lines.append(line)
                    lineMap.append(originalIndex)
                    placement.verbatim()
                    footnoteNumbering.note("")
                    textAbove = nil
                    continue
                }
            }
            let opensVerbatim = !verbatim.isOpen
            // A line of a quote run or of a block above (`nestingHearsLine`)
            // is that block's text, as the block loop draws it: it opens no
            // comment there, nor a fence the item it would reach holds.
            if nestingHearsLine, regionTake == nil, verbatim.contains(trimmed, line: line, at: originalIndex,
                                 itemColumn: Self.commentColumn(of: line, marker: trimmed,
                                                                in: definitionNesting),
                                 fenceColumn: { definitionNesting.contentColumn(owning: line) },
                                 nextMath: allNextMath, markerAt: { Self.markerLine(allLines[$0]) }) {
                lines.append(line)
                lineMap.append(originalIndex)
                textAbove = nil
                switch verbatim.fenceEvent {
                case .opened:
                    fences[originalIndex] = FenceRecord()
                    openFence = originalIndex
                case .closed:
                    if let open = openFence { fences[open]?.stop = (line: originalIndex, consumed: true) }
                    openFence = nil
                case nil:
                    break
                }
                // Only the opening line starts a block; the rest is its text.
                if opensVerbatim { definitionNesting.block(startingAt: line) }
                if let tail = verbatim.commentLine?.containerTail {
                    // The comment's line goes on with a container line: kept,
                    // as the block loop reads it (`commentBlock`).
                    let kept = String(line.prefix(while: { $0 == " " || $0 == "\t" })) + tail
                    placement.kept(kept)
                    if !readContainerLine(at: originalIndex, line: kept, firstLine: tail) {
                        definitionNesting.read(kept, sourceLine: originalIndex)
                    }
                    continue
                }
                placement.verbatim()
                // Text beside a comment is drawn: as the block loop draws it,
                // a paragraph of its own.
                footnoteNumbering.note(verbatim.commentLine?.shown
                    .map { MarkdownRenderer.asParagraphLine(String($0)) } ?? "")
                continue
            }
            #if DEBUG
            Self.definitionLineScans.add()
            #endif
            // Footnote definitions must be checked BEFORE reference links
            // because [^id]: text also matches the reference link pattern [id]: url
            // A definition list's reader decided its lines already (its
            // definitions' text is the container there).
            // A quoted `$$` block a later line of its group closes holds no
            // definition (`readQuotedFormulaAhead`, once per block).
            placement.readQuotedFormulaAhead(at: originalIndex, in: allLines, nextMath: allNextMath) { at in
                // The picture lines that end a quote run here (above).
                htmlImageLine(allLines, at: at) != nil
                    || InlineSyntaxScanner.standaloneImages(in: allLines[at][...], references: referenceDefinitions) != nil
            }
            if !inListRegion || (regionTake ?? -1) >= 0,
               let footnote = inListRegion ? Self.footnoteDefinition(in: trimmed)
                : Self.footnoteDefinitionStart(line, containerColumn: definitionNesting.contentColumn(owning: line)) {
                // Ids are normalised labels (`ReferenceLabel`): `[^Note]` finds
                // `[^note]:`. Its text goes on in the lines that follow
                // (`FootnoteDefinitionBody`), so the trailing white space the
                // marker line dropped comes back: two spaces are a hard break.
                let trailing = line.reversed().prefix(while: { $0 == " " || $0 == "\t" })
                let quoteWasOpen = placement.inQuote
                startFootnote(id: ReferenceLabel.normalized(footnote.id),
                              firstLine: String(footnote.content) + String(trailing), at: originalIndex,
                              column: regionTake)
                placement.definition()
                if quoteWasOpen { quoteEndsBefore.insert(lines.count) }
            } else if !inListRegion, let text = placement.footnoteDefinitionText(trimmed),
                      let match = Self.footnoteDefRegex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
                      let idRange = Range(match.range(at: 1), in: text),
                      let contentRange = Range(match.range(at: 2), in: text) {
                // A quote's footnote: before the link pattern here too. One
                // line (its lazy lines stay the quote's).
                let fnId = ReferenceLabel.normalized(text[idRange])
                let isNew = footnoteIds.insert(fnId).inserted
                if isNew {
                    footnoteDefinitions.append((id: fnId, content: String(text[contentRange])))
                }
                footnoteNumbering.noteDefinition(String(text[contentRange]), id: isNew ? fnId : nil)
                // The quote's block, on the run's first line (`inQuoteRun`).
                if !inQuoteRun { definitionNesting.block(startingAt: line) }
                textAbove = nil
                _ = placement.definitionTaken(trimmed)
                lines.append(line)
                lineMap.append(originalIndex)
                definitionLines.insert(lines.count - 1)
            } else if !inListRegion || regionTake == -1,
                      let text = inListRegion ? trimmed : placement.linkDefinitionText(trimmed),
                      // A quote's definition is one line, as before.
                      let definition = placement.inQuote || trimmed.hasPrefix(">") ? (text: text, extraLines: 0)
                        : Self.linkDefinitionLines(text, next: {
                            originalIndex + $0 < allLines.count ? allLines[originalIndex + $0] : nil
                        }),
                      defineLink(definition.text) {
                linkDefinitionEnd = originalIndex + 1 + definition.extraLines
                footnoteNumbering.note("")
                let quoteWasOpen = placement.inQuote
                if placement.definitionTaken(trimmed) {
                    // A quote's line, kept as a marker: the quote's block, on
                    // the run's first line (`inQuoteRun`).
                    if !inQuoteRun { definitionNesting.block(startingAt: line) }
                    textAbove = nil
                    lines.append(line)
                    lineMap.append(originalIndex)
                    definitionLines.insert(lines.count - 1)
                } else {
                    // At the margin it ends a list; the line after it goes on
                    // with its paragraph (`ListNesting.definition`).
                    definitionNesting.definition(startingAt: line, sourceLine: originalIndex)
                    linkDefinitionStarts.insert(originalIndex)
                    if quoteWasOpen, !placement.inQuote { quoteEndsBefore.insert(lines.count) }
                }
            } else {
                // An item whose first content is a link definition
                // (`markerLinkDefinition`): defined here, the line kept
                // WHOLE — an item with text, which may interrupt the
                // paragraph above where an empty marker could not (`a⏎-` is a
                // heading), and which both nestings read alike — and drawn
                // as its marker (`drawingItemDefinitions`). Its destination
                // or title lines go as a top-level definition's do
                // (`linkDefinitionEnd`). Not inside an HTML block that runs
                // on (`ListNesting.htmlBlockOpen`, which the block loop's
                // nesting reads alike): its lines are its raw text.
                var line = line
                var numbered: String?
                if !inListRegion, nestingHearsLine, originalIndex >= containerLinesNotedUntil,
                   !definitionNesting.htmlBlockOpen,
                   !trimmed.hasPrefix(">"), let held = Self.markerLinkDefinition(line),
                   let definition = Self.linkDefinitionLines(held.text, next: {
                       originalIndex + $0 < allLines.count ? allLines[originalIndex + $0] : nil
                   }),
                   definition.extraLines > 0 || Self.isWholeLinkDefinition(definition.text),
                   Self.linkDefinition(in: definition.text) != nil,
                   definitionNesting.opensItem(line, sourceLine: originalIndex),
                   defineLink(definition.text) {
                    linkDefinitionEnd = originalIndex + 1 + definition.extraLines
                    // Its destination from the next line (`1. [x]:⏎   http://u`)
                    // kept on its own: the item's text then ends on its
                    // line for every reader (`itemTextEndsBlock`), as the
                    // lines it took are read by none (`2. b` below nests).
                    if definition.extraLines > 0 { line = held.marker + definition.text }
                    itemDefinitionLines[originalIndex] = line
                    numbered = held.marker
                }
                lines.append(line)
                lineMap.append(originalIndex)
                if let quoteComment = placement.kept(line, ownerColumn: definitionNesting.openParagraphColumn,
                                                     containerColumn: definitionNesting.contentColumn(owning: line),
                                                     underHTMLText: definitionNesting.openParagraphIsHTML) {
                    // A line of a comment block in a quote: only the text
                    // beside the comments is drawn (a paragraph of its own).
                    footnoteNumbering.note((quoteComment.shown ?? quoteComment.containerTail)
                        .map { MarkdownRenderer.asParagraphLine(String($0)) } ?? "")
                    if nestingHearsLine { definitionNesting.read(line, sourceLine: originalIndex) }
                    textAbove = nil
                } else if originalIndex < containerLinesNotedUntil {
                    // A line of a summary an earlier container line took: the
                    // block loop reads it with that line and tells the
                    // nesting nothing, so neither does this pass.
                    footnoteNumbering.note("")
                    textAbove = nil
                    if originalIndex == htmlHeadingLastLine { placement.headingRow() }
                } else if nestingHearsLine, Self.leadsWithHeadingTag(line),
                          definitionNesting.contentColumn(owning: line) == 0, !definitionNesting.lineIsRawText,
                          let read = htmlHeadingReads.heading(allLines, at: originalIndex),
                          let heading = Self.drawnHTMLHeading(read, renderer: renderer, verdicts: &setextTitleVerdicts) {
                    // An HTML heading, as the block loop reads it (`htmlHeading`):
                    // a block for the nesting, its other lines its own (heard
                    // by neither nesting); it counts what it draws, its title
                    // — never its tags or its pictures.
                    footnoteNumbering.note(heading.title)
                    definitionNesting.block(startingAt: line)
                    containerLinesNotedUntil = heading.end
                    nestingQuietUntil = heading.end
                    htmlHeadingLastLine = heading.end - 1
                    if originalIndex == htmlHeadingLastLine { placement.headingRow() }
                    textAbove = nil
                } else if nestingHearsLine, Self.leadsWithTableTag(line),
                          definitionNesting.contentColumn(owning: line) == 0, !definitionNesting.lineIsRawText,
                          tableClosers.closerFollows(in: allLines, from: originalIndex),
                          let table = Self.htmlDataTable(allLines, at: originalIndex) {
                    // A data table written in HTML, as the block loop reads
                    // it (`htmlDataTable`, before the container line reads
                    // its tags): a block for the nesting, its other lines its
                    // own (heard by neither nesting); it counts what it
                    // draws, its cells in reading order — never its tags.
                    for cell in table.headers { footnoteNumbering.note(cell) }
                    for row in table.rows { for cell in row { footnoteNumbering.note(cell) } }
                    definitionNesting.block(startingAt: line)
                    containerLinesNotedUntil = table.end
                    nestingQuietUntil = table.end
                    htmlTables[originalIndex] = table
                    textAbove = nil
                } else if !nestingHearsLine
                            || !readContainerLine(at: originalIndex, line: line,
                                                  readsLayout: !definitionNesting.lineIsRawText) {
                    if let quoted = placement.quoteLine, !picturedLines.contains(originalIndex) {
                        // A line of a quote's body: read as the quote draws it.
                        footnoteNumbering.keepQuoted(quoted.text, level: quoted.level, group: quoted.group)
                    } else if Self.wrapperOnlyLine(line) == true {
                        // A `<br>`-only line: the hard break the block loop
                        // puts on the line above.
                        footnoteNumbering.lineBreak()
                    } else {
                        // A pictured line draws no reference (`parse(_:notCounting:)`).
                        footnoteNumbering.keep(picturedLines.contains(originalIndex) ? "" : numbered ?? line)
                    }
                    if nestingHearsLine {
                        readKeptLine(line, at: originalIndex)
                    }
                } else {
                    textAbove = nil
                }
            }
        }
        closeFootnote(ending: nil)

        // Footnotes are numbered by their first DRAWN reference, and only
        // those a drawn reference cites are listed (`FootnoteNumbering`):
        // the renderers number a reference by its definition's position in
        // this list.
        if !footnoteDefinitions.isEmpty {
            let order = footnoteNumbering.order(defined: footnoteIds, references: referenceDefinitions)
            let contents = Dictionary(footnoteDefinitions.map { ($0.id, $0.content) },
                                      uniquingKeysWith: { first, _ in first })
            footnoteDefinitions = order.compactMap { id in contents[id].map { (id: id, content: $0) } }
        }

        // Use reference-aware renderer if definitions were found
        let activeRenderer = referenceDefinitions.isEmpty && footnoteDefinitions.isEmpty
            ? self.renderer
            : MarkdownRenderer(theme: theme, fontScale: fontScale, referenceDefinitions: referenceDefinitions, footnoteDefinitions: footnoteDefinitions)
        // What that renderer reads as one unit: where a line of the text it
        // draws ends inside a code span depends on it (`MarkdownRenderer
        // .joinReadingCodeSpans`) — every join of raw text below reads with it.
        let inlineDefinitions = activeRenderer.inlineDefinitions
        // The listed notes' ids in number order, which `ReferenceLinks`
        // reads a reference's number from: built once per parse (once per quote
        // and heading cost notes x blocks).
        let listedFootnoteIds = footnoteDefinitions.map(\.id)

        // The `$$` lines' look-ahead (`mathOpening`), once per parse.
        let nextMath = Self.nextMathLines(lines)
        var i = 0
        // Each buffered line keeps the index it had in `allLines` so a flushed
        // chunk can report the ORIGINAL first line, not its position in `lines`.
        var textBuffer: [(line: String, originalIndex: Int)] = []
        // Each buffered line with `<br>` lines folded into it, by its
        // original index (`LineBreakFold`): where its end turns out to be
        // inside a code span, the flush writes back what it stood for
        // (`unfoldingLineBreaksInCode`).
        var lineBreakFolds: [Int: LineBreakFold] = [:]
        // Text rows are rendered once the whole document is parsed
        // (`renderPendingRows`): an ordered list's items hang under the
        // LIST's widest marker, and a list goes on past a block nested in it.
        var pendingRows: [PendingTextRow] = []
        // HTML anchors no row holds (v1.18, `HTMLAnchors`), by the position
        // of the block they stand right before: an anchor line the HTML
        // image branch takes whole (`<a id="readme-top"></a>`), an HTML
        // heading's `id`. Given to the blocks with the left-out rows'
        // (`removingRowsThatDrawNothing`), once positions are final.
        var anchorsBefore: [Int: [String]] = [:]
        // The anchor lines among them, by source line (ascending), with
        // whether a paragraph was open above (CommonMark: the line goes on
        // it): `MarkdownBlockParser.anchorPositions`.
        var anchorLines: [(line: Int, names: [String], inParagraph: Bool)] = []
        // An anchor line at source line `line` (`<a id="x"></a>` alone, a
        // layout or container tag's `id`): paragraphs wait in the buffer
        // (each its own row), so the block it stands before is known only
        // when the rows are — found by source line at the end. Whether a
        // paragraph is open above it is asked now, after the line's flush.
        func noteAnchorLine(_ line: Int, _ names: [String]) {
            anchorLines.append((line, names, inParagraph: textBuffer.last.map { !Self.isBlank($0.line) } ?? false))
        }
        // `imageParagraph` is not tried again before this line (see there).
        var imageParagraphSkip = 0
        // Source lines the loop turned into pictures whose text cites a
        // footnote (`parse(_:notCounting:)`): every branch that makes an
        // `.image` / `.imageRow` notes the lines it took.
        var citingPictureLines = Set<Int>()
        func notePictured(_ taken: Range<Int>) {
            guard !footnoteIds.isEmpty else { return }
            for k in taken where !FootnoteReferenceScan.labels(in: lines[k], defined: footnoteIds,
                                                               references: referenceDefinitions).isEmpty {
                citingPictureLines.insert(lineMap[k])
            }
        }
        // Which list item owns what (`ListNesting`): the item line (original
        // index) of a paragraph's first line, of a thematic break kept as
        // text, of a nested item line, and of EVERY block an item owns
        // (code, diagrams, pictures, tables, quotes, math, headings; by
        // position in `blocks`). `renderPendingRows` lines them up with the
        // item's text and keeps the ordered lists going past them
        // (`ListOwners`).
        var nesting = ListNesting()
        var paragraphOwners: [Int: ListNesting.Owner] = [:]
        var ruleOwners: [Int: ListNesting.Owner] = [:]
        var itemParents: [Int: ListNesting.Owner] = [:]
        // Every item line's depth in the nesting: its list level.
        var itemLevels: [Int: Int] = [:]
        var everyBlockOwner: [Int: ListNesting.Owner] = [:]
        // The headings that are an item's first content (`- ## h`), by
        // position in `blocks`: the item line's original line
        // (`ListOwners.headingItems`).
        var headingItems: [Int: Int] = [:]
        // Those whose task box is no part of the title (`- [ ] ⏎  ===`), by
        // position (`ListOwners.boxlessHeadingItems`).
        var boxlessHeadingItems: Set<Int> = []
        // Where in `blocks` the definition lists stand (text rows that are
        // blocks of their own: `ListOwners.definitionLists`).
        var definitionLists: Set<Int> = []
        // Block starts that draw no row there (an HTML comment, a container
        // tag line): where in `blocks` they stand and the item that owns
        // them (`ListOwners.hidden`). The item a container's opening line is
        // in, by container id: it owns the container's summary row.
        var hiddenStarts: [(position: Int, owner: ListNesting.Owner?)] = []
        var containerOwners: [Int: ListNesting.Owner] = [:]
        // The line over a Setext underline whose paragraph draws nothing
        // (`setextTitleDrawsNothing`): no heading; the text branch ends the
        // paragraph with it, so the underline starts afresh.
        var titleDrewNothing: Int?

        // HTML layout containers (#68 T3: `<p align="center">`, `<div>`,
        // `<center>`): the ones open now (`LayoutStack`), and where in
        // `blocks` the alignment changed — every block from `from` up to
        // the next change has `alignment` (`stamping`, at the end).
        var layout = LayoutStack()
        var alignmentRuns: [(from: Int, alignment: MarkdownBlock.Alignment, isStated: Bool)] = []
        // Table rows of pictures with a row of captions under them
        // (`captionRow`), folded at the end (`foldingCaptions`).
        var captionFolds: [CaptionFold] = []

        // HTML containers (`HTMLBlockSyntax.containerLine`, `<details>`):
        // the open ones, innermost last, and the block positions each one's
        // body took (`assignContainers` tags those blocks at the end).
        var openContainers: [OpenContainer] = []
        var containerBodies: [(id: Int, range: Range<Int>)] = []
        var containerCount = 0
        // Where each container's summary row is (by id) and the line of the
        // tag that closed it: the summary's `HTMLContainer` learns that line
        // at the end (`HTMLContainer.closingLine`, section copy's end).
        var summaryPositions: [Int: Int] = [:]
        var closingLines: [Int: Int] = [:]
        // How many containers had each caption so far: the ordinal in a
        // container's `key` (`HTMLContainer.key(caption:ordinal:)`).
        var captionCounts: [String: Int] = [:]
        // The innermost open container gets its summary row now: `caption`,
        // or the kind's default when it has none (`<details>` without a
        // `<summary>` reads "Details", as in a browser). Its body starts
        // after the row. The container is described here, once its caption
        // — part of its key — is known.
        func appendSummary(_ caption: String?, line: Int) {
            guard var open = openContainers.popLast() else { return }
            flushTextBuffer(&textBuffer, to: &blocks, index: &blockIndex, pending: &pendingRows, folds: lineBreakFolds, definitions: inlineDefinitions)
            let text = caption.flatMap { MarkdownRenderer.isBlankLine($0) ? nil : $0 }
                ?? Self.defaultSummary(of: open.kind)
            let ordinal = captionCounts[text, default: 0]
            captionCounts[text] = ordinal + 1
            let container = HTMLContainer(id: open.id, kind: open.kind, parent: open.parent,
                                          key: HTMLContainer.key(caption: text, ordinal: ordinal))
            summaryPositions[container.id] = blocks.count
            blocks.append(.containerSummary(index: blockIndex,
                                            activeRenderer.renderContainerSummary(text, container: container.id),
                                            container: container, sourceLine: line))
            blockIndex += 1
            open.bodyStart = blocks.count
            openContainers.append(open)
        }
        // The innermost open container has no summary yet and something
        // other than one comes: it gets the default.
        func summarizeIfAwaiting() {
            if let open = openContainers.last, open.bodyStart == nil {
                appendSummary(nil, line: open.sourceLine)
            }
        }
        // `closingLine`: the line of the tag that closes it; nil for one the
        // end of the document closes.
        func closeContainer(closingLine: Int? = nil) {
            summarizeIfAwaiting()
            guard let open = openContainers.popLast(), let bodyStart = open.bodyStart else { return }
            flushTextBuffer(&textBuffer, to: &blocks, index: &blockIndex, pending: &pendingRows, folds: lineBreakFolds, definitions: inlineDefinitions)
            containerBodies.append((id: open.id, range: bodyStart..<blocks.count))
            if let closingLine { closingLines[open.id] = closingLine }
        }
        // The text beside a comment block's comments (`CommentBlock.shown`):
        // each a paragraph of its own, drawn as text whatever it starts with
        // (`asParagraphLine`) and owned by `owner`.
        func showText(of comment: HTMLBlockSyntax.CommentBlock, owner: ListNesting.Owner?) {
            for shown in comment.shown {
                summarizeIfAwaiting()
                let source = lineMap[shown.line]
                if let owner { paragraphOwners[source] = owner }
                textBuffer.append((line: MarkdownRenderer.asParagraphLine(String(shown.text)), originalIndex: source))
                flushTextBuffer(&textBuffer, to: &blocks, index: &blockIndex, pending: &pendingRows, folds: lineBreakFolds, definitions: inlineDefinitions)
            }
        }
        // A layout tag moves the alignment: the text above is flushed
        // FIRST, so a row is wholly inside or outside a container, and the
        // blocks appended from here on take the new alignment. A tag on a
        // line a list item owns is read as no `align` (an opener takes the
        // alignment around it): a layout tag in an item is not covered —
        // the item draws as before — while its pair still opens and closes
        // in step, so a `</div>` in an item never closes a `<div>` around
        // the list early. Such a tag moves no alignment, so it flushes
        // nothing: the item's paragraph goes on across it as it did before
        // the tags were read (`- a⏎  <p align="center">Hello</p>⏎  more` is
        // "a" and "Hello more", review F3). Only one that closes a container
        // around the list (`<div align="center">⏎⏎- a⏎  </div>`) moves it,
        // and flushes.
        func applyLayout(_ tag: HTMLBlockSyntax.LayoutTag, ownedByItem: Bool) {
            // Inside a raw-text block (`<pre>`, `<script>`) a tag is that
            // block's text (`ListNesting.lineIsRawText`, review F5).
            guard !nesting.lineIsRawText else { return }
            guard ownedByItem else { return changeLayout { $0.apply(tag) } }
            let read = HTMLBlockSyntax.LayoutTag(name: tag.name, isClosing: tag.isClosing, alignment: nil)
            var moved = layout
            moved.apply(read)
            if moved.alignment == layout.alignment {
                layout = moved
            } else {
                changeLayout { $0.apply(read) }
            }
        }
        func changeLayout(_ change: (inout LayoutStack) -> Void) {
            flushTextBuffer(&textBuffer, to: &blocks, index: &blockIndex, pending: &pendingRows, folds: lineBreakFolds, definitions: inlineDefinitions)
            let before = layout
            change(&layout)
            // `isStated` alone starts a run only where text is lined up by
            // its first letter: the runs of every other document are as before.
            if layout.alignment != before.alignment
                || (findsSides && layout.isAlignmentStated != before.isAlignmentStated) {
                alignmentRuns.append((from: blocks.count, alignment: layout.alignment,
                                      isStated: layout.isAlignmentStated))
            }
        }
        // A container line (`<details>`, `<summary>…</summary>`,
        // `</details>`, or several on one line): opens and closes
        // containers and gives them their summary rows. The blocks between
        // are parsed as usual, each tagged with its containers at the end.
        // Text on the line outside the tags is paragraph text, so the next
        // line may go on with it. A `</details>` with nothing open draws
        // nothing; one never closed is closed at the end of the document, as
        // a browser does. Text that ends in an unclosed `<!--` opens a
        // comment block (`ContainerLine.opensComment`), read here, in the
        // same turn — and a container line its last line goes on with too.
        // Returns the line after all of them.
        // `Self.layoutCloserBelow` over the document's lines.
        func layoutCloserBelow(_ name: String, from start: Int) -> Bool {
            Self.layoutCloserBelow(name, from: start, in: lines)
        }
        func takeContainerLine(_ first: HTMLBlockSyntax.ContainerLine, at index: Int) -> Int {
            var html = first
            var at = index
            // `layoutCloserBelow` answered once per name and line
            // (a line of k cells, each led by a lone `<p>`, over k lines of
            // text asked k times: quadratic).
            var closerAnswers: (from: Int, names: [String: Bool]) = (-1, [:])
            while true {
                let line = lines[at]
                let sourceLine = lineMap[at]
                // The item the line is in owns what it draws (constraint 21):
                // the summary row of a container it opens (`containerOwners`),
                // its text, and — when it draws nothing here — the place it
                // takes in the ordered-list walk (`hiddenStarts`). A line
                // that ends in text leaves a paragraph open for the nesting
                // (`- a⏎⏎  <details> text⏎      more`: "more" is no code) —
                // as the pre-pass tells its own (`ListNesting.containerLine`).
                // Asked before the flush, which never reads the nesting.
                // Asked once: it walks the line's events (a line of 5000
                // cells has 10000).
                let isLayoutLine = html.isLayoutLine
                let owner = nesting.containerLine(line, sourceLine: sourceLine, endsInText: html.endsInText,
                                                  isLayoutLine: isLayoutLine)
                // A container line is a row boundary — but not a layout
                // line an item owns: it moves no alignment (`applyLayout`),
                // so the item's text goes on across it as before the tags
                // were read (`- a⏎  <div>⏎  text⏎  <p align="center">Hello
                // </p>⏎  more` is "text Hello more", review F3). Where it
                // starts an HTML block under the item's text, that text has
                // ended above it already (`htmlBlockEndedParagraph`).
                if owner == nil || !isLayoutLine {
                    flushTextBuffer(&textBuffer, to: &blocks, index: &blockIndex, pending: &pendingRows, folds: lineBreakFolds, definitions: inlineDefinitions)
                }
                hiddenStarts.append((position: blocks.count, owner: owner))
                // Text on a container line is HTML content: paragraph TEXT,
                // never a heading, rule or list item (`asParagraphLine`).
                func appendText(_ text: String) {
                    if let owner { paragraphOwners[sourceLine] = owner }
                    textBuffer.append((line: MarkdownRenderer.asParagraphLine(text), originalIndex: sourceLine))
                }
                // Containers this line opens get ids from here on (`.open`).
                let firstOpened = containerCount
                for event in html.events {
                    switch event {
                    case .open(let kind, let id):
                        summarizeIfAwaiting()
                        flushTextBuffer(&textBuffer, to: &blocks, index: &blockIndex, pending: &pendingRows, folds: lineBreakFolds, definitions: inlineDefinitions)
                        // Inside the innermost open one, which has its
                        // summary by now (`summarizeIfAwaiting` above).
                        openContainers.append(OpenContainer(id: containerCount, kind: kind,
                                                            parent: openContainers.last?.id,
                                                            sourceLine: sourceLine))
                        containerCount += 1
                        // Its `id`: its summary row, the first block from
                        // its line on (`anchorPositions`).
                        if let id { noteAnchorLine(sourceLine, [id]) }
                    case .summary(let caption):
                        if let open = openContainers.last, open.bodyStart == nil {
                            appendSummary(caption, line: sourceLine)
                        } else {
                            // A summary outside a container, or a second one:
                            // its text, as a browser shows it.
                            appendText(caption)
                        }
                    case .text(let text):
                        summarizeIfAwaiting()
                        // Not on a line an item owns: its text goes on as
                        // the item's, as before the tags were read.
                        guard owner == nil, isLayoutLine else {
                            appendText(text)
                            continue
                        }
                        // #68 T9, D2: an opener nothing closes is the layout
                        // the line applied, never text; pictures in the text
                        // are drawn, its text stays paragraphs around them
                        // in source order (`HTMLImageSyntax.pictureSplit`).
                        let shown = Self.withoutLoneLayoutOpeners(text) { name in
                            if closerAnswers.from != html.end { closerAnswers = (html.end, [:]) }
                            if let known = closerAnswers.names[name] { return known }
                            let found = layoutCloserBelow(name, from: html.end)
                            closerAnswers.names[name] = found
                            return found
                        }
                        guard let pieces = HTMLImageSyntax.pictureSplit(shown[...]) else {
                            appendText(shown)
                            continue
                        }
                        for piece in pieces {
                            switch piece {
                            case .text(let part):
                                appendText(part)
                            case .pictures(let tags):
                                flushTextBuffer(&textBuffer, to: &blocks, index: &blockIndex, pending: &pendingRows, folds: lineBreakFolds, definitions: inlineDefinitions)
                                if tags.count == 1, let tag = tags.first {
                                    blocks.append(.image(index: blockIndex, url: tag.url, alt: tag.alt, width: tag.width,
                                                         link: tag.link.flatMap { MarkdownRenderer.linkURL(for: $0) },
                                                         sourceLine: sourceLine))
                                } else {
                                    blocks.append(.imageRow(index: blockIndex, images: Self.rowImages(tags),
                                                            sourceLine: sourceLine))
                                }
                                blockIndex += 1
                            }
                        }
                    case .close:
                        closeContainer(closingLine: sourceLine)
                    case .layout(let tag):
                        summarizeIfAwaiting()
                        applyLayout(tag, ownedByItem: owner != nil)
                        // Its `id`: the first block inside — this line's text,
                        // or the item's paragraph it goes on.
                        if let id = tag.id { noteAnchorLine(sourceLine, [id]) }
                    case .rule:
                        // The rule `---` draws (an item's rule in an item,
                        // as `---` there), a row of its own; it closes an
                        // open `<p>`, as any block start does.
                        summarizeIfAwaiting()
                        changeLayout { $0.closeParagraph() }
                        if let owner { ruleOwners[sourceLine] = owner }
                        textBuffer.append((line: "---", originalIndex: sourceLine))
                        flushTextBuffer(&textBuffer, to: &blocks, index: &blockIndex, pending: &pendingRows, folds: lineBreakFolds, definitions: inlineDefinitions)
                    }
                }
                if let owner {
                    for id in firstOpened..<containerCount { containerOwners[id] = owner }
                }
                guard html.opensComment else { return html.end }
                // The comment is the line's item's, as one starting a line
                // would be (`ListNesting.contentColumn(owning:)`); the
                // pre-pass opens the same one (`VerbatimRegions.openComment`).
                let comment = HTMLBlockSyntax.openCommentBlock(in: lines, from: html.end,
                                                               contentColumn: nesting.contentColumn(owning: line),
                                                               closerFollows: { commentCloserFollows(lineMap[$0]) })
                showText(of: comment, owner: owner)
                guard let tail = comment.containerTail else { return comment.end }
                let last = comment.end - 1
                lines[last] = String(lines[last].prefix(while: { $0 == " " || $0 == "\t" })) + tail
                // Never nil: the tail is one by the reader's own answer
                // (`readsAsContainerLine`); one it refuses was shown above.
                guard let next = HTMLBlockSyntax.containerLine(in: lines, at: last) else { return comment.end }
                html = next
                at = last
            }
        }
        // A fenced block whose opening fence is `fenceLine`, at `start`: its
        // lines up to the closing fence (same character, at least as long,
        // nothing else), each with up to the fence's indentation removed
        // (CommonMark: a fence under a list item is not drawn shifted
        // right) — a code block, a Mermaid diagram or an SVG picture. Read
        // for a fence line (the fence branch) and for the fence an item's
        // marker line opens (`markerFence`). Returns the line after it.
        // `endsBelow`: the content column of the item that holds the fence
        // (on its marker line or a line of its own) — its code ends where
        // the item ends, before the first line, not blank, the item does not
        // reach (GitHub); nil (the top level): up to the closing fence or
        // the document's end, GitHub's rule too.
        func takeFencedBlock(_ opening: Fence, fenceLine: String, at start: Int, endsBelow: Int? = nil) -> Int {
            let fenceIndent = Self.indentColumns(fenceLine)
            let language = String(Self.markerLine(fenceLine).dropFirst(opening.length))
                .trimmingCharacters(in: .whitespaces)
            var codeLines: [String] = []
            var next = start + 1
            // A fence the pre-pass opened here ends where it ended it
            // (`fences`): its closing line, consumed, or the end of its item
            // — also where the line was taken out (a definition) or a blank
            // line stands for a footnote's end. ONE decision, read here: one
            // lookup per fence, one comparison per line. The two nestings
            // agree on every line (`NestingTrace`, a definition among a
            // definition list's lines too), so the
            // pre-pass read the fence in the same item. The rules below only
            // for a fence the pre-pass did not see.
            #if DEBUG
            Self.fenceRecordReads.add()
            #endif
            if let record = fences[lineMap[start]] {
                let stop = record.stop?.line ?? Int.max
                while next < lines.count, lineMap[next] < stop {
                    codeLines.append(Self.removingIndentation(lines[next], upTo: fenceIndent))
                    next += 1
                }
                // A closing line is the fence's.
                if next < lines.count, lineMap[next] == stop, record.stop?.consumed == true { next += 1 }
                appendFencedBlock(language: language, code: codeLines, at: start)
                return next
            }
            reading: while next < lines.count {
                if let column = endsBelow {
                    // A line the pre-pass took out stood here: it ended the
                    // fence before that line (`VerbatimRegions
                    // .endItemFence`) and read it afresh as a definition, so
                    // the fence ends here too — ONE decision, the pre-pass's.
                    if lineMap[next] != lineMap[next - 1] + 1 { break reading }
                    let line = lines[next]
                    switch Self.itemFenceLine(line, of: opening, itemColumn: column,
                                              containerColumn: { nesting.contentColumn(owning: line) }) {
                    case .ends:
                        break reading
                    case .closes:
                        next += 1
                        break reading
                    case .code:
                        codeLines.append(Self.removingIndentation(line, upTo: fenceIndent))
                        next += 1
                        continue reading
                    }
                }
                if Self.closesFence(Self.markerLine(lines[next]), opening) {
                    next += 1
                    break
                }
                codeLines.append(Self.removingIndentation(lines[next], upTo: fenceIndent))
                next += 1
            }
            appendFencedBlock(language: language, code: codeLines, at: start)
            return next
        }
        // The block a fence at `start` makes of its code lines: a code
        // block, a Mermaid diagram or an SVG picture.
        func appendFencedBlock(language: String, code codeLines: [String], at start: Int) {
            let codeContent = codeLines.joined(separator: "\n")
            // `sourceLine`: the OPENING fence's line.
            let sourceLine = lineMap[start]
            if language.lowercased() == "mermaid" {
                blocks.append(.mermaidDiagram(index: blockIndex, source: codeContent, sourceLine: sourceLine))
            } else if language.lowercased() == "svg" {
                blocks.append(.svgImage(index: blockIndex, source: codeContent, sourceLine: sourceLine))
            } else {
                blocks.append(.codeBlock(index: blockIndex, code: codeContent, language: language,
                                         sourceLine: sourceLine))
            }
            blockIndex += 1
        }

        // A source line the pre-pass took out of `lines` (a definition, a
        // footnote's lines): it started a block there — at the margin it
        // ends a list (GitHub) — or, a link definition, the paragraph it is
        // read from (`ListNesting.definition`). Not a blank line, nor a line
        // a definition goes on with (a link's title or destination, a
        // footnote's text: `definitionContinuations`,
        // `footnoteContinuations`): a lazy one at the margin keeps the item
        // the definition is in open, as in the pre-pass (else the
        // loop's nesting closed it, the pre-pass's kept it open).
        #if DEBUG
        // The quote groups the quote branch read (`NestingTrace`).
        var tracedQuoteGroup = 0
        #endif
        func hearRemovedLine(_ removed: Int) {
            #if DEBUG
            nestingTrace?.loop[removed] = nesting.items.map(\.owner)
            #endif
            guard !Self.isBlank(allLines[removed]), !definitionContinuations.contains(removed),
                  !footnoteContinuations.contains(removed) else { return }
            if linkDefinitionStarts.contains(removed) {
                nesting.definition(startingAt: allLines[removed], sourceLine: removed)
            } else {
                nesting.block(startingAt: allLines[removed])
            }
        }

        while i < lines.count {
            // The item that owns the block(s) this turn appends, and where in
            // `blocks` they start (after the text the branch flushed first).
            var turnOwner: (owner: ListNesting.Owner?, from: Int)?
            // Every turn consumes at least one line. A branch that decides on a
            // line its own loop then refuses would otherwise re-enter it for
            // ever (a quote marker after a no-break space did, 9bbf6ae): DEBUG
            // stops there, Release keeps the line as text and goes on.
            let turnStart = i
            defer {
                if let turnOwner, let owner = turnOwner.owner, turnOwner.from < blocks.count {
                    for position in turnOwner.from..<blocks.count { everyBlockOwner[position] = owner }
                }
                // The lines this turn's block took after its first tell the
                // nesting nothing (they were read with it), but the lines the
                // pre-pass took out from among them — a footnote between a
                // quote's lines or in a definition list's, the blank line it
                // put where one stood — started blocks there, as it told its
                // own nesting (constraint 21): heard here, in order, before
                // the next turn. Walked only when the turn holds such a line
                // (a gap in its line numbers, or a footnote's blank): a fence
                // of 200 000 lines costs one comparison here.
                #if DEBUG
                let tracing = nestingTrace != nil
                #else
                let tracing = false
                #endif
                if i > turnStart + 1, i <= lines.count,
                   tracing || !footnoteBlanks.isEmpty || lineMap[i - 1] - lineMap[turnStart] > i - 1 - turnStart {
                    for taken in (turnStart + 1)..<i {
                        for removed in (lineMap[taken - 1] + 1)..<max(lineMap[taken - 1] + 1, lineMap[taken]) {
                            hearRemovedLine(removed)
                        }
                        #if DEBUG
                        if let nestingTrace, nestingTrace.loop[lineMap[taken]] == nil {
                            nestingTrace.loop[lineMap[taken]] = nesting.items.map(\.owner)
                        }
                        #endif
                        if footnoteBlanks.contains(lineMap[taken]) {
                            nesting.block(startingAt: allLines[lineMap[taken]])
                        }
                    }
                }
                if i <= turnStart {
                    assertionFailure("MarkdownBlockParser: no line consumed at \(turnStart)")
                    textBuffer.append((line: lines[turnStart], originalIndex: lineMap[turnStart]))
                    i = turnStart + 1
                }
            }
            var line = lines[i]
            // Original-document line of the block that starts here (definition
            // lines were dropped from `lines`, so `i` alone is not the answer).
            let sourceLine = lineMap[i]
            // Definitions the pre-pass took out of the lines before this one
            // started blocks there: at the margin they end a list (GitHub).
            // Not the lines below a definition it took with it (a title or
            // destination: that definition's text, `definitionContinuations`).
            let firstRemoved = i > 0 ? lineMap[i - 1] + 1 : firstContentLine
            if firstRemoved < sourceLine {
                for removed in firstRemoved..<sourceLine { hearRemovedLine(removed) }
            }
            #if DEBUG
            if let nestingTrace, nestingTrace.loop[sourceLine] == nil {
                nestingTrace.loop[sourceLine] = nesting.items.map(\.owner)
            }
            #endif

            // A rule's shape four or more columns past the content of the
            // item the line reaches (the margin outside lists) is no rule:
            // text under a paragraph, indented code below without one. Made
            // text here, once, before anything reads it
            // (`MarkdownRenderer.indentedRuleAsText`).
            if let text = MarkdownRenderer.indentedRuleAsText(line, containerColumn: nesting.contentColumn(owning: line)) {
                line = text
            }

            // The end of the HTML block an open `<p>` is in: a blank line
            // closes it (`LayoutStack.closeParagraph`).
            if layout.paragraphIsOpen, Self.isBlank(line) { changeLayout { $0.closeParagraph() } }

            // A container's first line of content that is not its summary:
            // the container gets the default one before it. A comment
            // between the tag and `<summary>` is no content (a browser
            // still takes that summary).
            if let open = openContainers.last, open.bodyStart == nil, !Self.isBlank(line),
               !HTMLBlockSyntax.startsSummary(line),
               HTMLBlockSyntax.commentStart(in: line, contentColumn: nesting.contentColumn(owning: line)) == nil {
                appendSummary(nil, line: open.sourceLine)
            }

            // What every block marker below is looked for in (`markerLine`).
            let trimmedLine = Self.markerLine(line)

            // Indented code (CommonMark): under a list item four columns past
            // the item's content column, at the top level four columns
            // (1.17); never after paragraph text or in an HTML block
            // (`ListNesting.readIndentedCode`).
            // FIRST: such a line is code whatever it looks like (a fence, `#`,
            // `- x`, `$$`). Blank lines inside it are code; trailing ones are not.
            let code = nesting.readIndentedCode(line)
            if nesting.htmlBlockEndedParagraph {
                // An HTML block right under paragraph text (`- a⏎<div>`,
                // `text⏎<pre>`) ends that paragraph: the text run
                // ends before it, as the joining cannot tell. An `<img>` line
                // at the margin under an item's text is one too (a lone tag,
                // as GitHub reads it there), but CommonMark goes on with the
                // paragraph lazily: our picture, a break before it.
                if cutsParagraph(lines, at: i, references: referenceDefinitions) {
                    Self.breakBeforeCut(&textBuffer)
                }
                flushTextBuffer(&textBuffer, to: &blocks, index: &blockIndex, pending: &pendingRows, folds: lineBreakFolds, definitions: inlineDefinitions)
            }
            if let code {
                flushTextBuffer(&textBuffer, to: &blocks, index: &blockIndex, pending: &pendingRows, folds: lineBreakFolds, definitions: inlineDefinitions)
                turnOwner = (nesting.block(startingAt: line), blocks.count)
                var codeLines: [String] = []
                var end = i
                var j = i
                while j < lines.count {
                    // A line the pre-pass took out (a link definition) ends the
                    // code: CommonMark reads it where it stands, so the code
                    // stops above it (`lines` no longer holds it).
                    if j > i, lineMap[j] > lineMap[j - 1] + 1,
                       (lineMap[j - 1] + 1..<lineMap[j]).contains(where: { !Self.isBlank(allLines[$0]) }) {
                        break
                    }
                    if Self.isBlank(lines[j]) {
                        codeLines.append(Self.removingIndentation(lines[j], upTo: code.columns))
                    } else if Self.indentColumns(lines[j]) >= code.columns {
                        codeLines.append(Self.removingIndentation(lines[j], upTo: code.columns))
                        end = j + 1
                    } else {
                        break
                    }
                    j += 1
                }
                codeLines.removeLast(j - end)
                blocks.append(.codeBlock(index: blockIndex, code: codeLines.joined(separator: "\n"), language: "",
                                         sourceLine: sourceLine))
                blockIndex += 1
                i = end
                continue
            }

            // Fenced code block — check BEFORE math to protect $$ inside code blocks
            // Four columns past the line's container a fence opens nothing
            // (`fenceOpening(_:containerColumn:)`): paragraph text.
            if let opening = Self.fenceOpening(line, containerColumn: nesting.contentColumn(owning: line)) {
                flushTextBuffer(&textBuffer, to: &blocks, index: &blockIndex, pending: &pendingRows, folds: lineBreakFolds, definitions: inlineDefinitions)
                // A fence indented under a list item is that item's, and
                // ends where the item ends if nothing closes it first.
                let itemColumn = nesting.contentColumn(owning: line)
                turnOwner = (nesting.block(startingAt: line), blocks.count)
                i = takeFencedBlock(opening, fenceLine: line, at: i, endsBelow: itemColumn > 0 ? itemColumn : nil)
                continue
            }

            // Display math block $$...$$ — after code block check to protect $$
            // inside code. A `$$` line that is paragraph text (`mathOpening`:
            // `$$x$$ text`, unclosed) falls through to the text branches.
            let mathOpening: MathOpening? = trimmedLine.hasPrefix("$$")
                ? Self.mathOpening(trimmedLine, nextMathLine: nextMath[i],
                                   nextMathMarker: nextMath[i].map { Self.markerLine(lines[$0]) })
                : nil
            if let mathOpening, mathOpening != .text {
                Self.breakBeforeCut(&textBuffer)
                flushTextBuffer(&textBuffer, to: &blocks, index: &blockIndex, pending: &pendingRows, folds: lineBreakFolds, definitions: inlineDefinitions)
                turnOwner = (nesting.block(startingAt: line), blocks.count)

                let afterDollar = String(trimmedLine.dropFirst(2)).trimmingCharacters(in: .whitespaces)

                // Single-line: $$content$$ (must have content between delimiters)
                guard case .block(let closingLine, let closingText) = mathOpening else {
                    if case .singleLine(let latex) = mathOpening, !latex.isEmpty {
                        blocks.append(.mathBlock(index: blockIndex, latex: latex, sourceLine: sourceLine))
                        blockIndex += 1
                    }
                    i += 1
                    continue
                }

                // Multi-line: up to and including the closing line.
                let latex = Self.mathBlockLatex(afterOpening: afterDollar, lines: lines[(i + 1)..<closingLine],
                                                closingText: closingText)
                i = closingLine + 1

                if !latex.isEmpty {
                    // Opening `$$` line, not the closing one.
                    blocks.append(.mathBlock(index: blockIndex, latex: latex, sourceLine: sourceLine))
                    blockIndex += 1
                }
                continue
            }

            // HTML blocks (`HTMLBlockSyntax`) — after code and math, whose
            // lines are verbatim, before every other block start.
            //
            // A comment (`<!--` … `-->`, kind 2) is drawn as nothing, as on
            // GitHub. It may interrupt a paragraph and ends one; at the
            // margin it ends a list, like any block: it draws no row, so it
            // stands in for one in the ordered-list walk (`ListOwners
            // .hidden`). It starts at most three columns past the content
            // column of the item that owns the line and ends with that item
            // (`commentBlock`). Text beside it (after a `-->`) is shown, a
            // paragraph of its own (the HTML block ends with that line),
            // drawn as text whatever it starts with (`asParagraphLine`) and
            // owned by the item the comment is in; a container tag after it
            // is read as a container line.
            if let comment = HTMLBlockSyntax.commentBlock(in: lines, at: i,
                                                          contentColumn: Self.commentColumn(of: line, marker: trimmedLine,
                                                                                            in: nesting),
                                                          closerFollows: { commentCloserFollows(lineMap[$0]) }) {
                flushTextBuffer(&textBuffer, to: &blocks, index: &blockIndex, pending: &pendingRows, folds: lineBreakFolds, definitions: inlineDefinitions)
                let owner = nesting.block(startingAt: line)
                hiddenStarts.append((position: blocks.count, owner: owner))
                showText(of: comment, owner: owner)
                guard let tail = comment.containerTail else {
                    i = comment.end
                    continue
                }
                // `<!-- x --><details>`: the rest of the comment's last line,
                // at that line's indentation, is a container line — read in
                // THIS turn, never by the next turn's branches (as indented
                // code: `- a⏎  <!--⏎          --> <details>`), as the
                // pre-pass reads it (`VerbatimRegions.commentLine`).
                // A tail the container line reader refuses (`<p
                // align="center">x</p> tail`, `<hr> tail`) is no
                // `containerTail`: it was shown above as the comment's text
                // (`readsAsContainerLine`, review M2).
                let last = comment.end - 1
                lines[last] = String(lines[last].prefix(while: { $0 == " " || $0 == "\t" })) + tail
                if let html = HTMLBlockSyntax.containerLine(in: lines, at: last) {
                    i = takeContainerLine(html, at: last)
                } else {
                    i = comment.end
                }
                continue
            }

            // A data table written in HTML (`htmlDataTable`, #68 T9b): a
            // text-only `<table>` with a header row is the `.table` its
            // Markdown twin gives, one without a header row a
            // `.headerlessGrid` (O29) — read before the container line would
            // read its tags as layout. The pre-pass read it at this point,
            // once (`htmlTables`); not one an item owns, nor in a raw-text
            // block (both draw as before). Its `<table>` opens and closes a
            // layout entry around it with no alignment of its own: an open
            // `<p>` ends there, as in HTML, and the containers around it
            // stamp it as they stamp the twin (a table is drawn natural,
            // `drawnAlignment`). Read on the SOURCE lines, as the pre-pass
            // reads it: a line taken out between its opener and its closer
            // refuses it here (`last`), and the lines are layout again.
            if Self.leadsWithTableTag(line), nesting.contentColumn(owning: line) == 0, !nesting.lineIsRawText,
               let table = htmlTables[sourceLine],
               case let last = i + (table.end - 1 - sourceLine), last < lineMap.count,
               lineMap[last] == table.end - 1 {
                flushTextBuffer(&textBuffer, to: &blocks, index: &blockIndex, pending: &pendingRows, folds: lineBreakFolds, definitions: inlineDefinitions)
                turnOwner = (nesting.block(startingAt: line), blocks.count)
                applyLayout(HTMLBlockSyntax.LayoutTag(name: "table", isClosing: false, alignment: nil), ownedByItem: false)
                var headers = table.headers
                var rows = table.rows
                // Cells are rendered later without the definitions, as a
                // Markdown table's are (`ReferenceLinks`).
                if !referenceDefinitions.isEmpty || !footnoteDefinitions.isEmpty {
                    headers = headers.map {
                        ReferenceLinks.inlined($0, definitions: referenceDefinitions, footnoteIds: listedFootnoteIds)
                    }
                    rows = rows.map {
                        $0.map { ReferenceLinks.inlined($0, definitions: referenceDefinitions, footnoteIds: listedFootnoteIds) }
                    }
                }
                if !table.ids.isEmpty { anchorsBefore[blocks.count, default: []] += table.ids }
                blocks.append(.table(index: blockIndex, headers: headers, rows: rows, alignments: table.alignments,
                                     style: table.style, sourceLine: sourceLine,
                                     bodySourceLines: table.bandLines + [table.end]))
                blockIndex += 1
                applyLayout(HTMLBlockSyntax.LayoutTag(name: "table", isClosing: true, alignment: nil), ownedByItem: false)
                i = last + 1
                continue
            }

            // A table row written a cell per line, every cell a picture
            // over its caption (`<td><img …><br><em>caption</em></td>`,
            // 1.18 O28; `picturesOverCaptions`): the pictures are one row,
            // drawn where its first cell opens, and each cell's line is
            // then read as the layout line it is with its picture taken
            // out — its caption the cell's paragraph, as a caption row's
            // cell is — which the parse's last step folds under its picture
            // (`foldingCaptions`). Only where a row is open and no item
            // owns the line.
            if layout.innermostIsFreshRow, !nesting.lineIsRawText, nesting.contentColumn(owning: line) == 0,
               let cells = Self.picturesOverCaptions(at: i, in: lines), let last = cells.last {
                flushTextBuffer(&textBuffer, to: &blocks, index: &blockIndex, pending: &pendingRows, folds: lineBreakFolds, definitions: inlineDefinitions)
                notePictured(i..<last.line + 1)
                // The row takes the alignment in its first cell, as a row
                // of picture cells does (`imageParagraph`).
                applyLayout(cells[0].open, ownedByItem: false)
                captionFolds.append(CaptionFold(row: blocks.count,
                                                cells: cells.map { $0.caption == nil ? nil : lineMap[$0.line] },
                                                aligned: cells.map { $0.open.alignment != nil },
                                                endLine: lineMap[last.line]))
                // The anchors of its cells and pictures (`<td id>`, `<img
                // id>`, an `<a name>` the picture's tags hold — `<img><br><a
                // name="x"></a>Caption` reads the `<a>` with them): the
                // row's, at its top, as a line of pictures' are
                // (`pictureLineAnchors`); a caption's own go to the row with
                // it (`anchorsMovedToRows`).
                var anchors: [String] = []
                for cell in cells {
                    anchors += [cell.open.id, cell.picture.id].compactMap { $0 }
                    guard HTMLAnchors.mayHoldAnchor(lines[cell.line]) else { continue }
                    let captioned = cell.caption.map(activeRenderer.inlineAnchorNames) ?? []
                    anchors += activeRenderer.inlineAnchorNames(lines[cell.line])
                        .filter { !anchors.contains($0) && !captioned.contains($0) }
                }
                if !anchors.isEmpty { anchorsBefore[blocks.count, default: []] += anchors }
                let images = cells.indices.map { index in
                    RowImage(url: cells[index].picture.url, alt: cells[index].picture.alt,
                             link: cells[index].picture.link.flatMap { MarkdownRenderer.linkURL(for: $0) },
                             separator: index == 0 ? .none : .space, width: cells[index].picture.width)
                }
                blocks.append(.imageRow(index: blockIndex, images: images, sourceLine: sourceLine))
                blockIndex += 1
                for (index, cell) in cells.enumerated() {
                    guard let caption = cell.caption else {
                        // The picture alone: a line of pictures, as the
                        // image path reads one (paragraph text for the
                        // list nesting, its tags moving the alignment).
                        _ = nesting.text(lines[cell.line], sourceLine: lineMap[cell.line])
                        if index > 0 { applyLayout(cell.open, ownedByItem: false) }
                        applyLayout(cell.close, ownedByItem: false)
                        continue
                    }
                    // Its `id` is the row's already (above).
                    var open = cell.open
                    open.id = nil
                    let events: [HTMLBlockSyntax.ContainerEvent] = (index == 0 ? [] : [.layout(open)])
                        + [.text(caption), .layout(cell.close)]
                    _ = takeContainerLine(HTMLBlockSyntax.ContainerLine(events: events, end: cell.line + 1,
                                                                        opensComment: false,
                                                                        endsInText: cell.endsInText),
                                          at: cell.line)
                }
                i = last.line + 1
                continue
            }

            // A container line (`takeContainerLine`). Inside a raw-text
            // block no layout tag is read (`ListNesting.lineIsRawText`).
            if let html = HTMLBlockSyntax.containerLine(in: lines, at: i, readsLayout: !nesting.lineIsRawText) {
                i = takeContainerLine(html, at: i)
                continue
            }

            // ATX headers (# H1 ... ###### H6) — detect at block level, up
            // to three columns past the content column of the item that owns
            // the line (`atxHeading`): such a heading is the item's, drawn at
            // its text (`startsAtItemText`).
            if let (level, title) = Self.atxHeading(line, contentColumn: nesting.contentColumn(owning: line)) {
                flushTextBuffer(&textBuffer, to: &blocks, index: &blockIndex, pending: &pendingRows, folds: lineBreakFolds, definitions: inlineDefinitions)
                turnOwner = (nesting.block(startingAt: line), blocks.count)
                // Headings are rendered later without the definitions (`ReferenceLinks`).
                blocks.append(.heading(index: blockIndex, level: level,
                                       title: ReferenceLinks.inlinedHeading(title, definitions: referenceDefinitions,
                                                                            footnoteIds: listedFootnoteIds),
                                       sourceLine: sourceLine))
                blockIndex += 1
                i += 1
                continue
            }

            // HTML headings (`htmlHeading`, #68 T4): a page's `<h2>Title</h2>`
            // is the heading block `## Title` is, on its opener's line; the
            // pre-pass reads the same lines at the same point. Not one an
            // item owns, nor in a raw-text block: those draw as before. Its
            // own `align` is a layout entry around it (an opener closes an
            // open `<p>`, as in HTML); without one it takes the alignment
            // around it. Its leading pictures are drawn above it, on the same
            // line, so the rows stay in source order and the heading still
            // opens its section there. The lines after its closer up to the
            // blank line stay the HTML block's text (the nesting's
            // `htmlBlockOpen`): no indented code. A Setext underline does
            // take the line above it (`<h2>T</h2>⏎text⏎---` is the heading
            // "text"), as after every layout closer and a data table: the
            // lane's rule, where GitHub keeps both as the block's text. Read
            // on the SOURCE lines, as the pre-pass reads it: a definition
            // the pre-pass took out below the opener ends it for both; the
            // lines it takes are none (`htmlHeading` refuses their shapes),
            // so they stand in `lines` one after another (`last`).
            if Self.leadsWithHeadingTag(line), nesting.contentColumn(owning: line) == 0, !nesting.lineIsRawText,
               let read = htmlHeadingReads.taking(allLines, at: sourceLine),
               let heading = Self.drawnHTMLHeading(read, renderer: renderer, verdicts: &setextTitleVerdicts),
               case let last = i + (heading.end - 1 - sourceLine), last < lineMap.count,
               lineMap[last] == heading.end - 1 {
                flushTextBuffer(&textBuffer, to: &blocks, index: &blockIndex, pending: &pendingRows, folds: lineBreakFolds, definitions: inlineDefinitions)
                turnOwner = (nesting.block(startingAt: line), blocks.count)
                let name = "h\(heading.level)"
                applyLayout(HTMLBlockSyntax.LayoutTag(name: name, isClosing: false, alignment: heading.alignment),
                            ownedByItem: false)
                let firstBlock = blocks.count
                for picture in heading.pictures {
                    blocks.append(.image(index: blockIndex, url: picture.url, alt: picture.alt, width: picture.width,
                                         link: picture.link.flatMap { MarkdownRenderer.linkURL(for: $0) },
                                         sourceLine: sourceLine))
                    blockIndex += 1
                }
                if !heading.title.isEmpty {
                    blocks.append(.heading(index: blockIndex, level: heading.level,
                                           title: ReferenceLinks.inlinedHeading(heading.title,
                                                                                definitions: referenceDefinitions,
                                                                                footnoteIds: listedFootnoteIds),
                                           sourceLine: sourceLine))
                    blockIndex += 1
                }
                applyLayout(HTMLBlockSyntax.LayoutTag(name: name, isClosing: true, alignment: nil), ownedByItem: false)
                // Its `id`: where the heading element starts, its first
                // block (a leading picture's when it has one; the next
                // block's when it draws none).
                if let id = heading.id { anchorsBefore[firstBlock, default: []].append(id) }
                i = last + 1
                continue
            }

            // A PARAGRAPH made only of images, plain and/or linked
            // (`imageParagraph`): README badges one per line, `![a](x)
            // ![b](y)`, consecutive image lines — GitHub's one `<p>` of
            // inline pictures. Two or more are one `.imageRow` (pictures
            // that wrap like words); a lone one is the `.image` block, with
            // its link when it has one (click = follow it). Only where a
            // paragraph can start, and only when the paragraph ends with its
            // images: text before or after keeps the lines below.
            if i >= imageParagraphSkip, Self.noParagraphOpen(textBuffer) {
                switch imageParagraph(at: i, in: lines, references: referenceDefinitions,
                                      containerColumn: nesting.contentColumn(owning: line)) {
                case .images(let images, let end, let layoutTags, let pictureIds):
                    notePictured(i..<end)
                    flushTextBuffer(&textBuffer, to: &blocks, index: &blockIndex, pending: &pendingRows, folds: lineBreakFolds, definitions: inlineDefinitions)
                    // The anchors on the paragraph's lines, for its one block
                    // (`<a name="logo"><img …></a>`, `<img id>`,
                    // `<p align="center" id="logo"><img …></p>`).
                    let anchors = Self.pictureLineAnchors(layout: layoutTags, pictureIds: pictureIds,
                                                          lines: lines[i..<end], renderer: activeRenderer)
                    if !anchors.isEmpty { anchorsBefore[blocks.count, default: []] += anchors }
                    // The paragraph's block takes the alignment at its
                    // first picture; the rest of its tags move it after.
                    let ownedByItem = !layoutTags.isEmpty && nesting.contentColumn(owning: line) > 0
                    for event in layoutTags where event.beforeImage == 0 { applyLayout(event.tag, ownedByItem: ownedByItem) }
                    // Paragraph text for the list nesting, as an image line
                    // always was (an item's paragraph; the picture or row is
                    // drawn at the item's text, like a lone image). Its other
                    // lines continue that paragraph: nothing more to tell.
                    turnOwner = (nesting.text(line, sourceLine: sourceLine), blocks.count)
                    if images.count == 1, let image = images.first {
                        blocks.append(.image(index: blockIndex, url: image.url, alt: image.alt, width: image.width,
                                             link: image.link, sourceLine: sourceLine))
                    } else {
                        // A table row of pictures, each in a cell of its own
                        // (the first in the cell open now, every other after
                        // a cell opener of its own), at the margin: its
                        // table's next row may be its captions (O28).
                        if layout.innermostIsRowsFirstCell, !nesting.lineIsRawText, nesting.contentColumn(owning: line) == 0,
                           (1..<images.count).allSatisfy({ picture in
                               layoutTags.contains { $0.beforeImage == picture && !$0.tag.isClosing
                                   && HTMLBlockSyntax.isCellTag($0.tag.name) }
                           }),
                           let captions = Self.captionRow(after: end, in: lines, pictures: images.count),
                           // Labels written ABOVE their pictures, row after
                           // row: the text row under these pictures is the
                           // next pictures' labels (O28 review).
                           !(Self.pictureRowFollows(captions.endLine, in: lines)
                             && Self.labelRowAbove(start: i, in: lines,
                                                   takenUntil: captionFolds.last.map { $0.endLine } ?? -1, lineMap: lineMap)) {
                            captionFolds.append(CaptionFold(row: blocks.count, cells: captions.cells.map { $0.map { lineMap[$0] } },
                                                            aligned: captions.aligned, endLine: lineMap[captions.endLine]))
                        }
                        blocks.append(.imageRow(index: blockIndex, images: images, sourceLine: sourceLine))
                    }
                    blockIndex += 1
                    for event in layoutTags where event.beforeImage > 0 { applyLayout(event.tag, ownedByItem: ownedByItem) }
                    i = end
                    continue
                case .notImages(let checkedUntil):
                    // The lines up to there belong to a paragraph that is
                    // not images only: no image paragraph starts inside it,
                    // and scanning them again from each line would be
                    // quadratic on a long run of image lines.
                    imageParagraphSkip = checkedUntil
                }
            }

            // Standalone image line: one OR MORE images and nothing else. Each
            // becomes its own `.image` block, all on this line's `sourceLine`
            // (`![a](x.png) ![b](y.png)` is two pictures, not one bogus url).
            // Reached only for a line inside a longer paragraph (text before
            // or after it): the pre-1.15 behaviour, kept.
            if let images = InlineSyntaxScanner.standaloneImages(in: line[...], references: referenceDefinitions) {
                notePictured(i..<i + 1)
                Self.breakBeforeCut(&textBuffer)
                flushTextBuffer(&textBuffer, to: &blocks, index: &blockIndex, pending: &pendingRows, folds: lineBreakFolds, definitions: inlineDefinitions)
                // Paragraph text in CommonMark: an item's paragraph goes on.
                turnOwner = (nesting.text(line, sourceLine: sourceLine), blocks.count)
                for image in images {
                    // The alt is caption text: references decoded like any inline
                    // text (an `<img alt>` is decoded by `HTMLImageSyntax`).
                    blocks.append(.image(index: blockIndex, url: image.url, alt: HTMLEntities.decode(image.alt),
                                         width: nil, sourceLine: sourceLine))
                    blockIndex += 1
                }
                i += 1
                continue
            }

            // HTML image line (T-C): nothing but `<img>` tags and layout
            // wrappers (`<p align="center">`, `</p>`, `<a …>`, …), possibly an
            // `<img` tag spread over several lines. Each `<img>` is an
            // `.image` block on the line its tag STARTS on.
            //
            // A wrapper-only line produces no block and never shows up as
            // literal text. One that starts an HTML block right under
            // paragraph text (`</p>`, `<div …>`: kind 6) has ended that
            // paragraph above (`htmlBlockEndedParagraph`, as on
            // GitHub); any other (`<a …>`, `</a>` inside a paragraph) is a
            // no-op, as if the line were not there. The exceptions are
            // `<br>`-only lines: right after
            // buffered text GitHub renders one as a line break, so it becomes
            // a CommonMark hard break (two trailing spaces) on that line; a
            // run of them standing ALONE (`standingLineBreaks`: a blank line
            // or the document's edge on both sides) is a line of space per
            // tag. Anywhere else (next to a picture line) it stays a
            // no-op. The definition-list forward scans skip wrapper lines the
            // same way (`wrapperOnlyLine`).
            if let html = htmlImageLine(lines, at: i) {
                // Its anchors (`<a id="x"></a>` alone, `<div id="box">`,
                // `<a name="x"><img …></a>`), for the block that comes next —
                // the paragraph this line goes on, or the line's first
                // picture; an `<img id>` is its own picture's.
                let anchorNames = Self.pictureLineAnchors(layout: html.layout, lines: lines[i..<html.end],
                                                          renderer: activeRenderer)
                if html.images.isEmpty {
                    if !anchorNames.isEmpty { noteAnchorLine(lineMap[i], anchorNames) }
                    // A wrapper-only layout line (`<p align="center">`,
                    // `</div>`): a paragraph boundary that moves the alignment.
                    // Led by another tag (`<br><p>`, `<a …><div>`) it starts
                    // no HTML block (neither kind 6 nor one complete tag): a
                    // no-op as before, its layout tags unread, so the
                    // paragraph goes on (`a⏎<br><p>⏎b` is "a b").
                    if !html.layout.isEmpty, html.leadsWithLayout {
                        let ownedByItem = nesting.contentColumn(owning: line) > 0
                        for event in html.layout { applyLayout(event.tag, ownedByItem: ownedByItem) }
                    }
                    if html.lineBreakOnly, let last = textBuffer.indices.last, !Self.isBlank(textBuffer[last].line) {
                        Self.foldLineBreaks(line, into: &textBuffer[last].line,
                                            recording: &lineBreakFolds[textBuffer[last].originalIndex])
                    } else if html.lineBreakOnly,
                              let run = Self.standingLineBreaks(lines, at: i, sourceLine: { lineMap[$0] },
                                                                allLines: allLines, firstContentLine: firstContentLine) {
                        flushTextBuffer(&textBuffer, to: &blocks, index: &blockIndex, pending: &pendingRows, folds: lineBreakFolds, definitions: inlineDefinitions)
                        turnOwner = (nesting.text(line, sourceLine: sourceLine), blocks.count)
                        blocks.append(.text(index: blockIndex, renderer.emptyLines(run.breaks), sourceLine: sourceLine,
                                            joinsPrevious: false))
                        blockIndex += 1
                        i = run.end
                        continue
                    }
                } else {
                    notePictured(i..<html.end)
                    Self.breakBeforeCut(&textBuffer)
                    flushTextBuffer(&textBuffer, to: &blocks, index: &blockIndex, pending: &pendingRows, folds: lineBreakFolds, definitions: inlineDefinitions)
                    if !anchorNames.isEmpty { anchorsBefore[blocks.count, default: []] += anchorNames }
                    // Inline HTML in a paragraph for CommonMark: as an image line.
                    turnOwner = (nesting.text(line, sourceLine: sourceLine), blocks.count)
                    // Its layout tags move the alignment between its pictures
                    // (`<p align="center"><img></p>`: the picture inside).
                    var nextLayout = 0
                    let ownedByItem = !html.layout.isEmpty && nesting.contentColumn(owning: line) > 0
                    for (number, tag) in html.images.enumerated() {
                        while nextLayout < html.layout.count, html.layout[nextLayout].beforeImage <= number {
                            applyLayout(html.layout[nextLayout].tag, ownedByItem: ownedByItem)
                            nextLayout += 1
                        }
                        if let id = tag.id { anchorsBefore[blocks.count, default: []].append(id) }
                        // `<a href="…"><img></a>` (on one line, or an `<a
                        // href>` line over picture lines): the picture is the link.
                        blocks.append(.image(index: blockIndex, url: tag.url, alt: tag.alt, width: tag.width,
                                             link: tag.link.flatMap { MarkdownRenderer.linkURL(for: $0) },
                                             sourceLine: lineMap[i + tag.lineOffset]))
                        blockIndex += 1
                    }
                    for event in html.layout[nextLayout...] { applyLayout(event.tag, ownedByItem: ownedByItem) }
                }
                i = html.end
                continue
            }

            // Setext headers (underlined headers): the WHOLE paragraph above
            // the underline is the heading (CommonMark, GitHub), on the
            // paragraph's first line. Its title keeps the lines' breaks
            // (`setextTitle`): shown as spaces, dropped by the anchor. Not a
            // list item's paragraph (`- a` over `===` is the item's text, over
            // `---` the list and a rule) nor a quote line's (the quote branch
            // takes those, lazy lines included).
            //
            // NOTE: no `!isTableSeparator(nextLine)` guard — a line of pure
            // dashes ALWAYS matches the table-separator pattern (pipes are
            // optional in it), which once made setext H2 unreachable. A
            // pipe-bearing separator is no `SetextUnderline` anyway.
            // (Caught by ParserTests.testSetextHeadings.)
            //
            // The paragraph is the one `ListNesting` reads `line` into
            // (`setextParagraph`): a plain paragraph, never an item's own text
            // nor one after an empty item (`-⏎b⏎-`: `b` alone). The underline
            // counts only inside that paragraph's item and less than four
            // columns past its content (`SetextUnderline.underlines`): under
            // an item's later paragraph a `-` at the margin is the next item,
            // `--` lazy text (`- a⏎⏎  b⏎--`), and `foo⏎    --` is text. Under
            // a definition with terms above (`Term⏎: def⏎-`) one or two dashes
            // leave the definition list as it was in 1.16.
            let trimmed = trimmedLine
            // The underline under this line, if any: read ONCE for both
            // branches below — every line of a document is asked, and the
            // test scans the whole line (asked twice, plain text
            // parsed 4.7 % slower).
            let nextUnderline = i + 1 < lines.count && !trimmed.isEmpty && !trimmed.contains("|")
                && !trimmed.hasPrefix(">") ? SetextUnderline(lines[i + 1]) : nil
            // Whether the paragraph from source line `start` to this one
            // draws nothing (`setextTitleDrawsNothing`): then it is no
            // heading, and the text branch ends it with this line
            // (`titleDrewNothing`), as the definitions pre-pass does.
            func titleDrawsNothing(from start: Int) -> Bool {
                let titleStart = Self.setextTitleStart(start, through: sourceLine) {
                    linkDefinitionStarts.contains($0) || definitionContinuations.contains($0)
                }
                guard Self.setextTitleDrawsNothing(allLines[titleStart...sourceLine],
                                                   renderer: renderer, verdicts: &setextTitleVerdicts) else { return false }
                titleDrewNothing = sourceLine
                return true
            }
            // A list item's FIRST paragraph over an underline at the item's
            // text (`1. a⏎   ---`, `- a⏎  =`; 1.17): the paragraph is the
            // item's heading row (`headingItems`), the item goes on, its
            // list counts on. At the margin the underline is no item's
            // (`- a⏎---`: a rule after the list). Only of PARAGRAPH text
            // (`itemTextIsParagraph`): `- <!-- c -->⏎  ---` is no heading.
            if let underline = nextUnderline,
               let item = nesting.itemSetextParagraph(endingWith: line, sourceLine: sourceLine,
                                                      opensHTMLText: Self.opensLinkAlone(line)),
               underline.underlines(ownerColumn: item.contentColumn),
               Self.itemTextIsParagraph(textBuffer.last { $0.originalIndex == item.itemLine }?.line ?? line) {
                let itemAt = textBuffer.lastIndex { $0.originalIndex == item.itemLine }
                // The item's lines as its paragraph's flush reads them: a
                // `<br>` line folded into one whose end is inside a code span
                // is that line again (`unfoldedLines`).
                let itemLines = itemAt.map {
                    Self.unfoldedLines(textBuffer[$0...], then: line, folds: lineBreakFolds, definitions: inlineDefinitions)
                }
                let itemLine = itemLines?.first ?? line
                // The title's lines from `start` on the item line. An empty
                // item's first text is on the next line (`-⏎  a⏎  ---`).
                let following = itemLines.map { Array($0.dropFirst()) } ?? []
                func title(from start: String.Index) -> [String] {
                    ([String(itemLine[start...])] + following).filter { !Self.isBlank($0) }
                }
                // A task's title starts after its box, which the row draws
                // (`- [ ] x⏎  ===` is "☐ x"): as its item line's text.
                // Only when a title is left: `- [ ] ⏎  ===` is the h1
                // "[ ]" under a bullet (markdown-it-py `<li><h1>[ ]</h1>`, the
                // shape `- [ ]⏎  ===` has), never a box over an empty title.
                let boxed = MarkdownRenderer.taskTextStart(itemLine).map(title(from:))
                let boxless = boxed?.isEmpty == true
                var parts = boxed ?? []
                if parts.isEmpty {
                    parts = title(from: MarkdownRenderer.itemMarkers(itemLine).last?.textStart ?? itemLine.startIndex)
                }
                var preceding = itemAt.map { Array(textBuffer[..<$0]) } ?? textBuffer
                textBuffer.removeAll()
                flushTextBuffer(&preceding, to: &blocks, index: &blockIndex, pending: &pendingRows, folds: lineBreakFolds, definitions: inlineDefinitions)
                if nesting.text(line, sourceLine: sourceLine) == nil, let depth = nesting.itemDepth {
                    itemLevels[sourceLine] = depth
                    if let parent = nesting.itemParent { itemParents[sourceLine] = parent }
                }
                nesting.headingEndsParagraph()
                headingItems[blocks.count] = item.itemLine
                if boxless { boxlessHeadingItems.insert(blocks.count) }
                blocks.append(.heading(index: blockIndex, level: underline.level,
                                       title: ReferenceLinks.inlinedHeading(Self.setextTitle(parts,
                                                                                             definitions: inlineDefinitions),
                                                                            definitions: referenceDefinitions,
                                                                            footnoteIds: listedFootnoteIds),
                                       sourceLine: item.itemLine))
                blockIndex += 1
                i += 2
                continue
            }
            if let underline = nextUnderline,
               let paragraph = nesting.setextParagraph(endingWith: line, sourceLine: sourceLine,
                                                       opensHTMLText: Self.opensLinkAlone(line)),
               underline.underlines(ownerColumn: paragraph.ownerColumn),
               !(underline.level == 2 && underline.length < 3
                 && Self.definitionText(of: line, itemColumn: { nesting.contentColumn(owning: line) }) != nil
                 && trailingTermRun(in: textBuffer, references: referenceDefinitions,
                                    itemColumn: nesting.contentColumn(owning: line)) != nil),
               !titleDrawsNothing(from: paragraph.start) {
                let start = Self.setextParagraphStart(in: textBuffer, startingAt: paragraph.start,
                                                      endingWith: sourceLine)
                let title = Self.setextTitle(Self.unfoldedLines(textBuffer[start...], then: line, folds: lineBreakFolds,
                                                                definitions: inlineDefinitions),
                                             definitions: inlineDefinitions)
                let headingLine = start < textBuffer.count ? textBuffer[start].originalIndex : sourceLine
                var preceding = Array(textBuffer[..<start])
                textBuffer.removeAll()
                flushTextBuffer(&preceding, to: &blocks, index: &blockIndex, pending: &pendingRows, folds: lineBreakFolds, definitions: inlineDefinitions)
                // The heading is the paragraph's, in the item the paragraph is
                // in — a lazy last line (`- a⏎⏎  t⏎lazy⏎  ===`) ends no item —
                // and the underline ends it: as the definitions pre-pass reads
                // the two lines (constraint 21), and as the item's heading row
                // above is read.
                turnOwner = (nesting.text(line, sourceLine: sourceLine), blocks.count)
                nesting.headingEndsParagraph()
                blocks.append(.heading(index: blockIndex, level: underline.level,
                                       title: ReferenceLinks.inlinedHeading(title, definitions: referenceDefinitions,
                                                                            footnoteIds: listedFootnoteIds),
                                       sourceLine: headingLine))
                blockIndex += 1
                i += 2
                continue
            }

            // Table detection (`tableEnd`, the pre-pass's reading too).
            if let tableEnd = Self.tableEnd(lines, at: i) {
                var header = line
                if let held = Self.markerTable(line), nesting.opensItem(line, sourceLine: sourceLine) {
                    // An item whose first content is the header row (`1. | a |
                    // b |`; else the marker is lost, and `2. b`
                    // under it is no item of it): read as the item line it is
                    // — its row the marker alone (`markerOnly`), as for a
                    // fence on it — then the table at its content column, as
                    // `1.⏎   | a | b |` is drawn (GitHub: the item holds it).
                    if nesting.itemLeavesParagraph(line) {
                        flushTextBuffer(&textBuffer, to: &blocks, index: &blockIndex, pending: &pendingRows, folds: lineBreakFolds, definitions: inlineDefinitions)
                    }
                    _ = nesting.text(line, sourceLine: sourceLine)
                    if let depth = nesting.itemDepth { itemLevels[sourceLine] = depth }
                    if let parent = nesting.itemParent { itemParents[sourceLine] = parent }
                    textBuffer.append((line: line, originalIndex: sourceLine))
                    flushTextBuffer(&textBuffer, to: &blocks, index: &blockIndex, pending: &pendingRows, folds: lineBreakFolds, definitions: inlineDefinitions,
                                    markerOnly: sourceLine)
                    header = held.header
                } else {
                    // A header row left of the open paragraph's item text is a
                    // lazy line, which opens no table in CommonMark (`- a\⏎| p |
                    // q |⏎|---|---|` is the item's text there): our cut, so the
                    // backslash before it is a break (`breakBeforeCut`).
                    if Self.indentColumns(line) < nesting.openParagraphColumn {
                        Self.breakBeforeCut(&textBuffer)
                    }
                    flushTextBuffer(&textBuffer, to: &blocks, index: &blockIndex, pending: &pendingRows, folds: lineBreakFolds, definitions: inlineDefinitions)
                }
                turnOwner = (nesting.block(startingAt: header), blocks.count)

                // The cells: header, separator, the body rows after them
                // (`tableCells`, a quote's body reads its tables with it too).
                let cells = Self.tableCells(header: header, separator: lines[i + 1], rows: lines[(i + 2)..<tableEnd])
                var headers = cells.headers
                var rows = cells.rows
                let alignments = cells.alignments
                i = tableEnd
                // Cells are rendered later without the definitions (`ReferenceLinks`).
                if !referenceDefinitions.isEmpty || !footnoteDefinitions.isEmpty {
                    headers = headers.map {
                        ReferenceLinks.inlined($0, definitions: referenceDefinitions, footnoteIds: listedFootnoteIds)
                    }
                    rows = rows.map {
                        $0.map { ReferenceLinks.inlined($0, definitions: referenceDefinitions, footnoteIds: listedFootnoteIds) }
                    }
                }

                // Header row line — `i` has already walked past the body rows.
                blocks.append(.table(index: blockIndex, headers: headers, rows: rows, alignments: alignments,
                                     style: .grid, sourceLine: sourceLine))
                blockIndex += 1
                continue
            }

            // Blockquote detection - group consecutive > lines by nesting level
            if trimmed.hasPrefix(">") {
                flushTextBuffer(&textBuffer, to: &blocks, index: &blockIndex, pending: &pendingRows, folds: lineBreakFolds, definitions: inlineDefinitions)
                turnOwner = (nesting.block(startingAt: line), blocks.count)
                // A later nesting group of this run continues the quote row
                // before it (`MarkdownBlock.joinsPrevious`): `> a` then `>> b`
                // is one quote on the page, drawn as two rows.
                var previousGroupWasQuote = false
                // The run held a comment block (`QuoteTip.take`): if it then
                // draws nothing, it still stands in the ordered-list walk, as
                // GitHub's (empty) blockquote ends a list.
                var runHadComment = false
                // A group of the run had a body that draws nothing
                // (`bodyDrawsNothing`): it stands in the same way.
                var runDrewNothing = false
                func bodyDrawsNothing(_ body: String) -> Bool {
                    Self.quoteBodyDrawsNothing(body, renderer: activeRenderer)
                }
                let runStart = blocks.count
                // The text after a comment's `-->` on a line without `>`
                // (`QuoteTip.endsQuote`): drawn after the run, which ends there.
                var textOutside: (comment: HTMLBlockSyntax.CommentBlockReader.Line, line: Int)?
                let runFirst = i

                while i < lines.count {
                    // The predicate the branch was entered on (`markerLine`),
                    // so the first line is always taken. A definition the
                    // pre-pass took out ended the quote before this line
                    // (`quoteEndsBefore`): the run ends too, so the quote
                    // after it is one of its own — its own block start, no
                    // row of this one (`joinsPrevious`), drawn and copied as
                    // the same quotes a blank line parts.
                    let qLine = Self.quoteMarkerLine(lines[i])
                    guard qLine.hasPrefix(">"), i == runFirst || !quoteEndsBefore.contains(i) else { break }

                    // Count nesting level (number of leading > chars)
                    var level = 0
                    var scanner = qLine[...]
                    while scanner.hasPrefix(">") {
                        level += 1
                        scanner = scanner.dropFirst()
                        if scanner.hasPrefix(" ") {
                            scanner = scanner.dropFirst()
                        }
                    }

                    // Accumulate consecutive lines at the same nesting level.
                    // A single `>` run can yield SEVERAL blocks (one per nesting
                    // level), so each group needs its OWN first line — the outer
                    // `sourceLine` only describes the first group.
                    // A definition marker (`definitionLines`) opens the
                    // quote's paragraph for a lazy line and draws nothing:
                    // the group starts at its first line of text.
                    var groupSourceLine: Int?
                    let groupLevel = level
                    #if DEBUG
                    tracedQuoteGroup += 1
                    /// The line `i` is read into this group (`NestingTrace`).
                    func traceGroupLine() { nestingTrace?.loopQuoteGroups[lineMap[i]] = tracedQuoteGroup }
                    #else
                    func traceGroupLine() {}
                    #endif
                    var groupLines: [String] = []
                    // The source line of each of `groupLines` (the line being
                    // read when it was taken): `MarkdownBlock.bodySourceLines`.
                    var groupSources: [Int] = []
                    func appendGroupLine(_ line: String) {
                        groupLines.append(line)
                        groupSources.append(lineMap[i])
                    }
                    // A lazy line (`lazyQuoteLine`). A Setext underline's
                    // shape (`===`, `--`, `=`) goes onto the paragraph line
                    // above it, after a space, as the body's join draws a
                    // soft break — in a code span or a formula too — so the
                    // body never reads it as an underline and its text stays
                    // as written (else the escape showed as `\===` in a
                    // code span). After a hard break, which joining would
                    // drop, or an alert's marker, which must stand alone,
                    // it is escaped as before. Only its leading white space
                    // goes, as in the body's join: a hard break it ends with
                    // stays one (else `> a⏎===  ⏎> b` drew "a === b").
                    // After a lone tag that made the paragraph HTML or a line
                    // the page takes it stands on a line of its own, as
                    // written (`takesLazyUnderline`): the words would change
                    // what that line is, and the body reads no underline
                    // there. `underHTMLText`: the group's tip before it.
                    //
                    // After a hard break whose line end turns out to be
                    // inside a code span it is the span's text, joined after
                    // all once the group is read (`lazyUnderlinesInCode`).
                    //
                    // Under a line holding two pipes the join waits until
                    // the group is read (v1.18, list item 17): a body draws
                    // its tables (`quotedBodyLinesIndexed`), and `> | h |⏎
                    // ===⏎> | - |` joined made "| h | ===" the header row of
                    // a table over "| - |". It is escaped on a line of its
                    // own until then, and stays so only where the joined
                    // line would be a header over the line below, or the
                    // line above is a table's (`foldingLazyUnderlines`: it
                    // ends the rows, as on the page): the same text ("| h |
                    // === | - |"), no header and no heading. Anywhere else it
                    // joins as above — so no escape shows in a code span
                    // (`> x | `a⏎===⏎> b``) and a line that is no header
                    // (indented code, an HTML block's text) reads as before.
                    var lazyUnderlinesAfterBreaks: [Int] = []
                    var lazyUnderlinesUnderPipes: [Int] = []
                    func appendLazyGroupLine(_ line: String, underHTMLText: Bool) {
                        if SetextUnderline(line) != nil,
                           MarkdownRenderer.indentedRuleAsText(line, containerColumn: 0) == nil,
                           let last = groupLines.indices.last, Self.isQuoteTextLine(groupLines[last]),
                           AlertKind(markerLine: Self.markerLine(groupLines[last])) == nil {
                            guard MarkdownRenderer.endsWithHardBreak(groupLines[last]) else {
                                let underline = String(line.drop(while: { $0 == " " || $0 == "\t" }))
                                if Self.takesLazyUnderline(groupLines[last], underHTMLText: underHTMLText) {
                                    if Self.holdsTwoPipes(groupLines[last]) {
                                        lazyUnderlinesUnderPipes.append(groupLines.count)
                                        appendGroupLine(Self.lazyQuoteLine(line))
                                    } else {
                                        groupLines[last] += " " + underline
                                    }
                                } else {
                                    appendGroupLine(underline)
                                }
                                return
                            }
                            lazyUnderlinesAfterBreaks.append(groupLines.count)
                        }
                        appendGroupLine(Self.lazyQuoteLine(line))
                    }
                    var tip = QuoteTip()
                    // A line of the group itself. A line of a comment block
                    // (`QuoteTip.take`) draws only the text beside its
                    // comments, a paragraph of its own (as outside a quote,
                    // `asParagraphLine`); a blank line stands for the rest,
                    // so the comment still ends the paragraph before it
                    // (GitHub: `> a⏎> <!-- x⏎>⏎> y -->⏎> b` is two paragraphs).
                    // Before the alert marker such a blank counts for nothing
                    // (GitHub: `> <!-- x -->⏎> [!NOTE]⏎> body` is a note).
                    func takeGroupLine(_ content: String) {
                        traceGroupLine()
                        groupSourceLine = groupSourceLine ?? lineMap[i]
                        guard let comment = tip.take(content) else {
                            appendGroupLine(content)
                            return
                        }
                        runHadComment = true
                        appendGroupLine("")
                        // A container tag shows as text, as on any quote line.
                        if let shown = comment.shown ?? comment.containerTail {
                            appendGroupLine(Self.quotedParagraphLine(String(shown)))
                            appendGroupLine("")
                        }
                    }
                    if definitionLines.contains(i) {
                        tip.takeDefinition()
                    } else {
                        takeGroupLine(Self.quoteLineText(scanner, of: lines[i]))
                    }
                    i += 1

                    while i < lines.count {
                        // A definition the pre-pass took out ended the quote
                        // before this line (`quoteEndsBefore`).
                        if quoteEndsBefore.contains(i) { break }
                        // The group's comment runs on past the group's end
                        // when this line or a later one holds its `-->` (the
                        // rule for items, `CommentBlockReader.endsBefore`):
                        // any line is its text, read after the group's own
                        // markers (`DefinitionPlacement` reads it so too).
                        if tip.inComment, commentCloserFollows(lineMap[i]) {
                            let marked = Self.quoteMarkerLine(lines[i])
                            let content = String(DefinitionPlacement.quoteContent(of: marked, level: groupLevel))
                            var after = tip
                            let comment = after.take(content)
                            if let comment, after.endsQuote(onUnmarked: marked, closing: comment) {
                                // The comment ends the group's paragraph, as in
                                // `takeGroupLine`; its text goes after the run.
                                tip = after
                                runHadComment = true
                                groupSourceLine = groupSourceLine ?? lineMap[i]
                                appendGroupLine("")
                                textOutside = (comment, i)
                                i += 1
                                break
                            }
                            takeGroupLine(content)
                            i += 1
                            continue
                        }
                        let nextLine = Self.quoteMarkerLine(lines[i])
                        guard nextLine.hasPrefix(">") else {
                            // No marker: a lazy continuation of the paragraph
                            // the group ends in (CommonMark), or the quote's end.
                            guard tip.endsInParagraph,
                                  continuesQuoteLazily(lines[i], htmlImageLine: htmlImageLine(lines, at: i) != nil,
                                                       references: referenceDefinitions)
                            else {
                                // Our cut, CommonMark's lazy line: the
                                // backslash ending the quote is a break.
                                if tip.endsInParagraph, let last = groupLines.indices.last,
                                   cutsParagraph(lines, at: i, references: referenceDefinitions) {
                                    Self.breakBeforeCut(&groupLines[last])
                                }
                                break
                            }
                            appendLazyGroupLine(lines[i], underHTMLText: tip.endsInHTMLText)
                            traceGroupLine()
                            groupSourceLine = groupSourceLine ?? lineMap[i]
                            tip.takeLazy()
                            i += 1
                            continue
                        }

                        var nextLevel = 0
                        var nextScanner = nextLine[...]
                        while nextScanner.hasPrefix(">") {
                            nextLevel += 1
                            nextScanner = nextScanner.dropFirst()
                            if nextScanner.hasPrefix(" ") {
                                nextScanner = nextScanner.dropFirst()
                            }
                        }

                        if nextLevel > groupLevel, tip.inComment || tip.inFence {
                            // A deeper `>` inside the group's comment is its
                            // text (`QuoteTip.inComment`), inside its fence its
                            // code (1.17: a fence holding `> x` is one box with
                            // "> x" in it, as on GitHub; a quoted `>>>` prompt
                            // too). The pre-pass reads it so too
                            // (`DefinitionPlacement.quoteContent`, `step`).
                            takeGroupLine(tip.inFence ? Self.quotedCodeText(lines[i], level: groupLevel)
                                          : String(DefinitionPlacement.quoteContent(of: nextLine, level: groupLevel)))
                            i += 1
                            continue
                        }
                        if nextLevel != groupLevel {
                            // Fewer markers than the group: what follows them may
                            // continue the group's paragraph lazily (`> > a` then
                            // `> b` is one paragraph of the inner quote).
                            let content = String(nextScanner)
                            guard nextLevel < groupLevel, tip.endsInParagraph,
                                  continuesQuoteLazily(content,
                                                       htmlImageLine: HTMLImageSyntax.scan(content[...]) != nil,
                                                       references: referenceDefinitions)
                            else {
                                // As at the markerless end above (`> > a\⏎> ![x](y.png)`).
                                if nextLevel < groupLevel, tip.endsInParagraph, let last = groupLines.indices.last,
                                   Self.cutsParagraph(content, references: referenceDefinitions) {
                                    Self.breakBeforeCut(&groupLines[last])
                                }
                                break
                            }
                            if definitionLines.contains(i) {
                                tip.takeDefinition()
                            } else {
                                // Read trimmed above, kept with its hard break.
                                // Paragraph text: no item's tabs expanded.
                                let text = Self.quoteParagraphText(lines[i], level: nextLevel, expanded: nextScanner)
                                appendLazyGroupLine(Self.quoteLineText(text, of: lines[i]),
                                                    underHTMLText: tip.endsInHTMLText)
                                traceGroupLine()
                                groupSourceLine = groupSourceLine ?? lineMap[i]
                                tip.takeLazy()
                            }
                            i += 1
                            continue
                        }
                        if definitionLines.contains(i) {
                            tip.takeDefinition()
                        } else if tip.readsAsCodeLine(nextScanner) {
                            // A line of the quote's fence, or of its indented
                            // code, is code, as written (`quotedCodeText`).
                            takeGroupLine(Self.quotedCodeText(lines[i], level: groupLevel))
                        } else {
                            // Paragraph text keeps the tabs after a marker's
                            // shape; the line right after an alert's marker
                            // starts its body, no paragraph open.
                            var text = nextScanner
                            if lines[i].utf8.contains(UInt8(ascii: "\t")), !tip.readsAsItem(String(nextScanner)),
                               Self.alertMarker(in: groupLines, level: groupLevel)?.at != groupLines.count - 1 {
                                text = Self.quoteParagraphText(lines[i], level: groupLevel, expanded: nextScanner)
                            }
                            takeGroupLine(Self.quoteLineText(text, of: lines[i]))
                        }
                        i += 1
                    }

                    if !lazyUnderlinesAfterBreaks.isEmpty || !lazyUnderlinesUnderPipes.isEmpty {
                        let inCode = lazyUnderlinesAfterBreaks.isEmpty ? []
                            : Self.lazyUnderlinesInCode(groupLines, at: lazyUnderlinesAfterBreaks,
                                                        definitions: inlineDefinitions)
                        Self.foldingLazyUnderlines(&groupLines, &groupSources,
                                                   at: Self.merged(inCode, lazyUnderlinesUnderPipes))
                    }
                    // One paragraph break per run of blank lines (`collapsingBlankRuns`).
                    if let kept = Self.blankRunsCollapsed(groupLines) {
                        groupLines = kept.map { groupLines[$0] }
                        groupSources = kept.map { groupSources[$0] }
                    }
                    // Quote and alert bodies are rendered later without the
                    // definitions, so references are resolved here, once per
                    // body (`ReferenceLinks`, soft-break groups as one line).
                    if groupLines.contains(where: Self.isQuoteTextLine), let groupSourceLine {
                        // GFM alert: level-1 quote whose first line is exactly
                        // `[!NOTE]` / `[!TIP]` / `[!IMPORTANT]` / `[!WARNING]` /
                        // `[!CAUTION]` (marker alone on the line, per GitHub spec)
                        // — and that has a body (GitHub): text after the marker,
                        // or a nested quote right after it, even an empty one.
                        // The marker alone (blank lines, definitions taken out)
                        // is a plain quote "[!NOTE]". Blank quote lines before
                        // the marker do not count (GitHub: `>⏎> [!NOTE]⏎> body`,
                        // any number of them, `> ` with white space too, and
                        // what a leading comment leaves) and are not drawn:
                        // the body starts after the marker, no empty row.
                        let alertMarker = Self.alertMarker(in: groupLines, level: groupLevel)
                        let alertKind = alertMarker?.kind
                        // Each body is built once, and only the one drawn: an
                        // alert's from the lines after its marker, a quote's
                        // from all of them (`quoteBody` reads every line).
                        let rawBody = alertMarker.map {
                            Self.alertBodyKept(groupLines, marker: $0.at, definitions: inlineDefinitions)
                        }
                        /// The source line of each line of `raw`'s body,
                        /// from the group's lines it is made of
                        /// (`QuoteBodyKept`), carried through the
                        /// references' inlining (`MarkdownBlock
                        /// .bodySourceLines`). Kept for every body: asking
                        /// whether it may hold a heading first (a scan of
                        /// its bytes) cost a 30 000-line quote 1 %, the
                        /// numbers cost an array of them.
                        func inlinedBody(_ raw: QuoteBodyKept) -> (body: String, sources: [Int]?) {
                            var sources = raw.sources(groupSources)
                            let body = ReferenceLinks.inlined(raw.body, definitions: referenceDefinitions,
                                                              footnoteIds: listedFootnoteIds, quoteBody: true,
                                                              walkDefinitions: inlineDefinitions,
                                                              lineSources: &sources)
                            return (body, sources)
                        }
                        // Not after text that ended the run (`textOutside`):
                        // a quote after it is a quote of its own.
                        let nestedQuoteFollows = textOutside == nil && i < lines.count
                            && Self.markerLine(lines[i]).hasPrefix(">")
                        // A body that draws nothing (#68 F1: `> <b></b>`) is
                        // no body, as one that is only a comment: an alert's
                        // marker is then a plain quote "[!NOTE]", a quote no
                        // block at all (`bodyDrawsNothing`).
                        if let kind = alertKind, let rawBody,
                           nestedQuoteFollows || !(rawBody.body.isEmpty || bodyDrawsNothing(rawBody.body)) {
                            let body = inlinedBody(rawBody)
                            blocks.append(.alert(index: blockIndex, kind: kind, content: body.body,
                                                 sourceLine: groupSourceLine, bodySourceLines: body.sources))
                            previousGroupWasQuote = false
                            blockIndex += 1
                        } else {
                            let body = inlinedBody(Self.quoteBodyKept(groupLines[...], definitions: inlineDefinitions))
                            if bodyDrawsNothing(body.body) {
                                runDrewNothing = true
                                // Its anchors stand before the block after
                                // it, as a page line's that draws nothing
                                // (`<div id="x">` alone, `anchorPositions`).
                                let names = activeRenderer.anchorsOfQuotedBodyDrawingNothing(body.body)
                                if !names.isEmpty { noteAnchorLine(groupSourceLine, names) }
                            } else {
                                blocks.append(.blockquote(index: blockIndex, content: body.body, level: groupLevel,
                                                          sourceLine: groupSourceLine,
                                                          joinsPrevious: previousGroupWasQuote,
                                                          bodySourceLines: body.sources))
                                previousGroupWasQuote = true
                                blockIndex += 1
                            }
                        }
                    }
                    if textOutside != nil { break }
                }
                if runHadComment || runDrewNothing, blocks.count == runStart {
                    hiddenStarts.append((position: blocks.count, owner: turnOwner?.owner))
                }
                if let outside = textOutside {
                    let (comment, line) = (outside.comment, outside.line)
                    if let shown = comment.shown {
                        // As `showText` draws the text beside a comment.
                        summarizeIfAwaiting()
                        let source = lineMap[line]
                        if let owner = turnOwner?.owner { paragraphOwners[source] = owner }
                        textBuffer.append((line: MarkdownRenderer.asParagraphLine(String(shown)), originalIndex: source))
                        flushTextBuffer(&textBuffer, to: &blocks, index: &blockIndex, pending: &pendingRows, folds: lineBreakFolds, definitions: inlineDefinitions)
                    } else if let tail = comment.containerTail {
                        // As after a comment block: a container line, read in
                        // this turn (`commentBlock`'s `containerTail`).
                        lines[line] = String(lines[line].prefix(while: { $0 == " " || $0 == "\t" })) + tail
                        if let html = HTMLBlockSyntax.containerLine(in: lines, at: line) {
                            i = takeContainerLine(html, at: line)
                        }
                    }
                }
                continue
            }

            // Definition list (PHP Markdown Extra / Pandoc). Detected FROM the
            // `: definition` line, looking BACK at the buffered term lines:
            // probing forward from every paragraph line would re-walk the whole
            // paragraph run once per line (quadratic on prose-heavy documents),
            // and by the time we reach the definition the term is buffered
            // anyway. Placed last, so every other block start above wins — and
            // a term is only ever a line that is not itself a block start
            // (`isTermCandidate`). Inside a list item the `: ` counts from
            // the item's content column (`ListNesting`), at any depth and
            // under any marker width, and so do the list's later lines.
            if let firstDefinition = Self.definitionText(of: line, itemColumn: { nesting.contentColumn(owning: line) }),
               let run = trailingTermRun(in: textBuffer, references: referenceDefinitions,
                                         itemColumn: nesting.contentColumn(owning: line)) {
                // Whatever sat above the terms is a paragraph of its own — the
                // term line is NOT part of it (PHP Markdown Extra reads
                // "para line\n: def" as term + definition).
                var preceding = Array(textBuffer[..<run.bufferStart])
                // The term would be more of that paragraph in CommonMark.
                Self.breakBeforeCut(&preceding)
                flushTextBuffer(&preceding, to: &blocks, index: &blockIndex, pending: &pendingRows, folds: lineBreakFolds, definitions: inlineDefinitions)
                turnOwner = (nesting.block(startingAt: line), blocks.count)
                let termSourceLine = textBuffer[run.bufferStart].originalIndex
                textBuffer.removeAll()

                let list = scanDefinitionList(lines, terms: run.terms,
                                              firstDefinition: firstDefinition, from: i + 1,
                                              references: referenceDefinitions, definitions: inlineDefinitions,
                                              itemColumn: turnOwner?.owner == nil ? 0
                                                : nesting.items.last?.contentColumn ?? 0)
                // A text row to the block list; under an item it is moved to
                // the item's text like the other blocks it owns.
                definitionLists.insert(blocks.count)
                blocks.append(.text(index: blockIndex,
                                    activeRenderer.renderDefinitionList(groups: list.groups),
                                    sourceLine: termSourceLine))
                blockIndex += 1
                i = list.end
                continue
            }

            if nesting.itemLeavesParagraph(line) {
                // An item outside the open paragraph's item (`- a⏎⏎  b⏎1.`,
                // `1. a⏎⏎   b⏎2. x`): the next item, so the text run ends here
                // and the joining reads it afresh (`joinSoftBreaksIndexed`
                // cannot tell).
                flushTextBuffer(&textBuffer, to: &blocks, index: &blockIndex, pending: &pendingRows, folds: lineBreakFolds, definitions: inlineDefinitions)
            }
            if Self.isBlank(line) {
                // The blank line the pre-pass put where a footnote definition
                // stood (`closeFootnote`): that definition started a block
                // there, as a line taken out does (`firstRemoved`).
                if footnoteBlanks.contains(sourceLine) { nesting.block(startingAt: allLines[sourceLine]) }
                nesting.blank()
            } else if let owner = nesting.text(line, sourceLine: sourceLine, opensHTMLText: Self.opensLinkAlone(line)) {
                paragraphOwners[sourceLine] = owner
            } else if let depth = nesting.itemDepth {
                // An item line: its level is how deep it is drawn nested
                // (two columns right of a marker: inside that item); a nested
                // one's marker never left of its parent's text.
                itemLevels[sourceLine] = depth
                if let parent = nesting.itemParent { itemParents[sourceLine] = parent }
                if let heading = Self.itemHeading(line) {
                    // An item whose first content is a heading (`1. # Title`,
                    // 1.17): its row is that heading, with the item's
                    // marker, laid out with its list (`renderPendingRows`).
                    flushTextBuffer(&textBuffer, to: &blocks, index: &blockIndex, pending: &pendingRows, folds: lineBreakFolds, definitions: inlineDefinitions)
                    headingItems[blocks.count] = sourceLine
                    blocks.append(.heading(index: blockIndex, level: heading.level,
                                           title: ReferenceLinks.inlinedHeading(
                                            heading.title, definitions: referenceDefinitions,
                                            footnoteIds: listedFootnoteIds),
                                           sourceLine: sourceLine))
                    blockIndex += 1
                    i += 1
                    continue
                }
                if let fenced = Self.markerFence(line),
                   let opening = Self.fenceOpening(Self.markerLine(fenced.fence)) {
                    // An item whose first content is a fence (`1. ```bash`):
                    // its row is the marker alone, then the
                    // fence is read where the line stood, at the item's
                    // content column — the code block the item holds, as
                    // `1.⏎   ```bash` is drawn. The run is joined and cut
                    // with the WHOLE line — an item with text, which may
                    // interrupt the paragraph above, where an empty marker
                    // could not — and only then drawn as its marker
                    // (`markerOnly`).
                    textBuffer.append((line: line, originalIndex: sourceLine))
                    flushTextBuffer(&textBuffer, to: &blocks, index: &blockIndex, pending: &pendingRows, folds: lineBreakFolds, definitions: inlineDefinitions,
                                    markerOnly: sourceLine)
                    turnOwner = (nesting.block(startingAt: fenced.fence), blocks.count)
                    i = takeFencedBlock(opening, fenceLine: fenced.fence, at: i,
                                        endsBelow: Self.indentColumns(fenced.fence))
                    continue
                }
            } else if let owner = nesting.items.last?.owner, MarkdownRenderer.isThematicBreak(line) {
                // A rule drawn by the text row: not an item paragraph (it
                // draws itself), but inside the item its indent reaches.
                // The open-item test comes FIRST: outside a list (every
                // plain paragraph line) the rule test cannot matter.
                ruleOwners[sourceLine] = owner
            }
            textBuffer.append((line: line, originalIndex: sourceLine))
            if titleDrewNothing == sourceLine {
                // A paragraph that draws nothing over a Setext underline
                // (`setextTitleDrawsNothing`): its row is left out as every
                // such row is, and the underline starts afresh.
                flushTextBuffer(&textBuffer, to: &blocks, index: &blockIndex, pending: &pendingRows,
                                folds: lineBreakFolds, definitions: inlineDefinitions)
                nesting.headingEndsParagraph()
            }
            if nesting.endedHTMLBlockOnItsLine {
                // An HTML block that ends on its line (`<pre>x</pre>`): a text
                // row of its own (the paragraph above ended before it,
                // `htmlBlockEndedParagraph`), and the next line starts
                // afresh — never more of its text, never a heading with it.
                flushTextBuffer(&textBuffer, to: &blocks, index: &blockIndex, pending: &pendingRows,
                                folds: lineBreakFolds, definitions: inlineDefinitions)
            }
            i += 1
        }
        // The lines the pre-pass took out after the last line read (a
        // footnote at the end): heard, as every other one, so the two
        // nestings have read the same lines when the parse ends.
        for removed in (lineMap.last.map { $0 + 1 } ?? firstContentLine)..<max(allLines.count, firstContentLine) {
            hearRemovedLine(removed)
        }

        flushTextBuffer(&textBuffer, to: &blocks, index: &blockIndex, pending: &pendingRows, folds: lineBreakFolds, definitions: inlineDefinitions)
        while !openContainers.isEmpty { closeContainer() }
        // A summary row is owned by the item its container's opening tag is
        // in: an ordered list goes on past a `<details>` inside a step.
        if !containerOwners.isEmpty {
            for (position, block) in blocks.enumerated() {
                if let container = block.opensContainer, let owner = containerOwners[container.id] {
                    everyBlockOwner[position] = owner
                }
            }
        }
        if !itemDefinitionLines.isEmpty {
            pendingRows = pendingRows.map { Self.drawingItemDefinitions($0, items: itemDefinitionLines) }
        }
        let drawingNothing = renderPendingRows(
            pendingRows, in: &blocks, allLines: allLines, using: activeRenderer, alignments: alignmentRuns,
            findsSides: findsSides,
            owners: ListOwners(paragraphs: paragraphOwners, rules: ruleOwners, itemParents: itemParents,
                               itemLevels: itemLevels,
                               everyBlock: everyBlockOwner, definitionLists: definitionLists,
                               hidden: hiddenStarts, headingItems: headingItems,
                               boxlessHeadingItems: boxlessHeadingItems))
        // After the text rows are rendered (they replace their placeholders).
        if !containerBodies.isEmpty { Self.assignContainers(containerBodies, to: &blocks) }
        for (id, line) in closingLines {
            guard let position = summaryPositions[id], position < blocks.count,
                  let opened = blocks[position].opensContainer, opened.id == id else { continue }
            blocks[position] = blocks[position].opening(opened.closed(at: line))
        }
        if !alignmentRuns.isEmpty { Self.stamping(alignmentRuns, into: &blocks) }
        if findsSides { Self.stampingRightToLeftHeadings(into: &blocks, runs: alignmentRuns, using: activeRenderer) }
        // Captions under their pictures (O28): after the stamping, so each
        // keeps its cell's alignment; their paragraphs go with the rows that
        // draw nothing.
        let captionParagraphs = captionFolds.isEmpty
            ? [] : Self.foldingCaptions(captionFolds, into: &blocks, drawingNothing: drawingNothing.positions)
        // Last of all position-keyed work: rows that draw nothing go.
        if !anchorLines.isEmpty { Self.anchorPositions(anchorLines, in: blocks, into: &anchorsBefore) }
        var anchorsDrawingNothing = drawingNothing.anchors
        if !captionParagraphs.isEmpty {
            Self.anchorsMovedToRows(captionParagraphs, blocks: blocks, before: &anchorsBefore,
                                    drawingNothing: &anchorsDrawingNothing)
        }
        Self.removingRowsThatDrawNothing(captionParagraphs.isEmpty
                                            ? drawingNothing.positions
                                            : drawingNothing.positions + captionParagraphs.map(\.paragraph),
                                         anchors: anchorsDrawingNothing,
                                         before: anchorsBefore, from: &blocks)

        // Append footnotes block at end of document if any definitions exist
        if !footnoteDefinitions.isEmpty {
            var footnoteText = AttributedString("")

            // Horizontal rule separator
            var rule = AttributedString("────────────────────────────────\n")
            rule.setDualFont(size: renderer.scaled(12), fonts: theme.fonts)
            rule.setDualForeground(theme.secondaryTextColor)
            // One clipped line, never wrapped into a second dash line.
            rule[AttributeScopes.AppKitAttributes.ParagraphStyleAttribute.self] = MarkdownRenderer.ruleParagraphStyle
            // Every line of the list at the notes' line (Settings ▸ Spacing;
            // nothing when compact) — a display formula's line excepted.
            renderer.leadFootnoteLine(&rule, isRule: true)
            footnoteText.append(rule)

            // The notes a back link can return to (v1.17): a reference
            // some block draws, or a listed note (a note citing another).
            // Numbers count only drawn references (`FootnoteNumbering`), so
            // every listed note has one; a note that had none would get no
            // ↩, which would go nowhere (`FootnoteLinks.returnableNotes`).
            let citing = footnoteDefinitions.flatMap { def in
                FootnoteDefinitionBody.displayLines(of: def.content, definitions: inlineDefinitions)
                    .filter { $0.contains("[^") }
                    .map { activeRenderer.renderInline($0) }
            }
            let returnable = FootnoteLinks.returnableNotes(in: blocks, notes: citing, renderer: renderer)

            // Each note's "N. ", and the hang: the widest of them drawn
            // (`FootnoteHang`), numbers right-aligned in it.
            let prefixes = footnoteDefinitions.indices.map { index -> AttributedString in
                let number = index + 1
                var prefix = AttributedString("\(number). ")
                prefix.setDualFont(size: renderer.scaled(12), bold: true, fonts: theme.fonts)
                prefix.setDualForeground(theme.secondaryTextColor)
                // Where note N starts in the list's string (`FootnoteLinks.noteStart`).
                prefix[FootnoteNoteAttribute.self] = number
                return prefix
            }
            let prefixWidths = prefixes.map(FootnoteHang.width(of:))
            // The room every display formula of the list leaves for a note's
            // ↩, whether it follows that formula or not (`FormulaRoomAttribute`).
            let formulaRoom = FootnoteHang.width(of: FootnoteLinks.backLink(to: 1, fontSize: renderer.scaled(12),
                                                                            theme: theme))
            let hang = prefixWidths.max() ?? 0

            for (index, def) in footnoteDefinitions.enumerated() {
                let number = index + 1

                // A multi-line definition: one entry per paragraph (a hard
                // break the line break inside it), and a paragraph of `$$…$$`
                // formulas as display formulas, each its own line
                // (`FootnoteDefinitionBody.shownLines`; v1.17). A note
                // that starts with one keeps its number on a line of its own:
                // a display line is the formula alone. A paragraph of only
                // `<br>` lines is a line of space, as in a quote.
                var content = AttributedString()
                // Whether the note's last drawn line is a display formula:
                // its back link then stands on the formula's line.
                var endsWithFormula = false
                for (lineIndex, line) in FootnoteDefinitionBody.shownLines(of: def.content,
                                                                            definitions: inlineDefinitions).enumerated() {
                    switch line {
                    case .text(let text), .rule(source: let text), .heading(_, _, source: let text):
                        // (`shownLines` gives a note's rule line as text; it
                        // reads no heading.)
                        if lineIndex > 0 { content.append(AttributedString("\n")) }
                        var shown = activeRenderer.renderInline(text)
                        renderer.leadFootnoteLine(&shown)
                        content.append(shown)
                        endsWithFormula = false
                    case .displayMath(let latex):
                        content.append(AttributedString("\n"))
                        var formula = activeRenderer.displayMathLine(latex)
                        formula[FormulaRoomAttribute.self] = formulaRoom
                        content.append(formula)
                        endsWithFormula = true
                    case .code(let lines, let language):
                        // Not produced for a note (`shownLines` reads its
                        // text without the quote's code blocks); drawn as
                        // a quote draws one if it ever is.
                        if lineIndex > 0 { content.append(AttributedString("\n")) }
                        content.append(activeRenderer.quotedCode(lines, language: language))
                        endsWithFormula = false
                    case .table(let table):
                        // Not produced for a note either (a quote's body
                        // reads its tables, v1.18; a note's text none):
                        // its cells as one line of text if it ever is.
                        if lineIndex > 0 { content.append(AttributedString("\n")) }
                        content.append(activeRenderer.renderInline(
                            ([table.headers] + table.rows).map { $0.joined(separator: " | ") }.joined(separator: " ")))
                        endsWithFormula = false
                    case .emptyLines(let count):
                        if lineIndex > 0 { content.append(AttributedString("\n")) }
                        var space = activeRenderer.emptyLines(count)
                        renderer.leadFootnoteLine(&space)
                        content.append(space)
                        endsWithFormula = false
                    case .blank:
                        break
                    }
                }
                // Each run keeps its look (emphasis, bold, code) at 12 pt.
                content = renderer.footnoteLook(content)
                content.setDualForeground(theme.secondaryTextColor)

                var note = prefixes[index]
                renderer.leadFootnoteLine(&note)
                note.append(content)
                // The way back to the reference (v1.17), the end of the
                // note's last line; never printed, never copied.
                if returnable.contains(number) {
                    var back = FootnoteLinks.backLink(to: number, fontSize: renderer.scaled(12), theme: theme)
                    if !endsWithFormula { renderer.leadFootnoteLine(&back) }
                    note.append(back)
                }
                note.append(AttributedString("\n"))
                FootnoteHang.apply(to: &note, prefixLength: prefixes[index].characters.count,
                                   prefixWidth: prefixWidths[index], hang: hang)
                footnoteText.append(note)
            }

            // Synthetic block: it renders at the very end regardless of where the
            // `[^id]:` definitions sat in the file, so anchoring it to the last
            // source line keeps `sourceLine` non-decreasing across the block list
            // (definitions in the middle of a document would otherwise make the
            // final block point backwards).
            blocks.append(.footnoteList(index: blockIndex, footnoteText, sourceLine: max(allLines.count - 1, 0)))
            blockIndex += 1
        }

        if !citingPictureLines.isSubset(of: picturedLines) {
            return parse(markdown, notCounting: picturedLines.union(citingPictureLines))
        }
        return blocks
    }

    // MARK: - HTML containers

    /// A container the block loop has opened and not closed yet. Its
    /// `HTMLContainer` is made with its summary row (`appendSummary`), when
    /// the caption that keys it is known.
    struct OpenContainer {
        /// `HTMLContainer.id`: the count of containers opened before it.
        let id: Int
        let kind: HTMLContainerKind
        /// `HTMLContainer.parent`: the innermost container open at its tag.
        let parent: Int?
        /// The line of its opening tag.
        let sourceLine: Int
        /// Where its body starts in the block list: after its summary row.
        /// Nil until that row is appended.
        var bodyStart: Int?
    }

    /// A container's summary when the source gives none.
    static func defaultSummary(of kind: HTMLContainerKind) -> String {
        switch kind {
        case .details: return "Details"
        }
    }

    /// Tags every block of each body with its INNERMOST container
    /// (`MarkdownBlock.container`; the ones around it are its `parent`
    /// chain).
    ///
    /// Bodies nest — a container closes before the one around it — so one
    /// sweep in document order, with a stack of the bodies around the
    /// current block, finds every block's innermost: each body is pushed and
    /// popped once. O(blocks + containers) whatever the depth; tagging each
    /// block with its whole chain was quadratic in it.
    static func assignContainers(_ bodies: [(id: Int, range: Range<Int>)], to blocks: inout [MarkdownBlock]) {
        // By first block; of two bodies starting at the same block, the
        // outer one (it ends later) first, so the inner one ends up on top.
        let ordered = bodies.sorted {
            $0.range.lowerBound != $1.range.lowerBound ? $0.range.lowerBound < $1.range.lowerBound
                : $0.range.upperBound > $1.range.upperBound
        }
        var around: [(id: Int, end: Int)] = []
        var next = 0
        for position in blocks.indices {
            while let innermost = around.last, innermost.end <= position { around.removeLast() }
            while next < ordered.count, ordered[next].range.lowerBound <= position {
                let body = ordered[next]
                next += 1
                // An empty body (`<details></details>`) holds no block.
                if body.range.upperBound > position { around.append((id: body.id, end: body.range.upperBound)) }
            }
            if let innermost = around.last { blocks[position] = blocks[position].inContainer(innermost.id) }
        }
    }

    // MARK: - Heading Helpers

    /// An ATX heading line (`# h` … `###### h`): its level and its title
    /// (closing sequence dropped) — the ONE reader every "is this a heading"
    /// question asks: the block loop, the definitions pre-pass, the list
    /// nesting (`ListNesting.read`), paragraph ends, term lines and lazy
    /// lines. CommonMark: the `#`s may stand up to three columns past
    /// `contentColumn` — the content column of the list item that owns the
    /// line (`ListNesting.contentColumn(owning:)`), 0 outside every list —
    /// so `  ## h` is a heading and so is `- a⏎⏎  ## h` (both were text
    /// until 1.17); four columns past it the line is code or more of a
    /// paragraph. One to six `#`s, then a space, a tab or the end of the
    /// line: `##` alone is an empty heading (GitHub `<h2></h2>`),
    /// `#hashtag` and seven `#`s are text. A byte scan, no regular
    /// expression: most lines start with no `#`, and every line is asked
    /// this several times (block loop, pre-pass, nesting, lazy lines).
    static func atxHeading(_ line: String, contentColumn: Int = 0) -> (level: Int, title: String)? {
        let bytes = line.utf8
        var start = bytes.startIndex
        var columns = 0
        while start < bytes.endIndex {
            let byte = bytes[start]
            if byte == UInt8(ascii: " ") {
                columns += 1
            } else if byte == UInt8(ascii: "\t") {
                columns += 4 - columns % 4
            } else {
                break
            }
            bytes.formIndex(after: &start)
        }
        guard start < bytes.endIndex, bytes[start] == UInt8(ascii: "#"),
              columns >= contentColumn, columns - contentColumn <= 3 else { return nil }
        var hashEnd = start
        var level = 0
        while hashEnd < bytes.endIndex, bytes[hashEnd] == UInt8(ascii: "#") {
            level += 1
            bytes.formIndex(after: &hashEnd)
        }
        guard level <= 6 else { return nil }
        guard hashEnd < bytes.endIndex else { return (level, "") }
        guard bytes[hashEnd] == UInt8(ascii: " ") || bytes[hashEnd] == UInt8(ascii: "\t") else { return nil }
        return (level, withoutClosingSequence(line[hashEnd...].trimmingCharacters(in: .whitespaces)))
    }

    /// An item line whose FIRST content is an ATX heading (`- ## h`,
    /// `1. # Title`, `- - ## h`; 1.17): its innermost item's heading —
    /// nil for an empty item, a task (`- [ ] ## h` is text, as on GitHub)
    /// and text that is no heading (`- #h`). The heading stands at the
    /// item's content column or up to three columns past it (`-   ## h`;
    /// five spaces after the marker make indented code on GitHub). Read alike
    /// by the block loop, the list nesting and the definitions pre-pass: no
    /// paragraph is open after such a line.
    static func itemHeading(_ line: String) -> (level: Int, title: String)? {
        guard line.utf8.contains(UInt8(ascii: "#")), let innermost = MarkdownRenderer.itemMarkers(line).last,
              !innermost.isEmpty, MarkdownRenderer.taskTextStart(line) == nil else { return nil }
        return atxHeading(String(line[innermost.textStart...]))
    }

    /// A page's HTML heading (#68 T4): `<h1>` … `<h6>` opening a line, read
    /// as an ordinary heading block. What a browser shows as a heading is
    /// one in Contents, folds, section copy, anchors, the PDF outline and
    /// places alike — all read the parser's `.heading` blocks.
    struct HTMLHeading: Equatable {
        let level: Int
        /// Its own `align` (`HTMLBlockSyntax.headingOpener`); nil: the
        /// alignment around it.
        let alignment: MarkdownBlock.Alignment?
        /// The pictures its content starts with (`leadingPictures`: a
        /// README's logo over the name), drawn above it.
        let pictures: [HTMLImageSyntax.Tag]
        /// Its inline source after them, each line trimmed, joined by
        /// `\n` (shown as spaces, as a Setext title's breaks are); empty
        /// when the pictures are all it holds.
        let title: String
        /// The line after its closing tag.
        let end: Int
        /// Its own `id` (`<h2 id="x">`, v1.18): a target of `#x` links at
        /// the first block it makes (`MarkdownBlock.anchorsAbove`).
        var id: String? = nil
    }

    /// How many lines below its opener a heading's closer may stand: the
    /// README form takes three (`<h1 align="center">⏎  <img …><br>⏎  Name⏎
    /// </h1>`); a longer reach only makes an unclosed `<h2>` cost more.
    static let htmlHeadingReach = 8

    #if DEBUG
    /// Lines `htmlHeading` read past its byte test — a led line and each
    /// line it looked at below it — per thread.
    static let htmlHeadingScansForTesting = ThreadCounter()
    #endif

    /// Whether `line` starts with `<h` and a digit 1-6, any case, after at
    /// most three spaces: the byte test every line the heading branches
    /// reach pays, nothing more (`htmlHeading` reads the rest).
    static func leadsWithHeadingTag(_ line: String) -> Bool {
        var bytes = line.utf8.makeIterator()
        var byte = bytes.next()
        var spaces = 0
        while byte == UInt8(ascii: " "), spaces < 3 {
            spaces += 1
            byte = bytes.next()
        }
        guard byte == UInt8(ascii: "<"), let h = bytes.next(), h | 0x20 == UInt8(ascii: "h"),
              let digit = bytes.next() else { return false }
        return (UInt8(ascii: "1")...UInt8(ascii: "6")).contains(digit)
    }

    /// The HTML heading the source line `index` of `lines` opens
    /// (`leadsWithHeadingTag` first), nil for none — the ONE reader of the
    /// block loop and the definitions pre-pass, both on the source lines,
    /// each asking only of a line no item owns outside every raw-text
    /// block, at the same point of its order (after code, math, comments
    /// and container lines, beside the ATX heading).
    ///
    /// Its closer `</hN>` must END a line — on the opener's or at most
    /// `htmlHeadingReach` lines below — and be its only one: a line holding
    /// more than the heading (`<h2>A</h2> tail`, `<h2>A</h2><h3>B</h3>`)
    /// stays the text row it was, as section copy, folds and places cut at
    /// source lines (constraint 15); so does one holding another heading's
    /// tag before its closer (`<h5>A⏎<h6>B</h6>⏎</h5>`: a browser ends the
    /// first heading at the second). The lines between are taken whole, as
    /// the HTML block they are (CommonMark): none may be blank, and none a
    /// line the pre-pass decides before it reads a line (a fence, `$$`, a
    /// quote, a comment, a definition, a container or layout line such as
    /// `</div>`, which also ends the heading in a browser) — there it stays
    /// as before, so both passes always read the same lines. Nil too when
    /// nothing is left to draw (`<h2></h2>`, which drew nothing).
    static func htmlHeading(_ lines: [String], at index: Int) -> HTMLHeading? {
        let line = lines[index]
        guard leadsWithHeadingTag(line) else { return nil }
        #if DEBUG
        htmlHeadingScansForTesting.add()
        #endif
        let text = line.drop(while: { $0 == " " })
        guard let opener = HTMLBlockSyntax.headingOpener(text) else { return nil }
        // The loop below returns a heading only at a line that ENDS with
        // this level's closer: with none within reach, none, whatever the
        // lines hold - an unclosed opener costs suffix tests, not scans.
        guard closerEndsALine(lines, from: index, level: opener.level) else { return nil }
        let name = "h\(opener.level)"
        var pieces: [Substring] = []
        var piece = text[opener.end...]
        var at = index
        while true {
            if piece.contains("<!--") { return nil }
            if MarkdownBlockParser.holdsClosingTag(name, in: piece) {
                guard let inner = contentBeforeCloser(piece, level: opener.level),
                      !holdsHeadingTag(inner) else { return nil }
                pieces.append(inner)
                break
            }
            if holdsHeadingTag(piece) { return nil }
            pieces.append(piece)
            at += 1
            guard at < lines.count, at - index <= htmlHeadingReach else { return nil }
            let next = lines[at]
            #if DEBUG
            htmlHeadingScansForTesting.add()
            #endif
            let marker = next.drop(while: { $0 == " " || $0 == "\t" })
            guard !MarkdownRenderer.isBlankLine(next), !marker.hasPrefix("```"), !marker.hasPrefix("~~~"),
                  !marker.hasPrefix("$$"), !marker.hasPrefix(">"),
                  !(marker.hasPrefix("[") && marker.contains("]:")),
                  !HTMLBlockSyntax.leadsWithContainerOrLayoutName(marker) else { return nil }
            piece = marker
        }
        let content = pieces.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            .joined(separator: "\n")
        let (pictures, rest) = leadingPictures(content[...])
        let title = withoutEdgeLineBreaks(rest)
        guard !pictures.isEmpty || !title.isEmpty else { return nil }
        return HTMLHeading(level: opener.level, alignment: opener.alignment, pictures: pictures,
                           title: title, end: at + 1, id: opener.id)
    }

    /// `heading` as it draws: without its title when that draws nothing
    /// (`<h2><b></b></h2>`, an empty row in the body and in Contents, as
    /// an empty paragraph was before review F1), nil when no picture is
    /// left either — then the line is read as before (and dropped as
    /// every row that draws nothing is). Judged as a Setext title is, with
    /// the same memo, by both passes alike.
    static func drawnHTMLHeading(_ heading: HTMLHeading, renderer: MarkdownRenderer,
                                 verdicts: inout SetextTitleVerdicts) -> HTMLHeading? {
        guard !heading.title.isEmpty else { return heading }
        let lines = heading.title.components(separatedBy: "\n")
        guard setextTitleDrawsNothing(lines[...], renderer: renderer, verdicts: &verdicts) else { return heading }
        guard !heading.pictures.isEmpty else { return nil }
        return HTMLHeading(level: heading.level, alignment: heading.alignment, pictures: heading.pictures,
                           title: "", end: heading.end, id: heading.id)
    }

    /// Whether a line from `index` to `htmlHeadingReach` lines below it
    /// ends with `</hN>` for `level` (trailing spaces and tabs aside, the
    /// `h` either case) - `contentBeforeCloser`'s test of a line's end.
    private static func closerEndsALine(_ lines: [String], from index: Int, level: Int) -> Bool {
        let last = min(lines.count - 1, index + htmlHeadingReach)
        guard index <= last else { return false }
        let digit = UInt8(ascii: "0") + UInt8(level)
        for at in index...last {
            var matched = 0
            for byte in lines[at].utf8.reversed() {
                if matched == 0, byte == UInt8(ascii: " ") || byte == UInt8(ascii: "\t") { continue }
                let wanted: UInt8
                switch matched {
                case 0: wanted = UInt8(ascii: ">")
                case 1: wanted = digit
                case 2: wanted = UInt8(ascii: "h")
                case 3: wanted = UInt8(ascii: "/")
                default: wanted = UInt8(ascii: "<")
                }
                guard (matched == 2 ? byte | 0x20 : byte) == wanted else { break }
                matched += 1
                if matched == 5 { return true }
            }
        }
        return false
    }

    /// `piece` up to the closer `</hN>` (any case) that ends it, white
    /// space after it allowed; nil when the closer does not end it or
    /// another stands before it (`holdsClosingTag`).
    private static func contentBeforeCloser(_ piece: Substring, level: Int) -> Substring? {
        var kept = piece
        while let last = kept.last, last == " " || last == "\t" { kept = kept.dropLast() }
        let bytes = Array(kept.utf8.suffix(5))
        guard bytes.count == 5, bytes[0] == UInt8(ascii: "<"), bytes[1] == UInt8(ascii: "/"),
              bytes[2] | 0x20 == UInt8(ascii: "h"), bytes[3] == UInt8(ascii: "0") + UInt8(level),
              bytes[4] == UInt8(ascii: ">") else { return nil }
        let inner = kept.dropLast(5)
        return holdsClosingTag("h\(level)", in: inner) ? nil : inner
    }

    /// Whether `text` holds a heading tag, opening or closing (`<h3`,
    /// `</H2`, the name ended by `>`, `/`, white space or the line's end):
    /// a heading's content holding one is no heading here (`htmlHeading`).
    private static func holdsHeadingTag(_ text: Substring) -> Bool {
        let bytes = Array(text.utf8)
        var at = 0
        while let open = bytes[at...].firstIndex(of: UInt8(ascii: "<")) {
            var name = open + 1
            if name < bytes.count, bytes[name] == UInt8(ascii: "/") { name += 1 }
            if name + 1 < bytes.count, bytes[name] | 0x20 == UInt8(ascii: "h"),
               (UInt8(ascii: "1")...UInt8(ascii: "6")).contains(bytes[name + 1]) {
                let after = name + 2
                if after == bytes.count { return true }
                let next = bytes[after]
                if next == UInt8(ascii: ">") || next == UInt8(ascii: "/") || next == UInt8(ascii: " ")
                    || next == UInt8(ascii: "\t") { return true }
            }
            at = open + 1
        }
        return false
    }

    /// `title` without the `<br>` tags (and white space) at its two ends:
    /// one there draws only an empty line in the heading's row — the README
    /// header's `<br>`s around its logo and name (`<h1>⏎<br>⏎<img …>⏎<br>⏎
    /// Name⏎<br>⏎</h1>`), whose picture is drawn above the heading.
    private static func withoutEdgeLineBreaks(_ title: String) -> String {
        func isBreak(_ tag: Substring) -> Bool {
            let lowered = tag.lowercased()
            guard lowered.hasPrefix("<br"), lowered.hasSuffix(">") else { return false }
            return lowered.dropFirst(3).dropLast().allSatisfy { $0 == " " || $0 == "/" }
        }
        var text = Substring(title)
        while true {
            let before = text.utf8.count
            text = text.drop(while: \.isWhitespace)
            while let last = text.last, last.isWhitespace { text = text.dropLast() }
            if text.first == "<", let close = text.firstIndex(of: ">"), isBreak(text[...close]) {
                text = text[text.index(after: close)...]
            }
            if text.last == ">", let open = text.lastIndex(of: "<"), isBreak(text[open...]) {
                text = text[..<open]
            }
            if text.utf8.count == before { return String(text) }
        }
    }

    /// A layout line's text (`takeContainerLine`) without the layout
    /// openers it starts with (`<p align="center">`, `<div …>`,
    /// `<center>`) that nothing closes — not on the line, nor on a line
    /// below that goes on with its paragraph (`closedBelow`). The block
    /// loop read them as the layout they are (their alignment applies);
    /// left in the text they were half of no pair (K12) and drawn raw:
    /// `<p align="center">intro` read "<p align="center">intro" (#68 T9).
    /// An opener closed below (`<p align="center">intro⏎more</p>`) stays:
    /// the inline pass draws the pair as nothing, as before. `removed` is
    /// told each opener taken out, in order (a quote's paragraph carries
    /// their ids as the page's layout events do).
    static func withoutLoneLayoutOpeners(_ text: String, closedBelow: (String) -> Bool,
                                         removed: (HTMLTag) -> Void = { _ in }) -> String {
        guard text.utf8.first == UInt8(ascii: "<") else { return text }
        func isLayout(_ name: String) -> Bool { name == "p" || name == "div" || name == "center" }
        let placed = HTMLBlockSyntax.placedTags(in: text[...])
        guard !placed.opensComment else { return text }
        var leading: [(tag: HTMLTag, range: Range<Substring.Index>)] = []
        var cursor = text.startIndex
        var rest = placed.tags[...]
        while let first = rest.first, !first.tag.isClosing, isLayout(first.tag.name),
              text[cursor..<first.range.lowerBound].allSatisfy(\.isWhitespace) {
            leading.append((first.tag, first.range))
            cursor = first.range.upperBound
            rest = rest.dropFirst()
        }
        guard !leading.isEmpty else { return text }
        // A closer closes the innermost open tag of its name: one opened
        // later on the line first.
        var unclosed = Array(leading.indices)
        var later: [String: Int] = [:]
        for (tag, _) in rest where isLayout(tag.name) {
            if !tag.isClosing {
                later[tag.name, default: 0] += 1
            } else if let count = later[tag.name], count > 0 {
                later[tag.name] = count - 1
            } else if let index = unclosed.lastIndex(where: { leading[$0].tag.name == tag.name }) {
                unclosed.remove(at: index)
            }
        }
        let lone = unclosed.filter { !closedBelow(leading[$0].tag.name) }
        guard !lone.isEmpty else { return text }
        for index in lone { removed(leading[index].tag) }
        var shown = text
        for index in lone.reversed() { shown.removeSubrange(leading[index].range) }
        return shown.trimmingCharacters(in: .whitespaces)
    }

    /// Whether a line of `lines` from `start` on, while it goes on with
    /// the paragraph above (no blank line, no line led by a container or
    /// layout tag, no line of pictures: each ends it), closes a `name` tag
    /// (`withoutLoneLayoutOpeners`): `<p align="center">intro⏎more</p>`.
    /// Asked for a layout line's lone opener only; it stops at the next
    /// such line, so the lines are read once together. The page's lines,
    /// or a quote's body (`MarkdownRenderer.withoutLoneOpeners`): one rule.
    static func layoutCloserBelow(_ name: String, from start: Int, in lines: [String]) -> Bool {
        var next = start
        while next < lines.count {
            let line = lines[next]
            if MarkdownRenderer.isBlankLine(line) { return false }
            let trimmed = line.drop { $0 == " " || $0 == "\t" }
            if trimmed.first == "<",
               HTMLBlockSyntax.leadsWithContainerOrLayoutName(trimmed) || HTMLImageSyntax.scan(trimmed) != nil {
                return false
            }
            if holdsClosingTag(name, in: line) { return true }
            next += 1
        }
        return false
    }

    /// Whether `line` holds `</name` ending the name (`>` or white space
    /// after it), any case: `</p>` is no `</pre>`.
    static func holdsClosingTag(_ name: String, in line: String) -> Bool {
        let opener = "</" + name
        var rest = line.lowercased()[...]
        while let found = rest.range(of: opener) {
            let next = rest[found.upperBound...].first
            if next == ">" || next == " " || next == "\t" { return true }
            rest = rest[found.upperBound...]
        }
        return false
    }

    /// The pictures of a run (`HTMLImageSyntax.TextPiece.pictures`) as
    /// the row `.imageRow` draws: a gap or a line break where the source
    /// has one, as `imageParagraph` reads a line of pictures.
    static func rowImages(_ tags: [HTMLImageSyntax.Tag]) -> [RowImage] {
        tags.enumerated().map { offset, tag in
            let separator: RowImage.Separator
            if offset == 0 {
                separator = .none
            } else {
                separator = tag.breakBefore ? .lineBreak : (tag.spaceBefore ? .space : .none)
            }
            return RowImage(url: tag.url, alt: tag.alt, link: tag.link.flatMap { MarkdownRenderer.linkURL(for: $0) },
                            separator: separator, width: tag.width)
        }
    }

    /// The pictures `content` starts with and the text after them: the
    /// longest leading part, ending at a `>`, that `HTMLImageSyntax.scan`
    /// reads as picture tags (`<img>`, `<br>`, wrappers, an `<a href>`
    /// around a picture keeps its link) with at least one picture. A
    /// picture after text stays in the text, drawn as the inline pass
    /// draws it in an ATX title. At most `pictureTagLimit` tags are tried.
    private static func leadingPictures(_ content: Substring) -> (pictures: [HTMLImageSyntax.Tag], title: String) {
        let pictureTagLimit = 32
        var best: (tags: [HTMLImageSyntax.Tag], end: Substring.Index)?
        var index = content.startIndex
        var tried = 0
        while index < content.endIndex, tried < pictureTagLimit {
            let character = content[index]
            if character == " " || character == "\t" || character == "\n" {
                index = content.index(after: index)
                continue
            }
            guard character == "<", let close = content[index...].firstIndex(of: ">") else { break }
            index = content.index(after: close)
            tried += 1
            if case .tags(let tags)? = HTMLImageSyntax.scan(content[..<index]), !tags.images.isEmpty {
                best = (tags.images, index)
            }
        }
        guard let best else { return ([], String(content)) }
        return (best.tags, content[best.end...].trimmingCharacters(in: .whitespacesAndNewlines))
    }

    /// Whether an item line's text (its innermost marker taken off) may
    /// begin the PARAGRAPH a Setext underline at the item's text makes the
    /// item's heading row (`1. a⏎   ---`): no block starts on it
    /// (`startsNoBlock`: a fence, `$$`, a heading, a rule, a list item, an
    /// HTML block such as a comment, a footnote definition), it is no quote,
    /// no indented code (five or more columns after the marker), no link
    /// definition and no line of pictures only — the lines the top
    /// level reads in their own branches before an underline is asked.
    /// `- <!-- c -->⏎  ---` is a comment and a rule, `- > q⏎  ===` a quote
    /// whose lazy text the underline is; `- [r]: https://e.com⏎  ===` is
    /// a definition and then text (GitHub; defined in both passes
    /// by `markerLinkDefinition`, the underline the item's text;
    /// `- [^1]: n⏎  ===` is all the item's text). An EMPTY item says yes:
    /// its first text is the next line, which reaches the underline only as
    /// paragraph text. Asked alike
    /// by the block loop and the definitions pre-pass
    /// (`DefinitionPlacement.kept`), so a definition after such an underline
    /// is read the same in both; pictures are judged without the reference
    /// definitions, which the pre-pass does not know yet.
    static func itemTextIsParagraph(_ line: String) -> Bool {
        guard let innermost = MarkdownRenderer.itemMarkers(line).last else { return false }
        if innermost.isEmpty { return true }
        // Five or more columns after the marker: indented code, no paragraph
        // (`1.     code⏎   ---` is code and a rule).
        guard innermost.textStart == innermost.contentStart else { return false }
        let text = String(line[innermost.textStart...])
        guard startsNoBlock(text), !markerLine(text).hasPrefix(">") else { return false }
        // The pre-pass asks this on every item line: the expression only
        // where the text starts with `[`. A blank label defines nothing: the
        // text is a paragraph (`1. [ ]: u`).
        if text.utf8.first(where: { $0 != UInt8(ascii: " ") && $0 != UInt8(ascii: "\t") }) == UInt8(ascii: "["),
           linkDefinition(in: text) != nil {
            return false
        }
        return InlineSyntaxScanner.standaloneImages(in: text[...], references: [:]) == nil
    }

    /// Whether an item line's text is a block that ends on its own line in
    /// CommonMark — a quote, a rule, indented code (five or more columns
    /// after the marker), a link or footnote definition, a comment, an HTML
    /// block of kinds 1 or 3-5 closed on the line (`1. <pre>x</pre>`,
    /// `<?php x ?>`, `<!DOCTYPE html>`, `<![CDATA[x]]>`; `oneLineHTMLBlock`)
    /// — so no paragraph is open under it: an item numbered other than 1
    /// there starts a nested list (`1. > q⏎   2. b`, GitHub and
    /// markdown-it-py), though QuickMD draws that block as the
    /// item's text. A link definition whose destination is on the paragraph's
    /// next line (`1. [x]:⏎   http://u⏎   2. b`) ends there: `next` is that
    /// line, once read (nil before). Any other text goes on into the next
    /// line: paragraph text, pictures and `$$` (inline content of the item's
    /// text), an HTML block of kinds 1, 3-5 left open, 6 and 7
    /// (`1. <img src="x.png">⏎   2. b` is one line of the item,
    /// markdown-it-py), so `2. b` there is more of it (CommonMark: only a
    /// bullet or `1.` interrupts a paragraph). The one test of that rule's
    /// exception, asked by the list nesting of both passes
    /// (`ListNesting.paragraphTakesItems`), a quote's reading
    /// (`QuoteTip.readsAsItem`) and the soft-break join — only for an item
    /// that may not interrupt a paragraph, under the item's text.
    static func itemTextEndsBlock(_ line: String, next: String? = nil) -> Bool {
        guard let innermost = MarkdownRenderer.itemMarkers(line).last, !innermost.isEmpty else { return false }
        // The text is drawn from one column after the marker only when it
        // stands five or more columns past it: indented code.
        guard innermost.textStart == innermost.contentStart else { return true }
        let text = String(line[innermost.textStart...])
        let marker = markerLine(text)
        if marker.hasPrefix(">") || MarkdownRenderer.isThematicBreak(text, containerColumn: 0) { return true }
        if marker.hasPrefix("<") {
            return HTMLBlockSyntax.commentStart(in: text) != nil || oneLineHTMLBlock(marker)
        }
        guard marker.hasPrefix("[") else { return false }
        // A label of white space only defines nothing (`1. [ ]:⏎   http://u⏎
        // 2. b` is one paragraph): as `linkDefinition(in:)` reads it.
        if footnoteDefinition(in: marker) != nil || linkDefinition(in: text) != nil { return true }
        guard let next, marker.hasSuffix("]:"),
              let label = bareLinkLabelRegex.firstMatch(in: marker, range: NSRange(marker.startIndex..., in: marker))
                .flatMap({ Range($0.range(at: 1), in: marker) }),
              !ReferenceLabel.normalized(marker[label]).isEmpty
        else { return false }
        return continuesDefinition(next) && destinationAndTitle(markerLine(next)) != nil
    }

    /// Whether an item line's text (from `textStart`) is a link label alone,
    /// `[…]:` — a definition whose destination may stand on the paragraph's
    /// next line (`itemTextEndsBlock(_:next:)`). Byte checks at both ends:
    /// the list nesting asks it of every item line it opens.
    static func itemTextIsLabelAlone(_ line: String, textStart: String.Index) -> Bool {
        let text = line.utf8[textStart...]
        guard text.first == UInt8(ascii: "[") else { return false }
        var end = text.reversed().drop(while: { $0 == UInt8(ascii: " ") || $0 == UInt8(ascii: "\t") }).makeIterator()
        return end.next() == UInt8(ascii: ":") && end.next() == UInt8(ascii: "]")
    }

    /// CommonMark's HTML blocks of kinds 3-5, by the start of `marker` (a
    /// line's text from its first `<`).
    enum DeclarationBlock {
        /// `<?` (kind 3).
        case processingInstruction
        /// `<!` and an UPPER-case ASCII letter (kind 4): cmark-gfm, which
        /// GitHub runs, and markdown-it-py; CommonMark 0.31 takes any
        /// letter.
        case declaration
        /// `<![CDATA[` (kind 5).
        case characterData
    }

    /// The HTML block of kinds 3-5 `marker` starts, or nil: THE reading of
    /// `<!` and `<?` for an item's first content (`oneLineHTMLBlock`), a
    /// lazy line, a paragraph's end and a note's line (`startsHTMLBlock`)
    /// and the list nesting (`htmlBlockStart`). `<!x>`, `<!1>`, `<!>` start
    /// none: text, so `> a⏎<!x>` is one quote paragraph "a <!x>", as
    /// `a⏎<!x>` and `- a⏎<!x>` are (markdown-it-py). Comments (kind
    /// 2) are `HTMLBlockSyntax`'s.
    static func declarationBlock(_ marker: String) -> DeclarationBlock? {
        if marker.hasPrefix("<?") { return .processingInstruction }
        if marker.hasPrefix("<![CDATA[") { return .characterData }
        guard marker.hasPrefix("<!"), let letter = marker.dropFirst(2).first,
              letter.isASCII, letter.isUppercase else { return nil }
        return .declaration
    }

    /// Whether `marker` (a line's text from its first `<`) starts a
    /// CommonMark HTML block of kind 1 (`<pre`, `<script`, `<style`,
    /// `<textarea`) or 3-5 (`<?`, `<!` and an upper-case letter, `<![CDATA[`) that its
    /// own line also ends: the line holds its end (any of `</pre>`,
    /// `</script>`, `</style>`, `</textarea>`; `?>`; `>`; `]]>`). Comments
    /// (kind 2) are `HTMLBlockSyntax.commentStart`'s; kinds 3-5 are
    /// `declarationBlock`'s.
    static func oneLineHTMLBlock(_ marker: String) -> Bool {
        switch declarationBlock(marker) {
        case .processingInstruction?: return marker.contains("?>")
        case .characterData?: return marker.contains("]]>")
        case .declaration?: return marker.contains(">")
        case nil: break
        }
        // Kind 1: an opening raw tag's name, then a space, a tab, `>` or the
        // line's end (bytes: `leadingTagName`, `endsTagName`).
        guard let tag = leadingTagName(marker), !tag.closing, rawHTMLTags.contains(tag.name),
              endsTagName(tag.rest, selfClosing: false) else { return false }
        return rawHTMLTags.contains { marker.range(of: "</\($0)>", options: .caseInsensitive) != nil }
    }

    /// An item line whose FIRST content opens a fence (`1. ```bash`,
    /// `- ~~~`): the item holds that code block, as GitHub draws
    /// it. Read as the item with no text (`marker`: the line up to its text)
    /// followed by the fence at the item's content column (`fence`), the
    /// shape `1.⏎   ```bash` already has — the block loop draws the marker
    /// row and then reads `fence` where the line stood, the definitions
    /// pre-pass opens the same fence (`VerbatimRegions.open`), so nothing
    /// inside is read as a block in either. Nil for an empty item, for text
    /// that is no fence (three backticks closed on the line are a code span:
    /// `- ```x``` y`), and for five or more spaces after the marker (indented
    /// code). Asked only of a line the nesting has just read as an item.
    static func markerFence(_ line: String) -> (marker: String, fence: String)? {
        guard line.utf8.contains(UInt8(ascii: "`")) || line.utf8.contains(UInt8(ascii: "~")),
              let innermost = MarkdownRenderer.itemMarkers(line).last, !innermost.isEmpty else { return nil }
        let text = line[innermost.textStart...]
        guard let first = text.first, first == "`" || first == "~", fenceOpening(String(text)) != nil else {
            return nil
        }
        return (String(line[..<innermost.textStart]),
                String(repeating: " ", count: innermost.contentColumn) + text)
    }

    /// An item line whose FIRST content may be a link definition (`1. [x]:
    /// http://u`, or `1. [x]:` over its destination): the item with
    /// no text (`marker`) and the text the definition is read from
    /// (`text`). The definitions pre-pass defines it when its nesting reads
    /// the line as an item (`itemDefinitionLines`), and the item is drawn
    /// as `marker` and the text its paragraph goes on with
    /// (`drawingItemDefinitions`; GitHub, markdown-it: `<li></li>`, `[x]` a
    /// link). Nil for an empty
    /// item, for text that does not start with `[`, for a footnote's
    /// definition (`1. [^n]: note`, which is no link's: its text as before)
    /// and for five or more spaces after the marker (indented code). The
    /// marker read first: a line that is no item costs a look at its first
    /// bytes. Then the rare pair `]:` (a label's end, in every definition
    /// the pre-pass reads from an item) is looked for in the text: every
    /// item of a list of links (`- [a](u)`) was read by both definition
    /// patterns, +0.19 s to open test-large-doc.md (fix/parser-small).
    static func markerLinkDefinition(_ line: String) -> (marker: String, text: String)? {
        guard let innermost = MarkdownRenderer.itemMarkers(line).last, !innermost.isEmpty,
              innermost.textStart == innermost.contentStart else { return nil }
        let text = line.utf8[innermost.textStart...]
        guard text.first == UInt8(ascii: "["), text.dropFirst().first != UInt8(ascii: "^"),
              zip(text, text.dropFirst()).contains(where: { $0 == UInt8(ascii: "]") && $1 == UInt8(ascii: ":") })
        else { return nil }
        return (String(line[..<innermost.textStart]), String(line[innermost.textStart...]))
    }

    /// Whether `text` (`[x]: url…`, one line) is a whole link definition:
    /// after the label's colon the destination and at most a title, as on a
    /// destination line (`destinationAndTitle`). An item's text is taken as
    /// its definition only then (`1. [x]: u | a |` over a separator is the
    /// item's table, `[x]: u more` its text; CommonMark): the pre-pass's
    /// other readings keep their looser prefix match.
    static func isWholeLinkDefinition(_ text: String) -> Bool {
        guard let match = refLinkDefRegex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              let label = Range(match.range(at: 1), in: text) else { return false }
        let afterColon = text[label.upperBound...].dropFirst(2)
        return destinationAndTitle(markerLine(String(afterColon))) != nil
    }

    /// An item line whose FIRST content is a table's header row (`1. | a |
    /// b |` over `   |---|---|`): read, as `markerFence` reads a fence, as
    /// the item with no text (`marker`) followed by the header row at the
    /// item's content column (`header`) — the shape `1.⏎   | a | b |⏎
    /// |---|---|` has. Asked only where a table starts on the line
    /// (`tableEnd`), by the table branch and the definitions pre-pass, which
    /// read it so only when their nesting reads the line as an item
    /// (`ListNesting.opensItem`); else the whole line is the header, as
    /// before. Nil for an empty item and for five or more spaces after the
    /// marker (indented code).
    static func markerTable(_ line: String) -> (marker: String, header: String)? {
        guard let innermost = MarkdownRenderer.itemMarkers(line).last, !innermost.isEmpty,
              innermost.textStart == innermost.contentStart else { return nil }
        let text = line[innermost.textStart...]
        guard holdsTwoPipes(String(text)) else { return nil }
        return (String(line[..<innermost.textStart]),
                String(repeating: " ", count: innermost.contentColumn) + text)
    }

    /// An ATX heading's optional closing sequence (CommonMark): a run of `#`
    /// at the end of the (trimmed) title, after a space or tab, is not text —
    /// `## Install ##` is "Install", `## ##` is empty, while `# C#` and
    /// `## foo \##` keep theirs. GitHub's heading ids depend on it (#43).
    static func withoutClosingSequence(_ title: String) -> String {
        var start = title.endIndex
        while start > title.startIndex, title[title.index(before: start)] == "#" {
            start = title.index(before: start)
        }
        if start == title.endIndex { return title }
        if start == title.startIndex { return "" }
        let before = title[title.index(before: start)]
        guard before == " " || before == "\t" else { return title }
        return title[..<start].trimmingCharacters(in: .whitespaces)
    }

    // MARK: - Table Helpers

    /// Unescaped and escaped pipes alike (detection counts `\\|` too, as it
    /// always has), as unicode scalars — see `parseTableRow`.
    private static func pipeCount(_ line: String) -> Int {
        line.unicodeScalars.reduce(0) { $1 == "|" ? $0 + 1 : $0 }
    }

    /// Check if line matches table separator pattern (e.g., |---|---|)
    private static func isTableSeparator(_ line: String) -> Bool {
        Self.markerLine(line)
            .range(of: MarkdownTheme.tableSeparatorPattern, options: .regularExpression) != nil
    }

    /// Whether `lines[index]` is a table's header row: a line with two or
    /// more `|` that is no separator and no task item, over a separator
    /// row. The one test of where a table starts: `tableEnd` asks it, and
    /// so does a quote's body before it underlines a paragraph
    /// (`MarkdownRenderer.joinSoftBreaksIndexed`: no heading under a table).
    static func startsTable(_ lines: [String], at index: Int) -> Bool {
        let line = lines[index]
        guard index + 1 < lines.count, Self.holdsTwoPipes(line) else { return false }
        let marker = Self.markerLine(line)
        return !marker.isEmpty && !Self.isTableSeparator(marker) && Self.isTableSeparator(lines[index + 1])
            && MarkdownRenderer.taskTextStart(line) == nil
    }

    /// The table whose header row would be `lines[index]`: a line with two
    /// or more `|` that is no separator, over a separator row; its body rows
    /// run on while they hold a `|`, are no separator and start no block
    /// (`interruptsTable`). Returns the index after its last row, nil when
    /// no table starts there. The ONE reading of a table's lines: the block
    /// loop's table branch takes exactly these, and the definitions pre-pass
    /// reports them to its nesting as that branch reports them to its own
    /// (constraint 21) — a block starting on the header, the rest of the
    /// table's lines no paragraph text (read as text,
    /// they kept the item open for an unindented line below the table, and
    /// the item's fence after it ended where the block loop's never did).
    ///
    /// A task item's line is never a header row: `- [ ] | a | b |`
    /// over `  |---|---|` is the task's text, box and all — markdown-it and
    /// GitHub, whose header there has three cells to the separator's two.
    /// (With as many cells as the separator GitHub draws a table under the
    /// bullet whose first header cell is "[ ]"; QuickMD reads it as text.)
    ///
    /// A quote's or an alert's body reads its tables with it as well
    /// (`MarkdownRenderer.quotedBodyLinesIndexed`, v1.18), on its lines
    /// outside its fenced blocks and formula paragraphs.
    static func tableEnd(_ lines: [String], at index: Int) -> Int? {
        guard Self.startsTable(lines, at: index) else { return nil }
        var end = index + 2
        while end < lines.count && lines[end].unicodeScalars.contains("|") && !Self.isTableSeparator(lines[end])
                && !Self.interruptsTable(lines[end]) {
            end += 1
        }
        return end
    }

    /// `tableEnd` as a quote's or an alert's body reads its tables (v1.18):
    /// nil also where the page reads the header row otherwise — an ATX
    /// heading (the page takes the heading first), a list item whose
    /// first content is the header row (`markerTable`: the page's
    /// item-then-table reading, which the body's line kinds have no place
    /// for). Both readers of a body's tables ask: its tables
    /// (`MarkdownRenderer.bodyTables`) and its blocks (`readingQuoteBody`:
    /// no paragraph is open after the rows).
    static func bodyTableEnd(_ lines: [String], at index: Int) -> Int? {
        guard let end = tableEnd(lines, at: index) else { return nil }
        let line = lines[index]
        if line.utf8.first(where: { $0 != UInt8(ascii: " ") && $0 != UInt8(ascii: "\t") }) == UInt8(ascii: "#"),
           atxHeading(line) != nil {
            return nil
        }
        if MarkdownRenderer.isListItem(line), markerTable(line) != nil { return nil }
        return end
    }

    /// `pipeCount(line) >= 2`, stopping at the second: the pre-pass asks it
    /// of every line it keeps as text (`tableEnd`). A `|` is one byte in
    /// UTF-8 and never part of another character's bytes.
    private static func holdsTwoPipes(_ line: String) -> Bool {
        var seen = 0
        for byte in line.utf8 where byte == UInt8(ascii: "|") {
            seen += 1
            if seen == 2 { return true }
        }
        return false
    }

    /// Parse a table row into array of cell strings
    /// Handles leading/trailing pipes and filters out empty cells from malformed rows.
    /// An escaped pipe (`\|`) does not split the row: as in GFM it becomes a
    /// literal `|` in the cell, inside code spans too (`` `a\|b` `` shows `a|b`).
    /// Like GitHub (cmark-gfm `unescape_pipes`), a pipe right after a backslash
    /// never splits, even after `\\`: only that one backslash is dropped, so
    /// `\\|` leaves `\|` for the inline renderer (`|` in text, `\|` in code).
    /// Other escapes stay in the text for the inline renderer.
    ///
    /// The scan walks unicode SCALARS, as GFM works on code points: a `|`
    /// followed by a combining mark (U+0301…) is one Swift `Character`, and a
    /// Character scan neither split the cell there nor counted the pipe.
    static func parseTableRow(_ line: String) -> [String] {
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)

        var cells: [String] = []
        var cell = String.UnicodeScalarView()
        for scalar in trimmed.unicodeScalars {
            if scalar != "|" {
                cell.append(scalar)
            } else if cell.last == "\\" {
                cell.removeLast()
                cell.append(scalar)
            } else {
                cells.append(String(cell))
                cell = String.UnicodeScalarView()
            }
        }
        cells.append(String(cell))

        // A leading pipe opens the row rather than ending an empty first cell
        if trimmed.unicodeScalars.first == "|" {
            cells.removeFirst()
        }

        // Only filter trailing empty cells (preserve intentional empty cells in middle).
        // This also drops the empty remainder after a trailing pipe.
        var result = cells.map { $0.trimmingCharacters(in: .whitespaces) }
        while result.last?.isEmpty == true {
            result.removeLast()
        }

        return result
    }

    /// Parse column alignments from separator row
    /// - `:---` = left, `:---:` = center, `---:` = right
    static func parseTableAlignments(_ separatorLine: String) -> [TextAlignment] {
        let cells = parseTableRow(separatorLine)
        return cells.map { cell in
            let t = cell.trimmingCharacters(in: .whitespacesAndNewlines)
            // Check for colons BEFORE removing dashes
            let hasLeft = t.hasPrefix(":")
            let hasRight = t.hasSuffix(":")
            if hasLeft && hasRight { return .center }
            if hasRight { return .trailing }
            return .leading
        }
    }

    /// Normalize array to exact count - pad with default or trim excess
    private static func normalizeArray<T>(_ array: [T], to count: Int, default defaultValue: T) -> [T] {
        if array.count == count { return array }
        if array.count > count { return Array(array.prefix(count)) }
        return array + Array(repeating: defaultValue, count: count - array.count)
    }

    /// The cells of the table `tableEnd` found: its header row, its
    /// separator row and its body rows, each row normalized to the table's
    /// column count — THE one reading of a table's cells, the block loop's
    /// table branch and a quote's or an alert's body alike (v1.18). The
    /// separator row is authoritative for column count: a header row of
    /// entirely empty cells (`| | |`, a headerless table) parses to zero
    /// cells, which would otherwise collapse the whole table to nothing.
    static func tableCells<Rows: Sequence>(header: String, separator: String, rows: Rows)
        -> (headers: [String], rows: [[String]], alignments: [TextAlignment]) where Rows.Element == String {
        let alignments = parseTableAlignments(separator)
        let headers = parseTableRow(header)
        let columnCount = max(headers.count, alignments.count)
        return (normalizeArray(headers, to: columnCount, default: ""),
                rows.map { normalizeArray(parseTableRow($0), to: columnCount, default: "") },
                normalizeArray(alignments, to: columnCount, default: .leading))
    }

    // MARK: - Definition Lists (PHP Markdown Extra / Pandoc)
    //
    // ```
    // Apple
    // Orange
    // : The fruit          ← one definition shared by two terms
    // : A company          ← a second definition of the same terms
    //
    // Pear                 ← a new term group, still ONE block
    // : Another fruit
    //   that wraps         ← lazy continuation of the definition
    // ```
    //
    // The whole list becomes ONE `.text` block, rendered by
    // `MarkdownRenderer.renderDefinitionList` — so search, height measurement,
    // print and PDF need no new block kind. Inside a blockquote nothing changes:
    // the quote branch above consumes those lines and `renderQuotedBody`
    // renders them as ordinary text.

    /// The text of a `: definition` line, or nil when the line is not one: up to
    /// three columns of white space past `itemColumn`, a colon, then a space or
    /// tab, then the text.
    ///
    /// The space is what makes it a marker, so `:smile:` (shortcode) and
    /// `Note: text` (colon not first) are deliberately NOT definitions — and a
    /// line indented four or more columns past that is a definition's
    /// continuation, not a new definition.
    ///
    /// `itemColumn`: the content column of the list item the line is in
    /// (`ListNesting.contentColumn(owning:)`; 0 outside every list) — the
    /// columns count from there, as every block's inside an item do (1.17:
    /// from the margin, so under `10.`, `100.` or a nested bullet, whose
    /// text starts four or more columns in, no definition was ever read).
    /// Asked only for a line with the colon four or more columns in: up to
    /// three the line is a definition in any item.
    private static func definitionText(of line: String, itemColumn: () -> Int = { 0 }) -> String? {
        var scanner = line[...]
        var column = 0
        while let first = scanner.first, first == " " || first == "\t" {
            column += first == "\t" ? 4 - column % 4 : 1
            scanner = scanner.dropFirst()
        }
        guard scanner.first == ":" else { return nil }
        scanner = scanner.dropFirst()
        guard scanner.first == " " || scanner.first == "\t" else { return nil }
        guard column <= 3 || column - itemColumn() <= 3 else { return nil }
        // Padding after the marker (`:   text`) is dropped, but TRAILING
        // whitespace is kept: two trailing spaces are a hard break, and the
        // renderer's soft-break pass has to still see them.
        let text = String(scanner.drop(while: { $0 == " " || $0 == "\t" }))
        return MarkdownRenderer.isBlankLine(text) ? nil : text
    }

    /// The column a `: definition` line's text starts at (`definitionText`),
    /// nil for any other line: the container of what is written under it —
    /// a footnote definition among a definition list's lines starts within
    /// three columns of it (`footnoteDefinitionStart`).
    static func definitionTextColumn(of line: String, itemColumn: Int) -> Int? {
        guard definitionText(of: line, itemColumn: { itemColumn }) != nil else { return nil }
        var column = 0
        var passedColon = false
        for character in line {
            switch character {
            case " ": column += 1
            case "\t": column += 4 - column % 4
            case ":" where !passedColon: column += 1; passedColon = true
            default: return column
            }
        }
        return column
    }

    /// CommonMark's white space around block markers: spaces and tabs, not
    /// every Unicode space separator (`isBlank`).
    static let spacesAndTabs = MarkdownRenderer.markerWhitespace

    /// `line` without the spaces and tabs around it: what EVERY block marker
    /// (fence, `$$`, quote, setext underline, table separator, front-matter
    /// fence, link definition) is looked for in, at the branch that decides
    /// AND in the loop that then walks the block. CommonMark indents with
    /// spaces and tabs only — a no-break, em or ideographic space before a
    /// marker leaves the line paragraph text, as on GitHub. Two predicates
    /// for one decision once hung the parser (a quote marker after U+00A0).
    static func markerLine(_ line: String) -> String {
        line.trimmingCharacters(in: spacesAndTabs)
    }

    /// A quote line's `markerLine`, its markers read as CommonMark reads
    /// them (`expandingQuoteTabs`): what every reader of a quote line's `>`
    /// markers and the text after them reads — the quote branch and the
    /// definitions pre-pass alike. `codeLine`: the line is inside the
    /// quote's fence, so its text is code and keeps its own tabs.
    static func quoteMarkerLine(_ line: String, codeLine: Bool = false, listMarkers: Bool = true) -> String {
        markerLine(expandingQuoteTabs(line, codeLine: codeLine, listMarkers: listMarkers))
    }

    /// A group line's text after the group's `level` markers where the line
    /// is paragraph text, no list item (`QuoteTip.readsAsItem` false): its
    /// tabs after a list marker's shape as written — they place no item's
    /// text (`> foo⏎> 2.⇥bar` is "foo 2.⇥bar"); `expanded`, the text read
    /// with them expanded, for any other line.
    static func quoteParagraphText(_ line: String, level: Int, expanded: Substring) -> Substring {
        guard line.utf8.contains(UInt8(ascii: "\t")) else { return expanded }
        return DefinitionPlacement.quoteContent(of: quoteMarkerLine(line, listMarkers: false), level: level)
    }

    /// `line` with every tab among its quote markers — the spaces and tabs
    /// before, between and right after its `>`s — as the spaces it stands
    /// for (to the next multiple of 4 on the source line); `line` itself
    /// when it has no `>` there or no tab. CommonMark expands such a tab
    /// where it stands, so a `>` right before it takes its optional space
    /// from it: `>⇥***` is `>␣␣␣***`, the text two columns into the body (a
    /// rule line), where the raw tab, read later from the body's margin,
    /// made four (text). Spaces are counted as they are, so a line without
    /// a tab there reads exactly as before.
    ///
    /// Outside code, the white space a body line starts with is only its
    /// indent (a paragraph's is no text, an item's places it), so all of it
    /// is expanded and every indent test reads it where it stands. A CODE
    /// line (`codeLine`, inside the quote's fence) keeps its own tabs: only
    /// the tabs before the first `>` and a tab right after a `>`, which that
    /// marker takes its optional space from, stand for spaces (the columns
    /// such a tab has left after the space, CommonMark) — `>␣⇥cc main.c` is
    /// the code "⇥cc main.c" (a quoted Makefile), `>␣␣⇥z` is "␣⇥z".
    ///
    /// Outside code, the white space after a list marker the body line
    /// starts with (`-`, `+`, `*`, or digits and `.`/`)`; a nested one on the
    /// same line too) is expanded where it stands as well: it decides the
    /// item's text column, which the body reads from its own margin, so a
    /// raw tab there counted from the wrong column — `>␣-⇥a` is the item
    /// "a" at body column 2 (the tab spans one column on the source line),
    /// where the body counted four, and a fence two columns in was no
    /// longer the item's. `listMarkers` false: a line that is paragraph text
    /// where it stands (`quoteParagraphText`) keeps those tabs.
    static func expandingQuoteTabs(_ line: String, codeLine: Bool = false, listMarkers: Bool = true) -> String {
        let bytes = line.utf8
        var end = bytes.startIndex
        var hasMarker = false
        var hasTab = false
        scan: while end < bytes.endIndex {
            switch bytes[end] {
            case UInt8(ascii: ">"): hasMarker = true
            case UInt8(ascii: "\t"): hasTab = true
            case UInt8(ascii: " "): break
            default: break scan
            }
            end = bytes.index(after: end)
        }
        if hasMarker, !codeLine, listMarkers {
            // List markers and the white space after each.
            while let marker = Self.listMarkerEnd(bytes, from: end) {
                var next = marker
                while next < bytes.endIndex, bytes[next] == UInt8(ascii: " ") || bytes[next] == UInt8(ascii: "\t") {
                    if bytes[next] == UInt8(ascii: "\t") { hasTab = true }
                    next = bytes.index(after: next)
                }
                guard next > marker else { break }
                end = next
            }
        }
        guard hasMarker, hasTab else { return line }
        var expanded = ""
        var column = 0
        var previous: UInt8?
        var markers = false
        for byte in bytes[..<end] {
            defer { previous = byte }
            if byte == UInt8(ascii: ">") { markers = true }
            if byte == UInt8(ascii: "\t") {
                let width = 4 - column % 4
                if codeLine, markers, previous != UInt8(ascii: ">") {
                    expanded.unicodeScalars.append("\t")
                } else {
                    expanded += String(repeating: " ", count: width)
                }
                column += width
            } else {
                expanded.unicodeScalars.append(Unicode.Scalar(byte))
                column += 1
            }
        }
        return expanded + line[end...]
    }

    /// Where a list marker that starts at `start` ends (`-`, `+`, `*`, or
    /// one to nine digits and `.` or `)`), nil when none starts there.
    private static func listMarkerEnd(_ bytes: String.UTF8View, from start: String.UTF8View.Index)
        -> String.UTF8View.Index? {
        guard start < bytes.endIndex else { return nil }
        switch bytes[start] {
        case UInt8(ascii: "-"), UInt8(ascii: "+"), UInt8(ascii: "*"):
            return bytes.index(after: start)
        case UInt8(ascii: "0")...UInt8(ascii: "9"):
            var index = start
            var digits = 0
            while index < bytes.endIndex, (UInt8(ascii: "0")...UInt8(ascii: "9")).contains(bytes[index]), digits < 10 {
                index = bytes.index(after: index)
                digits += 1
            }
            guard digits <= 9, index < bytes.endIndex,
                  bytes[index] == UInt8(ascii: ".") || bytes[index] == UInt8(ascii: ")") else { return nil }
            return bytes.index(after: index)
        default:
            return nil
        }
    }

    /// A lazily continued quote line (no markers, or fewer than its
    /// group's) as the group's body holds it: the open paragraph's text,
    /// its columns counted from where it stands. A rule's shape there is
    /// four or more columns in (a rule would have ended the quote,
    /// `startsNoBlock`), so it is escaped as such a line is anywhere
    /// (`MarkdownRenderer.indentedRuleAsText`): the body would read it again
    /// under its item, two columns past that item's text, as a rule (`> -
    /// a⏎␣␣␣␣***` is "a ***", GitHub). A fence's shape there (four or
    /// more columns in, for the same reason) is text too: its first
    /// character escaped, as a quote line's beside a comment
    /// (`quotedParagraphLine`), so the body never opens a fence on it under
    /// its item, where it would be two columns past the item's text
    /// (`> - a⏎␣␣␣␣```` is "a ```", GitHub; the body read a fence there,
    /// which ran on into the quote's next lines). Any other line as it is.
    /// The quote branch and the definitions pre-pass both keep this.
    static func lazyQuoteLine(_ line: String) -> String {
        if let text = MarkdownRenderer.indentedRuleAsText(line, containerColumn: 0) { return text }
        // A Setext underline's shape (`===`, `--`, `-`): never an underline
        // as a lazy line (CommonMark: `> a⏎===` is "a ==="), so the body
        // never reads it as one under its paragraph (`bodyLine`). The quote
        // branch joins it onto the line above instead where it can (its
        // `appendLazyGroupLine`; under HTML it stands as written there,
        // `takesLazyUnderline`); escaped only after a hard break or an
        // alert's marker, and in the definitions pre-pass's reading.
        if SetextUnderline(line) != nil {
            let indent = line.prefix { $0 == " " || $0 == "\t" }
            return String(indent) + "\\" + String(line.dropFirst(indent.count))
        }
        guard MarkdownRenderer.containsRun(of: UInt8(ascii: "`"), count: 3, in: line)
                || MarkdownRenderer.containsRun(of: UInt8(ascii: "~"), count: 3, in: line),
              fenceOpening(markerLine(line)) != nil else { return line }
        let indent = line.prefix { $0 == " " || $0 == "\t" }
        return String(indent) + "\\" + String(line.dropFirst(indent.count))
    }

    /// Of the lazy underline-shaped lines a quote group escaped after a
    /// hard break (`lazyQuoteLine`; `candidates`, their positions in
    /// `lines`, ascending), those whose break, the line before, ends inside
    /// a code span as the body's join reads it (`MarkdownRenderer
    /// .joinReadingCodeSpans`, the body's fences blocks): no break there,
    /// so the line is the span's text and goes onto that line after a space
    /// as after any soft break (`> `a\⏎===⏎> b`` is the code "a\ === b",
    /// markdown-it-py; it showed "\==="). The escape changes no span: a
    /// backslash inside one is a character, and outside one it escapes
    /// only the `=` or `-`.
    static func lazyUnderlinesInCode(_ lines: [String], at candidates: [Int],
                                     definitions: InlineDrawnWalk.Definitions) -> [Int] {
        let inCode = MarkdownRenderer.joinReadingCodeSpans(lines, quoteBody: true, fencesAreBlocks: true,
                                                           definitions: definitions, tookHardBreak: nil).codeLineEnds
        return candidates.filter { $0 > 0 && inCode.contains($0 - 1) }
    }

    /// A lazy underline line as `lazyQuoteLine` escaped it (and with what
    /// joined it since), as written: without its indent and its escape.
    static func unescapedLazyUnderline(_ line: String) -> String {
        let text = line.drop(while: { $0 == " " || $0 == "\t" })
        return String(text.first == "\\" ? text.dropFirst() : text)
    }

    /// Two ascending lists of positions as one, ascending.
    static func merged(_ first: [Int], _ second: [Int]) -> [Int] {
        guard !first.isEmpty else { return second }
        guard !second.isEmpty else { return first }
        return (first + second).sorted()
    }

    /// `lines` (and their `sources`) with each escaped lazy underline at
    /// `candidates` (ascending) joined onto the line above it after a
    /// space, unescaped (`unescapedLazyUnderline`) — the body's soft break:
    /// one after a hard break whose line end is inside a code span
    /// (`lazyUnderlinesInCode`), one under a line holding two pipes (the
    /// quote branch, v1.18 list item 17). Except where the joined line
    /// would be a table's header row over the line below it
    /// (`startsTable`: `> | h |⏎===⏎> | - |` joined is "| h | ===" over
    /// "| - |", a table neither the page nor the group's own reading has):
    /// there the line stays escaped, on its own — the same text, no header.
    /// And where the line above is a line of a table the lines hold
    /// (`bodyTableEnd`, read with every candidate on its own line): there
    /// the underline ends the table's rows, as a line without a pipe ends
    /// them on the page; joined onto the last row, the rows ran on into
    /// the lines after it (`> | a |⏎> |-|⏎> | b |⏎===⏎> | c |` gave the rows
    /// "b" and "c", the page draws the row "b" and the text "=== | c |").
    /// From the last to the first, so a line joined onto the one above it
    /// is the "line below" of that one; the lines are left out in one pass
    /// at the end (removing each in place moved the rest once per line).
    static func foldingLazyUnderlines(_ lines: inout [String], _ sources: inout [Int], at candidates: [Int]) {
        guard !candidates.isEmpty else { return }
        var folded = [Bool](repeating: false, count: lines.count)
        // The lines of the tables the lines hold: a byte test of the next
        // line before `bodyTableEnd`'s regular expressions, so lines of text
        // with pipes over lines of text cost none.
        var inTable = [Bool](repeating: false, count: lines.count)
        var index = 0
        while index + 1 < lines.count {
            if holdsTwoPipes(lines[index]), MarkdownRenderer.mayBeTableSeparator(lines[index + 1]),
               let end = bodyTableEnd(lines, at: index) {
                for row in index..<end { inTable[row] = true }
                index = end
            } else {
                index += 1
            }
        }
        // The line after a candidate once the lines joined onto it are out.
        var below: [Int: Int] = [:]
        for at in candidates.reversed() where at > 0 && at < lines.count {
            if inTable[at - 1] { continue }
            let next = below[at] ?? at + 1
            let joined = lines[at - 1] + " " + unescapedLazyUnderline(lines[at])
            if next < lines.count, MarkdownRenderer.mayBeTableSeparator(lines[next]),
               startsTable([joined, lines[next]], at: 0) {
                continue
            }
            lines[at - 1] = joined
            folded[at] = true
            below[at - 1] = next
        }
        guard folded.contains(true) else { return }
        var keptLines: [String] = []
        var keptSources: [Int] = []
        keptLines.reserveCapacity(lines.count)
        keptSources.reserveCapacity(lines.count)
        for index in lines.indices where !folded[index] {
            keptLines.append(lines[index])
            keptSources.append(sources[index])
        }
        lines = keptLines
        sources = keptSources
    }

    /// A quote line inside its group's fence: what follows the group's
    /// `level` markers (each with its one optional space, a tab right after
    /// a `>` giving that space, `expandingQuoteTabs`), as written to the
    /// line's end — code. A line of white space keeps it, as a code line
    /// outside a quote does (`>␣␣␣` is the code "␣␣", `>⇥` "␣␣", `>␣⇥`
    /// "⇥"; until then ""), and so does the end of a deeper `>` line in the
    /// fence (`> > a␣␣` is "> a␣␣"). Read with a stand-in character after
    /// the line, so the marker line (`quoteMarkerLine`) keeps the white
    /// space the line ends in; for any other line this is what
    /// `quoteLineText` gives.
    static func quotedCodeText(_ line: String, level: Int) -> String {
        let marked = quoteMarkerLine(line + "\u{1}", codeLine: true)
        return String(DefinitionPlacement.quoteContent(of: marked, level: level).dropLast())
    }

    /// A quote line's text after its `>` markers — `afterMarkers`, read on
    /// the line's `markerLine` — with the trailing spaces and tabs of the
    /// source `line` given back. Two of them are a hard break, which a
    /// quote's or an alert's body reads as a paragraph outside one does
    /// (`MarkdownRenderer.joinSoftBreaksIndexed`, `endsWithHardBreak`): until
    /// 1.17 the trimmed marker line was the body's line, so `> a␣␣⏎> b`
    /// showed "a b" (GitHub: `<p>a<br>b</p>`). Nothing after the markers
    /// stays nothing (`>␣␣␣` is a blank quote line, as before). The body
    /// keeps the white space only where it does make a break (`quoteBody`).
    static func quoteLineText(_ afterMarkers: Substring, of line: String) -> String {
        guard !afterMarkers.isEmpty else { return "" }
        let trailing = line.reversed().prefix(while: { $0 == " " || $0 == "\t" })
        return trailing.isEmpty ? String(afterMarkers) : String(afterMarkers) + String(trailing.reversed())
    }

    /// The GFM alert marker a quote group opens with — a level-1 group
    /// whose first line of text is exactly `[!NOTE]`, `[!TIP]`,
    /// `[!IMPORTANT]`, `[!WARNING]` or `[!CAUTION]` — and where it stands;
    /// nil for a plain quote. The block loop's decision, read by the
    /// footnote numbering too (`quoteBodyDrawn`).
    static func alertMarker(in groupLines: [String], level: Int) -> (kind: AlertKind, at: Int)? {
        guard level == 1 else { return nil }
        let at = groupLines.firstIndex { !MarkdownRenderer.isBlankLine($0) } ?? 0
        guard at < groupLines.count, let kind = AlertKind(markerLine: groupLines[at]) else { return nil }
        return (kind, at)
    }

    /// The body a quote group's lines (as the block loop gathers them) draw:
    /// an alert's lines after its marker, a quote's every line
    /// (`alertMarker`, `collapsingBlankRuns`, `quoteBody`). The footnote
    /// numbering reads a quote's references in it (`FootnoteNumbering`),
    /// where the quote shows them.
    static func quoteBodyDrawn(_ groupLines: [String], level: Int) -> String {
        let lines = collapsingBlankRuns(groupLines)
        guard let marker = alertMarker(in: lines, level: level) else { return quoteBody(lines[...], definitions: .none) }
        return alertBody(lines, marker: marker.at, definitions: .none)
    }

    /// An alert's body (`quoteBody`) from its group's lines, its marker at
    /// `marker`. The marker line is a paragraph's first line (GitHub reads
    /// `[!NOTE]` as the quote's first paragraph and takes it off), so a line
    /// right under it — no blank line between — goes on with that
    /// paragraph: four columns in it is its text, never indented code, as
    /// `> a⏎>     b` is "a b" (`> [!NOTE]⏎>     code` drew a code
    /// box; GitHub: the note's text "code"). Read as paragraph text
    /// (`quotedParagraphLine`: its leading white space is no text, a hard
    /// break it ends with stays one, and a block start on it stays text);
    /// the lines after it go on with it. A fence's shape on it opens none:
    /// the lines that go on with it are joined onto it (`alertFirstLine`).
    static func alertBody(_ lines: [String], marker: Int, definitions: InlineDrawnWalk.Definitions) -> String {
        alertBodyKept(lines, marker: marker, definitions: definitions).body
    }

    /// `alertBody` and the lines of `lines` it is made of (`QuoteBodyKept`).
    static func alertBodyKept(_ lines: [String], marker: Int,
                              definitions: InlineDrawnWalk.Definitions) -> QuoteBodyKept {
        let first = marker + 1
        guard first < lines.count, !isBlank(lines[first]), indentColumns(lines[first]) >= 4 else {
            return quoteBodyKept(lines[first...], definitions: definitions)
        }
        var body = Array(lines[first...])
        let opening = alertFirstLine(body)
        body[0] = opening.line
        body.removeSubrange(1..<(1 + opening.joined))
        // The body's line 0 is `lines[first]` (with the lines joined onto
        // it), its line k > 0 `lines[first + joined + k]`. Its trim may
        // leave line 0 out (white space a blank test does not see, U+00A0,
        // U+3000: a heading after it took the line above its own).
        let read = quoteBodyKept(body[...], definitions: definitions)
        let start = read.kept.lowerBound == 0 ? first : first + opening.joined + read.kept.lowerBound
        let kept = read.kept.isEmpty ? start..<start : start..<(first + opening.joined + read.kept.upperBound)
        return QuoteBodyKept(body: read.body, kept: kept,
                             joined: opening.joined > 0 && read.kept.lowerBound == 0
                                ? (first + 1)..<(first + 1 + opening.joined) : nil)
    }

    /// The first line of an alert's body when it goes on with the marker's
    /// paragraph (`alertBody`), as paragraph text (`quotedParagraphLine`).
    /// A backtick fence's shape there is text, but the body's reading would
    /// open a fence on it, and escaping its first backtick breaks a code
    /// span it opens: the lines that surely go on with the paragraph (four
    /// or more columns in, not blank) are joined onto it, after a space as
    /// the body's join draws a soft break, until a backtick on them ends
    /// the shape (a fence's info has none) — `> [!NOTE]⏎>     ```⏎>     x⏎>
    /// ```` is the code span "x", one paragraph of text (GitHub, never
    /// the fences drawn). Past a hard break only when the span closes
    /// on the line that ends the shape: then every line end joined is
    /// inside it, no break, and its backslash or spaces are the span's text
    /// (1.17, as `MarkdownRenderer.joinReadingCodeSpans` reads a line end
    /// in a span: `>     ```a\⏎>     b```` is the code "a\ b"). Otherwise
    /// joining would drop the break: then, as for `~~~`, the line is
    /// escaped and drawn as written.
    /// Returns the line and how many lines after it were joined onto it.
    /// The shape ends with the first joined line holding a backtick (a
    /// backtick fence's info holds none, `fenceOpening`): only that line is
    /// looked at — asking `fenceOpening` of the whole joined line
    /// at every step made a note of 8 000 such lines parse in 16 s.
    static func alertFirstLine(_ body: [String]) -> (line: String, joined: Int) {
        let text = String(body[0].drop(while: { $0 == " " || $0 == "\t" }))
        guard fenceOpening(text)?.marker == "`" else { return (quotedParagraphLine(text), 0) }
        var line = text
        var pastBreak = false
        for (index, next) in body.enumerated().dropFirst() {
            guard !isBlank(next), indentColumns(next) >= 4 else { break }
            pastBreak = pastBreak || MarkdownRenderer.endsWithHardBreak(line)
            let joined = next.drop(while: { $0 == " " || $0 == "\t" })
            line += " " + joined
            if joined.utf8.contains(UInt8(ascii: "`")) {
                guard !pastBreak || InlineSyntaxScanner.CodeSpanTable(line).span(at: line[...]).content != nil else {
                    break
                }
                return (quotedParagraphLine(line), index)
            }
        }
        return (quotedParagraphLine(text), 0)
    }

    /// A quote's or an alert's body and the lines of its group it is made
    /// of, trimmed by ONE rule (`quoteBodyKept`): `MarkdownBlock
    /// .bodySourceLines` gives each body line the source line of its group
    /// line. Without it the list ran to the group's end while the body left its
    /// trailing blank lines out, the references' inlining saw two counts and
    /// dropped it, and a quoted heading took the old offset (one line off).
    struct QuoteBodyKept {
        let body: String
        /// The group's lines the body's lines come from, in order, one per
        /// body line, but for `joined`.
        let kept: Range<Int>
        /// Lines joined onto the body's first line (`alertFirstLine`): in
        /// `kept`, no line of the body of their own.
        var joined: Range<Int>? = nil

        /// The source line of each body line, from the group's source lines.
        func sources(_ groupSources: [Int]) -> [Int]? {
            guard !kept.isEmpty else { return nil }
            var sources = Array(groupSources[kept])
            if let joined { sources.removeSubrange((joined.lowerBound - kept.lowerBound)..<(joined.upperBound - kept.lowerBound)) }
            return sources
        }
    }

    /// A quote's or an alert's body from its lines (`quoteLineText` each, as
    /// the quote branch takes them): without the blank lines before its first
    /// text and the white space after its last, and never an item line's
    /// indent. Inside the body indentation decides what an item line is
    /// (`ListNesting`, `renderedQuotedBodyLines`), the first one's as every
    /// other's: until 1.17 the body was trimmed as one string, which took the
    /// FIRST line's indent away (harmless while a quote's list lines were
    /// text), so `>   1. a⏎>   1. b⏎>   1. c` drew 1, then a nested 1 and 2
    /// (GitHub: 1 2 3). A first line shaped like a fence opening keeps its
    /// indent too (1.17): the fence's indent comes off its code lines
    /// (CommonMark, `MarkdownRenderer.quotedBodyLinesIndexed`), so a fence
    /// written two columns in shows its lines without those two columns, as
    /// the same fence after a text line does; four columns in, where the
    /// body's reading opens no fence (`readingQuoteBody`), the kept indent
    /// is what tells it so, and a quote keeps such a first paragraph line
    /// as written (`MarkdownRenderer.paragraphLine`). A first line of
    /// indented code (1.17, `quoteBodyFences`) keeps its indent: the code
    /// block's columns come off its lines. Any other
    /// first line — paragraph text, whose leading white space is no text
    /// (CommonMark), a heading — loses its leading white space as it did, so
    /// a quote without a list line or a fence is the body it always was,
    /// byte for byte. Blank and white space
    /// mean what they meant for that trim (`whitespacesAndNewlines`). A
    /// line's trailing white space stays only where it is a hard break or
    /// code (`keepingHardBreaks`, its line end read with `definitions`: the
    /// document's, for the raw lines the block loop gathers — the references
    /// are inlined after; none for a reading that only counts what the
    /// quote cites, `quoteBodyDrawn`). A body that ends inside a fence that never
    /// closes ends with that fence's code, which is kept as written to the
    /// body's last line (1.17): its trailing spaces and tabs and its blank
    /// and white-space lines are code, as in the same fence closed and as
    /// in an unclosed fence outside a quote (`> ```⏎> x␣␣` is the code
    /// "x␣␣"; until then "x").
    static func quoteBody(_ lines: ArraySlice<String>, definitions: InlineDrawnWalk.Definitions) -> String {
        quoteBodyKept(lines, definitions: definitions).body
    }

    /// `quoteBody` and the lines of `lines` it is made of: from its first
    /// text line to the last line its trim keeps (the line breaks after the
    /// body's last kept character are the lines it leaves out).
    static func quoteBodyKept(_ lines: ArraySlice<String>,
                              definitions: InlineDrawnWalk.Definitions) -> QuoteBodyKept {
        #if DEBUG
        quoteBodiesBuiltForTesting += 1
        #endif
        let blank = CharacterSet.whitespacesAndNewlines
        guard let first = lines.firstIndex(where: isQuoteTextLine) else {
            return QuoteBodyKept(body: "", kept: lines.startIndex..<lines.startIndex)
        }
        let read = indentedRulesAsText(Array(lines[first...]))
        let code = codeLines(read.lines, fences: read.fences)
        let codeToTheEnd = code.last == true
        let body = keepingHardBreaks(read.lines, fences: read.fences, code: code, definitions: definitions)
            .joined(separator: "\n").unicodeScalars
        // There is text: a scalar that is not white space.
        let keepsIndent = MarkdownRenderer.isListItem(lines[first]) || fenceOpening(markerLine(lines[first])) != nil
            || code.first == true
        let start = keepsIndent ? body.startIndex : body.firstIndex { !blank.contains($0) } ?? body.startIndex
        if codeToTheEnd { return QuoteBodyKept(body: String(body[start...]), kept: first..<lines.endIndex) }
        var end = body.lastIndex { !blank.contains($0) } ?? body.startIndex
        // A last line `a\␣` keeps the space it was given (`keepingHardBreaks`):
        // the line was no break, and stays none wherever the body is cut or
        // joined (a backslash at a paragraph's end is text anyway, the join's
        // rule since fix/parser-small).
        if endsInOddBackslashes(body[...end]), body.index(after: end) < body.endIndex {
            end = body.index(after: end)
        }
        let left = body[body.index(after: end)...].reduce(0) { $1 == "\n" ? $0 + 1 : $0 }
        return QuoteBodyKept(body: String(body[start...end]), kept: first..<(lines.endIndex - left))
    }

    /// The text a quote line shows beside a comment or a container tag, as
    /// a line of the quote's body: `MarkdownRenderer.asParagraphLine`, and a
    /// fence's opening backslash-escaped too (1.17). The body's reader opens
    /// a fence on any line that starts with one (`quoteBodyFences`), but a
    /// fence opens only at a line's start in the source, and this text
    /// stands after a comment there: the quote branch's `QuoteTip` opened
    /// none, so the lines after it are text and its definitions define.
    static func quotedParagraphLine(_ text: String) -> String {
        let line = MarkdownRenderer.asParagraphLine(text)
        return fenceOpening(line) != nil ? "\\" + line : line
    }

    /// A quote's or an alert's body lines with each rule-shaped line four or
    /// more columns past its container made text
    /// (`MarkdownRenderer.indentedRuleAsText`), and the body's fences, read
    /// together in one pass (`readingQuoteBody`): the container is the body
    /// (column 0) or the item of the body's own the line reaches; a fence's
    /// lines are code and stay, and so are an indented code block's (1.17):
    /// such a line is text under an open paragraph (until 1.17 it stood on a
    /// line of its own: `> c⏎>␣␣␣␣␣***⏎> d` showed "c", "***", "d"), code
    /// where none is open. The fences are those of the lines returned
    /// (`keepingHardBreaks` reads them, not a reading of its own).
    static func indentedRulesAsText(_ lines: [String]) -> (lines: [String], fences: QuoteBodyFences) {
        let read = readingQuoteBody(lines, rulesAsText: true)
        return (read.lines, read.fences)
    }

    /// Whether a quote line holds text: a scalar that is no white space or
    /// line break — the lines a body (`quoteBody`) keeps from its first to
    /// its last; a group without one draws nothing.
    static func isQuoteTextLine(_ line: String) -> Bool {
        !line.unicodeScalars.allSatisfy { CharacterSet.whitespacesAndNewlines.contains($0) }
    }

    #if DEBUG
    /// Tests: how many quote and alert bodies were built (`quoteBody`) —
    /// one per drawn quote or alert, never two.
    static var quoteBodiesBuiltForTesting = 0
    #endif

    /// Which of a body's lines are code (`fences`: the body's,
    /// `readingQuoteBody`): a line inside a fence that is not its closing
    /// line — the last line of the fence's lines when it closes the fence
    /// its opening line opened, read as the renderer reads the block's end
    /// (`quotedCodeLine`). A fence that never closes, or that its item's end
    /// ends, has code to its last line.
    static func codeLines(_ lines: [String], fences: QuoteBodyFences) -> [Bool] {
        var code = [Bool](repeating: false, count: lines.count)
        guard fences.opens.contains(true) else { return code }
        var open: Fence?
        var indentedOpen = false
        for index in lines.indices {
            if fences.opens[index] {
                // An indented code block's lines are all code, its first too.
                indentedOpen = fences.indented[index] > 0
                code[index] = indentedOpen
                open = indentedOpen ? nil : fenceOpening(markerLine(lines[index])) ?? ("`", 3)
                continue
            }
            if indentedOpen, fences.inside[index] {
                code[index] = true
                continue
            }
            guard fences.inside[index], let fence = open else { continue }
            let lastOfBlock = index + 1 == lines.count || !fences.inside[index + 1]
            code[index] = !(lastOfBlock && closesFence(markerLine(lines[index]), fence))
        }
        return code
    }

    /// Whether `scalars` end in an odd run of backslashes — an unescaped
    /// one last: at a line's end, a hard break (`endsWithHardBreak`).
    /// A cut QuickMD makes inside what CommonMark calls one paragraph: the
    /// next line is more of the paragraph there — inline content: a picture
    /// line, an `<img>` or `<br>` tag line, a `$$` line, a definition
    /// list's term — but QuickMD draws it as a row of its own, or nothing
    /// (a `<br>` line where a quote or a note ends). A backslash ending the
    /// paragraph's last line (`line`) was then a hard break before that line
    /// (CommonMark 6.7), which the cut draws: no text, dropped. Every such
    /// cut calls this (where a reader ends a paragraph on its next line:
    /// `cutsParagraph`), so none draws "a\" where the release drew "a" and
    /// CommonMark a break (fix/parser-small reviews: since the join keeps a
    /// paragraph-final backslash as text, these lines did). A `<br>` line
    /// folded into the text keeps the backslash's break as a break of its
    /// own (`foldLineBreaks`). A blank line or trailing white space ("a\␣␣":
    /// a literal backslash, then the spaces' break) is left alone.
    static func breakBeforeCut(_ line: inout String) {
        guard endsInOddBackslashes(line.unicodeScalars) else { return }
        line.removeLast()
    }

    /// A `<br>`-only line of `tags` tags under paragraph text, folded into
    /// the line above (`last`; the block loop and a definition's lines):
    /// one drawn break per tag, after the break that line may end in
    /// already (`a\`, `a␣␣`) — `a\⏎<br>⏎b`, `a␣␣⏎<br>⏎b`, `a⏎<br>⏎<br>⏎b`
    /// and `a⏎<br><br>⏎b` are two breaks, as in CommonMark and in a quote's
    /// body, where the fold drew one (a hard break is one drawn
    /// break). The last break stays two trailing spaces, so the drawn rows
    /// split there as before; each break before it is an inline
    /// `<br>`, drawn as the quote's body draws it.
    static func foldLineBreaks(_ tags: Int, into last: inout String) {
        var breaks = tags
        if endsInOddBackslashes(last.unicodeScalars) {
            last.removeLast()
            breaks += 1
        } else if last.hasSuffix("  ") {
            while last.last == " " || last.last == "\t" { last.removeLast() }
            breaks += 1
        }
        // A literal backslash left at the end would escape the tag.
        if breaks > 1, endsInOddBackslashes(last.unicodeScalars) { last += " " }
        last += String(repeating: "<br>", count: breaks - 1) + "  "
    }

    /// A line with `<br>` lines folded into it (`foldLineBreaks`): the text
    /// the fold made of it and the text it stood for — the line and each
    /// tag line after it, joined as the soft-break join joins a line whose
    /// end is inside a code span (after a space, a tag line's leading white
    /// space dropped, every trailing character kept).
    typealias LineBreakFold = (folded: String, unfolded: String)

    /// `foldLineBreaks` of the `<br>`-only `tagLine` into `last`, keeping in
    /// `fold` what `last` stands for (`LineBreakFold`): what it stood for so
    /// far while it is still what the last fold made of it, else `last`.
    static func foldLineBreaks(_ tagLine: String, into last: inout String, recording fold: inout LineBreakFold?) {
        let before = fold.flatMap { $0.folded == last ? $0.unfolded : nil } ?? last
        foldLineBreaks(HTMLBlockSyntax.lineBreakCount(tagLine[...]) ?? 1, into: &last)
        fold = (folded: last, unfolded: before + " " + tagLine.drop(while: { $0 == " " || $0 == "\t" }))
    }

    /// `lines` (a paragraph's buffered lines, a definition's) with each line
    /// `<br>` lines were folded into (`folds`, by position; only while the
    /// line is what the fold made of it) written back as the lines it stood
    /// for where its end is
    /// inside a code span (`MarkdownRenderer.joinReadingCodeSpans`): there
    /// the tags are the span's text, never breaks (`` `a\⏎<br>⏎b` `` is the
    /// code "a\ <br> b", markdown-it-py; the fold drew "a<br> b", or "a b"
    /// with no `\`). A tag line holds no backtick, so the line's own end is
    /// inside the same span as the fold's last break, and writing it back
    /// changes no span. Outside a code span the fold stands.
    static func unfoldingLineBreaksInCode(_ lines: inout [String], folds: [Int: LineBreakFold],
                                          definitions: InlineDrawnWalk.Definitions) {
        let current = folds.filter { lines.indices.contains($0.key) && lines[$0.key] == $0.value.folded }
        guard !current.isEmpty else { return }
        let inCode = MarkdownRenderer.joinReadingCodeSpans(lines, quoteBody: false, definitions: definitions,
                                                           tookHardBreak: nil).codeLineEnds
        for (position, fold) in current where inCode.contains(position) { lines[position] = fold.unfolded }
    }

    /// `breakBeforeCut` on the last line of a paragraph's buffered lines.
    private static func breakBeforeCut(_ buffer: inout [(line: String, originalIndex: Int)]) {
        guard let last = buffer.indices.last else { return }
        breakBeforeCut(&buffer[last].line)
    }

    /// Whether `line` is one of the lines QuickMD cuts a paragraph off at
    /// where CommonMark reads it as more of that paragraph, lazily too
    /// (`breakBeforeCut`): a line of pictures (Markdown; `references` for
    /// `![logo]`), an `<img>` or `<br>`-only line, a `$$` line. The block
    /// loop's branches for these lines call the helper themselves; the
    /// readers that end a paragraph on its NEXT line ask this — a quote's
    /// lazy end (with or without its markers), a definition's end, a
    /// footnote's lazy end, an item's paragraph an `<img>` line at the
    /// margin ends (`ListNesting.htmlBlockEndedParagraph`). Every other
    /// line such a reader stops at starts a block in CommonMark too (a
    /// heading, a fence, a quote, a bullet or `1.`, a rule, a comment, a
    /// `<div>`), so the backslash before it stays text (`> a\⏎# h`) — and so
    /// does a picture in a tag that starts an HTML block which may interrupt
    /// a paragraph (`<p align="center"><img src="x.png"></p>`, kind 6).
    static func cutsParagraph(_ line: String, references: [String: String]) -> Bool {
        // Each of these lines starts with `$`, `<`, `!` or `[` (a linked
        // picture): one byte decides for every other line.
        guard let first = line.utf8.first(where: { $0 != UInt8(ascii: " ") && $0 != UInt8(ascii: "\t") }),
              first == UInt8(ascii: "$") || first == UInt8(ascii: "<") || first == UInt8(ascii: "!")
                || first == UInt8(ascii: "[") else { return false }
        let marker = markerLine(line)
        if startsMathBlock(marker) { return true }
        if case .tags(let tags)? = HTMLImageSyntax.scan(line[...]), !tags.images.isEmpty || tags.lineBreakOnly {
            return !startsHTMLBlock(line, marker: marker, interruptingParagraph: true)
        }
        return InlineSyntaxScanner.standaloneImages(in: line[...], references: references) != nil
    }

    /// `cutsParagraph` for a line in context: also an `<img` tag spread
    /// over the lines below it (`htmlImageLine`).
    private func cutsParagraph<Lines: RandomAccessCollection>(_ lines: Lines, at index: Int,
                                                             references: [String: String]) -> Bool
    where Lines.Element == String, Lines.Index == Int {
        let line = lines[index]
        if Self.cutsParagraph(line, references: references) { return true }
        guard let html = htmlImageLine(lines, at: index), !html.images.isEmpty || html.lineBreakOnly else { return false }
        return !Self.startsHTMLBlock(line, marker: Self.markerLine(line), interruptingParagraph: true)
    }

    private static func endsInOddBackslashes<S: BidirectionalCollection>(_ scalars: S) -> Bool
    where S.Element == Unicode.Scalar {
        scalars.reversed().prefix(while: { $0 == "\\" }).count % 2 == 1
    }

    /// The body's lines read trimmed of their trailing spaces and tabs, as
    /// before 1.17, except a line whose trailing white space makes a hard
    /// break: a text line whose hard break the soft-break join takes. The
    /// join decides (`MarkdownRenderer.joinReadingCodeSpans`, the document's
    /// rule, run on the lines with the candidates' white space), so no
    /// second rule says what a break is: a heading or a
    /// rule line, a paragraph's or the body's last line, a line before an
    /// item that starts its own line anyway keep nothing, and their shown,
    /// searched, copied and printed text is what it was. A fence's opening
    /// and closing lines (`quoteBodyFences`) are read trimmed whatever they
    /// end in, as in 1.16; its code lines are code, kept VERBATIM (1.17,
    /// `QuotedBodyLine.code`): `> a␣␣` in a quote's code box is "a␣␣", as in
    /// a code block and on GitHub (it was "a" until then). `code`: which
    /// lines are code (`codeLines`) — the last line of a fence that never
    /// closes or that its item's end ends too, and a body that ends in code
    /// is kept to its end (`quoteBody`).
    /// The join runs only for a body with a candidate (two trailing spaces).
    /// A line whose end is inside a code span keeps its trailing white space
    /// whatever it is (CommonMark: the line ending is the
    /// span's one space and nothing else goes, `> `a␣⏎> b`` is the code
    /// "a␣␣b"): in a body with a backtick, every line ending in white space
    /// is a candidate, the join reading its line end with `definitions`.
    ///
    /// Read trimmed, a line ending in a backslash and white space (`a\␣`,
    /// `a\⇥`) would end in the backslash — a backslash break, where the
    /// document's own line is no break and shows "a\ b" (GitHub too; 1.16
    /// broke it in a quote): such a line keeps one space after the
    /// backslash. And setext headings are not drawn in a quote (nor ATX
    /// ones), so the line over a line shaped like an underline
    /// (`SetextUnderline`: `===`, `--`) gets nothing back: `> Title␣␣⏎> ===`
    /// is the text "Title ===", as in 1.16.
    private static func keepingHardBreaks(_ lines: [String], fences: QuoteBodyFences,
                                          code: [Bool], definitions: InlineDrawnWalk.Definitions) -> [String] {
        func trimmed(_ line: String) -> String {
            let scalars = line.unicodeScalars
            guard let last = scalars.lastIndex(where: { $0 != " " && $0 != "\t" }) else { return "" }
            return String(scalars[...last])
        }
        var bare = lines.map(trimmed)
        for index in bare.indices where bare[index].utf8.count < lines[index].utf8.count {
            if code[index] {
                // A code line (an indented block's first too; not a fence's
                // lines): as written.
                bare[index] = lines[index]
            } else if fences.inside[index] {
                continue
            } else if !fences.opens[index], endsInOddBackslashes(bare[index].unicodeScalars) {
                bare[index] += " "
            }
        }
        // In a body with no backtick no line end is inside a code span.
        let mayHoldCode = lines.contains { $0.utf8.contains(UInt8(ascii: "`")) }
        let candidates = lines.indices.filter { index in
            (mayHoldCode ? lines[index].utf8.last.map { $0 == UInt8(ascii: " ") || $0 == UInt8(ascii: "\t") } == true
                : lines[index].hasSuffix("  "))
                && !fences.opens[index] && !fences.inside[index]
                && (index + 1 == lines.count || SetextUnderline(lines[index + 1]) == nil)
        }
        guard !candidates.isEmpty else { return bare }
        var withBreaks = bare
        for index in candidates { withBreaks[index] = lines[index] }
        // Since 1.17 a hard break the join takes continues its paragraph
        // (`hardBreakJoin`) rather than starting a joined line: the lines it
        // takes are told. A line whose end is inside a code span ends in
        // code, no break (1.17): its white space is the span's text, kept
        // as the paragraph outside a quote keeps it (`> `a␣␣⏎> b`` is the
        // code "a␣␣␣b"), and so is one that makes no break (`> `a␣⏎> b``).
        var taken = Set<Int>()
        let inCode = MarkdownRenderer.joinReadingCodeSpans(withBreaks, quoteBody: true, fencesAreBlocks: true,
                                                           definitions: definitions,
                                                           tookHardBreak: { taken.insert($0) }).codeLineEnds
        var result = bare
        for index in candidates where taken.contains(index) || inCode.contains(index) {
            result[index] = lines[index]
        }
        return result
    }

    /// The fenced blocks of a quote's or an alert's body (its lines, the
    /// quote markers taken off): `opens[i]`, line `i` opens a fence;
    /// `inside[i]`, it comes after an opening, the closing line included.
    /// Read on each line's `markerLine` (`fenceOpening`, `closesFence`), as
    /// the quote branch's `QuoteTip` reads them — the ONE reader of a body's
    /// fences for its builder (`quoteBody`) and its list lines
    /// (`MarkdownRenderer.renderedQuotedBodyLines`).
    /// A fence opens only within three columns of its container: the body,
    /// or the text of the body's item the line reaches (`ListNesting`, read
    /// over the body as the block loop reads the document;
    /// `fenceOpening(_:containerColumn:)`).
    ///
    /// Its indented code blocks too (1.17, `indentedCode`: a quote's or an
    /// alert's body; a footnote's text reads none): a line four or more
    /// columns past its container with no paragraph open opens one
    /// (`QuoteBodyItems.indentedCodeColumns`, the document's rule), its
    /// lines run while blank or that far in, its trailing blank lines left
    /// out — `opens` its first line, `inside` the rest, `indented` the
    /// columns its lines take off (0 for every other line).
    static func quoteBodyFences(_ lines: [String], indentedCode: Bool = true) -> QuoteBodyFences {
        readingQuoteBody(lines, rulesAsText: false, indentedCode: indentedCode).fences
    }

    /// `quoteBodyFences` with the body's data tables written in HTML, by
    /// their opener's line (K45, 1.19): the page's reader (`htmlDataTable`)
    /// where the page asks it — within three columns, no item owning the
    /// line, outside code, formulas and raw text. What is no data table
    /// (a layout, a table not closed yet) is none here, its lines the
    /// paragraphs they were.
    static func quoteBodyBlocks(_ lines: [String]) -> (fences: QuoteBodyFences, htmlTables: [Int: HTMLDataTable]) {
        let read = readingQuoteBody(lines, rulesAsText: false)
        return (read.fences, read.htmlTables)
    }

    /// A body's fenced and indented code blocks (`quoteBodyFences`).
    typealias QuoteBodyFences = (opens: [Bool], inside: [Bool], indented: [Int])

    /// Whether `line`, inside a fence of a quote body whose item has its
    /// text at `column` (0: no item), stands left of that text with text of
    /// its own: it ends the item, and the fence with it — both readers of a
    /// body's fences ask (`readingQuoteBody`, `QuoteTip`).
    static func isLeftOfItem(_ line: String, column: Int) -> Bool {
        column > 0 && !MarkdownRenderer.isBlankLine(line) && indentColumns(line) < column
    }

    /// The one reading of a quote's or an alert's body lines behind
    /// `quoteBodyFences` and `indentedRulesAsText`: the fences and, with
    /// `rulesAsText`, the rule shapes made text, each counting its indent
    /// from its container. Only a line four or more columns in can depend on
    /// the container (up to three a fence opens and a rule is one whatever
    /// item the line is in), so the body's items are read only for a body
    /// that has a fence or a rule shape that far in, and then from its first
    /// line that may be an item (`QuoteBodyItems`); any other body is read
    /// as before 1.17, a fence by its shape (reading every body's
    /// items made a 200 000-line quote parse in 2.75 s, not 1.70 s).
    private static func readingQuoteBody(_ lines: [String], rulesAsText: Bool, indentedCode: Bool = true)
    -> (lines: [String], fences: QuoteBodyFences, htmlTables: [Int: HTMLDataTable]) {
        var result = lines
        var opens = [Bool](repeating: false, count: lines.count)
        var inside = [Bool](repeating: false, count: lines.count)
        var indented = [Int](repeating: 0, count: lines.count)
        // A body none of whose lines holds three backticks or tildes in a
        // row has no fence: a byte scan answers (`containsRun`) before any
        // line is trimmed — most bodies, read several times each (the join,
        // the list lines, the definitions). Without a fence only a rule
        // shape four or more columns in is left to read, and only for
        // `rulesAsText`.
        let mayHaveFence = lines.contains {
            MarkdownRenderer.containsRun(of: UInt8(ascii: "`"), count: 3, in: $0)
                || MarkdownRenderer.containsRun(of: UInt8(ascii: "~"), count: 3, in: $0)
        }
        // Indented code (1.17) needs a line four or more columns in, after
        // a line that leaves no paragraph open: read with the items. The
        // last such line: past it (and past the code it opens, and the last
        // rule shape the items place) nothing is left to read when there is
        // no fence — a quote opened by an indented line and then 30 000 lines
        // of prose was read whole (parse +21 %).
        #if DEBUG
        let whole = quoteBodyReadWholeForTesting
        #else
        let whole = false
        #endif
        // A line holding `$$` may close a display formula (`y$$`), after
        // which no paragraph is open either (`BodyFormulaReader`), and so
        // may a table's last line (v1.18): a row holds a `|`, a separator
        // may hold none (`:-:` under a header).
        let lastCode = !indentedCode ? nil : lines.indices.last { index in
            startsFourColumnsIn(lines[index][...]) && !MarkdownRenderer.isBlankLine(lines[index])
                && (whole || index == 0 || MarkdownRenderer.isBlankLine(lines[index - 1])
                    || mayEndParagraph(lines[index - 1])
                    || MarkdownRenderer.containsRun(of: UInt8(ascii: "$"), count: 2, in: lines[index - 1])
                    || lines[index - 1].utf8.contains(UInt8(ascii: "|"))
                    || MarkdownRenderer.mayBeTableSeparator(lines[index - 1]))
        }
        let mayHaveCode = lastCode != nil
        // The last line that may open a table written in HTML (K45): a byte
        // look at a line's start. None in a footnote's text, as none of its
        // tables is a block.
        let lastTable = indentedCode ? lines.lastIndex(where: leadsWithTableTag) : nil
        var htmlTables: [Int: HTMLDataTable] = [:]
        guard mayHaveFence || mayHaveCode || rulesAsText || lastTable != nil else {
            return (result, (opens, inside, indented), htmlTables)
        }
        // The last rule shape the items place (four or more columns in)
        // after the last code line: a byte look at a line's start first
        // (a body of code lines four columns in is no rule's).
        let afterCode = lastCode ?? -1
        let lastRule = mayHaveCode && !rulesAsText ? nil : lines.indices.reversed().prefix { $0 > afterCode }
            .first { index in
                let line = lines[index]
                guard startsFourColumnsIn(line[...]),
                      let first = line.utf8.first(where: { $0 != UInt8(ascii: " ") && $0 != UInt8(ascii: "\t") }),
                      first == UInt8(ascii: "-") || first == UInt8(ascii: "*") || first == UInt8(ascii: "_")
                else { return false }
                return MarkdownRenderer.isThematicBreak(line)
            }
        // A fence two or more columns in may be an item's: it ends where its
        // item ends, so the items are read for it too.
        let readsItems = mayHaveCode || lastRule != nil || lastTable != nil || (mayHaveFence && lines.contains { line in
            indentColumns(line) >= 2 && fenceOpening(markerLine(line)) != nil
        })
        // Without a fence, the line after which nothing is left to read.
        let lastNeeded = mayHaveFence || whole ? nil
            : max(afterCode, rulesAsText ? lastRule ?? -1 : -1, lastTable ?? -1)
        guard mayHaveFence || readsItems else { return (result, (opens, inside, indented), htmlTables) }
        var items = QuoteBodyItems()
        var fence: Fence?
        // The text column of the item the open fence is in (0: the body's).
        var fenceColumn = 0
        // An open indented code block: the columns its lines take off.
        var codeColumns: Int?
        // The body's display formulas, read as the page reads them: an open
        // multi-line one runs to its closing line, none of its lines code
        // (else `> $$⏎>     x^2⏎> $$` drew "$$", a code box, "$$").
        var formulas = BodyFormulaReader(lines)
        var formulaCloses: Int?
        // The line after the open table's last line (`bodyTableEnd`,
        // `htmlDataTable`).
        var tableEnd: Int?
        var tableClosers = TableCloserSearch()
        // The tag of an open raw-text block (`<pre>`): no table opens in it,
        // as on the page (`ListNesting.lineIsRawText`).
        var rawTextTag: String?
        /// The open code block is over before line `end`: its trailing
        /// blank lines are no code (CommonMark).
        func endCode(before end: Int) {
            codeColumns = nil
            var back = end - 1
            while back >= 0, inside[back], MarkdownRenderer.isBlankLine(lines[back]) {
                inside[back] = false
                back -= 1
            }
        }
        for (index, line) in lines.enumerated() {
            if let columns = codeColumns {
                if MarkdownRenderer.isBlankLine(line) || indentColumns(line) >= columns {
                    inside[index] = true
                    continue
                }
                endCode(before: index)
            }
            if let closes = formulaCloses {
                if index >= closes { formulaCloses = nil }
                continue
            }
            if let end = tableEnd {
                if index < end { continue }
                tableEnd = nil
            }
            if let lastNeeded, index > lastNeeded { break }
            #if DEBUG
            quoteBodyFenceLinesReadForTesting += 1
            #endif
            if let open = fence {
                if closesFence(markerLine(line), open) {
                    // Its closing line, a bare one left of its item too (the
                    // top level's rule, `fenceEnds`).
                    inside[index] = true
                    fence = nil
                    continue
                }
                if !Self.isLeftOfItem(line, column: fenceColumn) {
                    inside[index] = true
                    continue
                }
                // Left of the text of the item the fence is in: the item is
                // over and so is its fence (CommonMark: no lazy line goes on
                // with a fence), as at the top level; the line is read as
                // any other.
                fence = nil
            }
            guard readsItems else {
                if let opening = fenceOpening(markerLine(line)) {
                    fence = opening
                    fenceColumn = 0
                    opens[index] = true
                }
                continue
            }
            if let opening = fenceOpening(line, containerColumn: items.contentColumn(owning: line)) {
                fence = opening
                fenceColumn = items.contentColumn(owning: line)
                opens[index] = true
                items.block(startingAt: line)
                continue
            }
            if mayHaveCode, let columns = items.indentedCodeColumns(line) {
                // Indented code: no rule, heading or list line in it.
                opens[index] = true
                indented[index] = columns
                codeColumns = columns
                items.block(startingAt: line)
                continue
            }
            // A `$$` line, after code (constraint 5): a formula is a block,
            // one of several lines is skipped to its closing line, and an
            // unclosed `$$` is paragraph text, under which an indented line
            // is no code — what the block loop does (`ListNesting.read`
            // would take any `$$` for a block, its closing line assumed).
            if let opening = formulas.opening(at: index) {
                switch opening {
                case .text:
                    items.text(line)
                case .singleLine:
                    items.block(startingAt: line)
                case .block(let closingLine, _):
                    items.block(startingAt: line)
                    formulaCloses = closingLine
                }
                continue
            }
            // A data table written in HTML (K45), a block as the page's
            // pre-pass reports one to its nesting: its lines are its own, a
            // cell four columns in no code.
            if lastTable != nil {
                if let tag = rawTextTag {
                    if closesRawText(line, tag: tag) { rawTextTag = nil }
                } else if let tag = rawTextOpener(line) {
                    rawTextTag = tag
                } else if leadsWithTableTag(line), items.contentColumn(owning: line) == 0,
                          tableClosers.closerFollows(in: lines, from: index),
                          let table = htmlDataTable(lines, at: index) {
                    items.block(startingAt: line)
                    htmlTables[index] = table
                    tableEnd = table.end
                    continue
                }
            }
            // A table (v1.18), after code and `$$` (constraint 5), as the
            // body reads it (`bodyTableEnd`, `MarkdownRenderer
            // .bodyTables`): a block on its header line, as the page's
            // pre-pass reports one to its nesting; its rows no lines of the
            // nesting. No paragraph is open after them, so a line four
            // columns in right below them is code, as on the page (it was
            // paragraph text, drawn with its leading white space).
            if index + 1 < lines.count, holdsTwoPipes(line), MarkdownRenderer.mayBeTableSeparator(lines[index + 1]),
               let end = Self.bodyTableEnd(lines, at: index) {
                items.block(startingAt: line)
                tableEnd = end
                continue
            }
            if rulesAsText,
               let text = MarkdownRenderer.indentedRuleAsText(line, containerColumn: items.contentColumn(owning: line)) {
                result[index] = text
            }
            items.read(result[index])
        }
        if codeColumns != nil { endCode(before: lines.count) }
        return (result, (opens, inside, indented), htmlTables)
    }

    /// Whether `line` starts with four columns of white space (a tab counts
    /// to the next multiple of four): a byte look at its first four bytes,
    /// asked of every line of a quote's body (indented code, 1.17). Not
    /// generic: a generic called from another file is not specialized in a
    /// build that compiles file by file (`containsRun`).
    static func startsFourColumnsIn(_ line: Substring) -> Bool {
        var column = 0
        for byte in line.utf8 {
            switch byte {
            case UInt8(ascii: " "): column += 1
            case UInt8(ascii: "\t"): column += 4 - column % 4
            default: return false
            }
            if column >= 4 { return true }
        }
        return false
    }

    /// Whether `line` may leave no paragraph open after it (a body line
    /// before a line four or more columns in): a block's line — a heading,
    /// a rule, a fence, an item's marker alone… — or an indented line that
    /// may be code itself. A byte look at its first character, so a body of
    /// prose with deep lazy lines is not read for code (`readingQuoteBody`).
    /// It must answer yes for EVERY line `ListNesting.read` takes as a block
    /// (`startsNoBlock` false): `$$` (display math), `>` (a quote nested in
    /// the body) and `[^` (a footnote definition) close the paragraph too —
    /// without them `>     a⏎> $$x$$⏎>     b` drew "b" as text after the
    /// formula, not as code. A yes too many costs a read, never a
    /// wrong answer; the pin reads every body whole and compares
    /// (`quoteBodyReadWholeForTesting`).
    private static func mayEndParagraph(_ line: String) -> Bool {
        guard let first = line.utf8.first(where: { $0 != UInt8(ascii: " ") && $0 != UInt8(ascii: "\t") }) else {
            return true
        }
        switch first {
        case UInt8(ascii: "#"), UInt8(ascii: "-"), UInt8(ascii: "*"), UInt8(ascii: "_"), UInt8(ascii: "="),
             UInt8(ascii: "`"), UInt8(ascii: "~"), UInt8(ascii: "+"), UInt8(ascii: "<"), UInt8(ascii: "|"),
             UInt8(ascii: "$"), UInt8(ascii: ">"), UInt8(ascii: "["),
             UInt8(ascii: "0")...UInt8(ascii: "9"):
            return true
        default:
            return indentColumns(line) >= 4
        }
    }

    /// A quote body's items (`ListNesting`), read only from its first line
    /// that may be an item: until then no item is open, so every line's
    /// container is the body (column 0), and all the nesting would know of
    /// the lines before is whether a paragraph is open — the last line's
    /// doing (text opens one, a blank line or a block closes it), so that
    /// line alone is read first. A body of plain text reads none. The
    /// answers are the nesting's own (constraint 21). Read by the body
    /// (`readingQuoteBody`) and by a quote group's tip (`QuoteTip`).
    struct QuoteBodyItems {
        private var nesting = QuoteBodyItems.bodyNesting()
        #if DEBUG
        private var reading = MarkdownBlockParser.quoteBodyReadWholeForTesting
        #else
        private var reading = false
        #endif
        private var last: (line: String, read: Reading)?
        /// What is known of `last` beyond its text (`LastLine`).
        private var lastLine = LastLine.settled

        /// A line before the body's first line that may be an item, as far
        /// as it was asked. Only a lone tag the nesting reads (`isLoneTag`)
        /// leaves it answering by what stood before it: it goes on with an
        /// open paragraph (`ListNesting.lazyLinesGoOn`, kind 7) and is a
        /// block where none is open. Every other line leaves the nesting
        /// answering the same whatever stood before it (no stand-in).
        ///
        /// Both questions — is the line a lone tag, is a paragraph open
        /// before it — are asked only where a later line needs the answer
        /// (the next line may be a lone tag too, an item turns the reading
        /// on, a line four columns in asks for code: `applyLast`,
        /// `indentedCodeColumns`), each at most once, and the answer is the
        /// one asking them at once gave. 1.18 asked both for every tag that
        /// mayBeLoneTag passed and used neither where text followed: a quote
        /// alternating tags and text (`> <br>⏎> _em_ text`, `> <span
        /// title="…">⏎> text`) read 1.5-7 % slower than 1.17.
        private enum LastLine {
            /// No lone tag: by its looks (`mayBeLoneTag`, told to `read`),
            /// or asked.
            case settled
            /// May be one, not asked yet.
            case unasked(before: Before)
            /// A lone tag.
            case loneTag(before: Before)
        }

        /// Whether a paragraph is open before a line that may be a lone tag.
        private enum Before {
            case known(Bool)
            /// As after `line` (nil: none), which is no lone tag, read alone
            /// (`paragraphOpen(after:)`). A run of lone tags carries what
            /// stood before its first: each leaves a paragraph as it found it.
            case after((line: String, read: Reading)?)
        }

        /// A quote body's nesting: its lazy lines go on with its paragraph,
        /// as the join reads them (`ListNesting.lazyLinesGoOn`).
        static func bodyNesting() -> ListNesting {
            var nesting = ListNesting()
            nesting.lazyLinesGoOn = true
            return nesting
        }

        /// How a line is told to the nesting.
        private enum Reading {
            /// `ListNesting.read(_:sourceLine:)`: the nesting decides.
            case read
            /// `ListNesting.block(startingAt:)`.
            case block
            /// `ListNesting.text(_:sourceLine:)`: paragraph text whatever its
            /// shape (an unclosed `$$`, `BodyFormulaReader`).
            case text
        }

        /// `ListNesting.contentColumn(owning:)`.
        func contentColumn(owning line: String) -> Int {
            reading ? nesting.contentColumn(owning: line) : 0
        }

        /// `ListNesting.openParagraphColumn`: the text column of the item
        /// whose paragraph is open, 0 for a paragraph of no item.
        var openParagraphColumn: Int { reading ? nesting.openParagraphColumn : 0 }

        /// `ListNesting.paragraphTakesItems`.
        var paragraphTakesItems: Bool { reading ? nesting.paragraphTakesItems : true }

        /// `ListNesting.read(_:sourceLine:)`.
        mutating func read(_ line: String) {
            take(line, .read)
        }

        /// `ListNesting.text(_:sourceLine:)`.
        mutating func text(_ line: String) {
            take(line, .text)
        }

        /// The columns the lines of an indented code block `line` opens
        /// take off — four past the content of the item the line reaches,
        /// no paragraph open (`ListNesting.indentedCodeColumns`, the
        /// document's rule) — nil when it opens none (1.17: a quote's and an
        /// alert's body). Before any line that may be an item (`reading`
        /// off) the line stands under no item, and the line before it
        /// (`last`) says whether a paragraph is open: asked of a copy that
        /// reads it, so the body is not read line by line from here on (a
        /// quote opened by an indented line and then 30 000 lines of prose
        /// cost its parse a fifth more).
        mutating func indentedCodeColumns(_ line: String) -> Int? {
            guard MarkdownBlockParser.indentColumns(line) >= 4, !MarkdownRenderer.isBlankLine(line) else { return nil }
            guard reading else {
                // Asked here, kept for the lines after (`LastLine`).
                _ = paragraphStandsBeforeLast()
                var probe = self
                probe.reading = true
                probe.applyLast()
                return probe.nesting.indentedCodeColumns(line)
            }
            return nesting.indentedCodeColumns(line)
        }

        /// `ListNesting.block(startingAt:)`.
        mutating func block(startingAt line: String) {
            take(line, .block)
        }

        private mutating func take(_ line: String, _ read: Reading) {
            if !reading {
                guard Self.mayBeItem(line) else {
                    if read == .read, Self.mayBeLoneTag(line) {
                        // After a lone tag, what stood before it; after any
                        // other line, that line.
                        if lastIsLoneTag(), case .loneTag(let before) = lastLine {
                            lastLine = .unasked(before: before)
                        } else {
                            lastLine = .unasked(before: .after(last))
                        }
                    } else {
                        lastLine = .settled
                    }
                    last = (line, read)
                    return
                }
                reading = true
                applyLast()
                last = nil
            }
            apply(line, read)
        }

        /// Before the first line that may be an item: `last` told to the
        /// nesting, after a paragraph when one stands before it
        /// (`paragraphStandsBeforeLast`; no item is open yet, so any text
        /// stands for it).
        private mutating func applyLast() {
            guard let last else { return }
            if paragraphStandsBeforeLast() { _ = nesting.text(Self.paragraphStandIn, sourceLine: 0) }
            apply(last.line, last.read)
        }

        /// Whether `last` is a lone tag with a paragraph open before it: the
        /// one case the nesting must be told what stood before it. Asked
        /// once (`LastLine`).
        private mutating func paragraphStandsBeforeLast() -> Bool {
            guard lastIsLoneTag(), case .loneTag(let before) = lastLine else { return false }
            switch before {
            case .known(let open):
                return open
            case .after(let line):
                let open = Self.paragraphOpen(after: line)
                lastLine = .loneTag(before: .known(open))
                return open
            }
        }

        /// Whether `last` is a lone tag (`isLoneTag`), asked once.
        private mutating func lastIsLoneTag() -> Bool {
            switch lastLine {
            case .settled:
                return false
            case .loneTag:
                return true
            case .unasked(let before):
                guard let last, Self.isLoneTag(last.line) else {
                    lastLine = .settled
                    return false
                }
                lastLine = .loneTag(before: before)
                return true
            }
        }

        /// Whether a paragraph is open after `line` (no lone tag; nil: no
        /// line) before the first line that may be an item, asked of a
        /// nesting that reads it alone — unless it was told to `read` and
        /// `mayEndParagraph` clears it: a line no block, item, blank or
        /// indented line can start like is paragraph text to the nesting
        /// (`ListNesting.read`), so it opens a paragraph or goes on with the
        /// one before it, and one is open after it either way. A quote
        /// alternating lone tags and text (`> <br>⏎> text`) asked a fresh
        /// nesting per text line (1.18).
        private static func paragraphOpen(after line: (line: String, read: Reading)?) -> Bool {
            guard let line else { return false }
            if line.read == .read, !MarkdownBlockParser.mayEndParagraph(line.line) { return true }
            var probe = QuoteBodyItems()
            probe.reading = true
            probe.apply(line.line, line.read)
            return probe.nesting.paragraphOpen
        }

        /// The text `applyLast` stands an open paragraph with.
        private static let paragraphStandIn = "text"

        /// Whether `line` starts with `<` after its spaces and tabs.
        private static func startsWithTag(_ line: String) -> Bool {
            line.utf8.first { $0 != UInt8(ascii: " ") && $0 != UInt8(ascii: "\t") } == UInt8(ascii: "<")
        }

        /// Whether `line` is a lone tag (HTML block kind 7: one complete tag
        /// alone on its line, `<span>`, `</pre>`, `<br>`), the one line
        /// `ListNesting.read` reads by whether a paragraph is open
        /// (`startsNoBlock`'s `underParagraph`: kind 7 cannot interrupt one).
        /// Asked ONCE of `startsLoneTag`, the reading behind
        /// `startsHTMLBlock`, never a tag rule of its own, after the byte
        /// looks (`mayBeLoneTag`): a line that starts with an autolink or a
        /// tag and goes on with text costs no reading. Asked only where a
        /// later line needs the answer (`LastLine`).
        private static func isLoneTag(_ line: String) -> Bool {
            guard mayBeLoneTag(line) else { return false }
            return MarkdownBlockParser.startsLoneTag(line, marker: MarkdownBlockParser.markerLine(line))
        }

        /// The byte looks of `isLoneTag`: `<` first and `>` last, "last"
        /// past the spaces and tabs at the end and at most ONE line
        /// terminator (VT, FF, CR, NEL, U+2028, U+2029; never LF, the lines
        /// are split at it) with spaces and tabs on either side. That passes
        /// every lone tag, and what the regular expression kind 7 was read
        /// with until 1.18 matched on any engine (an ICU `$` also matched
        /// before one final terminator). Kind 7 is one byte reading now
        /// (`HTMLBlockSyntax.isCompleteTag`), which takes no terminator after
        /// the tag on any system; a look wider than it only costs a reading,
        /// which then decides. Not private: the tests pin it without the
        /// reading.
        static func mayBeLoneTag(_ line: String) -> Bool {
            guard startsWithTag(line) else { return false }
            let scalars = line.unicodeScalars
            var end = scalars.endIndex
            var passedTerminator = false
            while end > scalars.startIndex {
                end = scalars.index(before: end)
                switch scalars[end].value {
                case 0x20, 0x09:
                    continue
                case 0x0B, 0x0C, 0x0D, 0x85, 0x2028, 0x2029:
                    guard !passedTerminator else { return false }
                    passedTerminator = true
                default:
                    return scalars[end] == ">"
                }
            }
            return false
        }

        private mutating func apply(_ line: String, _ read: Reading) {
            #if DEBUG
            MarkdownBlockParser.quoteBodyItemLinesReadForTesting += 1
            #endif
            switch read {
            case .read: nesting.read(line, sourceLine: 0)
            case .block: nesting.block(startingAt: line)
            case .text: _ = nesting.text(line, sourceLine: 0)
            }
        }

        /// Whether `line` may be an item line: after its spaces and tabs a
        /// bullet or a digit, the only starts `ListMarker.read` reads.
        static func mayBeItem(_ line: String) -> Bool {
            for byte in line.utf8 {
                switch byte {
                case UInt8(ascii: " "), UInt8(ascii: "\t"): continue
                case UInt8(ascii: "-"), UInt8(ascii: "*"), UInt8(ascii: "+"), UInt8(ascii: "0")...UInt8(ascii: "9"):
                    return true
                default:
                    return false
                }
            }
            return false
        }
    }

    #if DEBUG
    /// Tests: how many body lines the body's one reading read line by line
    /// (`readingQuoteBody`, behind `quoteBodyFences` and
    /// `indentedRulesAsText`): none for a body its byte scan clears of
    /// fences and that has no rule shape four or more columns in.
    static var quoteBodyFenceLinesReadForTesting = 0
    /// Tests: how many body lines a body's items were read for, line by line
    /// (`QuoteBodyItems`), in every reader of a quote's body.
    static var quoteBodyItemLinesReadForTesting = 0
    /// Tests: read every quote body whole — every line for code and rules,
    /// every line's items from the first — as before the bounds of 1.17
    /// (`readingQuoteBody`'s `lastNeeded`, `mayEndParagraph`,
    /// `QuoteBodyItems`'s first item line). The bounds promise the same
    /// answers; a pin compares the two readings over generated bodies.
    static var quoteBodyReadWholeForTesting = false
    #endif

    /// The column an HTML comment starting on `line` counts its indentation
    /// from: the content column of the item that owns the line, as its
    /// nesting decides it (`ListNesting.contentColumn(owning:)`, constraint
    /// 21). `marker` is `markerLine(line)`: a line that does not start with
    /// `<` starts no comment whatever the column, so it is not asked (the
    /// block loop and the pre-pass call this for every line).
    static func commentColumn(of line: String, marker: String, in nesting: ListNesting) -> Int {
        marker.hasPrefix("<") ? nesting.contentColumn(owning: line) : 0
    }

    /// CommonMark's blank line (`MarkdownRenderer.isBlankLine`): a line of
    /// no-break spaces is text, not a separator.
    private static func isBlank(_ line: String) -> Bool {
        MarkdownRenderer.isBlankLine(line)
    }

    /// No paragraph goes on into the next line from the text buffered so
    /// far: nothing is buffered, or it ends in a blank line or a rule (a
    /// `---` under text never gets here: the setext branch takes it).
    private static func noParagraphOpen(_ buffer: [(line: String, originalIndex: Int)]) -> Bool {
        guard let last = buffer.last else { return true }
        return isBlank(last.line) || MarkdownRenderer.isThematicBreak(last.line)
    }

    /// The paragraph line `index` is in ends with it (CommonMark, GFM): it
    /// is the last line, or the next line is blank or starts a block that
    /// may interrupt a paragraph — a fence or `$$`, an ATX heading, a quote,
    /// a rule, a bullet or an item numbered 1 with text
    /// (`canInterruptParagraph`), an HTML block of kinds 1-6, a table (row
    /// and separator). A setext underline makes the line a heading instead.
    private func paragraphEnds(after index: Int, in lines: [String], containerColumn: Int) -> Bool {
        guard index + 1 < lines.count else { return true }
        let next = lines[index + 1]
        if Self.isBlank(next) { return true }
        let marker = Self.markerLine(next)
        if SetextUnderline(next)?.underlines(ownerColumn: 0) == true {
            return false
        }
        if Self.fenceOpening(next, containerColumn: containerColumn) != nil || Self.startsMathBlock(marker)
            || marker.hasPrefix(">") { return true }
        if Self.atxHeading(next, contentColumn: containerColumn) != nil { return true }
        if MarkdownRenderer.isThematicBreak(next, containerColumn: containerColumn) { return true }
        if MarkdownRenderer.isListItem(next) { return MarkdownRenderer.canInterruptParagraph(next) }
        if Self.startsHTMLBlock(next, marker: marker, interruptingParagraph: true) { return true }
        return Self.pipeCount(next) >= 2 && index + 2 < lines.count && Self.isTableSeparator(lines[index + 2])
    }

    /// What `imageParagraph` found at a line.
    enum ImageParagraph {
        /// The paragraph is these pictures and nothing else; it ends before
        /// line `end`. `layout`: the layout tags of its HTML lines
        /// (`HTMLImageSyntax.Layout`, `beforeImage` counted over the whole
        /// paragraph): the block loop moves the page's alignment there.
        /// `pictureIds`: the `id`s of its `<img>` tags (`HTMLImageSyntax.Tag
        /// .id`, v1.18), targets of `#id` links on its one block.
        case images([RowImage], end: Int, layout: [HTMLImageSyntax.Layout], pictureIds: [String])
        /// It is not: no image paragraph starts before line `checkedUntil`.
        case notImages(checkedUntil: Int)
    }

    /// The paragraph starting at `start` (the caller knows one may start
    /// there) when it is made ONLY of images (`InlineSyntaxScanner
    /// .imageOnlyLine`): every line of it, up to where it ends
    /// (`paragraphEnds`), holds nothing else. GitHub (`gh api markdown`,
    /// 2026-11-11): such a paragraph is one `<p>` of inline pictures; a soft
    /// line break between them is a space, a hard one (two trailing spaces,
    /// a `\` at the end of a line) a `<br>`, and so is an inline `<br>`
    /// between pictures (`InlineSyntaxScanner.imageOnlyLine`); a `\`
    /// on the paragraph's LAST line is a literal backslash, i.e. text. A line of text, a setext
    /// underline (the paragraph is a heading then) or any line that goes on
    /// with the paragraph and is not images → `.notImages`.
    ///
    /// An HTML image line (`htmlImageLine`, the whitelist unchanged) counts
    /// as a line of images too, with each `<img>`'s width and same-line
    /// `<a href>`: GitHub draws `<a href><img></a> <a href><img></a>` on one
    /// line, such lines one under the other, and `![a](x)` over an `<img>`
    /// line as one `<p>` of inline pictures. Between two tags of one line:
    /// whitespace or `&nbsp;` = a space, touching = none, `<br>` = a line
    /// break (as GitHub draws them). A wrapper-only line (`<p align=
    /// "center">`, `<br>`) is not images: the paragraph keeps its pre-1.15
    /// shape. A paragraph that STARTS with a line CommonMark reads as an
    /// HTML block (`<img src="a">` alone, `<p …><img></p>`) takes no
    /// Markdown image line after it: GitHub shows that line as literal text
    /// inside the HTML block; QuickMD keeps its pre-1.15 picture blocks.
    /// `containerColumn`: where the content of the item the paragraph is in
    /// starts (0 outside lists): what a rule line under it is measured from
    /// (`paragraphEnds`).
    func imageParagraph(at start: Int, in lines: [String], references: [String: String],
                        containerColumn: Int = 0) -> ImageParagraph {
        var images: [RowImage] = []
        var layout: [HTMLImageSyntax.Layout] = []
        var pictureIds: [String] = []
        var lineBreakBefore = false
        var startsHTMLBlock = false
        // A row boundary (`</tr>`, `</table>`, …) came after the last picture:
        // the next cell is another row's (`continuesRow`).
        var rowEnded = false
        // Once the paragraph went on across a cell (`tookCell`), a line that
        // is no pictures (a cell of text below) ends it where it was last a
        // whole row of pictures (`rowEnd`: after a picture line or a line of
        // closing tags), instead of unmaking the row.
        var tookCell = false
        var rowEnd = (index: start, layoutCount: 0)
        // The paragraph starts with an HTML image line (`<td><img …>`, an
        // `<img` spread over lines): only such a paragraph goes on across a
        // cell — a Markdown picture's never does.
        var startsWithHTML = false
        // A cell was opened after the last picture (`<td>` on a wrapper line,
        // `…</td><td>` at a line's end): blank lines may follow before the
        // next cell's picture (`cellBridge`). `bridged`: the line at `index`
        // was reached across such lines — the paragraph goes on there.
        var cellOpened = false
        var bridged = false
        func notImages(_ index: Int) -> ImageParagraph {
            guard tookCell else { return .notImages(checkedUntil: index) }
            return .images(images, end: rowEnd.index, layout: Array(layout.prefix(rowEnd.layoutCount)),
                           pictureIds: pictureIds)
        }
        var index = start
        while index < lines.count {
            #if DEBUG
            Self.imageParagraphLineScans.add()
            #endif
            // A table row's next cell (`continuesRow`): the paragraph goes on
            // across the HTML block that cell's line starts.
            var cell: HTMLImageLine?
            let wasBridged = bridged
            bridged = false
            // A row boundary after the last picture (`…</td></tr></table>`)
            // ends the row whatever the next line is: a picture there (an
            // `<img>` line ends no paragraph) is drawn below the table, never
            // beside its last picture, and a text line under a one-line row
            // leaves the row whole. Where the paragraph ends anyway, this is
            // what the `else` branch below returns.
            if index > start, !wasBridged, rowEnded {
                return Self.endsWithBackslashBreak(lines[index - 1])
                    ? .notImages(checkedUntil: index)
                    : .images(images, end: index, layout: layout, pictureIds: pictureIds)
            }
            if index > start, !wasBridged, paragraphEnds(after: index - 1, in: lines, containerColumn: containerColumn) {
                if startsWithHTML, !rowEnded, let next = htmlImageLine(lines, at: index), next.continuesRow {
                    cell = next
                    tookCell = true
                } else if !rowEnded, let bridge = cellBridge(lines, from: index, cellOpened: cellOpened,
                                                             inCell: layout.contains { HTMLBlockSyntax.isCellTag($0.tag.name) },
                                                             references: references) {
                    // Blank lines and cell tags up to the next cell's picture
                    // (a Markdown one between blank lines, as READMEs write
                    // Markdown in a cell): the row goes on there.
                    for event in bridge.layout { layout.append(.init(tag: event.tag, beforeImage: images.count)) }
                    tookCell = true
                    bridged = true
                    lineBreakBefore = false
                    index = bridge.next
                    continue
                } else {
                    // A `\` hard break needs a line after it IN the paragraph.
                    return Self.endsWithBackslashBreak(lines[index - 1])
                        ? .notImages(checkedUntil: index) : .images(images, end: index, layout: layout, pictureIds: pictureIds)
                }
            }
            let line = lines[index]
            let backslash = Self.endsWithBackslashBreak(line)
            // Cells stand side by side: the next cell's picture follows
            // after a space, whatever broke the line in the cell before.
            if cell != nil { lineBreakBefore = false }
            if let html = cell, html.images.isEmpty {
                // A cell's wrapper line (`</td>`, `<td align="center">`) holds
                // no picture: its tags only.
                for event in html.layout {
                    layout.append(.init(tag: event.tag, beforeImage: images.count + event.beforeImage))
                }
                rowEnded = html.endsRow
                index = html.end
                if !html.layout.contains(where: { !$0.tag.isClosing }) { rowEnd = (index, layout.count) }
                if html.layout.contains(where: { !$0.tag.isClosing && HTMLBlockSyntax.isCellTag($0.tag.name) }) {
                    cellOpened = true
                }
                continue
            }
            guard let found = cell == nil ? InlineSyntaxScanner.imageOnlyLine(backslash ? line.dropLast() : line[...],
                                                                             references: references) : nil else {
                guard cell != nil || !backslash, let html = cell ?? htmlImageLine(lines, at: index),
                      !html.images.isEmpty else {
                    return notImages(index)
                }
                if index == start {
                    startsHTMLBlock = Self.startsHTMLBlock(line, marker: Self.markerLine(line))
                    startsWithHTML = true
                }
                rowEnded = html.endsRow
                cellOpened = html.layout.contains {
                    !$0.tag.isClosing && HTMLBlockSyntax.isCellTag($0.tag.name) && $0.beforeImage >= html.images.count
                }
                for event in html.layout {
                    layout.append(.init(tag: event.tag, beforeImage: images.count + event.beforeImage))
                }
                for (offset, tag) in html.images.enumerated() {
                    let separator: RowImage.Separator
                    if images.isEmpty {
                        separator = .none
                    } else if offset == 0 {
                        separator = lineBreakBefore ? .lineBreak : .space
                    } else {
                        separator = tag.breakBefore ? .lineBreak : (tag.spaceBefore ? .space : .none)
                    }
                    images.append(RowImage(url: tag.url, alt: tag.alt,
                                           link: tag.link.flatMap { MarkdownRenderer.linkURL(for: $0) },
                                           separator: separator, width: tag.width))
                    if let id = tag.id { pictureIds.append(id) }
                }
                lineBreakBefore = lines[html.end - 1].hasSuffix("  ") || html.endsWithBreak
                index = html.end
                rowEnd = (index, layout.count)
                continue
            }
            if startsHTMLBlock, !wasBridged { return notImages(index) }
            cellOpened = false
            for (offset, image) in found.images.enumerated() {
                let separator: RowImage.Separator
                if images.isEmpty {
                    separator = .none
                } else if offset == 0 {
                    separator = lineBreakBefore ? .lineBreak : .space
                } else {
                    separator = image.breakBefore ? .lineBreak : (image.spaceBefore ? .space : .none)
                }
                images.append(RowImage(url: image.url, alt: HTMLEntities.decode(image.alt),
                                       link: image.link.flatMap { MarkdownRenderer.linkURL(for: $0) },
                                       separator: separator))
            }
            lineBreakBefore = backslash || line.hasSuffix("  ") || found.endsWithBreak
            index += 1
            rowEnd = (index, layout.count)
        }
        return Self.endsWithBackslashBreak(lines[index - 1])
            ? .notImages(checkedUntil: index) : .images(images, end: index, layout: layout, pictureIds: pictureIds)
    }

    /// A cell of a row of pictures over their captions
    /// (`picturesOverCaptions`): its line (index in `lines`), its opening
    /// and closing tags, its picture and the caption's text after the
    /// `<br>` (nil: the cell is the picture alone).
    struct PictureOverCaption {
        let line: Int
        let open: HTMLBlockSyntax.LayoutTag
        let picture: HTMLImageSyntax.Tag
        let caption: String?
        let close: HTMLBlockSyntax.LayoutTag
        let endsInText: Bool
    }

    /// The cells of a table row written one per line from `start`, each a
    /// picture over its caption (1.18, O28) — the README's
    /// `<td align="center"><img src="light.png" width="400"><br><em>Light
    /// Mode</em></td>`: on each line one cell, opened and closed there,
    /// holding one HTML picture (linked or not), a `<br>` and the caption's
    /// inline text, or the picture alone. Two cells or more, one caption at
    /// least, on consecutive lines (at most `captionRowLineLimit`), and the
    /// row ends right under them (`</tr>`, `<tr>`, `</table>`, a table
    /// section's tag). The all-contributors cell is one too: its link
    /// opened before the picture closes in the caption (`<a href><img …/>
    /// <br /><sub><b>Ana</b></sub></a><br /><a href="#code">💻</a>`), the
    /// name under the avatar linked as the avatar is. Every caption fits
    /// its column (`captionFits`): a cell of long text keeps the layout
    /// lane's look, its picture over its text at the page's width.
    /// Anything else is nil and the lines are read as they always were: a
    /// caption holding a picture, text before the picture, a blank line
    /// between two cells, another tag on a cell's line. A Markdown picture
    /// in such a cell is no picture (GitHub reads no Markdown on an HTML
    /// block's line).
    static func picturesOverCaptions(at start: Int, in lines: [String]) -> [PictureOverCaption]? {
        guard mayHoldPicturesOverCaptions(at: start, in: lines) else { return nil }
        var cells: [PictureOverCaption] = []
        var index = start
        while index < lines.count, index < start + captionRowLineLimit {
            #if DEBUG
            Self.captionLineReads.add()
            #endif
            // A cell of the picture alone is a line of pictures, no
            // layout line (`<td><img …></td>`).
            if case .tags(let tags)? = HTMLImageSyntax.scan(lines[index].drop(while: { $0 == " " || $0 == "\t" })),
               tags.images.count == 1, let picture = tags.images.first, tags.layout.count == 2,
               case let (open, close) = (tags.layout[0], tags.layout[1]),
               open.beforeImage == 0, !open.tag.isClosing, HTMLBlockSyntax.isCellTag(open.tag.name),
               close.beforeImage == 1, close.tag.isClosing, close.tag.name == open.tag.name {
                cells.append(PictureOverCaption(line: index, open: open.tag, picture: picture, caption: nil,
                                                close: close.tag, endsInText: false))
                index += 1
                continue
            }
            guard let html = HTMLBlockSyntax.containerLine(in: lines, at: index), !html.opensComment,
                  html.end == index + 1, html.events.count == 3,
                  case .layout(let open) = html.events[0], !open.isClosing, HTMLBlockSyntax.isCellTag(open.name),
                  case .text(let text) = html.events[1],
                  case .layout(let close) = html.events[2], close.isClosing, close.name == open.name,
                  let (picture, caption) = pictureOverCaption(text), caption != nil else { break }
            cells.append(PictureOverCaption(line: index, open: open, picture: picture, caption: caption,
                                            close: close, endsInText: html.endsInText))
            index += 1
        }
        guard cells.count > 1, cells.contains(where: { $0.caption != nil }),
              cells.allSatisfy({ cell in cell.caption.map { captionFits($0, under: cell.picture) } ?? true }),
              index < lines.count,
              case .tags(let tags)? = HTMLImageSyntax.scan(lines[index].drop(while: { $0 == " " || $0 == "\t" })),
              tags.images.isEmpty, let first = tags.layout.first?.tag,
              ["tr", "table", "thead", "tbody", "tfoot"].contains(first.name) else { return nil }
        return cells
    }

    /// Whether the lines from `start` may be a row of pictures over their
    /// captions (`picturesOverCaptions`), asked of their bytes before a tag
    /// is read: two lines or more in a row with an `<img` each, and a `<br`
    /// after the `<img` on one of them. Every row the full reading takes
    /// passes; the rows of a table that is not one — a row of pictures
    /// alone, a row of text — stop here (read in full at every row, a
    /// table of text took 8 % more instructions to parse).
    static func mayHoldPicturesOverCaptions(at start: Int, in lines: [String]) -> Bool {
        /// The end of the first `<img` (any case) in `bytes` from `from`.
        func end(of tag: [UInt8], in bytes: String.UTF8View, from: String.Index) -> String.Index? {
            var index = from
            while let open = bytes[index...].firstIndex(of: UInt8(ascii: "<")) {
                var at = bytes.index(after: open)
                var matched = 0
                while matched < tag.count, at < bytes.endIndex, bytes[at] | 0x20 == tag[matched] {
                    matched += 1
                    at = bytes.index(after: at)
                }
                if matched == tag.count { return at }
                index = bytes.index(after: open)
            }
            return nil
        }
        let img = Array("img".utf8), br = Array("br".utf8)
        var index = start
        var broken = false
        while index < lines.count, index < start + captionRowLineLimit {
            let bytes = lines[index].utf8
            guard let picture = end(of: img, in: bytes, from: bytes.startIndex) else { break }
            if !broken, end(of: br, in: bytes, from: picture) != nil { broken = true }
            index += 1
        }
        return broken && index - start > 1
    }

    /// A cell's text read as a picture over its caption
    /// (`picturesOverCaptions`): one picture (`leadingPictures`), then —
    /// past a `<br>` — the caption's inline text, with no picture in it;
    /// or the picture alone (caption nil). Nil for anything else.
    static func pictureOverCaption(_ text: String) -> (picture: HTMLImageSyntax.Tag, caption: String?)? {
        guard text.first == "<" else { return nil }
        let (pictures, rest) = leadingPictures(text[...])
        guard pictures.count == 1, let picture = pictures.first else { return nil }
        if rest.isEmpty { return (picture, nil) }
        let body = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard body.hasSuffix(rest) else { return nil }
        // The tags the picture was read from: a `<br>` after its `<img`,
        // every link opened there closed there.
        let tags = String(decoding: body.utf8.prefix(body.utf8.count - rest.utf8.count), as: UTF8.self).lowercased()
        func count(_ tag: String) -> Int { tags.components(separatedBy: tag).count - 1 }
        guard let image = tags.range(of: "<img"), tags[image.upperBound...].contains("<br"),
              !rest.contains("!["), rest.range(of: "<img", options: .caseInsensitive) == nil else { return nil }
        let opened = count("<a ") + count("<a>") + count("<a\t") + count("<a\n")
        if opened == count("</a") { return (picture, rest) }
        // One link opened before the picture and closed in the caption
        // (the all-contributors cell: the avatar and the name are one
        // link): the picture split opens it again before the caption, so
        // the name is linked as the avatar is and no `</a>` is drawn raw.
        // One nothing closes stays refused (its opener would be text).
        let closes = rest.lowercased()
        guard opened == count("</a") + 1, closes.contains("</a>") || closes.contains("</a "),
              let pieces = HTMLImageSyntax.pictureSplit(body[...]), pieces.count == 2,
              case .pictures(let run) = pieces[0], run.count == 1, let linked = run.first,
              case .text(let caption) = pieces[1] else { return nil }
        return (linked, caption)
    }

    /// Whether `caption` (a cell's source text, `pictureOverCaption`) fits
    /// under `picture` in a captioned row: at most `captionLines` lines of
    /// its column, counted at 16 characters per
    /// `BlockLayout.ImageRow.captionMinimumWidth` (120 pt × zoom holds
    /// about 16 characters of body text). The column is the picture's
    /// `width` in points, at least that minimum; the minimum when the
    /// width is a percentage or none. Characters inside tags are not
    /// counted, a run of white space counts once. Read from the reader's
    /// seat: a label, a name and its emoji, a feature's line of a few words
    /// read side by side as a grid; a paragraph in a 120 pt column is a
    /// narrow ribbon of a word or two per line, worse than its text at the
    /// page's width under its picture (the layout lane's look).
    static func captionFits(_ caption: String, under picture: HTMLImageSyntax.Tag) -> Bool {
        let minimum = BlockLayout.ImageRow.captionMinimumWidth
        var column = minimum
        if case .points(let width)? = picture.width { column = max(width, minimum) }
        let limit = Int(column / minimum * 16) * captionLines
        var count = 0
        var inTag = false
        var spaced = true
        var characters = caption.makeIterator()
        var pending = characters.next()
        while let character = pending {
            pending = characters.next()
            if inTag {
                if character == ">" { inTag = false }
                continue
            }
            if character == "<", let next = pending, next.isLetter || next == "/" || next == "!" {
                inTag = true
                continue
            }
            if character.isWhitespace {
                if spaced { continue }
                spaced = true
            } else {
                spaced = false
            }
            count += 1
            if count > limit { return false }
        }
        return true
    }

    /// The most lines a caption of the one-cell form takes in its column
    /// (`captionFits`).
    static let captionLines = 4

    /// The most lines `captionRow` reads under a row of pictures: a row of
    /// four cells written `<td>⏎text⏎</td>`, a line each, with a blank
    /// line between every two, fits several times over. Bounded: a picture
    /// row costs at most this many line reads more.
    static let captionRowLineLimit = 64

    /// Whether the table row after a caption row (`captionRow`; `line` is
    /// the line that ended it: its own last line closing it with `</tr>`,
    /// or the next row's opener) holds a picture before any text: lines
    /// of tags only, at most `captionRowLineLimit`, until the first one
    /// with a picture (true) or with anything else (false). The ending
    /// line itself may be the caption row's text.
    static func pictureRowFollows(_ line: Int, in lines: [String]) -> Bool {
        if lines[line].range(of: "</table", options: .caseInsensitive) != nil { return false }
        var index = line
        while index < lines.count, index < line + captionRowLineLimit {
            defer { index += 1 }
            if MarkdownRenderer.isBlankLine(lines[index]) { continue }
            guard case .tags(let tags)? = HTMLImageSyntax.scan(lines[index].drop(while: { $0 == " " || $0 == "\t" })),
                  !tags.lineBreakOnly else {
                if index == line { continue }
                return false
            }
            if !tags.images.isEmpty { return true }
            if tags.layout.contains(where: { $0.tag.name == "table" }) { return false }
        }
        return false
    }

    /// Whether the row of the table right ABOVE the picture row starting
    /// at `start` is a row of text that is not a caption row already
    /// taken (`takenUntil`: the source line that ended the last caption
    /// row read, -1 for none): labels written above their pictures
    /// (`<tr><th>Before</th><th>After</th></tr>` then the pictures). When
    /// pictures follow the text row under them too (`pictureRowFollows`),
    /// that row is the NEXT pictures' labels, never captions (O28
    /// review); a title row over one picture row with captions under it
    /// keeps its captions. Read upwards from `start`, at most
    /// `captionRowLineLimit` lines, over blank lines and cell / row /
    /// section tags; false at the table's tag or a picture line.
    static func labelRowAbove(start: Int, in lines: [String], takenUntil: Int, lineMap: [Int]) -> Bool {
        var crossedRow = false
        var index = start - 1
        while index >= 0, index >= start - captionRowLineLimit {
            defer { index -= 1 }
            // At or above the last caption row read: nothing above is a label.
            if lineMap[index] <= takenUntil { return false }
            let line = lines[index]
            if MarkdownRenderer.isBlankLine(line) { continue }
            let first = line[...].drop(while: { $0 == " " || $0 == "\t" })
            var events: [HTMLBlockSyntax.LayoutTag] = []
            var holdsText = false
            if let scanned = HTMLImageSyntax.scan(first) {
                guard case .tags(let tags) = scanned else { return false }
                if !tags.images.isEmpty { return false }
                events = tags.layout.map(\.tag)
            } else if let html = HTMLBlockSyntax.containerLine(in: lines, at: index), html.end == index + 1 {
                for event in html.events {
                    switch event {
                    case .layout(let tag): events.append(tag)
                    case .text: holdsText = true
                    default: return false
                    }
                }
            } else {
                holdsText = true
            }
            // Upwards: a row tag is a row boundary crossed; the table's own
            // opener ends the look (a section's tag does not: a `<thead>`
            // row above the pictures is their labels too).
            for tag in events.reversed() {
                if tag.name == "table" { return false }
                if tag.name == "tr" { crossedRow = true }
            }
            if holdsText {
                // Text in the row above (or in this row before its first
                // picture, which the caller already refuses): labels unless
                // the last caption row read ends at or below it.
                return crossedRow && lineMap[index] > takenUntil
            }
        }
        return false
    }

    /// The row of captions under a table row of pictures (1.18, O28): from
    /// `end`, where the row of `pictures` pictures ended, the lines of the
    /// SAME table's next row, one cell per picture, text only — the
    /// README's `<tr>⏎<td align="center"><em>Light Mode</em></td>…</tr>`.
    /// Read ahead, taking nothing: the lane draws those lines as it always
    /// did, each cell's text a paragraph, and the parse's last step folds
    /// those paragraphs under the pictures (`foldingCaptions`), checking
    /// that they are exactly the cells read here. Between the two rows only
    /// blank lines and the tags that end one row and open the next (`</td>`,
    /// `</tr>`, `<tr>`, a table section's); the caption row ends at `</tr>`,
    /// the next `<tr>` or `</table>`. A cell holding a picture (`<img`,
    /// `![`), a `<div>`, `<p>` or `<center>`, a container line, a nested
    /// table, a cell of the picture row itself (no row boundary crossed),
    /// another count of cells than of pictures, a caption row with no text
    /// at all, one that does not end within `captionRowLineLimit` lines:
    /// nil, and the row and the cells' text stay as they were drawn.
    /// `cells`: per picture, the line (index in `lines`) its caption's text
    /// starts on, nil for an empty cell; `aligned`: per picture, whether its
    /// cell or the caption row says how to line it up (`align`, `left`
    /// too: a caption is centred only when nothing in its row says);
    /// `endLine`: the line holding the tag that ended the caption row.
    static func captionRow(after end: Int, in lines: [String], pictures: Int)
        -> (cells: [Int?], aligned: [Bool], endLine: Int)? {
        guard pictures > 1 else { return nil }
        var cells: [Int?] = []
        var aligned: [Bool] = []
        var rowAligned = false
        var cellOpen = false
        var crossedRow = false
        enum Step { case goOn, ended, refused }
        func take(_ tag: HTMLBlockSyntax.LayoutTag) -> Step {
            if HTMLBlockSyntax.isCellTag(tag.name) {
                if tag.isClosing {
                    cellOpen = false
                    return .goOn
                }
                guard crossedRow, cells.count < pictures else { return .refused }
                cells.append(nil)
                aligned.append(rowAligned || tag.alignment != nil)
                cellOpen = true
                return .goOn
            }
            switch tag.name {
            case "tr":
                if !cells.isEmpty { return .ended }
                crossedRow = true
                rowAligned = tag.alignment != nil
                return .goOn
            case "table":
                return tag.isClosing && !cells.isEmpty ? .ended : .refused
            case "thead", "tbody", "tfoot":
                return cells.isEmpty ? .goOn : .ended
            default:
                return .refused
            }
        }
        func text(_ text: Substring, at line: Int) -> Bool {
            guard cellOpen, !text.contains("!["), text.range(of: "<img", options: .caseInsensitive) == nil else {
                return false
            }
            if cells[cells.count - 1] == nil { cells[cells.count - 1] = line }
            return true
        }
        func ended(at line: Int) -> (cells: [Int?], aligned: [Bool], endLine: Int)? {
            cells.count == pictures && cells.contains(where: { $0 != nil }) ? (cells, aligned, line) : nil
        }
        var index = end
        while index < lines.count, index < end + captionRowLineLimit {
            #if DEBUG
            Self.captionLineReads.add()
            #endif
            defer { index += 1 }
            let line = lines[index]
            if MarkdownRenderer.isBlankLine(line) { continue }
            let first = line[...].drop(while: { $0 == " " || $0 == "\t" })
            if let scanned = HTMLImageSyntax.scan(first) {
                // A line of tags only: wrappers, never a picture.
                guard case .tags(let tags) = scanned, tags.images.isEmpty, !tags.lineBreakOnly,
                      !tags.layout.isEmpty else { return nil }
                for event in tags.layout {
                    switch take(event.tag) {
                    case .goOn: continue
                    case .ended: return ended(at: index)
                    case .refused: return nil
                    }
                }
                continue
            }
            if let html = HTMLBlockSyntax.containerLine(in: lines, at: index) {
                guard html.isLayoutLine else { return nil }
                for event in html.events {
                    switch event {
                    case .layout(let tag):
                        switch take(tag) {
                        case .goOn: continue
                        case .ended: return ended(at: index)
                        case .refused: return nil
                        }
                    case .text(let words):
                        guard text(words[...], at: index) else { return nil }
                    default:
                        return nil
                    }
                }
                continue
            }
            // Text with no tag to lead it: a cell's text on its own line —
            // never a list (an item's marker is no caption's word).
            guard !MarkdownRenderer.isListItem(String(first)), text(first, at: index) else { return nil }
        }
        return nil
    }

    /// The lines a table row of pictures goes on across between two cells'
    /// pictures (#68 T9, `imageParagraph`): from `index`, where the
    /// paragraph above ended, blank lines and lines of cell tags only
    /// (`</td>`, `<td align="center">`, `<th>`) — at most
    /// `htmlImageContinuationLimit` lines — then a line of pictures, HTML
    /// or Markdown (`<td>⏎⏎![b](b.png)⏎⏎</td>`: GitHub reads Markdown in a
    /// cell between blank lines). Nil unless a cell opener stands among
    /// them, was crossed after the last picture (`cellOpened`) or leads
    /// the HTML picture line (`<td><img …>` after a blank line); nil too
    /// unless the pictures so far stand in a cell — the run took a cell
    /// tag (`inCell`) or a cell's end tag comes before the opener — so a
    /// picture ABOVE a table never joins its first cell's; and nil when a
    /// row boundary (`</tr>`, `<tr>`, `</table>`) or any other tag comes
    /// first: such a picture is another row's, or no row's. `next`: the
    /// picture line. Asked only where an image paragraph ends: bounded.
    private func cellBridge(_ lines: [String], from index: Int, cellOpened: Bool, inCell: Bool,
                            references: [String: String]) -> (layout: [HTMLImageSyntax.Layout], next: Int)? {
        var layout: [HTMLImageSyntax.Layout] = []
        var opened = cellOpened
        var inCell = inCell
        var i = index
        while i < lines.count, i - index <= Self.htmlImageContinuationLimit {
            if Self.isBlank(lines[i]) { i += 1; continue }
            guard let html = htmlImageLine(lines, at: i), html.images.isEmpty else { break }
            guard html.leadsWithLayout, !html.lineBreakOnly,
                  html.layout.allSatisfy({ HTMLBlockSyntax.isCellTag($0.tag.name) }) else { return nil }
            for event in html.layout {
                layout.append(event)
                if event.tag.isClosing, !opened { inCell = true }
                if !event.tag.isClosing { opened = true }
            }
            i = html.end
        }
        guard inCell, i < lines.count, !Self.isBlank(lines[i]) else { return nil }
        if let html = htmlImageLine(lines, at: i), !html.images.isEmpty {
            // The picture line's own cell opener, before its first picture,
            // opens the next cell as well as one on a line above.
            guard opened || html.layout.contains(where: {
                !$0.tag.isClosing && HTMLBlockSyntax.isCellTag($0.tag.name) && $0.beforeImage == 0
            }) else { return nil }
            let newRow = html.layout.contains {
                HTMLBlockSyntax.isRowBoundaryTag($0.tag.name) && $0.beforeImage < html.images.count
            }
            return newRow ? nil : (layout, i)
        }
        guard opened, InlineSyntaxScanner.imageOnlyLine(lines[i][...], references: references) != nil else { return nil }
        return (layout, i)
    }

    #if DEBUG
    /// Lines `imageParagraph` has looked at, for the test that the parse
    /// scans each line of a failed run once (`imageParagraphSkip`).
    /// Counted PER THREAD: parses run off-main, several at once (in the test
    /// process too — a source-tint parse left queued by another test), and
    /// the test reads the count of its own parse only.
    static let imageParagraphLineScans = ScanCounter()
    /// Lines read ahead for a picture row's captions (`captionRow`,
    /// `picturesOverCaptions`; 1.18, O28), per thread as
    /// `imageParagraphLineScans`: a bounded number per row.
    static let captionLineReads = ScanCounter(key: "QuickMD.ScanCounter.captionLines")
    /// Lines the definitions pre-pass asked for a footnote or link
    /// definition (outside every fenced, `$$`, comment and indented code
    /// block), per thread as `imageParagraphLineScans`: a fence's lines are
    /// never asked.
    static let definitionLineScans = ScanCounter(key: "QuickMD.ScanCounter.definitions")
    /// Records of the pre-pass's fences the block loop read (`fences`), per
    /// thread as the others: one per fence, however long the fence (a
    /// search per code line cost a long fence 8-11 %).
    static let fenceRecordReads = ScanCounter(key: "QuickMD.ScanCounter.fenceRecords")
    /// Lines a definition list's scans read (`scanDefinitionList`,
    /// `scanTermHead`, both passes) and the definitions pre-pass reads as a
    /// list's lines (`DefinitionListReader`): linear in the document (else
    /// a glossary with a note per entry re-read the rest of the run
    /// once per entry).
    static let definitionListReads = ScanCounter(key: "QuickMD.ScanCounter.definitionLists")
    /// Readings of a line's HTML block start past its `<`
    /// (`startsHTMLBlock`), per thread as `imageParagraphLineScans`: a
    /// quote's lone-tag question (`QuoteBodyItems`) reads a line once.
    /// A `ThreadCounter`, not a `ScanCounter`: it is added to several times
    /// per line that starts with `<`.
    static let htmlBlockStartReads = ThreadCounter()

    final class ScanCounter: Sendable {
        private let key: String
        init(key: String = "QuickMD.ScanCounter") { self.key = key }
        func add() { Thread.current.threadDictionary[key] = count + 1 }
        var count: Int { Thread.current.threadDictionary[key] as? Int ?? 0 }
    }

    /// A per-thread count as `ScanCounter`'s, kept in a pthread key instead
    /// of the thread dictionary: for a counter on a path taken several
    /// times per line (`htmlBlockStartReads`: the block loop, the list
    /// nesting and a quote's items each ask a `<` line), where the
    /// dictionary's get and set — about 350 ns per add — made a Debug
    /// build's quote of 4 000 lone tags and text lines parse 14-25 %
    /// slower than 1.17's for the counting alone. The count is the key's
    /// value itself (no allocation, nothing to free when the thread ends).
    final class ThreadCounter: Sendable {
        private let key: pthread_key_t
        init() {
            var key = pthread_key_t()
            pthread_key_create(&key, nil)
            self.key = key
        }
        func add() { pthread_setspecific(key, UnsafeRawPointer(bitPattern: count + 1)) }
        func add(_ amount: Int) { pthread_setspecific(key, UnsafeRawPointer(bitPattern: count + amount)) }
        var count: Int { Int(bitPattern: pthread_getspecific(key)) }
    }

    /// The open list items of the definitions pre-pass's `ListNesting` and
    /// of the block loop's at every source line (constraint 21: the two
    /// read the lines alike, and the pre-pass's decides where an item's
    /// fence ends, `fences`): the items open BEFORE the line is read —
    /// for a line a block took with its first one (a table's rows, a
    /// quote's lazy line), after that block was told. Recorded only inside
    /// `tracingNesting`, on its thread, by the outermost parse (the second
    /// pass of `parse(_:notCounting:)` reads the lines alike).
    final class NestingTrace {
        fileprivate(set) var prePass: [Int: [ListNesting.Owner]] = [:]
        fileprivate(set) var loop: [Int: [ListNesting.Owner]] = [:]
        /// The quote group each line of a quote's body is read into: the
        /// pre-pass's (`DefinitionPlacement.quoteLine`) and the block loop's
        /// (one number per group its quote branch reads). The numbers are
        /// each pass's own: two lines both passes read are compared as "in
        /// the same group or not" (a definition the pre-pass took out ended
        /// its quote and the block loop went on with it).
        fileprivate(set) var prePassQuoteGroups: [Int: Int] = [:]
        fileprivate(set) var loopQuoteGroups: [Int: Int] = [:]
    }

    /// Runs `body` with the nesting traced on this thread.
    static func tracingNesting(_ body: () -> Void) -> NestingTrace {
        let trace = NestingTrace()
        setActiveNestingTrace(trace)
        defer { setActiveNestingTrace(nil) }
        body()
        return trace
    }

    fileprivate static var activeNestingTrace: NestingTrace? {
        Thread.current.threadDictionary[nestingTraceKey] as? NestingTrace
    }

    private static func setActiveNestingTrace(_ trace: NestingTrace?) {
        Thread.current.threadDictionary[nestingTraceKey] = trace
    }

    private static let nestingTraceKey = "QuickMD.NestingTrace"
    #endif

    /// A line ending in ONE backslash (CommonMark's hard line break when a
    /// paragraph line follows; `\\` is an escaped backslash).
    private static func endsWithBackslashBreak(_ line: String) -> Bool {
        line.hasSuffix("\\") && !line.hasSuffix("\\\\")
    }

    /// Can this line be a definition-list TERM? Non-blank, not a definition
    /// line, and not the start of any other block this parser recognises
    /// (heading, list item, table row, fence, quote, image — Markdown or
    /// HTML `<img>`/wrapper line —, `$$`, rule).
    ///
    /// It is also the test for a definition's lazy continuation lines: a
    /// continuation is exactly "a line that could have been a term", which is
    /// why one predicate serves both. `references` are the document's link
    /// definitions: a shortcut-reference image line (`![logo]`) is an image
    /// block, so it must not be a term either. `itemColumn`: the content
    /// column of the item the definition list is in (`definitionText`).
    private func isTermCandidate(_ line: String, references: [String: String], itemColumn: Int = 0) -> Bool {
        let trimmed = Self.markerLine(line)
        guard !Self.isBlank(line), Self.definitionText(of: line, itemColumn: { itemColumn }) == nil else { return false }

        // Fences, quotes, display math
        if trimmed.hasPrefix("```") || trimmed.hasPrefix("~~~") { return false }
        if trimmed.hasPrefix(">") || Self.startsMathBlock(trimmed) { return false }

        // List items — bullets (task items included, they start `- [ ]`),
        // ordered, empty ones too: the one marker reader.
        if ListMarker.read(line) != nil { return false }

        // Table rows (the table branch needs a separator to fire, but a pipe row
        // is still a table row, not a term) and separators
        if Self.pipeCount(line) >= 2 { return false }
        if Self.isTableSeparator(trimmed) { return false }

        // Rules and setext underlines
        if MarkdownRenderer.isRuleRun(trimmed) { return false }
        if SetextUnderline(trimmed)?.level == 1 { return false }

        // ATX headings and standalone image lines — the SAME predicate the
        // block loop uses, so a line is never both an image and a term.
        if Self.atxHeading(line, contentColumn: itemColumn) != nil { return false }
        if InlineSyntaxScanner.standaloneImages(in: line[...], references: references) != nil { return false }
        // Single-line HTML image / wrapper lines (the multi-line `<img` form
        // needs the following lines — `isTermCandidate(in:at:)`).
        if case .tags? = HTMLImageSyntax.scan(line[...]) { return false }

        return true
    }

    /// `isTermCandidate` for a line in context: also false when the line
    /// opens a multi-line `<img` tag the block loop would assemble into an
    /// image — the same `htmlImageLine` test, so the forward scans of a
    /// definition list never swallow a tag the block loop shows as a picture.
    /// (Buffered lines need no context: a line only lands in the text buffer
    /// after `htmlImageLine` already said no.)
    private func isTermCandidate<Lines: RandomAccessCollection>(in lines: Lines, at index: Int,
                                                                references: [String: String], itemColumn: Int = 0)
        -> Bool where Lines.Element == String, Lines.Index == Int {
        isTermCandidate(lines[index], references: references, itemColumn: itemColumn)
            && htmlImageLine(lines, at: index) == nil
    }

    // MARK: - HTML image lines (T-C)

    /// A single-line wrapper-only HTML line (`<p align="center">`, `</p>`,
    /// `<br>`, …) — the lines the block loop skips without a block. Nil when
    /// the line is anything else; otherwise whether it is `<br>`-only.
    private static func wrapperOnlyLine(_ line: String) -> Bool? {
        guard case .tags(let tags)? = HTMLImageSyntax.scan(line[...]), tags.images.isEmpty else { return nil }
        return tags.lineBreakOnly
    }

    /// Whether the block loop's HTML branches take `lines[index]` whole — a
    /// container line (`HTMLBlockSyntax.startsContainerTagLine`: `<details>`,
    /// `<summary>X</summary>`; not a layout line with text nor an `<hr>`
    /// line, whose HTML block goes on below them) or an HTML image line (`HTMLImageSyntax`:
    /// `<img>` tags, layout wrappers such as `<div>`, `</div>`, `<p
    /// align="center">`, `<a href>`, and `<br>` tags) — so it is never the
    /// paragraph text a Setext underline right after it would underline: the
    /// loop reads an underline only on the text line it peeks from, and a
    /// line these branches take is none (`text⏎<br>⏎===` is "text", a break
    /// and "===", `text⏎</div>⏎---` a paragraph and a rule). A quote's or an
    /// alert's body asks it of the line over an underline
    /// (`MarkdownRenderer.joinSoftBreaksIndexed`: its join keeps
    /// such a line in the paragraph, and `> text⏎> <br>⏎> ===` was the heading
    /// "text <br>", `> <br>⏎> ===` an empty one).
    static func takesHTMLLine(_ lines: [String], at index: Int) -> Bool {
        let line = lines[index]
        // Every such line starts with a tag; a line without `<` is read for
        // nothing (each line over an underline is asked).
        guard line.utf8.contains(UInt8(ascii: "<")) else { return false }
        if case .tags? = HTMLImageSyntax.scan(line[...]) { return true }
        return HTMLBlockSyntax.startsContainerTagLine(line[...])
    }

    /// Whether `line` is an `<a href>` opener among wrapper tags alone
    /// (`HTMLImageSyntax`: no picture, an `<a href>` left open at its end).
    /// The image path takes such a line whole unless text stands between it
    /// and its `</a>` (`htmlImageLine`); asked where a line has passed the
    /// image path, it is one that path refused, handed to the paragraph
    /// with that text: the underline readers read the paragraph as the
    /// HTML block's text it is (`ListNesting.text(_:sourceLine:opensHTMLText:)`,
    /// review F2), in both passes. A line not starting with `<` is
    /// rejected at its first character.
    static func opensLinkAlone(_ line: String) -> Bool {
        guard case .tags(let tags)? = HTMLImageSyntax.scan(line[...]) else { return false }
        return tags.opensLink && tags.images.isEmpty
    }

    /// A run of lines of nothing but `<br>` tags (`HTMLBlockSyntax
    /// .lineBreakCount`) starting at `index` that stands ALONE: a blank line
    /// or the document's edge (its first line after the front matter, its
    /// end) right before it and right after it, in the original lines. GitHub
    /// draws one line of space per tag there (`<br>` alone is an HTML block,
    /// `<br><br>` a paragraph of two breaks), so it is ONE paragraph of that
    /// many empty lines. Its tag count and the first line after it; nil
    /// when it does not stand alone (a `<br>` line under a picture line is
    /// the pictures' paragraph's, GitHub's one `<p>`). `sourceLine`: the
    /// original line of `lines[k]` (the block loop's `lineMap`; the
    /// definitions pre-pass reads the original lines themselves). A quote's
    /// or an alert's body asks it too, about its own lines
    /// (`MarkdownRenderer.standingLineBreaks`): ONE decision, on the raw
    /// lines — a body's shown lines lose what draws nothing (an empty `$$$$`),
    /// which made a tag beside it stand alone there.
    static func standingLineBreaks(_ lines: [String], at index: Int, sourceLine: (Int) -> Int,
                                   allLines: [String], firstContentLine: Int) -> (breaks: Int, end: Int)? {
        let before = sourceLine(index) - 1
        guard before < firstContentLine || isBlank(allLines[before]) else { return nil }
        var breaks = 0
        var end = index
        while end < lines.count, let count = HTMLBlockSyntax.lineBreakCount(lines[end][...]) {
            breaks += count
            end += 1
        }
        guard breaks > 0 else { return nil }
        let after = sourceLine(end - 1) + 1
        guard after >= allLines.count || isBlank(allLines[after]) else { return nil }
        return (breaks, end)
    }

    /// How many lines AFTER an unterminated `<img` line may complete the tag,
    /// and how far an `<a href>` line's `</a>` is looked for (and back).
    private static let htmlImageContinuationLimit = 10

    /// An HTML image line as `htmlImageLine` reads it.
    struct HTMLImageLine {
        /// Its `<img>` tags: EMPTY for a wrapper-only line.
        let images: [HTMLImageSyntax.Tag]
        let lineBreakOnly: Bool
        let endsWithBreak: Bool
        /// Its layout tags (`HTMLImageSyntax.Layout`): the block loop moves
        /// the page's alignment there (`LayoutStack`).
        let layout: HTMLImageSyntax.LayoutList
        /// Its first tag is a layout tag (`HTMLImageSyntax.Tags.leadsWithLayout`).
        let leadsWithLayout: Bool
        /// The first line after it.
        let end: Int

        init(_ tags: HTMLImageSyntax.Tags, end: Int, lineBreakOnly: Bool? = nil) {
            images = tags.images
            self.lineBreakOnly = lineBreakOnly ?? tags.lineBreakOnly
            endsWithBreak = tags.endsWithBreak
            layout = tags.layout
            leadsWithLayout = tags.leadsWithLayout
            self.end = end
        }

        /// It goes on a table row's pictures (#68 T9, `imageParagraph`):
        /// led by a cell tag (`<td>`, `</td>`, `<th …>`), and no row
        /// boundary (`HTMLBlockSyntax.isRowBoundaryTag`) stands before one
        /// of its pictures — `</td></tr><tr><td><img>` starts another row.
        var continuesRow: Bool {
            guard leadsWithLayout, let first = layout.first, HTMLBlockSyntax.isCellTag(first.tag.name) else {
                return false
            }
            return !layout.contains { HTMLBlockSyntax.isRowBoundaryTag($0.tag.name) && $0.beforeImage < images.count }
        }

        /// A row boundary stands after its last picture (`</td></tr>`): no
        /// cell below goes on this row.
        var endsRow: Bool {
            layout.contains { HTMLBlockSyntax.isRowBoundaryTag($0.tag.name) && $0.beforeImage >= images.count }
        }
    }

    /// The HTML image line starting at `index` (see `HTMLImageSyntax`): its
    /// `<img>` tags (EMPTY for a wrapper-only line), its layout tags and the
    /// index of the first line after it. When the line ends inside an
    /// `<img` tag, following lines are joined until the tag closes — at most
    /// `htmlImageContinuationLimit` of them, and never across a blank line;
    /// if it does not close, nil, and every one of those lines is ordinary
    /// text again.
    ///
    /// An `<a href>` left open at the end of such a line (#68 T3, the
    /// "markdownify" header: `<a href="…">⏎  <img src="…">⏎</a>`) takes the
    /// lines below up to its `</a>` in the same HTML block (no blank line,
    /// at most `htmlImageContinuationLimit`): when they are all such lines,
    /// they are ONE line, scanned joined, so its pictures carry the link
    /// (GitHub draws exactly that: `gh api markdown`, 2026-12-15). When
    /// there is text among them, the `<a href>` line and its `</a>` line
    /// are no image lines (nil): they join the paragraph, and the inline
    /// pass links the text between them. Without an `</a>` in reach the
    /// line reads as before (the link is not carried). A pure function of
    /// `lines` and `index`, as both passes and every look-ahead ask it.
    private func htmlImageLine<Lines: RandomAccessCollection>(_ lines: Lines, at index: Int) -> HTMLImageLine?
        where Lines.Element == String, Lines.Index == Int {
        switch HTMLImageSyntax.scan(lines[index][...]) {
        case nil:
            return nil
        case .tags(let tags)?:
            if tags.opensLink, let content = Self.linkContent(lines, after: index) {
                if content.allTags, case .tags(let all)? = HTMLImageSyntax.scan(
                    lines[index...content.closer].joined(separator: "\n")[...]) {
                    return HTMLImageLine(all, end: content.closer + 1, lineBreakOnly: false)
                }
                // Text inside: a wrapper-only `<a href>` line is that
                // paragraph's first line (a line of pictures stays one) —
                // unless a Markdown picture line is among it: then the
                // wrapper lines are taken as at the base (review M1).
                if !content.allTags, tags.images.isEmpty, !content.holdsPictures { return nil }
            }
            if tags.closesLinkAbove, tags.images.isEmpty, Self.linkTextAbove(lines, before: index) { return nil }
            return HTMLImageLine(tags, end: index + 1)
        case .unterminatedImage?:
            var joined = lines[index]
            var end = index + 1
            let limit = min(lines.endIndex, end + Self.htmlImageContinuationLimit)
            while end < limit {
                let next = lines[end]
                if Self.isBlank(next) { return nil }
                joined += "\n" + next
                end += 1
                // No `>` on this line → the tag cannot have closed; skip the
                // re-scan (keeps a long unterminated tag from being scanned
                // once per line).
                guard next.utf8.contains(UInt8(ascii: ">")) else { continue }
                switch HTMLImageSyntax.scan(joined[...]) {
                case .tags(let tags)?: return HTMLImageLine(tags, end: end, lineBreakOnly: false)
                case .unterminatedImage?: continue   // the `>` was inside a quoted value
                case nil: return nil
                }
            }
            return nil
        }
    }

    /// The lines under an `<a href>` left open at the end of the image line
    /// `lines[index]`, up to its `</a>` (`htmlImageLine`): the closer's
    /// line, and whether every line from there up is an image line too — an
    /// `<img>` whose attributes run over several lines (`<img src="b.svg"⏎
    /// alt="B">`) is one, joined as `htmlImageLine` joins it. A line of
    /// Markdown pictures (`![m](a.png)`, `[![m](a.png)](v)`, `![m][r]`:
    /// `InlineSyntaxScanner.isPictureShapedLine`) is no text either: the
    /// joined scan cannot read it, so the `<a href>` and `</a>` lines stay
    /// the wrapper lines they were before #68 T3 and the picture is drawn as
    /// it was, without the link (review F4; carrying it would need the image
    /// path to read Markdown inside HTML). `holdsPictures`: such a line is
    /// among the lines — then the wrappers stay wrapper lines even with text
    /// beside the pictures (`<a href>⏎![m](a.png)⏎text⏎</a>` is the
    /// picture and "text", as at the base and in 1.17; review M1). A
    /// reference picture is told by its SHAPE, whatever the document
    /// defines: both passes ask, and the pre-pass has only the definitions
    /// above the line; the image path reads it with the document's
    /// definitions (an undefined one is the text it was at the base). Nil
    /// when no `</a>` closes it within `htmlImageContinuationLimit` lines of
    /// the same HTML block (a blank line ends it).
    private static func linkContent<Lines: RandomAccessCollection>(_ lines: Lines, after index: Int)
        -> (closer: Int, allTags: Bool, holdsPictures: Bool)? where Lines.Element == String, Lines.Index == Int {
        var allTags = true
        var holdsPictures = false
        var openImage: String?
        var next = index + 1
        let limit = min(lines.endIndex, next + htmlImageContinuationLimit)
        while next < limit {
            let line = lines[next]
            if isBlank(line) { return nil }
            next += 1
            let text: String
            if let open = openImage {
                text = open + "\n" + line
                // No `>` on this line: the tag cannot have closed (no re-scan).
                guard line.utf8.contains(UInt8(ascii: ">")) else {
                    openImage = text
                    continue
                }
                openImage = nil
            } else {
                text = line
            }
            switch HTMLImageSyntax.scan(text[...]) {
            case .tags(let tags)?:
                if tags.closesLinkAbove { return (next - 1, allTags, holdsPictures) }
                // Another `<a href>` opens before this one closed: not this
                // link's content any more.
                if tags.opensLink { return nil }
            case .unterminatedImage?:
                openImage = text
            case nil:
                if InlineSyntaxScanner.isPictureShapedLine(line[...]) {
                    holdsPictures = true
                } else {
                    allTags = false
                }
            }
        }
        return nil
    }

    /// Whether the `</a>` line `lines[index]` closes an `<a href>` line
    /// above with text between them (`linkContent` from that line: not all
    /// image lines, and no Markdown picture line among them): then it is
    /// that paragraph's text, as its opener is.
    private static func linkTextAbove<Lines: RandomAccessCollection>(_ lines: Lines, before index: Int) -> Bool
        where Lines.Element == String, Lines.Index == Int {
        var previous = index - 1
        let limit = max(lines.startIndex, index - htmlImageContinuationLimit)
        while previous >= limit {
            let line = lines[previous]
            if isBlank(line) { return false }
            if case .tags(let tags)? = HTMLImageSyntax.scan(line[...]) {
                if tags.opensLink {
                    guard tags.images.isEmpty, let content = linkContent(lines, after: previous) else { return false }
                    return content.closer == index && !content.allTags && !content.holdsPictures
                }
                if tags.closesLinkAbove { return false }
            }
            previous -= 1
        }
        return false
    }

    /// The trailing lines of the text buffer that are the TERM(s) of the
    /// definition list starting at the `: definition` line we just reached:
    /// 1…N consecutive candidate lines, optionally followed by ONE blank line.
    ///
    /// Returns nil when the buffer does not end in a term run (no term ⇒ the
    /// `:` line is just paragraph text). Several terms sharing one definition is
    /// PHP Markdown Extra behaviour, so the run is taken greedily — a prose line
    /// directly above a term, with no blank line between them, becomes a term
    /// too, exactly as it does there. `itemColumn`: the content column of the
    /// item the definition line is in (`definitionText`).
    private func trailingTermRun(in buffer: [(line: String, originalIndex: Int)], references: [String: String],
                                 itemColumn: Int = 0) -> (terms: [String], bufferStart: Int)? {
        var end = buffer.count
        // At most ONE blank line may sit between the terms and the definition;
        // two means the term is too far away to be one.
        if end > 0, Self.isBlank(buffer[end - 1].line) { end -= 1 }

        var start = end
        while start > 0, isTermCandidate(buffer[start - 1].line, references: references, itemColumn: itemColumn) {
            start -= 1
        }
        guard start < end else { return nil }

        return (buffer[start..<end].map { $0.line.trimmingCharacters(in: .whitespaces) }, start)
    }

    /// A term run plus the definition line that makes it one, scanned FORWARD —
    /// used for the second and later groups of a list already in progress.
    private struct DefinitionHead {
        let terms: [String]
        let firstDefinition: String
        /// Index of the line after the `: definition` line.
        let next: Int
    }

    private func scanTermHead<Lines: RandomAccessCollection>(_ lines: Lines, from start: Int,
                                                             references: [String: String], itemColumn: Int = 0)
        -> DefinitionHead? where Lines.Element == String, Lines.Index == Int {
        let end = lines.endIndex
        var terms: [String] = []
        var index = start
        // Wrapper-only lines are skipped as the block loop skips them (it
        // never buffers them, so `trailingTermRun` never sees one either).
        while index < end {
            if Self.wrapperOnlyLine(lines[index]) != nil { index += 1; continue }
            #if DEBUG
            Self.definitionListReads.add()
            #endif
            guard isTermCandidate(in: lines, at: index, references: references, itemColumn: itemColumn) else { break }
            terms.append(lines[index].trimmingCharacters(in: .whitespaces))
            index += 1
        }
        guard !terms.isEmpty, index < end else { return nil }
        if Self.isBlank(lines[index]) { index += 1 }   // one blank line is allowed
        while index < end, Self.wrapperOnlyLine(lines[index]) != nil { index += 1 }
        guard index < end,
              let text = Self.definitionText(of: lines[index], itemColumn: { itemColumn }) else { return nil }
        return DefinitionHead(terms: terms, firstDefinition: text, next: index + 1)
    }

    /// Walks a definition list whose first group's terms and first definition are
    /// already known, from `start` — the line AFTER that `: definition` line.
    /// Returns the groups and the first line index that is NOT part of the list.
    /// `itemColumn`: the content column of the list item the list starts in
    /// (0: none). After a blank line a further definition or group must be
    /// indented to it to stay in the list — one at the margin is not the
    /// item's (`ListNesting`) and starts a list of its own, so the item's
    /// list, drawn at the item's text, never takes it along. Every `: ` of
    /// the list counts from it (`definitionText`).
    /// `lines`: the block loop's lines; for the definitions pre-pass the
    /// lines the loop will get (`DefinitionListLines`: a line that pass
    /// takes out is not there, a footnote's blank is), so both read a list
    /// over the same lines. `definitions`: what the
    /// renderer drawing the list reads as one unit, which decides where a
    /// definition's line ends inside a code span (`unfoldingLineBreaksInCode`).
    private func scanDefinitionList<Lines: RandomAccessCollection>(
        _ lines: Lines, terms firstTerms: [String], firstDefinition: String, from start: Int,
        references: [String: String], definitions inlineDefinitions: InlineDrawnWalk.Definitions, itemColumn: Int = 0
    ) -> (groups: [MarkdownRenderer.DefinitionGroup], end: Int) where Lines.Element == String, Lines.Index == Int {
        let end = lines.endIndex
        var groups: [MarkdownRenderer.DefinitionGroup] = []
        var terms = firstTerms
        var definitions: [String] = []
        // Lines of the definition under construction — its `: ` text plus any
        // lazy continuation lines. The renderer joins them like a paragraph.
        var current: [String] = [firstDefinition]
        // Each line of `current` with `<br>` lines folded into it, by
        // position (`LineBreakFold`, `unfoldingLineBreaksInCode`).
        var folds: [Int: LineBreakFold] = [:]
        var index = start

        func closeDefinition() {
            Self.unfoldingLineBreaksInCode(&current, folds: folds, definitions: inlineDefinitions)
            definitions.append(current.joined(separator: "\n"))
            current = []
            folds = [:]
        }
        func closeGroup() {
            closeDefinition()
            groups.append(MarkdownRenderer.DefinitionGroup(terms: terms, definitions: definitions))
            definitions = []
        }

        while index < end {
            #if DEBUG
            Self.definitionListReads.add()
            #endif
            let line = lines[index]

            // A further definition of the same terms (tight list)
            if let text = Self.definitionText(of: line, itemColumn: { itemColumn }) {
                closeDefinition()
                current = [text]
                index += 1
                continue
            }

            if Self.isBlank(line) {
                // The blank ends the definition. One blank + `: ` is a further
                // (loose) definition of the same terms; one blank + a term run
                // that has its own definition is a new group in this SAME block;
                // anything else ends the list, blank line left behind. Inside
                // an item, so does a line that leaves it (`itemColumn`).
                if itemColumn > 0, index + 1 < end, !Self.isBlank(lines[index + 1]),
                   Self.indentColumns(lines[index + 1]) < itemColumn {
                    break
                }
                if index + 1 < end,
                   let text = Self.definitionText(of: lines[index + 1], itemColumn: { itemColumn }) {
                    closeDefinition()
                    current = [text]
                    index += 2
                    continue
                }
                if let head = scanTermHead(lines, from: index + 1, references: references, itemColumn: itemColumn) {
                    closeGroup()
                    terms = head.terms
                    current = [head.firstDefinition]
                    index = head.next
                    continue
                }
                break
            }

            // A wrapper-only line is skipped, exactly as in the block loop: a
            // `<br>`-only one is a hard break of the definition so far.
            if let isLineBreak = Self.wrapperOnlyLine(line) {
                if isLineBreak, let last = current.indices.last {
                    Self.foldLineBreaks(line, into: &current[last], recording: &folds[last])
                }
                index += 1
                continue
            }

            // Lazy continuation — but a new block start (fence, heading, table,
            // quote, list, image, math) ends the list instead.
            guard isTermCandidate(in: lines, at: index, references: references, itemColumn: itemColumn) else {
                // A line CommonMark reads as more of the definition's
                // paragraph, as of an item's lazily: the backslash ending the
                // definition is a break (`breakBeforeCut`). That is our cut
                // (`cutsParagraph`) or a line no block starts on that is no
                // term here (a pipe row, a separator row, `===`); a table's
                // header row, any item (against the document, `2. b` too)
                // and every other block start keep it text.
                if let last = current.indices.last,
                   cutsParagraph(lines, at: index, references: references)
                    || (Self.startsNoBlock(line) && !Self.markerLine(line).hasPrefix(">")
                        && !(index + 1 < end && Self.holdsTwoPipes(line) && Self.isTableSeparator(lines[index + 1]))) {
                    Self.breakBeforeCut(&current[last])
                }
                break
            }
            current.append(line)
            index += 1
        }

        closeGroup()
        return (groups, index)
    }

    // MARK: - Text Buffer

    /// Cap on drawn lines per text row: a joined line, and one more per hard
    /// break inside it. Large bullet/link lists (e.g. 11K-line
    /// bookmark dumps) would otherwise become one ~10000-character row per
    /// heading section — slow to lay out on window resize. A longer block is
    /// cut into rows of at most this many lines, between joined lines (never
    /// inside an item); a plain paragraph of more hard-broken lines than this
    /// is cut at its breaks. Every row after the first is marked
    /// `joinsPrevious`, so the cut adds no space and copies as a plain line break.
    static let textChunkLineLimit = 30

    /// Turns a run of text lines (everything between two non-text blocks) into
    /// rows — ONE ROW PER BLOCK, as CommonMark reads the run:
    /// - a blank line ends a block (a paragraph, an item of a loose list);
    /// - a list item right after paragraph text starts a block (the list);
    /// - a thematic break is a block of its own.
    ///
    /// Blank lines themselves never reach a row: the space between two blocks
    /// is `BlockLayout.Spacing`'s, the same whether the source has a blank line
    /// there or not.
    ///
    /// Soft breaks are joined over the WHOLE run before it is cut. The rows are
    /// rendered at the end of the parse (`renderPendingRows`), so a list split
    /// into several rows (a loose list, one past the line cap, one whose items
    /// hold a code block or a picture) keeps one text edge.
    ///
    /// `markerOnly`: the source line of the run's last line, an item whose
    /// fence or table takes its text (`markerFence`, `markerTable`): joined
    /// and cut as the item it is, drawn as its marker alone.
    private func flushTextBuffer(_ buffer: inout [(line: String, originalIndex: Int)], to blocks: inout [MarkdownBlock],
                                 index: inout Int, pending: inout [PendingTextRow], folds: [Int: LineBreakFold],
                                 definitions: InlineDrawnWalk.Definitions, markerOnly: Int? = nil) {
        guard !buffer.isEmpty else { return }
        defer { buffer = [] }

        // A line with `<br>` lines folded into it whose end is inside a code
        // span is those lines again (`folds`, by original index).
        if !folds.isEmpty {
            var byPosition: [Int: LineBreakFold] = [:]
            for (position, entry) in buffer.enumerated() {
                if let fold = folds[entry.originalIndex] { byPosition[position] = fold }
            }
            if !byPosition.isEmpty {
                var lines = buffer.map(\.line)
                Self.unfoldingLineBreaksInCode(&lines, folds: byPosition, definitions: definitions)
                for position in byPosition.keys { buffer[position].line = lines[position] }
            }
        }

        // The lines whose hard break the join took, in order: since 1.17 such
        // a break is a drawn line INSIDE its joined line (`hardBreakJoin`).
        var taken: [Int] = []
        let joined = MarkdownRenderer.joinSoftBreaksIndexed(buffer.map(\.line), quoteBody: false,
                                                            definitions: definitions,
                                                            tookHardBreak: { taken.append($0) })
        var nextTaken = 0
        /// The buffer index each drawn line of joined line `position` starts
        /// on: its first, then one after each break it holds. Called once
        /// per position, in order (one pass over `taken`).
        func lineStarts(_ position: Int) -> [Int] {
            let end = position + 1 < joined.count ? joined[position + 1].first : buffer.count
            var starts = [joined[position].first]
            while nextTaken < taken.count, taken[nextTaken] < end {
                starts.append(taken[nextTaken] + 1)
                nextTaken += 1
            }
            return starts
        }
        // The item line drawn as its marker alone, after the cut is decided.
        var shownMarker: (position: Int, marker: String)?
        if let markerOnly, let last = joined.last, buffer[last.first].originalIndex == markerOnly,
           let marker = Self.markerFence(last.line)?.marker ?? Self.markerTable(last.line)?.marker {
            shownMarker = (joined.count - 1, marker)
        }

        var row: [String] = []
        // The lines the row draws (a joined line and one per hard break in it).
        var rowLines = 0
        // The original line each of the row's lines starts on (`ListOwners`).
        var rowSources: [Int] = []
        var rowSourceLine = 0
        var rowJoinsPrevious = false
        // The current block is a list: an item started it or continues it.
        var inList = false
        // The last line appended is an EMPTY item (`-`, `1.`): its first
        // text, when it has one, is already on its line (`joinSoftBreaks`),
        // so a paragraph line after it is no item's — a block of its own
        // (`- ⏎b` is `<ul><li></li></ul><p>b</p>`, GitHub).
        var afterEmptyItem = false

        func flushRow() {
            guard !row.isEmpty else { return }
            pending.append(PendingTextRow(position: blocks.count, index: index, lines: row, sources: rowSources,
                                          sourceLine: rowSourceLine, joinsPrevious: rowJoinsPrevious))
            // Its place in the block list; `renderPendingRows` fills it in.
            blocks.append(.text(index: index, AttributedString(), sourceLine: rowSourceLine,
                                joinsPrevious: rowJoinsPrevious))
            index += 1
            row = []
            rowSources = []
            rowLines = 0
            rowJoinsPrevious = false
        }
        func append(_ text: String, from start: Int, lines: Int) {
            if row.isEmpty { rowSourceLine = buffer[start].originalIndex }
            row.append(text)
            rowSources.append(buffer[start].originalIndex)
            rowLines += lines
        }

        for position in joined.indices {
            let line = joined[position].line
            let starts = lineStarts(position)
            let wasAfterEmptyItem = afterEmptyItem
            afterEmptyItem = false
            if Self.isBlank(line) {
                flushRow()
                inList = false
                continue
            }
            if MarkdownRenderer.isThematicBreak(line) {
                flushRow()
                append(line, from: starts[0], lines: 1)
                flushRow()
                inList = false
                continue
            }
            let markers = MarkdownRenderer.itemMarkers(line)
            if wasAfterEmptyItem, markers.isEmpty {
                flushRow()
                inList = false
            }
            afterEmptyItem = markers.last?.isEmpty == true
            // A list starts at an item that opens the row, or that may
            // interrupt the paragraph before it (CommonMark: a bullet, or an
            // ordered item numbered 1). `joinSoftBreaks` has already made any
            // other item line after paragraph text part of that text.
            let startsList = !inList && !markers.isEmpty
                && (row.isEmpty || MarkdownRenderer.canInterruptParagraph(line))
            if startsList { flushRow() }
            if !row.isEmpty, rowLines + starts.count > Self.textChunkLineLimit {
                flushRow()
                rowJoinsPrevious = true
            }
            let pieces = starts.count > Self.textChunkLineLimit && markers.isEmpty
                ? line.components(separatedBy: MarkdownRenderer.hardBreakJoin) : []
            if pieces.count == starts.count {
                // A paragraph of more hard-broken lines than a row holds: cut
                // at its breaks into rows of `textChunkLineLimit` lines, as
                // before 1.17 (one row would lay the whole paragraph out at
                // the first paint).
                var first = 0
                while first < pieces.count {
                    let end = min(first + Self.textChunkLineLimit, pieces.count)
                    if !row.isEmpty {
                        flushRow()
                        rowJoinsPrevious = true
                    }
                    append(pieces[first..<end].joined(separator: MarkdownRenderer.hardBreakJoin), from: starts[first],
                           lines: end - first)
                    first = end
                }
            } else {
                append(shownMarker?.position == position ? shownMarker!.marker : line, from: starts[0],
                       lines: starts.count)
            }
            if startsList { inList = true }
        }
        flushRow()
    }

    // MARK: - Setext headings

    /// A Setext heading's title: its lines, trimmed, joined with the line
    /// breaks between them — GitHub's heading text keeps them, and its id
    /// drops them (`Alpha⏎Beta` is `alphabeta`, where a space would be a
    /// `-`); `MarkdownRenderer.shownHeadingTitle` shows each as a space. A
    /// hard break's backslash is not text (an odd run of them ends the
    /// line; trailing spaces are trimmed anyway) — unless the line ends
    /// inside a code span, as a paragraph's join reads it
    /// (`MarkdownRenderer.joinReadingCodeSpans`, with `definitions`, what
    /// the renderer drawing the paragraph reads as one unit): there the
    /// line end is the span's space and every character before it the
    /// span's text, its backslash and trailing white space too (1.17 round
    /// 2: `` `a\⏎b`⏎=== `` is the code "a\ b", `` `a␣␣⏎b`⏎=== `` "a␣␣␣b";
    /// until then both "a b"); the next line's leading white space still
    /// goes. A `<br>` line folded into a title line comes back the same way
    /// first (`unfoldedLines`, the callers': `` `a⏎<br>⏎b`⏎=== `` is "a <br>
    /// b").
    static func setextTitle(_ lines: [String], definitions: InlineDrawnWalk.Definitions) -> String {
        let inCode = lines.count > 1 && lines.contains(where: { $0.utf8.contains(UInt8(ascii: "`")) })
            ? MarkdownRenderer.joinReadingCodeSpans(lines, quoteBody: false, definitions: definitions,
                                                    tookHardBreak: nil).codeLineEnds
            : []
        return lines.enumerated().map { index, line in
            if index < lines.count - 1, inCode.contains(index) {
                return String(line.drop(while: { $0 == " " || $0 == "\t" }))
            }
            let text = markerLine(line)
            guard index < lines.count - 1 else { return text }
            let backslashes = text.reversed().prefix(while: { $0 == "\\" }).count
            return backslashes % 2 == 1 ? String(text.dropLast()) : text
        }.joined(separator: "\n")
    }

    /// The lines of `entries` (a paragraph's buffered lines) and `last`,
    /// each line `<br>` lines were folded into (`folds`, by original index)
    /// written back as the lines it stood for where its end is inside a
    /// code span (`unfoldingLineBreaksInCode`), as the paragraph's flush
    /// reads them: a Setext title's lines.
    static func unfoldedLines(_ entries: ArraySlice<(line: String, originalIndex: Int)>, then last: String,
                              folds: [Int: LineBreakFold], definitions: InlineDrawnWalk.Definitions) -> [String] {
        var lines = entries.map(\.line) + [last]
        guard !folds.isEmpty else { return lines }
        var byPosition: [Int: LineBreakFold] = [:]
        for (position, entry) in entries.enumerated() {
            if let fold = folds[entry.originalIndex] { byPosition[position] = fold }
        }
        if !byPosition.isEmpty { unfoldingLineBreaksInCode(&lines, folds: byPosition, definitions: definitions) }
        return lines
    }

    /// Where, in the text buffer, the paragraph over a Setext underline
    /// starts: the buffered line from source line `start` on
    /// (`ListNesting.setextParagraph`); `buffer.count` when the paragraph is
    /// only the line over the underline (`sourceLine`). The buffer's source
    /// lines never go down, so it is a binary search. A paragraph that began
    /// on a line drawn as a block of its own (a picture line is CommonMark
    /// text) starts at the buffered part: after its last blank line or rule.
    static func setextParagraphStart(in buffer: [(line: String, originalIndex: Int)], startingAt start: Int,
                                     endingWith sourceLine: Int) -> Int {
        if start >= sourceLine { return buffer.count }
        var low = 0, high = buffer.count
        while low < high {
            let middle = (low + high) / 2
            if buffer[middle].originalIndex < start { low = middle + 1 } else { high = middle }
        }
        if low < buffer.count, buffer[low].originalIndex == start { return low }
        var walk = buffer.count
        while walk > 0, !isBlank(buffer[walk - 1].line), !MarkdownRenderer.isThematicBreak(buffer[walk - 1].line) {
            walk -= 1
        }
        return walk
    }

    /// A Setext underline by its shape: optional spaces and tabs, a run of
    /// `=` (level 1) or `-` (level 2), then only spaces and tabs (since 1.17
    /// one or two dashes too, CommonMark: `Subtitle⏎-` is a heading; until
    /// 1.16 three were needed). A byte scan, never a regular expression: it
    /// is asked about the line under every paragraph line. A pipe-bearing
    /// table separator is none; `- - -` is none (a rule).
    struct SetextUnderline {
        /// 1 for `=`, 2 for `-`.
        let level: Int
        /// Columns of white space before it (a tab to the next multiple of 4).
        let indent: Int
        /// How many `=` or `-` it has.
        let length: Int

        init?<S: StringProtocol>(_ line: S) {
            let bytes = line.utf8
            var index = bytes.startIndex
            var column = 0
            while index < bytes.endIndex, bytes[index] == UInt8(ascii: " ") || bytes[index] == UInt8(ascii: "\t") {
                column += bytes[index] == UInt8(ascii: "\t") ? 4 - column % 4 : 1
                bytes.formIndex(after: &index)
            }
            guard index < bytes.endIndex,
                  bytes[index] == UInt8(ascii: "=") || bytes[index] == UInt8(ascii: "-") else { return nil }
            let mark = bytes[index]
            var length = 0
            while index < bytes.endIndex, bytes[index] == mark {
                length += 1
                bytes.formIndex(after: &index)
            }
            while index < bytes.endIndex, bytes[index] == UInt8(ascii: " ") || bytes[index] == UInt8(ascii: "\t") {
                bytes.formIndex(after: &index)
            }
            guard index == bytes.endIndex else { return nil }
            self.level = mark == UInt8(ascii: "=") ? 1 : 2
            self.indent = column
            self.length = length
        }

        /// Whether it underlines a paragraph in the item whose content
        /// starts at `ownerColumn` (0: in no item). CommonMark: the underline
        /// must be inside that item — `- a⏎⏎  b⏎--` is lazy text, `- a⏎⏎  b⏎-`
        /// the next item — and less than four columns past its content —
        /// `foo⏎    --` is text (`===` as well, which 1.16
        /// read as a heading at any indent), and so is `foo⏎    ---`: four
        /// columns past its container such a line is no rule either
        /// (`MarkdownRenderer.isThematicBreak(_:containerColumn:)`; 1.16
        /// made it a heading, as text there would have been a rule).
        func underlines(ownerColumn: Int) -> Bool {
            let reach = indent - ownerColumn
            return reach >= 0 && reach < 4
        }
    }

    // MARK: - Fences and `$$` blocks

    /// A quote's or alert's lines with each run of blank lines made ONE: a
    /// blank line only separates paragraphs, and any run of them is one
    /// paragraph break (GitHub, every nesting level; a definition the
    /// pre-pass took out between two blank lines leaves none of its own).
    /// Inside the quote's fence a blank line is code and stays.
    static func collapsingBlankRuns(_ lines: [String]) -> [String] {
        blankRunsCollapsed(lines).map { $0.map { lines[$0] } } ?? lines
    }

    /// `collapsingBlankRuns` as the indices of the lines it keeps; nil when
    /// it keeps every line.
    static func blankRunsCollapsed(_ lines: [String]) -> [Int]? {
        // Nothing to collapse: no fence needs reading.
        guard zip(lines, lines.dropFirst()).contains(where: { isBlank($0) && isBlank($1) }) else { return nil }
        var kept: [Int] = []
        kept.reserveCapacity(lines.count)
        // The body's fences as its builder reads them (`quoteBodyFences`).
        let fences = quoteBodyFences(lines)
        for (index, line) in lines.enumerated() {
            if !fences.opens[index], !fences.inside[index], isBlank(line), let last = kept.last, isBlank(lines[last]) {
                continue
            }
            kept.append(index)
        }
        return kept
    }

    /// Columns of the spaces and tabs a line starts with (a tab runs to the
    /// next multiple of 4, CommonMark).
    static func indentColumns(_ line: String) -> Int {
        var columns = 0
        for character in line {
            if character == " " {
                columns += 1
            } else if character == "\t" {
                columns += 4 - columns % 4
            } else {
                break
            }
        }
        return columns
    }

    /// `line` without up to `columns` columns of its leading spaces and tabs.
    /// A tab that reaches past them leaves the columns it has left as spaces
    /// (CommonMark: `\tTab` under a fence indented 2 is `  Tab`).
    static func removingIndentation(_ line: String, upTo columns: Int) -> String {
        guard columns > 0 else { return line }
        var used = 0
        var index = line.startIndex
        while index < line.endIndex, used < columns {
            let character = line[index]
            let width: Int
            if character == " " {
                width = 1
            } else if character == "\t" {
                width = 4 - used % 4
            } else {
                break
            }
            index = line.index(after: index)
            if used + width > columns {
                return String(repeating: " ", count: used + width - columns) + line[index...]
            }
            used += width
        }
        return String(line[index...])
    }

    /// A code fence's marker character and length.
    typealias Fence = (marker: Character, length: Int)

    /// The fence `marker` (a `markerLine`) opens: three or more backticks or
    /// tildes. THE opening test — the block loop, quote groups, the
    /// definition pre-pass and the `$$` look-ahead (`nextMathLines`) all ask
    /// it. A backtick fence's info string holds no backtick (CommonMark):
    /// "```js``` is code" is a paragraph with a code span (GitHub), not a
    /// fence; a tilde fence's info string may (`~~~ a`b`).
    static func fenceOpening(_ marker: String) -> Fence? {
        guard let first = marker.first, first == "`" || first == "~" else { return nil }
        let length = marker.prefix(while: { $0 == first }).count
        guard length >= 3 else { return nil }
        if first == "`", marker.dropFirst(length).contains("`") { return nil }
        return (first, length)
    }

    /// `fenceOpening` of `line` (read on its `markerLine`) where the line's
    /// container starts its content at `containerColumn` (0 at the margin
    /// and in a quote's body; an item's content column inside an item): a
    /// fence is indented three columns at most past it (CommonMark), as a
    /// rule is (`MarkdownRenderer.isThematicBreak(_:containerColumn:)`).
    /// Four or more columns past it the line opens nothing: under paragraph
    /// text it is that paragraph's text, which every reader joins as text
    /// already (`c⏎␣␣␣␣```⏎d` is "c ``` d"; two such lines are a code span,
    /// GitHub), without one it is indented code (`ListNesting
    /// .readIndentedCode`, read first). Until 1.17 any indent opened a fence.
    /// Asked by every opening test that knows the line's container (the
    /// block loop, the definitions pre-pass, `ListNesting.read`, a quote's
    /// fences, the lazy-line and paragraph-end tests); `nextMathLines` and
    /// the summary look-ahead keep stopping at any fence-shaped line.
    static func fenceOpening(_ line: String, containerColumn: @autoclosure () -> Int) -> Fence? {
        // After its spaces and tabs a fence starts with ` or ~: any other
        // line is none, without trimming it to find out (every line of a
        // document and of a quote's items is asked).
        guard let first = line.utf8.first(where: { $0 != UInt8(ascii: " ") && $0 != UInt8(ascii: "\t") }),
              first == UInt8(ascii: "`") || first == UInt8(ascii: "~") else { return nil }
        guard let opening = fenceOpening(markerLine(line)) else { return nil }
        return indentColumns(line) < containerColumn() + 4 ? opening : nil
    }

    /// What a line is to the fence a list item holds (`takeFencedBlock`'s
    /// `endsBelow`, `VerbatimRegions`' `fenceEndsBelow`: the ONE rule both
    /// passes read). At the item's text or further in: its code, or its
    /// closing line. Left of it the item ends, and the fence with it
    /// (GitHub) — except a bare CLOSING fence for this opener (same
    /// character, at least as long, nothing after it) within three columns
    /// of its own container (`containerColumn`: the item the line reaches,
    /// 0 at the top level): that closes the fence and is consumed, and the
    /// list goes on, as release read it (a
    /// deliberate difference from GitHub: a misindented closer is a common
    /// slip, and one such line must not turn the rest of a document into
    /// code). Its cost: `- a⏎  ```⏎  x⏎```⏎top⏎```` reads as release reads it
    /// (GitHub: two code blocks).
    enum ItemFenceLine { case code, closes, ends }

    static func itemFenceLine(_ line: String, of fence: Fence, itemColumn: Int,
                              containerColumn: () -> Int) -> ItemFenceLine {
        if isBlank(line) { return .code }
        let indent = indentColumns(line)
        let closes = closesFence(markerLine(line), fence)
        if indent >= itemColumn { return closes ? .closes : .code }
        return closes && indent - containerColumn() <= 3 ? .closes : .ends
    }

    /// Whether `marker` closes `fence`: the same character, at least as many,
    /// and nothing after them but spaces and tabs.
    static func closesFence(_ marker: String, _ fence: Fence) -> Bool {
        marker.hasPrefix(String(repeating: fence.marker, count: fence.length))
            && MarkdownRenderer.isBlankLine(marker.drop(while: { $0 == fence.marker }))
    }

    /// What a line whose marker starts with `$$` is (v1.15; GitHub's output in
    /// `MathInTextKindsTests`).
    enum MathOpening: Equatable {
        /// `$$x$$` alone on the line: a display formula (empty: nothing).
        case singleLine(latex: String)
        /// `$$`, LaTeX lines, then the line `closingLine` (an index in the
        /// same array) that ends with the closing `$$`; `closingText` is
        /// what precedes the `$$` on it (`v$$` closes with "v").
        case block(closingLine: Int, closingText: String)
        /// Paragraph text: `$$x$$ text after` (an inline formula, GitHub),
        /// an opening `$$` whose next `$$` has text after it, or one never
        /// closed. Until v1.15 the first two opened a block that swallowed
        /// everything up to the next lone `$$` line — often the rest of the
        /// document — and an unclosed one swallowed the rest.
        case text
    }

    /// `marker` (starting with `$$`) read with the first later line that holds
    /// a `$$` (`nextMathLine`, its index; `nextMathMarker`, its marker).
    static func mathOpening(_ marker: String, nextMathLine: Int?, nextMathMarker: String?) -> MathOpening {
        let rest = marker.dropFirst(2)
        if let close = rest.range(of: "$$") {
            guard rest[close.upperBound...].trimmingCharacters(in: .whitespaces).isEmpty else { return .text }
            return .singleLine(latex: rest[..<close.lowerBound].trimmingCharacters(in: .whitespaces))
        }
        guard let nextMathLine, let closing = nextMathMarker?.trimmingCharacters(in: .whitespaces),
              let close = closing.range(of: "$$"),
              closing[close.upperBound...].trimmingCharacters(in: .whitespaces).isEmpty else { return .text }
        return .block(closingLine: nextMathLine,
                      closingText: closing[..<close.lowerBound].trimmingCharacters(in: .whitespaces))
    }

    /// The LaTeX of a multi-line `$$` block (`MathOpening.block`): the text
    /// after its opening `$$` (trimmed), its lines between, the text before
    /// its closing `$$`, joined by line breaks and trimmed. The block loop's
    /// and a quote body's reading (`BodyFormulaReader`) of one block.
    static func mathBlockLatex(afterOpening: String, lines: ArraySlice<String>, closingText: String) -> String {
        var mathLines: [String] = []
        if !afterOpening.isEmpty { mathLines.append(afterOpening) }
        mathLines.append(contentsOf: lines)
        if !closingText.isEmpty { mathLines.append(closingText) }
        return mathLines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// The `$$` lines of a quote's or an alert's body (its lines, the quote
    /// markers taken off), read as the block loop reads a page's:
    /// a line whose `markerLine` starts with `$$` is what
    /// `mathOpening` makes of it with the body's own look-ahead
    /// (`nextMathLines`) — a formula of one line, a block that runs to its
    /// closing line, or paragraph text (`$$x$$ text`, an unclosed `$$`).
    /// The quote draws what the page draws: its blocks of code are read
    /// around these formulas (`readingQuoteBody`: a closed block's lines are
    /// no code, an unclosed `$$` keeps the paragraph open) and its display
    /// formulas are these (`MarkdownRenderer.quotedBodyLines`). Code comes
    /// first (constraint 5): a `$$` line inside a block of code is never
    /// asked. The look-ahead is read once, at the body's first `$$` line.
    struct BodyFormulaReader {
        private let lines: [String]
        private var nextMath: [Int?]?

        init(_ lines: [String]) {
            self.lines = lines
        }

        /// What line `index` opens: nil when its text does not start with
        /// `$$` (a byte look first).
        mutating func opening(at index: Int) -> MathOpening? {
            guard Self.startsWithDollars(lines[index]) else { return nil }
            let next: Int?
            if let nextMath {
                next = nextMath[index]
            } else {
                let read = MarkdownBlockParser.nextMathLines(lines)
                nextMath = read
                next = read[index]
            }
            return MarkdownBlockParser.mathOpening(MarkdownBlockParser.markerLine(lines[index]), nextMathLine: next,
                                                   nextMathMarker: next.map { MarkdownBlockParser.markerLine(lines[$0]) })
        }

        /// The LaTeX of the block line `index` opens (`.block`), as the
        /// block loop builds it (`mathBlockLatex`).
        func latex(ofBlockAt index: Int, closingLine: Int, closingText: String) -> String {
            let marker = MarkdownBlockParser.markerLine(lines[index])
            return MarkdownBlockParser.mathBlockLatex(
                afterOpening: String(marker.dropFirst(2)).trimmingCharacters(in: .whitespaces),
                lines: lines[(index + 1)..<closingLine], closingText: closingText)
        }

        /// Whether `line`, after its spaces and tabs, starts with `$$`.
        static func startsWithDollars(_ line: String) -> Bool {
            var bytes = line.utf8.drop(while: { $0 == UInt8(ascii: " ") || $0 == UInt8(ascii: "\t") }).makeIterator()
            return bytes.next() == UInt8(ascii: "$") && bytes.next() == UInt8(ascii: "$")
        }
    }

    /// For each line, the index of the next LATER line holding `$$` — one
    /// backward pass, so finding a `$$` block's end costs nothing per line.
    /// A fence line (``` or ~~~, opening or closing) ends the look-ahead: a
    /// `$$` block never holds one, so an unclosed `$$` above a fence whose
    /// code says `kill $$` stays text and the fence stays code (GitHub:
    /// paragraph + code block).
    static func nextMathLines(_ lines: [String]) -> [Int?] {
        var result = [Int?](repeating: nil, count: lines.count)
        var next: Int?
        for index in stride(from: lines.count - 1, through: 0, by: -1) {
            result[index] = next
            if fenceOpening(markerLine(lines[index])) != nil {
                next = nil
            } else if lines[index].contains("$$") {
                next = index
            }
        }
        return result
    }

    /// A link definition whose destination or title stands on the lines
    /// below it (CommonMark: a definition is a paragraph's opening text, so
    /// it goes on over lines; GitHub). `text` is what the definition is read
    /// from (`DefinitionPlacement.linkDefinitionText`), `next(k)` the k-th
    /// source line after it, nil past the end. Returns the definition as one
    /// line for `defineLink` and how many lines after the first it takes:
    /// - `[x]:` and nothing else takes its destination from the next line —
    ///   `url` or `<url>`, then maybe a title, nothing more — and, without a
    ///   title there, maybe a title from the lines after (`titleLines`);
    ///   nil when the next line holds none: `[x]:` stays text;
    /// - `[x]: url` and nothing after it may take a title from the next
    ///   lines; any other text is returned as it is (no lines taken).
    /// Only lines that go on with a paragraph are read
    /// (`continuesDefinition`): a heading, list item, quote, fence, HTML
    /// block or Setext underline below ends the definition. QuickMD shows no
    /// titles; a taken title line only goes.
    static func linkDefinitionLines(_ text: String, next: (Int) -> String?) -> (text: String, extraLines: Int)? {
        let marker = markerLine(text)
        guard marker.hasPrefix("[") else { return (text, 0) }
        if marker.hasSuffix("]:"), bareLinkLabelRegex.firstMatch(in: marker, range: NSRange(marker.startIndex..., in: marker)) != nil {
            guard let below = next(1), continuesDefinition(below),
                  let destination = destinationAndTitle(markerLine(below)) else { return nil }
            let definition = marker + " " + destination.destination
            return (definition, destination.hasTitle ? 1 : 1 + titleLines(from: 2, next: next))
        }
        guard let match = refLinkDefRegex.firstMatch(in: marker, range: NSRange(marker.startIndex..., in: marker)),
              let end = Range(match.range, in: marker)?.upperBound,
              marker[end...].allSatisfy({ $0 == " " || $0 == "\t" }) else { return (text, 0) }
        return (text, titleLines(from: 1, next: next))
    }

    /// The label (normalized, `ReferenceLabel`) and destination a link
    /// definition's text (`linkDefinitionLines`) defines; nil when it
    /// defines none — a label of white space only defines nothing
    /// (CommonMark): the line is text. The one test of the pre-pass, which
    /// takes such a line out (`defineLink`), and of its reading of a
    /// definition list's lines (`DefinitionListReader`).
    static func linkDefinition(in text: String) -> (label: String, destination: Substring)? {
        guard let match = refLinkDefRegex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              let idRange = Range(match.range(at: 1), in: text),
              let urlRange = Range(match.range(at: 2), in: text) else { return nil }
        let label = ReferenceLabel.normalized(text[idRange])
        return label.isEmpty ? nil : (label, text[urlRange])
    }

    /// The id (as written) and first line of a footnote definition's
    /// marker line (`quoteMarkerLine`); nil for any other line. The one
    /// test of the pre-pass, which takes such a line out, and of its
    /// reading of a definition list's lines (`DefinitionListReader`).
    /// A footnote definition that STARTS on `line`: its marker within three
    /// columns of the content of its container (`containerColumn`: the
    /// text column of the list item the line is in, 0 at the top level).
    /// Four or more columns in it is no block start, as no other block's
    /// is (GFM): a paragraph's lazy text (`a⏎␣␣␣␣[^n]: N⏎b` is the
    /// paragraph "a [^n]: N b", `[^n]` undefined), indented code without
    /// one. Until fix/parser-small any indent was a definition. The one
    /// test of where a definition starts: the definitions pre-pass, its
    /// list-region reader, a quote line's definition
    /// (`DefinitionPlacement.footnoteDefinitionText`) and the lazy-line rule
    /// both passes share (`startsNoBlock`).
    static func footnoteDefinitionStart(_ line: String, containerColumn: Int)
        -> (id: Substring, content: Substring)? {
        guard startsWithinContainer(line, containerColumn: containerColumn) else { return nil }
        return footnoteDefinition(in: markerLine(line))
    }

    /// Whether a block may start on `line` in a container whose content
    /// starts at `containerColumn`: within three columns of it (CommonMark;
    /// four or more is indented code, or a paragraph's lazy text).
    static func startsWithinContainer(_ line: String, containerColumn: Int) -> Bool {
        indentColumns(line) < containerColumn + 4
    }

    static func footnoteDefinition(in trimmed: String) -> (id: Substring, content: Substring)? {
        guard let match = footnoteDefRegex.firstMatch(in: trimmed, range: NSRange(trimmed.startIndex..., in: trimmed)),
              let idRange = Range(match.range(at: 1), in: trimmed),
              let contentRange = Range(match.range(at: 2), in: trimmed) else { return nil }
        return (trimmed[idRange], trimmed[contentRange])
    }

    /// `[label]:` with nothing after the colon (the label as the link
    /// definition pattern reads it).
    private static let bareLinkLabelRegex = try! NSRegularExpression(pattern: #"^\[((?:[^\[\]\\]|\\.)+)\]:$"#)

    /// Whether `line` goes on with a link definition's paragraph: not blank,
    /// no block starts on it (`startsNoBlock`), no quote marker, no Setext
    /// underline (`[x]:⏎===` is a heading, GitHub).
    private static func continuesDefinition(_ line: String) -> Bool {
        startsNoBlock(line) && !markerLine(line).hasPrefix(">") && SetextUnderline(line) == nil
    }

    /// A destination line (`markerLine`): `url` or `<url>` (no white space
    /// in either), then nothing or a whole title on the same line.
    private static func destinationAndTitle(_ marker: String) -> (destination: String, hasTitle: Bool)? {
        let destination: Substring
        if marker.hasPrefix("<") {
            guard let close = marker.firstIndex(of: ">") else { return nil }
            destination = marker[...close]
            guard destination.count > 2, !destination.dropFirst().dropLast().contains(where: { $0 == " " || $0 == "\t" || $0 == "<" })
            else { return nil }
        } else {
            destination = marker.prefix(while: { $0 != " " && $0 != "\t" })
        }
        let rest = marker[destination.endIndex...]
        let title = rest.drop(while: { $0 == " " || $0 == "\t" })
        if title.isEmpty { return (String(destination), false) }
        guard title.startIndex > rest.startIndex, let opener = title.first, opener == "\"" || opener == "'" || opener == "(",
              titleRest(title.dropFirst(), opener: opener) == .whole else { return nil }
        return (String(destination), true)
    }

    /// How many lines, from `next(first)` on, a title takes: `"…"`, `'…'`
    /// or `(…)` (no unescaped `(` inside parentheses), over lines that go on
    /// with the paragraph (`continuesDefinition`), and nothing after its
    /// closer. 0 when they hold none (`"title" more`, `(a (b) c)`, a blank
    /// line before the closer): the definition ends above them. One pass
    /// over each line, stopped by the closer or the first line that cannot
    /// go on.
    private static func titleLines(from first: Int, next: (Int) -> String?) -> Int {
        var opener: Character?
        var index = first
        while let line = next(index), continuesDefinition(line) {
            var text = Substring(markerLine(line))
            if opener == nil {
                guard let character = text.first, character == "\"" || character == "'" || character == "(" else { return 0 }
                opener = character
                text = text.dropFirst()
            }
            switch titleRest(text, opener: opener!) {
            case .whole: return index - first + 1
            case .notATitle: return 0
            case .open: index += 1
            }
        }
        return 0
    }

    /// One line of a title after its opener (`titleLines`).
    private enum TitleRest { case whole, notATitle, open }

    /// Reads `text`, a title's line after its opener: `.whole` when the
    /// closer ends it with only white space after, `.notATitle` when text
    /// follows the closer or a `(` stands unescaped inside parentheses,
    /// `.open` when it goes on to the next line.
    private static func titleRest(_ text: Substring, opener: Character) -> TitleRest {
        let closer: Character = opener == "(" ? ")" : opener
        var index = text.startIndex
        while index < text.endIndex {
            let character = text[index]
            if character == "\\" {
                index = text.index(after: index)
                if index < text.endIndex { index = text.index(after: index) }
                continue
            }
            if opener == "(", character == "(" { return .notATitle }
            if character == closer {
                return text[text.index(after: index)...].allSatisfy({ $0 == " " || $0 == "\t" }) ? .whole : .notATitle
            }
            index = text.index(after: index)
        }
        return .open
    }

    /// A `$$` line that is paragraph text whatever follows (`$$x$$ text`):
    /// the context-free block-start tests (`paragraphEnds`, laziness, terms)
    /// use it; an unclosed `$$` is only known with the whole document.
    static func startsMathBlock(_ marker: String) -> Bool {
        guard marker.hasPrefix("$$") else { return false }
        if case .text = mathOpening(marker, nextMathLine: 0, nextMathMarker: "$$") { return false }
        return true
    }

    /// The definitions pre-pass's reading of the lines
    /// after a definition list's first `: ` line, as the block loop will
    /// get them — read lazily, only as far as the list's scan asks
    /// (`DefinitionListLines`). Which of them are taken out is decided
    /// by one rule: every line read as text by the reader's own nesting
    /// (`ListNesting.read`), with indented code, comments and the other
    /// verbatim blocks, so the answer for a line never depends on whether
    /// a list goes on over it — the circle round three cut at the first
    /// definition is not there. A footnote definition is taken out (its
    /// text read on, the blank lines after it given back, the blank put
    /// for it as the pre-pass's `closeFootnote` puts it), a link definition
    /// where one may stand (with the lines it takes); every other line is
    /// the loop's. The pre-pass follows `takes` for every line the reader
    /// read (before `next`), so its lines and the loop's are the same.
    final class DefinitionListReader {
        private let allLines: [String]
        private let nextMath: [Int?]
        private let closerFollows: (Int) -> Bool
        private var nesting: ListNesting
        private var placement: DefinitionPlacement
        private var verbatim: VerbatimRegions
        private var codeColumns: Int?
        private var commentOpensAt: (line: Int, column: Int)?
        private var containerLinesNotedUntil: Int
        private var footnote: FootnoteDefinitionBody?
        private var footnoteLine = 0
        /// The column the last `: definition` line's text starts at
        /// (`definitionTextColumn`).
        private var definitionColumn: Int?
        /// Each source line read, under a definition, as nothing but a
        /// hidden comment, with the line above its run of such lines (-1: the
        /// document's top) — what `lineAbove` answers in one lookup, however
        /// long the run (a walk back per line made 20 000 comment
        /// lines quadratic, 7.5 s).
        private var hiddenCommentRuns: [Int: Int] = [:]
        private var blanks: [Int] = []
        private var linkEnd = 0
        private var last: String?
        /// The next source line to read: every line before it is decided.
        private(set) var next: Int
        /// The lines the block loop will get, and their source lines.
        private var lines: [String] = []
        private var sources: [Int] = []
        /// The source lines of the definitions taken out: the content
        /// column of the item a footnote's text counts from; -1 for a link
        /// definition.
        private(set) var takes: [Int: Int] = [:]

        init(from start: Int, allLines: [String], nextMath: [Int?], closerFollows: @escaping (Int) -> Bool,
             nesting: ListNesting, placement: DefinitionPlacement, verbatim: VerbatimRegions,
             commentOpensAt: (line: Int, column: Int)?, containerLinesNotedUntil: Int, last: String?,
             definitionColumn: Int?) {
            self.allLines = allLines
            self.definitionColumn = definitionColumn
            self.nextMath = nextMath
            self.closerFollows = closerFollows
            self.nesting = nesting
            self.placement = placement
            self.verbatim = verbatim
            self.commentOpensAt = commentOpensAt
            self.containerLinesNotedUntil = containerLinesNotedUntil
            self.last = last
            self.next = start
        }

        /// Whether `line`, right under a line of the definition (no blank
        /// line between), starts a footnote definition counted from the
        /// definition's text: a note of the definition, never indented code
        /// counted from the margin (`Term⏎: def⏎␣␣␣␣[^a]: A⏎␣␣␣␣[^b]: B` is two
        /// notes; the release made the second the first one's text). After a
        /// blank line the reading stays the list's as text (such a
        /// line is indented code there, as on GitHub).
        private func startsNoteAtDefinitionText(_ line: String, at index: Int) -> Bool {
            guard let text = definitionColumn, let above = lineAbove(index), !MarkdownRenderer.isBlankLine(above)
            else { return false }
            return MarkdownBlockParser.footnoteDefinitionStart(line, containerColumn: text) != nil
        }

        /// The line above source line `index` as a definition's lines are
        /// read: a hidden comment is not there (`hiddenCommentRuns`), so it
        /// changes nothing around it — `Term⏎:   def⏎⏎<!-- c -->⏎␣␣␣␣[^1]: n`
        /// is indented code as without the comment, not a note (else the
        /// comment counted as the line of text above). Nil at the top.
        private func lineAbove(_ index: Int) -> String? {
            guard index > 0 else { return nil }
            let above = hiddenCommentRuns[index - 1] ?? index - 1
            return above >= 0 ? allLines[above] : nil
        }

        /// Line `position` of what the loop will get; past the document's
        /// end a fence line, which ends every list as the end does
        /// (`scanDefinitionList` reads no further).
        func line(_ position: Int) -> String {
            while lines.count <= position, readNext() {}
            return position < lines.count ? lines[position] : "```"
        }

        /// The source line of line `position`; the document's line count
        /// past its end.
        func source(of position: Int) -> Int {
            while lines.count <= position, readNext() {}
            return position < lines.count ? sources[position] : allLines.count
        }

        /// The position of the first line read whose source line comes
        /// after `index` (the lines read so far are in source order).
        func firstLine(after index: Int) -> Int {
            var low = 0, high = sources.count
            while low < high {
                let mid = (low + high) / 2
                if sources[mid] <= index { low = mid + 1 } else { high = mid }
            }
            return low
        }

        private func keep(_ text: String, at index: Int) {
            lines.append(text)
            sources.append(index)
            last = text
        }

        private func closeFootnote(ending: String?) {
            if blanks.isEmpty, let ending, let previous = last, !MarkdownRenderer.isBlankLine(previous),
               MarkdownBlockParser.wouldContinueParagraph(ending) {
                blanks.append(footnoteLine)
            }
            for blank in blanks {
                keep(blank == footnoteLine ? "" : allLines[blank], at: blank)
                placement.kept("")
                nesting.blank()
            }
            blanks.removeAll()
            footnote = nil
        }

        /// A container line, as the pre-pass's `readContainerLine` reads it.
        private func readContainerLine(at index: Int, line: String, firstLine: Substring? = nil,
                                       readsLayout: Bool = true) -> Bool {
            guard let html = HTMLBlockSyntax.containerLine(in: allLines, at: index, firstLine: firstLine,
                                                           readsLayout: readsLayout) else {
                return false
            }
            containerLinesNotedUntil = html.end
            nesting.containerLine(line, sourceLine: index, endsInText: html.endsInText, isLayoutLine: html.isLayoutLine)
            if html.opensComment { commentOpensAt = (html.end, nesting.contentColumn(owning: line)) }
            return true
        }

        /// Reads source line `next` as the definitions pre-pass reads it (or, at
        /// the end, closes the footnote still open). False when nothing is
        /// left to read.
        private func readNext() -> Bool {
            guard next < allLines.count else {
                guard footnote != nil else { return false }
                closeFootnote(ending: nil)
                return true
            }
            let index = next
            next += 1
            #if DEBUG
            MarkdownBlockParser.definitionListReads.add()
            #endif
            let line = allLines[index]
            if index < linkEnd { return true }
            if footnote != nil {
                if MarkdownRenderer.isBlankLine(line) {
                    blanks.append(index)
                    return true
                }
                // Taken in place, as the parse's own reading does.
                let step = footnote!.take(line, afterBlank: !blanks.isEmpty,
                                          isLinkDefinition: { MarkdownBlockParser.linkDefinition(in: $0) != nil })
                if step != .ended {
                    blanks.removeAll()
                    return true
                }
                closeFootnote(ending: line)
            }
            let trimmed = MarkdownBlockParser.quoteMarkerLine(line)
            if let open = commentOpensAt, open.line == index {
                verbatim.openComment(column: open.column)
                commentOpensAt = nil
            }
            placement.commentRunsOn = placement.inQuoteComment && closerFollows(index)
            if placement.continuesQuoteComment {
                keep(line, at: index)
                let quoteComment = placement.kept(line)
                if !placement.inQuote, quoteComment?.shown == nil, let tail = quoteComment?.containerTail {
                    let kept = String(line.prefix(while: { $0 == " " || $0 == "\t" })) + tail
                    placement.kept(kept)
                    if !readContainerLine(at: index, line: kept, firstLine: tail) {
                        nesting.read(kept, sourceLine: index)
                    }
                }
                return true
            }
            let follows = closerFollows
            verbatim.endComment(before: line, closerFollows: { follows(index) })
            if !verbatim.isOpen {
                if let columns = codeColumns,
                   !(MarkdownRenderer.isBlankLine(line) || MarkdownBlockParser.indentColumns(line) >= columns) {
                    codeColumns = nil
                }
                if codeColumns == nil, !placement.continuesQuoteLazily(line), !startsNoteAtDefinitionText(line, at: index),
                   let code = nesting.readIndentedCode(line) {
                    nesting.block(startingAt: line)
                    codeColumns = code.columns
                }
                if codeColumns != nil {
                    keep(line, at: index)
                    placement.verbatim()
                    return true
                }
            }
            let opensVerbatim = !verbatim.isOpen
            let commentColumn = MarkdownBlockParser.commentColumn(of: line, marker: trimmed, in: nesting)
            let fenceColumn = nesting.contentColumn(owning: line)
            let source = allLines
            if verbatim.contains(trimmed, line: line, at: index, itemColumn: commentColumn,
                                 fenceColumn: { fenceColumn }, nextMath: nextMath,
                                 markerAt: { MarkdownBlockParser.markerLine(source[$0]) }) {
                keep(line, at: index)
                if opensVerbatim { nesting.block(startingAt: line) }
                if let tail = verbatim.commentLine?.containerTail {
                    let kept = String(line.prefix(while: { $0 == " " || $0 == "\t" })) + tail
                    placement.kept(kept)
                    if !readContainerLine(at: index, line: kept, firstLine: tail) {
                        nesting.read(kept, sourceLine: index)
                    }
                    return true
                }
                if definitionColumn != nil, let comment = verbatim.commentLine, comment.shown == nil {
                    hiddenCommentRuns[index] = index > 0 ? hiddenCommentRuns[index - 1] ?? index - 1 : -1
                }
                placement.verbatim()
                return true
            }
            // Among a definition list's lines the container a footnote
            // definition counts from is the last definition's text (or a list
            // item's inside it, whichever is further in) — while the lines
            // still reach it: the first line after a blank one left of it is
            // no longer the definition's (`Term⏎:   def⏎⏎x⏎␣␣␣␣[^1]: n` is
            // "x [^1]: n", lazy text; until 1.17 the column stayed).
            let itemColumn = nesting.contentColumn(owning: line)
            if let column = definitionColumn, let above = lineAbove(index), MarkdownRenderer.isBlankLine(above),
               !MarkdownRenderer.isBlankLine(line), MarkdownBlockParser.indentColumns(line) < column {
                definitionColumn = nil
            }
            if let column = MarkdownBlockParser.definitionTextColumn(of: line, itemColumn: itemColumn) {
                definitionColumn = column
            }
            if let definition = MarkdownBlockParser.footnoteDefinitionStart(
                line, containerColumn: max(itemColumn, definitionColumn ?? 0)) {
                nesting.block(startingAt: line)
                // The note's container: the definition's text when the line
                // reaches it (its next aligned definition then starts a note
                // of its own, `FootnoteDefinitionBody.take`), else the item's.
                var column = nesting.items.last?.contentColumn ?? 0
                if let text = definitionColumn, MarkdownBlockParser.indentColumns(line) >= text {
                    column = max(column, text)
                }
                let trailing = line.reversed().prefix(while: { $0 == " " || $0 == "\t" })
                footnote = FootnoteDefinitionBody(firstLine: String(definition.content) + String(trailing),
                                                  containerColumn: column)
                footnoteLine = index
                takes[index] = column
                placement.definition()
                return true
            }
            placement.readQuotedFormulaAhead(at: index, in: allLines, nextMath: nextMath)
            if let text = placement.footnoteDefinitionText(trimmed),
               MarkdownBlockParser.footnoteDefinition(in: text) != nil {
                // A quote's footnote: kept as a marker.
                nesting.block(startingAt: line)
                _ = placement.definitionTaken(trimmed)
                keep(line, at: index)
                return true
            }
            if let text = placement.linkDefinitionText(trimmed),
               let definition = placement.inQuote || trimmed.hasPrefix(">") ? (text: text, extraLines: 0)
                : MarkdownBlockParser.linkDefinitionLines(text, next: {
                    index + $0 < source.count ? source[index + $0] : nil
                }),
               MarkdownBlockParser.linkDefinition(in: definition.text) != nil {
                linkEnd = index + 1 + definition.extraLines
                if placement.definitionTaken(trimmed) {
                    nesting.block(startingAt: line)
                    keep(line, at: index)
                } else {
                    nesting.definition(startingAt: line, sourceLine: index)
                    takes[index] = -1
                }
                return true
            }
            keep(line, at: index)
            if placement.kept(line, ownerColumn: nesting.openParagraphColumn,
                              containerColumn: nesting.contentColumn(owning: line),
                              underHTMLText: nesting.openParagraphIsHTML) != nil {
                nesting.read(line, sourceLine: index)
            } else if index < containerLinesNotedUntil {
                // A line of a summary an earlier container line took.
            } else if !readContainerLine(at: index, line: line, readsLayout: !nesting.lineIsRawText) {
                nesting.read(line, sourceLine: index)
                if nesting.awaitsItemContent { placement.emptyItemOpened() }
            }
            return true
        }
    }

    /// The lines the block loop will get after a definition list's first
    /// `: ` line (`DefinitionListReader`), from `first` on, for
    /// `scanDefinitionList`. `bound`: past every line the loop can get —
    /// the reader answers there with a line that ends every list.
    struct DefinitionListLines: RandomAccessCollection {
        let reader: DefinitionListReader
        let first: Int
        let bound: Int
        var startIndex: Int { 0 }
        var endIndex: Int { bound }
        func index(after i: Int) -> Int { i + 1 }
        func index(before i: Int) -> Int { i - 1 }
        subscript(position: Int) -> String { reader.line(first + position) }
    }

    /// What the definitions pre-pass records of a fence it reads
    /// (`fences`, by its opening line): where it stops — its closing line
    /// (consumed) or the line its item does not reach (read afresh) — nil
    /// when it runs to the document's end.
    struct FenceRecord {
        var stop: (line: Int, consumed: Bool)?
    }

    /// The fenced code, `$$` and HTML comment blocks of a document, followed
    /// line by line the way the block loop reads them (fence first, then
    /// `$$`, then a comment; inside one, only its closing line matters). The
    /// definition pre-pass leaves their lines alone: a definition inside one
    /// is that block's text.
    struct VerbatimRegions {
        private var fence: Fence?
        /// What the line `contains` just read did to a fence: opened or
        /// closed it (the pre-pass records both, `fences`); nil for any
        /// other line.
        enum FenceEvent { case opened, closed }
        private(set) var fenceEvent: FenceEvent?
        /// The content column of the item that holds `fence` — opened on
        /// its marker line (`open(_:endsBelow:)`) or on a line of its own
        /// (`contains`, `fenceColumn`); nil at the top level.
        private var fenceEndsBelow: Int?
        /// Index of the line that closes the open `$$` block.
        private var mathCloses: Int?
        /// HTML comment blocks, read by the block loop's own rule
        /// (`HTMLBlockSyntax.CommentBlockReader`): a definition commented
        /// out is not one.
        private var comment = HTMLBlockSyntax.CommentBlockReader()
        /// What the comment-block line just read holds besides its comments
        /// (`CommentBlockReader.Line`), nil for any other line: the block
        /// loop shows its text and reads its container tail, so the
        /// pre-pass counts their references (`FootnoteNumbering`).
        private(set) var commentLine: HTMLBlockSyntax.CommentBlockReader.Line?

        /// Inside such a block: the next line is its text or its closing line.
        /// Ask after `endComment(before:)` for the line about to be read.
        var isOpen: Bool { fence != nil || mathCloses != nil || comment.isOpen }

        /// An open comment block ends before `line` when its item does not
        /// reach the line and no later line holds its `-->`
        /// (`CommentBlockReader.endsBefore`): the line is then read afresh,
        /// and may open a block itself. Call before `isOpen` and `contains`
        /// for every line.
        mutating func endComment(before line: String, closerFollows: () -> Bool) {
            if fence == nil, mathCloses == nil { _ = comment.endsBefore(line, closerFollows: closerFollows) }
        }

        /// A container line's text ended in an unclosed `<!--`
        /// (`HTMLBlockSyntax.ContainerLine.opensComment`): from this line on
        /// the comment block is open, in the item whose content column is
        /// `column` — as `HTMLBlockSyntax.openCommentBlock` reads it.
        mutating func openComment(column: Int) {
            comment = HTMLBlockSyntax.CommentBlockReader(openIn: column)
        }

        /// An item line's text opened `fence` (`1. ```bash`,
        /// `MarkdownBlockParser.markerFence`): its lines from the next one
        /// on are code, up to its closing line or the item's end (a line,
        /// not blank, indented less than `endsBelow`, the item's content
        /// column) — as the block loop reads the fence it puts where that
        /// line stood (`takeFencedBlock`).
        mutating func open(_ fence: Fence, endsBelow column: Int) {
            self.fence = fence
            fenceEndsBelow = column
        }

        /// The fence an item holds ends before `line` when the item does
        /// not reach it and the line does not close it
        /// (`MarkdownBlockParser.itemFenceLine`, `containerColumn`: the item
        /// the line reaches): the line is then read afresh — a definition
        /// there is taken out, and the block loop ends the fence where it
        /// stood (`takeFencedBlock`). A closing line is consumed by
        /// `contains`. Call before `isOpen` and `contains` for every line.
        @discardableResult
        mutating func endItemFence(before line: String, containerColumn: () -> Int) -> Bool {
            // Only a line left of the item's text may end it — asked first
            // (a byte scan of the line's start), which decides nearly every
            // code line, before the blank-line test walks its characters.
            guard let open = fence, let column = fenceEndsBelow, MarkdownBlockParser.indentColumns(line) < column,
                  !MarkdownBlockParser.isBlank(line),
                  MarkdownBlockParser.itemFenceLine(line, of: open, itemColumn: column,
                                                    containerColumn: containerColumn) == .ends else { return false }
            fence = nil
            fenceEndsBelow = nil
            return true
        }

        /// Whether the line `index` (`line`, `marker` its `markerLine`)
        /// opens, continues or closes such a block. `nextMath` is
        /// `nextMathLines` of the lines and `markerAt` their markers: a `$$`
        /// line is read as the block loop reads it (`mathOpening`).
        /// `itemColumn`: the content column of the item that owns the line
        /// (`MarkdownBlockParser.commentColumn`), for a comment starting on it;
        /// `fenceColumn`: the same for a fence opening on it
        /// (`ListNesting.contentColumn(owning:)`, asked only then), where the
        /// fence ends if nothing closes it first.
        mutating func contains(_ marker: String, line: String, at index: Int, itemColumn: Int,
                               fenceColumn: () -> Int = { 0 },
                               nextMath: [Int?], markerAt: (Int) -> String) -> Bool {
            commentLine = nil
            fenceEvent = nil
            if let open = fence {
                if MarkdownBlockParser.closesFence(marker, open) {
                    fence = nil
                    fenceEndsBelow = nil
                    fenceEvent = .closed
                }
                return true
            }
            if let closes = mathCloses {
                if index >= closes { mathCloses = nil }
                return true
            }
            if let read = comment.read(line, contentColumn: itemColumn) {
                commentLine = read
                return true
            }
            // Measured from the item that owns the line, as the block loop
            // measures it: four columns past the margin is a NESTED item's
            // normal fence. The column is asked only for a line
            // that looks like a fence (`fenceOpening`'s autoclosure).
            if let opening = MarkdownBlockParser.fenceOpening(line, containerColumn: fenceColumn()) {
                fence = opening
                let column = fenceColumn()
                fenceEndsBelow = column > 0 ? column : nil
                fenceEvent = .opened
                return true
            }
            if marker.hasPrefix("$$") {
                let next = index < nextMath.count ? nextMath[index] : nil
                switch MarkdownBlockParser.mathOpening(marker, nextMathLine: next, nextMathMarker: next.map(markerAt)) {
                case .singleLine: return true
                case .block(let closingLine, _):
                    mathCloses = closingLine
                    return true
                case .text: return false
                }
            }
            return false
        }
    }

    // MARK: - Quote laziness

    /// What a quote group's lines end in, as CommonMark reads them: an OPEN
    /// paragraph (a paragraph's or a list item's text) is the one block a
    /// lazy line may continue. A blank or empty quote line closes it, as do a
    /// fenced code block (open or just closed), an HTML comment block, an
    /// ATX heading, a Setext underline, a rule and a table.
    ///
    /// HTML comments in the quote are read by the ONE comment rule
    /// (`HTMLBlockSyntax.CommentBlockReader`, on what follows the group's
    /// markers; the quote is the container, so its content column is 0): a
    /// comment block may interrupt the quote's paragraph, runs over blank
    /// quote lines to its `-->`, and ends with the group (a line without
    /// markers, or with fewer, never continues it). The block loop and the
    /// definitions pre-pass both read the group through this type, so they
    /// agree on which quote lines are comment.
    struct QuoteTip {
        private(set) var endsInParagraph = false
        private var fence: Fence?
        /// The text column of the body's item the open fence is in (0: the
        /// body's): a line left of it ends the fence (`isLeftOfItem`).
        private var fenceColumn = 0
        private var inTable = false
        private var previousHadPipe = false
        /// Inside an indented code block of the quote (1.17): the columns its
        /// lines are in by.
        private var codeColumns: Int?
        /// A lone `$$` opened a formula block on an earlier line of the
        /// group, and no later line held a `$$` yet (`endsFormula`).
        private(set) var formulaOpen = false
        /// How many such blocks the group opened: which one `formulaOpen`
        /// is about (`DefinitionPlacement.readQuotedFormulaAhead` answers
        /// once per block).
        private(set) var formulaOpenings = 0
        /// The line just taken closed the block a lone `$$` opened: it held
        /// the next `$$`, with nothing after it, as the body pairs them.
        private(set) var closedFormula = false
        /// The open paragraph holds link definitions only, so far: another
        /// may follow, and it draws nothing (`takeDefinition`).
        private(set) var onlyDefinitions = false
        /// The open paragraph is an HTML block's text from one of its lines
        /// on (`makesHTMLBlockText`): an underline under it is its text, as
        /// the body's join reads it, so a definition after it is text too.
        private var paragraphIsHTML = false
        /// The group ends in such a paragraph: a lazy underline after the
        /// lone tag that made it one stays a line of its own
        /// (`takesLazyUnderline`).
        var endsInHTMLText: Bool { endsInParagraph && paragraphIsHTML }
        private var comment = HTMLBlockSyntax.CommentBlockReader()
        /// The group's items, read as its body is (`quoteBodyFences`): a
        /// fence or a rule counts its indent from the text of the item the
        /// line reaches. Asked only for a fence or a rule shape
        /// (`takeBlockLine`), read only from the group's first line that may
        /// be an item (`QuoteBodyItems`).
        private var items = QuoteBodyItems()

        /// Whether a link definition may stand on the group's next line: it
        /// would start a paragraph, or go on with one of definitions only —
        /// not in the quote's fence, comment or table (`DefinitionPlacement`).
        var admitsDefinition: Bool {
            fence == nil && !comment.isOpen && !inTable && (!endsInParagraph || onlyDefinitions)
        }

        /// Inside a comment block of the quote: the next group line is its
        /// text — a deeper `>` included (an HTML block takes no new block
        /// start, CommonMark).
        var inComment: Bool { comment.isOpen }

        /// A link definition the pre-pass took out: it opens (or goes on
        /// with) a paragraph of definitions only, which a lazy line continues
        /// in this quote (CommonMark, GitHub).
        mutating func takeDefinition() {
            if !endsInParagraph { paragraphIsHTML = false }
            endsInParagraph = true
            onlyDefinitions = true
            codeColumns = nil
            previousHadPipe = false
            inTable = false
        }

        /// Inside the quote's fence.
        var inFence: Bool { fence != nil }

        /// Whether a group line whose text (after the markers) is `content`
        /// is code: a line of the quote's fence, or of its indented code
        /// (1.17) — it goes on with the open block (blank, or that far in),
        /// or opens one. Its text is then read as written
        /// (`quotedCodeText`). Asks only; a byte look for most lines. Mutating
        /// only for the items: what they asked about the line before is
        /// kept for `take` (`QuoteBodyItems.LastLine`), never asked twice.
        mutating func readsAsCodeLine(_ content: Substring) -> Bool {
            if fence != nil { return true }
            guard codeColumns != nil || MarkdownBlockParser.startsFourColumnsIn(content) else { return false }
            return readsAsCode(content)
        }

        private mutating func readsAsCode(_ content: Substring) -> Bool {
            guard fence == nil, !comment.isOpen else { return false }
            if let columns = codeColumns {
                let line = String(content)
                return MarkdownRenderer.isBlankLine(line) || MarkdownBlockParser.indentColumns(line) >= columns
            }
            guard !endsInParagraph, MarkdownBlockParser.startsFourColumnsIn(content) else { return false }
            return items.indentedCodeColumns(String(content)) != nil
        }

        /// Whether a group line whose text (after the markers) is `content`
        /// is read as a list item where it stands, as the soft-break join
        /// reads it (`MarkdownRenderer.joinSoftBreaksIndexed`): no paragraph
        /// is open, the marker may interrupt a paragraph (CommonMark: a
        /// bullet or `1.`), or it stands left of the open paragraph's item's
        /// text (the next item). Otherwise its marker's shape is paragraph
        /// text — after a plain paragraph (`> foo⏎> 2.⇥bar`), an item's later
        /// one (`> 1. a⏎>⏎>    foo⏎>    2.⇥bar`) and an item's own alike,
        /// unless that item's text is no paragraph (`ListNesting
        /// .paragraphTakesItems`: `> 1. > q⏎>    2. b` nests).
        func readsAsItem(_ content: String) -> Bool {
            guard endsInParagraph, !MarkdownRenderer.canInterruptParagraph(content) else { return true }
            guard let marker = MarkdownRenderer.listMarker(content) else { return items.openParagraphColumn > 0 }
            return marker.column < items.openParagraphColumn || !items.paragraphTakesItems
        }

        /// The text column of the quoted list item a group line whose text
        /// is `content` belongs to, 0 for none (`ListNesting.contentColumn`).
        func itemColumn(owning content: String) -> Int { items.contentColumn(owning: content) }

        /// A lazily continued line (no marker, or fewer markers than the
        /// group): paragraph text whatever it looks like — CommonMark never
        /// reads a lazy line as a table separator, a Setext underline or any
        /// other structure, so the paragraph stays open for the next one.
        mutating func takeLazy() {
            closedFormula = false
            endsInParagraph = true
            onlyDefinitions = false
            previousHadPipe = false
        }

        /// Whether the group's comment, run on past the group's end
        /// (`commentCloserFollows`), ended on a line WITHOUT `>` that has
        /// text after its `-->` (`comment`: what `take` returned for it):
        /// that text is outside the quote, and the quote ends there. A line
        /// without `>` is a quote's only as a paragraph's lazy line
        /// (CommonMark), and the text after a `-->` starts a paragraph of its
        /// own, so it is drawn after the quote, as beside a comment outside
        /// one (the block loop's `showText`; a container tag there is a
        /// container line). GitHub draws nothing after a comment left open
        /// in a quote (`CommentBlockReader.endsBefore`). Nothing after the
        /// `-->` keeps the quote going (`> a⏎> <!-- x⏎y -->⏎> b` is one
        /// quote). Asked by both passes (the quote branch,
        /// `DefinitionPlacement.kept`).
        func endsQuote(onUnmarked markerLine: String, closing comment: HTMLBlockSyntax.CommentBlockReader.Line?) -> Bool {
            !markerLine.hasPrefix(">") && !inComment && (comment?.shown != nil || comment?.containerTail != nil)
        }

        /// A line of the group itself (marked at the group's level; `content`
        /// is what follows the markers). Returns what the line holds when it
        /// is a line of a comment block (`CommentBlockReader.Line`: the text
        /// beside the comments, to be shown as a paragraph of its own), nil
        /// for any other line.
        @discardableResult
        mutating func take(_ content: String) -> HTMLBlockSyntax.CommentBlockReader.Line? {
            let marker = MarkdownBlockParser.markerLine(content)
            closedFormula = false
            // Under definitions only, `===` is text (CommonMark).
            let afterDefinitions = onlyDefinitions
            onlyDefinitions = false
            if let open = fence {
                // Inside the quote's fence: its closing line, or a line left
                // of its item's text, which ends the item and the fence and
                // is read as any other (`readingQuoteBody`).
                if MarkdownBlockParser.closesFence(marker, open) {
                    fence = nil
                    endsInParagraph = false
                    return nil
                }
                if !MarkdownBlockParser.isLeftOfItem(content, column: fenceColumn) {
                    endsInParagraph = false
                    return nil
                }
                fence = nil
            }
            // Inside the quote's indented code (1.17): a blank line, or one
            // that far in, is its code; no lazy line goes on with it.
            if let columns = codeColumns, !comment.isOpen {
                if MarkdownRenderer.isBlankLine(content) || MarkdownBlockParser.indentColumns(content) >= columns {
                    endsInParagraph = false
                    return nil
                }
                codeColumns = nil
            }
            // A comment block: no lazy line continues it, nor the line after
            // its `-->` (the HTML block ends with that line).
            if let line = comment.read(content, contentColumn: 0) {
                endsInParagraph = false
                inTable = false
                previousHadPipe = false
                return line
            }
            // Asked only for a fence's or a rule's shape (`takeBlockLine`).
            // Indented code: four columns past its container, no paragraph
            // open (the body's reading, `quoteBodyFences`).
            if !endsInParagraph, let columns = items.indentedCodeColumns(content) {
                codeColumns = columns
                inTable = false
                previousHadPipe = false
                items.block(startingAt: content)
                return nil
            }
            let read = items
            takeBlockLine(content, marker: marker, afterDefinitions: afterDefinitions,
                          container: read.contentColumn(owning: content))
            if fence != nil {
                items.block(startingAt: content)
            } else {
                items.read(content)
            }
            return nil
        }

        /// `take` for a line outside the quote's fence and comments;
        /// `container`: the content column of the body's item the line
        /// reaches (0: the body).
        private mutating func takeBlockLine(_ content: String, marker: String, afterDefinitions: Bool,
                                            container: @autoclosure () -> Int) {
            defer { previousHadPipe = content.contains("|") }
            if MarkdownRenderer.isBlankLine(content) {
                endsInParagraph = false
                inTable = false
                return
            }
            if let opening = MarkdownBlockParser.fenceOpening(content, containerColumn: container()) {
                fence = opening
                // Asked again only for an opening line.
                fenceColumn = container()
                endsInParagraph = false
                inTable = false
                // A fence ends a `$$` block's look-ahead (`nextMathLines`).
                formulaOpen = false
                return
            }
            if endsFormula(marker) {
                endsInParagraph = false
                inTable = false
                return
            }
            // A row; a block start ends the table (`interruptsTable`).
            if inTable, content.contains("|"), !MarkdownBlockParser.interruptsTable(content) {
                endsInParagraph = false
                return
            }
            inTable = false
            if endsInParagraph, previousHadPipe,
               marker.range(of: MarkdownTheme.tableSeparatorPattern, options: .regularExpression) != nil {
                inTable = true
                endsInParagraph = false
                return
            }
            if MarkdownBlockParser.atxHeading(content, contentColumn: container()) != nil
                || MarkdownRenderer.isThematicBreak(content, containerColumn: container()) {
                endsInParagraph = false
                return
            }
            // The underline must reach the item the paragraph is in (`> - a⏎>
            // ===` is more of the item's text), as the body reads it
            // (`MarkdownRenderer.joinSoftBreaksIndexed`).
            if endsInParagraph, !afterDefinitions, !paragraphIsHTML,
               SetextUnderline(content)?.underlines(ownerColumn: items.openParagraphColumn) == true {
                endsInParagraph = false
                return
            }
            // An item whose content is an ATX heading (a heading row): no
            // paragraph after it.
            if let innermost = MarkdownRenderer.itemMarkers(content).last,
               MarkdownBlockParser.atxHeading(String(content[innermost.contentStart...])) != nil,
               !endsInParagraph || MarkdownRenderer.canInterruptParagraph(content) {
                endsInParagraph = false
                return
            }
            // An empty item opens no paragraph (GitHub: `> -⏎b` is a quote
            // holding an empty item, then `b`); one that cannot interrupt
            // the paragraph is its text (`> a⏎> 1.`).
            if let innermost = MarkdownRenderer.itemMarkers(content).last, innermost.isEmpty,
               !endsInParagraph || MarkdownRenderer.canInterruptParagraph(content) {
                endsInParagraph = false
                return
            }
            // An HTML block's text from this line on (`makesHTMLBlockText`),
            // as the body's join reads it (`ListNesting.paragraphIsHTML`): an
            // item opening its own paragraph by its text, any other line by
            // itself — under an open paragraph as more of it, a line short
            // of an item's text column too (a lazy line, `ListNesting
            // .lazyLinesGoOn`: `> - a⏎> </pre>⏎>   ===` is the item's
            // heading "a </pre>").
            if MarkdownRenderer.isListItem(content), readsAsItem(content),
               let innermost = MarkdownRenderer.itemMarkers(content).last {
                paragraphIsHTML = MarkdownBlockParser.itemTextMakesHTMLBlock(content, innermost)
            } else if MarkdownBlockParser.endsHTMLBlockOnItsLine(content, contentColumn: container()) {
                // An HTML block that ends on its line (`<pre>x</pre>`): a block
                // of its own, as the body's join reads it (`ListNesting.text`)
                // — no lazy line goes on with it, no underline under it or
                // two lines on takes its tag into a heading.
                endsInParagraph = false
                paragraphIsHTML = false
                return
            } else if !endsInParagraph || !paragraphIsHTML {
                paragraphIsHTML = MarkdownBlockParser.makesHTMLBlockText(
                    content, contentColumn: container(), paragraphOpen: endsInParagraph)
            }
            endsInParagraph = true
        }

        /// Whether a display formula ends on the group line whose `markerLine`
        /// is `marker`, as the block loop reads a `$$` line (`mathOpening`)
        /// and the body draws it (`MarkdownRenderer.quotedBodyLines`): a
        /// formula of one line (`$$x$$`), or the closing line of a block a
        /// lone `$$` opened earlier in the group — the next line holding a
        /// `$$` (`nextMathLines`), with nothing after it. The paragraph is
        /// over after it: `> $$x$$⏎lazy` ends the quote before "lazy" and in
        /// `> $$x$$⏎> [r]: /u` the definition stands at a paragraph's start.
        /// Without this rule a formula's line was paragraph text here
        /// while the body drew a formula, so the line after it went on with
        /// a paragraph no one drew (the lazy line drawn in the quote, the
        /// definition drawn as text). A `$$` that turns out to be text (`$$x$$
        /// tail`, a block whose next `$$` has text after it) is paragraph text,
        /// as before; the block's own lines are read as they come. The line
        /// that showed such a block to be text is read again on its own, as
        /// the body reads it: `$$r` under a lone `$$` opens a block itself.
        private mutating func endsFormula(_ marker: String) -> Bool {
            if formulaOpen {
                guard let close = marker.range(of: "$$") else { return false }
                formulaOpen = false
                if marker[close.upperBound...].trimmingCharacters(in: .whitespaces).isEmpty {
                    closedFormula = true
                    return true
                }
            }
            guard marker.hasPrefix("$$") else { return false }
            if case .singleLine = MarkdownBlockParser.mathOpening(marker, nextMathLine: nil, nextMathMarker: nil) {
                return true
            }
            // No `$$` after the opening one on its line: a block, if a later
            // line closes it.
            formulaOpen = marker.dropFirst(2).range(of: "$$") == nil
            if formulaOpen { formulaOpenings += 1 }
            return false
        }
    }

    /// Whether `line` — a line without a quote marker, or what follows fewer
    /// markers than the quote has — continues the paragraph a quote ends in
    /// (CommonMark laziness): it is not blank and starts no block. Checked as
    /// cmark does, against the DOCUMENT, not the paragraph: any list item ends
    /// the quote (`2. b` too), and so does a lone HTML tag; `===`, an indented
    /// line, a pipe row or `<span>` text continue it (GitHub, gh api markdown).
    /// Our own block starts end it as well: a picture line (Markdown or HTML)
    /// and `$$` stay the picture and the formula they are everywhere else.
    private func continuesQuoteLazily(_ line: String, htmlImageLine: Bool,
                                      references: [String: String]) -> Bool {
        if Self.isLineBreakLine(line) { return true }
        guard !htmlImageLine, Self.startsNoBlock(line) else { return false }
        if InlineSyntaxScanner.standaloneImages(in: line[...], references: references) != nil { return false }
        return true
    }

    /// A line of nothing but `<br>` tags (`HTMLBlockSyntax.lineBreakCount`):
    /// inline HTML in the paragraph above it, so a LAZY line of a quote's or
    /// a footnote's open paragraph (CommonMark: a lone tag, HTML block kind
    /// 7, cannot interrupt a paragraph, a lazy one either; markdown-it-py;
    /// else `> a⏎<br>⏎b` and `[^1]: a⏎<br>⏎b` ended there) — a
    /// break inside it, as in an item (`- a⏎<br>⏎b`) and as `> a⏎> <br>⏎> b`
    /// is drawn. Asked by every reader of such laziness: the quote branch
    /// (`continuesQuoteLazily`), the definitions pre-pass
    /// (`DefinitionPlacement.continuesQuoteLazily`) and the footnote body
    /// (`FootnoteDefinitionBody.take`).
    static func isLineBreakLine(_ line: String) -> Bool {
        HTMLBlockSyntax.lineBreakCount(line[...]) != nil
    }

    /// Whether a block starts on `line`, which ends a table's body: GitHub
    /// closes a table for any block start — a fence, a quote, an ATX
    /// heading, a list item, an HTML block (gfm/h2_*.html) — and `$$` opens
    /// a formula here. A fence or `$$` line taken as a row disagreed with the
    /// definition pre-pass (`VerbatimRegions`), which reads it as a block.
    static func interruptsTable(_ line: String) -> Bool {
        !startsNoBlock(line) || markerLine(line).hasPrefix(">")
    }

    /// Whether `line`, right under paragraph text, would go on with that
    /// paragraph in the block loop: a Setext underline, a list item that
    /// may not interrupt a paragraph (`1984. y`), or plain text. Where a
    /// footnote definition stood between the two, GitHub starts afresh
    /// (the definition ended the paragraph), so the pre-pass leaves a blank
    /// line there.
    static func wouldContinueParagraph(_ line: String) -> Bool {
        let marker = markerLine(line)
        if SetextUnderline(line)?.underlines(ownerColumn: 0) == true {
            return true
        }
        if MarkdownRenderer.isListItem(line) { return !MarkdownRenderer.canInterruptParagraph(line) }
        return startsNoBlock(line) && !marker.hasPrefix(">")
    }

    /// CommonMark's part of `continuesQuoteLazily`: not blank, and no block
    /// starts on the line (fence, `$$`, ATX heading, rule, list item, HTML
    /// block) — checked against the document, as cmark does. `contentColumn`:
    /// the content column of the item that owns the line (`atxHeading`), 0
    /// outside lists. `underParagraph`: the line stands under paragraph text
    /// it may go on with, so only an HTML block that may interrupt one
    /// starts on it (kind 7 cannot: `ListNesting.read` in a quote's body).
    static func startsNoBlock(_ line: String, contentColumn: Int = 0, underParagraph: Bool = false) -> Bool {
        guard !isBlank(line) else { return false }
        let marker = markerLine(line)
        if fenceOpening(line, containerColumn: contentColumn) != nil || startsMathBlock(marker) { return false }
        if atxHeading(line, contentColumn: contentColumn) != nil { return false }
        // A list item, empty ones too (`-`, `1.`): checked against the
        // document, an empty item starts a list (`> a⏎1.` is a quote and an
        // empty item, GitHub).
        if MarkdownRenderer.isThematicBreak(line, containerColumn: 0) || MarkdownRenderer.isListItem(line) {
            return false
        }
        if startsHTMLBlock(line, marker: marker, interruptingParagraph: underParagraph) { return false }
        // A footnote definition starts a block (GFM): `> > a` then
        // `> [^m]: note` is the outer quote's footnote, not lazy text — within
        // three columns of its container only (`footnoteDefinitionStart`, on
        // the line trimmed once above).
        if startsWithinContainer(line, containerColumn: contentColumn), footnoteDefinition(in: marker) != nil {
            return false
        }
        return true
    }

    /// Whether the definition pre-pass may take a LINK definition out on the
    /// next line: not where it would continue a paragraph. CommonMark: a
    /// link definition cannot interrupt a paragraph; GitHub keeps such a
    /// line as the paragraph's text — a list item's, a table's (its rows run
    /// on) and a quote's lazy line included. (A footnote definition may
    /// interrupt one, GitHub: the pre-pass takes those wherever they stand
    /// outside fenced code.)
    struct DefinitionPlacement {
        private(set) var paragraphOpen = false
        /// The open paragraph began on an item line whose text is no
        /// paragraph (`MarkdownBlockParser.itemTextIsParagraph`: a comment, a
        /// quote, pictures only): a Setext underline under it is that
        /// paragraph's text, never the item's heading row, as the block loop
        /// reads it — so a definition after it stays text
        /// (`- > q⏎  ===⏎  [x]: url`, GitHub).
        private var itemTextIsBlock = false
        /// The quote group being read, grouped as the block loop groups it:
        /// what its lines end in (`QuoteTip`) and its `>` count. A line with
        /// more markers opens a nested quote, a new group; one with fewer
        /// goes on lazily or starts a new group.
        private var quote: QuoteTip?
        private var quoteLevel = 0
        /// Counts the quote groups begun, so a reader can tell where one ends
        /// and the next begins (`quoteLine`).
        private var quoteGroup = 0
        /// The line `kept` last read, when it is a line of a quote group's
        /// body: its text as the block loop's group reads it (`quoteLineText`
        /// after the markers, a lazy line as written, a deeper `>` in the
        /// group's comment after the group's own markers), the group's level
        /// and which group it is. Nil for any other line. The footnote
        /// numbering reads a quote through it (`FootnoteNumbering
        /// .keepQuoted`), so a reference is read where the quote draws it.
        private(set) var quoteLine: (text: String, level: Int, group: Int)? {
            didSet {
                #if DEBUG
                if let quoteLine { trace?.prePassQuoteGroups[tracedLine] = quoteLine.group }
                #endif
            }
        }
        #if DEBUG
        /// Tests: the trace a quote line's group is recorded in and the
        /// source line being read (`NestingTrace.prePassQuoteGroups`).
        var trace: NestingTrace?
        var tracedLine = 0
        #endif
        /// Set by the pre-pass before each line, asked only while the quote
        /// is in a comment: the line or a later one holds a `-->`, so the
        /// comment runs on past the group's end (the block loop's rule).
        var commentRunsOn = false

        /// The quote group being read is inside a comment block.
        var inQuoteComment: Bool { quote?.inComment == true }
        /// A quote is open (its last line was read into `quote`).
        var inQuote: Bool { quote != nil }

        /// The line is the text of the quote's comment, whatever it looks
        /// like (`commentRunsOn`): no definition, no block, `kept` takes it.
        var continuesQuoteComment: Bool { inQuoteComment && commentRunsOn }

        /// A line of a fenced code or `$$` block (`VerbatimRegions`).
        mutating func verbatim() {
            paragraphOpen = false
            quote = nil
        }

        /// The last line of an HTML heading (`htmlHeading`), which `kept`
        /// read as paragraph text: a block row, as an ATX heading's line —
        /// no paragraph is open after it, so `===` below it is text and a
        /// definition may stand on the next line.
        mutating func headingRow() {
            paragraphOpen = false
            itemTextIsBlock = false
        }

        /// A definition the pre-pass took out: it ends what came before.
        mutating func definition() {
            paragraphOpen = false
            quote = nil
        }

        /// A line without `>` that the block loop's quote branch never takes
        /// lazily — a picture line (`continuesQuoteLazily`): the quote is
        /// over before it, and the line is read as any other.
        mutating func endQuote() {
            quote = nil
        }

        /// What `readQuotedFormulaAhead` found for one `$$` block of a
        /// quote group (its group and `QuoteTip.formulaOpenings`): whether a
        /// later line of that group closes it.
        private var quotedFormula: (group: Int, opening: Int, closes: Bool)?

        /// The quote group's open `$$` block is closed by a later line of the
        /// group (`readQuotedFormulaAhead`): the lines up to there are the
        /// formula's, a definition among them its text.
        private var inClosedFormula: Bool {
            guard let tip = quote, tip.formulaOpen, let known = quotedFormula else { return false }
            return known.group == quoteGroup && known.opening == tip.formulaOpenings && known.closes
        }

        /// Before source line `index` of `lines` is asked for a definition:
        /// when the quote group has a `$$` block open (`QuoteTip.formulaOpen`)
        /// finds out, once per block, whether a later line of the group
        /// closes it, as the body pairs `$$` lines (`mathOpening`'s
        /// look-ahead): then the lines up to there are the formula's, so a
        /// definition there is its text (`> $$⏎>⏎> [r]: /u⏎> $$` is the
        /// formula "[r]: /u", as the page's `$$⏎⏎[r]: /u⏎$$`; else
        /// the definition was taken, `[a][r]` linked and the quote drawn
        /// empty). A footnote definition, which may interrupt a paragraph, is
        /// asked about on the block's own paragraph lines too: `> $$⏎> [^1]:
        /// y⏎> $$` is the formula "[^1]: y", as the page's `$$⏎[^1]: y⏎$$`
        /// (else the note was taken, "x[^1]" above linked
        /// to it and the quote drawn empty). Without a closer a definition
        /// is one, as on the page (`$$⏎[^1]: y` is text and a note). The
        /// answer reads the group on a copy, line by line, from here to the
        /// next line holding `$$` (`nextMath`, the document's
        /// `nextMathLines`), stopping where the group ends (a line
        /// without `>` for which `endsQuoteRun` is true ends it as the reader
        /// does: the main pre-pass's picture lines) — each line read for one
        /// block at most, since no `$$` line stands between a block's opening
        /// and that closer.
        mutating func readQuotedFormulaAhead(at index: Int, in lines: [String], nextMath: [Int?],
                                             endsQuoteRun: (Int) -> Bool = { _ in false }) {
            guard let tip = quote, tip.formulaOpen else { return }
            if let known = quotedFormula, known.group == quoteGroup, known.opening == tip.formulaOpenings { return }
            var closes = false
            if let closer = lines[index].contains("$$") ? index : nextMath[index] {
                var probe = self
                #if DEBUG
                probe.trace = nil
                #endif
                let group = quoteGroup
                for at in index...closer {
                    let line = lines[at]
                    if !MarkdownBlockParser.quoteMarkerLine(line).hasPrefix(">"),
                       !(MarkdownBlockParser.isLineBreakLine(line) && probe.continuesQuoteLazily(line)),
                       endsQuoteRun(at) {
                        break
                    }
                    probe.kept(line)
                    guard let read = probe.quote, probe.quoteGroup == group else { break }
                    if at == closer { closes = read.closedFormula }
                }
            }
            quotedFormula = (quoteGroup, tip.formulaOpenings, closes)
        }

        /// What a LINK definition on the next line (its `markerLine`) would
        /// be read from, or nil where none may stand: the line itself where
        /// no paragraph is open; what follows a quote line's markers where
        /// the line starts a paragraph of its quote (GitHub: `> [x]: url`
        /// defines `x` and leaves the quote empty) — a new quote, a deeper
        /// one opened under the quote's text (`> a`, then `>> [x]: url`), or
        /// a line of the group after no open paragraph. Not lazy text, nor
        /// in the quote's fence or table.
        /// Whether `line`, without `>`, goes on with the open paragraph of
        /// the quote just read, lazily — as `kept` takes it and as the
        /// block loop's quote branch does (`continuesQuoteLazily`), which
        /// never lets indented code start on it: `> - a⏎␣␣␣␣***` is the
        /// item's text "a ***", and a definition after it is more of it.
        func continuesQuoteLazily(_ line: String) -> Bool {
            guard let tip = quote, tip.endsInParagraph,
                  !MarkdownBlockParser.markerLine(line).hasPrefix(">") else { return false }
            return MarkdownBlockParser.isLineBreakLine(line) || MarkdownBlockParser.startsNoBlock(line)
        }

        /// The column a definition on a quote line of `level` whose text is
        /// `content` counts from: the quote's content (0), or the text of
        /// the quoted list item the line is in; 0 for a line of another
        /// group. A definition starts within three columns of it, as every
        /// block start (`startsWithinContainer`).
        private func containerColumn(level: Int, content: Substring) -> Int {
            level == quoteLevel ? quote?.itemColumn(owning: String(content)) ?? 0 : 0
        }

        func linkDefinitionText(_ marker: String) -> String? {
            guard marker.hasPrefix(">") else {
                // A lazy line of a quote paragraph of definitions only: another.
                if let tip = quote, tip.endsInParagraph {
                    return tip.onlyDefinitions && MarkdownBlockParser.startsNoBlock(marker) ? marker : nil
                }
                return paragraphOpen ? nil : marker
            }
            let (level, content) = Self.quoteMarkers(of: marker)
            // `>␣␣␣␣␣[r]: url` is the quote's indented code, or lazy text.
            guard MarkdownBlockParser.startsWithinContainer(
                String(content), containerColumn: containerColumn(level: level, content: content)) else { return nil }
            let text = MarkdownBlockParser.markerLine(String(content))
            switch step(level: level, content: String(content)) {
            case .same:
                // A deeper `>` inside the quote's fence is a line of the
                // group, that fence's code (`step`): no definition there.
                return quote?.admitsDefinition == true && !inClosedFormula ? text : nil
            case .lazy:
                return quote?.onlyDefinitions == true ? text : nil
            case .newGroup:
                return text
            }
        }

        /// What a FOOTNOTE definition on a quote line (its `markerLine`)
        /// would be read from: what follows its markers. A footnote
        /// definition may interrupt a paragraph (GitHub), so anywhere in the
        /// quote but in its fence, or in a `$$` block a later line of the
        /// group closes (`inClosedFormula`, as a link definition). Nil for
        /// any other line: the pre-pass reads a line without markers whole.
        func footnoteDefinitionText(_ marker: String) -> String? {
            guard marker.hasPrefix(">") else { return nil }
            let (level, content) = Self.quoteMarkers(of: marker)
            if let tip = quote, tip.inFence || tip.inComment, level >= quoteLevel { return nil }
            if level == quoteLevel, inClosedFormula { return nil }
            // `>␣␣␣␣␣[^n]: N` is the quote's indented code, or lazy text.
            guard MarkdownBlockParser.footnoteDefinitionStart(
                String(content), containerColumn: containerColumn(level: level, content: content)) != nil
            else { return nil }
            return MarkdownBlockParser.markerLine(String(content))
        }

        /// A link or footnote definition taken out of `marker` (a
        /// `markerLine`). Out of a quote line, it opens a paragraph of that
        /// quote — of definitions only, which draws nothing and which a lazy
        /// line continues in the quote (GitHub) — and the line stays for the
        /// block loop as a marker: true. A lazy link definition after such a
        /// paragraph goes on with it; any other definition ends what came
        /// before.
        mutating func definitionTaken(_ marker: String) -> Bool {
            if marker.hasPrefix(">") {
                let (level, content) = Self.quoteMarkers(of: marker)
                var tip = quote ?? QuoteTip()
                if step(level: level, content: String(content)) == .newGroup {
                    tip = QuoteTip()
                    quoteLevel = level
                    quoteGroup += 1
                }
                tip.takeDefinition()
                quote = tip
                paragraphOpen = true
                return true
            }
            if let tip = quote, tip.endsInParagraph, tip.onlyDefinitions { return false }
            definition()
            return false
        }

        /// How a quote line goes on from the group being read — the block
        /// loop's grouping (lazy: fewer markers, continuing its paragraph).
        private enum QuoteStep { case same, lazy, newGroup }

        private func step(level: Int, content: String) -> QuoteStep {
            guard let tip = quote else { return .newGroup }
            // A deeper `>` inside the group's comment is its text, inside its
            // fence its code (`QuoteTip`; the block loop reads them so too).
            if level == quoteLevel || (level > quoteLevel && (tip.inComment || tip.inFence)) { return .same }
            // As the block loop's fewer-markers line (`continuesQuoteLazily`):
            // a `<br>` line goes on with the paragraph too (else the
            // passes split `> > a⏎> <br>⏎> > [x]: u` differently, and the
            // pre-pass took the definition the quote draws).
            if level < quoteLevel, tip.endsInParagraph,
               MarkdownBlockParser.isLineBreakLine(content) || MarkdownBlockParser.startsNoBlock(content) {
                return .lazy
            }
            return .newGroup
        }

        /// A quote line's `>` count and what follows its markers (each `>`
        /// with one optional space after it).
        static func quoteMarkers(of marker: String) -> (level: Int, content: Substring) {
            var content = marker[...]
            var level = 0
            while content.hasPrefix(">") {
                content = content.dropFirst()
                level += 1
                if content.hasPrefix(" ") { content = content.dropFirst() }
            }
            return (level, content)
        }

        /// What follows the first `level` markers of a quote line (each `>`
        /// with one optional space after it): a group line's content as the
        /// group of that level reads it — the block loop and `kept` alike.
        static func quoteContent(of marker: String, level: Int) -> Substring {
            var content = marker[...]
            for _ in 0..<level where content.hasPrefix(">") {
                content = content.dropFirst()
                if content.hasPrefix(" ") { content = content.dropFirst() }
            }
            return content
        }

        /// Any other line, kept for the block loop. Returns what a quote line
        /// holds when it is a line of a comment block in its quote
        /// (`QuoteTip.take`), nil otherwise: the block loop shows only the
        /// text beside the comments, so only that counts for footnotes.
        @discardableResult
        /// `ownerColumn`: the content column of the item the open paragraph
        /// is in (`ListNesting.openParagraphColumn`, read before this line),
        /// which a Setext underline must reach, as in the block loop;
        /// `containerColumn`: that of the item the line reaches
        /// (`ListNesting.contentColumn(owning:)`), which a rule's indent
        /// counts from (`MarkdownRenderer.isThematicBreak(_:containerColumn:)`);
        /// `underHTMLText`: the open paragraph is an HTML block's text
        /// (`ListNesting.openParagraphIsHTML`, read before this line), so an
        /// underline is that block's next line, as the block loop reads it
        /// (`setextParagraph`), and a definition after it stays text (`<hr>⏎
        /// ===⏎[x]: url`: CommonMark's HTML block runs to the blank line). The
        /// nesting's own answer, so a line the page takes (a picture, a
        /// wrapper, a `<details>` line) is read here as there.
        mutating func kept(_ line: String, ownerColumn: Int = 0, containerColumn: Int = 0,
                           underHTMLText: Bool = false) -> HTMLBlockSyntax.CommentBlockReader.Line? {
            quoteLine = nil
            if continuesQuoteComment, var tip = quote {
                let marker = MarkdownBlockParser.quoteMarkerLine(line)
                let comment = tip.take(String(Self.quoteContent(of: marker, level: quoteLevel)))
                if tip.endsQuote(onUnmarked: marker, closing: comment) {
                    // The text after its `-->` is outside the quote: a
                    // paragraph of its own, as beside a comment (`verbatim`).
                    verbatim()
                    return comment
                }
                quote = tip
                paragraphOpen = tip.endsInParagraph
                return comment
            }
            if MarkdownRenderer.isBlankLine(line) {
                paragraphOpen = false
                quote = nil
                return nil
            }
            let marker = MarkdownBlockParser.quoteMarkerLine(line)
            if marker.hasPrefix(">") {
                let (level, content) = Self.quoteMarkers(of: marker)
                var tip = quote ?? QuoteTip()
                var comment: HTMLBlockSyntax.CommentBlockReader.Line?
                var text = MarkdownBlockParser.quoteLineText(content, of: line)
                // `tip` (the group's own reader when `quote` is set) asks, so
                // what its items asked is kept for its `take`.
                if level == quoteLevel, quote != nil, tip.readsAsCodeLine(content) {
                    // A line of the quote's fence is code: its own tabs stay,
                    // as the quote branch keeps them (`expandingQuoteTabs`).
                    let code = MarkdownBlockParser.quoteMarkerLine(line, codeLine: true)
                    text = MarkdownBlockParser.quoteLineText(Self.quoteContent(of: code, level: level), of: line)
                }
                switch step(level: level, content: String(content)) {
                case .same:
                    if level > quoteLevel {
                        // A deeper `>` inside the group's comment is its
                        // text, inside its fence its code.
                        text = String(Self.quoteContent(of: marker, level: quoteLevel))
                    }
                    comment = tip.take(String(level > quoteLevel ? Self.quoteContent(of: marker, level: quoteLevel)
                                                                 : content))
                case .lazy:
                    tip.takeLazy()
                    text = MarkdownBlockParser.lazyQuoteLine(text)
                case .newGroup:
                    tip = QuoteTip()
                    comment = tip.take(String(content))
                    quoteLevel = level
                    quoteGroup += 1
                }
                quote = tip
                paragraphOpen = tip.endsInParagraph
                quoteLine = (text, quoteLevel, quoteGroup)
                return comment
            }
            if var tip = quote, tip.endsInParagraph,
               MarkdownBlockParser.isLineBreakLine(line) || MarkdownBlockParser.startsNoBlock(line) {
                tip.takeLazy()
                quote = tip
                paragraphOpen = true
                quoteLine = (MarkdownBlockParser.lazyQuoteLine(line), quoteLevel, quoteGroup)
                return nil
            }
            quote = nil
            if MarkdownBlockParser.atxHeading(line, contentColumn: containerColumn) != nil
                || MarkdownRenderer.isThematicBreak(line, containerColumn: containerColumn)
                // An item's own (first) paragraph too: its underline at the
                // item's text makes it the item's heading row — unless
                // the item line's text is a block (`itemTextIsBlock`).
                || (paragraphOpen && !itemTextIsBlock && !underHTMLText
                    && SetextUnderline(line)?.underlines(ownerColumn: ownerColumn) == true) {
                paragraphOpen = false
                return nil
            }
            // An HTML block that ends on its line (`<pre>x</pre>`): no
            // paragraph is open after it, so a definition may stand on the
            // next line, as the nesting reads it (`ListNesting.text`).
            if MarkdownBlockParser.endsHTMLBlockOnItsLine(line, contentColumn: containerColumn) {
                paragraphOpen = false
                itemTextIsBlock = false
                return nil
            }
            if !paragraphOpen { itemTextIsBlock = false }
            // An item opens its own paragraph where it may interrupt the open
            // one, or where it is outside the open paragraph's item
            // (`ListNesting.itemLeavesParagraph`: `1. a⏎⏎   b⏎2. x`).
            if MarkdownRenderer.isListItem(line),
               !paragraphOpen || MarkdownRenderer.canInterruptParagraph(line)
                || MarkdownBlockParser.indentColumns(line) < ownerColumn {
                // Its first content a heading (`- ## h`): no paragraph.
                if MarkdownBlockParser.itemHeading(line) != nil {
                    paragraphOpen = false
                    itemTextIsBlock = false
                    return nil
                }
                itemTextIsBlock = !MarkdownBlockParser.itemTextIsParagraph(line)
            }
            paragraphOpen = true
            return nil
        }

        /// The line just kept opened an EMPTY list item (`ListNesting
        /// .awaitsItemContent`): no paragraph is open after it, so a link
        /// definition may follow (`-⏎[x]: url` defines `x`, GitHub).
        mutating func emptyItemOpened() {
            paragraphOpen = false
        }
    }

    /// CommonMark's HTML block starts (kinds 1-7), as far as a lazy line needs
    /// them: `<!X…`/`<?…`/`<![CDATA[` (`declarationBlock`), a block-level or
    /// raw tag (`<div`, `</p>`, `<pre`), or a line that is one complete tag
    /// (`HTMLBlockSyntax.isCompleteTag`, one byte reading).
    /// `<span>text` and `<!x>` are inline text.
    /// `marker` is `markerLine(line)`, which the callers have.
    ///
    /// A comment (kind 2) is decided by the one rule on the LINE
    /// (`HTMLBlockSyntax.commentStart`, column 0: these callers ask about
    /// the line as given): `    <!--` or a tab before it is not a start, so
    /// `> quoted⏎    <!-- note --> continued` stays one quote paragraph, as
    /// on GitHub. The other kinds are read on the marker, as before.
    ///
    /// Kind 1 starts only at an OPENING tag (`<pre`, `<script`, `<style`,
    /// `<textarea`): `</pre>` is a closing tag of no kind-6 name, so it is
    /// read as kind 7 — no paragraph's end, a block of its own only where no
    /// paragraph is open (CommonMark, markdown-it). Without that rule
    /// the "/" was dropped for every name, so `text⏎</pre>⏎===` ended the
    /// paragraph at `</pre>` on the page and drew "text" and the text
    /// "</pre> ===", where the quote drew the heading "text </pre>".
    static func startsHTMLBlock(_ line: String, marker: String, interruptingParagraph: Bool = false) -> Bool {
        htmlBlockKind(line, marker: marker, readsLoneTag: !interruptingParagraph) != nil
    }

    /// Whether `line` is a lone tag: HTML block kind 7 (one complete tag
    /// alone on its line: `<span>`, `</pre>`, `<br>`) and no kind that may
    /// interrupt a paragraph — `startsHTMLBlock(line, marker: marker)` and
    /// not `startsHTMLBlock(line, marker: marker, interruptingParagraph:
    /// true)`, in ONE reading of the line (1.18: a quote's items ask it of
    /// every line that may be one, `QuoteBodyItems`, and asked twice it was
    /// read twice). `marker` is `markerLine(line)`.
    static func startsLoneTag(_ line: String, marker: String) -> Bool {
        htmlBlockKind(line, marker: marker, readsLoneTag: true) == .loneTag
    }

    /// The HTML blocks a line may start, as `startsHTMLBlock` tells them apart.
    private enum HTMLBlockKind {
        /// Kinds 1-6: a raw or block-level tag, a comment, a declaration.
        /// They may interrupt a paragraph.
        case interrupting
        /// Kind 7: a line that is one complete tag. It cannot.
        case loneTag
    }

    /// The one reading behind `startsHTMLBlock` and `startsLoneTag`: the
    /// kind of HTML block `line` starts, nil for none; kind 7 is read only
    /// when `readsLoneTag` (under a paragraph it starts nothing).
    private static func htmlBlockKind(_ line: String, marker: String, readsLoneTag: Bool) -> HTMLBlockKind? {
        guard marker.hasPrefix("<") else { return nil }
        #if DEBUG
        htmlBlockStartReads.add()
        #endif
        if HTMLBlockSyntax.opensComment(marker[...]) {
            return HTMLBlockSyntax.commentStart(in: line) != nil ? .interrupting : nil
        }
        // Kinds 3-5 (`<?`, `<!X`, `<![CDATA[`): the one reading.
        if declarationBlock(marker) != nil { return .interrupting }
        // Kinds 1 and 6: a block-level tag's name, then a space, a tab, `>`,
        // `/>` or the line's end.
        guard let tag = leadingTagName(marker) else { return nil }
        if endsTagName(tag.rest, selfClosing: true), htmlBlockTags.contains(tag.name),
           !(tag.closing && rawHTMLTags.contains(tag.name)) { return .interrupting }
        // Kind 7 (a line that is one complete tag) cannot interrupt a paragraph.
        return readsLoneTag && HTMLBlockSyntax.isCompleteTag(marker[...]) ? .loneTag : nil
    }

    /// The tag name a line starts with — `marker`, the line from its `<` —
    /// as the start conditions of HTML blocks 1 and 6 read it, over BYTES
    /// as CommonMark's grammar is written: `<`, `/` for a closing tag (every
    /// `/`, as QuickMD has always read it), an ASCII letter, then ASCII
    /// letters, digits and `-`; lowercased, with whether it closes and the
    /// bytes after it (`endsTagName`). Nil when no name follows. Read over
    /// Characters until 1.18, a name took U+212A KELVIN SIGN for the `k` it
    /// lowercases to (`<trac\u{212A}>` was `<track>`, kind 6).
    private static func leadingTagName(_ marker: String)
        -> (name: String, closing: Bool, rest: Substring.UTF8View)? {
        let utf8 = marker.utf8
        func isLetter(_ byte: UInt8) -> Bool {
            (byte | 0x20) >= UInt8(ascii: "a") && (byte | 0x20) <= UInt8(ascii: "z")
        }
        var index = utf8.startIndex
        guard index < utf8.endIndex, utf8[index] == UInt8(ascii: "<") else { return nil }
        utf8.formIndex(after: &index)
        var closing = false
        while index < utf8.endIndex, utf8[index] == UInt8(ascii: "/") {
            closing = true
            utf8.formIndex(after: &index)
        }
        guard index < utf8.endIndex, isLetter(utf8[index]) else { return nil }
        let start = index
        while index < utf8.endIndex, isLetter(utf8[index]) || utf8[index] == UInt8(ascii: "-")
                || (UInt8(ascii: "0")...UInt8(ascii: "9")).contains(utf8[index]) {
            utf8.formIndex(after: &index)
        }
        return (String(decoding: utf8[start..<index], as: UTF8.self).lowercased(), closing, utf8[index...])
    }

    /// Whether the bytes after a tag's name (`leadingTagName`) let it start
    /// HTML block 1 (`selfClosing` false) or 6: a space, a tab, `>`, `/>`
    /// (kind 6 only) or nothing. Bytes: read as Characters, a space, `>` or
    /// `/>` carrying a combining mark was none of them (`<div ◌́x>`: " ◌́" is
    /// ONE Character), so the line fell to the lone-tag reading where
    /// CommonMark starts kind 6, which interrupts a paragraph (1.18).
    private static func endsTagName(_ rest: Substring.UTF8View, selfClosing: Bool) -> Bool {
        var bytes = rest.makeIterator()
        guard let byte = bytes.next() else { return true }
        switch byte {
        case UInt8(ascii: " "), UInt8(ascii: "\t"), UInt8(ascii: ">"):
            return true
        case UInt8(ascii: "/"):
            return selfClosing && bytes.next() == UInt8(ascii: ">")
        default:
            return false
        }
    }

    /// The HTML block `line` starts, as the list nesting reads it
    /// (`ListNesting.readIndentedCode`; 1.17):
    /// nil when none starts, else whether it runs to the next blank line.
    /// Kinds 1, 6 and 7 (`startsHTMLBlock`; kind 7 cannot interrupt
    /// `paragraphOpen`, kinds 1 and 6 can); kinds 2-5 (comments, `<!X`,
    /// `<?`) end at their own closers, which the comment branch reads as
    /// blocks of their own: nil. Up to three columns past `contentColumn`
    /// (four more are code or paragraph text). It runs to the next blank
    /// line — in which no line is top-level indented code — unless it is
    /// kind 1 (`<pre`, `<script`, `<style`, `<textarea`) with its closing
    /// tag on the same line: GitHub ends kind 1 at that tag wherever it is,
    /// this at the blank line (a `<pre>` over several lines right above an
    /// indented line, rare). A line that does not start with `<` after its
    /// indentation costs a byte scan.
    static func htmlBlockStart(_ line: String, contentColumn: @autoclosure () -> Int,
                               paragraphOpen: Bool) -> Bool? {
        let utf8 = line.utf8
        var index = utf8.startIndex
        var columns = 0
        while index < utf8.endIndex, utf8[index] == UInt8(ascii: " ") || utf8[index] == UInt8(ascii: "\t") {
            columns += utf8[index] == UInt8(ascii: "\t") ? 4 - columns % 4 : 1
            index = utf8.index(after: index)
        }
        guard index < utf8.endIndex, utf8[index] == UInt8(ascii: "<"), columns < contentColumn() + 4 else { return nil }
        let marker = markerLine(line)
        if HTMLBlockSyntax.opensComment(marker[...]) || declarationBlock(marker) != nil { return nil }
        guard startsHTMLBlock(line, marker: marker, interruptingParagraph: paragraphOpen) else { return nil }
        // The name as the start conditions read it (`leadingTagName`, bytes):
        // one reading of a tag's name, never a second one over Characters.
        guard let tag = leadingTagName(marker), !tag.closing, rawHTMLTags.contains(tag.name) else { return true }
        return marker.range(of: "</\(tag.name)>", options: .caseInsensitive) == nil
    }

    /// Whether `line` makes the paragraph it starts (`paragraphOpen` false)
    /// or goes on with (true) an HTML block's text: it opens an HTML block
    /// that runs on to the next blank line, as `htmlBlockStart` reads it —
    /// kinds 1, 6 and 7 where no paragraph is open, kinds 1 and 6 under
    /// paragraph text (kind 7 cannot interrupt one). A Setext underline
    /// under such a paragraph is the block's next line, drawn as that
    /// block's lines are drawn — never a heading, never a Contents entry
    /// (else `text⏎<hr>⏎===` drew the heading "<hr>",
    /// `> text⏎> <hr>⏎> ===` the heading "text <hr>"). The ONE rule of every
    /// reader of an underline under a paragraph: `ListNesting.paragraphIsHTML`
    /// (the block loop, the definitions pre-pass, a quote's join;
    /// `DefinitionPlacement` asks the nesting it walks with, so the two never
    /// disagree) and `QuoteTip`, which reads a quote's lines on its own.
    ///
    /// No such start:
    /// - a line the page takes whole (`takesHTMLLine`: a picture, a layout
    ///   wrapper such as `<div>`, `<br>` tags, a `<details>` line). The
    ///   page draws no HTML block there and what follows is Markdown
    ///   (`<div>⏎text⏎===` and `<img src="x">⏎text⏎===` are headings "text");
    ///   a quote reads it the same way, so it has a heading wherever its
    ///   page twin has one — but it draws such a tag as text, and the tag
    ///   stays in that heading's title (`> <div>⏎> text⏎> ===` is the
    ///   heading "<div>⏎text", the page's "text");
    /// - a kind-1 block closed on its own line (`<pre>x</pre>`): a block of
    ///   its own, no paragraph's text at all (`endsHTMLBlockOnItsLine`);
    /// - `</pre>`, `</script>`, `</style>`, `</textarea>` under paragraph
    ///   text: kind 1 starts only at the opening tag (`startsHTMLBlock`), so
    ///   such a line is kind 7 and goes on with the paragraph
    ///   (`text⏎</pre>⏎---` is the heading "text </pre>", on the page, in
    ///   an item and in a quote alike; markdown-it);
    /// - kinds 2-5 (comments, `<!X`, `<?`, `<![CDATA[`): comments are blocks
    ///   of their own, the others are read as before.
    /// A line not starting with `<` after its indentation costs a byte scan.
    static func makesHTMLBlockText(_ line: String, contentColumn: @autoclosure () -> Int, paragraphOpen: Bool) -> Bool {
        guard htmlBlockStart(line, contentColumn: contentColumn(), paragraphOpen: paragraphOpen) == true else { return false }
        return HTMLBlockSyntax.lineBreakCount(line[...]) == nil && !takesHTMLLine([line], at: 0)
    }

    /// Whether `line` is an HTML block that ends on its own line: kind 1
    /// (`<pre`, `<script`, `<style`, `<textarea`) with its closing tag on it
    /// (`<pre>x</pre>`, `<pre>x</pre> tail`), up to three columns past
    /// `contentColumn` (`htmlBlockStart` answers false). Such a line ends
    /// the paragraph above it (kind 1 interrupts one), is no paragraph's
    /// text, and the next line starts afresh (CommonMark, markdown-it): no
    /// underline under it or two lines on makes its tag a heading's title,
    /// no lazy line goes on with it, a definition may follow it. The ONE
    /// test of every reader of such a line: `ListNesting.text` (the block
    /// loop, which draws it as a text row of its own, the definitions
    /// pre-pass, a quote's join), `QuoteTip` and `DefinitionPlacement`.
    /// Without it `<pre>x</pre>⏎text⏎===` was the heading
    /// "<pre>x</pre> text", its tag in Contents. An item whose own text is
    /// such a block (`- <pre>x</pre>`) is the item's text, as every block
    /// opened there (`itemTextMakesHTMLBlock`): no heading row either.
    static func endsHTMLBlockOnItsLine(_ line: String, contentColumn: @autoclosure () -> Int) -> Bool {
        htmlBlockStart(line, contentColumn: contentColumn(), paragraphOpen: true) == false
    }

    /// Whether a lazy Setext underline goes onto the quote group line `line`
    /// above it (the quote branch's `appendLazyGroupLine`): not where words
    /// after that line — its text, an item's text after the marker — change
    /// what every reader of an underline takes it for:
    /// - a lone tag (HTML block kind 7) that made the paragraph an HTML
    ///   block's text (`underHTMLText`: the group's `QuoteTip` before the
    ///   underline): `<span> ===` is no lone tag, so `> <span>⏎ ===⏎> ---`
    ///   drew the heading `> <span>⏎> ===⏎> ---` never does;
    /// - a line the page takes whole (`takesHTMLLine`) other than `<br>`
    ///   tags: `</div> ===` opens a block where `</div>` was taken, so `>
    ///   </div>⏎ ===⏎> b⏎> ---` lost its heading "</div> === b").
    ///   `<br> ===` stays the break and the text it was.
    /// There the underline stays a line of its own, as written: the body's
    /// join reads no underline there (`ListNesting.paragraphIsHTML`, its
    /// `takesHTMLLine` guard) and draws it as the next soft-broken line —
    /// the same text, no escape to show in a title or a code span. Any
    /// other line reads the same with it (an HTML block's later line, a
    /// kind 1 or 6 line, text), so it goes on as before.
    static func takesLazyUnderline(_ line: String, underHTMLText: Bool) -> Bool {
        guard line.utf8.contains(UInt8(ascii: "<")) else { return true }
        var text = line
        if let innermost = MarkdownRenderer.itemMarkers(line).last {
            text = String(line[innermost.textStart...])
        }
        if underHTMLText, htmlBlockStart(text, contentColumn: 0, paragraphOpen: true) == nil,
           htmlBlockStart(text, contentColumn: 0, paragraphOpen: false) != nil {
            return false
        }
        return !takesHTMLLine([text], at: 0) || HTMLBlockSyntax.lineBreakCount(text[...]) != nil
    }

    /// `makesHTMLBlockText` for the text of the item line `line` whose
    /// innermost marker is `innermost` — the item's own paragraph starts
    /// there (`- <hr>⏎  ===` is the item's text "<hr> ===", as on the page).
    /// A kind-1 block closed on that line (`- <pre>x</pre>`) is such text
    /// too: the page reads an item's text as one paragraph whatever block it
    /// opens (`itemTextIsParagraph` says no heading row), so `- <pre>x</pre>⏎
    /// ===` is the item's text "<pre>x</pre> ===" there, and a quote's join
    /// reads it so too, never as the heading row "<pre>x</pre>".
    /// Text five or more columns after the marker is code, no HTML.
    static func itemTextMakesHTMLBlock(_ line: String, _ innermost: ListMarker) -> Bool {
        guard innermost.textStart == innermost.contentStart,
              line[innermost.textStart...].utf8.first == UInt8(ascii: "<") else { return false }
        let text = String(line[innermost.textStart...])
        return makesHTMLBlockText(text, contentColumn: 0, paragraphOpen: false)
            || endsHTMLBlockOnItsLine(text, contentColumn: 0)
    }

    /// CommonMark HTML block kind 1: raw text up to the closing tag.
    private static let rawHTMLTags: Set<String> = ["pre", "script", "style", "textarea"]

    /// The tag of the raw-text HTML block (kind 1, `rawHTMLTags`) `line`
    /// opens and does not close on itself (`<pre>`, `<script src="x">`),
    /// nil for any other line: `ListNesting.lineIsRawText` follows it from
    /// the next line on. Asked only of a line that starts an HTML block
    /// running to the blank line (`htmlBlockStart`), read as that reads it.
    static func rawTextOpener(_ line: String) -> String? {
        let marker = markerLine(line)
        guard let tag = leadingTagName(marker), !tag.closing, rawHTMLTags.contains(tag.name),
              endsTagName(tag.rest, selfClosing: false),
              !holdsClosingTag(tag.name, in: marker[...]) else { return nil }
        return tag.name
    }

    /// Whether `line` holds the closing tag of the raw-text block `tag`
    /// opened (`rawTextOpener`), in any ASCII case — as `rawTextOpener`
    /// looks for one on the opening line.
    static func closesRawText(_ line: String, tag: String) -> Bool {
        holdsClosingTag(tag, in: line[...])
    }

    #if DEBUG
    /// Bytes of the lines `holdsClosingTag` was handed, per thread.
    static let rawTextCloserBytesForTesting = ThreadCounter()
    #endif

    /// Whether `text` holds `</name>`, the name in any ASCII case
    /// (CommonMark's end condition for a raw-text block; `name` is one of
    /// `rawHTMLTags`, lower-case letters): ONE pass over the bytes for
    /// `</`, the name compared byte by byte where one stands. Every line
    /// inside an open raw-text block is asked, by both passes' nestings: a
    /// case-insensitive Foundation search there made an unclosed `<script>`
    /// of 5 000 lines 2.2 times as slow to read as in 1.17 (review M4).
    static func holdsClosingTag(_ name: String, in text: Substring) -> Bool {
        var name = name
        var text = text
        return name.withUTF8 { wanted in
            text.withUTF8 { bytes in
                let length = wanted.count
                #if DEBUG
                rawTextCloserBytesForTesting.add(bytes.count)
                #endif
                guard bytes.count >= length + 3 else { return false }
                var index = 0
                let last = bytes.count - length - 3
                while index <= last {
                    if bytes[index] == UInt8(ascii: "<"), bytes[index + 1] == UInt8(ascii: "/") {
                        var matched = 0
                        // `| 0x20` folds an ASCII capital onto its letter;
                        // the name is letters only, so nothing else matches.
                        while matched < length, bytes[index + 2 + matched] | 0x20 == wanted[matched] { matched += 1 }
                        if matched == length, bytes[index + 2 + length] == UInt8(ascii: ">") { return true }
                    }
                    index += 1
                }
                return false
            }
        }
    }

    /// CommonMark HTML block kinds 1 and 6.
    private static let htmlBlockTags: Set<String> = [
        "pre", "script", "style", "textarea",
        "address", "article", "aside", "base", "basefont", "blockquote", "body", "caption", "center",
        "col", "colgroup", "dd", "details", "dialog", "dir", "div", "dl", "dt", "fieldset", "figcaption",
        "figure", "footer", "form", "frame", "frameset", "h1", "h2", "h3", "h4", "h5", "h6", "head",
        "header", "hr", "html", "iframe", "legend", "li", "link", "main", "menu", "menuitem", "nav",
        "noframes", "ol", "optgroup", "option", "p", "param", "search", "section", "summary", "table",
        "tbody", "td", "tfoot", "th", "thead", "title", "tr", "track", "ul",
    ]

    /// Whether a quote's or an alert's body draws nothing (#68 F1: `> <b></b>`,
    /// `> [!NOTE]⏎> <span></span>`): what the one body renderer draws of it
    /// (`MarkdownRenderer.renderedQuotedBodyLines`, which leaves out every
    /// paragraph that draws nothing, `drawsNothing`) is no line but paragraph
    /// breaks. Such a quote is no block and such an alert's marker a plain
    /// quote, as with a comment there, whose lines the quote branch leaves
    /// out of the body.
    ///
    /// The parser renders a body only when it is tags, character
    /// references and white space alone (`bodyMayDrawNothing`): any other
    /// character between them — a word, a marker, an autolink's address —
    /// is drawn, so the body draws something, and an ordinary quote costs a
    /// few bytes here, a quote of lines that start with a tag and go on with
    /// text (`> <b>Note</b> text`, `> <https://e.com> is a link`) its first
    /// such line (`quoteBodiesRenderedForTesting` counts the renders). A
    /// reference is asked because one may be white space: `> &#32;` draws no
    /// quote, as `>` alone (review N2), where `> &nbsp;` and `> &amp;` keep
    /// theirs. Not rendered so, a body that draws nothing for another reason
    /// (`> []()`, an empty link) keeps its quote, as 1.17 drew it: the body
    /// draws no line in it.
    static func quoteBodyDrawsNothing(_ body: String, renderer: MarkdownRenderer) -> Bool {
        guard bodyMayDrawNothing(body) else { return false }
        #if DEBUG
        quoteBodiesRenderedForTesting.add()
        #endif
        return renderer.renderedQuotedBodyLines(body).allSatisfy { $0.line == .blank }
    }

    /// Whether `body` holds a tag or a character reference and nothing but
    /// tags, references and white space (`quoteBodyDrawsNothing`): `<`, an
    /// optional `/`, a letter, the name's letters, digits and `-`, then
    /// white space, `/` or `>`, and up to the tag's `>` (quoted attribute
    /// values passed over), or `<!` up to the next `>` (a comment that holds
    /// no `>`); `&`, then up to `referenceLimit` letters, digits and `#`,
    /// then `;` (the renderer alone says what it stands for). A tag never
    /// runs over a line break here, and `<` followed by anything else
    /// (`<https:`, `<a@b>`, `< b>`) is no tag, `&` without its `;` no
    /// reference: those draw. A byte scan that stops at the first
    /// character drawn outside a tag, so a body of text costs its first
    /// line at most.
    static func bodyMayDrawNothing(_ body: String) -> Bool {
        enum State { case outside, opened, closing, name, inside, quoted(UInt8), declaration, reference(Int) }
        var state = State.outside
        var sawTag = false
        func isLetter(_ byte: UInt8) -> Bool { (byte | 0x20) >= UInt8(ascii: "a") && (byte | 0x20) <= UInt8(ascii: "z") }
        for byte in body.utf8 {
            switch state {
            case .outside:
                switch byte {
                case UInt8(ascii: " "), UInt8(ascii: "\t"), UInt8(ascii: "\n"): continue
                case UInt8(ascii: "<"): state = .opened
                case UInt8(ascii: "&"): state = .reference(0)
                default: return false
                }
            case .reference(let length):
                if byte == UInt8(ascii: ";"), length > 0 {
                    state = .outside
                    sawTag = true
                } else if length < referenceLimit, isLetter(byte) || byte == UInt8(ascii: "#")
                            || (byte >= UInt8(ascii: "0") && byte <= UInt8(ascii: "9")) {
                    state = .reference(length + 1)
                } else {
                    return false
                }
            case .opened:
                if isLetter(byte) {
                    state = .name
                } else if byte == UInt8(ascii: "/") {
                    state = .closing
                } else if byte == UInt8(ascii: "!") {
                    state = .declaration
                } else {
                    return false
                }
            case .closing:
                guard isLetter(byte) else { return false }
                state = .name
            case .name:
                switch byte {
                case UInt8(ascii: ">"):
                    state = .outside
                    sawTag = true
                case UInt8(ascii: " "), UInt8(ascii: "\t"), UInt8(ascii: "/"):
                    state = .inside
                case UInt8(ascii: "-"):
                    continue
                default:
                    guard isLetter(byte) || (byte >= UInt8(ascii: "0") && byte <= UInt8(ascii: "9")) else { return false }
                }
            case .inside:
                switch byte {
                case UInt8(ascii: ">"):
                    state = .outside
                    sawTag = true
                case UInt8(ascii: "\""), UInt8(ascii: "'"): state = .quoted(byte)
                case UInt8(ascii: "\n"): return false
                default: continue
                }
            case .quoted(let quote):
                if byte == quote {
                    state = .inside
                } else if byte == UInt8(ascii: "\n") {
                    return false
                }
            case .declaration:
                if byte == UInt8(ascii: ">") {
                    state = .outside
                    sawTag = true
                } else if byte == UInt8(ascii: "\n") {
                    return false
                }
            }
        }
        guard case .outside = state else { return false }
        return sawTag
    }

    /// The longest character reference `bodyMayDrawNothing` reads between
    /// `&` and `;`: the longest named one (`&CounterClockwiseContourIntegral;`)
    /// is 31 characters.
    private static let referenceLimit = 32

    #if DEBUG
    /// Quote and alert bodies the parser rendered to know whether they draw
    /// anything (`quoteBodyDrawsNothing`), per thread: none in a document
    /// whose quotes hold text outside their tags (`bodyMayDrawNothing`).
    static let quoteBodiesRenderedForTesting = ThreadCounter()
    #endif

    /// A text row waiting for `renderPendingRows`: its soft-break joined lines
    /// and where its block sits in the block list.
    struct PendingTextRow {
        let position: Int
        let index: Int
        let lines: [String]
        /// The original line each of `lines` starts on.
        let sources: [Int]
        let sourceLine: Int
        let joinsPrevious: Bool
    }

    /// `row` with each line that starts on an item whose first content is
    /// the link definition the pre-pass defined (`items`: the line kept for
    /// it by source line, `itemDefinitionLines`) drawn as the item's
    /// marker, then the text its
    /// paragraph goes on with (`1. [x]: u⏎   more` is "1. more", GitHub):
    /// the join and the cut read the whole line, an item with text, and
    /// the item line starts its joined line (`joinSoftBreaksIndexed`). A
    /// line that does not start with it (never, as the join is built) is
    /// left as it is: the definition then shows, as before.
    ///
    /// A hard break the definition's line ends with ends the definition,
    /// not a line of the item's text: the join put it in as
    /// `hardBreakJoin`, after taking off a backslash break's `\` (which
    /// CommonMark reads as the destination's), so `- [x]: http://u  ⏎  more`
    /// and `- [x]: http://u\⏎  more` are "• more", as the top-level twin
    /// draws "more" (markdown-it-py `<li>more</li>`) — not an empty first
    /// line, and never the definition drawn while `x` is defined. A break
    /// the line does not end with is the next line's (`- [x]: u⏎<br>⏎more`,
    /// a `<br>` line): it stays, "• ⏎more", as before.
    ///
    /// Both at once — the line ends in a break and a `<br>` line follows —
    /// the fold (`foldLineBreaks`) wrote the line's own break as a `<br>`
    /// right after it, before the `<br>` line's: that ONE `<br>` is the
    /// definition's and goes, the `<br>` line's break stays, so
    /// `- [x]: http://u␣␣⏎<br>⏎more` and `- [x]: http://u\⏎<br>⏎more` are
    /// "• ⏎more", as their twin without the break (markdown-it-py
    /// `<li><br>more</li>`; else "• ⏎⏎more", and with the backslash
    /// the definition drawn while `x` was defined). Two spaces after an odd
    /// run of backslashes (`http://u\␣␣`, a literal backslash, then the
    /// spaces' break): the fold wrote a space before that `<br>` so the
    /// backslash escapes nothing, and it goes with the `<br>`.
    static func drawingItemDefinitions(_ row: PendingTextRow, items: [Int: String]) -> PendingTextRow {
        guard row.sources.contains(where: { items[$0] != nil }) else { return row }
        var lines = row.lines
        /// The `<br>` the fold writes for a break the line ended with.
        let foldedBreak = "<br>"
        for (k, source) in row.sources.enumerated() {
            guard let kept = items[source] else { continue }
            var item = kept
            while item.last == " " || item.last == "\t" { item.removeLast() }
            guard let marker = markerLinkDefinition(item)?.marker else { continue }
            let line = lines[k]
            let join = MarkdownRenderer.hardBreakJoin
            var rest: Substring
            if line.hasPrefix(item) {
                rest = line.dropFirst(item.count)
                if kept.hasSuffix("  "), rest.hasPrefix(join) {
                    // Its two spaces' break.
                    rest = rest.dropFirst(join.count)
                } else if kept.hasSuffix("  "), rest.hasPrefix(foldedBreak) {
                    // Its two spaces' break, folded before a `<br>` line's.
                    rest = rest.dropFirst(foldedBreak.count)
                } else if kept.hasSuffix("  "), endsInOddBackslashes(item.unicodeScalars),
                          rest.hasPrefix(" " + foldedBreak) {
                    // The same after a literal backslash (`http://u\␣␣`):
                    // the fold put a space between it and the `<br>`, which
                    // the backslash would escape, and that space goes too
                    // (else "• ⏎⏎more").
                    rest = rest.dropFirst(1 + foldedBreak.count)
                } else if rest.first == " " {
                    rest = rest.dropFirst()
                }
            } else if item.hasSuffix("\\"), line.hasPrefix(item.dropLast() + join) {
                // Its backslash's break: the join took the `\` off.
                rest = line.dropFirst(item.count - 1 + join.count)
            } else if endsInOddBackslashes(item.unicodeScalars), line.hasPrefix(item.dropLast() + foldedBreak) {
                // Its backslash's break, folded before a `<br>` line's: the
                // fold took the `\` off.
                rest = line.dropFirst(item.count - 1 + foldedBreak.count)
            } else {
                continue
            }
            lines[k] = marker + rest
        }
        return PendingTextRow(position: row.position, index: row.index, lines: lines, sources: row.sources,
                              sourceLine: row.sourceLine, joinsPrevious: row.joinsPrevious)
    }

    /// What `ListNesting` found, by original line: the item that owns a
    /// paragraph starting on a line, a rule, and every block at a position
    /// in the block list (`ListNesting.Owner`: item line and marker depth).
    struct ListOwners {
        let paragraphs: [Int: ListNesting.Owner]
        /// A thematic break (kept in a text row) inside an item, by line.
        var rules: [Int: ListNesting.Owner] = [:]
        /// A NESTED item line, by line: the item it is drawn nested under
        /// (`ListNesting.itemParent`: the nearest open item whose marker is
        /// two or more columns to its left), left of whose text its marker
        /// never starts.
        var itemParents: [Int: ListNesting.Owner] = [:]
        /// EVERY item line, by line: its depth in that nesting
        /// (`ListNesting.itemDepth`) — its list level for the run walk, the
        /// drawing and the characters (`MarkdownRenderer.listLevel(depth:)`),
        /// and so the level `ownerLevels` reads for what the item owns.
        var itemLevels: [Int: Int] = [:]
        /// EVERY block an item owns, by position: what keeps an ordered
        /// list going past a picture, a table or a quote under it, and what
        /// draws such a block at the item's text (`startsAtItemText`).
        var everyBlock: [Int: ListNesting.Owner] = [:]
        /// The definition lists, by position: text rows that are blocks of
        /// their own, so an owned one is moved to the item's text like the
        /// other blocks (`startsAtItemText(_:isDefinitionList:)`).
        var definitionLists: Set<Int> = []
        /// Block starts that draw no row (an HTML comment, a container tag
        /// line), in order: they stand BEFORE the block at `position` and
        /// are owned by `owner` (nil: no item). Each stands in like a block,
        /// so one at the margin ends an ordered list (`1. a⏎<!-- -->⏎1. b`
        /// is two lists on GitHub) and one inside an item does not.
        var hidden: [(position: Int, owner: ListNesting.Owner?)] = []
        /// The headings that are an item's first content (`- ## h`), by
        /// position: the item line's original line. Each stands in the
        /// walk as its item line, so it is counted, nested and laid out as
        /// one, and its row is drawn from that layout
        /// (`MarkdownRenderer.itemHeadingRow`).
        var headingItems: [Int: Int] = [:]
        /// The heading rows among `headingItems` whose item is a task with
        /// no title after its box (`- [ ] ⏎  ===`): the title takes the box's
        /// text ("[ ]"), so the row lays its item line out without the
        /// white space that made it a task — a bullet, as `- [ ]⏎  ===`.
        var boxlessHeadingItems: Set<Int> = []
    }

    /// Stands in for a non-text block when the ordered lists are worked
    /// out: not blank, not a list item — so it continues a list exactly when
    /// an item of that list's level or deeper OWNS the block
    /// (`ListOwners.everyBlock`: a step's code block, a picture under an
    /// item), as an owned nested paragraph would. Its indentation alone
    /// decides nothing since 1.16 (see `renderPendingRows`). A quote's body
    /// stands its formulas and fenced lines in by it too
    /// (`MarkdownRenderer.renderedQuotedBodyLines`).
    static let blockStandIn = "\u{FFFC}"

    /// Renders the text rows, every ordered item numbered within ITS list
    /// and hanging under that list's widest marker
    /// (`MarkdownRenderer.orderedMarkers`), worked out over the whole
    /// document: the rows' lines in order, each other block standing in as
    /// one line with its indentation. Until 1.14.4 the widest marker was each
    /// row's own, so a list cut into rows had two text edges, and the steps
    /// of a list whose items hold code blocks each hung under their own
    /// number ("1. " is narrower than "10. "); until 1.16 each item showed
    /// its source number (#61).
    ///
    /// Every line that is not a list item tells the walk the level of the
    /// item that owns it (`owners.paragraphs` / `.rules` for text lines,
    /// `owners.everyBlock` for a stand-in; nil: no item does). Ownership, not
    /// indentation, decides: a line after a hard break in an item sits at
    /// the margin and keeps the list going, a paragraph indented two columns
    /// under `1.` is not the item's and ends it.
    ///
    /// The same pass lines a list item's own content up with the item's text
    /// (`owners`, from `ListNesting`): a paragraph or a rule of the item hangs
    /// where the item's text starts, a nested item's marker never left of it, a
    /// block of a kind `startsAtItemText` takes that x as its `listIndent` —
    /// known only now, once the item's hang (its list's widest marker) is.
    /// Returns the positions of the rows that draw nothing
    /// (`MarkdownRenderer.drawsNothing`), ascending, for
    /// `removingRowsThatDrawNothing`, and the HTML anchors such a row holds
    /// by its position (`<a id="top"></a>` alone: they go to the block
    /// after it, `MarkdownBlock.anchorsAbove`).
    ///
    /// `alignments`: where the page's alignment changes (`stamping`): a row
    /// inside a centred or right-aligned layout container draws its plain
    /// paragraphs so (`MarkdownRenderer.render(joined:…alignment:)`).
    private func renderPendingRows(_ pending: [PendingTextRow], in blocks: inout [MarkdownBlock],
                                   allLines: [String], using renderer: MarkdownRenderer,
                                   alignments: [(from: Int, alignment: MarkdownBlock.Alignment, isStated: Bool)] = [],
                                   findsSides: Bool = false,
                                   owners: ListOwners) -> (positions: [Int], anchors: [Int: [String]]) {
        guard !pending.isEmpty || !owners.headingItems.isEmpty else { return ([], [:]) }
        var lines: [String] = []
        var starts: [Int] = []
        starts.reserveCapacity(pending.count)
        // Where an item line (by original line) landed in `lines`.
        var itemLines: [Int: Int] = [:]
        // The item that owns each line of `lines`, nil for a line no item
        // owns (an item line itself included: it draws itself).
        var lineOwners: [ListNesting.Owner?] = []
        // The list level of each item line of `lines` — its depth in the
        // nesting (`owners.itemLevels`) — nil for any other line.
        var lineLevels: [Int?] = []
        // Each nested item line's row in `lines` and the item that owns it,
        // in document order.
        var nestedItemRows: [(row: Int, parent: ListNesting.Owner)] = []
        // Each heading item's position in `blocks` and its row in `lines`.
        var headingRows: [(position: Int, row: Int)] = []
        // The row in `lines` of each block that stands in (looked for only
        // where a list may be drawn from the right edge).
        var blockRows: [Int: Int] = [:]
        var next = 0
        var nextHidden = 0
        for (position, block) in blocks.enumerated() {
            while nextHidden < owners.hidden.count, owners.hidden[nextHidden].position <= position {
                lines.append(Self.blockStandIn)
                lineOwners.append(owners.hidden[nextHidden].owner)
                lineLevels.append(nil)
                nextHidden += 1
            }
            if next < pending.count, pending[next].position == position {
                starts.append(lines.count)
                for (offset, source) in pending[next].sources.enumerated() {
                    itemLines[source] = lines.count + offset
                    lineOwners.append(owners.paragraphs[source] ?? owners.rules[source])
                    lineLevels.append(owners.itemLevels[source].map(MarkdownRenderer.listLevel(depth:)))
                    if let parent = owners.itemParents[source] {
                        nestedItemRows.append((row: lines.count + offset, parent: parent))
                    }
                }
                lines.append(contentsOf: pending[next].lines)
                next += 1
            } else if let source = owners.headingItems[position], source < allLines.count {
                // A heading that is an item's first content: its item line.
                itemLines[source] = lines.count
                headingRows.append((position, lines.count))
                lineOwners.append(nil)
                lineLevels.append(owners.itemLevels[source].map(MarkdownRenderer.listLevel(depth:)))
                if let parent = owners.itemParents[source] {
                    nestedItemRows.append((row: lines.count, parent: parent))
                }
                var itemLine = allLines[source]
                if owners.boxlessHeadingItems.contains(position) {
                    while itemLine.last == " " || itemLine.last == "\t" { itemLine.removeLast() }
                }
                lines.append(itemLine)
            } else {
                let first = block.sourceLine >= 0 && block.sourceLine < allLines.count ? allLines[block.sourceLine] : ""
                if findsSides { blockRows[position] = lines.count }
                lines.append(String(first.prefix(while: { $0 == " " || $0 == "\t" })) + Self.blockStandIn)
                lineOwners.append(owners.everyBlock[position])
                lineLevels.append(nil)
            }
        }
        // Markers, nested items' parents, item layouts and columns from who
        // owns which line and how deep each item line is: the one
        // `ListLayout`, shared with a quote's or an alert's body.
        let layout = MarkdownRenderer.ListLayout(renderer, lines: lines, owners: lineOwners, itemRows: itemLines,
                                                 levels: lineLevels, nestedItemRows: nestedItemRows)
        let markers = layout.markers
        func column(ofItem owner: ListNesting.Owner) -> MarkdownRenderer.ListItemColumn? {
            layout.column(ofItem: owner)
        }
        // Which lines are a list's drawn from the right edge (#83).
        let turned = findsSides ? Self.rightToLeftListLines(lines, isInList: {
            lineLevels[$0] != nil || lineOwners[$0] != nil
        }, outerMarker: { row in
            guard lineLevels[row] == 0, let marker = MarkdownRenderer.listMarker(lines[row]) else { return nil }
            if case .ordered(_, let delimiter) = marker.kind { return delimiter }
            return lines[row][marker.start]
        }, drawn: { row in
            renderer.render(joined: [lines[row]], markers: [markers[row]], levels: [lineLevels[row]])
        }) : []
        var drawingNothing: [Int] = []
        var anchorsDrawingNothing: [Int: [String]] = [:]
        // The alignment run each row is in, walked with the rows (both ascend).
        var run = -1
        for (row, start) in zip(pending, starts) {
            while run + 1 < alignments.count, alignments[run + 1].from <= row.position { run += 1 }
            let itemColumns = owners.paragraphs.isEmpty && owners.rules.isEmpty ? [] : row.sources.map { source in
                (owners.paragraphs[source] ?? owners.rules[source]).flatMap(column(ofItem:))
            }
            let rows = start..<(start + row.lines.count)
            let rendered = renderer.render(joined: row.lines, markers: Array(markers[rows]),
                                           itemColumns: itemColumns,
                                           parents: layout.hasParents ? rows.map(layout.parentColumn(atRow:)) : [],
                                           layouts: layout.hasLayouts ? rows.map(layout.laidOut(atRow:)) : [],
                                           levels: Array(lineLevels[rows]),
                                           alignment: run >= 0 ? alignments[run].alignment : .natural,
                                           findsSides: findsSides && !(run >= 0 && alignments[run].isStated),
                                           rightToLeft: turned.isEmpty ? [] : Array(turned[rows]))
            // A row that draws nothing (#68 F1) is left out once every
            // position is used (`removingRowsThatDrawNothing`); its lines
            // have stood in the walk above as text with their owner, as a
            // comment's stand-in does.
            if Self.mayDrawNothing(row.lines), MarkdownRenderer.drawsNothing(rendered) {
                drawingNothing.append(row.position)
                // Its anchors have no character to stand on: the inline
                // pass names them (only for a row that may hold one).
                if HTMLAnchors.mayHoldAnchor(row.lines) {
                    let names = row.lines.flatMap(renderer.inlineAnchorNames)
                    if !names.isEmpty { anchorsDrawingNothing[row.position] = names }
                }
            }
            blocks[row.position] = .text(index: row.index, rendered,
                                         sourceLine: row.sourceLine, joinsPrevious: row.joinsPrevious)
        }
        for (position, row) in headingRows {
            guard case .heading(let level, _, _) = blocks[position].content else { continue }
            if var heading = renderer.itemHeadingRow(lines[row], level: level, marker: markers[row],
                                                     parent: layout.hasParents ? layout.parentColumn(atRow: row) : nil,
                                                     layout: layout.hasLayouts ? layout.laidOut(atRow: row) : nil,
                                                     listLevel: lineLevels[row]) {
                heading.isRightToLeft = !turned.isEmpty && turned[row]
                blocks[position] = blocks[position].withItemHeading(heading)
            }
        }
        for (position, owner) in owners.everyBlock
        where Self.startsAtItemText(blocks[position], isDefinitionList: owners.definitionLists.contains(position)) {
            guard let column = column(ofItem: owner) else { continue }
            let isTurned = !turned.isEmpty && blockRows[position].map { turned[$0] } ?? false
            blocks[position] = blocks[position].withListIndent(column.textIndent, isInRightToLeftList: isTurned)
        }
        return (drawingNothing, anchorsDrawingNothing)
    }

    /// `blocks` stamped with the alignment of the layout containers they
    /// are in (`MarkdownBlock.alignment`): every block from a run's `from`
    /// up to the next run's has its `alignment` — every kind, so views and
    /// print can read it (#68 T3). Called once the text rows are rendered
    /// (they replace their placeholders) and before any block is left out
    /// (positions still the loop's).
    static func stamping(_ runs: [(from: Int, alignment: MarkdownBlock.Alignment, isStated: Bool)],
                         into blocks: inout [MarkdownBlock]) {
        for (number, run) in runs.enumerated() where run.alignment != .natural {
            let end = number + 1 < runs.count ? min(runs[number + 1].from, blocks.count) : blocks.count
            guard run.from < end else { continue }
            for position in run.from..<end { blocks[position] = blocks[position].aligned(run.alignment) }
        }
    }

    /// Which of `lines` (the document's, each block one stand-in) belong to
    /// a list drawn from the right edge (#83). A list is every line from an
    /// item on that is an item's, is owned by one (`isInList`) or is blank
    /// between two such lines, and it has ONE side, nested lists and owned
    /// blocks included, so its markers stand in one column: the side of its
    /// first strong letter (`dir="auto"` on GitHub's `ul` and `ol`), which
    /// is the first line's nearly always. A list without a right-to-left
    /// character is never read (`TextDirection.mayHoldRightToLeft`).
    /// Another list starts at an outermost item with another marker
    /// (CommonMark: `-` after `*`, a number after a bullet): it has a side
    /// of its own. `outerMarker`: that item's bullet or its number's
    /// delimiter, nil for any other line.
    /// `drawn`: a line as drawn. Empty when no list turns.
    static func rightToLeftListLines(_ lines: [String], isInList: (Int) -> Bool,
                                     outerMarker: (Int) -> Character? = { _ in nil },
                                     drawn: (Int) -> AttributedString) -> [Bool] {
        var turned: [Bool] = []
        var start = 0
        while start < lines.count {
            guard isInList(start) else { start += 1; continue }
            var end = start + 1
            var next = end
            let marker = outerMarker(start)
            while next < lines.count {
                if let marker, let other = outerMarker(next), other != marker { break }
                if isInList(next) { end = next + 1 } else if !Self.markerLine(lines[next]).isEmpty { break }
                next += 1
            }
            if lines[start..<end].contains(where: TextDirection.mayHoldRightToLeft) {
                var side = false
                for row in start..<end {
                    if lines[row].hasSuffix(blockStandIn) || Self.markerLine(lines[row]).isEmpty { continue }
                    if let found = TextDirection.listLineReadsRightToLeft(drawn(row)) { side = found; break }
                }
                if side {
                    if turned.isEmpty { turned = Array(repeating: false, count: lines.count) }
                    for row in start..<end { turned[row] = true }
                }
            }
            start = end
        }
        return turned
    }

    /// The headings of `blocks` no container lines up and no item owns
    /// whose title reads right to left (`TextDirection.readsRightToLeft`,
    /// on the title as drawn), stamped `.right` (#83): the window and print
    /// draw one as they draw `<h1 align="right">` (`drawnAlignment`). Asked
    /// only in a document that holds such a character.
    static func stampingRightToLeftHeadings(into blocks: inout [MarkdownBlock],
                                            runs: [(from: Int, alignment: MarkdownBlock.Alignment, isStated: Bool)],
                                            using renderer: MarkdownRenderer) {
        var run = -1
        for position in blocks.indices {
            while run + 1 < runs.count, runs[run + 1].from <= position { run += 1 }
            if run >= 0, runs[run].isStated { continue }
            guard case .heading(let level, let title, _) = blocks[position].content,
                  blocks[position].alignment == .natural, blocks[position].listIndent == 0,
                  blocks[position].itemHeading == nil, TextDirection.mayHoldRightToLeft(title),
                  TextDirection.readsRightToLeft(renderer.renderHeading(title, level: level, row: nil)) else { continue }
            blocks[position] = blocks[position].aligned(.right)
        }
    }

    /// Whether the text row made of `lines` may draw nothing
    /// (`MarkdownRenderer.drawsNothing`, which alone decides): false when
    /// no line holds `<`, `&`, `[` or `\` and some line holds another
    /// printable ASCII character — a row of ordinary text, almost every
    /// row, does not pay for reading its rendered string (review C1). Every
    /// way a row draws nothing needs one of those four, or has no printable
    /// ASCII character at all:
    /// - HTML that draws nothing: empty pairs, inline tags alone, a
    ///   comment (`<b></b>`, `<span> </span>`, `<!-- c -->`): `<`;
    /// - a character reference that is white space (`&#32;`, `&#9;`,
    ///   `&#10;`): `&`;
    /// - a link or a picture without text (`[]()`, `[ ](x)`, `[ ][r]`): `[`;
    /// - an escape or a backslash break: `\`;
    /// - a row of white space, controls or characters outside ASCII alone:
    ///   asked (`drawsNothing`).
    /// Without the four, a printable ASCII character is drawn: as itself,
    /// as a list marker or number, or inside a construct that draws
    /// something (a code chip, a formula, an emoji); emphasis,
    /// strikethrough and highlight marks vanish only around content, which
    /// their flanking rule keeps from being white space, and content that
    /// is not white space is drawn (every row of up to three such
    /// characters: `HTMLLayoutTests.testTheGateAsksEveryRowThatMayDrawNothing`).
    static func mayDrawNothing(_ lines: [String]) -> Bool {
        var printable = false
        for line in lines {
            for byte in line.utf8 {
                switch byte {
                case UInt8(ascii: "<"), UInt8(ascii: "&"), UInt8(ascii: "["), UInt8(ascii: "\\"): return true
                case 0x21..<0x7F: printable = true
                default: continue
                }
            }
        }
        return !printable
    }

    /// Where the title of the paragraph from source line `start` through
    /// `end` (the line over the underline) begins: past the link
    /// definitions the paragraph began with (`isDefinitionLine`: a
    /// definition's first line or a line it took). Both nestings start the
    /// paragraph AT a definition (`ListNesting.definition`), but its lines
    /// are no title — the heading branch's buffer holds none of them — so
    /// `[r]: /u⏎<b></b>⏎===` is the text "===" as its comment twin is
    /// (review N5). A definition cannot interrupt a paragraph, so its lines
    /// are only ever a prefix: one walk, no allocation.
    static func setextTitleStart(_ start: Int, through end: Int, isDefinitionLine: (Int) -> Bool) -> Int {
        var from = min(start, end)
        while from < end, isDefinitionLine(from) { from += 1 }
        return from
    }

    /// Whether the paragraph over a Setext underline — its source lines,
    /// `lines` — draws nothing (`mayDrawNothing`, then `drawsNothing` on
    /// its inline rendering): then it is no heading, the underline starts
    /// afresh, and the two read as the paragraph's comment twin does —
    /// `<b></b>⏎===` is the text "===", `<b></b>⏎---` a rule, as
    /// `<!-- c -->⏎===` and `<!-- c -->⏎---` (review N5; until then an
    /// empty heading, its tags in Contents). Read from the source lines with
    /// the renderer that knows no definitions, by the block loop and the
    /// definitions pre-pass alike, so the two agree; a paragraph that draws
    /// only through a definition (`[ ][r]`) keeps its heading.
    ///
    /// The render is asked only when nothing simpler answers (review M4: a
    /// page of `<b></b>⏎===` parsed twice as slowly as in 1.17, every title
    /// rendered by both passes): a title with a letter or a digit outside
    /// its tags draws (`setextTitleSurelyDraws`), and a title once rendered
    /// is not rendered again in the same parse (`verdicts`: the renderer is
    /// a value without state, its answer a function of the title alone).
    /// Only the inline pass ever answers "draws nothing".
    static func setextTitleDrawsNothing(_ lines: ArraySlice<String>, renderer: MarkdownRenderer,
                                        verdicts: inout SetextTitleVerdicts) -> Bool {
        let title = Array(lines)
        guard mayDrawNothing(title) else { return false }
        // Joined as soft breaks join (a space): no line separator to count.
        let joined = title.map(markerLine).joined(separator: " ")
        guard !setextTitleSurelyDraws(joined) else { return false }
        if let known = verdicts.drawsNothing[joined] { return known }
        #if DEBUG
        setextTitleRendersForTesting.add()
        #endif
        let answer = MarkdownRenderer.drawsNothing(renderer.renderInline(joined))
        verdicts.drawsNothing[joined] = answer
        return answer
    }

    /// `setextTitleDrawsNothing`'s answers in one parse, by joined title.
    /// Bounded by the document: one entry per title that `mayDrawNothing`
    /// and `setextTitleSurelyDraws` let through.
    struct SetextTitleVerdicts {
        fileprivate(set) var drawsNothing: [String: Bool] = [:]
    }

    /// `htmlHeading`'s readings in one parse, by source line: a function of
    /// the source lines alone, so the block loop takes the pre-pass's
    /// reading instead of reading the opener and its look-ahead again (an
    /// unclosed `<h2>` would cost both passes `htmlHeadingReach` lines).
    /// Bounded by the document's lines led by a heading tag; an entry goes
    /// when the block loop takes it.
    struct HTMLHeadingReads {
        private var read: [Int: HTMLHeading?] = [:]

        /// The reading of line `index` of `lines`, kept for `taking`.
        mutating func heading(_ lines: [String], at index: Int) -> HTMLHeading? {
            if let known = read[index] { return known }
            let heading = MarkdownBlockParser.htmlHeading(lines, at: index)
            read[index] = .some(heading)
            return heading
        }

        /// The reading of line `index`, the kept one if the pre-pass read it.
        mutating func taking(_ lines: [String], at index: Int) -> HTMLHeading? {
            if let known = read.removeValue(forKey: index) { return known }
            return MarkdownBlockParser.htmlHeading(lines, at: index)
        }
    }

    #if DEBUG
    /// Setext titles `setextTitleDrawsNothing` rendered, per thread.
    static let setextTitleRendersForTesting = ThreadCounter()
    #endif

    /// Whether the joined Setext title `title` draws, told without the
    /// render: an ASCII letter or digit stands outside every tag and
    /// comment of a title without `&`, `[` or a backslash. The inline pass
    /// draws such a character whatever surrounds it (emphasis,
    /// strikethrough and highlight marks keep their content, every inline
    /// tag pair keeps its content, a code span or a formula draws); only an
    /// entity, a link's destination or label, an escape or a comment could
    /// hide one. A tag is passed over to its `>` outside quotes, a comment
    /// to its `-->`: never less than the inline pass reads as one (a `<`
    /// that opens no tag only hides letters that would have answered).
    /// False is "ask the render", never "draws nothing".
    static func setextTitleSurelyDraws(_ title: String) -> Bool {
        let bytes = Array(title.utf8)
        var index = 0
        while index < bytes.count {
            switch bytes[index] {
            case UInt8(ascii: "&"), UInt8(ascii: "["), UInt8(ascii: "\\"):
                return false
            case UInt8(ascii: "<"):
                if bytes[index...].starts(with: "<!--".utf8) {
                    var close = index + 4
                    while close + 2 < bytes.count,
                          !(bytes[close] == UInt8(ascii: "-") && bytes[close + 1] == UInt8(ascii: "-")
                            && bytes[close + 2] == UInt8(ascii: ">")) {
                        close += 1
                    }
                    guard close + 2 < bytes.count else { return false }
                    index = close + 3
                    continue
                }
                var end = index + 1
                var quote: UInt8?
                while end < bytes.count {
                    let next = bytes[end]
                    if let open = quote {
                        if next == open { quote = nil }
                    } else if next == UInt8(ascii: "\"") || next == UInt8(ascii: "'") {
                        quote = next
                    } else if next == UInt8(ascii: ">") {
                        break
                    }
                    end += 1
                }
                guard end < bytes.count else { return false }
                index = end + 1
            case UInt8(ascii: "a")...UInt8(ascii: "z"), UInt8(ascii: "A")...UInt8(ascii: "Z"),
                 UInt8(ascii: "0")...UInt8(ascii: "9"):
                return true
            default:
                index += 1
            }
        }
        return false
    }

    /// The anchors of picture and wrapper lines `lines` (v1.18,
    /// `HTMLAnchors`), in reading order: the `id`s of the layout tags they
    /// open and of their `<img>` tags, read with the tags' other attributes
    /// (`HTMLBlockSyntax.LayoutTag.id`, `HTMLImageSyntax.Tag.id`), then the
    /// names the inline pass makes on the lines (`<a name="logo"><img …>
    /// </a>`; asked only of lines that may hold one) — each name once: a
    /// layout pair the lines open and close (`<div id="x"></div>`) is read
    /// by both.
    static func pictureLineAnchors<Layout: Sequence>(layout: Layout, pictureIds: [String] = [],
                                                     lines: ArraySlice<String>,
                                                     renderer: MarkdownRenderer) -> [String]
        where Layout.Element == HTMLImageSyntax.Layout {
        var names: [String] = []
        for event in layout { if let id = event.tag.id { names.append(id) } }
        names += pictureIds
        guard lines.contains(where: HTMLAnchors.mayHoldAnchor) else { return names }
        let inline = renderer.inlineAnchorNames(lines.joined(separator: "\n"))
        guard !names.isEmpty else { return inline }
        let read = Set(names)
        return names + inline.filter { !read.contains($0) }
    }

    /// The block each HTML anchor line stands before (v1.18,
    /// `HTMLAnchors`; `lines` ascending by source line), added to
    /// `before` ahead of what is there: the first block that starts on its
    /// line or below — a layout line's own text (`<div id="box">inside`), a
    /// `<details id>`'s summary row; an anchor line alone makes no block of
    /// its own — or, when a paragraph was open above it, which the line goes
    /// on (CommonMark: `a⏎<a id="x"></a>⏎b` is one paragraph), the last
    /// block that starts above it, that paragraph. `blocks.count` when none
    /// starts there or below (the anchor ends the document: the last
    /// block's; an empty container's `id` lands on what follows it). One
    /// walk over the blocks, in their order.
    static func anchorPositions(_ lines: [(line: Int, names: [String], inParagraph: Bool)],
                                in blocks: [MarkdownBlock], into before: inout [Int: [String]]) {
        var found: [Int: [String]] = [:]
        var next = 0
        for (position, block) in blocks.enumerated() {
            while next < lines.count, lines[next].line <= block.sourceLine {
                let at = lines[next].inParagraph ? max(position - 1, 0) : position
                found[at, default: []] += lines[next].names
                next += 1
            }
            if next == lines.count { break }
        }
        for anchor in lines[next...] {
            found[anchor.inParagraph ? max(blocks.count - 1, 0) : blocks.count, default: []] += anchor.names
        }
        for (position, names) in found { before[position] = names + (before[position] ?? []) }
    }

    /// A picture row whose table gives it captions (`captionRow`): the
    /// row's position in `blocks`, per picture the SOURCE line its
    /// caption's text starts on (nil: none), the source line holding the
    /// tag that ended the caption row, and per picture whether its row or
    /// cell said how to line its caption up (`captionRow`'s `aligned`).
    struct CaptionFold {
        let row: Int
        let cells: [Int?]
        let aligned: [Bool]
        let endLine: Int
    }

    /// Captions folded under their pictures (1.18, O28): for each `fold`,
    /// the paragraphs the lane drew for its caption row — right after the
    /// row, one per cell with text, on the lines `captionRow` read — become
    /// the captions of the row's pictures (`RowImage.caption`), each lined
    /// up as its paragraph was (its cell's, row's, table's or `<div>`'s
    /// `align`), centred where nothing said (`left` on the cell or its row
    /// says: a `left` around the table reads as nothing said, the
    /// paragraph cannot tell it from none). Their positions are returned,
    /// each with its row's: they go with the rows that draw nothing, their
    /// anchors to the row (`anchorsMovedToRows`). Anything else folds nothing
    /// and the row and the paragraphs stay as drawn: a paragraph missing or
    /// on another line, another kind of block, one a list item or another
    /// container owns, one opening a container, a formula (the math engine
    /// types on the main thread only; a caption is measured off it), a
    /// block after the captions still on the caption row's lines. A cell
    /// whose text draws nothing (`drawingNothing`) has no caption.
    static func foldingCaptions(_ folds: [CaptionFold], into blocks: inout [MarkdownBlock],
                                drawingNothing: [Int]) -> [(paragraph: Int, row: Int)] {
        let drawsNothing = Set(drawingNothing)
        var taken: [(paragraph: Int, row: Int)] = []
        for fold in folds {
            guard fold.row < blocks.count, case .imageRow(var images) = blocks[fold.row].content,
                  images.count == fold.cells.count else { continue }
            let row = blocks[fold.row]
            var position = fold.row + 1
            var captions: [RowImage.Caption?] = Array(repeating: nil, count: images.count)
            var paragraphs: [Int] = []
            var matches = true
            for (cell, line) in fold.cells.enumerated() {
                guard let line else { continue }
                guard position < blocks.count else { matches = false; break }
                let block = blocks[position]
                guard block.sourceLine == line, case .text(let text) = block.content, !block.joinsPrevious,
                      block.opensContainer == nil, block.listIndent == 0, !block.isFootnoteList,
                      block.itemHeading == nil, block.container == row.container,
                      !BlockTextConverter.containsInlineMath(text),
                      !BlockTextConverter.containsDisplayMath(text) else { matches = false; break }
                if !drawsNothing.contains(position) {
                    let centred = block.alignment == .natural && !fold.aligned[cell]
                    captions[cell] = RowImage.Caption(text: centred ? MarkdownRenderer.aligned(text, .center) : text,
                                                      alignment: centred ? .center : block.alignment)
                }
                paragraphs.append(position)
                position += 1
            }
            guard matches, captions.contains(where: { $0 != nil }),
                  position >= blocks.count || blocks[position].sourceLine > fold.endLine else { continue }
            for index in images.indices { images[index].caption = captions[index] }
            blocks[fold.row] = row.replacingContent(.imageRow(images: images), substitutesFormula: row.substitutesFormula)
            taken += paragraphs.map { ($0, fold.row) }
        }
        return taken
    }

    /// The anchors of the caption paragraphs `folded` (`foldingCaptions`)
    /// moved to their picture rows, at the row's top: an `id` on a caption's
    /// line (`<td id="x">`, placed by `anchorPositions` on its paragraph),
    /// the anchors of a caption that draws nothing, and the `<a name>` /
    /// `<a id>` inside a caption's text — which, folded into the row, no
    /// longer stands in any text a link can scroll to. Without this they
    /// went to the block after the table (the removed paragraph's next
    /// block), or nowhere.
    static func anchorsMovedToRows(_ folded: [(paragraph: Int, row: Int)], blocks: [MarkdownBlock],
                                   before: inout [Int: [String]], drawingNothing: inout [Int: [String]]) {
        for (paragraph, row) in folded {
            var names = before.removeValue(forKey: paragraph) ?? []
            names += drawingNothing.removeValue(forKey: paragraph) ?? []
            if case .text(let text) = blocks[paragraph].content { names += InlineAnchorAttribute.names(in: text) }
            if !names.isEmpty { before[row, default: []] += names }
        }
    }

    /// `blocks` without the text rows at `positions` (ascending), which
    /// draw nothing (`MarkdownRenderer.drawsNothing`, #68 F1): no row, no
    /// gap of their own — as a paragraph that is only an HTML comment,
    /// which never made one. Called once every position-keyed record of
    /// the parse has been applied (owners, containers, closing lines), so
    /// nothing reads a position after it. The ids of the other blocks are
    /// kept (positional, unique; a gap is no clash). A row that continued
    /// a removed one (`joinsPrevious`, a long paragraph's cut) continues
    /// what that one continued: it takes the removed row's place in the
    /// rhythm, never joins a block of another paragraph.
    ///
    /// The HTML anchors no row holds go with it (v1.18, `HTMLAnchors`):
    /// `before`'s, keyed by the position of the block they stand right
    /// before, then a removed row's own (`anchors`), become the
    /// `anchorsAbove` of the next kept block — of the last one when none
    /// follows (an anchor that ends the document).
    static func removingRowsThatDrawNothing(_ positions: [Int], anchors: [Int: [String]] = [:],
                                            before: [Int: [String]] = [:],
                                            from blocks: inout [MarkdownBlock]) {
        guard !positions.isEmpty || !before.isEmpty else { return }
        let removed = Set(positions)
        var kept: [MarkdownBlock] = []
        kept.reserveCapacity(blocks.count - removed.count)
        // What the last removed row(s) right above continued, nil after a
        // kept block.
        var joins: Bool?
        // The HTML anchors of the removed rows since the last kept block:
        // the next kept block's (`anchorsAbove`), the last one's when none
        // follows (an anchor that ends the document).
        var carried: [String] = []
        for (position, block) in blocks.enumerated() {
            let continues = block.joinsPrevious && (joins ?? true)
            if let names = before[position] { carried += names }
            if removed.contains(position) {
                joins = continues
                if let names = anchors[position] { carried += names }
                continue
            }
            var block = joins != nil && block.joinsPrevious ? block.joiningPrevious(continues) : block
            if !carried.isEmpty {
                block = block.withAnchorsAbove(carried + block.anchorsAbove)
                carried = []
            }
            kept.append(block)
            joins = nil
        }
        for (position, names) in before where position >= blocks.count { carried += names }
        if !carried.isEmpty, let last = kept.indices.last {
            kept[last] = kept[last].withAnchorsAbove(kept[last].anchorsAbove + carried)
        }
        blocks = kept
    }

    /// Whether a block the list item owns is drawn at the item's text
    /// (`MarkdownBlock.listIndent`, GitHub's blocks inside the `<li>`): code,
    /// pictures and rows of them, tables, quotes, alerts, display formulas,
    /// svg pictures, diagrams, a `<details>` summary row (its control and
    /// caption) and a definition list (`isDefinitionList`: a text row of its
    /// own; its terms and definitions keep their own indents inside it). Not
    /// a paragraph row — its paragraph style puts an owned paragraph there
    /// already. A heading too (1.17: `- a⏎⏎  ## h`, GitHub's `<h2>`
    /// inside the `<li>`), which then opens no section
    /// (`MarkdownBlock.sectionLevel`).
    static func startsAtItemText(_ block: MarkdownBlock, isDefinitionList: Bool = false) -> Bool {
        switch block.content {
        case .codeBlock, .image, .imageRow, .table, .blockquote, .alert, .mathBlock, .svgImage, .mermaidDiagram,
             .heading:
            return true
        case .text:
            return block.opensContainer != nil || isDefinitionList
        }
    }
}

// MARK: - Data tables written in HTML (#68 T9b)

extension MarkdownBlockParser {

    /// A text-only HTML table (`htmlDataTable`): the cells of the `.table`
    /// it is drawn as, its style, and where it ends. With a header row it
    /// is its Markdown twin (`.grid`); without one (`headers` empty) a
    /// `.headerlessGrid` (#68, the owner's O29).
    struct HTMLDataTable: Equatable {
        let headers: [String]
        let rows: [[String]]
        let alignments: [TextAlignment]
        let style: TableStyle
        /// The source line after its `</table>` line.
        let end: Int
        /// The source line each of its rows starts on (its `<tr>`, or its
        /// first cell's tag when no `<tr>` opens it), the header row first
        /// when it has one. The block's `bodySourceLines` are these and then
        /// `end`, so the last row ends at its `</table>` line, never at the
        /// next block's (a definition or a comment between them has no
        /// block): what Source Edit's hint reads a band's lines from.
        let bandLines: [Int]
        /// The `id`s of its tags (`<table>`, sections, rows, cells) in
        /// reading order, as a layout table's are read (`HTMLBlockSyntax
        /// .anchorName(ofValue:)`, constraint 40): targets of `#id` links
        /// that the cells' text no longer holds.
        var ids: [String] = []
    }

    #if DEBUG
    /// Lines `htmlDataTable` read — its opener and each line below it it
    /// looked at — per thread (the cost pins count them, never the clock).
    static let htmlTableScansForTesting = ThreadCounter()
    /// Lines `TableCloserSearch` looked at for a `</table>`, per thread.
    static let tableCloserScansForTesting = ThreadCounter()
    #endif

    /// `htmlDataTable`'s necessary condition, asked before it reads
    /// anything (#68 T9b, review N4): a line from the opener's on, before
    /// the first blank line, ends in `</table>` (the reader stops at a blank
    /// line and needs its closer at a line's end). A refused table cost up
    /// to 1.8 times what it cost before data tables were read — `<table>`
    /// on every line, unclosed one-line tables — because every opener was
    /// read and lexed. The search remembers how far it looked: "no closer
    /// from line `from` to the blank line `to`" answers every opener in
    /// between, "a closer at `to`" every opener up to it, so the openers of
    /// a pass look at each line at most once together (as
    /// `closerEndsALine` asks before an HTML heading is read).
    struct TableCloserSearch {
        private var from = 0
        private var to = -1
        private var found = false

        mutating func closerFollows(in lines: [String], from index: Int) -> Bool {
            if index >= from, index <= to {
                if found { return true }
                if index < to { return false }
            }
            from = index
            var at = index
            while at < lines.count {
                #if DEBUG
                MarkdownBlockParser.tableCloserScansForTesting.add()
                #endif
                let line = lines[at]
                if at > index, MarkdownRenderer.isBlankLine(line) { break }
                if Self.endsInCloser(line) {
                    to = at
                    found = true
                    return true
                }
                at += 1
            }
            to = at
            found = false
            return false
        }

        /// Whether `line` ends with a closing `</table>` (any case, white
        /// space before the `>` and after it allowed): the reader's closer
        /// line, nothing after the tag. Read backwards from the line's end,
        /// a few bytes per line (a Foundation search for `</table` in
        /// every line cost accepted tables 40 %).
        private static func endsInCloser(_ line: String) -> Bool {
            var bytes = line.utf8.reversed().makeIterator()
            var byte = bytes.next()
            while byte == UInt8(ascii: " ") || byte == UInt8(ascii: "\t") { byte = bytes.next() }
            guard byte == UInt8(ascii: ">") else { return false }
            byte = bytes.next()
            while byte == UInt8(ascii: " ") || byte == UInt8(ascii: "\t") { byte = bytes.next() }
            for expected in "elbat/".utf8 {
                guard let found = byte, found | (expected == UInt8(ascii: "/") ? 0 : 0x20) == expected else { return false }
                byte = bytes.next()
            }
            return byte == UInt8(ascii: "<")
        }
    }

    /// Tags that make a table no data table wherever they stand: a picture,
    /// a block, a caption or column group the twin has no place for.
    private static let tableRefusedTags: Set<String> = [
        "img", "picture", "source", "video", "audio", "iframe", "svg", "object", "embed",
        "p", "div", "center", "h1", "h2", "h3", "h4", "h5", "h6", "hr",
        "ul", "ol", "li", "dl", "dt", "dd", "blockquote", "pre", "details", "summary",
        "section", "article", "header", "footer", "nav", "aside", "figure", "figcaption", "main",
        "address", "form", "fieldset", "script", "style", "textarea", "caption", "colgroup", "col",
        "tfoot", "math",
    ]

    /// Whether `line` starts with `<table` and a `>` or white space, any
    /// case, after at most three spaces: the byte test every line the
    /// data-table branches reach pays, nothing more.
    static func leadsWithTableTag(_ line: String) -> Bool {
        var bytes = line.utf8.makeIterator()
        var byte = bytes.next()
        var spaces = 0
        while byte == UInt8(ascii: " "), spaces < 3 {
            spaces += 1
            byte = bytes.next()
        }
        guard byte == UInt8(ascii: "<") else { return false }
        for expected in "table".utf8 {
            guard let next = bytes.next(), next | 0x20 == expected else { return false }
        }
        guard let after = bytes.next() else { return false }
        return after == UInt8(ascii: ">") || after == UInt8(ascii: " ") || after == UInt8(ascii: "\t")
    }

    /// The data table the source line `index` of `lines` opens
    /// (`leadsWithTableTag` first), nil for none — the ONE reader of the
    /// shape, for the definitions pre-pass and the block loop alike (the
    /// pre-pass reads it once, the block loop takes that reading). A data
    /// table when ALL hold, else nil and the lines are the layout they were
    /// (#68 T9):
    /// - the table closes with `</table>`, nothing after it on its line and
    ///   nothing but white space before `<table>` on the opener's;
    /// - outside its cells only table tags and white space; in a cell text
    ///   and inline tags — no picture (HTML or Markdown), no block tag, no
    ///   `<caption>`, `<colgroup>`, `<tfoot>`, no nested table, no comment;
    /// - no line below the opener is blank, a fence, holds `$$`, starts a
    ///   quote, an ATX heading, a list item, a link or footnote definition,
    ///   a `: ` definition, a rule or underline, or a Markdown table's
    ///   separator row (lines the page would read otherwise);
    /// - no `colspan` / `rowspan`;
    /// - with a header row — the one row of `<thead>` (its first row), or a
    ///   first row whose cells are all `<th>` — every body row holds at
    ///   least one cell and at most the header's count (fewer are padded
    ///   with empty cells, as the Markdown reader pads); no body row at all
    ///   is a table, as a Markdown header and separator alone are. It is
    ///   the `.grid` its Markdown twin gives;
    /// - without a header row (#68, the owner's O29) it is a
    ///   `.headerlessGrid` — every row a body row, shorter ones padded to
    ///   the longest — unless the grid would draw what is not a table of
    ///   records (`headerlessLayout`): a single row (things side by side:
    ///   a bar of links, two columns of text), a single column (a frame
    ///   around lines), an empty row, no text at all, or nothing but one
    ///   link in every cell (a layout of links or buttons). Those stay the
    ///   layout they were.
    /// A cell's text is its source between its table tags — inline tags,
    /// entities and `<br>` as written — its lines joined by a space, as a
    /// Markdown cell holds it; a `|` in it stays in it. A column's
    /// alignment: its header cell's `align` (or its row's, its section's),
    /// else the first body row's cell's, else natural. Omitted `</td>`,
    /// `</th>`, `</tr>` end where the next cell, row, section or the table
    /// does (`LayoutStack.closeImplied`). Without a header row a column's
    /// alignment is the first row's cell's (or that row's), else natural.
    /// The table's own `align` places
    /// the table, which the twin has no word for: not read. Bounded: the
    /// reading stops at the first blank line, the next `<table>` or the
    /// first refused line, so the openers of a document read each line at
    /// most once together.
    static func htmlDataTable(_ lines: [String], at index: Int) -> HTMLDataTable? {
        #if DEBUG
        htmlTableScansForTesting.add()
        #endif
        guard index < lines.count, leadsWithTableTag(lines[index]) else { return nil }
        struct Cell {
            var pieces: [Substring] = []
            let align: TextAlignment?
            let isHeader: Bool
        }
        struct Row {
            var cells: [Cell] = []
            let align: TextAlignment?
            let inHead: Bool
            let line: Int
        }
        func align(_ tag: HTMLTag) -> TextAlignment? {
            guard let value = tag.attributes["align"] else { return nil }
            switch HTMLBlockSyntax.alignment(ofValue: value.utf8) {
            case .natural: return .leading
            case .center: return .center
            case .right: return .trailing
            }
        }
        var rows: [Row] = []
        var row: Row?
        var cell: Cell?
        var inHead = false
        var sectionAlign: TextAlignment?
        var heads = 0
        var opened = false
        var closedAt: Int?
        var ids: [String] = []
        // The line being read.
        var at = index

        func closeCell() {
            guard let open = cell else { return }
            if row == nil { row = Row(align: nil, inHead: inHead, line: at) }
            row?.cells.append(open)
            cell = nil
        }
        func closeRow() {
            closeCell()
            if let open = row { rows.append(open) }
            row = nil
        }
        /// Text between two table tags: a cell's, or white space outside one.
        func take(_ text: Substring) -> Bool {
            if cell != nil {
                if text.contains("<"), Self.holdsBrokenTableTag(text) { return false }
                cell?.pieces.append(text)
                return true
            }
            return text.allSatisfy { $0 == " " || $0 == "\t" }
        }

        while at < lines.count, closedAt == nil {
            let line = lines[at]
            if at > index {
                #if DEBUG
                htmlTableScansForTesting.add()
                #endif
                if Self.refusedInDataTable(line) { return nil }
            }
            if line.contains("$$") || line.contains("<!--") { return nil }
            let text = line[...]
            let placed = HTMLBlockSyntax.placedTags(in: text)
            if placed.opensComment { return nil }
            var start = text.startIndex
            for (tag, range) in placed.tags {
                if closedAt != nil { return nil }
                guard HTMLBlockSyntax.tableTags.contains(tag.name) else {
                    // An inline tag: part of the open cell's text.
                    if Self.tableRefusedTags.contains(tag.name) || cell == nil { return nil }
                    continue
                }
                guard take(text[start..<range.lowerBound]) else { return nil }
                start = range.upperBound
                if !tag.isClosing, let id = tag.attributes["id"].flatMap(HTMLBlockSyntax.anchorName(ofValue:)) {
                    ids.append(id)
                }
                if tag.name == "table" {
                    if tag.isClosing {
                        guard opened else { return nil }
                        closeRow()
                        closedAt = at
                    } else {
                        guard !opened else { return nil }
                        opened = true
                    }
                    continue
                }
                guard opened else { return nil }
                if tag.hasAttribute("colspan") || tag.hasAttribute("rowspan") { return nil }
                switch tag.name {
                case "thead", "tbody":
                    closeRow()
                    if tag.isClosing {
                        inHead = false
                        sectionAlign = nil
                    } else {
                        if tag.name == "thead" {
                            guard rows.isEmpty, heads == 0 else { return nil }
                            heads += 1
                        }
                        inHead = tag.name == "thead"
                        sectionAlign = align(tag)
                    }
                case "tr":
                    closeRow()
                    if !tag.isClosing { row = Row(align: align(tag) ?? sectionAlign, inHead: inHead, line: at) }
                case "td", "th":
                    closeCell()
                    if !tag.isClosing {
                        if row == nil { row = Row(align: sectionAlign, inHead: inHead, line: at) }
                        cell = Cell(align: align(tag), isHeader: tag.name == "th")
                    }
                default:
                    // `tfoot`, `caption`, `colgroup`, `col`: refused
                    // (`tableRefusedTags`), the lines stay the layout.
                    return nil
                }
            }
            guard take(text[start...]) else { return nil }
            if closedAt == nil { at += 1 }
        }
        guard let closer = closedAt, let header = rows.first, !header.cells.isEmpty else { return nil }
        func text(of cell: Cell) -> String? {
            let joined = cell.pieces.lazy.map { $0.trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty }.joined(separator: " ")
            return joined.contains("![") ? nil : joined
        }
        if heads > 0 {
            guard header.inHead, !rows.dropFirst().contains(where: { $0.inHead }) else { return nil }
        } else if !header.cells.allSatisfy({ $0.isHeader }) {
            // No header row (O29): every row is a body row.
            var cellRows: [[String]] = []
            cellRows.reserveCapacity(rows.count)
            for row in rows {
                var cells: [String] = []
                cells.reserveCapacity(row.cells.count)
                for cell in row.cells {
                    guard let shown = text(of: cell) else { return nil }
                    cells.append(shown)
                }
                cellRows.append(cells)
            }
            guard !Self.headerlessLayout(cellRows) else { return nil }
            let columns = cellRows.map(\.count).max() ?? 0
            let padded = cellRows.map { $0 + repeatElement("", count: columns - $0.count) }
            let alignments: [TextAlignment] = (0..<columns).map { column in
                guard column < header.cells.count else { return .leading }
                return header.cells[column].align ?? header.align ?? .leading
            }
            return HTMLDataTable(headers: [], rows: padded, alignments: alignments, style: .headerlessGrid,
                                 end: closer + 1, bandLines: rows.map(\.line), ids: ids)
        }
        let columns = header.cells.count
        let body = rows.dropFirst()
        guard !body.contains(where: { $0.cells.isEmpty || $0.cells.count > columns }) else { return nil }
        var headers: [String] = []
        for cell in header.cells {
            guard let shown = text(of: cell) else { return nil }
            headers.append(shown)
        }
        var bodyRows: [[String]] = []
        bodyRows.reserveCapacity(body.count)
        for bodyRow in body {
            var cells: [String] = []
            cells.reserveCapacity(columns)
            for cell in bodyRow.cells {
                guard let shown = text(of: cell) else { return nil }
                cells.append(shown)
            }
            cells.append(contentsOf: repeatElement("", count: columns - cells.count))
            bodyRows.append(cells)
        }
        let first = body.first
        let alignments: [TextAlignment] = (0..<columns).map { column in
            let head = header.cells[column]
            if let set = head.align ?? header.align { return set }
            if let first, column < first.cells.count, let set = first.cells[column].align ?? first.align { return set }
            return .leading
        }
        return HTMLDataTable(headers: headers, rows: bodyRows, alignments: alignments, style: .grid, end: closer + 1,
                             bandLines: rows.map(\.line), ids: ids)
    }

    /// Whether a text-only table without a header row (`htmlDataTable`,
    /// its cells' text by row) is a LAYOUT a grid would draw wrong, read
    /// from the reader's seat: a single row lays things side by side (a
    /// bar of links, two columns of text), never records; a single column
    /// frames lines (a callout, a menu) and has no columns to line up; an
    /// empty row or a table with no text would draw empty boxes; a table
    /// whose every filled cell is one link alone is a layout of links or
    /// buttons (`isLinkAlone`). Such a table stays the layout it was.
    static func headerlessLayout(_ rows: [[String]]) -> Bool {
        guard rows.count >= 2, (rows.map(\.count).max() ?? 0) >= 2,
              !rows.contains(where: \.isEmpty) else { return true }
        let filled = rows.joined().filter { !$0.isEmpty }
        return filled.isEmpty || filled.allSatisfy(isLinkAlone)
    }

    /// Whether a cell's text is one link and nothing else: an `<a …>…</a>`
    /// (inside any inline tags) or a Markdown `[label](destination)`, with
    /// only white space and tags outside it.
    static func isLinkAlone(_ cell: String) -> Bool {
        let text = cell[...]
        var outside = ""
        var depth = 0
        var links = 0
        var start = text.startIndex
        for (tag, range) in HTMLBlockSyntax.placedTags(in: text).tags {
            if depth == 0 { outside += text[start..<range.lowerBound] }
            start = range.upperBound
            guard tag.name == "a" else { continue }
            if tag.isClosing {
                depth = max(0, depth - 1)
            } else {
                depth += 1
                links += 1
            }
        }
        if depth == 0 { outside += text[start...] }
        let rest = outside.trimmingCharacters(in: .whitespaces)
        if rest.isEmpty { return links == 1 }
        guard links == 0, rest.hasPrefix("["), rest.hasSuffix(")"),
              let middle = rest.range(of: "]("), rest.range(of: "](", range: middle.upperBound..<rest.endIndex) == nil
        else { return false }
        return !rest[rest.index(after: rest.startIndex)..<middle.lowerBound].isEmpty
    }

    /// A line below a data table's opener that the page reads as something
    /// other than a cell's text or a table tag (`htmlDataTable`): blank, a
    /// fence, a quote, an ATX heading, a list item, a link, footnote or
    /// `: ` definition, a rule or underline, a Markdown table's separator.
    private static func refusedInDataTable(_ line: String) -> Bool {
        if MarkdownRenderer.isBlankLine(line) { return true }
        let trimmed = line.drop { $0 == " " || $0 == "\t" }
        guard let first = trimmed.first else { return true }
        switch first {
        case "`", "~":
            if trimmed.hasPrefix("```") || trimmed.hasPrefix("~~~") { return true }
        case ">", "#":
            return true
        case "[":
            if trimmed.contains("]:") { return true }
        case "*":
            if trimmed.hasPrefix("*[") { return true }
        case ":":
            if trimmed.dropFirst().first.map({ $0 == " " || $0 == "\t" }) ?? true { return true }
        case "\\":
            if trimmed.hasPrefix("\\[") || trimmed.hasPrefix("\\begin") { return true }
        default:
            break
        }
        let marks = trimmed.filter { $0 != " " && $0 != "\t" }
        if let mark = marks.first, "-*_=".contains(mark), marks.allSatisfy({ $0 == mark }) { return true }
        if MarkdownRenderer.isListItem(line) { return true }
        return trimmed.contains("|") && Self.isTableSeparator(String(trimmed))
    }

    /// Whether a cell's text holds a table tag the lexer did not read as
    /// one (`<td` with its `>` on the next line): such a table is refused,
    /// never drawn with a raw tag in a cell.
    private static func holdsBrokenTableTag(_ text: Substring) -> Bool {
        let lower = text.lowercased()
        return HTMLBlockSyntax.tableTags.contains { lower.contains("<" + $0) || lower.contains("</" + $0) }
    }
}
