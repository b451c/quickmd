import XCTest
import SwiftUI
import AppKit

/// HTML comments and `<details>` / `<summary>` as the PARSER and the
/// renderer read them (PR #66 follow-up): one rule for what starts a comment
/// block, the text after a comment's `-->`, ordered lists across comments
/// and `<details>`, footnote references in comments, heading titles and ids,
/// summaries as inline text, and linear scans. Expected output comes from
/// GitHub's renderer (`gh api markdown -f mode=gfm`, ids with
/// `mode=markdown`); the relevant HTML is quoted at each test. Deliberate
/// deviations are named where they are pinned.
final class HTMLBlockParsingTests: XCTestCase {

    private let theme = MarkdownTheme.cached(for: .light)

    private func parse(_ markdown: String) -> [MarkdownBlock] {
        MarkdownBlockParser(theme: theme).parse(markdown)
    }

    private func plainText(_ block: MarkdownBlock) -> String? {
        if case .text(let attr) = block.content {
            return String(attr.characters).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return nil
    }

    private func texts(_ blocks: [MarkdownBlock]) -> [String] {
        blocks.compactMap(plainText)
    }

    private func headingCount(_ blocks: [MarkdownBlock]) -> Int {
        blocks.filter { if case .heading = $0.content { return true } else { return false } }.count
    }

    /// The links of a text block: text of each linked run → its URL.
    private func links(_ block: MarkdownBlock) -> [String: URL] {
        guard case .text(let attr) = block.content else { return [:] }
        var links: [String: URL] = [:]
        for run in attr.runs { if let link = run.link { links[String(attr[run.range].characters)] = link } }
        return links
    }

    /// Each paragraph of a text block: its text and its NSParagraphStyle.
    private func paragraphs(_ block: MarkdownBlock) throws -> [(text: String, style: NSParagraphStyle?)] {
        guard case .text(let attributed) = block.content else { return [] }
        let string = try NSAttributedString(attributed, including: \.appKit)
        var result: [(String, NSParagraphStyle?)] = []
        let text = string.string as NSString
        text.enumerateSubstrings(in: NSRange(location: 0, length: text.length), options: .byParagraphs) {
            paragraph, range, _, _ in
            result.append((paragraph ?? "",
                           string.attribute(.paragraphStyle, at: range.location, effectiveRange: nil) as? NSParagraphStyle))
        }
        return result
    }

    /// The innermost container `block` is inside (nil: none). The one place
    /// these tests read the container representation (`MarkdownBlock`).
    private func container(_ block: MarkdownBlock) -> Int? {
        block.container
    }

    /// Every container `block` is inside, outermost first: its innermost one
    /// and that one's parents (`HTMLContainer.parent`), read from `blocks`'
    /// summary rows.
    private func containerChain(_ block: MarkdownBlock, in blocks: [MarkdownBlock]) -> [Int] {
        var parents: [Int: Int?] = [:]
        for summary in blocks { if let opened = summary.opensContainer { parents[opened.id] = opened.parent } }
        var chain: [Int] = []
        var next = block.container
        while let id = next {
            chain.append(id)
            next = parents[id] ?? nil
        }
        return chain.reversed()
    }

    /// The container `block` is the summary row of: its id and kind.
    private func opens(_ block: MarkdownBlock?) -> (id: Int, isOpenByDefault: Bool)? {
        block?.opensContainer.map { ($0.id, $0.kind.isOpenByDefault) }
    }

    /// The font traits of the run of `block` whose text is `text`.
    private func traits(of text: String, in block: MarkdownBlock) throws -> NSFontDescriptor.SymbolicTraits? {
        guard case .text(let attributed) = block.content else { return nil }
        let string = try NSAttributedString(attributed, including: \.appKit)
        var found: NSFontDescriptor.SymbolicTraits?
        string.enumerateAttribute(.font, in: NSRange(location: 0, length: string.length)) { value, range, stop in
            if (string.string as NSString).substring(with: range) == text, let font = value as? NSFont {
                found = font.fontDescriptor.symbolicTraits
                stop.pointee = true
            }
        }
        return found
    }

    /// The drawn list markers in order, nesting in brackets (as
    /// `ListContentTests.markers`): `1 2 1` is items 1 and 2, then a new
    /// list's 1.
    private func markers(_ markdown: String) throws -> String {
        var out: [String] = []
        for block in parse(markdown) {
            for paragraph in try paragraphs(block) where paragraph.style != nil {
                let rest = paragraph.text.drop(while: { $0 == " " })
                if let first = rest.first, "•☐☑".contains(first) {
                    out.append(String(first))
                } else if let dot = rest.firstIndex(of: "."), !rest[..<dot].isEmpty,
                          rest[..<dot].allSatisfy(\.isNumber), rest[dot...].hasPrefix(". ") {
                    out.append(String(rest[..<dot]))
                }
            }
        }
        return out.joined(separator: " ")
    }

    /// The footnote list's entries ("1. text"), empty without one — as
    /// copied, without the back links (v1.17, `FootnoteLinksTests`).
    private func footnoteList(_ blocks: [MarkdownBlock]) -> [String] {
        guard let last = blocks.last, case .text(let list) = last.content,
              case let text = String(FootnoteLinks.removingBackLinks(list).characters),
              text.hasPrefix("─") else { return [] }
        return text.components(separatedBy: "\n").dropFirst().filter { !$0.isEmpty }
    }

    // MARK: - One rule for "this line starts a comment block"

    /// GitHub (its sanitizer drops everything after an unclosed comment, so
    /// it shows only "Step"):
    /// ```
    /// <ol><li>Step
    ///  </li></ol>
    /// ```
    /// For cmark the unclosed comment is item 1's and ends with the item:
    /// item 2 and the definition follow. Both passes read it so
    /// (`commentStart` past the item's content column, `CommentBlockReader
    /// .endsBefore`): the comment is hidden, the definition taken. Without it
    /// the pre-pass took the line for a comment the block loop did
    /// not see, and dropped every definition after it. Deviation kept:
    /// GitHub's sanitizer then hides the rest of the page too.
    func testThePrePassAndTheBlockLoopAgreeOnACommentStart() {
        for indent in ["   ", "    ", "\t", "  \t", "      "] {
            let blocks = parse("1. Step\n\(indent)<!-- TODO\n2. Step two\n\n[docs]: https://example.com\nSee [docs].")
            let last = try? XCTUnwrap(blocks.last)
            XCTAssertEqual(last.flatMap(plainText), "See docs.", "indent \(indent.debugDescription)")
            XCTAssertEqual(last.map(links)?["docs"], URL(string: "https://example.com"),
                           "indent \(indent.debugDescription)")
            XCTAssertFalse(texts(blocks).contains { $0.contains("TODO") }, "indent \(indent.debugDescription)")
            XCTAssertTrue(texts(blocks).contains { $0.contains("Step two") }, "indent \(indent.debugDescription)")
        }
    }

    func testACommentBlockStartsAfterAtMostThreeSpaces() {
        for line in ["<!--", " <!-- x", "   <!-- x -->", "<!-->"] {
            XCTAssertNotNil(HTMLBlockSyntax.commentStart(in: line), line)
            XCTAssertTrue(MarkdownBlockParser.startsHTMLBlock(line, marker: MarkdownBlockParser.markerLine(line)), line)
        }
        for line in ["    <!--", "\t<!--", " \t<!--", "<!-", "x <!--", "<!—"] {
            XCTAssertNil(HTMLBlockSyntax.commentStart(in: line), line)
        }
        // The context-free test reads a comment on the LINE, not its marker
        // (`<!-` and `<!—` are no start at all:
        // `testADeclarationNeedsAnUpperCaseLetterForEveryReader`).
        for line in ["    <!--", "\t<!--", " \t<!-- x -->"] {
            XCTAssertFalse(MarkdownBlockParser.startsHTMLBlock(line, marker: MarkdownBlockParser.markerLine(line)), line)
        }
        // Counted from the owning item's content column.
        XCTAssertNotNil(HTMLBlockSyntax.commentStart(in: "    <!--", contentColumn: 2))
        XCTAssertNotNil(HTMLBlockSyntax.commentStart(in: "\t <!--", contentColumn: 2))
        XCTAssertNil(HTMLBlockSyntax.commentStart(in: "      <!--", contentColumn: 2))
        // Three spaces: both passes read the comment, so the definition in it
        // is not one (GitHub: `<p>See [a]</p>`).
        let blocks = parse("   <!--\n[a]: http://x\n-->\nSee [a]")
        XCTAssertEqual(texts(blocks), ["See [a]"])
        XCTAssertTrue(links(blocks[0]).isEmpty)
    }

    /// ONE reading of `<!` and `<?`
    /// (`MarkdownBlockParser.declarationBlock`) for an item's first content
    /// (`oneLineHTMLBlock`), a quote's lazy line, a paragraph's end and a
    /// note's line (`startsHTMLBlock`): a declaration needs an UPPER-case
    /// ASCII letter after `<!` (cmark-gfm, which GitHub runs; markdown-it-py).
    /// `<!x>`, `<!1>`, `<!É>`, `<!>`, `<!-x>` and `<!doctype html>` are
    /// text, so a quote's lazy line goes on (`> a⏎<!x>`: markdown-it-py
    /// `<blockquote><p>a <!x></p></blockquote>`) and a note's too, as an
    /// item's and a paragraph's did. Without it `startsHTMLBlock` took any
    /// `<!`: the quote and the note ended there. `<!X>`, `<!DOCTYPE html>`,
    /// `<![CDATA[`, `<?` and a comment stay blocks.
    func testADeclarationNeedsAnUpperCaseLetterForEveryReader() {
        func quoted(_ blocks: [MarkdownBlock]) -> String? {
            guard case .blockquote(let content, _)? = blocks.first?.content else { return nil }
            return content
        }
        func note(_ blocks: [MarkdownBlock]) -> String? {
            blocks.first(where: \.isFootnoteList).flatMap(plainText)
        }
        for line in ["<!x>", "<!1>", "<!É>", "<!>", "<!-x>", "<!doctype html>"] {
            XCTAssertNil(MarkdownBlockParser.declarationBlock(line), line)
            XCTAssertFalse(MarkdownBlockParser.startsHTMLBlock(line, marker: line), line)
            XCTAssertFalse(MarkdownBlockParser.oneLineHTMLBlock(line), line)
            let quote = parse("> a\n" + line)
            XCTAssertEqual(quote.count, 1, line)
            XCTAssertTrue(quoted(quote)?.hasSuffix(line) == true, "\(line): \(quote.map(\.content))")
            let noted = parse("[^1]: a\n\(line)\n\nz[^1]")
            XCTAssertEqual(texts(noted).filter { $0 == line }, [], line)
            XCTAssertTrue(note(noted)?.contains("a " + line) == true, "\(line): \(texts(noted))")
            XCTAssertEqual(texts(parse("a\n" + line)), ["a " + line])
            XCTAssertEqual(texts(parse("- a\n" + line)), ["• a " + line])
        }
        for line in ["<!X>", "<!DOCTYPE html>", "<![CDATA[x]]>", "<?x ?>"] {
            XCTAssertNotNil(MarkdownBlockParser.declarationBlock(line), line)
            XCTAssertTrue(MarkdownBlockParser.startsHTMLBlock(line, marker: line), line)
            XCTAssertTrue(MarkdownBlockParser.oneLineHTMLBlock(line), line)
            let quote = parse("> a\n" + line)
            XCTAssertEqual(quoted(quote), "a", line)
            XCTAssertEqual(texts(quote), [line])
            let noted = parse("[^1]: a\n\(line)\n\nz[^1]")
            XCTAssertEqual(texts(noted).filter { $0 == line }, [line], line)
            XCTAssertFalse(note(noted)?.contains(line) ?? true, line)
        }
        XCTAssertTrue(MarkdownBlockParser.startsHTMLBlock("<!-- c -->", marker: "<!-- c -->"))
        XCTAssertEqual(parse("> a\n<!-- c -->").count, 1)
        XCTAssertEqual(quoted(parse("> a\n<!-- c -->")), "a")
    }

    /// A lone tag — HTML block kind 7, a line that is ONE complete tag, the
    /// only kind that cannot interrupt a paragraph — is read by one rule
    /// with one answer on every system (1.18, `HTMLBlockSyntax
    /// .isCompleteTag`): the language QuickMD always read, the pattern
    /// `^</?[A-Za-z][A-Za-z0-9-]*(\s[^<>]*)?/?>[ \t]*$` on the line without
    /// the spaces and tabs around it, read over code points with the end of
    /// the line as its end. The pattern's answer depended on the regex
    /// engine behind `String.range(of:options:.regularExpression)`; where
    /// this Mac's two engines (that and `NSRegularExpression`) disagreed the
    /// answer is that one reading over code points, pinned here with literal
    /// answers:
    /// - a line terminator after the tag (VT, FF, NEL, U+2028, U+2029;
    ///   spaces or tabs around it) makes no lone tag, as CommonMark's
    ///   condition 7 (4.6) and as 1.17 read it on macOS 27.2 (ICU's `$`
    ///   matched before one, the other engine's did not). A CR reads so too,
    ///   but no line holds one: every entry point normalizes line endings;
    /// - a `<` or `>` is one even where it shares a Character with its
    ///   neighbour: a combining mark after it (`<a x>◌́>` is no tag), a
    ///   prepended concatenation mark before it (`String` read the pair as
    ///   one Character that is no `>`). So `<a x؀>` IS a lone tag here
    ///   although CommonMark (6.6: an attribute name is ASCII) makes it no
    ///   tag: the 27 Prepend scalars could only be told apart by a table of
    ///   them, which would follow the Unicode version.
    /// White space after the name is the 25 scalars both engines read as
    /// `\s` (Unicode White_Space: no-break and ideographic spaces too, never
    /// a zero-width space). Kinds 1-6 (`<div>`, `<pre>`, a comment, `<div
    /// ◌́x>`: `testABlockTagsNameAndTheByteAfterItAreBytes`) are no lone
    /// tags: they interrupt a paragraph. Each alternative of the pattern and
    /// both sides of each boundary are here.
    func testALoneTagIsOneCompleteTagByOneReadingOnEverySystem() {
        func isLoneTag(_ line: String) -> Bool {
            let marker = MarkdownBlockParser.markerLine(line)
            let lone = MarkdownBlockParser.startsHTMLBlock(line, marker: marker)
                && !MarkdownBlockParser.startsHTMLBlock(line, marker: marker, interruptingParagraph: true)
            // The one reading a quote's items ask (`QuoteBodyItems`) answers the same.
            XCTAssertEqual(MarkdownBlockParser.startsLoneTag(line, marker: marker), lone,
                           line.unicodeScalars.map { $0.isASCII ? String($0) : "\\u{\(String($0.value, radix: 16))}" }
                               .joined())
            return lone
        }
        var lone = ["<a>", "</a>", "<a/>", "<a />", "</a >", "<A>", "<x-1>", "<h1x>", "<a-->", "<span>", "<br>",
                    "<br/>", "<br />", "</pre>", "</script>", "<img src=\"x.png\">", "<a href=\"u\" title='t'>",
                    "<a\tx>", "<a x/>", "<a x/ >", "<a x=1 y>", "<span>  ", "<span>\t", "  <span>", "\t</pre> ",
                    "<a x\u{600}>", "<a x\u{6DD}>", "<a x\u{110BD}>", "<a x\u{301}>", "<a \u{301}>",
                    "<div\u{A0}x>"]
        // White space after the name: every scalar both engines read as `\s`.
        let tagSpaces: [UInt32] = [0x09, 0x0A, 0x0B, 0x0C, 0x0D, 0x20, 0x85, 0xA0, 0x1680]
            + Array(0x2000...0x200A) + [0x2028, 0x2029, 0x202F, 0x205F, 0x3000]
        XCTAssertEqual(tagSpaces.count, 25)
        lone += tagSpaces.map { "<a\(Character(Unicode.Scalar($0)!))x>" }
        var notLone = ["<>", "</>", "<1a>", "<-a>", "< a>", "</ a>", "<//a>", "<a", "<a x", "<a/ >", "<a/x>",
                       "<a=b>", "<a_b>", "<a.b>", "<a:b>", "<é>", "<aé>", "<a x<y>", "<a x>>", "<a x> y",
                       "<a>b</a>", "<a><b>", "<a>\u{200D}", "text <span>", "<https://e.com>",
                       "<a x>\u{301}>", "<a x<\u{301}>", "<a\u{20DD} x>", "<a x\u{600}>y>", "<a x\u{600}<>",
                       "<div>", "<DIV>", "<div >", "<pre>", "<p>", "<details>", "<hr/>", "<!-- c -->", "<!X>",
                       "<?x?>", "<![CDATA[x]]>", "<div \u{301}x>"]
        notLone += [0x200B, 0x180E, 0x2060, 0xFEFF, 0x1F, 0x7F].map { "<a\(Character(Unicode.Scalar($0)!))x>" }
        // A line terminator after the tag.
        for terminator in ["\u{0B}", "\u{0C}", "\r", "\u{85}", "\u{2028}", "\u{2029}"] {
            for tag in ["<span>", "</pre>", "<br/>", "<a x=1>"] {
                notLone += [tag + terminator, tag + terminator + "  ", tag + "  " + terminator,
                            tag + "\t" + terminator + " ", tag + terminator + terminator]
            }
        }
        func shown(_ line: String) -> String { line.unicodeScalars.map { $0.escaped(asASCII: true) }.joined() }
        XCTAssertEqual(lone.filter { !isLoneTag($0) }.map(shown), [], "read as no lone tag")
        XCTAssertEqual(notLone.filter(isLoneTag).map(shown), [], "read as a lone tag")
    }

    /// Kinds 1 and 6 start with a tag name read over BYTES, as CommonMark's
    /// grammar is written (1.18): `<` or `</`, an ASCII letter, ASCII
    /// letters, digits and `-`, then a space, a tab, `>`, `/>` (kind 6) or
    /// the line's end. Read as Characters, a space, `>` or `/>` with a
    /// combining mark on it was none of them (" ◌́" is ONE Character):
    /// `a⏎<div ◌́x>` was one paragraph, where micromark ends the paragraph
    /// at the tag (kind 6). And a name read as Characters took U+212A
    /// KELVIN SIGN for the `k` it lowercases to: `<trac\u{212A}>` was
    /// `<track>`, kind 6; it is text. A mark anywhere else changes nothing
    /// (`<div◌́>` is no block tag either way).
    func testABlockTagsNameAndTheByteAfterItAreBytes() {
        func quoted(_ blocks: [MarkdownBlock]) -> String? {
            guard case .blockquote(let content, _)? = blocks.first?.content else { return nil }
            return content
        }
        func shown(_ line: String) -> String { line.unicodeScalars.map { $0.escaped(asASCII: true) }.joined() }
        for line in ["<div \u{301}x>", "<div \u{301}", "<div>\u{301}", "<div/>\u{301}", "</div \u{301}>",
                     "<DIV>\u{20DD}", "<p \u{301}>", "<table>\u{301}", "<pre \u{301}x>", "<pre>\u{301}"] {
            XCTAssertTrue(MarkdownBlockParser.startsHTMLBlock(line, marker: line, interruptingParagraph: true),
                          shown(line))
            XCTAssertFalse(MarkdownBlockParser.startsLoneTag(line, marker: line), shown(line))
            XCTAssertEqual(texts(parse("a\n" + line)).first, "a", shown(line))
            XCTAssertEqual(quoted(parse("> a\n" + line)), "a", shown(line))
        }
        // Kind 1 as an item's first content that its own line ends.
        for line in ["<pre \u{301}x>y</pre>", "<pre>\u{301}y</pre>"] {
            XCTAssertTrue(MarkdownBlockParser.oneLineHTMLBlock(line), shown(line))
        }
        for line in ["<trac\u{212A}>", "<lin\u{212A}>", "<TRAC\u{212A} x>", "<div\u{301}>", "<d\u{301}iv>",
                     "<pre\u{301}>", "</\u{301}div>"] {
            XCTAssertFalse(MarkdownBlockParser.startsHTMLBlock(line, marker: line), shown(line))
            XCTAssertEqual(texts(parse("a\n" + line)), ["a " + line], shown(line))
            XCTAssertTrue(quoted(parse("> a\n" + line))?.hasSuffix(line) == true, shown(line))
        }
        XCTAssertFalse(MarkdownBlockParser.oneLineHTMLBlock("<pre\u{301}>y</pre>"))
    }

    /// `<!--⏎[a]: http://x⏎-->⏎See [a]` → GitHub `<p>See [a]</p>`.
    func testADefinitionInsideACommentBlockIsNotTaken() {
        let blocks = parse("<!--\n[a]: http://x\n-->\nSee [a]")
        XCTAssertEqual(texts(blocks), ["See [a]"])
        XCTAssertTrue(links(blocks[0]).isEmpty)
    }

    // MARK: - The text after a comment block's `-->`

    /// GitHub: `<!-- TODO --> Remember to run setup.` shows " Remember to run
    /// setup." and `<!-- a⏎--> visible` shows " visible" (the rest of the
    /// HTML block's last line). Deviation kept on purpose: GitHub shows it
    /// as raw HTML (literal `**`); QuickMD draws it as paragraph text, with
    /// inline Markdown, but never as a block (`# x` stays "# x").
    func testTextAfterACommentBlockIsShown() {
        XCTAssertEqual(texts(parse("<!-- TODO --> Remember to run setup.")), ["Remember to run setup."])
        XCTAssertEqual(texts(parse("<!-- a\n--> visible")), ["visible"])
        XCTAssertEqual(texts(parse("<!-- a\nb\n-->visible")), ["visible"])
        XCTAssertEqual(texts(parse("before\n\n<!-- c --> after")), ["before", "after"])
        // The HTML block ends with that line: `<!-- c --> a⏎b` is " a" then `<p>b</p>`.
        XCTAssertEqual(texts(parse("<!-- c --> a\nb")), ["a", "b"])
        // Only spaces after it: nothing to show.
        XCTAssertEqual(texts(parse("<!-- c -->   \nb")), ["b"])
    }

    func testTextAfterACommentIsNeverABlock() {
        for (rest, shown) in [("# x", "# x"), ("- x", "- x"), ("- [ ] x", "- [ ] x"), ("1. x", "1. x"),
                              ("---", "---"), ("* * *", "* * *"), ("+ x", "+ x")] {
            let blocks = parse("<!-- c --> \(rest)")
            XCTAssertEqual(texts(blocks), [shown], rest)
            XCTAssertEqual(headingCount(blocks), 0, rest)
            guard let first = blocks.first else { continue }
            XCTAssertTrue(try paragraphs(first).allSatisfy { $0.style == nil }, "\(rest): no list or rule style")
        }
    }

    /// The text after `-->` is drawn, so its references count, numbered as
    /// drawn: `<!-- c --> see[^a]` lists note a as 1.
    func testTextAfterACommentNumbersItsFootnotes() {
        let blocks = parse("<!-- c --> see[^a]\n\ntext[^b]\n\n[^a]: first\n[^b]: second")
        XCTAssertEqual(footnoteList(blocks), ["1. first", "2. second"])
    }

    // MARK: - The text after `-->` inside an item

    /// The text after `-->` of a comment inside an item is the item's: drawn
    /// at its text, and the list goes on (GitHub: " more" inside the `<li>`).
    func testTextAfterACommentInsideAnItemIsTheItems() throws {
        let markdown = "1. a\n   <!-- c --> more\n1. b"
        XCTAssertEqual(try markers(markdown), "1 2")
        let blocks = parse(markdown)
        let more = try XCTUnwrap(blocks.first { plainText($0) == "more" })
        let style = try XCTUnwrap(paragraphs(more).first?.style)
        XCTAssertGreaterThan(style.headIndent, 0, "drawn at the item's text")
    }

    // MARK: - The comment scan is linear

    /// One line of n `<!--x-->` renders in time linear in n. The closer
    /// search is a byte scan (`HTMLBlockSyntax.commentCloserEnd`); a
    /// Foundation `range(of:)` on the rest of the line copied it per comment.
    func testManyCommentsOnOneLineRenderInLinearTime() {
        let renderer = MarkdownRenderer(theme: theme)
        XCTAssertEqual(String(renderer.renderInline(String(repeating: "<!--x-->", count: 100_000) + "end").characters),
                       "end")
        let cost = CostScaling.compare(small: 12_500, limit: 24) { n in
            let line = String(repeating: "<!--x-->", count: n) + "end"
            return { _ = renderer.renderInline(line) }
        }
        XCTAssertLessThanOrEqual(cost.ratio, 24, cost.description)
    }

    func testManyCommentsAreScannedForReferencesInLinearTime() {
        let cost = CostScaling.compare(small: 12_500, limit: 24) { n in
            let line = String(repeating: "<!--x-->", count: n) + "[^a]"
            return { _ = FootnoteReferenceScan.labels(in: line, defined: ["a"]) }
        }
        XCTAssertLessThanOrEqual(cost.ratio, 24, cost.description)
    }

    // MARK: - Footnote references inside comments

    /// `Intro <!-- [^b] --> text[^a]` with both defined → GitHub lists only a,
    /// as 1. A reference in a comment block cites nothing either; one in a
    /// closed `<details>` does (its blocks are drawn when opened, printed,
    /// searched).
    func testAFootnoteReferenceInACommentCitesNothing() {
        let inline = parse("Intro <!-- [^b] --> text[^a]\n\n[^a]: A\n[^b]: B")
        XCTAssertEqual(footnoteList(inline), ["1. A"])
        XCTAssertEqual(texts(inline).first, "Intro text\u{00B9}")
        XCTAssertEqual(footnoteList(parse("<!--\nsee[^b]\n-->\ntext[^a]\n\n[^a]: A\n[^b]: B")), ["1. A"])
        XCTAssertEqual(footnoteList(parse("x <!-- a\nb [^b] --> y[^a]\n\n[^a]: A\n[^b]: B")), ["1. A"])
        XCTAssertEqual(footnoteList(parse("<details>\n<summary>S</summary>\n\nsee[^a]\n</details>\n\n[^a]: A")),
                       ["1. A"])
    }

    func testTheReferenceScanSkipsCommentsAsTheRendererDoes() {
        let defined: Set<String> = ["a", "b"]
        XCTAssertEqual(FootnoteReferenceScan.labels(in: "x <!-- [^b] --> [^a]", defined: defined), ["a"])
        XCTAssertEqual(FootnoteReferenceScan.labels(in: "<!---->[^b]", defined: defined), ["b"])
        // Unclosed: literal text, its reference counts (and is drawn).
        XCTAssertEqual(FootnoteReferenceScan.labels(in: "<!-- [^b] [^a]", defined: defined), ["b", "a"])
        // In a code span the comment is code.
        XCTAssertEqual(FootnoteReferenceScan.labels(in: "`<!--` [^a] `-->`", defined: defined), ["a"])
    }

    // MARK: - Comments and ordered lists

    /// `1. a⏎1. b⏎<!-- -->⏎1. c` → GitHub `<ol><li>a</li><li>b</li></ol>` +
    /// `<ol><li>c</li></ol>`: the comment at the margin ends the list.
    func testACommentAtTheMarginEndsAnOrderedList() throws {
        XCTAssertEqual(try markers("1. a\n1. b\n<!-- -->\n1. c"), "1 2 1")
        // Two columns do not reach "1. "'s content: GitHub draws two lists.
        XCTAssertEqual(try markers("1. a\n  <!-- x -->\n1. b"), "1 1")
        // A multi-line one too.
        XCTAssertEqual(try markers("1. a\n<!--\nnote\n-->\n1. b"), "1 1")
    }

    /// `1. a⏎   <!-- x -->⏎1. b` → GitHub one `<ol>` (a, b): the comment is
    /// item a's. So is a loose one (`<p>a</p>` … `<p>b</p>`, one list), and
    /// one under `10.` at four columns (`<ol start="10">`, a and b).
    func testACommentInsideAnItemKeepsTheListGoing() throws {
        XCTAssertEqual(try markers("1. a\n   <!-- x -->\n1. b"), "1 2")
        XCTAssertEqual(try markers("1. a\n\n   <!-- x -->\n\n1. b"), "1 2")
        XCTAssertEqual(try markers("10. a\n    <!-- x -->\n11. b"), "10 11")
        XCTAssertEqual(try markers("1. a\n   <!--\n   note\n   -->\n1. b"), "1 2")
    }

    // MARK: - `<details>` inside a list item

    /// GitHub: `<ol><li>a <details><summary>S</summary><p>body</p></details></li><li>b</li></ol>`
    /// — ONE list, b is item 2. The summary row and the body are item a's,
    /// and both start at the item's text, as the `<details>` sits inside the
    /// `<li>` (1.17): the summary row carries the item's text x as its
    /// `listIndent` (the view moves the control and the caption in by it,
    /// `BlockLayout.ListInset`), its caption keeps no paragraph indent of
    /// its own, and the body hangs at the same x as any paragraph of the item.
    func testDetailsInsideAnItemKeepTheListGoing() throws {
        let markdown = "1. a\n   <details>\n   <summary>S</summary>\n\n   body\n   </details>\n1. b"
        XCTAssertEqual(try markers(markdown), "1 2")
        let blocks = parse(markdown)
        let summary = try XCTUnwrap(blocks.first { $0.opensContainer != nil })
        XCTAssertEqual(plainText(summary), "S")
        let itemX = try XCTUnwrap(paragraphs(blocks[0]).first?.style).headIndent
        XCTAssertEqual(summary.listIndent, itemX, accuracy: 0.01)
        XCTAssertTrue(try paragraphs(summary).allSatisfy { ($0.style?.headIndent ?? 0) == 0 })
        let body = try XCTUnwrap(blocks.first { plainText($0) == "body" })
        XCTAssertEqual(container(body), 0)
        XCTAssertEqual(try XCTUnwrap(paragraphs(body).first?.style).headIndent, itemX, accuracy: 0.01,
                       "the body is the item's")
        // The summary row keeps its container fields with the indent.
        XCTAssertEqual(summary.opensContainer?.id, container(body))
        // At the margin a `<details>` is no item's: no indent.
        let margin = parse("<details>\n<summary>S</summary>\n\nbody\n</details>")
        XCTAssertEqual(try XCTUnwrap(margin.first { $0.opensContainer != nil }).listIndent, 0)
        // A default summary (no `<summary>`) and a one-line details too.
        XCTAssertEqual(try markers("1. a\n   <details>\n\n   body\n   </details>\n1. b"), "1 2")
        XCTAssertEqual(try markers("1. a\n   <details><summary>S</summary>body</details>\n1. b"), "1 2")
    }

    /// At the margin a `<details>` ends the list (GitHub: two `<ol>`), and so
    /// does a stray `</details>` (GitHub: `<ol><li>a</li></ol>`, then the
    /// HTML block, which takes "1. b" as its raw text).
    func testDetailsAtTheMarginEndAnOrderedList() throws {
        XCTAssertEqual(try markers("1. a\n<details>\n<summary>S</summary>\n\nbody\n</details>\n1. b"), "1 1")
        XCTAssertEqual(try markers("1. a\n</details>\n1. b"), "1 1")
    }

    // MARK: - Headings with an inline comment

    /// GitHub (`mode=markdown`): `## Install <!-- old -->` → `<h2>Install </h2>`,
    /// id `install-`; `## Install <!-- old --> guide` → id `install--guide`;
    /// `## <!-- y --> B` → id `-b`. The shown title and the Contents read as a
    /// browser shows them: "Install", "Install guide", "B".
    func testAHeadingsCommentIsNeitherShownNorListed() {
        let markdown = "## Install <!-- old -->\n\n## Install <!-- old --> guide\n\n## <!-- y --> B"
        let blocks = parse(markdown)
        let renderer = MarkdownRenderer(theme: theme)
        XCTAssertEqual(ToCEntry.entries(of: blocks).map { $0.shownTitle(renderer: renderer) },
                       ["Install", "Install guide", "B"])
        XCTAssertEqual(HeadingAnchors.ids(for: HeadingAnchors.headings(of: blocks, renderer: renderer).map(\.text)),
                       ["install-", "install--guide", "-b"])
    }

    /// `| a <!-- x --> | b |` → GitHub `<td>a </td>`: the cell shows "a".
    func testATableCellsCommentIsNotShown() throws {
        let blocks = parse("| a <!-- x --> | b |\n|---|---|\n| <!-- y --> c | d |")
        guard case .table(let headers, let rows, _, _) = try XCTUnwrap(blocks.first).content else {
            return XCTFail("no table")
        }
        let renderer = MarkdownRenderer(theme: theme)
        XCTAssertEqual(headers.map { String(renderer.renderInline($0).characters) }, ["a", "b"])
        XCTAssertEqual(rows[0].map { String(renderer.renderInline($0).characters) }, ["c", "d"])
    }

    func testAnInlineCommentLeavesOneSpaceBetweenWordsAndNoneAtTheEnds() {
        let renderer = MarkdownRenderer(theme: theme)
        func shown(_ text: String) -> String { String(renderer.renderInline(text).characters) }
        XCTAssertEqual(shown("a <!-- x --> b"), "a b")
        XCTAssertEqual(shown("a <!-- x --> <!-- y --> b"), "a b")
        XCTAssertEqual(shown("a<!-- x -->b"), "ab")
        XCTAssertEqual(shown("a <!-- x -->"), "a")
        XCTAssertEqual(shown("<!-- x --> b"), "b")
        XCTAssertEqual(shown("**a** <!-- x -->"), "a")
        XCTAssertEqual(shown("`a` <!-- x -->"), "a")
        XCTAssertEqual(shown("a <!-- x"), "a <!-- x")
    }

    // MARK: - A summary is inline text

    /// GitHub: `<summary># Title</summary>` shows "# Title" (a summary is
    /// phrasing content). Every block marker is drawn as its characters:
    /// no heading, bullet, task box, rule, quote or list indent.
    func testASummaryIsInlineTextOnly() throws {
        for caption in ["# Title", "- x", "- [ ] x", "1. x", "---", "> x", "* * *"] {
            let blocks = parse("<details>\n<summary>\(caption)</summary>\n</details>")
            XCTAssertEqual(blocks.count, 1, caption)
            let summary = try XCTUnwrap(blocks.first, caption)
            XCTAssertEqual(plainText(summary), caption)
            XCTAssertNotNil(summary.opensContainer)
            XCTAssertTrue(try paragraphs(summary).allSatisfy { ($0.style?.headIndent ?? 0) == 0 }, caption)
        }
    }

    func testASummaryKeepsInlineFormatting() throws {
        let blocks = parse("<details>\n<summary>**b** `c` [l](https://example.com) $x$</summary>\n</details>")
        let summary = try XCTUnwrap(blocks.first)
        guard case .text(let attr) = summary.content else { return XCTFail() }
        XCTAssertEqual(plainText(summary), "b c l $x$")
        XCTAssertEqual(try traits(of: "b", in: summary)?.contains(.bold), true)
        XCTAssertEqual(try traits(of: "c", in: summary)?.contains(.monoSpace), true)
        XCTAssertEqual(links(summary)["l"], URL(string: "https://example.com"))
        XCTAssertTrue(InlineMathSegmenter.hasMath(attr), "the formula is a formula")
    }

    /// A `<summary>` outside any container, and text beside container tags,
    /// are paragraph TEXT: never a heading or a list item.
    func testStraySummaryAndContainerLineTextStayParagraphText() throws {
        for caption in ["# T", "- x", "1. x", "---"] {
            let blocks = parse("<summary>\(caption)</summary>")
            XCTAssertEqual(texts(blocks), [caption], caption)
            XCTAssertEqual(headingCount(blocks), 0, caption)
            let first = try XCTUnwrap(blocks.first, caption)
            XCTAssertNil(first.opensContainer)
            XCTAssertTrue(try paragraphs(first).allSatisfy { $0.style == nil }, caption)
        }
        let body = parse("<details><summary>S</summary># not a heading</details>")
        XCTAssertEqual(texts(body), ["S", "# not a heading"])
        XCTAssertEqual(headingCount(body), 0)
    }

    // MARK: - A container tag ends an open summary

    /// `<details>⏎<summary>First⏎Body⏎</details>⏎<details>⏎<summary>B</summary>`
    /// is one HTML block on GitHub, so the browser reads it: `</details>`
    /// closes the open summary (HTML "in body": pop to the details), whose
    /// text is "First Body"; the second details is its own, captioned "B".
    func testAContainerTagEndsAnOpenSummary() {
        let blocks = parse("<details>\n<summary>First\nBody\n</details>\n<details>\n<summary>B</summary>")
        XCTAssertEqual(blocks.compactMap { $0.opensContainer?.id }, [0, 1])
        XCTAssertEqual(blocks.filter { $0.opensContainer != nil }.compactMap(plainText), ["First Body", "B"])
        // An opening tag ends it too: the inner details is the outer one's content.
        let nested = parse("<details>\n<summary>A\n<details>\n<summary>B</summary>\n\nx\n</details>\n</details>")
        XCTAssertEqual(nested.map { containerChain($0, in: nested) }, [[], [0], [0, 1]],
                       "the text is inside both the outer and the inner container")
        XCTAssertEqual(nested.compactMap(plainText), ["A", "B", "x"])
        // On one line.
        XCTAssertEqual(parse("<details><summary>T</details>\nafter").compactMap(plainText), ["T", "after"])
    }

    func testAnUnclosedSummaryIsTheRestOfItsLine() {
        // Neither `</summary>` nor a container tag within the look-ahead.
        let blocks = parse("<details>\n<summary>Title\n\nbody one\n\nbody two")
        XCTAssertEqual(blocks.compactMap(plainText), ["Title", "body one", "body two"])
        XCTAssertEqual(blocks.map(container), [nil, 0, 0])
    }

    // MARK: - The tag lexer is linear

    /// `<details>` followed by 100 000 `<a b="` on one line, and lines whose
    /// quoted values never close: the lexer stays linear (it already was;
    /// this pins it).
    func testTheTagLexerIsLinearOnUnclosedQuotes() {
        for unit in ["<a b=\"", "<a b='x", "<a b=\"x\" c='"] {
            XCTAssertNotNil(HTMLBlockSyntax.containerLine(in: ["<details>" + String(repeating: unit, count: 100_000)],
                                                          at: 0))
            let cost = CostScaling.compare(small: 12_500, limit: 24) { n in
                let lines = ["<details>" + String(repeating: unit, count: n)]
                return { _ = HTMLBlockSyntax.containerLine(in: lines, at: 0) }
            }
            XCTAssertLessThanOrEqual(cost.ratio, 24, "\(unit): \(cost.description)")
        }
    }

    // MARK: - `<b>`, `<i>`, `<code>` in a summary

    func testSummaryInlineTagsKeepTheirMarkersTight() throws {
        func caption(_ inner: String) -> String? {
            parse("<details>\n<summary>\(inner)</summary>\n</details>").first.flatMap(plainText)
        }
        XCTAssertEqual(caption("<b> x </b>"), "x")
        XCTAssertEqual(caption("a<b> x </b>b"), "a x b")
        XCTAssertEqual(caption("<i> y </i>"), "y")
        XCTAssertEqual(caption("<b> </b>z"), "z")
        XCTAssertEqual(caption("<code>a`b</code>"), "a`b")
        XCTAssertEqual(caption("<code>`x`</code>"), "`x`")
        XCTAssertEqual(caption("<code><b>c</b></code>"), "c")
        XCTAssertEqual(caption("<b>open"), "open")
        XCTAssertEqual(caption("stray</b> text"), "stray text")
        XCTAssertEqual(caption("<b><i>both</i></b>"), "both")

        let summary = try XCTUnwrap(parse("<details>\n<summary><b> x </b> and <code>a`b</code></summary>\n</details>").first)
        XCTAssertEqual(try traits(of: "x", in: summary)?.contains(.bold), true)
        XCTAssertEqual(try traits(of: "a`b", in: summary)?.contains(.monoSpace), true, "one code span")
    }

    /// #68 T2: `<sup>` / `<sub>` in a summary are scripts, as in a
    /// paragraph (never "H 2 O"): a pair that is the whole caption draws
    /// plain, inside `<code>` they are its text, one left open is closed at
    /// the caption's end (a browser does), a stray closer is dropped; text
    /// beside a container's tags on its line keeps its scripts too.
    func testASummarysScriptsAreScripts() throws {
        func scripts(_ block: MarkdownBlock?) -> [String] {
            guard let block, case .text(let attributed) = block.content else { return [] }
            return attributed.runs.filter { $0[ScriptAttribute.self] != nil }
                .map { String(attributed.characters[$0.range]) }
        }
        let cases: [(caption: String, plain: String, scripts: [String])] = [
            ("The 2<sup>nd</sup> edition of H<sub>2</sub>O", "The 2nd edition of H2O", ["nd", "2"]),
            ("<sup>alone</sup>", "alone", []),
            ("<code>a<sup>b</sup></code>", "ab", []),
            ("x<sup>open", "xopen", ["open"]),
            ("stray</sup> x", "stray x", []),
            ("<b>H<sub>2</sub>O</b>", "H2O", ["2"]),
        ]
        for (caption, plain, expected) in cases {
            let summary = parse("<details>\n<summary>\(caption)</summary>\n</details>").first
            XCTAssertEqual(summary.flatMap(plainText), plain, caption)
            XCTAssertEqual(scripts(summary), expected, caption)
        }
        let line = parse("<details><summary>S</summary>H<sub>2</sub>O and x<sup>2</sup></details>")
        XCTAssertEqual(line.compactMap(plainText), ["S", "H2O and x2"])
        XCTAssertEqual(scripts(line.last), ["2", "2"])
    }

    // MARK: - A comment before the summary

    /// A browser takes the `<summary>` after a comment as the caption.
    func testACommentBeforeTheSummaryKeepsTheCaption() {
        let blocks = parse("<details>\n<!-- c -->\n<summary>X</summary>\n\nbody\n</details>")
        XCTAssertEqual(blocks.compactMap(plainText), ["X", "body"])
        XCTAssertEqual(blocks.map(container), [nil, 0])
        XCTAssertEqual(blocks.first?.opensContainer?.id, 0)
        let multiLine = parse("<details>\n<!--\nnote\n-->\n<summary>X</summary>\n</details>")
        XCTAssertEqual(multiLine.compactMap(plainText), ["X"])
    }

    // MARK: - The summary look-ahead and summary cost

    /// GitHub's HTML block ends at the blank line: `<summary>Usage⏎⏎```html
    /// ⏎<details>⏎```⏎</details>⏎rest` captions "Usage", the fence is code in
    /// the body (PR #66 read it so; the look-ahead had swallowed it).
    func testTheSummaryLookAheadStopsAtABlankLineOrAFence() {
        for markdown in ["<details>\n<summary>Usage\n\n```html\n<details>\n```\n</details>\nrest",
                         "<details>\n<summary>Usage\n```html\n<details>\n```\n</details>\nrest"] {
            let blocks = parse(markdown)
            XCTAssertEqual(blocks.filter { $0.opensContainer != nil }.compactMap(plainText), ["Usage"], markdown)
            XCTAssertTrue(blocks.contains { if case .codeBlock(let code, _) = $0.content { return code == "<details>" }
                                            return false }, markdown)
            XCTAssertEqual(blocks.last.flatMap(plainText), "rest", markdown)
            XCTAssertEqual(blocks.last.flatMap(container), nil, markdown)
        }
        let blocks = parse("<details>\n<summary>Title\n\npara\n\n- a\n</details>")
        XCTAssertEqual(blocks.compactMap(plainText), ["Title", "para", "• a"])
        XCTAssertEqual(blocks.map(container), [nil, 0, 0])
    }

    /// 100 000 nested `<b>` in a summary: linear (`summaryNestingLimit`).
    func testDeeplyNestedSummaryTagsAreLinear() {
        XCTAssertEqual(parse("<details><summary>" + String(repeating: "<b>", count: 100_000) + "x</summary>")
            .first.flatMap(plainText), "x")
        for close in [false, true] {
            let cost = CostScaling.compare(small: 12_500, limit: 24) { n in
                let line = "<details><summary>" + String(repeating: "<b>", count: n) + "x"
                    + (close ? String(repeating: "</b>", count: n) : "") + "</summary>"
                return { _ = HTMLBlockSyntax.containerLine(in: [line], at: 0) }
            }
            XCTAssertLessThanOrEqual(cost.ratio, 24, cost.description)
        }
        // Past the limit no markers, closers absorbed: still bold, one span.
        let deep = String(repeating: "<b>", count: 40) + "y" + String(repeating: "</b>", count: 40) + " z"
        XCTAssertEqual(parse("<details><summary>\(deep)</summary>\n</details>").first.flatMap(plainText), "y z")
    }

    // MARK: - Brackets inside inline comments (references, images)

    /// `X <!-- [ --> b][r]` with `[r]: http://example.com` → GitHub "X  b]" + a
    /// link "r", in a heading, a quote and a table cell: the `[` inside the
    /// comment opens nothing in `ReferenceLinks` either.
    func testReferenceInliningSkipsComments() throws {
        let blocks = parse("## A <!-- [ --> b][r]\n\n> Q <!-- [ --> b][r]\n\n| C <!-- [ --> b][r] | x |\n|---|---|\n\n"
            + "[r]: http://example.com")
        let renderer = MarkdownRenderer(theme: theme)
        var shown: [AttributedString] = []
        for block in blocks {
            switch block.content {
            case .heading(let level, let title, _): shown.append(renderer.renderHeader(title, level: level))
            case .blockquote(let content, _): shown.append(renderer.renderQuotedBody(content))
            case .table(let headers, _, _, _): shown.append(renderer.renderInline(headers[0]))
            default: break
            }
        }
        XCTAssertEqual(shown.map { String($0.characters).trimmingCharacters(in: .whitespacesAndNewlines) },
                       ["A b]r", "Q b]r", "C b]r"])
        for text in shown {
            let link = text.runs.first { String(text[$0.range].characters) == "r" }?.link
            XCTAssertEqual(link, URL(string: "http://example.com"))
        }
    }

    /// `![a <!-- x](y) -->z` → GitHub "![a z": the comment binds tighter than
    /// the image's brackets. One inside the alt keeps the picture.
    func testAnImageWhoseAltACommentCrossesIsNoImage() {
        let renderer = MarkdownRenderer(theme: theme)
        XCTAssertEqual(String(renderer.renderInline("![a <!-- x](y) -->z").characters), "![a z")
        XCTAssertTrue(String(renderer.renderInline("![a <!-- x --> b](y)").characters).hasPrefix("[Image"))
        XCTAssertTrue(String(renderer.renderInline("![`<!--`](y) -->").characters).hasPrefix("[Image"),
                      "a `<!--` in a code span opens nothing")
        let cost = CostScaling.compare(small: 12_500, limit: 24) { n in
            let line = String(repeating: "![<!--](y)", count: n) + "-->"
            return { _ = renderer.renderInline(line) }
        }
        XCTAssertLessThanOrEqual(cost.ratio, 24, cost.description)
    }

    /// A `]` inside an inline comment closes no bracket (raw HTML outranks
    /// brackets, `InlineSyntaxScanner.PairTable`). GitHub: `![a <!-- b](x)
    /// c -->](y.png)` is ONE picture, alt "a <!-- b](x) c -->" as written,
    /// in text and on its own line — never a "!" and a link.
    func testABracketInsideACommentClosesNothing() throws {
        let renderer = MarkdownRenderer(theme: theme)
        let inline = renderer.renderInline("text ![a <!-- b](x) c -->](y.png) more")
        XCTAssertEqual(String(inline.characters), "text [Image: a <!-- b](x) c -->] more")
        let linked = inline.runs.filter { $0.link != nil }.map { String(inline[$0.range].characters) }
        XCTAssertEqual(linked, ["[Image: a <!-- b](x) c -->]"])
        guard case .image(let url, let alt, _, _) = try XCTUnwrap(parse("![a <!-- b](x) c -->](y.png)").first).content else {
            return XCTFail("no picture")
        }
        XCTAssertEqual(url, "y.png")
        XCTAssertEqual(alt, "a <!-- b](x) c -->")
        // A comment that never closes is text: its `]` counts (GitHub: the
        // image `![a <!-- b](x)`).
        XCTAssertEqual(String(renderer.renderInline("![a <!-- b](x) c").characters), "[Image: a <!-- b] c")
        // Many comments in brackets: still one linear pass.
        let cost = CostScaling.compare(small: 12_500, limit: 24) { n in
            let line = String(repeating: "[<!-- ] -->", count: n) + String(repeating: "]", count: n)
            return { _ = renderer.renderInline(line) }
        }
        XCTAssertLessThanOrEqual(cost.ratio, 24, cost.description)
    }

    /// `standaloneImages` reads a line through ONE pair table, as
    /// `imageOnlyLine` does: each image's alt was scanned to the line's end
    /// for a `-->` when it held an unclosed `<!--`, so `intro⏎` + 100 000
    /// `![<!--](x)` was quadratic. Every path that asks it: the
    /// image-line branch, a paragraph's line, quote laziness, the
    /// definition-list term check, and the scanner itself.
    func testImageLinesWithUnclosedCommentsInTheirAltsAreLinear() {
        let parser = MarkdownBlockParser(theme: theme)
        func images(_ n: Int) -> String { String(repeating: "![<!--](x)", count: n) }
        let paths: [(name: String, markdown: (Int) -> String)] = [
            ("image line", { images($0) }), ("after a paragraph", { "intro\n" + images($0) }),
            ("quote laziness", { "> a\n" + images($0) }), ("term check", { images($0) + "\n: definition" }),
        ]
        for path in paths {
            let cost = CostScaling.compare(small: 2_000, limit: 24) { n in
                let markdown = path.markdown(n)
                return { _ = parser.parse(markdown) }
            }
            XCTAssertLessThanOrEqual(cost.ratio, 24, "\(path.name): \(cost.description)")
        }
        let direct = CostScaling.compare(small: 12_500, limit: 24) { n in
            let line = images(n)
            return { _ = InlineSyntaxScanner.standaloneImages(in: line[...], references: [:]) }
        }
        XCTAssertLessThanOrEqual(direct.ratio, 24, direct.description)
        XCTAssertEqual(InlineSyntaxScanner.standaloneImages(in: images(3)[...], references: [:])?.map(\.alt),
                       ["<!--", "<!--", "<!--"])
    }

    // MARK: - What follows a comment, and comments beside tags

    /// GitHub: `one⏎⏎<!-- a --> <!-- b -->⏎⏎two` draws one and two only;
    /// `<!-- x --><details>` opens a details.
    func testCommentsAfterACommentDrawNothingAndATagAfterOneIsRead() {
        let two = parse("one\n\n<!-- a --> <!-- b -->\n\ntwo")
        XCTAssertEqual(texts(two), ["one", "two"])
        XCTAssertEqual(two.count, 2, "no empty row")
        for markdown in ["<!-- x --><details>\n<summary>S</summary>\n\nbody\n</details>\nafter",
                         "<!--\nx\n--> <details>\n<summary>S</summary>\n\nbody\n</details>\nafter",
                         "<!-- x --> <!-- y --><details><summary>S</summary>\n\nbody\n</details>\nafter"] {
            let blocks = parse(markdown)
            XCTAssertEqual(blocks.compactMap(plainText), ["S", "body", "after"], markdown)
            XCTAssertEqual(opens(blocks.first)?.id, 0, markdown)
            XCTAssertEqual(blocks.map(container), [nil, 0, nil], markdown)
        }
        // The caption after a comment is drawn, so its references count.
        XCTAssertEqual(footnoteList(parse("<!-- x --><details><summary>S[^a]</summary>\n</details>\n\n[^a]: A")),
                       ["1. A"])
    }

    /// `<!-- a --> t <!-- b⏎more⏎-->⏎after`: the second comment does not
    /// close on its line, so it opens the block again, as a line start would
    /// (GitHub's sanitizer drops everything after it; QuickMD ends it at the
    /// next `-->`).
    func testAnUnclosedCommentAfterTextOpensTheBlockAgain() {
        XCTAssertEqual(texts(parse("<!-- a --> t <!-- b\nmore\n-->\nafter")), ["t", "after"])
        XCTAssertEqual(texts(parse("<!-- a --> <!-- b\nmore\n--> after")), ["after"])
        // A `<!--` in a code span is code, not an opener.
        XCTAssertEqual(texts(parse("<!-- a --> use `<!--` here\nnext")), ["use <!-- here", "next"])
    }

    /// GitHub: `<details> <!-- note -->⏎<summary>X</summary>⏎⏎body⏎</details>
    /// <!-- end -->` is caption X and the body, nothing else. A tag inside a
    /// comment is no tag.
    func testACommentBesideContainerTagsIsNothing() {
        let blocks = parse("<details> <!-- note -->\n<summary>X</summary>\n\nbody\n</details> <!-- end -->")
        XCTAssertEqual(blocks.compactMap(plainText), ["X", "body"])
        XCTAssertEqual(blocks.count, 2)
        XCTAssertEqual(opens(blocks.first)?.id, 0)
        let hidden = parse("<details><!-- <summary>No</summary> -->\n<summary>Yes</summary>\n</details>")
        XCTAssertEqual(hidden.compactMap(plainText), ["Yes"])
        XCTAssertEqual(parse("<details><summary>A <!-- x --> B</summary>\n</details>").compactMap(plainText), ["A B"])
    }

    /// `- item⏎⏎    <!--⏎    old one⏎⏎    old two⏎    -->⏎⏎- next` → GitHub:
    /// items "item" and "next", the comment hidden (four columns are two
    /// past the item's content column). A definition inside it is none.
    func testACommentIndentedUnderAnItemIsHidden() throws {
        let blocks = parse("- item\n\n    <!--\n    old one\n\n    old two\n    -->\n\n- next")
        XCTAssertFalse(texts(blocks).contains { $0.contains("old") }, "\(texts(blocks))")
        XCTAssertEqual(try markers("- item\n\n    <!--\n    old one\n\n    old two\n    -->\n\n- next"), "• •")
        let definition = parse("- item\n\n    <!--\n    [a]: http://x\n    -->\n\nSee [a]")
        XCTAssertEqual(texts(definition).last, "See [a]")
        XCTAssertTrue(links(try XCTUnwrap(definition.last)).isEmpty)
        // Four columns past the content column: the item's indented code.
        let code = parse("- a\n\n      <!-- x -->")
        XCTAssertTrue(code.contains { if case .codeBlock(let text, _) = $0.content { return text == "<!-- x -->" }
                                      return false })
        // An unclosed one ends with its item (cmark), in both passes: the
        // fence at the margin is code, its `[b]:` no definition, and the
        // definition after it is taken. (GitHub's sanitizer then drops the
        // rest of the page; see `testThePrePassAndTheBlockLoopAgreeOnACommentStart`.)
        let fenced = parse("- item\n\n    <!-- open\n```\n[b]: http://y\n```\n\n[a]: http://x\nSee [a] [b]")
        XCTAssertTrue(fenced.contains { if case .codeBlock(let text, _) = $0.content { return text == "[b]: http://y" }
                                        return false })
        XCTAssertEqual(texts(fenced).last, "See a [b]")
        XCTAssertEqual(links(try XCTUnwrap(fenced.last)), ["a": URL(string: "http://x")!])
    }

    /// `> quoted⏎    <!-- note --> continued` → GitHub keeps "continued" in
    /// the quote: four columns start no HTML block, so the line is lazy.
    func testAFarIndentedCommentLineContinuesAQuoteLazily() throws {
        let blocks = parse("> quoted\n    <!-- note --> continued")
        XCTAssertEqual(blocks.count, 1)
        guard case .blockquote(let content, _) = try XCTUnwrap(blocks.first).content else { return XCTFail() }
        XCTAssertTrue(content.contains("continued"), content)
    }

    // MARK: - Comments inside block quotes and alerts

    /// Each quote or alert block as its markers (or its alert kind) and the
    /// paragraphs `renderQuotedBody` draws, " | " between paragraphs.
    private func quotes(_ blocks: [MarkdownBlock]) -> [String] {
        let renderer = MarkdownRenderer(theme: theme)
        return blocks.compactMap { block in
            let head: String, content: String
            switch block.content {
            case .blockquote(let body, let level): (head, content) = (String(repeating: ">", count: level), body)
            case .alert(let kind, let body): (head, content) = (kind.rawValue, body)
            default: return nil
            }
            let shown = String(renderer.renderQuotedBody(content).characters).components(separatedBy: "\n")
                .map { $0.trimmingCharacters(in: .whitespaces) }
            return ([head] + shown.map { $0.isEmpty ? "|" : $0 }).joined(separator: " ")
        }
    }

    /// The quote reads comments by the one rule (`QuoteTip` →
    /// `CommentBlockReader`, column 0 = the quote's content). GitHub
    /// (`gh api markdown`, 2026-11-26), each quote's paragraphs:
    /// `> a⏎> <!-- x⏎>⏎> y -->⏎> b` → a, b; `> <!-- a⏎>⏎> b -->⏎> c` → c;
    /// `> <!-- x⏎>⏎> y --> after⏎> b` → " after", b; `> a⏎> <!-- x -->⏎> b` →
    /// a, b; `> <!-- x⏎>> nested⏎> -->⏎> b` → b; `> <!-- x⏎> ```⏎> -->⏎> b` →
    /// b; `> ```⏎> <!-- x⏎> ```⏎> b -->` → the code `<!-- x`, then "b -->";
    /// `> a⏎>     <!-- x⏎>⏎> y -->` → "a <!-- x", "y -->" (four columns).
    func testACommentInAQuoteRunsOverBlankQuoteLines() {
        XCTAssertEqual(quotes(parse("> a\n> <!-- x\n>\n> y -->\n> b")), ["> a | b"])
        XCTAssertEqual(quotes(parse("> <!-- a\n>\n> b -->\n> c")), ["> c"])
        XCTAssertEqual(quotes(parse("> <!-- x\n>\n> y --> after\n> b")), ["> after | b"])
        XCTAssertEqual(quotes(parse("> a\n> <!-- x -->\n> b")), ["> a | b"])
        XCTAssertEqual(quotes(parse("> <!-- x\n>> nested\n> -->\n> b")), ["> b"])
        XCTAssertEqual(quotes(parse("> <!-- x\n> ```\n> -->\n> b")), ["> b"])
        let fenced = quotes(parse("> ```\n> <!-- x\n> ```\n> b -->"))
        XCTAssertEqual(fenced.count, 1)
        XCTAssertTrue(fenced.first?.contains("<!-- x") == true && fenced.first?.hasSuffix("b -->") == true, "\(fenced)")
        XCTAssertEqual(quotes(parse("> a\n>     <!-- x\n>\n> y -->")), ["> a <!-- x | y -->"])
        // Without a blank line inside, as before (one comment, hidden).
        XCTAssertEqual(quotes(parse("> <!-- a\n> b -->\n> c")), ["> c"])
    }

    /// A closed comment block ends with its `-->` line: a line without `>`
    /// (or with fewer) after it never continues the quote (no laziness for
    /// HTML blocks). GitHub: `> a⏎> <!-- x⏎> y -->⏎lazy` → quote a, then
    /// paragraph "lazy"; `> <!-- x --> text⏎lazy` → quote " text",
    /// paragraph "lazy". An unclosed one with no `-->` after it ends with
    /// its quote and the rest is read on (`> a⏎> <!-- x⏎>⏎> y⏎⏎out`): cmark
    /// does so; GitHub's sanitizer then hides the rest of the page — the
    /// deviation kept for list items too. With a `-->` later it runs on to
    /// it (`testAQuoteCommentRunsOnToALaterCloser`).
    func testACommentInAQuoteEndsWithTheQuote() {
        var blocks = parse("> a\n> <!-- x\n> y -->\nlazy")
        XCTAssertEqual(quotes(blocks), ["> a"])
        XCTAssertEqual(texts(blocks), ["lazy"])
        blocks = parse("> <!-- x --> text\nlazy")
        XCTAssertEqual(quotes(blocks), ["> text"])
        XCTAssertEqual(texts(blocks), ["lazy"])
        blocks = parse("> a\n> <!-- x\n>\n> y\n\nout")
        XCTAssertEqual(quotes(blocks), ["> a"])
        XCTAssertEqual(texts(blocks), ["out"])
    }

    /// An alert's body is a quote body. GitHub: `> [!NOTE]⏎> <!-- x⏎>⏎>
    /// y -->⏎> body` and `> [!NOTE]⏎> <!-- x -->⏎> body` → a note "body";
    /// `> [!NOTE]⏎> <!-- x -->` → a plain quote "[!NOTE]" (no body);
    /// `> <!-- x -->⏎> [!NOTE]⏎> body` → a note "body" (a comment before the
    /// marker leaves no blank line).
    func testACommentInAnAlert() {
        XCTAssertEqual(quotes(parse("> [!NOTE]\n> <!-- x\n>\n> y -->\n> body")), ["note body"])
        XCTAssertEqual(quotes(parse("> [!NOTE]\n> <!-- x -->\n> body")), ["note body"])
        XCTAssertEqual(quotes(parse("> [!NOTE]\n> <!-- x -->")), ["> [!NOTE]"])
        XCTAssertEqual(quotes(parse("> <!-- x -->\n> [!NOTE]\n> body")), ["note body"])
    }

    /// The pre-pass reads the quote's comments by the same `QuoteTip`.
    /// GitHub: `> a⏎> <!-- [^n]⏎>⏎> -->⏎> b[^m] c[^n]` numbers m 1, n 2 (the
    /// comment's `[^n]` cites nothing); a `[r]:` or `[^f]:` inside a quote's
    /// comment defines nothing (`[r]`, `Text[^f]` stay text).
    func testAQuoteCommentHoldsNoReferencesOrDefinitions() {
        XCTAssertEqual(footnoteList(parse("> a\n> <!-- [^n]\n>\n> -->\n> b[^m] c[^n]\n\n[^n]: N\n[^m]: M")),
                       ["1. M", "2. N"])
        XCTAssertEqual(quotes(parse("> a\n> <!-- x\n>\n> [r]: http://example.com\n> -->\n> [r]")), ["> a | [r]"])
        let footnote = parse("> <!-- x\n>\n> [^f]: F\n> -->\n\nText[^f]")
        XCTAssertEqual(texts(footnote), ["Text[^f]"])
        XCTAssertTrue(footnoteList(footnote).isEmpty)
        // The text beside a quote's comment is drawn as Markdown (the
        // deliberate deviation: GitHub shows " b[^b]" raw), so its reference
        // counts, as it does beside a comment outside a quote.
        XCTAssertEqual(footnoteList(parse("> <!-- x --> b[^b]\n\nText[^a]\n\n[^a]: A\n[^b]: B")), ["1. B", "2. A"])
    }

    /// Formulas: GitHub reads the HTML block before any `$$` (`> $$⏎>
    /// <!-- x -->⏎> $$` is "$$", the comment, "$$"), and so does the quote:
    /// the comment's line is a blank line of the body. Its display math is
    /// then what the page draws for the body's lines (`quotedBodyLines`,
    /// 1.17): `$$`, a blank line, `$$` is an empty formula there, drawn as
    /// nothing (GitHub draws the two `$$` as text).
    /// A `<!--` inside a formula beside a comment opens nothing
    /// (formulas are decided first, `unclosedCommentStart`): KNOWN
    /// DEVIATION from GitHub, whose sanitizer reads `$x <!-- y$` as an
    /// unclosed comment.
    func testCommentsAndFormulasInAQuote() throws {
        guard case .blockquote(let empty, _) = try XCTUnwrap(parse("> $$\n> <!-- x -->\n> $$").first).content else {
            return XCTFail()
        }
        XCTAssertEqual(empty, "$$\n\n$$")
        XCTAssertEqual(MarkdownRenderer.quotedBodyLines(empty, definitions: .none), [])
        guard case .blockquote(let math, _) = try XCTUnwrap(parse("> $$\n> x\n> $$").first).content else {
            return XCTFail()
        }
        XCTAssertEqual(MarkdownRenderer.quotedBodyLines(math, definitions: .none), [.displayMath(latex: "x")])
        let formula = parse("> <!-- a --> $x <!-- y$\n> b")
        XCTAssertEqual(formula.count, 1)
        guard case .blockquote(let shown, _) = try XCTUnwrap(formula.first).content else { return XCTFail() }
        XCTAssertTrue(shown.contains("$x <!-- y$") && shown.hasSuffix("b"), shown)
    }

    /// A quote that holds only a comment draws no row (GitHub: an empty
    /// blockquote), yet it ends an ordered list as that blockquote does
    /// (GitHub: `1. a⏎> <!-- x -->⏎1. b` is two lists, b numbered 1).
    func testAQuoteOfOnlyACommentDrawsNothingButEndsAList() throws {
        let blocks = parse("> <!-- x -->\n\npara")
        XCTAssertTrue(quotes(blocks).isEmpty)
        XCTAssertEqual(texts(blocks), ["para"])
        XCTAssertEqual(try markers("1. a\n> <!-- x -->\n1. b"), "1 1")
        XCTAssertEqual(try markers("1. a\n> <!-- x\n>\n> -->\n1. b"), "1 1")
        // A comment inside the item's quote: the list goes on (b is 2).
        XCTAssertEqual(try markers("1. a\n   > <!-- x -->\n2. b"), "1 2")
    }

    /// A list inside a quote has no list structure in the quote body, so a
    /// comment there counts from the quote's margin. GitHub and QuickMD hide
    /// `>   <!-- x` under `> - item`. KNOWN DEVIATION, pinned: `>     <!-- x`
    /// (the four-space continuation style) is text here, while GitHub
    /// hides it in the item.
    func testACommentInAListInsideAQuote() {
        // (The quote's list lines are drawn as list lines since 1.17.)
        let hidden = quotes(parse("> - item\n>\n>   <!-- x\n>\n>   y -->\n> - next"))
        XCTAssertEqual(hidden, ["> • item | • next"])
        let shown = quotes(parse("> - item\n>\n>     <!-- x\n>\n>     y -->\n> - next"))
        XCTAssertTrue(shown.first?.contains("<!-- x") == true, "\(shown)")
    }

    // MARK: - A comment runs on to a later `-->`

    /// A comment opened in an item ends with the item only when no later
    /// line holds a `-->`; otherwise it runs to that line (as the browser
    /// reads GitHub's page; PR #66 did so too). GitHub: `- one⏎  <!--⏎-
    /// two⏎- three⏎  -->⏎⏎after` and `1. one⏎   <!-- old⏎2. two⏎   -->⏎3.
    /// three` show "one" only (its sanitizer then hides the rest; QuickMD
    /// shows what follows the `-->`). Without a later `-->` the comment-block input above
    /// keeps item 2 and its definition
    /// (`testThePrePassAndTheBlockLoopAgreeOnACommentStart`).
    func testACommentInAnItemRunsOnToALaterCloser() throws {
        let bullets = parse("- one\n  <!--\n- two\n- three\n  -->\n\nafter")
        XCTAssertFalse(texts(bullets).contains { $0.contains("two") || $0.contains("three") }, "\(texts(bullets))")
        XCTAssertEqual(texts(bullets).last, "after")
        XCTAssertEqual(try markers("- one\n  <!--\n- two\n- three\n  -->\n\nafter"), "•")
        let ordered = parse("1. one\n   <!-- old\n2. two\n   -->\n3. three")
        XCTAssertFalse(texts(ordered).contains { $0.contains("two") }, "\(texts(ordered))")
        XCTAssertTrue(texts(ordered).contains { $0.contains("three") }, "\(texts(ordered))")
        XCTAssertEqual(try markers("1. one\n   <!-- old\n2. two\n   -->\n3. three"), "1 2")
        // Both passes: what the comment hides defines and cites nothing.
        let defined = parse("- one\n  <!--\n[a]: http://x\n  -->\n\nSee [a]")
        XCTAssertEqual(texts(defined).last, "See [a]")
        XCTAssertTrue(links(try XCTUnwrap(defined.last)).isEmpty)
        XCTAssertEqual(footnoteList(parse("- one\n  <!--\nText[^b]\n  -->\n\nText[^a] [^b]\n\n[^a]: A\n[^b]: B")),
                       ["1. A", "2. B"])
    }

    /// The same rule for a quote's comment: it runs on past the group's
    /// end to a later `-->`. GitHub: `> a⏎> <!-- x⏎lazy⏎> y -->` shows only
    /// quote "a" (QuickMD too); with `⏎⏎after` it also shows only "a" (its
    /// sanitizer; QuickMD shows "after"). `> a⏎> <!-- x⏎>⏎y -->⏎> b`: the
    /// comment closes on the line without `>` and "b" goes on in the quote.
    func testAQuoteCommentRunsOnToALaterCloser() {
        XCTAssertEqual(quotes(parse("> a\n> <!-- x\nlazy\n> y -->")), ["> a"])
        XCTAssertTrue(texts(parse("> a\n> <!-- x\nlazy\n> y -->")).isEmpty)
        let after = parse("> a\n> <!-- x\nlazy\n> y -->\n\nafter")
        XCTAssertEqual(quotes(after), ["> a"])
        XCTAssertEqual(texts(after), ["after"])
        let closed = parse("> a\n> <!-- x\n>\ny -->\n> b")
        XCTAssertEqual(quotes(closed), ["> a | b"])
        XCTAssertTrue(texts(closed).isEmpty)
        XCTAssertEqual(quotes(parse("> > <!-- x\n> y -->\n> z")), ["> z"])
        // Both passes: a definition or footnote in the run-on part is none.
        XCTAssertEqual(quotes(parse("> a\n> <!-- x\n[r]: http://example.com\n> -->\n> [r]")), ["> a | [r]"])
        let footnote = parse("> <!-- x\n[^f]: F\n> -->\n\nText[^f]")
        XCTAssertEqual(texts(footnote), ["Text[^f]"])
        XCTAssertTrue(footnoteList(footnote).isEmpty)
        // A fence line in the run-on part is comment, not code.
        XCTAssertFalse(parse("> <!-- x\n```\n> -->\nafter").contains {
            if case .codeBlock = $0.content { return true } else { return false }
        })
    }

    /// The "later `-->`" question is answered once per parse
    /// (`commentCloserFollows`): many comments that end with their item or
    /// quote stay linear.
    func testManyCommentsEndingWithTheirContainerAreLinear() {
        let parser = MarkdownBlockParser(theme: theme)
        for unit in ["- a\n  <!--\n", "> a\n> <!--\nx\n", "1. a\n   <!-- x\n\n"] {
            let cost = CostScaling.compare(small: 2_000, limit: 24) { n in
                let markdown = "-->\n" + String(repeating: unit, count: n)
                return { _ = parser.parse(markdown) }
            }
            XCTAssertLessThanOrEqual(cost.ratio, 24, "\(unit.debugDescription): \(cost.description)")
        }
    }

    /// A container line whose text ends in an unclosed `<!--` opens a
    /// comment block there, as a line start would. GitHub:
    /// `<details> <!-- note⏎more⏎-->⏎<summary>X</summary>⏎⏎body⏎</details>`
    /// → caption "X", body; `<details>⏎<summary>S</summary> <!-- open⏎⏎body⏎
    /// </details>` → caption "S" and nothing else (the comment never closes).
    func testAnUnclosedCommentOnAContainerLineOpensACommentBlock() throws {
        let blocks = parse("<details> <!-- note\nmore\n-->\n<summary>X</summary>\n\nbody\n</details>")
        XCTAssertEqual(blocks.compactMap(plainText), ["X", "body"])
        XCTAssertEqual(opens(blocks.first)?.id, 0)
        XCTAssertEqual(parse("<details>\n<summary>S</summary> <!-- open\n\nbody\n</details>").compactMap(plainText), ["S"])
        // The text after its `-->` is shown; a container tag there is read.
        XCTAssertEqual(parse("<details> <!-- a\n--> b\n</details>").compactMap(plainText), ["Details", "b"])
        let nested = parse("<details> <!-- a\n--><details><summary>In</summary>\n</details>\n</details>")
        XCTAssertEqual(nested.compactMap(plainText), ["Details", "In"])
        // In an item it ends with the item when no `-->` follows.
        XCTAssertEqual(try markers("- a\n  <details> <!-- x\n- b"), "• •")
        // Both passes: what it hides cites and defines nothing.
        XCTAssertEqual(footnoteList(parse("<details> <!-- [^b]\nText[^b]\n-->\n<summary>X</summary>\n</details>\n\n"
            + "Text[^a] [^b]\n\n[^a]: A\n[^b]: B")), ["1. A", "2. B"])
        let defined = parse("<details> <!-- x\n\n[r]: http://example.com\n-->\n</details>\n\n[r]")
        XCTAssertEqual(defined.compactMap(plainText).last, "[r]")
        XCTAssertTrue(links(try XCTUnwrap(defined.last)).isEmpty)
    }

    /// A container line after a comment's `-->` is read where the comment
    /// ends, by both passes alike — never as the next line's indented code.
    /// GitHub: `- a⏎  <!--⏎          --> <details>⏎  <summary>S</summary>⏎⏎
    /// body⏎  </details>` → item a holding a details "S" with "body".
    func testAContainerLineAfterACommentsCloserIsReadThere() throws {
        let blocks = parse("- a\n  <!--\n          --> <details>\n  <summary>S</summary>\n\n  body\n  </details>")
        XCTAssertFalse(blocks.contains { if case .codeBlock = $0.content { return true } else { return false } })
        XCTAssertEqual(blocks.filter { $0.opensContainer != nil }.compactMap(plainText), ["S"])
        XCTAssertEqual(try markers("- a\n  <!--\n          --> <details>\n  <summary>S</summary>\n\n  body\n  </details>"),
                       "•")
        // The pre-pass counted the summary's reference; the block loop draws it.
        let cited = parse("- a\n  <!--\n          --> <details><summary>S[^b]</summary>\n  </details>\n\nText[^a]\n\n"
            + "[^a]: A\n[^b]: B")
        XCTAssertFalse(cited.contains { if case .codeBlock = $0.content { return true } else { return false } })
        XCTAssertEqual(footnoteList(cited), ["1. B", "2. A"])
    }

    /// Both passes tell their list nesting the same about a container line
    /// (`ListNesting.containerLine`), so they agree on the item a later
    /// comment counts from. Two inputs that split them before: a lazy line
    /// after a container line that ends in text (the block loop kept item a
    /// open, the pre-pass closed it), and the lines a multi-line summary
    /// takes (only the pre-pass read them). Then `    <!--` was item a's
    /// comment for the block loop (hidden, with its `[^n]`) and text for the
    /// pre-pass (which counted `[^n]` first): the numbers no longer
    /// followed what is drawn.
    func testBothPassesReadAContainerLineAlikeForTheNesting() {
        let comment = "\n\n    <!--\n\n    [^n]\n    -->\n\nText[^m] and[^n]\n\n[^m]: M\n[^n]: N"
        for start in ["- a\n\n  <details> text\nlazy", "- a\n\n  <details><summary>S\nline two\n  </summary>"] {
            let blocks = parse(start + comment)
            XCTAssertFalse(texts(blocks).contains { $0.contains("[^n]") || $0.contains("<!--") }, start)
            XCTAssertEqual(footnoteList(blocks), ["1. M", "2. N"], start)
        }
    }

    // MARK: - An alert after blank quote lines

    /// GitHub (`gh api markdown`, 2026-11-26): blank quote lines before the
    /// marker do not prevent an alert — `>⏎> [!NOTE]⏎> body`, two of them,
    /// `> ` and `>   ` with white space, and a blank line after the marker
    /// (`>⏎> [!NOTE]⏎>⏎> body`) are all a note "body"; a nested quote after
    /// the marker is its body too. The marker alone stays a plain quote
    /// (`>⏎> [!NOTE]`, `>⏎> [!NOTE]⏎>`). The blank lines draw nothing.
    func testAnAlertMarkerAfterBlankQuoteLines() throws {
        for markdown in [">\n> [!NOTE]\n> body", ">\n>\n> [!NOTE]\n> body", "> \n> [!NOTE]\n> body",
                         ">   \n> [!NOTE]\n> body", ">\n> [!NOTE]\n>\n> body", "> [!NOTE]\n>\n>\n> body"] {
            let blocks = parse(markdown)
            XCTAssertEqual(quotes(blocks), ["note body"], markdown.debugDescription)
            guard case .alert(_, let body) = try XCTUnwrap(blocks.first).content else { continue }
            XCTAssertEqual(body, "body", "no blank line before or after the body: \(markdown.debugDescription)")
        }
        XCTAssertEqual(quotes(parse(">\n> [!NOTE]")), ["> [!NOTE]"])
        XCTAssertEqual(quotes(parse(">\n> [!NOTE]\n>")), ["> [!NOTE]"])
        let nested = parse(">\n> [!NOTE]\n> > nested")
        guard case .alert(let kind, _) = try XCTUnwrap(nested.first).content else { return XCTFail("\(quotes(nested))") }
        XCTAssertEqual(kind, .note)
        XCTAssertEqual(quotes(parse(">\n> [!TIP]\n> body\n\n> [!WARNING]\n> w")), ["tip body", "warning w"])
        // After a leading comment and a blank quote line too (GitHub: a note).
        XCTAssertEqual(quotes(parse("> <!-- x -->\n>\n> [!NOTE]\n> body")), ["note body"])
    }

    // MARK: - The first later `-->` ends it, whatever the line is

    /// The code blocks of `blocks`: language and code.
    private func codeBlocks(_ blocks: [MarkdownBlock]) -> [String] {
        blocks.compactMap { block in
            guard case .codeBlock(let code, let language) = block.content else { return nil }
            return "\(language)|\(code.trimmingCharacters(in: .whitespacesAndNewlines))"
        }
    }

    /// The deliberate deviation (`CommentBlockReader.endsBefore`): a comment
    /// left open in an item runs to the FIRST later line that holds `-->`,
    /// whatever that line is, and the text after that `-->` is drawn.
    /// GitHub hides everything after such a comment: both inputs below draw
    /// only "a" there.
    func testACommentInAnItemEndsAtTheFirstLaterArrowWhateverTheLine() {
        // An arrow in prose.
        let prose = parse("- a\n  <!-- note\n- b\n\nUse x --> y here.\n\nafter")
        XCTAssertEqual(texts(prose).map { $0.trimmingCharacters(in: .whitespaces) }, ["• a", "y here.", "after"])
        // `A --> B` in a Mermaid fence: the fence's closing line then opens a
        // code block for the rest of the document — exactly as GitHub reads
        // a TOP-LEVEL comment (`<!-- todo⏎```mermaid⏎graph LR⏎A --> B⏎```⏎⏎
        // after`: " B", then a code block "after"), which QuickMD reads so too.
        let fence = "```mermaid\ngraph LR\nA --> B\n```\n\nafter"
        for markdown in ["- a\n  <!-- todo\n- b\n\n" + fence, "<!-- todo\n" + fence] {
            let blocks = parse(markdown)
            XCTAssertEqual(texts(blocks).last?.trimmingCharacters(in: .whitespaces), "B", markdown)
            XCTAssertEqual(codeBlocks(blocks), ["|after"], markdown)
            XCTAssertFalse(blocks.contains {
                if case .mermaidDiagram = $0.content { return true } else { return false }
            }, markdown)
        }
    }

    // MARK: - The text after a quote comment's `-->` on a line without `>`

    /// `QuoteTip.endsQuote`: when a quote's comment runs on and
    /// ends on a line WITHOUT `>`, the text after its `-->` is outside the
    /// quote — a paragraph of its own, as beside a comment outside one —
    /// and the quote ends there. It was drawn inside the quote. GitHub draws
    /// nothing after the comment (`> a⏎> <!-- x⏎lazy⏎y --> tail` is the
    /// quote "a" alone); CommonMark puts that line outside the quote (an
    /// HTML block has no lazy lines).
    func testTextAfterAQuoteCommentsCloserOnALineWithoutMarkerIsOutsideTheQuote() {
        let tail = parse("> a\n> <!-- x\nlazy\ny --> tail")
        XCTAssertEqual(quotes(tail), ["> a"])
        XCTAssertEqual(texts(tail), ["tail"])
        // The quote ends there: a line after it is outside it, a marked one
        // a new quote.
        let after = parse("> a\n> <!-- x\ny --> tail\nnext\n> b")
        XCTAssertEqual(quotes(after), ["> a", "> b"])
        XCTAssertEqual(texts(after), ["tail", "next"])
        // An alert too; drawn as text whatever it starts with.
        let alert = parse("> [!NOTE]\n> body\n> <!-- x\ny --> # tail")
        XCTAssertEqual(quotes(alert), ["note body"])
        XCTAssertEqual(texts(alert), ["# tail"])
        XCTAssertEqual(headingCount(alert), 0)
        // A marker with nothing but the comment stays a plain quote: the
        // quote after the text is no body of it.
        let marker = parse("> [!NOTE]\n> <!-- x\ny --> tail\n> b")
        XCTAssertEqual(quotes(marker), ["> [!NOTE]", "> b"])
        XCTAssertEqual(texts(marker), ["tail"])
        // A container tag after it is a container line, as after a comment
        // block; both passes read it (the summary's reference counts first).
        let details = parse("> a\n> <!-- x\ny --> <details>\n<summary>S</summary>\n\nbody\n</details>")
        XCTAssertEqual(quotes(details), ["> a"])
        XCTAssertEqual(details.filter { $0.opensContainer != nil }.compactMap(plainText), ["S"])
        let cited = parse("> a\n> <!-- x\ny --> <details><summary>S[^b]</summary>\n</details>\n\nText[^a]\n\n"
            + "[^a]: A\n[^b]: B")
        XCTAssertEqual(footnoteList(cited), ["1. B", "2. A"])
        // Unchanged: a closer line with `>` keeps its text in the quote, and
        // nothing after the `-->` keeps the quote going.
        XCTAssertEqual(quotes(parse("> a\n> <!-- x\nlazy\n> y --> tail")), ["> a | tail"])
        XCTAssertEqual(quotes(parse("> a\n> <!-- x\n>\ny -->\n> b")), ["> a | b"])
        // In an item, the text stays the item's.
        let item = parse("- i\n  > a\n  > <!-- x\n  y --> tail")
        XCTAssertEqual(quotes(item), ["> a"])
        XCTAssertEqual(texts(item).map { $0.trimmingCharacters(in: .whitespaces) }, ["• i", "tail"])
    }

    // MARK: - A picture's brackets are the inline pass's brackets

    /// The text of a rendered line and, per link run, "run text->url".
    private func shownInline(_ line: String) -> (text: String, links: [String]) {
        let attr = MarkdownRenderer(theme: theme).renderInline(line)
        var links: [String] = []
        for run in attr.runs {
            if let url = run.link { links.append("\(String(attr[run.range].characters))->\(url.absoluteString)") }
        }
        return (String(attr.characters), links)
    }

    /// The pair table that decides a picture passes over what the inline
    /// pass reads as one atom. It let a formula's `]` close the alt (and saw
    /// a comment inside a formula, and a `]` inside an angle autolink) where
    /// the pass did not, so a refused picture came out as "!" and a LINK to
    /// the picture's file. QuickMD's formula rule (constraint 23, quoted in
    /// `InlineMathSegmenter`): brackets inside a formula are LaTeX, so
    /// `![alt $]$](p.png)` is a picture as `[alt $]$](u)` is a link. GitHub
    /// finds math after its brackets and draws `![alt $]$](p.png)` and
    /// `[text $a]b$ more](u)` as text, and "![x $" for the comment line (the
    /// comment wins there) — the same deliberate deviation.
    func testAPicturesBracketsAreTheInlinePassesBrackets() {
        let formula = shownInline("![alt $]$](p.png)")
        XCTAssertEqual(formula.text, "[Image: alt $]$]")
        XCTAssertEqual(formula.links, ["[Image: alt $]$]->p.png"])
        let comment = shownInline("![x $<!--$](y.png) -->")
        XCTAssertEqual(comment.text, "[Image: x $<!--$] -->")
        XCTAssertEqual(comment.links, ["[Image: x $<!--$]->y.png"])
        // CommonMark and GitHub: an autolink outranks brackets, so this is
        // one picture (GitHub: alt "a http://x] b").
        let autolink = shownInline("![a <http://x]> b](u.png)")
        XCTAssertTrue(autolink.text.hasPrefix("[Image: a "), autolink.text)
        XCTAssertEqual(autolink.links.map { $0.components(separatedBy: "->").last }, ["u.png"])

        // The link side was already so; pinned with the pictures.
        let link = shownInline("[text $a]b$ more](https://example.com)")
        XCTAssertEqual(link.text, "text $a]b$ more")
        XCTAssertEqual(Set(link.links.map { $0.components(separatedBy: "->").last }), ["https://example.com"])
        let reference = parse("[a $]$ b][r]\n\n[r]: https://example.com")
        XCTAssertEqual(reference.count, 1)
        XCTAssertEqual(reference.first.map(plainText), "a $]$ b")
        XCTAssertEqual(Set(reference.first.map(links)?.values.map(\.absoluteString) ?? []), ["https://example.com"])
        // A footnote label runs to its first `]`, formula or not — as on
        // GitHub, where both lines are text.
        let footnote = parse("Text[^n $]$] x\n\n[^n $]$]: N")
        XCTAssertEqual(footnote.compactMap(plainText), ["Text[^n $]$] x", "[^n $]$]: N"])
        // Unchanged without a formula or an autolink.
        XCTAssertEqual(shownInline("![alt](p.png)").links, ["[Image: alt]->p.png"])
        XCTAssertEqual(shownInline("![a <b](p.png)").text, "[Image: a <b]")
    }

    /// The parser's image paragraphs read the line with the same formulas:
    /// a line of pictures whose alts hold `]` in a formula is a picture or
    /// a row of pictures, never "!" and a link.
    func testImageParagraphsPassOverFormulas() {
        guard case .image(let url, let alt, _, _)? = parse("![alt $]$](p.png)").first?.content else {
            return XCTFail("\(parse("![alt $]$](p.png)").map(\.content))")
        }
        XCTAssertEqual(url, "p.png")
        XCTAssertEqual(alt, "alt $]$")
        guard case .imageRow(let images)? = parse("![a $]$](p.png) ![b $]$](q.png)").first?.content else {
            return XCTFail("\(parse("![a $]$](p.png) ![b $]$](q.png)").map(\.content))")
        }
        XCTAssertEqual(images.map(\.alt), ["a $]$", "b $]$"])
        XCTAssertEqual(images.map(\.url), ["p.png", "q.png"])
        // `$[$` before a `](` is no formula (it would cut the link,
        // `InlineMathSegmenter`), so its `[` counts: no picture there.
        let cut = parse("![b $[$](q.png)").compactMap(plainText)
        XCTAssertEqual(cut.count, 1)
        XCTAssertFalse(cut.joined().contains("[Image"), "\(cut)")
    }

    /// The table walks the pass's formulas once: linear in the line.
    func testThePairTableWithFormulasIsLinear() {
        let renderer = MarkdownRenderer(theme: theme)
        let open = CostScaling.compare(small: 2_000, limit: 24) { n in
            let line = String(repeating: "![$]$ [$[$ ", count: n)
            return { _ = renderer.renderInline(line) }
        }
        XCTAssertLessThanOrEqual(open.ratio, 24, open.description)
        let closed = CostScaling.compare(small: 2_000, limit: 24) { n in
            let line = String(repeating: "![a $]$](p.png) [b $]$](u) ", count: n)
            return { _ = renderer.renderInline(line) }
        }
        XCTAssertLessThanOrEqual(closed.ratio, 24, closed.description)
        let parser = MarkdownBlockParser(theme: theme)
        let row = CostScaling.compare(small: 2_000, limit: 24) { n in
            let markdown = String(repeating: "![a $]$](p.png) ", count: n)
            return { _ = parser.parse(markdown) }
        }
        XCTAssertLessThanOrEqual(row.ratio, 24, row.description)
    }

    // MARK: - Heading ids, summary footnotes, container-line text in items

    /// GitHub (`mode=markdown`): `## A <!-- x -->`, `## A`, `## A <!-- y -->`,
    /// `## A  <!-- z --> B`, `## A B` → `a-`, `a`, `a--1`, `a---b`, `a-b`.
    func testDuplicateHeadingIdsWithComments() {
        let blocks = parse("## A <!-- x -->\n\n## A\n\n## A <!-- y -->\n\n## A  <!-- z --> B\n\n## A B")
        let renderer = MarkdownRenderer(theme: theme)
        XCTAssertEqual(HeadingAnchors.ids(for: HeadingAnchors.headings(of: blocks, renderer: renderer).map(\.text)),
                       ["a-", "a", "a--1", "a---b", "a-b"])
        XCTAssertEqual(ToCEntry.entries(of: blocks).prefix(3).map { $0.shownTitle(renderer: renderer) }, ["A", "A", "A"])
    }

    /// GitHub: `<summary><code>[^b]</code></summary>` then `Text[^a] and[^b]`
    /// numbers a 1 and b 2: the pre-pass counts what the summary DRAWS.
    func testASummaryCountsTheReferencesItDraws() {
        let blocks = parse("<details>\n<summary><code>[^b]</code></summary>\n</details>\n\nText[^a] and[^b]\n\n"
            + "[^a]: A\n[^b]: B")
        XCTAssertEqual(footnoteList(blocks), ["1. A", "2. B"])
        XCTAssertEqual(footnoteList(parse("<details>\n<summary>S[^b]</summary>\n</details>\n\nText[^a]\n\n"
            + "[^a]: A\n[^b]: B")), ["1. B", "2. A"])
    }

    /// `- a⏎⏎  <details> text⏎      more` → GitHub: "text more" inside the
    /// details in item a. The line's text opens a paragraph in the nesting
    /// too, so "more" goes on with it instead of becoming indented code.
    func testTextOnAContainerLineOpensAParagraphForTheNesting() {
        let blocks = parse("- a\n\n  <details> text\n      more")
        XCTAssertFalse(blocks.contains { if case .codeBlock = $0.content { return true } else { return false } })
        XCTAssertTrue(texts(blocks).contains("text more"), "\(texts(blocks))")
    }

    // MARK: - Behaviours the PR claims

    /// CRLF documents are normalized once (`MarkdownDocument
    /// .normalizeLineEndings`) and then read as LF.
    func testCRLFCommentsAndDetails() {
        let crlf = "a\r\n\r\n<!-- c\r\n-->\r\n\r\n<details>\r\n<summary>S</summary>\r\n\r\nbody\r\n</details>\r\n\r\nz <!-- x --> w\r\n"
        let blocks = parse(MarkdownDocument.normalizeLineEndings(crlf))
        XCTAssertEqual(blocks.compactMap(plainText), ["a", "S", "body", "z w"])
        XCTAssertEqual(blocks.map(container), [nil, nil, 0, nil])
    }

    /// GitHub: `<DETAILS OPEN>` and `<details class="x" open>` are open
    /// (`<details open="">`).
    func testOpenAttributeSpellings() {
        for markdown in ["<DETAILS OPEN>\n<summary>S</summary>\n\nbody\n</DETAILS>",
                         "<details class=\"x\" open>\n<summary>S</summary>\n</details>"] {
            let summary = opens(parse(markdown).first)
            XCTAssertEqual(summary?.id, 0, markdown)
            XCTAssertEqual(summary?.isOpenByDefault, true, markdown)
        }
    }

    /// The PR read a container tag after any spaces or tabs. Since 1.17
    /// a top-level tab (four columns) makes the line indented code,
    /// as on GitHub (`<pre><code>&lt;details&gt;`); up to three spaces it is
    /// the tag.
    func testTabsBeforeTheTag() {
        // A tab runs to column four: the line is top-level indented code
        // (1.17), not a container. GitHub: `<pre><code>&lt;details&gt;`
        // for the first, and both tag lines in the code for the second.
        for markdown in ["\t<details>\n<summary>S</summary>\n</details>",
                         "  \t<details>\n\t<summary>S</summary>\n</details>"] {
            let first = parse(markdown).first
            XCTAssertNil(first?.opensContainer, markdown)
            guard case .codeBlock(let code, _)? = first?.content else { return XCTFail("no code: \(markdown)") }
            XCTAssertTrue(code.hasPrefix("<details>"), code)
        }
        // Up to three spaces it is the tag (GitHub: `<details>`).
        XCTAssertNotNil(parse("   <details>\n<summary>S</summary>\n</details>").first?.opensContainer)
    }

    /// GitHub: `<detailsfoo>` is another element (no details; the
    /// `<summary>` under it is a stray one, "S" as text); `<details/>` is
    /// `<details>` (an HTML parser ignores `/>` on a non-void element).
    func testDetailsLookalikes() {
        let foo = parse("<detailsfoo>\n<summary>S</summary>\n\nbody\n</detailsfoo>")
        XCTAssertTrue(foo.allSatisfy { $0.opensContainer == nil && container($0) == nil })
        XCTAssertTrue(texts(foo).contains("S"))
        let selfClosing = parse("<details/>\n<summary>S</summary>\n\nbody\n</details>")
        XCTAssertEqual(opens(selfClosing.first)?.id, 0)
        XCTAssertEqual(opens(selfClosing.first)?.isOpenByDefault, false)
        XCTAssertEqual(selfClosing.map(container), [nil, 0])
    }
}
