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

    /// Paragraphs of empty pairs only, on one line or two.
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
        // A right-to-left paragraph stands at the right edge by its first
        // letter unless a container says otherwise (#83).
        let hebrew = parse("<div align=\"center\">\n\nשלום עולם\n\n</div>\n\nשלום עולם")
        XCTAssertEqual(hebrew.map(Self.drawnAlignment), ["C", "R"])
        XCTAssertEqual(hebrew.map(\.alignment), [.center, .natural], "the stamp stays the containers' alone")
    }

    // MARK: The stack

    /// GitHub: an unclosed `<p align="center">` ends at the blank line (the
    /// end of its HTML block); an unclosed `<div>` runs to the document's
    /// end; `<div align="center">` + blank line + Markdown + blank line +
    /// `</div>` centres the Markdown paragraphs. An opener with text and no
    /// closer is the layout it applied, never text (#68 T9: it was drawn
    /// raw, half of no pair): its line reads "a", aligned up to the blank
    /// line.
    func testAnUnclosedParagraphEndsAtItsBlankLineAndADivAtTheDocumentsEnd() {
        XCTAssertEqual(stamped("<p align=\"center\">\nHello\n\nafter"), ["text \"Hello\" @C", "text \"after\""])
        XCTAssertEqual(stamped("<div align=\"center\">\nHello\n\nafter\n\n- item"),
                       ["text \"Hello\" @C", "text \"after\" @C", "text \"• item\" @C"])
        XCTAssertEqual(stamped("<div align=\"center\">\n\n**Bold** para\n\n</div>\n\nafter"),
                       ["text \"Bold para\" @C", "text \"after\""])
        XCTAssertEqual(stamped("<p align=\"right\">a\n\nb"), ["text \"a\" @R", "text \"b\""])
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
    /// step, so it never moves the alignment around the list. Since 1.18
    /// (K40) a quote's or an alert's layout and `<hr>` lines keep the
    /// page's boundaries — a paragraph break, the rule — still without the
    /// alignment (`testParagraphBlocksInAQuoteAreSeparateParagraphs`).
    func testALayoutTagInAQuoteAlertItemCellOrFootnoteDrawsAsAtTheBase() {
        let cases: [(String, [String])] = [
            ("> <p align=\"center\">\n> a\n> </p>", ["quote1 \"a\""]),
            ("> [!NOTE]\n> <div align=\"center\">\n> a\n> </div>", ["alert.note \"a\""]),
            ("> a\n> <hr>\n> b", ["quote1 \"a\n\(Self.ruleCharacters)\nb\""]),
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
        // A quote inside a centred div is stamped; its body draws as its
        // twin without the tags (1.18: the `<p>` line a paragraph of its own).
        XCTAssertEqual(stamped("<div align=\"center\">\n\n> q\n> <p align=\"right\">r</p>\n\n</div>"),
                       ["quote1 \"q\n \nr\" @C"])
        XCTAssertEqual(stamped("<div align=\"center\">\n\n> q\n>\n> r\n\n</div>"), ["quote1 \"q\n \nr\" @C"])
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
    /// stays text (K12); in a quote or an alert it is the rule `***` is
    /// there (1.18, K40), on a quoted item's line the item's text as before.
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
        XCTAssertEqual(drawn("> a\n> <hr>\n> b"), ["quote1 \"a\n\(Self.ruleCharacters)\nb\""])
        XCTAssertEqual(drawn("> a\n> <hr>\n> b"), drawn("> a\n> ***\n> b"))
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
        XCTAssertEqual(drawn("> <hr>\n> text\n> ==="), ["quote1 \"\(Self.ruleCharacters)\ntext ===\""])
        // The opener nothing closes is the line's layout, never its text
        // (#68 T9).
        XCTAssertEqual(drawn("<center>Hello\nworld\n---"), ["text \"Hello world\"", rule])
        XCTAssertEqual(drawn("<p align=\"center\">Hello\nworld\n==="), ["text \"Hello world ===\""])
    }

    // MARK: HTML blocks in quotes and alerts (1.18, K40)

    /// The body of `markdown`'s first quote or alert.
    private func quotedBody(_ markdown: String) -> String? {
        for block in parse(markdown) {
            switch block.content {
            case .blockquote(let body, _), .alert(_, let body): return body
            default: continue
            }
        }
        return nil
    }

    /// The rows' heights of `markdown` in `spacing` at `width`.
    private func heights(_ markdown: String, spacing: BodySpacing, width: CGFloat) -> [CGFloat] {
        let theme = theme.withSpacing(spacing)
        return BlockHeightMeasurer.measure(blocks: MarkdownBlockParser(theme: theme).parse(markdown), theme: theme,
                                           fontScale: 1, contentWidth: width, math: Self.mathStub).table.heights
    }

    /// `html` reads as its Markdown twin in every reader of a quote: the
    /// drawn string with every attribute, print's lines, the rows' heights
    /// in both spacings at two widths, Contents, link ids and fold sections.
    /// `marks`: the anchors the HTML version's drawn body carries beyond its
    /// twin (`<h2 id="x">`: the heading's own id, `InlineAnchorAttribute`),
    /// in order; with them set aside, the two are equal.
    private func assertReadsAsItsTwin(_ html: String, _ twin: String, marks: [String] = [],
                                      file: StaticString = #filePath, line: UInt = #line) throws {
        let label = "\(html.debugDescription) vs \(twin.debugDescription)"
        let body = try XCTUnwrap(quotedBody(html), label, file: file, line: line)
        let twinBody = try XCTUnwrap(quotedBody(twin), label, file: file, line: line)
        let renderer = renderer
        /// The drawn string; a table's source (one object per drawing)
        /// left out: print's lines and the heights compare the table.
        func drawnString(_ body: String) -> AttributedString {
            var text = renderer.renderQuotedBody(body)
            let ranges = text.runs.filter { $0[QuotedTableSourceAttribute.self] != nil }.map(\.range)
            for range in ranges { text[range][QuotedTableSourceAttribute.self] = nil }
            return text
        }
        var drawn = drawnString(body)
        XCTAssertEqual(InlineAnchorAttribute.names(in: drawn), marks, label, file: file, line: line)
        if !marks.isEmpty { drawn[InlineAnchorAttribute.self] = nil }
        XCTAssertEqual(drawn, drawnString(twinBody), label, file: file, line: line)
        /// Print's lines, its text's marks set aside with `marks` (print
        /// reads none: they come with the window's rows).
        func printed(_ body: String, setAside: Bool) -> [MarkdownRenderer.PrintedQuoteLine] {
            renderer.printedQuotedBody(body).map { line in
                guard setAside else { return line }
                switch line {
                case .text(var text):
                    text[InlineAnchorAttribute.self] = nil
                    return .text(text)
                case .heading(var text, let level):
                    text[InlineAnchorAttribute.self] = nil
                    return .heading(text, level: level)
                default:
                    return line
                }
            }
        }
        XCTAssertEqual(printed(body, setAside: !marks.isEmpty), printed(twinBody, setAside: false), label,
                       file: file, line: line)
        for spacing in [BodySpacing.comfortable, .compact] {
            for width in [CGFloat(320), 700] {
                XCTAssertEqual(heights(html, spacing: spacing, width: width), heights(twin, spacing: spacing, width: width),
                               "\(label) \(spacing) @\(Int(width))", file: file, line: line)
            }
        }
        let blocks = parse(html), twinBlocks = parse(twin)
        XCTAssertEqual(ToCEntry.entries(of: blocks).map { "\($0.level) \($0.title)" },
                       ToCEntry.entries(of: twinBlocks).map { "\($0.level) \($0.title)" }, label, file: file, line: line)
        XCTAssertEqual(HeadingAnchors.ids(for: HeadingAnchors.headings(of: blocks, renderer: renderer).map(\.text)),
                       HeadingAnchors.ids(for: HeadingAnchors.headings(of: twinBlocks, renderer: renderer).map(\.text)),
                       label, file: file, line: line)
        XCTAssertEqual(SectionBounds.sections(of: blocks).map { [$0.row, $0.end] },
                       SectionBounds.sections(of: twinBlocks).map { [$0.row, $0.end] }, label, file: file, line: line)
    }

    /// Paragraph blocks in a quote or an alert — `<p>` lines, `<div>` and
    /// `<center>` blocks, a `<p>` line after text — are separate paragraphs,
    /// each drawn as its Markdown twin with a blank quoted line between.
    /// Until 1.18 the tags were hidden but their break was
    /// lost: "one two", one sentence. An `align` in a quote is not applied
    /// (as before, NOT covered by #68): the twin is natural.
    func testParagraphBlocksInAQuoteAreSeparateParagraphs() throws {
        let pairs: [(String, String)] = [
            ("> <p>one</p>\n> <p>two</p>", "> one\n>\n> two"),
            ("> [!NOTE]\n> <p>one</p>\n> <p>two</p>", "> [!NOTE]\n> one\n>\n> two"),
            ("> <div>\n> one\n> </div>\n> <div>\n> two\n> </div>", "> one\n>\n> two"),
            ("> <center>one</center>\n> <center>two</center>", "> one\n>\n> two"),
            ("> one\n> <p>two</p>", "> one\n>\n> two"),
            ("> <p>one</p>\n> two", "> one\n>\n> two"),
            ("> <p>one</p>\n>\n> <p>two</p>", "> one\n>\n> two"),
            ("> > <p>one</p>\n> > <p>two</p>", "> > one\n> >\n> > two"),
            ("> <p align=\"center\">one</p>\n> <p align=\"right\">two</p>", "> one\n>\n> two"),
            ("> <div align=\"center\">\n> one\n> </div>\n> two", "> one\n>\n> two"),
            ("> <p>one *a*</p>\n> <p>two `b`</p>", "> one *a*\n>\n> two `b`"),
        ]
        for (html, twin) in pairs {
            try assertReadsAsItsTwin(html, twin)
        }
        XCTAssertEqual(drawn("> <p>one</p>\n> <p>two</p>"), ["quote1 \"one\n \ntwo\""])
        XCTAssertEqual(drawn("> [!TIP]\n> <div>\n> one\n> </div>\n> <div>\n> two\n> </div>"), ["alert.tip \"one\n \ntwo\""])
    }

    /// Blocks side by side on one line (`<p>one</p><p>two</p>`) are read
    /// as written on lines of their own (`<p>one</p>⏎<p>two</p>`), on the
    /// page and in a quote or an alert alike (`HTMLBlockSyntax
    /// .layoutEvents`, the page's one reader): two paragraphs, each with
    /// its own alignment on the page. Until 1.18 both drew "onetwo", two
    /// words run into one.
    func testBlocksSideBySideOnOneLineAreReadAsOnTwo() throws {
        let page: [(String, String)] = [
            ("<p>one</p><p>two</p>", "<p>one</p>\n<p>two</p>"),
            ("<div>one</div><div>two</div>", "<div>one</div>\n<div>two</div>"),
            ("<center>one</center><center>two</center>", "<center>one</center>\n<center>two</center>"),
            ("<p>one</p> <p>two</p>", "<p>one</p>\n<p>two</p>"),
            ("<p>a</p><p>b</p><div>c</div>", "<p>a</p>\n<p>b</p>\n<div>c</div>"),
            ("<p align=\"center\">one</p><p align=\"right\">two</p>",
             "<p align=\"center\">one</p>\n<p align=\"right\">two</p>"),
            ("<p>**one**</p><p><b>two</b> `x`</p>", "<p>**one**</p>\n<p><b>two</b> `x`</p>"),
            ("<p>one</p><p>two\nmore</p>", "<p>one</p>\n<p>two\nmore</p>"),
            ("<p>one</p><!-- c --><p>two</p>", "<p>one</p><!-- c -->\n<p>two</p>"),
            ("Intro.\n\n<p>one</p><p>two</p>\n\nOutro.", "Intro.\n\n<p>one</p>\n<p>two</p>\n\nOutro."),
            ("- a\n  <p>one</p><p>two</p>\n- b", "- a\n  <p>one</p>\n  <p>two</p>\n- b"),
        ]
        for (oneLine, twoLines) in page {
            assertPageReadsAsItsTwin(oneLine, twoLines)
        }
        XCTAssertEqual(stamped("<p align=\"center\">one</p><p>two</p>"), ["text \"one\" @C", "text \"two\""])
        XCTAssertFalse(drawnTexts("- a\n  <p>one</p><p>two</p>").joined().contains("onetwo"))

        let quoted: [(String, String)] = [
            ("> <p>one</p><p>two</p>", "> one\n>\n> two"),
            ("> [!NOTE]\n> <div>one</div><div>two</div>", "> [!NOTE]\n> one\n>\n> two"),
            ("> <center>one</center> <center>two</center>", "> one\n>\n> two"),
            ("> <p>a</p><p>b</p><p>c</p>", "> a\n>\n> b\n>\n> c"),
            ("> text\n> <p>one</p><p>two</p>\n> more", "> text\n>\n> one\n>\n> two\n>\n> more"),
            ("> <p>one</p><p>two\n> more</p>", "> one\n>\n> two\n> more"),
            ("> <p>**one**</p><p>`two`</p>", "> **one**\n>\n> `two`"),
            ("> <p align=\"center\">one</p><p>two</p>", "> one\n>\n> two"),
        ]
        for (html, twin) in quoted {
            try assertReadsAsItsTwin(html, twin)
        }
        XCTAssertEqual(drawn("> <p>one</p><p>two</p>"), ["quote1 \"one\n \ntwo\""])
    }

    /// Blocks side by side on a line a quote reads as before (an item owns
    /// it; or a layout paragraph left open above takes it in, its tags
    /// pairing in that text, K12) read as the same blocks written one per
    /// line there: more of that paragraph, a space apart, "one two" — never
    /// run into one word, "onetwo", as until 1.18.
    func testBlocksSideBySideOnALineReadAsBeforeAreASpaceApart() throws {
        let pairs: [(String, String)] = [
            ("> - delta\n>   <p>one</p><p>two</p>", "> - delta\n>   <p>one</p>\n>   <p>two</p>"),
            ("> 1. delta\n>    <div>one</div><div>two</div>", "> 1. delta\n>    <div>one</div>\n>    <div>two</div>"),
            ("> [!NOTE]\n> - delta\n>   <p>one</p><p>two</p>", "> [!NOTE]\n> - delta\n>   <p>one</p>\n>   <p>two</p>"),
            ("> - delta\n>\n>   <p>one</p> <p>two</p>", "> - delta\n>\n>   <p>one</p>\n>   <p>two</p>"),
            ("> - delta\n>   <p>a</p><p>b</p><p>c</p>", "> - delta\n>   <p>a</p>\n>   <p>b</p>\n>   <p>c</p>"),
            ("> - delta\n>   <p>one</p><p>two\n>   more</p>", "> - delta\n>   <p>one</p>\n>   <p>two\n>   more</p>"),
            ("> - delta\n>   <p></p><p>one</p><p>two</p>", "> - delta\n>   <p></p><p>one</p>\n>   <p>two</p>"),
            ("> <p>delta\n> <p>one</p><p>two</p>\n> </p>", "> <p>delta\n> <p>one</p>\n> <p>two</p>\n> </p>"),
            ("> <div>delta\n> <p>one</p><p>two</p>\n> </div>", "> <div>delta\n> <p>one</p>\n> <p>two</p>\n> </div>"),
        ]
        for (oneLine, twin) in pairs {
            try assertReadsAsItsTwin(oneLine, twin)
        }
        XCTAssertEqual(drawn("> - delta\n>   <p>one</p><p>two</p>"), ["quote1 \"• delta one two\""])
        XCTAssertEqual(drawn("> <p>delta\n> <p>one</p><p>two</p>\n> </p>"), ["quote1 \"delta one two\""])
        // Their ids are marked where each block's text is, as on the twin.
        let marked = try XCTUnwrap(quotedBody("> - delta\n>   <p id=\"a\">one</p><p id=\"b\">two</p>"))
        let markedTwin = try XCTUnwrap(quotedBody("> - delta\n>   <p id=\"a\">one</p>\n>   <p id=\"b\">two</p>"))
        XCTAssertEqual(InlineAnchorAttribute.names(in: renderer.renderQuotedBody(marked)), ["a", "b"])
        XCTAssertEqual(renderer.renderQuotedBody(marked), renderer.renderQuotedBody(markedTwin))
        // A line that is no blocks side by side stays as written.
        XCTAssertEqual(MarkdownRenderer.spacingBlocks("  <p>one</p>x", leading: ["<p>two</p>"]), "  <p>one</p>x")
        #if DEBUG
        // An item's other tag lines are never lexed for it (a byte test,
        // `mayHoldBlocksSideBySide`); its blocks side by side once each.
        let others = (0..<20).map { "- item \($0)\n  <div>text \($0)</div>\n  <p>open \($0)" }.joined(separator: "\n")
        let before = MarkdownRenderer.quotedHTMLLexingsForTesting.count
        _ = MarkdownRenderer.quotedBodyLines(others, definitions: .none)
        XCTAssertEqual(MarkdownRenderer.quotedHTMLLexingsForTesting.count - before, 0)
        let sideBySide = (0..<20).map { "- item \($0)\n  <p>one</p><p>two</p>" }.joined(separator: "\n")
        let sideBefore = MarkdownRenderer.quotedHTMLLexingsForTesting.count
        _ = MarkdownRenderer.quotedBodyLines(sideBySide, definitions: .none)
        XCTAssertEqual(MarkdownRenderer.quotedHTMLLexingsForTesting.count - sideBefore, 20)
        #endif
    }

    /// `oneLine` reads on the page as `twoLines`, the same blocks written
    /// on lines of their own: each row's role, stamp and drawn string with
    /// every attribute, how its paragraphs are drawn, the anchors above it,
    /// and the rows' heights in both spacings at two widths.
    private func assertPageReadsAsItsTwin(_ oneLine: String, _ twoLines: String,
                                          file: StaticString = #filePath, line: UInt = #line) {
        let label = "\(oneLine.debugDescription) vs \(twoLines.debugDescription)"
        XCTAssertEqual(stamped(oneLine), stamped(twoLines), label, file: file, line: line)
        let blocks = parse(oneLine), twin = parse(twoLines)
        XCTAssertEqual(blocks.count, twin.count, label, file: file, line: line)
        for (block, twinBlock) in zip(blocks, twin) {
            if case .text(let text) = block.content, case .text(let twinText) = twinBlock.content {
                XCTAssertEqual(text, twinText, label, file: file, line: line)
            }
            XCTAssertEqual(Self.drawnAlignment(block), Self.drawnAlignment(twinBlock), label, file: file, line: line)
            XCTAssertEqual(block.anchorsAbove, twinBlock.anchorsAbove, label, file: file, line: line)
        }
        for spacing in [BodySpacing.comfortable, .compact] {
            for width in [CGFloat(320), 700] {
                XCTAssertEqual(heights(oneLine, spacing: spacing, width: width),
                               heights(twoLines, spacing: spacing, width: width),
                               "\(label) \(spacing) @\(Int(width))", file: file, line: line)
            }
        }
    }

    /// A layout opener nothing closes (`<center>Hello⏎world`) is the
    /// layout its line applied, never text, in a quote or an alert as on
    /// the page (#68 T9, `MarkdownBlockParser.withoutLoneLayoutOpeners`):
    /// the quote draws the words its twin draws, no tag. Until the merge
    /// with T9 the page dropped it while the quote drew "<center>Hello
    /// world". An opener something closes stays and draws nothing with its
    /// partner; a line an item owns keeps it, as on the page.
    func testALoneLayoutOpenerInAQuoteIsNoTextAsOnThePage() throws {
        let rule = Self.ruleCharacters
        let cases: [(quoted: String, quote: String, page: String, pageDrawn: [String])] = [
            ("> <center>Hello\n> world\n> ---", "quote1 \"Hello world\n\(rule)\"",
             "<center>Hello\nworld\n---", ["text \"Hello world\"", "text \"\(rule)\""]),
            ("> <p align=\"center\">Hello\n> world\n> ===", "quote1 \"Hello world ===\"",
             "<p align=\"center\">Hello\nworld\n===", ["text \"Hello world ===\""]),
            ("> <div><center>Hello\n> world", "quote1 \"Hello world\"",
             "<div><center>Hello\nworld", ["text \"Hello world\""]),
            ("> <center>Hello <b>bold</b>\n> world", "quote1 \"Hello bold world\"",
             "<center>Hello <b>bold</b>\nworld", ["text \"Hello bold world\""]),
            ("> <p>one</p><center>Hello\n> world", "quote1 \"one\n \nHello world\"",
             "<p>one</p><center>Hello\nworld", ["text \"one\"", "text \"Hello world\""]),
            ("> text\n> <center>Hello\n> world", "quote1 \"text\n \nHello world\"",
             "text\n<center>Hello\nworld", ["text \"text\"", "text \"Hello world\""]),
            ("> [!NOTE]\n> <center>Hello\n> world", "alert.note \"Hello world\"",
             "<center>Hello\nworld", ["text \"Hello world\""]),
            ("> <center>Hello\n> world</center>", "quote1 \"Hello world\"",
             "<center>Hello\nworld</center>", ["text \"Hello world\""]),
            // A layout line read on into a paragraph left open (K12): the
            // page's own paragraph, one line of the quote's; the same
            // words, no tag — and a closer below in that paragraph keeps
            // its opener (dropped, the closer would draw "</p>").
            ("> <center>one\n> <center>two", "quote1 \"one two\"",
             "<center>one\n<center>two", ["text \"one\"", "text \"two\""]),
            ("> <div><p>one</p>\n> <div>two", "quote1 \"one two\"",
             "<div><p>one</p>\n<div>two", ["text \"one\"", "text \"two\""]),
            ("> <div>one\n> <p>two\n> </p>", "quote1 \"one two\"",
             "<div>one\n<p>two\n</p>", ["text \"one\"", "text \"two\""]),
        ]
        for (quoted, quote, page, pageDrawn) in cases {
            XCTAssertEqual(drawn(quoted), [quote], quoted.debugDescription)
            XCTAssertEqual(drawn(page), pageDrawn, page.debugDescription)
        }
        // A hard break on the line stays one.
        let broken = try XCTUnwrap(quotedBody("> <center>Hello  \n> world"))
        XCTAssertEqual(MarkdownRenderer.quotedBodyLines(broken, definitions: .none),
                       MarkdownRenderer.quotedBodyLines("Hello  \nworld", definitions: .none))
        // An item's line keeps its tag, on the page and in the quote.
        XCTAssertTrue(drawn("> - a\n>   <center>Hello").first?.contains("<center>Hello") == true)
        XCTAssertTrue(drawn("- a\n  <center>Hello").contains { $0.contains("<center>Hello") })
    }

    /// `<h1>`…`<h6>` on one line in a quote or an alert (the page's reader,
    /// `MarkdownBlockParser.htmlHeading`) is the heading its Markdown twin
    /// `> ## Title` is: the same look and height, a Contents entry, a link
    /// id, its place in fold sections and section copy. Until
    /// 1.18 it drew "Title text" on one line, no heading.
    func testAnHTMLHeadingInAQuoteIsItsMarkdownTwin() throws {
        for level in 1...6 {
            let marks = String(repeating: "#", count: level)
            try assertReadsAsItsTwin("> <h\(level)>Title</h\(level)>\n> text", "> \(marks) Title\n> text")
            try assertReadsAsItsTwin("> text\n> <h\(level)>Title</h\(level)>\n> more", "> text\n> \(marks) Title\n> more")
        }
        let pairs: [(String, String)] = [
            ("> [!TIP]\n> <h3>Tip</h3>\n> body", "> [!TIP]\n> ### Tip\n> body"),
            ("> <h2 align=\"center\">Title</h2>", "> ## Title"),
            ("> <h2>*Title* `code`</h2>\n> text", "> ## *Title* `code`\n> text"),
            ("> <h2>Title</h2>\n> <h3>Sub</h3>", "> ## Title\n> ### Sub"),
            ("> <p>one</p>\n> <h2>Title</h2>\n> <p>two</p>", "> one\n> ## Title\n> two"),
            ("> > <h2>Title</h2>\n> > text", "> > ## Title\n> > text"),
            ("# Top\n\n> <h2>Title</h2>\n> text\n\n## Next", "# Top\n\n> ## Title\n> text\n\n## Next"),
        ]
        for (html, twin) in pairs {
            try assertReadsAsItsTwin(html, twin)
        }
        // Its own id marked on it (a link lands on its line), all else the twin's.
        try assertReadsAsItsTwin("> <H2 id=\"x\">Title</H2>", "> ## Title", marks: ["x"])
        XCTAssertEqual(drawn("> <h2>Title</h2>\n> text"), ["quote1 \"Title\ntext\""])
        // In Contents and as a link's target.
        let markdown = "# Top\n\n> <h2>Title</h2>\n> text\n\n> [!TIP]\n> <h3>Tip</h3>\n> body"
        let blocks = parse(markdown)
        XCTAssertEqual(ToCEntry.entries(of: blocks).map { "\($0.level) \($0.title)" }, ["1 Top", "2 Title", "3 Tip"])
        // A Contents click lands on the heading's own line.
        let lines = markdown.components(separatedBy: "\n")
        XCTAssertEqual(ToCEntry.entries(of: blocks).map { lines[$0.sourceLine] },
                       ["# Top", "> <h2>Title</h2>", "> <h3>Tip</h3>"])
        let headings = HeadingAnchors.headings(of: blocks, renderer: renderer)
        XCTAssertEqual(HeadingAnchors.ids(for: headings.map(\.text)), ["top", "title", "tip"])
        guard case .heading(let id) = HeadingAnchors.target(forFragment: "tip", in: headings) else {
            return XCTFail("no target")
        }
        XCTAssertNotNil(QuotedHeadings.split(id))
        // Section copy: the twin's (the page's section holds the quotes;
        // a quoted heading starts none), the heading line as written.
        let twinMarkdown = "# Top\n\n> ## Title\n> text\n\n> [!TIP]\n> ### Tip\n> body"
        let twinBlocks = parse(twinMarkdown)
        for index in 0...2 {
            let section = SectionExtractor.extractSection(from: markdown, entry: ToCEntry.entries(of: blocks)[index],
                                                          blocks: blocks)
            let twinSection = SectionExtractor.extractSection(
                from: twinMarkdown, entry: ToCEntry.entries(of: twinBlocks)[index], blocks: twinBlocks)
            XCTAssertEqual(section?.replacingOccurrences(of: "<h2>Title</h2>", with: "## Title")
                .replacingOccurrences(of: "<h3>Tip</h3>", with: "### Tip"), twinSection, "\(index)")
            XCTAssertEqual(section == nil, index > 0, "\(index)")
        }
    }

    /// A line that is only `<hr>` in a quote or an alert is the quoted rule
    /// its twin is (`> ---`; after text `> ***`, as `---` under text is an
    /// underline). Until 1.18 it stayed the text "<hr>".
    func testAnHRLineInAQuoteIsItsRule() throws {
        let pairs: [(String, String)] = [
            ("> <hr>", "> ---"),
            ("> [!NOTE]\n> <hr/>", "> [!NOTE]\n> ---"),
            ("> a\n> <hr>\n> b", "> a\n> ***\n> b"),
            ("> a\n>\n> <HR class=\"x\">\n>\n> b", "> a\n>\n> ---\n>\n> b"),
            ("> <p>a</p>\n> <hr>\n> <p>b</p>", "> a\n> ***\n> b"),
            ("> > a\n> > <hr>", "> > a\n> > ***"),
        ]
        for (html, twin) in pairs {
            try assertReadsAsItsTwin(html, twin)
        }
        XCTAssertEqual(drawn("> <hr>"), ["quote1 \"\(Self.ruleCharacters)\""])
    }

    /// Wrapper lines around a quoted table (`<div align="center">` …
    /// `</div>`) are hidden, the table drawn as its twin without them;
    /// a wrapper around text the same. Until 1.18 both tags
    /// stayed as raw text above and below the table.
    func testAWrapperAroundAQuotedTableIsHidden() throws {
        let table = "> | a | b |\n> |---|---|\n> | 1 | 2 |"
        let pairs: [(String, String)] = [
            ("> <div align=\"center\">\n\(table)\n> </div>", table),
            ("> [!NOTE]\n> <div>\n\(table)\n> </div>", "> [!NOTE]\n\(table)"),
            ("> <div>\n> text\n> </div>", "> text"),
            ("> <div>\n> <p>a</p>\n> </div>", "> a"),
            ("> <div align=\"center\">\n> <h2>Title</h2>\n> </div>", "> ## Title"),
            // A wrapper whose closer is no part of the text it leads: no
            // line of it, nor of a Setext title under it.
            ("> <div>\n> text\n> <h2>Title</h2>\n> </div>", "> text\n> ## Title"),
            ("> <div>\n> text\n>\n> more\n> </div>", "> text\n>\n> more"),
            ("> <div>\n> text\n> ===", "> text\n> ==="),
            ("> [!NOTE]\n> <center>\n> text\n> ---", "> [!NOTE]\n> text\n> ---"),
            // Text right above a table is its own paragraph (GFM), text
            // below needs a blank line (else a row): the twin's lines.
            ("> text\n> <div>\n\(table)\n> </div>\n> more", "> text\n\(table)\n>\n> more"),
        ]
        for (html, twin) in pairs {
            try assertReadsAsItsTwin(html, twin)
        }
    }

    /// What a quote's reader cannot read as the page does stays exactly
    /// as before 1.18 (pinned from `7f3eaac`'s output), no word lost: a
    /// tag line an item owns, a heading over two lines or with a picture,
    /// `<details>`'s own lines, raw text (`<pre>`), a wrapper that opens
    /// before text on its line, a line indented four columns (code), an
    /// `<hr>` with text, and a footnote's body.
    func testWhatAQuoteCannotReadAsThePageStaysAsBefore() {
        let unchanged: [(String, [String])] = [
            ("> - a\n>   <p>b</p>\n>   c", ["quote1 \"• a b c\""]),
            ("> - a\n>   <hr>", ["quote1 \"• a <hr>\""]),
            ("> <h2>\n> Title</h2>", ["quote1 \"Title\""]),
            ("> <h2><img src=\"x.png\"> Title</h2>\n> text", ["quote1 \"<img src=\"x.png\"> Title text\""]),
            ("> <pre>\n> <p>x</p>\n> </pre>", ["quote1 \"<pre> x </pre>\""]),
            ("> <div>text\n> more</div>", ["quote1 \"text more\""]),
            ("> <hr> x", ["quote1 \"<hr> x\""]),
            ("> text <p>x</p>", ["quote1 \"text x\""]),
            ("> <p align=\"center\">Hello\n> </p>", ["quote1 \"Hello\""]),
            ("> <p>Hello\n> <h2>T</h2>\n> </p>", ["quote1 \"Hello T\""]),
        ]
        for (markdown, expected) in unchanged {
            XCTAssertEqual(drawn(markdown), expected, markdown.debugDescription)
        }
        XCTAssertEqual(ToCEntry.entries(of: parse("> <h2>\n> Title</h2>")).count, 0)
        // Four columns in: code, as before and as the twin.
        XCTAssertEqual(MarkdownRenderer.quotedBodyLines("    <p>x</p>", definitions: .none),
                       MarkdownRenderer.quotedBodyLines("    x", definitions: .none).map { _ in
                           MarkdownRenderer.QuotedBodyLine.code(lines: ["<p>x</p>"], language: "") })
        // `<details>`: its tags stay text, the `<p>` line in it a paragraph.
        let details = drawn("> <details>\n> <summary>S</summary>\n> <p>x</p>\n> </details>")
        XCTAssertEqual(details, ["quote1 \"<details> <summary>S</summary>\n \nx\n \n</details>\""])
        // A footnote's body reads as before: one paragraph.
        XCTAssertEqual(drawn("x[^1]\n\n[^1]: <p>a</p>\n    <p>b</p>").last, drawn("x[^1]\n\n[^1]: a b").last)
    }

    /// A quote whose lines start with other tags (`<br>`, `<span>`, `<b>`)
    /// costs no lexing of its lines and no per-line HTML test: the page's
    /// name test turns the body away (`quotedHTMLLineTestsForTesting`) and
    /// each of its lines (`quotedHTMLLexingsForTesting`); each layout line
    /// is lexed once.
    func testOtherTagLinesInAQuoteCostNoLexing() {
        #if DEBUG
        let others = (0..<50).map { "<br>\ntext \($0)\n<span>x</span> y\n<b>z</b> w" }.joined(separator: "\n")
        let before = MarkdownRenderer.quotedHTMLLexingsForTesting.count
        let testsBefore = MarkdownRenderer.quotedHTMLLineTestsForTesting.count
        let lines = MarkdownRenderer.quotedBodyLines(others, definitions: .none)
        XCTAssertEqual(MarkdownRenderer.quotedHTMLLexingsForTesting.count - before, 0)
        XCTAssertEqual(MarkdownRenderer.quotedHTMLLineTestsForTesting.count - testsBefore, 0)
        XCTAssertEqual(lines.count, 1, "one paragraph, as before")
        // One `<p>` line among them: the body is read, each other tag line
        // tested once and turned away by the name test, never lexed.
        let mixedBefore = MarkdownRenderer.quotedHTMLLexingsForTesting.count
        let mixedTestsBefore = MarkdownRenderer.quotedHTMLLineTestsForTesting.count
        _ = MarkdownRenderer.quotedBodyLines("<p>a</p>\n" + others, definitions: .none)
        XCTAssertEqual(MarkdownRenderer.quotedHTMLLexingsForTesting.count - mixedBefore, 1)
        XCTAssertEqual(MarkdownRenderer.quotedHTMLLineTestsForTesting.count - mixedTestsBefore, 151)
        let layout = (0..<50).map { "<div>\ntext \($0)\n</div>" }.joined(separator: "\n")
        let layoutBefore = MarkdownRenderer.quotedHTMLLexingsForTesting.count
        _ = MarkdownRenderer.quotedBodyLines(layout, definitions: .none)
        XCTAssertEqual(MarkdownRenderer.quotedHTMLLexingsForTesting.count - layoutBefore, 100)
        #endif
    }

    /// A wrapper lead of many layout tags over a long paragraph that
    /// closes none of them costs the paragraph once per tag NAME, not its
    /// tags times its length (`withoutLoneLead`: `> ` + `<div>`
    /// x 4000 over 4000 lines took 8 s to open). CPU at n and 8n
    /// (`CostScaling`); the drawn text shows the lead is still dropped.
    func testAWrapperLeadOfManyTagsCostsTheParagraphOnce() {
        XCTAssertEqual(drawn("> <div><div><p>\n> word\n> word"), ["quote1 \"word word\""])
        let cost = CostScaling.compare(small: 200, limit: 24) { n in
            let body = String(repeating: "<div>", count: n) + "\n"
                + Array(repeating: "word word", count: n).joined(separator: "\n")
            return { _ = MarkdownRenderer.quotedBodyLines(body, definitions: .none) }
        }
        XCTAssertLessThanOrEqual(cost.ratio, 24, cost.description)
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

    /// The widely copied header with an HTML title (T4: its linked logo a
    /// centred picture above the centred heading "Appname", the `<br>`s
    /// around them dropped, the tagline a centred h4), linked badges whose `<a href>` stands on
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
        XCTAssertEqual(Array(stamped(header).prefix(3)), [
            "image @C", "h1 Appname @C", "h4 A small tool built on <a href=\"https://example.com/fw\">a framework</a>. @C",
        ])
        XCTAssertEqual(pictures(header).first, "logo.png→https://example.com/app")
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
            // After the second review: M1-M3.
            "- x\n  <a href=\"u\">\n  ![m][r]\n  </a>\n- y\n\n[r]: a.png", "<a href=\"u\">\n![m](a.png)\ntext\n</a>\n- a",
            "- a\n  <!--\n  --> <p align=\"center\">x</p> tail\n  - b", "1. a\n   <!-- c --> <hr> tail\n2. b",
            "1. a\n   </div>\n   Term\n   <p align=\"center\"><!-- c -->\n5. y\n7. z",
            "- a\n  Term\n  <div align=\"center\"><!-- c -->\n  5. y\n  7. z\n- b",
            "1. x\n   1. </center>\n      <center>**c**\n      <p align=\"center\">Hello</p>\n2. y",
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

    /// A helper was handed a block of another kind than it draws.
    fileprivate struct UnexpectedBlock: Error, CustomStringConvertible {
        let expected: String
        var description: String { "not " + expected }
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

    /// A quote's layout openers nothing closes cost linear time: a line
    /// asks for a closer below once per name, and the lines read on into
    /// one paragraph (K12) are read below once together
    /// (`MarkdownRenderer.withoutLoneOpeners`), with or without a closer
    /// at the end (CPU at n and 8n, `CostScaling`; never the clock).
    func testAQuotesLoneLayoutOpenersAreReadInLinearTime() {
        let parser = MarkdownBlockParser(theme: theme)
        let renderer = renderer
        let shapes: [(String, (Int) -> String)] = [
            ("read on", { String(repeating: "> <center>x\n", count: $0) }),
            ("read on, closed at the end", { String(repeating: "> <center>x\n", count: $0) + "> </center>" }),
            ("three names", { String(repeating: "> <div><p><center>x\n", count: $0) }),
        ]
        for (name, make) in shapes {
            let cost = CostScaling.compare(small: 250, limit: 24) { count in
                let markdown = make(count)
                return {
                    for block in parser.parse(markdown) {
                        if case .blockquote(let body, _) = block.content { _ = renderer.renderQuotedBody(body) }
                    }
                }
            }
            XCTAssertLessThan(cost.ratio, 24, "\(name): \(cost)")
        }
    }
}

// MARK: - Aligned drawing (#68 T5)

/// Pictures, rows of pictures and headings inside a layout container are
/// DRAWN at its stamp (`MarkdownBlock.drawnAlignment`), as GitHub draws a
/// README header; the measurer never reads the alignment, so a row is as tall
/// at every alignment. Pins by role: where the ink lies in the column, the
/// row's height against the measurer's, the rule's kinds.
extension HTMLLayoutTests {

    /// Only a picture, a row of pictures and a heading draw their stamp,
    /// and none of them under a list item (lists are never aligned, as the
    /// renderer keeps an item's lines at their side); every kind keeps its
    /// stamp, so the rule is the drawing's, not the parse's.
    func testOnlyPicturesRowsAndHeadingsOutsideAListDrawTheirStamp() {
        let inside = [
            "para", "- item", "1. one", "```\ncode\n```", "| a |\n|---|\n| b |", "> quote", "> [!NOTE]\n> alert",
            "$$\nx^2\n$$", "```mermaid\ngraph TD\nA-->B\n```", "# Heading", "![a](a.png)", "![a](a.png) ![b](b.png)",
            "---", "<details><summary>S</summary>\n\nbody\n\n</details>", "Term\n: definition", "mark[^1]",
            "- # Item heading", "- owner\n\n  ![owned](o.png)",
        ].joined(separator: "\n\n")
        for (tag, alignment) in [("center", MarkdownBlock.Alignment.center), ("right", .right)] {
            let blocks = parse("<div align=\"\(tag)\">\n\n\(inside)\n\n</div>\n\n# After\n\n![z](z.png)\n\n[^1]: note")
            let drawn = blocks.filter { $0.drawnAlignment != .natural }
            XCTAssertEqual(drawn.map(Self.kind), ["heading", "image", "imageRow"], tag)
            XCTAssertTrue(drawn.allSatisfy { $0.drawnAlignment == alignment }, tag)
            // Under a list item: stamped, drawn at its side.
            let owned = blocks.filter { $0.listIndent > 0 || $0.itemHeading != nil }
                .filter { ["heading", "image"].contains(Self.kind($0)) }
            XCTAssertEqual(owned.map(Self.kind), ["heading", "image"], tag)
            XCTAssertTrue(owned.allSatisfy { $0.alignment == alignment && $0.drawnAlignment == .natural }, tag)
            // After the `</div>`: natural.
            let after = blocks.filter { block in
                switch block.content {
                case .heading(_, let title, _): return title == "After"
                case .image(let url, _, _, _): return url == "z.png"
                default: return false
                }
            }
            XCTAssertEqual(after.map(\.drawnAlignment), [.natural, .natural], tag)
        }
    }

    fileprivate static func kind(_ block: MarkdownBlock) -> String {
        switch block.content {
        case .heading: return "heading"
        case .image: return "image"
        case .imageRow: return "imageRow"
        case .text: return "text"
        default: return "other"
        }
    }

    /// A folder holding `pic.png`, `pixels` in one solid blue (and nothing
    /// else), removed after the test.
    fileprivate func pictureFolder(pixels: CGSize) throws -> URL {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("HTMLLayoutTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        let context = try XCTUnwrap(CGContext(data: nil, width: Int(pixels.width), height: Int(pixels.height),
                                              bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(red: 0.1, green: 0.3, blue: 0.95, alpha: 1)
        context.fill(CGRect(origin: .zero, size: pixels))
        let image = try XCTUnwrap(context.makeImage())
        let output = NSMutableData()
        let destination = try XCTUnwrap(CGImageDestinationCreateWithData(output, "public.png" as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, nil)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        try (output as Data).write(to: folder.appendingPathComponent("pic.png"))
        try Data("x\n".utf8).write(to: folder.appendingPathComponent("doc.md"))
        return folder
    }

    /// Where a hosted row draws, in points from its leading edge: the
    /// picture's blue pixels and every other inked pixel (a caption, a
    /// placeholder), each as the span of columns they cover; and its height.
    fileprivate struct Ink {
        var height: CGFloat = 0
        var picture: ClosedRange<CGFloat>?
        var other: ClosedRange<CGFloat>?
    }

    /// `view` hosted `width` wide in an offscreen window (as a cell is) and
    /// drawn at 2 pixels per point.
    @MainActor
    fileprivate func ink(of view: some View, width: CGFloat) throws -> Ink {
        let hosted = Self.hosted(view, width: width)
        defer { hosted.window.contentView = nil; hosted.window.close() }
        return try ink(of: hosted.host, width: width)
    }

    /// `view` `width` wide in a hosting view in an offscreen window.
    @MainActor
    fileprivate static func hosted<V: View>(_ view: V, width: CGFloat) -> (window: NSWindow, host: NSView) {
        let host = NSHostingView(rootView: view.frame(width: width))
        let window = NSWindow(contentRect: NSRect(x: -30_000, y: -30_000, width: width + 40, height: 1_000),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let container = NSView(frame: NSRect(x: 0, y: 0, width: width + 40, height: 1_000))
        window.contentView = container
        host.frame = NSRect(x: 0, y: 0, width: width, height: max(1, host.fittingSize.height))
        container.addSubview(host)
        return (window, host)
    }

    /// What the hosting view `host` draws now, at its fitting height.
    @MainActor
    fileprivate func ink(of host: NSView, width: CGFloat) throws -> Ink {
        let scale: CGFloat = 2
        host.layoutSubtreeIfNeeded()
        let height = host.fittingSize.height
        host.frame = NSRect(x: 0, y: 0, width: width, height: height)
        host.layoutSubtreeIfNeeded()
        let bitmap = try XCTUnwrap(NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: Int(width * scale), pixelsHigh: Int(ceil(height) * scale),
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
            bytesPerRow: 0, bitsPerPixel: 0))
        bitmap.size = NSSize(width: width, height: ceil(height))
        NSAppearance(named: .aqua)!.performAsCurrentDrawingAppearance {
            host.cacheDisplay(in: NSRect(x: 0, y: 0, width: width, height: ceil(height)), to: bitmap)
        }
        let pixels = try XCTUnwrap(bitmap.bitmapData)
        var result = Ink(height: height)
        var picture: (Int, Int)?, other: (Int, Int)?
        func widen(_ span: inout (Int, Int)?, _ x: Int) { span = span.map { (min($0.0, x), max($0.1, x)) } ?? (x, x) }
        for y in 0..<bitmap.pixelsHigh {
            for x in 0..<bitmap.pixelsWide {
                let index = y * bitmap.bytesPerRow + x * 4
                let (r, b, a) = (Int(pixels[index]), Int(pixels[index + 2]), Int(pixels[index + 3]))
                // The picture's blue by its hue, however soft its edge is.
                if a > 12, b * 10 > a * 8, r * 10 < a * 3 {
                    widen(&picture, x)
                } else if a > 100 {
                    widen(&other, x)
                }
            }
        }
        result.picture = picture.map { CGFloat($0.0) / scale...CGFloat($0.1 + 1) / scale }
        result.other = other.map { CGFloat($0.0) / scale...CGFloat($0.1 + 1) / scale }
        return result
    }

    /// An image block's row as the cell builds it (`VirtualBlockList.rootView`
    /// around `MarkdownView.blockView`'s `.image` case).
    @MainActor
    fileprivate func imageRow(_ block: MarkdownBlock, theme: MarkdownTheme, scale: CGFloat, width: CGFloat,
                              documentURL: URL, alignment: MarkdownBlock.Alignment? = nil) throws -> some View {
        guard case .image(let url, let alt, let htmlWidth, let link) = block.content else {
            // A failure, never a skip: a parse that stops making the picture
            // is the regression these tests are for (review N1).
            XCTFail("not a picture: \(block.content)")
            throw UnexpectedBlock(expected: "a picture")
        }
        return VStack(alignment: .leading, spacing: BlockLayout.ImageBlock.captionSpacing) {
            ImageBlockView(url: url, alt: alt, width: htmlWidth, link: link, theme: theme, documentURL: documentURL,
                           fontScale: scale, contentWidth: width, alignment: alignment ?? block.drawnAlignment)
                .padding(.vertical, BlockLayout.Document.imageOuterVerticalPadding)
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .fixedSize(horizontal: false, vertical: true)
    }

    /// A picture with its caption in a centred and a right-aligned container
    /// draws at that side of the column — the caption too — and its row is
    /// exactly as tall as the measurer says and as the same picture without
    /// the container: five widths, both spacings, three zooms. Without the
    /// container it draws at the leading edge, as always. On a Retina and on
    /// a 1x display, whatever the machine has: SwiftUI rounds to the display's
    /// pixels, so a 97 pt picture may stand one 1x pixel off its edge.
    @MainActor
    func testAnAlignedPictureDrawsAtItsSideAndIsMeasuredAsDrawn() throws {
        let pixels = CGSize(width: 160, height: 60)
        let folder = try pictureFolder(pixels: pixels)
        let document = folder.appendingPathComponent("doc.md")
        ImageLoader.retainCachedEntriesForTesting(true)
        defer { ImageLoader.retainCachedEntriesForTesting(false) }
        _ = try XCTUnwrap(ImageLoader.loadSync(raw: "pic.png", source: .file(folder.appendingPathComponent("pic.png")),
                                               maxPixel: ImageLoader.displayMaxPixel))
        let picture = "![a caption under it](pic.png)"
        var checked = 0
        for (wrapper, alignment) in [("", MarkdownBlock.Alignment.natural), ("center", .center), ("right", .right)] {
            let markdown = wrapper.isEmpty ? picture : "<div align=\"\(wrapper)\">\n\n\(picture)\n\n</div>"
            for spacing in [BodySpacing.comfortable, .compact] {
                let theme = MarkdownTheme.cached(for: .light).withSpacing(spacing)
                let blocks = MarkdownBlockParser(theme: theme).parse(markdown)
                let block = try XCTUnwrap(blocks.first)
                XCTAssertEqual(block.drawnAlignment, alignment)
                let looks: [(display: CGFloat, zoom: CGFloat)] = [(2, 1), (2, 1.5), (2, 2), (1, 1), (1, 1.5), (1, 2)]
                for (display, scale) in looks {
                    let pixel = 1 / display
                    for width in [CGFloat(97), 180, 320, 520, 800] {
                        let label = "\(alignment) \(spacing) ×\(scale) @\(Int(width)) on \(Int(display))x"
                        let measured = BlockHeightMeasurer.measure(blocks: blocks, theme: theme, fontScale: scale,
                                                                   contentWidth: width,
                                                                   imageSizes: ["pic.png": pixels], math: nil)
                        let drawn = try ink(of: imageRow(block, theme: theme, scale: scale, width: width,
                                                         documentURL: document).environment(\.displayScale, display), width: width)
                        XCTAssertEqual(measured.table.heights[0], drawn.height, accuracy: 0.5, label)
                        let shown = BlockLayout.ImageBlock.pictureSize(imageSize: pixels, htmlWidth: nil,
                                                                       fontScale: scale, contentWidth: width)
                        let span = try XCTUnwrap(drawn.picture, label)
                        XCTAssertEqual(span.upperBound - span.lowerBound, shown.width, accuracy: 1, label)
                        let caption = try XCTUnwrap(drawn.other, "\(label): the caption")
                        switch alignment {
                        case .natural:
                            XCTAssertEqual(span.lowerBound, 0, accuracy: pixel, label)
                            XCTAssertLessThan(caption.lowerBound, 2, label)
                        case .center:
                            XCTAssertEqual((span.lowerBound + span.upperBound) / 2, width / 2, accuracy: pixel, label)
                            XCTAssertEqual((caption.lowerBound + caption.upperBound) / 2, width / 2, accuracy: 2, label)
                        case .right:
                            XCTAssertEqual(span.upperBound, width, accuracy: pixel, label)
                            XCTAssertGreaterThan(caption.upperBound, width - 2, label)
                        }
                        checked += 1
                    }
                }
            }
        }
        XCTAssertEqual(checked, 180)
    }

    /// A picture that cannot be shown draws its placeholder where the
    /// picture would be: centred, at the right edge, or at the leading edge.
    @MainActor
    func testAPictureThatCannotLoadShowsItsPlaceholderAtItsSide() throws {
        let folder = try pictureFolder(pixels: CGSize(width: 4, height: 4))
        let document = folder.appendingPathComponent("doc.md")
        var ended = 0
        PictureView.loadDidEndForTesting = { url, cancelled, _, _ in if url == "gone.png", !cancelled { ended += 1 } }
        defer { PictureView.loadDidEndForTesting = nil }
        let theme = MarkdownTheme.cached(for: .light)
        let width: CGFloat = 520
        for (wrapper, alignment) in [("", MarkdownBlock.Alignment.natural), ("center", .center), ("right", .right)] {
            let markdown = wrapper.isEmpty ? "![](gone.png)" : "<div align=\"\(wrapper)\">\n\n![](gone.png)\n\n</div>"
            let block = try XCTUnwrap(MarkdownBlockParser(theme: theme).parse(markdown).first)
            let view = try imageRow(block, theme: theme, scale: 1, width: width, documentURL: document)
            let (window, host) = Self.hosted(view, width: width)
            defer { window.contentView = nil; window.close() }
            let before = ended
            // An upper bound only (constraint 28): the load's answer ends it.
            let deadline = Date(timeIntervalSinceNow: 15)
            while ended == before, Date() < deadline {
                autoreleasepool { RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.005)) }
            }
            XCTAssertGreaterThan(ended, before, "\(alignment): the load answered")
            // The state it set reaches the view in the next turn.
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05))
            let drawn = try ink(of: host, width: width)
            let chip = try XCTUnwrap(drawn.other, "\(alignment): the placeholder draws")
            XCTAssertLessThan(chip.upperBound - chip.lowerBound, width / 2, "\(alignment): a chip, not the column")
            switch alignment {
            case .natural: XCTAssertEqual(chip.lowerBound, 0, accuracy: 1)
            case .center: XCTAssertEqual((chip.lowerBound + chip.upperBound) / 2, width / 2, accuracy: 1)
            case .right: XCTAssertEqual(chip.upperBound, width, accuracy: 1)
            }
        }
    }

    /// A heading in a centred or right-aligned container wraps exactly as
    /// the same heading without it (the title keeps its width,
    /// `Heading.titleInsets`), so the measurer's row — which never reads the
    /// alignment — is the drawn row; every line of its title is centred on
    /// the COLUMN's middle or ends at the column's edge: five widths, both
    /// spacings, three zooms, a wrapped title included. Its copy button
    /// (and a folded section's hint) sits right after the title's last drawn
    /// character when centred (O17) — one line or wrapped — and in the
    /// gutter after the column when right-aligned; always inside the row's
    /// padding and covered by the hover; natural, right after the title's
    /// widest line as always.
    func testAnAlignedHeadingWrapsAsANaturalOneAndLinesUpOnTheColumn() throws {
        typealias Metrics = BlockLayout.Heading
        let title = "A heading long enough to wrap at the narrower widths under test, twice at the narrowest"
        var wrapped = 0, checked = 0
        for spacing in [BodySpacing.comfortable, .compact] {
            let theme = MarkdownTheme.cached(for: .light).withSpacing(spacing)
            for scale in [CGFloat(1), 1.5, 2] {
                let renderer = MarkdownRenderer(theme: theme, fontScale: scale)
                let attributed = renderer.renderHeading(title, level: 2, row: nil)
                for width in [CGFloat(260), 400, 520, 720, 1000] {
                    let natural = BlockHeightMeasurer.measure(blocks: parse("## \(title)"), theme: theme,
                                                              fontScale: scale, contentWidth: width, math: Self.mathStub)
                    let wrap = Metrics.titleWrapWidth(rowWidth: width)
                    let naturalString = try XCTUnwrap(natural.converted.values.first)
                    let naturalLines = try laidOut(naturalString, width: wrap)
                    for (tag, alignment) in [("center", MarkdownBlock.Alignment.center), ("right", .right)] {
                        let label = "\(tag) \(spacing) ×\(scale) @\(Int(width))"
                        let blocks = MarkdownBlockParser(theme: theme).parse("<div align=\"\(tag)\">\n\n## \(title)\n\n</div>")
                        XCTAssertEqual(blocks.first?.drawnAlignment, alignment, label)
                        let measured = BlockHeightMeasurer.measure(blocks: blocks, theme: theme, fontScale: scale,
                                                                   contentWidth: width, math: Self.mathStub)
                        XCTAssertEqual(measured.table.heights.first, natural.table.heights.first, label)
                        // The title the view draws: the aligned string, at the
                        // title's width wherever its insets put it.
                        let insets = Metrics.titleInsets(alignment: alignment)
                        XCTAssertEqual(insets.leading + insets.trailing, Metrics.copyButtonReservedWidth, label)
                        let string = BlockTextConverter.headingTitle(MarkdownRenderer.aligned(attributed, alignment),
                                                                     level: 2, renderer: renderer, math: Self.mathStub)
                        let (view, height) = try laidOut(string, width: wrap)
                        XCTAssertEqual(height, naturalLines.height, label)
                        let layoutManager = try XCTUnwrap(view.layoutManager)
                        let container = try XCTUnwrap(view.textContainer)
                        let text = string.string as NSString
                        var lines = 0
                        var lastInk = CGRect.zero
                        var firstTop: CGFloat?, lastTop: CGFloat = 0
                        layoutManager.enumerateLineFragments(forGlyphRange: layoutManager.glyphRange(for: container)) {
                            fragment, _, _, glyphs, _ in
                            if firstTop == nil { firstTop = fragment.minY }
                            lastTop = fragment.minY
                            var characters = layoutManager.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
                            while characters.length > 0,
                                  CharacterSet.whitespacesAndNewlines.contains(
                                    UnicodeScalar(text.character(at: NSMaxRange(characters) - 1)) ?? " ") {
                                characters.length -= 1
                            }
                            let ink = layoutManager.boundingRect(
                                forGlyphRange: layoutManager.glyphRange(forCharacterRange: characters, actualCharacterRange: nil),
                                in: container)
                            if alignment == .center {
                                XCTAssertEqual(insets.leading + ink.midX, width / 2, accuracy: 1, label)
                            } else {
                                XCTAssertEqual(insets.leading + ink.maxX, width, accuracy: 1, label)
                            }
                            lastInk = ink
                            lines += 1
                        }
                        if lines > 1 { wrapped += 1 }
                        // The controls, from the lines the view reads (the
                        // natural string at the title's width): centred,
                        // right after the last drawn character; right-aligned,
                        // in the gutter after the column. Inside the row's
                        // padding; the hover reaches over them.
                        let titleLines = Metrics.titleLines(naturalString, wrapWidth: wrap)
                        let button = Metrics.copyButtonLeading(title: titleLines, rowWidth: width, alignment: alignment)
                        // On the line it follows: a centred title's last (as
                        // far below the first as the drawn lines are), the
                        // first otherwise.
                        let drop = Metrics.copyButtonDrop(title: titleLines, alignment: alignment)
                        if alignment == .center {
                            XCTAssertEqual(button, insets.leading + lastInk.maxX + Metrics.copyButtonSpacing,
                                           accuracy: 1, label)
                            XCTAssertEqual(drop, lastTop - (firstTop ?? 0), accuracy: 0.5, label)
                            if lines > 1 { XCTAssertGreaterThan(drop, 0, label) }
                        } else {
                            XCTAssertGreaterThanOrEqual(button, width + 1, label)
                            XCTAssertEqual(drop, 0, label)
                        }
                        XCTAssertLessThanOrEqual(button + Metrics.copyButtonWidth, width + BlockLayout.Document.contentHorizontalPadding, label)
                        XCTAssertGreaterThanOrEqual(width + Metrics.trailingControlReach(alignment: alignment),
                                                    button + Metrics.copyButtonWidth, label)
                        checked += 1
                    }
                    // A short centred title: its button right after it, well
                    // inside the column — never at the column's edge (O17).
                    let short = BlockTextConverter.headingTitle(renderer.renderHeading("Short", level: 2, row: nil),
                                                                level: 2, renderer: renderer, math: Self.mathStub)
                    let shortLines = Metrics.titleLines(short, wrapWidth: wrap)
                    let shortButton = Metrics.copyButtonLeading(title: shortLines, rowWidth: width, alignment: .center)
                    XCTAssertEqual(shortButton, width / 2 + shortLines.last / 2 + Metrics.copyButtonSpacing, accuracy: 0.5)
                    XCTAssertEqual(Metrics.copyButtonDrop(title: shortLines, alignment: .center), 0)
                    XCTAssertLessThan(shortButton + Metrics.copyButtonWidth, width - Metrics.copyButtonReservedWidth)
                    // A last line as wide as the title: the button's furthest
                    // place, exactly the hover's reach past the column, inside
                    // the row's padding.
                    let fullButton = Metrics.copyButtonLeading(title: .init(widest: wrap, last: wrap, lastBaselineDrop: 0), rowWidth: width,
                                                               alignment: .center)
                    XCTAssertEqual(fullButton + Metrics.copyButtonWidth,
                                   width + Metrics.trailingControlReach(alignment: .center), accuracy: 0.01)
                    XCTAssertLessThanOrEqual(fullButton + Metrics.copyButtonWidth,
                                             width + BlockLayout.Document.contentHorizontalPadding)
                    XCTAssertEqual(Metrics.copyButtonLeading(title: Metrics.titleLines(naturalString, wrapWidth: wrap), rowWidth: width,
                                                             alignment: .natural),
                                   Metrics.copyButtonLeading(titleUsedWidth: Metrics.titleUsedWidth(naturalString, wrapWidth: wrap),
                                                             rowWidth: width))
                    XCTAssertEqual(Metrics.trailingControlReach(alignment: .natural), 0)
                    XCTAssertEqual(Metrics.copyButtonDrop(title: Metrics.titleLines(naturalString, wrapWidth: wrap),
                                                          alignment: .natural), 0)
                    XCTAssertTrue(Metrics.titleInsets(alignment: .natural) == (0, Metrics.copyButtonReservedWidth))
                }
            }
        }
        XCTAssertEqual(checked, 60)
        XCTAssertGreaterThanOrEqual(wrapped, 12, "the narrow widths wrap the title")
    }
}

// MARK: - After the review (F1-F5, N1-N5, C1)

/// The review's documents as pins by ROLE: kinds, the characters drawn,
/// stamps, containers, Contents — never fonts or colours.
extension HTMLLayoutTests {

    // MARK: F1 (ordered, K30): a layout-led line holding details opens it

    /// A line led by a layout tag that holds `<details>` / `<summary>` opens
    /// the container as a `<details>` line does, inside the layout tag's
    /// alignment (K30): the caption of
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

// MARK: - After the second review (M1-M4)

extension HTMLLayoutTests {

    // MARK: M1: a Markdown picture line inside an `<a href>`

    /// A line of Markdown pictures between an `<a href>` line and its
    /// `</a>` keeps the two the wrapper lines they were at the base and in
    /// 1.17 (no row, no raw tag): a reference picture is read with the
    /// document's definitions, wherever they stand, and a text line beside
    /// the picture line makes the wrappers no text. An undefined reference
    /// is the text it was, without the link.
    func testAMarkdownPictureLineInsideALinkKeepsItsWrapperLines() throws {
        let cases: [(String, [String], [String])] = [
            ("<a href=\"u\">\n![m][r]\n</a>\n\n[r]: a.png", ["image"], ["a.png→-"]),
            ("<a href=\"u\">\n![m]\n</a>\n\n[m]: a.png", ["image"], ["a.png→-"]),
            ("<a href=\"u\">\n![m](a.png)\ntext\n</a>", ["image", "text \"text\""], ["a.png→-"]),
            ("<a href=\"u\">\n![m][r]\ntext\n</a>\n\n[r]: a.png", ["image", "text \"text\""], ["a.png→-"]),
            ("- x\n  <a href=\"u\">\n  ![m][r]\n  </a>\n\n[r]: a.png", ["text \"• x\"", "image @indent"], ["a.png→-"]),
            ("<a href=\"u\">\n![m][r]\n</a>", ["text \"![m][r]\""], []),
        ]
        for (markdown, roles, urls) in cases {
            XCTAssertEqual(drawn(markdown), roles, markdown)
            XCTAssertEqual(pictures(markdown), urls, markdown)
        }
        guard case .text(let text)? = parse("<a href=\"u\">\n![m][r]\n</a>").first?.content else {
            return XCTFail("no text")
        }
        XCTAssertEqual(text.runs.compactMap(\.link), [], "an undefined picture carries no link")
        // The shape alone decides, whatever the document defines.
        for line in ["![m][r]", "![m]", "![m][]", "![m][r] ![n](b.png)", "[![m](a.png)](v)"] {
            XCTAssertTrue(InlineSyntaxScanner.isPictureShapedLine(line[...]), line)
        }
        for line in ["![m][r] tail", "text", "![m][ ]", "![]"] {
            XCTAssertFalse(InlineSyntaxScanner.isPictureShapedLine(line[...]), line)
        }
    }

    // MARK: M2: the rest of a comment's last line is never lost

    /// What follows a comment's `-->` on its line is read by the container
    /// line reader only when that reader takes it; a rest it refuses — a
    /// pair with text after it (N1), `<hr>` with text after it — is the
    /// comment's text, drawn as at the base, on the page, under an item,
    /// after text and in a `<details>` body.
    func testTheRestOfACommentsLineIsNeverLost() {
        let cases: [(String, [String])] = [
            ("<!-- c --> <p align=\"center\">x</p> tail", ["text \"x tail\""]),
            ("<!--\n--> <center>x</center> more text", ["text \"x more text\""]),
            ("<!--\n--> <div align=\"right\">**bold**</div> and words", ["text \"bold and words\""]),
            ("<!--\n--> <p align=\"center\"><img src=\"a.png\"></p> tail", ["text \"<img src=\"a.png\"> tail\""]),
            ("- a\n  <!--\n  --> <p align=\"center\">x</p> tail", ["text \"• a\"", "text \"    x tail\""]),
            ("text\n<!--\n--> <p align=\"center\">x</p> tail", ["text \"text\"", "text \"x tail\""]),
            ("<!--\n--> <hr> tail", ["text \"<hr> tail\""]),
        ]
        for (markdown, expected) in cases {
            XCTAssertEqual(stamped(markdown), expected, markdown)
        }
        let details = drawn("<details> <!-- x\n--> <p align=\"center\">x</p> tail\n\nbody\n</details>")
        XCTAssertEqual(details.dropFirst(), ["text \"x tail\" @container", "text \"body\" @container"])
        // The container line reader and the comment reader give one answer.
        for rest in ["<p align=\"center\">x</p> tail", "<hr> tail", "<hr>x"] {
            XCTAssertFalse(HTMLBlockSyntax.readsAsContainerLine(rest[...]), rest)
        }
        // (A lone `<center>` is the image path's wrapper line, no container line.)
        for rest in ["<p align=\"center\">x</p>", "<hr>", "<details>", "<div align=\"center\">x", "<center>x"] {
            XCTAssertTrue(HTMLBlockSyntax.readsAsContainerLine(rest[...]), rest)
        }
    }

    /// Every word a comment's tail holds outside its tags is drawn, for a
    /// grid of comments × container-line tails × places and for the review's
    /// two random documents (a table row's text after a comment); the words
    /// are the source's outside complete comments and tags, every one of
    /// which the base draws.
    func testEveryWordAfterACommentIsDrawn() {
        let comments = ["<!-- c --> ", "<!--\n--> ", "<!-- a --> <!-- b --> ", "<!-- a\nb --> "]
        let tails = ["<p align=\"center\">x</p> tail", "<center>x</center> more text",
                     "<div align=\"right\">**bold**</div> and words", "<p align=\"center\"><img src=\"a.png\"></p> tail",
                     "<hr> tail", "<p align=\"center\">x</p>", "<div align=\"center\">x", "<hr>", "<details> tail",
                     "<p align=\"center\">x</p> <b>y</b>"]
        let places = [("", ""), ("- a\n", "  "), ("text\n", ""), ("1. a\n", "   "), ("<details>\n\n", "")]
        var documents: [String] = []
        for comment in comments {
            for tail in tails {
                for (above, indent) in places {
                    documents.append(above + indent + (comment + tail).replacingOccurrences(of: "\n", with: "\n" + indent)
                                     + "\n\nend")
                }
            }
        }
        for markdown in documents {
            let missing = Self.contentWords(of: markdown).subtracting(drawnWords(markdown))
            XCTAssertTrue(missing.isEmpty, "\(missing) not drawn: \(markdown)")
        }
        XCTAssertEqual(documents.count, 200)
        // g206#897 and g209#3852: a table row after a comment (its formula
        // keeps its source as characters).
        let rows = [
            ("        <hr>\n    </hr>\n    <span>\n    \n\n- <a href=\"file:///etc/passwd\">\n</CENTER>\n<!--\n\n"
             + "<div align=center>$x^2$ formula</div>\n\n<p align=center>\n\n\n| h | g |\n|---|---|\n"
             + "| <!-- <p align=\"center\"> -->  <p align=\"center\" class=\"a\">  <p align=\"center\"><!-- c --> "
             + "<!-- <p align=\"center\"> --> <br><p align=\"center\"> <div align=center>$x^2$ formula</div> | z |",
             ["x", "2", "formula", "z"]),
            ("> <span>\n>\n> <!-- a\n>\n> <pre>\n> [^1]: note\n| h | g |\n|---|---|\n| <p align=\"center\"><!-- c -->  "
             + "\t<div align=\"center\"> <div align=center>$x^2$ formula</div>  [](x) | z |\n\n1. </p></div>\n\n"
             + "   </div><div align=\"right\">\n   > quote\n\n\n<img src=\"c.png\"\nalt=\"C\">\n<sup></sup>\n"
             + "<center>**c**\n\nend", ["x", "2", "formula", "z", "1", "quote", "c", "end"]),
        ]
        for (markdown, words) in rows {
            XCTAssertEqual(Set(words).subtracting(drawnWords(markdown)), [], markdown)
        }
    }

    /// The characters each block of `markdown` draws: a text row's, a
    /// quote's or an alert's body, a table's cells, a heading's title.
    private func drawnTexts(_ markdown: String) -> [String] {
        let renderer = renderer
        return parse(markdown).flatMap { block -> [String] in
            switch block.content {
            case .text(let text): return [String(text.characters)]
            case .blockquote(let body, _): return [String(renderer.renderQuotedBody(body).characters)]
            case .alert(_, let body): return [String(renderer.renderQuotedBody(body).characters)]
            case .table(let headers, let rows, _, _):
                return (headers + rows.flatMap { $0 }).map { String(renderer.renderInline($0).characters) }
            case .heading(_, let title, _): return [title]
            default: return []
            }
        }
    }

    private func drawnWords(_ markdown: String) -> Set<String> {
        Set(drawnTexts(markdown).flatMap { Self.words(in: $0) })
    }

    /// The words of `markdown` outside complete comments and tags.
    private static func contentWords(of markdown: String) -> Set<String> {
        var text = markdown
        for pattern in ["<!--[\\s\\S]*?-->", "</?[A-Za-z][^>]*>"] {
            text = text.replacingOccurrences(of: pattern, with: " ", options: .regularExpression)
        }
        return Set(words(in: text))
    }

    private static func words(in text: String) -> [String] {
        text.split { !($0.isASCII && ($0.isLetter || $0.isNumber)) }.map(String.init)
    }

    // MARK: M3: a layout line an item owns keeps the items below

    /// A layout line an item owns whose only tail is a comment ends no
    /// paragraph (F3), and the items after it stay items, counted from the
    /// list's start, as at the base and in 1.17 — for every first container
    /// line, layout tag, tail and item kind of the review's trigger grid.
    func testALayoutLineAnItemOwnsKeepsTheItemsBelow() throws {
        XCTAssertEqual(drawn("1. a\n   </div>\n   Term\n   <p align=\"center\"><!-- c -->\n5. y\n7. z"),
                       ["text \"1. a\"", "text \"    Term\"", "text \"2. y\n3. z\""])
        // A layout line WITH text under an item's own text opens a plain
        // paragraph, as before: the outer item after it leaves it (random
        // corpus g215#4120, g216#5585, g211#8986).
        XCTAssertEqual(drawn("1. x\n   1. </center>\n      <center>**c**\n      <p align=\"center\">Hello</p>\n2. y"),
                       ["text \"1. x\n    1. </center>\"", "text \"        <center>c Hello\"", "text \"2. y\""])
        XCTAssertEqual(drawn("1. x\n   1. ---\n      <div align=center>$x^2$ formula</div>\n      <hr>text\n2. y").last,
                       "text \"2. y\"")
        let items = try NSRegularExpression(pattern: "(?:[0-9]+\\.|•) [yz]")
        var checked = 0
        for first in ["</div>", "</p>", "<div>", "</center>"] {
            for layout in ["<p align=\"center\">", "<div align=\"center\">", "<center>", "<div>"] {
                for tail in ["<!-- c -->", "", " x"] {
                    for (list, expected) in [("5. y\n7. z", ["2. y", "3. z"]), ("- y\n- z", ["• y", "• z"]),
                                             ("\n5. y\n7. z", ["2. y", "3. z"])] {
                        let markdown = "1. a\n   \(first)\n   Term\n   \(layout)\(tail)\n\(list)"
                        let text = drawnTexts(markdown).joined(separator: "\n") as NSString
                        let found = items.matches(in: text as String, range: NSRange(location: 0, length: text.length))
                            .map { text.substring(with: $0.range) }
                        XCTAssertEqual(found, expected, markdown)
                        checked += 1
                    }
                }
            }
        }
        XCTAssertEqual(checked, 144)
    }

    // MARK: M4: counted work

    /// A raw-text block's closer is looked for once per line per reader
    /// (the definitions pre-pass's nesting and the block loop's), one pass
    /// over its bytes: never a second scan of a line (an unclosed
    /// `<script>` read twice as slowly as in 1.17 with a case-insensitive
    /// Foundation search there). Found in any ASCII case, only as
    /// `</name>`.
    func testARawTextCloserIsOneScanPerLine() {
        let line = "var x = 1; <div align=\"center\"> if (a < b) {}"
        for count in [100, 800] {
            let markdown = "<script>\n" + String(repeating: line + "\n", count: count)
            let before = MarkdownBlockParser.rawTextCloserBytesForTesting.count
            _ = parse(markdown)
            let bytes = MarkdownBlockParser.rawTextCloserBytesForTesting.count - before
            // Every line is scanned (by `holdsClosingTag`, never a
            // Foundation search), by each reader once.
            XCTAssertGreaterThanOrEqual(bytes, count * line.utf8.count, "\(count) lines")
            XCTAssertLessThanOrEqual(bytes, 2 * count * line.utf8.count + 64, "\(count) lines")
        }
        XCTAssertTrue(MarkdownBlockParser.closesRawText("x </SCRIPT> y", tag: "script"))
        XCTAssertTrue(MarkdownBlockParser.closesRawText("</Pre>", tag: "pre"))
        XCTAssertFalse(MarkdownBlockParser.closesRawText("</script >", tag: "script"))
        XCTAssertFalse(MarkdownBlockParser.closesRawText("</scripts>", tag: "script"))
        XCTAssertFalse(MarkdownBlockParser.closesRawText("</scrip", tag: "script"))
        XCTAssertFalse(MarkdownBlockParser.closesRawText("<script>", tag: "script"))
    }

    /// A Setext title is rendered to learn whether it draws nothing only
    /// when nothing simpler answers: never for a title with a letter
    /// outside its tags, once per parse for a title met again (the
    /// definitions pre-pass and the block loop ask alike).
    func testASetextTitleIsRenderedOnlyWhenNothingSimplerAnswers() {
        func renders(_ markdown: String) -> Int {
            let before = MarkdownBlockParser.setextTitleRendersForTesting.count
            _ = parse(markdown)
            return MarkdownBlockParser.setextTitleRendersForTesting.count - before
        }
        XCTAssertEqual(renders(String(repeating: "<b></b>\n===\n\n", count: 200)), 1)
        XCTAssertEqual(renders((0..<40).map { "<b>" + String(repeating: " ", count: $0) + "</b>\n===\n\n" }.joined()), 40)
        XCTAssertEqual(renders((0..<200).map { "<b>Title \($0)</b>\n===\n\n" }.joined()), 0)
        XCTAssertEqual(renders("<a title=\"x>y\">t</a>\n---\n\n<!-- a > b -->c\n==="), 0)
        XCTAssertEqual(drawn(String(repeating: "<b></b>\n===\n\n", count: 3)),
                       ["text \"===\"", "text \"===\"", "text \"===\""])
    }

    /// The pre-check never says "draws" of a title that draws nothing:
    /// every title of up to three pieces over fragments that hide, show or
    /// half-open (tags, comments, quotes, entities, brackets, escapes).
    func testTheSetextPreCheckNeverPassesATitleThatDrawsNothing() {
        let pieces = ["<b>", "</b>", "<!-- c -->", "<!--", "-->", "x", " ", "*", "\"", "'", ">", "<",
                      "<a title=\"x>y\">", "</a>", "&#32;", "[", "](u)", "\\", "<span>", "</span>", "1", "<br>"]
        var titles = pieces
        for first in pieces { for second in pieces { titles.append(first + second) } }
        for pair in titles.suffix(pieces.count * pieces.count) { for last in pieces { titles.append(pair + last) } }
        var passed = 0
        for title in titles where MarkdownBlockParser.setextTitleSurelyDraws(title) {
            passed += 1
            XCTAssertFalse(MarkdownRenderer.drawsNothing(renderer.renderInline(title)), "\u{201C}\(title)\u{201D}")
        }
        XCTAssertGreaterThan(passed, 1_000)
    }
}

// MARK: - HTML headings (#68 T4)

/// A page's `<h1>` … `<h6>` is the heading block its Markdown twin is
/// (`MarkdownBlockParser.htmlHeading`): level, title as inline source, the
/// opener's line, its own `align` (else the container's), its leading
/// pictures drawn above it — and so in Contents, folds, section copy and
/// anchors. Where it is not (in an item, a quote, a cell, a footnote, code;
/// never closed, a line holding more than it) it draws as before. Pins by
/// ROLE: kinds, levels, titles, stamps, source lines.
extension HTMLLayoutTests {

    /// Each block as kind, title or text, stamp and source line.
    private func headingRoles(_ markdown: String) -> [String] {
        let roles = drawn(markdown)
        return zip(parse(markdown), roles).map { block, role in
            let stamp: String
            switch block.drawnAlignment {
            case .natural: stamp = ""
            case .center: stamp = " al=C"
            case .right: stamp = " al=R"
            }
            if case .image(let url, _, let width, _) = block.content {
                return "image \(url)\(width.map { " w=\($0)" } ?? "")\(stamp) @\(block.sourceLine)"
            }
            return "\(role)\(stamp) @\(block.sourceLine)"
        }
    }

    /// The design's shapes: one-line `<h1>` … `<h6>`, aligned three ways,
    /// in a centred `<div>`, over three lines, the README header with its
    /// logo, inline markup, an `id`, upper case, indentation, after text,
    /// over `===`, around a list, in a `<details>` body.
    func testAPageLevelHTMLHeadingIsAHeadingBlock() {
        XCTAssertEqual(headingRoles("<h1>Title</h1>\n\ntext"), ["h1 Title @0", "text \"text\" @2"])
        XCTAssertEqual(headingRoles("<h2>Two</h2>\n<h3>Three</h3>\n<h4>Four</h4>\n<h5>Five</h5>\n<h6>Six</h6>"),
                       ["h2 Two @0", "h3 Three @1", "h4 Four @2", "h5 Five @3", "h6 Six @4"])
        XCTAssertEqual(headingRoles("<h1 align=\"center\">Centre</h1>\n\n<h2 align=\"right\">Right</h2>\n\n<h3 align=\"left\">Left</h3>"),
                       ["h1 Centre al=C @0", "h2 Right al=R @2", "h3 Left @4"])
        // The container's alignment; its own `left` overrides it.
        XCTAssertEqual(headingRoles("<div align=\"center\">\n<h1>In div</h1>\n<h2 align=\"left\">Left</h2>\n<p>para</p>\n</div>"),
                       ["h1 In div al=C @1", "h2 Left @2", "text \"para\" @3"])
        XCTAssertEqual(headingRoles("<h1>\nThree line\n</h1>"), ["h1 Three line @0"])
        XCTAssertEqual(headingRoles("<h1 align=\"center\">\n  <img src=\"logo.png\" width=\"120\"><br>\n  Name\n</h1>\n\nAfter"),
                       ["image logo.png w=points(120.0) al=C @0", "h1 Name al=C @0", "text \"After\" @5"])
        XCTAssertEqual(headingRoles("<h1 align=\"center\"><a href=\"https://e.com\"><img src=\"logo.png\"></a><br>Name</h1>"),
                       ["image logo.png al=C @0", "h1 Name al=C @0"])
        XCTAssertEqual(headingRoles("<h1 align=\"center\">\n  <img src=\"logo.png\">\n</h1>"), ["image logo.png al=C @0"])
        XCTAssertEqual(headingRoles("<h2>A <b>bold</b> <code>x</code> &amp; <a href=\"v\">a</a></h2>"),
                       ["h2 A <b>bold</b> <code>x</code> &amp; <a href=\"v\">a</a> @0"])
        XCTAssertEqual(headingRoles("<h2 id=\"own\">Own id</h2>"), ["h2 Own id @0"])
        XCTAssertEqual(headingRoles("<H2>Upper</H2>\n\n   <h3>Indented</h3>"), ["h2 Upper @0", "h3 Indented @2"])
        XCTAssertEqual(headingRoles("text\n<h2>After text</h2>"), ["text \"text\" @0", "h2 After text @1"])
        // The lines after the closer are the HTML block's: no Setext
        // underline, no indented code.
        XCTAssertEqual(headingRoles("<h2>Title</h2>\n==="), ["h2 Title @0", "text \"===\" @1"])
        XCTAssertEqual(headingRoles("<h2>Title</h2>\n    not code\n\nafter"),
                       ["h2 Title @0", "text \"not code\" @1", "text \"after\" @3"])
        XCTAssertEqual(headingRoles("<h2>x</h2>\n- a\n<h2>y</h2>"), ["h2 x @0", "text \"• a\" @1", "h2 y @2"])
        XCTAssertEqual(headingRoles("<details>\n<summary>S</summary>\n\n<h2>In details</h2>\n\n</details>").last,
                       "h2 In details @container @3")
    }

    /// Where an HTML heading is no page heading, it draws as before: in an
    /// item, a quote, an alert, a table cell, a footnote, a fence, indented
    /// code and `<pre>`; never closed, closed past the reach or after a
    /// blank line, a container line or a definition; a line holding more
    /// than it; another heading's tag inside it; empty or drawing nothing;
    /// not `<h1>`…`<h6>`.
    func testAnHTMLHeadingThatIsNoPageHeadingDrawsAsBefore() {
        let unchanged: [(String, [String])] = [
            ("- item\n  <h2>In item</h2>", ["text \"• item\"", "text \"    In item\""]),
            ("> <h2>In quote</h2>", ["quote1 \"In quote\""]),
            ("| a |\n|---|\n| <h2>cell</h2> |", ["table [a]|[cell]"]),
            ("```\n<h2>fenced</h2>\n```", ["codeBlock"]),
            ("    <h2>code</h2>", ["codeBlock"]),
            ("<pre>\n<h2>pre</h2>\n</pre>", ["text \"<pre> pre </pre>\""]),
            ("<h2>Never closed\n\nmore", ["text \"<h2>Never closed\"", "text \"more\""]),
            ("<h2>\na\n\n</h2>", ["text \"<h2> a\"", "text \"</h2>\""]),
            ("<h2>\n" + String(repeating: "x\n", count: MarkdownBlockParser.htmlHeadingReach) + "</h2>",
             ["text \"" + Array(repeating: "x", count: MarkdownBlockParser.htmlHeadingReach).joined(separator: " ") + "\""]),
            ("<h2>One</h2><h3>Two</h3>", ["text \"OneTwo\""]),
            ("<h2>Title</h2> tail", ["text \"Title tail\""]),
            ("<h2></h2>\n\ntext", ["text \"text\""]),
            ("<h2 align=\"center\"><b></b></h2>\n\ntext", ["text \"text\""]),
            ("<h7>no</h7>", ["text \"<h7>no</h7>\""]),
            ("<header>no</header>", ["text \"<header>no</header>\""]),
            ("<h2 class=\"x\"\n  align=\"center\">Split tag</h2>", ["text \"Split tag\""]),
            ("<h2>a <!-- c --> b</h2>", ["text \"a b\""]),
            ("<div align=\"center\">\n<h1>Title\n</div>\n</h1>", ["text \"<h1>Title\"", "text \"</h1>\""]),
        ]
        for (markdown, expected) in unchanged {
            XCTAssertEqual(drawn(markdown), expected, markdown)
            XCTAssertFalse(parse(markdown).contains { if case .heading = $0.content { return true } else { return false } },
                           markdown)
        }
        // An opener whose content holds another heading is none; the
        // heading line inside it is one, as `<h6>B</h6>` alone is (a
        // browser draws both as headings; the stray tags show as an
        // unclosed `<h5>` does today).
        XCTAssertEqual(drawn("<h5>A\n<h6>B</h6>\n</h5>"), ["text \"<h5>A\"", "h6 B", "text \"</h5>\""])
        // A title that draws nothing is dropped; its picture stays.
        let pictureOnly = parse("<h2 align=\"center\"><img src=\"a.png\"><b></b></h2>")
        XCTAssertEqual(pictureOnly.count, 1)
        XCTAssertEqual(pictureOnly.first?.alignment, .center)
        if case .image? = pictureOnly.first?.content {} else { XCTFail("no picture: \(pictureOnly)") }
        // A definition below the opener ends it (the footnote's lazy line
        // takes the closer, as before).
        let defined = drawn("<h5>See[^1]\n[^1]: note\n</h5>")
        XCTAssertEqual(defined.first, "text \"See¹\"")
        XCTAssertEqual(defined.count, 2)
        let footnote = parse("x[^1]\n\n[^1]: <h2>fn</h2>")
        XCTAssertEqual(footnote.count, 2)
        XCTAssertTrue(footnote.allSatisfy { if case .text = $0.content { return true } else { return false } })
    }

    /// A page's HTML heading is a block as its Markdown twin is: what
    /// follows it reads alike (an underline is text, a definition stands,
    /// an ordered run starts afresh) — on one line or over three.
    func testWhatFollowsAnHTMLHeadingReadsAsAfterItsMarkdownTwin() {
        let after = [
            "\n===\n[docs]: https://example.com\n\nSee [docs]", "\n[docs]: https://example.com\n\nSee [docs]",
            "\n2. next\n\n1. item", "\n: def\n<!--\n\nAfter", "\nmore words\nand more", "\n- a\n- b", "\n---\nx",
            "\n| a |\n|---|\n| 1 |", "\n> quote", "\n```\ncode\n```",
        ]
        for rest in after {
            let twin = drawn("## T" + rest)
            XCTAssertEqual(drawn("<h2>T</h2>" + rest), twin, rest)
            XCTAssertEqual(drawn("<h2>\nT\n</h2>" + rest), twin, rest)
        }
    }

    /// Contents lists them with their levels and source lines, a fold hides
    /// what a Markdown heading's would, section copy copies their SOURCE
    /// lines, and their ids follow the slug rule (`#install` lands).
    func testHTMLHeadingsAreInContentsFoldsSectionCopyAndAnchors() throws {
        let markdown = """
        <h1 align="center">
          <img src="logo.png" width="120"><br>
          Name
        </h1>

        Intro

        <h2>Install</h2>

        Step

        ## Usage

        Use

        <h3>
        Deep Dive
        </h3>
        more
        """
        let blocks = parse(markdown)
        let entries = ToCEntry.entries(of: blocks)
        XCTAssertEqual(entries.map { "\($0.level) \($0.title) @\($0.sourceLine)" },
                       ["1 Name @0", "2 Install @7", "2 Usage @11", "3 Deep Dive @15"])
        let sections = SectionBounds.sections(of: blocks)
        XCTAssertEqual(sections.count, 4)
        func rows(_ entry: Int) -> [String] {
            let section = try? XCTUnwrap(sections.first { $0.blockId == entries[entry].id })
            return section.map { blocks[$0.body].map { headingRoles(from: $0) } } ?? []
        }
        XCTAssertEqual(rows(1), ["text Step"])
        XCTAssertEqual(rows(2), ["text Use", "heading Deep Dive", "text more"])
        XCTAssertEqual(SectionExtractor.extractSection(from: markdown, entry: entries[1], blocks: blocks),
                       "<h2>Install</h2>\n\nStep")
        XCTAssertEqual(SectionExtractor.extractSection(from: markdown, entry: entries[3], blocks: blocks),
                       "<h3>\nDeep Dive\n</h3>\nmore")
        // The h1's section is the document; its copy starts at its opener,
        // the picture's line included.
        XCTAssertEqual(SectionExtractor.extractSection(from: markdown, entry: entries[0], blocks: blocks), markdown)
        let headings = HeadingAnchors.headings(of: blocks, renderer: renderer)
        XCTAssertEqual(HeadingAnchors.ids(for: headings.map(\.text)), ["name", "install", "usage", "deep-dive"])
        XCTAssertEqual(HeadingAnchors.headingId(forFragment: "install", in: headings), entries[1].id)
        XCTAssertEqual(HeadingAnchors.headingId(forFragment: "deep-dive", in: headings), entries[3].id)
        // An `id` attribute is not read (DESIGN: no place stores it).
        XCTAssertNil(HeadingAnchors.headingId(forFragment: "own", in: HeadingAnchors.headings(
            of: parse("<h2 id=\"own\">Title</h2>"), renderer: renderer)))
    }

    private func headingRoles(from block: MarkdownBlock) -> String {
        switch block.content {
        case .heading(_, let title, _): return "heading \(title)"
        case .text(let text): return "text \(String(text.characters))"
        default: return String(String(describing: block.content).prefix { $0 != "(" })
        }
    }

    /// Both passes read an HTML heading's lines alike: every line is owned
    /// by the same item in both, a reference defined after it resolves,
    /// and footnotes are numbered by the first reference DRAWN — a
    /// heading's title counts where it stands, its tags and picture never.
    func testThePrePassAndTheBlockLoopAgreeOnHTMLHeadings() throws {
        let tail = "\n\n[docs]: https://example.com\nSee [docs]."
        let documents = [
            "<h1>Title</h1>\n- a", "- a\n<h2>x</h2>\n  b\n- c", "1. a\n<h2>\nx\n</h2>\n2. b",
            "<h1 align=\"center\">\n  <img src=\"logo.png\" width=\"120\"><br>\n  Name\n</h1>\n- a\n\n      code?",
            "<div align=\"center\">\n<h1>In div</h1>\n- a\n</div>", "- a\n  <h2>In item</h2>\n- b",
            "text\n<h2>After text</h2>\n    more\n- a", "<h2>Title</h2>\n===\n- a", "<h2>x</h2>\n- a\n<h2>y</h2>\n  - b",
            "<details>\n<summary>S</summary>\n\n<h2>In details</h2>\n- a\n\n</details>",
            "<h2>Never closed\n- a\n\n- b", "<h2>One</h2><h3>Two</h3>\n- a", "<h2>\n- not an item\n</h2>\n- a",
            "<pre>\n<h2>pre</h2>\n</pre>\n- a", "<h5>See[^1]\n[^1]: note\n<b>x</b>\n</h5>\n- a",
            "<h5>A\n<h6>B</h6>\n</h5>\n- a", "<div align=\"center\">\n<h1>Title\n</div>\n</h1>\n- a",
        ]
        for document in documents {
            let markdown = document + tail
            var blocks: [MarkdownBlock] = []
            let trace = MarkdownBlockParser.tracingNesting { blocks = parse(markdown) }
            XCTAssertEqual(trace.loop.count, trace.prePass.count, markdown)
            for line in trace.loop.keys.sorted() {
                XCTAssertEqual(trace.prePass[line], trace.loop[line], "line \(line) of \(markdown)")
            }
            let shown = blocks.lazy.compactMap { block -> String? in
                guard case .text(let text) = block.content else { return nil }
                return String(text.characters)
            }.last { !$0.hasPrefix("────") }
            XCTAssertEqual(shown, "See docs.", markdown)
        }
        // b is cited first, in the heading; a picture's alt cites nothing.
        let notes = parse("<h2>\n<img src=\"a.png\" alt=\"[^c]\"><br>\nSee[^b]\n</h2>\n\nText[^a]\n\n[^a]: A\n[^b]: B\n[^c]: C")
        guard case .text(let list)? = notes.last?.content else { return XCTFail("no footnote list") }
        XCTAssertEqual(String(list.characters).components(separatedBy: "\n").dropFirst().map { String($0.prefix(4)) },
                       ["1. B", "2. A"])
    }

    /// The measurer's row is the drawn row for an HTML heading at three
    /// alignments, both spacings and three widths: as tall as its Markdown
    /// twin, its title laid out at the title's width as the view draws it.
    func testAnHTMLHeadingIsMeasuredAsDrawn() throws {
        typealias Metrics = BlockLayout.Heading
        let title = "An HTML heading long enough to wrap at the narrowest width under test"
        var checked = 0
        for spacing in [BodySpacing.comfortable, .compact] {
            let theme = MarkdownTheme.cached(for: .light).withSpacing(spacing)
            let renderer = MarkdownRenderer(theme: theme)
            let attributed = renderer.renderHeading(title, level: 2, row: nil)
            for width in [CGFloat(260), 520, 1000] {
                let twin = BlockHeightMeasurer.measure(blocks: MarkdownBlockParser(theme: theme).parse("## \(title)"),
                                                       theme: theme, fontScale: 1, contentWidth: width, math: Self.mathStub)
                let wrap = Metrics.titleWrapWidth(rowWidth: width)
                let twinLines = try laidOut(try XCTUnwrap(twin.converted.values.first), width: wrap)
                for (tag, alignment) in [("left", MarkdownBlock.Alignment.natural), ("center", .center), ("right", .right)] {
                    let label = "\(tag) \(spacing) @\(Int(width))"
                    let blocks = MarkdownBlockParser(theme: theme).parse("<h2 align=\"\(tag)\">\(title)</h2>")
                    XCTAssertEqual(blocks.count, 1, label)
                    guard case .heading(2, title, 0)? = blocks.first?.content else { return XCTFail(label) }
                    XCTAssertEqual(blocks.first?.drawnAlignment, alignment, label)
                    let measured = BlockHeightMeasurer.measure(blocks: blocks, theme: theme, fontScale: 1,
                                                               contentWidth: width, math: Self.mathStub)
                    XCTAssertEqual(measured.table.heights.first, twin.table.heights.first, label)
                    let string = BlockTextConverter.headingTitle(MarkdownRenderer.aligned(attributed, alignment),
                                                                 level: 2, renderer: renderer, math: Self.mathStub)
                    XCTAssertEqual(try laidOut(string, width: wrap).height, twinLines.height, label)
                    checked += 1
                }
            }
        }
        XCTAssertEqual(checked, 18)
    }

    /// Only a line led by `<h` and a digit 1-6 is read past one byte test,
    /// and such a line reads at most `htmlHeadingReach` lines below it,
    /// ONCE for both passes (the block loop takes the pre-pass's reading) —
    /// counted work; a document of HTML headings costs linear time.
    func testOnlyLinesLedByAnHTMLHeadingTagAreRead() {
        func scans(_ markdown: String) -> Int {
            let before = MarkdownBlockParser.htmlHeadingScansForTesting.count
            _ = parse(markdown)
            return MarkdownBlockParser.htmlHeadingScansForTesting.count - before
        }
        let others = ["<hr>", "<header>x</header>", "<html>", "<h7>x</h7>", "<h>x", "## x", "text", "<p>x</p>",
                      "<div align=\"center\">", "- <h2>item</h2>", "    <h2>code</h2>", "> <h2>q</h2>"]
        XCTAssertEqual(scans(Array(repeating: others.joined(separator: "\n"), count: 50).joined(separator: "\n\n")), 0)
        // One line each for closed headings, read once for both passes.
        XCTAssertEqual(scans(Array(repeating: "<h2>x</h2>", count: 500).joined(separator: "\n")), 500)
        // Never closed: no line within reach ends with the closer, so each
        // opener costs its own line's reading and no look below it.
        let reach = MarkdownBlockParser.htmlHeadingReach
        XCTAssertEqual(scans(Array(repeating: "<h2>x", count: 500).joined(separator: "\n")), 500)
        let unclosed = (0..<100).map { "<h2>open \($0)\n" + Array(repeating: "text", count: reach).joined(separator: "\n") }
        XCTAssertLessThanOrEqual(scans(unclosed.joined(separator: "\n")), 100 * (reach + 1))
        let cost = CostScaling.compare(small: 2_500, limit: 24) { n in
            let markdown = Array(repeating: "<h2>x</h2>", count: n).joined(separator: "\n")
            return { _ = self.parse(markdown) }
        }
        XCTAssertLessThanOrEqual(cost.ratio, 24, cost.description)
    }
}

// MARK: - Quoted openers and block syntax

extension HTMLLayoutTests {
    /// A quoted layout paragraph whose text, without the openers nothing
    /// closes, would be read as a rule or an item (a task box) keeps them,
    /// as 1.17 drew it: the page draws `<center>---` as the text "---",
    /// never a rule, and `<center>- [ ] x` as text, never a box. Text that
    /// stays text still loses them (`<center># Title`).
    func testAQuotedLayoutParagraphThatWouldReadAsABlockKeepsItsOpeners() {
        for quoted in ["> <center>---", "> <p>***", "> <div><center>* * *", "> <center>- a", "> <center>+ a",
                       "> <center>1. a", "> <center>2) a", "> <center>- [ ] task", "> <center>- a\n> b"] {
            let text = quoted.split(separator: "\n").map { $0.dropFirst(2) }.joined(separator: " ")
            XCTAssertEqual(drawn(quoted), ["quote1 \"\(text)\""], quoted.debugDescription)
        }
        XCTAssertEqual(drawn("> [!NOTE]\n> <center>---"), ["alert.note \"<center>---\""])
        XCTAssertEqual(drawn("> text\n> <center>---"), ["quote1 \"text\n \n<center>---\""])
        XCTAssertEqual(drawn("> <center># Title"), ["quote1 \"# Title\""])
        XCTAssertEqual(drawn("> <center>Hello\n> world\n> ---"), ["quote1 \"Hello world\n\(Self.ruleCharacters)\""])
    }

    /// A reference definition changes no reading of a quote's line read on
    /// into a paragraph left open (K12): `ReferenceLinks.inlined` writes the
    /// line back with its openers, which the body then drops as it does
    /// without a definition — never a heading or an item of its own.
    func testAReferenceDefinitionChangesNoQuotedReadOnLayoutLine() {
        for quoted in ["> <p>one\n> <p>## two [a]", "> <p>one\n> <center>- item [a]",
                       "> <p id=\"a\">one\n> <p id=\"b\">two [a]"] {
            let without = drawn(quoted)
            XCTAssertEqual(drawn(quoted + "\n\n[a]: http://u"),
                           without.map { $0.replacingOccurrences(of: "[a]", with: "a") }, quoted.debugDescription)
            XCTAssertEqual(without.count, 1, quoted.debugDescription)
            XCTAssertFalse(without[0].contains("<"), quoted.debugDescription)
        }
    }

    /// The paragraph right after the closer that ended a quoted layout
    /// paragraph (`> <p>a⏎> </p>⏎> b`) is that HTML block's text on the
    /// page, which no underline makes a heading: `---` is a rule, `===` text,
    /// as in the twin. An item's paragraph there keeps its heading.
    func testAnUnderlineAfterAQuotedLayoutClosersParagraphMakesNoHeading() {
        let rule = Self.ruleCharacters
        XCTAssertEqual(drawn("> <p>a\n> </p>\n> b\n> ---"), ["quote1 \"a\n \nb\n\(rule)\""])
        XCTAssertEqual(drawn("<p>a\n</p>\nb\n---"), ["text \"a\"", "text \"b\"", "text \"\(rule)\""])
        XCTAssertEqual(drawn("> <div>a\n> </div>\n> b\n> ==="), ["quote1 \"a\n \nb ===\""])
        XCTAssertEqual(drawn("<div>a\n</div>\nb\n==="), ["text \"a\"", "text \"b ===\""])
        XCTAssertEqual(drawn("> <p>a\n> </p>\n>\n> b\n> ---"), drawn("> a\n>\n> b\n> ---"))
    }

    /// A closer ABOVE a read-on line answers nothing for it: the last
    /// `<center>` has no closer below, so it is layout, not text.
    func testACloserAboveAQuotedReadOnLineKeepsNoOpener() {
        let text = drawn("> <div>a\n> <center>b\n> </center> x\n> <center>c").joined()
        XCTAssertFalse(text.contains("<center>c"), text)
        XCTAssertTrue(text.contains("c"), text)
    }

    /// Inside a code span that goes on from the line above, an opener is
    /// code and stays.
    func testAnOpenerInsideACodeSpanFromTheLineAboveStays() {
        let text = drawn("> <p>a `x  \n> <center>y` z").joined()
        XCTAssertTrue(text.contains("<center>y"), text)
    }
}
