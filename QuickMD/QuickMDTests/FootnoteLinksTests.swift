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

    /// The ↩ never starts a line of its own, whatever the note ends with —
    /// at every width from 120 to 700 pt, laid out as the list's view lays
    /// it out. A hyphen or an en dash allows a break before a no-break
    /// space (UAX #14: a break after `HY` / `BA`), so the no-break space
    /// alone let the arrow go down alone after "12-" or "12–" (23 widths of
    /// 581 each, for this note, before the word joiner).
    func testTheBackLinkNeverStartsALineAlone() throws {
        let textView = NSTextView(frame: NSRect(x: 0, y: 0, width: 120, height: 10))
        textView.configureForSelfSizing()
        textView.installDocumentSelectionLayoutManager()
        let layoutManager = try XCTUnwrap(textView.layoutManager), container = try XCTUnwrap(textView.textContainer)
        var alone: [String: Int] = [:]
        for ending in ["12-", "12–", "12—", "and/", "(12)", "潮の満ち引き"] {
            let source = "Text[^a].\n\n[^a]: The tables list the times of high water at the harbour for every day, see pages \(ending)\n"
            let list = try NSAttributedString(try list(parse(source)), including: \.documentText)
            textView.textStorage?.setAttributedString(list)
            let string = list.string as NSString
            let back = string.range(of: FootnoteLinks.backLinkText)
            XCTAssertNotEqual(back.location, NSNotFound, ending)
            let arrow = layoutManager.glyphIndexForCharacter(at: NSMaxRange(back) - 1)
            let last = layoutManager.glyphIndexForCharacter(at: back.location - 1)
            for width in 120...700 {
                textView.frame.size.width = CGFloat(width)
                container.size = NSSize(width: CGFloat(width), height: 10_000_000)
                layoutManager.ensureLayout(for: container)
                let arrowLine = layoutManager.lineFragmentRect(forGlyphAt: arrow, effectiveRange: nil)
                let lastLine = layoutManager.lineFragmentRect(forGlyphAt: last, effectiveRange: nil)
                if arrowLine.minY != lastLine.minY { alone[ending, default: 0] += 1 }
            }
        }
        XCTAssertEqual(alone, [:], "widths where the ↩ starts a line, by the note's ending")
    }

    // MARK: - Copy and print

    /// A copy reads as before: the ↩ (and its no-break space) is the view's
    /// way back, not the note's text — select all, a drag over a note, or
    /// the arrow alone (nothing). The references are copied as they are.
    func testACopiedNoteHasNoArrow() throws {
        let blocks = parse()
        let ns = try NSAttributedString(try list(blocks), including: \.documentText)   // as the view holds it
        let output = DocumentCopyBuilder.build([.text(ns)])
        let copied = output.plain
        XCTAssertEqual(Array(copied.components(separatedBy: "\n").dropFirst()), Self.notes)
        XCTAssertFalse(copied.contains("\u{21A9}"))
        XCTAssertFalse(copied.contains("\u{00A0}"))
        XCTAssertFalse(copied.contains("\u{2060}"), "nor the word joiner")
        // The footnote marks the view's string carries stay in the app: the
        // pasted RTF has none.
        let rtf = try output.rtf.data(from: NSRange(location: 0, length: output.rtf.length),
                                      documentAttributes: [.documentType: NSAttributedString.DocumentType.rtf])
        let pasted = try XCTUnwrap(NSAttributedString(rtf: rtf, documentAttributes: nil))
        var marks = 0
        pasted.enumerateAttributes(in: NSRange(location: 0, length: pasted.length)) { attributes, _, _ in
            marks += attributes.keys.filter { [.qmdFootnoteNumber, .qmdFootnoteNote].contains($0) }.count
        }
        XCTAssertEqual(marks, 0)
        XCTAssertGreaterThan(ns.length, 0)

        let string = ns.string as NSString
        let arrow = string.range(of: FootnoteLinks.backLinkText)
        XCTAssertEqual(DocumentCopyBuilder.build([.text(ns.attributedSubstring(from: arrow))]).plain, "")
        // A drag from note 3 into note 4, over note 3's arrow.
        let note = string.range(of: "3. From a list item.")
        let dragged = NSRange(location: note.location, length: note.length + FootnoteLinks.backLinkText.utf16.count + 8)
        XCTAssertEqual(DocumentCopyBuilder.build([.text(ns.attributedSubstring(from: dragged))]).plain,
                       "3. From a list item.\n4. From")

        guard case .text(let paragraph) = blocks[1].content else { return XCTFail("paragraph") }
        let body = try NSAttributedString(paragraph, including: \.documentText)
        XCTAssertEqual(DocumentCopyBuilder.build([.text(body)]).plain,
                       "Water rises twice a day\u{00B2} and the pull\u{00B2} is the moon's.")
    }

    /// A selection that starts or ends inside the back link — its word
    /// joiner, no-break space and arrow are one link — copies none of it:
    /// a drag ending before the arrow, one starting at the arrow, one
    /// inside the run. Before: half the run was copied (a stray no-break
    /// space, a lone ↩).
    func testAPartlySelectedBackLinkIsNotCopied() throws {
        let ns = try NSAttributedString(try list(parse()), including: \.documentText)
        let string = ns.string as NSString
        let note = string.range(of: "3. From a list item.")
        let back = NSRange(location: NSMaxRange(note), length: (FootnoteLinks.backLinkText as NSString).length)
        XCTAssertEqual(string.substring(with: back), FootnoteLinks.backLinkText, "fixture")
        func copied(_ range: NSRange) -> String {
            DocumentCopyBuilder.build([.text(ns.attributedSubstring(from: range))]).plain
        }
        XCTAssertEqual(copied(NSRange(location: note.location, length: note.length + back.length - 1)),
                       "3. From a list item.", "ends before the arrow")
        XCTAssertEqual(copied(NSRange(location: NSMaxRange(back) - 1, length: 1 + 1 + 7)), "4. From",
                       "starts at the arrow")
        XCTAssertEqual(copied(NSRange(location: back.location + 1, length: 1)), "", "inside it")
        XCTAssertEqual(copied(NSRange(location: back.location, length: back.length - 1)), "", "inside it")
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

        let prepared = await PrintPreparation.prepare(documentText: Self.document) { _ in DiagramPictures.Collected() }
        guard case .text(let preparedList)? = prepared.blocks.last?.content else { return XCTFail("list") }
        XCTAssertFalse(String(preparedList.characters).contains("\u{21A9}"), "Print and Export as PDF")
    }

    /// On paper a footnote reference is plain text (Print, Export as PDF;
    /// a PDF's link annotations are another matter): the same superscript,
    /// font and colour — the link colour of the theme the print parse ran
    /// in, the options' — without its `#fn:N` link, which goes nowhere on a
    /// page. A reference inside an outer link's text keeps that link, and
    /// every other link stays. Every printed text goes through it
    /// (`PrintableMath.text(from:)`, the one way print makes `Text`).
    func testOnPaperAFootnoteReferenceIsPlainText() throws {
        let dark = MarkdownTheme.cached(for: .dark)
        let source = "See [a site](https://example.com), this[^1] and [text[^2]](https://example.com/t).\n\n"
            + "[^1]: One.\n[^2]: Two.\n"
        let blocks = MarkdownBlockParser(theme: dark).parse(source)
        guard case .text(let paragraph) = try XCTUnwrap(blocks.first).content else { return XCTFail("paragraph") }
        let reference = try XCTUnwrap(paragraph.runs[FootnoteNumberAttribute.self].first { $0.0 == 1 }?.1)
        XCTAssertNotNil(paragraph[reference].link, "on screen it is a link")
        var expected = paragraph
        expected[reference].link = nil
        let paper = FootnoteLinks.onPaper(paragraph)
        XCTAssertEqual(paper, expected, "only the footnote link goes: characters, fonts, colours stay")
        XCTAssertEqual(Set(paper.runs[\.link].compactMap { $0.0?.absoluteString }),
                       ["https://example.com", "https://example.com/t"])
        guard case .text(let list) = try XCTUnwrap(blocks.last).content else { return XCTFail("list") }
        XCTAssertTrue(FootnoteLinks.onPaper(list).runs[\.link].allSatisfy { FootnoteLinks.aim(ofLink: $0.0) == nil },
                      "no footnote link in a printed list either")
    }

    // MARK: - Where a link lands

    private func row(of kind: (MarkdownBlock) -> Bool, in blocks: [MarkdownBlock]) throws -> Int {
        try XCTUnwrap(blocks.firstIndex(where: kind))
    }

    /// A reference lands on its note in the footnote list; a note's ↩ on the
    /// first reference the document draws — in a heading, a paragraph (the
    /// first of two), a list item, a quote, an alert, a table cell, or, for
    /// a note cited only by another note, inside the list. Anything else is
    /// no footnote link and goes on to the headings. Before: `#fn:2` beeped
    /// (no heading has that id).
    func testAFootnoteLinkLandsOnTheNoteOrOnTheFirstReference() throws {
        let blocks = parse()
        let renderer = viewRenderer
        let listRow = blocks.count - 1
        for number in 1...7 {
            let landing = try XCTUnwrap(FootnoteLinks.landing(forFragment: "fn:\(number)", in: blocks, renderer: renderer))
            XCTAssertEqual(landing.row, listRow)
            XCTAssertEqual(landing.aim, .note(number))
        }
        func returns(_ number: Int) -> Int? {
            FootnoteLinks.landing(forFragment: "fnref:\(number)", in: blocks, renderer: renderer)?.row
        }
        XCTAssertEqual(returns(1), try row(of: { if case .heading = $0.content { return true }; return false }, in: blocks))
        XCTAssertEqual(returns(2), 1, "the paragraph, the first of its two")
        XCTAssertEqual(returns(3), try row(of: { $0.anchorSignature.hasPrefix("t|") && $0.anchorSignature.contains("list item") }, in: blocks))
        XCTAssertEqual(returns(4), try row(of: { if case .blockquote = $0.content { return true }; return false }, in: blocks))
        XCTAssertEqual(returns(5), try row(of: { if case .alert = $0.content { return true }; return false }, in: blocks))
        XCTAssertEqual(returns(6), try row(of: { if case .table = $0.content { return true }; return false }, in: blocks))
        XCTAssertEqual(returns(7), listRow, "cited only by note 4")
        XCTAssertEqual(FootnoteLinks.landing(forFragment: "fnref:2", in: blocks, renderer: renderer)?.aim, .reference(2))

        for none in ["fn:8", "fnref:8", "fn:0", "notes-on-tides1", "top", ""] {
            XCTAssertNil(FootnoteLinks.landing(forFragment: none, in: blocks, renderer: renderer), none)
        }
        XCTAssertNil(FootnoteLinks.landing(forFragment: "fn:1", in: parse("# fn:1\n\nNo notes.\n"), renderer: renderer))
    }

    /// The first reference is the first one DRAWN: a `[^a]` in code shows
    /// its source and cites nothing, so the note's ↩ returns to the
    /// reference after it; a hand-written link to a note is no reference.
    func testOnlyADrawnReferenceIsReturnedTo() throws {
        let renderer = viewRenderer
        let skipping = parse("```\n[^a]\n```\n\nIn `[^a]` code, then here[^a].\n\n[^a]: Note.\n")
        XCTAssertEqual(FootnoteLinks.landing(forFragment: "fnref:1", in: skipping, renderer: renderer)?.row, 1)
        guard case .text(let paragraph) = skipping[1].content else { return XCTFail("paragraph") }
        let ns = try NSAttributedString(paragraph, including: \.documentText)
        let range = try XCTUnwrap(FootnoteLinks.referenceRange(to: 1, in: ns))
        XCTAssertEqual((ns.string as NSString).substring(with: range), "\u{00B9}")
        XCTAssertEqual(range.location, (ns.string as NSString).range(of: "here").location + 4, "the drawn one")

        // A hand-written link to a note is no reference to return to.
        let handWritten = parse("See [the note](#fn:1) and here[^a].\n\n[^a]: Note.\n")
        guard case .text(let see) = handWritten[0].content else { return XCTFail("paragraph") }
        let seeNS = try NSAttributedString(see, including: \.documentText)
        XCTAssertEqual(FootnoteLinks.referenceRange(to: 1, in: seeNS)?.location,
                       (seeNS.string as NSString).range(of: "here").location + 4)
    }

    /// A note is found in the string its view laid out — where formulas are
    /// attachments and the characters before a note are fewer than in the
    /// parse — by the back links that end every note: each note's start is
    /// its "N. ", a note of two paragraphs starts at its first.
    func testANoteStartsWhereItsViewDrawsItsNumber() throws {
        let markdown = "One[^a], two[^b], three[^c].\n\n[^a]: Energy $E = mc^2$ and $x^2 + y^2$ here.\n"
            + "[^b]: Two\n\n    paragraphs.\n[^c]: Three.\n"
        let list = try list(parse(markdown))
        let typesetting = MathRendering(inlineImage: { _, _, _ in NSImage(size: NSSize(width: 30, height: 12)) },
                                        displayHeight: { _, _, _ in 40 }, typesets: { _ in true })
        let laidOut = BlockTextConverter.makeNSAttributedString(from: list, hasInlineMath: true, theme: theme,
                                                                fontScale: 1, math: typesetting)
        XCTAssertTrue(laidOut.string.contains("\u{FFFC}"), "fixture: the formulas are attachments")
        let plain = try NSAttributedString(list, including: \.documentText)
        for text in [laidOut, plain] {
            let string = text.string as NSString
            for (number, start) in [(1, "1. Energy"), (2, "2. Two"), (3, "3. Three.")] {
                let index = try XCTUnwrap(FootnoteLinks.noteStart(number, in: text), "note \(number)")
                XCTAssertEqual(string.substring(from: index).prefix(start.count), Substring(start))
            }
            XCTAssertNil(FootnoteLinks.noteStart(4, in: text))
            XCTAssertNil(FootnoteLinks.noteStart(0, in: text))
        }
        let share = try XCTUnwrap(FootnoteLinks.noteShare(3, in: list))
        XCTAssertGreaterThan(share, 0.5)
        XCTAssertLessThan(share, 1)
        XCTAssertEqual(FootnoteLinks.noteShare(1, in: list).map { $0 > 0 && $0 < 0.4 }, true, "after the rule")
    }

    /// Where the content top goes. A note: its line at the top of the
    /// content area (as a heading lands); before its view is on display,
    /// the block at the share of the list before the note, and the line
    /// when it lands. A reference: search's rule — a block that fits is
    /// centred whole, a taller one centres the reference's line, the block
    /// first when the line is not known yet.
    func testAFootnoteLandingPutsTheLineWhereTheReaderLooks() {
        let tall = NSRect(x: 0, y: 1000, width: 600, height: 3016)   // block 1016...4016
        let line = NSRect(x: 0, y: 3200, width: 600, height: 16)
        let note = FootnoteAim.note(4)
        XCTAssertEqual(note.contentTop(rowRect: tall, spacingAbove: 16, visibleHeight: 800, line: line).target, 3200)
        XCTAssertFalse(note.contentTop(rowRect: tall, spacingAbove: 16, visibleHeight: 800, line: line).needsAim)
        let blind = note.contentTop(rowRect: tall, spacingAbove: 16, visibleHeight: 800, line: nil, noteShare: 0.5)
        XCTAssertEqual(blind.target, 1016 + 1500)
        XCTAssertTrue(blind.needsAim)
        XCTAssertEqual(note.contentTop(rowRect: tall, spacingAbove: 16, visibleHeight: 800, line: nil).target, 1016)
        XCTAssertEqual(note.contentTop(rowRect: tall, spacingAbove: 16, visibleHeight: 800, line: nil,
                                       noteShare: 7).target, 4016, "clamped to the block")

        let reference = FootnoteAim.reference(2)
        let centred = reference.contentTop(rowRect: tall, spacingAbove: 16, visibleHeight: 800, line: line)
        XCTAssertEqual(centred.target, 3208 - 400)
        XCTAssertFalse(centred.needsAim)
        let first = reference.contentTop(rowRect: tall, spacingAbove: 16, visibleHeight: 800, line: nil)
        XCTAssertEqual(first.target, RowGeometry.centerTarget(rowRect: tall, spacingAbove: 16, visibleHeight: 800))
        XCTAssertTrue(first.needsAim)
        let short = NSRect(x: 0, y: 100, width: 500, height: 60)
        let fits = reference.contentTop(rowRect: short, spacingAbove: 20, visibleHeight: 400, line: nil)
        XCTAssertEqual(fits.target, -60, "a paragraph that fits: centred whole, nothing to wait for")
        XCTAssertFalse(fits.needsAim)
    }

    /// The footnote aim waits like a search match's: kept until the jump
    /// lands, taken away by the reader's own scroll or a new table, replaced
    /// by the next jump of either kind.
    func testAFootnoteAimWaitsForTheJumpAndTheReaderTakesItAway() {
        var aim = PendingMatchAim()
        aim.jumped(to: "text-30", aimingAt: .note(3))
        XCTAssertEqual(aim.blockId, "text-30")
        XCTAssertEqual(aim.footnote, .note(3))
        aim.readerScrolled()
        XCTAssertNil(aim.blockId)
        XCTAssertNil(aim.footnote)
        aim.jumped(to: "text-30", aimingAt: .reference(1))
        aim.jumped(to: "code-3", needsMatch: true)
        XCTAssertEqual(aim.blockId, "code-3")
        XCTAssertNil(aim.footnote, "a search jump aims at its match")
        aim.jumped(to: "text-2", aimingAt: .reference(1))
        aim.drop()
        XCTAssertEqual(aim, PendingMatchAim())
    }

    // MARK: - What VoiceOver is told

    /// The custom accessibility text (`AXCustom`) on each run of `text`
    /// that has one, with the run's characters.
    private func customTexts(_ text: NSAttributedString) -> [String] {
        var found: [String] = []
        text.enumerateAttribute(.accessibilityCustomText, in: NSRange(location: 0, length: text.length)) { value, range, _ in
            guard let words = value as? [String] else { return }
            found.append((text.string as NSString).substring(with: range) + "=" + words.joined(separator: "|"))
        }
        return found
    }

    /// VoiceOver is told what a footnote link is, not only its glyph
    /// ("superscript one", "leftwards arrow with hook"): the superscript
    /// carries the custom text "Footnote N" (also inside an outer link's
    /// text), the ↩ "Back to reference" — in the string the view lays out
    /// and in what the text view gives accessibility for a range (what
    /// `AXAttributedStringForRange` answers). The row's value, its
    /// characters (search), its drawing and the RTF of a copy are as before.
    func testVoiceOverIsToldWhatTheFootnoteLinksAre() throws {
        let blocks = parse("A tide[^t] and [linked[^t]](https://example.org).\n\n[^t]: Note.\n")
        guard case .text(let paragraph) = blocks[0].content else { return XCTFail("paragraph") }
        let body = try NSAttributedString(paragraph, including: \.documentText)
        XCTAssertEqual(customTexts(body), ["\u{00B9}=Footnote 1", "\u{00B9}=Footnote 1"])
        XCTAssertEqual(body.string, "A tide\u{00B9} and linked\u{00B9}.", "the characters as before")

        let list = try NSAttributedString(try list(parse()), including: \.documentText)
        let listed = customTexts(list)
        XCTAssertEqual(listed.filter { $0.hasSuffix("=Back to reference") }.count, 7)
        XCTAssertTrue(listed.allSatisfy { $0 == FootnoteLinks.backLinkText + "=Back to reference" || $0 == "\u{2077}=Footnote 7" },
                      "\(listed)")
        XCTAssertEqual(listed.count, 8, "note 4 cites note 7")

        // What accessibility is given for the whole note list.
        let textView = DocumentCellTextView(frame: NSRect(x: 0, y: 0, width: 600, height: 400))
        textView.configureForSelfSizing()
        textView.installDocumentSelectionLayoutManager()
        textView.textStorage?.setAttributedString(list)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 600, height: 400), styleMask: [.borderless],
                              backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.contentView = textView
        defer { window.contentView = nil }
        let given = try XCTUnwrap(textView.accessibilityAttributedString(for: NSRange(location: 0, length: list.length)))
        XCTAssertEqual(customTexts(given), listed)
        XCTAssertEqual(textView.accessibilityValue() as? String, list.string, "the row's value is unchanged")

        // A copy's RTF carries none of it.
        let rtf = DocumentCopyBuilder.build([.text(body), .text(list)]).rtf
        let data = try rtf.data(from: NSRange(location: 0, length: rtf.length),
                                documentAttributes: [.documentType: NSAttributedString.DocumentType.rtf])
        XCTAssertEqual(customTexts(try XCTUnwrap(NSAttributedString(rtf: data, documentAttributes: nil))), [])
    }

    // MARK: - No back link goes nowhere

    /// The notes whose ↩ the list draws.
    private func backLinks(in list: AttributedString) -> [Int] {
        list.runs[\.link].compactMap { link, range in
            guard case .reference(let number)? = FootnoteLinks.aim(ofLink: link),
                  String(list[range].characters) == FootnoteLinks.backLinkText else { return nil }
            return number
        }
    }

    /// A reference inside an outer link's text belongs to that link — a
    /// click on it follows the outer link — but it is drawn where it is: the
    /// note's ↩ returns to it like to any other, its line is found in what
    /// the view laid out, and its word is marked. Before: the ↩ beeped.
    func testANoteCitedOnlyInsideALinkReturnsToIt() throws {
        let blocks = parse("A [text[^1]](https://example.com) here.\n\n[^1]: Note.\n")
        XCTAssertEqual(backLinks(in: try list(blocks)), [1])
        let back = try XCTUnwrap(FootnoteLinks.landing(forFragment: "fnref:1", in: blocks, renderer: viewRenderer))
        XCTAssertEqual(back.row, 0)
        XCTAssertEqual(back.aim, .reference(1))
        XCTAssertEqual(FootnoteLinks.landing(forFragment: "fn:1", in: blocks, renderer: viewRenderer)?.row, blocks.count - 1)

        guard case .text(let paragraph) = blocks[0].content else { return XCTFail("paragraph") }
        let laidOut = BlockTextConverter.makeNSAttributedString(from: paragraph, hasInlineMath: false, theme: theme,
                                                                fontScale: 1, math: .none)
        let string = laidOut.string as NSString
        let reference = try XCTUnwrap(FootnoteLinks.referenceRange(to: 1, in: laidOut))
        XCTAssertEqual(string.substring(with: reference), "\u{00B9}")
        XCTAssertEqual(HTMLBlockSyntax.url(fromLink: laidOut.attribute(.link, at: reference.location, effectiveRange: nil)),
                       URL(string: "https://example.com"), "a click follows the outer link")
        let marked = try XCTUnwrap(FootnoteLandingMark.range(for: .reference(1), in: laidOut))
        XCTAssertEqual(string.substring(with: marked), "text\u{00B9}")
    }

    /// Every ↩ the list draws lands, every drawn reference's note is listed
    /// and lands, and every listed note has its ↩: a note whose only
    /// reference is nowhere drawn — cited only by an unlisted definition, or
    /// in a picture's alt text — is not listed at all (`FootnoteNumbering`;
    /// 1.16 listed it, and this list drew it without a ↩); the notes after
    /// it are found by their numbers, and a note cited only by a LATER note
    /// keeps its ↩ (it returns into the list).
    func testNoBackLinkGoesNowhere() throws {
        let documents = [
            Self.document,
            "A [text[^1]](https://example.com) here.\n\n[^1]: Note.\n",
            "Text[^a].\n\n[^a]: A.\n[^b]: Never cited, cites[^c].\n[^c]: Cited only by an unlisted note.\n[^d]: D[^a].\n",
            "Text[^a] first.\n\n![a picture[^p]](x.png)\n\nThen[^z].\n\n[^a]: A.\n[^p]: Cited in alt text only.\n[^z]: Z.\n",
            "[^b]: Cites[^c].\n\nText[^b].\n\n[^c]: Cited only by note b, a later one.\n",
            "<img src=\"x.png\" alt=\"[^p]\"> <img src=\"y.png\" alt=\"y\">\n\n"
                + "<picture>\n<img src=\"z.png\" alt=\"[^q]\">\n</picture>\n\nText[^a].\n\n[^p]: P\n[^q]: Q\n[^a]: A\n",
        ]
        var withoutBackLink: [String] = []
        var listedPerDocument: [Int] = []
        for source in documents {
            let blocks = parse(source)
            let list = try list(blocks)
            let laidOut = try NSAttributedString(list, including: \.documentText)
            let returning = Set(backLinks(in: list))
            var listed = 0
            for number in 1...20 {
                guard FootnoteLinks.listsNote(number, in: list) else { continue }
                listed += 1
                XCTAssertEqual(FootnoteLinks.landing(forFragment: "fn:\(number)", in: blocks, renderer: viewRenderer)?.row,
                               blocks.count - 1, "note \(number) is landed on")
                let note = try XCTUnwrap(FootnoteLinks.noteRange(number, in: laidOut), "note \(number)")
                let noteText = (laidOut.string as NSString).substring(with: note)
                XCTAssertTrue(noteText.hasPrefix("\(number). "), noteText)
                let lands = FootnoteLinks.landing(forFragment: "fnref:\(number)", in: blocks, renderer: viewRenderer) != nil
                XCTAssertEqual(returning.contains(number), lands, "note \(number): a ↩ exactly when it lands")
                if !lands { withoutBackLink.append(noteText) }
            }
            listedPerDocument.append(listed)
            // Every reference a block draws names a listed note.
            for block in blocks {
                guard case .text(let text) = block.content else { continue }
                for number in FootnoteLinks.references(in: text) {
                    XCTAssertTrue(FootnoteLinks.listsNote(number, in: list), "reference \(number) has its note")
                }
            }
        }
        XCTAssertEqual(listedPerDocument, [7, 1, 1, 2, 2, 1])
        XCTAssertEqual(withoutBackLink, [])
    }

    // MARK: - Back and Forward

    /// A footnote link is a jump: Back returns to where the reader was,
    /// Forward aims at the note's line again (not the list's top). Inside
    /// the one footnote list — note 2 citing note 7 — it is a jump too: its
    /// line is known only once laid out, so the "same block, within a line"
    /// rule does not apply to it (it still does to a heading jump).
    func testAFootnoteJumpGoesBackAndForwardToItsLine() throws {
        let blocks = parse()
        let listRow = blocks.count - 1
        let reading = NavigationPlace(block: blocks[1], row: 1, offset: 6)
        let list = NavigationPlace(block: blocks[listRow], row: listRow)
        var history = NavigationHistory()
        XCTAssertTrue(history.record(from: reading, to: list, aim: .note(2)))
        XCTAssertTrue(history.record(from: list, to: list, aim: .note(7)), "within the list")
        XCTAssertFalse(history.record(from: list, to: list), "a plain jump to where the reader is: nothing")

        let back = try XCTUnwrap(history.go(.back, in: blocks))
        XCTAssertEqual(back.row, listRow)
        XCTAssertNil(back.aim, "Back lands where the reader was")
        let backAgain = try XCTUnwrap(history.go(.back, in: blocks))
        XCTAssertEqual(backAgain, .init(row: 1, offset: 6))
        let forward = try XCTUnwrap(history.go(.forward, in: blocks))
        XCTAssertEqual(forward.row, listRow)
        XCTAssertEqual(forward.aim, .note(2))

        // A jump from the list back to the first reference.
        XCTAssertTrue(history.record(from: list, to: reading, aim: .reference(2)))
        XCTAssertEqual(history.jumps.last?.aim, .reference(2))
        XCTAssertEqual(history.jumps.count, 2, "cut after Back, as any jump")
    }

    /// A footnote jump that moves the reader nothing is no jump: when it
    /// lands within a line of where the click was, the history is put back
    /// as it was — so three clicks on a reference whose note is already on
    /// screen (a short list at the end) leave nothing to go Back to, and a
    /// click that moves nothing after a Back keeps Forward. A jump that
    /// moves the reader stays; Back / Forward landings and other jumps in
    /// between are never put back.
    func testAFootnoteJumpThatMovesNothingIsNoJump() throws {
        let blocks = parse()
        let listRow = blocks.count - 1
        let reading = NavigationPlace(block: blocks[1], row: 1, offset: 6)
        let list = NavigationPlace(block: blocks[listRow], row: listRow)
        let line: CGFloat = 17.5
        var history = NavigationHistory()
        for _ in 1...3 {
            XCTAssertTrue(history.record(from: reading, to: list, stillWithin: line, aim: .note(4)))
            history.footnoteJumpLanded(.note(4), movedBy: 0, stillWithin: line)
        }
        XCTAssertEqual(history.jumps.count, 0, "three clicks that moved nothing: nothing to go Back to")
        XCTAssertFalse(history.canGoBack)

        // One that moves: a jump, Back returns.
        XCTAssertTrue(history.record(from: reading, to: list, stillWithin: line, aim: .note(2)))
        history.footnoteJumpLanded(.note(2), movedBy: 400, stillWithin: line)
        XCTAssertEqual(history.jumps.count, 1)
        // The same again from where it landed moves nothing: still one.
        let landed = NavigationPlace(block: blocks[listRow], row: listRow, offset: 60)
        XCTAssertTrue(history.record(from: landed, to: list, stillWithin: line, aim: .note(2)))
        history.footnoteJumpLanded(.note(2), movedBy: 0.5, stillWithin: line)
        XCTAssertEqual(history.jumps.count, 1)
        XCTAssertEqual(history.go(.back, in: blocks), .init(row: 1, offset: 6), "one Back returns")

        // After Back: a click that moves nothing keeps Forward.
        XCTAssertTrue(history.record(from: reading, to: list, stillWithin: line, aim: .note(3)))
        XCTAssertFalse(history.canGoForward, "cut while the jump is on its way")
        history.footnoteJumpLanded(.note(3), movedBy: 1, stillWithin: line)
        XCTAssertTrue(history.canGoForward)
        XCTAssertEqual(history.jumps.count, 1)

        // A Forward landing (no record) and a landing of another aim put
        // nothing back; nor does a landing after another jump was recorded.
        XCTAssertEqual(try XCTUnwrap(history.go(.forward, in: blocks)).aim, .note(2))
        history.footnoteJumpLanded(.note(2), movedBy: 0, stillWithin: line)
        XCTAssertEqual(history.jumps.count, 1)
        XCTAssertTrue(history.record(from: landed, to: list, stillWithin: line, aim: .note(5)))
        history.footnoteJumpLanded(.note(6), movedBy: 0, stillWithin: line)
        XCTAssertEqual(history.jumps.count, 2)
        XCTAssertTrue(history.record(from: landed, to: list, stillWithin: line, aim: .note(7)))
        XCTAssertTrue(history.record(from: reading, to: NavigationPlace(block: blocks[0], row: 0), stillWithin: line))
        history.footnoteJumpLanded(.note(7), movedBy: 0, stillWithin: line)
        XCTAssertEqual(history.jumps.count, 4)

        // Back before the jump's landing was told: the landing changes nothing.
        XCTAssertTrue(history.record(from: reading, to: list, stillWithin: line, aim: .note(8)))
        XCTAssertNotNil(history.go(.back, in: blocks))
        history.footnoteJumpLanded(.note(8), movedBy: 0, stillWithin: line)
        XCTAssertEqual(history.jumps.count, 5)
        XCTAssertTrue(history.canGoForward, "Back stands")
    }

    /// A reference inside a folded section, a note's ↩ to it: the landing
    /// names the parse's block, and the one choke point that reveals
    /// (`requestScroll` → `DocumentContainers.reveal`) unfolds the section,
    /// as for any landing. The footnote list itself is never folded away.
    func testTheBackLinkUnfoldsTheSectionHoldingTheReference() throws {
        let blocks = parse("# One\n\n## Folded\n\nCited here[^a].\n\n## Last\n\nEnd.\n\n[^a]: Note.\n")
        var state = DocumentContainers()
        let table = BlockHeightTable(heights: blocks.map { _ in 20 }, kinds: blocks.map { _ in .exact },
                                     contentWidth: 500, spacingAbove: blocks.indices.map { $0 == 0 ? 0 : 7 })
        state.install(blocks: blocks, contentVersion: 1, table: table, rhythm: [], fontScale: 1)
        let folded = try row(of: { $0.anchorSignature == "h|2|Folded" }, in: blocks)
        let last = try row(of: { $0.anchorSignature == "h|2|Last" }, in: blocks)
        state.toggleFold(blockId: blocks[folded].id)
        state.toggleFold(blockId: blocks[last].id)
        let shown = try XCTUnwrap(state.presentation)
        XCTAssertTrue(shown.blocks.last?.isFootnoteList == true, "the list stays when the last section folds")

        let landing = try XCTUnwrap(FootnoteLinks.landing(forFragment: "fnref:1", in: blocks, renderer: viewRenderer))
        XCTAssertFalse(shown.blocks.contains { $0.id == blocks[landing.row].id }, "fixture: hidden")
        XCTAssertTrue(state.reveal(blockId: blocks[landing.row].id))
        XCTAssertTrue((state.presentation?.blocks ?? blocks).contains { $0.id == blocks[landing.row].id })
        XCTAssertFalse(state.isFolded(blockId: blocks[folded].id))
    }
}
