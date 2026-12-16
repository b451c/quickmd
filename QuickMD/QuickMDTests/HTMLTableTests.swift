//
//  HTMLTableTests.swift
//  QuickMDTests
//
//  HTML tables read as LAYOUT (#68 T9, the owner's O7): READMEs lay their
//  screenshots out with `<table><tr><td><img …></td>`. No grid, no borders,
//  no spans: the tags vanish, every cell's text is drawn in reading order,
//  a row of picture cells is one picture row, a cell's `align` places what
//  it holds.
//

import XCTest
import SwiftUI
import AppKit

/// Pins compare ROLES — kinds, the characters drawn, the pictures of a row
/// and how they are separated, where a block is lined up — never fonts or
/// colours. Each has a negative control: the same content where the rule
/// does not apply, read as before.
final class HTMLTableTests: XCTestCase {

    private let theme = MarkdownTheme.cached(for: .light)

    private func parse(_ markdown: String) -> [MarkdownBlock] {
        MarkdownBlockParser(theme: theme).parse(markdown)
    }

    /// Each block by its role: "text \"…\"" (the characters drawn), "row
    /// a.png b.png/c.png" (a space between pictures, "/" a line break, "·"
    /// touching), "img a.png", "h2 Title", "table [a]|[b]", "quote \"…\"",
    /// any other kind by name; then " @C" / " @R" where it is DRAWN centred
    /// or at the right (a text's paragraph style, a picture's or a row's
    /// `drawnAlignment`), " @indent" in a list item, " @container" in a
    /// `<details>` body.
    private func roles(_ markdown: String) -> [String] {
        let renderer = MarkdownRenderer(theme: theme)
        return parse(markdown).map { block in
            var role: String
            var side = Self.label(block.drawnAlignment)
            switch block.content {
            case .text(let text):
                role = "text \"\(String(text.characters))\""
                side = Self.drawnSide(text)
            case .image(let url, _, _, _): role = "img \(url)"
            case .imageRow(let images):
                role = "row " + images.enumerated().map { number, image in
                    guard number > 0 else { return image.url }
                    switch image.separator {
                    case .none: return "·" + image.url
                    case .space: return " " + image.url
                    case .lineBreak: return "/" + image.url
                    }
                }.joined()
            case .heading(let level, let title, _): role = "h\(level) \(title)"
            case .table(let headers, let rows, _, _):
                role = "table " + (headers + rows.flatMap { $0 })
                    .map { "[\(String(renderer.renderInline($0).characters))]" }.joined(separator: "|")
            case .blockquote(let body, _):
                role = "quote \"\(String(renderer.renderQuotedBody(body).characters))\""
            case .alert(_, let body):
                role = "alert \"\(String(renderer.renderQuotedBody(body).characters))\""
            default: role = String(String(describing: block.content).prefix { $0 != "(" })
            }
            return role + side + (block.listIndent != 0 ? " @indent" : "") + (block.container != nil ? " @container" : "")
        }
    }

    /// The characters each text block draws, other kinds left out.
    private func texts(_ markdown: String) -> [String] {
        parse(markdown).compactMap { block in
            guard case .text(let text) = block.content else { return nil }
            return String(text.characters)
        }
    }

    private static func label(_ alignment: MarkdownBlock.Alignment) -> String {
        switch alignment {
        case .natural: return ""
        case .center: return " @C"
        case .right: return " @R"
        }
    }

    /// Where a text block's first paragraph is drawn: its paragraph style.
    private static func drawnSide(_ text: AttributedString) -> String {
        guard let string = try? NSAttributedString(text, including: \.appKit), string.length > 0 else { return "" }
        switch (string.attribute(.paragraphStyle, at: 0, effectiveRange: nil) as? NSParagraphStyle)?.alignment {
        case .center?: return " @C"
        case .right?: return " @R"
        default: return ""
        }
    }

    /// The README's own "Screenshots" table (README.md, 1.17), cut to its
    /// first two rows.
    static let readmeScreenshots = """
        <div align="center">
        <table>
        <tr>
        <td><img src="QuickMD/Screenshots/screenshot-1.png" width="400" alt="Light Mode (GitHub theme)"></td>
        <td><img src="QuickMD/Screenshots/screenshot-2.png" width="400" alt="Dark Mode (Dracula theme)"></td>
        </tr>
        <tr>
        <td align="center"><em>Light Mode (GitHub theme)</em></td>
        <td align="center"><em>Dark Mode (Dracula theme)</em></td>
        </tr>
        </table>
        </div>
        """

    // MARK: - 1. The tags vanish and nothing is lost

    /// A line of table tags is never drawn, whatever its attributes, case
    /// or indentation (up to three spaces, as `<div>`'s), with a blank line
    /// around it or right between two paragraphs. The control: a name that
    /// only starts like a table tag is no layout tag, and its line is the
    /// text it was.
    func testTableTagLinesNeverShow() {
        let lines = ["<table>", "</table>", "<TABLE border=\"1\" width='100%'>", "  <tr class=\"row\">", "   </tr>",
                     "<thead>", "</thead>", "<tbody>", "</TBody>", "<tfoot>", "</tfoot>", "<th scope=\"col\">", "</th>",
                     "<td>", "</td>", "<td valign=\"top\" width=\"50%\">", "<tr><td>", "</td></tr>",
                     "</td></tr></table>", "<Table>\t<TR>", "<td\nwidth=\"50%\">"]
        for line in lines {
            XCTAssertEqual(roles("a\n\n\(line)\n\nb"), ["text \"a\"", "text \"b\""], line)
            XCTAssertEqual(texts("a\n\(line)\n\nb"), ["a", "b"], line)
            XCTAssertEqual(texts("a\n\n\(line)\nb"), ["a", "b"], line)
        }
        for line in ["<tabler>", "<trx>", "<tdx>", "<thumb>"] {
            XCTAssertEqual(texts("a\n\n\(line)\n\nb"), ["a", line, "b"], line)
        }
    }

    /// Every cell's text is drawn, cell by cell and row by row, each cell
    /// its own paragraph: one line per table, per row, per cell, or the
    /// cell's text on lines of its own. Inline markup inside a cell is
    /// kept. The control: two texts in `<div>`s on ONE line are one text
    /// (a layout line's text is the whole line, K12): only table tags cut
    /// a line into cells.
    func testEveryCellIsItsOwnParagraphInReadingOrder() {
        let shapes = [
            "<table><tr><td>A</td><td>B</td></tr><tr><td>C</td><td>D</td></tr></table>",
            "<table>\n<tr><td>A</td><td>B</td></tr>\n<tr><td>C</td><td>D</td></tr>\n</table>",
            "<table>\n<tr>\n<td>A</td>\n<td>B</td>\n</tr>\n<tr>\n<td>C</td>\n<td>D</td>\n</tr>\n</table>",
            "<table>\n  <tr>\n    <td>\n      A\n    </td>\n    <td>\n      B\n    </td>\n  </tr>\n"
                + "  <tr>\n    <td>\n      C\n    </td>\n    <td>D</td>\n  </tr>\n</table>",
        ]
        for markdown in shapes {
            XCTAssertEqual(roles(markdown), ["text \"A\"", "text \"B\"", "text \"C\"", "text \"D\""], markdown)
        }
        let marked = parse("<table><tr><td><b>bold</b> and <a href=\"https://x.example\">a link</a></td></tr></table>")
        guard case .text(let text)? = marked.first?.content else { return XCTFail("no text") }
        XCTAssertEqual(String(text.characters), "bold and a link")
        XCTAssertEqual(text.runs.compactMap(\.link).map(\.absoluteString), ["https://x.example"])
        // The control.
        XCTAssertEqual(texts("<div>A</div><div>B</div>"), ["AB"])
    }

    /// A table tag inside text (a cell's later line, a quote, a list item's
    /// text) draws nothing, alone or paired, and a run of them between two
    /// visible characters draws one space: cells never run together. Code
    /// keeps them as written. The control: `<span>` pairs draw nothing and
    /// no space.
    func testATableTagInTextDrawsNothingAndKeepsCellsApart() {
        XCTAssertEqual(texts("A</td><td>B"), ["A B"])
        XCTAssertEqual(texts("x <td>y"), ["x y"])
        XCTAssertEqual(texts("x </td> <td> y"), ["x y"])
        XCTAssertEqual(texts("x<td>"), ["x"])
        XCTAssertEqual(texts("x </td></tr>"), ["x"])
        XCTAssertEqual(roles("> <table><tr><td>quoted</td><td>cell</td></tr></table>"), ["quote \"quoted cell\""])
        XCTAssertEqual(roles("> [!NOTE]\n> <table><tr><td>al</td><td>ert</td></tr></table>"), ["alert \"al ert\""])
        XCTAssertTrue(texts("- <table><tr><td>item</td><td>cell</td></tr></table>").first?.hasSuffix("item cell") == true)
        XCTAssertEqual(texts("Inline `<td>x</td>` code."), ["Inline <td>x</td> code."])
        XCTAssertEqual(ToCEntry.entries(of: parse("Title</td>\n---")).map { $0.shownTitle(renderer: MarkdownRenderer(theme: theme)) },
                       ["Title"])
        XCTAssertEqual(roles("```\n<table><tr><td>x</td></tr></table>\n```").first?.hasPrefix("codeBlock") ?? false, true)
        // The control.
        XCTAssertEqual(texts("<span>a</span><span>b</span>"), ["ab"])
        XCTAssertEqual(texts("a<span></span>b"), ["ab"])
    }

    /// HTML lets `</td>` and `</tr>` be left out: the next cell or row ends
    /// the open one, so a cell's alignment never reaches the next cell or
    /// row. A row's alignment reaches its cells. The control: a `<div>`
    /// opener closes nothing — the inner one is still inside the right one.
    func testAnOmittedEndTagNeverCarriesACellsAlignmentOn() {
        XCTAssertEqual(roles("<table>\n<tr>\n<td align=\"right\">one\n<td>two\n<tr>\n<td align=\"center\">three\n"
                             + "<tr>\n<td>four\n</table>\nafter"),
                       ["text \"one\" @R", "text \"two\"", "text \"three\" @C", "text \"four\"", "text \"after\""])
        XCTAssertEqual(roles("<table>\n<tr align=\"right\">\n<td>one\n<td>two\n</table>"),
                       ["text \"one\" @R", "text \"two\" @R"])
        XCTAssertEqual(roles("<table>\n<thead align=\"center\">\n<tr><th>H</th></tr>\n<tbody>\n<tr><td>b</td></tr>\n</table>"),
                       ["text \"H\" @C", "text \"b\""])
        // The control.
        XCTAssertEqual(roles("<div align=\"right\">\none\n<div>\ntwo\n</div>\n</div>"),
                       ["text \"one\" @R", "text \"two\" @R"])
    }

    /// The stack itself: a cell opener closes the open cell of its row and
    /// nothing above the row; a row opener the open row of its table; a
    /// section opener the open section. A nearer bound stops each: a cell
    /// of a NESTED table never closes the outer cell.
    func testImpliedEndsCloseOnlyWhatTheyBound() {
        func tag(_ name: String, _ alignment: MarkdownBlock.Alignment? = nil, closing: Bool = false)
            -> HTMLBlockSyntax.LayoutTag {
            HTMLBlockSyntax.LayoutTag(name: name, isClosing: closing, alignment: alignment)
        }
        var stack = LayoutStack()
        stack.apply(tag("div", .center))
        stack.apply(tag("table"))
        stack.apply(tag("tr", .right))
        stack.apply(tag("td", .center))
        XCTAssertEqual(stack.alignment, .center)
        stack.apply(tag("td"))
        XCTAssertEqual(stack.alignment, .right, "the cell is closed, the row's alignment holds")
        stack.apply(tag("tr"))
        XCTAssertEqual(stack.alignment, .center, "the row is closed, the div's alignment holds")
        stack.apply(tag("td", .right))
        stack.apply(tag("table"))
        stack.apply(tag("tr"))
        stack.apply(tag("td"))
        XCTAssertEqual(stack.alignment, .right, "a nested table's cell: the outer cell stays open")
        stack.apply(tag("table", closing: true))
        XCTAssertEqual(stack.alignment, .right)
        stack.apply(tag("table", closing: true))
        XCTAssertEqual(stack.alignment, .center)
        stack.apply(tag("div", closing: true))
        XCTAssertEqual(stack.alignment, .natural)
        // The control: a `<div>` opener closes nothing.
        var divs = LayoutStack()
        divs.apply(tag("div", .right))
        divs.apply(tag("div"))
        XCTAssertEqual(divs.alignment, .right)
    }

    // MARK: - 2. Picture rows

    /// The README's grid: each row of picture cells is ONE picture row, with
    /// each picture's width and alt, lined up as its `<div align="center">`
    /// says; the caption cells are centred paragraphs, one under another.
    /// The control: the same pictures in `<p>` lines are separate pictures
    /// (only a table row joins lines).
    func testAReadmeRowOfPictureCellsIsOnePictureRow() {
        XCTAssertEqual(roles(Self.readmeScreenshots),
                       ["row QuickMD/Screenshots/screenshot-1.png QuickMD/Screenshots/screenshot-2.png @C",
                        "text \"Light Mode (GitHub theme)\" @C", "text \"Dark Mode (Dracula theme)\" @C"])
        guard case .imageRow(let images)? = parse(Self.readmeScreenshots).first?.content else {
            return XCTFail("no row")
        }
        XCTAssertEqual(images.map(\.width), [.points(400), .points(400)])
        XCTAssertEqual(images.map(\.alt), ["Light Mode (GitHub theme)", "Dark Mode (Dracula theme)"])
        // The control.
        XCTAssertEqual(roles("<p><img src=\"a.png\"></p>\n<p><img src=\"b.png\"></p>"), ["img a.png", "img b.png"])
    }

    /// Every way a row of picture cells is written is one row: a cell per
    /// line, the whole row on one line, a cell's tags on lines of their own
    /// around the picture, an `<a href>` around a picture (the link
    /// carried), `</td>` left out. One picture alone is a picture. The
    /// control: two picture lines with a blank line between and no cell
    /// around them are two pictures.
    func testEveryShapeOfAPictureRowIsOneRow() {
        let shapes = [
            "<table>\n<tr>\n<td><img src=\"a.png\"></td>\n<td><img src=\"b.png\"></td>\n</tr>\n</table>",
            "<table><tr><td><img src=\"a.png\"></td><td><img src=\"b.png\"></td></tr></table>",
            "<table>\n  <tr>\n    <td>\n      <img src=\"a.png\">\n    </td>\n    <td>\n      <img src=\"b.png\">\n"
                + "    </td>\n  </tr>\n</table>",
            "<table>\n<tr>\n<td><img src=\"a.png\">\n<td><img src=\"b.png\">\n</table>",
            "<tr>\n<td>\n<img src=\"a.png\"\n     alt=\"two lines\">\n</td>\n<td><img src=\"b.png\"></td>\n</tr>",
        ]
        for markdown in shapes {
            XCTAssertEqual(roles(markdown), ["row a.png b.png"], markdown)
        }
        let linked = "<table>\n<tr>\n<td align=\"center\">\n<a href=\"https://x.example\"><img src=\"a.png\"></a>\n</td>\n"
            + "<td align=\"center\">\n<a href=\"https://y.example\">\n<img src=\"b.png\">\n</a>\n</td>\n</tr>\n</table>"
        guard case .imageRow(let images)? = parse(linked).first?.content else { return XCTFail("no row") }
        XCTAssertEqual(images.map { $0.link?.absoluteString }, ["https://x.example", "https://y.example"])
        XCTAssertEqual(roles(linked), ["row a.png b.png @C"])
        XCTAssertEqual(roles("<table><tr><td><img src=\"a.png\" width=\"188\" alt=\"A\"></td></tr></table>"),
                       ["img a.png"])
        // The control.
        XCTAssertEqual(roles("<img src=\"a.png\">\n\n<img src=\"b.png\">"), ["img a.png", "img b.png"])
    }

    /// Rows stay rows: two rows of pictures are two picture rows, also when
    /// a `</tr>` was left out (the next `<tr>` ends the row); written on one
    /// line, the second row starts a line of its own in the one block. A
    /// text cell between picture cells ends the run of pictures, and the
    /// pictures before it stay one row. The control: four cells of ONE row
    /// are one row of four.
    func testRowsStayRowsAndATextCellEndsTheRun() {
        let a = "<td><img src=\"a.png\"></td>", b = "<td><img src=\"b.png\"></td>"
        let c = "<td><img src=\"c.png\"></td>", d = "<td><img src=\"d.png\"></td>"
        XCTAssertEqual(roles("<table>\n<tr>\n\(a)\n\(b)\n</tr>\n<tr>\n\(c)\n\(d)\n</tr>\n</table>"),
                       ["row a.png b.png", "row c.png d.png"])
        XCTAssertEqual(roles("<table>\n<tr>\n\(a)\n\(b)\n<tr>\n\(c)\n\(d)\n</table>"),
                       ["row a.png b.png", "row c.png d.png"])
        XCTAssertEqual(roles("<table>\n<tr>\(a)\(b)</tr>\n<tr>\(c)\(d)</tr>\n</table>"),
                       ["row a.png b.png", "row c.png d.png"])
        XCTAssertEqual(roles("<table><tr>\(a)\(b)</tr><tr>\(c)\(d)</tr></table>"), ["row a.png b.png/c.png d.png"])
        XCTAssertEqual(roles("<table>\n<tr>\n\(a)\n\(b)\n<td>\nSome caption\n</td>\n\(c)\n</tr>\n</table>"),
                       ["row a.png b.png", "text \"Some caption\"", "img c.png"])
        XCTAssertEqual(roles("<table>\n<tr>\n\(a)\n<td>text</td>\n\(b)\n\(c)\n</tr>\n</table>"),
                       ["img a.png", "text \"text\"", "row b.png c.png"])
        // The control.
        XCTAssertEqual(roles("<table>\n<tr>\n\(a)\n\(b)\n\(c)\n\(d)\n</tr>\n</table>"), ["row a.png b.png c.png d.png"])
    }

    /// Two cells' pictures never touch: a cell boundary is a space, also
    /// after a `<br>` that ended the cell before. The control: two `<img>`
    /// tags touching in one `<p>` touch.
    func testCellsArePicturesApart() {
        XCTAssertEqual(roles("<tr><td><img src=\"a.png\"></td><td><img src=\"b.png\"></td></tr>"), ["row a.png b.png"])
        XCTAssertEqual(roles("<tr>\n<td><img src=\"a.png\"><br></td>\n<td><img src=\"b.png\"></td>\n</tr>"),
                       ["row a.png b.png"])
        // The control.
        XCTAssertEqual(roles("<p><img src=\"a.png\"><img src=\"b.png\"></p>"), ["row a.png·b.png"])
    }

    /// A row of pictures is lined up as the lane lines up a picture: by its
    /// cells' `align` (the first picture's cell), its row's, its table's or
    /// an enclosing `<div align>`. The control: without any, at the leading
    /// edge.
    func testAPictureRowIsLinedUpByItsCellRowTableOrDiv() {
        let row = "<td><img src=\"a.png\"></td><td><img src=\"b.png\"></td>"
        XCTAssertEqual(roles("<table align=\"center\"><tr>\(row)</tr></table>"), ["row a.png b.png @C"])
        XCTAssertEqual(roles("<table><tr align=\"right\">\(row)</tr></table>"), ["row a.png b.png @R"])
        XCTAssertEqual(roles("<table><tr><td align=\"center\"><img src=\"a.png\"></td>"
                             + "<td align=\"center\"><img src=\"b.png\"></td></tr></table>"), ["row a.png b.png @C"])
        XCTAssertEqual(roles("<div align=\"center\">\n<table>\n<tr>\n\(row)\n</tr>\n</table>\n</div>"),
                       ["row a.png b.png @C"])
        XCTAssertEqual(roles("<table>\n<tr>\n<td align=\"right\">\n<img src=\"a.png\">\n</td>\n</tr>\n</table>\nafter"),
                       ["img a.png @R", "text \"after\""])
        // The control.
        XCTAssertEqual(roles("<table><tr>\(row)</tr></table>"), ["row a.png b.png"])
    }

    /// Markdown pictures in cells, written between blank lines (GitHub
    /// reads Markdown in a cell only so), are one row too — beside an
    /// `<img>` cell as well — lined up by the first cell; a text cell
    /// between them ends the run, a row boundary ends the row, and a
    /// picture just above a table's first cell is not that cell's. The
    /// control: the same two pictures as two paragraphs without cells are
    /// two pictures.
    func testMarkdownPicturesInCellsAreOneRowToo() {
        XCTAssertEqual(roles("<table>\n<tr>\n<td align=\"center\">\n\n![a](a.png)\n\n</td>\n<td>\n\n![b](b.png)\n\n"
                             + "</td>\n</tr>\n</table>"), ["row a.png b.png @C"])
        XCTAssertEqual(roles("<table>\n<tr>\n<td><img src=\"a.png\"></td>\n<td>\n\n![b](b.png)\n\n</td>\n</tr>\n</table>"),
                       ["row a.png b.png"])
        XCTAssertEqual(roles("<tr>\n<td>\n\n![a](a.png)\n\n</td>\n<td>\n\ntext\n\n</td>\n<td>\n\n![b](b.png)\n\n</td>\n</tr>"),
                       ["img a.png", "text \"text\"", "img b.png"])
        XCTAssertEqual(roles("<table>\n<tr>\n<td>\n\n![a](a.png)\n\n</td>\n</tr>\n<tr>\n<td>\n\n![b](b.png)\n\n</td>\n"
                             + "</tr>\n</table>"), ["img a.png", "img b.png"])
        XCTAssertEqual(roles("![a](a.png)\n<td>\n<img src=\"b.png\">\n</td>"), ["img a.png", "img b.png"])
        XCTAssertEqual(roles("[![a](a.png)](https://l.example)\n<td>\n<a href=\"v\">\n<img src=\"b.png\">\n</a>\n</td>"),
                       ["img a.png", "img b.png"])
        // The control.
        XCTAssertEqual(roles("![a](a.png)\n\n![b](b.png)"), ["img a.png", "img b.png"])
    }

    // MARK: - 3. Captions and alignment

    /// A text cell is a paragraph lined up by its cell's `align` (or its
    /// row's, table's, div's); a row's captions are drawn one under another
    /// in reading order (the accepted limit). A data table's cells — `<th>`
    /// too — are paragraphs in reading order. The control: a cell without
    /// `align` in a table without one is drawn at the leading edge.
    func testTextCellsAreAlignedParagraphsInReadingOrder() {
        XCTAssertEqual(roles("<table>\n<tr>\n<td align=\"center\"><em>Light</em></td>\n"
                             + "<td align=\"right\"><em>Dark</em></td>\n</tr>\n</table>"),
                       ["text \"Light\" @C", "text \"Dark\" @R"])
        XCTAssertEqual(roles("<table align=\"center\"><tr><th>Name</th><th>Value</th></tr>"
                             + "<tr><td>Alpha</td><td>1</td></tr></table>"),
                       ["text \"Name\" @C", "text \"Value\" @C", "text \"Alpha\" @C", "text \"1\" @C"])
        // The control.
        XCTAssertEqual(roles("<table><tr><th>Name</th><td>Alpha</td></tr></table>"),
                       ["text \"Name\"", "text \"Alpha\""])
    }

    // MARK: - 4. Everything else: odd tags, other containers, cost

    /// Unclosed and crossed tags, a blank line in a cell, a Markdown table
    /// in a cell: nothing is lost, no wrapper line shows, and the Markdown
    /// after a table whose `</table>` is missing is Markdown (a heading, a
    /// list — never absorbed into a cell's paragraph). The control: in a
    /// code span the same tags are kept as written.
    func testOddTablesLoseNothing() {
        XCTAssertEqual(roles("<table><tr><td>\nfirst\n\nsecond\n</td></tr></table>"),
                       ["text \"first\"", "text \"second\""])
        XCTAssertEqual(roles("<table><tr><td>\n\n| a | b |\n|---|---|\n| 1 | 2 |\n\n</td></tr></table>"),
                       ["table [a]|[b]|[1]|[2]"])
        XCTAssertEqual(roles("<table>\n<tr><td>x\n\n# Heading\n\n- one\n- two"),
                       ["text \"x\"", "h1 Heading", "text \"• one\n• two\""])
        // Crossed: the cell's text keeps its lone `<div>` half as the lane
        // keeps one in a layout line's text (K12): drawn, never lost.
        XCTAssertEqual(texts("<table><tr><td><div align=\"center\">x</td></div></tr></table>\nafter"),
                       ["<div align=\"center\">x", "after"])
        XCTAssertEqual(texts("<td>\n<tr>\n</table>\n<table>\ntext"), ["text"])
        // rev-h45 M2's shape with a cell: the text after the pair is drawn.
        XCTAssertEqual(texts("<!-- c --> <td>x</td> tail"), ["x", "tail"])
        XCTAssertEqual(texts("text\n<!--\n--> <td align=\"center\">y</td> more text"), ["text", "y", "more text"])
        // The control.
        XCTAssertEqual(texts("`<td>first</td>` and <td>second</td>"), ["<td>first</td> and second"])
    }

    /// rev-h45 M3's shape with a cell: the ordered items after an
    /// item-owned cell line stay items, numbered on. The control: a cell
    /// line at the margin after a blank line is not the item's — it ends
    /// the list, and the next list starts at its own number.
    func testItemsAfterAnItemOwnedCellLineStayItems() {
        let blocks = texts("1. a\n   </td>\n   Term\n   <td align=\"center\"><!-- c -->\n5. y\n7. z")
        XCTAssertEqual(blocks.last, "2. y\n3. z")
        XCTAssertFalse(blocks.joined().contains("<"), "\(blocks)")
        // The control.
        XCTAssertEqual(texts("1. a\n\n<td align=\"center\">c</td>\n\n5. y"), ["1. a", "c", "5. y"])
    }

    /// Between Markdown blocks without blank lines, inside `<details>`, in
    /// a list item: as the lane reads a `<div>` there. A table under a list
    /// item is the item's (its row at the item's text), and the next item
    /// is an item. The control: the same table at the margin after a blank
    /// line is the page's, not the item's.
    func testATableBetweenBlocksInDetailsAndInAnItem() {
        XCTAssertEqual(roles("para\n<table><tr><td>A</td></tr></table>\n# Head"),
                       ["text \"para\"", "text \"A\"", "h1 Head"])
        let details = "<details>\n<summary>More</summary>\n\n"
            + "<table><tr><td><img src=\"a.png\"></td><td><img src=\"b.png\"></td></tr></table>\n\n</details>"
        XCTAssertEqual(roles(details).dropFirst(), ["row a.png b.png @container"])
        XCTAssertEqual(roles("- item\n  <table>\n  <tr><td><img src=\"a.png\"></td><td><img src=\"b.png\"></td></tr>\n"
                             + "  </table>\n- next"),
                       ["text \"• item\"", "row a.png b.png @indent", "text \"• next\""])
        // The control.
        XCTAssertEqual(roles("- item\n\n<table><tr><td><img src=\"a.png\"></td><td><img src=\"b.png\"></td></tr></table>\n\n"
                             + "- next"),
                       ["text \"• item\"", "row a.png b.png", "text \"• next\""])
    }

    /// The cost: a table of `n` rows (a picture row and a caption row, the
    /// README's shape) parses in time linear in `n` — the 5 000-row table
    /// as fast per row as the 625-row one — and each line is looked at by
    /// a bounded number of picture-paragraph attempts; a row of `n`
    /// unclosed cells too.
    func testATableParsesInLinearTime() {
        func table(_ rows: Int) -> String {
            let row = "<tr>\n<td><img src=\"a.png\" width=\"40\"></td>\n<td><img src=\"b.png\"></td>\n</tr>\n"
                + "<tr>\n<td align=\"center\"><em>A</em></td>\n<td align=\"center\">B</td>\n</tr>"
            return "<div align=\"center\">\n<table>\n" + Array(repeating: row, count: rows / 2).joined(separator: "\n")
                + "\n</table>\n</div>"
        }
        let blocks = parse(table(10))
        XCTAssertEqual(blocks.count, 15, "five picture rows, ten captions")
        func scans(_ markdown: String) -> Int {
            let before = MarkdownBlockParser.imageParagraphLineScans.count
            _ = parse(markdown)
            return MarkdownBlockParser.imageParagraphLineScans.count - before
        }
        let lines = table(400).split(separator: "\n").count
        XCTAssertLessThanOrEqual(scans(table(400)), 4 * lines)
        let unclosed = Array(repeating: "<td><img src=\"a.png\">", count: 400).joined(separator: "\n")
        XCTAssertLessThanOrEqual(scans(unclosed), 4 * 400)
        let cost = CostScaling.compare(small: 625, limit: 24) { n in
            let markdown = table(n)
            return { _ = self.parse(markdown) }
        }
        XCTAssertLessThanOrEqual(cost.ratio, 24, cost.description)
        let cells = CostScaling.compare(small: 625, limit: 24) { n in
            let markdown = "<table><tr>" + String(repeating: "<td>x", count: n) + "</table>"
            return { _ = self.parse(markdown) }
        }
        XCTAssertLessThanOrEqual(cells.ratio, 24, cells.description)
    }
}
