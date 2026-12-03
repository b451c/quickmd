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
        /// A heading of a quote's or an alert's body (1.17,
        /// `QuotedHeadingAttribute`): its place among the body's headings.
        let quotedHeading: QuotedHeadingAttribute
    }

    var documentText: DocumentTextAttributes.Type { DocumentTextAttributes.self }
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
    /// `QuotedHeadingAttribute` in a text view's string.
    static let quotedHeading = NSAttributedString.Key(QuotedHeadingAttribute.name)
}

/// On the characters of a heading in a quote's or an alert's body (1.17,
/// `MarkdownRenderer.quotedBodyRows`): its place among the body's headings,
/// from 0 — where a link or a Contents click to it lands in the quote's row
/// (`QuotedHeadings`, `FootnoteAim.heading`). Draws and lays out nothing.
enum QuotedHeadingAttribute: AttributedStringKey {
    typealias Value = Int
    static let name = "qmdQuotedHeading"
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
