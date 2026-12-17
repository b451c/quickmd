import AppKit
import SwiftUI
import Accessibility

// MARK: - Footnote links (v1.17)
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
// the renderer drew (`tryParseFootnoteRef`), marked with its note's number
// (`FootnoteNumberAttribute`) — also inside an outer link's text, where
// that link is what a click follows; a note in the list is the line the
// parser marked with its number (`FootnoteNoteAttribute`). Both marks reach
// the text views (`AttributeScopes.DocumentTextAttributes`) and draw and lay
// out nothing. This file only reads them.

/// The note a footnote LIST line starts: the parser marks the note's "N. "
/// with N, so a note is found by its number in the list's string whatever
/// its text holds (a "3. " of its own, a formula, no back link).
enum FootnoteNoteAttribute: AttributedStringKey {
    typealias Value = Int
    static let name = "qmdFootnoteNote"
}

extension NSAttributedString.Key {
    /// `FootnoteNumberAttribute` in a text view's string.
    static let qmdFootnoteNumber = NSAttributedString.Key(FootnoteNumberAttribute.name)
    /// `FootnoteNoteAttribute` in a text view's string.
    static let qmdFootnoteNote = NSAttributedString.Key(FootnoteNoteAttribute.name)
}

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
    /// Heading `n` of a quote's or an alert's body (1.17, `QuotedHeadings`):
    /// its line at the top of the content area, as a heading lands. No
    /// landing mark (`marksLanding`): a heading is found without one.
    case heading(Int)
    /// The HTML anchor of that name in the block's drawn text (v1.18,
    /// `InlineAnchorAttribute`: a paragraph's, an item's, a quote's, a
    /// cell's): its line at the top of the content area, as a heading
    /// lands. No landing mark, as for a heading.
    case anchor(String)

    /// Whether a jump to this aim shows the landing mark.
    var marksLanding: Bool {
        switch self {
        case .heading, .anchor: return false
        case .note, .reference: return true
        }
    }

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
        case .note, .heading, .anchor:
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

    /// `text` as paper shows it (Print, Export as PDF): every footnote link
    /// — a reference's `#fn:N`, a back link's `#fnref:N` — is plain text, its
    /// characters, font and colour unchanged; every other link stays (a
    /// reference inside an outer link's text keeps that link).
    static func onPaper(_ text: AttributedString) -> AttributedString {
        let footnoteLinks = text.runs[\.link].compactMap { link, range in aim(ofLink: link) == nil ? nil : range }
        guard !footnoteLinks.isEmpty else { return text }
        var paper = text
        for range in footnoteLinks { paper[range].link = nil }
        return paper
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

    /// The first reference to note `number` in a block's laid-out string
    /// (the run the renderer marked; two references to one note in a row
    /// share it). Never a hand-written `[see](#fn:3)`, which no renderer
    /// marks; also inside an outer link's text, whose link it carries.
    static func referenceRange(to number: Int, in text: NSAttributedString) -> NSRange? {
        var found: NSRange?
        text.enumerateAttribute(.qmdFootnoteNumber, in: NSRange(location: 0, length: text.length)) { value, range, stop in
            if value as? Int == number {
                found = range
                stop.pointee = true
            }
        }
        return found
    }

    /// The notes a rendered string draws a reference to.
    static func references(in text: AttributedString) -> Set<Int> {
        Set(text.runs[FootnoteNumberAttribute.self].compactMap { number, _ in number })
    }

    /// Whether a rendered string draws a reference to note `number`.
    static func drawsReference(to number: Int, in text: AttributedString) -> Bool {
        text.runs[FootnoteNumberAttribute.self].contains { value, _ in value == number }
    }

    /// What a block's view draws that may hold a reference: a paragraph's
    /// string, a heading's, quote's or alert's body and a grid table's cells
    /// rendered as their views render them, for the blocks whose source
    /// holds a `[^` at all (nothing else can draw one), a picture row's
    /// captions. Nothing for the kinds that draw no inline text (code,
    /// pictures, display math).
    private static func drawnTexts(of block: MarkdownBlock, renderer: MarkdownRenderer) -> [AttributedString] {
        switch block.content {
        case .text(let text):
            return [text]
        case .heading(let level, let title, _):
            return title.contains("[^") ? [renderer.renderHeader(title, level: level)] : []
        case .blockquote(let content, _), .alert(_, let content):
            return content.contains("[^") ? [renderer.renderQuotedBody(content)] : []
        case .table(let headers, let rows, _, let style):
            // A front-matter value is never inlined with the notes.
            guard style.hasGridCells else { return [] }
            return (headers + rows.joined()).filter { $0.contains("[^") }.map { renderer.renderInline($0) }
        case .imageRow(let images):
            // A table row's captions under its pictures (1.18, O28): the
            // paragraphs their cells drew, rendered by the parse.
            return images.compactMap { $0.caption?.text }
        case .codeBlock, .image, .mathBlock, .mermaidDiagram, .svgImage:
            return []
        }
    }

    /// The row of the first block, in reading order, that draws a reference
    /// to note `number` — where its back link returns (`drawnTexts`). The
    /// footnote list is the last block: a note cited only by another note
    /// returns into the list. Nil when nothing draws one — and then the
    /// note has no back link (`returnableNotes`).
    static func firstReferenceRow(to number: Int, in blocks: [MarkdownBlock],
                                  renderer: MarkdownRenderer) -> Int? {
        blocks.firstIndex { block in
            drawnTexts(of: block, renderer: renderer).contains { drawsReference(to: number, in: $0) }
        }
    }

    /// The notes whose back link has somewhere to go, asked as
    /// `firstReferenceRow` asks: a reference drawn by one of `blocks` (the
    /// document without its footnote list) or by one of the listed `notes`
    /// (the list's own lines, a note citing another). A note cited only
    /// where nothing is drawn — an unlisted definition's text, a picture's
    /// alt text — is listed without one: a ↩ there would go nowhere.
    static func returnableNotes(in blocks: [MarkdownBlock], notes: [AttributedString],
                                renderer: MarkdownRenderer) -> Set<Int> {
        var numbers = Set<Int>()
        for block in blocks {
            for text in drawnTexts(of: block, renderer: renderer) { numbers.formUnion(references(in: text)) }
        }
        for note in notes { numbers.formUnion(references(in: note)) }
        return numbers
    }

    // MARK: The back link

    /// What a back link shows: a word joiner and a no-break space, so the
    /// arrow never starts a line of its own, and ↩ (U+21A9, as GitHub's),
    /// all three the link. The no-break space alone is not enough: after a
    /// hyphen or an en dash (UAX #14 `HY`, `BA`) a line may break before
    /// it; nothing breaks before a word joiner.
    static let backLinkText = "\u{2060}\u{00A0}\u{21A9}"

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
        tellAccessibility(&link, backLinkWords)
        return link
    }

    // MARK: What VoiceOver is told

    /// What accessibility is told a reference and a back link are: their
    /// glyphs alone read as "superscript two" and "leftwards arrow with
    /// hook". In the reader's language; every reference of a document asks,
    /// so the words are looked up once per process (`L10n.Template`). The
    /// number is the document's, as digits.
    static func referenceWords(_ number: Int) -> String { referenceTemplate(String(number)) }
    private static let referenceTemplate = L10n.Template(L10n.tr("Footnote \(L10n.Template.slot(0))"))
    static let backLinkWords = L10n.tr("Back to reference")

    /// Puts `words` on `text` as its custom accessibility text (`AXCustom`,
    /// in the AppKit scope, so every text view's string carries it and the
    /// text view hands it out for its ranges, `AXAttributedStringForRange`).
    /// Draws and lays out nothing; the RTF of a copy leaves it out.
    static func tellAccessibility(_ text: inout AttributedString, _ words: String) {
        text.accessibilityTextCustom = [words]
    }

    /// Whether `characters` under `link` are a back link, or a part of one
    /// (a selection may start or end inside its run): a link back to a
    /// note whose characters are the back link's or some of them, never a
    /// hand-written `[see](#fnref:2)`.
    private static func isBackLink<S: StringProtocol>(link: Any?, characters: S) -> Bool {
        guard case .reference = aim(ofLink: link), !characters.isEmpty else { return false }
        return (backLinkText as NSString).range(of: String(characters)).location != NSNotFound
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

    /// Where note `number` starts (its "N. ") in the footnote list's string
    /// — the label the parser marked (`FootnoteNoteAttribute`), so neither
    /// a formula (an attachment there) nor a missing back link moves it.
    /// Nil when the list has no note `number`.
    static func noteStart(_ number: Int, in text: NSAttributedString) -> Int? {
        noteRange(number, in: text)?.location
    }

    /// Note `number`'s lines in the list's string: its "N. " to the end of
    /// its last line (its ↩ included), the line break after it left out.
    static func noteRange(_ number: Int, in text: NSAttributedString) -> NSRange? {
        guard number > 0 else { return nil }
        var start: Int?
        var end = text.length
        text.enumerateAttribute(.qmdFootnoteNote, in: NSRange(location: 0, length: text.length)) { value, range, stop in
            guard let note = value as? Int else { return }
            if start == nil {
                if note == number { start = range.location }
            } else {
                end = range.location
                stop.pointee = true
            }
        }
        guard let start else { return nil }
        let string = text.string as NSString
        while end > start, let scalar = UnicodeScalar(string.character(at: end - 1)),
              CharacterSet.newlines.contains(scalar) {
            end -= 1
        }
        return end > start ? NSRange(location: start, length: end - start) : nil
    }

    /// The share of the footnote list's text before note `number`: where
    /// the list is gone to before its view can say where the note's line
    /// is (`FootnoteAim.contentTop`). Nil when there is no such note.
    static func noteShare(_ number: Int, in text: AttributedString) -> CGFloat? {
        guard let converted = try? NSAttributedString(text, including: \.documentText), converted.length > 0,
              let start = noteStart(number, in: converted) else { return nil }
        return CGFloat(start) / CGFloat(converted.length)
    }

    /// Whether the footnote list `text` lists note `number`.
    static func listsNote(_ number: Int, in text: AttributedString) -> Bool {
        text.runs[FootnoteNoteAttribute.self].contains { value, _ in value == number }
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
        case .heading, .anchor:
            return nil   // never a footnote fragment's (`aim(forFragment:)`)
        }
    }
}

// MARK: - The landing mark

/// A brief mark on what a footnote link landed on, so the eye finds it: a
/// footnote list usually sits within the document's last screen, so the
/// note often cannot come to the top, and a reference is a 9 pt number in
/// the middle of a paragraph. The note's lines (its "N." to its ↩) or the
/// reference with the word it hangs on, filled behind the glyphs line by
/// line (`DocumentSelectionLayoutManager.landingMarkRects`), shown for
/// `hold` seconds and then faded out over `fade`. Drawing only: no layout,
/// no selection, nothing in copy, print or Source Edit.
enum FootnoteLandingMark {

    /// How much of a reference a ↩ landing marks.
    enum ReferenceReach: Equatable {
        /// The superscript alone.
        case superscript
        /// The word it hangs on and the superscript (`chain,⁵`): a mark on a
        /// 9 pt number alone is a speck.
        case word
    }

    static let referenceReach: ReferenceReach = .word

    /// Seconds at full strength, then seconds of fading out.
    static let hold: TimeInterval = 1.2
    static let fade: TimeInterval = 0.35

    /// The characters marked for `aim` in the string a block's view laid
    /// out: the note's "N. " to the end of its back link, or the first
    /// reference to the note (`referenceRange`), reaching back over the word
    /// it hangs on when `reach` says so. Nil when the string has neither.
    static func range(for aim: FootnoteAim, in text: NSAttributedString,
                      reach: ReferenceReach = referenceReach) -> NSRange? {
        switch aim {
        case .note(let number):
            return FootnoteLinks.noteRange(number, in: text)
        case .reference(let number):
            guard let reference = FootnoteLinks.referenceRange(to: number, in: text) else { return nil }
            guard reach == .word else { return reference }
            let start = wordStart(before: reference.location, in: text.string as NSString)
            return NSRange(location: start, length: NSMaxRange(reference) - start)
        case .heading, .anchor:
            return nil   // a heading or an anchor is landed on without a mark (`marksLanding`)
        }
    }

    /// Where the word a reference hangs on starts: the last word of the run
    /// of non-space characters right before it (`chain,⁵` → "chain", `2001)⁵`
    /// → "2001"; text without spaces, CJK, by the system's word breaks), so
    /// the mark takes the punctuation between them too. The reference itself
    /// when a space, a line start or nothing word-like stands before it.
    private static func wordStart(before location: Int, in string: NSString) -> Int {
        let limit = max(0, location - 64)
        var runStart = location
        while runStart > limit, let scalar = UnicodeScalar(string.character(at: runStart - 1)),
              !CharacterSet.whitespacesAndNewlines.contains(scalar) {
            runStart -= 1
        }
        guard runStart < location else { return location }
        var start = location
        string.enumerateSubstrings(in: NSRange(location: runStart, length: location - runStart),
                                   options: [.byWords, .reverse, .substringNotRequired]) { _, word, _, stop in
            start = word.location
            stop.pointee = true
        }
        return start
    }

    /// How strongly the mark shows `elapsed` seconds after the landing: 1
    /// for `hold`, then down to 0 over `fade`; nil once it is gone. With
    /// Reduce Motion it is shown, then removed without a fade.
    static func strength(after elapsed: TimeInterval, reduceMotion: Bool) -> CGFloat? {
        if elapsed <= hold { return 1 }
        guard !reduceMotion, elapsed < hold + fade else { return nil }
        return CGFloat(1 - (elapsed - hold) / fade)
    }

    /// The fill at full strength: the focused search match's colour
    /// (`SearchHighlight.focused`, the same in every theme), weaker — "what
    /// you went to find", never a selection's colour (the theme's link
    /// colour reads as a selection).
    static var color: NSColor { SearchHighlight.focused.withAlphaComponent(0.30) }
}

/// When a landing mark is due and when it goes — pure, driven by the list's
/// coordinator (`VirtualBlockList`), which shows what `landed()` returns
/// through `FootnoteLandingMarkPresenter`.
///
/// A footnote jump asks for a mark; it is shown when the jump has LANDED
/// (no glide running, nothing left to aim at), so its time starts where
/// the reader looks. Anything else takes it away at once: a scroll the
/// reader starts (before or after the landing), a second jump of any kind,
/// a new table (a reload, a zoom), the window's close.
struct FootnoteLandingMarkState: Equatable {
    struct Target: Equatable {
        let blockId: String
        let aim: FootnoteAim
    }

    /// A footnote jump on its way.
    private(set) var pending: Target?
    /// The mark on screen.
    private(set) var shown: Target?
    /// Where the list itself last put the content top (`listMoved(to:)`).
    private(set) var listTop: CGFloat?

    /// A scroll request: `target` for a footnote jump, nil for any other.
    mutating func requested(_ target: Target?) {
        pending = target
        shown = nil
    }

    /// The jump has landed: what to mark now (once), if anything.
    mutating func landed() -> Target? {
        guard let target = pending else { return nil }
        pending = nil
        shown = target
        return target
    }

    /// The reader scrolled.
    mutating func readerScrolled() { clear() }

    /// A new table, or the window closes.
    mutating func dropped() {
        clear()
        listTop = nil
    }

    /// The list put the content top at `top` (`setContentTop`).
    mutating func listMoved(to top: CGFloat) { listTop = top }

    /// The content top is at `top`: true while that is where the list put
    /// it (within a point: a glide ends on a device pixel). Else the reader
    /// moved the view — by any means: the scroller set through
    /// accessibility posts no live scroll and no wheel event — and the mark
    /// due or shown is dropped: never a mark where the view is not.
    mutating func viewStays(at top: CGFloat) -> Bool {
        guard let listTop, abs(top - listTop) > 1 else { return true }
        clear()
        return false
    }

    /// The mark faded out (or could not be drawn).
    mutating func gone() { shown = nil }

    private mutating func clear() {
        pending = nil
        shown = nil
    }
}

/// Draws the one landing mark of a document window and fades it: owned by
/// the document view (`MarkdownView`, `@State`), handed to its list, and
/// cancelled by the view's close (nothing scheduled outlives the
/// window — a pending step holds this object weakly, and `cancel()` stops
/// it). Main thread by convention, like the list. The mark is a property of
/// the text view's layout manager, never an attribute of its text: copy,
/// print, the accessibility text and Source Edit never see it, and the
/// selection is never touched.
final class FootnoteLandingMarkPresenter {
    /// The clock, the delayed step and the Reduce Motion setting — the
    /// system's; a test drives its own (no wall clock in the suite).
    private let now: () -> TimeInterval
    private let schedule: (_ delay: TimeInterval, _ step: DispatchWorkItem) -> Void
    private let reducesMotion: () -> Bool

    private weak var layoutManager: DocumentSelectionLayoutManager?
    private var range = NSRange(location: NSNotFound, length: 0)
    private var fill: NSColor = .clear
    private var started: TimeInterval = 0
    private var reduceMotion = false
    private var step: DispatchWorkItem?
    private var onGone: (() -> Void)?

    init(now: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
         schedule: @escaping (_ delay: TimeInterval, _ step: DispatchWorkItem) -> Void = { delay, step in
             DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: step)
         },
         reducesMotion: @escaping () -> Bool = { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }) {
        self.now = now
        self.schedule = schedule
        self.reducesMotion = reducesMotion
    }

    /// A mark is drawn now.
    var isShowing: Bool { layoutManager?.landingMark != nil }

    /// Marks `range` of `textView`'s text, replacing any mark; `onGone`
    /// runs when it has faded out (never after `cancel()`).
    func show(_ range: NSRange, in textView: NSTextView, onGone: @escaping () -> Void) {
        show(range, drawnBy: textView.layoutManager as? DocumentSelectionLayoutManager, onGone: onGone)
    }

    /// The same, given the layout manager that draws the text (held weakly).
    func show(_ range: NSRange, drawnBy layoutManager: DocumentSelectionLayoutManager?,
              onGone: @escaping () -> Void) {
        cancel()
        guard let layoutManager, let storage = layoutManager.textStorage,
              range.length > 0, NSMaxRange(range) <= storage.length else {
            onGone()
            return
        }
        self.layoutManager = layoutManager
        self.range = range
        self.onGone = onGone
        fill = FootnoteLandingMark.color
        reduceMotion = reducesMotion()
        started = now()
        advance()
    }

    /// Takes the mark away now, without a fade.
    func cancel() {
        step?.cancel()
        step = nil
        onGone = nil
        if let layoutManager, layoutManager.landingMark != nil {
            layoutManager.landingMark = nil
            layoutManager.invalidateDisplay(forCharacterRange: range)
        }
        layoutManager = nil
    }

    /// One step of the mark's life: its strength now, the next step when
    /// the hold ends or the fade goes on.
    private func advance() {
        let elapsed = now() - started
        // Gone with its view (a row reused, the window closed), or done.
        guard let layoutManager,
              let strength = FootnoteLandingMark.strength(after: elapsed, reduceMotion: reduceMotion) else {
            let gone = onGone
            cancel()
            gone?()
            return
        }
        layoutManager.landingMark = (range, fill.withAlphaComponent(fill.alphaComponent * strength))
        layoutManager.invalidateDisplay(forCharacterRange: range)
        let next = elapsed < FootnoteLandingMark.hold ? FootnoteLandingMark.hold - elapsed : 1.0 / 30
        let work = DispatchWorkItem { [weak self] in self?.advance() }
        step = work
        schedule(max(next, 0.001), work)
    }
}
