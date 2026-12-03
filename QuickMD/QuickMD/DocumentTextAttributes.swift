import AppKit

// MARK: - What a document text view receives

extension AttributeScopes {
    /// What a document text view's string carries: `BlockTextConverter`
    /// converts the renderer's string with `\.documentText` for the text
    /// views and the measurer, and print's measure of its text blocks
    /// (`PrintedText.measured`: a task line measured as tall as it prints).
    /// AppKit's attributes, and the marks the renderer and the parser set
    /// for the text views alone (they draw nothing themselves; SwiftUI
    /// `Text`, print and PDF never draw them).
    ///
    /// Every attribute a text view must receive beyond AppKit's is declared
    /// in this scope, and this scope is declared here and nowhere else: a
    /// key left out never reaches TextKit (`NSAttributedString(_, including:
    /// \.appKit)` drops every key outside the AppKit scope), and a second
    /// declaration does not compile. A new mark adds one line below.
    struct DocumentTextAttributes: AttributeScope {
        let appKit: AttributeScopes.AppKitAttributes
        /// A task item's box (`TaskBoxLine`: its line is as tall as a plain
        /// item's).
        let taskBox: TaskBoxAttribute
        /// A line of space (`MarkdownRenderer.emptyLines`): copied empty.
        let emptyLine: EmptyLineAttribute
        /// What plain copy writes after a break in an item or a definition
        /// (`MarkdownRenderer.markBreaks`): the line's way to its text.
        let copiedLineLead: CopiedLineLeadAttribute
        /// A footnote reference's note number (`tryParseFootnoteRef`; kept
        /// inside an outer link's text, `FootnoteLinks`). RTF and plain
        /// copies leave it out.
        let footnoteNumber: FootnoteNumberAttribute
        /// The note a footnote list line starts (`FootnoteNoteAttribute`,
        /// set by the parser on the note's "N. ").
        let footnoteNote: FootnoteNoteAttribute
        /// The lines of a fenced block in a quote's or an alert's body
        /// (`QuotedCodeAttribute`: the box they stand on, 1.17).
        let quotedCode: QuotedCodeAttribute
        /// A hanging paragraph's text that runs right to left inside its
        /// left-to-right paragraph (`TextDirectionAttribute`, 1.17).
        let textDirection: TextDirectionAttribute
    }

    var documentText: DocumentTextAttributes.Type { DocumentTextAttributes.self }
}

// MARK: - Right-to-left text after a left-to-right marker (1.17)

/// On the TEXT of a hanging paragraph — an item's or a note's after its
/// marker, a later paragraph's, a definition's — whose first strong letter
/// is right to left (`TextDirection.startsRightToLeft`), from there to the
/// paragraph's end: a right-to-left embedding, TextKit's own writing
/// direction attribute (the key IS `NSAttributedString.Key.writingDirection`,
/// so the text view and the measurer lay it out with no step of ours).
///
/// The paragraph stays left to right (`MarkdownRenderer.applyHangingIndent`,
/// `FootnoteHang`): the marker, the hang, the nesting and the left-aligned
/// lines are a left-to-right list's. Inside it the text reads as its own
/// script does — a Hebrew or Arabic sentence's words right to left, its
/// full stop at the LEFT end, an English word inside it in its place — as
/// a right-to-left paragraph drew it before 1.17. Only the attribute: no
/// character is added, so copy, search, the anchors and the plain text do
/// not change. A text that starts with a left-to-right letter gets nothing.
/// AppKit only: print draws the text with a `Text` of its own
/// (`PrintedText.leftToRight`).
enum TextDirectionAttribute: AttributedStringKey {
    typealias Value = [Int]
    static let name = NSAttributedString.Key.writingDirection.rawValue
    /// `NSWritingDirection.rightToLeft` as an embedding (`NSWritingDirectionFormatType`).
    static let rightToLeftEmbedding = [NSWritingDirection.rightToLeft.rawValue
                                       | NSWritingDirectionFormatType.embedding.rawValue]
}

enum TextDirection {
    /// Whether `range` of `text` starts right to left: its FIRST STRONG
    /// letter, in one pass over its characters (no regex, nothing allocated
    /// per character) — a Hebrew, Arabic… letter or a right-to-left mark
    /// before any left-to-right letter or left-to-right mark
    /// (`PrintedText.isStrongRightToLeft`, the bidi classes print reads).
    /// Neutral, skipped: digits, punctuation, spaces, symbols and an emoji
    /// (not letters), a footnote reference's superscript number, a
    /// picture's object character, and two kinds of runs whole — a code span
    /// (its chip: the background colour only code spans carry) and a formula
    /// (its LaTeX source, which the view draws as a picture). A link's text
    /// and emphasis are text like any other: their letters decide (the
    /// Markdown markers are gone by now; one left standing, a `*`, is
    /// punctuation).
    ///
    /// Every item of every list pays for this scan, so it is built on what
    /// is cheap in an `AttributedString` (measured per item, 2026-12-04): a
    /// text with no right-to-left letter at all — nearly every item of a
    /// left-to-right document — is answered by one pass over a plain copy of
    /// its characters (a `String`: its scalars cost a few instructions each,
    /// an attributed string's several hundred); only a text with one reads
    /// the runs, on `text` itself (a slice's runs cost several times the
    /// whole string's), and stops at the first strong letter.
    static func startsRightToLeft(_ text: AttributedString, in range: Range<AttributedString.Index>) -> Bool {
        guard String(text.characters[range]).unicodeScalars.contains(where: PrintedText.isStrongRightToLeft) else {
            return false
        }
        let scalars = text.unicodeScalars
        for run in text.runs {
            guard run.range.upperBound > range.lowerBound else { continue }
            guard run.range.lowerBound < range.upperBound else { break }
            if run[AttributeScopes.AppKitAttributes.BackgroundColorAttribute.self] != nil
                || run[InlineFormulaAttribute.self] != nil || run[DisplayMathAttribute.self] != nil { continue }
            var index = max(run.range.lowerBound, range.lowerBound)
            let end = min(run.range.upperBound, range.upperBound)
            while index < end {
                let scalar = scalars[index]
                if PrintedText.isStrongRightToLeft(scalar) { return true }
                if scalar.value == 0x200E || PrintedText.isLeftToRightLetter(scalar) { return false }
                index = scalars.index(after: index)
            }
        }
        return false
    }

    /// `range` of `text` made a right-to-left embedding when it starts right
    /// to left (`TextDirectionAttribute`); otherwise untouched.
    static func embedRightToLeft(_ text: inout AttributedString, _ range: Range<AttributedString.Index>) {
        guard !range.isEmpty, startsRightToLeft(text, in: range) else { return }
        text[range][TextDirectionAttribute.self] = TextDirectionAttribute.rightToLeftEmbedding
    }
}

// MARK: - The box of a fenced block inside a quote or an alert (1.17)

/// On every character of a fenced block's lines in a quote's or an alert's
/// body (`MarkdownRenderer.quotedCode`), their newlines included: the box
/// they stand on. One box object per block, so two blocks one after the
/// other are two runs.
enum QuotedCodeAttribute: AttributedStringKey {
    typealias Value = QuotedCodeBox
    static let name = "qmdQuotedCode"
}

extension NSAttributedString.Key {
    /// `QuotedCodeAttribute` in a text view's string.
    static let quotedCode = NSAttributedString.Key(QuotedCodeAttribute.name)
}

/// How a quoted fenced block's box looks and where it stands, all at the
/// string's zoom (`BlockLayout.QuotedCode`). The box is drawn, never laid
/// out (`DocumentSelectionLayoutManager.drawQuotedCodeBoxes`); what it needs
/// of the layout is in the string: the horizontal padding as the lines'
/// paragraph indents, the vertical padding added by the ONE line rule
/// (`TaskBoxLine`, through `padding(in:line:)`) to the box's first and last
/// line fragments — so the view, its measuring stack and the measurer lay
/// it out alike, also where the box opens or closes the text (where TextKit
/// drops paragraph spacing).
final class QuotedCodeBox: NSObject, @unchecked Sendable {
    /// The box's fill (`theme.codeBackgroundColor`): resolved where it is
    /// drawn, under the view's appearance.
    let fill: NSColor
    /// Where the box starts: 0 at the body's margin, the item's text x for a
    /// block a list item of the body owns.
    let leading: CGFloat
    let verticalPadding: CGFloat
    let cornerRadius: CGFloat
    /// The fence's info string: the converter paints the code block's token
    /// colours by it (`BlockTextConverter.paintingQuotedCode`).
    let language: String

    init(fill: NSColor, leading: CGFloat, verticalPadding: CGFloat, cornerRadius: CGFloat, language: String) {
        self.fill = fill
        self.leading = leading
        self.verticalPadding = verticalPadding
        self.cornerRadius = cornerRadius
        self.language = language
    }

    /// What the line fragment of `line` (characters of `storage`) adds for a
    /// box: its top padding when it is the box's first line, its bottom
    /// padding when it is its last (both for a one-line box); nil for a
    /// line of no box, or one inside it. A line that starts with a boxed
    /// character is a line of that box (its lines are paragraphs of their
    /// own); it opens the box when the character before it is not the
    /// box's, and closes it when the character after it is not (the row's
    /// separator after the block's last line has no box). Three attribute
    /// lookups at most, so the cost per line does not grow with the box.
    static func padding(in storage: NSAttributedString, line: NSRange) -> (top: CGFloat, bottom: CGFloat)? {
        guard line.length > 0, line.location < storage.length,
              let box = storage.attribute(.quotedCode, at: line.location, effectiveRange: nil) as? QuotedCodeBox
        else { return nil }
        func isBox(_ index: Int) -> Bool {
            index >= 0 && index < storage.length
                && (storage.attribute(.quotedCode, at: index, effectiveRange: nil) as? QuotedCodeBox) === box
        }
        let top = isBox(line.location - 1) ? 0 : box.verticalPadding
        let bottom = isBox(NSMaxRange(line)) ? 0 : box.verticalPadding
        return top == 0 && bottom == 0 ? nil : (top, bottom)
    }
}
