import XCTest
import SwiftUI
import AppKit
import PDFKit

/// Lists inside quotes and alerts (1.17). Until 1.17 a quote's or an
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
            // A fixed line box (a quote's paragraph break) is part of what is drawn.
            let box = style.map { $0.maximumLineHeight > 0 ? String(format: " box %.2f", $0.maximumLineHeight) : "" } ?? ""
            result.append("\(line ?? "") @ \(style.map { String(format: "%.3f/%.3f", $0.firstLineHeadIndent, $0.headIndent) } ?? "-")\(box) \(runs.joined(separator: " "))")
        }
        return result
    }

    // MARK: - Drawn as outside

    /// The input of a window check:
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
        // After a hard break inside the item: `<li>a<br>next</li>`, the
        // item's next line at its text, as outside (one paragraph).
        for hard in ["\\", "  "] {
            let broken = try quoteBody("> - a\(hard)\n> next")
            DrawnLines.assertBreaks(DrawnLines.of(broken), ["• a", "next"],
                                    column: try XCTUnwrap(DrawnLines.x(of: "a", in: broken)), hard.debugDescription)
            XCTAssertEqual(signature(broken), signature(try shown("- a\(hard)\nnext")[0]), hard.debugDescription)
        }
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
    /// inline Markdown (the pre-1.17 rule, written out here as the oracle)
    /// — but a fenced block, a rule line and a heading, which 1.17 draws as
    /// code, as a rule (`testARuleInAQuoteIsDrawnAsARule`) and as a heading
    /// (`HeadingsInQuotesTests`), and a blank line, whose space has the
    /// paragraph break's line box since 1.17 (one unit: 14 pt at 100 %).
    func testAQuoteWithoutAListLineIsUnchanged() throws {
        for markdown in ["> plain text\n> on two lines\n>\n> #not a heading\n>\n> --- x",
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
        let shownLines = MarkdownRenderer.quotedBodyLines(content, definitions: .none)
        for (index, line) in shownLines.enumerated() {
            switch line {
            case .blank:
                // Since 1.17 the paragraph break's own line box, one unit
                // (14 pt here): still a space.
                var blank = AttributedString(" ")
                let style = NSMutableParagraphStyle()
                style.minimumLineHeight = 14
                style.maximumLineHeight = 14
                blank.mergeAttributes(try! AttributeContainer([.paragraphStyle: style], including: \.appKit))
                result.append(blank)
            case .text(let text): result.append(renderer.renderInline(text))
            case .emptyLines(let count): result.append(renderer.emptyLines(count))
            case .displayMath(let latex):
                var source = AttributedString("$$" + latex.replacingOccurrences(of: "\n", with: " ") + "$$")
                source.setDualFont(size: 14, fonts: theme.fonts)
                source.setDualForeground(theme.textColor)
                source[DisplayMathAttribute.self] = latex
                result.append(source)
            case .code(let lines, let language):
                // A fenced block (1.17): its lines, as the renderer draws them.
                result.append(renderer.quotedCode(lines, language: language))
            case .table(let table):
                // A table (v1.18): its stand-in, as the renderer draws it.
                result.append(renderer.quotedTable(table.headers, table.rows, table.alignments, style: table.style))
            case .rule(let source), .heading(_, _, let source):
                // As 1.16 drew it: its characters.
                result.append(renderer.renderInline(source))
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
    /// formulas keep their places — a blank line beside a formula prints as
    /// nothing, its air the formula's (the quote's paragraph break,
    /// none under another formula or at the body's end). Search finds what
    /// is shown: the bullet and the counted number, never the typed markers.
    func testPrintAndSearchReadTheDrawnLines() throws {
        let content = "- a\n1. one\n1. two"
        let renderer = MarkdownRenderer(theme: theme)
        func printed(_ content: String) -> [String] {
            renderer.printedQuotedBody(content).map { line in
                switch line {
                case .blank: return "<blank>"
                case .text(let text): return String(text.characters)
                case .formula(let latex, let top, let bottom, let indent):
                    let air = "\(top > 0 ? "air" : "-")/\(bottom > 0 ? "air" : "-")"
                    return "<$$\(latex)$$ \(air)\(indent > 0 ? " under an item" : "")>"
                case .code(let code, _, _): return "<code \(code)>"
                case .heading(let text, let level): return "<h\(level) \(String(text.characters))>"
                case .table(let headers, _, _, _, _): return "<table \(headers)>"
                }
            }
        }
        XCTAssertEqual(printed(content), ["• a", "1. one", "2. two"])
        XCTAssertEqual(printed(content).joined(separator: "\n"), String(renderer.renderQuotedBody(content).characters))
        XCTAssertEqual(printed("Steps:\n\n1. one\n1. two\n- [ ] open\n\n$$x$$\n$$y$$"),
                       ["Steps:", "<blank>", "1. one", "2. two", "☐ open", "<$$x$$ air/air>", "<$$y$$ -/->"])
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
    /// list (a line of space for the standing tag, the page's rule in a quote),
    /// the list as outside a quote with its `<br>` and hard break (the line
    /// after a break at the item's text), a hard break drawn as its `<br>`
    /// twin; print writes the item's `<br>` lead as the document's
    /// list does (`printedLines`).
    func testABreakTagAListAndAHardBreakInOneQuote() throws {
        let body = ["Intro one<br>two", "", "<br>", "", "- item one<br>more", "- [x] task  ", "  after the break",
                    "1. one", "1. two", "", "end  ", "line"]
        let markdown = body.map { $0.isEmpty ? ">" : "> " + $0 }.joined(separator: "\n")
        let drawn = try quoteBody(markdown)
        let twin = try quoteBody(markdown.replacingOccurrences(of: "task  \n>   after", with: "task<br>after")
            .replacingOccurrences(of: "end  \n> line", with: "end<br>line"))
        XCTAssertEqual(signature(drawn), signature(twin), "each hard break as its `<br>` twin")
        XCTAssertEqual(DrawnLines.of(drawn).map(\.text),
                       ["Intro one", "two", "• item one", "more", "☑ task", "after the break", "1. one", "2. two",
                        "end", "line"])
        // The `<br>` lines read as in a quote without list lines.
        let withoutList = try quoteBody("> Intro one<br>two\n>\n> <br>\n>\n> end  \n> line")
        XCTAssertEqual(Array(signature(drawn).prefix(4)), Array(signature(withoutList).prefix(4)))
        XCTAssertEqual(Array(signature(drawn).suffix(2)), Array(signature(withoutList).suffix(2)))
        // The list as outside a quote, its `<br>` and its hard break too.
        let list = "- item one<br>more\n- [x] task  \n  after the break\n1. one\n1. two"
        XCTAssertEqual(Array(signature(drawn)[4...7]), try shown(list).flatMap(signature))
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
        XCTAssertEqual(Array(printed[2...5]), printedOutside)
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
                // Each printed line's own lines (a hard break is a line
                // break inside its item's line).
                XCTAssertEqual(printed.map { String($0.characters).components(separatedBy: .newlines)
                                   .map { $0.trimmingCharacters(in: .whitespaces) } },
                               [["Steps:"], ["☑ done"], ["☐ open", "after the break"], ["1. one"], ["2. two"]], tag)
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
                XCTAssertEqual(role(printed[2], "after"), "text", tag)
                XCTAssertEqual(role(printed[4], "two"), "text", tag)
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

    /// The gap above a list in a quote is the quote's own (no rhythm
    /// change): right under a paragraph line the list
    /// follows on the next line with no gap, as a second line of the
    /// paragraph would (`> para\⏎> b`); a blank `>` line between them gives
    /// exactly the gap between two paragraphs of a quote (`> para⏎>⏎> b`) —
    /// in a quote and in an alert.
    func testABlankQuoteLineGivesAListTheParagraphGap() throws {
        func row(_ markdown: String) throws -> (lines: [String], drawn: [String], height: CGFloat) {
            let blocks = parse(markdown)
            let measured = BlockHeightMeasurer.measure(blocks: blocks, theme: theme, fontScale: 1, contentWidth: 700,
                                                       math: nil)
            let string = try XCTUnwrap(measured.converted[blocks[0].id], markdown.debugDescription)
            return (lines(string), DrawnLines.of(string).map(\.text), measured.table.heights[0])
        }
        for opening in ["", "> [!NOTE]\n"] {
            let tight = try row(opening + "> para\n> - a")
            let spaced = try row(opening + "> para\n>\n> - a")
            let oneParagraph = try row(opening + "> para\\\n> b")
            let twoParagraphs = try row(opening + "> para\n>\n> b")
            XCTAssertEqual(tight.lines, ["para", "• a"], opening)
            XCTAssertEqual(spaced.lines, ["para", " ", "• a"], opening)
            XCTAssertEqual(oneParagraph.drawn, ["para", "b"], opening)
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
    /// draws that fence as it draws one after a blank line: the quote's
    /// code block (its box at the body's margin, 1.17). So do an ordered
    /// item, an alert's item and a paragraph line. A fence at the item's
    /// text column is the item's own: its box at the item's text, as the
    /// item's later paragraph is. The window's string and print's lines are
    /// the same lines; a body with `$$` (joined paragraph by paragraph)
    /// reads its fences over the whole body.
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
            // The code block is the quote's own: its box at the margin.
            let text = body.string as NSString
            let code = text.range(of: "code")
            let box = body.attribute(.quotedCode, at: code.location, effectiveRange: nil) as? QuotedCodeBox
            XCTAssertEqual(box?.leading ?? -1, 0, accuracy: 0.01, "\(markdown.debugDescription): at the quote's margin")
            // Print draws the same lines.
            let content = try XCTUnwrap(parse(markdown).compactMap { block -> String? in
                switch block.content {
                case .blockquote(let content, _), .alert(_, let content): return content
                default: return nil
                }
            }.first)
            let printed = renderer.printedQuotedBody(content).map { line -> String in
                switch line {
                case .text(let text): return String(text.characters)
                case .code(let code, _, _): return code
                default: return " "
                }
            }
            XCTAssertEqual(printed, expected, "\(markdown.debugDescription): print")
        }
        // A body with `$$` (once joined paragraph by paragraph, now one
        // join like any other): its fence is read over the whole body, so a
        // closing line after a blank line in the fence opens nothing — the
        // lines break where they do without `$$`.
        let dollars = "> - nnn a\n> ```sh\n> echo $$\n>\n> kill $$\n> ```"
        XCTAssertEqual(lines(try quoteBody(dollars)),
                       lines(try quoteBody(dollars.replacingOccurrences(of: "$$", with: "x")))
                           .map { $0.replacingOccurrences(of: "x", with: "$$") })
        // The item's own fence (at its text column): its box at the item's text.
        let own = try quoteBody("> - nnn a\n>   ```\n>   code\n>   ```")
        XCTAssertEqual(lines(own), ["• nnn a", "code"])
        let text = own.string as NSString
        let item = own.attribute(.paragraphStyle, at: 0, effectiveRange: nil) as? NSParagraphStyle
        let box = own.attribute(.quotedCode, at: text.range(of: "code").location, effectiveRange: nil)
            as? QuotedCodeBox
        XCTAssertGreaterThan(item?.headIndent ?? 0, 0, "the item hangs")
        XCTAssertEqual(box?.leading ?? -1, item?.headIndent ?? -2, accuracy: 0.01, "the item's code at its text")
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
                switch line {
                case .text(let text): return String(text.characters)
                case .code(let code, _, _): return code
                default: return " "
                }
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

    /// The body's list goes on around a quote's fenced block, as its
    /// nesting reads the body (`QuotedBodyLists`, one pass over every line):
    /// the lines after the block are joined in the same pass as the lines
    /// before it (`fencesAreBlocks`). An item's code block and the paragraph
    /// after it are the item's, and a `2. y` at the margin after that
    /// paragraph is a new list — GitHub:
    /// `<blockquote><ul><li><p>a</p><pre><code>x</code></pre><p>b</p></li></ul><ol start="2"><li>y</li></ol></blockquote>`.
    /// The hard-break change alone drew "• a x b" and "2. y" (the fence was the
    /// item's code span); the code-block change alone joined the
    /// lines after the block on their own, without the item, and drew
    /// "b 2. y" as one paragraph. A hard break on "b" draws nothing there
    /// (the next line starts a list); code that looks like a list changes
    /// nothing around it; a reference after the block resolves as the
    /// renderer draws it (`ReferenceLinks` joins the body the same way). In
    /// a quote and an alert.
    func testTheListGoesOnAroundAQuotesCodeBlock() throws {
        for head in ["", "> [!NOTE]\n"] {
            for (markdown, expected) in [
                (head + "> - a\n>   ```\n>   x\n>   ```\n>   b\n> 2. y", ["• a", "x", "b", "2. y"]),
                (head + "> - a\n>   ```\n>   x\n>   ```\n>   b  \n> 2. y", ["• a", "x", "b", "2. y"]),
                (head + "> - a\n>   ```\n>   - x\n>   2. z\n>   ```\n>   b\n> 2. y", ["• a", "- x\n2. z", "b", "2. y"]),
                (head + "> 1. a\n>    ```\n>    x\n>    ```\n>    b\n> - y", ["1. a", "x", "b", "• y"]),
            ] {
                let body = try quoteBody(markdown)
                let shownLines = lines(body).map { $0.trimmingCharacters(in: .whitespaces) }
                XCTAssertEqual(shownLines, expected.flatMap { $0.components(separatedBy: "\n") }, markdown.debugDescription)
                let text = body.string as NSString
                // "b" is the item's later paragraph: at the item's text.
                let item = try XCTUnwrap(body.attribute(.paragraphStyle, at: 0, effectiveRange: nil) as? NSParagraphStyle)
                let b = text.range(of: "b", options: .backwards, range: NSRange(location: 0, length: text.length))
                let bStyle = body.attribute(.paragraphStyle, at: b.location, effectiveRange: nil) as? NSParagraphStyle
                XCTAssertEqual(bStyle?.headIndent ?? -1, item.headIndent, accuracy: 0.01,
                               "\(markdown.debugDescription): b at the item's text")
                // "y" is an item of its own list, at the margin as "a" is.
                let y = text.range(of: "y", options: .backwards, range: NSRange(location: 0, length: text.length))
                let yStyle = body.attribute(.paragraphStyle, at: y.location, effectiveRange: nil) as? NSParagraphStyle
                XCTAssertEqual(yStyle?.firstLineHeadIndent ?? -1, item.firstLineHeadIndent, accuracy: 0.01,
                               "\(markdown.debugDescription): y an item")
            }
        }
        // A reference after the block: inlined as drawn (the paragraph is
        // the item's, the next list's line its own).
        let reference = try quoteBody("> - a\n>   ```\n>   x\n>   ```\n>   [b][r]\n> 2. [y][r]\n\n[r]: https://example.com")
        XCTAssertEqual(lines(reference).map { $0.trimmingCharacters(in: .whitespaces) }, ["• a", "x", "b", "2. y"])
        var linked: [String] = []
        reference.enumerateAttribute(.link, in: NSRange(location: 0, length: reference.length)) { value, range, _ in
            if value != nil { linked.append((reference.string as NSString).substring(with: range)) }
        }
        XCTAssertEqual(linked, ["b", "y"])
    }

    /// The quote or alert bodies of `markdown`, in order, as their lines.
    private func bodies(_ markdown: String) -> [[MarkdownRenderer.QuotedBodyLine]] {
        parse(markdown).compactMap { block in
            switch block.content {
            case .blockquote(let content, _), .alert(_, let content): return MarkdownRenderer.quotedBodyLines(content, definitions: .none)
            default: return nil
            }
        }
    }

    /// The code an unclosed or item-ended fence holds at the top level.
    private func topLevelCode(_ markdown: String) -> [String] {
        parse(markdown).compactMap { block in
            if case .codeBlock(let code, _) = block.content { return code }
            return nil
        }
    }

    /// A fence in a quote's list item ends where its item does: a line
    /// left of the item's text, with text of its own, ends the item, and
    /// the fence with it (CommonMark: no lazy line goes on with a fence) —
    /// the line is read as any other: text, a new item, a rule; a blank
    /// line in between is the code's. The top level reads the same lines so
    /// (its code is the reference here). The hard-break change alone: the fence was the
    /// quote's text. The code-block change before this fix: the fence ran on, "b" a line
    /// of its code. A bare closing line left of the item still closes the
    /// fence, as at the top level (a recorded deviation from CommonMark,
    /// which would end the item there and open a new fence).
    func testAQuotedItemsFenceEndsWhereItsItemEnds() {
        typealias Line = MarkdownRenderer.QuotedBodyLine
        let cases: [(String, [Line])] = [
            ("- a\n  ```\n  x\nb", [.text("- a"), .code(lines: ["x"], language: ""), .text("b")]),
            ("1. a\n   ```\n   x\nb", [.text("1. a"), .code(lines: ["x"], language: ""), .text("b")]),
            ("- a\n  - b\n    ```\n    x\n  c",
             [.text("- a"), .text("  - b"), .code(lines: ["x"], language: ""), .text("c")]),
            ("- a\n  ```\n  x\n\nb", [.text("- a"), .code(lines: ["x", ""], language: ""), .text("b")]),
            ("- a\n  ```\n  x\n- c", [.text("- a"), .code(lines: ["x"], language: ""), .text("- c")]),
            ("- a\n  ```\n  x\n***", [.text("- a"), .code(lines: ["x"], language: ""), .rule(source: "***")]),
            ("- a\n  ```\n  x  \nb", [.text("- a"), .code(lines: ["x  "], language: ""), .text("b")]),
            ("- a\n  ```\n  x\n```", [.text("- a"), .code(lines: ["x"], language: "")]),
        ]
        for (source, expected) in cases {
            for head in ["", "> [!NOTE]\n"] {
                let quoted = head + source.components(separatedBy: "\n").map { $0.isEmpty ? ">" : "> " + $0 }
                    .joined(separator: "\n")
                let got = bodies(quoted).first?.map { line -> Line in
                    if case .text(let text) = line { return .text(text.trimmingCharacters(in: .whitespaces)) }
                    return line
                }
                XCTAssertEqual(got, expected.map { line -> Line in
                    if case .text(let text) = line { return .text(text.trimmingCharacters(in: .whitespaces)) }
                    return line
                }, quoted.debugDescription)
            }
            let code = expected.compactMap { line -> String? in
                if case .code(let lines, _) = line { return lines.joined(separator: "\n") }
                return nil
            }
            XCTAssertEqual(topLevelCode(source), code, "\(source.debugDescription): the top level's code")
        }
        // A lazy line after the line that ended the fence goes on with its
        // paragraph (it went on with nothing, the fence being open).
        XCTAssertEqual(bodies("> - a\n>   ```\n>   x\n> b\nlazy").first?.last, .text("b lazy"))
    }

    /// A definition line WITHOUT `>` inside a quote's fence: no lazy
    /// line goes on with a fence, so the quote ends there and the line is
    /// a definition of its own (CommonMark); the `>` lines after it are a
    /// new quote. The pre-pass took the definition out and ended its quote;
    /// the block loop never saw the line and went on with the quote — the
    /// fence's code ran on into the second quote ("x", "y" one box, a
    /// footnote reference in it literal code, its note listed with no back
    /// link). The hard-break change alone merged the two quotes the same way (as text).
    /// A link definition never ends a quote's open paragraph: there it is
    /// lazy text, `[r]` undefined (CommonMark: a definition cannot
    /// interrupt a paragraph) — unchanged. A footnote definition does end
    /// it (it may interrupt a paragraph, the pre-pass's rule).
    func testADefinitionWithoutAMarkerEndsAQuotesFence() throws {
        typealias Line = MarkdownRenderer.QuotedBodyLine
        let a = "> ```\n> x\n[r]: http://lz\n> [s]: http://s\n> y\n> ```\n\n[r] [s]"
        XCTAssertEqual(bodies(a), [[.code(lines: ["x"], language: "")],
                                   [.text("y"), .code(lines: [], language: "")]])
        XCTAssertEqual(String(try shown(a).last?.string ?? ""), "r s", "both defined")
        for (head, indent) in [("", ""), ("> [!TIP]\n", ""), ("> - i\n", "  ")] {
            for definition in ["[r]: http://lz", "[^n]: N"] {
                let markdown = head + "> \(indent)```\n> \(indent)x\n\(definition)\n> \(indent)y[^n]\n\n[r]\n\n[^n]: M"
                let shownBlocks = try shown(markdown).map(\.string)
                let quotes = bodies(markdown)
                XCTAssertEqual(quotes.count, 2, markdown.debugDescription)
                XCTAssertEqual(quotes.first?.last, .code(lines: ["x"], language: ""), markdown.debugDescription)
                XCTAssertTrue(shownBlocks.contains { $0.trimmingCharacters(in: .whitespaces) == "y¹" },
                              "\(markdown.debugDescription): the reference cites, \(shownBlocks)")
                XCTAssertEqual(shownBlocks.last?.components(separatedBy: "↩").count, 2,
                               "\(markdown.debugDescription): the note has its back link, \(shownBlocks)")
            }
        }
        // Two notes, both cited, in order.
        let b = "> ```\n> x\n[r]: http://lz\n> y[^b]\n\na[^a]\n\n[^a]: A\n[^b]: B"
        let notes = try XCTUnwrap(try shown(b).last?.string)
        XCTAssertTrue(notes.contains("1. B") && notes.contains("2. A"), notes)
        XCTAssertEqual(notes.components(separatedBy: "↩").count, 3, notes)
        // A link definition is lazy text in a quote's paragraph.
        let paragraph = "> a\n[r]: u\n> b\n\n[r]"
        XCTAssertEqual(bodies(paragraph), [[.text("a [r]: u b")]])
        XCTAssertEqual(try shown(paragraph).last?.string, "[r]", "not defined")
        // A footnote definition ends it, in both passes.
        XCTAssertEqual(bodies("> a\n[^n]: N\n> b\n\nc[^n]"), [[.text("a")], [.text("b")]])
    }

    /// A quote a definition without `>` ended is followed by a quote
    /// of its OWN — a new block, never a row of the first one
    /// (`joinsPrevious`), so it is drawn with the gap two quotes have and
    /// copied as two: exactly the document that parts the quotes with a
    /// blank line and puts the definition at its end. In a quote, an alert,
    /// a nested quote, a quote in an item and a quote whose fence the
    /// definition stands in. Before this fix: the second
    /// quote was the next row of the first's run, gap 0, its bar joined to
    /// the first's (one quote to the eye), copied as one.
    func testAQuoteADefinitionEndedIsAQuoteOfItsOwn() throws {
        func read(_ markdown: String) throws -> (joins: [Bool], heights: [CGFloat], gaps: [CGFloat], copy: String) {
            let blocks = parse(markdown)
            let measured = BlockHeightMeasurer.measure(blocks: blocks, theme: theme, fontScale: 1, contentWidth: 700,
                                                       math: Self.stubMath)
            let all = try XCTUnwrap(DocumentSelection.selectAll(rowCount: blocks.count) {
                measured.converted[blocks[$0].id]?.length ?? 1
            })
            let copy = DocumentCopyBuilder.build(parts: SelectionRows.parts(
                of: all, blocks: blocks, text: { measured.converted[$0.id] }, table: { _ in nil })).plain
            return (blocks.map(\.joinsPrevious), measured.table.heights, measured.table.spacingAbove, copy)
        }
        let cases: [(split: String, parted: String)] = [
            ("> a\n[^n]: N\n> b\n\nc[^n]", "> a\n\n> b\n\nc[^n]\n\n[^n]: N"),
            ("> [!NOTE]\n> a\n[^n]: N\n> b\n\nc[^n]", "> [!NOTE]\n> a\n\n> b\n\nc[^n]\n\n[^n]: N"),
            ("> > a\n[^n]: N\n> > b\n\nc[^n]", "> > a\n\n> > b\n\nc[^n]\n\n[^n]: N"),
            ("- i\n  > ```\n  > x\n  [r]: http://lz\n  > y\n\n[r]", "- i\n  > ```\n  > x\n\n  > y\n\n[r]\n\n[r]: http://lz"),
            ("- i\n  > a\n  [^n]: N\n  > b\n\nc[^n]", "- i\n  > a\n\n  > b\n\nc[^n]\n\n[^n]: N"),
            ("> ```\n> x\n[r]: http://lz\n> y\n> ```\n\n[r]", "> ```\n> x\n\n> y\n> ```\n\n[r]\n\n[r]: http://lz"),
        ]
        for (split, parted) in cases {
            let (got, expected) = (try read(split), try read(parted))
            XCTAssertFalse(got.joins.contains(true), "\(split.debugDescription): no row joins the one before")
            XCTAssertEqual(got.joins, expected.joins, split.debugDescription)
            XCTAssertEqual(got.heights, expected.heights, split.debugDescription)
            XCTAssertEqual(got.gaps, expected.gaps, split.debugDescription)
            XCTAssertEqual(got.copy, expected.copy, split.debugDescription)
        }
    }

    /// A tab after a list marker in a quote stands for the columns it
    /// spans on the SOURCE line, as a tab right after `>` does
    /// (`expandingQuoteTabs`): `> -⇥a` is the item "a" two columns into
    /// the body (the tab spans one column after `> -`), the body `- a`.
    /// The body kept the raw tab and counted it from its own margin (four
    /// columns), so the item's text stood two columns too far and a fence
    /// at its real text column was no fence of the item's: `> -⇥a⏎>␣␣```⏎
    /// >␣␣x⏎> b` drew the code "x", "b". The top
    /// level reads the same lines, the `> ` replaced by two spaces (the
    /// same source columns), alike.
    func testATabAfterAQuotedListMarkerCountsFromTheSourceLine() throws {
        func stored(_ markdown: String) throws -> String {
            try XCTUnwrap(parse(markdown).compactMap { block -> String? in
                switch block.content {
                case .blockquote(let content, _), .alert(_, let content): return content
                default: return nil
                }
            }.first, markdown.debugDescription)
        }
        // (body lines, the same body with the tabs as the spaces they span)
        let cases: [([String], [String])] = [
            (["-\ta", "  ```", "  x", "b"], ["- a", "  ```", "  x", "b"]),
            (["1.\ta", "      ```", "      x", "b"], ["1.    a", "      ```", "      x", "b"]),
            (["-\ta", "  -\tb", "      ```", "      x", "  c"], ["- a", "  -   b", "      ```", "      x", "  c"]),
            (["*\ta", "  more", "", "  later"], ["* a", "  more", "", "  later"]),
            (["2)\ta", "      ```", "      x"], ["2)    a", "      ```", "      x"]),
        ]
        for (body, spaced) in cases {
            for head in ["", "> [!NOTE]\n"] {
                let quoted = head + body.map { $0.isEmpty ? ">" : "> " + $0 }.joined(separator: "\n")
                let twin = head + spaced.map { $0.isEmpty ? ">" : "> " + $0 }.joined(separator: "\n")
                XCTAssertEqual(try stored(quoted), try stored(twin), quoted.debugDescription)
                XCTAssertEqual(bodies(quoted), bodies(twin), quoted.debugDescription)
            }
            // The top level, the `> ` as two spaces: the same code.
            let topLevel = body.map { $0.isEmpty ? "" : "  " + $0 }.joined(separator: "\n")
            let quotedCode = bodies(body.map { $0.isEmpty ? ">" : "> " + $0 }.joined(separator: "\n")).first?
                .compactMap { line -> String? in
                    if case .code(let lines, _) = line { return lines.joined(separator: "\n") }
                    return nil
                }
            XCTAssertEqual(quotedCode, topLevelCode(topLevel), topLevel.debugDescription)
        }
        XCTAssertEqual(bodies("> -\ta\n>   ```\n>   x\n> b").first?.last, .text("b"))
    }

    /// Only a line read as a list item where it stands has the tabs after
    /// its marker expanded (`QuoteTip.readsAsItem`): `> foo⏎> 2.⇥bar` is
    /// paragraph text — `2.` may not interrupt a paragraph (CommonMark) — and
    /// keeps its tab, "foo 2.⇥bar", as before (an early 1.17 build drew "foo 2.
    /// ␣␣␣␣bar"). A bullet or `1.` after text, a line under an item's
    /// paragraph, a line with no paragraph open (an alert's first body line
    /// too) and `2.` after a deeper quote (it ends that quote, as CommonMark
    /// reads it: the outer quote's item) are items: expanded.
    func testOnlyAQuotedItemLineHasItsMarkersTabExpanded() throws {
        func stored(_ markdown: String) throws -> String {
            try XCTUnwrap(parse(markdown).compactMap { block -> String? in
                switch block.content {
                case .blockquote(let content, _), .alert(_, let content): return content
                default: return nil
                }
            }.first, markdown.debugDescription)
        }
        let cases: [(String, String)] = [
            ("> foo\n> 2.\tbar", "foo\n2.\tbar"),
            ("> foo\n> 10)\tbar", "foo\n10)\tbar"),
            ("> foo\n> -\tbar", "foo\n- bar"),
            ("> foo\n> 1.\tbar", "foo\n1.    bar"),
            ("> 1. a\n> 2.\tb", "1. a\n2.    b"),
            ("> - a\n> 2.\tb", "- a\n2.    b"),
            ("> 2.\tbar", "2.    bar"),
            ("> foo\n>\n> 2.\tbar", "foo\n\n2.    bar"),
        ]
        for (markdown, expected) in cases {
            XCTAssertEqual(try stored(markdown), expected, markdown.debugDescription)
        }
        XCTAssertEqual(lines(try quoteBody("> foo\n> 2.\tbar")), ["foo 2.\tbar"])
        XCTAssertEqual(try stored("> [!NOTE]\n> 2.\tbar"), "2.    bar")
        // Inside an item's paragraph — a later one, or its own — `2.` is
        // that paragraph's text too, its tab kept (else
        // the later one's was expanded, the own one's an item).
        XCTAssertTrue(try stored("> 1. a\n>\n>    foo\n>    2.\tbar").hasSuffix("2.\tbar"))
        XCTAssertTrue(try stored("> 1. a\n>    2.\tb").hasSuffix("2.\tb"))
        XCTAssertEqual(lines(try quoteBody("> 1. a\n>    2. b")), ["1. a 2. b"])
        XCTAssertEqual(parse("> > foo\n> 2.\tbar").compactMap { block -> String? in
            if case .blockquote(let content, _) = block.content { return content }
            return nil
        }, ["foo", "2.    bar"])
    }

    /// The same around a paragraph drawn as display formulas: a body with
    /// one is ONE join too, the formula paragraph standing in it
    /// (`joinedAroundBlocks`), so an item's later paragraph after a blank
    /// line is the item's and a `2. y` after it a new list, whether the
    /// formula comes before, after or under an item, and beside a fenced
    /// block. GitHub: `<li><p>a</p><p>b</p></li></ul><ol start="2"><li>y`
    /// beside the formula. Each change alone joined such
    /// a body paragraph by paragraph (or part by part), each without the
    /// body's items, and drew "b 2. y" as one paragraph; without the
    /// formula they drew the list, as now.
    func testTheListGoesOnAroundAQuotesFormula() throws {
        func shownLines(_ markdown: String) throws -> [String] {
            let content = try XCTUnwrap(parse(markdown).compactMap { block -> String? in
                switch block.content {
                case .blockquote(let content, _), .alert(_, let content): return content
                default: return nil
                }
            }.first, markdown.debugDescription)
            return MarkdownRenderer(theme: theme).renderedQuotedBodyLines(content).map { line -> String in
                switch line.line {
                case .displayMath(let latex): return "$$\(latex)$$"
                case .blank: return ""
                default: return String(line.text.characters).trimmingCharacters(in: .whitespaces)
                }
            }
        }
        for head in ["", "> [!NOTE]\n"] {
            for (markdown, expected, withoutFormula) in [
                ("> - a\n>\n>   b\n> 2. y\n>\n> $$x$$", ["• a", "", "b", "2. y", "", "$$x$$"],
                 "> - a\n>\n>   b\n> 2. y"),
                ("> $$x$$\n>\n> - a\n>\n>   b\n> 2. y", ["$$x$$", "", "• a", "", "b", "2. y"],
                 "> - a\n>\n>   b\n> 2. y"),
                ("> - a\n>\n>   $$x$$\n>\n>   b\n> 2. y", ["• a", "", "$$x$$", "", "b", "2. y"], nil),
                ("> - a\n>   ```\n>   x\n>   ```\n>   b\n> 2. y\n>\n> $$z$$", ["• a", "x", "b", "2. y", "", "$$z$$"],
                 "> - a\n>   ```\n>   x\n>   ```\n>   b\n> 2. y"),
                // A formula line after the item's text is a formula, as the
                // page draws it (earlier the paragraph's
                // inline formula, GitHub's reading).
                ("> - a\n>\n>   b\n>   $$x$$\n> 2. y", ["• a", "", "b", "$$x$$", "2. y"], nil),
            ] as [(String, [String], String?)] {
                XCTAssertEqual(try shownLines(head + markdown), expected, (head + markdown).debugDescription)
                if let withoutFormula {
                    let rest = expected.drop { $0.hasPrefix("$$") || $0.isEmpty }
                    let kept = Array(rest.reversed().drop { $0.hasPrefix("$$") || $0.isEmpty }.reversed())
                    XCTAssertEqual(try shownLines(head + withoutFormula), kept, (head + withoutFormula).debugDescription)
                }
            }
        }
        // Drawn: the item's later paragraph and the new list are lines of
        // their own beside the formula, in the window's string too.
        let drawn = lines(try quoteBody("> - a\n>\n>   b\n> 2. y\n>\n> $$x$$")).map {
            $0.trimmingCharacters(in: .whitespaces)
        }
        XCTAssertTrue(drawn.contains("b") && drawn.contains("2. y"), "\(drawn)")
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

    // MARK: - A fenced block in a quote (1.17)

    /// A quote's or an alert's fenced block is its lines (`QuotedBodyLine
    /// .code`): until 1.17 they were joined into the quote's text — one code
    /// span, or bare backticks where a line broke the span — and a `# x` or
    /// `- x` in it stood on a line of its own. GitHub draws
    /// `<blockquote><p>Run:</p><pre><code class="language-swift">…</code></pre><p>after</p></blockquote>`.
    private static let quotedFence = """
        > Run:
        > ```swift
        > let a = 1   // **not bold** [x] [^1] $y$ <br> ~~s~~ https://example.com
        >     indented
        > - x
        > # x
        > | a | b |
        >
        > $$z$$
        > ```
        > after

        [x]: https://example.com/x
        [^1]: The note.
        """
    private static let quotedFenceLines = ["Run:", "let a = 1   // **not bold** [x] [^1] $y$ <br> ~~s~~ https://example.com",
                                           "    indented", "- x", "# x", "| a | b |", "", "$$z$$", "after"]

    /// The characters of `body` that carry a quoted code box, and the rest.
    private func codeRanges(_ body: NSAttributedString) -> [NSRange] {
        var ranges: [NSRange] = []
        body.enumerateAttribute(.quotedCode, in: NSRange(location: 0, length: body.length)) { value, range, _ in
            if value != nil { ranges.append(range) }
        }
        return ranges
    }

    /// Every line of the block is a line, as written: its leading spaces,
    /// its blank line; nothing in it is Markdown — no emphasis, link,
    /// reference, footnote, formula, break, strike, autolink, item, heading
    /// or table — and nothing breaks out of it; the code font at the code
    /// size; the lines around it are the quote's text. A footnote cited only
    /// in the code is cited by nothing (not listed).
    func testAQuotesFenceShowsItsLinesAndNothingBreaksOut() throws {
        let body = try quoteBody(Self.quotedFence)
        XCTAssertEqual(lines(body), Self.quotedFenceLines)
        let text = body.string as NSString
        let code = try XCTUnwrap(codeRanges(body).first)
        XCTAssertEqual(codeRanges(body).count, 1, "one box")
        XCTAssertEqual(text.substring(with: code),
                       Self.quotedFenceLines[1...7].joined(separator: "\n"), "the box holds exactly the code")
        for index in code.location..<NSMaxRange(code) where text.character(at: index) != 0x0A {
            let font = try XCTUnwrap(body.attribute(.font, at: index, effectiveRange: nil) as? NSFont)
            XCTAssertTrue(font.fontDescriptor.symbolicTraits.contains(.monoSpace), "monospaced at \(index)")
            XCTAssertFalse(font.fontDescriptor.symbolicTraits.contains(.bold), "no bold at \(index)")
            XCTAssertEqual(font.pointSize, BlockLayout.Code.codeFontSize, accuracy: 0.01)
            XCTAssertNil(body.attribute(.link, at: index, effectiveRange: nil), "no link at \(index)")
            XCTAssertNil(body.attribute(.attachment, at: index, effectiveRange: nil), "no formula at \(index)")
            XCTAssertNil(body.attribute(.strikethroughStyle, at: index, effectiveRange: nil), "no strike at \(index)")
            XCTAssertNil(body.attribute(.qmdFootnoteNumber, at: index, effectiveRange: nil), "no reference at \(index)")
        }
        for word in ["Run:", "after"] {
            let at = text.range(of: word).location
            XCTAssertNil(body.attribute(.quotedCode, at: at, effectiveRange: nil), word)
            let font = body.attribute(.font, at: at, effectiveRange: nil) as? NSFont
            XCTAssertFalse(font?.fontDescriptor.symbolicTraits.contains(.monoSpace) ?? true, word)
        }
        let blocks = parse(Self.quotedFence)
        XCTAssertFalse(try shown(Self.quotedFence).contains { $0.string.contains("The note.") },
                       "a note cited only in code is not listed")
        XCTAssertEqual(blocks.count, 1, "the quote, nothing else drawn")
        // An alert's block the same.
        let alert = try quoteBody("> [!TIP]\n" + Self.quotedFence.split(separator: "\n").prefix(11).joined(separator: "\n"))
        XCTAssertEqual(lines(alert), Self.quotedFenceLines)
        XCTAssertEqual(codeRanges(alert).count, 1)
    }

    /// A quoted Makefile keeps its recipe's tab in the code box: the box's
    /// line is "\tcc main.c" (only the tab a `>` takes its optional space
    /// from stands for spaces, `expandingQuoteTabs(_:codeLine:)`), and a
    /// selection over the body copies the tab, plain text and RTF.
    func testAQuotedMakefileKeepsItsTabInTheBox() throws {
        let body = try quoteBody("> ```make\n> all:\n> \tcc main.c\n> ```")
        XCTAssertEqual(lines(body), ["all:", "\tcc main.c"])
        let box = try XCTUnwrap(codeRanges(body).first)
        XCTAssertEqual(codeRanges(body).count, 1)
        XCTAssertEqual((body.string as NSString).substring(with: box), "all:\n\tcc main.c")
        let output = DocumentCopyBuilder.build([.text(body)])
        XCTAssertEqual(output.plain, "all:\n\tcc main.c")
        XCTAssertEqual(output.rtf.string, "all:\n\tcc main.c")
    }

    /// A fence four or more columns past its container opens no box (a
    /// fence is indented three columns at most, `readingQuoteBody`): past a
    /// quoted paragraph, past a quoted item's text, in an alert — the line
    /// goes on with the paragraph (two backtick lines a code span over the
    /// text between, tildes their characters). A tab after the `>` is the spaces it stands for: `>⇥```` is
    /// two columns in, a fence, and opens the box.
    func testAFenceFourColumnsInOpensNoBoxAndATabbedOneDoes() throws {
        for (markdown, shown) in [("> c\n>     ```\n>     x\n>     ```\n> d", ["c x d"]),
                                  ("> - a\n>       ```\n>       x\n>       ```", ["• a x"]),
                                  ("> [!NOTE]\n> c\n>     ~~~\n>     x\n>     ~~~", ["c ~~~ x ~~~"])] {
            let body = try quoteBody(markdown)
            XCTAssertEqual(lines(body), shown, markdown.debugDescription)
            XCTAssertEqual(codeRanges(body), [], "no box: \(markdown.debugDescription)")
        }
        // Three columns past the item's text: a fence, the box.
        XCTAssertEqual(codeRanges(try quoteBody("> - a\n>\n>      ```\n>      x\n>      ```")).count, 1)
        let tabbed = try quoteBody(">\t```\n>\tx = 1\n>\t```")
        XCTAssertEqual(lines(tabbed), ["x = 1"])
        XCTAssertEqual(codeRanges(tabbed).count, 1, "a box")
        XCTAssertEqual(signature(tabbed), signature(try quoteBody(">   ```\n>   x = 1\n>   ```")))
    }

    /// A fence that is the body's FIRST line keeps its indent (`quoteBody`),
    /// so the indent comes off its lines as after a text line (CommonMark;
    /// GitHub draws "code" and "x"). Until the fix the first line was
    /// trimmed and its lines kept the indent (" code"). Four columns in a
    /// first line shaped like a fence opens none (a fence is indented three
    /// columns at most, `readingQuoteBody`): it keeps its indent all the
    /// same, so the body's reading still sees four columns — indented code
    /// since 1.17, its three lines in one box (CommonMark `<pre><code>```⏎a⏎```</code></pre>`;
    /// until then a paragraph line kept as written, "    " and the code
    /// span "a", no box).
    func testAQuotesFirstLineFenceTakesItsIndentOffItsLines() throws {
        XCTAssertEqual(lines(try quoteBody(">  ```\n>  code\n>  ```")), ["code"])
        XCTAssertEqual(lines(try quoteBody(">  ```\n>    code\n>  ```")), ["  code"])
        XCTAssertEqual(lines(try quoteBody("> [!NOTE]\n>   ```\n>   x\n>   ```")), ["x"])
        let fourIn = try quoteBody(">     ```\n>     a\n>     ```")
        XCTAssertEqual(lines(fourIn), ["```", "a", "```"])
        XCTAssertEqual(codeRanges(fourIn).count, 1, "one box")
        XCTAssertEqual(lines(try quoteBody("> t\n>  ```\n>  code\n>  ```")), ["t", "code"])
        // The body the footnote numbering reads too keeps the opening's indent.
        XCTAssertEqual(MarkdownBlockParser.quoteBodyDrawn([" ```", " code", " ```"], level: 1), " ```\n code\n ```")
        // A first line of text still loses its leading white space.
        XCTAssertEqual(MarkdownBlockParser.quoteBodyDrawn(["  text"], level: 1), "text")
    }

    /// A deeper `>` inside a quote's fence is the fence's code, not a quote
    /// in it (CommonMark: a fenced block takes no block start; GitHub draws
    /// one box holding "> x"): the block loop keeps it in the group and the
    /// definitions pre-pass reads it so too — a definition there defines
    /// nothing. Until the fix the line ended the quote: three quotes (an
    /// empty box, "x", an empty box). After the fence a deeper `>` is a
    /// quote in the quote again.
    func testADeeperMarkerInsideAQuotesFenceIsItsCode() throws {
        func quotes(_ markdown: String) -> [String] {
            parse(markdown).compactMap { block in
                switch block.content {
                case .blockquote(let content, let level): return "\(level): \(content)"
                case .alert(_, let content): return "alert: \(content)"
                default: return nil
                }
            }
        }
        XCTAssertEqual(quotes("> ```\n> > x\n> ```"), ["1: ```\n> x\n```"])
        XCTAssertEqual(lines(try quoteBody("> ```\n> > x\n> ```")), ["> x"])
        XCTAssertEqual(lines(try quoteBody("> ```\n> >>> print(1)\n> 1\n> ```")), [">>> print(1)", "1"])
        XCTAssertEqual(lines(try quoteBody("> [!NOTE]\n> ```\n> > x\n> ```")), ["> x"])
        XCTAssertEqual(quotes("> > ```\n> > > x\n> > ```"), ["2: ```\n> x\n```"])
        XCTAssertEqual(quotes("> ```\n> a\n> ```\n> > b"), ["1: ```\na\n```", "2: b"])
        // The pre-pass agrees: no definition inside the fence.
        let defined = parse("> ```\n> > [z]: https://e.com\n> ```\n\nsee [z]")
        XCTAssertEqual(quotes("> ```\n> > [z]: https://e.com\n> ```\n\nsee [z]"), ["1: ```\n> [z]: https://e.com\n```"])
        let paragraph = try XCTUnwrap(defined.last)
        guard case .text(let text) = paragraph.content else { return XCTFail("a paragraph") }
        XCTAssertEqual(String(text.characters), "see [z]")
        XCTAssertFalse(text.runs.contains { $0.link != nil }, "a definition in the fence defines nothing")
    }

    /// A fence opens only at a line's start: text beside a comment that
    /// looks like a fence's opening (`<!-- c --> ````) is text, in the
    /// renderer as in the pre-pass (`quotedParagraphLine`) — the lines after
    /// it are text and a definition after it defines. Until the fix the
    /// renderer opened a fence there that the pre-pass did not: "see [z]"
    /// was code while `[z]` linked elsewhere.
    func testTextBesideACommentOpensNoFenceInAQuote() throws {
        for fence in ["```", "~~~ sh"] {
            let markdown = "> <!-- c --> \(fence)\n> [z]: https://e.com\n> see [z]\n\n[z]"
            let body = try quoteBody(markdown)
            XCTAssertTrue(codeRanges(body).isEmpty, "no code box: \(markdown.debugDescription)")
            let text = body.string as NSString
            XCTAssertNotEqual(text.range(of: fence).location, NSNotFound, "the fence's characters show as text")
            let see = text.range(of: "see z")
            guard see.location != NSNotFound else {
                XCTFail("\"see z\" (a link) in \(body.string.debugDescription)")
                continue
            }
            XCTAssertNotNil(body.attribute(.link, at: NSMaxRange(see) - 1, effectiveRange: nil), "[z] is defined")
        }
        XCTAssertEqual(MarkdownBlockParser.quotedParagraphLine("  ```js"), "\\```js")
        XCTAssertEqual(MarkdownBlockParser.quotedParagraphLine("``a``"), "``a``", "a code span opens no fence")
        XCTAssertEqual(MarkdownBlockParser.quotedParagraphLine("# x"), "\\# x", "asParagraphLine's own escapes stay")
    }

    /// A blank line inside the fence is a line of code; an unclosed fence
    /// runs to the body's end (CommonMark); a tilde fence is one too; the
    /// fence's indent comes off its lines (an item's text column under an
    /// item of the body: the item's block); `$$` and Mermaid fences show
    /// their source as code — a `$$` paragraph inside a fence is no formula.
    func testAQuotesFenceKeepsItsBlankLinesAndRunsToTheBodysEnd() throws {
        XCTAssertEqual(MarkdownRenderer.quotedBodyLines("```\na\n\nb", definitions: .none), [.code(lines: ["a", "", "b"], language: "")])
        XCTAssertEqual(MarkdownRenderer.quotedBodyLines("text\n~~~ sh\na\n\n\n  b\n~~~", definitions: .none),
                       [.text("text"), .code(lines: ["a", "", "", "  b"], language: "sh")])
        XCTAssertEqual(MarkdownRenderer.quotedBodyLines("  ```\n    a\n  b\n  ```", definitions: .none), [.code(lines: ["  a", "b"], language: "")])
        XCTAssertEqual(MarkdownRenderer.quotedBodyLines("```\na\n\n$$x^2$$\n\nb\n```", definitions: .none),
                       [.code(lines: ["a", "", "$$x^2$$", "", "b"], language: "")])
        XCTAssertEqual(MarkdownRenderer.quotedBodyLines("```mermaid\ngraph TD\nA-->B\n```", definitions: .none),
                       [.code(lines: ["graph TD", "A-->B"], language: "mermaid")])
        XCTAssertEqual(MarkdownRenderer.quotedBodyLines("```\n```\nafter", definitions: .none), [.code(lines: [], language: ""), .text("after")])
        // As drawn: every line of the unclosed block in its box.
        let body = try quoteBody("> ```\n> a\n>\n> b")
        XCTAssertEqual(lines(body), ["a", "", "b"])
        XCTAssertEqual(codeRanges(body).map(\.length), [(body.string as NSString).length])
        // A footnote's text keeps its own reading (no code lines).
        XCTAssertEqual(MarkdownRenderer.quotedBodyLines("```\na\n```", codeBlocks: false, definitions: .none), [.text("``` a ```")])
    }

    /// The code block's token colours, as a code block outside a quote gets
    /// them (`BlockTextConverter.codeTokens`); a plain-text language none.
    func testAQuotesFenceHasTheCodeBlocksTokenColours() throws {
        func colour(_ markdown: String, at word: String) throws -> NSColor? {
            let body = try quoteBody(markdown)
            let at = (body.string as NSString).range(of: word).location
            return (body.attribute(.foregroundColor, at: at, effectiveRange: nil) as? NSColor)?.usingColorSpace(.sRGB)
        }
        let role = { (color: Color) in NSColor(color).usingColorSpace(.sRGB) }
        XCTAssertEqual(try colour("> ```swift\n> let a = \"s\"\n> ```", at: "let"), role(theme.keywordColor))
        XCTAssertEqual(try colour("> ```swift\n> let a = \"s\"\n> ```", at: "\"s\""), role(theme.stringColor))
        XCTAssertEqual(try colour("> ```swift\n> let a = \"s\"\n> ```", at: "a ="), role(theme.textColor))
        XCTAssertEqual(try colour("> ```text\n> let a = \"s\"\n> ```", at: "let"), role(theme.textColor))
    }

    /// The colours are painted on the converted string
    /// (`BlockTextConverter.paintingQuotedCode`) on every path a body takes
    /// — without formulas, with an inline formula, with a display formula,
    /// in an alert — and each block by its own language (two blocks one
    /// after the other are two boxes).
    func testAQuotesFenceIsPaintedOnEveryConversionPath() throws {
        func colour(_ markdown: String, at word: String) throws -> NSColor? {
            let body = try quoteBody(markdown)
            let at = (body.string as NSString).range(of: word).location
            XCTAssertNotEqual(at, NSNotFound, word)
            return (body.attribute(.foregroundColor, at: at, effectiveRange: nil) as? NSColor)?.usingColorSpace(.sRGB)
        }
        let keyword = NSColor(theme.keywordColor).usingColorSpace(.sRGB)
        let text = NSColor(theme.textColor).usingColorSpace(.sRGB)
        let fence = "> ```swift\n> let code = 1\n> ```"
        XCTAssertEqual(try colour("> plain\n>\n" + fence, at: "let"), keyword)
        XCTAssertEqual(try colour("> with $x^2$ inline\n>\n" + fence, at: "let"), keyword)
        XCTAssertEqual(try colour("> $$x^2$$\n>\n" + fence, at: "let"), keyword)
        XCTAssertEqual(try colour("> [!NOTE]\n> a note\n>\n" + fence, at: "let"), keyword)
        let two = "> ```swift\n> let first = 1\n> ```\n> ```text\n> let second = 2\n> ```"
        XCTAssertEqual(try colour(two, at: "let first"), keyword)
        XCTAssertEqual(try colour(two, at: "let second"), text)
    }

    /// Cost (work, not the clock): the renderer's string for a fenced block
    /// carries no token runs — at most three runs (the first line's style,
    /// the lines between, the last line's), whatever its length; the
    /// colours come from the converter. Token runs built in an
    /// `AttributedString` more than doubled a quote-heavy document's parse.
    func testTheRendererBuildsAQuotesFenceInAtMostThreeRuns() {
        let renderer = MarkdownRenderer(theme: theme)
        let lines = (1...40).map { "let value\($0) = \"s\" + 1 // \($0)" }
        let block = renderer.quotedCode(lines, language: "swift")
        XCTAssertLessThanOrEqual(block.runs.count, 3)
        XCTAssertEqual(renderer.quotedCode(["let a = 1"], language: "swift").runs.count, 1)
        XCTAssertEqual(renderer.quotedCode(["let a = 1", "let b = 2"], language: "swift").runs.count, 2)
    }

    /// Cost (work, not the clock): a quote body without three backticks or
    /// tildes in a row is cleared by a byte scan, its lines never read one
    /// by one for fences (`quoteBodyFences`, which the join, the list
    /// lines and the definitions ask, several times per body); a body with
    /// a fence is read and answered as before. So is a body without
    /// indented code (1.17), headings and indented prose lines included.
    func testABodyWithoutAFenceIsNotReadLineByLineForFences() {
        let saved = MarkdownBlockParser.quoteBodyFenceLinesReadForTesting
        defer { MarkdownBlockParser.quoteBodyFenceLinesReadForTesting = saved }
        let plain = (1...200).map { "> line \($0) with `code`, ~~gone~~ and $5\n>\n> - an item ``x``" }
            .joined(separator: "\n>\n")
        MarkdownBlockParser.quoteBodyFenceLinesReadForTesting = 0
        _ = parse(plain)
        XCTAssertEqual(MarkdownBlockParser.quoteBodyFenceLinesReadForTesting, 0)
        // Indented code (1.17) needs a line four columns in that no
        // paragraph line comes right before: prose whose continuation lines
        // are indented is cleared by byte looks too, parsed and drawn.
        let deep = (1...200).map { "> line \($0) of prose\n>     goes on, indented\n>\n> # Heading \($0)" }
            .joined(separator: "\n>\n")
        let deepBlocks = parse(deep)
        let renderer = MarkdownRenderer(theme: theme)
        for block in deepBlocks {
            if case .blockquote(let body, _) = block.content { _ = renderer.renderQuotedBody(body) }
        }
        XCTAssertEqual(MarkdownBlockParser.quoteBodyFenceLinesReadForTesting, 0)
        _ = parse("> text\n>\n>     code")
        XCTAssertGreaterThan(MarkdownBlockParser.quoteBodyFenceLinesReadForTesting, 0)
        MarkdownBlockParser.quoteBodyFenceLinesReadForTesting = 0
        _ = parse("> text\n> ~~~\n> code\n> ~~~")
        XCTAssertGreaterThan(MarkdownBlockParser.quoteBodyFenceLinesReadForTesting, 0)
        // A body opened by indented code, then prose with indented lines:
        // the code question is answered from the line before each candidate
        // (`QuoteBodyItems.indentedCodeColumns`), and the reading stops past
        // the last one (`readingQuoteBody`), so the body's items are read for
        // a handful of lines, not for every line, parsed and drawn (else
        // such a quote's parse cost a fifth more, its lines read twice).
        let savedItems = MarkdownBlockParser.quoteBodyItemLinesReadForTesting
        defer { MarkdownBlockParser.quoteBodyItemLinesReadForTesting = savedItems }
        for count in [500, 4_000] {
            let indented = ">     code\n" + (1...count).map { "> prose \($0)\n>     goes on \($0)" }.joined(separator: "\n")
            MarkdownBlockParser.quoteBodyItemLinesReadForTesting = 0
            MarkdownBlockParser.quoteBodyFenceLinesReadForTesting = 0
            for block in parse(indented) {
                if case .blockquote(let body, _) = block.content { _ = renderer.renderQuotedBody(body) }
            }
            XCTAssertLessThanOrEqual(MarkdownBlockParser.quoteBodyItemLinesReadForTesting, 20, "\(count)")
            XCTAssertLessThanOrEqual(MarkdownBlockParser.quoteBodyFenceLinesReadForTesting, 40, "\(count)")
        }
        // A body with an item still reads its items from it on.
        MarkdownBlockParser.quoteBodyItemLinesReadForTesting = 0
        _ = parse(">     code\n> - a\n>\n>       more code")
        XCTAssertGreaterThan(MarkdownBlockParser.quoteBodyItemLinesReadForTesting, 0)
        let fences = MarkdownBlockParser.quoteBodyFences(["a", "  ````", "``", "````"])
        XCTAssertEqual(fences.opens, [false, true, false, false])
        XCTAssertEqual(fences.inside, [false, false, true, true])
        XCTAssertEqual(MarkdownBlockParser.quoteBodyFences(["`` ` ``", "~~x~~"]).opens, [false, false])
    }

    /// Deterministic pseudo-random numbers (SplitMix64): the generated
    /// bodies are the same every run.
    private struct SeededGenerator {
        var state: UInt64
        mutating func next(below count: Int) -> Int {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return Int((z ^ (z >> 31)) % UInt64(count))
        }
    }

    /// The bounds of a body's reading (1.17: `readingQuoteBody` stops past
    /// the last line that may open indented code or be a rule shape, that
    /// line is judged by the one before it, `mayEndParagraph`, and
    /// `QuoteBodyItems` reads the items only from the first line that may be
    /// one) promise the answers of reading every body whole. They broke it
    /// (`$$`, a nested `>` and `[^` were missing from
    /// `mayEndParagraph`, so `>     a⏎> $$x$$⏎>     b` drew "b" after the
    /// formula as text, not as code). A counter cannot see that: every body
    /// of a generated set is parsed, converted and measured both ways, and
    /// its blocks, strings and heights must be equal. Nor can it see a
    /// reading that is the same both ways and wrong (`> $$⏎>     x^2⏎>
    /// $$` drew text, a code box and text, bounded and whole alike, where
    /// the page draws a formula): every generated body holding `$$` is
    /// compared with a second reference too, the page's parse of the same
    /// lines (`QuoteBodyTwin`), for its formulas and code.
    func testABoundedQuoteBodyReadsAsTheWholeBody() {
        let saved = MarkdownBlockParser.quoteBodyReadWholeForTesting
        defer { MarkdownBlockParser.quoteBodyReadWholeForTesting = saved }
        // Four failing inputs, then bodies of the shapes that close a
        // paragraph or open code, in random order.
        var cases = [">     a\n> $$x$$\n>     b", ">     a\n> $$\n> x\n> $$\n>     b",
                     ">     a\n>   - sub\n>  > n\n>     ---", ">       icode\n>  > n\n>     ***",
                     ">     a\n> [^1]: fn\n>     b\n\n[^1]: n", ">     a\n> > n\n>     b"]
        let shapes = [">     code", ">", ">", "> text", "> - item", ">   - sub", ">       icode", "> ```", "> ~~~",
                      ">     ***", ">     ---", "> ***", "> 1. one", ">    cont", "lazy", ">\tcode", "> $$x$$", "> $$",
                      "> x", "> <div>", "> | a |", "> |---|", ">         deep", ">     ```", ">   ```", "> - ```",
                      ">  > n", "> > n", "> > ~~~", ">     ~~~", "> 2) two", ">      x", "> [^1]: fn", "> [r]: /u",
                      "> ## h", "> ===", "===", "> <br>", "> \\[x\\]", "> $y$ text",
                      "> y$$", "> $$z", ">     $$", "> $$a$$ b", ">   $$w$$"]
        var random = SeededGenerator(state: 0x5157_4F54_4553)
        for _ in 0..<1_200 {
            var lines = (0..<(2 + random.next(below: 8))).map { _ in shapes[random.next(below: shapes.count)] }
            if !lines[0].hasPrefix(">") { lines[0] = "> " + lines[0] }
            cases.append("x\n\n" + lines.joined(separator: "\n") + "\n\n[r]: /u\n[^1]: n")
        }
        let differing = cases.filter { drawnReading($0, whole: false) != drawnReading($0, whole: true) }
        XCTAssertEqual(differing, [], "\(differing.count) of \(cases.count) bodies read otherwise when bounded")
        // The page's twin: bodies holding `$$` of the shapes whose quote and
        // page readings agree without a formula (`QuoteBodyTwin.unlike`
        // lists the ones that do not, each a known difference of its own).
        MarkdownBlockParser.quoteBodyReadWholeForTesting = false
        let twinShapes = shapes.filter { !QuoteBodyTwin.unlike.contains($0) }
        var twins: [String] = []
        while twins.count < 600 {
            var lines = (0..<(2 + random.next(below: 8))).map { _ in twinShapes[random.next(below: twinShapes.count)] }
            guard lines.contains(where: { $0.contains("$$") }) else { continue }
            if !lines[0].hasPrefix(">") { lines[0] = "> " + lines[0] }
            twins.append("x\n\n" + lines.joined(separator: "\n") + "\n\n[r]: /u\n[^1]: n")
        }
        let unlikePage = twins.filter { !QuoteBodyTwin.drawsAsThePage($0, theme: theme) }
        XCTAssertEqual(unlikePage, [], "\(unlikePage.count) of \(twins.count) bodies with `$$` unlike the page")
        // Headings and lines of space too, beside the page (`> <br>⏎>
        // ===` drew an empty heading, `> <br>⏎> $$$$` an empty line and
        // `> - a⏎> $$x$$⏎> b⏎> ---` a rule, where the page draws the text
        // "===", nothing and a heading "b"): those inputs, then bodies of
        // the shapes that make, end or fold a heading or stand as space,
        // `> <br>`, `> ===` and `===` among them — no indented line after
        // them (`unlike`: the page's paragraph goes on there, the quote's
        // code) and no wrapper tag inside a Setext paragraph (queued).
        var spaced = ["> $$x$$\n> <br>\n> ===", "> text\n> <br>\n> ===", "> <br>\n> ===", "> <div>\n> ===",
                      "> </div>\n> ---", "> text\n> <br>\n> more\n> ===", "> <br>\n> $$$$", "> $$$$\n> <br>",
                      "> <br>\n> $$ $$\n>\n> end", "> - a\n> $$x$$\n> b\n> ---", "> 1. a\n> $$x$$\n> b\n> ===",
                      "> - a\n> $$$$\n> b\n> ---", "> - a\n> $$\n> x\n> $$\n> b\n> ---"]
        let spaceShapes = ["> text", "> x", ">", ">", "> <br>", "> <br><br>", "> ===", "===", "> ---", "> $$x$$",
                           "> $$", "> $$$$", "> $$ $$", "> - item", "> 1. one", "> ## h", "> $$a$$ b", "> $$p$$ $$q$$"]
        for _ in 0..<600 {
            var lines = (0..<(2 + random.next(below: 7))).map { _ in spaceShapes[random.next(below: spaceShapes.count)] }
            if !lines[0].hasPrefix(">") { lines[0] = "> " + lines[0] }
            spaced.append(lines.joined(separator: "\n"))
        }
        let unlikeSpaced = spaced.map { "x\n\n" + $0 + "\n\n[r]: /u\n[^1]: n" }
            .filter { !QuoteBodyTwin.drawsAsThePage($0, theme: theme, headings: true) }
        XCTAssertEqual(unlikeSpaced, [],
                       "\(unlikeSpaced.count) of \(spaced.count) bodies whose headings or space are unlike the page")
        // The first input as a whole reading draws it: code, the formula, code.
        MarkdownBlockParser.quoteBodyReadWholeForTesting = false
        let fences = MarkdownBlockParser.quoteBodyFences(["    a", "$$x$$", "    b"])
        XCTAssertEqual(fences.opens, [true, false, true])
        XCTAssertEqual(fences.indented, [4, 0, 4])
        XCTAssertEqual(MarkdownBlockParser.quoteBodyFences(["    a", "$$", "x", "$$", "    b"]).opens,
                       [true, false, false, false, true])
        XCTAssertEqual(MarkdownBlockParser.quoteBodyFences(["      icode", " > n", "    ***"]).opens, [true, false, true])
    }

    /// Every block of `markdown` as drawn with its bodies read bounded
    /// (`whole` false) or whole (`quoteBodyReadWholeForTesting`): its source
    /// lines, content, measured height and the converted string's
    /// signature. The caller saves and restores the switch.
    private func drawnReading(_ markdown: String, whole: Bool) -> [String] {
        MarkdownBlockParser.quoteBodyReadWholeForTesting = whole
        let blocks = parse(markdown)
        let measured = BlockHeightMeasurer.measure(blocks: blocks, theme: theme, fontScale: 1, contentWidth: 700,
                                                   math: Self.stubMath)
        return blocks.enumerated().map { index, block in
            let content: String
            if case .text(let text) = block.content { content = String(text.characters) } else {
                content = "\(block.content)"
            }
            let string = measured.converted[block.id].map { signature($0).joined(separator: " ¶ ") } ?? "-"
            return "\(block.sourceLine) \(block.bodySourceLines ?? []) \(content) "
                + String(format: "%.2f ", measured.table.heights[index]) + string
        }
    }

    /// The bounded reading of a body's items before its first possible item
    /// line asks whether a paragraph is open only before a lone tag (HTML
    /// block kind 7: `<span>`, `</pre>`, `<br>` alone on the line — the one
    /// line the nesting reads otherwise under paragraph text) and carries
    /// the answer along a run of them (1.18, `QuoteBodyItems`). The set above
    /// holds `<div>` and `<br>` only: here bodies of lone tags (some with
    /// spaces or tabs after them), autolinks, tags inside text and HTML
    /// blocks among text, code, items and underlines are drawn bounded and
    /// whole, and must be equal. A gate too narrow (one lone tag left out,
    /// or a byte look that reads only the last byte, so `<br>  ` is left
    /// out) or a carry past a line that changes the paragraph reads the
    /// indented line after `text⏎<span>` as code.
    func testABoundedQuoteBodyWithHTMLLinesReadsAsTheWholeBody() {
        let saved = MarkdownBlockParser.quoteBodyReadWholeForTesting
        defer { MarkdownBlockParser.quoteBodyReadWholeForTesting = saved }
        // The class first: lone tags under text (alone and in runs), under
        // a block, after a blank line and after an HTML block, then a line
        // four columns in.
        var cases = ["> text\n> <span>\n>     x", "> text\n> <br>\n> <br>\n> </pre>\n>     x",
                     "> <div>\n> <span>\n>     x", ">\n> <br>\n> <br>\n>     x", "> ===\n> <br>\n> <span>\n>     x",
                     "> text\n> <pre>x</pre>\n> <br>\n>     x", "> <https://e.com>\n> <br>\n>     x",
                     "> text\n> <span>\n> - a\n>       x", "> text\n>     <span>\n>     x"]
        let shapes = ["> <span>", "> </pre>", "> <br>", "> <br><br>", "> <https://e.com>", "> <https://e.com> x",
                      "> <b>x</b> t", "> <pre>x</pre>", "> <div>", "> <!-- c -->", "> text", ">", ">     code",
                      ">      x", ">\tcode", "> 2. b", "> - a", "> ===", "> ---", "===", "lazy",
                      ">     <span>", "> <img src=\"x.png\">", "> <br>  ", "> <span>\t"]
        var random = SeededGenerator(state: 0x4854_4D4C_5155_4F54)
        for _ in 0..<1_500 {
            var lines = (0..<(2 + random.next(below: 10))).map { _ in shapes[random.next(below: shapes.count)] }
            if !lines[0].hasPrefix(">") { lines[0] = "> " + lines[0] }
            cases.append(lines.joined(separator: "\n"))
        }
        let framed = cases.map { "x\n\n" + $0 + "\n\n[r]: /u\n[^1]: n" }
        let differing = framed.filter { drawnReading($0, whole: false) != drawnReading($0, whole: true) }
        XCTAssertEqual(differing, [],
                       "\(differing.count) of \(framed.count) bodies with HTML lines read otherwise when bounded")
    }

    /// `QuoteBodyItems` asks the kind-7 pattern only of a line its byte
    /// looks pass (`mayBeLoneTag`), so they must pass every line the
    /// pattern matches on ANY regex engine: the pattern reads the line
    /// without the spaces and tabs around it (`markerLine`), and an ICU `$`
    /// (`NSRegularExpression`, and `String.range(of:options:
    /// .regularExpression)` where the OS runs it there) also matches before
    /// ONE final line terminator. A look that wanted `>` as the last byte
    /// after spaces and tabs drew `> text⏎> <span>⟨U+2028⟩⏎>     x` as text
    /// and a code box on such an engine, where the whole body reads as one
    /// text. Pinned without the pattern, so it holds whatever engine this
    /// OS has: each of the six terminators after a tag (spaces or tabs
    /// before or after it) passes; two terminators, before which no `$`
    /// stands, and a line that ends in text do not. (Since 1.18 kind 7 is
    /// one byte reading that takes no terminator on any system,
    /// `HTMLBlockSyntax.isCompleteTag`; the look stays this wide, which
    /// only costs a reading.)
    func testTheLoneTagLookPassesWhatThePatternMatchesOnAnyEngine() {
        let look = MarkdownBlockParser.QuoteBodyItems.mayBeLoneTag
        let terminators = ["\u{0B}", "\u{0C}", "\r", "\u{85}", "\u{2028}", "\u{2029}"]
        var passing: [String] = [], failing: [String] = []
        for tag in ["<span>", "<span>  ", "<br>\t", "</pre>"] {
            passing += [tag, "  " + tag]
            for terminator in terminators {
                passing += [tag + terminator, tag + terminator + "  ", tag + terminator + " \t"]
                failing += terminators.map { tag + terminator + $0 }
            }
        }
        failing += ["<span> x", "<b>x</b> t", "<https://e.com> x", "<span>\u{2028}x", "<span>x\u{2028}", "text <span>"]
        func shown(_ line: String) -> String { line.unicodeScalars.map { $0.escaped(asASCII: true) }.joined() }
        XCTAssertEqual(passing.filter { !look($0) }.map(shown), [])
        XCTAssertEqual(failing.filter(look).map(shown), [])
        // And this OS's engine finds no lone tag among the lines the look
        // turns away (true of both engines).
        let loneTags = failing.filter { line in
            let marker = MarkdownBlockParser.markerLine(line)
            return MarkdownBlockParser.startsHTMLBlock(line, marker: marker)
                && !MarkdownBlockParser.startsHTMLBlock(line, marker: marker, interruptingParagraph: true)
        }
        XCTAssertEqual(loneTags.map(shown), [])
    }

    /// A quote whose lines start with `<` — autolinks, a tag leading its
    /// text, `<br>` runs — is not read line by line for its items: the
    /// bounded reading asks whether a paragraph is open only before a lone
    /// tag, once per run of them (`QuoteBodyItems`). Pinned for each of the
    /// four shapes: a body of 4 000 lines reads as many lines into the
    /// nesting as one of 500, and at most 8; and where the answer matters
    /// (a lone tag under text, before a line four columns in) it is still
    /// asked, and that line stays text. Counted, not timed (a constant
    /// factor; `CostScaling` cannot see it).
    func testAQuoteOfTagLinesIsNotReadLineByLineForItsItems() {
        let saved = MarkdownBlockParser.quoteBodyItemLinesReadForTesting
        defer { MarkdownBlockParser.quoteBodyItemLinesReadForTesting = saved }
        let renderer = MarkdownRenderer(theme: theme)
        func linesRead(_ lines: [String]) -> Int {
            MarkdownBlockParser.quoteBodyItemLinesReadForTesting = 0
            for block in parse(lines.joined(separator: "\n")) {
                if case .blockquote(let body, _) = block.content { _ = renderer.renderQuotedBody(body) }
            }
            return MarkdownBlockParser.quoteBodyItemLinesReadForTesting
        }
        let shapes: [(name: String, lines: (Int) -> [String])] = [
            ("autolink run", { count in (0..<count).map { "> <https://example.com/\($0)> is a link" } }),
            ("autolink alone", { count in ["> intro"] + (0..<count).map { "> <https://example.com/\($0)>" } }),
            ("tag lead", { count in ["> intro"] + (0..<count).map { "> <b>bold \($0)</b> text" } }),
            ("<br> run", { count in ["> a", ">"] + Array(repeating: "> <br>", count: count) + [">", "> b"] }),
        ]
        for shape in shapes {
            let small = linesRead(shape.lines(500)), large = linesRead(shape.lines(4_000))
            XCTAssertEqual(large, small, "\(shape.name): 500 lines read \(small), 4 000 read \(large)")
            XCTAssertLessThanOrEqual(large, 8, shape.name)
        }
        // Where the answer matters it is still asked: a lone tag under text
        // goes on with it, so the line four columns in is that text, no
        // code (the page: "text <span> x").
        let control = "> text\n> <span>\n>     x"
        XCTAssertGreaterThan(linesRead([control]), 0)
        let body = parse(control).compactMap { block -> String? in
            if case .blockquote(let content, _) = block.content { return content }
            return nil
        }
        XCTAssertEqual(body.count, 1)
        let code = body.flatMap { MarkdownRenderer.quotedBodyLines($0, definitions: .none) }.filter {
            if case .code = $0 { return true }
            return false
        }
        XCTAssertEqual(code.count, 0, "\(body)")
    }

    /// A quote whose lines alternate a lone tag and a text line (`> <br>⏎>
    /// text`, `> <span>⏎> text`) costs its bounded reading no more than
    /// 1.17 did (1.18 had made it 26-32 % slower): a tag's HTML block start
    /// is read only where a later line needs to know whether the tag goes
    /// on with a paragraph — the next line is a tag too, or an item, or four
    /// columns in — and then ONCE (`MarkdownBlockParser.startsLoneTag`; it
    /// was asked twice, the first time through a regular expression, and
    /// then once per tag whatever followed). Counted, not timed: the
    /// readings of an HTML block start (none where text follows every tag;
    /// one per tag of a run, the last one asked by the item after it, which
    /// the nesting then reads itself) and the lines read into a nesting (a
    /// body of 4 000 lines as many as one of 500, at most 8). Where a
    /// nesting still answers — a line four columns in after a lone tag (is
    /// it code?), a lone tag after a line that may end a paragraph
    /// (`[a] …`) — it is asked (the counter moves) and the line four
    /// columns in stays the paragraph's.
    func testAQuoteThatAlternatesLoneTagsAndTextReadsATagOnlyWhereALaterLineNeedsIt() {
        let savedReads = MarkdownBlockParser.quoteBodyItemLinesReadForTesting
        let savedWhole = MarkdownBlockParser.quoteBodyReadWholeForTesting
        defer {
            MarkdownBlockParser.quoteBodyItemLinesReadForTesting = savedReads
            MarkdownBlockParser.quoteBodyReadWholeForTesting = savedWhole
        }
        // The items read lazily (the shipping setting), whatever another
        // test left the switch at.
        MarkdownBlockParser.quoteBodyReadWholeForTesting = false
        let renderer = MarkdownRenderer(theme: theme)
        func linesRead(_ lines: [String]) -> Int {
            MarkdownBlockParser.quoteBodyItemLinesReadForTesting = 0
            for block in parse(lines.joined(separator: "\n")) {
                if case .blockquote(let body, _) = block.content { _ = renderer.renderQuotedBody(body) }
            }
            return MarkdownBlockParser.quoteBodyItemLinesReadForTesting
        }
        for tag in ["<br>", "<span>"] {
            func shape(_ count: Int) -> [String] { (0..<count).flatMap { ["> \(tag)", "> text \($0)"] } }
            // No tag's HTML block start read by the items alone: the text
            // line after each needs no answer about it.
            var items = MarkdownBlockParser.QuoteBodyItems()
            let before = MarkdownBlockParser.htmlBlockStartReads.count
            for line in shape(1_000) { items.read(String(line.dropFirst(2))) }
            XCTAssertEqual(MarkdownBlockParser.htmlBlockStartReads.count - before, 0,
                           "\(tag): readings of 1 000 lone tags' HTML block starts")
            // A run of them, then an item: each tag read once, as the next
            // one (the item, for the last) asks it — 999 readings more for
            // 1 000 tags than for one (the nesting the item turns on reads
            // the last tag itself in both).
            func runReads(_ count: Int) -> Int {
                var run = MarkdownBlockParser.QuoteBodyItems()
                let start = MarkdownBlockParser.htmlBlockStartReads.count
                for line in ["text"] + Array(repeating: tag, count: count) + ["- item"] { run.read(line) }
                return MarkdownBlockParser.htmlBlockStartReads.count - start
            }
            XCTAssertEqual(runReads(1_000) - runReads(1), 999,
                           "\(tag): readings of a run of 1 000 lone tags' HTML block starts, past one")
            // No nesting read per text line.
            let small = linesRead(shape(250)), large = linesRead(shape(2_000))
            XCTAssertEqual(large, small, "\(tag): 500 lines read \(small), 4 000 read \(large)")
            XCTAssertLessThanOrEqual(large, 8, tag)
            // Where a nesting still answers it is asked (the counter moves),
            // and the line four columns in goes on with the paragraph: no
            // code (a paragraph open after the text, and after `[a] …`).
            for control in [shape(3) + ["> \(tag)", ">     x"], shape(3) + ["> [a] text", "> \(tag)", ">     x"]] {
                XCTAssertGreaterThan(linesRead(control), 0, "\(tag): \(control)")
                let blocks = parse(control.joined(separator: "\n"))
                guard blocks.count == 1, case .blockquote(let body, _) = blocks[0].content else {
                    return XCTFail("\(tag): \(blocks.map(\.content))")
                }
                let code = MarkdownRenderer.quotedBodyLines(body, definitions: .none).filter {
                    if case .code = $0 { return true }
                    return false
                }
                XCTAssertEqual(code.count, 0, "\(tag): \(body)")
            }
        }
    }

    /// A lone tag after a line the nesting must read to say whether a
    /// paragraph is open after it (`_em_ text`, `[a] text`, a link, an
    /// unclosed `$$`: each may start a block by its first byte,
    /// `mayEndParagraph`) or a long tag after text costs the bounded reading
    /// nothing while no later line needs the answer (1.18 still read those
    /// quotes 1.5-6 % slower than 1.17: every tag's HTML block start, and a
    /// nesting for the line before it, as 1.17 did). Counted, not timed, for
    /// each shape: the items alone read no HTML block start, and a body of
    /// 4 000 lines reads as many lines into a nesting as one of 500, at most
    /// 8. Where a later line needs the answer (a line four columns in after
    /// the tag: is it code?) it is asked (the counter moves), and the body
    /// draws as when every line is read from its first.
    func testALoneTagAfterAnyLineIsReadOnlyWhereALaterLineNeedsIt() {
        let saved = MarkdownBlockParser.quoteBodyItemLinesReadForTesting
        let savedWhole = MarkdownBlockParser.quoteBodyReadWholeForTesting
        defer {
            MarkdownBlockParser.quoteBodyItemLinesReadForTesting = saved
            MarkdownBlockParser.quoteBodyReadWholeForTesting = savedWhole
        }
        let renderer = MarkdownRenderer(theme: theme)
        func linesRead(_ lines: [String]) -> Int {
            MarkdownBlockParser.quoteBodyReadWholeForTesting = false
            MarkdownBlockParser.quoteBodyItemLinesReadForTesting = 0
            for block in parse(lines.joined(separator: "\n")) {
                if case .blockquote(let body, _) = block.content { _ = renderer.renderQuotedBody(body) }
            }
            return MarkdownBlockParser.quoteBodyItemLinesReadForTesting
        }
        let longTag = "<span title=\"" + String(repeating: "x", count: 2_048) + "\">"
        let shapes: [(name: String, tag: String, text: (Int) -> String)] = [
            ("_em_ text", "<br>", { "_em_ text \($0)" }),
            ("[a] text", "<br>", { "[a] text \($0)" }),
            ("[link](u) description", "<br>", { "[link \($0)](https://e.com/\($0)) description" }),
            ("unclosed $$", "<br>", { "$$ x_\($0)" }),
            ("2 kB tag", longTag, { "text \($0)" }),
        ]
        for shape in shapes {
            func lines(_ count: Int) -> [String] { (0..<count).flatMap { ["> \(shape.tag)", "> \(shape.text($0))"] } }
            MarkdownBlockParser.quoteBodyReadWholeForTesting = false
            var items = MarkdownBlockParser.QuoteBodyItems()
            let before = MarkdownBlockParser.htmlBlockStartReads.count
            for line in lines(1_000) { items.read(String(line.dropFirst(2))) }
            XCTAssertEqual(MarkdownBlockParser.htmlBlockStartReads.count - before, 0,
                           "\(shape.name): readings of 1 000 tags' HTML block starts")
            let small = linesRead(lines(250)), large = linesRead(lines(2_000))
            XCTAssertEqual(large, small, "\(shape.name): 500 lines read \(small), 4 000 read \(large)")
            XCTAssertLessThanOrEqual(large, 8, shape.name)
            let control = (lines(3) + ["> \(shape.text(3))", "> \(shape.tag)", ">     x"]).joined(separator: "\n")
            XCTAssertGreaterThan(linesRead([control]), 0, shape.name)
            let framed = "x\n\n" + control + "\n\n[r]: /u\n[^1]: n"
            XCTAssertEqual(drawnReading(framed, whole: false), drawnReading(framed, whole: true), shape.name)
        }
    }

    /// The quote path's checks for ```` ``` ````, `~~~` and `$$` read bytes
    /// (`containsRun`): a run of exactly that many, anywhere, longer runs too.
    func testTheBodysFenceAndFormulaChecksReadRuns() {
        let backtick = UInt8(ascii: "`"), dollar = UInt8(ascii: "$")
        XCTAssertTrue(MarkdownRenderer.containsRun(of: backtick, count: 3, in: "a ```swift"))
        XCTAssertTrue(MarkdownRenderer.containsRun(of: backtick, count: 3, in: "````"))
        XCTAssertFalse(MarkdownRenderer.containsRun(of: backtick, count: 3, in: "`` ` ``"))
        XCTAssertTrue(MarkdownRenderer.containsRun(of: dollar, count: 2, in: "é $$x$$"))
        XCTAssertFalse(MarkdownRenderer.containsRun(of: dollar, count: 2, in: "$5 and $10"))
        XCTAssertFalse(MarkdownRenderer.containsRun(of: dollar, count: 2, in: ""))
        XCTAssertTrue(MarkdownRenderer.containsRun(of: dollar, count: 2, in: "x$$"[...]))
    }

    /// The box stands at the body's margin, its text a padding in; a block
    /// a list item of the body owns (its fence at the item's text column)
    /// stands at the item's text.
    func testAQuotesFenceUnderAnItemStandsAtTheItemsText() throws {
        let padding = BlockLayout.QuotedCode.horizontalPadding
        func style(_ body: NSAttributedString, at word: String) -> NSParagraphStyle? {
            body.attribute(.paragraphStyle, at: (body.string as NSString).range(of: word).location,
                           effectiveRange: nil) as? NSParagraphStyle
        }
        func box(_ body: NSAttributedString, at word: String) -> QuotedCodeBox? {
            body.attribute(.quotedCode, at: (body.string as NSString).range(of: word).location,
                           effectiveRange: nil) as? QuotedCodeBox
        }
        let margin = try quoteBody("> nnn\n> ```\n> code\n> ```")
        XCTAssertEqual(lines(margin), ["nnn", "code"])
        XCTAssertEqual(box(margin, at: "code")?.leading ?? -1, 0, accuracy: 0.01)
        XCTAssertEqual(style(margin, at: "code")?.headIndent ?? -1, padding, accuracy: 0.01)
        XCTAssertEqual(style(margin, at: "code")?.firstLineHeadIndent ?? -1, padding, accuracy: 0.01)
        XCTAssertEqual(style(margin, at: "code")?.tailIndent ?? 1, -padding, accuracy: 0.01)

        let owned = try quoteBody("> - nnn a\n>   ```\n>   code\n>     more\n>   ```")
        XCTAssertEqual(lines(owned), ["• nnn a", "code", "  more"])
        let item = try XCTUnwrap(style(owned, at: "nnn"))
        XCTAssertGreaterThan(item.headIndent, 0, "the item hangs")
        XCTAssertEqual(box(owned, at: "code")?.leading ?? -1, item.headIndent, accuracy: 0.01)
        XCTAssertEqual(style(owned, at: "more")?.headIndent ?? -1, item.headIndent + padding, accuracy: 0.01)
    }

    // MARK: Measured as laid out

    /// A text view's height for `ns` at `width`: the block views' own setup
    /// (`configureForSelfSizing`), laid out in its display container — an
    /// independent stack, as `BlockHeightMeasurerTests` measures.
    private func liveTextHeight(_ ns: NSAttributedString, width: CGFloat) throws -> CGFloat {
        let textView = NSTextView(frame: NSRect(x: 0, y: 0, width: width, height: 10))
        textView.configureForSelfSizing()
        textView.textStorage?.setAttributedString(ns)
        let layoutManager = try XCTUnwrap(textView.layoutManager)
        let container = try XCTUnwrap(textView.textContainer)
        layoutManager.ensureLayout(for: container)
        return ceil(layoutManager.usedRect(for: container).height)
    }

    /// The measurer lays out a quote with fenced blocks as its text view
    /// does — at zoom 0.5, 1 and 3, narrow and wide, a block opening and one
    /// closing the body (where TextKit drops paragraph spacing), a line that
    /// wraps — and the box's vertical padding is in that height: a one-line
    /// block is its line plus twice the padding.
    func testAQuotesFenceIsMeasuredAsItIsLaidOut() throws {
        let markdown = """
            > ```
            > a first line long enough to wrap in the narrow column, and then some more words
            >     second
            > ```
            > text between
            > ```sh
            > last
            > ```
            """
        for scale in [0.5, 1, 3] as [CGFloat] {
            let blocks = MarkdownBlockParser(theme: theme, fontScale: scale).parse(markdown)
            for width in [200, 600] as [CGFloat] {
                let measured = BlockHeightMeasurer.measure(blocks: blocks, theme: theme, fontScale: scale,
                                                           contentWidth: width, math: Self.stubMath)
                let block = try XCTUnwrap(blocks.first)
                guard case .blockquote(_, let level) = block.content else { return XCTFail("a quote") }
                let ns = try XCTUnwrap(measured.converted[block.id])
                let bodyWidth = BlockLayout.Quote.bodyWidth(contentWidth: width, level: level)
                XCTAssertEqual(measured.table.heights[0] - 2 * BlockLayout.Quote.verticalPadding,
                               try liveTextHeight(ns, width: bodyWidth), accuracy: 0.5, "×\(scale) @\(width)")
            }
            // One line in a box: the line and both paddings.
            let one = MarkdownBlockParser(theme: theme, fontScale: scale).parse("> ```\n> a\n> ```")
            let oneBlock = try XCTUnwrap(one.first)
            let measured = BlockHeightMeasurer.measure(blocks: one, theme: theme, fontScale: scale,
                                                       contentWidth: 600, math: Self.stubMath)
            let line = NSAttributedString(string: "a", attributes: [
                .font: theme.fonts.appKit(size: BlockLayout.Code.codeFontSize * scale, monospaced: true)])
            let bodyWidth = BlockLayout.Quote.bodyWidth(contentWidth: 600, level: 1)
            XCTAssertEqual(BlockHeightMeasurer.exactHeight(text: try XCTUnwrap(measured.converted[oneBlock.id]),
                                                           width: bodyWidth),
                           BlockHeightMeasurer.exactHeight(text: line, width: bodyWidth)
                           + 2 * BlockLayout.QuotedCode.verticalPadding * scale, accuracy: 0.5, "×\(scale)")
        }
        // An alert's body the same.
        let alert = parse("> [!NOTE]\n> ```\n> a\n> ```\n> text")
        let measured = BlockHeightMeasurer.measure(blocks: alert, theme: theme, fontScale: 1, contentWidth: 400,
                                                   math: Self.stubMath)
        let ns = try XCTUnwrap(measured.converted[try XCTUnwrap(alert.first).id])
        XCTAssertEqual(BlockHeightMeasurer.exactHeight(text: ns, width: BlockLayout.Alert.bodyWidth(contentWidth: 400)),
                       try liveTextHeight(ns, width: BlockLayout.Alert.bodyWidth(contentWidth: 400)), accuracy: 0.5)
    }

    // MARK: Print, search, copy

    /// Print draws the window's lines (`printedQuotedBody`).
    func testPrintDrawsAQuotesFenceAsTheWindowDoes() throws {
        let content = try XCTUnwrap(parse(Self.quotedFence).compactMap { block -> String? in
            if case .blockquote(let content, _) = block.content { return content }
            return nil
        }.first)
        let printed = MarkdownRenderer(theme: theme).printedQuotedBody(content).flatMap { line -> [String] in
            switch line {
            case .text(let text): return String(text.characters).components(separatedBy: "\n")
            case .code(let code, _, _): return code.components(separatedBy: "\n")
            default: return [" "]
            }
        }
        XCTAssertEqual(printed, Self.quotedFenceLines)
    }

    /// Search finds a word of a code line, as it finds the quote's text.
    func testSearchFindsAQuotesCodeLine() {
        let blocks = parse(Self.quotedFence)
        XCTAssertEqual(DocumentSearch.computeMatches(in: blocks, term: "indented", theme: theme).matchBlockIds.count, 1)
        XCTAssertEqual(DocumentSearch.computeMatches(in: blocks, term: "**not bold**", theme: theme)
            .matchBlockIds.count, 1, "the characters as written")
    }

    /// A copy keeps the block's lines, their leading spaces and its blank
    /// lines (two in a row too), in plain text; RTF keeps the code font.
    func testACopyKeepsAQuotesCodeLinesAndSpaces() throws {
        let body = try quoteBody("> Before:\n> ```\n> a\n>\n>\n>     b\n> ```\n> after")
        let output = DocumentCopyBuilder.build([.text(body)])
        XCTAssertEqual(output.plain, "Before:\na\n\n\n    b\nafter")
        let rtf = try XCTUnwrap(output.rtf.rtf(from: NSRange(location: 0, length: output.rtf.length),
                                               documentAttributes: [:]))
        let back = try XCTUnwrap(NSAttributedString(rtf: rtf, documentAttributes: nil))
        let at = (back.string as NSString).range(of: "b").location
        let font = back.attribute(.font, at: at, effectiveRange: nil) as? NSFont
        XCTAssertTrue(font?.fontDescriptor.symbolicTraits.contains(.monoSpace) ?? false, "RTF keeps the code font")
    }

    // MARK: The box, drawn

    /// The document's text views paint a quote's code boxes under the
    /// selection (`SelfSizingTextView.drawBackground(in:)`, outside the test
    /// target): this stand-in has the same override.
    private final class QuotedCodeDrawingTextView: NSTextView {
        override func drawBackground(in rect: NSRect) {
            super.drawBackground(in: rect)
            let layoutManager = layoutManager as? DocumentSelectionLayoutManager
            layoutManager?.drawQuotedCodeBoxes(in: rect, of: self)
            layoutManager?.drawSelection(in: rect, of: self)
        }
    }

    /// `body` in a document-configured text view `width` wide, as tall as
    /// the measurer says its text is.
    private func drawingView(_ body: NSAttributedString, width: CGFloat) -> QuotedCodeDrawingTextView {
        let view = QuotedCodeDrawingTextView(frame: NSRect(x: 0, y: 0, width: width, height: 10))
        view.appearance = NSAppearance(named: .aqua)
        view.configureForSelfSizing()
        view.installDocumentSelectionLayoutManager()
        view.textStorage?.setAttributedString(body)
        view.frame = NSRect(x: 0, y: 0, width: width, height: BlockHeightMeasurer.exactHeight(text: body, width: width))
        view.layoutManager?.ensureLayout(for: view.textContainer!)
        return view
    }

    private func pixel(_ rep: NSBitmapImageRep, _ point: NSPoint) -> NSColor? {
        let scale = CGFloat(rep.pixelsWide) / rep.size.width
        return rep.colorAt(x: Int(point.x * scale), y: Int(point.y * scale))?.usingColorSpace(.sRGB)
    }

    private func near(_ a: NSColor?, _ b: NSColor?, within tolerance: CGFloat = 0.04) -> Bool {
        guard let a, let b else { return false }
        return abs(a.redComponent - b.redComponent) <= tolerance && abs(a.greenComponent - b.greenComponent) <= tolerance
            && abs(a.blueComponent - b.blueComponent) <= tolerance && abs(a.alphaComponent - b.alphaComponent) <= tolerance
    }

    /// The box is drawn where its padding was laid out: from the body's
    /// margin (or the owning item's text) to the right edge, from its first
    /// line's top padding to its last line's bottom padding, inside the
    /// height the measurer gives the text — also where it opens and closes
    /// the body — in the theme's code background, its corners rounded, and
    /// the selection on top of it.
    func testAQuotesCodeBoxIsDrawnWhereItsPaddingIsLaidOut() throws {
        let padding = BlockLayout.QuotedCode.verticalPadding
        for markdown in ["> Run:\n> ```\n> code line\n> ```\n> after", "> ```\n> code line\n> ```"] {
            let body = try quoteBody(markdown)
            let view = drawingView(body, width: 400)
            let layoutManager = try XCTUnwrap(view.layoutManager as? DocumentSelectionLayoutManager)
            let boxes = layoutManager.quotedCodeBoxRects(origin: view.textContainerOrigin)
            XCTAssertEqual(boxes.count, 1, markdown.debugDescription)
            let rect = try XCTUnwrap(boxes.first?.rect)
            XCTAssertEqual(rect.minX, view.textContainerOrigin.x, accuracy: 0.01, "from the body's margin")
            XCTAssertEqual(rect.maxX, view.textContainerOrigin.x + view.textContainer!.size.width, accuracy: 0.01,
                           "to the right edge")
            XCTAssertGreaterThanOrEqual(rect.minY, 0, "inside the measured height")
            XCTAssertLessThanOrEqual(rect.maxY, view.bounds.height + 0.01, "inside the measured height")
            // Its padding above and below the code's glyphs.
            let text = body.string as NSString
            let glyph = layoutManager.glyphIndexForCharacter(at: text.range(of: "code line").location)
            let line = layoutManager.lineFragmentUsedRect(forGlyphAt: glyph, effectiveRange: nil)
            let font = try XCTUnwrap(body.attribute(.font, at: text.range(of: "code").location,
                                                    effectiveRange: nil) as? NSFont)
            let lineHeight = NSLayoutManager().defaultLineHeight(for: font)
            XCTAssertEqual(rect.height, line.height, accuracy: 0.01, "the line fragment with its padding")
            XCTAssertEqual(rect.height, lineHeight + 2 * padding, accuracy: 1, "one line and both paddings")

            let rep = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
            view.cacheDisplay(in: view.bounds, to: rep)
            let fill = NSColor(theme.codeBackgroundColor).usingColorSpace(.sRGB)
            XCTAssertTrue(near(pixel(rep, NSPoint(x: rect.maxX - 6, y: rect.midY)), fill), "the box's fill")
            XCTAssertTrue(near(pixel(rep, NSPoint(x: rect.maxX - 6, y: rect.minY + 1)), fill), "its top padding")
            XCTAssertFalse(near(pixel(rep, NSPoint(x: rect.minX + 0.5, y: rect.minY + 0.5)), fill), "a rounded corner")
            if rect.minY > 3 {
                XCTAssertFalse(near(pixel(rep, NSPoint(x: rect.maxX - 6, y: rect.minY - 2)), fill), "nothing above it")
            }
            // The selection is drawn over the box.
            layoutManager.selectionCoveredRange = text.range(of: "code line")
            let selected = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
            view.cacheDisplay(in: view.bounds, to: selected)
            let ink = layoutManager.boundingRect(forGlyphRange: NSRange(location: glyph, length: 1), in: view.textContainer!)
            let inside = NSPoint(x: view.textContainerOrigin.x + ink.maxX + 1, y: view.textContainerOrigin.y + line.midY)
            XCTAssertFalse(near(pixel(selected, inside), fill), "the selection covers the box")
        }
        // Under an item of the body: from the item's text.
        let owned = try quoteBody("> - nnn a\n>   ```\n>   code\n>   ```")
        let view = drawingView(owned, width: 400)
        let layoutManager = try XCTUnwrap(view.layoutManager as? DocumentSelectionLayoutManager)
        let item = try XCTUnwrap(owned.attribute(.paragraphStyle, at: 0, effectiveRange: nil) as? NSParagraphStyle)
        XCTAssertEqual(layoutManager.quotedCodeBoxRects(origin: view.textContainerOrigin).first?.rect.minX ?? -1,
                       view.textContainerOrigin.x + item.headIndent, accuracy: 0.01)
    }

    /// Merge guard (fix/measure-cost): a code box's padding rides on the ONE
    /// line rule (`TaskBoxLine`, the layout manager's delegate) and its tag
    /// on the custom conversion scope (`\.documentText`). When either is
    /// given only to strings that need it, a body with a code box needs
    /// both: its tag through every conversion, its padding on the
    /// measurer's stack, the text view's own (the document's selection
    /// layout manager) and the view's measuring stack — a one-line box is
    /// its line plus both paddings on each, in a quote and an alert.
    func testACodeBoxKeepsItsTagAndItsPaddingOnEveryStack() throws {
        let width: CGFloat = 400
        let line = NSAttributedString(string: "a", attributes: [
            .font: theme.fonts.appKit(size: BlockLayout.Code.codeFontSize, monospaced: true)])
        let expected = BlockHeightMeasurer.exactHeight(text: line, width: width)
            + 2 * BlockLayout.QuotedCode.verticalPadding
        let quote = "> ```\n> a\n> ```"
        let block = try XCTUnwrap(parse(quote).first)
        guard case .blockquote(let content, _) = block.content else { return XCTFail("a quote") }
        let rendered = MarkdownRenderer(theme: theme).renderQuotedBody(content)
        let strings: [(name: String, string: NSAttributedString)] = [
            ("makeNSAttributedString", BlockTextConverter.makeNSAttributedString(
                from: rendered, hasInlineMath: false, theme: theme, fontScale: 1, math: Self.stubMath)),
            ("makeMathString", BlockTextConverter.makeMathString(from: rendered, theme: theme, fontScale: 1,
                                                                 math: Self.stubMath)),
            ("the measurer's quote", try quoteBody(quote)),
            ("the measurer's alert", try quoteBody("> [!NOTE]\n" + quote)),
        ]
        for (name, string) in strings {
            XCTAssertTrue(string.attribute(.quotedCode, at: 0, effectiveRange: nil) is QuotedCodeBox,
                          "\(name): the conversion dropped the box's tag (QuotedCodeAttribute needs the custom scope)")
            let rule = "the box needs the line rule (TaskBoxLine) on this stack"
            XCTAssertEqual(BlockHeightMeasurer.exactHeight(text: string, width: width), expected, accuracy: 0.5,
                           "\(name), the measurer's stack: \(rule)")
            let view = drawingView(string, width: width)
            let own = try XCTUnwrap(view.layoutManager)
            own.ensureLayout(for: try XCTUnwrap(view.textContainer))
            XCTAssertEqual(ceil(own.usedRect(for: view.textContainer!).height), expected, accuracy: 0.5,
                           "\(name), the text view's own stack: \(rule)")
            let measuring = view.addMeasuringStack()
            measuring.container.size = NSSize(width: width, height: CGFloat.greatestFiniteMagnitude)
            measuring.layoutManager.ensureLayout(for: measuring.container)
            XCTAssertEqual(ceil(measuring.layoutManager.usedRect(for: measuring.container).height), expected,
                           accuracy: 0.5, "\(name), the view's measuring stack: \(rule)")
        }
    }

    // MARK: The box on paper

    /// On paper a fenced block is one `.code` line: the window's lines, as
    /// characters only (print draws them as a printed code block draws its
    /// code), its box where the window's starts — the body's margin, or the
    /// owning item's text.
    func testPrintGivesAQuotesFenceItsOwnLine() throws {
        let renderer = MarkdownRenderer(theme: theme)
        func content(_ markdown: String) throws -> String {
            try XCTUnwrap(parse(markdown).compactMap { block -> String? in
                switch block.content {
                case .blockquote(let content, _), .alert(_, let content): return content
                default: return nil
                }
            }.first)
        }
        for head in ["", "> [!NOTE]\n"] {
            let printed = renderer.printedQuotedBody(try content(head + "> Run:\n> ```swift\n> let a = 1\n>     indented\n> ```\n> after"))
            XCTAssertEqual(printed.count, 3, head)
            guard printed.count == 3, case .code(let code, let indent, _) = printed[1] else { return XCTFail("a code line") }
            XCTAssertEqual(code, "let a = 1\n    indented")
            XCTAssertEqual(indent, 0, accuracy: 0.01)
        }
        let owned = try content("> - nnn a\n>   ```\n>   code\n>   ```")
        let item = try XCTUnwrap(try quoteBody("> - nnn a\n>   ```\n>   code\n>   ```")
            .attribute(.paragraphStyle, at: 0, effectiveRange: nil) as? NSParagraphStyle)
        guard case .code(_, let indent, _)? = renderer.printedQuotedBody(owned).last else { return XCTFail("a code line") }
        XCTAssertEqual(indent, item.headIndent, accuracy: 0.01, "at the item's text")
    }

    /// On paper a quote's fenced block IS a printed code block without its
    /// label, moved to `indent` (never larger than code
    /// outside a quote): drawn side by side, the two are the same pixels —
    /// font, line height, ink, padding and box — the quoted one starting
    /// at `indent`, nothing of it before. By role: no size or font named.
    @MainActor
    func testAQuotesPrintedCodeIsAPrintedCodeBlock() throws {
        let code = "let a = 1\n    indented\nreturn a"
        let column: CGFloat = 300, indent: CGFloat = 24
        for options in [ExportOptions.standard(),
                        .documentTheme(MarkdownTheme.theme(named: ThemeName.nord, colorScheme: .dark))] {
            func pixels(_ view: some View, width: CGFloat) throws -> (bytes: [UInt8], width: Int, height: Int) {
                let renderer = ImageRenderer(content: view.frame(width: width).background(Color.white)
                    .environment(\.colorScheme, options.colorScheme))
                renderer.scale = 2
                let image = try XCTUnwrap(renderer.cgImage)
                var bytes = [UInt8](repeating: 0, count: image.width * image.height * 4)
                let context = try XCTUnwrap(CGContext(data: &bytes, width: image.width, height: image.height,
                                                      bitsPerComponent: 8, bytesPerRow: image.width * 4,
                                                      space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
                context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
                return (bytes, image.width, image.height)
            }
            let quoted = try pixels(PrintedQuotedCodeBlock(code: code, indent: indent, options: options), width: column)
            let block = try pixels(PrintableCodeBlockView(code: code, language: "", options: options),
                                   width: column - indent)
            XCTAssertEqual(quoted.height, block.height, "as tall as the code block")
            guard quoted.height == block.height else { continue }
            let shift = Int(indent * 2)
            var differing = 0, beforeIndent = 0
            for y in 0..<quoted.height {
                for x in 0..<quoted.width {
                    let at = (y * quoted.width + x) * 4
                    if x < shift {
                        if quoted.bytes[at..<at + 3].contains(where: { $0 < 250 }) { beforeIndent += 1 }
                        continue
                    }
                    let other = (y * block.width + (x - shift)) * 4
                    if quoted.bytes[at..<at + 4] != block.bytes[other..<other + 4] { differing += 1 }
                }
            }
            XCTAssertEqual(differing, 0, "the same pixels as the code block")
            XCTAssertEqual(beforeIndent, 0, "nothing before its indent")
        }
    }

    /// The box is the printed code block's background shape, never a clip
    /// around the text (a clip around text can print it in another colour
    /// in the PDF), the quoted block is that view, and both print views
    /// draw a fenced block through it.
    @MainActor
    func testThePrintedCodeBoxIsNoClipAndBothBodiesUseIt() throws {
        let app = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("QuickMD")
        let printed = ExportOptionsTests.code(try String(contentsOf: app.appendingPathComponent("PrintedText.swift"),
                                                         encoding: .utf8).components(separatedBy: "\n"))
        let start = try XCTUnwrap(printed.range(of: "struct PrintedQuotedCodeBlock"))
        XCTAssertTrue(printed[start.lowerBound...].contains(
            "PrintableCodeBlockView(code: code, language: \"\", options: options, ink: ink, box: box)"),
                      "a printed code block without its label, in its quote's ink")
        let export = ExportOptionsTests.code(try String(contentsOf: app.appendingPathComponent("MarkdownExport.swift"),
                                                        encoding: .utf8).components(separatedBy: "\n"))
        let block = try XCTUnwrap(export.range(of: "struct PrintableCodeBlockView"))
        let blockEnd = try XCTUnwrap(export.range(of: "struct ", range: block.upperBound..<export.endIndex))
        let view = export[block.lowerBound..<blockEnd.lowerBound]
        for clip in ["clipShape", ".clipped", ".mask", ".cornerRadius("] {
            XCTAssertFalse(view.contains(clip), clip)
        }
        XCTAssertTrue(view.contains(".background(RoundedRectangle"), "a background shape")
        let pattern = #"case \.code\(let code, let indent, let box\):\s*PrintedQuotedCodeBlock\(code: code, indent: indent, options: options, ink: codeInk, box: box\)"#
        let count = (try NSRegularExpression(pattern: pattern)).numberOfMatches(in: export, range: NSRange(export.startIndex..., in: export))
        XCTAssertEqual(count, 2, "a quote's body and an alert's")
    }

    // MARK: - Rules (1.17)

    /// The dash rule a document draws for a thematic break.
    private static let dashRule = String(repeating: "─", count: 32)

    /// The one quote or alert of `markdown` in `theme` at `scale`, as the
    /// measurer converts it at `width`: the string its view shows, its
    /// block and its row height.
    private func measuredQuote(_ markdown: String, theme: MarkdownTheme, scale: CGFloat = 1,
                               width: CGFloat = 700) throws -> (string: NSAttributedString, block: MarkdownBlock, height: CGFloat) {
        let blocks = MarkdownBlockParser(theme: theme, fontScale: scale).parse(markdown)
        let index = try XCTUnwrap(blocks.firstIndex {
            if case .blockquote = $0.content { return true }
            if case .alert = $0.content { return true }
            return false
        }, markdown.debugDescription)
        let measured = BlockHeightMeasurer.measure(blocks: blocks, theme: theme, fontScale: scale, contentWidth: width,
                                                   math: Self.stubMath)
        return (try XCTUnwrap(measured.converted[blocks[index].id], markdown.debugDescription), blocks[index],
                measured.table.heights[index])
    }

    /// The paragraph style of the line of `string` that holds the dash rule.
    private func ruleStyle(_ string: NSAttributedString) -> NSParagraphStyle? {
        let found = (string.string as NSString).range(of: Self.dashRule)
        guard found.location != NSNotFound else { return nil }
        return string.attribute(.paragraphStyle, at: found.location, effectiveRange: nil) as? NSParagraphStyle
    }

    /// A thematic break inside a quote or an alert is drawn as the rule a
    /// document draws at its margin; until 1.17 its characters showed
    /// ("___", "***", "* * *"). GitHub (`gh api markdown -f mode=gfm`,
    /// 2026-11-29): `> iota⏎>⏎> ___⏎>⏎> kappa` →
    /// `<blockquote><p>iota</p><hr><p>kappa</p></blockquote>`;
    /// `> zeta⏎>    ***` → `<p>zeta</p><hr>`; `> ***⏎> after` →
    /// `<hr><p>after</p>`; `> [!NOTE]⏎> nu⏎>⏎> * * *⏎>⏎> xi` → the `<hr>`
    /// inside the alert; `> a⏎> - - -` → `<p>a</p><hr>` (spaced dashes
    /// underline nothing). The line is the margin rule's in every role —
    /// its characters, size and traits, colour (the theme's rule colour),
    /// one clipped line — in a light and a dark theme.
    func testARuleInAQuoteIsDrawnAsARule() throws {
        let rule = Self.dashRule
        let dracula = MarkdownTheme.theme(named: ThemeName.dracula, colorScheme: .dark)
        for theme in [MarkdownTheme.cached(for: .light), dracula] {
            let marginBlocks = MarkdownBlockParser(theme: theme).parse("a\n\n---")
            let marginMeasured = BlockHeightMeasurer.measure(blocks: marginBlocks, theme: theme, fontScale: 1,
                                                             contentWidth: 700, math: nil)
            let margin = try XCTUnwrap(marginBlocks.compactMap { marginMeasured.converted[$0.id] }
                .flatMap(signature).first { $0.hasPrefix(rule) })
            for (markdown, expected) in [("> iota\n>\n> ___\n>\n> kappa", ["iota", " ", rule, " ", "kappa"]),
                                         ("> zeta\n>    ***", ["zeta", rule]),
                                         ("> ***\n> after", [rule, "after"]),
                                         ("> [!NOTE]\n> nu\n>\n> * * *\n>\n> xi", ["nu", " ", rule, " ", "xi"]),
                                         ("> a\n> - - -", ["a", rule])] {
                let tag = "\(theme.isDark ? "dark" : "light") \(markdown.debugDescription)"
                let body = try measuredQuote(markdown, theme: theme).string
                XCTAssertEqual(lines(body), expected, tag)
                let row = try XCTUnwrap(expected.firstIndex(of: rule), tag)
                XCTAssertEqual(signature(body)[row], margin, tag)
                XCTAssertEqual(ruleStyle(body)?.lineBreakMode, .byClipping, tag)
            }
        }
        // The signature tells a rule from the quote's text: the text's colour
        // role is another one.
        let body = try measuredQuote("> iota\n>\n> ___", theme: dracula).string
        XCTAssertNotEqual(body.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor,
                          body.attribute(.foregroundColor, at: (body.string as NSString).range(of: rule).location,
                                         effectiveRange: nil) as? NSColor)
    }

    /// The item after a quoted rule is an item: each shown line of the
    /// body is ONE row of its list (`QuotedBodyLists`). An earlier
    /// build read a rule's row twice, so
    /// every line after a rule in a body with an item took the role of the
    /// line before it: `> - a⏎>   ***⏎> - c` drew "    - c", the item's
    /// paragraph text. GitHub: `<ul><li><p>a</p><hr></li><li><p>c</p></li></ul>`.
    /// The quoted-rule change alone and the release (no quoted rules)
    /// drew "• c". With a hard break in the item, in an alert, and with the
    /// rule at the margin.
    func testAnItemAfterAQuotedRuleIsAnItem() throws {
        let rule = Self.dashRule
        for head in ["", "> [!NOTE]\n"] {
            for (markdown, expected) in [
                (head + "> - a\n>   ***\n> - c", ["• a", rule, "• c"]),
                (head + "> - a  \n>   b\n>   ***\n> - c", ["• a\u{2028}b", rule, "• c"]),
                (head + "> - a\n> ***\n> - c\n> 1. d", ["• a", rule, "• c", "1. d"]),
            ] {
                let body = try quoteBody(markdown)
                XCTAssertEqual(lines(body).map { $0.trimmingCharacters(in: .whitespaces) }, expected,
                               markdown.debugDescription)
                let text = body.string as NSString
                let first = body.attribute(.paragraphStyle, at: 0, effectiveRange: nil) as? NSParagraphStyle
                let c = text.range(of: "• c")
                XCTAssertNotEqual(c.location, NSNotFound, markdown.debugDescription)
                guard c.location != NSNotFound else { continue }
                let style = body.attribute(.paragraphStyle, at: c.location, effectiveRange: nil) as? NSParagraphStyle
                XCTAssertEqual(style?.firstLineHeadIndent ?? -1, first?.firstLineHeadIndent ?? -2, accuracy: 0.01,
                               "\(markdown.debugDescription): c hangs as a does")
                XCTAssertEqual(style?.headIndent ?? -1, first?.headIndent ?? -2, accuracy: 0.01,
                               "\(markdown.debugDescription): c's text where a's is")
            }
        }
    }

    /// A rule an item of the body owns is the item's, as outside a quote:
    /// GitHub `> - eta⏎>   ***` → `<blockquote><ul><li>eta<hr></li></ul></blockquote>`;
    /// `> - eta⏎>⏎>   ---⏎>⏎> - theta` → the `<hr>` inside the first `<li>`;
    /// `> [!TIP]⏎> - an item in an alert⏎>   ___⏎> - another item` → inside
    /// the alert's first `<li>`. Drawn as the same list outside a quote
    /// draws it (`renderItemRule`): one indent unit in the characters, from
    /// the item's text x, one clipped line; the list goes on past it.
    func testARuleUnderAQuotedItemStartsAtTheItemsText() throws {
        let rule = "    " + Self.dashRule
        for (markdown, outside) in [("> - eta\n>   ***", "- eta\n  ***"),
                                    ("> - eta\n>\n>   ---\n>\n> - theta", "- eta\n\n  ---\n\n- theta"),
                                    ("> [!TIP]\n> - an item in an alert\n>   ___\n> - another item",
                                     "- an item in an alert\n  ___\n- another item")] {
            let tag = markdown.debugDescription
            let body = try quoteBody(markdown)
            let drawn = lines(body)
            XCTAssertEqual(drawn.filter { $0.contains("─") }, [rule], tag)
            XCTAssertFalse(drawn.contains { $0.contains("***") || $0.contains("___") || $0.contains("---") }, tag)
            let outsideRule = try shown(outside).flatMap(signature).filter { $0.hasPrefix(rule) }
            XCTAssertEqual(outsideRule.count, 1, "outside a quote, the item's rule: \(outside.debugDescription)")
            XCTAssertEqual(signature(body).filter { $0.hasPrefix(rule) }, outsideRule, tag)
            let style = try XCTUnwrap(ruleStyle(body), tag)
            let itemX = try XCTUnwrap(body.attribute(.paragraphStyle, at: 0, effectiveRange: nil) as? NSParagraphStyle).headIndent
            XCTAssertGreaterThan(itemX, 0, tag)
            XCTAssertEqual(style.headIndent, itemX, accuracy: 0.01, tag)
            XCTAssertEqual(style.lineBreakMode, .byClipping, tag)
        }
    }

    /// `> a⏎> ---` is a Setext heading on GitHub (`<blockquote><h2>a</h2></blockquote>`;
    /// under an item, `> - a⏎>   ---`, `<li><h2>a</h2></li>`), drawn since
    /// 1.17 (`HeadingsInQuotesTests`; until then the dashes stayed the text
    /// they were in 1.16, "a", then "---"), never a rule. Under an item line the
    /// underline counts from the item's text: left of it the item ends and
    /// the line is a rule at the body's margin — GitHub `> - a⏎> ---` →
    /// `<blockquote><ul><li>a</li></ul><hr></blockquote>`, and so after an
    /// ordered item, a lazy line of the item, in an alert (a Setext
    /// underline is never an item's lazy line). Not
    /// right under a line of text (after a blank line, a heading, at the
    /// body's start) the dashes are a rule.
    func testASetextUnderlineInAQuoteMakesAHeading() throws {
        for markdown in ["> a\n> ---", "> a\n> ------   ", "> [!NOTE]\n> a\n> ---", "> a  \n> ---"] {
            let body = try quoteBody(markdown)
            XCTAssertFalse(body.string.contains("─"), markdown.debugDescription)
            XCTAssertEqual(lines(body), ["a"], markdown.debugDescription)
        }
        // Inside the item (at its text or up to three columns past it): the
        // item's heading row.
        XCTAssertEqual(lines(try quoteBody("> - a\n>   ---")), ["• a"])
        XCTAssertEqual(lines(try quoteBody("> - a\n>     ---")), ["• a"])
        XCTAssertEqual(lines(try quoteBody("> 1. a\n>    ---")), ["1. a"])
        XCTAssertEqual(lines(try quoteBody("> [!TIP]\n> - a\n>   ---")), ["• a"])
        // Left of the item's text: the list ends, a rule at the body's margin.
        let margin = Self.dashRule
        for (markdown, shown) in [("> - a\n> ---", ["• a", margin]),
                                  ("> - a\n>  ---", ["• a", margin]),
                                  ("> 1. a\n> ---", ["1. a", margin]),
                                  ("> 1. a\n>   ---", ["1. a", margin]),
                                  ("> - a\n> b\n> ---", ["• a b", margin]),
                                  ("> [!NOTE]\n> - a\n> ---\n> after", ["• a", margin, "after"]),
                                  // Under a later paragraph of the item: the
                                  // item that paragraph is in decides (GitHub
                                  // `> - a⏎>⏎>   b⏎> ---` →
                                  // `<ul><li><p>a</p><p>b</p></li></ul><hr>`).
                                  ("> - a\n>\n>   b\n> ---", ["• a", " ", "    b", margin]),
                                  ("> - a\n>\n>   b\n> c\n> ---", ["• a", " ", "    b c", margin]),
                                  ("> 1. a\n>\n>    b\n>  ---", ["1. a", " ", "    b", margin]),
                                  ("> [!TIP]\n> - a\n>\n>   b\n> ---", ["• a", " ", "    b", margin])] {
            let body = try quoteBody(markdown)
            XCTAssertEqual(lines(body), shown, markdown.debugDescription)
            XCTAssertEqual(ruleStyle(body)?.headIndent ?? -1, 0, "at the body's margin: \(markdown.debugDescription)")
        }
        // …and at that item's text (or up to three columns past it) the
        // dashes underline it: the paragraph is the item's heading.
        XCTAssertEqual(lines(try quoteBody("> - a\n>\n>   b\n>   ---")), ["• a", " ", "    b"])
        XCTAssertEqual(lines(try quoteBody("> 1. a\n>\n>    b\n>      ---")), ["1. a", " ", "    b"])
        XCTAssertEqual(lines(try quoteBody("> - x\n>\n> a\n> ---")), ["• x", " ", "a"], "a paragraph after the list")
        // Under a nested item's later paragraph, at the outer item's text:
        // the outer item's rule.
        let nested = try quoteBody("> - a\n>   - b\n>\n>     c\n>   ---")
        XCTAssertEqual(lines(nested).last, "    " + margin)
        for markdown in ["> ---\n> a", "> # Title\n> ---", "> a\n>\n> ---"] {
            XCTAssertTrue(try quoteBody(markdown).string.contains(Self.dashRule), markdown.debugDescription)
        }
    }

    /// What deciding a later paragraph's underline costs (work, not the
    /// clock): since 1.17 a quote's or an alert's body decides its
    /// underlines in its join, with the items the join reads anyway
    /// (`joinSoftBreaksIndexed(headingLine:)`), so the item a paragraph is
    /// in is never read a second time for it (`ParagraphColumns`: once per
    /// body for a dashed line under a later paragraph until then) — a
    /// footnote's text, which draws no heading, still reads it there.
    func testAQuoteReadsItsParagraphsItemOnlyForADashedLineUnderText() {
        let saved = MarkdownRenderer.paragraphColumnBodiesReadForTesting
        defer { MarkdownRenderer.paragraphColumnBodiesReadForTesting = saved }
        let renderer = MarkdownRenderer(theme: theme)
        MarkdownRenderer.paragraphColumnBodiesReadForTesting = 0
        for body in ["- a\n- b\n\n  more\n\n***\n\ntext\n1. one\n\n---", "a\n---", "- a\n---", "- a\n  ---",
                     (1...200).map { "- item \($0)\n\n  para \($0)\n\n___" }.joined(separator: "\n\n")] {
            _ = renderer.renderQuotedBody(body)
        }
        XCTAssertEqual(MarkdownRenderer.paragraphColumnBodiesReadForTesting, 0)
        _ = renderer.renderQuotedBody("- a\n\n  b\n---\n\n- c\n\n  d\n---")
        XCTAssertEqual(MarkdownRenderer.paragraphColumnBodiesReadForTesting, 0, "a quote's body: in its join")
        _ = MarkdownRenderer.quotedBodyLines("- a\n\n  b\n---\n\n- c\n\n  d\n---", codeBlocks: false, definitions: .none)
        XCTAssertEqual(MarkdownRenderer.paragraphColumnBodiesReadForTesting, 1, "a footnote's text: once")
    }

    /// Which lines are rules is the body's reading's
    /// (`readingQuoteBody`): a rule shape four or more columns past its
    /// container is text, never a rule line here — past the body's margin
    /// (`> c⏎>     ***` is "c ***", GitHub `<p>c\n***</p>`), past a quoted
    /// item's text — and a lazy rule line after a quoted item is the item's
    /// text (`> - a⏎    ***`, GitHub `<li>a\n***</li>`). With its markers,
    /// two columns past the item's text, it is the item's rule.
    func testARuleShapeTheBodyReadsAsTextIsNoRule() throws {
        for (markdown, shown) in [("> c\n>     ***", ["c ***"]),
                                  ("> [!NOTE]\n> c\n>     ___", ["c ___"]),
                                  ("> - a\n>       ***", ["• a ***"]),
                                  ("> - a\n    ***", ["• a ***"]),
                                  ("> - a\n    - - -", ["• a - - -"])] {
            let body = try quoteBody(markdown)
            XCTAssertEqual(lines(body), shown, markdown.debugDescription)
            XCTAssertFalse(body.string.contains("─"), markdown.debugDescription)
        }
        XCTAssertEqual(lines(try quoteBody("> - a\n>     ***")), ["• a", "    " + Self.dashRule], "the item's rule")
    }

    /// The rule's height is layout: the measurer's height is the text
    /// view's for the shown string — at zoom 0.5, 1 and 3, in a column
    /// narrower than the rule (120 pt: one clipped line, never a second
    /// one), a narrow and a wide one, at the body's margin and under an
    /// item, in a quote and in an alert.
    func testAQuotedRuleIsMeasuredAsItIsLaidOut() throws {
        for markdown in ["> iota\n>\n> ___\n>\n> kappa", "> - eta\n>   ***\n> - theta", "> ***",
                         "> [!NOTE]\n> nu\n>\n> * * *\n>\n> xi", "> [!TIP]\n> - an item\n>   ___\n> - another item"] {
            for scale in [0.5, 1, 3] as [CGFloat] {
                for width in [120, 200, 600] as [CGFloat] {
                    let tag = "\(markdown.debugDescription) ×\(scale) @\(width)"
                    let quote = try measuredQuote(markdown, theme: theme, scale: scale, width: width)
                    let bodyWidth: CGFloat
                    switch quote.block.content {
                    case .blockquote(_, let level):
                        bodyWidth = BlockLayout.Quote.bodyWidth(contentWidth: width, level: level)
                        XCTAssertEqual(quote.height - 2 * BlockLayout.Quote.verticalPadding,
                                       try liveTextHeight(quote.string, width: bodyWidth), accuracy: 0.5, tag)
                    default:
                        bodyWidth = BlockLayout.Alert.bodyWidth(contentWidth: width)
                        XCTAssertEqual(BlockHeightMeasurer.exactHeight(text: quote.string, width: bodyWidth),
                                       try liveTextHeight(quote.string, width: bodyWidth), accuracy: 0.5, tag)
                    }
                    // One line: its first and last dash on one line fragment.
                    let storage = NSTextStorage(attributedString: quote.string)
                    let layout = NSLayoutManager()
                    let container = NSTextContainer(size: NSSize(width: bodyWidth, height: .greatestFiniteMagnitude))
                    container.lineFragmentPadding = 0
                    layout.addTextContainer(container)
                    storage.addLayoutManager(layout)
                    let dashes = (quote.string.string as NSString).range(of: Self.dashRule)
                    XCTAssertNotEqual(dashes.location, NSNotFound, tag)
                    XCTAssertEqual(layout.lineFragmentRect(forGlyphAt: layout.glyphIndexForCharacter(at: dashes.location),
                                                           effectiveRange: nil),
                                   layout.lineFragmentRect(forGlyphAt: layout.glyphIndexForCharacter(at: NSMaxRange(dashes) - 1),
                                                           effectiveRange: nil), tag)
                }
            }
        }
    }

    /// Copy, search, Contents and section copy read a quoted rule as they
    /// read the margin's: a selection across it copies the drawn rule — in
    /// plain text the 32 "─" a rule at the margin copies, never "___"; in
    /// RTF the same characters in the margin rule's font (copy drops every
    /// colour) — search finds the text around it and not the source's
    /// characters, Contents lists no heading for it and section copy copies
    /// the source as written.
    func testCopySearchAndSectionsReadAQuotedRuleAsTheMargins() throws {
        let markdown = "## Part\n\n> iota\n>\n> ___\n>\n> kappa\n\n> a\n> ---\n\n## Next\n\nend"
        let body = try quoteBody("> iota\n>\n> ___\n>\n> kappa")
        let output = DocumentCopyBuilder.build([.text(body)])
        XCTAssertEqual(output.plain.components(separatedBy: "\n").map { $0.trimmingCharacters(in: .whitespaces) },
                       ["iota", "", Self.dashRule, "", "kappa"])
        let margin = try shown("a\n\n---").map { DocumentCopyBuilder.build([.text($0)]).plain }
        XCTAssertTrue(margin.contains(Self.dashRule), "the margin's rule copies as the same line: \(margin)")
        func rtfFont(_ string: NSAttributedString) throws -> NSFont? {
            let output = DocumentCopyBuilder.build([.text(string)])
            let rtf = try XCTUnwrap(output.rtf.rtf(from: NSRange(location: 0, length: output.rtf.length),
                                                   documentAttributes: [:]))
            let back = try XCTUnwrap(NSAttributedString(rtf: rtf, documentAttributes: nil))
            let at = (back.string as NSString).range(of: Self.dashRule).location
            guard at != NSNotFound else { return nil }
            return back.attribute(.font, at: at, effectiveRange: nil) as? NSFont
        }
        let quotedFont = try XCTUnwrap(try rtfFont(body), "RTF keeps the rule's characters")
        let marginFont = try XCTUnwrap(try shown("a\n\n---").compactMap { try rtfFont($0) }.first)
        XCTAssertEqual(quotedFont.pointSize, marginFont.pointSize)
        XCTAssertEqual(quotedFont.fontDescriptor.symbolicTraits, marginFont.fontDescriptor.symbolicTraits)

        let blocks = parse(markdown)
        XCTAssertEqual(DocumentSearch.computeMatches(in: blocks, term: "___", theme: theme).matchBlockIds.count, 0)
        XCTAssertEqual(DocumentSearch.computeMatches(in: blocks, term: "kappa", theme: theme).matchBlockIds.count, 1)
        XCTAssertEqual(DocumentSearch.computeMatches(in: blocks, term: Self.dashRule, theme: theme).matchBlockIds.count, 1,
                       "as a rule at the margin is found")
        let contents = ToCEntry.entries(of: blocks)
        XCTAssertEqual(contents.map(\.title), ["Part", "a", "Next"], "`> a⏎> ---` is a heading since 1.17")
        XCTAssertEqual(SectionExtractor.extractSection(from: markdown, entry: contents[0], blocks: blocks),
                       "## Part\n\n> iota\n>\n> ___\n>\n> kappa\n\n> a\n> ---")
    }

    /// An exported PDF (the one-pass page generator) prints every quoted
    /// rule as the dash rule — at the body's margin, under an item, in an
    /// alert — and none of the source's characters, in the standard look
    /// and a dark theme; `> a⏎> ---` prints the heading it shows (1.17;
    /// until then its text, "a" and "---").
    @MainActor
    func testAnExportedPDFPrintsTheQuotedRules() async throws {
        let markdown = """
            > iota
            >
            > ___
            >
            > kappa

            > zeta
            >    ***

            > - eta
            >   ***

            > a
            > ---

            > [!NOTE]
            > nu
            >
            > * * *

            > - eta
            >
            >   ---
            >
            > - theta

            > [!TIP]
            > - an item in an alert
            >   ___
            > - another item
            """
        let dracula = MarkdownTheme.theme(named: ThemeName.dracula, colorScheme: .dark)
        for options in [ExportOptions.standard(), .documentTheme(dracula)] {
            let document = await PDFExportManager.prepare(documentText: markdown, options: options)
            let pdf = try XCTUnwrap(PDFDocument(data: try XCTUnwrap(PDFExportManager.generateMultiPagePDF(document))))
            let text = try XCTUnwrap(pdf.string)
            let lines = text.components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespaces) }
            XCTAssertEqual(lines.filter { $0 == Self.dashRule }.count, 6, text)
            for source in ["___", "***", "* * *"] {
                XCTAssertFalse(text.contains(source), source)
            }
            XCTAssertFalse(lines.contains("---"), "the Setext underline is its heading's")
        }
    }

    /// A footnote's text keeps its rule line as the text it was: only a
    /// quote's and an alert's body draws rules (`FootnoteDefinitionBody
    /// .shownLines` reads the same body lines).
    func testAFootnotesRuleLineStaysItsText() {
        XCTAssertEqual(FootnoteDefinitionBody.shownLines(of: "a\n\n___\n\nb", definitions: .none), [.text("a"), .text("___"), .text("b")])
    }

    /// Print draws the window's rule (`printedQuotedBody`): the margin
    /// rule's characters in its roles, at the body's margin and, under an
    /// item, hung at the item's text and never wrapped (the clipped style
    /// print reads, `PrintedText.Hanging.wraps`) — in a quote and an alert,
    /// in the standard look and a dark theme; never the source's characters.
    func testPrintDrawsAQuotedRuleAsTheWindowDoes() throws {
        let dracula = MarkdownTheme.theme(named: ThemeName.dracula, colorScheme: .dark)
        for theme in [MarkdownTheme.cached(for: .light), dracula] {
            let renderer = MarkdownRenderer(theme: theme)
            for markdown in ["> iota\n>\n> ___\n>\n> kappa", "> [!NOTE]\n> nu\n>\n> * * *\n>\n> xi",
                             "> - eta\n>   ***\n> - theta", "> [!TIP]\n> - an item\n>   ___\n> - another item"] {
                let tag = "\(theme.isDark ? "dark" : "light") \(markdown.debugDescription)"
                let block = try XCTUnwrap(MarkdownBlockParser(theme: theme).parse(markdown).first, tag)
                let content: String
                switch block.content {
                case .blockquote(let body, _), .alert(_, let body): content = body
                default: return XCTFail(tag)
                }
                let printed: [AttributedString] = renderer.printedQuotedBody(content).compactMap {
                    if case .text(let text) = $0 { return text }
                    return nil
                }
                let window = renderer.renderedQuotedBodyLines(content).compactMap { line -> AttributedString? in
                    if case .rule = line.line { return line.text }
                    return nil
                }
                XCTAssertEqual(window.count, 1, tag)
                let rule = try XCTUnwrap(printed.first { String($0.characters).contains(Self.dashRule) }, tag)
                XCTAssertEqual(rule, window.first, tag)
                XCTAssertFalse(printed.contains { ["___", "***", "* * *"].contains(where: String($0.characters).contains) }, tag)
                let color = rule.runs.first { String(rule[$0.range].characters).contains("─") }?[
                    AttributeScopes.SwiftUIAttributes.ForegroundColorAttribute.self]
                XCTAssertEqual(color, theme.secondaryTextColor, tag)
                if markdown.contains("- ") {
                    guard case .hanging(let hanging)? = PrintedText.pieces(of: rule)?.first else {
                        return XCTFail("hung at the item's text: \(tag)")
                    }
                    XCTAssertFalse(hanging.wraps, tag)
                }
            }
        }
    }
}

/// A quote's or an alert's body beside its page twin: the page's parse of
/// the same lines without their `> ` — what the quote draws, by the rule
/// that a quote draws what the page draws (1.17). Compared for the display
/// formulas and blocks of code, the kinds a body reads on its own
/// (`readingQuoteBody`, `formulaParagraphs`); text is drawn otherwise in a
/// quote (one line per joined paragraph, list markers as written).
enum QuoteBodyTwin {
    /// Shapes whose quote and page readings differ with no formula in the
    /// body, each a known difference outside the formula reading
    /// (1.17): a fence on a quoted item's marker line (`> - ```` `: the
    /// quote's text, the page's item and code), a quoted line one column in
    /// before a nested quote's marker (`>  > n`, queued), a Setext underline
    /// and a footnote definition each followed by an indented line, a table
    /// (the quote draws none), and an HTML line or a `<br>` line followed by
    /// an indented one (the page's paragraph goes on, the quote's code).
    static let unlike: Set<String> = ["> - ```", ">  > n", "> ===", "===", "> |---|", "> [^1]: fn", "> <div>",
                                      "> <br>"]

    /// The formulas and code of `content` as the quote draws them;
    /// `headings`: its headings (level and title) and lines of space (`<br>`
    /// lines standing alone: how many) too.
    static func quoteTokens(_ content: String, headings: Bool = false) -> [String] {
        MarkdownRenderer.quotedBodyLines(content, definitions: .none).compactMap { line in
            switch line {
            case .displayMath(let latex): return "math:" + latex
            case .code(let lines, _): return "code:" + lines.joined(separator: "/")
            case .heading(let level, let title, _) where headings: return "h\(level):" + title
            case .emptyLines(let count) where headings: return "empty:\(count)"
            default: return nil
            }
        }
    }

    /// The formulas and code of `content` as the page draws its lines (a
    /// line first: a body starting with `---` is no front matter there);
    /// `headings`: its headings and lines of space too (`EmptyLineAttribute`
    /// runs: one space per line).
    static func pageTokens(_ content: String, theme: MarkdownTheme, headings: Bool = false) -> [String] {
        MarkdownBlockParser(theme: theme).parse("\n" + content).flatMap { block -> [String] in
            switch block.content {
            case .mathBlock(let latex): return ["math:" + latex]
            case .codeBlock(let code, _): return ["code:" + code.components(separatedBy: "\n").joined(separator: "/")]
            case .heading(let level, let title, _) where headings: return ["h\(level):" + title]
            case .text(let text) where headings:
                return text.runs.filter { $0[EmptyLineAttribute.self] == true }.map { run in
                    "empty:\(text[run.range].characters.filter { $0 == " " }.count)"
                }
            default: return []
            }
        }
    }

    /// Whether every quote and alert of `markdown` draws its body's formulas
    /// and code (`headings`: and its headings and lines of space) as the
    /// page draws the body's lines.
    static func drawsAsThePage(_ markdown: String, theme: MarkdownTheme, headings: Bool = false) -> Bool {
        MarkdownBlockParser(theme: theme).parse(markdown).allSatisfy { block in
            switch block.content {
            case .blockquote(let content, _), .alert(_, let content):
                return quoteTokens(content, headings: headings) == pageTokens(content, theme: theme, headings: headings)
            default:
                return true
            }
        }
    }
}
