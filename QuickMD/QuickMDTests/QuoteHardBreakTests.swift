import XCTest
import AppKit
import SwiftUI

/// A hard break inside a quote or an alert ends the shown line, as it does
/// in a paragraph outside one (CommonMark; GitHub `<blockquote><p>a<br>b</p></blockquote>`):
/// two or more trailing spaces, or a trailing backslash. Until 1.17 the
/// spaces never reached the quote's body (the quote branch read its lines
/// trimmed, `markerLine`), so `> a␣␣⏎> b` showed "a b"; only the backslash
/// worked. The rule is the document's own (`joinSoftBreaksIndexed`,
/// `endsWithHardBreak`): the body keeps each line's trailing white space.
/// Since 1.17 a hard break is the `<br>` atom inside its paragraph, so these
/// pins describe its ROLE (`DrawnLines`: a new line of the same paragraph
/// at the text column) and compare it with its `<br>` twin.
final class QuoteHardBreakTests: XCTestCase {

    private let theme = MarkdownTheme.cached(for: .light)
    private lazy var renderer = MarkdownRenderer(theme: theme)

    private func parse(_ markdown: String) -> [MarkdownBlock] {
        MarkdownBlockParser(theme: theme).parse(markdown)
    }

    /// The body of every quote or alert of `markdown`, as the view, the
    /// measurer and search read it (`renderQuotedBody`).
    private func bodies(_ markdown: String) -> [String] {
        parse(markdown).compactMap { block in
            switch block.content {
            case .blockquote(let content, _), .alert(_, let content):
                return String(renderer.renderQuotedBody(content).characters)
            default:
                return nil
            }
        }
    }

    /// The quote or alert body of `markdown` (the first one).
    private func content(_ markdown: String) throws -> String {
        for block in parse(markdown) {
            switch block.content {
            case .blockquote(let content, _), .alert(_, let content): return content
            default: continue
            }
        }
        throw XCTSkip("no quote in \(markdown.debugDescription)")
    }

    private static let breaks = ["  ", "   ", "\\"]

    /// The quote's or alert's body of `markdown` (the first one) as shown.
    private func shownBody(_ markdown: String) throws -> AttributedString {
        renderer.renderQuotedBody(try content(markdown))
    }

    /// The role of the break in the first quote of `markdown`: `texts` drawn
    /// as lines of one paragraph, at `column` (the first line's x when nil),
    /// and the body exactly as its `<br>` twin's (`twin`).
    private func assertBreaks(_ markdown: String, _ texts: [String], twin: String, itemText: String? = nil,
                              file: StaticString = #filePath, line: UInt = #line) throws {
        let shown = try shownBody(markdown)
        let column = try itemText.map { try XCTUnwrap(DrawnLines.x(of: $0, in: shown), file: file, line: line) }
        DrawnLines.assertBreaks(DrawnLines.of(shown), texts, column: column, markdown.debugDescription,
                                file: file, line: line)
        XCTAssertEqual(shown, try shownBody(twin), "the `<br>` twin: \(markdown.debugDescription)", file: file, line: line)
    }

    /// The lines print draws for the body of the quote or alert of
    /// `markdown`: each of its printed lines (`printedQuotedBody`, which both
    /// print views iterate) drawn as `PrintableMath.text` draws a line
    /// without formulas — SwiftUI `Text` of `printedLines` — counted as
    /// bands of ink.
    @MainActor
    private func printedLines(_ markdown: String) throws -> Int {
        var total = 0
        for line in renderer.printedQuotedBody(try content(markdown)) {
            guard case .text(let text) = line else { continue }
            let view = Text(MarkdownRenderer.printedLines(text)).foregroundColor(.black).fixedSize()
            let image = try XCTUnwrap(ImageRenderer(content: view).cgImage)
            let width = image.width, height = image.height
            var pixels = [UInt8](repeating: 0, count: width * height * 4)
            let context = try XCTUnwrap(CGContext(data: &pixels, width: width, height: height, bitsPerComponent: 8,
                                                  bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            var previous = false
            for y in 0..<height {
                let ink = (0..<width).contains { pixels[(y * width + $0) * 4 + 3] > 0 }
                if ink, !previous { total += 1 }
                previous = ink
            }
        }
        return total
    }

    /// In a quote, a nested quote, an alert, a quote under a list item, and
    /// after a lazy line, by two (or more) spaces or a backslash.
    func testAHardBreakEndsTheLineInEveryKindOfQuote() throws {
        for hard in Self.breaks {
            // <blockquote><p>a<br>b</p></blockquote>
            try assertBreaks("> a\(hard)\n> b", ["a", "b"], twin: "> a<br>b")
            try assertBreaks("> a\(hard)\n> b\(hard)\n> c", ["a", "b", "c"], twin: "> a<br>b<br>c")
            // <blockquote><blockquote><p>a<br>b</p></blockquote></blockquote>
            try assertBreaks("> > a\(hard)\n> > b", ["a", "b"], twin: "> > a<br>b")
            // A lazy line, with fewer markers or none: more of the paragraph,
            // its own break kept (`<blockquote><blockquote><p>a b<br>c</p>…`,
            // `<blockquote><p>a<br>b<br>c</p></blockquote>`).
            try assertBreaks("> > a\(hard)\n> b", ["a", "b"], twin: "> > a<br>b")
            try assertBreaks("> > a\n> b\(hard)\n> > c", ["a b", "c"], twin: "> > a b<br>c")
            try assertBreaks("> a\(hard)\nb", ["a", "b"], twin: "> a<br>b")
            try assertBreaks("> a\(hard)\nb\(hard)\n> c", ["a", "b", "c"], twin: "> a<br>b<br>c")
            // <div class="markdown-alert markdown-alert-note">…<p>a<br>b</p></div>
            try assertBreaks("> [!NOTE]\n> a\(hard)\n> b", ["a", "b"], twin: "> [!NOTE]\n> a<br>b")
            // <ul><li><p>item</p><blockquote><p>a<br>b</p></blockquote></li></ul>
            try assertBreaks("- item\n\n  > a\(hard)\n  > b", ["a", "b"], twin: "- item\n\n  > a<br>b")
            // <blockquote><ul><li>a<br>next</li></ul></blockquote>: the item's
            // next line, at the item's text as outside a quote.
            try assertBreaks("> - a\(hard)\n> next", ["• a", "next"], twin: "> - a<br>next", itemText: "a")
        }
    }

    /// The line after the break inside a list item in a quote is the item's
    /// text, at the item's text x — as outside a quote (`- a␣␣⏎next`).
    func testAHardBreakInsideAnItemInAQuoteHangsAtTheItemsText() throws {
        for hard in Self.breaks {
            let blocks = parse("> - a\(hard)\n> next\n\n- a\(hard)\nnext")
            let measured = BlockHeightMeasurer.measure(blocks: blocks, theme: theme, fontScale: 1, contentWidth: 700,
                                                       math: nil)
            let quote = try XCTUnwrap(measured.converted[blocks[0].id])
            let list = try XCTUnwrap(measured.converted[blocks[1].id])
            func indents(_ string: NSAttributedString) -> [String] {
                let text = string.string as NSString
                var result: [String] = []
                text.enumerateSubstrings(in: NSRange(location: 0, length: text.length), options: .byParagraphs) {
                    _, range, _, _ in
                    guard range.length > 0 else { return }
                    let style = string.attribute(.paragraphStyle, at: range.location, effectiveRange: nil)
                        as? NSParagraphStyle
                    result.append("\(text.substring(with: range)) \(style?.firstLineHeadIndent ?? -1)/\(style?.headIndent ?? -1)")
                }
                return result
            }
            XCTAssertEqual(DrawnLines.of(quote).map(\.text), ["• a", "next"], hard.debugDescription)
            XCTAssertEqual(indents(quote), indents(list), hard.debugDescription)
        }
    }

    /// Search, copy and print read the break too: search finds a phrase
    /// across it as across a `<br>` (the break is one space for a
    /// query with one), a copy of the quote has the line break, print draws
    /// two lines — in a quote and in an alert, as their `<br>` twins.
    @MainActor
    func testSearchCopyAndPrintCarryTheBreak() throws {
        for hard in Self.breaks {
            let markdown = "> a\(hard)\n> b"
            let blocks = parse(markdown)
            XCTAssertEqual(DocumentSearch.computeMatches(in: blocks, term: "a b").matchBlockIds.count, 1,
                           hard.debugDescription)
            XCTAssertEqual(DocumentSearch.computeMatches(in: blocks, term: "b").matchBlockIds.count, 1,
                           hard.debugDescription)
            let measured = BlockHeightMeasurer.measure(blocks: blocks, theme: theme, fontScale: 1, contentWidth: 600,
                                                       math: nil)
            let all = try XCTUnwrap(DocumentSelection.selectAll(rowCount: blocks.count,
                                                                lengths: { measured.converted[blocks[$0].id]?.length ?? 0 }))
            let parts = SelectionRows.parts(of: all, blocks: blocks, text: { measured.converted[$0.id] },
                                            table: { _ in nil })
            XCTAssertEqual(DocumentCopyBuilder.build(parts: parts).plain, "a\nb", hard.debugDescription)
            for (quote, twin) in [(markdown, "> a<br>b"), ("> [!NOTE]\n" + markdown, "> [!NOTE]\n> a<br>b")] {
                XCTAssertEqual(try printedLines(quote), 2, quote.debugDescription)
                XCTAssertEqual(try printedLines(twin), 2, twin)
            }
        }
    }

    /// The row of a quote or an alert with a hard break is its `<br>`
    /// twin's row (one atom), at three widths and three zooms — a
    /// quote, a nested quote, an alert, an item in a quote, the two-space
    /// and the backslash form — and draws the twin's lines.
    func testAHardBrokenQuotesRowIsItsBreakTagTwins() throws {
        let wrap = "long enough to wrap at the narrowest width under test, twice at least"
        for hard in Self.breaks {
            for (markdown, twin) in [("> A quote \(wrap)\(hard)\n> next", "> A quote \(wrap)<br>next"),
                                     ("> > Nested\(hard)\n> > next", "> > Nested<br>next"),
                                     ("> [!TIP]\n> An alert \(wrap)\(hard)\n> next", "> [!TIP]\n> An alert \(wrap)<br>next"),
                                     ("> - an item \(wrap)\(hard)\n>   next", "> - an item \(wrap)<br>next")] {
                for zoom in [CGFloat(1), 1.5, 2] {
                    let blocks = MarkdownBlockParser(theme: theme, fontScale: zoom).parse(markdown)
                    let twins = MarkdownBlockParser(theme: theme, fontScale: zoom).parse(twin)
                    for width in [CGFloat(300), 520, 800] {
                        func rows(_ blocks: [MarkdownBlock]) -> [CGFloat] {
                            BlockHeightMeasurer.measure(blocks: blocks, theme: theme, fontScale: zoom,
                                                        contentWidth: width, math: nil).table.heights
                        }
                        XCTAssertEqual(rows(blocks), rows(twins), "\(markdown.debugDescription) ×\(zoom) @\(Int(width))")
                    }
                }
                XCTAssertEqual(DrawnLines.of(try shownBody(markdown)).map(\.text),
                               DrawnLines.of(try shownBody(twin)).map(\.text), markdown.debugDescription)
            }
        }
    }

    /// What is no hard break stays a soft one: a single trailing space, a
    /// trailing tab, an even run of backslashes (escaped ones), a break at
    /// the body's end. And trailing white space changes nothing else a
    /// quote line decides: an alert's marker, a fence's closing line, a
    /// blank quote line (stored empty, as before: only text gets its
    /// trailing white space back).
    func testWhatIsNoHardBreakStaysAsItWas() throws {
        XCTAssertEqual(try content("> a\n>   \n> b"), "a\n\nb")
        XCTAssertEqual(bodies("> a \n> b"), ["a b"])
        XCTAssertEqual(bodies("> a\t\n> b"), ["a b"])
        XCTAssertEqual(bodies("> a\\\\\n> b"), ["a\\ b"])
        XCTAssertEqual(bodies("> a  \n\nafter"), ["a"])
        XCTAssertEqual(bodies("> [!NOTE]  \n> body"), ["body"])
        guard case .alert = parse("> [!NOTE]  \n> body").first?.content else { return XCTFail("alert") }
        let fenced = bodies("> ```\n> - x\n> ```  \n> - y")
        XCTAssertEqual(fenced.count, 1)
        XCTAssertTrue(fenced[0].contains("- x") && fenced[0].hasSuffix("• y"), "\(fenced)")
        XCTAssertEqual(bodies("> a\n>   \n> b"), ["a\n \nb"])
    }

    /// A backslash followed by white space that is no hard break is the
    /// text the document's own lines make of it: the trim used to leave a
    /// line-ending backslash, a backslash break (1.16 too), so `> a\␣⏎> b`
    /// and `> a\⇥⏎> b` drew two lines where the same lines outside a quote
    /// and GitHub draw "a\ b", and `> a\␣` before a nested quote lost its
    /// backslash. Such a line keeps one space after the backslash; two
    /// spaces still break as outside. A fence's lines read as before.
    func testABackslashBeforeWhiteSpaceReadsAsOutsideAQuote() throws {
        func outsideText(_ markdown: String) throws -> String {
            guard case .text(let text) = try XCTUnwrap(parse(markdown).first).content else {
                throw XCTSkip("no text in \(markdown.debugDescription)")
            }
            var shown = String(text.characters)
            while shown.hasSuffix("\n") { shown.removeLast() }
            return shown
        }
        for (quote, outside) in [("> a\\ \n> b", "a\\ \nb"), ("> a\\\t\n> b", "a\\\t\nb"),
                                 ("> a\\  \n> b", "a\\  \nb"), ("> a\\ \n> > b", "a\\ \n> b"),
                                 ("> [!NOTE]\n> a\\ \n> b", "a\\ \nb"), ("> - a\\ \n> b", "- a\\ \nb"),
                                 ("> a\\\\ \n> b", "a\\\\ \nb")] {
            XCTAssertEqual(bodies(quote).first, try outsideText(outside), quote.debugDescription)
        }
        XCTAssertEqual(bodies("> a\\ \n> b"), ["a\\ b"])
        XCTAssertEqual(bodies("> a\\ \n> > b"), ["a\\", "b"])
        // A fence's code line is code (1.17, the quote's code block): as
        // written, its backslash and the space after it kept, no break
        // (earlier a code span over the joined line;
        // the code box read the line trimmed, "a\\").
        XCTAssertEqual(bodies("> ```\n> a\\ \n> ```"), ["a\\ "])
    }

    /// A Setext heading in a quote (1.17; until then `> Title⏎> ===` was
    /// the text "Title ===", `HeadingsInQuotesTests`): the line over a line
    /// shaped like an underline (`SetextUnderline`) gets no trailing white
    /// space back, and two spaces there are no break — the heading is
    /// "Title" with `===`, `--`, `=`, a three-dash rule and an indented
    /// `==` alike (CommonMark: `<h1>Title</h1>`).
    func testTheLineOverAnUnderlineGetsNothingBack() throws {
        for markdown in ["> Title  \n> ===", "> Title\n> ===", "> Title  \n> --", "> Title  \n> =", "> Title  \n> ---",
                         "> Title   \n>   ==  "] {
            XCTAssertEqual(bodies(markdown), ["Title"], markdown.debugDescription)
            guard case .heading(_, "Title", _)? = MarkdownRenderer.quotedBodyLines(try content(markdown), definitions: .none).first else {
                return XCTFail("\(markdown.debugDescription): a heading")
            }
        }
        XCTAssertEqual(try content("> Title  \n> ==="), "Title\n===")
    }

    /// Each quote's and alert's body is built once (every group
    /// built an alert's body as well as a quote's, so a body full of hard
    /// breaks ran the soft-break join twice as often): a document of quotes,
    /// alerts and a nested quote, every one with a hard break, builds exactly
    /// one body per block drawn (a work counter, never the clock).
    func testEachQuoteBodyIsBuiltOnce() {
        #if DEBUG
        let quotes = (0..<20).map { "> quote \($0)  \n> more" }
        let alerts = (0..<10).map { "> [!NOTE]\n> alert \($0)  \n> more" }
        let markdown = (quotes + alerts + ["> outer\n> > inner  \n> > more"]).joined(separator: "\n\n")
        let before = MarkdownBlockParser.quoteBodiesBuiltForTesting
        let blocks = parse(markdown)
        let built = MarkdownBlockParser.quoteBodiesBuiltForTesting - before
        let drawn = blocks.filter { block in
            switch block.content {
            case .blockquote, .alert: return true
            default: return false
            }
        }.count
        XCTAssertEqual(drawn, 32)
        XCTAssertEqual(built, drawn)
        #endif
    }

    /// The trailing white space is kept only where it makes a hard break —
    /// a text line the soft-break join then ends (`joinSoftBreaksIndexed`
    /// decides, compared with the line read trimmed) — and the body is
    /// otherwise the one read trimmed, as before the fix: never on a
    /// heading line, a rule line, the last line of a paragraph or the body,
    /// a line before an item that starts its own line anyway, nor on a
    /// fence's opening and closing lines, read trimmed as they were. A
    /// fence's code line is code since 1.17 (the quote's code block): as
    /// written, `> ```swift␣␣⏎> let a = 1␣␣⏎> ```` draws the line
    /// "let a = 1␣␣" (until then one code span, "swift let a = 1 ").
    /// So no shown line ends in white space it did not end in before (a
    /// blank line is drawn as one space). A rule line is drawn as the dash
    /// rule since 1.17 (`QuoteListTests.testARuleInAQuoteIsDrawnAsARule`),
    /// a heading line as its title (`HeadingsInQuotesTests`).
    func testTrailingWhiteSpaceStaysOnlyWhereItBreaksALine() throws {
        let rule = String(repeating: "─", count: 32)
        let cases: [(markdown: String, stored: String, shown: String)] = [
            ("> # h  \n> text", "# h\ntext", "h\ntext"),
            ("> ---  \n> text", "---\ntext", rule + "\ntext"),
            ("> ***   \n> text", "***\ntext", rule + "\ntext"),
            ("> [!NOTE]\n> # h  \n> text", "# h\ntext", "h\ntext"),
            ("> > ---  \n> > text", "---\ntext", rule + "\ntext"),
            ("> # h  ", "# h", "h"),
            ("> text  \n>\n> more", "text\n\nmore", "text\n \nmore"),
            ("> text  \n> - item", "text\n- item", "text\n• item"),
            // The break shown as its `<br>` twin shows it.
            ("> a  \n> b", "a  \nb", bodies("> a<br>b")[0]),
            // A code line is code: as written (its fence lines trimmed).
            ("> ```swift  \n> let a = 1  \n> ```", "```swift\nlet a = 1  \n```", "let a = 1  "),
        ]
        for (markdown, stored, shown) in cases {
            XCTAssertEqual(try content(markdown), stored, markdown.debugDescription)
            XCTAssertEqual(bodies(markdown), [shown], markdown.debugDescription)
        }
        for (markdown, _, shown) in cases where !markdown.contains("```") {
            for line in shown.components(separatedBy: "\n") where line != " " {
                XCTAssertFalse(line.hasSuffix(" ") || line.hasSuffix("\t"), "\(markdown.debugDescription): \(line.debugDescription)")
            }
        }
    }

    // MARK: - Beside a quote's code block and rule (1.17)
    //
    // A quote's fenced block is its code box and a thematic break in it a
    // rule (both 1.17, the quote branches); a hard break is one drawn break
    // (1.17). Where they meet. Each test says what the hard-break change
    // alone and the quote change alone drew.

    /// The hard break forms and the `<br>` tag.
    private static let breaksAndTag = breaks + ["<br>"]

    /// The characters each code box of `markdown`'s first quote or alert
    /// holds, as its view shows them.
    private func codeBoxes(_ markdown: String) throws -> [String] {
        let shown = DrawnLines.viewString(try shownBody(markdown))
        let characters = shown.string as NSString
        var boxes: [String] = []
        shown.enumerateAttribute(.quotedCode, in: NSRange(location: 0, length: shown.length)) { value, range, _ in
            guard value != nil else { return }
            var text = characters.substring(with: range)
            if text.hasSuffix("\n") { text.removeLast() }
            boxes.append(text)
        }
        return boxes
    }

    /// The drawn lines of `markdown`'s first quote or alert.
    private func drawn(_ markdown: String) throws -> [DrawnLines.Line] {
        DrawnLines.of(try shownBody(markdown))
    }

    /// The string the view of `markdown`'s first quote or alert shows, as
    /// the measurer converts it (what selection copies and search reads).
    private func converted(_ markdown: String) throws -> NSAttributedString {
        let blocks = parse(markdown)
        let measured = BlockHeightMeasurer.measure(blocks: blocks, theme: theme, fontScale: 1, contentWidth: 700,
                                                   math: nil)
        let quote = try XCTUnwrap(blocks.first { block in
            switch block.content {
            case .blockquote, .alert: return true
            default: return false
            }
        })
        return try XCTUnwrap(measured.converted[quote.id])
    }

    /// The dash rule a document draws for a thematic break.
    private static let dashRule = String(repeating: "─", count: 32)

    /// A hard break on the line right before a quote's fenced block draws
    /// nothing: the block starts a line of its own (CommonMark: a fence
    /// interrupts a paragraph, so that line is the paragraph's LAST, where
    /// no break is drawn — GitHub
    /// `<p>intro⏎a</p><pre><code class="language-js">x</code></pre>`). The paragraph
    /// before the box, then the box with its code alone; the twin without
    /// a break draws the same. In a quote, an alert, and a list item of the
    /// quote (its box at the item's text).
    /// Release alone: the fence was the paragraph's text, so the break was
    /// drawn and a code span "js x" stood on the line after it. Branch
    /// alone: as now. The backslash form shows "intro a\\": a backslash at a
    /// paragraph's end is text (CommonMark, GitHub; fix/parser-small gave it
    /// back — dropped there since 1.16).
    func testAHardBreakRightBeforeAQuotesFenceDrawsNothing() throws {
        for head in ["", "> [!NOTE]\n"] {
            for hard in Self.breaksAndTag {
                let markdown = head + "> intro\n> a\(hard)\n> ```js\n> x\n> ```"
                XCTAssertEqual(try codeBoxes(markdown), ["x"], markdown.debugDescription)
                let last = hard == "\\" ? "a\\" : "a"
                XCTAssertEqual(try drawn(markdown).map(\.text), ["intro " + last, "x"], markdown.debugDescription)
                XCTAssertEqual(try drawn(markdown), try drawn(head + "> intro\n> \(last)\n> ```js\n> x\n> ```"),
                               "\(markdown.debugDescription): as without the break")
                let item = head + "> - a\(hard)\n>   ```\n>   x\n>   ```"
                XCTAssertEqual(try codeBoxes(item), ["x"], item.debugDescription)
                XCTAssertEqual(try drawn(item), try drawn(head + "> - \(last)\n>   ```\n>   x\n>   ```"),
                               "\(item.debugDescription): as without the break")
                XCTAssertEqual(try drawn(item).map(\.text), ["• " + last, "x"], item.debugDescription)
            }
        }
    }

    /// A hard break on the first line after a quote's closing fence is the
    /// break of the paragraph that starts there: "b" and "c" are one
    /// paragraph, two drawn lines, as their `<br>` twin. Under a list item
    /// of the quote, at the item's text. The closing line's own trailing
    /// spaces keep it a closing line; a backslash after it makes it no
    /// closing line (CommonMark: only spaces and tabs may follow one), so
    /// the block runs to the body's end, the backslash its code.
    /// Release alone: "x b" then "c" — the closing fence's line and "b"
    /// joined into one code span. The quote change alone: "x", "b", "c" each a
    /// paragraph of its own (the break was a joined line before the hard-break change).
    func testAHardBreakRightAfterAQuotesFenceBreaksTheParagraphAfterIt() throws {
        for head in ["", "> [!NOTE]\n"] {
            for hard in Self.breaks {
                let markdown = head + "> ```\n> x\n> ```\n> b\(hard)\n> c"
                XCTAssertEqual(try codeBoxes(markdown), ["x"], markdown.debugDescription)
                let lines = try drawn(markdown)
                XCTAssertEqual(lines.first?.text, "x", markdown.debugDescription)
                DrawnLines.assertBreaks(Array(lines.dropFirst()), ["b", "c"], markdown.debugDescription)
                let twin = head + "> ```\n> x\n> ```\n> b<br>c"
                XCTAssertEqual(String(try shownBody(markdown).characters), String(try shownBody(twin).characters),
                               "\(markdown.debugDescription): the `<br>` twin")
                XCTAssertEqual(lines, try drawn(twin), "\(markdown.debugDescription): the `<br>` twin")

                let item = head + "> - a\n>   ```\n>   x\n>   ```\n>   b\(hard)\n>   c"
                let shown = try shownBody(item)
                let itemLines = DrawnLines.of(shown)
                XCTAssertEqual(itemLines.prefix(2).map(\.text), ["• a", "x"], item.debugDescription)
                let column = try XCTUnwrap(DrawnLines.x(of: "a", in: shown))
                DrawnLines.assertBreaks(Array(itemLines.dropFirst(2)), ["b", "c"], column: column, item.debugDescription)
                XCTAssertEqual(itemLines.last.map(\.x) ?? -1, column, accuracy: 0.01, "\(item.debugDescription): at the item's text")
            }
            let spaced = head + "> ```  \n> x\n> ```  \n> c"
            XCTAssertEqual(try codeBoxes(spaced), ["x"], spaced.debugDescription)
            XCTAssertEqual(try drawn(spaced).map(\.text), ["x", "c"], spaced.debugDescription)
            XCTAssertEqual(try codeBoxes(head + "> ```\n> x\n> ```\\\n> c"), ["x\n```\\\nc"])
        }
    }

    /// Inside a quote's code box a line ending in two spaces or a
    /// backslash, or holding a `<br>`, is code: verbatim — no break drawn,
    /// nothing taken off (its trailing spaces and tab, its backslashes, its
    /// tags), as a code block outside a quote shows it and as GitHub does.
    /// The lines around the box are the quote's text. In a quote, an alert
    /// and under a list item of the quote (the fence's indent taken off);
    /// a selection over the quote copies the code as written.
    /// Release alone: one code span "md a b c<br>d e<br> …" (the lines
    /// joined, their breaks and spaces read as text). Branch alone: the
    /// lines with their trailing white space removed ("a", "  g").
    func testAQuotesCodeKeepsItsBreaksAsWritten() throws {
        let code = ["a  ", "b\\", "c<br>d", "e<br>", "<br>", "f\\\\", "  g  ", "h\t"]
        for head in ["", "> [!WARNING]\n"] {
            let markdown = head + "> before  \n> ```md\n" + code.map { "> " + $0 }.joined(separator: "\n")
                + "\n> ```\n> after"
            XCTAssertEqual(try codeBoxes(markdown), [code.joined(separator: "\n")], markdown.debugDescription)
            XCTAssertFalse(String(try shownBody(markdown).characters).contains(MarkdownRenderer.lineBreak),
                           "\(markdown.debugDescription): no break drawn")
            XCTAssertEqual(DocumentCopyBuilder.build([.text(try converted(markdown))]).plain,
                           (["before"] + code + ["after"]).joined(separator: "\n"), markdown.debugDescription)
        }
        let item = "> - item\n>   ```\n" + code.map { ">   " + $0 }.joined(separator: "\n") + "\n>   ```"
        XCTAssertEqual(try codeBoxes(item), [code.joined(separator: "\n")], item.debugDescription)
    }

    /// A fence that never closes runs to the body's end (CommonMark), and
    /// its last line is code as much as the others: kept as written —
    /// trailing spaces, a tab, a blank line after it — so the box shows
    /// what the same fence closed shows, as an unclosed fence outside a
    /// quote keeps "x␣␣" (the reference, checked first). In a quote, an
    /// alert and under a list item of the quote; a selection copies it as
    /// written. Release alone: the fence was the quote's text. Branch alone
    /// and until this fix: the body's end trim took the last line's white
    /// space (`> ```⏎> x␣␣` showed "x").
    func testAnUnclosedQuotedFenceKeepsItsLastLineAsWritten() throws {
        for ending in ["  ", "\t", " \t "] {
            guard case .codeBlock(let code, _)? = parse("```\nx" + ending).first?.content else {
                return XCTFail("an unclosed fence at the top level is a code block")
            }
            XCTAssertEqual(code, "x" + ending, "the top-level reference")
        }
        for (head, indent) in [("", ""), ("> [!TIP]\n", ""), ("> - item\n", "  ")] {
            for code in [["x  "], ["x\t"], ["a  ", "x \t "], ["a", "x  ", ""]] {
                let opening = "> " + indent + "```"
                let lines = code.map { "> " + indent + $0 }
                let unclosed = head + ([opening] + lines).joined(separator: "\n")
                let closed = head + ([opening] + lines + [opening]).joined(separator: "\n")
                let context = unclosed.debugDescription
                XCTAssertEqual(try codeBoxes(closed), [MarkdownRenderer.quotedCodeLines(code).joined(separator: "\n")],
                               closed.debugDescription)
                XCTAssertEqual(try codeBoxes(unclosed), try codeBoxes(closed), "\(context): as the fence closed")
                if code.last?.isEmpty == false {
                    XCTAssertTrue(DocumentCopyBuilder.build([.text(try converted(unclosed))]).plain
                        .hasSuffix(code.joined(separator: "\n")), "\(context): copied as written")
                }
            }
        }
        // A body without a fence still loses its last line's white space.
        XCTAssertEqual(try content("> a  "), "a")
        XCTAssertEqual(try content("> ```\n> x\n> ```  "), "```\nx\n```")
    }

    /// A code line of white space only is code as written, as in a fence
    /// outside a quote (the reference, read first): after the quote's
    /// marker and its one optional space, a tab right after `>` giving that
    /// space (CommonMark: `>⇥` leaves two columns), in a quote, an alert
    /// and a quoted item (whose fence's indent comes off, as at the top
    /// level); the end of a deeper `>` line in the fence too; a copy keeps
    /// it between code lines (a selection's trailing blank lines are
    /// trimmed wherever they stand, `DocumentCopyBuilder`). With the
    /// hard-break change alone the fence was the quote's text. Until this fix: the line
    /// arrived empty (`> ```⏎> a⏎>␣␣␣⏎> ```` gave "a", ""), so a copy lost
    /// its white space, and `> > a␣␣` lost its end ("> a").
    func testAQuotedCodeLineOfWhiteSpaceKeepsIt() throws {
        // (the quoted line after `>`, the same line in a fence outside a quote)
        let cases: [(quoted: String, topLevel: String)] = [
            (">    ", "   "), ("> \t", "\t"), (">  \t ", " \t "), (">\t", "  "), (">  ", " "),
            ("> > a  ", "> a  "), ("> >   ", ">   "),
        ]
        func topLevelCode(_ markdown: String) throws -> String {
            guard case .codeBlock(let code, _)? = parse(markdown).first(where: {
                if case .codeBlock = $0.content { return true }
                return false
            })?.content else { throw XCTSkip("no code block in \(markdown.debugDescription)") }
            return code
        }
        for (quoted, topLevel) in cases {
            // Between two lines of code: a copy trims a selection's trailing
            // blank lines, wherever they are.
            let reference = try topLevelCode("```\na\n\(topLevel)\nb\n```")
            XCTAssertEqual(reference, "a\n" + topLevel + "\nb", "the top-level reference")
            for head in ["", "> [!NOTE]\n"] {
                let markdown = head + "> ```\n> a\n\(quoted)\n> b\n> ```"
                XCTAssertEqual(try codeBoxes(markdown), [reference], markdown.debugDescription)
                let plain = DocumentCopyBuilder.build([.text(try converted(markdown))]).plain
                XCTAssertTrue(plain.contains(reference),
                              "\(markdown.debugDescription): copied as written, \(plain.debugDescription)")
            }
            // Under a quoted item: the item's two columns before the line.
            guard quoted.hasPrefix("> ") else { continue }
            let item = "> - i\n>   ```\n>   a\n>   " + quoted.dropFirst(2) + "\n>   b\n>   ```"
            XCTAssertEqual(try codeBoxes(item), [try topLevelCode("- i\n  ```\n  a\n  " + topLevel + "\n  b\n  ```")],
                           item.debugDescription)
        }
        // An EMPTY last line is drawn as one space (`quotedCodeLines`): no
        // code, copied empty, as before.
        XCTAssertEqual(DocumentCopyBuilder.build([.text(try converted("> ```\n> a\n>\n> ```\n> after"))]).plain,
                       "a\n\nafter")
    }

    /// A thematic break right after a line ending in a hard break is the
    /// quote's rule on a line of its own; the break draws nothing (a rule
    /// is no paragraph line). Every rule form but a dashed one (`---`
    /// under text is a Setext underline: its own test), spaced ones too.
    /// Under a list item of the quote the rule starts at the item's text;
    /// left of it at the body's margin (the item is over). A hard break on
    /// the line right after a rule breaks the paragraph there.
    /// Release alone: the rule's characters ("***", "- - -") as text on
    /// their own line. Branch alone: as now, a rule.
    func testAQuotedRuleAfterAHardBreakStartsItsOwnLine() throws {
        for head in ["", "> [!NOTE]\n"] {
            for hard in Self.breaksAndTag {
                for dashes in ["***", "* * *", "- - -", "_ _ _", "___", " ***  "] {
                    let markdown = head + "> a\(hard)\n> \(dashes)"
                    let lines = MarkdownRenderer.quotedBodyLines(try content(markdown), definitions: .none)
                    XCTAssertEqual(lines.count, 2, markdown.debugDescription)
                    guard case .rule? = lines.last else { return XCTFail("\(markdown.debugDescription): a rule") }
                    // A backslash before the rule is the paragraph's last
                    // character: text (CommonMark).
                    XCTAssertEqual(try drawn(markdown).map(\.text), [hard == "\\" ? "a\\" : "a", Self.dashRule],
                                   markdown.debugDescription)
                }
                let owned = try shownBody(head + "> - a\(hard)\n>   ***")
                let item = hard == "\\" ? "• a\\" : "• a"
                XCTAssertEqual(DrawnLines.of(owned).map(\.text), [item, Self.dashRule], hard.debugDescription)
                XCTAssertEqual(try XCTUnwrap(DrawnLines.x(of: "─", in: owned)),
                               try XCTUnwrap(DrawnLines.x(of: "a", in: owned)), accuracy: 0.01, "at the item's text")
                let margin = try shownBody(head + "> - a\(hard)\n> ***")
                XCTAssertEqual(DrawnLines.of(margin).map(\.text), [item, Self.dashRule], hard.debugDescription)
                XCTAssertEqual(try XCTUnwrap(DrawnLines.x(of: "─", in: margin)), 0, accuracy: 0.01, "at the margin")
            }
            for hard in Self.breaks {
                let markdown = head + "> ***\n> b\(hard)\n> c"
                let lines = try drawn(markdown)
                XCTAssertEqual(lines.first?.text, Self.dashRule, markdown.debugDescription)
                DrawnLines.assertBreaks(Array(lines.dropFirst()), ["b", "c"], markdown.debugDescription)
            }
        }
    }

    /// `> a\⏎> ---`: the dashes are a Setext underline right under a line
    /// of text — GitHub's heading `<h2>a\</h2>`, drawn since 1.17
    /// (`HeadingsInQuotesTests`; until then the text "a\" over "---"): its
    /// title keeps the backslash, the paragraph's last character (a
    /// backslash break needs a line of the paragraph after it,
    /// fix/parser-small). Two spaces before the underline are no break and
    /// no text (`> a␣␣⏎> ---` is "a"); `===` alike (`> a\⏎> ===` the h1
    /// "a\" — until 1.17 the join took the backslash's break over `===`,
    /// "a", "==="). A paragraph with a hard break over dashes is one heading
    /// whose title reads as the document's Setext title does (the break a
    /// space, `setextTitle`). Under a quoted item the dashes left of its
    /// text are a rule (the item is over, a Setext underline is never
    /// lazy); at its text they make the item's heading row.
    func testALineEndingInABackslashOverDashesInAQuote() throws {
        for head in ["", "> [!NOTE]\n"] {
            let markdown = head + "> a\\\n> ---"
            XCTAssertEqual(MarkdownRenderer.quotedBodyLines(try content(markdown), definitions: .none),
                           [.heading(level: 2, title: "a\\", source: "a\\")], markdown.debugDescription)
            XCTAssertEqual(try drawn(markdown).map(\.text), ["a\\"], markdown.debugDescription)
            XCTAssertEqual(try drawn(head + "> a  \n> ---").map(\.text), ["a"])
            XCTAssertEqual(MarkdownRenderer.quotedBodyLines(try content(head + "> a\\\n> ==="), definitions: .none),
                           [.heading(level: 1, title: "a\\", source: "a\\")])
            XCTAssertEqual(try drawn(head + "> a  \n> ===").map(\.text), ["a"])
            let two = try drawn(head + "> a\\\n> b\n> ---")
            XCTAssertEqual(two.map(\.text), ["a b"], head + "a paragraph over the dashes")
            guard case .heading(let level, let title, _)? = parse("a\\\nb\n---").first?.content else {
                return XCTFail("the document's Setext heading")
            }
            XCTAssertEqual(MarkdownRenderer.quotedBodyLines(try content(head + "> a\\\n> b\n> ---"), definitions: .none),
                           [.heading(level: level, title: title, source: "a" + MarkdownRenderer.hardBreakJoin + "b")],
                           "as the document's")

            let left = try drawn(head + "> - a\\\n> ---")
            XCTAssertEqual(left.map(\.text), ["• a\\", Self.dashRule], head + "left of the item's text")
            let inside = try drawn(head + "> - a\\\n>   ---")
            XCTAssertEqual(inside.map(\.text), ["• a\\"], head + "at the item's text: its heading row")
        }
    }

    /// One quote with every meeting point — hard breaks of all three forms,
    /// a code box with lines that end in spaces and hold `<br>`, a rule, an
    /// item with its own box and a later paragraph, a `<br>` paragraph — read
    /// by every reader: a selection's copy (plain: each break a new line,
    /// the code as written, the rule's dashes; RTF: the breaks as U+2028
    /// inside their paragraphs), Copy section (the source as written),
    /// search (a phrase across a break, the code's characters as written,
    /// the item's lines), Source Edit's tint (one quote span, the code box
    /// inside it) and print (`printedQuotedBody`: the same lines, the boxes
    /// numbered for their ink, the item's box at its text).
    @MainActor
    func testEveryReaderReadsAQuoteWithBreaksCodeAndARule() throws {
        let quote = ["> Run:  ", "> then\\", "> go", "> ```sh", "> echo \"a  b\"  ", "> ls<br>", "> ```",
                     "> after  ", "> more", "> ***", "> - item<br>", ">   more", ">   ```", ">   x  ", ">   ```",
                     ">   tail\\", ">   end", ">", "> last<br>line"].joined(separator: "\n")
        let markdown = "# T\n\n" + quote + "\n\nafter"
        let blocks = parse(markdown)
        let rule = Self.dashRule
        let measured = BlockHeightMeasurer.measure(blocks: blocks, theme: theme, fontScale: 1, contentWidth: 600,
                                                   math: nil)
        let all = try XCTUnwrap(DocumentSelection.selectAll(rowCount: blocks.count,
                                                            lengths: { measured.converted[blocks[$0].id]?.length ?? 0 }))
        let parts = SelectionRows.parts(of: all, blocks: blocks, text: { measured.converted[$0.id] }, table: { _ in nil })
        let copy = DocumentCopyBuilder.build(parts: parts)
        XCTAssertEqual(copy.plain, "T\n\nRun:\nthen\ngo\necho \"a  b\"  \nls<br>\nafter\nmore\n\(rule)\n• item\n    more\n"
                       + "x  \n    tail\n    end\n\nlast\nline\n\nafter")
        let ls = MarkdownRenderer.lineBreak
        XCTAssertEqual(copy.rtf.string, "T\n\nRun:\(ls)then\(ls)go\necho \"a  b\"  \nls<br>\nafter\(ls)more\n\(rule)\n"
                       + "• item\(ls)more\nx  \n    tail\(ls)end\n\nlast\(ls)line\n\nafter")
        let toc = ToCEntry.entries(of: blocks)
        XCTAssertEqual(SectionExtractor.extractSection(from: markdown, entry: try XCTUnwrap(toc.first), blocks: blocks),
                       markdown, "Copy section: the source as written")
        for (term, count) in [("Run: then go", 1), ("echo \"a  b\"", 1), ("ls<br>", 1), ("after more", 1), ("x  ", 1),
                              ("item more", 1), ("tail end", 1), ("last line", 1), ("***", 0), ("then\\", 0)] {
            XCTAssertEqual(DocumentSearch.computeMatches(in: blocks, term: term, theme: theme).matchBlockIds.count, count,
                           term)
        }
        let source = markdown as NSString
        let tint = SourceTint.spans(for: blocks, lineStarts: SourceEditSupport.lineStarts(in: source), in: source)
        XCTAssertEqual(tint.map { source.substring(with: $0.range) }, ["# T", quote])
        XCTAssertEqual(tint.map(\.kind), [.heading, .quote])

        let printed = MarkdownRenderer(theme: theme).printedQuotedBody(try content(markdown)).map { line -> String in
            switch line {
            case .blank: return "<blank>"
            case .text(let text): return String(MarkdownRenderer.printedLines(text).characters)
            case .formula(let latex, _, _, _): return "<$$\(latex)$$>"
            case .code(let code, let indent, let box): return "<code \(box) \(indent > 0 ? "item" : "margin") \(code)>"
            case .heading(let text, let level): return "<h\(level) \(String(text.characters))>"
            case .table(let headers, _, _, let indent): return "<table \(indent > 0 ? "item" : "margin") \(headers)>"
            }
        }
        XCTAssertEqual(printed, ["Run:\(ls)then\(ls)go", "<code 0 margin echo \"a  b\"  \nls<br>>", "after\(ls)more", rule,
                                 "• item\(ls)    more", "<code 1 item x  >", "    tail\(ls)    end", "<blank>",
                                 "last\(ls)line"])
    }
}

/// Headings inside quotes and alerts (1.17): an ATX heading (`> # h`) or a
/// Setext one (`> a⏎> ===`) of a quote's or an alert's body is a heading —
/// GitHub draws it and gives it an id; until 1.17 QuickMD showed its
/// characters, "# h" or "a ===". The body line's kind is decided in ONE
/// place (`MarkdownRenderer.bodyLine`, `QuotedBodyLine.heading`), with the
/// rules of a heading a list item owns (`HeadingsInItemsTests`): at the
/// body's text or a quoted item's, and as the item itself (`> - ## h`, a
/// heading row). Expected structures from markdown-it-py (CommonMark,
/// 2026-12-03), quoted at each test.
final class HeadingsInQuotesTests: XCTestCase {

    private let theme = MarkdownTheme.cached(for: .light)
    private lazy var renderer = MarkdownRenderer(theme: theme)

    private func parse(_ markdown: String) -> [MarkdownBlock] {
        MarkdownBlockParser(theme: theme).parse(markdown)
    }

    /// The bodies of `markdown`'s quotes and alerts.
    private func contents(_ markdown: String) -> [String] {
        parse(markdown).compactMap { block in
            switch block.content {
            case .blockquote(let content, _), .alert(_, let content): return content
            default: return nil
            }
        }
    }

    /// Each body line of `markdown`'s quotes and alerts, by kind: "h2:title"
    /// for a heading ("h2:title@- source" when it is an item's first line),
    /// "text:…", "rule", "code:…", "blank".
    private func kinds(_ markdown: String) -> [[String]] {
        contents(markdown).map { content in
            MarkdownRenderer.quotedBodyLines(content, definitions: .none).map { line in
                switch line {
                case .blank: return "blank"
                case .text(let text): return "text:" + text
                case .rule: return "rule"
                case .code(let lines, _): return "code:" + lines.joined(separator: "/")
                case .displayMath(let latex): return "math:" + latex
                case .emptyLines(let count): return "empty:\(count)"
                case .table(let headers, let rows, _): return "table:\(headers)\(rows)"
                case .heading(let level, let title, let source):
                    return "h\(level):" + title + (MarkdownRenderer.isListItem(source) ? "@" + source : "")
                }
            }
        }
    }

    /// The drawn lines of `markdown`'s first quote or alert.
    private func drawn(_ markdown: String) throws -> [DrawnLines.Line] {
        DrawnLines.of(renderer.renderQuotedBody(try XCTUnwrap(contents(markdown).first, markdown)))
    }

    /// The font of the first character of drawn line `text` in `markdown`'s
    /// first quote or alert.
    private func font(of text: String, in markdown: String) throws -> NSFont {
        let shown = DrawnLines.viewString(renderer.renderQuotedBody(try XCTUnwrap(contents(markdown).first)))
        let range = (shown.string as NSString).range(of: text)
        XCTAssertNotEqual(range.location, NSNotFound, "\(text) in \(markdown.debugDescription)")
        return try XCTUnwrap(shown.attribute(.font, at: range.location, effectiveRange: nil) as? NSFont)
    }

    /// `> # h` … `> ###### h`, one to three spaces before the marks,
    /// closing hashes, an empty heading, a nested quote, an alert's body, a
    /// heading interrupting the quote's paragraph (markdown-it-py:
    /// `<blockquote><h1>h</h1></blockquote>`, `<h6>`, `<h1></h1>`,
    /// `<p>a</p><h1>h</h1><p>b</p>`). Seven `#`s and `#h` are text.
    func testAnATXHeadingInAQuoteIsAHeading() throws {
        let cases: [(String, [[String]])] = [
            ("> # h", [["h1:h"]]),
            ("> ###### h", [["h6:h"]]),
            (">    # h", [["h1:h"]]),
            ("> # h #", [["h1:h"]]),
            ("> ## h ##  ", [["h2:h"]]),
            ("> #", [["h1:"]]),
            ("> > # h", [["h1:h"]]),
            ("> [!NOTE]\n> # h", [["h1:h"]]),
            ("> a\n> # h\n> b", [["text:a", "h1:h", "text:b"]]),
            ("> ####### h", [["text:####### h"]]),
            ("> #h", [["text:#h"]]),
            ("> # *h* `c`", [["h1:*h* `c`"]]),
        ]
        for (markdown, expected) in cases {
            XCTAssertEqual(kinds(markdown), expected, markdown.debugDescription)
        }
        for level in 1...6 {
            let markdown = "> a\n> \(String(repeating: "#", count: level)) Title\n> b"
            let font = try font(of: "Title", in: markdown)
            XCTAssertEqual(font.pointSize, renderer.headerFontSize(level: level), accuracy: 0.01, markdown)
            XCTAssertTrue(NSFontManager.shared.traits(of: font).contains(.boldFontMask), markdown)
            XCTAssertEqual(try drawn(markdown).map(\.text), ["a", "Title", "b"], markdown)
        }
        XCTAssertEqual(try font(of: "b", in: "> # h\n> b").pointSize, try font(of: "b", in: "> a\n> b").pointSize,
                       "the text after it is the body's")
    }

    /// A heading in a quoted list item: at the item's text (`> - a⏎>   ##
    /// h`, `<li>a<h2>h</h2></li>`), drawn at that text's x, and the list
    /// counts on past it (`> 1. a⏎>    ## h⏎> 2. b`: one list, "2."); as the
    /// item itself (`> - ## h`, `<li><h2>h</h2></li>`): a heading row, its
    /// marker drawn, as `- ## h` outside a quote.
    func testAHeadingInAQuotedItem() throws {
        XCTAssertEqual(kinds("> - a\n>   ## h"), [["text:- a", "h2:h"]])
        let owned = try drawn("> - a\n>   ## h")
        XCTAssertEqual(owned.map(\.text), ["• a", "h"])
        let item = try drawn("> - a\n>\n>   b")
        XCTAssertEqual(owned.last?.x ?? 0, item.last?.x ?? -1, accuracy: 0.5, "at the item's text")
        XCTAssertEqual(try drawn("> 1. a\n>    ## h\n> 2. b").map(\.text), ["1. a", "h", "2. b"])
        XCTAssertEqual(try drawn("> - ## h").map(\.text), ["• h"])
        XCTAssertEqual(try font(of: "h", in: "> - ## h").pointSize, renderer.headerFontSize(level: 2), accuracy: 0.01)
        XCTAssertEqual(try drawn("> 1. ## h\n> 2. b").map(\.text), ["1. h", "2. b"])
        // Four columns past the item's text: its paragraph's text; up to
        // three, its heading (the join reads the line's item).
        XCTAssertEqual(kinds("> - a\n>       ## h"), [["text:- a ## h"]])
        XCTAssertEqual(kinds("> - a\n>     ## h"), [["text:- a", "h2:h"]])
        XCTAssertEqual(kinds("> 10. a\n>       ## h"), [["text:10. a", "h2:h"]])
        // A heading row is no paragraph: the next line starts afresh.
        XCTAssertEqual(kinds("> - ## h\n> b"), [["h2:h@- ## h", "text:b"]])
        XCTAssertEqual(kinds("> - ## h\n>   b"), [["h2:h@- ## h", "text:b"]])
        XCTAssertEqual(try drawn("> - ## h\n>   b").last?.x ?? 0, item.last?.x ?? -1, accuracy: 0.5, "the item's")
    }

    /// Which lines the quote holds follows the headings (CommonMark): no
    /// lazy line after a heading row (`> - ## h⏎b`: the quote ends, `<p>b</p>`
    /// after it); `===` left of a quoted item's text is more of the item's
    /// text, so a lazy line after it goes on with the item (`> - a⏎>
    /// ===⏎lazy`: `<li>a === lazy</li>`) — the grouping both passes share
    /// (`QuoteTip`) reads them as the body draws them.
    func testTheQuoteEndsWhereItsHeadingsSayItDoes() {
        XCTAssertEqual(kinds("> - ## h\nb"), [["h2:h@- ## h"]])
        XCTAssertEqual(parse("> - ## h\nb").count, 2)
        XCTAssertEqual(kinds("> - a\n> ===\nlazy"), [["text:- a === lazy"]])
        XCTAssertEqual(parse("> - a\n> ===\nlazy").count, 1)
    }

    /// Setext headings (markdown-it-py): `> a⏎> ===` `<h1>a</h1>`, `> a⏎>
    /// ---` `<h2>a</h2>`, `> a\⏎> ---` `<h2>a\</h2>` (a backslash at the
    /// title's end is text), `> a⏎> b⏎> ===` `<h1>a b</h1>`, `> a␣␣⏎> ===`
    /// `<h1>a</h1>`. A lazy line is never an underline: `> a⏎===` is `<p>a
    /// ===</p>`. Under an ATX heading `===` is a paragraph. Four columns in
    /// it is text (`> a⏎>␣␣␣␣␣---`: `<p>a ---</p>`).
    func testASetextHeadingInAQuote() throws {
        let cases: [(String, [[String]])] = [
            ("> a\n> ===", [["h1:a"]]),
            ("> a\n> ---", [["h2:a"]]),
            ("> a\\\n> ---", [["h2:a\\"]]),
            ("> a\\\n> ===", [["h1:a\\"]]),
            ("> a\n> b\n> ===", [["h1:a\nb"]]),
            ("> a  \n> ===", [["h1:a"]]),
            ("> # h\n> ===", [["h1:h", "text:==="]]),
            // A deliberate deviation (kept): GitHub reads the marker
            // as the paragraph's first line and makes "[!NOTE] a" a heading
            // of a plain quote; QuickMD keeps the alert and its heading "a".
            ("> [!NOTE]\n> a\n> ---", [["h2:a"]]),
            ("> > a\n> > ===", [["h1:a"]]),
            ("> x\n>\n> a\n> ===\n> b", [["text:x", "blank", "h1:a", "text:b"]]),
        ]
        for (markdown, expected) in cases {
            XCTAssertEqual(kinds(markdown), expected, markdown.debugDescription)
        }
        XCTAssertEqual(try drawn("> a\n> b\n> ===").map(\.text), ["a b"])
        for text in ["> a\n===", "> a\n>     ---", "> a\n--"] {
            XCTAssertEqual(kinds(text).first?.count, 1, text.debugDescription)
            XCTAssertEqual(try drawn(text).map(\.text), [text.dropFirst(2).replacingOccurrences(of: "\n>", with: "")
                .replacingOccurrences(of: "\n", with: " ").replacingOccurrences(of: "    ", with: "")], text.debugDescription)
            XCTAssertEqual(try font(of: "a", in: text).pointSize, try font(of: "a", in: "> a").pointSize, text.debugDescription)
        }
        XCTAssertEqual(try font(of: "a", in: "> a\n> ---").pointSize, renderer.headerFontSize(level: 2), accuracy: 0.01)
    }

    /// A line the page reads as HTML — a `<br>` line, a `<div>` or `</div>`
    /// line, an `<img>` line — right above an underline makes no heading in
    /// a quote, as on the page, which reads an underline only under a line
    /// of text it buffers (`MarkdownBlockParser.takesHTMLLine`; else an
    /// EMPTY heading for `> <br>⏎> ===`, "<br>" and "text <br>" in
    /// Contents). A `<br>` line inside the paragraph an underline does make
    /// a heading of is the line's break, folded as the page folds it: "text
    /// more" in Contents, never the tag. Since 1.18 (K40) a wrapper line
    /// (`<div>`, `</div>`) in a quote is the page's too: hidden, the
    /// underline below it the page's ("===" text, `---` the rule).
    func testATagLineAboveAnUnderlineMakesNoHeadingInAQuote() throws {
        let cases: [(String, [[String]])] = [
            ("> $$x$$\n> <br>\n> ===", [["math:x", "text:==="]]),
            ("> text\n> <br>\n> ===", [["text:text <br> ==="]]),
            ("> <br>\n> ===", [["text:==="]]),
            ("> <div>\n> ===", [["text:==="]]),
            ("> </div>\n> ---", [["rule"]]),
        ]
        for (markdown, expected) in cases {
            XCTAssertEqual(kinds(markdown), expected, markdown.debugDescription)
            XCTAssertEqual(ToCEntry.entries(of: parse(markdown)).map(\.title), [], markdown.debugDescription)
            XCTAssertTrue(QuoteBodyTwin.drawsAsThePage(markdown, theme: theme, headings: true), markdown.debugDescription)
        }
        XCTAssertEqual(ToCEntry.entries(of: parse("> - a\n>   <br>\n>   ---")).map(\.title), [])
        let folded = "> text\n> <br>\n> more\n> ==="
        XCTAssertEqual(ToCEntry.entries(of: parse(folded)).map(\.title), ["text more"])
        XCTAssertEqual(ToCEntry.entries(of: parse(folded)).map(\.title),
                       ToCEntry.entries(of: parse("text\n<br>\nmore\n===")).map(\.title), "the page's title")
        XCTAssertEqual(kinds(folded).first?.count, 1)
    }

    /// The page's blocks of `markdown`, by kind: "h1:title", "text:…",
    /// "image", any other its anchor signature.
    private func pageKinds(_ markdown: String) -> [String] {
        parse(markdown).map { block in
            switch block.content {
            case .heading(let level, let title, _): return "h\(level):" + title
            case .text(let text): return "text:" + String(text.characters)
            case .image: return "image"
            default: return block.anchorSignature
            }
        }
    }

    /// The text of `markdown`'s last block, and the links in it.
    private func lastText(_ markdown: String) -> (text: String, links: [String])? {
        guard case .text(let text)? = parse(markdown).last?.content else { return nil }
        return (String(text.characters), text.runs.compactMap(\.link).map(\.absoluteString))
    }

    /// One rule for every reader of an underline, the page's and a quote's
    /// (1.17): a line opening an HTML block that may interrupt a
    /// paragraph (CommonMark kinds 1 and 6: `<hr>`, `<table>`, `<section>`,
    /// `<pre>`) ends the paragraph above it and is never a heading's text;
    /// a FIRST line opening any HTML block (kind 7 too: `<span>`, a custom
    /// tag alone on its line) is no paragraph either, so an underline after
    /// it is that block's next line, drawn as such a line is (`---` a rule,
    /// as after `</div>`), never a heading, never a Contents entry
    /// (`MarkdownBlockParser.makesHTMLBlockText`; markdown-it-py: `<hr>⏎===`
    /// is one HTML block, `text⏎<hr>⏎===` `<p>text</p>` and one). Until then
    /// `<hr>⏎===` was the heading "<hr>", `> text⏎> <hr>⏎> ===` the heading
    /// "text <hr>", the tag in Contents. A kind-7 line after paragraph text
    /// goes on with it (`text⏎<span>⏎===` stays the heading, CommonMark).
    /// A line the page TAKES (a picture, a wrapper, `<details>`) is no
    /// HTML block's text, on the page or in a quote: what follows it is
    /// Markdown, as before. Since 1.18 a line that is only `<hr>` is drawn
    /// as the rule on the page and in an item (#68 T3), and what follows it
    /// is still that HTML block's text: `<hr>⏎===` is the rule and "===".
    func testAnHTMLBlockLineAboveAnUnderlineMakesNoHeading() throws {
        let rule = pageKinds("---").first ?? "?"
        let page: [(String, [String])] = [
            ("<hr>\n===", [rule, "text:==="]),
            ("text\n<hr>\n===", ["text:text", rule, "text:==="]),
            ("<hr/>\n===", [rule, "text:==="]),
            ("   <hr>\n===", [rule, "text:==="]),
            // Since #68 T9 `<table>` is a layout wrapper the page takes (like
            // `<div>`): never drawn, and "===" below it is plain text.
            ("<table>\n===", ["text:==="]),
            ("<section>\n===", ["text:<section> ==="]),
            ("</section>\n===", ["text:</section> ==="]),
            ("<pre>\n===", ["text:<pre> ==="]),
            ("text\n<pre>\n===", ["text:text", "text:<pre> ==="]),
            ("<span>\n===", ["text:<span> ==="]),
            ("<custom-tag>\n===", ["text:<custom-tag> ==="]),
            ("<hr>\ntext\n===", [rule, "text:text ==="]),
            ("<span>\ntext\n===", ["text:<span> text ==="]),
            ("<hr>\n===\nmore", [rule, "text:=== more"]),
        ]
        for (markdown, expected) in page {
            XCTAssertEqual(pageKinds(markdown), expected, markdown.debugDescription)
            XCTAssertEqual(ToCEntry.entries(of: parse(markdown)).map(\.title), [], markdown.debugDescription)
        }
        // `---` after it is a rule, the line above it text.
        for markdown in ["<hr>\n---", "text\n<hr>\n---", "<section>\n---"] {
            XCTAssertEqual(pageKinds(markdown).filter { $0.hasPrefix("h") }, [], markdown.debugDescription)
            XCTAssertEqual(pageKinds(markdown).count, markdown.hasPrefix("text") ? 3 : 2, markdown.debugDescription)
        }
        // A `<table>` line draws nothing (#68 T9): only the rule.
        XCTAssertEqual(pageKinds("<table>\n---"), [rule])
        // In an item, after its text or a blank line, and as its first text.
        for markdown in ["- a\n  <hr>\n  ===", "- a\n\n  <hr>\n  ===", "-\n  <hr>\n  ===", "- a\n\n  <span>\n  ===",
                         "- <hr>\n  ==="] {
            XCTAssertEqual(pageKinds(markdown).filter { $0.hasPrefix("h") }, [], markdown.debugDescription)
            XCTAssertEqual(ToCEntry.entries(of: parse(markdown)).map(\.title), [], markdown.debugDescription)
            // An `<hr>` line in an item is the item's rule (1.18), its
            // text item text; `- <hr>` is the item's own text, as before.
            let kinds = pageKinds(markdown)
            if markdown.contains("\n  <hr>") {
                XCTAssertEqual(kinds.suffix(2).map { $0.replacingOccurrences(of: " ", with: "") },
                               [rule, "text:==="], markdown.debugDescription)
            } else {
                XCTAssertTrue(kinds.last?.hasSuffix("<hr> ===") == true || kinds.last?.hasSuffix("<span> ===") == true,
                              markdown.debugDescription)
            }
        }
        // Still headings: a kind-7 line after text, an underline after a
        // line the page takes (a picture, a wrapper, a container).
        let headings: [(String, [String])] = [
            ("text\n<span>\n===", ["h1:text\n<span>"]),
            ("text\n<p>\n===", ["text:text", "text:==="]),
            ("<img src=\"x.png\">\ntext\n===", ["image", "h1:text"]),
            ("![p](x.png)\ntext\n===", ["image", "h1:text"]),
            ("<div>\ntext\n===", ["h1:text"]),
        ]
        for (markdown, expected) in headings {
            XCTAssertEqual(pageKinds(markdown), expected, markdown.debugDescription)
        }
        XCTAssertEqual(pageKinds("<details>\ntext\n===").last, "h1:text")
        // A kind-1 block closed on its own line (`<pre>x</pre>`) is a block
        // of its own, one line long (`endsHTMLBlockOnItsLine`): it ends the
        // paragraph above it, it is no paragraph's text, and the next line
        // starts afresh — on the page and in a quote alike (markdown-it:
        // `<pre>x</pre>⏎===` is the block and the text "===", `<pre>x</pre>⏎
        // text⏎===` the block and the heading "text"). Earlier
        // the page drew the heading "<pre>x</pre>" (or "… tail"), and
        // "<pre>x</pre>⏎text" for the last; the quote joined the block into
        // its text.
        let oneLine: [(String, [String], [String])] = [
            ("<pre>x</pre>\n===", ["text:<pre>x</pre>", "text:==="], []),
            ("<pre>x</pre> tail\n===", ["text:<pre>x</pre> tail", "text:==="], []),
            ("text\n<pre>x</pre> tail\n===", ["text:text", "text:<pre>x</pre> tail", "text:==="], []),
            ("<pre>x</pre>\ntext\n===", ["text:<pre>x</pre>", "h1:text"], ["text"]),
            ("<script>x</script>\ntext\n---", ["text:<script>x</script>", "h2:text"], ["text"]),
        ]
        for (page, expected, titles) in oneLine {
            let quote = "> " + page.replacingOccurrences(of: "\n", with: "\n> ")
            XCTAssertEqual(pageKinds(page), expected, page.debugDescription)
            XCTAssertEqual(kinds(quote), [expected], quote.debugDescription)
            XCTAssertEqual(ToCEntry.entries(of: parse(page)).map(\.title), titles, page.debugDescription)
            XCTAssertEqual(ToCEntry.entries(of: parse(quote)).map(\.title), titles, quote.debugDescription)
        }
        // A definition may follow it, in both passes, and a `: ` line after
        // it has no term (no paragraph is open after it).
        for markdown in ["<pre>x</pre>\n[r]: /u\n\n[a][r]", "> <pre>x</pre>\n> [r]: /u\n\n[a][r]",
                         "text\n<pre>x</pre>\n[r]: /u\n\n[a][r]"] {
            let last = try XCTUnwrap(lastText(markdown), markdown.debugDescription)
            XCTAssertEqual(last.text, "a", markdown.debugDescription)
            XCTAssertEqual(last.links, ["/u"], markdown.debugDescription)
        }
        XCTAssertEqual(pageKinds("<pre>x</pre>\n: def"), ["text:<pre>x</pre>", "text:: def"])
        // Its run of text ends with it in the footnote pass too, as the
        // block loop's row does: a backtick in it opens no code span that
        // runs on into the next paragraph and hides a reference there. The
        // control: one paragraph, where the span does hide it.
        for markdown in ["<pre>a`b</pre>\n[^1]`", "text\n<pre>a`b</pre>\n[^1]`", "- a\n  <pre>a`b</pre>\n  [^1]`",
                         "> <pre>a`b</pre>\n> [^1]`"] {
            XCTAssertTrue(parse(markdown + "\n\n[^1]: y").contains(where: \.isFootnoteList), markdown.debugDescription)
        }
        XCTAssertFalse(parse("a`b\n[^1]`\n\n[^1]: y").contains(where: \.isFootnoteList))
        // An item's own text: the item's text, as `- <hr>⏎  ===` (above).
        XCTAssertEqual(pageKinds("- <pre>x</pre>\n  ==="), ["text:• <pre>x</pre> ==="])
        XCTAssertEqual(kinds("> - <pre>x</pre>\n>   ==="), [["text:- <pre>x</pre> ==="]])
        // The line after it starts afresh: four columns in it is code.
        XCTAssertEqual(kinds("> <pre>x</pre>\n>     code"), [["text:<pre>x</pre>", "code:code"]])
        XCTAssertEqual(pageKinds("<pre>x</pre>\n    code").count, 2)
        // Not closed on its line: the block runs on, its text (above).
        XCTAssertEqual(kinds("> <pre>x\n> </pre>\n> ==="), [["text:<pre>x </pre> ==="]])

        // Since 1.18 (K40) an `<hr>` line in a quote is the rule the
        // page's is, the underline after it the HTML block's text there as
        // on the page; on an item's line it stays the item's text.
        let quoted: [(String, [[String]])] = [
            ("> text\n> <hr>\n> ===", [["text:text", "rule", "text:==="]]),
            ("> text\n> <hr>\n> ---", [["text:text", "rule", "rule"]]),
            ("> <hr>\n> ===", [["rule", "text:==="]]),
            // Since #68 T9 a `<table>` line is a layout wrapper the quote
            // takes as the page does (K40): hidden, like `<div>` / `<p>`.
            ("> text\n> <table>\n> ===", [["text:text", "blank", "text:==="]]),
            ("> text\n> <section>\n> ===", [["text:text <section> ==="]]),
            ("> text\n> <pre>\n> ===", [["text:text <pre> ==="]]),
            ("> <table>\n> ===", [["text:==="]]),
            ("> <pre>\n> ---", [["text:<pre>", "rule"]]),
            ("> <span>\n> ===", [["text:<span> ==="]]),
            ("> <hr>\n> text\n> ===", [["rule", "text:text ==="]]),
            ("> - a\n>   <hr>\n>   ===", [["text:- a <hr> ==="]]),
            ("> - <hr>\n>   ===", [["text:- <hr> ==="]]),
            ("> [!NOTE]\n> <hr>\n> ===", [["rule", "text:==="]]),
            ("> [!NOTE]\n> text\n> <hr>\n> ===", [["text:text", "rule", "text:==="]]),
        ]
        for (markdown, expected) in quoted {
            XCTAssertEqual(kinds(markdown), expected, markdown.debugDescription)
            XCTAssertEqual(ToCEntry.entries(of: parse(markdown)).map(\.title), [], markdown.debugDescription)
        }
        for markdown in ["> text\n> <hr>\n> ===", "> <hr>\n> ===", "> text\n> <hr>\n> ---", "> <span>\n> ==="] {
            XCTAssertTrue(QuoteBodyTwin.drawsAsThePage(markdown, theme: theme, headings: true), markdown.debugDescription)
        }
        // Still headings in a quote: a kind-7 line after text (`</pre>` is
        // one there: kind 1 starts only at the opening tag; markdown-it
        // `<h2>text\n</pre></h2>`), and text after a line the page takes (a
        // picture, a wrapper), which the quote reads as the page does
        // (`<div>⏎text⏎===` is the heading "text" there; since 1.18 the
        // wrapper line is hidden in a quote too, no line of the title).
        let quotedHeadings: [(String, [[String]])] = [
            ("> text\n> <span>\n> ===", [["h1:text\n<span>"]]),
            ("> text\n> </pre>\n> ---", [["h2:text\n</pre>"]]),
            ("> <img src=\"x.png\">\n> text\n> ===", [["h1:<img src=\"x.png\">\ntext"]]),
            ("> <div>\n> text\n> ===", [["h1:text"]]),
            ("> </div>\n> text\n> ---", [["h2:text"]]),
        ]
        for (markdown, expected) in quotedHeadings {
            XCTAssertEqual(kinds(markdown), expected, markdown.debugDescription)
        }
        XCTAssertEqual(kinds("> text\n> <p>\n> ==="), [["text:text", "blank", "text:==="]])
        XCTAssertEqual(pageKinds("text\n<p>\n==="), ["text:text", "text:==="])

        // A definition after such an underline is the block's text too, in
        // both passes: `[a][r]` stays as written; after a heading it is one.
        for markdown in ["<hr>\n===\n[r]: /u\n\n[a][r]", "text\n<hr>\n===\n[r]: /u\n\n[a][r]",
                         "<span>\n===\n[r]: /u\n\n[a][r]", "- <hr>\n  ===\n  [r]: /u\n\n[a][r]",
                         "> <hr>\n> ===\n> [r]: /u\n\n[a][r]", "> text\n> <hr>\n> ===\n> [r]: /u\n\n[a][r]"] {
            let last = try XCTUnwrap(lastText(markdown), markdown.debugDescription)
            XCTAssertEqual(last.text, "[a][r]", markdown.debugDescription)
            XCTAssertEqual(last.links, [], markdown.debugDescription)
        }
        for markdown in ["<img src=\"x.png\">\ntext\n===\n[r]: /u\n\n[a][r]", "<div>\ntext\n===\n[r]: /u\n\n[a][r]",
                         "text\n<span>\n===\n[r]: /u\n\n[a][r]", "> <div>\n> text\n> ===\n> [r]: /u\n\n[a][r]",
                         "> text\n> </pre>\n> ---\n> [r]: /u\n\n[a][r]"] {
            let last = try XCTUnwrap(lastText(markdown), markdown.debugDescription)
            XCTAssertEqual(last.text, "a", markdown.debugDescription)
            XCTAssertEqual(last.links, ["/u"], markdown.debugDescription)
        }
    }

    /// A quote's lazy lines read with that rule as more of the paragraph
    /// they go on with (CommonMark), on the body's join and its tip alike:
    /// - a line short of a quoted item's text column is a lazy line of the
    ///   item's paragraph, so `</pre>` and a lone `<span>` there (kind 7)
    ///   go on with it and an underline at the item's text makes the item's
    ///   heading (`ListNesting.lazyLinesGoOn`; else no heading,
    ///   where markdown-it draws one). `<hr>` (kind 6) still interrupts it;
    ///   the page, whose block loop starts a paragraph at such a line, keeps
    ///   `- a⏎<span>⏎  ===` "a" and the text "<span> ===".
    /// - a lazy underline after a lone tag that made the paragraph HTML or
    ///   after a line the page takes stays a line of its own
    ///   (`takesLazyUnderline`): put on the line above it, it changed that
    ///   line — `</div> ===` opens a block, `<span> ===` is no lone tag — so
    ///   `> </div>⏎ ===⏎> deep⏎> ---` lost its heading and `> <span>⏎ ===⏎>
    ///   ---` drew one. After `<br>` tags or an HTML block's later line it
    ///   goes on that line as before (the break stays drawn).
    func testALazyLineInAQuoteGoesOnWithItsParagraph() throws {
        let headings: [(String, [String])] = [
            ("> - a\n> </pre>\n>   ===", ["a </pre>"]),
            ("> - a\n> <span>\n>   ===", ["a <span>"]),
            ("> 1. one\n> </pre>\n>    ===", ["one </pre>"]),
            // Since 1.18 (K40) a `</div>` line in a quote is hidden as on
            // the page, the lines after it a new paragraph: the page's titles.
            ("> </div>\n ===\n> deep\n> ---", ["=== deep"]),
            ("> text\n> </div>\n ===\n> ---", ["==="]),
            ("> text\n> <span>\n ===\n> ---", ["text <span> ==="]),
        ]
        for (markdown, titles) in headings {
            XCTAssertEqual(ToCEntry.entries(of: parse(markdown)).map(\.title), titles, markdown.debugDescription)
        }
        for (quote, page) in [("> </div>\n ===\n> deep\n> ---", "</div>\n===\ndeep\n---"),
                              ("> text\n> </div>\n ===\n> ---", "text\n</div>\n===\n---")] {
            XCTAssertEqual(ToCEntry.entries(of: parse(quote)).map(\.title), ToCEntry.entries(of: parse(page)).map(\.title),
                           quote.debugDescription)
        }
        for markdown in ["> - a\n> <hr>\n>   ===", "- a\n<span>\n  ===", "> <span>\n ===\n> ---",
                         "> <span>\n> ===\n> ---", "> text\n> <hr>\n ===\n> ---"] {
            XCTAssertEqual(ToCEntry.entries(of: parse(markdown)).map(\.title), [], markdown.debugDescription)
        }
        // The same text either way: the underline drawn after a soft break.
        XCTAssertEqual(kinds("> <span>\n ===\n> ---").first?.first, "text:<span> ===")
        // On the line above as before after `<br>` tags: their break stays.
        XCTAssertEqual(kinds("> <br>\n==="), [["text:<br> ==="]])
        // The tip agrees: a definition after the item's heading is one.
        let defined = try XCTUnwrap(lastText("> - a\n> </pre>\n>   ===\n>   [r]: /u\n\n[a][r]"))
        XCTAssertEqual(defined.text, "a")
        XCTAssertEqual(defined.links, ["/u"])
    }

    /// A closing raw-text tag (`</pre>`, `</script>`) opens no kind-1 block:
    /// kind 1 starts only at an OPENING tag, so the line is one complete tag
    /// (kind 7), which cannot interrupt a paragraph. The paragraph goes on
    /// and an underline under it makes the heading "text </pre>" on the
    /// page, in an item and in a quote alike (markdown-it `<h1>text\n
    /// </pre></h1>`; earlier the page ended the
    /// paragraph at `</pre>` — "text", then the text "</pre> ===" — 72 cases
    /// of its matrix). Where no paragraph is open it is a block's first line,
    /// as `<span>` is; the opening tag still interrupts (the control).
    func testAClosingRawTextTagGoesOnWithTheParagraph() {
        let headings: [(String, [String], String)] = [
            ("text\n</pre>\n===", ["h1:text\n</pre>"], "text </pre>"),
            ("text\n</pre>\n---", ["h2:text\n</pre>"], "text </pre>"),
            ("text\n</script>\n===", ["h1:text\n</script>"], "text </script>"),
            ("text\n</textarea>\n---", ["h2:text\n</textarea>"], "text </textarea>"),
            ("- text\n  </pre>\n  ===", ["h1:text\n</pre>"], "text </pre>"),
            ("1. one\n\t</pre>\n    ===", ["h1:one\n</pre>"], "one </pre>"),
        ]
        for (markdown, expected, title) in headings {
            XCTAssertEqual(pageKinds(markdown), expected, markdown.debugDescription)
            XCTAssertEqual(ToCEntry.entries(of: parse(markdown)).map(\.title), [title], markdown.debugDescription)
        }
        let quoted: [(String, String)] = [
            ("> text\n> </pre>\n> ===", "text </pre>"),
            ("> text\n> </script>\n> ---", "text </script>"),
            ("> - text\n>   </pre>\n>   ===", "text </pre>"),
            // The `</pre>` line is lazy here (two columns short of "one"), the
            // underline the item's: the code reader keeps the paragraph open
            // too (`ListNesting.lazyLinesGoOn` in `read`), where it took the
            // tag for a block and the underline for code.
            ("> 1. one\n>\t</pre>\n>     ===", "one </pre>"),
            ("> 1. one\n> </span>\n>     ===", "one </span>"),
        ]
        for (markdown, title) in quoted {
            XCTAssertEqual(ToCEntry.entries(of: parse(markdown)).map(\.title), [title], markdown.debugDescription)
            XCTAssertEqual(kinds(markdown).first?.count, 1, "\(markdown.debugDescription): \(kinds(markdown))")
        }
        // The class: a kind-7 line under paragraph text, then a line four
        // columns in, is more of the paragraph in a quote as on the page.
        for body in ["text\n<span>\n    x", "text\n</pre>\n    x", "- a\n<span>\n    x"] {
            let quote = "> " + body.replacingOccurrences(of: "\n", with: "\n> ")
            XCTAssertEqual(kinds(quote).first?.filter { $0.hasPrefix("code:") }, [], quote.debugDescription)
            XCTAssertEqual(kinds(quote).first?.count, 1, "\(quote.debugDescription): \(kinds(quote))")
        }
        // No paragraph open: a block's first line, its underline its text.
        XCTAssertEqual(pageKinds("</pre>\n==="), ["text:</pre> ==="])
        XCTAssertEqual(kinds("> </pre>\n> ==="), [["text:</pre> ==="]])
        // The opening tag interrupts the paragraph (kind 1): no heading.
        XCTAssertEqual(pageKinds("text\n<pre>\n==="), ["text:text", "text:<pre> ==="])
        XCTAssertEqual(ToCEntry.entries(of: parse("> text\n> <pre>\n> ===")).map(\.title), [])
    }

    /// A reference definition anywhere in the document leaves what a
    /// quoted line is alone. The quote's references are written in before
    /// its body is read (`ReferenceLinks.inlined(quoteBody:)`), and a joined
    /// group goes back with its soft breaks as line ends, so every reader of
    /// the body sees the lines it sees without the definition (else
    /// the group went back as ONE line, so `>
    /// <div>⏎> t[a][r]⏎> ---` with `[r]: /u` lost its heading — "<div> t[a]"
    /// opened an HTML block — and drew a rule, `===` drew "<div> t¹ ===").
    /// Pinned on those inputs and on random bodies of the shapes
    /// whose reading a joined line could change: a tag line, an alert's
    /// first line, a table row, an item marker after a soft break, a hard
    /// break, code, a lazy line. (A reference PICTURE is one only with its
    /// definition, `![p][r]` text without: that line does change, as on
    /// GitHub, so it is no shape here.)
    func testADefinitionElsewhereLeavesAQuotedLineAlone() throws {
        /// The body's lines by kind (headings with their level), and the
        /// Contents levels: what a definition must not change.
        func shape(_ markdown: String) -> [String] {
            kinds(markdown).flatMap { $0.map { String($0.prefix { $0 != ":" }) } + ["|"] }
                + ToCEntry.entries(of: parse(markdown)).map { "toc\($0.level)" }
        }
        // The heading of both lines either way (a reference written in, a
        // note's label as its number, `numberedFootnoteMarker`); no rule.
        let note = "[^\(MarkdownRenderer.numberedFootnoteMarker)1]"
        let reviewed: [(String, String, String, String)] = [
            // The `<div>` line hidden (1.18, K40): no line of the title.
            ("> <div>\n> t[a][r]\n> ---", "[r]: /u", "t[a][r]", "t[a](</u>)"),
            ("> <div>\n> t[^1]\n> ---", "[^1]: fn", "t[^1]", "t" + note),
            ("> <div>\n> t[^1]\n> ===", "[^1]: fn", "t[^1]", "t" + note),
        ]
        for (quote, definition, title, definedTitle) in reviewed {
            let defined = quote + "\n\n" + definition
            XCTAssertEqual(shape(defined), shape(quote), defined.debugDescription)
            XCTAssertEqual(kinds(quote).first?.count, 1, "\(quote.debugDescription): \(kinds(quote))")
            XCTAssertEqual(ToCEntry.entries(of: parse(quote)).map(\.title), [title], quote.debugDescription)
            XCTAssertEqual(ToCEntry.entries(of: parse(defined)).map(\.title), [definedTitle], defined.debugDescription)
        }
        let shapes = ["> <div>", "> </div>", "> <span>", "> <pre>x</pre>", "> t[a][r]", "> t[^1]", "> [a][r] t",
                      "> ---", "> ===", "> text", "> - item [a][r]", "> 2. two", "> 1. one [^1]", ">   - sub",
                      "> | a | [a][r] |", "> |---|", ">", "> b[a][r]  ", "> c[^1]\\", ">     code [a][r]",
                      "lazy [a][r]", "> > deep [a][r]", "> # h [a][r]", "> <br>", ">    ===", "> ***"]
        var state: UInt64 = 0x5155_4F54_4544_4546
        func next(below count: Int) -> Int {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return Int((z ^ (z >> 31)) % UInt64(count))
        }
        var differing: [String] = []
        for _ in 0..<1_500 {
            var lines = (0..<(2 + next(below: 6))).map { _ in shapes[next(below: shapes.count)] }
            if !lines[0].hasPrefix(">") { lines[0] = "> " + lines[0] }
            if next(below: 4) == 0 { lines.insert("> [!NOTE]", at: 0) }
            let quote = lines.joined(separator: "\n")
            if shape(quote + "\n\n[r]: /u\n[^1]: fn") != shape(quote) { differing.append(quote) }
        }
        XCTAssertEqual(differing, [], "\(differing.count) bodies read otherwise with a definition")
    }

    /// An underline under a quoted table (header over separator, as the
    /// block loop reads one) makes no heading: since v1.18 the body draws
    /// the table (`QuotedBodyLine.table`), and the line under its rows is
    /// what it is under a page table — `---` a rule, `===` text; never a
    /// heading of the whole table with a Contents entry (markdown-it: a
    /// table and a rule). Until v1.18 the body drew the table as its text,
    /// with the same no-heading rule. A title with no table above it stays
    /// a heading: a pipe alone, or a lazy line between header and separator
    /// (no table on the page either; markdown-it: a heading).
    func testAnUnderlineUnderAQuotedTableMakesNoHeading() {
        let table = "> | a | b |\n> |---|---|\n> | c | d |"
        let drawn = "table:[\"a\", \"b\"][[\"c\", \"d\"]]"
        let cases: [(String, [[String]], [String])] = [
            (table + "\n> ---", [[drawn, "rule"]], []),
            ("> text\n" + table + "\n> ---", [["text:text", drawn, "rule"]], []),
            ("> [!NOTE]\n" + table + "\n> ---", [[drawn, "rule"]], []),
            (table + "\n> ===", [[drawn, "text:==="]], []),
            ("> Title\n> ---", [["h2:Title"]], ["Title"]),
            ("> a | b\n> ---", [["h2:a | b"]], ["a | b"]),
            ("> | a | b |\nlazy\n> |---|---|\n> Title\n> ---",
             [["h2:| a | b |\nlazy\n|---|---|\nTitle"]], ["| a | b | lazy |---|---| Title"]),
        ]
        for (markdown, expected, toc) in cases {
            XCTAssertEqual(kinds(markdown), expected, markdown.debugDescription)
            XCTAssertEqual(ToCEntry.entries(of: parse(markdown)).map(\.title), toc, markdown.debugDescription)
            // Print reads the same rows (`printedQuotedBody`).
            let printedHeadings = contents(markdown).flatMap { renderer.printedQuotedBody($0) }.filter { line in
                if case .heading = line { return true }
                return false
            }
            XCTAssertEqual(printedHeadings.count, toc.count, "printed: " + markdown.debugDescription)
        }
        // With a definition and a note (fuzz pl1 #5178): no heading of the
        // table. The line without a pipe ends its rows (the page's
        // `tableEnd`), so "Title" is a paragraph of its own and `===` makes
        // IT a heading — as its page twin reads (a table, then a heading).
        // The cell's note is cited and numbered (v1.18 review, F4): its
        // reference carries the number (`numberedFootnoteMarker`).
        let defined = "> | h |\n> | - |\n> | c [^1] |\n> Title [a][r]\n> ===\n\n[r]: https://example.com/r\n[^1]: n"
        let numbered = "c [^\(MarkdownRenderer.numberedFootnoteMarker)1]"
        XCTAssertEqual(kinds(defined), [["table:[\"h\"][[\"\(numbered)\"]]", "h1:Title [a](<https://example.com/r>)"]])
        XCTAssertEqual(ToCEntry.entries(of: parse(defined)).map(\.title), ["Title [a](<https://example.com/r>)"],
                       defined.debugDescription)
        let twin = parse("| h |\n| - |\n| c [^1] |\nTitle [a][r]\n===\n\n[r]: https://example.com/r\n[^1]: n")
        XCTAssertEqual(ToCEntry.entries(of: twin).map(\.title), ["Title [a](<https://example.com/r>)"])
    }

    /// A paragraph after a quoted list item and a display formula is the
    /// body's own (the formula's `$$` line starts a block, as the page's
    /// `ListNesting.read` takes it), so an underline under it makes it a
    /// heading, as the page draws `- a⏎$$x$$⏎b⏎---` (the item's
    /// text went on through the formula and the underline drew a rule, or
    /// "b ===").
    func testAnUnderlineAfterAFormulaUnderAQuotedItemMakesAHeading() throws {
        let cases: [(String, [[String]])] = [
            ("> - a\n> $$x$$\n> b\n> ---", [["text:- a", "math:x", "h2:b"]]),
            ("> 1. a\n> $$x$$\n> b\n> ===", [["text:1. a", "math:x", "h1:b"]]),
            ("> - a\n> $$$$\n> b\n> ---", [["text:- a", "h2:b"]]),
            ("> - a\n> $$\n> x\n> $$\n> b\n> ---", [["text:- a", "math:x", "h2:b"]]),
        ]
        for (markdown, expected) in cases {
            XCTAssertEqual(kinds(markdown), expected, markdown.debugDescription)
            XCTAssertEqual(ToCEntry.entries(of: parse(markdown)).map(\.title), ["b"], markdown.debugDescription)
            XCTAssertTrue(QuoteBodyTwin.drawsAsThePage(markdown, theme: theme, headings: true), markdown.debugDescription)
        }
    }

    /// A display formula's line ends the quote's paragraph for the
    /// definitions pre-pass's reader too (`QuoteTip`, the quote branch's
    /// reading line by line): a lazy line after it is no part of the quote
    /// (`> $$x$$⏎lazy`: the formula, then "lazy", a paragraph of the
    /// page), and a definition after it is one. Earlier the
    /// reader took the formula line for paragraph text: "lazy" drawn in the
    /// quote, `[r]: /u` drawn as text and `[a][r]` left unresolved.
    func testAQuotedFormulaEndsTheParagraphForLazyLinesAndDefinitions() throws {
        for markdown in ["> $$x$$\nlazy", "> $$\n> x\n> $$\nlazy"] {
            let blocks = parse(markdown)
            XCTAssertEqual(blocks.count, 2, markdown.debugDescription)
            XCTAssertEqual(kinds(markdown), [["math:x"]], markdown.debugDescription)
            guard case .text(let lazy)? = blocks.last?.content else { return XCTFail(markdown.debugDescription) }
            XCTAssertEqual(String(lazy.characters), "lazy", markdown.debugDescription)
        }
        let defined = parse("> $$x$$\n> [r]: /u\n\nsee [a][r]")
        XCTAssertEqual(kinds("> $$x$$\n> [r]: /u\n\nsee [a][r]"), [["math:x"]])
        guard case .text(let see)? = defined.last?.content else { return XCTFail("no paragraph") }
        XCTAssertEqual(String(see.characters), "see a")
        XCTAssertEqual(see.runs.compactMap(\.link).map(\.absoluteString), ["/u"])
        // A formula's text line after it still goes on in the quote.
        XCTAssertEqual(kinds("> $$x$$\n> after"), [["math:x", "text:after"]])
        XCTAssertEqual(parse("> $$x$$\n> after").count, 1)
        // The `$$` lines are paired as the body pairs them (`mathOpening`'s
        // look-ahead): a lone `$$` whose next `$$` line has text after it is
        // text, and that line opens a block itself — a definition after its
        // closing line is one; after a lone `$$` left open, text.
        let reopened = "> $$\n> $$r\n> x\n> $$\n> [r]: /u\n\nsee [a][r]"
        XCTAssertEqual(kinds(reopened), [["text:$$", "math:r\nx"]])
        guard case .text(let resolved)? = parse(reopened).last?.content else { return XCTFail("no paragraph") }
        XCTAssertEqual(String(resolved.characters), "see a")
        let leftOpen = "> $$\n> $$r\n> x\n> $$\n> $$\n> [r]: /u\n\nsee [a][r]"
        XCTAssertEqual(kinds(leftOpen).first?.last.map { $0.hasPrefix("text:$$") && $0.hasSuffix("[r]: /u") }, true,
                       "\(kinds(leftOpen))")
        guard case .text(let unresolved)? = parse(leftOpen).last?.content else { return XCTFail("no paragraph") }
        XCTAssertEqual(String(unresolved.characters), "see [a][r]")
    }

    /// A link definition inside a quoted `$$` block that a later line of its
    /// group closes is the formula's text, a blank quote line before it or
    /// not, as the page's `$$⏎⏎[r]: /u⏎$$` is the formula "[r]: /u":
    /// `[a][r]` stays as written (the pre-pass reads ahead
    /// for the closer once per block, `DefinitionPlacement
    /// .readQuotedFormulaAhead`). Until then a blank line ended the
    /// paragraph the pre-pass saw, so it took the definition: "a" linked to
    /// /u and the quote drew an empty box (an alert an empty alert), or only
    /// "y". Without a closer in the group it is a definition, the `$$` text.
    func testADefinitionInAQuotedFormulaAcrossABlankLineIsTheFormulas() throws {
        let closed = ["> $$\n>\n> [r]: /u\n> $$", "> $$\n> [r]: /u\n> $$", "> [!NOTE]\n> $$\n>\n> [r]: /u\n> $$",
                      "> $$\n>\n> [r]: /u\n> y\n> $$", "> $$\n> x\n>\n> [r]: /u\n> $$",
                      "> $$\n>\n> [r]: /u\n>\n> [r]: /v\n> $$", "> $$\n>\n> [r]: /u $$"]
        for quote in closed {
            let markdown = "[a][r]\n\n" + quote
            guard case .text(let first)? = parse(markdown).first?.content else { XCTFail(quote.debugDescription); continue }
            XCTAssertEqual(String(first.characters), "[a][r]", quote.debugDescription)
            XCTAssertEqual(first.runs.compactMap(\.link), [], quote.debugDescription)
            let body = try XCTUnwrap(kinds(markdown).first, quote)
            XCTAssertEqual(body.filter { $0.hasPrefix("math:") }.count, 1, "\(quote.debugDescription): \(body)")
            XCTAssertEqual(body.filter { $0.hasPrefix("text:") }, [], "\(quote.debugDescription): \(body)")
            XCTAssertTrue(body.first { $0.hasPrefix("math:") }?.contains("[r]: /u") == true, "\(body)")
            XCTAssertTrue(QuoteBodyTwin.drawsAsThePage(quote, theme: theme, headings: true), quote.debugDescription)
        }
        // No closer in the group: a definition, the `$$` drawn as text.
        for quote in ["> $$\n>\n> [r]: /u", "> [!NOTE]\n> $$\n>\n> [r]: /u", "> $$\n>\n> [r]: /u\n\n> $$",
                      "> $$\n>\n> [r]: /u\n> $$ tail"] {
            let markdown = quote + "\n\n[a][r]"
            let last = try XCTUnwrap(lastText(markdown), quote)
            XCTAssertEqual(last.text, "a", quote.debugDescription)
            XCTAssertEqual(last.links, ["/u"], quote.debugDescription)
            XCTAssertEqual(kinds(markdown).first?.first, "text:$$", quote.debugDescription)
        }
    }

    /// A FOOTNOTE definition inside a quoted `$$` block that a later line of
    /// its group closes is the formula's text too, as a link definition is
    /// (above) and as the page's `$$⏎[^1]: y⏎$$` is the formula "[^1]: y":
    /// no note is listed and `x[^1]` stays as written. A footnote definition
    /// may interrupt a paragraph, so the pre-pass asks about the block's own
    /// paragraph lines too, not only after a blank line (else,
    /// as for a link above, the note was taken, "x¹" linked to it,
    /// and the quote drawn empty). Without a closer in the group it is a
    /// note, as on the page.
    func testAFootnoteDefinitionInAQuotedFormulaIsTheFormulas() throws {
        // The page's twin: the control.
        let page = parse("x[^1]\n\n$$\n[^1]: y\n$$")
        XCTAssertFalse(page.contains(where: \.isFootnoteList))
        let closed = ["> $$\n> [^1]: y\n> $$", "> $$\n>\n> [^1]: y\n> $$", "> [!NOTE]\n> $$\n> [^1]: y\n> $$",
                      "> $$\n> x\n> [^1]: y\n> $$", "> $$\n> [^1]: y $$"]
        for quote in closed {
            let markdown = "x[^1]\n\n" + quote
            let blocks = parse(markdown)
            guard case .text(let first)? = blocks.first?.content else { XCTFail(quote.debugDescription); continue }
            XCTAssertEqual(String(first.characters), "x[^1]", quote.debugDescription)
            XCTAssertFalse(blocks.contains(where: \.isFootnoteList), quote.debugDescription)
            let body = try XCTUnwrap(kinds(markdown).first, quote)
            XCTAssertEqual(body.filter { $0.hasPrefix("math:") }.count, 1, "\(quote.debugDescription): \(body)")
            XCTAssertEqual(body.filter { $0.hasPrefix("text:") }, [], "\(quote.debugDescription): \(body)")
            XCTAssertTrue(body.first { $0.hasPrefix("math:") }?.contains("[^1]: y") == true, "\(body)")
            XCTAssertTrue(QuoteBodyTwin.drawsAsThePage(quote, theme: theme, headings: true), quote.debugDescription)
        }
        // No closer in the group: a note, the `$$` drawn as text.
        for quote in ["> $$\n> [^1]: y", "> [!NOTE]\n> $$\n> [^1]: y", "> $$\n> [^1]: y\n\n> $$"] {
            let markdown = "x[^1]\n\n" + quote
            let blocks = parse(markdown)
            guard case .text(let first)? = blocks.first?.content else { XCTFail(quote.debugDescription); continue }
            XCTAssertNotEqual(String(first.characters), "x[^1]", quote.debugDescription)
            XCTAssertTrue(blocks.contains(where: \.isFootnoteList), quote.debugDescription)
            XCTAssertEqual(kinds(markdown).first?.first, "text:$$", quote.debugDescription)
        }
    }

    /// The closer is looked for once per quoted `$$` block, never again for
    /// each later line that could be a definition: a block of many blank
    /// lines and definitions costs linear time, closed and left open.
    func testReadingAheadForAQuotedFormulasCloserIsLinear() {
        for closed in [true, false] {
            let cost = CostScaling.compare(small: 150, limit: 24) { count in
                let inside = (0..<count).flatMap { [">", "> [r\($0)]: /u"] }
                let markdown = (["> $$"] + inside + (closed ? ["> $$"] : ["", "> $$x$$"])).joined(separator: "\n")
                return { _ = MarkdownBlockParser(theme: self.theme).parse(markdown) }
            }
            XCTAssertLessThan(cost.ratio, 24, "\(closed ? "closed" : "open") block: \(cost)")
        }
    }

    /// A lazy line shaped like an underline keeps its text as written: it
    /// goes onto the paragraph line above it (a soft break, as the body's
    /// join draws it), so a code span or a formula across it holds it
    /// unchanged (`> \`a⏎===⏎> b\`` is the code "a === b", markdown-it-py and
    /// the release). Before the fix the line was escaped, and the code span showed
    /// "a \=== b", a formula `a \= b`. After a hard break or an alert's
    /// marker it is still a line of its own, escaped, drawn "===".
    func testALazyUnderlineShapeKeepsItsTextInAQuote() throws {
        XCTAssertEqual(try drawn("> `a\n===\n> b`").map(\.text), ["a === b"])
        XCTAssertEqual(try drawn("> > `a\n> ===\n> > b`").map(\.text), ["a === b"])
        for (markdown, body) in [("> $a\n=\n> b$", "$a =\nb$"), ("> `a\n--\n> b`", "`a --\nb`"),
                                 ("> - `a\n===\n>   b`", "- `a ===\n  b`")] {
            XCTAssertEqual(contents(markdown), [body], markdown.debugDescription)
        }
        XCTAssertEqual(kinds("> a\n===\n> # h"), [["text:a ===", "h1:h"]])
        XCTAssertEqual(ToCEntry.entries(of: parse("x\n\n> a\n===\n> # h")).map(\.sourceLine), [4])
        XCTAssertEqual(try drawn("> a  \n===").map(\.text), ["a", "==="])
        XCTAssertEqual(contents("> [!NOTE]\n==="), ["\\==="])
        // A hard break the lazy line ends with stays one (dropped
        // with its trailing spaces, `> a⏎===  ⏎> b` drew "a === b"); a
        // backslash break was kept already.
        for markdown in ["> a\n===  \n> b", "> > a\n> ===  \n> > b", "> a\n===\\\n> b"] {
            XCTAssertEqual(try drawn(markdown).map(\.text), ["a ===", "b"], markdown.debugDescription)
        }
        XCTAssertEqual(try drawn("> a\n--  \n> b").map(\.text), ["a --", "b"])
    }

    /// Dashes in a quote with a list (markdown-it-py): left of an item's
    /// text a rule (`> - a⏎> ---`: `<ul><li>a</li></ul><hr />`; `> - a⏎>⏎>
    /// ␣␣b⏎> ---`: the item's two paragraphs, then `<hr />`); at the item's
    /// text under its first line a heading row (`> - a⏎>   ---`:
    /// `<li><h2>a</h2></li>`, `===` alike), under its later paragraph that
    /// paragraph as its heading (`<li><p>a</p><h2>b</h2></li>`); under a
    /// paragraph after the list a heading of the body (`> - a⏎>⏎> b⏎> ---`:
    /// `<h2>b</h2>`). `===` left of the item's text goes on with it (`> -
    /// a⏎> ===`: `<li>a ===</li>`).
    func testDashesInAQuotedList() throws {
        let cases: [(String, [[String]])] = [
            ("> - a\n> ---", [["text:- a", "rule"]]),
            ("> - a\n>\n>   b\n> ---", [["text:- a", "blank", "text:b", "rule"]]),
            ("> - a\n>\n>   b\n>   ---", [["text:- a", "blank", "h2:b"]]),
            ("> - a\n>\n> b\n> ---", [["text:- a", "blank", "h2:b"]]),
            ("> - a\n> ===", [["text:- a ==="]]),
        ]
        for (markdown, expected) in cases {
            XCTAssertEqual(kinds(markdown), expected, markdown.debugDescription)
        }
        XCTAssertEqual(try drawn("> - a\n>   ---").map(\.text), ["• a"])
        XCTAssertEqual(try font(of: "a", in: "> - a\n>   ---").pointSize, renderer.headerFontSize(level: 2),
                       accuracy: 0.01)
        XCTAssertEqual(try font(of: "a", in: "> - a\n>   ===").pointSize, renderer.headerFontSize(level: 1),
                       accuracy: 0.01)
        let owned = try drawn("> - a\n>\n>   b\n>   ---")
        XCTAssertEqual(owned.map(\.text), ["• a", "b"])
        let twin = try drawn("> - a\n>\n>   b")
        XCTAssertEqual(owned.last?.x ?? 0, twin.last?.x ?? -1, accuracy: 0.5)
    }

    /// A quoted heading is listed in Contents, in document order, as a
    /// heading a list item owns is: a leaf under the section that holds its
    /// quote (`outlineLevel`), no section of its own (no copy button, no
    /// section to copy), its line the line its title starts on — in a
    /// quote, an alert (after its marker line), a nested quote, a Setext
    /// heading's first title line. Its id names the quote's row and its
    /// place there (`QuotedHeadings.id`).
    func testAQuotedHeadingIsListedInContents() throws {
        let markdown = "# Top\n\n> ## Quoted\n> text\n\n## Next\n\n> [!NOTE]\n> # In alert\n\n> > ### Deep\n\n"
            + "> x\n>\n> Set\n> ext\n> ===\n\n- item\n\n  > #### In item"
        let blocks = parse(markdown)
        let entries = ToCEntry.entries(of: blocks)
        XCTAssertEqual(entries.map(\.title), ["Top", "Quoted", "Next", "In alert", "Deep", "Set ext", "In item"])
        XCTAssertEqual(entries.map(\.level), [1, 2, 2, 1, 3, 1, 4])
        XCTAssertEqual(entries.map(\.opensSection), [true, false, true, false, false, false, false])
        XCTAssertEqual(entries.map(\.outlineLevel), [1, 2, 2, 3, 3, 3, 4])
        let lines = markdown.components(separatedBy: "\n")
        XCTAssertEqual(entries.map { lines[$0.sourceLine] },
                       ["# Top", "> ## Quoted", "## Next", "> # In alert", "> > ### Deep", "> Set", "  > #### In item"])
        let quoted = try XCTUnwrap(QuotedHeadings.split(entries[1].id))
        XCTAssertEqual(quoted.index, 0)
        XCTAssertEqual(blocks.first { $0.id == quoted.block }.map { block -> Bool in
            if case .blockquote = block.content { return true }
            return false
        }, true)
        XCTAssertNil(QuotedHeadings.split(entries[0].id), "a heading block's id is its own")
        XCTAssertNil(SectionExtractor.extractSection(from: markdown, entry: entries[1], blocks: blocks))
        XCTAssertEqual(SectionBounds.sections(of: blocks).count, 2, "Top and Next only")
        // A quote without a heading is never read for one (a byte scan).
        XCTAssertFalse(QuotedHeadings.mayHoldHeading("plain\n- item\n\ntext"))
        XCTAssertTrue(QuotedHeadings.mayHoldHeading("a\n==="))
        XCTAssertTrue(QuotedHeadings.mayHoldHeading("- ## h"))
        // An HTML heading (1.18, K40), either case; not `<hr>`, `<h7>`, `<p>`.
        XCTAssertTrue(QuotedHeadings.mayHoldHeading("a\n<h2>Title</h2>"))
        XCTAssertTrue(QuotedHeadings.mayHoldHeading("<H6 id=\"x\">T</H6>"))
        XCTAssertTrue(QuotedHeadings.mayHoldHeading("<<h1>T</h1>"))
        XCTAssertFalse(QuotedHeadings.mayHoldHeading("<hr>\n<h7>T</h7>\n<p>x</p>\n<h>"))
    }

    /// A quoted heading's line is the parser's (constraint 15): the line its
    /// title is written on, wherever the body leaves out or merges lines
    /// above it — blank `>` lines before the text, a comment, a run of blank
    /// lines, the alert's marker and a blank line after it, a definition
    /// taken out, a paragraph whose reference the parser inlined (its lines
    /// joined) — and a Setext heading's first title line. Before the fix the line
    /// was the quote's first line plus the body's index, so a Contents click
    /// with Source Edit on scrolled the editor one to two lines too high.
    func testAQuotedHeadingsLineIsTheLineItIsWrittenOn() {
        let cases: [(String, String)] = [
            ("x\n\n>\n> # h", "> # h"),
            ("x\n\n> [!NOTE]\n>\n> # h", "> # h"),
            ("x\n\n>\n>\n> text\n> # h", "> # h"),
            ("x\n\n> text\n>\n>\n> # h", "> # h"),
            ("x\n\n> <!-- c -->\n> # h", "> # h"),
            ("x\n\n> a\n> <!--\n> c\n> -->\n>\n>\n> b\n> # h", "> # h"),
            ("x\n\n> [r]: https://e.com\n> # h", "> # h"),
            ("x\n\n> see [a\n> b][r]\n> c  \n> d\n>\n> # h\n\n[r]: https://e.com", "> # h"),
            ("x\n\n>\n> text\n>\n> Set\n> ext\n> ---\n> # h", "> Set"),
            ("x\n\n> > a\n> >\n> >\n> > ## h", "> > ## h"),
            // A body whose group ends in lines it leaves out (blank lines, a
            // comment, a nested quote after them), with a reference the
            // parser inlines: the body's lines and their source lines are
            // trimmed by one rule (the heading took the old offset,
            // one line high), an alert's too, its first line's joined lines
            // (`alertFirstLine`) none of the body's.
            ("x\n\n> a\n>\n>\n> # h\n> see [r]\n>\n\n[r]: /u", "> # h"),
            ("x\n\n> [!NOTE]\n> a\n>\n>\n> # h\n> see [r]\n>\n\n[r]: /u", "> # h"),
            ("x\n\n> a\n>\n> # h\n> see [r]\n> <!-- c -->\n\n[r]: /u", "> # h"),
            ("x\n\n> a\n>\n>\n> # h\n> see [r]\n>\n> > n\n\n[r]: /u", "> # h"),
            ("x\n\n> [!NOTE]\n>     ```\n>     x\n>     ```\n>\n> # h\n> see [r]\n\n[r]: /u", "> # h"),
            // An alert whose body starts with lines the body leaves out
            // (white space that is no blank line, U+00A0 / U+3000): the
            // heading's line counts from the first line it keeps (not
            // from the body's first line, one or two lines high).
            ("x\n\n> [!NOTE]\n>     \u{00A0}\n> # h", "> # h"),
            ("x\n\n> [!NOTE]\n>     \u{00A0}\n>     \u{00A0}\n> # h", "> # h"),
            ("x\n\n> [!NOTE]\n>     \u{3000}\n> # h", "> # h"),
            ("x\n\n> [!NOTE]\n>     \u{3000}\n> a\n> # h", "> # h"),
        ]
        for (markdown, line) in cases {
            let lines = markdown.components(separatedBy: "\n")
            let blocks = parse(markdown)
            let entries = ToCEntry.entries(of: blocks)
            XCTAssertEqual(entries.first.map { lines[$0.sourceLine] }, line, markdown.debugDescription)
            for block in blocks {
                guard case .blockquote(let body, _) = block.content else {
                    if case .alert(_, let body) = block.content {
                        XCTAssertEqual(block.bodySourceLines?.count, body.components(separatedBy: "\n").count)
                    }
                    continue
                }
                XCTAssertEqual(block.bodySourceLines?.count, body.components(separatedBy: "\n").count,
                               markdown.debugDescription)
            }
        }
        let setext = ToCEntry.entries(of: parse("x\n\n>\n> text\n>\n> Set\n> ext\n> ---\n> # h"))
        XCTAssertEqual(setext.map(\.sourceLine), [5, 8])
    }

    /// An alert's first line joins the lines after it while each may be
    /// more of its text (`alertFirstLine`), and asks of each appended line
    /// only whether it holds a backtick (a code span or fence may start
    /// there): the whole joined line scanned on every pass was
    /// quadratic (`> [!NOTE]⏎>     ```` then 8 000 indented lines: 16 s).
    /// Work, not the clock: the cost ratio of 8 times the lines.
    func testAnAlertsFirstLineJoinIsLinear() {
        for closed in [true, false] {
            let cost = CostScaling.compare(small: 250, limit: 24) { count in
                let lines = (0..<count).map { ">     line \($0)" }
                let markdown = (["> [!NOTE]", ">     ```"] + lines + (closed ? [">     ```"] : [])).joined(separator: "\n")
                return { _ = MarkdownBlockParser(theme: self.theme).parse(markdown) }
            }
            XCTAssertLessThan(cost.ratio, 24, "\(closed ? "closed" : "open") fence: \(cost)")
        }
    }

    /// In-document links reach a quoted heading by GitHub's id, counted in
    /// document order with the document's other headings (`Intro`, a
    /// quoted `Intro`, `Intro` are `intro`, `intro-1`, `intro-2`), from its
    /// rendered title (`headingAnchorText`: `**Bold** title` is
    /// `bold-title`, a Setext title's line break dropped).
    func testALinkReachesAQuotedHeading() throws {
        let markdown = "# Intro\n\n> # Intro\n\n# Intro\n\n> [!TIP]\n> ## **Bold** title\n\n> Alpha\n> Beta\n> ---"
        let blocks = parse(markdown)
        let headings = HeadingAnchors.headings(of: blocks, renderer: renderer)
        XCTAssertEqual(HeadingAnchors.ids(for: headings.map(\.text)), ["intro", "intro-1", "intro-2", "bold-title",
                                                                       "alphabeta"])
        for (fragment, index) in [("intro-1", 1), ("bold-title", 3), ("alphabeta", 4)] {
            guard case .heading(let id) = HeadingAnchors.target(forFragment: fragment, in: headings) else {
                return XCTFail(fragment)
            }
            XCTAssertEqual(id, headings[index].id, fragment)
            XCTAssertNotNil(QuotedHeadings.split(id), fragment)
        }
    }

    /// Where a jump to a quoted heading lands: its line in the quote's row,
    /// found in the string the row's text view holds (the converter keeps
    /// `QuotedHeadingAttribute`), at the top of the content area as a
    /// heading lands, no landing mark.
    func testAJumpFindsAQuotedHeadingsLine() throws {
        let markdown = "> intro\n>\n> # One\n> text\n>\n> - a\n>   ## Two\n> - ### Three"
        let blocks = parse(markdown)
        let measured = BlockHeightMeasurer.measure(blocks: blocks, theme: theme, fontScale: 1, contentWidth: 700,
                                                   math: nil)
        let shown = try XCTUnwrap(measured.converted[blocks[0].id])
        let text = shown.string as NSString
        for (index, title) in ["One", "Two", "Three"].enumerated() {
            let start = try XCTUnwrap(QuotedHeadings.start(of: index, in: shown), title)
            XCTAssertEqual(text.substring(from: start).trimmingCharacters(in: .whitespaces).hasPrefix(
                index == 2 ? "• Three" : title), true, title)
        }
        XCTAssertNil(QuotedHeadings.start(of: 3, in: shown))
        XCTAssertEqual(QuotedHeadings.of(blocks[0]).map(\.title), ["One", "Two", "Three"])
        let row = NSRect(x: 0, y: 100, width: 700, height: 300)
        let line = NSRect(x: 0, y: 180, width: 700, height: 20)
        XCTAssertEqual(FootnoteAim.heading(0).contentTop(rowRect: row, spacingAbove: 0, visibleHeight: 500,
                                                         line: line).target, 180)
        XCTAssertFalse(FootnoteAim.heading(0).marksLanding)
        XCTAssertTrue(FootnoteAim.note(1).marksLanding)
    }

    /// A heading's line is the heading's whatever it holds: made only of a
    /// formula, or opened by one, it is as tall as the same heading in text,
    /// keeps the pair's air above it and its place for a jump
    /// (`BlockTextConverter.HeadingLine`) — in a quote and on the page.
    /// Before the fix `> ## $x$` measured 20 where `> ## a` measured 34 (the line
    /// TextKit's default 12 pt font's, sized by the image), and after text
    /// the heading lost its air.
    func testAHeadingOfFormulasIsAsTallAsAHeadingOfText() throws {
        let math = MathRendering(inlineImage: { _, _, size in NSImage(size: NSSize(width: 2 * size, height: size)) },
                                 displayHeight: { _, _, _ in 40 })
        func measured(_ markdown: String) -> (heights: [CGFloat], lines: [CGFloat], string: NSAttributedString?) {
            let blocks = parse(markdown)
            let measured = BlockHeightMeasurer.measure(blocks: blocks, theme: theme, fontScale: 1, contentWidth: 700,
                                                       math: math)
            let string = blocks.first.flatMap { measured.converted[$0.id] }
            var lines: [CGFloat] = []
            if let string, let layout = DrawnLines.laidOut(string, width: 700).layoutManager {
                layout.enumerateLineFragments(forGlyphRange: NSRange(location: 0, length: layout.numberOfGlyphs)) {
                    rect, _, _, _, _ in lines.append(rect.height)
                }
            }
            return (measured.table.heights, lines, string)
        }
        for (formula, text) in [("> ## $x$", "> ## a"), ("## $x$", "## a"), ("# $x$", "# a"),
                                ("> text\n>\n> ## $x$\n> more", "> text\n>\n> ## a\n> more"),
                                ("> text\n>\n> ### $x$ and $y$\n> more", "> text\n>\n> ### a and b\n> more"),
                                ("> - a\n>\n> ## $x$", "> - a\n>\n> ## a")] {
            let shown = measured(formula), twin = measured(text)
            XCTAssertEqual(shown.heights, twin.heights, formula.debugDescription)
            XCTAssertEqual(shown.lines, twin.lines, formula.debugDescription)
        }
        let quoted = try XCTUnwrap(measured("> text\n>\n> ## $x$ end").string)
        let start = try XCTUnwrap(QuotedHeadings.start(of: 0, in: quoted))
        XCTAssertNotNil(quoted.attribute(.attachment, at: start, effectiveRange: nil), "the formula opens the heading")
    }

    /// A quoted heading's formula takes the heading's line and mark because
    /// it is a heading's, at every level: an h6 is as large as the body's
    /// text, so a size test left `> a⏎>⏎> ###### $x$` without its mark (a
    /// Contents jump found nothing), its air and its line (8.10 pt).
    /// A formula that does not typeset, drawn as its italic source, keeps
    /// them too, in its own face. At several zooms: as tall as the heading
    /// in text, line by line, and as its twin without the blank line.
    func testEveryLevelsHeadingOfFormulasKeepsItsMarkAndLine() throws {
        let math = MathRendering(inlineImage: { latex, _, size in
                                    latex.contains("bad") ? nil : NSImage(size: NSSize(width: 2 * size, height: size))
                                 },
                                 displayHeight: { _, _, _ in 40 })
        func measured(_ markdown: String, zoom: CGFloat) -> (heights: [CGFloat], lines: [CGFloat], string: NSAttributedString?) {
            let blocks = parse(markdown)
            let measured = BlockHeightMeasurer.measure(blocks: blocks, theme: theme, fontScale: zoom, contentWidth: 700,
                                                       math: math)
            let string = blocks.first.flatMap { measured.converted[$0.id] }
            var lines: [CGFloat] = []
            if let string, let layout = DrawnLines.laidOut(string, width: 700).layoutManager {
                layout.enumerateLineFragments(forGlyphRange: NSRange(location: 0, length: layout.numberOfGlyphs)) {
                    rect, _, _, _, _ in lines.append(rect.height)
                }
            }
            return (measured.table.heights, lines, string)
        }
        for zoom in [1, 1.25, 1.5, 2] as [CGFloat] {
            for level in 1...6 {
                let hashes = String(repeating: "#", count: level), label = "h\(level) at \(zoom)"
                let formula = measured("> a\n>\n> \(hashes) $x$", zoom: zoom)
                let text = measured("> a\n>\n> \(hashes) a", zoom: zoom)
                XCTAssertEqual(formula.heights, text.heights, label)
                XCTAssertEqual(formula.lines, text.lines, label)
                XCTAssertEqual(formula.heights, measured("> a\n> \(hashes) $x$", zoom: zoom).heights, label)
                let string = try XCTUnwrap(formula.string, label)
                let start = try XCTUnwrap(QuotedHeadings.start(of: 0, in: string), label)
                XCTAssertNotNil(string.attribute(.attachment, at: start, effectiveRange: nil), label)
            }
            let literal = measured("> a\n>\n> ## $\\badcmd$", zoom: zoom)
            XCTAssertEqual(literal.heights, measured("> a\n> ## $\\badcmd$", zoom: zoom).heights, "\(zoom)")
            let string = try XCTUnwrap(literal.string)
            let start = try XCTUnwrap(QuotedHeadings.start(of: 0, in: string), "\(zoom)")
            XCTAssertNil(string.attribute(.attachment, at: start, effectiveRange: nil))
            let font = try XCTUnwrap(string.attribute(.font, at: start, effectiveRange: nil) as? NSFont)
            XCTAssertTrue(font.fontDescriptor.symbolicTraits.contains(.italic), "the literal keeps its face")
        }
    }

    /// A display formula right next to a quoted heading is a formula and the
    /// heading a heading, as on the page (`$$x$$⏎# h`): the heading ends the
    /// formula's paragraph, so the pair measures as its twin with blank lines
    /// between, at every zoom. Earlier the formula's paragraph ran
    /// over the heading to the next blank line, was no paragraph of formulas,
    /// and the formula became inline text (the twins: 8 pt lower at
    /// 100 %). A paragraph of a formula and text stays text, a heading next
    /// to it or not.
    func testAFormulaNextToAQuotedHeadingIsAFormula() throws {
        let math = MathRendering(inlineImage: { _, _, size in NSImage(size: NSSize(width: 2 * size, height: size)) },
                                 displayHeight: { _, _, _ in 40 })
        func heights(_ markdown: String, zoom: CGFloat) -> [CGFloat] {
            BlockHeightMeasurer.measure(blocks: parse(markdown), theme: theme, fontScale: zoom, contentWidth: 700,
                                        math: math).table.heights
        }
        for (tight, loose, expected) in [
            ("> $$x^2$$\n> ## H\n> text", "> $$x^2$$\n>\n> ## H\n>\n> text", ["math:x^2", "h2:H", "text:text"]),
            ("> text\n> ## H\n> $$x^2$$", "> text\n>\n> ## H\n>\n> $$x^2$$", ["text:text", "h2:H", "math:x^2"]),
            ("> # A\n> $$x$$\n> $$y$$\n> # B", "> # A\n>\n> $$x$$\n> $$y$$\n>\n> # B", ["h1:A", "math:x", "math:y", "h1:B"]),
            ("> ###### H\n> $$\n> x\n> $$\n> ###### K", "> ###### H\n>\n> $$\n> x\n> $$\n>\n> ###### K",
             ["h6:H", "math:x", "h6:K"]),
            ("> [!NOTE]\n> $$x$$\n> ### H", "> [!NOTE]\n> $$x$$\n>\n> ### H", ["math:x", "h3:H"]),
        ] {
            XCTAssertEqual(kinds(tight), [expected], tight.debugDescription)
            XCTAssertEqual(kinds(loose).map { $0.filter { $0 != "blank" } }, [expected], loose.debugDescription)
            for zoom in [1, 1.5, 2] as [CGFloat] {
                XCTAssertEqual(heights(tight, zoom: zoom), heights(loose, zoom: zoom), "\(tight.debugDescription) at \(zoom)")
            }
        }
        // The one reader of a body's formula lines (references in them are
        // kept as written) reads them so: as the page, a formula line after
        // text or before it is a formula (earlier the
        // paragraph's text).
        XCTAssertEqual(MarkdownRenderer.displayFormulaLines(["$$x$$", "# h", "text"]), [0])
        XCTAssertEqual(MarkdownRenderer.displayFormulaLines(["a", "$$x$$", "## h", "$$\\frac{a}{b}", "$$"]), [1, 3, 4])
        XCTAssertEqual(MarkdownRenderer.displayFormulaLines(["# h", "$$x$$", "text"]), [1])
        XCTAssertEqual(kinds("> # h\n> $$x$$\n> text"), [["h1:h", "math:x", "text:text"]])
    }

    /// A quote's or an alert's display formula is what the page draws for
    /// the body's lines (`QuoteBodyTwin`: the page's parse of them without
    /// their `> `), read by the page's own reading (`BodyFormulaReader`):
    /// - a closed `$$` block's lines are the formula's, never code, however
    ///   far they are indented (else `> $$⏎>     x^2⏎> $$` drew
    ///   text, a code box and text; the page a formula), and an
    ///   unclosed `$$` is paragraph text that goes on as the page's does;
    /// - a one-line `$$…$$` is a formula next to text, before it, after it
    ///   and between two lines of it (item A: until then the paragraph's
    ///   inline formula), and a paragraph line with more after `$$` is text;
    /// - so a formula before a Setext title is no part of the title (item
    ///   4: `> $$x$$⏎> Title⏎> ===` was the h1 "$$x$$ Title"), and after the
    ///   title's text the underline is the line after a formula: `---` a
    ///   rule, `===` text, as on the page;
    /// - inside a fence it is the fence's code (constraint 5).
    /// In a quote, a nested quote, an alert and a quoted list item.
    func testADisplayFormulaInAQuoteIsThePages() {
        let cases: [(String, [String])] = [
            // A closed block, its lines indented.
            ("> $$\n>     x^2\n> $$", ["math:x^2"]),
            ("> a\n>\n> $$\n>     x^2\n> $$", ["text:a", "blank", "math:x^2"]),
            ("> $$\n>     \\frac{a}{b}\n>     + c\n> $$", ["math:\\frac{a}{b}\n    + c"]),
            ("> > $$\n> >     x\n> > $$", ["math:x"]),
            ("> [!NOTE]\n> $$\n>     x\n> $$", ["math:x"]),
            ("> - a\n>\n>   $$\n>       x\n>   $$", ["text:- a", "blank", "math:x"]),
            ("> $$\n> x\n> y$$\n>     code", ["math:x\ny", "code:code"]),
            ("> $$x$$\n>     code", ["math:x", "code:code"]),
            // An unclosed `$$`: the page's paragraph text.
            ("> $$\n>     code\n> a", ["text:$$ code a"]),
            ("> > $$\n> >     code\n> > a", ["text:$$ code a"]),
            ("> [!NOTE]\n> $$\n>     code\n> a", ["text:$$ code a"]),
            ("> - $$\n>       code\n>   a", ["text:- $$ code a"]),
            // Inside a fence: code.
            ("> ```\n> $$\n>     x\n> $$\n> ```", ["code:$$/    x/$$"]),
            // A one-line formula next to text.
            ("> $$x^2$$\n> text", ["math:x^2", "text:text"]),
            ("> text\n> $$x^2$$", ["text:text", "math:x^2"]),
            ("> a\n> $$x^2$$\n> b", ["text:a", "math:x^2", "text:b"]),
            ("> > $$x^2$$\n> > text", ["math:x^2", "text:text"]),
            ("> > a\n> > $$x^2$$\n> > b", ["text:a", "math:x^2", "text:b"]),
            ("> [!NOTE]\n> $$x^2$$\n> text", ["math:x^2", "text:text"]),
            ("> [!TIP]\n> text\n> $$x^2$$", ["text:text", "math:x^2"]),
            ("> [!NOTE]\n> a\n> $$x^2$$\n> b", ["text:a", "math:x^2", "text:b"]),
            ("> - a\n> $$x^2$$\n> b", ["text:- a", "math:x^2", "text:b"]),
            ("> Text\n> $$\n> x\n> $$", ["text:Text", "math:x"]),
            ("> $$\n> x\n>\n> y\n> $$", ["math:x\n\ny"]),
            ("> $$x$$ $$y$$", ["text:$$x$$ $$y$$"]),
            // Beside a Setext title.
            ("> $$x$$\n> Title\n> ===", ["math:x", "h1:Title"]),
            ("> $$x$$\n> Title\n> ---", ["math:x", "h2:Title"]),
            ("> Title\n> $$x$$\n> ---", ["text:Title", "math:x", "rule"]),
            ("> Title\n> $$x$$\n> ===", ["text:Title", "math:x", "text:==="]),
        ]
        for (markdown, expected) in cases {
            XCTAssertEqual(kinds(markdown), [expected], markdown.debugDescription)
            XCTAssertTrue(QuoteBodyTwin.drawsAsThePage(markdown, theme: theme), markdown.debugDescription)
        }
        // The page's own reading of the item-4 twins, which the quote's are
        // (its rule a text row of box-drawing dashes).
        func page(_ markdown: String) -> [String] {
            parse(markdown).map { block in
                switch block.content {
                case .mathBlock(let latex): return "math:" + latex
                case .heading(let level, let title, _): return "h\(level):" + title
                case .text(let text):
                    let characters = String(text.characters)
                    return !characters.isEmpty && characters.allSatisfy({ $0 == "\u{2500}" }) ? "rule" : "text:" + characters
                default: return "other"
                }
            }
        }
        XCTAssertEqual(page("Title\n$$x$$\n---"), ["text:Title", "math:x", "rule"])
        XCTAssertEqual(page("$$x$$\nTitle\n==="), ["math:x", "h1:Title"])
    }

    /// A jump to a quoted heading aims at its text, not at the air above it
    /// (`QuotedHeadings.landingLine`): from the aimed top to the heading's
    /// baseline is what it is for the same heading at the body's top (no
    /// air), as a page heading's text lands at the content top — under
    /// text, a list, code, at 100 % and 200 %, in both spacings. Before the fix
    /// the line fragment's top, its air included, landed an h2 under text
    /// about 35 pt lower.
    func testAJumpToAQuotedHeadingLandsOnItsText() throws {
        for spacing in BodySpacing.allCases {
            for zoom in [1.0, 2.0] as [CGFloat] {
                let renderer = MarkdownRenderer(theme: theme.withSpacing(spacing), fontScale: zoom)
                /// The aimed line, the heading's fragment and baseline.
                func aim(_ body: String) throws -> (aimed: NSRect, fragment: NSRect, baseline: CGFloat) {
                    let view = DrawnLines.laidOut(DrawnLines.viewString(renderer.renderQuotedBody(body)))
                    let layout = try XCTUnwrap(view.layoutManager), storage = try XCTUnwrap(view.textStorage)
                    let start = try XCTUnwrap(QuotedHeadings.start(of: 0, in: storage), body)
                    let aimed = try XCTUnwrap(QuotedHeadings.landingLine(at: start, in: layout, storage: storage))
                    let glyph = layout.glyphIndexForCharacter(at: start)
                    let fragment = layout.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
                    return (aimed, fragment, fragment.minY + layout.location(forGlyphAt: glyph).y)
                }
                let top = try aim("## Title")
                XCTAssertEqual(top.aimed.minY, top.fragment.minY, "\(spacing) @\(zoom)")
                for body in ["Text above it.\n\n## Title\nmore", "Text\n## Title", "- a\n- b\n\n## Title",
                             "```\ncode\n```\n## Title"] {
                    let label = "\(body.debugDescription) \(spacing) @\(zoom)"
                    let heading = try aim(body)
                    XCTAssertEqual(heading.baseline - heading.aimed.minY, top.baseline - top.aimed.minY,
                                   accuracy: 0.01, label)
                    XCTAssertGreaterThan(heading.aimed.minY - heading.fragment.minY, 5 * zoom, label)
                }
            }
        }
    }

    /// Print draws a quoted heading as a run of its own
    /// (`PrintedQuoteLine.heading`, `PrintedText.quoteRuns`): the window's
    /// line — its heading look, a heading row's marker, an owned heading at
    /// its item's text — with the air above it, never joined to the text
    /// lines around it.
    func testPrintDrawsAQuotedHeadingAsARunOfItsOwn() {
        func runs(_ content: String) -> [String] {
            PrintedText.quoteRuns(renderer.printedQuotedBody(content)).map { line in
                switch line {
                case .blank: return "<blank>"
                case .text(let text): return String(MarkdownRenderer.printedLines(text).characters)
                case .heading(let text, let level): return "<h\(level) \(String(MarkdownRenderer.printedLines(text).characters))>"
                case .formula: return "<formula>"
                case .code: return "<code>"
                case .table: return "<table>"
                }
            }
        }
        XCTAssertEqual(runs("a\n# h\nb"), ["a", "<h1 h>", "b"])
        XCTAssertEqual(runs("- a\n  ## h\n- ### r"), ["• a", "<h2     h>", "<h3 • r>"])
        XCTAssertEqual(runs("x\ny\n==="), ["<h1 x y>"])
        let heading = renderer.printedQuotedBody("# Title").first
        guard case .heading(let text, 1)? = heading, let font = text.runs.first?.font else {
            return XCTFail("a printed heading with its look")
        }
        XCTAssertEqual(font, renderer.renderHeader("Title", level: 1).runs.first?.font)
    }

    /// What a quoted heading's title holds works as in a heading: a footnote
    /// reference is numbered by first reference and its note listed, a link
    /// is a link, a code span keeps its chip, an inline formula is typeset
    /// at the heading's size (the same picture as in a heading of that
    /// level; `FormulaTextSizeAttribute`) — and search finds the title as
    /// shown, a copy (plain and RTF) reads it with the heading's font, while
    /// Copy Markdown and section copy keep the source.
    func testWhatAQuotedHeadingsTitleHolds() throws {
        let markdown = "## Part\n\n> intro\n>\n> ## Title[^n] with [a link](https://example.com), `code` and $x^2$\n"
            + "> after\n\n[^n]: The note."
        let blocks = parse(markdown)
        // A formula's picture as tall as the size it is typeset at.
        let math = MathRendering(inlineImage: { _, _, size in NSImage(size: NSSize(width: 2 * size, height: size)) },
                                 displayHeight: { _, _, _ in 40 })
        let measured = BlockHeightMeasurer.measure(blocks: blocks, theme: theme, fontScale: 1, contentWidth: 700,
                                                   math: math)
        let quote = try XCTUnwrap(blocks.first { block in
            if case .blockquote = block.content { return true }
            return false
        })
        let shown = try XCTUnwrap(measured.converted[quote.id])
        XCTAssertTrue(shown.string.contains("Title¹ with a link, code and "), shown.string)
        XCTAssertTrue(blocks.contains { $0.isFootnoteList }, "the note is listed")
        let text = shown.string as NSString
        let link = text.range(of: "a link")
        XCTAssertEqual(shown.attribute(.link, at: link.location, effectiveRange: nil) as? URL,
                       URL(string: "https://example.com"))
        // The formula: the picture a level-2 heading draws.
        func formulaHeight(_ string: NSAttributedString) -> CGFloat? {
            var height: CGFloat?
            string.enumerateAttribute(.attachment, in: NSRange(location: 0, length: string.length)) { value, _, stop in
                if let attachment = value as? NSTextAttachment {
                    height = attachment.image?.size.height ?? attachment.bounds.height
                    stop.pointee = true
                }
            }
            return height
        }
        let top = parse("## Title with $x^2$")
        let topMeasured = BlockHeightMeasurer.measure(blocks: top, theme: theme, fontScale: 1, contentWidth: 700,
                                                      math: math)
        let headingFormula = try XCTUnwrap(formulaHeight(try XCTUnwrap(topMeasured.converted[top[0].id])))
        XCTAssertEqual(try XCTUnwrap(formulaHeight(shown)), headingFormula, accuracy: 0.5, "at the heading's size")
        // Search, copy, Copy Markdown, section copy.
        XCTAssertEqual(DocumentSearch.computeMatches(in: blocks, term: "Title", theme: theme).matchBlockIds,
                       [quote.id])
        XCTAssertEqual(DocumentSearch.computeMatches(in: blocks, term: "## Title", theme: theme).matchBlockIds, [])
        let copied = DocumentCopyBuilder.build([.text(shown)])
        XCTAssertTrue(copied.plain.contains("\nTitle"), copied.plain)
        XCTAssertFalse(copied.plain.contains("#"), copied.plain)
        let at = (copied.rtf.string as NSString).range(of: "Title").location
        let font = try XCTUnwrap(copied.rtf.attribute(.font, at: at, effectiveRange: nil) as? NSFont)
        XCTAssertEqual(font.pointSize, renderer.headerFontSize(level: 2), accuracy: 0.01)
        let part = try XCTUnwrap(ToCEntry.entries(of: blocks).first)
        XCTAssertTrue(SectionExtractor.extractSection(from: markdown, entry: part, blocks: blocks)?
            .contains("> ## Title[^n]") == true, "section copy: the source")
    }

    /// The air around a quoted heading is the pair's (1.17,
    /// `BlockLayout.Spacing.quotedHeading`): optical, the document's
    /// targets at the body's scale (`quoteScale`) — from the last baseline
    /// above to the heading's cap top (`headingAbove` by level, or
    /// `headingUnderHeading` under a shallower heading) and from its last
    /// baseline to the next line's cap top (`headingBelow`) — whether or
    /// not blank `>` lines stand between them (they never add to it,
    /// constraint 18), at every zoom and in both spacings (Comfortable's
    /// taller, raised body lines are counted in the air). Earlier:
    /// 10 pt above, 4 below, plus every blank line.
    func testAQuotedHeadingsAirIsThePairs() throws {
        for (scale, spacing) in [(CGFloat(1), BodySpacing.compact), (1.5, .compact), (1, .comfortable),
                                 (1.25, .comfortable)] {
            func inks(_ markdown: String, fontScale: CGFloat) throws -> [(text: String, baseline: CGFloat, capTop: CGFloat)] {
                try self.inks(markdown, fontScale: fontScale, spacing: spacing)
            }
            let unit = BlockLayout.Spacing.unit(fontScale: scale) * BlockLayout.Spacing.quoteScale
            for level in 1...6 {
                let hashes = String(repeating: "#", count: level)
                for markdown in ["> a\n> \(hashes) H\n> b", "> a\n>\n> \(hashes) H\n>\n> b",
                                 "> [!NOTE]\n> a\n>\n> \(hashes) H\n> b"] {
                    let lines = try inks(markdown, fontScale: scale)
                    let (a, h, b) = (try line("a", lines), try line("H", lines), try line("b", lines))
                    XCTAssertEqual(h.capTop - a.baseline, BlockLayout.Spacing.headingAbove(level: level) * unit,
                                   accuracy: 0.6, "\(markdown.debugDescription) at \(scale)")
                    XCTAssertEqual(b.capTop - h.baseline, BlockLayout.Spacing.headingBelow * unit,
                                   accuracy: 0.6, "\(markdown.debugDescription) at \(scale)")
                }
            }
            for markdown in ["> ## A\n> ### B\n> c", "> ## A\n>\n> ### B\n> c"] {
                let lines = try inks(markdown, fontScale: scale)
                XCTAssertEqual(try line("B", lines).capTop - line("A", lines).baseline,
                               BlockLayout.Spacing.headingUnderHeading * unit, accuracy: 0.6, markdown.debugDescription)
            }
            let same = try inks("> ### A\n>\n> ### B", fontScale: scale)
            XCTAssertEqual(try line("B", same).capTop - line("A", same).baseline,
                           BlockLayout.Spacing.headingAbove(level: 3) * unit, accuracy: 0.6)
            // A box (a fenced block, indented code, a display formula), a
            // list: the same distance with a blank line as without one.
            for (tight, loose) in [("> ## H\n> ```\n> x\n> ```\n> ## K", "> ## H\n>\n> ```\n> x\n> ```\n>\n> ## K"),
                                   ("> ## H\n> - x\n> ## K", "> ## H\n>\n> - x\n>\n> ## K"),
                                   ("> x\n>\n>     y\n> ## K", "> x\n>\n>     y\n>\n> ## K")] {
                let one = try inks(tight, fontScale: scale), two = try inks(loose, fontScale: scale)
                for text in ["H", "x", "y", "K"] where one.contains(where: { $0.text == text }) {
                    XCTAssertEqual(try line(text, one).baseline - line(one.first?.text ?? "", one).baseline,
                                   try line(text, two).baseline - line(two.first?.text ?? "", two).baseline,
                                   accuracy: 0.6, "\(text) in \(tight.debugDescription)")
                }
            }
        }
    }

    /// A quoted item that is a heading draws its marker in the heading's
    /// size and weight, as the document's heading row does (earlier
    /// it was the body's size, the title after it), its title at the
    /// list's text x.
    func testAQuotedHeadingRowsMarkerIsTheHeadingsSize() throws {
        for (markdown, marker) in [("> - ## Title\n> - b", "•"), ("> 1. ## Title\n> 2. b", "1.")] {
            let font = try font(of: marker, in: markdown)
            XCTAssertEqual(font.pointSize, renderer.headerFontSize(level: 2), markdown.debugDescription)
            XCTAssertTrue(font.fontDescriptor.symbolicTraits.contains(.bold), markdown.debugDescription)
            // The title starts at or after the list's text x ("b"'s).
            let shown = DrawnLines.viewString(renderer.renderQuotedBody(try XCTUnwrap(contents(markdown).first)))
            let view = DrawnLines.laidOut(shown)
            let layout = try XCTUnwrap(view.layoutManager)
            func x(of text: String) -> CGFloat {
                let range = (shown.string as NSString).range(of: text, options: .backwards)
                let glyph = layout.glyphIndexForCharacter(at: range.location)
                return layout.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil).minX
                    + layout.location(forGlyphAt: glyph).x
            }
            XCTAssertGreaterThanOrEqual(x(of: "Title") + 0.5, x(of: "b"), markdown.debugDescription)
            XCTAssertLessThan(x(of: "Title"), x(of: "b") + 12, markdown.debugDescription)
        }
    }

    /// On paper a quoted heading keeps the window's air at print's size
    /// (`BlockLayout.QuotedHeading.printedPadding`: 12 pt text for 14, less
    /// the stack's 4 pt), more above a higher level, and a blank line next
    /// to it is printed as nothing (in the window it takes no height).
    func testPrintKeepsAQuotedHeadingsAir() throws {
        let renderer = MarkdownRenderer(theme: theme)
        func heading(_ body: String) throws -> AttributedString {
            for line in renderer.printedQuotedBody(body) {
                if case .heading(let text, _) = line { return text }
            }
            throw XCTSkip("no heading in \(body.debugDescription)")
        }
        XCTAssertFalse(renderer.printedQuotedBody("a\n\n## H\n\nb").contains(.blank))
        XCTAssertTrue(renderer.printedQuotedBody("a\n\nb").contains(.blank))
        let h1 = BlockLayout.QuotedHeading.printedPadding(of: try heading("a\n\n# H\n\nb"))
        let h3 = BlockLayout.QuotedHeading.printedPadding(of: try heading("a\n\n### H\n\nb"))
        XCTAssertGreaterThan(h1.top, h3.top)
        XCTAssertGreaterThan(h3.top, h3.bottom)
        XCTAssertGreaterThan(h3.bottom, 0)
        let style = try heading("a\n### H\nb").runs.first?[AttributeScopes.AppKitAttributes.ParagraphStyleAttribute.self]
        let before = try XCTUnwrap(style?.paragraphSpacingBefore)
        XCTAssertEqual(h3.top, (before * 12 / 14 - 4).rounded())
        // The collapsed blank lines' point (`collapsedLine`) is the heading's
        // air again on paper: the same padding with and without them, on
        // both sides, and over a heading right under another.
        let tight = BlockLayout.QuotedHeading.printedPadding(of: try heading("a\n### H\nb"))
        XCTAssertEqual(h3.top, tight.top)
        XCTAssertEqual(h3.bottom, tight.bottom)
        func second(_ body: String) -> AttributedString? {
            renderer.printedQuotedBody(body).compactMap { line -> AttributedString? in
                if case .heading(let text, _) = line { return text }
                return nil
            }.dropFirst().first
        }
        let stacked = try XCTUnwrap(second("## A\n\n### B\n\nb"))
        let stackedTight = try XCTUnwrap(second("## A\n### B\nb"))
        XCTAssertEqual(BlockLayout.QuotedHeading.printedPadding(of: stacked).top,
                       BlockLayout.QuotedHeading.printedPadding(of: stackedTight).top)
        XCTAssertEqual(BlockLayout.QuotedHeading.printedPadding(of: try heading("## A\n\n### B")).bottom, 0)
        XCTAssertEqual(BlockLayout.QuotedHeading.printedPadding(of: try heading("## H\nb")).top, 0, "the body's first line")
        // Every collapsed line of the run beside the heading comes back, a
        // `<br>` line between them too: the window's spacing plus a point
        // for each (only the one next to the heading, so "blank,
        // <br>, blank" lost a point on paper) and, for a line of `<br>`s the
        // heading's air counted, that line's window height (print leaves it
        // out: its twin, 7 pt more on paper with it); none under a
        // heading whose run ends at another heading (that one's air counted
        // them).
        let point = BlockLayout.QuotedHeading.collapsedLine
        let breakLine = max(BlockLayout.QuotedHeading.paragraphStyle(of: renderer.emptyLines(1))?.minimumLineHeight ?? 0,
                            NSLayoutManager().defaultLineHeight(for: theme.fonts.appKit(size: 14)))
        for (body, index, above, below, breaks) in [("a\n\n<br>\n\n### H\n\nb", 0, 2, 1, (1, 0)),
                                                    ("a\n\n### H\n\n<br>\n\nb", 0, 1, 2, (0, 1)),
                                                    ("a\n\n<br>\n\n<br>\n\n### H\nb", 0, 3, 0, (2, 0)),
                                                    ("## A\n\n<br>\n\n### B\n\nb", 0, 0, 0, (0, 0)),
                                                    ("## A\n\n<br>\n\n### B\n\nb", 1, 2, 1, (1, 0))] {
            let window = DrawnLines.viewString(renderer.renderQuotedBody(body))
            let start = try XCTUnwrap(QuotedHeadings.start(of: index, in: window), body.debugDescription)
            let shown = try XCTUnwrap(window.attribute(.paragraphStyle, at: start, effectiveRange: nil) as? NSParagraphStyle)
            let printed = try XCTUnwrap(renderer.printedQuotedBody(body).compactMap { line -> AttributedString? in
                if case .heading(let text, _) = line { return text }
                return nil
            }.dropFirst(index).first?.runs.first?[AttributeScopes.AppKitAttributes.ParagraphStyleAttribute.self])
            XCTAssertEqual(printed.paragraphSpacingBefore,
                           shown.paragraphSpacingBefore + CGFloat(above) * point + CGFloat(breaks.0) * breakLine,
                           accuracy: 0.001, "\(body.debugDescription) \(index)")
            XCTAssertEqual(printed.paragraphSpacing,
                           shown.paragraphSpacing + CGFloat(below) * point + CGFloat(breaks.1) * breakLine,
                           accuracy: 0.001, "\(body.debugDescription) \(index)")
            XCTAssertFalse(renderer.printedQuotedBody(body).contains { line in
                if case .text(let text) = line { return text.characters.allSatisfy { $0 == " " || $0.isNewline } }
                return false
            }, "\(body.debugDescription): a counted `<br>` line prints as nothing")
        }
    }

    /// A line of nothing but `<br>` tags beside a quoted heading is what the
    /// page draws, by the page's one decision on such a line
    /// (`standingLineBreaks`, decision 2): with no blank line between it and
    /// the heading, nothing, above the heading or below it (`> # A⏎> <br>⏎>
    /// # B` is `> # A⏎> # B`, as the page's `# A⏎<br>⏎# B` is two
    /// headings); after text the text's own break, nothing at the
    /// paragraph's end — each as tall as its twin without the line, in the
    /// window in both spacings at three zooms and on paper, at every level.
    /// Standing alone between blank lines it is an empty line, which the
    /// heading's air counts (`spacingQuotedHeadings`: never shorter than the
    /// twin, between two headings as tall) and print leaves
    /// out, its height given back to that air (`printedQuotedBody`; the
    /// exact air: `testPrintKeepsAQuotedHeadingsAir`).
    func testALineOfBreaksBesideAQuotedHeadingIsThePages() throws {
        let math = MathRendering(inlineImage: { _, _, size in NSImage(size: NSSize(width: 2 * size, height: size)) },
                                 displayHeight: { _, _, _ in 40 })
        func heights(_ markdown: String, spacing: BodySpacing, zoom: CGFloat) -> [CGFloat] {
            let theme = theme.withSpacing(spacing)
            return BlockHeightMeasurer.measure(blocks: MarkdownBlockParser(theme: theme).parse(markdown), theme: theme,
                                               fontScale: zoom, contentWidth: 700, math: math).table.heights
        }
        /// Print's lines of the first body: their kind and characters, a
        /// heading's printed air.
        func printed(_ markdown: String) throws -> [String] {
            renderer.printedQuotedBody(try XCTUnwrap(contents(markdown).first)).map { line in
                switch line {
                case .blank: return "blank"
                case .text(let text): return "text:" + String(text.characters)
                case .heading(let text, let level):
                    let air = BlockLayout.QuotedHeading.printedPadding(of: text)
                    return "h\(level):\(String(text.characters)) \(air.top)/\(air.bottom)"
                case .formula: return "formula"
                case .code: return "code"
                case .table: return "table"
                }
            }
        }
        for level in 1...6 {
            let h = String(repeating: "#", count: level), k = "h\(level):"
            let tight: [(lines: String, twin: String, kinds: [String])] = [
                ("> \(h) A\n> <br>\n> \(h) B", "> \(h) A\n> \(h) B", [k + "A", k + "B"]),
                ("> \(h) A\n> <br>\n> text", "> \(h) A\n> text", [k + "A", "text:text"]),
                ("> text\n>\n> <br>\n> \(h) B", "> text\n> \(h) B", ["text:text", "blank", k + "B"]),
                ("> \(h) A\n>\n> <br>\n> text", "> \(h) A\n> text", [k + "A", "blank", "text:text"]),
                ("> text\n> <br>\n> \(h) B", "> text\n> \(h) B", ["text:text <br>", k + "B"]),
            ]
            for (lines, twin, expected) in tight {
                XCTAssertEqual(kinds(lines), [expected], lines.debugDescription)
                for spacing in [BodySpacing.compact, .comfortable] {
                    for zoom in [1, 1.5, 2] as [CGFloat] {
                        XCTAssertEqual(heights(lines, spacing: spacing, zoom: zoom), heights(twin, spacing: spacing, zoom: zoom),
                                       "\(lines.debugDescription) \(spacing) at \(zoom)")
                    }
                }
                XCTAssertEqual(try printed(lines), try printed(twin), lines.debugDescription)
            }
            let loose: [(lines: String, twin: String, kinds: [String])] = [
                ("> \(h) A\n>\n> <br>\n>\n> \(h) B", "> \(h) A\n> \(h) B", [k + "A", "blank", "empty:1", "blank", k + "B"]),
                ("> \(h) A\n>\n> <br>\n>\n> text", "> \(h) A\n> text", [k + "A", "blank", "empty:1", "blank", "text:text"]),
                ("> text\n>\n> <br>\n>\n> \(h) B", "> text\n> \(h) B", ["text:text", "blank", "empty:1", "blank", k + "B"]),
            ]
            for (index, (lines, twin, expected)) in loose.enumerated() {
                XCTAssertEqual(kinds(lines), [expected], lines.debugDescription)
                for spacing in [BodySpacing.compact, .comfortable] {
                    for zoom in [1, 1.5, 2] as [CGFloat] {
                        let shown = heights(lines, spacing: spacing, zoom: zoom), plain = heights(twin, spacing: spacing, zoom: zoom)
                        let label = "\(lines.debugDescription) \(spacing) at \(zoom)"
                        if index == 0 { XCTAssertEqual(shown, plain, label) } else {
                            XCTAssertGreaterThanOrEqual(shown.reduce(0, +), plain.reduce(0, +), label)
                        }
                    }
                }
                let space = try printed(lines).filter { line in
                    line.hasPrefix("text:") && line.dropFirst(5).allSatisfy { $0 == " " || $0.isNewline }
                }
                XCTAssertEqual(space, [], "\(lines.debugDescription): printed as the heading's air")
                if index == 0 { XCTAssertEqual(try printed(lines), try printed(twin), lines.debugDescription) }
            }
        }
        // At a paragraph's start the line is nothing too, a heading next to
        // it or not (`> <br>⏎> text` drew an empty line over the text).
        XCTAssertEqual(kinds("> <br>\n> text"), [["text:text"]])
        XCTAssertEqual(kinds("> $$x$$\n> <br>\n> <br>\n> text"), [["math:x", "text:text"]])
        XCTAssertEqual(kinds("> a\n> <br>\n> b"), [["text:a <br> b"]])
        XCTAssertEqual(kinds("> <br>text"), [["text:<br>text"]])
    }

    /// A line of `<br>`s at the body's edge with a blank line between it and
    /// a heading (`> <br>⏎>⏎> # B`, `> # A⏎>⏎> <br>`) is drawn space of its
    /// own in the window, and the heading has no air on that side: the
    /// collapsed blank line's point is all between them. On paper too: the
    /// heading's padding there is that point at print's size LESS the
    /// stack's gap (`BlockLayout.QuotedHeading.BesideDrawnBreaks`), so the
    /// printed `<br>` line and the heading stand the window's point apart —
    /// print stood them the whole 4 pt gap apart, 3 pt more than the
    /// window (chains of them: +21 on paper for the window's +18). Quote
    /// and alert; the heading's other side keeps its air. Print's spacing
    /// is Compact, whatever the window's (`ExportOptions`).
    @MainActor
    func testAHeadingBesideBreaksAtTheBodysEdgeStandsAsCloseOnPaper() throws {
        let theme = theme.withSpacing(.compact)
        let renderer = MarkdownRenderer(theme: theme)
        let gap = BlockLayout.QuotedHeading.printedRunGap
        func heading(_ body: String) throws -> AttributedString {
            for line in renderer.printedQuotedBody(body) {
                if case .heading(let text, _) = line { return text }
            }
            throw XCTSkip("no heading in \(body.debugDescription)")
        }
        func printedHeight(_ markdown: String) throws -> CGFloat {
            let body = try XCTUnwrap(PrintedListTests.quoteContents(markdown, theme: theme).first)
            return NSHostingView(rootView: PrintedListTests.printedQuote(body, renderer: renderer)).fittingSize.height
        }
        /// The printed `<br>` lines alone: their run (`PrintedText.quoteRuns`),
        /// the body's first (`above` the heading) or last.
        func breaksHeight(_ markdown: String, above: Bool) throws -> CGFloat {
            let body = try XCTUnwrap(PrintedListTests.quoteContents(markdown, theme: theme).first)
            let runs = PrintedText.quoteRuns(renderer.printedQuotedBody(body))
            guard case .text(let run)? = above ? runs.first : runs.last else {
                XCTFail("\(markdown.debugDescription): no printed `<br>` line")
                return 0
            }
            XCTAssertTrue(run.characters.allSatisfy { $0 == " " || $0.isNewline }, markdown.debugDescription)
            let view = PrintedTextBlock(attributed: run, column: PrintedListTests.quoteWidth) { text, _ in
                Text(MarkdownRenderer.printedLines(text))
            }
            return NSHostingView(rootView: view.frame(width: PrintedListTests.quoteWidth)
                .fixedSize(horizontal: false, vertical: true)).fittingSize.height
        }
        let cases: [(markdown: String, twin: String, above: Bool, blanks: CGFloat)] = [
            ("> <br>\n>\n> # B", "> # B", true, 1),
            ("> # A\n>\n> <br>", "> # A", false, 1),
            ("> <br><br>\n>\n> ### B", "> ### B", true, 1),
            ("> <br>\n>\n> <br>\n>\n> ## B", "> ## B", true, 2),
            ("> # A\n>\n> <br>\n>\n> <br>", "> # A", false, 2),
            ("> [!NOTE]\n> <br>\n>\n> # B", "> [!NOTE]\n> # B", true, 1),
            ("> <br>\n>\n> # B\n> text", "> # B\n> text", true, 1),
        ]
        for (markdown, twin, above, blanks) in cases {
            let body = try XCTUnwrap(PrintedListTests.quoteContents(markdown, theme: theme).first)
            let plain = try XCTUnwrap(PrintedListTests.quoteContents(twin, theme: theme).first)
            let padding = BlockLayout.QuotedHeading.printedPadding(of: try heading(body))
            let twinPadding = BlockLayout.QuotedHeading.printedPadding(of: try heading(plain))
            // The window's point per collapsed blank line, at print's size.
            let windowGap = (blanks * BlockLayout.QuotedHeading.collapsedLine * BlockLayout.QuotedHeading.printedScale).rounded()
            XCTAssertEqual(gap + (above ? padding.top : padding.bottom), windowGap, markdown.debugDescription)
            XCTAssertEqual(above ? padding.bottom : padding.top, above ? twinPadding.bottom : twinPadding.top,
                           "\(markdown.debugDescription): the other side keeps its air")
            XCTAssertEqual(try printedHeight(markdown) - printedHeight(twin),
                           try breaksHeight(markdown, above: above) + windowGap,
                           accuracy: 0.5, "\(markdown.debugDescription): on paper")
        }
        // Counted in a heading's air (a line on both sides), the `<br>` line
        // prints as nothing and the heading's padding stays at least 0.
        let counted = BlockLayout.QuotedHeading.printedPadding(of: try heading("# A\n\n<br>\n\ntext"))
        XCTAssertGreaterThanOrEqual(counted.bottom, 0)
        XCTAssertNil(try heading("# A\n\n<br>\n\ntext").runs.first?[BlockLayout.QuotedHeading.BesideDrawnBreaks.self])
    }

    /// The laid-out lines of `markdown`'s first quote or alert body (TextKit
    /// 1, as its view lays it out), blank ones left out: each line's
    /// baseline and its first character's cap top, in the text's y.
    private func inks(_ markdown: String, fontScale: CGFloat, spacing: BodySpacing = .compact) throws
    -> [(text: String, baseline: CGFloat, capTop: CGFloat)] {
        let theme = self.theme.withSpacing(spacing)
        let scaled = MarkdownRenderer(theme: theme, fontScale: fontScale)
        let blocks = MarkdownBlockParser(theme: theme).parse(markdown)
        var body: String?
        for block in blocks {
            if case .blockquote(let quote, _) = block.content { body = quote; break }
            if case .alert(_, let alert) = block.content { body = alert; break }
        }
        let string = BlockTextConverter.quotedBody(scaled.renderQuotedBody(try XCTUnwrap(body, markdown)),
                                                   renderer: scaled,
                                                   math: MathRendering(inlineImage: { _, _, size in
                                                       NSImage(size: NSSize(width: 2 * size, height: size)) },
                                                                       displayHeight: { _, _, _ in 40 }))
        let view = DrawnLines.laidOut(string, width: 600)
        let layout = try XCTUnwrap(view.layoutManager)
        let characters = string.string as NSString
        var result: [(text: String, baseline: CGFloat, capTop: CGFloat)] = []
        layout.enumerateLineFragments(forGlyphRange: NSRange(location: 0, length: layout.numberOfGlyphs)) {
            rect, _, _, glyphs, _ in
            let range = layout.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
            let text = characters.substring(with: range).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { return }
            let baseline = rect.minY + layout.location(forGlyphAt: glyphs.location).y
            let font = string.attribute(.font, at: range.location, effectiveRange: nil) as? NSFont
            result.append((text, baseline, baseline - (font?.capHeight ?? 0)))
        }
        return result
    }

    private func line(_ text: String, _ lines: [(text: String, baseline: CGFloat, capTop: CGFloat)]) throws
    -> (text: String, baseline: CGFloat, capTop: CGFloat) {
        try XCTUnwrap(lines.first { $0.text == text || $0.text.hasSuffix(" " + text) }, "\(text) in \(lines.map(\.text))")
    }

    /// Indented code in a quote or an alert (1.17; until then its lines
    /// were the quote's text, "code" at the margin or "x code" joined): the
    /// document's rule on the body — four or more columns past the body's
    /// text (or a quoted item's) with no paragraph open (at the body's
    /// start, after a blank `>` line, a heading, a rule, a fence) is a code
    /// box, plain, its lines as written less those columns, blank lines in
    /// it kept and the trailing ones not; under an open paragraph it is
    /// that paragraph's text (markdown-it-py: `> x⏎>     code` is `<p>x
    /// code</p>`); under a quoted item four past the item's text it is the
    /// item's code, two past it the item's paragraph. An alert's body
    /// starts after its marker line.
    func testIndentedCodeInAQuoteIsACodeBox() throws {
        let cases: [(String, [[String]])] = [
            (">     code", [["code:code"]]),
            (">\n>     code", [["code:code"]]),
            ("> x\n>\n>     code", [["text:x", "blank", "code:code"]]),
            ("> x\n>     code", [["text:x code"]]),
            ("> - a\n>\n>       code", [["text:- a", "blank", "code:code"]]),
            ("> - a\n>       code", [["text:- a code"]]),
            (">     a\n>\n>     b", [["code:a//b"]]),
            (">     a\n>\n> b", [["code:a", "blank", "text:b"]]),
            (">     a\n>\n>\n> b", [["code:a", "blank", "text:b"]]),
            (">     - x", [["code:- x"]]),
            (">     # h", [["code:# h"]]),
            (">     ***", [["code:***"]]),
            (">     code\n>     ---", [["code:code/---"]]),
            ("> # h\n>     code", [["h1:h", "code:code"]]),
            ("> ---\n>     code", [["rule", "code:code"]]),
            ("> ```\n> x\n> ```\n>     code", [["code:x", "code:code"]]),
            (">     code\n> ```\n> x\n> ```", [["code:code", "code:x"]]),
            (">      two  \n>     \\x", [["code: two  /\\x"]]),
            // Its tabs are its own (CommonMark `<pre><code>-⇥x</code></pre>`):
            // never expanded as a list marker's.
            ("> a\n>\n>     -\tx", [["text:a", "blank", "code:-\tx"]]),
            (">\t\tcode", [["code:  code"]]),
            // Right under an alert's marker: more of the marker's paragraph
            // (GitHub: the note's text "code"), after a blank line
            // code.
            ("> [!NOTE]\n>     code", [["text:code"]]),
            ("> [!NOTE]\n>     code\n>     more", [["text:code more"]]),
            ("> [!NOTE]\n>\n>     code", [["code:code"]]),
            ("> > x\n> >\n> >     code", [["text:x", "blank", "code:code"]]),
            // After a display formula, one line or several: code, as on the
            // page (joined to the formula's line, "$$ x $$ b").
            ("> $$x$$\n>     b", [["math:x", "code:b"]]),
            ("> $$\n> x\n> $$\n>     b", [["math:x", "code:b"]]),
            (">     a\n> $$x$$\n>     b", [["code:a", "math:x", "code:b"]]),
        ]
        for (markdown, expected) in cases {
            XCTAssertEqual(kinds(markdown), expected, markdown.debugDescription)
        }
        for page in ["$$x$$\n    b", "$$\nx\n$$\n    b"] {
            XCTAssertEqual(parse(page).map { block -> String in
                switch block.content {
                case .mathBlock(let latex): return "math:" + latex
                case .codeBlock(let code, _): return "code:" + code
                default: return "other"
                }
            }, ["math:x", "code:b"], page.debugDescription)
        }
        // A block's start there is text too: no heading, no fence.
        XCTAssertEqual(try drawn("> [!NOTE]\n>     # h\n>     ```").map(\.text), ["# h ```"])
        // Its hard break stays one ("a b"). A backtick fence's shape
        // there is the paragraph's text: with the lines that go on with it, a
        // code span (GitHub; else the fences were drawn as written); a
        // tilde fence's shape, or one no backtick ends, is drawn as written.
        XCTAssertEqual(try drawn("> [!NOTE]\n>     a  \n>     b").map(\.text), ["a", "b"])
        for markdown in ["> [!NOTE]\n>     ```\n>     x\n>     ```", "> [!NOTE]\n>     ```\n>     x ```"] {
            XCTAssertEqual(try drawn(markdown).first?.text, "x", markdown.debugDescription)
            XCTAssertTrue(try font(of: "x", in: markdown).fontDescriptor.symbolicTraits.contains(.monoSpace),
                          markdown.debugDescription)
        }
        XCTAssertEqual(contents("> [!NOTE]\n>     ```\n>     x\n>     ```\n> more"), ["``` x ```\nmore"])
        XCTAssertEqual(try drawn("> [!NOTE]\n>     ~~~\n>     x").map(\.text), ["~~~ x"])
        XCTAssertEqual(try drawn("> [!NOTE]\n>     ```\n>     x").map(\.text), ["``` x"])
        // Two columns past the item's text: its paragraph, at its text.
        XCTAssertEqual(kinds("> - a\n>\n>     b").first?.last?.hasPrefix("text:"), true)
        XCTAssertEqual(try drawn("> - a\n>\n>     b").last?.x ?? 0, try drawn("> - a\n>\n>   b").last?.x ?? -1,
                       accuracy: 0.5)
        // A code box, plain (no language), as a quote's fenced block is.
        let shown = DrawnLines.viewString(renderer.renderQuotedBody(try XCTUnwrap(contents("> x\n>\n>     let a = 1").first)))
        let at = (shown.string as NSString).range(of: "let a = 1").location
        let box = try XCTUnwrap(shown.attribute(.quotedCode, at: at, effectiveRange: nil) as? QuotedCodeBox)
        XCTAssertEqual(box.language, "")
        // Under an item: at the item's text, as its fenced block.
        let item = DrawnLines.viewString(renderer.renderQuotedBody(try XCTUnwrap(contents("> - a\n>\n>       code").first)))
        let fenced = DrawnLines.viewString(renderer.renderQuotedBody(
            try XCTUnwrap(contents("> - a\n>\n>   ```\n>   code\n>   ```").first)))
        func leading(_ string: NSAttributedString) -> CGFloat? {
            let at = (string.string as NSString).range(of: "code").location
            return (string.attribute(.quotedCode, at: at, effectiveRange: nil) as? QuotedCodeBox)?.leading
        }
        XCTAssertEqual(try XCTUnwrap(leading(item)), try XCTUnwrap(leading(fenced)), accuracy: 0.01)
    }

    /// No lazy line goes on after a quote's indented code, and a definition
    /// in it is code (markdown-it-py: `>     code⏎lazy` is the quote's code,
    /// then `<p>lazy</p>`); the grouping both passes share (`QuoteTip`)
    /// reads it as the body does.
    func testTheQuoteEndsAfterItsIndentedCode() {
        XCTAssertEqual(kinds(">     code\nlazy"), [["code:code"]])
        XCTAssertEqual(parse(">     code\nlazy").count, 2)
        XCTAssertEqual(kinds("> x\n>     more\nlazy"), [["text:x more lazy"]])
        let blocks = parse("> \n>     [r]: https://example.com\n\n[a][r]")
        XCTAssertEqual(kinds("> \n>     [r]: https://example.com\n\n[a][r]"), [["code:[r]: https://example.com"]])
        XCTAssertFalse(blocks.contains { block in
            if case .text(let text) = block.content { return text.runs.contains { $0.link != nil } }
            return false
        }, "no definition taken out of the code")
    }

    /// No lazy line goes on after a quoted heading (it is no paragraph):
    /// `> # h⏎b` and `> a⏎> ===⏎lazy` end the quote (markdown-it-py
    /// `<blockquote><h1>h</h1></blockquote><p>b</p>`) — as the quote's
    /// grouping already read them (`QuoteTip`).
    func testNoLazyLineGoesOnFromAQuotedHeading() {
        XCTAssertEqual(kinds("> # h\nb"), [["h1:h"]])
        XCTAssertEqual(kinds("> a\n> ===\nlazy"), [["h1:a"]])
        XCTAssertEqual(parse("> a\n> ===\nlazy").count, 2)
    }
}
