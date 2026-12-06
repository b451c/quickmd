//
//  LineBreakTagTests.swift
//  QuickMDTests
//
//  An inline `<br>` is a line break (T5n, 1.17).
//

import XCTest
import SwiftUI
import AppKit

/// GitHub breaks the line at an inline `<br>` — `<br>`, `<br/>`, `<br />`,
/// `<BR>`, attributes too — in every text kind, and it is the only way to
/// write a multi-line table cell; 1.16 drew the tag as text. Every expected
/// value is GitHub's own output (`gh api markdown -f mode=markdown`,
/// 2026-11-27, quoted next to the case). A break is U+2028 inside the
/// text (`MarkdownRenderer.lineBreak`): one paragraph, so an item's next
/// line keeps the item's text column and a cell stays one paragraph.
final class LineBreakTagTests: XCTestCase {

    private let theme = MarkdownTheme.cached(for: .light)
    private var renderer: MarkdownRenderer { MarkdownRenderer(theme: theme) }
    /// How a test writes the break.
    private let br = "\u{2028}"

    private func parse(_ markdown: String) -> [MarkdownBlock] {
        MarkdownBlockParser(theme: theme).parse(markdown)
    }

    /// The characters of the first text block, without its final newline.
    private func text(_ markdown: String) -> String {
        for block in parse(markdown) {
            if case .text(let attributed) = block.content {
                var text = String(attributed.characters)
                while text.hasSuffix("\n") { text.removeLast() }
                return text
            }
        }
        return "<no text block>"
    }

    private func check(_ cases: [(markdown: String, expected: String)], file: StaticString = #filePath,
                       line: UInt = #line) {
        for (markdown, expected) in cases {
            XCTAssertEqual(text(markdown), expected, markdown, file: file, line: line)
        }
    }

    // MARK: - What a break is

    /// GitHub: `<p>Para one<br>two, slash<br>three, space<br>four, caps<br>five.</p>`.
    func testEverySpellingBreaksTheLine() {
        check([
            ("Para one<br>two, slash<br/>three, space<br />four, caps<BR>five.",
             "Para one\(br)two, slash\(br)three, space\(br)four, caps\(br)five."),
            ("a<Br>b", "a\(br)b"),
        ])
    }

    /// GitHub: `c<br>d`, `e<br clear="all">f`, `k<br>l`, `m<br>n` — a tag
    /// with attributes, a tab, or several spaces before `>` is a break.
    func testAttributesAreABreakToo() {
        check([
            ("c<br\tclass=x>d", "c\(br)d"),
            ("e<br clear=all>f", "e\(br)f"),
            ("k<br    >l", "k\(br)l"),
            ("m<br class=\"a\"/>n", "m\(br)n"),
            ("o<br data-x='1' hidden>p", "o\(br)p"),
        ])
    }

    /// A closing `</br>` is a break too (B5: browsers read it as `<br>`, and
    /// GitHub draws one): inline, as a line of its own, between pictures,
    /// in a `<details>` summary. A closing tag has no attributes and no `/`
    /// before its `>`: those stay text.
    func testAClosingBrIsABreakToo() throws {
        check([
            ("a</br>b", "a\(br)b"),
            ("a</BR>b", "a\(br)b"),
            ("a</br >b", "a\(br)b"),
            ("a</br/>b", "a</br/>b"),
            ("a</ br>b", "a</ br>b"),
            ("a</br x>b", "a</br x>b"),
        ])
        XCTAssertEqual(text("a\n</br>\nb"), text("a\n<br>\nb"), "a line of its own: the paragraph's break")
        XCTAssertEqual(parse("</br>").count, parse("<br>").count, "alone: as `<br>` alone")
        let blocks = parse("<details>\n<summary>One</br>two</summary>\n\nbody\n</details>")
        let summary = try XCTUnwrap(blocks.first { $0.opensContainer != nil })
        guard case .text(let caption) = summary.content else { return XCTFail("a caption") }
        XCTAssertEqual(String(caption.characters).trimmingCharacters(in: .newlines), "One\(br)two")
    }

    /// GitHub: `o&lt;br =x&gt;p`, `&lt; br&gt;`, `&lt;br/ &gt;`, `<code>a&lt;br&gt;b</code>`,
    /// `Escaped &lt;br&gt;`. Not a tag, a code span or an escape: text.
    /// `<brx>` and `<br:x>` are other names (the second an autolink).
    func testWhatGitHubDrawsAsTextStaysText() {
        check([
            ("o<br =x>p", "o<br =x>p"),
            ("a < br> b", "a < br> b"),
            ("a<br/ >b", "a<br/ >b"),
            ("Code `a<br>b` stays.", "Code a<br>b stays."),
            ("Escaped \\<br> here.", "Escaped <br> here."),
            ("a<brx>b", "a<brx>b"),
            ("a&lt;br&gt;b", "a<br>b"),
            ("an unclosed <br class=\"x\" tag", "an unclosed <br class=\"x\" tag"),
        ])
        XCTAssertFalse(text("a<br:x>b").contains(br), "an angle autolink, as before")
    }

    /// A formula is one opaque atom decided on the source first: a `<br>`
    /// inside `$…$` is part of the formula (constraint 23).
    func testABreakInsideAFormulaIsTheFormulas() {
        XCTAssertFalse(text("Math $a<br>b$ here.").contains(br))
    }

    /// The characters other scanners have already read never sit inside a
    /// break: `[`, `]`, `(`, `)`, a backtick, `$` or a backslash in its
    /// attributes leave the tag as text (GitHub takes it; the pair table,
    /// the code-span table and the formulas were cut on the line with them).
    func testATagHoldingCharactersOtherScannersReadStaysText() {
        check([
            ("g<br title=\"x(y)\">h", "g<br title=\"x(y)\">h"),
            ("i<br title=\"[x]\">j", "i<br title=\"[x]\">j"),
        ])
        XCTAssertFalse(text("[a<br title=\"]\">b](https://example.com)").contains(br))
    }

    // MARK: - White space and the ends

    /// GitHub: `<p>q <br> r</p>` — a browser draws no space at the end of a
    /// line nor at the start of the next.
    func testSpacesAroundABreakAreNotDrawn() {
        check([
            ("q <br> r", "q\(br)r"),
            ("q\t<br>\tr", "q\t\(br)r"),
        ])
    }

    /// A closing delimiter or a link's end between the break and the next
    /// word does not bring the space back (B5): a browser starts the line
    /// at the word. Visible text in between keeps its spaces.
    func testSpacesAfterABreakAreNotDrawnAcrossAClosingDelimiter() {
        check([
            ("**bold <br>** next", "bold\(br)next"),
            ("*a<br>*  b", "a\(br)b"),
            ("_a <br>_ b", "a\(br)b"),
            ("***a<br>*** b", "a\(br)b"),
            ("[a<br>](https://example.com) b", "a\(br)b"),
            ("**a<br>`c` d**", "a\(br)c d"),
            ("a<br>x **b** c", "a\(br)x b c"),
        ])
    }

    /// GitHub: `<p>s<br></p>` (a break ending the text draws nothing),
    /// `<p><br>t</p>` (an empty first line), `<p>u<br><br>v</p>` (an empty
    /// line between).
    func testTheEnds() {
        check([
            ("s<br>", "s"),
            ("s<br>  ", "s"),
            ("<br>t", "\(br)t"),
            ("u<br><br>v", "u\(br)\(br)v"),
        ])
    }

    /// GitHub: `<p>Line ending tag<br>\nnext line.</p>` — the soft break after
    /// the tag is the white space after a break: one break, no space.
    func testATagEndingASourceLineIsOneBreak() {
        check([("Line ending tag<br>\nnext line.", "Line ending tag\(br)next line.")])
    }

    // MARK: - Every text kind

    /// GitHub: `<li>Item one<br>two</li>`; the next line keeps the item's
    /// text column (one paragraph: the item's hanging indent).
    func testAListItem() {
        XCTAssertTrue(text("- Item one<br>two").hasSuffix("Item one\(br)two"), text("- Item one<br>two"))
        XCTAssertTrue(text("1. First<br/>second").hasSuffix("First\(br)second"), text("1. First<br/>second"))
    }

    func testAQuoteAndAnAlert() {
        guard case .blockquote(let quote, _)? = parse("> Quote one<br>two").first?.content else {
            return XCTFail("a quote")
        }
        XCTAssertTrue(String(renderer.renderQuotedBody(quote).characters).hasPrefix("Quote one\(br)two"))
        guard case .alert(_, let alert)? = parse("> [!NOTE]\n> Alert one<br>two").first?.content else {
            return XCTFail("an alert")
        }
        XCTAssertTrue(String(renderer.renderQuotedBody(alert).characters).hasPrefix("Alert one\(br)two"))
    }

    /// GitHub: `<h1>Head one<br>two</h1>`.
    func testAHeading() {
        guard case .heading(let level, let title, _)? = parse("# Head one<br>two").first?.content else {
            return XCTFail("a heading")
        }
        XCTAssertEqual(String(renderer.renderHeader(title, level: level).characters), "Head one\(br)two")
    }

    /// GitHub: `<td>first<br>second</td>` — the main case: a multi-line cell,
    /// still ONE paragraph in the table's string (constraint "Tables").
    func testATableCell() {
        let blocks = parse("| Cell | Other |\n|---|---|\n| first<br>second | slash<br/>b |")
        let measured = BlockHeightMeasurer.measure(blocks: blocks, theme: theme, fontScale: 1,
                                                   contentWidth: 700, math: nil)
        guard let table = measured.tables[blocks[0].id] else { return XCTFail("no table") }
        XCTAssertEqual(table.string.string, "Cell\nOther\nfirst\(br)second\nslash\(br)b\n")
    }

    /// GitHub: `<p>Foot one<br>two ↩</p>` in the footnote list.
    func testAFootnote() {
        let blocks = parse("Note ref[^1].\n\n[^1]: Foot one<br>two")
        guard case .text(let list)? = blocks.last?.content else { return XCTFail("a footnote list") }
        XCTAssertTrue(String(list.characters).contains("Foot one\(br)two"), String(list.characters))
    }

    /// GitHub: `<a href="https://example.com">link one<br>two</a>` — the
    /// break is inside the link: both lines are the link.
    func testLinkText() {
        guard case .text(let attributed)? = parse("A [link one<br>two](https://example.com).").first?.content else {
            return XCTFail("a paragraph")
        }
        XCTAssertEqual(InlineSyntaxTests.structure(of: attributed), "A <https://example.com>{link one\(br)two}.")
    }

    /// GitHub: `<summary>One<br>two</summary>` breaks the caption too.
    func testADetailsSummary() throws {
        let blocks = parse("<details>\n<summary>One<br>two <code>a<br>b</code></summary>\n\nbody\n</details>")
        let summary = try XCTUnwrap(blocks.first { $0.opensContainer != nil })
        guard case .text(let caption) = summary.content else { return XCTFail("a caption") }
        XCTAssertEqual(String(caption.characters).trimmingCharacters(in: .newlines), "One\(br)two a b")
    }

    /// A definition list's definition is inline text too.
    func testADefinition() {
        XCTAssertTrue(text("Term\n: one<br>two").contains("one\(br)two"))
    }

    // MARK: - Heading ids and Contents

    /// GitHub: `head-onetwo-slashthree-spacefour-capsfive`, `one--two`, `ab`,
    /// `xz` — the tag is no text of the id; the spaces around it stay.
    func testHeadingIdsDropTheBreak() {
        let titles = ["Head one<br>two, slash<br/>three, space<br />four, caps<BR>five",
                      "one <br> two", "a<br/>b", "x<BR class=\"y\">z"]
        XCTAssertEqual(HeadingAnchors.ids(for: titles.map(renderer.headingAnchorText)),
                       ["head-onetwo-slashthree-spacefour-capsfive", "one--two", "ab", "xz"])
    }

    /// The Contents sidebar lists a title on one line: the break reads as a
    /// space there, as a Setext title's line break does.
    func testContentsListsTheTitleOnOneLine() {
        let entries = ToCEntry.entries(of: parse("# Head one<br>two"))
        XCTAssertEqual(entries.first?.shownTitle(renderer: renderer), "Head one two")
    }

    // MARK: - Drawn, measured, printed, copied

    /// A break draws exactly as a hard break: the same height in a paragraph,
    /// an item and a quote at several widths.
    func testABreakIsAsTallAsAHardBreak() {
        let pairs = [("Alpha<br>beta gamma", "Alpha  \nbeta gamma"),
                     ("- Alpha<br>beta gamma", "- Alpha  \n  beta gamma"),
                     // A quote's two-space hard break is lost before 1.17
                     // (reported, not this task's): the backslash one.
                     ("> Alpha<br>beta gamma", "> Alpha\\\n> beta gamma"),
                     // A code span first on the line after the break (N2).
                     ("- a<br>`code` rest", "- a  \n  `code` rest"),
                     ("a<br>`code` rest", "a  \n`code` rest"),
                     ("- **a<br>b**", "- **a**  \n  **b**")]
        for (tag, hard) in pairs {
            for width in [CGFloat(200), 600] {
                let a = BlockHeightMeasurer.measure(blocks: parse(tag), theme: theme, fontScale: 1,
                                                    contentWidth: width, math: nil)
                let b = BlockHeightMeasurer.measure(blocks: parse(hard), theme: theme, fontScale: 1,
                                                    contentWidth: width, math: nil)
                XCTAssertEqual(a.table.heights, b.table.heights, "\(tag) @\(Int(width))")
            }
        }
    }

    /// The cell's second line makes its band taller, and the measured row is
    /// the height the table takes laid out as `TableTextView` lays it out
    /// (constraints 1 and 20: measured == drawn).
    @MainActor
    func testATableCellWithABreakMeasuresAsDrawn() {
        let withBreak = parse("| A | B |\n|---|---|\n| first<br>second | x |")
        let oneLine = parse("| A | B |\n|---|---|\n| first second | x |")
        for scale in [CGFloat(1), 1.5] {
            for width in [CGFloat(300), 700] {
                let measured = BlockHeightMeasurer.measure(blocks: withBreak, theme: theme, fontScale: scale,
                                                           contentWidth: width, math: nil)
                let plain = BlockHeightMeasurer.measure(blocks: oneLine, theme: theme, fontScale: scale,
                                                        contentWidth: width, math: nil)
                guard let table = measured.tables[withBreak[0].id] else { return XCTFail("no table") }
                let tag = "@\(Int(width)) ×\(scale)"
                XCTAssertGreaterThan(measured.table.heights[0], plain.table.heights[0], tag)
                let row = measured.table.heights[0] - 2 * BlockLayout.Document.tableOuterVerticalPadding
                let textView = NSTextView(frame: NSRect(x: 0, y: 0, width: width, height: 10))
                textView.configureForSelfSizing()
                textView.installDocumentSelectionLayoutManager()
                textView.textStorage?.setAttributedString(table.string)
                textView.layoutManager?.ensureLayout(for: textView.textContainer!)
                let live = TableTextBuilder.tableHeight(layoutManager: textView.layoutManager!,
                                                        container: textView.textContainer!)
                XCTAssertEqual(row, live, tag)
            }
        }
    }

    /// Print draws the cell as SwiftUI `Text` of the same runs: two lines.
    @MainActor
    func testAPrintedCellDrawsTwoLines() throws {
        func height(_ markdown: String) throws -> Int {
            let text = Text(TableTextBuilder.printableCell(markdown, isHeader: false, renderer: renderer))
            let image = try XCTUnwrap(ImageRenderer(content: text.fixedSize()).cgImage)
            return image.height
        }
        let one = try height("first second")
        let two = try height("first<br>second")
        XCTAssertGreaterThan(two, one + one / 2, "a second line")
    }

    /// The printed block (what `PrintableMath.text` draws for a document
    /// without formulas) of `markdown`'s last text block: the leftmost inked
    /// column of its second line, and its height in points.
    @MainActor
    private func printedSecondLine(_ markdown: String) throws -> (x: Int, height: Int) {
        let blocks = MarkdownBlockParser(theme: MarkdownTheme.exportTheme(for: .light)).parse(markdown)
        guard let attributed = blocks.compactMap({ block -> AttributedString? in
            if case .text(let text) = block.content { return text } else { return nil }
        }).last else { throw XCTSkip("no text block: \(markdown)") }
        let text = Text(MarkdownRenderer.printedLines(attributed)).foregroundColor(.black)
        let image = try XCTUnwrap(ImageRenderer(content: text.fixedSize()).cgImage)
        let width = image.width, height = image.height
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        let context = try XCTUnwrap(CGContext(data: &pixels, width: width, height: height, bitsPerComponent: 8,
                                              bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        // Row 0 of the buffer is the image's top; the lower half is the
        // block's last line (two lines of one size).
        var left = width
        for y in (height / 2)..<height {
            for x in 0..<min(left, width) where pixels[(y * width + x) * 4 + 3] > 0 {
                left = x
                break
            }
        }
        return (left, height)
    }

    /// Print draws through SwiftUI `Text`, which has no hanging indent: the
    /// line after a break in a list item or a definition starts where the
    /// line after a hard break starts there (B1) — measured on the printed
    /// pixels, the hard break's twin as the reference: an item, a nested
    /// item, a task, an ordered item, a definition.
    @MainActor
    func testAPrintedItemLineAfterABreakStartsWhereAHardBreaksDoes() throws {
        let pairs = [("- Item br<br>second", "- Item br\\\n  second"),
                     ("- a\n    - Nested br<br>second", "- a\n    - Nested br\\\n      second"),
                     ("- [ ] Task br<br>second", "- [ ] Task br\\\n  second"),
                     ("1. One br<br>second", "1. One br\\\n   second"),
                     ("Term\n: Def br<br>second", "Term\n: Def br\\\nsecond")]
        for (tag, hard) in pairs {
            let expected = try printedSecondLine(hard).x
            XCTAssertGreaterThan(expected, 0, hard)
            XCTAssertEqual(try printedSecondLine(tag).x, expected, tag)
        }
        XCTAssertEqual(try printedSecondLine("Alpha<br>beta").x, try printedSecondLine("Alpha\\\nbeta").x,
                       "a paragraph: the margin")
    }

    /// The printed lead of the line after a break is the hard break's own
    /// characters EXACTLY: body font and colour, never the run the break
    /// sits in (N1: inside bold it printed 1 px left; strike and a link rode
    /// along), and the line is as tall as the twin's when a code span
    /// starts it (N2). Same x, same height as the hard-break twin.
    @MainActor
    func testThePrintedLeadIsTheBodysWhateverRunTheBreakSitsIn() throws {
        let pairs = [("- **Item br<br>second**", "- **Item br**\\\n  **second**"),
                     ("- ~~Item br<br>second~~", "- ~~Item br~~\\\n  ~~second~~"),
                     ("- [Item br<br>second](https://example.com)",
                      "- [Item br](https://example.com)\\\n  [second](https://example.com)"),
                     ("- [x] Done br<br>second", "- [x] Done br\\\n  ~~second~~"),
                     ("- a<br>`code` rest", "- a\\\n  `code` rest"),
                     ("- a<br>`code`", "- a\\\n  `code`"),
                     ("- **a<br>`code`**", "- **a**\\\n  **`code`**"),
                     ("Term\n: **Def br<br>second**", "Term\n: **Def br**\\\n**second**")]
        for (tag, hard) in pairs {
            let expected = try printedSecondLine(hard)
            let printed = try printedSecondLine(tag)
            XCTAssertEqual(printed.x, expected.x, "x: \(tag)")
            XCTAssertEqual(printed.height, expected.height, "height: \(tag)")
        }
    }

    /// Copied text carries a new line where the break is; RTF keeps the
    /// break inside its paragraph.
    func testCopyCarriesANewLine() {
        let attributed = NSAttributedString(string: "one\(br)two")
        let output = DocumentCopyBuilder.build([.text(attributed)])
        XCTAssertEqual(output.plain, "one\ntwo")
        XCTAssertEqual(output.rtf.string, "one\(br)two")
    }

    /// What each pasteboard type carries (B5): plain text a new line where
    /// the break is (every app reads it as one), RTF the break inside its
    /// paragraph, as drawn (U+2028, read back as such); every other
    /// character the same in both.
    func testEachPasteboardTypeCarriesTheBreakItsOwnWay() throws {
        let attributed = NSAttributedString(string: "one\(br)two\(br)three",
                                            attributes: [.font: NSFont.systemFont(ofSize: 13)])
        let output = DocumentCopyBuilder.build([.text(attributed)])
        XCTAssertEqual(output.plain, output.rtf.string.replacingOccurrences(of: br, with: "\n"))
        let pasteboard = NSPasteboard(name: NSPasteboard.Name("pl.falami.studio.QuickMD.tests.\(UUID().uuidString)"))
        defer { pasteboard.releaseGlobally() }
        DocumentClipboard.write(plain: output.plain, rtf: output.rtf, to: pasteboard)
        XCTAssertEqual(pasteboard.string(forType: .string), "one\ntwo\nthree")
        let rtf = try XCTUnwrap(pasteboard.data(forType: .rtf))
        XCTAssertEqual(NSAttributedString(rtf: rtf, documentAttributes: nil)?.string, "one\(br)two\(br)three")
    }

    // MARK: - A `<br>` line standing alone (B8)

    /// Each block of `markdown`: a text block as its characters, any other
    /// kind as its id's kind (`image`, `heading`, …).
    private func shape(_ markdown: String) -> [String] {
        parse(markdown).map { block in
            if case .text(let text) = block.content { return String(text.characters) }
            return "<" + String(block.id.prefix { $0 != "-" }) + ">"
        }
    }

    /// GitHub (`gh api markdown`, a README): `para⏎<br>⏎para` is ONE
    /// paragraph with a line break; a `<br>` alone between blank lines is a
    /// line of space between the paragraphs (`</p><br><p>`), `<br><br>`
    /// there a paragraph of two empty lines (`<p><br><br></p>`). Here a run
    /// of lines of nothing but `<br>` tags with a blank line or the
    /// document's edge on BOTH sides is a paragraph of one empty line per tag
    /// (before 1.17 the run was dropped: no space at all). Each empty line
    /// holds a space, joined by breaks: a break ending a text draws nothing.
    func testABreakLineStandingAloneIsALineOfSpace() {
        let one = " ", two = " \(br) ", three = " \(br) \(br) "
        // Inside a paragraph the line is its line break: the paragraph's
        // next line (the hard break's one atom, T5p).
        let inside = parse("para one\n<br>\npara two")
        XCTAssertEqual(inside.count, 1)
        DrawnLines.assertBreaks(DrawnLines.of(inside.first), ["para one", "para two"])
        let cases: [(String, [String])] = [
            ("para one\n\n<br>\n\npara two", ["para one", one, "para two"]),
            ("para one\n\n<br><br>\n\npara two", ["para one", two, "para two"]),
            ("para one\n\n<br>\n<br>\n\npara two", ["para one", two, "para two"]),
            ("para one\n\n<br> <br>\n<br/>\n\npara two", ["para one", three, "para two"]),
            ("para one\n\n  <BR>  \n\npara two", ["para one", one, "para two"]),
            ("para one\n\n</br>\n\npara two", ["para one", one, "para two"]),
            ("para one\n\n<br class=\"x\" />\n\npara two", ["para one", one, "para two"]),
            ("<br>\n\npara", [one, "para"]),
            ("para\n\n<br>", ["para", one]),
            ("<br>", [one]),
            ("# Title\n\n<br>\n\n## Next", ["<heading>", one, "<heading>"]),
            // Not standing alone: as before.
            ("![a](a.png)\n<br>\n![b](b.png)", ["<image>", "<image>"]),
            ("para\n\n<br>\n![b](b.png)", ["para", "<image>"]),
            ("![a](a.png)\n<br>\n\npara", ["<image>", "para"]),
            ("para\n\n<br>text after\n\nnext", ["para", "\(br)text after", "next"]),
            ("para\n\n<br></p>\n\nnext", ["para", "next"]),
        ]
        for (markdown, expected) in cases {
            let shown = shape(markdown)
            XCTAssertEqual(shown, expected, markdown.replacingOccurrences(of: "\n", with: "⏎"))
            XCTAssertFalse(shown.contains { $0.lowercased().contains("br") && !$0.contains("text after") },
                           "never the tag's text: \(markdown)")
        }
    }

    /// Indented code (1.17) keeps a `<br>` as the code's text: inside it, and
    /// as an indented line of nothing but `<br>` after a blank line — code,
    /// not a line of space (the code branch reads the line first).
    func testABreakTagInIndentedCodeIsCode() {
        func code(_ markdown: String) -> [String] {
            parse(markdown).compactMap { block in
                if case .codeBlock(let code, _) = block.content { return code }
                return nil
            }
        }
        XCTAssertEqual(code("para\n\n    a<br>b\n    <br>\n\nnext"), ["a<br>b\n<br>"])
        XCTAssertEqual(code("para\n\n    <br>\n\nnext"), ["<br>"])
        XCTAssertEqual(shape("para\n\n    <br>\n\nnext"), ["para", "<code>", "next"])
        XCTAssertEqual(code("para\n\n    <br><br>\n\nnext"), ["<br><br>"])
        // Under a list item: the item's own column decides.
        XCTAssertEqual(code("- item\n\n      <br>\n\nnext"), ["<br>"])
        XCTAssertEqual(shape("- item\n\n  <br>\n\nnext"), ["• item", " ", "next"])
    }

    /// The space is a paragraph's: as tall as a one-line paragraph (two
    /// tags: a two-line one) on screen and in print, its gaps the ones
    /// between two paragraphs; an item's ordered list goes on past it.
    @MainActor
    func testAStandingBreakLineIsAsTallAsAParagraphOfItsLines() throws {
        for (tags, lines) in [("<br>", "x"), ("<br><br>", "x<br>y"), ("<br>\n<br>\n<br>", "x<br>y<br>z")] {
            let spaced = parse("para one\n\n\(tags)\n\npara two")
            let twin = parse("para one\n\n\(lines)\n\npara two")
            for width in [CGFloat(200), 600] {
                XCTAssertEqual(BlockHeightMeasurer.measure(blocks: spaced, theme: theme, fontScale: 1, contentWidth: width,
                                                           math: nil).table.heights,
                               BlockHeightMeasurer.measure(blocks: twin, theme: theme, fontScale: 1, contentWidth: width,
                                                           math: nil).table.heights, "\(tags) @\(Int(width))")
            }
            func printedHeight(_ block: MarkdownBlock) throws -> Int {
                guard case .text(let text) = block.content else { throw XCTSkip("not text") }
                let view = Text(MarkdownRenderer.printedLines(text)).foregroundColor(.black).fixedSize()
                return try XCTUnwrap(ImageRenderer(content: view).cgImage).height
            }
            XCTAssertEqual(spaced.count, 3, tags)
            XCTAssertEqual(try printedHeight(spaced[1]), try printedHeight(twin[1]), "printed: \(tags)")
        }
        // An ordered list keeps counting past a space inside its item (the
        // second item is numbered by its place, not by its `1.`).
        let list = parse("1. one\n\n   <br>\n\n1. two")
        let numbers = list.compactMap { block -> String? in
            guard case .text(let text) = block.content else { return nil }
            return String(text.characters).first(where: \.isNumber).map(String.init)
        }
        XCTAssertEqual(numbers, ["1", "2"])
    }

    /// Inside a quote or an alert the same rule (review nit c): a run of
    /// `<br>` alone between two of its paragraphs is a paragraph of one empty
    /// line per tag, as tall as a paragraph of that many lines (it was an
    /// empty line 3 pt short of one). A `<br>` line inside a paragraph stays
    /// its line break.
    func testInAQuoteABreakLineStandingAloneIsALineOfSpace() {
        XCTAssertEqual(MarkdownRenderer.quotedBodyLines("one\n\n<br>\n\ntwo", definitions: .none),
                       [.text("one"), .blank, .emptyLines(1), .blank, .text("two")])
        XCTAssertEqual(MarkdownRenderer.quotedBodyLines("one\n\n<br><br>\n<br/>\n\ntwo", definitions: .none),
                       [.text("one"), .blank, .emptyLines(3), .blank, .text("two")])
        XCTAssertEqual(MarkdownRenderer.quotedBodyLines("<br>\n\ntwo", definitions: .none), [.emptyLines(1), .blank, .text("two")])
        XCTAssertEqual(MarkdownRenderer.quotedBodyLines("one\n<br>\ntwo", definitions: .none), [.text("one <br> two")])
        XCTAssertEqual(MarkdownRenderer.quotedBodyLines("one\n\n<br>text\n\ntwo", definitions: .none),
                       [.text("one"), .blank, .text("<br>text"), .blank, .text("two")])
        // ONE decision, the page's, on the raw lines
        // (`MarkdownBlockParser.standingLineBreaks`; rev-h5: the quote
        // decided on its drawn lines, where an empty formula, which draws
        // nothing, left the `<br>` line alone): beside `$$$$` or `$$ $$` the
        // line is nothing, as on the page; and a blank line stays only
        // between two lines that are drawn.
        XCTAssertEqual(MarkdownRenderer.quotedBodyLines("<br>\n$$$$", definitions: .none), [])
        XCTAssertEqual(MarkdownRenderer.quotedBodyLines("$$$$\n<br>", definitions: .none), [])
        XCTAssertEqual(MarkdownRenderer.quotedBodyLines("<br>\n$$ $$\n\nend", definitions: .none), [.text("end")])
        XCTAssertEqual(MarkdownRenderer.quotedBodyLines("a\n\n$$$$\n\nb", definitions: .none), [.text("a"), .blank, .text("b")])
        for (body, twin) in [("> <br>\n> $$$$", "> $$$$"), ("> $$$$\n> <br>", "> $$$$"),
                             ("> <br>\n> $$ $$\n>\n> end", "> end"), ("> a\n>\n> $$$$\n>\n> b", "> a\n>\n> b")] {
            XCTAssertEqual(BlockHeightMeasurer.measure(blocks: parse(body), theme: theme, fontScale: 1, contentWidth: 600,
                                                       math: nil).table.heights,
                           BlockHeightMeasurer.measure(blocks: parse(twin), theme: theme, fontScale: 1, contentWidth: 600,
                                                       math: nil).table.heights, body.debugDescription)
        }
        for (spaced, twin) in [("> one\n>\n> <br>\n>\n> two", "> one\n>\n> x\n>\n> two"),
                               ("> [!NOTE]\n> one\n>\n> <br><br>\n>\n> two", "> [!NOTE]\n> one\n>\n> x<br>y\n>\n> two")] {
            for width in [CGFloat(200), 600] {
                XCTAssertEqual(BlockHeightMeasurer.measure(blocks: parse(spaced), theme: theme, fontScale: 1,
                                                           contentWidth: width, math: nil).table.heights,
                               BlockHeightMeasurer.measure(blocks: parse(twin), theme: theme, fontScale: 1,
                                                           contentWidth: width, math: nil).table.heights,
                               "\(spaced) @\(Int(width))")
            }
        }
    }

    /// A hard break is a LINE ENDING inside its paragraph
    /// (`MarkdownRenderer.hardBreakJoin`), read as CommonMark reads one
    /// (GitHub, `gh api markdown`): a formula never spans it (`$x<br>y$` is
    /// text), emphasis and a link run over it (`<em>em<br>phasis</em>`,
    /// `<a>link<br>text</a>`). Before T5p the break cut the paragraph's line,
    /// so all three were drawn as their characters. A line end inside a code
    /// span is no break at all: the span is one span whose backslash or
    /// spaces are code (`<code>code   span</code>`, `<code>code\ span</code>`;
    /// 1.17, `CodeSpanLineEndTests` — until then the characters were lost,
    /// "code span").
    func testAHardBreakIsALineEndingToInlineSyntax() throws {
        func view(_ markdown: String) -> NSAttributedString { DrawnLines.viewString(renderer.render(markdown)) }
        func attributes(of needle: String, in string: NSAttributedString) throws -> [NSAttributedString.Key: Any] {
            let found = (string.string as NSString).range(of: needle)
            XCTAssertNotEqual(found.location, NSNotFound, "\(needle) in \(string.string)")
            return found.location == NSNotFound ? [:] : string.attributes(at: found.location, effectiveRange: nil)
        }
        let codeLook = try attributes(of: "code", in: view("One `code span` two"))
        let emphasisLook = try attributes(of: "em", in: view("*emphasis*"))
        for form in ["  \n", "\\\n"] {
            let label = form.replacingOccurrences(of: "\n", with: "⏎")
            let code = view("One `code\(form)span` two")
            XCTAssertEqual(DrawnLines.of(code).map(\.text),
                           [form == "  \n" ? "One code   span two" : "One code\\ span two"], label)
            for word in ["code", "span"] {
                let look = try attributes(of: word, in: code)
                XCTAssertEqual(look[.font] as? NSFont, codeLook[.font] as? NSFont, "\(word) \(label)")
                XCTAssertEqual(look[.backgroundColor] as? NSColor, codeLook[.backgroundColor] as? NSColor,
                               "\(word) \(label)")
            }

            let formula = renderer.render("A $x\(form)y$ b")
            XCTAssertFalse(BlockTextConverter.containsInlineMath(formula), label)
            DrawnLines.assertBreaks(DrawnLines.of(formula), ["A $x", "y$ b"], label)
            XCTAssertTrue(BlockTextConverter.containsInlineMath(renderer.render("A $x y$ b")), "the control")

            let inline = view("*em\(form)phasis* and [link\(form)text](https://example.com)")
            DrawnLines.assertBreaks(DrawnLines.of(inline), ["em", "phasis and link", "text"], label)
            for word in ["em", "phasis"] {
                XCTAssertEqual(try attributes(of: word, in: inline)[.font] as? NSFont,
                               emphasisLook[.font] as? NSFont, "\(word) \(label)")
            }
            for word in ["link", "text"] {
                XCTAssertEqual(try attributes(of: word, in: inline)[.link] as? URL, URL(string: "https://example.com"),
                               "\(word) \(label)")
            }
        }
    }

    /// A quote paragraph whose reference link is inlined
    /// (`ReferenceLinks.inlined`, quote bodies) is written back as ONE joined
    /// line; since T5p its hard breaks are inside that line
    /// (`MarkdownRenderer.hardBreakJoin`) and must come back as breaks, not
    /// as soft breaks of a re-split line.
    func testAHardBreakInAQuoteSurvivesItsReferenceLink() throws {
        for markdown in ["> see [the docs][d]\\\n> next line\n\n[d]: https://example.com",
                         "> [!NOTE]\n> see [the docs][d]\\\n> next line\n\n[d]: https://example.com",
                         "> first\\\n> see [the docs][d]\\\n> next line\n\n[d]: https://example.com"] {
            let block = try XCTUnwrap(parse(markdown).first)
            let body: String
            switch block.content {
            case .blockquote(let content, _), .alert(_, let content): body = content
            default: return XCTFail("a quote: \(block.id)")
            }
            let lines = DrawnLines.of(renderer.renderQuotedBody(body))
            let expected = markdown.hasPrefix("> first") ? ["first", "see the docs", "next line"]
                : ["see the docs", "next line"]
            DrawnLines.assertBreaks(lines, expected, markdown)
        }
    }

    /// In a quote with a list (1.17 draws it as a list) a line of space
    /// stands where its paragraph stands for the counting walk, owned as the
    /// document's: under an item the list goes on (`2. two`), at the margin
    /// it ends the list — the numbers the same lines draw outside a quote.
    func testInAQuoteALineOfSpaceKeepsTheListsNumbersAsOutside() throws {
        func numbers(_ texts: [String]) -> [String] {
            texts.compactMap { text in
                text.firstIndex(where: \.isNumber).map { String(text[$0...].prefix { $0.isNumber || $0 == "." }) }
            }
        }
        for body in ["1. one\n\n   <br>\n\n1. two", "1. one\n\n<br>\n\n1. two"] {
            let outside = parse(body).compactMap { block -> String? in
                guard case .text(let text) = block.content else { return nil }
                return String(text.characters)
            }.flatMap { $0.components(separatedBy: "\n") }
            let quoted = body.components(separatedBy: "\n").map { $0.isEmpty ? ">" : "> " + $0 }.joined(separator: "\n")
            guard case .blockquote(let content, _)? = parse(quoted).first?.content else { return XCTFail(quoted) }
            let inside = String(renderer.renderQuotedBody(content).characters).components(separatedBy: "\n")
            XCTAssertEqual(numbers(inside), numbers(outside), body.debugDescription)
        }
        XCTAssertEqual(numbers(String(renderer.renderQuotedBody("1. one\n\n   <br>\n\n1. two").characters)
                               .components(separatedBy: "\n")), ["1.", "2."])
    }

    /// Copy writes a line of space as an EMPTY line (review nit c: it wrote
    /// a space, or nothing): between two paragraphs, inside a quote, two
    /// tags as two empty lines; no space anywhere, plain text and RTF.
    func testALineOfSpaceCopiesAsAnEmptyLine() throws {
        func copied(_ markdown: String) throws -> (plain: String, rtf: String) {
            let pieces = try parse(markdown).map { block -> SelectionPiece in
                switch block.content {
                case .text(let text):
                    return .text(try NSAttributedString(text, including: \.documentText))
                case .blockquote(let content, _):
                    return .text(try NSAttributedString(renderer.renderQuotedBody(content), including: \.documentText))
                default:
                    throw XCTSkip("not text: \(block.id)")
                }
            }
            let output = DocumentCopyBuilder.build(pieces)
            return (output.plain, output.rtf.string.replacingOccurrences(of: br, with: "\n"))
        }
        let cases = [("para one\n\n<br>\n\npara two", "para one\n\n\n\npara two"),
                     ("para one\n\n<br><br>\n\npara two", "para one\n\n\n\n\npara two"),
                     ("> one\n>\n> <br>\n>\n> two", "one\n\n\n\ntwo"),
                     ("> one\n>\n> two", "one\n\ntwo")]
        for (markdown, expected) in cases {
            let copy = try copied(markdown)
            XCTAssertEqual(copy.plain, expected, markdown)
            XCTAssertEqual(copy.rtf, expected, "RTF: \(markdown)")
        }
    }

    // MARK: - Linear

    /// The tag scan stops at the next `<` at the latest: a line of N
    /// unfinished tags costs N, not N². Counted, never timed.
    func testTheTagScanIsLinear() {
        func work(_ line: String) -> Int {
            var total = 0
            var index = line.startIndex
            while index < line.endIndex {
                if line.utf8[index] == UInt8(ascii: "<") {
                    var reach = 0
                    _ = HTMLBlockSyntax.lineBreakEnd(line[index...], reach: &reach)
                    total += reach
                }
                index = line.utf8.index(after: index)
            }
            return total
        }
        // `<br a=b<br a=b…`: an unquoted value runs into the next tag — the
        // `<` stop is what keeps it linear (B4).
        for unit in ["<br a=\"x ", "<br a ", "<br title='", "<br\t", "<br a=b c=d ", "<br a=b", "<br a='b<br"] {
            let line = String(repeating: unit, count: 500)
            let small = work(line)
            let large = work(String(repeating: unit, count: 2000))
            XCTAssertLessThanOrEqual(small, 4 * line.utf8.count, "\(unit): \(small) for \(line.utf8.count) bytes")
            XCTAssertLessThanOrEqual(large, 4 * small + 2_000, "\(unit): N \(small), 4N \(large)")
        }
    }

    /// The same inputs through the renderer's inline pass, by CPU cost at n
    /// and 8n (`CostScaling`: linear ~8x, quadratic ~64x), never the clock.
    func testTheInlinePassOverUnfinishedTagsIsLinear() {
        let renderer = self.renderer
        for unit in ["<br a=b", "<br a='b<br", "<br a=\"x "] {
            let cost = CostScaling.compare(small: 400, limit: 24) { count in
                let line = String(repeating: unit, count: count)
                return { _ = renderer.renderInline(line) }
            }
            XCTAssertLessThan(cost.ratio, 24, "\(unit): \(cost)")
        }
    }

    /// A run of `<br>` lines is read once (B8): standing alone or followed by
    /// text, and a line of many tags; CPU cost at n and 8n, never the clock.
    func testStandingBreakLinesAreReadOnce() {
        let parser = MarkdownBlockParser(theme: theme)
        for (head, tail) in [("para\n\n", "\n\nnext"), ("para\n\n", "\nnext"), ("", "")] {
            let cost = CostScaling.compare(small: 300, limit: 24) { count in
                let markdown = head + String(repeating: "<br>\n", count: count) + "<br>" + tail
                return { _ = parser.parse(markdown) }
            }
            XCTAssertLessThan(cost.ratio, 24, "lines \(head.count)/\(tail.count): \(cost)")
        }
        let cost = CostScaling.compare(small: 400, limit: 24) { count in
            let markdown = "para\n\n" + String(repeating: "<br> ", count: count) + "\n\nnext"
            return { _ = parser.parse(markdown) }
        }
        XCTAssertLessThan(cost.ratio, 24, "one line: \(cost)")
        XCTAssertEqual(HTMLBlockSyntax.lineBreakCount(String(repeating: "<br> ", count: 1000)[...]), 1000)
        XCTAssertNil(HTMLBlockSyntax.lineBreakCount((String(repeating: "<br> ", count: 1000) + "x")[...]))
    }

    /// The pin of the walk that marks an item's or a definition's `<br>`
    /// lines (each break was found by a search of the text after the last
    /// one: 0.86 s for 20 000 under an item, 2.9 s for 40 000 under a
    /// definition, rev-p5). A parse-level pin cannot hold it: the parse runs
    /// as Debug code in a test, so at sizes a test can afford its linear
    /// share hides the old search's quadratic one (measured: such a pin
    /// passed with the search back, so it is gone, rev-p6). Marking n
    /// breaks costs linear time, and marks exactly what the search marked:
    /// each break, none of its neighbours, every other attribute and
    /// character kept.
    func testMarkingBreaksIsOneLinearWalk() {
        var lead = AttributedString("    ")
        lead.inlinePresentationIntent = .stronglyEmphasized
        // The search it replaced, kept here as the reference.
        func searched(_ text: AttributedString) -> AttributedString {
            var content = text
            var index = content.startIndex
            while let found = content[index...].range(of: MarkdownRenderer.lineBreak) {
                content[found][PrintedLineLeadAttribute.self] = lead
                content[found][CopiedLineLeadAttribute.self] = "    "
                index = found.upperBound
            }
            return content
        }
        var mixed = AttributedString("a\u{2028}b") + AttributedString("c\u{2028}\u{2028}é")
            + AttributedString("\u{2028}") + AttributedString("e\u{0301}\u{2028}")
        mixed[mixed.characters.index(mixed.startIndex, offsetBy: 1)..<mixed.characters.index(mixed.startIndex, offsetBy: 4)]
            .link = URL(string: "https://x.example")
        for text in [mixed, AttributedString("no break"), AttributedString(""), AttributedString("\u{2028}")] {
            var walked = text
            MarkdownRenderer.markBreaks(&walked, lead: lead)
            XCTAssertEqual(walked, searched(text), String(text.characters).debugDescription)
        }
        let cost = CostScaling.compare(small: 2_000, limit: 16) { count in
            let text = AttributedString(String(repeating: "x\u{2028}", count: count) + "end")
            return {
                var content = text
                MarkdownRenderer.markBreaks(&content, lead: lead)
            }
        }
        XCTAssertLessThan(cost.ratio, 16, "\(cost)")
    }

    /// Each byte another inline scanner reads ends a tag as text — quoted
    /// or not (B4: `$`, a backtick and a backslash each pinned, as the
    /// brackets and `<` are).
    func testEveryRefusedByteMakesTheTagText() {
        for byte in ["[", "]", "(", ")", "`", "$", "\\", "<"] {
            for tag in ["<br title=\"x\(byte)y\">", "<br title='x\(byte)y'>", "<br title=x\(byte)y>",
                        "<br title=\(byte)y>"] {
                XCTAssertNil(HTMLBlockSyntax.lineBreakEnd(tag[...]), tag)
            }
        }
        XCTAssertNotNil(HTMLBlockSyntax.lineBreakEnd("<br title=\"x y\">"[...]))
    }
}

/// Since T5p a hard break is a line break INSIDE its paragraph, so an item
/// with hard breaks is one joined line of the text run, and a long list is
/// cut into rows of at most `textChunkLineLimit` drawn lines BETWEEN items,
/// never inside one (a long plain paragraph at its breaks). Everything that
/// maps a source line to a row — the editor's landing and ⌘E, the reopened
/// place, Back / Forward, the list's own anchor across a re-parse (the
/// side-by-side preview), Contents, folds, section copy, search and ⌘G —
/// reads `MarkdownBlock.sourceLine` of those rows: pinned here on one
/// document with hard breaks in list items (cut into two rows), in a
/// definition and in a footnote.
final class HardBreakPlacesTests: XCTestCase {

    private let theme = MarkdownTheme.cached(for: .light)

    private func parse(_ lines: [String]) -> [MarkdownBlock] {
        MarkdownBlockParser(theme: theme).parse(lines.joined(separator: "\n"))
    }

    /// Enough hard-broken items for two rows (`textChunkLineLimit` lines each).
    private static let itemCount = MarkdownBlockParser.textChunkLineLimit + 10

    /// Each item: its line ending in two spaces, a line ending in a
    /// backslash, a last line. Every source line's words are its own.
    private static let document: [String] = {
        var lines = ["# Guide", ""]
        for n in 1...itemCount {
            lines += ["\(n). item \(n)  ", "   line two \(n)\\", "   line three \(n)"]
        }
        return lines + ["", "Term", ": first part  ", "second part", "", "Text with a note[^n].", "", "# Next", "",
                        "After.", "", "[^n]: footnote start  ", "    footnote end"]
    }()

    /// The words a source line draws: no indent, marker, `[^n]` or break.
    private static func words(of line: String) -> String {
        var text = Substring(line.drop(while: { $0 == " " }))
        if let marker = text.firstRange(of: /^(\d+\. |#+ |: )/) { text = text[marker.upperBound...] }
        if let note = text.firstIndex(of: "[") { text = text[..<note] }
        while text.hasSuffix(" ") || text.hasSuffix("\\") { text = text.dropLast() }
        return String(text)
    }

    private func text(_ block: MarkdownBlock) -> AttributedString? {
        if case .text(let text) = block.content { return text }
        return nil
    }

    /// What a row shows, as characters (a heading its title).
    private func shown(_ block: MarkdownBlock) -> String {
        switch block.content {
        case .text(let text): return String(text.characters)
        case .heading(_, let title, _): return title
        default: return block.id
        }
    }

    private var footnoteLine: Int { Self.document.firstIndex { $0.hasPrefix("[^n]:") }! }

    /// The list's rows: several, each starting at an item's first line and
    /// drawing at most `textChunkLineLimit` lines.
    private func listRows(_ blocks: [MarkdownBlock]) throws -> [Int] {
        var rows = [try XCTUnwrap(blocks.firstIndex { shown($0).hasPrefix("1. item 1") })]
        while let last = rows.last, last + 1 < blocks.count, blocks[last + 1].joinsPrevious { rows.append(last + 1) }
        XCTAssertGreaterThan(rows.count, 1, "cut into rows")
        for row in rows {
            let lines = DrawnLines.of(blocks[row])
            XCTAssertNotNil(lines.first?.text.wholeMatch(of: /\d+\. item \d+/), "cut between items: \(lines.first?.text ?? "")")
            XCTAssertLessThanOrEqual(lines.count, MarkdownBlockParser.textChunkLineLimit)
        }
        return rows
    }

    /// A plain paragraph of more hard-broken lines than a row holds is cut at
    /// its breaks into rows of `textChunkLineLimit` lines (as before T5p):
    /// one row would lay the whole paragraph out at the first paint (10 000
    /// lines: 1.7x its CPU). Each row starts at its first line's source
    /// line, draws its lines once and in order at the paragraph's x — an
    /// item's paragraph at the item's text.
    func testALongHardBrokenParagraphIsCutAtItsBreaks() throws {
        let limit = MarkdownBlockParser.textChunkLineLimit
        let count = 3 * limit + 5
        let lines = (0..<count).map { "line \($0) of the paragraph  " }
        for (prefix, indent) in [([String](), ""), (["1. an item", ""], "   ")] {
            let blocks = parse(prefix + lines.map { indent + $0 })
            let rows = blocks.indices.filter { shown(blocks[$0]).contains("of the paragraph") }
            XCTAssertEqual(rows.map { blocks[$0].joinsPrevious }, [false, true, true, true], "\(prefix)")
            XCTAssertEqual(rows.map { blocks[$0].sourceLine }, (0..<4).map { prefix.count + $0 * limit })
            let drawn = rows.flatMap { DrawnLines.of(blocks[$0]) }
            XCTAssertEqual(drawn.map(\.text), lines.map { $0.trimmingCharacters(in: .whitespaces) })
            for row in rows { XCTAssertEqual(Set(DrawnLines.of(blocks[row]).map(\.paragraph)).count, 1, "\(row)") }
            let x = prefix.isEmpty ? 0 : try XCTUnwrap(DrawnLines.x(of: "an item", in: try XCTUnwrap(text(blocks[0]))))
            for line in drawn { XCTAssertEqual(line.x, x, accuracy: 0.01, "\(line)") }
        }
    }

    /// Select all + Copy reads a cut paragraph as ONE paragraph: its lines in
    /// order, each once, a line break at every hard break and at every cut
    /// (a continuation row joins with the line break it replaced), never a
    /// blank line — in a plain paragraph and in an item's. (An item's
    /// paragraph carries the item's indent in its characters at the start of
    /// each row, `renderItemParagraph`, as release did on every line: read
    /// without it.)
    func testACutParagraphCopiesAsItsLines() throws {
        let limit = MarkdownBlockParser.textChunkLineLimit
        let lines = (0..<(2 * limit + 5)).map { "line \($0) of the paragraph" }
        for (prefix, indent, head) in [([String](), "", ""), (["1. an item", ""], "   ", "1. an item\n\n")] {
            let blocks = parse(prefix + lines.map { indent + $0 + "  " })
            func text(_ block: MarkdownBlock) -> NSAttributedString? {
                guard case .text(let attributed) = block.content else { return nil }
                return BlockTextConverter.makeNSAttributedString(from: attributed, hasInlineMath: false, theme: theme,
                                                                 fontScale: 1, math: .none)
            }
            XCTAssertEqual(blocks.filter(\.joinsPrevious).count, 2, "cut into three rows: \(prefix)")
            let all = try XCTUnwrap(DocumentSelection.selectAll(rowCount: blocks.count) { text(blocks[$0])?.length ?? 1 })
            let copied = DocumentCopyBuilder.build(parts: SelectionRows.parts(of: all, blocks: blocks, text: text,
                                                                              table: { _ in nil })).plain
            let read = copied.trimmingCharacters(in: .newlines).components(separatedBy: "\n")
                .map { $0.drop(while: { $0 == " " }) }.joined(separator: "\n")
            XCTAssertEqual(read, head + lines.joined(separator: "\n"), "\(prefix)")
        }
    }

    /// Copy writes the line after a hard break under its item's text, with
    /// the characters `markBreaks` marks the break with — what copy wrote
    /// before T5p, when the break was a new paragraph starting with them: in
    /// an item, nested items (each level its own indent), an ordered and a
    /// task item, an item's later paragraph, items in quotes, definitions.
    /// A plain paragraph, a quote's and an alert's own text have none: their
    /// line starts the line, as it did. A `<br>` in an item is the same atom
    /// (T5p) and copies the same way; an empty line stays empty. RTF keeps
    /// the break inside its paragraph, whose style places the line: no
    /// characters after it.
    func testAHardBrokenLineCopiesUnderItsText() throws {
        let renderer = MarkdownRenderer(theme: theme)
        func copied(_ markdown: String) throws -> DocumentCopyOutput {
            let blocks = MarkdownBlockParser(theme: theme).parse(markdown)
            func text(_ block: MarkdownBlock) -> NSAttributedString? {
                switch block.content {
                case .text(let attributed):
                    return BlockTextConverter.makeNSAttributedString(from: attributed, hasInlineMath: false,
                                                                     theme: theme, fontScale: 1, math: .none)
                case .blockquote(let content, _), .alert(_, let content):
                    return BlockTextConverter.quotedBody(renderer.renderQuotedBody(content), renderer: renderer,
                                                         math: .none)
                default:
                    return nil
                }
            }
            let all = try XCTUnwrap(DocumentSelection.selectAll(rowCount: blocks.count) { text(blocks[$0])?.length ?? 1 })
            return DocumentCopyBuilder.build(parts: SelectionRows.parts(of: all, blocks: blocks, text: text,
                                                                        table: { _ in nil }))
        }
        let cases = [("- a  \n  b", "• a\n    b"),
                     ("- a\\\n  b", "• a\n    b"),
                     ("- a  \n  **b**", "• a\n    b"),
                     ("- a  \n  b  \n  c\n- d", "• a\n    b\n    c\n• d"),
                     ("- x\n  - a  \n    b", "• x\n    • a\n        b"),
                     ("- x\n  - y\n    - a  \n      b  \n      c",
                      "• x\n    • y\n        • a\n            b\n            c"),
                     ("1. a  \n   b", "1. a\n    b"),
                     ("- [ ] a  \n  b", "☐ a\n    b"),
                     ("- x\n\n  a  \n  b", "• x\n\n    a\n    b"),
                     ("> - a  \n>   b", "• a\n    b"),
                     ("> > - a  \n> >   b", "• a\n    b"),
                     ("Term\n: a  \n  b", "Term\n    a\n    b"),
                     ("Term\n: a  \n  b\n: c\\\n  d", "Term\n    a\n    b\n    c\n    d"),
                     ("a  \nb", "a\nb"),
                     ("> a  \n> b", "a\nb"),
                     ("> [!NOTE]\n> a  \n> b", "a\nb"),
                     ("- a<br>b", "• a\n    b"),
                     ("- a<br><br>b", "• a\n\n    b")]
        for (markdown, expected) in cases {
            let output = try copied(markdown)
            XCTAssertEqual(output.plain, expected, markdown.debugDescription)
            XCTAssertFalse(output.rtf.string.contains(MarkdownRenderer.lineBreak + " "), "RTF: \(markdown.debugDescription)")
        }
    }

    /// A line after a hard break is the paragraph's TEXT, also where a cut
    /// starts a row with it, alone or with more lines: `␣␣␣␣# x`,
    /// `␣␣␣␣## y` and `␣␣␣␣---` after a break are no heading and no rule
    /// (GitHub: `line<br># x`), at the paragraph's size, in a plain
    /// paragraph and in an item's. (`␣␣␣␣---` as the paragraph's LAST line
    /// is read as a Setext underline, and `␣␣␣␣***` as a rule, by the block
    /// loop before any row is cut: not this rule's.)
    func testARowCutAtABreakStartsWithText() throws {
        let limit = MarkdownBlockParser.textChunkLineLimit
        for (written, counts) in [("# x", [2 * limit, limit + 1]), ("## y", [2 * limit, limit + 1]), ("---", [2 * limit])] {
            for count in counts {
                var lines = (0..<count).map { "line \($0) of the paragraph  " }
                lines[limit] = "    \(written)  "
                for (prefix, indent) in [([String](), ""), (["1. an item", ""], "   ")] {
                    let blocks = parse(prefix + lines.map { indent + $0 })
                    let rows = blocks.indices.filter {
                        shown(blocks[$0]).contains("of the paragraph") || shown(blocks[$0]).contains(written)
                    }.filter { $0 >= prefix.count / 2 }
                    let message = "\(written) \(count) \(prefix)"
                    XCTAssertEqual(rows.count, 2, message)
                    guard rows.count == 2, let cut = text(blocks[rows[1]]), let first = text(blocks[rows[0]]) else {
                        continue
                    }
                    XCTAssertTrue(blocks[rows[1]].joinsPrevious, message)
                    XCTAssertEqual(DrawnLines.of(blocks[rows[1]]).first?.text, written, message)
                    let shownCut = DrawnLines.viewString(cut), shownFirst = DrawnLines.viewString(first)
                    let size = { (string: NSAttributedString, needle: String) -> CGFloat? in
                        let found = (string.string as NSString).range(of: needle)
                        guard found.location != NSNotFound else { return nil }
                        return (string.attribute(.font, at: found.location, effectiveRange: nil) as? NSFont)?.pointSize
                    }
                    XCTAssertEqual(size(shownCut, written), size(shownFirst, "line 0"), "at the paragraph's size: \(message)")
                }
            }
        }
    }

    /// ⌘E's landing and the editor's caret line (`SourceEditSupport
    /// .blockIndex(containingLine:)`): every line of the list, the
    /// definition and the text lands on the row that draws its words.
    func testEverySourceLineLandsOnTheRowThatDrawsIt() throws {
        let blocks = parse(Self.document)
        _ = try listRows(blocks)
        for (index, line) in Self.document.enumerated() where index < footnoteLine && !MarkdownRenderer.isBlankLine(line) {
            let row = try XCTUnwrap(SourceEditSupport.blockIndex(containingLine: index, in: blocks))
            XCTAssertTrue(shown(blocks[row]).contains(Self.words(of: line)),
                          "line \(index) \(line) → row \(row) \(blocks[row].id)")
            var landing = SourceEditLanding()
            let info = SourceEditSession.LeaveInfo(caretLine: index, shouldLand: true, sequence: 1)
            XCTAssertEqual(landing.leave(info, installedBlocksAreCurrent: true, blocks: blocks), blocks[row].id)
        }
    }

    /// ⌘E from reading opens the editor at the line a row's first drawn
    /// line comes from — for each row of the cut list too.
    func testARowOpensTheEditorAtItsFirstLine() throws {
        let blocks = parse(Self.document)
        _ = try listRows(blocks)
        for row in blocks.indices where blocks[row].sourceLine < footnoteLine {
            let line = try XCTUnwrap(DocumentReadingPosition.editorLine(selection: nil, topRow: row, blocks: blocks))
            let first = DrawnLines.of(blocks[row]).first?.text ?? shown(blocks[row])
            XCTAssertTrue(first.contains(Self.words(of: Self.document[line - 1])),
                          "row \(row) \(first) opens line \(line): \(Self.document[line - 1])")
        }
    }

    /// The reopened place (T2c), Back / Forward and the list's own anchor
    /// after a re-parse (the side-by-side preview) find the list's second
    /// row again.
    func testAPlaceInAHardBrokenListIsFoundAgain() throws {
        let blocks = parse(Self.document)
        let rows = try listRows(blocks)
        let second = rows[1]
        let place = NavigationPlace(block: blocks[second], row: second, offset: 40, blockHeight: 400)

        var places = ReadingPlaces()
        _ = places.save(place, path: "/hard-breaks.md")
        let stored = try XCTUnwrap(places.entry(forPath: "/hard-breaks.md"))
        var work = 0
        XCTAssertEqual(ReadingPlaces.resolve(stored, in: blocks, work: &work), .init(row: second, match: .hint))
        let inserted = parse(["Added paragraph.", ""] + Self.document)
        XCTAssertEqual(ReadingPlaces.resolve(stored, in: inserted, work: &work),
                       .init(row: second + 1, match: .hint), "the row at its line holds its fingerprint")

        var history = NavigationHistory()
        let next = try XCTUnwrap(blocks.firstIndex { shown($0) == "Next" })
        history.record(from: place, to: NavigationPlace(block: blocks[next], row: next))
        XCTAssertEqual(history.go(.back, in: blocks)?.row, second)

        // A word typed into an item of the first row (the preview re-parses
        // the buffer): the same rows, the anchor where it was.
        var typed = Self.document
        let at = try XCTUnwrap(typed.firstIndex(of: "   line three 5"))
        typed[at] = "   line three 5 typed"
        let edited = parse(typed)
        XCTAssertEqual(try listRows(edited), rows)
        XCTAssertEqual(AnchorResolver.resolve(place, in: edited), .init(row: second, match: .hint))
    }

    /// Contents jumps to each heading's row, a fold hides every row of its
    /// section (both list rows, the definition, the text) and section copy
    /// cuts the same lines, hard breaks as written.
    func testContentsFoldsAndSectionCopyKeepTheirRows() throws {
        let blocks = parse(Self.document)
        let rows = try listRows(blocks)
        let entries = ToCEntry.entries(of: blocks)
        XCTAssertEqual(entries.map(\.title), ["Guide", "Next"])
        for entry in entries {
            let row = try XCTUnwrap(blocks.firstIndex { $0.id == entry.id })
            XCTAssertEqual(shown(blocks[row]), entry.title)
            XCTAssertEqual(Self.document[entry.sourceLine], "# " + entry.title)
        }
        let guide = try XCTUnwrap(blocks.firstIndex { $0.id == entries[0].id })
        let next = try XCTUnwrap(blocks.firstIndex { $0.id == entries[1].id })
        let sections = SectionBounds.sections(of: blocks)
        XCTAssertEqual(sections.map(\.row), [guide, next])
        XCTAssertEqual(sections[0].body, (guide + 1)..<next)
        XCTAssertTrue(rows.allSatisfy(sections[0].body.contains))

        let section = try XCTUnwrap(SectionExtractor.extractSection(from: Self.document.joined(separator: "\n"),
                                                                    entry: entries[0], blocks: blocks))
        let nextLine = try XCTUnwrap(Self.document.firstIndex(of: "# Next"))
        XCTAssertEqual(section, Self.document[..<nextLine].joined(separator: "\n")
            .trimmingCharacters(in: .newlines))
    }

    /// Search counts every item's line after a break in reading order across
    /// the rows, and ⌘G steps from the first row into the second.
    func testSearchKeepsItsOrderAcrossTheCutRows() throws {
        let blocks = parse(Self.document)
        let rows = try listRows(blocks)
        let ids = DocumentSearch.computeMatches(in: blocks, term: "line two").matchBlockIds
        let perRow = rows.map { row in shown(blocks[row]).components(separatedBy: "line two").count - 1 }
        XCTAssertEqual(perRow.reduce(0, +), Self.itemCount)
        XCTAssertEqual(ids, zip(rows, perRow).flatMap { Array(repeating: blocks[$0].id, count: $1) })
        let step = try XCTUnwrap(DocumentSearch.focus(in: ids, at: perRow[0]))
        XCTAssertEqual(step.blockId, blocks[rows[1]].id)
        XCTAssertEqual(step.occurrence, 0)
        // Across a hard break of the definition and of the footnote.
        XCTAssertEqual(DocumentSearch.computeMatches(in: blocks, term: "first part second").matchBlockIds.count, 1)
        XCTAssertEqual(DocumentSearch.computeMatches(in: blocks, term: "start footnote end").matchBlockIds.count, 1)
    }
}

/// A hard break, since T5p the `<br>` atom inside its paragraph, is measured
/// as it is drawn (constraint 1): in every text kind, at three widths and
/// three zooms, the row the measurer gives is the height the row's text view
/// lays its string out at — the view's own stack (`SelfSizingTextView`, the
/// document layout manager) and its sizing (`measuredHeight(forWidth:)`) —
/// with the chrome the kind's parity test adds (`BlockHeightMeasurerTests`).
/// The three breaks, a break at the block's end, two in a row and one
/// before a nested list.
final class HardBreakMeasureTests: XCTestCase {

    private let theme = MarkdownTheme.cached(for: .light)

    static let fixtures: [String] = {
        let wrap = "long enough to wrap at the narrowest width under test, twice at least"
        var all: [String] = []
        for form in ["  \n", "\\\n"] {
            all += [
                "A paragraph \(wrap), then\(form)its next line, \(wrap).",
                "**Bold over\(form)the break** and on",
                "- An item \(wrap)\(form)  its next line\n- the next item",
                "- [ ] A task\(form)  its next line\n- [x] Done task \(wrap)\(form)  its struck next line",
                "1. Ordered\(form)   its next line\n2. second",
                "- outer\n  - nested item\(form)    its next line",
                "Term\n: A definition \(wrap)\(form)  its next line",
                "> [!NOTE]\n> An alert \(wrap)\\\n> its next line",
                "Text[^n].\n\n[^n]: A note \(wrap)\(form)    its next line",
                "line one\(form)line two\(form)line three",
                "two in a row\(form)<br>\nafter an empty line",
                "- an item\(form)  - a nested item after the break",
                "The block ends in a break" + (form == "  \n" ? "  " : "\\"),
            ]
        }
        all += ["> A quote \(wrap)\\\n> its next line", "> > Nested quote\\\n> > its next line",
                "> A quote \(wrap)  \n> its next line", "> > Nested quote  \n> > its next line",
                "> [!NOTE]\n> An alert \(wrap)  \n> its next line", "> - an item in a quote  \n>   its next line",
                "first line\n<br>\nsecond line", "- item\n  <br>\n  its next line",
                "> quoted\n> <br>\n> its next line"]
        return all
    }()

    /// The height the row's text view lays `string` out at, `width` wide:
    /// its display stack (configured and installed as `BlockTextView` does)
    /// and its sizing stack (`addMeasuringStack`, what
    /// `SelfSizingTextView.measuredHeight(forWidth:)` lays out), which agree.
    private func drawnHeight(_ string: NSAttributedString, width: CGFloat) throws -> CGFloat {
        let view = NSTextView(frame: NSRect(x: 0, y: 0, width: width, height: 10))
        view.configureForSelfSizing()
        view.installDocumentSelectionLayoutManager()
        view.textStorage?.setAttributedString(string)
        let layoutManager = try XCTUnwrap(view.layoutManager)
        let container = try XCTUnwrap(view.textContainer)
        layoutManager.ensureLayout(for: container)
        let drawn = ceil(layoutManager.usedRect(for: container).height)
        let sizing = view.addMeasuringStack()
        sizing.container.containerSize = NSSize(width: width, height: CGFloat.greatestFiniteMagnitude)
        sizing.layoutManager.ensureLayout(for: sizing.container)
        XCTAssertEqual(ceil(sizing.layoutManager.usedRect(for: sizing.container).height), drawn,
                       "the view's sizing = its own layout")
        return drawn
    }

    func testAHardBreakIsMeasuredAsItIsDrawnInEveryTextKind() throws {
        var checked = 0
        for markdown in Self.fixtures {
            for zoom in [CGFloat(1), 1.5, 2] {
                let blocks = MarkdownBlockParser(theme: theme, fontScale: zoom).parse(markdown)
                for width in [CGFloat(300), 520, 800] {
                    let measured = BlockHeightMeasurer.measure(blocks: blocks, theme: theme, fontScale: zoom,
                                                               contentWidth: width, math: nil)
                    for (index, block) in blocks.enumerated() {
                        let label = "\(markdown.replacingOccurrences(of: "\n", with: "⏎")) ×\(zoom) @\(Int(width))"
                        guard let string = measured.converted[block.id] else { continue }
                        XCTAssertEqual(measured.table.kinds[index], .exact, label)
                        let expected: CGFloat
                        switch block.content {
                        case .text:
                            expected = try drawnHeight(string, width: width)
                        case .blockquote(_, let level):
                            expected = try drawnHeight(string, width: BlockLayout.Quote.bodyWidth(contentWidth: width,
                                                                                                 level: level))
                                + 2 * BlockLayout.Quote.verticalPadding
                        case .alert:
                            expected = BlockLayout.Alert.titleRowHeight(theme: theme, fontScale: zoom)
                                + BlockLayout.Alert.stackSpacing
                                + (try drawnHeight(string, width: BlockLayout.Alert.bodyWidth(contentWidth: width)))
                                + 2 * BlockLayout.Alert.verticalPadding
                                + 2 * BlockLayout.Document.alertOuterVerticalPadding
                        default:
                            continue
                        }
                        XCTAssertEqual(measured.table.heights[index], expected, accuracy: 0.5, "\(block.id) \(label)")
                        checked += 1
                    }
                }
            }
        }
        XCTAssertGreaterThan(checked, Self.fixtures.count * 9)
    }
}

/// A line end INSIDE a code span is the code's (CommonMark 6.1: a line
/// ending in a code span is a space, and a backslash there is a character):
/// a backslash or two spaces ending the line are kept as code and draw no
/// break, `` `a\⏎b` `` is the code "a\ b", `` `a␣␣⏎b` `` "a␣␣␣b"
/// (markdown-it-py `<code>a\ b</code>`, `<code>a   b</code>`). Until 1.17 the
/// line was read as a hard break before inline reading, so the `\` or the
/// spaces were lost ("a b"), a `<br>` line in the span was folded into a
/// break the span then drew as a space, and a lazy `===` after such a line
/// in a quote kept its escape (`\===`). The join decides it once per
/// paragraph with the paragraph's code spans known
/// (`MarkdownRenderer.joinSoftBreaksIndexed`); outside a code span every
/// break is what it was (D50: one drawn break per `<br>` tag).
final class CodeSpanLineEndTests: XCTestCase {

    private let theme = MarkdownTheme.cached(for: .light)
    private var renderer: MarkdownRenderer { MarkdownRenderer(theme: theme) }
    private let br = "\u{2028}"

    private func parse(_ markdown: String) -> [MarkdownBlock] {
        MarkdownBlockParser(theme: theme).parse(markdown)
    }

    /// Each text block's characters, without final newlines; a quote's or
    /// an alert's body as its view draws it.
    private func texts(_ markdown: String) -> [String] {
        parse(markdown).compactMap { block -> String? in
            var text: String
            switch block.content {
            case .text(let attributed): text = String(attributed.characters)
            case .blockquote(let content, _), .alert(_, let content):
                text = String(renderer.renderQuotedBody(content).characters)
            default: return nil
            }
            while text.hasSuffix("\n") { text.removeLast() }
            return text
        }
    }

    private func check(_ cases: [(markdown: String, expected: [String])], file: StaticString = #filePath,
                       line: UInt = #line) {
        for (markdown, expected) in cases {
            XCTAssertEqual(texts(markdown), expected, markdown.debugDescription, file: file, line: line)
        }
    }

    /// A paragraph: the backslash or the spaces are code, a second span,
    /// a longer run, link text, a line after the end that would be an
    /// item's (no escape shows in the code), and three lines in one span.
    func testALineEndInsideACodeSpanIsTheCodes() {
        check([
            ("`a\\\nb`", ["a\\ b"]),
            ("`a  \nb`", ["a   b"]),
            ("`a\\\nb` `c\\\nd`", ["a\\ b c\\ d"]),
            ("``a\\\nb`` c", ["a\\ b c"]),
            ("[t `a\\\nb`](https://example.com)", ["t a\\ b"]),
            ("`a\\\n2. b`", ["a\\ 2. b"]),
            ("`a  \nb\\\nc`", ["a   b\\ c"]),
            // A span, then a break of the paragraph's own.
            ("`a\\\nb`\\\nc", ["a\\ b\(br)c"]),
        ])
        // The kept characters are drawn as the code they are.
        guard case .text(let text)? = parse("x `a\\\nb` y").first?.content else { return XCTFail("a paragraph") }
        let string = DrawnLines.viewString(text)
        let code = (string.string as NSString).range(of: "a\\ b")
        XCTAssertNotEqual(code.location, NSNotFound, string.string)
        guard code.location != NSNotFound,
              case .text(let plain)? = parse("x `a b` y").first?.content else { return }
        let look = DrawnLines.viewString(plain)
        let codeFont = look.attribute(.font, at: (look.string as NSString).range(of: "a b").location, effectiveRange: nil)
        for offset in 0..<code.length {
            XCTAssertEqual(string.attribute(.font, at: code.location + offset, effectiveRange: nil) as? NSFont,
                           codeFont as? NSFont, "offset \(offset)")
        }
    }

    /// Outside a code span a hard break is one, as before: after a closed
    /// span, in a run that closes nowhere, after an escaped backtick, in an
    /// autolink that holds the backtick.
    func testABreakOutsideACodeSpanStaysABreak() {
        check([
            ("`a`\\\nb", ["a\(br)b"]),
            ("`a`  \nb", ["a\(br)b"]),
            ("x `unclosed\\\nb", ["x `unclosed\(br)b"]),
            ("x ``a\\\nb` c", ["x ``a\(br)b` c"]),
            ("\\`a\\\nb`", ["`a\(br)b`"]),
            ("<http://x.example/`a>\\\nb`", ["http://x.example/`a\(br)b`"]),
        ])
    }

    /// Quotes, alerts, notes, items and definitions read it alike.
    func testEveryTextKindReadsItAlike() {
        check([
            ("> `a\\\n> b`", ["a\\ b"]),
            ("> `a  \n> b`", ["a   b"]),
            ("> [!NOTE]\n> `a\\\n> b`", ["a\\ b"]),
            ("> [!NOTE]\n> `a  \n> b`", ["a   b"]),
            ("- `a\\\n  b`", ["• a\\ b"]),
            ("1. `a  \n   b`", ["1. a   b"]),
            // An alert's first line shaped like a fence goes on with the
            // marker's paragraph (`alertFirstLine`): past a line end inside
            // the span it opens too; when the span never closes, the break
            // stands and the line is drawn as written, as before.
            ("> [!NOTE]\n>     ```a\\\n>     b```", ["a\\ b"]),
            ("> [!NOTE]\n>     ```a  \n>     b```", ["a   b"]),
            ("> [!NOTE]\n>     ```a\\\n>     b\n>     c```", ["a\\ b c"]),
            ("> [!NOTE]\n>     ```a\\\n>     b ` c", ["```a\(br)b ` c"]),
        ])
        XCTAssertTrue(texts("x[^1]\n\n[^1]: `a\\\n    b`").last?.contains("a\\ b") == true,
                      texts("x[^1]\n\n[^1]: `a\\\n    b`").description)
        XCTAssertTrue(texts("x[^1]\n\n[^1]: `a  \n    b`").last?.contains("a   b") == true,
                      texts("x[^1]\n\n[^1]: `a  \n    b`").description)
        XCTAssertTrue(texts("Term\n: `a\\\n  b`").first?.contains("a\\ b") == true, texts("Term\n: `a\\\n  b`").description)
        // A quote whose reference link is inlined keeps it too.
        XCTAssertEqual(texts("> [r][d] `a\\\n> b`\n\n[d]: https://example.com"), ["r a\\ b"])
    }

    /// A quote's body whose reference link is inlined (`ReferenceLinks
    /// .inlined`) is written back as the lines it was joined from, each
    /// with its own source line (`bodySourceLines`): a line end inside a
    /// code span is a line end again, which the renderer's join reads as
    /// the span's, so the drawn text is the same (before the headings
    /// round's write-back it joined its line, and the line after the
    /// span's break was given the line before it).
    func testAnInlinedQuoteKeepsEachLinesSourceLine() throws {
        let block = try XCTUnwrap(parse("> [r][d] `a\\\n> b`\\\n> c\n\n[d]: https://example.com").first)
        guard case .blockquote(let content, _) = block.content else { return XCTFail("a quote: \(block.id)") }
        XCTAssertEqual(content.components(separatedBy: "\n").count, 3, content)
        XCTAssertEqual(block.bodySourceLines, [0, 1, 2], content)
        XCTAssertEqual(texts("> [r][d] `a\\\n> b`\\\n> c\n\n[d]: https://example.com"), ["r a\\ b\(br)c"])
    }

    /// A `<br>` line inside a code span is the code's text, a space before
    /// and after it (markdown-it-py `<code>a\ &lt;br&gt; b</code>`): never
    /// folded into a break the span drew as a space (the tag was lost, or
    /// drawn with the backslash gone). Outside a code span the fold is as
    /// before (D50): `a\⏎<br>⏎b` two breaks.
    func testABreakLineInsideACodeSpanIsCode() {
        check([
            ("`a\\\n<br>\nb`", ["a\\ <br> b"]),
            ("`a\n<br>\nb`", ["a <br> b"]),
            ("`a  \n<br>  \nb`", ["a   <br>   b"]),
            ("`a\\\n<br>\n<br>\nb`", ["a\\ <br> <br> b"]),
            ("`a\\\n<br><br>\nb`", ["a\\ <br><br> b"]),
            ("- `a\\\n  <br>\n  b`", ["• a\\ <br> b"]),
            ("> `a\\\n> <br>\n> b`", ["a\\ <br> b"]),
            ("`a`\\\n<br>\nb", ["a\(br)\(br)b"]),
            ("`a`\n<br>\nb", ["a\(br)b"]),
            ("a\\\n<br>\n`b\\\nc`", ["a\(br)\(br)b\\ c"]),
        ])
        XCTAssertTrue(texts("Term\n: `a\\\n  <br>\n  b`").first?.contains("a\\ <br> b") == true,
                      texts("Term\n: `a\\\n  <br>\n  b`").description)
        XCTAssertTrue(texts("Term\n: a\\\n  <br>\n  b").first?.contains("a\(br)\(br)b") == true,
                      texts("Term\n: a\\\n  <br>\n  b").description)
    }

    /// A lazy underline-shaped line after a quote line whose end is inside
    /// a code span is more of the span, as written (markdown-it-py
    /// `<code>a\ === b</code>`): no escape shows. After a break outside a
    /// span it is text after the break, as before.
    func testALazyUnderlineAfterACodeSpansLineEndIsCode() {
        check([
            ("> `a\\\n===\n> b`", ["a\\ === b"]),
            ("> `a  \n===\n> b`", ["a   === b"]),
            ("> `a\\\n--\n> b`", ["a\\ -- b"]),
            ("> `a`\\\n===\n> b", ["a\(br)=== b"]),
            ("> a  \n===\n> b", ["a\(br)=== b"]),
        ])
    }

    /// A table cell is one line: a `<br>` in a code span there is code, one
    /// outside it a break (`testATableCell`).
    func testATableCellKeepsATagInItsCodeSpan() {
        let blocks = parse("| h | i |\n|---|---|\n| `a<br>b` | c<br>d |")
        let measured = BlockHeightMeasurer.measure(blocks: blocks, theme: theme, fontScale: 1,
                                                   contentWidth: 700, math: nil)
        guard let table = measured.tables[blocks[0].id] else { return XCTFail("no table") }
        XCTAssertEqual(table.string.string, "h\ni\na<br>b\nc\(br)d\n")
    }

    /// The definitions pre-pass and the block loop read the same lines: a
    /// definition-shaped line after a line end inside a code span is the
    /// paragraph's text in both (`[y]` stays unresolved), and both nestings
    /// own every line alike.
    func testBothPassesAgree() {
        for markdown in ["a `x\\\n[y]: /u` b\n\n[y]", "- a `x\\\n  [y]: /u` b\n\n[y]", "> a `x\\\n> [y]: /u` b\n\n[y]",
                         "> a `x\\\n===\n> [y]: /u` b\n\n[y]", "a `x\\\n<br>\n[y]: /u` b\n\n[y]"] {
            let shown = texts(markdown)
            XCTAssertEqual(shown.last, "[y]", markdown.debugDescription)
            let text = markdown.contains("===") ? "x\\ === [y]: /u b" : markdown.contains("<br>") ? "x\\ <br> [y]: /u b"
                : "x\\ [y]: /u b"
            XCTAssertTrue(shown.first?.contains(text) == true, "\(markdown.debugDescription): \(shown)")
            let trace = MarkdownBlockParser.tracingNesting { _ = parse(markdown) }
            XCTAssertEqual(trace.loop.count, trace.prePass.count, markdown.debugDescription)
            XCTAssertNil(trace.loop.keys.sorted().first { line in
                trace.prePass[line].map { $0 != trace.loop[line] } ?? true
            }, markdown.debugDescription)
        }
    }

    /// The parser cuts a long paragraph into rows only at the breaks it
    /// draws: a line end inside a span is no cut, so no row ends inside a
    /// span and every drawn line is one span and its break.
    func testRowsAreCutOnlyAtDrawnBreaks() {
        let count = MarkdownBlockParser.textChunkLineLimit * 2 + 7
        let lines = (0..<count).flatMap { ["`x\($0)\\", "y`\\"] } + ["end"]
        let blocks = parse(lines.joined(separator: "\n"))
        XCTAssertGreaterThan(blocks.count, 2, "cut into rows")
        let drawn = blocks.flatMap { block -> [String] in
            guard case .text(let text) = block.content else { return [] }
            return String(text.characters).components(separatedBy: CharacterSet(charactersIn: "\n\u{2028}"))
                .filter { !$0.isEmpty }
        }
        XCTAssertEqual(drawn, (0..<count).map { "x\($0)\\ y" } + ["end"])
    }

    /// Linear: the join reads a paragraph's code spans once, however many
    /// line ends one span holds or however many spans the paragraph has;
    /// CPU cost at n and 8n (`CostScaling`: linear ~8x, quadratic ~64x),
    /// never the clock.
    func testTheJoinReadsCodeSpansOnce() {
        let oneSpan = CostScaling.compare(small: 2_000, limit: 24) { count in
            let lines = ["`a\\"] + Array(repeating: "b  ", count: count) + ["c`"]
            return { _ = MarkdownRenderer.joinSoftBreaks(lines, definitions: .none) }
        }
        XCTAssertLessThan(oneSpan.ratio, 24, "one span: \(oneSpan)")
        let manySpans = CostScaling.compare(small: 1_000, limit: 24) { count in
            let lines = (0..<count).flatMap { _ in ["`a\\", "b`  "] } + ["c"]
            return { _ = MarkdownRenderer.joinSoftBreaks(lines, definitions: .none) }
        }
        XCTAssertLessThan(manySpans.ratio, 24, "many spans: \(manySpans)")
        let parser = MarkdownBlockParser(theme: theme)
        let parsed = CostScaling.compare(small: 200, limit: 24) { count in
            let markdown = (0..<count).map { _ in "`a\\\n<br>\nb` c\\\nd" }.joined(separator: "\n")
            return { _ = parser.parse(markdown) }
        }
        XCTAssertLessThan(parsed.ratio, 24, "parse: \(parsed)")
        // With the definitions read (1.17 round 2): every line a bare URL,
        // a full reference and a note holding a backtick, and a hard break.
        let definitions = InlineDrawnWalk.Definitions(references: ["a`b": "/u"], footnotes: ["a`b"])
        let units = CostScaling.compare(small: 1_000, limit: 24) { count in
            let lines = (0..<count).map { _ in "http://a.com/`b [t][a`b] x[^a`b] y\\" } + ["z `c`"]
            return { _ = MarkdownRenderer.joinSoftBreaks(lines, definitions: definitions) }
        }
        XCTAssertLessThan(units.ratio, 24, "units: \(units)")
        let parsedUnits = CostScaling.compare(small: 200, limit: 24) { count in
            let markdown = (0..<count).map { _ in "http://a.com/`b [t][a`b] x[^a`b] y\\" }.joined(separator: "\n")
                + "\nz `c`\n\n[a`b]: /u\n[^a`b]: n"
            return { _ = parser.parse(markdown) }
        }
        XCTAssertLessThan(parsedUnits.ratio, 24, "parse with units: \(parsedUnits)")
    }

    // MARK: - What the renderer reads as one unit (1.17 round 2, rev-c1)

    /// The join pairs backticks as the renderer drawing the text does: a
    /// backtick inside a bare URL, a defined full reference's label or a
    /// cited note's label is that unit's, so it opens no span with a later
    /// backtick and a hard break between them stays one (the first round
    /// paired them across the break and drew its `\` or spaces). Undefined,
    /// the label is text and its backtick opens the span, as the renderer
    /// draws it.
    func testABacktickInsideALinkOrANoteOpensNoSpan() {
        check([
            ("http://a.com/`b x\\\ny `c`", ["http://a.com/`b x\(br)y c"]),
            ("www.a.com/`b x\\\ny `c`", ["www.a.com/`b x\(br)y c"]),
            ("https://a.com/x`b x  \ny `c`", ["https://a.com/x`b x\(br)y c"]),
            ("[t][a`b] x\\\ny `c`\n\n[a`b]: /u", ["t x\(br)y c"]),
            ("[t][a`b] x  \ny `c`\n\n[a`b]: /u", ["t x\(br)y c"]),
            ("> [t][a`b] x\\\n> y `c`\n\n[a`b]: /u", ["t x\(br)y c"]),
            ("> http://a.com/`b x\\\n> y `c`", ["http://a.com/`b x\(br)y c"]),
            ("- [t][a`b] x\\\n  y `c`\n\n[a`b]: /u", ["• t x\(br)y c"]),
            ("> [!NOTE]\n> www.a.com/`b x\\\n> y `c`", ["www.a.com/`b x\(br)y c"]),
            // Undefined: `[a` is text, its backtick opens the span.
            ("[t][a`b] x\\\ny `c`", ["[t][ab] x\\ y c`"]),
        ])
        let note = texts("x[^a`b] y\\\nz `c`\n\n[^a`b]: note")
        XCTAssertEqual(note.first, "x¹ y\(br)z c", note.description)
        let quoted = texts("> x[^a`b] y\\\n> z `c`\n\n[^a`b]: note")
        XCTAssertEqual(quoted.first, "x¹ y\(br)z c", quoted.description)
        XCTAssertTrue(texts("Term\n: [t][a`b] x\\\n  y `c`\n\n[a`b]: /u").first?.contains("t x\(br)y c") == true,
                      texts("Term\n: [t][a`b] x\\\n  y `c`\n\n[a`b]: /u").description)
        XCTAssertTrue(texts("x[^1]\n\n[^1]: http://a.com/`b x\\\n    y `c`").last?.contains("x\(br)y c") == true,
                      texts("x[^1]\n\n[^1]: http://a.com/`b x\\\n    y `c`").description)
    }

    /// The footnotes are numbered past the same units (`FootnoteNumbering`
    /// reads with the document's definitions and bare URLs): a reference
    /// after a backtick inside a full reference's label or a bare URL is a
    /// reference — drawn as its number, and the note is listed (until 1.17
    /// round 2 a literal `[^1]` and no list).
    func testANoteAfterABacktickInsideALinkIsCited() {
        for (markdown, shown) in [("[t][a`b] x[^1] `c\n\n[a`b]: /u\n[^1]: n", "t x¹ `c"),
                                  ("http://a.com/`b x[^1] `c\n\n[^1]: n", "http://a.com/`b x¹ `c")] {
            let blocks = parse(markdown)
            XCTAssertEqual(texts(markdown).first, shown, markdown.debugDescription)
            XCTAssertEqual(blocks.last?.isFootnoteList, true, markdown.debugDescription)
        }
    }

    /// A link formed inside a link's text turns the outer bracket off in the
    /// walk as in the renderer, also after a `!` (`\![x](u)` is no picture):
    /// a defined label or a destination holding a backtick after it is text,
    /// its backtick opens the span, and the line end inside the span keeps
    /// its `\` or spaces (CommonMark). Until 1.17 round 3 the walk kept the
    /// outer bracket and read `[a`b]` or `(v`w)` as its tail: the break and
    /// its characters went, and a reference inside the span was listed.
    func testABracketAfterABangOpensAsALink() {
        check([
            ("[t \\![x](u)][a`b] x\\\ny `c`\n\n[a`b]: /u", ["[t !x][ab] x\\ y c`"]),
            ("[t \\![x](u)][a`b] x  \ny `c`\n\n[a`b]: /u", ["[t !x][ab] x   y c`"]),
            ("[t \\![x](u)](v`w) x\\\ny `c`", ["[t !x](vw) x\\ y c`"]),
        ])
        let note = "[t \\![x](u)][a`b] x[^1] `c\n\n[a`b]: /u\n[^1]: n"
        XCTAssertEqual(texts(note), ["[t !x][ab] x[^1] c"], note.debugDescription)
        XCTAssertFalse(parse(note).contains(where: \.isFootnoteList), "a reference inside code cites nothing")
    }

    /// A quote's body is read with the parser's definitions and notes,
    /// built once per parse (`ReferenceLinks.inlined(walkDefinitions:)`),
    /// never per quote: n cited notes and 4n quotes holding a link build the
    /// same few walk definitions at n = 50 and 200
    /// (`InlineDrawnWalk.Definitions.builtForTesting`; until 1.17 round 3
    /// each quote built a set of every note: notes x quotes). A work
    /// counter, not the clock (constraint 28): the CPU ratio this pin used
    /// had too little room under its limit on a loaded machine.
    func testAQuoteReadsTheNotesOnce() {
        #if DEBUG
        let saved = InlineDrawnWalk.Definitions.builtForTesting
        defer { InlineDrawnWalk.Definitions.builtForTesting = saved }
        let parser = MarkdownBlockParser(theme: theme)
        let built = [50, 200].map { count -> Int in
            let notes = (0..<count).map { "[^f\($0)]" }.joined()
                + "\n\n" + (0..<count).map { "[^f\($0)]: n\n" }.joined()
            let markdown = notes + String(repeating: "\n> see [l](u) here\n", count: 4 * count)
            InlineDrawnWalk.Definitions.builtForTesting = 0
            let quotes = parser.parse(markdown).filter { block in
                if case .blockquote = block.content { return true }
                return false
            }
            let builtHere = InlineDrawnWalk.Definitions.builtForTesting
            XCTAssertEqual(quotes.count, 4 * count, "the quotes are read")
            return builtHere
        }
        XCTAssertLessThanOrEqual(built.max() ?? .max, 4, "walk definitions per parse at n = 50, 200: \(built)")
        #endif
    }

    /// Each heading's drawn title (`renderHeading`, as every view draws it).
    private func titles(_ markdown: String) -> [String] {
        parse(markdown).compactMap { block -> String? in
            guard case .heading(let level, let title, _) = block.content else { return nil }
            return String(renderer.renderHeading(title, level: level, row: block.itemHeading).characters)
        }
    }

    /// A Setext heading's line end inside a code span is the code's, as a
    /// paragraph's (CommonMark: `` `a\⏎b`⏎=== `` is `<h1><code>a\ b</code>`):
    /// the backslash, the trailing spaces and a `<br>` line stay code, in a
    /// paragraph, a quote, an item and an alert. Until 1.17 round 2 the
    /// title dropped each line's backslash and folded the `<br>` line ("a
    /// b").
    func testASetextTitlesLineEndInsideACodeSpanIsTheCodes() {
        XCTAssertEqual(titles("`a\\\nb`\n==="), ["a\\ b"])
        XCTAssertEqual(titles("`a  \nb`\n==="), ["a   b"])
        XCTAssertEqual(titles("`a\n<br>\nb`\n==="), ["a <br> b"])
        XCTAssertEqual(titles("x\n`a\\\nb`\n---"), ["x a\\ b"])
        // Outside a span the break's backslash is still no text.
        XCTAssertEqual(titles("`a`\\\nb\n==="), ["a b"])
        XCTAssertEqual(texts("> `a\\\n> b`\n> ==="), ["a\\ b"])
        XCTAssertEqual(texts("> `a  \n> b`\n> ==="), ["a   b"])
        XCTAssertEqual(texts("> [!NOTE]\n> `a\\\n> b`\n> ==="), ["a\\ b"])
        let item = titles("- `a\\\n  b`\n  ===")
        XCTAssertTrue(item.first?.hasSuffix("a\\ b") == true, item.description)
        let itemBreak = titles("- `a\n  <br>\n  b`\n  ===")
        XCTAssertTrue(itemBreak.first?.hasSuffix("a <br> b") == true, itemBreak.description)
    }

    /// TRAILING white space at a line end inside a span is the code's
    /// (CommonMark 6.1: the line end becomes one space, nothing else is
    /// removed): one space or a tab is kept, after a soft line end too, on
    /// a `<br>` line and on a lazy underline line. The LEADING white space
    /// of the next line is the paragraph's indentation, stripped before
    /// inline reading (the reference parsers and GitHub; the lead's
    /// decision, 2026-12-05) — these four stay as they were.
    func testTrailingWhiteSpaceInsideACodeSpanIsKeptLeadingIsNot() {
        check([
            ("`a \nb`", ["a  b"]),
            ("`a\t\nb`", ["a\t b"]),
            ("> `a \n> b`", ["a  b"]),
            ("- `a\t\n  b`", ["• a\t b"]),
            ("`a\n<br> \nb`", ["a <br>  b"]),
            ("> `a\\\n=== \n> b`", ["a\\ ===  b"]),
            // Outside a span trailing white space is still dropped.
            ("`a` \nb", ["a b"]),
            // Controls: the next line's leading white space goes.
            ("`a\n   b`", ["a b"]),
            ("`a\\\n     b`", ["a\\ b"]),
            ("- `a\n     b`", ["• a b"]),
            ("> `a\n>    b`", ["a b"]),
        ])
    }
}
