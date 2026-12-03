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
/// Since T5p a hard break is the `<br>` atom inside its paragraph, so these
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
    /// across it as across a `<br>` (T5p, the break is one space for a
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
    /// twin's row (T5p: one atom), at three widths and three zooms — a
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
    /// spaces still break as outside. A fence's lines read as before (Q6).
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
        // (until then a code span over the joined line, T5p's reading;
        // the code box read the line trimmed, "a\\", until the merge).
        XCTAssertEqual(bodies("> ```\n> a\\ \n> ```"), ["a\\ "])
    }

    /// Setext headings are not drawn in a quote (nor ATX ones: `> # Title`
    /// is its text), so `> Title⏎> ===` is the text "Title ===" as in 1.16:
    /// the line over a line shaped like an underline (`SetextUnderline`)
    /// gets no trailing white space back, so `> Title␣␣⏎> ===` stays that
    /// text too, and `--`, `=`, a three-dash rule likewise.
    func testTheLineOverAnUnderlineGetsNothingBack() throws {
        for (markdown, shown) in [("> Title  \n> ===", "Title ==="), ("> Title\n> ===", "Title ==="),
                                  ("> Title  \n> --", "Title --"), ("> Title  \n> =", "Title ="),
                                  ("> Title  \n> ---", "Title\n---"), ("> Title   \n>   ==  ", "Title ==")] {
            XCTAssertEqual(bodies(markdown), [shown], markdown.debugDescription)
        }
        XCTAssertEqual(try content("> Title  \n> ==="), "Title\n===")
    }

    /// Each quote's and alert's body is built once (review R3: every group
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
    /// rule since 1.17 (`QuoteListTests.testARuleInAQuoteIsDrawnAsARule`).
    func testTrailingWhiteSpaceStaysOnlyWhereItBreaksALine() throws {
        let rule = String(repeating: "─", count: 32)
        let cases: [(markdown: String, stored: String, shown: String)] = [
            ("> # h  \n> text", "# h\ntext", "# h\ntext"),
            ("> ---  \n> text", "---\ntext", rule + "\ntext"),
            ("> ***   \n> text", "***\ntext", rule + "\ntext"),
            ("> [!NOTE]\n> # h  \n> text", "# h\ntext", "# h\ntext"),
            ("> > ---  \n> > text", "---\ntext", rule + "\ntext"),
            ("> # h  ", "# h", "# h"),
            ("> text  \n>\n> more", "text\n\nmore", "text\n \nmore"),
            ("> text  \n> - item", "text\n- item", "text\n• item"),
            // The break shown as its `<br>` twin shows it (T5p).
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
}
