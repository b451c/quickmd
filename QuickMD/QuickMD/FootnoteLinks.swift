import AppKit
import SwiftUI

// MARK: - Footnote links (v1.17 T2d)
//
// A footnote reference is a link to its note, and every note in the list
// ends with a link back to the reference — both are in-document links
// (`#fn:N`, `#fnref:N`), so a click goes the ONE way every link goes:
// `handleLinkActivation` → `followAnchor`. Numbers, not labels: the views
// that draw quotes, alerts, headings and table cells know only the number
// (`ReferenceLinks` writes `[^\u{E000}N]` there), and the number is what
// every drawn reference and every listed note share.
//
// Which `[^x]` is a reference is never decided here: a reference is a run
// the renderer drew (`tryParseFootnoteRef`) with the note's link on its
// superscript digits — this file only reads that output.

/// Where a footnote link lands inside its block: the footnote list is ONE
/// text block, so a jump to its top would land on the rule, not on note 7;
/// the list aims at the line once the block's view is laid out
/// (`PendingMatchAim`, `VirtualBlockList.Coordinator.footnoteLine`).
enum FootnoteAim: Equatable, Sendable {
    /// Note `n` in the footnote list: its first line at the top of the
    /// content area, as a heading lands (the reader reads on from there).
    case note(Int)
    /// The first reference to note `n` the document draws, in reading
    /// order: brought to the middle as search brings a match — the
    /// sentence the reader left comes back with what stands before it.
    case reference(Int)
}

enum FootnoteLinks {

    // MARK: Links

    /// The link a reference to note `number` carries (`tryParseFootnoteRef`).
    static func noteURL(_ number: Int) -> URL { URL(string: "#\(notePrefix)\(number)")! }

    /// The link note `number`'s back link carries.
    static func backURL(_ number: Int) -> URL { URL(string: "#\(backPrefix)\(number)")! }

    /// `fn:3` / `fnref:3`: a `:` no heading id has (`HeadingAnchors.slug`
    /// keeps letters, digits, `_` and `-` only), so a heading never takes a
    /// footnote's link and `followAnchor` tries footnotes first.
    private static let notePrefix = "fn:"
    private static let backPrefix = "fnref:"

    /// Where an in-document fragment goes if it is a footnote link; nil for
    /// every other fragment (a heading's, `#top`).
    static func aim(forFragment fragment: String) -> FootnoteAim? {
        func number(after prefix: String) -> Int? {
            guard fragment.hasPrefix(prefix) else { return nil }
            let digits = fragment.utf8.dropFirst(prefix.utf8.count)
            guard !digits.isEmpty, digits.count <= 9,
                  digits.allSatisfy({ $0 >= UInt8(ascii: "0") && $0 <= UInt8(ascii: "9") }),
                  let value = Int(String(decoding: digits, as: UTF8.self)), value > 0 else { return nil }
            return value
        }
        if let note = number(after: notePrefix) { return .note(note) }
        if let note = number(after: backPrefix) { return .reference(note) }
        return nil
    }

    /// The aim of a `.link` value (a URL or a string), nil for any other link.
    static func aim(ofLink value: Any?) -> FootnoteAim? {
        guard let url = HTMLBlockSyntax.url(fromLink: value),
              let fragment = HeadingAnchors.inDocumentFragment(of: url) else { return nil }
        return aim(forFragment: fragment)
    }

    // MARK: The reference

    /// A reference's number as drawn: superscript digits (`¹²`).
    static func superscript(_ number: Int) -> String {
        String(String(number).unicodeScalars.map { superscriptDigit($0) })
    }

    private static func superscriptDigit(_ digit: Unicode.Scalar) -> Character {
        switch digit {
        case "1": return "\u{00B9}"
        case "2": return "\u{00B2}"
        case "3": return "\u{00B3}"
        case "0", "4", "5", "6", "7", "8", "9":
            return Character(Unicode.Scalar(0x2070 + (digit.value - 0x30))!)
        default: return Character(digit)
        }
    }

    /// Whether `characters` under a link to note `number` are a reference
    /// the renderer drew — superscript digits only (two references in a row
    /// share one run), never a hand-written `[see](#fn:3)`.
    private static func isDrawnReference<S: StringProtocol>(link: Any?, characters: S, to number: Int) -> Bool {
        guard aim(ofLink: link) == .note(number), !characters.isEmpty else { return false }
        return characters.unicodeScalars.allSatisfy { superscriptScalars.contains($0) }
    }

    private static let superscriptScalars: Set<Unicode.Scalar> =
        Set("\u{2070}\u{00B9}\u{00B2}\u{00B3}\u{2074}\u{2075}\u{2076}\u{2077}\u{2078}\u{2079}".unicodeScalars)

    // MARK: The back link

    /// What a back link shows: a no-break space, so the arrow never starts
    /// a line of its own, and ↩ (U+21A9, as GitHub's), both the link.
    static let backLinkText = "\u{00A0}\u{21A9}"

    /// Note `number`'s back link, at the end of its last line: the note's
    /// size, the link colour (the note's own text is in the secondary
    /// colour), no underline — one per note, to the first reference
    /// (`FootnoteAim.reference`); a reader who came from a later one goes
    /// back with Go ▸ Back.
    static func backLink(to number: Int, fontSize: CGFloat, theme: MarkdownTheme) -> AttributedString {
        var link = AttributedString(backLinkText)
        link.setDualFont(size: fontSize, fonts: theme.fonts)
        link.setDualForeground(theme.linkColor)
        link.link = backURL(number)
        return link
    }

    private static func isBackLink<S: StringProtocol>(link: Any?, characters: S) -> Bool {
        guard case .reference = aim(ofLink: link) else { return false }
        return characters == backLinkText
    }

    /// `text` without its back links: print and PDF have nothing to click,
    /// so a ↩ there would be a dead glyph (`PrintPreparation.prepare`).
    static func removingBackLinks(_ text: AttributedString) -> AttributedString {
        var result = AttributedString()
        var removed = false
        for (link, range) in text.runs[\.link] {
            let slice = text[range]
            if isBackLink(link: link, characters: String(slice.characters)) {
                removed = true
            } else {
                result.append(AttributedString(slice))
            }
        }
        return removed ? result : text
    }

    /// The same for a copy (`DocumentCopyBuilder`): the arrow is the view's
    /// way back, not text of the note — a copied note reads as before.
    static func removeBackLinks(from text: NSMutableAttributedString) {
        var ranges: [NSRange] = []
        let string = text.string as NSString
        text.enumerateAttribute(.link, in: NSRange(location: 0, length: text.length)) { value, range, _ in
            if isBackLink(link: value, characters: string.substring(with: range)) { ranges.append(range) }
        }
        for range in ranges.reversed() { text.deleteCharacters(in: range) }
    }

}
