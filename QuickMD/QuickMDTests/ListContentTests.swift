import XCTest
import SwiftUI
import AppKit

/// Blocks a list item owns (v1.15, `ListNesting`): an indented or fenced code
/// block under an item is a code block drawn at the item's text, a second
/// paragraph of the item starts there too, and the list's numbering and
/// marker alignment go on past them. Expected structures come from GitHub's
/// renderer (`gh api markdown -f mode=gfm`); the relevant HTML is quoted at
/// each test.
final class ListContentTests: XCTestCase {

    private let theme = MarkdownTheme.cached(for: .light)

    private func parse(_ markdown: String, fontScale: CGFloat = 1.0) -> [MarkdownBlock] {
        MarkdownBlockParser(theme: theme, fontScale: fontScale).parse(markdown)
    }

    private func measure(_ blocks: [MarkdownBlock], width: CGFloat = 640) -> MeasuredBlocks {
        BlockHeightMeasurer.measure(blocks: blocks, theme: theme, fontScale: 1, contentWidth: width,
                                    math: MathRendering(inlineImage: { _, _, _ in NSImage(size: NSSize(width: 24, height: 12)) },
                                                        displayHeight: { _, _, _ in 40 }))
    }

    /// The shape of the block list: `T:` + text, `C(indent):` + code.
    private func shape(_ blocks: [MarkdownBlock]) -> [String] {
        blocks.map { block in
            switch block.content {
            case .text(let attributed): return "T:" + String(attributed.characters)
            case .codeBlock(let code, let language):
                return "C" + (language.isEmpty ? "" : "[\(language)]") + (block.listIndent > 0 ? ">" : "") + ":" + code
            default: return block.id
            }
        }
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

    /// A text block's rendered string.
    private func text(of block: MarkdownBlock) -> AttributedString? {
        if case .text(let attributed) = block.content { return attributed }
        return nil
    }

    /// Where the item text of a text block's FIRST paragraph (a list item)
    /// starts — wrapped lines hang there, the first line's text too.
    private func itemTextX(_ block: MarkdownBlock) throws -> CGFloat {
        try XCTUnwrap(paragraphs(block).first?.style?.headIndent)
    }

    // MARK: - Indented code

    /// ```
    /// 1. Step one
    ///
    ///        indented code under the item
    ///
    /// 2. Step two
    /// ```
    /// GitHub: `<ol><li><p>Step one</p><pre><code>indented code under the item
    /// </code></pre></li><li><p>Step two</p></li></ol>`
    func testIndentedCodeUnderAnItemIsACodeBlockAtTheItemText() throws {
        let blocks = parse("1. Step one\n\n       indented code under the item\n\n2. Step two")
        XCTAssertEqual(shape(blocks), ["T:1. Step one", "C>:indented code under the item", "T:2. Step two"])
        XCTAssertEqual(blocks.map(\.sourceLine), [0, 2, 4])
        let itemX = try itemTextX(blocks[0])
        XCTAssertEqual(blocks[1].listIndent, itemX, accuracy: 0.01)
        // The numbering and the marker alignment go on past the code.
        XCTAssertEqual(try itemTextX(blocks[2]), itemX, accuracy: 0.01)
    }

    /// A bullet, a task item, a wide marker gap and a tab all count from the
    /// item's CONTENT column. GitHub (each): `<li>…<pre><code>…</code></pre></li>`,
    /// the tab case's code keeping the one column the tab left: `<code> tab-indented code`.
    func testIndentedCodeCountsFromTheContentColumn() throws {
        let bullet = parse("- item one\n\n      code under bullet\n- item two")
        XCTAssertEqual(shape(bullet), ["T:• item one", "C>:code under bullet", "T:• item two"])
        XCTAssertEqual(bullet[1].listIndent, try itemTextX(bullet[0]), accuracy: 0.01)

        let task = parse("- [ ] task one\n\n      code under a task item\n\n- [x] task two")
        XCTAssertEqual(shape(task), ["T:☐ task one", "C>:code under a task item", "T:☑ task two"])
        XCTAssertEqual(task[1].listIndent, try itemTextX(task[0]), accuracy: 0.01)

        let wide = parse("-   wide item\n\n        code under wide item (8 spaces)")
        XCTAssertEqual(shape(wide).last, "C>:code under wide item (8 spaces)")

        let tab = parse("1. Step one\n\n\t    tab-indented code\n\n2. Step two")
        XCTAssertEqual(shape(tab), ["T:1. Step one", "C>: tab-indented code", "T:2. Step two"])
    }

    /// Two columns short of the code indent: a paragraph of the item.
    /// GitHub: `<li><p>Step one</p><p>five spaces only (2 past content)</p></li>`
    func testLessThanFourColumnsPastTheContentIsAParagraphOfTheItem() throws {
        let blocks = parse("1. Step one\n\n     five spaces only (2 past content)\n\n2. Step two")
        XCTAssertEqual(blocks.count, 3)
        XCTAssertFalse(shape(blocks).contains { $0.hasPrefix("C") })
        XCTAssertEqual(try paragraphs(blocks[1]).first?.text, "    five spaces only (2 past content)")
    }

    /// An indented line right after the item's text continues it (an
    /// indented code block cannot interrupt a paragraph).
    /// GitHub: `<li>item text<br>indented continuation, not code</li>`
    func testAnIndentedLineAfterItemTextIsNotCode() {
        let blocks = parse("- item text\n      indented continuation, not code\n- next")
        XCTAssertEqual(shape(blocks), ["T:• item text indented continuation, not code\n• next"])
    }

    /// Blank lines inside the code are code; the trailing one is not, and the
    /// list goes on after it.
    /// GitHub: `<pre><code>line one\n\nline three after blank\n</code></pre></li><li><p>Next</p>`
    func testBlankLinesInsideIndentedCodeAreCode() {
        let blocks = parse("1. Step\n\n       line one\n\n       line three after blank\n2. Next")
        XCTAssertEqual(shape(blocks), ["T:1. Step", "C>:line one\n\nline three after blank", "T:2. Next"])
        XCTAssertEqual(blocks.map(\.sourceLine), [0, 2, 5])
    }

    /// Inside indented code a fence, a heading or an item marker is code.
    func testIndentedCodeTakesMarkersLiterally() {
        let blocks = parse("- item\n\n      ```\n      # not a heading\n      - not an item\n\n- next")
        XCTAssertEqual(shape(blocks), ["T:• item", "C>:```\n# not a heading\n- not an item", "T:• next"])
    }

    // MARK: - Fenced code

    /// GitHub: `<li><p>Step two</p><div class="highlight highlight-source-shell"><pre>fenced code inside the item</pre></div><p>A second paragraph of the same item.</p></li>`
    func testFencedCodeInsideAnItemIsAtTheItemText() throws {
        let blocks = parse("""
        1. Step one
        2. Step two

           ```sh
           fenced code inside the item
           ```

           A second paragraph of the same item.

        3. Step three
        """)
        XCTAssertEqual(shape(blocks), ["T:1. Step one\n2. Step two", "C[sh]>:fenced code inside the item",
                                       "T:    A second paragraph of the same item.", "T:3. Step three"])
        let itemX = try itemTextX(blocks[0])
        XCTAssertEqual(blocks[1].listIndent, itemX, accuracy: 0.01)
        XCTAssertEqual(try itemTextX(blocks[3]), itemX, accuracy: 0.01)

        // Tight: right under the item line. GitHub: `<li>item one\n<pre><code>…`
        let tight = parse("- item one\n  ```\n  code right after the item line\n  ```\n- item two")
        XCTAssertEqual(shape(tight), ["T:• item one", "C>:code right after the item line", "T:• item two"])
        XCTAssertEqual(tight[1].listIndent, try itemTextX(tight[0]), accuracy: 0.01)
    }

    /// A fence indented less than the item's content column is not in it:
    /// GitHub ends the list (`<ol><li>Step one</li></ol><pre><code>…`), so
    /// the code stays at the margin.
    func testAFenceShortOfTheContentColumnIsNotTheItems() {
        let blocks = parse("1. Step one\n\n  ```\n  fence indented 2 under a 3-wide marker\n  ```\n\n2. Step two")
        XCTAssertEqual(shape(blocks)[1], "C:fence indented 2 under a 3-wide marker")
        XCTAssertEqual(blocks[1].listIndent, 0)
    }

    // MARK: - Nesting, numbering, the end of the list

    /// Code under the third level is at the third level's text, and that
    /// level's numbering goes on after it.
    /// GitHub: `<ul><li>level one<ul><li>level two<ol><li><p>level three ordered</p><pre><code>…</code></pre></li><li><p>level three again</p>…`
    func testCodeUnderTheThirdLevelIsAtThatLevelsText() throws {
        let blocks = parse("""
        - level one
          - level two
            1. level three ordered

                   code under level three

            2. level three again
          - level two again
        - level one again
        """)
        XCTAssertEqual(blocks.count, 3)
        XCTAssertEqual(shape(blocks)[1], "C>:code under level three")
        let first = try paragraphs(blocks[0])
        XCTAssertEqual(first.last?.text, "        1. level three ordered")
        let levelThreeX = try XCTUnwrap(first.last?.style?.headIndent)
        XCTAssertEqual(blocks[1].listIndent, levelThreeX, accuracy: 0.01)
        XCTAssertEqual(try itemTextX(blocks[2]), levelThreeX, accuracy: 0.01)
        // Deeper than the first level's text, as on GitHub.
        XCTAssertGreaterThan(blocks[1].listIndent, try XCTUnwrap(first.first?.style?.headIndent))
    }

    /// GitHub: `<ol start="8"><li><p>Eight</p><pre><code>code</code></pre></li><li><p>Nine</p></li><li><p>Ten</p></li></ol>`
    /// — one list: "8." and "9." hang under "10."'s width like a list without code.
    func testNumberingAndAlignmentContinueAcrossTheCode() throws {
        let blocks = parse("8. Eight\n\n   ```\n   code\n   ```\n\n9. Nine\n10. Ten")
        XCTAssertEqual(shape(blocks), ["T:8. Eight", "C>:code", "T:9. Nine\n10. Ten"])
        let hangs = try (paragraphs(blocks[0]) + paragraphs(blocks[2])).map { try XCTUnwrap($0.style?.headIndent) }
        XCTAssertEqual(Set(hangs).count, 1, "\(hangs)")
        XCTAssertEqual(blocks[1].listIndent, hangs[0], accuracy: 0.01)
    }

    /// A paragraph at the margin ends the list; what follows is not the
    /// list's. GitHub: `…</li></ol><p>Paragraph that ends the list.</p><ol start="2">`
    func testAParagraphAtTheMarginEndsTheList() throws {
        let blocks = parse("1. Step one\n\n   ```\n   code in item\n   ```\n\nParagraph that ends the list.\n\n2. Step two")
        XCTAssertEqual(shape(blocks)[2], "T:Paragraph that ends the list.")
        XCTAssertNil(try paragraphs(blocks[2]).first?.style)
        XCTAssertGreaterThan(blocks[1].listIndent, 0)

        // After the code, an unindented line is not lazy: the list is over.
        // GitHub: `…</li></ol><p>not indented after code<br>2. Next</p>`
        let lazy = parse("1. Step\n\n   ```\n   code\n   ```\nnot indented after code\n2. Next")
        XCTAssertEqual(shape(lazy).last, "T:not indented after code 2. Next")
        XCTAssertNil(try paragraphs(lazy[2]).first?.style)
    }

    // MARK: - Paragraphs of an item

    /// GitHub: `<li><p>item one</p><p>second paragraph of item one</p></li>`.
    /// Drawn at the item's text (every line: wrapped ones hang there too); the
    /// characters carry one indent unit more than the item for print/PDF and
    /// copy, as a nested item's do.
    func testASecondParagraphStartsAtTheItemText() throws {
        let blocks = parse("- item one\n\n  second paragraph of item one that is long enough to wrap "
                           + String(repeating: "and wrap ", count: 30) + "\n\n- item two")
        XCTAssertEqual(blocks.count, 3)
        let paragraph = try XCTUnwrap(paragraphs(blocks[1]).first)
        XCTAssertTrue(paragraph.text.hasPrefix("    second paragraph"))
        let itemX = try itemTextX(blocks[0])
        let style = try XCTUnwrap(paragraph.style)
        XCTAssertEqual(style.headIndent, itemX, accuracy: 0.01)
        let spaces = ("    " as NSString).size(withAttributes: [.font: theme.fonts.appKit(size: 14)]).width
        XCTAssertEqual(style.firstLineHeadIndent + spaces, itemX, accuracy: 0.01)

        // The text is laid out at the item's x: the first glyph of the words.
        let measured = measure(blocks)
        let string = try XCTUnwrap(measured.converted[blocks[1].id])
        let storage = NSTextStorage(attributedString: string)
        let layout = NSLayoutManager()
        let container = NSTextContainer(size: NSSize(width: 640, height: CGFloat.greatestFiniteMagnitude))
        container.lineFragmentPadding = 0
        layout.addTextContainer(container)
        storage.addLayoutManager(layout)
        let wordStart = (string.string as NSString).range(of: "second").location
        let x = layout.location(forGlyphAt: layout.glyphIndexForCharacter(at: wordStart)).x
            + layout.lineFragmentRect(forGlyphAt: 0, effectiveRange: nil).minX
        XCTAssertEqual(x, itemX, accuracy: 0.6)
        let wrapped = layout.lineFragmentUsedRect(forGlyphAt: layout.glyphIndexForCharacter(at: string.length - 1),
                                                  effectiveRange: nil)
        XCTAssertEqual(wrapped.minX, itemX, accuracy: 0.6)
    }

    /// A paragraph outside any list is untouched (its leading spaces are no
    /// text since 1.17, `paragraphStart`: `<p>indented paragraph</p>`).
    func testAParagraphOutsideAListHasNoItemColumn() throws {
        let blocks = parse("Intro.\n\n  indented paragraph\n\n- item")
        XCTAssertNil(try paragraphs(blocks[1]).first?.style)
        XCTAssertEqual(try paragraphs(blocks[1]).first?.text, "indented paragraph")
    }

    /// A line after a hard break is more of the item's paragraph, so the
    /// next ordered item is an item, not text. GitHub (gfm and markdown):
    /// `<ol><li>item 1<br>line two</li><li>item 2</li></ol>`; a plain
    /// paragraph keeps `2.` as text: `<p>para<br>line two\n2. not an item</p>`.
    func testAHardBreakInsideAnItemKeepsTheNextItem() throws {
        let blocks = parse("1. item 1  \n   line two\n2. item 2")
        XCTAssertEqual(blocks.count, 1)
        let lines = DrawnLines.of(blocks.first)
        XCTAssertEqual(lines.map(\.text), ["1. item 1", "line two", "2. item 2"])
        // The break's line is the item's own, at the item's text.
        DrawnLines.assertBreaks(Array(lines.prefix(2)), ["1. item 1", "line two"],
                                column: try XCTUnwrap(DrawnLines.x(of: "item 1", in: try XCTUnwrap(text(of: blocks[0])))))
        XCTAssertNotEqual(lines.last?.paragraph, lines.first?.paragraph, "the next item")
        // After a hard break in a paragraph, an item that may not interrupt
        // it is that paragraph's text.
        DrawnLines.assertBreaks(DrawnLines.of(parse("para  \nline two\n2. not an item").first),
                                ["para", "line two 2. not an item"])
    }

    /// Twelve items of four hard-broken lines are cut into two rows
    /// (`textChunkLineLimit`): every item is one, and "8."/"9." above and
    /// below the cut hang under "12."'s width like the rest.
    func testHardBrokenItemsCutIntoRowsKeepOneTextEdge() throws {
        // Enough lines to be cut into rows (`textChunkLineLimit` drawn lines
        // each, between items: a hard-broken item is never cut).
        let count = MarkdownBlockParser.textChunkLineLimit + 10
        let markdown = (1...count).map { "\($0). item \($0)  \n   line two  \n   line three  \n   line four" }
            .joined(separator: "\n")
        let blocks = parse(markdown)
        XCTAssertGreaterThan(blocks.count, 1)
        XCTAssertEqual(blocks.map(\.joinsPrevious), [false] + Array(repeating: true, count: blocks.count - 1))
        let items = try blocks.flatMap { try paragraphs($0) }.filter { $0.text.first?.isNumber == true }
        XCTAssertEqual(items.count, count)
        XCTAssertEqual(Set(items.map { $0.style?.headIndent ?? -1 }).count, 1)
        // Every row starts at an item; every line after a break, in every
        // row, at the one text edge.
        let edge = try XCTUnwrap(DrawnLines.x(of: "item 1", in: try XCTUnwrap(text(of: blocks[0]))))
        for block in blocks {
            let lines = DrawnLines.of(block)
            XCTAssertLessThanOrEqual(lines.count, MarkdownBlockParser.textChunkLineLimit)
            let first = try XCTUnwrap(lines.first?.text)
            XCTAssertNotNil(first.wholeMatch(of: /\d+\. item \d+/), first)
            let number = String(first.prefix { $0.isNumber })
            XCTAssertEqual(try XCTUnwrap(DrawnLines.x(of: "item \(number)", in: try XCTUnwrap(text(of: block)))),
                           edge, accuracy: 0.01)
        }
        let broken = blocks.flatMap { DrawnLines.of($0) }.filter { $0.text.hasPrefix("line") }
        XCTAssertEqual(broken.count, 3 * count)
        for line in broken { XCTAssertEqual(line.x, edge, accuracy: 0.01, "\(line)") }
    }

    // MARK: - Measurer, rhythm

    /// The measurer lays the code out at the width the view gives it: the
    /// column less the list indent (the view pads by it).
    func testIndentedCodeIsMeasuredAtTheNarrowerWidth() throws {
        let long = String(repeating: "x", count: 300)
        let blocks = parse("1. Step\n\n   ```\n   \(long)\n   ```")
        let code = blocks[1]
        XCTAssertGreaterThan(code.listIndent, 0)
        let atItem = measure(blocks, width: 200).table.heights[1]
        let flat = code.withListIndent(0)
        let atNarrowerColumn = measure([flat], width: 200 - code.listIndent).table.heights[0]
        XCTAssertEqual(atItem, atNarrowerColumn)
        XCTAssertGreaterThan(atItem, measure([flat], width: 200).table.heights[0])
        XCTAssertEqual(BlockLayout.Code.textWidth(contentWidth: 200, listIndent: code.listIndent),
                       200 - code.listIndent - 2 * BlockLayout.Code.horizontalPadding)
    }

    /// No new rhythm numbers: list text → code in the item → list text has
    /// the same gaps as paragraph → code → paragraph (`blockMargin`, edge to
    /// edge — text → box and box → text).
    func testGapsAroundCodeInAnItemAreTheTextBoxPairs() {
        let inItem = measure(parse("1. Step one\n\n       code\n\n2. Step two")).table.spacingAbove
        let flat = measure(parse("Step one\n\n```\ncode\n```\n\nStep two")).table.spacingAbove
        XCTAssertEqual(inItem.count, 3)
        XCTAssertEqual(inItem[1], flat[1], accuracy: 0.01)
        XCTAssertEqual(inItem[2], flat[2], accuracy: 0.01)
    }

    /// Zoom: the indent is in points at the parse's scale — the item's text
    /// x at that zoom (not 1.5 × the 100 % value: marker widths do not scale
    /// linearly with the font size).
    func testTheIndentFollowsTheItemAtEveryZoom() throws {
        let markdown = "- item\n\n      code"
        for scale: CGFloat in [1, 1.5, 2] {
            let blocks = parse(markdown, fontScale: scale)
            XCTAssertEqual(blocks[1].listIndent, try itemTextX(blocks[0]), accuracy: 0.01)
            XCTAssertGreaterThan(blocks[1].listIndent, 16 * scale)
        }
    }

    // MARK: - Review fixes

    /// An image line is paragraph text (CommonMark): the item's paragraph
    /// goes on, so a deeper line after it is more text, not code.
    /// GitHub: `<li>item\n<a…><img alt="i"…></a>\nmore text</li>`
    func testAnImageLineKeepsTheItemsParagraphOpen() throws {
        for image in ["![i](https://x.org/a.png)", "<img src=\"https://x.org/a.png\" alt=\"i\">"] {
            let blocks = parse("- item\n  \(image)\n      more text")
            XCTAssertFalse(shape(blocks).contains { $0.hasPrefix("C") }, image)
            let last = try XCTUnwrap(paragraphs(try XCTUnwrap(blocks.last)).first)
            XCTAssertEqual(last.text, "    more text", image)
            XCTAssertEqual(last.style?.headIndent ?? -1, try itemTextX(blocks[0]), accuracy: 0.01, image)
        }
    }

    /// Definitions in an item's indented code are code: nothing is defined.
    /// GitHub: `<pre><code>[ref]: https://example.com\n[^1]: note\n</code></pre>`
    /// and `<p>See [ref] and x[^1].</p>`
    func testDefinitionsInsideIndentedCodeStayCode() {
        let blocks = parse("1. Step\n\n       [ref]: https://example.com\n       [^1]: note\n\nSee [ref] and x[^1].")
        let shapes = shape(blocks)
        XCTAssertEqual(shapes.count, 3, "\(shapes)")    // no footnotes block
        XCTAssertEqual(shapes[1], "C>:[ref]: https://example.com\n[^1]: note")
        XCTAssertEqual(shapes[2], "T:See [ref] and x[^1].")
    }

    /// A link definition at the margin ends the list: the indented line
    /// after it is not the item's. GitHub: `<ul><li>a</li></ul><pre><code>  code`
    /// (top-level indented code, which QuickMD keeps as text — out of scope).
    /// GitHub: `<ul><li>a</li></ul><pre><code>  code` — the definition ends
    /// the list, so the line is top-level indented code (board 3, 1.17; it
    /// was text until then).
    func testALinkDefinitionAtTheMarginEndsTheList() {
        let blocks = parse("- a\n\n[x]: http://y\n\n      code")
        XCTAssertEqual(shape(blocks).last, "C:  code", "\(shape(blocks))")
    }

    /// A picture, a table, a quote or a formula under an item is the item's:
    /// it starts at the item's text (1.17, T4), code after it is still the
    /// item's code and the numbering goes on.
    /// GitHub: all of them and every `<pre><code>code after …` inside the
    /// first `<li>`, then `<li><p>Next</p></li>`.
    func testOtherBlocksUnderAnItemKeepTheListGoing() throws {
        let blocks = parse("""
        1. Step

           ![i](https://x.org/a.png)

               code after image

           | a | b |
           |---|---|
           | 1 | 2 |

               code after table

           > quote

               code after quote

           $$
           x
           $$

               code after math

        2. Next
        """)
        let codes = blocks.filter { if case .codeBlock = $0.content { return true }; return false }
        XCTAssertEqual(codes.count, 4, "\(shape(blocks))")
        let itemX = try itemTextX(blocks[0])
        for block in blocks.dropFirst().dropLast() { XCTAssertEqual(block.listIndent, itemX, accuracy: 0.01, block.id) }
        XCTAssertEqual(blocks.dropFirst().dropLast().map { $0.id.prefix(while: { $0 != "-" }) },
                       ["image", "code", "table", "code", "blockquote", "code", "math", "code"])
        let next = try XCTUnwrap(blocks.last)
        XCTAssertEqual(try paragraphs(next).first?.text, "2. Next")
        XCTAssertEqual(try itemTextX(next), itemX, accuracy: 0.01)
    }

    /// A diagram or svg fence under an item starts at the item's text, as a
    /// code fence does (1.17, O10 (b); until 1.16 both stayed at the margin).
    /// GitHub: `<li><p>item</p><div class="highlight highlight-source-mermaid">…</div>
    /// <div class="highlight highlight-text-xml-svg">…</div></li>` (it draws them as code).
    func testADiagramFenceUnderAnItemStartsAtTheItemText() throws {
        let blocks = parse("- item\n\n  ```mermaid\n  graph TD; A-->B\n  ```\n\n  ```svg\n  <svg/>\n  ```")
        XCTAssertEqual(blocks.map(\.id), ["text-0", "mermaid-1", "svg-2"])
        let itemX = try itemTextX(blocks[0])
        for block in blocks.dropFirst() { XCTAssertEqual(block.listIndent, itemX, accuracy: 0.01, block.id) }
    }

    /// The code box never moves in more than half the column, in the
    /// measurer and the view alike (one function), so a deep item in a
    /// narrow column still leaves the code a width.
    func testTheCodeIndentIsClampedToHalfTheColumn() {
        let deep = (0..<9).map { String(repeating: "  ", count: $0) + "- level \($0)" }.joined(separator: "\n")
        let blocks = parse(deep + "\n\n" + String(repeating: " ", count: 16 + 6) + "code", fontScale: 2)
        let code = try! XCTUnwrap(blocks.last)
        XCTAssertEqual(shape([code]).first, "C>:code")
        let width: CGFloat = 200
        XCTAssertGreaterThan(code.listIndent, width / 2)
        XCTAssertEqual(BlockLayout.ListInset.leading(listIndent: code.listIndent, contentWidth: width), width / 2)
        XCTAssertEqual(BlockLayout.Code.textWidth(contentWidth: width, listIndent: code.listIndent),
                       width / 2 - 2 * BlockLayout.Code.horizontalPadding)
        // The row is measured at that width: as a flat block at half the column.
        let flat = code.withListIndent(0)
        XCTAssertEqual(measure([code], width: width).table.heights[0],
                       measure([flat], width: width / 2).table.heights[0])
        XCTAssertEqual(BlockLayout.ListInset.leading(listIndent: 30, contentWidth: width), 30)
    }

    /// Print draws an item's text where the window does, gutter included
    /// (1.17, T3a, `PrintedText`): the code lines up with it there, by the
    /// window's inset — until 1.17 print had no gutter and the code sat at
    /// the item's characters, 16 pt further left (rewritten on purpose).
    func testPrintedIndentIsTheWindowsInset() throws {
        let blocks = MarkdownBlockParser(colorScheme: .light).parse("1. Step\n\n       code")
        let prefix = ("1. " as NSString).size(withAttributes: [.font: MarkdownTheme.exportTheme(for: .light).fonts.appKit(size: 14)]).width
        XCTAssertEqual(MarkdownRenderer.printedListIndent(blocks[1].listIndent), 16 + prefix, accuracy: 0.01)
        XCTAssertEqual(MarkdownRenderer.printedListIndent(blocks[1].listIndent),
                       BlockLayout.ListInset.leading(listIndent: blocks[1].listIndent, contentWidth: 532))
        XCTAssertEqual(MarkdownRenderer.printedListIndent(0), 0)
    }

    // MARK: - Numbering (#61): the first item's number starts the list

    /// Every list item's displayed marker, in document order, read from the
    /// rendered strings: the number of an ordered item, `•` for a bullet,
    /// `☐`/`☑` for a task. A deeper level opens `[`, a shallower one closes
    /// `]` — `1 [1 2] 2` is two items with two nested under the first.
    /// Brackets count distinct levels as seen (a stack), so a 4-space nest
    /// that the 2-column model draws two levels deeper is still one `[`.
    /// Lists that follow each other ("‖" in the spec) simply read on.
    private func markers(_ markdown: String) throws -> String {
        var out: [String] = []
        var levels: [Int] = []
        for block in parse(markdown) {
            for paragraph in try paragraphs(block) where paragraph.style != nil {
                let text = paragraph.text
                let spaces = text.prefix(while: { $0 == " " })
                let rest = text.dropFirst(spaces.count)
                let marker: String
                if let first = rest.first, "•☐☑".contains(first) {
                    marker = String(first)
                } else if let dot = rest.firstIndex(of: "."), !rest[..<dot].isEmpty,
                          rest[..<dot].allSatisfy(\.isNumber), rest[dot...].hasPrefix(". ") {
                    marker = String(rest[..<dot])
                } else {
                    continue    // a later paragraph of an item
                }
                let level = spaces.count / 4
                while let top = levels.last, top > level, levels.count > 1 { out.append("]"); levels.removeLast() }
                if let top = levels.last, level > top { out.append("["); levels.append(level) }
                if levels.isEmpty { levels.append(level) }
                out.append(marker)
            }
        }
        out.append(contentsOf: repeatElement("]", count: max(0, levels.count - 1)))
        return out.joined(separator: " ")
            .replacingOccurrences(of: "[ ", with: "[").replacingOccurrences(of: " ]", with: "]")
    }

    /// The text x (`headIndent`) of every ordered item paragraph, in order.
    private func orderedHangs(_ markdown: String) throws -> [CGFloat] {
        try parse(markdown).flatMap { try paragraphs($0) }
            .filter { $0.style != nil && $0.text.drop(while: { $0 == " " }).first?.isNumber == true }
            .map { try XCTUnwrap($0.style?.headIndent) }
    }

    /// GitHub (`gh api markdown -f mode=gfm`, 2026-11-17): `<ol>` with
    /// `start` = the first item's number and every later `<li>` one more.
    func testOrderedItemsCountUpFromTheFirstNumber() throws {
        // <ol><li>One</li><li>Two</li><li>Three</li></ol>
        XCTAssertEqual(try markers("1. One\n1. Two\n1. Three"), "1 2 3")
        // <ol start="5"><li>new list</li><li>starts here</li></ol> (the #61 report)
        XCTAssertEqual(try markers("  5.  new list\n  8.  starts here"), "5 6")
        // <ol start="0"><li>zero</li><li>again</li><li>x</li></ol>
        XCTAssertEqual(try markers("0. zero\n0. again\n5. x"), "0 1 2")
        // <ol start="3"><li>c</li><li>b</li><li>a</li></ol>
        XCTAssertEqual(try markers("3. c\n2. b\n1. a"), "3 4 5")
        // <ol start="10"><li>a</li><li>b</li><li>c</li></ol>
        XCTAssertEqual(try markers("10. a\n1. b\n1. c"), "10 11 12")
        // <ol start="7"><li>a</li><li>b</li></ol> — leading zeros drop
        XCTAssertEqual(try markers("007. a\n1. b"), "7 8")
        // <ol start="999999999"><li>a</li><li>b</li></ol>
        XCTAssertEqual(try markers("999999999. a\n1. b"), "999999999 1000000000")
        // <ol><li>a</li><li>b</li><li>c</li></ol> — `)` is drawn as `.`
        XCTAssertEqual(try markers("1) a\n1) b\n1) c"), "1 2 3")
        XCTAssertEqual(try parse("1) a\n1) b").flatMap { try paragraphs($0) }.map(\.text), ["1. a", "2. b"])
        // <ol><li>Intro</li><li>The year</li></ol>
        XCTAssertEqual(try markers("1. Intro\n1986. The year"), "1 2")
    }

    /// D3 (a): the other delimiter starts a new list.
    /// GitHub: `<ol><li>a</li><li>b</li></ol><ol start="3"><li>c</li><li>d</li></ol>`
    /// and `<ol><li>a</li><li>b</li></ol><ol><li>c</li><li>d</li></ol>`.
    func testTheOtherDelimiterStartsANewList() throws {
        XCTAssertEqual(try markers("1. a\n2. b\n3) c\n4) d"), "1 2 3 4")
        XCTAssertEqual(try markers("1. a\n1. b\n1) c\n1) d"), "1 2 1 2")
        // Its own hang too: "8. 9. 10." hang under "10. ", the new "1." under itself.
        let hangs = try orderedHangs("8. a\n8. b\n8. c\n1) d")
        XCTAssertEqual(hangs.count, 4)
        XCTAssertEqual(Set(hangs[0..<3]).count, 1, "\(hangs)")
        XCTAssertLessThan(hangs[3], hangs[0], "a new list: \(hangs)")
    }

    /// Nested lists count on their own.
    func testNestedListsCountOnTheirOwn() throws {
        // <ol><li>a<ol><li>a1</li><li>a2</li></ol></li><li>b<ol><li>b1</li></ol></li></ol>
        XCTAssertEqual(try markers("1. a\n   1. a1\n   1. a2\n1. b\n   1. b1"), "1 [1 2] 2 [1]")
        // <ol><li>a<ol><li>x</li><li>y</li></ol></li><li>b</li></ol>
        XCTAssertEqual(try markers("1. a\n    1. x\n    1. y\n1. b"), "1 [1 2] 2")
        // <ol><li>a<ol><li>x<ol><li>p</li><li>q</li></ol></li><li>y</li></ol></li><li>b</li></ol>
        XCTAssertEqual(try markers("1. a\n   1. x\n      1. p\n      1. q\n   1. y\n1. b"), "1 [1 [1 2] 2] 2")
    }

    /// What ends a list restarts the count; what an item holds does not.
    func testWhatEndsAListAndWhatKeepsItGoing() throws {
        // <ol><li>a</li><li>b</li></ol><p>para</p><ol><li>c</li><li>d</li></ol>
        XCTAssertEqual(try markers("1. a\n1. b\n\npara\n\n1. c\n1. d"), "1 2 1 2")
        // <ol start="8">…</ol><p>para</p><ol start="8">…</ol>
        XCTAssertEqual(try markers("8. a\n8. b\n\npara\n\n8. c\n8. d"), "8 9 8 9")
        // <ol><li>a</li></ol><ul><li>x</li></ul><ol><li>b</li></ol>
        XCTAssertEqual(try markers("1. a\n- x\n1. b"), "1 • 1")
        // <ol><li><p>a</p></li><li><p>b</p></li><li><p>c</p></li></ol>
        XCTAssertEqual(try markers("1. a\n\n1. b\n\n1. c"), "1 2 3")
        // <ol><li><p>a</p></li><li><p>b</p></li></ol>
        XCTAssertEqual(try markers("1. a\n\n\n1. b"), "1 2")
        // <ol><li><p>Step one</p><pre><code>code</code></pre></li><li><p>Step two</p><pre>…</li><li><p>Step three</p></li></ol>
        XCTAssertEqual(try markers("1. Step one\n\n       code\n\n1. Step two\n\n       more\n\n1. Step three"), "1 2 3")
        // <ol><li><p>a</p><pre><code>code</code></pre></li><li><p>b</p></li></ol>
        XCTAssertEqual(try markers("1. a\n\n   ```\n   code\n   ```\n\n1. b"), "1 2")
        // <ol><li>a</li></ol><pre><code>code</code></pre><ol><li>b</li></ol>
        XCTAssertEqual(try markers("1. a\n\n```\ncode\n```\n\n1. b"), "1 1")
        // heading / rule / table / image / quote at the margin: `<ol><li>a</li></ol>…<ol><li>b</li></ol>`
        for between in ["# H", "---", "| h |\n|---|\n| c |", "![x](y.png)", "> q"] {
            XCTAssertEqual(try markers("1. a\n\n\(between)\n\n1. b"), "1 1", between)
        }
        // <ol><li><p>a</p><blockquote><p>q</p></blockquote></li><li><p>b</p></li></ol>
        XCTAssertEqual(try markers("1. a\n\n   > q\n\n1. b"), "1 2")
        // <ol><li><p>a</p><p>para</p><ul><li>x</li></ul></li><li><p>b</p></li></ol>
        XCTAssertEqual(try markers("1. a\n\n   para\n\n   - x\n\n1. b"), "1 [•] 2")
        // <ol><li>a<br>lazy</li><li>b</li></ol>
        XCTAssertEqual(try markers("1. a\nlazy\n1. b"), "1 2")
        // ParserTests' picture case: `10. ten` after an item-owned picture is item 3.
        XCTAssertEqual(try markers("1. one\n2. two\n\n   ![b](b.png)\n\n10. ten"), "1 2 3")
    }

    /// D3 (b): a line after a hard break in an item is the item's even at
    /// the margin, so the list goes on — number and hang.
    /// GitHub: `<ol><li>a<br>more</li><li>b</li></ol>`.
    func testALineAfterAHardBreakKeepsTheListGoing() throws {
        XCTAssertEqual(try markers("1. a  \nmore\n1. b"), "1 2")
        XCTAssertEqual(try markers("1. a\\\nmore\n1. b"), "1 2")
        let hangs = try orderedHangs("9. a  \nmore\n9. b")
        XCTAssertEqual(try markers("9. a  \nmore\n9. b"), "9 10")
        XCTAssertEqual(hangs.count, 2)
        XCTAssertEqual(hangs[0], hangs[1], accuracy: 0.01, "one list hangs under \"10. \"")
        // Nested: the line is the nested item's, both levels go on.
        XCTAssertEqual(try markers("1. a\n   1. x  \nmore\n   1. y\n1. b"), "1 [1 2] 2")
    }

    /// Ownership, not indentation, keeps a list going past a line that is not
    /// an item: a paragraph or fence indented short of the item's content
    /// column is not the item's, so the list ends there and the next item
    /// starts a new one — number and hang. GitHub (`gh api markdown`, 2026-11-17):
    func testOnlyWhatAnItemOwnsKeepsTheListGoing() throws {
        // <ol><li>a</li></ol><p>para</p><ol><li>b</li></ol>
        XCTAssertEqual(try markers("1. a\n\n  para\n\n1. b"), "1 1")
        // <ol start="8"><li>a</li></ol><p>para</p><ol start="8"><li>b</li></ol>
        XCTAssertEqual(try markers("8. a\n\n  para\n\n8. b"), "8 8")
        // <ol start="10"><li>a</li></ol><p>para</p><ol><li>b</li></ol>
        XCTAssertEqual(try markers("10. a\n\n   para\n\n1. b"), "10 1")
        let hangs = try orderedHangs("10. a\n\n   para\n\n1. b")
        XCTAssertEqual(hangs.count, 2)
        XCTAssertGreaterThan(hangs[0], hangs[1], "two lists, two hangs")
        // <ol><li>a</li><li>b</li></ol><p>para</p><ol><li>c</li></ol>
        XCTAssertEqual(try markers("1. a\n1. b\n\n  para\n1. c"), "1 2 1")
        // A fence at 2 columns is not the item's:
        // <ol><li>a</li></ol><pre><code>code</code></pre><ol><li>b</li></ol>
        XCTAssertEqual(try markers("1. a\n\n  ```\n  code\n  ```\n\n1. b"), "1 1")
        // … at the content column it is: <ol><li><p>a</p><pre><code>code</code></pre></li><li><p>b</p></li></ol>
        XCTAssertEqual(try markers("1. a\n\n   ```\n   code\n   ```\n\n1. b"), "1 2")
        // A paragraph at the content column after a blank line is the item's:
        // <ol><li><p>a</p><p>para</p></li><li><p>b</p></li></ol>
        XCTAssertEqual(try markers("1. a\n\n   para\n\n1. b"), "1 2")
        // The same under a nested bullet, at the ordered item's content column:
        // <ul><li>x<ol><li><p>a</p><p>para</p></li><li><p>b</p></li></ol></li></ul>
        XCTAssertEqual(try markers("- x\n  1. a\n\n     para\n\n  1. b"), "• [1 2]")
        // … and short of it, the bullet's paragraph:
        // <ul><li><p>x</p><ol><li>a</li></ol><p>para</p><ol><li>b</li></ol></li></ul>
        XCTAssertEqual(try markers("- x\n  1. a\n\n    para\n\n  1. b"), "• [1 1]")
        // A rule inside an item (a text-row line, not a paragraph) is the item's:
        // <ol><li><p>a</p><hr></li><li><p>b</p></li></ol>
        XCTAssertEqual(try markers("1. a\n\n   ---\n\n1. b"), "1 2")
    }

    /// Only ASCII digits make an ordered marker. GitHub: `<p>١. a<br>١. b</p>`.
    func testNonASCIIDigitsAreNoMarker() {
        XCTAssertEqual(shape(parse("١. a\n١. b")), ["T:١. a ١. b"])
        XCTAssertFalse(MarkdownRenderer.isListItem("١. a"))
        XCTAssertFalse(MarkdownRenderer.canInterruptParagraph("١. a"))
    }

    /// A numbered line after paragraph text is still text unless it is 1.
    /// GitHub: `<p>text<br>2. b<br>3. c</p>` and `<p>text</p><ol><li>a</li><li>b</li></ol>`.
    func testParagraphTextBeforeANumberedLine() throws {
        XCTAssertEqual(shape(parse("text\n2. b\n3. c")), ["T:text 2. b 3. c"])
        XCTAssertEqual(try markers("text\n1. a\n1. b"), "1 2")
        XCTAssertEqual(shape(parse("text\n1. a\n1. b")), ["T:text", "T:1. a\n2. b"])
    }

    /// D4: the hang is the widest DISPLAYED marker. Twelve `1.` items show
    /// 1 … 12 and all hang under "12. ".
    func testTwelveOnesShareOneTextEdge() throws {
        let markdown = (1...12).map { "1. item \($0)" }.joined(separator: "\n")
        XCTAssertEqual(try markers(markdown), (1...12).map(String.init).joined(separator: " "))
        let hangs = try orderedHangs(markdown)
        XCTAssertEqual(hangs.count, 12)
        XCTAssertEqual(Set(hangs).count, 1, "\(hangs)")
        // The text edge is the gutter plus the widest of the DRAWN markers
        // "1. " … "12. " (digits are proportional: not always "12. ").
        func width(_ s: String) -> CGFloat {
            (s as NSString).size(withAttributes: [.font: theme.fonts.appKit(size: 14)]).width
        }
        let widest = (1...12).map { width("\($0). ") }.max()!
        let single = try orderedHangs("1. a")[0]    // gutter + "1. "
        XCTAssertEqual(hangs[0] - single, widest - width("1. "), accuracy: 0.01)
    }

    /// A loose list longer than a text row (`textChunkLineLimit`): the count
    /// goes on across the rows. And 5 000 items: the numbers, not the clock.
    func testALongListCountsAcrossRows() throws {
        let loose = (1...40).map { "1. item \($0)" }.joined(separator: "\n\n")
        XCTAssertEqual(try markers(loose), (1...40).map(String.init).joined(separator: " "))
        let long = String(repeating: "1. item\n", count: 5_000)
        XCTAssertEqual(try markers(long), (1...5_000).map(String.init).joined(separator: " "))
    }

    /// Kept deviations from GitHub (footnotes draw list lines literally —
    /// quotes and alerts did until 1.17, checked last; a nested ordered item
    /// interrupted its parent's text until the fix/parser-small review, now
    /// as GitHub; an item line two or more columns
    /// right of an item's marker is drawn nested under it even when it is
    /// short of the item's text — under an ordered item or a bullet with a
    /// wide gap). Until 1.17 a level was 2 columns of indentation: one-column
    /// steps are now siblings, as on GitHub (checked first).
    func testKnownDeviationsFromGitHub() throws {
        // As GitHub since 1.17: `<ol><li>a</li><li>b</li><li>c</li></ol>`.
        XCTAssertEqual(try markers("1. a\n 1. b\n  1. c"), "1 2 3")
        // GitHub 1 2 3 4; QuickMD draws 2 columns under `1.` nested, as their own list.
        XCTAssertEqual(try markers("1. a\n  1. b\n  1. c\n1. d"), "1 [1 2] 2")
        // A bullet short of the ordered item's content column is drawn
        // nested (two columns right of its marker), so it counts as nested
        // and the list goes on. GitHub: `<ol><li>a</li></ol><ul><li>x</li></ul><ol><li>b</li></ol>`
        // and `<ol start="10"><li>a</li></ol><ul><li>x</li></ul><ol start="10"><li>b</li></ol>`.
        XCTAssertEqual(try markers("1. a\n  - x\n1. b"), "1 [•] 2")
        XCTAssertEqual(try markers("10. a\n   - x\n10. b"), "10 [•] 11")
        XCTAssertEqual(try markers("10. a\n  - x\n10. b"), "10 [•] 11")
        // The same under a bullet whose text is more than one space past it
        // (`-   a`, `-⇥a`: text four columns in): GitHub `<ul><li>a</li><li>b</li><li>c</li></ul>`
        // for both and `<ul><li>a</li><li>b</li></ul>` for three spaces; QuickMD nests `b`.
        XCTAssertEqual(try markers("-   a\n  - b\n-   c"), "• [•] •")
        XCTAssertEqual(try markers("-\ta\n  - b\n-\tc"), "• [•] •")
        XCTAssertEqual(try markers("-   a\n   - b"), "• [•]")
        // As GitHub since the fix/parser-small review (a nested list may
        // interrupt an item's own text only with a bullet or `1.`):
        // `<ol start="2"><li>a<br>5. x<br>5. y</li><li>b</li></ol>`.
        XCTAssertEqual(try markers("2. a\n   5. x\n   5. y\n3. b"), "2 3")
        // GitHub draws checkboxes (`<li><input type="checkbox" disabled=""> a</li>…<li>c</li>`);
        // QuickMD's task items are bullets only, so these stay ordered items with literal text.
        let task = try parse("1. [ ] a\n1. [x] b\n1. c").flatMap { try paragraphs($0) }.map(\.text)
        XCTAssertEqual(task, ["1. [ ] a", "2. [x] b", "3. c"])
        // As GitHub since the same review: `<ul><li>a<br>3. x<br>3. y</li><li>b<br>3. z</li></ul>`
        // (a nested list may interrupt the item's paragraph only when it starts at 1).
        XCTAssertEqual(try markers("- a\n  3. x\n  3. y\n- b\n  3. z"), "• •")
        // As GitHub since 1.17: `<blockquote><ol start="7">…`, counted (`QuoteListTests`).
        guard case .blockquote(let quote, _) = try XCTUnwrap(parse("> 7. a\n> 7. b").first).content
        else { return XCTFail("quote") }
        let shown = String(MarkdownRenderer(theme: theme).renderQuotedBody(quote).characters)
        XCTAssertEqual(shown, "7. a\n8. b")
    }

    // MARK: - Thematic breaks with spaces

    /// The block list with every drawn rule as `HR`.
    private func ruleShape(_ markdown: String) -> [String] {
        shape(parse(markdown)).map { $0.replacingOccurrences(of: String(repeating: "─", count: 32), with: "HR") }
    }

    /// Three or more of ONE of `*`, `-`, `_`, with spaces or tabs between
    /// them, are a rule — before any list reading. GitHub (`gh api markdown`,
    /// 2026-11-17): `<hr>` for each of these.
    func testARuleMayHaveSpacesBetweenItsCharacters() {
        for rule in ["* * *", "- - -", "_ _ _", " ***", "**  **", "- - - -", "_\t_\t_"] {
            XCTAssertEqual(ruleShape(rule), ["T:HR"], rule.debugDescription)
            XCTAssertTrue(MarkdownRenderer.isThematicBreak(rule), rule.debugDescription)
            XCTAssertFalse(MarkdownRenderer.isListItem(rule), rule.debugDescription)
        }
        // <p><em>-</em></p> and <p>***a</p>: no rule.
        XCTAssertFalse(MarkdownRenderer.isThematicBreak("*-*"))
        XCTAssertFalse(MarkdownRenderer.isThematicBreak("***a"))
        XCTAssertFalse(ruleShape("*-*").contains("T:HR"))
        XCTAssertEqual(ruleShape("***a"), ["T:***a"])
        // Two markers are a list nested on one line, never a rule: GitHub
        // `<ul><li><ul><li>x</li></ul></li></ul>` and
        // `<ul><li><ul><li></li></ul></li></ul>`, drawn side by side (v1.17,
        // `ListMarkerTests`; until 1.16 "• - x" and "• *").
        XCTAssertEqual(ruleShape("- - x"), ["T:• • x"])
        XCTAssertEqual(ruleShape("* *"), ["T:• • "])
    }

    /// The hand-written rule scan answers exactly as the regular expression
    /// it replaced (kept here as the oracle) for EVERY string of up to seven
    /// characters over `*`, `-`, `_`, space, tab and `a` (335 922 strings),
    /// trimmed as every caller trims (`isThematicBreak`) and untrimmed.
    func testTheRuleScanAnswersAsThePatternDid() {
        // The old callers' exact call: `String.range(of:options: .regularExpression)`.
        // (`NSRegularExpression.firstMatch` differs: its `$` also matches
        // before a final `\r` or U+2028, which the old callers never did.)
        let oracle = #"^(?:(?:\*[ \t]*){3,}|(?:-[ \t]*){3,}|(?:_[ \t]*){3,})$"#
        func pattern(_ s: String) -> Bool {
            s.range(of: oracle, options: .regularExpression) != nil
        }
        let alphabet: [Character] = ["*", "-", "_", " ", "\t", "a"]
        var level = [""]
        var checked = 0, rules = 0
        for _ in 1...7 {
            level = level.flatMap { prefix in alphabet.map { prefix + String($0) } }
            for s in level {
                let trimmed = s.trimmingCharacters(in: MarkdownRenderer.markerWhitespace)
                XCTAssertEqual(MarkdownRenderer.isRuleRun(s), pattern(s), s.debugDescription)
                XCTAssertEqual(MarkdownRenderer.isThematicBreak(s), pattern(trimmed), s.debugDescription)
                checked += 1
                if pattern(trimmed) { rules += 1 }
            }
        }
        XCTAssertEqual(checked, 335_922)
        XCTAssertGreaterThan(rules, 0)
        // Outside the alphabet: other characters and other white space.
        for s in ["***\u{2028}", "*\u{00A0}*\u{00A0}*", "＊＊＊", "—————", "\u{0B}***", "***\r", "-–-"] {
            XCTAssertEqual(MarkdownRenderer.isRuleRun(s), pattern(s), s.debugDescription)
        }
    }

    /// A spaced rule ends a paragraph or a list like `---` does, and is the
    /// item's when indented to its content column.
    func testASpacedRuleBetweenBlocks() throws {
        // <p>text</p><hr> (not a setext heading: that is `---` only)
        XCTAssertEqual(ruleShape("text\n- - -"), ["T:text", "T:HR"])
        // <h2>text</h2>
        XCTAssertEqual(parse("text\n---").map(\.id).count, 1)
        guard case .heading(2, _, _) = try XCTUnwrap(parse("text\n---").first).content else { return XCTFail("setext") }
        // <ol><li>a</li></ol><hr><ol start="2"><li>b</li></ol>
        XCTAssertEqual(ruleShape("1. a\n* * *\n2. b"), ["T:1. a", "T:HR", "T:2. b"])
        // <ul><li>a</li></ul><hr><ul><li>b</li></ul>
        XCTAssertEqual(ruleShape("- a\n- - -\n- b"), ["T:• a", "T:HR", "T:• b"])
        // <ol><li><p>a</p><hr></li><li><p>b</p></li></ol>: one list
        XCTAssertEqual(try markers("1. a\n\n   * * *\n\n1. b"), "1 2")
        // <ol><li>a</li></ol><hr><ol><li>b</li></ol>: two lists
        XCTAssertEqual(try markers("1. a\n\n* * *\n\n1. b"), "1 1")
        XCTAssertTrue(ruleShape("1. a\n\n* * *\n\n1. b").contains("T:HR"))
    }

    // MARK: - Per-line shortcuts (1.16 review): same output

    /// Adversarial documents for the per-line shortcuts: a rule right after
    /// an item, a rule after a hard break in an item's paragraph, `* * *` first,
    /// a rule-looking line after a hard break, nested ordered + bullets, no
    /// list at all, `)` → `.` with code and a picture, a task with a list.
    private static let shortcutDocuments = [
        "1. a\n---\n2. b",
        "1. a\n\n   para  \n   * * *\n\n1. b",
        "* * *\n1. a\n1. b",
        "para  \n- - -\nmore",
        "1. a\n   - x\n     1. y\n     1. z\n   - w\n1. b\n\n   text\n\n10. c",
        "# T\n\nplain para\nline two\n\n> q\n\n```\ncode\n```\n\n| a |\n|---|\n| 1 |\n\n***\n\nend 3. x",
        "1) a\n\n       code\n\n2) b\n1. c\n\n![i](x.png)\n\n1. d",
        "- [ ] t\n  1. a\n  1. b\n\n  * * *\n- [x] u",
    ]

    /// Every block, every paragraph's text and its indents, every code
    /// block's list indent — what the parse decides. The indents come out
    /// as numbers in `numbers`, the text holds `«#;#»` in their place, so a
    /// pin compares the structure exactly and the points by value
    /// (`symbolicIndent`), never as font-resolved constants (constraint 28).
    private func dump(_ markdown: String) throws -> (text: String, numbers: [CGFloat]) {
        var numbers: [CGFloat] = []
        let text = try parse(markdown).map { block -> String in
            var line = block.id.split(separator: "-").first.map(String.init) ?? block.id
            line += " src\(block.sourceLine)"
            if block.listIndent > 0 { line += " li«#»"; numbers.append(block.listIndent) }
            for p in try paragraphs(block) {
                line += " | " + p.text
                if let style = p.style {
                    line += " «#;#»"
                    numbers += [style.firstLineHeadIndent, style.headIndent]
                }
            }
            return line
        }.joined(separator: "\n")
        return (text, numbers)
    }

    /// Body-font width of a marker string, as the renderer measures it.
    private func markerWidth(_ s: String) -> CGFloat {
        (s as NSString).size(withAttributes: [.font: theme.fonts.appKit(size: 14)]).width
    }

    /// The strings an indent is made of: list gutter 16 + W(a) − W(b).
    private static let indentParts: [String] = {
        var parts = [""]
        for level in 0..<3 {
            let indent = String(repeating: "    ", count: level)
            parts += (0...12).map { indent + "\($0). " } + ["• ", "☐ ", "☑ "].map { indent + $0 }
        }
        return parts + (1...3).map { String(repeating: "    ", count: $0) }
    }()

    /// `g+W⟨a⟩-W⟨b⟩` (or `0`) for a captured indent value.
    private func symbolicIndent(_ value: CGFloat) -> String {
        if abs(value) < 0.005 { return "0" }
        for a in Self.indentParts {
            for b in Self.indentParts where abs(16 + (markerWidth(a) - markerWidth(b)) - value) < 0.005 {
                return "g+W⟨\(a)⟩-W⟨\(b)⟩"
            }
        }
        return "?\(value)"
    }

    /// Evaluates one `symbolicIndent` expression with the current font — or
    /// a longer sum of the same terms, `g+W⟨a⟩+W⟨c⟩-W⟨b⟩…`, as a nested
    /// item's indents are (its parent's text plus its own marker, 1.17).
    private func evaluateIndent(_ expression: String) -> CGFloat {
        if expression == "0" { return 0 }
        var value: CGFloat = 16
        var rest = expression.dropFirst("g".count)
        while let sign = rest.first, let close = rest.firstIndex(of: "⟩") {
            let term = String(rest[rest.index(rest.startIndex, offsetBy: "+W⟨".count)..<close])
            value += sign == "+" ? markerWidth(term) : -markerWidth(term)
            rest = rest[rest.index(after: close)...]
        }
        return value
    }

    /// The per-line shortcuts of the 1.16 review (the rule test only while an
    /// item is open, one trim per line in `renderLine`) change nothing: each
    /// document parses to the
    /// dump captured on the code BEFORE them (release/1.16 89971ab). The
    /// indents were captured as `symbolicIndent` expressions and are
    /// compared by value with the current font. Changed on purpose since:
    /// a rule inside an item (documents 2 and 8) starts at the item's text
    /// (1.17, T4; GitHub `<li>…<hr></li>`), placed as an item paragraph; a
    /// nested item's marker never starts left of its parent's text
    /// (documents 5 and 8, 1.17, T5f: `• x` under `1.` hanging as `3.`, the
    /// numbers under `☐`): its marker at the parent's text, its text there
    /// plus its own marker (the indent spaces' kern is pinned by
    /// `NestedListColumnTests`).
    func testThePerLineShortcutsChangeNoOutput() throws {
        let captured = [
        """
        text src0 | 1. a «g+W⟨⟩-W⟨⟩;g+W⟨1. ⟩-W⟨⟩»
        text src1 | ──────────────────────────────── «0;0»
        text src2 | 2. b «g+W⟨⟩-W⟨⟩;g+W⟨2. ⟩-W⟨⟩»
        """,
        """
        text src0 | 1. a «g+W⟨2. ⟩-W⟨1. ⟩;g+W⟨2. ⟩-W⟨⟩»
        text src2 |     para «g+W⟨2. ⟩-W⟨    ⟩;g+W⟨2. ⟩-W⟨⟩»
        text src3 |     ──────────────────────────────── «g+W⟨2. ⟩-W⟨    ⟩;g+W⟨2. ⟩-W⟨⟩»
        text src5 | 2. b «g+W⟨⟩-W⟨⟩;g+W⟨2. ⟩-W⟨⟩»
        """,
        """
        text src0 | ──────────────────────────────── «0;0»
        text src1 | 1. a «g+W⟨2. ⟩-W⟨1. ⟩;g+W⟨2. ⟩-W⟨⟩» | 2. b «g+W⟨⟩-W⟨⟩;g+W⟨2. ⟩-W⟨⟩»
        """,
        """
        text src0 | para
        text src1 | ──────────────────────────────── «0;0»
        text src2 | more
        """,
        """
        text src0 | 1. a «g+W⟨3. ⟩-W⟨1. ⟩;g+W⟨3. ⟩-W⟨⟩» |     • x «g+W⟨3. ⟩-W⟨    ⟩;g+W⟨3. ⟩+W⟨    • ⟩-W⟨    ⟩» |         1. y «g+W⟨2. ⟩-W⟨1. ⟩;g+W⟨        2. ⟩-W⟨⟩» |         2. z «g+W⟨⟩-W⟨⟩;g+W⟨        2. ⟩-W⟨⟩» |     • w «g+W⟨3. ⟩-W⟨    ⟩;g+W⟨3. ⟩+W⟨    • ⟩-W⟨    ⟩» | 2. b «g+W⟨3. ⟩-W⟨2. ⟩;g+W⟨3. ⟩-W⟨⟩»
        text src7 |     text «g+W⟨3. ⟩-W⟨    ⟩;g+W⟨3. ⟩-W⟨⟩»
        text src9 | 3. c «g+W⟨⟩-W⟨⟩;g+W⟨3. ⟩-W⟨⟩»
        """,
        """
        heading src0
        text src2 | plain para line two
        blockquote src5
        code src7
        table src11
        text src15 | ──────────────────────────────── «0;0»
        text src17 | end 3. x
        """,
        """
        text src0 | 1. a «g+W⟨2. ⟩-W⟨1. ⟩;g+W⟨2. ⟩-W⟨⟩»
        code src2 li«g+W⟨2. ⟩-W⟨⟩»
        text src4 | 2. b «g+W⟨⟩-W⟨⟩;g+W⟨2. ⟩-W⟨⟩» | 1. c «g+W⟨⟩-W⟨⟩;g+W⟨1. ⟩-W⟨⟩»
        image src7
        text src9 | 1. d «g+W⟨⟩-W⟨⟩;g+W⟨1. ⟩-W⟨⟩»
        """,
        """
        text src0 | ☐ t «g+W⟨⟩-W⟨⟩;g+W⟨☐ ⟩-W⟨⟩» |     1. a «g+W⟨2. ⟩-W⟨1. ⟩;g+W⟨☐ ⟩+W⟨    2. ⟩-W⟨    ⟩» |     2. b «g+W⟨⟩-W⟨⟩;g+W⟨☐ ⟩+W⟨    2. ⟩-W⟨    ⟩»
        text src4 |     ──────────────────────────────── «g+W⟨☐ ⟩-W⟨    ⟩;g+W⟨☐ ⟩-W⟨⟩»
        text src5 | ☑ u «g+W⟨⟩-W⟨⟩;g+W⟨☑ ⟩-W⟨⟩»
        """
        ]
        XCTAssertEqual(captured.count, Self.shortcutDocuments.count)
        for (doc, expected) in zip(Self.shortcutDocuments, captured) {
            let actual = try dump(doc)
            // Structure: the expressions back to holes.
            let holes = try NSRegularExpression(pattern: "(?<=«|;|li«)(0|g(?:[+-]W⟨[^⟩]*⟩)+)(?=»|;)")
            let range = NSRange(expected.startIndex..., in: expected)
            let expressions = holes.matches(in: expected, range: range).map { (expected as NSString).substring(with: $0.range) }
            let skeleton = holes.stringByReplacingMatches(in: expected, range: range, withTemplate: "#")
            XCTAssertEqual(actual.text, skeleton, doc.debugDescription)
            XCTAssertEqual(actual.numbers.count, expressions.count, doc.debugDescription)
            for (value, expression) in zip(actual.numbers, expressions) {
                XCTAssertEqual(value, evaluateIndent(expression), accuracy: 0.01, "\(doc.debugDescription): \(expression)")
            }
        }
    }

    // MARK: - Content column

    /// The item's content column (`ListMarker.contentColumn`, the one
    /// marker reader; `ListNesting.contentColumn(ofItem:)` until 1.17).
    func testContentColumnOfAnItem() {
        func column(_ line: String) -> Int? { ListMarker.read(line)?.contentColumn }
        XCTAssertEqual(column("- a"), 2)
        XCTAssertEqual(column("1. a"), 3)
        XCTAssertEqual(column("10) a"), 4)
        XCTAssertEqual(column("  - a"), 4)
        XCTAssertEqual(column("-    a"), 5)   // four spaces: all marker gap
        XCTAssertEqual(column("-     a"), 2)  // five: one gap + indented content
        XCTAssertEqual(column("\t- a"), 6)
        XCTAssertEqual(column("- [ ] task"), 2)
    }

    // MARK: - Top-level indented code (board 3, 1.17)

    /// The texts of `blocks`' links (`.link` runs), to see whether a
    /// definition was taken.
    private func linkedTexts(_ blocks: [MarkdownBlock]) -> [String] {
        blocks.flatMap { block -> [String] in
            guard case .text(let attributed) = block.content else { return [] }
            return attributed.runs.compactMap { $0.link == nil ? nil : String(attributed[$0.range].characters) }
        }
    }

    /// A line indented four or more columns after a blank line, outside every
    /// list, is a code block (CommonMark); until 1.17 it was a paragraph.
    /// Expected values: `gh api markdown -f mode=gfm`, 2026-11-27.
    func testTopLevelIndentedCodeIsACodeBlock() {
        // <p>Paragraph.</p><pre><code>code
        XCTAssertEqual(shape(parse("Paragraph.\n\n    code")), ["T:Paragraph.", "C:code"])
        // <pre><code>code first
        XCTAssertEqual(shape(parse("    code first")), ["C:code first"])
        // <pre><code>a⏎⏎b⏎</code></pre><p>end</p>: blank lines inside are
        // code, trailing ones are not.
        XCTAssertEqual(shape(parse("    a\n\n    b\n\nend")), ["C:a\n\nb", "T:end"])
        // A tab is four columns: <p>Para</p><pre><code>code with tab
        XCTAssertEqual(shape(parse("Para\n\n\tcode with tab")), ["T:Para", "C:code with tab"])
        // Whatever it looks like: <pre><code>```⏎x⏎``` and ## not heading.
        XCTAssertEqual(shape(parse("Intro\n\n    ```\n    x\n    ```")), ["T:Intro", "C:```\nx\n```"])
        XCTAssertEqual(shape(parse("Intro\n\n    ## not heading")), ["T:Intro", "C:## not heading"])
        // `$$` in it is code, not a formula: <pre><code>$$⏎x⏎$$
        XCTAssertEqual(shape(parse("Intro\n\n    $$\n    x\n    $$")), ["T:Intro", "C:$$\nx\n$$"])
        // A heading is no paragraph: <h1>Heading</h1><pre><code>code after heading
        XCTAssertEqual(shape(parse("# Heading\n    code after heading")).last, "C:code after heading")
        // After front matter.
        XCTAssertEqual(shape(parse("---\ntitle: x\n---\n\n    code after front matter")).last,
                       "C:code after front matter")
    }

    /// Indented code cannot interrupt a paragraph, a quote's lazy line or an
    /// HTML block: those lines go on as before.
    func testIndentedLinesThatGoOnWithTextAreNoCode() {
        // <p>Paragraph.<br>not code</p>
        XCTAssertFalse(shape(parse("Paragraph.\n    not code")).contains { $0.hasPrefix("C") })
        // <blockquote><p>q<br>x</p></blockquote>
        XCTAssertFalse(shape(parse("> q\n    x")).contains { $0.hasPrefix("C") })
        // <details><summary>Details</summary>    x</details>: the HTML block
        // runs to the next blank line.
        XCTAssertFalse(shape(parse("<details>\n    x\n</details>")).contains { $0.hasPrefix("C") })
        // After a blank line inside it, code: <details>…<pre><code>x
        XCTAssertTrue(shape(parse("<details>\n\n    x\n\n</details>")).contains("C:x"))
        // A footnote's indented paragraph is the note's: <p>T<sup>1</sup></p>
        XCTAssertFalse(shape(parse("[^1]: x\n\n    more\n\nT[^1]")).contains { $0.hasPrefix("C") })
    }

    /// An HTML block runs to the next blank line (CommonMark kinds 1, 6, 7):
    /// a line indented four columns in it is the block's, never code. The
    /// README logo is the case that matters: `<p align="center">⏎
    /// <picture>⏎    <source …>` stays the picture it was in 1.16. GitHub
    /// keeps every line below raw; a one-line comment or `<pre>…</pre>`
    /// ends there, and the indented line after it is code.
    func testAnIndentedLineInAnHTMLBlockIsNoCode() {
        let logo = parse("""
        <p align="center">
          <picture>
            <source media="(prefers-color-scheme: dark)" srcset="https://example.com/dark.png">
            <img alt="Logo" src="https://example.com/light.png" width="200">
          </picture>
        </p>

        Text.
        """)
        XCTAssertFalse(shape(logo).contains { $0.hasPrefix("C") }, "\(shape(logo))")
        XCTAssertTrue(logo.contains { if case .image = $0.content { return true }; return false }, "\(shape(logo))")
        let linkedLogo = parse("""
        <p align="center">
          <a href="https://example.com">
            <picture>
              <img alt="Logo" src="https://example.com/light.png">
            </picture>
          </a>
        </p>
        """)
        XCTAssertFalse(shape(linkedLogo).contains { $0.hasPrefix("C") }, "\(shape(linkedLogo))")
        XCTAssertTrue(linkedLogo.contains { if case .image = $0.content { return true }; return false })
        // Kind 7 (one complete tag on the line), as MDX writes cards; a
        // quote marker inside it does not end it.
        let card = parse("<CardGroup cols={3}>\n  <Card\n    title=\"One\"\n  >\n    Card text here.\n  </Card>\n</CardGroup>")
        XCTAssertFalse(shape(card).contains { $0.hasPrefix("C") }, "\(shape(card))")
        // Kind 6 goes on past a heading: <div>⏎# H⏎    x</div>
        XCTAssertFalse(shape(parse("<div>\n# H\n    x")).contains { $0.hasPrefix("C") })
        // Inline HTML is a paragraph: <p><span>x</span><br>y</p>; an
        // unfinished tag too: <p>&lt;Card<br>x</p>
        XCTAssertFalse(shape(parse("<span>x</span>\n    y")).contains { $0.hasPrefix("C") })
        XCTAssertFalse(shape(parse("<Card\n    x")).contains { $0.hasPrefix("C") })
        // Ended on their own line: <pre><code>code after both. (QuickMD
        // reads `<pre>x</pre>` as paragraph text, as before, so the indented
        // line right under it goes on with that text; after a heading it is
        // code: <pre>x</pre><h1>H</h1><pre><code>code.)
        XCTAssertEqual(shape(parse("<!-- c -->\n    code")).last, "C:code")
        XCTAssertEqual(shape(parse("<pre>x</pre>\n# H\n    code")).last, "C:code")
        // The blank line ends it: <div>…<pre><code>x
        XCTAssertEqual(shape(parse("<div>\n\n    x\n\n</div>")).filter { $0.hasPrefix("C") }, ["C:x"])
        // A table ends at indented code: </table><pre><code>code
        XCTAssertEqual(shape(parse("| a | b |\n|---|---|\n| 1 | 2 |\n    code")).last, "C:code")
    }

    /// The definitions pre-pass sees the same HTML blocks: a definition
    /// indented in one is read as before (no code swallows it), one in
    /// top-level code after the block's blank line is code.
    func testThePrePassSeesTheSameHTMLBlocks() {
        let inBlock = parse("<div>\n    [x]: http://y\n</div>\n\nSee [x].")
        XCTAssertFalse(shape(inBlock).contains { $0.hasPrefix("C") }, "\(shape(inBlock))")
        let after = parse("<div>\n\n    [x]: http://y\n\nSee [x].")
        XCTAssertTrue(shape(after).contains("C:[x]: http://y"), "\(shape(after))")
        XCTAssertEqual(linkedTexts(after), [])
    }

    /// Unchanged by board 3, and different from GitHub (recorded limits):
    /// - a `$$` block's look-ahead takes an indented `$$` as its closer,
    ///   as it does under a list item (GitHub: `<p>$$<br>a</p><pre><code>$$`);
    /// - front matter is read before any block (YAML keeps its indentation).
    func testMathLookAheadAndFrontMatterAreUnchanged() {
        let math = parse("$$\na\n\n    $$\n\nAfter.")
        XCTAssertTrue(math.first.map { if case .mathBlock = $0.content { return true }; return false } ?? false,
                      "\(shape(math))")
        let yaml = shape(parse("---\ntitle: x\nnotes: |\n  one\n\n    indented yaml\n---\n\nText."))
        XCTAssertEqual(yaml.first, "C[yaml]:title: x\nnotes: |\n  one\n\n    indented yaml")
        XCTAssertEqual(yaml.count, 2, "\(yaml)")
    }

    /// A definition the pre-pass took out between two code lines ends the
    /// code there: the block loop's run stops where `lineMap` skips a
    /// non-blank source line (review I1). GitHub: `<pre><code>code1</code>
    /// </pre><p>code2</p>`, and two code blocks around a definition between
    /// blank lines. A footnote definition takes every line indented four
    /// columns past its container (its continuation), so no code run can
    /// reach past one: pinned with the two shapes GitHub draws as the note's
    /// text. Fenced code and `$$` runs walk the same filtered lines, but the
    /// pre-pass takes nothing out of a fence or a `$$` block (verbatim).
    func testADefinitionTakenOutEndsTheCodeRun() {
        let tight = shape(parse("    code1\n[x]: /u\n    code2"))
        XCTAssertEqual(tight.first, "C:code1", "\(tight)")
        XCTAssertEqual(shape(parse("Intro\n\n    code1\n\n[x]: /u\n\n    code2")), ["T:Intro", "C:code1", "C:code2"])
        let note = shape(parse("    code1\n\n[^1]: note\n\n    code2\n\nT[^1]"))
        XCTAssertEqual(note.filter { $0.hasPrefix("C") }, ["C:code1"], "\(note)")
        // The note ends with its way back (v1.17 T2d).
        XCTAssertTrue(note.last?.hasSuffix("1. note\ncode2" + FootnoteLinks.backLinkText) == true, "\(note)")
        // A definition inside a fence is the fence's code, and the fence one block.
        XCTAssertEqual(shape(parse("```\na\n[x]: /u\nb\n```")), ["C:a\n[x]: /u\nb"])
    }

    /// A link definition is the opening text of a paragraph (CommonMark): the
    /// line after it goes on with that paragraph, and indented code cannot
    /// interrupt one (review I2). GitHub: `[x]: /u⏎    code` is `<p>code</p>`
    /// with `x` defined; `[x]: /u⏎    [y]: /v` defines both. A footnote's
    /// indented line was already its text (GitHub: `<p>note<br>code</p>`).
    func testTheLineAfterADefinitionGoesOnWithItsParagraph() {
        // Review I1's first case: the code stops at the definition, and the
        // line below it is that paragraph's (GitHub: `<p>code2</p>`).
        let tight = shape(parse("    code1\n[x]: /u\n    code2"))
        XCTAssertEqual(tight.filter { $0.hasPrefix("C") }, ["C:code1"], "\(tight)")
        let after = parse("[x]: /u\n    code\n\nSee [x].")
        XCTAssertFalse(shape(after).contains { $0.hasPrefix("C") }, "\(shape(after))")
        XCTAssertTrue(shape(after).first?.contains("code") == true, "\(shape(after))")
        XCTAssertEqual(linkedTexts(after), ["x"])
        XCTAssertEqual(linkedTexts(parse("[x]: /u\n    [y]: /v\n\nSee [x] [y].")), ["x", "y"])
        // Under a list item: the item's paragraph, not its code.
        XCTAssertFalse(shape(parse("- a\n\n  [x]: /u\n      code")).contains { $0.hasPrefix("C") })
        // A blank line ends the definition's paragraph: code again.
        XCTAssertEqual(shape(parse("[x]: /u\n\n    code")), ["C:code"])
        for markdown in ["[^1]: note\n    code\n\nT[^1]", "[^1]: note\nlazy\n    code\n\nT[^1]",
                         "- a\n\n  [^1]: note\n    code\n\nT[^1]"] {
            XCTAssertFalse(shape(parse(markdown)).contains { $0.hasPrefix("C") }, markdown)
        }
    }

    /// What stands at the margin after a list item ends the list, so the
    /// indented code below it is top-level code — four columns, not the
    /// item's six (review I3; constraint 21: `ListNesting` decides, in both
    /// passes). Each closer was checked with `gh api markdown`: `<ul><li>a
    /// </li></ul>`, the closer, `<pre><code>code` (and `    code` from eight
    /// spaces). An HTML block made of layout tags (`<div>`, `<p
    /// align="center">`, which the block loop draws as nothing) kept the item
    /// open.
    func testWhatStandsAtTheMarginAfterAnItemEndsTheList() {
        let closers = ["<div>\n</div>", "<!-- c -->", "<img src=\"a.png\">", "<section>\n</section>",
                       "| a |\n|---|\n| 1 |", "```\nx\n```", "$$\nx\n$$", "![i](a.png)",
                       "<p align=\"center\">\n  <img src=\"a.png\">\n</p>",
                       "<details>\n<summary>S</summary>\n\nbody\n</details>", "> q", "# H", "***"]
        for closer in closers {
            XCTAssertEqual(shape(parse("- a\n\n\(closer)\n\n    code")).last, "C:code", closer)
            XCTAssertEqual(shape(parse("- a\n\n\(closer)\n\n        code")).last, "C:    code", closer)
        }
        // Inside the item (indented to its text) the HTML is the item's, and so is its code.
        XCTAssertEqual(shape(parse("- a\n\n  <div>\n  </div>\n\n      code")).last, "C>:code")
    }

    /// An HTML block that may interrupt a paragraph (CommonMark kinds 1 and
    /// 6: `<div>`, `<section>`, `<p …>`, `<pre>`, `<table>`) right under an
    /// item's text, with no blank line, ends the list too (review I4;
    /// `ListNesting.readIndentedCode`). Checked with `gh api markdown`
    /// (2026-11-27): `- a⏎<div>⏎</div>⏎⏎        code` is `<ul><li>a</li>
    /// </ul><div></div><pre><code>    code`; `- a⏎<div>⏎x⏎</div>⏎- b` is
    /// the list, then the HTML block (whose raw "- b" stays an item here:
    /// lines inside an HTML block are read as Markdown, the recorded
    /// limit). The item's text was joined with the tag line (`• a
    /// <section> x </section>`) or the item stayed open (`<div>`); at the
    /// top level `a⏎<div>⏎x⏎</div>` was the one paragraph "a x". A line that
    /// is one complete other tag (kind 7: `<span class="note">`) cannot
    /// interrupt a paragraph it stands inside, as on GitHub.
    func testAnHTMLBlockRightUnderAnItemsTextEndsTheList() {
        let closers = ["<div>\n</div>", "<section>\n</section>", "<p align=\"center\">\n</p>", "<pre>\n</pre>",
                       "<table>\n<tr><td>x</td></tr>\n</table>", "<!-- c -->",
                       "<details>\n<summary>S</summary>\n\nbody\n</details>"]
        for closer in closers {
            let shallow = shape(parse("- a\n\(closer)\n\n    code"))
            XCTAssertEqual(shallow.first, "T:• a", closer)
            XCTAssertEqual(shallow.last, "C:code", closer)
            XCTAssertEqual(shape(parse("- a\n\(closer)\n\n        code")).last, "C:    code", closer)
        }
        XCTAssertEqual(shape(parse("- a\n<div>\nx\n</div>\n- b")), ["T:• a", "T:x", "T:• b"])
        // At the top level the paragraph ends at the tag line (`<p>a</p><div>`).
        XCTAssertEqual(shape(parse("a\n<div>\nx\n</div>")), ["T:a", "T:x"])
        // Kind 7 (a line that is one complete tag) cannot interrupt a
        // paragraph it stands inside: a top-level one goes on (GitHub:
        // `<p>a⏎<span>⏎more</span></p>`), and so does an item's under a line
        // indented to its text (`<li>a⏎<span>⏎more</span></li>`).
        XCTAssertEqual(shape(parse("a\n<span class=\"note\">\nmore</span>")).count, 1)
        XCTAssertEqual(shape(parse("- a\n  <span class=\"note\">\n  more</span>")).count, 1)
        // At the margin right after an item's text it ends the list (GitHub:
        // `<ul><li>a</li></ul><span>⏎more</span>`: cmark reads the lazy line
        // against the item's parent), after the item's later paragraph too.
        let kind7 = shape(parse("- a\n<span class=\"note\">\n</span>\n\n    code"))
        XCTAssertEqual(kind7.first, "T:• a")
        XCTAssertEqual(kind7.last, "C:code")
        XCTAssertEqual(shape(parse("- a\n\n  b\n<span class=\"note\">\n</span>\n\n    code")).last, "C:code")
        // `<img>` there is the image block the parser gives it anywhere
        // (constraint 24), outside the list now; indented to the item's text
        // it stays the item's.
        let picture = parse("- a\n<img src=\"a.png\">\n\n    code")
        XCTAssertEqual(shape(picture).first, "T:• a")
        XCTAssertEqual(shape(picture).last, "C:code")
        guard picture.count == 3, case .image(let url, _, _, _) = picture[1].content else {
            return XCTFail("no image block: \(shape(picture))")
        }
        XCTAssertEqual(url, "a.png")
        XCTAssertEqual(picture[1].listIndent, 0)
        // A `<br>` alone under an item's text is its line break, not kind 7
        // here (GitHub ends the list there; release draws the break): one
        // list.
        XCTAssertEqual(shape(parse("- one\n<br>\n- two")).count, 1)
        // An ordered list split by such a line: the second list counts from
        // its own first number, 2 (constraint 30). GitHub: `<ol><li>a</li>
        // </ol>` and the raw text "2. b" (inside the HTML block; ours is an
        // item, the recorded limit), and with a blank line `<ol start="2">`.
        XCTAssertEqual(shape(parse("1. a\n</p>\n2. b")), ["T:1. a", "T:2. b"])
        XCTAssertEqual(shape(parse("1. a\n</p>\n\n2. b")), ["T:1. a", "T:2. b"])
        // Both passes read it (constraint 21): after the list has ended, a
        // definition indented four columns is top-level code, so the
        // definitions pre-pass does not take it out (GitHub: `<pre><code>[x]:
        // /u</code></pre><p>See [x].</p>`), for kind 6 and kind 7 alike.
        for opener in ["<div>\n</div>", "<span class=\"n\">\n</span>"] {
            let blocks = parse("- a\n\(opener)\n\n    [x]: /u\n\nSee [x].")
            XCTAssertTrue(shape(blocks).contains("C:[x]: /u"), "\(opener): \(shape(blocks))")
            XCTAssertEqual(linkedTexts(blocks), [], opener)
        }
        // Indented to the item's text, the HTML block is the item's, and so is its code.
        XCTAssertEqual(shape(parse("- a\n  <div>\n  </div>\n\n      code")).last, "C>:code")
    }

    /// Both passes end a paragraph at the same HTML start (review F1,
    /// constraint 22): the definitions pre-pass counts the references the
    /// block loop draws, so a code span may not join the text above the
    /// start to the text below it in one pass only. Probe: `lead `x⏎closer⏎
    /// b` [^c] `d⏎⏎[^c]: C`. A note is listed exactly when a reference to it
    /// is drawn.
    private func assertPassesAgreeOnTheParagraphEnd(_ lead: String, _ closer: String,
                                                    file: StaticString = #filePath, line: UInt = #line) {
        let blocks = parse("\(lead) `x\n\(closer)\nb` [^c] `d\n\n[^c]: C")
        let listed = blocks.contains(where: \.isFootnoteList)
        let drawn = blocks.contains { block in
            guard !block.isFootnoteList, case .text(let attributed) = block.content else { return false }
            return String(attributed.characters).contains("\u{00B9}")
        }
        XCTAssertEqual(listed, drawn, "\(lead) / \(closer): listed \(listed), drawn \(drawn): \(shape(blocks))",
                       file: file, line: line)
    }

    /// Review F1: "Text `a⏎<div>⏎b` [^c] `d⏎⏎[^c]: C" drew "Text `a" and
    /// "b[^c]d" with the reference inside a code span, yet listed "1. C":
    /// the pre-pass joined the lines across the tag. GitHub lists nothing
    /// (the paragraph ends at `<div>`; what follows is the HTML block's).
    /// Now nothing is listed, top level and under an item, and both passes
    /// agree for every start of the I4 tests — `<br>` too: the pre-pass
    /// reads a `<br>`-only line as the hard break the block loop makes of
    /// it (`FootnoteNumbering.lineBreak`), so a code span no longer runs
    /// across it in one pass only.
    func testAnHTMLStartEndsTheParagraphInBothPasses() {
        for lead in ["Text", "- a"] {
            let blocks = parse("\(lead) `a\n<div>\nb` [^c] `d\n\n[^c]: C")
            XCTAssertFalse(blocks.contains(where: \.isFootnoteList), "\(lead): \(shape(blocks))")
        }
        let starts = ["<div>\n</div>", "<section>\n</section>", "<p align=\"center\">\n</p>", "<pre>\n</pre>",
                      "<table>\n<tr><td>x</td></tr>\n</table>", "<!-- c -->",
                      "<details>\n<summary>S</summary>\n\nbody\n</details>", "</p>", "<p>",
                      "<span class=\"note\">\n</span>", "<img src=\"a.png\">", "<br>", "  <div>\n  </div>"]
        for lead in ["Text", "- a", "- a\n\n  b"] {
            // Not checked: `<img>` inside a top-level paragraph, which the block
            // loop draws as a picture block of its own while the pre-pass
            // counts across it (no HTML start: kind 7 cannot interrupt that
            // paragraph); reported apart, it predates I4.
            for start in starts where !(lead == "Text" && start.hasPrefix("<img")) {
                assertPassesAgreeOnTheParagraphEnd(lead, start)
            }
        }
    }

    /// Board 3 meets T5o: an indented block of `$ ` lines has no language,
    /// so the copy button copies its commands without the prompts
    /// (`CopiedCode` reads the empty language).
    func testAnIndentedSessionCopiesItsCommands() throws {
        let blocks = parse("Build it:\n\n    $ meson setup build\n    $ cd build\n    $ ninja")
        guard case .codeBlock(let code, let language)? = blocks.last?.content else {
            return XCTFail("no code block: \(shape(blocks))")
        }
        let copied = CopiedCode.text(for: code, language: language)
        XCTAssertEqual(copied.text, "meson setup build\ncd build\nninja")
        XCTAssertEqual(copied.commands, 3)
    }

    /// The trap of 4-space bullets: who OWNS the line decides first, with
    /// the one ownership rule (`ListNesting.item(reachedBy:)`, the deepest
    /// open item whose content column the line's indentation reaches).
    /// - An open item reaches it: the item rule — code only from that item's
    ///   content column + 4; `    - x` under `- a` (content column 2) is a
    ///   nested item (GitHub: `<li><p>a</p><ul><li>x</li></ul>`).
    /// - No open item reaches it (no list, or the list ended): four columns
    ///   make code, whatever the line looks like (GitHub: `<p>Intro</p>
    ///   <pre><code>- item⏎- item2`).
    func testFourSpaceBulletsAreNestedItemsInAListAndCodeOutsideOne() {
        let nested = shape(parse("- a\n\n    - x"))
        XCTAssertFalse(nested.contains { $0.hasPrefix("C") }, "\(nested)")
        XCTAssertEqual(shape(parse("Intro.\n\n    - item\n    - item2")), ["T:Intro.", "C:- item\n- item2"])
        // The list ended at a margin paragraph: <ul>…</ul><p>Text.</p><pre><code>code
        XCTAssertEqual(shape(parse("- a\n\nText.\n\n    code")).last, "C:code")
        // Item b's own paragraph: <li><p>b</p><p>c</p></li>
        XCTAssertFalse(shape(parse("- a\n- b\n\n    c")).contains { $0.hasPrefix("C") })
        // An item whose text starts five columns in does not reach column
        // four: <ol><li>a</li></ol><pre><code>b
        XCTAssertEqual(shape(parse("1.   a\n\n    b")).last, "C:b")
        // Code under an item is unchanged: the item's (T4).
        XCTAssertEqual(shape(parse("- a\n\n      code")).last, "C>:code")
        // A definition list ends at the blank line: <p>Term<br>: def</p><pre><code>code?
        XCTAssertEqual(shape(parse("Term\n: def\n\n    code?")).last, "C:code?")
    }

    /// The definitions pre-pass reads top-level indented code as the block
    /// loop does — verbatim — so a definition in it is code and defines
    /// nothing (constraint 21: one `ListNesting` rule for both passes;
    /// constraint 6: footnote definitions first). GitHub: `<pre><code>[x]:
    /// http://y` then `<p>See [x].</p>`, and the same for `[^1]: note`.
    func testADefinitionInIndentedCodeIsCodeAndDefinesNothing() {
        let link = parse("Intro\n\n    [x]: http://y\n\nSee [x].")
        XCTAssertEqual(shape(link), ["T:Intro", "C:[x]: http://y", "T:See [x]."])
        XCTAssertEqual(linkedTexts(link), [], "no link: nothing was defined")
        let note = parse("Intro\n\n    [^1]: note\n\nText[^1].")
        XCTAssertEqual(shape(note), ["T:Intro", "C:[^1]: note", "T:Text[^1]."])
    }

    /// A block of indented lines inside a quote stays the quote's text (not
    /// part of board 3: only the top level; GitHub draws it as code inside
    /// the quote).
    func testIndentedLinesInAQuoteAreUnchanged() {
        XCTAssertFalse(shape(parse("> q\n>\n>     code in quote")).contains { $0.hasPrefix("C") })
    }
}
