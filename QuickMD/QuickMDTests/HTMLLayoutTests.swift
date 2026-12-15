//
//  HTMLLayoutTests.swift
//  QuickMDTests
//
//  HTML that shapes the page rather than the text: a paragraph that draws
//  nothing (#68 F1), layout lines and the alignment stamp, `<hr>` lines and
//  `<a href>` wrapper lines (#68 T3).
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

    /// No ordinary row is looked at (`MarkdownBlockParser.mayDrawNothing`:
    /// no `<`, `&`, `[` or `\` and printable ASCII), a row that may draw
    /// nothing for one character, however long it is, and no ordinary
    /// quote's body is rendered to ask: the test of an empty rendering
    /// costs a document without empty pairs nothing that grows with its
    /// text (review C1: the paragraph path at 1.17's cost).
    func testOrdinaryTextIsLookedAtForOneCharacterPerRow() {
        let words = Array(repeating: "word", count: 200).joined(separator: " ")
        let markdown = Array(repeating: words, count: 50).joined(separator: "\n\n")
            + "\n\n" + Array(repeating: "> " + words, count: 50).joined(separator: "\n>\n")
        let characters = MarkdownRenderer.drawsNothingCharactersForTesting.count
        let bodies = MarkdownBlockParser.quoteBodiesRenderedForTesting.count
        let blocks = parse(markdown)
        XCTAssertEqual(blocks.count, 51)
        XCTAssertEqual(MarkdownRenderer.drawsNothingCharactersForTesting.count - characters, 0)
        // A row with a tag in it is looked at, for one character.
        let tagged = Array(repeating: "<b>" + words + "</b>", count: 50).joined(separator: "\n\n")
        let taggedBefore = MarkdownRenderer.drawsNothingCharactersForTesting.count
        XCTAssertEqual(parse(tagged).count, 50)
        XCTAssertEqual(MarkdownRenderer.drawsNothingCharactersForTesting.count - taggedBefore, 50)
        XCTAssertEqual(MarkdownBlockParser.quoteBodiesRenderedForTesting.count - bodies, 0)
        // A quote of tags only is rendered once to ask.
        let before = MarkdownBlockParser.quoteBodiesRenderedForTesting.count
        XCTAssertTrue(parse("> <b></b>\n> <i></i>").isEmpty)
        XCTAssertEqual(MarkdownBlockParser.quoteBodiesRenderedForTesting.count - before, 1)
        // Lines that start with a tag and go on with text — the lone-tag
        // cost shapes (`> <https://…> is a link`, `> <br>⏎> <b>Note</b>
        // text`), an autolink alone — are not rendered to ask: the text
        // between the tags is drawn.
        let tagLed = ["> <https://example.com/0> is a link\n> <https://example.com/1> is a link",
                      "> <br>\n> <b>Note 0</b> text\n> <br>", "> intro\n> <https://example.com/0>",
                      "> <https://example.com/0>", "> <b>x</b>", "> [!NOTE]\n> <b>Note</b> text"]
        for markdown in tagLed {
            let rendered = MarkdownBlockParser.quoteBodiesRenderedForTesting.count
            XCTAssertEqual(parse(markdown).count, 1, markdown)
            XCTAssertEqual(MarkdownBlockParser.quoteBodiesRenderedForTesting.count - rendered, 0, markdown)
        }
    }

    /// The test the parser asks before it renders a quote's body
    /// (`MarkdownBlockParser.bodyMayDrawNothing`): tags, character
    /// references and white space only. Anything drawn between them, an
    /// autolink, `<` that opens no tag, `&` that ends no reference, a tag
    /// over a line break or left open answers no.
    func testOnlyABodyOfTagsReferencesAndWhiteSpaceIsRenderedToAsk() {
        let asked = ["<b></b>", "<b></b>\n<i></i>", "  <span class=\"x\"> </span>\t", "<br/>", "</div>",
                     "<my-tag></my-tag>", "<a title=\"a>b\"></a>", "<a title='x'></a>", "<!-- c --><b></b>",
                     "<H1></H1>", "<b></b>\n\n<i></i>", "<b></b>&nbsp;", "&#32;", "&#x20; &amp;", "<b>&#9;</b>"]
        let drawsText = ["", "\n  \n", "x", "<b>x</b>", "<b></b> x", "text <b></b>", "<https://e.com>", "<a@b.com>",
                         "< b>", "<>", "<1>", "<b", "<b\n></b>", "<a title=\"x\n\"></a>", "<!-- c\n-->",
                         "<b>\nx", "<b></b>\n- a", "&", "&;", "&#32", "& #32;", "&#3 2;",
                         "&" + String(repeating: "a", count: 40) + ";"]
        for body in asked { XCTAssertTrue(MarkdownBlockParser.bodyMayDrawNothing(body), body) }
        for body in drawsText { XCTAssertFalse(MarkdownBlockParser.bodyMayDrawNothing(body), body) }
    }

    /// A quote whose body is a character reference of white space draws
    /// no quote, as `>` alone (review N2); a reference that draws — a
    /// no-break space, an ampersand — keeps it, and so does an empty link,
    /// which the quote's test does not ask (as 1.17).
    func testAQuoteOfAWhiteSpaceReferenceDrawsNoQuote() {
        XCTAssertEqual(drawn("a\n\n> &#32;\n\nb"), drawn("a\n\n>\n\nb"))
        XCTAssertEqual(drawn("a\n\n> &#32;\n\nb"), ["text \"a\"", "text \"b\""])
        XCTAssertEqual(drawn("> <b></b>&#9;"), [])
        for markdown in ["> &nbsp;", "> &amp;", "> <b></b>&nbsp;", "> []()"] {
            XCTAssertEqual(drawn(markdown).count, 1, markdown)
            XCTAssertTrue(drawn(markdown).first?.hasPrefix("quote1 ") == true, markdown)
        }
    }
}

// MARK: - Layout lines and the alignment stamp (#68 T3)

/// `<p>`, `<div>` and `<center>` lines are layout: a stack of containers
/// (`LayoutStack`) whose alignment (`align="center"` / `"right"`, `<center>`)
/// every block appended inside is stamped with (`MarkdownBlock.alignment`).
/// Only text paragraphs draw it; every other kind is stamped and drawn as
/// before (headings and pictures: T5). Markdown between layout lines is
/// read as Markdown (K7). GitHub facts quoted below were read through its
/// Markdown API on 2026-12-15.
extension HTMLLayoutTests {

    /// Each block's role (`drawn`) with its stamp: " @C" centre, " @R"
    /// right, nothing for natural.
    fileprivate func stamped(_ markdown: String) -> [String] {
        zip(parse(markdown), drawn(markdown)).map { block, role in role + Self.label(block.alignment) }
    }

    fileprivate static func label(_ alignment: MarkdownBlock.Alignment) -> String {
        switch alignment {
        case .natural: return ""
        case .center: return " @C"
        case .right: return " @R"
        }
    }

    /// How each paragraph of a text block is DRAWN: "C", "R", or "-" for
    /// the natural side; "" for any other kind. A hard break (U+2028)
    /// stays inside its paragraph.
    fileprivate static func drawnAlignment(_ block: MarkdownBlock) -> String {
        guard case .text(let text) = block.content,
              let string = try? NSAttributedString(text, including: \.appKit) else { return "" }
        return drawnAlignment(string)
    }

    fileprivate static func drawnAlignment(_ string: NSAttributedString) -> String {
        let text = string.string as NSString
        var letters = ""
        var start = 0
        while start < text.length {
            let paragraph = text.paragraphRange(for: NSRange(location: start, length: 0))
            switch (string.attribute(.paragraphStyle, at: paragraph.location, effectiveRange: nil)
                    as? NSParagraphStyle)?.alignment {
            case .center?: letters += "C"
            case .right?: letters += "R"
            default: letters += "-"
            }
            start = NSMaxRange(paragraph)
        }
        return letters
    }

    // MARK: Stamps

    /// Every block kind inside a centred `<div>` is stamped; only the
    /// paragraphs are drawn centred — an item, a rule, a summary caption, a
    /// definition and every other kind exactly as without the `<div>`.
    func testEveryBlockKindInACentredDivIsStampedAndOnlyItsParagraphsDrawCentred() {
        let inside = [
            "para", "- item", "1. one", "```\ncode\n```", "| a |\n|---|\n| b |", "> quote", "> [!NOTE]\n> alert",
            "$$\nx^2\n$$", "```mermaid\ngraph TD\nA-->B\n```", "```svg\n<svg xmlns=\"http://www.w3.org/2000/svg\"></svg>\n```",
            "# Heading", "![a](a.png)", "![a](a.png) ![b](b.png)", "---",
            "<details><summary>S</summary>\n\nbody\n\n</details>", "Term\n: definition", "mark[^1]",
        ].joined(separator: "\n\n")
        let blocks = parse("<div align=\"center\">\n\n\(inside)\n\n</div>\n\nafter\n\n[^1]: note")
        let plain = parse("\(inside)\n\nafter\n\n[^1]: note")
        let after = try? XCTUnwrap(blocks.firstIndex { block in
            if case .text(let text) = block.content { return String(text.characters) == "after" }
            return false
        })
        guard let after else { return }
        XCTAssertEqual(blocks.count, plain.count)
        XCTAssertTrue(blocks[..<after].allSatisfy { $0.alignment == .center })
        XCTAssertTrue(blocks[after...].allSatisfy { $0.alignment == .natural }, "the footnote list is outside")
        let kinds = Set(blocks[..<after].map { String(String(describing: $0.content).prefix { $0 != "(" }) })
        XCTAssertEqual(kinds, ["text", "table", "codeBlock", "image", "imageRow", "blockquote", "alert", "heading",
                               "mathBlock", "mermaidDiagram", "svgImage"])
        var centred: [String] = []
        for (position, (block, twin)) in zip(blocks, plain).enumerated() {
            XCTAssertEqual(block.id, twin.id)
            // Two layout lines (and their blank lines) above, four after.
            XCTAssertEqual(block.sourceLine, twin.sourceLine + (position < after ? 2 : 4))
            guard case .text(let text) = block.content else {
                // A heading's content holds its line: two lower here.
                XCTAssertEqual(String(describing: block.content).replacingOccurrences(
                                   of: "sourceLine: \(block.sourceLine)", with: "sourceLine: \(twin.sourceLine)"),
                               String(describing: twin.content), "drawn as before")
                continue
            }
            let drawn = Self.drawnAlignment(block)
            if drawn.contains("C") { centred.append(String(text.characters)) }
            XCTAssertTrue(drawn.allSatisfy { $0 == "C" } || !drawn.contains("C"), drawn)
            XCTAssertEqual(Self.drawnAlignment(twin).filter { $0 != "-" }, "")
        }
        XCTAssertEqual(centred, ["para", "body", "mark¹"])
    }

    /// A paragraph stamped right draws right; one outside every container
    /// is stamped natural and draws as before, Markdown inside read as
    /// Markdown (K7).
    func testARightAlignedParagraphIsStampedAndDrawnRight() {
        let blocks = parse("<p align=\"right\">\n**bold** and [a link](https://example.com/)\n</p>\n\nplain")
        XCTAssertEqual(blocks.map(\.alignment), [.right, .natural])
        XCTAssertEqual(blocks.map(Self.drawnAlignment), ["R", "-"])
        XCTAssertEqual(drawn("<p align=\"right\">\n**bold** and [a link](https://example.com/)\n</p>\n\nplain"),
                       drawn("**bold** and [a link](https://example.com/)\n\nplain"))
        // A right-to-left paragraph keeps its natural side unless stamped.
        let hebrew = parse("<div align=\"center\">\n\nשלום עולם\n\n</div>\n\nשלום עולם")
        XCTAssertEqual(hebrew.map(Self.drawnAlignment), ["C", "-"])
    }

    // MARK: The stack

    /// GitHub: an unclosed `<p align="center">` ends at the blank line (the
    /// end of its HTML block); an unclosed `<div>` runs to the document's
    /// end; `<div align="center">` + blank line + Markdown + blank line +
    /// `</div>` centres the Markdown paragraphs. An opener with text and no
    /// closer keeps its tag as text (K12: half of a pair is text) and its
    /// line is aligned up to the blank line.
    func testAnUnclosedParagraphEndsAtItsBlankLineAndADivAtTheDocumentsEnd() {
        XCTAssertEqual(stamped("<p align=\"center\">\nHello\n\nafter"), ["text \"Hello\" @C", "text \"after\""])
        XCTAssertEqual(stamped("<div align=\"center\">\nHello\n\nafter\n\n- item"),
                       ["text \"Hello\" @C", "text \"after\" @C", "text \"• item\" @C"])
        XCTAssertEqual(stamped("<div align=\"center\">\n\n**Bold** para\n\n</div>\n\nafter"),
                       ["text \"Bold para\" @C", "text \"after\""])
        XCTAssertEqual(stamped("<p align=\"right\">a\n\nb"), ["text \"<p align=\"right\">a\" @R", "text \"b\""])
        // A pair over two lines is one paragraph (the inline pass pairs
        // it). Only a LINE is a boundary: a closer at the end of a text line
        // ends no paragraph, so a line right under it continues it (GitHub
        // starts a line of its own there; K7's lenient reading, #68 §3).
        XCTAssertEqual(stamped("<p align=\"center\">Hello\nworld</p>\n\nafter"),
                       ["text \"Hello world\" @C", "text \"after\""])
        XCTAssertEqual(stamped("<p align=\"center\">Hello\nworld</p>\nafter"), ["text \"Hello world after\" @C"])
        // A block start closes an open `<p>`, as a browser does.
        XCTAssertEqual(stamped("<p align=\"right\">\nr\n<div>\nd\n</div>"), ["text \"r\" @R", "text \"d\""])
        XCTAssertEqual(stamped("<p align=\"center\">\na\n<hr>\nb\n</p>"),
                       ["text \"a\" @C", "text \"\(Self.ruleCharacters)\"", "text \"b\""])
    }

    /// GitHub: a nested `<p align="right">` inside a centred `<div>` is
    /// right and the div's own text centred. An opener without `align`
    /// takes the alignment around it. `<center>` centres (GitHub strips the
    /// tag; browsers centre it and the owner listed it). `align` reads
    /// `center` and `right` in any case, quoted or not; anything else is
    /// the natural side.
    func testNestedContainersTakeTheInnermostAlignment() {
        XCTAssertEqual(stamped("<div align=\"center\">\n\na\n\n<p align=\"right\">r</p>\n\nc\n\n</div>"),
                       ["text \"a\" @C", "text \"r\" @R", "text \"c\" @C"])
        XCTAssertEqual(stamped("<div align=\"center\">\n<div>\nin\n</div>\nout\n</div>"),
                       ["text \"in\" @C", "text \"out\" @C"])
        XCTAssertEqual(stamped("<div align=\"right\">\n<div align=\"center\">\nc\n</div>\nr\n</div>\nn"),
                       ["text \"c\" @C", "text \"r\" @R", "text \"n\""])
        XCTAssertEqual(stamped("<center>\n\n**x**\n\n</center>\n\ny"), ["text \"x\" @C", "text \"y\""])
        XCTAssertEqual(stamped("<center>Centred</center>"), ["text \"Centred\" @C"])
        for (tag, label) in [("<p align=CENTER>", " @C"), ("<p align='Right'>", " @R"), ("<div align=\"center\">", " @C"),
                             ("<p align=\"left\">", ""), ("<p align=\"justify\">", ""), ("<p align=\"middle\">", ""),
                             ("<p align=\" center\">", ""), ("<p>", "")] {
            XCTAssertEqual(stamped("\(tag)\nx\n\n"), ["text \"x\"\(label)"], tag)
        }
    }

    /// The stack holds 16 containers; openers past that are counted, and
    /// their closers take the count down before they close a held one — so
    /// a deep document neither grows the stack nor searches it for long.
    func testTheStackIsBoundedAtSixteenAndCountsWhatItDoesNotHold() {
        let markdown = String(repeating: "<div align=\"right\">\n", count: 16)
            + String(repeating: "<div align=\"center\">\n", count: 4) + "x\n\n"
            + String(repeating: "</div>\n", count: 4) + "\ny\n\n"
            + String(repeating: "</div>\n", count: 16) + "\nz"
        XCTAssertEqual(stamped(markdown), ["text \"x\" @R", "text \"y\" @R", "text \"z\""])
        var stack = LayoutStack()
        let right = HTMLBlockSyntax.LayoutTag(name: "div", isClosing: false, alignment: .right)
        let closer = HTMLBlockSyntax.LayoutTag(name: "div", isClosing: true, alignment: nil)
        for _ in 0..<1_000 { stack.apply(right) }
        for _ in 0..<(1_000 - LayoutStack.depthLimit) { stack.apply(closer) }
        XCTAssertEqual(stack.alignment, .right)
        stack.apply(closer)
        for _ in 1..<LayoutStack.depthLimit { stack.apply(closer) }
        XCTAssertEqual(stack.alignment, .natural)
        stack.apply(closer)
        XCTAssertEqual(stack.alignment, .natural, "a stray closer changes nothing")
    }

    /// A closer nothing opened changes nothing: on a line of its own it
    /// draws nothing (as at the base), in running text it is text (K12), and
    /// it never closes a container of another name.
    /// A wrapper-only line led by a tag that is no layout tag (`<br><p …>`)
    /// starts no HTML block (neither kind 6 nor one complete tag): a no-op,
    /// as at the base — its layout tags are not read, the paragraph goes on
    /// (`HTMLImageTests.testLineBreakOnlyLineNotStandingAloneIsANoOp`).
    func testAWrapperLineLedByAnotherTagIsNoLayoutLine() {
        XCTAssertEqual(stamped("a\n<br><p align=\"center\">\nb"), ["text \"a b\""])
        XCTAssertEqual(stamped("<br><div align=\"center\">\n\ntext"), ["text \"text\""])
        // Led by the layout tag, the same tags are a layout line.
        XCTAssertEqual(stamped("<div align=\"center\"><br>\n\ntext"), ["text \"text\" @C"])
    }

    func testStrayClosersChangeNothing() {
        XCTAssertEqual(stamped("</div>\n\na\n\n</p>\n\nb\n\n</center>"), ["text \"a\"", "text \"b\""])
        XCTAssertEqual(stamped("a </p> b\n\nx </div> y"), ["text \"a </p> b\"", "text \"x </div> y\""])
        XCTAssertEqual(stamped("<div align=\"center\">\n</p>\n</center>\na\n</div>\nb"),
                       ["text \"a\" @C", "text \"b\""])
    }

    /// A layout tag in a quote, an alert, a list item, a table cell or a
    /// footnote is not read as layout (NOT covered, #68 section 4): those
    /// draw exactly as at the base (pinned from the base's output), every
    /// block natural. Inside an item the pair still opens and closes in
    /// step, so it never moves the alignment around the list.
    func testALayoutTagInAQuoteAlertItemCellOrFootnoteDrawsAsAtTheBase() {
        let cases: [(String, [String])] = [
            ("> <p align=\"center\">\n> a\n> </p>", ["quote1 \"a\""]),
            ("> [!NOTE]\n> <div align=\"center\">\n> a\n> </div>", ["alert.note \"a\""]),
            ("> a\n> <hr>\n> b", ["quote1 \"a <hr> b\""]),
            ("- <p align=\"center\">a</p>", ["text \"• a\""]),
            ("- a\n\n  <div align=\"center\">\n  b\n  </div>", ["text \"• a\"", "text \"    b\""]),
            ("- a\n  <p align=\"center\">b</p>", ["text \"• a\"", "text \"    b\""]),
            ("- a\n  <div align=\"center\">\n  b\n\nc", ["text \"• a\"", "text \"    b\"", "text \"c\""]),
            ("| h |\n|---|\n| <p align=\"center\">a</p> |", ["table [h]|[a]"]),
        ]
        for (markdown, expected) in cases {
            XCTAssertEqual(stamped(markdown), expected, markdown)
        }
        let note = parse("x[^1]\n\n[^1]: <p align=\"center\">a</p>")
        XCTAssertEqual(note.map(\.alignment), [.natural, .natural])
        XCTAssertEqual(note.map(Self.drawnAlignment).joined().filter { $0 != "-" }, "")
        XCTAssertEqual(drawn("x[^1]\n\n[^1]: <p align=\"center\">a</p>"), drawn("x[^1]\n\n[^1]: a"))
        // A quote inside a centred div is stamped; its body draws as before.
        XCTAssertEqual(stamped("<div align=\"center\">\n\n> q\n> <p align=\"right\">r</p>\n\n</div>"),
                       ["quote1 \"q r\" @C"])
    }

    // MARK: `<hr>` lines

    fileprivate static func renderedText(_ block: MarkdownBlock) -> AttributedString? {
        if case .text(let text) = block.content { return text }
        return nil
    }

    fileprivate static var ruleCharacters: String {
        let blocks = MarkdownBlockParser(theme: MarkdownTheme.cached(for: .light)).parse("---")
        guard case .text(let text)? = blocks.first?.content else { return "?" }
        return String(text.characters)
    }

    /// A line that is only `<hr>` (`<hr/>`, `<hr …>`, any case, up to three
    /// spaces in) draws what `---` draws, also right under a paragraph line
    /// (GitHub: an `<hr>` line interrupts a paragraph) and as a list
    /// item's rule. An `<hr>` with text on its line or in running text
    /// stays text (K12); in a quote it stays as at the base.
    func testALoneHRLineIsTheRuleRow() {
        let rule = drawn("a\n\n---\n\nb")
        // The rendered text with every attribute (an AttributedString's
        // description lists them in no fixed order: compared by value).
        let ruleText = parse("a\n\n---\n\nb").map(Self.renderedText)
        for line in ["<hr>", "<hr/>", "<hr />", "<hr class=\"x\">", "<HR>", "   <hr>", "<hr>  "] {
            XCTAssertEqual(drawn("a\n\n\(line)\n\nb"), rule, line)
            XCTAssertEqual(parse("a\n\n\(line)\n\nb").map(Self.renderedText), ruleText, line)
        }
        XCTAssertEqual(drawn("text\n<hr>\nmore"), drawn("text\n\n---\n\nmore"))
        XCTAssertEqual(drawn("- a\n  <hr>"), drawn("- a\n\n  ---"))
        XCTAssertEqual(drawn("- a\n  <hr>").last, "text \"    \(Self.ruleCharacters)\"")
        for text in ["<hr>text", "<hr> x", "a <hr> b", "</hr>", "<hr><hr>"] {
            XCTAssertEqual(drawn(text), ["text \"\(text)\""], text)
        }
        XCTAssertEqual(drawn("> a\n> <hr>\n> b"), ["quote1 \"a <hr> b\""])
    }

    /// The lines under a layout line with text (`<p align="center">Hello`,
    /// `<div>text`, `<center>x`, `<p>a</p>`) or under an `<hr>` line are
    /// the text of the HTML block that line starts, as at the base: never
    /// a Setext heading, no Contents entry — on the page, in an item, in a
    /// quote or an alert. GitHub: such a line starts an HTML block (kind 6)
    /// that goes on to the blank line, so `<hr>⏎text⏎===` is a rule and the
    /// text "text ===".
    func testTextUnderALayoutOrRuleLineIsNoHeading() {
        let shapes = ["<p align=\"center\">Hello\nworld\n===", "<div>text\nmore\n===", "<center>Hello\nworld\n---",
                      "<p>text</p>\nmore\n===", "<hr>\ntext\n===", "<hr>\ntext\n---", "a\n<hr>\ntext\n==="]
        func prefixed(_ shape: String, _ prefix: String) -> String {
            shape.split(separator: "\n", omittingEmptySubsequences: false).map { prefix + $0 }.joined(separator: "\n")
        }
        for shape in shapes {
            let places = [("page", shape), ("item", "- a\n" + prefixed(shape, "  ")), ("quote", prefixed(shape, "> ")),
                          ("alert", "> [!NOTE]\n" + prefixed(shape, "> "))]
            for (place, markdown) in places {
                let blocks = parse(markdown)
                XCTAssertEqual(ToCEntry.entries(of: blocks).count, 0, "\(place): \(markdown)")
                XCTAssertFalse(blocks.contains { if case .heading = $0.content { return true } else { return false } },
                               "\(place): \(markdown)")
            }
        }
        let rule = "text \"\(Self.ruleCharacters)\""
        XCTAssertEqual(drawn("<hr>\ntext\n==="), [rule, "text \"text ===\""])
        XCTAssertEqual(drawn("> <hr>\n> text\n> ==="), ["quote1 \"<hr> text ===\""])
        XCTAssertEqual(drawn("<center>Hello\nworld\n---"), ["text \"<center>Hello world\"", rule])
        XCTAssertEqual(drawn("<p align=\"center\">Hello\nworld\n==="), ["text \"<p align=\"center\">Hello world ===\""])
    }

    // MARK: `<a href>` wrapper lines

    fileprivate func pictures(_ markdown: String) -> [String] {
        parse(markdown).compactMap { block in
            switch block.content {
            case .image(let url, _, _, let link): return url + "→" + (link?.absoluteString ?? "-")
            case .imageRow(let images): return images.map { $0.url + "→" + ($0.link?.absoluteString ?? "-") }.joined(separator: " ")
            default: return nil
            }
        }
    }

    /// An `<a href>` line carries its link to the picture lines under it up
    /// to its `</a>` in the same HTML block (GitHub renders exactly that) —
    /// an `<img>` whose attributes run over two lines too; a blank line, or
    /// no `</a>` within the bound, carries nothing (as at the base).
    func testAnALineCarriesItsLinkToThePictureLinesUpToItsCloser() {
        XCTAssertEqual(pictures("<a href=\"https://x.y\">\n<img src=\"a.png\">\n</a>"), ["a.png→https://x.y"])
        XCTAssertEqual(pictures("<a href=\"https://x.y\">\n  <img src=\"a.png\">\n  <img src=\"b.png\">\n</a>"),
                       ["a.png→https://x.y b.png→https://x.y"])
        XCTAssertEqual(pictures("<a href=\"https://x.y\">\n  <img src=\"a.png\"\n       alt=\"A\">\n</a>"),
                       ["a.png→https://x.y"])
        XCTAssertEqual(pictures("<p align=\"center\">\n  <a href=\"https://x.y\"><img src=\"a.png\"></a>\n"
                                + "  <a href=\"https://z.w\">\n    <img src=\"b.png\">\n  </a>\n</p>"),
                       ["a.png→https://x.y b.png→https://z.w"])
        XCTAssertEqual(pictures("<a href=\"https://x.y\">\n<img src=\"a.png\">\n\n</a>"), ["a.png→-"])
        XCTAssertEqual(pictures("<a href=\"https://x.y\">\n" + String(repeating: "<img src=\"a.png\">\n", count: 12)
                                + "</a>").first, "a.png→-")
        // A `javascript:` link is the URL a Markdown link to it carries:
        // the click goes through `handleLinkActivation`, which asks first.
        let markdown = parse("[x](javascript:alert(1))")
        guard case .text(let text)? = markdown.first?.content else { return XCTFail("no link") }
        let link = text.runs.compactMap(\.link).first
        XCTAssertNotNil(link)
        XCTAssertEqual(pictures("<a href=\"javascript:alert(1)\">\n<img src=\"a.png\">\n</a>"),
                       ["a.png→" + (link?.absoluteString ?? "?")])
    }

    /// An `<a href>` line over TEXT joins that paragraph, so the inline
    /// pass links the text.
    func testAnALineOverTextLinksTheText() throws {
        let blocks = parse("<a href=\"https://x.y\">\n  text\n</a>\n\nafter")
        XCTAssertEqual(drawn("<a href=\"https://x.y\">\n  text\n</a>\n\nafter"), ["text \"text\"", "text \"after\""])
        guard case .text(let text)? = blocks.first?.content else { return XCTFail("no text") }
        XCTAssertEqual(text.runs.compactMap(\.link), [try XCTUnwrap(URL(string: "https://x.y"))])
    }

    // MARK: README headers

    /// QuickMD's own README header (`README.md:3-19`): picture, tagline,
    /// badges, links, the donation picture and its line — all centred, the
    /// text drawn centred; the `</div>` ends it.
    func testTheReadmeHeaderIsCentred() {
        let header = """
        <div align="center">

        <img src="QuickMD/AppIcon/quickmd-icon.svg" width="128" height="128" alt="QuickMD app icon">

        **Lightning-fast native macOS Markdown viewer**

        [![Platform](https://img.shields.io/badge/platform-macOS%2013%2B-lightgrey.svg)](https://www.apple.com/macos)
        [![Swift](https://img.shields.io/badge/Swift-5.9-orange.svg)](https://swift.org)
        [![Build & Test](https://github.com/b451c/quickmd/actions/workflows/build.yml/badge.svg)](https://github.com/b451c/quickmd/actions/workflows/build.yml)
        [![License](https://img.shields.io/badge/license-MIT-green.svg)](LICENSE)

        [Features](#features) • [Installation](#installation) • [Usage](#usage) • [Under the Hood](#under-the-hood) • [Support](#support)

        [![Donation goal](https://qmd.app/api/donation-goal.svg)](https://qmd.app/#support-goal)

        **QuickMD is free. Donations help renew the qmd.app domain - [Buy Me a Coffee or Ko-fi](#support-development).**

        </div>

        ---

        ## Overview
        """
        XCTAssertEqual(stamped(header), [
            "image @C", "text \"Lightning-fast native macOS Markdown viewer\" @C", "imageRow @C",
            "text \"Features • Installation • Usage • Under the Hood • Support\" @C", "image @C",
            "text \"QuickMD is free. Donations help renew the qmd.app domain - Buy Me a Coffee or Ko-fi.\" @C",
            "text \"\(Self.ruleCharacters)\"", "h2 Overview",
        ])
        XCTAssertEqual(parse(header).map(Self.drawnAlignment), ["", "C", "", "C", "", "C", "-", ""])
        // `README.md:316-322`
        XCTAssertEqual(stamped("""
        <div align="center">

        **Built with Swift and SwiftUI. No dependencies, no compromises.**

        If QuickMD is useful to you, a star helps others find it.

        </div>
        """), ["text \"Built with Swift and SwiftUI. No dependencies, no compromises.\" @C",
               "text \"If QuickMD is useful to you, a star helps others find it.\" @C"])
    }

    /// `test-files/test-images-extended.md:87-93`: a `<p align="center">`
    /// around a picture line, a plain picture, a one-line centred picture.
    func testCentredPictureParagraphsAreStamped() {
        XCTAssertEqual(stamped("""
        <p align="center">
          <img src="images-extended/photo 800.jpg" width="200" alt="centered html photo">
        </p>

        <img src="images-extended/icon-48.png" alt="plain html icon">

        <p align="center"><img src="images-extended/badge-90.png" width="180"></p>
        """), ["image @C", "image", "image @C"])
    }

    /// The widely copied header with an HTML title (T4: drawn as at the
    /// base, never stamped here), linked badges whose `<a href>` stands on
    /// its own line (one with its `<img>` over two lines), a centred line of
    /// links and a bold line after; and Best-README-Template's right-aligned
    /// "back to top".
    func testCommonReadmeHeaderShapes() {
        let header = """
        <h1 align="center">
          <br>
          <a href="https://example.com/app"><img src="logo.png" alt="Logo" width="200"></a>
          <br>
          Appname
          <br>
        </h1>

        <h4 align="center">A small tool built on <a href="https://example.com/fw">a framework</a>.</h4>

        <p align="center">
          <a href="https://example.com/one">
            <img src="https://img.example/one.svg"
                 alt="One">
          </a>
          <a href="https://example.com/two"><img src="https://img.example/two.svg"></a>
          <a href="https://example.com/three">
              <img src="https://img.example/three.svg">
          </a>
        </p>

        <p align="center">
          <a href="#key-features">Key Features</a> •
          <a href="#how-to-use">How To Use</a> •
          <a href="#license">License</a>
        </p>

        **A bold line**
        """
        let blocks = parse(header)
        let headings = blocks.prefix { block in
            if case .imageRow = block.content { return false }
            return true
        }
        XCTAssertTrue(headings.allSatisfy { $0.alignment == .natural }, "HTML headings are T4")
        XCTAssertEqual(Array(stamped(header).suffix(3)), [
            "imageRow @C", "text \"Key Features • How To Use • License\" @C", "text \"A bold line\"",
        ])
        XCTAssertEqual(pictures(header).last, "https://img.example/one.svg→https://example.com/one "
                       + "https://img.example/two.svg→https://example.com/two "
                       + "https://img.example/three.svg→https://example.com/three")
        XCTAssertEqual(stamped("<a id=\"readme-top\"></a>\n\ntext\n\n<p align=\"right\">(<a href=\"#readme-top\">back to top</a>)</p>"),
                       ["text \"text\"", "text \"(back to top)\" @R"])
    }

    // MARK: Both passes

    /// The definitions pre-pass reads layout, `<hr>` and `<a href>` lines
    /// as the block loop does: every line is owned by the same item in both
    /// (`NestingTrace`), and a reference defined after them resolves.
    func testThePrePassAndTheBlockLoopAgreeOnLayoutLines() throws {
        let tail = "\n\n[docs]: https://example.com\nSee [docs]."
        let documents = [
            "1. Step\n   <p align=\"center\">\n2. Step two", "1. Step\n   <hr>\n2. Step two",
            "- a\n  <hr>\n- b", "- a\n\n  <div align=\"center\">\n  b\n  </div>\n\n      code?",
            "<div align=\"center\">\n\n- a\n  <p align=\"right\">b</p>\n- c\n\n</div>",
            "- a\n  <a href=\"https://x.y\">\n  <img src=\"a.png\">\n  </a>\n- b",
            "- a\n  <p align=\"center\">x\n\n  y</p>\n- b", "text\n<hr>\n- a\n  <center>c</center>",
            // After the review: F2-F5, N1, N5.
            "- x\n\n  <a href=\"https://x.y\">\n  text\n  </a>\n  ---\n- y", "<a href=\"w\">\ntext\n</a>\n===\n- a",
            "- a\n  <div>\n  text\n  <p align=\"center\">Hello</p>\n  more\n- b",
            "1. a\n   <p align=\"center\">Hello</p>\n   more\n2. b",
            "- a\n  <a href=\"u\">\n  ![m](a.png)\n  </a>\n- b",
            "<pre>\n<p align=\"center\">x</p>\n</pre>\n- a\n  <div align=\"center\">\n- b",
            "<pre>\n\n- a\n  <p align=\"center\">x</p>\n\n</pre>\n- b",
            "- a\n  <p align=\"center\">x</p> tail\n      more\n- b",
            "- a\n\n  <b></b>\n  ===\n- b", "<b></b>\n---\n- a\n\n  <span></span>\n  ---\n  - c",
        ]
        for document in documents {
            let markdown = document + tail
            var blocks: [MarkdownBlock] = []
            let trace = MarkdownBlockParser.tracingNesting { blocks = parse(markdown) }
            XCTAssertEqual(trace.loop.count, trace.prePass.count, markdown)
            for line in trace.loop.keys.sorted() {
                XCTAssertEqual(trace.prePass[line], trace.loop[line], "line \(line) of \(markdown)")
            }
            guard case .text(let text)? = blocks.last?.content else { return XCTFail(markdown) }
            XCTAssertEqual(String(text.characters), "See docs.", markdown)
            XCTAssertEqual(text.runs.compactMap(\.link), [try XCTUnwrap(URL(string: "https://example.com"))], markdown)
        }
    }

    // MARK: Measured as drawn

    fileprivate static let mathStub = MathRendering(
        inlineImage: { _, _, _ in NSImage(size: NSSize(width: 24, height: 12)) },
        displayHeight: { _, _, _ in 40 }
    )

    /// The row's text view with `string` laid out `width` wide, configured
    /// as `BlockTextView` is; its sizing stack agrees with its own layout.
    fileprivate func laidOut(_ string: NSAttributedString, width: CGFloat) throws -> (view: NSTextView, height: CGFloat) {
        let view = NSTextView(frame: NSRect(x: 0, y: 0, width: width, height: 10))
        view.configureForSelfSizing()
        view.installDocumentSelectionLayoutManager()
        view.textStorage?.setAttributedString(string)
        let layoutManager = try XCTUnwrap(view.layoutManager)
        let container = try XCTUnwrap(view.textContainer)
        layoutManager.ensureLayout(for: container)
        let drawn = ceil(layoutManager.usedRect(for: container).height)
        let sizing = view.addMeasuringStack()
        sizing.container.containerSize = NSSize(width: width, height: CGFloat.greatestFiniteMagnitude)
        sizing.layoutManager.ensureLayout(for: sizing.container)
        XCTAssertEqual(ceil(sizing.layoutManager.usedRect(for: sizing.container).height), drawn)
        return (view, drawn)
    }

    /// A centred and a right-aligned paragraph with a wrapped line, an
    /// inline formula, a footnote mark, a hard break and a link: measured
    /// as drawn at three widths in both spacings; the converted string the
    /// row shows keeps the alignment; the link's characters lie where the
    /// text is drawn (the click there reaches `handleLinkActivation` with
    /// the link: the text view hands it the character's `.link`), and a
    /// Find highlight lands on its match.
    func testAnAlignedParagraphIsMeasuredAsDrawnAndClickedWhereDrawn() throws {
        let wrap = "long enough to wrap at the narrowest width under test, twice at least"
        var checked = 0
        for (align, letter) in [("center", "C"), ("right", "R")] {
            let markdown = "<p align=\"\(align)\">\nWords \(wrap) with $x^2$ inline and a mark[^n]  \n"
                + "[short link](https://example.com/)\n</p>\n\n[^n]: The note."
            for spacing in [BodySpacing.comfortable, .compact] {
                let theme = MarkdownTheme.cached(for: .light).withSpacing(spacing)
                let blocks = MarkdownBlockParser(theme: theme).parse(markdown)
                let block = try XCTUnwrap(blocks.first)
                XCTAssertEqual(Self.drawnAlignment(block), letter)
                for width in [CGFloat(300), 520, 800] {
                    let label = "\(align) \(spacing) @\(Int(width))"
                    let measured = BlockHeightMeasurer.measure(blocks: blocks, theme: theme, fontScale: 1,
                                                               contentWidth: width, math: Self.mathStub)
                    let string = try XCTUnwrap(measured.converted[block.id], label)
                    XCTAssertEqual(Self.drawnAlignment(string), letter, label)
                    let (view, height) = try laidOut(string, width: width)
                    XCTAssertEqual(measured.table.heights[0], height, accuracy: 0.5, label)
                    // The link's line: short, so its place shows the alignment.
                    let layoutManager = try XCTUnwrap(view.layoutManager)
                    let container = try XCTUnwrap(view.textContainer)
                    let linkRange = (string.string as NSString).range(of: "short link")
                    let glyphs = layoutManager.glyphRange(forCharacterRange: linkRange, actualCharacterRange: nil)
                    var rect = layoutManager.boundingRect(forGlyphRange: glyphs, in: container)
                    rect = rect.offsetBy(dx: view.textContainerOrigin.x, dy: view.textContainerOrigin.y)
                    let usable = container.size.width - 2 * container.lineFragmentPadding
                    if letter == "C" {
                        XCTAssertEqual(rect.midX - view.textContainerOrigin.x - container.lineFragmentPadding,
                                       usable / 2, accuracy: 2, label)
                    } else {
                        XCTAssertEqual(rect.maxX - view.textContainerOrigin.x - container.lineFragmentPadding,
                                       usable, accuracy: 2, label)
                    }
                    let index = layoutManager.characterIndex(
                        for: NSPoint(x: rect.midX - view.textContainerOrigin.x, y: rect.midY - view.textContainerOrigin.y),
                        in: container, fractionOfDistanceBetweenInsertionPoints: nil)
                    XCTAssertTrue(NSLocationInRange(index, linkRange), label)
                    XCTAssertEqual(string.attribute(.link, at: index, effectiveRange: nil) as? URL,
                                   URL(string: "https://example.com/"), label)
                    let match = try XCTUnwrap(view.searchMatchRect(term: "short", occurrence: 0), label)
                    let hit = view.characterIndexForInsertion(at: NSPoint(x: match.midX, y: match.midY))
                    XCTAssertTrue(NSLocationInRange(hit, NSRange(location: linkRange.location, length: 6)), label)
                    checked += 1
                }
            }
        }
        XCTAssertEqual(checked, 12)
    }

    /// The first block of a copy test's document is no text row.
    private struct NoTextRow: Error, CustomStringConvertible {
        let markdown: String
        var description: String { "no text row: " + markdown }
    }

    /// A copy keeps the alignment in its rich text (and the RTF written
    /// from it); its plain text is the same characters as without it.
    func testACopyKeepsTheAlignmentInRichTextOnly() throws {
        let theme = MarkdownTheme.cached(for: .light)
        func copied(_ markdown: String) throws -> DocumentCopyOutput {
            let blocks = MarkdownBlockParser(theme: theme).parse(markdown)
            // No text row is a failure (a thrown error fails the test), never a skip (review N6).
            guard case .text(let text)? = blocks.first?.content else { throw NoTextRow(markdown: markdown) }
            let string = BlockTextConverter.makeNSAttributedString(
                from: text, hasInlineMath: false, theme: theme, fontScale: 1, math: Self.mathStub)
            return DocumentCopyBuilder.build([SelectionPiece.text(string)])
        }
        let centred = try copied("<p align=\"center\">\n**Centred** text with [a link](https://example.com/)\n</p>")
        let natural = try copied("**Centred** text with [a link](https://example.com/)")
        XCTAssertEqual(centred.plain, natural.plain)
        XCTAssertEqual(Self.drawnAlignment(centred.rtf), "C")
        XCTAssertEqual(Self.drawnAlignment(natural.rtf), "-")
        let range = NSRange(location: 0, length: centred.rtf.length)
        let data = try XCTUnwrap(centred.rtf.rtf(from: range, documentAttributes: [:]))
        let read = try XCTUnwrap(NSAttributedString(rtf: data, documentAttributes: nil))
        XCTAssertEqual(Self.drawnAlignment(read).prefix(1), "C")
    }

    // MARK: Cost

    /// Layout and `<hr>` lines are read once each: N lines cost linear
    /// time, a document of 4000 unclosed `<div>` openers and one of 4000
    /// stray closers too (CPU at n and 8n, `CostScaling`; never the clock).
    func testLayoutAndRuleLinesAreReadInLinearTime() {
        let parser = MarkdownBlockParser(theme: theme)
        let shapes: [(String, (Int) -> String)] = [
            ("layout lines", { String(repeating: "<p align=\"center\">text</p>\n<div align=\"right\">\nmore\n</div>\n\n", count: $0) }),
            ("hr lines", { String(repeating: "text\n<hr>\n", count: $0) }),
            ("unclosed div openers", { String(repeating: "<div align=\"center\">\n", count: $0) + "end" }),
            ("unclosed openers with text", { String(repeating: "<div align=\"center\">\nx\n\n", count: $0) }),
            ("stray closers", { String(repeating: "</div>\n", count: $0) + "end" }),
            ("a-href lines", { String(repeating: "<a href=\"https://x.y\">\n<img src=\"a.png\">\n</a>\n\n", count: $0) }),
        ]
        for (name, make) in shapes {
            let cost = CostScaling.compare(small: 500, limit: 24) { count in
                let markdown = make(count)
                return { _ = parser.parse(markdown) }
            }
            XCTAssertLessThan(cost.ratio, 24, "\(name): \(cost)")
        }
    }
}

// MARK: - After the review (rev-h3l: F1-F5, N1-N5, C1)

/// The review's documents as pins by ROLE: kinds, the characters drawn,
/// stamps, containers, Contents — never fonts or colours.
extension HTMLLayoutTests {

    // MARK: F1 (ordered, K30): a layout-led line holding details opens it

    /// A line led by a layout tag that holds `<details>` / `<summary>` opens
    /// the container as a `<details>` line does, inside the layout tag's
    /// alignment (the lead's order K30): the caption of
    /// `<div align="center"><details>…<summary>T` is "T", its body centred;
    /// `<details><div align="center"><summary>Title` has the default
    /// caption and "Title" is a centred body row; an unclosed one hides what
    /// follows exactly as a bare `<details>` line does.
    func testALayoutLedLineHoldingDetailsOpensTheContainer() {
        XCTAssertEqual(stamped("<div align=\"center\"><details>\n<summary>T</summary>\n\nbody\n\n</details></div>"),
                       ["text \"T\" @C", "text \"body\" @container @C"])
        XCTAssertEqual(stamped("<details><div align=\"center\"><summary>Title</summary>\n\nbody\n\n</div></details>"),
                       ["text \"Details\"", "text \"Title\" @container @C", "text \"body\" @container @C"])
        let unclosed = "para\n<div align=\"center\"><details>\n\nbody\n\nmore"
        let bare = "para\n<details>\n\nbody\n\nmore"
        XCTAssertEqual(drawn(unclosed), drawn(bare))
        XCTAssertEqual(parse(unclosed).map(\.container), parse(bare).map(\.container))
        XCTAssertEqual(ToCEntry.entries(of: parse(unclosed)).map(\.title), ToCEntry.entries(of: parse(bare)).map(\.title))
    }

    // MARK: F2: an `<a href>` opener line makes its paragraph no heading

    /// A lone `<a href>` line the image path refuses (text up to its
    /// `</a>`) opens the paragraph as an HTML block's text: an underline
    /// under it is that block's next line — never a heading, never a
    /// Contents entry with tags — on the page, under a paragraph line, in
    /// an item's later paragraph and in a quote: `---` stays the rule and
    /// `===` text, as at the base, the text now linked.
    func testAnALineOpeningAParagraphMakesNoHeadingOfIt() throws {
        let rule = "text \"\(Self.ruleCharacters)\""
        let cases: [(String, [String])] = [
            ("<a href=\"w\">\ntext\n</a>\n---", ["text \"text\"", rule]),
            ("<a href=\"w\">\ntext\n</a>\n===", ["text \"text ===\""]),
            ("para\n<a href=\"w\">\ntext\n</a>\n---", ["text \"para text\"", rule]),
            ("para\n<a href=\"w\">\ntext\n</a>\n===", ["text \"para text ===\""]),
            ("- x\n\n  <a href=\"w\">\n  text\n  </a>\n  ---", ["text \"• x\"", "text \"    text\"", "text \"    \(Self.ruleCharacters)\""]),
            ("- x\n\n  <a href=\"w\">\n  text\n  </a>\n  ===", ["text \"• x\"", "text \"    text ===\""]),
            ("<a href=\"w\">\ntext\n</a>\nmore\n---", ["text \"text more\"", rule]),
        ]
        for (markdown, expected) in cases {
            XCTAssertEqual(drawn(markdown), expected, markdown)
            XCTAssertEqual(ToCEntry.entries(of: parse(markdown)).count, 0, markdown)
        }
        for markdown in ["> <a href=\"w\">\n> text\n> </a>\n> ---", "> <a href=\"w\">\n> text\n> </a>\n> ===",
                         "<a href=\"w\">\n===\n</a>", "- <a href=\"w\">\n  text\n  </a>\n  ==="] {
            let blocks = parse(markdown)
            XCTAssertEqual(ToCEntry.entries(of: blocks).count, 0, markdown)
            XCTAssertFalse(blocks.contains { if case .heading = $0.content { return true } else { return false } }, markdown)
        }
        guard case .text(let text)? = parse("<a href=\"https://x.y\">\ntext\n</a>\n---").first?.content else {
            return XCTFail("no text row")
        }
        XCTAssertEqual(text.runs.compactMap(\.link), [try XCTUnwrap(URL(string: "https://x.y"))])
        // A line of pictures under the same opener still carries the link.
        XCTAssertEqual(pictures("<a href=\"https://x.y\">\n<img src=\"a.png\">\n</a>\ntext\n==="), ["a.png→https://x.y"])
        XCTAssertEqual(ToCEntry.entries(of: parse("<a href=\"https://x.y\">\n<img src=\"a.png\">\n</a>\ntext\n===")).map(\.title),
                       ["text"])
    }

    // MARK: F3: a layout tag an item owns ends no paragraph

    /// A layout tag on a line a list item owns moves no alignment, so it is
    /// no row boundary: the item's text goes on across it as at the base
    /// (`- a⏎  <p align="center">Hello</p>⏎  more` is "a" and "Hello
    /// more"). Only a closer that closes a container around the list moves
    /// the alignment — and ends the row there.
    func testALayoutTagAnItemOwnsEndsNoParagraph() {
        let cases: [(String, [String])] = [
            ("- a\n  <p align=\"center\">Hello</p>\n  more", ["text \"• a\"", "text \"    Hello more\""]),
            ("- a\n  <div align=\"center\">\n  Hello\n  </div>\n  more", ["text \"• a\"", "text \"    Hello more\""]),
            ("- a\n  <div>\n  text\n  <p align=\"center\">Hello</p>\n  more", ["text \"• a\"", "text \"    text Hello more\""]),
            ("1. a\n   <p align=\"center\">Hello</p>\n   more\n2. b", ["text \"1. a\"", "text \"    Hello more\"", "text \"2. b\""]),
            ("<div align=\"center\">\n\n- a\n  </div>\n  more", ["text \"• a\" @C", "text \"    more\""]),
        ]
        for (markdown, expected) in cases {
            XCTAssertEqual(stamped(markdown), expected, markdown)
        }
    }

    // MARK: F4: `<a href>` around a Markdown picture line

    /// A line of Markdown pictures under an `<a href>` line is picture
    /// content, not text: the `<a href>` and `</a>` lines stay the wrapper
    /// lines they were at the base (no row, no raw tags) and the picture is
    /// drawn as at the base, without the link — the image path cannot read
    /// Markdown inside HTML, so the link is not carried.
    func testAnALineAroundMarkdownPicturesStaysAWrapper() {
        XCTAssertEqual(pictures("<a href=\"u\">\n![m](a.png)\n</a>"), ["a.png→-"])
        XCTAssertEqual(drawn("<a href=\"u\">\n![m](a.png)\n</a>"), ["image"])
        XCTAssertEqual(pictures("<a href=\"u\">\n![m](a.png) ![n](b.png)\n</a>"), ["a.png→-", "b.png→-"])
        let linked = parse("<a href=\"u\">\n[![m](a.png)](v)\n</a>")
        XCTAssertEqual(linked.count, 1)
        XCTAssertEqual(linked.first?.sourceLine, 1, "the picture's own line, the opener taken")
        XCTAssertFalse(drawn("<a href=\"u\">\n[![m](a.png)](v)\n</a>").joined().contains("<a"))
    }

    // MARK: F5: no layout inside a raw-text block

    /// Inside an open raw-text HTML block (`<pre>`, `<script>`, `<style>`,
    /// `<textarea>`: CommonMark kind 1) a layout tag is that block's text:
    /// nothing after it is centred, the lines draw as at the base. Only the
    /// closing tag ends the block (a blank line does not) — or the end of
    /// the list item holding it; after either, layout tags are read again.
    /// A `<pre>` in a fence, a formula, a comment, indented code, a quote,
    /// running text or a cell opens no raw-text block.
    func testNoLayoutTagIsReadInsideARawTextBlock() {
        let cases: [(String, [String])] = [
            ("<pre>\n<div align=\"center\">\n</pre>\n\ntext", ["text \"<pre> </pre>\"", "text \"text\""]),
            ("<script>\n<div align=\"center\">\n</script>\n\ntext", ["text \"<script> </script>\"", "text \"text\""]),
            ("<style>\n<center>\n</style>\n\ntext", ["text \"<style> </style>\"", "text \"text\""]),
            ("<textarea>\n<p align=\"center\">x</p>\n</textarea>\n\ntext", ["text \"<textarea> x </textarea>\"", "text \"text\""]),
            ("<pre>\n<p align=\"center\">x</p>\n</pre>\n\ntext", ["text \"<pre> x </pre>\"", "text \"text\""]),
            ("<pre>\n\n<div align=\"center\">\n\n</pre>\n\ntext", ["text \"<pre>\"", "text \"</pre>\"", "text \"text\""]),
            ("<pre>x</pre>\n<div align=\"center\">\n\ncentred", ["text \"<pre>x</pre>\"", "text \"centred\" @C"]),
            ("<PRE>\nx\n</Pre>\n<div align=\"center\">\n\ncentred", ["text \"<PRE> x </Pre>\"", "text \"centred\" @C"]),
            ("- a\n  <pre>\n\n<div align=\"center\">\n\ncentred", ["text \"• a\"", "text \"    <pre>\"", "text \"centred\" @C"]),
            ("- a\n\n  <pre>\n  x\n\n  <div align=\"center\">\n\n  y\n\n<div align=\"center\">\n\ncentred",
             ["text \"• a\"", "text \"    <pre> x\"", "text \"    y\"", "text \"centred\" @C"]),
        ]
        for (markdown, expected) in cases {
            XCTAssertEqual(stamped(markdown), expected, markdown)
        }
        let after = "\n<div align=\"center\">\n\ncentred"
        for opener in ["```\n<pre>\n```", "$$\n<pre>\n$$", "<!--\n<pre>\n-->", "    <pre>\n", "> <pre>\n", "text <pre>\n",
                       "| <pre> |\n|---|\n| a |\n"] {
            XCTAssertEqual(stamped(opener + after).last, "text \"centred\" @C", opener)
        }
    }

    // MARK: N1: text after a pair closed on its own line

    /// Text after a layout pair the line opens and closes draws the line as
    /// at the base, natural: `<p align="center">x</p> tail` is "x tail"
    /// (one text drawn inside the pair would centre what a browser leaves
    /// outside it). The pair alone, or followed by another tag, is layout.
    func testTextAfterAPairClosedOnItsLineDrawsTheLineAsBefore() {
        XCTAssertEqual(stamped("<p align=\"center\">x</p> tail"), ["text \"x tail\""])
        XCTAssertEqual(stamped("<div align=\"center\">x</div> tail"), ["text \"x tail\""])
        XCTAssertEqual(stamped("<p align=\"center\">x</p> <b>t</b>"), ["text \"x t\""])
        XCTAssertEqual(stamped("<center>x</center>tail\nmore"), ["text \"xtail more\""])
        XCTAssertEqual(stamped("<p align=\"center\">x</p>"), ["text \"x\" @C"])
    }

    // MARK: N2: rows that draw nothing for another reason

    /// A row that draws nothing draws nothing (ordered): a white-space
    /// reference or an empty link alone is no row, as `>` alone is no quote.
    func testARowOfAWhiteSpaceReferenceOrAnEmptyLinkIsNoRow() {
        for markdown in ["&#32;", "[]()", "[ ](x)", "a\n\n&#32;\n\nb"] {
            XCTAssertEqual(drawn(markdown), drawn(markdown.replacingOccurrences(of: "&#32;", with: "<!-- c -->")
                .replacingOccurrences(of: "[ ](x)", with: "<!-- c -->").replacingOccurrences(of: "[]()", with: "<!-- c -->")),
                           markdown)
        }
    }

    // MARK: N4: the stack past its limit

    /// A closer of an outer container closes the openers held past the
    /// depth limit inside it: a later `</div>` closes a real `<div>`.
    func testAnOuterCloserClosesTheOpenersPastTheLimit() {
        var stack = LayoutStack()
        let right = HTMLBlockSyntax.LayoutTag(name: "div", isClosing: false, alignment: .right)
        for _ in 0..<(LayoutStack.depthLimit - 1) { stack.apply(right) }
        stack.apply(HTMLBlockSyntax.LayoutTag(name: "center", isClosing: false, alignment: .center))
        for _ in 0..<3 { stack.apply(right) }   // past the limit: counted, not held
        XCTAssertEqual(stack.alignment, .center)
        stack.apply(HTMLBlockSyntax.LayoutTag(name: "center", isClosing: true, alignment: nil))
        XCTAssertEqual(stack.alignment, .right)
        for _ in 0..<(LayoutStack.depthLimit - 1) {
            stack.apply(HTMLBlockSyntax.LayoutTag(name: "div", isClosing: true, alignment: nil))
        }
        XCTAssertEqual(stack.alignment, .natural, "each </div> closed a held <div>")
    }

    // MARK: N5: an underline under a paragraph that draws nothing

    /// A Setext underline under a paragraph that draws nothing reads as
    /// under the paragraph's comment twin: no heading, no Contents entry —
    /// `<b></b>⏎===` is the text "===", `<b></b>⏎---` the rule — on the page
    /// and in an item's later paragraph. A paragraph that draws keeps its
    /// heading.
    func testAnUnderlineUnderAParagraphThatDrawsNothingIsItsCommentTwin() {
        let twins = [("<b></b>\n===", "<!-- c -->\n==="), ("<b></b>\n---", "<!-- c -->\n---"),
                     ("<span></span>\n===", "<!-- c -->\n==="), ("&#32;\n===", "<!-- c -->\n==="),
                     ("<b></b>\n<i></i>\n===", "<!-- c -->\n<!-- d -->\n==="),
                     ("<b></b>\n===\n===", "<!-- c -->\n===\n==="),
                     ("- a\n\n  <b></b>\n  ===", "- a\n\n  <!-- c -->\n  ==="),
                     ("text\n\n<b></b>\n---\n\nmore", "text\n\n<!-- c -->\n---\n\nmore"),
                     // Past the link definitions the paragraph began with.
                     ("[r]: /u\n<b></b>\n===", "[r]: /u\n<!-- c -->\n==="),
                     ("[r]: /u\n\"t\"\n[s]: /v\n<b></b>\n---\n\nend", "[r]: /u\n\"t\"\n[s]: /v\n<!-- c -->\n---\n\nend")]
        for (shape, twin) in twins {
            XCTAssertEqual(drawn(shape), drawn(twin), shape)
            XCTAssertEqual(ToCEntry.entries(of: parse(shape)).map(\.title), ToCEntry.entries(of: parse(twin)).map(\.title), shape)
        }
        XCTAssertEqual(drawn("<b></b>\n==="), ["text \"===\""])
        for markdown in ["<b>T</b>\n---", "[x](u)\n===", "Title\n===", "[r]: /u\nTitle\n===", "[r]: /u\n[x][r]\n==="] {
            XCTAssertEqual(ToCEntry.entries(of: parse(markdown)).count, 1, markdown)
        }
    }

    // MARK: C1: the cost against 1.17

    /// A closing layout tag alone on its line is answered by its bytes: the
    /// image syntax takes it as a wrapper-only line for every layout name
    /// and spelling (what `lineStart` would otherwise ask it), so it is no
    /// container line — and no layout-led line the image path takes has
    /// its tag read with its attributes (`layoutTagReadsForTesting`).
    func testALoneLayoutCloserIsTheImageSyntaxsWrapperLine() {
        for line in ["</div>", "</p>", "</center>", "</DIV>", "</Center>", "</div >", "</div\t>", "</div>  ", "  </p>"] {
            guard case .tags(let tags)? = HTMLImageSyntax.scan(line[...]) else { return XCTFail(line) }
            XCTAssertEqual(tags.layout.count, 1, line)
            XCTAssertEqual(tags.layout.first?.tag.isClosing, true, line)
            XCTAssertTrue(tags.images.isEmpty, line)
            XCTAssertNil(HTMLBlockSyntax.containerLine(in: [line], at: 0), line)
        }
        let wrappers = "<div align=\"center\">\n\n" + String(repeating: "para\n</div>\n<div align=\"center\">\n\n", count: 200)
            + "</div>"
        let before = HTMLBlockSyntax.layoutTagReadsForTesting.count
        XCTAssertEqual(parse(wrappers).count, 200)
        XCTAssertEqual(HTMLBlockSyntax.layoutTagReadsForTesting.count - before, 0)
        // A layout line with text is read, once per line and pass.
        let texts = String(repeating: "<p align=\"center\">x</p>\n\n", count: 50)
        let textBefore = HTMLBlockSyntax.layoutTagReadsForTesting.count
        XCTAssertEqual(parse(texts).count, 50)
        XCTAssertGreaterThan(HTMLBlockSyntax.layoutTagReadsForTesting.count - textBefore, 0)
    }

    /// The gate on the test of an empty rendering (`MarkdownBlockParser
    /// .mayDrawNothing`) asks every row that may draw nothing: of every row
    /// of up to three characters over an alphabet without `<`, `&`, `[` and
    /// `\` (emphasis, strike, highlight, code, math, list and rule marks),
    /// none it lets pass draws nothing. Rows with one of the four, or with
    /// no printable ASCII character, are asked.
    func testTheGateAsksEveryRowThatMayDrawNothing() {
        for row in ["<b></b>", "&#32;", "[]()", "\\", " ", "\t", "\u{00A0}", "é", "x <b></b>"] {
            XCTAssertTrue(MarkdownBlockParser.mayDrawNothing([row]), row)
        }
        for row in ["word", "** **", "__ __", "~~ ~~", "== ==", "` `", "$ $", "*x*", "- ", "1.", "***"] {
            XCTAssertFalse(MarkdownBlockParser.mayDrawNothing([row]), row)
        }
        let alphabet = [" ", "*", "_", "~", "=", "`", "$", "-", "+", "^", ":", "x", "1", ".", "|", "#", "!", "(", ")", "]"]
        var rows = alphabet
        for first in alphabet { for second in alphabet { rows.append(first + second) } }
        for pair in rows.suffix(alphabet.count * alphabet.count) { for last in alphabet { rows.append(pair + last) } }
        var checked = 0
        for row in rows where !MarkdownBlockParser.mayDrawNothing([row]) {
            for block in parse(row) {
                guard case .text(let text) = block.content else { continue }
                checked += 1
                XCTAssertFalse(MarkdownRenderer.drawsNothing(text), "\u{201C}\(row)\u{201D} draws nothing but was not asked")
            }
        }
        XCTAssertGreaterThan(checked, 7_000)
    }

    /// The new readings cost linear time: closing `</div>` lines in a div,
    /// one-line paragraphs, raw-text blocks with layout lines inside, and
    /// empty pairs over underlines (CPU at n and 8n, `CostScaling`).
    func testTheReviewFixesReadInLinearTime() {
        let parser = MarkdownBlockParser(theme: theme)
        let shapes: [(String, (Int) -> String)] = [
            ("closing div lines", { "<div align=\"center\">\n\n" + String(repeating: "para\n</div>\n<div align=\"center\">\n\n", count: $0) }),
            ("one-line paragraphs", { String(repeating: "word word word\n\n", count: $0) }),
            ("raw text with layout lines", { String(repeating: "<pre>\n<div align=\"center\">\n</pre>\n\n", count: $0) }),
            ("an unclosed pre", { "<pre>\n" + String(repeating: "<div align=\"center\">\ntext\n\n", count: $0) }),
            ("empty pairs over underlines", { String(repeating: "<b></b>\n===\n\n", count: $0) }),
            ("item layout lines", { "- a\n" + String(repeating: "  <p align=\"center\">x</p>\n  more\n", count: $0) }),
        ]
        for (name, make) in shapes {
            let cost = CostScaling.compare(small: 500, limit: 24) { count in
                let markdown = make(count)
                return { _ = parser.parse(markdown) }
            }
            XCTAssertLessThan(cost.ratio, 24, "\(name): \(cost)")
        }
    }
}
