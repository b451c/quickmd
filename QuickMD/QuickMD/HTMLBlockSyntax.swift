import AppKit

// MARK: - HTML in Markdown (v1.17)
//
// QuickMD draws documents natively and never hands HTML to a web view, so
// raw HTML is not rendered by a browser engine. Instead, a few HTML
// constructs that READMEs actually use are recognised here and turned into
// the parser's own blocks. Anything not recognised stays text, as before.
//
// This file is where block-level HTML syntax lives: one entry point per
// construct, all built on the same small helpers. To support another tag,
// add its recognizer here and call it from `MarkdownBlockParser.parse` (see
// "HTML blocks" there).
//
//  * Comments (`<!-- … -->`, CommonMark HTML block kind 2, and inline raw
//    HTML): drawn as nothing, like GitHub. Text after a block's `-->` on
//    its last line is shown, as a paragraph of its own.
//  * Containers: an element whose content is more Markdown blocks. The
//    parser keeps every block of the document in one flat list and tags
//    each with the containers it is inside (`MarkdownBlock.containers`);
//    the view decides what that means (`ContainerPresentation`). The one
//    container today is `<details>`, whose `<summary>` becomes a header
//    row that shows or hides the blocks inside. A new container tag is one
//    entry in `containerTags` and one `HTMLContainerKind` case.
//
// The tag grammar (`tags(in:)`) follows CommonMark's raw HTML: tag names
// `[A-Za-z][A-Za-z0-9-]*`, attribute names `[A-Za-z_:][A-Za-z0-9_.:-]*`,
// quoted or unquoted values, case-insensitive names.
//
// `HTMLImageSyntax` (the `<img>` line idiom) predates this file and keeps
// its own byte scanner.

// MARK: - Containers

/// What kind of HTML container a block is in — the extension point for
/// container tags (`HTMLBlockSyntax.containerTags`).
enum HTMLContainerKind: Sendable, Equatable {
    /// `<details>` / `<details open>`: a summary row that shows or hides the
    /// blocks inside, closed unless the tag has `open`. Print and PDF always
    /// show them.
    case details(isOpenByDefault: Bool)

    /// Whether the container's blocks are shown before the reader toggles it.
    var isOpenByDefault: Bool {
        switch self {
        case .details(let isOpen): return isOpen
        }
    }
}

/// One HTML container of a parsed document.
struct HTMLContainer: Sendable, Equatable {
    /// 0-based, in order of the opening tags in the document — an outer
    /// container's id is lower than its inner ones'. Positional, like block
    /// ids: stable across a re-parse of the same text.
    let id: Int
    let kind: HTMLContainerKind
}

enum HTMLBlockSyntax {

    // MARK: Container lines

    /// What a container line says, in source order. One line can say
    /// several things: `<details><summary>More</summary>` opens a container
    /// and gives its summary.
    enum ContainerEvent: Equatable {
        /// An opening container tag.
        case open(HTMLContainerKind)
        /// The container's caption (`<summary>…</summary>`), as Markdown
        /// inline text (`summaryText`).
        case summary(String)
        /// Other text on the line, outside any recognised tag (a one-line
        /// `<details><summary>a</summary>body</details>`): paragraph text.
        case text(String)
        /// A closing container tag.
        case close
    }

    /// Container tags: name → the kind its opening tag makes.
    private static let containerTags: [String: (HTMLTag) -> HTMLContainerKind] = [
        "details": { .details(isOpenByDefault: $0.hasAttribute("open")) },
    ]

    /// The caption tag of a container (`<details>`'s).
    private static let summaryTag = "summary"

    /// A `<summary>` spread over several lines is joined at most this many
    /// lines down (like `HTMLImageSyntax`'s multi-line `<img`), so a stray
    /// `<summary>` never makes a scan run to the end of the document.
    private static let summaryLineLimit = 10

    /// Inline elements (`<b>`, `<i>`, `<code>`, …) open at once in a summary
    /// that still get markers (`summaryText`).
    private static let summaryNestingLimit = 16

    /// The container line starting at `lines[index]` — its events and the
    /// line after it — or nil when the line is not one.
    ///
    /// A container line starts (after any spaces or tabs) with a container
    /// tag, opening or closing, or with `<summary>`. The rest of the line is
    /// read too: more container tags, a summary, text. A `<summary>` that
    /// its line leaves open takes the following lines up to the one that
    /// ends it (at most `summaryLineLimit`): the line with `</summary>`, or
    /// one with a container tag — a container tag ends an open summary
    /// (`events`), as `</details>` does in a browser, so neither it nor what
    /// follows it is ever swallowed into the caption. A blank line or a
    /// fence ends the look-ahead (GitHub's HTML block ends at the blank
    /// line; a fence is code, its `<details>` no tag). Without an end, the
    /// summary is the rest of its own line.
    static func containerLine(in lines: [String], at index: Int) -> (events: [ContainerEvent], end: Int)? {
        let first = lines[index].drop(while: { $0 == " " || $0 == "\t" })
        guard let tag = leadingTag(first),
              containerTags[tag.name] != nil || (tag.name == summaryTag && !tag.isClosing) else { return nil }

        var pieces = tags(in: first)
        var end = index + 1
        if leavesSummaryOpen(pieces) {
            var next = index + 1
            while next < lines.count, next <= index + summaryLineLimit {
                let line = lines[next]
                if MarkdownRenderer.isBlankLine(line)
                    || MarkdownBlockParser.fenceOpening(MarkdownBlockParser.markerLine(line)) != nil { break }
                // A line without `<` holds no tag: not lexed.
                if line.utf8.contains(UInt8(ascii: "<")), endsSummary(tags(in: line[...])) {
                    // Lexed again as one text: a tag may run over a line break.
                    let text = ([String(first)] + lines[(index + 1)...next]).joined(separator: "\n")
                    pieces = tags(in: text[...])
                    end = next + 1
                    break
                }
                next += 1
            }
        }
        return (events(in: pieces), end)
    }

    /// Whether a summary starts on the line: what `containerLine` would read
    /// as `.summary` first. The parser asks it to know whether a container
    /// still gets its caption.
    static func startsSummary(_ line: String) -> Bool {
        guard let tag = leadingTag(line.drop(while: { $0 == " " || $0 == "\t" })) else { return false }
        return tag.name == summaryTag && !tag.isClosing
    }

    /// The container or summary tag `text` starts with, nil for anything
    /// else. The name is checked before the tag is read: a line of other
    /// HTML (a multi-megabyte `<img src="data:…">`) is rejected after a few
    /// characters.
    private static func leadingTag(_ text: Substring) -> HTMLTag? {
        guard text.hasPrefix("<") else { return nil }
        var nameStart = text.index(after: text.startIndex)
        if nameStart < text.endIndex, text[nameStart] == "/" { nameStart = text.index(after: nameStart) }
        let name = text[nameStart...].prefix(while: { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") })
            .lowercased()
        guard containerTags[name] != nil || name == summaryTag else { return nil }
        return tag(in: text, at: text.startIndex)?.0
    }

    /// Whether `pieces` leave a `<summary>` open at their end, read as
    /// `events` reads them: `</summary>` and any container tag end it.
    private static func leavesSummaryOpen(_ pieces: [Piece]) -> Bool {
        var open = false
        for case .tag(let tag) in pieces {
            if tag.name == summaryTag {
                open = !tag.isClosing
            } else if containerTags[tag.name] != nil {
                open = false
            }
        }
        return open
    }

    /// Whether a line's `pieces` end an open summary: `</summary>`, or a
    /// container tag (`leavesSummaryOpen`).
    private static func endsSummary(_ pieces: [Piece]) -> Bool {
        pieces.contains { piece in
            guard case .tag(let tag) = piece else { return false }
            return (tag.name == summaryTag && tag.isClosing) || containerTags[tag.name] != nil
        }
    }

    private static func events(in pieces: [Piece]) -> [ContainerEvent] {
        var events: [ContainerEvent] = []
        var summary: [Piece]?
        func addText(_ text: String) {
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty { events.append(.text(trimmed)) }
        }
        var pending = ""
        for piece in pieces {
            // Never bound to a local while open: a copy of the array would
            // make every append below copy it (quadratic on 100 000 tags).
            if summary != nil {
                guard case .tag(let tag) = piece, tag.name == summaryTag || containerTags[tag.name] != nil else {
                    summary!.append(piece)
                    continue
                }
                // `</summary>` closes the caption. A container tag ends it
                // too (a browser closes an open summary at `</details>`) and
                // is then read as itself below; a `<summary>` inside one is
                // more caption, as before.
                if tag.name == summaryTag, !tag.isClosing {
                    summary!.append(piece)
                    continue
                }
                events.append(.summary(summaryText(summary!)))
                summary = nil
                if tag.name == summaryTag { continue }
            }
            switch piece {
            case .text(let text):
                pending += text
            case .tag(let tag):
                if tag.name == summaryTag {
                    // A stray `</summary>` says nothing.
                    guard !tag.isClosing else { continue }
                    addText(pending)
                    pending = ""
                    summary = []
                } else if let kind = containerTags[tag.name] {
                    addText(pending)
                    pending = ""
                    events.append(tag.isClosing ? .close : .open(kind(tag)))
                } else {
                    // Another tag between them (`<p>`, `<br>`) is dropped; its
                    // text is kept, as a browser shows it.
                    pending += " "
                }
            }
        }
        // A summary left open at the end: the rest is its text.
        if let summary { events.append(.summary(summaryText(summary))) }
        addText(pending)
        return events
    }

    /// A summary's content as Markdown inline text: the inline elements
    /// Markdown can say are said its way (`<b>`/`<strong>` `**`, `<i>`/`<em>`
    /// `*`, `<code>` a code span), a `<br>` is a space, any other tag is
    /// dropped and its text kept. Line breaks are spaces; runs of
    /// whitespace are one.
    ///
    /// An element is written around its TRIMMED content, its outer white
    /// space outside the markers (`<b> x </b>` is ` **x** `: `** x **` is
    /// not emphasis and drew its asterisks), and not at all when it holds
    /// nothing but white space. A code span's backtick run is longer than
    /// any run in its content and padded with a space when the content
    /// starts or ends with a backtick (CommonMark strips that space), so
    /// `<code>a`b</code>` stays one span. Inside `<code>` other elements add
    /// no markers. A closing tag closes the elements opened after its own
    /// (a browser does); a stray one is dropped; elements still open at the
    /// end are closed there.
    ///
    /// Linear: at most `summaryNestingLimit` elements are open at once
    /// (deeper ones add no markers, their closing tags are absorbed), so the
    /// stack searches and the copy of an element's text into its parent are
    /// bounded — 100 000 nested `<b>` were quadratic.
    static func summaryText(_ pieces: [Piece]) -> String {
        // The open elements, innermost last: name and the text written
        // inside it so far. The bottom entry is the caption itself.
        var open: [(name: String, text: String)] = [("", "")]
        var inCode = false
        // Opening tags past the limit or inside `<code>`, by name: their
        // closing tags close nothing.
        var ignored: [String: Int] = [:]
        func closeInnermost() {
            let element = open.removeLast()
            if element.name == "code" { inCode = false }
            open[open.count - 1].text += wrapped(element.text, in: element.name)
        }
        for piece in pieces {
            switch piece {
            case .text(let text):
                open[open.count - 1].text += text
            case .tag(let tag):
                switch tag.name {
                case "b", "strong", "i", "em", "code":
                    if !tag.isClosing {
                        if inCode || open.count > summaryNestingLimit {
                            ignored[tag.name, default: 0] += 1
                        } else {
                            open.append((tag.name, ""))
                            if tag.name == "code" { inCode = true }
                        }
                    } else if let count = ignored[tag.name], count > 0 {
                        ignored[tag.name] = count - 1
                    } else if let at = open.lastIndex(where: { $0.name == tag.name }), at > 0 {
                        while open.count > at { closeInnermost() }
                    }
                default:
                    open[open.count - 1].text += " "
                }
            }
        }
        while open.count > 1 { closeInnermost() }
        return open[0].text.split(whereSeparator: { $0 == " " || $0 == "\t" || $0 == "\n" || $0 == "\r" })
            .joined(separator: " ")
    }

    /// `content` as the Markdown of the inline element `name` (`summaryText`).
    private static func wrapped(_ content: String, in name: String) -> String {
        func isSpace(_ c: Character) -> Bool { c == " " || c == "\t" || c == "\n" || c == "\r" }
        guard let first = content.firstIndex(where: { !isSpace($0) }),
              let last = content.lastIndex(where: { !isSpace($0) }) else { return content }
        let core = content[first...last]
        let lead = content[..<first], trail = content[content.index(after: last)...]
        let open: String, close: String
        switch name {
        case "b", "strong":
            (open, close) = ("**", "**")
        case "i", "em":
            (open, close) = ("*", "*")
        default:
            var longest = 0, run = 0
            for c in core {
                run = c == "`" ? run + 1 : 0
                longest = max(longest, run)
            }
            let fence = String(repeating: "`", count: longest + 1)
            let pad = core.first == "`" || core.last == "`" ? " " : ""
            (open, close) = (fence + pad, pad + fence)
        }
        return lead + open + core + close + trail
    }

    // MARK: Tags

    /// A piece of HTML text: a tag, or the text between tags.
    enum Piece: Equatable {
        case tag(HTMLTag)
        case text(String)
    }

    /// `text` cut into tags and the text between them. A `<` that does not
    /// start a well-formed tag is text. Only called on container lines
    /// (they start with a container tag), never on paragraph text.
    static func tags(in text: Substring) -> [Piece] {
        var pieces: [Piece] = []
        var plain = ""
        var i = text.startIndex
        while i < text.endIndex {
            if text[i] == "<", let (tag, next) = tag(in: text, at: i) {
                if !plain.isEmpty { pieces.append(.text(plain)); plain = "" }
                pieces.append(.tag(tag))
                i = next
            } else {
                plain.append(text[i])
                i = text.index(after: i)
            }
        }
        if !plain.isEmpty { pieces.append(.text(plain)) }
        return pieces
    }

    /// The tag starting at `start` (a `<`) and the index after its `>`.
    ///
    /// Linear over all the tags `tags(in:)` tries, unclosed quotes included
    /// (`<details>` + 100 000 `<a b="`, pinned by `HTMLBlockParsingTests
    /// .testTheTagLexerIsLinearOnUnclosedQuotes`): a `<` outside a quoted
    /// value ends a tag, so a scan crosses another tag's start only inside
    /// a value, and a value that never closes can only start after the
    /// text's last quote of its kind.
    private static func tag(in text: Substring, at start: Substring.Index) -> (HTMLTag, Substring.Index)? {
        var i = text.index(after: start)
        func peek() -> Character? { i < text.endIndex ? text[i] : nil }
        func advance() { i = text.index(after: i) }
        func skipWhitespace() -> Bool {
            let before = i
            while let c = peek(), c == " " || c == "\t" || c == "\n" || c == "\r" { advance() }
            return i > before
        }
        func isNameStart(_ c: Character) -> Bool { c.isASCII && c.isLetter }

        let isClosing = peek() == "/"
        if isClosing { advance() }
        guard let c = peek(), isNameStart(c) else { return nil }
        let nameStart = i
        while let c = peek(), c.isASCII && (c.isLetter || c.isNumber || c == "-") { advance() }
        let name = text[nameStart..<i].lowercased()

        if isClosing {
            _ = skipWhitespace()
            guard peek() == ">" else { return nil }
            advance()
            return (HTMLTag(name: name, isClosing: true, attributes: [:]), i)
        }

        var attributes: [String: String] = [:]
        while true {
            let spaced = skipWhitespace()
            guard let c = peek() else { return nil }
            if c == ">" { advance(); break }
            if c == "/" {
                advance()
                guard peek() == ">" else { return nil }
                advance()
                break
            }
            // Attributes are separated from the name and each other by whitespace.
            guard spaced, c.isASCII, c.isLetter || c == "_" || c == ":" else { return nil }
            let attrStart = i
            while let c = peek(), c.isASCII && (c.isLetter || c.isNumber || "_.:-".contains(c)) { advance() }
            let attrName = text[attrStart..<i].lowercased()
            var value = ""
            let beforeValue = i
            _ = skipWhitespace()
            if peek() == "=" {
                advance()
                _ = skipWhitespace()
                guard let quote = peek() else { return nil }
                if quote == "\"" || quote == "'" {
                    advance()
                    let valueStart = i
                    while let c = peek(), c != quote { advance() }
                    guard peek() == quote else { return nil }
                    value = String(text[valueStart..<i])
                    advance()
                } else {
                    let valueStart = i
                    while let c = peek(), !(c == " " || c == "\t" || c == "\n" || c == "\r"
                                            || "\"'=<>`".contains(c)) { advance() }
                    guard i > valueStart else { return nil }
                    value = String(text[valueStart..<i])
                }
            } else {
                i = beforeValue
            }
            // The first occurrence wins, as in HTML.
            if attributes[attrName] == nil { attributes[attrName] = value }
        }
        return (HTMLTag(name: name, isClosing: false, attributes: attributes), i)
    }

    // MARK: Toggle links

    /// The link a container's summary text carries: a click on it toggles
    /// the container, through the text rows' ordinary link path
    /// (`MarkdownView.handleLinkActivation`). Never opened as a URL.
    static func toggleURL(for container: Int) -> URL {
        URL(string: "\(toggleScheme):\(container)")!
    }

    /// The container a `toggleURL` names; nil for any other URL.
    static func toggledContainer(_ url: URL) -> Int? {
        guard url.scheme?.lowercased() == toggleScheme else { return nil }
        return Int(url.absoluteString.dropFirst(toggleScheme.count + 1))
    }

    private static let toggleScheme = "x-quickmd-container"

    /// An `NSAttributedString` `.link` value (a URL or a string) as a URL.
    static func url(fromLink value: Any?) -> URL? {
        (value as? URL) ?? (value as? String).flatMap(URL.init(string:))
    }

    /// `text` without its toggle links (print: SwiftUI `Text` would draw
    /// them as links); every other link kept.
    static func removingToggleLinks(_ text: AttributedString) -> AttributedString {
        var text = text
        for (link, range) in text.runs[\.link] {
            if let link, toggledContainer(link) != nil { text[range].link = nil }
        }
        return text
    }

    /// The same for a copy's string (`DocumentCopyBuilder`).
    static func removeToggleLinks(from text: NSMutableAttributedString) {
        var ranges: [NSRange] = []
        text.enumerateAttribute(.link, in: NSRange(location: 0, length: text.length)) { value, range, _ in
            if let url = url(fromLink: value), toggledContainer(url) != nil { ranges.append(range) }
        }
        for range in ranges { text.removeAttribute(.link, range: range) }
    }

    // MARK: Comments

    /// The HTML comment block that starts on `lines[index]`: the line after
    /// it, and the text after its `-->` (`CommentBlockReader.Line.last`).
    /// Nil when no comment block starts there.
    ///
    /// CommonMark HTML block kind 2: the line starts a comment block
    /// (`commentStart`); the block ends with the first line that contains
    /// `-->` (the start line included: `<!-- note -->`, `<!-->`). A comment
    /// that never closes runs to the end of the document, as it does on
    /// GitHub.
    static func commentBlock(in lines: [String], at index: Int) -> (end: Int, after: Substring?)? {
        var reader = CommentBlockReader()
        var next = index
        while next < lines.count {
            switch reader.read(lines[next]) {
            case .none: return nil   // only the first line can say so
            case .inside: next += 1
            case .last(let after): return (next + 1, after)
            }
        }
        return (lines.count, nil)
    }

    /// A comment block read line by line: the ONE rule for what starts,
    /// continues and ends one, asked by the block loop (`commentBlock`) and
    /// by the definitions pre-pass (`MarkdownBlockParser.VerbatimRegions`).
    /// Two predicates once disagreed: the pre-pass took `    <!--` (four
    /// spaces) for a comment the block loop did not see, and swallowed every
    /// link definition after it.
    struct CommentBlockReader {
        enum Line: Equatable {
            /// No comment block is open and the line starts none.
            case none
            /// A line of the block (its first one too); the block goes on.
            case inside
            /// The block's last line: the one with `-->`. `after`: the text
            /// after that `-->`, its leading white space dropped; nil when
            /// there is none. GitHub shows it (it is part of the HTML block).
            case last(after: Substring?)
        }

        /// A comment block is open: the next line is its text or its end.
        private(set) var isOpen = false

        mutating func read(_ line: String) -> Line {
            let from: String.Index
            if isOpen {
                from = line.startIndex
            } else {
                guard let start = HTMLBlockSyntax.commentStart(in: line) else { return .none }
                // The closer may overlap the opener's dashes (`<!-->`, `<!--->`).
                from = line.utf8.index(start, offsetBy: 2)
            }
            guard let end = HTMLBlockSyntax.commentCloserEnd(in: line[...], from: from) else {
                isOpen = true
                return .inside
            }
            isOpen = false
            let after = line[end...].drop(while: { $0 == " " || $0 == "\t" })
            return .last(after: after.isEmpty ? nil : after)
        }
    }

    /// Where `<!--` starts on `line` when the line starts a comment block —
    /// the ONE test, for every caller (`CommentBlockReader`,
    /// `MarkdownBlockParser.startsHTMLBlock`, the block loop's summary
    /// check): up to three leading spaces, then `<!--`. Four columns are
    /// indented code in CommonMark, and so is a tab; such a line stays text
    /// here (this parser reads no top-level indented code). A byte scan: a
    /// line that does not start with `<` costs a few byte reads.
    static func commentStart(in line: String) -> String.Index? {
        let utf8 = line.utf8
        var index = utf8.startIndex
        var spaces = 0
        while index < utf8.endIndex, utf8[index] == UInt8(ascii: " ") {
            spaces += 1
            guard spaces <= 3 else { return nil }
            index = utf8.index(after: index)
        }
        return opensComment(line[index...]) ? index : nil
    }

    /// Whether `text` starts with `<!--` (bytes).
    static func opensComment(_ text: Substring) -> Bool {
        var bytes = text.utf8.makeIterator()
        return bytes.next() == UInt8(ascii: "<") && bytes.next() == UInt8(ascii: "!")
            && bytes.next() == UInt8(ascii: "-") && bytes.next() == UInt8(ascii: "-")
    }

    /// The index right after the first `-->` of `text` at or after `from`,
    /// nil when there is none. A scan over the UTF-8 bytes, linear and
    /// copy-free: it runs in the renderer's inline pass for every `<!--`.
    static func commentCloserEnd(in text: Substring, from: String.Index) -> String.Index? {
        let utf8 = text.utf8
        var index = from
        var dashes = 0
        while index < utf8.endIndex {
            let byte = utf8[index]
            index = utf8.index(after: index)
            if byte == UInt8(ascii: ">"), dashes >= 2 { return index }
            dashes = byte == UInt8(ascii: "-") ? dashes + 1 : 0
        }
        return nil
    }

    /// The `-->` searches of one text, remembered (the renderer's inline
    /// pass: its comments and the image check `commentCrossesBracket`). A
    /// search that starts inside the stretch an earlier one crossed gets
    /// that answer without scanning again, and "no `-->` after here" holds
    /// for every later start, so searches made left to right stay linear.
    struct CommentCloserCache {
        private var from: String.Index?
        /// The end of the closer found from `from`; nil: none after `from`.
        private var end: String.Index?

        /// `commentCloserEnd(in: text, from: start)`; `text` is always the
        /// same whole text.
        mutating func closerEnd(in text: Substring, from start: String.Index) -> String.Index? {
            if let from, start >= from {
                guard let end else { return nil }
                if start <= text.utf8.index(end, offsetBy: -3) { return end }
            }
            let found = HTMLBlockSyntax.commentCloserEnd(in: text, from: start)
            from = start
            end = found
            return found
        }
    }

    /// Whether a comment that opens inside `text[start..<close]` (a
    /// bracket's text; `close` is its `]`) closes AFTER the `]`: raw HTML
    /// binds tighter than brackets (CommonMark), so that `]` closes
    /// nothing — `![a <!-- x](y) -->z` is no picture (GitHub: "![a z").
    /// Code spans inside are passed over (`codeSpans`, the line's table).
    static func commentCrossesBracket(in text: Substring, from start: String.Index, to close: String.Index,
                                      codeSpans: InlineSyntaxScanner.CodeSpanTable,
                                      closers: inout CommentCloserCache) -> Bool {
        let whole = text.base[...]
        let utf8 = whole.utf8
        var index = start
        while index < close {
            let byte = utf8[index]
            if byte == UInt8(ascii: "`") {
                index = codeSpans.span(at: whole[index...]).end
                continue
            }
            if byte == UInt8(ascii: "<"), opensComment(whole[index...]) {
                guard let end = closers.closerEnd(in: whole, from: utf8.index(index, offsetBy: 2)) else {
                    return false   // no `-->` after it: literal text
                }
                if end > close { return true }
                index = end
                continue
            }
            index = utf8.index(after: index)
        }
        return false
    }

    /// The text after an inline HTML comment at the start of `text`, or nil
    /// when `text` does not start with a complete one.
    ///
    /// CommonMark 0.31 inline raw HTML: `<!-->`, `<!--->`, or `<!--`, then
    /// text, then the first `-->`. An unclosed `<!--` is literal text. The
    /// renderer's inline pass and `FootnoteReferenceScan` both skip a
    /// comment through it, so a `[^a]` inside one cites nothing.
    static func skippingInlineComment(_ text: Substring) -> Substring? {
        guard opensComment(text),
              let end = commentCloserEnd(in: text, from: text.utf8.index(text.startIndex, offsetBy: 2))
        else { return nil }
        return text[end...]
    }
}

/// One HTML tag as written: `<name attr="value">`, `<name/>`, `</name>`.
struct HTMLTag: Equatable {
    /// Lowercased.
    let name: String
    let isClosing: Bool
    /// Lowercased attribute names → their values as written ("" for a bare
    /// attribute like `open`). Character references are not decoded.
    let attributes: [String: String]

    func hasAttribute(_ name: String) -> Bool { attributes[name] != nil }
}

// MARK: - Presentation

/// What the document list shows of a parse: every block except those
/// inside a closed container (`MarkdownBlock.containers`), with the height
/// table cut to match.
///
/// The parse and its measurement always hold EVERY block — search, copy,
/// the table of contents and print see a closed `<details>`'s content —
/// and only the list is handed this subset. Hiding rows changes no height,
/// only the space above the first row after a hidden run, which is derived
/// again from the rhythm (`BlockLayout.Spacing.above`) as if the rows had
/// been parsed next to each other.
struct ContainerPresentation {
    let blocks: [MarkdownBlock]
    let table: BlockHeightTable
    /// The parse's row of each shown row; nil when every row is shown.
    private let documentRows: [Int]?

    /// The parse's row of shown row `row`.
    func documentRow(_ row: Int) -> Int {
        guard let documentRows else { return row }
        return row >= 0 && row < documentRows.count ? documentRows[row] : -1
    }

    /// `blocks` with the rows of every closed container left out. `table`
    /// must be `blocks`' own (same count), `rhythm` its spacing input
    /// (`MeasuredBlocks.rhythm`, may be empty: the measured spacing is then
    /// kept), `fontScale` the scale it was measured at.
    init(blocks: [MarkdownBlock], table: BlockHeightTable, rhythm: [BlockLayout.Spacing.Row],
         fontScale: CGFloat, isOpen: (HTMLContainer) -> Bool) {
        var closed = Set<Int>()
        for block in blocks {
            if let container = block.opensContainer, !isOpen(container) { closed.insert(container.id) }
        }
        guard !closed.isEmpty else {
            self.blocks = blocks
            self.table = table
            self.documentRows = nil
            return
        }
        let measured = table.count == blocks.count
        let canRespace = measured && rhythm.count == blocks.count
        var shown: [MarkdownBlock] = []
        var rows: [Int] = []
        var heights: [CGFloat] = []
        var kinds: [RowKind] = []
        var spacing: [CGFloat] = []
        for (row, block) in blocks.enumerated() where !block.containers.contains(where: closed.contains) {
            if measured {
                heights.append(table.heights[row])
                kinds.append(table.kinds[row])
                // Right after the previous shown row: its measured spacing
                // holds. After a hidden run, the rhythm decides again.
                let previous = rows.last
                if canRespace, previous != row - 1 {
                    spacing.append(BlockLayout.Spacing.above(rhythm[row], after: previous.map { rhythm[$0] },
                                                             fontScale: fontScale))
                } else {
                    spacing.append(previous == nil ? 0 : table.spacing(row))
                }
            }
            shown.append(block)
            rows.append(row)
        }
        self.blocks = shown
        self.documentRows = rows
        self.table = measured
            ? BlockHeightTable(heights: heights, kinds: kinds, contentWidth: table.contentWidth, spacingAbove: spacing)
            // Not measured yet: an equally unmeasured table (the list waits
            // for a table of the blocks' count).
            : table
    }
}
