import XCTest
import SwiftUI
import AppKit

/// List item markers (v1.17, `ListMarker`): ONE reader answers "is this
/// line an item, which kind, where does its marker end, where does its text
/// start, is it empty?" for every reader of a marker. On top of it, as
/// CommonMark and GitHub read them:
/// - an EMPTY item (`-`, `1.`, a marker followed by nothing) draws its
///   marker and counts in its list; it cannot interrupt a paragraph, opens
///   none, takes the next line indented to it as its text, and ends at a
///   blank line when nothing came yet;
/// - one or two dashes under paragraph text (`foo⏎-`, `foo⏎--`) make it a
///   Setext heading, as three always did;
/// - a marker at the start of an item's text (`- - x`, `1. - x`, `* *`) is
///   a list nested on that line, drawn as markers side by side.
///
/// Expected structures come from GitHub's renderer (`gh api markdown -f
/// mode=gfm`, 2026-11-26, generic sample text); the relevant HTML is quoted
/// at each case.
///
/// Negative controls (run on the base before the change, 2026-11-26):
/// the seven tests of empty items, dash headings and nested markers fail
/// there — empty items drew "-" / "1." as paragraph text, a tab after a
/// bullet was text, `foo⏎--` was the text "foo --", `- - x` drew "• - x".
/// `testKnownDeviationsOfEmptyItems` and `testListMarkersParseInLinearTime`
/// pass there (a kept behaviour, a cost that was linear before too); the
/// two reader tests need the reader and do not compile there.
///
/// Run on the code before the later fixes (2026-11-26): eight later
/// tests and the changed pins of
/// `testAMarkerAtTheStartOfAnItemsTextIsANestedList` fail there, and so
/// does the oracle (a tab after a marker was drawn raw). On the code
/// before the next fix: `testAnItemOwningManyParagraphsIsReadOnce`
/// (ratio 36), `testANumberedItemOutsideTheParagraphsItemIsTheNextItem`
/// and the Source Edit tint case of `testAnUnderlineIndentedFourColumnsIsText`
/// fail there; the quote lines of the numbered-item test fail before theirs.
final class ListMarkerTests: XCTestCase {

    private let theme = MarkdownTheme.cached(for: .light)

    private func parse(_ markdown: String) -> [MarkdownBlock] {
        MarkdownBlockParser(theme: theme).parse(markdown)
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

    /// The block list as text: a text block is its paragraphs, each without
    /// the white space around it, joined by " | "; a heading is `H<level>:`
    /// + title, a code block `C:` (`C>:` drawn at an item's text), a rule
    /// `HR`, any other block its kind.
    private func rows(_ markdown: String) throws -> [String] {
        try parse(markdown).map { block in
            switch block.content {
            case .text:
                return try paragraphs(block)
                    .map { $0.text.trimmingCharacters(in: .whitespaces) }
                    .map { $0 == String(repeating: "─", count: 32) ? "HR" : $0 }
                    .joined(separator: " | ")
            case .heading(let level, let title, _):
                return "H\(level):" + title
            case .codeBlock(let code, _):
                return (block.listIndent > 0 ? "C>:" : "C:") + code
            default:
                return String(block.id.split(separator: "-").first ?? "")
            }
        }
    }

    /// Every list item's first marker, in document order, as
    /// `ListContentTests.markers` reads them: the number of an ordered item,
    /// `•` for a bullet, `☐`/`☑` for a task.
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

    /// The text x (`headIndent`) of the first paragraph of the first block.
    private func firstTextX(_ markdown: String) throws -> CGFloat {
        try XCTUnwrap(paragraphs(try XCTUnwrap(parse(markdown).first)).first?.style?.headIndent)
    }

    private func width(_ s: String) -> CGFloat {
        (s as NSString).size(withAttributes: [.font: theme.fonts.appKit(size: 14)]).width
    }

    // MARK: - The marker reader

    /// The readers until 1.16, kept as the oracle: `classify`'s three
    /// patterns (the task pattern on the line, `- `/`* `/`+ ` and
    /// `^([0-9]{1,9})[.)][ \t]` on the trimmed line), the drawn text after
    /// the marker, the ordered number and delimiter, `canInterruptParagraph`
    /// and `ListNesting.contentColumn(ofItem:)` (now `ListMarker.contentColumn`)
    /// as they were written.
    private enum Pre117 {
        static let task = try! NSRegularExpression(pattern: #"^([ \t]*)[-*+][ \t]+\[([ xX])\][ \t]+(.*)$"#)
        static let header = try! NSRegularExpression(pattern: MarkdownTheme.headerPattern)
        static let ordered = #"^([0-9]{1,9})[.)][ \t]"#

        static func trimmed(_ line: String) -> String {
            line.trimmingCharacters(in: MarkdownRenderer.markerWhitespace)
        }
        static func isListItem(_ line: String) -> Bool {
            if MarkdownRenderer.isBlankLine(line) { return false }
            let t = trimmed(line)
            let range = NSRange(line.startIndex..., in: line)
            if header.firstMatch(in: line, range: range) != nil { return false }
            if MarkdownRenderer.isRuleRun(t) { return false }
            if task.firstMatch(in: line, range: range) != nil { return true }
            if ["- ", "* ", "+ "].contains(where: { t.hasPrefix($0) }) { return true }
            return t.range(of: ordered, options: .regularExpression) != nil
        }
        /// What `renderLine` drew after the marker, and whether it was a task.
        static func drawn(_ line: String) -> (text: String, task: Bool?)? {
            guard isListItem(line) else { return nil }
            let range = NSRange(line.startIndex..., in: line)
            if let m = task.firstMatch(in: line, range: range),
               let check = Range(m.range(at: 2), in: line), let content = Range(m.range(at: 3), in: line) {
                return (String(line[content]), line[check] != " ")
            }
            let t = trimmed(line)
            if ["- ", "* ", "+ "].contains(where: { t.hasPrefix($0) }) { return (String(t.dropFirst(2)), nil) }
            guard let m = t.range(of: ordered, options: .regularExpression) else { return nil }
            return (String(t[m.upperBound...]), nil)
        }
        static func number(_ line: String) -> (Int, Character)? {
            let t = trimmed(line)
            guard t.range(of: ordered, options: .regularExpression) != nil else { return nil }
            let digits = t.prefix(while: { $0.isASCII && $0.isNumber })
            return (Int(digits) ?? 1, t[digits.endIndex])
        }
        static func canInterruptParagraph(_ line: String) -> Bool {
            guard isListItem(line) else { return false }
            let t = trimmed(line)
            if let marker = t.range(of: #"^[0-9]{1,9}[.)]"#, options: .regularExpression) {
                guard Int(t[marker].dropLast()) == 1 else { return false }
                return !MarkdownRenderer.isBlankLine(t[marker.upperBound...])
            }
            return !MarkdownRenderer.isBlankLine(t.dropFirst(2))
        }
        static func contentColumn(ofItem line: String) -> Int {
            var column = 0
            var index = line.startIndex
            while index < line.endIndex, line[index] == " " || line[index] == "\t" {
                column += line[index] == "\t" ? 4 - column % 4 : 1
                index = line.index(after: index)
            }
            if index < line.endIndex, "-*+".contains(line[index]) {
                column += 1
                index = line.index(after: index)
            } else {
                while index < line.endIndex, line[index].isASCII, line[index].isNumber {
                    column += 1
                    index = line.index(after: index)
                }
                if index < line.endIndex { column += 1; index = line.index(after: index) }
            }
            let markerEnd = column
            while index < line.endIndex, line[index] == " " || line[index] == "\t" {
                column += line[index] == "\t" ? 4 - column % 4 : 1
                index = line.index(after: index)
            }
            let spaces = column - markerEnd
            if index == line.endIndex || spaces > 4 { return markerEnd + 1 }
            return column
        }
    }

    /// `text` (what the pre-1.17 readers drew after the marker of `line`) as
    /// 1.17 draws it, the two changes made since: one to four columns of
    /// white space after the marker are the marker's ONE space, so the text
    /// starts at its first character (the content starts at the old reader's
    /// content column); five or more are the content's own indentation, its
    /// tabs drawn as the spaces they stand for
    /// (`testOneToFourColumnsAfterAMarkerDrawAsOneSpace`).
    private static func drawnSince117(_ text: String, in line: String) -> String {
        let white = text.prefix(while: { $0 == " " || $0 == "\t" })
        guard !white.isEmpty, white.count < text.count else { return leadingTabsExpanded(text, in: line) }
        var column = 0
        for character in line.prefix(line.count - text.count + white.count) {
            column += character == "\t" ? 4 - column % 4 : 1
        }
        return column == Pre117.contentColumn(ofItem: line) ? String(text.dropFirst(white.count))
                                                             : leadingTabsExpanded(text, in: line)
    }

    /// `text` with the tabs in its leading white space as the spaces they
    /// stand for (columns counted from the line's start).
    private static func leadingTabsExpanded(_ text: String, in line: String) -> String {
        let white = text.prefix(while: { $0 == " " || $0 == "\t" })
        guard white.contains("\t") else { return text }
        var column = 0
        for character in line.prefix(line.count - text.count) { column += character == "\t" ? 4 - column % 4 : 1 }
        var spaces = 0
        for character in white { spaces += character == "\t" ? 4 - (column + spaces) % 4 : 1 }
        return String(repeating: " ", count: spaces) + text.dropFirst(white.count)
    }

    /// What the reader reads as an item that the pre-1.17 readers did not:
    /// a lone marker (an empty item) and a bullet followed by a tab
    /// (`-⇥x`: GitHub `<ul><li>x</li></ul>`, `-⇥` an empty item).
    private func isNewItem(_ line: String) -> Bool {
        let t = Pre117.trimmed(line)
        guard !MarkdownRenderer.isThematicBreak(line) else { return false }
        return t.range(of: #"^([-*+]|[0-9]{1,9}[.)])$"#, options: .regularExpression) != nil
            || t.range(of: #"^[-*+]\t"#, options: .regularExpression) != nil
    }

    /// The one reader answers as the pre-1.17 readers did for EVERY string
    /// of up to five characters over `-` `*` `1` `0` `.` `)` space tab `[`
    /// `]` `x` (177 155 strings) and a list of longer ones — except for what
    /// it reads as an item on purpose (`isNewItem`): whether a line is an
    /// item, the text it draws (as `renderLine` sees it: soft-break joined,
    /// trailing white space gone), the number and delimiter, whether it may
    /// interrupt a paragraph, and its content column.
    func testTheMarkerReaderAnswersAsThePre117ReadersDid() {
        let alphabet: [Character] = ["-", "*", "1", "0", ".", ")", " ", "\t", "[", "]", "x"]
        var strings = [""]
        var level = [""]
        for _ in 1...5 {
            level = level.flatMap { prefix in alphabet.map { prefix + String($0) } }
            strings += level
        }
        strings += ["+ x", "007. a", "1234567890. a", "999999999. a", "# x", "#\tx", "\u{00A0}- a", "1.\u{00A0}a",
                    "١. a", "- [X] y", "-\t[x]\tz", "  * [ ]  two  ", "  10) ten", "-  - x", "- [ ]a", "\t\t1. a"]
        var checked = 0, newItems = 0
        for s in strings {
            let line = String(s.reversed().drop(while: { $0 == " " || $0 == "\t" }).reversed())
            let new = isNewItem(s)
            if new { newItems += 1 }
            XCTAssertEqual(MarkdownRenderer.isListItem(s), Pre117.isListItem(s) || new, s.debugDescription)
            XCTAssertEqual(MarkdownRenderer.canInterruptParagraph(s),
                           Pre117.canInterruptParagraph(s) || (new && !(ListMarker.read(s)?.isEmpty ?? true)),
                           s.debugDescription)
            // A line ListNesting reads as an item: the same content column.
            if Pre117.isListItem(s) {
                XCTAssertEqual(ListMarker.read(s)?.contentColumn, Pre117.contentColumn(ofItem: s), s.debugDescription)
            }
            // A line `renderLine` drew as an item (soft-break joined, so
            // without trailing white space): the same text, task and number.
            guard Pre117.isListItem(line), let marker = MarkdownRenderer.listMarker(line) else { continue }
            checked += 1
            let drawn = MarkdownRenderer.drawnItem(line, markers: [marker])
            let old = Pre117.drawn(line)
            XCTAssertEqual(drawn.text, old.map { Self.drawnSince117($0.text, in: line) }, s.debugDescription)
            XCTAssertEqual(drawn.task, old?.task, s.debugDescription)
            if case .ordered(let number, let delimiter) = marker.kind {
                XCTAssertEqual(number, Pre117.number(line)?.0, s.debugDescription)
                XCTAssertEqual(delimiter, Pre117.number(line)?.1, s.debugDescription)
            } else {
                XCTAssertNil(Pre117.number(line), s.debugDescription)
            }
        }
        XCTAssertEqual(strings.count, 177_172)
        XCTAssertGreaterThan(checked, 4_000)
        XCTAssertGreaterThan(newItems, 1_000)
    }

    /// A marker is followed by a space, a tab or the end of the line; the
    /// white space around it is spaces and tabs only, the digits ASCII and
    /// at most nine (GitHub: `<p>-x</p>`, `<p>1234567890. a</p>`,
    /// `<p>١. a</p>`, `<p> - a</p>` after a no-break space).
    func testWhatIsAMarker() throws {
        for line in ["-", "- ", "-\t", "*", "+", "1.", "1)", "999999999.", "  - a", "\t1. a", "-\tx"] {
            XCTAssertNotNil(ListMarker.read(line), line.debugDescription)
        }
        for line in ["-x", "1.x", "1234567890. a", "١. a", "\u{00A0}- a", "1.\u{00A0}a", "a. b", ".", ""] {
            XCTAssertNil(ListMarker.read(line), line.debugDescription)
        }
        let empty = try XCTUnwrap(ListMarker.read("  1.  "))
        XCTAssertTrue(empty.isEmpty)
        XCTAssertEqual(empty.column, 2)
        XCTAssertEqual(empty.contentColumn, 5)     // marker end + 1 (CommonMark)
        XCTAssertEqual(empty.kind, .ordered(number: 1, delimiter: "."))
        let item = try XCTUnwrap(ListMarker.read("007) seven"))
        XCTAssertEqual(item.kind, .ordered(number: 7, delimiter: ")"))
        XCTAssertFalse(item.isEmpty)
        XCTAssertEqual(item.contentColumn, 5)
        // A rule is no item, before any marker reading.
        XCTAssertNil(MarkdownRenderer.listMarker("- - -"))
        XCTAssertNil(MarkdownRenderer.listMarker(" * * * "))
    }

    // MARK: - Empty items

    /// An empty item draws its marker, alone on its line, and counts in its
    /// list; its text column is its list's.
    func testAnEmptyItemDrawsItsMarkerAndCounts() throws {
        // <ol><li></li><li>b</li></ol>
        XCTAssertEqual(try rows("1. \n1. b"), ["1. | 2. b"])
        XCTAssertEqual(try markers("1. \n1. b"), "1 2")
        // <ul><li></li><li>b</li></ul>, also for `-` alone, `+` and `1)`
        XCTAssertEqual(try rows("- \n- b"), ["• | • b"])
        XCTAssertEqual(try rows("-\n- b"), ["• | • b"])
        XCTAssertEqual(try rows("+ \n+ b"), ["• | • b"])
        XCTAssertEqual(try rows("1) \n1) b"), ["1. | 2. b"])
        // <ol><li></li><li></li><li></li></ol>
        XCTAssertEqual(try markers("1. \n2. \n3. "), "1 2 3")
        // <ol><li></li><li>b</li></ol>
        XCTAssertEqual(try markers("1.\n2. b"), "1 2")
        // <ul><li>a</li><li></li><li>c</li></ul> and <ol>…</ol>: one list, one row
        XCTAssertEqual(try rows("- a\n-\n- c"), ["• a | • | • c"])
        XCTAssertEqual(try rows("1. a\n2.\n3. c"), ["1. a | 2. | 3. c"])
        // A loose list: <ul><li><p>a</p></li><li></li><li><p>c</p></li></ul>
        XCTAssertEqual(try rows("- a\n\n-\n\n- c"), ["• a", "•", "• c"])
        // <ol><li></li><li><p>b</p></li></ol> and <ol><li><p>a</p></li><li></li><li><p>c</p></li></ol>
        XCTAssertEqual(try markers("1.\n\n2. b"), "1 2")
        XCTAssertEqual(try markers("1. a\n2.\n\n3. c"), "1 2 3")
        // The drawn characters are the marker alone, and the empty item
        // hangs under its list's widest marker like the others.
        let paragraphs = try paragraphs(try XCTUnwrap(parse("1.\n1. b").first))
        XCTAssertEqual(paragraphs.map(\.text), ["1. ", "2. b"])
        XCTAssertEqual(paragraphs[0].style?.headIndent, paragraphs[1].style?.headIndent)
        // `- [ ]` alone is no task: <ul><li>[ ]</li><li>b</li></ul>
        XCTAssertEqual(try rows("- [ ]\n- b"), ["• [ ] | • b"])
        // A tab after a bullet: <ul><li>x</li></ul>, <ul><li></li></ul>
        XCTAssertEqual(try rows("-\tx"), ["• x"])
        XCTAssertEqual(try rows("-\t"), ["•"])
        XCTAssertEqual(try rows("1.\tx"), ["1. x"])
    }

    /// The line after an empty item, indented to its content column, is the
    /// item's text, drawn on the marker's line.
    func testTheNextLineIndentedToAnEmptyItemIsItsText() throws {
        // <ul><li>b</li></ul>
        XCTAssertEqual(try rows("- \n  b"), ["• b"])
        XCTAssertEqual(try rows("-\n  b"), ["• b"])
        XCTAssertEqual(try rows("-  \n  b"), ["• b"], "trailing spaces on a marker are no hard break")
        // <ol><li>b</li></ol>
        XCTAssertEqual(try rows("1.\n   b"), ["1. b"])
        XCTAssertEqual(try rows("1)\n   b"), ["1. b"])
        // <ul><li>a</li><li>b</li><li>c</li></ul>
        XCTAssertEqual(try rows("- a\n- \n  b\n- c"), ["• a | • b | • c"])
        // <ol><li><p>a</p></li><li><p>b</p></li></ol>
        XCTAssertEqual(try rows("1. a\n\n2.\n   b"), ["1. a", "2. b"])
        // <ul><li>b<br>c</li></ul>: a lazy line goes on with that text
        XCTAssertEqual(try rows("-\n  b\nc"), ["• b c"])
        // A task: <ul class="contains-task-list"><li class="task-list-item"><input …> x</li></ul>
        XCTAssertEqual(try rows("-\n  [ ] x"), ["☐ x"])
        // A block as the item's first content is the item's:
        // <ul><li><pre><code>code</code></pre></li></ul>
        XCTAssertEqual(try rows("-\n      code"), ["•", "C>:code"])
        // <ol><li><img></li><li>b</li></ol>: the list goes on past it
        XCTAssertEqual(try markers("1.\n   ![a](x.png)\n2. b"), "1 2")
    }

    /// An empty item opens no paragraph: a line short of its content column
    /// is not the item's, and a blank line ends an item with nothing in it
    /// (CommonMark: "a list item can begin with at most one blank line").
    func testAnEmptyItemOpensNoParagraph() throws {
        // <ul><li></li></ul><p>b</p>
        XCTAssertEqual(try rows("- \nb"), ["•", "b"])
        // <ol><li></li></ol><p>b</p>
        XCTAssertEqual(try rows("1.\n  b"), ["1.", "b"])
        // <ol><li></li></ol><p>b<br>2. c</p>: `2. c` cannot interrupt `b`
        XCTAssertEqual(try rows("1.\nb\n2. c"), ["1.", "b 2. c"])
        // <ol><li></li></ol><p>b</p>, <ul><li></li></ul><p>b</p>
        XCTAssertEqual(try rows("1. \n\n   b"), ["1.", "b"])
        XCTAssertEqual(try rows("-\n\n  b"), ["•", "b"])
        // <ul><li>a</li><li></li></ul><p>c</p>
        XCTAssertEqual(try rows("- a\n- \n\n  c"), ["• a | •", "c"])
        // …and that paragraph is no item's: no item column.
        for markdown in ["1. \n\n   b", "-\n\n  b", "- a\n- \n\n  c", "- \nb"] {
            let last = try XCTUnwrap(parse(markdown).last)
            XCTAssertNil(try paragraphs(last).first?.style, markdown.debugDescription)
        }
        // <ol><li></li></ol><p>b<br>2. x</p>
        XCTAssertEqual(try rows("1. \n\n   b\n2. x"), ["1.", "b 2. x"])
        // A link definition may follow: no paragraph is open.
        // <ul><li></li></ul><p><a href="http://e.com">x</a></p>, the same for
        // `- a⏎-⏎[x]: …` and `-⏎  [x]: …`.
        for markdown in ["-\n[x]: http://e.com\n\n[x]", "- a\n-\n[x]: http://e.com\n\n[x]",
                         "-\n  [x]: http://e.com\n\n[x]"] {
            guard case .text(let last) = try XCTUnwrap(parse(markdown).last).content else {
                XCTFail(markdown.debugDescription); continue
            }
            XCTAssertEqual(String(last.characters).trimmingCharacters(in: .whitespacesAndNewlines), "x",
                           markdown.debugDescription)
            XCTAssertNotNil(last.runs.first(where: { $0.link != nil }), markdown.debugDescription)
        }
        // A line without `>` after a quote's empty item is not the quote's:
        // <blockquote><ul><li></li></ul></blockquote><p>b</p>
        XCTAssertEqual(try rows("> -\nb"), ["blockquote", "b"])
        // Inside the quote the empty item is a line of its own, not "• b"
        // (a list line in a quote is drawn as outside since 1.17):
        // <blockquote><ul><li></li></ul><p>b</p></blockquote>
        guard case .blockquote(let quote, _) = try XCTUnwrap(parse("> - \n> b").first).content else {
            return XCTFail("quote")
        }
        XCTAssertEqual(String(MarkdownRenderer(theme: theme).renderQuotedBody(quote).characters), "• \nb",
                       "the empty item's bullet as outside a quote (\"• \")")
        // Against the document, an empty item ends a quote and a footnote:
        // <blockquote><p>a</p></blockquote><ol><li></li></ol>
        XCTAssertEqual(try rows("> a\n1."), ["blockquote", "1."])
        XCTAssertEqual(try rows("> a\n-"), ["blockquote", "•"])
        XCTAssertFalse(MarkdownBlockParser.startsNoBlock("1."))
        XCTAssertFalse(MarkdownBlockParser.startsNoBlock("-"))
        // <ol><li></li></ol><p>x<sup>1</sup></p>… the note is "a"
        let footnote = try rows("[^1]: a\n1.\n\nx[^1]")
        XCTAssertEqual(footnote.first, "1.")
        XCTAssertTrue(footnote.last?.hasSuffix("1. a" + FootnoteLinks.backLinkText) == true, "\(footnote)")   // v1.17
    }

    /// An empty item cannot interrupt a paragraph: under plain text it is
    /// that text, under an item's text only when it reaches the item's
    /// content column; short of it, it is the next item.
    func testAnEmptyItemCannotInterruptAParagraph() throws {
        // <p>para<br>1.<br>more</p> (soft breaks)
        XCTAssertEqual(try rows("para\n1. \nmore"), ["para 1. more"])
        // <ul><li>a<br>1.</li></ul>, <ol><li>a<br>2.</li></ol>
        XCTAssertEqual(try rows("- a\n  1."), ["• a 1."])
        XCTAssertEqual(try rows("1. a\n   2."), ["1. a 2."])
        // <ul><li>a</li><li></li></ul>: short of the content column
        XCTAssertEqual(try rows("- a\n -"), ["• a | •"])
        XCTAssertEqual(try rows("- a  \n-"), ["• a | •"])
        // <p>para<br>1.</p>: after a hard break it is text on its own line,
        // the paragraph's next one
        let afterBreak = try XCTUnwrap(parse("para  \n1.").first)
        DrawnLines.assertBreaks(DrawnLines.of(afterBreak), ["para", "1."])
        XCTAssertNil(try paragraphs(afterBreak).last?.style, "text, no list item")
        XCTAssertEqual(MarkdownRenderer.asParagraphText("  -"), "  \\-")
        XCTAssertEqual(MarkdownRenderer.asParagraphText("12) x"), "12\\) x")
        XCTAssertEqual(MarkdownRenderer.asParagraphText("text"), "text")
        XCTAssertFalse(MarkdownRenderer.canInterruptParagraph("1."))
        XCTAssertFalse(MarkdownRenderer.canInterruptParagraph("- "))
    }

    /// An empty item can interrupt no paragraph it is INSIDE: under an
    /// item's later paragraph, a marker short of that item's content column
    /// is outside it and the next item (it was the paragraph's
    /// text, "para 1.").
    func testAnEmptyItemOutsideTheParagraphsItemIsTheNextItem() throws {
        // <ul><li><p>a</p><p>para</p></li></ul><ol><li></li></ol>
        XCTAssertEqual(try rows("- a\n\n  para\n1."), ["• a", "para", "1."])
        XCTAssertEqual(try markers("- a\n\n  para\n1."), "• 1")
        // <ol><li><p>a</p><p>b</p></li><li></li><li><p>c</p></li></ol>
        XCTAssertEqual(try markers("1. a\n\n   b\n2.\n3. c"), "1 2 3")
        // After a lazy line too: <ul><li><p>a</p><p>b<br>c</p></li></ul><ol><li></li></ol>
        XCTAssertEqual(try rows("- a\n\n  b\nc\n1."), ["• a", "b c", "1."])
        // Inside the item's column it is the paragraph's text:
        // <ul><li><p>a</p><p>b<br>1.</p></li></ul>
        XCTAssertEqual(try rows("- a\n\n  b\n  1."), ["• a", "b 1."])
        // At the top level a paragraph takes it, as before: <p>text<br>1.</p>
        XCTAssertEqual(try rows("text\n1."), ["text 1."])
    }

    /// The same for an item numbered other than 1: it may not
    /// interrupt a paragraph it is inside, but at the margin under an
    /// item's later paragraph it is outside that item, so it is the next
    /// item — of the same list, which counts on, or of a new one, which
    /// starts at its own number (`orderedMarkers`). 1.16 drew "b 2. x".
    func testANumberedItemOutsideTheParagraphsItemIsTheNextItem() throws {
        // <ol><li><p>a</p><p>b</p></li><li><p>x</p></li></ol>
        XCTAssertEqual(try rows("1. a\n\n   b\n2. x"), ["1. a", "b", "2. x"])
        XCTAssertEqual(try markers("1. a\n\n   b\n2. x"), "1 2")
        // After a lazy line too: <ol><li><p>a</p><p>b<br>c</p></li><li><p>x</p></li></ol>
        XCTAssertEqual(try rows("1. a\n\n   b\nc\n2. x"), ["1. a", "b c", "2. x"])
        // <ul><li><p>a</p><p>b</p></li></ul><ol start="2"><li>x</li></ol>
        XCTAssertEqual(try rows("- a\n\n  b\n2. x"), ["• a", "b", "2. x"])
        XCTAssertEqual(try markers("- a\n\n  b\n2. x"), "• 2")
        // <ul>…</ul><ol><li>x</li></ol>
        XCTAssertEqual(try rows("- a\n\n  b\n1. x"), ["• a", "b", "1. x"])
        // A bullet always could: <ul><li><p>a</p><p>b</p></li><li><p>c</p></li></ul>
        XCTAssertEqual(try rows("- a\n\n  b\n- c"), ["• a", "b", "• c"])
        // Inside a quote, whose body is drawn as its lines, the same lines
        // (the quote's joining reads the items of its own body; a
        // paragraph's leading spaces are no text since 1.17, `paragraphStart`):
        // <blockquote><ul><li><p>a</p><p>b</p></li><li><p>c</p></li></ul></blockquote>
        XCTAssertEqual(try quoteLines("> - a\n>\n>   b\n> - c\nlazy"), ["- a", "", "b", "- c lazy"])
        // <blockquote><ol><li><p>a</p><p>b</p></li><li><p>x</p></li></ol></blockquote>
        XCTAssertEqual(try quoteLines("> 1. a\n>\n>    b\n> 2. x"), ["1. a", "", "b", "2. x"])
        // <blockquote><ul>…</ul><ol start="2"><li>x</li></ol></blockquote>
        XCTAssertEqual(try quoteLines("> - a\n>\n>   b\n> 2. x"), ["- a", "", "b", "2. x"])
        // An empty item too (once fixed only outside quotes):
        // <blockquote><ul>…</ul><ol><li></li></ol></blockquote>
        XCTAssertEqual(try quoteLines("> - a\n>\n>   b\n> 1."), ["- a", "", "b", "1."])
        // <blockquote><ol><li><p>a</p><p>b<br>2. x</p></li></ol></blockquote>
        XCTAssertEqual(try quoteLines("> 1. a\n>\n>    b\n>    2. x"), ["1. a", "", "b 2. x"])
        // <blockquote><p>para<br>2. x</p></blockquote>
        XCTAssertEqual(try quoteLines("> para\n> 2. x"), ["para 2. x"])
        // Inside the item's column it is the paragraph's text:
        // <ol><li><p>a</p><p>b<br>2. x</p></li></ol>
        XCTAssertEqual(try rows("1. a\n\n   b\n   2. x"), ["1. a", "b 2. x"])
        // At the top level too, as in 1.16: <p>para<br>2. x</p>
        XCTAssertEqual(try rows("para\n2. x"), ["para 2. x"])
        // The definitions pre-pass reads `2. x` as an item as well: the lines
        // after it are its text (<li><p>x<br>--<br>[x]: …</p></li>, `[x]`
        // undefined).
        XCTAssertFalse(try lastBlockDefinesX("1. a\n\n   b\n2. x\n--\n[x]: http://e.com\n\n[x]"))
        XCTAssertEqual(try rows("1. a\n\n   b\n2. x\n--\n[x]: http://e.com\n\n[x]").prefix(3),
                       ["1. a", "b", "2. x -- [x]: http://e.com"])
    }

    /// The lines a document's only quote shows (`quotedBodyLines`; a blank
    /// line as "").
    private func quoteLines(_ markdown: String) throws -> [String] {
        let quotes = parse(markdown).compactMap { block -> String? in
            if case .blockquote(let content, _) = block.content { return content }
            return nil
        }
        let content = try XCTUnwrap(quotes.first, "no quote in \(markdown)")
        XCTAssertEqual(quotes.count, 1, markdown)
        return MarkdownRenderer.quotedBodyLines(content, definitions: .none).map { line in
            if case .text(let text) = line { return text }
            return ""
        }
    }

    /// One to four columns of white space after a marker are the marker's
    /// ONE space: the text is drawn right after it, as when one space was
    /// written (GitHub: `-   a` is `<li>a</li>`; until 1.17 QuickMD drew
    /// the extra spaces, the text up to three spaces right of its list's).
    /// Bullets, ordered markers, tasks (before and after the box) and tabs
    /// alike, in a quote too. What belongs to the item is unchanged (the
    /// content column counts those columns): a later paragraph at it is the
    /// item's and now stands under the first line's text. Five or more
    /// columns are the content's own indentation (indented code; GitHub
    /// `-⇥⇥x` is an item holding the code "  x"): drawn as before, a tab as
    /// the spaces it stands for, never a raw tab.
    func testOneToFourColumnsAfterAMarkerDrawAsOneSpace() throws {
        let cases: [(written: [String], as: String)] = [
            (["-  a", "-   a", "-    a", "*   a", "+  a", "-\ta", "- \ta", "-  \ta"], "- a"),
            (["1.  a", "1.   a", "1.\ta", "1. \ta"], "1. a"),
            (["1)    a", "1)\ta"], "1) a"),
            (["10.  a", "10.\ta"], "10. a"),
            (["-   [ ] task", "- [ ]   task", "-\t[ ]\ttask"], "- [ ] task"),
            (["-  [x] done", "- [x]    done"], "- [x] done"),
            (["  -   nested", "  -\tnested"], "  - nested"),
        ]
        /// A quote's body as drawn.
        func quoted(_ markdown: String) throws -> String {
            guard case .blockquote(let quote, _) = try XCTUnwrap(parse(markdown).first).content else {
                XCTFail("a quote: \(markdown.debugDescription)")
                return ""
            }
            return String(MarkdownRenderer(theme: theme).renderQuotedBody(quote).characters)
        }
        // In a quote a tab counts from the SOURCE line (`expandingQuoteTabs`):
        // after `> - ` a tab spans four columns, so `> -␣⇥a` and `> -␣␣⇥a`
        // have five after the marker — the content's own indentation, as
        // `> -␣␣␣␣␣a` (CommonMark; until the tab was counted from the body's
        // margin they read as one space).
        let fiveInAQuote: Set = ["- \ta", "-  \ta"]
        for (written, oneSpace) in cases {
            for markdown in written {
                XCTAssertEqual(try rows("Intro\n\n" + markdown), try rows("Intro\n\n" + oneSpace), markdown.debugDescription)
                XCTAssertEqual(try firstTextX(markdown), try firstTextX(oneSpace), markdown.debugDescription)
                XCTAssertEqual(try quoted("> " + markdown),
                               try quoted("> " + (fiveInAQuote.contains(markdown) ? "-     a" : oneSpace)),
                               markdown.debugDescription)
            }
        }
        // The content column is unchanged: `b` at it is the item's paragraph
        // (`<li><p>a</p><p>b</p></li>`) and stands under `a`; short of it, it
        // is not (`<ul><li>a</li></ul><p>b</p>`).
        XCTAssertEqual(ListMarker.read("-   a")?.contentColumn, 4)
        let owned = parse("-   a\n\n    b"), outside = parse("-   a\n\n  b")
        XCTAssertEqual(try rows("-   a\n\n    b"), ["• a", "b"])
        XCTAssertEqual(try rows("-   a\n\n  b"), ["• a", "b"])
        XCTAssertNotNil(try paragraphs(owned[1]).first?.style, "the item's paragraph")
        XCTAssertNil(try paragraphs(outside[1]).first?.style, "not the item's")
        let measured = BlockHeightMeasurer.measure(blocks: owned, theme: theme, fontScale: 1, contentWidth: 640, math: nil)
        XCTAssertEqual(try xOf("a", paragraph: 0, in: XCTUnwrap(measured.converted[owned[0].id])),
                       try xOf("b", paragraph: 0, in: XCTUnwrap(measured.converted[owned[1].id])), accuracy: 0.5,
                       "the item's later paragraph stands under its text")
        // Five or more columns: as before.
        for (markdown, drawn) in [("-\t\tx", "•     x"), ("1.\t\tx", "1.     x"), ("-     x", "•     x")] {
            let text = try rows(markdown).joined()
            XCTAssertFalse(text.contains("\t"), markdown.debugDescription)
            XCTAssertEqual(text, drawn, markdown.debugDescription)
        }
    }

    /// Known deviations kept (QuickMD's line model): an empty item followed
    /// by an item line indented to it stays two lines, the second one
    /// level deeper (GitHub nests it INSIDE the empty item,
    /// `<ul><li><ul><li>x</li></ul></li></ul>`).
    func testKnownDeviationsOfEmptyItems() throws {
        XCTAssertEqual(try rows("-\n  - x"), ["• | • x"])
    }

    // MARK: - Setext headings with one or two dashes

    /// `foo⏎-` and `foo⏎--` are headings, as `foo⏎---` always was.
    func testOneOrTwoDashesUnderTextMakeAHeading() throws {
        // <h2>text</h2> for each
        for markdown in ["text\n-", "text\n--", "text\n- ", "text\n---", "text\n -"] {
            XCTAssertEqual(try rows(markdown), ["H2:text"], markdown.debugDescription)
        }
        // <h2>para</h2><p>more</p>
        XCTAssertEqual(try rows("para\n- \nmore"), ["H2:para", "more"])
        // <h2>foo</h2><ul><li>b</li></ul>
        XCTAssertEqual(try rows("foo\n-\n- b"), ["H2:foo", "• b"])
        // <p>text</p><hr>: a spaced rule is no underline
        XCTAssertEqual(try rows("text\n- - -"), ["text", "HR"])
        // Under an item's text at the margin: <ul><li>a</li><li></li></ul>
        // and <ul><li>a<br>--</li></ul> (a lazy line)
        XCTAssertEqual(try rows("- a\n-"), ["• a | •"])
        XCTAssertEqual(try rows("- a\n--"), ["• a --"])
        // <h2>para</h2><p><a href="http://e.com">x</a></p>: the heading
        // ends the paragraph, so the definition defines.
        let defined = try rows("para\n-\n[x]: http://e.com\n\n[x]")
        XCTAssertEqual(defined, ["H2:para", "x"])
        // Under an item's text the underline is lazy text, and so is the
        // definition after it: <ul><li>a<br>--<br>[x]: <a …>http://e.com</a></li></ul><p>[x]</p>
        // (the same for `===`, which the pre-pass read as a heading's end
        // until 1.16).
        for underline in ["--", "==="] {
            let lazy = try rows("- a\n\(underline)\n[x]: http://e.com\n\n[x]")
            XCTAssertEqual(lazy, ["• a \(underline) [x]: http://e.com", "[x]"], underline)
        }
        // In a quote: <blockquote><h2>a</h2></blockquote><p>b</p> — the
        // underline ends the quote's paragraph, `b` is not lazily the quote's.
        XCTAssertEqual(try rows("> a\n> -\nb"), ["blockquote", "b"])
        // Source Edit tints both lines as the heading.
        let text = "foo\n--\nbody" as NSString
        let spans = SourceTint.spans(for: parse(text as String), lineStarts: SourceEditSupport.lineStarts(in: text),
                                     in: text)
        XCTAssertEqual(spans.map { text.substring(with: $0.range) }, ["foo\n--"])
        XCTAssertEqual(spans.map(\.kind), [.heading])
    }

    /// The text of a link definition after `markdown`'s last block: "x" and
    /// a link when `[x]` was defined, "[x]" when it was not.
    private func lastBlockDefinesX(_ markdown: String) throws -> Bool {
        guard case .text(let last) = try XCTUnwrap(parse(markdown).last).content else { return false }
        return String(last.characters).trimmingCharacters(in: .whitespacesAndNewlines) == "x"
            && last.runs.contains(where: { $0.link != nil })
    }

    /// An underline counts only inside the item the paragraph is in: under
    /// an item's later paragraph, a line at the margin is outside it — `-`
    /// is the next item, `--` and `===` lazy text, `---` a rule (earlier,
    /// each made the paragraph a heading at the margin).
    func testAnUnderlineCountsOnlyInsideTheParagraphsItem() throws {
        // <ul><li><p>a</p><p>b</p></li><li></li><li><p>c</p></li></ul>
        XCTAssertEqual(try rows("- a\n\n  b\n-\n- c"), ["• a", "b", "• | • c"])
        // <ul><li><p>a</p><p>b<br>--</p></li></ul>, the same for ===
        XCTAssertEqual(try rows("- a\n\n  b\n--"), ["• a", "b --"])
        XCTAssertEqual(try rows("- a\n\n  b\n==="), ["• a", "b ==="])
        // <ol><li><p>a</p><p>b</p></li></ol><ul><li></li></ul>
        XCTAssertEqual(try rows("1. a\n\n   b\n-"), ["1. a", "b", "•"])
        // <ul><li><p>a</p><p>b</p></li></ul><hr>
        XCTAssertEqual(try rows("- a\n\n  b\n---"), ["• a", "b", "HR"])
        // The paragraph stays the item's (drawn at its text).
        let blocks = parse("- a\n\n  b\n--")
        XCTAssertEqual(try paragraphs(blocks[1]).first?.style?.headIndent,
                       try paragraphs(blocks[0]).first?.style?.headIndent)
        // The definitions pre-pass reads it so too:
        // <ul>…<li></li></ul><p><a href="http://e.com">x</a></p> and
        // <ul><li><p>a</p><p>b<br>--<br>[x]: …</p></li></ul><p>[x]</p>
        XCTAssertTrue(try lastBlockDefinesX("- a\n\n  b\n-\n[x]: http://e.com\n\n[x]"))
        XCTAssertFalse(try lastBlockDefinesX("- a\n\n  b\n--\n[x]: http://e.com\n\n[x]"))
    }

    /// Inside an item's OWN paragraph only a bullet or an item numbered 1
    /// may start a nested list (CommonMark: it would interrupt the
    /// paragraph; markdown-it-py `<li>a 2. b</li>`): `1. a⏎   2. b` is the
    /// item "a 2. b", as `a⏎2. b` is a paragraph and an item's later
    /// paragraph already read it; earlier a nested
    /// item "2. b". Left of the item's text it is the next item; a bullet
    /// and `1.` still nest; an empty item stays text.
    func testAnItemsOwnParagraphIsInterruptedOnlyByABulletOrOne() throws {
        XCTAssertEqual(try rows("1. a\n   2. b"), ["1. a 2. b"])
        XCTAssertEqual(try rows("- a\n  2. b"), ["• a 2. b"])
        XCTAssertEqual(try rows("- a\n    2. b"), ["• a 2. b"])
        XCTAssertEqual(try rows("- a\n  2) b"), ["• a 2) b"])
        XCTAssertEqual(try rows("1. a\n   2. b\n   3. c"), ["1. a 2. b 3. c"])
        XCTAssertEqual(try rows("1. a\n\n   b\n   2. c"), ["1. a", "b 2. c"])
        XCTAssertEqual(try rows("- a\n  1."), ["• a 1."])
        XCTAssertEqual(try rows("1. a\n2. b"), ["1. a | 2. b"])
        XCTAssertEqual(try rows("- a\n  - b"), ["• a | • b"])
        XCTAssertEqual(try rows("1. a\n   1. b"), ["1. a | 1. b"])
        // The number after it counts on: the text is no item.
        XCTAssertEqual(try rows("1. a\n   2. b\n2. c"), ["1. a 2. b | 2. c"])
        // What owns the lines after it is item 1 (`ListNesting`): four
        // columns past its text is its code (markdown-it-py `<pre><code>x`
        // inside the `<li>`), never a paragraph of a nested item.
        XCTAssertEqual(try rows("1. a\n   2. b\n\n       x"), ["1. a 2. b", "C>:x"])
    }

    /// A link definition that is an item's FIRST content — on
    /// the marker line, its destination there or on the next line — is
    /// defined, in both passes, and not drawn: the item stays, empty, or
    /// with the text its paragraph goes on with (markdown-it-py
    /// `<li></li>`, `<li>more text</li>`, `<li>===</li>`; GitHub). Earlier
    /// it was the item's text and `[x]` stayed unresolved. An item
    /// with a definition may interrupt a paragraph as any item with text
    /// (`a⏎- [x]: u` is no heading), one that may not stays the paragraph's
    /// text; a footnote's definition there and a line with more after its
    /// destination are the item's text as before.
    func testALinkDefinitionOnTheMarkerLineIsDefinedAndNotDrawn() throws {
        let cases: [(String, [String])] = [
            ("1. [x]: http://u\n\n[x]", ["1.", "x"]),
            ("- [x]: http://u\n\n[x]", ["•", "x"]),
            ("- [x]: <http://u> \"t\"\n\n[x]", ["•", "x"]),
            ("1. [x]:\n   http://u\n   2. b\n\n[x]", ["1. | 2. b", "x"]),
            ("- [x]:\nhttp://u\n\n[x]", ["•", "x"]),
            ("- a\n- [x]: http://u\n- b\n\n[x]", ["• a | • | • b", "x"]),
            ("1. a\n2. [x]: http://u\n3. c\n\n[x]", ["1. a | 2. | 3. c", "x"]),
            ("a\n- [x]: http://u\n\n[x]", ["a", "•", "x"]),
            ("1. [x]: http://u\n   more text\n\n[x]", ["1. more text", "x"]),
            ("1. [x]: http://u\n   ===\n\n[x]", ["1. ===", "x"]),
            ("- - [x]: http://u\n\n[x]", ["• •", "x"]),
            // A hard break ends the definition, not a line of the item's
            // text: no break is drawn. Two spaces after the
            // destination or the title, on the marker line or the next…
            ("- [x]: http://u  \n  more\n\n[x]", ["• more", "x"]),
            ("- [x]: http://u \"t\"  \n  more\n\n[x]", ["• more", "x"]),
            ("1. [x]: http://u  \n   more\n\n[x]", ["1. more", "x"]),
            ("1. [x]:\n   http://u  \n   more\n\n[x]", ["1. more", "x"]),
            ("- a\n  - [x]: http://u  \n    more\n\n[x]", ["• a | • more", "x"]),
            ("- [x]: http://u  \n- b\n\n[x]", ["• | • b", "x"]),
            // …and a backslash, which is the destination's (else the
            // definition was drawn, "• x: http://u⏎more", while x was defined).
            ("- [x]: http://u\\\n  more\n\n[x]", ["• more", "x"]),
            ("1. [x]: http://u\\\n   more\n\n[x]", ["1. more", "x"]),
            ("1. [x]:\n   http://u\\\n   more\n\n[x]", ["1. more", "x"]),
            ("- a\n  - [x]: http://u\\\n    more\n\n[x]", ["• a | • more", "x"]),
            // A break of the next line's own (`<br>`) stays, as before.
            ("- [x]: http://u\n<br>\nmore\n\n[x]", ["• \u{2028}more", "x"]),
            ("- [x]: http://u\n  <br>\n  more\n\n[x]", ["• \u{2028}more", "x"]),
            // Both: the definition's own break goes, the `<br>` line's stays
            // (markdown-it-py `<li><br>more</li>`; else two breaks, with
            // the backslash the definition drawn while x was defined) — two
            // spaces and a backslash, plain, nested, unindented, ordered…
            ("- [x]: http://u  \n  <br>\n  more\n\n[x]", ["• \u{2028}more", "x"]),
            ("- [x]: http://u\\\n  <br>\n  more\n\n[x]", ["• \u{2028}more", "x"]),
            ("- a\n  - [x]: http://u  \n    <br>\n    more\n\n[x]", ["• a | • \u{2028}more", "x"]),
            ("- a\n  - [x]: http://u\\\n    <br>\n    more\n\n[x]", ["• a | • \u{2028}more", "x"]),
            ("- [x]: http://u  \n<br>\nmore\n\n[x]", ["• \u{2028}more", "x"]),
            ("- [x]: http://u\\\n<br>\nmore\n\n[x]", ["• \u{2028}more", "x"]),
            ("1. [x]: http://u  \n   <br>\n   more\n\n[x]", ["1. \u{2028}more", "x"]),
            ("1. [x]:\n   http://u  \n   <br>\n   more\n\n[x]", ["1. \u{2028}more", "x"]),
            // …and each `<br>` of the line's own is a break (`<br><br>`, two lines).
            ("- [x]: http://u  \n  <br><br>\n  more\n\n[x]", ["• \u{2028}\u{2028}more", "x"]),
            ("- [x]: http://u\\\n  <br>\n  <br>\n  more\n\n[x]", ["• \u{2028}\u{2028}more", "x"]),
            ("- [x]: http://u  \n  <br> more\n\n[x]", ["• \u{2028}more", "x"]),
            // …and two spaces after a literal backslash (an odd run of them):
            // the space the fold keeps between that backslash and its `<br>`
            // goes with the definition too ("• ⏎⏎more").
            ("- [x]: http://u\\  \n  <br>\n  more\n\n[x]", ["• \u{2028}more", "x"]),
            ("- [x]: http://u\\  \n  <br><br>\n  more\n\n[x]", ["• \u{2028}\u{2028}more", "x"]),
            ("- [x]: http://u\\  \n  <br>\n  <br>\n  more\n\n[x]", ["• \u{2028}\u{2028}more", "x"]),
            ("1. [x]: http://u\\  \n   <br>\n   more\n\n[x]", ["1. \u{2028}more", "x"]),
            ("- [x]: http://u\\\\\\  \n  <br>\n  more\n\n[x]", ["• \u{2028}more", "x"]),
            ("- [x]: http://u\\  \n  more\n\n[x]", ["• more", "x"]),
            // Inside an HTML block that runs on (`<div>` to the blank line)
            // the definition is the block's text in both passes, as its plain
            // twin's: drawn, x undefined (markdown-it-py and GitHub
            // keep both raw). After a blank line it is taken again.
            ("<div>\n- [x]: http://u\n</div>\n\n[x]", ["• [x]: http://u", "[x]"]),
            ("<div>\n[x]: http://u\n</div>\n\n[x]", ["[x]: http://u", "[x]"]),
            ("<div>\n\n- [x]: http://u\n\n</div>\n\n[x]", ["•", "x"]),
            // Not a definition, or not an item: the text, as before.
            ("1. [x]: http://u more\n\n[x]", ["1. [x]: http://u more", "[x]"]),
            ("a\n2. [x]: http://u\n\n[x]", ["a 2. [x]: http://u", "[x]"]),
            ("1.     [x]: http://u\n\n[x]", ["1.     [x]: http://u", "[x]"]),
            ("1. [^n]: note\n   2. b", ["1. [^n]: note | 2. b"]),
        ]
        for (markdown, expected) in cases {
            XCTAssertEqual(try rows(markdown), expected, markdown.debugDescription)
            // Both nestings read the same lines and own each alike.
            let trace = MarkdownBlockParser.tracingNesting { _ = parse(markdown) }
            XCTAssertEqual(trace.loop.count, trace.prePass.count, markdown.debugDescription)
            XCTAssertNil(trace.loop.keys.sorted().first { line in
                trace.prePass[line].map { $0 != trace.loop[line] } ?? true
            }, markdown.debugDescription)
        }
        // The link goes where the definition points.
        let blocks = parse("- [x]: http://u\n\n[x]")
        guard case .text(let text) = blocks.last?.content else { return XCTFail("\(blocks.map(\.content))") }
        XCTAssertEqual(text.runs.compactMap(\.link).first?.absoluteString, "http://u")
    }

    /// That rule holds only where a paragraph is open under the item line:
    /// an item holding a quote, a rule, indented code, a link or footnote
    /// definition or a comment holds a block that ends on its line
    /// (`MarkdownBlockParser.itemTextEndsBlock`, asked by the join, the list
    /// nesting in both passes and a quote's reading), so `2. b` under it is
    /// a nested list from 2 (markdown-it-py; GitHub; the release) — QuickMD
    /// draws that block as the item's text; a link's definition since 1.17
    /// as nothing (it is defined: `markerLinkDefinition`), the item empty. With the rule above alone
    /// every such item joined `2. b` into its text ("1. > q 2. b"). A task's
    /// text, a picture, a formula and an HTML tag go on into the next line
    /// (markdown-it-py's `<li>` holds "… 2. b"): joined, as since the rule.
    func testAnItemHoldingABlockNestsTheItemsUnderIt() throws {
        let nested: [(String, [String])] = [
            ("1. > q\n   2. b", ["1. > q | 2. b"]),
            ("- > q\n  2. b", ["• > q | 2. b"]),
            ("1. ***\n   2. b", ["1. *** | 2. b"]),
            ("1. ---\n   2. b", ["1. --- | 2. b"]),
            ("- ***\n  2. b", ["• *** | 2. b"]),
            ("1.     code\n   2. b", ["1.     code | 2. b"]),
            ("1. [x]: http://u\n   2. b", ["1. | 2. b"]),
            ("1. [^n]: note\n   2. b", ["1. [^n]: note | 2. b"]),
            ("1. <!-- c -->\n   2. b", ["1. | 2. b"]),
            ("1. > q\n   more\n   2. b", ["1. > q more | 2. b"]),
            // An HTML block of kinds 1 and 3-5 closed on its line
            // (joined with the rule alone), a closer of another kind-1
            // tag included (CommonMark), and a link definition whose
            // destination is on the next line, lazy or not (markdown-it-py).
            ("1. <pre>x</pre>\n   2. b", ["1. <pre>x</pre> | 2. b"]),
            ("1. <script>x</script>\n   2. b", ["1. <script>x</script> | 2. b"]),
            ("1. <pre>x</style> y\n   2. b", ["1. <pre>x</style> y | 2. b"]),
            ("1. <?php x ?>\n   2. b", ["1. <?php x ?> | 2. b"]),
            ("1. <!DOCTYPE html>\n   2. b", ["1. <!DOCTYPE html> | 2. b"]),
            ("1. <![CDATA[x]]>\n   2. b", ["1. <![CDATA[x]]> | 2. b"]),
            ("1. [x]:\n   http://u\n   2. b", ["1. | 2. b"]),
            ("1. [x]:\nhttp://u\n   2. b", ["1. | 2. b"]),
            ("1. [x]:\n   http://u \"t\"\n   2. b", ["1. | 2. b"]),
        ]
        for (markdown, expected) in nested {
            XCTAssertEqual(try rows(markdown), expected, markdown.debugDescription)
        }
        // Left open, or no such block, the text goes on (markdown-it-py's
        // `<li>` holds "… 2. b"): `[x]:` with no destination under it, one
        // with more than a title after it, a tag that only begins like one.
        let joined: [(String, [String])] = [
            ("1. <pre>\n   2. b", ["1. <pre> 2. b"]),
            ("1. <?php x\n   2. b", ["1. <?php x 2. b"]),
            ("1. <![CDATA[x\n   2. b", ["1. <![CDATA[x 2. b"]),
            ("1. <prex>x</pre>\n   2. b", ["1. <prex>x</pre> 2. b"]),
            ("1. [x]:\n   2. b", ["1. [x]: 2. b"]),
            ("1. [x]:\n   http://u t\n   2. b", ["1. [x]: http://u t 2. b"]),
            // A blank label defines nothing: its text is the
            // paragraph (markdown-it-py `<li>[ ]: http://u 2. b</li>`).
            ("1. [ ]:\n   http://u\n   2. b", ["1. [ ]: http://u 2. b"]),
            ("1. [ ]: http://u\n   2. b", ["1. [ ]: http://u 2. b"]),
            ("- [  ]:\n  http://u\n  2. b", ["• [  ]: http://u 2. b"]),
            // `<!` opens an HTML block only before an upper-case letter
            // (cmark-gfm; CommonMark 0.30 takes any letter).
            ("1. <!x>\n   2. b", ["1. <!x> 2. b"]),
            ("1. <!doctype html>\n   2. b", ["1. <!doctype html> 2. b"]),
        ]
        for (markdown, expected) in joined {
            XCTAssertEqual(try rows(markdown), expected, markdown.debugDescription)
        }
        // The nested list counts from 2 and its item is item 1's child.
        let blocks = parse("1. > q\n   2. b\n   3. c")
        XCTAssertEqual(try rows("1. > q\n   2. b\n   3. c"), ["1. > q | 2. b | 3. c"])
        XCTAssertEqual(blocks.count, 1)
        // A paragraph's text still takes it, and so does text that goes on.
        XCTAssertEqual(try rows("- [ ] t\n  2. b"), ["☐ t 2. b"])
        XCTAssertEqual(try rows("1. ![x](y.png)\n   2. b"), ["1. [Image: x] 2. b"])
        XCTAssertEqual(try rows("1. <img src=\"x.png\">\n   2. b"), ["1. <img src=\"x.png\"> 2. b"])
        XCTAssertEqual(try rows("1. <details>\n   2. b"), ["1. <details> 2. b"])
        XCTAssertEqual(try rows("1. $$\n   x\n   $$\n   2. b"), ["1. $$ x $$ 2. b"])
        XCTAssertEqual(try rows("1. a\n   - b\n     2. c"), ["1. a | • b 2. c"])
        XCTAssertEqual(try rows("1. a\n   - > q\n     2. c"), ["1. a | • > q | 2. c"])
        // In a quote's body, read by the quote (`QuoteTip.readsAsItem`) and
        // drawn by the join alike.
        let quote = try XCTUnwrap(parse("> 1. > q\n>    2. b").compactMap { block -> String? in
            if case .blockquote(let body, _) = block.content { return body }
            return nil
        }.first)
        let drawn = String(MarkdownRenderer(theme: theme).renderQuotedBody(quote).characters)
        XCTAssertEqual(drawn.components(separatedBy: "\n").map { $0.trimmingCharacters(in: .whitespaces) },
                       ["1. > q", "2. b"])
        for (markdown, first) in [("> 1. <pre>x</pre>\n>    2. b", "1. <pre>x</pre>"),
                                  ("> 1. [x]:\n>    http://u\n>    2. b", "1. [x]: http://u")] {
            let body = try XCTUnwrap(parse(markdown).compactMap { block -> String? in
                if case .blockquote(let body, _) = block.content { return body }
                return nil
            }.first)
            let lines = String(MarkdownRenderer(theme: theme).renderQuotedBody(body).characters)
                .components(separatedBy: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
            XCTAssertEqual(lines, [first, "2. b"], markdown.debugDescription)
        }
        XCTAssertEqual(String(MarkdownRenderer(theme: theme).renderQuotedBody("1. a\n   2. b").characters)
                        .trimmingCharacters(in: .whitespaces), "1. a 2. b")
        // What owns the lines after it is the nested item (markdown-it-py
        // `<li><p>b</p><p>x</p></li>`), in the list nesting of both passes and
        // in a quote, where a tab after `2.` places its text: x is item 2's
        // paragraph at its text, never item 1's code.
        XCTAssertEqual(try rows("1. > q\n   2. b\n\n       x"), ["1. > q | 2. b", "x"])
        XCTAssertEqual(try rows("1. <pre>x</pre>\n   2. b\n\n       x"), ["1. <pre>x</pre> | 2. b", "x"])
        XCTAssertEqual(try rows("1. [x]:\n   http://u\n   2. b\n\n       x"), ["1. | 2. b", "x"])
        for markdown in ["> 1. > q\n>    2.\tb\n>\n>        x", "> 1. > q\n>    2. b\n>\n>        x"] {
            let body = try XCTUnwrap(parse(markdown).compactMap { block -> String? in
                if case .blockquote(let body, _) = block.content { return body }
                return nil
            }.first)
            let lines = String(MarkdownRenderer(theme: theme).renderQuotedBody(body).characters)
                .components(separatedBy: "\n")
            XCTAssertEqual(lines.first, "1. > q", markdown.debugDescription)
            XCTAssertEqual(lines.last, "        x", markdown.debugDescription)
        }
    }

    /// A line with a rule's shape (`***`, `---`, `___`, `- - -`) indented
    /// four or more columns past the column its container's content starts
    /// at is no rule (CommonMark: a thematic break is indented three columns
    /// at most): under paragraph text it goes on with the paragraph
    /// (`<p>c<br>***<br>d</p>` as one paragraph, `c *** d`), without one it
    /// is indented code as before. The container is the margin, an item's
    /// content column, a quote's body — and lazily after a quote's text
    /// the margin. Up to three columns past it the line is a rule, as before
    /// (`- a⏎    ***` is the item's rule: two columns past its content).
    /// Until 1.17 every such line was a rule (`c⏎    ***⏎d`: c, a rule, d).
    func testALineFourColumnsPastItsContainerIsNoRule() throws {
        /// A quote's body as drawn.
        func quoted(_ markdown: String) throws -> String {
            let quotes = parse(markdown).compactMap { block -> String? in
                if case .blockquote(let quote, _) = block.content { return quote }
                if case .alert(_, let alert) = block.content { return alert }
                return nil
            }
            XCTAssertEqual(quotes.count, 1, markdown.debugDescription)
            return String(MarkdownRenderer(theme: theme).renderQuotedBody(try XCTUnwrap(quotes.first)).characters)
        }
        // At the margin.
        XCTAssertEqual(try rows("c\n    ***\nd"), ["c *** d"])
        XCTAssertEqual(try rows("c\n    - - -\nd"), ["c - - - d"])
        XCTAssertEqual(try rows("c\n    ___"), ["c ___"])
        XCTAssertEqual(try rows("c\n\t***"), ["c ***"])
        XCTAssertEqual(try rows("c\n      * * *  "), ["c * * *"])
        XCTAssertEqual(try rows("c\n   ***\nd"), ["c", "HR", "d"])
        XCTAssertEqual(try rows("c\n\n    ***"), ["c", "C:***"])
        // In an item: from its content column.
        XCTAssertEqual(try rows("- a\n      ***"), ["• a ***"])
        XCTAssertEqual(try rows("- a\n\n  b\n      ***\n  c"), ["• a", "b *** c"])
        XCTAssertEqual(try rows("- a\n\n  b\n      ---"), ["• a", "b ---"])
        XCTAssertEqual(try rows("- a\n    ***"), try rows("- a\n  ***"), "two columns past the content: a rule")
        XCTAssertEqual(try rows("1. a\n\n    ***"), try rows("1. a\n\n   ***"), "one column past the content: a rule")
        // In a quote: from its body (a quote draws a rule line as the dash
        // rule since 1.17, on a line of its own); a lazy line from the margin.
        XCTAssertEqual(try quoted("> c\n>     ***\n> d"), "c *** d")
        XCTAssertEqual(try quoted("> [!NOTE]\n> c\n>     ---"), "c ---")
        XCTAssertEqual(try quoted("> c\n    ***"), "c ***")
        XCTAssertEqual(try quoted("> - a\n>       ***"), "• a ***")
        XCTAssertEqual(try quoted("> c\n>    ***"), "c\n" + String(repeating: "─", count: 32), "three columns: a line of its own, as before")
        XCTAssertEqual(try quoted("> - a\n>     ***"), "• a\n    " + String(repeating: "─", count: 32),
                       "two columns past the item's content: as before")
        XCTAssertEqual(try quoted("> c\n>\n>     ***"), "c\n \n***",
                       "no paragraph above: indented code, as at the margin (1.17; the quote's text until then)")
        // …and a rule line the body's item reaches stays that item's line,
        // drawn at its text (`ListNesting.read`), as two columns closer.
        func indents(_ markdown: String) throws -> [CGFloat] {
            guard case .blockquote(let quote, _) = try XCTUnwrap(parse(markdown).first).content else { return [] }
            let body = try NSAttributedString(MarkdownRenderer(theme: theme).renderQuotedBody(quote), including: \.appKit)
            var result: [CGFloat] = []
            (body.string as NSString).enumerateSubstrings(in: NSRange(location: 0, length: body.length),
                                                          options: .byParagraphs) { _, range, _, _ in
                let style = range.length > 0
                    ? body.attribute(.paragraphStyle, at: range.location, effectiveRange: nil) as? NSParagraphStyle : nil
                result.append(style?.firstLineHeadIndent ?? 0)
            }
            return result
        }
        XCTAssertEqual(try indents("> - a\n>     ***"), try indents("> - a\n>   ***"))
        XCTAssertGreaterThan(try indents("> - a\n>     ***").last ?? 0, 0, "at the item's text")
        // In a footnote: from the note's content (`<p>note<br>***<br>more</p>`).
        let note = try XCTUnwrap(textOf(try XCTUnwrap(parse("Text[^1]\n\n[^1]: note\n        ***\n        more").last)))
        XCTAssertTrue(String(note.characters).contains("1. note *** more"), String(note.characters))
        // A paragraph starting with a picture goes on past it too.
        XCTAssertFalse(try rows("![a](https://example.com/a.png)\n    ***").contains("HR"))
        // The definitions pre-pass reads it so too: a link definition cannot
        // interrupt the paragraph it goes on (`<p>c<br>***<br>[x]: …</p><p>[x]</p>`).
        XCTAssertFalse(try lastBlockDefinesX("c\n    ***\n[x]: http://e.com\n\n[x]"))
        XCTAssertTrue(try lastBlockDefinesX("c\n   ***\n[x]: http://e.com\n\n[x]"))
    }

    /// A fence (``` or ~~~) indented four or more columns past the column
    /// its container's content starts at opens no code block (CommonMark: a
    /// fence is indented three columns at most): under paragraph text it is
    /// the paragraph's text — `c⏎␣␣␣␣```⏎d` is one paragraph (GitHub
    /// `<p>c\n```\nd</p>`), and two such lines are a code span over the
    /// text between, as on GitHub — and without paragraph text it is
    /// indented code showing its backticks. The container is the
    /// margin, an item's content column, a quote's or an alert's body (an
    /// item of the body: its text), a footnote's content, and lazily after
    /// a quote's text the margin. Up to three columns past it the fence
    /// opens a code block, as before. Until 1.17 any indent opened one:
    /// `c⏎␣␣␣␣```⏎d` drew "c" and a code block holding "d".
    func testAFenceFourColumnsPastItsContainerOpensNoCode() throws {
        /// A quote's body as drawn.
        func quoted(_ markdown: String) throws -> String {
            let quotes = parse(markdown).compactMap { block -> String? in
                if case .blockquote(let quote, _) = block.content { return quote }
                if case .alert(_, let alert) = block.content { return alert }
                return nil
            }
            XCTAssertEqual(quotes.count, 1, markdown.debugDescription)
            return String(MarkdownRenderer(theme: theme).renderQuotedBody(try XCTUnwrap(quotes.first)).characters)
        }
        // At the margin.
        XCTAssertEqual(try rows("c\n    ```\nd"), ["c ``` d"])
        XCTAssertEqual(try rows("c\n    ~~~\nd"), ["c ~~~ d"])
        XCTAssertEqual(try rows("c\n\t```swift\nd"), ["c ```swift d"])
        XCTAssertEqual(try rows("Text\n    ```\n    code\n    ```"), ["Text code"])
        XCTAssertEqual(try rows("c\n    ```\n# Title"), ["c ```", "H1:Title"])
        XCTAssertEqual(try rows("c\n   ```\nx\n   ```"), ["c", "C:x"], "three columns: a fence")
        XCTAssertEqual(try rows("    ```\n    x\n    ```"), ["C:```\nx\n```"], "no paragraph: indented code")
        XCTAssertEqual(try rows("c\n\n    ```"), ["c", "C:```"])
        // In an item: from its content column.
        XCTAssertEqual(try rows("- a\n      ```\n  b"), ["• a ``` b"])
        XCTAssertEqual(try rows("- a\n\n  b\n      ```\n  c"), ["• a", "b ``` c"])
        XCTAssertEqual(try rows("1. a\n\n    ```\n    x\n    ```"), ["1. a", "C>:x"], "one column past it: a fence")
        // In a quote: from its body, an item of it from its text; a lazy
        // line from the margin.
        XCTAssertEqual(try quoted("> c\n>     ```\n> d"), "c ``` d")
        XCTAssertEqual(try quoted("> [!NOTE]\n> c\n>     ~~~\n> d"), "c ~~~ d")
        XCTAssertEqual(try quoted("> c\n    ```"), "c ```")
        XCTAssertEqual(try quoted("> c\n>     ```\n>\n>\n> d"), "c ```\n \nd", "no fence keeps the blank lines")
        // A fence one column past the quoted item's text: as before, the
        // quote's code box (1.17), which stands at the item's text — its
        // line "x", no indent characters.
        XCTAssertEqual(try quoted("> 1. a\n>\n>     ```\n>     x\n>     ```"), "1. a\n \nx",
                       "a fence one column past the quoted item's text: as before")
        // …its code stays code: a list line in it is no item, its blank
        // lines are not one (the body's fence, read from the item's text).
        XCTAssertTrue(try quoted("> 1. a\n>\n>     ```\n>     - b\n>     ```").contains("- b"))
        XCTAssertTrue(try quoted("> 1. a\n>\n>     ```\n>     x\n>\n>\n>     y\n>     ```").contains("x\n\n\ny"))
        // In a footnote: from the note's content.
        let note = try XCTUnwrap(textOf(try XCTUnwrap(parse("Text[^1]\n\n[^1]: note\n        ```\n        more").last)))
        XCTAssertTrue(String(note.characters).contains("1. note ``` more"), String(note.characters))
        // The definitions pre-pass reads it so too: no code block runs on to
        // hide a definition below it (`<p>c<br>```</p>`, then `[x]` defined).
        XCTAssertTrue(try lastBlockDefinesX("c\n    ```\n\n[x]: http://e.com\n\n[x]"))
        XCTAssertTrue(try lastBlockDefinesX("> c\n>     ```\n>\n> [x]: http://e.com\n\n[x]"))
        XCTAssertFalse(try lastBlockDefinesX("c\n   ```\n\n[x]: http://e.com\n\n[x]"), "three columns: code to the end")
    }

    /// A quote's body as drawn (one quote or alert in `markdown`).
    private func quotedBody(_ markdown: String) throws -> String {
        let quotes = parse(markdown).compactMap { block -> String? in
            if case .blockquote(let quote, _) = block.content { return quote }
            if case .alert(_, let alert) = block.content { return alert }
            return nil
        }
        XCTAssertEqual(quotes.count, 1, markdown.debugDescription)
        return String(MarkdownRenderer(theme: theme).renderQuotedBody(try XCTUnwrap(quotes.first)).characters)
    }

    /// A tab among a quote line's markers stands for the spaces it reaches
    /// on the source line, and a tab right after a `>` pays that marker's
    /// optional space with one of them (CommonMark): `>⇥***` is `>␣␣␣***`,
    /// two columns into the body — a rule line, where the tab read from the
    /// body's margin made four and the line text (`> a⏎>⇥***` was
    /// joined into "a ***" and `> - a⏎>⇥␣␣***` into the item's text; release
    /// and GitHub draw a rule). So in a nested quote, after an indented `>`,
    /// with a second tab, for a fence and for an item: each line as its
    /// spaces, and the definitions pre-pass reads the fence so too.
    func testATabAfterAQuoteMarkerIsTheSpacesItStandsFor() throws {
        for (tabbed, spaced) in [("> a\n>\t***", "> a\n>   ***"),
                                 ("> - a\n>\t  ***", "> - a\n>     ***"),
                                 ("> > a\n> >\t***", "> > a\n> > ***"),
                                 ("  > a\n  >\t***", "  > a\n  > ***"),
                                 ("> a\n>\t\t***", "> a\n>       ***"),
                                 (">\t```\n>\tx = 1\n>\t```", ">   ```\n>   x = 1\n>   ```"),
                                 ("> - a\n>\t  ```\n>\t  x = 1\n>\t  ```", "> - a\n>     ```\n>     x = 1\n>     ```"),
                                 (">\t- a\n>\t  ***", ">   - a\n>     ***")] {
            XCTAssertEqual(try quotedBody(tabbed), try quotedBody(spaced), tabbed.debugDescription)
        }
        // (A quote draws a rule line as the dash rule since 1.17.)
        XCTAssertEqual(try quotedBody("> a\n>\t***"), "a\n" + String(repeating: "─", count: 32), "the rule's line of its own")
        XCTAssertEqual(try quotedBody("> - a\n>\t  ***"), "• a\n    " + String(repeating: "─", count: 32), "the item's rule line")
        XCTAssertFalse(try lastBlockDefinesX(">\t```\n> [x]: http://e.com\n>\t```\n\n[x]"), "in the quote's code")
        XCTAssertFalse(try lastBlockDefinesX(">   ```\n> [x]: http://e.com\n>   ```\n\n[x]"))
        // After the closed fence a definition starts the quote's paragraph.
        XCTAssertTrue(try lastBlockDefinesX(">\t```\n>\tx\n>\t```\n> [x]: http://e.com\n\n[x]"), "after the code")
        XCTAssertTrue(try lastBlockDefinesX(">   ```\n>   x\n>   ```\n> [x]: http://e.com\n\n[x]"))
    }

    /// A quote's code keeps its own tabs: only the tab a `>` takes its
    /// optional space from stands for spaces (the columns it has left), as
    /// CommonMark reads it; every other tab of a code line is the code's
    /// (`> ⇥cc main.c` in a quoted Makefile was kept as "␣␣cc main.c",
    /// and the recipe no longer worked; GitHub keeps the tab) — in the quote's
    /// text, as the copy button would copy it. `>␣␣⇥z` in code is "␣⇥z". A
    /// tab inside quoted text, or in an item's continuation, stays too; the
    /// indent tests still read a tab where it stands
    /// (`testATabAfterAQuoteMarkerIsTheSpacesItStandsFor`).
    func testAQuotesCodeKeepsItsOwnTabs() throws {
        func content(_ markdown: String) throws -> [String] {
            guard case .blockquote(let quote, _)? = parse(markdown).first?.content else {
                XCTFail("a quote: \(markdown.debugDescription)")
                return []
            }
            return quote.components(separatedBy: "\n")
        }
        let makefile = "> ```make\n> all:\n> \tcc main.c\n> ```"
        let lines = try content(makefile)
        XCTAssertEqual(lines, ["```make", "all:", "\tcc main.c", "```"])
        // The code between the fences, as the copy button copies a block's code.
        let code = lines.dropFirst().dropLast().joined(separator: "\n")
        XCTAssertEqual(CopiedCode.text(for: code, language: "make").text, "all:\n\tcc main.c")
        XCTAssertTrue(try content("> ```\n>  \tz\n> ```").contains(" \tz"))
        XCTAssertTrue(try content("> ```\n>\t\tz\n> ```").contains("  \tz"), "after the spaces a `>` takes")
        XCTAssertTrue(try content("> a\tb\n> c").contains("a\tb"))
        XCTAssertTrue(try content("> - c\n>   d\te").contains("  d\te"))
    }

    /// A lazy line (no `>`, or fewer than its quote's) goes on with the
    /// quote's paragraph whatever it looks like, and its columns count from
    /// where it stands, never from the quote's item: `> - a⏎␣␣␣␣***` is the
    /// item's text "a ***" (GitHub `<li>a\n***</li>`; earlier the body read
    /// the line under its item, two columns past its text, and drew a rule
    /// there). The same under fewer markers (`>␣␣␣␣***` four columns into
    /// the outer quote: text, CommonMark). A rule line WITH its markers
    /// stays the item's rule line.
    func testALazyRuleLineAfterAQuotedItemIsText() throws {
        XCTAssertEqual(try quotedBody("> - a\n    ***"), "• a ***")
        XCTAssertEqual(try quotedBody("> - a\n      ***"), "• a ***")
        XCTAssertEqual(try quotedBody("> - a\n    - - -"), "• a - - -")
        XCTAssertEqual(try quotedBody("> > - a\n>     ***"), "• a ***")
        XCTAssertEqual(try quotedBody("> c\n    ***"), "c ***")
        XCTAssertEqual(try quotedBody("> - a\n>     ***"), "• a\n    " + String(repeating: "─", count: 32),
                       "with its marker: the item's rule line (the dash rule since 1.17)")
    }

    /// The definitions pre-pass reads a lazy line of a quote's paragraph as
    /// the quote branch does: the paragraph goes on, so a definition right
    /// after it is that paragraph's text, never taken (`> -
    /// a⏎␣␣␣␣***⏎> [r]: …` drew "a ***" and the definition line, but the
    /// pre-pass read the lazy line as indented code that ended the quote and
    /// took `[r]:`; GitHub: "a *** [r]: https://example.com", `[y][r]` as
    /// written). The same after a lazy fence line and a lazy line of text;
    /// a definition after the quote is still one.
    func testThePrePassReadsALazyQuoteLineAsTheQuoteBranchDoes() throws {
        for lazy in ["    ***", "    ```", "    b"] {
            let markdown = "> - a\n\(lazy)\n> [x]: http://e.com\n\n[x]"
            XCTAssertTrue(try quotedBody(markdown).hasSuffix("[x]: http://e.com"), lazy)
            XCTAssertFalse(try lastBlockDefinesX(markdown), lazy)
        }
        XCTAssertTrue(try lastBlockDefinesX("> - a\n    ```\n> c\n\n[x]: http://e.com\n\n[x]"))
        // The lazy fence's shape is the item's text (GitHub "a ```"), never
        // a fence the body opens under the item, nor one its item's end
        // ends (`lazyQuoteLine`).
        XCTAssertEqual(try quotedBody("> - a\n    ```\n> b"), "• a ``` b")
        XCTAssertEqual(try quotedBody("> - a\n    ~~~~ js\n>   b"), "• a ~~~~ js b")
    }

    /// What the quote's indent checks cost (the body's items read
    /// in more passes made a 200 000-line quote parse in 2.75 s, not
    /// 1.70 s): a quote's items are read (`ListNesting.read`) only where an
    /// indent needs them — a group's readers from its first line that may
    /// be an item, the body's only for a fence or a rule shape four or more
    /// columns in — and then once per reader: the quote branch, the
    /// definitions pre-pass, the body. Counted against the same lines
    /// outside a quote (the pre-pass reads every line of a document once),
    /// never timed (constraint 28).
    func testAQuoteReadsItsItemsOnlyWhereAnIndentNeedsThem() {
        func reads(_ lines: [String]) -> Int {
            let before = ListNesting.linesReadForTesting
            _ = parse(lines.joined(separator: "\n"))
            return ListNesting.linesReadForTesting - before
        }
        /// What quoting `lines` adds.
        func quoteReads(_ lines: [String]) -> Int {
            reads(lines.map { "> " + $0 }) - reads(lines)
        }
        let count = 300
        let plain = (0..<count).map { "line \($0) of a long quote" }
        let items = (0..<count).map { "- item \($0)" }
        let ruled = (0..<count).map { [0: "- item \($0)", 1: "  text \($0)"][$0 % 3] ?? "    ***" }
        XCTAssertEqual(quoteReads(plain), 0, "no line may be an item")
        XCTAssertLessThanOrEqual(quoteReads(items), 2 * count, "the group's two readers")
        XCTAssertLessThanOrEqual(quoteReads(ruled), 3 * count, "and the body's one")
    }

    /// An underline indented four or more columns past the paragraph's
    /// content is its text (`<p>foo<br>--</p>`; an early 1.17 build made it a
    /// heading, as 1.16 did with `===`), three or more dashes too
    /// (`<p>foo<br>---</p>`: such a line is no rule either,
    /// `testALineFourColumnsPastItsContainerIsNoRule`; 1.16 drew a heading).
    /// Up to three columns it underlines (`<h2>foo</h2>`).
    func testAnUnderlineIndentedFourColumnsIsText() throws {
        XCTAssertEqual(try rows("foo\n    --"), ["foo --"])
        XCTAssertEqual(try rows("foo\n    -"), ["foo -"])
        XCTAssertEqual(try rows("foo\n\t--"), ["foo --"])
        XCTAssertEqual(try rows("foo\n    ==="), ["foo ==="])
        XCTAssertEqual(try rows("foo\n   --"), ["H2:foo"])
        XCTAssertEqual(try rows("foo\n   ---"), ["H2:foo"])
        XCTAssertEqual(try rows("foo\n    ---"), ["foo ---"])
        XCTAssertEqual(try rows("foo\n    -----"), ["foo -----"])
        // Under an item's paragraph the columns count from its content:
        // <ul><li><p>a</p><h2>b</h2></li></ul> (the heading at the margin:
        // headings inside items are not drawn there yet).
        XCTAssertEqual(try rows("- a\n\n  b\n     --"), ["• a", "H2:b"])
        XCTAssertEqual(try rows("- a\n\n  b\n      --"), ["• a", "b --"])
        // In a quote: <blockquote><p>foo<br>--</p></blockquote>, then the
        // next line is lazily the quote's.
        XCTAssertEqual(try rows("> foo\n>     --\nbar"), ["blockquote"])
        // Source Edit tints the whole title, the indented `--` inside it:
        // <h2>foo<br>--<br>bar</h2>
        let text = "foo\n    --\nbar\n--\nbody" as NSString
        let spans = SourceTint.spans(for: parse(text as String), lineStarts: SourceEditSupport.lineStarts(in: text),
                                     in: text)
        XCTAssertEqual(spans.map { text.substring(with: $0.range) }, ["foo\n    --\nbar\n--"])
        // …and what the parser reads under an item's later paragraph: the
        // underline 3 columns past the item's content (the tint
        // stopped at "  b").
        let inItem = "- a\n\n  b\n     --\nnext" as NSString
        let blocks = parse(inItem as String)
        XCTAssertEqual(try rows(inItem as String), ["• a", "H2:b", "next"])
        let tinted = SourceTint.spans(for: blocks, lineStarts: SourceEditSupport.lineStarts(in: inItem), in: inItem)
            .filter { $0.kind == .heading }
        XCTAssertEqual(tinted.map { inItem.substring(with: $0.range) }, ["  b\n     --"])
    }

    /// After an empty item a paragraph starts afresh, so an underline makes
    /// it a heading (`<ul><li></li></ul><h2>b</h2>`; else "b -").
    func testAParagraphAfterAnEmptyItemMayBeAHeading() throws {
        XCTAssertEqual(try rows("-\nb\n-"), ["•", "H2:b"])
        XCTAssertEqual(try rows("1.\nfoo\n--"), ["1.", "H2:foo"])
        // The empty item's own text is not: <ul><li>b<br>--</li></ul> is
        // GitHub's `-⏎  b⏎--`.
        XCTAssertEqual(try rows("-\n  b\n--"), ["• b --"])
    }

    /// Under a definition with terms above it, one or two dashes leave the
    /// definition list as 1.16 drew it (the terms and definition
    /// became one heading). Three dashes are a heading, as in 1.16.
    func testADefinitionListKeepsOneOrTwoDashesUnderIt() throws {
        XCTAssertEqual(try rows("Term\n: def\n--"), ["Term | def", "--"])
        XCTAssertEqual(try rows("Term\n: def\n-").first, "Term | def")
        XCTAssertEqual(try rows("Term\n: def\n---").first, "H2:Term\n: def")
    }

    // MARK: - Markers nested on an item line

    /// A marker at the start of an item's text is a list nested on that line
    /// (GitHub draws them side by side): every marker is drawn, the text
    /// hangs under the innermost.
    func testAMarkerAtTheStartOfAnItemsTextIsANestedList() throws {
        // <ul><li><ul><li>x</li></ul></li></ul>
        XCTAssertEqual(try rows("- - x"), ["• • x"])
        XCTAssertEqual(try rows("* * x"), ["• • x"])
        XCTAssertEqual(try rows("- + x"), ["• • x"])
        XCTAssertEqual(try rows("-  - x"), ["• • x"])
        // <ul><li><ul><li></li></ul></li></ul>
        XCTAssertEqual(try rows("* *"), ["• •"])
        XCTAssertEqual(try rows("- -"), ["• •"])
        // <ul><li><ul><li><ul><li>x</li></ul></li></ul></li></ul>
        XCTAssertEqual(try rows("- - - x"), ["• • • x"])
        // <ul><li><ul><li>-x</li></ul></li></ul>
        XCTAssertEqual(try rows("- - -x"), ["• • -x"])
        // <ul><li><ol><li>x</li></ol></li></ul>, <ol><li><ul><li>x</li></ul></li></ol>
        XCTAssertEqual(try rows("- 1. x"), ["• 1. x"])
        XCTAssertEqual(try rows("1. - x"), ["1. • x"])
        XCTAssertEqual(try rows("1) - x"), ["1. • x"])
        XCTAssertEqual(try rows("- 1."), ["• 1."])
        // <ol><li><ol start="2"><li>x</li></ol></li></ol>
        XCTAssertEqual(try rows("1. 2. x"), ["1. 2. x"])
        // A task nested on the line: <ul><li><ul class="contains-task-list"><li …><input …> x</li></ul></li></ul>;
        // a box first keeps the rest as text: <li …><input …> - x</li>
        XCTAssertEqual(try rows("- - [ ] x"), ["• ☐ x"])
        XCTAssertEqual(try rows("- [ ] - x"), ["☐ - x"])
        // A rule as an item's text (`<li><hr></li>` on GitHub) stays the
        // item's text, as before: a row cannot draw a rule after a marker.
        XCTAssertEqual(try rows("- * * *"), ["• * * *"])
        XCTAssertEqual(try rows("* - - -"), ["• - - -"])
        // The whole line a rule is a rule.
        XCTAssertEqual(try rows("- - -"), ["HR"])
        // The text hangs under the inner marker, which sits where an item of
        // its level does (`testItemsUnderANestedMarkerLineUpWithIt`): the
        // text where a nested item's text is. (Since 1.17 the level is the
        // depth in the nesting: `  - a` alone is a list at the margin.)
        func nestedTextX(_ markdown: String) throws -> CGFloat {
            try XCTUnwrap(paragraphs(try XCTUnwrap(parse(markdown).first)).last?.style?.headIndent)
        }
        XCTAssertEqual(try firstTextX("- - a"), try nestedTextX("- x\n  - a"), accuracy: 0.5)
        XCTAssertEqual(try firstTextX("1. - a"), try nestedTextX("1. x\n   - a"), accuracy: 0.5)
        // Only the box takes the checkbox colour; the outer bullet keeps the
        // text colour (the roles, not the values: `MarkdownTheme`).
        let checked = try XCTUnwrap(parse("- - [x] done").first)
        guard case .text(let attributed) = checked.content else { return XCTFail("text") }
        let string = try NSAttributedString(attributed, including: \.appKit)
        func colour(of character: String) -> NSColor? {
            let at = (string.string as NSString).range(of: character).location
            return string.attribute(.foregroundColor, at: at, effectiveRange: nil) as? NSColor
        }
        XCTAssertEqual(colour(of: "•"), NSColor(theme.textColor))
        XCTAssertEqual(colour(of: "☑"), NSColor(theme.checkboxColor))
    }

    /// The nested list goes on below its line: an item there at the nested
    /// marker's column is its next item, counted on.
    func testANestedListOnAnItemLineGoesOnBelowIt() throws {
        // <ol><li><ol><li>a</li><li>b</li></ol></li></ol>
        XCTAssertEqual(try rows("1. 1. a\n   1. b"), ["1. 1. a | 2. b"])
        // <ol><li><ol start="5"><li>a</li><li>b</li></ol></li></ol>
        XCTAssertEqual(try rows("1. 5. a\n   1. b"), ["1. 5. a | 6. b"])
        // <ul><li><ol><li>a</li><li>b</li></ol></li></ul>
        XCTAssertEqual(try rows("- 1. a\n  1. b"), ["• 1. a | 2. b"])
        // The outer list counts on too: <ol><li><ol><li>a</li></ol></li><li>b</li></ol>
        XCTAssertEqual(try rows("1. 1. a\n1. b"), ["1. 1. a | 2. b"])
        // <ul><li><ul><li>a</li><li>b</li></ul></li></ul>
        XCTAssertEqual(try rows("- - a\n  - b"), ["• • a | • b"])
        // <ol><li><ul><li><p>a</p><p>para</p></li></ul></li><li><p>b</p></li></ol>
        XCTAssertEqual(try markers("1. - a\n\n     para\n\n2. b"), "1 2")
        // A later paragraph of the inner item starts at its text:
        // <ul><li><ul><li><p>a</p><p>para</p></li></ul></li></ul>
        let blocks = parse("- - a\n\n    para")
        XCTAssertEqual(blocks.count, 2)
        let item = try XCTUnwrap(paragraphs(blocks[0]).first?.style?.headIndent)
        XCTAssertEqual(try XCTUnwrap(paragraphs(blocks[1]).first?.style?.headIndent), item, accuracy: 0.01)
    }

    /// A block indented to the OUTER item of a nested-marker line is that
    /// item's: at its text, after the first marker only, and it keeps the
    /// outer list counting (it sat at the inner item's text).
    /// An owner is an item line AND its marker's depth on it
    /// (`ListNesting.Owner`).
    func testABlockOfTheOuterItemOfANestedLineSitsAtItsText() throws {
        let outerText = try firstTextX("- x")
        // <ul><li><ul><li>a</li></ul><p>para</p></li></ul>
        var blocks = parse("- - a\n\n  para")
        XCTAssertEqual(try XCTUnwrap(paragraphs(blocks[1]).first?.style?.headIndent), outerText, accuracy: 0.01)
        // <ul><li><ul><li></li></ul>b</li></ul>
        blocks = parse("- -\n  b")
        XCTAssertEqual(try XCTUnwrap(paragraphs(blocks[1]).first?.style?.headIndent), outerText, accuracy: 0.01)
        // A fenced block of the outer item: <ul><li><ul><li>a</li></ul><pre>…</pre></li></ul>
        blocks = parse("- - a\n\n  ```\n  code\n  ```")
        XCTAssertEqual(blocks[1].listIndent, outerText, accuracy: 0.01)
        // An ordered outer item: the paragraph at its list's text edge.
        // <ol><li><ul><li>a</li></ul><p>para</p></li><li><p>b</p></li></ol>
        blocks = parse("1. - a\n\n   para\n\n2. b")
        XCTAssertEqual(try XCTUnwrap(paragraphs(blocks[1]).first?.style?.headIndent),
                       try XCTUnwrap(paragraphs(blocks[2]).first?.style?.headIndent), accuracy: 0.01)
        // The INNER item's paragraph keeps the inner list counting:
        // <ol><li><ol><li><p>a</p><p>para</p></li><li><p>b</p></li></ol></li></ol>
        XCTAssertEqual(try markers("1. 1. a\n\n      para\n\n   1. b"), "1 2")
        XCTAssertEqual(try rows("1. 1. a\n\n      para\n\n   1. b").last, "2. b")
    }

    /// Lays `string` out as the text views do (TextKit 1, no padding) and
    /// returns the x of the `occurrence`-th `character` on the line that
    /// starts with paragraph `paragraph`.
    private func xOf(_ character: Character, occurrence: Int = 0, paragraph: Int,
                     in string: NSAttributedString) throws -> CGFloat {
        let storage = NSTextStorage(attributedString: string)
        let manager = NSLayoutManager()
        let container = NSTextContainer(size: NSSize(width: 900, height: 10_000))
        container.lineFragmentPadding = 0
        manager.addTextContainer(container)
        storage.addLayoutManager(manager)
        manager.ensureLayout(for: container)
        let text = string.string as NSString
        var ranges: [NSRange] = []
        text.enumerateSubstrings(in: NSRange(location: 0, length: text.length), options: .byParagraphs) { _, range, _, _ in
            ranges.append(range)
        }
        let line = text.substring(with: ranges[paragraph])
        let offsets = line.indices.filter { line[$0] == character }.map { line.distance(from: line.startIndex, to: $0) }
        let offset = try XCTUnwrap(offsets.dropFirst(occurrence).first, "\(character) in \(line)")
        let glyphs = manager.glyphRange(forCharacterRange: NSRange(location: ranges[paragraph].location + offset, length: 1),
                                        actualCharacterRange: nil)
        return manager.boundingRect(forGlyphRange: glyphs, in: container).minX
    }

    /// The items on the lines below a nested-marker line sit exactly under
    /// its inner marker, and their text under its text (1.4 to
    /// 8.1 pt off) — measured in the string the measurer hands the view
    /// (`MeasuredBlocks.converted`), so view and measurer agree. The
    /// characters stay "• • a": the gap is a kern on the space before the
    /// inner marker.
    func testItemsUnderANestedMarkerLineUpWithIt() throws {
        // (markdown, the inner marker's character on line 0 / the sibling's
        // on line 1, compared at that character: a number's period)
        let cases: [(String, Character, Int)] = [
            ("- - a\n  - b", "•", 1),          // <ul><li><ul><li>a</li><li>b</li></ul></li></ul>
            ("- 1. a\n  2. b", ".", 0),        // <ul><li><ol><li>a</li><li>b</li></ol></li></ul>
            ("1. - a\n   - b", "•", 0),        // <ol><li><ul><li>a</li><li>b</li></ul></li></ol>
            ("10. - a\n    - b", "•", 0),      // <ol start="10"><li><ul><li>a</li><li>b</li></ul></li></ol>
            ("1. - a\n   - b\n2. c", "•", 0),  // the outer list's widest number reaches past the indent
        ]
        for (markdown, marker, occurrence) in cases {
            let blocks = parse(markdown)
            let measured = BlockHeightMeasurer.measure(blocks: blocks, theme: theme, fontScale: 1, contentWidth: 640,
                                                       math: nil)
            let string = try XCTUnwrap(measured.converted[blocks[0].id], markdown)
            XCTAssertEqual(string.string, try NSAttributedString(XCTUnwrap(textOf(blocks[0])), including: \.appKit).string)
            let inner = try xOf(marker, occurrence: occurrence, paragraph: 0, in: string)
            let sibling = try xOf(marker, paragraph: 1, in: string)
            XCTAssertEqual(inner, sibling, accuracy: 0.5, "marker: \(markdown.debugDescription)")
            let innerText = try xOf("a", paragraph: 0, in: string)
            let siblingText = try xOf("b", paragraph: 1, in: string)
            XCTAssertEqual(innerText, siblingText, accuracy: 0.5, "text: \(markdown.debugDescription)")
            // The wrapped lines hang there too.
            let style = try XCTUnwrap(string.attribute(.paragraphStyle, at: 0, effectiveRange: nil) as? NSParagraphStyle)
            XCTAssertEqual(style.headIndent, innerText, accuracy: 0.5, markdown.debugDescription)
        }
        XCTAssertEqual(try rows("1. - a\n   - b"), ["1. • a | • b"], "the characters are the markers, no padding")
    }

    private func textOf(_ block: MarkdownBlock) -> AttributedString? {
        if case .text(let attributed) = block.content { return attributed }
        return nil
    }

    // MARK: - Cost

    /// Empty items, their text lines and nested markers parse in linear
    /// time; so does one long line of markers (no rule: it ends in text),
    /// which reads at most `maxMarkersPerLine` of them.
    func testListMarkersParseInLinearTime() {
        let parser = MarkdownBlockParser(theme: theme)
        let unit = "-\n  text\n1.\n- - x\n1. 1. y\n   2. z\n\nparagraph\n-\n\n"
        let document = CostScaling.compare(small: 200, limit: 24) { n in
            let markdown = String(repeating: unit, count: n)
            return { _ = parser.parse(markdown) }
        }
        XCTAssertLessThanOrEqual(document.ratio, 24, "\(document) (quadratic would be ~64×)")
        let line = CostScaling.compare(small: 20_000, limit: 24) { n in
            let markdown = String(repeating: "- ", count: n) + "x"
            return { _ = parser.parse(markdown) }
        }
        XCTAssertLessThanOrEqual(line.ratio, 24, "\(line) (quadratic would be ~64×)")
        // One paragraph of lines each over an underline that does not count
        // (indented four columns): every line asks where its paragraph
        // starts (`ListNesting.setextParagraph`, a binary search).
        let lazy = CostScaling.compare(small: 2_000, limit: 24) { n in
            let markdown = String(repeating: "text\n    --\n", count: n) + "end\n--"
            return { _ = parser.parse(markdown) }
        }
        XCTAssertLessThanOrEqual(lazy.ratio, 24, "\(lazy) (quadratic would be ~64×)")
        XCTAssertEqual(MarkdownRenderer.itemMarkers(String(repeating: "- ", count: 50) + "x").count,
                       MarkdownRenderer.maxMarkersPerLine)
    }

    /// An item line as long as the document, owning as many paragraphs: its
    /// markers are read once per owner, not once per owned paragraph
    /// (0.5 s on 1.16, 9.4 s on an early 1.17 build for 1 000 paragraphs under 20 000
    /// `- `). And many owners, outer and inner items of nested lines, each
    /// with paragraphs and a code block: one layout each.
    func testAnItemOwningManyParagraphsIsReadOnce() {
        let parser = MarkdownBlockParser(theme: theme)
        let owned = CostScaling.compare(small: 500, limit: 24) { n in
            let markdown = String(repeating: "- ", count: n) + "x\n" + String(repeating: "\n  p\n", count: n)
            return { _ = parser.parse(markdown) }
        }
        XCTAssertLessThanOrEqual(owned.ratio, 24, "\(owned) (quadratic would be ~64×)")
        let owners = CostScaling.compare(small: 100, limit: 24) { n in
            let unit = "- - x\n\n  outer\n\n    inner\n\n  ```\n  code\n  ```\n1. 1. y\n\n      z\n\n"
            let markdown = String(repeating: unit, count: n)
            return { _ = parser.parse(markdown) }
        }
        XCTAssertLessThanOrEqual(owners.ratio, 24, "\(owners) (quadratic would be ~64×)")
    }
}

// MARK: - Right-to-left items (1.17)

/// A list in Hebrew or Arabic is the MIRROR of an English one (#83,
/// `MarkdownRenderer.turnedRightToLeft`): its markers at the right edge, its
/// text left of them at the item's text column, nested, numbered and checked
/// by the same steps. In a quote and an alert an item is still a
/// left-to-right paragraph with its marker at the left
/// (`MarkdownRenderer.applyHangingIndent`, 1.17), as is a list that starts in
/// a left-to-right script.
final class RightToLeftListItemTests: XCTestCase {

    private func theme(_ spacing: BodySpacing) -> MarkdownTheme {
        MarkdownTheme.cached(for: .light).withSpacing(spacing)
    }

    /// The words of each script: one per item, so the documents have the
    /// same structure (a long item wraps in every script at the width used).
    private static let scripts: [(name: String, words: [String])] = [
        ("English", ["alpha", "beta", "gamma", "delta", "epsilon", "zeta", "eta", "theta"]),
        ("Hebrew", ["אלפא", "בטא", "גמא", "דלתא", "אפסילון", "זטא", "אטא", "תטא"]),
        ("Arabic", ["ألفا", "بيتا", "غاما", "دلتا", "إبسيلون", "زيتا", "إيتا", "ثيتا"]),
    ]

    /// Every kind of item, in `words`' script: bullets with a wrapped and a
    /// nested item, ten numbered items (the hang of the widest number), a
    /// ")" list, tasks, a quoted list and an alert's list.
    private static func document(_ words: [String]) -> String {
        let long = Array(repeating: words[1], count: 24).joined(separator: " ")
        let numbered = (1...10).map { "\($0). \(words[$0 % words.count]) \(words[2])" }.joined(separator: "\n")
        return """
            - \(words[0]) \(words[3])
            - \(long)
              - \(words[4]) \(words[5])

            \(numbered)

            1) \(words[6]) \(words[7])
            2) \(words[7]) \(words[6])

            - [ ] \(words[2]) \(words[0])
            - [x] \(words[3]) \(words[1])

            > - \(words[5]) \(words[4])
            >   - \(words[6]) \(words[2])

            > [!NOTE]
            > - \(words[7]) \(words[3])
            > - \(long)
            """
    }

    /// The text-kind rows of `markdown` as the views draw them.
    private func rows(_ markdown: String, _ spacing: BodySpacing, zoom: CGFloat, width: CGFloat)
        -> (blocks: [MarkdownBlock], measured: MeasuredBlocks) {
        let theme = theme(spacing)
        let blocks = MarkdownBlockParser(theme: theme, fontScale: zoom).parse(markdown)
        return (blocks, BlockHeightMeasurer.measure(blocks: blocks, theme: theme, fontScale: zoom,
                                                    contentWidth: width, math: .none))
    }

    /// Where an item line of a laid-out text puts its parts, by the glyphs'
    /// origins (`location(forGlyphAt:)`; a fallback font's bounding boxes
    /// reach far past its glyphs): its marker (the first glyph that is not a
    /// space, and the last before the text), where its text starts on its
    /// first line (the leftmost glyph after the prefix: in a left-to-right
    /// paragraph a Hebrew run starts there), and where each wrapped line
    /// starts.
    private struct Item: Equatable, CustomStringConvertible {
        let markerX: CGFloat
        let markerMaxX: CGFloat
        let textX: CGFloat
        let wrapXs: [CGFloat]
        /// The same from the right: the right ends of the marker, of the
        /// text's first line and of each wrapped line.
        let markerEndX: CGFloat
        let textEndX: CGFloat
        let wrapEndXs: [CGFloat]
        var description: String { "marker \(markerX)…\(markerEndX) text \(textX)…\(textEndX) wraps \(wrapXs)" }
    }

    private func items(of string: NSAttributedString, width: CGFloat) -> [Item] {
        let view = DrawnLines.laidOut(string, width: width)
        guard let layoutManager = view.layoutManager else { return [] }
        let text = string.string as NSString
        func x(_ character: Int) -> CGFloat {
            layoutManager.location(forGlyphAt: layoutManager.glyphIndexForCharacter(at: character)).x
                + layoutManager.lineFragmentRect(forGlyphAt: layoutManager.glyphIndexForCharacter(at: character),
                                                 effectiveRange: nil).minX
        }
        func endX(_ character: Int) -> CGFloat { x(character) + Self.advance(of: character, in: view) }
        var result: [Item] = []
        var location = 0
        while location < text.length {
            let paragraph = text.paragraphRange(for: NSRange(location: location, length: 0))
            location = NSMaxRange(paragraph)
            let characters = (0..<paragraph.length).map { paragraph.location + $0 }
            // The prefix: everything before the paragraph's first letter.
            guard let first = characters.first(where: { index in
                      guard let scalar = Unicode.Scalar(text.character(at: index)) else { return false }
                      return CharacterSet.letters.contains(scalar)
                  }),
                  let marker = characters.first(where: { index in
                      guard let scalar = Unicode.Scalar(text.character(at: index)) else { return false }
                      return !CharacterSet.whitespaces.contains(scalar)
                  }), marker < first else { continue }
            let prefix = (marker..<first).filter { index in
                guard let scalar = Unicode.Scalar(text.character(at: index)) else { return false }
                return !CharacterSet.whitespaces.contains(scalar)
            }
            var lines: [[Int]] = []
            var lastLine = CGFloat.nan
            for index in first..<NSMaxRange(paragraph) {
                guard let scalar = Unicode.Scalar(text.character(at: index)),
                      !CharacterSet.whitespacesAndNewlines.contains(scalar) else { continue }
                let line = layoutManager.lineFragmentRect(forGlyphAt: layoutManager.glyphIndexForCharacter(at: index),
                                                          effectiveRange: nil).minY
                if line != lastLine { lines.append([]); lastLine = line }
                lines[lines.count - 1].append(index)
            }
            guard let firstLine = lines.first else { continue }
            result.append(Item(markerX: x(marker), markerMaxX: prefix.map(x).max() ?? 0,
                               textX: firstLine.map(x).min() ?? 0,
                               wrapXs: lines.dropFirst().map { $0.map(x).min() ?? 0 },
                               markerEndX: prefix.map(endX).max() ?? 0, textEndX: firstLine.map(endX).max() ?? 0,
                               wrapEndXs: lines.dropFirst().map { $0.map(endX).max() ?? 0 }))
        }
        return result
    }

    /// How wide the glyph of `character` is, in the font that draws it (a
    /// fallback font's bounding box is not its glyph's).
    private static func advance(of character: Int, in view: NSTextView) -> CGFloat {
        guard let layoutManager = view.layoutManager,
              let font = view.textStorage?.attribute(.font, at: character, effectiveRange: nil) as? NSFont else { return 0 }
        return font.advancement(forCGGlyph: layoutManager.cgGlyph(at: layoutManager.glyphIndexForCharacter(at: character))).width
    }

    /// The items of every text, quote and alert row of `markdown`.
    private func drawnItems(_ markdown: String, _ spacing: BodySpacing, zoom: CGFloat) -> [Item] {
        let width = 320 * zoom
        let (blocks, measured) = rows(markdown, spacing, zoom: zoom, width: width)
        return blocks.flatMap { block -> [Item] in
            guard let string = measured.converted[block.id] else { return [] }
            return items(of: string, width: width)
        }
    }

    /// A Hebrew and an Arabic list are an English one's mirror: the marker as
    /// far from the RIGHT edge as the English one is from the left (a number
    /// up to 2 pt nearer: its full stop is not kerned there,
    /// `numberWidening`), right of the text; the text from the item's text
    /// column (nesting by the same step, numbers hung at the widest drawn
    /// number, a task's box where an English task has it); a wrapped line
    /// from the text column too. In a quote and an alert (the last four
    /// items) they are drawn as the English ones, from the left. Both
    /// spacings, 100 % and 125 %.
    func testAHebrewOrArabicListIsAnEnglishOnesMirror() {
        for spacing in BodySpacing.allCases {
            for zoom in [1.0, 1.25] as [CGFloat] {
                let english = drawnItems(Self.document(Self.scripts[0].words), spacing, zoom: zoom)
                XCTAssertEqual(english.count, 21, "every item found: \(spacing) @\(zoom)")
                XCTAssertGreaterThanOrEqual(english.filter { !$0.wrapXs.isEmpty }.count, 2, "two items wrap")
                for (name, words) in Self.scripts.dropFirst() {
                    let label = "\(name) \(spacing) @\(zoom)"
                    let drawn = drawnItems(Self.document(words), spacing, zoom: zoom)
                    XCTAssertEqual(drawn.count, english.count, label)
                    let width = 320 * zoom
                    for (index, (item, twin)) in zip(drawn, english).enumerated() where index < 17 {
                        XCTAssertEqual(width - item.markerEndX, twin.markerX, accuracy: (3..<15).contains(index) ? 2 : 0.5,
                                       "marker of item \(index): \(label)")
                        XCTAssertEqual(width - item.textEndX, twin.textX, accuracy: 0.5, "text of item \(index): \(label)")
                        XCTAssertGreaterThan(item.markerX, item.textEndX, "marker right of the text \(index): \(label)")
                        XCTAssertEqual(item.wrapXs.isEmpty, twin.wrapXs.isEmpty, "item \(index) wraps: \(label)")
                        for x in item.wrapEndXs {
                            XCTAssertEqual(width - x, twin.textX, accuracy: 0.5,
                                           "wrapped line at the text column \(index): \(label)")
                        }
                    }
                    for (index, (item, twin)) in zip(drawn, english).enumerated() where index >= 17 {
                        XCTAssertEqual(item.markerX, twin.markerX, accuracy: 0.5, "marker of item \(index): \(label)")
                        XCTAssertEqual(item.textX, twin.textX, accuracy: 0.5, "text of item \(index): \(label)")
                        XCTAssertLessThan(item.markerMaxX, item.textX, "marker left of the text \(index): \(label)")
                        XCTAssertEqual(item.wrapXs.isEmpty, twin.wrapXs.isEmpty, "item \(index) wraps: \(label)")
                        for x in item.wrapXs {
                            XCTAssertEqual(x, twin.textX, accuracy: 0.5, "wrapped line at the text column \(index): \(label)")
                        }
                    }
                    // The numbered items hang at the widest number: one text x for all ten.
                    let numbered = drawn[3..<13].map(\.textEndX)
                    XCTAssertLessThanOrEqual((numbered.max() ?? 0) - (numbered.min() ?? 0), 0.5, label)
                }
            }
        }
    }

    /// Ten notes in `words`' script, every one cited (so each ends with its
    /// ↩): two-digit numbers (the hang of the widest number), one note long
    /// enough to wrap, one with a later paragraph.
    private static func notes(_ words: [String]) -> String {
        let long = Array(repeating: words[1], count: 24).joined(separator: " ")
        let definitions = (1...10).map { number -> String in
            switch number {
            case 2: return "[^2]: \(long)"
            case 3: return "[^3]: \(words[4]) \(words[5])\n\n    \(words[6]) \(words[7])"
            default: return "[^\(number)]: \(words[number % words.count]) \(words[2])"
            }
        }
        return "Text" + (1...10).map { "[^\($0)]" }.joined() + ".\n\n" + definitions.joined(separator: "\n") + "\n"
    }

    /// The footnote list of `markdown` as the view draws it, at `width`.
    private func drawnList(_ markdown: String, _ spacing: BodySpacing, zoom: CGFloat, width: CGFloat,
                           math: MathRendering = .none) -> NSAttributedString? {
        let theme = theme(spacing)
        let blocks = MarkdownBlockParser(theme: theme, fontScale: zoom).parse(markdown)
        let measured = BlockHeightMeasurer.measure(blocks: blocks, theme: theme, fontScale: zoom,
                                                   contentWidth: width, math: math)
        return blocks.last(where: \.isFootnoteList).flatMap { measured.converted[$0.id] }
    }

    /// A ↩ and its line: the arrow's x, the leftmost and the rightmost x of
    /// the line's text (its paragraph's glyphs from the first letter on, the
    /// arrow left out), and the rightmost x of the note's number when the
    /// line holds it.
    private struct Arrow {
        let x: CGFloat
        let textMinX: CGFloat
        let textMaxX: CGFloat
        let numberMaxX: CGFloat?
    }

    /// Where a list's lines that start without a prefix (a note's later
    /// paragraph) start, and every ↩ on its line.
    private func laterLinesAndArrows(of string: NSAttributedString, width: CGFloat)
        -> (later: [CGFloat], arrows: [Arrow]) {
        let view = DrawnLines.laidOut(string, width: width)
        guard let layoutManager = view.layoutManager else { return ([], []) }
        let text = string.string as NSString
        func glyph(_ character: Int) -> Int { layoutManager.glyphIndexForCharacter(at: character) }
        func x(_ character: Int) -> CGFloat {
            layoutManager.location(forGlyphAt: glyph(character)).x
                + layoutManager.lineFragmentRect(forGlyphAt: glyph(character), effectiveRange: nil).minX
        }
        func isInk(_ character: Int) -> Bool {
            guard let scalar = Unicode.Scalar(text.character(at: character)) else { return false }
            return !CharacterSet.whitespacesAndNewlines.contains(scalar) && scalar.value != 0x2060
        }
        var later: [CGFloat] = []
        var arrows: [Arrow] = []
        var location = 0
        while location < text.length {
            let paragraph = text.paragraphRange(for: NSRange(location: location, length: 0))
            location = NSMaxRange(paragraph)
            if let first = (paragraph.location..<NSMaxRange(paragraph)).first(where: isInk),
               let scalar = Unicode.Scalar(text.character(at: first)), CharacterSet.letters.contains(scalar) {
                var line = NSRange()
                _ = layoutManager.lineFragmentRect(forGlyphAt: glyph(first), effectiveRange: &line)
                let characters = layoutManager.characterRange(forGlyphRange: line, actualGlyphRange: nil)
                later.append((characters.location..<NSMaxRange(characters)).filter(isInk).map(x).min() ?? 0)
            }
            let firstLetter = (paragraph.location..<NSMaxRange(paragraph)).first { index in
                Unicode.Scalar(text.character(at: index)).map { CharacterSet.letters.contains($0) } ?? false
            } ?? paragraph.location
            for index in paragraph.location..<NSMaxRange(paragraph) where text.character(at: index) == 0x21A9 {
                var line = NSRange()
                _ = layoutManager.lineFragmentRect(forGlyphAt: glyph(index), effectiveRange: &line)
                let characters = layoutManager.characterRange(forGlyphRange: line, actualGlyphRange: nil)
                let ink = (characters.location..<NSMaxRange(characters)).filter { $0 != index && isInk($0) }
                let words = ink.filter { $0 >= firstLetter }.map(x), number = ink.filter { $0 < firstLetter }.map(x)
                arrows.append(Arrow(x: x(index), textMinX: words.min() ?? 0, textMaxX: words.max() ?? 0,
                                    numberMaxX: number.max()))
            }
        }
        return (later, arrows)
    }

    /// A Hebrew and an Arabic NOTE are drawn as an English one, as an item
    /// is: the number at the same place, LEFT of the text; the text from the
    /// note's text column (the hang of the widest number); a wrapped line and
    /// a later paragraph from that column too. The ↩ ends the last line where
    /// its reading ends: right of an English text, LEFT of a Hebrew or an
    /// Arabic one (its text runs right to left, `TextDirectionAttribute`),
    /// never before the number. Before 1.17 a note starting in Hebrew or
    /// Arabic ran right to left as a whole: its number at the line's right
    /// end. Both spacings, 100 % and 125 %.
    func testAHebrewOrArabicNoteIsDrawnAsAnEnglishOne() throws {
        for spacing in BodySpacing.allCases {
            for zoom in [1.0, 1.25] as [CGFloat] {
                let width = 320 * zoom
                let english = try XCTUnwrap(drawnList(Self.notes(Self.scripts[0].words), spacing, zoom: zoom, width: width))
                let englishNotes = items(of: english, width: width)
                let englishRest = laterLinesAndArrows(of: english, width: width)
                XCTAssertEqual(englishNotes.count, 10, "every note found: \(spacing) @\(zoom)")
                XCTAssertEqual(englishNotes.filter { !$0.wrapXs.isEmpty }.count, 1, "one note wraps")
                XCTAssertEqual(englishRest.later.count, 1, "one later paragraph")
                XCTAssertEqual(englishRest.arrows.count, 10, "a ↩ per note")
                for (name, words) in Self.scripts.dropFirst() {
                    let label = "\(name) \(spacing) @\(zoom)"
                    let list = try XCTUnwrap(drawnList(Self.notes(words), spacing, zoom: zoom, width: width), label)
                    let drawn = items(of: list, width: width)
                    XCTAssertEqual(drawn.count, englishNotes.count, label)
                    for (index, (note, twin)) in zip(drawn, englishNotes).enumerated() {
                        XCTAssertEqual(note.markerX, twin.markerX, accuracy: 0.5, "number of note \(index + 1): \(label)")
                        XCTAssertEqual(note.textX, twin.textX, accuracy: 0.5, "text of note \(index + 1): \(label)")
                        XCTAssertLessThan(note.markerMaxX, note.textX, "number left of the text \(index + 1): \(label)")
                        XCTAssertEqual(note.wrapXs.isEmpty, twin.wrapXs.isEmpty, "note \(index + 1) wraps: \(label)")
                        for x in note.wrapXs {
                            XCTAssertEqual(x, twin.textX, accuracy: 0.5, "wrapped line at the column \(index + 1): \(label)")
                        }
                    }
                    let column = englishNotes.map(\.textX)
                    XCTAssertLessThanOrEqual((column.max() ?? 0) - (column.min() ?? 0), 0.5, "one text column: \(label)")
                    let rest = laterLinesAndArrows(of: list, width: width)
                    XCTAssertEqual(rest.later.count, 1, label)
                    for (x, twin) in zip(rest.later, englishRest.later) {
                        XCTAssertEqual(x, twin, accuracy: 0.5, "the later paragraph at the column: \(label)")
                    }
                    XCTAssertEqual(rest.arrows.count, 10, label)
                    for (index, arrow) in rest.arrows.enumerated() {
                        XCTAssertLessThan(arrow.x, arrow.textMinX, "↩ \(index + 1) left of its line's text: \(label)")
                        XCTAssertGreaterThan(arrow.x, arrow.numberMaxX ?? -1, "↩ \(index + 1) after the number: \(label)")
                    }
                }
                for (index, arrow) in englishRest.arrows.enumerated() {
                    XCTAssertGreaterThan(arrow.x, arrow.textMaxX, "↩ \(index + 1), English: \(spacing) @\(zoom)")
                }
            }
        }
    }

    /// The paragraphs of `text` (its non-empty lines), as ranges.
    private static func paragraphRanges(of text: NSString) -> [NSRange] {
        var ranges: [NSRange] = []
        var location = 0
        while location < text.length {
            let paragraph = text.paragraphRange(for: NSRange(location: location, length: 0))
            location = NSMaxRange(paragraph)
            var content = paragraph
            while content.length > 0, text.character(at: NSMaxRange(content) - 1) == 0x0A { content.length -= 1 }
            if content.length > 0 { ranges.append(content) }
        }
        return ranges
    }

    /// Hebrew and Arabic texts for the reading-order pins: an item ending in
    /// a full stop, an item with an English word in the middle, an item long
    /// enough to wrap, and a note.
    private static let readingTexts: [(name: String, plain: String, mixed: (first: String, latin: String, last: String),
                                       long: String, note: String)] = [
        ("Hebrew", "פריט ראשון ברשימה", ("פריט", "English", "באמצע"),
         "זהו פריט ארוך מאוד שנמשך על פני כמה שורות כדי לראות איך השורות נשברות ואיפה כל שורה מתחילה ונגמרת",
         "זוהי הערה קצרה"),
        ("Arabic", "العنصر الأول في القائمة", ("عنصر", "English", "الوسط"),
         "هذا عنصر طويل جدا يمتد على عدة أسطر لنرى كيف تنكسر الأسطر وأين يبدأ كل سطر وأين ينتهي",
         "هذه حاشية قصيرة"),
    ]

    /// The glyphs of a laid-out string: each character's x (its glyph's
    /// origin on its line) and the line it is on.
    private struct Glyphs {
        let text: NSString
        let x: [CGFloat]
        /// Each glyph's right end.
        let endX: [CGFloat]
        let line: [CGFloat]

        init(_ string: NSAttributedString, width: CGFloat) {
            let view = DrawnLines.laidOut(string, width: width)
            text = string.string as NSString
            guard let layoutManager = view.layoutManager else { x = []; endX = []; line = []; return }
            var xs: [CGFloat] = [], ends: [CGFloat] = [], lines: [CGFloat] = []
            for index in 0..<text.length {
                let glyph = layoutManager.glyphIndexForCharacter(at: index)
                let fragment = layoutManager.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
                xs.append(layoutManager.location(forGlyphAt: glyph).x + fragment.minX)
                ends.append(xs[index] + RightToLeftListItemTests.advance(of: index, in: view))
                lines.append(fragment.minY)
            }
            x = xs
            endX = ends
            line = lines
        }

        /// The characters of `range` that draw something (no space, no line end, no joiner).
        func ink(_ range: NSRange) -> [Int] {
            (range.location..<NSMaxRange(range)).filter { index in
                guard let scalar = Unicode.Scalar(text.character(at: index)) else { return false }
                return !CharacterSet.whitespacesAndNewlines.contains(scalar) && scalar.value != 0x2060
            }
        }

        func x(of needle: String, after start: Int = 0) -> CGFloat {
            let found = text.range(of: needle, range: NSRange(location: start, length: text.length - start))
            return found.location == NSNotFound ? .nan : x[found.location]
        }
    }

    /// The text after the marker reads in its own direction
    /// (`TextDirectionAttribute`): a Hebrew or Arabic item's full stop at the
    /// LEFT end of its words, where its sentence ends; an English word in it
    /// in the right-to-left word order (its first word rightmost); a wrapped
    /// item's first words on its first line, each line read from its right
    /// end, every line starting at the text column with its FIRST word; a
    /// note's ↩ after its full stop, left of it, right of the number (a note
    /// is still laid out from the left). The marker right of everything
    /// (#83). Both spacings, 100 % and 125 %.
    func testARightToLeftTextReadsInItsOwnOrderAfterTheMarker() throws {
        for script in Self.readingTexts {
            let markdown = """
                - \(script.plain).
                - \(script.mixed.first) \(script.mixed.latin) \(script.mixed.last).
                - \(script.long).

                Text[^1].

                [^1]: \(script.note).
                """
            for spacing in BodySpacing.allCases {
                for zoom in [1.0, 1.25] as [CGFloat] {
                    let width = 320 * zoom
                    let label = "\(script.name) \(spacing) @\(zoom)"
                    let (blocks, measured) = rows(markdown, spacing, zoom: zoom, width: width)
                    let list = try XCTUnwrap(blocks.first.flatMap { measured.converted[$0.id] }, label)
                    let glyphs = Glyphs(list, width: width)
                    let text = glyphs.text
                    let paragraphs = Self.paragraphRanges(of: text)
                    XCTAssertEqual(paragraphs.count, 3, label)
                    // Each item: the marker, then its text's characters from the first letter on.
                    for (index, paragraph) in paragraphs.enumerated() {
                        let ink = glyphs.ink(paragraph)
                        guard let marker = ink.first, let stop = ink.last, text.character(at: stop) == 0x2E else {
                            XCTFail("item \(index) ends in a full stop: \(label)"); continue
                        }
                        let words = ink.dropFirst().dropLast()
                        XCTAssertTrue(words.allSatisfy { glyphs.x[marker] > glyphs.x[$0] },
                                      "marker right of the text \(index): \(label)")
                        let lastLine = words.filter { glyphs.line[$0] == glyphs.line[stop] }
                        XCTAssertTrue(lastLine.allSatisfy { glyphs.x[stop] < glyphs.x[$0] },
                                      "the full stop at the left end \(index): \(label)")
                    }
                    // The mixed item: right-to-left word order, the English word in its place.
                    let mixed = paragraphs[1].location
                    let first = glyphs.x(of: script.mixed.first, after: mixed)
                    let latin = glyphs.x(of: script.mixed.latin, after: mixed)
                    let last = glyphs.x(of: script.mixed.last, after: mixed)
                    XCTAssertTrue(first > latin && latin > last, "\(first) > \(latin) > \(last): \(label)")
                    // The wrapped item: line by line.
                    let long = glyphs.ink(paragraphs[2]).dropFirst()
                    let lines = Dictionary(grouping: long, by: { glyphs.line[$0] }).sorted { $0.key < $1.key }.map(\.value)
                    XCTAssertGreaterThanOrEqual(lines.count, 2, "the item wraps: \(label)")
                    let column = lines.first.map { $0.map { glyphs.endX[$0] }.max() ?? 0 } ?? 0
                    for (number, line) in lines.enumerated() {
                        let xs = line.map { glyphs.x[$0] }
                        XCTAssertEqual(glyphs.x[line.first!], xs.max(), "line \(number) starts at its right end: \(label)")
                        XCTAssertEqual(glyphs.x[line.last!], xs.min(), "line \(number) ends at its left end: \(label)")
                        XCTAssertEqual(line.map { glyphs.endX[$0] }.max() ?? 0, column, accuracy: 0.5,
                                       "line \(number) at the text column: \(label)")
                    }
                    // The note: number, ↩, full stop, words, left to right.
                    let notes = try XCTUnwrap(blocks.last.flatMap { measured.converted[$0.id] }, label)
                    let note = Glyphs(notes, width: width)
                    let number = note.x(of: "1."), arrow = note.x(of: "\u{21A9}"), noteStop = note.x(of: ".\u{2060}")
                    let noteWord = note.x(of: String(script.note.split(separator: " ").last!))
                    XCTAssertTrue(number < arrow && arrow < noteStop && noteStop < noteWord,
                                  "1. ↩ . words: \(number) \(arrow) \(noteStop) \(noteWord): \(label)")
                }
            }
        }
    }

    /// An inline formula in a right-to-left text stands where its reading
    /// puts it, as a word does: one that starts the text at the text's RIGHT
    /// end, one that ends it at its LEFT end, in an item
    /// and in a note, typeset (an attachment) and as its LaTeX fallback. The
    /// attachment that replaces the formula's run carries the run's
    /// direction (`BlockHeightMeasurer.makeNSAttributedString`); without it
    /// a formula at either end stood outside the embedding, on the
    /// paragraph's left-to-right level: the first one at the left end.
    func testAFormulaInARightToLeftTextStandsWhereItsReadingPutsIt() throws {
        let typeset = MathRendering(inlineImage: { _, _, _ in NSImage(size: NSSize(width: 24, height: 12)) },
                                    displayHeight: { _, _, _ in 40 })
        let texts: [(name: String, first: String, last: String)] = [
            ("Hebrew", "שלום zq01 עולם zq02", "שלום zq03 עולם"), ("Arabic", "مرحبا zq01 عالم zq02", "مرحبا zq03 عالم"),
        ]
        for (name, first, last) in texts {
            for (math, kind) in [(typeset, "typeset"), (MathRendering.none, "fallback")] {
                let documents = [("- $w$ \(first).\n", true), ("- \(last) $w$\n", false),
                                 ("Text[^1].\n\n[^1]: $w$ \(first).\n", true)]
                for (markdown, leads) in documents {
                    let label = "\(name) \(kind): \(markdown.prefix(12))"
                    let theme = theme(.compact)
                    let blocks = MarkdownBlockParser(theme: theme).parse(markdown)
                    let measured = BlockHeightMeasurer.measure(blocks: blocks, theme: theme, fontScale: 1,
                                                               contentWidth: 320, math: math)
                    let string = try XCTUnwrap(blocks.last.flatMap { measured.converted[$0.id] }, label)
                    let glyphs = Glyphs(string, width: 320)
                    let text = glyphs.text
                    let formula = kind == "typeset" ? text.range(of: "\u{FFFC}").location : text.range(of: "w").location
                    XCTAssertNotEqual(formula, NSNotFound, label)
                    guard formula != NSNotFound else { continue }
                    let paragraph = text.paragraphRange(for: NSRange(location: formula, length: 0))
                    let ink = glyphs.ink(paragraph)
                    let letters = ink.filter { index in
                        index != formula && glyphs.line[index] == glyphs.line[formula]
                            && Unicode.Scalar(text.character(at: index)).map { CharacterSet.letters.contains($0) } == true
                    }
                    let marker = ink.first { $0 < formula && !letters.contains($0) } ?? formula
                    XCTAssertFalse(letters.isEmpty, label)
                    let x = glyphs.x[formula], xs = letters.map { glyphs.x[$0] }
                    if leads {
                        XCTAssertGreaterThan(x, xs.max() ?? .infinity, "first in reading order, rightmost: \(label)")
                    } else {
                        XCTAssertLessThan(x, xs.min() ?? -1, "last in reading order, leftmost: \(label)")
                        XCTAssertLessThan(x, glyphs.x[marker], "inside the marker, which is at the right: \(label)")
                    }
                }
            }
        }
    }

    /// Which text runs right to left — its FIRST STRONG character decides,
    /// by the bidi rules (`TextDirection.firstStrong`): digits, punctuation,
    /// an emoji, a code span, a formula and an inline image's placeholder
    /// ("[Image: alt]": a picture) are skipped, and what an isolate encloses
    /// (U+2066…U+2069) — an embedding's content (U+202A…U+202E) is text; a
    /// link's text and emphasis are text; a right-to-left sign is strong (the
    /// Hebrew maqaf, the Arabic question mark: bidi R, AL), a neutral one is
    /// not (the Arabic comma: CS). Only the text after the marker carries
    /// the embedding, to the paragraph's end; a text that starts left to
    /// right carries nothing.
    func testOnlyATextWhoseFirstStrongLetterIsRightToLeftIsEmbedded() {
        let renderer = MarkdownRenderer(theme: theme(.compact), fontScale: 1)
        let cases: [(String, Bool)] = [
            ("- שלום world", true), ("- world שלום", false), ("- `code` שלום", true), ("- `קוד` world", false),
            ("- 123 שלום", true), ("- 😀 שלום", true), ("- 😀 hello", false), ("- **שלום** world", true),
            ("- [שלום](https://example.com) world", true), ("- [world](https://example.com) שלום", false),
            ("- $x$ שלום", true), ("1. مرحبا", true), ("- [ ] שלום", true), ("- hello", false),
            ("- \u{200E}שלום", false), ("- \u{200F}hello", true),
            // Isolates and embeddings, as the bidi rules read them.
            ("- \u{2067}abc\u{2069} שלום", true), ("- \u{2066}שלום\u{2069} hello", false),
            ("- \u{2068}abc\u{2069} \u{2067}x\u{2069} שלום", true), ("- \u{202B}hello\u{202C} שלום", false),
            // Right-to-left signs; a neutral one.
            ("- \u{05BE} hello", true), ("- \u{061F} hello", true), ("- \u{060C} hello", false),
            ("- \u{060C} שלום", true),
            // An inline image is a picture.
            ("- ![alt text](x.png) שלום", true), ("- ![](x.png) שלום", true), ("- ![alt](x.png) hello", false),
        ]
        for (markdown, embedded) in cases {
            let item = renderer.render(markdown)
            let runs = item.runs.filter { $0[TextDirectionAttribute.self] != nil }
            XCTAssertEqual(!runs.isEmpty, embedded, markdown)
            guard embedded, let start = runs.first?.range.lowerBound else { continue }
            let prefix = String(item.characters[item.startIndex..<start])
            XCTAssertTrue(prefix.allSatisfy { !$0.isLetter }, "the marker and its space only: \(markdown) [\(prefix)]")
            let end = item.characters.last == "\n" ? item.characters.index(before: item.endIndex) : item.endIndex
            XCTAssertEqual(runs.last?.range.upperBound, end, "to the paragraph's end: \(markdown)")
            XCTAssertTrue(runs.allSatisfy { $0[TextDirectionAttribute.self] == TextDirectionAttribute.rightToLeftEmbedding })
        }
        // A note: each paragraph by its own first letter.
        let blocks = MarkdownBlockParser(theme: theme(.compact)).parse("Text[^1].\n\n[^1]: שלום עולם\n\n    English later.\n")
        guard case .text(let list)? = blocks.last?.content else { return XCTFail("a footnote list") }
        let string = String(list.characters)
        for run in list.runs {
            let text = String(list.characters[run.range])
            if run[TextDirectionAttribute.self] != nil {
                XCTAssertFalse(text.contains("English") || text.contains("1."), "only the Hebrew paragraph: \(text)")
            } else {
                XCTAssertFalse(text.contains("שלום"), "the Hebrew paragraph embedded: \(text)")
            }
        }
        XCTAssertTrue(string.contains("English later."))
    }

    /// A hard break (`<br>` or two trailing spaces: U+2028, where TextKit
    /// ends a bidi paragraph) starts a line that reads in ITS OWN direction,
    /// by its own first strong letter (`TextDirection.embedRightToLeft`): a
    /// Hebrew line after an English one has its full stop at its LEFT end and
    /// its first word rightmost; an English line after a Hebrew one has its
    /// full stop at its RIGHT end and its words left to right. Items and
    /// notes, both orders, both kinds of break; a line with no strong letter
    /// reads as the line before it. One embedding from the first line's
    /// letter to the paragraph's end turned an English
    /// line after a Hebrew one (".hello world") and left a Hebrew line after
    /// an English one left to right (its full stop at the right).
    func testEveryLineAfterAHardBreakReadsInItsOwnDirection() throws {
        let hebrew = "שלום עולם.", english = "hello world."
        let documents: [(kind: String, make: (String, String, String) -> String)] = [
            ("item", { first, second, lineBreak in "- \(first)\(lineBreak)\(second)\n" }),
            ("note", { first, second, lineBreak in "Text[^1].\n\n[^1]: \(first)\(lineBreak)\(second)\n" }),
        ]
        for (kind, make) in documents {
            for lineBreak in ["<br>", "  \n  "] {
                for (first, second) in [(hebrew, english), (english, hebrew)] {
                    let label = "\(kind) \(first.prefix(5))/\(second.prefix(5)) \(lineBreak == "<br>" ? "br" : "spaces")"
                    let (blocks, measured) = rows(make(first, second, lineBreak), .compact, zoom: 1, width: 400)
                    let string = try XCTUnwrap(blocks.last.flatMap { measured.converted[$0.id] }, label)
                    let glyphs = Glyphs(string, width: 400)
                    let text = glyphs.text
                    var lines: [CGFloat] = []
                    for line in [first, second] {
                        let range = text.range(of: line)
                        guard range.location != NSNotFound else { XCTFail("\(line): \(label)"); continue }
                        let stop = NSMaxRange(range) - 1
                        let letters = glyphs.ink(range).filter { $0 != stop }
                        let xs = letters.map { glyphs.x[$0] }
                        lines.append(glyphs.line[stop])
                        if line == hebrew {
                            XCTAssertLessThan(glyphs.x[stop], xs.min() ?? -1, "Hebrew: its full stop at the left: \(label)")
                            XCTAssertGreaterThan(glyphs.x(of: "שלום", after: range.location),
                                                 glyphs.x(of: "עולם", after: range.location),
                                                 "Hebrew: its first word rightmost: \(label)")
                        } else {
                            XCTAssertGreaterThan(glyphs.x[stop], xs.max() ?? .infinity,
                                                 "English: its full stop at the right: \(label)")
                            XCTAssertLessThan(glyphs.x(of: "hello", after: range.location),
                                              glyphs.x(of: "world", after: range.location),
                                              "English: left to right: \(label)")
                        }
                    }
                    XCTAssertEqual(Set(lines).count, 2, "two lines: \(label)")
                }
            }
        }
        // A line with no strong letter: the direction of the line before it.
        let renderer = MarkdownRenderer(theme: theme(.compact), fontScale: 1)
        for (markdown, embedded) in [("- שלום<br>123.", true), ("- hello<br>123.", false),
                                     ("- שלום<br>hello<br>123.", false), ("- hello<br>שלום<br>123.", true),
                                     ("- hello<br>123.<br>שלום", false)] {
            let item = renderer.render(markdown)
            let digits = try XCTUnwrap(item.characters.firstIndex(of: "1"), markdown)
            XCTAssertEqual(item[digits..<item.characters.index(after: digits)].runs.first?[TextDirectionAttribute.self] != nil,
                           embedded, markdown)
        }
    }

    /// One item of many hard-break parts costs linear time in the window
    /// (the renderer's `embedRightToLeft`) and in print (`PrintedText.pieces`):
    /// the breaks are found in one pass and every part's direction in one
    /// walk over the runs (earlier, a search and a walk from the
    /// text's start per part, 2 000 rich parts parsed in 6.6 s instead of
    /// 0.49 s). Rich parts (a code span, bold, a link: several runs each)
    /// and plain ones; Hebrew and English parts alternate, so print isolates
    /// every part. A paragraph of the same parts too: print gives its lines
    /// the window's directions (`PrintedText.naturalLines`) in one pass and
    /// one walk. A ratio at n and 8n (`CostScaling`), never the clock.
    func testAnItemOfManyHardBreakPartsCostsLinearTime() {
        let parser = MarkdownBlockParser(theme: theme(.compact), fontScale: 1)
        for part in ["שלום `x` **עולם** [l](u) a<br>hello **world** b", "שלום עולם a<br>hello world b"] {
            func item(_ n: Int) -> String { "- " + Array(repeating: part, count: n).joined(separator: "<br>") + "\n" }
            let window = CostScaling.compare(small: 100, limit: 24) { n in
                let markdown = item(n)
                return { _ = parser.parse(markdown) }
            }
            XCTAssertLessThanOrEqual(window.ratio, 24, "window \(part.prefix(8)): \(window) (quadratic would be ~64×)")
            let print = CostScaling.compare(small: 100, limit: 24) { n in
                let texts = PrintPreparation.printable(parser.parse(item(n))).compactMap { block -> AttributedString? in
                    if case .text(let attributed) = block.content { return attributed } else { return nil }
                }
                return { for text in texts { _ = PrintedText.pieces(of: text) } }
            }
            XCTAssertLessThanOrEqual(print.ratio, 24, "print \(part.prefix(8)): \(print) (quadratic would be ~64×)")
            func paragraph(_ n: Int) -> String { Array(repeating: part, count: n).joined(separator: "<br>") + "\n" }
            if case .text(let sample)? = parser.parse(paragraph(2)).first?.content {
                XCTAssertTrue(String(PrintedText.naturalLines(sample).characters).contains("\u{2067}"),
                              "the paragraph's lines isolated: \(part.prefix(8))")
            }
            let natural = CostScaling.compare(small: 100, limit: 24) { n in
                let texts = parser.parse(paragraph(n)).compactMap { block -> AttributedString? in
                    if case .text(let attributed) = block.content { return attributed } else { return nil }
                }
                return { for text in texts { _ = PrintedText.naturalLines(text) } }
            }
            XCTAssertLessThanOrEqual(natural.ratio, 24,
                                     "paragraph \(part.prefix(8)): \(natural) (quadratic would be ~64×)")
        }
    }

    /// The hard-break splitters never trap (`TextDirection.hardBreakParts`,
    /// `PrintedText.lineParts`; else a range that starts
    /// inside a character — a run may start on a combining mark — made an
    /// index past the range's end, "Range requires lowerBound <= upperBound";
    /// no caller passes one, a later one must not crash the app). Such a
    /// range's characters round to the whole character, so its `plain` holds
    /// a scalar the range does not: every break is checked where it is
    /// found, and the range is ONE part, as a text without a break. A
    /// `plain` that is not the text's gives the text as one line. Aligned,
    /// both still split at every break, an empty part between two breaks.
    func testAHardBreakSplitNeverTrapsOnARangeInsideACharacter() {
        let lineBreak = MarkdownRenderer.lineBreak
        for tail in ["a\(lineBreak)b\(lineBreak)\(lineBreak)c", "\(lineBreak)\(lineBreak)", "a\(lineBreak)"] {
            let text = AttributedString("e\u{301}\u{301}" + tail)
            let scalars = text.unicodeScalars
            for offset in [1, 2] {
                let inside = scalars.index(scalars.startIndex, offsetBy: offset)
                let range = inside..<text.endIndex
                let plain = String(text.characters[range])
                XCTAssertNotEqual(Array(plain.unicodeScalars), Array(text.unicodeScalars[range]),
                                  "the range starts inside a character: \(offset)")
                XCTAssertEqual(TextDirection.hardBreakParts(of: text, in: range, plain: plain), [range],
                               "one part: \(offset) \(tail.debugDescription)")
            }
            let whole = text.startIndex..<text.endIndex
            XCTAssertEqual(PrintedText.lineParts(of: text, plain: "x" + String(text.characters)), [[whole]],
                           "a plain that is not the text's: one line")
            XCTAssertEqual(PrintedText.lineParts(of: text, plain: String(text.characters.dropFirst())), [[whole]],
                           "one scalar short: one line")
            let breaks = tail.filter { String($0) == lineBreak }.count
            XCTAssertEqual(TextDirection.hardBreakParts(of: text, in: whole, plain: String(text.characters)).count,
                           breaks + 1, "aligned: split at every break")
            XCTAssertEqual(PrintedText.lineParts(of: text, plain: String(text.characters)).flatMap { $0 }.count,
                           breaks + 1, "aligned: split at every break")
        }
    }

    /// The source of a formula that does not typeset is LaTeX, shown as
    /// text (`inlineFallback`): in Hebrew text it reads left to right too —
    /// its backslash its leftmost glyph, its characters in their order — and
    /// stands where the text's reading puts it: between two words, left of
    /// the word before it and right of the word after it; leading an item's
    /// text or a line after a hard break, at the right end, right of the
    /// words after it (a left-to-right embedding inside the text's,
    /// `makeNSAttributedString`; where the source opens the text's
    /// embedding, behind a left-to-right mark TextKit needs there, which
    /// copy leaves out). An item, a paragraph and a note. Before, the
    /// backslash (a neutral) took the text's side: "foo{a}\". A text with
    /// no right-to-left script carries no writing direction.
    func testAFormulasSourceReadsLeftToRightInRightToLeftText() throws {
        let source = "\\foo{a}"
        let cases: [(markdown: String, leads: Bool)] = [
            ("- שלום $\(source)$ עולם.", false), ("שלום $\(source)$ עולם.", false),
            ("Text[^1].\n\n[^1]: שלום $\(source)$ עולם.", false),
            ("- $\(source)$ שלום עולם.", true), ("- hello<br>$\(source)$ שלום עולם.", true),
            ("Text[^1].\n\n[^1]: $\(source)$ שלום עולם.", true),
        ]
        // The window's string of a text with formulas (`makeNSAttributedString`;
        // no engine: every formula is its source).
        func converted(_ block: MarkdownBlock) -> NSAttributedString? {
            guard case .text(let attributed) = block.content else { return nil }
            return BlockTextConverter.makeNSAttributedString(from: attributed, hasInlineMath: true,
                                                             theme: theme(.compact), fontScale: 1, math: .none)
        }
        for (markdown, leads) in cases {
            let block = try XCTUnwrap(MarkdownBlockParser(theme: theme(.compact), fontScale: 1).parse(markdown).last,
                                      markdown)
            let string = try XCTUnwrap(converted(block), markdown)
            let glyphs = Glyphs(string, width: 400)
            let range = glyphs.text.range(of: source)
            guard range.location != NSNotFound else { XCTFail("the source: \(markdown)"); continue }
            let xs = (range.location..<NSMaxRange(range)).map { glyphs.x[$0] }
            XCTAssertEqual(xs, xs.sorted(), "the source left to right, its backslash leftmost: \(markdown)")
            if leads {
                XCTAssertLessThan(glyphs.x(of: "שלום", after: NSMaxRange(range)), xs.min() ?? -1,
                                  "leading: the words after it on its left: \(markdown)")
            } else {
                XCTAssertGreaterThan(glyphs.x(of: "שלום"), xs.max() ?? .infinity,
                                     "the word before it on its right: \(markdown)")
                XCTAssertLessThan(glyphs.x(of: "עולם"), xs.min() ?? -1, "the word after it on its left: \(markdown)")
            }
            // Copy: the document's characters, no mark of the layout's.
            let copied = DocumentCopyBuilder.build([.text(string)]).plain
            XCTAssertFalse(copied.contains("\u{200E}"), "no left-to-right mark copied: \(markdown)")
            XCTAssertTrue(copied.contains(source + " שלום") || copied.contains(source + " עולם"), markdown)
        }
        let english = MarkdownBlockParser(theme: theme(.compact), fontScale: 1)
            .parse("- hello $\(source)$ world.\n\nhello $\(source)$ world.")
        XCTAssertEqual(english.count, 2)
        for block in english {
            let string = try XCTUnwrap(converted(block))
            string.enumerateAttribute(.writingDirection, in: NSRange(location: 0, length: string.length)) { value, _, _ in
                XCTAssertNil(value, "no writing direction in a left-to-right text: \(block.id)")
            }
            let glyphs = Glyphs(string, width: 400)
            let range = glyphs.text.range(of: source)
            let xs = (range.location..<NSMaxRange(range)).map { glyphs.x[$0] }
            XCTAssertEqual(xs, xs.sorted(), "left to right: \(block.id)")
        }
        // A paragraph, a quote, a heading, a table cell and a line after a
        // hard break, of the natural direction and led by the source: the
        // source is neutral for their direction, as a typeset formula is
        // (`leadingSourcesAreNeutral`): the
        // words decide, so the line reads right to left — the source at the
        // right end, the Hebrew words on its left, the full stop left of
        // them, the source itself still left to right. Led by the source and
        // an English word it reads left to right. Before, TextKit's first
        // strong letter was the source's "f": every one read left to right.
        // Find reads across the right-to-left mark that does it, and copy
        // leaves it out. Print follows it (`RightToLeftPrintedItemTests
        // .testAPrintedFormulasSourceReadsLeftToRightInRightToLeftText`).
        let naturals: [(markdown: String, rightToLeft: Bool)] = [
            ("$\(source)$ שלום עולם.", true), ("> $\(source)$ שלום עולם.", true),
            ("# $\(source)$ שלום עולם.", true), ("| a |\n|---|\n| $\(source)$ שלום עולם. |", true),
            ("hello<br>$\(source)$ שלום עולם.", true), ("$\(source)$ yes שלום עולם.", false),
        ]
        for (natural, rightToLeft) in naturals {
            let blocks = MarkdownBlockParser(theme: theme(.compact), fontScale: 1).parse(natural)
            let block = try XCTUnwrap(blocks.last, natural)
            let measured = BlockHeightMeasurer.measure(blocks: blocks, theme: theme(.compact), fontScale: 1,
                                                       contentWidth: 400, math: MathRendering.none)
            let string = try XCTUnwrap(measured.converted[block.id] ?? measured.tables[block.id]?.string, natural)
            let glyphs = Glyphs(string, width: 400)
            let range = glyphs.text.range(of: source)
            guard range.location != NSNotFound else { XCTFail("the source: \(natural)"); continue }
            let xs = (range.location..<NSMaxRange(range)).map { glyphs.x[$0] }
            XCTAssertEqual(xs, xs.sorted(), "the source left to right: \(natural)")
            let hebrew = glyphs.ink(glyphs.text.range(of: "שלום עולם")).map { glyphs.x[$0] }
            let stop = glyphs.x(of: ".", after: range.location)
            if rightToLeft {
                XCTAssertGreaterThan(xs.min() ?? -1, hebrew.max() ?? .infinity, "the source at the right end: \(natural)")
                XCTAssertLessThan(stop, hebrew.min() ?? -1, "the full stop at the left end: \(natural)")
            } else {
                XCTAssertLessThan(xs.max() ?? .infinity, hebrew.min() ?? -1, "the source at the left end: \(natural)")
                XCTAssertGreaterThan(stop, hebrew.max() ?? .infinity, "the full stop at the right end: \(natural)")
            }
            XCTAssertEqual(searchMatchRanges(in: string, term: "\(source) " + (rightToLeft ? "שלום" : "yes")).count, 1,
                           "Find reads across the mark: \(natural)")
            let copied = DocumentCopyBuilder.build([.text(string)]).plain
            XCTAssertFalse(copied.contains("\u{200F}"), "no right-to-left mark copied: \(natural)")
        }
    }

    /// Text that sets its own direction — an item (bullet, numbered, task, a
    /// paragraph inside an item), a footnote and a definition: left to right,
    /// its right-to-left text embedded (`TextDirection.embedRightToLeft`) —
    /// never takes the right-to-left mark a natural paragraph led by a
    /// formula's source takes: `leadingSourcesAreNeutral` reads the
    /// paragraph's style where TextKit does, at its first character. Earlier
    /// it read the source's own run, which carries no paragraph
    /// style, so every item, numbered item and note took the mark —
    /// "- ١٢٣ $\foo{a}$ `שלום` hello" drew "• \foo{a} ١٢٣ םולש hello", not
    /// "• ١٢٣ \foo{a} םולש hello". Both spacings (a set leading
    /// puts the line's style on the source's run). Where the order is given,
    /// the window's left to right, from the layout: the digits, the source,
    /// the code span, the English word (print follows it:
    /// `RightToLeftPrintedItemTests.testASourceBesideDigitsPrintsInTheWindowsOrder`).
    func testTextThatSetsItsOwnDirectionTakesNoRightToLeftMark() throws {
        let source = "\\foo{a}"
        let documents: [(markdown: String, order: [Character]?)] = [
            ("- ١٢٣ $\(source)$ `שלום` hello", ["١", "\\", "ש", "h"]),
            ("1. ١٢ $\(source)$ `مرحبا` hello", ["١", "\\", "م", "h"]),
            ("Cited[^1].\n\n[^1]: ١٢٣ $\(source)$ `שלום` hello", ["١", "\\", "ש", "h"]),
            ("- $\(source)$ שלום עולם.", nil), ("1. $\(source)$ שלום עולם.", nil),
            ("- [ ] $\(source)$ שלום עולם.", nil), ("- a\n\n  $\(source)$ שלום עולם.", nil),
            ("- a<br>$\(source)$ שלום עולם.", nil), ("Cited[^1].\n\n[^1]: $\(source)$ שלום עולם.", nil),
            ("Term\n: $\(source)$ שלום עולם.", nil),
        ]
        for spacing in BodySpacing.allCases {
            for (markdown, order) in documents {
                let label = "\(markdown) \(spacing)"
                let blocks = MarkdownBlockParser(theme: theme(spacing), fontScale: 1).parse(markdown)
                let block = try XCTUnwrap(blocks.last, label)
                let measured = BlockHeightMeasurer.measure(blocks: blocks, theme: theme(spacing), fontScale: 1,
                                                           contentWidth: 400, math: MathRendering.none)
                let string = try XCTUnwrap(measured.converted[block.id], label)
                XCTAssertTrue(string.string.contains(source), "the source drawn: \(label)")
                XCTAssertFalse(string.string.contains("\u{200F}"), "no right-to-left mark: \(label)")
                guard let order else { continue }
                let glyphs = Glyphs(string, width: 400)
                let xs = order.map { glyphs.x(of: String($0)) }
                XCTAssertFalse(xs.contains { $0.isNaN }, "every part drawn: \(label)")
                let drawn = zip(order, xs).sorted { $0.1 < $1.1 }.map { $0.0 }
                XCTAssertEqual(drawn, order, "the window's order, left to right: \(label)")
            }
        }
    }

    /// Find reads across the characters the window holds for its layout
    /// only (`layoutOnlyMark`, `ReadText`): "שלום \foo" finds the source on
    /// the line after a hard break in a Hebrew item (else no
    /// match, the left-to-right mark stood between the two), as does a
    /// query across two adjacent sources; counted once
    /// (`DocumentSearch.computeMatches`, the "n of m"), highlighted on both
    /// words and the mark between them, nothing else; the focused match has
    /// a rect. A mark right before a match stays out of its highlight. A
    /// document's own U+200E is text: found as before.
    func testFindReadsAcrossTheWindowsLayoutMarks() throws {
        let cases: [(markdown: String, query: String, from: String, to: String)] = [
            ("- שלום<br>$\\foo{a}$ עולם", "שלום \\foo", "שלום", "\\foo"),
            ("- שלום $\\foo{a}$$\\baz{b}$ עולם", "a}\\baz", "a}", "\\baz"),
            ("- $\\foo{a}$ שלום", "\\foo{a} שלום", "\\foo", "שלום"),
            ("a\u{200E}b and c", "a\u{200E}b", "a", "b"),
        ]
        for (markdown, query, from, to) in cases {
            let blocks = MarkdownBlockParser(theme: theme(.compact), fontScale: 1).parse(markdown)
            let block = try XCTUnwrap(blocks.last, markdown)
            let measured = BlockHeightMeasurer.measure(blocks: blocks, theme: theme(.compact), fontScale: 1,
                                                       contentWidth: 400, math: MathRendering.none)
            let string = try XCTUnwrap(measured.converted[block.id], markdown)
            let text = string.string as NSString
            let results = DocumentSearch.computeMatches(in: blocks, term: query, converted: measured.converted,
                                                        theme: theme(.compact))
            XCTAssertEqual(results.matchBlockIds, [block.id], "one match: \(markdown)")
            let textView = NSTextView(frame: NSRect(x: 0, y: 0, width: 400, height: 10))
            textView.textStorage?.setAttributedString(string)
            applyNSSearchHighlight(in: textView, term: query, focusedOccurrence: 0)
            let layoutManager = try XCTUnwrap(textView.layoutManager)
            let start = text.range(of: from).location
            let end = NSMaxRange(text.range(of: to, range: NSRange(location: start, length: text.length - start)))
            let highlighted = (0..<text.length).filter {
                layoutManager.temporaryAttribute(.backgroundColor, atCharacterIndex: $0, effectiveRange: nil) != nil
            }
            XCTAssertEqual(highlighted, Array(start..<end), "both words highlighted, nothing else: \(markdown)")
            XCTAssertNotNil(textView.searchMatchRect(term: query, occurrence: 0), markdown)
        }
    }

    /// Select All and a drag through Hebrew and Arabic items highlight whole
    /// lines: on every fully selected line the selection's rects are one
    /// span over all of the line's text (`used`: TextKit's own extent of its
    /// glyphs; the cut widening leaves these lines to AppKit,
    /// `SelectionAcrossCutTests`). And a click on a word of such an item —
    /// Hebrew or Arabic, the English word in it — selects that word.
    func testARightToLeftItemIsSelectedByWholeLinesAndByWord() throws {
        for (name, words) in Self.scripts.dropFirst() {
            let width: CGFloat = 320
            let (blocks, measured) = rows(Self.document(words), .compact, zoom: 1, width: width)
            let string = try XCTUnwrap(blocks.first.flatMap { measured.converted[$0.id] }, name)
            let view = DrawnLines.laidOut(string, width: width)
            let layoutManager = try XCTUnwrap(view.layoutManager as? DocumentSelectionLayoutManager)
            let text = string.string as NSString
            let items = Self.paragraphRanges(of: text)
            // Select All; a drag from the middle of the first item to the middle of the third.
            let drag = NSRange(location: items[0].location + items[0].length / 2,
                               length: items[2].location + items[2].length / 2 - items[0].location - items[0].length / 2)
            let origin = view.textContainerOrigin
            for (selection, label) in [(NSRange(location: 0, length: text.length), "Select All"), (drag, "a drag")] {
                layoutManager.selectionCoveredRange = selection
                // In the text container's coordinates, as the lines below.
                let rects = layoutManager.selectionRects(in: view).map { $0.offsetBy(dx: -origin.x, dy: -origin.y) }
                let whole = selection.length == text.length ? items : [items[1]]
                var lines = 0
                for item in whole {
                    let glyphs = layoutManager.glyphRange(forCharacterRange: item, actualCharacterRange: nil)
                    layoutManager.enumerateLineFragments(forGlyphRange: glyphs) { _, used, _, _, _ in
                        let spans = rects.filter { $0.minY < used.maxY - 1 && $0.maxY > used.minY + 1 }
                            .map { ($0.minX, $0.maxX) }.sorted { $0.0 < $1.0 }
                        var merged: [(CGFloat, CGFloat)] = []
                        for span in spans {
                            if let last = merged.last, span.0 <= last.1 + 0.5 {
                                merged[merged.count - 1].1 = max(last.1, span.1)
                            } else { merged.append(span) }
                        }
                        lines += 1
                        XCTAssertEqual(merged.count, 1, "one span on the line: \(name) \(label) \(merged)")
                        XCTAssertLessThanOrEqual(merged.first?.0 ?? .infinity, used.minX + 0.5, "\(name) \(label)")
                        XCTAssertGreaterThanOrEqual(merged.first?.1 ?? -1, used.maxX - 0.5, "\(name) \(label)")
                    }
                }
                XCTAssertGreaterThan(lines, whole.count, "a wrapped item among them: \(name) \(label)")
            }
            // A click on a word selects that word: pressed inside the glyph of
            // its middle character.
            let mixed = (name == "Hebrew" ? "- פריט עם English באמצע." : "- عنصر فيه English في الوسط.")
            let mixedList = try XCTUnwrap(rows(mixed, .compact, zoom: 1, width: width).measured.converted.values.first)
            let mixedView = DrawnLines.laidOut(mixedList, width: width)
            let mixedText = mixedList.string as NSString
            let mixedManager = try XCTUnwrap(mixedView.layoutManager)
            var words: [NSRange] = []
            mixedText.enumerateSubstrings(in: NSRange(location: 0, length: mixedText.length),
                                          options: .byWords) { _, range, _, _ in words.append(range) }
            XCTAssertEqual(words.count, mixed.split(separator: " ").count - 1, "\(name): the words")
            for found in words {
                let word = mixedText.substring(with: found)
                let glyph = mixedManager.glyphIndexForCharacter(at: found.location + found.length / 2)
                let fragment = mixedManager.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
                let point = NSPoint(x: mixedManager.location(forGlyphAt: glyph).x + fragment.minX + 1.5,
                                    y: fragment.midY).applying(.init(translationX: mixedView.textContainerOrigin.x,
                                                                     y: mixedView.textContainerOrigin.y))
                let index = mixedView.multiClickCharacterIndex(at: point,
                                                               insertion: mixedView.characterIndexForInsertion(at: point),
                                                               inTableCell: false)
                let range = mixedView.selectionRange(forProposedRange: NSRange(location: index ?? 0, length: 0),
                                                     granularity: .selectByWord)
                XCTAssertEqual(mixedText.substring(with: range), word, "\(name): a click on \(word)")
            }
        }
    }

    /// What a note draws besides its text is drawn as before — a display
    /// formula's line and a code block's lines (a note draws its code as
    /// plain lines) have no right-to-left letter, so they ran left to right
    /// before too: in a Hebrew note they stand where the English twin's do,
    /// the code line at the note's text column, and the formula's line keeps
    /// its alignment.
    func testANotesFormulaAndCodeLinesAreDrawnAsBefore() throws {
        let math = MathRendering(inlineImage: { _, _, _ in NSImage(size: NSSize(width: 24, height: 12)) },
                                 displayHeight: { _, _, _ in 40 })
        func note(_ first: String, _ second: String) -> String {
            "Text[^1].\n\n[^1]: \(first) \(second)\n\n    $$x^2$$\n\n    ```\n    let value = 1\n    ```\n"
        }
        for spacing in BodySpacing.allCases {
            for zoom in [1.0, 1.25] as [CGFloat] {
                let width = 320 * zoom
                var drawn: [[(text: String, x: CGFloat, alignment: NSTextAlignment)]] = []
                var column: CGFloat?
                for words in [Self.scripts[0].words, Self.scripts[1].words] {
                    let list = try XCTUnwrap(drawnList(note(words[0], words[1]), spacing, zoom: zoom, width: width,
                                                       math: math))
                    // The note's text column: where the English note's text starts.
                    if column == nil { column = DrawnLines.x(of: words[0], in: list, width: width) }
                    var lines: [(text: String, x: CGFloat, alignment: NSTextAlignment)] = []
                    for line in DrawnLines.of(list, width: width)
                    where line.text.contains("\u{FFFC}") || line.text.contains("let value") {
                        let style = list.attribute(.paragraphStyle, at: line.paragraph, effectiveRange: nil)
                            as? NSParagraphStyle
                        lines.append((line.text, line.x, style?.alignment ?? .natural))
                    }
                    drawn.append(lines)
                }
                let label = "\(spacing) @\(zoom)"
                XCTAssertEqual(drawn[0].count, 2, "the formula's line and the code line: \(label) \(drawn[0])")
                XCTAssertEqual(drawn[1].map(\.text), drawn[0].map(\.text), label)
                for (hebrew, english) in zip(drawn[1], drawn[0]) {
                    XCTAssertEqual(hebrew.x, english.x, accuracy: 0.5, "\(english.text): \(label)")
                    XCTAssertEqual(hebrew.alignment, english.alignment, "\(english.text): \(label)")
                }
                let code = drawn.flatMap { $0 }.filter { $0.text.contains("let value") }
                XCTAssertEqual(code.count, 2, label)
                for line in code {
                    XCTAssertEqual(line.x, column ?? -1, accuracy: 0.5, "the code line at the note's column: \(label)")
                }
            }
        }
    }

    /// Measured = laid out for the rows of those items and notes, in every
    /// script, both spacings, 100 % and 125 %. The view draws the
    /// measurer's own string (`converted`), embedding and all, so this
    /// cannot catch a direction the two would read differently — there is
    /// one string (it passes by construction there). What it pins:
    /// the measurer's TextKit stack and a text view lay that string out to
    /// the same height — a writing direction changes no line's height or
    /// break in either.
    func testTheMeasurerAgreesWithTheViewForRightToLeftItemsAndNotes() {
        for (name, words) in Self.scripts {
            for spacing in BodySpacing.allCases {
                for zoom in [1.0, 1.25] as [CGFloat] {
                    let width = 320 * zoom
                    let (blocks, measured) = rows(Self.document(words) + "\n\n" + Self.notes(words), spacing,
                                                  zoom: zoom, width: width)
                    var checked = 0
                    for (index, block) in blocks.enumerated() {
                        guard let string = measured.converted[block.id] else { continue }
                        let textWidth: CGFloat, chrome: CGFloat
                        switch block.content {
                        case .text:
                            textWidth = BlockLayout.ContainerSummary.textWidth(of: block, textWidth: width,
                                                                               contentWidth: width, fontScale: zoom)
                            chrome = 0
                        case .blockquote(_, let level):
                            textWidth = BlockLayout.Quote.bodyWidth(contentWidth: width, level: level)
                            chrome = 2 * BlockLayout.Quote.verticalPadding
                        default:
                            continue
                        }
                        let view = DrawnLines.laidOut(string, width: textWidth)
                        let drawn = ceil(view.layoutManager!.usedRect(for: view.textContainer!).height)
                        XCTAssertEqual(measured.table.heights[index], drawn + chrome, "\(name) \(spacing) @\(zoom) row \(index)")
                        checked += 1
                    }
                    XCTAssertGreaterThanOrEqual(checked, 5, "\(name) \(spacing) @\(zoom)")
                }
            }
        }
    }

    /// What is not an item keeps its natural direction: a Hebrew paragraph,
    /// heading, a quote's own text and a table cell run right to left as
    /// before (no explicit direction is set on them).
    func testParagraphsHeadingsQuoteTextAndCellsKeepTheirDirection() {
        let markdown = "# כותרת בעברית\n\nפסקה בעברית.\n\n> ציטוט בעברית.\n\n| עמודה |\n|---|\n| תא |\n"
        let (blocks, measured) = rows(markdown, .compact, zoom: 1, width: 400)
        var seen: [String] = []
        for block in blocks {
            let string: NSAttributedString?
            switch block.content {
            case .table(let headers, let rows, let alignments, let style):
                string = TableTextBuilder.build(headers: headers, rows: rows, alignments: alignments, style: style,
                                                theme: theme(.compact), fontScale: 1, math: .none).string
                seen.append("table")
            case .heading(let level, let title, _):
                let renderer = MarkdownRenderer(theme: theme(.compact), fontScale: 1)
                string = DrawnLines.viewString(renderer.renderHeading(title, level: level, row: block.itemHeading))
                seen.append("heading")
            default:
                string = measured.converted[block.id]
                if string != nil { seen.append("\(block.content)".prefix(5).description) }
            }
            guard let string else { continue }
            let text = string.string as NSString
            let hebrew = text.rangeOfCharacter(from: CharacterSet(charactersIn: "\u{05D0}"..."\u{05EA}"))
            guard hebrew.location != NSNotFound else { continue }
            let style = string.attribute(.paragraphStyle, at: hebrew.location, effectiveRange: nil) as? NSParagraphStyle
            XCTAssertEqual(style?.baseWritingDirection ?? .natural, .natural, "\(block.content)")
        }
        XCTAssertEqual(seen.count, 4, "\(seen)")
    }
}
