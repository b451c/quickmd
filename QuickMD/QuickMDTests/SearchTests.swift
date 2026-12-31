import XCTest
import SwiftUI
import AppKit

/// DocumentSearch (find-in-document) behavior tests: one match entry per
/// occurrence, all block types searched; tables counted on the string their
/// view shows and highlighted with the text rows' AppKit highlight (TS-D9).
final class SearchTests: XCTestCase {

    private func parse(_ markdown: String) -> [MarkdownBlock] {
        MarkdownBlockParser(theme: MarkdownTheme.cached(for: .light)).parse(markdown)
    }

    func testEmptyTermYieldsNoResults() {
        let results = DocumentSearch.computeMatches(in: parse("# Hello"), term: "")
        XCTAssertTrue(results.matchBlockIds.isEmpty)
    }

    func testOneEntryPerOccurrence() {
        let blocks = parse("apple apple apple")
        let results = DocumentSearch.computeMatches(in: blocks, term: "apple")
        XCTAssertEqual(results.matchBlockIds.count, 3)
        XCTAssertEqual(Set(results.matchBlockIds).count, 1, "all in the same block")
    }

    func testCaseInsensitiveMatching() {
        let blocks = parse("Apple aPPle APPLE")
        let results = DocumentSearch.computeMatches(in: blocks, term: "apple")
        XCTAssertEqual(results.matchBlockIds.count, 3)
    }

    func testSearchCoversAllBlockTypes() {
        let md = """
        # needle in heading
        needle in text

        ```
        needle in code
        ```
        > needle in quote

        | needle |
        |--------|
        | needle |
        """
        let results = DocumentSearch.computeMatches(in: parse(md), term: "needle")
        XCTAssertEqual(results.matchBlockIds.count, 6,
            "heading + text + code + blockquote + table header + table cell")
        XCTAssertEqual(results.matchBlockIds.filter { $0.hasPrefix("table-") }.count, 2,
            results.matchBlockIds.description)
    }

    /// A definition list renders into a `.text` block, so its terms and bodies
    /// are searched through the block's plain characters like any paragraph.
    func testDefinitionListContentIsSearchable() {
        let blocks = parse("Apple\n: A pomaceous fruit")
        let results = DocumentSearch.computeMatches(in: blocks, term: "pomaceous")
        XCTAssertEqual(results.matchBlockIds.count, 1)
        XCTAssertTrue(results.matchBlockIds[0].hasPrefix("text-"), results.matchBlockIds[0])
    }

    // MARK: - Matcher (shared by the AppKit highlight and the table count)

    func testSearchMatchRanges() {
        XCTAssertEqual(searchMatchRanges(in: "aaa", term: "a").count, 3)
        XCTAssertEqual(searchMatchRanges(in: "AaA", term: "a").count, 3)
        XCTAssertEqual(searchMatchRanges(in: "abc", term: ""), [])
        XCTAssertEqual(searchMatchRanges(in: "", term: "x"), [])
        XCTAssertEqual(searchMatchRanges(in: "aaaa", term: "aa"),
                       [NSRange(location: 0, length: 2), NSRange(location: 2, length: 2)], "non-overlapping")
        XCTAssertEqual(searchMatchRanges(in: "find the Word here", term: "word"),
                       [NSRange(location: 9, length: 4)])
    }

    func testNSHighlightMarksEveryMatchAndOnlyTheFocusedOneOrange() {
        let textView = NSTextView(frame: NSRect(x: 0, y: 0, width: 300, height: 10))
        textView.textStorage?.setAttributedString(NSAttributedString(string: "one two one two one"))
        applyNSSearchHighlight(in: textView, term: "one", focusedOccurrence: 1)
        XCTAssertEqual(highlights(in: textView).map(\.range),
                       [NSRange(location: 0, length: 3), NSRange(location: 8, length: 3),
                        NSRange(location: 16, length: 3)])
        XCTAssertEqual(highlights(in: textView).map(\.focused), [false, true, false])

        applyNSSearchHighlight(in: textView, term: "", focusedOccurrence: nil)
        XCTAssertTrue(highlights(in: textView).isEmpty, "an empty term clears the previous highlight")
    }

    // MARK: - Tables (TS-D9): count on the rendered string == what is highlighted

    private var theme: MarkdownTheme { MarkdownTheme.cached(for: .light) }

    private struct Table {
        let block: MarkdownBlock
        let headers: [String]
        let rows: [[String]]
        let alignments: [TextAlignment]
        var style: TableStyle = .grid
    }

    private func tables(in blocks: [MarkdownBlock]) -> [Table] {
        blocks.compactMap { block in
            guard case .table(let headers, let rows, let alignments, let style) = block.content else { return nil }
            return Table(block: block, headers: headers, rows: rows, alignments: alignments, style: style)
        }
    }

    private func onlyTable(_ markdown: String) -> Table {
        let found = tables(in: parse(markdown))
        XCTAssertEqual(found.count, 1, "fixture must hold exactly one table")
        return found[0]
    }

    private func build(_ table: Table, theme: MarkdownTheme? = nil, fontScale: CGFloat = 1) -> TableText {
        TableTextBuilder.build(headers: table.headers, rows: table.rows, alignments: table.alignments,
                               style: table.style, theme: theme ?? self.theme, fontScale: fontScale)
    }

    /// A text view set up as `TableTextRepresentable.makeNSView` sets it up,
    /// holding the builder's string (the view itself is not compiled into the
    /// test target).
    private func tableTextView(_ table: TableText) -> NSTextView {
        let textView = NSTextView(frame: NSRect(x: 0, y: 0, width: 600, height: 10))
        textView.configureForSelfSizing()
        textView.installDocumentSelectionLayoutManager()
        textView.textStorage?.setAttributedString(table.string)
        textView.layoutManager?.ensureLayout(for: textView.textContainer!)
        return textView
    }

    /// Every match's text, focused or not, is drawn in the marks' ink — a
    /// front-matter key (secondary colour) and a value alike (the ink
    /// replaces 1.17's text-colour focus, which read at 1.65 : 1 on Nord);
    /// text outside a match keeps its colour; the next call clears the ink.
    func testEveryMatchOnAPropertiesTableIsDrawnInTheMarksInk() throws {
        let table = onlyTable("---\nauthor: Ann\nnote: by author\n---\n")
        XCTAssertEqual(table.style, .properties)
        let built = build(table)
        let textView = tableTextView(built)
        let layoutManager = try XCTUnwrap(textView.layoutManager)
        let keys = built.layout.firstColumnRanges
        XCTAssertEqual(keys.map { (built.string.string as NSString).substring(with: $0) }, ["author", "note"])
        func temporaryForeground(at index: Int) -> NSColor? {
            layoutManager.temporaryAttribute(.foregroundColor, atCharacterIndex: index, effectiveRange: nil) as? NSColor
        }
        let valueMatch = (built.string.string as NSString).range(of: "author", options: .backwards)
        let outside = (built.string.string as NSString).range(of: "Ann")
        for focused in [0, 1] {
            applyNSSearchHighlight(in: textView, term: "author", focusedOccurrence: focused)
            for index in [keys[0].location, NSMaxRange(keys[0]) - 1, valueMatch.location, NSMaxRange(valueMatch) - 1] {
                XCTAssertEqual(temporaryForeground(at: index), SearchHighlight.ink, "focused \(focused), at \(index)")
            }
            XCTAssertNil(temporaryForeground(at: outside.location), "text outside a match keeps its colour")
            XCTAssertNil(temporaryForeground(at: keys[1].location), "a key without a match keeps its colour")
        }
        applyNSSearchHighlight(in: textView, term: "", focusedOccurrence: nil)
        XCTAssertNil(temporaryForeground(at: keys[0].location), "cleared with the marks")
    }

    /// Text on a match reads in every built-in look (WCAG AA, each palette
    /// on its own side), whatever drew it: body text, a link, a secondary
    /// run (a footnote), a heading, inline code and a code block's tokens
    /// all take the ink, and the ink reads on both marks over the page.
    func testTextOnAMatchReadsInEveryBuiltInLook() throws {
        for name in ThemeName.allBuiltIn {
            for scheme in [ColorScheme.light, .dark] where name == ThemeName.auto || scheme == .light {
                let theme = MarkdownTheme.theme(named: name, colorScheme: scheme)
                let renderer = MarkdownRenderer(theme: theme, fontScale: 1)
                var runs = renderer.renderHeader("Find in a heading", level: 2)
                runs.append(AttributedString("\n"))
                runs.append(renderer.renderInline("Find in text, [find in a link](https://example.com), `find in code`"))
                var note = AttributedString("\nFind in a footnote")
                note.setDualForeground(theme.secondaryTextColor)
                runs.append(note)
                runs.append(AttributedString("\n"))
                let string = NSMutableAttributedString(
                    attributedString: try NSAttributedString(runs, including: \.appKit))
                string.append(BlockTextConverter.highlightedCode("let find = \"find\" // find", language: "swift",
                                                                 theme: theme, fontScale: 1))
                let textView = NSTextView(frame: NSRect(x: 0, y: 0, width: 600, height: 200))
                textView.textStorage?.setAttributedString(string)
                let layoutManager = try XCTUnwrap(textView.layoutManager)
                applyNSSearchHighlight(in: textView, term: "find", focusedOccurrence: 0)
                let matches = searchMatchRanges(in: string.string, term: "find")
                XCTAssertEqual(matches.count, 8, "heading, text, link, code span, footnote, three in the code line")
                for match in matches {
                    for index in match.location..<NSMaxRange(match) {
                        XCTAssertEqual(layoutManager.temporaryAttribute(.foregroundColor, atCharacterIndex: index,
                                                                        effectiveRange: nil) as? NSColor,
                                       SearchHighlight.ink, "\(name) \(scheme): at \(index)")
                    }
                }
                NSAppearance(named: theme.isDark ? .darkAqua : .aqua)!.performAsCurrentDrawingAppearance {
                    let page = MathGround.page(theme)
                    for (mark, what) in [(SearchHighlight.other, "a match"), (SearchHighlight.focused, "the focused match")] {
                        XCTAssertGreaterThanOrEqual(MathColorRule.contrast(SearchHighlight.ink,
                                                                           on: MathGround.composite(mark, over: page)) ?? 0,
                                                    MathColorRule.minimumContrast, "\(theme.name) \(scheme): \(what)")
                    }
                }
            }
        }
    }

    /// The temporary background runs `applyNSSearchHighlight` left, in order.
    private func highlights(in textView: NSTextView) -> [(range: NSRange, focused: Bool)] {
        guard let layoutManager = textView.layoutManager, let length = textView.textStorage?.length else { return [] }
        var result: [(range: NSRange, focused: Bool)] = []
        var index = 0
        while index < length {
            var effective = NSRange(location: 0, length: 0)
            let value = layoutManager.temporaryAttribute(.backgroundColor, atCharacterIndex: index,
                                                         effectiveRange: &effective)
            if let color = value as? NSColor {
                result.append((effective, color.isEqual(NSColor.systemOrange)))
            }
            index = max(NSMaxRange(effective), index + 1)
        }
        return result
    }

    private func count(_ term: String, in markdown: String) -> Int {
        DocumentSearch.computeMatches(in: parse(markdown), term: term).matchBlockIds.count
    }

    /// The off-main string (`plainString`, no NSTextTable) is the view's string,
    /// character for character — including headerless, ragged, header-only,
    /// empty cells, links, code and emphasis — and does not depend on the theme
    /// or the zoom.
    func testTablePlainStringEqualsTheViewString() {
        let fixtures = [
            "| Name | Role |\n|---|---|\n| **Ada** | `eng` |\n| [Grace](https://navy.mil) | *Admiral* |",
            "| | | |\n|---|---|---|\n| a | b |\n| one | two | three | four |\n| only |",
            "| Lonely | Header |\n|---|---|",
            "| A | | C |\n|:-|:-:|-:|\n| | x | |\n| ~~gone~~ | <https://auto.link> | 1 \\| 2 |",
        ]
        for markdown in fixtures {
            let table = onlyTable(markdown)
            let viewString = build(table).string.string
            for (theme, scale) in [(self.theme, CGFloat(1)), (MarkdownTheme.cached(for: .dark), 1.5),
                                   (self.theme, 0.75)] {
                XCTAssertEqual(TableTextBuilder.plainString(headers: table.headers, rows: table.rows,
                                                            alignments: table.alignments, style: table.style,
                                                            theme: theme, fontScale: scale),
                               viewString, markdown)
                XCTAssertEqual(build(table, theme: theme, fontScale: scale).string.string, viewString, markdown)
            }
        }
    }

    func testTableTermInsideBoldCodeAndLinkTextIsCountedOnceAndHighlighted() {
        let markdown = "| A | B | C |\n|---|---|---|\n| **needle** | `needle` | [needle](https://example.com/x) |"
        XCTAssertEqual(count("needle", in: markdown), 3)

        let textView = tableTextView(build(onlyTable(markdown)))
        applyNSSearchHighlight(in: textView, term: "needle", focusedOccurrence: nil)
        let drawn = highlights(in: textView)
        XCTAssertEqual(drawn.count, 3)
        let string = textView.string as NSString
        XCTAssertEqual(drawn.map { string.substring(with: $0.range) }, ["needle", "needle", "needle"])
    }

    /// 1.12 counted these on the cells' markdown and never drew them (and the
    /// focused occurrence drifted after such a cell).
    func testTableTermOnlyInMarkupOrURLIsNotCounted() {
        let markdown = "| Docs | Note |\n|---|---|\n| [guide](https://needle.example.org/page) | a **b** `c` |"
        XCTAssertEqual(count("needle", in: markdown), 0, "link URL")
        XCTAssertEqual(count("example.org", in: markdown), 0, "link URL")
        XCTAssertEqual(count("**", in: markdown), 0, "emphasis markers")
        XCTAssertEqual(count("`", in: markdown), 0, "code markers")
        XCTAssertEqual(count("guide", in: markdown), 1, "the link text is what shows")
        XCTAssertEqual(count("a b c", in: markdown), 1, "rendered text across styles")
    }

    /// Every focused index lands on the k-th match in reading order (header
    /// band, then rows, left to right), in the right cell, with nothing else
    /// orange — headed, headerless and ragged tables.
    func testTableFocusedOccurrenceMapsToCellAndRangeInReadingOrder() {
        let cases: [(markdown: String, expected: [(band: Int, column: Int)])] = [
            ("| x key | **x** |\n|---|---|\n| `x` and x | [x](https://x.example) |\n| none | [y](https://x.y) |",
             [(0, 0), (0, 1), (1, 0), (1, 0), (1, 1)]),
            // Headerless: band 0 is the first data row; the hidden header has
            // no cells to match.
            ("| | |\n|---|---|\n| a x | b |\n| c | **x** x |",
             [(0, 0), (1, 1), (1, 1)]),
            // Ragged: a short row is padded with empty cells, so the cells
            // after it keep their columns.
            ("| H1 | H2 | H3 |\n|---|---|---|\n| x |\n| p | q | x |\n| | x |",
             [(1, 0), (2, 2), (3, 1)]),
        ]
        for (markdown, expected) in cases {
            let table = onlyTable(markdown)
            let built = build(table)
            let results = DocumentSearch.computeMatches(in: [table.block], term: "x")
            XCTAssertEqual(results.matchBlockIds.count, expected.count, markdown)

            let textView = tableTextView(built)
            let string = textView.string as NSString
            for focused in 0..<expected.count {
                applyNSSearchHighlight(in: textView, term: "x", focusedOccurrence: focused)
                let drawn = highlights(in: textView)
                XCTAssertEqual(drawn.count, expected.count, "count == highlights: \(markdown)")
                XCTAssertEqual(drawn.filter(\.focused).count, 1, markdown)
                guard focused < drawn.count else { continue }
                XCTAssertTrue(drawn[focused].focused, "focused \(focused) is the \(focused)-th highlight: \(markdown)")
                let range = drawn[focused].range
                XCTAssertEqual(string.substring(with: range), "x", markdown)
                guard let cell = built.layout.cell(containing: range.location) else {
                    XCTFail("highlight outside every cell: \(markdown)"); continue
                }
                XCTAssertEqual(cell.band, expected[focused].band, "focused \(focused): \(markdown)")
                XCTAssertEqual(cell.column, expected[focused].column, "focused \(focused): \(markdown)")
                XCTAssertTrue(NSLocationInRange(range.location, built.layout.cellRanges[cell.band][cell.column])
                              && NSMaxRange(range) <= NSMaxRange(built.layout.cellRanges[cell.band][cell.column]),
                              "the match lies inside its cell: \(markdown)")
            }
        }
    }

    /// "İ" (U+0130) lowercases to two UTF-16 units. The ranges must still be
    /// the ORIGINAL string's — in a table one such character used to shift
    /// every later highlight by one.
    func testLengthChangingLowercaseDoesNotShiftRanges() {
        let text = "İstanbul and x, then X"
        let expected = [(text as NSString).range(of: "x"), (text as NSString).range(of: "X")]
        XCTAssertEqual(searchMatchRanges(in: text, term: "x"), expected)
        XCTAssertEqual(searchMatchRanges(in: text, term: "STANBUL"), [NSRange(location: 1, length: 7)],
                       "case-insensitive on the original string")
        XCTAssertEqual(searchMatchRanges(in: text, term: "İ"), [NSRange(location: 0, length: 1)])

        // A text row through the shared highlight.
        let textView = NSTextView(frame: NSRect(x: 0, y: 0, width: 300, height: 10))
        textView.textStorage?.setAttributedString(NSAttributedString(string: text))
        applyNSSearchHighlight(in: textView, term: "x", focusedOccurrence: 1)
        XCTAssertEqual(highlights(in: textView).map(\.range), expected)
        XCTAssertEqual(highlights(in: textView).map(\.focused), [false, true])

        // A table: "İstanbul" in the first cell, the term in later cells.
        let markdown = "| İstanbul | x |\n|---|---|\n| **x** İ | [x](https://x.example) |"
        let table = onlyTable(markdown)
        let built = build(table)
        let string = built.string.string as NSString
        var original: [NSRange] = []
        var location = 0
        while true {
            let found = string.range(of: "x", options: [],
                                     range: NSRange(location: location, length: string.length - location))
            if found.location == NSNotFound { break }
            original.append(found)
            location = NSMaxRange(found)
        }
        XCTAssertEqual(original.count, 3)
        XCTAssertEqual(DocumentSearch.computeMatches(in: [table.block], term: "x").matchBlockIds.count, 3)
        let tableView = tableTextView(built)
        for focused in 0..<original.count {
            applyNSSearchHighlight(in: tableView, term: "x", focusedOccurrence: focused)
            let drawn = highlights(in: tableView)
            XCTAssertEqual(drawn.map(\.range), original, "count == highlights, original coordinates")
            XCTAssertEqual(drawn.firstIndex(where: \.focused), focused)
        }
    }

    /// A text row containing "İ": its count is exactly what its view
    /// highlights, for every term (the count used the lowercased Swift
    /// `String.range` loop while the highlight used `searchMatchRanges`, which
    /// searches the original `.caseInsensitive` when lowercasing changes the
    /// length — the two disagreed, e.g. on a dotted capital next to a
    /// combining dot).
    func testTextRowWithDottedCapitalCountEqualsHighlights() throws {
        let theme = MarkdownTheme.cached(for: .light)
        let markdown = "İİi\u{307} İstanbul, istanbul and ISTANBUL; x İ x."
        let blocks = parse(markdown)
        let block = try XCTUnwrap(blocks.first)
        guard case .text(let attributed) = block.content else { return XCTFail("not a text row") }
        let shown = BlockTextConverter.makeNSAttributedString(from: attributed, hasInlineMath: false,
                                                              theme: theme, fontScale: 1, math: .none)
        let textView = NSTextView(frame: NSRect(x: 0, y: 0, width: 600, height: 10))
        textView.textStorage?.setAttributedString(shown)
        for term in ["i", "I", "İ", "stanbul", "ISTANBUL", "x", "İ\u{307}", "\u{307}", "i\u{307}"] {
            let tag = "term \(term.unicodeScalars.map { String($0.value, radix: 16) })"
            // What `applyNSSearchHighlight` draws, one range per occurrence
            // (adjacent runs of the drawn attribute would merge, so the
            // drawing is checked by total length).
            let occurrences = searchMatchRanges(in: textView.string, term: term)
            applyNSSearchHighlight(in: textView, term: term, focusedOccurrence: nil)
            XCTAssertEqual(highlights(in: textView).map(\.range.length).reduce(0, +),
                           occurrences.map(\.length).reduce(0, +), tag)
            let counted = DocumentSearch.computeMatches(in: blocks, term: term).matchBlockIds.count
            XCTAssertEqual(counted, occurrences.count, tag)
        }
    }

    /// Paragraphs and tables interleave in document order; each table counts
    /// its rendered matches only.
    func testMixedDocumentCountsParagraphsAndTablesInOrder() {
        let markdown = """
        A needle before.

        | Col | [needle](https://needle.example) |
        |---|---|
        | needle **needle** | `x` |

        Between, needle needle.

        | | |
        |---|---|
        | [text](https://needle.example) | none |

        After: needle.
        """
        let blocks = parse(markdown)
        let ids = DocumentSearch.computeMatches(in: blocks, term: "needle").matchBlockIds
        let kinds = ids.map { id -> String in
            guard let block = blocks.first(where: { $0.id == id }) else { return "?" }
            if case .table = block.content { return "table" }
            return "text"
        }
        XCTAssertEqual(kinds, ["text", "table", "table", "table", "text", "text", "text"])
        XCTAssertEqual(Set(ids.filter { $0.hasPrefix("table-") }).count, 1,
                       "the second table only has the term in a URL")
    }

    /// `MarkdownView` passes the measurer's strings; one built from THIS block
    /// is used, one left over from another parse under the same positional id
    /// is not (the view applies the same rule before installing it).
    func testMeasuredTableStringIsUsedOnlyWhenItBelongsToTheBlock() {
        let table = onlyTable("| A |\n|---|\n| needle |")
        let other = onlyTable("| A |\n|---|\n| needle needle needle |")
        let block = [table.block]

        let own = DocumentSearch.computeMatches(in: block, term: "needle",
                                                tables: [table.block.id: build(table)],
                                                theme: theme, fontScale: 1)
        XCTAssertEqual(own.matchBlockIds.count, 1)

        let stale = DocumentSearch.computeMatches(in: block, term: "needle",
                                                  tables: [table.block.id: build(other)],
                                                  theme: theme, fontScale: 1)
        XCTAssertEqual(stale.matchBlockIds.count, 1, "a TableText of another block is ignored")

        let otherScale = DocumentSearch.computeMatches(in: block, term: "needle",
                                                       tables: [table.block.id: build(other, fontScale: 1.5)],
                                                       theme: theme, fontScale: 1.5)
        XCTAssertEqual(otherScale.matchBlockIds.count, 1)
    }

    // MARK: - Text kinds (1.14.1): count on the RENDERED string == what is highlighted

    /// Stand-in for SwiftMath (not compiled into the test bundle): every
    /// formula typesets, as the real engine does for valid LaTeX.
    private let typesettingMath = MathRendering(
        inlineImage: { _, _, _ in NSImage(size: NSSize(width: 24, height: 12)) },
        displayHeight: { _, _, _ in 40 })

    /// The string `block`'s view installs, built the way the VIEW builds it —
    /// independently of `DocumentSearch`: quote and alert bodies through
    /// `renderQuotedBody`, headings through `renderHeader` (HeadingBlockView),
    /// paragraphs as parsed, all through the converter, inline math with a
    /// typesetting engine. Nil for kinds without a TextBlockView.
    private func viewString(of block: MarkdownBlock, theme: MarkdownTheme, fontScale: CGFloat = 1) -> NSAttributedString? {
        let renderer = MarkdownRenderer(theme: theme, fontScale: fontScale)
        func convert(_ attributed: AttributedString, math hasMath: Bool) -> NSAttributedString {
            BlockTextConverter.makeNSAttributedString(from: attributed, hasInlineMath: hasMath, theme: theme,
                                                      fontScale: fontScale, math: typesettingMath)
        }
        switch block.content {
        case .text(let attributed):
            return convert(attributed, math: BlockTextConverter.containsInlineMath(attributed))
        case .blockquote(let content, _):
            return convert(renderer.renderQuotedBody(content), math: false)
        case .alert(_, let content):
            return content.isEmpty ? nil : convert(renderer.renderQuotedBody(content), math: false)
        case .heading(let level, let title, _):
            return convert(renderer.renderHeader(title, level: level), math: false)
        default:
            return nil
        }
    }

    private let renderedFixtures = [
        // Blockquote: emphasis, code, a link, an autolink, a footnote ref, an
        // escaped character, HTML entities, a nested quote marker.
        "> **needle** and `needle` and [needle](https://needle.example.com/x) <https://auto.example.org>"
            + " see[^1] a\\*b &amp; &copy; x\n>\n> > deeper needle",
        // Alert body with the same markup.
        "> [!NOTE]\n> **needle** `code` [link](https://needle.example.com) a\\*b &amp; ~~gone~~ needle",
        // Headings.
        "# **needle** `code` [link](https://needle.example.com) a\\*b &amp; *x*",
        "## Install with `brew` — see [the guide](https://example.com/guide#needle)",
        // Paragraph with inline math: terms inside and outside the formula.
        "x outside $x^2 + y$ and x again, $\\frac{a}{b}$ then y",
        // Paragraph: markup and a footnote ref.
        "**needle** in [text](https://needle.example) and `needle`[^n]\n\n[^n]: needle def",
    ]

    private let renderedTerms = ["needle", "**", "`", "https", "example", "auto", "*", "\\", "&amp;", "&",
                                 "©", "[^1]", "[", "]", "(", ">", "~~", "gone", "x", "x^2", "$", "y",
                                 "frac", "{", "code", "link", "guide", "1", "brew", "#"]

    /// The invariant, per block and term: `computeMatches` counts exactly the
    /// occurrences the block's highlight draws on the string its view shows —
    /// with the measurer's strings AND with the fallback (no measured
    /// strings, as before the first layout); the fallback string IS the view
    /// string; and every focused occurrence paints the k-th highlight.
    func testTextKindsCountEqualsHighlightsOnTheViewString() {
        for theme in [MarkdownTheme.cached(for: .light), MarkdownTheme.cached(for: .dark)] {
            for markdown in renderedFixtures {
                let blocks = MarkdownBlockParser(theme: theme).parse(markdown)
                let measured = BlockHeightMeasurer.measure(blocks: blocks, theme: theme, fontScale: 1,
                                                           contentWidth: 600, math: typesettingMath)
                let renderer = MarkdownRenderer(theme: theme, fontScale: 1)
                for block in blocks {
                    guard let shown = viewString(of: block, theme: theme) else { continue }
                    XCTAssertEqual(DocumentSearch.displayedString(of: block, converted: [:], renderer: renderer),
                                   shown.string, "fallback == view string: \(block.id) in \(markdown)")
                    XCTAssertEqual(DocumentSearch.displayedString(of: block, converted: measured.converted,
                                                                  renderer: renderer),
                                   shown.string, "measured == view string: \(block.id) in \(markdown)")

                    let textView = NSTextView(frame: NSRect(x: 0, y: 0, width: 600, height: 10))
                    textView.textStorage?.setAttributedString(shown)
                    for term in renderedTerms {
                        let tag = "\(block.id) term \(term) in \(markdown)"
                        let drawn = searchMatchRanges(in: textView.string, term: term)
                        for converted in [[:], measured.converted] {
                            let counted = DocumentSearch.computeMatches(in: [block], term: term, converted: converted,
                                                                        theme: theme, fontScale: 1)
                            XCTAssertEqual(counted.matchBlockIds.count, drawn.count, tag)
                        }
                        // What the highlight paints (adjacent runs merge, so
                        // compare total length) and where the orange one is.
                        for focused in 0..<drawn.count {
                            applyNSSearchHighlight(in: textView, term: term, focusedOccurrence: focused)
                            let painted = highlights(in: textView)
                            XCTAssertEqual(painted.map(\.range.length).reduce(0, +),
                                           drawn.map(\.length).reduce(0, +), tag)
                            let orange = painted.filter(\.focused).map(\.range)
                            XCTAssertEqual(orange, [drawn[focused]], "focused \(focused): \(tag)")
                        }
                    }
                }
            }
        }
    }

    /// The concrete 1.14.0 bugs: markup, URLs and LaTeX were counted although
    /// nothing is drawn there; the shown text still counts.
    func testMarkupURLsAndFormulasAreNotCountedInTextKinds() {
        let quote = "> **bold** `code` [label](https://hidden.example/path) a\\*b &amp; done"
        XCTAssertEqual(count("**", in: quote), 0, "emphasis markers")
        XCTAssertEqual(count("`", in: quote), 0, "code markers")
        XCTAssertEqual(count("hidden", in: quote), 0, "link URL")
        XCTAssertEqual(count("\\", in: quote), 0, "escape")
        XCTAssertEqual(count("bold code label a*b", in: quote), 1, "rendered text across styles")
        // Character references are drawn decoded (`HTMLEntities`, as on
        // GitHub): the drawn "&" is counted, the source "&amp;" is not.
        XCTAssertEqual(count("&amp;", in: quote), 0)
        XCTAssertEqual(count("a*b & done", in: quote), 1)

        let alert = "> [!WARNING]\n> **bold** [label](https://hidden.example)"
        XCTAssertEqual(count("**", in: alert), 0)
        XCTAssertEqual(count("hidden", in: alert), 0)
        XCTAssertEqual(count("warning", in: alert), 0, "the alert title is chrome, never highlighted")
        XCTAssertEqual(count("bold label", in: alert), 1)

        let heading = "## **Bold** and [label](https://hidden.example)"
        XCTAssertEqual(count("**", in: heading), 0)
        XCTAssertEqual(count("hidden", in: heading), 0)
        XCTAssertEqual(count("bold and label", in: heading), 1)

        let math = "x before $x^2 + y$ and x after"
        XCTAssertEqual(count("x", in: math), 2, "only the drawn x's — the formula is an attachment")
        XCTAssertEqual(count("x^2", in: math), 0)
        XCTAssertEqual(count("$", in: math), 0)
        XCTAssertEqual(count("\u{FFFC}", in: math), 1, "the attachment character the view draws")
    }

    /// The focused block occurrence after a match in markup: 1.14.0 counted
    /// the quote's URL hit first, so ⌘G's second step pointed at an
    /// occurrence the highlight does not have.
    func testFocusedOccurrenceInAQuoteFollowsTheDrawnMatches() {
        let blocks = parse("> [one](https://needle.example) needle and needle")
        let ids = DocumentSearch.computeMatches(in: blocks, term: "needle").matchBlockIds
        XCTAssertEqual(ids.count, 2)
        XCTAssertEqual(DocumentSearch.focus(in: ids, at: 1)?.occurrence, 1)
        XCTAssertNil(DocumentSearch.focus(in: ids, at: 2), "no third occurrence to focus")
    }

    // MARK: - A line break counts as a space

    /// The string `block`'s view shows: a text kind's (`viewString`) or a
    /// table's (the builder's, as `TableTextView` installs it).
    private func shownString(of block: MarkdownBlock) -> NSAttributedString? {
        if let shown = viewString(of: block, theme: theme) { return shown }
        guard case .table(let headers, let rows, let alignments, let style) = block.content else { return nil }
        return build(Table(block: block, headers: headers, rows: rows, alignments: alignments, style: style)).string
    }

    /// `findme<br>acrossbreak`: the reader sees "findme" end one line and
    /// "acrossbreak" start the next, and the query "findme acrossbreak" found
    /// nothing (before 1.17: "0 results"). For matching, the break
    /// (`MarkdownRenderer.lineBreak`, U+2028) counts as ONE space, in every
    /// text kind and in a table cell; a query without a space is unaffected.
    /// The match is the view string's own range, as long as the query (one
    /// UTF-16 unit for one), and its highlight covers both lines.
    func testAPhraseAcrossALineBreakIsFoundInEveryTextKind() throws {
        let fixtures = [
            "Some findme<br>acrossbreak text",
            "**Some findme<br>acrossbreak** text",
            "> Some findme<br>acrossbreak text",
            "> [!NOTE]\n> Some findme<br>acrossbreak text",
            "## Some findme<br>acrossbreak",
            "- Some findme<br>acrossbreak text",
            "- [x] Some findme<br>acrossbreak text",
            "1. Some findme<br>acrossbreak text",
            "Term\n: Some findme<br>acrossbreak text",
            "Note[^1]\n\n[^1]: Some findme<br>acrossbreak text",
            "| A | B |\n|---|---|\n| Some findme<br>acrossbreak | x |",
        ]
        for markdown in fixtures {
            let blocks = parse(markdown)
            let measured = BlockHeightMeasurer.measure(blocks: blocks, theme: theme, fontScale: 1,
                                                       contentWidth: 600, math: typesettingMath)
            for converted in [[:], measured.converted] {
                func count(_ term: String) -> Int {
                    DocumentSearch.computeMatches(in: blocks, term: term, converted: converted).matchBlockIds.count
                }
                for term in ["findme acrossbreak", "FINDME ACROSSBREAK", "me acr", "some findme acrossbreak"] {
                    XCTAssertEqual(count(term), 1, "\(term): \(markdown)")
                }
                XCTAssertEqual(count("findme"), 1, markdown)
                XCTAssertEqual(count("acrossbreak"), 1, markdown)
                XCTAssertEqual(count("findmeacrossbreak"), 0, "no space, no match: \(markdown)")
                XCTAssertEqual(count("findme  acrossbreak"), 0, "the break is ONE space: \(markdown)")
            }

            let block = try XCTUnwrap(blocks.first { shownString(of: $0)?.string.contains("acrossbreak") == true },
                                      markdown)
            let shown = try XCTUnwrap(shownString(of: block))
            let textView = NSTextView(frame: NSRect(x: 0, y: 0, width: 600, height: 10))
            textView.textStorage?.setAttributedString(shown)
            applyNSSearchHighlight(in: textView, term: "findme acrossbreak", focusedOccurrence: 0)
            let painted = highlights(in: textView)
            XCTAssertEqual(painted.count, 1, markdown)
            let range = try XCTUnwrap(painted.first, markdown).range
            XCTAssertTrue(painted[0].focused, markdown)
            XCTAssertEqual(range.length, ("findme acrossbreak" as NSString).length, markdown)
            XCTAssertEqual((shown.string as NSString).substring(with: range), "findme\u{2028}acrossbreak", markdown)
            let layoutManager = try XCTUnwrap(textView.layoutManager)
            layoutManager.ensureLayout(for: try XCTUnwrap(textView.textContainer))
            var lines = 0
            layoutManager.enumerateLineFragments(
                forGlyphRange: layoutManager.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
            ) { _, _, _, _, _ in lines += 1 }
            XCTAssertEqual(lines, 2, "highlighted on both lines: \(markdown)")
            let rect = try XCTUnwrap(textView.searchMatchRect(term: "findme acrossbreak", occurrence: 0), markdown)
            XCTAssertGreaterThan(rect.height, layoutManager.defaultLineHeight(for: NSFont.systemFont(ofSize: 14)),
                                 "the focused match's rect spans both lines: \(markdown)")
        }
    }

    /// Counts and ⌘G order stay right: matches across a break and on one
    /// line are separate occurrences in reading order, and each focused
    /// occurrence paints the k-th highlight of its block.
    /// Since 1.17 a HARD break — two trailing spaces, a trailing
    /// backslash, a line of nothing but `<br>` inside the paragraph — is the
    /// same line break as an inline `<br>`, so "findme acrossbreak" finds a
    /// phrase across it in every text kind that has one (before: 0 results,
    /// the break was a new paragraph). Roles only: one match, its highlight
    /// from "findme" to "acrossbreak" on both drawn lines.
    func testAPhraseAcrossAHardBreakIsFoundInEveryTextKind() throws {
        // (fixture, the prefix a continuation line of that kind carries)
        let kinds: [(String, String)] = [
            ("Some findme{B}acrossbreak text", ""),
            ("**Some findme{B}acrossbreak** text", ""),
            ("> Some findme{B}acrossbreak text", "> "),
            ("> [!NOTE]\n> Some findme{B}acrossbreak text", "> "),
            ("- Some findme{B}acrossbreak text", "  "),
            ("- [x] Some findme{B}acrossbreak text", "  "),
            ("1. Some findme{B}acrossbreak text", "   "),
            ("Term\n: Some findme{B}acrossbreak text", "  "),
            ("Note[^1]\n\n[^1]: Some findme{B}acrossbreak text", "    "),
        ]
        for (kind, prefix) in kinds {
            for hardBreak in ["  \n" + prefix, "\\\n" + prefix, "\n" + prefix + "<br>\n" + prefix] {
                let markdown = kind.replacingOccurrences(of: "{B}", with: hardBreak)
                let label = markdown.replacingOccurrences(of: "\n", with: "⏎")
                let blocks = parse(markdown)
                let measured = BlockHeightMeasurer.measure(blocks: blocks, theme: theme, fontScale: 1,
                                                           contentWidth: 600, math: typesettingMath)
                for converted in [[:], measured.converted] {
                    func count(_ term: String) -> Int {
                        DocumentSearch.computeMatches(in: blocks, term: term, converted: converted).matchBlockIds.count
                    }
                    for term in ["findme acrossbreak", "FINDME ACROSSBREAK", "me acr", "some findme acrossbreak"] {
                        XCTAssertEqual(count(term), 1, "\(term): \(label)")
                    }
                    XCTAssertEqual(count("findmeacrossbreak"), 0, "no space, no match: \(label)")
                    XCTAssertEqual(count("findme  acrossbreak"), 0, "the break is ONE space: \(label)")
                }

                let block = try XCTUnwrap(blocks.first { shownString(of: $0)?.string.contains("acrossbreak") == true },
                                          label)
                let shown = try XCTUnwrap(shownString(of: block))
                let textView = NSTextView(frame: NSRect(x: 0, y: 0, width: 600, height: 10))
                textView.textStorage?.setAttributedString(shown)
                applyNSSearchHighlight(in: textView, term: "findme acrossbreak", focusedOccurrence: 0)
                let painted = highlights(in: textView)
                XCTAssertEqual(painted.count, 1, label)
                let range = try XCTUnwrap(painted.first, label).range
                let covered = (shown.string as NSString).substring(with: range)
                XCTAssertTrue(covered.hasPrefix("findme") && covered.hasSuffix("acrossbreak"), "\(covered): \(label)")
                let layoutManager = try XCTUnwrap(textView.layoutManager)
                layoutManager.ensureLayout(for: try XCTUnwrap(textView.textContainer))
                var lines = 0
                layoutManager.enumerateLineFragments(
                    forGlyphRange: layoutManager.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
                ) { _, _, _, _, _ in lines += 1 }
                XCTAssertEqual(lines, 2, "highlighted on both lines: \(label)")
            }
        }
    }

    func testMatchesAcrossALineBreakKeepTheirReadingOrder() throws {
        let markdown = "one two, one<br>two, one two\n\n- one<br>two\n\n| one<br>two | one two |\n|---|---|\n| x | y |"
        let blocks = parse(markdown)
        XCTAssertEqual(blocks.count, 3)
        let ids = DocumentSearch.computeMatches(in: blocks, term: "One Two").matchBlockIds
        XCTAssertEqual(ids, [blocks[0].id, blocks[0].id, blocks[0].id, blocks[1].id, blocks[2].id, blocks[2].id])
        XCTAssertEqual(DocumentSearch.focus(in: ids, at: 1)?.occurrence, 1)
        XCTAssertEqual(DocumentSearch.focus(in: ids, at: 5)?.occurrence, 1)

        for block in [blocks[0], blocks[2]] {
            let shown = try XCTUnwrap(shownString(of: block))
            let string = shown.string as NSString
            let expected = ["one two", "one\u{2028}two"].flatMap { phrase -> [NSRange] in
                var found: [NSRange] = []
                var location = 0
                while case let range = string.range(of: phrase, range: NSRange(location: location,
                                                                               length: string.length - location)),
                      range.location != NSNotFound {
                    found.append(range)
                    location = NSMaxRange(range)
                }
                return found
            }.sorted { $0.location < $1.location }
            XCTAssertEqual(searchMatchRanges(in: shown.string, term: "one two"), expected, block.id)
            let textView = NSTextView(frame: NSRect(x: 0, y: 0, width: 600, height: 10))
            textView.textStorage?.setAttributedString(shown)
            for focused in expected.indices {
                applyNSSearchHighlight(in: textView, term: "one two", focusedOccurrence: focused)
                XCTAssertEqual(highlights(in: textView).filter(\.focused).map(\.range), [expected[focused]],
                               "focused \(focused) in \(block.id)")
            }
        }
    }

    /// The matcher itself: the break is a space only for a query with a
    /// space; ranges stay the original's, also where lowercasing changes the
    /// length ("İ": the case-insensitive search on the original); a query
    /// holding the break itself still finds it.
    /// A query of nothing but white space never matches a break: " " counts
    /// the spaces the document draws, as before 1.17, and ⌘G never stops on
    /// a match that draws nothing (" " went 8 -> 15). A break
    /// counts as a space only in a match that also holds visible text.
    func testAQueryOfSpacesAloneNeverMatchesABreak() {
        let lineBreak = MarkdownRenderer.lineBreak
        let text = "a b\(lineBreak)c  d\(lineBreak)\(lineBreak)e"
        XCTAssertEqual(searchMatchRanges(in: text, term: " "),
                       [NSRange(location: 1, length: 1), NSRange(location: 5, length: 1), NSRange(location: 6, length: 1)])
        XCTAssertEqual(searchMatchRanges(in: text, term: "  "), [NSRange(location: 5, length: 2)])
        XCTAssertEqual(searchMatchRanges(in: text, term: "b c"), [NSRange(location: 2, length: 3)])
        let blocks = parse("one two<br>three\n\n- four<br>five six\n\n| a<br>b | c d |\n|---|---|\n| x | y |")
        let spaces = blocks.compactMap { shownString(of: $0)?.string }
            .map { $0.filter { $0 == " " }.count }.reduce(0, +)
        XCTAssertEqual(DocumentSearch.computeMatches(in: blocks, term: " ").matchBlockIds.count, spaces)
        XCTAssertEqual(DocumentSearch.computeMatches(in: blocks, term: "two three").matchBlockIds.count, 1)
    }

    func testTheMatcherTakesALineBreakForASpace() {
        let lineBreak = MarkdownRenderer.lineBreak
        XCTAssertEqual(searchMatchRanges(in: "a\(lineBreak)b", term: "A B"), [NSRange(location: 0, length: 3)])
        XCTAssertEqual(searchMatchRanges(in: "a\(lineBreak)b a b", term: "a b"),
                       [NSRange(location: 0, length: 3), NSRange(location: 4, length: 3)])
        XCTAssertEqual(searchMatchRanges(in: "a\(lineBreak)b", term: "ab"), [])
        XCTAssertEqual(searchMatchRanges(in: "a\(lineBreak)b", term: "a\(lineBreak)b"), [NSRange(location: 0, length: 3)])
        XCTAssertEqual(searchMatchRanges(in: "a\(lineBreak)b c", term: "a\(lineBreak)b c"),
                       [NSRange(location: 0, length: 5)])
        XCTAssertEqual(searchMatchRanges(in: "a\nb", term: "a b"), [], "a new paragraph is no space")
        let dotted = "İ findme\(lineBreak)acrossbreak"
        let expected = [(dotted as NSString).range(of: "findme\(lineBreak)acrossbreak")]
        XCTAssertEqual(searchMatchRanges(in: dotted, term: "FINDME ACROSSBREAK"), expected)
        // The same text as a view's storage hands it over: a bridged
        // `NSString`, not UTF-8 — the matcher's other way to the break, taken
        // when lowercasing changes the length (it searches the original).
        let bridged = NSString(string: dotted) as String
        XCTAssertNil(bridged.utf8.withContiguousStorageIfAvailable { _ in true }, "a bridged string")
        XCTAssertEqual(searchMatchRanges(in: bridged, term: "FINDME ACROSSBREAK"), expected)
        let textView = NSTextView(frame: NSRect(x: 0, y: 0, width: 300, height: 10))
        textView.textStorage?.setAttributedString(NSAttributedString(string: dotted))
        XCTAssertNil(textView.string.utf8.withContiguousStorageIfAvailable { _ in true }, "a view's storage")
        applyNSSearchHighlight(in: textView, term: "findme acrossbreak", focusedOccurrence: 0)
        XCTAssertEqual(highlights(in: textView).map(\.range), expected, "a view's storage")
    }

    /// The cost stays the matcher's: linear in the text with a break on
    /// every line and a query with a space (`CostScaling`: linear ~8x,
    /// quadratic ~64x), never the clock.
    func testMatchingAcrossLineBreaksStaysLinear() {
        let cost = CostScaling.compare(small: 2_000, limit: 24) { count in
            let text = String(repeating: "word\(MarkdownRenderer.lineBreak)other filler ", count: count)
            XCTAssertEqual(searchMatchRanges(in: text, term: "word other").count, count)
            return { _ = searchMatchRanges(in: text, term: "word other") }
        }
        XCTAssertLessThan(cost.ratio, 24, cost.description)
    }

    // MARK: - Written sub- and superscripts (H₂O, 1.19)

    /// A script character of the text reads as the character it stands for,
    /// one the reader typed only as itself; the range is the text's own.
    func testTheMatcherReadsAWrittenScriptAsItsCharacter() {
        func found(_ term: String, in text: String) -> [String] {
            searchMatchRanges(in: text, term: term).map { (text as NSString).substring(with: $0) }
        }
        XCTAssertEqual(searchMatchRanges(in: "Water, H₂O, is wet", term: "H2O"), [NSRange(location: 7, length: 3)])
        XCTAssertEqual(found("h2o", in: "H₂O, H2O and h₂o"), ["H₂O", "H2O", "h₂o"])
        XCTAssertEqual(found("H₂O", in: "H₂O, H2O and h₂o"), ["H₂O", "h₂o"])
        XCTAssertEqual(found("x2", in: "x² x2 x₂ x³"), ["x²", "x2", "x₂"])
        XCTAssertEqual(found("x²", in: "x² x2 x₂ x³"), ["x²"])
        XCTAssertEqual(found("²", in: "2 x² 22 x₂ x2"), ["²"], "never the digits")
        XCTAssertEqual(found("²", in: "2 and 22"), [])
        XCTAssertEqual(found("2", in: "2 x² ₂ 3 ³"), ["2", "²", "₂"])
        XCTAssertEqual(found("10-3", in: "10⁻³ m, 10₋₃"), ["10⁻³", "10₋₃"])
        XCTAssertEqual(found("so42-", in: "SO₄²⁻"), ["SO₄²⁻"])
        XCTAssertEqual(found("xn + yi", in: "xⁿ + yᵢ"), ["xⁿ + yᵢ"])
        // A term with a script tells it from its character everywhere.
        XCTAssertEqual(found("x² + y2", in: "x² + y², x² + y2, x² + y₂"), ["x² + y2", "x² + y₂"])
        // What is no script form stays as it was: a fraction, an ordinal.
        XCTAssertEqual(found("1", in: "½ 1ª"), ["1"])
        XCTAssertEqual(found("a", in: "1ª a"), ["a"])
        // The text's other ways through the matcher: a break read as a
        // space, a lowercase of another length ("İ": the original is
        // searched), a bridged string.
        XCTAssertEqual(searchMatchRanges(in: "CO₂\(MarkdownRenderer.lineBreak)rises", term: "co2 rises"),
                       [NSRange(location: 0, length: 9)])
        for text in ["İ İ: H₂O", NSString(string: "İ İ: H₂O") as String] {
            XCTAssertEqual(searchMatchRanges(in: text, term: "h2o"), [NSRange(location: 5, length: 3)])
        }
        XCTAssertEqual(found("h2o", in: NSString(string: "é — H₂O") as String), ["H₂O"])
    }

    /// Every form a copy writes is read, and each is one unit of the text:
    /// a new form in `ScriptPlainText` needs nothing here.
    func testEveryScriptFormIsReadAsItsCharacter() {
        XCTAssertGreaterThan(ScriptPlainText.bases.count, 40)
        for (form, base) in ScriptPlainText.bases {
            let text = "ab" + String(utf16CodeUnits: [form], count: 1) + "cd"
            let term = "b" + String(utf16CodeUnits: [base], count: 1) + "c"
            XCTAssertEqual(searchMatchRanges(in: text, term: term), [NSRange(location: 1, length: 3)], text)
        }
    }

    /// In every kind of block the count is the number of highlights, each
    /// over the characters as drawn, for a written script as for a tagged one.
    func testAWrittenScriptIsFoundInEveryKindOfBlock() throws {
        let theme = MarkdownTheme.cached(for: .light)
        for markdown in ["Water is H₂O and H<sub>2</sub>O.", "- H₂O\n- H2O", "> H₂O, h₂o",
                         "> [!NOTE]\n> H₂O or H2O", "## H₂O and `H₂O`"] {
            let block = try XCTUnwrap(parse(markdown).first)
            let shown = try XCTUnwrap(viewString(of: block, theme: theme), markdown)
            let textView = NSTextView(frame: NSRect(x: 0, y: 0, width: 400, height: 10))
            textView.textStorage?.setAttributedString(shown)
            applyNSSearchHighlight(in: textView, term: "h2o", focusedOccurrence: 1)
            let drawn = highlights(in: textView)
            XCTAssertEqual(drawn.map { (shown.string as NSString).substring(with: $0.range).count }, [3, 3], markdown)
            XCTAssertEqual(drawn.map(\.focused), [false, true], markdown)
            XCTAssertEqual(DocumentSearch.computeMatches(in: [block], term: "h2o").matchBlockIds.count, 2, markdown)
        }
        XCTAssertEqual(count("h2o", in: "| H₂O | a |\n|---|---|\n| H2O | CO₂ |"), 2)
        XCTAssertEqual(count("h2o", in: "```\nH₂O\n```"), 1)
        XCTAssertEqual(count("²", in: "x² and 2 and x<sup>2</sup>"), 1)
    }

    #if DEBUG
    /// The cost: a text without a written script is never copied, however
    /// long the document (accents, dashes and Chinese share first bytes with
    /// the forms), and a script costs its own block once.
    func testOnlyABlockWithAWrittenScriptIsReadAgain() {
        let counter = DocumentSearch.scriptUnitsReadForTesting
        func unitsRead(_ markdown: String, term: String) -> Int {
            let blocks = parse(markdown)
            let before = counter.count
            _ = DocumentSearch.computeMatches(in: blocks, term: term)
            return counter.count - before
        }
        let plain = "Zażółć 2 gęślą — „jaźń”… 中文 ½ €\n\nWord 2\n\n"
        for paragraphs in [50, 200] {
            let text = String(repeating: plain, count: paragraphs)
            XCTAssertEqual(unitsRead(text, term: "word 2"), 0)
            XCTAssertEqual(unitsRead(text, term: "²"), 0)
            XCTAssertEqual(unitsRead(text + "It is H₂O.\n\n" + text, term: "word 2"), "It is H₂O.".utf16.count)
        }
    }
    #endif

    func testReadingWrittenScriptsStaysLinear() {
        let cost = CostScaling.compare(small: 2_000, limit: 24) { count in
            let text = String(repeating: "H₂O — x² 中 ", count: count)
            XCTAssertEqual(searchMatchRanges(in: text, term: "h2o").count, count)
            return { _ = searchMatchRanges(in: text, term: "h2o") }
        }
        XCTAssertLessThan(cost.ratio, 24, cost.description)
    }

    // MARK: - Re-run after a re-parse (1.14.1)

    func testFocusAfterRerunKeepsOrClampsAndNeverScrollsOnReparse() {
        // Typing: first match, scroll when there is one.
        XCTAssertEqual(DocumentSearch.focusedIndex(after: .termChanged, previous: 4, matchCount: 9), 0)
        XCTAssertTrue(DocumentSearch.scrollsToFocus(after: .termChanged, matchCount: 9))
        XCTAssertFalse(DocumentSearch.scrollsToFocus(after: .termChanged, matchCount: 0))
        // Re-parse: same index while it exists, the last match otherwise, 0
        // with none — and the document never moves.
        XCTAssertEqual(DocumentSearch.focusedIndex(after: .reparsed, previous: 4, matchCount: 9), 4)
        XCTAssertEqual(DocumentSearch.focusedIndex(after: .reparsed, previous: 4, matchCount: 5), 4)
        XCTAssertEqual(DocumentSearch.focusedIndex(after: .reparsed, previous: 4, matchCount: 3), 2)
        XCTAssertEqual(DocumentSearch.focusedIndex(after: .reparsed, previous: 4, matchCount: 0), 0)
        XCTAssertEqual(DocumentSearch.focusedIndex(after: .reparsed, previous: -1, matchCount: 3), 0)
        XCTAssertFalse(DocumentSearch.scrollsToFocus(after: .reparsed, matchCount: 9))
    }

    func testFocusMapsMatchIndexToBlockOccurrence() {
        let ids = ["a", "a", "b", "a", "b"]
        XCTAssertEqual(DocumentSearch.focus(in: ids, at: 0)?.blockId, "a")
        XCTAssertEqual(DocumentSearch.focus(in: ids, at: 0)?.occurrence, 0)
        XCTAssertEqual(DocumentSearch.focus(in: ids, at: 3)?.blockId, "a")
        XCTAssertEqual(DocumentSearch.focus(in: ids, at: 3)?.occurrence, 2)
        XCTAssertEqual(DocumentSearch.focus(in: ids, at: 4)?.blockId, "b")
        XCTAssertEqual(DocumentSearch.focus(in: ids, at: 4)?.occurrence, 1)
        XCTAssertNil(DocumentSearch.focus(in: ids, at: 5))
        XCTAssertNil(DocumentSearch.focus(in: ids, at: -1))
        XCTAssertNil(DocumentSearch.focus(in: [], at: 0))
    }

    /// A zoom re-parse renders the same characters, so a re-run finds the
    /// same matches and keeps the focus; an edit on disk that removes matches
    /// clamps it.
    func testRerunOverANewParseOfTheSameTerm() {
        let markdown = "> **needle** one\n\nneedle two needle\n\n# needle"
        let before = DocumentSearch.computeMatches(in: parse(markdown), term: "needle").matchBlockIds
        let zoomed = MarkdownBlockParser(theme: theme, fontScale: 1.5).parse(markdown)
        let after = DocumentSearch.computeMatches(in: zoomed, term: "needle", theme: theme, fontScale: 1.5).matchBlockIds
        XCTAssertEqual(after, before)
        XCTAssertEqual(DocumentSearch.focusedIndex(after: .reparsed, previous: 3, matchCount: after.count), 3)

        let edited = DocumentSearch.computeMatches(in: parse("needle"), term: "needle").matchBlockIds
        XCTAssertEqual(DocumentSearch.focusedIndex(after: .reparsed, previous: 3, matchCount: edited.count), 0)
    }

    // MARK: - Properties tables (front matter, v1.14.2)

    /// Front matter is counted on the rendered properties string (literal
    /// keys, rendered values) — the string the view highlights — and the
    /// off-main `plainString` equals the view string for the style.
    func testPropertiesTableCountsOnTheRenderedString() throws {
        let markdown = "---\ntitle: The **needle** post\nneedle key: \"[a](https://needle.example)\"\n"
            + "tags: [needle, x]\n---\nBody needle."
        let table = try XCTUnwrap(tables(in: parse(markdown)).first)
        XCTAssertEqual(table.style, .properties)
        let viewString = build(table).string.string
        XCTAssertEqual(viewString, "title\nThe needle post\nneedle key\na\ntags\nneedle, x\n")
        XCTAssertEqual(TableTextBuilder.plainString(headers: table.headers, rows: table.rows,
                                                    alignments: table.alignments, style: .properties,
                                                    theme: theme, fontScale: 1), viewString)
        // value, key, list item + the body; not the link URL.
        XCTAssertEqual(count("needle", in: markdown), 4)
        XCTAssertEqual(count("**", in: markdown), 0, "value markup is not text")
        XCTAssertEqual(count("example", in: markdown), 0, "link URL")

        let textView = tableTextView(build(table))
        applyNSSearchHighlight(in: textView, term: "needle", focusedOccurrence: nil)
        let drawn = highlights(in: textView)
        XCTAssertEqual(drawn.count, 3, "every counted table match is drawn")
        // One of them is inside the KEY cell "needle key" (band 1, column 0).
        let built = build(table)
        let key = built.layout.cellRanges[1][0]
        XCTAssertTrue(drawn.contains { NSIntersectionRange($0.range, key).length == 6 }, "a key match is highlighted")
        XCTAssertEqual(count("key", in: markdown), 1, "a term only in a key is counted")
    }
}

// MARK: - Untypesettable display math (1.14.3)

extension SearchTests {
    /// A formula shown as its ```latex source is searched as that code block:
    /// each occurrence counted once (not once as math and again as code).
    func testUntypesettableFormulaIsCountedOnceAsItsCodeBlock() {
        let engine = MathRendering(inlineImage: { _, _, _ in nil }, displayHeight: { _, _, _ in 40 },
                                   typesets: { !$0.contains("\\not") })
        let markdown = "$$\nV(e_1) \\not\\le V(e_2) \\quad \\land \\quad V(e_2) \\not\\le V(e_1)\n$$\n\nAfter."
        let blocks = engine.substitutingUntypesettableMath(in: parse(markdown))
        guard case .codeBlock = blocks[0].content else { return XCTFail("formula was not substituted") }

        let results = DocumentSearch.computeMatches(in: blocks, term: "\\not\\le")
        XCTAssertEqual(results.matchBlockIds, [blocks[0].id, blocks[0].id])
        XCTAssertEqual(DocumentSearch.computeMatches(in: blocks, term: "land").matchBlockIds, [blocks[0].id])
    }

    // MARK: - ⌘G within a block

    /// A step to another match of the SAME block used to scroll nothing — in
    /// a block taller than the window the next match could be off screen.
    func testAStepToAnotherMatchOfTheSameBlockScrollsWithinIt() {
        XCTAssertEqual(DocumentSearch.stepScroll(from: "a", to: "a"), .withinBlock)
        XCTAssertEqual(DocumentSearch.stepScroll(from: "a", to: "b"), .toBlock)
        XCTAssertEqual(DocumentSearch.stepScroll(from: nil, to: "b"), .toBlock)
        XCTAssertNil(DocumentSearch.stepScroll(from: "a", to: nil))
    }

    /// Where the list centres a match: the rect of the occurrence the
    /// highlight paints orange, in the text view's coordinates (its container
    /// inset included).
    /// #68 T2: a word with a sub- or superscript is ONE match and ONE word
    /// (the window's text holds no tags): Find counts "H2O" once and paints
    /// it whole, a double-click on any of its characters selects all of it,
    /// and the match stands on its line as the plain word does — the
    /// painted band and the scroll target where "H2O" written plain has them.
    func testAScriptedWordIsOneMatchAndOneWord() throws {
        let theme = MarkdownTheme.cached(for: .light)
        func view(_ markdown: String) throws -> (NSTextView, MarkdownBlock) {
            let block = try XCTUnwrap(MarkdownBlockParser(theme: theme).parse(markdown).first)
            let view = NSTextView(frame: NSRect(x: 0, y: 0, width: 600, height: 10))
            view.configureForSelfSizing()
            view.installDocumentSelectionLayoutManager()
            view.textStorage?.setAttributedString(try XCTUnwrap(viewString(of: block, theme: theme)))
            view.layoutManager?.ensureLayout(for: view.textContainer!)
            return (view, block)
        }
        func band(_ range: NSRange, in view: NSTextView) -> [NSRect] {
            var count = 0
            guard let rects = view.layoutManager?.rectArray(forCharacterRange: range,
                                                            withinSelectedCharacterRange: NSRange(location: NSNotFound,
                                                                                                  length: 0),
                                                            in: view.textContainer!, rectCount: &count) else { return [] }
            return (0..<count).map { rects[$0] }
        }
        let (scripted, block) = try view("Water is H<sub>2</sub>O, the 1<sup>st</sup> one, and y<sub>i<sub>j</sub></sub> here.")
        let (plain, _) = try view("Water is H2O, the 1st one, and yij here.")
        XCTAssertEqual(scripted.string, plain.string)
        let string = scripted.string as NSString
        for word in ["H2O", "1st", "yij"] {
            for term in [word, word.lowercased()] {
                let counted = DocumentSearch.computeMatches(in: [block], term: term, converted: [:], theme: theme,
                                                            fontScale: 1)
                XCTAssertEqual(counted.matchBlockIds.count, 1, term)
            }
            let range = string.range(of: word)
            XCTAssertEqual(searchMatchRanges(in: try XCTUnwrap(scripted.textStorage), term: word), [range], word)
            applyNSSearchHighlight(in: scripted, term: word, focusedOccurrence: 0)
            XCTAssertEqual(highlights(in: scripted).map(\.range), [range], word)
            for offset in 0..<range.length {
                let picked = scripted.selectionRange(forProposedRange: NSRange(location: range.location + offset, length: 0),
                                                     granularity: .selectByWord)
                XCTAssertEqual(picked, range, "\(word): a double-click at \(offset)")
            }
            let wanted = band(range, in: plain)
            let painted = band(range, in: scripted)
            XCTAssertEqual(painted.map(\.minY), wanted.map(\.minY), word)
            XCTAssertEqual(painted.map(\.height), wanted.map(\.height), word)
            let target = try XCTUnwrap(scripted.searchMatchRect(term: word, occurrence: 0))
            let plainTarget = try XCTUnwrap(plain.searchMatchRect(term: word, occurrence: 0))
            XCTAssertEqual(target.minY, plainTarget.minY, accuracy: 0.5, word)
            XCTAssertEqual(target.height, plainTarget.height, accuracy: 0.5, word)
        }
    }

    /// A script whose ink needs room above its text's top
    /// (`TaskBoxLine.scriptInkAbove`, 1.18) moves the first line down and
    /// leaves its box alone: a word's band on that line (a Find match's, a
    /// selection's) is the plain line's height, one room lower, as the room
    /// below leaves the last line's band alone (`scriptInkBelow`). Both
    /// looks, 100 and 200 %. Control: in Compact the scripted text is taller
    /// than the plain one (the room is there; Comfortable's line may hold
    /// the accent already).
    func testAScriptsRoomAboveKeepsTheFirstLinesBand() throws {
        var checked = 0
        for spacing in [BodySpacing.compact, .comfortable] {
            let theme = MarkdownTheme.cached(for: .light).withSpacing(spacing)
            for zoom in [CGFloat(1), 2] {
                func laidOut(_ markdown: String) throws -> (band: NSRect, height: CGFloat) {
                    let block = try XCTUnwrap(MarkdownBlockParser(theme: theme, fontScale: zoom).parse(markdown).first)
                    let view = NSTextView(frame: NSRect(x: 0, y: 0, width: 600, height: 10))
                    view.configureForSelfSizing()
                    view.installDocumentSelectionLayoutManager()
                    view.textStorage?.setAttributedString(try XCTUnwrap(viewString(of: block, theme: theme,
                                                                                    fontScale: zoom)))
                    let (layoutManager, container) = (try XCTUnwrap(view.layoutManager), try XCTUnwrap(view.textContainer))
                    layoutManager.ensureLayout(for: container)
                    let word = (view.string as NSString).range(of: "word")
                    var count = 0
                    let rects = layoutManager.rectArray(forCharacterRange: word,
                                                        withinSelectedCharacterRange: NSRange(location: NSNotFound,
                                                                                              length: 0),
                                                        in: container, rectCount: &count)
                    let band = try XCTUnwrap(count == 1 ? rects?[0] : nil, "one band")
                    return (band, TableTextBuilder.textHeight(layoutManager: layoutManager, container: container))
                }
                let label = "\(spacing) @\(zoom)"
                let scripted = try laidOut("x<sup>(Á)</sup> word and `code` here.")
                let plain = try laidOut("x(Á) word and `code` here.")
                let room = scripted.height - plain.height
                if spacing == .compact { XCTAssertGreaterThan(room, 0, "\(label): the room above is there") }
                XCTAssertEqual(scripted.band.height, plain.band.height, "\(label): the band is the line's")
                XCTAssertEqual(scripted.band.minY, plain.band.minY + room, "\(label): one room lower")
                checked += 1
            }
        }
        XCTAssertEqual(checked, 4)
    }

    /// #68 T2, what VoiceOver reads: a scripted paragraph's text view gives
    /// its text without tags as its value (the characters drawn, "H2O",
    /// "210"), the same string for any range, and reports no superscript
    /// attribute (the window moves the script by its baseline only).
    func testAScriptedParagraphReadsItsTextWithoutTags() throws {
        let theme = MarkdownTheme.cached(for: .light)
        let markdown = "Water is H<sub>2</sub>O, the 1<sup>st</sup> one and 2<sup>10</sup>."
        let block = try XCTUnwrap(MarkdownBlockParser(theme: theme).parse(markdown).first)
        let view = NSTextView(frame: NSRect(x: 0, y: 0, width: 600, height: 10))
        view.configureForSelfSizing()
        view.installDocumentSelectionLayoutManager()
        view.textStorage?.setAttributedString(try XCTUnwrap(viewString(of: block, theme: theme)))
        view.layoutManager?.ensureLayout(for: view.textContainer!)
        let value = try XCTUnwrap(view.accessibilityValue() as? String)
        XCTAssertEqual(value, "Water is H2O, the 1st one and 210.")
        let water = (value as NSString).range(of: "H2O")
        XCTAssertEqual(view.accessibilityString(for: water), "H2O")
        let spoken = try XCTUnwrap(view.accessibilityAttributedString(for: NSRange(location: 0, length: value.count)))
        XCTAssertEqual(spoken.string, value)
        XCTAssertNil(spoken.attribute(.accessibilitySuperscript, at: water.location + 1, effectiveRange: nil))
    }

    func testTheMatchRectIsWhereTheFocusedHighlightIs() throws {
        let lines = (0..<120).map { $0 == 3 || $0 == 100 ? "row \($0) needle here" : "row \($0) filler text" }
        let textView = NSTextView(frame: NSRect(x: 0, y: 0, width: 400, height: 10))
        textView.textContainerInset = NSSize(width: 7, height: 11)
        textView.isVerticallyResizable = true
        textView.string = lines.joined(separator: "\n")
        textView.sizeToFit()

        let first = try XCTUnwrap(textView.searchMatchRect(term: "NEEDLE", occurrence: 0))
        let second = try XCTUnwrap(textView.searchMatchRect(term: "NEEDLE", occurrence: 1))
        XCTAssertNil(textView.searchMatchRect(term: "needle", occurrence: 2))
        XCTAssertNil(textView.searchMatchRect(term: "absent", occurrence: 0))

        let ranges = searchMatchRanges(in: textView.string, term: "needle")
        for (rect, range) in zip([first, second], ranges) {
            XCTAssertGreaterThan(rect.width, 0)
            let index = textView.characterIndexForInsertion(at: NSPoint(x: rect.midX, y: rect.midY))
            XCTAssertTrue(NSLocationInRange(index, NSRange(location: range.location, length: range.length + 1)),
                          "\(index) not in \(range)")
        }
        XCTAssertGreaterThan(second.midY - first.midY, 90 * 12)
        XCTAssertGreaterThanOrEqual(first.minY, 11)
    }
}
