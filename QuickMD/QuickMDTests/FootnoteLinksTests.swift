import XCTest
import SwiftUI
import AppKit

/// Footnote links (v1.17 T2d): a reference is a link to its note, every
/// listed note ends with one link back (↩) to the first reference, and both
/// land INSIDE their block. Numbers, characters and the reference's look are
/// the ones `FootnoteTests` pins; only the links and the ↩ are new.
final class FootnoteLinksTests: XCTestCase {

    private let theme = MarkdownTheme.cached(for: .light)

    /// A real document: a note cited twice, a note of two paragraphs, notes
    /// cited from a heading, a list item, a quote, an alert and a table
    /// cell, one cited only inside another note, and a `[^moon]` inside a
    /// code block that cites nothing.
    static let document = """
        # Notes on tides[^tide]

        Water rises twice a day[^moon] and the pull[^moon] is the moon's.

        ```text
        not a reference [^moon]
        ```

        - a list item with a note[^item]

        > A quote cites one[^quote].

        > [!NOTE]
        > An alert cites one[^alert].

        | Term | Meaning |
        |------|---------|
        | ebb  | falling water[^cell] |

        [^tide]: The heading's note.
        [^moon]: Cited twice.

            A second paragraph of the note.
        [^item]: From a list item.
        [^quote]: From a quote, and see[^inner].
        [^alert]: From an alert.
        [^cell]: From a table cell.
        [^inner]: Cited only inside another note.
        """

    /// The notes as copy and print read them (and as they read before 1.17).
    static let notes = [
        "1. The heading's note.",
        "2. Cited twice.", "A second paragraph of the note.",
        "3. From a list item.",
        "4. From a quote, and see\u{2077}.",
        "5. From an alert.",
        "6. From a table cell.",
        "7. Cited only inside another note.",
    ]

    private func parse(_ markdown: String = FootnoteLinksTests.document) -> [MarkdownBlock] {
        MarkdownBlockParser(theme: theme).parse(markdown)
    }

    /// The renderer the views draw headings, quotes, alerts and cells with
    /// (no definitions: those blocks carry the numbers, `ReferenceLinks`).
    private var viewRenderer: MarkdownRenderer { MarkdownRenderer(theme: theme) }

    private func list(_ blocks: [MarkdownBlock]) throws -> AttributedString {
        let block = try XCTUnwrap(blocks.last)
        XCTAssertTrue(block.isFootnoteList)
        guard case .text(let list) = block.content else { throw XCTSkip("no footnote list") }
        return list
    }

    /// Every drawn string of the document, as its view draws it, by block.
    private func drawn(_ blocks: [MarkdownBlock]) -> [(kind: String, text: AttributedString)] {
        blocks.flatMap { block -> [(kind: String, text: AttributedString)] in
            switch block.content {
            case .text(let text): return [(block.isFootnoteList ? "list" : "text", text)]
            case .heading(let level, let title, _): return [("heading", viewRenderer.renderHeader(title, level: level))]
            case .blockquote(let content, _): return [("quote", viewRenderer.renderQuotedBody(content))]
            case .alert(_, let content): return [("alert", viewRenderer.renderQuotedBody(content))]
            case .table(let headers, let rows, _, _):
                return (headers + rows.joined()).map { ("cell", viewRenderer.renderInline($0)) }
            default: return []
            }
        }
    }

    /// The references a string draws: (number, link) of each run the
    /// renderer marked as a footnote number.
    private func references(in text: AttributedString) -> [(number: Int, link: URL?)] {
        text.runs.compactMap { run in
            run[FootnoteNumberAttribute.self].map { ($0, run.link) }
        }
    }

    // MARK: - The reference

    /// Every reference the document draws links to its own note — in a
    /// paragraph (twice), a heading, a list item, a quote, an alert, a table
    /// cell and inside another note. Before: a superscript with no link (a
    /// click did nothing).
    func testEveryReferenceIsALinkToItsNote() throws {
        let blocks = parse()
        var found: [String: [Int]] = [:]
        for (kind, text) in drawn(blocks) {
            for reference in references(in: text) {
                XCTAssertEqual(reference.link, FootnoteLinks.noteURL(reference.number),
                               "\(kind): reference \(reference.number) links to its note")
                found[kind, default: []].append(reference.number)
            }
        }
        XCTAssertEqual(found["heading"], [1])
        XCTAssertEqual(found["text"], [2, 2, 3], "the paragraph cites 2 twice, the list item 3")
        XCTAssertEqual(found["quote"], [4])
        XCTAssertEqual(found["alert"], [5])
        XCTAssertEqual(found["cell"], [6])
        XCTAssertEqual(found["list"], [7], "note 4 cites note 7")
        guard case .codeBlock(let code, _) = blocks[2].content else { return XCTFail("the code block") }
        XCTAssertEqual(code, "not a reference [^moon]", "code cites nothing")
    }

    /// The text where a reference sits does not change: the same characters,
    /// the superscript at 11/14 of the body in bold, the link colour, no
    /// underline — on screen (the AppKit string the view lays out) and for
    /// print (the SwiftUI side). Only `.link` is new. Pins roles: the
    /// theme's link colour, a size and a trait.
    func testAReferenceLooksAsItDidBefore() throws {
        let blocks = parse("A tide[^t] rises.\n\n[^t]: Note.\n")
        guard case .text(let paragraph) = blocks[0].content else { return XCTFail("paragraph") }
        XCTAssertEqual(String(paragraph.characters), "A tide\u{00B9} rises.")
        let ns = try NSAttributedString(paragraph, including: \.appKit)
        let at = ("A tide" as NSString).length
        var range = NSRange()
        let attributes = ns.attributes(at: at, effectiveRange: &range)
        XCTAssertEqual(range, NSRange(location: at, length: 1), "the superscript alone")
        let font = try XCTUnwrap(attributes[.font] as? NSFont)
        XCTAssertEqual(font.pointSize, 11)
        XCTAssertTrue(font.fontDescriptor.symbolicTraits.contains(.bold))
        XCTAssertEqual(attributes[.foregroundColor] as? NSColor, NSColor(theme.linkColor))
        XCTAssertNil(attributes[.underlineStyle], "no underline under the number")
        XCTAssertEqual(HTMLBlockSyntax.url(fromLink: attributes[.link]), FootnoteLinks.noteURL(1))
        let swiftUI = try XCTUnwrap(paragraph.runs.first { $0[FootnoteNumberAttribute.self] != nil })
        XCTAssertNil(swiftUI.underlineStyle)
        XCTAssertEqual(swiftUI.foregroundColor, theme.linkColor)
    }

    /// The links are in-document fragments no heading id can be (`:` is
    /// never in a slug), read back by `followAnchor`'s first question.
    func testFootnoteLinksAreFragmentsNoHeadingCanTake() {
        XCTAssertEqual(HeadingAnchors.inDocumentFragment(of: FootnoteLinks.noteURL(3)), "fn:3")
        XCTAssertEqual(HeadingAnchors.inDocumentFragment(of: FootnoteLinks.backURL(12)), "fnref:12")
        XCTAssertEqual(FootnoteLinks.aim(forFragment: "fn:3"), .note(3))
        XCTAssertEqual(FootnoteLinks.aim(forFragment: "fnref:12"), .reference(12))
        XCTAssertEqual(FootnoteLinks.aim(ofLink: FootnoteLinks.backURL(2)), .reference(2))
        XCTAssertEqual(FootnoteLinks.aim(ofLink: "#fn:5"), .note(5), "a string link value too")
        for other in ["fn:", "fn:0", "fn:-1", "fn:3a", "fn:+3", "fn-3", "fnref-3", "FN:3", "install", "top", "",
                      "fn:12345678901"] {
            XCTAssertNil(FootnoteLinks.aim(forFragment: other), other)
        }
        XCTAssertNil(FootnoteLinks.aim(ofLink: URL(string: "https://example.com/#fn:3")), "another page's")
        XCTAssertFalse(HeadingAnchors.slug("fn:3 fnref:3").contains(":"))
        XCTAssertEqual(FootnoteLinks.superscript(1234567890), "\u{00B9}\u{00B2}\u{00B3}\u{2074}\u{2075}\u{2076}\u{2077}\u{2078}\u{2079}\u{2070}")
    }

    // MARK: - The back link

    /// Every listed note ends with ONE link back, at the end of its last
    /// line: a note cited twice has one ↩ (to the first reference), a note
    /// of two paragraphs has it after the second. A no-break space keeps it
    /// with the last word; it is in the link colour (the note is in the
    /// secondary one), at the note's size, not underlined. Before: no way
    /// back.
    func testEveryListedNoteEndsWithOneLinkBack() throws {
        let list = try list(parse())
        let lines: [String] = Array(String(list.characters).components(separatedBy: "\n").dropFirst())   // the rule
        let arrow = FootnoteLinks.backLinkText
        let withoutArrows: [String] = lines.map { line in
            line.hasSuffix(arrow) ? String(line.dropLast(arrow.count)) : line
        }
        XCTAssertEqual(withoutArrows, Self.notes)
        XCTAssertEqual(lines.filter { $0.hasSuffix(arrow) }.count, 7, "one per note")
        XCTAssertFalse(lines.contains("2. Cited twice." + arrow), "after the note's LAST paragraph")
        XCTAssertTrue(lines.contains("A second paragraph of the note." + arrow))
        XCTAssertEqual(String(list.characters).components(separatedBy: "\u{21A9}").count - 1, 7)

        let ns = try NSAttributedString(list, including: \.appKit)
        var backs: [Int] = []
        ns.enumerateAttribute(.link, in: NSRange(location: 0, length: ns.length)) { value, range, _ in
            guard case .reference(let number)? = FootnoteLinks.aim(ofLink: value) else { return }
            backs.append(number)
            XCTAssertEqual((ns.string as NSString).substring(with: range), arrow, "the space and the arrow")
            let attributes = ns.attributes(at: range.location, effectiveRange: nil)
            XCTAssertEqual(attributes[.foregroundColor] as? NSColor, NSColor(theme.linkColor))
            XCTAssertNil(attributes[.underlineStyle])
            let font = attributes[.font] as? NSFont
            XCTAssertEqual(font?.pointSize, 12, "the note's size")
            XCTAssertFalse(font?.fontDescriptor.symbolicTraits.contains(.bold) ?? true)
        }
        XCTAssertEqual(backs, Array(1...7))
    }

    /// The back link follows the zoom like the note.
    func testTheBackLinkScalesWithTheNotes() throws {
        let blocks = MarkdownBlockParser(theme: theme, fontScale: 2).parse("A[^a].\n\n[^a]: Note.\n")
        let ns = try NSAttributedString(try list(blocks), including: \.appKit)
        let end = ns.length - 1
        XCTAssertEqual((ns.attribute(.font, at: end, effectiveRange: nil) as? NSFont)?.pointSize, 24)
        XCTAssertEqual((ns.attribute(.font, at: end - 2, effectiveRange: nil) as? NSFont)?.pointSize, 24)
    }

    // MARK: - Copy and print

    /// A copy reads as before: the ↩ (and its no-break space) is the view's
    /// way back, not the note's text — select all, a drag over a note, or
    /// the arrow alone (nothing). The references are copied as they are.
    func testACopiedNoteHasNoArrow() throws {
        let blocks = parse()
        let ns = try NSAttributedString(try list(blocks), including: \.appKit)
        let copied = DocumentCopyBuilder.build([.text(ns)]).plain
        XCTAssertEqual(Array(copied.components(separatedBy: "\n").dropFirst()), Self.notes)
        XCTAssertFalse(copied.contains("\u{21A9}"))
        XCTAssertFalse(copied.contains("\u{00A0}"))

        let string = ns.string as NSString
        let arrow = string.range(of: FootnoteLinks.backLinkText)
        XCTAssertEqual(DocumentCopyBuilder.build([.text(ns.attributedSubstring(from: arrow))]).plain, "")
        // A drag from note 3 into note 4, over note 3's arrow.
        let note = string.range(of: "3. From a list item.")
        let dragged = NSRange(location: note.location, length: note.length + FootnoteLinks.backLinkText.utf16.count + 8)
        XCTAssertEqual(DocumentCopyBuilder.build([.text(ns.attributedSubstring(from: dragged))]).plain,
                       "3. From a list item.\n4. From")

        guard case .text(let paragraph) = blocks[1].content else { return XCTFail("paragraph") }
        let body = try NSAttributedString(paragraph, including: \.appKit)
        XCTAssertEqual(DocumentCopyBuilder.build([.text(body)]).plain,
                       "Water rises twice a day\u{00B2} and the pull\u{00B2} is the moon's.")
    }

    /// Print and PDF show no ↩: on paper it goes nowhere, so the notes print
    /// as they did before; every other block prints as parsed.
    func testPrintShowsTheNotesWithoutBackLinks() async throws {
        let parsed = parse()
        let printed = PrintPreparation.printable(parsed)
        XCTAssertEqual(printed.map(\.id), parsed.map(\.id))
        let lines = String(try list(printed).characters).components(separatedBy: "\n").dropFirst()
        XCTAssertEqual(Array(lines), Self.notes)
        for (paper, screen) in zip(printed.dropLast(), parsed.dropLast()) {
            XCTAssertEqual(paper.anchorSignature, screen.anchorSignature)
            if case .text(let a) = paper.content, case .text(let b) = screen.content { XCTAssertEqual(a, b) }
        }
        XCTAssertEqual(PrintPreparation.printable(parse("No notes.\n")).count, 1)

        let prepared = await PrintPreparation.prepare(documentText: Self.document) { _ in [:] }
        guard case .text(let preparedList)? = prepared.blocks.last?.content else { return XCTFail("list") }
        XCTAssertFalse(String(preparedList.characters).contains("\u{21A9}"), "Print and Export as PDF")
    }
}
