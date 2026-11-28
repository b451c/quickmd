import XCTest
import SwiftUI
import AppKit

/// Blocks under a list item start at the item's text (1.17, T4), as code
/// did since 1.15 (`ListContentTests`). The block list stays flat
/// (`ListNesting` decides ownership, `MarkdownRenderer.listItemColumn` the
/// x); a block an item owns carries the x as `listIndent`
/// (`MarkdownBlockParser.startsAtItemText` names the kinds), and the
/// measurer measures it in the column the view lays it out in
/// (`BlockLayout.ListInset`, one rule for every kind). Expected structures
/// come from GitHub's renderer (`gh api markdown -f mode=gfm`, 2026-11-26),
/// quoted at each test.
final class ListBlockColumnTests: XCTestCase {

    private let theme = MarkdownTheme.cached(for: .light)

    private func parse(_ markdown: String, fontScale: CGFloat = 1.0) -> [MarkdownBlock] {
        MarkdownBlockParser(theme: theme, fontScale: fontScale).parse(markdown)
    }

    private static let stubMath = MathRendering(
        inlineImage: { _, _, _ in NSImage(size: NSSize(width: 24, height: 12)) },
        displayHeight: { _, _, _ in 40 })

    private func measure(_ blocks: [MarkdownBlock], width: CGFloat, imageSizes: [NSString: CGSize] = [:],
                         math: MathRendering? = ListBlockColumnTests.stubMath) -> MeasuredBlocks {
        BlockHeightMeasurer.measure(blocks: blocks, theme: theme, fontScale: 1, contentWidth: width,
                                    imageSizes: imageSizes, math: math)
    }

    /// The kind of each block, from its positional id (`text`, `table`, …).
    private func kinds(_ blocks: [MarkdownBlock]) -> [String] {
        blocks.map { String($0.id.prefix(while: { $0 != "-" })) }
    }

    /// Each paragraph of a text block: its text and its NSParagraphStyle.
    private func paragraphs(_ block: MarkdownBlock) throws -> [(text: String, style: NSParagraphStyle?)] {
        guard case .text(let attributed) = block.content else { return [] }
        let string = try NSAttributedString(attributed, including: \.appKit)
        var result: [(String, NSParagraphStyle?)] = []
        let text = string.string as NSString
        text.enumerateSubstrings(in: NSRange(location: 0, length: text.length), options: .byParagraphs) {
            paragraph, range, _, _ in
            result.append((paragraph ?? "",
                           string.attribute(.paragraphStyle, at: range.location, effectiveRange: nil) as? NSParagraphStyle))
        }
        return result
    }

    /// Where the item text of a text block's FIRST paragraph (a list item) starts.
    private func itemTextX(_ block: MarkdownBlock) throws -> CGFloat {
        try XCTUnwrap(paragraphs(block).first?.style?.headIndent)
    }

    /// Words of every length from one to seven letters, a few hundred of
    /// them: they wrap onto many lines in every column these tests measure
    /// in, and the lines break at other words in a column a little narrower
    /// (a repeated phrase can break at the same words in both).
    private let wrappingWords = (0..<300).map { String(repeating: "w", count: 1 + ($0 * 5) % 7) }
        .joined(separator: " ")

    // MARK: - Measured in the block's column (`BlockLayout.ListInset`)

    /// The text x of a bullet item at 100 % (16 pt gutter + "• "), the
    /// `listIndent` the blocks below are given by hand: what they are
    /// measured with does not depend on who set it.
    private var bulletTextX: CGFloat {
        16 + ("• " as NSString).size(withAttributes: [.font: theme.fonts.appKit(size: 14)]).width
    }

    /// `blocks` with every block but a paragraph row moved in by `indent`,
    /// as `renderPendingRows` moves the blocks an item owns.
    private func movedIn(_ blocks: [MarkdownBlock], by indent: CGFloat) -> [MarkdownBlock] {
        blocks.map { block in
            if case .text = block.content, block.opensContainer == nil { return block }
            return block.withListIndent(indent)
        }
    }

    /// Every kind whose height depends on the width — a table, an alert, a
    /// picture, a row of pictures, an svg, a diagram, a `<details>` summary
    /// — is measured, moved in by its `listIndent`, exactly as the same
    /// block alone in a column narrower by its inset (`BlockLayout.ListInset`):
    /// the column the view lays it out in. That is another height than in
    /// the whole column: each of them wraps or fits differently there.
    func testABlockMovedInIsMeasuredInItsColumn() throws {
        let markdown = """
        | header | b |
        |---|---|
        | \(wrappingWords) | 2 |

        > [!NOTE]
        > \(wrappingWords)

        ![wide](wide.png)

        ![one](one.png) ![two](two.png) ![three](three.png)

        ```svg
        <svg xmlns="http://www.w3.org/2000/svg" width="800" height="400"><rect width="800" height="400"/></svg>
        ```

        ```mermaid
        graph LR; ListBlockColumn-->Measured
        ```

        <details>
        <summary>\(wrappingWords)</summary>

        body
        </details>
        """
        let blocks = movedIn(parse(markdown), by: bulletTextX)
        guard case .mermaidDiagram(let source) = try XCTUnwrap(blocks.first { $0.id.hasPrefix("mermaid") }).content
        else { return XCTFail("no diagram") }
        // Process-wide: put back what was there when done (constraint 28).
        let previous = MermaidGeometryStore.geometry(source: source, isDark: theme.isDark)
        defer { MermaidGeometryStore.restoreForTesting(previous, source: source, isDark: theme.isDark) }
        MermaidGeometryStore.set(.init(naturalWidth: 800, naturalHeight: 400, overhead: 0),
                                 source: source, isDark: theme.isDark)
        let sizes: [NSString: CGSize] = ["wide.png": CGSize(width: 1000, height: 500),
                                         "one.png": CGSize(width: 125, height: 40),
                                         "two.png": CGSize(width: 125, height: 40),
                                         "three.png": CGSize(width: 125, height: 40)]
        let moved = blocks.filter { $0.listIndent > 0 }
        XCTAssertEqual(kinds(moved), ["table", "alert", "image", "imagerow", "svg", "mermaid", "text"])
        // Whether the block's height in its column differs from the whole
        // column's at some width — else the case would prove nothing.
        var dependsOnTheWidth: Set<String> = []
        for width: CGFloat in [400, 260, 160] {
            let measured = measure(blocks, width: width, imageSizes: sizes)
            for block in moved {
                let row = try XCTUnwrap(blocks.firstIndex { $0.id == block.id })
                let inset = BlockLayout.ListInset.leading(listIndent: block.listIndent, contentWidth: width)
                XCTAssertEqual(inset, block.listIndent)
                let flat = block.withListIndent(0)
                let inColumn = measure([flat], width: width - inset, imageSizes: sizes).table.heights[0]
                let whole = measure([flat], width: width, imageSizes: sizes).table.heights[0]
                XCTAssertEqual(measured.table.heights[row], inColumn, "\(block.id) at \(width)")
                if inColumn != whole { dependsOnTheWidth.insert(block.id) }
            }
        }
        XCTAssertEqual(dependsOnTheWidth, Set(moved.map(\.id)))
    }

    /// A quote moved in: its bar starts at the inset — the item's text
    /// (GitHub draws the `<blockquote>` border at the `<li>`'s content
    /// edge), not 16 pt past it as a quote at the margin sits — so its text
    /// is one bar and gap past the inset, and the measurer wraps it there.
    func testAQuoteMovedInHasItsBarAtTheInset() throws {
        let indent = bulletTextX
        XCTAssertGreaterThan(indent, BlockLayout.Quote.leadingInset)
        let quote = movedIn(parse("> \(wrappingWords)"), by: indent)[0]
        XCTAssertEqual(BlockLayout.Quote.leadingInset(listInset: indent), 0)
        XCTAssertEqual(BlockLayout.Quote.leadingInset(listInset: 0), BlockLayout.Quote.leadingInset)
        XCTAssertEqual(BlockLayout.Quote.leadingInset(listInset: 10), BlockLayout.Quote.leadingInset - 10)
        let barAndGap = BlockLayout.Quote.barWidth + BlockLayout.Quote.barGap
        var dependsOnTheWidth = false
        for width: CGFloat in [400, 260, 160] {
            let measured = measure([quote], width: width)
            let ns = try XCTUnwrap(measured.converted[quote.id])
            let body = BlockLayout.Quote.bodyWidth(contentWidth: width - indent, level: 1, listInset: indent)
            XCTAssertEqual(body, width - indent - barAndGap, accuracy: 0.001)
            XCTAssertEqual(measured.table.heights[0],
                           BlockHeightMeasurer.textInk(text: ns, width: body).height
                            + 2 * BlockLayout.Quote.verticalPadding)
            let atTheMargin = BlockHeightMeasurer.textInk(text: ns, width: BlockLayout.Quote.bodyWidth(
                contentWidth: width, level: 1)).height + 2 * BlockLayout.Quote.verticalPadding
            if measured.table.heights[0] != atTheMargin { dependsOnTheWidth = true }
        }
        XCTAssertTrue(dependsOnTheWidth, "the case proves nothing")
    }

    /// The rows the off-main pass leaves to the main actor (a quote, an
    /// alert, a table, a summary with a formula: `measureMathRows`) are
    /// measured in the same column as `measure` measures them with an
    /// engine — the block's.
    @MainActor
    func testRowsWithFormulasMovedInAreMeasuredInTheirColumn() throws {
        let markdown = """
        > a $x$ \(wrappingWords)

        > [!TIP]
        > b $y$ \(wrappingWords)

        | f | g |
        |---|---|
        | $z$ \(wrappingWords) | 2 |

        <details>
        <summary>$w$ \(wrappingWords)</summary>

        body
        </details>
        """
        let blocks = movedIn(parse(markdown), by: bulletTextX)
        let moved = blocks.indices.filter { blocks[$0].listIndent > 0 }
        XCTAssertEqual(kinds(moved.map { blocks[$0] }), ["blockquote", "alert", "table", "text"])
        var dependsOnTheWidth: Set<Int> = []
        for width: CGFloat in [360, 180] {
            let deferred = measure(blocks, width: width, math: nil)
            XCTAssertEqual(Set(deferred.mathPendingRows), Set(moved))
            let finished = BlockHeightMeasurer.measureMathRows(deferred.mathPendingRows, in: deferred, blocks: blocks,
                                                               theme: theme, fontScale: 1, contentWidth: width,
                                                               math: Self.stubMath)
            let direct = measure(blocks, width: width)
            XCTAssertEqual(finished.table.heights, direct.table.heights)
            for row in moved {
                let block = blocks[row]
                let inset = BlockLayout.ListInset.leading(listIndent: block.listIndent, contentWidth: width)
                let expected: CGFloat
                if case .blockquote = block.content {
                    let ns = try XCTUnwrap(finished.converted[block.id])
                    expected = BlockHeightMeasurer.textInk(
                        text: ns, width: BlockLayout.Quote.bodyWidth(contentWidth: width - inset, level: 1,
                                                                      listInset: inset)).height
                        + 2 * BlockLayout.Quote.verticalPadding
                } else {
                    expected = measure([block.withListIndent(0)], width: width - inset).table.heights[0]
                }
                XCTAssertEqual(finished.table.heights[row], expected, "\(block.id) at \(width)")
                if expected != measure([block.withListIndent(0)], width: width).table.heights[0] {
                    dependsOnTheWidth.insert(row)
                }
            }
        }
        XCTAssertEqual(dependsOnTheWidth, Set(moved), "a case that proves nothing")
    }

    /// The inset never takes more than half the column, for every kind
    /// (one function, as for code since 1.15): a quote under a deep item
    /// at 200 % in a 200 pt column is measured in the right half, its bar
    /// at the middle.
    func testTheInsetKeepsHalfTheColumn() throws {
        let width: CGFloat = 200
        let quote = movedIn(parse("> \(wrappingWords)", fontScale: 2), by: 150)[0]
        XCTAssertEqual(BlockLayout.ListInset.leading(listIndent: quote.listIndent, contentWidth: width), width / 2)
        XCTAssertEqual(BlockLayout.ListInset.columnWidth(contentWidth: width, listIndent: quote.listIndent), width / 2)
        XCTAssertEqual(BlockLayout.ListInset.leading(listIndent: 30, contentWidth: width), 30)
        let measured = BlockHeightMeasurer.measure(blocks: [quote], theme: theme, fontScale: 2, contentWidth: width,
                                                   math: Self.stubMath)
        let ns = try XCTUnwrap(measured.converted[quote.id])
        XCTAssertEqual(measured.table.heights[0], BlockHeightMeasurer.textInk(
            text: ns, width: width / 2 - BlockLayout.Quote.barWidth - BlockLayout.Quote.barGap).height
            + 2 * BlockLayout.Quote.verticalPadding)
    }

    // MARK: - Print

    /// Print: a picture under an item is capped by the item's printed column
    /// (`PrintImageLayout.displayWidth(…, column:)`, the page less the
    /// printed indent), so it never runs past the page, and a `width="50%"`
    /// is half of that column's cap, as on screen; the page column (wider
    /// than the 500 pt cap) changes nothing.
    func testAPrintedPictureUnderAnItemFitsTheItemsColumn() {
        XCTAssertEqual(PrintImageLayout.displayWidth(imageWidth: 2000, requested: nil, column: 450), 450)
        XCTAssertEqual(PrintImageLayout.displayWidth(imageWidth: 90, requested: nil, column: 450), 90)
        XCTAssertEqual(PrintImageLayout.displayWidth(imageWidth: 2000, requested: .fraction(0.5), column: 450), 225)
        XCTAssertEqual(PrintImageLayout.displayWidth(imageWidth: 90, requested: .points(480), column: 450), 450)
        XCTAssertEqual(PrintImageLayout.displayWidth(imageWidth: 2000, requested: nil, column: 532), 500)
        XCTAssertEqual(PrintImageLayout.displayWidth(imageWidth: 2000, requested: .fraction(0.5), column: 532), 250)
        XCTAssertEqual(PrintImageLayout.displayWidth(imageWidth: 2000, requested: nil), 500)
    }

    // MARK: - Which blocks, which x

    /// ```
    /// - item
    ///
    ///   > quote            > [!NOTE] …        | a | b | …
    ///   ![pic](pic.png)    ![a](a.png) ![b](b.png)
    ///   $$ x^2 $$          ```svg …           ```mermaid …
    ///   <details><summary>More</summary> hidden text </details>
    /// - next
    /// ```
    /// GitHub: every one of them inside the first `<li>` — `<li><p>item</p>
    /// <blockquote><p>quote</p></blockquote><blockquote><p>[!NOTE]<br>note
    /// body</p></blockquote><table>…</table><p><img alt="pic"></p><p><img
    /// alt="a"> <img alt="b"></p><p><math-renderer>$$x^2$$</math-renderer></p>
    /// <div class="highlight highlight-text-xml-svg">…</div><div
    /// class="highlight highlight-source-mermaid">…</div><details><summary>More
    /// </summary><p>hidden text</p></details></li><li><p>next</p></li>` — so the
    /// browser starts each at the `<li>`'s content edge. Here each carries
    /// the item's text x; the paragraph inside the `<details>` hangs there as
    /// any paragraph of the item. (GitHub draws no alert inside a list item,
    /// only the quote; QuickMD keeps its alert, at the item's text too.) The
    /// same blocks at the margin keep 0.
    func testEveryBlockAnItemOwnsStartsAtTheItemsText() throws {
        let body = """
        > quote

        > [!NOTE]
        > note body

        | a | b |
        |---|---|
        | 1 | 2 |

        ![pic](pic.png)

        ![a](a.png) ![b](b.png)

        $$
        x^2
        $$

        ```svg
        <svg/>
        ```

        ```mermaid
        graph TD; A-->B
        ```

        <details>
        <summary>More</summary>

        hidden text

        </details>
        """
        let item = "- item\n\n" + body.split(separator: "\n", omittingEmptySubsequences: false)
            .map { $0.isEmpty ? "" : "  " + $0 }.joined(separator: "\n") + "\n- next"
        let blocks = parse(item)
        XCTAssertEqual(kinds(blocks), ["text", "blockquote", "alert", "table", "image", "imagerow", "math", "svg",
                                       "mermaid", "text", "text", "text"])
        let itemX = try itemTextX(blocks[0])
        XCTAssertGreaterThan(itemX, BlockLayout.Quote.leadingInset)
        for block in blocks[1...8] { XCTAssertEqual(block.listIndent, itemX, accuracy: 0.01, block.id) }
        let summary = blocks[9]
        XCTAssertNotNil(summary.opensContainer)
        XCTAssertEqual(summary.listIndent, itemX, accuracy: 0.01)
        let hidden = try XCTUnwrap(paragraphs(blocks[10]).first)
        XCTAssertEqual(hidden.text, "    hidden text")
        XCTAssertEqual(try XCTUnwrap(hidden.style).headIndent, itemX, accuracy: 0.01)
        XCTAssertEqual(blocks[10].listIndent, 0, "a paragraph row carries the x in its paragraph style")
        XCTAssertEqual(try paragraphs(blocks[11]).first?.text, "• next")

        // At the margin: the same blocks, no indent.
        for block in parse("Intro.\n\n" + body) { XCTAssertEqual(block.listIndent, 0, block.id) }
    }

    /// Nested items (two and three levels), an ordered list whose widest
    /// marker is "10. " (constraint 30: the block of item 8 starts where its
    /// text does, under that hang) and a task item: each block starts at the
    /// text of the item that OWNS it. GitHub: `<li><p>level one</p>
    /// <blockquote>…</blockquote><ul><li><p>level two</p><blockquote>…</blockquote>
    /// <ol><li><p>level three</p><blockquote>…`, `<ol start="8"><li><p>eight</p>
    /// <table>…</table></li><li>…nine…</li><li>…ten…</li></ol>`, and
    /// `<li><input type="checkbox"> task<p><img alt="pic"></p><p><math-renderer>…</p></li>`.
    func testNestedOrderedAndTaskItemsGiveTheirBlocksTheirOwnText() throws {
        let nested = parse("""
        - level one

          > quote one

          - level two

            > quote two

            1. level three

               > quote three
        """)
        XCTAssertEqual(kinds(nested), ["text", "blockquote", "text", "blockquote", "text", "blockquote"])
        let xs = try [0, 2, 4].map { try XCTUnwrap(paragraphs(nested[$0]).last?.style).headIndent }
        XCTAssertLessThan(xs[0], xs[1])
        XCTAssertLessThan(xs[1], xs[2])
        for (quote, x) in zip([1, 3, 5], xs) { XCTAssertEqual(nested[quote].listIndent, x, accuracy: 0.01) }

        let table = "\n\n   | a | b |\n   |---|---|\n   | 1 | 2 |"
        let ordered = parse("8. eight" + table + "\n\n9. nine\n10. ten")
        XCTAssertEqual(kinds(ordered), ["text", "table", "text"])
        let hang = try itemTextX(ordered[2])
        XCTAssertEqual(try itemTextX(ordered[0]), hang, accuracy: 0.01)
        XCTAssertEqual(ordered[1].listIndent, hang, accuracy: 0.01)
        XCTAssertGreaterThan(hang, try itemTextX(parse("8. eight" + table)[0]),
                             "the widest marker of the list, not the item's own")

        let task = parse("- [ ] task\n\n  ![pic](pic.png)\n\n  $$\n  x\n  $$")
        XCTAssertEqual(kinds(task), ["text", "image", "math"])
        let taskX = try itemTextX(task[0])
        for block in task.dropFirst() { XCTAssertEqual(block.listIndent, taskX, accuracy: 0.01, block.id) }
    }

    /// A picture on a line of the item's first paragraph (`- a⏎  ![i](x)`)
    /// is the item's too (GitHub: `<li>a\n<img alt="i"></li>`): at its text.
    func testAPictureInTheItemsFirstParagraphStartsAtItsText() throws {
        let blocks = parse("- a\n  ![i](pic.png)\n- b")
        XCTAssertEqual(kinds(blocks), ["text", "image", "text"])
        XCTAssertEqual(blocks[1].listIndent, try itemTextX(blocks[0]), accuracy: 0.01)
    }

    /// Zoom: the indent of every kind is the item's text x at the parse's
    /// zoom, as for code (`ListContentTests.testTheIndentFollowsTheItemAtEveryZoom`).
    func testTheIndentFollowsTheItemAtEveryZoom() throws {
        for scale: CGFloat in [1, 1.5, 2] {
            let blocks = parse("- item\n\n  > quote\n\n  | a |\n  |---|\n  | 1 |", fontScale: scale)
            let itemX = try itemTextX(blocks[0])
            XCTAssertGreaterThan(itemX, 16 * scale)
            for block in blocks.dropFirst() { XCTAssertEqual(block.listIndent, itemX, accuracy: 0.01, block.id) }
        }
    }

    /// Print moves every owned block in by the item's text x as the window
    /// does (`MarkdownRenderer.printedListIndent`: the window's inset,
    /// gutter included — print draws the item's text there since 1.17,
    /// T3a; until then it left the gutter out, rewritten on purpose) — the
    /// same number for each kind.
    func testEveryPrintedBlockUnderAnItemLinesUpWithThePrintedText() throws {
        let blocks = MarkdownBlockParser(colorScheme: .light).parse("1. Step\n\n   > quote\n\n   | a |\n   |---|\n   | 1 |")
        let itemX = try XCTUnwrap(paragraphs(blocks[0]).last?.style?.headIndent)
        for block in blocks.dropFirst() {
            XCTAssertEqual(MarkdownRenderer.printedListIndent(block.listIndent), itemX, accuracy: 0.01, block.id)
        }
    }

    // MARK: - Definition lists

    /// A definition list (PHP Markdown Extra, not GitHub's: there it is the
    /// item's paragraph `Term : def`) written under an item is the item's,
    /// like every other block it owns: it starts at the item's text — the
    /// term there, the definition its own indent further in — and is
    /// measured in the item's column; on paper too (`printedListIndent`).
    /// Until 1.17 it sat at the margin under the bullet (the term printed at
    /// x 0.5). At the margin it is where it was. (Under an item whose text
    /// starts four or more columns in see
    /// `testADefinitionListIsReadInsideEveryItem`.)
    func testADefinitionListUnderAnItemStartsAtItsText() throws {
        let laterItems = (2...10).map { "\($0). x" }.joined(separator: "\n")
        for markdown in ["- item\n\n  Term\n  : \(wrappingWords)",
                         "1. item\n\n   Term\n   : \(wrappingWords)\n\n\(laterItems)"] {
            let blocks = parse(markdown)
            XCTAssertEqual(Array(kinds(blocks).prefix(2)), ["text", "text"], markdown)
            guard blocks.count >= 2 else { continue }
            let itemX = try XCTUnwrap(paragraphs(blocks[0]).last?.style?.headIndent)
            XCTAssertGreaterThan(blocks[1].listIndent, 0, markdown)
            XCTAssertEqual(blocks[1].listIndent, itemX, accuracy: 0.01, markdown)
            let lines = try paragraphs(blocks[1])
            XCTAssertEqual(lines.first?.text, "Term", markdown)
            XCTAssertNil(lines.first?.style, "the term keeps no indent of its own: the row is moved")
            // Measured in the item's column, as the view lays it out.
            for width: CGFloat in [400, 260] {
                let inset = BlockLayout.ListInset.leading(listIndent: blocks[1].listIndent, contentWidth: width)
                XCTAssertEqual(measure(blocks, width: width).table.heights[1],
                               measure([blocks[1].withListIndent(0)], width: width - inset).table.heights[0],
                               "\(markdown.prefix(8)) at \(width)")
            }
        }
        // Print's parse: the term lines up with the item's text, where
        // print draws it as the window does (T3a).
        let printed = MarkdownBlockParser(colorScheme: .light).parse("1. Step\n\n   Term\n   : def")
        let printedItemX = try XCTUnwrap(paragraphs(printed[0]).last?.style?.headIndent)
        XCTAssertEqual(MarkdownRenderer.printedListIndent(printed[1].listIndent), printedItemX, accuracy: 0.01)
        XCTAssertEqual(parse("Term\n: def")[0].listIndent, 0)
        XCTAssertEqual(parse("- item\n\nTerm\n: def").last?.listIndent, 0, "not the item's: at the margin")
        // A group at the margin after the item's group is not the item's: a
        // list of its own there (until 1.17 the one list took both groups,
        // which did not show while it all sat at the margin). Two groups in
        // the item stay one list at its text.
        let split = parse("- item\n\n  A\n  : a\n\nMargin\n: m")
        XCTAssertEqual(kinds(split), ["text", "text", "text"])
        let itemX = try XCTUnwrap(paragraphs(split[0]).first?.style?.headIndent)
        XCTAssertEqual(split[1].listIndent, itemX, accuracy: 0.01)
        XCTAssertEqual(try paragraphs(split[1]).map(\.text), ["A", "    a"])
        XCTAssertEqual(split[2].listIndent, 0)
        XCTAssertEqual(try paragraphs(split[2]).first?.text, "Margin")
        let both = parse("- item\n\n  A\n  : a\n\n  B\n  : b")
        XCTAssertEqual(kinds(both), ["text", "text"])
        XCTAssertEqual(both[1].listIndent, itemX, accuracy: 0.01)
        XCTAssertEqual(try paragraphs(both[1]).map(\.text).filter { !$0.isEmpty }, ["A", "    a", "B", "    b"])
    }

    /// The `: ` of a definition may stand up to three columns past the
    /// content column of the item it is in (`ListNesting`), as at the margin
    /// it may stand up to three columns in. Until 1.17 the three columns
    /// were counted from the margin, so under `10.`, `100.` or a nested
    /// bullet — whose text starts four or more columns in — the definition
    /// was the item's paragraph text, `: def` and all.
    func testADefinitionListIsReadInsideEveryItem() throws {
        let laterItems = (11...12).map { "\($0). x" }.joined(separator: "\n")
        let cases = [
            "10. item\n\n    Term\n    : def\n\n\(laterItems)",
            "100. item\n\n     Term\n     : def",
            "- a\n  - nested\n\n    Term\n    : def",
            "- a\n  - b\n    - c\n\n      Term\n      : def",
            "1. - inner\n\n     Term\n     : def",              // the inner item of a line
            "10. item\n\n    Term\n      : def",                // two columns past the item's text
            "- a\n\t- nested\n\n\t  Term\n\t  : def",           // a tab, as the nesting counts it (column 4)
        ]
        for markdown in cases {
            let blocks = parse(markdown)
            guard let list = blocks.firstIndex(where: { (try? paragraphs($0).first?.text) == "Term" }) else {
                XCTFail("no definition list: \(markdown.debugDescription)"); continue
            }
            XCTAssertEqual(try paragraphs(blocks[list]).map(\.text).filter { !$0.isEmpty }, ["Term", "    def"],
                           markdown.debugDescription)
            // At the text of the item it is in: the last item line above it.
            let itemX = try XCTUnwrap(paragraphs(blocks[list - 1]).last?.style?.headIndent)
            XCTAssertEqual(blocks[list].listIndent, itemX, accuracy: 0.01, markdown.debugDescription)
        }
        // Further definitions and groups of the item's list stay in it.
        let long = parse("10. item\n\n    A\n    : one\n    : two\n\n    B\n    : three")
        XCTAssertEqual(try paragraphs(long[1]).map(\.text).filter { !$0.isEmpty },
                       ["A", "    one", "    two", "B", "    three"])
        // The list counts on past it: <ol start="10">…<li>11.</li>
        let counted = parse("10. item\n\n    Term\n    : def\n\n11. next")
        XCTAssertEqual(try paragraphs(try XCTUnwrap(counted.last)).first?.text, "11. next")
        // What is not a definition stays text: four columns past the item's
        // text (its continuation), a `: ` with no term above, and a `: `
        // line is no term of the one below it.
        for markdown in ["10. item\n\n    Term\n        : def", "10. item\n\n    : x", "10. item\n\n    : x\n    : y",
                         "Term\n    : def"] {
            XCTAssertFalse(try parse(markdown).contains { try paragraphs($0).contains { $0.text.hasPrefix("    x")
                || $0.text.hasPrefix("    def") || $0.text.hasPrefix("    y") } },
                           markdown.debugDescription)
        }
        // One or two dashes under it leave the item's list as at the margin.
        let dashed = parse("10. item\n\n    Term\n    : def\n    --")
        XCTAssertFalse(dashed.contains { if case .heading = $0.content { return true }; return false })
    }

    /// Definition lists inside thousands of items — under wide numbers and
    /// under nested bullets — are read in one pass (`CostScaling`): the
    /// item's column is asked of the nesting only for a `: ` line four or
    /// more columns in, and each list is scanned once.
    func testDefinitionListsInsideItemsAreReadInLinearTime() {
        let parser = MarkdownBlockParser(theme: theme)
        let items = CostScaling.compare(small: 150, limit: 24) { n in
            let markdown = (1...n).map { "\($0 + 9). item\n\n    Term\n    : def\n\n    - nested\n\n      T\n      : d" }
                .joined(separator: "\n\n")
            return { _ = parser.parse(markdown) }
        }
        XCTAssertLessThanOrEqual(items.ratio, 24, "\(items) (quadratic would be ~64×)")
    }

    // MARK: - Rules

    /// GitHub: `- a⏎⏎  ---⏎- b` → `<li><p>a</p><hr></li><li><p>b</p></li>`,
    /// `9. a⏎⏎   ---⏎⏎10. b` → `<ol start="9"><li><p>a</p><hr></li><li>…b…</li></ol>`:
    /// the rule is the item's. It starts at the item's text — placed as an
    /// item paragraph (one indent unit in the characters, the item's x in
    /// the paragraph style) — and stays one clipped line (constraints,
    /// "Dash rules never wrap"). At the margin it is the rule it was.
    func testARuleInAnItemStartsAtTheItemsText() throws {
        let rule = String(repeating: "─", count: 32)
        let spaces = ("    " as NSString).size(withAttributes: [.font: theme.fonts.appKit(size: 14)]).width
        for markdown in ["- a\n\n  ---\n- b", "9. a\n\n   ---\n\n10. b"] {
            let lines = try parse(markdown).flatMap { try paragraphs($0) }
            let drawn = try XCTUnwrap(lines.first { $0.text.contains("─") }, markdown)
            XCTAssertEqual(drawn.text, "    " + rule, markdown)
            let style = try XCTUnwrap(drawn.style, markdown)
            let itemX = try XCTUnwrap(lines.first?.style).headIndent
            XCTAssertEqual(style.headIndent, itemX, accuracy: 0.01, markdown)
            XCTAssertEqual(style.firstLineHeadIndent + spaces, itemX, accuracy: 0.01, markdown)
            XCTAssertEqual(style.lineBreakMode, .byClipping, markdown)
        }
        // Laid out in a column narrower than the rule: one line, from the item's text.
        let blocks = parse("- a\n\n  ---\n- b")
        let block = try XCTUnwrap(blocks.first { try paragraphs($0).contains { $0.text.contains("─") } })
        let string = try XCTUnwrap(measure(blocks, width: 120).converted[block.id])
        let storage = NSTextStorage(attributedString: string)
        let layout = NSLayoutManager()
        let container = NSTextContainer(size: NSSize(width: 120, height: CGFloat.greatestFiniteMagnitude))
        container.lineFragmentPadding = 0
        layout.addTextContainer(container)
        storage.addLayoutManager(layout)
        let dashes = (string.string as NSString).range(of: rule)
        let first = layout.glyphIndexForCharacter(at: dashes.location)
        let last = layout.glyphIndexForCharacter(at: NSMaxRange(dashes) - 1)
        XCTAssertEqual(layout.lineFragmentRect(forGlyphAt: first, effectiveRange: nil),
                       layout.lineFragmentRect(forGlyphAt: last, effectiveRange: nil), "one line")
        XCTAssertEqual(layout.location(forGlyphAt: first).x, try itemTextX(blocks[0]), accuracy: 0.6)

        let margin = try parse("a\n\n---").flatMap { try paragraphs($0) }.last
        XCTAssertEqual(margin?.text, rule)
        XCTAssertEqual(margin?.style?.headIndent, 0)
        XCTAssertEqual(margin?.style?.lineBreakMode, .byClipping)
    }

    // MARK: - Nested markers on one line, empty items

    /// Where the glyph of `needle`'s first character is drawn in `block`'s
    /// text, laid out as the measurer converted it (wide column: one line each).
    private func drawnX(of needle: String, in block: MarkdownBlock) throws -> CGFloat {
        let width: CGFloat = 2000
        let string = try XCTUnwrap(measure([block], width: width).converted[block.id])
        let storage = NSTextStorage(attributedString: string)
        let layout = NSLayoutManager()
        let container = NSTextContainer(size: NSSize(width: width, height: CGFloat.greatestFiniteMagnitude))
        container.lineFragmentPadding = 0
        layout.addTextContainer(container)
        storage.addLayoutManager(layout)
        let found = (string.string as NSString).range(of: needle)
        XCTAssertNotEqual(found.location, NSNotFound, needle)
        let glyphs = layout.glyphRange(forCharacterRange: NSRange(location: found.location, length: 1),
                                       actualCharacterRange: nil)
        return layout.boundingRect(forGlyphRange: glyphs, in: container).minX
    }

    /// The owner of a block is the item whose content it is, read through
    /// `ownedItem` and `listItemColumn` like a paragraph's (one path), so a
    /// block under the INNER item of nested markers on one line, or under an
    /// item whose text starts on the next line, starts where that item's
    /// text is drawn. GitHub (2026-11-26):
    /// `- - xxx⏎  - yyy⏎⏎    > quote` → `<ul><li><ul><li><p>xxx</p></li><li><p>yyy</p><blockquote>…</li></ul></li></ul>`;
    /// `1. - xxx⏎⏎     | a | b |…` → `<ol><li><ul><li><p>xxx</p><table>…</li></ul></li></ol>`;
    /// `-⏎  ttt⏎⏎  > quote` → `<ul><li><p>ttt</p><blockquote>…</li></ul>`;
    /// `2.⏎   ttt⏎⏎   > quote` → `<ol start="2"><li><p>ttt</p><blockquote>…</li></ol>`.
    func testABlockUnderAnInnerOrAnEmptyItemStartsAtItsDrawnText() throws {
        let cases: [(markdown: String, text: String, kind: String)] = [
            ("- - xxx\n\n    ```\n    code\n    ```", "xxx", "code"),
            ("- - xxx\n  - yyy\n\n    > quote", "yyy", "blockquote"),
            ("1. - xxx\n\n     | a | b |\n     |---|---|\n     | 1 | 2 |", "xxx", "table"),
            ("-\n  ttt\n\n  > quote", "ttt", "blockquote"),
            ("2.\n   ttt\n\n   > quote", "ttt", "blockquote"),
            ("-\n  ttt\n\n  ```\n  code\n  ```", "ttt", "code"),
        ]
        for (markdown, text, kind) in cases {
            let blocks = parse(markdown)
            XCTAssertEqual(kinds(blocks), ["text", kind], markdown)
            guard blocks.count == 2 else { continue }
            XCTAssertGreaterThan(blocks[1].listIndent, 0, markdown)
            XCTAssertEqual(blocks[1].listIndent, try drawnX(of: text, in: blocks[0]), accuracy: 0.01, markdown)
        }
        // The inner item's text, not the outer one's: further in than `- x`'s.
        let outer = try drawnX(of: "xxx", in: parse("- xxx")[0])
        XCTAssertGreaterThan(parse("- - xxx\n\n    > quote")[1].listIndent, outer + 1)
    }
}
