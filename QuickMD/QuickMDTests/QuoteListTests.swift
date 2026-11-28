import XCTest
import SwiftUI
import AppKit

/// Lists inside quotes and alerts (1.17, T5m). Until 1.17 a quote's or an
/// alert's body was inline text line by line (`renderQuotedBody` →
/// `renderInline`), so `> - [ ] a task` showed the literal "- [ ]", and the
/// typed numbers, as in 1.16.0. A list line there is now drawn as a list
/// line outside: the same markers (bullets, counted numbers —
/// `orderedMarkers` decides the run and the hang —, task boxes), the same
/// text x (`listItemColumn`), the same nesting (`ListNesting`), an item's
/// later paragraph at its text. What is not a list line stays exactly the
/// quote text it was. Expected structures come from GitHub's renderer
/// (`gh api markdown -f mode=gfm`, 2026-11-27), quoted at each test.
final class QuoteListTests: XCTestCase {

    private let theme = MarkdownTheme.cached(for: .light)

    private func parse(_ markdown: String) -> [MarkdownBlock] {
        MarkdownBlockParser(theme: theme).parse(markdown)
    }

    /// Formulas as fixed-size pictures: a body with one is measured (and
    /// converted) in the same pass.
    private static let stubMath = MathRendering(
        inlineImage: { _, _, _ in NSImage(size: NSSize(width: 24, height: 12)) },
        displayHeight: { _, _, _ in 40 })

    /// The string the view shows for every block (`converted`), in order.
    private func shown(_ markdown: String) throws -> [NSAttributedString] {
        let blocks = parse(markdown)
        let measured = BlockHeightMeasurer.measure(blocks: blocks, theme: theme, fontScale: 1, contentWidth: 700,
                                                   math: Self.stubMath)
        return try blocks.map { try XCTUnwrap(measured.converted[$0.id], "\($0.id) in \(markdown.debugDescription)") }
    }

    /// The one quote or alert of `markdown`: the string its view shows.
    private func quoteBody(_ markdown: String) throws -> NSAttributedString {
        let blocks = parse(markdown)
        let index = try XCTUnwrap(blocks.firstIndex {
            if case .blockquote = $0.content { return true }
            if case .alert = $0.content { return true }
            return false
        }, markdown.debugDescription)
        return try shown(markdown)[index]
    }

    /// The text of each line (paragraph) of `string`.
    private func lines(_ string: NSAttributedString) -> [String] {
        var result: [String] = []
        let text = string.string as NSString
        text.enumerateSubstrings(in: NSRange(location: 0, length: text.length), options: .byParagraphs) { line, _, _, _ in
            result.append(line ?? "")
        }
        return result
    }

    /// What decides how each line of `string` looks: its characters, where
    /// its first and wrapped lines start, and every run's size, traits,
    /// colour, kern and strike (roles compared between two renders, never a
    /// font name or an sRGB value).
    private func signature(_ string: NSAttributedString) -> [String] {
        var result: [String] = []
        let text = string.string as NSString
        text.enumerateSubstrings(in: NSRange(location: 0, length: text.length), options: .byParagraphs) {
            line, range, _, _ in
            let style = range.length > 0
                ? string.attribute(.paragraphStyle, at: range.location, effectiveRange: nil) as? NSParagraphStyle : nil
            var runs: [String] = []
            string.enumerateAttributes(in: range, options: []) { attributes, run, _ in
                let font = attributes[.font] as? NSFont
                let color = (attributes[.foregroundColor] as? NSColor)?.usingColorSpace(.sRGB)
                runs.append([text.substring(with: run),
                             font.map { "\($0.pointSize) \($0.fontDescriptor.symbolicTraits.rawValue)" } ?? "-",
                             color.map { String(format: "%.3f %.3f %.3f %.3f", $0.redComponent, $0.greenComponent,
                                                $0.blueComponent, $0.alphaComponent) } ?? "-",
                             (attributes[.kern] as? CGFloat).map { String(format: "k%.3f", $0) } ?? "",
                             attributes[.strikethroughStyle] == nil ? "" : "strike"].joined(separator: "|"))
            }
            result.append("\(line ?? "") @ \(style.map { String(format: "%.3f/%.3f", $0.firstLineHeadIndent, $0.headIndent) } ?? "-") \(runs.joined(separator: " "))")
        }
        return result
    }

    // MARK: - Drawn as outside

    /// The fixture of the window run (scratchpad e2e `t5s-all.md`):
    /// `<blockquote><ul class="contains-task-list"><li …><input … disabled> a task …</li>…<li>a plain item …</li></ul></blockquote>`.
    /// Each line is the list line outside a quote: box or bullet, the text
    /// at the same x, a done task struck through in its roles' colours.
    func testATaskListInAQuoteIsDrawnAsOutside() throws {
        let list = "- [ ] a task inside a quote\n- [x] a done task inside a quote\n- a plain item inside a quote"
        let quote = try quoteBody(list.split(separator: "\n").map { "> " + $0 }.joined(separator: "\n"))
        XCTAssertEqual(lines(quote), ["☐ a task inside a quote", "☑ a done task inside a quote",
                                      "• a plain item inside a quote"])
        XCTAssertEqual(signature(quote), signature(try shown(list)[0]))
    }

    /// An ordered list counts as outside (constraint 30): `1.` ten times
    /// shows 1 … 10, every text at the edge of the widest number;
    /// `<blockquote><ol><li>…</li>…</ol></blockquote>`.
    func testAnOrderedListInAQuoteCountsAndHangsAsOutside() throws {
        let list = (1...10).map { _ in "1. step" }.joined(separator: "\n")
        let quote = try quoteBody(list.split(separator: "\n").map { "> " + $0 }.joined(separator: "\n"))
        XCTAssertEqual(lines(quote), (1...10).map { "\($0). step" })
        XCTAssertEqual(signature(quote), signature(try shown(list)[0]))
        // A run ends where an unowned paragraph stands, and the next one
        // starts at its own first number:
        // `<blockquote><ol><li>a</li><li>b</li></ol><p>text</p><ol start="3"><li>c</li></ol></blockquote>`.
        XCTAssertEqual(lines(try quoteBody("> 1. a\n> 2. b\n>\n> text\n>\n> 3. c")),
                       ["1. a", "2. b", " ", "text", " ", "3. c"])
        // …and goes on past a paragraph its item owns:
        // `<blockquote><ol><li><p>a</p><p>para</p></li><li><p>b</p></li></ol></blockquote>`.
        XCTAssertEqual(lines(try quoteBody("> 1. a\n>\n>    para\n>\n> 1. b")),
                       ["1. a", " ", "    para", " ", "2. b"])
    }

    /// Nesting is the document's (`ListNesting`), bullets and numbers mixed:
    /// `<blockquote><ul><li>a<ul><li>b<ol><li>c</li></ol></li></ul></li></ul></blockquote>`.
    func testANestedListInAQuoteNestsAsOutside() throws {
        let list = "- a\n  - b\n    1. c\n    2. d\n- e"
        let quote = try quoteBody(list.split(separator: "\n").map { "> " + $0 }.joined(separator: "\n"))
        XCTAssertEqual(signature(quote), signature(try shown(list)[0]))
    }

    /// A body keeps its FIRST line's indent, as every other line's: inside it
    /// indentation decides nesting. Until the fix the body was trimmed as one
    /// string, which took that one indent away (harmless while a quote's list
    /// lines were text), so `>   1. a⏎>   1. b⏎>   1. c` drew 1, then a
    /// nested 1 and 2. GitHub: `<blockquote><ol><li>a</li><li>b</li><li>c</li></ol></blockquote>`,
    /// `<blockquote><ul><li>a</li><li>b</li></ul></blockquote>` for the bullets,
    /// the tab, the blank first line, and the note's
    /// `<div class="markdown-alert markdown-alert-note">…<ol><li>a</li><li>b</li></ol></div>`.
    func testAListWhoseFirstItemIsIndentedDrawsAsOutside() throws {
        for (quote, outside) in [(">   1. a\n>   1. b\n>   1. c", "  1. a\n  1. b\n  1. c"),
                                 (">   - a\n>   - b", "  - a\n  - b"),
                                 // A tab after `>`: two columns of indent
                                 // (CommonMark; a tab-indented line at the
                                 // document's top would be indented code).
                                 (">\t- a\n>\t- b", "  - a\n  - b"),
                                 (">\n>   - a\n>   - b", "  - a\n  - b"),
                                 ("> [!NOTE]\n>   1. a\n>   1. b", "  1. a\n  1. b")] {
            XCTAssertEqual(signature(try quoteBody(quote)), signature(try shown(outside)[0]), quote.debugDescription)
        }
        XCTAssertEqual(lines(try quoteBody(">   1. a\n>   1. b\n>   1. c")), ["1. a", "2. b", "3. c"])
        // A first line of paragraph text loses its indent as before (it is
        // no text, CommonMark; GitHub `<blockquote><p>text more</p></blockquote>`):
        // the body of a quote without a list line is the one it always was.
        for markdown in [">   text\n> more", ">\n>   text\n> more", "> [!NOTE]\n>   text\n> more", ">\ttext\n> more"] {
            XCTAssertEqual(lines(try quoteBody(markdown)), ["text more"], markdown.debugDescription)
            guard let block = parse(markdown).first else { return XCTFail(markdown) }
            switch block.content {
            case .blockquote(let content, _), .alert(_, let content):
                XCTAssertEqual(content, "text\nmore", markdown.debugDescription)
            default:
                XCTFail(markdown.debugDescription)
            }
        }
    }

    /// Differential: generated lists whose first line is indented 0 to 3
    /// spaces, every later line anywhere from the margin to past the first
    /// item's text, bullets, numbers and tasks — each drawn inside a quote
    /// exactly as the same lines outside one (`signature`). And the same
    /// lists after `> ⇥` on every line, against the lines indented two
    /// columns more outside (the tab after `> ` is two columns, CommonMark;
    /// outside, a tab at the margin opens indented code).
    func testGeneratedListsDrawInAQuoteAsOutside() throws {
        var seed: UInt64 = 0x5DEECE66D
        func next(_ bound: Int) -> Int {
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            return Int((seed >> 33) % UInt64(bound))
        }
        let markers = ["- ", "1. ", "10. ", "2) ", "- [ ] ", "* "]
        let firstIndents = ["", " ", "  ", "   ", "\t"]
        var compared = 0
        for firstIndent in firstIndents {
            for _ in 0..<40 {
                let tab = firstIndent == "\t"
                var list = [(tab ? "" : firstIndent) + markers[next(markers.count)] + "a"]
                for line in 1..<(2 + next(4)) {
                    let indent = String(repeating: " ", count: next(7))
                    list.append(indent + markers[next(markers.count)] + "l\(line)")
                }
                let outside = list.map { (tab ? "  " : "") + $0 }.joined(separator: "\n")
                let quote = list.map { "> " + (tab ? "\t" : "") + $0 }.joined(separator: "\n")
                let outsideSignature = try shown(outside).flatMap(signature)
                XCTAssertEqual(signature(try quoteBody(quote)), outsideSignature, outside.debugDescription)
                compared += 1
            }
        }
        XCTAssertEqual(compared, 200)
    }

    /// The depth rule of the document's lists holds in a quote (one
    /// `ListLayout`, levels from `ListNesting.itemDepth`, a nested item
    /// under its parent's text): a list under `1.` / `10.` indented short of
    /// the text, four-space nesting, a bullet with a wide gap, one-column
    /// siblings, nested numbers — each drawn in the quote exactly as outside.
    func testNestingInAQuoteIsTheDocumentsDepthRule() throws {
        for list in ["1. First\n  - x\n1. Second", "10. a\n   - x\n10. b", "9. a\n  - x\n10. b\n   - y",
                     "- a\n    - b\n        - c\n    - d", "-   a\n  - b\n-   c", "1. a\n 1. b\n  1. c",
                     "- a\n  1. one\n  2. two\n     - deep\n- b", "1. 1. a\n   1. b\n2. c"] {
            let quote = try quoteBody(list.split(separator: "\n").map { "> " + $0 }.joined(separator: "\n"))
            XCTAssertEqual(signature(quote), signature(try shown(list)[0]), list.debugDescription)
        }
    }

    /// In a nested quote, in an alert and in a quote under a list item the
    /// body is drawn by the same rule:
    /// `<blockquote><blockquote><ul><li>a</li></ul><ol><li>one</li></ol></blockquote></blockquote>`,
    /// `<div class="markdown-alert markdown-alert-note">…<ul class="contains-task-list">…</ul></div>`,
    /// `<ul><li>an item<blockquote><ul><li>in a quote</li></ul><ol><li>one</li></ol></blockquote></li></ul>`.
    func testListsInANestedQuoteAnAlertAndAQuoteUnderAnItem() throws {
        let list = "- a\n1. one"
        let expected = signature(try shown(list)[0])
        XCTAssertEqual(signature(try quoteBody("> > - a\n> > 1. one")), expected)
        XCTAssertEqual(signature(try quoteBody("- an item\n  > - a\n  > 1. one")), expected)
        let tasks = "- [ ] open\n- [x] done"
        XCTAssertEqual(signature(try quoteBody("> [!NOTE]\n> - [ ] open\n> - [x] done")),
                       signature(try shown(tasks)[0]))
    }

    /// An item's later paragraph, and a line after a hard break in it, sit at
    /// the item's text as outside; a paragraph the item does not own stays
    /// quote text at the quote's margin:
    /// `<blockquote><ul><li><p>a</p><p>para</p></li><li><p>b</p></li></ul><p>after</p></blockquote>`.
    func testAnItemsParagraphInAQuoteSitsAtItsText() throws {
        let quote = try quoteBody("> - a\n>\n>   para\n>\n> - b\n>\n> after")
        XCTAssertEqual(lines(quote), ["• a", " ", "    para", " ", "• b", " ", "after"])
        let outside = try shown("- a\n\n  para")
        XCTAssertEqual(signature(quote)[0], signature(outside[0])[0])
        XCTAssertEqual(signature(quote)[2], signature(outside[1])[0], "at the item's text, as outside")
        XCTAssertEqual(signature(quote)[6], signature(try quoteBody("> x\n>\n> after"))[2],
                       "a paragraph at the margin is the quote's own text")
        // After a hard break inside the item: `<li>a<br>next</li>`. (A
        // backslash: two trailing spaces do not reach a quote's body, a
        // limit of its own.)
        let broken = try quoteBody("> - a\\\n> next")
        XCTAssertEqual(lines(broken), ["• a", "    next"])
        XCTAssertEqual(signature(broken), signature(try shown("- a\\\nnext")[0]))
    }

    /// Paragraphs before and after the list keep exactly the lines they had:
    /// no gap is added or taken inside the quote (constraint 18), the list's
    /// lines replace the literal ones one for one.
    func testParagraphsAroundTheListKeepTheQuotesOwnLines() throws {
        let quote = try quoteBody("> Before.\n>\n> - a\n> - b\n>\n> After.")
        let plain = try quoteBody("> Before.\n>\n> a\n>\n> b\n>\n> After.")
        XCTAssertEqual(lines(quote), ["Before.", " ", "• a", "• b", " ", "After."])
        XCTAssertEqual(signature(quote).first, signature(plain).first)
        XCTAssertEqual(signature(quote).last, signature(plain).last)
        // A list right under a paragraph line (GitHub: `<p>Before</p><ul>…`)
        // follows it on the next line, as the literal line did.
        XCTAssertEqual(lines(try quoteBody("> Before\n> - a")), ["Before", "• a"])
    }

    /// Inline Markdown, a formula and a footnote reference inside an item are
    /// the item's text exactly as outside (constraint 23: the one inline
    /// pass).
    func testInlineMarkdownInsideAnItemIsAsOutside() throws {
        let item = "- **bold** `code` [link](https://example.com) $x^2$ note[^1]"
        let quoted = try shown("> \(item)\n\n[^1]: The note.")
        let outside = try shown("\(item)\n\n[^1]: The note.")
        XCTAssertEqual(signature(quoted[0]), signature(outside[0]))
    }

    /// A task's box is decided on the line BEFORE its reference links, as
    /// outside a quote (`drawnItem` reads the box, the text after it is the
    /// inline pass with the definitions): with `[x]: url` defined,
    /// `> - [x] done [x]` draws the box and links only the later `[x]`, as
    /// `- [x] done [x]` does — in a quote, a nested item and an alert. (GitHub
    /// links the box's `[x]` in both places; the quote follows the document.)
    func testATaskBoxInAQuoteIsNoReferenceLink() throws {
        let definitions = "\n\n[x]: https://example.com/x\n[X]: https://example.com/big"
        func links(_ string: NSAttributedString) -> [String] {
            var result: [String] = []
            string.enumerateAttribute(.link, in: NSRange(location: 0, length: string.length)) { value, range, _ in
                if value != nil { result.append((string.string as NSString).substring(with: range)) }
            }
            return result
        }
        for list in ["- [x] done [x]\n- [X] big", "- a\n  - [x] nested [x]", "- - [x] on one line"] {
            let outside = try shown(list + definitions)[0]
            for quote in [list.split(separator: "\n").map { "> " + $0 }.joined(separator: "\n"),
                          "> [!NOTE]\n" + list.split(separator: "\n").map { "> " + $0 }.joined(separator: "\n")] {
                let body = try quoteBody(quote + definitions)
                XCTAssertEqual(signature(body), signature(outside), quote.debugDescription)
                XCTAssertEqual(links(body), links(outside), quote.debugDescription)
            }
        }
        XCTAssertEqual(lines(try quoteBody("> - [x] done [x]\n> - [X] big" + definitions)), ["☑ done x", "☑ big"])
    }

    // MARK: - What stays quote text

    /// What only looks like a list line stays the text it was: inside a
    /// fenced block in the quote (`<blockquote><pre><code>- x</code></pre></blockquote>`),
    /// inside a code span, `>-x` (no space after the marker: no item, as
    /// in the document), and an item that may not interrupt a paragraph
    /// (`> text⏎> 2. item`: `<p>text<br>2. item</p>` — only a bullet or `1.`
    /// interrupts one, the document's own rule, `joinSoftBreaksIndexed`).
    func testWhatOnlyLooksLikeAListLineStaysText() throws {
        for markdown in ["> ```\n> - x\n> 1. y\n> ```", "> `- x` and `1. y`", ">-x", "> text\n> 2. item",
                         "> ```\n> - [ ] x\n> ```\n> text"] {
            let quote = try quoteBody(markdown)
            XCTAssertFalse(quote.string.contains("•") || quote.string.contains("☐"), markdown.debugDescription)
            XCTAssertEqual(signature(quote), signature(literal(markdown)), markdown.debugDescription)
        }
    }

    /// A quote without a list line is the string it always was: every line
    /// inline Markdown (the pre-1.17 rule, written out here as the oracle).
    func testAQuoteWithoutAListLineIsUnchanged() throws {
        for markdown in ["> plain text\n> on two lines\n>\n> # not a heading\n>\n> ---",
                         "> **bold** and `code`  \n> after a hard break", "> [!WARNING]\n> careful\n>\n> really",
                         "> ```\n> code\n> ```", "> 1984\\. A year", "> $$x^2$$"] {
            XCTAssertEqual(signature(try quoteBody(markdown)), signature(literal(markdown)), markdown.debugDescription)
        }
    }

    /// The quote body `markdown` as 1.16 drew it: each shown line inline
    /// Markdown, blank ones a space (`renderQuotedBody` before 1.17).
    private func literal(_ markdown: String) -> NSAttributedString {
        let block = parse(markdown).first { if case .blockquote = $0.content { return true }
                                            if case .alert = $0.content { return true }; return false }!
        let content: String
        switch block.content {
        case .blockquote(let body, _): content = body
        case .alert(_, let body): content = body
        default: content = ""
        }
        let renderer = MarkdownRenderer(theme: theme)
        var result = AttributedString()
        let shownLines = MarkdownRenderer.quotedBodyLines(content)
        for (index, line) in shownLines.enumerated() {
            switch line {
            case .blank: result.append(AttributedString(" "))
            case .text(let text): result.append(renderer.renderInline(text))
            case .displayMath(let latex):
                var source = AttributedString("$$" + latex.replacingOccurrences(of: "\n", with: " ") + "$$")
                source.setDualFont(size: 14, fonts: theme.fonts)
                source.setDualForeground(theme.textColor)
                source[DisplayMathAttribute.self] = latex
                result.append(source)
            }
            if index < shownLines.count - 1 { result.append(AttributedString("\n")) }
        }
        return BlockTextConverter.quotedBody(result, renderer: renderer, math: Self.stubMath)
    }

    // MARK: - Every reader

    /// Print draws each line of the body from the same per-line render as
    /// the screen: both print views iterate `printedQuotedBody` (they live
    /// outside the test target, so the printed lines are decided and pinned
    /// here) — a quote's and an alert's list lines print their bullets, boxes
    /// and counted numbers, as the screen draws them, blanks and display
    /// formulas keep their places. Search finds what is shown: the bullet
    /// and the counted number, never the typed markers.
    func testPrintAndSearchReadTheDrawnLines() throws {
        let content = "- a\n1. one\n1. two"
        let renderer = MarkdownRenderer(theme: theme)
        func printed(_ content: String) -> [String] {
            renderer.printedQuotedBody(content).map { line in
                switch line {
                case .blank: return "<blank>"
                case .text(let text): return String(text.characters)
                case .formula(let latex, let followsDisplay, let indent):
                    return "<$$\(latex)$$ \(followsDisplay)\(indent > 0 ? " under an item" : "")>"
                }
            }
        }
        XCTAssertEqual(printed(content), ["• a", "1. one", "2. two"])
        XCTAssertEqual(printed(content).joined(separator: "\n"), String(renderer.renderQuotedBody(content).characters))
        XCTAssertEqual(printed("Steps:\n\n1. one\n1. two\n- [ ] open\n\n$$x$$\n$$y$$"),
                       ["Steps:", "<blank>", "1. one", "2. two", "☐ open", "<blank>", "<$$x$$ false>", "<$$y$$ true>"])
        for (markdown, body) in [("> - [x] done\n> 1. one", ["☑ done", "1. one"]),
                                 ("> [!TIP]\n> - [x] done\n> 1. one", ["☑ done", "1. one"])] {
            guard let block = parse(markdown).first else { return XCTFail(markdown) }
            switch block.content {
            case .blockquote(let content, _), .alert(_, let content):
                XCTAssertEqual(printed(content), body, markdown.debugDescription)
            default:
                XCTFail(markdown.debugDescription)
            }
        }
        let blocks = parse("> - a\n> 1. one\n> 1. two")
        XCTAssertEqual(DocumentSearch.computeMatches(in: blocks, term: "2. two").matchBlockIds.count, 1)
        XCTAssertEqual(DocumentSearch.computeMatches(in: blocks, term: "- a").matchBlockIds.count, 0)
    }

    /// A `<br>` (a line break inside the text, U+2028), a `<br>` line
    /// standing alone, list lines and two-space hard breaks in ONE quote:
    /// each keeps its own reading. The `<br>` parts are drawn as without the
    /// list (an empty line for the standing tag: a quote's text, as release
    /// 209b7d0 draws it), the list as outside a quote with its `<br>` and
    /// hard break (the line after a break at the item's text), the hard
    /// breaks end their lines; print writes the item's `<br>` lead as the
    /// document's list does (`printedLines`).
    func testABreakTagAListAndAHardBreakInOneQuote() throws {
        let br = MarkdownRenderer.lineBreak
        let body = ["Intro one<br>two", "", "<br>", "", "- item one<br>more", "- [x] task  ", "  after the break",
                    "1. one", "1. two", "", "end  ", "line"]
        let markdown = body.map { $0.isEmpty ? ">" : "> " + $0 }.joined(separator: "\n")
        let drawn = try quoteBody(markdown)
        XCTAssertEqual(lines(drawn), ["Intro one\(br)two", " ", "", " ", "• item one\(br)more", "☑ task",
                                      "    after the break", "1. one", "2. two", " ", "end", "line"])
        // The `<br>` lines read as in a quote without list lines.
        let withoutList = try quoteBody("> Intro one<br>two\n>\n> <br>\n>\n> end  \n> line")
        XCTAssertEqual(Array(signature(drawn).prefix(4)), Array(signature(withoutList).prefix(4)))
        XCTAssertEqual(Array(signature(drawn).suffix(2)), Array(signature(withoutList).suffix(2)))
        // The list as outside a quote, its `<br>` and its hard break too.
        let list = "- item one<br>more\n- [x] task  \n  after the break\n1. one\n1. two"
        XCTAssertEqual(Array(signature(drawn)[4...8]), try shown(list).flatMap(signature))
        // Print: the item's `<br>` lead as the document's list prints it.
        guard case .blockquote(let content, _) = try XCTUnwrap(parse(markdown).first).content else {
            return XCTFail("quote")
        }
        let printed = MarkdownRenderer(theme: theme).printedQuotedBody(content).compactMap { line -> String? in
            if case .text(let text) = line { return String(MarkdownRenderer.printedLines(text).characters) }
            return nil
        }
        guard case .text(let outside) = try XCTUnwrap(parse(list).first).content else { return XCTFail("list") }
        let printedOutside = String(MarkdownRenderer.printedLines(outside).characters).split(separator: "\n").map(String.init)
        XCTAssertEqual(Array(printed[2...6]), printedOutside)
    }

    /// Print and Export as PDF, in the standard look and in a document's
    /// theme (`ExportOptions`, 1.17): the printed quote and alert render
    /// with the options' theme (`MarkdownRenderer(theme: options.theme)`,
    /// as `PrintableBlockquoteView` / `PrintableAlertView` do) and draw the
    /// lines of `printedQuotedBody` — so a list, a task and a hard break are
    /// all there, every run in a colour ROLE of that theme, as the
    /// document's list: a checked box in the checkbox colour, its text in the
    /// secondary colour, an open box and the rest in the text colour
    /// (constraint 28: roles, never sRGB values).
    func testAPrintedQuoteListIsInTheExportsThemeColours() throws {
        let light = MarkdownTheme.cached(for: .light)
        let dracula = MarkdownTheme.theme(named: ThemeName.dracula, colorScheme: .dark)
        XCTAssertNotEqual(dracula.textColor, light.textColor, "a theme that changes the colours")
        let body = "> Steps:\n> - [x] done\n> - [ ] open  \n>   after the break\n> 1. one\n> 1. two"
        for options in [ExportOptions(theme: light, palette: .standard(theme: light)), .documentTheme(dracula)] {
            let theme = options.theme
            let renderer = MarkdownRenderer(theme: theme)
            for markdown in [body, "> [!NOTE]\n" + body] {
                let tag = "\(theme.isDark ? "themed" : "standard") \(markdown.debugDescription)"
                guard let block = MarkdownBlockParser(theme: theme).parse(markdown).first else { return XCTFail(tag) }
                let content: String
                switch block.content {
                case .blockquote(let text, _), .alert(_, let text): content = text
                default: return XCTFail(tag)
                }
                let printed: [AttributedString] = renderer.printedQuotedBody(content).compactMap {
                    if case .text(let text) = $0 { return text }
                    return nil
                }
                XCTAssertEqual(printed.map { String($0.characters) },
                               ["Steps:", "☑ done", "☐ open", "    after the break", "1. one", "2. two"], tag)
                let roles: [(String, Color)] = [("text", theme.textColor), ("checkbox", theme.checkboxColor),
                                                ("secondary", theme.secondaryTextColor)]
                func role(_ text: AttributedString, _ word: String) -> String? {
                    guard let range = text.range(of: word),
                          let color = text[range].runs.first?[AttributeScopes.SwiftUIAttributes.ForegroundColorAttribute.self]
                    else { return nil }
                    return roles.first { $0.1 == color }?.0
                }
                XCTAssertEqual(role(printed[0], "Steps"), "text", tag)
                XCTAssertEqual(role(printed[1], "☑"), "checkbox", tag)
                XCTAssertEqual(role(printed[1], "done"), "secondary", tag)
                XCTAssertEqual(role(printed[2], "☐"), "text", tag)
                XCTAssertEqual(role(printed[2], "open"), "text", tag)
                XCTAssertEqual(role(printed[3], "after"), "text", tag)
                XCTAssertEqual(role(printed[5], "two"), "text", tag)
            }
        }
    }

    /// The row is measured with the string the view shows, wrapped items
    /// hanging under their text: a long item in a narrow quote takes the
    /// height of its string laid out at the quote's body width.
    func testTheMeasuredHeightIsTheShownStrings() throws {
        let words = (0..<80).map { String(repeating: "w", count: 1 + $0 % 6) }.joined(separator: " ")
        let markdown = "> - \(words)\n> 1. \(words)"
        let blocks = parse(markdown)
        let measured = BlockHeightMeasurer.measure(blocks: blocks, theme: theme, fontScale: 1, contentWidth: 360,
                                                   math: nil)
        let string = try XCTUnwrap(measured.converted[blocks[0].id])
        let ink = BlockHeightMeasurer.textInk(text: string, width: BlockLayout.Quote.bodyWidth(contentWidth: 360,
                                                                                              level: 1, listInset: 0))
        XCTAssertEqual(measured.table.heights[0], ink.height + 2 * BlockLayout.Quote.verticalPadding, accuracy: 0.01)
        XCTAssertEqual(lines(string).map { $0.prefix(2) }, ["• ", "1."])
        XCTAssertGreaterThan(ink.height, 6 * 14, "the items wrap")
    }

    /// The gap above a list in a quote is the quote's own (owner's decision,
    /// 2026-11-27: no rhythm change): right under a paragraph line the list
    /// follows on the next line with no gap, as a second line of the
    /// paragraph would (`> para\⏎> b`); a blank `>` line between them gives
    /// exactly the gap between two paragraphs of a quote (`> para⏎>⏎> b`) —
    /// in a quote and in an alert.
    func testABlankQuoteLineGivesAListTheParagraphGap() throws {
        func row(_ markdown: String) throws -> (lines: [String], height: CGFloat) {
            let blocks = parse(markdown)
            let measured = BlockHeightMeasurer.measure(blocks: blocks, theme: theme, fontScale: 1, contentWidth: 700,
                                                       math: nil)
            let string = try XCTUnwrap(measured.converted[blocks[0].id], markdown.debugDescription)
            return (lines(string), measured.table.heights[0])
        }
        for opening in ["", "> [!NOTE]\n"] {
            let tight = try row(opening + "> para\n> - a")
            let spaced = try row(opening + "> para\n>\n> - a")
            let oneParagraph = try row(opening + "> para\\\n> b")
            let twoParagraphs = try row(opening + "> para\n>\n> b")
            XCTAssertEqual(tight.lines, ["para", "• a"], opening)
            XCTAssertEqual(spaced.lines, ["para", " ", "• a"], opening)
            XCTAssertEqual(oneParagraph.lines, ["para", "b"], opening)
            XCTAssertEqual(twoParagraphs.lines, ["para", " ", "b"], opening)
            XCTAssertEqual(tight.height, oneParagraph.height, opening)
            XCTAssertEqual(spaced.height, twoParagraphs.height, opening)
            XCTAssertLessThan(tight.height, spaced.height, opening)
        }
    }

    /// A task box inside a quote or an alert keeps the plain line's height,
    /// as outside one (`TaskBoxLine`): the boxes are tagged in the shown
    /// string, and the measured rows of `- [ ] a` / `- [x] b` are those of
    /// `- a` / `- b` — in a quote, an alert and a quote under an item.
    func testATaskBoxInAQuoteKeepsThePlainLinesHeight() throws {
        for (task, plain) in [("> - [ ] a\n> - [x] b", "> - a\n> - b"),
                              ("> [!NOTE]\n> - [ ] a\n> - [x] b", "> [!NOTE]\n> - a\n> - b"),
                              ("- item\n\n  > - [ ] a\n  > - [x] b", "- item\n\n  > - a\n  > - b")] {
            let heights = [task, plain].map { markdown -> [CGFloat] in
                let blocks = parse(markdown)
                return BlockHeightMeasurer.measure(blocks: blocks, theme: theme, fontScale: 1, contentWidth: 700,
                                                   math: nil).table.heights
            }
            XCTAssertEqual(heights[0], heights[1], task.debugDescription)
            let body = try quoteBody(task)
            let boxes = (0..<body.length).filter { body.attribute(.taskBox, at: $0, effectiveRange: nil) as? Bool == true }
            XCTAssertEqual(boxes.map { (body.string as NSString).substring(with: NSRange(location: $0, length: 1)) },
                           ["☐", "☑"], task.debugDescription)
        }
    }

    /// One pass over the body: linear in its lines (`CostScaling`).
    func testAListInAQuoteIsDrawnInLinearTime() {
        let renderer = MarkdownRenderer(theme: theme)
        let result = CostScaling.compare(small: 200, limit: 24) { n in
            let content = (1...n).map { "\($0). item\n   - nested \($0)" }.joined(separator: "\n")
            return { _ = renderer.renderQuotedBody(content) }
        }
        XCTAssertLessThanOrEqual(result.ratio, 24, "\(result) (quadratic would be ~64×)")
    }

    // MARK: - A fence after a list line

    /// A fence right after a list line in a quote or an alert ends the
    /// item's paragraph and the list, as the document's own block loop does
    /// (`- a⏎```⏎code⏎```` is a list and a code block; CommonMark: a fence
    /// interrupts a paragraph, and a line short of the item's text column is
    /// no lazy continuation of it): `> - a⏎> ```⏎> code⏎> ```` was drawn
    /// "• a code", the fence and its code glued into the item. The quote now
    /// draws that fence as it draws one after a blank line (a quote shows a
    /// fenced block as its code span: it has no code block of its own). So
    /// do an ordered item, an alert's item and a paragraph line. A fence at
    /// the item's text column is the item's own: drawn at the item's text,
    /// as the item's later paragraph is. The window's string and print's
    /// lines are the same lines; a body with `$$` (joined paragraph by
    /// paragraph) reads its fences over the whole body.
    func testAFenceAfterAQuotesListLineEndsTheItem() throws {
        let cases: [(String, [String])] = [
            ("> - nnn a\n> ```\n> code\n> ```", ["• nnn a", "code"]),
            ("> 1. nnn a\n> ```\n> code\n> ```", ["1. nnn a", "code"]),
            ("> [!NOTE]\n> - nnn a\n> ```\n> code\n> ```", ["• nnn a", "code"]),
            ("> nnn text\n> ```\n> code\n> ```", ["nnn text", "code"]),
            // As before: after a blank line.
            ("> - nnn a\n>\n> ```\n> code\n> ```", ["• nnn a", " ", "code"]),
        ]
        let renderer = MarkdownRenderer(theme: theme)
        for (markdown, expected) in cases {
            let body = try quoteBody(markdown)
            XCTAssertEqual(lines(body), expected, markdown.debugDescription)
            // The code line is the quote's own, at its margin.
            let text = body.string as NSString
            let code = text.range(of: "code")
            let style = body.attribute(.paragraphStyle, at: code.location, effectiveRange: nil) as? NSParagraphStyle
            XCTAssertEqual(style?.headIndent ?? 0, 0, "\(markdown.debugDescription): at the quote's margin")
            // Print draws the same lines.
            let content = try XCTUnwrap(parse(markdown).compactMap { block -> String? in
                switch block.content {
                case .blockquote(let content, _), .alert(_, let content): return content
                default: return nil
                }
            }.first)
            let printed = renderer.printedQuotedBody(content).map { line -> String in
                if case .text(let text) = line { return String(text.characters) }
                return " "
            }
            XCTAssertEqual(printed, expected, "\(markdown.debugDescription): print")
        }
        // A body with `$$` is joined paragraph by paragraph: its fence is
        // still read over the whole body, so a closing line after a blank
        // line in the fence opens nothing — the lines break where they do
        // without `$$`.
        let dollars = "> - nnn a\n> ```sh\n> echo $$\n>\n> kill $$\n> ```"
        XCTAssertEqual(lines(try quoteBody(dollars)),
                       lines(try quoteBody(dollars.replacingOccurrences(of: "$$", with: "x")))
                           .map { $0.replacingOccurrences(of: "x", with: "$$") })
        // The item's own fence (at its text column): drawn at the item's text.
        let own = try quoteBody("> - nnn a\n>   ```\n>   code\n>   ```")
        // (Its characters carry the item's indent, as an item's later
        // paragraph's do, for copy and search; its x is the style's.)
        XCTAssertEqual(lines(own), ["• nnn a", "    code"])
        let text = own.string as NSString
        let item = own.attribute(.paragraphStyle, at: 0, effectiveRange: nil) as? NSParagraphStyle
        let code = own.attribute(.paragraphStyle, at: text.range(of: "code").location, effectiveRange: nil)
            as? NSParagraphStyle
        XCTAssertGreaterThan(item?.headIndent ?? 0, 0, "the item hangs")
        XCTAssertEqual(code?.headIndent ?? -1, item?.headIndent ?? -2, accuracy: 0.01, "the item's code at its text")
    }

    /// A quote's fenced block is over at its closing line (CommonMark): the
    /// line after it starts afresh, as the quote's `QuoteTip` (the block
    /// loop, the definitions pre-pass) reads it, instead of going on with
    /// the code's line — `> ```⏎> code⏎> ```⏎> more` drew "code more" (1.16
    /// too). GitHub: `<blockquote><pre><code>code</code></pre><p>more</p></blockquote>`;
    /// after an item's fence the item's paragraph (`<li><p>nnn a</p><pre>…</pre><p>more</p></li>`);
    /// `2. b` after the quote's fence is a new list, numbered 2.
    func testTheLineAfterAQuotesFenceStartsAfresh() throws {
        let cases: [(String, [String])] = [
            ("> ```\n> code\n> ```\n> more", ["code", "more"]),
            ("> - nnn a\n> ```\n> code\n> ```\n> more", ["• nnn a", "code", "more"]),
            ("> nnn text\n> ```\n> code\n> ```\n> more", ["nnn text", "code", "more"]),
            ("> [!NOTE]\n> ```\n> code\n> ```\n> more", ["code", "more"]),
            ("> 1. nnn a\n> ```\n> code\n> ```\n> 2. nnn b", ["1. nnn a", "code", "2. nnn b"]),
        ]
        let renderer = MarkdownRenderer(theme: theme)
        for (markdown, expected) in cases {
            let body = try quoteBody(markdown)
            XCTAssertEqual(lines(body), expected, markdown.debugDescription)
            let text = body.string as NSString
            if let after = expected.last, after == "more" {
                let style = body.attribute(.paragraphStyle, at: text.range(of: "more").location, effectiveRange: nil)
                    as? NSParagraphStyle
                XCTAssertEqual(style?.headIndent ?? 0, 0, "\(markdown.debugDescription): at the quote's margin")
            }
            let content = try XCTUnwrap(parse(markdown).compactMap { block -> String? in
                switch block.content {
                case .blockquote(let content, _), .alert(_, let content): return content
                default: return nil
                }
            }.first)
            let printed = renderer.printedQuotedBody(content).map { line -> String in
                if case .text(let text) = line { return String(text.characters) }
                return " "
            }
            XCTAssertEqual(printed, expected, "\(markdown.debugDescription): print")
        }
        // After the item's own fence: the item's paragraph, drawn as the
        // item's later paragraph after a blank line is (same characters,
        // same first and wrapped x).
        let own = try quoteBody("> - nnn a\n>   ```\n>   code\n>   ```\n>   more")
        let reference = try quoteBody("> - nnn a\n>\n>   more")
        XCTAssertEqual(lines(own).count, 3, lines(own).debugDescription)
        XCTAssertEqual(lines(own).last, lines(reference).last)
        func style(_ string: NSAttributedString) -> NSParagraphStyle? {
            let at = (string.string as NSString).range(of: "more").location
            return string.attribute(.paragraphStyle, at: at, effectiveRange: nil) as? NSParagraphStyle
        }
        let item = own.attribute(.paragraphStyle, at: 0, effectiveRange: nil) as? NSParagraphStyle
        XCTAssertGreaterThan(item?.headIndent ?? 0, 0, "the item hangs")
        XCTAssertEqual(style(own)?.headIndent ?? -1, item?.headIndent ?? -2, accuracy: 0.01, "at the item's text")
        XCTAssertEqual(style(own)?.headIndent ?? -1, style(reference)?.headIndent ?? -2, accuracy: 0.01)
        XCTAssertEqual(style(own)?.firstLineHeadIndent ?? -1, style(reference)?.firstLineHeadIndent ?? -2,
                       accuracy: 0.01, "its first line as the item's later paragraph's")
    }

    /// The definition pre-pass reads that fence as the block loop now draws
    /// it (`QuoteTip`, the quote branch's reader of a body's fences): a
    /// `[x]: /u` inside it is the fence's text, defining nothing, and one
    /// right after its closing line starts a paragraph, so it is a
    /// definition — in a quote and in an alert. GitHub:
    /// `<blockquote><ul><li>nnn a</li></ul><pre><code>[x]: /u</code></pre></blockquote>`
    /// then `<p>[x] and <a href="/v">y</a></p>`.
    func testADefinitionInAFenceAfterAQuotesItemIsTheFencesText() throws {
        func links(_ string: NSAttributedString) -> [String] {
            var result: [String] = []
            string.enumerateAttribute(.link, in: NSRange(location: 0, length: string.length)) { value, range, _ in
                if value != nil { result.append((string.string as NSString).substring(with: range)) }
            }
            return result
        }
        for head in ["", "> [!NOTE]\n"] {
            let markdown = head + "> - nnn a\n> ```\n> [x]: /u\n> ```\n> [y]: /v\n\n[x] and [y]"
            XCTAssertEqual(lines(try quoteBody(markdown)), ["• nnn a", "[x]: /u"], markdown.debugDescription)
            let after = try XCTUnwrap(try shown(markdown).last)
            XCTAssertEqual(after.string, "[x] and y", markdown.debugDescription)
            XCTAssertEqual(links(after), ["y"], markdown.debugDescription)
        }
    }
}
