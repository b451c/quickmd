import XCTest
import AppKit
import SwiftUI

/// The footnote list's hang (v1.17, D46; board B1): every line of a note —
/// a wrapped line, a later paragraph, a list or code line inside it, the
/// line its back link ends — starts at the note's TEXT edge, not under its
/// number; the numbers are right-aligned in a hang as wide as the widest
/// drawn "N. ", so 9 and 10 share one text edge. Checked in a document text
/// view (the stack the window draws with) by every line's first glyph and
/// by its ink, at two widths and two zooms, against the numbers read from
/// the list's own string (the drawn prefixes); the measured height is the
/// drawn one. The separator rule stays one line at the margin.
final class FootnoteHangTests: XCTestCase {

    private let theme = MarkdownTheme.cached(for: .light)

    static let document = """
        # Notes on the tide

        Tides rise twice a day[^1] and the moon pulls the water[^2]. Some harbours keep their \
        tables as lists[^3], some as code[^4], one as a formula[^5]. Older notes follow[^6][^7][^8], \
        then the ninth[^9] and the tenth[^10] side by side.

        [^1]: A short note.
        [^2]: A long note that wraps over several lines in a narrow column, so its second and third \
        lines show where a wrapped line of a note starts, and where its way back ends up.
        [^3]: A note with a list:

            - the first item of the list inside the note
            - the second item, long enough to wrap in a narrow window as well
        [^4]: A note with code:

                let tide = moon.pull(water)
        [^5]: A formula $E = mc^2$ inside the note's text, which wraps as well in the narrow column.
        [^6]: Six.
        [^7]: Seven.
        [^8]: Eight, with two paragraphs.

            The second paragraph of note eight starts on its own line and wraps in the narrow column too.
        [^9]: Nine, whose text wraps in the narrow column so that the hang of nine meets the hang of ten.
        [^10]: Ten, whose text also wraps in the narrow column, to show where nine and ten put their text.

        """

    private func listText(_ markdown: String = document, fontScale: CGFloat = 1) throws -> NSAttributedString {
        let blocks = MarkdownBlockParser(theme: theme, fontScale: fontScale).parse(markdown)
        guard let block = blocks.last, block.isFootnoteList, case .text(let list) = block.content else {
            throw XCTSkip("no footnote list")
        }
        return try NSAttributedString(list, including: \.documentText)
    }

    /// A document text view (as the window's: self-sizing, the document
    /// layout manager) laid out at `width`.
    private func textView(_ text: NSAttributedString, width: CGFloat) -> NSTextView {
        let view = NSTextView(frame: NSRect(x: 0, y: 0, width: width, height: 10))
        view.configureForSelfSizing()
        view.installDocumentSelectionLayoutManager()
        view.textStorage?.setAttributedString(text)
        let layoutManager = view.layoutManager!, container = view.textContainer!
        layoutManager.ensureLayout(for: container)
        let height = ceil(layoutManager.usedRect(for: container).maxY)
        view.frame = NSRect(x: 0, y: 0, width: width, height: max(height, 1))
        layoutManager.ensureLayout(for: container)
        return view
    }

    private struct Line {
        let range: NSRange
        /// The first glyph's x in the container.
        let x: CGFloat
        let rect: NSRect
    }

    private func lines(of view: NSTextView) -> [Line] {
        let layoutManager = view.layoutManager!
        var out: [Line] = []
        layoutManager.enumerateLineFragments(forGlyphRange: NSRange(location: 0, length: layoutManager.numberOfGlyphs)) {
            rect, _, _, glyphs, _ in
            let characters = layoutManager.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
            out.append(Line(range: characters, x: rect.minX + layoutManager.location(forGlyphAt: glyphs.location).x,
                            rect: rect))
        }
        return out
    }

    /// Each note's "N. " as drawn: where it starts and how wide it is
    /// (read from the list's string, never from the code under test).
    private func prefixes(_ list: NSAttributedString) -> [(number: Int, range: NSRange, width: CGFloat)] {
        var found: [(Int, NSRange, CGFloat)] = []
        list.enumerateAttribute(.qmdFootnoteNote, in: NSRange(location: 0, length: list.length)) { value, range, _ in
            guard let number = value as? Int else { return }
            found.append((number, range, list.attributedSubstring(from: range).size().width))
        }
        return found
    }

    /// Where the glyph at character `index` is drawn.
    private func glyphX(_ view: NSTextView, at index: Int) -> CGFloat {
        let layoutManager = view.layoutManager!
        let glyph = layoutManager.glyphIndexForCharacter(at: index)
        let fragment = layoutManager.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
        return fragment.minX + layoutManager.location(forGlyphAt: glyph).x
    }

    func testEveryLineOfANoteStartsAtItsTextAndTheNumbersAreRightAligned() throws {
        for fontScale: CGFloat in [1, 2] {
            let list = try listText(fontScale: fontScale)
            let notes = prefixes(list)
            XCTAssertEqual(notes.map(\.number), Array(1...10))
            let hang = try XCTUnwrap(notes.map(\.width).max())
            let starts = Set(notes.map(\.range.location))
            for width: CGFloat in [496, 336] {
                let view = textView(list, width: width)
                let laid = lines(of: view)
                let ruleEnd = (list.string as NSString).range(of: "\n").location
                for line in laid {
                    let text = (list.string as NSString).substring(with: line.range)
                    let label = "zoom \(fontScale), width \(width): \"\(text.prefix(24))\""
                    if line.range.location < ruleEnd {
                        XCTAssertEqual(line.x, 0, accuracy: 0.01, "the rule stays at the margin: " + label)
                    } else if let note = notes.first(where: { $0.range.location == line.range.location }) {
                        XCTAssertTrue(starts.contains(line.range.location))
                        XCTAssertEqual(line.x, hang - note.width, accuracy: 0.01, "the number is right-aligned: " + label)
                        XCTAssertEqual(glyphX(view, at: NSMaxRange(note.range)), hang, accuracy: 0.5,
                                       "the text starts at the hang: " + label)
                    } else {
                        XCTAssertEqual(line.x, hang, accuracy: 0.01, "under the text, not the number: " + label)
                    }
                }
                XCTAssertGreaterThan(laid.count, notes.count + 4, "lines wrap at \(width)")
            }
        }
    }

    /// The style's own numbers say where the number and the text go — what
    /// print reads when it hangs a paragraph (`PrintedText`: the marked
    /// prefix at `firstLineHeadIndent`, the text at `headIndent`):
    /// for every note, `firstLineHeadIndent` + its "N. " = `headIndent` =
    /// the hang on its first paragraph, and both = the hang on every later
    /// line. Read from the list's string at two zooms, never recomputed.
    func testTheStylesNumbersAreTheNumberColumnAndTheTextEdge() throws {
        for fontScale: CGFloat in [1, 2] {
            let list = try listText(fontScale: fontScale)
            let notes = prefixes(list)
            let hang = try XCTUnwrap(notes.map(\.width).max())
            let string = list.string as NSString
            let starts = Dictionary(uniqueKeysWithValues: notes.map { ($0.range.location, $0) })
            var paragraphs = 0
            string.enumerateSubstrings(in: NSRange(location: 0, length: string.length), options: .byParagraphs) {
                _, range, _, _ in
                guard range.location > string.range(of: "\n").location, range.length > 0 else { return }
                let style = list.attribute(.paragraphStyle, at: range.location, effectiveRange: nil) as? NSParagraphStyle
                let text = string.substring(with: range).prefix(24)
                if let note = starts[range.location] {
                    XCTAssertEqual((style?.firstLineHeadIndent ?? 0) + note.width, style?.headIndent ?? 0,
                                   accuracy: 0.01, "zoom \(fontScale): \(text)")
                    XCTAssertEqual(style?.headIndent ?? 0, hang, accuracy: 0.01, "zoom \(fontScale): \(text)")
                } else {
                    XCTAssertEqual(style?.firstLineHeadIndent ?? 0, hang, accuracy: 0.01, "zoom \(fontScale): \(text)")
                    XCTAssertEqual(style?.headIndent ?? 0, hang, accuracy: 0.01, "zoom \(fontScale): \(text)")
                }
                paragraphs += 1
            }
            XCTAssertEqual(paragraphs, notes.count + 4, "ten notes; later lines: two list lines, a code line, a paragraph")
        }
    }

    /// On paper the notes hang as in the window: every note's first
    /// paragraph prints as a hanging paragraph — its "N. " (the counted
    /// prefix, `HangingPrefixLengthAttribute`) in the number column at
    /// `firstLineHeadIndent`, its text at the hang — read by `PrintedText`
    /// from the list's own style, never recomputed; every later line of a
    /// note (equal indents, no mark) prints at the hang by print's own rule;
    /// the rule prints as before, in the whole column. On the list print
    /// draws (`PrintPreparation.printable`: no back links). By ink:
    /// `PrintedListTests.testPrintedFootnotesHangAsInTheWindow`.
    func testOnPaperEveryNoteHangs() throws {
        let blocks = PrintPreparation.printable(MarkdownBlockParser(theme: theme, fontScale: 1).parse(Self.document))
        guard let block = blocks.last, block.isFootnoteList, case .text(let list) = block.content else {
            return XCTFail("no footnote list")
        }
        let notes = prefixes(try NSAttributedString(list, including: \.documentText))
        XCTAssertEqual(notes.map(\.number), Array(1...10))
        let hang = try XCTUnwrap(notes.map(\.width).max())
        let pieces = try XCTUnwrap(PrintedText.pieces(of: list), "the list prints hanging")
        var numbered: [PrintedText.Hanging] = [], later: [PrintedText.Hanging] = []
        for case .hanging(let hanging) in pieces {
            if hanging.prefix.characters.isEmpty { later.append(hanging) } else { numbered.append(hanging) }
        }
        XCTAssertEqual(numbered.map { String($0.prefix.characters) }, notes.map { "\($0.number). " })
        for (hanging, note) in zip(numbered, notes) {
            XCTAssertEqual(hanging.textIndent, hang, accuracy: 0.01, "note \(note.number)")
            XCTAssertEqual(hanging.firstLineIndent, hang - note.width, accuracy: 0.01, "note \(note.number)")
            XCTAssertEqual(hanging.prefixWidth, note.width, accuracy: 0.01, "note \(note.number)")
        }
        XCTAssertEqual(later.count, 4, "two list lines, a code line, a paragraph")
        for hanging in later {
            XCTAssertEqual(hanging.firstLineIndent, hang, accuracy: 0.01, String(hanging.text.characters.prefix(24)))
            XCTAssertEqual(hanging.textIndent, hang, accuracy: 0.01, String(hanging.text.characters.prefix(24)))
        }
        if case .lines(let first)? = pieces.first {
            XCTAssertTrue(String(first.characters).hasPrefix("\u{2500}"), "the rule prints as before")
        } else {
            XCTFail("the rule prints as before")
        }
    }

    /// The same, by ink: every line's leftmost ink is where its first glyph
    /// is drawn (within the glyph's own side bearing), so a reader sees one
    /// text edge for each note and the numbers in a column of their own.
    func testTheInkOfEveryLineSitsWhereItsGlyphsAre() throws {
        let list = try listText()
        let notes = prefixes(list)
        let hang = try XCTUnwrap(notes.map(\.width).max())
        let view = textView(list, width: 336)
        let scale: CGFloat = 2
        let rep = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(view.bounds.width * scale),
                                                 pixelsHigh: Int(view.bounds.height * scale), bitsPerSample: 8,
                                                 samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                                 colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        rep.size = view.bounds.size
        view.cacheDisplay(in: view.bounds, to: rep)
        let ruleEnd = (list.string as NSString).range(of: "\n").location
        var checked = 0
        for line in lines(of: view) where line.range.location > ruleEnd {
            let text = (list.string as NSString).substring(with: line.range)
            guard text.first.map({ !$0.isWhitespace && $0 != "\u{FFFC}" }) == true else { continue }
            let origin = view.textContainerOrigin
            let top = Int((line.rect.minY + origin.y + 3) * scale), bottom = Int((line.rect.maxY + origin.y - 3) * scale)
            var leftmost: Int?
            columns: for px in 0..<rep.pixelsWide {
                for py in top..<bottom where (rep.colorAt(x: px, y: py)?.alphaComponent ?? 0) > 0.35 {
                    leftmost = px
                    break columns
                }
            }
            let ink = CGFloat(try XCTUnwrap(leftmost, "ink on \"\(text.prefix(20))\"")) / scale - origin.x
            XCTAssertGreaterThanOrEqual(ink, line.x - 0.5, "\"\(text.prefix(24))\"")
            XCTAssertLessThanOrEqual(ink, line.x + 2.5, "\"\(text.prefix(24))\"")
            if notes.contains(where: { $0.range.location == line.range.location }) {
                XCTAssertLessThan(ink, hang, "a number is in the hang")
            } else {
                XCTAssertGreaterThan(ink, hang - 0.5, "a wrapped or later line is under the text")
            }
            checked += 1
        }
        XCTAssertGreaterThan(checked, 15)
    }

    /// Nothing above the list moves: every block before it is the same —
    /// its attributed string byte for byte, its id, its line, its measured
    /// height at two widths — whether the notes need the hang (long notes,
    /// a second paragraph, a list, code) or are one short line each; and no
    /// line above carries a head indent (the fixture's heading and paragraph
    /// have none of their own), so the hang reaches nothing there. The
    /// window's pixels above the list are checked by the board's probe.
    func testNothingAboveTheListMovesWhatTheNotesHoldDecidesNothingThere() throws {
        let prose = Self.document.components(separatedBy: "\n[^1]:").first! + "\n"
        let oneLine = prose + (1...10).map { "[^\($0)]: Note \($0)." }.joined(separator: "\n") + "\n"
        let math = MathRendering(inlineImage: { _, _, _ in NSImage(size: NSSize(width: 24, height: 12)) },
                                 displayHeight: { _, _, _ in 40 })
        let hung = MarkdownBlockParser(theme: theme, fontScale: 1).parse(Self.document)
        let flat = MarkdownBlockParser(theme: theme, fontScale: 1).parse(oneLine)
        XCTAssertTrue(hung.last?.isFootnoteList == true && flat.last?.isFootnoteList == true)
        XCTAssertEqual(hung.count, flat.count)
        let above = hung.count - 1
        XCTAssertGreaterThan(above, 1)
        for index in 0..<above {
            let (a, b) = (hung[index], flat[index])
            XCTAssertEqual(a.id, b.id, "block \(index)")
            XCTAssertEqual(a.sourceLine, b.sourceLine, "block \(index)")
            if case .text(let left) = a.content, case .text(let right) = b.content {
                XCTAssertEqual(left, right, "block \(index)")
                let leftNS = try NSAttributedString(left, including: \.documentText)
                let rightNS = try NSAttributedString(right, including: \.documentText)
                XCTAssertTrue(leftNS.isEqual(to: rightNS), "block \(index), AppKit attributes")
                leftNS.enumerateAttribute(.paragraphStyle, in: NSRange(location: 0, length: leftNS.length)) { value, _, _ in
                    guard let style = value as? NSParagraphStyle else { return }
                    XCTAssertEqual(style.headIndent, 0, "block \(index)")
                    XCTAssertEqual(style.firstLineHeadIndent, 0, "block \(index)")
                }
            } else {
                XCTAssertEqual(String(describing: a.content), String(describing: b.content), "block \(index)")
            }
        }
        for width: CGFloat in [496, 336] {
            let left = BlockHeightMeasurer.measure(blocks: hung, theme: theme, fontScale: 1, contentWidth: width, math: math)
            let right = BlockHeightMeasurer.measure(blocks: flat, theme: theme, fontScale: 1, contentWidth: width, math: math)
            XCTAssertEqual(Array(left.table.heights.prefix(above)), Array(right.table.heights.prefix(above)), "width \(width)")
            XCTAssertEqual(Array(left.table.kinds.prefix(above)), Array(right.table.kinds.prefix(above)), "width \(width)")
            XCTAssertGreaterThan(left.table.heights[above], right.table.heights[above], "the lists differ, width \(width)")
        }
    }

    /// What the list measures at is what it draws at: the row's height is
    /// the hung text's (the measurer and the view lay out the same string),
    /// and the hang is in it — the hung lines are shorter, so the list never
    /// takes fewer lines than the same notes laid out flush, and more at
    /// some width (where a line no longer fits).
    func testTheMeasuredHeightIsTheDrawnOne() throws {
        let list = try listText()
        let flush = NSMutableAttributedString(attributedString: list)
        let ruleEnd = (list.string as NSString).range(of: "\n").location + 1
        flush.removeAttribute(.paragraphStyle, range: NSRange(location: ruleEnd, length: flush.length - ruleEnd))
        var hangCostsLines = false
        for width: CGFloat in [496, 336] {
            let view = textView(list, width: width)
            let drawn = ceil(view.layoutManager!.usedRect(for: view.textContainer!).height)
            XCTAssertEqual(BlockHeightMeasurer.exactHeight(text: list, width: width), drawn, "width \(width)")
            let flushHeight = BlockHeightMeasurer.exactHeight(text: flush, width: width)
            XCTAssertGreaterThanOrEqual(drawn, flushHeight, "width \(width)")
            hangCostsLines = hangCostsLines || drawn > flushHeight
        }
        XCTAssertTrue(hangCostsLines, "the measured height holds the hang")
    }

    /// The hang only adds indents: a paragraph style a line already has
    /// (a centred display formula's) keeps everything else.
    func testTheHangKeepsAParagraphsOwnStyle() throws {
        var note = AttributedString("1. One\nx\n")
        let style = NSMutableParagraphStyle()
        style.alignment = .center
        style.tailIndent = -4
        // Through AppKit's dictionary, as `FootnoteHang` does: the typed key
        // warns that NSParagraphStyle is not Sendable.
        note[try XCTUnwrap(note.range(of: "x\n"))]
            .mergeAttributes(try AttributeContainer([.paragraphStyle: style], including: \.appKit))
        FootnoteHang.apply(to: &note, prefixWidth: 10, hang: 16)
        let ns = try NSAttributedString(note, including: \.appKit)
        let first = ns.attribute(.paragraphStyle, at: 0, effectiveRange: nil) as? NSParagraphStyle
        XCTAssertEqual(first?.firstLineHeadIndent, 6)
        XCTAssertEqual(first?.headIndent, 16)
        let kept = ns.attribute(.paragraphStyle, at: 7, effectiveRange: nil) as? NSParagraphStyle
        XCTAssertEqual(kept?.alignment, .center)
        XCTAssertEqual(kept?.tailIndent, -4)
        XCTAssertEqual(kept?.firstLineHeadIndent, 16)
        XCTAssertEqual(kept?.headIndent, 16)
        XCTAssertEqual(style.headIndent, 0, "the style it had is not changed in place")
    }

    /// The hang is what a line's own indents stand on: a line inside a note
    /// that hangs by itself (a list item's marker hang, a code line's
    /// indent — not built inside notes today) keeps its shape, moved to the
    /// note's text edge, never flattened to it.
    func testALinesOwnIndentsStandOnTheHang() throws {
        var note = AttributedString("1. One\n- an item that wraps\nlast\n")
        let item = NSMutableParagraphStyle()
        item.firstLineHeadIndent = 2
        item.headIndent = 12
        note[try XCTUnwrap(note.range(of: "- an item that wraps\n"))]
            .mergeAttributes(try AttributeContainer([.paragraphStyle: item], including: \.appKit))
        FootnoteHang.apply(to: &note, prefixWidth: 10, hang: 16)
        let ns = try NSAttributedString(note, including: \.appKit)
        let moved = ns.attribute(.paragraphStyle, at: 7, effectiveRange: nil) as? NSParagraphStyle
        XCTAssertEqual(moved?.firstLineHeadIndent, 18)
        XCTAssertEqual(moved?.headIndent, 28)
        let plain = ns.attribute(.paragraphStyle, at: (ns.string as NSString).range(of: "last").location,
                                 effectiveRange: nil) as? NSParagraphStyle
        XCTAssertEqual(plain?.firstLineHeadIndent, 16)
        XCTAssertEqual(plain?.headIndent, 16)
        XCTAssertEqual(item.headIndent, 12, "the style it had is not changed in place")
    }
}
