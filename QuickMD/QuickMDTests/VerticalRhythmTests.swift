import XCTest
import SwiftUI
import AppKit

/// The vertical rhythm (`BlockLayout.Spacing`, VerticalRhythm.swift): rows are
/// CommonMark blocks, blank lines never add space, every gap is a multiple of
/// the body size, and print/PDF uses the same rules.
///
/// Gaps are checked as the READER sees them — the space above a row PLUS the
/// air the two blocks already have inside their rows (`realizedGap`) — against
/// the rules restated here independently (`expectedTarget`), not against
/// `BlockLayout.Spacing.above` itself.
final class VerticalRhythmTests: XCTestCase {

    // MARK: - Fixtures

    private typealias Spacing = BlockLayout.Spacing
    private var theme: MarkdownTheme { MarkdownTheme.cached(for: .light) }
    /// Rounding to whole points can move a gap by up to half a point.
    private let tolerance: CGFloat = 0.51

    /// Same deterministic stand-in for SwiftMath as `BlockHeightMeasurerTests`.
    private let math = MathRendering(
        inlineImage: { _, _, _ in NSImage(size: NSSize(width: 24, height: 12)) },
        displayHeight: { _, _, _ in 40 }
    )

    private func parse(_ markdown: String, fontScale: CGFloat = 1.0) -> [MarkdownBlock] {
        MarkdownBlockParser(theme: theme, fontScale: fontScale).parse(markdown)
    }

    private func measure(_ blocks: [MarkdownBlock], fontScale: CGFloat = 1.0,
                         width: CGFloat = 640) -> MeasuredBlocks {
        BlockHeightMeasurer.measure(blocks: blocks, theme: theme, fontScale: fontScale,
                                    contentWidth: width, math: math)
    }

    /// What the reader sees between row `index - 1` and row `index`: optical
    /// (baseline / cap top) around a heading unless the heading follows front
    /// matter, edge to edge otherwise.
    private func realizedGap(_ rows: [Spacing.Row], _ spacing: [CGFloat], _ index: Int) -> CGFloat {
        let previous = rows[index - 1], next = rows[index]
        if isOptical(previous.role, next.role) {
            return previous.edges.inkBelow + spacing[index] + next.edges.inkAbove
        }
        return previous.edges.boxBelow + spacing[index] + next.edges.boxAbove
    }

    private func isOptical(_ previous: Spacing.Role, _ next: Spacing.Role) -> Bool {
        if case .frontMatter = previous { return false }
        if case .heading = previous { return true }
        if case .heading = next { return true }
        return false
    }

    /// The approved values, in body-size units.
    private func expectedTarget(_ previous: Spacing.Role, _ next: Spacing.Role) -> CGFloat {
        switch (previous, next) {
        case (.heading(let upper), .heading(let lower)) where lower > upper: return 2.0
        case (.frontMatter, .heading): return 1.75
        case (_, .heading(let level)): return [4.75, 4.25, 3.75, 3.5, 3.5, 3.5][level - 1]
        case (.heading, _): return 2.25
        default: return 1.75
        }
    }

    /// Every gap of `markdown` at `fontScale` equals its target.
    private func assertEveryGapOnTarget(_ markdown: String, fontScale: CGFloat = 1.0,
                                        file: StaticString = #filePath, line: UInt = #line) {
        let measured = measure(parse(markdown, fontScale: fontScale), fontScale: fontScale)
        let rows = measured.rhythm
        let spacing = measured.table.spacingAbove
        XCTAssertEqual(spacing.first, 0, "first row", file: file, line: line)
        let u = 14 * fontScale
        for index in rows.indices.dropFirst() where !rows[index].joinsPrevious {
            let expected = expectedTarget(rows[index - 1].role, rows[index].role) * u
            XCTAssertEqual(realizedGap(rows, spacing, index), expected, accuracy: tolerance,
                           "row \(index - 1) \(rows[index - 1].role) → row \(index) \(rows[index].role) at \(fontScale)",
                           file: file, line: line)
        }
    }

    private func plain(_ block: MarkdownBlock) -> String {
        guard case .text(let attributed) = block.content else { return "" }
        return String(attributed.characters)
    }

    // MARK: - Blank lines

    func testBlankLinesBetweenBlocksAreNeutral() {
        let pairs: [(String, String)] = [
            ("## Heading\n\nParagraph text.", "## Heading\nParagraph text."),
            ("# Title\n\n\n\nParagraph text.", "# Title\nParagraph text."),
            ("Paragraph text.\n\n- one\n- two", "Paragraph text.\n- one\n- two"),
            ("Paragraph text.\n\n1. one\n2. two", "Paragraph text.\n1. one\n2. two"),
            ("```\ncode\n```\n\nParagraph text.", "```\ncode\n```\nParagraph text."),
            ("Paragraph text.\n\n---\n\nMore text.", "Paragraph text.\n\n---\nMore text."),
        ]
        for (loose, tight) in pairs {
            let a = parse(loose), b = parse(tight)
            XCTAssertEqual(a.count, b.count, loose)
            XCTAssertEqual(a.map(plain), b.map(plain), loose)
            let ma = measure(a), mb = measure(b)
            XCTAssertEqual(ma.table.heights, mb.table.heights, loose)
            XCTAssertEqual(ma.table.spacingAbove, mb.table.spacingAbove, loose)
        }
    }

    func testTextRowsCarryNoBlankLinesOrTrailingBreak() {
        let blocks = parse("First paragraph.\n\n\n\nSecond paragraph.\n\n")
        XCTAssertEqual(blocks.map(plain), ["First paragraph.", "Second paragraph."])
        XCTAssertEqual(blocks.map(\.sourceLine), [0, 4])
    }

    /// CommonMark: a blank line is nothing but spaces and tabs. A line of
    /// no-break spaces (U+00A0) is text — `CharacterSet.whitespaces` counted
    /// it blank. After text it continues the paragraph; alone it is a
    /// paragraph of its own, one empty-looking line (GitHub: `<p>&nbsp;</p>`).
    /// It ends no block and separates none.
    func testALineOfNoBreakSpacesIsTextNotABlankLine() {
        let nbsp = "\u{00A0}"
        let continued = parse("Para one\n\(nbsp)\nPara two")
        XCTAssertEqual(continued.count, 1)
        XCTAssertEqual(plain(continued[0]), "Para one \(nbsp) Para two")
        let alone = parse("Para one\n\n\(nbsp)\(nbsp)\n\nPara two")
        XCTAssertEqual(alone.map(plain), ["Para one", "\(nbsp)\(nbsp)", "Para two"])
        XCTAssertEqual(measure(alone).table.heights[1], measure(alone).table.heights[0], "one line")
        // No separator in a list: one tight list.
        XCTAssertEqual(parse("- a\n\(nbsp)\n- b").count, 1)
        // A quote body: one paragraph.
        guard case .blockquote(let body, _) = parse("> a\n> \(nbsp)\n> b")[0].content else {
            return XCTFail("not a quote")
        }
        XCTAssertEqual(String(MarkdownRenderer(theme: theme).renderQuotedBody(body).characters), "a \(nbsp) b")
        // Spaces and tabs are still a blank line.
        XCTAssertEqual(parse("Para one\n \t \nPara two").count, 2)
        XCTAssertTrue(MarkdownRenderer.isBlankLine(" \t "))
        XCTAssertTrue(MarkdownRenderer.isBlankLine(""))
        XCTAssertFalse(MarkdownRenderer.isBlankLine(nbsp))
        XCTAssertFalse(MarkdownRenderer.isBlankLine(" \(nbsp)\t"))
    }

    func testRowsAreCommonMarkBlocks() {
        let blocks = parse("Intro line one\nintro line two.\n- item a\n- item b\n\nOutro.\n***\nAfter the rule.")
        XCTAssertEqual(blocks.map(plain).count, 5, "\(blocks.map(plain))")
        XCTAssertEqual(blocks.map(\.sourceLine), [0, 2, 5, 6, 7])
        XCTAssertTrue(blocks.allSatisfy { !$0.joinsPrevious })
    }

    /// CommonMark: only a bullet, or an ordered item numbered 1 (`1.` or
    /// `1)`), interrupts a paragraph. `1984. …` after paragraph text continues
    /// the paragraph — its text, in its row, with no gap.
    func testOnlyAnItemThatMayInterruptAParagraphStartsARow() {
        for line in ["- item", "* item", "+ item", "- [ ] task", "1. first", "1) first"] {
            XCTAssertEqual(parse("Paragraph text.\n" + line).count, 2, line)
        }
        for line in ["1984. A year", "2. second", "2) second", "-", "1."] {
            XCTAssertEqual(parse("Paragraph text.\n" + line).count, 1, line)
        }
        // CommonMark: the rest of the paragraph, drawn as its text — no item
        // marker, no line of its own — and searched and copied as such.
        let blocks = parse("Paragraph text.\n1984. A year\n1985) Another")
        XCTAssertEqual(plain(blocks[0]), "Paragraph text. 1984. A year 1985) Another")
        XCTAssertEqual(DocumentSearch.computeMatches(in: blocks, term: "text. 1984. A year 1985)").matchBlockIds.count, 1)
        // After a hard break: a line of its own, still text (the
        // paragraph's next line, no item).
        let afterBreak = parse("Paragraph text.  \n1984. A year")
        XCTAssertEqual(afterBreak.count, 1)
        DrawnLines.assertBreaks(DrawnLines.of(afterBreak.first), ["Paragraph text.", "1984. A year"])
        // A list that starts a row is still a list, whatever its number or
        // delimiter (drawn `n.`, as GitHub draws both).
        XCTAssertEqual(parse("Text.\n\n3. third\n4. fourth").count, 2)
        XCTAssertTrue(plain(parse("1984) A year")[0]).hasPrefix("1984. A year"), plain(parse("1984) A year")[0]))
        // Inside a list, an item of any number is the next item — numbered
        // as the next one (#61). GitHub: `<ol><li>one</li><li>two</li></ol>`.
        XCTAssertTrue(plain(parse("1. one\n1984. two")[0]).contains("\n2. two"), plain(parse("1. one\n1984. two")[0]))
    }

    // MARK: - Headings

    func testEveryBlockUnderAHeadingGetsTheSameOpticalGap() {
        let followers = [
            "Paragraph text.",
            "- bullet one\n- bullet two",
            "1. first\n2. second",
            "```swift\nlet x = 1\n```",
            "> A quote.",
            "> [!NOTE]\n> An alert.",
            "| a | b |\n|---|---|\n| 1 | 2 |",
            "$$\nx^2\n$$",
            "```mermaid\ngraph TD; A-->B\n```",
            "![alt](missing.png)",
            "***",
        ]
        for follower in followers {
            let measured = measure(parse("## Heading\n\n" + follower))
            XCTAssertEqual(measured.rhythm.count, 2, follower)
            XCTAssertEqual(realizedGap(measured.rhythm, measured.table.spacingAbove, 1), 2.25 * 14,
                           accuracy: tolerance, follower)
            // …and the same air above a heading, whatever precedes it.
            let above = measure(parse(follower + "\n\n## Heading"))
            XCTAssertEqual(realizedGap(above.rhythm, above.table.spacingAbove, above.rhythm.count - 1), 4.25 * 14,
                           accuracy: tolerance, follower)
        }
    }

    func testHeadingTargetsPerLevelAndUnderAParent() {
        for level in 1...6 {
            let hashes = String(repeating: "#", count: level)
            assertEveryGapOnTarget("Paragraph text.\n\n\(hashes) Heading \(level)\n\nParagraph text.")
        }
        assertEveryGapOnTarget("# Title\n## Section\n### Subsection\nText.\n## Next section\n### Deeper\n#### Deepest")
        let under = measure(parse("# Title\n## Section"))
        XCTAssertEqual(realizedGap(under.rhythm, under.table.spacingAbove, 1), 2.0 * 14, accuracy: tolerance)
    }

    func testFrontMatterToTitleIsOneMarginEdgeToEdge() {
        // The properties table, and the yaml code block the parser falls back
        // to when `FrontMatter` cannot read the YAML (a nested map here) —
        // on screen and in print.
        let renderer = MarkdownRenderer(colorScheme: .light)
        for markdown in ["---\ntitle: Notes\ntags: [a, b]\n---\n# Notes\n\nText.",
                         "---\nauthor:\n  name: X\n---\n# Notes\n\nText."] {
            let blocks = parse(markdown)
            XCTAssertTrue(blocks[0].isFrontMatter, markdown)
            let measured = measure(blocks)
            XCTAssertEqual(measured.rhythm.first?.role, .frontMatter, markdown)
            XCTAssertEqual(measured.rhythm.count, 3)
            XCTAssertEqual(realizedGap(measured.rhythm, measured.table.spacingAbove, 1), 1.75 * 14,
                           accuracy: tolerance, markdown)
            let printRows = blocks.map { PrintRhythm.row(for: $0, renderer: renderer, width: 532) }
            XCTAssertEqual(printRows.first?.role, .frontMatter, markdown)
            XCTAssertEqual(realizedGap(printRows, Spacing.column(printRows, fontScale: 1), 1), 1.75 * 14,
                           accuracy: tolerance, markdown)
        }
        if case .codeBlock(_, let language) = parse("---\nauthor:\n  name: X\n---\n# Notes")[0].content {
            XCTAssertEqual(language, "yaml")
        } else {
            XCTFail("the fallback is a yaml code block")
        }
    }

    func testAYamlFenceOnTheFirstLineIsAnOrdinaryCodeBlock() {
        let blocks = parse("```yaml\ntitle: Notes\n```\n# Notes")
        XCTAssertFalse(blocks[0].isFrontMatter)
        XCTAssertEqual(measure(blocks).rhythm.first?.role, .box)
        XCTAssertFalse(parse("# Notes\n\n---\ntitle: x\n---")[1...].contains { $0.isFrontMatter })
    }

    /// Where the eye sees a block start under a heading: the heading's last
    /// baseline to the next block's first ink — measured independently of
    /// the rhythm's own edges.
    private func eyeGapUnderHeading(_ follower: String, fontScale: CGFloat,
                                    firstInk: (MarkdownBlock, MeasuredBlocks) -> CGFloat) -> CGFloat {
        let blocks = parse("## Heading\n\n" + follower, fontScale: fontScale)
        let measured = measure(blocks, fontScale: fontScale)
        return measured.rhythm[0].edges.inkBelow + measured.table.spacingAbove[1] + firstInk(blocks[1], measured)
    }

    /// The owner's measurement: `## Quotes` → the quote's first line read
    /// 35 pt, `## Loose ordered list` → its first line 30.5 pt. The quote's
    /// bar starts above its text; the eye reads the text.
    func testAQuoteUnderAHeadingSitsWhereAParagraphWould() {
        for scale: CGFloat in [1, 1.5] {
            let capTop = { (block: MarkdownBlock, measured: MeasuredBlocks, padding: CGFloat, width: CGFloat) in
                let ink = BlockHeightMeasurer.textInk(text: measured.converted[block.id]!, width: width)
                return padding + ink.firstBaseline - ink.firstCapHeight
            }
            let paragraph = eyeGapUnderHeading("Some paragraph text.", fontScale: scale) {
                capTop($0, $1, 0, BlockLayout.clampedWidth(640))
            }
            let quote = eyeGapUnderHeading("> Some quoted text.", fontScale: scale) {
                capTop($0, $1, BlockLayout.Quote.verticalPadding,
                       BlockLayout.Quote.bodyWidth(contentWidth: 640, level: 1))
            }
            XCTAssertEqual(quote, paragraph, accuracy: 1, "at \(scale)")
            // …and above a heading, from the quote's last baseline.
            assertEveryGapOnTarget("> A quote.\n\n## Next", fontScale: scale)
        }
    }

    /// A diagram has no frame: the eye sees it start at its first ink,
    /// Mermaid's padding inside the picture.
    func testADiagramUnderAHeadingStartsWhereAParagraphWould() {
        for scale: CGFloat in [1, 1.5] {
            let paragraph = eyeGapUnderHeading("Some paragraph text.", fontScale: scale) { block, measured in
                let ink = BlockHeightMeasurer.textInk(text: measured.converted[block.id]!,
                                                      width: BlockLayout.clampedWidth(640))
                return ink.firstBaseline - ink.firstCapHeight
            }
            let diagram = eyeGapUnderHeading("```mermaid\ngraph TD; A-->B\n```", fontScale: scale) { _, _ in
                BlockLayout.Document.mermaidOuterVerticalPadding + BlockLayout.Mermaid.verticalPadding
                    + BlockLayout.Mermaid.inkInset * scale
            }
            XCTAssertEqual(diagram, paragraph, accuracy: 1, "at \(scale)")
        }
    }

    // MARK: - Between other blocks

    func testNonHeadingPairsAreOneMarginApart() {
        assertEveryGapOnTarget("""
        First paragraph.

        Second paragraph.
        - a list
        - of items

        ```
        code
        ```
        > A quote.

        | a | b |
        |---|---|
        | 1 | 2 |

        > [!TIP]
        > An alert.

        $$
        y = x
        $$

        ***
        Last paragraph.
        """)
    }

    func testGapsScaleWithFontScale() {
        let document = """
        # Title
        Intro paragraph.

        - list one
        - list two

        ```
        code
        ```

        ## Section
        | a | b |
        |---|---|
        | 1 | 2 |

        ### Subsection
        > A quote.
        """
        for fontScale: CGFloat in [1.0, 1.25, 1.5] {
            assertEveryGapOnTarget(document, fontScale: fontScale)
        }
        let at100 = measure(parse(document)).table.spacingAbove
        let at150 = measure(parse(document, fontScale: 1.5), fontScale: 1.5).table.spacingAbove
        XCTAssertGreaterThan(at150.reduce(0, +), at100.reduce(0, +) * 1.4)
    }

    func testFirstRowHasNoSpaceAbove() {
        for markdown in ["# Title", "Text.", "```\ncode\n```", "> quote", "---\ntitle: x\n---\nText."] {
            XCTAssertEqual(measure(parse(markdown)).table.spacingAbove.first, 0, markdown)
        }
    }

    // MARK: - Cuts

    func testLongListIsCutSeamlessly() {
        let list = (1...70).map { "- item \($0)" }.joined(separator: "\n")
        let blocks = parse("Intro.\n\n" + list)
        XCTAssertEqual(blocks.count, 4)
        XCTAssertEqual(blocks.map(\.joinsPrevious), [false, false, true, true])
        let limit = MarkdownBlockParser.textChunkLineLimit
        XCTAssertEqual(blocks.map(\.sourceLine), [0, 2, 2 + limit, 2 + 2 * limit])
        let measured = measure(blocks)
        XCTAssertEqual(measured.table.spacingAbove[2], 0)
        XCTAssertEqual(measured.table.spacingAbove[3], 0)
        XCTAssertGreaterThan(measured.table.spacingAbove[1], 0)

        // A copy across the cuts reads as one list: a line break at each cut.
        let selection = DocumentSelection(anchor: SelectionPoint(row: 1, offset: 0),
                                          focus: SelectionPoint(row: 3, offset: measured.converted[blocks[3].id]!.length))
        let output = DocumentCopyBuilder.build(parts: SelectionRows.parts(
            of: selection, blocks: blocks, text: { measured.converted[$0.id] }, table: { _ in nil }))
        XCTAssertFalse(output.plain.contains("\n\n"))
        XCTAssertEqual(output.plain.components(separatedBy: "\n").count, 70)
    }

    func testNestedQuoteGroupsJoinTheirQuote() {
        // The empty `>` line closes the inner quote's paragraph: without it
        // `> outer again` would continue that paragraph lazily (CommonMark).
        let blocks = parse("Text.\n\n> outer\n>> inner\n>\n> outer again\n\n> separate quote")
        XCTAssertEqual(blocks.count, 5)
        XCTAssertEqual(blocks.map(\.joinsPrevious), [false, false, true, true, false])
        let measured = measure(blocks)
        XCTAssertEqual(Array(measured.table.spacingAbove[2...3]), [0, 0])
        XCTAssertGreaterThan(measured.table.spacingAbove[4], 0)
    }

    func testCopyJoinsSeparateBlocksWithABlankLine() {
        let blocks = parse("One.\n\nTwo.")
        let measured = measure(blocks)
        let selection = DocumentSelection(anchor: SelectionPoint(row: 0, offset: 0),
                                          focus: SelectionPoint(row: 1, offset: 4))
        let output = DocumentCopyBuilder.build(parts: SelectionRows.parts(
            of: selection, blocks: blocks, text: { measured.converted[$0.id] }, table: { _ in nil }))
        XCTAssertEqual(output.plain, "One.\n\nTwo.")
    }

    // MARK: - Ordered lists split into rows

    func testLooseOrderedListKeepsOneTextEdge() {
        let loose = parse((1...10).map { "\($0). item \($0)" }.joined(separator: "\n\n"))
        let tight = parse((1...10).map { "\($0). item \($0)" }.joined(separator: "\n"))
        XCTAssertEqual(loose.count, 10)
        XCTAssertEqual(tight.count, 1)
        let measured = measure(loose)
        let headIndents = loose.map { block -> CGFloat in
            let style = measured.converted[block.id]?.attribute(.paragraphStyle, at: 0, effectiveRange: nil)
            return (style as? NSParagraphStyle)?.headIndent ?? -1
        }
        let tightString = measure(tight).converted[tight[0].id]!
        let tightIndent = (tightString.attribute(.paragraphStyle, at: 0, effectiveRange: nil) as? NSParagraphStyle)?.headIndent
        XCTAssertEqual(Set(headIndents).count, 1, "\(headIndents)")
        XCTAssertEqual(headIndents.first, tightIndent)
    }

    /// The paragraph head indent of every ordered item in the text rows, in
    /// reading order — where each item's text starts.
    private func orderedItemIndents(_ blocks: [MarkdownBlock]) throws -> [CGFloat] {
        var indents: [CGFloat] = []
        for block in blocks {
            guard case .text(let attributed) = block.content else { continue }
            let string = try NSAttributedString(attributed, including: \.appKit)
            let text = string.string as NSString
            text.enumerateSubstrings(in: NSRange(location: 0, length: text.length), options: .byParagraphs) {
                paragraph, range, _, _ in
                guard let paragraph, paragraph.range(of: #"^\s*\d+\.\s"#, options: .regularExpression) != nil
                else { return }
                let style = string.attribute(.paragraphStyle, at: range.location, effectiveRange: nil)
                indents.append((style as? NSParagraphStyle)?.headIndent ?? -1)
            }
        }
        return indents
    }

    /// A list longer than a text row may be (`textChunkLineLimit`) is cut into
    /// rows; 1.14.4 measured the widest marker per ROW, so items 1–8 above
    /// the cut hung under "8. " and items 9–12 below it under "12. " — two
    /// text edges in one list. The widest marker is the LIST's.
    func testAnOrderedListCutIntoRowsKeepsOneTextEdge() throws {
        // Each sub-list at its item's content column ("10. " is 4 wide): at
        // three columns under `10.` it would not be the item's (GitHub ends
        // the list there; the level is the nesting depth since 1.17).
        let items = (1...12).map { n -> String in
            let pad = String(repeating: " ", count: "\(n). ".count)
            return "\(n). item \(n)\n\(pad)- sub a\n\(pad)- sub b\n\(pad)- sub c"
        }
        let blocks = parse(items.joined(separator: "\n"))
        XCTAssertEqual(blocks.count, 2)
        XCTAssertEqual(blocks.map(\.joinsPrevious), [false, true])
        let indents = try orderedItemIndents(blocks)
        XCTAssertEqual(indents.count, 12)
        XCTAssertEqual(Set(indents).count, 1, "\(indents)")
    }

    /// The steps of a list whose items each hold a code block: every step is
    /// a row of its own between two code blocks, and 1.14.4 hung each under
    /// its OWN number — the digits are proportional, so "1. " to "9. " each
    /// started the text at a different x and "10. " further right still.
    func testOrderedStepsWithCodeBlocksKeepOneTextEdge() throws {
        // Each fence at its item's content column ("10. " is 4 wide): GitHub
        // keeps one list, `<ol start="8"><li>Step 8<pre>…</li>…<li>Step 11<pre>…</li></ol>`.
        let steps = (1...11).map { n -> String in
            let pad = String(repeating: " ", count: "\(n). ".count)
            return "\(n). Step \(n)\n\(pad)```sh\n\(pad)run \(n)\n\(pad)```"
        }
        let blocks = parse(steps.joined(separator: "\n"))
        XCTAssertEqual(blocks.filter { if case .codeBlock = $0.content { return true }; return false }.count, 11)
        let indents = try orderedItemIndents(blocks)
        XCTAssertEqual(indents.count, 11)
        XCTAssertEqual(Set(indents).count, 1, "\(indents)")

        // A fence at 3 columns under "10. " (content column 4) is NOT the
        // item's (#61 review): GitHub ends the list there,
        // `…<li>Step 10</li></ol><pre>run 10</pre><ol start="11"><li>Step 11</li></ol>`,
        // so "11." is a list of its own and hangs under itself.
        let short = (8...11).map { "\($0). Step \($0)\n   ```sh\n   run \($0)\n   ```" }
        let shortIndents = try orderedItemIndents(parse(short.joined(separator: "\n")))
        XCTAssertEqual(shortIndents.count, 4)
        XCTAssertEqual(Set(shortIndents[0..<3]).count, 1, "\(shortIndents)")
        XCTAssertNotEqual(shortIndents[2], shortIndents[3], "\(shortIndents)")

        // A block NOT under the list (not indented) ends it: the list after
        // it hangs on its own.
        let separate = try orderedItemIndents(parse("1. a\n2. b\n\n```\ncode\n```\n\n10. c"))
        XCTAssertEqual(separate.count, 3)
        XCTAssertEqual(separate[0], separate[1])
        XCTAssertNotEqual(separate[1], separate[2])
    }

    /// ⌘G into a block taller than the window whose view is not on display:
    /// the jump goes to the block and aims at the match when it lands. The
    /// reader scrolling inside the block during the glide used to leave the
    /// aim in place (only "is the anchor row still there" was checked, and
    /// the glide ends on it), so the view was yanked to the match. Their
    /// scroll takes the aim away now; nothing else does until it is taken.
    func testASearchJumpsAimAtItsMatchIsDroppedWhenTheReaderScrolls() {
        var aim = PendingMatchAim()
        aim.jumped(to: "code-3", needsMatch: true)
        XCTAssertEqual(aim.blockId, "code-3")   // lands untouched: aims
        aim.readerScrolled()
        XCTAssertNil(aim.blockId)               // a wheel during the glide: stays where they are
        aim.jumped(to: "code-3", needsMatch: false)
        XCTAssertNil(aim.blockId)               // the match was known: centred at once
        aim.jumped(to: "table-1", needsMatch: true)
        aim.jumped(to: "code-9", needsMatch: true)
        XCTAssertEqual(aim.blockId, "code-9")   // the latest jump's
        aim.drop()
        XCTAssertNil(aim.blockId)               // a new table
    }

    /// An alert marker is `[!KIND]` with spaces or tabs around it (GitHub,
    /// gh api markdown in gfm mode): a no-break space after it leaves a
    /// plain quote; two trailing spaces still make the alert.
    func testAnAlertMarkerTakesSpacesAndTabsOnly() throws {
        XCTAssertEqual(try quoteShape("> [!NOTE]\u{00A0}\n> body\n"), ["q1:[!NOTE]\u{00A0}\nbody"])
        XCTAssertEqual(try quoteShape("> [!NOTE]  \n> body\n"), ["alert:note:body"])
        XCTAssertEqual(try quoteShape("> [!NOTE]\t\n> body\n"), ["alert:note:body"])
        XCTAssertEqual(try quoteShape("> [!NOTE]\n> body\n"), ["alert:note:body"])
        XCTAssertNil(AlertKind(markerLine: "\u{2003}[!TIP]"))
        XCTAssertEqual(AlertKind(markerLine: " [!TIP] "), .tip)
    }

    /// Which wheel events are the reader's scroll and drop a jump's aim: the
    /// ones that move the document. Fingers resting on the trackpad
    /// (`.mayBegin`), a gesture's end and zero-delta events used to drop it
    /// too, so ⌘G with fingers on the trackpad landed on the block's centre.
    func testOnlyAWheelEventThatScrollsDropsTheAim() {
        let scrolls = PendingMatchAim.isReaderScroll
        XCTAssertFalse(scrolls([.mayBegin], [], 0))           // fingers resting
        XCTAssertFalse(scrolls([], [], 0))                    // a zero-delta event
        XCTAssertFalse(scrolls([.ended], [], 0))              // the gesture lifts
        XCTAssertFalse(scrolls([.cancelled], [], 0))
        XCTAssertFalse(scrolls([.stationary], [], 0))
        XCTAssertFalse(scrolls([], [.ended], 0))              // momentum runs out
        XCTAssertTrue(scrolls([], [], -3))                    // a mouse wheel notch
        XCTAssertTrue(scrolls([.began], [], 0))               // a gesture starts
        XCTAssertTrue(scrolls([.changed], [], 1.5))
        XCTAssertTrue(scrolls([], [.began], 0))               // momentum
        XCTAssertTrue(scrolls([], [.changed], -12))
    }

    // MARK: - The reader's scroll stops a jump's glide (1.15)

    /// ⌘G glides 0.25 s to the match. A scroll by the reader during the
    /// glide stops it: the glide is over at once, and its animation's
    /// completion — which AppKit still delivers — neither finishes the jump
    /// (no aim, no second jump) nor ends a later glide. The next ⌘G glides
    /// and lands normally.
    func testTheReadersScrollStopsTheGlideAndItsCompletionIsIgnored() {
        var glide = ScrollGlide()
        XCTAssertFalse(glide.readerScrolled(), "no glide: nothing to stop")

        let first = glide.start()
        XCTAssertTrue(glide.isRunning)
        XCTAssertTrue(glide.readerScrolled(), "a scroll during the glide stops it")
        XCTAssertFalse(glide.isRunning)
        XCTAssertFalse(glide.readerScrolled(), "momentum after the stop: already stopped")
        XCTAssertFalse(glide.landed(first), "the stopped glide's completion does nothing")

        let second = glide.start()
        XCTAssertFalse(glide.landed(first), "a stale completion does not end the next glide")
        XCTAssertTrue(glide.isRunning)
        XCTAssertTrue(glide.landed(second), "the next glide lands and finishes its jump")
        XCTAssertFalse(glide.isRunning)
        XCTAssertFalse(glide.readerScrolled(), "after landing a scroll stops nothing")
    }

    /// A glide replaced by a newer one (⌘G pressed twice quickly, a height
    /// report re-aiming the jump) — only the newest completion counts; a
    /// non-animated placement ends the jumping state but keeps the pre-1.15
    /// completion semantics (the glide is not stopped there).
    func testOnlyTheNewestGlideLandsAndSettlingKeepsItsCompletion() {
        var glide = ScrollGlide()
        let old = glide.start()
        let new = glide.start()
        XCTAssertFalse(glide.landed(old))
        XCTAssertTrue(glide.isRunning)
        XCTAssertTrue(glide.landed(new))

        let settled = glide.start()
        glide.settle()
        XCTAssertFalse(glide.isRunning)
        XCTAssertFalse(glide.readerScrolled(), "settled: no glide to stop")
        XCTAssertTrue(glide.landed(settled))
    }

    /// Only a scroll the reader STARTS during the glide stops it. A flick
    /// whose momentum is still running when ⌘G is pressed must not: the
    /// jump would stop after one frame and the match never show. A mostly
    /// horizontal swipe never does (the document does not scroll sideways).
    func testOnlyAScrollStartedDuringTheGlideStopsIt() {
        var glide = ScrollGlide()
        func wheel(_ phase: NSEvent.Phase, _ momentum: NSEvent.Phase,
                   dx: CGFloat = 0, dy: CGFloat) -> Bool {
            glide.scrollWheel(phase: phase, momentumPhase: momentum, deltaX: dx, deltaY: dy)
        }

        XCTAssertFalse(wheel([], [], dy: -3), "no glide: nothing to stop")

        // A flick from before ⌘G: its momentum tail (and the fingers of a
        // gesture already under way) are ignored; the glide lands.
        var token = glide.start()
        XCTAssertFalse(wheel([], [.changed], dy: -14), "momentum of an earlier flick")
        XCTAssertFalse(wheel([], [.ended], dy: 0))
        XCTAssertFalse(wheel([.changed], [], dy: -4), "a gesture that began before the glide")
        XCTAssertTrue(glide.isRunning)
        XCTAssertTrue(glide.landed(token), "the glide reaches the match")

        // A mouse wheel tick (no phases) is new input: it stops the glide.
        token = glide.start()
        XCTAssertTrue(wheel([], [], dy: -3), "a wheel tick")
        XCTAssertFalse(glide.isRunning)
        XCTAssertFalse(glide.landed(token))

        // A trackpad gesture that begins during the glide stops it — on its
        // first vertical movement; its own momentum later finds it stopped.
        token = glide.start()
        XCTAssertFalse(wheel([.mayBegin], [], dy: 0), "fingers resting")
        XCTAssertFalse(wheel([.began], [], dy: 0), "began, nothing moved yet")
        XCTAssertTrue(glide.isRunning)
        XCTAssertTrue(wheel([.changed], [], dy: -2), "the new gesture moves")
        XCTAssertFalse(wheel([], [.began], dy: -20), "its momentum: already stopped")
        XCTAssertFalse(glide.landed(token))

        token = glide.start()
        XCTAssertTrue(wheel([.began], [], dy: 1.5), "a began that moves stops at once")

        // Horizontal: never, also not a gesture begun during the glide.
        token = glide.start()
        XCTAssertFalse(wheel([], [], dx: 4, dy: 0), "a sideways wheel tilt")
        XCTAssertFalse(wheel([.began], [], dx: 6, dy: 1), "|dx| > |dy|")
        XCTAssertFalse(wheel([.changed], [], dx: -9, dy: 2))
        XCTAssertTrue(glide.isRunning)
        XCTAssertTrue(wheel([.changed], [], dx: 2, dy: -5), "the same gesture turns vertical")

        // The momentum flag belongs to one glide: the next one ignores a
        // tail again.
        token = glide.start()
        XCTAssertFalse(wheel([], [.changed], dy: -8))
        XCTAssertTrue(glide.landed(token))
    }

    /// Real wheel events, built the way a mouse driver (and the E2E tool
    /// `kb scroll:`) posts them — `CGEvent(scrollWheelEvent2Source:units:…)`,
    /// no scroll phase, no momentum phase — and converted by AppKit: a small
    /// PIXEL delta (smooth-scrolling drivers: precise, continuous, −12 →
    /// `scrollingDeltaY` −12 while `deltaY` is only −1.2) and a LINE notch
    /// (not precise, −1) both stop a running glide; a horizontal tilt does
    /// not. Pins the fields the coordinator reads (`scrollingDeltaY`, not
    /// the line-quantised `deltaY`).
    func testRealWheelEventsStopTheGlide() throws {
        let source = CGEventSource(stateID: .hidSystemState)
        func wheel(_ units: CGScrollEventUnit, dy: Int32, dx: Int32 = 0) throws -> NSEvent {
            let cg = try XCTUnwrap(CGEvent(scrollWheelEvent2Source: source, units: units,
                                           wheelCount: 2, wheel1: dy, wheel2: dx, wheel3: 0))
            cg.flags = []
            return try XCTUnwrap(NSEvent(cgEvent: cg))
        }
        for (event, label) in [(try wheel(.pixel, dy: -12), "pixel −12"), (try wheel(.pixel, dy: 1), "pixel +1"),
                               (try wheel(.line, dy: -1), "line −1")] {
            XCTAssertEqual(event.type, .scrollWheel)
            XCTAssertTrue(event.phase.isEmpty && event.momentumPhase.isEmpty, label)
            var glide = ScrollGlide()
            let token = glide.start()
            XCTAssertTrue(glide.scrollWheel(phase: event.phase, momentumPhase: event.momentumPhase,
                                            deltaX: event.scrollingDeltaX, deltaY: event.scrollingDeltaY), label)
            XCTAssertFalse(glide.landed(token), label)
        }
        let tilt = try wheel(.pixel, dy: 0, dx: 8)
        var glide = ScrollGlide()
        _ = glide.start()
        XCTAssertFalse(glide.scrollWheel(phase: tilt.phase, momentumPhase: tilt.momentumPhase,
                                         deltaX: tilt.scrollingDeltaX, deltaY: tilt.scrollingDeltaY))
    }

    /// The AppKit half, stopped MID-FLIGHT: an animated clip-origin scroll
    /// stopped by `ScrollGlide.stop` after its first frames stays where it
    /// was (between start and target, on a whole device pixel), the stopped
    /// animation's completion is ignored by the token, a scroll after the
    /// stop is kept, and the next glide runs to its target. Before 1.15 the
    /// animation went on setting the origin and ended on its target.
    /// No timing assertion: the glide is long (20 s — at 2 s a main thread
    /// starved for that long by a loaded machine would first see the origin
    /// at the target) and the stop comes as soon as the origin has left 0,
    /// whenever that is on this machine.
    /// (Probe on the dev Mac at the real 0.25 s, stop after 80 ms: stopped
    /// at 1168 of 5000 — window off screen — or 1270 — on screen — and
    /// stayed there.)
    func testAGlideStoppedMidFlightStaysWhereItWas() {
        let scrollView = NSScrollView(frame: NSRect(x: 0, y: 0, width: 400, height: 400))
        scrollView.documentView = NSView(frame: NSRect(x: 0, y: 0, width: 400, height: 20_000))
        let window = NSWindow(contentRect: scrollView.frame, styleMask: [.titled],
                              backing: .buffered, defer: false)
        window.contentView = scrollView
        let clip = scrollView.contentView
        var glide = ScrollGlide()

        func animate(to y: CGFloat, duration: TimeInterval, token: Int) -> XCTestExpectation {
            let finished = expectation(description: "glide to \(y) finished")
            NSAnimationContext.runAnimationGroup({ context in
                context.duration = duration
                clip.animator().setBoundsOrigin(NSPoint(x: 0, y: y))
            }, completionHandler: {
                XCTAssertEqual(glide.landed(token), y == 8_000, "only the unstopped glide lands")
                finished.fulfill()
            })
            return finished
        }

        let target: CGFloat = 5_000
        let stopped = animate(to: target, duration: 20, token: glide.start())
        let giveUp = Date(timeIntervalSinceNow: 30)
        while clip.bounds.origin.y == 0, Date() < giveUp {
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.01))
        }
        XCTAssertTrue(glide.scrollWheel(phase: [], momentumPhase: [], deltaX: 0, deltaY: -3))
        ScrollGlide.stop(clip)
        let stoppedAt = clip.bounds.origin.y
        XCTAssertGreaterThan(stoppedAt, 0, "the animation ran in this host")
        XCTAssertLessThan(stoppedAt, target, "stopped mid-flight")
        let scale = window.backingScaleFactor
        XCTAssertEqual((stoppedAt * scale).rounded(), stoppedAt * scale, "a whole device pixel")

        wait(for: [stopped], timeout: 30)
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.3))
        XCTAssertEqual(clip.bounds.origin.y, stoppedAt, "no snap to the target after the stop")

        clip.scroll(to: NSPoint(x: 0, y: stoppedAt + 30))   // the reader's scroll goes on
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.3))
        XCTAssertEqual(clip.bounds.origin.y, stoppedAt + 30)

        // The resting origin is on a device pixel: NSClipView snaps any
        // origin it is given (so `stop` needs no rounding of its own).
        clip.setBoundsOrigin(NSPoint(x: 0, y: 1_234.3))
        ScrollGlide.stop(clip)
        XCTAssertEqual(clip.bounds.origin.y, (1_234.3 * scale).rounded() / scale, "rounded to a device pixel")

        let next = animate(to: 8_000, duration: 0.25, token: glide.start())
        wait(for: [next], timeout: 30)
        XCTAssertEqual(clip.bounds.origin.y, 8_000, "the next glide arrives")
    }

    // MARK: - Block markers: spaces and tabs only

    /// Parses on a worker thread: a parser that never returns fails the test
    /// after `seconds` instead of stalling the suite (its thread keeps
    /// spinning, so a failure here is worth stopping the run for). A hang
    /// detector, not a speed bound: the parses take milliseconds, and the
    /// generous default keeps a loaded machine from looking like a hang.
    private func parseReturning(_ markdown: String, within seconds: Double = 30,
                                file: StaticString = #filePath, line: UInt = #line) -> [MarkdownBlock]? {
        final class Box: @unchecked Sendable { var blocks: [MarkdownBlock]? }
        let box = Box()
        let done = DispatchSemaphore(value: 0)
        let theme = self.theme
        Thread.detachNewThread {
            box.blocks = MarkdownBlockParser(theme: theme).parse(markdown)
            done.signal()
        }
        guard done.wait(timeout: .now() + seconds) == .success else {
            XCTFail("the parser did not return within \(seconds) s", file: file, line: line)
            return nil
        }
        return box.blocks
    }

    private func plain(_ block: MarkdownBlock) -> String? {
        if case .text(let attributed) = block.content { return String(attributed.characters) }
        return nil
    }

    /// A quote marker after a no-break, em or ideographic space: the block
    /// loop entered the quote branch on a line trimmed of EVERY Unicode
    /// space, the quote's own loop (spaces and tabs only, 9bbf6ae) refused
    /// the same line without consuming it, and the branch re-entered it for
    /// ever — 100 % CPU, the document never shown. CommonMark indents with
    /// spaces and tabs only, and GitHub shows each such line as paragraph
    /// text (`gh api markdown`: `<p> &gt; quoted</p>`).
    func testAQuoteMarkerAfterAUnicodeSpaceIsTextAndTheParserReturns() throws {
        for space in ["\u{00A0}", "\u{2003}", "\u{3000}"] {
            let name = String(format: "U+%04X", space.unicodeScalars.first!.value)
            let blocks = try XCTUnwrap(parseReturning("Intro\n\n\(space)> quoted\n"), name)
            XCTAssertEqual(blocks.map(plain), ["Intro", "\(space)> quoted"], name)
            // Inside a quote run too: no marker, so the line is the quote
            // paragraph's lazy continuation, text and all (GitHub:
            // `<blockquote><p>a  &gt; b</p></blockquote>`), and the parser goes on.
            let inside = try XCTUnwrap(parseReturning("> a\n\(space)> b\n\nAfter."), name)
            if case .blockquote(let content, _) = inside.first?.content {
                XCTAssertEqual(content, "a\n\(space)> b", name)
            } else {
                XCTFail("\(name): \(String(describing: inside.first?.content))")
            }
            XCTAssertEqual(inside.last.flatMap(plain), "After.", name)
        }
        // Spaces still indent a quote marker.
        let indented = try XCTUnwrap(parseReturning("Intro\n\n   > quoted\n"))
        if case .blockquote(let content, _) = indented.last?.content {
            XCTAssertEqual(content, "quoted")
        } else {
            XCTFail("\(String(describing: indented.last?.content))")
        }
    }

    /// Every other block marker the same way, as GitHub reads them
    /// (`gh api markdown`, 2026-11-04): a no-break space before a fence,
    /// `$$`, a setext underline, a table separator, a list marker, a rule or
    /// a link definition — or after `#` — leaves the line paragraph text.
    func testBlockMarkersAfterAUnicodeSpaceAreText() throws {
        let nbsp = "\u{00A0}"
        func kinds(_ markdown: String) throws -> [String] {
            try XCTUnwrap(parseReturning(markdown)).map { block in
                switch block.content {
                case .text: return "text"
                case .codeBlock: return "code"
                case .mathBlock: return "math"
                case .heading: return "heading"
                case .table: return "table"
                case .blockquote, .alert: return "quote"
                default: return "other"
                }
            }
        }
        // A fence: `<p> ``` code</p>` then the bare ``` opens an empty one.
        XCTAssertEqual(try kinds("\(nbsp)```\ncode\n```\n"), ["text", "code"])
        // Not a closing fence: one before it, one with a no-break space after.
        let closers = try XCTUnwrap(parseReturning("```\ncode\n\(nbsp)```\nmid\n```\(nbsp)\nend\n```\n"))
        XCTAssertEqual(closers.count, 1)
        if case .codeBlock(let code, _) = closers.first?.content {
            XCTAssertEqual(code, "code\n\(nbsp)```\nmid\n```\(nbsp)\nend")
        } else {
            XCTFail("\(String(describing: closers.first?.content))")
        }
        XCTAssertFalse(try kinds("\(nbsp)$$\nx^2\n$$\n").contains("math"))
        XCTAssertEqual(try kinds("Title\n\(nbsp)===\n"), ["text"])
        XCTAssertEqual(try kinds("#\(nbsp)Title\n"), ["text"])
        XCTAssertEqual(try kinds("| a | b |\n\(nbsp)|---|---|\n| 1 | 2 |\n"), ["text"])
        // Text, not an item or a rule: the characters are drawn as written.
        let blocks = try XCTUnwrap(parseReturning("\(nbsp)- item\n\npara\n\n\(nbsp)---\n\n1.\(nbsp)one\n"))
        XCTAssertEqual(blocks.map(plain), ["\(nbsp)- item", "para", "\(nbsp)---", "1.\(nbsp)one"])
        XCTAssertFalse(MarkdownRenderer.isListItem("\(nbsp)- item"))
        XCTAssertFalse(MarkdownRenderer.isListItem("1.\(nbsp)one"))
        XCTAssertFalse(MarkdownRenderer.isThematicBreak("\(nbsp)---"))
        XCTAssertFalse(MarkdownRenderer.isThematicBreak("---\(nbsp)"))
        // A link definition is not one: it stays in the text.
        let definition = try XCTUnwrap(parseReturning("[x]\n\n\(nbsp)[x]: https://example.com\n"))
        XCTAssertEqual(definition.count, 2)
        XCTAssertEqual(definition.last.flatMap(plain), "\(nbsp)[x]: https://example.com")

        // Spaces and tabs still indent every one of them.
        XCTAssertEqual(try kinds("  ```\ncode\n  ```\n"), ["code"])
        XCTAssertEqual(try kinds("Title\n  ===\n"), ["heading"])
        XCTAssertEqual(try kinds("# Title\n"), ["heading"])
        XCTAssertEqual(try kinds("#\tTitle\n"), ["heading"])
        XCTAssertEqual(try kinds("| a | b |\n |---|---|\n| 1 | 2 |\n"), ["table"])
        XCTAssertTrue(MarkdownRenderer.isListItem(" - item"))
        XCTAssertTrue(MarkdownRenderer.isListItem("1.\tone"))
        XCTAssertTrue(MarkdownRenderer.isThematicBreak(" ---\t"))
    }

    // MARK: - Quote laziness

    /// The parse in short: `q<level>:<content>` for a quote, `alert:<kind>:<body>`,
    /// `t:<shown text>`, `c:<code>`, `h:<title>`, `img`, `table`.
    private func quoteShape(_ markdown: String, file: StaticString = #filePath,
                            line: UInt = #line) throws -> [String] {
        try XCTUnwrap(parseReturning(markdown, file: file, line: line), file: file, line: line).map { block in
            switch block.content {
            case .blockquote(let content, let level): return "q\(level):\(content)"
            case .alert(let kind, let content): return "alert:\(kind.rawValue):\(content)"
            // The footnote list as copied: no back links (v1.17, `FootnoteLinksTests`).
            case .text(let attributed): return "t:" + String(FootnoteLinks.removingBackLinks(attributed).characters)
            case .codeBlock(let code, _): return "c:\(code)"
            case .heading(_, let title, _): return "h:" + MarkdownRenderer.shownHeadingTitle(title)
            case .image: return "img"
            case .table: return "table"
            default: return "other"
            }
        }
    }

    /// CommonMark laziness: a line without the quote marker that would be a
    /// paragraph's continuation continues the paragraph the quote ends in —
    /// in a nested quote, a list item or an alert too, and on a line with
    /// fewer markers than the quote. Our parser ended the quote and made the
    /// line a paragraph of its own. Every expected shape is GitHub's
    /// (`gh api markdown`).
    func testALazyLineContinuesTheParagraphAQuoteEndsIn() throws {
        // Continues: a plain line, a hard-wrapped quote, `===`, an indented
        // line, an item that may not start a list here (none may: a lazy
        // line is checked against the document, not the paragraph).
        XCTAssertEqual(try quoteShape("> a\nb\n"), ["q1:a\nb"])
        XCTAssertEqual(try quoteShape("> line one\nline two\nline three\n\nAfter\n"),
                       ["q1:line one\nline two\nline three", "t:After"])
        XCTAssertEqual(try quoteShape("> a\n===\n"), ["q1:a\n==="])
        XCTAssertEqual(try quoteShape("> a\n    b\n"), ["q1:a\n    b"])
        XCTAssertEqual(try quoteShape("> a\n<span>x</span>\n").first, "q1:a\n<span>x</span>")
        XCTAssertEqual(try quoteShape("> a\nb\n> c\n"), ["q1:a\nb\nc"])
        // In a list item, a nested quote, an alert; and with fewer markers.
        XCTAssertEqual(try quoteShape("> - a\nb\n"), ["q1:- a\nb"])
        XCTAssertEqual(try quoteShape("> > a\nb\n"), ["q2:a\nb"])
        XCTAssertEqual(try quoteShape("> > a\n> b\n"), ["q2:a\nb"])
        XCTAssertEqual(try quoteShape("> > > a\n> b\n"), ["q3:a\nb"])
        XCTAssertEqual(try quoteShape("> [!NOTE]\n> text\nlazy\n"), ["alert:note:text\nlazy"])
        XCTAssertEqual(try quoteShape("> [!NOTE]\nlazy\n"), ["alert:note:lazy"])

        // Ends the quote: a blank line, an empty quote line, a block start.
        XCTAssertEqual(try quoteShape("> a\n\nb\n"), ["q1:a", "t:b"])
        XCTAssertEqual(try quoteShape("> a\n>\nb\n"), ["q1:a", "t:b"])
        XCTAssertEqual(try quoteShape("> a\n```\ncode\n```\n"), ["q1:a", "c:code"])
        XCTAssertEqual(try quoteShape("> a\n~~~\ncode\n~~~\n"), ["q1:a", "c:code"])
        XCTAssertEqual(try quoteShape("> a\n# H\n"), ["q1:a", "h:H"])
        XCTAssertEqual(try quoteShape("> a\n---\n").count, 2)
        XCTAssertEqual(try quoteShape("> a\n***\n").count, 2)
        XCTAssertEqual(try quoteShape("> a\n- b\n"), ["q1:a", "t:• b"])
        XCTAssertEqual(try quoteShape("> a\n2. b\n").first, "q1:a")
        XCTAssertEqual(try quoteShape("> a\n2. b\n").count, 2)
        XCTAssertEqual(try quoteShape("> a\n<div>x</div>\n").first, "q1:a")
        XCTAssertEqual(try quoteShape("> a\n<!-- c -->\n").first, "q1:a")
        XCTAssertEqual(try quoteShape("> > a\n> - b\n"), ["q2:a", "q1:- b"])
        // Our own block starts end it too: a picture line, `$$` (GitHub reads
        // both as the paragraph's text; here they stay the picture and the
        // formula they are everywhere else).
        XCTAssertEqual(try quoteShape("> a\n![img](x.png)\n"), ["q1:a", "img"])
        XCTAssertEqual(try quoteShape("> a\n$$\nx\n$$\n").first, "q1:a")

        // Nothing to continue: the quote does not end in a paragraph.
        XCTAssertEqual(try quoteShape("> ```\n> code\nb\n"), ["q1:```\ncode", "t:b"])
        XCTAssertEqual(try quoteShape("> # H\nb\n"), ["q1:# H", "t:b"])
        XCTAssertEqual(try quoteShape("> a\n> ===\nb\n"), ["q1:a\n===", "t:b"])
        XCTAssertEqual(try quoteShape("> | x | y |\n> |---|---|\n> | 1 | 2 |\nlazy\n"),
                       ["q1:| x | y |\n|---|---|\n| 1 | 2 |", "t:lazy"])
    }

    /// A lazy line is paragraph text, never structure: a lazy `|---|` or
    /// `===` read as a table separator or a Setext underline closed the
    /// quote's paragraph, and the NEXT lazy line fell out of the quote.
    /// GitHub keeps every one of them in the paragraph (gfm/g5_*.html).
    func testALazyLineIsNeverReadAsStructure() throws {
        XCTAssertEqual(try quoteShape("> a\n| x | y |\n|---|---|\n| 1 | 2 |\n"),
                       ["q1:a\n| x | y |\n|---|---|\n| 1 | 2 |"])
        XCTAssertEqual(try quoteShape("> a\nb\n===\nc\n"), ["q1:a\nb\n===\nc"])
        XCTAssertEqual(try quoteShape("> > a\n> ===\n> c\n"), ["q2:a\n===\nc"])
        XCTAssertEqual(try quoteShape("> > a\n> | x |\n> |---|\n> c\n"), ["q2:a\n| x |\n|---|\nc"])
        // Marked lines still are structure: a marked table, then an
        // unmarked row, ends the quote (GitHub too).
        XCTAssertEqual(try quoteShape("> | x | y |\n> |---|---|\n> | 1 | 2 |\nlazy\n"),
                       ["q1:| x | y |\n|---|---|\n| 1 | 2 |", "t:lazy"])
        XCTAssertEqual(try quoteShape("> a\n> ===\nb\n"), ["q1:a\n===", "t:b"])
    }

    // MARK: - Link and footnote definitions

    /// A definition inside a fenced code block is the block's text: the
    /// pre-pass took it out wherever it stood, so the code block came out
    /// EMPTY and the definition linked `[x]` in the rest of the document.
    /// GitHub (gfm/def_fence*.html, def_fn_fence.html) keeps it as code —
    /// `~~~`, a longer opening fence and an unclosed one alike. A `$$` block
    /// is read the way the block loop reads it.
    func testADefinitionInsideAFencedBlockIsCode() throws {
        XCTAssertEqual(try quoteShape("```\n[x]: https://example.com\n```\n\n[x]\n"),
                       ["c:[x]: https://example.com", "t:[x]"])
        XCTAssertEqual(try quoteShape("~~~~\n[x]: https://example.com\n~~~\nstill code\n~~~~\n\n[x]\n"),
                       ["c:[x]: https://example.com\n~~~\nstill code", "t:[x]"])
        XCTAssertEqual(try quoteShape("```\n[x]: https://example.com\n\n[x]"),   // unclosed: to the end
                       ["c:[x]: https://example.com\n\n[x]"])
        XCTAssertEqual(try quoteShape("Text[^1]\n\n```\n[^1]: in code\n```\n"),
                       ["t:Text[^1]", "c:[^1]: in code"])
        // A fence line ends a `$$` look-ahead (v1.15): GitHub shows
        // `<p>$$</p><pre><code>$$\n\n[x]: http://e.com\n\n[x]\n</code></pre>`
        // — the `$$` is text, the fence is code to the end, the definition
        // inside it is code.
        XCTAssertEqual(try quoteShape("$$\n```\n$$\n\n[x]: http://e.com\n\n[x]\n"),
                       ["t:$$", "c:$$\n\n[x]: http://e.com\n\n[x]\n"])
        // Outside the fence it still is one.
        XCTAssertEqual(try quoteShape("```\ncode\n```\n\n[x]: http://e.com\n\n[x]\n"), ["c:code", "t:x"])
    }

    /// A link definition cannot interrupt a paragraph (CommonMark): on a
    /// line that would continue one — plain text, a list item's, a quote's
    /// lazy line, a table's — it is that text, and `[x]` stays literal.
    /// The pre-pass took it out anywhere. A footnote definition MAY
    /// interrupt a paragraph (GitHub). Every shape: gfm/def_*.html, fn_*.html.
    /// A link definition that starts a paragraph of a quote is a definition
    /// (GitHub, gfm/h4_*.html): `> [x]: url` defines `x` and leaves the
    /// quote empty — it was the quote's text. After the quote's text it is
    /// that text (G7), in the quote's fence code, in its table a row, after
    /// an alert's marker the alert's text.
    /// A run of blank lines in a quote or an alert is ONE paragraph break,
    /// at every nesting level (GitHub, gfm/h5_*.html; at the top level our
    /// spacing comes from structure, not from blank lines): two blank `>`
    /// lines drew two gaps. Blank lines at a quote's start or end add
    /// nothing; inside the quote's fence they are code. The body every
    /// consumer reads (view, measurer, search, copy, print) has one.
    func testARunOfBlankQuoteLinesIsOneParagraphBreak() throws {
        XCTAssertEqual(try quoteShape("> a\n>\n>\n> b\n"), ["q1:a\n\nb"])
        XCTAssertEqual(try quoteShape("> a\n>\n>\n>\n> b\n>\n>\n> c\n"), ["q1:a\n\nb\n\nc"])
        XCTAssertEqual(try quoteShape("> > a\n> >\n> >\n> > b\n"), ["q2:a\n\nb"])
        XCTAssertEqual(try quoteShape("> [!NOTE]\n> a\n>\n>\n> b\n"), ["alert:note:a\n\nb"])
        XCTAssertEqual(try quoteShape("> [!NOTE]\n>\n>\n> a\n>\n>\n"), ["alert:note:a"])
        XCTAssertEqual(try quoteShape(">\n>\n> a\n>\n>\n\nafter\n"), ["q1:a", "t:after"])
        XCTAssertEqual(try quoteShape("> a\n>\n>\n> > b\n> >\n> >\n> c\n"), ["q1:a", "q2:b", "q1:c"])
        // A definition taken out (H4) leaves no gap of its own.
        XCTAssertEqual(try quoteShape("> text\n>\n> [x]: http://e.com\n>\n> more\n\n[x]\n"),
                       ["q1:text\n\nmore", "t:x"])
        // Code keeps its blank lines.
        XCTAssertEqual(try quoteShape("> ```\n> a\n>\n>\n> b\n> ```\n"), ["q1:```\na\n\n\nb\n```"])

        let theme = MarkdownTheme.cached(for: .light)
        let blocks = try XCTUnwrap(parseReturning("> a\n>\n>\n> b\n\n> [!TIP]\n> c\n>\n>\n> d\n"))
        let measured = BlockHeightMeasurer.measure(blocks: blocks, theme: theme, fontScale: 1,
                                                   contentWidth: 600, math: nil)
        XCTAssertEqual(blocks.map { measured.converted[$0.id]?.string }, ["a\n \nb", "c\n \nd"])
        let all = try XCTUnwrap(DocumentSelection.selectAll(rowCount: blocks.count,
                                                            lengths: { measured.converted[blocks[$0].id]?.length ?? 0 }))
        let parts = SelectionRows.parts(of: all, blocks: blocks, text: { measured.converted[$0.id] },
                                        table: { _ in nil })
        XCTAssertEqual(DocumentCopyBuilder.build(parts: parts).plain, "a\n\nb\n\nc\n\nd")
    }

    func testALinkDefinitionMayStartAQuoteParagraph() throws {
        XCTAssertEqual(try quoteShape("> [x]: http://e.com\n\n[x]\n"), ["t:x"])
        XCTAssertEqual(try quoteShape("> [x]: http://e.com\n> text\n\n[x]\n"), ["q1:text", "t:x"])
        XCTAssertEqual(try quoteShape("> [x]: http://e.com\n> [y]: http://f.com\n\n[x] [y]\n"), ["t:x y"])
        XCTAssertEqual(try quoteShape("> > [x]: http://e.com\n\n[x]\n"), ["t:x"])
        XCTAssertEqual(try quoteShape("Para\n> [x]: http://e.com\n\n[x]\n"), ["t:Para", "t:x"])
        XCTAssertEqual(try quoteShape("> # H\n> [x]: http://e.com\n\n[x]\n"), ["q1:# H", "t:x"])
        XCTAssertEqual(try quoteShape("> text\n>\n> [x]: http://e.com\n\n[x]\n"), ["q1:text", "t:x"])
        // Text where GitHub has text.
        XCTAssertEqual(try quoteShape("> text\n> [x]: http://e.com\n\n[x]\n"),
                       ["q1:text\n[x]: http://e.com", "t:[x]"])
        XCTAssertEqual(try quoteShape("> ```\n> [x]: http://e.com\n> ```\n\n[x]\n").last, "t:[x]")
        XCTAssertEqual(try quoteShape("> | a |\n> |---|\n> | 1 |\n> [x]: http://e.com\n\n[x]\n").last, "t:[x]")
        XCTAssertEqual(try quoteShape("> [!NOTE]\n> [x]: http://e.com\n\n[x]\n").last, "t:[x]")
        XCTAssertEqual(try quoteShape("> > a\n> [x]: http://e.com\n\n[x]\n").last, "t:[x]")
        // What follows keeps its source line.
        let blocks = try XCTUnwrap(parseReturning("> [x]: http://e.com\n> text\n\n[x]\n"))
        XCTAssertEqual(blocks.map(\.sourceLine), [1, 3])
    }

    /// A deeper `>` opens a nested quote, whose first line starts a new
    /// paragraph: a link definition there is a definition, also right under
    /// the quote's text (GitHub, gfm/h7_*.html). The pre-pass read every
    /// level as one quote, so `> a` then `>> [x]: url` was the nested
    /// quote's text and `[x]` stayed literal. Fewer markers still continue
    /// the paragraph lazily, and so does a nested quote a lazy line kept
    /// open; inside the quote's fence a deeper `>` is code.
    func testADefinitionOpeningADeeperQuoteIsADefinition() throws {
        XCTAssertEqual(try quoteShape("> a\n>> [x]: http://e.com\n\n[x]\n"), ["q1:a", "t:x"])
        XCTAssertEqual(try quoteShape("> a\n> > [x]: http://e.com\n\n[x]\n"), ["q1:a", "t:x"])
        XCTAssertEqual(try quoteShape("> a\n> > b\n> > > [x]: http://e.com\n\n[x]\n"), ["q1:a", "q2:b", "t:x"])
        XCTAssertEqual(try quoteShape("> | a |\n> |---|\n> | 1 |\n>> [x]: http://e.com\n\n[x]\n").last, "t:x")
        XCTAssertEqual(try quoteShape("> > ```\n> > c\n> > ```\n> [x]: http://e.com\n\n[x]\n").last, "t:x")
        // Text where GitHub has text.
        XCTAssertEqual(try quoteShape(">> a\n> [x]: http://e.com\n\n[x]\n"), ["q2:a\n[x]: http://e.com", "t:[x]"])
        XCTAssertEqual(try quoteShape("> > a\n> b\n> > [x]: http://e.com\n\n[x]\n").last, "t:[x]")
        XCTAssertEqual(try quoteShape("> ```\n>> [x]: http://e.com\n> ```\n\n[x]\n").last, "t:[x]")
    }

    /// A link definition taken out of a quote opens a paragraph of that
    /// quote — of definitions only, which draws nothing — and a lazy line
    /// right after it goes on in that quote (GitHub, gfm/h8_*.html). The
    /// pre-pass dropped the line, so the lazy line landed outside the quote
    /// or in the outer one. More definitions may follow (marked, lazy or at
    /// fewer markers); after them `===` is text. Nothing follows: nothing is
    /// drawn, as before.
    func testALazyLineAfterAQuoteDefinitionStaysInTheQuote() throws {
        XCTAssertEqual(try quoteShape("> [y]: http://e.com\nlazy\n\n[y]\n"), ["q1:lazy", "t:y"])
        XCTAssertEqual(try quoteShape("> a\n>\n> [y]: http://e.com\nlazy\n\n[y]\n"), ["q1:a\n\nlazy", "t:y"])
        XCTAssertEqual(try quoteShape("> a\n>> [z]: http://e.com\ncode\n\n[z]\n"), ["q1:a", "q2:code", "t:z"])
        XCTAssertEqual(try quoteShape("> a\n>> [z]: http://e.com\n> b\n\n[z]\n"), ["q1:a", "q2:b", "t:z"])
        XCTAssertEqual(try quoteShape("> [x]: http://e.com\n> text\nlazy\n\n[x]\n"), ["q1:text\nlazy", "t:x"])
        XCTAssertEqual(try quoteShape("> [x]: http://e.com\n[y]: http://f.com\nlazy\n\n[x] [y]\n"),
                       ["q1:lazy", "t:x y"])
        XCTAssertEqual(try quoteShape("> [x]: http://e.com\n> [y]: http://f.com\nlazy\n\n[x] [y]\n"),
                       ["q1:lazy", "t:x y"])
        XCTAssertEqual(try quoteShape("> > [x]: http://e.com\n> [y]: http://f.com\n\n[x] [y]\n"), ["t:x y"])
        XCTAssertEqual(try quoteShape("> [x]: http://e.com\n> ===\nlazy\n\n[x]\n"), ["q1:===\nlazy", "t:x"])
        XCTAssertEqual(try quoteShape("> [x]: http://e.com\n> [!NOTE]\n> body\n\n[x]\n"), ["alert:note:body", "t:x"])
        // Nothing follows, or a block does: no quote drawn.
        XCTAssertEqual(try quoteShape("> [y]: http://e.com\n\n[y]\n"), ["t:y"])
        XCTAssertEqual(try quoteShape("> [y]: http://e.com\n# H\n\n[y]\n"), ["h:H", "t:y"])

        // The quote starts at its first drawn line; every later block keeps
        // its source line; no definition is drawn.
        let markdown = "> a\n>> [z]: http://e.com\ncode\n\n> [y]: http://f.com\nlazy\n\n[z] [y]\n"
        let blocks = try XCTUnwrap(parseReturning(markdown))
        XCTAssertEqual(blocks.map(\.sourceLine), [0, 2, 5, 7])
        let theme = MarkdownTheme.cached(for: .light)
        let measured = BlockHeightMeasurer.measure(blocks: blocks, theme: theme, fontScale: 1,
                                                   contentWidth: 600, math: nil)
        let shown = blocks.compactMap { measured.converted[$0.id]?.string }
        XCTAssertEqual(shown, ["a", "code", "lazy", "z y"])
        XCTAssertEqual(blocks.map(\.joinsPrevious), [false, true, false, false])
    }

    /// A FOOTNOTE definition on a quote line is a footnote (GitHub,
    /// gfm/h9_*.html): in a quote, a nested or deeper one, after an alert's
    /// body, after the quote's text (it may interrupt a paragraph, as at the
    /// top level). The pre-pass tried only the LINK pattern on what follows
    /// the markers, so `> [^m]: two` became a reference `^m` to `two` and
    /// `[^m]` a link. Like a link definition (H8) it leaves a marker that
    /// draws nothing and keeps a lazy line in the quote; at fewer markers it
    /// is never lazy (it starts a block); in the quote's fence it is code.
    func testAFootnoteDefinitionInAQuoteIsAFootnote() throws {
        let note = "t:────────────────────────────────\n1. two in quote"
        XCTAssertEqual(try quoteShape("x [^m]\n\n> [^m]: two in quote\n"), ["t:x ¹", note])
        XCTAssertEqual(try quoteShape("x [^m]\n\n> > [^m]: two in quote\n"), ["t:x ¹", note])
        XCTAssertEqual(try quoteShape("x [^m]\n\n> a\n>> [^m]: two in quote\n"), ["t:x ¹", "q1:a", note])
        XCTAssertEqual(try quoteShape("x [^m]\n\n> [!NOTE]\n> body\n>\n> [^m]: two in quote\n"),
                       ["t:x ¹", "alert:note:body", note])
        XCTAssertEqual(try quoteShape("x [^m]\n\n> text\n> [^m]: two in quote\n"), ["t:x ¹", "q1:text", note])
        XCTAssertEqual(try quoteShape("x [^m]\n\n> [^m]: two in quote\nlazy\n"), ["t:x ¹", "q1:lazy", note])
        XCTAssertEqual(try quoteShape("x [^m]\n\n> [^m]: two in quote\n>\n> after\n"), ["t:x ¹", "q1:after", note])
        XCTAssertEqual(try quoteShape("x [^m]\n\n> > a\n> [^m]: two in quote\nlazy\n"),
                       ["t:x ¹", "q2:a", "q1:lazy", note])
        // In the quote's fence it is code.
        XCTAssertEqual(try quoteShape("x [^m]\n\n> ```\n> [^m]: two in quote\n> ```\n"),
                       ["t:x [^m]", "q1:```\n[^m]: two in quote\n```"])
        // `[^]` is no footnote label: a link, as on GitHub (h9_caret_empty).
        XCTAssertEqual(try quoteShape("[^]: http://e.com\n\n[^]\n"), ["t:^"])
        // The quote's first drawn line is its source line; the marker is the footnote's.
        let blocks = try XCTUnwrap(parseReturning("x [^m]\n\n> [^m]: two in quote\nlazy\n"))
        XCTAssertEqual(blocks.map(\.sourceLine).prefix(2), [0, 3])
    }

    /// An alert needs a body (GitHub, gfm/h10_*.html): `> [!NOTE]` alone,
    /// or followed only by blank `>` lines or definitions the pre-pass took
    /// out, is a plain quote "[!NOTE]" — it was an alert with an empty box.
    /// Any block after the marker is a body: text, a lazy line, a list, a
    /// heading, a nested quote (even an empty one).
    func testAnAlertNeedsABody() throws {
        XCTAssertEqual(try quoteShape("> [!NOTE]\n"), ["q1:[!NOTE]"])
        XCTAssertEqual(try quoteShape("> [!NOTE]\n>\n"), ["q1:[!NOTE]"])
        XCTAssertEqual(try quoteShape("> [!TIP]\n\ntext\n"), ["q1:[!TIP]", "t:text"])
        XCTAssertEqual(try quoteShape("> [!NOTE]\n>\n> [x]: http://e.com\n\n[x]\n"), ["q1:[!NOTE]", "t:x"])
        XCTAssertEqual(try quoteShape("x [^m]\n\n> [!NOTE]\n> [^m]: note\n").prefix(2), ["t:x ¹", "q1:[!NOTE]"])
        // A body: an alert.
        XCTAssertEqual(try quoteShape("> [!NOTE]\n> text\n"), ["alert:note:text"])
        XCTAssertEqual(try quoteShape("> [!NOTE]\n>\n> text\n"), ["alert:note:text"])
        XCTAssertEqual(try quoteShape("> [!NOTE]\nlazy\n"), ["alert:note:lazy"])
        XCTAssertEqual(try quoteShape("> [!NOTE]\n> - item\n"), ["alert:note:- item"])
        XCTAssertEqual(try quoteShape("> [!NOTE]\n> # H\n"), ["alert:note:# H"])
        XCTAssertEqual(try quoteShape("> [!NOTE]\n> [x]: http://e.com\n\n[x]\n"),
                       ["alert:note:[x]: http://e.com", "t:[x]"])
        XCTAssertEqual(try quoteShape("> [!NOTE]\n> > nested\n"), ["alert:note:", "q2:nested"])
        XCTAssertEqual(try quoteShape("> [!NOTE]\n> >\n"), ["alert:note:"])
        XCTAssertEqual(try quoteShape("> [!NOTE]\n>> [x]: http://e.com\n\n[x]\n"), ["alert:note:", "t:x"])
    }

    /// A footnote label is cmark-gfm's: one or more characters but `]`,
    /// spaces, tabs and line breaks (a no-break space, `^`, `[`, `\` and
    /// punctuation are fine); the text may follow the colon directly, or be
    /// empty (GitHub, gfm/h11_*.html). The pattern took any label, so
    /// `[^ m]: url` was a footnote where GitHub reads a LINK definition, and
    /// it needed a space after the colon, so `[^m]:note` was neither. At
    /// every level, footnote before link (constraint 6).
    func testAFootnoteLabelIsGitHubs() throws {
        let note = "t:────────────────────────────────\n1. note"
        // Whitespace in the label: a link definition.
        XCTAssertEqual(try quoteShape("x [^ m]\n\n[^ m]: http://e.com\n"), ["t:x ^ m"])
        XCTAssertEqual(try quoteShape("x [^a b]\n\n[^a b]: http://e.com\n"), ["t:x ^a b"])
        XCTAssertEqual(try quoteShape("x [^a\tb]\n\n[^a\tb]: http://e.com\n"), ["t:x ^a\tb"])
        XCTAssertEqual(try quoteShape("x [^ m]\n\n> [^ m]: http://e.com\n"), ["t:x ^ m"])
        XCTAssertEqual(try quoteShape("x [^]\n\n[^]: http://e.com\n"), ["t:x ^"])
        // Footnotes.
        XCTAssertEqual(try quoteShape("x [^m]\n\n[^m]:note\n"), ["t:x ¹", note])
        XCTAssertEqual(try quoteShape("x [^m]\n\n> [^m]:note\n"), ["t:x ¹", note])
        XCTAssertEqual(try quoteShape("x [^m]\n\n[^m]:\n").first, "t:x ¹")
        XCTAssertEqual(try quoteShape("x [^a\u{00A0}b]\n\n[^a\u{00A0}b]: note\n"), ["t:x ¹", note])
        XCTAssertEqual(try quoteShape("x [^a.b-c_d]\n\n[^a.b-c_d]: note\n"), ["t:x ¹", note])
        XCTAssertEqual(try quoteShape("x [^a^b]\n\n[^a^b]: note\n"), ["t:x ¹", note])
        XCTAssertEqual(try quoteShape("x [^a\\b]\n\n[^a\\b]: note\n"), ["t:x ¹", note])
        XCTAssertEqual(try quoteShape("x [^ä€]\n\n[^ä€]: note\n"), ["t:x ¹", note])
    }

    func testALinkDefinitionCannotInterruptAParagraph() throws {
        XCTAssertEqual(try quoteShape("> a\n[x]: http://e.com\n\n[x]\n"), ["q1:a\n[x]: http://e.com", "t:[x]"])
        XCTAssertEqual(try quoteShape("Para\n[x]: http://e.com\n\n[x]\n"), ["t:Para [x]: http://e.com", "t:[x]"])
        XCTAssertEqual(try quoteShape("- a\n[x]: http://e.com\n\n[x]\n"), ["t:• a [x]: http://e.com", "t:[x]"])
        XCTAssertEqual(try quoteShape("| a |\n|---|\n| 1 |\n[x]: http://e.com\n\n[x]\n").last, "t:[x]")
        // Where no paragraph goes on, it is a definition.
        XCTAssertEqual(try quoteShape("Para\n\n[x]: http://e.com\n\n[x]\n"), ["t:Para", "t:x"])
        XCTAssertEqual(try quoteShape("# H\n[x]: http://e.com\n\n[x]\n"), ["h:H", "t:x"])
        XCTAssertEqual(try quoteShape("---\n[x]: http://e.com\n\n[x]\n").last, "t:x")
        XCTAssertEqual(try quoteShape("Title\n===\n[x]: http://e.com\n\n[x]\n"), ["h:Title", "t:x"])
        XCTAssertEqual(try quoteShape("```\ncode\n```\n[x]: http://e.com\n\n[x]\n"), ["c:code", "t:x"])
        XCTAssertEqual(try quoteShape("[x]: http://e.com\n[y]: http://f.com\n\n[x] [y]\n"), ["t:x y"])
        XCTAssertEqual(try quoteShape("> a\n>\n[x]: http://e.com\n\n[x]\n"), ["q1:a", "t:x"])
        XCTAssertEqual(try quoteShape("> ```\n> code\n[x]: http://e.com\n\n[x]\n"), ["q1:```\ncode", "t:x"])
        // Footnote definitions interrupt a paragraph, as before.
        XCTAssertEqual(try quoteShape("Text[^1]\n\nPara\n[^1]: note\n").prefix(2), ["t:Text¹", "t:Para"])
        XCTAssertEqual(try quoteShape("Text[^1]\n\n> a\n[^1]: note\n").prefix(2), ["t:Text¹", "q1:a"])
    }

    // MARK: - Indented fences

    /// A fence indented N spaces drops up to N spaces from each of its lines
    /// (CommonMark; GitHub, gfm/b1_*.html). It kept them: every code block
    /// of a numbered-steps list was drawn, searched and copied shifted right.
    func testAnIndentedFenceDropsItsIndentationFromItsLines() throws {
        XCTAssertEqual(try quoteShape("1. Step\n\n    ```bash\n    cmd\n      nested\n    ```\n"),
                       ["t:1. Step", "c:cmd\n  nested"])
        XCTAssertEqual(try quoteShape("  ```\n code\n   code2\nflush\n  ```\n"), ["c:code\n code2\nflush"])
        XCTAssertEqual(try quoteShape("1. Step\n   ```\n   cmd\n   ```\n"), ["t:1. Step", "c:cmd"])
        XCTAssertEqual(try quoteShape("```\n  keep\n```\n"), ["c:  keep"])
        // Four spaces at the top level: no fence but indented code, fence
        // lines included (board 3, 1.17; GitHub: `<pre><code>` with them).
        XCTAssertEqual(try quoteShape("    ~~~\n    a\n\n    b\n    ~~~\n"), ["c:~~~\na\n\nb\n~~~"])
        // Search counts, and copy reads, what is drawn.
        let blocks = try XCTUnwrap(parseReturning("1. Step\n\n    ```\n    let needle = 1\n    ```\n"))
        XCTAssertEqual(DocumentSearch.computeMatches(in: blocks, term: "    let").matchBlockIds, [])
        XCTAssertEqual(DocumentSearch.computeMatches(in: blocks, term: "let needle").matchBlockIds, [blocks[1].id])
    }

    /// A tab that reaches past the fence's indentation keeps the columns it
    /// has left, as spaces (CommonMark; GitHub, gfm/h3_*.html): the tab was
    /// kept whole, a code line drawn two columns too deep. A later tab stays.
    func testAnIndentedFenceKeepsWhatATabHasLeft() throws {
        XCTAssertEqual(try quoteShape("- a\n\n  ```\n\tTab\n  ```\n"), ["t:• a", "c:  Tab"])
        XCTAssertEqual(try quoteShape("  ```\n\tTab\n  ```\n"), ["c:  Tab"])
        XCTAssertEqual(try quoteShape(" ```\n\tTab\n ```\n"), ["c:   Tab"])
        XCTAssertEqual(try quoteShape("  ```\n\t\tTab\n  ```\n"), ["c:  \tTab"])
        XCTAssertEqual(try quoteShape("  ```\n \tTab\n  ```\n"), ["c:  Tab"])
        // A tab inside the indentation goes, one after it stays whole.
        XCTAssertEqual(MarkdownBlockParser.removingIndentation("\tx", upTo: 4), "x")
        XCTAssertEqual(MarkdownBlockParser.removingIndentation("  \tx", upTo: 2), "\tx")
        XCTAssertEqual(MarkdownBlockParser.removingIndentation("x", upTo: 2), "x")
    }

    /// Source Edit finds a selection made in such a block in the source,
    /// whose lines still carry the indentation: a multi-line selection is
    /// matched with the spaces and tabs at the start of each source line
    /// skipped (a literal match finds it no longer).
    func testASelectionInAnIndentedFenceIsFoundInTheSource() {
        let source = "1. Step\n\n    ```\n    cmd\n      nested\n    ```\n" as NSString
        let range = SourceEditSupport.sourceRange(ofSelection: "cmd\n  nested", before: "", after: "",
                                                  in: source, lines: 3..<5)
        XCTAssertEqual(range.map { source.substring(with: $0) }, "cmd\n      nested")
        // A literal match wins where there is one.
        let flat = "```\ncmd\n  nested\n```\n" as NSString
        let literal = SourceEditSupport.sourceRange(ofSelection: "cmd\n  nested", before: "", after: "",
                                                    in: flat, lines: 1..<3)
        XCTAssertEqual(literal.map { flat.substring(with: $0) }, "cmd\n  nested")
    }

    // MARK: - Setext headings over a paragraph

    /// A Setext underline makes the WHOLE paragraph above it the heading
    /// (CommonMark; GitHub, gfm/g4_*.html), its lines joined like soft
    /// breaks, on the paragraph's first line. Only the last line was the
    /// heading; the lines above stayed a paragraph. A paragraph that is a
    /// list item's is no heading (its `===` goes on as text, its `---` is a
    /// rule), and a quote's lazy lines are the quote's (F6).
    func testASetextUnderlineMakesTheWholeParagraphTheHeading() throws {
        XCTAssertEqual(try quoteShape("Para one\nline two\n===\n"), ["h:Para one line two"])
        XCTAssertEqual(try quoteShape("one\ntwo\nthree\n---\n"), ["h:one two three"])
        let markdown = "Intro\n\nPara one\nline two\n---\n\nAfter\n"
        let blocks = try XCTUnwrap(parseReturning(markdown))
        XCTAssertEqual(try quoteShape(markdown), ["t:Intro", "h:Para one line two", "t:After"])
        XCTAssertEqual(blocks.map(\.sourceLine), [0, 2, 6])
        if case .heading(let level, _, let line) = blocks[1].content {
            XCTAssertEqual(level, 2)
            XCTAssertEqual(line, 2)
        }
        // After blocks that close a paragraph.
        XCTAssertEqual(try quoteShape("# H\nline a\nline b\n===\n"), ["h:H", "h:line a line b"])
        XCTAssertEqual(try quoteShape("```\nx\n```\nline a\nline b\n===\n"), ["c:x", "h:line a line b"])
        XCTAssertEqual(try quoteShape("***\nline a\nline b\n===\n").last, "h:line a line b")
        // A list item's paragraph is no heading.
        XCTAssertEqual(try quoteShape("- a\nb\n===\n"), ["t:• a b ==="])
        XCTAssertEqual(try quoteShape("- a\nb\n---\n").first, "t:• a b")
        XCTAssertEqual(try quoteShape("- a\nb\n---\n").count, 2)
        XCTAssertEqual(try quoteShape("Para\n- item\nb\n===\n"), ["t:Para", "t:• item b ==="])
        XCTAssertEqual(try quoteShape("1984. A year\nline\n===\n"), ["t:1984. A year line ==="])
        XCTAssertEqual(try quoteShape("> a\nb\n===\n"), ["q1:a\nb\n==="])

        // The tint spans the paragraph and its underline; Section copy
        // starts at its first line; the anchor is the whole title's.
        let ns = markdown as NSString
        let spans = SourceTint.spans(for: blocks, lineStarts: SourceEditSupport.lineStarts(in: ns), in: ns)
        XCTAssertEqual(spans.filter { $0.kind == .heading }.map { ns.substring(with: $0.range) },
                       ["Para one\nline two\n---"])
        let entries = ToCEntry.entries(of: blocks)
        XCTAssertEqual(SectionExtractor.extractSection(from: markdown, entry: entries[0], blocks: blocks),
                       "Para one\nline two\n---\n\nAfter")
        // GitHub's id drops the line break (gfm/h1_words.html).
        let anchors = HeadingAnchors.headings(of: blocks, renderer: MarkdownRenderer(theme: .cached(for: .light)))
        XCTAssertEqual(HeadingAnchors.ids(for: anchors.map(\.text)), ["para-oneline-two"])
    }

    // MARK: - Long quotes

    /// A width change lays a quote or alert body out again WITHOUT rendering
    /// it: the measurer takes the string the previous measurement of the same
    /// parse built (`reusing`, the caller's `measured.converted`), as a
    /// paragraph's string is stored in its block. It rendered the body again
    /// on every width change and reading-mode toggle — a 5,000-line quote
    /// cost ~530 ms per re-measure (-O) against ~160 ms for the same text as
    /// a paragraph. The heights and the rhythm are a fresh measurement's.
    func testAWidthChangeLaysAQuoteOutAgainWithoutRenderingIt() throws {
        let long = "words that wrap at a narrow column but not at a wide one, and a few more of them"
        let markdown = "Para\n\n> \(long)\nand a lazy line\n\n> > nested \(long)\n\n"
            + "> [!NOTE]\n> \(long)\n\n> [!TIP]\n> >\n\nEnd\n"
        let blocks = try XCTUnwrap(parseReturning(markdown))
        let theme = MarkdownTheme.cached(for: .light)
        let first = BlockHeightMeasurer.measure(blocks: blocks, theme: theme, fontScale: 1,
                                                contentWidth: 700, math: nil)
        let again = BlockHeightMeasurer.measure(blocks: blocks, theme: theme, fontScale: 1,
                                                contentWidth: 260, reusing: first.converted, math: nil)
        let fresh = BlockHeightMeasurer.measure(blocks: blocks, theme: theme, fontScale: 1,
                                                contentWidth: 260, math: nil)
        XCTAssertNotEqual(first.table.heights, fresh.table.heights)   // the wrap moved
        XCTAssertEqual(again.table.heights, fresh.table.heights)
        XCTAssertEqual(again.rhythm, fresh.rhythm)
        let bodies = blocks.filter { block in
            switch block.content {
            case .blockquote: return true
            case .alert(_, let content): return !content.isEmpty
            default: return false
            }
        }
        XCTAssertEqual(bodies.count, 3)
        for block in bodies {
            let reused = try XCTUnwrap(again.converted[block.id], block.id)
            XCTAssertTrue(reused === first.converted[block.id], block.id)
            XCTAssertEqual(reused, fresh.converted[block.id], block.id)
        }
        // Only those: a paragraph's string is built from its block again.
        let paragraph = try XCTUnwrap(blocks.first)
        XCTAssertFalse(again.converted[paragraph.id] === first.converted[paragraph.id])
    }

    // MARK: - Tables

    /// A block start ends a table's body (GFM: GitHub closes the table for
    /// any of them — a fence, a quote, an ATX heading, a list item, an HTML
    /// block; gfm/h2_*.html — and `$$` opens a formula here). The body took
    /// every line with a `|`: a fence line with one became a row while the
    /// definition pre-pass read it as a fence, and the fence's closing line
    /// then opened a fence that ran to the end of the document.
    func testABlockStartEndsATablesBody() throws {
        let table = "| a |\n|---|\n| 1 |\n"
        func bodyRows(_ markdown: String) throws -> [Int] {
            try XCTUnwrap(parseReturning(markdown)).compactMap { block in
                guard case .table(_, let rows, _, _) = block.content else { return nil }
                return rows.count
            }
        }
        XCTAssertEqual(try quoteShape(table + "```x|\ncode\n```\nafter\n"), ["table", "c:code", "t:after"])
        XCTAssertEqual(try quoteShape(table + "~~~ |\ncode\n~~~\n"), ["table", "c:code"])
        XCTAssertEqual(try quoteShape(table + "> q | r\n"), ["table", "q1:q | r"])
        XCTAssertEqual(try quoteShape(table + "# H | x\n"), ["table", "h:H | x"])
        XCTAssertEqual(try quoteShape(table + "- b | c\n"), ["table", "t:• b | c"])
        XCTAssertEqual(try quoteShape(table + "2. b | c\n"), ["table", "t:2. b | c"])
        XCTAssertEqual(try bodyRows(table + "<div>|</div>\n"), [1])
        XCTAssertEqual(try bodyRows(table + "$$ |\nx\n$$\n\n[x]: http://e.com\n\n[x]\n"), [1])
        XCTAssertEqual(try quoteShape(table + "$$ |\nx\n$$\n\n[x]: http://e.com\n\n[x]\n").last, "t:x")
        // A row stays a row.
        XCTAssertEqual(try bodyRows(table + "b | c\n| 3 |\n"), [3])
        // In a quote too: the item's paragraph goes on lazily, a heading's
        // does not (gfm/h2_quote_table_*_lazy.html).
        let quoted = "> | a |\n> |---|\n> | 1 |\n"
        XCTAssertEqual(try quoteShape(quoted + "> - b | c\nlazy\n"), ["q1:| a |\n|---|\n| 1 |\n- b | c\nlazy"])
        XCTAssertEqual(try quoteShape(quoted + "> # H | x\nlazy\n"), ["q1:| a |\n|---|\n| 1 |\n# H | x", "t:lazy"])
    }

    /// The lines a quote absorbed are the quote's: its source line is its
    /// first, the next block starts after them, the tint spans them, search
    /// finds and copy reads them in the quote — and a long hard-wrapped quote
    /// with a marker on its first line only parses (the hang guard) into one
    /// quote row.
    func testTheLinesAQuoteAbsorbedAreTheQuotes() throws {
        let markdown = "Intro\n\n> Quoted start\nlazy middle word\nlazy end\n\nAfter\n"
        let blocks = try XCTUnwrap(parseReturning(markdown))
        XCTAssertEqual(blocks.count, 3)
        XCTAssertEqual(blocks.map(\.sourceLine), [0, 2, 6])
        let ns = markdown as NSString
        let spans = SourceTint.spans(for: blocks, lineStarts: SourceEditSupport.lineStarts(in: ns), in: ns)
        XCTAssertEqual(spans.map { ns.substring(with: $0.range) }, ["> Quoted start\nlazy middle word\nlazy end"])
        XCTAssertEqual(DocumentSearch.computeMatches(in: blocks, term: "middle").matchBlockIds, [blocks[1].id])
        let measured = measure(blocks)
        XCTAssertEqual(measured.converted[blocks[1].id].map(\.string), "Quoted start lazy middle word lazy end")

        let long = "> first\n" + String(repeating: "a hard-wrapped line of the quote\n", count: 5_000) + "\nAfter\n"
        let longBlocks = try XCTUnwrap(parseReturning(long, within: 10))
        XCTAssertEqual(longBlocks.count, 2)
        if case .blockquote(let content, _) = longBlocks[0].content {
            XCTAssertEqual(content.components(separatedBy: "\n").count, 5_001)
        } else {
            XCTFail("\(longBlocks[0].content)")
        }
    }

    // MARK: - Anchor signatures

    /// The scroll anchor is found again after a reload by the block's content
    /// (`anchorSignature`). A table's was its row count and header: every
    /// header-less table (blank header cells) and the front-matter properties
    /// table (no header) of the same length had the same one, so a reload
    /// could put the reader on the wrong table.
    func testHeaderlessTablesAndFrontMatterHaveDistinctAnchorSignatures() {
        let markdown = """
        ---
        title: Notes
        author: Ann
        ---

        | | |
        |---|---|
        | alpha | 1 |
        | beta | 2 |

        Between.

        | | |
        |---|---|
        | gamma | 3 |
        | delta | 4 |
        """
        let tables = parse(markdown).filter { if case .table = $0.content { return true }; return false }
        XCTAssertEqual(tables.count, 3)
        XCTAssertEqual(Set(tables.map(\.anchorSignature)).count, 3, "\(tables.map(\.anchorSignature))")
        // Stable across a re-parse, and still distinctive with an edit above.
        let again = parse("Edited above.\n\n" + markdown)
            .filter { if case .table = $0.content { return true }; return false }
        XCTAssertEqual(again.map(\.anchorSignature).suffix(2), tables.map(\.anchorSignature).suffix(2))
        // A table with a header keeps it in front.
        let headed = parse("| Name | Value |\n|---|---|\n| a | 1 |")[0]
        XCTAssertTrue(headed.anchorSignature.hasPrefix("b|1|Name\u{1F}Value\u{1F}a"), headed.anchorSignature)
    }

    // MARK: - Partial re-measures carry the column

    @MainActor
    func testMeasureMathRowsDerivesTheSameColumnAsAFullMeasure() {
        let blocks = parse("## Heading\n\nInline $x^2$ math on the first line.\n\n$$\ny = x\n$$\n\nAfter.\n\n### Next\nText.")
        let deferred = BlockHeightMeasurer.measure(blocks: blocks, theme: theme, fontScale: 1.25,
                                                   contentWidth: 640, math: nil)
        XCTAssertFalse(deferred.mathPendingRows.isEmpty)
        let finished = BlockHeightMeasurer.measureMathRows(deferred.mathPendingRows, in: deferred, blocks: blocks,
                                                           theme: theme, fontScale: 1.25, contentWidth: 640,
                                                           math: math)
        let direct = measure(blocks, fontScale: 1.25)
        XCTAssertEqual(finished.table, direct.table)
        XCTAssertEqual(finished.rhythm, direct.rhythm)
    }

    func testHeightReportChangesTheBlockNotItsSpacing() {
        let measured = measure(parse("Text.\n\n## Heading\n\nMore text."))
        let patched = measured.replacingHeight(123, at: 1)
        XCTAssertEqual(patched.table.heights[1], 123)
        XCTAssertEqual(patched.table.spacingAbove, measured.table.spacingAbove)
        XCTAssertEqual(patched.rhythm, measured.rhythm)
        XCTAssertEqual(patched.table.rowHeight(1), measured.table.spacing(1) + 123)
        XCTAssertEqual(measured.replacingHeight(5, at: 99).table, measured.table)
    }

    // MARK: - Row geometry (VirtualBlockList)

    func testRowGeometryPutsJumpsAndHitsOnTheBlock() {
        let row = NSRect(x: 0, y: 100, width: 500, height: 60)
        XCTAssertEqual(RowGeometry.contentRect(rowRect: row, spacingAbove: 20),
                       NSRect(x: 0, y: 120, width: 500, height: 40))
        XCTAssertEqual(RowGeometry.contentRect(rowRect: row, spacingAbove: 0), row)
        XCTAssertEqual(RowGeometry.contentRect(rowRect: row, spacingAbove: 90).height, 0)
        // `.top`: the block's top, not the row's.
        XCTAssertEqual(RowGeometry.topTarget(rowRect: row, spacingAbove: 20), 120)
        // `.center`: the block's middle (140) at the middle of a 400 pt area.
        XCTAssertEqual(RowGeometry.centerTarget(rowRect: row, spacingAbove: 20, visibleHeight: 400), -60)
        // The gap above the block: upper half → the previous row.
        XCTAssertTrue(RowGeometry.belongsToPreviousRow(y: 109.9, rowRect: row, spacingAbove: 20))
        XCTAssertFalse(RowGeometry.belongsToPreviousRow(y: 110, rowRect: row, spacingAbove: 20))
        XCTAssertFalse(RowGeometry.belongsToPreviousRow(y: 100, rowRect: row, spacingAbove: 0))
        // An atomic block splits at ITS middle.
        XCTAssertTrue(RowGeometry.isInUpperHalf(y: 139.9, rowRect: row, spacingAbove: 20))
        XCTAssertFalse(RowGeometry.isInUpperHalf(y: 140, rowRect: row, spacingAbove: 20))
    }

    /// ⌘G into a block taller than the window (a big table, a long code
    /// block) used to centre the BLOCK: a match near its end stayed below the
    /// window. The match is what is centred now; a block that fits is still
    /// centred as a whole, and a step within it does not move it.
    func testASearchJumpIntoABlockTallerThanTheWindowCentresTheMatch() throws {
        let visible: CGFloat = 800
        let tall = NSRect(x: 0, y: 1000, width: 600, height: 3016)   // block 1016...4016
        let matchMidY: CGFloat = 3700

        let jump = try XCTUnwrap(RowGeometry.searchTarget(rowRect: tall, spacingAbove: 16, visibleHeight: visible,
                                                          matchMidY: matchMidY))
        XCTAssertEqual(jump.target, 3300)
        XCTAssertFalse(jump.needsMatch)
        XCTAssertTrue((jump.target...(jump.target + visible)).contains(matchMidY))
        // The old target (the block's middle) left that match off screen.
        let blockCentre = RowGeometry.centerTarget(rowRect: tall, spacingAbove: 16, visibleHeight: visible)
        XCTAssertFalse((blockCentre...(blockCentre + visible)).contains(matchMidY))

        // Stepping to another match of the same tall block moves to it.
        let step = try XCTUnwrap(RowGeometry.searchTarget(rowRect: tall, spacingAbove: 16, visibleHeight: visible,
                                                          matchMidY: 1900, withinBlock: true))
        XCTAssertEqual(step.target, 1500)

        // The match not known yet (the block's view is not on display): the
        // block first, then the match when it lands.
        let blind = try XCTUnwrap(RowGeometry.searchTarget(rowRect: tall, spacingAbove: 16, visibleHeight: visible,
                                                           matchMidY: nil))
        XCTAssertEqual(blind.target, blockCentre)
        XCTAssertTrue(blind.needsMatch)

        // A block that fits: centred as before, the match ignored; a step
        // within it does not scroll.
        let short = NSRect(x: 0, y: 100, width: 500, height: 60)
        let fits = try XCTUnwrap(RowGeometry.searchTarget(rowRect: short, spacingAbove: 20, visibleHeight: 400,
                                                          matchMidY: 150))
        XCTAssertEqual(fits.target, -60)
        XCTAssertFalse(fits.needsMatch)
        XCTAssertNil(RowGeometry.searchTarget(rowRect: short, spacingAbove: 20, visibleHeight: 400,
                                              matchMidY: 150, withinBlock: true))
    }

    // MARK: - Scroll anchor across layouts (Reading Mode, width, zoom, jumps)

    /// `VirtualBlockList.Coordinator`'s scrolling over a model column, step by
    /// step as the coordinator runs it: capture → new table → place the
    /// anchor (`install`), the reading-mode toggle, jumps, and the height
    /// reports of the `.reported` rows that are on screen. The decisions are
    /// the coordinator's own (`RowGeometry.isAt`, `anchorPlacement`,
    /// `reportAction`); `current == false` replays the rules of the branch
    /// before this fix, as a control: re-anchor on the row under the content
    /// top every time, place the offset as is, compensate any block whose top
    /// is above the content top.
    private struct ListModel {
        struct Row {
            var spacing: CGFloat
            /// What the list lays the block out at (the height table).
            var height: CGFloat
            /// What the block's view measures.
            var real: CGFloat
            /// `.reported`: its view reports `real` once it is on screen.
            var reported: Bool

            static func exact(_ spacing: CGFloat, _ height: CGFloat) -> Row {
                Row(spacing: spacing, height: height, real: height, reported: false)
            }
            static func reported(_ spacing: CGFloat, _ estimate: CGFloat, real: CGFloat) -> Row {
                Row(spacing: spacing, height: estimate, real: real, reported: true)
            }
        }

        var rows: [Row]
        var contentTop: CGFloat
        var current = true
        var inset: CGFloat = 24
        var clipHeight: CGFloat = 828
        var anchor: (row: Int, offset: CGFloat, placed: CGFloat)?
        /// A jump in flight: the content top is still on its way to here.
        var jumpTarget: CGFloat?
        /// Rows whose view reported since the last table (`reportedBlocks`).
        var confirmed: Set<Int> = []
        /// A layout switch is under way (`isSwitchingLayout`): from the
        /// style toggle to the install of the table for the new width.
        var switching = false
        /// The style toggle pins the anchor until the install (false: the
        /// rules of 4f67351, sticky anchor without the pin).
        var pinsLayoutSwitch = true
        /// Height reports that changed a row (`reportHeight` past its 0.5 pt
        /// threshold): every one is a swing of the table.
        var reports = 0

        var rects: [NSRect] {
            var y: CGFloat = 0
            return rows.map { row in
                defer { y += row.spacing + row.height }
                return NSRect(x: 0, y: y, width: 500, height: row.spacing + row.height)
            }
        }
        func blockTop(_ row: Int) -> CGFloat {
            RowGeometry.topTarget(rowRect: rects[row], spacingAbove: rows[row].spacing)
        }
        /// Where block `row`'s top is on screen, from the top of the clip view.
        func screenY(_ row: Int) -> CGFloat { blockTop(row) - (contentTop - inset) }
        func rowUnderContentTop() -> Int {
            rects.firstIndex { contentTop >= $0.minY && contentTop < $0.maxY } ?? rows.count - 1
        }
        /// The rows AppKit has views for: those in the clip view, whose top
        /// inset shows content too.
        var rowsOnScreen: [Int] {
            let top = contentTop - inset
            return rects.indices.filter { rects[$0].maxY > top && rects[$0].minY < top + clipHeight }
        }

        func anchoredRow() -> Int? {
            guard current, let anchor else { return nil }
            if jumpTarget != nil || switching { return anchor.row }
            return RowGeometry.isAt(anchorOffset: anchor.placed, contentTop: contentTop,
                                    rowRect: rects[anchor.row], spacingAbove: rows[anchor.row].spacing)
                ? anchor.row : nil
        }
        func capture() -> (row: Int, offset: CGFloat) {
            if let row = anchoredRow(), let anchor { return (row, anchor.offset) }
            let row = rowUnderContentTop()
            return (row, RowGeometry.anchorOffset(contentTop: contentTop, rowRect: rects[row],
                                                  spacingAbove: rows[row].spacing))
        }
        mutating func place(_ row: Int, _ offset: CGFloat) {
            let placed = current
                ? RowGeometry.anchorPlacement(offset: offset, blockHeight: rows[row].height, topInset: inset,
                                              heightIsEstimate: rows[row].reported && !confirmed.contains(row))
                : offset
            if jumpTarget != nil {
                jumpTarget = blockTop(row) + placed
            } else {
                contentTop = blockTop(row) + placed
            }
            anchor = (row, offset, placed)
        }
        mutating func report(_ row: Int) {
            reports += 1
            let top = contentTop
            let delta = rows[row].real - rows[row].height
            let blockTop = blockTop(row)
            let anchorRow = anchoredRow()
            rows[row].height = rows[row].real
            guard current else {
                if blockTop < top, jumpTarget == nil { contentTop = top + delta }
                return
            }
            switch RowGeometry.reportAction(row: row, anchorRow: anchorRow, blockTop: blockTop, contentTop: top) {
            case .keep:
                break
            case .shift where jumpTarget != nil || switching, .placeAnchor:
                if let anchor { place(anchor.row, anchor.offset) }
            case .shift:
                contentTop = top + delta
            }
        }
        /// Every view on screen reports; a report can bring new rows on screen.
        mutating func settle() {
            for _ in 0..<50 {
                confirmed.formUnion(rowsOnScreen.filter { rows[$0].reported })
                guard let row = rowsOnScreen.first(where: {
                    rows[$0].reported && abs(rows[$0].real - rows[$0].height) >= 0.5
                }) else { return }
                report(row)
            }
            XCTFail("the reports never settled")
        }
        /// A new table (zoom, width): capture, install, place, reports.
        mutating func install(_ new: [Row], settling: Bool = true) {
            let captured = capture()
            rows = new
            anchor = nil
            jumpTarget = nil
            switching = false
            confirmed = []
            place(captured.row, captured.offset)
            if settling { settle() }
        }
        /// `applyLayoutStyle` mid-document: the anchor minus the inset delta.
        mutating func toggleStyle(inset newInset: CGFloat) {
            let captured = capture()
            let delta = newInset - inset
            inset = newInset
            place(captured.row, captured.offset - delta)
            switching = current && pinsLayoutSwitch
        }
        /// Something other than the list moves the clip origin.
        mutating func clipMoved(by dy: CGFloat) { contentTop += dy }
        /// A `.center` jump that lands after the views on screen reported.
        mutating func centerJump(to row: Int) {
            let target = RowGeometry.centerTarget(rowRect: rects[row], spacingAbove: rows[row].spacing,
                                                  visibleHeight: clipHeight - 2 * inset)
            jumpTarget = target
            anchor = (row, target - blockTop(row), target - blockTop(row))
            settle()   // still at the start of the glide
            contentTop = jumpTarget ?? target
            jumpTarget = nil
            settle()   // landed
        }
        /// The block's middle on screen minus the content area's middle.
        func offCentre(_ row: Int) -> CGFloat {
            let middle = blockTop(row) + rows[row].height / 2
            return (middle - contentTop) - (clipHeight - 2 * inset) / 2
        }
    }

    /// fixture.md around the image, as at 100 % zoom (`scale` 1), wrapped at
    /// `wrap` lines per short paragraph (2 = Reading Mode's 720 pt): the
    /// image is a placeholder in every new table (`imageEstimate`) and
    /// `imageReal` once loaded; the diagram starts at the 200 pt default.
    private func fixtureRows(scale s: CGFloat = 1, wrap: CGFloat = 1, imageReal: CGFloat = 655,
                             imageEstimate: CGFloat = 116, diagram: CGFloat = 94,
                             diagramEstimate: CGFloat = 224) -> [ListModel.Row] {
        let paragraph = { (spacing: CGFloat) in ListModel.Row.exact(spacing * s, 17 * s * wrap) }
        var rows: [ListModel.Row] = [.reported(0, 39 * s, real: 39 * s)]           // # Rhythm fixture
        rows += (0..<10).map { _ in paragraph(25) }                                 // the long list
        rows += [
            .reported(50 * s, 33 * s, real: 33 * s),                                // ## Image and caption
            .reported(16 * s, imageEstimate, real: imageReal),                      // the image
            .exact(17 * s, 17 * s),                                                 // its caption
            .reported(50 * s, 33 * s, real: 33 * s),                                // ## Math
            paragraph(19),
            .reported(13 * s, 64 * s, real: 64 * s),                                // a formula
            paragraph(13),
            .exact(21 * s, 66 * s),                                                 // the latex fallback
            paragraph(21),
            .reported(50 * s, 33 * s, real: 33 * s),                                // ## Diagram
            .reported(12 * s, diagramEstimate, real: diagram + 24),                 // the diagram
            .exact(5 * s, 79 * s),                                                  // a table
            .reported(50 * s, 39 * s, real: 39 * s),                                // # Second part
        ]
        rows += (0..<12).map { _ in paragraph(25) }
        return rows
    }
    private let image = 12, textAfterFormulas = 19, secondPart = 23

    /// The debug log of the drift (`full.log`): at 819 pt every height real,
    /// the content top 11.5 pt above "Text after the formulas"; Reading Mode
    /// re-measures at 720 (the image back at its placeholder, the diagram
    /// seeded); between leaving Reading Mode and the 819 table the clip moves
    /// by -37.5 pt without the list moving it; the 819 re-measure has the
    /// image at its placeholder again. The reader comes back to the point.
    func testReadingModeRoundTripSurvivesAClipMoveDuringTheSwitch() {
        for current in [true, false] {
            var rows = fixtureRows()
            for index in rows.indices { rows[index].height = rows[index].real }
            var list = ListModel(rows: rows, contentTop: 0, current: current)
            list.contentTop = list.blockTop(textAfterFormulas) - 11.5
            list.confirmed = Set(rows.indices)
            let seen = list.screenY(textAfterFormulas)

            list.toggleStyle(inset: 48)
            list.install(fixtureRows(wrap: 2, diagramEstimate: 118))
            list.toggleStyle(inset: 24)
            list.clipMoved(by: -37.5)
            list.install(fixtureRows(diagramEstimate: 118))

            if current {
                XCTAssertEqual(list.screenY(textAfterFormulas), seen, accuracy: 1)
                XCTAssertEqual(list.contentTop - list.blockTop(textAfterFormulas), -11.5, accuracy: 0.001)
            } else {
                // Re-anchored by geometry on the latex block: 37.5 pt off.
                XCTAssertEqual(list.screenY(textAfterFormulas) - seen, 37.5, accuracy: 1)
            }
        }
    }

    /// fixture.md row by row as the app measures it (41 rows): the measurer's
    /// table at `width` (819 = the window, 720 = Reading Mode), with the two
    /// formulas as SwiftMath and the 1.14.3 fallback leave them (65 pt; a
    /// ```latex block, 21 pt above and below) and the diagram at
    /// `diagramEstimate` (224 = the default, 94 = seeded). It reproduces the
    /// debug log of the round trip to the point: table 3452 / 3322 / 3492 pt,
    /// "Second part" at 1958 / 1828 / 1998.
    private func searchFixtureRows(width: CGFloat, diagramEstimate: CGFloat) -> [ListModel.Row] {
        let wrapped: CGFloat = width < 800 ? 34 : 17      // the ordered items
        var rows: [ListModel.Row] = [
            .reported(0, 39, real: 39),                       // 0  # Rhythm fixture
            .exact(19, 17), .exact(21, 66), .exact(21, 17),   // 1-3 intro, bash, "Features:"
            .exact(25, 34),                                   // 4  the tight list
            .reported(50, 33, real: 33),                      // 5  ## Quotes
            .exact(17, 21), .exact(0, 21), .exact(0, 21),     // 6-8
            .reported(48, 33, real: 33),                      // 9  ## Loose ordered list
            .exact(19, wrapped),                              // 10
        ]
        rows += (0..<9).map { _ in .exact(25, wrapped) }      // 11-19
        rows += [
            .reported(50, 33, real: 33),                      // 20 ## Image and caption
            .reported(16, 116, real: 655),                    // 21 the image (never on screen here)
            .exact(17, 17),                                   // 22 its caption
            .reported(50, 33, real: 33),                      // 23 ## Math
            .exact(19, 17), .exact(13, 65), .exact(13, 17),   // 24-26
            .exact(21, 66),                                   // 27 the formula SwiftMath refuses
            .exact(21, 17),                                   // 28 "Text after the formulas."
            .reported(50, 33, real: 33),                      // 29 ## Diagram
            .reported(4, diagramEstimate, real: 94),          // 30 the diagram
            .exact(0, 79),                                    // 31 the table
            .reported(50, 39, real: 39),                      // 32 # Second part
            .reported(15, 29, real: 29), .reported(16, 25, real: 25),
            .exact(19, 17),                                   // 35
            .reported(50, 33, real: 33),                      // 36 ## Long list
            .exact(19, 510), .exact(0, 510), .exact(0, 170),  // 37-39
            .exact(25, 17),                                   // 40
        ]
        return rows
    }

    // MARK: - Pictures and diagrams shown once are measured exactly

    /// The fixture's picture rows as the GUI reported them (debug logs of the
    /// zoom and Reading Mode round trips): the 1024 px icon with its "QuickMD
    /// icon" caption, and the "Start → End" flowchart — by width and zoom.
    private let guiPictureRows: [(width: CGFloat, scale: CGFloat, image: CGFloat, diagram: CGFloat)] = [
        (819, 1.0, 655, 94), (819, 1.1, 716, 101), (819, 1.25, 809, 111.5), (720, 1.0, 655, 94),
    ]
    private let fixtureDiagram = "flowchart LR\n  A[Start] --> B[End]"

    /// Once the icon has been shown (its size known) and the diagram has
    /// rendered (its geometry known), the measurer gives exactly the rows the
    /// views reported in the GUI, at every width and zoom of the round trips —
    /// so no re-measure sends them back to the 116 / 224 pt placeholders and no
    /// view reports. Before the icon is known, the row is the loading view,
    /// 155 — also what the GUI reported.
    func testPicturesShownOnceAreMeasuredAsTheirViewsReportThem() throws {
        let blocks = parse("![QuickMD icon](icon.png)\n\n```mermaid\n\(fixtureDiagram)\n```")
        guard case .mermaidDiagram(let source) = blocks[1].content else { return XCTFail("not a diagram") }
        MermaidGeometryStore.set(.init(naturalWidth: 240, naturalHeight: 70, overhead: 0),
                                 source: source, isDark: theme.isDark)
        let sizes: [NSString: CGSize] = ["icon.png": CGSize(width: 1024, height: 1024)]
        for row in guiPictureRows {
            let measured = BlockHeightMeasurer.measure(blocks: blocks, theme: theme, fontScale: row.scale,
                                                       contentWidth: row.width, imageSizes: sizes, math: math)
            XCTAssertEqual(measured.table.heights[0], row.image, "image at \(row.width) × \(row.scale)")
            XCTAssertEqual(measured.table.heights[1], row.diagram, accuracy: 0.001,
                           "diagram at \(row.width) × \(row.scale)")
        }
        let unknown = BlockHeightMeasurer.measure(blocks: blocks, theme: theme, fontScale: 1, contentWidth: 819,
                                                  math: math)
        XCTAssertEqual(unknown.table.heights[0], 155)
        // The cache keeps image sizes across a re-parse.
        let cache = BlockHeightCache()
        cache.setImageSize(CGSize(width: 1024, height: 1024), for: "icon.png")
        cache.set(70, for: blocks[1].id)
        cache.removeAll()
        XCTAssertNil(cache.height(for: blocks[1].id))
        XCTAssertEqual(cache.imageSizesSnapshot["icon.png"], CGSize(width: 1024, height: 1024))
    }

    /// The picture rule the views frame the picture with: the 600 pt cap ×
    /// zoom within the column, never past the picture's own width × zoom or
    /// an HTML width, at its aspect ratio, whole points.
    func testAPictureIsDrawnAtTheSizeTheMeasurerUses() {
        typealias Image = BlockLayout.ImageBlock
        let icon = CGSize(width: 1024, height: 1024)
        XCTAssertEqual(Image.pictureSize(imageSize: icon, htmlWidth: nil, fontScale: 1, contentWidth: 819),
                       CGSize(width: 600, height: 600))
        XCTAssertEqual(Image.pictureSize(imageSize: icon, htmlWidth: nil, fontScale: 1.25, contentWidth: 819),
                       CGSize(width: 750, height: 750))
        XCTAssertEqual(Image.pictureSize(imageSize: icon, htmlWidth: nil, fontScale: 1.5, contentWidth: 819),
                       CGSize(width: 819, height: 819))
        XCTAssertEqual(Image.pictureSize(imageSize: CGSize(width: 90, height: 30), htmlWidth: nil, fontScale: 1.5,
                                         contentWidth: 819), CGSize(width: 135, height: 45))
        XCTAssertEqual(Image.pictureSize(imageSize: CGSize(width: 1000, height: 333), htmlWidth: nil, fontScale: 1,
                                         contentWidth: 819).height, 200)   // 199.8
        let html = Image.pictureSize(imageSize: icon, htmlWidth: .points(200), fontScale: 1.1, contentWidth: 819)
        XCTAssertEqual(html.width, 220, accuracy: 0.001)
        XCTAssertEqual(html.height, 220)
        XCTAssertEqual(Image.pictureSize(imageSize: icon, htmlWidth: .fraction(0.5), fontScale: 1,
                                         contentWidth: 819), CGSize(width: 300, height: 300))
    }

    /// The caption as the row reporter sees it — `ImageCaption` hosted in a
    /// window, its `GeometryReader` height — is the measurer's
    /// `captionHeight`, at the zoom ladder, three widths and a caption that
    /// wraps.
    func testTheCaptionIsAsTallAsTheMeasurerSays() {
        final class Box { var height: CGFloat = -1 }
        struct Probe: View {
            let caption: ImageCaption
            let box: Box
            var body: some View {
                VStack(alignment: .leading, spacing: 0) { caption }
                    .frame(maxWidth: .infinity, alignment: .topLeading)
                    .fixedSize(horizontal: false, vertical: true)
                    .background(GeometryReader { proxy in
                        Color.clear
                            .onAppear { box.height = proxy.size.height }
                            .onChange(of: proxy.size.height) { box.height = $0 }
                    })
            }
        }
        let captions = ["QuickMD icon",
                        String(repeating: "A longer caption that wraps onto several lines in a narrow column. ",
                               count: 4)]
        for scale: CGFloat in [0.75, 0.9, 1, 1.1, 1.25, 1.5, 1.75, 2, 3] {
            for width: CGFloat in [819, 720, 300] {
                for alt in captions {
                    let box = Box()
                    let caption = ImageCaption(alt: alt, color: .secondary, fontScale: scale, contentWidth: width)
                    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: width, height: 900),
                                          styleMask: [.titled], backing: .buffered, defer: false)
                    window.isReleasedWhenClosed = false
                    let host = NSHostingView(rootView: Probe(caption: caption, box: box))
                    host.frame = NSRect(x: 0, y: 0, width: width, height: 900)
                    window.contentView = host
                    host.layoutSubtreeIfNeeded()
                    // Until the probe has reported (not a fixed 20 ms: a
                    // loaded machine may need longer), then one more turn.
                    let giveUp = Date(timeIntervalSinceNow: 10)
                    while box.height < 0, Date() < giveUp {
                        RunLoop.current.run(until: Date().addingTimeInterval(0.01))
                    }
                    RunLoop.current.run(until: Date().addingTimeInterval(0.02))
                    host.layoutSubtreeIfNeeded()
                    XCTAssertEqual(box.height,
                                   BlockLayout.ImageBlock.captionHeight(alt: alt, fontScale: scale, contentWidth: width),
                                   "\(alt.prefix(12)) at \(width) × \(scale)")
                    window.close()
                }
            }
        }
    }

    /// An SVG's size is known from its markup: the measurer decodes it once
    /// (cached for the view, which then never shows the loading view on a
    /// re-created row) and sizes the row as the view draws it. Markup that
    /// does not decode stays at the loading view and reports. The image cache
    /// holds its entries for this test: NSCache may evict at any moment, and
    /// "it IS cached" must not depend on the machine's memory pressure.
    func testAnSVGIsMeasuredAtItsDecodedSize() {
        SVGImageDecoder.retainCachedImagesForTesting(true)
        defer { SVGImageDecoder.retainCachedImagesForTesting(false) }
        let markup = "<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"200\" height=\"100\"><rect width=\"200\" height=\"100\"/></svg>"
        let blocks = parse("```svg\n\(markup)\n```")
        guard case .svgImage(let source) = blocks[0].content else { return XCTFail("not an SVG block") }
        let pad = 2 * BlockLayout.Document.imageOuterVerticalPadding
        for (scale, width, picture) in [(1.0, 819.0, 100.0), (1.5, 819.0, 150.0), (1.0, 150.0, 75.0)] as [(CGFloat, CGFloat, CGFloat)] {
            let measured = BlockHeightMeasurer.measure(blocks: blocks, theme: theme, fontScale: scale,
                                                       contentWidth: width, math: math)
            XCTAssertEqual(measured.table.heights[0], picture + pad, "at \(width) × \(scale)")
        }
        XCTAssertNotNil(SVGImageDecoder.cachedImage(source))
        XCTAssertEqual(SVGImageDecoder.cachedSize(source), CGSize(width: 200, height: 100))
        let broken = parse("```svg\n<svg this is not svg\n```")
        let measured = BlockHeightMeasurer.measure(blocks: broken, theme: theme, fontScale: 1, contentWidth: 819,
                                                   math: math)
        XCTAssertEqual(measured.table.heights[0], BlockLayout.ImageBlock.placeholderHeight + pad)
    }

    /// A diagram's height at any width and zoom from the geometry its web view
    /// posted — the template's own formula: × zoom while it fits, never wider
    /// than the view, plus the page's overhead. No floor (1.14.4 had 50 pt).
    func testADiagramsHeightFollowsTheTemplatesFormula() {
        typealias Mermaid = BlockLayout.Mermaid
        let small = Mermaid.Geometry(naturalWidth: 240, naturalHeight: 70, overhead: 0)
        XCTAssertEqual(Mermaid.diagramHeight(small, fontScale: 1.25, contentWidth: 819), 87.5)
        XCTAssertEqual(Mermaid.diagramHeight(small, fontScale: 0.5, contentWidth: 819), 35)
        // A flat diagram in a narrow column: fitted to 120 of 480 px.
        let flat = Mermaid.Geometry(naturalWidth: 480, naturalHeight: 100, overhead: 0)
        XCTAssertEqual(Mermaid.diagramHeight(flat, fontScale: 1, contentWidth: 120), 25)
        let wide = Mermaid.Geometry(naturalWidth: 1600, naturalHeight: 400, overhead: 4)
        XCTAssertEqual(Mermaid.diagramHeight(wide, fontScale: 1, contentWidth: 800), 204)     // fitted: 0.5
        XCTAssertEqual(Mermaid.diagramHeight(wide, fontScale: 1.5, contentWidth: 800), 204)   // still fitted
        XCTAssertEqual(Mermaid.diagramHeight(wide, fontScale: 0.5, contentWidth: 800), 104)   // 0.5 × fitted
        XCTAssertEqual(Mermaid.diagramHeight(wide, fontScale: 1, contentWidth: 800.7), 204)   // innerWidth: whole px
        // Never rendered: the measurer's default, and nothing in the store.
        XCTAssertNil(MermaidGeometryStore.geometry(source: "graph TD; Never-->Rendered", isDark: false))
    }

    /// What the row takes from the height the web view reports: a diagram
    /// that rendered is as tall as it is — the 25 pt flat one stayed 50 pt
    /// tall in 1.14.4, 25 pt of it blank, and the measurer (exact since the
    /// placeholder fix) and the view disagreed. A failed render (Mermaid's
    /// error text) keeps a minimum; a report of nothing is not taken.
    func testARenderedDiagramTakesItsReportedHeightExactly() {
        typealias Mermaid = BlockLayout.Mermaid
        XCTAssertEqual(Mermaid.acceptedHeight(reported: 25, rendered: true), 25)
        XCTAssertEqual(Mermaid.acceptedHeight(reported: 87.5, rendered: true), 87.5)
        XCTAssertNil(Mermaid.acceptedHeight(reported: 0, rendered: true))
        XCTAssertNil(Mermaid.acceptedHeight(reported: .nan, rendered: true))
        XCTAssertEqual(Mermaid.acceptedHeight(reported: 31, rendered: false), Mermaid.failedRenderMinimumHeight)
        XCTAssertEqual(Mermaid.acceptedHeight(reported: 0, rendered: false), Mermaid.failedRenderMinimumHeight)
        XCTAssertEqual(Mermaid.acceptedHeight(reported: 120, rendered: false), 120)
        // The view and the measurer agree on a flat diagram.
        let flat = Mermaid.Geometry(naturalWidth: 480, naturalHeight: 100, overhead: 0)
        XCTAssertEqual(Mermaid.acceptedHeight(reported: 25, rendered: true),
                       Mermaid.diagramHeight(flat, fontScale: 1, contentWidth: 120))
    }

    /// A diagram view without a snapshot at its zoom and width finds the
    /// latest one of the same diagram in the same theme as its stand-in, so a
    /// re-created row never shows the empty box the web view is for the half
    /// second it takes to render (seen while recording). Another diagram, or
    /// the other theme, has none; the exact key and the PDF exporter's key
    /// are untouched. The store holds its entries for this test: NSCache may
    /// evict at any moment, even right after `set`.
    func testADiagramWithoutASnapshotOfItsOwnFindsTheLatestOneAsAStandIn() {
        MermaidSnapshotStore.retainSnapshotsForTesting(true)
        defer { MermaidSnapshotStore.retainSnapshotsForTesting(false) }
        let diagram = "flowchart LR\n  Stand-->In"
        let image = NSImage(size: NSSize(width: 240, height: 70))
        MermaidSnapshotStore.set(image, source: "1.0|819.0|\(diagram)", isDark: false)
        MermaidSnapshotStore.setLatest(image, diagram: diagram, isDark: false)
        XCTAssertNil(MermaidSnapshotStore.image(source: "1.25|819.0|\(diagram)", isDark: false))
        XCTAssertTrue(MermaidSnapshotStore.latest(diagram: diagram, isDark: false) === image)
        XCTAssertNil(MermaidSnapshotStore.latest(diagram: diagram, isDark: true))
        XCTAssertNil(MermaidSnapshotStore.latest(diagram: "flowchart LR\n  Other-->Diagram", isDark: false))
        XCTAssertNil(MermaidSnapshotStore.image(source: diagram, isDark: false))
        XCTAssertTrue(MermaidSnapshotStore.image(source: "1.0|819.0|\(diagram)", isDark: false) === image)
    }

    /// The zoom round trip and the Reading Mode round trip with the reader in
    /// the image, the rows as the measurer now gives them: no height report at
    /// all (the table never swings) and the reader back on the very point. The
    /// control, with the 116 / 224 pt placeholders every re-measure used to
    /// start from, reports on every step.
    func testRoundTripsWithPicturesShownOnceNeverSwingTheTable() throws {
        let blocks = parse("![QuickMD icon](icon.png)\n\n```mermaid\n\(fixtureDiagram)\n```")
        guard case .mermaidDiagram(let source) = blocks[1].content else { return XCTFail("not a diagram") }
        MermaidGeometryStore.set(.init(naturalWidth: 240, naturalHeight: 70, overhead: 0),
                                 source: source, isDark: theme.isDark)
        let sizes: [NSString: CGSize] = ["icon.png": CGSize(width: 1024, height: 1024)]
        func rows(width: CGFloat, scale: CGFloat, measured: Bool) -> [ListModel.Row] {
            let gui = guiPictureRows.first { $0.width == width && $0.scale == scale }!
            let table = BlockHeightMeasurer.measure(blocks: blocks, theme: theme, fontScale: scale,
                                                    contentWidth: width, imageSizes: sizes, math: math).table
            return fixtureRows(scale: scale, wrap: width < 800 ? 2 : 1, imageReal: gui.image,
                               imageEstimate: measured ? table.heights[0] : 116,
                               diagram: gui.diagram - 24, diagramEstimate: measured ? table.heights[1] : 224)
        }
        for measured in [true, false] {
            var start = rows(width: 819, scale: 1, measured: true)
            for index in start.indices { start[index].height = start[index].real }
            var list = ListModel(rows: start, contentTop: 0)
            list.contentTop = list.blockTop(image) + 300
            let top = list.contentTop
            for scale: CGFloat in [1.1, 1.25, 1.1, 1] {
                list.install(rows(width: 819, scale: scale, measured: measured))
            }
            list.toggleStyle(inset: 48)
            list.install(rows(width: 720, scale: 1, measured: measured))
            list.toggleStyle(inset: 24)
            list.install(rows(width: 819, scale: 1, measured: measured))
            if measured {
                XCTAssertEqual(list.reports, 0)
                XCTAssertEqual(list.contentTop, top, accuracy: 0.001)
            } else {
                XCTAssertGreaterThanOrEqual(list.reports, 6)
            }
        }
    }

    /// The failing GUI run (f1dbg.log), step by step: ⌘F "Second part" and a
    /// zoom round trip left the anchor on the H1 at -351.5 with the diagram
    /// still at its default; it reports 94 and the content top shifts to
    /// 1476.5. Reading Mode on (1452.5), the 720 table (1622.5), Reading Mode
    /// off (1646.5) — then, before the 819 table, the latex row's text view
    /// re-lays out under the top inset and AppKit scrolls the document by
    /// -24.5 pt (now prevented: `DocumentCellTextView`). The pin must hold
    /// whatever moves the clip. The reader must come
    /// back to row 32 at -351.5, the very point it left.
    func testReadingModeRoundTripFromASearchJumpLandsWhereItLeft() {
        let secondPart = 32
        for pins in [true, false] {
            var list = ListModel(rows: searchFixtureRows(width: 819, diagramEstimate: 224), contentTop: 0)
            list.pinsLayoutSwitch = pins
            list.contentTop = list.blockTop(secondPart) - 351.5
            list.anchor = (secondPart, -351.5, -351.5)
            XCTAssertEqual(list.contentTop, 1606.5)
            list.settle()
            XCTAssertEqual(list.contentTop, 1476.5)
            let seen = list.screenY(secondPart)

            list.toggleStyle(inset: 48)
            XCTAssertEqual(list.contentTop, 1452.5)
            list.install(searchFixtureRows(width: 720, diagramEstimate: 94))
            XCTAssertEqual(list.contentTop, 1622.5)
            list.toggleStyle(inset: 24)
            XCTAssertEqual(list.contentTop, 1646.5)
            list.clipMoved(by: -24.5)
            list.install(searchFixtureRows(width: 819, diagramEstimate: 94))

            if pins {
                XCTAssertEqual(list.anchor?.row, secondPart)
                XCTAssertEqual(list.anchor?.offset, -351.5)
                XCTAssertEqual(list.contentTop, 1476.5)
                XCTAssertEqual(list.screenY(secondPart), seen, accuracy: 0.001)
            } else {
                // The log, to the point: re-captured by geometry as "row 27 +
                // 38" in the 720 table and restored at 1452.0, 24.5 pt off.
                XCTAssertEqual(list.anchor?.row, 27)
                XCTAssertEqual(list.anchor?.offset, 38)
                XCTAssertEqual(list.contentTop, 1452.0)
                XCTAssertEqual(list.screenY(secondPart) - seen, 24.5, accuracy: 0.001)
            }
        }
    }

    /// The -24.5 / -37.5 pt itself: AppKit's NSTextView keeps its visible part
    /// visible while it resizes (`_setFrameSize:forceScroll:` →
    /// `scrollRectToVisible:`), and a text view lying in the list's top content
    /// inset is visible to it but not to `scrollRectToVisible:` — every width
    /// change scrolled the document until that text sat at the content top.
    /// `DocumentCellTextView` (the base of `SelfSizingTextView`) never scrolls
    /// on a frame change; a plain NSTextView in the same place still does (the
    /// control), and an explicit request still scrolls.
    func testATextRowUnderTheTopInsetDoesNotScrollTheDocumentWhenItResizes() {
        final class Flipped: NSView { override var isFlipped: Bool { true } }
        func clipMove(_ textView: NSTextView, _ change: (NSTextView) -> Void) -> CGFloat {
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 800, height: 600),
                                  styleMask: [.titled], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            defer { window.close() }
            let scrollView = NSScrollView(frame: NSRect(x: 0, y: 0, width: 800, height: 600))
            scrollView.automaticallyAdjustsContentInsets = false
            scrollView.contentInsets = NSEdgeInsets(top: 24, left: 0, bottom: 24, right: 0)
            let document = Flipped(frame: NSRect(x: 0, y: 0, width: 800, height: 5000))
            scrollView.documentView = document
            window.contentView = scrollView
            // The latex row's text: its top 0.5 pt below the clip's top edge,
            // all of it inside the 24 pt inset (content top 1067.5).
            textView.configureForSelfSizing()
            textView.frame = NSRect(x: 20, y: 1044, width: 700, height: 17)
            textView.textStorage?.setAttributedString(NSAttributedString(string: "V(e_1) \\not\\le V(e_2)"))
            document.addSubview(textView)
            scrollView.contentView.scroll(to: NSPoint(x: 0, y: 1043.5))
            scrollView.reflectScrolledClipView(scrollView.contentView)
            scrollView.layoutSubtreeIfNeeded()
            let before = scrollView.contentView.bounds.origin.y
            change(textView)
            scrollView.layoutSubtreeIfNeeded()
            return scrollView.contentView.bounds.origin.y - before
        }
        let wider = { (view: NSTextView) in view.setFrameSize(NSSize(width: 790, height: 17)) }
        let reframed = { (view: NSTextView) in view.frame = NSRect(x: 20, y: 1044, width: 300, height: 34) }

        XCTAssertEqual(clipMove(NSTextView(), wider), -23.5, accuracy: 0.5, "the control: AppKit scrolls")
        XCTAssertEqual(clipMove(DocumentCellTextView(), wider), 0)
        XCTAssertEqual(clipMove(DocumentCellTextView(), reframed), 0)
        XCTAssertNotEqual(clipMove(DocumentCellTextView()) { _ = $0.scrollToVisible($0.bounds) }, 0)
    }

    /// A model list on fixture.md with every view reported, the content top
    /// `offset` below the image's top.
    private func listInsideTheImage(at offset: CGFloat, current: Bool) -> ListModel {
        var rows = fixtureRows()
        for index in rows.indices { rows[index].height = rows[index].real }
        var list = ListModel(rows: rows, contentTop: 0, current: current)
        list.contentTop = list.blockTop(image) + offset
        list.anchor = nil
        return list
    }

    /// ⌘+ ⌘+ ⌘− ⌘− with the viewport top inside the image, only its bottom
    /// edge visible. Every zoom re-parses: the image comes back as a 116 pt
    /// placeholder. The reader stays in the image at every step and comes
    /// back to the very same point.
    func testZoomRoundTripKeepsAReaderInsideAnImage() {
        for current in [true, false] {
            var list = listInsideTheImage(at: 600, current: current)
            let start = list.contentTop
            var lostTheImage = false
            for scale: CGFloat in [1.1, 1.25, 1.1, 1] {
                list.install(fixtureRows(scale: scale))
                if list.rowUnderContentTop() != image { lostTheImage = true }
            }
            if current {
                XCTAssertFalse(lostTheImage)
                XCTAssertEqual(list.contentTop, start, accuracy: 0.001)
            } else {
                // The regression: placed 600 pt into a 116 pt placeholder, the
                // image is off screen, never reports, and the reader is left
                // in the blocks after it.
                XCTAssertTrue(lostTheImage)
                XCTAssertGreaterThan(abs(list.contentTop - start), 10)
            }
        }
    }

    // MARK: - Reading column follows the zoom

    /// Reading mode's column is 720 pt at 100 % and scales with the text, in
    /// whole points; the window still caps it. 1.14.4 kept 720 at every zoom:
    /// ~45 characters a line at 200 %.
    func testTheReadingColumnScalesWithTheZoom() {
        typealias Document = BlockLayout.Document
        XCTAssertEqual(Document.readingColumnCap(fontScale: 1), 720)
        XCTAssertEqual(Document.readingColumnCap(fontScale: 2), 1440)
        XCTAssertEqual(Document.readingColumnCap(fontScale: 0.5), 360)
        XCTAssertEqual(Document.readingColumnCap(fontScale: 3), 2160)
        XCTAssertEqual(Document.readingColumnCap(fontScale: 1.1), 792)   // 792.0000000000001
        // 200 %: the full 1440 where the window has room, the window otherwise.
        XCTAssertEqual(Document.columnWidth(inner: 1600 - 64, cap: Document.readingColumnCap(fontScale: 2)), 1440)
        XCTAssertEqual(Document.columnWidth(inner: 1000 - 64, cap: Document.readingColumnCap(fontScale: 2)), 936)
        XCTAssertEqual(Document.columnWidth(inner: 1000 - 64, cap: Document.readingColumnCap(fontScale: 1)), 720)
        XCTAssertEqual(Document.columnWidth(inner: 935.5, cap: nil), 935.5)
        XCTAssertEqual(Document.columnWidth(inner: -10, cap: 720), 0)
    }

    /// A zoom in reading mode re-parses; the parse is measured at the column
    /// the zoom's cap gives — the width the list publishes once the parse is
    /// installed with that cap — so the zoomed text is laid out at the width
    /// its heights were measured at, measured once per zoom.
    func testAZoomInReadingModeMeasuresItsParseAtTheNewColumn() {
        typealias Document = BlockLayout.Document
        let blocks = parse(String(repeating: "A line of prose that wraps in every column it is given. ", count: 12))
        for inner: CGFloat in [1600 - 64, 1000 - 64] {
            for scale: CGFloat in [0.5, 1, 1.5, 2, 3] {
                let column = Document.columnWidth(inner: inner, cap: Document.readingColumnCap(fontScale: scale))
                let width = Document.parseWidth(contentWidth: 720, inner: inner, readingFontScale: scale)
                XCTAssertEqual(width, column, "inner \(inner) × \(scale)")
                XCTAssertEqual(measure(blocks, fontScale: scale, width: width).table.contentWidth, column)
            }
        }
        // The standard layout: the list's width, whatever the zoom.
        XCTAssertEqual(Document.parseWidth(contentWidth: 936, inner: 936, readingFontScale: nil), 936)
        // No layout yet, or the list not wired: nothing to derive from.
        XCTAssertEqual(Document.parseWidth(contentWidth: 0, inner: 1536, readingFontScale: 2), 0)
        XCTAssertEqual(Document.parseWidth(contentWidth: 720, inner: 0, readingFontScale: 2), 720)
    }

    /// ⌘+ ⌘+ ⌘− ⌘− in reading mode with the viewport top inside the image:
    /// every zoom is a style change (the cap) AND a new table, in one
    /// update — the reader comes back to the very same point, as in the
    /// standard layout.
    func testAZoomRoundTripInReadingModeKeepsAReaderInsideAnImage() {
        var rows = fixtureRows(wrap: 2, imageReal: 576)
        for index in rows.indices { rows[index].height = rows[index].real }   // every view reported
        var list = ListModel(rows: rows, contentTop: 0)
        list.inset = 48
        list.contentTop = list.blockTop(image) + 520   // its bottom 56 pt on screen
        let start = list.contentTop
        XCTAssertEqual(list.rowUnderContentTop(), image)
        for scale: CGFloat in [1.1, 1.25, 1.1, 1] {
            list.toggleStyle(inset: 48)
            list.install(fixtureRows(scale: scale, wrap: 2, imageReal: min(655, 576 * scale)))
            XCTAssertEqual(list.rowUnderContentTop(), image, "× \(scale)")
        }
        XCTAssertEqual(list.contentTop, start, accuracy: 0.001)
    }

    /// Reading Mode on and off with the viewport top inside the image (the
    /// debug log: `row 21 + 579.5` on the way in, `row 29 + 0.0` on the way
    /// out). At 720 pt the image is smaller and the short paragraphs wrap.
    func testReadingModeRoundTripKeepsAReaderInsideAnImage() {
        for current in [true, false] {
            var list = listInsideTheImage(at: 603.5, current: current)
            let start = list.contentTop
            list.toggleStyle(inset: 48)
            list.install(fixtureRows(wrap: 2, imageReal: 576))
            if current {
                // Still on the image: its bottom edge in the top inset.
                XCTAssertEqual(list.anchor?.row, image)
                XCTAssertEqual(list.contentTop - list.blockTop(image), 579.5, accuracy: 0.001)
            }
            list.toggleStyle(inset: 24)
            list.install(fixtureRows())
            if current {
                XCTAssertEqual(list.contentTop, start, accuracy: 0.001)
            } else {
                XCTAssertGreaterThan(abs(list.contentTop - start), 10)
            }
        }
    }

    /// A second re-measure before the image had a chance to report (a width
    /// change right after a zoom): the anchor is still the image and its
    /// offset, not the row the placeholder left under the content top.
    func testAnchorInsideAPlaceholderSurvivesAnotherReinstall() {
        var list = listInsideTheImage(at: 550, current: true)
        let start = list.contentTop
        list.install(fixtureRows(), settling: false)
        list.install(fixtureRows(), settling: false)
        list.settle()
        XCTAssertEqual(list.contentTop, start, accuracy: 0.001)
    }

    /// Reading Mode on and off with the content top in the space above a
    /// block: the toggle's 24 pt move crosses into the row above, and the
    /// narrow layout has less space between those two blocks. Sticky anchor
    /// = exact; re-anchoring on the row under the content top drifts.
    func testReadingModeRoundTripWithTheReaderInAGap() {
        let wide: [ListModel.Row] = [.exact(0, 39), .exact(19, 17), .exact(25, 17), .exact(25, 17), .exact(21, 66),
                                     .exact(21, 17), .exact(50, 33), .exact(12, 186), .exact(5, 79)]
        var narrow = wide
        for row in 1...3 { narrow[row].height = 34; narrow[row].real = 34 }
        narrow[5].spacing = 13
        var drifted = false
        for start in stride(from: CGFloat(150), through: 330, by: 7.5) {
            for current in [true, false] {
                var list = ListModel(rows: wide, contentTop: start, current: current)
                list.toggleStyle(inset: 48)
                let block = list.capture().row
                let seen = list.screenY(block)
                list.install(narrow)
                if current {
                    XCTAssertEqual(list.screenY(block), seen, accuracy: 0.001, "entering at \(start)")
                }
                list.toggleStyle(inset: 24)
                list.install(wide)
                if current {
                    XCTAssertEqual(list.contentTop, start, accuracy: 0.001, "round trip from \(start)")
                } else if abs(list.contentTop - start) > 0.5 {
                    drifted = true
                }
            }
        }
        XCTAssertTrue(drifted)
    }

    /// ⌘F "Second part" from the top of the document: the image above the
    /// heading loads while the scroll is in flight, the diagram above it
    /// reports after it landed. The heading ends in the middle (before: at
    /// the bottom of the window, in 1.14.4 as well).
    func testSearchJumpStaysCentredWhileTheBlocksAboveReport() {
        for current in [true, false] {
            var list = ListModel(rows: fixtureRows(), contentTop: 0, current: current)
            list.centerJump(to: secondPart)
            if current {
                XCTAssertEqual(list.offCentre(secondPart), 0, accuracy: 0.001)
            } else {
                XCTAssertGreaterThan(list.offCentre(secondPart), 300)
            }
        }
    }

    func testAnchorIsRelativeToTheBlockNotTheRowEdge() {
        let rect = NSRect(x: 0, y: 1000, width: 500, height: 80)
        // In the gap above the block: negative, and it stays the same distance
        // above the block when the gap itself changes (zoom, new neighbours).
        let offset = RowGeometry.anchorOffset(contentTop: 1010, rowRect: rect, spacingAbove: 30)
        XCTAssertEqual(offset, -20)
        let regapped = NSRect(x: 0, y: 2000, width: 500, height: 95)
        XCTAssertEqual(RowGeometry.contentTop(anchorOffset: offset, rowRect: regapped, spacingAbove: 45), 2025)
    }

    func testAnAnchorPastAnEstimateIsPlacedInsideTheBlock() {
        // 600 pt into an image whose placeholder is 116 pt: on its last point.
        XCTAssertEqual(RowGeometry.anchorPlacement(offset: 600, blockHeight: 116, topInset: 24, heightIsEstimate: true), 115)
        // Still partly visible in the top inset: as is.
        XCTAssertEqual(RowGeometry.anchorPlacement(offset: 130, blockHeight: 116, topInset: 24, heightIsEstimate: true), 130)
        // A measured block keeps the offset (the toggle's 24 pt can pass its end).
        XCTAssertEqual(RowGeometry.anchorPlacement(offset: 600, blockHeight: 116, topInset: 24, heightIsEstimate: false), 600)
        // In the gap above the block.
        XCTAssertEqual(RowGeometry.anchorPlacement(offset: -20, blockHeight: 116, topInset: 24, heightIsEstimate: true), -20)
    }

    // MARK: - Height reports

    func testReportsMoveTheContentTopAroundTheAnchor() {
        // No anchor (the reader scrolled): blocks above the content top, the
        // straddling one included, shift it; blocks in view don't.
        XCTAssertEqual(RowGeometry.reportAction(row: 3, anchorRow: nil, blockTop: 100, contentTop: 500), .shift)
        XCTAssertEqual(RowGeometry.reportAction(row: 3, anchorRow: nil, blockTop: 480, contentTop: 500), .shift)
        XCTAssertEqual(RowGeometry.reportAction(row: 3, anchorRow: nil, blockTop: 500, contentTop: 500), .keep)
        XCTAssertEqual(RowGeometry.reportAction(row: 3, anchorRow: nil, blockTop: 620, contentTop: 500), .keep)
        // An anchor: above it shifts — in view above a jump target too —, the
        // anchored block is placed again, below it nothing.
        XCTAssertEqual(RowGeometry.reportAction(row: 3, anchorRow: 7, blockTop: 620, contentTop: 500), .shift)
        XCTAssertEqual(RowGeometry.reportAction(row: 7, anchorRow: 7, blockTop: 480, contentTop: 500), .placeAnchor)
        XCTAssertEqual(RowGeometry.reportAction(row: 8, anchorRow: 7, blockTop: 480, contentTop: 500), .keep)
    }

    func testTableRowHeightIsSpacingPlusBlock() {
        let measured = measure(parse("# Title\n\nText.\n\n```\ncode\n```"))
        let table = measured.table
        for row in 0..<table.count {
            XCTAssertEqual(table.rowHeight(row), table.heights[row] + table.spacingAbove[row])
        }
        XCTAssertEqual(table.spacing(-1), 0)
        XCTAssertEqual(table.spacing(table.count), 0)
        XCTAssertEqual(table.rowHeight(table.count), 0)
    }

    // MARK: - Print / PDF

    /// H2 of the T3h review: a slice of a table broken between rows names
    /// the rows it draws, with the header band when it starts the table or
    /// repeats it, the rules it holds and the corners it rounds — and its
    /// view is exactly the slice (and its head) tall.
    func testATableSliceNamesItsRows() throws {
        let header: CGFloat = 30, rule: CGFloat = 1, rows: [CGFloat] = [20, 25, 20, 22]
        // Bottoms: 51, 77, 98, 121; cuts (under each rule): 52, 78, 99.
        func view(_ slice: PrintRhythm.TableSlice) -> CGFloat {
            let bands = slice.rows.map { rows[$0] }.reduce(0, +) + CGFloat(slice.rows.count - 1) * rule
            return (slice.showsHeader ? header + rule : 0) + (slice.leadingRule ? rule : 0) + bands
                + (slice.trailingRule ? rule : 0)
        }
        let first = try XCTUnwrap(PrintRhythm.tableSlice(offset: 0, height: 78, head: 0, header: header, rows: rows,
                                                         rule: rule))
        XCTAssertEqual(first, .init(rows: 0..<2, showsHeader: true, leadingRule: false, trailingRule: true,
                                    roundsTop: true, roundsBottom: false))
        XCTAssertEqual(view(first), 78, accuracy: 0.001)
        let middle = try XCTUnwrap(PrintRhythm.tableSlice(offset: 77, height: 22, head: header, header: header,
                                                          rows: rows, rule: rule))
        XCTAssertEqual(middle, .init(rows: 2..<3, showsHeader: true, leadingRule: false, trailingRule: true,
                                     roundsTop: false, roundsBottom: false))
        XCTAssertEqual(view(middle), header + 22, accuracy: 0.001, "head + slice")
        let last = try XCTUnwrap(PrintRhythm.tableSlice(offset: 98, height: 23, head: header, header: header,
                                                        rows: rows, rule: rule))
        XCTAssertEqual(last, .init(rows: 3..<4, showsHeader: true, leadingRule: false, trailingRule: false,
                                   roundsTop: false, roundsBottom: true))
        XCTAssertEqual(view(last), header + 23, accuracy: 0.001)
        let unrepeated = try XCTUnwrap(PrintRhythm.tableSlice(offset: 77, height: 44, head: 0, header: header,
                                                              rows: rows, rule: rule))
        XCTAssertEqual(unrepeated, .init(rows: 2..<4, showsHeader: false, leadingRule: true, trailingRule: false,
                                         roundsTop: false, roundsBottom: true), "a header too tall to repeat")
        XCTAssertEqual(view(unrepeated), 44, accuracy: 0.001)
        let whole = try XCTUnwrap(PrintRhythm.tableSlice(offset: 0, height: 121, head: 0, header: nil,
                                                         rows: [30, 50, 39], rule: rule))
        XCTAssertEqual(whole.rows, 0..<3)
        XCTAssertFalse(whole.showsHeader)
        XCTAssertNil(PrintRhythm.tableSlice(offset: 60, height: 18, head: header, header: header, rows: rows, rule: rule),
                     "a slice that starts inside a row (one taller than a page): drawn clipped, as before")
        XCTAssertNil(PrintRhythm.tableSlice(offset: 0, height: 60, head: 0, header: header, rows: rows, rule: rule),
                     "a slice that ends inside a row")
    }

    /// H4 of the T3h review: with rows of fractional heights a slice ends AT
    /// the cut and the next starts exactly the overlap above it — the rule
    /// under the repeated header is never lost — and every slice is a run of
    /// whole rows (`tableSlice` names it).
    func testFractionalRowsResumeExactlyAtTheirCut() throws {
        // Heights where `offset + (cut - offset)` is not `cut` in floating
        // point (found by search): the table starts low on page 1 (its first
        // slice ends at 53.47), and the old resume lost the rule after the
        // next slice. A cut minus less than its half is not exact.
        let rule: CGFloat = 1, header: CGFloat = 30.1
        let rows = (0..<150).map { 21.37 + CGFloat($0 % 5) * 0.1 }
        let total = header + rule + rows.reduce(0, +) + CGFloat(rows.count - 1) * rule
        let breaks = try XCTUnwrap(PrintRhythm.tableBreaks(header: header, rows: rows, rule: rule, total: total))
        let above = PrintRhythm.Block(height: 624, spacingAbove: 0, keepsWithNext: false)
        let table = PrintRhythm.Block(height: total, spacingAbove: 10, keepsWithNext: false, cuts: breaks.cuts,
                                      cutOverlap: breaks.cutOverlap, repeatedHead: breaks.repeatedHead)
        let slices = PrintRhythm.paginate([above, table], pageHeight: 712).filter { $0.block == 1 }
        XCTAssertGreaterThan(slices.count, 2)
        XCTAssertEqual(slices.first?.page, 0, "the table starts under the block above")
        var covered = 0
        for (index, slice) in slices.enumerated() {
            if index > 0 {
                XCTAssertTrue(breaks.cuts.contains { $0 - rule == slice.offset },
                              "slice \(index) starts exactly the overlap above a cut: \(slice.offset)")
            }
            let named = try XCTUnwrap(PrintRhythm.tableSlice(offset: slice.offset, height: slice.height,
                                                             head: slice.head, header: header, rows: rows, rule: rule),
                                      "slice \(index) is whole rows")
            XCTAssertEqual(named.rows.lowerBound, covered, "every row once, in order")
            covered = named.rows.upperBound
        }
        XCTAssertEqual(covered, rows.count)
    }

    /// A themed export prints a quote as the window draws it (review of
    /// T3b, F2): no box, so it is read by its text, exactly as on screen —
    /// its edges are the screen quote's, a paragraph's plus the quote's
    /// padding. The standard look keeps print's box and its box edge.
    func testAQuoteDrawnAsInTheWindowIsReadByItsTextInPrint() throws {
        let blocks = parse("Text before.\n\n> A quote of one line.\n\nText after.")
        let index = try XCTUnwrap(blocks.firstIndex { if case .blockquote = $0.content { true } else { false } })
        let renderer = MarkdownRenderer(theme: theme)
        let boxed = PrintRhythm.row(for: blocks[index], renderer: renderer, width: 532)
        XCTAssertEqual(boxed.edges, .box(top: 0, bottom: 0), "print's box: its edge")
        let window = PrintRhythm.row(for: blocks[index], renderer: renderer, width: 532, quoteBox: false)
        XCTAssertEqual(window.role, .box)
        let paragraph = PrintRhythm.row(for: parse("A quote of one line.")[0], renderer: renderer, width: 532)
        let pad = BlockLayout.Quote.verticalPadding
        XCTAssertEqual(window.edges.inkAbove, paragraph.edges.inkAbove + pad, accuracy: 0.01)
        XCTAssertEqual(window.edges.inkBelow, paragraph.edges.inkBelow + pad, accuracy: 0.01)
        XCTAssertEqual(window.edges.boxAbove, pad)
        XCTAssertEqual(window.edges.boxBelow, pad)
        // As the screen reads its quote (`BlockHeightMeasurer.boxRhythm`).
        let screen = measure(blocks, width: 532).rhythm[index]
        XCTAssertEqual(window.edges.inkAbove, screen.edges.inkAbove, accuracy: tolerance)
        XCTAssertEqual(window.edges.inkBelow, screen.edges.inkBelow, accuracy: tolerance)
    }

    /// D1 (T3b delta review): a quote drawn as in the window starts its bar
    /// at the x of its list item's text in print — where the item's code
    /// block starts — at levels 1-3; at the margin the window's indent. The
    /// boxed quote (the default export) is not drawn by this rule.
    func testAPrintedQuoteBarStartsAtItsItemsText() throws {
        for level in 1...3 {
            let indent = String(repeating: "   ", count: level - 1)
            var markdown = ""
            for depth in 0..<level {
                markdown += String(repeating: "   ", count: depth) + "- Item at level \(depth + 1)\n\n"
            }
            markdown += "\(indent)   > A quote under the item.\n\n\(indent)   ```\n\(indent)   code\n\(indent)   ```\n"
            let blocks = parse(markdown)
            let quote = try XCTUnwrap(blocks.first { if case .blockquote = $0.content { true } else { false } },
                                      "level \(level)")
            let code = try XCTUnwrap(blocks.first { if case .codeBlock = $0.content { true } else { false } },
                                     "level \(level)")
            XCTAssertGreaterThan(quote.listIndent, 0, "level \(level): the quote belongs to the item")
            let quoteIndent = MarkdownRenderer.printedListIndent(quote.listIndent)
            let bar = quoteIndent + BlockLayout.Quote.printedLeadingInset(printedListIndent: quoteIndent)
            XCTAssertEqual(bar, MarkdownRenderer.printedListIndent(code.listIndent), accuracy: 0.01,
                           "level \(level): the bar at the item's text, where its code starts")
        }
        XCTAssertEqual(BlockLayout.Quote.printedLeadingInset(printedListIndent: 0), BlockLayout.Quote.leadingInset,
                       "at the margin: the window's indent")
    }

    /// The quote's printed indent reaches the view, its body width and the
    /// rhythm row (MarkdownExport.swift is not compiled here: read).
    func testThePrintedQuoteIndentIsTheOneRule() throws {
        let app = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("QuickMD")
        let export = try String(contentsOf: app.appendingPathComponent("MarkdownExport.swift"), encoding: .utf8)
        let rhythm = try String(contentsOf: app.appendingPathComponent("VerticalRhythm.swift"), encoding: .utf8)
        XCTAssertEqual(export.components(separatedBy: "printedLeadingInset(printedListIndent: listIndent)").count - 1, 2,
                       "the view's padding and its body width")
        XCTAssertFalse(export.contains("leadingInset(listInset:"), "never the screen's rule on a printed indent")
        XCTAssertTrue(rhythm.contains("BlockLayout.Quote.printedLeadingInset(\n"), "the rhythm row's width")
        XCTAssertFalse(rhythm.contains("BlockLayout.Quote.leadingInset("), "never the screen's rule in print")
    }

    func testPrintGapsMatchTheScreen() {
        let markdown = """
        ---
        title: Report
        ---
        # Report
        Intro paragraph.

        ## Data
        | a | b |
        |---|---|
        | 1 | 2 |

        Text after the table.
        ```
        code
        ```
        ### Notes
        > A quote.

        $$
        y = x
        $$
        - one
        - two
        """
        let printTheme = MarkdownTheme.exportTheme(for: .light)
        let blocks = MarkdownBlockParser(theme: printTheme, fontScale: 1).parse(markdown)
        let renderer = MarkdownRenderer(colorScheme: .light)
        let printRows = blocks.enumerated().map {
            PrintRhythm.row(for: $0.element, renderer: renderer, width: 532)
        }
        let printSpacing = Spacing.column(printRows, fontScale: 1)
        let screen = BlockHeightMeasurer.measure(blocks: blocks, theme: printTheme, fontScale: 1,
                                                 contentWidth: 532, math: math)
        XCTAssertEqual(printRows.map(\.role), screen.rhythm.map(\.role))
        XCTAssertEqual(printSpacing.first, 0)
        for index in blocks.indices.dropFirst() {
            let expected = expectedTarget(printRows[index - 1].role, printRows[index].role) * 14
            XCTAssertEqual(realizedGap(printRows, printSpacing, index), expected, accuracy: tolerance, "print \(index)")
            XCTAssertEqual(realizedGap(screen.rhythm, screen.table.spacingAbove, index), expected,
                           accuracy: tolerance, "screen \(index)")
        }
    }

    private func printBlocks(_ blocks: [(CGFloat, CGFloat, Bool)]) -> [PrintRhythm.Block] {
        blocks.map { PrintRhythm.Block(height: $0.0, spacingAbove: $0.1, keepsWithNext: $0.2) }
    }
    private func placed(_ slices: [PrintRhythm.Slice]) -> [String] {
        slices.map { "\($0.block)@\($0.page):\(Int($0.y))" + ($0.offset > 0 || $0.height < 0 ? "+\(Int($0.offset))" : "") }
    }

    func testPaginationDropsTheSpaceAtAPageTop() {
        let slices = PrintRhythm.paginate(printBlocks([(100, 0, false), (50, 30, false), (600, 30, false),
                                                       (40, 30, false), (710, 30, false)]),
                                          pageHeight: 700)
        XCTAssertEqual(placed(slices), [
            "0@0:0",
            "1@0:130",
            "2@1:0",          // 180 + 30 + 600 > 700: new page, no space above
            "3@1:630",        // 600 + 30 + 40 = 670 fits
            "4@2:0",          // taller than a page: a page per slice
            "4@3:0+700",
        ])
        XCTAssertEqual(slices.map(\.height), [100, 50, 600, 40, 700, 10])
    }

    /// The page generator paginates block by block (`PrintRhythm.Paginator`,
    /// J of the 1.17 cost review) and draws every page before the one the
    /// last block ended on at once: such a page never changes, whatever
    /// comes after — the heading runs that move (`moveToNewPage`), blocks
    /// taller than a page cut between lines, tables cut between rows under a
    /// repeated header, rows taller than a page. For every prefix of a
    /// thousand mixed blocks (a fixed seed): the slices it made final are
    /// the whole document's, and the whole document's slices are
    /// `paginate`'s.
    func testAPageBeforeTheLastBlocksPageNeverChanges() {
        var seed: UInt64 = 0x9E37_79B9_7F4A_7C15
        func next(_ bound: Int) -> Int {
            seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return Int((seed >> 33) % UInt64(bound))
        }
        let pageHeight: CGFloat = 700
        var blocks: [PrintRhythm.Block] = []
        for _ in 0..<1000 {
            switch next(10) {
            case 0, 1:
                blocks.append(PrintRhythm.Block(height: CGFloat(20 + next(20)), spacingAbove: CGFloat(10 + next(30)),
                                                keepsWithNext: true))
            case 2:
                // Text taller than a page, cut between its lines (some narrow).
                let height = CGFloat(800 + next(1400))
                var block = PrintRhythm.Block(height: height, spacingAbove: CGFloat(next(30)), keepsWithNext: false)
                block.lineCuts = stride(from: CGFloat(17), to: height, by: 17).map {
                    PrintRhythm.LineCut(end: $0, start: $0 + (next(4) == 0 ? 0 : 2), isClean: next(4) != 0)
                }
                blocks.append(block)
            case 3:
                // A table cut between rows, its header repeated; now and then
                // a row taller than a page, cut between its lines.
                let rows = (0..<(5 + next(40))).map { _ in CGFloat(next(12) == 0 ? 900 + next(300) : 20 + next(60)) }
                let head: CGFloat = 30, rule: CGFloat = 1
                let height = PrintRhythm.tableHeight(header: head, rows: rows, rule: rule)
                var block = PrintRhythm.Block(height: height, spacingAbove: CGFloat(next(30)), keepsWithNext: false)
                if let breaks = PrintRhythm.tableBreaks(header: head, rows: rows, rule: rule, total: height) {
                    block.cuts = breaks.cuts
                    block.cutOverlap = breaks.cutOverlap
                    block.repeatedHead = breaks.repeatedHead
                }
                var top = head + rule
                for row in rows {
                    if row > pageHeight {
                        block.lineCuts += stride(from: top + 17, to: top + row, by: 17).map {
                            PrintRhythm.LineCut(end: $0, start: $0 + 1, isClean: next(3) != 0)
                        }
                    }
                    top += row + rule
                }
                block.prefersCleanLineCuts = true
                block.rowContinuationHead = rule + 4
                blocks.append(block)
            default:
                blocks.append(PrintRhythm.Block(height: CGFloat(15 + next(400)), spacingAbove: CGFloat(next(40)),
                                                keepsWithNext: false))
            }
        }
        let whole = PrintRhythm.paginate(blocks, pageHeight: pageHeight)
        var paginator = PrintRhythm.Paginator(pageHeight: pageHeight)
        var checked = 0
        for block in blocks {
            paginator.add(block)
            let final = paginator.slices.filter { $0.page < paginator.page }
            XCTAssertEqual(final, Array(whole.prefix(final.count)), "after block \(paginator.blocks.count - 1)")
            XCTAssertTrue(paginator.slices.dropFirst(final.count).allSatisfy { $0.page == paginator.page })
            checked += final.count
        }
        XCTAssertEqual(paginator.slices, whole)
        XCTAssertGreaterThan(whole.last?.page ?? 0, 300, "hundreds of pages")
        XCTAssertGreaterThan(whole.filter { $0.head > 0 }.count, 20, "continued tables")
        XCTAssertGreaterThan(checked, 100_000)
    }

    /// A heading run that keeps with the next block ends at the page it is
    /// on (`headingRun`: `last.page == page`), and that check keeps a drawn
    /// page final (rev-t8 on J): a block of 300, two headings of 400 and a
    /// block of 400 — the first heading fits under the block on page 0, the
    /// second starts page 1, the block page 2. A run across the page break
    /// would be moved whole: the first heading would leave page 0, which
    /// the one-pass export has already drawn (printed twice), and the block
    /// would land at 820 on a page of 712. After every block: the pages
    /// before the paginator's page are what they were, and no slice leaves
    /// its page.
    func testAHeadingRunNeverReachesBackToADrawnPage() {
        let pageHeight: CGFloat = 712
        let blocks = [PrintRhythm.Block(height: 300, spacingAbove: 0, keepsWithNext: false),
                      PrintRhythm.Block(height: 400, spacingAbove: 10, keepsWithNext: true),
                      PrintRhythm.Block(height: 400, spacingAbove: 10, keepsWithNext: true),
                      PrintRhythm.Block(height: 400, spacingAbove: 10, keepsWithNext: false)]
        var paginator = PrintRhythm.Paginator(pageHeight: pageHeight)
        var drawn: [PrintRhythm.Slice] = []
        for block in blocks {
            paginator.add(block)
            XCTAssertEqual(Array(paginator.slices.prefix(drawn.count)), drawn,
                           "after block \(paginator.blocks.count - 1): a drawn page changed")
            drawn = paginator.slices.filter { $0.page < paginator.page }
            for slice in paginator.slices {
                XCTAssertLessThanOrEqual(slice.y + slice.head + slice.height, pageHeight,
                                         "block \(slice.block) leaves page \(slice.page)")
            }
        }
        XCTAssertEqual(placed(paginator.slices), ["0@0:0", "1@0:310", "2@1:0", "3@2:0"])
        XCTAssertEqual(PrintRhythm.paginate(blocks, pageHeight: pageHeight), paginator.slices)
    }

    /// Orbit.md on Letter: `## Configuration` ended page 1 and its table
    /// started page 2.
    func testAHeadingMovesWithTheBlockThatStartsTheNextPage() {
        let slices = PrintRhythm.paginate(printBlocks([(600, 0, false), (30, 50, true), (79, 20, false)]),
                                          pageHeight: 700)
        XCTAssertEqual(placed(slices), ["0@0:0", "1@1:0", "2@1:50"])
    }

    func testAHeadingChainMovesTogether() {
        let slices = PrintRhythm.paginate(printBlocks([(560, 0, false), (30, 50, true), (25, 15, true),
                                                       (100, 20, false), (17, 25, false)]),
                                          pageHeight: 700)
        XCTAssertEqual(placed(slices), ["0@0:0", "1@1:0", "2@1:45", "3@1:90", "4@1:215"])
    }

    func testAHeadingStaysWhenItCannotShareAPageWithTheNextBlock() {
        // 30 + 20 + 690 > 700: moving the heading would only orphan it on
        // the next page.
        let slices = PrintRhythm.paginate(printBlocks([(600, 0, false), (30, 50, true), (690, 20, false)]),
                                          pageHeight: 700)
        XCTAssertEqual(placed(slices), ["0@0:0", "1@0:650", "2@1:0"])
        // A heading that already starts its page is never moved (no loop).
        let top = PrintRhythm.paginate(printBlocks([(30, 0, true), (690, 20, false), (17, 25, false)]),
                                       pageHeight: 700)
        XCTAssertEqual(placed(top), ["0@0:0", "1@1:0", "2@2:0"])
    }

    func testAHeadingKeepsWithTheFirstSliceOfABlockTallerThanAPage() {
        // Room below the heading: the first slice fills the rest of its page.
        let roomy = PrintRhythm.paginate(printBlocks([(300, 0, false), (30, 50, true), (1500, 20, false)]),
                                         pageHeight: 700)
        XCTAssertEqual(placed(roomy), ["0@0:0", "1@0:350", "2@0:400", "2@1:0+300", "2@2:0+1000"])
        XCTAssertEqual(roomy.map(\.height), [300, 30, 300, 700, 500])
        // No room: the heading moves, the first slice fills the rest of the
        // new page, and every slice is placed exactly once.
        let full = PrintRhythm.paginate(printBlocks([(600, 0, false), (30, 50, true), (1500, 20, false)]),
                                        pageHeight: 700)
        XCTAssertEqual(placed(full), ["0@0:0", "1@1:0", "2@1:50", "2@2:0+650", "2@3:0+1350"])
        XCTAssertEqual(full.filter { $0.block == 2 }.map(\.height).reduce(0, +), 1500)
    }


    /// A block of text taller than a page starts in the room left below
    /// what its page holds (V4): its first slice ends at the last CLEAN line
    /// cut in that room when at least `minimumStartHere` fits — it is cut
    /// anyway, so it starts where the reader is (a heading and one line of
    /// intro left the rest of page 1 empty, the listing starting on page 2).
    /// Less room, no clean cut there, or no line cuts at all: the next page,
    /// as before. Never a page more than starting the next page.
    func testATallBlockOfTextStartsInTheRoomLeft() {
        func text(_ height: CGFloat, spacing: CGFloat = 20, clean: Bool = true) -> PrintRhythm.Block {
            var block = PrintRhythm.Block(height: height, spacingAbove: spacing, keepsWithNext: false)
            block.lineCuts = stride(from: CGFloat(17), to: height, by: 17).map {
                PrintRhythm.LineCut(end: $0, start: $0 + (clean ? 1 : 0), isClean: clean)
            }
            return block
        }
        let intro = PrintRhythm.Block(height: 300, spacingAbove: 0, keepsWithNext: false)
        let here = PrintRhythm.paginate([intro, text(1500)], pageHeight: 700)
        // Room 380 below the intro and its 20: the last clean cut in it is 374.
        XCTAssertEqual(placed(here).prefix(2), ["0@0:0", "1@0:320"])
        XCTAssertEqual(here[1].height, 374)
        XCTAssertEqual(here[2].offset, 375, "the next slice from the cut's start")
        XCTAssertEqual(here.filter { $0.block == 1 }.map(\.page), [0, 1, 2], "three pages, not four")
        // Under 72 pt of room (a 610 block leaves 70): the next page.
        let late = PrintRhythm.paginate([PrintRhythm.Block(height: 610, spacingAbove: 0, keepsWithNext: false),
                                         text(1500)], pageHeight: 700)
        XCTAssertEqual(placed(late).prefix(2), ["0@0:0", "1@1:0"])
        // Room 85: the last clean cut in it, 85, is past 72: it starts there.
        let five = PrintRhythm.paginate([PrintRhythm.Block(height: 598, spacingAbove: 0, keepsWithNext: false),
                                         text(1500, spacing: 17)], pageHeight: 700)
        XCTAssertEqual(placed(five).prefix(2), ["0@0:0", "1@0:615"])
        XCTAssertEqual(five[1].height, 85)
        // Room 80: the last clean cut in it is 68, under 72: the next page.
        let four = PrintRhythm.paginate([PrintRhythm.Block(height: 603, spacingAbove: 0, keepsWithNext: false),
                                         text(1500, spacing: 17)], pageHeight: 700)
        XCTAssertEqual(placed(four).prefix(2), ["0@0:0", "1@1:0"])
        // Only cuts that are not clean (a font whose lines touch): the next page.
        let touching = PrintRhythm.paginate([intro, text(1500, clean: false)], pageHeight: 700)
        XCTAssertEqual(placed(touching).prefix(2), ["0@0:0", "1@1:0"])
        // No line cuts at all (no place to end but the room's end, through a
        // line): the next page.
        let bare = PrintRhythm.paginate([intro, PrintRhythm.Block(height: 1500, spacingAbove: 20, keepsWithNext: false)],
                                        pageHeight: 700)
        XCTAssertEqual(placed(bare).prefix(2), ["0@0:0", "1@1:0"])
        // The page count never grows: every slice after the first as before.
        for height in stride(from: CGFloat(720), through: 3000, by: 97) {
            for introHeight in stride(from: CGFloat(20), through: 680, by: 33) {
                let blocks = [PrintRhythm.Block(height: introHeight, spacingAbove: 0, keepsWithNext: false),
                              text(height)]
                let pages = Set(PrintRhythm.paginate(blocks, pageHeight: 700).map(\.page)).count
                let separate = 1 + Set(PrintRhythm.paginate([text(height)], pageHeight: 700).map(\.page)).count
                XCTAssertLessThanOrEqual(pages, separate, "\(introHeight) + \(height)")
            }
        }
    }

    // MARK: - A table taller than a page breaks between rows (v1.17, T3h)
    //
    // Before 1.17 a table taller than a page was cut at a fixed y like any
    // block: a row was sliced in two, its lower half at the top of the next
    // page with no header. Negative controls (each made by hand once, each
    // fails a test here): slicing at the room's end whatever the cuts →
    // `testATableSliceEndsOnlyUnderARowsRule`; resuming AT the cut (the rule
    // not drawn again) → `testATableSliceEndsOnlyUnderARowsRule`; no head on
    // a continued slice → `testATableSliceEndsOnlyUnderARowsRule`; a table
    // always starting a new page, or starting with less than
    // `minimumFirstSlice` → `testATableStartsBelowWhatItsPageHolds`;
    // the bands not checked against the table →
    // `testTableBreaksAreTheRowBoundariesAndTheHeaderBand`; a head repeated
    // whatever its height → `testAHeaderTakingHalfThePageIsNotRepeated`.

    /// `block@page:y`, `+offset` for a later slice, `^head` for a repeated head.
    private func placedWithHeads(_ slices: [PrintRhythm.Slice]) -> [String] {
        slices.map {
            "\($0.block)@\($0.page):\(Int($0.y))" + ($0.offset > 0 ? "+\(Int($0.offset))" : "")
                + ($0.head > 0 ? "^\(Int($0.head))" : "")
        }
    }

    /// A table block as the generator builds it: by default a header band
    /// 30 high, rows of 20, 20, 50 and 20, rules of 1.
    private func tableBlock(height: CGFloat = 144, spacingAbove: CGFloat = 0, header: CGFloat? = 30,
                            rows: [CGFloat] = [20, 20, 50, 20]) -> PrintRhythm.Block {
        let breaks = PrintRhythm.tableBreaks(header: header, rows: rows, rule: 1, total: height)!
        var block = PrintRhythm.Block(height: height, spacingAbove: spacingAbove, keepsWithNext: false)
        block.cuts = breaks.cuts
        block.cutOverlap = breaks.cutOverlap
        block.repeatedHead = breaks.repeatedHead
        return block
    }

    func testTableBreaksAreTheRowBoundariesAndTheHeaderBand() {
        // header 0..<30, rule, row 31..<51, rule, row 52..<72, rule,
        // row 73..<123, rule, row 124..<144: a cut right under each rule
        // between two rows, none after the last row.
        let grid = PrintRhythm.tableBreaks(header: 30, rows: [20, 20, 50, 20], rule: 1, total: 144)
        XCTAssertEqual(grid?.cuts, [52, 73, 124])
        XCTAssertEqual(grid?.cutOverlap, 1, "the rule closing a page's part opens the next page's")
        XCTAssertEqual(grid?.repeatedHead, 30, "the header band, its rule comes with the next row")
        let headerless = PrintRhythm.tableBreaks(header: nil, rows: [20, 20], rule: 1, total: 41)
        XCTAssertEqual(headerless?.cuts, [21])
        XCTAssertEqual(headerless?.repeatedHead, 0)
        // Within half a point (the measurer's whole points) or not at all.
        XCTAssertNotNil(PrintRhythm.tableBreaks(header: 30, rows: [20, 20, 50, 20], rule: 1, total: 144.4))
        XCTAssertNil(PrintRhythm.tableBreaks(header: 30, rows: [20, 20, 50, 20], rule: 1, total: 150),
                     "bands that do not add up to the table: cut as any block, never at a wrong place")
        XCTAssertNil(PrintRhythm.tableBreaks(header: nil, rows: [20, 20], rule: 1, total: 60))
    }

    func testATableSliceEndsOnlyUnderARowsRule() {
        let slices = PrintRhythm.paginate([tableBlock()], pageHeight: 100)
        // Page 0: header, rows 1 and 2 (the 50 row does not fit), ending
        // under the rule at 73. Page 1: the header again, then from the rule
        // at 72 the 50 row, ending under its rule at 124. Page 2: the header,
        // the rule at 123, the last row.
        XCTAssertEqual(placedWithHeads(slices), ["0@0:0", "0@1:0+72^30", "0@2:0+123^30"])
        XCTAssertEqual(slices.map(\.height), [73, 52, 21])
        for slice in slices.dropLast() {
            XCTAssertTrue([52, 73, 124].contains(slice.offset + slice.height),
                          "a slice ends right under a row's rule, never inside a row")
        }
        XCTAssertEqual(slices.last.map { $0.offset + $0.height }, 144, "the table ends with its last slice")
        for slice in slices { XCTAssertLessThanOrEqual(slice.head + slice.height, 100) }
    }

    func testARowTallerThanAPageIsCutAsAnyBlock() {
        // Rows of 20, 150 and 20, no header: the 150 row cannot end on any
        // page, so it starts a page of its own and is cut where the page ends.
        let block = tableBlock(height: 192, header: nil, rows: [20, 150, 20])
        let slices = PrintRhythm.paginate([block], pageHeight: 100)
        XCTAssertEqual(placedWithHeads(slices), ["0@0:0", "0@1:0+20", "0@2:0+120"])
        XCTAssertEqual(slices.map(\.height), [21, 100, 72])
    }

    func testATableStartsBelowWhatItsPageHolds() {
        // A paragraph of 30, then the table 10 below: room 60, the last cut
        // in it is 52.
        let slices = PrintRhythm.paginate(
            [PrintRhythm.Block(height: 30, spacingAbove: 0, keepsWithNext: false), tableBlock(spacingAbove: 10)],
            pageHeight: 100)
        XCTAssertEqual(placedWithHeads(slices).prefix(2), ["0@0:0", "1@0:40"])
        XCTAssertEqual(slices[1].height, 52)
        // Too little room for the header and a row (or less than
        // `minimumFirstSlice`): the table starts the next page.
        let late = PrintRhythm.paginate(
            [PrintRhythm.Block(height: 60, spacingAbove: 0, keepsWithNext: false), tableBlock(spacingAbove: 10)],
            pageHeight: 100)
        XCTAssertEqual(placedWithHeads(late), ["0@0:0", "1@1:0", "1@2:0+72^30", "1@3:0+123^30"])
        // A header of 10 and a row of 10 end at 22: they would fit, but a
        // first slice that short stays off the page, as after a heading.
        let tiny = PrintRhythm.paginate(
            [PrintRhythm.Block(height: 60, spacingAbove: 0, keepsWithNext: false),
             tableBlock(height: 144, spacingAbove: 10, header: 10, rows: [10, 10, 100, 10])],
            pageHeight: 100)
        XCTAssertEqual(placedWithHeads(tiny).prefix(2), ["0@0:0", "1@1:0"])
        // A block without cut points still starts a page of its own.
        let plain = PrintRhythm.paginate(
            [PrintRhythm.Block(height: 30, spacingAbove: 0, keepsWithNext: false),
             PrintRhythm.Block(height: 144, spacingAbove: 10, keepsWithNext: false)],
            pageHeight: 100)
        XCTAssertEqual(placedWithHeads(plain), ["0@0:0", "1@1:0", "1@2:0+100"])
    }

    func testAHeadingKeepsWithATablesFirstRows() {
        // Room below the heading for the header and two rows: they stay.
        let roomy = PrintRhythm.paginate(
            [PrintRhythm.Block(height: 10, spacingAbove: 0, keepsWithNext: false),
             PrintRhythm.Block(height: 10, spacingAbove: 5, keepsWithNext: true), tableBlock(spacingAbove: 5)],
            pageHeight: 100)
        XCTAssertEqual(placedWithHeads(roomy).prefix(3), ["0@0:0", "1@0:15", "2@0:30"])
        XCTAssertEqual(roomy[2].height, 52)
        // No cut point fits below the heading: the heading moves with the table.
        let full = PrintRhythm.paginate(
            [PrintRhythm.Block(height: 50, spacingAbove: 0, keepsWithNext: false),
             PrintRhythm.Block(height: 10, spacingAbove: 5, keepsWithNext: true), tableBlock(spacingAbove: 5)],
            pageHeight: 100)
        XCTAssertEqual(placedWithHeads(full).prefix(3), ["0@0:0", "1@1:0", "2@1:15"])
    }

    /// F of the rev-t8 review: a row is taller than a page exactly when a
    /// page that continues its table cannot hold it under the repeated
    /// header with the rule above it and the one under it — the room
    /// `paginate` gives it: a row of that height prints whole on one page
    /// with its closing rule; half a point more and it is cut between its
    /// lines (before, a row up to a rule taller got no line cuts and its
    /// page ended at the room's end, through the rule under it).
    func testARowIsTallerThanAPageWhenAContinuedPageCannotHoldIt() throws {
        let page: CGFloat = 712, header: CGFloat = 30, rule: CGFloat = 1
        let room = page - header - 2 * rule
        XCTAssertEqual(PrintRhythm.rowsTallerThanAPage(rows: [100, room, room + 0.5, page], head: header, rule: rule,
                                                       pageHeight: page), [2, 3])
        // A head that would take half the page is not repeated: more room
        // (for every row but the first: L, below).
        XCTAssertEqual(PrintRhythm.rowsTallerThanAPage(rows: [100, page - 2 * rule, page - 1], head: page / 2,
                                                       rule: rule, pageHeight: page), [2])
        for (rowHeight, fits) in [(room, true), (room + 0.5, false)] {
            let rows: [CGFloat] = [300, 300, rowHeight, 100]
            let total = PrintRhythm.tableHeight(header: header, rows: rows, rule: rule)
            let breaks = try XCTUnwrap(PrintRhythm.tableBreaks(header: header, rows: rows, rule: rule, total: total))
            var block = PrintRhythm.Block(height: total, spacingAbove: 0, keepsWithNext: false)
            block.cuts = breaks.cuts
            block.cutOverlap = breaks.cutOverlap
            block.repeatedHead = breaks.repeatedHead
            let rowTop = header + rule + 300 + rule + 300 + rule
            let whole = PrintRhythm.paginate([block], pageHeight: page).contains {
                $0.offset <= rowTop - rule + 0.001 && $0.offset + $0.height >= rowTop + rowHeight + rule - 0.001
            }
            XCTAssertEqual(whole, fits, "a row \(rowHeight) tall: whole on a page, its rules too")
            XCTAssertEqual(PrintRhythm.rowsTallerThanAPage(rows: rows, head: header, rule: rule, pageHeight: page)
                .contains(2), !fits, "a row \(rowHeight) tall: taller than a page")
        }
    }

    /// L of the rev-t8 delta review: the first row always sits under the
    /// whole header band — repeated or not — so it is taller than a page
    /// when taller than the page less that band and two rules, even under a
    /// header of half a page, which is not repeated (measured against the
    /// whole page, its page ended through its lines); a later row there has
    /// the whole page. Paginate agrees: a first row of exactly that room
    /// prints whole on the first page.
    func testTheFirstRowIsTallerThanAPageUnderTheWholeHeader() throws {
        let page: CGFloat = 712, rule: CGFloat = 1, header: CGFloat = 607
        let firstRoom = page - header - 2 * rule
        XCTAssertEqual(PrintRhythm.rowsTallerThanAPage(rows: [firstRoom, 300], head: header, rule: rule,
                                                       pageHeight: page), [])
        XCTAssertEqual(PrintRhythm.rowsTallerThanAPage(rows: [firstRoom + 0.5, 300], head: header, rule: rule,
                                                       pageHeight: page), [0])
        XCTAssertEqual(PrintRhythm.rowsTallerThanAPage(rows: [50, page - 2 * rule], head: header, rule: rule,
                                                       pageHeight: page), [], "a later row: the whole page")
        let rows: [CGFloat] = [firstRoom] + Array(repeating: 20, count: 40)
        let total = PrintRhythm.tableHeight(header: header, rows: rows, rule: rule)
        let breaks = try XCTUnwrap(PrintRhythm.tableBreaks(header: header, rows: rows, rule: rule, total: total))
        var block = PrintRhythm.Block(height: total, spacingAbove: 0, keepsWithNext: false)
        block.cuts = breaks.cuts
        block.cutOverlap = breaks.cutOverlap
        block.repeatedHead = breaks.repeatedHead
        let first = try XCTUnwrap(PrintRhythm.paginate([block], pageHeight: page).first)
        XCTAssertEqual(first.offset + first.height, header + rule + firstRoom + rule, accuracy: 0.001,
                       "the first page ends at the first row's cut")
    }

    /// G of the rev-t8 review: a slice that starts inside a row (between
    /// two of its lines) is drawn under the header, the rule under it and
    /// the row's air (`rowContinuationHead`), its room that much shorter; a
    /// slice that starts at a row cut under the header alone, as before. The
    /// header drawn above a continued row carries that air.
    func testAPageThatContinuesARowHasTheRuleAndTheAirUnderItsHeader() throws {
        let header: CGFloat = 30, rule: CGFloat = 1, rows: [CGFloat] = [20, 1500] + Array(repeating: 20, count: 60)
        let total = PrintRhythm.tableHeight(header: header, rows: rows, rule: rule)
        let breaks = try XCTUnwrap(PrintRhythm.tableBreaks(header: header, rows: rows, rule: rule, total: total))
        var block = PrintRhythm.Block(height: total, spacingAbove: 0, keepsWithNext: false)
        block.cuts = breaks.cuts
        block.cutOverlap = breaks.cutOverlap
        block.repeatedHead = breaks.repeatedHead
        let tallTop = header + rule + 20 + rule
        block.lineCuts = stride(from: tallTop + 21, to: tallTop + 1500, by: 17).map {
            PrintRhythm.LineCut(end: $0, start: $0 + 1.5, isClean: true)
        }
        block.rowContinuationHead = rule + 4
        let slices = PrintRhythm.paginate([block], pageHeight: 700)
        let continued = slices.dropFirst()
        XCTAssertGreaterThan(continued.count, 2)
        var inside = 0, atRowCut = 0
        for slice in continued {
            let startsAtRowCut = breaks.cuts.contains { abs($0 - rule - slice.offset) <= 0.001 }
            XCTAssertEqual(slice.head, startsAtRowCut ? header : header + rule + 4, "slice at \(slice.offset)")
            XCTAssertLessThanOrEqual(slice.head + slice.height, 700, "its room")
            let drawn = try XCTUnwrap(PrintRhythm.rowSlice(offset: slice.offset, height: slice.height, head: slice.head,
                                                           header: header, rows: rows, rule: rule))
            XCTAssertEqual(drawn.header?.air, startsAtRowCut ? 0 : 4, "slice at \(slice.offset)")
            if startsAtRowCut { atRowCut += 1 } else { inside += 1 }
        }
        XCTAssertGreaterThan(inside, 0)
        XCTAssertGreaterThan(atRowCut, 0, "the row after the tall one starts at its row cut")
    }

    /// K's bound, a RECORDED LIMIT (rev-t8's leftover, the lead's decision
    /// 2026-11-29): a table's row cut between its lines ends a page at the
    /// last CLEAN line cut within `minimumStartHere` of the room's end
    /// (`prefersCleanLineCuts`), so a row of 19 pages whose clean cuts come
    /// every 2nd, 4th or 5th line takes 21-22 pages where the last cut that
    /// fits would take 20 — each page ending up to 72 pt higher. Never
    /// paginated twice to win them back: a clean cut is worth at most 72 pt
    /// of a page, a row up to 6 000 pt loses nothing, no real document
    /// does. Pinned so that it stays a bound (the reviewer's input: header
    /// 30, rows 20 / tall / 20, a line cut every 17 pt): no page of the row
    /// ends more than `minimumStartHere` above the last line cut that fits
    /// its room, and the pages are at most the last cut's count x page /
    /// (page - `minimumStartHere`), rounded up. Clean cuts every 6th and 8th
    /// line (102 and 136 pt apart, more than the 72) keep a loosened limit
    /// from passing; there only the pages that continue the row are K's —
    /// the row's first page is V4's (`tallRowStart`: it runs into the row
    /// to its last clean cut, or ends at the row cut), and with clean cuts
    /// 136 pt apart it ends 102 pt above the last cut (596 against 698),
    /// where it ended at the row cut (52) before V4.
    func testACleanCutCostsARowsPageAtMostMinimumStartHere() throws {
        let pageHeight: CGFloat = 712, header: CGFloat = 30, rule: CGFloat = 1
        var outcomes: [String] = []
        for every in [2, 3, 4, 5, 6, 8] {
            for tall: CGFloat in [3000, 6000, 13000] {
                let rows: [CGFloat] = [20, tall, 20]
                let total = PrintRhythm.tableHeight(header: header, rows: rows, rule: rule)
                let breaks = try XCTUnwrap(PrintRhythm.tableBreaks(header: header, rows: rows, rule: rule, total: total))
                var block = PrintRhythm.Block(height: total, spacingAbove: 0, keepsWithNext: false)
                block.cuts = breaks.cuts
                block.cutOverlap = breaks.cutOverlap
                block.repeatedHead = breaks.repeatedHead
                block.prefersCleanLineCuts = true
                block.rowContinuationHead = rule + 4
                let top = header + rule + 20 + rule
                block.lineCuts = stride(from: top + 17, to: top + tall - 4, by: 17).enumerated().map {
                    PrintRhythm.LineCut(end: $0.element, start: $0.element, isClean: ($0.offset + 1) % every == 0)
                }
                var lastCut = block
                lastCut.prefersCleanLineCuts = false
                let slices = PrintRhythm.paginate([block], pageHeight: pageHeight)
                let pages = (slices.last?.page ?? 0) + 1
                let lastCutPages = (PrintRhythm.paginate([lastCut], pageHeight: pageHeight).last?.page ?? 0) + 1
                let label = "clean every \(every), row \(Int(tall)) pt"
                XCTAssertLessThanOrEqual(pages, Int((CGFloat(lastCutPages) * pageHeight
                                                     / (pageHeight - PrintRhythm.minimumStartHere)).rounded(.up)), label)
                var ends = 0
                for slice in slices {
                    let end = slice.offset + slice.height
                    guard block.lineCuts.contains(where: { abs($0.end - end) <= 0.001 }),
                          every <= 5 || slice.offset > 0 else { continue }
                    let room = pageHeight - slice.y - slice.head
                    let fits = try XCTUnwrap(block.lineCuts.last { $0.end > slice.offset && $0.end <= slice.offset + room })
                    XCTAssertLessThanOrEqual(fits.end - end, PrintRhythm.minimumStartHere,
                                             "\(label): the page \(slice.page) ends at \(end), the last cut fits at \(fits.end)")
                    ends += 1
                }
                XCTAssertGreaterThanOrEqual(ends, lastCutPages - 2, "\(label): the row's pages end at its line cuts")
                outcomes.append("\(every)/\(Int(tall)): \(pages) vs \(lastCutPages)")
            }
        }
        // The limit itself, as recorded: rows up to 6 000 pt lose nothing,
        // the 19-page row 1-2 pages with clean cuts every 2nd, 4th or 5th line.
        XCTAssertEqual(outcomes, ["2/3000: 5 vs 5", "2/6000: 10 vs 10", "2/13000: 21 vs 20",
                                  "3/3000: 5 vs 5", "3/6000: 10 vs 10", "3/13000: 20 vs 20",
                                  "4/3000: 5 vs 5", "4/6000: 10 vs 10", "4/13000: 22 vs 20",
                                  "5/3000: 5 vs 5", "5/6000: 10 vs 10", "5/13000: 21 vs 20",
                                  "6/3000: 5 vs 5", "6/6000: 10 vs 10", "6/13000: 22 vs 20",
                                  "8/3000: 5 vs 5", "8/6000: 10 vs 10", "8/13000: 21 vs 20"])
    }

    /// V4 for rows: a row taller than a page starts in the room left below
    /// the rows before it, when a clean line cut at least
    /// `minimumStartHere` into it fits — no page holds only the header and a
    /// short row above an empty foot. Less of it, or no clean cut: the slice
    /// ends at the row cut, as before. A tall first row starts with its
    /// header below what the page holds. Never a page more.
    func testARowTallerThanAPageStartsInTheRoomLeft() {
        // Header 30, rows 20, 20, 300, 20 (cuts 52, 73, 374); the tall row
        // 73..<373 has clean line cuts every 17 pt.
        func table(clean: Bool = true, rows: [CGFloat] = [20, 20, 300, 20], spacing: CGFloat = 0) -> PrintRhythm.Block {
            let height = 30 + 1 + rows.reduce(0, +) + CGFloat(rows.count - 1)
            var block = tableBlock(height: height, spacingAbove: spacing, rows: rows)
            let top = block.cuts.last { $0 < 100 } ?? 31
            block.lineCuts = stride(from: top + 17, to: top + rows.max()! - 1, by: 17).map {
                PrintRhythm.LineCut(end: $0, start: $0, isClean: clean)
            }
            return block
        }
        let here = PrintRhythm.paginate([table()], pageHeight: 200)
        // Page 0: header, rows 1 and 2, and 119 of the tall row (the last
        // clean cut up to 200): not the header and two rows over 127 empty.
        XCTAssertEqual(here.first?.height, 192)
        XCTAssertEqual(placedWithHeads(here).prefix(2), ["0@0:0", "0@1:0+192^30"])
        // Less than 72 of the row fits (room 140: 67): the row cut, as before.
        let short = PrintRhythm.paginate([table()], pageHeight: 140)
        XCTAssertEqual(short.first?.height, 73)
        // No clean cut in the row: the row cut.
        XCTAssertEqual(PrintRhythm.paginate([table(clean: false)], pageHeight: 200).first?.height, 73)
        // A tall first row: header and row start below a paragraph (room
        // 170 of 200), where before the table moved to the next page.
        let first = PrintRhythm.paginate([PrintRhythm.Block(height: 30, spacingAbove: 0, keepsWithNext: false),
                                          table(rows: [300, 20, 20], spacing: 0)], pageHeight: 200)
        XCTAssertEqual(placedWithHeads(first).prefix(2), ["0@0:0", "1@0:30"])
        XCTAssertGreaterThanOrEqual(first[1].height - 31, 72)
        // The page count never grows, swept over rooms and row heights (line
        // cuts only in a row taller than a page's room, as the generator
        // reads them; before: the same cuts, none clean — the row cut first).
        for page in stride(from: CGFloat(150), through: 400, by: 13) {
            for tall in stride(from: CGFloat(160), through: 900, by: 37) {
                let rows: [CGFloat] = [20, 20, tall, 20, 20]
                var now = table(rows: rows), before = table(clean: false, rows: rows)
                if tall <= page - 31 {
                    now.lineCuts = []
                    before.lineCuts = []
                }
                let pages = Set(PrintRhythm.paginate([now], pageHeight: page).map(\.page)).count
                let old = Set(PrintRhythm.paginate([before], pageHeight: page).map(\.page)).count
                XCTAssertLessThanOrEqual(pages, old, "page \(page), row \(tall)")
            }
        }
    }

    func testAHeaderTakingHalfThePageIsNotRepeated() {
        // A 60 header on a 100 page: repeating it would leave rows 40 at most.
        let block = tableBlock(height: 174, header: 60, rows: [20, 20, 50, 20])
        let slices = PrintRhythm.paginate([block], pageHeight: 100)
        XCTAssertTrue(slices.allSatisfy { $0.head == 0 })
        XCTAssertEqual(slices.last.map { $0.offset + $0.height }, 174)
    }

    // MARK: A printed segment's clip (P2, P4)

    /// Ink in a grey bitmap: the bounds, in points, of the pixels darker
    /// than mid grey (a glyph's body, not its antialiased edge), read from
    /// the raw bytes (`colorAt` and a colour conversion per pixel made the
    /// test take 59 s; P4 of the rev-t9 review). The bitmap's first row is
    /// the top; `origin` is the point its top left pixel stands for.
    private static func ink(in bitmap: CGContext, scale: CGFloat, origin: CGPoint) -> CGRect? {
        guard let data = bitmap.data?.assumingMemoryBound(to: UInt8.self) else { return nil }
        var top: Int?, bottom = 0, left = Int.max, right = 0
        let width = bitmap.width, words = width / 8
        for row in 0..<bitmap.height {
            let line = data + row * bitmap.bytesPerRow
            // Eight pixels at a time: a byte under 128 has its top bit clear
            // (the test runs unoptimized). Only the row's own bytes: the
            // padding after them is not the picture.
            var inked = false
            UnsafeRawPointer(line).withMemoryRebound(to: UInt64.self, capacity: words) { word in
                for index in 0..<words where word[index] & 0x8080_8080_8080_8080 != 0x8080_8080_8080_8080 {
                    inked = true
                    break
                }
            }
            if !inked { inked = (words * 8..<width).contains { line[$0] < 128 } }
            guard inked, let first = (0..<width).first(where: { line[$0] < 128 }),
                  let last = (0..<width).last(where: { line[$0] < 128 }) else { continue }
            if top == nil { top = row }
            bottom = row
            left = min(left, first)
            right = max(right, last)
        }
        guard let top else { return nil }
        return CGRect(x: origin.x + CGFloat(left) / scale, y: origin.y + CGFloat(top) / scale,
                      width: CGFloat(right - left + 1) / scale, height: CGFloat(bottom - top + 1) / scale)
    }

    /// A white grey bitmap of `size` points at `scale`.
    private static func greyBitmap(_ size: CGSize, scale: CGFloat) -> CGContext {
        let width = Int((size.width * scale).rounded(.up)), height = Int((size.height * scale).rounded(.up))
        let bitmap = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                               space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue)!
        bitmap.setFillColor(gray: 1, alpha: 1)
        bitmap.fill(CGRect(x: 0, y: 0, width: width, height: height))
        bitmap.scaleBy(x: scale, y: scale)
        return bitmap
    }

    /// What Print and Export draw for one segment (`PrintRhythm.drawSegment`
    /// on a US Letter page, 40 pt margins, the 532 pt column): `view`
    /// placed `yOffset` below the top margin, showing `slice` of it (nil:
    /// the whole view). Rasterized at `scale` in ONE band of the page — its
    /// full width, `band` pt above and below the segment — not the page.
    /// `segment`: where the segment stands; `ink`: what it drew; both in
    /// page points from the page's top left.
    @MainActor
    private static func printedSegment<V: View>(_ view: V, inkMayLeaveFrame: Bool, yOffset: CGFloat = 100,
                                                slice: (offset: CGFloat, height: CGFloat)? = nil,
                                                scale: CGFloat = 2, band: CGFloat = 40)
        -> (segment: CGRect, ink: CGRect?)? {
        var result: (segment: CGRect, ink: CGRect?)?
        ImageRenderer(content: view).render { size, renderInContext in
            let sliceHeight = slice?.height ?? size.height
            let segment = CGRect(x: 40, y: 40 + yOffset, width: 532, height: sliceHeight)
            let bitmap = greyBitmap(CGSize(width: 612, height: sliceHeight + 2 * band), scale: scale)
            // The bitmap's top row is `band` above the segment (PDF space:
            // origin at the page's bottom left).
            let top = segment.minY - band
            let bottomInPDF = 792 - top - CGFloat(bitmap.height) / scale
            bitmap.translateBy(x: 0, y: -bottomInPDF)
            PrintRhythm.drawSegment(in: bitmap, pageHeight: 792, margin: 40, contentWidth: 532, yOffset: yOffset,
                                    viewHeight: size.height, sliceOffset: slice?.offset ?? 0,
                                    sliceHeight: sliceHeight, inkMayLeaveFrame: inkMayLeaveFrame) {
                renderInContext($0)
            }
            result = (segment, ink(in: bitmap, scale: scale, origin: CGPoint(x: 0, y: top)))
        }
        return result
    }

    /// `title` as the screen draws a heading (its AppKit attributes, one
    /// text layout), with room all round, at `scale`: its ink.
    private static func screenInk(_ title: AttributedString, scale: CGFloat) -> CGRect? {
        guard let text = try? NSAttributedString(title, including: \.appKit) else { return nil }
        let bitmap = greyBitmap(CGSize(width: 572, height: 120), scale: scale)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: bitmap, flipped: false)
        text.draw(with: NSRect(x: 20, y: 30, width: 532, height: 60), options: [.usesLineFragmentOrigin])
        NSGraphicsContext.restoreGraphicsState()
        return ink(in: bitmap, scale: scale, origin: .zero)
    }

    /// P2 of the T3f review (in 1.16 too): print drew each block clipped to
    /// its frame, and SwiftUI `Text` gives some fonts a line shorter than
    /// their glyphs, so a printed heading lost the bottom of its g and y (and
    /// the top of an accent over a capital). The ink of a printed H1 —
    /// accent, x-height, descenders — is the screen's at the same size, for
    /// the system font and the Settings fonts this Mac has (a font that is
    /// not installed is skipped: whether one reaches outside its line is the
    /// OS's business, so the case is exercised by
    /// `testThePrintClipFreesBareTextAndKeepsEverythingElseInItsFrame`).
    @MainActor
    func testAPrintedHeadingKeepsEveryGlyphOfItsFont() {
        let scale: CGFloat = 4
        let installed = Set(NSFontManager.shared.availableFontFamilies)
        for family in [nil, "Hiragino Sans", "Georgia"] as [String?] {
            if let family, !installed.contains(family) { continue }
            // The export theme with that Settings body font (`exportTheme`).
            let theme = MarkdownTheme.cached(for: .light).resolvingFonts(defaults: DocumentFonts(body: family, code: nil))
            let title = MarkdownRenderer(theme: theme).renderHeader("Ågyp", level: 1)
            let block = MarkdownBlockParser(theme: theme, fontScale: 1).parse("# Ågyp\n")[0]
            // As `MarkdownPrintableBlockView` prints a heading, in the column.
            let view = Text(title).foregroundColor(.black)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.white)
                .frame(width: 532)
                .fixedSize(horizontal: false, vertical: true)
            guard let screen = Self.screenInk(title, scale: scale),
                  let printed = Self.printedSegment(view, inkMayLeaveFrame: PrintRhythm.inkMayLeaveFrame(block),
                                                    scale: scale, band: 20)?.ink else {
                return XCTFail("\(family ?? "system"): nothing drawn")
            }
            XCTAssertEqual(printed.height, screen.height, accuracy: 1 / scale,
                           "\(family ?? "system"): the printed heading's ink rows are the screen's")
        }
    }

    /// How far bare text's printed ink may reach above and below its frame:
    /// the rule of P3 of the rev-t9 review, pinned as a number (real fonts
    /// need at most 6 pt: Hiragino's Å over an H1).
    private static let inkAllowance: CGFloat = 8

    /// The print clip by itself, with a synthetic view whose ink is exact: a
    /// black bar 600 × 100 pt in a 532 × 20 frame — 34 pt past the column on
    /// each side, 40 pt past the frame above and below (P4 of the rev-t9
    /// review; the control no longer rests on a font this OS happens to draw
    /// past its line). Per kind of block:
    /// - bare text printed whole — heading, paragraph, list item, rule — is freed
    ///   above and below its frame by the allowance (P3) and no further,
    ///   never past the column (`inkMayLeaveFrame`);
    /// - a box (code, quote, alert, table, front matter, formula, picture)
    ///   keeps its frame;
    /// - a slice of bare text keeps its slice: that cut is the page break.
    @MainActor
    func testThePrintClipFreesBareTextAndKeepsEverythingElseInItsFrame() {
        let bar = Color.black.frame(width: 600, height: 100).frame(width: 532, height: 20)
        let column: ClosedRange<CGFloat> = 40...572
        func check(_ name: String, _ markdown: String, freed: Bool, yOffset: CGFloat = 100,
                   slice: (offset: CGFloat, height: CGFloat)? = nil) {
            guard let block = MarkdownBlockParser(colorScheme: .light).parse(markdown).first else {
                return XCTFail("\(name): no block")
            }
            XCTAssertEqual(PrintRhythm.inkMayLeaveFrame(block), freed, name)
            guard let printed = Self.printedSegment(bar, inkMayLeaveFrame: PrintRhythm.inkMayLeaveFrame(block),
                                                    yOffset: yOffset, slice: slice),
                  let ink = printed.ink else { return XCTFail("\(name): nothing drawn") }
            let segment = printed.segment
            // In x: the column, always.
            XCTAssertEqual(ink.minX, column.lowerBound, accuracy: 0.5, "\(name): left edge")
            XCTAssertEqual(ink.maxX, column.upperBound, accuracy: 0.5, "\(name): right edge")
            if freed && slice == nil {
                // Freed, and only as far as the allowance (P3): the bar goes on 40 pt.
                XCTAssertEqual(ink.minY, segment.minY - Self.inkAllowance, accuracy: 0.5, "\(name): freed above its frame")
                XCTAssertEqual(ink.maxY, segment.maxY + Self.inkAllowance, accuracy: 0.5, "\(name): freed below its frame")
            } else {
                XCTAssertEqual(ink.minY, segment.minY, accuracy: 0.5, "\(name): top at the frame")
                XCTAssertEqual(ink.maxY, segment.maxY, accuracy: 0.5, "\(name): bottom at the frame")
            }
        }
        check("heading", "# Title", freed: true)
        check("paragraph", "A paragraph.", freed: true)
        check("list item", "- an item", freed: true)
        check("code", "```swift\nlet x = 1\n```", freed: false)
        check("quote", "> A quote.", freed: false)
        check("alert", "> [!NOTE]\n> A note.", freed: false)
        check("table", "| a |\n|---|\n| 1 |", freed: false)
        check("front matter", "---\ntitle: Report\n---\n", freed: false)
        check("formula", "$$\nx^2\n$$", freed: false)
        check("picture", "![alt](a.png)", freed: false)
        check("rule", "***", freed: true)
        // First on a page and last on a page: the allowance reaches into the
        // margins (the lead's reading (b) of P3): an accent over a capital at
        // a page's top and a descender on its last line keep their ink. At
        // the foot the lowest ink is the column's bottom + 8 = 32 pt above
        // the page's edge; the page number (feat/pdf-outline-pages) sits
        // lower, centred in the 40 pt margin.
        check("heading first on a page", "# Title", freed: true, yOffset: 0)
        check("paragraph last on a page", "A paragraph.", freed: true, yOffset: 712 - 20)
        // Never past the page's edges, even with a margin narrower than the
        // allowance (PDF space: origin at the page's bottom left).
        func clip(yOffset: CGFloat) -> CGRect {
            PrintRhythm.segmentClip(pageHeight: 100, margin: 4, contentWidth: 92, yOffset: yOffset, viewHeight: 20,
                                    sliceOffset: 0, sliceHeight: 20, inkMayLeaveFrame: true)
        }
        XCTAssertEqual(clip(yOffset: 0), CGRect(x: 4, y: 68, width: 92, height: 32), "at the page's top edge")
        XCTAssertEqual(clip(yOffset: 72), CGRect(x: 4, y: 0, width: 92, height: 32), "at the page's bottom edge")
        // A paragraph taller than a page prints in slices: each keeps its own.
        check("paragraph slice", "A paragraph.", freed: true, slice: (offset: 4, height: 12))
        check("paragraph first slice", "A paragraph.", freed: true, slice: (offset: 0, height: 12))
    }

    /// P3 of the rev-t9 review: bare text printed whole was clipped to the
    /// PAGE, so stacked combining marks printed up to the page's edge, over
    /// the block above, over a table's header, and at a page's foot into the
    /// margin where page numbers go. Its clip is its frame and 8 pt above
    /// and below (`PrintRhythm.textInkAllowance`; the column in x): a
    /// paragraph of stacked marks, printed as Export prints it, draws no ink
    /// further out — in the middle of a page, at the top of its column and
    /// at its foot — while every glyph of a real font still prints
    /// (`testAPrintedHeadingKeepsEveryGlyphOfItsFont`; the exact cut:
    /// `testThePrintClipFreesBareTextAndKeepsEverythingElseInItsFrame`).
    @MainActor
    func testStackedMarksPrintNoFurtherThanTheInkAllowance() {
        let above = (0x300...0x314).compactMap(Unicode.Scalar.init)
        let below = (0x316...0x333).compactMap(Unicode.Scalar.init)
        let stacked = "Z" + String(String.UnicodeScalarView(above + below))
        let block = MarkdownBlockParser(colorScheme: .light).parse("Text \(stacked) and \(stacked) text.")[0]
        guard case .text(let paragraph) = block.content else { return XCTFail("no paragraph") }
        XCTAssertTrue(PrintRhythm.inkMayLeaveFrame(block))
        // As `MarkdownPrintableBlockView` prints a paragraph without a
        // formula (`PrintableMath.text`: its Text), in the column.
        let view = Text(paragraph).foregroundColor(.black)
            .frame(maxWidth: .infinity, alignment: .leading)
            .frame(width: 532)
            .fixedSize(horizontal: false, vertical: true)
        guard let middle = Self.printedSegment(view, inkMayLeaveFrame: true, yOffset: 300, band: 120) else {
            return XCTFail("nothing drawn")
        }
        // The top of the column, the middle of the page, the column's foot.
        for yOffset in [0, 300, 712 - middle.segment.height] {
            guard let printed = Self.printedSegment(view, inkMayLeaveFrame: true, yOffset: yOffset, band: 120),
                  let ink = printed.ink else { return XCTFail("\(yOffset): nothing drawn") }
            XCTAssertGreaterThanOrEqual(ink.minY, printed.segment.minY - Self.inkAllowance - 0.5, "\(yOffset): above")
            XCTAssertLessThanOrEqual(ink.maxY, printed.segment.maxY + Self.inkAllowance + 0.5, "\(yOffset): below")
        }
    }

    /// The lead's pin (2) for P3: a Polish H1 first on a page keeps the ink
    /// of its accents above the top margin's line — the clip reaches into
    /// the margin (frame + `PrintRhythm.textInkAllowance`), it does not stop
    /// at the content area. Its printed ink is the screen's, for the system
    /// font and each Settings font this Mac has (one that is not installed
    /// is skipped; the exact cut at a page's top, font-free:
    /// `testThePrintClipFreesBareTextAndKeepsEverythingElseInItsFrame`).
    @MainActor
    func testAPolishHeadingFirstOnAPageKeepsItsAccents() {
        let scale: CGFloat = 4
        let installed = Set(NSFontManager.shared.availableFontFamilies)
        for family in [nil, "Hiragino Sans", "Georgia"] as [String?] {
            if let family, !installed.contains(family) { continue }
            let theme = MarkdownTheme.cached(for: .light).resolvingFonts(defaults: DocumentFonts(body: family, code: nil))
            let title = MarkdownRenderer(theme: theme).renderHeader("ŻŚĆ", level: 1)
            let view = Text(title).foregroundColor(.black)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.white)
                .frame(width: 532)
                .fixedSize(horizontal: false, vertical: true)
            guard let screen = Self.screenInk(title, scale: scale),
                  let printed = Self.printedSegment(view, inkMayLeaveFrame: true, yOffset: 0, scale: scale, band: 20),
                  let ink = printed.ink else {
                return XCTFail("\(family ?? "system"): nothing drawn")
            }
            XCTAssertEqual(ink.height, screen.height, accuracy: 1 / scale,
                           "\(family ?? "system"): the heading's accents print whole at the top of a page")
        }
    }
}

// MARK: - Body spacing (Settings ▸ Fonts ▸ Spacing, #67, D37)

/// The spacing setting: Compact (the default) draws every string exactly as
/// before the setting; Comfortable gives every line of BODY text 1.4 × its
/// size and 0.25 × the body size between list items (`BodySpacing`,
/// `BodyLeading`), and nothing else. Checked as a text view lays the strings
/// out (`DrawnLines.laidOut`: `configureForSelfSizing`, the document
/// selection's layout manager), at three zoom steps; expected numbers are
/// worked out here from the definition (1.4 × size and half the extra, both
/// to half points) and TextKit's own plain line for the font — never font
/// metrics written down (they differ between macOS versions).
final class BodySpacingTests: XCTestCase {

    private static let zooms: [CGFloat] = [0.7, 1.0, 2.0]

    private func theme(_ spacing: BodySpacing, dark: Bool = false) -> MarkdownTheme {
        MarkdownTheme.cached(for: dark ? .dark : .light).withSpacing(spacing)
    }

    private let math = MathRendering(
        inlineImage: { _, _, _ in NSImage(size: NSSize(width: 24, height: 12)) },
        displayHeight: { _, _, _ in 40 }
    )

    private static func halfPoints(_ value: CGFloat) -> CGFloat { (value * 2).rounded() / 2 }

    /// What a followed line at `size` must be, from the definition: its box,
    /// the font's own line and how far its glyphs are raised.
    private struct Expected {
        let height: CGFloat
        let natural: CGFloat
        let offset: CGFloat
        /// Where a line's baseline moves from the top of its box.
        var baselineShift: CGFloat { height - natural - offset }
    }

    private func expected(size: CGFloat) -> Expected {
        let font = NSFont.systemFont(ofSize: size)
        let natural = NSLayoutManager().defaultLineHeight(for: font)
        let height = Self.halfPoints(1.4 * size)
        return Expected(height: height, natural: natural, offset: Self.halfPoints((height - natural) / 2))
    }

    /// One drawn line: its line fragment, its used rect (the line box, the
    /// item gap left out), its baseline (from the used rect's top), text,
    /// and the largest leading of the fonts drawn on it (a glyph SF lacks
    /// comes from a fallback with a leading of its own: the rule's "─" from
    /// Helvetica Neue, 0.392 pt at 14 pt, which TextKit adds below the line
    /// in both looks).
    private struct Line {
        let text: String
        let fragment: CGRect
        let used: CGRect
        let baseline: CGFloat
        let startsParagraph: Bool
        let fontLeading: CGFloat
        var gap: CGFloat { used.minY - fragment.minY }
    }

    private func lines(of string: NSAttributedString, width: CGFloat) -> [Line] {
        let view = DrawnLines.laidOut(string, width: width)
        guard let layoutManager = view.layoutManager, let storage = view.textStorage else { return [] }
        let characters = string.string as NSString
        var result: [Line] = []
        layoutManager.enumerateLineFragments(
            forGlyphRange: NSRange(location: 0, length: layoutManager.numberOfGlyphs)
        ) { rect, used, _, glyphs, _ in
            let range = layoutManager.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
            let text = characters.substring(with: range).trimmingCharacters(in: .whitespacesAndNewlines)
            let baseline = rect.minY + layoutManager.location(forGlyphAt: glyphs.location).y - used.minY
            let starts = range.location == 0 || [0x0A, 0x2029].contains(characters.character(at: range.location - 1))
            var fontLeading: CGFloat = 0
            storage.enumerateAttribute(.font, in: range) { value, _, _ in
                if let font = value as? NSFont { fontLeading = max(fontLeading, font.leading) }
            }
            result.append(Line(text: text, fragment: rect, used: used, baseline: baseline, startsParagraph: starts,
                               fontLeading: fontLeading))
        }
        return result
    }

    /// Every text-kind row of `markdown` in `spacing` at `zoom`, as the views
    /// show it (`BlockTextConverter`): its block and string.
    private func shown(_ markdown: String, _ spacing: BodySpacing, zoom: CGFloat)
        -> [(block: MarkdownBlock, string: NSAttributedString)] {
        let theme = theme(spacing)
        let renderer = MarkdownRenderer(theme: theme, fontScale: zoom)
        return MarkdownBlockParser(theme: theme, fontScale: zoom).parse(markdown).compactMap { block in
            switch block.content {
            case .text(let attributed):
                return (block, BlockTextConverter.makeNSAttributedString(
                    from: attributed, hasInlineMath: BlockTextConverter.containsInlineMath(attributed),
                    theme: theme, fontScale: zoom, math: math))
            case .blockquote(let content, _), .alert(_, let content):
                return (block, BlockTextConverter.quotedBody(renderer.renderQuotedBody(content), renderer: renderer,
                                                             math: math))
            default:
                return nil
            }
        }
    }

    /// Every kind of BODY line, each wrapping at the test's width.
    private static let bodyDocument = """
        A paragraph with `a code chip`, **bold** text and a [link](https://e.com), long enough to wrap \
        onto a second line and a third at the width used here.
        A line after a hard break,\\
        and the line after it, long enough to wrap onto a line of its own as well.

        - The first item, long enough to wrap onto a second line at the narrow width used here.
        - [ ] An unchecked task
        - [x] A checked task
        - A third item
          - A nested item, long enough to wrap onto a second line at the narrow width used here.

        1. One

           A later paragraph of the item, long enough to wrap at the narrow width used here.

           ---
        2. Two

        ---

        > A quote's text, long enough to wrap onto a second line at the narrow width used here.
        > - A quoted item
        > - Another quoted item, long enough to wrap onto a second line at this width.

        > [!NOTE]
        > An alert's text, long enough to wrap onto a second line at the narrow width used here.

        Term
        : The definition, long enough to wrap onto a second line at the narrow width used here.

        <details>
        <summary>A summary caption, long enough to wrap onto a second line at this width</summary>

        The body of the details.
        </details>

        <br>
        <br>

        A note[^1].

        [^1]: The note's text, long enough to wrap onto a second line at the narrow width used here.
        """

    // MARK: - Compact is the release

    /// Compact is the default: a missing or unknown stored value, every
    /// theme as it is made, and its strings — every block kind, every
    /// attribute — are the ones a theme without the setting draws (the
    /// release's: the probe dump of 35 documents compared byte for byte at
    /// 8521de0). No compact string holds a minimum line height, an item gap
    /// or a raised run.
    func testCompactIsTheDefaultAndDrawsWhatItAlwaysDrew() throws {
        let suite = try TemporaryDefaults("BodySpacing")
        defer { suite.remove() }
        XCTAssertEqual(BodySpacing.stored(in: suite.defaults), .compact, "a missing key")
        suite.defaults.set("roomy", forKey: BodySpacing.defaultsKey)
        XCTAssertEqual(BodySpacing.stored(in: suite.defaults), .compact, "garbage")
        suite.defaults.set(BodySpacing.comfortable.rawValue, forKey: BodySpacing.defaultsKey)
        XCTAssertEqual(BodySpacing.stored(in: suite.defaults), .comfortable)
        XCTAssertEqual(MarkdownTheme.cached(for: .light).spacing, .compact)
        XCTAssertNil(MarkdownRenderer(theme: MarkdownTheme.cached(for: .light)).leading)

        let markdown = Self.bodyDocument + "\n\n# A heading\n\n```swift\nlet x = 1\n```\n\n| a | b |\n|---|---|\n| c | d |\n"
        for zoom in Self.zooms {
            let plain = shown(markdown, .compact, zoom: zoom)
            let untouched = MarkdownBlockParser(theme: MarkdownTheme.cached(for: .light), fontScale: zoom).parse(markdown)
            XCTAssertEqual(plain.count, untouched.filter { block in
                if case .text = block.content { return true }
                if case .blockquote = block.content { return true }
                if case .alert = block.content { return true }
                return false
            }.count)
            for (block, string) in plain {
                guard let twin = untouched.first(where: { $0.id == block.id }) else { return XCTFail("\(block.id)") }
                if case .text(let a) = block.content, case .text(let b) = twin.content {
                    XCTAssertEqual(a, b, "the parse's string @\(zoom)")
                }
                let full = NSRange(location: 0, length: string.length)
                string.enumerateAttributes(in: full) { attributes, range, _ in
                    XCTAssertNil(attributes[.baselineOffset], "no raised run @\(zoom) \(range)")
                    if let style = attributes[.paragraphStyle] as? NSParagraphStyle {
                        XCTAssertEqual(style.minimumLineHeight, 0, "no line height @\(zoom)")
                    }
                }
            }
        }
    }

    // MARK: - Comfortable: which lines, how tall, where the glyphs sit

    /// Every kind of body line at three zoom steps: the line box is 1.4 ×
    /// the body size (half points) — plus a fallback font's own leading,
    /// which TextKit adds below the line in both looks (a rule) — the glyphs
    /// are raised by half the extra (half points), so every line's baseline
    /// moves down by the extra less the offset and the glyphs sit in the
    /// middle of the box (within the half-point rounding), and the text
    /// wraps exactly as compact (the same lines). The footnote list follows
    /// at its own 12 pt.
    func testEveryBodyLineTakesTheComfortableLineAtEveryZoom() {
        for zoom in Self.zooms {
            let body = expected(size: 14 * zoom), note = expected(size: 12 * zoom)
            let width = 300 * zoom
            let compact = shown(Self.bodyDocument, .compact, zoom: zoom)
            let comfortable = shown(Self.bodyDocument, .comfortable, zoom: zoom)
            XCTAssertEqual(compact.count, comfortable.count)
            XCTAssertGreaterThanOrEqual(comfortable.count, 12, "every kind is a row")
            for ((block, before), (_, after)) in zip(compact, comfortable) {
                let isNotes = block.isFootnoteList
                let line = isNotes ? note : body
                let old = lines(of: before, width: width), new = lines(of: after, width: width)
                let label = "\(block.content) @\(zoom)"
                XCTAssertEqual(new.map(\.text), old.map(\.text), "the same lines: \(label)")
                // A row of `<br>` lines of space: every line is a body line.
                let spaceOnly = after.string.unicodeScalars.allSatisfy {
                    CharacterSet.whitespacesAndNewlines.contains($0) || $0 == "\u{2028}"
                }
                for (was, now) in zip(old, new) where !now.text.isEmpty || spaceOnly {
                    // A task box's fallback font adds nothing (`TaskBoxLine`).
                    let isTask = ["☐", "☑"].contains { now.text.hasPrefix($0) }
                    XCTAssertEqual(now.used.height, line.height + (isTask ? 0 : now.fontLeading), accuracy: 0.001,
                                   "\(now.text) \(label)")
                    guard now.fontLeading == 0 else { continue }
                    let extra = line.height - was.used.height
                    XCTAssertEqual(now.baseline - was.baseline, extra - line.offset,
                                   accuracy: 0.01, "raised by half the extra: \(now.text) \(label)")
                    XCTAssertLessThanOrEqual(abs(2 * (now.baseline - was.baseline) - extra), 0.5 + 0.01,
                                             "the glyphs in the middle of the box: \(now.text) \(label)")
                }
            }
            // The definition, rounded to half points: 19.5 / +1.5 at 14 pt.
            XCTAssertEqual(body.height, Self.halfPoints(19.6 * zoom))
            XCTAssertLessThanOrEqual(abs(body.offset - (body.height - body.natural) / 2), 0.25)
            XCTAssertEqual(MarkdownRenderer(theme: theme(.comfortable), fontScale: zoom).leading?.body?.height,
                           body.height)
        }
    }

    /// The item gap: 0.25 × the body size (half points) above every list
    /// item but a row's first — nested items, tasks and items in a quote
    /// too — never above a wrapped line, an item's later paragraph or a rule;
    /// and it is no part of the line box (`used`), which a selection, a code
    /// chip and a search hit fill.
    func testListItemsAreSeparatedByTheItemGapOnly() {
        for zoom in Self.zooms {
            let gap = Self.halfPoints(0.25 * 14 * zoom)
            for (block, string) in shown(Self.bodyDocument, .comfortable, zoom: zoom) {
                let drawn = lines(of: string, width: 300 * zoom)
                for (index, line) in drawn.enumerated() {
                    // A note's "1." is no list item: notes have no gap.
                    let isItem = !block.isFootnoteList
                        && ["•", "☐", "☑", "1.", "2."].contains { line.text.hasPrefix($0) }
                    let expectedGap: CGFloat = isItem && line.startsParagraph && index > 0 ? gap : 0
                    XCTAssertEqual(line.gap, expectedGap, "\(line.text) in \(block.content) @\(zoom)")
                }
            }
            // Compact: none anywhere.
            for (_, string) in shown(Self.bodyDocument, .compact, zoom: zoom) {
                XCTAssertTrue(lines(of: string, width: 300 * zoom).allSatisfy { $0.gap == 0 })
            }
        }
    }

    /// What is not body text does not follow: headings (an item's heading
    /// row too), code, table cells, display formulas and a quote's blank
    /// line draw exactly the compact strings.
    func testHeadingsCodeTablesAndFormulasKeepTheirLines() {
        let markdown = "# A heading\n\n- ## A heading item\n\n```swift\nlet x = 1\n```\n\n| a | b |\n|---|---|\n| c | d |\n\n"
            + "> text\n>\n> $$x^2$$\n"
        for zoom in Self.zooms {
            let compact = theme(.compact), comfortable = theme(.comfortable)
            let blocksA = MarkdownBlockParser(theme: compact, fontScale: zoom).parse(markdown)
            let blocksB = MarkdownBlockParser(theme: comfortable, fontScale: zoom).parse(markdown)
            XCTAssertEqual(blocksA.count, blocksB.count)
            let rendererA = MarkdownRenderer(theme: compact, fontScale: zoom)
            let rendererB = MarkdownRenderer(theme: comfortable, fontScale: zoom)
            for (a, b) in zip(blocksA, blocksB) {
                switch (a.content, b.content) {
                case (.heading(let level, let title, _), .heading):
                    XCTAssertEqual(rendererA.renderHeading(title, level: level, row: a.itemHeading),
                                   rendererB.renderHeading(title, level: level, row: b.itemHeading), "heading @\(zoom)")
                case (.codeBlock(let code, _), .codeBlock):
                    XCTAssertEqual(BlockTextConverter.plainCode(code, theme: compact, fontScale: zoom),
                                   BlockTextConverter.plainCode(code, theme: comfortable, fontScale: zoom))
                case (.table(let headers, let rows, let alignments, let style), .table):
                    // A table's text blocks are objects compared by identity:
                    // compared here are the characters and every line attribute.
                    let before = TableTextBuilder.build(headers: headers, rows: rows, alignments: alignments,
                                                        style: style, theme: compact, fontScale: zoom, math: .none).string
                    let after = TableTextBuilder.build(headers: headers, rows: rows, alignments: alignments,
                                                       style: style, theme: comfortable, fontScale: zoom, math: .none).string
                    XCTAssertEqual(before.string, after.string)
                    after.enumerateAttributes(in: NSRange(location: 0, length: after.length)) { attributes, range, _ in
                        XCTAssertNil(attributes[.baselineOffset], "a cell is not raised @\(zoom)")
                        let style = attributes[.paragraphStyle] as? NSParagraphStyle
                        let twin = before.attribute(.paragraphStyle, at: range.location, effectiveRange: nil)
                            as? NSParagraphStyle
                        XCTAssertEqual(style?.minimumLineHeight, twin?.minimumLineHeight, "@\(zoom)")
                        XCTAssertEqual(style?.paragraphSpacingBefore, twin?.paragraphSpacingBefore, "@\(zoom)")
                        XCTAssertEqual(style?.minimumLineHeight, 0, "@\(zoom)")
                    }
                case (.blockquote(let content, _), .blockquote):
                    let before = lines(of: BlockTextConverter.quotedBody(rendererA.renderQuotedBody(content),
                                                                         renderer: rendererA, math: math), width: 400)
                    let after = lines(of: BlockTextConverter.quotedBody(rendererB.renderQuotedBody(content),
                                                                        renderer: rendererB, math: math), width: 400)
                    XCTAssertEqual(before.count, 3)
                    XCTAssertEqual(after.count, 3)
                    // The text follows; the blank line and the formula's line keep theirs.
                    XCTAssertEqual(after[0].used.height, expected(size: 14 * zoom).height)
                    XCTAssertEqual(after[1].fragment, before[1].fragment.offsetBy(dx: 0, dy: after[0].used.height
                                                                                  - before[0].used.height))
                    XCTAssertEqual(after[2].fragment.height, before[2].fragment.height, "the display formula's line")
                default:
                    break
                }
            }
        }
    }

    /// A task box keeps its line (T5h) at the taller line too: unchecked,
    /// checked and plain items are as tall as each other at every zoom, the
    /// box's fallback font adding nothing (`TaskBoxLine` measures its probes
    /// at the line's minimum height).
    func testATaskBoxKeepsTheComfortableLine() {
        for zoom in Self.zooms {
            for spacing in BodySpacing.allCases {
                let markdown = "- plain item\n- [ ] open task\n- [x] done task\n- last"
                guard let (_, string) = shown(markdown, spacing, zoom: zoom).first else { return XCTFail() }
                let drawn = lines(of: string, width: 600)
                XCTAssertEqual(drawn.count, 4)
                // To a thousandth: TextKit's sums differ in the last bit.
                func rounded(_ values: [CGFloat]) -> Set<CGFloat> { Set(values.map { ($0 * 1_000).rounded() }) }
                XCTAssertEqual(rounded(drawn.map(\.used.height)).count, 1, "\(spacing) @\(zoom): \(drawn.map(\.used.height))")
                XCTAssertEqual(rounded(drawn.dropFirst().map(\.fragment.height)).count, 1, "\(spacing) @\(zoom)")
                XCTAssertEqual(rounded(drawn.map(\.baseline)).count, 1, "one baseline in every box \(spacing) @\(zoom)")
            }
        }
    }

    // MARK: - Measured == drawn

    /// The measurer and the view agree to the point for both values at
    /// three zoom steps and two widths: every text, quote and alert row's
    /// height is what its string takes in a text view (the display
    /// container, as `BlockHeightMeasurerTests`). Negative control: the
    /// comfortable string laid out WITHOUT its line heights differs on every
    /// row that has a line — the check sees a wrong height.
    func testTheMeasurerAgreesWithTheViewForBothValues() {
        for spacing in BodySpacing.allCases {
            let theme = theme(spacing)
            for zoom in Self.zooms {
                let blocks = MarkdownBlockParser(theme: theme, fontScale: zoom).parse(Self.bodyDocument)
                for width in [300 * zoom, 700 * zoom] {
                    let measured = BlockHeightMeasurer.measure(blocks: blocks, theme: theme, fontScale: zoom,
                                                               contentWidth: width, math: math)
                    var controlsSeen = 0
                    for (index, block) in blocks.enumerated() {
                        guard let string = measured.converted[block.id] else { continue }
                        let label = "\(spacing) @\(zoom) \(width) \(block.content)"
                        let textWidth: CGFloat
                        let chrome: CGFloat
                        switch block.content {
                        case .text:
                            textWidth = BlockLayout.ContainerSummary.textWidth(
                                of: block, textWidth: width, contentWidth: width, fontScale: zoom)
                            chrome = 0
                        case .blockquote(_, let level):
                            textWidth = BlockLayout.Quote.bodyWidth(contentWidth: width, level: level)
                            chrome = 2 * BlockLayout.Quote.verticalPadding
                        default:
                            continue
                        }
                        let drawn = Self.drawnHeight(string, width: textWidth)
                        XCTAssertEqual(measured.table.heights[index], drawn + chrome, label)
                        guard spacing == .comfortable else { continue }
                        let stripped = NSMutableAttributedString(attributedString: string)
                        stripped.enumerateAttribute(.paragraphStyle, in: NSRange(location: 0, length: stripped.length)) {
                            value, range, _ in
                            guard let style = value as? NSParagraphStyle, style.minimumLineHeight > 0,
                                  let plain = style.mutableCopy() as? NSMutableParagraphStyle else { return }
                            plain.minimumLineHeight = 0
                            stripped.addAttribute(.paragraphStyle, value: plain, range: range)
                        }
                        let wrong = Self.drawnHeight(stripped, width: textWidth)
                        if wrong + chrome != measured.table.heights[index] { controlsSeen += 1 }
                    }
                    if spacing == .comfortable {
                        XCTAssertGreaterThanOrEqual(controlsSeen, 10, "the control sees every row @\(zoom) \(width)")
                    }
                }
            }
        }
    }

    /// The height a text view gives `string` at `width` (`ceil` of its used
    /// rect, as `SelfSizingTextView.measuredHeight`).
    private static func drawnHeight(_ string: NSAttributedString, width: CGFloat) -> CGFloat {
        let view = DrawnLines.laidOut(string, width: width)
        return ceil(view.layoutManager!.usedRect(for: view.textContainer!).height)
    }

    /// A row whose formulas wait for the main thread stands at ONE line of
    /// its spacing until it is measured (`pendingParagraphHeight`).
    func testAPendingRowStandsAtOneLineOfItsSpacing() {
        for zoom in Self.zooms {
            for spacing in BodySpacing.allCases {
                let theme = theme(spacing)
                let blocks = MarkdownBlockParser(theme: theme, fontScale: zoom).parse("Einstein wrote $E = mc^2$.")
                let measured = BlockHeightMeasurer.measure(blocks: blocks, theme: theme, fontScale: zoom,
                                                           contentWidth: 600, math: nil)
                XCTAssertEqual(measured.mathPendingRows, [0])
                let line = spacing == .comfortable ? expected(size: 14 * zoom).height
                    : BlockLayout.singleLineHeight(for: theme.fonts.appKit(size: 14 * zoom))
                XCTAssertEqual(measured.table.heights[0], line, "\(spacing) @\(zoom)")
            }
        }
    }

    // MARK: - Lines of a paragraph, formulas

    /// A hard break's line is a line like a wrapped one: the same pitch at
    /// every zoom, in a paragraph, an item and a quote.
    func testAHardBreakLineHasTheWrappedPitch() {
        let markdown = "First line,\\\nsecond line\\\nthird.\n\n- An item,\\\n  its second line\n\n> A quote,\\\n> its second line"
        for zoom in Self.zooms {
            let line = expected(size: 14 * zoom).height
            for (block, string) in shown(markdown, .comfortable, zoom: zoom) {
                let drawn = lines(of: string, width: 2_000)
                XCTAssertGreaterThanOrEqual(drawn.count, 2, "\(block.content)")
                for pair in zip(drawn, drawn.dropFirst()) {
                    XCTAssertEqual(pair.1.used.minY - pair.0.used.minY, line, "\(block.content) @\(zoom)")
                }
            }
        }
    }

    /// An inline formula is raised with its text: where it sits on its
    /// line's baseline does not change; and a paragraph that STARTS with a
    /// formula keeps the line (TextKit reads a paragraph's style at its
    /// first character, the attachment's).
    func testAFormulaSitsOnItsTextsRaisedBaseline() {
        for zoom in Self.zooms {
            var placements: [BodySpacing: CGFloat] = [:]
            for spacing in BodySpacing.allCases {
                for markdown in ["See $x^2$ here.", "$x^2$ starts this one."] {
                    guard let (_, string) = shown(markdown, spacing, zoom: zoom).first else { return XCTFail() }
                    let view = DrawnLines.laidOut(string, width: 600)
                    let layoutManager = view.layoutManager!
                    var attachment = NSNotFound
                    string.enumerateAttribute(.attachment, in: NSRange(location: 0, length: string.length)) { v, r, _ in
                        if v != nil { attachment = r.location }
                    }
                    XCTAssertNotEqual(attachment, NSNotFound, markdown)
                    let glyph = layoutManager.glyphIndexForCharacter(at: attachment)
                    let text = layoutManager.glyphIndexForCharacter(at: (string.string as NSString)
                        .range(of: "here").location == NSNotFound ? string.length - 3 : (string.string as NSString)
                        .range(of: "here").location)
                    let fragment = layoutManager.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
                    let used = layoutManager.lineFragmentUsedRect(forGlyphAt: glyph, effectiveRange: nil)
                    let formulaBottom = layoutManager.location(forGlyphAt: glyph).y
                    let textBaseline = layoutManager.location(forGlyphAt: text).y
                    if markdown.hasPrefix("See") { placements[spacing] = formulaBottom - textBaseline }
                    if spacing == .comfortable {
                        XCTAssertEqual(used.height, expected(size: 14 * zoom).height, "\(markdown) @\(zoom)")
                        XCTAssertEqual(fragment.height, used.height)
                    }
                }
            }
            XCTAssertEqual(placements[.comfortable] ?? .nan, placements[.compact] ?? -1, accuracy: 0.01,
                           "the formula's place on its text's baseline @\(zoom)")
        }
    }

    // MARK: - Selection, search, chips

    /// A selection across two items: each line's rect is the line box (the
    /// line height, symmetric around the raised glyphs), and the item gap
    /// between them is left unselected. A point in that gap hits the next
    /// item (a drag that ends there ends in it); a code chip and a search
    /// hit fill the line box of their line.
    func testSelectionChipsAndSearchHitsFillTheLineBox() {
        for zoom in Self.zooms {
            let line = expected(size: 14 * zoom)
            let gap = Self.halfPoints(0.25 * 14 * zoom)
            guard let (_, string) = shown("- first `chip` item\n- second item", .comfortable, zoom: zoom).first else {
                return XCTFail()
            }
            let view = DrawnLines.laidOut(string, width: 600)
            guard let layoutManager = view.layoutManager as? DocumentSelectionLayoutManager else { return XCTFail() }
            let text = string.string as NSString
            let from = text.range(of: "first").location, to = NSMaxRange(text.range(of: "second"))
            layoutManager.selectionCoveredRange = NSRange(location: from, length: to - from)
            let rects = layoutManager.selectionRects(in: view)
            XCTAssertEqual(rects.count, 2, "@\(zoom)")
            for rect in rects { XCTAssertEqual(rect.height, line.height, "a selected line is its line box @\(zoom)") }
            if rects.count == 2 {
                XCTAssertEqual(rects[1].minY - rects[0].maxY, gap, "the gap stays unselected @\(zoom)")
                let inGap = NSPoint(x: rects[1].minX + 2, y: rects[0].maxY + gap / 2)
                let hit = view.characterIndexForInsertion(at: inGap)
                XCTAssertGreaterThanOrEqual(hit, text.range(of: "second").location - 2, "the gap is the next item's @\(zoom)")
            }
            let chip = text.range(of: "chip")
            let chipRects = layoutManager.lineGlyphRects(forGlyphRange: layoutManager.glyphRange(
                forCharacterRange: chip, actualCharacterRange: nil), origin: .zero).rects
            XCTAssertEqual(chipRects.map(\.height), [line.height], "@\(zoom)")
            let used = layoutManager.lineFragmentUsedRect(forGlyphAt: layoutManager.glyphIndexForCharacter(at: chip.location),
                                                          effectiveRange: nil)
            XCTAssertEqual(chipRects.first?.minY, used.minY, "the chip is the line box @\(zoom)")
            applyNSSearchHighlight(in: view, term: "second", focusedOccurrence: 0)
            let match = text.range(of: "second")
            let hitRects = layoutManager.lineGlyphRects(forGlyphRange: layoutManager.glyphRange(
                forCharacterRange: match, actualCharacterRange: nil), origin: .zero).rects
            XCTAssertEqual(hitRects.map(\.height), [line.height], "a search hit fills its line box @\(zoom)")
        }
    }

    /// A link's underline keeps its place under the raised text: on every
    /// line of a wrapped link, at every zoom, at 1× and 2×, as many free
    /// pixel rows lie between the glyphs' bottom and the underline as in
    /// Compact, and the underline is one solid row band (AppKit places it
    /// on whole points while the glyphs move by the half-point raise —
    /// without `DocumentSelectionLayoutManager.drawUnderline`'s shift it sat
    /// in the glyphs' bottom row at 2×, 1.5 pt raise: no free row, blended).
    /// Not at 1× for 125 %: there a whole-point raise on a half-point line
    /// pitch (24.5 pt) puts every other line's underline in its glyphs'
    /// bottom pixel row — AppKit's own drawing, no shift involved; a known
    /// limit of half-point lines on 1× screens, reported with the setting.
    @MainActor
    func testALinkUnderlineKeepsItsPlaceUnderRaisedText() {
        let markdown = "[" + Array(repeating: "xxxx xxx", count: 14).joined(separator: " ") + "](https://e.com)"
        for zoom in Self.zooms + [1.25, 1.5] {
            for scale in (zoom == 1.25 ? [2] : [1, 2]) as [CGFloat] {
                var gaps: [BodySpacing: [Int]] = [:]
                for spacing in BodySpacing.allCases {
                    guard let (_, string) = shown(markdown, spacing, zoom: zoom).first else { return XCTFail() }
                    gaps[spacing] = Self.underlineGaps(string, width: 220 * zoom, scale: scale)
                }
                let label = "@\(zoom) \(scale)x"
                XCTAssertGreaterThanOrEqual(gaps[.compact]?.count ?? 0, 3, label)
                XCTAssertEqual(gaps[.comfortable], gaps[.compact], label)
            }
        }
    }

    /// Per underline of `string` drawn at `scale` (black text, white
    /// ground): the free pixel rows between it and the glyphs above. An
    /// underline row is one at least 85 % covered across the left half of
    /// the column (the text: 'x' only, no descenders).
    @MainActor
    private static func underlineGaps(_ string: NSAttributedString, width: CGFloat, scale: CGFloat) -> [Int] {
        let plain = NSMutableAttributedString(attributedString: string)
        let full = NSRange(location: 0, length: plain.length)
        plain.addAttribute(.foregroundColor, value: NSColor.black, range: full)
        let view = DrawnLines.laidOut(plain, width: width)
        view.linkTextAttributes = [:]
        view.drawsBackground = true
        view.backgroundColor = .white
        let height = ceil(view.layoutManager!.usedRect(for: view.textContainer!).height)
        view.frame = NSRect(x: 0, y: 0, width: width, height: height)
        guard let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(width * scale),
                                            pixelsHigh: Int(height * scale), bitsPerSample: 8, samplesPerPixel: 4,
                                            hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                            bytesPerRow: 0, bitsPerPixel: 0) else { return [] }
        bitmap.size = NSSize(width: width, height: height)
        NSAppearance(named: .aqua)!.performAsCurrentDrawingAppearance { view.cacheDisplay(in: view.bounds, to: bitmap) }
        let columns = Int(width * scale / 2)
        let coverage: [Double] = (0..<bitmap.pixelsHigh).map { y in
            (0..<columns).reduce(0.0) { sum, x in
                sum + 1 - Double(bitmap.colorAt(x: x, y: y)?.usingColorSpace(.sRGB)?.redComponent ?? 1)
            } / Double(columns)
        }
        var gaps: [Int] = []
        var y = 0
        while y < coverage.count {
            guard coverage[y] > 0.85 else { y += 1; continue }
            var ink = y - 1
            while ink >= 0, coverage[ink] < 0.15 { ink -= 1 }
            gaps.append(y - ink - 1)
            while y < coverage.count, coverage[y] > 0.85 { y += 1 }
        }
        return gaps
    }

    // MARK: - Copy, print

    /// What a copy carries is the text's, never the window's spacing: the
    /// rich text on the pasteboard (and the RTF it writes) has no raised
    /// run, no line height and no item gap — the indents stay.
    func testACopyCarriesNoLineSpacing() throws {
        for zoom in Self.zooms {
            let parts = shown(Self.bodyDocument, .comfortable, zoom: zoom).map { SelectionPiece.text($0.string) }
            let output = DocumentCopyBuilder.build(parts)
            let full = NSRange(location: 0, length: output.rtf.length)
            var indents = 0
            output.rtf.enumerateAttributes(in: full) { attributes, range, _ in
                XCTAssertNil(attributes[.baselineOffset], "no raised run @\(zoom) \(range)")
                if let style = attributes[.paragraphStyle] as? NSParagraphStyle {
                    XCTAssertEqual(style.minimumLineHeight, 0, "@\(zoom)")
                    XCTAssertEqual(style.paragraphSpacingBefore, 0, "@\(zoom)")
                    if style.headIndent > 0 { indents += 1 }
                }
            }
            XCTAssertGreaterThan(indents, 0, "the items keep their indents @\(zoom)")
            let rtf = try output.rtf.data(from: full, documentAttributes: [.documentType: NSAttributedString.DocumentType.rtf])
            let text = String(decoding: rtf, as: UTF8.self)
            XCTAssertFalse(text.contains("\\up") || text.contains("\\dn"), "no raised text in the RTF @\(zoom)")
            XCTAssertFalse(text.contains("\\sl"), "no line height in the RTF @\(zoom)")
            XCTAssertFalse(text.contains("\\sb"), "no space before in the RTF @\(zoom)")
            // The same copy from compact: the same characters.
            let compact = DocumentCopyBuilder.build(shown(Self.bodyDocument, .compact, zoom: zoom).map {
                SelectionPiece.text($0.string)
            })
            XCTAssertEqual(output.plain, compact.plain)
        }
    }

    /// Print and Export as PDF are paper: every look they are made in draws
    /// compact (`ExportOptions`), so the PDF of a document is the same page
    /// for page, run for run, whichever spacing the window reads in.
    @MainActor
    func testPrintAndPDFStayCompact() async throws {
        let comfortable = theme(.comfortable), compact = theme(.compact)
        XCTAssertEqual(ExportOptions.documentTheme(comfortable).theme.spacing, .compact)
        XCTAssertTrue(ExportOptions.documentTheme(comfortable).preparesLike(.documentTheme(compact)))
        XCTAssertEqual(ExportOptions.standard().theme.spacing, .compact)
        let documents = Self.printedDocuments
        XCTAssertEqual(documents.count, 10)
        var printed: [[String]] = []
        for markdown in documents {
            var pages: [[String]] = []
            for look in [compact, comfortable] {
                let document = await PDFExportManager.prepare(documentText: markdown, options: .documentTheme(look))
                let data = try XCTUnwrap(PDFExportManager.generateMultiPagePDF(document))
                pages.append(Self.pageContents(data))
            }
            XCTAssertFalse(pages[0].isEmpty)
            XCTAssertEqual(pages[0], pages[1], String(markdown.prefix(40)))
            printed.append(pages[0])
        }
        // The comparison sees a difference where there is one: no two of
        // the ten documents print the same pages.
        XCTAssertEqual(Set(printed).count, documents.count)
    }

    /// Ten documents print as they always did, every text kind in them.
    private static let printedDocuments: [String] = [
        bodyDocument,
        "# Title\n\nA paragraph that wraps " + String(repeating: "and wraps ", count: 40) + "\n\n## Section\n\nMore.",
        "- a\n- b\n  - nested\n- [ ] task\n- [x] done\n\n1. one\n2. two\n\n   later paragraph\n",
        "> quote " + String(repeating: "text ", count: 60) + "\n>\n> second paragraph\n>\n> - item\n",
        "> [!WARNING]\n> An alert " + String(repeating: "body ", count: 50),
        "Term\n: definition " + String(repeating: "words ", count: 40) + "\n\nOther\n: another",
        "Text[^a] and more[^b].\n\n[^a]: First note " + String(repeating: "words ", count: 30) + "\n[^b]: Second.",
        "| a | b |\n|---|---|\n| c | d " + String(repeating: "cell ", count: 20) + "|\n\n```swift\nlet x = 1\n```",
        "Line one\\\nline two\\\nline three\n\n<br>\n<br>\n\n---\n\nAfter the rule.",
        String(repeating: "A long paragraph " + String(repeating: "of prose ", count: 30) + "\n\n", count: 30),
    ]

    /// Every page of a PDF as its content stream's bytes (the document's
    /// dates and id differ between two exports, the pages do not).
    private static func pageContents(_ data: Data) -> [String] {
        guard let provider = CGDataProvider(data: data as CFData), let pdf = CGPDFDocument(provider) else { return [] }
        return (0..<pdf.numberOfPages).compactMap { index in
            guard let page = pdf.page(at: index + 1), let dictionary = page.dictionary else { return nil }
            var contents: CGPDFStreamRef?
            guard CGPDFDictionaryGetStream(dictionary, "Contents", &contents), let stream = contents else { return nil }
            var format = CGPDFDataFormat.raw
            guard let bytes = CGPDFStreamCopyData(stream, &format) as Data? else { return nil }
            return bytes.base64EncodedString()
        }
    }

    // MARK: - The setting

    /// A change of the stored value re-renders: the same text parses into
    /// other strings and other row heights (the window's `DocumentIdentity`
    /// holds the value, so a change starts that parse — as a font change
    /// does); setting it back draws exactly what was drawn before.
    func testAChangedSettingRendersTheDocumentAgain() throws {
        let suite = try TemporaryDefaults("BodySpacingSetting")
        defer { suite.remove() }
        func rendered() -> (strings: [AttributedString], heights: [CGFloat]) {
            let theme = MarkdownTheme.cached(for: .light).withSpacing(BodySpacing.stored(in: suite.defaults))
            let blocks = MarkdownBlockParser(theme: theme, fontScale: 1).parse(Self.bodyDocument)
            let measured = BlockHeightMeasurer.measure(blocks: blocks, theme: theme, fontScale: 1, contentWidth: 500,
                                                       math: math)
            return (blocks.compactMap { if case .text(let a) = $0.content { return a } else { return nil } },
                    measured.table.heights)
        }
        let before = rendered()
        suite.defaults.set(BodySpacing.comfortable.rawValue, forKey: BodySpacing.defaultsKey)
        let after = rendered()
        XCTAssertNotEqual(before.strings, after.strings)
        XCTAssertGreaterThan(after.heights.reduce(0, +), before.heights.reduce(0, +))
        suite.defaults.set(BodySpacing.compact.rawValue, forKey: BodySpacing.defaultsKey)
        let back = rendered()
        XCTAssertEqual(back.strings, before.strings)
        XCTAssertEqual(back.heights, before.heights)
    }

    /// The cost stays linear: a comfortable parse and measure of 8× the text
    /// costs about 8× (the line height is laid on once per line, never per
    /// run or per row of the document).
    func testComfortableParseAndMeasureStayLinear() {
        let theme = theme(.comfortable)
        let unit = "A paragraph with **bold**, `code` and a [link](https://e.com) in it.\n\n- an item\n- [ ] a task\n\n"
        let cost = CostScaling.compare(small: 200, limit: 24) { count in
            let text = String(repeating: unit, count: count)
            return {
                let blocks = MarkdownBlockParser(theme: theme, fontScale: 1).parse(text)
                _ = BlockHeightMeasurer.measure(blocks: blocks, theme: theme, fontScale: 1, contentWidth: 600,
                                                math: nil)
            }
        }
        XCTAssertLessThan(cost.ratio, 24, cost.description)
    }
}
