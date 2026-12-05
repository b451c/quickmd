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
/// draw SwiftUI `Text`, which ignores the style; they hang the notes through
/// `PrintedText`, which reads both numbers from this style and finds the
/// number by its count (`HangingPrefixLengthAttribute`, set here for the "N. "), and
/// measure them with it (`PrintedText.measured`): never a second hang
/// computed. AppKit scope only, the documented NSParagraphStyle exception to
/// the dual-scope rule.
enum FootnoteHang {

    /// How wide `prefix` ("N. ", as the list draws it) is: its AppKit
    /// attributes, so the theme's font at the list's size and the zoom.
    static func width(of prefix: AttributedString) -> CGFloat {
        ((try? NSAttributedString(prefix, including: \.appKit)) ?? NSAttributedString()).size().width
    }

    /// Hangs `note` — its "N. " (`prefixWidth` wide), its text, its later
    /// paragraphs, its back link and the newline that ends it — at `hang`:
    /// the first paragraph starts `hang - prefixWidth` in (the number
    /// right-aligned), every other line of the note at `hang`. Its first
    /// `prefixLength` characters (the "N. ") are the first line's prefix, a
    /// count on the first paragraph (`HangingPrefixLengthAttribute`), so print draws them in the number
    /// column and the note's text at `hang`: `firstLineHeadIndent` +
    /// `prefixWidth` = `headIndent`, print's invariant, holds by
    /// construction. The note's later lines (equal indents, no mark) print
    /// at `hang` by `PrintedText`'s own rule.
    ///
    /// The hang is what a line's own indents STAND ON: they are added to,
    /// never replaced, so a line that hangs by itself (a list item's marker
    /// hang or a code line's indent, if notes ever draw them as such; today
    /// they are plain lines) keeps its shape at the note's text edge. Only
    /// the two head indents and the direction change; a style a line already
    /// has (a display formula's) keeps everything else and is copied, never
    /// changed in place.
    ///
    /// Every line of a note runs LEFT TO RIGHT, as a list item does
    /// (`MarkdownRenderer.applyHangingIndent`, 1.17): with the natural
    /// direction a note that started in Hebrew or Arabic took right to left
    /// from its first letter, and put its number at the line's RIGHT end and
    /// its text off the right side, while the items of the same document
    /// hang from the left. Now, in every script, the number stays in its
    /// column, the text and every later line at the hang, the ↩ at the end
    /// of the last line; a right-to-left run inside a line still reads right
    /// to left. A line with no strong letter — a display formula, a code
    /// line of ASCII — ran left to right before as well. Print reads the
    /// direction from this style (`PrintedText.runsRightToLeft`) and hangs
    /// the note as it hangs an item.
    ///
    /// Each paragraph's TEXT reads in its own direction, as an item's does
    /// (`TextDirectionAttribute`): the first from after the number, every
    /// later one whole, a right-to-left embedding when its first strong
    /// letter is right to left (each line after a hard break by its own,
    /// `TextDirection.embedRightToLeft`). The ↩ is part of the last paragraph's text:
    /// it ends the note where its reading ends.
    static func apply(to note: inout AttributedString, prefixLength: Int = 0, prefixWidth: CGFloat, hang: CGFloat) {
        let characters = note.characters
        let laterStart = characters.firstIndex(of: "\n").map { characters.index(after: $0) } ?? note.endIndex
        // The paragraphs' texts, read before anything is written.
        var texts: [Range<AttributedString.Index>] = []
        var start = characters.index(note.startIndex, offsetBy: prefixLength, limitedBy: note.endIndex)
            ?? note.endIndex
        while start < note.endIndex {
            let end = characters[start...].firstIndex(of: "\n") ?? note.endIndex
            texts.append(start..<end)
            start = end < note.endIndex ? characters.index(after: end) : end
        }
        // The count on the first paragraph, the range its style covers (set
        // below): it adds no run boundary.
        if prefixLength > 0,
           note.characters.index(note.startIndex, offsetBy: prefixLength, limitedBy: note.endIndex) != nil {
            note[note.startIndex..<laterStart][HangingPrefixLengthAttribute.self] = prefixLength
        }
        // Every part is read before anything is written: the characters
        // never change, so the ranges stay the note's.
        let appKit = try? NSAttributedString(note, including: \.appKit)
        var parts = styleParts(of: note, appKit: appKit, in: note.startIndex..<laterStart)
            .map { (range: $0.range, existing: $0.style, firstLine: max(0, hang - prefixWidth)) }
        if laterStart < note.endIndex {
            parts += styleParts(of: note, appKit: appKit, in: laterStart..<note.endIndex)
                .map { (range: $0.range, existing: $0.style, firstLine: hang) }
        }
        for part in parts {
            let style = (part.existing?.mutableCopy() as? NSMutableParagraphStyle) ?? NSMutableParagraphStyle()
            style.firstLineHeadIndent += part.firstLine
            style.headIndent += hang
            style.baseWritingDirection = .leftToRight
            guard let container = try? AttributeContainer([.paragraphStyle: style], including: \.appKit) else {
                continue
            }
            note[part.range].mergeAttributes(container, mergePolicy: .keepNew)
        }
        for text in texts { TextDirection.embedRightToLeft(&note, text) }
    }

    /// The paragraph styles `range` of `note` already has, one part per
    /// style (nil: none), read from the note's AppKit string (`appKit`).
    ///
    /// Read and written (`apply`) through AppKit's dictionary, never
    /// AttributedString's typed `ParagraphStyleAttribute` key: every typed
    /// use of that key warns that NSParagraphStyle is not Sendable (an error
    /// in the Swift 6 language mode); the dictionary carries the same style
    /// without it.
    private static func styleParts(of note: AttributedString, appKit: NSAttributedString?,
                                   in range: Range<AttributedString.Index>)
        -> [(range: Range<AttributedString.Index>, style: NSParagraphStyle?)] {
        guard let appKit else { return [(range, nil)] }
        var parts: [(range: Range<AttributedString.Index>, style: NSParagraphStyle?)] = []
        var complete = true
        appKit.enumerateAttribute(.paragraphStyle, in: NSRange(range, in: note)) { value, found, stop in
            guard let part = Range(found, in: note) else {
                complete = false
                stop.pointee = true
                return
            }
            parts.append((part, value as? NSParagraphStyle))
        }
        return complete && !parts.isEmpty ? parts : [(range, nil)]
    }
}
