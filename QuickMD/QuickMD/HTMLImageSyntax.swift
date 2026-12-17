import Foundation

// MARK: - HTML <img> Lines (v1.11 T-C)
//
// READMEs centre their logos with raw HTML:
//
//     <p align="center">
//       <img src="logo.png" width="200" alt="Logo">
//     </p>
//
// QuickMD never renders HTML (no WebKit for document content), so before this
// every such line was literal text. This scanner recognises exactly one narrow
// shape: a line that, after trimming, is NOTHING BUT `<img>` tags and a fixed
// set of layout wrapper tags, separated by whitespace or no-break spaces.
// Each `<img>` becomes an ordinary `.image` block (same `ImageSource`/
// `ImageLoader` path as a Markdown image); a line of wrappers alone produces
// no block at all. Any other HTML — another tag name,
// text next to a tag, an `<img>` inside a paragraph — is not recognised and
// stays literal text, exactly as before.
//
// The tag grammar follows CommonMark's raw-HTML definitions (tag names
// `[A-Za-z][A-Za-z0-9-]*`, attribute names `[A-Za-z_:][A-Za-z0-9_.:-]*`,
// double/single-quoted or unquoted values), case-insensitive.
//
// Why bytes: an `<img src="data:…">` line can be megabytes. Every delimiter
// here is ASCII, so the scan runs once over the UTF-8 buffer (no regex, no
// backtracking), and a line that does not START with `<` is rejected before
// its buffer is touched at all.

enum HTMLImageSyntax {

    /// One `<img>` tag of a recognised line.
    struct Tag: Sendable, Equatable {
        /// `src`, entities decoded, surrounding whitespace trimmed. Never empty.
        let url: String
        /// `alt`, entities decoded, whitespace runs collapsed ("" when absent).
        let alt: String
        /// `width` when it is one of the understood forms (see `width(from:)`).
        let width: ImageWidth?
        /// The `href` of an `<a>` that is open around this tag IN THE SAME
        /// scanned text (`<a href="…"><img …></a>` on one line), entities
        /// decoded, whitespace trimmed; nil otherwise. An `<a>` on a line of
        /// its own is a wrapper-only line and its link is not carried over.
        var link: String? = nil
        /// Whitespace or a no-break space between this tag and the previous
        /// image of the scanned text (GitHub: a gap; touching tags: none).
        var spaceBefore = false
        /// A `<br>` between this tag and the previous image (GitHub: `<br>`,
        /// the next line of an image row).
        var breakBefore = false
        /// Line breaks between the start of the scanned text and this tag's
        /// `<` — the parser maps it to the line the tag STARTS on, which is
        /// the block's `sourceLine` (a multi-line tag is scanned joined).
        let lineOffset: Int
        /// Its `id` (`HTMLBlockSyntax.anchorName(ofValue:)`, v1.18): a target
        /// of `#id` links, on its picture's block.
        var id: String? = nil
    }

    /// A layout tag of a recognised line (`<p align="center">`, `</div>`,
    /// `<center>`; #68 T3), as `HTMLBlockSyntax.containerLine` reports the
    /// same tag on a layout line of text: the page's alignment moves there.
    struct Layout: Equatable {
        let tag: HTMLBlockSyntax.LayoutTag
        /// How many images of the scanned text come before it: the images
        /// from there on are inside (or outside) what it opens (closes).
        let beforeImage: Int
    }

    /// The layout tags of a scanned text, in order. The first is kept in
    /// place: a line of one layout tag (`</div>`, `<p align="center">`, the
    /// usual case) allocates nothing, and the parser scans such a line
    /// several times (review C1: a `</div>` line costs what it did before
    /// layout tags were read).
    struct LayoutList: RandomAccessCollection, Equatable {
        private var first: Layout?
        private var rest: [Layout] = []

        var startIndex: Int { 0 }
        var endIndex: Int { first == nil ? 0 : 1 + rest.count }
        subscript(position: Int) -> Layout { position == 0 ? first! : rest[position - 1] }

        mutating func append(_ layout: Layout) {
            if first == nil { first = layout } else { rest.append(layout) }
        }
    }

    /// What a line of nothing but recognised tags holds (`LineScan.tags`).
    struct Tags: Equatable {
        /// EMPTY for a wrapper-only line (`<p align="center">`, `</p>`, …).
        let images: [Tag]
        /// The line is nothing but `<br>` tags — the parser turns it into a
        /// hard break of the paragraph above.
        let lineBreakOnly: Bool
        /// A `<br>` follows the last image (the next line's first picture
        /// starts a new line of the row).
        let endsWithBreak: Bool
        /// Its layout tags, in order.
        var layout = LayoutList()
        /// An `<a href>` is still open at its end: the lines below, up to
        /// its `</a>`, may be its content (`MarkdownBlockParser
        /// .htmlImageLine` joins them).
        var opensLink = false
        /// An `</a>` comes before any `<a>` of its own: it closes a link
        /// opened above.
        var closesLinkAbove = false
        /// Its first tag is a layout tag (`<p …>`, `</div>`): a wrapper-only
        /// line so led starts an HTML block (kind 6) — a layout line; one
        /// led by any other tag (`<br><p>`) starts none.
        var leadsWithLayout = false
    }

    enum LineScan: Equatable {
        /// Nothing but recognised tags and whitespace (`Tags`).
        case tags(Tags)
        /// Recognised tags so far, then the text ends INSIDE an `<img` tag
        /// (no closing `>` yet): the parser may join following lines and scan
        /// again. Any other unterminated tag is simply not recognised.
        case unterminatedImage
    }

    /// Wrapper tags that may surround or sit next to `<img>` and are dropped.
    /// Opening forms may carry attributes (`<p align="center">`, `<a href=…>`,
    /// `<source srcset=…>`). An `<a href>` is kept for the images inside it
    /// on the same line (`Tag.link`): a click on them follows it. The table
    /// tags (`HTMLBlockSyntax.tableTags`, #68 T9) are layout wrappers: a
    /// `<tr>` or `</td></tr>` line is a wrapper-only line, and `<td><img
    /// …></td>` a line of pictures. `</img>` closes nothing (`<img>` is
    /// void) and draws nothing, as a browser ignores it (the
    /// all-contributors footer's `<img …>⏎<a …>…</a>⏎</img>`).
    private static let openingWrappers: Set<String> = Set(["p", "div", "center", "a", "picture", "source", "br"])
        .union(HTMLBlockSyntax.tableTags)
    private static let closingWrappers: Set<String> = Set(["p", "div", "center", "a", "picture", "img"])
        .union(HTMLBlockSyntax.tableTags)

    /// Classifies a line (or several joined with `\n`), see `LineScan`. Nil
    /// when the text is anything else — including an empty or blank line.
    static func scan(_ line: Substring) -> LineScan? {
        // Unicode-whitespace trim like `InlineSyntaxScanner.standaloneImages`;
        // only the two ends are walked.
        let scalars = line.unicodeScalars
        // Cheap reject for every non-HTML line, BEFORE the end is walked and
        // before any buffer access (which may have to copy a bridged multi-MB
        // string). Every line of a document is scanned several times.
        guard let first = scalars.firstIndex(where: { !isUnicodeWhitespace($0) }), scalars[first] == "<",
              let last = scalars.lastIndex(where: { !isUnicodeWhitespace($0) }) else { return nil }
        return withBytes(Substring(scalars[first...last])) { scanTags($0) }
    }

    /// `Unicode.Scalar.Properties.isWhitespace`, an ASCII scalar answered
    /// without the property table (White_Space in ASCII: U+0009–U+000D and
    /// the space): the trim asks it at both ends of every scanned line.
    private static func isUnicodeWhitespace(_ scalar: Unicode.Scalar) -> Bool {
        scalar.isASCII ? scalar.value == 0x20 || (0x09...0x0D).contains(scalar.value) : scalar.properties.isWhitespace
    }

    // MARK: Pictures and text in one layout text (#68 T9, D2)

    /// A piece of a layout text that holds pictures AND text
    /// (`pictureSplit`), in source order.
    enum TextPiece: Equatable {
        /// Pictures with nothing but white space, `<br>` and wrapper tags
        /// between them — what `scan` reads as a line of pictures: one
        /// picture, or one row of them.
        case pictures([Tag])
        /// The text between them, its tags balanced: a pair the pictures
        /// cut (`<a href="u"><img …><br><b>Ana</b></a>`) is opened again
        /// before the text and closed after it, so the inline pass pairs it
        /// (K12) and no half of it is drawn raw.
        case text(String)

        var isPictures: Bool {
            if case .pictures = self { return true }
            return false
        }
    }

    /// A layout text — a cell's (`<td align="center"><img …><br>Swift
    /// </td>`), a `<p align="center">` line's — that holds a picture and
    /// text, cut into its pictures and its text in source order, as a
    /// browser stacks them: the all-contributors table (`<a href><img …/>
    /// <br /><sub><b>Name</b></sub></a><br /><a href="#code">💻</a>`) is
    /// the linked picture, then "Name" (linked) and "💻" below it. A run of
    /// pictures is what `scan` reads (an `<a href>` around one keeps its
    /// link, the `<br>` beside it is the run's); the text between runs is a
    /// text piece. Text with no visible character (a lone `<a href>`, a
    /// `<br>`) is no piece. Nil — the text stays as written — when it holds
    /// no `<img`, opens a comment, or holds a picture `scan` does not read.
    /// Linear: one lex, one walk, one `scan` per run.
    static func pictureSplit(_ text: Substring) -> [TextPiece]? {
        guard holdsImageTag(text) else { return nil }
        let placed = HTMLBlockSyntax.placedTags(in: text)
        guard !placed.opensComment else { return nil }
        // A tag the inline pass reads as text (escaped, in a code
        // span or a formula) is text here too: `Use `<img …>` here`.
        let literal = literalTagStarts(in: text)
        // A tag that has a closing tag, open at this point, as written.
        struct Open {
            let name: String
            let source: Substring
            let isLink: Bool
        }
        var open: [Open] = []
        var pieces: [TextPiece] = []
        // The text piece being read: where it starts, what is open there,
        // whether it has a visible character yet.
        var textStart = text.startIndex
        var openAtText: [Open] = []
        var textIsVisible = false
        // The run of pictures being read (nil: none), what is open at it.
        var run: (start: Substring.Index, open: [Open], hasImage: Bool)?

        func emitText(upTo end: Substring.Index, closing: [Open]?) {
            defer { textIsVisible = false }
            guard textIsVisible else { return }
            var shown = openAtText.map { String($0.source) }.joined() + text[textStart..<end]
            if let closing { shown += closing.reversed().map { "</\($0.name)>" }.joined() }
            let trimmed = shown.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty { pieces.append(.text(trimmed)) }
        }
        /// Ends the run at `end`: a run with a picture is a piece (the text
        /// before it one too); one without is the text's.
        func endRun(at end: Substring.Index) -> Bool {
            guard let current = run else { return true }
            run = nil
            guard current.hasImage else { return true }
            let link = current.open.last(where: \.isLink).map { String($0.source) } ?? ""
            guard case .tags(let tags)? = scan((link + text[current.start..<end])[...]), !tags.images.isEmpty
            else { return false }
            emitText(upTo: current.start, closing: current.open)
            pieces.append(.pictures(tags.images))
            textStart = end
            openAtText = open
            return true
        }

        var cursor = text.startIndex
        for (tag, range) in placed.tags {
            if !literal.isEmpty, literal.contains(text.utf8.distance(from: text.startIndex, to: range.lowerBound)) {
                continue
            }
            if !isBlank(text[cursor..<range.lowerBound]) {
                guard endRun(at: cursor) else { return nil }
                textIsVisible = true
            }
            let isPicture = tag.name == "img"
            // `</br>` joins the run as `<br>` does (`scanTag` reads both
            // as a break): else the text after the picture opened on it.
            if isPicture || (tag.isClosing ? closingWrappers : openingWrappers).contains(tag.name) || tag.name == "br" {
                if run == nil { run = (range.lowerBound, open, false) }
                if isPicture { run?.hasImage = true }
            } else {
                // A tag is no visible text (its content is); a run ends at it.
                guard endRun(at: range.lowerBound) else { return nil }
            }
            if hasClosingTag(tag.name) {
                if !tag.isClosing {
                    open.append(Open(name: tag.name, source: text[range],
                                     isLink: tag.name == "a" && tag.hasAttribute("href")))
                    // Every text piece re-opens what is open; a
                    // deeper nest than any cell holds stays as written (k
                    // open tags over k pictures cost k² otherwise).
                    if open.count > maxReopened { return nil }
                } else if let index = open.lastIndex(where: { $0.name == tag.name }) {
                    open.removeSubrange(index...)
                }
            }
            cursor = range.upperBound
        }
        if !isBlank(text[cursor...]) {
            guard endRun(at: cursor) else { return nil }
            textIsVisible = true
        }
        // Read from the pieces, not a flag `endRun` sets: the Debug
        // build's flow check does not see a local function's writes and
        // warned that the line after this guard never runs.
        guard endRun(at: text.endIndex), pieces.contains(where: \.isPictures) else { return nil }
        emitText(upTo: text.endIndex, closing: nil)
        return pieces
    }

    /// How many open tags a text piece re-opens at most: a deeper nest
    /// than any cell holds is left as written (`pictureSplit` nil).
    private static let maxReopened = 32

    /// The UTF-8 offsets (from `text.startIndex`) of the `<`s the
    /// inline pass reads as text — escaped (`\<`), inside a code span or a
    /// formula — walked as `HTMLBlockSyntax.unclosedCommentStart` walks.
    private static func literalTagStarts(in text: Substring) -> Set<Int> {
        guard text.utf8.contains(where: { $0 == UInt8(ascii: "`") || $0 == UInt8(ascii: "\\")
            || $0 == UInt8(ascii: "$") }) else { return [] }
        let string = String(text)
        let bytes = string.utf8
        let codeSpans = InlineSyntaxScanner.CodeSpanTable(string)
        var formulas = InlineMathSegmenter.Cursor(string, codeSpans: codeSpans)
        var literal: Set<Int> = []
        func markTags(from start: String.Index, to stop: String.Index) {
            var i = start
            while i < stop {
                if bytes[i] == UInt8(ascii: "<") { literal.insert(bytes.distance(from: bytes.startIndex, to: i)) }
                i = bytes.index(after: i)
            }
        }
        var index = string.startIndex
        while index < string.endIndex {
            let offset = bytes.distance(from: bytes.startIndex, to: index)
            if !formulas.formulas.isEmpty, let formula = formulas.formula(at: offset) {
                formulas.pass()
                let stop = bytes.index(bytes.startIndex, offsetBy: formula.end)
                markTags(from: index, to: stop)
                index = stop
                continue
            }
            let byte = bytes[index]
            let next = bytes.index(after: index)
            if byte == UInt8(ascii: "\\"), next < string.endIndex, bytes[next] < 0x80,
               MarkdownTheme.escapableChars.contains(Character(Unicode.Scalar(bytes[next]))) {
                if bytes[next] == UInt8(ascii: "<") { literal.insert(offset + 1) }
                index = bytes.index(after: next)
                continue
            }
            if byte == UInt8(ascii: "`") {
                let span = codeSpans.span(at: string[index...])
                if span.content != nil { markTags(from: index, to: span.end) }
                index = span.end
                continue
            }
            index = next
        }
        return literal
    }

    /// Whether `text` holds `<img` in any case: the one test every layout
    /// text pays before `pictureSplit` lexes it.
    private static func holdsImageTag(_ text: Substring) -> Bool {
        var bytes = text.utf8.makeIterator()
        var matched = 0
        let expected: [UInt8] = [UInt8(ascii: "<"), UInt8(ascii: "i"), UInt8(ascii: "m"), UInt8(ascii: "g")]
        while let byte = bytes.next() {
            let lowered = matched == 0 ? byte : byte | 0x20
            if lowered == expected[matched] {
                matched += 1
                if matched == expected.count { return true }
            } else {
                matched = byte == UInt8(ascii: "<") ? 1 : 0
            }
        }
        return false
    }

    /// White space and no-break spaces (`&nbsp;`) only, as `scan` reads
    /// what stands between two tags of a line of pictures.
    private static func isBlank(_ text: Substring) -> Bool {
        guard !text.allSatisfy(\.isWhitespace) else { return true }
        return text.replacingOccurrences(of: "&nbsp;", with: " ", options: .caseInsensitive).allSatisfy(\.isWhitespace)
    }

    /// The names without a closing tag (void elements): they open nothing.
    private static let voidNames: Set<String> = ["br", "img", "hr", "source", "col", "wbr", "input", "area",
                                                 "embed", "track", "meta", "link", "param", "base"]
    private static func hasClosingTag(_ name: String) -> Bool { !voidNames.contains(name) }

    /// `width` attribute → `ImageWidth`: `120` / `120px` → 120 pt at 100 %
    /// zoom; `50%` → half the column cap. Decimals are accepted; zero,
    /// negative, empty or any other unit/garbage → nil (the attribute is
    /// ignored and the image's own width applies, like a Markdown image).
    /// One `;` at the end is read past (`100px;`, as the all-contributors
    /// generator writes every avatar's width, CSS-like): a browser reads the
    /// number before it; ignored here, an avatar was drawn at its file's
    /// own size (GitHub serves 460 px) instead of 100.
    static func width(from raw: String) -> ImageWidth? {
        var text = Substring(raw.trimmingCharacters(in: .whitespaces))
        if text.hasSuffix(";") {
            text = text.dropLast()
            while text.last?.isWhitespace == true { text = text.dropLast() }
        }
        var isPercent = false
        if text.hasSuffix("%") {
            isPercent = true
            text = text.dropLast()
        } else if text.lowercased().hasSuffix("px") {
            text = text.dropLast(2)
        }
        // Digits with at most one decimal point — `Double("1e3")`, "inf",
        // "0x10" and friends must not slip through.
        guard !text.isEmpty,
              text.allSatisfy({ $0.isASCII && ($0.isNumber || $0 == ".") }),
              text.filter({ $0 == "." }).count <= 1,
              let value = Double(text), value > 0 else { return nil }
        return isPercent ? .fraction(CGFloat(value / 100)) : .points(CGFloat(value))
    }

    /// Decodes the character references an attribute value realistically
    /// carries: `&amp;` `&lt;` `&gt;` `&quot;` `&apos;` and numeric `&#NN;` /
    /// `&#xNN;`. Anything else (unknown names, invalid code points, a bare
    /// `&`) is kept literally. One linear pass; no `&` → the input unchanged.
    static func decodeEntities(_ text: String) -> String {
        guard text.utf8.contains(UInt8(ascii: "&")) else { return text }
        var out = String.UnicodeScalarView()
        let scalars = text.unicodeScalars
        var i = scalars.startIndex
        while i < scalars.endIndex {
            if scalars[i] == "&", let (decoded, next) = entity(in: scalars, at: i) {
                out.append(decoded)
                i = next
            } else {
                out.append(scalars[i])
                i = scalars.index(after: i)
            }
        }
        return String(out)
    }

    // MARK: Entities

    /// The reference starting at `start` (an `&`): its scalar and the index
    /// past the `;`. Names are at most a few characters, so the look-ahead is
    /// bounded — never a scan over a payload.
    private static func entity(in scalars: String.UnicodeScalarView,
                               at start: String.Index) -> (Unicode.Scalar, String.Index)? {
        var body = ""
        var i = scalars.index(after: start)
        while i < scalars.endIndex, body.unicodeScalars.count <= 10 {
            let scalar = scalars[i]
            if scalar == ";" {
                guard let decoded = decodeEntityBody(body) else { return nil }
                return (decoded, scalars.index(after: i))
            }
            body.unicodeScalars.append(scalar)
            i = scalars.index(after: i)
        }
        return nil
    }

    private static func decodeEntityBody(_ body: String) -> Unicode.Scalar? {
        switch body {
        case "amp": return "&"
        case "lt": return "<"
        case "gt": return ">"
        case "quot": return "\""
        case "apos": return "'"
        // A real U+00A0: `alt` collapses it to a space with other whitespace;
        // between tags `skipSeparators` treats it as whitespace.
        case "nbsp": return "\u{00A0}"
        default: break
        }
        guard body.hasPrefix("#") else { return nil }
        let digits = body.dropFirst()
        let value: UInt32?
        if digits.first == "x" || digits.first == "X" {
            let hex = digits.dropFirst()
            value = hex.isEmpty || !hex.allSatisfy(\.isHexDigit) ? nil : UInt32(hex, radix: 16)
        } else {
            value = digits.isEmpty || !digits.allSatisfy({ $0.isASCII && $0.isNumber }) ? nil : UInt32(digits)
        }
        // U+0000 is not a character a URL or caption may contain.
        guard let value, value != 0 else { return nil }
        return Unicode.Scalar(value)
    }

    // MARK: Byte access

    private typealias Bytes = UnsafeBufferPointer<UInt8>

    /// Same contract as `InlineSyntaxScanner.withBytes`: native strings hand
    /// out their storage, a bridged NSString is copied once.
    private static func withBytes<R>(_ text: Substring, _ body: (Bytes) -> R) -> R {
        if let result = text.utf8.withContiguousStorageIfAvailable(body) { return result }
        var copy = String(text)
        copy.makeContiguousUTF8()
        return copy.utf8.withContiguousStorageIfAvailable(body)!
    }

    private static func isWhitespace(_ byte: UInt8) -> Bool {
        byte == 0x20 || (byte >= 0x09 && byte <= 0x0D)
    }

    private static func isLetter(_ byte: UInt8) -> Bool {
        (byte >= UInt8(ascii: "a") && byte <= UInt8(ascii: "z"))
            || (byte >= UInt8(ascii: "A") && byte <= UInt8(ascii: "Z"))
    }

    private static func isDigit(_ byte: UInt8) -> Bool {
        byte >= UInt8(ascii: "0") && byte <= UInt8(ascii: "9")
    }

    private static func string(_ bytes: Bytes, _ range: Range<Int>) -> String {
        String(decoding: Bytes(rebasing: bytes[range]), as: UTF8.self)
    }

    // MARK: Scanner

    /// Raw attribute values of one `<img>` (first occurrence wins, as in HTML).
    private struct ImageAttributes {
        var src: Range<Int>?
        var alt: Range<Int>?
        var width: Range<Int>?
        /// `href` of an `<a>` tag (only read for `a`).
        var href: Range<Int>?
        /// `align` of a layout tag (only read for `p`, `div` and the table
        /// tags).
        var align: Range<Int>?
        /// `id` of a layout tag or an `<img>` (v1.18: a link target,
        /// `LayoutTag.id`, `Tag.id`).
        var id: Range<Int>?
    }

    private enum TagResult {
        /// `link`: an opening `<a>`'s href (`.some(nil)` for `<a>` without
        /// one), `.none` for every other wrapper; `closesLink` for `</a>`.
        case wrapper(end: Int, isLineBreak: Bool, link: Range<Int>?? = nil, closesLink: Bool = false,
                     layout: HTMLBlockSyntax.LayoutTag? = nil)
        case image(ImageAttributes, end: Int)
        /// The text ended inside an `<img` tag.
        case unterminatedImage
        case invalid
    }

    private static func scanTags(_ bytes: Bytes) -> LineScan? {
        var images: [Tag] = []
        var i = 0
        // Line breaks are counted incrementally up to each tag start, so the
        // whole scan stays linear.
        var newlines = 0
        var counted = 0
        var onlyLineBreaks = true
        // The href of the `<a>` open at this point of the text, if any.
        var openLink: Range<Int>?
        // What stood between the previous image and the next one.
        var pendingSpace = false
        var pendingBreak = false
        var layout = LayoutList()
        var closesLinkAbove = false
        var sawLink = false
        var leadsWithLayout = false
        var isFirstTag = true
        while i < bytes.count {
            guard bytes[i] == UInt8(ascii: "<") else { return nil }
            while counted < i {
                if bytes[counted] == 0x0A { newlines += 1 }
                counted += 1
            }
            switch scanTag(bytes, at: i) {
            case .invalid:
                return nil
            case .unterminatedImage:
                return .unterminatedImage
            case .wrapper(let end, let isLineBreak, let link, let closesLink, let tag):
                onlyLineBreaks = onlyLineBreaks && isLineBreak
                if isLineBreak { pendingBreak = true }
                if let link {
                    openLink = link
                    sawLink = true
                }
                if closesLink {
                    if !sawLink { closesLinkAbove = true }
                    openLink = nil
                }
                if let tag {
                    if isFirstTag { leadsWithLayout = true }
                    layout.append(Layout(tag: tag, beforeImage: images.count))
                    // The next cell's picture never touches this cell's
                    // (`</td><td>`): a gap, as a browser's cells have. A
                    // row (or table) opened after a picture of the line
                    // (`…</td></tr><tr><td><img …>`) starts a line of its own.
                    if !tag.isClosing, HTMLBlockSyntax.isCellTag(tag.name) { pendingSpace = true }
                    if !tag.isClosing, !images.isEmpty, HTMLBlockSyntax.isRowBoundaryTag(tag.name) {
                        pendingBreak = true
                    }
                }
                isFirstTag = false
                i = end
            case .image(let attributes, let end):
                guard var tag = makeTag(bytes, attributes, lineOffset: newlines) else { return nil }
                if let openLink {
                    let href = decodeEntities(string(bytes, openLink)).trimmingCharacters(in: .whitespacesAndNewlines)
                    if !href.isEmpty { tag.link = href }
                }
                tag.spaceBefore = pendingSpace
                tag.breakBefore = pendingBreak
                pendingSpace = false
                pendingBreak = false
                images.append(tag)
                isFirstTag = false
                i = end
            }
            let next = skipSeparators(bytes, from: i)
            if next > i { pendingSpace = true }
            i = next
        }
        return .tags(Tags(images: images, lineBreakOnly: images.isEmpty && onlyLineBreaks,
                          endsWithBreak: !images.isEmpty && pendingBreak, layout: layout,
                          opensLink: openLink != nil, closesLinkAbove: closesLinkAbove,
                          leadsWithLayout: leadsWithLayout))
    }

    /// What may sit BETWEEN (or after) tags: ASCII whitespace, a literal
    /// U+00A0 (UTF-8 `C2 A0`), and the no-break-space references `&nbsp;`,
    /// `&#160;`, `&#xA0;` — the README logo row `<img …>&nbsp;<img …>`.
    private static func skipSeparators(_ bytes: Bytes, from start: Int) -> Int {
        var i = start
        while i < bytes.count {
            if isWhitespace(bytes[i]) { i += 1; continue }
            if bytes[i] == 0xC2, i + 1 < bytes.count, bytes[i + 1] == 0xA0 { i += 2; continue }
            if bytes[i] == UInt8(ascii: "&"), let length = nbspReferenceLength(bytes, at: i) { i += length; continue }
            break
        }
        return i
    }

    private static let nbspReferences: [[UInt8]] = ["&nbsp;", "&#160;", "&#xA0;", "&#xa0;", "&#Xa0;", "&#XA0;"]
        .map { Array($0.utf8) }

    private static func nbspReferenceLength(_ bytes: Bytes, at start: Int) -> Int? {
        for reference in nbspReferences where start + reference.count <= bytes.count {
            if bytes[start..<(start + reference.count)].elementsEqual(reference) { return reference.count }
        }
        return nil
    }

    /// An `<img>` without a usable `src` is not an image: the whole line then
    /// stays text (the conservative reading — it is HTML we cannot show).
    private static func makeTag(_ bytes: Bytes, _ attributes: ImageAttributes, lineOffset: Int) -> Tag? {
        guard let srcRange = attributes.src else { return nil }
        let url = decodeEntities(string(bytes, srcRange)).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !url.isEmpty else { return nil }
        let alt = attributes.alt.map {
            decodeEntities(string(bytes, $0))
                .split(whereSeparator: { $0.isWhitespace })
                .joined(separator: " ")
        } ?? ""
        let width = attributes.width.flatMap { self.width(from: decodeEntities(string(bytes, $0))) }
        return Tag(url: url, alt: alt, width: width, lineOffset: lineOffset,
                   id: attributes.id.flatMap { HTMLBlockSyntax.anchorName(ofValue: string(bytes, $0)) })
    }

    /// `HTMLBlockSyntax.layoutTags` asked by comparison for the commonest
    /// names first: every wrapper tag of every scan asks it.
    private static func isLayoutName(_ name: String) -> Bool {
        name == "div" || name == "p" || name == "center" || HTMLBlockSyntax.isTableTag(name)
    }

    /// One tag starting at `start` (a `<`).
    private static func scanTag(_ bytes: Bytes, at start: Int) -> TagResult {
        var i = start + 1
        let isClosing = i < bytes.count && bytes[i] == UInt8(ascii: "/")
        if isClosing { i += 1 }

        let nameStart = i
        guard i < bytes.count, isLetter(bytes[i]) else { return .invalid }
        while i < bytes.count, isLetter(bytes[i]) || isDigit(bytes[i]) || bytes[i] == UInt8(ascii: "-") { i += 1 }
        let name = string(bytes, nameStart..<i).lowercased()

        if isClosing {
            // `</br>` is a line break as `<br>` is (browsers; GitHub draws
            // one, `HTMLBlockSyntax.lineBreakEnd`).
            guard closingWrappers.contains(name) || name == "br" else { return .invalid }
            while i < bytes.count, isWhitespace(bytes[i]) { i += 1 }
            guard i < bytes.count, bytes[i] == UInt8(ascii: ">") else { return .invalid }
            let layout = isLayoutName(name) ? HTMLBlockSyntax.LayoutTag(name: name, isClosing: true, alignment: nil) : nil
            return .wrapper(end: i + 1, isLineBreak: name == "br", closesLink: name == "a", layout: layout)
        }

        let isImage = name == "img"
        let isLink = name == "a"
        let isLayout = isLayoutName(name)
        guard isImage || openingWrappers.contains(name) else { return .invalid }
        // Running off the end is only interesting for `<img`: the parser
        // joins the following lines and tries again.
        let unterminated: TagResult = isImage ? .unterminatedImage : .invalid
        var attributes = ImageAttributes()

        while true {
            let gapStart = i
            while i < bytes.count, isWhitespace(bytes[i]) { i += 1 }
            guard i < bytes.count else { return unterminated }

            if bytes[i] == UInt8(ascii: ">") {
                i += 1
                break
            }
            if bytes[i] == UInt8(ascii: "/") {
                guard i + 1 < bytes.count else { return unterminated }
                guard bytes[i + 1] == UInt8(ascii: ">") else { return .invalid }
                i += 2
                break
            }
            // Attributes are separated from the name and from each other by
            // whitespace (`<img"x">` / `<imgsrc=…>` are not tags).
            guard i > gapStart else { return .invalid }

            // Attribute name: [A-Za-z_:][A-Za-z0-9_.:-]*
            let attrStart = i
            guard isLetter(bytes[i]) || bytes[i] == UInt8(ascii: "_") || bytes[i] == UInt8(ascii: ":") else {
                return .invalid
            }
            while i < bytes.count, isLetter(bytes[i]) || isDigit(bytes[i])
                    || bytes[i] == UInt8(ascii: "_") || bytes[i] == UInt8(ascii: ".")
                    || bytes[i] == UInt8(ascii: ":") || bytes[i] == UInt8(ascii: "-") { i += 1 }
            let attrEnd = i

            // Optional `= value` (whitespace allowed around `=`).
            var probe = i
            while probe < bytes.count, isWhitespace(bytes[probe]) { probe += 1 }
            var value: Range<Int>?
            if probe < bytes.count, bytes[probe] == UInt8(ascii: "=") {
                i = probe + 1
                while i < bytes.count, isWhitespace(bytes[i]) { i += 1 }
                guard i < bytes.count else { return unterminated }
                let quote = bytes[i]
                if quote == UInt8(ascii: "\"") || quote == UInt8(ascii: "'") {
                    var close = i + 1
                    while close < bytes.count, bytes[close] != quote { close += 1 }
                    guard close < bytes.count else { return unterminated }
                    value = (i + 1)..<close
                    i = close + 1
                } else {
                    // Unquoted: no whitespace, `"`, `'`, `=`, `<`, `>` or backtick.
                    let valueStart = i
                    while i < bytes.count, !isWhitespace(bytes[i]), !isForbiddenUnquoted(bytes[i]) { i += 1 }
                    guard i > valueStart else { return .invalid }
                    value = valueStart..<i
                }
            }

            // Compared in place (no String per attribute): a tag can carry
            // thousands of attributes. height, class, style, … are ignored
            // (the aspect ratio is kept).
            if isLink, attributes.href == nil, equalsLowercased(bytes, attrStart..<attrEnd, "href") {
                attributes.href = value ?? (attrEnd..<attrEnd)
            }
            if isLayout, attributes.align == nil, equalsLowercased(bytes, attrStart..<attrEnd, "align") {
                attributes.align = value ?? (attrEnd..<attrEnd)
            }
            if isLayout || isImage, attributes.id == nil, equalsLowercased(bytes, attrStart..<attrEnd, "id") {
                attributes.id = value ?? (attrEnd..<attrEnd)
            }
            if isImage {
                let name = attrStart..<attrEnd
                let present = value ?? (attrEnd..<attrEnd)
                if attributes.src == nil, equalsLowercased(bytes, name, "src") {
                    attributes.src = present
                } else if attributes.alt == nil, equalsLowercased(bytes, name, "alt") {
                    attributes.alt = present
                } else if attributes.width == nil, equalsLowercased(bytes, name, "width") {
                    attributes.width = present
                }
            }
        }

        if isImage { return .image(attributes, end: i) }
        var layout: HTMLBlockSyntax.LayoutTag?
        if isLayout {
            // `<center>` centres; `<p>` / `<div>` ask through `align`, read
            // as `HTMLBlockSyntax` reads it.
            let alignment: MarkdownBlock.Alignment? = name == "center" ? .center
                : attributes.align.map { HTMLBlockSyntax.alignment(ofValue: bytes[$0]) }
            layout = HTMLBlockSyntax.LayoutTag(name: name, isClosing: false, alignment: alignment,
                                               id: attributes.id.flatMap {
                                                   HTMLBlockSyntax.anchorName(ofValue: string(bytes, $0))
                                               })
        }
        return .wrapper(end: i, isLineBreak: name == "br", link: isLink ? .some(attributes.href) : .none,
                        layout: layout)
    }

    /// ASCII case-insensitive `bytes[range] == name` (`name` is lowercase).
    private static func equalsLowercased(_ bytes: Bytes, _ range: Range<Int>, _ name: StaticString) -> Bool {
        guard range.count == name.utf8CodeUnitCount else { return false }
        let expected = UnsafeBufferPointer(start: name.utf8Start, count: name.utf8CodeUnitCount)
        for (offset, byte) in expected.enumerated() where (bytes[range.lowerBound + offset] | 0x20) != byte {
            return false
        }
        return true
    }

    private static func isForbiddenUnquoted(_ byte: UInt8) -> Bool {
        switch byte {
        case UInt8(ascii: "\""), UInt8(ascii: "'"), UInt8(ascii: "="),
             UInt8(ascii: "<"), UInt8(ascii: ">"), UInt8(ascii: "`"):
            return true
        default:
            return false
        }
    }
}
