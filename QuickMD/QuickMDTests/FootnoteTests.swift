import XCTest
import SwiftUI
import AppKit

/// Footnotes as GitHub numbers and reads them (1.15 roadmap items 7 + 8).
/// Every expected value below comes from GitHub's renderer
/// (`gh api markdown -f mode=markdown`, 2026-11-11), quoted in each test as
/// `{label=number}` for a reference's `<sup>` and the list in its order.
final class FootnoteTests: XCTestCase {

    private let theme = MarkdownTheme.cached(for: .light)

    private func parse(_ markdown: String) -> [MarkdownBlock] {
        MarkdownBlockParser(theme: theme).parse(markdown)
    }

    private func text(_ block: MarkdownBlock) -> String? {
        if case .text(let attr) = block.content {
            return String(attr.characters).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return nil
    }

    /// The footnote list's entries (the synthetic last block, rule dropped),
    /// or nil when the document lists no footnote.
    /// Read as copy and print read them: without the back links (v1.17,
    /// pinned by `FootnoteLinksTests`).
    private func notes(_ blocks: [MarkdownBlock]) -> [String]? {
        guard let last = blocks.last, case .text(let list) = last.content,
              let shown = text(.footnoteList(index: 0, FootnoteLinks.removingBackLinks(list), sourceLine: 0)),
              shown.hasPrefix("─") else { return nil }
        return Array(shown.components(separatedBy: "\n").dropFirst())
    }

    /// The footnote list's drawn lines, its rule left out, read without the
    /// back links as `notes` reads them.
    private func listed(_ blocks: [MarkdownBlock]) -> [DrawnLines.Line] {
        guard let last = blocks.last, case .text(let list) = last.content, text(last)?.hasPrefix("─") == true
        else { return [] }
        return DrawnLines.of(FootnoteLinks.removingBackLinks(list)).filter { !$0.text.hasPrefix("─") }
    }

    /// Where `text` starts in the footnote list: a note's text column, right
    /// of its number.
    private func textColumn(_ blocks: [MarkdownBlock], _ text: String) -> CGFloat? {
        guard let last = blocks.last, case .text(let list) = last.content else { return nil }
        return DrawnLines.x(of: text, in: FootnoteLinks.removingBackLinks(list))
    }

    /// The texts of the document's own blocks (no footnote list).
    private func bodyTexts(_ blocks: [MarkdownBlock]) -> [String] {
        blocks.compactMap(text).filter { !$0.hasPrefix("─") }
    }

    // MARK: - Numbering (item 7)

    /// GitHub: `Alpha{b=1} then{a=2} again{b=1}.`, list `Note B.`, `Note A.`;
    /// `[^c]` is never referenced and not listed. Before: numbers by
    /// definition order (`Alpha²`, `then¹`) and all three listed.
    func testFootnotesAreNumberedByTheirFirstReference() {
        let blocks = parse("Alpha[^b] then[^a] again[^b].\n\n[^a]: Note A.\n[^b]: Note B.\n[^c]: Unused.\n")
        XCTAssertEqual(bodyTexts(blocks), ["Alpha\u{00B9} then\u{00B2} again\u{00B9}."])
        XCTAssertEqual(notes(blocks), ["1. Note B.", "2. Note A."])
    }

    /// GitHub: numeric labels are labels, `P{1=1} and{2=2} and{10=3}`, list
    /// one, two, ten — whatever order the definitions stand in.
    func testNumericLabelsAreNumberedByReferenceNotByLabel() {
        let blocks = parse("P[^1] and[^2] and[^10].\n\n[^10]: ten\n[^2]: two\n[^1]: one\n")
        XCTAssertEqual(bodyTexts(blocks), ["P\u{00B9} and\u{00B2} and\u{00B3}."])
        XCTAssertEqual(notes(blocks), ["1. one", "2. two", "3. ten"])
    }

    /// GitHub: a definition nothing references draws nothing — no list at
    /// all; a reference without a definition stays `[^zz]`.
    func testUnreferencedDefinitionsAreNotListed() {
        let blocks = parse("Missing[^zz] here.\n\n[^a]: A.\n")
        XCTAssertEqual(bodyTexts(blocks), ["Missing[^zz] here."])
        XCTAssertNil(notes(blocks))
    }

    /// GitHub (`X[^Note] y[^NOTE]` with `[^note]:`): both `{note=1}`, one entry.
    func testLabelsAreCaseInsensitiveAndKeepOneNumber() {
        let blocks = parse("X[^Note] y[^NOTE].\n\n[^note]: N.\n")
        XCTAssertEqual(bodyTexts(blocks), ["X\u{00B9} y\u{00B9}."])
        XCTAssertEqual(notes(blocks), ["1. N."])
    }

    /// GitHub: `Head{h=1}` (id `head1`), `quote{q=2}`, `item{l=3}`,
    /// `t{t=4}` (table header), `alert{n=5}`, `Text{p=6}`; list H Q L T N P —
    /// the definitions stand in the reverse order.
    func testReferencesInEveryBlockKindCountInDocumentOrder() {
        let md = """
        # Head[^h]

        > quote[^q]

        - item[^l]

        | t[^t] |
        |---|
        | c |

        > [!NOTE]
        > alert[^n]

        Text[^p].

        [^p]: P.
        [^n]: N.
        [^t]: T.
        [^l]: L.
        [^q]: Q.
        [^h]: H.
        """
        let blocks = parse(md)
        let plain = MarkdownRenderer(theme: theme)
        guard case .heading(let level, let title, _) = blocks[0].content,
              case .blockquote(let quote, _) = blocks[1].content,
              case .table(let headers, _, _, _) = blocks[3].content,
              case .alert(_, let alert) = blocks[4].content else {
            return XCTFail("blocks: \(blocks.map(\.content))")
        }
        XCTAssertEqual(String(plain.renderHeader(title, level: level).characters), "Head\u{00B9}")
        XCTAssertEqual(String(plain.renderQuotedBody(quote).characters), "quote\u{00B2}")
        XCTAssertTrue(text(blocks[2])?.hasSuffix("item\u{00B3}") == true, text(blocks[2]) ?? "nil")
        XCTAssertEqual(String(plain.renderInline(headers[0]).characters), "t\u{2074}")
        XCTAssertEqual(String(plain.renderQuotedBody(alert).characters), "alert\u{2075}")
        XCTAssertEqual(text(blocks[5]), "Text\u{2076}.")
        XCTAssertEqual(notes(blocks), ["1. H.", "2. Q.", "3. L.", "4. T.", "5. N.", "6. P."])
        let anchors = HeadingAnchors.headings(of: blocks, renderer: plain)
        XCTAssertEqual(HeadingAnchors.ids(for: anchors.map(\.text)), ["head1"])
    }

    /// GitHub: `# T{a=1} and{b=2}` has the id `t1-and2` — the heading's
    /// numbers are the new ones (definition order gave `t2-and1`).
    func testHeadingIdsUseTheFirstReferenceNumbers() {
        let blocks = parse("# T[^a] and[^b]\n\nP[^b]\n\n[^b]: B\n[^a]: A\n")
        let anchors = HeadingAnchors.headings(of: blocks, renderer: MarkdownRenderer(theme: theme))
        XCTAssertEqual(HeadingAnchors.ids(for: anchors.map(\.text)), ["t1-and2"])
        XCTAssertEqual(notes(blocks), ["1. A", "2. B"])
    }

    /// A listed definition's text counts where the definition STANDS (as
    /// GitHub walks the document): `P1{b=1}`, then `[^a]: A refers{c=2}`
    /// above `P2{a=3}`; list B, C, A.
    func testReferencesInsideDefinitionsCountWhereTheDefinitionStands() {
        let blocks = parse("P1[^b]\n\n[^a]: A refers[^c].\n\nP2[^a]\n\n[^b]: B\n[^c]: C\n")
        XCTAssertEqual(bodyTexts(blocks), ["P1\u{00B9}", "P2\u{00B3}"])
        XCTAssertEqual(notes(blocks), ["1. B", "2. C", "3. A refers\u{00B2}."])

        // A footnote that cites itself keeps its number (`self{a=1}`).
        XCTAssertEqual(notes(parse("P[^a]\n\n[^a]: self[^a] ref\n")), ["1. self\u{00B9} ref"])
    }

    /// A note is listed — and numbered — only when the reader can see a
    /// reference to it (v1.17 T2d, X6): cited only by a definition nothing
    /// cites (that definition is never drawn), only by a duplicate
    /// definition (never shown), or only in a picture's alt text (drawn as
    /// "[Image: …]" with the brackets as written, or not at all), it is
    /// not listed. A note cited by a LISTED note still is, at that
    /// definition's place; a citation that does not count gives no number.
    /// 1.16 listed such notes (as GitHub does, whose back link there goes
    /// nowhere): `P1{b=1}` listed B, Y.
    func testANoteCitedOnlyWhereNothingIsDrawnIsNotListed() {
        XCTAssertEqual(notes(parse("P1[^b]\n\n[^x]: X refers[^y].\n[^b]: B\n[^y]: Y\n")), ["1. B"])
        XCTAssertEqual(notes(parse("P[^a]\n\n[^a]: A\n[^x]: X[^y]\n[^y]: Y[^z]\n[^z]: Z\n")), ["1. A"], "a chain")
        XCTAssertEqual(notes(parse("P[^a]\n\n[^a]: first\n[^a]: second cites[^d]\n[^d]: D\n")), ["1. first"],
                       "a duplicate")
        XCTAssertEqual(notes(parse("Text[^a].\n\n![pic[^p]](x.png)\n\nInline ![pic[^q]](y.png) here.\n\n"
                                   + "![ref pic[^r]][img]\n\n[img]: z.png\n[^a]: A\n[^p]: P\n[^q]: Q\n[^r]: R\n")),
                       ["1. A"], "alt text")
        XCTAssertEqual(notes(parse("P[^b]\n\n[^b]: B cites[^c].\n[^c]: C\n")), ["1. B cites\u{00B2}.", "2. C"],
                       "a listed note's citation counts")
        XCTAssertEqual(notes(parse("P[^a]\n\n[^a]: A[^b]\n[^b]: B[^c]\n[^c]: C\n")),
                       ["1. A\u{00B2}", "2. B\u{00B3}", "3. C"], "a chain of listed notes")
        XCTAssertEqual(notes(parse("[^x]: X[^b]\n\nP[^a] and[^b]\n\n[^a]: A\n[^b]: B\n")), ["1. A", "2. B"],
                       "an uncounted citation above gives no number")
        // A link's text is drawn: a reference there counts.
        XCTAssertEqual(notes(parse("[text[^a]](https://example.com)\n\n[^a]: A\n")), ["1. A"])
    }

    /// Whatever the parser turns into a picture draws no reference (review
    /// F1 of T2d): an HTML `<img>` alone on its line, a row of them, a
    /// `<picture>`, a linked HTML picture, and an image row mixing Markdown
    /// and HTML — an alt holding `[^p]` cites nothing, so note p is not
    /// listed and the first DRAWN reference is number 1. Decided by the
    /// parser's own result for those lines (`.image` / `.imageRow`), never
    /// by a second pattern. Text around an `<img>` keeps the line a
    /// paragraph: that stays as the renderer draws it.
    func testAnHTMLPictureCitesNoFootnote() {
        let tail = "\n\nBody[^b].\n\n[^p]: P\n[^b]: B\n"
        let pictures = [
            "<img src=\"x.png\" alt=\"a [^p]\">",
            "<img src=\"x.png\" alt=\"a [^p]\"> <img src=\"y.png\" alt=\"b\">",
            "<picture>\n<source srcset=\"x.webp\">\n<img src=\"x.png\" alt=\"a [^p]\">\n</picture>",
            "<a href=\"https://example.com\"><img src=\"x.png\" alt=\"a [^p]\"></a>",
            "![m](m.png)\n<img src=\"x.png\" alt=\"a [^p]\">",
            "<img src=\"x.png\" alt=\"a [^p]\">\n![m [^p]](m.png)",
        ]
        for picture in pictures {
            let blocks = parse(picture + tail)
            XCTAssertTrue(blocks.contains { block in
                switch block.content { case .image, .imageRow: return true; default: return false }
            }, "a picture: \(picture)")
            XCTAssertEqual(notes(blocks), ["1. B"], picture)
            XCTAssertTrue(bodyTexts(blocks).contains("Body\u{00B9}."), "\(bodyTexts(blocks)) \(picture)")
        }
        // A Markdown picture and a tag on ONE line is a paragraph: the tag
        // is drawn as text, its reference too — it counts.
        let drawn = parse("![m](m.png) <img src=\"x.png\" alt=\"a [^p]\">" + tail)
        XCTAssertEqual(notes(drawn), ["1. P", "2. B"])
    }

    /// GitHub: `` `x[^a]` `` and a fenced `[^a]` are code, `\[^a]` is text —
    /// none is a reference, so `and{b=1}` and only B is listed.
    func testCodeAndEscapesAreNoReferences() {
        let blocks = parse("Code `x[^a]` and[^b] \\[^a].\n\n```\n[^a]\n```\n\n[^a]: A.\n[^b]: B.\n")
        XCTAssertEqual(text(blocks[0]), "Code x[^a] and\u{00B9} [^a].")
        XCTAssertEqual(notes(blocks), ["1. B."])
    }

    /// GitHub: `P[^x {a=1} and {b=2}` — an undefined `[^x` does not swallow
    /// the reference after it.
    func testAnUndefinedLabelDoesNotHideTheNextReference() {
        let blocks = parse("P[^x [^a] and [^b]\n\n[^b]: B\n[^a]: A\n")
        XCTAssertEqual(bodyTexts(blocks), ["P[^x \u{00B9} and \u{00B2}"])
        XCTAssertEqual(notes(blocks), ["1. A", "2. B"])
    }

    // MARK: - Multi-line definitions (item 8)

    /// GitHub: `<p>first line⏎lazy line</p>` inside the footnote (a soft
    /// break), `After.` a paragraph of its own. Before: `lazy line` was a
    /// body paragraph.
    func testALazyLineContinuesTheFootnote() {
        let blocks = parse("Text[^a] end.\n\n[^a]: first line\nlazy line\n\nAfter.\n")
        XCTAssertEqual(bodyTexts(blocks), ["Text\u{00B9} end.", "After."])
        XCTAssertEqual(notes(blocks), ["1. first line lazy line"])
        // A table row and `===` are lazy text too (GitHub d37/d31).
        XCTAssertEqual(notes(parse("P[^a]\n\n[^a]: note\n| a | b |\n")), ["1. note | a | b |"])
        XCTAssertEqual(notes(parse("P[^a]\n\n[^a]: note\nmore\n===\n")), ["1. note more ==="])
    }

    /// GitHub: a paragraph indented 4 columns after blank lines is the
    /// footnote's next paragraph (`<p>first para</p><p>second para</p>`),
    /// also after two blanks or a tab; 2 columns is not (a body paragraph).
    func testIndentedParagraphsContinueTheFootnote() {
        let blocks = parse("Text[^a] end.\n\n[^a]: first para\n\n    second para\n\nAfter.\n")
        XCTAssertEqual(bodyTexts(blocks), ["Text\u{00B9} end.", "After."])
        XCTAssertEqual(notes(blocks), ["1. first para", "second para"])
        XCTAssertEqual(notes(parse("P[^a]\n\n[^a]: note\n\n\n    after two blanks\n")), ["1. note", "after two blanks"])
        XCTAssertEqual(notes(parse("P[^a]\n\n[^a]: note\n\n\tafter tab\n")), ["1. note", "after tab"])

        let shallow = parse("P[^a] q[^b]\n\n[^a]: one\n  two-space\n\n  two-space para\n\n[^b]: B\n")
        XCTAssertEqual(bodyTexts(shallow), ["P\u{00B9} q\u{00B2}", "two-space para"])
        XCTAssertEqual(notes(shallow), ["1. one two-space", "2. B"])

        // An empty `[^a]:` takes an indented first line (GitHub `indented first`).
        XCTAssertEqual(notes(parse("Text[^a].\n\n[^a]:\n    indented first\n")), ["1. indented first"])
        // A hard break stays a line break (GitHub `line one<br>`): the
        // note's next line, at the note's text (the hang, D46).
        let broken = parse("P[^a]\n\n[^a]: line one  \n  hard break before\n")
        DrawnLines.assertBreaks(listed(broken), ["1. line one", "hard break before"], column: textColumn(broken, "line one"))
        // A code span may run over the soft break (GitHub `<code>code span</code>`).
        XCTAssertEqual(notes(parse("P[^a]\n\n[^a]: one `code\nspan` two\n")), ["1. one code span two"])
    }

    /// GitHub: a `[x]: url` line RIGHT UNDER `[^a]: note` is the footnote's
    /// text (`note⏎[x]: <a>https://example.com</a>`) and `[x]` stays
    /// literal; above the footnote, or after a blank line, it defines `x`.
    /// Before: it always defined `x`. Indented 4 under the footnote it is
    /// text as well; indented 4 after a blank line it defines `x` again.
    func testALinkDefinitionRightUnderAFootnoteIsItsText() {
        func shape(_ md: String) -> (body: String?, links: [String], notes: [String]?) {
            let blocks = parse(md)
            guard case .text(let attr) = blocks[0].content else { return (nil, [], notes(blocks)) }
            // The text's links; the reference's own link to its note (v1.17)
            // is `FootnoteLinksTests`'.
            let links = attr.runs.compactMap { run in
                FootnoteLinks.aim(ofLink: run.link) == nil ? run.link?.absoluteString : nil
            }
            return (text(blocks[0]), links, notes(blocks))
        }
        let under = shape("Text[^a] and [x].\n\n[^a]: note\n[x]: https://example.com\n")
        XCTAssertEqual(under.body, "Text\u{00B9} and [x].")
        XCTAssertEqual(under.links, [])
        XCTAssertEqual(under.notes, ["1. note [x]: https://example.com"])

        for md in ["Text[^a] and [x].\n\n[x]: https://example.com\n[^a]: note\n",
                   "Text[^a] and [x].\n\n[^a]: note\n\n[x]: https://example.com\n",
                   "Text[^a] and [x].\n\n[^a]: note\n\n    [x]: https://example.com\n"] {
            let shown = shape(md)
            XCTAssertEqual(shown.body, "Text\u{00B9} and x.", md)
            XCTAssertEqual(shown.links, ["https://example.com"], md)
            XCTAssertEqual(shown.notes, ["1. note"], md)
        }

        let indentedUnder = shape("Text[^a] and [x].\n\n[^a]: note\n    [x]: https://example.com\n")
        XCTAssertEqual(indentedUnder.links, [])
        XCTAssertEqual(indentedUnder.notes, ["1. note [x]: https://example.com"])

        // In a chain of footnotes it is the LAST one's text (GitHub d33).
        let chain = parse("P[^a]\n\n[^a]: note\n[^b]: other\n[x]: https://e.com\n\n[x] and[^b]\n")
        XCTAssertEqual(bodyTexts(chain), ["P\u{00B9}", "[x] and\u{00B2}"])
        XCTAssertEqual(notes(chain), ["1. note", "2. other [x]: https://e.com"])
    }

    /// GitHub: a block start ends the definition — a list item (any number),
    /// a heading, a rule, a fence, a quote, an HTML block, another footnote —
    /// and nothing is lazy after an EMPTY `[^a]:` (e41: `lazy after empty`
    /// is a body paragraph, the footnote is empty).
    func testABlockStartEndsTheFootnote() {
        func kinds(_ blocks: [MarkdownBlock]) -> [String] {
            blocks.dropLast().map { block in
                switch block.content {
                case .text(let attr): return "t:" + String(attr.characters).trimmingCharacters(in: .whitespacesAndNewlines)
                case .heading(let level, let title, _): return "h\(level):\(title)"
                case .codeBlock(let code, _): return "c:\(code)"
                case .blockquote(let content, _): return "q:\(content)"
                default: return "other"
                }
            }
        }
        let cases: [(String, [String])] = [
            ("P[^a]\n\n[^a]: note\n- list item\n", ["t:P\u{00B9}", "t:\u{2022} list item"]),
            ("P[^a]\n\n[^a]: note\n2. two\n", ["t:P\u{00B9}", "t:2. two"]),
            ("P[^a]\n\n[^a]: note\n# Heading\n", ["t:P\u{00B9}", "h1:Heading"]),
            ("P[^a]\n\n[^a]: note\n```\nfence\n```\n", ["t:P\u{00B9}", "c:fence"]),
            ("P[^a]\n\n[^a]: note\n> quote\n", ["t:P\u{00B9}", "q:quote"]),
            ("P[^a]\n\n[^a]: note\n<div>html</div>\n", ["t:P\u{00B9}", "t:<div>html</div>"]),
        ]
        for (md, expected) in cases {
            let blocks = parse(md)
            XCTAssertEqual(notes(blocks), ["1. note"], md)
            XCTAssertEqual(kinds(blocks), expected, md)
        }
        // `---` is a rule of the document, not a Setext underline of the note.
        let rule = parse("P[^a]\n\n[^a]: note\n---\n")
        XCTAssertEqual(notes(rule), ["1. note"])
        XCTAssertFalse(rule.contains { if case .heading = $0.content { return true }; return false })

        let empty = parse("P[^a]\n\n[^a]:\nlazy after empty\n")
        XCTAssertEqual(bodyTexts(empty), ["P\u{00B9}", "lazy after empty"])
        XCTAssertEqual(notes(empty), ["1."])

        // The next definition (GitHub `one`, `two`).
        XCTAssertEqual(notes(parse("Text[^a] [^b].\n\n[^a]: one\n[^b]: two\n")), ["1. one", "2. two"])
    }

    /// GitHub (f61): the duplicate `[^a]:` and its lazy line are dropped;
    /// the first definition is the footnote, `After.` a paragraph.
    func testADuplicateDefinitionTakesItsLinesAlong() {
        let blocks = parse("P[^a]\n\n[^a]: first\n[^a]: second\nlazy of the duplicate\n\nAfter.\n")
        XCTAssertEqual(bodyTexts(blocks), ["P\u{00B9}", "After."])
        XCTAssertEqual(notes(blocks), ["1. first"])
    }

    /// Source lines stay the document's: the blocks after a multi-line
    /// definition keep their original lines (section copy, Source Edit
    /// landing), the footnote list anchors to the last line.
    func testBlocksAfterAMultiLineDefinitionKeepTheirSourceLines() {
        let md = "Text[^a]\n\n[^a]: one\nlazy\n\n    more\n\n# After\n\nPara\n"
        let blocks = parse(md)
        XCTAssertEqual(blocks.map(\.sourceLine), [0, 7, 9, 10])
        XCTAssertEqual(text(blocks[2]), "Para")
        XCTAssertEqual(notes(blocks), ["1. one lazy", "more"])
        let toc = ToCEntry.entries(of: blocks)
        XCTAssertEqual(toc.map(\.sourceLine), [7])
    }

    // MARK: - Review fixes (gh api markdown, 2026-11-11)

    /// R1: a fence or indented code inside the footnote closes its
    /// paragraph — the next unindented line is the DOCUMENT's (GitHub
    /// `<p>Next paragraph line</p>`, `<p>Rest</p>`, `<p>lazy?</p>` after a
    /// heading in the footnote), but a lazy line after a list item in it
    /// stays (`<li>item in fn⏎lazy item text</li>`). Code is drawn
    /// literally: `x[^b]` in a footnote's code is no reference.
    func testNestedCodeOrHeadingClosesTheFootnoteParagraph() {
        let fence = parse("R[^1]\n\n[^1]: note\n    ```\n    code\n    ```\nNext paragraph line\n")
        XCTAssertEqual(bodyTexts(fence), ["R\u{00B9}", "Next paragraph line"])
        XCTAssertEqual(notes(fence), ["1. note", "code"])
        XCTAssertEqual(fence.map(\.sourceLine), [0, 6, 7], "the list anchors to the last line")

        let indented = parse("R[^1]\n\n[^1]: note\n\n        code\nRest\n")
        XCTAssertEqual(bodyTexts(indented), ["R\u{00B9}", "Rest"])
        XCTAssertEqual(notes(indented), ["1. note", "code"])

        let heading = parse("R[^1]\n\n[^1]: note\n    # Head in fn\nlazy?\n")
        XCTAssertEqual(bodyTexts(heading), ["R\u{00B9}", "lazy?"])

        let item = parse("R[^1]\n\n[^1]: note\n    - item in fn\nlazy item text\n")
        XCTAssertEqual(bodyTexts(item), ["R\u{00B9}"])
        XCTAssertEqual(notes(item), ["1. note", "- item in fn lazy item text"])

        // An unindented line inside the footnote's open fence ends it
        // (GitHub `<p>not indented inside fence`).
        let open = parse("R[^1]\n\n[^1]: note\n    ```\n    code\nnot indented inside fence\n")
        XCTAssertEqual(bodyTexts(open), ["R\u{00B9}", "not indented inside fence"])
        XCTAssertEqual(notes(open), ["1. note", "code"])

        let code = parse("R[^1]\n\n[^1]: note\n    ```\n    x[^b] *code*\n      indented\n    ```\n\n[^b]: B\n")
        // Each code line a drawn line of its own (one paragraph, as hard
        // breaks), the indentation kept.
        let drawn = listed(code)
        XCTAssertEqual(drawn.map(\.text), ["1. note", "x[^b] *code*", "indented"])
        XCTAssertNotEqual(drawn[0].paragraph, drawn[1].paragraph)
        XCTAssertEqual(drawn[1].paragraph, drawn[2].paragraph, "\(drawn)")
        XCTAssertGreaterThan(drawn[2].x, drawn[1].x, "the indentation kept: \(drawn)")
    }

    /// An ATX line is read by ONE rule wherever it stands
    /// (`MarkdownBlockParser.atxHeading`, rev-t5a 4): one to three columns
    /// in, hashes alone too. In a note (`<p>note<br>## h<br>lazy</p>`: eight
    /// columns are the note's text; `<p>note</p><h2></h2>` then `<p>lazy</p>`:
    /// an empty heading ends the note's paragraph), in the joining the
    /// numbering reads (`` `x⏎  ## h [^a]` `` is a paragraph and a heading,
    /// `<h2>h <sup>2</sup>`</h2>`, so the reference in the heading counts),
    /// and in the renderer's own pair, the joining and the line drawing
    /// (`para⏎  ## h`: two lines, the second a heading).
    func testEveryReaderOfAnATXLineReadsTheParsersRule() throws {
        XCTAssertEqual(notes(parse("R[^a]\n\n[^a]: note\n        ## h\nlazy")), ["1. note ## h lazy"])
        let empty = parse("R[^a]\n\n[^a]: note\n    ##\nlazy")
        XCTAssertEqual(notes(empty)?.first, "1. note")
        XCTAssertTrue(bodyTexts(empty).contains("lazy"), "\(bodyTexts(empty))")
        XCTAssertEqual(notes(parse("Ref[^b]\n\n`x\n  ## h [^a]`\n\n[^a]: A\n[^b]: B")), ["1. B", "2. A"])

        let renderer = MarkdownRenderer(theme: theme)
        let drawn = try NSAttributedString(renderer.render("para\n  ## h ##"), including: \.appKit)
        XCTAssertEqual(drawn.string.trimmingCharacters(in: .newlines), "para\nh")
        let title = (drawn.string as NSString).range(of: "h", options: .backwards).location
        let font = try XCTUnwrap(drawn.attribute(.font, at: title, effectiveRange: nil) as? NSFont)
        XCTAssertEqual(font.pointSize, renderer.headerFontSize(level: 2))
    }

    /// R2: a definition inside a list item counts its 4 columns from the
    /// item's content (GitHub: `Para of item` is the item's second `<p>`;
    /// under `- Item`, `indented 6` is the footnote's). At the top level a
    /// definition indented 2 still goes on at 4 (`four`, `six`).
    func testADefinitionInAListItemGoesOnFromTheItemsContent() {
        let md = "1.  Item[^1]\n\n    [^1]: note\n\n    Para of item\n\nEnd\n"
        let blocks = parse(md)
        XCTAssertEqual(notes(blocks), ["1. note"])
        let shown = bodyTexts(blocks).joined(separator: "|")
        XCTAssertTrue(shown.contains("Para of item"), shown)
        // Source lines: the item's paragraph is the item's (line 0, or its
        // own line 4 if the list draws it as a row), never the definition's.
        let item = blocks.first { text($0)?.contains("Para of item") == true }
        XCTAssertTrue([0, 4].contains(item?.sourceLine ?? -1), "\(String(describing: item?.sourceLine))")
        XCTAssertEqual(blocks.map(\.sourceLine), blocks.map(\.sourceLine).sorted())
        XCTAssertEqual(blocks.first { text($0) == "End" }?.sourceLine, 6)

        let bullet = parse("- Item[^1]\n\n  [^1]: note\n  lazy\n\n      indented 6\n\n  Para of item\n\nEnd\n")
        XCTAssertEqual(notes(bullet), ["1. note lazy", "indented 6"])
        XCTAssertTrue(bodyTexts(bullet).joined(separator: "|").contains("Para of item"))

        XCTAssertEqual(notes(parse("R[^a]\n\n  [^a]: note\n\n    four\n\n      six\n")), ["1. note", "four", "six"])
    }

    /// A definition at the margin after a list whose sub-list starts left of
    /// its parent's text (`  - x` under `1. a`) closes every item: it is a
    /// top-level definition and goes on at 4 columns (`four`), as on GitHub
    /// and before the one list tree (T5j, 1.17).
    func testADefinitionAtTheMarginAfterAShortSubListGoesOnAtFour() {
        let blocks = parse("Ref[^n].\n\n1. a\n  - x\n\n[^n]: note\n\n    four\n")
        XCTAssertEqual(notes(blocks), ["1. note", "four"])
        XCTAssertFalse(bodyTexts(blocks).joined(separator: "|").contains("four"), bodyTexts(blocks).description)
    }

    /// RECORDED LIMIT (1.17, T5j review finding 2): `  - x` two columns
    /// under `1.` (short of its text) is drawn nested under it, so `1.`
    /// stays open (`ListNesting`, one tree) and `   [^n]: note` at its
    /// text is a definition IN item 1: it goes on at 3 + 4 columns, and
    /// `    four` (one column past the item's text) is item 1's paragraph.
    /// GitHub and QuickMD before 1.17 had ended the numbered list at
    /// `  - x` (CommonMark), read the definition at the top level and kept
    /// `four` in the note. Restoring that needs a second view of which
    /// items CommonMark closed, the second tree T5j removed. No word is
    /// lost: `four` is drawn in the item.
    func testRecordedLimitADefinitionAtTheTextOfAParentKeptOpenGoesOnFromThatText() {
        let blocks = parse("Ref[^n].\n\n1. a\n  - x\n\n   [^n]: note\n\n    four\n")
        XCTAssertEqual(notes(blocks), ["1. note"])
        XCTAssertTrue(bodyTexts(blocks).joined(separator: "|").contains("four"), bodyTexts(blocks).description)
    }

    /// R3: references are read as the renderer reads a paragraph, soft
    /// breaks joined — a code span over a line break hides `[^a]` (GitHub
    /// `<code>code [^a]</code> and{b=1}`, only B listed). Strikethrough and
    /// strong emphasis do not hide one (GitHub `{a=1}`, `{b=2}`, `{c=3}`).
    func testAReferenceInACodeSpanOverALineBreakIsNone() {
        let blocks = parse("A `code\n[^a]` and[^b].\n\n[^a]: A\n[^b]: B\n")
        XCTAssertEqual(bodyTexts(blocks), ["A code [^a] and\u{00B9}."])
        XCTAssertEqual(notes(blocks), ["1. B"])
        XCTAssertEqual(notes(parse("A ~~x\n[^a]~~ and[^b] ***y\n[^c]***\n\n[^a]: A\n[^b]: B\n[^c]: C\n")),
                       ["1. A", "2. B", "3. C"])
    }

    /// R4: the references inside a DUPLICATE definition, which is never
    /// shown, count for nothing (v1.17 T2d; GitHub counts them where the
    /// duplicate stands, `X{b=3} Y{c=2}`, and 1.16 did): `Ref{a=1}`,
    /// `X{b=2} Y{c=3}`.
    func testReferencesInADuplicateDefinitionCountForNothing() {
        let blocks = parse("Ref[^a].\n\n[^a]: A\n[^a]: dup see[^c]\n\nX[^b] Y[^c]\n\n[^b]: B\n[^c]: C\n")
        XCTAssertEqual(bodyTexts(blocks), ["Ref\u{00B9}.", "X\u{00B2} Y\u{00B3}"])
        XCTAssertEqual(notes(blocks), ["1. A", "2. B", "3. C"])
    }

    /// R5: after a link definition at the footnote's start a lazy line is
    /// still the footnote's (GitHub: footnote `lazy`; with text before it,
    /// `note` + `lazy` and `x` defined).
    func testALazyLineAfterALinkDefinitionInTheFootnote() {
        let empty = parse("R[^1]\n\n[^1]:\n    [x]: http://e.x\nlazy\n")
        XCTAssertEqual(bodyTexts(empty), ["R\u{00B9}"])
        XCTAssertEqual(notes(empty), ["1. lazy"])
        let after = parse("R[^1] [x]\n\n[^1]: note\n\n    [x]: http://e.x\nlazy\n")
        XCTAssertEqual(bodyTexts(after), ["R\u{00B9} x"])
        XCTAssertEqual(notes(after), ["1. note", "lazy"])
    }

    /// R6: a definition that interrupts a paragraph ends it (GitHub
    /// `<p>Para A{1=1}</p><hr>`; `<p>Para</p><ol start="1984">`; after an
    /// empty `[^a]:`, `<p>Para</p><p>more</p>`). Before: `---` made
    /// "Para A" a Setext heading, `1984. y` and `more` joined "Para".
    func testADefinitionBetweenParagraphLinesEndsTheParagraph() {
        let rule = parse("Para A[^1]\n[^1]: note\n---\n")
        XCTAssertFalse(rule.contains { if case .heading = $0.content { return true }; return false })
        XCTAssertEqual(text(rule[0]), "Para A\u{00B9}")
        XCTAssertEqual(rule[0].sourceLine, 0)
        XCTAssertEqual(notes(rule), ["1. note"])

        let item = parse("Para\n[^1]: x\n1984. y\n\nR[^1]\n")
        XCTAssertEqual(text(item[0]), "Para")
        XCTAssertEqual(item[1].sourceLine, 2)
        XCTAssertTrue(text(item[1])?.contains("y") == true && text(item[1])?.contains("Para") == false)

        let empty = parse("Para\n[^a]:\nmore\n\nR[^a]\n")
        XCTAssertEqual(bodyTexts(empty), ["Para", "more", "R\u{00B9}"])
        XCTAssertEqual(empty.map(\.sourceLine), [0, 2, 4, 5], "the list anchors to the last line")

        // `===` under the definition is its lazy text (GitHub `x⏎===`).
        XCTAssertEqual(notes(parse("Para[^1]\n[^1]: x\n===\n")), ["1. x ==="])
    }

    /// The scan that numbers footnotes follows `tryParseFootnoteRef`: only
    /// defined labels, escapes and code skipped, normalised labels.
    func testFootnoteReferenceScan() {
        let defined: Set<String> = ["a", "b", "ss"]
        XCTAssertEqual(FootnoteReferenceScan.labels(in: "x[^B] `[^a]` \\[^a] [^ẞ] [^zz] [^a]", defined: defined),
                       ["b", "ss", "a"])
        XCTAssertEqual(FootnoteReferenceScan.labels(in: "[^a]", defined: []), [])
        XCTAssertEqual(FootnoteReferenceScan.labels(in: "[^] [^", defined: defined), [])
        // CommonMark code spans: a run closes at the next run of its length.
        XCTAssertEqual(FootnoteReferenceScan.labels(in: "`x [^a]` ``y`` [^b] ``` [^ss]", defined: defined), ["b", "ss"])
        XCTAssertEqual(FootnoteReferenceScan.labels(in: "`` [^a] ` [^b] ``", defined: defined), [])
        XCTAssertEqual(FootnoteReferenceScan.labels(in: "\\`[^a]`", defined: defined), ["a"])
        // Emphasis does not hide a reference.
        XCTAssertEqual(FootnoteReferenceScan.labels(in: "~~x [^a]~~ ***[^b]***", defined: defined), ["a", "b"])
        // Many `[^` and no `]` (one forward search, not one per `[^`), and
        // a long label.
        XCTAssertEqual(FootnoteReferenceScan.labels(in: String(repeating: "[^a", count: 50_000), defined: defined), [])
        let long = String(repeating: "x", count: 1200)
        XCTAssertEqual(FootnoteReferenceScan.labels(in: "[^\(long)] [^a]", defined: [long, "a"]), [long, "a"])
    }

    // MARK: - A note's inline look (S2, 1.17)

    /// The footnote list's attributed text (the synthetic last block).
    private func noteList(_ markdown: String, theme: MarkdownTheme, fontScale: CGFloat = 1) -> AttributedString? {
        guard let last = MarkdownBlockParser(theme: theme, fontScale: fontScale).parse(markdown).last,
              case .text(let attributed) = last.content,
              String(attributed.characters).hasPrefix("─") else { return nil }
        return attributed
    }

    private struct RunLook {
        let size: CGFloat, bold: Bool, slanted: Bool, code: Bool, link: Bool, underlined: Bool, secondary: Bool
    }

    /// The look of the run that holds `word`, by role: size, bold (trait or
    /// weight), slanted (italic trait or a skew matrix), code chip, link.
    private func look(of word: String, in text: AttributedString, theme: MarkdownTheme) throws -> RunLook {
        let run = try XCTUnwrap(text.runs.first { String(text[$0.range].characters).contains(word) }, word)
        let font = try XCTUnwrap(run[AttributeScopes.AppKitAttributes.FontAttribute.self], word)
        let traits = font.fontDescriptor.object(forKey: .traits) as? [NSFontDescriptor.TraitKey: Any]
        let weight = traits?[.weight] as? CGFloat ?? 0
        XCTAssertNotNil(run.font, "\(word): SwiftUI scope")
        let colour = run[AttributeScopes.AppKitAttributes.ForegroundColorAttribute.self]?.usingColorSpace(.sRGB)
        let secondary = NSColor(theme.secondaryTextColor).usingColorSpace(.sRGB)
        return RunLook(size: font.pointSize,
                       bold: font.fontDescriptor.symbolicTraits.contains(.bold) || weight >= NSFont.Weight.semibold.rawValue,
                       slanted: font.fontDescriptor.symbolicTraits.contains(.italic) || font.textTransform.m21 != 0,
                       code: run[AttributeScopes.AppKitAttributes.BackgroundColorAttribute.self] != nil,
                       link: run.link != nil,
                       underlined: run[AttributeScopes.AppKitAttributes.UnderlineStyleAttribute.self] != nil,
                       secondary: colour.map { c in secondary.map {
                           abs(c.redComponent - $0.redComponent) + abs(c.greenComponent - $0.greenComponent)
                               + abs(c.blueComponent - $0.blueComponent) < 0.01 } ?? false } ?? false)
    }

    /// A note's text goes through the paragraph's inline pass and keeps what
    /// it found — emphasis, bold, code (monospaced on its chip), links —
    /// at the list's size (12 pt × zoom, code 13/14 of it) in the list's
    /// colour role. Until 1.17 (and in 1.16) every run was set in the plain
    /// body font: `*important*` and `**bold**` read as plain text.
    func testANoteKeepsItsEmphasisBoldCodeAndLinks() throws {
        let markdown = "Text[^1].\n\n[^1]: Plain *important* and **strong** and `code` and [a link](https://example.com) end.\n"
        for family in [nil, "Georgia", "Hiragino Sans"] as [String?] {
            let theme = MarkdownTheme.cached(for: .light).resolvingFonts(defaults: DocumentFonts(body: family))
            for scale in [1.0, 1.5] as [CGFloat] {
                let list = try XCTUnwrap(noteList(markdown, theme: theme, fontScale: scale))
                let label = "\(family ?? "system") @\(scale)"
                let plain = try look(of: "Plain", in: list, theme: theme)
                XCTAssertEqual(plain.size, 12 * scale, accuracy: 0.001, label)
                XCTAssertFalse(plain.bold || plain.slanted || plain.code, label)
                XCTAssertTrue(plain.secondary, label)
                let important = try look(of: "important", in: list, theme: theme)
                XCTAssertTrue(important.slanted, "\(label): emphasis")
                XCTAssertFalse(important.bold, label)
                XCTAssertEqual(important.size, 12 * scale, accuracy: 0.001, label)
                let strong = try look(of: "strong", in: list, theme: theme)
                XCTAssertTrue(strong.bold, "\(label): bold")
                XCTAssertFalse(strong.slanted, label)
                let code = try look(of: "code", in: list, theme: theme)
                XCTAssertTrue(code.code, "\(label): code chip")
                XCTAssertEqual(code.size, 12 * scale * 13 / 14, accuracy: 0.001, "\(label): code at 13/14")
                let link = try look(of: "a link", in: list, theme: theme)
                XCTAssertTrue(link.link && link.underlined, "\(label): link")
                XCTAssertEqual(link.size, 12 * scale, accuracy: 0.001, label)
                // The number keeps its own look.
                let number = try look(of: "1. ", in: list, theme: theme)
                XCTAssertTrue(number.bold, label)
                XCTAssertEqual(number.size, 12 * scale, accuracy: 0.001, label)
            }
        }
    }

    /// The characters do not change (search, selection, copy and the
    /// numbering read them), and the list measures as the view lays it out.
    func testANotesLookChangesNoCharacters() throws {
        let blocks = parse("A[^a] b[^b].\n\n[^a]: *one* **two** `three`\n[^b]: [four](u) ~~five~~\n")
        XCTAssertEqual(notes(blocks), ["1. one two three", "2. four five"])
        guard case .text(let list)? = blocks.last?.content else { return XCTFail("no list") }
        let ns = try NSAttributedString(list, including: \.appKit)
        let view = NSTextView(frame: NSRect(x: 0, y: 0, width: 300, height: 10))
        view.configureForSelfSizing()
        view.textStorage?.setAttributedString(ns)
        view.layoutManager?.ensureLayout(for: view.textContainer!)
        XCTAssertEqual(ceil(view.layoutManager!.usedRect(for: view.textContainer!).height),
                       BlockHeightMeasurer.exactHeight(text: ns, width: 300))
    }

    // MARK: - Display formulas in a note (v1.17, T5c)

    /// The list's lines after the rule, as the converter reads them: a
    /// display formula line as `display: <its LaTeX>` (`DisplayMathAttribute`,
    /// line breaks as ⏎), a line with an inline formula marked `{inline}`;
    /// without the notes' ↩ (`FootnoteLinks.removingBackLinks`), which has
    /// its own tests.
    private func shownNotes(_ markdown: String) throws -> [String] {
        guard case .text(let drawn)? = parse(markdown).last?.content else { return [] }
        let list = FootnoteLinks.removingBackLinks(drawn)
        var lines: [String] = []
        let characters = list.characters
        var start = list.startIndex
        while start < list.endIndex {
            let end = characters[start...].firstIndex(of: "\n") ?? list.endIndex
            let line = list[start..<end]
            if let latex = line.runs.compactMap({ $0[DisplayMathAttribute.self] }).first {
                lines.append("display: " + latex.replacingOccurrences(of: "\n", with: "⏎"))
            } else {
                let inline = line.runs.contains { $0[InlineFormulaAttribute.self] != nil }
                lines.append(String(line.characters) + (inline ? " {inline}" : ""))
            }
            guard end < list.endIndex else { break }
            start = characters.index(after: end)
        }
        return Array(lines.dropFirst())
    }

    /// QuickMD's own behaviour (owner's decision O1, 2026-11-26): a
    /// paragraph of a note made only of `$$…$$` formulas shows each as a
    /// display formula on a line of its own — the rule a quote follows
    /// (`quotedBodyLines`, read on the raw lines). GitHub draws none of it
    /// (`gh api markdown -f mode=gfm`, 2026-11-27: inside a footnote nothing
    /// is math, `<p>See</p><p>$$<br>x^2<br>$$ ↩</p>`). Before 1.17: an in-text
    /// `$$a+b$$` paragraph was an inline formula and `$$⏎…⏎$$` raw text
    /// (`$$ \frac{a+b}{c} = d $$`).
    func testANotesFormulaParagraphIsADisplayFormula() throws {
        let cases: [(String, [String])] = [
            // In the text: an inline formula, as in any paragraph.
            ("T[^1]\n\n[^1]: text $$x^2$$ more\n", ["1. text $$x^2$$ more {inline}"]),
            // `$$` lines in an indented paragraph of the note.
            ("T[^1]\n\n[^1]: See\n\n    $$\n    \\frac{a+b}{c} = d\n    $$\n",
             ["1. See", "display: \\frac{a+b}{c} = d"]),
            // Two formulas: two paragraphs, or one paragraph of two.
            ("T[^1]\n\n[^1]: Two\n\n    $$a+b$$\n\n    $$c+d$$\n", ["1. Two", "display: a+b", "display: c+d"]),
            ("T[^1]\n\n[^1]: Two\n\n    $$a+b$$\n    $$c+d$$\n", ["1. Two", "display: a+b", "display: c+d"]),
            // An inline formula beside one.
            ("T[^1]\n\n[^1]: inline $y^2$ here\n\n    $$x^2$$\n", ["1. inline $y^2$ here {inline}", "display: x^2"]),
            // A note that is only a formula: its number on a line of its own.
            ("T[^1]\n\n[^1]: $$x^2 + y^2 = z^2$$\n", ["1. ", "display: x^2 + y^2 = z^2"]),
            ("T[^1]\n\n[^1]:\n    $$\n    x^2\n    $$\n", ["1. ", "display: x^2"]),
            // A LaTeX `\\` at a line's end stays LaTeX (raw lines, not joined).
            ("T[^1]\n\n[^1]: See\n\n    $$\n    a \\\\\n    b\n    $$\n", ["1. See", "display: a \\\\⏎b"]),
            // `$$` lines sharing a paragraph with text stay text (as in a quote).
            ("T[^1]\n\n[^1]: Text\n    $$\n    x\n    $$\n", ["1. Text $$ x $$"]),
            // A code block in a note is code: drawn literally, never a formula.
            ("T[^1]\n\n[^1]: Code:\n\n    ```\n    $$x$$\n    ```\n", ["1. Code:", "$$x$$"]),
        ]
        for (markdown, expected) in cases {
            XCTAssertEqual(try shownNotes(markdown), expected, markdown)
        }
    }

    /// Definitions written one under another under a list item are each a
    /// note, as at the top level: a line left of the open note's text is
    /// that note's lazy text only when no definition starts on it, counted
    /// from the note's own container (`FootnoteDefinitionBody.take`). Since
    /// fix/parser-small counted it from the margin, the second of two
    /// aligned definitions under an item was the first one's text
    /// (`x¹[^b]`, one note "A [^b]: B"; the release and GitHub: `x¹²`).
    func testAlignedFootnoteDefinitionsUnderAnItemAreEachANote() {
        for markdown in ["x[^a][^b]\n\n- i\n  - j\n\n    [^a]: A\n    [^b]: B",
                         "x[^a][^b]\n\n- i\n\n    [^a]: A\n    [^b]: B",
                         "x[^a][^b]\n\n1.  i\n\n    [^a]: A\n    [^b]: B",
                         "x[^a][^b]\n\n- i\n  [^a]: A\n    [^b]: B"] {
            let shown = drawnBlocks(markdown)
            XCTAssertEqual(shown.first, "x¹²", markdown.debugDescription)
            XCTAssertEqual(shown.last, String(repeating: "─", count: 32) + "\n1. A\n2. B", markdown.debugDescription)
        }
        // The other readers of a line under an item's note or paragraph
        // count from the item too (checked in the review: as the release).
        let note = String(repeating: "─", count: 32) + "\n1. A"
        for markdown in ["x[^a]\n\n- i\n  - j\n\n    para\n    [^a]: A",
                         "x[^a]\n\n- i\n  - j\n\n    > q\n    [^a]: A",
                         "x[^a]\n\n- i\n  - j\n\n    [y]:\n    [^a]: A\n\n[y]",
                         "x[^a]\n\n> - i\n>   - j\n>\n>     para\n>     [^a]: A"] {
            let shown = drawnBlocks(markdown)
            XCTAssertEqual(shown.first, "x¹", markdown.debugDescription)
            XCTAssertEqual(shown.last, note, markdown.debugDescription)
        }
        let lazy = drawnBlocks("x[^a][^b]\n\n- i\n  - j\n\n    [^a]: A\n    lazy\n    [^b]: B")
        XCTAssertEqual(lazy.last, String(repeating: "─", count: 32) + "\n1. A lazy\n2. B")
    }

    /// A definition's text column counts only while the lines reach it: the
    /// first line after a blank one left of it ends it, so an indented
    /// footnote definition under a later paragraph is that paragraph's lazy
    /// text (`x [^1]: n`, as without the list above), not a note.
    func testADefinitionsColumnEndsWithItsLines() {
        XCTAssertEqual(drawnBlocks("Term\n:   def\n\nx\n    [^1]: n\n\ny[^1]").dropFirst().first, "x [^1]: n")
        XCTAssertEqual(drawnBlocks("Term\n: def\n\nx\n    [^1]: n\n\ny[^1]").dropFirst().first, "x [^1]: n")
        XCTAssertEqual(drawnBlocks("x\n    [^1]: n\n\ny[^1]").first, "x [^1]: n", "without the list")
        // Still the definition's while its lines reach it.
        XCTAssertEqual(drawnBlocks("x[^1]\n\nTerm\n:   def\n    more\n    [^1]: n").last,
                       String(repeating: "─", count: 32) + "\n1. n")
    }

    /// A hidden comment changes nothing around it: among a definition's
    /// lines a line of nothing but a comment (one line or several) is read
    /// through, so each document draws as its twin without the comment —
    /// right under the definition a note, after a blank line indented code,
    /// after a blank line and text at the margin that text's lazy line.
    /// rev-p4: the comment counted as a line of text above, which made the
    /// second and third shapes a note and the last one a note too. Under an
    /// item the comment at the margin ends the list, as for every line after
    /// it (`- a⏎<!-- c -->⏎  b` draws b outside the item; GitHub): the
    /// footnote's line is top-level indented code there, as in the release.
    func testAHiddenCommentAmongADefinitionsLinesChangesNothing() {
        let note = ["Term\n    def", "y¹", String(repeating: "─", count: 32) + "\n1. n"]
        let code = ["Term\n    def", "code: [^1]: n", "y[^1]"]
        let twins: [(String, [String])] = [
            ("Term\n:   def\n<!-- c -->\n    [^1]: n\n\ny[^1]", note),
            ("Term\n:   def\n<!--\nc\n-->\n    [^1]: n\n\ny[^1]", note),
            ("Term\n:   def\n\n<!-- c -->\n    [^1]: n\n\ny[^1]", code),
            ("Term\n:   def\n\n<!--\nc\n-->\n    [^1]: n\n\ny[^1]", code),
            ("Term\n:   def\n\n<!-- c -->\nx\n    [^1]: n\n\ny[^1]", ["Term\n    def", "x [^1]: n", "y[^1]"]),
        ]
        for (markdown, expected) in twins {
            XCTAssertEqual(drawnBlocks(markdown).filter { !$0.isEmpty }, expected, markdown.debugDescription)
            // The twin without the comment draws the same.
            let without = markdown.replacingOccurrences(of: "<!-- c -->\n", with: "")
                .replacingOccurrences(of: "<!--\nc\n-->\n", with: "")
            XCTAssertEqual(drawnBlocks(without).filter { !$0.isEmpty }, expected, without.debugDescription)
        }
        XCTAssertEqual(drawnBlocks("- a\n<!-- c -->\n    [^1]: n\n\ny[^1]").filter { !$0.isEmpty },
                       ["• a", "code: [^1]: n", "y[^1]"])
    }

    /// The line above a definition's line, past the hidden comments, is one
    /// lookup however long the run of comments is: rev-p4 measured the walk
    /// back over the run, asked once per comment line, at 7.5 s for 20 000
    /// one-line comments under a definition (0.6 s in the release). Both
    /// comment forms; linear work costs ~8x at 8n, the walk 30-40x here.
    func testALongRunOfHiddenCommentsUnderADefinitionCostsLinearTime() {
        for (comment, small) in [("<!-- c -->\n", 2_000), ("<!--\nc\n-->\n", 1_000)] {
            let cost = CostScaling.compare(small: small, limit: 24) { n in
                let markdown = "Term\n: def\n" + String(repeating: comment, count: n)
                return { _ = MarkdownBlockParser(theme: self.theme).parse(markdown) }
            }
            XCTAssertLessThanOrEqual(cost.ratio, 24, "\(comment.debugDescription): \(cost)")
        }
    }

    /// A note's lazy lines cost linear time: each one was taken by a copy
    /// of the open note, which copied the note's lines every line — 0.8 s
    /// for 20 000 plain lazy lines, 3.7 s for 40 000 `<br>` lines (rev-p5),
    /// in the parse and in the definition list's reading alike (a `<br>`
    /// line is taken by the same step). Linear work costs ~8x at 8n, the
    /// copies ~25x here.
    func testANoteWithManyLazyLinesCostsLinearTime() {
        for inList in [false, true] {
            let line = "more text of the note\n"
            let cost = CostScaling.compare(small: 3_000, limit: 16) { n in
                let note = "[^1]: a\n" + String(repeating: line, count: n)
                let markdown = inList ? "Term\n: def[^1]\n\n" + note : "x[^1]\n\n" + note
                return { _ = MarkdownBlockParser(theme: self.theme).parse(markdown) }
            }
            XCTAssertLessThanOrEqual(cost.ratio, 16, "\(line.debugDescription) \(inList): \(cost)")
        }
    }

    /// The sweep behind the pin above: three definitions written one under
    /// another at every indent 0…8 under every container — the top level,
    /// an item, a nested item, an ordered item whose text is 4 columns in,
    /// a quote, a quote in an item, an alert, a definition list's
    /// definition. Wherever the rule calls the first line a definition
    /// (within three columns of the deepest container its indent reaches,
    /// `startsWithinContainer`; generated here, not written by hand) all
    /// three are notes, listed and numbered as the release (360b46b) lists
    /// them: "x¹²³" and notes 1-3.
    func testDefinitionsOneUnderAnotherAreEachANoteUnderEveryContainer() {
        // name, the lines before the definitions, each definition line's
        // prefix, and the content columns (after the prefix) from outer to
        // inner a definition's indent may reach.
        let containers: [(String, String, String, [Int])] = [
            ("top level", "", "", [0]),
            ("item", "- i\n\n", "", [0, 2]),
            ("nested item", "- i\n  - j\n\n", "", [0, 2, 4]),
            ("ordered item, text at 4", "1.  i\n\n", "", [0, 4]),
            ("quote", "> q\n>\n", "> ", [0]),
            ("quote in an item", "- i\n\n  > q\n  >\n", "  > ", [0]),
            ("alert", "> [!NOTE]\n> a\n>\n", "> ", [0]),
            // Right under the definition: after a blank line, its text
            // indented 4+ is code (a recorded limit), not its paragraph. (The
            // release lost the second and third note at 4 and 5 here too.)
            ("definition list", "Term\n: def\n", "", [0, 2]),
        ]
        var checked = 0
        for (name, head, prefix, columns) in containers {
            for indent in 0...8 {
                let owner = columns.last { $0 <= indent } ?? 0
                guard MarkdownBlockParser.startsWithinContainer(String(repeating: " ", count: indent) + "[^a]: A",
                                                                containerColumn: owner) else { continue }
                let pad = prefix + String(repeating: " ", count: indent)
                let markdown = "x[^a][^b][^c]\n\n" + head + pad + "[^a]: A\n" + pad + "[^b]: B\n" + pad + "[^c]: C"
                let shown = drawnBlocks(markdown)
                XCTAssertEqual(shown.first, "x¹²³", "\(name), indent \(indent): \(markdown.debugDescription)")
                XCTAssertEqual(shown.last, String(repeating: "─", count: 32) + "\n1. A\n2. B\n3. C",
                               "\(name), indent \(indent): \(markdown.debugDescription)")
                checked += 1
            }
        }
        XCTAssertGreaterThan(checked, 30)
    }

    /// Every block as drawn (the measurer's string), without the footnote
    /// back links and word joiners, trimmed; a code block as "code: …".
    private func drawnBlocks(_ markdown: String) -> [String] {
        let blocks = MarkdownBlockParser(theme: theme).parse(markdown)
        let measured = BlockHeightMeasurer.measure(blocks: blocks, theme: theme, fontScale: 1, contentWidth: 700,
                                                   math: nil)
        return blocks.map { block in
            if case .codeBlock(let code, _) = block.content { return "code: " + code }
            return FootnoteLinks.removingBackLinks(measured.converted[block.id].map { AttributedString($0) }
                ?? AttributedString()).characters.map(String.init).joined()
                .replacingOccurrences(of: "\u{2060}", with: "")
                .trimmingCharacters(in: .whitespaces)
        }
    }

    /// A footnote definition starts only within three columns of its
    /// container (GFM, as every block start): four or more columns in it is
    /// a paragraph's lazy text — `[^n]` then undefined, its reference as
    /// written — or indented code without a paragraph. Until fix/parser-
    /// small any indent was a definition: `a⏎␣␣␣␣[^n]: N⏎b` drew "a" and the
    /// note "N b" (the paragraph's next line taken as its text), and its
    /// quote twin a quote "a", indented code "[^n]: N" and a quote "b" (the
    /// passes disagreed: the lazy-line rule took the line as a block start,
    /// the pre-pass as no definition). Unchanged: 1-3 columns at the top
    /// level, a definition at a list item's text (indented under it), the
    /// definition's own indented lines, indented code before it. Among a
    /// definition list's lines the container is the last definition's
    /// text (`: def` → column 2, `:   def` → 4): up to three columns past
    /// it a note, as before; further in the definition's lazy text. On a
    /// quote line the container is the quote's content, or its item's text:
    /// further in, the line reads as its indented-code twin does (and so
    /// does a link definition there, which was taken at any indent too).
    func testAFootnoteDefinitionStartsWithinThreeColumnsOfItsContainer() {
        let theme = MarkdownTheme.cached(for: .light)
        func drawn(_ markdown: String) -> [String] {
            let blocks = MarkdownBlockParser(theme: theme).parse(markdown)
            let measured = BlockHeightMeasurer.measure(blocks: blocks, theme: theme, fontScale: 1, contentWidth: 700,
                                                       math: nil)
            return blocks.map { block in
                if case .codeBlock(let code, _) = block.content { return "code: " + code }
                return FootnoteLinks.removingBackLinks(measured.converted[block.id].map { AttributedString($0) }
                    ?? AttributedString()).characters.map(String.init).joined()
                    .replacingOccurrences(of: "\u{2060}", with: "")
                    .trimmingCharacters(in: .whitespaces)
            }
        }
        let rule = String(repeating: "─", count: 32)
        let cases: [(String, [String])] = [
            ("a\n    [^n]: N\nb\n\nc[^n]", ["a [^n]: N b", "c[^n]"]),
            ("> a\n    [^n]: N\n> b\n\nc[^n]", ["a [^n]: N b", "c[^n]"]),
            ("x\n\n    [^n]: N\n\nc[^n]", ["x", "code: [^n]: N", "c[^n]"]),
            ("\n    [^n]: N", ["code: [^n]: N"]),
            ("   [^n]: N\n\nc[^n]", ["c¹", rule + "\n1. N"]),
            ("a\n   [^n]: N\nb\n\nc[^n]", ["a", "c¹", rule + "\n1. N b"]),
            ("- a\n\n  [^n]: N\n\nc[^n]", ["• a", "c¹", rule + "\n1. N"]),
            ("- a\n    [^n]: N\n\nc[^n]", ["• a", "c¹", rule + "\n1. N"]),
            ("- a\n\n      [^n]: N\n\nc[^n]", ["• a", "code: [^n]: N", "c[^n]"]),
            ("[^n]: first\n    more\n\nc[^n]", ["c¹", rule + "\n1. first more"]),
            ("Term\n: def\n     [^n]: N\n\nc[^n]", ["Term\n    def", "c¹", rule + "\n1. N"]),
            ("Term\n: def\n      [^n]: N\n\nc[^n]", ["Term\n    def [^n]: N", "c[^n]"]),
            ("Term\n:   def\n      [^n]: N\n\nc[^n]", ["Term\n    def", "c¹", rule + "\n1. N"]),
            ("- a\n  Term\n  : def\n       [^n]: N\n\nc[^n]", ["• a", "Term\n    def", "c¹", rule + "\n1. N"]),
            ("- a\n  Term\n  : def\n        [^n]: N\n\nc[^n]", ["• a", "Term\n    def [^n]: N", "c[^n]"]),
        ]
        for (markdown, expected) in cases {
            XCTAssertEqual(drawn(markdown), expected, markdown.debugDescription)
        }
        let quoted: [(String, [String])] = [
            ("> a\n>     [^n]: N\n\nc[^n]", ["a [^n]: N", "c[^n]"]),
            (">    [^n]: N\n\nc[^n]", ["c¹", rule + "\n1. N"]),
            ("> - a\n>     [^n]: N\n\nc[^n]", ["• a", "c¹", rule + "\n1. N"]),
            ("> - a\n>   [^n]: N\n\nc[^n]", ["• a", "c¹", rule + "\n1. N"]),
            (">    [r]: https://e.com\n\n[x][r]", ["x"]),
        ]
        for (markdown, expected) in quoted {
            XCTAssertEqual(drawn(markdown), expected, markdown.debugDescription)
        }
        for twin in [">     code", "> x\n>\n>     code", "> - a\n>\n>       code", "> 1. a\n>\n>        code",
                     "> [!NOTE]\n>     code"] {
            let note = drawn(twin.replacingOccurrences(of: "code", with: "[^n]: N") + "\n\nc[^n]")
            XCTAssertEqual(note.first?.replacingOccurrences(of: "[^n]: N", with: "code"), drawn(twin).first, twin)
            XCTAssertEqual(note.last, "c[^n]", twin)
            let link = drawn(twin.replacingOccurrences(of: "code", with: "[r]: https://e.com") + "\n\n[x][r]")
            XCTAssertEqual(link.first?.replacingOccurrences(of: "[r]: https://e.com", with: "code"), drawn(twin).first,
                           twin)
            XCTAssertEqual(link.last, "[x][r]", twin)
        }
    }

    /// A note's text is ONE soft-break join with its formula paragraphs
    /// standing in it (`joinedAroundBlocks`, as a quote's body): the lines
    /// after a blank line read with the note's items as the same note
    /// without the formula reads them. Before the fix a note with `$$` was
    /// joined paragraph by paragraph, each without the note's items, so
    /// `- a⏎⏎  b⏎2. y` drew "b 2. y" as one line beside a formula and
    /// "b", "2. y" without one. Whether the formula comes after, before or
    /// under the item; a formula that shares its paragraph with text stays
    /// inline.
    func testANotesLinesReadAlikeWithAndWithoutAFormula() throws {
        let item = "- a\n\n      b\n    2. y"
        let cases: [(String, [String])] = [
            ("T[^1]\n\n[^1]: \(item)\n\n    $$x$$\n", ["1. - a", "b", "2. y", "display: x"]),
            ("T[^1]\n\n[^1]: $$x$$\n\n    \(item)\n", ["1. ", "display: x", "- a", "b", "2. y"]),
            ("T[^1]\n\n[^1]: - a\n\n      $$x$$\n\n      b\n    2. y\n", ["1. - a", "display: x", "b", "2. y"]),
            ("T[^1]\n\n[^1]: \(item)\n\n    text $$x$$\n", ["1. - a", "b", "2. y", "text $$x$$ {inline}"]),
        ]
        for (markdown, expected) in cases {
            XCTAssertEqual(try shownNotes(markdown), expected, markdown)
        }
        XCTAssertEqual(try shownNotes("T[^1]\n\n[^1]: \(item)\n"), ["1. - a", "b", "2. y"], "without a formula")
    }

    /// A hard break in a note is its paragraph's line break (T5p, the `<br>`
    /// atom U+2028): a `$$` line after one, or a formula a hard break
    /// follows, shares its paragraph with text, so it is an inline formula
    /// on a drawn line of that paragraph, never a display formula of its
    /// own — the same rule however many lines the paragraph draws. Only a
    /// paragraph of formulas alone is display (`quotedBodyLines`). In a
    /// quote the line is what the page draws since the 1.17 review: the
    /// text, then a display formula (`testADisplayFormulaInAQuoteIsThePages`).
    func testAHardBreakBesideANotesFormulaKeepsItInline() throws {
        let br = "\u{2028}"
        let cases: [(String, [String])] = [
            ("T[^1]\n\n[^1]: line one  \n    $$x^2$$\n", ["1. line one\(br)$$x^2$$ {inline}"]),
            ("T[^1]\n\n[^1]: line one\\\n    $$x^2$$\n", ["1. line one\(br)$$x^2$$ {inline}"]),
            ("T[^1]\n\n[^1]: Note\n\n    $$x^2$$  \n    more\n", ["1. Note", "$$x^2$$\(br)more {inline}"]),
            ("T[^1]\n\n[^1]: one  \n    two\n\n    $$x^2$$\n", ["1. one\(br)two", "display: x^2"]),
        ]
        for (markdown, expected) in cases {
            XCTAssertEqual(try shownNotes(markdown), expected, markdown)
        }
        guard case .blockquote(let quote, _)? = parse("> a  \n> $$x^2$$").first?.content else { return XCTFail("a quote") }
        XCTAssertEqual(MarkdownRenderer.quotedBodyLines(quote, definitions: .none), [.text("a"), .displayMath(latex: "x^2")])
        let shown = MarkdownRenderer(theme: theme).renderQuotedBody(quote)
        XCTAssertFalse(shown.runs.contains { $0[InlineFormulaAttribute.self] != nil })
        XCTAssertTrue(shown.runs.contains { $0[DisplayMathAttribute.self] != nil })
    }

    /// A note's formulas carry the note's size, 12 x zoom
    /// (`FormulaTextSizeAttribute`): an inline one is typeset at it and a
    /// display one at the `$$` size x 12/14 (v1.17, T5c; before, 14 pt
    /// formulas stood in 12 pt notes). No other text's formulas carry one,
    /// so every paragraph, quote and cell converts exactly as before.
    func testANotesFormulasCarryTheNotesSize() throws {
        for scale in [1.0, 2.0] as [CGFloat] {
            let renderer = MarkdownRenderer(theme: theme, fontScale: scale)
            let blocks = MarkdownBlockParser(theme: theme, fontScale: scale)
                .parse("Body $a$ and[^1].\n\n> Quote $b$\n>\n> $$e$$\n\n[^1]: Note $c$ and\n\n    $$d$$\n")
            var tagged: [String: CGFloat] = [:]
            for block in blocks {
                let text: AttributedString
                switch block.content {
                case .text(let attributed): text = attributed
                case .blockquote(let content, _): text = renderer.renderQuotedBody(content)
                default: continue
                }
                for run in text.runs {
                    if let size = run[FormulaTextSizeAttribute.self] { tagged[String(text[run.range].characters)] = size }
                }
            }
            XCTAssertEqual(tagged.keys.sorted(), ["$$d$$", "$c$"], "\(scale)")
            XCTAssertEqual(tagged["$c$"] ?? 0, 12 * scale, accuracy: 0.0001)
            XCTAssertEqual(tagged["$$d$$"] ?? 0, 12 * scale, accuracy: 0.0001)
        }
    }

    /// A reference inside a quote's display formula cites nothing (v1.17,
    /// T5c; QuickMD's rule, as for a `$$` block and an inline formula), so a
    /// note cited only there is not listed — through every turn of the block
    /// loop's quote grouping: `$$` lines, one line, a lazy line, a nested
    /// quote, a quote blank line between text and formula, a level change in
    /// the middle, an alert. The same `[^b]` in a quote's TEXT is a
    /// reference. Checked against what is DRAWN: the listed notes are exactly
    /// the numbers the document's blocks show (`FootnoteNumberAttribute`).
    /// GitHub reads every one of these `[^b]` as a reference, and the `$$` as
    /// text (`gh api markdown`, 2026-11-27). Before: b was listed with no
    /// visible reference, and the LaTeX held its number marker.
    func testAReferenceInAQuotesFormulaCitesNothing() throws {
        let renderer = MarkdownRenderer(theme: theme)
        /// The footnote numbers the body draws, and the notes listed.
        func drawnAndListed(_ markdown: String) -> (drawn: Set<Int>, listed: [String]) {
            let blocks = parse(markdown)
            var drawn = Set<Int>()
            for block in blocks where !block.isFootnoteList {
                let texts: [AttributedString]
                switch block.content {
                case .text(let attributed): texts = [attributed]
                case .blockquote(let content, _), .alert(_, let content): texts = [renderer.renderQuotedBody(content)]
                default: texts = []
                }
                for text in texts {
                    for run in text.runs where run[FootnoteNumberAttribute.self] != nil {
                        if let number = Int(String(String(text[run.range].characters).compactMap { superscriptDigit($0) })) {
                            drawn.insert(number)
                        }
                    }
                }
            }
            return (drawn, notes(blocks) ?? [])
        }
        let cases: [(String, String, [String])] = [
            ("$$ lines", "T[^a]\n\n> $$\n> x[^b]\n> $$\n", ["1. a"]),
            ("one line", "T[^a]\n\n> $$x[^b]$$\n", ["1. a"]),
            ("two formulas", "T[^a]\n\n> $$x$$\n> $$y[^b]$$\n", ["1. a"]),
            ("a lazy line", "T[^a]\n\n> $$\nx[^b]\n> $$\n", ["1. a"]),
            ("nested", "T[^a]\n\n> > $$\n> > x[^b]\n> > $$\n", ["1. a"]),
            ("after text and a quote blank line", "T[^a]\n\n> Text[^c]\n>\n> $$\n> x[^b]\n> $$\n", ["1. a", "2. c"]),
            ("an alert", "T[^a]\n\n> [!NOTE]\n> $$\n> x[^b]\n> $$\n", ["1. a"]),
            ("text, not a formula", "T[^a]\n\n> Text x[^b]\n", ["1. a", "2. b"]),
            // After text, `$$` lines are a formula, as on the page (1.17
            // review; GitHub: text, as here until then).
            ("`$$` after text", "T[^a]\n\n> Text\n> $$\n> x[^b]\n> $$\n", ["1. a"]),
            ("`$$` after text with a reference", "T[^a]\n\n> Text[^c]\n> $$\n> x[^b]\n> $$\n> d[^c]\n",
             ["1. a", "2. c"]),
            ("a level change: the deeper line is text", "T[^a]\n\n> $$\n> > x[^b]\n> $$\n", ["1. a", "2. b"]),
            ("a nested group a link definition opens",
             "T[^a]\n\n> Text[^c]\n> > [x]: https://example.com\n> > $$\n> > x[^b]\n> > $$\n", ["1. a", "2. c"]),
            ("after a comment in the quote", "T[^a]\n\n> <!-- note -->\n> $$\n> x[^b]\n> $$\n", ["1. a"]),
            ("a lazy line after a formula paragraph is its text", "T[^a]\n\n> $$x$$\ny[^b]\n", ["1. a", "2. b"]),
        ]
        for (name, body, expected) in cases {
            let markdown = body + "\n[^a]: a\n[^b]: b\n[^c]: c\n"
            let (drawn, listed) = drawnAndListed(markdown)
            XCTAssertEqual(listed, expected, name)
            XCTAssertEqual(drawn, Set(1...expected.count), "\(name): every listed note is cited where it is seen")
        }
    }

    private func superscriptDigit(_ character: Character) -> Character? {
        let digits: [Character: Character] = ["⁰": "0", "¹": "1", "²": "2", "³": "3", "⁴": "4", "⁵": "5", "⁶": "6",
                                              "⁷": "7", "⁸": "8", "⁹": "9"]
        return digits[character] ?? (character.isNumber ? character : nil)
    }

    /// A note's ↩ (v1.17 T2d) ends its LAST line, and when that line is a
    /// display formula, it follows the formula on the formula's line (T5c,
    /// answer 4) — never a line of its own, never inside the formula, after
    /// the last of two formulas. A note whose formula stands before more
    /// text ends with the text; a note of formulas only keeps its number's
    /// line. The converter keeps it there (`makeMathString`), the formula
    /// fitted to leave it room (`testANotesBackLinkStaysOnItsFormulasLine`).
    func testANotesBackLinkFollowsItsLastLineAFormulaToo() throws {
        /// The list's lines after the rule: a display formula as `[$$…$$]`,
        /// a back link as `↩N` (the note it returns from), text as it is.
        func lines(_ markdown: String) throws -> [String] {
            guard case .text(let list)? = parse(markdown).last?.content else { return [] }
            var lines: [String] = [""]
            var display: String?
            var back: Int?
            for run in list.runs {
                let slice = String(list[run.range].characters)
                if let latex = run[DisplayMathAttribute.self] {
                    if display != latex { lines[lines.count - 1] += "[$$\(latex)$$]" }
                    display = latex
                    continue
                }
                display = nil
                if case .reference(let number)? = FootnoteLinks.aim(ofLink: run.link) {
                    XCTAssertTrue(FootnoteLinks.backLinkText.contains(slice), slice)
                    if back != number { lines[lines.count - 1] += "↩\(number)" }
                    back = number
                    continue
                }
                back = nil
                let parts = slice.components(separatedBy: "\n")
                lines[lines.count - 1] += parts[0]
                lines += parts.dropFirst()
            }
            if lines.last == "" { lines.removeLast() }
            return Array(lines.dropFirst())
        }
        XCTAssertEqual(try lines("T[^1]\n\n[^1]: Wide:\n\n    $$\n    x^2\n    $$\n"), ["1. Wide:", "[$$x^2$$]↩1"])
        XCTAssertEqual(try lines("T[^1]\n\n[^1]: See\n\n    $$\n    x\n    $$\n\n    After.\n"),
                       ["1. See", "[$$x$$]", "After.↩1"])
        XCTAssertEqual(try lines("T[^1]\n\n[^1]: $$x$$\n"), ["1. ", "[$$x$$]↩1"])
        XCTAssertEqual(try lines("T[^1]\n\n[^1]: $$a$$ $$b$$\n"), ["1. ", "[$$a$$]", "[$$b$$]↩1"])
        XCTAssertEqual(try lines("A[^1] B[^2]\n\n[^1]: One\n\n    $$\n    a\n    $$\n[^2]: $$b$$\n"),
                       ["1. One", "[$$a$$]↩1", "2. ", "[$$b$$]↩2"])
        // Control: a note that ends in text keeps its ↩ on that text.
        XCTAssertEqual(try lines("T[^1]\n\n[^1]: Plain.\n"), ["1. Plain.↩1"])
    }

    /// A formula cites nothing, wherever it stands — a `$$` block, an inline
    /// formula and now a note's display formula: `[^b]` inside one is LaTeX,
    /// so b is not listed (its ↩ would have nothing to return to, and the list
    /// would show a note no one cites). The same `[^b]` in a note's text is
    /// a reference. Before 1.17 the `$$` lines were raw text with a drawn ².
    func testAFormulaInANoteCitesNothing() throws {
        XCTAssertEqual(try shownNotes("T[^a]\n\n[^a]: See\n\n    $$\n    x[^b]\n    $$\n[^b]: b\n"),
                       ["1. See", "display: x[^b]"])
        XCTAssertEqual(try shownNotes("T[^a]\n\n[^a]: $$x[^b]$$\n[^b]: b\n"), ["1. ", "display: x[^b]"])
        XCTAssertEqual(try shownNotes("T[^a]\n\n[^a]: See x[^b]\n[^b]: b\n"), ["1. See x\u{00B2}", "2. b"])
        // `displayLines` (what the numbering reads) holds the text lines only.
        XCTAssertEqual(FootnoteDefinitionBody.displayLines(of: "See\n\n$$\nx[^b]\n$$\n\nAfter[^c]", definitions: .none),
                       ["See", "After[^c]"])
    }
}
