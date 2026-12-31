import SwiftUI
import AppKit

// MARK: - Printed text blocks: lists hang as in the window (1.17)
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
        /// The window draws the paragraph from the right edge
        /// (`MarkdownRenderer.turnedRightToLeft`): print mirrors the split.
        var isRightToLeft = false

        /// The column the prefix is drawn in.
        var prefixWidth: CGFloat { max(0, textIndent - firstLineIndent) }
    }

    /// One piece of a printed text block, top to bottom.
    enum Piece {
        /// Paragraphs that do not hang, as one `Text` — as they printed
        /// before (their newlines inside), every line after a hard break in
        /// the window's direction (`naturalLines`).
        case lines(AttributedString)
        case hanging(Hanging)
        /// A paragraph that runs right to left and has an indent style (an
        /// Arabic or Hebrew item or note): drawn line by line as the window
        /// lays it out (`windowLines`) — never the left-to-right split.
        case rightToLeft(AttributedString)
        /// Paragraphs the window draws centred or at the column's right
        /// edge (a layout container's, `MarkdownRenderer.aligned`, #68 T6),
        /// as one `Text` as `.lines` are, its lines lined up so in the column.
        case aligned(AttributedString, MarkdownBlock.Alignment)
    }

    /// How print lays out one paragraph (`layouts`).
    private enum Layout {
        /// No style print reads: in the block's one `Text`, as before.
        case plain
        case hanging(Hanging)
        case rightToLeft
        /// No indent, its lines centred or right-aligned (`style.alignment`):
        /// broken as a plain paragraph (alignment moves no break), placed as
        /// the window places them.
        case aligned(MarkdownBlock.Alignment)

        /// A run of paragraphs printed as one `Text` and lined up as this
        /// (`pieces`); nil for a paragraph printed on its own.
        var run: MarkdownBlock.Alignment? {
            switch self {
            case .plain: return .natural
            case .aligned(let alignment): return alignment
            case .hanging, .rightToLeft: return nil
            }
        }
    }

    #if DEBUG
    /// Unit tests only: how many times a block's paragraphs were laid out
    /// (`layouts`: its styles read from an AppKit copy of the whole block).
    static let layoutsWork = PrintedLayout.Count()
    #endif

    /// The pieces `attributed` prints as; nil when no paragraph hangs, runs
    /// right to left with an indent or is aligned: the block prints its one
    /// `Text`, as it always did. Consecutive paragraphs lined up alike are
    /// one piece (plain ones `.lines`, as before; aligned ones `.aligned`).
    static func pieces(of attributed: AttributedString) -> [Piece]? {
        let layouts = layouts(of: attributed)
        guard layouts.contains(where: { if case .plain = $0.layout { return false } else { return true } }) else {
            return nil
        }
        var pieces: [Piece] = []
        var run: (range: Range<AttributedString.Index>, alignment: MarkdownBlock.Alignment)?
        func endRun() {
            guard let (range, alignment) = run else { return }
            run = nil
            let text = naturalLines(lines(attributed, range))
            pieces.append(alignment == .natural ? .lines(text) : .aligned(text, alignment))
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
            case .plain, .aligned:
                let alignment = layout.run ?? .natural
                // An empty paragraph (a blank line between two centred ones)
                // has nothing to line up: it stays in the run it is in.
                if let current = run, current.alignment == alignment || paragraph.isEmpty {
                    run = (current.range.lowerBound..<paragraph.upperBound, current.alignment)
                } else {
                    endRun()
                    run = (paragraph, alignment)
                }
            }
        }
        endRun()
        return pieces
    }

    /// `attributed` as the rhythm measures it (`PrintRhythm.row`): the
    /// AppKit string with the paragraph style kept on exactly the
    /// paragraphs print lays out by it — hung, or right to left line by line
    /// as TextKit breaks them — and stripped from the others, as `Text`
    /// ignores it there (an aligned paragraph's too: its alignment moves no
    /// line and no baseline, and its ink is measured as it always was). Converted as the window's text is (`\.documentText`):
    /// a task box keeps its tag, so the measurer's `TaskBoxLine` keeps the
    /// box's fallback font out of its line, as print's `Text` does — an
    /// AppKit-only copy drops the tag, and a line with "☐" measured 3 pt
    /// taller than it printed.
    static func measured(_ attributed: AttributedString) -> NSAttributedString {
        let appKit = (try? NSAttributedString(KeyCap.printed(attributed), including: \.documentText))
            ?? NSAttributedString(string: String(attributed.characters))
        let ns = NSMutableAttributedString(attributedString: appKit)
        for (paragraph, layout) in layouts(of: attributed, appKit: appKit) {
            guard layout.run != nil else { continue }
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
    /// paragraph cost a 500-note list about a third more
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
    /// v1.17): what `BlockTextConverter.printedPieces` says it is, and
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
    /// Read scalar by scalar: a search by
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

    /// The paragraphs of a text that holds left-to-right items of a list
    /// drawn from the right edge, each as print draws it, an item's marker
    /// apart; nil for any other text (`PrintedLinks.units`).
    static func turnedParagraphs(of attributed: AttributedString) -> [(text: AttributedString, marker: AttributedString)]? {
        guard attributed.runs.contains(where: { run in
            run[TextDirectionAttribute.self] == [TextDirectionAttribute.leftToRightEmbedding] && !TextDirection.isCode(run)
        }), let pieces = pieces(of: attributed) else { return nil }
        return pieces.map { piece in
            switch piece {
            case .hanging(let hanging) where hanging.isRightToLeft: return (hanging.text, hanging.prefix)
            case .hanging(let hanging): return (hanging.prefix + hanging.text, AttributedString())
            case .lines(let text), .rightToLeft(let text), .aligned(let text, _): return (text, AttributedString())
            }
        }
    }

    /// How print lays out `paragraph`, whose paragraph style is `style`
    /// (`layouts` reads it). Two shapes the renderer gives a style hang:
    /// - a prefix counted at its start (an item's markers, a definition's or
    ///   a later paragraph's indent characters, a footnote's number) and a
    ///   `headIndent` > 0: the prefix in its column, the text at `headIndent`;
    /// - NO counted prefix and one x for every line (`firstLineHeadIndent` ==
    ///   `headIndent` > 0: a later paragraph written without indent
    ///   characters): the whole paragraph at that x, an empty prefix.
    /// A paragraph with no indent whose lines are centred or right-aligned
    /// (`style.alignment`: only `MarkdownRenderer.aligned` makes either in a
    /// rendered string, a layout container's stamp, #68 T6) is `.aligned`.
    /// Anything else is `.plain`: it prints as it always did. A paragraph
    /// with an indent style that runs RIGHT TO LEFT (`runsRightToLeft`) is
    /// never split: the [prefix column][text] split lays it out from the left
    /// edge, while the window takes its indents off the line's right side
    /// (an Arabic note's "1." at the line's right end,
    /// where the window draws it); it prints line by
    /// line as the window lays it out (`windowLines`). Only a
    /// paragraph that keeps the natural direction takes it (a code line of a
    /// quote's box that starts in Arabic).
    /// Either shape keeps the style's line break mode: a clipped paragraph
    /// (a rule) is one line on paper as in the window (`Hanging.wraps`).
    private static func layout(_ paragraph: AttributedSubstring, style: NSParagraphStyle?) -> Layout {
        guard let first = paragraph.runs.first, let style else { return .plain }
        guard style.headIndent > 0 else {
            switch style.alignment {
            case .center: return .aligned(.center)
            case .right: return .aligned(.right)
            default: return .plain
            }
        }
        let turned = style.baseWritingDirection == .rightToLeft
        if !turned, runsRightToLeft(paragraph, style: style) { return .rightToLeft }
        let wraps = style.lineBreakMode != .byClipping
        guard let prefixLength = first[HangingPrefixLengthAttribute.self], prefixLength > 0 else {
            guard abs(style.firstLineHeadIndent - style.headIndent) < 0.01 else { return .plain }
            var text = AttributedString(paragraph)
            text[text.startIndex..<text.endIndex][PrintedLineLeadAttribute.self] = nil
            return .hanging(Hanging(firstLineIndent: style.headIndent, textIndent: style.headIndent,
                                    prefix: AttributedString(), text: directed(text, style: style), wraps: wraps,
                                    isRightToLeft: turned))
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
                                prefix: turned ? control("\u{200F}", beside: prefix, at: prefix.startIndex) + prefix : prefix,
                                text: directed(text, style: style), wraps: wraps, isRightToLeft: turned))
    }

    /// `text` (a hanging paragraph's text, printed by a `Text` of its own) in
    /// the direction the window gives it. A paragraph the renderer made LEFT
    /// TO RIGHT (every item and every note since 1.17,
    /// `MarkdownRenderer.applyHangingIndent`, `FootnoteHang.apply`) carries
    /// its text's direction, part by part between hard breaks
    /// (`TextDirection.embedRightToLeft`): a right-to-left embedding where a
    /// part reads right to left (`TextDirectionAttribute`), nothing
    /// otherwise. A `Text` is ONE bidi paragraph, hard breaks and all, in the
    /// direction of its first strong character (a formula's picture is
    /// neutral; a code span's letters and an image placeholder's are not,
    /// though the window skips them: `TextDirection.isNeutral`). So:
    /// - every part in one direction (nearly always: one part) — the text as
    ///   it is when its first strong character agrees, else behind a mark in
    ///   that direction (`` `code` `` then Hebrew: a right-to-left mark;
    ///   `` `קוד` `` then English: a left-to-right one);
    /// - parts in different directions (Hebrew, a `<br>`, English) — every
    ///   part in an isolate of its own direction (U+2067 / U+2066 … U+2069):
    ///   a mark at a part's start does not turn a part of one paragraph (its
    ///   full stop stays on the paragraph's side), and with every strong
    ///   character inside an isolate the paragraph itself is left to right,
    ///   as the window's.
    /// Left-aligned lines either way, as `Text` aligns them in a
    /// left-to-right layout: every printed line starts and ends where the
    /// window's does. What is added takes the look of the text beside it but
    /// never a formula's or a link's attributes: a mark inside a formula's
    /// run became part of its source ("<RLM>$y$" printed "$y"). Any other
    /// text is returned as it is.
    ///
    /// A paragraph made RIGHT TO LEFT (a line of a list drawn from the right
    /// edge, `MarkdownRenderer.turnedRightToLeft`) is the mirror: every part
    /// right to left but the ones its embedding makes left to right.
    private static func directed(_ text: AttributedString, style: NSParagraphStyle) -> AttributedString {
        let turned = style.baseWritingDirection == .rightToLeft
        guard turned || style.baseWritingDirection == .leftToRight, !text.characters.isEmpty else { return text }
        // With no right-to-left character there is nothing to embed and the
        // `Text` reads left to right: every item of a left-to-right document
        // is answered by one pass over a plain copy of its characters.
        let plain = String(text.characters)
        guard turned || plain.unicodeScalars.contains(where: isStrongRightToLeft) else { return text }
        // Parts in different directions need an embedding and a hard break.
        let embedded = text.runs.contains { $0[TextDirectionAttribute.self] != nil }
        let whole = text.startIndex..<text.endIndex
        let parts = embedded && plain.contains(MarkdownRenderer.lineBreak)
            ? TextDirection.hardBreakParts(of: text, in: whole, plain: plain) : [whole]
        // An empty part (two breaks in a row) has no direction: the one before it.
        var previous = turned
        let directions = zip(parts, Self.embeddedParts(text, parts)).map { part, embedded in
            if !part.isEmpty { previous = embedded != turned }
            return previous
        }
        if directions.allSatisfy({ $0 == directions[0] }) {
            let textRightToLeft = firstStrongIsRightToLeft(text[text.startIndex..<text.endIndex],
                                                           skipping: isFormula) ?? false
            guard directions[0] != textRightToLeft else { return text }
            return control(directions[0] ? "\u{200F}" : "\u{200E}", beside: text, at: text.startIndex) + text
        }
        var result = AttributedString()
        appendIsolated(parts, directions, of: text, to: &result)
        return result
    }

    /// `parts` of `text` (the hard-break parts of ONE paragraph, in order,
    /// the breaks between them in `text`) appended to `result`, each in an
    /// isolate of its own direction (`directions`, one per part: U+2067 /
    /// U+2066 … U+2069), the breaks between them as they are. The one way
    /// print gives lines of one `Text` paragraph different directions:
    /// items and notes (`directed`) and paragraphs of the natural
    /// direction (`naturalLines`).
    private static func appendIsolated(_ parts: [Range<AttributedString.Index>], _ directions: [Bool],
                                       of text: AttributedString, to result: inout AttributedString) {
        for (index, part) in parts.enumerated() {
            if index > 0 {
                result += text[text.characters.index(before: part.lowerBound)..<part.lowerBound]
            }
            let at = part.isEmpty ? (part.lowerBound < text.endIndex ? part.lowerBound : text.startIndex)
                : part.lowerBound
            result += control(directions[index] ? "\u{2067}" : "\u{2066}", beside: text, at: at)
            result += text[part]
            result += control("\u{2069}", beside: text, at: at)
        }
    }

    /// `text` (what one printed `Text` draws: paragraphs of the NATURAL
    /// direction — a paragraph, a quote's or an alert's text, a heading, a
    /// table cell, a `<details>` summary) with every line after a hard break
    /// in the direction the window gives it. TextKit reads each line of a
    /// natural paragraph between hard breaks (U+2028) by its own first strong
    /// letter — a formula's picture neutral, a code span's letters not — and a
    /// line with none left to right ("123." after a Hebrew line, a line of
    /// only a formula); a `Text` reads the whole paragraph in the direction
    /// of its first one ("hello<br>שלום עולם." printed its second line left
    /// to right, the window right to left). So a paragraph whose lines read
    /// in different directions gets every line in an isolate of its own
    /// (`appendIsolated`, as an item's: one rule); a paragraph whose lines
    /// all read one way is left as it is — its `Text`'s first strong letter
    /// is the window's then (a typeset formula is a picture to both, a
    /// source is isolated, `PrintableMath.printedSource`). A text with no
    /// hard break or no right-to-left letter — every text of a left-to-right
    /// document — is answered by one pass over a plain copy of its
    /// characters and returned as it is. Linear: the breaks and the
    /// paragraph ends found in one pass, every line's direction in one walk
    /// over the runs (`TextDirection.firstStrong`).
    static func naturalLines(_ text: AttributedString) -> AttributedString {
        let plain = String(text.characters)
        guard plain.contains(MarkdownRenderer.lineBreak),
              plain.unicodeScalars.contains(where: isStrongRightToLeft) else { return text }
        let paragraphs = lineParts(of: text, plain: plain)
        let directions = TextDirection.firstStrong(text, inEachOf: paragraphs.flatMap { $0 }, neutral: isFormula)
        var result = AttributedString()
        var copied = text.startIndex   // what is in `result` already
        var first = 0                  // the first direction of the paragraph
        for parts in paragraphs {
            let own = directions[first..<first + parts.count].map { $0 ?? false }
            first += parts.count
            guard let last = parts.last, own.contains(where: { $0 != own[0] }) else { continue }
            result += text[copied..<parts[0].lowerBound]
            appendIsolated(parts, own, of: text, to: &result)
            copied = last.upperBound
        }
        guard copied > text.startIndex else { return text }
        result += text[copied...]
        return result
    }

    /// Every paragraph of `text` (`paragraphs(of:)`'s newlines) as its parts
    /// between hard breaks (`TextDirection.hardBreakParts`' breaks), found in
    /// ONE pass over `plain` — the text's characters as a `String` — each
    /// break's index reached by moving forward from the last one. Every
    /// break is checked where it is found, never past the text's end: a
    /// `plain` that is not the text's characters gives the text as one
    /// paragraph of one part (read as it is) instead of trapping, as
    /// `TextDirection.hardBreakParts` does.
    static func lineParts(of text: AttributedString, plain: String) -> [[Range<AttributedString.Index>]] {
        let scalars = text.unicodeScalars
        let lineBreak = MarkdownRenderer.lineBreak.unicodeScalars.first!
        var paragraphs: [[Range<AttributedString.Index>]] = []
        var parts: [Range<AttributedString.Index>] = []
        var start = text.startIndex
        var passed = 0   // scalars from `start` to the next break
        var previous: Unicode.Scalar?
        for scalar in plain.unicodeScalars {
            defer { previous = scalar }
            let newline = scalar == "\n" && previous != "\r"
            guard newline || scalar == lineBreak else { passed += 1; continue }
            guard let found = scalars.index(start, offsetBy: passed, limitedBy: text.endIndex),
                  found < text.endIndex, scalars[found] == scalar else {
                return [[text.startIndex..<text.endIndex]]
            }
            parts.append(start..<found)
            if newline {
                paragraphs.append(parts)
                parts = []
            }
            start = scalars.index(after: found)
            passed = 0
        }
        parts.append(start..<text.endIndex)
        paragraphs.append(parts)
        return paragraphs
    }

    /// Whether each of `parts` of `text` (in order, none overlapping the
    /// next) holds the window's right-to-left embedding
    /// (`TextDirectionAttribute`): one walk over the runs for all of them
    /// (a slice's runs per part cost the text's again and again).
    private static func embeddedParts(_ text: AttributedString,
                                      _ parts: [Range<AttributedString.Index>]) -> [Bool] {
        let runs = text.runs
        var first = runs.startIndex   // the first run that may reach into the next part
        return parts.map { part in
            while first < runs.endIndex, runs[first].range.upperBound <= part.lowerBound {
                runs.formIndex(after: &first)
            }
            var index = first
            while index < runs.endIndex, runs[index].range.lowerBound < part.upperBound {
                // A code span's own embedding in a right-to-left line
                // (`TextDirection.embedCode`) is not its part's.
                if let value = runs[index][TextDirectionAttribute.self],
                   value == TextDirectionAttribute.rightToLeftEmbedding || !TextDirection.isCode(runs[index]) {
                    return true
                }
                runs.formIndex(after: &index)
            }
            return false
        }
    }

    /// `text` with every code span the window embeds left to right in a
    /// right-to-left line (`TextDirection.embedCode`) between U+202A and
    /// U+202C, that embedding in characters: a `Text` does not read the
    /// attribute. An embedding, not an isolate, so what stands beside the
    /// code is ordered as the window orders it. Any other text as it is.
    static func codeEmbedded(_ text: AttributedString) -> AttributedString {
        var spans: [Range<AttributedString.Index>] = []
        for run in text.runs where run[TextDirectionAttribute.self] == [TextDirectionAttribute.leftToRightEmbedding]
            && TextDirection.isCode(run) {
            if let last = spans.last, last.upperBound == run.range.lowerBound {
                spans[spans.count - 1] = last.lowerBound..<run.range.upperBound
            } else {
                spans.append(run.range)
            }
        }
        guard !spans.isEmpty, text.unicodeScalars.contains(where: isStrongRightToLeft) else { return text }
        var result = AttributedString()
        var copied = text.startIndex
        for span in spans {
            result += text[copied..<span.lowerBound]
            result += control("\u{202A}", beside: text, at: span.lowerBound)
            result += text[span]
            result += control("\u{202C}", beside: text, at: span.lowerBound)
            copied = span.upperBound
        }
        result += text[copied...]
        return result
    }

    /// `character` (a bidi mark or isolate print adds) in the look of the
    /// character of `text` at `index`, without what would make it part of
    /// something: a formula's run (the segmenter takes a formula's source
    /// from its run, `InlineMathSegmenter.pieces`), a display formula's, a
    /// link (no click target, no underline of its own).
    private static func control(_ character: String, beside text: AttributedString,
                                at index: AttributedString.Index) -> AttributedString {
        var control = AttributedString(character)
        guard index < text.endIndex, let run = text[index...].runs.first else { return control }
        control.setAttributes(run.attributes)
        control[InlineFormulaAttribute.self] = nil
        control[DisplayMathAttribute.self] = nil
        control.link = nil
        control[AttributeScopes.SwiftUIAttributes.UnderlineStyleAttribute.self] = nil
        control[AttributeScopes.AppKitAttributes.UnderlineStyleAttribute.self] = nil
        return control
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
        guard width > 0, let appKit = try? NSAttributedString(KeyCap.printed(paragraph), including: \.documentText) else {
            return [(paragraph, 0)]
        }
        let storage = NSTextStorage(attributedString: appKit)
        let manager = NSLayoutManager()
        manager.delegate = TaskBoxLine.printRule(for: appKit)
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
    /// character (`firstStrongIsRightToLeft`, the Unicode bidi rules P2/P3
    /// that TextKit's natural direction follows), a formula's run left out:
    /// a typeset formula is a picture in the window and on paper. (The
    /// natural-direction paragraphs that reach here are a quote box's code
    /// lines, which hold no formula.)
    static func runsRightToLeft(_ paragraph: AttributedSubstring, style: NSParagraphStyle) -> Bool {
        switch style.baseWritingDirection {
        case .rightToLeft: return true
        case .leftToRight: return false
        default: return firstStrongIsRightToLeft(paragraph, skipping: isFormula) ?? false
        }
    }

    /// A formula's run: a picture on screen and on paper (its source is
    /// still text in the string), neutral to the direction.
    static func isFormula(_ run: AttributedString.Runs.Run) -> Bool {
        run[InlineFormulaAttribute.self] != nil || run[DisplayMathAttribute.self] != nil
    }

    /// The direction of the FIRST STRONG character of `text` by the Unicode
    /// bidi rules P2/P3 (`FirstStrongScan`), the runs `skipping` says are
    /// neutral left out whole: true right to left, false left to right, nil
    /// when it has none. Reads the scalars of `text` itself, run by run;
    /// `scalarsRead` counts those it read (a linked formula's paragraph
    /// reads its own once, `PrintedFormula.LinkUnderline.Surroundings`).
    static func firstStrongIsRightToLeft(_ text: AttributedSubstring,
                                         skipping: (AttributedString.Runs.Run) -> Bool) -> Bool? {
        var scalarsRead = 0
        return firstStrongIsRightToLeft(text, skipping: skipping, scalarsRead: &scalarsRead)
    }

    static func firstStrongIsRightToLeft(_ text: AttributedSubstring,
                                         skipping: (AttributedString.Runs.Run) -> Bool,
                                         scalarsRead: inout Int) -> Bool? {
        var scan = FirstStrongScan()
        for run in text.runs where !skipping(run) {
            for scalar in text[run.range].unicodeScalars {
                scalarsRead += 1
                if let rightToLeft = scan.feed(scalar) { return rightToLeft }
            }
        }
        return nil
    }

    /// One pass over the characters of a text for its first strong one, as
    /// the Unicode bidi algorithm finds a paragraph's direction (P2/P3): a
    /// strong right-to-left character (`isStrongRightToLeft`) or a
    /// left-to-right letter or mark decides; what an isolate encloses
    /// (U+2066…U+2068 to its U+2069) does not, nor its initiator; an
    /// embedding's or an override's characters (U+202A…U+202E) are no
    /// strong characters and what they enclose decides as any text does.
    /// Digits, punctuation, spaces and markers are not strong (a note's
    /// "1. ", an item's "• ", a task's box), nor a byte order mark or a
    /// combining mark (a Hebrew point, an Arabic haraka: bidi BN, NSM).
    struct FirstStrongScan {
        private var isolates = 0

        /// The decision `scalar` makes, if any: true right to left, false
        /// left to right.
        mutating func feed(_ scalar: Unicode.Scalar) -> Bool? {
            switch scalar.value {
            case 0x2066...0x2068:
                isolates += 1
                return nil
            case 0x2069:
                if isolates > 0 { isolates -= 1 }
                return nil
            default:
                break
            }
            guard isolates == 0 else { return nil }
            if PrintedText.isStrongRightToLeft(scalar) { return true }
            if scalar.value == 0x200E || PrintedText.isLeftToRightLetter(scalar) { return false }   // LRM, a letter
            return nil
        }
    }

    /// Whether `scalar` is of a script written without spaces between its
    /// words — Han, Hiragana, Katakana, Hangul, Thai, Lao, Khmer, Myanmar
    /// (Unicode `Scripts.txt`, by their blocks). A text holding one prints
    /// as before 1.17, one `Text` in SwiftUI's own box (`PrintableMath.text`):
    /// with more room between its lines PDFKit ends a line at every wrap,
    /// and a copy or a search breaks inside a word ("漢字⏎かな").
    static func isWrittenWithoutSpaces(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0x0E00...0x0EFF,                                                       // Thai, Lao
             0x1000...0x109F, 0xA9E0...0xA9FF, 0xAA60...0xAA7F,                     // Myanmar
             0x1100...0x11FF, 0x3130...0x318F, 0xA960...0xA97F, 0xAC00...0xD7FF,
             0xFFA0...0xFFDC,                                                       // Hangul
             0x1780...0x17FF, 0x19E0...0x19FF,                                      // Khmer
             0x3041...0x30FF, 0x31F0...0x31FF, 0x32D0...0x32FE, 0x3300...0x3357,
             0xFF66...0xFF9D, 0x1AFF0...0x1B16F,                                    // Hiragana, Katakana
             0x2E80...0x2FDF, 0x3005, 0x3007, 0x3021...0x3029, 0x3038...0x303B,
             0x3400...0x4DBF, 0x4E00...0x9FFF, 0xF900...0xFAFF, 0x20000...0x3FFFF:  // Han
            return true
        default:
            return false
        }
    }

    /// A strong right-to-left character (bidi class R or AL): the
    /// right-to-left mark, a LETTER of the right-to-left blocks, and the
    /// signs of those blocks whose bidi class is R or AL (`rightToLeftSigns`:
    /// the Hebrew maqaf and sof pasuq, the Arabic semicolon, question mark
    /// and full stop, Syriac and Samaritan punctuation, N'Ko and Adlam
    /// digits, the Arabic letter mark…). Nothing else in those blocks
    /// decides: not their combining marks (NSM: a Hebrew point, an Arabic
    /// haraka), their other digits (AN, EN), the Arabic comma (CS) or
    /// percent sign (ET), nor U+FEFF (BN), at the end of the presentation
    /// forms. (Also `PrintedLinks`: a printed unit holding one keeps no
    /// link.)
    static func isStrongRightToLeft(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0x200F: return true                                              // RLM
        case 0x0590...0x08FF, 0xFB1D...0xFDFF, 0xFE70...0xFEFF,
             0x10800...0x10FFF, 0x1E800...0x1EFFF:                            // Hebrew … Arabic, presentation forms
            return isLetter(scalar) || rightToLeftSigns.contains { $0.contains(scalar.value) }
        default: return false
        }
    }

    /// The characters of the right-to-left blocks that are no letters yet
    /// strong right to left (bidi class R or AL), from the Unicode 15
    /// character database (`DerivedBidiClass`). Asked only for a scalar of
    /// those blocks that is no letter.
    private static let rightToLeftSigns: [ClosedRange<UInt32>] = [
        0x05BE...0x05BE, 0x05C0...0x05C0, 0x05C3...0x05C3, 0x05C6...0x05C6, 0x05F3...0x05F4, 0x0608...0x0608,
        0x060B...0x060B, 0x060D...0x060D, 0x061B...0x061F, 0x066D...0x066D, 0x06D4...0x06D4, 0x06FD...0x06FE,
        0x0700...0x070D, 0x070F...0x070F, 0x07C0...0x07C9, 0x07FE...0x07FF, 0x0830...0x083E, 0x085E...0x085E,
        0x0888...0x0888, 0xFBB2...0xFBC2, 0xFDFC...0xFDFC, 0x10857...0x1085F, 0x10877...0x1087F, 0x108A7...0x108AF,
        0x108FB...0x108FF, 0x10916...0x1091B, 0x1093F...0x1093F, 0x109BC...0x109BD, 0x109C0...0x109CF,
        0x109D2...0x109FF, 0x10A40...0x10A48, 0x10A50...0x10A58, 0x10A7D...0x10A7F, 0x10A9D...0x10A9F,
        0x10AC8...0x10AC8, 0x10AEB...0x10AF6, 0x10B58...0x10B5F, 0x10B78...0x10B7F, 0x10B99...0x10B9C,
        0x10BA9...0x10BAF, 0x10CFA...0x10CFF, 0x10EAD...0x10EAD, 0x10F1D...0x10F26, 0x10F51...0x10F59,
        0x10F86...0x10F89, 0x10FC5...0x10FCB, 0x1E8C7...0x1E8CF, 0x1E950...0x1E959, 0x1E95E...0x1E95F,
        0x1EC71...0x1ECB4, 0x1ED01...0x1ED3D,
    ]

    /// A left-to-right letter, as far as `FirstStrongScan` and
    /// `TextDirection.firstStrong` ask (a scalar `isStrongRightToLeft`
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

// MARK: - The window's line box on paper (1.17)

/// How far a printed `Text` is moved off SwiftUI's own line box to TextKit
/// 1's, the box the Compact window lays the same font out in (`PrintedLines`
/// applies it). The two differ by font: TextKit puts about 0.2 em above the
/// glyphs of Helvetica and Palatino and a font's own leading below them
/// (Times New Roman, Arial, Helvetica Neue, Monaco), SwiftUI neither — at
/// 14 pt Helvetica's line is 17 pt in the window and 14 on paper, Palatino's
/// 19 and 16; the system font, Georgia and Menlo are the same in both
/// (measured 2026-12-05 over the 226 installed families at print's sizes:
/// 112 printed closer than the window). The page is the Compact window's
/// column (`ExportOptions`) and its rhythm is read from TextKit's lines
/// (`PrintRhythm.row`), so every line of such a font, and the space around
/// every block of it, printed closer than the window it was measured for.
///
/// `spacing` sets each next line TextKit's pitch below the one before,
/// `above` moves the first line down to TextKit's baseline, `below` ends the
/// last line where TextKit's box ends. Only ever MORE room: where SwiftUI's
/// own box is the taller one (the system font at 11 and 16 pt by a point —
/// code, an H5 —, some script, symbol and emoji faces) nothing moves.
/// SwiftUI ignores a negative line spacing (measured: three lines are as
/// tall at −2 as at 0), so its lines cannot be set closer, and a frame cut
/// shorter than its text would let the ink leave it.
struct PrintedLineBox: Hashable {
    let above: CGFloat
    let spacing: CGFloat
    let below: CGFloat

    /// SwiftUI's box is TextKit's, or taller: nothing to move.
    static let none = PrintedLineBox(above: 0, spacing: 0, below: 0)

    /// From the two line boxes of one font: each one's pitch (one line's
    /// height, the distance between two lines' tops) and first baseline
    /// (from the box's top). What TextKit adds is split as TextKit puts it —
    /// above the baseline as far as its baseline is lower, the rest below.
    /// Under a thousandth of a point is nothing (noise is not a move).
    init(textKit: (pitch: CGFloat, baseline: CGFloat), swiftUI: (pitch: CGFloat, baseline: CGFloat)) {
        let gap = textKit.pitch - swiftUI.pitch
        guard gap >= 0.001 else {
            self = .none
            return
        }
        let above = min(max(0, textKit.baseline - swiftUI.baseline), gap)
        let below = gap - above
        self.init(above: above < 0.001 ? 0 : above, spacing: gap, below: below < 0.001 ? 0 : below)
    }

    init(above: CGFloat, spacing: CGFloat, below: CGFloat) {
        self.above = above
        self.spacing = spacing
        self.below = below
    }

    /// The box of `attributed`'s lines: the one of the font most of its
    /// characters are set in — its SwiftUI-scope font, which `Text` draws,
    /// and the same run's AppKit-scope font, which the window lays out (dual
    /// scope: the same face) —, with the face the window borrows for most of
    /// that font's characters, if it borrows for most (`windowLine`).
    /// `none` when no run carries both (the view's font draws it, as
    /// before). A run of another font on a line (inline code, a formula's
    /// picture) and a borrowed glyph on a line of the font's own (an emoji in
    /// Helvetica) are not followed: `Text` has one line spacing for all its
    /// lines. The AppKit font is read through AppKit's string, for that one
    /// run: the typed key of a font that is not Sendable costs a warning per
    /// use.
    static func of(_ attributed: AttributedString) -> PrintedLineBox {
        measured(attributed)?.lines?.box ?? .none
    }

    /// A text's face (`dominant(_:)`) and its two lines (`lines(appKit:
    /// swiftUI:text:)`): what `of(_:)` and `PrintableMath.text` read.
    struct Measured {
        let dominant: Dominant
        let lines: Lines?
    }

    /// `attributed`'s face and lines; nil when no run carries both fonts.
    /// The last text asked is answered again without reading it (1.18): an
    /// item's text is asked for its marker's box and for its own, and SwiftUI
    /// builds a list's rows twice per page, so each item's face was read four
    /// times in a row (45,701 reads for 11,500 texts in a 381-page document).
    /// The answer depends on the text alone — its characters and its runs'
    /// fonts in both scopes — and on the thread (`lines` measures on the main
    /// one only): it is kept on the main thread only, ONE text at a time, let
    /// go when the main thread's current turn ends (no document's text kept
    /// after its export), and given only to the SAME text — the same storage
    /// (`isSameStorage`), as every one of those repeats is: the item's text
    /// handed on unchanged. Not to an equal one: `==` takes canonically
    /// equivalent strings for equal (a precomposed "é" and "e" + U+0301), while
    /// a face is chosen by scalar counts and its line by its own characters;
    /// and `==` with a scalar check cost README-sized documents more
    /// instructions than the reads it saved (measured). A text built apart
    /// is simply read again.
    static func measured(_ attributed: AttributedString) -> Measured? {
        guard Thread.isMainThread else { return read(attributed) }
        #if DEBUG
        facesAsked.record()
        #endif
        cacheLock.lock()
        let last = lastMeasured
        cacheLock.unlock()
        if let last, isSameStorage(last.text, attributed) {
            return last.answer
        }
        let answer = read(attributed)
        cacheLock.lock()
        let forgetLater = lastMeasured == nil
        lastMeasured = (attributed, answer)
        cacheLock.unlock()
        if forgetLater {
            DispatchQueue.main.async {
                cacheLock.lock()
                lastMeasured = nil
                cacheLock.unlock()
            }
        }
        return answer
    }

    /// Whether `a` and `b` are one value bit for bit: they hold the same
    /// storage, so the same characters and attributes. The memo keeps its
    /// copy, so that storage is shared and never changed in place (a change
    /// to either copy copies it first) nor freed and reused while it is kept.
    /// Two equal texts built apart are not the same: read again. (Also how
    /// `PrintedFormula.LinkUnderline` checks, in Debug, that the paragraph
    /// it is handed is its own.)
    static func isSameStorage(_ a: AttributedString, _ b: AttributedString) -> Bool {
        withUnsafeBytes(of: a) { left in withUnsafeBytes(of: b) { right in left.elementsEqual(right) } }
    }

    private static func read(_ attributed: AttributedString) -> Measured? {
        #if DEBUG
        facesRead.record()
        #endif
        guard let dominant = dominant(attributed) else { return nil }
        return Measured(dominant: dominant,
                        lines: lines(appKit: dominant.appKit, swiftUI: dominant.swiftUI, text: dominant.text))
    }

    /// `measured(_:)`'s one text (main thread only).
    private static var lastMeasured: (text: AttributedString, answer: Measured?)?

    #if DEBUG
    /// Tests: texts whose face and lines were asked for on the main thread
    /// (`measured(_:)`), and those read (`dominant(_:)` and `lines`).
    static let facesAsked = PrintedLayout.Count()
    static let facesRead = PrintedLayout.Count()
    #endif

    /// The face most of a text's characters are set in, as `of(_:)` reads
    /// it: its SwiftUI font, the same run's AppKit font, and its characters
    /// (up to `scanLimit`) for `windowLine`.
    struct Dominant {
        let appKit: NSFont
        let swiftUI: Font
        let text: String
    }

    /// The face `of(_:)` takes the box of; nil when no run carries both
    /// fonts.
    static func dominant(_ attributed: AttributedString) -> Dominant? {
        var counts: [Font: Int] = [:]
        var best: (font: Font, run: Range<AttributedString.Index>, count: Int)?
        for run in attributed.runs {
            guard let font = run[FontKey.self] else { continue }
            let count = (counts[font] ?? 0) + attributed.unicodeScalars[run.range].count
            counts[font] = count
            if count > best?.count ?? 0 { best = (font, run.range, count) }
        }
        // The run's first character carries its AppKit font; its text is
        // copied whole (a String from the characters, not scalar by scalar).
        guard let best,
              let appKit = (try? NSAttributedString(AttributedString(attributed[best.run.lowerBound ..<
                    attributed.characters.index(after: best.run.lowerBound)]), including: \.appKit))?
                .attribute(.font, at: 0, effectiveRange: nil) as? NSFont else { return nil }
        var text = ""
        var room = scanLimit
        for run in attributed.runs where room > 0 && run[FontKey.self] == best.font {
            let part = String(attributed.characters[run.range])
            let count = part.unicodeScalars.count
            text += count > room ? String(part.unicodeScalars.prefix(room)) : part
            room -= min(count, room)
        }
        return Dominant(appKit: appKit, swiftUI: best.font, text: text)
    }

    typealias FontKey = AttributeScopes.SwiftUIAttributes.FontAttribute

    /// The box of `text` set in `appKit` in the window and drawn in `swiftUI`
    /// on paper (no `text`: the font's own box). SwiftUI's box is MEASURED (a
    /// hosting view's layout: it is no published function of the font's
    /// metrics — Helvetica's is round(ascender) + round(descender), the
    /// system font's at 11 and 16 pt a point more, a symbol font's neither),
    /// so it is read on the main thread, where print lays its views out;
    /// anywhere else: `none`. Once per font, size and window line.
    static func of(appKit: NSFont, swiftUI: Font, text: String = "") -> PrintedLineBox {
        lines(appKit: appKit, swiftUI: swiftUI, text: text)?.box ?? .none
    }

    /// One line of a face in both systems: TextKit's (the window's) and
    /// SwiftUI's, each as `textKitLine` / `swiftUILine` give it, and the
    /// box that moves the second onto the first.
    struct Lines {
        let box: PrintedLineBox
        let textKit: (pitch: CGFloat, baseline: CGFloat)
        let swiftUI: (pitch: CGFloat, baseline: CGFloat)
    }

    /// `of(appKit:swiftUI:text:)`'s two lines; nil off the main thread.
    /// Once per font, size and window line.
    static func lines(appKit: NSFont, swiftUI: Font, text: String = "") -> Lines? {
        guard Thread.isMainThread else { return nil }
        // A text the font has every glyph for is on the font's own line
        // (`windowLine` would say so too, at many times the cost).
        let line = borrows(text, font: appKit) ? windowLine(text, font: appKit) : " "
        let key = Key(name: appKit.fontName, size: appKit.pointSize, swiftUI: swiftUI, line: line)
        cacheLock.lock()
        if let known = cache[key] {
            cacheLock.unlock()
            return known
        }
        cacheLock.unlock()
        let textKit = textKitLine(appKit, line: line)
        let swiftUI = swiftUIBox(swiftUI)
        let made = Lines(box: PrintedLineBox(textKit: textKit, swiftUI: swiftUI), textKit: textKit, swiftUI: swiftUI)
        cacheLock.lock()
        if cache.count >= 256 { cache.removeAll() }
        cache[key] = made
        cacheLock.unlock()
        return made
    }

    /// `swiftUILine(font)`, once per font (main thread only).
    static func swiftUIBox(_ font: Font) -> (pitch: CGFloat, baseline: CGFloat) {
        cacheLock.lock()
        if let known = swiftUICache[font] {
            cacheLock.unlock()
            return known
        }
        cacheLock.unlock()
        let made = MainActor.assumeIsolated { swiftUILine(font) }
        cacheLock.lock()
        if swiftUICache.count >= 256 { swiftUICache.removeAll() }
        swiftUICache[font] = made
        cacheLock.unlock()
        return made
    }

    private struct Key: Hashable {
        let name: String
        let size: CGFloat
        let swiftUI: Font
        let line: String
    }
    private static let cacheLock = NSLock()
    private static var cache: [Key: Lines] = [:]
    private static var swiftUICache: [Font: (pitch: CGFloat, baseline: CGFloat)] = [:]
    private static var asciiCache: [String: Bool] = [:]

    /// How many characters of a text `of` reads to find what the window
    /// borrows for it: a paragraph's worth decides, a long one costs no more.
    static let scanLimit = 2048

    /// Whether `font` has no glyph for a drawn character of `text` (no
    /// space, control or format character): the window sets it in a face of
    /// the system's choice and makes its line as tall as that face's
    /// (`windowLine`), a line of `Text` stays the font's own.
    static func borrows(_ text: String, font: NSFont) -> Bool {
        // ASCII in a face with every printable ASCII glyph (most text): no
        // glyph looked up — the lookup is most of what the system face pays
        // for a paragraph (34 ns a character, measured 2026-12-06).
        if text.utf8.allSatisfy({ $0 < 0x80 }), hasPrintableASCII(font) { return false }
        let units = Array(text.utf16)
        guard !units.isEmpty else { return false }
        var glyphs = [CGGlyph](repeating: 0, count: units.count)
        // Every character mapped: nothing borrowed, no character looked at.
        guard !CTFontGetGlyphsForCharacters(font as CTFont, units, &glyphs, units.count) else { return false }
        var offset = 0
        for scalar in text.unicodeScalars {
            defer { offset += scalar.utf16.count }
            guard glyphs[offset] == 0 else { continue }
            switch scalar.properties.generalCategory {
            case .spaceSeparator, .control, .format, .surrogate, .unassigned, .lineSeparator, .paragraphSeparator:
                continue
            default:
                return true
            }
        }
        return false
    }

    /// Whether `font` has a glyph for every printable ASCII character
    /// (U+0021 to U+007E; a space and a control are never borrowed), once per
    /// face.
    private static func hasPrintableASCII(_ font: NSFont) -> Bool {
        let name = font.fontName
        cacheLock.lock()
        if let known = asciiCache[name] {
            cacheLock.unlock()
            return known
        }
        cacheLock.unlock()
        let units = (0x21...0x7E).map { UniChar($0) }
        var glyphs = [CGGlyph](repeating: 0, count: units.count)
        let made = CTFontGetGlyphsForCharacters(font as CTFont, units, &glyphs, units.count)
        cacheLock.lock()
        if asciiCache.count >= 256 { asciiCache.removeAll() }
        asciiCache[name] = made
        cacheLock.unlock()
        return made
    }

    /// The line the window's lines of `text` set in `font` are like, for
    /// `textKitLine`: a space — a glyph of the font's own, whatever its
    /// script — when `font` has glyphs for most of `text`; else a character
    /// of the face the window borrows for most of it, after that space when
    /// the font draws anything of the text itself (a letter, a space between
    /// borrowed words), alone when it draws nothing. TextKit sets a
    /// character `font` has no glyph for in a face of the system's choice
    /// and makes the line as tall as the tallest face on it; SwiftUI keeps the line of the font it was given, whatever
    /// it borrows (measured 2026-12-05: Latin text in Al Tarikh 17 pt in the
    /// window, 14 on paper; Chinese in Helvetica 20 and 14; Arabic in Geeza
    /// Pro, its own script, 19.9 and 18 — no borrowing, Geeza Pro's own box,
    /// which an "H", a glyph it lacks, would not give). Only when the
    /// borrowed characters outnumber the font's own is every line taken to
    /// hold one; one emoji in a paragraph would otherwise open all its
    /// lines. Spaces, controls and format characters (a word joiner, a
    /// direction mark) count for neither. Of the borrowed faces, the one
    /// most characters are lent by, the first such character standing for
    /// it; the first face on a tie. A thematic break's dashes (box drawing)
    /// count for neither either: a rule is its own line, so in a quote or an
    /// alert run that holds letters of the font's own (one `Text`, one box
    /// for all its lines) it must not give every line the lending face's
    /// line (in the system face 0.39 pt more per line than its own
    /// line); only a run with no letter of its own takes the lending
    /// face alone (the window's line of a lone rule in a face without box
    /// drawing: at 14 pt 16.4 pt for the system font against its own 17).
    static func windowLine(_ text: String, font: NSFont) -> String {
        let units = Array(text.utf16)
        guard !units.isEmpty else { return " " }
        var glyphs = [CGGlyph](repeating: 0, count: units.count)
        _ = CTFontGetGlyphsForCharacters(font as CTFont, units, &glyphs, units.count)
        var own = 0
        var ownSpace = false
        var ownLetter = false
        var rule: Unicode.Scalar?
        var borrowed: [Unicode.Scalar: Int] = [:]
        var order: [Unicode.Scalar] = []
        var offset = 0
        for scalar in text.unicodeScalars {
            defer { offset += scalar.utf16.count }
            let category = scalar.properties.generalCategory
            switch category {
            case .spaceSeparator:
                ownSpace = ownSpace || glyphs[offset] != 0
                continue
            case .control, .format, .surrogate, .unassigned, .lineSeparator, .paragraphSeparator:
                continue
            default:
                break
            }
            if (0x2500...0x257F).contains(scalar.value) {
                if glyphs[offset] == 0 { rule = rule ?? scalar }
            } else if glyphs[offset] != 0 {
                own += 1
                switch category {
                case .uppercaseLetter, .lowercaseLetter, .titlecaseLetter, .modifierLetter, .otherLetter:
                    ownLetter = true
                default:
                    break
                }
            } else {
                if borrowed[scalar] == nil { order.append(scalar) }
                borrowed[scalar, default: 0] += 1
            }
        }
        guard borrowed.values.reduce(0, +) > own else {
            guard let rule, !ownLetter else { return " " }
            return String(rule)
        }
        var faces: [(name: String, count: Int, first: Unicode.Scalar)] = []
        for scalar in order.prefix(128) {
            let character = String(scalar) as CFString
            let lent = CTFontCreateForString(font as CTFont, character, CFRange(location: 0, length: CFStringGetLength(character)))
            let name = CTFontCopyPostScriptName(lent) as String
            let count = borrowed[scalar] ?? 0
            if let index = faces.firstIndex(where: { $0.name == name }) {
                faces[index].count += count
            } else {
                faces.append((name, count, scalar))
            }
        }
        guard let lender = faces.max(by: { $0.count < $1.count }) else { return " " }
        return (own > 0 || ownSpace ? " " : "") + String(lender.first)
    }

    /// TextKit 1's line box of `font`, as the window's text views (and the
    /// measurer, `BlockHeightMeasurer.textInk`) lay it out: two lines of
    /// `line` (`windowLine`; a space: the font's own box), their distance and
    /// the first one's baseline. A real layout, never `defaultLineHeight`
    /// (Times New Roman: 16 against the 15.595 a layout gives).
    static func textKitLine(_ font: NSFont, line: String = " ") -> (pitch: CGFloat, baseline: CGFloat) {
        let storage = NSTextStorage(string: line + "\n" + line, attributes: [.font: font])
        let layoutManager = NSLayoutManager()
        let container = NSTextContainer(size: NSSize(width: 1000, height: CGFloat.greatestFiniteMagnitude))
        container.lineFragmentPadding = 0
        layoutManager.addTextContainer(container)
        storage.addLayoutManager(layoutManager)
        layoutManager.ensureLayout(for: container)
        let first = layoutManager.lineFragmentRect(forGlyphAt: 0, effectiveRange: nil)
        let secondLine = (line as NSString).length + 1
        let second = layoutManager.lineFragmentRect(forGlyphAt: layoutManager.glyphIndexForCharacter(at: secondLine),
                                                    effectiveRange: nil)
        return (second.minY - first.minY, layoutManager.location(forGlyphAt: 0).y)
    }

    /// SwiftUI's line box of `font`: one and two lines of `Text` laid out
    /// at their ideal size, and the first baseline read off a first-baseline
    /// stack beside a tall empty view (the stack's height is that view's
    /// plus the text's box below its baseline).
    @MainActor
    static func swiftUILine(_ font: Font) -> (pitch: CGFloat, baseline: CGFloat) {
        func height<V: View>(_ view: V) -> CGFloat { NSHostingView(rootView: view.fixedSize()).fittingSize.height }
        let one = height(Text("H").font(font))
        let two = height(Text("H\nH").font(font))
        let tall: CGFloat = 1000
        let beside = height(HStack(alignment: .firstTextBaseline, spacing: 0) {
            Text("H").font(font)
            Color.clear.frame(width: 1, height: tall)
        })
        return (two - one, one - (beside - tall))
    }
}

/// Printed lines of text: a `Text` in the window's line box (`PrintedLineBox`).
/// EVERY printed text set in the document's fonts is made through this one
/// view — `PrintableMath.text` (paragraphs, list items, headings, quotes,
/// alerts, notes, table cells, a summary's caption), a code block's code
/// (`PrintedCode.codeText`), a front-matter cell, a quote's blank line —
/// so no kind can print in SwiftUI's box again. Where the boxes agree it is
/// the `Text` alone, as before.
///
/// A paragraph whose lines one line box cannot give (`windowLines(of:…)`:
/// inline code in Helvetica, a formula, an emoji line) is drawn one `Text`
/// per line instead, each line where TextKit puts it at the printed column.
struct PrintedLines: View {
    private let content: Content
    @Environment(\.multilineTextAlignment) private var alignment

    private enum Content {
        case text(Text, PrintedLineBox)
        case lines([Line], width: CGFloat)
    }

    /// One line of a paragraph printed line by line: its `Text` (nil for an
    /// empty line), the height TextKit gives it — from its top to the next
    /// line's top — and its baseline from that top.
    struct Line {
        let text: Text?
        let height: CGFloat
        let baseline: CGFloat
    }

    /// Not tied to the main actor (a view's members are, by the SDK's
    /// `View`): `PrintableMath.text` and `PrintedCode.codeText` make these
    /// outside a body.
    nonisolated init(_ text: Text, box: PrintedLineBox) {
        content = .text(text, box)
    }

    /// `attributed` as `Text`, in the box of its own font.
    nonisolated init(_ attributed: AttributedString) {
        self.init(Text(attributed), box: .of(attributed))
    }

    /// `lines` top to bottom, `width` wide (the printed column they were
    /// broken at).
    nonisolated init(lines: [Line], width: CGFloat) {
        content = .lines(lines, width: width)
    }

    var body: some View {
        switch content {
        case .text(let text, let box) where box == .none:
            text
        case .text(let text, let box):
            text
                .lineSpacing(box.spacing)
                .padding(.top, box.above)
                .padding(.bottom, box.below)
        case .lines(let lines, let width):
            linesBody(lines, width: width)
        }
    }

    /// Each line in a row as tall as TextKit's line, its `Text` on TextKit's
    /// baseline (an overlay: SwiftUI's own box of the line, taller or not,
    /// never moves a row), aligned as the paragraph's `Text` would align it.
    /// The stack's baselines are its first and last line's, for a list
    /// marker beside it (`PrintedTextBlock`).
    private func linesBody(_ lines: [Line], width: CGFloat) -> some View {
        let horizontal: HorizontalAlignment
        switch alignment {
        case .center: horizontal = .center
        case .trailing: horizontal = .trailing
        default: horizontal = .leading
        }
        let first = lines.first?.baseline ?? 0
        let last = lines.dropLast().reduce(0) { $0 + $1.height } + (lines.last?.baseline ?? 0)
        return VStack(alignment: horizontal, spacing: 0) {
            ForEach(lines.indices, id: \.self) { index in
                let line = lines[index]
                Color.clear
                    .frame(width: width, height: line.height)
                    .alignmentGuide(.firstTextBaseline) { _ in line.baseline }
                    .overlay(alignment: Alignment(horizontal: horizontal, vertical: .firstTextBaseline)) {
                        if let text = line.text {
                            text.fixedSize()
                        }
                    }
            }
        }
        .environment(\.displayScale, Self.linePlacementScale)
        .alignmentGuide(.firstTextBaseline) { _ in first }
        .alignmentGuide(.lastTextBaseline) { _ in last }
    }

    /// The pixel grid the line rows and their `Text`s are placed on. SwiftUI
    /// snaps every view to its OWN `displayScale` (a `Text` too: its own
    /// environment decides, not its row's), and print renders at 1, so
    /// TextKit's fractional pitch (Times New Roman at 14 pt: 16.59) would land
    /// 17, 17, 16 — a line 0.82 pt off the window's. At 4 every line stands
    /// within 0.13 pt of TextKit's. Not finer: a formula's transparent
    /// placeholder is rasterized at this scale (16 times 1x's pixels here; at
    /// 100 a 60 × 20 pt formula would be 6 000 × 2 000 pixels). Decorations
    /// and run backgrounds draw the same at any scale (measured).
    static let linePlacementScale: CGFloat = 4
}

#if DEBUG
extension PrintedLines {
    /// The lines, when the paragraph prints line by line (tests).
    var printedLines: [Line]? {
        if case .lines(let lines, _) = content { return lines }
        return nil
    }
}
#endif

// MARK: - A paragraph printed line by line (1.17)
//
// One `Text` in the window's line box (`PrintedLineBox`) gives every line one
// pitch: the face's. A paragraph whose lines are not all alike cannot print
// so: SwiftUI makes a line holding inline code taller than the body face's
// line (Helvetica at 14 pt: 16 against 14, so 19 on paper with the box's 3
// where the window has 17), and TextKit makes a line holding a glyph of a
// borrowed face (an emoji, Chinese in a Latin face) or a tall formula taller
// than the others. Such a paragraph prints as TextKit breaks it at the
// printed column, each line its own `Text` on TextKit's baseline, each row
// TextKit's line height: the lines ARE the window's lines, and the block is
// exactly as tall as their sum. The system face comes here only with a
// formula (its box is `none`: SwiftUI's line is TextKit's, but not a line
// holding a picture, 1.18), never a paragraph with right-to-left script (a
// line `Text` takes its direction from its own first strong letter; such a
// paragraph keeps its path, `PrintedText.windowLines`).

extension PrintedLines {
    /// A piece of a printed paragraph, in order (`PrintableMath.text`).
    enum Part {
        /// Characters `Text` draws (both scopes' fonts): split where a line
        /// ends.
        case text(AttributedString)
        /// A formula's placeholder (`PrintedFormula.inline`), drawn
        /// `descent` below the baseline: one picture, never split. `window`:
        /// the box TextKit breaks and measures the paragraph with — the one
        /// the window lays the same formula out in
        /// (`FittingMathAttachment.bounds`: centred on the text's cap height)
        /// united with the box the page draws it in (on its own baseline, as
        /// print always drew it): the window's line, grown only by what the
        /// drawn picture needs above or below, so a line never ends above or
        /// below its own picture (`PrintableMath.text`).
        case picture(NSImage, descent: CGFloat, window: CGRect)
    }

    /// `parts` — the paragraph `attributed` as `PrintableMath.text` prints
    /// it — line by line as TextKit breaks them `column` wide, when its lines
    /// are not all the dominant face's (`dominant`, whose two lines are
    /// `face`: the caller's `PrintedLineBox.lines`, read once per paragraph
    /// — the read scans the text): a run in another font, a formula or a
    /// borrowed glyph makes a line of another height in TextKit (the window)
    /// or in SwiftUI (one `Text`).
    /// Nil when one `Text` in the box prints the window's lines already —
    /// and always for a face whose box is `none` (the system face: SwiftUI's
    /// line is TextKit's, or taller) unless the paragraph holds a formula,
    /// off the main thread, without a column, for right-to-left script, for
    /// a run with no font of its own (`Text` sets it in the view's font,
    /// TextKit could not), and for a soft hyphen (TextKit hyphenates at
    /// U+00AD and inside a word that holds one; a line `Text` would draw
    /// neither hyphen, one `Text` draws both).
    ///
    /// A sub- or superscript (`holdsAScript`, #68 T2) is another: SwiftUI
    /// makes a line holding one taller than the face's line in every face
    /// (the system face at 14 pt: 20 against 17), where the window's line
    /// rule (`TaskBoxLine`) keeps the face's pitch; such a paragraph prints
    /// line by line as a formula's does.
    ///
    /// A formula's picture is the one thing a face's box cannot answer:
    /// SwiftUI gives a line holding a picture `h` tall lowered by `d` a
    /// pitch of `h + d + 3` in EVERY face (an inline fraction at 14 pt: 32.33
    /// on paper where the window's line is 21), so a formula paragraph prints
    /// line by line in the system face too (1.18). Without one, a face whose
    /// box is `none` asks nothing more: its one `Text` already prints the
    /// window's lines, and the run scan and TextKit layout below would be
    /// work for nothing in the default face (1.17's export cost, D60).
    nonisolated static func windowLines(of parts: [Part], in attributed: AttributedString,
                                        dominant: PrintedLineBox.Dominant?, face: PrintedLineBox.Lines?,
                                        column: CGFloat?, holdsAScript: Bool = false) -> PrintedLines? {
        // Read once, from the parts the caller built: a typeset formula is
        // a `.picture` (one that does not typeset is its source, text).
        let holdsAFormula = parts.contains { if case .picture = $0 { return true } else { return false } }
        let forced = holdsAFormula || holdsAScript
        guard let column, column > 0, let face, face.box != .none || forced, Thread.isMainThread,
              let dominant,
              !attributed.unicodeScalars.contains(where: PrintedText.isStrongRightToLeft),
              !attributed.unicodeScalars.contains("\u{AD}") else { return nil }
        // What is not the dominant face: another font, a formula, a borrowed glyph.
        var fonts = Set<Font>()
        for case .text(let text) in parts {
            for run in text.runs where !text[run.range].characters.isEmpty {
                guard let font = run[PrintedLineBox.FontKey.self] else { return nil }
                if font != dominant.swiftUI { fonts.insert(font) }
            }
        }
        guard !fonts.isEmpty || forced
                || PrintedLineBox.borrows(String(attributed.characters), font: dominant.appKit) else { return nil }
        guard let laidOut = TextKitParagraph(parts, column: column) else { return nil }
        // One `Text` in the box is exact when every TextKit line is the
        // face's and SwiftUI makes no line taller than the face's.
        let swiftUI = face.swiftUI
        func fits(ascent: CGFloat, descent: CGFloat) -> Bool {
            ascent <= swiftUI.baseline + 0.01 && descent <= swiftUI.pitch - swiftUI.baseline + 0.01
        }
        let alike = laidOut.lines.allSatisfy {
            abs($0.height - face.textKit.pitch) < 0.01 && abs($0.baseline - face.textKit.baseline) < 0.01
        }
        // A formula always prints line by line: SwiftUI makes a line with a
        // picture taller than its box says (Hiragino Sans, $x^2$ at 14 pt:
        // 22.5 against the window's 21, the picture well inside the box).
        // So does a script (SwiftUI grows its line for the run's offset).
        if alike, !forced,
           fonts.allSatisfy({ let box = PrintedLineBox.swiftUIBox($0)
                              return fits(ascent: box.baseline, descent: box.pitch - box.baseline) }) {
            return nil
        }
        return PrintedLines(lines: laidOut.lines, width: column)
    }
}

/// A printed paragraph laid out by TextKit as the window lays it out
/// (`PrintedLines.windowLines`): the measurer's stack (`lineFragmentPadding`
/// 0, `TaskBoxLine.rule`), no paragraph style and no AppKit baseline offset
/// (`Text` draws neither, and print's text has none) but a sub- or
/// superscript's own (`ScriptRun`: its SwiftUI twin moves the run in the
/// line's `Text`, and the line rule keeps the line the face's), a formula as an
/// attachment in the window's box (`Part.picture`). Each line
/// fragment becomes a `PrintedLines.Line`: the parts it holds, without the
/// line's break and its trailing spaces (a wrapped line ends there in the
/// window; a `Text` would centre or right-align them).
struct TextKitParagraph {
    let lines: [PrintedLines.Line]

    #if DEBUG
    /// Unit tests only: paragraphs laid out for the line path. A paragraph
    /// one `Text` prints (the system face's without a formula) makes none.
    static let made = PrintedLayout.Count()
    #endif

    init?(_ parts: [PrintedLines.Part], column: CGFloat) {
        #if DEBUG
        Self.made.record()
        #endif
        let string = NSMutableAttributedString()
        var ranges: [NSRange] = []
        for part in parts {
            let start = string.length
            switch part {
            case .text(let text):
                guard let converted = try? NSAttributedString(KeyCap.printed(text), including: \.documentText) else { return nil }
                string.append(converted)
            case .picture(_, _, let window):
                // No font, as the window's (`makeNSAttributedString`): a
                // font on it changes the line it starts (Al Tarikh: 2.5 pt).
                string.append(NSAttributedString(attachment: Picture(window)))
            }
            ranges.append(NSRange(location: start, length: string.length - start))
        }
        let whole = NSRange(location: 0, length: string.length)
        string.removeAttribute(.paragraphStyle, range: whole)
        string.removeAttribute(.baselineOffset, range: whole)
        string.enumerateAttribute(.script, in: whole) { value, range, _ in
            if let script = value as? ScriptRun { string.addAttribute(.baselineOffset, value: script.offset, range: range) }
        }

        let storage = NSTextStorage(attributedString: string)
        let manager = NSLayoutManager()
        manager.delegate = TaskBoxLine.printRule(for: string)
        let container = NSTextContainer(size: NSSize(width: column, height: .greatestFiniteMagnitude))
        container.lineFragmentPadding = 0
        manager.addTextContainer(container)
        storage.addLayoutManager(manager)
        manager.ensureLayout(for: container)
        var fragments: [(rect: CGRect, baseline: CGFloat, characters: NSRange)] = []
        manager.enumerateLineFragments(forGlyphRange: manager.glyphRange(for: container)) { rect, _, _, glyphs, _ in
            fragments.append((rect, Self.baseline(of: glyphs, in: manager, storage: storage),
                              manager.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)))
        }
        let extra = manager.extraLineFragmentRect
        let text = string.string as NSString
        var lines: [PrintedLines.Line] = []
        for (index, fragment) in fragments.enumerated() {
            let bottom = index + 1 < fragments.count ? fragments[index + 1].rect.minY
                : (extra.height > 0 ? extra.minY : fragment.rect.maxY)
            var characters = fragment.characters
            while characters.length > 0, Self.isLineEnd(text.character(at: NSMaxRange(characters) - 1)) {
                characters.length -= 1
            }
            while characters.length > 0, text.character(at: NSMaxRange(characters) - 1) == 0x20 {
                characters.length -= 1
            }
            lines.append(PrintedLines.Line(text: Self.text(of: characters, parts: parts, ranges: ranges),
                                           height: bottom - fragment.rect.minY, baseline: fragment.baseline))
        }
        if extra.height > 0 {
            lines.append(PrintedLines.Line(text: nil, height: extra.height, baseline: lines.last?.baseline ?? 0))
        }
        guard !lines.isEmpty else { return nil }
        self.lines = withExtendedLifetime(storage) { lines }
    }

    /// A formula's place in the string: its placeholder's box, never its
    /// picture (a placeholder reports itself when drawn: `PrintedFormula`).
    /// A bare attachment's bounds are not TextKit 1's: it lays out its
    /// cell's icon, wider than most formulas (`TaskBoxLine`'s stand-in too).
    private final class Picture: NSTextAttachment {
        let box: CGRect

        init(_ box: CGRect) {
            self.box = box
            super.init(data: nil, ofType: nil)
            if box.width > 0, box.height > 0 { image = NSImage(size: box.size) }
        }

        required init?(coder: NSCoder) { nil }

        override func attachmentBounds(for textContainer: NSTextContainer?, proposedLineFragment lineFrag: CGRect,
                                       glyphPosition position: CGPoint, characterIndex charIndex: Int) -> CGRect {
            box
        }
    }

    /// The baseline of the line `glyphs` (a line fragment's), from the
    /// fragment's top: where its first character glyph stands. A formula's
    /// location is its box's bottom, not the baseline (Al Tarikh, a line
    /// that starts with $x^2$: 2.55 pt lower); a line of formulas only
    /// takes the first one's baseline from its box.
    private static func baseline(of glyphs: NSRange, in manager: NSLayoutManager, storage: NSTextStorage) -> CGFloat {
        var first: (y: CGFloat, box: CGRect)?
        for glyph in glyphs.location..<NSMaxRange(glyphs) {
            let y = manager.lineBaseline(atGlyph: glyph)
            let character = manager.characterIndexForGlyph(at: glyph)
            guard let picture = storage.attribute(.attachment, at: character, effectiveRange: nil) as? Picture else {
                return y
            }
            if first == nil { first = (y, picture.box) }
        }
        return first.map { $0.y + $0.box.minY } ?? manager.location(forGlyphAt: glyphs.location).y
    }

    /// A line's own break: a paragraph's end or a hard break (`Text` breaks
    /// there itself; a line `Text` holding one would draw a second line).
    private static func isLineEnd(_ unit: unichar) -> Bool {
        unit == 0x0A || unit == 0x0D || unit == 0x2028 || unit == 0x2029
    }

    /// The `Text` of `characters` (laid out from `parts`, part `k` at
    /// `ranges[k]`): the slices of the text parts it holds and its pictures,
    /// in order. Nil when it holds nothing.
    private static func text(of characters: NSRange, parts: [PrintedLines.Part], ranges: [NSRange]) -> Text? {
        guard characters.length > 0 else { return nil }
        var result: Text?
        func add(_ piece: Text) { result = result.map { $0 + piece } ?? piece }
        for (index, part) in parts.enumerated() {
            let shared = NSIntersectionRange(ranges[index], characters)
            guard shared.length > 0 else { continue }
            switch part {
            case .picture(let image, let descent, _):
                add(Text(Image(nsImage: image)).baselineOffset(-descent))
            case .text(let partText):
                let local = NSRange(location: shared.location - ranges[index].location, length: shared.length)
                if let range = Range(local, in: partText) {
                    add(Text(AttributedString(partText[range])))
                }
            }
        }
        return result
    }
}

extension View {
    /// Printed text or a picture lined up in its printed column `column`
    /// wide as the window lines it up (#68 T6): natural = the view itself,
    /// exactly as before (nothing added: a page without a stamp prints the
    /// same PDF); centred or right = its lines so (`multilineTextAlignment`,
    /// which `PrintedLines` also reads for a paragraph printed line by line)
    /// in a frame of the column's width, the view placed at that side. The
    /// frame adds no height, no colour and no clip.
    @ViewBuilder
    func printedAligned(_ alignment: MarkdownBlock.Alignment, column: CGFloat) -> some View {
        if alignment == .natural {
            self
        } else {
            multilineTextAlignment(alignment.textAlignment)
                .frame(width: column, alignment: Alignment(horizontal: alignment.horizontal, vertical: .center))
        }
    }
}

/// A printed `.text` block (`MarkdownPrintableBlockView`): the pieces
/// `PrintedText` splits it into, top to bottom with no space between them,
/// or — no paragraph hangs — its single `Text`, as before (its lines after a
/// hard break in the window's direction, `PrintedText.naturalLines`). `text` makes a
/// piece's lines for the width they are drawn in (`PrintableMath.text` with the
/// export's palette: formulas fit that width, so a formula in an item fits
/// the item's text, not the column; its `PrintedLines`, in the window's
/// line box). `column`: the block's printed width.
struct PrintedTextBlock<Lines: View>: View {
    let attributed: AttributedString
    let column: CGFloat
    let text: (AttributedString, CGFloat) -> Lines

    var body: some View {
        if let pieces = PrintedText.pieces(of: attributed) {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(pieces.indices, id: \.self) { index in
                    piece(pieces[index])
                }
            }
        } else {
            text(PrintedText.naturalLines(attributed), column)
        }
    }

    @ViewBuilder
    private func piece(_ piece: PrintedText.Piece) -> some View {
        switch piece {
        case .lines(let lines):
            text(lines, column)
        case .hanging(let hanging) where hanging.isRightToLeft:
            // The window's mirror (#83): SwiftUI lays the same split out
            // from the right edge of the column.
            hung(hanging)
                .frame(width: column, alignment: .leading)
                .environment(\.layoutDirection, .rightToLeft)
        case .hanging(let hanging):
            hung(hanging)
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
        case .aligned(let lines, let alignment):
            // As the window lines them up in the column: broken at its
            // width as plain lines are, each centred or at its right edge.
            text(lines, column)
                .printedAligned(alignment, column: column)
        }
    }

    /// A hanging paragraph: its prefix in its column, its text beside it.
    @ViewBuilder
    private func hung(_ hanging: PrintedText.Hanging) -> some View {
        if hanging.prefix.characters.isEmpty {
            // One x for every line: no prefix column (an empty `Text` is
            // shorter than a line and would move the baseline).
            hungText(hanging)
                .padding(.leading, hanging.textIndent)
        } else {
            HStack(alignment: .firstTextBaseline, spacing: 0) {
                // Its own width, never cut: the column only places the text.
                // In the line box of the text it stands beside (`PrintedLines`):
                // in the window it sits on that text's first line, and a task
                // box, a glyph of a borrowed face, never makes that line taller
                // (`TaskBoxLine`); in a box of its own it would.
                PrintedLines(Text(hanging.prefix), box: .of(hanging.text))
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
/// (v1.17; `PrintableTextWithFormulas`), top to bottom with no space
/// between pieces: its runs of text lines as `PrintedTextBlock` (a note
/// hangs, numbers right-aligned, as in a list without formulas), each
/// display formula on a line of its own IN ITS LINE'S COLUMN — from the
/// note's hang (`PrintedText.Formula.indent`) to the column's end, the width
/// the window fits it to and centres it in (on paper there is no ↩:
/// `PrintPreparation.printable`). Until this, print fitted and centred a
/// note's formula on the whole column, under the numbers. `formula` makes
/// the formula's view for the width it is centred in
/// (`PrintableMathBlockView`'s `column`).
struct PrintedFormulaTextBlock<Lines: View, Formula: View>: View {
    let attributed: AttributedString
    let column: CGFloat
    let text: (AttributedString, CGFloat) -> Lines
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
/// never larger (the window's 13 pt and 12 / 8 printed it
/// bigger) — from `indent` to the column's end. Its box is that view's
/// BACKGROUND shape, never a clip around the text, and its code keeps its
/// ideal height (both in `PrintableCodeBlockView`). Its tokens take the
/// window's colours from the quote's printed ink, box `box`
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

/// A table of a quote's or an alert's body in print and PDF (v1.18,
/// `MarkdownRenderer.PrintedQuoteLine.table`): printed as a table block
/// prints (`PrintableTableView`, in its `style`: print's table look, its rules and
/// its cells' links), in the body's column (`column`, the body's printed
/// width) from `indent` (an owning list item's text) on. Its header is not
/// repeated when the quote is cut over a page: a quote is cut where its ink
/// leaves a gap (`PrintedLineCuts`), with no band of its own to repeat, as
/// a quote's code box is.
struct PrintedQuotedTable: View {
    let headers: [String]
    let rows: [[String]]
    let alignments: [TextAlignment]
    let style: TableStyle
    let indent: CGFloat
    let column: CGFloat
    let options: ExportOptions

    var body: some View {
        PrintableTableView(headers: headers, rows: rows, alignments: alignments, style: style, options: options,
                           column: max(0, column - indent))
            .padding(.leading, indent)
    }
}
