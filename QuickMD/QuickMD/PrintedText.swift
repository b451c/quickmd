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
        /// before (their newlines inside), every line after a hard break in
        /// the window's direction (`naturalLines`).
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
            pieces.append(.lines(naturalLines(lines(attributed, range))))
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
    private static func leftToRight(_ text: AttributedString, style: NSParagraphStyle) -> AttributedString {
        guard style.baseWritingDirection == .leftToRight, !text.characters.isEmpty else { return text }
        // With no right-to-left character there is nothing to embed and the
        // `Text` reads left to right: every item of a left-to-right document
        // is answered by one pass over a plain copy of its characters.
        let plain = String(text.characters)
        guard plain.unicodeScalars.contains(where: isStrongRightToLeft) else { return text }
        // Parts in different directions need an embedding and a hard break.
        let embedded = text.runs.contains { $0[TextDirectionAttribute.self] != nil }
        let whole = text.startIndex..<text.endIndex
        let parts = embedded && plain.contains(MarkdownRenderer.lineBreak)
            ? TextDirection.hardBreakParts(of: text, in: whole, plain: plain) : [whole]
        // An empty part (two breaks in a row) has no direction: the one before it.
        var previous = false
        let directions = zip(parts, Self.embeddedParts(text, parts)).map { part, embedded in
            if !part.isEmpty { previous = embedded }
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
    /// items and notes (`leftToRight`) and paragraphs of the natural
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
    /// `TextDirection.hardBreakParts` does (rev-r3 on a4e1ea0).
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
    /// (a slice's runs per part cost the text's again and again, rev-r2).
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
                if runs[index][TextDirectionAttribute.self] != nil { return true }
                runs.formIndex(after: &index)
            }
            return false
        }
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
    /// when it has none. Reads the scalars of `text` itself, run by run.
    static func firstStrongIsRightToLeft(_ text: AttributedSubstring,
                                         skipping: (AttributedString.Runs.Run) -> Bool) -> Bool? {
        var scan = FirstStrongScan()
        for run in text.runs where !skipping(run) {
            for scalar in text[run.range].unicodeScalars {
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
        typealias FontKey = AttributeScopes.SwiftUIAttributes.FontAttribute
        var counts: [Font: Int] = [:]
        var best: (font: Font, run: Range<AttributedString.Index>, count: Int)?
        for run in attributed.runs {
            guard let font = run[FontKey.self] else { continue }
            let count = (counts[font] ?? 0) + attributed.unicodeScalars[run.range].count
            counts[font] = count
            if count > best?.count ?? 0 { best = (font, run.range, count) }
        }
        guard let best,
              let appKit = (try? NSAttributedString(AttributedString(attributed[best.run]), including: \.appKit))?
                .attribute(.font, at: 0, effectiveRange: nil) as? NSFont else { return .none }
        var text = String.UnicodeScalarView()
        var room = scanLimit
        for run in attributed.runs where room > 0 && run[FontKey.self] == best.font {
            let scalars = attributed.unicodeScalars[run.range].prefix(room)
            text.append(contentsOf: scalars)
            room -= scalars.count
        }
        return of(appKit: appKit, swiftUI: best.font, text: String(text))
    }

    /// The box of `text` set in `appKit` in the window and drawn in `swiftUI`
    /// on paper (no `text`: the font's own box). SwiftUI's box is MEASURED (a
    /// hosting view's layout: it is no published function of the font's
    /// metrics — Helvetica's is round(ascender) + round(descender), the
    /// system font's at 11 and 16 pt a point more, a symbol font's neither),
    /// so it is read on the main thread, where print lays its views out;
    /// anywhere else: `none`. Once per font, size and window line.
    static func of(appKit: NSFont, swiftUI: Font, text: String = "") -> PrintedLineBox {
        guard Thread.isMainThread else { return .none }
        let line = windowLine(text, font: appKit)
        let key = Key(name: appKit.fontName, size: appKit.pointSize, swiftUI: swiftUI, line: line)
        cacheLock.lock()
        if let known = cache[key] {
            cacheLock.unlock()
            return known
        }
        cacheLock.unlock()
        let made = PrintedLineBox(textKit: textKitLine(appKit, line: line),
                                  swiftUI: MainActor.assumeIsolated { swiftUILine(swiftUI) })
        cacheLock.lock()
        if cache.count >= 256 { cache.removeAll() }
        cache[key] = made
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
    private static var cache: [Key: PrintedLineBox] = [:]

    /// How many characters of a text `of` reads to find what the window
    /// borrows for it: a paragraph's worth decides, a long one costs no more.
    static let scanLimit = 2048

    /// The line the window's lines of `text` set in `font` are like, for
    /// `textKitLine`: a space — a glyph of the font's own, whatever its
    /// script — when `font` has glyphs for most of `text`; else a character
    /// of the face the window borrows for most of it, after that space when
    /// the font draws anything of the text itself (a letter, a space between
    /// borrowed words), alone when it draws nothing (a thematic break's
    /// dashes in a face without box drawing: the window's line is the
    /// lending face's alone, at 14 pt 16.4 pt for the system font against
    /// its own 17). TextKit sets a character `font` has no glyph for in a
    /// face of the system's choice and makes the line as tall as the tallest
    /// face on it; SwiftUI keeps the line of the font it was given, whatever
    /// it borrows (measured 2026-12-05: Latin text in Al Tarikh 17 pt in the
    /// window, 14 on paper; Chinese in Helvetica 20 and 14; Arabic in Geeza
    /// Pro, its own script, 19.9 and 18 — no borrowing, Geeza Pro's own box,
    /// which an "H", a glyph it lacks, would not give). Only when the
    /// borrowed characters outnumber the font's own is every line taken to
    /// hold one; one emoji in a paragraph would otherwise open all its
    /// lines. Spaces, controls and format characters (a word joiner, a
    /// direction mark) count for neither. Of the borrowed faces, the one
    /// most characters are lent by, the first such character standing for
    /// it; the first face on a tie.
    static func windowLine(_ text: String, font: NSFont) -> String {
        let units = Array(text.utf16)
        guard !units.isEmpty else { return " " }
        var glyphs = [CGGlyph](repeating: 0, count: units.count)
        _ = CTFontGetGlyphsForCharacters(font as CTFont, units, &glyphs, units.count)
        var own = 0
        var ownSpace = false
        var borrowed: [Unicode.Scalar: Int] = [:]
        var order: [Unicode.Scalar] = []
        var offset = 0
        for scalar in text.unicodeScalars {
            defer { offset += scalar.utf16.count }
            switch scalar.properties.generalCategory {
            case .spaceSeparator:
                ownSpace = ownSpace || glyphs[offset] != 0
                continue
            case .control, .format, .surrogate, .unassigned, .lineSeparator, .paragraphSeparator:
                continue
            default:
                break
            }
            if glyphs[offset] != 0 {
                own += 1
            } else {
                if borrowed[scalar] == nil { order.append(scalar) }
                borrowed[scalar, default: 0] += 1
            }
        }
        guard borrowed.values.reduce(0, +) > own else { return " " }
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
struct PrintedLines: View {
    let text: Text
    let box: PrintedLineBox

    /// Not tied to the main actor (a view's members are, by the SDK's
    /// `View`): `PrintableMath.text` and `PrintedCode.codeText` make these
    /// outside a body.
    nonisolated init(_ text: Text, box: PrintedLineBox) {
        self.text = text
        self.box = box
    }

    /// `attributed` as `Text`, in the box of its own font.
    nonisolated init(_ attributed: AttributedString) {
        self.init(Text(attributed), box: .of(attributed))
    }

    /// A blank line of `fonts`' body face at `size`: a quote's or an
    /// alert's paragraph break on paper.
    static func blank(size: CGFloat, fonts: DocumentFonts) -> PrintedLines {
        let font = fonts.swiftUI(size: size)
        return PrintedLines(Text(" ").font(font), box: .of(appKit: fonts.appKit(size: size), swiftUI: font))
    }

    var body: some View {
        if box == .none {
            text
        } else {
            text
                .lineSpacing(box.spacing)
                .padding(.top, box.above)
                .padding(.bottom, box.below)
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
        case .hanging(let hanging) where hanging.prefix.characters.isEmpty:
            // One x for every line: no prefix column (an empty `Text` is
            // shorter than a line and would move the baseline).
            hungText(hanging)
                .padding(.leading, hanging.textIndent)
        case .hanging(let hanging):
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
