import XCTest
import AppKit

/// A paragraph line's leading white space is not its text (CommonMark: "the
/// paragraph's raw content is formed by concatenating the lines and removing
/// initial and final spaces or tabs"; GitHub draws none of it). Until 1.17 —
/// 1.16 too — a paragraph's first line written with 1-3 leading spaces drew
/// them (a paragraph about 8 pt right of its neighbours), and so did a line
/// after a hard break, at the margin and in a quote, and a paragraph's line
/// after a definition. ONE rule in ONE place, the soft-break join every text
/// row, quote body and definition goes through
/// (`MarkdownRenderer.paragraphLine` in `joinSoftBreaksIndexed`): a
/// paragraph line loses all of its leading white space and stays text
/// (`    # x` is no heading) — which line is indented code the parser decided
/// before (D44); only a quote, which draws no indented code, keeps a
/// paragraph's first line indented four columns or more as it was. Item and
/// footnote paragraphs were stripped already and are pinned unchanged.
/// Expected structures from `gh api markdown` (2026-11-27), quoted at each
/// test.
final class ParagraphLeadingSpaceTests: XCTestCase {

    private let theme = MarkdownTheme.cached(for: .light)

    private func parse(_ markdown: String) -> [MarkdownBlock] {
        MarkdownBlockParser(theme: theme).parse(markdown)
    }

    /// The string each block's view shows (`converted`), in order.
    private func shown(_ markdown: String) throws -> [NSAttributedString] {
        let blocks = parse(markdown)
        let measured = BlockHeightMeasurer.measure(blocks: blocks, theme: theme, fontScale: 1, contentWidth: 700,
                                                   math: nil)
        return try blocks.map { try XCTUnwrap(measured.converted[$0.id], "\($0.id) in \(markdown.debugDescription)") }
    }

    /// Each line of `string` as it is cut, unwrapped: a paragraph, and each
    /// line a line break inside it starts (a hard break and a `<br>` are
    /// one line break, U+2028, T5p) — the role, never the character.
    private func lines(_ string: NSAttributedString) -> [String] {
        var result: [String] = []
        let text = string.string as NSString
        text.enumerateSubstrings(in: NSRange(location: 0, length: text.length), options: .byLines) { line, _, _, _ in
            result.append(line ?? "")
        }
        return result
    }

    /// Every line of every block of `markdown`, as shown.
    private func allLines(_ markdown: String) throws -> [String] {
        try shown(markdown).flatMap(lines)
    }

    /// What decides how each line looks: characters, indents, every run's
    /// size and traits (roles, never font names).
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
                runs.append(text.substring(with: run) + "|"
                            + (font.map { "\($0.pointSize) \($0.fontDescriptor.symbolicTraits.rawValue)" } ?? "-"))
            }
            result.append("\(line ?? "") @ \(style.map { String(format: "%.3f/%.3f", $0.firstLineHeadIndent, $0.headIndent) } ?? "-") \(runs.joined(separator: " "))")
        }
        return result
    }

    // MARK: - At the margin

    /// `<p>Para one</p><p>Para three spaces</p>` (and one, two spaces, a
    /// space and a tab short of four columns): the paragraph is drawn as
    /// one written at the margin, first line and all.
    func testAParagraphsFirstLineDropsUpToThreeLeadingSpaces() throws {
        let plain = try shown("Para one\n\nPara two\nmore")
        for lead in [" ", "  ", "   ", " \t", "  \t"].filter({ MarkdownBlockParser.indentColumns($0 + "x") < 4 }) {
            let indented = try shown("Para one\n\n\(lead)Para two\nmore")
            XCTAssertEqual(indented.map(signature), plain.map(signature), lead.debugDescription)
        }
        // A paragraph that is the document's first, and one under a heading.
        XCTAssertEqual(try allLines("   First"), ["First"])
        XCTAssertEqual(try allLines("# Title\n  Under it"), try allLines("# Title\nUnder it"))
    }

    /// `<p>A<br>after a break five</p>`, `<p>A<br>after break tab</p>`,
    /// `<p>A<br># x</p>`: the line after a hard break loses ALL its leading
    /// white space (a continuation line is never code) and stays text.
    func testALineAfterAHardBreakDropsItsLeadingWhiteSpace() throws {
        for (markdown, expected) in [("A  \n  b", ["A", "b"]), ("A  \n     b", ["A", "b"]), ("A  \n\tb", ["A", "b"]),
                                     ("A\\\n   b", ["A", "b"]), ("A  \n   b  \n      c", ["A", "b", "c"])] {
            XCTAssertEqual(try allLines(markdown), expected, markdown.debugDescription)
        }
        // Text, not a heading or an item after the spaces go:
        // <p>A<br># x</p>, <p>A<br>1984. x</p>, <p>para<br>2. x</p>.
        let heading = try shown("A  \n    # x")
        XCTAssertEqual(lines(heading[0]), ["A", "# x"])
        XCTAssertEqual(signature(heading[0]).last, signature(try shown("A  \n\\# x")[0]).last)
        XCTAssertEqual(try allLines("A  \n  1984. x"), ["A", "1984. x"])
        XCTAssertEqual(try allLines("para  \n   2. x"), ["para", "2. x"])
        XCTAssertEqual(try allLines("> a  \n>   1984. x"), ["a", "1984. x"])
    }

    /// `[ref]: url⏎    text`: the definition is taken out of the paragraph,
    /// the rest is the paragraph's text (`<p>after a definition this is
    /// text</p>`, `<p># x</p>`), four columns in or not — the parser made it
    /// text, so it is drawn as text, from the margin.
    func testAParagraphAfterADefinitionDropsItsLeadingWhiteSpace() throws {
        XCTAssertEqual(try allLines("[ref]: https://example.com/ref\n    after a definition this is text"),
                       ["after a definition this is text"])
        let heading = try shown("[ref]: https://example.com\n    # x")
        XCTAssertEqual(heading.flatMap(lines), ["# x"])
        XCTAssertEqual(heading.flatMap(signature), try shown("\\# x").flatMap(signature))
    }

    /// A definition's line after a hard break stands where the definition's
    /// first line does (`test-definition-lists.md`: "second line stays
    /// indented" — at the definition's text, not two spaces past it).
    func testADefinitionsLineAfterAHardBreakStandsUnderItsFirstLine() throws {
        let definition = try XCTUnwrap(
            try shown("Espresso\n: First line ends with two spaces  \n  second line stays indented.").last)
        let drawn = DrawnLines.of(definition)
        XCTAssertEqual(drawn.first?.text, "Espresso")
        DrawnLines.assertBreaks(Array(drawn.dropFirst()),
                                ["First line ends with two spaces", "second line stays indented."],
                                column: DrawnLines.x(of: "First line", in: definition))
    }

    // MARK: - In a quote

    /// `<blockquote><p>a</p><p>quote paragraph two</p></blockquote>`,
    /// `<blockquote><p>a<br>after a break in a quote</p></blockquote>`: a
    /// quote's later paragraph and its line after a hard break drop their
    /// leading white space too, in an alert as well. Four or more columns on
    /// a paragraph's first line stay as they were: GitHub's code block
    /// (`<pre><code>quote four</code></pre>`), which a quote does not draw.
    func testAQuotesParagraphsDropTheirLeadingWhiteSpace() throws {
        for (markdown, expected) in [("> a\n>\n>   b", ["a", " ", "b"]), ("> a  \n>    b", ["a", "b"]),
                                     ("> [!NOTE]\n> a\n>\n>  b", ["a", " ", "b"]),
                                     ("> > a\n> >\n> >   b", ["a", " ", "b"]),
                                     ("> a\n>\n>     code", ["a", " ", "    code"])] {
            XCTAssertEqual(try allLines(markdown), expected, markdown.debugDescription)
        }
    }

    /// A quote's text rewritten for a reference link keeps its first line's
    /// indent (`ReferenceLinks.inlined(quoteBody:)`): nesting in the quote
    /// reads it, so the item's paragraph stays the item's.
    func testAReferenceLinkKeepsAQuotedParagraphInItsItem() throws {
        let linked = try shown("> - a\n>\n>   para [x]\n\n[x]: https://example.com")
        let plain = try shown("> - a\n>\n>   para x")
        XCTAssertEqual(lines(linked[0]), lines(plain[0]))
        XCTAssertEqual(signature(linked[0]).map { $0.components(separatedBy: " @ ")[1].prefix(15) },
                       signature(plain[0]).map { $0.components(separatedBy: " @ ")[1].prefix(15) })
    }

    // MARK: - Unchanged

    /// Item and footnote paragraphs were stripped already
    /// (`renderItemParagraph`, the note's own lines): they stay as they
    /// were; so do soft continuation lines and an item's own indentation.
    func testItemAndFootnoteParagraphsAreAsBefore() throws {
        XCTAssertEqual(try allLines("- a\n\n   b"), try allLines("- a\n\n  b"))
        XCTAssertEqual(try allLines("Para\n   continued"), ["Para continued"])
        XCTAssertEqual(try allLines("- a\n  - b"), ["• a", "    • b"])
        // Read without the note's back link (v1.17), as copy and print read it.
        let note = try allLines("Text[^1].\n\n[^1]:   note\n\n       more")
            .map { $0.replacingOccurrences(of: FootnoteLinks.backLinkText, with: "") }
        XCTAssertTrue(note.contains("more"), "\(note)")
    }
}
