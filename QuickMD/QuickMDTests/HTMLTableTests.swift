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
import PDFKit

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
        // A `colspan` keeps each table layout: two rows of text cells are a
        // headerless grid otherwise (section 6).
        let shapes = [
            "<table><tr><td>A</td><td>B</td></tr><tr><td>C</td><td colspan=\"1\">D</td></tr></table>",
            "<table>\n<tr><td>A</td><td>B</td></tr>\n<tr><td>C</td><td colspan=\"1\">D</td></tr>\n</table>",
            "<table>\n<tr>\n<td>A</td>\n<td>B</td>\n</tr>\n<tr>\n<td>C</td>\n<td colspan=\"1\">D</td>\n</tr>\n</table>",
            "<table>\n  <tr>\n    <td>\n      A\n    </td>\n    <td>\n      B\n    </td>\n  </tr>\n"
                + "  <tr>\n    <td>\n      C\n    </td>\n    <td colspan=\"1\">D</td>\n  </tr>\n</table>",
        ]
        for markdown in shapes {
            XCTAssertEqual(roles(markdown), ["text \"A\"", "text \"B\"", "text \"C\"", "text \"D\""], markdown)
        }
        let marked = parse("<table><tr><td><b>bold</b> and <a href=\"https://x.example\">a link</a></td></tr></table>")
        guard case .text(let text)? = marked.first?.content else { return XCTFail("no text") }
        XCTAssertEqual(String(text.characters), "bold and a link")
        XCTAssertEqual(text.runs.compactMap(\.link).map(\.absoluteString), ["https://x.example"])
        // The control: blocks side by side are no cells, but two paragraphs
        // as written on two lines (v1.18, `HTMLBlockSyntax.layoutEvents`),
        // never "AB"; one block's inline tags keep one paragraph.
        XCTAssertEqual(texts("<div>A</div><div>B</div>"), ["A", "B"])
        XCTAssertEqual(texts("<div>A<span>B</span></div>"), ["AB"])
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

    /// An HTML table in a quote or an alert that the page draws as a layout
    /// reads one paragraph per row, its cells a space apart in reading order,
    /// and a cell on a line of its own a paragraph of its own (1.18); one the
    /// page draws as a data table is that table (K45, 1.19: its cells a line
    /// each here; `QuotedTableTests`). No word is lost against the page.
    func testAQuotedHTMLTableLosesNoWord() {
        let renderer = MarkdownRenderer(theme: theme)
        /// The words a document draws, in order, from its text, its
        /// quotes' and alerts' bodies, and its tables' cells.
        func words(_ markdown: String) -> [String] {
            parse(markdown).flatMap { block -> [String] in
                let drawn: [String]
                switch block.content {
                case .text(let text): drawn = [String(text.characters)]
                case .blockquote(let body, _), .alert(_, let body):
                    drawn = [String(renderer.renderQuotedBody(body).characters)]
                case .table(let headers, let rows, _, _):
                    drawn = (headers + rows.flatMap { $0 }).map { String(renderer.renderInline($0).characters) }
                default: drawn = []
                }
                return drawn.flatMap { $0.split { !$0.isLetter && !$0.isNumber }.map(String.init) }
            }
        }
        let cases: [(quoted: String, drawn: String)] = [
            ("> <table>\n> <tr><td>a</td><td>b</td></tr>\n> <tr><td>c</td><td>d</td></tr>\n> </table>", "quote \"a\nb\nc\nd\""),
            ("> [!NOTE]\n> <table>\n> <tr><td>a</td><td>b</td></tr>\n> <tr><td>c</td><td>d</td></tr>\n> </table>",
             "alert \"a\nb\nc\nd\""),
            ("> <table>\n> <tr><th>Name</th><th>Role</th></tr>\n> <tr><td>Ann Lee</td><td>lead dev</td></tr>\n> </table>",
             "quote \"Name\nRole\nAnn Lee\nlead dev\""),
            ("> <table>\n> <tr><td colspan=\"2\">a</td></tr>\n> <tr><td>b</td><td>c</td></tr>\n> </table>", "quote \"a\n \nb c\""),
            ("> <table>\n> <tr>\n> <td>one</td>\n> <td>two</td>\n> </tr>\n> </table>", "quote \"one\n \ntwo\""),
            ("> <table>\n> <caption>Cap</caption>\n> <tr><td>a</td><td>b</td></tr>\n> </table>", "quote \"Cap\n \na b\""),
        ]
        for (quoted, drawn) in cases {
            XCTAssertEqual(roles(quoted), [drawn], quoted.debugDescription)
            let page = quoted.split(separator: "\n", omittingEmptySubsequences: false)
                .filter { $0 != "> [!NOTE]" }.map { $0.dropFirst(2) }.joined(separator: "\n")
            XCTAssertEqual(words(quoted), words(page), quoted.debugDescription)
        }
        XCTAssertEqual(roles("> text\n> <table><tr><td>a</td><td>b *c*</td></tr></table>\n> more"),
                       ["quote \"text\n \na b c\n \nmore\""])
    }

    /// HTML lets `</td>` and `</tr>` be left out: the next cell or row ends
    /// the open one, so a cell's alignment never reaches the next cell or
    /// row. A row's alignment reaches its cells. The control: a `<div>`
    /// opener closes nothing — the inner one is still inside the right one.
    /// (A `colspan` keeps the first table layout, section 6.)
    func testAnOmittedEndTagNeverCarriesACellsAlignmentOn() {
        XCTAssertEqual(roles("<table>\n<tr>\n<td align=\"right\">one\n<td>two\n<tr>\n<td align=\"center\">three\n"
                             + "<tr>\n<td colspan=\"1\">four\n</table>\nafter"),
                       ["text \"one\" @R", "text \"two\"", "text \"three\" @C", "text \"four\"", "text \"after\""])
        XCTAssertEqual(roles("<table>\n<tr align=\"right\">\n<td>one\n<td>two\n</table>"),
                       ["text \"one\" @R", "text \"two\" @R"])
        // A section's alignment reaches its row's cells (a `colspan` keeps
        // the table layout: `htmlDataTable` refuses it).
        XCTAssertEqual(roles("<table>\n<thead align=\"center\">\n<tr><th>H</th></tr>\n<tbody>\n"
                             + "<tr><td colspan=\"1\">b</td></tr>\n</table>"),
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
    /// says; the caption cells stand under their own pictures (1.18, O28:
    /// `PictureCaptionTests`), no paragraphs of their own.
    /// The control: the same pictures in `<p>` lines are separate pictures
    /// (only a table row joins lines).
    func testAReadmeRowOfPictureCellsIsOnePictureRow() {
        XCTAssertEqual(roles(Self.readmeScreenshots),
                       ["row QuickMD/Screenshots/screenshot-1.png QuickMD/Screenshots/screenshot-2.png @C"])
        guard case .imageRow(let images)? = parse(Self.readmeScreenshots).first?.content else {
            return XCTFail("no row")
        }
        XCTAssertEqual(images.map(\.width), [.points(400), .points(400)])
        XCTAssertEqual(images.map(\.alt), ["Light Mode (GitHub theme)", "Dark Mode (Dracula theme)"])
        XCTAssertEqual(images.map { $0.caption.map { String($0.text.characters) } },
                       ["Light Mode (GitHub theme)", "Dark Mode (Dracula theme)"])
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

    /// A picture written on the line right after a row's end (`…</td></tr>
    /// </table>`) is drawn below the table, never beside its last picture —
    /// a linked one too. The controls: `</table>` on a line of its own gives
    /// the same two blocks; without a table the two picture lines are one
    /// row, as any paragraph of pictures.
    func testAPictureUnderATableIsNotPartOfItsLastRow() {
        XCTAssertEqual(roles("<table>\n<tr>\n<td><img src=\"a.png\"></td>\n<td><img src=\"b.png\"></td></tr></table>\n"
                             + "<img src=\"m.png\">"), ["row a.png b.png", "img m.png"])
        XCTAssertEqual(roles("<table><tr><td><img src=\"a.png\"></td></tr></table>\n<img src=\"m.png\">"),
                       ["img a.png", "img m.png"])
        XCTAssertEqual(roles("<table><tr><td><img src=\"a.png\"></td></tr></table>\n"
                             + "<a href=\"https://x.com\"><img src=\"m.png\"></a>"), ["img a.png", "img m.png"])
        // The controls.
        XCTAssertEqual(roles("<table>\n<tr>\n<td><img src=\"a.png\"></td>\n<td><img src=\"b.png\"></td></tr>\n</table>\n"
                             + "<img src=\"m.png\">"), ["row a.png b.png", "img m.png"])
        XCTAssertEqual(roles("<img src=\"a.png\">\n<img src=\"m.png\">"), ["row a.png m.png"])
    }

    /// A one-line row of pictures with a line of text right under it stays
    /// one row, the text a paragraph below it. The control: with a blank
    /// line between them, where the paragraph always ended, the same.
    func testATextLineUnderAOneLineRowLeavesTheRowWhole() {
        XCTAssertEqual(roles("<table><tr><td><img src=\"a.png\"></td><td><img src=\"b.png\"></td></tr></table>\nSome text"),
                       ["row a.png b.png", "text \"Some text\""])
        XCTAssertEqual(roles("<tr><td><img src=\"a.png\"></td><td><img src=\"b.png\"></td></tr>\nSome text"),
                       ["row a.png b.png", "text \"Some text\""])
        // The control.
        XCTAssertEqual(roles("<table><tr><td><img src=\"a.png\"></td><td><img src=\"b.png\"></td></tr></table>\n\nSome text"),
                       ["row a.png b.png", "text \"Some text\""])
    }

    /// A blank line between two picture cells of one row keeps them one
    /// row, also when the next cell's `<td>` stands on the picture's own
    /// line. The controls: a row boundary after the blank line starts
    /// another row; a picture above a cell is in no cell, so the cell's
    /// picture is not its row's.
    func testABlankLineBetweenPictureCellsKeepsTheRow() {
        XCTAssertEqual(roles("<table>\n<tr>\n<td><img src=\"a.png\"></td>\n\n<td><img src=\"b.png\"></td>\n</tr>\n</table>"),
                       ["row a.png b.png"])
        XCTAssertEqual(roles("<td><img src=\"a.png\"></td>\n<td><img src=\"b.png\"></td>\n\n<td><img src=\"c.png\"></td>"),
                       ["row a.png b.png c.png"])
        // The controls.
        XCTAssertEqual(roles("<table>\n<tr>\n<td><img src=\"a.png\"></td>\n</tr>\n\n<tr><td><img src=\"b.png\"></td>\n</tr>\n</table>"),
                       ["img a.png", "img b.png"])
        XCTAssertEqual(roles("<img src=\"a.png\">\n\n<td><img src=\"b.png\"></td>"), ["img a.png", "img b.png"])
    }

    // MARK: - 3. Captions and alignment

    /// A text cell is a paragraph lined up by its cell's `align` (or its
    /// row's, table's, div's); a row's captions are drawn one under another
    /// in reading order (the accepted limit). A table a grid would draw
    /// wrong is layout too (a single column or row, section 6): its cells
    /// are paragraphs in reading order (a header row makes a data table,
    /// section 5; two rows and columns a headerless grid, section 6). The
    /// control: a cell without `align` in a table without one is drawn at
    /// the leading edge.
    func testTextCellsAreAlignedParagraphsInReadingOrder() {
        XCTAssertEqual(roles("<table>\n<tr>\n<td align=\"center\"><em>Light</em></td>\n"
                             + "<td align=\"right\"><em>Dark</em></td>\n</tr>\n</table>"),
                       ["text \"Light\" @C", "text \"Dark\" @R"])
        XCTAssertEqual(roles("<table align=\"center\"><tr><td>Name</td></tr><tr><td>Value</td></tr>"
                             + "<tr><td>Alpha</td></tr><tr><td>1</td></tr></table>"),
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
        // Crossed: the cell's lone `<div>` is the layout it applied, as a
        // layout line's opener nothing closes (#68 T9): "x", never lost.
        XCTAssertEqual(texts("<table><tr><td><div align=\"center\">x</td></div></tr></table>\nafter"),
                       ["x", "after"])
        XCTAssertEqual(texts("<td>\n<tr>\n</table>\n<table>\ntext"), ["text"])
        // A wrapper pair's shape with a cell: the text after the pair is drawn.
        XCTAssertEqual(texts("<!-- c --> <td>x</td> tail"), ["x", "tail"])
        XCTAssertEqual(texts("text\n<!--\n--> <td align=\"center\">y</td> more text"), ["text", "y", "more text"])
        // The control.
        XCTAssertEqual(texts("`<td>first</td>` and <td>second</td>"), ["<td>first</td> and second"])
    }

    /// The list's shape with a cell: the ordered items after an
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
        // Each caption under its own picture (1.18, O28).
        XCTAssertEqual(blocks.count, 5, "five picture rows")
        XCTAssertTrue(blocks.allSatisfy { block in
            guard case .imageRow(let images) = block.content else { return false }
            return images.map { $0.caption.map { String($0.text.characters) } } == ["A", "B"]
        }, "ten captions")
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

// MARK: - 5. Data tables (#68 T9b, K38)

/// A text-only HTML table with a header row is the `.table` its Markdown
/// twin gives (`MarkdownBlockParser.htmlDataTable`); every other table
/// stays the layout of sections 1-4.
extension HTMLTableTests {

    private static let mathStub = MathRendering(
        inlineImage: { _, _, _ in NSImage(size: NSSize(width: 24, height: 12)) },
        displayHeight: { _, _, _ in 40 }
    )

    /// The one block of `markdown` when it is a grid table, nil otherwise.
    private func onlyTable(_ markdown: String) -> (headers: [String], rows: [[String]], alignments: [TextAlignment])? {
        let blocks = parse(markdown)
        guard blocks.count == 1, case .table(let headers, let rows, let alignments, .grid) = blocks[0].content else {
            return nil
        }
        return (headers, rows, alignments)
    }

    private func tableCount(_ markdown: String) -> Int {
        parse(markdown).filter { if case .table = $0.content { return true } else { return false } }.count
    }

    /// The twin: over a grid of shapes — sections or a `<th>` row, omitted
    /// end tags, upper case, README indentation, cells over several lines,
    /// inline Markdown and HTML, entities, `<br>`, a `|`, every source of a
    /// column's alignment, a short row, no body row, empty cells — the HTML
    /// form's headers, rows and alignments are the Markdown twin's, Find
    /// counts the same matches and the measured row is as tall, at three
    /// widths in both spacings. Selection, copy and print read the same
    /// block (not run here).
    func testADataTableIsItsMarkdownTwin() {
        let shapes: [(html: String, markdown: String)] = [
            ("<table>\n<thead>\n<tr><th>Name</th><th>Value</th></tr>\n</thead>\n<tbody>\n"
             + "<tr><td>Alpha</td><td>1</td></tr>\n<tr><td>Beta</td><td>2</td></tr>\n</tbody>\n</table>",
             "| Name | Value |\n|---|---|\n| Alpha | 1 |\n| Beta | 2 |"),
            ("<table><tr><th>A</th><th>B</th></tr><tr><td>1</td><td>2</td></tr></table>",
             "| A | B |\n|---|---|\n| 1 | 2 |"),
            ("<TABLE>\n  <TR><TH>A<TH>B\n  <TR><TD>1<TD>2\n  <TR><TD>3<TD>4\n</TABLE>",
             "| A | B |\n|---|---|\n| 1 | 2 |\n| 3 | 4 |"),
            ("<table>\n  <tr>\n    <th>Key</th>\n    <th>Action</th>\n  </tr>\n  <tr>\n    <td>\n        ⌘F\n    </td>\n"
             + "    <td>\n        Find in\n        the document\n    </td>\n  </tr>\n</table>",
             "| Key | Action |\n|---|---|\n| ⌘F | Find in the document |"),
            ("<table><tr><th>**Bold** head</th><th><code>x</code></th></tr>"
             + "<tr><td><a href=\"https://e.com\">link</a> &amp; *em*</td><td>a<br>b | c</td></tr></table>",
             "| **Bold** head | <code>x</code> |\n|---|---|\n| <a href=\"https://e.com\">link</a> &amp; *em* | a<br>b \\| c |"),
            ("<table><tr><th align=\"center\">A</th><th align=\"RIGHT\">B</th><th>C</th><th align=\"left\">D</th></tr>"
             + "<tr><td>1</td><td>2</td><td align=\"right\">3</td><td align=\"center\">4</td></tr></table>",
             "| A | B | C | D |\n|:---:|---:|---:|:---|\n| 1 | 2 | 3 | 4 |"),
            ("<table><tr align=\"center\"><th>A</th><th>B</th></tr><tr><td>1</td><td>2</td></tr></table>",
             "| A | B |\n|:---:|:---:|\n| 1 | 2 |"),
            ("<table><thead><tr><td>A</td><td>B</td><td>C</td></tr></thead><tr><td>1</td></tr></table>",
             "| A | B | C |\n|---|---|---|\n| 1 |"),
            ("<table><tr><th>A</th><th>B</th></tr></table>", "| A | B |\n|---|---|"),
            ("<table><tr><th>A</th><th></th></tr><tr><td></td><td>2</td></tr></table>",
             "| A | |\n|---|---|\n| | 2 |"),
        ]
        var measured = 0
        for (html, markdown) in shapes {
            guard let form = onlyTable(html), let twin = onlyTable(markdown) else {
                XCTFail("not one table each: \(html)")
                continue
            }
            XCTAssertEqual(form.headers, twin.headers, html)
            XCTAssertEqual(form.rows, twin.rows, html)
            XCTAssertEqual(form.alignments, twin.alignments, html)
            for term in ["A", "1", "link", "Find"] {
                XCTAssertEqual(DocumentSearch.computeMatches(in: parse(html), term: term).matchBlockIds.count,
                               DocumentSearch.computeMatches(in: parse(markdown), term: term).matchBlockIds.count,
                               "\(term) in \(html)")
            }
            for spacing in [BodySpacing.comfortable, .compact] {
                let theme = MarkdownTheme.cached(for: .light).withSpacing(spacing)
                let parser = MarkdownBlockParser(theme: theme)
                for width in [CGFloat(260), 520, 1000] {
                    let heights = [html, markdown].map {
                        BlockHeightMeasurer.measure(blocks: parser.parse($0), theme: theme, fontScale: 1,
                                                    contentWidth: width, math: Self.mathStub).table.heights
                    }
                    XCTAssertEqual(heights[0], heights[1], "\(spacing) @\(Int(width)): \(html)")
                    measured += 1
                }
            }
        }
        XCTAssertEqual(measured, shapes.count * 6)
    }

    /// Every refused shape stays layout: no table block, every cell's
    /// words still drawn (where the page draws them as text). Each beside
    /// its control, the smallest change that makes it a data table.
    func testEveryRefusedShapeStaysLayout() {
        let head = "<tr><th>Hx</th><th>Hy</th></tr>"
        let lined = "<table>\n\(head)\n<tr><td>\n"
        let closed = "\n</td><td>vy</td></tr>\n</table>"
        let plain = "<table>\(head)<tr><td>vx</td><td>vy</td></tr></table>"
        let all = ["Hx", "Hy", "vx", "vy"], notX = ["Hx", "Hy", "vy"]
        let cases: [(refused: String, control: String, words: [String], why: String)] = [
            ("<table>\(head)<tr><td><img src=\"a.png\"> vx</td><td>vy</td></tr></table>", plain, all, "an HTML picture"),
            ("<table>\(head)<tr><td>![a](a.png) vx</td><td>vy</td></tr></table>", plain, all, "a Markdown picture"),
            ("<table>\(head)<tr><td><p>vx</p></td><td>vy</td></tr></table>", plain, all, "a block tag"),
            ("<table>\(head)<tr><td><ul><li>vx</li></ul></td><td>vy</td></tr></table>", plain, all, "a list tag"),
            (lined + "vx\n\nmore" + closed, lined + "vx\nmore" + closed, all, "a blank line in a cell"),
            ("<table>\(head)<tr><td colspan=\"2\">vx vy</td></tr></table>",
             "<table>\(head)<tr><td>vx vy</td></tr></table>", all, "colspan"),
            ("<table>\(head)<tr><td rowspan=\"2\">vx</td><td>vy</td></tr></table>", plain, all, "rowspan"),
            ("<table>\(head)<tr><td><table><tr><td>vx</td></tr></table></td><td>vy</td></tr></table>", plain, all,
             "a nested table"),
            (lined + "```\nvx\n```" + closed, lined + "vx" + closed, notX, "a fence"),
            (lined + "$$x$$ vx" + closed, lined + "x vx" + closed, notX, "$$"),
            (lined + "> vx" + closed, lined + "vx" + closed, all, "a quote line"),
            (lined + "- vx" + closed, lined + "vx" + closed, notX, "a list item line"),
            (lined + "# vx" + closed, lined + "vx" + closed, notX, "an ATX heading line"),
            (lined + "[r]: https://e.com/vx" + closed, lined + "[r] vx" + closed, notX, "a link definition line"),
            ("<table><tr><td>Hx</td><td>Hy</td><td>vx</td><td>vy</td></tr></table>", plain, all,
             "one row and no header row (section 6)"),
            ("<table>\(head)<tr><td>vx</td><td>vy</td><td>vz</td></tr></table>",
             "<table>\(head)<tr><td>vx</td><td>vy vz</td></tr></table>", all, "more cells than the header"),
            (plain + " after", plain + "\nafter", all + ["after"], "text after </table> on its line"),
            ("Intro " + plain, "Intro\n" + plain, all + ["Intro"], "text before <table> on its line"),
            ("<table>\(head)<tr><td>vx</td><td>vy</td></tr>", plain, all, "no </table>"),
            ("<table>\(head)<tr><td>vx</td><td>vy</td></tr><tfoot><tr><td>f</td></tr></tfoot></table>", plain, all,
             "tfoot"),
            ("<table><caption>c</caption>\(head)<tr><td>vx</td><td>vy</td></tr></table>", plain, all, "a caption"),
            ("<table>\(head)<tr><td>vx <!-- c --></td><td>vy</td></tr></table>", plain, all, "a comment"),
            ("<table><thead>\(head)\(head)</thead><tr><td>vx</td><td>vy</td></tr></table>", plain, all,
             "two header rows"),
            ("    " + plain, plain, [], "indented four spaces"),
        ]
        for (refused, control, words, why) in cases {
            XCTAssertEqual(tableCount(refused), 0, why)
            let drawn = (roles(refused) + texts(refused)).joined(separator: " ")
            for word in words { XCTAssertTrue(drawn.contains(word), "\(why): \(word) lost in \(roles(refused))") }
            XCTAssertEqual(tableCount(control), 1, "control of \(why)")
        }
    }

    /// Where a data table is a table block: on the page, in `<details>`,
    /// under `<div align>` / `<p align>` — as its Markdown twin in the same
    /// place (the container's stamp is kept, a table is drawn natural). Owned
    /// by a list item, in a quote, an alert or a footnote, it is drawn as
    /// before: as the same table without a header row (which this change
    /// never reads) — nothing lost, no hang.
    func testADataTableInContainers() {
        let html = "<table><tr><th>Hx</th><th>Hy</th></tr><tr><td>cx</td><td>cy</td></tr></table>"
        let headerless = "<table><tr><td>Hx</td><td>Hy</td></tr><tr><td>cx</td><td>cy</td></tr></table>"
        let markdown = "| Hx | Hy |\n|---|---|\n| cx | cy |"
        for (open, close) in [("", ""), ("<details>\n<summary>S</summary>\n\n", "\n\n</details>"),
                              ("<div align=\"center\">\n\n", "\n\n</div>"), ("<div align=\"right\">\n", "\n</div>"),
                              ("<p align=\"center\">\n\n", "\n\n</p>"), ("Intro\n", "\nAfter")] {
            let form = parse(open + html + close), twin = parse(open + markdown + close)
            XCTAssertEqual(roles(open + html + close), roles(open + markdown + close), open)
            XCTAssertEqual(form.map(\.alignment), twin.map(\.alignment), open)
            XCTAssertEqual(tableCount(open + html + close), 1, open)
        }
        for wrap in [{ "- item\n  " + $0 }, { "1. item\n\n   " + $0 }, { "> " + $0 }, { "> [!NOTE]\n> " + $0 },
                     { "Text[^1]\n\n[^1]: " + $0 }] as [(String) -> String] {
            XCTAssertEqual(tableCount(wrap(html)), 0, wrap(html))
            XCTAssertEqual(roles(wrap(html)), roles(wrap(headerless)), wrap(html))
        }
    }

    /// The pre-pass reads a data table as the block loop does: footnotes
    /// are numbered by what its cells draw, in reading order — never by
    /// its tags' attributes — and a definition below it still defines a
    /// reference in a cell. The controls: the same reference in a cell's
    /// text is cited; without the definition the reference stays text.
    func testThePrePassReadsADataTableAsTheLoopDoes() {
        func order(_ markdown: String) -> [String] {
            guard case .text(let list)? = parse(markdown).last?.content else { return [] }
            return String(list.characters).components(separatedBy: "\n").dropFirst().map { String($0.prefix(4)) }
        }
        let defs = "\n\n[^a]: A\n[^b]: B\n[^c]: C\n[^d]: D\n[^x]: X"
        XCTAssertEqual(order("Intro[^b]\n\n<table><tr><th title=\"[^x]\">H[^a]</th></tr><tr><td>c[^c]</td></tr></table>"
                             + "\n\nEnd[^d]" + defs),
                       ["1. B", "2. A", "3. C", "4. D"])
        // The control: in a cell's text the reference is cited.
        XCTAssertEqual(order("Intro[^b]\n\n<table><tr><th>H[^a] [^x]</th></tr><tr><td>c[^c]</td></tr></table>"
                             + "\n\nEnd[^d]" + defs),
                       ["1. B", "2. A", "3. X", "4. C", "5. D"])
        XCTAssertEqual(roles("<table><tr><th>[go][r]</th></tr><tr><td>x</td></tr></table>\n\n[r]: https://e.com"),
                       ["table [go]|[x]"])
        XCTAssertEqual(roles("<table><tr><th>[go][r]</th></tr><tr><td>x</td></tr></table>"),
                       ["table [[go][r]]|[x]"])
    }

    /// One reading per opener, linear in the document: a line not led by
    /// `<table` is never read; a closed data table reads each of its lines
    /// once for both passes; an unclosed `<table>` every third line reads
    /// up to the next opener. Counted work, then `CostScaling` for a
    /// 5 000-row table and for the unclosed openers.
    func testADataTableIsReadOnceInLinearTime() {
        func scans(_ markdown: String) -> Int {
            let before = MarkdownBlockParser.htmlTableScansForTesting.count
            _ = parse(markdown)
            return MarkdownBlockParser.htmlTableScansForTesting.count - before
        }
        func dataTable(_ rows: Int) -> String {
            "<table>\n<tr><th>Name</th><th>Value</th></tr>\n"
                + Array(repeating: "<tr><td>Alpha *a*</td><td>1</td></tr>", count: rows).joined(separator: "\n")
                + "\n</table>"
        }
        let others = ["<tr><td>x</td></tr>", "<tabler>", "<td>x", "</table>", "text <table>", "    <table>",
                      "- <table>", "> <table>", "<div align=\"center\">", "| a | b |"]
        XCTAssertEqual(scans(Array(repeating: others.joined(separator: "\n"), count: 50).joined(separator: "\n\n")), 0)
        XCTAssertEqual(tableCount(dataTable(500)), 1)
        XCTAssertEqual(scans(dataTable(500)), 500 + 3)
        let unclosed = Array(repeating: "<table>\n<tr><th>a\n<tr><td>b", count: 300).joined(separator: "\n")
        XCTAssertLessThanOrEqual(scans(unclosed), 4 * 300)
        let rows = CostScaling.compare(small: 625, limit: 24) { n in
            let markdown = dataTable(n)
            return { _ = self.parse(markdown) }
        }
        XCTAssertLessThanOrEqual(rows.ratio, 24, rows.description)
        let openers = CostScaling.compare(small: 625, limit: 24) { n in
            let markdown = Array(repeating: "<table>\n<tr><th>a\n<tr><td>b", count: n / 3).joined(separator: "\n")
            return { _ = self.parse(markdown) }
        }
        XCTAssertLessThanOrEqual(openers.ratio, 24, openers.description)
    }
}

// MARK: - 6. Tables without a header row (#68, the owner's O29)

/// A text-only HTML table without a header row is a grid without a header
/// band in the front-matter table's look (`.headerlessGrid`: its first
/// column as wide as its widest cell), its cells inline Markdown as a
/// Markdown table's — never a greyed or literal "key". A table a grid
/// would draw wrong (one row, one column, links alone, empty) stays layout.
extension HTMLTableTests {

    /// The README shortcut list of the board, with inline
    /// formatting in its cells.
    private static let shortcuts = """
        <table>
          <tr>
            <td><kbd>⌘F</kbd></td>
            <td>Find in the document</td>
          </tr>
          <tr>
            <td><kbd>⌘G</kbd></td>
            <td>Find the <b>next</b> match</td>
          </tr>
          <tr>
            <td><kbd>⌥⌘E</kbd></td>
            <td>Edit the source in <a href="https://e.com">place</a></td>
          </tr>
        </table>
        """

    /// The one block of `markdown` when it is a headerless grid.
    private func headerless(_ markdown: String) -> (rows: [[String]], alignments: [TextAlignment])? {
        let blocks = parse(markdown)
        guard blocks.count == 1, case .table(let headers, let rows, let alignments, .headerlessGrid) = blocks[0].content,
              headers.isEmpty else { return nil }
        return (rows, alignments)
    }

    /// The `TableText` the window draws for the first table of `markdown`.
    private func drawnTable(_ markdown: String, width: CGFloat = 520) -> TableText? {
        let blocks = parse(markdown)
        guard let table = blocks.first(where: { if case .table = $0.content { return true } else { return false } })
        else { return nil }
        return BlockHeightMeasurer.measure(blocks: blocks, theme: theme, fontScale: 1, contentWidth: width,
                                           math: Self.mathStub).tables[table.id]
    }

    /// The table object a built table string lays its cells out in.
    private func layoutTable(_ text: TableText) -> FullWidthTextTable? {
        let style = text.string.attribute(.paragraphStyle, at: 0, effectiveRange: nil) as? NSParagraphStyle
        return (style?.textBlocks.first as? NSTextTableBlock)?.table as? FullWidthTextTable
    }

    /// What is read: every row a body row, cells as written (inline tags,
    /// a `<th>` row label, omitted end tags), short rows padded, a column's
    /// alignment from the first row's cell or row. The control: the same
    /// cells with a first row of `<th>` are the Markdown twin (`.grid`, a
    /// header) - never a headerless grid.
    func testATableWithoutAHeaderRowIsAGridWithoutAHeaderBand() {
        XCTAssertEqual(headerless(Self.shortcuts)?.rows, [
            ["<kbd>⌘F</kbd>", "Find in the document"],
            ["<kbd>⌘G</kbd>", "Find the <b>next</b> match"],
            ["<kbd>⌥⌘E</kbd>", "Edit the source in <a href=\"https://e.com\">place</a>"],
        ])
        XCTAssertEqual(headerless(Self.shortcuts)?.alignments, [.leading, .leading])
        XCTAssertEqual(headerless("<table><tr><th>Name</th><td>QuickMD</td></tr><tr><th>Version</th><td>1.18</td></tr></table>")?
                        .rows, [["Name", "QuickMD"], ["Version", "1.18"]])
        let ragged = headerless("<TABLE>\n<TR><TD align=\"right\">1<TD>one<TD align=\"center\">x\n<TR><TD>2<TD>two\n</TABLE>")
        XCTAssertEqual(ragged?.rows, [["1", "one", "x"], ["2", "two", ""]])
        XCTAssertEqual(ragged?.alignments, [.trailing, .leading, .center])
        XCTAssertEqual(headerless("<table><tr align=\"center\"><td>a</td><td>b</td></tr><tr><td>c</td><td>d</td></tr></table>")?
                        .alignments, [.center, .center])
        // The control: a header row is the twin's grid.
        let headed = Self.shortcuts.replacingOccurrences(of: "<td><kbd>⌘F</kbd></td>", with: "<th><kbd>⌘F</kbd></th>")
            .replacingOccurrences(of: "<td>Find in the document</td>", with: "<th>Find in the document</th>")
        XCTAssertNil(headerless(headed))
        XCTAssertEqual(parse(headed).count, 1)
        guard case .table(let headers, _, _, .grid)? = parse(headed).first?.content else { return XCTFail("no grid") }
        XCTAssertEqual(headers, ["<kbd>⌘F</kbd>", "Find in the document"])
    }

    /// The look: no header band, the first column fitted to its widest
    /// cell as the front-matter key column is, its cells drawn as a
    /// Markdown table's (`<kbd>`, bold, a link) in the body text colour -
    /// not the key column's literal, secondary-coloured text. The
    /// controls: the twin with a header has equal columns; front matter's
    /// key is in the secondary colour.
    func testAHeaderlessGridHasTheFrontMatterLookWithFormattedCells() throws {
        let text = try XCTUnwrap(drawnTable(Self.shortcuts))
        XCTAssertFalse(text.layout.showsHeader)
        XCTAssertEqual(text.layout.bandCount, 3)
        let renderer = MarkdownRenderer(theme: theme)
        let firstColumn = try ["<kbd>⌘F</kbd>", "<kbd>⌘G</kbd>", "<kbd>⌥⌘E</kbd>"].map {
            try NSAttributedString(renderer.renderInline($0), including: \.appKit)
        }
        XCTAssertEqual(layoutTable(text)?.fixedFirstColumnWidth,
                       TableTextBuilder.keyColumnWidth(textWidth: TableTextBuilder.naturalWidth(of: firstColumn)))
        let cells = text.layout.cellRanges
        let string = text.string
        XCTAssertEqual(string.attributedSubstring(from: cells[0][0]).string, "⌘F")
        // The key cell is drawn as the renderer draws `<kbd>` (not literal).
        let kbd = try NSAttributedString(renderer.renderInline("<kbd>⌘F</kbd>"), including: \.appKit)
        XCTAssertEqual(string.attribute(.font, at: cells[0][0].location, effectiveRange: nil) as? NSFont,
                       kbd.attribute(.font, at: 0, effectiveRange: nil) as? NSFont)
        XCTAssertEqual(string.attributedSubstring(from: cells[2][1]).string, "Edit the source in place")
        XCTAssertNotNil(string.attribute(.link, at: NSMaxRange(cells[2][1]) - 1, effectiveRange: nil))
        let plainColour = string.attribute(.foregroundColor, at: cells[0][1].location, effectiveRange: nil) as? NSColor
        let secondary = NSColor(theme.secondaryTextColor)
        XCTAssertNotEqual(plainColour, secondary)
        let boldRun = (string.string as NSString).range(of: "next")
        let bold = try XCTUnwrap(string.attribute(.font, at: boldRun.location, effectiveRange: nil) as? NSFont)
        XCTAssertTrue(bold.fontDescriptor.symbolicTraits.contains(.bold))
        // The controls.
        let headed = Self.shortcuts.replacingOccurrences(of: "<td><kbd>⌘F</kbd></td>", with: "<th><kbd>⌘F</kbd></th>")
            .replacingOccurrences(of: "<td>Find in the document</td>", with: "<th>Find in the document</th>")
        let twin = try XCTUnwrap(drawnTable(headed))
        XCTAssertTrue(twin.layout.showsHeader)
        XCTAssertNil(layoutTable(twin)?.fixedFirstColumnWidth)
        let front = try XCTUnwrap(drawnTable("---\nkey: value\nother: thing\n---\n\nText"))
        XCTAssertEqual(front.string.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor, secondary)
    }

    /// Every path that read a header until now reads none: Find counts the
    /// cells' drawn words (never a tag), a copy of the whole table or of a
    /// row is its cells' TSV with no header line invented, the RTF carries
    /// the same characters, print draws no header band - the first column
    /// fitted as the window fits it - and its height is its bands', and
    /// the PDF holds the cells' text and no tag.
    @MainActor
    func testAHeaderlessGridIsFoundCopiedAndPrintedWithoutAHeader() async throws {
        let blocks = parse(Self.shortcuts)
        XCTAssertEqual(DocumentSearch.computeMatches(in: blocks, term: "Find").matchBlockIds.count, 2)
        XCTAssertEqual(DocumentSearch.computeMatches(in: blocks, term: "⌘").matchBlockIds.count, 3)
        XCTAssertEqual(DocumentSearch.computeMatches(in: blocks, term: "kbd").matchBlockIds.count, 0)
        let text = try XCTUnwrap(drawnTable(Self.shortcuts))
        let whole = try XCTUnwrap(SelectionRows.tablePiece(text, covered: NSRange(location: 0, length: text.string.length)))
        let copied = DocumentCopyBuilder.build([whole])
        XCTAssertEqual(copied.plain, "⌘F\tFind in the document\n⌘G\tFind the next match\n⌥⌘E\tEdit the source in place")
        XCTAssertEqual(copied.rtf.string, copied.plain)
        let cells = text.layout.cellRanges
        let row = NSRange(location: cells[1][0].location, length: NSMaxRange(cells[1][1]) - cells[1][0].location)
        XCTAssertEqual(SelectionRows.tablePiece(text, covered: row).map { DocumentCopyBuilder.build([$0]).plain },
                       "⌘G\tFind the next match")

        let block = try XCTUnwrap(blocks.first)
        let printed = try XCTUnwrap(MarkdownPrintableBlockView.printedTable(block, options: .standard()))
        let bands = printed.bandHeights()
        XCTAssertNil(bands.header)
        XCTAssertEqual(bands.rows.count, 3)
        let view = MarkdownPrintableBlockView(block: block, mermaidImages: [:], options: .standard())
            .frame(width: PDFExportManager.contentWidth)
            .fixedSize(horizontal: false, vertical: true)
        let drawn = try XCTUnwrap(PrintedLayout.size(of: view))
        XCTAssertEqual(PrintRhythm.tableHeight(header: bands.header, rows: bands.rows, rule: PrintedTableBox.rule),
                       drawn.height, accuracy: 0.001)
        let widths = PrintedGrid<Text>.cellTextWidths(width: 532, columns: 2, firstColumn: 60)
        XCTAssertEqual(widths[0], 60 - 16)
        XCTAssertEqual(widths[0] + widths[1] + 2 * 2 * 8 + 1, 532, accuracy: 0.001)
        XCTAssertEqual(PrintedGrid<Text>.cellTextWidths(width: 532, columns: 2, firstColumn: 400)[0], floor(532 * 0.4) - 16)
        XCTAssertEqual(PrintedGrid<Text>.cellTextWidths(width: 532, columns: 2, firstColumn: nil),
                       Array(repeating: PrintedGrid<Text>.cellTextWidth(width: 532, columns: 2), count: 2))

        let document = await PDFExportManager.prepare(documentText: Self.shortcuts, options: .standard(fonts: .system))
        let pdf = try XCTUnwrap(PDFDocument(data: try XCTUnwrap(PDFExportManager.generateMultiPagePDF(document))))
        let page = try XCTUnwrap(pdf.page(at: 0)?.string)
        for words in ["⌘F", "Find in the document", "next", "Edit the source in place"] {
            XCTAssertTrue(page.contains(words), "\(words) in \(page)")
        }
        for tag in ["<td", "<kbd", "<b>", "<a "] { XCTAssertFalse(page.contains(tag), tag) }
    }

    /// The fitted first column gives the other columns the room: a long
    /// description wraps to fewer lines than in equal columns (the
    /// Markdown table with blank headers, no header band either), in the
    /// window and in print. A headerless grid's cells are grid cells: a
    /// formula is typeset (`needsMath`), a footnote reference returns its
    /// note's back link to the table. The controls: equal columns are
    /// taller; front matter typesets nothing.
    @MainActor
    func testAHeaderlessGridsCellsAreGridCellsInAFittedLayout() throws {
        let long = Array(repeating: "words that wrap", count: 12).joined(separator: " ")
        let html = "<table><tr><td>⌘F</td><td>\(long)</td></tr><tr><td>⌘G</td><td>\(long)</td></tr></table>"
        let equal = "|   |   |\n|---|---|\n| ⌘F | \(long) |\n| ⌘G | \(long) |"
        XCTAssertNotNil(headerless(html))
        for width in [CGFloat(360), 700] {
            let heights = [html, equal].map {
                BlockHeightMeasurer.measure(blocks: parse($0), theme: theme, fontScale: 1, contentWidth: width,
                                            math: Self.mathStub).table.heights[0]
            }
            XCTAssertLessThan(heights[0], heights[1], "window @\(Int(width))")
        }
        let printed = try [html, equal].map { markdown -> CGFloat in
            let block = try XCTUnwrap(parse(markdown).first)
            let table = try XCTUnwrap(MarkdownPrintableBlockView.printedTable(block, options: .standard()))
            let bands = table.bandHeights()
            XCTAssertNil(bands.header)
            return PrintRhythm.tableHeight(header: bands.header, rows: bands.rows, rule: PrintedTableBox.rule)
        }
        XCTAssertLessThan(printed[0], printed[1], "print")

        let renderer = MarkdownRenderer(theme: theme)
        XCTAssertTrue(TableTextBuilder.needsMath(headers: [], rows: [["$x^2$", "a"]], style: .headerlessGrid,
                                                 renderer: renderer))
        XCTAssertFalse(TableTextBuilder.needsMath(headers: [], rows: [["$x^2$", "a"]], style: .properties,
                                                  renderer: renderer))
        let cited = parse("Intro\n\n<table><tr><td>a</td><td>b[^1]</td></tr><tr><td>c</td><td>d</td></tr></table>"
                          + "\n\n[^1]: The note.")
        XCTAssertEqual(cited.count, 3)
        XCTAssertEqual(FootnoteLinks.firstReferenceRow(to: 1, in: cited, renderer: renderer), 1)
    }

    /// What a grid would draw wrong stays layout, every word kept: a single
    /// row (things side by side), a single column (a frame around lines),
    /// links alone in every cell (a layout of links or buttons, HTML or
    /// Markdown, inside inline tags too), an empty row, no text at all, and
    /// every refusal of a header table (a picture, colspan). Each beside
    /// its control, the smallest change that makes it a headerless grid.
    func testATableAGridWouldDrawWrongStaysLayout() {
        let cases: [(refused: String, control: String, words: [String], why: String)] = [
            ("<table><tr><td>Docs</td><td>API</td><td>Blog</td></tr></table>",
             "<table><tr><td>Docs</td><td>API</td><td>Blog</td></tr><tr><td>a</td><td>b</td><td>c</td></tr></table>",
             ["Docs", "API", "Blog"], "a single row"),
            ("<table><tr><td>One</td></tr><tr><td>Two</td></tr></table>",
             "<table><tr><td>One</td><td>1</td></tr><tr><td>Two</td></tr></table>", ["One", "Two"], "a single column"),
            ("<table><tr><td><a href=\"d\">Docs</a></td><td><a href=\"a\">API</a></td></tr>"
             + "<tr><td><a href=\"b\">Blog</a></td><td></td></tr></table>",
             "<table><tr><td><a href=\"d\">Docs</a></td><td>the docs</td></tr>"
             + "<tr><td><a href=\"b\">Blog</a></td><td></td></tr></table>",
             ["Docs", "API", "Blog"], "HTML links alone"),
            ("<table><tr><td>[Docs](d.md)</td><td>[API](a.md)</td></tr><tr><td>[Blog](b.md)</td><td>[FAQ](f.md)</td></tr></table>",
             "<table><tr><td>[Docs](d.md)</td><td>[API](a.md) and more</td></tr><tr><td>[Blog](b.md)</td><td>[FAQ](f.md)</td></tr></table>",
             ["Docs", "API", "Blog", "FAQ"], "Markdown links alone"),
            ("<table><tr><td><b><a href=\"d\">Docs</a></b></td><td><kbd><a href=\"a\">API</a></kbd></td></tr>"
             + "<tr><td><a href=\"b\"><kbd>Blog</kbd></a></td><td><a href=\"f\">FAQ</a></td></tr></table>",
             "<table><tr><td><b><a href=\"d\">Docs</a></b></td><td><kbd>API</kbd></td></tr>"
             + "<tr><td><a href=\"b\"><kbd>Blog</kbd></a></td><td><a href=\"f\">FAQ</a></td></tr></table>",
             ["Docs", "API", "Blog", "FAQ"], "links alone inside inline tags (buttons)"),
            ("<table><tr><td>a</td><td>b</td></tr><tr></tr><tr><td>c</td><td>d</td></tr></table>",
             "<table><tr><td>a</td><td>b</td></tr><tr><td>c</td><td>d</td></tr></table>", ["a", "b", "c", "d"],
             "an empty row"),
            ("<table><tr><td></td><td></td></tr><tr><td></td><td> </td></tr></table>",
             "<table><tr><td></td><td></td></tr><tr><td></td><td>x</td></tr></table>", [], "no text at all"),
            ("<table><tr><td><img src=\"a.png\"> Ana</td><td>b</td></tr><tr><td>c</td><td>d</td></tr></table>",
             "<table><tr><td>Ana</td><td>b</td></tr><tr><td>c</td><td>d</td></tr></table>", ["Ana", "b", "c", "d"],
             "a picture in a cell"),
            ("<table><tr><td colspan=\"2\">a</td></tr><tr><td>c</td><td>d</td></tr></table>",
             "<table><tr><td>a</td></tr><tr><td>c</td><td>d</td></tr></table>", ["a", "c", "d"], "colspan"),
        ]
        for (refused, control, words, why) in cases {
            XCTAssertEqual(tableCount(refused), 0, why)
            let drawn = (roles(refused) + texts(refused)).joined(separator: " ")
            for word in words { XCTAssertTrue(drawn.contains(word), "\(why): \(word) lost in \(roles(refused))") }
            XCTAssertNotNil(headerless(control), "control of \(why)")
        }
    }
}

// MARK: - 7. Pictures and text in one cell or layout line (#68 T9, D2)

/// A cell (or a `<p align="center">` line) that holds a picture AND text
/// draws its pictures — a run of them one row — and its text as paragraphs
/// above or below them in source order (`HTMLImageSyntax.pictureSplit`):
/// never the `<img …>` source, never half of a tag the pictures cut. An
/// opener nothing closes is the layout its line applied, never text. A
/// row whose every cell is ONE picture over its text is a row of pictures
/// with captions instead (section 10).
extension HTMLTableTests {

    /// Each text block's links as "words→destination", in order.
    private func links(_ markdown: String) -> [String] {
        parse(markdown).flatMap { block -> [String] in
            guard case .text(let text) = block.content else { return [] }
            return text.runs.compactMap { run in
                run.link.map { "\(String(text[run.range].characters))→\($0.absoluteString)" }
            }
        }
    }

    /// The links of the pictures `markdown` draws.
    private func pictureLinks(_ markdown: String) -> [String] {
        parse(markdown).compactMap { block in
            guard case .image(let url, _, _, let link) = block.content else { return nil }
            return "\(url)→\(link?.absoluteString ?? "-")"
        }
    }

    /// Picture and caption in one cell or one `<p align>` line, text
    /// before, after and between, two pictures as one row: pictures drawn,
    /// the text in source order, aligned as the cell or line is. A row of
    /// cells each a picture over its caption is one row, each caption under
    /// its own picture (1.18, O28: `PictureCaptionTests`).
    func testAPictureAndTextInOneCellAreAPictureAndAParagraph() {
        let icons = "<table>\n<tr>\n<td align=\"center\"><img src=\"swift.svg\" width=\"48\"><br>Swift</td>\n"
            + "<td align=\"center\"><img src=\"rust.svg\" width=\"48\"><br>Rust</td>\n</tr>\n</table>"
        XCTAssertEqual(roles(icons), ["row swift.svg rust.svg @C"])
        guard case .imageRow(let icon)? = parse(icons).first?.content else { return XCTFail("no row") }
        XCTAssertEqual(icon.map { $0.caption.map { String($0.text.characters) } }, ["Swift", "Rust"])
        let rows: [(String, [String])] = [
            ("<td><img src=\"a.png\"> caption text</td>", ["img a.png", "text \"caption text\""]),
            ("<td>text <img src=\"a.png\"> after</td>", ["text \"text\"", "img a.png", "text \"after\""]),
            ("<td><img src=\"a.png\"><br><img src=\"b.png\"><br>Both</td>", ["row a.png/b.png", "text \"Both\""]),
            ("<td><img src=\"a.png\">&nbsp;<img src=\"b.png\"> Both</td>", ["row a.png b.png", "text \"Both\""]),
            ("<td><b><img src=\"a.png\"> Name</b></td>", ["img a.png", "text \"Name\""]),
            ("<p align=\"center\"><img src=\"logo.png\" width=\"120\"><br>QuickMD</p>",
             ["img logo.png @C", "text \"QuickMD\" @C"]),
            ("<div align=\"center\"><img src=\"logo.png\"> trailing words</div>",
             ["img logo.png @C", "text \"trailing words\" @C"]),
            // The line's opener closed on the line below: the pair is kept.
            ("<p align=\"center\"><img src=\"logo.png\"><br>QuickMD\nmore</p>",
             ["img logo.png @C", "text \"QuickMD more\" @C"]),
            // Controls: a picture alone is the picture path's; no `src`
            // reads no picture, and the text stays as written.
            ("<table><tr><td><img src=\"a.png\"></td></tr></table>", ["img a.png"]),
            ("<td><img> text</td>", ["text \"<img> text\""]),
        ]
        for (markdown, expected) in rows {
            XCTAssertEqual(roles(markdown), expected, markdown)
        }
        XCTAssertEqual(pictureLinks("<p align=\"center\"><a href=\"https://e.com/u\">Ana <img src=\"a.png\"></a> tail"),
                       ["a.png→https://e.com/u"])
        XCTAssertEqual(links("<p align=\"center\"><a href=\"https://e.com/u\">Ana <img src=\"a.png\"></a> tail"),
                       ["Ana→https://e.com/u"])
        XCTAssertEqual(texts("<p align=\"center\"><a href=\"https://e.com/u\">Ana <img src=\"a.png\"></a> tail"),
                       ["Ana", "tail"])
    }

    /// `<p align="center">intro` with nothing closing it, and its text
    /// above a picture line, read "intro": the opener is the layout its
    /// line applied (centred), never text. One closed below keeps the
    /// pair (the inline pass draws it as nothing); a `<div>` in prose stays
    /// text (K12).
    func testALayoutOpenerNothingClosesIsNeverText() {
        let rows: [(String, [String])] = [
            ("<p align=\"center\">intro", ["text \"intro\" @C"]),
            ("<p align=\"center\">Intro text\n<img src=\"a.png\"></p>", ["text \"Intro text\" @C", "img a.png @C"]),
            ("<div align=\"center\">intro\n\nmore\n</div>", ["text \"intro\" @C", "text \"more\" @C"]),
            ("<center><b>intro</b>", ["text \"intro\" @C"]),
            ("<p align=\"center\">intro\n</p>", ["text \"intro\" @C"]),
            ("<p align=\"center\">intro\nmore</p>", ["text \"intro more\" @C"]),
            ("<p align=\"center\">intro\n<b>bold</b> more</p>", ["text \"intro bold more\" @C"]),
            ("<p align=\"center\">intro</pre> x", ["text \"intro</pre> x\" @C"]),
            ("use <div> here", ["text \"use <div> here\""]),
        ]
        for (markdown, expected) in rows {
            XCTAssertEqual(roles(markdown), expected, markdown)
        }
    }

    /// `<caption>` is a centred paragraph above what follows; `<colgroup>`
    /// and `<col>` draw nothing — one line or many. A table with them is
    /// no data table yet (T9b refuses them): its cells stay the layout.
    /// Control: a data table whose cell holds `<code>` is still a grid.
    func testACaptionIsACentredParagraphAndColumnGroupsDrawNothing() {
        XCTAssertEqual(roles("<table>\n<caption>Cap</caption>\n<colgroup><col width=\"50%\"></colgroup>\n"
                             + "<tr><td><img src=\"a.png\"></td></tr>\n</table>"),
                       ["text \"Cap\" @C", "img a.png"])
        XCTAssertEqual(roles("<table><caption>Cap</caption><col span=\"2\"><tr><td><img src=\"a.png\"></td></tr></table>"),
                       ["text \"Cap\" @C", "img a.png"])
        XCTAssertEqual(roles("<table>\n<caption>Cap</caption>\n<tr><th>A</th></tr>\n<tr><td>x</td></tr>\n</table>"),
                       ["text \"Cap\" @C", "text \"A\"", "text \"x\""])
        XCTAssertEqual(roles("<table>\n<tr><th>A</th><th>B</th></tr>\n<tr><td><code>x</code></td><td>y</td></tr>\n</table>"),
                       ["table [A]|[B]|[x]|[y]"])
        // A `<col>` has no closing tag and opens nothing: twenty of them
        // (a wide export) leave the cells' alignment its own.
        XCTAssertEqual(roles("<table>\n" + String(repeating: "<col width=\"5%\">\n", count: 20)
                             + "<tr><td align=\"center\">x</td></tr>\n</table>"),
                       ["text \"x\" @C"])
    }

    /// A reference in a picture's attribute is never drawn, so it never
    /// numbers a footnote: the note the cell's text cites is 1.
    func testAPicturesAttributesNumberNoFootnote() {
        let markdown = "<table>\n<tr><td><img src=\"a.png\" alt=\"x[^b]\"><br>See[^a]</td></tr>\n</table>\n\n"
            + "Then[^b].\n\n[^a]: A\n[^b]: B"
        XCTAssertEqual(Array(texts(markdown).prefix(2)), ["See¹", "Then²."])
    }

    /// Linear: a cell of pictures and words, a centred opener over a long
    /// paragraph and a page of lone openers each cost linear time.
    func testPicturesInTextAndLoneOpenersAreLinear() {
        let cell = CostScaling.compare(small: 625, limit: 24) { n in
            let markdown = "<td>" + String(repeating: "<a href=\"u\"><img src=\"a.png\"></a><br><sub>w</sub> ", count: n)
                + "</td>"
            return { _ = self.parse(markdown) }
        }
        XCTAssertLessThanOrEqual(cell.ratio, 24, cell.description)
        let paragraph = CostScaling.compare(small: 625, limit: 24) { n in
            let markdown = "<p align=\"center\">intro\n" + String(repeating: "more text\n", count: n) + "end"
            return { _ = self.parse(markdown) }
        }
        XCTAssertLessThanOrEqual(paragraph.ratio, 24, paragraph.description)
        let openers = CostScaling.compare(small: 625, limit: 24) { n in
            let markdown = String(repeating: "<div align=\"center\">x\nmore\n", count: n)
            return { _ = self.parse(markdown) }
        }
        XCTAssertLessThanOrEqual(openers.ratio, 24, openers.description)
    }

    /// Many lone openers on one line over many lines of text (each opener
    /// asks whether its closer stands below), and a line of many cells each
    /// led by one, also beside a picture over its caption: each name is
    /// asked once per line, so the page opens in time linear in its size.
    func testALineOfManyLoneOpenersOverLongTextIsLinear() {
        let text = { (n: Int) in String(repeating: "more text\n", count: n) }
        let shapes: [(String, (Int) -> String)] = [
            ("openers over text", { String(repeating: "<p>", count: $0) + "intro\n" + text($0) }),
            ("cells led by openers", { String(repeating: "<td><p>a</td>", count: $0) + "\n" + text($0) }),
            ("beside a captioned picture", {
                "<tr><td><img src=\"a.png\"><br>Cap</td>" + String(repeating: "<td><p>a</td>", count: $0) + "\n" + text($0)
            }),
        ]
        for (name, make) in shapes {
            let cost = CostScaling.compare(small: 250, limit: 24) { n in
                let markdown = make(n)
                return { _ = self.parse(markdown) }
            }
            XCTAssertLessThanOrEqual(cost.ratio, 24, "\(name): \(cost)")
        }
    }

    /// Thousands of tags open over thousands of pictures in one cell (every
    /// piece of text re-opens what is open): a nest deeper than any cell
    /// holds stays as written, so the page opens in linear time — also
    /// beside a picture over its caption. Up to 32 open tags the cell is
    /// still its pictures and its text.
    func testDeeplyNestedTagsOverManyPicturesAreLinear() {
        let pictures = { (n: Int) in String(repeating: "<img src=\"a.png\"> x ", count: n) }
        let shapes: [(String, (Int) -> String)] = [
            ("tags over pictures", { "<td>" + String(repeating: "<b>", count: $0) + pictures($0) + "</td>" }),
            ("beside a captioned picture", {
                "<tr><td><img src=\"a.png\"><br>Cap</td><td>" + String(repeating: "<b>", count: $0) + pictures($0)
                    + "</td></tr>"
            }),
        ]
        for (name, make) in shapes {
            let cost = CostScaling.compare(small: 250, limit: 24) { n in
                let markdown = make(n)
                return { _ = self.parse(markdown) }
            }
            XCTAssertLessThanOrEqual(cost.ratio, 24, "\(name): \(cost)")
        }
        let deep = { (n: Int) in String(repeating: "<b>", count: n) + "<img src=\"a.png\"> x <img src=\"b.png\"> y" }
        XCTAssertEqual(HTMLImageSyntax.pictureSplit(deep(32)[...])?.count, 4)
        XCTAssertNil(HTMLImageSyntax.pictureSplit(deep(33)[...]))
    }

    /// `</br>` after a picture is the break `<br>` is: the text under the
    /// picture starts on its first line, never under an empty one. A stray
    /// `</img>` draws nothing, as a browser ignores it.
    func testAClosingBreakAfterAPictureIsABreak() {
        for (closing, opening) in [
            ("<p align=\"center\"><img src=\"a.png\"></br>Caption one</p>",
             "<p align=\"center\"><img src=\"a.png\"><br>Caption one</p>"),
            ("<div><a href=\"https://x.example\"><img src=\"a.png\"></a></br>One <b>two</b></div>",
             "<div><a href=\"https://x.example\"><img src=\"a.png\"></a><br>One <b>two</b></div>"),
        ] {
            XCTAssertEqual(roles(closing), roles(opening), closing)
            XCTAssertFalse(texts(closing).contains { $0.hasPrefix("\u{2028}") || $0.hasPrefix("\n") }, closing)
        }
        XCTAssertEqual(texts("<p align=\"center\"><img src=\"a.png\"></br>Caption one</p>"), ["Caption one"])
        XCTAssertEqual(texts("<img src=\"logo.svg\">\n<a href=\"https://x.example\">Add your contributions</a>\n</img>"),
                       ["Add your contributions"])
    }

    /// An `<img` the text reads as text — escaped, in a code span — is no
    /// picture on a layout line: the line reads as 1.17 drew it, the escape
    /// and the code span whole. A tag written as a tag is still a picture.
    func testAnImgTagWrittenAsTextIsNoPicture() {
        let escaped = roles("<p align=\"center\">\\<img src=\"x.png\"> is the tag</p>")
        XCTAssertEqual(escaped, ["text \"<img src=\"x.png\"> is the tag\" @C"])
        let code = parse("<p align=\"center\">Use `<img src=\"x.png\">` to embed a picture</p>")
        XCTAssertEqual(code.count, 1)
        guard case .text(let shown) = code.first?.content else { return XCTFail("one paragraph: \(code)") }
        XCTAssertEqual(String(shown.characters), "Use <img src=\"x.png\"> to embed a picture")
        XCTAssertEqual(roles("<p align=\"center\">See <img src=\"x.png\"> here</p>").filter { $0.hasPrefix("img") },
                       ["img x.png @C"], "an <img> written as a tag is still a picture")
    }
}

// MARK: - 8. What a refused table costs (#68 T9b, review N4, N5)

/// An opener with no `</table>` ending a line before its blank line is no
/// data table, and is never read as one (`TableCloserSearch`): a refused
/// table costs what it cost before data tables were read. Work counters,
/// never the clock.
extension HTMLTableTests {

    /// Lines the data-table reader read and lines the closer search looked
    /// at while `markdown` is parsed.
    private func tableWork(_ markdown: String) -> (reads: Int, looks: Int) {
        let reads = MarkdownBlockParser.htmlTableScansForTesting.count
        let looks = MarkdownBlockParser.tableCloserScansForTesting.count
        _ = parse(markdown)
        return (MarkdownBlockParser.htmlTableScansForTesting.count - reads,
                MarkdownBlockParser.tableCloserScansForTesting.count - looks)
    }

    /// `<table>` on every line, unclosed tables every third line, unclosed
    /// one-line tables, a closer after a blank line: no opener is read, and
    /// the search looks at each line once. An accepted table is still read
    /// (the control), and many of them cost a look or two each.
    func testARefusedTableIsNeverReadAndEachLineIsLookedAtOnce() {
        let n = 600
        let shapes: [(String, String)] = [
            ("an opener on every line", String(repeating: "<table>\n", count: n)),
            ("unclosed every third line", String(repeating: "<table>\n<tr><th>a</th></tr>\n<tr><td>b</td></tr>\n", count: n / 3)),
            ("unclosed one-line tables", String(repeating: "<table><tr><th>a</th></tr><tr><td>b</td></tr>\n", count: n)),
            ("a closer after a blank line",
             "<table>\n<tr><th>A</th></tr>\n" + String(repeating: "<tr><td>x</td></tr>\n", count: n) + "\n</table>\n"),
        ]
        for (name, markdown) in shapes {
            let lines = markdown.split(separator: "\n", omittingEmptySubsequences: false).count
            let work = tableWork(markdown)
            XCTAssertEqual(work.reads, 0, name)
            XCTAssertLessThanOrEqual(work.looks, lines + 1, name)
            XCTAssertEqual(tableCount(markdown), 0, name)
        }
        let accepted = String(repeating: "<table><tr><th>A</th></tr><tr><td>x</td></tr></table>\n\n", count: n / 2)
        let work = tableWork(accepted)
        XCTAssertEqual(tableCount(accepted), n / 2)
        XCTAssertEqual(work.reads, n / 2, "each accepted table read, one line each")
        XCTAssertLessThanOrEqual(work.looks, n, "one look per table")
        let long = "<table>\n<tr><th>A</th></tr>\n" + String(repeating: "<tr><td>x</td></tr>\n", count: n) + "</table>\n"
        XCTAssertEqual(tableCount(long), 1)
        XCTAssertLessThanOrEqual(tableWork(long).looks, n + 3)
    }

    /// A `<thead align="center">` data table (review N5): its section's
    /// `align` is every column's, as `<tr align>` is (shape 7 of the twin),
    /// and a body cell's own `align` does not move its column.
    func testATheadAlignIsEveryColumnsAlignment() {
        let table = onlyTable("<table>\n<thead align=\"center\">\n<tr><th>A</th><th>B</th></tr>\n</thead>\n<tbody>\n"
                              + "<tr><td>1</td><td align=\"right\">2</td></tr>\n</tbody>\n</table>")
        XCTAssertEqual(table?.headers, ["A", "B"])
        XCTAssertEqual(table?.alignments, [.center, .center])
        XCTAssertEqual(onlyTable("<table>\n<thead align=\"right\"><tr><th>A</th></tr></thead>\n<tr><td>1</td></tr>\n</table>")?
            .alignments, [.trailing])
        // Control: without it, the first body row's cell sets its column.
        XCTAssertEqual(onlyTable("<table>\n<thead><tr><th>A</th><th>B</th></tr></thead>\n"
                                 + "<tr><td>1</td><td align=\"right\">2</td></tr>\n</table>")?.alignments,
                       [.leading, .trailing])
    }
}

// MARK: - 9. A table under its footnote's marker (#68 T9)

/// `[^f]: <table>` with the table's lines below it at the margin is ONE
/// note (`FootnoteDefinitionBody`): the cells' text in the note, as when
/// the table is written on the marker's line or indented under it. GitHub
/// ends the note at `<tr>`, leaving it empty and the cells in the body.
extension HTMLTableTests {

    func testATableUnderItsFootnoteMarkerIsThatNotesText() {
        let forms = [
            "see[^f]\n\n[^f]: <table>\n<tr><th>A</th></tr>\n<tr><td>x</td></tr>\n</table>",
            "see[^f]\n\n[^f]: <table><tr><th>A</th></tr><tr><td>x</td></tr></table>",
            "see[^f]\n\n[^f]: <table>\n    <tr><th>A</th></tr>\n    <tr><td>x</td></tr>\n    </table>",
            "see[^f]\n\n[^f]: <TABLE>\n  <TR><TH>A</TH></TR>\n<tr>\n<td>x</td>\n</tr>\n</Table >\n",
        ]
        for markdown in forms {
            let shown = texts(markdown)
            XCTAssertEqual(shown.first, "see¹", markdown)
            XCTAssertEqual(shown.count, 2, "\(markdown) -> \(shown)")
            XCTAssertTrue(shown.last?.contains("1. A x") == true, "\(markdown) -> \(shown)")
        }
    }

    /// What ends a note still ends it: the line after the table's closer, a
    /// blank line, a line no table tag leads while the table is open, and
    /// a table that is not the note's own (below its text).
    func testWhatEndsANoteStillEndsItAroundItsTable() {
        let after = roles("see[^f]\n\n[^f]: <table>\n<tr><td>x</td></tr>\n</table>\n<tr><td>y</td></tr>\n# After")
        XCTAssertTrue(after.contains("text \"y\""), "\(after)")
        XCTAssertTrue(after.contains("h1 After"), "\(after)")
        let blank = texts("see[^f]\n\n[^f]: <table>\n<tr><td>x</td></tr>\n\n<tr><td>y</td></tr>\n</table>")
        XCTAssertTrue(blank.contains("y"), "\(blank)")
        XCTAssertFalse(blank.last?.contains("y") ?? true, "\(blank)")
        let heading = roles("see[^f]\n\n[^f]: <table>\n<tr><td>x</td></tr>\n# Heading")
        XCTAssertTrue(heading.contains("h1 Heading"), "\(heading)")
        let below = roles("see[^f]\n\n[^f]: Note\n<table>\n<tr><th>A</th></tr>\n<tr><td>x</td></tr>\n</table>")
        XCTAssertTrue(below.contains("table [A]|[x]"), "\(below)")
        // A sentence after the closer's own line is the body's (GitHub,
        // 1.17), never a lazy line of the note.
        for closer in ["</table>", "</td></tr></table>", "<table><tr><td>in</td></tr></table>\n</table>"] {
            let sentence = texts("see[^f]\n\n[^f]: <table>\n<tr><td>a</td><td>b</td></tr>\n<tr><td>c</td><td>d</td></tr>\n"
                                 + closer + "\nSee the table above.")
            XCTAssertTrue(sentence.contains("See the table above."), "\(closer): \(sentence)")
            XCTAssertFalse(sentence.last?.contains("See the table") ?? true, "\(closer): \(sentence)")
            XCTAssertTrue(sentence.last?.contains("1. a b c d") == true, "\(closer): \(sentence)")
        }
    }
}

// MARK: - 10. Each cell a picture over its text: a row with captions (#68, O28)

/// A table row whose cells each hold ONE picture and then its text — the
/// all-contributors table, a row of icons over their labels — is one row
/// of pictures, each cell's text the caption under its own picture
/// (`MarkdownBlockParser.picturesOverCaptions`), as long as every caption
/// fits its column (`captionFits`); a cell of long text keeps the layout
/// lane's look, its picture over its text at the page's width.
extension HTMLTableTests {

    /// The all-contributors table as its bot writes it: `count` people,
    /// seven to a row, each with two contributions.
    private static func contributors(_ count: Int) -> String {
        var rows: [String] = []
        for start in stride(from: 0, to: count, by: 7) {
            let cells = (start..<min(start + 7, count)).map { n in
                "      <td align=\"center\" valign=\"top\" width=\"14.28%\"><a href=\"https://a.example/p\(n)\">"
                    + "<img src=\"https://avatars.example/u/\(n)?v=4\" width=\"100px;\" alt=\"Person \(n)\"/>"
                    + "<br /><sub><b>Person \(n)</b></sub></a><br /><a href=\"#code-p\(n)\" title=\"Code\">💻</a> "
                    + "<a href=\"#doc-p\(n)\" title=\"Documentation\">📖</a></td>"
            }
            rows.append("    <tr>\n" + cells.joined(separator: "\n") + "\n    </tr>")
        }
        return "<!-- ALL-CONTRIBUTORS-LIST:START - Do not remove or modify this section -->\n"
            + "<!-- prettier-ignore-start -->\n<!-- markdownlint-disable -->\n<table>\n  <tbody>\n"
            + rows.joined(separator: "\n") + "\n  </tbody>\n</table>\n\n<!-- markdownlint-restore -->\n"
            + "<!-- prettier-ignore-end -->\n\n<!-- ALL-CONTRIBUTORS-LIST:END -->"
    }

    /// The pictures of each row block: (url, width, alt, link) and the
    /// characters of its caption.
    private func captionedRows(_ markdown: String)
        -> [[(url: String, width: ImageWidth?, alt: String, link: String?, caption: String?)]] {
        parse(markdown).compactMap { block in
            guard case .imageRow(let images) = block.content else { return nil }
            return images.map { ($0.url, $0.width, $0.alt, $0.link?.absoluteString,
                                 $0.caption.map { String($0.text.characters) }) }
        }
    }

    /// Each caption's links as "words→destination", in order.
    private func captionLinks(_ markdown: String) -> [String] {
        parse(markdown).flatMap { block -> [String] in
            guard case .imageRow(let images) = block.content else { return [] }
            return images.compactMap(\.caption).flatMap { caption in
                caption.text.runs.compactMap { run in
                    run.link.map { "\(String(caption.text[run.range].characters))→\($0.absoluteString)" }
                }
            }
        }
    }

    /// The all-contributors table: each row of people is ONE row of
    /// pictures, every avatar 100 wide and linked to its person, the name
    /// (bold, linked as the avatar is) and the contributions' emoji (each
    /// its own link) its caption. The name is drawn once: no picture of
    /// its own with the alt under it, no paragraph — the alt stays the
    /// picture's (VoiceOver, copy). Seven and fourteen people: one row and
    /// two, seven captions each.
    func testTheAllContributorsTableIsARowOfAvatarsWithTheirNamesUnder() {
        let two = Self.contributors(2)
        XCTAssertEqual(roles(two), ["row https://avatars.example/u/0?v=4 https://avatars.example/u/1?v=4 @C"])
        let row = captionedRows(two).first ?? []
        XCTAssertEqual(row.map(\.width), [.points(100), .points(100)])
        XCTAssertEqual(row.map(\.alt), ["Person 0", "Person 1"])
        XCTAssertEqual(row.map(\.link), ["https://a.example/p0", "https://a.example/p1"])
        XCTAssertEqual(row.map(\.caption), ["Person 0\u{2028}💻 📖", "Person 1\u{2028}💻 📖"])
        XCTAssertEqual(captionLinks(two), ["Person 0→https://a.example/p0", "💻→#code-p0", "📖→#doc-p0",
                                           "Person 1→https://a.example/p1", "💻→#code-p1", "📖→#doc-p1"])
        guard case .imageRow(let images)? = parse(two).first?.content,
              let name = images.first?.caption?.text else { return XCTFail("no caption") }
        XCTAssertTrue(InlineSyntaxTests.structure(of: name).hasPrefix("B<https://a.example/p0>{Person 0}"),
                      "the name stays bold and linked: \(InlineSyntaxTests.structure(of: name))")
        // Copy (`SelectionRows.pieces`): each avatar's caption, its alt
        // left out as it repeats the name, so each name is copied once.
        let whole = DocumentSelection(anchor: SelectionPoint(row: 0, offset: 0), focus: SelectionPoint(row: 0, offset: 1))
        let pieces = SelectionRows.pieces(of: whole, blocks: parse(two), text: { _ in nil }, table: { _ in nil })
        XCTAssertEqual(DocumentCopyBuilder.build(pieces).plain, "Person 0\n💻 📖\n\nPerson 1\n💻 📖")
        for (people, rows) in [(7, [7]), (14, [7, 7])] {
            let blocks = captionedRows(Self.contributors(people))
            XCTAssertEqual(blocks.map(\.count), rows, "\(people) people")
            XCTAssertEqual(blocks.joined().compactMap(\.caption).count, people, "\(people) people: every name")
            XCTAssertEqual(parse(Self.contributors(people)).count, rows.count, "\(people) people: nothing else drawn")
        }
    }

    /// The anchors of a row of pictures with captions land on the row (at
    /// its top, as a heading's do), whichever way the row is written: an
    /// `id` on a caption's cell, a picture's cell or an `<img>`, an
    /// `<a name>` inside a caption — never on what follows the table,
    /// never nowhere. The control: an anchor below the table lands there.
    func testAnAnchorInACaptionedRowLandsOnTheRow() {
        let below = "\n</table>\n\n<a id=\"below\"></a>Below."
        let twoRows = "<table>\n<tr>\n<td><img src=\"a.png\" id=\"pic-a\"></td>\n<td><img src=\"b.png\"></td>\n</tr>\n"
            + "<tr>\n<td id=\"cap-a\">Light</td>\n<td><a name=\"cap-b\"></a>Dark</td>\n</tr>" + below
        let oneCell = "<table>\n<tr>\n<td id=\"cell-a\"><img src=\"a.png\" id=\"pic-a\"><br>Light<a id=\"cap-a\"></a></td>\n"
            + "<td id=\"cell-b\"><img src=\"b.png\"><br><a name=\"cap-b\"></a>Dark</td>\n"
            + "<td id=\"cell-c\"><img src=\"c.png\" id=\"pic-c\"></td>\n</tr>" + below
        let cases = [(twoRows, ["pic-a", "cap-a", "cap-b"]), (oneCell, ["cell-a", "pic-a", "cap-a", "cell-b", "cap-b", "cell-c", "pic-c"])]
        for (markdown, names) in cases {
            let blocks = parse(markdown)
            guard case .imageRow(let images)? = blocks.first?.content else {
                XCTFail("no row: \(markdown)")
                continue
            }
            XCTAssertEqual(images.compactMap(\.caption).count, 2, markdown)
            let anchors = HeadingAnchors.targets(of: blocks, renderer: MarkdownRenderer(theme: theme)).anchors
            XCTAssertEqual(anchors.filter { $0.row == 0 }.map(\.name).sorted(), names.sorted(), markdown)
            XCTAssertEqual(anchors.filter { $0.row == 0 }.map(\.place), Array(repeating: .top, count: names.count))
            XCTAssertEqual(anchors.filter { $0.name == "below" }.map(\.row), [1], markdown)
        }
    }

    /// A long row of contributor cells that is no row of pictures over
    /// captions (a text cell ends it) is read once: the one-cell form is
    /// tried at the row's first cell only, never again from each of its
    /// cells (through the linked form this lane adds).
    /// Control: the same rows without the text cell fold, every one.
    func testALongRowOfContributorCellsThatIsNoRowIsReadOnce() {
        let cells = (0..<60).map { n in
            "<td align=\"center\"><a href=\"https://a.example/p\(n)\"><img src=\"p\(n).png\" width=\"100px;\" "
                + "alt=\"P\(n)\"/><br /><sub><b>P\(n)</b></sub></a><br /><a href=\"#code-p\(n)\">💻</a></td>"
        }.joined(separator: "\n")
        func table(_ tail: String) -> String {
            "<table>\n" + Array(repeating: "<tr>\n" + cells + tail + "\n</tr>", count: 20).joined(separator: "\n") + "\n</table>"
        }
        let markdown = table("\n<td>text</td>")
        let before = MarkdownBlockParser.captionLineReads.count
        let blocks = parse(markdown)
        XCTAssertLessThanOrEqual(MarkdownBlockParser.captionLineReads.count - before,
                                 2 * markdown.split(separator: "\n").count)
        XCTAssertFalse(blocks.contains { block in
            if case .imageRow(let images) = block.content { return images.contains { $0.caption != nil } }
            return false
        })
        XCTAssertEqual(captionedRows(table("")).map { $0.filter { $0.caption != nil }.count },
                       Array(repeating: 60, count: 20))
    }

    /// A caption fits its column (`captionFits`): four lines of 16
    /// characters under a picture up to 120 pt wide (64 characters, tags
    /// and repeated spaces not counted), more under a wider one in
    /// proportion (240 pt: 128). A cell with more text keeps the layout
    /// lane's look — each picture, then its text at the page's width —
    /// the whole row, never half of it.
    func testACellOfLongTextKeepsItsPictureOverItsTextAtThePagesWidth() {
        func row(_ texts: [String], width: String = "48") -> String {
            "<table>\n<tr>\n" + texts.enumerated().map { index, text in
                "<td align=\"center\"><img src=\"i\(index).png\" width=\"\(width)\"><br>\(text)</td>"
            }.joined(separator: "\n") + "\n</tr>\n</table>"
        }
        let fits = String(repeating: "a", count: 60) + "  <b>abc</b>"   // 64 counted
        let over = String(repeating: "a", count: 61) + "  <b>abc</b>"   // 65 counted
        XCTAssertEqual(roles(row(["<b>Fast</b><br>Opens in a blink", fits])), ["row i0.png i1.png @C"])
        XCTAssertEqual(roles(row(["<b>Fast</b><br>Opens in a blink", over])),
                       ["img i0.png @C", "text \"Fast\u{2028}Opens in a blink\" @C",
                        "img i1.png @C", "text \"\(String(repeating: "a", count: 61))  abc\" @C"])
        let wide = String(repeating: "a", count: 128)
        XCTAssertEqual(roles(row(["Label", wide], width: "240")), ["row i0.png i1.png @C"])
        XCTAssertEqual(roles(row(["Label", wide + "a"], width: "240")).count, 4)
        // A percentage or no width: the 120 pt column.
        XCTAssertEqual(roles(row(["Label", over], width: "50%")).count, 4)
        // A feature grid of paragraphs.
        let paragraph = "QuickMD opens a ten megabyte file in under a second, scrolls smoothly through a hundred "
            + "thousand lines and never stalls on a formula or a diagram."
        XCTAssertEqual(roles(row([paragraph, paragraph, paragraph])).filter { $0.hasPrefix("text") }.count, 3)
    }
}
