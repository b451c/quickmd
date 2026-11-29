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
    }

    var documentText: DocumentTextAttributes.Type { DocumentTextAttributes.self }
}
