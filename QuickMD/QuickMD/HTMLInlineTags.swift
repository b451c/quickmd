//
//  HTMLInlineTags.swift
//  QuickMD
//
//  Inline HTML tags in text (1.18, #68): ONE vocabulary, ONE byte lexer.
//

import Foundation

/// An inline HTML tag the inline pass reads (`MarkdownRenderer
/// .renderInlineFormatting`): `<b>`, `<strong>`, `<i>`, `<em>`, `<code>`,
/// `<kbd>`, `<a href>`, `<span>`, `<br>`, and the layout tags met inside
/// text. READMEs write them in running text; before 1.18 only `<br>` was
/// drawn, every other tag showed as raw markup.
///
/// ONE vocabulary (`Name`: a tag name and what it means, `Name.meaning`)
/// and ONE lexer (`scan(_:reach:)`), which every reader of an inline tag
/// uses — the line break too (`HTMLBlockSyntax.lineBreakEnd` asks it for a
/// `.lineBreak`). A name not in the vocabulary is no tag here: `Vec<T>`,
/// `<https://e.com>`, `<a@b.c>` and unknown tags stay text, as before.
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
        /// `<br>`, `</br>`: one line break (`MarkdownRenderer.lineBreak`).
        case lineBreak
        /// `<p>`, `<div>`, `<center>`, `<h1>`–`<h6>`, `<hr>` met in text:
        /// nothing, their content kept. The block parser decides where an
        /// HTML block starts and ends (and takes the lines it draws itself:
        /// a picture, a wrapper, `<details>`); the text rows it leaves are
        /// drawn by the inline pass, so `<div>text</div>` reads "text".
        case layout
    }

    /// THE vocabulary: every tag name the inline pass reads, lower case.
    enum Name: String, CaseIterable {
        case b, strong, i, em, code, kbd, a, span, br
        case p, div, center, h1, h2, h3, h4, h5, h6, hr

        var meaning: Meaning {
            switch self {
            case .b, .strong: return .bold
            case .i, .em: return .italic
            case .code: return .code
            case .kbd: return .kbd
            case .a: return .link
            case .span: return .span
            case .br: return .lineBreak
            case .p, .div, .center, .h1, .h2, .h3, .h4, .h5, .h6, .hr: return .layout
            }
        }

        /// The open-tag stack a tag with a look uses (`InlineParse`): one
        /// per NAME, so a closing tag closes only its own name's open tag
        /// (`<b>x</strong>y` is bold to the end, as in a browser and on
        /// GitHub). `<a>` has its own rule (a new one closes the open one);
        /// the others draw nothing and need none.
        var stack: Int? {
            switch self {
            case .b: return 0
            case .strong: return 1
            case .i: return 2
            case .em: return 3
            case .code: return 4
            case .kbd: return 5
            default: return nil
            }
        }

        /// How many stacks `stack` numbers.
        static let stackCount = 6

        /// The look of each stack's tags.
        static let stackMeanings: [Meaning] = (0..<stackCount).map { stack in
            allCases.first { $0.stack == stack }?.meaning ?? .span
        }
    }

    let name: Name
    let isClosing: Bool
    /// `<b/>`: lexed, and read as HTML reads it — the `/` means nothing on
    /// an element that has content, so `<b/>` opens bold (GitHub: `a <b/>b
    /// c` is `a <b>b c</b>`).
    let isSelfClosing: Bool
    /// The index right after the tag's `>`.
    let end: String.Index
    /// The values of `href`, `id` and `name` as written, quotes off (the
    /// first occurrence of each, as in HTML).
    let href: Range<String.Index>?
    let id: Range<String.Index>?
    let anchorName: Range<String.Index>?

    var meaning: Meaning { name.meaning }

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
