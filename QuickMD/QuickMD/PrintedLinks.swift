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
// the first plain one. What cannot be placed with certainty gets NO
// annotation, never a wrong one: a link whose text holds a formula (drawn as
// a picture), a unit the block draws more than once with different links,
// a unit whose drawn text is not the one listed here.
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

/// What a printed link does in the PDF.
enum PrintedLinkTarget: Equatable, Hashable {
    /// Opens the address (http, https, mailto).
    case web(URL)
    /// Jumps to the heading block with this id (`MarkdownBlock.id`); the top
    /// of the document is its first block.
    case block(String)
}

enum PrintedLinks {

    /// The headings a fragment link may name, and the document's first block
    /// (`#` and `#top`): `HeadingAnchors`' rules, as the window follows them.
    struct Anchors {
        let headings: [(id: String, text: String)]
        let firstBlockID: String?

        init(blocks: [MarkdownBlock], renderer: MarkdownRenderer) {
            headings = HeadingAnchors.headings(of: blocks, renderer: renderer)
            firstBlockID = blocks.first?.id
        }
    }

    /// What `url` becomes in the PDF; nil: no annotation. The window's rules
    /// (`MarkdownView.handleLinkActivation`): a fragment is a heading or the
    /// top (a fragment that names nothing does nothing), http, https and
    /// mailto open; a `<details>` toggle, a relative path, a file URL and any
    /// other scheme are not links in a PDF.
    static func target(of url: URL, anchors: Anchors) -> PrintedLinkTarget? {
        if HTMLBlockSyntax.toggledContainer(url) != nil { return nil }
        if let fragment = HeadingAnchors.inDocumentFragment(of: url) {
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

    // MARK: - Units: the Text views a printed block draws

    /// One `Text` of a printed block: its characters as compared with what
    /// PDFKit reads back (`comparable`), and its links' ranges in them.
    struct Unit: Equatable {
        struct Link: Equatable {
            let range: Range<Int>
            let target: PrintedLinkTarget
        }
        var text: [Unicode.Scalar] = []
        var links: [Link] = []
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

        var hasLinks: Bool {
            units.contains { !$0.links.isEmpty } || pictures.contains { $0 != nil }
        }
    }

    /// `block`'s text units and pictures; nil when it draws no link.
    static func links(of block: MarkdownBlock, renderer: MarkdownRenderer, anchors: Anchors) -> BlockLinks? {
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
        return links.hasLinks ? links : nil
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
        let strings: [AttributedString]
        switch block.content {
        case .text(let attributed):
            strings = [block.opensContainer != nil ? HTMLBlockSyntax.removingToggleLinks(attributed) : attributed]
        case .heading(let level, let title, _):
            strings = [renderer.renderHeader(title, level: level)]
        case .blockquote(let content, _), .alert(_, let content):
            strings = MarkdownRenderer.quotedBodyLines(content).compactMap { line in
                if case .text(let text) = line { return renderer.renderInline(text) }
                return nil
            }
        case .table(let headers, let rows, _, let style):
            if style == .properties {
                strings = rows.map { TableTextBuilder.valueCell($0.count > 1 ? $0[1] : "", renderer: renderer) }
            } else {
                let showsHeader = headers.contains { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
                strings = (showsHeader ? headers : []).map { renderer.renderInline($0) }
                    + rows.flatMap { $0.map { renderer.renderInline($0) } }
            }
        case .codeBlock, .image, .imageRow, .mathBlock, .mermaidDiagram, .svgImage:
            strings = []
        }
        let units = strings.enumerated().map { index, string in
            var unit = unit(of: string, anchors: anchors)
            unit.order = index
            return unit
        }
        return units.contains { !$0.links.isEmpty } ? units : []
    }

    /// `attributed` as a unit: its drawn characters, comparable, and the
    /// ranges of its links (a link is a run of one URL). A formula is drawn
    /// as a picture: it adds no characters, and a link whose text holds one
    /// is left out.
    static func unit(of attributed: AttributedString, anchors: Anchors) -> Unit {
        var unit = Unit()
        var open: (url: URL, start: Int, hasFormula: Bool)?
        func close() {
            if let link = open, !link.hasFormula, link.start < unit.text.count,
               let target = target(of: link.url, anchors: anchors) {
                unit.links.append(Unit.Link(range: link.start..<unit.text.count, target: target))
            }
            open = nil
        }
        var index = attributed.startIndex
        for piece in InlineMathSegmenter.pieces(of: attributed) {
            guard let end = attributed.characters.index(index, offsetBy: piece.length,
                                                        limitedBy: attributed.endIndex) else { break }
            let isFormula: Bool
            if case .math = piece.segment { isFormula = true } else { isFormula = false }
            for run in attributed[index..<end].runs {
                if run.link != open?.url { close() }
                if let url = run.link, open == nil { open = (url, unit.text.count, false) }
                if isFormula {
                    open?.hasFormula = true
                } else {
                    for character in attributed[run.range].characters {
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
        if character.isWhitespace || character.isNewline { return [] }
        let scalars = character.unicodeScalars
        if let first = scalars.first, first.properties.isEmoji,
           first.properties.isEmojiPresentation || scalars.count > 1 {
            return []
        }
        return String(character).precomposedStringWithCanonicalMapping.unicodeScalars.filter { scalar in
            !invisible.contains(scalar.value) && !scalar.properties.isWhitespace
        }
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

    /// Draws a block (`draw`, the page loop's render closure) alone into a
    /// one-page scratch PDF of `size` and finds its links on it: rects in the
    /// block's own PDF space (origin at its bottom left).
    static func locate(_ links: BlockLinks, size: CGSize, draw: (CGContext) -> Void) -> [Placed] {
        let data = NSMutableData()
        var box = CGRect(origin: .zero, size: size)
        guard let consumer = CGDataConsumer(data: data),
              let context = CGContext(consumer: consumer, mediaBox: &box, nil) else { return [] }
        context.beginPDFPage(nil)
        draw(context)
        context.endPDFPage()
        context.closePDF()
        var placed: [Placed] = []
        let page = PDFDocument(data: data as Data)?.page(at: 0)
        if links.units.contains(where: { !$0.links.isEmpty }), let page {
            placed += locate(links.units, on: page)
        }
        if links.pictures.contains(where: { $0 != nil }),
           let provider = CGDataProvider(data: data as CFData),
           let pictures = CGPDFDocument(provider)?.page(at: 1) {
            placed += locatePictures(links, frames: pictureFrames(on: pictures), page: page)
        }
        return placed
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
    /// words' line hits). `characterBounds(at:)` is not used: past a line
    /// break its indices are not the string's (probe 2026-11-27, macOS 27.2).
    static func locate(_ units: [Unit], on page: PDFPage) -> [Placed] {
        let read = Reading(string: page.string ?? "")
        var placed: [Placed] = []
        func bounds(_ range: Range<Int>) -> CGRect? {
            let first = read.ranges[range.lowerBound], last = read.ranges[range.upperBound - 1]
            return page.selection(for: NSRange(location: first.location,
                                               length: NSMaxRange(last) - first.location))?.bounds(for: page)
        }
        for (unit, start) in place(units, in: read.text, bounds: bounds) {
            for link in unit.links {
                let first = read.ranges[start + link.range.lowerBound]
                let last = read.ranges[start + link.range.upperBound - 1]
                guard let selection = page.selection(for: NSRange(location: first.location,
                                                                   length: NSMaxRange(last) - first.location))
                else { continue }
                let rects = selection.selectionsByLine().map { $0.bounds(for: page) }.filter { !$0.isEmpty }
                if !rects.isEmpty { placed.append(Placed(target: link.target, rects: rects)) }
            }
        }
        return placed
    }

    /// PDFKit's reading of a page: its characters made comparable, and for
    /// each comparable scalar the UTF-16 range of its character in the page's
    /// string (what `PDFPage.selection(for: NSRange)` takes).
    struct Reading {
        var text: [Unicode.Scalar] = []
        var ranges: [NSRange] = []

        init(string: String) {
            var offset = 0
            for character in string {
                let length = character.utf16.count
                for scalar in PrintedLinks.comparable(character) {
                    text.append(scalar)
                    ranges.append(NSRange(location: offset, length: length))
                }
                offset += length
            }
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
    /// Anything else leaves the order open and none of them is placed. Every
    /// occurrence is taken either way, so no shorter unit lands inside it.
    static func place(_ units: [Unit], in text: [Unicode.Scalar],
                      bounds: ((Range<Int>) -> CGRect?)? = nil) -> [(Unit, Int)] {
        var taken = [Bool](repeating: false, count: text.count)
        var groups: [[Unicode.Scalar]: [Unit]] = [:]
        for unit in units where !unit.text.isEmpty { groups[unit.text, default: []].append(unit) }
        let finder = Finder(text)
        var result: [(Unit, Int)] = []
        let longestFirst = groups.sorted {
            $0.key.count != $1.key.count ? $0.key.count > $1.key.count
                : $0.key.lexicographicallyPrecedes($1.key) { $0.value < $1.value }
        }
        for (needle, group) in longestFirst {
            // Free occurrences, non-overlapping, left to right.
            var starts: [Int] = []
            for start in finder.occurrences(of: needle)
            where !taken[start..<(start + needle.count)].contains(true)
                && (starts.last.map { start >= $0 + needle.count } ?? true) {
                starts.append(start)
            }
            for start in starts {
                for position in start..<(start + needle.count) { taken[position] = true }
            }
            let links = group[0].links
            if group.allSatisfy({ $0.links == links }) {
                guard !links.isEmpty, starts.count <= group.count else { continue }
                for start in starts { result.append((group[0], start)) }
                continue
            }
            let rects = starts.compactMap { bounds?($0..<($0 + needle.count)) }
            guard starts.count == group.count, rects.count == starts.count else { continue }
            let byOrder = group.sorted { $0.order < $1.order }
            for (unit, occurrence) in zip(byOrder, readingOrder(rects)) where !unit.links.isEmpty {
                result.append((unit, starts[occurrence]))
            }
        }
        return result
    }

    /// Finds every occurrence of a needle in one text, through an index of
    /// the text's three-scalar prefixes (a page of a long table lists
    /// thousands of cells; most are not on the page).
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

    /// Writes `links`, read from a block drawn at `offset` on the current
    /// page, as link annotations: the part of each line the page's slice
    /// (`clip`) shows. A link broken across pages is annotated on each.
    static func annotate(_ links: [Placed], in context: CGContext, offset: CGPoint, clip: CGRect) {
        for link in links {
            for rect in link.rects {
                guard let shown = visible(rect, offset: offset, clip: clip, isPicture: link.isPicture) else { continue }
                switch link.target {
                case .web(let url): context.setURL(url as CFURL, for: shown)
                case .block(let id): context.setDestination(destinationName(id) as CFString, for: shown)
                }
            }
        }
    }
}

/// The links of one export (`ExportOptions.links`): what the blocks that
/// draw a link draw, and on which page each jumped-to block starts. A jump
/// whose block is not printed is no link (a named destination must exist).
struct PrintedLinkPlan {
    /// A named destination: written while its page is drawn.
    struct Destination: Equatable {
        let name: String
        /// PDF points from the page's bottom (`PDFOutlineWriter.destinationTop`).
        let top: CGFloat
    }

    /// By block id (`MarkdownBlock.id`), only for blocks with a link.
    private(set) var blocks: [String: PrintedLinks.BlockLinks] = [:]
    /// Destinations by page index.
    private(set) var destinations: [Int: [Destination]] = [:]

    /// `blocks`: the printed (measured) blocks, which `slices` index;
    /// `anchors`: the export's headings.
    init(blocks: [MarkdownBlock], slices: [PrintRhythm.Slice], renderer: MarkdownRenderer,
         anchors: PrintedLinks.Anchors, pageHeight: CGFloat, topMargin: CGFloat) {
        var firstIndex: [String: Int] = [:]
        for (index, block) in blocks.enumerated() where firstIndex[block.id] == nil { firstIndex[block.id] = index }
        var top: [Int: (page: Int, y: CGFloat)] = [:]
        for slice in slices where slice.offset == 0 && top[slice.block] == nil { top[slice.block] = (slice.page, slice.y) }
        var written: Set<String> = []
        // A target that can be written: a web address, or a printed block
        // (its destination written once, on its first slice's page).
        func kept(_ target: PrintedLinkTarget) -> Bool {
            guard case .block(let id) = target else { return true }
            guard let index = firstIndex[id], let place = top[index] else { return false }
            if written.insert(id).inserted {
                destinations[place.page, default: []].append(Destination(
                    name: PrintedLinks.destinationName(id),
                    top: PDFOutlineWriter.destinationTop(blockTop: place.y, pageHeight: pageHeight,
                                                         topMargin: topMargin)))
            }
            return true
        }
        for block in blocks {
            guard var links = PrintedLinks.links(of: block, renderer: renderer, anchors: anchors) else { continue }
            for index in links.units.indices {
                links.units[index].links.removeAll { !kept($0.target) }
            }
            links.pictures = links.pictures.map { target in target.flatMap { kept($0) ? $0 : nil } }
            if links.hasLinks { self.blocks[block.id] = links }
        }
    }
}
