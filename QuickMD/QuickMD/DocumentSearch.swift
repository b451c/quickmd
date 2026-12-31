import SwiftUI
import AppKit

// MARK: - Parser Output

/// Per-text-block precomputed metadata. Built on the parser's background thread so
/// the main thread doesn't have to do `String(attr.characters)` + regex per render.
struct TextBlockMeta: Sendable {
    let plain: String
    let hasInlineMath: Bool
}

/// Bundle of parser results so the background-detached parse returns one value.
struct ParsedDocument: Sendable {
    let blocks: [MarkdownBlock]
    let textMeta: [String: TextBlockMeta]
}

// MARK: - Shared Search Highlighting

/// The ranges (UTF-16, into `string`) of every occurrence of `term`, in order:
/// case-insensitive (both sides `lowercased()`), otherwise Foundation's default
/// comparison, non-overlapping. The ONE matcher behind the NSTextView-hosted
/// highlights (`applyNSSearchHighlight`) — and behind `DocumentSearch`'s count
/// for tables, which is how a table's count equals what its view highlights.
///
/// The ranges must index the ORIGINAL string (the highlight applies them to
/// the view's storage). Lowercasing can change the UTF-16 length ("İ" U+0130
/// becomes "i̇", two units), and a range found in the lowercased copy then
/// points one unit further per such character — every later highlight of the
/// row (a whole table) drifts and the last one can be clipped. Only then is
/// the original searched with `.caseInsensitive`; ordinary text keeps the
/// lowercased search exactly as before.
///
/// A line break inside a block (`MarkdownRenderer.lineBreak`, U+2028: a
/// `<br>`, a properties cell's item list) counts as a SPACE for matching: the
/// reader sees "findme" end one line and "acrossbreak" start the next, and
/// "findme acrossbreak" must find it (until 1.17 it found nothing). The
/// break and the space are one UTF-16 unit each, so the ranges still index
/// the original and the highlight covers both lines. Only a query WITH a
/// space can match across a break, so only then is the text scanned for one,
/// and only a text that has one is copied (`lineBreaksAsSpaces`) — every
/// other search costs what it did. A query of nothing but white space never
/// takes a break for a space: such a match would draw nothing, and " "
/// counts the spaces the document draws (a break counts as a space only in
/// a match that also holds visible text). A hard break is this same break.
/// A new paragraph ("\n": list items, table cells) is not a break of
/// this kind and stays no space.
///
/// A sub- or superscript WRITTEN in Unicode's characters (H₂O, x², 10⁻³)
/// reads as the characters it stands for, as one made with `<sub>` or
/// `<sup>` does: "h2o" finds both (`scriptsAsCharacters`). A script
/// character the reader typed is only itself: "²" finds no "2", and
/// "x²" no "x2".
func searchMatchRanges(in string: String, term: String) -> [NSRange] {
    guard !term.isEmpty else { return [] }
    let original = string as NSString
    let lowered = string.lowercased()
    let lowerHaystack = lowered as NSString
    let lengthPreserved = lowerHaystack.length == original.length
    var haystack = lengthPreserved ? lowerHaystack : original
    var needle = (lengthPreserved ? term.lowercased() : term) as NSString
    let options: NSString.CompareOptions = lengthPreserved ? [] : .caseInsensitive
    let lineBreak = MarkdownRenderer.lineBreak
    if term.utf8.contains(UInt8(ascii: " ")), term.contains(where: { !$0.isWhitespace }),
       let spaced = lineBreaksAsSpaces(lengthPreserved ? lowered : string) {
        haystack = spaced as NSString
        needle = needle.replacingOccurrences(of: lineBreak, with: " ") as NSString
    }
    // No text of ASCII alone (as many bytes as units) holds a script: most
    // blocks are told by two lengths already known.
    if lowered.utf8.count != lowerHaystack.length,
       let read = scriptsAsCharacters(haystack as String, besides: term) {
        haystack = read as NSString
    }
    guard needle.length > 0, haystack.length >= needle.length else { return [] }

    var ranges: [NSRange] = []
    var location = 0
    while location < haystack.length {
        let searchRange = NSRange(location: location, length: haystack.length - location)
        let found = haystack.range(of: needle as String, options: options, range: searchRange)
        if found.location == NSNotFound { break }
        ranges.append(found)
        location = found.location + max(found.length, 1)
    }
    return ranges
}

/// `text` with every line break (U+2028) as a space, or nil when it has
/// none. A native string (the lowercased copy always is) is read and written
/// in its own UTF-8 bytes: `memmem` finds each break (E2 80 A8), the bytes
/// between are copied whole. Asking the bridged `NSString` walks a native
/// string through UTF-16: on a 10 MB document a spaced query cost +60 %
/// that way without a single break, up to +90 % with one in every item
/// (this way: +4 % and +13 %). A bridged `NSString` (the original, when
/// lowercasing changes the length) is asked directly.
private func lineBreaksAsSpaces(_ text: String) -> String? {
    let pattern: [UInt8] = [0xE2, 0x80, 0xA8]
    let native = text.utf8.withContiguousStorageIfAvailable { bytes -> String? in
        guard let base = bytes.baseAddress, memmem(base, bytes.count, pattern, pattern.count) != nil else { return nil }
        return String(unsafeUninitializedCapacity: bytes.count) { buffer in
            guard let out = buffer.baseAddress else { return 0 }
            var read = 0
            var written = 0
            while read < bytes.count {
                let rest = UnsafeRawPointer(base + read)
                let hit = memmem(rest, bytes.count - read, pattern, pattern.count)
                let segment = hit.map { rest.distance(to: UnsafeRawPointer($0)) } ?? bytes.count - read
                memcpy(out + written, rest, segment)
                written += segment
                read += segment
                guard hit != nil else { break }
                out[written] = UInt8(ascii: " ")
                written += 1
                read += pattern.count
            }
            return written
        }
    }
    if let native { return native }
    let bridged = text as NSString
    guard bridged.range(of: MarkdownRenderer.lineBreak).location != NSNotFound else { return nil }
    return bridged.replacingOccurrences(of: MarkdownRenderer.lineBreak, with: " ")
}

/// `text` with every sub- and superscript character Unicode has (`₂`, `²`,
/// `⁻`, `ₓ`: `ScriptPlainText.bases`, the forms a copy writes) as the
/// character it stands for, or nil when it has none to read so. Each is one
/// UTF-16 unit for one, so a range found in the result is the text's.
///
/// The ones `term` itself holds stay as they are: a reader who typed "²"
/// tells it from "2", everywhere in that search. Reading the TERM's scripts
/// as characters instead made "²" find every "2" of the document.
///
/// Told by the bytes: `memchr` for the first byte of a script's UTF-8 (one
/// of three) and a look at the character there. Only a text that holds a
/// script is copied (`DocumentSearch.scriptUnitsReadForTesting`).
private func scriptsAsCharacters(_ text: String, besides term: String) -> String? {
    var text = text
    text.makeContiguousUTF8()   // a copy only of a bridged `NSString`
    let holdsAScript = text.utf8.withContiguousStorageIfAvailable { bytes -> Bool in
        guard let base = bytes.baseAddress else { return false }
        return ScriptPlainText.formLeads.contains { lead in
            var from = 0
            while let hit = memchr(base + from, Int32(lead), bytes.count - from) {
                let at = UnsafeRawPointer(base).distance(to: UnsafeRawPointer(hit))
                if ScriptPlainText.isForm(in: bytes, at: at) { return true }
                from = at + 1
            }
            return false
        }
    }
    guard holdsAScript == true else { return nil }
    let typed = Set(term.utf16)
    #if DEBUG
    DocumentSearch.scriptUnitsReadForTesting.add(text.utf16.count)
    #endif
    let units = text.utf16.map { unit -> unichar in
        guard unit >= ScriptPlainText.lowestForm, let base = ScriptPlainText.bases[unit], !typed.contains(unit) else {
            return unit
        }
        return base
    }
    return String(decoding: units, as: UTF16.self)
}

/// What the find bar fills a match with — the same in every theme, custom
/// ones too (no theme sets it). One definition: the footnote landing mark
/// borrows the focused match's colour (`FootnoteLandingMark.color`).
enum SearchHighlight {
    /// The focused match.
    static let focused = NSColor.systemOrange
    /// Every other match.
    static let other = NSColor.systemYellow.withAlphaComponent(0.55)
    /// The text of every match, focused or not, whatever its own colour:
    /// dark on the marks, as Safari and the system's find bar draw it. The
    /// marks are light in every look, so a dark theme's light text read on
    /// them at 1.15–3.72 : 1 (audit of 2026-11-27: Auto dark's link 1.15,
    /// Solarized Dark's body 1.16); black reads at 5.6 : 1 or more on a match
    /// over every built-in page and 9 : 1 on the focused one.
    static let ink = NSColor.black
}

/// `term`'s matches in a view's text, as ranges of `text`: the matcher above
/// run on the characters the reader reads (`ReadText`) — the ones the window
/// holds for its layout only (`NSAttributedString.Key.layoutOnlyMark`: the
/// direction mark before a formula's source in right-to-left text) left
/// out, each match mapped back onto `text`, a mark inside it covered. A
/// mark is no character the reader can type: "שלום \foo" read across one
/// and found nothing (`- שלום<br>$\foo{a}$ עולם`). The
/// mark must stay (TextKit opens only the first of two embeddings that
/// start on one character, and a writing-direction value alone left the
/// source "foo{a}\\": `makeNSAttributedString`'s `asSource`), so Find reads
/// past it. A document's own U+200E is text and is searched as before.
/// Without a mark the text's string is searched as it is.
func searchMatchRanges(in text: NSAttributedString, term: String) -> [NSRange] {
    let read = ReadText(text)
    let found = searchMatchRanges(in: read.string, term: term)
    return read.marks.isEmpty ? found : read.inText(found)
}

/// A view's text as the reader reads it: without the characters the window
/// holds for its layout only (`NSAttributedString.Key.layoutOnlyMark`), and
/// where they were. What `searchMatchRanges(in:term:)` and the find count
/// (`DocumentSearch.displayedString`) search.
struct ReadText {
    /// The text's characters, the marks left out.
    let string: String
    /// Each mark: where it stood in `string` (before the character that
    /// followed it) and the length of every mark up to it, in order.
    let marks: [(at: Int, through: Int)]

    init(_ text: NSAttributedString) {
        var ranges: [NSRange] = []
        text.enumerateAttribute(.layoutOnlyMark, in: NSRange(location: 0, length: text.length)) { value, range, _ in
            if value != nil { ranges.append(range) }
        }
        guard !ranges.isEmpty else {
            string = text.string
            marks = []
            return
        }
        let read = NSMutableString(string: text.string)
        for range in ranges.reversed() { read.deleteCharacters(in: range) }
        string = read as String
        var removed = 0
        marks = ranges.map { range in
            defer { removed += range.length }
            return (at: range.location - removed, through: removed + range.length)
        }
    }

    /// `ranges` of `string` (ascending, none empty: a matcher's) as ranges
    /// of the text: one walk over the marks.
    func inText(_ ranges: [NSRange]) -> [NSRange] {
        var next = 0, shift = 0
        func index(_ read: Int) -> Int {
            while next < marks.count, marks[next].at <= read { shift = marks[next].through; next += 1 }
            return read + shift
        }
        return ranges.map { range in
            let start = index(range.location)
            let end = index(NSMaxRange(range) - 1) + 1
            return NSRange(location: start, length: end - start)
        }
    }
}

/// Search highlighting for NSTextView-hosted blocks (code + text + headings +
/// blockquotes + tables). Applied via the layout manager's temporary
/// attributes — no rebuild of the text storage. Main-thread by convention
/// (called from updateNSView); not @MainActor for older-SDK compatibility (see
/// the BlockHeightCache note in TextBlockView.swift). Lives here, not with the
/// views, so the tests (which do not compile the views) can run it.
///
/// Every match's text is drawn in `SearchHighlight.ink` (a temporary
/// foreground, removed on the next call): body text, a link, a code token,
/// a heading, a front-matter key alike.
func applyNSSearchHighlight(in textView: NSTextView, term: String, focusedOccurrence: Int?) {
    guard let layoutManager = textView.layoutManager,
          let storage = textView.textStorage else { return }
    let fullRange = NSRange(location: 0, length: storage.length)
    layoutManager.removeTemporaryAttribute(.backgroundColor, forCharacterRange: fullRange)
    layoutManager.removeTemporaryAttribute(.foregroundColor, forCharacterRange: fullRange)

    let yellow = SearchHighlight.other
    let orange = SearchHighlight.focused

    for (occurrenceIndex, found) in searchMatchRanges(in: storage, term: term).enumerated() {
        let safeRange = NSIntersectionRange(found, fullRange)
        if safeRange.length > 0 {
            let focused = focusedOccurrence == occurrenceIndex
            layoutManager.addTemporaryAttribute(.backgroundColor, value: focused ? orange : yellow,
                                                forCharacterRange: safeRange)
            layoutManager.addTemporaryAttribute(.foregroundColor, value: SearchHighlight.ink,
                                                forCharacterRange: safeRange)
        }
    }
}

extension NSTextView {
    /// Where the `occurrence`-th match of `term` is in this view's text (view
    /// coordinates) — the matcher its highlight draws with, so the index is
    /// the block's focused occurrence. Nil past the last match.
    func searchMatchRect(term: String, occurrence: Int) -> NSRect? {
        guard let layoutManager, let textContainer, let storage = textStorage else { return nil }
        let ranges = searchMatchRanges(in: storage, term: term)
        guard occurrence >= 0, occurrence < ranges.count else { return nil }
        let range = NSIntersectionRange(ranges[occurrence], NSRange(location: 0, length: storage.length))
        guard range.length > 0 else { return nil }
        let glyphs = layoutManager.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
        layoutManager.ensureLayout(forGlyphRange: glyphs)
        let rect = layoutManager.boundingRect(forGlyphRange: glyphs, in: textContainer)
        return rect.offsetBy(dx: textContainerOrigin.x, dy: textContainerOrigin.y)
    }
}

// MARK: - Document Search

/// Pure search-match computation over parsed blocks. Free of any UI state so
/// MarkdownView can dispatch it to a background task for large documents
/// (typing in the find bar used to recompute every text block's highlight
/// synchronously on the main thread).
enum DocumentSearch {

    #if DEBUG
    /// UTF-16 units of the texts copied to read their written sub- and
    /// superscripts as characters (`scriptsAsCharacters`), on this thread:
    /// a document without one adds nothing, however long.
    static let scriptUnitsReadForTesting = MarkdownBlockParser.ThreadCounter()
    #endif

    struct Results: Sendable {
        let matchBlockIds: [String]
    }

    // MARK: Focus after a (re-)run

    /// Why a search runs. Decides where the focused match lands and whether
    /// the document scrolls to it.
    enum Trigger: Equatable {
        /// The reader typed: focus the first match and scroll to it.
        case termChanged
        /// A new parse landed with the find bar open (reload, ⌘R, zoom, theme,
        /// fonts): the same term over new blocks. The focus stays where the
        /// reader left it and the document does NOT move — a reload must not
        /// jump the reader.
        case reparsed
    }

    /// The match index focused when a run's results land. `previous` is the
    /// index focused at that moment (⌘G may have moved it while the run was
    /// in flight); a re-parse keeps it when it still exists and clamps it to
    /// the last match otherwise.
    static func focusedIndex(after trigger: Trigger, previous: Int, matchCount: Int) -> Int {
        guard matchCount > 0 else { return 0 }
        switch trigger {
        case .termChanged: return 0
        case .reparsed: return min(max(previous, 0), matchCount - 1)
        }
    }

    /// Whether landing results scroll the document to the focused match.
    static func scrollsToFocus(after trigger: Trigger, matchCount: Int) -> Bool {
        trigger == .termChanged && matchCount > 0
    }

    /// What a ⌘G / ⇧⌘G step that moved the focus from `oldBlockId` to
    /// `newBlockId` scrolls: the new block into view, or — the same block —
    /// the new match within it (which moves only a block taller than the
    /// window). Nil without a focus.
    enum StepScroll: Equatable {
        case toBlock
        case withinBlock
    }

    static func stepScroll(from oldBlockId: String?, to newBlockId: String?) -> StepScroll? {
        guard let newBlockId else { return nil }
        return newBlockId == oldBlockId ? .withinBlock : .toBlock
    }

    /// The focused block and the occurrence within it that the block's
    /// highlight paints orange: match `index` is the k-th entry of its block
    /// in `matchBlockIds` (one entry per occurrence, reading order). Nil when
    /// `index` is out of range.
    static func focus(in matchBlockIds: [String], at index: Int) -> (blockId: String, occurrence: Int)? {
        guard index >= 0, index < matchBlockIds.count else { return nil }
        let blockId = matchBlockIds[index]
        let occurrence = matchBlockIds[..<index].lazy.filter { $0 == blockId }.count
        return (blockId, occurrence)
    }

    /// Every block a `TextBlockView` draws (paragraphs, quote and alert
    /// bodies, headings) and every table is counted on the string its view
    /// SHOWS, with the matcher its highlight uses — so a block's count is its
    /// number of highlights and the focused occurrence indexes them in
    /// reading order (TS-D9 for tables, since 1.14.1 for the text kinds; until
    /// then quotes, alerts and headings were counted on their markdown and an
    /// inline-math paragraph on its `$…$` source, so a term in markup, a URL
    /// or a formula was counted but never drawn and ⌘G drifted).
    ///
    /// `converted` and `tables` are the measurer's strings for THESE blocks
    /// (`MeasuredBlocks` of the same parse — the views install exactly those);
    /// a missing entry falls back to `displayedString`'s own construction,
    /// which yields the same characters. A table's `TableText` is only used
    /// when it was built from this block for this look (the rule
    /// `TableTextRepresentable` applies — pass the theme the view renders
    /// with). Rendered characters do not depend on the theme or the scale, so
    /// the defaults are exact for callers without a view (tests);
    /// `MarkdownView` passes its own so the measured strings are reused.
    ///
    /// Off-main safe: the renderer and `BlockTextConverter` are what the
    /// background measurer runs, and the math engine is never touched
    /// (`displayedString`).
    static func computeMatches(in blocks: [MarkdownBlock], term: String,
                               converted: [String: NSAttributedString] = [:],
                               tables: [String: TableText] = [:],
                               theme: MarkdownTheme = .cached(for: .light),
                               fontScale: CGFloat = 1) -> Results {
        guard !term.isEmpty else { return Results(matchBlockIds: []) }

        var matches: [String] = []
        let renderer = MarkdownRenderer(theme: theme, fontScale: fontScale)

        for block in blocks {
            // Text kinds: the string their TextBlockView shows.
            if let shown = displayedString(of: block, converted: converted, renderer: renderer) {
                let count = searchMatchRanges(in: shown, term: term).count
                matches.append(contentsOf: repeatElement(block.id, count: count))
                continue
            }

            // Collect the text segments for this block
            let segments: [String]
            switch block.content {
            case .text, .blockquote, .alert, .heading:
                // Handled above (`displayedString` covers every one of them;
                // an alert without a body has no text view and counts 0).
                segments = []
            case .table(let headers, let rows, let alignments, let style):
                // Counted on the RENDERED string the table view shows (no
                // markup, no link URLs), with the matcher its highlight uses:
                // every counted match is drawn, and the block's focused
                // occurrence is an index into exactly the highlights, in
                // reading order (TS-D9). 1.12 counted the cells' markdown.
                let string: String
                if let measured = tables[block.id],
                   measured.matches(headers: headers, rows: rows, alignments: alignments, style: style,
                                    theme: theme, fontScale: fontScale) {
                    string = ReadText(measured.string).string
                } else {
                    string = TableTextBuilder.plainString(headers: headers, rows: rows, alignments: alignments,
                                                          style: style, theme: theme, fontScale: fontScale)
                }
                let count = searchMatchRanges(in: string, term: term).count
                matches.append(contentsOf: repeatElement(block.id, count: count))
                continue
            case .codeBlock(let code, _):
                segments = [code]
            case .image(_, let alt, _, _):
                segments = [alt]
            case .imageRow(let images):
                // The alts are not searched: a row draws no alt as a
                // caption, and the count must be what the views SHOW. (A
                // picture that cannot show draws its alt in a chip — still
                // not counted, so the count never depends on what has
                // loaded.) A lone image keeps counting its caption. A table
                // row's captions under its pictures (1.18, O28) are counted
                // on the strings their text views show, with their
                // highlights' matcher, in reading order: the row's focused
                // occurrence is an index into exactly those highlights
                // (`ImageRowView.focusedOccurrences`).
                let count = BlockLayout.ImageRow.captionStrings(images, theme: theme, fontScale: fontScale)
                    .reduce(0) { $0 + ($1.map { searchMatchRanges(in: $0, term: term).count } ?? 0) }
                matches.append(contentsOf: repeatElement(block.id, count: count))
                continue
            case .mathBlock(let latex):
                segments = [latex]
            case .mermaidDiagram(let source):
                segments = [source]
            case .svgImage:
                // Markup, not prose: a hit inside `<path d="...">` could be
                // neither shown nor highlighted, so SVG blocks are not searched.
                segments = []
            }

            // Count individual occurrences across all segments — with the
            // matcher `applyNSSearchHighlight` draws with, so a text row's
            // count is its number of highlights (a length-changing lowercase,
            // "İ", switches both to `.caseInsensitive` on the original).
            for segment in segments {
                let count = searchMatchRanges(in: segment, term: term).count
                matches.append(contentsOf: repeatElement(block.id, count: count))
            }
        }

        return Results(matchBlockIds: matches)
    }

    /// The characters a `TextBlockView`-hosted block shows — the string its
    /// `applyNSSearchHighlight` searches, as the reader reads it (`ReadText`:
    /// a layout-only mark left out) — or nil for the other kinds.
    ///
    /// - The measurer's converted string when there is one: it IS the string
    ///   the view installs (`preconverted`, v1.9 D12).
    /// - Otherwise the construction the view itself runs: the renderer's
    ///   output (`renderQuotedBody` for quote and alert bodies, `renderHeader`
    ///   for headings, the parsed paragraph for `.text`) through
    ///   `BlockTextConverter.makeNSAttributedString`. Without inline math the
    ///   converter's string is the AttributedString's characters (it only
    ///   bridges attributes), so those are taken directly — pinned by
    ///   `SearchTests`. A paragraph WITH inline math — and since v1.15 a
    ///   quote or alert body or a heading with a formula (`$…$` or a quote's
    ///   display `$$…$$`) — shows one attachment character (U+FFFC) per
    ///   formula: its LaTeX is neither counted nor highlighted, the text
    ///   around it is. The converter is run with
    ///   `searchMathPlaceholder`, an engine that never touches SwiftMath
    ///   (main-thread only), so the characters come out of the same code.
    ///   Known limit of this fallback only: a formula SwiftMath refuses to
    ///   typeset is drawn as its italic LaTeX, which the placeholder cannot
    ///   know. `MarkdownView` passes the measured strings (built with the real
    ///   engine) and re-runs the search when they land, so the fallback is
    ///   used only before the first layout.
    static func displayedString(of block: MarkdownBlock,
                                converted: [String: NSAttributedString],
                                renderer: MarkdownRenderer) -> String? {
        switch block.content {
        case .text(let attributed):
            if let shown = converted[block.id] { return ReadText(shown).string }
            let plain = String(attributed.characters)
            guard BlockTextConverter.containsInlineMath(attributed) else { return plain }
            return ReadText(BlockTextConverter.makeNSAttributedString(
                from: attributed, hasInlineMath: true,
                theme: renderer.theme, fontScale: renderer.fontScale,
                math: searchMathPlaceholder)).string
        case .blockquote(let content, _):
            if let shown = converted[block.id] { return ReadText(shown).string }
            return shownWithFormulas(renderer.renderQuotedBody(content)) {
                BlockTextConverter.quotedBody($0, renderer: renderer, math: searchMathPlaceholder)
            }
        case .alert(_, let content):
            // The title is chrome; an empty body has no text view at all.
            guard !content.isEmpty else { return "" }
            if let shown = converted[block.id] { return ReadText(shown).string }
            return shownWithFormulas(renderer.renderQuotedBody(content)) {
                BlockTextConverter.quotedBody($0, renderer: renderer, math: searchMathPlaceholder)
            }
        case .heading(let level, let title, _):
            // The measurer keeps the title it measured; without it, rendered
            // here exactly as `HeadingBlockView` renders it.
            if let shown = converted[block.id] { return ReadText(shown).string }
            return shownWithFormulas(renderer.renderHeading(title, level: level, row: block.itemHeading)) {
                BlockTextConverter.headingTitle($0, level: level, renderer: renderer, math: searchMathPlaceholder)
            }
        case .table, .codeBlock, .image, .imageRow, .svgImage, .mathBlock, .mermaidDiagram:
            return nil
        }
    }

    /// Quote and alert bodies, headings (v1.15): the rendered characters, or
    /// — when the text has a formula — the converter's string with each
    /// formula as its attachment character, as a math paragraph is counted.
    private static func shownWithFormulas(_ attributed: AttributedString,
                                          convert: (AttributedString) -> NSAttributedString) -> String {
        BlockTextConverter.needsMath(attributed) ? ReadText(convert(attributed)).string : String(attributed.characters)
    }

    /// A math engine for `displayedString` (and `TableTextBuilder.plainString`) only: every formula "typesets" to
    /// an empty 1×1 image, so the converter emits the attachment character a
    /// typeset formula is drawn as. Thread-safe (no SwiftMath, just NSImage).
    static let searchMathPlaceholder = MathRendering(
        inlineImage: { _, _, _ in NSImage(size: NSSize(width: 1, height: 1)) },
        displayHeight: { _, _, _ in 0 })
}
