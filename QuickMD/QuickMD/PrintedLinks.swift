import AppKit
import PDFKit
import SwiftUI

// MARK: - Links in Export as PDF (v1.17, T3k)
//
// Export as PDF keeps the document's links working: a web or mail link
// (http, https, mailto) becomes a link annotation that opens it, an
// in-document link (`#install`) one that jumps to the heading. Never a local
// path, a file URL or any other scheme: a PDF viewer would open those
// without the app's checks (constraint "Local links"). Never in Print:
// paper has nothing to click (`ExportOptions.links`).
//
// Where a link's words land is known only to SwiftUI `Text`, which draws
// them. So the page loop draws a block that has links a second time, from
// the SAME render (`ImageRenderer.render`'s draw closure: no second layout,
// the page's own drawing unchanged), into a one-page scratch PDF, and PDFKit
// reads that page's characters back (`locate`). Every `Text` the block draws
// is a `Unit`; a unit is found by its whole text, so a link is placed by its
// offset in that text — the third "docs" of a paragraph is the third, never
// the first plain one. A formula in link text (and an emoji) is drawn as a
// picture with no characters: its frame is read from the same scratch page
// (`pictureFrames`) between the characters around it (`pictureRects`), and
// the link's rect on that line takes it in. What cannot be placed with
// certainty gets NO annotation, never a wrong one: a unit the block draws
// more than once with different links, a unit whose drawn text is not the
// one listed here (a formula SwiftMath cannot typeset prints its source), a
// link one of whose formulas is not found exactly.
//
// A linked picture (`[![alt](img)](url)`) is annotated over the picture:
// its frame is read from the same scratch page (`pictureFrames`: where the
// page's content stream places each image). One that cannot be loaded (a
// remote badge: print reads no network; a missing file) prints its
// placeholder, and the placeholder's words are the link — a linked picture
// clicks through in every state, as on screen (constraint "Image rows and
// linked pictures"). Which picture is which: all printed as pictures, the
// drawing order; otherwise the reading order of pictures and placeholders,
// each placeholder checked against its picture's words — no match, no
// picture links in that block.
//
// A footnote reference jumps to its note, where the note's first line is
// printed (a named destination inside the footnote list, read from the
// same scratch page as the links); a `#fnref:N` link to the first printed
// reference of note N. Paper prints no back arrows
// (`PrintPreparation.printable`): there is nothing else to click in a note.
//
// A local link (a relative path, `notes.md`, `file:`, an absolute path) is
// no link in the PDF, whatever it names: the window opens Markdown in
// QuickMD and anything else only after `LocalLinkSafety`'s check, and a PDF
// viewer does neither — a `file:` action would hand a program or a script
// to Launch Services unchecked. A relative path resolves against wherever
// the PDF is read (the other document is not there: a PDF travels alone),
// and an absolute one names the author's own disk (their home folder's
// name in the file). Only a link to this very document with a fragment
// (`README.md#install` inside README.md) jumps, as in the window.

/// What a printed link does in the PDF.
enum PrintedLinkTarget: Equatable, Hashable {
    /// Opens the address (http, https, mailto).
    case web(URL)
    /// Jumps to the heading block with this id (`MarkdownBlock.id`); the top
    /// of the document is its first block.
    case block(String)
    /// Jumps to note N in the footnote list (a reference, `#fn:N`).
    case note(Int)
    /// Jumps to the first printed reference to note N (`#fnref:N`).
    case reference(Int)
}

enum PrintedLinks {

    /// The headings a fragment link may name, the document's first block
    /// (`#` and `#top`), the notes the footnote list prints and the document
    /// itself: `HeadingAnchors`' and `FootnoteLinks`' rules, as the window
    /// follows them.
    struct Anchors {
        let headings: [(id: String, text: String)]
        let firstBlockID: String?
        /// The numbers of the notes the footnote list prints.
        let notes: Set<Int>
        /// The document's own path (standardized), nil for an untitled one.
        let documentPath: String?

        init(blocks: [MarkdownBlock], renderer: MarkdownRenderer, documentURL: URL? = nil) {
            #if DEBUG
            PrintedLinks.anchorsBuilt.record()
            #endif
            headings = HeadingAnchors.headings(of: blocks, renderer: renderer)
            firstBlockID = blocks.first?.id
            var notes: Set<Int> = []
            for block in blocks where block.isFootnoteList {
                guard case .text(let list) = block.content else { continue }
                for (number, _) in list.runs[FootnoteNoteAttribute.self] {
                    if let number { notes.insert(number) }
                }
            }
            self.notes = notes
            documentPath = documentURL?.standardizedFileURL.path
        }
    }

    /// What `url` becomes in the PDF; nil: no annotation. The window's rules
    /// (`MarkdownView.handleLinkActivation`): a footnote link goes to its note
    /// or its first reference — never through a heading's id (`FootnoteLinks`
    /// first, as `followAnchor` tries it); another fragment is a heading or
    /// the top (a fragment that names nothing does nothing), also written as
    /// this document's own name; http, https and mailto open; a `<details>`
    /// toggle, a local path or file and any other scheme are not links in a
    /// PDF (see the top of this file).
    static func target(of url: URL, anchors: Anchors) -> PrintedLinkTarget? {
        if HTMLBlockSyntax.toggledContainer(url) != nil { return nil }
        if let fragment = HeadingAnchors.inDocumentFragment(of: url) ?? sameDocumentFragment(of: url, anchors: anchors) {
            if let aim = FootnoteLinks.aim(forFragment: fragment) {
                switch aim {
                case .note(let number): return anchors.notes.contains(number) ? .note(number) : nil
                case .reference(let number): return anchors.notes.contains(number) ? .reference(number) : nil
                }
            }
            switch HeadingAnchors.target(forFragment: fragment, in: anchors.headings) {
            case .heading(let id): return .block(id)
            case .top: return anchors.firstBlockID.map(PrintedLinkTarget.block)
            case .none: return nil
            }
        }
        switch url.scheme?.lowercased() {
        case "http", "https", "mailto": return .web(url)
        default: return nil
        }
    }

    /// The fragment of a link to this very document (`README.md#install`
    /// inside README.md, or its file URL): the window's same-document rule —
    /// a relative path resolved against the document's folder, an absolute
    /// one as written, the same standardized path. Nil for any other link.
    static func sameDocumentFragment(of url: URL, anchors: Anchors) -> String? {
        sameDocumentFragment(of: url, documentPath: anchors.documentPath)
    }

    /// `sameDocumentFragment(of:anchors:)` for the document at
    /// `documentPath` (standardized).
    static func sameDocumentFragment(of url: URL, documentPath: String?) -> String? {
        guard let documentPath, let fragment = url.fragment(percentEncoded: false),
              url.scheme == nil || url.scheme?.lowercased() == "file" else { return nil }
        let folder = URL(fileURLWithPath: documentPath).deletingLastPathComponent()
        let resolved = url.path.hasPrefix("/") ? URL(fileURLWithPath: url.path)
            : folder.appendingPathComponent(url.path)
        return resolved.standardizedFileURL.path == documentPath ? fragment : nil
    }

    // MARK: - Units: the Text views a printed block draws

    /// One `Text` of a printed block: its characters as compared with what
    /// PDFKit reads back (`comparable`), and its links' ranges in them.
    struct Unit: Equatable {
        struct Link: Equatable {
            let range: Range<Int>
            let target: PrintedLinkTarget
            /// The unit's pictures (`Unit.pictures`) its text holds: its
            /// formulas (a link may be one formula and nothing else).
            var pictures: Range<Int> = 0..<0
        }
        /// Where note `note` starts in `text` (the footnote list's "N."):
        /// its destination's place.
        struct Mark: Equatable {
            let offset: Int
            let note: Int
        }
        /// A table's band: its header, or row `n`.
        enum Band: Equatable {
            case header
            case row(Int)
        }
        var text: [Unicode.Scalar] = []
        var links: [Link] = []
        var marks: [Mark] = []
        /// Where each picture the `Text` draws stands in `text` (between
        /// `text[offset - 1]` and `text[offset]`), in order: a formula
        /// (`PrintableMath.text`: `Text(Image)`) or an emoji (CoreText draws
        /// its glyph as an image). Neither adds characters.
        var pictures: [Int] = []
        /// A table cell's band (nil for any other text): a page of a long
        /// table draws some of its rows only (`BlockLinks.restricted`).
        var band: Band?
        /// Its place in reading order among the block's units: top to bottom,
        /// a row of a table left to right (`place` pairs units that share a
        /// text by it).
        var order = 0
    }

    /// What a printed block draws that can carry a link: its text (`units`)
    /// and its pictures, each picture's target in drawing order (nil: no
    /// link, or one that is no PDF link) and the words its placeholder
    /// prints when the picture cannot be loaded (`ImageLabel.errorText`).
    struct BlockLinks: Equatable {
        var units: [Unit] = []
        var pictures: [PrintedLinkTarget?] = []
        var placeholders: [[Unicode.Scalar]] = []
        /// The notes whose FIRST printed reference this block draws: a
        /// `#fnref:N` jump's destination is written here (`PrintedLinkPlan`).
        var firstReferences: Set<Int> = []
        /// The named destinations this block writes (`PrintedLinkPlan`): where
        /// it finds them (`Spot`), else at its top — a jump always lands.
        var destinations: Set<String> = []

        var hasLinks: Bool {
            units.contains { !$0.links.isEmpty } || pictures.contains { $0 != nil }
        }

        /// What this block has to write: links, a note's place, a first
        /// reference's place.
        var isNeeded: Bool {
            hasLinks || units.contains { !$0.marks.isEmpty } || !destinations.isEmpty
        }

        /// What a page of a long table draws (`slice`: its rows, and its
        /// header band when it shows one): those cells' units; nil when they
        /// hold no link.
        func restricted(to slice: PrintRhythm.TableSlice) -> BlockLinks? {
            var restricted = BlockLinks()
            restricted.units = units.filter { unit in
                switch unit.band {
                case .header: return slice.showsHeader
                case .row(let row): return slice.rows.contains(row)
                case nil: return false
                }
            }
            return restricted.hasLinks ? restricted : nil
        }
    }

    /// Whether `source` can hold a link the renderer draws: `](` (a link:
    /// `InlineSyntaxScanner.linkTail` takes the `(` right after the `]`, and
    /// the parser already wrote every defined reference in a quote, an
    /// alert, a cell or a heading in that form, `ReferenceLinks`), `[^` (a
    /// footnote reference), `<` (an autolink, an HTML link), `://` and
    /// `www.` (a bare URL) or `@` (an e-mail address) — the only ways in
    /// (`MarkdownRenderer.renderInline`). A block's text without any of
    /// them is never rendered again to look for links — brackets alone
    /// (`[x]`, a quoted `[!NOTE]`) are no way in: an export without links
    /// pays nothing for them.
    ///
    /// One walk over the bytes: `String.contains` with a string argument
    /// costs far more per character, and every quote, alert, heading and
    /// cell of a document without links is asked.
    ///
    /// `<` counts only where an autolink or an HTML link can start — a
    /// scheme and its colon (`<https:`, `<mailto:`), an address (`<a@b.c>`),
    /// `<a ` — and `@` only inside an address (`a@b.c`): `<br>`, `<T>`, a
    /// lone `@` or `@team` are no way in (F6 of the rev-pl review).
    static func mayLink(_ source: String) -> Bool {
        let bytes = Array(source.utf8)
        var last: (UInt8, UInt8, UInt8) = (0, 0, 0)   // the three bytes before, the nearest first
        for (index, byte) in bytes.enumerated() {
            switch byte {
            case UInt8(ascii: "<") where opensAutolink(bytes, at: index),
                 UInt8(ascii: "@") where isInAddress(bytes, at: index):
                return true
            case UInt8(ascii: "(") where last.0 == UInt8(ascii: "]"),
                 UInt8(ascii: "^") where last.0 == UInt8(ascii: "["),
                 UInt8(ascii: "/") where last.0 == UInt8(ascii: "/") && last.1 == UInt8(ascii: ":"),
                 UInt8(ascii: ".") where last == (UInt8(ascii: "w"), UInt8(ascii: "w"), UInt8(ascii: "w")):
                return true
            default:
                break
            }
            last = (byte, last.0, last.1)
        }
        return false
    }

    /// Whether the `<` at `index` can open a link: `<scheme:` (a letter,
    /// then letters, digits, `+ . -`, then `:`; CommonMark's autolink), an
    /// address before the next `>` or white space, or `<a` and a space or
    /// `>` (an HTML link). Wider than the renderer, never narrower.
    private static func opensAutolink(_ bytes: [UInt8], at index: Int) -> Bool {
        func isLetter(_ byte: UInt8) -> Bool { (byte | 0x20) >= UInt8(ascii: "a") && (byte | 0x20) <= UInt8(ascii: "z") }
        func isDigit(_ byte: UInt8) -> Bool { byte >= UInt8(ascii: "0") && byte <= UInt8(ascii: "9") }
        var position = index + 1
        guard position < bytes.count, isLetter(bytes[position]) else { return false }
        if bytes[position] | 0x20 == UInt8(ascii: "a"), position + 1 < bytes.count,
           [UInt8(ascii: " "), UInt8(ascii: "\t"), UInt8(ascii: "\n"), UInt8(ascii: ">")].contains(bytes[position + 1]) {
            return true
        }
        while position < bytes.count {
            let byte = bytes[position]
            if byte == UInt8(ascii: ":") || byte == UInt8(ascii: "@") { return true }
            guard isLetter(byte) || isDigit(byte) || byte >= 0x80
                    || [UInt8(ascii: "+"), UInt8(ascii: "."), UInt8(ascii: "-"), UInt8(ascii: "_"),
                        UInt8(ascii: "%")].contains(byte) else { return false }
            position += 1
        }
        return false
    }

    /// Whether the `@` at `index` stands inside an e-mail address: a
    /// character of its local part before it, and after it a domain
    /// character, later a `.` and another one (GFM's extended autolink
    /// needs a dot in the domain). Wider than the renderer, never narrower.
    private static func isInAddress(_ bytes: [UInt8], at index: Int) -> Bool {
        func isAlphanumeric(_ byte: UInt8) -> Bool {
            let lower = byte | 0x20
            return (lower >= UInt8(ascii: "a") && lower <= UInt8(ascii: "z"))
                || (byte >= UInt8(ascii: "0") && byte <= UInt8(ascii: "9")) || byte >= 0x80
        }
        guard index > 0, index + 1 < bytes.count else { return false }
        let before = bytes[index - 1]
        guard isAlphanumeric(before)
                || [UInt8(ascii: "."), UInt8(ascii: "_"), UInt8(ascii: "-"), UInt8(ascii: "+"),
                    UInt8(ascii: "%")].contains(before),
              isAlphanumeric(bytes[index + 1]) else { return false }
        var position = index + 2
        while position + 1 < bytes.count {
            let byte = bytes[position]
            if byte == UInt8(ascii: "."), isAlphanumeric(bytes[position + 1]) { return true }
            guard isAlphanumeric(byte) || byte == UInt8(ascii: "-") || byte == UInt8(ascii: "_") else { return false }
            position += 1
        }
        return false
    }

    /// Whether a link to `url` can become an annotation (`target(of:)`
    /// without the headings): http, https, mailto; a fragment of this
    /// document — `#x`, or this document's own name with one. Never a local
    /// file, another scheme or a toggle.
    static func mayBeTarget(_ url: URL, documentPath: String?) -> Bool {
        if HTMLBlockSyntax.toggledContainer(url) != nil { return false }
        if HeadingAnchors.inDocumentFragment(of: url) != nil { return true }
        if sameDocumentFragment(of: url, documentPath: documentPath) != nil { return true }
        switch url.scheme?.lowercased() {
        case "http", "https", "mailto": return true
        default: return false
        }
    }

    /// Whether `block` can draw a link or a note (`links(of:)` looks no
    /// further otherwise): a text block's rendered runs say it (a link that
    /// can become an annotation, `mayBeTarget`; the footnote list's notes are
    /// destinations), a quote's, an alert's, a heading's and a table's source
    /// (`mayLink`), a picture its link (`mayBeTarget`). A paragraph whose only
    /// link is local, a picture linked to a file: no.
    static func mayHaveLinks(_ block: MarkdownBlock, documentPath: String? = nil) -> Bool {
        func mayBe(_ link: URL?) -> Bool {
            link.map { mayBeTarget($0, documentPath: documentPath) } ?? false
        }
        switch block.content {
        case .text(let attributed):
            return block.isFootnoteList
                || attributed.runs[\.link].contains { $0.0.map { mayBeTarget($0, documentPath: documentPath) } ?? false }
        case .heading(_, let title, _):
            return mayLink(title)
        case .blockquote(let content, _), .alert(_, let content):
            return mayLink(content)
        case .table(let headers, let rows, _, _):
            return headers.contains(where: mayLink) || rows.contains { $0.contains(where: mayLink) }
        case .image(_, _, _, let link):
            return mayBe(link)
        case .imageRow(let images):
            return images.contains { mayBe($0.link) }
        case .codeBlock, .mathBlock, .mermaidDiagram, .svgImage:
            return false
        }
    }

    /// `block`'s text units and pictures; nil when it draws no link and no
    /// note.
    static func links(of block: MarkdownBlock, renderer: MarkdownRenderer, anchors: Anchors) -> BlockLinks? {
        guard mayHaveLinks(block, documentPath: anchors.documentPath) else { return nil }
        var links = BlockLinks(units: units(of: block, renderer: renderer, anchors: anchors))
        switch block.content {
        case .image(let url, let alt, _, let link):
            links.pictures = [link.flatMap { target(of: $0, anchors: anchors) }]
            links.placeholders = [placeholder(url: url, alt: alt)]
        case .imageRow(let images):
            links.pictures = images.map { image in image.link.flatMap { target(of: $0, anchors: anchors) } }
            links.placeholders = images.map { placeholder(url: $0.url, alt: $0.alt) }
        default:
            break
        }
        return links.isNeeded ? links : nil
    }

    /// A picture's placeholder words, comparable (`PrintableImageView`'s).
    private static func placeholder(url: String, alt: String) -> [Unicode.Scalar] {
        let text = ImageLabel.errorText(alt: alt, raw: url, source: ImageSource.resolve(url, documentURL: nil))
        return text.flatMap { comparable($0) }
    }

    /// The units of `block` as `MarkdownPrintableBlockView` draws it, with
    /// the links that have a target; empty when it draws no link. Mirrors
    /// the view's strings (a test renders every kind and finds each unit);
    /// a unit listed but not drawn, or drawn differently, is simply not found.
    static func units(of block: MarkdownBlock, renderer: MarkdownRenderer, anchors: Anchors) -> [Unit] {
        #if DEBUG
        unitsRead.record()
        #endif
        let strings: [(AttributedString, Unit.Band?)]
        switch block.content {
        case .text(let attributed):
            if block.opensContainer != nil {
                strings = [(HTMLBlockSyntax.removingToggleLinks(attributed), nil)]
            } else if BlockTextConverter.containsDisplayMath(attributed) {
                // `PrintableTextWithFormulas` (the footnote list with display
                // formulas): its runs of text lines, each formula a view of
                // its own with no characters (F2 of the rev-pl review).
                strings = PrintedText.formulaPieces(of: attributed).compactMap { piece in
                    if case .text(let lines) = piece { return (lines, nil) }
                    return nil
                }
            } else {
                strings = [(attributed, nil)]
            }
        case .heading(let level, let title, _):
            strings = [(renderer.renderHeader(title, level: level), nil)]
        case .blockquote(let content, _), .alert(_, let content):
            // What `PrintableBlockquoteView` and `PrintableAlertView` draw:
            // `printedQuotedBody`'s lines — list markers, counted numbers and
            // boxes as printed, never the source's `-`, `1.` or `[ ]` (F1 of
            // the rev-pl review: `- [mail](…)` was looked for as "-mail" and
            // found inside "e-mail") — consecutive lines one `Text`
            // (`PrintedText.quoteRuns`).
            strings = PrintedText.quoteRuns(renderer.printedQuotedBody(content)).compactMap { line in
                if case .text(let text) = line { return (text, nil) }
                return nil
            }
        case .table(let headers, let rows, _, let style):
            if style == .properties {
                strings = rows.enumerated().map { index, row in
                    (TableTextBuilder.valueCell(row.count > 1 ? row[1] : "", renderer: renderer), .row(index))
                }
            } else {
                let showsHeader = headers.contains { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
                strings = (showsHeader ? headers : []).map { (renderer.renderInline($0), .header) }
                    + rows.enumerated().flatMap { index, row in row.map { (renderer.renderInline($0), .row(index)) } }
            }
        case .codeBlock, .image, .imageRow, .mathBlock, .mermaidDiagram, .svgImage:
            strings = []
        }
        let units = strings.enumerated().map { index, string in
            var unit = unit(of: string.0, anchors: anchors, marksNotes: block.isFootnoteList)
            unit.band = string.1
            unit.order = index
            // A unit holding right-to-left script keeps no link (L1 of the
            // rev-t5a review, a recorded limit): PDFKit reads such a line in
            // its own order, and a mirrored word (`שלום` / `םולש`) was found
            // where the other one stands. It is still placed, so no shorter
            // unit lands inside it.
            if unit.text.contains(where: PrintedText.isStrongRightToLeft) {
                unit.links = []
                unit.marks = []
            }
            return unit
        }
        return units.contains { !$0.links.isEmpty || !$0.marks.isEmpty } ? units : []
    }

    /// `attributed` as a unit: its drawn characters, comparable, its
    /// pictures (formulas, emoji) and the ranges of its links (a link is a
    /// run of one URL). `marksNotes` (the footnote list): where each note's
    /// "N." starts (`FootnoteNoteAttribute`).
    static func unit(of attributed: AttributedString, anchors: Anchors, marksNotes: Bool = false) -> Unit {
        var unit = Unit()
        var open: (url: URL, start: Int, firstPicture: Int)?
        func close() {
            if let link = open, link.start < unit.text.count || link.firstPicture < unit.pictures.count,
               let target = target(of: link.url, anchors: anchors) {
                unit.links.append(Unit.Link(range: link.start..<unit.text.count, target: target,
                                            pictures: link.firstPicture..<unit.pictures.count))
            }
            open = nil
        }
        func enter(_ url: URL?) {
            if url != open?.url { close() }
            if let url, open == nil { open = (url, unit.text.count, unit.pictures.count) }
        }
        var index = attributed.startIndex
        for piece in InlineMathSegmenter.pieces(of: attributed) {
            guard let end = attributed.characters.index(index, offsetBy: piece.length,
                                                        limitedBy: attributed.endIndex) else { break }
            if case .math = piece.segment {
                // One picture, in the link of its first run (`PrintableMath.text`).
                enter(attributed[index..<end].runs.first?.link)
                unit.pictures.append(unit.text.count)
                index = end
                continue
            }
            for run in attributed[index..<end].runs {
                if marksNotes, let note = run[FootnoteNoteAttribute.self], anchors.notes.contains(note),
                   !unit.marks.contains(where: { $0.note == note }) {
                    unit.marks.append(Unit.Mark(offset: unit.text.count, note: note))
                }
                enter(run.link)
                for character in attributed[run.range].characters {
                    if isEmojiPicture(character) {
                        unit.pictures.append(unit.text.count)
                    } else {
                        unit.text.append(contentsOf: comparable(character))
                    }
                }
            }
            index = end
        }
        close()
        return unit
    }

    /// A character as it is compared with PDFKit's reading of the page:
    /// composed (NFC); nothing for what a PDF's text does not reliably hold —
    /// white space and line breaks (wrapping makes and drops them), invisible
    /// format characters, and emoji (drawn as pictures, so not text).
    static func comparable(_ character: Character) -> [Unicode.Scalar] {
        if character.isWhitespace || character.isNewline || isEmojiPicture(character) { return [] }
        return String(character).precomposedStringWithCanonicalMapping.unicodeScalars.filter { scalar in
            !invisible.contains(scalar.value) && !scalar.properties.isWhitespace
        }
    }

    /// An emoji drawn as one: a picture in the PDF, no text.
    static func isEmojiPicture(_ character: Character) -> Bool {
        let scalars = character.unicodeScalars
        guard let first = scalars.first, first.properties.isEmoji else { return false }
        return first.properties.isEmojiPresentation || scalars.count > 1
    }

    private static let invisible: Set<UInt32> = [0x00AD, 0x200B, 0x200C, 0x200D, 0x2060, 0xFEFF, 0xFFFC, 0xFE0F]

    // MARK: - Locating the links on a drawn block

    /// A link of a drawn block: where it goes and one rectangle per line it
    /// is drawn on, in the coordinates of the page it was read from.
    struct Placed: Equatable {
        let target: PrintedLinkTarget
        let rects: [CGRect]
        /// A picture: annotated wherever a page shows part of it (a line of
        /// text only where a page shows at least half of it).
        var isPicture = false
    }

    /// A named destination inside a drawn block: a note's first line, a
    /// note's first printed reference — the line's rect, in the block's own
    /// PDF space.
    struct Spot: Equatable {
        let name: String
        let rect: CGRect
    }

    /// A drawn block's links and destinations.
    struct Located: Equatable {
        var links: [Placed] = []
        var spots: [Spot] = []
    }

    /// Draws a block (`draw`, the page loop's render closure) alone into a
    /// one-page scratch PDF of `size` and finds its links and destinations on
    /// it: rects in the block's own PDF space (origin at its bottom left).
    static func locate(_ links: BlockLinks, size: CGSize, draw: (CGContext) -> Void) -> Located {
        #if DEBUG
        scratches.record()
        #endif
        let data = NSMutableData()
        var box = CGRect(origin: .zero, size: size)
        guard let consumer = CGDataConsumer(data: data),
              let context = CGContext(consumer: consumer, mediaBox: &box, nil) else { return Located() }
        context.beginPDFPage(nil)
        draw(context)
        context.endPDFPage()
        context.closePDF()
        var located = Located()
        let page = PDFDocument(data: data as Data)?.page(at: 0)
        // Where the page draws its pictures: a linked picture, a formula in
        // link text.
        let frames: [CGRect]
        if links.pictures.contains(where: { $0 != nil })
            || links.units.contains(where: { $0.links.contains { !$0.pictures.isEmpty } }),
           let provider = CGDataProvider(data: data as CFData),
           let drawn = CGPDFDocument(provider)?.page(at: 1) {
            frames = pictureFrames(on: drawn)
        } else {
            frames = []
        }
        if links.units.contains(where: { !$0.links.isEmpty || !$0.marks.isEmpty }), let page {
            located = locate(links.units, on: page, frames: frames)
        }
        if links.pictures.contains(where: { $0 != nil }) {
            located.links += locatePictures(links, frames: frames, page: page)
        }
        // A note's first printed reference: the first in reading order of
        // this block's links to it.
        for note in links.firstReferences.sorted() {
            let rects = located.links.filter { $0.target == .note(note) && !$0.isPicture }.compactMap(\.rects.first)
            if let first = readingOrder(rects).first {
                located.spots.append(Spot(name: referenceDestination(note), rect: rects[first]))
            }
        }
        return located
    }

    /// The pictures' links: `frames` (drawing order) when every picture
    /// printed as one; else every frame and every placeholder found on `page`
    /// in reading order, the k-th of them picture k — a placeholder only
    /// where picture k's words are, else none of the block's pictures.
    static func locatePictures(_ links: BlockLinks, frames: [CGRect], page: PDFPage?) -> [Placed] {
        let count = links.pictures.count
        if frames.count == count {
            return zip(links.pictures, frames).compactMap { target, frame in
                target.map { Placed(target: $0, rects: [frame], isPicture: true) }
            }
        }
        guard let page, links.placeholders.count == count else { return [] }
        enum Evidence { case picture(CGRect), placeholder([Unicode.Scalar], [CGRect]) }
        var evidence: [(bounds: CGRect, what: Evidence)] = frames.map { ($0, .picture($0)) }
        let read = Reading(string: page.string ?? "")
        let finder = Finder(read.text)
        var taken = [Bool](repeating: false, count: read.text.count)
        for words in Set(links.placeholders).sorted(by: { $0.count > $1.count }) where !words.isEmpty {
            for start in finder.occurrences(of: words)
            where !taken[start..<(start + words.count)].contains(true) {
                for position in start..<(start + words.count) { taken[position] = true }
                let first = read.ranges[start], last = read.ranges[start + words.count - 1]
                guard let selection = page.selection(for: NSRange(location: first.location,
                                                                   length: NSMaxRange(last) - first.location))
                else { return [] }
                let lines = selection.selectionsByLine().map { $0.bounds(for: page) }.filter { !$0.isEmpty }
                evidence.append((selection.bounds(for: page), .placeholder(words, lines)))
            }
        }
        guard evidence.count == count else { return [] }
        var placed: [Placed] = []
        for (picture, index) in readingOrder(evidence.map(\.bounds)).enumerated() {
            switch evidence[index].what {
            case .picture(let frame):
                if let target = links.pictures[picture] {
                    placed.append(Placed(target: target, rects: [frame], isPicture: true))
                }
            case .placeholder(let words, let lines):
                guard words == links.placeholders[picture] else { return [] }
                if let target = links.pictures[picture] { placed.append(Placed(target: target, rects: lines)) }
            }
        }
        return placed
    }

    /// Where `page`'s content stream draws an image (an image XObject's
    /// unit square through the current transform), in drawing order — what
    /// a printed picture is. Images inside form XObjects are not looked
    /// into: such a picture is not found, and its block gets no picture
    /// links (the count no longer matches).
    static func pictureFrames(on page: CGPDFPage) -> [CGRect] {
        final class Scan {
            var transform = CGAffineTransform.identity
            var saved: [CGAffineTransform] = []
            var frames: [CGRect] = []
            var images: Set<String> = []
        }
        let scan = Scan()
        if let dictionary = page.dictionary {
            var resources: CGPDFDictionaryRef?, objects: CGPDFDictionaryRef?
            if CGPDFDictionaryGetDictionary(dictionary, "Resources", &resources), let resources,
               CGPDFDictionaryGetDictionary(resources, "XObject", &objects), let objects {
                CGPDFDictionaryApplyBlock(objects, { key, value, info in
                    let scan = Unmanaged<Scan>.fromOpaque(info!).takeUnretainedValue()
                    var stream: CGPDFStreamRef?, subtype: UnsafePointer<CChar>?
                    if CGPDFObjectGetValue(value, .stream, &stream), let stream,
                       let streamDictionary = CGPDFStreamGetDictionary(stream),
                       CGPDFDictionaryGetName(streamDictionary, "Subtype", &subtype), let subtype,
                       String(cString: subtype) == "Image" {
                        scan.images.insert(String(cString: key))
                    }
                    return true
                }, Unmanaged.passUnretained(scan).toOpaque())
            }
        }
        guard !scan.images.isEmpty, let table = CGPDFOperatorTableCreate() else { return [] }
        defer { CGPDFOperatorTableRelease(table) }
        CGPDFOperatorTableSetCallback(table, "q") { _, info in
            let scan = Unmanaged<Scan>.fromOpaque(info!).takeUnretainedValue()
            scan.saved.append(scan.transform)
        }
        CGPDFOperatorTableSetCallback(table, "Q") { _, info in
            let scan = Unmanaged<Scan>.fromOpaque(info!).takeUnretainedValue()
            if let last = scan.saved.popLast() { scan.transform = last }
        }
        CGPDFOperatorTableSetCallback(table, "cm") { scanner, info in
            let scan = Unmanaged<Scan>.fromOpaque(info!).takeUnretainedValue()
            var values = [CGPDFReal](repeating: 0, count: 6)
            for index in (0..<6).reversed() where !CGPDFScannerPopNumber(scanner, &values[index]) { return }
            let matrix = CGAffineTransform(a: values[0], b: values[1], c: values[2], d: values[3],
                                           tx: values[4], ty: values[5])
            scan.transform = matrix.concatenating(scan.transform)
        }
        CGPDFOperatorTableSetCallback(table, "Do") { scanner, info in
            let scan = Unmanaged<Scan>.fromOpaque(info!).takeUnretainedValue()
            var name: UnsafePointer<CChar>?
            guard CGPDFScannerPopName(scanner, &name), let name, scan.images.contains(String(cString: name))
            else { return }
            scan.frames.append(CGRect(x: 0, y: 0, width: 1, height: 1).applying(scan.transform))
        }
        let stream = CGPDFContentStreamCreateWithPage(page)
        let scanner = CGPDFScannerCreate(stream, table, Unmanaged.passUnretained(scan).toOpaque())
        CGPDFScannerScan(scanner)
        CGPDFScannerRelease(scanner)
        CGPDFContentStreamRelease(stream)
        return scan.frames
    }

    /// `units`' links on `page`, from PDFKit's reading of its characters:
    /// each link is the selection of its characters in the page's string, one
    /// rect per line PDFKit selects (the line's height, so a click on the
    /// words' line hits), each of its formulas' frames (`frames`, the page's
    /// pictures: `pictureRects`) taken into the rect of its line — a link
    /// with a formula not found exactly gets none. `characterBounds(at:)` is
    /// not used: past a line break its indices are not the string's (probe
    /// 2026-11-27, macOS 27.2).
    ///
    /// A picture splits its line into two runs of text, and PDFKit may read
    /// those as two columns: the part before a formula with the next line,
    /// the part after it at the end (`A formula: · is no link: . ·
    /// squared, …`; probe 2026-11-29, macOS 27.2). A unit with pictures that
    /// PDFKit's reading does not hold whole is looked for again in its lines
    /// by their places (`Reading(linesOf:)`) — the whole text again, never
    /// pieces of it.
    /// `reading`: the page's, as PDFKit gives it (tests hand in another).
    static func locate(_ units: [Unit], on page: PDFPage, frames: [CGRect] = [], reading: Reading? = nil) -> Located {
        let read = reading ?? Reading(string: page.string ?? "")
        var located = Located()
        var claimed = Set<Int>()
        func write(_ unit: Unit, at start: Int, in read: Reading) {
            let pictures = unit.links.contains { !$0.pictures.isEmpty }
                ? pictureRects(of: unit, at: start, read: read, page: page, frames: frames, claimed: &claimed)
                : []
            for link in unit.links {
                var rects: [CGRect] = []
                if !link.range.isEmpty {
                    let pieces = read.pieces(of: (start + link.range.lowerBound)..<(start + link.range.upperBound),
                                             on: page)
                    guard !pieces.isEmpty else { continue }
                    rects = pieces.flatMap { $0.selectionsByLine().map { $0.bounds(for: page) } }.filter { !$0.isEmpty }
                }
                if !link.pictures.isEmpty {
                    let frames = link.pictures.compactMap { pictures.indices.contains($0) ? pictures[$0] : nil }
                    guard frames.count == link.pictures.count else { continue }
                    rects += frames
                }
                // One rect per line: the pieces PDFKit selects on one line
                // and the formulas on it together.
                var lines: [CGRect] = []
                for rect in rects {
                    if let line = lines.firstIndex(where: { sharesLine($0, rect) }) {
                        lines[line] = lines[line].union(rect)
                    } else {
                        lines.append(rect)
                    }
                }
                if !lines.isEmpty { located.links.append(Placed(target: link.target, rects: lines)) }
            }
            // A note's place: the line its "N." starts.
            for mark in unit.marks where start + mark.offset < read.ranges.count {
                if let line = page.selection(for: read.ranges[start + mark.offset])?.selectionsByLine().first?
                    .bounds(for: page), !line.isEmpty {
                    located.spots.append(Spot(name: noteDestination(mark.note), rect: line))
                }
            }
        }
        let placed = place(units, in: read.text, bounds: { read.bounds(of: $0, on: page) }, breaks: read.breaks)
        for (unit, start) in placed { write(unit, at: start, in: read) }
        let missing = units.filter { unit in
            !unit.pictures.isEmpty && (!unit.links.isEmpty || !unit.marks.isEmpty)
                && !placed.contains { $0.0 == unit }
        }
        guard !missing.isEmpty else { return located }
        let lines = Reading(linesOf: page, reading: read)
        // Every unit again, so a longer one takes its text first; only the
        // missing ones are written.
        for (unit, start) in place(units, in: lines.text, bounds: { lines.bounds(of: $0, on: page) },
                                   breaks: lines.breaks)
        where missing.contains(unit) {
            write(unit, at: start, in: lines)
        }
        return located
    }

    /// Where each of `unit`'s pictures (`Unit.pictures`; the unit placed at
    /// `start` in `read`) is drawn: one of `frames` (the page's pictures,
    /// `pictureFrames`; each taken once, `claimed`), or nil where that is not
    /// certain. The pictures that stand between the same two characters are
    /// found together, from those characters' lines (PDFKit's selections):
    /// on one line, the frames on it between them; at a line break, the
    /// frames that follow the one before on its line, each within half a
    /// line's height of the last, and those that lead up to the one after
    /// on its line, the same way; at the unit's start or end, only the one
    /// side. The count must be the pictures' exactly — never a frame of
    /// something else.
    static func pictureRects(of unit: Unit, at start: Int, read: Reading, page: PDFPage, frames: [CGRect],
                             claimed: inout Set<Int>) -> [CGRect?] {
        var found = [CGRect?](repeating: nil, count: unit.pictures.count)
        func line(_ position: Int) -> CGRect? {
            guard position >= 0, position < read.ranges.count,
                  let line = page.selection(for: read.ranges[position])?.selectionsByLine().first?.bounds(for: page),
                  !line.isEmpty else { return nil }
            return line
        }
        func onLine(_ frame: CGRect, _ line: CGRect) -> Bool {
            frame.midY >= line.minY && frame.midY <= line.maxY
        }
        let tolerance: CGFloat = 1
        var first = 0
        while first < unit.pictures.count {
            let offset = unit.pictures[first]
            var end = first + 1
            while end < unit.pictures.count, unit.pictures[end] == offset { end += 1 }
            defer { first = end }
            let before = offset > 0 ? line(start + offset - 1) : nil
            let after = offset < unit.text.count ? line(start + offset) : nil
            if offset > 0, before == nil { continue }
            if offset < unit.text.count, after == nil { continue }
            let free = frames.indices.filter { !claimed.contains($0) }
            var chosen: [Int] = []
            if let before, let after, sharesLine(before, after) {
                chosen = free.filter { index in
                    let frame = frames[index]
                    return (onLine(frame, before) || onLine(frame, after))
                        && frame.midX > before.midX && frame.midX < after.midX
                }.sorted { frames[$0].minX < frames[$1].minX }
            } else {
                if let before {
                    var x = before.maxX
                    let gap = before.height / 2
                    for index in free.filter({ onLine(frames[$0], before) && frames[$0].midX > before.midX })
                        .sorted(by: { frames[$0].minX < frames[$1].minX }) {
                        let frame = frames[index]
                        guard frame.minX >= x - tolerance, frame.minX - x <= gap else { break }
                        chosen.append(index)
                        x = frame.maxX
                    }
                }
                if let after {
                    var x = after.minX
                    let gap = after.height / 2
                    var leading: [Int] = []
                    for index in free.filter({ onLine(frames[$0], after) && frames[$0].midX < after.midX
                                                   && !chosen.contains($0) })
                        .sorted(by: { frames[$0].maxX > frames[$1].maxX }) {
                        let frame = frames[index]
                        guard frame.maxX <= x + tolerance, x - frame.maxX <= gap else { break }
                        leading.insert(index, at: 0)
                        x = frame.minX
                    }
                    chosen += leading
                }
            }
            guard chosen.count == end - first else { continue }
            for (picture, index) in zip(first..<end, chosen) {
                found[picture] = frames[index]
                claimed.insert(index)
            }
        }
        return found
    }

    /// Whether two rects are on one line: they overlap by more than half
    /// the lower one's height.
    static func sharesLine(_ a: CGRect, _ b: CGRect) -> Bool {
        min(a.maxY, b.maxY) - max(a.minY, b.minY) > min(a.height, b.height) / 2
    }

    /// PDFKit's reading of a page: its characters made comparable, and for
    /// each comparable scalar the UTF-16 range of its character in the page's
    /// string (what `PDFPage.selection(for: NSRange)` takes), its position in
    /// the page's own order (`order`: itself, unless read by lines) and
    /// whether a `Text` can start there (`breaks`: the first scalar of a
    /// character after white space, a line break or nothing — `place` takes
    /// a unit only between two of them, never inside a word: "-mail" is not
    /// in "e-mail").
    struct Reading {
        var text: [Unicode.Scalar] = []
        var ranges: [NSRange] = []
        var order: [Int] = []
        var breaks: [Bool] = []

        init(string: String) {
            var offset = 0
            var afterBreak = true
            for character in string {
                let length = character.utf16.count
                append(character, at: offset, length: length, afterBreak: &afterBreak, position: text.count)
                offset += length
            }
        }

        /// `character`'s comparable scalars at `offset` of the page's string,
        /// the first at page-order `position` (nil: not in the page's order).
        private mutating func append(_ character: Character, at offset: Int, length: Int, afterBreak: inout Bool,
                                     position: Int?) {
            let scalars = PrintedLinks.comparable(character)
            if !scalars.isEmpty, let first = position {
                for (step, scalar) in scalars.enumerated() {
                    order.append(first + step)
                    text.append(scalar)
                    ranges.append(NSRange(location: offset, length: length))
                    breaks.append(step == 0 && afterBreak)
                }
                afterBreak = false
            } else if character.isWhitespace || character.isNewline {
                afterBreak = true
            }
        }

        /// `page`'s lines (PDFKit's) in the order of their places: top to
        /// bottom, the pieces of one line (`sharesLine`) left to right — the
        /// characters `reading` (the page's order) holds, each with its
        /// place there.
        init(linesOf page: PDFPage, reading: Reading) {
            guard let all = page.selection(for: page.bounds(for: .mediaBox)) else { return }
            let lines = all.selectionsByLine().map { ($0, $0.bounds(for: page)) }.filter { !$0.1.isEmpty }
            var rows: [[(PDFSelection, CGRect)]] = []
            for line in lines.sorted(by: { $0.1.maxY > $1.1.maxY }) {
                if let last = rows.last?.first, PrintedLinks.sharesLine(last.1, line.1) {
                    rows[rows.count - 1].append(line)
                } else {
                    rows.append([line])
                }
            }
            var first: [Int: Int] = [:]   // a character's location -> its first scalar's position in `reading`
            for (position, range) in reading.ranges.enumerated().reversed() { first[range.location] = position }
            let string = (page.string ?? "") as NSString
            for row in rows {
                for (line, _) in row.sorted(by: { $0.1.minX < $1.1.minX }) {
                    for index in 0..<line.numberOfTextRanges(on: page) {
                        let range = line.range(at: index, on: page)
                        guard range.location != NSNotFound, NSMaxRange(range) <= string.length else { continue }
                        var offset = range.location
                        var afterBreak = true   // a piece starts where a `Text` can
                        for character in string.substring(with: range) {
                            let length = character.utf16.count
                            append(character, at: offset, length: length, afterBreak: &afterBreak, position: first[offset])
                            offset += length
                        }
                    }
                }
            }
        }

        /// The selections of `positions`: one per run of them that is one
        /// run in the page's own order too.
        func pieces(of positions: Range<Int>, on page: PDFPage) -> [PDFSelection] {
            guard !positions.isEmpty, positions.upperBound <= ranges.count else { return [] }
            var pieces: [PDFSelection] = []
            var start = positions.lowerBound
            for position in positions {
                let next = position + 1
                guard next == positions.upperBound || order[next] != order[position] + 1 else { continue }
                let first = ranges[start], last = ranges[position]
                if let piece = page.selection(for: NSRange(location: first.location,
                                                           length: NSMaxRange(last) - first.location)) {
                    pieces.append(piece)
                }
                start = next
            }
            return pieces
        }

        /// Where `positions` are drawn: their pieces' bounds together.
        func bounds(of positions: Range<Int>, on page: PDFPage) -> CGRect? {
            let rects = pieces(of: positions, on: page).map { $0.bounds(for: page) }
            return rects.isEmpty ? nil : rects.dropFirst().reduce(rects[0]) { $0.union($1) }
        }
    }

    /// Where each unit with links starts in `text`. The order PDFKit reads
    /// units in is never assumed (a table's cells): units are placed longest
    /// first, each on the occurrences of its whole text that no longer unit
    /// took. Units that share a text are placed
    /// - when they are the same (same links: which goes where cannot
    ///   matter), on as many occurrences as there are, never more than units
    ///   (fewer: a page of a table draws some of its rows);
    /// - else only when the text is found exactly as often as they are: by
    ///   reading order, the units' (`Unit.order`) paired with the
    ///   occurrences' on the page (`bounds`, `readingOrder`) — "[docs](a)"
    ///   and "[docs](b)" in two rows of a table.
    /// Anything else leaves the order open and none of them is placed — so
    /// does a text found at two places that overlap. Every occurrence is
    /// taken either way, so no shorter unit lands inside it.
    ///
    /// What makes a link's rect its own: within a unit a link is placed by
    /// its offset in the unit, never looked for by its words; and a unit is
    /// placed only where its whole text is the one way the page's free text
    /// holds it — from a break to a break (`breaks`, the reading's: a `Text`
    /// starts and ends at one, so a unit is never found inside a word of
    /// another text), no second occurrence, overlapping or not (a second
    /// one leaves it unplaced: no annotation, never a wrong one). The rest
    /// rests on the units being the drawn `Text`s (`units(of:)`, pinned
    /// kind by kind). Every unit is found in ONE walk over
    /// `text` (`Matcher`), whatever the units share: the work grows with the
    /// text and the units' length, never with their product
    /// (`placeWork`; F3 of the rev-pl review: 2 400 lines that start alike
    /// cost 4 s through a three-scalar index).
    static func place(_ units: [Unit], in text: [Unicode.Scalar],
                      bounds: ((Range<Int>) -> CGRect?)? = nil, breaks: [Bool]? = nil) -> [(Unit, Int)] {
        var taken = [Bool](repeating: false, count: text.count)
        var groups: [[Unicode.Scalar]: [Unit]] = [:]
        for unit in units where !unit.text.isEmpty { groups[unit.text, default: []].append(unit) }
        var result: [(Unit, Int)] = []
        // Longest first; one length in the units' order (the texts are not
        // compared: units that start alike cost no more to sort).
        let longestFirst = groups.sorted { a, b in
            if a.key.count != b.key.count { return a.key.count > b.key.count }
            let (first, second) = (a.value.map(\.order).min() ?? 0, b.value.map(\.order).min() ?? 0)
            return first != second ? first < second : a.key.lexicographicallyPrecedes(b.key) { $0.value < $1.value }
        }
        var work = 0
        var occurrences = [[Int]](repeating: [], count: longestFirst.count)
        Matcher(longestFirst.map(\.key), work: &work).scan(text, work: &work) { needle, start in
            let end = start + longestFirst[needle].key.count
            if let breaks, !(breaks[start] && (end == text.count || breaks[end])) { return }
            occurrences[needle].append(start)
        }
        defer {
            #if DEBUG
            placeWork.record(work)
            #endif
        }
        for (index, (needle, group)) in longestFirst.enumerated() {
            // Free occurrences, left to right. Two that overlap leave it
            // open where the text is ("docs | docs docs": the cell "docs
            // docs" is at the second "docs" or across both cells): none of
            // the group is placed, and both are taken.
            var starts: [Int] = []
            var overlaps = false
            for start in occurrences[index] {
                work += needle.count
                guard !taken[start..<(start + needle.count)].contains(true) else { continue }
                if let last = starts.last, start < last + needle.count { overlaps = true }
                starts.append(start)
            }
            for start in starts {
                for position in start..<(start + needle.count) { taken[position] = true }
            }
            if overlaps { continue }
            // A unit is placed for its links and its notes' places.
            let first = group[0]
            if group.allSatisfy({ $0.links == first.links && $0.marks == first.marks }) {
                guard !first.links.isEmpty || !first.marks.isEmpty, starts.count <= group.count else { continue }
                for start in starts { result.append((first, start)) }
                continue
            }
            let rects = starts.compactMap { bounds?($0..<($0 + needle.count)) }
            guard starts.count == group.count, rects.count == starts.count else { continue }
            let byOrder = group.sorted { $0.order < $1.order }
            for (unit, occurrence) in zip(byOrder, readingOrder(rects)) where !unit.links.isEmpty || !unit.marks.isEmpty {
                result.append((unit, starts[occurrence]))
            }
        }
        return result
    }

    /// Every occurrence of every needle in one text, in one walk
    /// (Aho–Corasick): the needles' trie with each node's longest proper
    /// suffix that is also a path (`fail`) and the nearest such suffix that
    /// ends a needle (`output`). Building costs the needles' length, the walk
    /// the text's length (each fail step is paid for by a step forward) plus
    /// one step per occurrence. `work` counts every step.
    struct Matcher {
        private var next: [UInt64: Int32] = [:]
        private var fail: [Int32] = [0]
        private var needleAt: [Int32] = [-1]
        private var output: [Int32] = [0]
        private let lengths: [Int]

        private static func key(_ node: Int32, _ scalar: UInt32) -> UInt64 {
            UInt64(UInt32(bitPattern: node)) << 32 | UInt64(scalar)
        }

        /// `needles`: distinct texts.
        init(_ needles: [[Unicode.Scalar]], work: inout Int) {
            lengths = needles.map(\.count)
            var parent: [Int32] = [0], via: [UInt32] = [0], depth: [Int] = [0]
            for (index, needle) in needles.enumerated() {
                var node: Int32 = 0
                for scalar in needle {
                    work += 1
                    let key = Self.key(node, scalar.value)
                    if let child = next[key] {
                        node = child
                        continue
                    }
                    let child = Int32(fail.count)
                    next[key] = child
                    fail.append(0)
                    needleAt.append(-1)
                    output.append(0)
                    parent.append(node)
                    via.append(scalar.value)
                    depth.append(depth[Int(node)] + 1)
                    node = child
                }
                needleAt[Int(node)] = Int32(index)
            }
            // The links by depth: a node's parent's is known before its own.
            var byDepth = [[Int32]](repeating: [], count: (depth.max() ?? 0) + 1)
            for node in 1..<fail.count { byDepth[depth[node]].append(Int32(node)) }
            for level in byDepth {
                for node in level.map(Int.init) {
                    if parent[node] != 0 {
                        var suffix = fail[Int(parent[node])]
                        while true {
                            work += 1
                            if let target = next[Self.key(suffix, via[node])] {
                                fail[node] = target
                                break
                            }
                            if suffix == 0 { break }
                            suffix = fail[Int(suffix)]
                        }
                    }
                    let suffix = Int(fail[node])
                    output[node] = needleAt[suffix] >= 0 ? Int32(suffix) : output[suffix]
                }
            }
        }

        /// Calls `found(needle, start)` for every occurrence, by its end.
        func scan(_ text: [Unicode.Scalar], work: inout Int, _ found: (Int, Int) -> Void) {
            var node: Int32 = 0
            for (position, scalar) in text.enumerated() {
                while true {
                    work += 1
                    if let target = next[Self.key(node, scalar.value)] {
                        node = target
                        break
                    }
                    if node == 0 { break }
                    node = fail[Int(node)]
                }
                var hit = needleAt[Int(node)] >= 0 ? node : output[Int(node)]
                while hit != 0 {
                    work += 1
                    let needle = Int(needleAt[Int(hit)])
                    found(needle, position - lengths[needle] + 1)
                    hit = output[Int(hit)]
                }
            }
        }
    }

    /// Finds every occurrence of a needle in one text, through an index of
    /// the text's three-scalar prefixes: a picture's placeholder words (a
    /// handful per block; units go through `Matcher`).
    struct Finder {
        private let text: [Unicode.Scalar]
        private var index: [Key: [Int]] = [:]

        private struct Key: Hashable {
            let a: UInt32, b: UInt32, c: UInt32
        }

        init(_ text: [Unicode.Scalar]) {
            self.text = text
            if text.count >= 3 {
                for start in 0...(text.count - 3) {
                    index[Key(a: text[start].value, b: text[start + 1].value, c: text[start + 2].value),
                          default: []].append(start)
                }
            }
        }

        func occurrences(of needle: [Unicode.Scalar]) -> [Int] {
            guard !needle.isEmpty, needle.count <= text.count else { return [] }
            let candidates: [Int]
            if needle.count >= 3 {
                candidates = index[Key(a: needle[0].value, b: needle[1].value, c: needle[2].value)] ?? []
            } else {
                candidates = Array(0...(text.count - needle.count))
            }
            return candidates.filter { start in
                start + needle.count <= text.count && text[start..<(start + needle.count)].elementsEqual(needle)
            }
        }
    }

    /// The indices of `rects` (PDF space: y up) in reading order: rows top
    /// to bottom — a row is the rects that overlap vertically, so cells of
    /// one table row stay together however each is aligned in it — and
    /// left to right within a row.
    static func readingOrder(_ rects: [CGRect]) -> [Int] {
        let byTop = rects.indices.sorted { rects[$0].maxY > rects[$1].maxY }
        var rows: [(band: CGRect, members: [Int])] = []
        for index in byTop {
            let rect = rects[index]
            if let last = rows.last, rect.maxY > last.band.minY, rect.minY < last.band.maxY {
                rows[rows.count - 1].band = last.band.union(rect)
                rows[rows.count - 1].members.append(index)
            } else {
                rows.append((rect, [index]))
            }
        }
        return rows.flatMap { row in row.members.sorted { rects[$0].minX < rects[$1].minX } }
    }

    // MARK: - On the page

    /// The part of a link's rect a page shows: the rect moved to the page
    /// (`offset`) and cut to the slice the page draws (`clip`). A line of
    /// text: nil when the slice shows less than half of it (the cut draws a
    /// strip of the next page's first line too; that line is the next
    /// page's). A picture: whatever part of it the page shows.
    static func visible(_ rect: CGRect, offset: CGPoint, clip: CGRect, isPicture: Bool = false) -> CGRect? {
        let moved = rect.offsetBy(dx: offset.x, dy: offset.y)
        let shown = moved.intersection(clip)
        guard !shown.isNull, shown.height > 0, isPicture || shown.height >= moved.height / 2 else { return nil }
        return shown
    }

    /// A named destination's name for the block with `id`.
    static func destinationName(_ id: String) -> String { "qmd-block-\(id)" }
    /// For note N's first line in the footnote list.
    static func noteDestination(_ note: Int) -> String { "qmd-note-\(note)" }
    /// For the first printed reference to note N.
    static func referenceDestination(_ note: Int) -> String { "qmd-ref-\(note)" }

    /// The destination a jump to `target` names; nil for a web address.
    static func destination(of target: PrintedLinkTarget) -> String? {
        switch target {
        case .web: return nil
        case .block(let id): return destinationName(id)
        case .note(let note): return noteDestination(note)
        case .reference(let note): return referenceDestination(note)
        }
    }

    /// Writes `links`, read from a block drawn at `offset` on the current
    /// page, as link annotations: the part of each line the page's slice
    /// (`clip`) shows. A link broken across pages is annotated on each.
    static func annotate(_ links: [Placed], in context: CGContext, offset: CGPoint, clip: CGRect) {
        for link in links {
            for rect in link.rects {
                guard let shown = visible(rect, offset: offset, clip: clip, isPicture: link.isPicture) else { continue }
                if case .web(let url) = link.target {
                    context.setURL(url as CFURL, for: shown)
                } else if let name = destination(of: link.target) {
                    context.setDestination(name as CFString, for: shown)
                }
            }
        }
    }

    /// Writes the `spots` of a block drawn at `offset` that the page's slice
    /// (`clip`) shows — a line is the page's that shows at least half of it,
    /// as for a link — each name once (`written`): the page opens with the
    /// line `PDFOutlineWriter.headroom` below its top, as a heading's
    /// bookmark does.
    static func writeSpots(_ spots: [Spot], in context: CGContext, offset: CGPoint, clip: CGRect,
                           pageHeight: CGFloat, written: inout Set<String>) {
        for spot in spots where !written.contains(spot.name) {
            guard let shown = visible(spot.rect, offset: offset, clip: clip) else { continue }
            written.insert(spot.name)
            context.addDestination(spot.name as CFString,
                                   at: CGPoint(x: 0, y: min(pageHeight, shown.maxY + PDFOutlineWriter.headroom)))
        }
    }

    #if DEBUG
    /// Unit tests only: the blocks whose text was read for links (`units`),
    /// the scratch pages drawn to find them (`locate`) and the headings' ids
    /// built for jumps (`Anchors`) — none for an export without links.
    static let unitsRead = PrintedLayout.Count()
    static let scratches = PrintedLayout.Count()
    static let anchorsBuilt = PrintedLayout.Count()
    /// The steps `place` takes (`Matcher`'s, and each occurrence checked).
    static let placeWork = PrintedLayout.Count()
    #endif
}

/// The links of one export (`ExportOptions.links`), found before any page
/// is drawn: what each block that draws a link draws, by its index in the
/// export's blocks, and every named destination a jump goes to, with the
/// block that writes it. The one-pass export draws a page as soon as it is
/// final (`PDFExportManager`), and a named destination is written while its
/// page is open: so the destinations are known first — a jump back to a page
/// already drawn finds its destination there. The links point at the NAME,
/// which CoreGraphics resolves when the PDF is closed (as the outline is
/// written at the end): a jump forward to a page not drawn yet works the
/// same way. Every block is printed (a block whose size cannot be had fails
/// the export), and a block writes each destination it owns where it finds
/// it or, when it cannot, at its own top: every jump lands.
struct PrintedLinkPlan {
    /// By the block's id (`MarkdownBlock.id`), only for blocks that draw a
    /// link or write a destination — never by an index: the page loop counts
    /// its blocks as measured, the plan as given.
    private(set) var blocks: [String: PrintedLinks.BlockLinks] = [:]
    /// The ids (`MarkdownBlock.id`) of the blocks a jump goes to (their
    /// tops: `destinationName`).
    private(set) var jumpTargets: Set<String> = []

    init(blocks: [MarkdownBlock], renderer: MarkdownRenderer, documentURL: URL?) {
        // A document no block of which can draw a link (`mayHaveLinks`)
        // builds nothing — not even its headings' ids (`Anchors`).
        let documentPath = documentURL?.standardizedFileURL.path
        guard blocks.contains(where: { PrintedLinks.mayHaveLinks($0, documentPath: documentPath) }) else { return }
        let anchors = PrintedLinks.Anchors(blocks: blocks, renderer: renderer, documentURL: documentURL)
        var found: [Int: PrintedLinks.BlockLinks] = [:]
        var referenced: Set<Int> = []          // notes a reference jumps to
        var backTo: Set<Int> = []              // notes a `#fnref:N` link jumps back from
        var firstReference: [Int: Int] = [:]   // note -> the first block that draws a reference to it
        for (index, block) in blocks.enumerated() {
            guard let links = PrintedLinks.links(of: block, renderer: renderer, anchors: anchors) else { continue }
            found[index] = links
            for target in links.units.flatMap({ $0.links.map(\.target) }) + links.pictures.compactMap({ $0 }) {
                switch target {
                case .web: break
                case .block(let id): jumpTargets.insert(id)
                case .note(let note):
                    referenced.insert(note)
                    if firstReference[note] == nil { firstReference[note] = index }
                case .reference(let note): backTo.insert(note)
                }
            }
        }
        // A jump back to a reference that no block draws has nowhere to go.
        let unreached = backTo.subtracting(firstReference.keys)
        for (index, var links) in found {
            for unit in links.units.indices {
                links.units[unit].links.removeAll {
                    if case .reference(let note) = $0.target { return unreached.contains(note) }
                    return false
                }
                // A note's place only where a reference jumps to it.
                links.units[unit].marks.removeAll { !referenced.contains($0.note) }
            }
            links.pictures = links.pictures.map { target in
                if case .reference(let note)? = target, unreached.contains(note) { return nil }
                return target
            }
            if blocks[index].isFootnoteList, case .text(let list) = blocks[index].content {
                for (note, _) in list.runs[FootnoteNoteAttribute.self] {
                    if let note, referenced.contains(note) {
                        links.destinations.insert(PrintedLinks.noteDestination(note))
                    }
                }
            }
            links.firstReferences = Set(backTo.subtracting(unreached).filter { firstReference[$0] == index })
            links.destinations.formUnion(links.firstReferences.map(PrintedLinks.referenceDestination))
            if links.isNeeded { self.blocks[blocks[index].id] = links }
        }
    }
}
