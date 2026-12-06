import XCTest
import AppKit
import PDFKit

/// Headings inside list items and ATX headings written one to three columns
/// in (1.17, T5b). Until 1.17 an ATX heading was read only at the margin:
/// `  ## h` at the top level and `- a⏎⏎  ## h` inside an item were drawn as
/// the literal text "## h". CommonMark (and GitHub) read an ATX heading up
/// to three columns past the content column of the item that owns the line
/// — ONE reader, `MarkdownBlockParser.atxHeading`, for the block loop, the
/// definitions pre-pass, the list nesting and every "does a block start
/// here" question. A heading an item owns is drawn at the item's text
/// (`listIndent`), is listed in Contents with GitHub's id, and opens and ends
/// no section (`MarkdownBlock.sectionLevel`). Expected structures from
/// `gh api markdown -f mode=gfm` (2026-11-27), quoted at each test.
final class HeadingsInItemsTests: XCTestCase {

    private let theme = MarkdownTheme.cached(for: .light)

    private func parse(_ markdown: String) -> [MarkdownBlock] {
        MarkdownBlockParser(theme: theme).parse(markdown)
    }

    private struct Heading: Equatable {
        let level: Int
        let title: String
        let owned: Bool
    }

    private func headings(_ markdown: String) -> [Heading] {
        parse(markdown).compactMap { block in
            guard case .heading(let level, let title, _) = block.content else { return nil }
            return Heading(level: level, title: title, owned: block.listIndent > 0)
        }
    }

    /// Every block's text as the measurer hands it to the view, one entry
    /// per block (a heading's title; nil for a block without text).
    private func shown(_ blocks: [MarkdownBlock]) -> [String?] {
        let measured = BlockHeightMeasurer.measure(blocks: blocks, theme: theme, fontScale: 1, contentWidth: 700,
                                                   math: nil)
        return blocks.map { block in
            if case .heading(_, let title, _) = block.content { return "# " + title }
            return measured.converted[block.id]?.string
        }
    }

    /// The head indent of the first line of block `index` (an item line's:
    /// where its text starts).
    private func textIndent(_ blocks: [MarkdownBlock], _ index: Int) throws -> CGFloat {
        let measured = BlockHeightMeasurer.measure(blocks: blocks, theme: theme, fontScale: 1, contentWidth: 700,
                                                   math: nil)
        let string = try XCTUnwrap(measured.converted[blocks[index].id])
        let style = try XCTUnwrap(string.attribute(.paragraphStyle, at: 0, effectiveRange: nil) as? NSParagraphStyle)
        return style.headIndent
    }

    // MARK: - At the top level (O8)

    /// `<h2>top two</h2>`, `<h1>top three</h1>`, `<h2>h</h2>` (closing
    /// hashes dropped): one to three columns in, an ATX line is a heading.
    /// Four columns: after a blank line code (D44), after text more of that
    /// text (`<p>para<br>## h</p>`).
    func testAnATXHeadingMayStandUpToThreeColumnsIn() {
        XCTAssertEqual(headings(" # one"), [Heading(level: 1, title: "one", owned: false)])
        XCTAssertEqual(headings("  ## top two"), [Heading(level: 2, title: "top two", owned: false)])
        XCTAssertEqual(headings("   # top three"), [Heading(level: 1, title: "top three", owned: false)])
        XCTAssertEqual(headings("   ## h ##"), [Heading(level: 2, title: "h", owned: false)])
        XCTAssertEqual(headings("para\n\n  ### three"), [Heading(level: 3, title: "three", owned: false)])
        // It interrupts a paragraph: <p>para</p><h2>h</h2>
        XCTAssertEqual(headings("para\n  ## h"), [Heading(level: 2, title: "h", owned: false)])
        XCTAssertEqual(headings("    ## code"), [])
        XCTAssertEqual(headings("para\n    ## h"), [])
        XCTAssertEqual(shown(parse("para\n    ## h")), ["para ## h"])
        // A lazy line of a quote it is not: <blockquote><p>a</p></blockquote><h2>h</h2>
        XCTAssertEqual(headings("> a\n  ## h"), [Heading(level: 2, title: "h", owned: false)])
    }

    // MARK: - Inside an item

    /// `<ul><li><p>a</p><h2>h</h2><p>text</p></li></ul>`: at the item's
    /// content column (and up to three past it) the heading is the item's,
    /// drawn at its text; what follows it at that column is the item's too.
    func testAnATXHeadingInAnItemIsTheItems() throws {
        let blocks = parse("- a\n\n  ## h\n\n  text")
        XCTAssertEqual(shown(blocks), ["• a", "# h", "    text"])
        XCTAssertEqual(blocks[1].listIndent, try textIndent(blocks, 0), accuracy: 0.01)
        // <ul><li><p>a</p><h2>h</h2></li></ul>, three past the content
        XCTAssertEqual(headings("- a\n\n     ## h"), [Heading(level: 2, title: "h", owned: true)])
        // <ul><li><p>a</p><pre><code>## h</code></pre></li></ul>: four past it
        XCTAssertEqual(headings("- a\n\n      ## h"), [])
        // <ol start="10"><li><p>a</p><h2>h</h2></li></ol>: 10.'s text is four in
        XCTAssertEqual(headings("10. a\n\n    ## h"), [Heading(level: 2, title: "h", owned: true)])
        // Short of the item's text it is no item's: <ul><li>a</li></ul><h1>h</h1>
        XCTAssertEqual(headings("- a\n # h"), [Heading(level: 1, title: "h", owned: false)])
    }

    /// `<ul><li>a\n## b\n[x]: https://e.com</li></ul><p>see [x]</p>`: four
    /// columns past the item's text (under its paragraph) `##` is the
    /// paragraph's text — as a rule's or a fence's shape there is (release's
    /// rule-lines, `isThematicBreak(_:containerColumn:)`,
    /// `fenceOpening(_:containerColumn:)`) — in both passes: no heading, and
    /// the definition after it is text too, `[x]` unresolved. Three past it
    /// is the item's heading, and the definition after it is taken.
    func testAHashLineFourColumnsPastTheItemsTextIsItsText() throws {
        let four = parse("- a\n      ## b\n  [x]: https://e.com\n\nsee [x]")
        XCTAssertEqual(headings("- a\n      ## b\n  [x]: https://e.com\n\nsee [x]"), [])
        let texts = shown(four).compactMap { $0 }
        XCTAssertTrue(texts.first?.contains("## b") == true && texts.first?.contains("[x]: https://e.com") == true,
                      "\(texts)")
        XCTAssertEqual(texts.last, "see [x]")
        let three = parse("- a\n     ## b\n  [x]: https://e.com\n\nsee [x]")
        XCTAssertEqual(headings("- a\n     ## b\n  [x]: https://e.com\n\nsee [x]"),
                       [Heading(level: 2, title: "b", owned: true)])
        XCTAssertEqual(try converted(three, three.count - 1).string, "see x")
        // The same rule for a rule's and a fence's shape four past.
        XCTAssertEqual(code(parse("- a\n      ```\n  x")), [])
        XCTAssertFalse(shown(parse("- a\n      ***")).contains { $0?.contains("──") == true })
    }

    /// `<ul><li>a<h2>h</h2></li></ul>`: a heading interrupts the item's
    /// paragraph (it was joined into the item line: "• a ## h").
    func testAHeadingInterruptsTheItemsParagraph() throws {
        let blocks = parse("- a\n  ## h")
        XCTAssertEqual(shown(blocks), ["• a", "# h"])
        XCTAssertGreaterThan(try XCTUnwrap(blocks.dropFirst().first).listIndent, 0)
    }

    /// `<ol><li><p>a</p><h3>h</h3></li><li><p>b</p></li></ol>`: the
    /// numbered list goes on past a heading its item owns.
    func testANumberedListCountsOnPastAnOwnedHeading() {
        let blocks = parse("1. a\n\n   ### h\n1. b")
        XCTAssertEqual(shown(blocks).last, "2. b")
        XCTAssertEqual(headings("1. a\n\n   ### h\n1. b"), [Heading(level: 3, title: "h", owned: true)])
    }

    /// `<ul><li>a<h2>h</h2>see <a href="https://e.com">x</a></li></ul>`:
    /// after the heading a definition may start — the definitions pre-pass
    /// reads the heading as the block loop does, so the definition is taken
    /// out and its link works.
    func testADefinitionAfterAnOwnedHeadingIsTakenOut() throws {
        // Under `10.` the heading is four columns in: only the item's
        // content column makes it one, in the pre-pass as in the block loop.
        for markdown in ["- a\n  ## h\n  [x]: https://e.com\n\n  see [x]",
                         "10. a\n    ## h\n    [x]: https://e.com\n\n    see [x]"] {
            let blocks = parse(markdown)
            let texts = shown(blocks).compactMap { $0 }
            XCTAssertFalse(texts.contains { $0.contains("https://") }, "\(texts)")
            let measured = BlockHeightMeasurer.measure(blocks: blocks, theme: theme, fontScale: 1, contentWidth: 700,
                                                       math: nil)
            let see = try XCTUnwrap(blocks.compactMap { measured.converted[$0.id] }
                                        .first { $0.string.contains("see x") }, markdown.debugDescription)
            let x = (see.string as NSString).range(of: "see x").location + 4
            XCTAssertNotNil(see.attribute(.link, at: x, effectiveRange: nil), markdown.debugDescription)
        }
    }

    /// `<ul><li><p>a</p><h2>Title</h2></li><li><p>b</p></li></ul>`: a
    /// Setext heading of an item's later paragraph is the item's, at its
    /// text (it was drawn at the margin, and the list it ended went on as a
    /// new one), and a numbered list counts on past it
    /// (`<ol><li><p>a</p><h1>T</h1></li><li><p>b</p></li></ol>`).
    func testASetextHeadingInAnItemIsTheItems() throws {
        let blocks = parse("- a\n\n  Title\n  -----\n\n- b")
        XCTAssertEqual(shown(blocks), ["• a", "# Title", "• b"])
        XCTAssertEqual(blocks[1].listIndent, try textIndent(blocks, 0), accuracy: 0.01)
        XCTAssertEqual(headings("- a\n\n  Title\n  ====="), [Heading(level: 1, title: "Title", owned: true)])
        XCTAssertEqual(shown(parse("1. a\n\n   T\n   ===\n1. b")).last, "2. b")
    }

    /// `<ol start="10"><li><p>a</p><h2>h</h2><pre><code>[x]: https://e.com</code></pre><p>see [x]</p></li></ol>`:
    /// after the heading no paragraph is open, so a line four columns past
    /// the item's text is code — for the definitions pre-pass's nesting too,
    /// which then leaves the definition in the code.
    func testCodeAfterAnOwnedHeadingKeepsItsDefinition() {
        let blocks = parse("10. a\n    ## h\n        [x]: https://e.com\n\n    see [x]")
        let code = blocks.compactMap { block -> String? in
            if case .codeBlock(let code, _) = block.content { return code }
            return nil
        }
        XCTAssertEqual(code, ["[x]: https://e.com"])
        XCTAssertTrue(shown(blocks).contains { $0?.contains("see [x]") == true }, "\(shown(blocks))")
    }

    // MARK: - An item whose first content is a heading (O10)

    /// The string the measurer hands block `index`'s view.
    private func converted(_ blocks: [MarkdownBlock], _ index: Int) throws -> NSAttributedString {
        let measured = BlockHeightMeasurer.measure(blocks: blocks, theme: theme, fontScale: 1, contentWidth: 700,
                                                   math: nil)
        return try XCTUnwrap(measured.converted[blocks[index].id])
    }

    private func font(_ string: NSAttributedString, at needle: String) throws -> NSFont {
        let location = (string.string as NSString).range(of: needle).location
        XCTAssertNotEqual(location, NSNotFound, "\(needle) in \(string.string)")
        return try XCTUnwrap(string.attribute(.font, at: max(0, location), effectiveRange: nil) as? NSFont)
    }

    /// `<ol><li><h1>Title</h1></li><li>next</li></ol>`, `<ul><li>a</li><li><h2>h</h2></li><li>c</li></ul>`:
    /// the item's row is a heading — its marker where the item's marker
    /// stands, in the heading's size and weight, then the title — and the
    /// item is counted in its list. The heading is listed in Contents (its
    /// title only), opens no section, and is no paragraph: nothing goes on
    /// from it lazily.
    func testAnItemWhoseFirstContentIsAHeadingIsAHeadingRow() throws {
        let blocks = parse("1. # Title\n2. next")
        guard case .heading(1, "Title", 0) = blocks[0].content else {
            return XCTFail("\(blocks.map(\.content))")
        }
        let row = try converted(blocks, 0)
        XCTAssertEqual(row.string, "1. Title")
        let size = renderer.headerFontSize(level: 1)
        XCTAssertEqual(try font(row, at: "1").pointSize, size)
        XCTAssertEqual(try font(row, at: "Title").pointSize, size)
        XCTAssertTrue(try font(row, at: "1").fontDescriptor.symbolicTraits.contains(.bold))
        XCTAssertEqual(try converted(blocks, 1).string, "2. next")
        XCTAssertNil(blocks[0].sectionLevel)
        XCTAssertEqual(ToCEntry.entries(of: blocks).map(\.title), ["Title"])

        let bullets = parse("- a\n- ## h\n- c")
        XCTAssertEqual(try bullets.indices.map { try converted(bullets, $0).string }, ["• a", "• h", "• c"])
        // `1)` is drawn `1.` as every ordered marker; nested markers on the line too.
        XCTAssertEqual(try converted(parse("1) # x"), 0).string, "1. x")
        XCTAssertEqual(try converted(parse("- - ## h"), 0).string, "• • h")
        // <ul><li><h2>h</h2></li></ul> three spaces after the marker; five: code (here: the item's text)
        XCTAssertEqual(headings("-   ## h").map(\.title), ["h"])
        XCTAssertEqual(headings("-     ## h"), [])
        // A task's text and `#h` (no space) are no headings, as on GitHub.
        XCTAssertEqual(headings("- [ ] ## task"), [])
        XCTAssertEqual(headings("- #h"), [])
    }

    private var renderer: MarkdownRenderer { MarkdownRenderer(theme: theme) }

    /// The marker stays where the item's marker stands; the title follows
    /// the heading-sized marker and its space, never left of the other
    /// items' text.
    func testTheHeadingRowsMarkerStandsAtTheItemsMarker() throws {
        let blocks = parse("- a\n- ### h\n- c")
        let plain = try converted(blocks, 0)
        let row = try converted(blocks, 1)
        let plainStyle = try XCTUnwrap(plain.attribute(.paragraphStyle, at: 0, effectiveRange: nil) as? NSParagraphStyle)
        let rowStyle = try XCTUnwrap(row.attribute(.paragraphStyle, at: 0, effectiveRange: nil) as? NSParagraphStyle)
        XCTAssertEqual(rowStyle.firstLineHeadIndent, plainStyle.firstLineHeadIndent, accuracy: 0.01)
        XCTAssertGreaterThanOrEqual(rowStyle.headIndent, plainStyle.headIndent - 0.01)
        // The title right after the heading-sized marker and its space (the
        // bundled faces' bold marker is never narrower than the list's hang).
        let numbered = parse("1. # Title\n2. next")
        let first = try converted(numbered, 0)
        let firstStyle = try XCTUnwrap(first.attribute(.paragraphStyle, at: 0, effectiveRange: nil) as? NSParagraphStyle)
        let marker = ("1. " as NSString).size(withAttributes: [.font: renderer.headerAppKitFont(level: 1)]).width
        XCTAssertEqual(firstStyle.headIndent, firstStyle.firstLineHeadIndent + marker, accuracy: 0.01)
    }

    /// `<ul><li><h1>h</h1>text</li></ul>` and `<ul><li><h1>h</h1></li></ul><p>text</p>`:
    /// under a heading row the item goes on only at its text; a line at the
    /// margin is no lazy line of it.
    func testNoLazyLineGoesOnFromAHeadingRow() throws {
        let inside = parse("- # h\n  text")
        XCTAssertEqual(inside.count, 2)
        XCTAssertEqual(try converted(inside, 1).string, "    text")
        let outside = parse("- # h\ntext")
        XCTAssertEqual(try converted(outside, 1).string, "text")
        XCTAssertNil(try converted(outside, 1).attribute(.paragraphStyle, at: 0, effectiveRange: nil))
    }

    /// `<ol><li><h2>a</h2></li><li>b</li></ol>`, `<ul><li><h2>a</h2></li></ul>`,
    /// `<ol><li><h1>a<br>b</h1></li></ol>`: a Setext underline at the
    /// item's text under its FIRST paragraph makes that paragraph the
    /// item's heading row; at the margin it is a rule after the list
    /// (`<ul><li>a</li></ul><hr>`).
    func testASetextUnderlineUnderAnItemsFirstParagraphMakesAHeadingRow() throws {
        let rule = parse("1. a\n   ---\n2. b")
        XCTAssertEqual(headings("1. a\n   ---\n2. b").map(\.level), [2])
        XCTAssertEqual(try converted(rule, 0).string, "1. a")
        XCTAssertEqual(try converted(rule, 1).string, "2. b")
        XCTAssertEqual(headings("1. a\n   ===\n2. b").map(\.level), [1])
        for dashes in ["-", "--", "---"] {
            XCTAssertEqual(headings("- a\n  \(dashes)").map(\.title), ["a"], dashes)
        }
        let twoLines = parse("1. a\n   b\n   ===")
        XCTAssertEqual(headings("1. a\n   b\n   ===").map(\.level), [1])
        XCTAssertTrue(try converted(twoLines, 0).string.hasPrefix("1. a"))
        XCTAssertEqual(headings("- a\n---"), [])
    }

    /// rev-t5a 1: an underline makes a heading row only of an item's
    /// PARAGRAPH text — never of an item line whose text is a block, as the
    /// top level reads such a line in its own branch before an underline is
    /// asked. `<ul><li><hr>b</li></ul>` (a comment, then a rule, then `b`),
    /// `<ul><li><blockquote><p>q ===</p></blockquote></li></ul>` (the
    /// underline is the quote's lazy text); a line of pictures only is the
    /// picture, as `![a](x.png)⏎===` at the top level. Drawn as 1.16 drew
    /// them, never a heading nor a Contents entry.
    func testAnUnderlineUnderAnItemsBlockMakesNoHeadingRow() throws {
        for markdown in ["- <!-- note -->\n  ---\n  b", "- > q\n  ===", "- ![a](x.png)\n  ===",
                         "1. <!-- c -->\n   ===\n2. next"] {
            let blocks = parse(markdown)
            XCTAssertEqual(headings(markdown), [], markdown)
            XCTAssertEqual(ToCEntry.entries(of: blocks).count, 0, markdown)
        }
        let comment = parse("- <!-- note -->\n  ---\n  b")
        XCTAssertEqual(shown(comment).compactMap { $0 }.last, "    b")
        XCTAssertTrue(shown(comment).contains { $0?.contains("──") == true }, "\(shown(comment))")
        XCTAssertEqual(shown(parse("- > q\n  ===")), ["• > q ==="])
        // The definitions pre-pass agrees: under the quote's text the
        // underline is text, so a definition after it is text too (GitHub:
        // `<p>q<br>===<br>[x]: https://e.com</p>`), and `[x]` stays unresolved.
        let quoted = parse("- > q\n  ===\n  [x]: https://e.com\n\n  see [x]")
        XCTAssertEqual(shown(quoted).last, "    see [x]")
        // Indented code after the marker (five columns or more) is no
        // paragraph either: `<ol><li><pre><code>code</code></pre><hr></li></ol>`
        // (markdown-it-py; rev-p4: a heading row "code"). Its text as 1.16
        // drew it, then the item's rule.
        for markdown in ["1.     code\n   ---", "-     code\n  ===", "1.     code\n   ---\n   b"] {
            XCTAssertEqual(headings(markdown), [], markdown)
            XCTAssertEqual(ToCEntry.entries(of: parse(markdown)).count, 0, markdown)
        }
        XCTAssertEqual(shown(parse("1.     code\n   ---")), ["1.     code", "    " + String(repeating: "─", count: 32)])
    }

    /// rev-t5a 1, its last part: an item line whose text is a DEFINITION —
    /// a link's (`- [r]: https://e.com`) or a footnote's (`- [^1]: n`) — is
    /// no paragraph either, so an underline under it makes no heading row.
    /// The item holds the definition and then the underline as text, and a
    /// definition right after that is the underline's lazy text
    /// (markdown-it-py `<ul><li>=== [s]: https://e.com</li></ul>`, GitHub).
    /// Since rev-p5 a LINK's definition on the marker line is defined in
    /// both passes and not drawn (`markerLinkDefinition`): `[x][r]` is a
    /// link, `[y][s]` stays unresolved. A footnote's is the item's text, as
    /// in 1.16: drawn, nothing defined.
    func testAnUnderlineUnderAnItemsDefinitionLineMakesNoHeadingRow() throws {
        for (markdown, drawnItem, last) in [
            ("- [r]: https://e.com\n  ===\n  [s]: https://e.com\n\n[x][r] [y][s]",
             "• === [s]: https://e.com", "x [y][s]"),
            ("- [^1]: n\n  ===\n  [s]: https://e.com\n\n[x][r] [y][s] z[^1]",
             "• [^1]: n === [s]: https://e.com", "[x][r] [y][s] z[^1]"),
            ("1. [r]: https://e.com\n   --\n   [s]: https://e.com\n\n[x][r] [y][s]",
             "1. -- [s]: https://e.com", "x [y][s]"),
        ] {
            let blocks = parse(markdown)
            XCTAssertEqual(headings(markdown), [], markdown)
            let texts = shown(blocks).compactMap { $0 }
            XCTAssertEqual(texts.first, drawnItem, markdown)
            XCTAssertEqual(texts.last, last, markdown)
            XCTAssertFalse(blocks.contains(where: \.isFootnoteList), markdown)
        }
    }

    /// rev-p5 5: a TASK item whose text is underlined (`- [ ] x⏎  ===`,
    /// `- [x] done⏎  ---`) is a heading row that draws its box, then the
    /// title — the text after the box: "☐ x". Until rev-p5 the row drew
    /// "☐ [ ] x", and Contents, the anchor and the PDF outline read
    /// "[ ] x" (GitHub: `<h1>[ ] x</h1>` with no box; the lead's call: the
    /// box stays). The heading's source line is the item line, so the
    /// section around it copies the source as it is. The ATX form
    /// (`- [ ] # x`) is the task's text, as on GitHub.
    func testATaskItemsHeadingRowDrawsItsBoxThenTheTitle() throws {
        // A box takes no title (rev-p6): `- [ ] ⏎  ===` is the h1 "[ ]" under
        // a bullet, as `- [ ]⏎  ===` (markdown-it-py `<li><h1>[ ]</h1></li>`),
        // never a box over an empty title (Contents, anchor and outline "").
        for (markdown, level, drawn, title) in [("- [ ] x\n  ===", 1, "☐ x", "x"),
                                                ("- [x] done\n  ---", 2, "☑ done", "done"),
                                                ("- [ ] a\n  b\n  ===", 1, "☐ a b", "a b"),
                                                ("- [ ] \n  b\n  ===", 1, "☐ b", "b"),
                                                ("- [ ] \n  ===", 1, "• [ ]", "[ ]"),
                                                ("- [x]\t\n  ---", 2, "• [x]", "[x]"),
                                                ("1. [ ] \n   ===", 1, "1. [ ]", "[ ]"),
                                                ("- [ ]\n  ===", 1, "• [ ]", "[ ]")] {
            let blocks = parse(markdown)
            XCTAssertEqual(blocks.count, 1, markdown)
            guard case .heading(level, _, 0) = blocks[0].content else {
                XCTFail("\(markdown): \(blocks.map(\.content))")
                continue
            }
            XCTAssertEqual(try converted(blocks, 0).string, drawn, markdown)
            XCTAssertEqual(ToCEntry.entries(of: blocks).map(\.title), [title], markdown)
            XCTAssertEqual(PDFOutlinePlan.headings(of: blocks, renderer: renderer).map(\.title), [title], markdown)
        }
        for (markdown, anchor) in [("- [ ] x\n  ===", "x"), ("- [x] done\n  ---", "done")] {
            let blocks = parse(markdown)
            XCTAssertEqual(HeadingAnchors.ids(for: HeadingAnchors.headings(of: blocks, renderer: renderer).map(\.text)),
                           [anchor], markdown)
            let id = try XCTUnwrap(blocks.first?.id)
            XCTAssertEqual(HeadingAnchors.headingId(forFragment: anchor,
                                                    in: HeadingAnchors.headings(of: blocks, renderer: renderer)), id)
        }
        XCTAssertEqual(HeadingAnchors.headings(of: parse("- [ ] \n  ==="), renderer: renderer).map(\.text), ["[ ]"])
        let document = "# Top\n\n- [ ] x\n  ===\n\nafter"
        let blocks = parse(document)
        let entries = ToCEntry.entries(of: blocks)
        XCTAssertEqual(entries.map(\.title), ["Top", "x"])
        XCTAssertEqual(entries.map(\.sourceLine), [0, 2])
        XCTAssertEqual(entries.map(\.opensSection), [true, false])
        XCTAssertEqual(SectionExtractor.extractSection(from: document, entry: entries[0], blocks: blocks), document)
        // The ATX form: the task's text (`<li>[ ] # x</li>`, GitHub).
        XCTAssertEqual(headings("- [ ] # x"), [])
        XCTAssertEqual(try converted(parse("- [ ] # x"), 0).string, "☐ # x")
    }

    /// The same rows in a quote (1.17 headings round 6): a quoted task item
    /// whose paragraph is underlined draws its box once, then the title,
    /// and a box with no title after it is the h1 "[ ]" under a bullet —
    /// as the page twin draws each (the control). Until then the quote's
    /// title kept the box's text: "☐ [ ] x", Contents "[ ] x".
    func testAQuotedTaskItemsHeadingRowDrawsAsThePagesTwin() throws {
        for (page, drawn, title) in [("- [ ] x\n  ===", "☐ x", "x"), ("- [x] done\n  ---", "☑ done", "done"),
                                     ("- [ ] a\n  b\n  ===", "☐ a b", "a b"), ("- [ ] \n  b\n  ===", "☐ b", "b"),
                                     ("- [ ] \n  ===", "• [ ]", "[ ]"), ("- [x]\t\n  ---", "• [x]", "[x]"),
                                     ("1. [ ] \n   ===", "1. [ ]", "[ ]"), ("- [ ]\n  ===", "• [ ]", "[ ]")] {
            XCTAssertEqual(try converted(parse(page), 0).string, drawn, page)
            let quote = "> " + page.replacingOccurrences(of: "\n", with: "\n> ")
            let blocks = parse(quote)
            guard case .blockquote(let content, _)? = blocks.first?.content else {
                XCTFail(quote.debugDescription)
                continue
            }
            XCTAssertEqual(DrawnLines.of(renderer.renderQuotedBody(content)).map(\.text), [drawn], quote.debugDescription)
            XCTAssertEqual(ToCEntry.entries(of: blocks).map(\.title), [title], quote.debugDescription)
        }
    }

    /// rev-p6 3 (the lead's decision): a task's heading row draws the
    /// task's box — tagged for the line rule (`TaskBoxAttribute`), in the
    /// checkbox colour when checked, as a task item line's (`renderItemLine`)
    /// — and a checked task's title struck through in the secondary colour,
    /// as a checked task's text. The title stays the heading's: its size and
    /// weight, its Contents entry and outline title. An open task's title is
    /// the plain heading's, attribute for attribute. Until rev-p6 the box was
    /// in the text colour, untagged, and a checked title drawn as an open
    /// one. Every view takes this one string (`renderHeading`): the measurer
    /// hands the view its conversion, which lays out with the line rule as
    /// the measurer does (measured = drawn), and print hangs the box in its
    /// marker column with the struck title beside it.
    func testATaskHeadingRowDrawsTheTasksBoxAndStrikesACheckedTitle() throws {
        for (markdown, level, title, checked) in [("- [ ] x\n  ===", 1, "x", false),
                                                  ("- [x] x\n  ===", 1, "x", true),
                                                  ("- [x] done\n  ---", 2, "done", true),
                                                  ("- [ ] open\n  ---", 2, "open", false),
                                                  ("1. a\n   - [x] done\n     ---", 2, "done", true)] {
            let (block, row) = try headingRow(markdown)
            let box = checked ? "☑" : "☐"
            let tagged = row.runs.filter { $0[TaskBoxAttribute.self] == true }
            XCTAssertEqual(tagged.map { String(row[$0.range].characters) }, [box], markdown)
            let boxColor = checked ? theme.checkboxColor : theme.textColor
            XCTAssertEqual(tagged.first?.foregroundColor, boxColor, markdown)
            XCTAssertEqual(tagged.first?[AttributeScopes.AppKitAttributes.ForegroundColorAttribute.self],
                           NSColor(boxColor), markdown)
            // The title: the plain heading's, struck in the secondary colour
            // when checked.
            let plain = renderer.renderHeading(title, level: level, row: nil)
            let range = try XCTUnwrap(row.range(of: title, options: .backwards), markdown)
            XCTAssertEqual(range.upperBound, row.endIndex, markdown)
            let shown = AttributedString(row[range])
            if checked {
                for run in shown.runs {
                    XCTAssertEqual(run.strikethroughStyle, .single, markdown)
                    XCTAssertEqual(run[AttributeScopes.AppKitAttributes.StrikethroughStyleAttribute.self], .single,
                                   markdown)
                    XCTAssertEqual(run.foregroundColor, theme.secondaryTextColor, markdown)
                    XCTAssertEqual(run[AttributeScopes.AppKitAttributes.ForegroundColorAttribute.self],
                                   NSColor(theme.secondaryTextColor), markdown)
                }
                var struck = plain
                struck.setDualStrikethrough()
                struck.setDualForeground(theme.secondaryTextColor)
                XCTAssertEqual(look(shown), look(struck), markdown)
            } else {
                XCTAssertEqual(look(shown), look(plain), markdown)
            }
            let blocks = parse(markdown)
            XCTAssertEqual(ToCEntry.entries(of: blocks).map(\.title), [title], markdown)
            XCTAssertEqual(PDFOutlinePlan.headings(of: blocks, renderer: renderer).map(\.title), [title], markdown)
            // The window: the measurer's string, tagged, laid out with the
            // line rule by the view's stacks and the measurer alike.
            let converted = try XCTUnwrap(BlockHeightMeasurer.measure(blocks: blocks, theme: theme, fontScale: 1,
                                                                      contentWidth: 700, math: nil)
                .converted[block.id], markdown)
            let at = (converted.string as NSString).range(of: box).location
            XCTAssertEqual(converted.attribute(.taskBox, at: at, effectiveRange: nil) as? Bool, true, markdown)
            XCTAssertTrue(TaskBoxLine.needsRule(converted), markdown)
            for width in [CGFloat(60), 300, 700] {
                XCTAssertEqual(try viewHeight(converted, width: width),
                               BlockHeightMeasurer.textInk(text: converted, width: width).height,
                               "\(markdown) at \(width)")
            }
            // Print: the box in the marker column, the title beside it.
            let pieces = try XCTUnwrap(PrintedText.pieces(of: row), markdown)
            guard pieces.count == 1, case .hanging(let hanging) = pieces[0] else {
                XCTFail("\(markdown): \(pieces)")
                continue
            }
            XCTAssertEqual(String(hanging.prefix.characters), block.itemHeading?.glyphs, markdown)
            XCTAssertTrue(String(hanging.prefix.characters).hasSuffix(box + " "), markdown)
            XCTAssertEqual(look(hanging.text), look(shown), markdown)
        }
    }

    /// How `text` looks, character by character: the character, its font
    /// and colour in both scopes and its strikethrough in both (a row's
    /// paragraph style and print's counts left out).
    private func look(_ text: AttributedString) -> [String] {
        text.runs.flatMap { run -> [String] in
            let attributes = [String(describing: run.font),
                              String(describing: run[AttributeScopes.AppKitAttributes.FontAttribute.self]),
                              String(describing: run.foregroundColor),
                              String(describing: run[AttributeScopes.AppKitAttributes.ForegroundColorAttribute.self]),
                              String(describing: run.strikethroughStyle),
                              String(describing: run[AttributeScopes.AppKitAttributes.StrikethroughStyleAttribute.self])]
                .joined(separator: "|")
            return text[run.range].characters.map { "\($0)|" + attributes }
        }
    }

    /// The height a row's text view lays `string` out at, `width` wide: its
    /// display stack, configured and installed as `BlockTextView` does.
    private func viewHeight(_ string: NSAttributedString, width: CGFloat) throws -> CGFloat {
        let view = NSTextView(frame: NSRect(x: 0, y: 0, width: width, height: 10))
        view.configureForSelfSizing()
        view.installDocumentSelectionLayoutManager()
        view.textStorage?.setAttributedString(string)
        let layoutManager = try XCTUnwrap(view.layoutManager)
        let container = try XCTUnwrap(view.textContainer)
        layoutManager.ensureLayout(for: container)
        return ceil(layoutManager.usedRect(for: container).height)
    }

    /// The code blocks of a document, with their language.
    private func code(_ blocks: [MarkdownBlock]) -> [String] {
        blocks.compactMap { block in
            guard case .codeBlock(let code, let language) = block.content else { return nil }
            return language + ":" + code
        }
    }

    /// rev-t5a 2: a fence ON an item's marker line opens the code block the
    /// item holds (`<ol><li><pre>…# clone the repo…</pre></li><li>next</li></ol>`):
    /// drawn as `1.⏎   ```bash` is — the marker alone on its row, the code at
    /// the item's text, the list counting on. Nothing inside is read as a
    /// block: a shell comment is no heading, `---` no rule nor underline, a
    /// definition no definition (in the pre-pass either). An item that may
    /// not interrupt the paragraph above (`para⏎2. ```js`) is that
    /// paragraph's text, and three backticks closed on the line are a code
    /// span (`<li><code>getLength()</code> x</li>`). Until 1.17 the fence was
    /// item text and its closing line opened a code block that ran to the
    /// end of the document.
    func testAFenceOnTheMarkerLineIsTheItemsCodeBlock() throws {
        let markdown = "1. ```bash\n   # clone the repo\n   git clone x\n   ```\n2. next"
        let blocks = parse(markdown)
        XCTAssertEqual(headings(markdown), [])
        XCTAssertEqual(ToCEntry.entries(of: blocks).count, 0)
        XCTAssertEqual(code(blocks), ["bash:# clone the repo\ngit clone x"])
        let alone = parse("1.\n   ```bash\n   # clone the repo\n   git clone x\n   ```\n2. next")
        XCTAssertEqual(shown(blocks), shown(alone))
        XCTAssertEqual(blocks.map(\.listIndent), alone.map(\.listIndent))
        XCTAssertGreaterThan(blocks.dropFirst().first?.listIndent ?? 0, 0, "\(blocks.map(\.content))")

        let yaml = parse("- ```yaml\n  ---\n  a: 1\n  ```\n- next")
        XCTAssertEqual(code(yaml), ["yaml:---\na: 1"])
        XCTAssertEqual(shown(yaml).last, "• next")
        XCTAssertEqual(code(parse("- a\n- ```js\n  x\n  ```\n- c")), ["js:x"])
        XCTAssertEqual(code(parse("para\n- ```js\n  x\n  ```")), ["js:x"])
        // The run is cut as for an item with text: a tight list keeps the
        // marker on the row of the text above it (`- a⏎  - b` does), the
        // paragraph above a list stays a row of its own.
        XCTAssertEqual(shown(parse("- a\n- ```js\n  x\n  ```\n- c")), shown(parse("- a\n-\n  ```js\n  x\n  ```\n- c")))
        XCTAssertEqual(shown(parse("- a\n  - ```js\n    x\n    ```")).first, "• a\n    • ")
        XCTAssertEqual(shown(parse("para\n- ```js\n  x\n  ```")).first, "para")

        let definition = parse("- ```\n  [x]: https://e.com\n  ```\n\nsee [x]")
        XCTAssertEqual(code(definition), [":[x]: https://e.com"])
        XCTAssertEqual(shown(definition).last, "see [x]")
        let note = parse("- ```\n  x[^a]\n  ```\n\n[^a]: unused")
        XCTAssertFalse(shown(note).contains { $0?.contains("unused") == true }, "\(shown(note))")

        XCTAssertEqual(code(parse("para\n2. ```js\nx")), [])
        XCTAssertEqual(code(parse("- ```getLength()``` x")), [])
        XCTAssertEqual(shown(parse("- ```getLength()``` x")), ["• getLength() x"])
    }

    /// A table whose header row is ON an item's marker line is the table the
    /// item holds (`<ol><li><table>…</table><ol start="2"><li>b</li></ol></li></ol>`,
    /// markdown-it-py), read as `1.⏎   | a | b |⏎   |---|---|` is: the marker
    /// alone on its row, then the table with the item's cells, and what the
    /// item holds after it nests (`markerTable`). rev-p4 re-check: the
    /// header took the whole line, so the marker was lost (a cell "1." in
    /// the table) and `2. b` under it was a list at the margin; the release
    /// drew it so too. A line that is paragraph text (`x⏎2. | a | b |`) and
    /// one with indented code after the marker are read as before.
    func testATableOnTheMarkerLineIsTheItemsTable() throws {
        func tables(_ blocks: [MarkdownBlock]) -> [[String]] {
            blocks.compactMap { block in
                guard case .table(let headers, let rows, _, _) = block.content else { return nil }
                return ([headers] + rows).map { $0.joined(separator: "|") }
            }
        }
        let pairs = [
            ("1. | a | b |\n   |---|---|\n   2. b", "1.\n   | a | b |\n   |---|---|\n   2. b"),
            ("- | a | b |\n  |---|---|\n  | 1 | 2 |\n- c", "-\n  | a | b |\n  |---|---|\n  | 1 | 2 |\n- c"),
            ("1. a\n2. | a | b |\n   |---|---|\n3. c", "1. a\n2.\n   | a | b |\n   |---|---|\n3. c"),
            ("1. | a | b |\n   |---|---|\n   2. b\n\n       x", "1.\n   | a | b |\n   |---|---|\n   2. b\n\n       x"),
            // The definitions pre-pass reads the item too: a note or a link
            // definition the item holds after its table is one.
            ("1. | a | b |\n   |---|---|\n\n    [^1]: note\n\nx[^1]",
             "1.\n   | a | b |\n   |---|---|\n\n    [^1]: note\n\nx[^1]"),
            ("1. | a | b |\n   |---|---|\n\n    [x]: http://u\n\n[a][x]",
             "1.\n   | a | b |\n   |---|---|\n\n    [x]: http://u\n\n[a][x]"),
        ]
        for (onMarker, alone) in pairs {
            let blocks = parse(onMarker)
            XCTAssertEqual(shown(blocks), shown(parse(alone)), onMarker.debugDescription)
            XCTAssertEqual(tables(blocks), tables(parse(alone)), onMarker.debugDescription)
        }
        XCTAssertEqual(shown(parse(pairs[0].0)), ["1. ", nil, "    2. b"])
        XCTAssertEqual(tables(parse(pairs[0].0)), [["a|b"]])
        XCTAssertEqual(shown(parse(pairs[5].0)).last, "a")
        // Nested (`- x⏎  -` would be an underline: no twin to compare with).
        let nested = parse("- x\n  - | a | b |\n    |---|---|\n  - y")
        XCTAssertEqual(shown(nested), ["• x\n    • ", nil, "    • y"])
        XCTAssertEqual(tables(nested), [["a|b"]])
        // As before: paragraph text, and indented code after the marker.
        XCTAssertEqual(shown(parse("x\n2. | a | b |\n|---|---|")), ["x", nil])
        XCTAssertEqual(tables(parse("1.     | a | b |\n   |---|---|")).count, 1)
        XCTAssertEqual(shown(parse("1.     | a | b |\n   |---|---|")), [nil])
        // A task item's line is never a header row (rev-p5): it is the
        // task's text, its box drawn (markdown-it-py `<li>[ ] | a | b |
        // |---|---|</li>`; GitHub draws a table under a bare bullet).
        for (markdown, drawn) in [("- [ ] | a | b |\n  |---|---|", ["☐ | a | b | |---|---|"]),
                                  ("- [x] | a |\n  |---|", ["☑ | a | |---|"]),
                                  ("- x\n  - [ ] | a | b |\n    |---|---|", ["• x\n    ☐ | a | b | |---|---|"])] {
            XCTAssertEqual(tables(parse(markdown)), [], markdown)
            XCTAssertEqual(shown(parse(markdown)), drawn, markdown)
        }
    }

    /// A fence on a marker line that is never closed ends where its item
    /// ends — the first line, not blank, that the item does not reach
    /// (GitHub: `<ol start="9"><li><pre><code class="language-text"></code></pre></li><li>next item</li></ol><h2>After</h2>…`)
    /// — in both passes: the list counts on, the heading after it is a
    /// heading and a definition after it is taken. It ran to the end of the
    /// document (found in a real roadmap: `9. ```text / plaintext code blocks …`,
    /// written as inline code, turned 75 blocks after it into one code block).
    func testAnUnclosedFenceOnAMarkerLineEndsWithItsItem() throws {
        let markdown = "9. ```text / plaintext blocks\n   kept\n\n   kept too\n10. next item\n\n## After\n\n"
            + "[x]: https://e.com\n\nsee [x]"
        let blocks = parse(markdown)
        XCTAssertEqual(code(blocks), ["text / plaintext blocks:kept\n\nkept too"])
        XCTAssertEqual(headings(markdown), [Heading(level: 2, title: "After", owned: false)])
        let texts = shown(blocks).compactMap { $0 }
        XCTAssertTrue(texts.contains("10. next item"), "\(texts)")
        let see = try converted(blocks, blocks.count - 1)
        XCTAssertEqual(see.string, "see x")
        XCTAssertNotNil(see.attribute(.link, at: 4, effectiveRange: nil), "the definition after the item is taken")
        // Nested: the inner item's column ends it.
        XCTAssertEqual(code(parse("- a\n  - ```js\n    x\n  - b\n- c")), ["js:x"])
    }

    /// A fence on a line of its own inside an item, never closed, ends where
    /// its item ends too (GitHub: `<ol><li><p>a</p><pre><code class="language-js">x\n\ny\n</code></pre></li><li>next</li></ol><h2>After</h2>…`),
    /// in both passes: the list counts on, the heading after it is a
    /// heading, a definition after it is taken. A nested item's open fence
    /// ends with the nested item and the outer item goes on. Unchanged: a
    /// closed fence in an item, and an open fence at the top level, which
    /// runs to the document's end (GitHub's rule). Until 1.17 the item's
    /// open fence ran to the document's end.
    func testAnUnclosedFenceInAnItemEndsWithItsItem() throws {
        let markdown = "1. a\n   ```js\n   x\n\n   y\n2. next\n\n## After\n\n[x]: https://e.com\n\nsee [x]"
        let blocks = parse(markdown)
        XCTAssertEqual(code(blocks), ["js:x\n\ny"])
        XCTAssertEqual(headings(markdown), [Heading(level: 2, title: "After", owned: false)])
        XCTAssertTrue(shown(blocks).contains("2. next"), "\(shown(blocks))")
        let see = try converted(blocks, blocks.count - 1)
        XCTAssertEqual(see.string, "see x")
        XCTAssertNotNil(see.attribute(.link, at: 4, effectiveRange: nil), "the definition after the item is taken")
        // Nested: ends with the nested item; `c` is the outer item's text.
        let nested = parse("- a\n  - b\n    ```\n    x\n  c\n- d")
        XCTAssertEqual(code(nested), [":x"])
        XCTAssertTrue(shown(nested).contains { $0?.contains("c") == true && $0?.contains("x") == false },
                      "\(shown(nested))")
        XCTAssertEqual(shown(nested).last, "• d")
        // Unchanged: closed in an item; open at the top level.
        XCTAssertEqual(code(parse("- a\n  ```\n  x\n  ```\n- b")), [":x"])
        XCTAssertEqual(code(parse("```\nx\n\n# not a heading\n- not an item")), [":x\n\n# not a heading\n- not an item"])
    }

    /// rev-t5a on f67c4fb, 1: where an item's open fence ends is ONE
    /// decision. The pre-pass ends it at a line left of the item's text and
    /// reads that line afresh — a definition there is taken out of the lines
    /// the block loop reads, so the loop ends the fence where a taken line
    /// stood (a gap in its line map), never past it:
    /// `<ul><li>a<pre><code>x</code></pre></li></ul><p>y</p><p><a>z</a></p>`,
    /// and with a footnote definition the code keeps no trailing blank line.
    /// A fence at the top level or in a quote reads as in release (the
    /// top level's runs to the end; a quote draws its fence as text).
    func testAnItemsFenceEndsWhereThePrePassTookADefinitionOut() throws {
        let link = parse("- a\n  ```\n  x\n[r]: https://example.com\n  y\n\n[z][r]")
        XCTAssertEqual(code(link), [":x"])
        XCTAssertTrue(shown(link).contains { $0?.trimmingCharacters(in: .whitespaces) == "y" }, "\(shown(link))")
        let z = try converted(link, link.count - 1)
        XCTAssertEqual(z.string, "z")
        XCTAssertNotNil(z.attribute(.link, at: 0, effectiveRange: nil), "the definition is taken")
        let note = parse("- a\n  ```\n  x\n[^1]: note\n  y\n\nz[^1]")
        XCTAssertEqual(code(note), [":x"])
        XCTAssertTrue(note.contains(where: \.isFootnoteList))
        // As in release.
        XCTAssertEqual(code(parse("```\nx\n[r]: https://example.com\ny\n\n[z][r]")),
                       [":x\n[r]: https://example.com\ny\n\n[z][r]"])
        // A quote's fence is its code block since 1.17 (D49), and the
        // definition without `>` ends the quote in both passes (R1): the
        // code "x", then a new quote "y" (CommonMark); the definition is
        // still taken. (The release, and this branch until R1, drew one
        // quote, the definition's neighbours its code: "x\ny".)
        XCTAssertEqual(shown(parse("> ```\n> x\n[r]: https://example.com\n> y\n\n[z][r]")), ["x", "y", "z"])
    }

    /// rev-t5a on f67c4fb, 2 — the lead's decision, a deliberate difference
    /// from GitHub: a bare CLOSING fence left of the item's text (same
    /// character, at least as long, nothing after it, within three columns
    /// of its own container) still closes the item's fence, as release
    /// read it, and the list goes on: a misindented closer is a common slip,
    /// and GitHub turns the rest of the document into code there. Any other
    /// line there ends the fence with its item: a shorter closer, one with
    /// an info string. Both passes read it alike (the definition after the
    /// list is taken). Its recorded cost: `- a⏎  ```⏎  x⏎```⏎top⏎```` reads
    /// as release reads it — the first ``` closes, "top" is text, the last
    /// opens a fence — where GitHub shows two code blocks.
    func testABareCloserLeftOfAnItemsTextClosesItsFence() throws {
        let install = parse("1. Install:\n   ```bash\n   npm i\n```\n2. Next\n3. Last\n\n[x]: https://e.com\n\nsee [x]")
        XCTAssertEqual(code(install), ["bash:npm i"])
        let texts = shown(install).compactMap { $0 }
        XCTAssertTrue(texts.contains { $0.contains("2. Next") && $0.contains("3. Last") }, "\(texts)")
        XCTAssertEqual(try converted(install, install.count - 1).string, "see x")
        // Nested: at the outer item's text and at the margin.
        for markdown in ["- a\n  - b\n    ```\n    x\n  ```\n  - c", "- a\n  - b\n    ```\n    x\n```\n- c"] {
            let blocks = parse(markdown)
            XCTAssertEqual(code(blocks), [":x"], markdown)
            XCTAssertTrue(shown(blocks).contains { $0?.contains("c") == true }, "\(markdown): \(shown(blocks))")
        }
        XCTAssertEqual(code(parse("1. a\n   ~~~\n   x\n~~~\n2. b")), [":x"])
        // Not closers: the item's rule ends the fence, the line opens one.
        XCTAssertEqual(code(parse("1. a\n   ````\n   x\n```\n2. b")), [":x", ":2. b"])
        XCTAssertEqual(code(parse("1. a\n   ```\n   x\n```js\n2. b")), [":x", "js:2. b"])
        // The recorded cost (as release).
        let cost = parse("- a\n  ```\n  x\n```\ntop\n```")
        XCTAssertEqual(code(cost), [":x", ":"])
        XCTAssertTrue(shown(cost).contains("top"), "\(shown(cost))")
        // The list goes on, counting: never a new list starting at 2.
        XCTAssertTrue(shown(parse("1. a\n   ```\n   x\n```\n1. b")).contains("2. b"))
    }

    /// rev-hi 1: a fence four or more columns in — in a nested item
    /// (`  - b⏎    ```` is its normal indent), a `10.` item, a `1.␣␣` item —
    /// opens in the definitions pre-pass as in the block loop, measured from
    /// the item that owns the line: `<ol start="10"><li>a<pre><code>x</code></pre></li></ol><p>y</p><p><a>z</a></p>`;
    /// in a nested item one code block holding both lines, the definition
    /// in it text (`[z][r]` unresolved), no empty block after it; a footnote
    /// definition in it is code too, no note listed. The pre-pass read such
    /// a fence's lines as paragraph text.
    func testAFenceFourColumnsInOpensInBothPasses() throws {
        for markdown in ["10. a\n    ```\n    x\n[r]: https://e.com\n    y\n\n[z][r]",
                         "1.  a\n    ```\n    x\n[r]: https://e.com\n    y\n\n[z][r]"] {
            let blocks = parse(markdown)
            XCTAssertEqual(code(blocks), [":x"], markdown)
            XCTAssertTrue(shown(blocks).contains { $0?.trimmingCharacters(in: .whitespaces) == "y" },
                          "\(markdown): \(shown(blocks))")
            let z = try converted(blocks, blocks.count - 1)
            XCTAssertEqual(z.string, "z", markdown)
            XCTAssertNotNil(z.attribute(.link, at: 0, effectiveRange: nil), markdown)
        }
        let nested = parse("- a\n  - b\n\n    ```\n    # not heading\n    [r]: https://e.com\n    ```\n\nafter [z][r]")
        XCTAssertEqual(code(nested), [":# not heading\n[r]: https://e.com"])
        XCTAssertEqual(shown(nested).last, "after [z][r]")
        let note = parse("- a\n  - b\n\n    ```\n    [^1]: note\n    ```\n\nz[^1]")
        XCTAssertEqual(code(note), [":[^1]: note"])
        XCTAssertFalse(note.contains(where: \.isFootnoteList))
    }

    /// rev-hi 1, its cost: the pre-pass reads a nested item's fence as the
    /// fence it is, so no line of it is asked for a definition — the count
    /// of definition scans does not grow with the fence's length (a 20 000-
    /// line fence parsed 4 times slower nested than at the top level).
    /// Counted by work, never by the clock.
    func testANestedItemsFenceIsNotScannedForDefinitions() {
        func scans(_ lines: Int) -> Int {
            let markdown = "- a\n  - b\n\n    ```\n" + String(repeating: "    [x]: y\n", count: lines) + "    ```\n\n"
                + "[r]: https://e.com\n\nend [r]"
            let before = MarkdownBlockParser.definitionLineScans.count
            _ = parse(markdown)
            return MarkdownBlockParser.definitionLineScans.count - before
        }
        XCTAssertEqual(scans(100), scans(1_000))
        // The count moves for the lines outside the fence (rev-hi round two,
        // 3): the definition after the list, among them, is asked and taken.
        XCTAssertGreaterThan(scans(100), 0)
        let blocks = parse("- a\n  - b\n\n    ```\n    [x]: y\n    ```\n\n[r]: https://e.com\n\nend [r]")
        XCTAssertNotNil(try converted(blocks, blocks.count - 1).attribute(.link, at: 4, effectiveRange: nil))
    }

    /// rev-hi round two, 1: a table in an item reports to the pre-pass's
    /// nesting as the block loop's table branch reports it to its own — a
    /// block on its header row, its separator and body rows its own lines
    /// (`tableEnd`, ONE reading for both) — so the unindented line under it
    /// ends the item in both passes and the fence after it is a top-level
    /// one, closed by its closer: code "code⏎top text⏎more code", the
    /// heading, the paragraph, as release 947cadb reads it. The pre-pass
    /// read the table's lines as paragraph text: the item stayed open, the
    /// fence ended at "top text" and its closer opened a fence that took the
    /// rest of the document.
    func testATableInAnItemEndsItAsTheBlockLoopReadsIt() {
        let markdown = "- a\n\n  | x | y |\n  |---|---|\n  | 1 | 2 |\nlazy\n  ```\n  code\ntop text\n  more code\n  ```\n\n"
            + "# Next section\n\nbody"
        let blocks = parse(markdown)
        XCTAssertEqual(code(blocks), [":code\ntop text\nmore code"])
        XCTAssertEqual(headings(markdown), [Heading(level: 1, title: "Next section", owned: false)])
        XCTAssertEqual(shown(blocks).last, "body")
    }

    /// rev-hi round two, 1, the class (constraint 21): every block branch
    /// of the block loop reports to its nesting, and the definitions
    /// pre-pass, whose nesting decides where an item's fence ends
    /// (`fences`), reports the same lines in the same way. Over this file's
    /// inputs and a generated mix of every block kind inside and after
    /// items at several indents, with lazy lines (`NestingMix`, a fixed
    /// seed; since the merge of the quote branches also a quote's fenced
    /// blocks and rules, `quotePieces`), the open items of the two nestings
    /// are the same at every
    /// source line (`MarkdownBlockParser.NestingTrace`), with no exception:
    /// a definition among a definition list's lines too (rev-hi rounds
    /// three and four, `testTheRoundTwoExceptionAgreesAndDrawsAsRelease`).
    func testBothPassesOwnEveryLineAlike() {
        var checked = 0
        var quoteLines = 0
        for markdown in NestingMix.fixtures + NestingMix.documents(1_200) + NestingMix.quoteDocuments(400) {
            let trace = MarkdownBlockParser.tracingNesting { _ = parse(markdown) }
            // Both read every line from the first one past the front matter.
            XCTAssertEqual(trace.loop.count, trace.prePass.count, markdown)
            if let disagreement = NestingMix.firstDisagreement(trace) {
                return XCTFail("line \(disagreement.line): pre-pass \(disagreement.prePass), block loop "
                               + "\(disagreement.loop) in\n\(markdown)")
            }
            if let line = NestingMix.firstQuoteGroupDisagreement(trace) {
                return XCTFail("line \(line): the passes group it with the quote line before it differently in\n"
                               + markdown)
            }
            checked += trace.loop.count
            quoteLines += trace.loopQuoteGroups.count
        }
        XCTAssertGreaterThan(checked, 10_000)
        XCTAssertGreaterThan(quoteLines, 1_000, "quote lines compared")
    }

    /// The definition list's blocks of `markdown` as drawn (the footnote
    /// list left out), and whether the note is listed.
    private func definitionBlocks(_ markdown: String) -> (shown: [String?], noteListed: Bool) {
        let blocks = parse(markdown)
        let trace = MarkdownBlockParser.tracingNesting { _ = parse(markdown) }
        XCTAssertNil(NestingMix.firstDisagreement(trace).map(\.line), markdown)
        let shownBlocks = zip(blocks, shown(blocks)).filter { !$0.0.isFootnoteList }.map(\.1)
        return (shownBlocks, blocks.contains(where: \.isFootnoteList))
    }

    /// The round-two exception (round three's S1): a definition among a
    /// definition list's lines in an item, then a line left of the item.
    /// The two nestings agree, and it draws as 5ae457c: the list ends at
    /// the blank line (the comment, the next line the loop gets, is left
    /// of the item and closes it), a top-level fence its closer closes, and
    /// the reference after it cites the note (constraint 22). Round two's
    /// pre-pass took the fence for item a's, ended it at "top", read the
    /// closer as an opener running to the end, counted the reference as
    /// code and dropped the note.
    func testTheRoundTwoExceptionAgreesAndDrawsAsRelease() throws {
        let markdown = "- a\n  Term\n  : def\n\n  [^1]: note\n<!-- c -->\n  : def\n  ```\n  code\ntop\n  ```\n\n# After\n\nz[^1]"
        let trace = MarkdownBlockParser.tracingNesting { _ = parse(markdown) }
        XCTAssertNil(NestingMix.firstDisagreement(trace).map(\.line))
        let blocks = parse(markdown)
        XCTAssertEqual(code(blocks), [":code\ntop"])
        XCTAssertEqual(headings(markdown), [Heading(level: 1, title: "After", owned: false)])
        XCTAssertTrue(blocks.contains(where: \.isFootnoteList))
        let cited = try XCTUnwrap(blocks.lastIndex { !$0.isFootnoteList })
        XCTAssertEqual(try converted(blocks, cited).string, "z¹")
    }

    /// rev-hi round three, b and c: the same list, then an indented line at
    /// the top level, drawn as 5ae457c draws them — code (a definition in
    /// it is code's text), an indented comment that is code with the
    /// definition under it taken out and `-->` text. The pre-pass skipped
    /// the indented-code check inside its own longer list and opened a
    /// comment in item a, which the loop never sees.
    func testADefinitionAmongADefinitionListsLinesInAnItemThenTheMargin() throws {
        let head = "- a\n  Term\n  : def\n\n  [^1]: note\n<!-- c -->\n  : def\n"
        func check(_ markdown: String) -> [MarkdownBlock] {
            let trace = MarkdownBlockParser.tracingNesting { _ = parse(markdown) }
            XCTAssertNil(NestingMix.firstDisagreement(trace).map(\.line), markdown)
            let blocks = parse(markdown)
            XCTAssertTrue(blocks.contains(where: \.isFootnoteList), markdown)
            return blocks
        }
        let indented = check(head + "\n    [r]: https://e.com\n\n[z][r] z[^1]")
        XCTAssertEqual(code(indented), [":[r]: https://e.com"])
        let text = try XCTUnwrap(indented.lastIndex { !$0.isFootnoteList })
        let unlinked = try converted(indented, text)
        XCTAssertEqual(unlinked.string, "[z][r] z¹")
        XCTAssertNil(unlinked.attribute(.link, at: 1, effectiveRange: nil))

        let comment = check(head + "\n    <!-- hidden\n  [r]: https://e.com\n  -->\n\n[z][r] z[^1]")
        XCTAssertEqual(code(comment), [":<!-- hidden"])
        XCTAssertTrue(shown(comment).contains { $0?.trimmingCharacters(in: .whitespaces) == "-->" },
                      "\(shown(comment))")
        let last = try XCTUnwrap(comment.lastIndex { !$0.isFootnoteList })
        let linked = try converted(comment, last)
        XCTAssertEqual(linked.string, "z z¹")
        XCTAssertNotNil(linked.attribute(.link, at: 0, effectiveRange: nil))

        // At the top level 5ae457c runs the list over the footnote and the
        // comment: ": def" is its definition, not a paragraph.
        XCTAssertEqual(definitionBlocks("Term\n: def\n\n[^1]: note\n<!-- c -->\n: def\n\n    [r]: https://e.com\n\n"
                                        + "[z][r] z[^1]").shown.first, "Term\n    def\n\n\n    def")
    }

    /// rev-hi round four, 1: a footnote definition among a definition
    /// list's lines, followed by more of the list, is read as the block
    /// loop reads it at 5ae457c — the list runs across the line taken out
    /// (`DefinitionListReader`): ONE block, the note listed. Round three
    /// cut the list at the footnote and split a glossary with a note per
    /// entry into a block per entry.
    func testAFootnoteAmongADefinitionListsLinesKeepsTheListWhole() {
        let glossary = "Term1\n    def¹\n\nTerm2\n    def2"
        for markdown in ["Term1\n: def[^1]\n[^1]: n\n\nTerm2\n: def2", "Term1\n: def[^1]\n  [^1]: n\n\nTerm2\n: def2",
                         "Term1\n: def[^1]\n    [^1]: n\n\nTerm2\n: def2"] {
            XCTAssertEqual(definitionBlocks(markdown).shown, [glossary], markdown)
            XCTAssertTrue(definitionBlocks(markdown).noteListed, markdown)
        }
        for markdown in ["- a\n  Term1\n  : def[^1]\n  [^1]: n\n\n  Term2\n  : def2",
                         "- a\n  Term1\n  : def[^1]\n      [^1]: n\n\n  Term2\n  : def2"] {
            XCTAssertEqual(definitionBlocks(markdown).shown, ["• a", glossary], markdown)
            XCTAssertTrue(definitionBlocks(markdown).noteListed, markdown)
        }
        XCTAssertEqual(definitionBlocks("Term\n: d1[^1]\n: d2\n[^1]: n\n\nTerm2\n: d3").shown,
                       ["Term\n    d1¹\n    d2\n\nTerm2\n    d3"])
        XCTAssertEqual(definitionBlocks("Term\n: def[^1]\n  continued\n[^1]: n\n\nTerm2\n: d2").shown,
                       ["Term\n    def¹ continued\n\nTerm2\n    d2"])
        XCTAssertEqual(definitionBlocks("Term\n: def[^1]\n[^1]: n\n\n: d2").shown, ["Term\n    def¹\n    d2"])
        XCTAssertTrue(definitionBlocks("Term\n: def[^1]\n[^1]: n\n\n: d2").noteListed)
    }

    /// The shapes 5ae457c and round three already drew alike stay so: the
    /// link definition after a blank line, the note after the whole list,
    /// no blank line before the next term (the note takes it as its text),
    /// the note last, a quote, a note between blank lines (two lists).
    func testTheDefinitionListShapesThatDrewAlikeStaySo() {
        XCTAssertEqual(definitionBlocks("Term1\n: def [x]\n\n[x]: https://e.com\nTerm2\n: def2").shown,
                       ["Term1\n    def x\n\nTerm2\n    def2"])
        XCTAssertEqual(definitionBlocks("Term1\n: def[^1]\n\nTerm2\n: def2\n\n[^1]: n").shown,
                       ["Term1\n    def¹\n\nTerm2\n    def2"])
        XCTAssertEqual(definitionBlocks("Term1\n: def[^1]\n[^1]: n\nTerm2\n: def2").shown, ["Term1\n    def¹"])
        XCTAssertEqual(definitionBlocks("Term1\n: def[^1]\n\nTerm2\n: def2\n[^1]: n").shown,
                       ["Term1\n    def¹\n\nTerm2\n    def2"])
        XCTAssertEqual(definitionBlocks("> Term1\n> : def[^1]\n> [^1]: n\n>\n> Term2\n> : def2").shown,
                       ["Term1 : def¹\n \nTerm2 : def2"])
        XCTAssertEqual(definitionBlocks("Term1\n: def[^1]\n\n[^1]: n\n\nTerm2\n: def2").shown,
                       ["Term1\n    def¹", "Term2\n    def2"])
    }

    /// Where whether a line is taken out could hang on whether the list
    /// goes on over it, the reader decides as 5ae457c's pre-pass did,
    /// reading the list's lines as text — so no answer depends on the
    /// list's end — and the list then runs over what the loop gets:
    /// - after a blank line in an item, "x" is indented code for that
    ///   reading and the footnote more of it, kept: the loop reads both as
    ///   terms of "d2" (one block, as 5ae457c);
    /// - "x[^2]" is code there too, the footnote at the item's text is
    ///   taken out with its text: the loop reads "x[^2]" as the term of
    ///   "d2", which now cites the note it draws (5ae457c counted the code);
    /// - a footnote under a definition, four columns in, is taken out (a
    ///   lazy line for that reading): the note is listed and cited;
    /// - under the list's blank line the same line is indented code, as on
    ///   GitHub, and stays code.
    func testWhereTakingOutCouldHangOnTheListsEndTheReaderDecides() throws {
        XCTAssertEqual(definitionBlocks("- a\n  Term\n  : def\n\n      x\n      [^1]: n\n  : d2").shown,
                       ["• a", "Term\n    def\n\nx\n[^1]: n\n    d2"])
        let cited = definitionBlocks("- a\n  Term\n  : def\n\n      x[^2]\n  [^1]: n\n      - y\n\n  : d2\n\n[^2]: two")
        XCTAssertEqual(cited.shown, ["• a", "Term\n    def\n\nx¹\n    d2"])
        XCTAssertTrue(cited.noteListed)
        let kept = definitionBlocks("Term\n: def\n    [^1]: note\n\nz[^1]")
        XCTAssertEqual(kept.shown, ["Term\n    def", "z¹"])
        XCTAssertTrue(kept.noteListed)
        let example = parse("Term\n: def\n\n    [^1]: example\n\nText")
        XCTAssertEqual(code(example), [":[^1]: example"])
    }

    /// rev-hi round four, 2: the lines of definition lists are read a
    /// bounded number of times each (`definitionListReads`: both passes'
    /// scans and the reader), however the list goes on — a glossary with a
    /// note per entry, and with a second term group after each note. Round
    /// three re-read the rest of the run once per entry (2 000 entries:
    /// 7 s; 10 000 did not finish). Counted by work, never the clock.
    func testADefinitionListsLinesAreReadABoundedNumberOfTimes() {
        func reads(_ entry: (Int) -> String, _ count: Int) -> Int {
            let before = MarkdownBlockParser.definitionListReads.count
            let blocks = parse((0..<count).map(entry).joined())
            XCTAssertEqual(blocks.filter { !$0.isFootnoteList }.count, 1, "one list")
            return MarkdownBlockParser.definitionListReads.count - before
        }
        let glossary = { (k: Int) in "Term\(k)\n: def[^\(k)]\n[^\(k)]: source\n\n" }
        let twoGroups = { (k: Int) in "Term\(k)\n: def[^\(k)]\n[^\(k)]: source\n\nT\(k)\n: d\n\n" }
        for entry in [glossary, twoGroups] {
            let small = reads(entry, 200)
            XCTAssertLessThanOrEqual(reads(entry, 400), 2 * small + 8)
            XCTAssertLessThanOrEqual(small, 200 * 40, "a bounded number per entry")
        }
    }

    /// rev-hi round two, 2: the block loop reads the record of a fence the
    /// pre-pass read once (`fences`), whatever the fence's length, and then
    /// compares one line number per line; a search over the source lines
    /// per code line cost long fences 8-11 %. Counted by work.
    func testAFencesRecordIsReadOncePerFence() {
        func reads(fences: Int, lines: Int) -> Int {
            let fence = "- a\n  ```\n" + String(repeating: "  x\n", count: lines) + "  ```\n"
            let before = MarkdownBlockParser.fenceRecordReads.count
            let blocks = parse(String(repeating: fence, count: fences))
            XCTAssertEqual(code(blocks).count, fences)
            return MarkdownBlockParser.fenceRecordReads.count - before
        }
        XCTAssertEqual(reads(fences: 1, lines: 10), 1)
        XCTAssertEqual(reads(fences: 1, lines: 5_000), 1)
        XCTAssertEqual(reads(fences: 40, lines: 2), 40)
    }

    /// The block loop reads a Setext heading's lines as the pre-pass reads
    /// them (constraint 21): the paragraph's last line is more of the
    /// paragraph — a lazy one ends no item — and the underline ends it.
    /// `- a⏎⏎  t⏎lazy⏎  ===` is a heading in the item (the underline is
    /// inside it, CommonMark), and the list goes on. The loop told its
    /// nesting a block started on the lazy line, which closed the item: the
    /// heading was drawn at the margin and `- b` began a new list.
    func testALazyLineOfASetextHeadingEndsNoItem() {
        // As the same lines written at the item's text read.
        let lazy = parse("- a\n\n  t\nlazy\n  ===\n  more\n- b")
        let written = parse("- a\n\n  t\n  lazy\n  ===\n  more\n- b")
        XCTAssertEqual(shown(lazy), shown(written))
        XCTAssertEqual(lazy.map(\.listIndent), written.map(\.listIndent))
        XCTAssertEqual(headings("- a\n\n  t\nlazy\n  ===\n  more\n- b"), [Heading(level: 1, title: "t\nlazy", owned: true)])
    }

    /// rev-hi 2: where an item's fence ends is literally ONE decision — the
    /// pre-pass records the line before which it ended it, and the block
    /// loop's reader stops there, also where a footnote's end put a blank
    /// line in the lines it reads (a `---` or text after the definition):
    /// the code is "x", no blank line after it.
    func testAnItemsFenceEndsWhereThePrePassEndedIt() {
        for markdown in ["- a\n  ```\n  x\n[^1]: note\n---\n\nz[^1]", "- a\n  ```\n  x\n[^1]:\ny\n\nz[^1]"] {
            XCTAssertEqual(code(parse(markdown)), [":x"], markdown)
        }
    }

    /// rev-hi 3 (pre-existing): a footnote in an item with a lazy line,
    /// then the item's fence. The block loop's replay of the taken lines
    /// closed the item, so its reader took the fence for a top-level one
    /// that ran to the document's end; it follows the pre-pass's end now:
    /// code "x", the paragraph "y", the link, the note.
    func testAnItemsFenceAfterATakenFootnoteWithALazyLineEndsWithTheItem() throws {
        let blocks = parse("- a\n\n  [^1]: note\nlazy\n  ```\n  x\n[r]: https://e.com\n  y\n\n[z][r] z[^1]")
        XCTAssertEqual(code(blocks), [":x"])
        XCTAssertTrue(shown(blocks).contains { $0?.trimmingCharacters(in: .whitespaces) == "y" }, "\(shown(blocks))")
        XCTAssertTrue(blocks.contains(where: \.isFootnoteList))
        let last = try XCTUnwrap(blocks.lastIndex { !$0.isFootnoteList })
        let link = try converted(blocks, last)
        XCTAssertTrue(link.string.hasPrefix("z "), link.string)
        XCTAssertNotNil(link.attribute(.link, at: 0, effectiveRange: nil))
    }

    /// `<h2></h2>`, `<ul><li><h2></h2></li></ul>`, `<h1></h1>`: hashes
    /// alone on the line are an empty heading (rev-t5a, finding a); a
    /// hashtag (`#hashtag`, no space) and seven hashes stay text.
    func testHashesAloneAreAnEmptyHeading() throws {
        XCTAssertEqual(headings("##"), [Heading(level: 2, title: "", owned: false)])
        XCTAssertEqual(headings("#"), [Heading(level: 1, title: "", owned: false)])
        XCTAssertEqual(headings("  ### "), [Heading(level: 3, title: "", owned: false)])
        XCTAssertEqual(headings("## ##"), [Heading(level: 2, title: "", owned: false)])
        XCTAssertEqual(headings("para\n##"), [Heading(level: 2, title: "", owned: false)])
        let item = parse("- ##\n- b")
        guard case .heading(2, "", _) = item[0].content else { return XCTFail("\(item.map(\.content))") }
        XCTAssertEqual(try converted(item, 0).string, "• ")
        XCTAssertEqual(try converted(item, 1).string, "• b")
        XCTAssertEqual(headings("#hashtag"), [])
        XCTAssertEqual(headings("- #hashtag"), [])
        XCTAssertEqual(headings("#######"), [])
        XCTAssertEqual(shown(parse("#hashtag")), ["#hashtag"])
    }

    /// `<ul><li><h1>h</h1>see <a href="https://e.com">x</a></li></ul>`:
    /// after a heading row a definition may start (no paragraph is open),
    /// for the definitions pre-pass as for the block loop.
    func testADefinitionAfterAHeadingRowIsTakenOut() throws {
        let blocks = parse("- # h\n  [x]: https://e.com\n\n  see [x]")
        let texts = try blocks.indices.map { try converted(blocks, $0).string }
        XCTAssertFalse(texts.contains { $0.contains("https://") }, "\(texts)")
    }

    /// rev-t5a (c): the definitions pre-pass ends a paragraph at its Setext
    /// underline where the block loop does — an item's heading row, a
    /// heading in an item's later paragraph, a top-level heading — so an
    /// indented line under the heading is code in both passes:
    /// `<h1>Title</h1><pre><code>x[^a]</code></pre>` (the note is cited
    /// nowhere, so it is not listed), `<pre><code>[x]: https://e.com</code></pre>`
    /// then `<p>see [x]</p>` (no definition). Until 1.17 the pre-pass read
    /// the underline as more of the paragraph and the code line as its
    /// text: it listed the note and took the definition out of the code.
    func testThePrePassEndsAParagraphAtItsUnderlineAsTheBlockLoopDoes() {
        for markdown in ["1. Title\n   ===\n       x[^a]\n\n[^a]: note", "Title\n===\n    x[^a]\n\n[^a]: note",
                         "- a\n\n  Title\n  ---\n      x[^a]\n\n[^a]: note"] {
            let blocks = parse(markdown)
            XCTAssertEqual(code(blocks), [":x[^a]"], markdown)
            XCTAssertFalse(blocks.contains(where: \.isFootnoteList), markdown)
        }
        for markdown in ["1. Title\n   ===\n       [x]: https://e.com\n\nsee [x]",
                         "Title\n---\n    [x]: https://e.com\n\nsee [x]"] {
            let blocks = parse(markdown)
            XCTAssertEqual(code(blocks), [":[x]: https://e.com"], markdown)
            XCTAssertEqual(shown(blocks).last, "see [x]", markdown)
        }
    }

    /// Under a line that holds a `|` the block loop reads no underline
    /// (`nextUnderline`): the `===` and the indented line after it are more
    /// of the paragraph, which cites the note — so the pre-pass's paragraph
    /// goes on there too and the note is listed, as in 1.16.
    func testNoUnderlineEndsThePrePassParagraphUnderAPipeLine() {
        for markdown in ["a | b\n===\n    x[^a]\n\n[^a]: note", "- a | b\n  ===\n      x[^a]\n\n[^a]: note"] {
            let blocks = parse(markdown)
            XCTAssertEqual(code(blocks), [], markdown)
            XCTAssertTrue(blocks.contains(where: \.isFootnoteList), markdown)
        }
    }

    /// Print draws the row's characters: marker and title — drawn when asked
    /// (`renderHeading`, the one call every view of a heading makes), from
    /// what the block keeps of the row (rev-t5a 5: never the drawn string).
    func testPrintDrawsTheHeadingRowsMarker() throws {
        let blocks = MarkdownBlockParser(colorScheme: .light).parse("1. # Title\n2. next")
        guard case .heading(let level, let title, _) = blocks[0].content else {
            return XCTFail("\(blocks.map(\.content))")
        }
        XCTAssertNotNil(blocks[0].itemHeading)
        let printed = MarkdownRenderer(theme: MarkdownTheme.cached(for: .light))
            .renderHeading(title, level: level, row: blocks[0].itemHeading)
        XCTAssertEqual(String(printed.characters), "1. Title")
    }

    // MARK: - Outline

    /// An owned heading is in Contents (GitHub's ids, counted with the
    /// others: `# Top`, `## Top` in the item, `## Next` are `top`, `top-1`,
    /// `next`), but no section: section copy of `# Top` runs past it to the
    /// end, and it folds nothing.
    func testAnOwnedHeadingIsListedButOpensAndEndsNoSection() {
        let blocks = parse("# Top\n\n- a\n\n  ## Top\n\n  text\n\n## Next\n\nend")
        let entries = ToCEntry.entries(of: blocks)
        XCTAssertEqual(entries.map(\.title), ["Top", "Top", "Next"])
        XCTAssertEqual(entries.map(\.opensSection), [true, false, true], "no copy button for the item's heading")
        let renderer = MarkdownRenderer(theme: theme)
        XCTAssertEqual(HeadingAnchors.ids(for: HeadingAnchors.headings(of: blocks, renderer: renderer).map(\.text)),
                       ["top", "top-1", "next"])
        let owned = blocks.firstIndex { if case .heading(2, "Top", _) = $0.content { return true }; return false }
        XCTAssertNotNil(owned)
        XCTAssertNil(owned.flatMap { blocks[$0].sectionLevel })
        let sections = SectionBounds.sections(of: blocks)
        XCTAssertEqual(sections.count, 2, "\(sections)")
    }

    /// rev-t5a 3: an owned heading is a LEAF of the outline under the
    /// section that holds its list, never a parent: Contents lists `Step`
    /// one level under `Top` (indented and sized as that level) and `Next`
    /// under `Top` as well, not under `Step`. Deeper than that it keeps its
    /// own level, as every heading in Contents does; with no section above
    /// it stands at the top. The depth setting filters by where an entry
    /// stands.
    func testAnOwnedHeadingIsALeafUnderTheSectionThatHoldsItsList() {
        let entries = ToCEntry.entries(of: parse("# Top\n1. # Step\n## Next"))
        XCTAssertEqual(entries.map(\.title), ["Top", "Step", "Next"])
        XCTAssertEqual(entries.map(\.outlineLevel), [1, 2, 2])
        XCTAssertEqual(ToCEntry.entries(of: parse("# Top\n\n- a\n\n  #### d\n\n## Next")).map(\.outlineLevel),
                       [1, 4, 2])
        XCTAssertEqual(ToCEntry.entries(of: parse("###### Deep\n- # Step")).map(\.outlineLevel), [6, 6])
        XCTAssertEqual(ToCEntry.entries(of: parse("- # Step\n\n## Next")).map(\.outlineLevel), [1, 2])
        let deep = ToCEntry.entries(of: parse("# Top\n## Sub\n1. # Step"))
        XCTAssertEqual(deep.map(\.outlineLevel), [1, 2, 3])
        XCTAssertEqual(ToCDepth.visible(deep, maxLevel: 2).map(\.title), ["Top", "Sub"])
    }

    // MARK: - Measure and print

    /// The block `markdown`'s heading row is, and the row as every view
    /// draws it (`renderHeading`).
    private func headingRow(_ markdown: String) throws -> (block: MarkdownBlock, row: AttributedString) {
        let block = try XCTUnwrap(parse(markdown).first { $0.itemHeading != nil }, markdown)
        guard case .heading(let level, let title, _) = block.content else {
            throw XCTSkip("not a heading: \(block.content)")
        }
        return (block, renderer.renderHeading(title, level: level, row: block.itemHeading))
    }

    /// A plain item's heading row holds no mark of the line rule
    /// (`TaskBoxLine.marks`; a task's row holds its box since rev-p6 and
    /// takes the rule in every stack: the test above), so every stack lays
    /// it out without the rule — and with it, it would be exactly as tall:
    /// the measured row is the drawn one in a task list too.
    func testAHeadingRowNeedsNoLineRule() throws {
        for markdown in ["- [ ] task\n- # Hnnn", "1. ## Hnnn\n2. [x] done", "- a\n  - ### Hnnn"] {
            let (_, row) = try headingRow(markdown)
            let string = try NSAttributedString(row, including: \.documentText)
            XCTAssertFalse(TaskBoxLine.needsRule(string), markdown)
            func height(rule: TaskBoxLine?) -> CGFloat {
                let storage = NSTextStorage(attributedString: string)
                let layoutManager = NSLayoutManager()
                layoutManager.delegate = rule
                let container = NSTextContainer(size: NSSize(width: 200, height: CGFloat.greatestFiniteMagnitude))
                container.lineFragmentPadding = 0
                layoutManager.addTextContainer(container)
                storage.addLayoutManager(layoutManager)
                layoutManager.ensureLayout(for: container)
                return layoutManager.usedRect(for: container).height
            }
            XCTAssertEqual(height(rule: TaskBoxLine.rule), height(rule: nil), markdown)
        }
    }

    /// Print hangs a heading row as its list hangs (lists print as [marker
    /// column][text], `PrintedText`): the renderer counts the characters
    /// only its first line carries — its marker and the spaces placing it —
    /// so print draws them in their own column and every line of the title
    /// at the row's text x.
    func testTheRendererCountsTheHeadingRowsMarker() throws {
        for markdown in ["- # Hnnn", "1. ## Hnnn", "- a\n  - ### Hnnn", "10. # Hnnn"] {
            let (block, row) = try headingRow(markdown)
            let pieces = try XCTUnwrap(PrintedText.pieces(of: row), markdown)
            guard pieces.count == 1, case .hanging(let hanging) = pieces[0] else {
                return XCTFail("\(markdown): \(pieces)")
            }
            XCTAssertEqual(String(hanging.prefix.characters), block.itemHeading?.glyphs, markdown)
            XCTAssertEqual(String(hanging.text.characters), "Hnnn", markdown)
            let style = try XCTUnwrap(try NSAttributedString(row, including: \.appKit)
                .attribute(.paragraphStyle, at: 0, effectiveRange: nil) as? NSParagraphStyle)
            XCTAssertEqual(hanging.firstLineIndent, style.firstLineHeadIndent, accuracy: 0.001, markdown)
            XCTAssertEqual(hanging.textIndent, style.headIndent, accuracy: 0.001, markdown)
        }
    }

    /// Every word an export of `markdown` prints, in reading order: its
    /// text, page and box (PDF points, origin at the page's bottom left).
    @MainActor
    private func exportedWords(_ markdown: String) async throws -> [(text: String, page: Int, box: CGRect)] {
        let document = await PDFExportManager.prepare(documentText: markdown, options: .standard())
        let data = try XCTUnwrap(PDFExportManager.generateMultiPagePDF(document))
        let pdf = try XCTUnwrap(PDFDocument(data: data))
        let pattern = try NSRegularExpression(pattern: #"\S+"#)
        var words: [(text: String, page: Int, box: CGRect)] = []
        for index in 0..<pdf.pageCount {
            guard let page = pdf.page(at: index), let text = page.string else { continue }
            for match in pattern.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
                guard let box = page.selection(for: match.range)?.bounds(for: page), box.width > 0 else { continue }
                words.append(((text as NSString).substring(with: match.range), index, box))
            }
        }
        return words
    }

    /// Where the window draws character `index` of `string` (its first
    /// line): TextKit 1, the measurer's recipe (`lineFragmentPadding` 0), in
    /// the printed column.
    private func windowX(_ string: NSAttributedString, at index: Int) -> CGFloat {
        let storage = NSTextStorage(attributedString: string)
        let layoutManager = NSLayoutManager()
        let container = NSTextContainer(size: NSSize(width: PrintedText.columnWidth,
                                                     height: CGFloat.greatestFiniteMagnitude))
        container.lineFragmentPadding = 0
        layoutManager.addTextContainer(container)
        storage.addLayoutManager(layoutManager)
        layoutManager.ensureLayout(for: container)
        let glyph = layoutManager.glyphIndexForCharacter(at: index)
        return layoutManager.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil).minX
            + layoutManager.location(forGlyphAt: glyph).x
    }

    /// An exported heading row stands where the window draws it, beside
    /// its list: its marker and its title where the window's TextKit puts
    /// them (from the page's margin; for a bullet that is where the next
    /// item's bullet starts). Printed as one `Text` it started at the margin
    /// while the list around it hung in its gutter (16 pt off).
    @MainActor
    func testAnExportedHeadingRowStandsWhereTheWindowDrawsIt() async throws {
        for markdown in ["- # Hnnn\n- nnnn", "1. ## Hnnn\n2. nnnn", "- a\n  - ### Hnnn\n  - nnnn", "10. # Hnnn"] {
            let words = try await exportedWords(markdown)
            let title = try XCTUnwrap(words.firstIndex { $0.text == "Hnnn" }, "\(markdown): \(words.map(\.text))")
            XCTAssertGreaterThan(title, 0, markdown)
            let (block, row) = try headingRow(markdown)
            let glyphs = try XCTUnwrap(block.itemHeading?.glyphs)
            let spaces = glyphs.prefix { $0 == " " }.count
            let window = try NSAttributedString(row, including: \.appKit)
            let margin = PDFExportManager.margin
            XCTAssertEqual(words[title - 1].box.minX - margin, windowX(window, at: spaces), accuracy: 0.75,
                           "\(markdown): the marker")
            XCTAssertEqual(words[title].box.minX - margin, windowX(window, at: glyphs.count), accuracy: 0.75,
                           "\(markdown): the title")
            if markdown.hasPrefix("- "), let next = words.firstIndex(where: { $0.text == "nnnn" }) {
                XCTAssertEqual(words[title - 1].box.minX, words[next - 1].box.minX, accuracy: 0.75,
                               "\(markdown): the bullet at the next item's")
            }
        }
    }

    /// The print rhythm reads a heading row as print draws it — hung, its
    /// paragraph style kept (`PrintedText.measured`) — so where the hang
    /// decides what its title's first or last line holds (a word in a script
    /// the heading's face lacks — Thai, whose fallback font's line is taller
    /// — that the narrower lines move to another line), the gap around it
    /// follows the printed lines (found among titles of 1…40 words; 漢, an
    /// emoji or a code span change no heading line's ink).
    func testTheRhythmReadsAHeadingRowAsPrintDrawsIt() throws {
        var decided = 0
        let more = Array(repeating: "nnnn", count: 30).joined(separator: " ")
        for count in 1...40 {
            let words = Array(repeating: "nnnn", count: count).joined(separator: " ")
            let title = count <= 12 ? "\(words) ทั้ง \(more)" : "\(words) ทั้ง nnnn"
            let (block, row) = try headingRow("- a\n  - a\n    - ## \(title)")
            let hanging = BlockLayout.Spacing.Edges.text(
                BlockHeightMeasurer.textInk(text: PrintedText.measured(row), width: PrintedText.columnWidth))
            let flush = NSMutableAttributedString(attributedString: try NSAttributedString(row, including: \.appKit))
            flush.removeAttribute(.paragraphStyle, range: NSRange(location: 0, length: flush.length))
            if hanging != .text(BlockHeightMeasurer.textInk(text: flush, width: PrintedText.columnWidth)) {
                decided += 1
            }
            XCTAssertEqual(PrintRhythm.row(for: block, renderer: renderer, width: PrintedText.columnWidth).edges,
                           hanging, "\(count) words")
        }
        XCTAssertGreaterThan(decided, 0, "some title's lines differ with the hang")
    }

    /// The one-pass export (J) lays a heading row out once, as any block:
    /// one layout to measure it, the renderer that measured it draws it,
    /// and its paragraphs are read twice — once by its drawing
    /// (`PrintedTextBlock`), once by the rhythm (`PrintedText.measured`) —
    /// as a text block's are. Counted by work, never by the clock.
    @MainActor
    func testTheExportLaysAHeadingRowOutOnce() async throws {
        let markdown = "- # Hnnn\n- nnnn\n\n1. ## Hmmm\n2. mmmm\n   - ### Hooo\n\nText after.\n\n# Plain"
        let document = await PDFExportManager.prepare(documentText: markdown, options: .standard())
        let rows = document.blocks.filter { $0.itemHeading != nil }.count
        let texts = document.blocks.filter { if case .text = $0.content { return true } else { return false } }.count
        XCTAssertEqual(rows, 3)
        PrintedText.layoutsWork.reset()
        PrintedLayout.drawingRenderers.reset()
        PrintedLayout.measured.reset()
        XCTAssertNotNil(PDFExportManager.generateMultiPagePDF(document))
        XCTAssertEqual(PrintedLayout.measured.count, document.blocks.count, "one layout per block")
        XCTAssertEqual(PrintedLayout.drawingRenderers.count, 0, "no renderer of its own")
        XCTAssertEqual(PrintedText.layoutsWork.count, 2 * (texts + rows),
                       "each row's and text block's paragraphs read once to draw, once for the rhythm")
    }

    /// At a page's end a heading row is a heading: never cut, never left
    /// alone at the foot — it goes to the next page with the item after it
    /// (`PrintRhythm.paginate`'s keep with next), its marker with it. Found
    /// where the row alone would still have fitted on the first page.
    @MainActor
    func testAHeadingRowAtAPageEndGoesWithTheItemAfterIt() async throws {
        func filler(_ count: Int) -> String {
            (1...count).map { String(format: "f%03d", $0) }.joined(separator: "\n\n")
        }
        let first = try await exportedWords(filler(80))
        let perPage = first.filter { $0.page == 0 }.count
        XCTAssertGreaterThan(perPage, 10)
        var moved = 0
        for count in max(1, perPage - 4)...perPage {
            let words = try await exportedWords(filler(count) + "\n\n- # Hnnn\n- tail")
            let title = try XCTUnwrap(words.firstIndex { $0.text == "Hnnn" }, "\(count)")
            let tail = try XCTUnwrap(words.firstIndex { $0.text == "tail" }, "\(count)")
            XCTAssertEqual(words[title].page, words[tail].page, "\(count): the row with the item after it")
            XCTAssertEqual(words[title - 1].text, "•", "\(count): the row's marker, printed")
            XCTAssertEqual(words[title - 1].page, words[title].page, "\(count): the marker with its title")
            let last = try XCTUnwrap(words.last { $0.text.hasPrefix("f") }, "\(count)")
            // Room left under the last filler on its page (above the bottom
            // margin): the row alone would have fitted there.
            if words[title].page > last.page, last.box.minY - PDFExportManager.margin > 2 * words[title].box.height {
                moved += 1
            }
        }
        XCTAssertGreaterThan(moved, 0, "a row that fitted alone went over with the item after it")
    }

    /// A printed word: its text, page, line box (PDFKit's selection, PDF
    /// points) and the size of its font.
    private struct PrintedWord {
        let text: String
        let page: Int
        let box: CGRect
        let size: CGFloat
    }

    /// `markdown` exported in the standard look with the system fonts (no
    /// setting read), its words, and page 1 rasterized at 4 px per point.
    @MainActor
    private func printed(_ markdown: String) async throws -> (words: [PrintedWord], ink: InkReader) {
        let document = await PDFExportManager.prepare(documentText: markdown, options: .standard(fonts: .system))
        let pdf = try XCTUnwrap(PDFDocument(data: try XCTUnwrap(PDFExportManager.generateMultiPagePDF(document))))
        let pattern = try NSRegularExpression(pattern: #"\S+"#)
        var words: [PrintedWord] = []
        for index in 0..<pdf.pageCount {
            guard let page = pdf.page(at: index), let text = page.string else { continue }
            let attributed = page.attributedString
            for match in pattern.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
                guard let box = page.selection(for: match.range)?.bounds(for: page), box.width > 0 else { continue }
                let font = attributed?.attribute(.font, at: match.range.location, effectiveRange: nil) as? NSFont
                words.append(PrintedWord(text: (text as NSString).substring(with: match.range), page: index, box: box,
                                         size: font?.pointSize ?? 0))
            }
        }
        return (words, try InkReader(try XCTUnwrap(pdf.page(at: 0))))
    }

    /// A PDF page drawn on white at 4 px per point: where the ink inside a
    /// rect starts and ends, in PDF points (y up).
    private struct InkReader {
        static let scale: CGFloat = 4
        let width: Int
        let height: Int
        let bytes: [UInt8]

        init(_ page: PDFPage) throws {
            let box = page.bounds(for: .mediaBox)
            width = Int(box.width * Self.scale)
            height = Int(box.height * Self.scale)
            var data = [UInt8](repeating: 255, count: width * height * 4)
            let (w, h) = (width, height)
            let drawn = data.withUnsafeMutableBytes { raw -> Bool in
                guard let space = CGColorSpace(name: CGColorSpace.sRGB),
                      let context = CGContext(data: raw.baseAddress, width: w, height: h, bitsPerComponent: 8,
                                              bytesPerRow: w * 4, space: space,
                                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
                context.scaleBy(x: Self.scale, y: Self.scale)
                page.draw(with: .mediaBox, to: context)
                return true
            }
            XCTAssertTrue(drawn)
            bytes = data
        }

        /// The top and bottom of the dark ink inside `rect` (a word's box):
        /// pixels whose green is under `threshold` (a checked task's grey
        /// title needs a lighter one than black text).
        func extent(of rect: CGRect, threshold: UInt8 = 128) -> (top: CGFloat, bottom: CGFloat)? {
            var top: Int?, bottom: Int?
            let columns = max(0, Int(rect.minX * Self.scale))...min(width - 1, Int(rect.maxX * Self.scale))
            let rows = max(0, height - Int(rect.maxY * Self.scale))...min(height - 1, height - Int(rect.minY * Self.scale))
            for row in rows {
                for column in columns where bytes[(row * width + column) * 4 + 1] < threshold {
                    if top == nil { top = row }
                    bottom = row
                    break
                }
            }
            guard let top, let bottom else { return nil }
            return (CGFloat(height - top) / Self.scale, CGFloat(height - bottom - 1) / Self.scale)
        }
    }

    /// A printed heading row is the window's row, for a bullet, an ordered
    /// item, a nested item and a wide marker, H1 to H4:
    /// - the same text: the marker and the title the window draws
    ///   (`renderHeading`), word for word;
    /// - the marker at the heading's size, as the title (body text 14 pt);
    /// - every wrapped line of the title at the row's text x — where the
    ///   window's TextKit puts the title — never under the marker;
    /// - the gaps around it as `VerticalRhythm` gives the pair, optically,
    ///   read from the page's ink (4 px per point): the last line above
    ///   ("nnnn": its baseline) to the title's cap top ("H") is
    ///   `headingAbove(level)` units, the title's last baseline to the next
    ///   item's cap top ("N") `headingBelow`, ±1 pt (gaps are whole points;
    ///   the ink is read to a quarter point) — exactly as a plain heading of
    ///   that level prints between the same lines, and as the window's rows
    ///   realize it (`BlockHeightMeasurer`'s rhythm, the same pair at the
    ///   printed column's width).
    /// A heading that is an item's LATER block (owned, no marker) prints its
    /// every line at the item's text, with the same gaps.
    @MainActor
    func testAPrintedHeadingRowIsTheWindowsRow() async throws {
        let long = Array(repeating: "nnnn", count: 22).joined(separator: " ")
        let cases: [(markdown: String, level: Int, marker: Bool)] = [
            ("- intro nnnn\n- ## Hnnn \(long)\n- Nnnn after", 2, true),
            ("1. intro nnnn\n2. # Hnnn \(long)\n3. Nnnn after", 1, true),
            ("- outer\n  - intro nnnn\n  - ### Hnnn \(long)\n  - Nnnn after", 3, true),
            ("9. intro nnnn\n10. #### Hnnn \(long)\n11. Nnnn after", 4, true),
            ("- intro nnnn\n\n  ## Hnnn \(long)\n\n  Nnnn after", 2, false),
            ("Intro nnnn\n\n## Hnnn \(long)\n\nNnnn after", 2, false),
        ]
        let unit = BlockLayout.Spacing.unit(fontScale: 1)
        for (markdown, level, hasMarker) in cases {
            let label = String(markdown.prefix(24))
            let (words, ink) = try await printed(markdown)
            let title = try XCTUnwrap(words.firstIndex { $0.text == "Hnnn" }, label)
            let next = try XCTUnwrap(words.firstIndex { $0.text == "Nnnn" }, label)
            let headingSize = MarkdownRenderer(theme: theme).headerFontSize(level: level)
            // The next item's marker, when it is an item of the row's list.
            let titleEnd = hasMarker ? next - 1 : next
            let titleWords = Array(words[title..<titleEnd])
            // Sizes as PDFKit reads them back from the page: compared with a
            // hundredth of a point to spare, never bit for bit.
            XCTAssertTrue(titleWords.allSatisfy { abs($0.size - headingSize) < 0.01 },
                          "\(label): the title at \(headingSize) pt")
            XCTAssertEqual(words[next].size, BlockLayout.Spacing.bodySize, accuracy: 0.01,
                           "\(label): the next item's text at the body size")
            let titleX = words[title].box.minX
            if hasMarker {
                // The window's row: its characters, its marker's and its title's x.
                let (block, row) = try headingRow(markdown)
                let marker = words[title - 1]
                XCTAssertEqual(([marker] + titleWords).map(\.text),
                               String(row.characters).split(separator: " ").map(String.init),
                               "\(label): the window's characters")
                XCTAssertEqual(marker.size, headingSize, accuracy: 0.01, "\(label): the marker at the heading's size")
                let glyphs = try XCTUnwrap(block.itemHeading?.glyphs)
                let window = try NSAttributedString(row, including: \.appKit)
                XCTAssertEqual(titleX - PDFExportManager.margin, windowX(window, at: glyphs.count), accuracy: 0.75,
                               "\(label): the title where the window starts it")
                XCTAssertGreaterThan(titleX, marker.box.maxX, "\(label): the title right of its marker")
            }
            // Every line of the title at the title's x.
            let lines = Dictionary(grouping: titleWords) { Int($0.box.minY.rounded()) }
            XCTAssertGreaterThan(lines.count, 1, "\(label): the title wraps")
            for (_, line) in lines {
                let first = try XCTUnwrap(line.min { $0.box.minX < $1.box.minX })
                XCTAssertEqual(first.box.minX, titleX, accuracy: 0.5, "\(label): a wrapped line under the title")
            }
            // The optical gaps, from the ink.
            let lastAbove = try XCTUnwrap(ink.extent(of: words[title - (hasMarker ? 2 : 1)].box), label)
            let cap = try XCTUnwrap(ink.extent(of: words[title].box), label)
            let lastTitle = try XCTUnwrap(ink.extent(of: words[titleEnd - 1].box), label)
            let nextCap = try XCTUnwrap(ink.extent(of: words[next].box), label)
            XCTAssertEqual(lastAbove.bottom - cap.top, BlockLayout.Spacing.headingAbove(level: level) * unit,
                           accuracy: 1, "\(label): above")
            XCTAssertEqual(lastTitle.bottom - nextCap.top, BlockLayout.Spacing.headingBelow * unit, accuracy: 1,
                           "\(label): below")
            // The window's rows realize the same pair.
            let blocks = parse(markdown)
            let index = try XCTUnwrap(blocks.firstIndex { if case .heading = $0.content { return true }; return false })
            let measured = BlockHeightMeasurer.measure(blocks: blocks, theme: theme, fontScale: 1,
                                                       contentWidth: PrintedText.columnWidth, math: nil)
            func realized(_ row: Int) -> CGFloat {
                measured.rhythm[row - 1].edges.inkBelow + measured.table.spacingAbove[row]
                    + measured.rhythm[row].edges.inkAbove
            }
            XCTAssertEqual(realized(index), BlockLayout.Spacing.headingAbove(level: level) * unit, accuracy: 0.5,
                           "\(label): the window above")
            XCTAssertEqual(realized(index + 1), BlockLayout.Spacing.headingBelow * unit, accuracy: 0.5,
                           "\(label): the window below")
        }
    }

    /// A task row sits on paper where the window puts it, unchecked and
    /// checked, after a paragraph, an H1, an H2, a plain item, another task
    /// and as a nested item, and so does the line after it (a paragraph, a
    /// heading, an item): the distance from the line above's baseline to the
    /// next line's baseline is the window's.
    /// - Paper: from the page's ink (4 px per point), the bottom of a word
    ///   with no descender on each line.
    /// - The window in Compact: paper is Compact whatever the window shows
    ///   (`ExportOptions`), so Comfortable's taller lines are never paper's.
    ///   Read from the measurer that sizes the rows, at the printed column's
    ///   width: across two rows the line above's ink below, the space
    ///   between, the lower row's ink above and its first cap height (its
    ///   first baseline); inside one list the text's own lines
    ///   (`BlockHeightMeasurer.textInk`, last minus first baseline).
    /// The box is drawn from a fallback font taller than the text, which
    /// the window's line rule (`TaskBoxLine`) takes out of the line and print
    /// (SwiftUI `Text`) never counts: without the rule the window's task line
    /// is taller than paper's (the line after it 2 pt lower).
    @MainActor
    func testAPrintedTaskRowSitsWhereTheWindowPutsIt() async throws {
        let cases = ["Nnna above\n\n- [ ] Nnnb task", "Nnna above\n\n- [x] Nnnb task",
                     "Nnna above\n- [ ] Nnnb task",
                     "# Nnna\n\n- [ ] Nnnb task", "# Nnna\n\n- [x] Nnnb task",
                     "## Nnna\n\n- [ ] Nnnb task", "## Nnna\n\n- [x] Nnnb task",
                     "- Nnna item\n- [ ] Nnnb task", "- Nnna item\n- [x] Nnnb task",
                     "- [ ] Nnna task\n- [x] Nnnb task", "- [x] Nnna task\n- [ ] Nnnb task",
                     "- Nnna item\n  - [ ] Nnnb task",
                     // The line after a task row.
                     "- [ ] Nnna task\n\nNnnb after", "- [x] Nnna task\n\nNnnb after",
                     "- [ ] Nnna task\n\n## Nnnb", "- [x] Nnna task\n\n# Nnnb",
                     "- [ ] Nnna task\n- Nnnb item", "- [x] Nnna task\n- Nnnb item"]
        let compact = theme.withSpacing(.compact)
        let width = PrintedText.columnWidth
        for markdown in cases {
            let label = markdown.debugDescription
            let (words, ink) = try await printed(markdown)
            func baseline(_ word: String) throws -> CGFloat {
                let printed = try XCTUnwrap(words.first { $0.text == word }, "\(label): \(word)")
                return try XCTUnwrap(ink.extent(of: printed.box, threshold: 200), "\(label): \(word)").bottom
            }
            let paper = try baseline("Nnna") - baseline("Nnnb")
            let blocks = MarkdownBlockParser(theme: compact).parse(markdown)
            let measured = BlockHeightMeasurer.measure(blocks: blocks, theme: compact, fontScale: 1,
                                                       contentWidth: width, math: nil)
            func row(of word: String) throws -> Int {
                try XCTUnwrap(blocks.firstIndex { block in
                    switch block.content {
                    case .heading(_, let title, _): return title.contains(word)
                    case .text(let text): return String(text.characters).contains(word)
                    default: return false
                    }
                }, "\(label): \(word)")
            }
            let (above, below) = (try row(of: "Nnna"), try row(of: "Nnnb"))
            let window: CGFloat
            if above == below {
                let text = try XCTUnwrap(measured.converted[blocks[below].id], label)
                XCTAssertEqual(text.string.components(separatedBy: "\n").count, 2, "\(label): two lines")
                let lines = BlockHeightMeasurer.textInk(text: text, width: width)
                window = lines.lastBaseline - lines.firstBaseline
            } else {
                XCTAssertEqual(below, above + 1, label)
                let text = try XCTUnwrap(measured.converted[blocks[below].id], label)
                window = measured.rhythm[above].edges.inkBelow + measured.table.spacingAbove[below]
                    + measured.rhythm[below].edges.inkAbove
                    + BlockHeightMeasurer.textInk(text: text, width: width).firstCapHeight
            }
            XCTAssertEqual(paper, window, accuracy: 0.5, "\(label): paper \(paper) pt, window \(window) pt")
        }
    }

    // MARK: - Hard breaks (release's one drawn break, T5p)

    /// What block `index` draws, line by line (`DrawnLines`: the role of a
    /// break, never its characters).
    private func drawn(_ blocks: [MarkdownBlock], _ index: Int) throws -> [String] {
        DrawnLines.of(try converted(blocks, index)).map(\.text)
    }

    /// A hard break meets this branch's blocks as GitHub reads it
    /// (`gh api markdown`, 2026-11-29):
    /// - at the end of a heading row's title there is no break: two spaces
    ///   go (`<ol><li><h1>Title</h1></li>…`), a backslash stays as text
    ///   (`<h1>Title\</h1>`), ATX and Setext alike — one drawn line;
    /// - an item's text with a break, then `## ` at the item's text: the
    ///   heading is the item's (`<ul><li>a<h2>b</h2></li></ul>`), never a
    ///   line of the paragraph — the paragraph ends at its last line;
    /// - an item's fence right after a line with a break: the code block,
    ///   the text above it one line (`<li>a<pre><code>x</code></pre></li>`;
    ///   on the marker line: `<li>a</li><li><pre>x</pre></li>`).
    func testAHardBreakMeetsAHeadingRowAndAnItemsBlocks() throws {
        for (markdown, title) in [("1. # Title  \n2. next", "Title"), ("1. # Title\\\n2. next", "Title\\"),
                                  ("1. Title  \n   ===\n2. next", "Title"), ("1. Title\\\n   ===\n2. next", "Title\\")] {
            let blocks = parse(markdown)
            XCTAssertEqual(headings(markdown), [Heading(level: 1, title: title, owned: false)], markdown)
            XCTAssertEqual(try drawn(blocks, 0), ["1. " + title], markdown)
        }
        for markdown in ["- a  \n  ## b", "- a  \n  b  \n  ## c"] {
            let blocks = parse(markdown)
            XCTAssertEqual(headings(markdown).map(\.owned), [true], markdown)
            XCTAssertEqual(try drawn(blocks, 0), markdown.contains("c") ? ["• a", "b"] : ["• a"], markdown)
        }
        let fence = parse("- a  \n  ```\n  x\n  ```")
        XCTAssertEqual(code(fence), [":x"])
        XCTAssertEqual(try drawn(fence, 0), ["• a"])
        let marker = parse("- a  \n- ```js\n  x\n  ```")
        XCTAssertEqual(code(marker), ["js:x"])
        XCTAssertEqual(try drawn(marker, 0), ["• a", "•"])
    }
}

/// Documents for the nesting agreement (`testBothPassesOwnEveryLineAlike`):
/// fixed inputs, and a generated mix of every block kind inside and after
/// list items — at the margin and two to six columns in, with blank lines
/// and lazy lines between — from a fixed seed, the same on every run. In a
/// piece, `^` at a line's start: written at the margin whatever the piece's
/// indent (a lazy line).
private enum NestingMix {
    static let fixtures = [
        // fix/parser-small review: a non-1 item inside an item's own text is
        // that text (both passes, the definitions under it too), and aligned
        // notes under items and a definition.
        "1. a\n   2. b\n   [x]: http://u\n   3. c\n\n[x]\n\n- a\n  2. b\n  [^n]: note\n\nz[^n]\n\n> 1. a\n>    2.\tb\n>\n>    c\n>    2.\td",
        "x[^a][^b]\n\n- i\n  - j\n\n    [^a]: A\n    [^b]: B\n\nTerm\n: def\n    [^c]: C\n    [^d]: D\n\ny[^c][^d]",
        // rev-p4: an item holding a block, not a paragraph, nests a non-1
        // item (and what follows it) in both passes.
        "1. > q\n   2. b\n   [x]: http://u\n\n[x]\n\n- ***\n  2. b\n  [^n]: note\n\nz[^n]\n\n1.     code\n   2. b\n\n"
            + "1. <!-- c -->\n   2. b\n   [y]: http://v\n\n[y]\n\n> 1. > q\n>    2. b\n>    [^m]: m\n\nw[^m]",
        "- a\n\n  | x | y |\n  |---|---|\n  | 1 | 2 |\nlazy\n  ```\n  code\ntop text\n  more code\n  ```\n\n# Next section\n\nbody",
        "1. ```bash\n   # clone the repo\n   git clone x\n   ```\n2. next",
        "9. ```text / plaintext blocks\n   kept\n\n   kept too\n10. next item\n\n## After\n\n[x]: https://e.com\n\nsee [x]",
        "1. a\n   ```js\n   x\n\n   y\n2. next\n\n## After\n\n[x]: https://e.com\n\nsee [x]",
        "- a\n  - b\n    ```\n    x\n  c\n- d",
        "- a\n  ```\n  x\n[r]: https://example.com\n  y\n\n[z][r]",
        "- a\n  ```\n  x\n[^1]: note\n  y\n\nz[^1]",
        "1. Install:\n   ```bash\n   npm i\n```\n2. Next\n3. Last\n\n[x]: https://e.com\n\nsee [x]",
        "10. a\n    ```\n    x\n[r]: https://e.com\n    y\n\n[z][r]",
        "- a\n  - b\n\n    ```\n    # not heading\n    [r]: https://e.com\n    ```\n\nafter [z][r]",
        "- a\n  ```\n  x\n[^1]: note\n---\n\nz[^1]",
        "- a\n\n  [^1]: note\nlazy\n  ```\n  x\n[r]: https://e.com\n  y\n\n[z][r] z[^1]",
        "1. Title\n   ===\n       x[^a]\n\n[^a]: note",
        "- a\n\n  Title\n  ---\n      x[^a]\n\n[^a]: note",
        "- a | b\n  ===\n      x[^a]\n\n[^a]: note",
        "- [r]: url\n  ===\n- [^1]: n\n  ===",
        "- a\n  > q\nlazy\n  ```\n  x\ntop\n  ```",
        "- a\n  Term\n  : def\nlazy\n  ```\n  x\ntop\n  ```",
        "- a\n  <div>\n  inside\n  </div>\n  ```\n  x\ntop\n  ```",
        "- a\n\n  t\nlazy\n  ===\n  more\n- b",
        "- a  \n  ## b",
        "- a  \n- ```js\n  x\n  ```",
        // Found by the mix, made minimal (each one a reading that differed).
        "- [r]: url\n   ![a](x.png)\n   ![b](y.png)\n<img src=\"x.png\">\n\n2) a\n\n   ![a](x.png)\n<img src=\"x.png\">\n"
            + "  - [r]: url",
        "  ```\n  ```\n   -\n     > q\n      ~~~\nlazy\nbody",
        "Term\n: def\n--\n  ===\n     * a\n     10. a",
        "  - [r]: url\n      | x | y |\n|---|---|\n      : def\n      ===\n  /u\n      x -->",
        "1. a\n    <br>\n    ===\n      -\nT2\n: d2",
        "~~~ x\n~~~\n- ## h\n  > body\n     <!-- c -->\nlazy\n      ![a](x.png)",
        "- a\n  > | a | b |\n  |---|---|\nTerm\n: def\n  ```\n  x\ntop\n  ```",
        "10. a\n\n      Term\n      : def\n      [^1]: n\n  [^1]: note\n   <!-- c -->\n    text",
        "Term\n: def\n--\n  -\n  2) a\n  alt=\"a\">",
        "- a\n  > q\n[^1]: n\n> r\n  ```\n  x\ntop\n  ```\n\n[^1]",
        "- a\n  - b\n\n    text\n[^1]: n\nmore\n    ```\n    x\n  top\n    ```\n\nz[^1]",
        "- ## h\n  ![a](x.png)\n<img src=\"x.png\">\n  ```\n  x\ntop\n  ```",
        "- a\n  Term\n  <div>\n  : def\n<!-- c\nx -->\n  ```\n  x\ntop\n  ```",
        "- a\n  Term\n  : def\n[^1]:\n  : d2\n  ```\n  x\ntop\n  ```\n\nz[^1]",
        // A definition among a definition list's lines, then a line left of
        // the item (rev-hi round three).
        "- a\n  Term\n  : def\n\n  [^1]: note\n<!-- c -->\n  : def\n  ```\n  code\ntop\n  ```\n\n# After\n\nz[^1]",
        "- a\n  Term\n  : def\n\n  [^1]: note\n<!-- c -->\n  : def\n\n    [r]: https://e.com\n\n[z][r] z[^1]",
        "- a\n  Term\n  : def\n\n  [^1]: note\n<!-- c -->\n  : def\n\n    <!-- hidden\n  [r]: https://e.com\n  -->\n\n"
            + "[z][r] z[^1]",
        "- a\n  Term\n  : def\n\n      x\n      [^1]: n\n  : d2",
        "- a\n  Term\n  : def\n\n      x[^2]\n  [^1]: n\n      - y\n\n  : d2\n\n[^2]: two",
        "  T2\n  : d2\n    [^1]: note\nlazy\n    - a\n| 1 | 2 |",
        "Term1\n: def[^1]\n[^1]: n\n\nTerm2\n: def2", "- a\n  Term1\n  : def[^1]\n      [^1]: n\n\n  Term2\n  : def2",
        "Term\n: d1[^1]\n: d2\n[^1]: n\n\nTerm2\n: d3", "Term\n: def[^1]\n  continued\n[^1]: n\n\nTerm2\n: d2",
        "Term\n: def[^1]\n[^1]: n\n\n: d2", "Term\n: def\n\n    [^1]: example\n\nText",
        "Term\n: def\n\n[^1]: note\n<!-- c -->\n: def\n\n    [r]: https://e.com\n\n[z][r] z[^1]",
        // The blank given back after a footnote among a list's lines is the
        // list's: no nesting hears it (the item line after the list).
        "  </details>\n      - a\n        Term\n        : d2\n        [^1]: n\n\n        : d3\n      - x\n   /u",
        // A quote's fenced block and rule (1.17, the quote branches): closed,
        // unclosed (a line without `>` ends the quote, never lazy code),
        // after a quote's list line, in an alert, in an item, with a hard
        // break before and after, a definition in the code.
        "> ```\n> x\n> ```\nafter\n- b",
        "> ```\n> x\nlazy\n- b\n  ```\n  y\ntop\n  ```",
        "> - a\n> ```\n> x\n> ```\n- b\n  > ```\n  > - y",
        "> [!NOTE]\n> ```js\n> x\n> ```\n> after\n\n- c\n  > [!TIP]\n  > ```\n  > z\nlazy",
        "- a\n  > ```\n  > x\n  > ```\n  > ***\n  > - b\n- c\n  ```\n  y\ntop\n  ```",
        "- a\n  > ```\n  > - x\n  > ```\nlazy\n  > ***\n- b",
        "> ***\n> - a\n>   ***\n- b\n> ---\n> text\n> ---",
        "- a\n  > text\n  > ---\n  > ```\n  > [r]: https://e.com\n  > ```\n\n[z][r]",
        "> ```\n> code\n\n- after blank\n  ```\n  x\ntop\n  ```",
        "1. a\n   > - b\n   >   ```\n   >   x\n   >   ```\n   >   c\n   > 2. y\n2. z\n   ```\n   w\ntop\n   ```",
        "- a\n  > b  \n  > ```\n  > x  \n  > ```\n  > c\\\n  > d<br>\n  > ***\nlazy\n  ```\n  e\ntop\n  ```",
        "> ~~~\n> ```\n> ~~~\n> ```\n- x\n  ~~~\n  y\ntop\n  ~~~",
        "- a\n  > ```\n  > x\nlazy\n  > y\n- b",
        // A definition without `>` in a quote's fence ends the quote (R1).
        "> ```\n> x\n[r]: http://lz\n> [s]: http://s\n> y\n> ```\n\n[r] [s]",
        "- i\n  > ```\n  > x\n[r]: http://lz\n  > y\n- j",
        "- o\n  - i\n    > ```\n    > x\n  [r]: http://lz\n    > y\n  - j",
        "- i\n  > ```\n  > x\n[^n]: N\n  > y\n- j\n\nc[^n]",
        // Headings in quotes (1.17): no lazy line after one, `===` left of
        // a quoted item's text is its text, a definition after a heading.
        "> # h\nb\n> - ## h\nc\n> - a\n> ===\nlazy\n\n> a\n> ---\n[r]: u\n> x\n> ===\n> [s]: v\n> y",
        "> [!NOTE]\n> - a\n>   ---\nz\n> 1. a\n>     ## h\n> 2. b\n\n> > a\n> > ===\n> lazy",
        // Indented code in a quote (1.17): no lazy line after it, a
        // definition in it is code, one after it is taken.
        ">     code\nlazy\n> x\n>\n>     y\n>     [r]: u\nz\n\n> \n>     c\n> [s]: v\n>     d\n- i\n\n  > - a\n  >\n  >       k\n  m",
        // A footnote definition four or more columns past its container is
        // no block start: lazy text of the paragraph before it.
        "> a\n    [^n]: N\n> b\n- x\n\nc[^n]",
        "- i\n  > a\n      [^n]: N\n  > b\n- j\n\nc[^n]",
        "a\n    [^n]: N\nb\n- x\n  y\n      [^m]: M\n  z",
        ">     [^n]: N\n> - a\n>\n>       [r]: https://e.com\n>   b\n- c\n\nd[^n][x][r]",
        // A quoted item's fence ends where its item does (R3).
        "> - a\n>   ```\n>   x\n> b\n- c\n  > - d\n  >   ```\n  > e\n  - f",
    ]

    static let pieces: [[String]] = [
        ["- a"], ["1. a"], ["- - a"], ["-"], ["10. a"], ["* a"], ["2) a"],
        ["| x | y |", "|---|---|", "| 1 | 2 |"], ["| x | y |", "|---|---|", "| 1 | 2 |", "^lazy"],
        ["- | a | b |", "|---|---|"], ["# a | b", "|---|---|"], ["| a | b |", "|---|---|", "| 1"],
        ["| x | y |", "^|---|---|", "^| 1 | 2 |"], ["> | a | b |", "|---|---|"],
        ["```", "code", "```"], ["```", "code"], ["~~~ x", "code", "~~~"], ["1. ```bash", "   code"],
        ["- ```", "  code", "  ```"], ["$$", "x^2", "$$"], ["$$x|y|z$$"], ["$$ unclosed"],
        ["<div>", "inside", "</div>"], ["<table>", "x", "</table>"],
        ["<details>", "<summary>S</summary>", "body", "</details>"], ["<details>", "body"],
        ["<!-- c", "still -->"], ["<!-- c -->"], ["<!-- c --><details>", "body", "</details>"],
        ["> q"], ["> q", "^lazy"], ["> q", "> > r", "^lazy"], ["> [!NOTE]", "> body"],
        ["> [!NOTE]", "> body", "^lazy"], ["> q", "![a](x.png)"], ["> q", "<img src=\"x.png\">"],
        ["![a](x.png)"], ["![a](x.png)", "![b](y.png)"], ["![a](x.png)", "==="], ["<img src=\"x.png\">"],
        ["<img src=\"x.png\"", "alt=\"a\">"], ["<br>"], ["<br>", "<br>"], ["text", "<br>", "==="],
        ["## h"], ["- ## h", "  text"], ["Title", "---"], ["Title", "==="], ["t", "^lazy", "==="],
        ["t", "^lazy", "---"], ["- a", "  ---"], ["-", "  a", "  ==="],
        ["Term", ": def"], ["Term", ": def", "^lazy"], ["Term", ": def", "  more"], ["Term", "", ": def"],
        ["Term", ": def", "", ": more"], ["Term", ": def", "", "T2", ": d2"], ["Term", ": def", "--"],
        ["Term", ": def", "==="], ["Term", ": def", "<!-- c", "x -->"],
        // A definition or footnote among a definition list's lines, in an
        // item, then a line left of it; and the same at the top level.
        ["- a", "  Term", "  : def", "", "  [^1]: note", "^<!-- c -->", "  : def"],
        ["- a", "  Term", "  : def", "", "  [x]: /u", "^text", "  : d2"],
        ["- a", "  Term", "  : def", "  [^1]: n", "^lazy", "  : d2"],
        ["- a", "  Term", "  : def", "", "  T2", "  [^1]: n", "^<!-- c -->", "  : d2"],
        ["Term", ": def", "", "[^1]: n", ": d2"], ["Term", ": def", "", "[x]: /u", "T2", ": d2"],
        ["- a", "  Term", "  : def", "", "      x", "      [^1]: n", "  : d2"], ["Term", ": def", "    [^1]: note"],
        // A glossary with a note per entry (rev-hi round four).
        ["Term", ": def[^1]", "[^1]: n", "", "Term2", ": def2"], ["Term", ": def[^1]", "    [^1]: n", "", "T2", ": d2"],
        ["- a", "  Term", "  : d1[^1]", "  : d2", "  [^1]: n", "", "  Term2", "  : d3"],
        ["Term", ": def[^1]", "  more", "[^1]: n", "", ": d2"],
        ["[x]: /u"], ["[x]:", "/u"], ["[x]: /u", "Term", ": def"], ["- [r]: url", "  ==="],
        ["[^1]: note"], ["[^1]: note", "^lazy"], ["[^1]: note", "    more"], ["text", "[^1]: n", "more"],
        ["- [^1]: n", "  ==="],
        ["***"], ["text"], ["text", "^lazy"], ["text  ", "^after break"], ["    code"],
    ]
    /// A quote's fenced blocks and rules (1.17), mixed with `pieces` by
    /// `quoteDocuments`: closed and unclosed, after a quote's list line, in
    /// an alert, a lazy line after one, hard breaks beside them.
    static let quotePieces: [[String]] = [
        ["> ```", "> code", "> ```"], ["> ```", "> code"], ["> ```", "> code", "^lazy"],
        ["> - a", "> ```", "> x", "> ```"], ["> - a", ">   ```", ">   - x", ">   ```", ">   b", "> 2. y"],
        ["> [!NOTE]", "> ```js", "> x", "> ```"], ["> [!NOTE]", "> ~~~", "> x"], ["> ***"], ["> - - -"],
        ["> text", "> ***", "> - a"], ["> text", "> ---"], ["> - a", "> ---"], ["> a  ", "> ```", "> x", "> ```", "> b\\", "> c"],
        ["> ```", "> [r]: https://e.com", "> ```"], ["> > ```", "> > x", "> ```"],
    ]
    static let indents = [0, 0, 2, 2, 3, 4, 5, 6]

    /// The first `count` documents of the mix.
    static func documents(_ count: Int) -> [String] {
        documents(count, from: pieces, seed: 0x517c_c1b7_2722_0a95)
    }

    /// `count` documents of `pieces` and `quotePieces` (a seed of their own:
    /// `documents` stays the mix it was).
    static func quoteDocuments(_ count: Int) -> [String] {
        documents(count, from: pieces + quotePieces + quotePieces, seed: 0x2545_f491_4f6c_dd1d)
    }

    private static func documents(_ count: Int, from pieces: [[String]], seed: UInt64) -> [String] {
        var state: UInt64 = seed
        func next(_ bound: Int) -> Int {
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return Int((state >> 33) % UInt64(bound))
        }
        return (0..<count).map { _ in
            var lines: [String] = []
            for _ in 0..<(4 + next(6)) {
                if next(2) == 0, !lines.isEmpty { lines.append("") }
                let indent = String(repeating: " ", count: indents[next(indents.count)])
                for line in pieces[next(pieces.count)] {
                    lines.append(line.hasPrefix("^") ? String(line.dropFirst()) : indent + line)
                }
            }
            return lines.joined(separator: "\n")
        }
    }

    /// The first source line where the two nestings' open items differ.
    /// The first line both passes read into a quote group whose grouping
    /// with the quote line before it (both passes read that one too)
    /// differs: one pass ends the quote between them, the other does not.
    static func firstQuoteGroupDisagreement(_ trace: MarkdownBlockParser.NestingTrace) -> Int? {
        let lines = trace.prePassQuoteGroups.keys.filter { trace.loopQuoteGroups[$0] != nil }.sorted()
        for (previous, line) in zip(lines, lines.dropFirst()) {
            let prePass = trace.prePassQuoteGroups[line] == trace.prePassQuoteGroups[previous]
            let loop = trace.loopQuoteGroups[line] == trace.loopQuoteGroups[previous]
            if prePass != loop { return line }
        }
        return nil
    }

    static func firstDisagreement(_ trace: MarkdownBlockParser.NestingTrace)
        -> (line: Int, prePass: [ListNesting.Owner], loop: [ListNesting.Owner])? {
        for line in trace.loop.keys.sorted() {
            guard let prePass = trace.prePass[line], let loop = trace.loop[line], prePass != loop else { continue }
            return (line, prePass, loop)
        }
        return nil
    }
}
