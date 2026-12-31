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
        /// The stand-in line of a table in a quote's or an alert's body
        /// (`QuotedTableSourceAttribute`, v1.18): the converter puts the
        /// table there.
        let quotedTableSource: QuotedTableSourceAttribute
        /// A hanging paragraph's text that runs right to left inside its
        /// left-to-right paragraph (`TextDirectionAttribute`, 1.17).
        let textDirection: TextDirectionAttribute
        /// The run holding an HTML anchor (`InlineAnchorAttribute`, v1.18):
        /// where a link to its `id` / `name` lands.
        let inlineAnchor: InlineAnchorAttribute
        /// A sub- or superscript's run (`ScriptAttribute`, v1.18): its place
        /// and size, which the raise and the line rule read.
        let script: ScriptAttribute
        /// A heading row's whole title holding a script
        /// (`TitleScriptRoomAttribute`, 1.18): its first line takes the
        /// room of all its scripts.
        let titleScriptRoom: TitleScriptRoomAttribute
        /// A key of the keyboard (`KeyCapAttribute`, 1.19): what its outline
        /// is drawn around.
        let keyCap: KeyCapAttribute
    }

    var documentText: DocumentTextAttributes.Type { DocumentTextAttributes.self }
}

// MARK: - Right-to-left text after a left-to-right marker (1.17)

/// On the TEXT of a hanging paragraph — an item's or a note's after its
/// marker, a later paragraph's, a definition's — whose first strong letter
/// is right to left (`TextDirection.firstStrong`), from there to the
/// paragraph's end or its next hard break (each line after a `<br>` or a
/// two-space break decides by its own first strong letter,
/// `TextDirection.embedRightToLeft`): a right-to-left embedding, TextKit's
/// own writing direction attribute (the key IS
/// `NSAttributedString.Key.writingDirection`, so the text view and the
/// measurer lay it out with no step of ours).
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
/// (`PrintedText.directed`).
enum TextDirectionAttribute: AttributedStringKey {
    typealias Value = [Int]
    static let name = NSAttributedString.Key.writingDirection.rawValue
    /// `NSWritingDirection.rightToLeft` as an embedding (`NSWritingDirectionFormatType`).
    static let rightToLeftEmbedding = [NSWritingDirection.rightToLeft.rawValue
                                       | NSWritingDirectionFormatType.embedding.rawValue]
    /// `NSWritingDirection.leftToRight` as an embedding: one level inside
    /// the embeddings a value lists before it (a formula's LaTeX source
    /// shown as text, `BlockTextConverter.makeNSAttributedString`).
    static let leftToRightEmbedding = NSWritingDirection.leftToRight.rawValue
        | NSWritingDirectionFormatType.embedding.rawValue
}

extension NSAttributedString.Key {
    /// A character the window's string holds for TextKit's layout only: a
    /// left-to-right mark before a formula's source that opens a
    /// right-to-left text (`BlockTextConverter.makeNSAttributedString`).
    /// Not the document's: copy leaves it out (`DocumentCopyBuilder`).
    static let layoutOnlyMark = NSAttributedString.Key("qmdLayoutOnlyMark")
}

/// On an inline image's placeholder text ("[Image: alt]",
/// `MarkdownRenderer.tryParseImage`): it stands for a picture, so it is
/// neutral to the direction of the text around it (`TextDirection`), as an
/// image is. Not part of the AppKit scope.
enum ImagePlaceholderAttribute: AttributedStringKey {
    typealias Value = Bool
    static let name = "qmdImagePlaceholder"
}

enum TextDirection {
    /// Whether a run is neutral as a whole to the window's direction: a
    /// code span (its chip: the background colour only code spans carry), a
    /// formula (its LaTeX source, which the view draws as a picture) and an
    /// inline image's placeholder (`ImagePlaceholderAttribute`).
    static func isNeutral(_ run: AttributedString.Runs.Run) -> Bool {
        isCode(run)
            || run[InlineFormulaAttribute.self] != nil || run[DisplayMathAttribute.self] != nil
            || run[ImagePlaceholderAttribute.self] != nil
    }

    /// The direction of each of `parts` of `text` (in order, none
    /// overlapping the next): its FIRST STRONG letter by the bidi rules
    /// (`PrintedText.FirstStrongScan`: a Hebrew, Arabic… letter, a
    /// right-to-left sign or mark against a left-to-right letter or mark; an
    /// isolate's content left out), the runs `neutral` names skipped whole
    /// (the window's embedding: `isNeutral`; a natural paragraph's line, which
    /// TextKit reads with the code's letters: `PrintedText.isFormula`):
    /// true right to left, false left to right, nil none. Digits,
    /// punctuation, spaces, symbols and an emoji (no letters), a footnote
    /// reference's superscript number and a picture's object character are
    /// neutral too. A link's text and emphasis are text like any other:
    /// their letters decide (the Markdown markers are gone by now; one left
    /// standing, a `*`, is punctuation). The runs and the scalars are read on
    /// `text` itself, never on a slice of it: a slice's runs cost several
    /// times the whole string's. ONE walk over the runs for all the parts:
    /// the scan starts afresh at each part and the runs before it are passed
    /// once (asked part by part from the text's start, every part walked the
    /// runs before it again: quadratic in the parts).
    static func firstStrong(_ text: AttributedString, inEachOf parts: [Range<AttributedString.Index>],
                            neutral: (AttributedString.Runs.Run) -> Bool = isNeutral) -> [Bool?] {
        let scalars = text.unicodeScalars
        let runs = text.runs
        var first = runs.startIndex   // the first run that may reach into the next part
        return parts.map { part in
            while first < runs.endIndex, runs[first].range.upperBound <= part.lowerBound {
                runs.formIndex(after: &first)
            }
            var scan = PrintedText.FirstStrongScan()
            var index = first
            while index < runs.endIndex {
                let run = runs[index]
                guard run.range.lowerBound < part.upperBound else { break }
                if !neutral(run) {
                    var at = max(run.range.lowerBound, part.lowerBound)
                    let end = min(run.range.upperBound, part.upperBound)
                    while at < end {
                        if let rightToLeft = scan.feed(scalars[at]) { return rightToLeft }
                        at = scalars.index(after: at)
                    }
                }
                runs.formIndex(after: &index)
            }
            return nil
        }
    }

    // MARK: The side a line starts from (#83)

    /// Whether `source` (Markdown: a line, a heading's title, a whole
    /// document) can draw a strong right-to-left character at all
    /// (`PrintedText.isStrongRightToLeft`): the lead bytes of those blocks,
    /// the right-to-left mark, or a character reference that may stand for
    /// one (`&#…;`, `&rlm;`). ONE pass over the UTF-8, no letter decoded: it
    /// is what every document without such a script pays for the sides, and
    /// all it pays (`linesReadForTesting` counts the lines read further).
    /// May say yes for nothing (Armenian, a math symbol's reference): the
    /// drawn text decides then (`readsRightToLeft`).
    static func mayHoldRightToLeft(_ source: String) -> Bool {
        func scan(_ bytes: UnsafeBufferPointer<UInt8>) -> Bool {
            var at = 0
            let count = bytes.count
            while at < count {
                let byte = bytes[at]
                at += 1
                if byte < 0xD6 && byte != 0x26 { continue }
                let next = at < count ? bytes[at] : 0
                switch byte {
                case 0xD6...0xDF: return true                                      // U+0580 … U+07FF
                case 0x26 where next == 0x23 || next == 0x72: return true          // &#  &r
                case 0xE0 where (0xA0...0xA3).contains(next): return true          // U+0800 … U+08FF
                case 0xE2 where next == 0x80 && at + 1 < count && bytes[at + 1] == 0x8F: return true   // RLM
                case 0xEF where (0xAC...0xB7).contains(next) || (0xB9...0xBB).contains(next): return true
                case 0xF0 where (next == 0x90 || next == 0x9E) && at + 1 < count && bytes[at + 1] >= 0xA0: return true
                default: continue
                }
            }
            return false
        }
        if let found = source.utf8.withContiguousStorageIfAvailable(scan) { return found }
        return Array(source.utf8).withUnsafeBufferPointer(scan)
    }

    /// Whether `line` (a plain paragraph or a heading as drawn) reads right
    /// to left: its first strong letter, by the rule TextKit's natural
    /// direction follows for such a line — a formula is a picture, a code
    /// span's letters count — so the side it is lined up at always agrees
    /// with the way its words run. A line with no strong letter does not.
    /// `dir="auto"` in HTML, which GitHub gives every paragraph and heading.
    static func readsRightToLeft(_ line: AttributedString) -> Bool {
        #if DEBUG
        linesReadForTesting.add()
        #endif
        return firstStrong(line, inEachOf: [line.startIndex..<line.endIndex], neutral: PrintedText.isFormula)[0] ?? false
    }

    /// The direction of a list's line for its list's side: its first strong
    /// letter after its marker (`HangingPrefixLengthAttribute`), a code
    /// span, a formula and a picture's placeholder neutral, as an item's
    /// text always read (`isNeutral`); nil without one (the list's next
    /// line decides).
    static func listLineReadsRightToLeft(_ line: AttributedString) -> Bool? {
        #if DEBUG
        linesReadForTesting.add()
        #endif
        return firstStrong(line, inEachOf: [textStart(of: line)..<line.endIndex])[0]
    }

    /// Where a hanging line's text starts: after the characters only its
    /// first line carries (`HangingPrefixLengthAttribute`).
    static func textStart(of line: AttributedString) -> AttributedString.Index {
        let prefix = line.runs.first?[HangingPrefixLengthAttribute.self] ?? 0
        return line.characters.index(line.startIndex, offsetBy: prefix, limitedBy: line.endIndex) ?? line.endIndex
    }

    /// `embedRightToLeft`'s mirror, for a line of a list drawn from the
    /// right edge (its paragraph right to left,
    /// `MarkdownRenderer.turnedRightToLeft`): the text reads in the list's
    /// direction ("GitHub Actions" and a Hebrew sentence: the full stop at
    /// its left end, as GitHub's `li` under a right-to-left list), but a
    /// part between hard breaks with a left-to-right letter and NO
    /// right-to-left one is a left-to-right embedding: a whole English item
    /// keeps its full stop at the right end.
    static func embedLeftToRight(_ line: inout AttributedString) {
        let range = textStart(of: line)..<line.endIndex
        guard !range.isEmpty else { return }
        line[range][TextDirectionAttribute.self] = nil
        let plain = String(line.characters[range])
        let parts = plain.contains(MarkdownRenderer.lineBreak)
            ? hardBreakParts(of: line, in: range, plain: plain) : [range]
        let leftToRight = zip(parts, firstStrong(line, inEachOf: parts)).filter { part, rightToLeft in
            rightToLeft == false && !line.characters[part].contains { character in
                character.unicodeScalars.contains(where: PrintedText.isStrongRightToLeft)
            }
        }.map(\.0)
        for part in leftToRight {
            line[part][TextDirectionAttribute.self] = [TextDirectionAttribute.leftToRightEmbedding]
        }
    }

    /// Every code span of `line` (a paragraph, a heading or a list's line
    /// turned to the right edge, #83) reads left to right, as code does: a
    /// left-to-right embedding of its own, so its signs keep their places
    /// ("--port 8080" was drawn "port 8080--": the dashes are neutral and
    /// took the line's side). A part that reads left to right already has
    /// its embedding (`embedLeftToRight`). Only the attribute: the string,
    /// copy, Find and the text's width do not change. TextKit has no isolate:
    /// a digit right after the code joins it, as it joins any English word.
    /// Print: `PrintedText.codeEmbedded`.
    static func embedCode(_ line: inout AttributedString) {
        let spans = line.runs.filter { isCode($0) && $0[TextDirectionAttribute.self] == nil }.map(\.range)
        for span in spans { line[span][TextDirectionAttribute.self] = [TextDirectionAttribute.leftToRightEmbedding] }
        // A key's air is where its ends are drawn.
        if line.runs.contains(where: { ($0[KeyCapAttribute.self] ?? 0) > 0 }) { KeyCap.setAirAgain(in: &line) }
    }

    /// A code span's run: its chip, the background only code spans carry.
    static func isCode(_ run: AttributedString.Runs.Run) -> Bool {
        run[AttributeScopes.AppKitAttributes.BackgroundColorAttribute.self] != nil
    }

    #if DEBUG
    /// Drawn lines read for their side, per thread: none in a document
    /// without a right-to-left character.
    static let linesReadForTesting = MarkdownBlockParser.ThreadCounter()
    #endif

    /// The parts of `range` of `text` between its hard breaks
    /// (`MarkdownRenderer.lineBreak`, the breaks themselves left out), found
    /// in ONE pass over `plain` — the range's characters as a `String`, which
    /// the callers hold already — each break's index reached by moving
    /// forward from the last one, in scalars (a hard break is a grapheme of
    /// its own, so every part is whole characters). A search per part on the
    /// attributed string copied the rest of it each time: one item of 2 000
    /// `<br>` parts took 6.6 s to parse instead of 0.49 s.
    /// The window's (`embedRightToLeft`) and print's
    /// (`PrintedText.directed`).
    ///
    /// Every break is checked where it is found, never past the range: a
    /// `plain` that is not the range's characters — a range that starts
    /// inside a character (a run may start on a combining mark: the
    /// characters of such a range round down to the whole character: more
    /// scalars than the range holds) — gives the range as ONE part, as
    /// a text without a hard break does, instead of trapping on an index past
    /// its end (no caller passes one, a later one cannot
    /// crash the app).
    static func hardBreakParts(of text: AttributedString, in range: Range<AttributedString.Index>,
                               plain: String) -> [Range<AttributedString.Index>] {
        let scalars = text.unicodeScalars
        var parts: [Range<AttributedString.Index>] = []
        var start = range.lowerBound
        var passed = 0   // scalars from `start` to the next break
        for scalar in plain.unicodeScalars {
            guard scalar == lineBreakScalar else { passed += 1; continue }
            guard let found = scalars.index(start, offsetBy: passed, limitedBy: range.upperBound),
                  found < range.upperBound, scalars[found] == lineBreakScalar else { return [range] }
            parts.append(start..<found)
            start = scalars.index(after: found)
            passed = 0
        }
        parts.append(start..<range.upperBound)
        return parts
    }

    private static let lineBreakScalar = MarkdownRenderer.lineBreak.unicodeScalars.first!

    /// `range` of `text` (a hanging paragraph's text) as the window reads
    /// it: each part between hard breaks (`MarkdownRenderer.lineBreak`,
    /// U+2028, which TextKit takes as the end of a bidi paragraph) by its
    /// own first strong letter (`firstStrong`) — a right-to-left one made a
    /// right-to-left embedding (`TextDirectionAttribute`), a left-to-right
    /// one left as it is, one with no strong letter in the direction of the
    /// part before it (the first: left to right). One embedding from the
    /// first part's letter to the paragraph's end turned a later line's
    /// English the wrong way ("- שלום<br>hello world." ended ".hello world").
    ///
    /// Every item of every list pays for this, so it is built on what is
    /// cheap in an `AttributedString` (measured per item, 2026-12-04): a
    /// text with no right-to-left character at all — nearly every item of a
    /// left-to-right document — is answered by one pass over a plain copy
    /// of its characters (a `String`: its scalars cost a few instructions
    /// each, an attributed string's several hundred); only a text with one
    /// reads the runs, and looks for hard breaks only when the copy has one.
    /// Linear in the parts: the breaks found in one pass over the copy
    /// (`hardBreakParts`), every part's letter in one walk over the runs
    /// (`firstStrong(_:inEachOf:)`).
    static func embedRightToLeft(_ text: inout AttributedString, _ range: Range<AttributedString.Index>) {
        guard !range.isEmpty else { return }
        let plain = String(text.characters[range])
        guard plain.unicodeScalars.contains(where: PrintedText.isStrongRightToLeft) else { return }
        let parts = plain.contains(MarkdownRenderer.lineBreak)
            ? hardBreakParts(of: text, in: range, plain: plain) : [range]
        // Every part decided before anything is written: the characters
        // never change, so the ranges stay the text's.
        var previous = false
        let embedded = zip(parts, firstStrong(text, inEachOf: parts)).filter { part, firstStrong in
            let rightToLeft = firstStrong ?? previous
            previous = rightToLeft
            return rightToLeft && !part.isEmpty
        }.map(\.0)
        for part in embedded {
            text[part][TextDirectionAttribute.self] = TextDirectionAttribute.rightToLeftEmbedding
        }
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

/// On every character of the stand-in line of a table in a quote's or an
/// alert's body (`MarkdownRenderer.quotedTable`, v1.18): what the table is
/// built from. The converter replaces the line by the table — the page's
/// own string (`TableTextBuilder.build`) — at the end of every conversion
/// of a body (`BlockTextConverter.splicingQuotedTables`), so the view, the
/// measurer, search and copy read one string.
enum QuotedTableSourceAttribute: AttributedStringKey {
    typealias Value = QuotedTableSource
    static let name = "qmdQuotedTableSource"
}

extension NSAttributedString.Key {
    /// `QuotedTableSourceAttribute` in a converted string, before the
    /// table took its place.
    static let quotedTableSource = NSAttributedString.Key(QuotedTableSourceAttribute.name)
    /// On every character of a table in a quote's or an alert's body once
    /// it took its stand-in's place (`BlockTextConverter
    /// .splicingQuotedTables`): its `QuotedTableBox` — what the text view
    /// draws around and between the cells (`drawQuotedTables`).
    static let quotedTable = NSAttributedString.Key("qmdQuotedTable")
    /// On a quoted table's cell's "\n" when another cell follows it in its
    /// band: copy writes a tab there (`SelectionRows.quotedTablesAsText`),
    /// as a table's copy separates its cells.
    static let quotedTableCellEnd = NSAttributedString.Key("qmdQuotedTableCellEnd")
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

extension NSAttributedString.Key {
    /// `InlineAnchorAttribute` in a text view's string.
    static let qmdInlineAnchor = NSAttributedString.Key(InlineAnchorAttribute.name)
}

/// Where the HTML anchors of a drawn text stand (v1.18, #68): `<a id="x">`,
/// `<a name="x">` and the `id` of any tag pair the inline pass makes
/// (`MarkdownRenderer.inlineAnchorNames`) — the targets of `#x` links
/// (`HTMLAnchors`, `FootnoteAim.anchor`). Set by the inline pass on the
/// WHOLE run (characters of one look) that holds the anchor's position, so
/// it adds no run boundary: nothing laid out, drawn, copied or searched
/// changes. The value lists each anchor of the run as its offset from the
/// run's start (UTF-16) and its names; a run is marked once with all of
/// its anchors. Draws and lays out nothing; print and PDF never read it.
enum InlineAnchorAttribute: AttributedStringKey {
    typealias Value = String
    static let name = "qmdInlineAnchor"

    /// Between two anchors of a run, and between an anchor's offset and
    /// each of its names, in the value.
    private static let entrySeparator: Unicode.Scalar = "\u{1E}"
    private static let fieldSeparator: Unicode.Scalar = "\u{1F}"

    /// Whether `value` can be an anchor's name here: not empty, and none of
    /// the value's two separators (no HTML author writes those).
    static func isName(_ value: String) -> Bool {
        !value.isEmpty && !value.unicodeScalars.contains { $0 == entrySeparator || $0 == fieldSeparator }
    }

    /// The value of a run holding `entries` (offsets from the run's start).
    static func value(_ entries: [(offset: Int, names: [String])]) -> String {
        entries.map { entry in
            ([String(entry.offset)] + entry.names).joined(separator: String(Character(fieldSeparator)))
        }.joined(separator: String(Character(entrySeparator)))
    }

    /// The anchors a run's `value` holds.
    static func entries(_ value: String) -> [(offset: Int, names: [String])] {
        value.unicodeScalars.split(separator: entrySeparator).compactMap { entry in
            let fields = entry.split(separator: fieldSeparator, omittingEmptySubsequences: false)
            guard let first = fields.first, let offset = Int(String(String.UnicodeScalarView(first))) else {
                return nil
            }
            return (offset, fields.dropFirst().map { String(String.UnicodeScalarView($0)) })
        }
    }

    /// Where the first anchor named `name` stands in `text` (a text view's
    /// string, or a block's converted with `\.documentText`): the index of
    /// its character, the run's last one when it stands after it. Nil when
    /// no anchor of `text` has that name.
    static func location(of name: String, in text: NSAttributedString) -> Int? {
        var found: Int?
        text.enumerateAttribute(.qmdInlineAnchor, in: NSRange(location: 0, length: text.length)) { value, range, stop in
            guard let value = value as? String,
                  let entry = entries(value).first(where: { $0.names.contains(name) }) else { return }
            found = range.location + min(max(entry.offset, 0), max(range.length - 1, 0))
            stop.pointee = true
        }
        return found
    }

    /// The names of every anchor of `text`, in order.
    static func names(in text: AttributedString) -> [String] {
        text.runs[InlineAnchorAttribute.self].flatMap { value, _ in
            value.map { entries($0).flatMap(\.names) } ?? []
        }
    }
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

// MARK: - Sub- and superscripts (1.18, #68 T2)

/// Where `<sub>` / `<sup>` pairs put a piece of text: the steps from the
/// text around the outer pair, outermost first — at most two
/// (`MarkdownRenderer.draw`: a third pair inside two draws as the second
/// does, flat). One step is the common case (`H<sub>2</sub>O`,
/// `x<sup>2</sup>`, a note mark); two are `2<sup>2<sup>n</sup></sup>` or
/// `x<sub>a<sup>b</sup></sub>`.
///
/// The look is a book's, not a browser's line box: the script is smaller
/// and moved, and its line keeps the pitch of the lines around it
/// (`TaskBoxLine`: a line holding a script is as tall as the same line
/// without the move), so a paragraph with `x<sup>2</sup>` on its middle
/// line keeps even lines. The numbers keep the script's ink inside its
/// line box in Compact and Comfortable for the body faces measured (the
/// board).
struct ScriptPlace: Hashable, Sendable {

    /// One pair: up (`<sup>`) or down (`<sub>`).
    enum Step: Int8, Hashable, Sendable {
        case sup = 1
        case sub = -1
    }

    let first: Step
    let second: Step?

    /// The step next to the text: the way it reads (`ScriptPlainText`, RTF).
    var innermost: Step { second ?? first }

    init(_ first: Step, _ second: Step? = nil) {
        self.first = first
        self.second = second
    }

    /// The script's size ÷ the size of the text around its outer pair:
    /// `stepSize` per step.
    var sizeFactor: CGFloat { second == nil ? Self.stepSize : Self.stepSize * Self.stepSize }

    /// How far the script's baseline moves from the baseline of the text
    /// around its outer pair, set at `base` points: up positive. Whole
    /// points, as Settings ▸ Spacing's raise (`BodyLeading`): AppKit draws a
    /// link's underline on whole points, and a note mark is a link.
    func offset(base: CGFloat) -> CGFloat {
        var shift = Self.shift(first, depth: 1) * base
        if let second { shift += Self.shift(second, depth: 2) * base * Self.stepSize }
        return shift.rounded()
    }

    /// Each step's size ÷ the size of the text it stands in.
    static let stepSize: CGFloat = 0.75

    /// How far a step moves its text, in ems of the text it stands in:
    /// up for a superscript, down for a subscript; a second step less, so
    /// it stays inside the line as well.
    static func shift(_ step: Step, depth: Int) -> CGFloat {
        switch (step, depth) {
        case (.sup, 1): return 0.36
        case (.sub, 1): return -0.14
        case (.sup, _): return 0.24
        case (.sub, _): return -0.1
        }
    }
}

/// On the text of a sub- or superscript (`ScriptPlace`): set by the inline
/// pass with the run's smaller font and its baseline offset (both scopes),
/// and read wherever a run's look is derived again, so none of them loses
/// the script: a heading's and a definition term's bold
/// (`MarkdownRenderer.boldLook`), a note's size (`footnoteLook`),
/// Settings ▸ Spacing's raise (`BlockTextConverter.raiseLines`, which adds
/// to the script's own offset instead of replacing it) and the line rule
/// (`TaskBoxLine`, which keeps the line's pitch).
enum ScriptAttribute: AttributedStringKey {
    typealias Value = ScriptRun
    static let name = "qmdScript"
}

/// A script run's place and the size of the text around its outer pair:
/// what its offset is measured in (the body's 14 pt × zoom, a heading's
/// size, a note's 12 pt × zoom).
struct ScriptRun: Hashable, Sendable {
    let place: ScriptPlace
    let base: CGFloat

    /// The baseline offset the run carries (`ScriptPlace.offset`).
    var offset: CGFloat { place.offset(base: base) }
}

/// On the whole of a heading row's title that holds a sub- or superscript
/// (`BlockTextConverter.scriptRoomTitle`, 1.18): the line rule gives the
/// title's FIRST line the room every script in the title needs above it
/// (`TaskBoxLine.wholeTextScriptRoom`), not only its own line's — the room
/// the copy button, the fold chevron and the title's inset read from the
/// whole title, width-independent
/// (`BlockLayout.Heading.titleFirstBaseline(of:headerFont:shown:)`). A
/// script on a later line of a wrapped title leaves them on its first line.
enum TitleScriptRoomAttribute: AttributedStringKey {
    typealias Value = Bool
    static let name = "qmdTitleScriptRoom"
}

extension NSAttributedString.Key {
    /// `ScriptAttribute` in a text view's string.
    static let script = NSAttributedString.Key(ScriptAttribute.name)
    /// `TitleScriptRoomAttribute` in a text view's string.
    static let titleScriptRoom = NSAttributedString.Key(TitleScriptRoomAttribute.name)
    /// On a copied script's characters whose whole run has Unicode forms
    /// (`ScriptPlainText.cut`): the innermost step's raw value, so plain
    /// text writes them in their forms. A copy's own key: never in a
    /// window's text, gone before the RTF (`DocumentCopyBuilder.build`).
    static let scriptForm = NSAttributedString.Key("qmdScriptForm")
}

/// A sub- or superscript as plain text (#68 T2, the owner's rule of
/// 2026-12-17): a run is written in Unicode's superscript / subscript
/// characters when EVERY one of its characters has one (H₂O, x², 10⁻³),
/// otherwise as its bare text ("1st", x_ab "xab"), as a browser copies.
/// The run is a whole script run of the window's text, so part of a run
/// is written the way the whole one is. Every form is ONE UTF-16 unit for
/// one, so a written text's offsets are its source's.
enum ScriptPlainText {
    /// Unicode's superscript forms: the digits, `+ - − = ( )`, `i` and `n`.
    static let superscripts = table("0123456789+-\u{2212}=()in", "⁰¹²³⁴⁵⁶⁷⁸⁹⁺⁻⁻⁼⁽⁾ⁱⁿ")
    /// Unicode's subscript forms: the digits, `+ - − = ( )` and the letters
    /// `a e o x h k l m n p s t i r u v j` (an index, x_ij, is the commonest
    /// subscript there is).
    static let subscripts = table("0123456789+-\u{2212}=()aeoxhklmnpstiruvj",
                                  "₀₁₂₃₄₅₆₇₈₉₊₋₋₌₍₎ₐₑₒₓₕₖₗₘₙₚₛₜᵢᵣᵤᵥⱼ")

    /// Each form's character (`-` for ⁻ and ₋): what Source Edit's jump
    /// (`SourceEditSupport.sourceRange`) and Find (`searchMatchRanges`)
    /// read a written script as.
    static let bases: [unichar: unichar] = {
        var bases: [unichar: unichar] = [:]
        for table in [superscripts, subscripts] {
            for (base, form) in table where base != 0x2212 { bases[form] = base }
        }
        return bases
    }()

    /// The first form: no unit below it is one (all of ASCII).
    static let lowestForm = bases.keys.min() ?? .max
    /// The first byte of every form's UTF-8 (C2, E1, E2).
    static let formLeads = Set(bases.keys.compactMap { UnicodeScalar($0).map { UTF8.encode($0)?.first ?? 0 } }).sorted()

    /// Whether the character whose UTF-8 starts at `index` of `bytes` is a
    /// form (two or three bytes, as every one is).
    static func isForm(in bytes: UnsafeBufferPointer<UInt8>, at index: Int) -> Bool {
        let two = bytes[index] < 0xE0
        guard index + (two ? 1 : 2) < bytes.count else { return false }
        let unit = two
            ? unichar(bytes[index] & 0x1F) << 6 | unichar(bytes[index + 1] & 0x3F)
            : unichar(bytes[index] & 0x0F) << 12 | unichar(bytes[index + 1] & 0x3F) << 6 | unichar(bytes[index + 2] & 0x3F)
        return bases[unit] != nil
    }

    /// The run `units` of a script at `place`, written in the forms of its
    /// innermost step (`2<sup>2<sup>n</sup></sup>`: ²ⁿ); nil when one of its
    /// characters has none (the run stays bare).
    static func forms(of units: [unichar], at place: ScriptPlace) -> [unichar]? {
        let table = place.innermost == .sup ? superscripts : subscripts
        var forms: [unichar] = []
        forms.reserveCapacity(units.count)
        for unit in units {
            guard let form = table[unit] else { return nil }
            forms.append(form)
        }
        return forms
    }

    private static func table(_ bases: String, _ forms: String) -> [unichar: unichar] {
        Dictionary(uniqueKeysWithValues: zip(bases.utf16, forms.utf16))
    }

    // MARK: Copy

    /// Whether `text` holds a script: one lookup (a text without one is
    /// one run of none from its start to its end), so a plain document's
    /// copy pays nothing more.
    static func holdsScripts(_ text: NSAttributedString) -> Bool {
        let whole = NSRange(location: 0, length: text.length)
        guard whole.length > 0 else { return false }
        var none = NSRange(location: 0, length: 0)
        return text.attribute(.script, at: 0, longestEffectiveRange: &none, in: whole) != nil
            || NSMaxRange(none) < whole.length
    }

    /// `range` of the window's `text` as a copy takes it: each script
    /// character marked `.scriptForm` when its WHOLE run in `text` has forms
    /// (`forms`), so a selection of part of a run writes it as the whole
    /// run writes (the "1" of 2<sup>10</sup> is ¹, the "s" of 1<sup>st</sup>
    /// stays "s"). One walk over the scripts' runs.
    static func cut(_ text: NSAttributedString, _ range: NSRange) -> NSAttributedString {
        let part = text.attributedSubstring(from: range)
        guard holdsScripts(part) else { return part }
        let marked = NSMutableAttributedString(attributedString: part)
        let units = text.string as NSString
        let whole = NSRange(location: 0, length: text.length)
        var index = range.location
        while index < NSMaxRange(range) {
            var run = NSRange(location: index, length: 1)
            let script = text.attribute(.script, at: index, longestEffectiveRange: &run, in: whole) as? ScriptRun
            index = max(NSMaxRange(run), index + 1)
            guard let script else { continue }
            var characters = [unichar](repeating: 0, count: run.length)
            units.getCharacters(&characters, range: run)
            guard forms(of: characters, at: script.place) != nil else { continue }
            let covered = NSIntersectionRange(run, range)
            marked.addAttribute(.scriptForm, value: Int(script.place.innermost.rawValue),
                                range: NSRange(location: covered.location - range.location, length: covered.length))
        }
        return marked
    }

    /// `text`'s characters with every one marked `.scriptForm` written in
    /// its form: what plain text carries. The same length, unit for unit.
    static func written(_ text: NSAttributedString) -> NSString {
        let string = text.string as NSString
        var marks: [(range: NSRange, step: Int)] = []
        text.enumerateAttribute(.scriptForm, in: NSRange(location: 0, length: text.length)) { value, range, _ in
            if let step = value as? Int { marks.append((range, step)) }
        }
        guard !marks.isEmpty else { return string }
        let result = NSMutableString(string: string)
        for mark in marks {
            let table = mark.step == Int(ScriptPlace.Step.sup.rawValue) ? superscripts : subscripts
            for index in mark.range.location..<NSMaxRange(mark.range) {
                guard var form = table[string.character(at: index)] else { continue }
                result.replaceCharacters(in: NSRange(location: index, length: 1),
                                         with: String(utf16CodeUnits: &form, count: 1))
            }
        }
        return result
    }

    /// `text` (`attributed` converted in the AppKit scope only, as a
    /// picture's caption is copied) with `attributed`'s scripts on it.
    static func carryingScripts(of attributed: AttributedString, into text: NSAttributedString) -> NSAttributedString {
        let scripts = attributed.runs.compactMap { run -> (NSRange, ScriptRun)? in
            guard let script = run[ScriptAttribute.self] else { return nil }
            return (NSRange(run.range, in: attributed), script)
        }
        guard !scripts.isEmpty else { return text }
        let result = NSMutableAttributedString(attributedString: text)
        for (range, script) in scripts where NSMaxRange(range) <= result.length {
            result.addAttribute(.script, value: script, range: range)
        }
        return result
    }
}

extension NSLayoutManager {
    /// The baseline of the line `glyph` stands on, from its line fragment's
    /// top. A glyph's location is on that baseline, moved by the glyph's
    /// `baselineOffset`; a sub- or superscript's own move (`ScriptRun`) is
    /// taken off, so a line that starts or ends with a script reads the
    /// line's baseline, not the script's. Settings ▸ Spacing's raise stays
    /// in it: it moves the whole line's text. Every reader of "the line's
    /// baseline" through a glyph asks this (the line rule's probes, a
    /// text's ink for the rhythm, heading lines, print).
    func lineBaseline(atGlyph glyph: Int) -> CGFloat {
        let y = location(forGlyphAt: glyph).y
        guard let storage = textStorage else { return y }
        let character = characterIndexForGlyph(at: glyph)
        guard character < storage.length,
              let script = storage.attribute(.script, at: character, effectiveRange: nil) as? ScriptRun
        else { return y }
        return y + script.offset
    }
}
