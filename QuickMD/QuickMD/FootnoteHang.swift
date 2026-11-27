import AppKit

/// The footnote list's hang (v1.17, D46; board B1): every line of a note —
/// a wrapped line, a later paragraph, a list or code line inside it (drawn
/// as plain lines), the line its back link ends — starts at the note's TEXT
/// edge, as an ordered list item hangs (GitHub: the notes are an `<ol>`).
/// The numbers sit right-aligned in a hang as wide as the WIDEST drawn "N. "
/// of the list, so 9 and 10 share one text edge
/// (`MarkdownRenderer.orderedMarkers`' rule for ordered lists).
///
/// The paragraph style of the list's lines is the only thing set: the
/// characters do not change (search, selection, copy, Source Edit, the
/// landing aims and the mark read the same string), and the text view and
/// the measurer lay out the same string, so measured == drawn. Print / PDF
/// draw SwiftUI `Text`, which ignores the style, and measure without it
/// (`PrintRhythm.row` strips it): print does not hang the notes yet (it
/// will through fix/print-lists' `PrintedText`). AppKit scope only, the
/// documented NSParagraphStyle exception to the dual-scope rule.
enum FootnoteHang {

    /// How wide `prefix` ("N. ", as the list draws it) is: its AppKit
    /// attributes, so the theme's font at the list's size and the zoom.
    static func width(of prefix: AttributedString) -> CGFloat {
        ((try? NSAttributedString(prefix, including: \.appKit)) ?? NSAttributedString()).size().width
    }

    /// Hangs `note` — its "N. " (`prefixWidth` wide), its text, its later
    /// paragraphs, its back link and the newline that ends it — at `hang`:
    /// the first paragraph starts `hang - prefixWidth` in (the number
    /// right-aligned), every other line of the note at `hang`.
    ///
    /// The hang is what a line's own indents STAND ON: they are added to,
    /// never replaced, so a line that hangs by itself (a list item's marker
    /// hang or a code line's indent, if notes ever draw them as such; today
    /// they are plain lines) keeps its shape at the note's text edge. Only
    /// the two head indents change; a style a line already has (a centred
    /// display formula's) keeps everything else and is copied, never changed
    /// in place.
    static func apply(to note: inout AttributedString, prefixWidth: CGFloat, hang: CGFloat) {
        let characters = note.characters
        let laterStart = characters.firstIndex(of: "\n").map { characters.index(after: $0) } ?? note.endIndex
        addIndents(in: note.startIndex..<laterStart, of: &note, firstLine: max(0, hang - prefixWidth), head: hang)
        if laterStart < note.endIndex {
            addIndents(in: laterStart..<note.endIndex, of: &note, firstLine: hang, head: hang)
        }
    }

    private static func addIndents(in range: Range<AttributedString.Index>, of note: inout AttributedString,
                                   firstLine: CGFloat, head: CGFloat) {
        typealias Key = AttributeScopes.AppKitAttributes.ParagraphStyleAttribute
        let runs = note[range].runs[Key.self].map { ($0.0, $0.1) }
        for (existing, part) in runs {
            let style = (existing?.mutableCopy() as? NSMutableParagraphStyle) ?? NSMutableParagraphStyle()
            style.firstLineHeadIndent += firstLine
            style.headIndent += head
            note[part][Key.self] = style
        }
    }
}
