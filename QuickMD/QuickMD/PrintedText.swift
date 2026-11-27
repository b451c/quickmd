import SwiftUI
import AppKit

// MARK: - Printed text blocks: lists hang as in the window (1.17, T3a)
//
// Print and PDF draw a `.text` block through SwiftUI `Text`
// (`MarkdownPrintableBlockView`), which ignores NSParagraphStyle: a list
// printed as one `Text` had no gutter, its wrapped lines fell back to the
// margin, the line after a break started where its indent SPACES ended
// (a few points off the item's text) and ordered numbers were not
// right-aligned. A block whose paragraphs hang therefore prints one
// paragraph at a time: a hanging paragraph as [marker column][text], both
// numbers READ from the paragraph style the renderer set
// (`firstLineHeadIndent`, `headIndent`) — the prefix found by the renderer's
// mark (`HangingPrefixAttribute`, set where the hang is), never re-detected
// from the characters and never re-computed (constraints 21, 30) — and the
// other paragraphs between them as they printed before, one `Text` per run.
// A paragraph with no marked prefix whose every line starts at one x
// (`firstLineHeadIndent` == `headIndent` > 0) prints at that x.
// A block with no hanging paragraph prints its single `Text` exactly as
// before. A printed quote's or alert's consecutive text lines are one such
// block (`quoteRuns`): its list lines hang the same way.
//
// Why the numbers hold: the renderer builds every hanging paragraph so that
// `firstLineHeadIndent` + the width of its prefix (kerns included) =
// `headIndent`. Framing the prefix at `headIndent − firstLineHeadIndent`
// puts every line of the text at `headIndent`, the window's text x, and the
// prefix where the window starts it; the text wraps in the width TextKit
// gives it after the prefix. One `Text` per paragraph is exactly as tall as
// the joined one (measured: `PrintedListTests`); an EMPTY paragraph never
// becomes a `Text` of its own (an empty `Text` is shorter than a line).
//
// Compiled into the app and the test target.

enum PrintedText {

    /// The printed column (`PDFExportManager.contentWidth`: US Letter less
    /// two 40 pt margins; `PrintableMath.columnWidth`).
    static let columnWidth: CGFloat = 532

    /// A hanging paragraph as print draws it.
    struct Hanging {
        /// Where its first line starts: the prefix's x
        /// (`firstLineHeadIndent`).
        let firstLineIndent: CGFloat
        /// Where every line of its text starts (`headIndent`).
        let textIndent: CGFloat
        /// The characters only the first line carries: markers and indent
        /// (empty when every line starts at one x).
        let prefix: AttributedString
        /// The rest, without the break marks (`PrintedLineLeadAttribute`):
        /// a line after a `<br>` starts at `textIndent` already, so print
        /// writes no indent characters after it (`printedLines` adds
        /// nothing here).
        let text: AttributedString
        /// False when the paragraph never wraps (its style's line break mode
        /// is `.byClipping`: a rule under an item, `renderItemRule`): ONE
        /// line, cut at the column's edge as the window cuts it.
        var wraps = true

        /// The column the prefix is drawn in.
        var prefixWidth: CGFloat { max(0, textIndent - firstLineIndent) }
    }

    /// One piece of a printed text block, top to bottom.
    enum Piece {
        /// Paragraphs that do not hang, as one `Text` — as they printed
        /// before (their newlines inside).
        case lines(AttributedString)
        case hanging(Hanging)
    }

    /// The pieces `attributed` prints as; nil when no paragraph hangs: the
    /// block prints its one `Text`, as it always did.
    static func pieces(of attributed: AttributedString) -> [Piece]? {
        let paragraphs = Self.paragraphs(of: attributed)
        guard paragraphs.contains(where: { hanging(attributed[$0]) != nil }) else { return nil }
        var pieces: [Piece] = []
        var run: Range<AttributedString.Index>?
        func endRun() {
            guard let range = run else { return }
            run = nil
            pieces.append(.lines(lines(attributed, range)))
        }
        for paragraph in paragraphs {
            if let hanging = hanging(attributed[paragraph]) {
                endRun()
                pieces.append(.hanging(hanging))
            } else {
                run = run.map { $0.lowerBound..<paragraph.upperBound } ?? paragraph
            }
        }
        endRun()
        return pieces
    }

    /// `attributed` as the rhythm measures it (`PrintRhythm.row`): the
    /// AppKit string with the paragraph style kept on exactly the
    /// paragraphs print hangs — laid out by TextKit, those wrap as print
    /// draws them — and stripped from the others, as `Text` ignores it there.
    static func measured(_ attributed: AttributedString) -> NSAttributedString {
        let ns = NSMutableAttributedString(attributedString:
            (try? NSAttributedString(attributed, including: \.appKit))
                ?? NSAttributedString(string: String(attributed.characters)))
        for paragraph in paragraphs(of: attributed) where hanging(attributed[paragraph]) == nil {
            let range = NSRange(paragraph, in: attributed)
            // Its newline too: TextKit reads a paragraph's style there as well.
            let end = min(ns.length, NSMaxRange(range) + 1)
            ns.removeAttribute(.paragraphStyle, range: NSRange(location: range.location, length: end - range.location))
        }
        return ns
    }

    /// The drawn lines of a printed quote's or alert's body
    /// (`printedQuotedBody`, one per shown line) as print stacks them: every
    /// run of consecutive text lines — a list's lines, the lines a hard break
    /// separates, a line of the quote's text right before or after a list —
    /// joined into ONE `.text`, newline-separated (bare, as
    /// `renderQuotedBody`'s), which `PrintedTextBlock` draws with no stack
    /// gap, a list line hanging. So those lines are one line height apart, as
    /// the wrapped lines of the quote's text and as in the window, which
    /// draws the body as one string (`> para⏎> - a` is as tall there as
    /// `> para\⏎> b`), and a list has the window's columns. A blank line and
    /// a display formula stay their own, in print's stack 4 pt apart: the
    /// paragraph gap. A quote or an alert whose text lines are each its own
    /// paragraph (no list line, no hard break) prints exactly as before.
    static func quoteRuns(_ lines: [MarkdownRenderer.PrintedQuoteLine]) -> [MarkdownRenderer.PrintedQuoteLine] {
        var runs: [MarkdownRenderer.PrintedQuoteLine] = []
        for line in lines {
            if case .text(let text) = line, case .text(var run)? = runs.last {
                run.append(AttributedString("\n"))
                run.append(text)
                runs[runs.count - 1] = .text(run)
            } else {
                runs.append(line)
            }
        }
        return runs
    }

    /// A display formula line of a printed text block (the footnote list,
    /// v1.17 T5c): what `BlockTextConverter.printedPieces` says it is, and
    /// the column it stands in.
    struct Formula {
        let latex: String
        let fontSize: CGFloat
        let followsDisplay: Bool
        let ink: Color?
        /// Where its column starts: its line's own indent — a note's hang
        /// (`FootnoteHang`; a note's formula line starts every line there).
        let indent: CGFloat
    }

    /// One printed piece of a text block with display formula lines.
    enum FormulaPiece {
        case text(AttributedString)
        case formula(Formula)
    }

    /// `attributed`'s pieces for print: `BlockTextConverter.printedPieces`
    /// (runs of text lines, each display formula alone, at the screen's
    /// size and ink), every formula given its line's indent — read from the
    /// line's paragraph style, the style the window centres it in
    /// (`BlockTextConverter.displayFormula` keeps it), the larger of its two
    /// head indents as the window's fit takes it
    /// (`FittingMathAttachment.availableWidth`); 0 without a style.
    static func formulaPieces(of attributed: AttributedString) -> [FormulaPiece] {
        // The display lines' indents, in order: the converter's line walk.
        var indents: [CGFloat] = []
        let characters = attributed.characters
        var lineStart = attributed.startIndex
        while true {
            let lineEnd = characters[lineStart...].firstIndex(of: "\n") ?? attributed.endIndex
            let line = attributed[lineStart..<lineEnd]
            if let run = line.runs.first(where: { $0[DisplayMathAttribute.self] != nil }) {
                let style = paragraphStyle(of: line[run.range])
                indents.append(max(style?.headIndent ?? 0, style?.firstLineHeadIndent ?? 0))
            }
            guard lineEnd < attributed.endIndex else { break }
            lineStart = characters.index(after: lineEnd)
        }
        var next = indents.makeIterator()
        return BlockTextConverter.printedPieces(of: attributed).map { piece in
            switch piece {
            case .text(let text):
                return .text(text)
            case .formula(let latex, let fontSize, let followsDisplay, let ink):
                return .formula(Formula(latex: latex, fontSize: fontSize, followsDisplay: followsDisplay, ink: ink,
                                        indent: next.next() ?? 0))
            }
        }
    }

    /// The paragraphs of `attributed`, without their newlines; a string
    /// ending in a newline ends with an empty one (`Text` draws that line).
    private static func paragraphs(of attributed: AttributedString) -> [Range<AttributedString.Index>] {
        var result: [Range<AttributedString.Index>] = []
        var start = attributed.startIndex
        let characters = attributed.characters
        while true {
            let end = characters[start...].firstIndex(of: "\n") ?? attributed.endIndex
            result.append(start..<end)
            guard end < attributed.endIndex else { break }
            start = characters.index(after: end)
        }
        return result
    }

    /// `paragraph` as print indents it; nil when it does not: the ONE
    /// predicate of the drawing (`pieces`) and the measurer (`measured`).
    /// Two shapes the renderer gives a paragraph style:
    /// - a prefix marked at its start (an item's markers, a definition's or
    ///   a later paragraph's indent characters, a footnote's number) and a
    ///   `headIndent` > 0: the prefix in its column, the text at `headIndent`;
    /// - NO marked prefix and one x for every line (`firstLineHeadIndent` ==
    ///   `headIndent` > 0: a later paragraph written without indent
    ///   characters): the whole paragraph at that x, an empty prefix.
    /// Anything else prints as it always did, flush in its block.
    /// Either shape keeps the style's line break mode: a clipped paragraph
    /// (a rule) is one line on paper as in the window (`Hanging.wraps`).
    private static func hanging(_ paragraph: AttributedSubstring) -> Hanging? {
        guard let first = paragraph.runs.first,
              let style = paragraphStyle(of: paragraph[first.range]),
              style.headIndent > 0 else { return nil }
        let wraps = style.lineBreakMode != .byClipping
        guard first[HangingPrefixAttribute.self] == true else {
            guard abs(style.firstLineHeadIndent - style.headIndent) < 0.01 else { return nil }
            var text = AttributedString(paragraph)
            text[text.startIndex..<text.endIndex][PrintedLineLeadAttribute.self] = nil
            return Hanging(firstLineIndent: style.headIndent, textIndent: style.headIndent,
                           prefix: AttributedString(), text: text, wraps: wraps)
        }
        var prefixEnd = paragraph.startIndex
        for run in paragraph.runs {
            guard run[HangingPrefixAttribute.self] == true else { break }
            prefixEnd = run.range.upperBound
        }
        var text = AttributedString(paragraph[prefixEnd..<paragraph.endIndex])
        text[text.startIndex..<text.endIndex][PrintedLineLeadAttribute.self] = nil
        return Hanging(firstLineIndent: style.firstLineHeadIndent, textIndent: style.headIndent,
                       prefix: AttributedString(paragraph[paragraph.startIndex..<prefixEnd]), text: text,
                       wraps: wraps)
    }

    /// The paragraph style `run` carries, read through AppKit's dictionary
    /// (as `FootnoteHang` reads it): every typed use of the
    /// `ParagraphStyleAttribute` key warns that NSParagraphStyle is not
    /// Sendable (an error in the Swift 6 language mode).
    private static func paragraphStyle(of run: AttributedSubstring) -> NSParagraphStyle? {
        guard let appKit = try? NSAttributedString(AttributedString(run), including: \.appKit),
              appKit.length > 0 else { return nil }
        return appKit.attribute(.paragraphStyle, at: 0, effectiveRange: nil) as? NSParagraphStyle
    }

    /// Paragraphs `range` (newlines between them included) as one piece.
    /// A run that is only an empty paragraph keeps its line: one space in
    /// the attributes of the newline next to it (`Text("")` draws less than
    /// a line).
    private static func lines(_ attributed: AttributedString,
                              _ range: Range<AttributedString.Index>) -> AttributedString {
        guard range.isEmpty else { return AttributedString(attributed[range]) }
        var space = AttributedString(" ")
        let characters = attributed.characters
        let newline: AttributedString.Index? = range.upperBound < attributed.endIndex
            ? range.upperBound
            : (range.lowerBound > attributed.startIndex ? characters.index(before: range.lowerBound) : nil)
        if let newline, let run = attributed[newline..<characters.index(after: newline)].runs.first {
            space.setAttributes(run.attributes)
        }
        return space
    }
}

/// A printed `.text` block (`MarkdownPrintableBlockView`): the pieces
/// `PrintedText` splits it into, top to bottom with no space between them,
/// or — no paragraph hangs — its single `Text`, as before. `text` makes a
/// piece's `Text` for the width it is drawn in (`PrintableMath.text` with the
/// export's palette: formulas fit that width, so a formula in an item fits
/// the item's text, not the column). `column`: the block's printed width.
struct PrintedTextBlock: View {
    let attributed: AttributedString
    let column: CGFloat
    let text: (AttributedString, CGFloat) -> Text

    var body: some View {
        if let pieces = PrintedText.pieces(of: attributed) {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(pieces.indices, id: \.self) { index in
                    piece(pieces[index])
                }
            }
        } else {
            text(attributed, column)
        }
    }

    @ViewBuilder
    private func piece(_ piece: PrintedText.Piece) -> some View {
        switch piece {
        case .lines(let lines):
            text(lines, column)
        case .hanging(let hanging) where hanging.prefix.characters.isEmpty:
            // One x for every line: no prefix column (an empty `Text` is
            // shorter than a line and would move the baseline).
            hungText(hanging)
                .padding(.leading, hanging.textIndent)
        case .hanging(let hanging):
            HStack(alignment: .firstTextBaseline, spacing: 0) {
                // Its own width, never cut: the column only places the text.
                Text(hanging.prefix)
                    .fixedSize()
                    .frame(width: hanging.prefixWidth, alignment: .leading)
                hungText(hanging)
            }
            .padding(.leading, hanging.firstLineIndent)
        }
    }

    /// A hanging paragraph's text in the width its indent leaves: wrapped
    /// there — or, a paragraph that never wraps (`Hanging.wraps`: a rule
    /// under an item, `.byClipping`), ONE line at its own width in a frame
    /// of that width. What passes the column's edge is cut by the page's own
    /// clip (`PrintRhythm.segmentClip`: the column), where the window's text
    /// container cuts it; under an item five levels deep the 32 dashes wrapped
    /// into a second short line here, while the window and the measurer
    /// (`PrintedText.measured` keeps the style) had one. No clip of its own:
    /// a SwiftUI clip around text can print that text in another colour in
    /// the PDF (the 1.17 near-white quote).
    @ViewBuilder
    private func hungText(_ hanging: PrintedText.Hanging) -> some View {
        let width = max(0, column - hanging.textIndent)
        if hanging.wraps {
            text(hanging.text, width)
        } else {
            text(hanging.text, width)
                .fixedSize(horizontal: true, vertical: false)
                .frame(width: width, alignment: .leading)
        }
    }
}

/// A printed text block with display formula lines — the footnote list
/// (v1.17, T5c; `PrintableTextWithFormulas`), top to bottom with no space
/// between pieces: its runs of text lines as `PrintedTextBlock` (a note
/// hangs, numbers right-aligned, as in a list without formulas), each
/// display formula on a line of its own IN ITS LINE'S COLUMN — from the
/// note's hang (`PrintedText.Formula.indent`) to the column's end, the width
/// the window fits it to and centres it in (on paper there is no ↩:
/// `PrintPreparation.printable`). Until this, print fitted and centred a
/// note's formula on the whole column, under the numbers. `formula` makes
/// the formula's view for the width it is centred in
/// (`PrintableMathBlockView`'s `column`).
struct PrintedFormulaTextBlock<Formula: View>: View {
    let attributed: AttributedString
    let column: CGFloat
    let text: (AttributedString, CGFloat) -> Text
    let formula: (PrintedText.Formula, CGFloat) -> Formula

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(PrintedText.formulaPieces(of: attributed).enumerated()), id: \.offset) { _, piece in
                switch piece {
                case .text(let lines):
                    PrintedTextBlock(attributed: lines, column: column, text: text)
                case .formula(let line):
                    formula(line, max(0, column - line.indent))
                        .padding(.leading, line.indent)
                }
            }
        }
    }
}
