import AppKit

// MARK: - Table of Contents Entry

/// A heading entry as seen by the ToC sidebar and section copy.
/// `sourceLine` is the 0-based line index of the heading in the raw document
/// text (assigned by `MarkdownBlockParser` — for setext headings it points at
/// the text line, not the underline).
struct ToCEntry: Identifiable, Sendable {
    let id: String
    let level: Int
    /// As shown (`MarkdownRenderer.shownHeadingTitle`): one line.
    let title: String
    let sourceLine: Int
    /// The heading opens a section (`MarkdownBlock.sectionLevel`): one a
    /// list item owns (1.17) is listed, but has no section to copy, so
    /// its row offers no copy button.
    var opensSection = true
    /// Where the entry stands in the outline (Contents' indent and size, the
    /// depth setting): its level — for a heading a list item owns, at least
    /// one below the section that holds its list (the last heading that
    /// opens one, `entries(of:)`), so `# Top⏎1. # Step` lists `Step` under
    /// `Top`, a leaf, and a heading after it nests as if it were not there
    /// (the PDF outline makes it a leaf too, `PDFOutlinePlan`).
    let outlineLevel: Int

    init(id: String, level: Int, title: String, sourceLine: Int, opensSection: Bool = true,
         outlineLevel: Int? = nil) {
        self.id = id
        self.level = level
        self.title = title
        self.sourceLine = sourceLine
        self.opensSection = opensSection
        self.outlineLevel = outlineLevel ?? level
    }

    /// What the Contents sidebar lists: exactly the text the heading shows
    /// (`renderHeader`'s characters — markup gone, references decoded, a code
    /// span's `&lt;` kept), the same text the heading's id is made from — on
    /// one line: a `<br>` the heading breaks at reads as a space here
    /// (`MarkdownRenderer.lineBreak`), as a Setext title's line break does.
    func shownTitle(renderer: MarkdownRenderer) -> String {
        String(renderer.renderHeader(title, level: level).characters)
            .replacingOccurrences(of: MarkdownRenderer.lineBreak, with: " ")
    }

    /// The headings of `blocks`, in document order — a quote's or an
    /// alert's among them (`QuotedHeadings`, 1.17): listed as a heading a
    /// list item owns is, a leaf under the section that holds it, no
    /// section of its own.
    static func entries(of blocks: [MarkdownBlock]) -> [ToCEntry] {
        var sectionLevel = 0
        var entries: [ToCEntry] = []
        for block in blocks {
            switch block.content {
            case .heading(let level, let title, let sourceLine):
                let opensSection = block.sectionLevel != nil
                if opensSection { sectionLevel = level }
                entries.append(ToCEntry(id: block.id, level: level, title: MarkdownRenderer.shownHeadingTitle(title),
                                        sourceLine: sourceLine, opensSection: opensSection,
                                        outlineLevel: opensSection ? level : min(max(level, sectionLevel + 1), 6)))
            case .blockquote, .alert:
                for heading in QuotedHeadings.of(block) {
                    entries.append(ToCEntry(id: heading.id, level: heading.level,
                                            title: MarkdownRenderer.shownHeadingTitle(heading.title),
                                            sourceLine: heading.sourceLine, opensSection: false,
                                            outlineLevel: min(max(heading.level, sectionLevel + 1), 6)))
                }
            default:
                break
            }
        }
        return entries
    }
}

// MARK: - Headings in quotes

/// The headings of quotes' and alerts' bodies (1.17,
/// `MarkdownRenderer.QuotedBodyLine.heading`): GitHub draws them and gives
/// them ids, so they are listed in Contents and in the PDF outline and a
/// link goes to them — but they open no section (fold, section copy and
/// section ranges read `.heading` blocks only), as a heading a list item
/// owns. Each is a line inside ONE row, the quote's: named by the quote's
/// block id and its place among the body's headings (`id(block:index:)`),
/// reached as a line inside its block (`FootnoteAim.heading`) and marked
/// in the body's string (`QuotedHeadingAttribute`).
enum QuotedHeadings {
    struct Heading: Equatable {
        /// `id(block:index:)`.
        let id: String
        /// Its place among the body's headings, from 0.
        let index: Int
        let level: Int
        /// As a heading block's (`QuotedBodyLine.heading`).
        let title: String
        /// The document line its title starts on.
        let sourceLine: Int
        /// The share of the body's lines before it: where it is in its row
        /// before the row's view can say (`FootnoteAim.contentTop`).
        let share: CGFloat
    }

    /// The id of heading `index` of the quote or alert `block` (a block id
    /// holds no `/`).
    static func id(block: String, index: Int) -> String { "\(block)/heading-\(index)" }

    /// The quote's block id and the heading's index of a quoted heading's
    /// id; nil for any other id.
    static func split(_ id: String) -> (block: String, index: Int)? {
        guard let slash = id.lastIndex(of: "/") else { return nil }
        let tail = id[id.index(after: slash)...]
        guard tail.hasPrefix("heading-"), let index = Int(tail.dropFirst("heading-".count)) else { return nil }
        return (String(id[..<slash]), index)
    }

    /// The headings of `block`'s body, in order; none for a block that is no
    /// quote or alert, or whose body cannot hold one (`mayHoldHeading`: a
    /// byte scan, so a quote without one is never read for them).
    static func of(_ block: MarkdownBlock) -> [Heading] {
        let content: String
        var lead = 0
        switch block.content {
        case .blockquote(let body, _): content = body
        case .alert(_, let body):
            content = body
            lead = 1   // the `[!NOTE]` line
        default: return []
        }
        guard mayHoldHeading(content) else { return [] }
        let body = MarkdownRenderer.quotedBodyLinesIndexed(content, definitions: .none)
        var headings: [Heading] = []
        for entry in body.lines {
            guard case .heading(let level, let title, _) = entry.line else { continue }
            // The parser's source line of the heading's (first) text line
            // (`bodySourceLines`); the offset only for a block built without
            // them (a test's), where body lines are source lines.
            let sourceLine = block.bodySourceLines.flatMap { entry.first < $0.count ? $0[entry.first] : nil }
                ?? block.sourceLine + lead + entry.first
            headings.append(Heading(id: id(block: block.id, index: headings.count), index: headings.count,
                                    level: level, title: title, sourceLine: sourceLine,
                                    share: CGFloat(entry.first) / CGFloat(max(body.raw.count, 1))))
        }
        return headings
    }

    /// Where heading `index` starts in a quote's or an alert's string as its
    /// text view holds it (`QuotedHeadingAttribute`); nil when it is not
    /// there.
    static func start(of index: Int, in text: NSAttributedString) -> Int? {
        var found: Int?
        text.enumerateAttribute(.quotedHeading, in: NSRange(location: 0, length: text.length)) { value, range, stop in
            if value as? Int == index {
                found = range.location
                stop.pointee = true
            }
        }
        return found
    }

    /// The rect a jump to the quoted heading that starts at character
    /// `index` of a laid-out quote or alert aims at (`FootnoteAim.heading`),
    /// in its text container's coordinates: the heading's line WITHOUT the
    /// air above it (its paragraph's `paragraphSpacingBefore`, the pair's
    /// gap, `spacingQuotedHeadings`), so its text lands at the content top
    /// as a page heading's text does (the line fragment's top, its
    /// air included, put an h2 under text 35 pt lower).
    static func landingLine(at index: Int, in layoutManager: NSLayoutManager, storage: NSTextStorage) -> NSRect? {
        guard index < storage.length else { return nil }
        let glyph = layoutManager.glyphIndexForCharacter(at: index)
        guard glyph < layoutManager.numberOfGlyphs else { return nil }
        layoutManager.ensureLayout(forGlyphRange: NSRange(location: glyph, length: 1))
        var line = layoutManager.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
        let air = (storage.attribute(.paragraphStyle, at: index, effectiveRange: nil) as? NSParagraphStyle)?
            .paragraphSpacingBefore ?? 0
        line.origin.y += min(max(air, 0), line.height)
        line.size.height -= min(max(air, 0), line.height)
        return line
    }

    /// Whether `content` may hold a heading: a `#` somewhere, a line of
    /// nothing but `=` or `-` and white space (an underline's shape), or
    /// `<h` and a digit 1-6, either case (an HTML heading, v1.18 K40:
    /// `MarkdownRenderer.quotedHTMLShape`). One pass over its bytes.
    static func mayHoldHeading(_ content: String) -> Bool {
        var onlyMarks = true
        var hasMark = false
        // How far a `<h1`…`<h6` has been read: 1 after `<`, 2 after `h`.
        var tag = 0
        for byte in content.utf8 {
            switch tag {
            case 1: tag = byte | 0x20 == UInt8(ascii: "h") ? 2 : 0
            case 2:
                if (UInt8(ascii: "1")...UInt8(ascii: "6")).contains(byte) { return true }
                tag = 0
            default: break
            }
            switch byte {
            case UInt8(ascii: "<"):
                tag = 1
                onlyMarks = false
            case UInt8(ascii: "#"):
                return true
            case UInt8(ascii: "\n"):
                if onlyMarks && hasMark { return true }
                onlyMarks = true
                hasMark = false
            case UInt8(ascii: "="), UInt8(ascii: "-"):
                hasMark = true
            case UInt8(ascii: " "), UInt8(ascii: "\t"):
                break
            default:
                onlyMarks = false
            }
        }
        return onlyMarks && hasMark
    }
}

// MARK: - Contents Depth

/// How deep the Contents sidebar lists headings (#42): one stored value,
/// edited from the sidebar's context menu and from Settings ▸ General. It
/// only filters what the sidebar shows; section copy and in-document links
/// still see every heading.
enum ToCDepth {
    static let defaultsKey = "tocMaxHeadingLevel"
    /// Lists every heading (the default).
    static let all = 6
    /// The menu's items (the sidebar's context menu, Settings ▸ General),
    /// their titles looked up once per process; `Text(choice.title)` shows
    /// them as they are.
    static let choices: [(maxLevel: Int, title: String)] = [
        (all, L10n.tr("All Headings")), (2, L10n.tr("Up to H2")),
        (3, L10n.tr("Up to H3")), (4, L10n.tr("Up to H4")),
    ]

    /// The stored value as one of `choices`. Only `defaults write` can store
    /// anything else, and a Picker whose selection matches no tag shows blank
    /// (both of them did). Nearest allowed level; a tie (5) goes to the
    /// deeper one, so nothing the stored value listed disappears.
    static func normalized(_ stored: Int) -> Int {
        let levels = choices.map(\.maxLevel)
        let stored = min(max(stored, 0), 100)  // no overflow in the distances
        return levels.min { a, b in
            let da = abs(a - stored), db = abs(b - stored)
            return da != db ? da < db : a > b
        } ?? all
    }

    /// By where each entry stands in the outline (`ToCEntry.outlineLevel`):
    /// a heading an item owns is as deep as it is listed.
    static func visible(_ headings: [ToCEntry], maxLevel: Int) -> [ToCEntry] {
        maxLevel >= all ? headings : headings.filter { $0.outlineLevel <= maxLevel }
    }
}

// MARK: - Heading Anchors

/// In-document links (`[Install](#install)`, #43) use the ids GitHub gives
/// headings, so a hand-written table of contents works as it does there.
/// Every rule below was checked against GitHub's renderer (2026-10-29).
enum HeadingAnchors {

    /// GitHub's id of one heading, from its RENDERED text (`**data**` is
    /// "data"): lowercased; letters, marks, decimal and letter numbers, `_`,
    /// joiners and `-` kept, each space a `-`, everything else dropped —
    /// `What's new in 1.2?` is `whats-new-in-12`, `C++ & C# notes` is
    /// `c--c-notes`.
    static func slug(_ text: String) -> String {
        var slug = String.UnicodeScalarView()
        for scalar in text.lowercased().unicodeScalars {
            if scalar == " " {
                slug.append("-")
            } else if scalar == "-" || isWordScalar(scalar) {
                slug.append(scalar)
            }
        }
        return String(slug)
    }

    private static func isWordScalar(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.properties.generalCategory {
        case .uppercaseLetter, .lowercaseLetter, .titlecaseLetter, .modifierLetter, .otherLetter,
             .nonspacingMark, .spacingMark, .enclosingMark,
             .decimalNumber, .letterNumber, .connectorPunctuation:
            return true
        default:
            // ZWJ inside an emoji sequence stays, as on GitHub
            return scalar.properties.isJoinControl
        }
    }

    /// The ids of headings in document order: a repeat gets `-1`, `-2`, …
    /// counted the way github-slugger counts (`Intro`, `Intro`, `Intro-1`,
    /// `Intro` are `intro`, `intro-1`, `intro-1-1`, `intro-2`).
    static func ids(for texts: [String]) -> [String] {
        var occurrences: [String: Int] = [:]
        return texts.map { text in
            let base = slug(text)
            var id = base
            while occurrences[id] != nil {
                occurrences[base, default: 0] += 1
                id = "\(base)-\(occurrences[base, default: 0])"
            }
            occurrences[id] = 0
            return id
        }
    }

    /// The headings of `blocks` as links see them: block id and the text the
    /// heading shows (`renderHeader`'s characters, as `HeadingBlockView`),
    /// with a Setext title's line breaks kept for the slug to drop
    /// (`MarkdownRenderer.headingAnchorText`).
    static func headings(of blocks: [MarkdownBlock],
                         renderer: MarkdownRenderer) -> [(id: String, text: String)] {
        targets(of: blocks, renderer: renderer, withAnchors: false).headings
    }

    /// Everything a link fragment can name, in ONE walk in document order:
    /// the headings (as `headings(of:renderer:)`) and, with `withAnchors`,
    /// the HTML anchors (`HTMLAnchors.Anchor`, v1.18) — each anchor knowing
    /// how many headings stand before it, so "the first in the document"
    /// is decided across both. Asked on demand (a link followed, an
    /// export), never while drawing.
    struct Targets {
        var headings: [(id: String, text: String)] = []
        var anchors: [HTMLAnchors.Anchor] = []
    }

    static func targets(of blocks: [MarkdownBlock], renderer: MarkdownRenderer,
                        withAnchors: Bool = true) -> Targets {
        var targets = Targets()
        func anchor(_ names: [String], row: Int, place: HTMLAnchors.Place) {
            for name in names {
                targets.anchors.append(HTMLAnchors.Anchor(name: name, blockId: blocks[row].id, row: row, place: place,
                                                          headingsBefore: targets.headings.count))
            }
        }
        for (row, block) in blocks.enumerated() {
            // Anchors right before the block, which draw nothing themselves.
            if withAnchors { anchor(block.anchorsAbove, row: row, place: .top) }
            switch block.content {
            case .heading(_, let title, _):
                // `## <a name="x"></a>Title`: GitHub's tree has the anchor
                // inside the heading, before the heading's own id.
                if withAnchors, HTMLAnchors.mayHoldAnchor(title) {
                    anchor(renderer.inlineAnchorNames(title), row: row, place: .top)
                }
                targets.headings.append((block.id, renderer.headingAnchorText(title)))
            case .blockquote(let content, _), .alert(_, let content):
                // A quote's or an alert's anchors and headings (1.17: GitHub
                // counts the headings among the document's ids) in document
                // order, the body read line by line as it is drawn
                // (`quotedBodyLinesIndexed`, the reader `QuotedHeadings` uses,
                // so its headings pair one to one with the `.heading` lines):
                // a heading before a later anchor keeps its id; an anchor in
                // a heading's title comes before that heading (GitHub's
                // tree); code, formulas and rules show their source and hold
                // no anchor.
                let quoted = QuotedHeadings.of(block)
                var next = 0
                if withAnchors, HTMLAnchors.mayHoldAnchor(content) {
                    // The ids of the HTML lines the body no longer shows
                    // (v1.18 K40: `> <div id="box">` hidden, `> <h2
                    // id="qh">T</h2>` a heading), each before the line its
                    // source line comes before — a heading's own id before
                    // the heading, as the page's `anchorsAbove`.
                    var carried: [(line: Int, names: [String])] = []
                    let body = MarkdownRenderer.quotedBodyLinesIndexed(content, definitions: .none,
                                                                       anchors: { carried.append(($0, $1)) })
                    var nextCarried = 0
                    func carriedAnchors(through line: Int) {
                        while nextCarried < carried.count, carried[nextCarried].line <= line {
                            anchor(carried[nextCarried].names, row: row, place: .inText)
                            nextCarried += 1
                        }
                    }
                    for entry in body.lines {
                        if nextCarried < carried.count { carriedAnchors(through: entry.first) }
                        switch entry.line {
                        case .heading(_, let title, _):
                            if HTMLAnchors.mayHoldAnchor(title) {
                                anchor(renderer.inlineAnchorNames(title), row: row, place: .inText)
                            }
                            if next < quoted.count {
                                targets.headings.append((quoted[next].id, renderer.headingAnchorText(quoted[next].title)))
                                next += 1
                            }
                        case .text(let text):
                            if HTMLAnchors.mayHoldAnchor(text) {
                                // A paragraph of layout tags alone (`> <div
                                // id="box">` above the quote's text) pairs
                                // with nothing: its ids read as the page reads
                                // a wrapper line's (`pictureLineAnchors`).
                                var layout: [HTMLImageSyntax.Layout] = []
                                if case .tags(let tags)? = HTMLImageSyntax.scan(text[...]), tags.images.isEmpty {
                                    layout = Array(tags.layout)
                                }
                                anchor(MarkdownBlockParser.pictureLineAnchors(layout: layout, lines: [text][...],
                                                                              renderer: renderer),
                                       row: row, place: .inText)
                            }
                        case .table(let headers, let rows, _):
                            for cell in headers + rows.joined() where HTMLAnchors.mayHoldAnchor(cell) {
                                anchor(renderer.inlineAnchorNames(cell), row: row, place: .inText)
                            }
                        default:
                            break
                        }
                    }
                    carriedAnchors(through: Int.max)
                }
                // The headings of a body read for none (no anchor in it).
                while next < quoted.count {
                    targets.headings.append((quoted[next].id, renderer.headingAnchorText(quoted[next].title)))
                    next += 1
                }
            case .text(let text) where withAnchors:
                anchor(InlineAnchorAttribute.names(in: text), row: row, place: .inText)
            case .table(let headers, let rows, _, _) where withAnchors:
                for cell in headers + rows.joined() where HTMLAnchors.mayHoldAnchor(cell) {
                    anchor(renderer.inlineAnchorNames(cell), row: row, place: .inText)
                }
            default:
                break
            }
        }
        return targets
    }

    /// The heading a link fragment points at (`target(forFragment:in:)`
    /// with headings alone); nil when no heading has that id.
    static func headingId(forFragment fragment: String,
                          in headings: [(id: String, text: String)]) -> String? {
        if case .heading(let id) = target(forFragment: fragment, in: headings) { return id }
        return nil
    }

    enum Target: Equatable {
        case heading(String)
        /// An HTML anchor (v1.18): `<a id>`, `<a name>`, an HTML heading's
        /// `id` (`HTMLAnchors`).
        case anchor(HTMLAnchors.Anchor)
        case top
        case none
    }

    /// Where an in-document link goes, as in a browser: the FIRST target in
    /// the document — a heading (GitHub's id: its slug, repeats numbered
    /// among headings only, as github-slugger counts) or an HTML anchor
    /// (its name as written; anchors never take part in the numbering) —
    /// whose id is, in this order:
    /// 1. the fragment itself;
    /// 2. the fragment in any case (`#Install`, `#Readme-Top`);
    /// 3. the fragment without GitHub's `user-content-` prefix, by 1 and 2
    ///    (GitHub writes every id it keeps with that prefix, and its pages
    ///    answer both spellings);
    /// 4. the fragment's own slug — hand-written `#Install Guide` or
    ///    `#Install-Guide` (GitHub's ids are slugs; for headings alone 2
    ///    never answers other than 4 would).
    /// Then `#` is the top of the document (even when a heading of only an
    /// emoji, `## 🚀`, has the empty id), `#top` is the top unless a target
    /// claims that id; anything else names nothing. The fragment arrives
    /// percent-decoded (`inDocumentFragment`).
    static func target(forFragment fragment: String, in headings: [(id: String, text: String)],
                       anchors: [HTMLAnchors.Anchor] = []) -> Target {
        if fragment.isEmpty { return .top }
        let ids = ids(for: headings.map(\.text))
        // The first heading and the first anchor `matches` takes; the one
        // that stands first in the document wins (an anchor before the
        // heading it shares a block with: GitHub's tree order).
        func first(_ matches: (String) -> Bool) -> Target? {
            let heading = ids.firstIndex(where: matches)
            let anchor = anchors.firstIndex { matches($0.name) }
            switch (heading, anchor) {
            case let (heading?, anchor?):
                return anchors[anchor].headingsBefore <= heading ? .anchor(anchors[anchor]) : .heading(headings[heading].id)
            case let (heading?, nil): return .heading(headings[heading].id)
            case let (nil, anchor?): return .anchor(anchors[anchor])
            case (nil, nil): return nil
            }
        }
        func exactOrAnyCase(_ name: String) -> Target? {
            if let found = first({ $0 == name }) { return found }
            let lower = name.lowercased()
            return first { $0.lowercased() == lower }
        }
        if let found = exactOrAnyCase(fragment) { return found }
        if let range = fragment.range(of: Self.gitHubPrefix, options: [.anchored, .caseInsensitive]),
           range.upperBound < fragment.endIndex, let found = exactOrAnyCase(String(fragment[range.upperBound...])) {
            return found
        }
        let slugged = slug(fragment)
        if let found = first({ $0 == slugged }) { return found }
        return fragment.lowercased() == "top" ? .top : .none
    }

    /// The prefix GitHub writes before every id and name it keeps
    /// (`id="user-content-install"`).
    static let gitHubPrefix = "user-content-"

    /// The percent-decoded fragment of an in-document link (`#install`), nil
    /// for any other link. Read from the link as written, decoded: link URLs
    /// come from `MarkdownRenderer.linkURL(for:)`, which keeps the `#` and
    /// encodes only the rest (`#Install Guide` → `#Install%20Guide`) on every
    /// macOS. Until 1.14.4 the renderer's macOS 13 fallback encoded the `#`
    /// itself as `%23`, and decoding before the `#` test is what still made
    /// those links work; it is kept for any URL that arrives encoded that
    /// way. Its cost: a file whose name starts with `#`, linked as
    /// `%23notes.md`, reads as an anchor.
    static func inDocumentFragment(of url: URL) -> String? {
        guard url.scheme == nil else { return nil }
        let written = url.relativeString.removingPercentEncoding ?? url.relativeString
        guard written.hasPrefix("#") else { return nil }
        return String(written.dropFirst())
    }
}

/// What in-document links can name in one parse (`HeadingAnchors
/// .targets`), found at the first link followed after the parse and kept
/// until the next one: asked on every click, the walk read every heading's
/// and every quote's text again through the inline pass (about 40 ms on a
/// 10 000-block document, 0.15-0.2 s with 10 000 anchors). Keyed by the
/// parse's version (`MarkdownView.contentVersion`); a reference type held
/// in the window's `@State`, as `BlockHeightCache` is, so keeping it
/// re-renders nothing; emptied when the document closes (constraint 34:
/// `releaseClosedDocument`). Holds plain values only (ids, rows, names).
final class LinkTargetCache {
    private var kept: (version: Int, targets: HeadingAnchors.Targets)?

    /// The targets of parse `version`: the kept ones, or `find()`'s, kept.
    func targets(version: Int, find: () -> HeadingAnchors.Targets) -> HeadingAnchors.Targets {
        if let kept, kept.version == version { return kept.targets }
        let targets = find()
        kept = (version, targets)
        return targets
    }

    func removeAll() { kept = nil }
}

// MARK: - HTML Anchors

/// The HTML anchors of a document as links see them (v1.18, #68 T10): the
/// README idiom `<a id="readme-top"></a>` … `<a href="#readme-top">back to
/// top</a>`, the old GitHub heading `## <a name="x"></a>Title`, the `id` of
/// any tag pair in text and of an HTML heading (`<h2 id="x">`). WHAT is an
/// anchor is the inline pass's decision alone (`MarkdownRenderer
/// .inlineAnchorNames`, constraint 23); WHERE it is stays by role, never in a
/// place (constraint 33): right before a block (`MarkdownBlock.anchorsAbove`)
/// or a line of a block's drawn text (`InlineAnchorAttribute`). Found by the
/// one fragment rule, `HeadingAnchors.target(forFragment:in:anchors:)`,
/// collected with the headings (`HeadingAnchors.targets`).
enum HTMLAnchors {
    struct Anchor: Equatable {
        /// As written, character references decoded (a README's ids keep
        /// their case on GitHub).
        let name: String
        let blockId: String
        let row: Int
        let place: Place
        /// How many headings (`HeadingAnchors.targets`' list) stand before
        /// it in the document.
        let headingsBefore: Int
    }

    enum Place: Equatable {
        /// The block's top, as a heading lands: an anchor right before it
        /// (`anchorsAbove`) or in a page heading's title.
        case top
        /// Its line in the block's drawn text (`FootnoteAim.anchor`).
        case inText
    }

    /// Whether `text` may hold an anchor: some `id` or `name` attribute,
    /// any case, before an `=` (`id="x"`, `NAME = 'x'`), after white space
    /// that may be a line break (`<a⏎id="x">`, a tag CommonMark lets run
    /// over lines). A byte test that lets the inline pass be asked only
    /// where it can answer; never wrong the other way (every anchor has
    /// one).
    static func mayHoldAnchor(_ text: String) -> Bool {
        text.utf8.withContiguousStorageIfAvailable(mayHoldAnchor(bytes:))
            ?? Array(text.utf8).withUnsafeBufferPointer(mayHoldAnchor(bytes:))
    }

    static func mayHoldAnchor(_ lines: [String]) -> Bool {
        lines.contains { mayHoldAnchor($0) }
    }

    /// `mayHoldAnchor` over UTF-8 bytes. It is asked of every line of a
    /// paragraph made only of pictures, whose `data:` URLs run to
    /// megabytes: nothing before the first `<` counts, so `memchr` skips
    /// to it (a line of Markdown pictures has none); after it the letters
    /// before an `=` are kept in a register, never in an array (an array
    /// per byte cost about 100 instructions: +5 % on a parse of
    /// test-images-extended.md).
    private static func mayHoldAnchor(bytes: UnsafeBufferPointer<UInt8>) -> Bool {
        guard let base = bytes.baseAddress,
              let first = memchr(base, Int32(UInt8(ascii: "<")), bytes.count) else { return false }
        // The latest eight bytes before an `=` since the last `<` or `=`,
        // the newest lowest, lower-cased (`| 0x20`, never 0: 0 is none);
        // a run of white space is one space, none before the first letter.
        var tail: UInt64 = 0
        var index = UnsafeRawPointer(first) - UnsafeRawPointer(base)
        while index < bytes.count {
            let byte = bytes[index]
            switch byte {
            case UInt8(ascii: "<"):
                tail = 0
            case UInt8(ascii: "="):
                if endsWithAttribute(tail) { return true }
                tail = 0
            case UInt8(ascii: " "), UInt8(ascii: "\t"), UInt8(ascii: "\n"), UInt8(ascii: "\r"):
                if tail != 0, tail & 0xFF != 0x20 { tail = tail << 8 | 0x20 }
            default:
                tail = tail << 8 | UInt64(byte | 0x20)
            }
            index += 1
        }
        return false
    }

    /// `tail` (`mayHoldAnchor(bytes:)`'s register, perhaps a space at its
    /// end) ends with ` id` or ` name`: an attribute name after white space.
    private static func endsWithAttribute(_ tail: UInt64) -> Bool {
        let letters = tail & 0xFF == 0x20 ? tail >> 8 : tail
        return letters & 0xFF_FFFF == 0x20_69_64                // " id"
            || letters & 0xFF_FFFF_FFFF == 0x20_6E_61_6D_65     // " name"
    }

    /// The share of `text` (a text block's string) before the anchor
    /// `name`: where it is in its row before the row's view can say
    /// (`FootnoteAim.contentTop`). Nil when it is not there.
    static func share(of name: String, in text: AttributedString) -> CGFloat? {
        guard let converted = try? NSAttributedString(text, including: \.documentText), converted.length > 0,
              let location = InlineAnchorAttribute.location(of: name, in: converted) else { return nil }
        return CGFloat(location) / CGFloat(converted.length)
    }
}

// MARK: - Section Bounds

/// Where every section of a document starts and ends: ONE rule, read by
/// section copy (`SectionExtractor`) and by folding (`HeadingFolds`), so
/// the copy button and the chevron always mean the same section.
///
/// A section is a heading's (`MarkdownBlock.sectionLevel`: the parser's
/// headings only — constraint "Section copy boundaries"; a list item's
/// heading opens none and ends none) and runs to the first of:
/// - the next heading at its level or higher IN ITS OWN CONTAINER — a
///   heading inside a `<details>` that lies within the section does not end
///   it, so a box inside a section is copied and folded whole;
/// - the end of the heading's own container (`MarkdownBlock.container`):
///   a heading inside a `<details>` never takes what follows the box;
/// - the footnote list (rows only: it is drawn after everything, so a fold
///   never takes it; its definitions stay wherever the text has them);
/// - the end of the document.
///
/// One pass with a stack of the sections still open, after one pass that
/// finds where each container's body ends: O(blocks + containers),
/// whatever the nesting.
enum SectionBounds {
    struct Section: Equatable {
        /// The heading's row in the parse.
        let row: Int
        /// The first row after the section.
        let end: Int
        /// The first source line after the section — the next heading's
        /// line, or the line of the tag that closes the heading's container
        /// (`HTMLContainer.closingLine`, so a copy never holds a stray
        /// `</details>`); nil: to the end of the text.
        let endLine: Int?
        let blockId: String

        /// The rows a fold hides — never the heading itself.
        var body: Range<Int> { (row + 1)..<max(row + 1, end) }
    }

    static func sections(of blocks: [MarkdownBlock]) -> [Section] {
        // Each container's body end (one past its last row, nested bodies
        // included) and its closing line, by container id. A child's id is
        // higher than its parent's, so one backward sweep carries the ends up.
        var bodyEnd: [Int] = []
        var parent: [Int?] = []
        var closingLine: [Int?] = []
        func make(_ id: Int) {
            guard id >= bodyEnd.count else { return }
            let missing = id + 1 - bodyEnd.count
            bodyEnd += repeatElement(0, count: missing)
            parent += repeatElement(nil, count: missing)
            closingLine += repeatElement(nil, count: missing)
        }
        for row in blocks.indices {
            if let opened = blocks[row].opensContainer, opened.id >= 0 {
                make(opened.id)
                parent[opened.id] = opened.parent
                closingLine[opened.id] = opened.closingLine
                bodyEnd[opened.id] = max(bodyEnd[opened.id], row + 1)
            }
            if let id = blocks[row].container, id >= 0 {
                make(id)
                bodyEnd[id] = max(bodyEnd[id], row + 1)
            }
        }
        for id in bodyEnd.indices.reversed() {
            if let up = parent[id], up >= 0, up < id { bodyEnd[up] = max(bodyEnd[up], bodyEnd[id]) }
        }

        struct Open {
            let index: Int
            let level: Int
            let container: Int?
            /// The row its container's body ends at (the document's end
            /// outside any container).
            let limit: Int
            let closingLine: Int?
        }
        var open: [Open] = []
        var heads: [(row: Int, id: String)] = []
        var ends: [(row: Int, line: Int?)] = []
        // The stack holds sections whose containers nest: the newest is in
        // the innermost one, so the first to reach its limit is on top.
        for row in blocks.indices {
            while let top = open.last, top.limit <= row {
                ends[top.index] = (top.limit, top.closingLine)
                open.removeLast()
            }
            let block = blocks[row]
            if block.isFootnoteList {
                while let top = open.popLast() { ends[top.index] = (row, nil) }
                continue
            }
            guard let level = block.sectionLevel else { continue }
            let container = block.container.flatMap { $0 >= 0 && $0 < bodyEnd.count ? $0 : nil }
            // Rows read from the heading's own line (the pictures an HTML
            // heading's leading images are split into) stand above it: the
            // closed section ends before them.
            var cut = row
            while cut > 0, blocks[cut - 1].sourceLine == block.sourceLine, blocks[cut - 1].sectionLevel == nil {
                cut -= 1
            }
            while let top = open.last, top.container == container, top.level >= level {
                ends[top.index] = (max(cut, heads[top.index].row + 1), block.sourceLine)
                open.removeLast()
            }
            open.append(Open(index: heads.count, level: level, container: container,
                             limit: container.map { bodyEnd[$0] } ?? blocks.count,
                             closingLine: container.flatMap { closingLine[$0] }))
            heads.append((row: row, id: block.id))
            ends.append((blocks.count, nil))
        }
        while let top = open.popLast() { ends[top.index] = (min(top.limit, blocks.count), top.closingLine) }

        var sections: [Section] = []
        sections.reserveCapacity(heads.count)
        for (index, head) in heads.enumerated() {
            sections.append(Section(row: head.row, end: ends[index].row, endLine: ends[index].line, blockId: head.id))
        }
        return sections
    }
}

// MARK: - Section Extractor

/// Extracts the raw markdown of a section: from its heading line to where
/// `SectionBounds` ends it (the next heading of the same or a higher level
/// in the same container, or the tag that closes the heading's container),
/// trimming trailing blanks.
///
/// Section boundaries come from the parser — the blocks' heading rows and
/// `sourceLine`s, the containers' closing lines; the parser is the single
/// authority on what counts as a heading (it already skips `#` lines inside
/// fenced code blocks and multi-line math). An earlier implementation
/// re-scanned the raw text with its own heading regex and diverged from the
/// parser on exactly those cases, copying the wrong section.
enum SectionExtractor {

    /// `blocks`: the parse `text` was read into (the one `entry` comes
    /// from). Nil for a heading that opens no section.
    static func extractSection(from text: String, entry: ToCEntry, blocks: [MarkdownBlock]) -> String? {
        guard let section = SectionBounds.sections(of: blocks).first(where: { $0.blockId == entry.id }) else {
            return nil
        }
        let lines = text.components(separatedBy: "\n")
        let start = entry.sourceLine
        guard start >= 0 && start < lines.count else { return nil }

        let end = min(max(section.endLine ?? lines.count, start), lines.count)
        guard end > start else { return nil }

        var copied = Array(lines[start..<end])
        while let last = copied.last, MarkdownRenderer.isBlankLine(last) {
            copied.removeLast()
        }
        return copied.joined(separator: "\n")
    }
}
