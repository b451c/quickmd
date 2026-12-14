//
//  InlineHTMLTests.swift
//  QuickMDTests
//
//  Inline HTML tags are drawn (1.18, #68 T1).
//

import XCTest
import SwiftUI
import AppKit

/// `<b>`, `<strong>`, `<i>`, `<em>`, `<code>`, `<kbd>`, `<a href>` and
/// `<span>` in running text are drawn as formatting, by the one linear
/// inline pass (`HTMLInlineTag`: one vocabulary, one byte lexer; a tag is a
/// span boundary, never a node). Before 1.18 they showed as raw markup.
/// Cases marked "GitHub" quote `gh api markdown -f mode=gfm` (ids:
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
    /// (`TextDirection.isNeutral`, `boldLook`, `footnoteLook`).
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
            XCTAssertEqual(drawn, RendererTests.runDump(wrap(markdown)), kind)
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

    /// The layout tags met inside text draw nothing and keep their content;
    /// `<sub>`, `<sup>` and unknown names are no tags of the vocabulary (text,
    /// as before 1.18), and neither are autolinks or generics.
    func testWhatIsNotDrawnAndWhatStaysText() {
        check([
            ("x <div>y</div> <center>z</center> <p>w</p> <h2>h</h2> a<hr>b", "x y z w h ab"),
            ("H<sub>2</sub>O and x<sup>2</sup>", "H<sub>2</sub>O and x<sup>2</sup>"),
            ("Vec<T> and <foo>bar</foo> and <details>", "Vec<T> and <foo>bar</foo> and <details>"),
            ("<https://e.example/> and <a@b.example>", "<https://e.example/>{https://e.example/} and <mailto:a@b.example>{a@b.example}"),
        ])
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

    /// GitHub: `<b>xy</b>` for `<b>x</strong>y` — `</strong>` closes no
    /// `<b>`: one open-tag stack per NAME, not per look.
    func testAClosingTagClosesOnlyItsOwnName() {
        check([("<b>x</strong>y", "B{xy}"), ("<i>x</em>y</i> z", "I{xy} z")])
    }

    /// An unclosed tag ends with its paragraph: never carried into the next
    /// block (GitHub's browser would: `un <b>closed</b></p><b><p>next`).
    func testAnUnclosedTagEndsWithItsParagraph() {
        let blocks = parse("un <b>closed\n\nnext <code>c\n\n- item")
        let texts = blocks.compactMap { block -> String? in
            guard case .text(let attributed) = block.content else { return nil }
            return InlineSyntaxTests.structure(of: attributed)
        }
        XCTAssertEqual(texts.first, "un B{closed}")
        XCTAssertEqual(texts.dropFirst().first, "next C{c}")
        XCTAssertTrue(texts.last?.hasSuffix("item") == true && !(texts.last?.contains("C{") ?? true), "\(texts)")
    }

    /// A stray closer draws nothing (a browser ignores it), and the spaces
    /// around it read as one, as a browser shows them.
    func testAStrayCloserDrawsNothing() {
        check([("stray </b> closer </i> and </a> here </code>", "stray closer and here")])
    }

    /// GitHub: `a <b>b c</b>` for `a <b/>b c` — on an element with content
    /// the `/` means nothing, so it opens. Void `<br/>` and `<hr/>` stay
    /// what they were.
    func testASelfClosingTagOpens() {
        check([("a <b/>b c", "a B{b c}"), ("x<span/>y", "xy")])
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
            ("x </b>", "x"),
            ("x <b>y </b>", "x B{y}"),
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

    /// GitHub: `a <a href=one>one </a><a href=two>two</a> three` — an `<a>`
    /// while one is open closes it; an unclosed one ends with the paragraph.
    func testANewAnchorClosesTheOpenOne() {
        check([
            ("a <a href=\"https://one.example/\">one <a href=\"https://two.example/\">two</a> three",
             "a <https://one.example/>{one }<https://two.example/>{two} three"),
            ("x <a href=\"https://e.example/\">to the end", "x <https://e.example/>{to the end}"),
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
        XCTAssertEqual(structure("x <a href=\"docs/(x).md\">t</a>"), "x <a href=\"docs/(x).md\">t")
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

    /// A table cell is cut at its pipes before the inline pass (GFM): a tag
    /// split by one is a tag only where it is whole.
    func testATableCellWithAPipeNearATag() {
        guard case .table(_, let rows, _, _)? = parse("| h | i |\n|---|---|\n| <b>a|b</b> |").first?.content else {
            return XCTFail("a table")
        }
        let cells = rows[0].map { InlineSyntaxTests.structure(of: renderer.renderInline($0)) }
        XCTAssertEqual(cells, ["B{a}", "b"])
    }

    /// Front matter is shown as written (GitHub shows it as text): no tag
    /// draws there — but `<br>` breaks as it did in 1.17.
    func testFrontMatterValuesKeepTheirTags() {
        let value = renderer.renderInline("<b>x</b> <a href=\"docs/x.md\">l</a> a<br>b",
                                          literalBackslashes: true, literalEntities: true)
        XCTAssertEqual(InlineSyntaxTests.structure(of: value), "<b>x</b> <a href=\"docs/x.md\">l</a> a\u{2028}b")
    }

    /// A `<details>` summary keeps what it drew before 1.18: its caption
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

    func testContentsListsTheTitleWithoutTags() {
        let entries = ToCEntry.entries(of: parse("## Hello <b>World</b> and <code>run</code>"))
        XCTAssertEqual(entries.first?.shownTitle(renderer: renderer), "Hello World and run")
    }

    // MARK: - Linear

    /// Thousands of `<` cost linear work: the bytes the tag lexer looks at,
    /// the open-tag stack operations and the link fill, counted
    /// (`MarkdownRenderer.inlineTagWorkForTesting`, DEBUG) at N and 4N,
    /// never timed.
    func testThousandsOfTagsAreLinear() {
        #if DEBUG
        let saved = MarkdownRenderer.inlineTagWorkForTesting
        defer { MarkdownRenderer.inlineTagWorkForTesting = saved }
        let renderer = self.renderer
        func work(_ line: String) -> Int {
            MarkdownRenderer.inlineTagWorkForTesting = 0
            _ = renderer.renderInline(line)
            return MarkdownRenderer.inlineTagWorkForTesting
        }
        let inputs: [(String, (Int) -> String)] = [
            ("unclosed <b>", { String(repeating: "<b>x ", count: $0) }),
            ("stray </b>", { String(repeating: "</b>x ", count: $0) }),
            ("unclosed quote", { String(repeating: "<a href=\"x ", count: $0) }),
            ("<a href=x>", { String(repeating: "<a href=x>t ", count: $0) }),
            ("one <a> around links", { "<a href=y>" + String(repeating: "[t](u) ", count: $0) + "</a>" }),
            ("<b without >", { String(repeating: "<b x ", count: $0) }),
            ("nested <code>", { String(repeating: "<code><i>", count: $0) + "x" }),
        ]
        for (name, make) in inputs {
            let line = make(500)
            let small = work(line)
            let large = work(make(2000))
            XCTAssertGreaterThan(small, 0, name)
            XCTAssertLessThanOrEqual(small, 4 * line.utf8.count, "\(name): \(small) for \(line.utf8.count) bytes")
            XCTAssertLessThanOrEqual(large, 4 * small + 2_000, "\(name): N \(small), 4N \(large)")
        }
        #endif
    }

    /// The same inputs through the whole pass and its drawing, by CPU cost
    /// at n and 8n (`CostScaling`: linear ~8x, quadratic ~64x).
    func testTheInlinePassOverThousandsOfTagsIsLinear() {
        let renderer = self.renderer
        for unit in ["<b>x ", "</b>x ", "<a href=\"x ", "<a href=x>t ", "<b x ", "<code><i>"] {
            let cost = CostScaling.compare(small: 300, limit: 24) { count in
                let line = String(repeating: unit, count: count)
                return { _ = renderer.renderInline(line) }
            }
            XCTAssertLessThan(cost.ratio, 24, "\(unit): \(cost)")
        }
        let links = CostScaling.compare(small: 300, limit: 24) { count in
            let line = "<a href=y>" + String(repeating: "[t](u) ", count: count) + "</a>"
            return { _ = renderer.renderInline(line) }
        }
        XCTAssertLessThan(links.ratio, 24, "one <a> around links: \(links)")
    }
}
