//
//  SVGImageDecoder.swift
//  QuickMD
//
//  Fenced ```svg blocks are decoded by macOS itself: NSImage understands SVG
//  data on every supported release (`public.svg-image` is in
//  `NSImage.imageTypes`), so the markup never goes through WebKit and no
//  library is bundled. Shared by the on-screen block (SVGBlockView) and the
//  print/PDF path (PrintableSVGView); kept out of the view file so the unit
//  test target, which compiles model files but no views, can exercise it.
//  Since #32 it also decodes SVG image links / data URIs (`decode(data:)`).
//

import AppKit

enum SVGImageDecoder {
    /// Width/height, viewBox-only and size-less markup all decode (size-less
    /// markup gets its content bounds); a `<script>` element is inert; text
    /// that is not SVG yields nil, which the callers turn into a notice on
    /// screen and a code block in PDF. Off-main safe — the data is immutable
    /// and the result is handed over once.
    nonisolated static func decode(_ source: String) -> NSImage? {
        let trimmed = source.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.contains("<svg") else { return nil }
        return image(from: Data(trimmed.utf8))
    }

    /// The one place both decodes hand markup to CoreSVG: repaired first
    /// (`SVGMarkupRepair` — what CoreSVG would draw wrong, e.g. the text of
    /// GitHub's own workflow badge), then held to the same checks. The size
    /// comes from the root `<svg>`, which the repair never touches.
    private nonisolated static func image(from data: Data) -> NSImage? {
        guard let image = NSImage(data: SVGMarkupRepair.repaired(data)), image.isValid,
              image.size.width > 0, image.size.height > 0 else { return nil }
        return image
    }

    // MARK: - Fenced-block cache

    /// Decoded ```svg blocks, by their markup (an `NSString` key: hashing does
    /// not read the whole markup). NSCache is thread-safe and may evict;
    /// the sizes below never are, so a row keeps its height either way.
    /// Behind `ImageCache` only for its Debug test seam (same NSCache, no
    /// limits, in Release).
    private static let images = ImageCache<NSImage>()
    private static let lock = NSLock()
    /// Decoded size per markup; `.zero` = the markup does not decode.
    private static var sizes: [NSString: CGSize] = [:]
    /// Entries are tiny; the cap only keeps a session-long store bounded.
    static let sizeLimit = 2048

    /// The decoded image if it is cached — what `SVGBlockView` shows at once
    /// when its row is re-created, instead of the loading view.
    nonisolated static func cachedImage(_ source: String) -> NSImage? {
        images.object(forKey: source as NSString)
    }

    #if DEBUG
    /// Unit tests only: see `ImageCache.retainEntriesForTesting`. A test that
    /// asserts the image IS cached must not depend on NSCache keeping it.
    /// Starts the images AND the sizes empty, in both directions (a known
    /// size skips the decode that would cache the image).
    static func retainCachedImagesForTesting(_ retain: Bool) {
        images.retainEntriesForTesting(retain)
        lock.lock()
        sizes.removeAll()
        lock.unlock()
    }
    #endif

    /// The decoded size, if the markup was ever decoded and decodes.
    nonisolated static func cachedSize(_ source: String) -> CGSize? {
        lock.lock()
        defer { lock.unlock() }
        return sizes[source as NSString].flatMap { $0 == .zero ? nil : $0 }
    }

    /// `decode`, through the cache: the view's decode and the measurer's size
    /// share one decode per markup. Off-main safe.
    nonisolated static func decodeCached(_ source: String) -> NSImage? {
        let key = source as NSString
        if let hit = images.object(forKey: key) { return hit }
        lock.lock()
        let known = sizes[key]
        lock.unlock()
        if known == .zero { return nil }
        let image = decode(source)
        if let image { images.setObject(image, forKey: key) }
        lock.lock()
        if sizes.count >= sizeLimit, sizes[key] == nil { sizes.removeAll() }
        sizes[key] = image?.size ?? .zero
        lock.unlock()
        return image
    }

    /// The size `source` decodes to (decoding and caching it if need be), nil
    /// for markup that does not decode — what the measurer sizes the row by.
    nonisolated static func size(of source: String) -> CGSize? {
        if let known = cachedSize(source) { return known }
        return decodeCached(source)?.size
    }

    /// The same decode for SVG that arrives as bytes — a `data:image/svg+xml`
    /// image or a remote `.svg` (shields.io badges are SVG) — once ImageIO has
    /// declined it (`ImageLoader.decodeImage`). Only bytes that START like SVG
    /// markup (`looksLikeSVG`) are handed to `NSImage(data:)` here, never
    /// arbitrary data some other image rep might pick up. Same CoreSVG-only
    /// rule (constraints.md).
    nonisolated static func decode(data: Data) -> NSImage? {
        guard looksLikeSVG(data) else { return nil }
        return image(from: data)
    }

    /// After an optional UTF-8 BOM and whitespace, the data begins with `<svg`,
    /// `<?xml`, `<!--` or `<!DOCTYPE svg` (ASCII case-insensitive). A `<svg`
    /// somewhere further in is NOT enough: that is how an HTML error page or
    /// any text mentioning SVG would reach the decoder.
    nonisolated static func looksLikeSVG(_ data: Data) -> Bool {
        var index = data.startIndex
        if data.count >= 3, data[index] == 0xEF, data[index + 1] == 0xBB, data[index + 2] == 0xBF {
            index += 3
        }
        while index < data.endIndex, [0x20, 0x09, 0x0A, 0x0D, 0x0C].contains(data[index]) {
            index += 1
        }
        let head = data[index..<min(index + 16, data.endIndex)].map { byte -> UInt8 in
            (0x41...0x5A).contains(byte) ? byte + 32 : byte
        }
        return ["<svg", "<?xml", "<!--", "<!doctype svg"].contains { head.starts(with: $0.utf8) }
    }
}

// MARK: - Markup repair

/// CoreSVG — the only SVG renderer QuickMD uses (constraints.md) — draws a few
/// constructs of the most common README pictures wrong in a way a reader sees
/// at once; each is cured by a small rewrite of the markup that means the same
/// to a renderer that follows the SVG specification, so it stays right on a
/// macOS whose CoreSVG already draws them:
///
/// - It positions text only by the `<text>` element's own `x` / `y` and runs
///   every `<tspan>` on from there, ignoring the tspan's `x` / `y`. GitHub's
///   workflow badge puts the position on the tspan alone, so its text was
///   drawn at 0,0 — only the feet of the letters showed at the top edge; text
///   in lines (Figma, Inkscape exports) ran together on one line. Each tspan
///   with an absolute position starts a `<text>` of its own, at that position.
/// - It ignores `fill-opacity` on `<text>` (not on shapes), so the 30 %
///   shadow under every shields.io and GitHub badge text was drawn solid
///   black. The attribute is RENAMED to `opacity` (one fill: the same look),
///   never added, so a CoreSVG that honours it cannot apply it twice.
/// - It draws nothing inside an `<a>` — no shape, no text — so a shields.io
///   badge with a link (`?style=social`, `&link=`) lost its text. A picture
///   is never clicked inside, so an `<a>` outside text becomes a `<g>` with
///   the same attributes.
/// - It draws a red crossed box for an `<image>` it cannot show: one that
///   refers to a file or the web (an SVG decoded from bytes has no folder and
///   never loads anything), one without a picture, one hidden by
///   `visibility="hidden"` / `display="none"` (pepy.tech's download badge
///   carries such an empty, hidden logo). Browsers draw nothing there, and so
///   does a `<g>`, which such an `<image>` becomes; one with a `data:`
///   picture stays.
/// - It draws nothing of a `<switch>`, so a draw.io diagram lost every label
///   written in HTML: draw.io puts it in a `<foreignObject>` (which CoreSVG
///   cannot draw) followed by a plain `<text>` or `<image>` for a renderer
///   without one — and CoreSVG is such a renderer. That switch becomes a
///   `<g>` holding only the fallback (`switchFallsBack`): what the switch
///   itself picks where `foreignObject` is not supported.
///
/// Rules (anything else = the original bytes): a cheap test first, so markup
/// without the shapes reaches NSImage byte-identical, as does markup the
/// rewrite leaves alone; bytes that are not UTF-8 are never scanned; one
/// linear pass (each `<text>` and `<switch>` is looked ahead once);
/// attribute values, comments, CDATA, processing instructions and the content
/// of `<style>`, `<script>` and `<foreignObject>` are copied, never changed
/// (only the foreignObject of such a switch is left out whole); whatever the
/// scanner does not understand (an unclosed or mismatched tag, an unquoted
/// value, a DOCTYPE with an internal subset, a `<text>` inside a `<text>`)
/// leaves the whole markup as it came.
enum SVGMarkupRepair {

    /// `data` repaired, or `data` itself when there is nothing to repair.
    nonisolated static func repaired(_ data: Data) -> Data {
        let result: Data? = data.withUnsafeBytes { raw in
            let bytes = raw.bindMemory(to: UInt8.self)
            guard mayNeedRepair(bytes), isUTF8(bytes) else { return nil }
            var rewriter = Rewriter(bytes)
            return rewriter.run()
        }
        return result ?? data
    }

    /// The cheap test: a `<tspan`, an `<image`, a `<switch`, an `<a`, or a
    /// `<text` and a `fill-opacity` somewhere. Markup without them is never
    /// scanned.
    static func mayNeedRepair(_ b: UnsafeBufferPointer<UInt8>) -> Bool {
        var sawText = false
        var i = 0
        while let open = Bytes.index(of: UInt8(ascii: "<"), in: b, from: i) {
            if Bytes.has(Name.tspan, in: b, at: open + 1) || Bytes.has(Name.image, in: b, at: open + 1)
                || Bytes.has(Name.switch, in: b, at: open + 1) {
                return true
            }
            if open + 2 < b.count, b[open + 1] == UInt8(ascii: "a"),
               Bytes.isSpace(b[open + 2]) || b[open + 2] == UInt8(ascii: ">") || b[open + 2] == UInt8(ascii: "/") {
                return true
            }
            if Bytes.has(Name.text, in: b, at: open + 1) { sawText = true }
            i = open + 1
        }
        return sawText && Bytes.find(Name.fillOpacity, in: b, from: 0) != nil
    }

    /// Well-formed UTF-8 (no overlong forms, no surrogates, nothing above
    /// U+10FFFF), checked without copying the bytes.
    static func isUTF8(_ b: UnsafeBufferPointer<UInt8>) -> Bool {
        var i = 0
        while i < b.count {
            let lead = b[i]
            if lead < 0x80 { i += 1; continue }
            let length: Int
            var low: UInt8 = 0x80, high: UInt8 = 0xBF
            switch lead {
            case 0xC2...0xDF: length = 2
            case 0xE0: length = 3; low = 0xA0
            case 0xE1...0xEC, 0xEE...0xEF: length = 3
            case 0xED: length = 3; high = 0x9F
            case 0xF0: length = 4; low = 0x90
            case 0xF1...0xF3: length = 4
            case 0xF4: length = 4; high = 0x8F
            default: return false
            }
            guard i + length <= b.count, (low...high).contains(b[i + 1]) else { return false }
            for k in 2..<length where !(0x80...0xBF).contains(b[i + k]) { return false }
            i += length
        }
        return true
    }

    // MARK: Names

    fileprivate enum Name {
        static let text = Array("text".utf8)
        static let tspan = Array("tspan".utf8)
        static let a = Array("a".utf8)
        static let image = Array("image".utf8)
        static let href = Array("href".utf8)
        static let xlinkHref = Array(":href".utf8)
        static let data = Array("data:".utf8)
        static let visibility = Array("visibility".utf8)
        static let hidden = Array("hidden".utf8)
        static let display = Array("display".utf8)
        static let style = Array("style".utf8)
        static let script = Array("script".utf8)
        static let foreignObject = Array("foreignObject".utf8)
        static let x = Array("x".utf8)
        static let y = Array("y".utf8)
        static let dx = Array("dx".utf8)
        static let dy = Array("dy".utf8)
        static let rotate = Array("rotate".utf8)
        static let id = Array("id".utf8)
        static let textLength = Array("textLength".utf8)
        static let fillOpacity = Array("fill-opacity".utf8)
        static let opacity = Array("opacity".utf8)
        static let stroke = Array("stroke".utf8)
        static let none = Array("none".utf8)
        static let xmlSpace = Array("xml:space".utf8)
        static let preserve = Array("preserve".utf8)
        static let `switch` = Array("switch".utf8)
        static let requiredFeatures = Array("requiredFeatures".utf8)
        static let requiredExtensions = Array("requiredExtensions".utf8)
        static let systemLanguage = Array("systemLanguage".utf8)
        /// What draw.io writes for a label it cannot put into plain text.
        static let notSupported = Array("[Not supported by viewer]".utf8)
    }

    // MARK: Bytes

    fileprivate enum Bytes {
        static func index(of byte: UInt8, in b: UnsafeBufferPointer<UInt8>, from i: Int) -> Int? {
            guard i < b.count, let base = b.baseAddress,
                  let hit = memchr(base + i, Int32(byte), b.count - i) else { return nil }
            return UnsafeRawPointer(base).distance(to: UnsafeRawPointer(hit))
        }

        /// The first `needle` at or after `i`.
        static func find(_ needle: [UInt8], in b: UnsafeBufferPointer<UInt8>, from i: Int) -> Int? {
            var from = i
            while let hit = index(of: needle[0], in: b, from: from) {
                if has(needle, in: b, at: hit) { return hit }
                from = hit + 1
            }
            return nil
        }

        /// `needle` stands at `i`.
        static func has(_ needle: [UInt8], in b: UnsafeBufferPointer<UInt8>, at i: Int) -> Bool {
            guard i >= 0, i + needle.count <= b.count else { return false }
            for k in 0..<needle.count where b[i + k] != needle[k] { return false }
            return true
        }

        /// `needle` stands somewhere inside `range`.
        static func occurs(_ needle: [UInt8], in range: Range<Int>, of b: UnsafeBufferPointer<UInt8>) -> Bool {
            var i = range.lowerBound
            while i + needle.count <= range.upperBound {
                if has(needle, in: b, at: i) { return true }
                i += 1
            }
            return false
        }

        static func equal(_ range: Range<Int>, _ word: [UInt8], in b: UnsafeBufferPointer<UInt8>) -> Bool {
            range.count == word.count && has(word, in: b, at: range.lowerBound)
        }

        static func isSpace(_ byte: UInt8) -> Bool {
            byte == 0x20 || byte == 0x09 || byte == 0x0A || byte == 0x0D
        }
    }

    // MARK: Rewriter

    fileprivate struct Attribute {
        let name: Range<Int>
        /// Between the quotes.
        let value: Range<Int>
        /// From the name to the closing quote.
        let whole: Range<Int>
    }

    fileprivate struct StartTag {
        let name: Range<Int>
        /// Just after `>`.
        let end: Int
        let selfClosing: Bool
    }

    /// A positioned `<tspan>` (both `x` and `y`) directly in a `<text>`.
    fileprivate struct PlacedSpan {
        let at: Int
        let x: Attribute
        let y: Attribute
    }

    fileprivate struct Rewriter {
        let b: UnsafeBufferPointer<UInt8>
        var out: [UInt8] = []
        var changed = false
        /// The attributes of the start tag parsed last.
        var attributes: [Attribute] = []
        /// Open elements: the name, whether white space in it is kept,
        /// whether it is or is inside a `<text>` (inherited, so a deep
        /// nesting costs nothing per tag) and whether it was renamed `g`.
        var stack: [(name: Range<Int>, preserve: Bool, inText: Bool, renamed: Bool, stroked: Bool)] = []
        /// In the open `<text>`: the tspans that start a `<text>` of their
        /// own, with that text's start tag.
        var splits: [(at: Int, tag: [UInt8])] = []
        var nextSplit = 0
        /// Bytes the copied `<text>` start tags add, at most the input's own
        /// size (64 KB at least): a hostile `<text>` — a long attribute and
        /// many placed tspans — must not multiply the markup.
        var grown = 0

        init(_ bytes: UnsafeBufferPointer<UInt8>) {
            b = bytes
        }

        /// The repaired markup, or nil: nothing to change, or markup the
        /// scanner does not understand.
        mutating func run() -> Data? {
            out.reserveCapacity(b.count + 256)
            var i = 0
            while i < b.count {
                guard let next = step(at: i) else { return nil }
                i = next
            }
            guard stack.isEmpty, changed else { return nil }
            return Data(out)
        }

        // MARK: Tokens

        mutating func step(at i: Int) -> Int? {
            guard b[i] == UInt8(ascii: "<") else {
                let end = Bytes.index(of: UInt8(ascii: "<"), in: b, from: i) ?? b.count
                out.append(contentsOf: b[i..<end])
                return end
            }
            if let end = skipNonElement(at: i) {
                guard end > i else { return nil }
                out.append(contentsOf: b[i..<end])
                return end
            }
            if i + 1 < b.count, b[i + 1] == UInt8(ascii: "/") { return endTag(at: i) }
            return startTag(at: i)
        }

        /// A comment, CDATA section, processing instruction or declaration at
        /// `i`: where it ends; `i` itself for one that is unclosed or a
        /// DOCTYPE with an internal subset (entities could define markup);
        /// nil when there is a tag at `i`.
        func skipNonElement(at i: Int) -> Int? {
            func through(_ terminator: String, from start: Int) -> Int {
                let needle = Array(terminator.utf8)
                return Bytes.find(needle, in: b, from: start).map { $0 + needle.count } ?? i
            }
            if Bytes.has(Array("<!--".utf8), in: b, at: i) { return through("-->", from: i + 4) }
            if Bytes.has(Array("<![CDATA[".utf8), in: b, at: i) { return through("]]>", from: i + 9) }
            if Bytes.has(Array("<?".utf8), in: b, at: i) { return through("?>", from: i + 2) }
            if Bytes.has(Array("<!".utf8), in: b, at: i) {
                guard let close = Bytes.index(of: UInt8(ascii: ">"), in: b, from: i + 2) else { return i }
                // An internal subset, or the first `>` inside a quoted literal
                // (`SYSTEM "a>b"`): where it ends is not known for sure.
                var quote: UInt8?
                for c in b[(i + 2)..<close] {
                    if let q = quote {
                        if c == q { quote = nil }
                    } else if c == UInt8(ascii: "\"") || c == UInt8(ascii: "'") {
                        quote = c
                    } else if c == UInt8(ascii: "[") {
                        return i
                    }
                }
                return quote == nil ? close + 1 : i
            }
            return nil
        }

        /// The start tag at `i` (`b[i]` is `<`) into `attributes`; nil unless
        /// it is well formed with quoted values.
        mutating func parseStartTag(at i: Int) -> StartTag? {
            attributes.removeAll(keepingCapacity: true)
            var j = i + 1
            func isNameByte(_ byte: UInt8) -> Bool {
                !Bytes.isSpace(byte) && byte != UInt8(ascii: ">") && byte != UInt8(ascii: "/")
                    && byte != UInt8(ascii: "=") && byte != UInt8(ascii: "<")
                    && byte != UInt8(ascii: "\"") && byte != UInt8(ascii: "'")
            }
            while j < b.count, isNameByte(b[j]) { j += 1 }
            guard j > i + 1 else { return nil }
            let name = (i + 1)..<j
            while true {
                let spaced = j < b.count && Bytes.isSpace(b[j])
                while j < b.count, Bytes.isSpace(b[j]) { j += 1 }
                guard j < b.count else { return nil }
                if b[j] == UInt8(ascii: ">") { return StartTag(name: name, end: j + 1, selfClosing: false) }
                if b[j] == UInt8(ascii: "/") {
                    guard j + 1 < b.count, b[j + 1] == UInt8(ascii: ">") else { return nil }
                    return StartTag(name: name, end: j + 2, selfClosing: true)
                }
                guard spaced else { return nil }
                let nameStart = j
                while j < b.count, isNameByte(b[j]) { j += 1 }
                guard j > nameStart else { return nil }
                let attributeName = nameStart..<j
                while j < b.count, Bytes.isSpace(b[j]) { j += 1 }
                guard j < b.count, b[j] == UInt8(ascii: "=") else { return nil }
                j += 1
                while j < b.count, Bytes.isSpace(b[j]) { j += 1 }
                guard j < b.count, b[j] == UInt8(ascii: "\"") || b[j] == UInt8(ascii: "'"),
                      let close = Bytes.index(of: b[j], in: b, from: j + 1) else { return nil }
                attributes.append(Attribute(name: attributeName, value: (j + 1)..<close,
                                            whole: nameStart..<(close + 1)))
                j = close + 1
            }
        }

        /// `</name>` at `i`: its name and where it ends.
        func parseEndTag(at i: Int) -> (name: Range<Int>, end: Int)? {
            var j = i + 2
            while j < b.count, !Bytes.isSpace(b[j]), b[j] != UInt8(ascii: ">") { j += 1 }
            guard j > i + 2 else { return nil }
            let name = (i + 2)..<j
            while j < b.count, Bytes.isSpace(b[j]) { j += 1 }
            guard j < b.count, b[j] == UInt8(ascii: ">") else { return nil }
            return (name, j + 1)
        }

        func attribute(_ name: [UInt8], in list: [Attribute]) -> Attribute? {
            list.first { Bytes.equal($0.name, name, in: b) }
        }

        func isRawContent(_ name: Range<Int>) -> Bool {
            Bytes.equal(name, Name.style, in: b) || Bytes.equal(name, Name.script, in: b)
                || Bytes.equal(name, Name.foreignObject, in: b)
        }

        /// Where the content of the raw element `name` that starts at `from`
        /// ends: at its `</name`.
        func rawContentEnd(_ name: Range<Int>, from: Int) -> Int? {
            let closer = Array("</".utf8) + Array(b[name])
            var j = from
            while let hit = Bytes.find(closer, in: b, from: j) {
                let after = hit + closer.count
                if after < b.count, Bytes.isSpace(b[after]) || b[after] == UInt8(ascii: ">") { return hit }
                j = hit + 1
            }
            return nil
        }

        // MARK: Elements

        mutating func endTag(at i: Int) -> Int? {
            guard let tag = parseEndTag(at: i), let open = stack.popLast(),
                  b[open.name].elementsEqual(b[tag.name]) else { return nil }
            if Bytes.equal(tag.name, Name.text, in: b) {
                splits.removeAll()
                nextSplit = 0
            }
            if open.renamed {
                out.append(contentsOf: Array("</g>".utf8))
            } else {
                out.append(contentsOf: b[i..<tag.end])
            }
            return tag.end
        }

        mutating func startTag(at i: Int) -> Int? {
            guard let tag = parseStartTag(at: i) else { return nil }
            if let parent = stack.last, parent.renamed, Bytes.equal(parent.name, Name.switch, in: b),
               Bytes.equal(tag.name, Name.foreignObject, in: b) {
                // The alternative CoreSVG cannot draw, of a `<switch>` that
                // became a `<g>` (`switchFallsBack`): left out, content and all.
                guard !tag.selfClosing else { return tag.end }
                guard let close = rawContentEnd(tag.name, from: tag.end),
                      let end = parseEndTag(at: close) else { return nil }
                return end.end
            }
            let inText = stack.last?.inText ?? false
            var preserve = stack.last?.preserve ?? false
            if let space = attribute(Name.xmlSpace, in: attributes) {
                preserve = Bytes.equal(space.value, Name.preserve, in: b)
            }
            let stroked = mayBeStroked(attributes, inherited: stack.last?.stroked ?? false)
            if nextSplit < splits.count, splits[nextSplit].at == i {
                out.append(contentsOf: Array("</text>".utf8))
                out.append(contentsOf: splits[nextSplit].tag)
                nextSplit += 1
            }
            if Bytes.equal(tag.name, Name.text, in: b) {
                guard !inText else { return nil }
                if !tag.selfClosing { return textStart(at: i, tag: tag, preserve: preserve, stroked: stroked) }
            }
            // An alternative of a switch that stays is left as it is: where a
            // CoreSVG picks one (draw.io's "Text is not SVG" note is an `<a>`),
            // it draws what it drew before.
            let inKeptSwitch = stack.last.map { Bytes.equal($0.name, Name.switch, in: b) && !$0.renamed } ?? false
            let renamed = Bytes.equal(tag.name, Name.switch, in: b)
                ? !inText && !tag.selfClosing && switchFallsBack(from: tag.end)
                : (!inText && !inKeptSwitch && Bytes.equal(tag.name, Name.a, in: b))
                    || (Bytes.equal(tag.name, Name.image, in: b) && imageDrawsNothing(attributes))
            if renamed {
                out.append(contentsOf: Array("<g".utf8))
                out.append(contentsOf: b[tag.name.upperBound..<tag.end])
                changed = true
            } else {
                out.append(contentsOf: b[i..<tag.end])
            }
            guard !tag.selfClosing else { return tag.end }
            stack.append((tag.name, preserve, inText, renamed, stroked))
            guard isRawContent(tag.name) else { return tag.end }
            guard let close = rawContentEnd(tag.name, from: tag.end) else { return nil }
            out.append(contentsOf: b[tag.end..<close])
            return close
        }

        /// Whether a stroke may reach an element with the attributes `list`
        /// (inside a parent a stroke may reach, `inherited`): a `stroke` other
        /// than `none`, or a `style` that names one. `opacity` would fade that
        /// stroke too, `fill-opacity` not.
        func mayBeStroked(_ list: [Attribute], inherited: Bool) -> Bool {
            var stroked = inherited
            if let stroke = attribute(Name.stroke, in: list) {
                stroked = !Bytes.equal(stroke.value, Name.none, in: b)
            }
            if let style = attribute(Name.style, in: list), Bytes.occurs(Name.stroke, in: style.value, of: b) {
                return true
            }
            return stroked
        }

        /// An `<image>` (with `list` its attributes) that a browser draws
        /// nothing for and CoreSVG a red crossed box: hidden, or without a
        /// `data:` picture.
        func imageDrawsNothing(_ list: [Attribute]) -> Bool {
            if let visibility = attribute(Name.visibility, in: list),
               Bytes.equal(visibility.value, Name.hidden, in: b) { return true }
            if let display = attribute(Name.display, in: list),
               Bytes.equal(display.value, Name.none, in: b) { return true }
            // CoreSVG takes the LAST of `href` / `xlink:href`, a browser `href`:
            // a picture any of them gives may be drawn, so such an image stays.
            return !list.contains { reference in
                guard Bytes.equal(reference.name, Name.href, in: b)
                    || (reference.name.count > Name.xlinkHref.count
                        && Bytes.has(Name.xlinkHref, in: b, at: reference.name.upperBound - Name.xlinkHref.count))
                else { return false }
                var start = reference.value.lowerBound
                let end = reference.value.upperBound
                while start < end, Bytes.isSpace(b[start]) { start += 1 }
                guard end - start >= Name.data.count else { return false }
                for k in 0..<Name.data.count {
                    let byte = b[start + k]
                    let lower = (0x41...0x5A).contains(byte) ? byte + 32 : byte
                    if lower != Name.data[k] { return false }
                }
                return true
            }
        }

        /// The content of a `<switch>` (from `start`, after its start tag) is
        /// one or more `<foreignObject>` children and then one `<text>` or
        /// `<image>` — draw.io's shape for every label written in HTML — with
        /// nothing else but white space and comments: CoreSVG, which draws no
        /// `foreignObject`, should draw that fallback, as the switch says for a
        /// renderer without it; it draws no switch at all. Then the switch
        /// becomes a `<g>` without the foreignObjects. Not when the fallback has
        /// conditions of its own or the content holds another switch, and not
        /// for what older draw.io wrote as a fallback when the label was more
        /// than plain text: its `[Not supported by viewer]` placeholder, or the
        /// label's HTML source as text (`&lt;div&gt;…`, `Schema&lt;br&gt;1`)
        /// — a reader would see the tags; nothing is drawn there, as before.
        /// Linear: the look stops at the closing tag or at a nested `<switch`,
        /// which looks on its own from there.
        mutating func switchFallsBack(from start: Int) -> Bool {
            var j = start
            var depth = 0
            var foreignObjects = 0
            var fallback: StartTag?
            while j < b.count {
                guard b[j] == UInt8(ascii: "<") else {
                    let end = Bytes.index(of: UInt8(ascii: "<"), in: b, from: j) ?? b.count
                    if depth == 0, b[j..<end].contains(where: { !Bytes.isSpace($0) }) { return false }
                    if depth > 0, let text = fallback, Bytes.equal(text.name, Name.text, in: b),
                       Bytes.equal(j..<end, Name.notSupported, in: b) || holdsMarkupSource(j..<end) {
                        return false
                    }
                    j = end
                    continue
                }
                if let end = skipNonElement(at: j) {
                    guard end > j, depth > 0 || Bytes.has(Array("<!--".utf8), in: b, at: j) else { return false }
                    j = end
                    continue
                }
                if j + 1 < b.count, b[j + 1] == UInt8(ascii: "/") {
                    guard let tag = parseEndTag(at: j) else { return false }
                    if depth == 0 {
                        return Bytes.equal(tag.name, Name.switch, in: b) && foreignObjects > 0 && fallback != nil
                    }
                    depth -= 1
                    j = tag.end
                    continue
                }
                guard let tag = parseStartTag(at: j), !Bytes.equal(tag.name, Name.switch, in: b) else { return false }
                if depth == 0 {
                    if Bytes.equal(tag.name, Name.foreignObject, in: b) {
                        guard fallback == nil else { return false }
                        foreignObjects += 1
                    } else {
                        guard foreignObjects > 0, fallback == nil,
                              Bytes.equal(tag.name, Name.text, in: b) || Bytes.equal(tag.name, Name.image, in: b),
                              !attributes.contains(where: {
                                  Bytes.equal($0.name, Name.requiredFeatures, in: b)
                                      || Bytes.equal($0.name, Name.requiredExtensions, in: b)
                                      || Bytes.equal($0.name, Name.systemLanguage, in: b)
                              }) else { return false }
                        fallback = tag
                    }
                }
                if tag.selfClosing {
                    j = tag.end
                } else if isRawContent(tag.name) {
                    guard let close = rawContentEnd(tag.name, from: tag.end),
                          let end = parseEndTag(at: close) else { return false }
                    j = end.end
                } else {
                    depth += 1
                    j = tag.end
                }
            }
            return false
        }

        /// Escaped markup in character data: `&lt;` and then a letter or `/`
        /// (`&lt;br&gt;`, `&lt;/span&gt;`); `a &lt; b` is no markup.
        func holdsMarkupSource(_ range: Range<Int>) -> Bool {
            let entity = Array("&lt;".utf8)
            guard let base = b.baseAddress else { return false }
            var j = range.lowerBound
            // memchr bounded by the range: never past it, so the look stays linear.
            while j < range.upperBound,
                  let hit = memchr(base + j, Int32(UInt8(ascii: "&")), range.upperBound - j) {
                let amp = UnsafeRawPointer(base).distance(to: UnsafeRawPointer(hit))
                let after = amp + entity.count
                if after < range.upperBound, Bytes.has(entity, in: b, at: amp) {
                    let byte = b[after] | 0x20
                    if (UInt8(ascii: "a")...UInt8(ascii: "z")).contains(byte) || b[after] == UInt8(ascii: "/") {
                        return true
                    }
                }
                j = amp + 1
            }
            return false
        }

        // MARK: Text

        /// A `<text>` start tag: looks ahead over the content once, then
        /// writes the tag — positioned by its first tspan, `fill-opacity`
        /// renamed — and notes the tspans that start a text of their own.
        mutating func textStart(at i: Int, tag: StartTag, preserve: Bool, stroked: Bool) -> Int? {
            let own = attributes
            guard let look = lookAhead(from: tag.end, preserve: preserve) else { return nil }

            let renameFill = attribute(Name.fillOpacity, in: own) != nil
                && attribute(Name.opacity, in: own) == nil && !stroked
            var place = look.eligible && !look.placed.isEmpty
                && attribute(Name.dx, in: own) == nil && attribute(Name.dy, in: own) == nil
                && attribute(Name.rotate, in: own) == nil
            let texts = look.placed.count + (look.leadingEmpty ? 0 : 1)
            if texts > 1, attribute(Name.textLength, in: own) != nil { place = false }
            if place, look.placed.count == 1, look.leadingEmpty,
               let x = attribute(Name.x, in: own), let y = attribute(Name.y, in: own),
               b[x.value].elementsEqual(b[look.placed[0].x.value]),
               b[y.value].elementsEqual(b[look.placed[0].y.value]) {
                place = false   // already where its tspan says
            }

            splits.removeAll()
            nextSplit = 0
            if place {
                var later = look.placed[...]
                if look.leadingEmpty, let first = later.popFirst() {
                    out.append(contentsOf: textTag(own, dropping: [Name.x, Name.y],
                                                   placedAt: first, renameFill: renameFill))
                } else if renameFill {
                    out.append(contentsOf: textTag(own, dropping: [], placedAt: nil, renameFill: true))
                } else {
                    out.append(contentsOf: b[i..<tag.end])
                }
                grown += (tag.end - i + 7) * later.count
                guard grown <= max(b.count, 1 << 16) else { return nil }
                splits = later.map {
                    (at: $0.at, tag: textTag(own, dropping: [Name.x, Name.y, Name.id],
                                             placedAt: $0, renameFill: renameFill))
                }
                changed = true
            } else if renameFill {
                out.append(contentsOf: textTag(own, dropping: [], placedAt: nil, renameFill: true))
                changed = true
            } else {
                out.append(contentsOf: b[i..<tag.end])
            }
            stack.append((tag.name, preserve, true, false, stroked))
            return tag.end
        }

        /// A `<text>` start tag from `own`'s attributes (each copied as it
        /// is, `fill-opacity` under the name `opacity` when `renameFill`),
        /// without `dropping`, placed at `placedAt`'s `x` / `y`.
        func textTag(_ own: [Attribute], dropping: [[UInt8]], placedAt: PlacedSpan?,
                     renameFill: Bool) -> [UInt8] {
            var tag = Array("<text".utf8)
            for attribute in own where !dropping.contains(where: { Bytes.equal(attribute.name, $0, in: b) }) {
                tag.append(UInt8(ascii: " "))
                if renameFill, Bytes.equal(attribute.name, Name.fillOpacity, in: b) {
                    tag.append(contentsOf: Name.opacity)
                    tag.append(contentsOf: b[attribute.name.upperBound..<attribute.whole.upperBound])
                } else {
                    tag.append(contentsOf: b[attribute.whole])
                }
            }
            if let placedAt {
                tag.append(UInt8(ascii: " "))
                tag.append(contentsOf: b[placedAt.x.whole])
                tag.append(UInt8(ascii: " "))
                tag.append(contentsOf: b[placedAt.y.whole])
            }
            tag.append(UInt8(ascii: ">"))
            return tag
        }

        /// The content of a `<text>` from `start` to its `</text>`, read once:
        /// its directly placed tspans; whether anything is drawn before the
        /// first of them (`leadingEmpty` false); whether its children are
        /// only text, tspans, comments and instructions, every tspan placed
        /// by both `x` and `y` or by neither, none moved by `dx` / `dy` /
        /// `rotate` (`eligible`). Nil for a nested `<text>` or anything the
        /// scanner does not understand.
        mutating func lookAhead(from start: Int, preserve: Bool)
            -> (placed: [PlacedSpan], leadingEmpty: Bool, eligible: Bool)? {
            var placed: [PlacedSpan] = []
            var leadingEmpty = true
            var eligible = true
            var depth = 0
            var j = start
            while true {
                guard j < b.count else { return nil }
                guard b[j] == UInt8(ascii: "<") else {
                    let end = Bytes.index(of: UInt8(ascii: "<"), in: b, from: j) ?? b.count
                    if depth == 0, placed.isEmpty,
                       preserve || b[j..<end].contains(where: { !Bytes.isSpace($0) }) {
                        leadingEmpty = false
                    }
                    j = end
                    continue
                }
                if let end = skipNonElement(at: j) {
                    guard end > j else { return nil }
                    if depth == 0, placed.isEmpty, Bytes.has(Array("<![CDATA[".utf8), in: b, at: j) {
                        leadingEmpty = false
                    }
                    j = end
                    continue
                }
                if j + 1 < b.count, b[j + 1] == UInt8(ascii: "/") {
                    guard let tag = parseEndTag(at: j) else { return nil }
                    if depth == 0 {
                        return Bytes.equal(tag.name, Name.text, in: b) ? (placed, leadingEmpty, eligible) : nil
                    }
                    depth -= 1
                    j = tag.end
                    continue
                }
                guard let tag = parseStartTag(at: j), !Bytes.equal(tag.name, Name.text, in: b) else { return nil }
                if depth == 0 {
                    if Bytes.equal(tag.name, Name.tspan, in: b) {
                        let x = attribute(Name.x, in: attributes), y = attribute(Name.y, in: attributes)
                        if attribute(Name.dx, in: attributes) != nil || attribute(Name.dy, in: attributes) != nil
                            || attribute(Name.rotate, in: attributes) != nil {
                            eligible = false
                        }
                        if let x, let y {
                            placed.append(PlacedSpan(at: j, x: x, y: y))
                        } else if x != nil || y != nil {
                            eligible = false
                        } else if placed.isEmpty {
                            leadingEmpty = false
                        }
                    } else {
                        eligible = false
                    }
                }
                if tag.selfClosing {
                    j = tag.end
                } else if isRawContent(tag.name) {
                    guard let close = rawContentEnd(tag.name, from: tag.end) else { return nil }
                    depth += 1
                    j = close
                } else {
                    depth += 1
                    j = tag.end
                }
            }
        }
    }
}
