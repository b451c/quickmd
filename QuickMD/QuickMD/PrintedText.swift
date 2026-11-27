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
// A block with no hanging paragraph prints its single `Text` exactly as
// before. The list lines of a printed quote or alert body go the same way
// (`quoteRuns`).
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
        /// The characters only the first line carries: markers and indent.
        let prefix: AttributedString
        /// The rest, without the break marks (`PrintedLineLeadAttribute`):
        /// a line after a `<br>` starts at `textIndent` already, so print
        /// writes no indent characters after it (`printedLines` adds
        /// nothing here).
        let text: AttributedString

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
    /// (`printedQuotedBody`, one per shown line) as print stacks them: a
    /// list's lines — and a line of the quote's text right before or after
    /// one — joined into ONE `.text`, newline-separated, which
    /// `PrintedTextBlock` draws hanging and with no stack gap. So a list in a
    /// quote has the window's columns and its lines are one line height
    /// apart, as the wrapped lines of the quote's text and as in the window,
    /// which draws the body as one string (`renderQuotedBody`: `> para⏎> - a`
    /// is as tall there as `> para\⏎> b`). Every other line stays its own,
    /// in print's stack 4 pt apart: a quote or an alert without a list line
    /// prints exactly as before (the newline is bare, as `renderQuotedBody`'s).
    static func quoteRuns(_ lines: [MarkdownRenderer.PrintedQuoteLine]) -> [MarkdownRenderer.PrintedQuoteLine] {
        var runs: [MarkdownRenderer.PrintedQuoteLine] = []
        var previousHangs = false
        for line in lines {
            guard case .text(let text) = line else {
                runs.append(line)
                previousHangs = false
                continue
            }
            let hangs = hanging(text[text.startIndex..<text.endIndex]) != nil
            if hangs || previousHangs, case .text(var run)? = runs.last {
                run.append(AttributedString("\n"))
                run.append(text)
                runs[runs.count - 1] = .text(run)
            } else {
                runs.append(line)
            }
            previousHangs = hangs
        }
        return runs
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

    /// `paragraph` as print hangs it; nil when it does not hang: no hanging
    /// style, or no prefix marked at its start.
    private static func hanging(_ paragraph: AttributedSubstring) -> Hanging? {
        guard let first = paragraph.runs.first, first[HangingPrefixAttribute.self] == true,
              let style = first[AttributeScopes.AppKitAttributes.ParagraphStyleAttribute.self],
              style.headIndent > 0 else { return nil }
        var prefixEnd = paragraph.startIndex
        for run in paragraph.runs {
            guard run[HangingPrefixAttribute.self] == true else { break }
            prefixEnd = run.range.upperBound
        }
        var text = AttributedString(paragraph[prefixEnd..<paragraph.endIndex])
        text[text.startIndex..<text.endIndex][PrintedLineLeadAttribute.self] = nil
        return Hanging(firstLineIndent: style.firstLineHeadIndent, textIndent: style.headIndent,
                       prefix: AttributedString(paragraph[paragraph.startIndex..<prefixEnd]), text: text)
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
        case .hanging(let hanging):
            HStack(alignment: .firstTextBaseline, spacing: 0) {
                // Its own width, never cut: the column only places the text.
                Text(hanging.prefix)
                    .fixedSize()
                    .frame(width: hanging.prefixWidth, alignment: .leading)
                text(hanging.text, max(0, column - hanging.textIndent))
            }
            .padding(.leading, hanging.firstLineIndent)
        }
    }
}
