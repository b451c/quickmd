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

    /// Where the content top goes for this aim in the row at `rowRect`
    /// (its block below `spacingAbove`), the content area `visibleHeight`
    /// tall. `line`: the target line's rect in the list's coordinates when
    /// the block's view is on display, nil when it is not — the block is
    /// gone to first and the aim taken when it lands (`needsAim`). For a
    /// note that is the share of the block's text before it
    /// (`noteShare`), so the second move is a short one.
    func contentTop(rowRect: NSRect, spacingAbove: CGFloat, visibleHeight: CGFloat,
                    line: NSRect?, noteShare: CGFloat? = nil) -> (target: CGFloat, needsAim: Bool) {
        switch self {
        case .note:
            if let line { return (line.minY, false) }
            let block = RowGeometry.contentRect(rowRect: rowRect, spacingAbove: spacingAbove)
            return (block.minY + min(max(noteShare ?? 0, 0), 1) * block.height, true)
        case .reference:
            // The search rule (`RowGeometry.searchTarget`): a block that
            // fits is centred whole, a taller one centres the reference.
            let search = RowGeometry.searchTarget(rowRect: rowRect, spacingAbove: spacingAbove,
                                                  visibleHeight: visibleHeight, matchMidY: line?.midY)
                ?? (RowGeometry.centerTarget(rowRect: rowRect, spacingAbove: spacingAbove,
                                             visibleHeight: visibleHeight), false)
            return (search.target, search.needsMatch)
        }
    }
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

    /// The first reference to note `number` in a block's laid-out string.
    static func referenceRange(to number: Int, in text: NSAttributedString) -> NSRange? {
        var found: NSRange?
        let string = text.string as NSString
        text.enumerateAttribute(.link, in: NSRange(location: 0, length: text.length)) { value, range, stop in
            if isDrawnReference(link: value, characters: string.substring(with: range), to: number) {
                found = range
                stop.pointee = true
            }
        }
        return found
    }

    /// Whether a rendered string draws a reference to note `number`.
    static func drawsReference(to number: Int, in text: AttributedString) -> Bool {
        text.runs[\.link].contains { link, range in
            link != nil && isDrawnReference(link: link, characters: String(text[range].characters), to: number)
        }
    }

    /// The row of the first block, in reading order, that draws a reference
    /// to note `number` — where its back link returns. Asked of what each
    /// block's view draws: a paragraph's string, a heading's, quote's or
    /// alert's body and a grid table's cells rendered as their views render
    /// them, for the blocks whose source holds a `[^` at all (nothing else
    /// can draw one). The footnote list is the last block: a note cited only
    /// by another note returns into the list. Nil when nothing draws one —
    /// a note cited only by an unlisted definition, or by a reference that
    /// sits in an outer link's text (that link wins, as for an autolink).
    static func firstReferenceRow(to number: Int, in blocks: [MarkdownBlock],
                                  renderer: MarkdownRenderer) -> Int? {
        blocks.firstIndex { block in
            switch block.content {
            case .text(let text):
                return drawsReference(to: number, in: text)
            case .heading(let level, let title, _):
                return title.contains("[^") && drawsReference(to: number, in: renderer.renderHeader(title, level: level))
            case .blockquote(let content, _), .alert(_, let content):
                return content.contains("[^") && drawsReference(to: number, in: renderer.renderQuotedBody(content))
            case .table(let headers, let rows, _, let style):
                // A front-matter value is never inlined with the notes.
                guard style == .grid else { return false }
                return (headers + rows.joined()).contains { cell in
                    cell.contains("[^") && drawsReference(to: number, in: renderer.renderInline(cell))
                }
            case .codeBlock, .image, .imageRow, .mathBlock, .mermaidDiagram, .svgImage:
                return false
            }
        }
    }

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

    // MARK: The note

    /// Where note `number` starts (its "N. ") in the footnote list's string:
    /// the line after the rule for note 1, else the line after the one that
    /// ends with note N−1's back link — every listed note ends with one, so
    /// the back links delimit the notes in the string the view laid out,
    /// whatever its formulas became there. Nil when the list has no note
    /// `number`.
    static func noteStart(_ number: Int, in text: NSAttributedString) -> Int? {
        guard number > 0 else { return nil }
        let string = text.string as NSString
        var backLinks: [Int: NSRange] = [:]
        text.enumerateAttribute(.link, in: NSRange(location: 0, length: text.length)) { value, range, stop in
            guard case .reference(let note)? = aim(ofLink: value), note == number || note == number - 1,
                  string.substring(with: range) == backLinkText else { return }
            backLinks[note] = backLinks[note] ?? range
            if backLinks[number] != nil, number == 1 || backLinks[number - 1] != nil { stop.pointee = true }
        }
        guard let own = backLinks[number] else { return nil }
        let previousEnd: NSRange
        if number == 1 {
            previousEnd = NSRange(location: 0, length: 0)   // the rule's line
        } else {
            guard let previous = backLinks[number - 1] else { return nil }
            previousEnd = previous
        }
        let start = NSMaxRange(string.paragraphRange(for: previousEnd))
        return start <= own.location ? start : nil
    }

    /// The share of the footnote list's text before note `number`: where
    /// the list is gone to before its view can say where the note's line
    /// is (`FootnoteAim.contentTop`). Nil when there is no such note.
    static func noteShare(_ number: Int, in text: AttributedString) -> CGFloat? {
        guard let converted = try? NSAttributedString(text, including: \.appKit), converted.length > 0,
              let start = noteStart(number, in: converted) else { return nil }
        return CGFloat(start) / CGFloat(converted.length)
    }

    /// Whether the footnote list `text` lists note `number`.
    static func listsNote(_ number: Int, in text: AttributedString) -> Bool {
        text.runs[\.link].contains { link, range in
            aim(ofLink: link) == .reference(number) && isBackLink(link: link, characters: String(text[range].characters))
        }
    }

    // MARK: Following one

    /// Where an in-document fragment lands if it is a footnote link: the
    /// row and the aim inside it, or nil — not a footnote link, or nothing
    /// to land on (no such note; no drawn reference), so the fragment goes
    /// on to the headings as any other.
    static func landing(forFragment fragment: String, in blocks: [MarkdownBlock],
                        renderer: MarkdownRenderer) -> (row: Int, aim: FootnoteAim)? {
        guard let aim = aim(forFragment: fragment) else { return nil }
        switch aim {
        case .note(let number):
            guard let row = blocks.lastIndex(where: \.isFootnoteList),
                  case .text(let list) = blocks[row].content, listsNote(number, in: list) else { return nil }
            return (row, aim)
        case .reference(let number):
            return firstReferenceRow(to: number, in: blocks, renderer: renderer).map { ($0, aim) }
        }
    }
}
