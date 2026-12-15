//
//  HTMLLayoutTests.swift
//  QuickMDTests
//
//  HTML that shapes the page rather than the text: a paragraph that draws
//  nothing (#68 F1).
//

import XCTest
import SwiftUI
import AppKit

/// A paragraph made only of tag pairs with nothing inside
/// (`<span></span>`, `<b> </b> <i></i>`) draws nothing since inline tags
/// became markup (0a7ab82); it is no row and no gap of its own, exactly as
/// a paragraph that is only an HTML comment (`<!-- x -->`, "the twin"),
/// wherever that one stands: on the page, in a quote or an alert, under a
/// list item, in a footnote or a table cell, in a `<details>` body, between
/// a paragraph and a heading. Decided once, on the rendered row
/// (`MarkdownRenderer.drawsNothing`). Pins compare ROLES — kinds, the
/// characters drawn, list indent, container, row continuation — never
/// fonts or colours.
final class HTMLLayoutTests: XCTestCase {

    private let theme = MarkdownTheme.cached(for: .light)
    private var renderer: MarkdownRenderer { MarkdownRenderer(theme: theme) }

    private func parse(_ markdown: String) -> [MarkdownBlock] {
        MarkdownBlockParser(theme: theme).parse(markdown)
    }

    /// Each block of `markdown` by its role: its kind, what it draws (a
    /// quote's or an alert's body and a table's cells as rendered), and the
    /// flags that place it.
    private func drawn(_ markdown: String) -> [String] {
        let renderer = renderer
        return parse(markdown).map { block in
            let role: String
            switch block.content {
            case .text(let text): role = "text \"\(String(text.characters))\""
            case .blockquote(let body, let level):
                role = "quote\(level) \"\(String(renderer.renderQuotedBody(body).characters))\""
            case .alert(let kind, let body):
                role = "alert.\(kind.rawValue) \"\(String(renderer.renderQuotedBody(body).characters))\""
            case .table(let headers, let rows, _, _):
                role = "table " + (headers + rows.flatMap { $0 })
                    .map { "[\(String(renderer.renderInline($0).characters))]" }.joined(separator: "|")
            case .heading(let level, let title, _): role = "h\(level) \(title)"
            default: role = String(String(describing: block.content).prefix { $0 != "(" })
            }
            return role + (block.listIndent != 0 ? " @indent" : "") + (block.container != nil ? " @container" : "")
                + (block.joinsPrevious ? " @joins" : "")
        }
    }

    // MARK: - A paragraph that draws nothing (#68 F1)

    /// rev-h1's F1 shapes: paragraphs of empty pairs only, on one line or two.
    private static let emptyPairShapes: [[String]] = [
        ["<span></span>"], ["<b></b>"], ["<em> </em>"], ["<kbd></kbd>"], ["<code></code>"], ["<h1></h1>"],
        ["<b> </b> <i></i>"], ["<b>  </b>", "<i></i>"],
        // The inline pass draws no chip for a code element of white space
        // (the base drew this paragraph as an empty row too).
        ["<code> </code>"],
    ]
    private static let twin = ["<!-- x -->"]

    /// Every place a paragraph stands, built around `lines`.
    private static func places(_ lines: [String]) -> [(place: String, markdown: String)] {
        let one = lines.joined(separator: "\n")
        let quoted = lines.map { "> " + $0 }.joined(separator: "\n")
        let item = "- " + lines[0] + (lines.count > 1 ? "\n  " + lines[1...].joined(separator: "\n  ") : "")
        let note = lines[0] + (lines.count > 1 ? "\n    " + lines[1...].joined(separator: "\n    ") : "")
        return [
            ("page", "a\n\n\(one)\n\nb"),
            ("page alone", one),
            ("quote", "> a\n>\n\(quoted)\n>\n> b"),
            ("quote alone", quoted),
            ("alert alone", "> [!NOTE]\n\(quoted)"),
            ("alert", "> [!NOTE]\n> a\n>\n\(quoted)\n>\n> b"),
            ("item", item),
            ("item paragraph", "- a\n\n  " + lines.joined(separator: "\n  ") + "\n\n- b"),
            ("ordered", "1. a\n\n" + one + "\n\n1. b"),
            ("footnote", "x[^1]\n\n[^1]: \(note)"),
            ("cell", "| h |\n|---|\n| \(lines.joined(separator: " ")) |"),
            ("details", "<details>\n<summary>S</summary>\n\n\(one)\n\n</details>"),
            ("paragraph, heading", "a\n\(one)\n# H"),
            ("paragraph, blank, heading", "a\n\n\(one)\n# H"),
        ]
    }

    /// The part A table: every shape in every place draws what the twin
    /// draws there. Before (the base, bce567b) a paragraph of empty pairs
    /// was an empty text row with its gaps — on the page, under an item's
    /// paragraph, after an ordered item, in a `<details>` body and before a
    /// heading — an empty paragraph with its breaks in a quote's or an
    /// alert's body, an empty quote bar (`> <b></b>`) and an empty alert
    /// (`> [!NOTE]⏎> <b></b>`, the twin's is a plain quote "[!NOTE]", the
    /// rule for an alert without a body). Under an item (`- <b></b>`), in a
    /// footnote and in a cell the base drew the twin's already.
    func testAParagraphOfEmptyPairsDrawsWhatACommentOnlyParagraphDraws() {
        let twins = Dictionary(uniqueKeysWithValues: Self.places(Self.twin).map { ($0.place, drawn($0.markdown)) })
        for shape in Self.emptyPairShapes {
            for (place, markdown) in Self.places(shape) {
                XCTAssertEqual(drawn(markdown), twins[place], "\(shape) \(place): \(markdown)")
            }
        }
    }

    /// The twin's results the table above compares with, pinned so that a
    /// change to the comment's handling cannot move both sides at once.
    func testTheCommentOnlyTwinDrawsAsPinned() {
        let drawn = Dictionary(uniqueKeysWithValues: Self.places(Self.twin).map { ($0.place, self.drawn($0.markdown)) })
        XCTAssertEqual(drawn["page"], ["text \"a\"", "text \"b\""])
        XCTAssertEqual(drawn["page alone"], [])
        XCTAssertEqual(drawn["quote"], ["quote1 \"a\nb\""].map { $0.replacingOccurrences(of: "\n", with: Self.quoteBreak) })
        XCTAssertEqual(drawn["quote alone"], [])
        XCTAssertEqual(drawn["alert alone"], ["quote1 \"[!NOTE]\""])
        XCTAssertEqual(drawn["details"]?.count, 1, "the summary row only")
        XCTAssertEqual(drawn["paragraph, blank, heading"], ["text \"a\"", "h1 H"])
    }

    /// What lies between two paragraphs of a quote's body as rendered.
    private static var quoteBreak: String {
        let body = MarkdownRenderer(theme: .cached(for: .light)).renderQuotedBody("a\n\nb")
        let text = String(body.characters)
        return String(text.dropFirst().dropLast())
    }

    /// What is no F1 shape draws as before: a lone tag is text (K12), a
    /// no-break space, an em space and a `<br>` are a line GitHub draws (a
    /// README's `&nbsp;` spacer), a task box and a formula are content.
    func testWhatDrawsSomethingKeepsItsRow() {
        for markdown in ["<span>", "</b>", "&nbsp;", "&emsp;", "<b>&nbsp;</b>", "<b><br></b>",
                         "<b></b>&nbsp;", "- [ ] <b></b>", "<b></b> $x$"] {
            let blocks = parse("a\n\n\(markdown)\n\nb")
            XCTAssertEqual(blocks.count, 3, markdown)
        }
        // In a quote too: the paragraph and its break stay.
        for markdown in ["&nbsp;", "<b><br></b>"] {
            guard case .blockquote(let body, _) = parse("> \(markdown)").first?.content else {
                return XCTFail("\(markdown): no quote")
            }
            XCTAssertFalse(MarkdownRenderer.drawsNothing(renderer.renderQuotedBody(body)), markdown)
        }
    }

    /// One test of an empty rendering, on what was drawn.
    func testDrawsNothingReadsTheRenderedRow() {
        let renderer = renderer
        XCTAssertTrue(MarkdownRenderer.drawsNothing(AttributedString("")))
        XCTAssertTrue(MarkdownRenderer.drawsNothing(AttributedString(" \t\n ")))
        XCTAssertTrue(MarkdownRenderer.drawsNothing(renderer.renderInline("<b> </b> <i></i>")))
        XCTAssertFalse(MarkdownRenderer.drawsNothing(AttributedString("\u{00A0}")))
        XCTAssertFalse(MarkdownRenderer.drawsNothing(AttributedString(MarkdownRenderer.lineBreak)))
        // A code chip of a space is drawn (its background).
        var chip = AttributedString(" ")
        chip[AttributeScopes.AppKitAttributes.BackgroundColorAttribute.self] = .gray
        XCTAssertFalse(MarkdownRenderer.drawsNothing(chip))
        XCTAssertFalse(MarkdownRenderer.drawsNothing(renderer.emptyLines(1)))
        XCTAssertFalse(MarkdownRenderer.drawsNothing(renderer.renderInline("<span></span>x")))
    }

    /// A row that continued a removed one continues what that one
    /// continued: the paragraph's first kept row starts it, a later one
    /// still joins its own paragraph.
    func testARowAfterARemovedOneContinuesWhatTheRemovedOneContinued() {
        func row(_ index: Int, joins: Bool) -> MarkdownBlock {
            .text(index: index, AttributedString("r\(index)"), sourceLine: index, joinsPrevious: joins)
        }
        var blocks = [row(0, joins: false), row(1, joins: false), row(2, joins: true), row(3, joins: true)]
        MarkdownBlockParser.removingRowsThatDrawNothing([1], from: &blocks)
        XCTAssertEqual(blocks.map(\.id), ["text-0", "text-2", "text-3"])
        XCTAssertEqual(blocks.map(\.joinsPrevious), [false, false, true])

        blocks = [row(0, joins: false), row(1, joins: true), row(2, joins: true)]
        MarkdownBlockParser.removingRowsThatDrawNothing([1], from: &blocks)
        XCTAssertEqual(blocks.map(\.joinsPrevious), [false, true])

        blocks = [row(0, joins: false), row(1, joins: false), row(2, joins: true), row(3, joins: false)]
        MarkdownBlockParser.removingRowsThatDrawNothing([1, 2], from: &blocks)
        XCTAssertEqual(blocks.map(\.id), ["text-0", "text-3"])
        XCTAssertEqual(blocks.map(\.joinsPrevious), [false, false])
    }

    // MARK: No ghost block for the reader's tools

    /// Find: a search for a space matches the two paragraphs, never a row
    /// between them (the base matched the empty row of `<b> </b>`).
    func testFindSeesNoRowThatDrawsNothing() {
        let blocks = parse("a b\n\n<b> </b>\n\nc d")
        let results = DocumentSearch.computeMatches(in: blocks, term: " ")
        XCTAssertEqual(Set(results.matchBlockIds), Set(blocks.map(\.id)))
        XCTAssertEqual(blocks.count, 2)
    }

    /// Contents: an empty `<h1></h1>` paragraph is no entry and moves none.
    func testContentsSeeNoRowThatDrawsNothing() {
        let pair = ToCEntry.entries(of: parse("# A\n\n<h1></h1>\n\n# B"))
        let twin = ToCEntry.entries(of: parse("# A\n\n<!-- x -->\n\n# B"))
        XCTAssertEqual(pair.map(\.title), ["A", "B"])
        XCTAssertEqual(pair.map(\.sourceLine), twin.map(\.sourceLine))
    }

    /// Section copy: the section runs from its heading to the next one, the
    /// pair's line with it, as the twin's comment line.
    func testSectionCopyKeepsTheLineOfARowThatDrawsNothing() {
        for (pair, twin) in [("# A\n\na\n\n<b></b>\n\n# B\n\nb", "# A\n\na\n\n<!-- x -->\n\n# B\n\nb"),
                             ("# A\n\na\n\n<b></b>", "# A\n\na\n\n<!-- x -->")] {
            let pairBlocks = parse(pair), twinBlocks = parse(twin)
            let pairSection = SectionExtractor.extractSection(from: pair, entry: ToCEntry.entries(of: pairBlocks)[0],
                                                              blocks: pairBlocks)
            let twinSection = SectionExtractor.extractSection(from: twin, entry: ToCEntry.entries(of: twinBlocks)[0],
                                                              blocks: twinBlocks)
            XCTAssertEqual(pairSection?.replacingOccurrences(of: "<b></b>", with: "<!-- x -->"), twinSection, pair)
            XCTAssertNotNil(pairSection)
        }
    }

    /// Places: a place read in the twin's document lands on the same row by
    /// its hint (the rows are the same); the base's empty row moved it.
    func testAPlaceLandsAsInTheCommentOnlyTwin() {
        let pair = parse("a\n\n<b></b>\n\nb\n\nc")
        let twin = parse("a\n\n<!-- x -->\n\nb\n\nc")
        XCTAssertEqual(pair.count, twin.count)
        for (row, block) in twin.enumerated() {
            let resolved = AnchorResolver.resolve(rowHint: row, signature: block.anchorSignature,
                                                  sourceLine: block.sourceLine, in: pair)
            XCTAssertEqual(resolved, .init(row: row, match: .hint), "row \(row)")
        }
    }

    /// Source Edit's tint: a quote whose body draws nothing is no quote to
    /// tint, as the twin's (the base tinted the empty quote's line).
    func testSourceTintSeesNoQuoteThatDrawsNothing() {
        func spans(_ text: String) -> [SourceTint.Span] {
            let ns = text as NSString
            return SourceTint.spans(for: parse(text), lineStarts: SourceEditSupport.lineStarts(in: ns), in: ns)
        }
        XCTAssertEqual(spans("a\n\n> <b></b>\n\nb"), spans("a\n\n> <!-- x -->\n\nb"))
        XCTAssertEqual(spans("a\n\n> <b></b>\n\nb"), [])
        XCTAssertEqual(spans("> q\n\n> <b></b>").count, 1)
    }

    // MARK: Cost: no pass over ordinary text

    /// Each ordinary row is looked at for one character, however long it
    /// is, and no ordinary quote's body is rendered to ask: the test of an
    /// empty rendering costs a document without empty pairs nothing that
    /// grows with its text.
    func testOrdinaryTextIsLookedAtForOneCharacterPerRow() {
        let words = Array(repeating: "word", count: 200).joined(separator: " ")
        let markdown = Array(repeating: words, count: 50).joined(separator: "\n\n")
            + "\n\n" + Array(repeating: "> " + words, count: 50).joined(separator: "\n>\n")
        let characters = MarkdownRenderer.drawsNothingCharactersForTesting.count
        let bodies = MarkdownBlockParser.quoteBodiesRenderedForTesting.count
        let blocks = parse(markdown)
        XCTAssertEqual(blocks.count, 51)
        XCTAssertEqual(MarkdownRenderer.drawsNothingCharactersForTesting.count - characters, 50)
        XCTAssertEqual(MarkdownBlockParser.quoteBodiesRenderedForTesting.count - bodies, 0)
        // A quote of tags only is rendered once to ask.
        let before = MarkdownBlockParser.quoteBodiesRenderedForTesting.count
        XCTAssertTrue(parse("> <b></b>\n> <i></i>").isEmpty)
        XCTAssertEqual(MarkdownBlockParser.quoteBodiesRenderedForTesting.count - before, 1)
    }
}
