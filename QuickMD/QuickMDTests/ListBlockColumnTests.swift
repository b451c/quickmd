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
}
