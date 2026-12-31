import AppKit
import PDFKit
import SwiftUI

// MARK: - Links in Export as PDF (v1.17)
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
// reads that page's characters back (`locate`). A block with formulas has
// been drawn on a scratch page already, to find them (`PrintedFormula`): its
// links are read from that page (`locate(_:on:)`), never from a second one.
// Every `Text` the block draws is a `Unit`; a unit is found by its whole
// text, so a link is placed by its offset in that text — the third "docs" of
// a paragraph is the third, never the first plain one. A formula in link
// text (its placeholder, the formula drawn over it: `PrintedFormula`) and
// an emoji are pictures with no characters: a frame is read from the same
// scratch page (`pictureFrames`) between the characters around it
// (`pictureRects`), and the link's rect on that line takes it in. What
// cannot be placed with certainty gets NO annotation, never a wrong one: a
// unit the block draws more than once with different links, a unit whose
// drawn text is not the one listed here (a formula SwiftMath cannot typeset
// prints its source), a link one of whose formulas is not found exactly.
//
// A link whose text is only a formula needs no words (1.19): the formula is
// registered with its link's address when it is laid out and found by its
// drawing (`PrintedScratchPage.linkedFormulas`), so a `Text` that holds
// nothing else — a table cell — has its link too (`formulaLinks`).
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
        /// The HTML anchors (v1.18, `HTMLAnchors`), with the headings.
        let htmlAnchors: [HTMLAnchors.Anchor]
        let firstBlockID: String?
        /// The numbers of the notes the footnote list prints.
        let notes: Set<Int>
        /// The document's own path (standardized), nil for an untitled one.
        let documentPath: String?
        /// The TextBundle whose text file the document is
        /// (`PrintedLinks.bundlePath(ofTextFileAt:)`), nil otherwise: a link
        /// to the bundle is this document too, as in the window.
        let bundlePath: String?

        init(blocks: [MarkdownBlock], renderer: MarkdownRenderer, documentURL: URL? = nil) {
            self.init(blocks: blocks, renderer: renderer, documentPath: documentURL?.standardizedFileURL.path,
                      bundlePath: PrintedLinks.bundlePath(ofTextFileAt: documentURL))
        }

        init(blocks: [MarkdownBlock], renderer: MarkdownRenderer, documentPath: String?, bundlePath: String?) {
            #if DEBUG
            PrintedLinks.anchorsBuilt.record()
            #endif
            let targets = HeadingAnchors.targets(of: blocks, renderer: renderer)
            headings = targets.headings
            htmlAnchors = targets.anchors
            firstBlockID = blocks.first?.id
            var notes: Set<Int> = []
            for block in blocks where block.isFootnoteList {
                guard case .text(let list) = block.content else { continue }
                for (number, _) in list.runs[FootnoteNoteAttribute.self] {
                    if let number { notes.insert(number) }
                }
            }
            self.notes = notes
            self.documentPath = documentPath
            self.bundlePath = bundlePath
        }
    }

    /// The bundle's path (standardized) when `documentURL` is the text file
    /// a TextBundle's rule picks at its top level (`TextBundle.textFileName(among:)`,
    /// one listing), else nil. Print and Export as PDF are handed the TEXT
    /// FILE (the disk side of `DocumentLocation`), the window knows the
    /// bundle as the document's identity: with this a link to the bundle
    /// (`../X.textbundle#h` from its text, `X.textbundle#h` by its path)
    /// jumps in the PDF as it does in the window. One
    /// difference stays, by what the export is handed: a `text.md` opened on
    /// its own from inside a bundle counts the bundle as itself here, while
    /// the window opens the bundle.
    static func bundlePath(ofTextFileAt documentURL: URL?) -> String? {
        guard let file = documentURL?.standardizedFileURL else { return nil }
        let bundle = file.deletingLastPathComponent()
        guard TextBundle.isTextBundle(bundle), let top = TextBundle.textFileCandidates(of: bundle),
              TextBundle.textFileName(among: top.candidates) == file.lastPathComponent else { return nil }
        return bundle.path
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
                case .heading, .anchor: return nil   // never a fragment's
                }
            }
            switch HeadingAnchors.target(forFragment: fragment, in: anchors.headings, anchors: anchors.htmlAnchors) {
            case .heading(let id): return .block(id)
            // An HTML anchor (v1.18): the top of the block that holds it,
            // or of the block it stands right before.
            case .anchor(let anchor): return .block(anchor.blockId)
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
        sameDocumentFragment(of: url, documentPath: anchors.documentPath, bundlePath: anchors.bundlePath)
    }

    /// `sameDocumentFragment(of:anchors:)` for the document at
    /// `documentPath` (standardized), known also as `bundlePath` when it is
    /// a TextBundle's text file (`bundlePath(ofTextFileAt:)`).
    static func sameDocumentFragment(of url: URL, documentPath: String?, bundlePath: String? = nil) -> String? {
        guard let documentPath, let fragment = url.fragment(percentEncoded: false),
              url.scheme == nil || url.scheme?.lowercased() == "file" else { return nil }
        let folder = URL(fileURLWithPath: documentPath).deletingLastPathComponent()
        let resolved = (url.path.hasPrefix("/") ? URL(fileURLWithPath: url.path)
            : folder.appendingPathComponent(url.path)).standardizedFileURL.path
        return resolved == documentPath || (bundlePath != nil && resolved == bundlePath) ? fragment : nil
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
            /// The address of a link with no words that holds a formula: its
            /// formulas on the page carry the same (`formulaLinks`).
            var formula: URL? = nil
        }
        /// Where note `note` starts in `text` (the footnote list's "N."):
        /// its destination's place. `heading`: a quote's heading starts
        /// there instead (1.17, its id, `QuotedHeadings`; `note` 0) — the
        /// place of its destination, which a link to it and its bookmark go
        /// to.
        struct Mark: Equatable {
            let offset: Int
            let note: Int
            var heading: String? = nil

            /// The named destination written where it is found.
            var destination: String { heading.map(PrintedLinks.destinationName) ?? PrintedLinks.noteDestination(note) }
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
        /// The marker drawn right of it (an item of a list drawn from the
        /// right edge, #83), which PDFKit reads anywhere: before the text,
        /// after it, at the page's end. Not in `text`; the lines a place is
        /// on must hold it (`standsByItsMarker`).
        var marker: [Unicode.Scalar] = []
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
    /// lone `@` or `@team` are no way in.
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
    static func mayBeTarget(_ url: URL, documentPath: String?, bundlePath: String? = nil) -> Bool {
        if HTMLBlockSyntax.toggledContainer(url) != nil { return false }
        if HeadingAnchors.inDocumentFragment(of: url) != nil { return true }
        if sameDocumentFragment(of: url, documentPath: documentPath, bundlePath: bundlePath) != nil { return true }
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
    static func mayHaveLinks(_ block: MarkdownBlock, documentPath: String? = nil, bundlePath: String? = nil) -> Bool {
        func mayBe(_ link: URL?) -> Bool {
            link.map { mayBeTarget($0, documentPath: documentPath, bundlePath: bundlePath) } ?? false
        }
        switch block.content {
        case .text(let attributed):
            return block.isFootnoteList
                || attributed.runs[\.link].contains { mayBe($0.0) }
        case .heading(_, let title, _):
            return mayLink(title)
        case .blockquote(let content, _), .alert(_, let content):
            return mayLink(content)
        case .table(let headers, let rows, _, _):
            return headers.contains(where: mayLink) || rows.contains { $0.contains(where: mayLink) }
        case .image(_, _, _, let link):
            return mayBe(link)
        case .imageRow(let images):
            // A picture's link, a link in a caption under it (O28).
            return images.contains { image in
                mayBe(image.link) || (image.caption?.text.runs[\.link].contains { mayBe($0.0) } ?? false)
            }
        case .codeBlock, .mathBlock, .mermaidDiagram, .svgImage:
            return false
        }
    }

    /// Whether `block` is a quote or an alert whose body may hold a heading
    /// (`QuotedHeadings.mayHoldHeading`, a byte scan): its headings are
    /// destinations (1.17) — of a link and of their bookmarks.
    static func mayHoldQuotedHeading(_ block: MarkdownBlock) -> Bool {
        switch block.content {
        case .blockquote(let content, _), .alert(_, let content): return QuotedHeadings.mayHoldHeading(content)
        default: return false
        }
    }

    /// `block`'s text units and pictures; nil when it draws no link and no
    /// note.
    static func links(of block: MarkdownBlock, renderer: MarkdownRenderer, anchors: Anchors) -> BlockLinks? {
        guard mayHaveLinks(block, documentPath: anchors.documentPath, bundlePath: anchors.bundlePath)
                || mayHoldQuotedHeading(block) else { return nil }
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
        var markers: [AttributedString] = []
        switch block.content {
        case .text(let attributed):
            if block.opensContainer != nil {
                strings = [(HTMLBlockSyntax.removingToggleLinks(attributed), nil)]
            } else if BlockTextConverter.containsDisplayMath(attributed) {
                // `PrintableTextWithFormulas` (the footnote list with display
                // formulas): its runs of text lines, each formula a view of
                // its own with no characters.
                strings = PrintedText.formulaPieces(of: attributed).compactMap { piece in
                    if case .text(let lines) = piece { return (lines, nil) }
                    return nil
                }
            } else if let paragraphs = PrintedText.turnedParagraphs(of: attributed) {
                strings = paragraphs.map { ($0.text, nil) }
                markers = paragraphs.map(\.marker)
            } else {
                strings = [(attributed, nil)]
            }
        case .heading(let level, let title, _):
            strings = [(renderer.renderHeader(title, level: level), nil)]
        case .blockquote(let content, _), .alert(_, let content):
            // What `PrintableBlockquoteView` and `PrintableAlertView` draw:
            // `printedQuotedBody`'s lines — list markers, counted numbers and
            // boxes as printed, never the source's `-`, `1.` or `[ ]` (else
            // `- [mail](…)` was looked for as "-mail" and
            // found inside "e-mail") — consecutive lines one `Text`
            // (`PrintedText.quoteRuns`); an alert's title first, a `Text` of
            // its own (a body `[Note](…)` is then the second "Note", by
            // reading order — not "Note" twice, left unplaced).
            // A fenced block's code (1.17) is the `Text` of its printed code
            // box (`PrintedQuotedCodeBlock`, no label): a unit with no link,
            // so a link's words that its code holds too are told apart by
            // reading order, never left unplaced or placed in the code.
            var title: [(AttributedString, Unit.Band?)] = []
            if case .alert(let kind, _) = block.content { title = [(AttributedString(kind.title), nil)] }
            // A table (v1.18) is its cells, each a unit, in the order the
            // printed table reads them (`PrintedQuotedTable`), as a table
            // block's below — no band: a quote is never cut between rows.
            strings = title + PrintedText.quoteRuns(renderer.printedQuotedBody(content)).flatMap {
                line -> [(AttributedString, Unit.Band?)] in
                switch line {
                case .text(let text), .heading(let text, _): return [(text, nil)]
                case .code(let code, _, _): return [(AttributedString(code), nil)]
                case .table(let headers, let rows, _, _, _):
                    let showsHeader = headers.contains { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
                    return ((showsHeader ? headers : []) + rows.flatMap { $0 })
                        .map { (renderer.renderInline($0), nil) }
                case .blank, .formula: return []
                }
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
        case .imageRow(let images):
            // The captions under the pictures (O28), each the `Text` of its
            // printed paragraph (`PrintableImageRowView`), in reading order.
            strings = images.compactMap { image in image.caption.map { ($0.text, nil) } }
        case .codeBlock, .image, .mathBlock, .mermaidDiagram, .svgImage:
            strings = []
        }
        let units = strings.enumerated().map { index, string in
            var unit = unit(of: string.0, anchors: anchors, marksNotes: block.isFootnoteList,
                            headingsOf: mayHoldQuotedHeading(block) ? block.id : nil)
            unit.band = string.1
            unit.order = index
            if index < markers.count {
                unit.marker = markers[index].characters.flatMap(comparable).filter { $0.properties.generalCategory != .format }
            }
            // A unit holding right-to-left script keeps no link (a recorded
            // limit): PDFKit reads such a line in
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
    /// "N." starts (`FootnoteNoteAttribute`). `headingsOf`: the id of the
    /// quote or alert the text is of — where each of its headings starts
    /// (`QuotedHeadingAttribute`, 1.17).
    static func unit(of attributed: AttributedString, anchors: Anchors, marksNotes: Bool = false,
                     headingsOf quote: String? = nil) -> Unit {
        var unit = Unit()
        var open: (url: URL, start: Int, firstPicture: Int, holdsFormula: Bool)?
        func close() {
            if let link = open, link.start < unit.text.count || link.firstPicture < unit.pictures.count,
               let target = target(of: link.url, anchors: anchors) {
                unit.links.append(Unit.Link(range: link.start..<unit.text.count, target: target,
                                            pictures: link.firstPicture..<unit.pictures.count,
                                            formula: link.holdsFormula && link.start == unit.text.count ? link.url : nil))
            }
            open = nil
        }
        func enter(_ url: URL?) {
            if url != open?.url { close() }
            if let url, open == nil { open = (url, unit.text.count, unit.pictures.count, false) }
        }
        var index = attributed.startIndex
        for piece in InlineMathSegmenter.pieces(of: attributed) {
            guard let end = attributed.characters.index(index, offsetBy: piece.length,
                                                        limitedBy: attributed.endIndex) else { break }
            if case .math = piece.segment {
                // One picture, in the link of its first run (`PrintableMath.text`).
                enter(attributed[index..<end].runs.first?.link)
                open?.holdsFormula = true
                unit.pictures.append(unit.text.count)
                index = end
                continue
            }
            for run in attributed[index..<end].runs {
                if marksNotes, let note = run[FootnoteNoteAttribute.self], anchors.notes.contains(note),
                   !unit.marks.contains(where: { $0.note == note }) {
                    unit.marks.append(Unit.Mark(offset: unit.text.count, note: note))
                }
                if let quote, let index = run[QuotedHeadingAttribute.self] {
                    let id = QuotedHeadings.id(block: quote, index: index)
                    if !unit.marks.contains(where: { $0.heading == id }) {
                        unit.marks.append(Unit.Mark(offset: unit.text.count, note: 0, heading: id))
                    }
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

    /// A character as it is compared with PDFKit's reading of the page —
    /// both sides, units and page, go through this one fold, so a link's
    /// offset in its unit is counted in folded scalars on both:
    /// - compatibility-composed (NFKC): PDFKit reads a CJK ideograph back as
    ///   the Kangxi radical that shares its glyph (大 as U+2F24 ⼤, 文 as
    ///   U+2F42; 19 of 48 characters of a Japanese and
    ///   Chinese sample), and a ligature, a full-width form or ½ as either
    ///   form;
    /// - then each CJK radical or stroke to its equivalent unified ideograph
    ///   (`equivalentIdeographs`): NFKC leaves the CJK Radicals Supplement
    ///   (民 read as U+2EA0 ⺠);
    /// - nothing for what a PDF's text does not reliably hold — white space
    ///   and line breaks (wrapping makes and drops them), invisible format
    ///   characters, and emoji (drawn as pictures, so not text).
    /// ASCII folds to itself: no Foundation call for it.
    static func comparable(_ character: Character) -> [Unicode.Scalar] {
        if character.isWhitespace || character.isNewline { return [] }
        if character.isASCII, let scalar = character.unicodeScalars.first { return [scalar] }
        if isEmojiPicture(character) { return [] }
        return String(character).precomposedStringWithCompatibilityMapping.unicodeScalars.compactMap { scalar in
            guard !invisible.contains(scalar.value), !scalar.properties.isWhitespace else { return nil }
            return equivalentIdeographs[scalar.value].flatMap(Unicode.Scalar.init) ?? scalar
        }
    }

    /// Unicode's Equivalent_Unified_Ideograph property: each CJK radical
    /// (Kangxi Radicals, CJK Radicals Supplement) and CJK stroke that has a
    /// visually identical or near-identical unified ideograph, to that
    /// ideograph. Data: EquivalentUnifiedIdeograph-18.0.0.txt (Unicode 18.0.0,
    /// dated 2026-02-03, https://www.unicode.org/Public/UCD/latest/ucd/), its
    /// ranges written out, pairs in code point order (348 of them). Typed in
    /// full so the literal costs the compiler nothing to infer.
    static let equivalentIdeographs: [UInt32: UInt32] = {
        let pairs: [UInt32] = [
            0x2E81, 0x5382, 0x2E82, 0x4E5B, 0x2E83, 0x4E5A, 0x2E84, 0x4E59, 0x2E85, 0x4EBB, 0x2E86, 0x5182,
            0x2E87, 0x20628, 0x2E88, 0x5200, 0x2E89, 0x5202, 0x2E8A, 0x535C, 0x2E8B, 0x353E, 0x2E8C, 0x5C0F,
            0x2E8D, 0x5C0F, 0x2E8E, 0x5140, 0x2E8F, 0x5C23, 0x2E90, 0x5C22, 0x2E91, 0x21BC2, 0x2E92, 0x5DF3,
            0x2E93, 0x5E7A, 0x2E94, 0x5F51, 0x2E95, 0x2B739, 0x2E96, 0x5FC4, 0x2E97, 0x5FC3, 0x2E98, 0x624C,
            0x2E99, 0x6535, 0x2E9B, 0x65E1, 0x2E9C, 0x65E5, 0x2E9D, 0x6708, 0x2E9E, 0x6B7A, 0x2E9F, 0x6BCD,
            0x2EA0, 0x6C11, 0x2EA1, 0x6C35, 0x2EA2, 0x6C3A, 0x2EA3, 0x706C, 0x2EA4, 0x722B, 0x2EA5, 0x722B,
            0x2EA6, 0x4E2C, 0x2EA7, 0x725B, 0x2EA8, 0x72AD, 0x2EA9, 0x738B, 0x2EAA, 0x24D14, 0x2EAB, 0x76EE,
            0x2EAC, 0x793A, 0x2EAD, 0x793B, 0x2EAE, 0x25AD7, 0x2EAF, 0x7CF9, 0x2EB0, 0x7E9F, 0x2EB1, 0x7F53,
            0x2EB2, 0x7F52, 0x2EB3, 0x34C1, 0x2EB4, 0x5197, 0x2EB5, 0x2626B, 0x2EB6, 0x7F8A, 0x2EB7, 0x2634C,
            0x2EB8, 0x2634B, 0x2EB9, 0x8002, 0x2EBA, 0x8080, 0x2EBB, 0x807F, 0x2EBC, 0x8089, 0x2EBD, 0x26951,
            0x2EBE, 0x8279, 0x2EBF, 0x8279, 0x2EC0, 0x8279, 0x2EC1, 0x864E, 0x2EC2, 0x8864, 0x2EC3, 0x8980,
            0x2EC4, 0x897F, 0x2EC5, 0x89C1, 0x2EC6, 0x89D2, 0x2EC7, 0x278B2, 0x2EC8, 0x8BA0, 0x2EC9, 0x8D1D,
            0x2ECA, 0x27FB7, 0x2ECB, 0x8F66, 0x2ECC, 0x8FB6, 0x2ECD, 0x8FB6, 0x2ECE, 0x8FB6, 0x2ECF, 0x9091,
            0x2ED0, 0x9485, 0x2ED1, 0x9577, 0x2ED2, 0x9578, 0x2ED3, 0x957F, 0x2ED4, 0x95E8, 0x2ED5, 0x28E0F,
            0x2ED6, 0x961D, 0x2ED7, 0x96E8, 0x2ED8, 0x9752, 0x2ED9, 0x97E6, 0x2EDA, 0x9875, 0x2EDB, 0x98CE,
            0x2EDC, 0x98DE, 0x2EDD, 0x98DF, 0x2EDE, 0x2967F, 0x2EDF, 0x98E0, 0x2EE0, 0x9963, 0x2EE1, 0x29810,
            0x2EE2, 0x9A6C, 0x2EE3, 0x9AA8, 0x2EE4, 0x9B3C, 0x2EE5, 0x9C7C, 0x2EE6, 0x9E1F, 0x2EE7, 0x5364,
            0x2EE8, 0x9EA6, 0x2EE9, 0x9EC4, 0x2EEA, 0x9EFE, 0x2EEB, 0x6589, 0x2EEC, 0x9F50, 0x2EED, 0x6B6F,
            0x2EEE, 0x9F7F, 0x2EEF, 0x7ADC, 0x2EF0, 0x9F99, 0x2EF1, 0x9F9C, 0x2EF2, 0x4E80, 0x2EF3, 0x9F9F,
            0x2F00, 0x4E00, 0x2F01, 0x4E28, 0x2F02, 0x4E36, 0x2F03, 0x4E3F, 0x2F04, 0x4E59, 0x2F05, 0x4E85,
            0x2F06, 0x4E8C, 0x2F07, 0x4EA0, 0x2F08, 0x4EBA, 0x2F09, 0x513F, 0x2F0A, 0x5165, 0x2F0B, 0x516B,
            0x2F0C, 0x5182, 0x2F0D, 0x5196, 0x2F0E, 0x51AB, 0x2F0F, 0x51E0, 0x2F10, 0x51F5, 0x2F11, 0x5200,
            0x2F12, 0x529B, 0x2F13, 0x52F9, 0x2F14, 0x5315, 0x2F15, 0x531A, 0x2F16, 0x5338, 0x2F17, 0x5341,
            0x2F18, 0x535C, 0x2F19, 0x5369, 0x2F1A, 0x5382, 0x2F1B, 0x53B6, 0x2F1C, 0x53C8, 0x2F1D, 0x53E3,
            0x2F1E, 0x56D7, 0x2F1F, 0x571F, 0x2F20, 0x58EB, 0x2F21, 0x5902, 0x2F22, 0x590A, 0x2F23, 0x5915,
            0x2F24, 0x5927, 0x2F25, 0x5973, 0x2F26, 0x5B50, 0x2F27, 0x5B80, 0x2F28, 0x5BF8, 0x2F29, 0x5C0F,
            0x2F2A, 0x5C22, 0x2F2B, 0x5C38, 0x2F2C, 0x5C6E, 0x2F2D, 0x5C71, 0x2F2E, 0x5DDB, 0x2F2F, 0x5DE5,
            0x2F30, 0x5DF1, 0x2F31, 0x5DFE, 0x2F32, 0x5E72, 0x2F33, 0x5E7A, 0x2F34, 0x5E7F, 0x2F35, 0x5EF4,
            0x2F36, 0x5EFE, 0x2F37, 0x5F0B, 0x2F38, 0x5F13, 0x2F39, 0x5F50, 0x2F3A, 0x5F61, 0x2F3B, 0x5F73,
            0x2F3C, 0x5FC3, 0x2F3D, 0x6208, 0x2F3E, 0x6236, 0x2F3F, 0x624B, 0x2F40, 0x652F, 0x2F41, 0x6534,
            0x2F42, 0x6587, 0x2F43, 0x6597, 0x2F44, 0x65A4, 0x2F45, 0x65B9, 0x2F46, 0x65E0, 0x2F47, 0x65E5,
            0x2F48, 0x66F0, 0x2F49, 0x6708, 0x2F4A, 0x6728, 0x2F4B, 0x6B20, 0x2F4C, 0x6B62, 0x2F4D, 0x6B79,
            0x2F4E, 0x6BB3, 0x2F4F, 0x6BCB, 0x2F50, 0x6BD4, 0x2F51, 0x6BDB, 0x2F52, 0x6C0F, 0x2F53, 0x6C14,
            0x2F54, 0x6C34, 0x2F55, 0x706B, 0x2F56, 0x722A, 0x2F57, 0x7236, 0x2F58, 0x723B, 0x2F59, 0x723F,
            0x2F5A, 0x7247, 0x2F5B, 0x7259, 0x2F5C, 0x725B, 0x2F5D, 0x72AC, 0x2F5E, 0x7384, 0x2F5F, 0x7389,
            0x2F60, 0x74DC, 0x2F61, 0x74E6, 0x2F62, 0x7518, 0x2F63, 0x751F, 0x2F64, 0x7528, 0x2F65, 0x7530,
            0x2F66, 0x758B, 0x2F67, 0x7592, 0x2F68, 0x7676, 0x2F69, 0x767D, 0x2F6A, 0x76AE, 0x2F6B, 0x76BF,
            0x2F6C, 0x76EE, 0x2F6D, 0x77DB, 0x2F6E, 0x77E2, 0x2F6F, 0x77F3, 0x2F70, 0x793A, 0x2F71, 0x79B8,
            0x2F72, 0x79BE, 0x2F73, 0x7A74, 0x2F74, 0x7ACB, 0x2F75, 0x7AF9, 0x2F76, 0x7C73, 0x2F77, 0x7CF8,
            0x2F78, 0x7F36, 0x2F79, 0x7F51, 0x2F7A, 0x7F8A, 0x2F7B, 0x7FBD, 0x2F7C, 0x8001, 0x2F7D, 0x800C,
            0x2F7E, 0x8012, 0x2F7F, 0x8033, 0x2F80, 0x807F, 0x2F81, 0x8089, 0x2F82, 0x81E3, 0x2F83, 0x81EA,
            0x2F84, 0x81F3, 0x2F85, 0x81FC, 0x2F86, 0x820C, 0x2F87, 0x821B, 0x2F88, 0x821F, 0x2F89, 0x826E,
            0x2F8A, 0x8272, 0x2F8B, 0x8278, 0x2F8C, 0x864D, 0x2F8D, 0x866B, 0x2F8E, 0x8840, 0x2F8F, 0x884C,
            0x2F90, 0x8863, 0x2F91, 0x897E, 0x2F92, 0x898B, 0x2F93, 0x89D2, 0x2F94, 0x8A00, 0x2F95, 0x8C37,
            0x2F96, 0x8C46, 0x2F97, 0x8C55, 0x2F98, 0x8C78, 0x2F99, 0x8C9D, 0x2F9A, 0x8D64, 0x2F9B, 0x8D70,
            0x2F9C, 0x8DB3, 0x2F9D, 0x8EAB, 0x2F9E, 0x8ECA, 0x2F9F, 0x8F9B, 0x2FA0, 0x8FB0, 0x2FA1, 0x8FB5,
            0x2FA2, 0x9091, 0x2FA3, 0x9149, 0x2FA4, 0x91C6, 0x2FA5, 0x91CC, 0x2FA6, 0x91D1, 0x2FA7, 0x9577,
            0x2FA8, 0x9580, 0x2FA9, 0x961C, 0x2FAA, 0x96B6, 0x2FAB, 0x96B9, 0x2FAC, 0x96E8, 0x2FAD, 0x9751,
            0x2FAE, 0x975E, 0x2FAF, 0x9762, 0x2FB0, 0x9769, 0x2FB1, 0x97CB, 0x2FB2, 0x97ED, 0x2FB3, 0x97F3,
            0x2FB4, 0x9801, 0x2FB5, 0x98A8, 0x2FB6, 0x98DB, 0x2FB7, 0x98DF, 0x2FB8, 0x9996, 0x2FB9, 0x9999,
            0x2FBA, 0x99AC, 0x2FBB, 0x9AA8, 0x2FBC, 0x9AD8, 0x2FBD, 0x9ADF, 0x2FBE, 0x9B25, 0x2FBF, 0x9B2F,
            0x2FC0, 0x9B32, 0x2FC1, 0x9B3C, 0x2FC2, 0x9B5A, 0x2FC3, 0x9CE5, 0x2FC4, 0x9E75, 0x2FC5, 0x9E7F,
            0x2FC6, 0x9EA5, 0x2FC7, 0x9EBB, 0x2FC8, 0x9EC3, 0x2FC9, 0x9ECD, 0x2FCA, 0x9ED1, 0x2FCB, 0x9EF9,
            0x2FCC, 0x9EFD, 0x2FCD, 0x9F0E, 0x2FCE, 0x9F13, 0x2FCF, 0x9F20, 0x2FD0, 0x9F3B, 0x2FD1, 0x9F4A,
            0x2FD2, 0x9F52, 0x2FD3, 0x9F8D, 0x2FD4, 0x9F9C, 0x2FD5, 0x9FA0, 0x31C6, 0x200CC, 0x31CF, 0x4E40,
            0x31D0, 0x4E00, 0x31D1, 0x4E28, 0x31D2, 0x4E3F, 0x31D3, 0x4E3F, 0x31D4, 0x4E36, 0x31D5, 0x200CD,
            0x31D6, 0x4E5B, 0x31D7, 0x200CA, 0x31D8, 0x200CE, 0x31D9, 0x2010C, 0x31DA, 0x4E85, 0x31DB, 0x21FE8,
            0x31DC, 0x200CB, 0x31DD, 0x4E40, 0x31DE, 0x200D1, 0x31DF, 0x4E5A, 0x31E0, 0x4E59, 0x31E1, 0x2010E,
        ]
        var map: [UInt32: UInt32] = [:]
        map.reserveCapacity(pairs.count / 2)
        for index in stride(from: 0, to: pairs.count, by: 2) { map[pairs[index]] = pairs[index + 1] }
        return map
    }()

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
        guard let scratch = PrintedScratchPage(size: size, drawing: draw) else { return Located() }
        return locate(links, on: scratch)
    }

    /// `links` found on a block drawn alone (`scratch`) — drawn for them, or
    /// the page a block with formulas was drawn on to find those
    /// (`PrintedFormula.Overlay.scratch`): its formulas' placeholders are
    /// the pictures a formula in link text is found by, where release's
    /// formula images were.
    static func locate(_ links: BlockLinks, on scratch: PrintedScratchPage) -> Located {
        var located = Located()
        let page = scratch.page
        // Where the page draws its pictures: a linked picture, a formula in
        // link text.
        let frames: [CGRect]
        if links.pictures.contains(where: { $0 != nil })
            || links.units.contains(where: { $0.links.contains { !$0.pictures.isEmpty } }),
           let drawn = scratch.drawn {
            frames = pictureFrames(on: drawn)
        } else {
            frames = []
        }
        if links.units.contains(where: { !$0.links.isEmpty || !$0.marks.isEmpty }), let page {
            located = locate(links.units, on: page, frames: frames)
        }
        located.links += formulaLinks(links, on: scratch, besides: located.links)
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

    /// The links without words that the text did not place (`placed`: a
    /// `Text` that holds nothing but the formula has no character to find it
    /// by): each formula drawn as part of such a link, at its own place. The
    /// address is the one the formula was laid out with, so neither its
    /// neighbours nor the reading order decide whose it is.
    static func formulaLinks(_ links: BlockLinks, on scratch: PrintedScratchPage, besides placed: [Placed]) -> [Placed] {
        guard !scratch.linkedFormulas.isEmpty else { return [] }
        var targets: [URL: PrintedLinkTarget] = [:]
        for unit in links.units {
            for link in unit.links { if let address = link.formula { targets[address] = link.target } }
        }
        guard !targets.isEmpty else { return [] }
        let taken = Dictionary(grouping: placed, by: \.target).mapValues { $0.flatMap(\.rects) }
        return scratch.linkedFormulas.compactMap { address, rect in
            guard let target = targets[address],
                  !(taken[target] ?? []).contains(where: { $0.contains(CGPoint(x: rect.midX, y: rect.midY)) })
            else { return nil }
            return Placed(target: target, rects: [rect])
        }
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
    /// squared, …`; probe 2026-11-29, macOS 27.2). It may read the lines of
    /// a list out of order too: a paragraph printed a `Text` per line
    /// (`PrintedLines.windowLines`, 1.17), even one `Text` (a note with code
    /// and a link). A unit with a link or a note's place that PDFKit's
    /// reading does not hold whole is looked for again in its lines by their
    /// places (`Reading(linesOf:)`) — the whole text again, never pieces of
    /// it (dotenv's README in Hiragino Sans: its list's `trim` link). Not a
    /// table cell, unless it holds pictures: a row's cells are centred beside
    /// each other and read into each other's lines, and a longer cell of
    /// another row that starts with the cell's whole text would take its
    /// link (micromatch's noextglob and noglobstar rows).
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
                    located.spots.append(Spot(name: mark.destination, rect: line))
                }
            }
        }
        let placed = place(units, in: read.text, bounds: { read.bounds(of: $0, on: page) }, breaks: read.breaks,
                           plausible: { oneText(read.pieces(of: $0, on: page), on: page) })
            .filter { standsByItsMarker($0.0, at: $0.1, in: read, on: page) }
        for (unit, start) in placed { write(unit, at: start, in: read) }
        let missing = units.filter { unit in
            !unit.text.isEmpty && (unit.band == nil || !unit.pictures.isEmpty)
                && (!unit.links.isEmpty || !unit.marks.isEmpty)
                && !placed.contains { $0.0 == unit }
        }
        guard !missing.isEmpty else { return located }
        let lines = Reading(linesOf: page, reading: read)
        // Every unit again, so a longer one takes its text first; only the
        // missing ones are written.
        for (unit, start) in place(units, in: lines.text, bounds: { lines.bounds(of: $0, on: page) },
                                   breaks: lines.breaks, plausible: { oneText(lines.pieces(of: $0, on: page), on: page) })
        where missing.contains(unit) && standsByItsMarker(unit, at: start, in: lines, on: page) {
            write(unit, at: start, in: lines)
        }
        return located
    }

    /// Whether the lines of `unit`'s place at `start` hold its text, its
    /// marker (`Unit.marker`) and nothing else: its words inside another
    /// item are not it, even where its own were not read. True without one.
    static func standsByItsMarker(_ unit: Unit, at start: Int, in read: Reading, on page: PDFPage) -> Bool {
        guard !unit.marker.isEmpty else { return true }
        guard let box = read.bounds(of: start..<(start + unit.text.count), on: page) else { return false }
        let sheet = page.bounds(for: .mediaBox)
        let lines = CGRect(x: sheet.minX, y: box.minY, width: sheet.width, height: box.height).insetBy(dx: 0, dy: 3)
        let drawn = (page.selection(for: lines)?.string ?? "").flatMap(comparable)
        return drawn.map(\.value).sorted() == (unit.text + unit.marker).map(\.value).sorted()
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

    /// Whether one `Text` can draw `pieces`: each line they cover shares a
    /// line with the one before or overlaps it side to side — a `Text`'s
    /// lines all start at its left edge (a hanging item's first line at its
    /// marker), so a text read across two cells of different rows (the end
    /// of one row, the start of the next) cannot be one.
    static func oneText(_ pieces: [PDFSelection], on page: PDFPage) -> Bool {
        let lines = pieces.flatMap { $0.selectionsByLine().map { $0.bounds(for: page) } }.filter { !$0.isEmpty }
        return zip(lines, lines.dropFirst()).allSatisfy { previous, next in
            sharesLine(previous, next) || min(previous.maxX, next.maxX) > max(previous.minX, next.minX)
        }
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
    /// kind by kind).
    ///
    /// When a text is found more often than its units (or at places that
    /// overlap), `plausible` — where the page draws an occurrence — may set
    /// aside the occurrences no single `Text` can make: lines that neither
    /// share a line nor overlap side to side, as "docs" ending a table's
    /// header row and "docs" starting the next row's first cell do. What is
    /// left decides by the same rules; set aside or not, nothing else is
    /// ever placed. Every unit is found in ONE walk over
    /// `text` (`Matcher`), whatever the units share: the work grows with the
    /// text, the units' length and the occurrences found — each found once,
    /// its freedom checked in a logarithmic step (`Taken`) — so units that
    /// start alike cost no more (`placeWork`; else 2 400
    /// lines that start alike cost 4 s through a three-scalar index). A page
    /// that repeats a unit's text N times pays N steps for it: 200 units
    /// "x", "x x", … over 20 000 "x" are 4 million occurrences.
    static func place(_ units: [Unit], in text: [Unicode.Scalar],
                      bounds: ((Range<Int>) -> CGRect?)? = nil, breaks: [Bool]? = nil,
                      plausible: ((Range<Int>) -> Bool)? = nil) -> [(Unit, Int)] {
        var taken = Taken(count: text.count)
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
        // A marker may touch its item's text ("•docs"): the ends of theirs.
        let touching = longestFirst.map { $0.value.flatMap { [$0.marker.first, $0.marker.last] } }
        Matcher(longestFirst.map(\.key), work: &work).scan(text, work: &work) { needle, start in
            let end = start + longestFirst[needle].key.count
            if let breaks, !((breaks[start] || (start > 0 && touching[needle].contains(text[start - 1])))
                             && (end == text.count || breaks[end] || touching[needle].contains(text[end]))) { return }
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
            for start in occurrences[index] where !taken.any(start..<(start + needle.count), work: &work) {
                starts.append(start)
            }
            let first = group[0]
            let same = group.allSatisfy({ $0.links == first.links && $0.marks == first.marks })
            func decides(_ starts: [Int]) -> Bool {
                zip(starts, starts.dropFirst()).allSatisfy { $1 >= $0 + needle.count }
                    && (same ? starts.count <= group.count : starts.count == group.count)
            }
            if !decides(starts), let plausible {
                let kept = starts.filter { plausible($0..<($0 + needle.count)) }
                if kept.count < starts.count, decides(kept) { starts = kept }
            }
            for start in starts { taken.mark(start..<(start + needle.count), work: &work) }
            guard zip(starts, starts.dropFirst()).allSatisfy({ $1 >= $0 + needle.count }) else { continue }
            // A unit is placed for its links and its notes' places.
            if same {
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

    /// The positions of a text taken by placed occurrences: "is any of
    /// these taken" in a logarithmic step (a Fenwick tree of counts), "take
    /// these" skipping what is taken already (each position's next free one,
    /// path-compressed): each position is taken once, so taking the
    /// thousands of places of a text that repeats costs a step for each,
    /// never its length again.
    struct Taken {
        private var tree: [Int]
        private var nextFree: [Int]

        init(count: Int) {
            tree = [Int](repeating: 0, count: count + 1)
            nextFree = Array(0...count)
        }

        private func prefix(_ end: Int, work: inout Int) -> Int {
            var sum = 0, index = end
            while index > 0 {
                work += 1
                sum += tree[index]
                index -= index & -index
            }
            return sum
        }

        func any(_ range: Range<Int>, work: inout Int) -> Bool {
            prefix(range.upperBound, work: &work) > prefix(range.lowerBound, work: &work)
        }

        /// The first free position at or after `position` (`count`: none).
        private mutating func free(from position: Int, work: inout Int) -> Int {
            var root = position
            while nextFree[root] != root {
                work += 1
                root = nextFree[root]
            }
            var walk = position
            while nextFree[walk] != root {
                let next = nextFree[walk]
                nextFree[walk] = root
                walk = next
            }
            return root
        }

        mutating func mark(_ range: Range<Int>, work: inout Int) {
            var position = free(from: range.lowerBound, work: &work)
            while position < range.upperBound {
                var index = position + 1
                while index < tree.count {
                    work += 1
                    tree[index] += 1
                    index += index & -index
                }
                nextFree[position] = position + 1
                position = free(from: position + 1, work: &work)
            }
        }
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
    /// `placed`: told each destination written, with the top of its line
    /// on the page (PDF space) — where a quoted heading's bookmark opens.
    static func writeSpots(_ spots: [Spot], in context: CGContext, offset: CGPoint, clip: CGRect,
                           pageHeight: CGFloat, written: inout Set<String>,
                           placed: ((String, CGFloat) -> Void)? = nil) {
        for spot in spots where !written.contains(spot.name) {
            guard let shown = visible(spot.rect, offset: offset, clip: clip) else { continue }
            written.insert(spot.name)
            placed?(spot.name, shown.maxY)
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
        let bundlePath = PrintedLinks.bundlePath(ofTextFileAt: documentURL)
        guard blocks.contains(where: {
            PrintedLinks.mayHaveLinks($0, documentPath: documentPath, bundlePath: bundlePath)
                || PrintedLinks.mayHoldQuotedHeading($0)
        }) else { return }
        let anchors = PrintedLinks.Anchors(blocks: blocks, renderer: renderer, documentPath: documentPath,
                                           bundlePath: bundlePath)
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
                // A note's place only where a reference jumps to it; a
                // quote's heading always has one (its bookmark opens there),
                // or the quote's top if it is not found.
                links.units[unit].marks.removeAll { $0.heading == nil && !referenced.contains($0.note) }
                for mark in links.units[unit].marks where mark.heading != nil {
                    links.destinations.insert(mark.destination)
                }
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
