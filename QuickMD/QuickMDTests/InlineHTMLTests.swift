//
//  InlineHTMLTests.swift
//  QuickMDTests
//
//  Inline HTML tags in text: a tag of the vocabulary that is half of a pair
//  is markup, every other tag is text.
//

import XCTest
import SwiftUI
import AppKit

/// `<b>`, `<strong>`, `<i>`, `<em>`, `<code>`, `<kbd>`, `<a href>` and
/// `<span>` in running text are drawn as formatting by the one linear
/// inline pass (`HTMLInlineTag`: one vocabulary, one byte lexer) — but only
/// as half of a PAIR inside their own text: an opening tag acts when a
/// closing tag of its name follows it there, a closing tag when it closes
/// one. Every other tag is text, drawn as the same characters written as
/// text (`&lt;`) are: half a tag never hides or restyles a word of prose
/// (`if x<b and y>z then done`). Cases marked "GitHub" quote `gh api markdown -f mode=gfm` (ids:
/// `-f mode=markdown`), run 2026-12-14. Pins describe ROLES (traits, the
/// code chip's theme role, the link and its URL), never fonts or colours:
/// `InlineSyntaxTests.structure` (B bold, I italic, C code, `<url>{…}` a
/// link) and `RendererTests.runDump`.
final class InlineHTMLTests: XCTestCase {

    private let theme = MarkdownTheme.cached(for: .light)
    private var renderer: MarkdownRenderer { MarkdownRenderer(theme: theme) }

    private func parse(_ markdown: String) -> [MarkdownBlock] {
        MarkdownBlockParser(theme: theme).parse(markdown)
    }

    /// The first text block of `markdown` in `InlineSyntaxTests.structure`'s notation.
    private func structure(_ markdown: String) -> String {
        for block in parse(markdown) {
            if case .text(let attributed) = block.content { return InlineSyntaxTests.structure(of: attributed) }
        }
        return "<no paragraph>"
    }

    private func check(_ cases: [(markdown: String, expected: String)], file: StaticString = #filePath,
                       line: UInt = #line) {
        for (markdown, expected) in cases {
            XCTAssertEqual(structure(markdown), expected, markdown, file: file, line: line)
        }
    }

    // MARK: - The vocabulary

    /// GitHub: `<b>x</b> <strong>y</strong> <em>z</em> <kbd>K</kbd> <span>s</span>`.
    func testEachTagDrawsItsLook() {
        check([
            ("a <b>b</b> c", "a B{b} c"),
            ("a <strong>s</strong> c", "a B{s} c"),
            ("a <i>i</i> c", "a I{i} c"),
            ("a <em>e</em> c", "a I{e} c"),
            ("a <code>x</code> c", "a C{x} c"),
            ("a <kbd>K</kbd> c", "a C{K} c"),
            ("a <a href=\"https://e.example/\">l</a> c", "a <https://e.example/>{l} c"),
            ("a <span>s</span> c", "a s c"),
        ])
    }

    /// The look of each tag IS the Markdown look (`**`, `*`, a code span, a
    /// link) in every text kind — every run attribute in roles, both
    /// scopes: `<code>` and `<kbd>` are monospaced on the code chip's theme
    /// role, which the three readers of "background = code" rely on
    /// (`TextDirection.isNeutral`, `boldLook`, `footnoteLook`). One
    /// difference, 1.19: a key's ground in the window is clear, never
    /// missing (the readers ask "is there one"): it has an outline (`KeyCap`).
    func testEveryTextKindDrawsTheTagsAsTheirMarkdown() {
        let html = "a <b>b</b> <strong>st</strong> <i>i</i> <em>em</em> <code>c</code> <kbd>k</kbd> "
            + "<a href=\"https://e.example/x?a=1&amp;b=2\">l</a> <span>s</span> <b><i>bi</i></b> <code>c <em>e</em></code>"
        let markdown = "a **b** **st** *i* *em* `c` `k` [l](https://e.example/x?a=1&amp;b=2) s ***bi*** `c `*`e`*"
        let kinds: [(String, (String) -> String)] = [
            ("paragraph", { $0 }), ("item", { "- \($0)" }), ("ordered item", { "1. \($0)" }),
            ("heading", { "## \($0)" }), ("quote", { "> \($0)" }), ("alert", { "> [!NOTE]\n> \($0)" }),
            ("cell", { "| h |\n|---|\n| \($0) |" }), ("footnote", { "Ref[^1].\n\n[^1]: \($0)" }),
            ("definition", { "Term\n: \($0)" }),
        ]
        for (kind, wrap) in kinds {
            let drawn = RendererTests.runDump(wrap(html))
            XCTAssertFalse(drawn.contains("<b>") || drawn.contains("<code>") || drawn.contains("href"), kind)
            let code = RendererTests.runDump(wrap(markdown))
            let key = code.replacingOccurrences(of: "(\"k\" [^\n]* bg=)code ", with: "$1other(0.000,0.000,0.000,0.000) ",
                                                options: .regularExpression)
            XCTAssertNotEqual(key, code, kind)
            XCTAssertEqual(drawn, key, kind)
        }
    }

    /// `<code>c *d*</code>`: Markdown inside is read (GitHub: `<code>c
    /// <em>d</em></code>`); emphasis ADDS its trait to the code look (policy B).
    func testMarkdownInsideACodeTagIsRead() {
        check([("<code>c *d*</code>", "C{c }IC{d}")])
        XCTAssertEqual(RendererTests.runDump("x <code>a \\* b</code>"), RendererTests.runDump("x `a * b`"),
                       "an escape inside takes the code look")
        // A footnote number, a formula and a line break keep their own look.
        XCTAssertEqual(RendererTests.runDump("x <code>a[^1]</code>\n\n[^1]: n"),
                       RendererTests.runDump("x `a`[^1]\n\n[^1]: n"), "the footnote number")
        XCTAssertEqual(RendererTests.runDump("x <code>$y$</code>"), RendererTests.runDump("x $y$"), "the formula")
        XCTAssertEqual(RendererTests.runDump("x <code>a<br>b</code>"), RendererTests.runDump("x `a`<br>`b`"),
                       "the line break")
    }

    /// The tag name in any case. GitHub: `<b>x</b> <strong>y</strong> <em>z</em>`.
    func testTheNameInAnyCase() {
        check([("<B>x</B> <Strong>y</Strong> <EM>z</EM> <Code>c</CODE>", "B{x} B{y} I{z} C{c}")])
    }

    /// The layout tags' pairs met inside text draw nothing and keep their
    /// content; `<hr>` has no closing tag, so it is half of no pair: text.
    /// `<sub>` and `<sup>` pairs draw their content smaller, lowered or
    /// raised (`testSubAndSupAreScriptsUnlessTheyAreTheirWholeLine`); a lone
    /// half stays text (K12). Unknown names are no tags of the vocabulary
    /// (text), and neither are autolinks or generics.
    func testWhatIsNotDrawnAndWhatStaysText() {
        check([
            ("x <div>y</div> <center>z</center> <p>w</p> <h2>h</h2> a<hr>b", "x y z w h a<hr>b"),
            ("H<sub>2</sub>O and x<sup>2</sup>", "H_{2}O and x^{2}"),
            ("<sub><b>Ana</b></sub> and x<sup>2 and y</sub>", "B_{Ana} and x<sup>2 and y</sub>"),
            ("Vec<T> and <foo>bar</foo> and <details>", "Vec<T> and <foo>bar</foo> and <details>"),
            ("<https://e.example/> and <a@b.example>", "<https://e.example/>{https://e.example/} and <mailto:a@b.example>{a@b.example}"),
        ])
    }

    /// #68 T2: a `<sub>` / `<sup>` pair is a script, drawn smaller and
    /// lowered / raised (`2<sup>10</sup>` reads 2 to the 10th, never "210"),
    /// whenever text stands on its drawn line before its opener or after its
    /// closer. A pair that is its whole line (only white space and tags of
    /// the vocabulary around it; a line ends at a line break and at `<br>`)
    /// draws its content as plain text: the all-contributors name under its
    /// avatar keeps the K42 / O28 look. Entities, escapes and emphasis are
    /// text; a line of the text starts afresh.
    func testSubAndSupAreScriptsUnlessTheyAreTheirWholeLine() {
        check([
            ("2<sup>10</sup> = 1024", "2^{10} = 1024"),
            ("x <sup>2</sup> and H<sub>2</sub>O", "x ^{2} and H_{2}O"),
            ("**2**<sup>10</sup> and `c`<sub>i</sub>", "B{2}^{10} and C{c}_{i}"),
            ("<b>2</b><sup>10</sup>", "B{2}^{10}"),
            ("\\*<sup>1</sup> and &amp;<sup>2</sup>", "*^{1} and &^{2}"),
            ("<sub><b>Ana</b></sub> then x<sup>2</sup>", "B_{Ana} then x^{2}"),
            ("<sup>*</sup> Note", "^{*} Note"),
            ("1<sup>st</sup>, 2<sup>nd</sup>", "1^{st}, 2^{nd}"),
            // Whole lines: plain content.
            ("<sub><b>Ana</b></sub>", "B{Ana}"),
            ("<span></span><br /><sub><b>Ana</b></sub>", "\u{2028}B{Ana}"),
            ("<sub>a</sub><br>b", "a\u{2028}b"),
            // A paragraph's soft break is a space of the drawn line: text before.
            ("x\n<sup>1</sup>", "x ^{1}"),
            ("<a href=\"https://e.example/ana\"><sub><b>Ana</b></sub></a><br /><a href=\"#code\">c</a>",
             "B<https://e.example/ana>{Ana}\u{2028}<#code>{c}"),
            // Inside a script: emphasis, code, entities, links keep their own marks.
            ("x<sup>*i*</sup> and T<sup>`c`</sup> and x<sup>&amp;</sup>", "xI^{i} and TC^{c} and x^{&}"),
            ("Note<sup><a href=\"#n\">1</a></sup>", "Note^<#n>{1}"),
            // A lone half stays text (K12).
            ("x<sup>2 and y</sub> and x<sub>2", "x<sup>2 and y</sub> and x<sub>2"),
        ])
        XCTAssertEqual(InlineSyntaxTests.structure(of: renderer.renderInline("<sub>a</sub> b<sub>c</sub>\n<sup>d</sup>")),
                       "_{a} b_{c}\u{2028}d")
    }

    /// Scripts nest two steps deep, the outer step first (`2^(2^n)`,
    /// `x_(i_j)`, `e^(x_i)`); a third step keeps the second's place and
    /// size (flat), as browsers' smallest readable script.
    func testScriptsNestTwoStepsThenStayFlat() {
        check([
            ("2<sup>2<sup>n</sup></sup>", "2^{2}^^{n}"),
            ("x<sub>i<sub>j</sub></sub>", "x_{i}__{j}"),
            ("e<sup>x<sub>i</sub></sup> and x<sub>a<sup>b</sup></sub>", "e^{x}^_{i} and x_{a}_^{b}"),
            ("a<sup>b<sup>c<sup>d</sup>e</sup>f</sup>", "a^{b}^^{cde}^{f}"),
        ])
    }

    /// A script's size is 3/4 of the text it stands in (code 3/4 of code),
    /// a second step 3/4 again; its place is whole points from the text's
    /// baseline (up +0.36 em, down -0.14 em; a second step +0.24 / -0.10 em
    /// of the smaller size), in both scopes (SwiftUI and AppKit), at every
    /// zoom: the numbers of the 1.18 board.
    func testAScriptsSizeAndPlaceFollowTheTextAndTheZoom() throws {
        for scale: CGFloat in [1, 2] {
            let text = MarkdownRenderer(theme: theme, fontScale: scale)
                .renderInline("x<sup>2</sup> H<sub>2</sub> 2<sup>2<sup>n</sup></sup> x<sub>i<sub>j</sub></sub> T<sup>`c`</sup>")
            func run(_ character: String) throws -> AttributedString.Runs.Run {
                try XCTUnwrap(text.runs.first { String(text[$0.range].characters) == character }, character)
            }
            func expect(_ character: String, size: CGFloat, offset: CGFloat, line: UInt = #line) throws {
                let run = try run(character)
                XCTAssertEqual(run[AttributeScopes.AppKitAttributes.FontAttribute.self]?.pointSize ?? 0, size,
                               accuracy: 0.001, "\(character) @\(scale)", line: line)
                XCTAssertEqual(run[AttributeScopes.AppKitAttributes.BaselineOffsetAttribute.self] ?? 0, offset,
                               "\(character) @\(scale)", line: line)
                XCTAssertEqual(run[AttributeScopes.SwiftUIAttributes.BaselineOffsetAttribute.self] ?? 0, offset,
                               "\(character) @\(scale)", line: line)
                XCTAssertEqual(run[ScriptAttribute.self]?.offset, offset, "\(character) @\(scale)", line: line)
            }
            let body = 14 * scale
            try expect("n", size: body * 0.75 * 0.75, offset: (0.36 * body + 0.24 * body * 0.75).rounded())
            try expect("j", size: body * 0.75 * 0.75, offset: (-0.14 * body - 0.10 * body * 0.75).rounded())
            try expect("c", size: 13 * scale * 0.75, offset: (0.36 * body).rounded())
            let raised = text.runs.filter { $0[ScriptAttribute.self]?.place == ScriptPlace(.sup) }
            let lowered = text.runs.filter { $0[ScriptAttribute.self]?.place == ScriptPlace(.sub) }
            XCTAssertEqual(raised.map { String(text[$0.range].characters) }, ["2", "2", "c"])
            XCTAssertEqual(lowered.map { String(text[$0.range].characters) }, ["2", "i"])
            for run in raised + lowered where run[AttributeScopes.AppKitAttributes.FontAttribute.self]?.fontDescriptor
                .symbolicTraits.contains(.monoSpace) != true {
                XCTAssertEqual(run[AttributeScopes.AppKitAttributes.FontAttribute.self]?.pointSize ?? 0, body * 0.75,
                               accuracy: 0.001)
            }
            XCTAssertEqual(try run(" H")[AttributeScopes.AppKitAttributes.BaselineOffsetAttribute.self], nil,
                           "the text around keeps its baseline")
        }
    }

    /// A heading's script is 3/4 of the heading's size and placed by it
    /// (the bold look re-derives every run's font), and a footnote's by the
    /// footnote's smaller text.
    func testAHeadingsScriptFollowsTheHeadingsSize() throws {
        let title = renderer.renderHeader("The 2<sup>nd</sup> law and H<sub>2</sub>O", level: 3)
        let the = try XCTUnwrap(title.runs.first)
        let size = try XCTUnwrap(the[AttributeScopes.AppKitAttributes.FontAttribute.self]?.pointSize)
        XCTAssertGreaterThan(size, 14, "a level 3 heading is larger than the body")
        for (character, offset) in [("nd", (0.36 * size).rounded()), ("2", (-0.14 * size).rounded())] {
            let run = try XCTUnwrap(title.runs.first { String(title[$0.range].characters) == character }, character)
            XCTAssertEqual(run[AttributeScopes.AppKitAttributes.FontAttribute.self]?.pointSize ?? 0, size * 0.75,
                           accuracy: 0.001, character)
            XCTAssertTrue(run[AttributeScopes.AppKitAttributes.FontAttribute.self]?.fontDescriptor.symbolicTraits
                .contains(.bold) ?? false, character)
            XCTAssertEqual(run[AttributeScopes.AppKitAttributes.BaselineOffsetAttribute.self], offset, character)
            XCTAssertEqual(run[AttributeScopes.SwiftUIAttributes.BaselineOffsetAttribute.self], offset, character)
        }
    }

    // MARK: - Spans: nesting, unclosed, stray

    /// GitHub: `x <b><i>y</i></b> z` — a closing tag closes its own name's
    /// open tag; spans may cross.
    func testMisnestedTagsEachCloseTheirOwn() {
        check([
            ("x <b><i>y</b></i> z", "x BI{y} z"),
            ("<b>a<i>b</b>c</i>", "B{a}BI{b}I{c}"),
        ])
    }

    /// A closing tag closes only its own name's opener: `<b>x</strong>y` and
    /// `<i>x</em>y</i> z` hold no pair of `<b>` / `<em>`, so those tags are
    /// text. An opener pairs with the NEAREST closer of its name: `<b>x<b>y</b>`
    /// is one pair, around "y".
    func testAClosingTagClosesOnlyItsOwnName() {
        check([
            ("<b>x</strong>y", "<b>x</strong>y"),
            ("<i>x</em>y</i> z", "I{x</em>y} z"),
            ("<b>x<b>y</b>", "<b>xB{y}"),
        ])
    }

    /// Half a tag never hides or restyles the author's words: every tag
    /// that is half of no pair in its text is drawn exactly as the same
    /// characters written as text (`&lt;`) — the three prose lines GitHub
    /// would hide ("pr holds", "if x" + bold, italic to the end), an opener
    /// without its closer, a closer without its opener, a self-closed
    /// `<b/>`, a lone `<span>` or an `<hr>` in running text, the tag a CDATA
    /// section holds, an opener the lexer refuses with its closer after it.
    /// (A LINE that is only `<hr>` is the rule row since 1.18:
    /// `HTMLLayoutTests.testALoneHRLineIsTheRuleRow`.)
    func testHalfATagIsDrawnAsText() {
        let inputs = [
            "p<a or q>r holds", "if x<b and y>z then done", "List<i> of items, Pair<b> too",
            "<b>open only", "x </b> y", "stray </b> closer </i> and </a> here </code>", "a <b/>b c", "x<span/>y",
            "a <b/>b</b> c", "<span>", "</b>", "a <hr> b", "<hr> x", "x <hr/>", "a <hr>b</hr> c", "x <![CDATA[<b>]]> y",
            "<b title=\"$\">y</b>", "< b>y</b>", "<b>x</strong>y", "un <b>closed\n\nnext <code>c\n\n- item",
        ]
        for input in inputs {
            XCTAssertEqual(RendererTests.runDump(input),
                           RendererTests.runDump(input.replacingOccurrences(of: "<", with: "&lt;")), input)
        }
        // A code span or a formula took the opener: its closer is text.
        for (input, asText) in [("`<b>`y</b>", "`<b>`y&lt;/b>"), ("$<b>$ y</b>", "$<b>$ y&lt;/b>")] {
            XCTAssertEqual(RendererTests.runDump(input), RendererTests.runDump(asText), input)
        }
        check([
            ("p<a or q>r holds", "p<a or q>r holds"),
            ("if x<b and y>z then done", "if x<b and y>z then done"),
            ("x <![CDATA[<b>]]> y", "x <![CDATA[<b>]]> y"),
            ("x <b title=\"$\">y</b>", "x <b title=\"$\">y</b>"),
            // An unmatched opener's characters are ONE text node: Markdown in
            // its attribute values is not read (no bold from the `**` pair,
            // no link from the URL), as a browser reads a tag as one unit.
            ("**<a title=\"**\">x", "**<a title=\"**\">x"),
            ("see <a href=\"https://e.example/a_b\">here", "see <a href=\"https://e.example/a_b\">here"),
        ])
    }

    /// A pair is a pair inside ONE text: an opener and a closer split by a
    /// paragraph, a list item, a table cell or the cut of a long
    /// hard-broken paragraph into rows (`textChunkLineLimit`) are text on
    /// both sides.
    func testAPairSplitByABlockBoundaryIsTextOnBothSides() {
        func texts(_ markdown: String) -> [String] {
            parse(markdown).compactMap { block -> String? in
                guard case .text(let attributed) = block.content else { return nil }
                return InlineSyntaxTests.structure(of: attributed)
            }
        }
        XCTAssertEqual(texts("a <b>x\n\ny</b> z"), ["a <b>x", "y</b> z"])
        let items = texts("- a <b>x\n- y</b> z").joined(separator: "\n")
        XCTAssertTrue(items.contains("a <b>x") && items.contains("y</b> z") && !items.contains("B{"), items)
        guard case .table(_, let rows, _, _)? = parse("| h | i |\n|---|---|\n| <b>a | b</b> |").first?.content else {
            return XCTFail("a table")
        }
        XCTAssertEqual(rows[0].map { InlineSyntaxTests.structure(of: renderer.renderInline($0)) }, ["<b>a", "b</b>"])
        let limit = MarkdownBlockParser.textChunkLineLimit
        let lines = (1...limit + 5).map { line -> String in
            line == limit ? "l\(line) <b>x" : line == limit + 1 ? "y</b> l\(line)" : "l\(line)"
        }
        let rowTexts = texts(lines.joined(separator: "\\\n"))
        XCTAssertEqual(rowTexts.count, 2, "\(rowTexts)")
        XCTAssertTrue(rowTexts.first?.hasSuffix("l\(limit) <b>x") == true, "\(rowTexts)")
        XCTAssertTrue(rowTexts.last?.hasPrefix("y</b> l\(limit + 1)") == true, "\(rowTexts)")
        XCTAssertFalse(rowTexts.joined().contains("B{"), "\(rowTexts)")
    }

    // MARK: - Spaces

    /// A tag draws no space where a browser shows none: at either end of
    /// the text, and one space where there were two around it — the rule
    /// of an inline comment (`a <!-- x --> b`).
    func testSpacesAroundATagAreDrawnAsABrowserShowsThem() {
        check([
            ("<b> x</b> y", "B{x} y"),
            ("<span> </span> <b>x</b>", "B{x}"),
            ("a <span></span> b", "a b"),
            ("a <b> x</b>", "a B{x}"),
            ("x <b>y </b>", "x B{y}"),
            ("a <span></span>", "a"),
            ("x <b>y</b> <span></span>", "x B{y}"),
            ("a <b>x </b><br>y", "a B{x}\u{2028}y"),
            ("x<b> y</b> z", "xB{ y} z"),
            ("<b>open </b>", "B{open}"),
            ("x </b>", "x </b>"),
        ])
    }

    // MARK: - Attributes and links

    /// `href` in double, single or no quotes, any case, among other
    /// attributes; the first `href` wins (HTML). The URL is the one link
    /// path's (`MarkdownRenderer.linkURL(for:)`, character references
    /// decoded, as a Markdown destination), so a click goes through
    /// `handleLinkActivation` exactly as a Markdown link's.
    func testAnchorAttributes() {
        check([
            ("<a href=\"https://e.example/d\">d</a>", "<https://e.example/d>{d}"),
            ("<a href='https://e.example/s'>s</a>", "<https://e.example/s>{s}"),
            ("<a href=https://e.example/u>u</a>", "<https://e.example/u>{u}"),
            ("<a title=\"t\" HREF=\"https://e.example/2\" target=\"_blank\">2</a>", "<https://e.example/2>{2}"),
            ("<a href=\"https://e.example/1\" href=\"https://e.example/2\">f</a>", "<https://e.example/1>{f}"),
            ("<a href=\" https://e.example/t \">t</a>", "<https://e.example/t>{t}"),
        ])
        XCTAssertEqual(RendererTests.runDump("<a href=\"docs/My Notes.md#Part Two\">n</a>"),
                       RendererTests.runDump("[n](<docs/My Notes.md#Part Two>)"), "a local link: the same URL")
    }

    /// `<a>` without `href` is an anchor: nothing drawn, its text plain
    /// (GitHub: `<a name="user-content-top"></a>anchor`).
    func testAnAnchorWithoutHrefDrawsNothing() {
        check([("<a name=\"top\"></a>anchor <a id=\"x\">plain</a>", "anchor plain")])
    }

    /// `<a>` pairs as every other name does: with the nearest `</a>` after
    /// it, so an anchor inside an anchor links its own text and the outer
    /// one keeps the rest; an `<a>` whose `</a>` another one took, or that
    /// has none, is text.
    func testAnAnchorPairsWithItsOwnCloser() {
        check([
            ("a <a href=\"https://one.example/\">one <a href=\"https://two.example/\">two</a> three",
             "a <a href=\"https://one.example/\">one <https://two.example/>{two} three"),
            ("x <a href=\"https://e.example/\">to the end", "x <a href=\"https://e.example/\">to the end"),
            ("<a href=\"https://one.example/\">x <a href=\"https://two.example/\">y</a> z</a>",
             "<https://one.example/>{x }<https://two.example/>{y}<https://one.example/>{ z}"),
        ])
    }

    /// The INNER link wins, both ways (GitHub: `<a href=y>[t](u)</a>` links
    /// t to u, `[<a href=y>t</a>](u)` links t to y), and the outer link
    /// keeps the text around the inner one.
    func testTheInnerLinkWinsBothWays() {
        check([
            ("<a href=\"https://y.example/\">[t](https://u.example/)</a>", "<https://u.example/>{t}"),
            ("[<a href=\"https://y.example/\">t</a>](https://u.example/)", "<https://y.example/>{t}"),
            ("<a href=\"https://y.example/\">a [t](https://u.example/) b</a>",
             "<https://y.example/>{a }<https://u.example/>{t}<https://y.example/>{ b}"),
            ("[a <a href=\"https://y.example/\">t</a> b](https://u.example/)",
             "<https://u.example/>{a }<https://y.example/>{t}<https://u.example/>{ b}"),
        ])
    }

    // MARK: - Precedence

    /// The tag is consumed at its `<`: the `**` inside its attribute is no
    /// delimiter (GitHub: `**<a href="**">x</a>`), and a delimiter next to a
    /// tag sees the real character there (GitHub: `<em><b>a</b></em>`).
    func testEmphasisAroundATag() {
        check([
            ("**<a href=\"**\">x</a>", "**<**>{x}"),
            ("*<b>a</b>*", "BI{a}"),
            ("**<i>a</i> b**", "BI{a}B{ b}"),
        ])
    }

    /// A code span wins over a tag inside it (whichever starts first,
    /// CommonMark); a tag holding a backtick is text, so the code-span table
    /// and the pass agree (GitHub would take `<b title="`">`: the refused
    /// byte rule, a known limit).
    func testCodeSpansComeFirst() {
        check([
            ("`<b>c</b>` and x", "C{<b>c</b>} and x"),
            ("x <b title=\"`\">t</b>`", "x <b title=\"C{\">t</b>}"),
        ])
    }

    /// Every byte another inline scanner read first makes the tag text: `[`
    /// `]` `(` `)` a backtick, `$`, `\`, `<` (the closing tag after it, a
    /// stray, draws nothing). So `<a href="…(x)…">` stays text for now.
    func testEveryRefusedByteMakesTheTagText() {
        for byte in ["[", "]", "(", ")", "$", "\\", "<"] {
            let markdown = "x <a href=\"docs/a\(byte)b.md\">t</a> and <b title=\(byte)x>u</b>"
            let drawn = structure(markdown)
            XCTAssertFalse(drawn.contains("{t}") || drawn.contains("B{u}"), "\(byte): \(drawn)")
        }
        // The refused opener is text, so its closer is half of no pair: text too.
        XCTAssertEqual(structure("x <a href=\"docs/(x).md\">t</a>"), "x <a href=\"docs/(x).md\">t</a>")
    }

    /// A formula is decided first, on the source, and is one opaque atom: a
    /// tag inside `$…$` is LaTeX (constraint 23).
    func testATagInsideAFormulaIsTheFormulas() throws {
        guard case .text(let attributed)? = parse("Math $a<b>c</b>d$ here.").first?.content else {
            return XCTFail("a paragraph")
        }
        XCTAssertTrue(String(attributed.characters).contains("$a<b>c</b>d$"))
        let formula = try XCTUnwrap(attributed.runs.first { $0[InlineFormulaAttribute.self] != nil })
        XCTAssertEqual(String(attributed[formula.range].characters), "$a<b>c</b>d$")
        XCTAssertFalse(InlineSyntaxTests.structure(of: attributed).contains("B{"))
    }

    /// No tag hides a formula's start either: one written with `&#36;` in
    /// an attribute value (no `$` byte for the lexer to refuse) leaves the
    /// tag text and the formula drawn — the formula is decided first.
    func testATagNeverHidesAFormula() {
        guard case .text(let attributed)? = parse("x <b title=\"&#36;y&#36;\">t</b>").first?.content else {
            return XCTFail("a paragraph")
        }
        XCTAssertTrue(attributed.runs.contains { $0[InlineFormulaAttribute.self] != nil }, "the formula is drawn")
        XCTAssertFalse(InlineSyntaxTests.structure(of: attributed).contains("B{"), "the tag is text")
    }

    /// GitHub: `&lt;b&gt;x&lt;/b&gt;` is text; an escaped `<` is text
    /// (CommonMark).
    func testReferencesAndEscapesStayText() {
        check([
            ("&lt;b&gt;x&lt;/b&gt;", "<b>x</b>"),
            ("\\<b>x\\</b>", "<b>x</b>"),
        ])
    }

    // MARK: - Where tags are not read

    /// A table cell is cut at its pipes before the inline pass (GFM): a pair
    /// split by one is text on both sides, a pair inside one cell is drawn.
    func testATableCellWithAPipeNearATag() {
        guard case .table(_, let rows, _, _)? = parse("| h | i |\n|---|---|\n| <b>a|b</b> |\n| <b>c</b> | d |")
            .first?.content else {
            return XCTFail("a table")
        }
        XCTAssertEqual(rows.map { $0.map { InlineSyntaxTests.structure(of: renderer.renderInline($0)) } },
                       [["<b>a", "b</b>"], ["B{c}", "d"]])
    }

    /// Front matter is shown as written (GitHub shows it as text): no tag
    /// draws there — but `<br>` breaks as it did in 1.17.
    func testFrontMatterValuesKeepTheirTags() {
        let value = renderer.renderInline("<b>x</b> <a href=\"docs/x.md\">l</a> a<br>b",
                                          literalBackslashes: true, literalEntities: true)
        XCTAssertEqual(InlineSyntaxTests.structure(of: value), "<b>x</b> <a href=\"docs/x.md\">l</a> a\u{2028}b")
    }

    /// A `<details>` summary keeps its own conversion: its caption
    /// is a toggle link (an `<a>` would compete), and `summaryText` writes
    /// `<b>` / `<code>` as Markdown and every other tag as a space.
    func testASummaryIsUnchanged() throws {
        let blocks = parse("<details>\n<summary><kbd>K</kbd> <a href=\"https://e.example/\">t</a> "
                           + "<span>s</span> <b>b</b> <sub>2</sub></summary>\n\nbody\n</details>")
        let summary = try XCTUnwrap(blocks.first { $0.opensContainer != nil })
        guard case .text(let caption) = summary.content else { return XCTFail("a caption") }
        XCTAssertEqual(String(caption.characters).trimmingCharacters(in: .newlines), "K t s b 2")
        XCTAssertFalse(caption.runs.contains { $0.link?.absoluteString == "https://e.example/" })
    }

    // MARK: - Heading ids and Contents

    /// GitHub (`mode=markdown`): `hello-world-and-run`, `a--b-k`,
    /// `link-title` — a tag is no text of the id, the spaces around it stay.
    func testHeadingIdsDropTheTags() {
        let titles = ["Hello <b>World</b> and <code>run</code>", "a <span></span> b <kbd>K</kbd>",
                      "<a href=\"https://e.example\">Link</a> title"]
        XCTAssertEqual(HeadingAnchors.ids(for: titles.map(renderer.headingAnchorText)),
                       ["hello-world-and-run", "a--b-k", "link-title"])
    }

    /// #68 T2, GitHub's ids: a script is text of the id, its tags are not
    /// (`Note<sup>1</sup>` is `note1`), and a link to that id lands on the
    /// heading, in Markdown and in HTML headings; a second one counts on.
    func testAScriptedHeadingsIdIsItsTextAndALinkLandsOnIt() throws {
        let titles = ["Note<sup>1</sup>", "H<sub>2</sub>O and x<sup>2</sup>", "The 2<sup>nd</sup> law",
                      "2<sup>2<sup>n</sup></sup> steps", "Note<sup>1</sup>"]
        XCTAssertEqual(HeadingAnchors.ids(for: titles.map(renderer.headingAnchorText)),
                       ["note1", "h2o-and-x2", "the-2nd-law", "22n-steps", "note1-1"])
        let blocks = parse("# Note<sup>1</sup>\n\nSee [it](#note1).\n\n<h2>H<sub>2</sub>O</h2>\n\nAnd [this](#h2o).")
        let headings = HeadingAnchors.headings(of: blocks, renderer: renderer)
        let note = try XCTUnwrap(blocks.first?.id)
        let water = try XCTUnwrap(blocks.first { if case .heading = $0.content { return $0.id != note }; return false }?.id)
        XCTAssertEqual(HeadingAnchors.headingId(forFragment: "note1", in: headings), note)
        XCTAssertEqual(HeadingAnchors.headingId(forFragment: "h2o", in: headings), water)
    }

    func testContentsListsTheTitleWithoutTags() {
        let entries = ToCEntry.entries(of: parse("## Hello <b>World</b> and <code>run</code>"))
        XCTAssertEqual(entries.first?.shownTitle(renderer: renderer), "Hello World and run")
    }

    /// #68 T2: the Contents panel, the fold chevron's name and the PDF
    /// outline list a scripted title as its plain text ("H2O"), never its
    /// tags; a centred HTML heading's too.
    func testContentsListsAScriptedTitleWithoutTags() {
        let entries = ToCEntry.entries(of: parse("## H<sub>2</sub>O and x<sup>2</sup>\n\n<h3 align=\"center\">The 2<sup>nd</sup> one</h3>"))
        XCTAssertEqual(entries.map { $0.shownTitle(renderer: renderer) }, ["H2O and x2", "The 2nd one"])
    }

    // MARK: - Linear

    /// The shapes whose cost the work pins measure, each at a size `count`:
    /// half tags (openers with no closer, closers with no opener, unfinished
    /// tags, glued unquoted values the refused `<` ends), pairs (N openers
    /// then N closers, eight names in turn, nested N deep, anchors nested N
    /// deep) and links (`<a>` around N Markdown links).
    private static let costShapes: [(String, (Int) -> String)] = {
        let eight = ["b", "strong", "i", "em", "code", "kbd", "span", "div"]
        return [
            ("N openers, no closer", { String(repeating: "<b>x ", count: $0) }),
            ("N closers, no opener", { String(repeating: "</b>x ", count: $0) }),
            ("unclosed quote", { String(repeating: "<a href=\"x ", count: $0) }),
            ("<a href=x> unclosed", { String(repeating: "<a href=x>t ", count: $0) }),
            ("one <a> around links", { "<a href=y>" + String(repeating: "[t](u) ", count: $0) + "</a>" }),
            ("<b without >", { String(repeating: "<b x ", count: $0) }),
            ("<b x=y glued", { String(repeating: "<b x=y", count: $0) }),
            ("N openers then N closers", {
                String(repeating: "<b>", count: $0) + "x" + String(repeating: "</b>", count: $0)
            }),
            ("eight names in turn", { count in
                (0..<count).map { "<\(eight[$0 % 8])>x" }.joined() + (0..<count).map { "</\(eight[$0 % 8])> " }.joined()
            }),
            ("a pair nested N deep", {
                String(repeating: "<code><i>", count: $0) + "x" + String(repeating: "</i></code>", count: $0)
            }),
            ("anchors nested N deep", {
                String(repeating: "<a href=x>t ", count: $0) + "x" + String(repeating: " u</a>", count: $0)
            }),
            ("sup openers after tags only", {
                String(repeating: "<i><sup>", count: $0) + "x" + String(repeating: "</sup></i>", count: $0)
            }),
            ("sub after text", { String(repeating: "x<sub>1</sub> ", count: $0) }),
            ("sups nested N deep after text", {
                "x" + String(repeating: "<sup>", count: $0) + "y" + String(repeating: "</sup>", count: $0) + " z"
            }),
            ("whole-line pairs", { String(repeating: "<sub><b>a</b></sub><br>", count: $0) }),
            ("closers before tags then text", {
                String(repeating: "<sub>", count: $0) + "a" + String(repeating: "</sub><i>", count: $0) + "z"
            }),
        ]
    }()

    /// Thousands of `<` cost linear work: the bytes the tag lexer looks at,
    /// the open-tag stack operations, the link fill and the spaces pass,
    /// counted (`MarkdownRenderer.inlineTagWorkForTesting`, DEBUG, per
    /// thread) at N and 4N, never timed: 4N costs 4 times N (within 8 %).
    /// `<b x=y` glued is the shape the refused `<` keeps linear (without it
    /// every scan runs to the end of the line: x16).
    func testThousandsOfTagsAreLinear() {
        #if DEBUG
        let renderer = self.renderer
        func work(_ line: String) -> Int {
            MarkdownRenderer.inlineTagWorkForTesting = 0
            _ = renderer.renderInline(line)
            return MarkdownRenderer.inlineTagWorkForTesting
        }
        for (name, make) in Self.costShapes {
            let line = make(500)
            let small = work(line)
            let large = work(make(2000))
            XCTAssertGreaterThan(small, 0, name)
            XCTAssertLessThanOrEqual(small, 8 * line.utf8.count, "\(name): \(small) for \(line.utf8.count) bytes")
            let ratio = Double(large) / Double(max(small, 1))
            XCTAssertEqual(ratio, 4, accuracy: 0.32, "\(name): N \(small), 4N \(large)")
        }
        MarkdownRenderer.inlineTagWorkForTesting = 0
        #endif
    }

    /// The work counter is the calling thread's (as the parser's
    /// `ScanCounter`): tests run in parallel and parses run off-main, so a
    /// render on another thread never adds to this thread's count
    /// (constraint 28).
    func testTheTagWorkCounterCountsThisThreadOnly() {
        #if DEBUG
        let renderer = self.renderer
        MarkdownRenderer.inlineTagWorkForTesting = 0
        final class Count: @unchecked Sendable { var value = 0 }
        let done = DispatchSemaphore(value: 0), there = Count()
        Thread.detachNewThread {
            MarkdownRenderer.inlineTagWorkForTesting = 0
            _ = renderer.renderInline("x <b>y</b> z")
            there.value = MarkdownRenderer.inlineTagWorkForTesting
            done.signal()
        }
        done.wait()
        XCTAssertGreaterThan(there.value, 0, "the other thread counted its own work")
        XCTAssertEqual(MarkdownRenderer.inlineTagWorkForTesting, 0, "nothing counted on this thread")
        #endif
    }

    /// The same shapes through the whole pass and its drawing, by CPU cost
    /// at n and 8n (`CostScaling`: linear ~8x, quadratic ~64x).
    func testTheInlinePassOverThousandsOfTagsIsLinear() {
        let renderer = self.renderer
        for (name, make) in Self.costShapes {
            let cost = CostScaling.compare(small: 300, limit: 24) { count in
                let line = make(count)
                return { _ = renderer.renderInline(line) }
            }
            XCTAssertLessThan(cost.ratio, 24, "\(name): \(cost)")
        }
    }
}
