import XCTest
import AppKit

/// A nested list never starts left of its parent's text (1.17, T5f): the
/// marker of a nested item starts at its level's indent, but never left of
/// the text of the item that owns it (`ListNesting.itemParent` →
/// `MarkdownRenderer.itemLineLayout(parent:)`) — `max(level indent, parent's
/// text x)`. Under a bullet the nested bullet keeps its place a little right
/// of the parent's text; under a list whose widest number reaches past the
/// next level's indent (`10.`, `100.`, a task box) it starts at the parent's
/// text instead of 7 pt left of it. Everything is measured on the drawn
/// glyphs of the string the measurer hands the view
/// (`MeasuredBlocks.converted`): view and measurer are one. GitHub nests the
/// lists one inside the other (`<li>a<ul><li>b</li></ul></li>`).
final class NestedListColumnTests: XCTestCase {

    private let theme = MarkdownTheme.cached(for: .light)

    private func parse(_ markdown: String, theme: MarkdownTheme? = nil, fontScale: CGFloat = 1) -> [MarkdownBlock] {
        MarkdownBlockParser(theme: theme ?? self.theme, fontScale: fontScale).parse(markdown)
    }

    /// Block `index`'s text as the measurer converts it for the view.
    private func converted(_ blocks: [MarkdownBlock], index: Int = 0, theme: MarkdownTheme? = nil,
                           fontScale: CGFloat = 1) throws -> NSAttributedString {
        let measured = BlockHeightMeasurer.measure(blocks: blocks, theme: theme ?? self.theme, fontScale: fontScale,
                                                   contentWidth: 4000, math: nil)
        return try XCTUnwrap(measured.converted[blocks[index].id])
    }

    /// An ordered list counting from 1 to `count` (one line per item), its
    /// first item `aaa` followed by the lines `nested`.
    private func list(to count: Int, nested: String) -> String {
        (["1. aaa", nested] + (2...max(2, count)).map { "\($0). item" }).joined(separator: "\n")
    }

    /// Where `needle`'s first character is drawn on paragraph `line` of
    /// `string` (its `occurrence`-th match there), laid out as the text views
    /// do (TextKit 1, no padding, one line per paragraph).
    private func x(_ needle: String, line: Int, occurrence: Int = 0, in string: NSAttributedString) throws -> CGFloat {
        let storage = NSTextStorage(attributedString: string)
        let manager = NSLayoutManager()
        let container = NSTextContainer(size: NSSize(width: 4000, height: 100_000))
        container.lineFragmentPadding = 0
        manager.addTextContainer(container)
        storage.addLayoutManager(manager)
        manager.ensureLayout(for: container)
        let text = string.string as NSString
        var ranges: [NSRange] = []
        text.enumerateSubstrings(in: NSRange(location: 0, length: text.length), options: .byParagraphs) { _, range, _, _ in
            ranges.append(range)
        }
        var search = ranges[line]
        var found = NSRange(location: NSNotFound, length: 0)
        for _ in 0...occurrence {
            found = text.range(of: needle, range: search)
            guard found.location != NSNotFound else { break }
            search = NSRange(location: NSMaxRange(found), length: NSMaxRange(ranges[line]) - NSMaxRange(found))
        }
        XCTAssertNotEqual(found.location, NSNotFound, "\(needle) on line \(line): \(text.substring(with: ranges[line]))")
        guard found.location != NSNotFound else { return -1 }
        let glyphs = manager.glyphRange(forCharacterRange: NSRange(location: found.location, length: 1),
                                        actualCharacterRange: nil)
        return manager.boundingRect(forGlyphRange: glyphs, in: container).minX
    }

    /// `string` as print draws it: SwiftUI `Text` ignores the paragraph
    /// style (constraints, "Lists: NSParagraphStyle exception"), so only the
    /// characters, fonts and kerns place the glyphs.
    private func printed(_ string: NSAttributedString) -> NSAttributedString {
        let copy = NSMutableAttributedString(attributedString: string)
        copy.removeAttribute(.paragraphStyle, range: NSRange(location: 0, length: copy.length))
        return copy
    }

    private func paragraphStyle(line: Int, in string: NSAttributedString) throws -> NSParagraphStyle {
        let text = string.string as NSString
        var starts: [Int] = []
        text.enumerateSubstrings(in: NSRange(location: 0, length: text.length), options: .byParagraphs) { _, range, _, _ in
            starts.append(range.location)
        }
        return try XCTUnwrap(string.attribute(.paragraphStyle, at: starts[line], effectiveRange: nil) as? NSParagraphStyle)
    }

    /// The body font's width of `string` at `scale`.
    private func width(_ string: String, scale: CGFloat = 1, theme: MarkdownTheme? = nil) -> CGFloat {
        (string as NSString).size(withAttributes: [.font: (theme ?? self.theme).fonts.appKit(size: 14 * scale)]).width
    }

    private struct Case {
        let markdown: String
        /// The parent's line and the first letters of its text.
        let parentLine: Int, parentText: String
        /// The nested line, its marker, and its level's indent spaces.
        let line: Int, marker: String, indent: String
        /// Whether the parent's text reaches past the indent here (the
        /// defect until 1.17): the marker then starts at the parent's text.
        let parentWins: Bool
    }

    /// Every kind of parent and child.
    private var cases: [Case] {
        let one = "    ", two = "        "
        return [
            // <ol><li>aaa<ul><li>bbb</li></ul></li><li>item</li>…</ol> (to 10, to 100, to 2)
            Case(markdown: list(to: 10, nested: "   - bbb"), parentLine: 0, parentText: "aaa", line: 1, marker: "•",
                 indent: one, parentWins: true),
            Case(markdown: list(to: 100, nested: "   - bbb"), parentLine: 0, parentText: "aaa", line: 1, marker: "•",
                 indent: one, parentWins: true),
            Case(markdown: list(to: 2, nested: "   - bbb"), parentLine: 0, parentText: "aaa", line: 1, marker: "•",
                 indent: one, parentWins: true),
            // <ul><li>aaa<ul><li>bbb</li></ul></li></ul>: the bullet keeps its place.
            Case(markdown: "- aaa\n  - bbb", parentLine: 0, parentText: "aaa", line: 1, marker: "•",
                 indent: one, parentWins: false),
            // Task lists, a task under a number, a number under a bullet.
            Case(markdown: "- [ ] aaa\n  - [ ] bbb", parentLine: 0, parentText: "aaa", line: 1, marker: "☐",
                 indent: one, parentWins: true),
            Case(markdown: list(to: 10, nested: "   - [x] bbb"), parentLine: 0, parentText: "aaa", line: 1, marker: "☑",
                 indent: one, parentWins: true),
            Case(markdown: "* aaa\n  1. bbb", parentLine: 0, parentText: "aaa", line: 1, marker: "1",
                 indent: one, parentWins: false),
            // Three levels: each marker against its own parent.
            Case(markdown: list(to: 10, nested: "   - bbb\n     1. ccc"), parentLine: 1, parentText: "bbb", line: 2,
                 marker: "1", indent: two, parentWins: true),
            Case(markdown: "- aaa\n  - bbb\n    - ccc", parentLine: 1, parentText: "bbb", line: 2, marker: "•",
                 indent: two, parentWins: false),
        ]
    }

    // MARK: - On screen

    func testANestedMarkerNeverStartsLeftOfItsParentsText() throws {
        for c in cases {
            let string = try converted(parse(c.markdown))
            let parent = try x(c.parentText, line: c.parentLine, in: string)
            let indent = 16 + width(c.indent)
            XCTAssertEqual(c.parentWins, parent > indent + 0.01, "the case is what it says: \(c.markdown.debugDescription)")
            XCTAssertEqual(try x(c.marker, line: c.line, in: string), max(indent, parent), accuracy: 0.01,
                           c.markdown.debugDescription)
        }
        // Where the defect was: 7 pt left of the parent's text, now on it.
        let wide = try converted(parse(list(to: 10, nested: "   - bbb")))
        XCTAssertGreaterThan(try x("aaa", line: 0, in: wide) - (16 + width("    ")), 5)
    }

    /// The nested item's text and its wrapped lines (the paragraph style's
    /// head indent) follow its marker; the first-line lead never goes
    /// negative. The characters stay what they were: copy and search read
    /// "    • bbb".
    func testTheNestedItemsTextAndWrappedLinesFollowItsMarker() throws {
        for c in cases {
            let string = try converted(parse(c.markdown))
            let markerX = try x(c.marker, line: c.line, in: string)
            let text = try x(c.markdown.contains("ccc") ? "ccc" : "bbb", line: c.line, in: string)
            XCTAssertGreaterThan(text, markerX, c.markdown.debugDescription)
            let style = try paragraphStyle(line: c.line, in: string)
            XCTAssertEqual(style.headIndent, text, accuracy: 0.01, c.markdown.debugDescription)
            XCTAssertGreaterThanOrEqual(style.firstLineHeadIndent, 0, c.markdown.debugDescription)
        }
        let string = try converted(parse(list(to: 10, nested: "   - bbb")))
        XCTAssertTrue(string.string.contains("\n    • bbb\n"), string.string)
    }

    /// A nested ORDERED list under a wide parent starts at the parent's text
    /// and keeps its own hang on top of it: its widest number starts there,
    /// the narrower ones are pushed right, every period and text in one
    /// column. GitHub: `<ol><li>aaa<ol><li>n1</li>…<li>n10</li></ol></li>…</ol>`.
    func testANestedOrderedListKeepsItsOwnHangFromItsParentsText() throws {
        let nested = (1...10).map { "   \($0). n\($0)" }.joined(separator: "\n")
        let string = try converted(parse(list(to: 10, nested: nested)))
        let parentText = try x("aaa", line: 0, in: string)
        XCTAssertEqual(try x("1", line: 10, in: string), parentText, accuracy: 0.01, "the widest, 10.")
        XCTAssertGreaterThan(try x("1", line: 1, in: string), parentText + 1, "1. pushed right")
        let period = try x(".", line: 10, in: string)
        let text = try x("n", line: 10, in: string)
        for line in 1...9 {
            XCTAssertEqual(try x(".", line: line, in: string), period, accuracy: 0.01, "line \(line)")
            XCTAssertEqual(try x("n", line: line, in: string), text, accuracy: 0.01, "line \(line)")
        }
    }

    /// Markers nested on one line (T5a) follow the same rule against the
    /// marker before them, so they and the items below them share one
    /// column, under a wide parent too: the inner marker of `1. - aaa` and
    /// the next `- bbb` both start at the outer item's text in a list
    /// reaching 10 (until 1.17 the inner one stood half a space left of it,
    /// the one below 7 pt left), and both at the level's indent under a
    /// bullet. Three levels on one line too.
    func testMarkersNestedOnALineLineUpWithTheItemsBelow() throws {
        let wide = list(to: 10, nested: "   - bbb").replacingOccurrences(of: "1. aaa", with: "1. - aaa")
        for markdown in [wide, "- - aaa\n  - bbb", "1. - aaa\n   - bbb"] {
            let string = try converted(parse(markdown))
            let inner = try x("•", line: 0, occurrence: markdown.hasPrefix("- -") ? 1 : 0, in: string)
            XCTAssertEqual(try x("•", line: 1, in: string), inner, accuracy: 0.01, markdown.debugDescription)
            XCTAssertEqual(try x("bbb", line: 1, in: string), try x("aaa", line: 0, in: string), accuracy: 0.01,
                           markdown.debugDescription)
        }
        // In the list reaching 10 the inner marker is at the outer item's
        // text; under a bullet at the level's indent, right of it.
        let tenOuter = try converted(parse(list(to: 10, nested: "   - bbb")))
        XCTAssertEqual(try x("•", line: 0, in: try converted(parse(wide))), try x("aaa", line: 0, in: tenOuter),
                       accuracy: 0.01)
        let bullets = try converted(parse("- - aaa"))
        XCTAssertEqual(try x("•", line: 0, occurrence: 1, in: bullets), 16 + width("    "), accuracy: 0.01)
        // Three levels on one line and the item below the innermost.
        let three = (["10. - - aaa", "      - bbb"] + (11...12).map { "\($0). item" }).joined(separator: "\n")
        let string = try converted(parse(three))
        XCTAssertEqual(try x("•", line: 1, in: string), try x("•", line: 0, occurrence: 1, in: string), accuracy: 0.01)
        XCTAssertEqual(try x("bbb", line: 1, in: string), try x("aaa", line: 0, in: string), accuracy: 0.01)
    }

    /// At another zoom and in another body font the rule holds the same: the
    /// widths come from the renderer's own font at its own scale. The font is
    /// found by its metrics (a bullet narrower or wider than the system
    /// font's by half a point), never by name (constraint 28).
    func testTheRuleHoldsAtEveryZoomAndInAnotherFont() throws {
        for scale: CGFloat in [0.7, 2, 3] {
            for c in cases {
                let string = try converted(parse(c.markdown, fontScale: scale), fontScale: scale)
                let parent = try x(c.parentText, line: c.parentLine, in: string)
                XCTAssertEqual(try x(c.marker, line: c.line, in: string),
                               max(16 * scale + width(c.indent, scale: scale), parent), accuracy: 0.01,
                               "\(scale)× \(c.markdown.debugDescription)")
            }
        }
        let needed = CharacterSet(charactersIn: "•☐☑0123456789. abcin")
        let other = NSFontManager.shared.availableFontFamilies.sorted().lazy.compactMap { family -> MarkdownTheme? in
            guard let font = NSFontManager.shared.font(withFamily: family, traits: [], weight: 5, size: 14),
                  font.coveredCharacterSet.isSuperset(of: needed) else { return nil }
            let custom = self.theme.resolvingFonts(defaults: DocumentFonts(body: family))
            return abs(self.width("• ", theme: custom) - self.width("• ")) > 0.5 ? custom : nil
        }.first
        guard let other else { throw XCTSkip("no installed family with other bullet metrics") }
        for c in cases {
            let string = try converted(parse(c.markdown, theme: other), theme: other)
            let parent = try x(c.parentText, line: c.parentLine, in: string)
            XCTAssertEqual(try x(c.marker, line: c.line, in: string), max(16 + width(c.indent, theme: other), parent),
                           accuracy: 0.01, c.markdown.debugDescription)
        }
    }

    // MARK: - The level is the depth in the nesting

    /// The text of each paragraph (line) of block `index`, as copy and print read it.
    private func lines(_ markdown: String, index: Int = 0) throws -> [String] {
        try converted(parse(markdown), index: index).string.components(separatedBy: "\n").filter { !$0.isEmpty }
    }

    /// A nested list's level is its DEPTH in the nesting (`ListNesting`:
    /// who owns it), never its indentation over two. Under `10.` a nested
    /// list has to be indented four columns (CommonMark: the item's
    /// content), which counted as level 2 until 1.17: it sat 8 pt right of
    /// the lists under `1.`–`9.` (three columns, level 1). Now every nested
    /// list under the run starts at one x — the parent's text, which is past
    /// the level-1 indent — and prints with one indent unit.
    func testEveryNestedListUnderOneRunStartsAtOneX() throws {
        let markdown = ((1...8).map { "\($0). step" }
                        + ["9. nine", "   - under nine", "10. ten", "    - under ten", "    1. numbered"])
            .joined(separator: "\n")
        let string = try converted(parse(markdown))
        let nine = try x("•", line: 9, in: string)
        XCTAssertEqual(try x("•", line: 11, in: string), nine, accuracy: 0.01)
        XCTAssertEqual(nine, try x("nine", line: 8, in: string), accuracy: 0.01, "at the parent's text")
        XCTAssertEqual(try x("1", line: 12, in: string), nine, accuracy: 0.01, "a nested number too")
        let text = string.string.components(separatedBy: "\n")
        XCTAssertEqual(text[11], "    • under ten", "one indent unit in the characters (print, copy)")
        XCTAssertEqual(text[12], "    1. numbered")
    }

    /// Four-space indents (a common style, and Python-Markdown's rule) draw
    /// as two-space ones: the same depth, the same x, the same characters.
    /// Until 1.17 every level indented twice. A list that starts indented
    /// at the top is a list at the margin (GitHub).
    func testTheIndentWidthInTheSourceDoesNotMoveALevel() throws {
        let two = "- a\n  - b\n    - c\n- d"
        let four = "- a\n    - b\n        - c\n- d"
        let twoString = try converted(parse(two)), fourString = try converted(parse(four))
        for line in 0...3 {
            XCTAssertEqual(try x("•", line: line, in: fourString), try x("•", line: line, in: twoString),
                           accuracy: 0.01, "line \(line)")
        }
        XCTAssertEqual(try lines(four), try lines(two))
        XCTAssertEqual(try lines("1. a\n    - b\n2. c"), try lines("1. a\n   - b\n2. c"))
        // Markers nested on a line: each one level deeper than the one before
        // it, the item below in the inner list under the inner marker.
        let twoOnALine = try converted(parse("- a\n  - - b\n    - c"))
        let fourOnALine = try converted(parse("- a\n    - - b\n      - c"))
        for (line, occurrence) in [(1, 0), (1, 1), (2, 0)] {
            XCTAssertEqual(try x("•", line: line, occurrence: occurrence, in: fourOnALine),
                           try x("•", line: line, occurrence: occurrence, in: twoOnALine),
                           accuracy: 0.01, "line \(line) bullet \(occurrence)")
        }
        XCTAssertEqual(try x("•", line: 2, in: fourOnALine), try x("•", line: 1, occurrence: 1, in: fourOnALine),
                       accuracy: 0.01)
        let indented = try converted(parse("  - a\n  - b")), margin = try converted(parse("- a\n- b"))
        XCTAssertEqual(try x("•", line: 1, in: indented), try x("•", line: 1, in: margin), accuracy: 0.01)
        XCTAssertEqual(try lines("  - a\n  - b"), ["• a", "• b"])
    }

    /// Siblings of one nested list are one list whatever their indents:
    /// `1. a⏎   1. x⏎    1. y` is `<ol><li>a<ol><li>x</li><li>y</li></ol></li></ol>`
    /// on GitHub (y is not inside x: its indent is short of x's text), so y
    /// counts on (until 1.17, three and four columns were two levels and y
    /// started a list of its own at 1).
    func testSiblingsWithDifferentIndentsAreOneList() throws {
        XCTAssertEqual(try lines("1. a\n   1. x\n    1. y"), ["1. a", "    1. x", "    2. y"])
        // A later paragraph of the inner item keeps that list counting.
        let blocks = parse("10. a\n    1. x\n\n       para\n\n    1. y")
        XCTAssertTrue(try lines("10. a\n    1. x\n\n       para\n\n    1. y", index: blocks.count - 1)
                        .contains("    2. y"))
        // A paragraph of the OUTER item ends the inner list, however far the
        // outer item is indented: <ol><li><p>a</p><ol><li>x</li></ol><p>para</p><ol><li>y</li></ol></li></ol>
        let outer = "  1. a\n     1. x\n\n     para\n\n     1. y"
        XCTAssertTrue(try lines(outer, index: parse(outer).count - 1).contains("    1. y"))
    }

    /// An item line is drawn nested under the nearest open item whose marker
    /// starts at least two columns to its left, whatever that marker's width
    /// (`ListNesting.itemDepth`): a bullet two spaces under `1.`, or two or
    /// three under `10.`, is a sub-list as QuickMD always showed it, and the
    /// numbers count on past it. GitHub ends the list there (the bullet is
    /// short of the item's text) — a deviation kept on purpose: it is one of
    /// the most common ways a nested list is written. Its marker starts at
    /// its parent's text (T5f), as the lists under `9.` do.
    func testABulletTwoColumnsUnderANumberIsNestedUnderIt() throws {
        XCTAssertEqual(try lines("1. a\n  - x\n1. b"), ["1. a", "    • x", "2. b"])
        let markdown = ((1...8).map { "\($0). step" }
                        + ["9. nine", "   - three under nine", "10. ten", "  - two under ten",
                           "11. eleven", "    - four under eleven", "12. twelve", "   1. three under twelve"])
            .joined(separator: "\n")
        let string = try converted(parse(markdown))
        let nine = try x("•", line: 9, in: string)
        XCTAssertEqual(nine, try x("nine", line: 8, in: string), accuracy: 0.01, "at the parent's text")
        XCTAssertEqual(try x("•", line: 11, in: string), nine, accuracy: 0.01, "two columns under 10.")
        // (The characters reach the parent's printed text through a kern on
        // the indent spaces, as wide as the parent's own marker — `9. ` and
        // `11. ` differ — and the first-line lead takes it back: TextKit
        // places the two bullets within 0.03 pt.)
        XCTAssertEqual(try x("•", line: 13, in: string), nine, accuracy: 0.05, "four columns under 11.")
        XCTAssertEqual(try x("1", line: 15, in: string), nine, accuracy: 0.01, "a number three columns under 12.")
        let text = string.string.components(separatedBy: "\n")
        XCTAssertEqual(Array(text[10...15]), ["10. ten", "    • two under ten", "11. eleven", "    • four under eleven",
                                              "12. twelve", "    1. three under twelve"])
    }

    /// What is written under such a bullet, indented to ITS text, is its own
    /// (`ListNesting`: content columns, unchanged): a paragraph and a code
    /// block start at the bullet's text, and the numbered list counts on
    /// past them.
    func testABlockUnderABulletNestedTwoColumnsUnderANumberIsItsOwn() throws {
        let blocks = parse("1. a\n  - x\n\n    para under x\n\n    ```\n    code\n    ```\n\n1. b")
        let list = try converted(blocks)
        let bulletText = try paragraphStyle(line: 1, in: list).headIndent
        XCTAssertEqual(bulletText, try x("x", line: 1, in: list), accuracy: 0.01)
        let para = try XCTUnwrap(blocks.indices.first { (try? converted(blocks, index: $0))?.string
                                                            .contains("para under x") == true })
        XCTAssertEqual(try paragraphStyle(line: 0, in: converted(blocks, index: para)).headIndent, bulletText,
                       accuracy: 0.01)
        let code = try XCTUnwrap(blocks.firstIndex { if case .codeBlock = $0.content { return true }; return false })
        XCTAssertEqual(blocks[code].listIndent, bulletText, accuracy: 0.01)
        let counted = "1. a\n  - x\n\n    para under x\n\n1. b"
        XCTAssertEqual(try lines(counted, index: parse(counted).count - 1), ["2. b"])
    }

    /// What ends an item for what it owns ends it for the item lines after
    /// it too: a paragraph at the margin (`<ul><li>a</li></ul><p>para</p><ul><li>b</li></ul>`)
    /// and a blank line after an empty item (`<ul><li></li><li><p>b</p></li></ul>`)
    /// leave `  - b` at the top, not drawn under `a` or the empty item.
    func testAParagraphOrAnEmptyItemEndsTheNesting() throws {
        for markdown in ["- a\n\npara\n\n  - b", "-\n\n  - b", "1. a\n  - x\n\npara\n\n  - b"] {
            XCTAssertEqual(try lines(markdown, index: parse(markdown).count - 1), ["• b"], markdown.debugDescription)
        }
    }

    /// `- a⏎ - b⏎  - c` (zero, one and two spaces): three siblings. `b`
    /// is one column right of `a`, so it is `a`'s sibling and `a` is over;
    /// `c` is one column right of `b`, the nearest open item, so it is `b`'s
    /// sibling too — every one-column step reads alike (GitHub agrees:
    /// `<ul><li>a</li><li>b</li><li>c</li></ul>`). Until 1.17 `c` (two
    /// columns: level 1) was drawn nested under `b`.
    func testOneColumnStepsAreSiblings() throws {
        let string = try converted(parse("- a\n - b\n  - c"))
        XCTAssertEqual(string.string.components(separatedBy: "\n").filter { !$0.isEmpty }, ["• a", "• b", "• c"])
        XCTAssertEqual(try x("•", line: 2, in: string), try x("•", line: 0, in: string), accuracy: 0.01)
    }

    // MARK: - Blocks under a nested item

    /// A block under a nested item reads that item's column (`listItemColumn`
    /// through `ownedItem`, T4): it starts where the nested item's text is
    /// drawn, under a wide parent too; so does a later paragraph of it.
    func testABlockUnderANestedItemStartsAtItsText() throws {
        let markdown = list(to: 10, nested: "   - bbb\n\n     > quote\n\n     ```\n     code\n     ```\n")
        let blocks = parse(markdown)
        XCTAssertEqual(blocks.map { String($0.id.prefix(while: { $0 != "-" })) }, ["text", "blockquote", "code", "text"])
        let string = try converted(blocks)
        let text = try x("bbb", line: 1, in: string)
        XCTAssertEqual(blocks[1].listIndent, text, accuracy: 0.01)
        XCTAssertEqual(blocks[2].listIndent, text, accuracy: 0.01)
        XCTAssertEqual(text, try x("aaa", line: 0, in: string) + width("• "), accuracy: 0.01,
                       "the nested text: its bullet at the parent's text")
        let paragraph = parse(list(to: 10, nested: "   - bbb\n\n     para\n"))
        XCTAssertEqual(try paragraphStyle(line: 0, in: try converted(paragraph, index: 1)).headIndent, text,
                       accuracy: 0.01)
    }

    // MARK: - Print

    /// Print draws the characters, fonts and kerns only (no paragraph
    /// style, so no gutter and no hangs): the same rule holds against the
    /// parent's text as print draws it, at every depth — the way past the
    /// indent is a kern on the last indent space, which is never negative.
    func testPrintKeepsTheNestedMarkerOffItsParentsTextToo() throws {
        for c in cases {
            let string = printed(try converted(parse(c.markdown)))
            let parent = try x(c.parentText, line: c.parentLine, in: string)
            XCTAssertEqual(try x(c.marker, line: c.line, in: string), max(width(c.indent), parent), accuracy: 0.01,
                           c.markdown.debugDescription)
        }
        // Print's own parse (light, 1.0) gives the same; a task's box is
        // wider than the indent, so the numbers under it start at its text.
        let printParse = MarkdownBlockParser(colorScheme: .light).parse("- [ ] aaa\n  1. bbb\n  2. ccc")
        let string = printed(try converted(printParse))
        XCTAssertEqual(try x("1", line: 1, in: string), try x("aaa", line: 0, in: string), accuracy: 0.01)
    }

    // MARK: - One tree (T5j)

    /// The block whose drawn string contains `needle`, and the paragraph
    /// (line) of it that does.
    private func find(_ needle: String, in blocks: [MarkdownBlock]) throws -> (block: Int, line: Int) {
        for index in blocks.indices {
            guard let string = try? converted(blocks, index: index) else { continue }
            let lines = string.string.components(separatedBy: "\n")
            if let line = lines.firstIndex(where: { $0.contains(needle) }) { return (index, line) }
        }
        XCTFail("\(needle) is drawn nowhere")
        return (0, 0)
    }

    /// ONE tree for whom an item line is drawn under and who owns what
    /// follows (`ListNesting.items`, T5j). `  - x` two columns under `1.`
    /// (short of its text) has always been drawn nested under it, so `1.`
    /// is still open for what follows at ITS text: a paragraph, a rule, a
    /// code block there are `1.`'s — at its text — and `1. b` after them is
    /// the run's second item. Until 1.17 the ownership tree (CommonMark's
    /// content columns) had closed `1.` at `  - x`: they fell to the margin
    /// and `1. b` started a list of its own. GitHub ends the list at
    /// `  - x` (CommonMark), which QuickMD's drawing never did.
    func testWhatFollowsANestedItemAtTheParentsTextIsTheParents() throws {
        for (block, needle) in [("   para", "para"), ("   ---", "────"), ("   ```\n   code\n   ```", "")] {
            let markdown = "1. a\n  - x\n\n\(block)\n\n1. b"
            let blocks = parse(markdown)
            let list = try converted(blocks)
            let parentText = try paragraphStyle(line: 0, in: list).headIndent
            XCTAssertEqual(parentText, try x("a", line: 0, in: list), accuracy: 0.01)
            if needle.isEmpty {
                let code = try XCTUnwrap(blocks.firstIndex { if case .codeBlock = $0.content { return true }; return false })
                XCTAssertEqual(blocks[code].listIndent, parentText, accuracy: 0.01, markdown.debugDescription)
            } else {
                let at = try find(needle, in: blocks)
                XCTAssertEqual(try paragraphStyle(line: at.line, in: converted(blocks, index: at.block)).headIndent,
                               parentText, accuracy: 0.01, markdown.debugDescription)
            }
            XCTAssertEqual(try lines(markdown, index: blocks.count - 1).last, "2. b", markdown.debugDescription)
        }
    }

    /// The same under `10.` (a nested item three columns in, short of its
    /// text at four) and under a bullet with a wide gap (`-   a`: text at
    /// four; `   - b` three columns in): the code block stands at the
    /// parent's text, the paragraph too.
    func testUnderAWideParentTheBlockIsTheParentsToo() throws {
        let ten = "9. nine\n10. a\n   - x\n\n    ```\n    code\n    ```\n11. b"
        let blocks = parse(ten)
        let list = try converted(blocks)
        let code = try XCTUnwrap(blocks.firstIndex { if case .codeBlock = $0.content { return true }; return false })
        XCTAssertEqual(blocks[code].listIndent, try paragraphStyle(line: 1, in: list).headIndent, accuracy: 0.01)
        XCTAssertEqual(try lines(ten, index: blocks.count - 1).last, "11. b")

        let wide = parse("-   a\n   - b\n\n    para")
        let bullet = try converted(wide)
        let at = try find("para", in: wide)
        XCTAssertEqual(try paragraphStyle(line: at.line, in: converted(wide, index: at.block)).headIndent,
                       try paragraphStyle(line: 0, in: bullet).headIndent, accuracy: 0.01)
    }

    /// A reference definition there is the item's too, read alike by the
    /// definitions pre-pass and the block loop (both a `ListNesting`): it
    /// is taken out and its link works; no line of it is drawn.
    func testADefinitionUnderTheParentIsTakenOutAndWorks() throws {
        let markdown = "1. a\n  - x\n\n   [x]: https://example.com/x\n\n   see [x]\n\n1. b"
        let blocks = parse(markdown)
        let all = try blocks.indices.map { try converted(blocks, index: $0) }
        XCTAssertFalse(all.contains { $0.string.contains("https://") || $0.string.contains("[x]") },
                       all.map(\.string).description)
        let at = try find("see x", in: blocks)
        let string = all[at.block]
        let link = (string.string as NSString).range(of: "see x").location + 4
        XCTAssertNotNil(string.attribute(.link, at: link, effectiveRange: nil))
        XCTAssertEqual(try paragraphStyle(line: at.line, in: string).headIndent,
                       try paragraphStyle(line: 0, in: all[0]).headIndent, accuracy: 0.01)
        XCTAssertEqual(try lines(markdown, index: blocks.count - 1).last, "2. b")
    }

    // MARK: - Cost

    /// The parents are placed in one walk down the document (a parent's line
    /// comes first; each item line laid out once): linear in the items, for
    /// many nested items under wide numbers and for long chains of levels.
    func testNestedListsArePlacedInLinearTime() {
        let parser = MarkdownBlockParser(theme: theme)
        let wide = CostScaling.compare(small: 150, limit: 24) { n in
            let markdown = (1...n).map { "\($0 + 8). item\n    - nested\n      - deeper" }.joined(separator: "\n")
            return { _ = parser.parse(markdown) }
        }
        XCTAssertLessThanOrEqual(wide.ratio, 24, "\(wide) (quadratic would be ~64×)")
        let chains = CostScaling.compare(small: 30, limit: 24) { n in
            let chain = (0..<12).map { String(repeating: "  ", count: $0) + "- level \($0)" }.joined(separator: "\n")
            let markdown = Array(repeating: chain, count: n).joined(separator: "\n\npara\n\n")
            return { _ = parser.parse(markdown) }
        }
        XCTAssertLessThanOrEqual(chains.ratio, 24, "\(chains) (quadratic would be ~64×)")
    }
}
