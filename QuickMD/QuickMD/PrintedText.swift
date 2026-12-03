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
// count (`HangingPrefixLengthAttribute`, set where the hang is), never re-detected
// from the characters and never re-computed (constraints 21, 30) — and the
// other paragraphs between them as they printed before, one `Text` per run.
// A paragraph with no counted prefix whose every line starts at one x
// (`firstLineHeadIndent` == `headIndent` > 0) prints at that x. A paragraph
// with an indent style that runs right to left (Arabic, Hebrew) is never
// split: it prints line by line as the window breaks it (`windowLines`).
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
        /// A paragraph that runs right to left and has an indent style (an
        /// Arabic or Hebrew item or note): drawn line by line as the window
        /// lays it out (`windowLines`) — never the left-to-right split.
        case rightToLeft(AttributedString)
    }

    /// How print lays out one paragraph (`layouts`).
    private enum Layout {
        /// No style print reads: in the block's one `Text`, as before.
        case plain
        case hanging(Hanging)
        case rightToLeft
    }

    #if DEBUG
    /// Unit tests only: how many times a block's paragraphs were laid out
    /// (`layouts`: its styles read from an AppKit copy of the whole block).
    static let layoutsWork = PrintedLayout.Count()
    #endif

    /// The pieces `attributed` prints as; nil when no paragraph hangs or
    /// runs right to left with an indent: the block prints its one `Text`,
    /// as it always did.
    static func pieces(of attributed: AttributedString) -> [Piece]? {
        let layouts = layouts(of: attributed)
        guard layouts.contains(where: { if case .plain = $0.layout { return false } else { return true } }) else {
            return nil
        }
        var pieces: [Piece] = []
        var run: Range<AttributedString.Index>?
        func endRun() {
            guard let range = run else { return }
            run = nil
            pieces.append(.lines(lines(attributed, range)))
        }
        for (paragraph, layout) in layouts {
            switch layout {
            case .hanging(let hanging):
                endRun()
                pieces.append(.hanging(hanging))
            case .rightToLeft:
                endRun()
                var text = AttributedString(attributed[paragraph])
                text[text.startIndex..<text.endIndex][PrintedLineLeadAttribute.self] = nil
                pieces.append(.rightToLeft(text))
            case .plain:
                run = run.map { $0.lowerBound..<paragraph.upperBound } ?? paragraph
            }
        }
        endRun()
        return pieces
    }

    /// `attributed` as the rhythm measures it (`PrintRhythm.row`): the
    /// AppKit string with the paragraph style kept on exactly the
    /// paragraphs print lays out by it — hung, or right to left line by line
    /// as TextKit breaks them — and stripped from the others, as `Text`
    /// ignores it there. Converted as the window's text is (`\.documentText`):
    /// a task box keeps its tag, so the measurer's `TaskBoxLine` keeps the
    /// box's fallback font out of its line, as print's `Text` does — an
    /// AppKit-only copy drops the tag, and a line with "☐" measured 3 pt
    /// taller than it printed (rev-t2 on 32e5edd).
    static func measured(_ attributed: AttributedString) -> NSAttributedString {
        let appKit = (try? NSAttributedString(attributed, including: \.documentText))
            ?? NSAttributedString(string: String(attributed.characters))
        let ns = NSMutableAttributedString(attributedString: appKit)
        for (paragraph, layout) in layouts(of: attributed, appKit: appKit) {
            guard case .plain = layout else { continue }
            let range = NSRange(paragraph, in: attributed)
            // Its newline too: TextKit reads a paragraph's style there as well.
            let end = min(ns.length, NSMaxRange(range) + 1)
            ns.removeAttribute(.paragraphStyle, range: NSRange(location: range.location, length: end - range.location))
        }
        return ns
    }

    /// Every paragraph of `attributed` and how print lays it out — the ONE
    /// predicate of the drawing (`pieces`) and the measurer (`measured`).
    /// The styles are read from ONE AppKit copy of the string (`appKit`, or
    /// made here), at each paragraph's first character: a conversion per
    /// paragraph (f5f794e) cost a 500-note list about a third more
    /// instructions in print, and made the count swing from run to run.
    private static func layouts(of attributed: AttributedString, appKit: NSAttributedString? = nil)
        -> [(range: Range<AttributedString.Index>, layout: Layout)] {
        #if DEBUG
        layoutsWork.record()
        #endif
        let appKit = appKit ?? (try? NSAttributedString(attributed, including: \.appKit))
        return paragraphs(of: attributed).map { paragraph in
            guard !paragraph.isEmpty, let appKit else { return (paragraph, .plain) }
            let location = NSRange(paragraph, in: attributed).location
            let style = location < appKit.length
                ? appKit.attribute(.paragraphStyle, at: location, effectiveRange: nil) as? NSParagraphStyle : nil
            return (paragraph, layout(attributed[paragraph], style: style))
        }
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
    /// Read scalar by scalar (J of the 1.17 cost review): a search by
    /// characters breaks graphemes all the way, and in a long footnote list
    /// that walk was most of print's paragraph work. The same paragraphs: a
    /// newline is a character of its own (Unicode breaks before and after
    /// it), except after a carriage return — CR LF is ONE character, which
    /// the search by characters never took for a newline.
    static func paragraphs(of attributed: AttributedString) -> [Range<AttributedString.Index>] {
        var result: [Range<AttributedString.Index>] = []
        let scalars = attributed.unicodeScalars
        var start = scalars.startIndex
        var index = start
        var previous: Unicode.Scalar?
        while index < scalars.endIndex {
            let scalar = scalars[index]
            let next = scalars.index(after: index)
            if scalar == "\n" && previous != "\r" {
                result.append(start..<index)
                start = next
            }
            previous = scalar
            index = next
        }
        result.append(start..<attributed.endIndex)
        return result
    }

    /// How print lays out `paragraph`, whose paragraph style is `style`
    /// (`layouts` reads it). Two shapes the renderer gives a style hang:
    /// - a prefix counted at its start (an item's markers, a definition's or
    ///   a later paragraph's indent characters, a footnote's number) and a
    ///   `headIndent` > 0: the prefix in its column, the text at `headIndent`;
    /// - NO counted prefix and one x for every line (`firstLineHeadIndent` ==
    ///   `headIndent` > 0: a later paragraph written without indent
    ///   characters): the whole paragraph at that x, an empty prefix.
    /// Anything else is `.plain`: it prints as it always did. A paragraph
    /// with an indent style that runs RIGHT TO LEFT (`runsRightToLeft`) is
    /// never split: the [prefix column][text] split lays it out from the left
    /// edge, while the window takes its indents off the line's right side
    /// (rev-t2 on f5f794e: an Arabic note's "1." at the line's right end,
    /// before notes and items ran left to right in 1.17); it prints line by
    /// line as the window lays it out (`windowLines`). Since then only a
    /// paragraph that keeps the natural direction takes it (a code line of a
    /// quote's box that starts in Arabic).
    /// Either shape keeps the style's line break mode: a clipped paragraph
    /// (a rule) is one line on paper as in the window (`Hanging.wraps`).
    private static func layout(_ paragraph: AttributedSubstring, style: NSParagraphStyle?) -> Layout {
        guard let first = paragraph.runs.first, let style, style.headIndent > 0 else { return .plain }
        if runsRightToLeft(paragraph, style: style) { return .rightToLeft }
        let wraps = style.lineBreakMode != .byClipping
        guard let prefixLength = first[HangingPrefixLengthAttribute.self], prefixLength > 0 else {
            guard abs(style.firstLineHeadIndent - style.headIndent) < 0.01 else { return .plain }
            var text = AttributedString(paragraph)
            text[text.startIndex..<text.endIndex][PrintedLineLeadAttribute.self] = nil
            return .hanging(Hanging(firstLineIndent: style.headIndent, textIndent: style.headIndent,
                                    prefix: AttributedString(), text: leftToRight(text, style: style), wraps: wraps))
        }
        // The count's characters from the paragraph's start (set on the whole
        // paragraph, as its style: `HangingPrefixLengthAttribute`).
        let prefixEnd = paragraph.characters.index(paragraph.startIndex, offsetBy: prefixLength,
                                                   limitedBy: paragraph.endIndex) ?? paragraph.endIndex
        var prefix = AttributedString(paragraph[paragraph.startIndex..<prefixEnd])
        prefix[prefix.startIndex..<prefix.endIndex][HangingPrefixLengthAttribute.self] = nil
        var text = AttributedString(paragraph[prefixEnd..<paragraph.endIndex])
        text[text.startIndex..<text.endIndex][PrintedLineLeadAttribute.self] = nil
        text[text.startIndex..<text.endIndex][HangingPrefixLengthAttribute.self] = nil
        return .hanging(Hanging(firstLineIndent: style.firstLineHeadIndent, textIndent: style.headIndent,
                                prefix: prefix, text: leftToRight(text, style: style), wraps: wraps))
    }

    /// `text` (a hanging paragraph's text, printed by a `Text` of its own) in
    /// the direction the window gives it. A paragraph the renderer made LEFT
    /// TO RIGHT (every item and every note since 1.17,
    /// `MarkdownRenderer.applyHangingIndent`, `FootnoteHang.apply`) carries
    /// its text's direction: a right-to-left embedding where the text's
    /// first strong letter is right to left (`TextDirectionAttribute`),
    /// nothing otherwise. A `Text` takes its direction from its first strong
    /// character, which is the same letter but for a run the window skips —
    /// a code span, a formula (`TextDirection.startsRightToLeft`): only then
    /// does the text get a mark in front, a right-to-left one where the
    /// window embeds (`` `code` `` then Hebrew), a left-to-right one where it
    /// does not (`` `קוד` `` then English). Left-aligned lines either way, as
    /// `Text` aligns them in a left-to-right layout: every printed line
    /// starts and ends where the window's does. Any other text is returned
    /// as it is.
    private static func leftToRight(_ text: AttributedString, style: NSParagraphStyle) -> AttributedString {
        guard style.baseWritingDirection == .leftToRight else { return text }
        let embedded = text.runs.contains { $0[TextDirectionAttribute.self] != nil }
        guard runsRightToLeft(text[text.startIndex..<text.endIndex], style: NSParagraphStyle()) != embedded else {
            return text
        }
        var mark = AttributedString(embedded ? "\u{200F}" : "\u{200E}")
        if let run = text.runs.first { mark.setAttributes(run.attributes) }
        return mark + text
    }

    /// `paragraph` (a `.rightToLeft` piece: a right-to-left paragraph with its
    /// style) as the window lays it out `width` wide — the measurer's TextKit
    /// stack (`lineFragmentPadding` 0, `TaskBoxLine.rule`) — one string per
    /// line, its line breaks and separators left out, and the x the window
    /// starts it at. Each string starts with a right-to-left mark in its
    /// first character's attributes: a line `Text` lays out alone runs right
    /// to left as its paragraph does, even when its first word is Latin.
    static func windowLines(of paragraph: AttributedString, width: CGFloat) -> [(text: AttributedString, x: CGFloat)] {
        // The window's conversion: `TaskBoxLine` finds a task's box by its tag.
        guard width > 0, let appKit = try? NSAttributedString(paragraph, including: \.documentText) else {
            return [(paragraph, 0)]
        }
        let storage = NSTextStorage(attributedString: appKit)
        let manager = NSLayoutManager()
        manager.delegate = TaskBoxLine.rule(for: appKit)
        let container = NSTextContainer(size: NSSize(width: width, height: .greatestFiniteMagnitude))
        container.lineFragmentPadding = 0
        manager.addTextContainer(container)
        storage.addLayoutManager(manager)
        let string = storage.string as NSString
        var lines: [(text: AttributedString, x: CGFloat)] = []
        manager.enumerateLineFragments(forGlyphRange: manager.glyphRange(for: container)) { _, used, _, glyphs, _ in
            var characters = manager.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
            while characters.length > 0,
                  ["\n", "\u{2028}"].contains(string.substring(with: NSRange(location: NSMaxRange(characters) - 1,
                                                                             length: 1))) {
                characters.length -= 1
            }
            guard characters.length > 0, let range = Range(characters, in: paragraph) else { return }
            let line = AttributedString(paragraph[range])
            var mark = AttributedString("\u{200F}")
            if let run = line.runs.first { mark.setAttributes(run.attributes) }
            lines.append((mark + line, used.minX))
        }
        return withExtendedLifetime(storage) { lines.isEmpty ? [(paragraph, 0)] : lines }
    }

    /// Whether `paragraph` runs right to left in the window: its style's
    /// base writing direction or, natural (the renderer's), its FIRST STRONG
    /// character — the Unicode bidi rules P2/P3 that TextKit's natural
    /// direction follows: a Hebrew, Arabic, Syriac, Thaana, N'Ko… letter or
    /// a right-to-left mark before any left-to-right letter. Digits,
    /// punctuation, spaces and markers are not strong (a note's "1. ", an
    /// item's "• ", a task's box), nor a byte order mark or a combining mark
    /// (a Hebrew point, an Arabic haraka: bidi BN, NSM), so what follows them
    /// decides. (P2's skipping of isolate runs is not modelled: no renderer
    /// output has one.)
    static func runsRightToLeft(_ paragraph: AttributedSubstring, style: NSParagraphStyle) -> Bool {
        switch style.baseWritingDirection {
        case .rightToLeft: return true
        case .leftToRight: return false
        default: break
        }
        for scalar in paragraph.unicodeScalars {
            if isStrongRightToLeft(scalar) { return true }
            if scalar.value == 0x200E || isLeftToRightLetter(scalar) { return false }   // LRM, a letter
        }
        return false
    }

    /// A strong right-to-left character (bidi class R or AL): a LETTER of
    /// the right-to-left blocks, and the right-to-left and Arabic letter
    /// marks. Nothing else in those blocks decides (rev-t2 on 32e5edd): not
    /// their combining marks (NSM: a Hebrew point, an Arabic haraka), digits
    /// (AN, EN), signs and punctuation, nor U+FEFF (BN), at the end of the
    /// presentation forms. (Also `PrintedLinks`: a printed unit holding one
    /// keeps no link.)
    static func isStrongRightToLeft(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0x200F, 0x061C: return true                                      // RLM, ALM
        case 0x0590...0x08FF, 0xFB1D...0xFDFF, 0xFE70...0xFEFF,
             0x10800...0x10FFF, 0x1E800...0x1EFFF: return isLetter(scalar)    // Hebrew … Arabic, presentation forms
        default: return false
        }
    }

    /// A left-to-right letter, as far as `runsRightToLeft` and
    /// `TextDirection.startsRightToLeft` ask (a scalar `isStrongRightToLeft`
    /// did not take): alphabetic, but no combining mark — Hebrew points and
    /// Arabic harakat are alphabetic in Unicode yet take their direction from
    /// the letter they sit on.
    static func isLeftToRightLetter(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.properties.generalCategory {
        case .nonspacingMark, .enclosingMark: return false
        default: return scalar.properties.isAlphabetic
        }
    }

    private static func isLetter(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.properties.generalCategory {
        case .uppercaseLetter, .lowercaseLetter, .titlecaseLetter, .modifierLetter, .otherLetter: return true
        default: return false
        }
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
        case .rightToLeft(let paragraph):
            // Line by line as the window breaks it: one `Text` could not
            // give its first line the window's width (the first line's
            // indent is not the others'), nor take the indents off the right.
            VStack(alignment: .leading, spacing: 0) {
                ForEach(Array(PrintedText.windowLines(of: paragraph, width: column).enumerated()),
                        id: \.offset) { _, line in
                    text(line.text, max(0, column - line.x))
                        .fixedSize()
                        .padding(.leading, line.x)
                }
            }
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

/// A quote's or an alert's fenced block on paper (1.17,
/// `MarkdownRenderer.PrintedQuoteLine.code`): a printed code block without
/// its label (`PrintableCodeBlockView`, `BlockLayout.PrintedCode`) — the
/// same font, line height, ink, padding and box as code outside a quote,
/// never larger (the lead's call: the window's 13 pt and 12 / 8 printed it
/// bigger) — from `indent` to the column's end. Its box is that view's
/// BACKGROUND shape, never a clip around the text, and its code keeps its
/// ideal height (both in `PrintableCodeBlockView`). Its tokens take the
/// window's colours (D52) from the quote's printed ink, box `box`
/// (`PrintedCode.ink`); without an ink it prints plain.
struct PrintedQuotedCodeBlock: View {
    let code: String
    let indent: CGFloat
    let options: ExportOptions
    var ink: PrintedCodeInk? = nil
    var box = 0

    var body: some View {
        PrintableCodeBlockView(code: code, language: "", options: options, ink: ink, box: box)
            .padding(.leading, indent)
    }
}
