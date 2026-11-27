import XCTest
import SwiftUI
import AppKit
import PDFKit

/// Printed tables whose cells wrap (v1.17; the fault was in 1.16 too): every
/// wrapped line of every cell is DRAWN, not only present in the PDF's text
/// layer, and a table is exactly as wide as its column. The grid print draws
/// (`PrintedGrid`, `PrintedTableBox`) is drawn here as the page generator
/// draws a block — `ImageRenderer` into a PDF context — and read back: each
/// word of a wrapped cell must have dark ink inside its own bounds on the
/// rasterized page. No font names, no sizes pinned, no clock.
///
/// Negative controls (each made by hand once, each fails a test here): the
/// rounded clip put back over the cells in `PrintedTableBox` (the cause) →
/// `testEveryWrappedLineOfACellIsDrawn`; a cell's text back in a flexible
/// frame → `testATableIsExactlyAsWideAsItsColumn`; the printable table drawing
/// its own grid or clip again → `testThePrintedTableIsThisGrid`; the header
/// band measured as a row → `testTheBandsAddUpToTheGrid`.
@MainActor
final class PrintedTableTests: XCTestCase {

    private let long = "a longer note that wraps onto a second line in its narrow column, and even a third one here"

    /// A grid of `columns`, header and rows given, as print lays one out in
    /// a 532 pt column (`MarkdownPrintableBlockView`'s frame).
    private func grid(header: [String]?, rows: [[String]], alignments: [Alignment] = [],
                      width: CGFloat = 532) -> some View {
        let columns = max(header?.count ?? 0, rows.map(\.count).max() ?? 0)
        let text: [TextAlignment] = alignments.map { $0 == .trailing ? .trailing : $0 == .center ? .center : .leading }
        return PrintedGrid(columnCount: columns, rowCount: rows.count, showsHeader: header != nil, width: width,
                           border: Color(white: 0.85), headerBackground: Color(white: 0.9), background: .white,
                           alignment: { $0 < alignments.count ? alignments[$0] : .leading }) { row, column in
            let source = row.map { $0 < rows.count && column < rows[$0].count ? rows[$0][column] : "" }
                ?? (column < (header?.count ?? 0) ? header![column] : "")
            Text(source)
                .font(.system(size: 14, weight: row == nil ? .semibold : .regular))
                .foregroundColor(.black)
                .multilineTextAlignment(column < text.count ? text[column] : .leading)
        }
        .frame(width: width)
        .fixedSize(horizontal: false, vertical: true)
    }

    /// A printed page: the PDF (kept: a page holds its document weakly), its
    /// first page, and that page as sRGB pixels at 4x.
    private struct Printed {
        let document: PDFDocument
        let page: PDFPage
        let pixels: [UInt8]
        let width: Int
        let height: Int
    }

    /// `view` drawn by `ImageRenderer` into a one-page PDF (margins 40, as a
    /// printed block), the page as a PDFKit page and as sRGB pixels at 4x.
    private func printed(_ view: some View) throws -> Printed {
        let data = NSMutableData()
        var box = CGRect(x: 0, y: 0, width: 612, height: 792)
        let context = try XCTUnwrap(CGContext(consumer: XCTUnwrap(CGDataConsumer(data: data)), mediaBox: &box, nil))
        context.beginPDFPage(nil)
        ImageRenderer(content: view).render { size, draw in
            context.saveGState()
            context.translateBy(x: 40, y: 792 - 40 - size.height)
            draw(context)
            context.restoreGState()
        }
        context.endPDFPage()
        context.closePDF()
        let document = try XCTUnwrap(PDFDocument(data: data as Data))
        let page = try XCTUnwrap(document.page(at: 0))
        let scale = 4, width = 612 * scale, height = 792 * scale
        let bitmap = try XCTUnwrap(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                             bytesPerRow: width * 4,
                                             space: XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB)),
                                             bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        bitmap.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1))
        bitmap.fill(CGRect(x: 0, y: 0, width: width, height: height))
        bitmap.scaleBy(x: CGFloat(scale), y: CGFloat(scale))
        bitmap.drawPDFPage(try XCTUnwrap(page.pageRef))
        let bytes = try XCTUnwrap(bitmap.data).assumingMemoryBound(to: UInt8.self)
        return Printed(document: document, page: page,
                       pixels: Array(UnsafeBufferPointer(start: bytes, count: width * height * 4)),
                       width: width, height: height)
    }

    /// The darkest pixel (lowest of r, g, b) inside `rect` (PDF points,
    /// origin bottom left) on a page rasterized at 4x.
    private func darkest(in rect: CGRect, _ page: Printed) -> Int {
        let scale = 4
        let x0 = max(0, Int(rect.minX) * scale), x1 = min(page.width, Int(rect.maxX.rounded(.up)) * scale)
        let y0 = max(0, (792 - Int(rect.maxY.rounded(.up))) * scale), y1 = min(page.height, (792 - Int(rect.minY)) * scale)
        var darkest = 255
        for y in y0..<y1 {
            for x in x0..<x1 {
                let i = (y * page.width + x) * 4
                darkest = min(darkest, Int(page.pixels[i]), Int(page.pixels[i + 1]), Int(page.pixels[i + 2]))
            }
        }
        return darkest
    }

    /// Every word of `text` that the page's text layer holds once is drawn
    /// in dark ink inside its own bounds (the text is black).
    private func assertEveryWordIsDrawn(_ text: String, on page: Printed,
                                        _ label: String, file: StaticString = #filePath, line: UInt = #line) {
        let words = Set(text.split(separator: " ").map { $0.trimmingCharacters(in: .punctuationCharacters) })
            .filter { $0.count > 3 }
        XCTAssertGreaterThan(words.count, 2, label, file: file, line: line)
        for word in words.sorted() {
            let hits = page.document.findString(word, withOptions: []).filter { $0.pages.contains(page.page) }
            XCTAssertFalse(hits.isEmpty, "\(label): \(word) is in the text layer", file: file, line: line)
            for hit in hits {
                XCTAssertLessThan(darkest(in: hit.bounds(for: page.page), page), 60,
                                  "\(label): \(word) is drawn", file: file, line: line)
            }
        }
    }

    // MARK: - Every line drawn

    func testEveryWrappedLineOfACellIsDrawn() throws {
        // The 1.16 case: three columns, the third wraps to four lines.
        let three = try printed(grid(header: ["#", "Item", "Note"],
                                     rows: [["1", "Row 1", "short"], ["2", "Row 2", long], ["3", "Row 3", "short"]],
                                     alignments: [.trailing, .leading, .leading]))
        assertEveryWordIsDrawn(long, on: three, "3 columns")
        // Two columns, the second wraps (in 1.16 two lines showed).
        let more = long + ", and more words to wrap onto the next line"
        let two = try printed(grid(header: ["Item", "Note"], rows: [["Row 1", more]]))
        assertEveryWordIsDrawn(more, on: two, "2 columns")
        // Six columns of long cells, centred and right-aligned columns, and
        // a header that wraps too.
        let header = ["A header long enough to wrap", "Second header", "Third", "Fourth", "Fifth", "Sixth"]
        let six = try printed(grid(header: header,
                                   rows: [[long, "centred words that wrap in this column", "right aligned words that wrap",
                                           "short", "another cell with words", "last column words here"]],
                                   alignments: [.leading, .center, .trailing, .leading, .center, .trailing]))
        assertEveryWordIsDrawn(long, on: six, "6 columns, leading")
        assertEveryWordIsDrawn("centred words that wrap in this column", on: six, "6 columns, centred")
        assertEveryWordIsDrawn("right aligned words that wrap", on: six, "6 columns, trailing")
        assertEveryWordIsDrawn(header[0], on: six, "6 columns, the header")
        // Headerless.
        let headerless = try printed(grid(header: nil, rows: [["key", long], ["other", "short"]]))
        assertEveryWordIsDrawn(long, on: headerless, "no header")
    }

    // MARK: - Width

    /// A long cell never makes the table wider than its column (1.16: one
    /// point wider, the right border and corners outside the page's clip).
    func testATableIsExactlyAsWideAsItsColumn() {
        for (columns, width) in [(2, CGFloat(532)), (3, 532), (4, 532), (6, 532), (3, 500.5)] {
            let row = (0..<columns).map { $0 == columns - 1 ? long : "cell \($0)" }
            let table = PrintedGrid(columnCount: columns, rowCount: 1, showsHeader: true, width: width,
                                    border: .gray, headerBackground: .gray, background: .white,
                                    alignment: { _ in .leading }) { rowIndex, column in
                Text(rowIndex == nil ? "Header \(column)" : row[column]).font(.system(size: 14))
            }
            let renderer = ImageRenderer(content: table)
            renderer.proposedSize = ProposedViewSize(width: width, height: nil)
            var size = CGSize.zero
            renderer.render { laidOut, _ in size = laidOut }
            XCTAssertEqual(size.width, width, accuracy: 0.01, "\(columns) columns in \(width)")
        }
        XCTAssertEqual(PrintedGrid<Text>.cellTextWidth(width: 532, columns: 2) * 2 + 2 * 2 * 8 + 1, 532,
                       accuracy: 0.001, "the shares, dividers and paddings add up to the column")
    }

    // MARK: - Bands (page breaks between rows)

    /// The bands print breaks a long table between (`bandHeights`) are the
    /// grid's own: with the rules between them they add up to its height —
    /// wrapped cells, a wrapping header, no header.
    func testTheBandsAddUpToTheGrid() {
        let rows = [["Row 1", long], ["Row 2", "short"], ["Row 3", long + " " + long]]
        for header in [["Item", "A header long enough to wrap in its narrow column, it goes on and on and on"], nil] {
            let table = PrintedGrid(columnCount: 2, rowCount: rows.count, showsHeader: header != nil, width: 532,
                                    border: .gray, headerBackground: .gray, background: .white,
                                    alignment: { _ in .leading }) { row, column in
                let source = row.map { rows[$0][column] } ?? header?[column] ?? ""
                Text(source).font(.system(size: 14))
            }
            let bands = table.bandHeights()
            let rules = CGFloat(rows.count - 1 + (header == nil ? 0 : 1)) * PrintedTableBox.rule
            XCTAssertEqual((bands.header ?? 0) + bands.rows.reduce(0, +) + rules,
                           PrintedLayout.height(of: table, width: 532), accuracy: 0.01, "header: \(header != nil)")
            XCTAssertEqual(bands.header == nil, header == nil)
            XCTAssertEqual(bands.rows.count, rows.count)
            XCTAssertGreaterThan(bands.rows[2], bands.rows[0], "a longer cell, a taller row")
            XCTAssertGreaterThan(bands.rows[0], bands.rows[1], "a wrapped cell, a taller row")
        }
    }

    // MARK: - The printable table uses this grid

    /// MarkdownExport.swift is not compiled here: its table view is read. It
    /// lays a grid out only through `PrintedGrid` and boxes its front-matter
    /// form through `PrintedTableBox`, never its own clip.
    func testThePrintedTableIsThisGrid() throws {
        let file = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("QuickMD/MarkdownExport.swift")
        let source = try String(contentsOf: file, encoding: .utf8)
        let start = try XCTUnwrap(source.range(of: "struct PrintableTableView"))
        let end = try XCTUnwrap(source.range(of: "// MARK:", range: start.upperBound..<source.endIndex))
        let table = String(source[start.lowerBound..<end.lowerBound])
            .components(separatedBy: "\n").filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("//") }
            .joined(separator: "\n")
        XCTAssertTrue(table.contains("PrintedGrid("), "the grid is PrintedGrid")
        XCTAssertTrue(table.contains(".modifier(PrintedTableBox("), "front matter in the same box")
        XCTAssertFalse(table.contains(".clipShape("), "no clip of its own")
        XCTAssertFalse(table.contains("HStack("), "no grid of its own")
    }
}
