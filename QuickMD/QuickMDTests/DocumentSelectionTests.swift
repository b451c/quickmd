import XCTest
import SwiftUI
import AppKit

/// The document-wide selection model and its copy output (v1.11 S1).
///
/// The model is the whole truth of a selection — views only draw it — so every
/// rule the views rely on is pinned here: ordering, per-row coverage, the
/// atomic-row and multi-click drag rules, and what a copy puts on the
/// pasteboard for every kind of row.
final class DocumentSelectionTests: XCTestCase {

    private func point(_ row: Int, _ offset: Int) -> SelectionPoint {
        SelectionPoint(row: row, offset: offset)
    }

    // MARK: - Ordering / normalisation

    func testPointsOrderByRowThenOffset() {
        XCTAssertLessThan(point(0, 50), point(1, 0))
        XCTAssertLessThan(point(3, 2), point(3, 7))
        XCTAssertFalse(point(3, 7) < point(3, 7))
        XCTAssertEqual([point(2, 0), point(0, 9), point(0, 1)].sorted(),
                       [point(0, 1), point(0, 9), point(2, 0)])
    }

    func testNormalizedOrdersAnUpwardDrag() {
        let upward = DocumentSelection(anchor: point(5, 3), focus: point(2, 8))
        XCTAssertEqual(upward.normalized.start, point(2, 8))
        XCTAssertEqual(upward.normalized.end, point(5, 3))
        // The anchor itself is kept: Shift-click extends from it.
        XCTAssertEqual(upward.anchor, point(5, 3))

        let downward = DocumentSelection(anchor: point(2, 8), focus: point(5, 3))
        XCTAssertEqual(downward.normalized.start, point(2, 8))
        XCTAssertEqual(downward.normalized.end, point(5, 3))
    }

    func testCollapsedSelectionIsEmptyAndCoversNothing() {
        let collapsed = DocumentSelection(collapsedAt: point(4, 10))
        XCTAssertTrue(collapsed.isEmpty)
        XCTAssertNil(collapsed.rowSpan)
        XCTAssertNil(collapsed.range(inRow: 4, rowLength: 100))
        XCTAssertFalse(DocumentSelection(anchor: point(4, 10), focus: point(4, 11)).isEmpty)
    }

    // MARK: - Per-row ranges

    func testRangeWithinOneRow() {
        let selection = DocumentSelection(anchor: point(2, 9), focus: point(2, 4))
        XCTAssertEqual(selection.range(inRow: 2, rowLength: 20), NSRange(location: 4, length: 5))
        XCTAssertNil(selection.range(inRow: 1, rowLength: 20))
        XCTAssertNil(selection.range(inRow: 3, rowLength: 20))
        XCTAssertEqual(selection.rowSpan, 2...2)
    }

    func testRangesAcrossRows() {
        let selection = DocumentSelection(anchor: point(1, 6), focus: point(4, 3))
        XCTAssertNil(selection.range(inRow: 0, rowLength: 10))
        // First row: from the anchor to the row's end.
        XCTAssertEqual(selection.range(inRow: 1, rowLength: 10), NSRange(location: 6, length: 4))
        // Middle rows: whole.
        XCTAssertEqual(selection.range(inRow: 2, rowLength: 7), NSRange(location: 0, length: 7))
        XCTAssertEqual(selection.range(inRow: 3, rowLength: 1), NSRange(location: 0, length: 1))
        // Last row: from its start to the focus.
        XCTAssertEqual(selection.range(inRow: 4, rowLength: 10), NSRange(location: 0, length: 3))
        XCTAssertNil(selection.range(inRow: 5, rowLength: 10))
        XCTAssertEqual(selection.rowSpan, 1...4)
    }

    func testEdgeOffsetsCoverNothingOfTheirRow() {
        // Ends at the very start of row 3 / starts at the very end of row 1.
        let selection = DocumentSelection(anchor: point(1, 10), focus: point(3, 0))
        XCTAssertNil(selection.range(inRow: 1, rowLength: 10))
        XCTAssertEqual(selection.range(inRow: 2, rowLength: 5), NSRange(location: 0, length: 5))
        XCTAssertNil(selection.range(inRow: 3, rowLength: 10))
    }

    func testOffsetsAreClampedToTheRowLength() {
        let selection = DocumentSelection(anchor: point(0, 2), focus: point(0, 999))
        XCTAssertEqual(selection.range(inRow: 0, rowLength: 6), NSRange(location: 2, length: 4))
        XCTAssertNil(selection.range(inRow: 0, rowLength: 0))
        XCTAssertNil(DocumentSelection(anchor: point(0, 50), focus: point(0, 60))
            .range(inRow: 0, rowLength: 10))
    }

    func testAtomicRowIsCoveredWholeOrNotAtAll() {
        // Atomic rows have length 1: before (0) / after (1).
        let through = DocumentSelection(anchor: point(1, 3), focus: point(3, 2))
        XCTAssertEqual(through.range(inRow: 2, rowLength: 1), NSRange(location: 0, length: 1))
        let endsBefore = DocumentSelection(anchor: point(0, 3), focus: point(2, 0))
        XCTAssertNil(endsBefore.range(inRow: 2, rowLength: 1))
        let startsAfter = DocumentSelection(anchor: point(2, 1), focus: point(4, 2))
        XCTAssertNil(startsAfter.range(inRow: 2, rowLength: 1))
    }

    // MARK: - Select all

    func testSelectAllSpansTheDocumentAndAsksOnlyForTheLastRow() {
        var asked: [Int] = []
        let all = DocumentSelection.selectAll(rowCount: 4) { row in
            asked.append(row)
            return 12
        }
        XCTAssertEqual(asked, [3], "a 10K-row ⌘A must not build every row's string")
        XCTAssertEqual(all?.normalized.start, point(0, 0))
        XCTAssertEqual(all?.normalized.end, point(3, 12))
        XCTAssertEqual(all?.range(inRow: 0, rowLength: 40), NSRange(location: 0, length: 40))
        XCTAssertEqual(all?.range(inRow: 3, rowLength: 12), NSRange(location: 0, length: 12))
    }

    func testSelectAllOfAnEmptyDocumentIsNil() {
        XCTAssertNil(DocumentSelection.selectAll(rowCount: 0) { _ in 0 })
    }

    // MARK: - Drag rules

    func testDragFromATextRowIsAnchorToFocus() {
        let selection = DocumentSelection.dragging(from: point(1, 4), anchorIsAtomic: false, to: point(3, 2))
        XCTAssertEqual(selection, DocumentSelection(anchor: point(1, 4), focus: point(3, 2)))
    }

    func testDragStartingInsideAnAtomicRowSelectsItWholeOnceItLeaves() {
        // Downwards: the atomic row is included from its start.
        let down = DocumentSelection.dragging(from: point(2, 1), anchorIsAtomic: true, to: point(4, 5))
        XCTAssertEqual(down.anchor, point(2, 0))
        XCTAssertEqual(down.range(inRow: 2, rowLength: 1), NSRange(location: 0, length: 1))
        // Upwards: included up to its end.
        let up = DocumentSelection.dragging(from: point(2, 0), anchorIsAtomic: true, to: point(0, 3))
        XCTAssertEqual(up.anchor, point(2, 1))
        XCTAssertEqual(up.range(inRow: 2, rowLength: 1), NSRange(location: 0, length: 1))
        // Staying inside: nothing (no per-cell selection, S-D3).
        let inside = DocumentSelection.dragging(from: point(2, 0), anchorIsAtomic: true, to: point(2, 1))
        XCTAssertTrue(inside.isEmpty)
    }

    func testDragAfterMultiClickKeepsTheWholeUnit() {
        let word = (start: point(3, 10), end: point(3, 15))
        // Inside the word: the word.
        XCTAssertEqual(DocumentSelection.extending(unit: word, to: point(3, 12)),
                       DocumentSelection(anchor: point(3, 10), focus: point(3, 15)))
        // Forwards: from the word's start.
        XCTAssertEqual(DocumentSelection.extending(unit: word, to: point(5, 2)),
                       DocumentSelection(anchor: point(3, 10), focus: point(5, 2)))
        // Backwards: from the word's end, so the word stays whole.
        XCTAssertEqual(DocumentSelection.extending(unit: word, to: point(3, 2)),
                       DocumentSelection(anchor: point(3, 15), focus: point(3, 2)))
    }

    // MARK: - Copy builder: text rows

    func testTextRowLosesTheChunkPrefixAndCollapsesParagraphGaps() {
        // A renderer chunk: leading blank lines, paragraphs three newlines apart.
        let chunk = NSAttributedString(string: "\n\nFirst paragraph.\n\n\nSecond one.\n\n")
        let output = DocumentCopyBuilder.build([.text(chunk)])
        XCTAssertEqual(output.plain, "First paragraph.\n\nSecond one.")
    }

    func testTextRowKeepsIndentationAndTrailingSpaces() {
        let chunk = NSAttributedString(string: "\n   - nested item  ")
        XCTAssertEqual(DocumentCopyBuilder.build([.text(chunk)]).plain, "   - nested item  ")
    }

    func testWhitespaceOnlyTextRowContributesNothing() {
        let output = DocumentCopyBuilder.build([.text(NSAttributedString(string: "Para.")),
                                                .text(NSAttributedString(string: "\n \n\n")),
                                                .text(NSAttributedString(string: "Next."))])
        XCTAssertEqual(output.plain, "Para.\n\nNext.")
    }

    func testRealParserChunkCopiesLikeTheSource() {
        let theme = MarkdownTheme.cached(for: .light)
        let blocks = MarkdownBlockParser(theme: theme).parse("First paragraph.\n\nSecond paragraph.\n\n\nThird.")
        let pieces: [SelectionPiece] = blocks.compactMap { block in
            guard case .text(let attributed) = block.content else { return nil }
            return .text(BlockTextConverter.makeNSAttributedString(
                from: attributed, hasInlineMath: false, theme: theme, fontScale: 1, math: .none))
        }
        XCTAssertFalse(pieces.isEmpty)
        XCTAssertEqual(DocumentCopyBuilder.build(pieces).plain,
                       "First paragraph.\n\nSecond paragraph.\n\nThird.")
    }

    func testRowsAreJoinedWithOneBlankLine() {
        let output = DocumentCopyBuilder.build([.text(NSAttributedString(string: "Heading")),
                                                .text(NSAttributedString(string: "\n\nBody.\n"))])
        XCTAssertEqual(output.plain, "Heading\n\nBody.")
    }

    // MARK: - Copy builder: code and atomic rows

    func testCodeIsCopiedVerbatim() {
        let code = NSAttributedString(string: "\nlet a = 1\n\n\n\nlet b = 2\n")
        XCTAssertEqual(DocumentCopyBuilder.build([.code(code)]).plain, "\nlet a = 1\n\n\n\nlet b = 2\n")
    }

    func testTableBecomesTSV() {
        let output = DocumentCopyBuilder.build([.table(headers: ["Name", "Value"],
                                                       rows: [["alpha", "1"], ["beta", "2"]])])
        XCTAssertEqual(output.plain, "Name\tValue\nalpha\t1\nbeta\t2")
    }

    func testHeaderlessAndRaggedTables() {
        XCTAssertEqual(DocumentCopyBuilder.tsv(headers: nil, rows: [["a", "b", "c"], ["d"]]),
                       "a\tb\tc\nd\t\t")
        // A tab or line break inside a cell would split it.
        XCTAssertEqual(DocumentCopyBuilder.tsv(headers: ["H"], rows: [["x\ty\nz"]]),
                       "H\nx y z")
    }

    func testImageCopiesItsAltOrNothing() {
        let output = DocumentCopyBuilder.build([.text(NSAttributedString(string: "Before")),
                                                .image(alt: "A diagram of the pipeline"),
                                                .image(alt: ""),
                                                .text(NSAttributedString(string: "After"))])
        XCTAssertEqual(output.plain, "Before\n\nA diagram of the pipeline\n\nAfter")
    }

    func testDisplayMathAndMermaidCopyTheirSource() {
        let output = DocumentCopyBuilder.build([.displayMath(latex: "E = mc^2"),
                                                .mermaid(source: "graph TD\n  A --> B")])
        XCTAssertEqual(output.plain, "$$\nE = mc^2\n$$\n\n```mermaid\ngraph TD\n  A --> B\n```")
    }

    // MARK: - Copy builder: inline math, RTF

    func testInlineMathAttachmentCopiesAsItsSource() {
        let theme = MarkdownTheme.cached(for: .light)
        let math = MathRendering(inlineImage: { _, _, _ in NSImage(size: NSSize(width: 20, height: 10)) },
                                 displayHeight: { _, _, _ in 0 })
        let converted = BlockTextConverter.makeNSAttributedString(
            from: MarkdownRenderer(theme: theme).renderInline("Area $\\pi r^2$ of a circle"), hasInlineMath: true,
            theme: theme, fontScale: 1, math: math)

        // The converter tags the attachment with its source…
        var tagged: [String] = []
        converted.enumerateAttribute(.qmdInlineMathSource,
                                     in: NSRange(location: 0, length: converted.length)) { value, _, _ in
            if let latex = value as? String { tagged.append(latex) }
        }
        XCTAssertEqual(tagged, ["\\pi r^2"])
        XCTAssertTrue(converted.string.contains("\u{FFFC}"))

        // …and the copy writes `$…$` instead of U+FFFC, in plain AND rich text.
        let output = DocumentCopyBuilder.build([.text(converted)])
        XCTAssertEqual(output.plain, "Area $\\pi r^2$ of a circle")
        XCTAssertEqual(output.rtf.string, output.plain)
        var attachments = 0
        output.rtf.enumerateAttribute(.attachment, in: NSRange(location: 0, length: output.rtf.length)) { value, _, _ in
            if value != nil { attachments += 1 }
        }
        XCTAssertEqual(attachments, 0)
    }

    func testOtherAttachmentsAreDropped() {
        let text = NSMutableAttributedString(string: "a")
        text.append(NSAttributedString(attachment: NSTextAttachment()))
        text.append(NSAttributedString(string: "b"))
        XCTAssertEqual(DocumentCopyBuilder.build([.text(text)]).plain, "ab")
    }

    func testRTFDropsThemeColoursButKeepsFontsAndLinks() {
        let font = NSFont.boldSystemFont(ofSize: 15)
        let link = URL(string: "https://example.com")!
        let text = NSMutableAttributedString(string: "White text on dark", attributes: [
            .foregroundColor: NSColor.white,
            .backgroundColor: NSColor.black,
            .font: font,
        ])
        text.addAttribute(.link, value: link, range: NSRange(location: 0, length: 5))
        let output = DocumentCopyBuilder.build([.text(text)])
        let whole = NSRange(location: 0, length: output.rtf.length)

        var colours = 0
        output.rtf.enumerateAttributes(in: whole) { attributes, _, _ in
            if attributes[.foregroundColor] != nil || attributes[.backgroundColor] != nil { colours += 1 }
        }
        XCTAssertEqual(colours, 0, "pasting a dark-theme selection must not produce white text")
        XCTAssertEqual(output.rtf.attribute(.font, at: 0, effectiveRange: nil) as? NSFont, font)
        XCTAssertEqual(output.rtf.attribute(.link, at: 0, effectiveRange: nil) as? URL, link)
        XCTAssertEqual(output.plain, output.rtf.string)
    }

    // MARK: - Copy builder: sub- and superscripts (#68 T2)

    /// The owner's rule of 2026-12-17: plain text writes a script in
    /// Unicode's forms when its WHOLE run has them (H₂O, 2¹⁰, 10⁻³, 2²ⁿ),
    /// otherwise its bare text ("1st", "xab"); part of a run is written as
    /// the whole one is. RTF carries the base characters as real scripts
    /// (`\super`, `\sub`) in their smaller font, without the window's
    /// move and without the copy's own keys. A code span stays its text.
    func testScriptsCopyInTheirFormsOrBareAndAsRealScriptsInRTF() throws {
        let theme = MarkdownTheme.cached(for: .light)
        let markdown = "Water is H<sub>2</sub>O, the 1<sup>st</sup> one, 2<sup>10</sup>, 10<sup>-3</sup>, "
            + "x<sub>ij</sub>, x<sub>ab</sub>, 2<sup>2<sup>n</sup></sup>, 3<sup>2x</sup> and `H<sub>2</sub>O`."
        let blocks = MarkdownBlockParser(theme: theme).parse(markdown)
        let string = try XCTUnwrap(blocks.first.flatMap { block -> NSAttributedString? in
            guard case .text(let attributed) = block.content else { return nil }
            return BlockTextConverter.makeNSAttributedString(from: attributed, hasInlineMath: false, theme: theme,
                                                             fontScale: 1, math: .none)
        })
        func copy(_ selected: String? = nil, occurrence: Int = 0) -> DocumentCopyOutput {
            var range = NSRange(location: 0, length: string.length)
            if let selected {
                let text = string.string as NSString
                range = text.range(of: selected)
                for _ in 0..<occurrence {
                    range = text.range(of: selected, options: [], range: NSRange(location: NSMaxRange(range),
                                                                                 length: text.length - NSMaxRange(range)))
                }
            }
            let selection = DocumentSelection(anchor: SelectionPoint(row: 0, offset: range.location),
                                              focus: SelectionPoint(row: 0, offset: NSMaxRange(range)))
            return DocumentCopyBuilder.build(parts: SelectionRows.parts(of: selection, blocks: blocks,
                                                                        text: { _ in string }, table: { _ in nil }))
        }
        let whole = copy()
        XCTAssertEqual(whole.plain, "Water is H₂O, the 1st one, 2¹⁰, 10⁻³, xᵢⱼ, xab, 2²ⁿ, 32x and H<sub>2</sub>O.")
        XCTAssertEqual(whole.rtf.string, "Water is H2O, the 1st one, 210, 10-3, xij, xab, 22n, 32x and H<sub>2</sub>O.")
        XCTAssertEqual(copy("H2O").plain, "H₂O")
        XCTAssertEqual(copy("210").plain, "2¹⁰")
        XCTAssertEqual(copy("21").plain, "2¹", "part of a run as the whole run")
        XCTAssertEqual(copy("1st").plain, "1st")
        XCTAssertEqual(copy("xab").plain, "xab", "b has no subscript form")
        XCTAssertEqual(copy("32").plain, "32", "part of a bare run stays bare")

        let rtf = whole.rtf
        let text = rtf.string as NSString
        let body = try XCTUnwrap(rtf.attribute(.font, at: 0, effectiveRange: nil) as? NSFont)
        let places: [(String, Int, Int)] = [("H2O", 1, -1), ("1st", 1, 1), ("1st", 2, 1), ("210", 1, 1),
                                            ("10-3", 2, 1), ("xij", 1, -1), ("xab", 1, -1), ("22n", 2, 1)]
        for (word, offset, level) in places {
            let index = text.range(of: word).location + offset
            XCTAssertEqual(rtf.attribute(.superscript, at: index, effectiveRange: nil) as? Int, level, "\(word) \(offset)")
            let font = try XCTUnwrap(rtf.attribute(.font, at: index, effectiveRange: nil) as? NSFont)
            XCTAssertLessThan(font.pointSize, body.pointSize, word)
        }
        XCTAssertNil(rtf.attribute(.superscript, at: text.range(of: "H2O").location, effectiveRange: nil))
        let span = text.range(of: "H<sub>2</sub>O")
        XCTAssertNil(rtf.attribute(.superscript, at: span.location + 6, effectiveRange: nil), "a code span's text")
        rtf.enumerateAttributes(in: NSRange(location: 0, length: rtf.length)) { attributes, range, _ in
            for key in [NSAttributedString.Key.script, .scriptForm, .baselineOffset] {
                XCTAssertNil(attributes[key], "\(key.rawValue) at \(range)")
            }
        }
        let data = try rtf.data(from: NSRange(location: 0, length: rtf.length),
                                documentAttributes: [.documentType: NSAttributedString.DocumentType.rtf])
        let source = try XCTUnwrap(String(data: data, encoding: .utf8))
        XCTAssertTrue(source.contains("\\super") && source.contains("\\sub"), "RTF's own scripts")
    }

    /// Copy section copies the section's source, tags and all; a code
    /// block copies its text verbatim (no script in it is ever drawn).
    func testCopySectionAndCodeBlocksCopyScriptsAsWritten() throws {
        let theme = MarkdownTheme.cached(for: .light)
        let markdown = "## H<sub>2</sub>O\n\nWater is H<sub>2</sub>O.\n\n```\nx<sup>2</sup>\n```\n\n## Next\n\ntext"
        let blocks = MarkdownBlockParser(theme: theme).parse(markdown)
        let entry = try XCTUnwrap(ToCEntry.entries(of: blocks).first)
        XCTAssertEqual(SectionExtractor.extractSection(from: markdown, entry: entry, blocks: blocks),
                       "## H<sub>2</sub>O\n\nWater is H<sub>2</sub>O.\n\n```\nx<sup>2</sup>\n```")
        let row = try XCTUnwrap(blocks.firstIndex { if case .codeBlock = $0.content { return true }; return false })
        let code = NSAttributedString(string: "x<sup>2</sup>")
        let selection = DocumentSelection(anchor: SelectionPoint(row: row, offset: 0),
                                          focus: SelectionPoint(row: row, offset: code.length))
        let parts = SelectionRows.parts(of: selection, blocks: blocks, text: { _ in code }, table: { _ in nil })
        XCTAssertEqual(DocumentCopyBuilder.build(parts: parts).plain, "x<sup>2</sup>")
    }

    /// A table's cells copy their scripts as plain text writes them (whole
    /// table as TSV, several cells, one cell), and a picture's caption of a
    /// layout table too.
    func testScriptsInTableCellsAndCaptionsCopyInTheirForms() throws {
        let theme = MarkdownTheme.cached(for: .light)
        var table: TableText?
        for block in MarkdownBlockParser(theme: theme).parse("| F | V |\n|---|---|\n| H<sub>2</sub>O | 2<sup>10</sup> |\n") {
            if case .table(let headers, let rows, let alignments, let style) = block.content {
                table = TableTextBuilder.build(headers: headers, rows: rows, alignments: alignments, style: style,
                                               theme: theme, fontScale: 1)
            }
        }
        let built = try XCTUnwrap(table)
        func copied(_ range: NSRange) -> String? {
            SelectionRows.tablePiece(built, covered: range).map { DocumentCopyBuilder.build([$0]).plain }
        }
        let text = built.string.string as NSString
        XCTAssertEqual(copied(NSRange(location: 0, length: text.length)), "F\tV\nH₂O\t2¹⁰")
        let water = text.range(of: "H2O")
        XCTAssertEqual(copied(NSRange(location: water.location, length: text.length - water.location)), "H₂O\t2¹⁰")
        XCTAssertEqual(copied(water), "H₂O")

        let cell = "    <td align=\"center\"><img src=\"a.png\" width=\"64\" alt=\"\"/><br />"
        let captions = ["<table>", "  <tr>", cell + "H<sub>2</sub>O and x<sup>2</sup></td>",
                        cell + "the 1<sup>st</sup> one</td>", "  </tr>", "</table>"].joined(separator: "\n")
        let blocks = MarkdownBlockParser(theme: theme).parse(captions)
        guard case .imageRow(let images)? = blocks.first?.content else { return XCTFail("a row of pictures") }
        XCTAssertEqual(images.compactMap(\.caption).count, 2)
        let whole = DocumentSelection(anchor: SelectionPoint(row: 0, offset: 0), focus: SelectionPoint(row: 0, offset: 1))
        let pieces = SelectionRows.pieces(of: whole, blocks: blocks, text: { _ in nil }, table: { _ in nil })
        let output = DocumentCopyBuilder.build(pieces)
        XCTAssertEqual(output.plain, "H₂O and x²\n\nthe 1st one")
        XCTAssertEqual(output.rtf.attribute(.superscript, at: 1, effectiveRange: nil) as? Int, -1)
    }

    // MARK: - Selection over opaque text backgrounds (inline code chips)

    /// Paints the document selection exactly as `SelfSizingTextView` does
    /// (that class is not compiled into this target).
    private final class SelectionDrawingTextView: NSTextView {
        override func drawBackground(in rect: NSRect) {
            super.drawBackground(in: rect)
            (layoutManager as? DocumentSelectionLayoutManager)?.drawSelection(in: rect, of: self)
        }
    }

    private let chipGray = NSColor(srgbRed: 0.8, green: 0.8, blue: 0.8, alpha: 1)

    /// "plain CHIPCHIP tail", where CHIPCHIP has an opaque background like an
    /// inline `code` run, in a document-configured text view.
    private func chipTextView(appearance: NSAppearance.Name)
        -> (NSTextView, DocumentSelectionLayoutManager, chip: NSRange, plain: NSRange) {
        let textView = SelectionDrawingTextView(frame: NSRect(x: 0, y: 0, width: 400, height: 60))
        textView.appearance = NSAppearance(named: appearance)
        textView.configureForSelfSizing()
        textView.installDocumentSelectionLayoutManager()
        let font = NSFont.systemFont(ofSize: 24)
        let text = NSMutableAttributedString(string: "plain ", attributes: [.font: font])
        let chip = NSRange(location: text.length, length: 8)
        text.append(NSAttributedString(string: "CHIPCHIP", attributes: [.font: font, .backgroundColor: chipGray]))
        text.append(NSAttributedString(string: " tail", attributes: [.font: font]))
        textView.textStorage?.setAttributedString(text)
        return (textView, textView.layoutManager as! DocumentSelectionLayoutManager,
                chip, NSRange(location: 0, length: 1))
    }

    /// Colour of the pixel just inside the top-left corner of `range`'s line
    /// box — background, clear of glyph ink.
    private func backgroundPixel(of range: NSRange, in textView: NSTextView) -> NSColor? {
        guard let layoutManager = textView.layoutManager, let container = textView.textContainer,
              let rep = textView.bitmapImageRepForCachingDisplay(in: textView.bounds) else { return nil }
        textView.cacheDisplay(in: textView.bounds, to: rep)
        let glyphs = layoutManager.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
        let box = layoutManager.boundingRect(forGlyphRange: glyphs, in: container)
        let scale = CGFloat(rep.pixelsWide) / textView.bounds.width
        return rep.colorAt(x: Int((box.minX + 2) * scale), y: Int((box.minY + 1) * scale))?
            .usingColorSpace(.sRGB)
    }

    private func distance(_ a: NSColor?, _ b: NSColor?) -> CGFloat {
        guard let a, let b else { return .infinity }
        return abs(a.redComponent - b.redComponent) + abs(a.greenComponent - b.greenComponent)
            + abs(a.blueComponent - b.blueComponent) + abs(a.alphaComponent - b.alphaComponent)
    }

    func testCoveredCodeChipShowsTheSameSelectionAsPlainText() {
        for appearance in [NSAppearance.Name.aqua, .darkAqua] {
            let (textView, layoutManager, chip, plain) = chipTextView(appearance: appearance)
            let uncoveredChip = backgroundPixel(of: chip, in: textView)
            XCTAssertLessThan(distance(uncoveredChip, chipGray), 0.05, "\(appearance.rawValue): chip background")

            layoutManager.selectionCoveredRange = NSRange(location: 0, length: textView.string.utf16.count)
            let selectedText = backgroundPixel(of: plain, in: textView)
            let selectedChip = backgroundPixel(of: chip, in: textView)
            XCTAssertGreaterThan(distance(selectedText, chipGray), 0.05,
                                 "\(appearance.rawValue): the selection is visible at all")
            XCTAssertLessThan(distance(selectedChip, selectedText), 0.02,
                              "\(appearance.rawValue): a selected chip looks exactly like selected text")

            // Partly covered: only the covered half of the chip changes.
            layoutManager.selectionCoveredRange = NSRange(location: chip.location + 4,
                                                          length: textView.string.utf16.count - chip.location - 4)
            XCTAssertLessThan(distance(backgroundPixel(of: NSRange(location: chip.location, length: 1), in: textView),
                                       chipGray), 0.05, "\(appearance.rawValue): uncovered half")
            XCTAssertLessThan(distance(backgroundPixel(of: NSRange(location: chip.location + 4, length: 1), in: textView),
                                       selectedText), 0.02, "\(appearance.rawValue): covered half")
        }
    }

    func testSearchHighlightStillDrawsOverASelectedChip() {
        let (textView, layoutManager, chip, _) = chipTextView(appearance: .aqua)
        layoutManager.selectionCoveredRange = NSRange(location: 0, length: textView.string.utf16.count)
        let yellow = NSColor(srgbRed: 1, green: 0.85, blue: 0, alpha: 1)
        layoutManager.addTemporaryAttribute(.backgroundColor, value: yellow, forCharacterRange: chip)
        XCTAssertLessThan(distance(backgroundPixel(of: chip, in: textView), yellow), 0.05)
    }

    func testLayoutManagerSwapKeepsTheReadOnlyConfiguration() {
        let textView = NSTextView(frame: NSRect(x: 0, y: 0, width: 200, height: 50))
        textView.configureForSelfSizing()
        textView.installDocumentSelectionLayoutManager()
        XCTAssertTrue(textView.layoutManager is DocumentSelectionLayoutManager)
        XCTAssertFalse(textView.isEditable)
        XCTAssertTrue(textView.isSelectable)
        XCTAssertFalse(textView.allowsUndo)
        XCTAssertFalse(textView.usesFindBar)
        XCTAssertFalse(textView.drawsBackground)
        XCTAssertFalse(textView.isVerticallyResizable)
        XCTAssertEqual(textView.textContainer?.lineFragmentPadding, 0)
        // Idempotent: a second call does not replace it again.
        let installed = textView.layoutManager
        textView.installDocumentSelectionLayoutManager()
        XCTAssertTrue(textView.layoutManager === installed)
    }

    func testSelectionLayoutManagerKeepsLayout() {
        let paragraph = NSAttributedString(string: String(repeating: "Wrapping words in a paragraph. ", count: 30),
                                           attributes: [.font: NSFont.systemFont(ofSize: 15)])
        for width in [180, 333, 640] as [CGFloat] {
            let textView = NSTextView(frame: NSRect(x: 0, y: 0, width: width, height: 10))
            textView.configureForSelfSizing()
            textView.installDocumentSelectionLayoutManager()
            textView.textStorage?.setAttributedString(paragraph)
            guard let layoutManager = textView.layoutManager, let container = textView.textContainer else {
                return XCTFail("no TextKit 1 stack")
            }
            XCTAssertTrue(layoutManager is DocumentSelectionLayoutManager)
            layoutManager.ensureLayout(for: container)
            XCTAssertEqual(ceil(layoutManager.usedRect(for: container).height),
                           BlockHeightMeasurer.exactHeight(text: paragraph, width: width),
                           "width \(width)")
        }
    }

    // MARK: - A wrapped code chip covers its own glyphs only

    /// A test colour for the chips, so a chip pixel cannot be mistaken for
    /// anything else the view draws.
    private let chipRed = NSColor(srgbRed: 1, green: 0, blue: 0, alpha: 1)

    private static let longSpan = "`Screenshot 2026-10-01 at 10.00.00.png and some more words`"

    /// `text` with every `.backgroundColor` run (the inline code chips)
    /// painted `chipRed`, and those runs.
    private func redChips(_ text: NSAttributedString) -> (NSAttributedString, [NSRange]) {
        let result = NSMutableAttributedString(attributedString: text)
        var chips: [NSRange] = []
        text.enumerateAttribute(.backgroundColor, in: NSRange(location: 0, length: text.length)) { value, range, _ in
            guard value != nil else { return }
            result.addAttribute(.backgroundColor, value: chipRed, range: range)
            chips.append(range)
        }
        return (result, chips)
    }

    /// A document-configured text view showing `text` at `width`, as tall as
    /// its text. `selectionLayoutManager: false` keeps AppKit's own layout
    /// manager (the reference for "drawn as AppKit draws it").
    private func laidOut(_ text: NSAttributedString, width: CGFloat, selectionLayoutManager: Bool = true,
                         view: NSTextView? = nil) -> NSTextView {
        let textView = view ?? SelectionDrawingTextView(frame: NSRect(x: 0, y: 0, width: width, height: 10))
        textView.frame = NSRect(x: 0, y: 0, width: width, height: 10)
        textView.configureForSelfSizing()
        if selectionLayoutManager { textView.installDocumentSelectionLayoutManager() }
        textView.textStorage?.setAttributedString(text)
        let layoutManager = textView.layoutManager!, container = textView.textContainer!
        layoutManager.ensureLayout(for: container)
        let height = ceil(max(layoutManager.usedRect(for: container).maxY,
                              layoutManager.extraLineFragmentRect.minY))
        textView.frame = NSRect(x: 0, y: 0, width: width, height: max(height, 1))
        layoutManager.ensureLayout(for: container)
        return textView
    }

    private func drawn(_ view: NSView, backing: Int = 2) -> NSBitmapImageRep {
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(view.bounds.width) * backing,
                                   pixelsHigh: Int(view.bounds.height) * backing, bitsPerSample: 8,
                                   samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                   colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        rep.size = view.bounds.size
        view.cacheDisplay(in: view.bounds, to: rep)
        return rep
    }

    /// `view` drawn at the scale AppKit aligns it to: a windowless view's
    /// backing scale is the HIGHEST of the machine's screens (2 beside a
    /// Retina display; 1 where every screen is 1×: CI's virtual machine, a
    /// Mac with its lid closed on a 1× display). AppKit aligns a one-line
    /// background run to that grid when it lays out; we align it where it is
    /// drawn, to the bitmap's grid. Drawn at 2× on a machine of 1× screens
    /// the two differ by a column at a chip's side (the
    /// views in a window on a 1× screen: 136, 272 and 208 bytes).
    private func drawnAtItsBacking(_ view: NSView) -> NSBitmapImageRep {
        drawn(view, backing: Int(view.convertToBacking(NSSize(width: 1, height: 1)).width))
    }

    private func pixels(_ rep: NSBitmapImageRep) -> Data {
        Data(bytes: rep.bitmapData!, count: rep.bytesPerRow * rep.pixelsHigh)
    }

    /// Per chip, per line fragment it is on: the bounding rect of its glyphs
    /// on that line (view coordinates). What a chip may cover.
    private func glyphRectsPerLine(of chips: [NSRange], in textView: NSTextView) -> [NSRect] {
        let layoutManager = textView.layoutManager!, container = textView.textContainer!
        let origin = textView.textContainerOrigin
        var rects: [NSRect] = []
        for chip in chips {
            let glyphs = layoutManager.glyphRange(forCharacterRange: chip, actualCharacterRange: nil)
            var index = glyphs.location
            while index < NSMaxRange(glyphs) {
                var line = NSRange()
                _ = layoutManager.lineFragmentRect(forGlyphAt: index, effectiveRange: &line)
                let part = NSIntersectionRange(glyphs, line)
                guard part.length > 0 else { break }
                rects.append(layoutManager.boundingRect(forGlyphRange: part, in: container)
                    .offsetBy(dx: origin.x, dy: origin.y))
                index = NSMaxRange(line)
            }
        }
        return rects
    }

    private func isChipPixel(_ color: NSColor?) -> Bool {
        guard let color = color?.usingColorSpace(.sRGB) else { return false }
        return color.alphaComponent > 0.3 && color.redComponent > 0.5
            && color.greenComponent < 0.35 && color.blueComponent < 0.35
    }

    /// Every chip pixel lies inside the glyph rects of its line (half a point
    /// of slack for the edge pixels), every line a chip is on has chip
    /// pixels, and at least one chip wraps. Returns the stray pixel count.
    /// `onEveryLine: false` skips the last check, for runs another fill
    /// covers in part (a search match over a chip).
    @discardableResult
    private func assertChipsCoverTheirGlyphsOnly(_ textView: NSTextView, chips: [NSRange], _ name: String,
                                                 marks: ((NSColor?) -> Bool)? = nil, onEveryLine: Bool = true,
                                                 file: StaticString = #filePath, line: UInt = #line) -> Int {
        let isChipPixel = marks ?? self.isChipPixel
        let allowed = glyphRectsPerLine(of: chips, in: textView)
        XCTAssertGreaterThan(allowed.count, chips.count, "\(name): a chip wraps", file: file, line: line)
        let rep = drawn(textView)
        let scale = CGFloat(rep.pixelsWide) / textView.bounds.width
        var stray = 0
        for y in 0..<rep.pixelsHigh {
            for x in 0..<rep.pixelsWide where isChipPixel(rep.colorAt(x: x, y: y)) {
                let point = NSPoint(x: (CGFloat(x) + 0.5) / scale, y: (CGFloat(y) + 0.5) / scale)
                if !allowed.contains(where: { $0.insetBy(dx: -0.5, dy: -0.5).contains(point) }) { stray += 1 }
            }
        }
        XCTAssertEqual(stray, 0, "\(name): chip pixels outside the chip's glyphs", file: file, line: line)
        for rect in allowed where onEveryLine {
            XCTAssertTrue(isChipPixel(rep.colorAt(x: Int((rect.minX + 1.5) * scale), y: Int((rect.minY + 1) * scale))),
                          "\(name): the chip is drawn on its line at \(rect)", file: file, line: line)
        }
        return stray
    }

    func testAWrappedCodeChipCoversItsGlyphsOnlyInEveryTextKind() throws {
        for theme in [MarkdownTheme.cached(for: .light), .cached(for: .dark)] {
            let renderer = MarkdownRenderer(theme: theme)
            var kinds: [(String, AttributedString)] = [
                ("paragraph", renderer.render("A paragraph with a long code span \(Self.longSpan) that wraps.")),
                ("bullet item", renderer.render("- An item with \(Self.longSpan) under its hang.")),
                ("ordered item", renderer.render("1. An ordered item with \(Self.longSpan) in it.")),
                ("task item", renderer.render("- [ ] A task with \(Self.longSpan) in it.")),
                ("quote", renderer.renderQuotedBody("A quote with \(Self.longSpan) here.")),
                ("heading", renderer.renderHeader("A heading with \(Self.longSpan)", level: 3)),
            ]
            // Definition lists and the footnote list are `.text` blocks the
            // parser builds.
            let parsed = MarkdownBlockParser(theme: theme).parse(
                "Term\n: A definition with \(Self.longSpan) in it.\n\nNote[^n].\n\n[^n]: A footnote with \(Self.longSpan) in it.\n")
            for block in parsed {
                if case .text(let text) = block.content, text.runs.contains(where: {
                    $0[AttributeScopes.AppKitAttributes.BackgroundColorAttribute.self] != nil
                }) { kinds.append(("parsed text block \(block.id)", text)) }
            }
            XCTAssertEqual(kinds.count, 8, "definition list and footnote list found")
            for (name, attributed) in kinds {
                let (text, chips) = redChips(try NSAttributedString(attributed, including: \.appKit))
                XCTAssertFalse(chips.isEmpty, "\(name): has a chip")
                let label = "\(name) (\(theme.isDark ? "dark" : "light"))"
                for width: CGFloat in [260, 330] {
                    assertChipsCoverTheirGlyphsOnly(laidOut(text, width: width), chips: chips, "\(label) at \(width)")
                }
            }
        }
    }

    func testAWrappedCodeChipInATableCellCoversItsGlyphsOnly() throws {
        let theme = MarkdownTheme.cached(for: .light)
        var table: TableText?
        for block in MarkdownBlockParser(theme: theme).parse("| Column | Other |\n|---|---|\n| A cell with \(Self.longSpan) | x |\n") {
            if case .table(let headers, let rows, let alignments, let style) = block.content {
                table = TableTextBuilder.build(headers: headers, rows: rows, alignments: alignments, style: style,
                                               theme: theme, fontScale: 1)
            }
        }
        let built = try XCTUnwrap(table)
        let (text, chips) = redChips(built.string)
        XCTAssertFalse(chips.isEmpty)
        let view = laidOut(text, width: 420, view: DocumentCellTextView(frame: .zero))
        view.frame.size.height = TableTextBuilder.tableHeight(layoutManager: view.layoutManager!,
                                                              container: view.textContainer!)
        assertChipsCoverTheirGlyphsOnly(view, chips: chips, "table cell")
    }

    /// A chip on one line is drawn exactly as AppKit draws it (same pixels),
    /// alone and next to a wrapped one; selected or not. Drawn at the scale
    /// AppKit aligns the view to (`drawnAtItsBacking`), whatever the
    /// machine's screens.
    func testAOneLineCodeChipIsDrawnAsAppKitDrawsIt() throws {
        let renderer = MarkdownRenderer(theme: .cached(for: .light))
        for markdown in ["Plain `short` span and `another one` here.",
                         "- An item with `short` and `x` chips.",
                         "### A `code` heading"] {
            let text = try NSAttributedString(renderer.render(markdown), including: \.appKit)
            let ours = drawnAtItsBacking(laidOut(text, width: 400))
            let appKit = drawnAtItsBacking(laidOut(text, width: 400, selectionLayoutManager: false))
            XCTAssertEqual(pixels(ours), pixels(appKit), markdown)
        }
    }

    /// The selection still shows through a wrapped chip (its rects are cut
    /// out of the chip on both lines), and nothing of the chip spills.
    func testASelectedWrappedChipShowsTheSelectionOnBothLines() throws {
        let renderer = MarkdownRenderer(theme: .cached(for: .light))
        let (text, chips) = redChips(try NSAttributedString(
            renderer.render("- An item with \(Self.longSpan) under its hang."), including: \.appKit))
        let view = laidOut(text, width: 260)
        let layoutManager = try XCTUnwrap(view.layoutManager as? DocumentSelectionLayoutManager)
        layoutManager.selectionCoveredRange = NSRange(location: 0, length: text.length)
        let rep = drawn(view)
        let scale = CGFloat(rep.pixelsWide) / view.bounds.width
        let lines = glyphRectsPerLine(of: chips, in: view)
        XCTAssertGreaterThan(lines.count, 1)
        for rect in lines {
            XCTAssertFalse(isChipPixel(rep.colorAt(x: Int((rect.minX + 1.5) * scale), y: Int((rect.minY + 1) * scale))),
                           "selected chip line at \(rect) shows the selection")
        }
    }

    // MARK: - A wrapped search match covers its own glyphs only

    private static let phrase = "jumps over the lazy dog while the band plays on"

    /// A search highlight pixel: the yellow of a match or the orange of the
    /// focused one (opaque enough, warm, no blue; glyph ink is dark).
    private func isHighlightPixel(_ color: NSColor?) -> Bool {
        guard let color = color?.usingColorSpace(.sRGB) else { return false }
        return color.alphaComponent > 0.3 && color.redComponent > 0.6
            && color.greenComponent > 0.3 && color.blueComponent < 0.3
    }

    /// `text` laid out at `width` with `phrase` highlighted as the find bar
    /// does it (`applyNSSearchHighlight`), the first match focused or not.
    private func searched(_ text: NSAttributedString, width: CGFloat, focused: Int?, appearance: NSAppearance.Name,
                          term: String = phrase, selectionLayoutManager: Bool = true,
                          view: NSTextView? = nil) -> (NSTextView, [NSRange]) {
        let textView = laidOut(text, width: width, selectionLayoutManager: selectionLayoutManager, view: view)
        textView.appearance = NSAppearance(named: appearance)
        applyNSSearchHighlight(in: textView, term: term, focusedOccurrence: focused)
        return (textView, searchMatchRanges(in: textView.string, term: term))
    }

    /// The find bar's highlight of a match that wraps (also the focused
    /// match's orange) covers the match's glyphs on each line, in every text
    /// kind, never the column up to its edges (the rule of a wrapped code chip).
    func testAWrappedSearchMatchCoversItsGlyphsOnly() throws {
        let theme = MarkdownTheme.cached(for: .light)
        let renderer = MarkdownRenderer(theme: theme)
        let kinds: [(String, AttributedString)] = [
            ("paragraph", renderer.render("The quick brown fox \(Self.phrase) and on.")),
            ("bullet item", renderer.render("- An item where the fox \(Self.phrase) under its hang.")),
            ("quote", renderer.renderQuotedBody("A quote where the fox \(Self.phrase) here.")),
            ("heading", renderer.renderHeader("The fox \(Self.phrase)", level: 3)),
            ("code chip", renderer.render("A chip `\(Self.phrase)` in a line.")),
        ]
        for (name, attributed) in kinds {
            let text = try NSAttributedString(attributed, including: \.appKit)
            for appearance in [NSAppearance.Name.aqua, .darkAqua] {
                for focused in [nil, 0] as [Int?] {
                    for width: CGFloat in [180, 240] {
                        let (view, matches) = searched(text, width: width, focused: focused, appearance: appearance)
                        XCTAssertEqual(matches.count, 1, name)
                        assertChipsCoverTheirGlyphsOnly(view, chips: matches,
                                                        "\(name) \(appearance.rawValue) focused \(focused != nil) at \(width)",
                                                        marks: isHighlightPixel)
                    }
                }
            }
        }
    }

    func testAWrappedSearchMatchInATableCellCoversItsGlyphsOnly() throws {
        let theme = MarkdownTheme.cached(for: .light)
        var table: TableText?
        for block in MarkdownBlockParser(theme: theme).parse("| Column | Other |\n|---|---|\n| The fox \(Self.phrase) | x |\n") {
            if case .table(let headers, let rows, let alignments, let style) = block.content {
                table = TableTextBuilder.build(headers: headers, rows: rows, alignments: alignments, style: style,
                                               theme: theme, fontScale: 1)
            }
        }
        let built = try XCTUnwrap(table)
        let (view, matches) = searched(built.string, width: 420, focused: 0, appearance: .aqua,
                                       view: DocumentCellTextView(frame: .zero))
        view.frame.size.height = TableTextBuilder.tableHeight(layoutManager: view.layoutManager!,
                                                              container: view.textContainer!)
        XCTAssertEqual(matches.count, 1)
        assertChipsCoverTheirGlyphsOnly(view, chips: matches, "table cell", marks: isHighlightPixel)
    }

    /// A match inside a wrapped code chip, running into one or out of one:
    /// where the match lies its highlight is the fill (AppKit draws it
    /// instead of the chip), so the match covers its own glyphs on each line
    /// and the chip's rest covers the chip's glyphs; neither runs to the
    /// column's edges. (Without this rule a highlight was drawn with AppKit's rects,
    /// in a chip too.)
    func testASearchMatchInOrAcrossAWrappedChipCoversItsGlyphsOnly() throws {
        let markdown = "Some plain words `inside a code chip that runs on and on` and words after it."
        for theme in [MarkdownTheme.cached(for: .light), .cached(for: .dark)] {
            let (text, chips) = redChips(try NSAttributedString(MarkdownRenderer(theme: theme).render(markdown),
                                                                including: \.appKit))
            XCTAssertEqual(chips.count, 1)
            for term in ["a code chip that runs on", "plain words inside a code chip that",
                         "chip that runs on and on and words after"] {
                for focused in [nil, 0] as [Int?] {
                    for width: CGFloat in [150, 200] {
                        let (view, matches) = searched(text, width: width, focused: focused,
                                                       appearance: theme.isDark ? .darkAqua : .aqua, term: term)
                        let name = "\(theme.isDark ? "dark" : "light") \u{201C}\(term)\u{201D} focused \(focused != nil) at \(width)"
                        XCTAssertEqual(matches.count, 1, name)
                        XCTAssertGreaterThan(NSIntersectionRange(matches[0], chips[0]).length, 0, name)
                        assertChipsCoverTheirGlyphsOnly(view, chips: matches, name, marks: isHighlightPixel)
                        // The chip's red, never the focused match's orange
                        // over the glyphs' ink (its green is half its red).
                        assertChipsCoverTheirGlyphsOnly(view, chips: chips, "\(name): the chip", marks: { color in
                            guard let color = color?.usingColorSpace(.sRGB) else { return false }
                            return color.alphaComponent > 0.3 && color.redComponent > 0.5
                                && color.greenComponent < 0.25 * color.redComponent
                                && color.blueComponent < 0.25 * color.redComponent
                        }, onEveryLine: false)
                    }
                }
            }
        }
    }

    /// A match across a `<br>` (the break counts as the query's space)
    /// is highlighted under its words on both lines: never from the first
    /// line's last word to the column's right edge, which is where AppKit
    /// puts the line break's own rect (as it does for a selected line end).
    /// The same for a match on ONE line that ends with the break (a query
    /// ending with a space). Every text kind and a table cell, light and
    /// dark, focused or not; a match of the break alone draws nothing.
    func testAMatchAcrossALineBreakCoversItsWordsOnly() throws {
        let theme = MarkdownTheme.cached(for: .light)
        let renderer = MarkdownRenderer(theme: theme)
        let line = "A line where findme<br>acrossbreak sits"
        var cell: NSAttributedString?
        for block in MarkdownBlockParser(theme: theme).parse("| Column | Other |\n|---|---|\n| \(line) | x |\n") {
            if case .table(let headers, let rows, let alignments, let style) = block.content {
                cell = TableTextBuilder.build(headers: headers, rows: rows, alignments: alignments, style: style,
                                              theme: theme, fontScale: 1).string
            }
        }
        let kinds: [(String, NSAttributedString)] = [
            ("paragraph", try NSAttributedString(renderer.render(line), including: \.appKit)),
            ("bullet item", try NSAttributedString(renderer.render("- \(line)"), including: \.appKit)),
            ("quote", try NSAttributedString(renderer.renderQuotedBody(line), including: \.appKit)),
            ("heading", try NSAttributedString(renderer.renderHeader(line, level: 3), including: \.appKit)),
            ("table cell", try XCTUnwrap(cell)),
        ]
        let terms = [("findme acrossbreak", ["findme", "acrossbreak"]), ("where findme ", ["where findme"])]
        for (name, text) in kinds {
            for appearance in [NSAppearance.Name.aqua, .darkAqua] {
                for focused in [nil, 0] as [Int?] {
                    for (term, shown) in terms {
                        let tag = "\(name) \(appearance.rawValue) focused \(focused != nil) \u{201C}\(term)\u{201D}"
                        let cellView = name == "table cell" ? DocumentCellTextView(frame: .zero) : nil
                        let (view, matches) = searched(text, width: 520, focused: focused, appearance: appearance,
                                                       term: term, view: cellView)
                        if cellView != nil {
                            view.frame.size.height = TableTextBuilder.tableHeight(layoutManager: view.layoutManager!,
                                                                                  container: view.textContainer!)
                        }
                        XCTAssertEqual(matches.count, 1, tag)
                        let string = view.string as NSString
                        assertHighlightCovers(shown.map { string.range(of: $0) }, in: view, tag)
                    }
                }
            }
        }
        // A match that is the break alone (a query of the pasted break
        // itself; a query of spaces never matches one): no ink to cover.
        let bare = try NSAttributedString(renderer.render("findme<br>acrossbreak"), including: \.appKit)
        let (view, matches) = searched(bare, width: 520, focused: 0, appearance: .aqua,
                                       term: MarkdownRenderer.lineBreak)
        XCTAssertEqual(matches.count, 1)
        let rep = drawn(view)
        var highlighted = 0
        for y in 0..<rep.pixelsHigh {
            for x in 0..<rep.pixelsWide where isHighlightPixel(rep.colorAt(x: x, y: y)) { highlighted += 1 }
        }
        XCTAssertEqual(highlighted, 0, "a break alone draws no highlight")
    }

    /// Every highlight pixel of `view` lies on the glyphs of `parts` (one
    /// part per line, half a point of slack), and every part is highlighted.
    private func assertHighlightCovers(_ parts: [NSRange], in view: NSTextView, _ tag: String,
                                       file: StaticString = #filePath, line: UInt = #line) {
        let allowed = glyphRectsPerLine(of: parts, in: view)
        XCTAssertEqual(allowed.count, parts.count, "\(tag): one part per line", file: file, line: line)
        guard allowed.count == parts.count else { return }
        for (above, below) in zip(allowed, allowed.dropFirst()) {
            XCTAssertGreaterThan(below.minY, above.maxY - 1, "\(tag): a line each", file: file, line: line)
        }
        let rep = drawn(view)
        let scale = CGFloat(rep.pixelsWide) / view.bounds.width
        var stray = 0
        for y in 0..<rep.pixelsHigh {
            for x in 0..<rep.pixelsWide where isHighlightPixel(rep.colorAt(x: x, y: y)) {
                let point = NSPoint(x: (CGFloat(x) + 0.5) / scale, y: (CGFloat(y) + 0.5) / scale)
                if !allowed.contains(where: { $0.insetBy(dx: -0.5, dy: -0.5).contains(point) }) { stray += 1 }
            }
        }
        XCTAssertEqual(stray, 0, "\(tag): highlight outside the words", file: file, line: line)
        for rect in allowed {
            let inside = rep.colorAt(x: Int((rect.minX + 1.5) * scale), y: Int((rect.minY + 1) * scale))
            XCTAssertTrue(isHighlightPixel(inside), "\(tag): highlighted on its line at \(rect)", file: file, line: line)
        }
    }

    /// A match on one line is drawn exactly as AppKit draws it, focused or
    /// not; at the scale AppKit aligns the view to (`drawnAtItsBacking`).
    /// Several lead-ins, so that some match starts and ends inside a point
    /// (with "Before" alone both sides fell where whole points and half
    /// points round alike, and a wrong scale passed).
    func testAOneLineSearchMatchIsDrawnAsAppKitDrawsIt() throws {
        for lead in ["Before", "Just before", "iii before", "Wm before"] {
            let text = try NSAttributedString(MarkdownRenderer(theme: .cached(for: .light))
                .render("\(lead) \(Self.phrase), `code` after."), including: \.appKit)
            for focused in [nil, 0] as [Int?] {
                let ours = searched(text, width: 600, focused: focused, appearance: .aqua).0
                let appKit = searched(text, width: 600, focused: focused, appearance: .aqua,
                                      selectionLayoutManager: false).0
                XCTAssertEqual(glyphRectsPerLine(of: searchMatchRanges(in: ours.string, term: Self.phrase),
                                                 in: ours).count, 1)
                XCTAssertEqual(pixels(drawnAtItsBacking(ours)), pixels(drawnAtItsBacking(appKit)),
                               "\(lead), focused \(focused != nil)")
            }
        }
    }

    /// Over a selection the wrapped match still draws on top, on both lines,
    /// and nothing of it spills.
    func testASelectedWrappedSearchMatchStaysOnTopOnBothLines() throws {
        let text = try NSAttributedString(MarkdownRenderer(theme: .cached(for: .light))
            .render("- An item where the fox \(Self.phrase) under its hang."), including: \.appKit)
        // The focused match: its orange is opaque, so it reads the same over
        // the selection (the translucent yellow mixes with it).
        let (view, matches) = searched(text, width: 180, focused: 0, appearance: .aqua)
        let layoutManager = try XCTUnwrap(view.layoutManager as? DocumentSelectionLayoutManager)
        layoutManager.selectionCoveredRange = NSRange(location: 0, length: text.length)
        assertChipsCoverTheirGlyphsOnly(view, chips: matches, "selected", marks: isHighlightPixel)
    }

    // MARK: - Autoscroll at the screen edge

    func testScreenEdgeZoneOnlyWhereTheClipTouchesTheScreen() {
        let screen = NSRect(x: 0, y: 0, width: 1440, height: 900)
        // Full screen: clip from y 0 to 860 (title/search bar above it).
        let fullScreenClip = NSRect(x: 0, y: 0, width: 1440, height: 860)
        XCTAssertEqual(SelectionAutoscroll.screenEdgeDirection(clipOnScreen: fullScreenClip, screenFrame: screen,
                                                               pointer: NSPoint(x: 500, y: 0)), 1)
        XCTAssertEqual(SelectionAutoscroll.screenEdgeDirection(clipOnScreen: fullScreenClip, screenFrame: screen,
                                                               pointer: NSPoint(x: 500, y: 5)), 1)
        XCTAssertNil(SelectionAutoscroll.screenEdgeDirection(clipOnScreen: fullScreenClip, screenFrame: screen,
                                                             pointer: NSPoint(x: 500, y: 7)))
        // The top of this clip is not the screen's top: no zone there.
        XCTAssertNil(SelectionAutoscroll.screenEdgeDirection(clipOnScreen: fullScreenClip, screenFrame: screen,
                                                             pointer: NSPoint(x: 500, y: 858)))
        // A clip whose top touches the screen top (within the 2 pt tolerance).
        let topClip = NSRect(x: 0, y: 200, width: 800, height: 699)
        XCTAssertEqual(SelectionAutoscroll.screenEdgeDirection(clipOnScreen: topClip, screenFrame: screen,
                                                               pointer: NSPoint(x: 10, y: 896)), -1)
        // An ordinary window in the middle of the screen: strictly-outside only.
        let floating = NSRect(x: 100, y: 100, width: 800, height: 600)
        XCTAssertNil(SelectionAutoscroll.screenEdgeDirection(clipOnScreen: floating, screenFrame: screen,
                                                             pointer: NSPoint(x: 300, y: 101)))
        XCTAssertNil(SelectionAutoscroll.screenEdgeDirection(clipOnScreen: floating, screenFrame: screen,
                                                             pointer: NSPoint(x: 300, y: 699)))
    }

    // MARK: - Clipboard + toast text

    func testSummaryCountsCharactersAndWords() {
        let english = Locale(identifier: "en_US")
        XCTAssertEqual(DocumentClipboard.summary(for: "a", locale: english), "Copied 1 character")
        // One word says nothing the character count did not.
        XCTAssertEqual(DocumentClipboard.summary(for: "hello", locale: english), "Copied 5 characters")
        XCTAssertEqual(DocumentClipboard.summary(for: "hello world", locale: english),
                       "Copied 11 characters \u{00B7} 2 words")
        // Characters are Characters: "é" (e + combining accent) and a flag are one each.
        XCTAssertEqual(DocumentClipboard.summary(for: "e\u{301}\u{1F1F5}\u{1F1F1}", locale: english),
                       "Copied 2 characters")
        // Words are whitespace-separated tokens, newlines and tabs included.
        XCTAssertEqual(DocumentClipboard.summary(for: "one\ttwo\n\nthree", locale: english),
                       "Copied 14 characters \u{00B7} 3 words")
    }

    func testSummaryUsesTheLocalesGrouping() {
        let text = String(repeating: "abcd ", count: 300)  // 1 500 characters, 300 words
        XCTAssertEqual(DocumentClipboard.summary(for: text, locale: Locale(identifier: "en_US")),
                       "Copied 1,500 characters \u{00B7} 300 words")
        XCTAssertEqual(DocumentClipboard.summary(for: text, locale: Locale(identifier: "de_DE")),
                       "Copied 1.500 characters \u{00B7} 300 words")
    }

    func testClipboardWritesPlainAndRTFInOneTransaction() {
        let pasteboard = NSPasteboard(name: NSPasteboard.Name("pl.falami.studio.QuickMD.tests.\(UUID().uuidString)"))
        defer { pasteboard.releaseGlobally() }
        let rich = NSAttributedString(string: "Copied text", attributes: [.font: NSFont.systemFont(ofSize: 13)])
        let toast = DocumentClipboard.write(plain: "Copied text", rtf: rich, to: pasteboard)
        XCTAssertEqual(toast, DocumentClipboard.summary(for: "Copied text"))
        XCTAssertEqual(pasteboard.string(forType: .string), "Copied text")
        let rtf = pasteboard.data(forType: .rtf)
        XCTAssertNotNil(rtf)
        if let rtf {
            let decoded = NSAttributedString(rtf: rtf, documentAttributes: nil)
            XCTAssertEqual(decoded?.string, "Copied text")
        }
    }

    // MARK: - Every copy action's toast (S-D9)

    func testPlainOnlyWriteDeclaresNoRTF() {
        // Copy Markdown, Copy section and the code button write plain text only.
        let pasteboard = NSPasteboard(name: NSPasteboard.Name("pl.falami.studio.QuickMD.tests.\(UUID().uuidString)"))
        defer { pasteboard.releaseGlobally() }
        let source = "# Title\n\nSome **bold** text.\n"
        let toast = DocumentClipboard.write(plain: source, rtf: nil, to: pasteboard)
        XCTAssertEqual(pasteboard.string(forType: .string), source)
        XCTAssertNil(pasteboard.data(forType: .rtf))
        // (AppKit adds the legacy NSStringPboardType alias itself — only RTF matters.)
        XCTAssertFalse((pasteboard.types ?? []).contains(.rtf))
        XCTAssertEqual(toast, DocumentClipboard.summary(for: source))
    }

    func testSummaryForSourceCopies() {
        let english = Locale(identifier: "en_US")
        // A one-word code block: the word count says nothing, so it is left out.
        XCTAssertEqual(DocumentClipboard.summary(for: "ls", locale: english), "Copied 2 characters")
        // Markdown source counts its markup characters too — it is what was copied.
        XCTAssertEqual(DocumentClipboard.summary(for: "# Title\n\nSome **bold** text.", locale: english),
                       "Copied 28 characters \u{00B7} 5 words")
        XCTAssertEqual(DocumentClipboard.summary(for: "", locale: english), "Copied 0 characters")
    }

    // MARK: - Double- and triple-click in the space between two blocks

    /// A double-click in the gap between two blocks acts where a single click
    /// there lands: the upper half on the end of the row above, the lower
    /// half on the start of the row below. It selects the word there (the
    /// paragraph with a triple-click), as a text view selects the word next to
    /// its insertion point — it never just collapses the selection.
    func testAMultiClickInAGapSelectsTheWordAtTheRowsEnd() {
        func unit(_ string: String, atBoundary offset: Int, _ granularity: NSSelectionGranularity) -> String? {
            let textView = NSTextView()
            textView.configureForSelfSizing()
            textView.string = string
            guard let index = SelectionRows.multiClickIndex(atRowBoundary: offset,
                                                            in: textView.string as NSString) else { return nil }
            let range = textView.selectionRange(forProposedRange: NSRange(location: index, length: 0),
                                                granularity: granularity)
            return (textView.string as NSString).substring(with: range)
        }
        let row = "Paragraph above the gap ends here."
        let end = (row as NSString).length
        XCTAssertEqual(unit(row, atBoundary: end, .selectByWord), ".")
        XCTAssertEqual(unit("A row ending in a word", atBoundary: 22, .selectByWord), "word")
        XCTAssertEqual(unit("First word of the row below", atBoundary: 0, .selectByWord), "First")
        XCTAssertEqual(unit("Line one\nline two", atBoundary: 17, .selectByParagraph), "line two")
        // A table's string ends in a cell's line break: the cell's last word.
        XCTAssertEqual(unit("a\tb\nc\tlast\n", atBoundary: 11, .selectByWord), "last")
        XCTAssertNil(SelectionRows.multiClickIndex(atRowBoundary: 0, in: ""))
        XCTAssertEqual(SelectionRows.multiClickIndex(atRowBoundary: 3, in: "x\n\n"), 0)
    }

    // MARK: - Auto-copy decision (S-D10)

    private func selection(_ from: Int, _ to: Int) -> DocumentSelection {
        DocumentSelection(anchor: SelectionPoint(row: 0, offset: from), focus: SelectionPoint(row: 0, offset: to))
    }

    func testMouseGestureClassification() {
        XCTAssertEqual(SelectionChange.mouseGesture(isExtending: false, isMultiClick: false, dragged: false), .click)
        XCTAssertEqual(SelectionChange.mouseGesture(isExtending: false, isMultiClick: false, dragged: true), .drag)
        XCTAssertEqual(SelectionChange.mouseGesture(isExtending: false, isMultiClick: true, dragged: false), .multiClick)
        // A drag after a double/triple click is still that multi-click.
        XCTAssertEqual(SelectionChange.mouseGesture(isExtending: false, isMultiClick: true, dragged: true), .multiClick)
        // Shift wins: Shift-click and Shift-drag extend.
        XCTAssertEqual(SelectionChange.mouseGesture(isExtending: true, isMultiClick: false, dragged: false), .shiftClick)
        XCTAssertEqual(SelectionChange.mouseGesture(isExtending: true, isMultiClick: false, dragged: true), .shiftClick)
    }

    func testGestureEndsCopyANonEmptySelectionWhenEnabled() {
        for change in [SelectionChange.drag, .multiClick, .shiftClick, .selectAll] {
            XCTAssertTrue(SelectionAutoCopy.shouldCopy(after: change, selection: selection(0, 5), enabled: true),
                          "\(change)")
            // Backwards (upward drag) is just as non-empty.
            XCTAssertTrue(SelectionAutoCopy.shouldCopy(after: change, selection: selection(5, 0), enabled: true),
                          "\(change)")
        }
    }

    func testAutoCopyNeverFiresWhenOffEmptyOrNotAGesture() {
        let all: [SelectionChange] = [.drag, .multiClick, .shiftClick, .selectAll, .click, .programmatic]
        for change in all {
            // Off (the default).
            XCTAssertFalse(SelectionAutoCopy.shouldCopy(after: change, selection: selection(0, 5), enabled: false))
            // Nothing selected: a click in a gap, a drag that stayed inside an
            // atomic row, ⌘A on an empty document.
            XCTAssertFalse(SelectionAutoCopy.shouldCopy(after: change, selection: selection(3, 3), enabled: true))
            XCTAssertFalse(SelectionAutoCopy.shouldCopy(after: change, selection: nil, enabled: true))
        }
        // Not the reader's doing, or no selection made.
        XCTAssertFalse(SelectionAutoCopy.shouldCopy(after: .programmatic, selection: selection(0, 5), enabled: true))
        XCTAssertFalse(SelectionAutoCopy.shouldCopy(after: .click, selection: selection(0, 5), enabled: true))
    }

    func testAutoCopySettingDefaultsToOff() throws {
        let suite = try TemporaryDefaults("AutoCopy")
        defer { suite.remove() }
        let defaults = suite.defaults
        XCTAssertFalse(SelectionAutoCopy.isEnabled(in: defaults))
        defaults.set(true, forKey: SelectionAutoCopy.defaultsKey)
        XCTAssertTrue(SelectionAutoCopy.isEnabled(in: defaults))
        XCTAssertEqual(SelectionAutoCopy.defaultsKey, "autoCopySelection")
    }
}

// MARK: - Registry: several views attached to one row (E2E 2026-11-11)

extension DocumentSelectionTests {

    private final class FakeView {
        var inTable: Bool
        init(inTable: Bool) { self.inTable = inTable }
    }

    /// With a visible window, more than one hosting view can be attached to a
    /// row's block id at once (a queued cell still holding the row, a cell
    /// prepared ahead of the scroll). Until 1.15 the registry kept ONE view
    /// per id: the last to attach won, and when it left (dismantled, freed,
    /// or simply not in the table) the view on screen was lost for good — its
    /// `attachSelection` short-circuits on an unchanged id — so its link
    /// clicks went nowhere ("reg none" in the E2E log) and the selection fell
    /// back to the whole row. Every order must leave the view ON DISPLAY
    /// findable. (`SelectionController` asks `displayed(for:where:)` with
    /// "in this table, visible, mine"; `inTable` stands in for that here.)
    func testEveryAttachedViewOfARowStaysFindable() {
        var registry = AttachedViewRegistry<FakeView>()
        func displayed() -> FakeView? { registry.displayed(for: "text-4") { $0.inTable } }

        // 1. The shown view attaches, then a view OUTSIDE the table (a queued
        //    cell) attaches to the same row.
        let shown = FakeView(inTable: true)
        registry.add(shown, for: "text-4")
        let queued = FakeView(inTable: false)
        registry.add(queued, for: "text-4")
        XCTAssertTrue(displayed() === shown, "a queued view does not hide it")

        // 2. A second shown view attaches (it wins), then leaves.
        let other = FakeView(inTable: true)
        registry.add(other, for: "text-4")
        XCTAssertTrue(displayed() === other, "the latest shown one wins")
        other.inTable = false
        registry.remove(other, for: "text-4")
        XCTAssertTrue(displayed() === shown, "its leaving keeps the shown one")

        // 3. One attaches and is freed without leaving.
        do {
            let transient = FakeView(inTable: true)
            registry.add(transient, for: "text-4")
            XCTAssertTrue(displayed() === transient)
        }
        XCTAssertTrue(displayed() === shown, "a freed view keeps it too")

        // 4. Other order: the shown view attaches LAST; the earlier one leaves.
        registry.remove(queued, for: "text-4")
        let later = FakeView(inTable: true)
        registry.add(later, for: "text-4")
        shown.inTable = false
        registry.remove(shown, for: "text-4")
        XCTAssertTrue(displayed() === later)
        XCTAssertFalse(registry.contains("text-4") { $0 === shown }, "a removed view is gone")
        registry.remove(later, for: "text-4")
        XCTAssertNil(displayed())
        XCTAssertTrue(registry.allViews.isEmpty)

        // Other ids are untouched; re-adding moves a view to the end.
        let a = FakeView(inTable: true), b = FakeView(inTable: true)
        registry.add(a, for: "text-5")
        registry.add(b, for: "text-5")
        registry.add(a, for: "text-5")
        XCTAssertTrue(registry.displayed(for: "text-5") { $0.inTable } === a)
        XCTAssertEqual(registry.allViews.count, 2)
    }
}

// MARK: - A selection through a cut (a long block drawn as several rows)

/// A long list or a long hard-broken paragraph is cut into rows
/// (`MarkdownBlockParser.textChunkLineLimit`), each its own text. A selection
/// that runs THROUGH the cut highlights the two lines at it as the uncut
/// text would — the upper line to the right edge (its line break is
/// selected), the lower one from the left edge — and nothing else changes:
/// a selection that ends or starts at the cut, and every boundary between
/// two blocks, keep their rects.
final class SelectionAcrossCutTests: XCTestCase {

    private func theme(_ spacing: BodySpacing) -> MarkdownTheme {
        MarkdownTheme.cached(for: .light).withSpacing(spacing)
    }

    /// The rows `markdown` is drawn as (block, string the view draws).
    private func rows(_ markdown: String, _ spacing: BodySpacing, zoom: CGFloat, width: CGFloat)
        -> [(block: MarkdownBlock, string: NSAttributedString)] {
        let theme = theme(spacing)
        let blocks = MarkdownBlockParser(theme: theme, fontScale: zoom).parse(markdown)
        let measured = BlockHeightMeasurer.measure(blocks: blocks, theme: theme, fontScale: zoom,
                                                   contentWidth: width, math: .none)
        return blocks.compactMap { block in measured.converted[block.id].map { (block, $0) } }
    }

    /// What the selection covers of one line: from `minX` to `maxX`, and
    /// from `top` to `bottom` below the top of the line's box (its used
    /// rect: an item gap above it, which a text's first line has not, left
    /// out) — positions inside the line, so rows and the uncut text compare
    /// (AppKit merges the rects of whole lines into one; this reads them
    /// back line by line).
    private struct LineRect: Equatable, CustomStringConvertible {
        let line: Int
        let minX: CGFloat
        let maxX: CGFloat
        let top: CGFloat
        let bottom: CGFloat
        var description: String { "line \(line): x \(minX)…\(maxX) y \(top)…\(bottom)" }
    }

    /// The selection of `string` laid out at `width` with `covered` selected
    /// and `joins` set, line by line (`firstLine`: the index of its first
    /// line in the document's list), and how many lines it has.
    private func lineRects(_ string: NSAttributedString, width: CGFloat, covered: NSRange,
                           joins: SelectionJoins, firstLine: Int = 0) -> (rects: [LineRect], lines: Int) {
        let view = DrawnLines.laidOut(string, width: width)
        guard let layoutManager = view.layoutManager as? DocumentSelectionLayoutManager else { return ([], 0) }
        layoutManager.selectionCoveredRange = covered
        layoutManager.selectionJoins = joins
        var fragments: [(rect: CGRect, used: CGRect)] = []
        layoutManager.enumerateLineFragments(forGlyphRange: NSRange(location: 0, length: layoutManager.numberOfGlyphs)) {
            rect, used, _, _, _ in fragments.append((rect, used))
        }
        let rects = layoutManager.selectionRects(in: view)
        let lines = fragments.enumerated().compactMap { index, fragment -> LineRect? in
            let parts = rects.map { $0.intersection(fragment.rect) }.filter { $0.height > 0.01 && $0.width > 0.01 }
            guard !parts.isEmpty else { return nil }
            let box = fragment.used.minY
            return LineRect(line: firstLine + index, minX: parts.map(\.minX).min()!, maxX: parts.map(\.maxX).max()!,
                            top: parts.map(\.minY).min()! - box, bottom: parts.map(\.maxY).max()! - box)
        }
        return (lines, fragments.count)
    }

    /// The text the rows would be uncut: the rows' strings joined by
    /// `separator` (a paragraph break between two items, a hard break
    /// between two lines of one paragraph) in the upper row's last look.
    private func uncut(_ rows: [NSAttributedString], separator: String) -> NSAttributedString {
        let text = NSMutableAttributedString()
        for (index, row) in rows.enumerated() {
            if index > 0 {
                text.append(NSAttributedString(string: separator,
                                               attributes: rows[index - 1].attributes(at: rows[index - 1].length - 1,
                                                                                      effectiveRange: nil)))
            }
            text.append(row)
        }
        return text
    }

    /// `selection` over the rows `drawn`, line by line, as the rows draw it
    /// (each row's covered range and joins, as `SelectionController` hands
    /// them out) and as ONE text view draws the same characters of the uncut
    /// text — offsets mapped as the document's own: a row's end is before
    /// the line break at the cut, the next row's offset 0 after it.
    /// `reference`: another selection of the uncut text to compare with (a
    /// recorded limit).
    private func assertDrawnAsUncut(_ drawn: [(block: MarkdownBlock, string: NSAttributedString)], separator: String,
                                    selection: DocumentSelection, reference: DocumentSelection? = nil,
                                    width: CGFloat, _ label: String) {
        let blocks = drawn.map(\.block), lengths = drawn.map(\.string.length)
        var bases: [Int] = []
        var base = 0
        for length in lengths {
            bases.append(base)
            base += length + (separator as NSString).length
        }
        let (start, end) = (reference ?? selection).normalized
        let whole = uncut(drawn.map(\.string), separator: separator)
        let from = bases[start.row] + start.offset, to = bases[end.row] + end.offset
        let expected = to > from
            ? lineRects(whole, width: width, covered: NSRange(location: from, length: to - from), joins: []).rects : []
        var got: [LineRect] = []
        var line = 0
        for (row, item) in drawn.enumerated() {
            let joins = SelectionRows.joins(of: selection, row: row, blocks: blocks) { lengths[$0] }
            let covered = selection.range(inRow: row, rowLength: lengths[row])
            let part = lineRects(item.string, width: width, covered: covered ?? NSRange(location: 0, length: 0),
                                 joins: joins, firstLine: line)
            if covered != nil { got += part.rects }
            line += part.lines
        }
        XCTAssertEqual(got.count, expected.count, label)
        for (have, want) in zip(got, expected) where have != want {
            XCTFail("\(have) is not \(want): \(label)")
        }
    }

    /// A list of 35 items (one cut) and of 70 (two), and a paragraph of 75
    /// hard-broken lines (two cuts), in both spacings at 100 % and 125 %:
    /// every line of Select All, of a selection through a cut from one
    /// character before it to a few after (forwards and backwards, as a
    /// Shift-click extends either way), of one that ends at the cut (at the
    /// row's end: no line break selected; at the next row's start: the line
    /// break is selected, the upper line runs to the right edge), of one
    /// that starts at the next row's start, and of one inside a row, is
    /// drawn as the uncut text draws it. Recorded limit: a selection that
    /// STARTS at a row's end and runs into the next row selects the line
    /// break in the uncut text (a rect from the end of the upper line's
    /// text to the right edge, the lower line from the left edge); the rows
    /// draw it as a selection that starts at the next row's start — the
    /// upper row has no selected character to draw that rect from.
    @MainActor
    func testASelectionThroughACutIsTheUncutTextsSelection() {
        let cases: [(markdown: String, separator: String, rows: Int)] = [
            ((1...35).map { "- item \($0) of the long list" }.joined(separator: "\n"), "\n", 2),
            ((1...70).map { "- item \($0) of the long list" }.joined(separator: "\n"), "\n", 3),
            ((1...75).map { "line \($0) of a long paragraph\\" }.joined(separator: "\n") + "\nthe end", "\u{2028}", 3),
        ]
        func point(_ row: Int, _ offset: Int) -> SelectionPoint { SelectionPoint(row: row, offset: offset) }
        for (markdown, separator, rowCount) in cases {
            for spacing in BodySpacing.allCases {
                for zoom in [1.0, 1.25] as [CGFloat] {
                    let width = 500 * zoom
                    let drawn = rows(markdown, spacing, zoom: zoom, width: width)
                    let label = "\(markdown.prefix(8)) \(spacing) @\(zoom)"
                    XCTAssertEqual(drawn.count, rowCount, label)
                    XCTAssertEqual(drawn.dropFirst().filter { SelectionRows.isCut($0.block) }.count, rowCount - 1, label)
                    guard drawn.count == rowCount else { continue }
                    let first = drawn[0].string.length, last = drawn[rowCount - 1].string.length
                    let selections: [(String, DocumentSelection)] = [
                        ("all", DocumentSelection(anchor: point(0, 0), focus: point(rowCount - 1, last))),
                        ("through", DocumentSelection(anchor: point(0, first - 3), focus: point(1, 4))),
                        ("through backwards", DocumentSelection(anchor: point(1, 4), focus: point(0, first - 3))),
                        ("through every cut", DocumentSelection(anchor: point(0, first - 1), focus: point(rowCount - 1, 2))),
                        ("ends at the row's end", DocumentSelection(anchor: point(0, 5), focus: point(0, first))),
                        ("ends at the next row's start", DocumentSelection(anchor: point(0, 5), focus: point(1, 0))),
                        ("starts at the next row's start", DocumentSelection(anchor: point(1, 0), focus: point(1, 6))),
                        ("inside a row", DocumentSelection(anchor: point(0, 2), focus: point(0, 12))),
                    ]
                    for (name, selection) in selections {
                        assertDrawnAsUncut(drawn, separator: separator, selection: selection, width: width,
                                           "\(name): \(label)")
                    }
                    // The recorded limit: drawn as a selection from the next row's start.
                    assertDrawnAsUncut(drawn, separator: separator,
                                       selection: DocumentSelection(anchor: point(0, first), focus: point(1, 6)),
                                       reference: DocumentSelection(anchor: point(1, 0), focus: point(1, 6)),
                                       width: width, "starts at the row's end: \(label)")
                }
            }
        }
    }

    /// Where a selection runs through a cut, and where it does not: only a
    /// text row cut from the one before it; into the next row when the
    /// selection covers the upper row's end and the line break at the cut
    /// (it ends at the next row's start or later), from the previous row
    /// when it covers characters on both sides — never between two blocks (a
    /// paragraph and a list, a list and a paragraph) or two nested quote
    /// groups.
    func testOnlyASelectionThatCoversBothSidesOfACutRunsThroughIt() {
        let markdown = "An intro paragraph.\n\n" + (1...35).map { "- item \($0)" }.joined(separator: "\n")
            + "\n\nA paragraph after the list.\n\n> a quote\n>> and its nested group\n"
        let blocks = MarkdownBlockParser(theme: theme(.compact), fontScale: 1).parse(markdown)
        XCTAssertEqual(blocks.map { SelectionRows.isCut($0) }, [false, false, true, false, false, false])
        XCTAssertTrue(blocks[5].joinsPrevious, "the nested quote group continues its quote row")
        let lengths = [19, 200, 40, 27, 7, 20]
        func joins(_ from: (Int, Int), _ to: (Int, Int)) -> [SelectionJoins] {
            let selection = DocumentSelection(anchor: SelectionPoint(row: from.0, offset: from.1),
                                              focus: SelectionPoint(row: to.0, offset: to.1))
            return blocks.indices.map { SelectionRows.joins(of: selection, row: $0, blocks: blocks) { lengths[$0] } }
        }
        let none: SelectionJoins = []
        XCTAssertEqual(joins((0, 0), (5, 20)), [none, .intoNext, .fromPrevious, none, none, none], "Select All")
        XCTAssertEqual(joins((1, 199), (2, 1)), [none, .intoNext, .fromPrevious, none, none, none], "one each side")
        XCTAssertEqual(joins((2, 1), (1, 199)), [none, .intoNext, .fromPrevious, none, none, none], "backwards")
        XCTAssertEqual(joins((1, 3), (1, 200)), [none, none, none, none, none, none], "ends at the row's end")
        XCTAssertEqual(joins((1, 3), (2, 0)), [none, .intoNext, none, none, none, none],
                       "ends at the next row's start: the line break at the cut is selected")
        XCTAssertEqual(joins((1, 200), (2, 5)), [none, none, none, none, none, none], "starts at the row's end")
        XCTAssertEqual(joins((2, 0), (2, 5)), [none, none, none, none, none, none], "starts at the next row's start")
        XCTAssertEqual(joins((0, 0), (0, 5)), [none, none, none, none, none, none], "inside a row")
        XCTAssertEqual(joins((4, 0), (5, 3)), [none, none, none, none, none, none], "a nested quote group")
    }

    /// A line at a cut with right-to-left text in it — a Hebrew list, an
    /// English item that ends in a Hebrew phrase, a Hebrew paragraph of
    /// hard-broken lines — keeps AppKit's rects, the ones 1.16 drew: the
    /// rows' rects with the selection running through the cut equal their
    /// rects without (widening such a line to an edge painted unselected
    /// glyphs as selected). Select All, a selection through the cut, and
    /// one that ends at the next row's start; both spacings, 100 % and 125 %.
    @MainActor
    func testARightToLeftLineAtACutKeepsAppKitsRects() {
        let cases: [(name: String, markdown: String, rows: [Int])] = [
            ("a Hebrew list", (1...35).map { "- פריט מספר \($0) ברשימה הארוכה" }.joined(separator: "\n"), [0, 1]),
            ("an item ending in Hebrew", (1...35).map {
                $0 == 30 ? "- item 30 ends in Hebrew שלום עולם" : "- item \($0) of the long list"
            }.joined(separator: "\n"), [0]),
            ("a Hebrew paragraph", (1...75).map { "שורה \($0) בפסקה ארוכה\\" }.joined(separator: "\n") + "\nסוף",
             [0, 1, 2]),
        ]
        func point(_ row: Int, _ offset: Int) -> SelectionPoint { SelectionPoint(row: row, offset: offset) }
        for (name, markdown, kept) in cases {
            for spacing in BodySpacing.allCases {
                for zoom in [1.0, 1.25] as [CGFloat] {
                    let width = 500 * zoom
                    let drawn = rows(markdown, spacing, zoom: zoom, width: width)
                    let blocks = drawn.map(\.block), lengths = drawn.map(\.string.length)
                    let label = "\(name) \(spacing) @\(zoom)"
                    XCTAssertGreaterThanOrEqual(drawn.count, 2, label)
                    guard drawn.count >= 2 else { continue }
                    let selections = [
                        DocumentSelection(anchor: point(0, 0), focus: point(drawn.count - 1, lengths[drawn.count - 1])),
                        DocumentSelection(anchor: point(0, lengths[0] - 3), focus: point(1, 4)),
                        DocumentSelection(anchor: point(0, 5), focus: point(1, 0)),
                    ]
                    var joined = 0
                    for selection in selections {
                        for row in kept where row < drawn.count {
                            guard let covered = selection.range(inRow: row, rowLength: lengths[row]) else { continue }
                            let joins = SelectionRows.joins(of: selection, row: row, blocks: blocks) { lengths[$0] }
                            if !joins.isEmpty { joined += 1 }
                            XCTAssertEqual(lineRects(drawn[row].string, width: width, covered: covered, joins: joins).rects,
                                           lineRects(drawn[row].string, width: width, covered: covered, joins: []).rects,
                                           "row \(row): \(label)")
                        }
                    }
                    XCTAssertGreaterThan(joined, 0, "the selection runs through a cut: \(label)")
                }
            }
        }
    }

    /// Paints the document selection as `SelfSizingTextView` does (that class
    /// is not compiled into this target), a table as `TableTextView` does
    /// (`drawTable`) once `table` is set, and keeps the transform from its
    /// coordinates to the device's pixels it was last drawn through (AppKit's
    /// bitmap contexts count device rows top down, as a bitmap's rows run).
    private final class SelectionPaintingView: NSTextView {
        var table: (layout: TableTextLayout, background: NSColor, rules: NSColor)?
        private(set) var deviceTransform = CGAffineTransform.identity

        override func draw(_ dirtyRect: NSRect) {
            guard let table else { return super.draw(dirtyRect) }
            drawTable(in: dirtyRect, background: table.background, layout: table.layout, ruleColor: table.rules) {
                super.draw(dirtyRect)
            }
        }

        override func drawBackground(in rect: NSRect) {
            if let context = NSGraphicsContext.current?.cgContext {
                deviceTransform = context.userSpaceToDeviceSpaceTransform
            }
            super.drawBackground(in: rect)
            (layoutManager as? DocumentSelectionLayoutManager)?.drawSelection(in: rect, of: self)
        }
    }

    /// A code chip on each line at a cut — at the end of item 30, at the
    /// start of item 31 — under a selection through the cut, as drawn: the
    /// chip's own fill is clipped out by the selection
    /// (`fillOutsideSelection`, whose holes are the widened rects), so the
    /// chip shows the selection's colour; its fill does not grow (what shows
    /// of it — an edge pixel AppKit leaves — is what shows without the
    /// selection running through, and lies on the chip); past the chip, to
    /// the line's edge, the selection's colour (the widened rect). Pixels at
    /// 2×, both spacings.
    @MainActor
    func testAChipAtACutIsClippedByTheWidenedSelection() {
        let markdown = (1...35).map { number -> String in
            switch number {
            case 30: return "- item 30 ends with `a chip`"
            case 31: return "- `a chip` starts item 31"
            default: return "- item \(number)"
            }
        }.joined(separator: "\n")
        let red = NSColor(srgbRed: 0.9, green: 0.1, blue: 0.1, alpha: 1)
        for spacing in BodySpacing.allCases {
            let drawn = rows(markdown, spacing, zoom: 1, width: 500)
            guard drawn.count == 2 else { return XCTFail("\(spacing)") }
            for (row, joins) in [(0, SelectionJoins.intoNext), (1, .fromPrevious)] {
                // The chip in an unmistakable colour (the theme's grey is
                // close to the selection's): what is red is the chip's fill.
                let string = NSMutableAttributedString(attributedString: drawn[row].string)
                let chip = (string.string as NSString).range(of: "a chip", options: row == 0 ? .backwards : [])
                string.addAttribute(.backgroundColor, value: red, range: chip)
                let view = SelectionPaintingView(frame: NSRect(x: 0, y: 0, width: 500, height: 10))
                view.appearance = NSAppearance(named: .aqua)
                view.configureForSelfSizing()
                view.installDocumentSelectionLayoutManager()
                view.textStorage?.setAttributedString(string)
                guard let layoutManager = view.layoutManager as? DocumentSelectionLayoutManager,
                      let container = view.textContainer else { return XCTFail() }
                layoutManager.ensureLayout(for: container)
                view.frame.size.height = ceil(layoutManager.usedRect(for: container).height)
                layoutManager.selectionCoveredRange = NSRange(location: 0, length: string.length)
                func render(_ joins: SelectionJoins) -> NSBitmapImageRep {
                    layoutManager.selectionJoins = joins
                    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 1000,
                                               pixelsHigh: Int(view.frame.height) * 2, bitsPerSample: 8,
                                               samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                               colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
                    rep.size = view.bounds.size
                    view.cacheDisplay(in: view.bounds, to: rep)
                    return rep
                }
                let plain = render([]), rep = render(joins)
                let glyphs = layoutManager.glyphRange(forCharacterRange: chip, actualCharacterRange: nil)
                let line = layoutManager.lineFragmentUsedRect(forGlyphAt: glyphs.location, effectiveRange: nil)
                let box = layoutManager.boundingRect(forGlyphRange: glyphs, in: container)
                let label = "row \(row), \(spacing)"
                func color(_ x: CGFloat, in image: NSBitmapImageRep? = nil) -> NSColor? {
                    (image ?? rep).colorAt(x: Int(x * 2), y: Int((line.minY + 1) * 2))?.usingColorSpace(.sRGB)
                }
                func isRed(_ color: NSColor?) -> Bool {
                    guard let color else { return false }
                    return color.redComponent > 0.6 && color.greenComponent < 0.4 && color.blueComponent < 0.4
                }
                // The selection's colour, where the line is selected in any case:
                // its start on the upper row (the selection came from above),
                // past the chip on the lower row (it runs on to the next line).
                guard let selection = color(row == 0 ? 2 : box.maxX + 4), selection.alphaComponent > 0.5,
                      !isRed(selection) else { return XCTFail("no selection drawn: \(label)") }
                func isSelected(_ color: NSColor?) -> Bool {
                    guard let color else { return false }
                    return abs(color.redComponent - selection.redComponent) + abs(color.greenComponent - selection.greenComponent)
                        + abs(color.blueComponent - selection.blueComponent)
                        + abs(color.alphaComponent - selection.alphaComponent) < 0.05
                }
                // Along the line's top row (clear of glyph ink): the chip's
                // fill shows where it showed before, on the chip only.
                let xs = Array(stride(from: CGFloat(0.5), to: 499.5, by: 0.5))
                let reds = xs.filter { isRed(color($0)) }
                XCTAssertEqual(reds, xs.filter { isRed(color($0, in: plain)) }, "the chip's fill: \(label)")
                XCTAssertTrue(reds.allSatisfy { $0 >= box.minX - 1 && $0 <= box.maxX + 1 },
                              "the chip's fill stays on the chip \(reds) vs \(box.minX)…\(box.maxX): \(label)")
                XCTAssertTrue(isSelected(color(box.midX)), "the chip shows the selection: \(label)")
                // The widened part: from the chip to the right edge, from the left edge to the chip.
                let outside = row == 0 ? (box.maxX + 4 + 495) / 2 : 2
                XCTAssertTrue(isSelected(color(outside)), "the line's edge is selected (\(outside)): \(label)")
            }
        }
    }

    /// A view that draws nothing itself, flipped like the document list:
    /// rows are placed in it top down.
    private final class FlippedGround: NSView {
        override var isFlipped: Bool { true }
    }

    /// The two rows of a 35-item list at a cut (strings and the space the
    /// rhythm puts between them), at `zoom` in `spacing`.
    private func cutRows(_ spacing: BodySpacing, zoom: CGFloat, width: CGFloat,
                         markdown: String = (1...35).map { "- item \($0) of the long list" }.joined(separator: "\n"))
        -> (upper: NSAttributedString, lower: NSAttributedString, gap: CGFloat)? {
        let theme = theme(spacing)
        let blocks = MarkdownBlockParser(theme: theme, fontScale: zoom).parse(markdown)
        let measured = BlockHeightMeasurer.measure(blocks: blocks, theme: theme, fontScale: zoom,
                                                   contentWidth: width, math: .none)
        guard blocks.count == 2, let upper = measured.converted[blocks[0].id],
              let lower = measured.converted[blocks[1].id] else { return nil }
        return (upper, lower, measured.table.spacing(1))
    }

    /// `rows` drawn as the document list stacks them — each its own text
    /// view, `offset` points below a device pixel boundary (where a scroll
    /// position or a placement may put them), the second `gap` below the
    /// first — with Select All running through the cut, at `scale`.
    /// `selectFirst`: the selection is set before the views are first
    /// drawn (a row attached with the selection), else after one drawing
    /// without it (the selection set while the row is on screen).
    private func drawnCut(_ rows: (upper: NSAttributedString, lower: NSAttributedString, gap: CGFloat),
                          width: CGFloat, offset: CGFloat, scale: CGFloat, selectFirst: Bool) -> NSBitmapImageRep {
        let ground = FlippedGround(frame: .zero)
        var y = offset
        var views: [(NSTextView, DocumentSelectionLayoutManager, NSAttributedString, SelectionJoins)] = []
        for (string, joins) in [(rows.upper, SelectionJoins.intoNext), (rows.lower, .fromPrevious)] {
            let view = SelectionPaintingView(frame: NSRect(x: 0, y: 0, width: width, height: 10))
            view.appearance = NSAppearance(named: .aqua)
            view.configureForSelfSizing()
            view.installDocumentSelectionLayoutManager()
            view.textStorage?.setAttributedString(string)
            guard let layoutManager = view.layoutManager as? DocumentSelectionLayoutManager,
                  let container = view.textContainer else { continue }
            layoutManager.ensureLayout(for: container)
            if string === rows.lower { y += rows.gap }
            view.frame = NSRect(x: 0, y: y, width: width, height: ceil(layoutManager.usedRect(for: container).height))
            y += view.frame.height
            ground.addSubview(view)
            views.append((view, layoutManager, string, joins))
        }
        ground.frame = NSRect(x: 0, y: 0, width: width, height: ceil(y) + 2)
        func select() {
            for (view, layoutManager, string, joins) in views {
                layoutManager.selectionCoveredRange = NSRange(location: 0, length: string.length)
                layoutManager.selectionJoins = joins
                view.needsDisplay = true
            }
        }
        func render() -> NSBitmapImageRep {
            let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(ground.frame.width * scale),
                                       pixelsHigh: Int(ground.frame.height * scale), bitsPerSample: 8,
                                       samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                       colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
            rep.size = ground.frame.size
            ground.cacheDisplay(in: ground.bounds, to: rep)
            return rep
        }
        if selectFirst {
            select()
        } else {
            _ = render()
            select()
        }
        return render()
    }

    /// Two rows at a cut drawn where a window may put them — a fraction of a
    /// device pixel off its grid (0, ¼, ½, ¾ pt) — at 1× and 2×, in both
    /// spacings at 100 % and 125 %, under Select All through the cut: every
    /// pixel of a column clear of glyphs is the selection's colour or the
    /// ground's, nothing between (two fills meeting at a fraction of a pixel
    /// left a half-covered hairline — at the cut, over the whole width once
    /// its line was widened); in Compact the selected run is one colour from
    /// its first line to its last. And the pixels are the same whether the
    /// selection was set before the rows were first drawn or after.
    @MainActor
    func testASelectedRunIsDrawnOnWholeDevicePixelsWhereverItsRowsSit() {
        for spacing in BodySpacing.allCases {
            for zoom in [1.0, 1.25] as [CGFloat] {
                let width = 500 * zoom
                guard let rows = cutRows(spacing, zoom: zoom, width: width) else { XCTFail("\(spacing)"); continue }
                for scale in [1, 2] as [CGFloat] {
                    for offset in [0, 0.25, 0.5, 0.75] as [CGFloat] {
                        let label = "\(spacing) @\(zoom) \(Int(scale))x offset \(offset)"
                        let rep = drawnCut(rows, width: width, offset: offset, scale: scale, selectFirst: false)
                        assertSelectionOnWholePixelRows(rep, column: Int(width * 0.6 * scale),
                                                        oneRun: spacing == .compact, label)
                        let attachedFirst = drawnCut(rows, width: width, offset: offset, scale: scale, selectFirst: true)
                        XCTAssertEqual(Data(bytes: rep.bitmapData!, count: rep.bytesPerRow * rep.pixelsHigh),
                                       Data(bytes: attachedFirst.bitmapData!,
                                            count: attachedFirst.bytesPerRow * attachedFirst.pixelsHigh),
                                       "selected while drawn = drawn with the selection: \(label)")
                    }
                }
            }
        }
    }

    /// Every pixel of `column` in `rep` is the selection's colour (the first
    /// opaque one) or the ground's, nothing between — no half-covered row
    /// where two fills meet; `oneRun`: the selection's pixels are one run
    /// from its first to its last.
    private func assertSelectionOnWholePixelRows(_ rep: NSBitmapImageRep, column: Int, oneRun: Bool, _ label: String,
                                                 file: StaticString = #filePath, line: UInt = #line) {
        let pixels = (0..<rep.pixelsHigh).map { rep.colorAt(x: column, y: $0)?.usingColorSpace(.sRGB) }
        guard let selection = pixels.compactMap({ $0 }).first(where: { $0.alphaComponent > 0.99 }) else {
            return XCTFail("nothing selected: \(label)", file: file, line: line)
        }
        func isSelection(_ color: NSColor?) -> Bool {
            guard let color else { return false }
            return abs(color.redComponent - selection.redComponent)
                + abs(color.greenComponent - selection.greenComponent)
                + abs(color.blueComponent - selection.blueComponent)
                + abs(color.alphaComponent - 1) < 0.02
        }
        let partial = pixels.indices.filter { !isSelection(pixels[$0]) && (pixels[$0]?.alphaComponent ?? 0) > 0.02 }
        XCTAssertEqual(partial, [], "half-covered pixel rows: \(label)", file: file, line: line)
        if oneRun, let first = pixels.firstIndex(where: isSelection), let last = pixels.lastIndex(where: isSelection) {
            XCTAssertTrue((first...last).allSatisfy { isSelection(pixels[$0]) }, "one run: \(label)",
                          file: file, line: line)
        }
    }

    /// A row's view and where the list puts it (points below the first row's
    /// top), with the "a chip" runs `cutViews` painted red.
    private struct PlacedView {
        let view: SelectionPaintingView
        let place: CGFloat
        let chips: [NSRange]
    }

    private static let chipRed = NSColor(srgbRed: 0.9, green: 0.1, blue: 0.1, alpha: 1)

    /// A row's view showing `string` at `width`, as tall as its text,
    /// selected from `start` to its end with `joins`. `redChips`: every
    /// "a chip" run filled in an unmistakable colour (the theme's grey is
    /// close to the selection's), and those runs.
    private func selectedView(_ string: NSAttributedString, width: CGFloat, start: Int = 0, joins: SelectionJoins = [],
                              redChips: Bool = false) -> (view: SelectionPaintingView, chips: [NSRange]) {
        let text = NSMutableAttributedString(attributedString: string)
        var chips: [NSRange] = []
        if redChips {
            let characters = text.string as NSString
            var found = characters.range(of: "a chip")
            while found.location != NSNotFound {
                chips.append(found)
                text.addAttribute(.backgroundColor, value: Self.chipRed, range: found)
                let next = NSMaxRange(found)
                found = characters.range(of: "a chip", range: NSRange(location: next, length: characters.length - next))
            }
        }
        let view = SelectionPaintingView(frame: NSRect(x: 0, y: 0, width: width, height: 10))
        view.appearance = NSAppearance(named: .aqua)
        view.configureForSelfSizing()
        view.installDocumentSelectionLayoutManager()
        view.textStorage?.setAttributedString(text)
        if let layoutManager = view.layoutManager as? DocumentSelectionLayoutManager, let container = view.textContainer {
            layoutManager.ensureLayout(for: container)
            view.frame.size.height = ceil(layoutManager.usedRect(for: container).height)
            layoutManager.selectionCoveredRange = NSRange(location: start, length: text.length - start)
            layoutManager.selectionJoins = joins
        }
        return (view, chips)
    }

    /// `rows` as the list stacks them — each its own view, the second `gap`
    /// below the first — selected from `upperStart` in the upper row through
    /// the cut to the lower row's end (Select All when 0), with the joins the
    /// controller sets; `redChips` as `selectedView`.
    private func cutViews(_ rows: (upper: NSAttributedString, lower: NSAttributedString, gap: CGFloat),
                          width: CGFloat, upperStart: Int = 0, redChips: Bool = false) -> [PlacedView] {
        let upper = selectedView(rows.upper, width: width, start: upperStart, joins: .intoNext, redChips: redChips)
        let lower = selectedView(rows.lower, width: width, joins: .fromPrevious, redChips: redChips)
        return [PlacedView(view: upper.view, place: 0, chips: upper.chips),
                PlacedView(view: lower.view, place: upper.view.frame.height + rows.gap, chips: lower.chips)]
    }

    /// The height a bitmap of `views` needs, `offset` points down.
    private func groundHeight(_ views: [PlacedView], offset: CGFloat) -> CGFloat {
        ceil((views.last.map { $0.place + $0.view.frame.height } ?? 0) + offset) + 2
    }

    /// An empty bitmap of `size` points at `scale` pixels per point.
    private func bitmap(_ size: NSSize, scale: CGFloat) -> NSBitmapImageRep {
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width * scale),
                                   pixelsHigh: Int(size.height * scale), bitsPerSample: 8, samplesPerPixel: 4,
                                   hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                   bytesPerRow: 0, bitsPerPixel: 0)!
        rep.size = size
        return rep
    }

    /// `views` as subviews of a flipped ground, `offset` points down, drawn by
    /// `cacheDisplay` — which puts a subview on half points.
    private func drawnAsSubviews(_ views: [PlacedView], width: CGFloat, offset: CGFloat,
                                 scale: CGFloat) -> NSBitmapImageRep {
        let ground = FlippedGround(frame: .zero)
        for placed in views {
            placed.view.frame.origin = NSPoint(x: 0, y: placed.place + offset)
            ground.addSubview(placed.view)
        }
        ground.frame = NSRect(x: 0, y: 0, width: width, height: groundHeight(views, offset: offset))
        let rep = bitmap(ground.frame.size, scale: scale)
        ground.cacheDisplay(in: ground.bounds, to: rep)
        for placed in views { placed.view.removeFromSuperview() }
        return rep
    }

    /// `views` drawn into one bitmap as a window draws them when the fraction
    /// is in the drawing transform — a scroll position, the backing's scale —
    /// not in a frame: the context flipped like the list and moved `offset`
    /// points down, each view at its place, drawn by `draw` (its selection
    /// alone, or all of it) in the light appearance.
    private func drawnThroughTransform(_ views: [PlacedView], width: CGFloat, offset: CGFloat, scale: CGFloat,
                                       draw: (SelectionPaintingView) -> Void) -> NSBitmapImageRep {
        let height = groundHeight(views, offset: offset)
        let rep = bitmap(NSSize(width: width, height: height), scale: scale)
        guard let context = NSGraphicsContext(bitmapImageRep: rep) else { return rep }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        let cg = context.cgContext
        cg.translateBy(x: 0, y: height)
        cg.scaleBy(x: 1, y: -1)
        cg.translateBy(x: 0, y: offset)
        NSAppearance(named: .aqua)?.performAsCurrentDrawingAppearance {
            for placed in views {
                cg.saveGState()
                cg.translateBy(x: 0, y: placed.place)
                draw(placed.view)
                cg.restoreGState()
            }
        }
        NSGraphicsContext.restoreGraphicsState()
        return rep
    }

    /// A pixel's premultiplied RGBA bytes (`y` from the top); clear outside.
    private func bytes(_ rep: NSBitmapImageRep, _ x: Int, _ y: Int) -> [UInt8] {
        guard let data = rep.bitmapData, x >= 0, y >= 0, x < rep.pixelsWide, y < rep.pixelsHigh else {
            return [0, 0, 0, 0]
        }
        let pixel = data + y * rep.bytesPerRow + x * rep.bitsPerPixel / 8
        return [pixel[0], pixel[1], pixel[2], pixel[3]]
    }

    /// The run of `testASelectedRunIsDrawnOnWholeDevicePixelsWhereverItsRowsSit`
    /// with the fraction in the drawing transform, where a window has it,
    /// instead of in the rows' frames: `cacheDisplay` puts a subview on half
    /// points, so that test meets no fraction of a device pixel at 2× (nor
    /// ¼ pt at 1×). Each row's selection drawn alone (`drawSelection`).
    @MainActor
    func testASelectedRunIsDrawnOnWholeDevicePixelsUnderAnyDrawingTransform() {
        for spacing in BodySpacing.allCases {
            for zoom in [1.0, 1.25] as [CGFloat] {
                let width = 500 * zoom
                guard let rows = cutRows(spacing, zoom: zoom, width: width) else { XCTFail("\(spacing)"); continue }
                let views = cutViews(rows, width: width)
                for scale in [1, 2] as [CGFloat] {
                    for offset in [0, 0.25, 0.5, 0.75] as [CGFloat] {
                        let rep = drawnThroughTransform(views, width: width, offset: offset, scale: scale) { view in
                            (view.layoutManager as? DocumentSelectionLayoutManager)?.drawSelection(in: view.bounds,
                                                                                                   of: view)
                        }
                        assertSelectionOnWholePixelRows(rep, column: Int(width * 0.6 * scale), oneRun: spacing == .compact,
                                                        "\(spacing) @\(zoom) \(Int(scale))x offset \(offset) in the transform")
                    }
                }
            }
        }
    }

    /// A selected chip's own fill (`fillOutsideSelection`) shows on no pixel
    /// row off its box as the selection's holes are snapped: its top and
    /// bottom are its line's, so they land where the hole's land. Before,
    /// AppKit filled to the whole row an edge cut into and the hole rounded
    /// the other way: a row of the chip's colour over the selection along the
    /// chip's top (½, ¾ pt off the grid) or bottom (¼ pt). Chips in items 1,
    /// 15, 30 and 31 of a list cut between 30 and 31, under Select All and
    /// under a selection starting inside item 15's chip — whose unselected
    /// part shows on exactly its box's rows. 1× and 2×, the fraction in a
    /// frame and in the drawing transform, both spacings at 100 % and 125 %.
    @MainActor
    func testASelectedChipsFillLiesOnItsBoxsPixelRows() {
        let markdown = (1...35).map { number -> String in
            switch number {
            case 1: return "- `a chip` opens item 1"
            case 15: return "- item 15 has `a chip` inside"
            case 30: return "- item 30 ends with `a chip`"
            case 31: return "- `a chip` starts item 31"
            default: return "- item \(number) of the long list"
            }
        }.joined(separator: "\n")
        func isRed(_ pixel: [UInt8]) -> Bool { Int(pixel[0]) - Int(pixel[1]) > 12 }
        for spacing in BodySpacing.allCases {
            for zoom in [1.0, 1.25] as [CGFloat] {
                let width = 500 * zoom
                guard let rows = cutRows(spacing, zoom: zoom, width: width, markdown: markdown) else {
                    XCTFail("\(spacing)"); continue
                }
                let upper = rows.upper.string as NSString
                let first = upper.range(of: "a chip")
                let item15 = upper.range(of: "a chip", range: NSRange(location: NSMaxRange(first),
                                                                      length: upper.length - NSMaxRange(first)))
                for start in [0, item15.location + 2] {
                    for scale in [1, 2] as [CGFloat] {
                        for offset in [0, 0.25, 0.5, 0.75] as [CGFloat] {
                            for throughTransform in [false, true] {
                                let label = "\(spacing) @\(zoom) \(Int(scale))x offset \(offset)"
                                    + (throughTransform ? " in the transform" : " in a frame")
                                    + (start > 0 ? ", selected from inside item 15's chip" : ", Select All")
                                // Fresh views per drawing: once `cacheDisplay` has drawn a view
                                // it draws it again through its layer, whose pixels land
                                // elsewhere than the transform it records.
                                let views = cutViews(rows, width: width, upperStart: start, redChips: true)
                                XCTAssertEqual(views.map(\.chips.count), [3, 1], "chips per row: \(label)")
                                let rep = throughTransform
                                    ? drawnThroughTransform(views, width: width, offset: offset, scale: scale) {
                                        $0.draw($0.bounds)
                                    }
                                    : drawnAsSubviews(views, width: width, offset: offset, scale: scale)
                                for placed in views {
                                    guard let layoutManager = placed.view.layoutManager,
                                          let container = placed.view.textContainer else { continue }
                                    let origin = placed.view.textContainerOrigin
                                    let transform = placed.view.deviceTransform
                                    let covered = (placed.view.layoutManager as? DocumentSelectionLayoutManager)?
                                        .selectionCoveredRange ?? NSRange()
                                    // A chip the selection leaves alone: its own pin
                                    // (`testAnUnselectedChipBesideASelectionStaysOnItsOwnRows`).
                                    for chip in placed.chips where NSIntersectionRange(chip, covered).length > 0 {
                                        let glyphs = layoutManager.glyphRange(forCharacterRange: chip,
                                                                              actualCharacterRange: nil)
                                        var fills: [NSRect] = []
                                        layoutManager.enumerateEnclosingRects(
                                            forGlyphRange: glyphs,
                                            withinSelectedGlyphRange: NSRange(location: NSNotFound, length: 0),
                                            in: container) { rect, _ in fills.append(rect) }
                                        guard fills.count == 1 else { XCTFail("one line: \(label)"); continue }
                                        let device = fills[0].offsetBy(dx: origin.x, dy: origin.y).applying(transform)
                                        let box = Int(device.minY.rounded())..<Int(device.maxY.rounded())
                                        // The space of "a chip": a column of its fill clear of glyphs.
                                        let space = layoutManager.boundingRect(
                                            forGlyphRange: NSRange(location: glyphs.location + 1, length: 1), in: container)
                                        let x = Int(NSPoint(x: space.midX + origin.x, y: 0).applying(transform).x)
                                        let reds = (box.lowerBound - 4..<box.upperBound + 4).filter { isRed(bytes(rep, x, $0)) }
                                        XCTAssertTrue(reds.allSatisfy(box.contains),
                                                      "chip rows \(reds) off its box \(box): \(label)")
                                        if start > 0, placed.place == 0, chip == item15 {
                                            XCTAssertEqual(reds, Array(box), "the unselected part of the chip: \(label)")
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    /// A selected table's header band — a cell's own background, clipped by
    /// the selection as a chip is — is the unselected band outside the
    /// selection's pixel rows: its edges, which no hole shares (the holes are
    /// the cells' text lines, inside the padding), stay AppKit's. Snapped
    /// like a chip's, the band lost or gained a pixel row along the table's
    /// whole width when the table was selected. Inside a selected header
    /// line the selection shows as in a body cell's: the band never over it.
    /// Drawn as `TableTextView` draws (`drawTable`), 1× and 2×, the fraction
    /// in a frame and in the drawing transform, 100 % and 125 %.
    @MainActor
    func testASelectedTablesHeaderBandKeepsItsPixelRows() throws {
        let markdown = "| Name | Role | Since |\n|------|------|-------|\n| Ada | Engineer | 2019 |\n| Grace | Admiral | 1943 |\n"
        let theme = MarkdownTheme.cached(for: .light)
        for zoom in [1.0, 1.25] as [CGFloat] {
            var built: TableText?
            for block in MarkdownBlockParser(theme: theme, fontScale: zoom).parse(markdown) {
                if case .table(let headers, let rows, let alignments, let style) = block.content {
                    built = TableTextBuilder.build(headers: headers, rows: rows, alignments: alignments, style: style,
                                                   theme: theme, fontScale: zoom)
                }
            }
            let table = try XCTUnwrap(built)
            let width = 420 * zoom
            let all = NSRange(location: 0, length: table.string.length)
            /// A fresh view per drawing (see the chip test), Select All or nothing.
            func tableView(selected: Bool) -> SelectionPaintingView {
                let view = SelectionPaintingView(frame: NSRect(x: 0, y: 0, width: width, height: 10))
                view.appearance = NSAppearance(named: .aqua)
                view.configureForSelfSizing()
                view.installDocumentSelectionLayoutManager()
                view.textStorage?.setAttributedString(table.string)
                view.table = (table.layout, NSColor(theme.backgroundColor), table.ruleColor)
                if let layoutManager = view.layoutManager as? DocumentSelectionLayoutManager,
                   let container = view.textContainer {
                    layoutManager.ensureLayout(for: container)
                    view.frame.size.height = TableTextBuilder.tableHeight(layoutManager: layoutManager, container: container)
                    layoutManager.selectionCoveredRange = selected ? all : nil
                }
                return view
            }
            // A header line's selection rect and a body line's (the second
            // column's: "Role", "Engineer"), sampled 2 pt inside their right end.
            let probe = tableView(selected: true)
            let lines = (probe.layoutManager as? DocumentSelectionLayoutManager)?.selectionRects(in: probe)
                .sorted { ($0.minY, $0.minX) < ($1.minY, $1.minX) } ?? []
            guard lines.count >= 6 else { return XCTFail("a selected line per cell: \(lines)") }
            let (header, body) = (lines[1], lines[4])
            for scale in [1, 2] as [CGFloat] {
                for offset in [0, 0.25, 0.5, 0.75] as [CGFloat] {
                    for throughTransform in [false, true] {
                        let label = "@\(zoom) \(Int(scale))x offset \(offset)"
                            + (throughTransform ? " in the transform" : " in a frame")
                        func drawn(_ view: SelectionPaintingView) -> NSBitmapImageRep {
                            let placed = [PlacedView(view: view, place: 0, chips: [])]
                            return throughTransform
                                ? drawnThroughTransform(placed, width: width, offset: offset, scale: scale) {
                                    $0.draw($0.bounds)
                                }
                                : drawnAsSubviews(placed, width: width, offset: offset, scale: scale)
                        }
                        let selectedTable = tableView(selected: true)
                        let plain = drawn(tableView(selected: false)), selected = drawn(selectedTable)
                        let transform = selectedTable.deviceTransform
                        var selectionRows = IndexSet()
                        for rect in lines {
                            let device = rect.applying(transform)
                            selectionRows.insert(integersIn: Int(device.minY.rounded(.down))..<Int(device.maxY.rounded(.up)))
                        }
                        guard let before = plain.bitmapData, let after = selected.bitmapData,
                              plain.bytesPerRow == selected.bytesPerRow else { return XCTFail(label) }
                        let changed = (0..<plain.pixelsHigh).filter { y in
                            !selectionRows.contains(y)
                                && memcmp(before + y * plain.bytesPerRow, after + y * plain.bytesPerRow, plain.bytesPerRow) != 0
                        }
                        XCTAssertEqual(changed, [], "pixel rows a selection changed outside its own: \(label)")
                        func sample(_ line: NSRect) -> [UInt8] {
                            let point = NSPoint(x: line.maxX - 2, y: line.midY).applying(transform)
                            return bytes(selected, Int(point.x), Int(point.y))
                        }
                        XCTAssertEqual(sample(header), sample(body), "a selected header line: \(label)")
                    }
                }
            }
        }
    }

    /// Drawing a strip of a view — what a window redraws — paints in that
    /// strip what drawing the whole view paints there: the selection's rects
    /// are snapped BEFORE they are matched with the dirty rect, so a rect
    /// whose snapped edge reaches into the strip is drawn though its own edge
    /// stops at the strip's (matched first, the sliver was left unpainted).
    /// Strips along both edges of every selection rect, the rows a fraction
    /// of a device pixel off the grid, 1× and 2×, both spacings.
    @MainActor
    func testARedrawnStripOfASelectionIsWhatTheWholeDrawingPaintsThere() {
        let markdown = (1...8).map { "- item \($0) of a short list" }.joined(separator: "\n")
        for spacing in BodySpacing.allCases {
            let width: CGFloat = 500
            guard let string = rows(markdown, spacing, zoom: 1, width: width).first?.string else {
                XCTFail("\(spacing)"); continue
            }
            let view = selectedView(string, width: width).view
            guard let layoutManager = view.layoutManager as? DocumentSelectionLayoutManager else { continue }
            let placed = [PlacedView(view: view, place: 0, chips: [])]
            let edges = layoutManager.selectionRects(in: view).flatMap { [$0.minY - 1, $0.maxY] }
            XCTAssertFalse(edges.isEmpty, "\(spacing)")
            for scale in [1, 2] as [CGFloat] {
                for offset in [0.25, 0.5, 0.75] as [CGFloat] {
                    for top in edges {
                        let strip = NSRect(x: 0, y: top, width: width, height: 1)
                        func drawn(dirty: NSRect) -> Data {
                            let rep = drawnThroughTransform(placed, width: width, offset: offset, scale: scale) {
                                NSBezierPath(rect: strip).addClip()
                                layoutManager.drawSelection(in: dirty, of: $0)
                            }
                            return Data(bytes: rep.bitmapData!, count: rep.bytesPerRow * rep.pixelsHigh)
                        }
                        XCTAssertEqual(drawn(dirty: strip), drawn(dirty: view.bounds),
                                       "the strip at \(top): \(spacing) \(Int(scale))x offset \(offset)")
                    }
                }
            }
        }
    }

    /// A wrapped chip, a wrapped search match and a wrapped landing mark are
    /// filled on whole device pixels wherever the view sits (the fraction in
    /// the drawing transform, ¼, ½, ¾ pt at 1× and 2×): in a column through
    /// all its lines, from above its first line to below its last, every
    /// pixel is its fill (over the selection, when selected) or the ground —
    /// no lighter row where two of its lines meet (the landing mark's lines,
    /// filled one by one in a translucent colour, met on a pixel row both
    /// covered in part, until its rects were snapped) and no half-covered row
    /// along its top or bottom: the run starts and ends inside the text,
    /// whose view's own edges the view's clip cuts wherever it sits. The
    /// find bar's two colours (`SearchHighlight`: the other matches'
    /// translucent yellow, the focused match's orange) and the landing
    /// mark's (`FootnoteLandingMark.color`). The text is drawn without ink,
    /// so a column shows the fills alone. Selected (Select All) and not, both
    /// spacings, 100 % and 125 %.
    @MainActor
    func testAWrappedChipMatchOrMarkIsFilledOnWholeDevicePixels() {
        let words = Array(repeating: "unau", count: 30).joined(separator: " ")
        let prose = Array(repeating: "some prose", count: 12).joined(separator: " ")
        for spacing in BodySpacing.allCases {
            for zoom in [1.0, 1.25] as [CGFloat] {
                let width = 300 * zoom
                for kind in ["chip", "search match", "focused match", "landing mark"] {
                    let markdown = kind == "chip" ? "\(prose) `\(words)` \(prose)." : "\(prose) \(words) \(prose)."
                    guard let string = rows(markdown, spacing, zoom: zoom, width: width).first?.string else {
                        XCTFail("\(kind) \(spacing)"); continue
                    }
                    let text = NSMutableAttributedString(attributedString: string)
                    text.addAttribute(.foregroundColor, value: NSColor.clear, range: NSRange(location: 0, length: text.length))
                    let characters = text.string as NSString
                    let first = characters.range(of: "unau"), last = characters.range(of: "unau", options: .backwards)
                    let run = NSRange(location: first.location, length: NSMaxRange(last) - first.location)
                    for selected in [false, true] {
                        for scale in [1, 2] as [CGFloat] {
                            for offset in [0, 0.25, 0.5, 0.75] as [CGFloat] {
                                let label = "\(kind)\(selected ? ", selected" : "") \(spacing) @\(zoom) \(Int(scale))x offset \(offset)"
                                let view = selectedView(text, width: width).view
                                guard let layoutManager = view.layoutManager as? DocumentSelectionLayoutManager else { continue }
                                if !selected { layoutManager.selectionCoveredRange = nil }
                                switch kind {
                                case "search match", "focused match":
                                    let fill = kind == "search match" ? SearchHighlight.other : SearchHighlight.focused
                                    layoutManager.addTemporaryAttribute(.backgroundColor, value: fill, forCharacterRange: run)
                                case "landing mark":
                                    layoutManager.landingMark = (run, FootnoteLandingMark.color)
                                default:
                                    break
                                }
                                let lines = layoutManager.lineGlyphRects(
                                    forGlyphRange: layoutManager.glyphRange(forCharacterRange: run, actualCharacterRange: nil),
                                    origin: view.textContainerOrigin).rects
                                guard lines.count >= 3 else { XCTFail("the run wraps: \(label)"); continue }
                                let rep = drawnThroughTransform([PlacedView(view: view, place: 0, chips: [])], width: width,
                                                                offset: offset, scale: scale) { $0.draw($0.bounds) }
                                let transform = view.deviceTransform
                                func device(_ point: NSPoint) -> NSPoint { point.applying(transform) }
                                func row(_ y: CGFloat) -> CGFloat { device(NSPoint(x: 0, y: y)).y }
                                // Per column: the run's lines over it (one after another), from
                                // above the first to below the last.
                                var stray: [Int] = []
                                var columns = 0
                                for x in stride(from: CGFloat(2), to: width - 2, by: 5) {
                                    let over = lines.filter { $0.minX + 1 <= x && x <= $0.maxX - 1 }
                                    guard over.count >= 2, let upper = over.first, let lower = over.last else { continue }
                                    columns += 1
                                    let column = Int(device(NSPoint(x: x, y: 0)).x)
                                    let rows = Int(row(upper.minY).rounded(.down)) - 2 ..< Int(row(lower.maxY).rounded(.up)) + 2
                                    XCTAssertTrue(rows.lowerBound >= 0 && rows.upperBound <= rep.pixelsHigh, label)
                                    // The fill, and what lies above and below the run.
                                    let shown = [bytes(rep, column, Int(row(over[over.count / 2].midY))),
                                                 bytes(rep, column, rows.lowerBound), bytes(rep, column, rows.upperBound - 1)]
                                    stray += rows.filter { !shown.contains(bytes(rep, column, $0)) }
                                    // Drawn: its fill is not the ground (a selected chip is
                                    // clipped out: the selection shows there).
                                    if !(selected && kind == "chip"), shown[0] == shown[1] { stray.append(-1) }
                                }
                                XCTAssertGreaterThan(columns, 20, "columns through two lines or more: \(label)")
                                XCTAssertEqual(Set(stray).sorted(), [], "rows neither the fill nor the ground: \(label)")
                            }
                        }
                    }
                }
            }
        }
    }

    /// A wrapped chip starts on the pixel row a one-line chip on its first
    /// line starts on, and ends on the row a one-line chip on its last line
    /// ends on, wherever the view sits — and so does a wrapped search match
    /// beside one-line matches, in either of the find bar's colours. Every
    /// run is filled on the rows its edges lie nearest to
    /// (`fillBackgroundRectArray`: one rule for all of them). Unselected,
    /// through the drawing transform, both spacings.
    @MainActor
    func testAWrappedChipOrMatchMeetsTheRowsOfAOneLineOneBesideIt() {
        let words = Array(repeating: "unau", count: 30).joined(separator: " ")
        let prose = Array(repeating: "some prose", count: 8).joined(separator: " ")
        let width: CGFloat = 300
        for spacing in BodySpacing.allCases {
            for kind in ["chip", "search match", "focused match"] {
                let markdown = kind == "chip" ? "\(prose) `one` and `\(words)` and `two` \(prose)."
                    : "\(prose) one and \(words) and two \(prose)."
                guard let string = rows(markdown, spacing, zoom: 1, width: width).first?.string else {
                    XCTFail("\(kind) \(spacing)"); continue
                }
                let text = NSMutableAttributedString(attributedString: string)
                text.addAttribute(.foregroundColor, value: NSColor.clear, range: NSRange(location: 0, length: text.length))
                let characters = text.string as NSString
                let first = characters.range(of: "unau"), last = characters.range(of: "unau", options: .backwards)
                let runs = [characters.range(of: "one"),
                            NSRange(location: first.location, length: NSMaxRange(last) - first.location),
                            characters.range(of: "two")]
                for scale in [1, 2] as [CGFloat] {
                    for offset in [0.25, 0.5, 0.75] as [CGFloat] {
                        let label = "\(kind) \(spacing) \(Int(scale))x offset \(offset)"
                        let view = selectedView(text, width: width).view
                        guard let layoutManager = view.layoutManager as? DocumentSelectionLayoutManager else { continue }
                        layoutManager.selectionCoveredRange = nil
                        if kind != "chip" {
                            let fill = kind == "search match" ? SearchHighlight.other : SearchHighlight.focused
                            for run in runs { layoutManager.addTemporaryAttribute(.backgroundColor, value: fill, forCharacterRange: run) }
                        }
                        let origin = view.textContainerOrigin
                        func lines(_ run: NSRange) -> [NSRect] {
                            layoutManager.lineGlyphRects(
                                forGlyphRange: layoutManager.glyphRange(forCharacterRange: run, actualCharacterRange: nil),
                                origin: origin).rects
                        }
                        guard let one = lines(runs[0]).first, let two = lines(runs[2]).first,
                              let firstLine = lines(runs[1]).first, let lastLine = lines(runs[1]).last,
                              one.minY == firstLine.minY, two.maxY == lastLine.maxY, firstLine.minY < lastLine.minY else {
                            XCTFail("a one-line run on the wrapped run's first and last line: \(label)"); continue
                        }
                        let rep = drawnThroughTransform([PlacedView(view: view, place: 0, chips: [])], width: width,
                                                        offset: offset, scale: scale) { $0.draw($0.bounds) }
                        let transform = view.deviceTransform
                        /// The first or last filled pixel row of the column through `rect`'s middle, near its edge.
                        func edgeRow(_ rect: NSRect, top: Bool) -> Int? {
                            let point = NSPoint(x: rect.midX, y: top ? rect.minY : rect.maxY).applying(transform)
                            let rows = (Int(point.y) - 3...Int(point.y) + 3).filter { bytes(rep, Int(point.x), $0)[3] > 0 }
                            return top ? rows.first : rows.last
                        }
                        XCTAssertNotNil(edgeRow(one, top: true), "drawn: \(label)")
                        XCTAssertEqual(edgeRow(firstLine, top: true), edgeRow(one, top: true), "the top row: \(label)")
                        XCTAssertEqual(edgeRow(lastLine, top: false), edgeRow(two, top: false), "the bottom row: \(label)")
                    }
                }
            }
        }
    }

    /// Every fill run's line rects in `view` (each `.backgroundColor` run of
    /// its text), as `fillBackgroundRectArray` fills them.
    private func chipFills(_ view: NSTextView, _ chips: [NSRange]) -> [(chip: NSRange, rects: [NSRect])] {
        guard let layoutManager = view.layoutManager as? DocumentSelectionLayoutManager else { return [] }
        return chips.map { chip in
            (chip, layoutManager.lineGlyphRects(
                forGlyphRange: layoutManager.glyphRange(forCharacterRange: chip, actualCharacterRange: nil),
                origin: view.textContainerOrigin).rects)
        }
    }

    /// `string` without ink, its chips (`.backgroundColor` runs) in an
    /// unmistakable colour, and those runs.
    private func redChipped(_ string: NSAttributedString) -> (text: NSAttributedString, chips: [NSRange]) {
        let text = NSMutableAttributedString(attributedString: string)
        let whole = NSRange(location: 0, length: text.length)
        text.addAttribute(.foregroundColor, value: NSColor.clear, range: whole)
        var chips: [NSRange] = []
        string.enumerateAttribute(.backgroundColor, in: whole) { value, range, _ in
            guard value != nil else { return }
            chips.append(range)
            text.addAttribute(.backgroundColor, value: Self.chipRed, range: range)
        }
        return (text, chips)
    }

    /// A chip — on one line or a line of a wrapped one — is filled on the
    /// device columns AppKit aligns a one-line background run to in a
    /// window: its left side on the nearest column, its width rounded (not
    /// each side on its nearest column: measured 2026-12-04 in 1× and 2×
    /// windows, e.g. 150.20…230.56 filled 150…230, not to 231), so on the
    /// grid a one-line chip looks as it did; a wrapped chip's lines, filled
    /// out to every column their sides cut into until 1.17, look like it.
    /// Twenty chips of different widths and places, one of them wrapped;
    /// 1× and 2×, the view off the grid in y (the columns do not move).
    @MainActor
    func testAChipIsFilledOnTheColumnsAppKitAlignsAOneLineRunTo() {
        let lengths = [1, 2, 3, 5, 7, 4, 6, 9, 2, 8, 3, 11, 1, 6, 4, 10, 5, 2, 7, 3]
        let chips = lengths.enumerated().map { index, length in
            "`\("abcdefghijk".prefix(length))`" + String(repeating: " x", count: index % 3 + 1)
        }
        let markdown = "Some chips " + chips.joined(separator: " ") + " and `a chip long enough to run on from one line to the next one here`."
        func isRed(_ pixel: [UInt8]) -> Bool { Int(pixel[0]) - Int(pixel[1]) > 12 }
        let width: CGFloat = 330
        for spacing in BodySpacing.allCases {
            guard let string = rows(markdown, spacing, zoom: 1, width: width).first?.string else { XCTFail("\(spacing)"); continue }
            let (text, runs) = redChipped(string)
            XCTAssertEqual(runs.count, lengths.count + 1, "\(spacing)")
            for scale in [1, 2] as [CGFloat] {
                for offset in [0, 0.25, 0.5] as [CGFloat] {
                    let label = "\(spacing) \(Int(scale))x offset \(offset)"
                    let view = selectedView(text, width: width).view
                    (view.layoutManager as? DocumentSelectionLayoutManager)?.selectionCoveredRange = nil
                    let rep = drawnThroughTransform([PlacedView(view: view, place: 0, chips: [])], width: width,
                                                    offset: offset, scale: scale) { $0.draw($0.bounds) }
                    let transform = view.deviceTransform
                    var lines = 0
                    for (_, rects) in chipFills(view, runs) {
                        for fill in rects {
                            lines += 1
                            let device = fill.applying(transform).standardized
                            let left = Int(device.minX.rounded()), right = left + Int(device.width.rounded())
                            // A row inside the fill clear of glyphs (no ink is drawn).
                            let row = Int(device.minY.rounded()) + 1
                            let reds = (left - 3..<right + 3).filter { isRed(bytes(rep, $0, row)) }
                            XCTAssertEqual(reds.first, left, "left side of \(fill): \(label)")
                            XCTAssertEqual(reds.last.map { $0 + 1 }, right, "right side of \(fill): \(label)")
                        }
                    }
                    XCTAssertGreaterThan(lines, lengths.count + 1, "a wrapped chip among them: \(label)")
                }
            }
        }
    }

    /// An unselected chip is filled on the device pixel rows its box lies
    /// nearest to, as the selection and the landing mark are
    /// (`fillBackgroundRectArray` → `onDevicePixels`), so on the line next to
    /// a selection's edge it meets the selection on one row and never fills
    /// into it. AppKit filled a chip out to every row its edges cut into: in
    /// Compact, where one line's box meets the next one's, a chip on the line
    /// below a selection's last line (or above its first) filled the
    /// selection's edge row in the chip's colour (34 configurations).
    /// Items of a Compact list and lines of a paragraph broken by `<br>`, one
    /// line selected at a time, 1× and 2×, the fraction in the drawing
    /// transform.
    @MainActor
    func testAnUnselectedChipBesideASelectionStaysOnItsOwnRows() {
        let documents = [
            ("- item 1 of the list\n- `a chip` opens item 2\n- item 3 of the list\n- item 4 has `a chip`\n- item 5 of the list",
             ["item 1 of the list", "item 3 of the list", "item 5 of the list"]),
            ("Line one of the text<br>`a chip` opens line two<br>line three of the text<br>line four has `a chip`<br>line five",
             ["Line one of the text", "line three of the text", "line five"]),
        ]
        func isRed(_ pixel: [UInt8]) -> Bool { Int(pixel[0]) - Int(pixel[1]) > 12 }
        let width: CGFloat = 400
        for (markdown, selectedLines) in documents {
            guard let string = rows(markdown, .compact, zoom: 1, width: width).first?.string else {
                XCTFail(markdown); continue
            }
            let (text, chips) = redChipped(string)
            XCTAssertEqual(chips.count, 2, markdown)
            let characters = text.string as NSString
            for line in selectedLines {
                let selection = characters.range(of: line)
                for scale in [1, 2] as [CGFloat] {
                    for offset in [0, 0.25, 0.5, 0.75] as [CGFloat] {
                        let label = "\(markdown.prefix(6)) \(line) selected, \(Int(scale))x offset \(offset)"
                        let view = selectedView(text, width: width).view
                        guard let layoutManager = view.layoutManager as? DocumentSelectionLayoutManager else { continue }
                        layoutManager.selectionCoveredRange = selection
                        let rep = drawnThroughTransform([PlacedView(view: view, place: 0, chips: [])], width: width,
                                                        offset: offset, scale: scale) { $0.draw($0.bounds) }
                        let transform = view.deviceTransform
                        for (chip, rects) in chipFills(view, chips) {
                            guard rects.count == 1, let fill = rects.first else { XCTFail("one line: \(label)"); continue }
                            let device = fill.applying(transform).standardized
                            let box = Int(device.minY.rounded())..<Int(device.maxY.rounded())
                            // The space of "a chip": a column of its fill clear of glyphs.
                            let space = layoutManager.boundingRect(
                                forGlyphRange: NSRange(location: layoutManager.glyphIndexForCharacter(at: chip.location + 1),
                                                       length: 1), in: view.textContainer!)
                            let x = Int(NSPoint(x: space.midX + view.textContainerOrigin.x, y: 0).applying(transform).x)
                            let reds = (box.lowerBound - 4..<box.upperBound + 4).filter { isRed(bytes(rep, x, $0)) }
                            XCTAssertEqual(reds, Array(box), "the chip on its own rows: \(label)")
                        }
                    }
                }
            }
        }
    }

    /// A selected chip shows nothing of its own fill inside the selection:
    /// every pixel of its box — out to the columns AppKit fills it to, a row
    /// above and below — is what the same selection draws over the same text
    /// with no chip. Where a hole's left or right edge is the chip's own, the
    /// hole goes out to the whole device column, as AppKit fills the chip
    /// (`fillOutsideSelection`); left where it lay, the clip cut that column
    /// in part, and a column of the chip's colour showed at each end of every
    /// selected chip (x 110 and 158 at 1×, 221 and 317 at 2×). Chips
    /// in the middle of a line, at a line's end and start (around a `<br>`),
    /// at the text's end (the selection ends with it), in a right-to-left
    /// paragraph (a code run and a Hebrew one); under Select All, and under a
    /// selection that starts inside the first chip (its selected part: the
    /// column the selection's own edge cuts is a blend of both). 1× and 2×,
    /// the fraction in the drawing transform, both spacings.
    @MainActor
    func testASelectedChipShowsNothingOfItsFillInsideTheSelection() {
        let documents = [
            "Words and `a chip` in the middle, then the line ends with `a chip`<br>`a chip` opens this line and the text ends in `a chip`",
            "שלום עולם `a chip` ועוד מילים `קוד` בסוף",
        ]
        let width: CGFloat = 520
        for spacing in BodySpacing.allCases {
            for markdown in documents {
                guard let string = rows(markdown, spacing, zoom: 1, width: width).first?.string else {
                    XCTFail(markdown); continue
                }
                let (text, chips) = redChipped(string)
                XCTAssertEqual(chips.count, markdown.hasPrefix("Words") ? 4 : 2, markdown)
                let chipless = NSMutableAttributedString(attributedString: text)
                chipless.removeAttribute(.backgroundColor, range: NSRange(location: 0, length: chipless.length))
                let starts = markdown.hasPrefix("Words") ? [0, chips[0].location + 2] : [0]
                for start in starts {
                    for scale in [1, 2] as [CGFloat] {
                        for offset in [0, 0.25, 0.5, 0.75] as [CGFloat] {
                            let label = "\(markdown.prefix(5)) \(spacing) \(Int(scale))x offset \(offset)"
                                + (start > 0 ? ", from inside the first chip" : ", Select All")
                            let view = selectedView(text, width: width, start: start).view
                            let plain = selectedView(chipless, width: width, start: start).view
                            let with = drawnThroughTransform([PlacedView(view: view, place: 0, chips: [])], width: width,
                                                             offset: offset, scale: scale) { $0.draw($0.bounds) }
                            let without = drawnThroughTransform([PlacedView(view: plain, place: 0, chips: [])], width: width,
                                                                offset: offset, scale: scale) { $0.draw($0.bounds) }
                            let transform = view.deviceTransform
                            guard let layoutManager = view.layoutManager else { continue }
                            var compared = 0
                            var differ: [String] = []
                            for (chip, rects) in chipFills(view, chips) {
                                for fill in rects {
                                    var part = fill
                                    var skipFirstColumn = false
                                    if NSLocationInRange(start, chip), start > chip.location {
                                        // The selected part, from the selection's own edge.
                                        let glyph = layoutManager.glyphIndexForCharacter(at: start)
                                        let fragment = layoutManager.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
                                        let x = layoutManager.location(forGlyphAt: glyph).x + fragment.minX
                                            + view.textContainerOrigin.x
                                        part = NSRect(x: x, y: fill.minY, width: fill.maxX - x, height: fill.height)
                                        skipFirstColumn = true
                                    }
                                    let device = part.applying(transform).standardized
                                    let columns = Int(device.minX.rounded(.down)) + (skipFirstColumn ? 1 : -1)
                                        ..< Int(device.maxX.rounded(.up)) + 1
                                    let rows = Int(device.minY.rounded()) - 1 ..< Int(device.maxY.rounded()) + 1
                                    for x in columns {
                                        for y in rows {
                                            compared += 1
                                            if bytes(with, x, y) != bytes(without, x, y), differ.count < 4 {
                                                differ.append("(\(x), \(y)) \(bytes(with, x, y)) vs \(bytes(without, x, y))")
                                            }
                                        }
                                    }
                                }
                            }
                            XCTAssertGreaterThan(compared, 0, label)
                            XCTAssertEqual(differ, [], "the chip's fill inside the selection: \(label)")
                        }
                    }
                }
            }
        }
    }

    /// A selection that starts inside a wrapped chip's first line keeps the
    /// column its edge cuts as it is — the chip's unselected part beside the
    /// selection — whatever the chip's NEXT line is: `onFillSides` compares a
    /// hole only with the fill's lines on the hole's rows. It compared with
    /// every line, and where the next line's fill ended within a device pixel
    /// of the selection's edge, the edge moved onto it (the failing input:
    /// "wwww some words `aaaa … hhhhiiiiiiiii` tail" at 400 pt, 2×, selected
    /// from character 18: column 289 showed the selection). Searched as a
    /// probe searches (the words before the chip, its length) for
    /// such a selection edge at 1× and 2× — less than a pixel to the RIGHT of
    /// the next line's side: moved left onto it, the hole takes the column
    /// the edge cut (moved right, it takes none it did not cover; nothing
    /// shows) — and line 1 is drawn against the same text with the chip four
    /// characters longer, its line 1 unchanged.
    @MainActor
    func testASelectionsEdgeInsideAChipStaysWhateverTheChipsNextLine() throws {
        let renderer = MarkdownRenderer(theme: .cached(for: .light))
        let width: CGFloat = 400
        func layout(_ markdown: String) throws -> (text: NSAttributedString, chip: NSRange, lines: [NSRect],
                                                    view: SelectionPaintingView) {
            let (text, chips) = redChipped(try NSAttributedString(renderer.render(markdown), including: \.appKit))
            let view = selectedView(text, width: width).view
            let chip = try XCTUnwrap(chips.first, markdown)
            return (text, chip, chipFills(view, [chip]).first?.rects ?? [], view)
        }
        for scale in [1, 2] as [CGFloat] {
            /// The device columns a line of the chip is filled to.
            func sides(_ line: NSRect) -> [CGFloat] {
                let left = (line.minX * scale).rounded()
                return [left, left + (line.width * scale).rounded()]
            }
            var found = 0
            search: for prefix in 0..<40 {
                for extra in 0..<12 {
                    let words = "aaaa bbbb cccc dddd eeee ffff gggg hhhh" + String(repeating: "i", count: extra)
                    let start = String(repeating: "w", count: prefix) + " some words `"
                    let laid = try layout(start + words + "` tail")
                    guard laid.lines.count == 2, let layoutManager = laid.view.layoutManager else { continue }
                    let first = sides(laid.lines[0]), next = sides(laid.lines[1])
                    for character in laid.chip.location + 2 ..< NSMaxRange(laid.chip) {
                        let glyph = layoutManager.glyphIndexForCharacter(at: character)
                        let fragment = layoutManager.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
                        let origin = laid.view.textContainerOrigin
                        guard abs(fragment.minY + origin.y - laid.lines[0].minY) < 0.5 else { break }
                        let x = (layoutManager.location(forGlyphAt: glyph).x + fragment.minX + origin.x) * scale
                        guard first.allSatisfy({ abs(x - $0) >= 1 }), next.contains(where: { x > $0 && x - $0 < 1 }) else {
                            continue
                        }
                        let longer = try layout(start + words + "jjjj` tail")
                        guard longer.lines.count == 2, longer.lines[0] == laid.lines[0] else { continue }
                        let label = "\(Int(scale))x, \(prefix) w, \(extra) i, from character \(character)"
                        let drawings = [laid.text, longer.text].map { text -> NSBitmapImageRep in
                            let view = selectedView(text, width: width, start: character).view
                            return drawnThroughTransform([PlacedView(view: view, place: 0, chips: [])], width: width,
                                                         offset: 0, scale: scale) { $0.draw($0.bounds) }
                        }
                        var differ: [String] = []
                        let rows = Int((laid.lines[0].minY * scale).rounded())..<Int((laid.lines[0].maxY * scale).rounded())
                        for y in rows {
                            for column in 0..<drawings[0].pixelsWide
                            where bytes(drawings[0], column, y) != bytes(drawings[1], column, y) && differ.count < 3 {
                                differ.append("(\(column), \(y)) \(bytes(drawings[0], column, y)) vs \(bytes(drawings[1], column, y))")
                            }
                        }
                        XCTAssertEqual(differ, [], "line 1 drawn alike whatever line 2: \(label)")
                        found += 1
                        if found == 2 { break search }
                    }
                }
            }
            if scale == 2 { XCTAssertGreaterThan(found, 0, "a selection edge within a pixel of line 2's side at 2x") }
        }
    }

    /// Two fills that touch on a line meet on ONE device column: the left
    /// one ends on the column the right one starts on
    /// (`onDevicePixelGrid(_:beside:)`), so no column of the page shows
    /// between them and none is filled by both. Each run's width rounded on
    /// its own left a column of the page (a match and
    /// the wrapped rest of its chip, x 314 at 1×; one-line runs in the
    /// release) or covered one twice (a translucent match over a chip). A
    /// chip and a match right after it, the focused match and the next one
    /// (two calls of two colours: two code spans with nothing between are ONE
    /// fill call, AppKit merges a colour's adjacent runs, so they meet
    /// nowhere), a match inside a chip, a match inside a wrapped chip whose
    /// rest runs on to the next line, a match between the two rects of a
    /// chip split by direction (the chip's left rect meets the match's LAST
    /// letter: by the characters' order it met nothing);
    /// words of five widths before them (the meeting point at different
    /// fractions of a pixel), both find colours, 1× and 2×, the view off the
    /// grid. A line wrapped inside a chip split by direction, after "קוד ",
    /// Find "קוד": TextKit draws the line's last space at the paragraph's
    /// level, right of the match's ק (rule L1; by the typesetter's levels
    /// it stood left of the word and ק met nothing). A
    /// direction mark or a zero-width space between a chip and a match
    /// draws nothing: the match meets the chip behind it. A wrapped
    /// line all right to left in a left-to-right paragraph, "מילה `קוד עוד `":
    /// its last space (the chip's) is drawn right of the match's מ, though
    /// every glyph was typeset at one level (by the characters' order, and
    /// with L2 alone, the match met nothing). A tab inside a fill holds a
    /// place and is filled: the fill meets its neighbours there, left to
    /// right and right to left; a chip that ends in a U+200C meets the match
    /// after it; a joiner (U+200D, U+200C), U+034F or a combining mark between
    /// a chip and a match holds no place: they meet (the
    /// tab and the chip's U+200C lost their neighbour, the rest
    /// never had one). An unfilled tab between a chip and a match in a
    /// right-to-left paragraph is drawn 0 wide: they meet across it (the
    /// release did not). A default-ignorable character TextKit draws with an
    /// advance of its own (U+3164, U+FFA0) holds a place: a chip that starts
    /// or ends with one meets the match beside it; a combining mark that has
    /// no glyph property (the Devanagari i-matra, Thai U+0E34) holds none
    /// (a page column between them; the i-matra case as
    /// in the release, its twin with U+093E fixed too). A lone Hangul
    /// vowel or final, which TextKit marks non-base, holds a place, also
    /// right after a joiner, as U+3164 does there; a match on a Khmer
    /// subscript letter is filled over its whole cluster, and the chip
    /// beside the cluster's base meets it. Where two
    /// fills meet is found by POSITION: every fill's line rects, two of them
    /// touching on a line. No ink is drawn.
    @MainActor
    func testFillsThatTouchMeetOnOneDeviceColumn() throws {
        let renderer = MarkdownRenderer(theme: .cached(for: .light))
        // `wrapAfter`: the width is the one at which the first line ends right after it; `aLine`: one at which
        // a wrapped line reads these words (the chip's own last space and the one after it end that line).
        // Six chips so the meeting falls on six fractions of a pixel (a wrapped line starts at x 0 whatever the prefix).
        let allRightToLeft = ["קוד עוד", "קוד עולם", "שלום עוד", "ק", "קוד עוד שלום", "אבג"].map {
            ("aa bb cc dd ee ff gg hh ii jj kk ll mm nn oo pp qq מילה `\($0) ` xyzxyzxyzxyz", "מילה \($0)")
        }
        let aLine = Dictionary(uniqueKeysWithValues: allRightToLeft)
        // An unfilled tab between a chip and a match, drawn 0 wide in a right-to-left paragraph (only the
        // unprefixed one is). The text after the tab starts at a tab stop, so the fraction of a pixel they meet
        // on comes from the offset: four of them. The match is the right fill (drawn last, an overlap shows).
        let tabDrawnWithNoWidth = [("שלום abc\t`def` סוף", "abc"), ("שלום עולם\t`קוד` סוף", "עולם")]
        // Default-ignorable yet drawn with an advance of its own: holds a place. At four zooms: where
        // the fills meet falls on another fraction of a pixel at each (the offset moves the drawing up and down
        // only), and the right-to-left one (a right-to-left paragraph only unprefixed) parted at 0.9 and 1.25.
        // A lone Hangul vowel or final is marked non-base, yet drawn on its own: a vowel, a final and an
        // archaic final from another font (U+11F9, 13 pt), after a match and (right to left) before one. Not one
        // of the extended blocks (U+A960–A97F, U+D7B0–D7FF): TextKit marks those as plain glyphs (properties 0,
        // measured 2026-12-06), so the non-base rule never meets them. The word joiner at the end makes the
        // left-to-right text not plain (`isPlain`), so the whole rule decides. And after a joiner, where
        // NSString's lookups disagree, U+3164 and a lone vowel each in a rect of their own.
        let drawnIgnorable = [("abc xyz`\u{3164}code` end", "xyz"), ("abc xyz`\u{FFA0}code` end", "xyz"),
                              ("שלום `קוד\u{3164}`עולם סוף", "עולם"),
                              ("abc xyz`\u{1161}code` end\u{2060}", "xyz"), ("abc xyz`\u{1175}code` end\u{2060}", "xyz"),
                              ("abc xyz`\u{11A8}code` end\u{2060}", "xyz"), ("abc xyz`\u{11F9}code` end\u{2060}", "xyz"),
                              ("שלום `קוד\u{1161}`עולם סוף", "עולם"),
                              ("abc e\u{200D}`\u{3164}code` xyz", "e"), ("abc e\u{200D}`\u{1161}code` xyz", "e")]
        // Find matches lam-alef's alef (a null glyph in the lam's rect, a sequence of its own): two such matches
        // meet, and so does the chip beside the lam (as in the release). At four zooms too:
        // in the right-to-left paragraph the chip's meeting parted off zoom 1 only (0.7, 1x).
        let lamAlef = [("كلوا حلالا طيبا", "\u{0627}"), ("قل لا`code` الآن", "\u{0627}")]
        let cases: [(markdown: String, term: String?, wrapAfter: String?)] = [
            ("`chip`match then words", "match", nil),
            ("AVAVAV then words", "AV", nil),
            ("a `some chip here` b", "chip", nil),
            ("- an item with a long `wrapped chip inside a list item that runs past the end of the line` tail", "chip", nil),
            ("abc `abc קוד`עולם xyz", "עולם", nil),
            ("aa bb cc dd ee ff gg hh ii jj kk ll mm nn oo pp qq `קוד עולם` xyz", "קוד", "קוד "),
            ("abc `abc קוד`\u{200F}עולם xyz", "עולם", nil),
            ("abc `abc קוד`\u{200B}עולם xyz", "עולם", nil),
            ("xy `foo\tbar` z", "foo", nil), ("xy abc`\tcode` xyz", "abc", nil), ("xy `abc`\tdef xyz", "\tdef", nil),
            // The same with a word joiner at the end: not plain text (`isPlain`), so the whole rule decides.
            ("xy `foo\tbar` z\u{2060}", "foo", nil), ("xy abc`\tcode` xyz\u{2060}", "abc", nil),
            ("xy `abc`\tdef xyz\u{2060}", "\tdef", nil),
            ("aa `קוד\tעולם` xyz", "קוד", nil),
            ("abc `می\u{200C}`خواهم xyz", "خواهم", nil), ("abc `می`\u{200C}خواهم xyz", "خواهم", nil),
            ("`chip`\u{200D}match then words", "match", nil), ("`chip`\u{200C}match then words", "match", nil),
            ("`chip`\u{034F}match then words", "match", nil), ("`chiq`\u{0301}match then words", "match", nil),
            ("abc `abc קוד`\u{200D}עולם xyz", "עולם", nil), ("abc `abc קוד`\u{0301}עולם xyz", "עולם", nil),
            // A mark with no glyph property (the i-matra, Thai U+0E34) holds no place; the twin's has one.
            ("abc \u{0915}\u{093F}`code` xyz", "\u{0915}", nil), ("abc \u{0915}\u{093E}`code` xyz", "\u{0915}", nil),
            ("`chip\u{0E01}`\u{0E34}match then words", "match", nil),
            // Find matches the subscript letter of a Khmer cluster, and its fill covers the whole cluster, base
            // and all: the chip beside the base meets it (as in the release), and so do two such matches.
            // The chip after the cluster met it before the rule too: a guard that the rule leaves that side alone.
            ("abc `code`\u{1780}\u{17D2}\u{1780} xyz", "\u{1780}", nil), ("abc \u{1780}\u{17D2}\u{1780}`code` xyz", "\u{1780}", nil),
            ("\u{1780}\u{17D2}\u{1780}\u{1780}\u{17D2}\u{1780} words", "\u{1780}", nil),
        ] + allRightToLeft.map { ($0.0, "מילה", nil) } + tabDrawnWithNoWidth.map { ($0.0, $0.1, nil) }
            + drawnIgnorable.map { ($0.0, $0.1, nil) } + lamAlef.map { ($0.0, $0.1, nil) }
        for (markdown, term, wrapAfter) in cases {
            var met = 0
            let atFourZooms = (drawnIgnorable + lamAlef).contains { $0.0 == markdown }
            for (prefix, zoom) in ["", "i ", "W ", "mm ", "iii "].flatMap({ prefix in
                (atFourZooms ? [1, 0.7, 0.9, 1.25] : [1] as [CGFloat]).map { (prefix, $0) }
            }) {
                let renderer = zoom == 1 ? renderer : MarkdownRenderer(theme: .cached(for: .light), fontScale: zoom)
                let text = NSMutableAttributedString(attributedString: try NSAttributedString(
                    renderer.render(markdown.hasPrefix("- ") ? "- " + prefix + markdown.dropFirst(2) : prefix + markdown),
                    including: \.appKit))
                let width = try wrapAfter.map { try self.width(text, firstLineEndingAfter: $0) }
                    ?? aLine[markdown].map { self.width(text, aLineReading: $0) } ?? 400
                let whole = NSRange(location: 0, length: text.length)
                text.addAttribute(.foregroundColor, value: NSColor.clear, range: whole)
                text.enumerateAttribute(.backgroundColor, in: whole) { value, range, _ in
                    if value != nil { text.addAttribute(.backgroundColor, value: Self.chipRed, range: range) }
                }
                for focused in (term == nil ? [nil] : [nil, 0]) as [Int?] {
                    let view = selectedView(text, width: width).view
                    guard let layoutManager = view.layoutManager as? DocumentSelectionLayoutManager else { continue }
                    layoutManager.selectionCoveredRange = nil
                    if let term { applyNSSearchHighlight(in: view, term: term, focusedOccurrence: focused) }
                    met += fillsMeetOnOneColumn(view, layoutManager, text: text, term: term, width: width,
                                                offsets: tabDrawnWithNoWidth.contains { $0.0 == markdown }
                                                    ? [0, 0.25, 0.5, 0.75] : [0, 0.5],
                                                name: "\(prefix)\(markdown.prefix(24)) zoom \(zoom) focused \(focused != nil)")
                }
            }
            XCTAssertGreaterThan(met, 0, "fills meet: \(markdown)")
        }
    }

    /// Draws `view` (its fills: each match of `term` and each run of the
    /// text's background outside them) at 1× and 2× and at each offset, and
    /// checks every place two fills meet on a line: the left fill up to the
    /// column they meet on, the right one from it. The meetings checked.
    private func fillsMeetOnOneColumn(_ view: SelectionPaintingView, _ layoutManager: DocumentSelectionLayoutManager,
                                      text: NSAttributedString, term: String?, width: CGFloat, offsets: [CGFloat],
                                      name: String) -> Int {
        let whole = NSRange(location: 0, length: text.length)
        var checked = 0
        let matches = term.map { searchMatchRanges(in: text.string, term: $0) } ?? []
        // Every fill: each match (a temporary background wins where it lies) and each run of the
        // text's background outside the matches.
        var fills = matches
        text.enumerateAttribute(.backgroundColor, in: whole) { value, range, _ in
            guard value != nil else { return }
            var start = range.location
            for match in matches where NSIntersectionRange(match, range).length > 0 {
                if match.location > start { fills.append(NSRange(location: start, length: match.location - start)) }
                start = max(start, NSMaxRange(match))
            }
            if start < NSMaxRange(range) { fills.append(NSRange(location: start, length: NSMaxRange(range) - start)) }
        }
        // Where two fills meet: a line rect of one ending where a line rect of another starts, on one line.
        let origin = view.textContainerOrigin
        let lineRects = fills.map {
            layoutManager.lineGlyphRects(forGlyphRange: layoutManager.glyphRange(forCharacterRange: $0,
                                                                                 actualCharacterRange: nil),
                                         origin: origin).rects
        }
        var meetings: [(x: CGFloat, y: CGFloat, left: NSRect, right: NSRect)] = []
        for (one, lefts) in lineRects.enumerated() {
            for (other, rights) in lineRects.enumerated() where other != one {
                for left in lefts {
                    for right in rights where abs(left.maxX - right.minX) < 0.01
                        && left.minY < right.maxY && left.maxY > right.minY {
                        meetings.append((right.minX, left.midY, left, right))
                    }
                }
            }
        }
        for scale in [1, 2] as [CGFloat] {
            for offset in offsets {
                let label = "\(name) \(Int(scale))x offset \(offset)"
                let rep = drawnThroughTransform([PlacedView(view: view, place: 0, chips: [])], width: width,
                                                offset: offset, scale: scale) { $0.draw($0.bounds) }
                let transform = view.deviceTransform
                for meeting in meetings {
                    let point = NSPoint(x: meeting.x, y: meeting.y).applying(transform)
                    let column = Int(point.x.rounded()), row = Int(point.y)
                    // Each fill's own colour, from the middle of its line rect.
                    let leftInk = bytes(rep, Int(NSPoint(x: meeting.left.midX, y: 0).applying(transform).x), row)
                    let rightInk = bytes(rep, Int(NSPoint(x: meeting.right.midX, y: 0).applying(transform).x), row)
                    XCTAssertTrue(leftInk[3] > 0 && rightInk[3] > 0, "both drawn: \(label)")
                    XCTAssertEqual(bytes(rep, column - 1, row), leftInk, "the left fill up to the column they meet on: \(label)")
                    XCTAssertEqual(bytes(rep, column, row), rightInk, "the right fill from it: \(label)")
                    checked += 1
                }
            }
        }
        return checked
    }

    /// Plain text (`isPlain`) takes the two glyphs right beside a fill as
    /// its neighbours, with no line's levels read and no character looked at
    /// (2000 left-to-right chips cost 7 % more with the whole rule): only
    /// text in which nothing can put a glyph at another bidi level than 0 or
    /// make one hold no place (`holdsAPlace`). One character of each kind,
    /// a right-to-left paragraph or a writing direction makes a text not
    /// plain; curly quotes, dashes, a tab, CJK and an emoji do not.
    func testOnlyTextWithNothingRightToLeftOrIgnorableIsPlain() {
        let leftToRight = NSMutableParagraphStyle()
        leftToRight.baseWritingDirection = .leftToRight   // not the user's language
        let plain = "Plain text with `code`, a tab\there, \u{201C}quotes\u{201D}, a dash \u{2014} 漢字 and \u{1F680}."
        func text(_ string: String) -> NSAttributedString {
            NSAttributedString(string: string, attributes: [.paragraphStyle: leftToRight])
        }
        XCTAssertTrue(Manager.isPlain(text(plain)))
        let kinds: [(String, String)] = [
            ("a Hebrew letter", "\u{05E7}"), ("an Arabic letter", "\u{0628}"), ("an Arabic-Indic digit", "\u{0663}"),
            ("a Syriac letter", "\u{0710}"), ("an Arabic presentation form", "\u{FB50}"), ("Adlam, plane 1", "\u{1E900}"),
            ("a right-to-left mark", "\u{200F}"), ("a left-to-right mark", "\u{200E}"), ("an embedding", "\u{202A}"),
            ("an isolate", "\u{2067}"), ("a zero-width joiner", "\u{200D}"), ("a zero-width non-joiner", "\u{200C}"),
            ("a grapheme joiner", "\u{034F}"), ("a soft hyphen", "\u{00AD}"), ("a word joiner", "\u{2060}"),
            ("a variation selector", "\u{FE0F}"), ("a tag, plane 14", "\u{E0041}"), ("a combining mark", "e\u{0301}"),
        ]
        for (kind, characters) in kinds {
            XCTAssertFalse(Manager.isPlain(text(plain + characters)), kind)
        }
        let rightToLeft = NSMutableParagraphStyle()
        rightToLeft.baseWritingDirection = .rightToLeft
        XCTAssertFalse(Manager.isPlain(NSAttributedString(string: plain, attributes: [.paragraphStyle: rightToLeft])),
                       "a right-to-left paragraph")
        let embedded = NSMutableAttributedString(attributedString: text(plain))
        embedded.addAttribute(.writingDirection, value: [NSWritingDirection.rightToLeft.rawValue
                                                            | NSWritingDirectionFormatType.embedding.rawValue],
                              range: NSRange(location: 6, length: 4))
        XCTAssertFalse(Manager.isPlain(embedded), "a writing direction")
    }

    /// Whether a text is plain is found once and kept until the text
    /// changes (`processEditing`): a view that drew plain text and is then
    /// given text that is not plain takes the whole rule — the unfilled tab
    /// a right-to-left paragraph draws 0 wide is passed, a joiner holds no
    /// place, and the fills on their two sides meet on one column.
    func testATextThatChangesIsLookedAtAgain() throws {
        let renderer = MarkdownRenderer(theme: .cached(for: .light))
        func filled(_ markdown: String) throws -> NSMutableAttributedString {
            let text = NSMutableAttributedString(attributedString: try NSAttributedString(renderer.render(markdown),
                                                                                           including: \.appKit))
            let whole = NSRange(location: 0, length: text.length)
            text.addAttribute(.foregroundColor, value: NSColor.clear, range: whole)
            text.enumerateAttribute(.backgroundColor, in: whole) { value, range, _ in
                if value != nil { text.addAttribute(.backgroundColor, value: Self.chipRed, range: range) }
            }
            return text
        }
        let plain = try filled("abc `abc def`ghi xyz")
        XCTAssertTrue(DocumentSelectionLayoutManager.isPlain(plain), "the first text is plain")
        var met = 0
        for (markdown, term) in [("שלום עולם\t`קוד` סוף", "עולם"), ("abc `abc קוד`\u{200D}עולם xyz", "עולם")] {
            let text = try filled(markdown)
            let view = selectedView(text, width: 400).view
            guard let layoutManager = view.layoutManager as? DocumentSelectionLayoutManager,
                  let storage = view.textStorage, let container = view.textContainer else {
                return XCTFail("no document selection layout manager")
            }
            layoutManager.selectionCoveredRange = nil
            // A background pass over the plain text, in the same storage, then the text itself (laid out
            // again: the meetings are read from its line rects before it is drawn).
            storage.setAttributedString(plain)
            _ = drawnThroughTransform([PlacedView(view: view, place: 0, chips: [])], width: 400, offset: 0,
                                      scale: 1) { $0.draw($0.bounds) }
            storage.setAttributedString(text)
            layoutManager.ensureLayout(for: container)
            applyNSSearchHighlight(in: view, term: term, focusedOccurrence: nil)
            met += fillsMeetOnOneColumn(view, layoutManager, text: text, term: term, width: 400,
                                        offsets: [0, 0.25, 0.5, 0.75], name: "after plain text: \(markdown)")
        }
        XCTAssertGreaterThan(met, 0, "fills meet")
    }

    /// A storage that takes another's place under the same layout manager
    /// is looked at again: neither way calls `processEditing`; both are
    /// told by the storage held weakly in the flag (the plain storage is
    /// kept alive to the end, so the other can never be given its address).
    /// Plain text drawn first; the text then drawn is not plain, and its
    /// fills meet across the unfilled tab a right-to-left paragraph draws
    /// 0 wide, and across a joiner. Without the storage compared, both keep
    /// the plain flag — whatever the allocator does (an identity
    /// check by address could be failed only when a freed storage's address
    /// came back).
    func testAStorageThatTakesAnothersPlaceIsLookedAtAgain() throws {
        let renderer = MarkdownRenderer(theme: .cached(for: .light))
        func filled(_ markdown: String) throws -> NSMutableAttributedString {
            let text = NSMutableAttributedString(attributedString: try NSAttributedString(renderer.render(markdown),
                                                                                           including: \.appKit))
            let whole = NSRange(location: 0, length: text.length)
            text.addAttribute(.foregroundColor, value: NSColor.clear, range: whole)
            text.enumerateAttribute(.backgroundColor, in: whole) { value, range, _ in
                if value != nil { text.addAttribute(.backgroundColor, value: Self.chipRed, range: range) }
            }
            return text
        }
        let plain = try filled("abc `abc def`ghi xyz")
        XCTAssertTrue(DocumentSelectionLayoutManager.isPlain(plain), "the first text is plain")
        var met = 0
        for (markdown, term) in [("שלום עולם\t`קוד` סוף", "עולם"), ("abc `abc קוד`\u{200D}עולם xyz", "עולם")] {
            let text = try filled(markdown)
            let view = selectedView(text, width: 400).view
            guard let layoutManager = view.layoutManager as? DocumentSelectionLayoutManager,
                  let container = view.textContainer else {
                return XCTFail("no document selection layout manager")
            }
            layoutManager.selectionCoveredRange = nil
            func drawPlain() {
                _ = drawnThroughTransform([PlacedView(view: view, place: 0, chips: [])], width: 400, offset: 0,
                                          scale: 1) { $0.draw($0.bounds) }
            }
            for way in ["replaced", "another added"] {
                // A background pass over plain text in a storage of its own, then the text in a storage that
                // takes its place (no `processEditing` on the manager in either).
                let first = NSTextStorage(attributedString: plain)
                layoutManager.replaceTextStorage(first)
                drawPlain()
                let second = NSTextStorage(attributedString: text)
                if way == "replaced" {
                    layoutManager.replaceTextStorage(second)
                } else {
                    first.removeLayoutManager(layoutManager)
                    second.addLayoutManager(layoutManager)
                }
                layoutManager.ensureLayout(for: container)
                applyNSSearchHighlight(in: view, term: term, focusedOccurrence: nil)
                met += fillsMeetOnOneColumn(view, layoutManager, text: text, term: term, width: 400,
                                            offsets: [0, 0.25, 0.5, 0.75], name: "\(way): \(markdown)")
                withExtendedLifetime((first, second)) {}
            }
        }
        XCTAssertGreaterThan(met, 0, "fills meet")
    }

    /// The place rule looks a composed character sequence up once, not once
    /// per character of it (`holdsAPlace`): the lookup scans to both ends of
    /// the sequence, and a run of K joiners or marks after a letter is ONE
    /// sequence, so asking about each of them cost K × K
    /// (8 000 U+200D beside a chip, 2.6 s per draw; 41 ms in the
    /// release). Both places that ask about every glyph they pass: the walk
    /// from a fill to its neighbours (`glyphRectsOfFillsBeside`) and a
    /// line's drawn order with a glyph Unicode's rule L1 resets
    /// (`drawnLine`, the space a right-to-left line ends with). A joiner
    /// (U+200D) and a spacing mark with no glyph property (U+093F); one line
    /// wide enough for the whole run. Cost at 8 K against K, CPU time
    /// (linear about 8, quadratic about 64).
    func testARunOfJoinersOrMarksIsLookedAtOnce() {
        for (name, unit) in [("U+200D", "\u{200D}"), ("U+093F", "\u{093F}")] {
            for (place, prefix, suffix) in [("the walk", "w ", " end"), ("a line's drawn order", "\u{05E7}\u{05D5}\u{05D3} w ", " שלום ")] {
                let result = CostScaling.compare(small: 400, limit: 20) { count in
                    let text = NSMutableAttributedString(string: prefix + "c0" + String(repeating: unit, count: count) + "zq" + suffix,
                                                         attributes: [.font: NSFont.systemFont(ofSize: 14)])
                    let chip = NSRange(location: (prefix as NSString).length, length: 2)
                    text.addAttribute(.backgroundColor, value: Self.chipRed, range: chip)
                    let view = selectedView(text, width: 1_000_000).view
                    guard let manager = view.layoutManager as? DocumentSelectionLayoutManager else {
                        XCTFail("no document selection layout manager")
                        return {}
                    }
                    var line = NSRange()
                    _ = manager.lineFragmentRect(forGlyphAt: 0, effectiveRange: &line)
                    XCTAssertEqual(NSMaxRange(line), manager.numberOfGlyphs, "\(name), \(place): one line")
                    if place == "the walk" {
                        return { _ = manager.glyphRectsOfFillsBeside(chip, origin: .zero) }
                    }
                    guard case .mixed = manager.drawnLine(line) else {
                        XCTFail("\(name): a line split by direction")
                        return {}
                    }
                    return { _ = manager.drawnLine(line) }
                }
                XCTAssertLessThan(result.ratio, 20, "\(name), \(place): \(result)")
            }
        }
    }

    /// A line's glyphs from left to right (`drawnLine(levels:)`: Unicode's
    /// reordering, L2, of the bidi levels TextKit laid them out at) stand
    /// where TextKit draws them: along that order no glyph starts left of
    /// the one before (an Arabic letter drawn as two glyphs: both where the
    /// letter is). One level is `.oneWay` (the characters' order, or its
    /// reverse). Two fills that meet on a line split by direction are found
    /// in this order (`glyphRectsOfFillsBeside`), so it must be TextKit's.
    /// The typesetter's levels are from before rule L1 and TextKit draws a
    /// line's trailing white space at the paragraph's level: L1 first
    /// (`levelsAsDrawn`), then L2 — every line of wrapped paragraphs at four
    /// widths, a line wrapped after "קוד " inside a chip among them (at one
    /// line and width a test missed that L2 alone put that
    /// space left of the word TextKit draws it right of). A tab holds a
    /// place: a wrapped line of right-to-left words and a tab, the tab after
    /// them or before them, reads its paragraph's direction from where the
    /// tab is drawn. A soft hyphen where the line wraps is drawn as a hyphen
    /// inside its run, not at the paragraph's side.
    @MainActor
    func testALinesDrawnOrderIsTheOrderTextKitDrawsItsGlyphsIn() throws {
        typealias Manager = DocumentSelectionLayoutManager
        XCTAssertEqual(Manager.drawnLine(levels: [0, 0, 0]), .oneWay)
        XCTAssertEqual(Manager.drawnLine(levels: [1, 1]), .oneWay)
        XCTAssertEqual(Manager.drawnLine(levels: [0, 0, 1, 1, 1, 0]),
                       .mixed(order: [0, 1, 4, 3, 2, 5], place: [0, 1, 4, 3, 2, 5]))
        // A right-to-left paragraph holding a left-to-right word: the word reads left to right inside it.
        XCTAssertEqual(Manager.drawnLine(levels: [1, 1, 2, 2, 1]), .mixed(order: [4, 2, 3, 1, 0], place: [4, 3, 1, 2, 0]))
        // Digits inside right-to-left words inside a left-to-right paragraph.
        XCTAssertEqual(Manager.drawnLine(levels: [0, 1, 2, 2, 1, 0]),
                       .mixed(order: [0, 4, 2, 3, 1, 5], place: [0, 4, 2, 3, 1, 5]))
        let renderer = MarkdownRenderer(theme: .cached(for: .light))
        for markdown in ["abc `abc קוד`עולם xyz", "abc עולם`abc קוד` xyz", "שלום abc 123 עולם, x",
                         "abc مرحبا 42 بالعالم def", "עולם`ab` x"] {
            let text = try NSAttributedString(renderer.render(markdown), including: \.appKit)
            let view = selectedView(text, width: 400).view
            let manager = try XCTUnwrap(view.layoutManager as? DocumentSelectionLayoutManager)
            var line = NSRange()
            _ = manager.lineFragmentRect(forGlyphAt: 0, effectiveRange: &line)
            var levels = [UInt8](repeating: 0, count: line.length)
            let count = levels.withUnsafeMutableBufferPointer {
                manager.getGlyphs(in: line, glyphs: nil, properties: nil, characterIndexes: nil, bidiLevels: $0.baseAddress)
            }
            guard case .mixed(let order, _) = Manager.drawnLine(levels: Array(levels.prefix(count))) else {
                XCTFail("split by direction: \(markdown)")
                continue
            }
            XCTAssertEqual(order.count, line.length, markdown)
            // Where TextKit draws each glyph: its rect as a selection's (a mark's is its letter's); a line end has
            // none (drawn at the line's start, nothing to meet).
            let drawn = order.compactMap { glyph in
                manager.lineGlyphRects(forGlyphRange: NSRange(location: line.location + glyph, length: 1), origin: .zero)
                    .rects.first.map { (glyph, $0.minX) }
            }
            XCTAssertGreaterThanOrEqual(drawn.count, markdown.count - 4, markdown)
            for (left, right) in zip(drawn, drawn.dropFirst()) {
                XCTAssertLessThanOrEqual(left.1, right.1 + 0.01, "\(markdown): glyph \(left.0) then \(right.0)")
            }
        }
        // Rule L1: a separator, and the white space before one or at the line's end, take the paragraph's level.
        XCTAssertEqual(Manager.resetByRuleL1([.other, .space, .other, .space, .space]), [false, false, false, true, true])
        XCTAssertEqual(Manager.resetByRuleL1([.other, .space, .separator, .other, .space]), [false, true, true, false, true])
        XCTAssertEqual(Manager.levelsAsDrawn([0, 1, 1, 1], reset: [false, false, false, true], paragraphLevel: 0),
                       [0, 1, 1, 0])
        XCTAssertEqual(Manager.lineEndRole(of: 0x20), .space)
        XCTAssertEqual(Manager.lineEndRole(of: 0x2028), .space)
        XCTAssertEqual(Manager.lineEndRole(of: 0x09), .separator)
        XCTAssertEqual(Manager.lineEndRole(of: 0xA0), .other)
        let wrapped = "aa bb cc dd ee ff gg hh ii jj kk ll mm nn oo pp qq `קוד עולם` xyz"
        let wrappedText = try NSAttributedString(renderer.render(wrapped), including: \.appKit)
        // A left-to-right paragraph whose wrapped line is all right to left: its last space is drawn at
        // the line's right end, with a width — only where TextKit drew it tells the paragraph's level.
        let allHebrewLine = "abc עולם שלום מילה קוד עוד שלום עולם מילה abc"
        var moved = 0, wrapChecked = false, allHebrewChecked = false, hyphenChecked = false
        let hebrewOnly = { (line: String) in !line.contains { $0.isASCII && $0.isLetter } }
        let tabAfter = "abc קוד\tעולם def", tabBefore = "aa bb cc dd ee ff gg `\tקוד עולם`", hyphen = "i abc abc קוד\u{AD}עולם xyz"
        let tabAfterText = try NSAttributedString(renderer.render(tabAfter), including: \.appKit)
        let tabBeforeText = try NSAttributedString(renderer.render(tabBefore), including: \.appKit)
        let hyphenText = try NSAttributedString(renderer.render(hyphen), including: \.appKit)
        let tabAfterWidth = try XCTUnwrap(width(tabAfterText, aLineWhere: { $0.hasSuffix("\t") && hebrewOnly($0) }),
                                          "a line of Hebrew words and the tab after them")
        // Plain text puts a tab alone on its line (it fills to its stop, the word goes on); a chip that starts with
        // a tab gives the line "\tקוד ".
        let tabBeforeWidth = try XCTUnwrap(width(tabBeforeText, aLineWhere: {
            $0.hasPrefix("\t") && $0.count > 1 && hebrewOnly($0)
        }), "a line of a tab and the Hebrew words after it")
        for (markdown, widths) in [(wrapped, [try width(wrappedText, firstLineEndingAfter: "קוד "), 260, 160, 100]),
                                   ("שלום abc def ghi jkl mno pqr stu vwx yz עולם", [400, 260, 160, 100]),
                                   ("abc קוד עולם שלום מילה abc def עוד קוד מילה", [400, 260, 160, 100]),
                                   (allHebrewLine, [260, 160, 100, 80]),
                                   ("- שלום abc def `ghi jkl` mno עולם", [400, 260, 160, 100]),
                                   ("שלום abc\tdef עולם ghi", [400]), ("abc שלום\tעולם def", [400]),
                                   ("שלום עולם\tabc def", [400]), (tabAfter, [tabAfterWidth]), (tabBefore, [tabBeforeWidth]),
                                   (hyphen, [try width(hyphenText, firstLineEndingAfter: "קוד\u{AD}")])] as [(String, [CGFloat])] {
            let text = try NSAttributedString(renderer.render(markdown), including: \.appKit)
            if markdown.contains("\t") { XCTAssertTrue(text.string.contains("\t"), "a tab kept: \(markdown)") }
            for width in widths {
                let manager = try XCTUnwrap(selectedView(text, width: width).view.layoutManager
                                            as? DocumentSelectionLayoutManager)
                let string = text.string as NSString
                var index = 0
                while index < manager.numberOfGlyphs {
                    var line = NSRange()
                    _ = manager.lineFragmentRect(forGlyphAt: index, effectiveRange: &line)
                    index = NSMaxRange(line)
                    var levels = [UInt8](repeating: 0, count: line.length)
                    let count = levels.withUnsafeMutableBufferPointer {
                        manager.getGlyphs(in: line, glyphs: nil, properties: nil, characterIndexes: nil,
                                          bidiLevels: $0.baseAddress)
                    }
                    let asDrawn = manager.drawnLine(line)
                    if asDrawn != Manager.drawnLine(levels: Array(levels.prefix(count))) { moved += 1 }
                    let characters = manager.characterRange(forGlyphRange: line, actualGlyphRange: nil)
                    let label = "\(markdown) at \(width): \(string.substring(with: characters))"
                    if markdown == wrapped, string.substring(with: characters).hasSuffix("קוד ") {
                        wrapChecked = true
                        guard case .mixed(let order, _) = asDrawn else { XCTFail("split: \(label)"); continue }
                        XCTAssertEqual(order.last, line.length - 1, "the line's last space drawn at its right end: \(label)")
                    }
                    let lineText = string.substring(with: characters)
                    if markdown == hyphen, lineText.hasSuffix("\u{AD}"), case .mixed = asDrawn,
                       let drawn = manager.lineGlyphRects(forGlyphRange: NSRange(location: NSMaxRange(line) - 1, length: 1),
                                                          origin: .zero).rects.first, drawn.width > 0.01 {
                        hyphenChecked = true   // the hyphen TextKit adds is the line's last glyph, drawn with a width
                    }
                    if markdown == allHebrewLine, lineText.hasSuffix(" "),
                       !lineText.contains(where: { $0.isASCII && $0.isLetter }),
                       let space = manager.lineGlyphRects(forGlyphRange: NSRange(location: NSMaxRange(line) - 1, length: 1),
                                                          origin: .zero).rects.first, space.width > 0.01 {
                        allHebrewChecked = true
                    }
                    // A line at one level is drawn in the characters' order or all in its reverse.
                    let order: [Int]
                    switch asDrawn {
                    case .mixed(let drawnOrder, _): order = drawnOrder
                    case .oneWay: order = levels.first.map { $0 % 2 == 1 } == true
                        ? Array((0..<line.length).reversed()) : Array(0..<line.length)
                    }
                    // Every glyph drawn with a width, along the order: none starts left of the one before.
                    let drawn = order.compactMap { glyph in
                        manager.lineGlyphRects(forGlyphRange: NSRange(location: line.location + glyph, length: 1),
                                               origin: .zero).rects.first.flatMap { $0.width > 0.01 ? (glyph, $0.minX) : nil }
                    }
                    for (left, right) in zip(drawn, drawn.dropFirst()) {
                        XCTAssertLessThanOrEqual(left.1, right.1 + 0.01, "\(label): glyph \(left.0) then \(right.0)")
                    }
                }
            }
        }
        XCTAssertTrue(wrapChecked, "a line wrapped after קוד inside the chip")
        XCTAssertTrue(allHebrewChecked, "a wrapped line all right to left, its last space drawn with a width")
        XCTAssertTrue(hyphenChecked, "a line wrapped after a soft hyphen, its hyphen drawn")
        XCTAssertGreaterThan(moved, 0, "lines whose order L1 changes")
    }

    /// A formula between two fills is drawn, so the fills on its two sides
    /// do not meet: `glyphRectsOfFillsBeside` stops at its attachment, which
    /// TextKit marks a control character's as it marks a direction mark's
    /// (those draw nothing and are passed). A chip and a match, a match and
    /// a chip, two chips, on a line in one direction and on one split by
    /// direction.
    @MainActor
    func testAFormulaBetweenTwoFillsKeepsThemApart() throws {
        let fonts = MathFontsBundle.overrideURL
        MathFontsBundle.overrideURL = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("QuickMD/SwiftMath/mathFonts.bundle")
        defer { MathFontsBundle.overrideURL = fonts }
        let theme = MarkdownTheme.cached(for: .light)
        let renderer = MarkdownRenderer(theme: theme, fontScale: 1)
        let cases: [(markdown: String, term: String?)] = [
            ("`a`$x$`b` words", "a"), ("`a`$x$`b` words", "b"), ("`a`$x$`b` words", nil),
            ("`abc`$x$-match words", "-match"), ("match$x$`abc` words", "match"),
            ("abc `קוד`$x$עולם xyz", "עולם"), ("abc עולם$x$`קוד` xyz", "עולם"),
        ]
        for (markdown, term) in cases {
            let label = "\(markdown) / \(term ?? "-")"
            let text = BlockTextConverter.makeNSAttributedString(from: renderer.renderInline(markdown), hasInlineMath: true,
                                                                 theme: theme, fontScale: 1, math: .swiftMath)
            XCTAssertNotEqual((text.string as NSString).range(of: "\u{FFFC}").location, NSNotFound, "typeset: \(label)")
            let view = selectedView(text, width: 400).view
            let manager = try XCTUnwrap(view.layoutManager as? DocumentSelectionLayoutManager)
            manager.selectionCoveredRange = nil
            if let term { applyNSSearchHighlight(in: view, term: term, focusedOccurrence: nil) }
            let fills = fillRanges(text, matches: term.map { searchMatchRanges(in: text.string, term: $0) } ?? [])
            XCTAssertEqual(fills.count, 2, label)
            for fill in fills {
                XCTAssertEqual(manager.glyphRectsOfFillsBeside(fill, origin: .zero), [], "\(label): nothing beside \(fill)")
            }
        }
    }

    /// A rect of no width fills nothing, beside a fill too: a right-to-left
    /// line that ends inside a chip — "שלום עולם `abc def` סוף", Find
    /// "abc", wrapped after "abc " — draws the chip's space 0 wide at the
    /// line's left end, where the match starts (a sweep: 205 such
    /// pairs in eight contexts each, the 1640 "zero width"). Snapped against
    /// the fills beside it, it stays 0 wide.
    @MainActor
    func testARectOfNoWidthFillsNothing() throws {
        let renderer = MarkdownRenderer(theme: .cached(for: .light))
        let text = try NSAttributedString(renderer.render("שלום עולם `abc def` סוף"), including: \.appKit)
        let view = selectedView(text, width: try width(text, firstLineEndingAfter: "abc ")).view
        let manager = try XCTUnwrap(view.layoutManager as? DocumentSelectionLayoutManager)
        manager.selectionCoveredRange = nil
        applyNSSearchHighlight(in: view, term: "abc", focusedOccurrence: nil)
        let fills = fillRanges(text, matches: searchMatchRanges(in: text.string, term: "abc"))
        let rects = fills.flatMap {
            manager.lineGlyphRects(forGlyphRange: manager.glyphRange(forCharacterRange: $0, actualCharacterRange: nil),
                                   origin: .zero).rects
        }
        let empty = try XCTUnwrap(rects.first { $0.width <= 0 }, "the chip's space drawn 0 wide")
        let owner = try XCTUnwrap(fills.first { fill in
            manager.lineGlyphRects(forGlyphRange: manager.glyphRange(forCharacterRange: fill, actualCharacterRange: nil),
                                   origin: .zero).rects.contains(empty)
        })
        let beside = manager.glyphRectsOfFillsBeside(owner, origin: .zero)
        for scale in [1, 2] as [CGFloat] {
            for offset in [0, 0.25, 0.5, 0.75] as [CGFloat] {
                let context = try XCTUnwrap(CGContext(data: nil, width: 4, height: 4, bitsPerComponent: 8, bytesPerRow: 16,
                                                      space: CGColorSpaceCreateDeviceRGB(),
                                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
                context.scaleBy(x: scale, y: scale)
                context.translateBy(x: offset / scale, y: offset / scale)
                NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
                defer { NSGraphicsContext.current = nil }
                XCTAssertEqual(Manager.onDevicePixelGrid([empty], beside: beside)[0].width, 0,
                               "nothing filled for it: \(scale)x offset \(offset)")
            }
        }
    }

    private typealias Manager = DocumentSelectionLayoutManager

    /// Every fill of `text`: each of `matches` (a temporary background wins
    /// where it lies) and each run of the text's background outside them.
    private func fillRanges(_ text: NSAttributedString, matches: [NSRange]) -> [NSRange] {
        var fills = matches
        text.enumerateAttribute(.backgroundColor, in: NSRange(location: 0, length: text.length)) { value, range, _ in
            guard value != nil else { return }
            var start = range.location
            for match in matches where NSIntersectionRange(match, range).length > 0 {
                if match.location > start { fills.append(NSRange(location: start, length: match.location - start)) }
                start = max(start, NSMaxRange(match))
            }
            if start < NSMaxRange(range) { fills.append(NSRange(location: start, length: NSMaxRange(range) - start)) }
        }
        return fills
    }

    /// A width at which one of `text`'s lines reads `words` and ends in
    /// white space (a wrapped line): the narrowest whole point from 40 (past
    /// the first line, where a line ends is no steady function of the width).
    private func width(_ text: NSAttributedString, aLineReading words: String) -> CGFloat {
        if let found = width(text, aLineWhere: {
            $0.last?.isWhitespace == true && $0.trimmingCharacters(in: .whitespaces) == words
        }) { return found }
        XCTFail("no width gives a line reading \(words)")
        return 400
    }

    /// The narrowest whole point from 40 at which one of `text`'s lines
    /// passes `test`.
    private func width(_ text: NSAttributedString, aLineWhere test: (String) -> Bool) -> CGFloat? {
        let string = text.string as NSString
        for width in stride(from: CGFloat(40), through: 900, by: 1) {
            guard let manager = selectedView(text, width: width).view.layoutManager else { continue }
            var index = 0
            while index < manager.numberOfGlyphs {
                var fragment = NSRange()
                _ = manager.lineFragmentRect(forGlyphAt: index, effectiveRange: &fragment)
                index = NSMaxRange(fragment)
                if test(string.substring(with: manager.characterRange(forGlyphRange: fragment, actualGlyphRange: nil))) {
                    return width
                }
            }
        }
        return nil
    }

    /// A width at which `text`'s first line ends right after `end` (its
    /// first occurrence): the widest whose first line holds no more, found
    /// by halving (a line holds more characters as it grows wider).
    private func width(_ text: NSAttributedString, firstLineEndingAfter end: String) throws -> CGFloat {
        let target = NSMaxRange((text.string as NSString).range(of: end))
        func firstLineEnd(_ width: CGFloat) -> Int {
            guard let manager = selectedView(text, width: width).view.layoutManager else { return 0 }
            var line = NSRange()
            _ = manager.lineFragmentRect(forGlyphAt: 0, effectiveRange: &line)
            return NSMaxRange(manager.characterRange(forGlyphRange: line, actualGlyphRange: nil))
        }
        var low: CGFloat = 20, high: CGFloat = 2000
        for _ in 0..<24 {
            let middle = (low + high) / 2
            if firstLineEnd(middle) > target { high = middle } else { low = middle }
        }
        XCTAssertEqual(firstLineEnd(low), target, "a first line ending after \(end)")
        return low
    }
}
