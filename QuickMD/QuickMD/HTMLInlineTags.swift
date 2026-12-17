//
//  HTMLInlineTags.swift
//  QuickMD
//
//  Inline HTML tags in text: ONE vocabulary, ONE byte lexer.
//

import Foundation

/// An inline HTML tag the inline pass reads (`MarkdownRenderer
/// .renderInlineFormatting`): `<b>`, `<strong>`, `<i>`, `<em>`, `<code>`,
/// `<kbd>`, `<a href>`, `<span>`, `<sub>`, `<sup>`, `<br>`, and the layout tags met inside
/// text, as READMEs write them in running text.
///
/// A tag is markup only as half of a PAIR inside its own text (a
/// paragraph, a cell, an item's text, a heading): an opening tag acts when
/// a closing tag of the same name follows it there, a closing tag when it
/// closes one (`mayPair`; the inline pass pairs them). Every other tag is
/// text — an opener without its closer, a closer without its opener,
/// `<b/>`, `<hr>` — so half a tag never hides or restyles a word of prose
/// (`if x<b and y>z then done`). `<br>` is a line break wherever it stands.
///
/// ONE vocabulary (`Name`: a tag name and what it means, `Name.meaning`)
/// and ONE lexer (`scan(_:reach:)`), which every reader of an inline tag
/// uses — the line break too (`HTMLBlockSyntax.lineBreakEnd` asks it for a
/// `.lineBreak`). A name not in the vocabulary is no tag here: `Vec<T>`,
/// `<https://e.com>`, `<a@b.c>` and unknown tags are text.
/// No attribute is interpreted but `href` (`id` and `name` are lexed and
/// returned, not used yet): never a style, a class or an event handler.
struct HTMLInlineTag {

    /// What a tag does to the text it encloses.
    enum Meaning {
        /// `<b>`, `<strong>`: bold, as `**…**` draws it.
        case bold
        /// `<i>`, `<em>`: italic, as `*…*` draws it.
        case italic
        /// `<code>`: the code-span look (monospaced on the code chip).
        case code
        /// `<kbd>`: for now the code look too — a drawn key cap is a look
        /// the owner decides on a board.
        case kbd
        /// `<a>`: a link when it has an `href`, else nothing (an anchor).
        case link
        /// `<span>`: nothing, its content as it is.
        case span
        /// `<sup>` / `<sub>` (#68 T2): the content smaller and raised /
        /// lowered (`ScriptPlace`), so `2<sup>10</sup>` reads 2¹⁰ and
        /// `H<sub>2</sub>O` H₂O. A pair that is its whole line — only white
        /// space and tags of the vocabulary before the opener and after the
        /// closer on that line (`LineText`) — draws its content as plain
        /// text instead (K42): the all-contributors table's
        /// `<sub><b>Name</b></sub>` under an avatar reads "Name", a line of
        /// small raised print being no caption a reader wants.
        case raised, lowered
        /// `<br>`, `</br>`: one line break (`MarkdownRenderer.lineBreak`).
        case lineBreak
        /// `<p>`, `<div>`, `<center>`, `<h1>`–`<h6>` met in text: a pair
        /// draws nothing and keeps its content. The block parser decides
        /// where an HTML block starts and ends (and takes the lines it draws
        /// itself: a picture, a wrapper, `<details>`); the text rows it
        /// leaves are drawn by the inline pass, so `<div>text</div>` reads
        /// "text". `<hr>` has no closing tag, so it is half of no pair and
        /// stays text.
        case layout
        /// `<table>`, `<thead>`, `<tbody>`, `<tfoot>`, `<tr>`, `<td>`,
        /// `<th>`, `<caption>`, `<colgroup>`, `<col>` met in text (#68
        /// T9): drawn as NOTHING wherever they
        /// stand, paired or not — a browser never shows a table's tags, and
        /// HTML lets `</td>` and `</tr>` be left out, so "a lone half is
        /// text" would put raw cell tags on the page. Between two visible
        /// characters such tags draw one space, so two cells never run
        /// together (`A</td><td>B` reads "A B"). The block parser makes each
        /// cell on a line of its own a paragraph (`HTMLBlockSyntax
        /// .tableTags`); this is for the rest (a cell's later lines, a
        /// quote, an item's text).
        case table
    }

    /// THE vocabulary: every tag name the inline pass reads, lower case.
    enum Name: String, CaseIterable {
        case b, strong, i, em, code, kbd, a, span, sub, sup, br
        case p, div, center, h1, h2, h3, h4, h5, h6, hr
        case table, thead, tbody, tfoot, tr, td, th, caption, colgroup, col

        var meaning: Meaning {
            switch self {
            case .b, .strong: return .bold
            case .i, .em: return .italic
            case .code: return .code
            case .kbd: return .kbd
            case .a: return .link
            case .span: return .span
            case .sup: return .raised
            case .sub: return .lowered
            case .br: return .lineBreak
            case .p, .div, .center, .h1, .h2, .h3, .h4, .h5, .h6, .hr: return .layout
            case .table, .thead, .tbody, .tfoot, .tr, .td, .th, .caption, .colgroup, .col: return .table
            }
        }

        /// The stack of waiting openers a name uses (`MarkdownRenderer
        /// .InlineParse`): one per NAME, so a closing tag pairs only with an
        /// opener of its own name (`<b>x</strong>y` holds no pair), the
        /// nearest one. Nil for the void tags, which have no closing tag
        /// and so are half of no pair: `<br>` (a line break by itself) and
        /// `<hr>`; and the table tags, which pair with nothing (`Meaning
        /// .table`: nothing, alone or not).
        var stack: Int? {
            switch self {
            case .b: return 0
            case .strong: return 1
            case .i: return 2
            case .em: return 3
            case .code: return 4
            case .kbd: return 5
            case .a: return 6
            case .span: return 7
            case .p: return 8
            case .div: return 9
            case .center: return 10
            case .h1: return 11
            case .h2: return 12
            case .h3: return 13
            case .h4: return 14
            case .h5: return 15
            case .h6: return 16
            case .sub: return 17
            case .sup: return 18
            case .br, .hr, .table, .thead, .tbody, .tfoot, .tr, .td, .th, .caption, .colgroup, .col: return nil
            }
        }

        /// How many stacks `stack` numbers.
        static let stackCount = 19
    }

    let name: Name
    let isClosing: Bool
    /// `<b/>`: lexed, and half of no pair (it opens nothing and closes
    /// nothing), so it is text.
    let isSelfClosing: Bool
    /// The index right after the tag's `>`.
    let end: String.Index
    /// The values of `href`, `id` and `name` as written, quotes off (the
    /// first occurrence of each, as in HTML).
    let href: Range<String.Index>?
    let id: Range<String.Index>?
    let anchorName: Range<String.Index>?

    var meaning: Meaning { name.meaning }

    /// Whether the tag can be half of a pair: an opening or closing tag of
    /// a name with a closing tag (`Name.stack`), not self-closed.
    var mayPair: Bool { name.stack != nil && !isSelfClosing }

    /// The tag of the vocabulary at the start of `text` (a `<`), nil for
    /// anything else.
    ///
    /// The grammar is CommonMark's open and closing tag, on one line: `<`,
    /// an optional `/`, an ASCII name (letters, digits, `-`) the vocabulary
    /// holds, any case (`<B>`, `<Strong>`); attributes after white space,
    /// each a name, then perhaps `=` and a value — in double or single
    /// quotes or unquoted; white space before the `>`; `/>` closes an open
    /// tag. A closing tag takes no attributes and no `/` (`</b >` is one,
    /// `</b x>` and `</b/>` are text). Text, as on GitHub: `< b>`, `<b/ >`,
    /// `<b =x>`, an unclosed tag.
    ///
    /// A tag holding a byte another inline scanner has already read on the
    /// line — `[` `]` `(` `)` a backtick, `$`, `\`, `<`, or a hard break —
    /// is text as well (GitHub would take `<a title="[x]">`): the pair
    /// table, the code-span table, the formulas and the footnote scan were
    /// cut on the line with those characters, and a tag must not hide one
    /// of them (constraint 23). So `<a href="…(x)…">` stays text for now.
    ///
    /// Linear: no tag reaches past the next `<`, so the scans a line of
    /// unfinished tags starts never overlap. `reach` counts the bytes
    /// looked at.
    static func scan(_ text: Substring, reach: inout Int) -> HTMLInlineTag? {
        let bytes = text.utf8
        var i = bytes.startIndex
        func peek() -> UInt8? {
            guard i < bytes.endIndex else { return nil }
            reach += 1
            return bytes[i]
        }
        func advance() { i = bytes.index(after: i) }

        guard peek() == UInt8(ascii: "<") else { return nil }
        advance()
        let isClosing = peek() == UInt8(ascii: "/")
        if isClosing { advance() }
        guard let first = peek(), isLetter(first) else { return nil }
        var key: UInt64 = 0
        var length = 0
        while let byte = peek(), isTagNameByte(byte) {
            length += 1
            guard length <= maximumNameLength else { return nil }
            key = key << 8 | UInt64(byte | 0x20)   // letters to lower case; digits and `-` have 0x20 set
            advance()
        }
        guard let name = names[key] else { return nil }

        if isClosing {
            while let byte = peek(), isSpace(byte) { advance() }
            guard peek() == UInt8(ascii: ">") else { return nil }
            advance()
            return HTMLInlineTag(name: name, isClosing: true, isSelfClosing: false, end: i,
                                 href: nil, id: nil, anchorName: nil)
        }

        var href: Range<String.Index>?
        var id: Range<String.Index>?
        var anchorName: Range<String.Index>?
        while true {
            var spaced = false
            while let byte = peek(), isSpace(byte) {
                spaced = true
                advance()
            }
            guard let byte = peek() else { return nil }
            if byte == UInt8(ascii: ">") || byte == UInt8(ascii: "/") {
                let selfClosing = byte == UInt8(ascii: "/")
                advance()
                if selfClosing {
                    guard peek() == UInt8(ascii: ">") else { return nil }
                    advance()
                }
                return HTMLInlineTag(name: name, isClosing: false, isSelfClosing: selfClosing, end: i,
                                     href: href, id: id, anchorName: anchorName)
            }
            // An attribute, after white space: a name, then perhaps `=` and a value.
            guard spaced, isLetter(byte) || byte == UInt8(ascii: "_") || byte == UInt8(ascii: ":") else {
                return nil
            }
            var attribute: UInt64 = 0
            var attributeLength = 0
            while let byte = peek(), isAttributeNameByte(byte) {
                attributeLength += 1
                if attributeLength <= 8 { attribute = attribute << 8 | UInt64(byte | 0x20) }
                advance()
            }
            if attributeLength > 8 { attribute = 0 }
            let afterName = i
            while let byte = peek(), isSpace(byte) { advance() }
            guard peek() == UInt8(ascii: "=") else {
                i = afterName
                continue
            }
            advance()
            while let byte = peek(), isSpace(byte) { advance() }
            guard let open = peek(), !isRefused(open) else { return nil }
            let value: Range<String.Index>
            if open == UInt8(ascii: "\"") || open == UInt8(ascii: "'") {
                advance()
                let start = i
                while let byte = peek(), byte != open {
                    guard !isRefused(byte) else { return nil }
                    advance()
                }
                guard peek() == open else { return nil }
                value = start..<i
                advance()
            } else {
                let start = i
                while let byte = peek(), !isSpace(byte), byte != UInt8(ascii: "\""), byte != UInt8(ascii: "'"),
                      byte != UInt8(ascii: "="), byte != UInt8(ascii: ">") {
                    guard !isRefused(byte) else { return nil }
                    advance()
                }
                guard i > start else { return nil }
                value = start..<i
            }
            switch attribute {
            case hrefKey where href == nil: href = value
            case idKey where id == nil: id = value
            case nameKey where anchorName == nil: anchorName = value
            default: break
            }
        }
    }

    static func scan(_ text: Substring) -> HTMLInlineTag? {
        var reach = 0
        return scan(text, reach: &reach)
    }

    // MARK: - Bytes

    /// The vocabulary by its packed lower-case name (`key`): a lookup per
    /// `<` that starts a name, no string made.
    private static let names: [UInt64: Name] = Dictionary(uniqueKeysWithValues: Name.allCases.map {
        (key($0.rawValue), $0)
    })
    private static let maximumNameLength = Name.allCases.map(\.rawValue.utf8.count).max() ?? 0
    private static let hrefKey = key("href")
    private static let idKey = key("id")
    private static let nameKey = key("name")

    /// `name`'s bytes packed into one integer (at most 8 bytes, lower case).
    private static func key(_ name: String) -> UInt64 {
        name.utf8.reduce(0) { $0 << 8 | UInt64($1) }
    }

    private static func isSpace(_ byte: UInt8) -> Bool { byte == UInt8(ascii: " ") || byte == UInt8(ascii: "\t") }
    private static func isLetter(_ byte: UInt8) -> Bool { (UInt8(ascii: "a")...UInt8(ascii: "z")).contains(byte | 0x20) }
    private static func isDigit(_ byte: UInt8) -> Bool { (UInt8(ascii: "0")...UInt8(ascii: "9")).contains(byte) }
    private static func isTagNameByte(_ byte: UInt8) -> Bool {
        isLetter(byte) || isDigit(byte) || byte == UInt8(ascii: "-")
    }
    private static func isAttributeNameByte(_ byte: UInt8) -> Bool {
        isLetter(byte) || isDigit(byte) || byte == UInt8(ascii: "_") || byte == UInt8(ascii: ".")
            || byte == UInt8(ascii: ":") || byte == UInt8(ascii: "-")
    }
    /// The bytes no tag may hold (see `scan`).
    private static func isRefused(_ byte: UInt8) -> Bool {
        switch byte {
        case UInt8(ascii: "["), UInt8(ascii: "]"), UInt8(ascii: "("), UInt8(ascii: ")"),
             UInt8(ascii: "`"), UInt8(ascii: "$"), UInt8(ascii: "\\"), UInt8(ascii: "<"),
             UInt8(ascii: "\n"), UInt8(ascii: "\r"):
            return true
        default:
            return false
        }
    }
}

extension HTMLInlineTag {

    /// Whether text stands on a place's line before it (a `<sub>` /
    /// `<sup>` opener) or after it (the pair's closer): a pair with text on
    /// its line on either side is a script (`x<sup>2</sup>`,
    /// `2<sup>10</sup>`, `H<sub>2</sub>O`, `<sup>1</sup> Source`); a pair
    /// that is its whole line draws its content as plain text (`<img …/>
    /// <br /><sub><b>Name</b></sub>`, `Meaning.raised`). White space
    /// and tags of the vocabulary are no text; anything else is: a
    /// character, an escape, a backtick, an emphasis run, an entity, a `<`
    /// that is no tag of the vocabulary. A line ends at a `\n` of the text
    /// and at a line break tag (`<br>`): the lines a reader sees.
    ///
    /// Asked at places in order (the inline pass walks forward), each side
    /// remembering how far it has looked: each byte is looked at once more
    /// at most per side — linear, never a search from every tag
    /// (constraint 23).
    struct LineText {
        private var checked: String.Index
        private var hasText = false
        /// `standsAfter`'s last look: from where, up to where (the text, a
        /// line's end or the end of the text), and what it found.
        private var after: (from: String.Index, to: String.Index, found: Bool)?
        /// Bytes looked at, the lexer's included: a work counter
        /// (`MarkdownRenderer.inlineTagWorkForTesting`).
        private(set) var looked = 0

        init(_ text: String) { checked = text.startIndex }

        mutating func standsBefore(_ place: String.Index, in text: String) -> Bool {
            let bytes = text.utf8
            var i = checked
            while i < place {
                let byte = bytes[i]
                looked += 1
                if byte == UInt8(ascii: "\n") {
                    hasText = false
                } else if byte == UInt8(ascii: "<"), let tag = HTMLInlineTag.scan(text[i..<place], reach: &looked) {
                    // A tag of the vocabulary draws no character; it is
                    // skipped whole (lexed up to `place` at most); a line
                    // break starts a line.
                    if tag.meaning == .lineBreak { hasText = false }
                    i = tag.end
                    continue
                } else if !hasText, byte != UInt8(ascii: " "), byte != UInt8(ascii: "\t") {
                    hasText = true
                }
                i = bytes.index(after: i)
            }
            if place > checked { checked = place }
            return hasText
        }

        /// Whether text stands after `place` on its line. Places come in
        /// order: a place inside the stretch the last look crossed (white
        /// space and tags only) has its answer.
        mutating func standsAfter(_ place: String.Index, in text: String) -> Bool {
            if let after, after.from <= place, place <= after.to { return after.found }
            let bytes = text.utf8
            var i = place
            var found = false
            scan: while i < bytes.endIndex {
                let byte = bytes[i]
                looked += 1
                switch byte {
                case UInt8(ascii: "\n"):
                    break scan
                case UInt8(ascii: " "), UInt8(ascii: "\t"):
                    i = bytes.index(after: i)
                case UInt8(ascii: "<"):
                    guard let tag = HTMLInlineTag.scan(text[i...], reach: &looked) else {
                        found = true
                        break scan
                    }
                    if tag.meaning == .lineBreak { break scan }
                    i = tag.end
                default:
                    found = true
                    break scan
                }
            }
            after = (place, i, found)
            return found
        }
    }
}
