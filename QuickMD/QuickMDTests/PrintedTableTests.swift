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
        return PrintedGrid(columnCount: columns, rows: 0..<rows.count, showsHeader: header != nil, width: width,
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

    /// E of the rev-t8 review: a row taller than a page (`topAlignedRows`)
    /// starts its cells at its top — a short cell stands on the first line
    /// of a long one, so the lines of both run from one top and share their
    /// gaps; every other row keeps its cells centred.
    func testATallRowStartsItsCellsAtItsTop() throws {
        let long = self.long
        func row(topAligned: Set<Int>) -> some View {
            PrintedGrid(columnCount: 2, rows: 0..<1, showsHeader: false, width: 532, border: Color(white: 0.85),
                        headerBackground: Color(white: 0.9), background: .white, alignment: { _ in .leading },
                        topAlignedRows: topAligned) { _, column in
                Text(column == 0 ? "Firstq " + long + " " + long : "Shortq")
                    .font(.system(size: 14)).foregroundColor(.black)
            }
            .frame(width: 532).fixedSize(horizontal: false, vertical: true)
        }
        func midY(_ word: String, _ page: Printed) throws -> CGFloat {
            let hit = try XCTUnwrap(page.document.findString(word, withOptions: []).first, word)
            return hit.bounds(for: page.page).midY
        }
        let top = try printed(row(topAligned: [0]))
        XCTAssertEqual(try midY("Shortq", top), try midY("Firstq", top), accuracy: 1, "on the long cell's first line")
        let centred = try printed(row(topAligned: [3]))
        XCTAssertGreaterThan(try midY("Firstq", centred) - midY("Shortq", centred), 10, "another row's: centred")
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
            let table = PrintedGrid(columnCount: columns, rows: 0..<1, showsHeader: true, width: width,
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
            let table = PrintedGrid(columnCount: 2, rows: 0..<rows.count, showsHeader: header != nil, width: 532,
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

    // MARK: - A page of a long table (H2 of the T3h review)

    /// A grid of `count` rows of one short line each, `rows` drawn, with
    /// the slice's furniture.
    private func longGrid(_ count: Int, rows: Range<Int>, slice: PrintRhythm.TableSlice? = nil)
        -> PrintedGrid<Text> {
        PrintedGrid(columnCount: 3, rows: slice?.rows ?? rows, showsHeader: slice?.showsHeader ?? true, width: 532,
                    border: .gray, headerBackground: .gray, background: .white, alignment: { _ in .leading },
                    leadingRule: slice?.leadingRule ?? false, trailingRule: slice?.trailingRule ?? false,
                    roundsTop: slice?.roundsTop ?? true, roundsBottom: slice?.roundsBottom ?? true) { row, column in
            Text(row.map { "row \($0) cell \(column)" } ?? "Header \(column)").font(.system(size: 14))
        }
    }

    /// Each page of a long table builds its own rows and its header only —
    /// never the whole table (which made a 600-row export quadratic) — and
    /// each slice's view is exactly its head and slice tall, so the page
    /// loop draws it unclipped where the pagination put it. Work counters,
    /// no clock: the rows a page builds are its rows; twice the rows, twice
    /// the builds (SwiftUI may build a band more than once per render: the
    /// count is compared, not pinned).
    func testAPageOfALongTableBuildsItsRowsOnly() throws {
        var totals: [Int: Int] = [:]
        for count in [150, 300] {
            let whole = longGrid(count, rows: 0..<count)
            let bands = whole.bandHeights()
            let rule = PrintedTableBox.rule
            let total = PrintedLayout.height(of: whole, width: 532)
            let breaks = try XCTUnwrap(PrintRhythm.tableBreaks(header: bands.header, rows: bands.rows, rule: rule,
                                                               total: total), "the bands add up")
            let block = PrintRhythm.Block(height: total, spacingAbove: 0, keepsWithNext: false, cuts: breaks.cuts,
                                          cutOverlap: breaks.cutOverlap, repeatedHead: breaks.repeatedHead)
            let slices = PrintRhythm.paginate([block], pageHeight: 712)
            XCTAssertGreaterThan(slices.count, 3)
            _ = PrintedGridWork.bands.take()
            var built = 0, drawn = 0
            for (index, slice) in slices.enumerated() {
                let named = try XCTUnwrap(PrintRhythm.tableSlice(offset: slice.offset, height: slice.height,
                                                                 head: slice.head, header: bands.header,
                                                                 rows: bands.rows, rule: rule), "page \(index)")
                let height = PrintedLayout.height(of: longGrid(count, rows: named.rows, slice: named), width: 532)
                let work = PrintedGridWork.bands.take()
                XCTAssertEqual(work.rows, Set(named.rows), "\(count) rows, page \(index): its rows, no other")
                XCTAssertEqual(work.header, named.showsHeader, "\(count) rows, page \(index): its header")
                let bandsBuilt = work.builds
                XCTAssertEqual(height, slice.head + slice.height, accuracy: 0.01,
                               "\(count) rows, page \(index): the slice's view is the slice")
                built += bandsBuilt
                drawn += named.rows.count
            }
            XCTAssertEqual(drawn, count, "every row once")
            totals[count] = built
        }
        let ratio = Double(totals[300] ?? 0) / Double(max(1, totals[150] ?? 0))
        XCTAssertEqual(ratio, 2, accuracy: 0.05, "linear: twice the rows, twice the work (\(totals))")
    }

    /// A slice that starts or ends inside a row taller than a page (R3 of the
    /// rev-t8 review) is a table of the rows it touches: drawn where the
    /// pagination puts it, it paints exactly what the whole table drawn and
    /// clipped to the slice painted (the page loop's way before), and the
    /// header band it repeats is the header alone, square at its top.
    func testASliceInsideATallRowIsATableOfTheRowsItTouches() throws {
        let tall = (0..<260).map { "w\($0)" }.joined(separator: " ")
        func table(_ slice: PrintRhythm.TableSlice?) -> PrintedGrid<Text> {
            PrintedGrid(columnCount: 2, rows: slice?.rows ?? 0..<40, showsHeader: slice?.showsHeader ?? true,
                        width: 532, border: .gray, headerBackground: Color(white: 0.9), background: .white,
                        alignment: { _ in .leading }, leadingRule: slice?.leadingRule ?? false,
                        trailingRule: slice?.trailingRule ?? false, roundsTop: slice?.roundsTop ?? true,
                        roundsBottom: slice?.roundsBottom ?? true) { row, column in
                Text(row.map { $0 == 12 && column == 1 ? tall : "row \($0) cell \(column)" } ?? "Header \(column)")
                    .font(.system(size: 14))
            }
        }
        let whole = table(nil)
        // As the page loop lays a block out (`printedBlock`).
        func laidOut(_ view: some View) -> some View { view.frame(width: 532).fixedSize(horizontal: false, vertical: true) }
        let bands = whole.bandHeights()
        let rule = PrintedTableBox.rule
        let total = PrintedLayout.height(of: whole, width: 532)
        let breaks = try XCTUnwrap(PrintRhythm.tableBreaks(header: bands.header, rows: bands.rows, rule: rule,
                                                           total: total))
        var block = PrintRhythm.Block(height: total, spacingAbove: 0, keepsWithNext: false, cuts: breaks.cuts,
                                      cutOverlap: breaks.cutOverlap, repeatedHead: breaks.repeatedHead)
        // Cuts inside the tall row every 50 pt (where its lines are does not
        // matter here: both ways are clipped to the same slice).
        let rowTop = try XCTUnwrap(bands.header) + rule + bands.rows[0..<12].reduce(0, +) + 12 * rule
        XCTAssertGreaterThan(bands.rows[12], 300, "row 12 is tall")
        block.lineCuts = stride(from: rowTop + 50, to: rowTop + bands.rows[12], by: 50).map {
            PrintRhythm.LineCut(end: $0, start: $0, isClean: true)
        }
        let slices = PrintRhythm.paginate([block], pageHeight: 300)
        var inRow = 0
        for (index, slice) in slices.enumerated() {
            guard PrintRhythm.tableSlice(offset: slice.offset, height: slice.height, head: slice.head,
                                         header: bands.header, rows: bands.rows, rule: rule) == nil else { continue }
            inRow += 1
            let rows = try XCTUnwrap(PrintRhythm.rowSlice(offset: slice.offset, height: slice.height, head: slice.head,
                                                          header: bands.header, rows: bands.rows, rule: rule),
                                     "slice \(index)")
            XCTAssertTrue(rows.rows.rows.contains(12), "slice \(index): it holds the tall row")
            XCTAssertLessThan(rows.rows.rows.count, 12, "slice \(index): never the whole table")
            XCTAssertEqual(rows.header != nil, slice.head > 0, "slice \(index): the header band when it repeats")
            // A header not repeated (taller than half a page): none drawn.
            let bare = PrintRhythm.rowSlice(offset: slice.offset, height: slice.height, head: 0,
                                            header: bands.header, rows: bands.rows, rule: rule)
            XCTAssertNil(bare?.header, "slice \(index): no head, no header band")
            XCTAssertEqual(bare?.rows, rows.rows, "slice \(index): the same rows")
            // The slice as the whole table drew it, and as its rows' table draws it.
            let before = try sliceBitmap(height: slice.height) { context, height in
                ImageRenderer(content: laidOut(whole)).render { size, draw in
                    context.translateBy(x: 0, y: height - size.height + slice.offset)
                    draw(context)
                }
            }
            let after = try sliceBitmap(height: slice.height) { context, height in
                ImageRenderer(content: laidOut(table(rows.rows))).render { size, draw in
                    context.translateBy(x: 0, y: height - size.height + rows.offset)
                    draw(context)
                }
            }
            let differing = zip(before, after).filter { abs(Int($0) - Int($1)) > 8 }.count
            XCTAssertLessThan(Double(differing) / Double(before.count), 0.001, "slice \(index): the same picture")
            if let header = rows.header {
                XCTAssertEqual(header.rows.count, 0, "the header alone")
                XCTAssertTrue(header.showsHeader && !header.roundsTop, "square at a continued page's top")
                XCTAssertEqual(PrintedLayout.height(of: table(header), width: 532), slice.head + rule, accuracy: 0.01)
            }
        }
        XCTAssertGreaterThan(inRow, 2, "the tall row runs over pages")
    }

    /// `draw` into a 532 x `height` pt bitmap at 4x (white, y up).
    private func sliceBitmap(height: CGFloat, _ draw: (CGContext, CGFloat) -> Void) throws -> [UInt8] {
        let width = 532 * 4, rows = Int((height * 4).rounded(.up))
        let context = try XCTUnwrap(CGContext(data: nil, width: width, height: rows, bitsPerComponent: 8,
                                              bytesPerRow: width * 4,
                                              space: XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB)),
                                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: rows))
        context.scaleBy(x: 4, y: 4)
        context.clip(to: CGRect(x: 0, y: 0, width: 532, height: height))
        draw(context, height)
        let bytes = try XCTUnwrap(context.data).assumingMemoryBound(to: UInt8.self)
        return Array(UnsafeBufferPointer(start: bytes, count: width * rows * 4))
    }

    /// Through the page generator (R3 of the rev-t8 review): a long table
    /// with one row taller than a page never lays the whole table out, and
    /// the bands it builds stay a few per row (each page of the tall row drew
    /// the whole table, clipped: 3 000 rows, 3.3 -> 8.3 s, +270 MB).
    func testATallRowInALongTableBuildsItsOwnRowsOnly() async throws {
        var rows = (1...300).map { "| \($0) | k\($0) |" }
        rows.insert("| tall | " + (0..<900).map { String(format: "tw%04d", $0) }.joined(separator: " ") + " |", at: 150)
        let document = await PDFExportManager.prepare(documentText: "| # | Key |\n|--:|---|\n" + rows.joined(separator: "\n"),
                                                      options: .standard())
        _ = PrintedGridWork.bands.take()
        let data = try XCTUnwrap(PDFExportManager.generateMultiPagePDF(document))
        let work = PrintedGridWork.bands.take()
        let pages = try XCTUnwrap(PDFDocument(data: data)).pageCount
        XCTAssertGreaterThan(pages, 12)
        XCTAssertEqual(work.rows, Set(0..<301), "every row built")
        XCTAssertLessThanOrEqual(work.grids.map(\.count).max() ?? 0, 60, "no grid of more than a page's rows")
        XCTAssertTrue(work.grids.contains { $0.contains(150) }, "the tall row drawn")
        XCTAssertLessThanOrEqual(work.builds, 6 * (301 + 1 + pages), "\(work.builds) bands built, \(pages) pages")
    }

    /// A slice is rounded only at the table's real ends, exactly as a whole
    /// table there; a cut edge keeps only its row's rule (the translucent
    /// box line is not laid over it); a continued top under the repeated
    /// header is closed square by the line a whole table has on top.
    func testASliceIsRoundedOnlyAtTheTablesEnds() throws {
        let border = Color.black.opacity(0.3)
        func grid(_ rows: Range<Int>, top: Bool, bottom: Bool, trailing: Bool) -> some View {
            PrintedGrid(columnCount: 2, rows: rows, showsHeader: true, width: 200, border: border,
                        headerBackground: Color(white: 0.9), background: .white, alignment: { _ in .leading },
                        trailingRule: trailing, roundsTop: top, roundsBottom: bottom) { row, column in
                Text(row.map { "r\($0)c\(column)" } ?? "H\(column)").font(.system(size: 12))
            }
        }
        let whole = try Bitmap(grid(0..<3, top: true, bottom: true, trailing: false))
        let first = try Bitmap(grid(0..<2, top: true, bottom: false, trailing: true))
        let middle = try Bitmap(grid(1..<2, top: false, bottom: false, trailing: true))
        let last = try Bitmap(grid(2..<3, top: false, bottom: true, trailing: false))
        // Corners, a quarter point in.
        XCTAssertEqual(whole.alpha(x: 0.25, y: 0.25), 0, "a whole table is rounded")
        XCTAssertEqual(first.pixel(x: 0.25, y: 0.25), whole.pixel(x: 0.25, y: 0.25), "the table's top: as a whole table")
        XCTAssertGreaterThan(first.alpha(x: 0.25, fromBottom: 0.25), 0, "a cut end is square")
        XCTAssertGreaterThan(middle.alpha(x: 0.25, y: 0.25), 0, "a continued top is square")
        XCTAssertGreaterThan(middle.alpha(x: 0.25, fromBottom: 0.25), 0)
        XCTAssertGreaterThan(last.alpha(x: 0.25, y: 0.25), 0)
        XCTAssertEqual(last.pixel(x: 0.25, fromBottom: 0.25), whole.pixel(x: 0.25, fromBottom: 0.25),
                       "the table's end: as a whole table")
        // A cut edge: the rule under the row, as between two rows — not darker.
        XCTAssertEqual(first.pixel(x: 100, fromBottom: 0.25), first.pixel(x: 100, fromBottom: 0.75),
                       "the cut's rule is one colour: no box line over its lower half")
        XCTAssertEqual(middle.pixel(x: 100, fromBottom: 0.25), middle.pixel(x: 100, fromBottom: 0.75))
        // A continued top: the line a whole table has on top, square.
        XCTAssertEqual(middle.pixel(x: 100, y: 0.25), whole.pixel(x: 100, y: 0.25), "the continued top's line")
        XCTAssertEqual(middle.pixel(x: 100, y: 0.75), whole.pixel(x: 100, y: 0.75), "half a line, as a whole table")
    }

    /// The header's ground stays in its band (K2 of the cells review): it is
    /// the box's rounded shape run 2 radii below the band and cut there, so
    /// without the cut the header grey lay over the first row's top. The
    /// first row's ground right under the header rule is the ground of every
    /// other row, at the table's top and on a continued page.
    func testTheHeaderGroundStaysInItsBand() throws {
        for top in [true, false] {
            let table = PrintedGrid(columnCount: 2, rows: 0..<3, showsHeader: true, width: 300,
                                    border: Color(white: 0.7), headerBackground: Color(white: 0.8),
                                    background: .white, alignment: { _ in .leading }, roundsTop: top) { row, _ in
                Text(row == nil ? "H" : "r").font(.system(size: 12))
            }
            let bands = table.bandHeights()
            let header = try XCTUnwrap(bands.header)
            let bitmap = try Bitmap(table)
            let rule = PrintedTableBox.rule
            let underHeader = header + rule + 1          // 1 pt into the first row
            let secondRow = header + rule + bands.rows[0] + rule + 1
            for x in [CGFloat(120), 280] {               // no text there: "r" sits at the left
                XCTAssertEqual(bitmap.pixel(x: x, y: underHeader), bitmap.pixel(x: x, y: secondRow),
                               "rounded top \(top), x \(x): the first row's own ground under the header")
                XCTAssertNotEqual(bitmap.pixel(x: x, y: header / 2), bitmap.pixel(x: x, y: secondRow),
                                  "the header has its own ground")
            }
        }
    }

    /// A view laid out as print lays it out (1 pt = 1 layout pixel: frames
    /// round to whole points) and drawn at 4 px/pt, read back as RGBA.
    private struct Bitmap {
        static let scale: CGFloat = 4
        let width: Int
        let heightPixels: Int
        let bytes: [UInt8]
        var height: CGFloat { CGFloat(heightPixels) / Self.scale }

        @MainActor init(_ view: some View) throws {
            let renderer = ImageRenderer(content: view.fixedSize(horizontal: false, vertical: true))
            renderer.scale = 1
            var size = CGSize.zero
            var data: [UInt8] = []
            renderer.render { rendered, draw in
                size = rendered
                let width = Int((rendered.width * Self.scale).rounded(.up))
                let height = Int((rendered.height * Self.scale).rounded(.up))
                data = [UInt8](repeating: 0, count: width * height * 4)
                data.withUnsafeMutableBytes { raw in
                    guard let context = CGContext(data: raw.baseAddress, width: width, height: height,
                                                  bitsPerComponent: 8, bytesPerRow: width * 4,
                                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return }
                    context.scaleBy(x: Self.scale, y: Self.scale)
                    draw(context)
                }
            }
            width = Int((size.width * Self.scale).rounded(.up))
            heightPixels = Int((size.height * Self.scale).rounded(.up))
            XCTAssertEqual(data.count, width * heightPixels * 4)
            bytes = data
        }

        /// The pixel at (`x`, `y`) points from the top left.
        func pixel(x: CGFloat, y: CGFloat) -> [UInt8] {
            let column = min(width - 1, Int(x * Self.scale)), row = min(heightPixels - 1, Int(y * Self.scale))
            let index = (row * width + column) * 4
            return Array(bytes[index..<(index + 4)])
        }

        func pixel(x: CGFloat, fromBottom y: CGFloat) -> [UInt8] { pixel(x: x, y: height - y) }
        func alpha(x: CGFloat, y: CGFloat) -> UInt8 { pixel(x: x, y: y)[3] }
        func alpha(x: CGFloat, fromBottom y: CGFloat) -> UInt8 { pixel(x: x, fromBottom: y)[3] }
    }

    /// The page loop draws a long table by rows (V1 of the rev-t8 review),
    /// pinned by what an export DOES, not by its source: through the page
    /// generator, every row's band is built a few times (measured, drawn on
    /// its page) plus a header per page — linear in rows and pages,
    /// never pages x rows (each page drawing the whole table, clipped,
    /// passed a source scan and every other test). `PrintedGridWork` counts
    /// the bands built; no clock.
    func testExportingALongTableBuildsItsRowsNotPagesTimesRows() async throws {
        var builds: [Int: Int] = [:]
        for count in [300, 600] {
            let markdown = "| # | Key |\n|--:|---|\n" + (1...count).map { "| \($0) | k\($0) |" }.joined(separator: "\n")
            let document = await PDFExportManager.prepare(documentText: markdown, options: .standard())
            _ = PrintedGridWork.bands.take()
            let data = try XCTUnwrap(PDFExportManager.generateMultiPagePDF(document))
            let work = PrintedGridWork.bands.take()
            let pages = try XCTUnwrap(PDFDocument(data: data)).pageCount
            XCTAssertGreaterThan(pages, 5, "\(count) rows")
            XCTAssertEqual(work.rows, Set(0..<count), "\(count) rows: every row built")
            // A render builds each band twice (SwiftUI evaluates the stack
            // twice): measuring (the whole grid, its bands alone) and drawing
            // (each page's rows and header) stay a few builds per row.
            XCTAssertLessThanOrEqual(work.builds, 6 * (count + 1 + pages),
                                     "\(count) rows, \(pages) pages: \(work.builds) bands built")
            builds[count] = work.builds
        }
        let ratio = Double(builds[600] ?? 0) / Double(max(1, builds[300] ?? 0))
        XCTAssertEqual(ratio, 2, accuracy: 0.15, "twice the rows, twice the work (\(builds))")
    }

    /// A table is measured by its bands (V2 of the rev-t8 review): the
    /// header, the rows and the rules between them add up to the height the
    /// whole table lays out to, exactly — grids with and without a header,
    /// wrapped cells, alignments, a table under a list item, front matter.
    func testATableIsMeasuredByItsBands() async throws {
        let markdown = """
            ---
            title: Front matter
            tags: [a, b]
            description: a longer value that wraps over more than one line of the key-value form, for sure, yes
            ---

            | A | B | C |
            |:--|:-:|--:|
            | \(long) | x | \(long) |
            | 1 | 2 | 3 |

            |   |   |
            |---|---|
            | headerless | \(long) |

            - item

                | In | Item |
                |----|------|
                | \(long) | y |
            """
        let document = await PDFExportManager.prepare(documentText: markdown, options: .standard())
        var tables = 0
        for block in document.blocks {
            guard let table = MarkdownPrintableBlockView.printedTable(block, options: .standard()) else { continue }
            let bands = table.bandHeights()
            let view = MarkdownPrintableBlockView(block: block, mermaidImages: [:], options: .standard())
                .frame(width: PDFExportManager.contentWidth)
                .fixedSize(horizontal: false, vertical: true)
            let whole = try XCTUnwrap(PrintedLayout.size(of: view))
            XCTAssertEqual(PrintRhythm.tableHeight(header: bands.header, rows: bands.rows, rule: PrintedTableBox.rule),
                           whole.height, accuracy: 0.001, "\(block.content)")
            tables += 1
        }
        XCTAssertEqual(tables, 4)
    }

    /// The whole grid is never laid out to measure a table (V2): a long
    /// table's export lays out only its pages' slices; a short one's lays
    /// the grid out exactly as often as drawing it once does.
    func testTheWholeGridIsNeverLaidOutToMeasureATable() async throws {
        let long = "| # | Key |\n|--:|---|\n" + (1...300).map { "| \($0) | k\($0) |" }.joined(separator: "\n")
        var document = await PDFExportManager.prepare(documentText: long, options: .standard())
        _ = PrintedGridWork.bands.take()
        XCTAssertNotNil(PDFExportManager.generateMultiPagePDF(document))
        let grids = PrintedGridWork.bands.take().grids
        XCTAssertFalse(grids.isEmpty)
        XCTAssertFalse(grids.contains(0..<300), "300 rows: never the whole grid")
        XCTAssertEqual(Set(grids.flatMap { Array($0) }), Set(0..<300), "its pages' slices")

        let short = "| # | Key |\n|--:|---|\n" + (1...10).map { "| \($0) | k\($0) |" }.joined(separator: "\n")
        document = await PDFExportManager.prepare(documentText: short, options: .standard())
        let view = MarkdownPrintableBlockView(block: document.blocks[0], mermaidImages: [:], options: document.options)
            .frame(width: PDFExportManager.contentWidth)
            .fixedSize(horizontal: false, vertical: true)
        _ = PrintedGridWork.bands.take()
        let data = NSMutableData()
        var box = CGRect(x: 0, y: 0, width: 612, height: 792)
        let context = try XCTUnwrap(CGContext(consumer: XCTUnwrap(CGDataConsumer(data: data)), mediaBox: &box, nil))
        context.beginPDFPage(nil)
        ImageRenderer(content: view).render { _, draw in draw(context) }
        context.endPDFPage()
        context.closePDF()
        let drawnOnce = PrintedGridWork.bands.take().grids.filter { $0 == 0..<10 }.count
        XCTAssertGreaterThan(drawnOnce, 0)
        XCTAssertNotNil(PDFExportManager.generateMultiPagePDF(document))
        XCTAssertEqual(PrintedGridWork.bands.take().grids.filter { $0 == 0..<10 }.count, drawnOnce,
                       "10 rows: the whole grid only as drawing it once lays it out")
    }

    // MARK: - The printable table uses this grid

    /// MarkdownExport.swift is not compiled here: its table view is read. It
    /// lays a grid out only through `PrintedGrid` and boxes its front-matter
    /// form through `PrintedTableBox`, never its own clip.
    /// A long table in a dark theme (H6): every page of rows, the header
    /// band repeated on each page it continues on, the table's ground and
    /// the page around it are the export's colours (`ExportOptions`), and no
    /// white is left anywhere; every row is in the text once, in order.
    func testALongTableInAThemePrintsEveryPageInItsColours() async throws {
        let options = ExportOptions.documentTheme(MarkdownTheme.theme(named: ThemeName.nord, colorScheme: .dark))
        let names = (0..<150).map { String(format: "r%04d", $0) }
        let document = await PDFExportManager.prepare(
            documentText: "| Name | Value |\n|---|---|\n" + names.map { "| \($0) | cell |" }.joined(separator: "\n"),
            options: options)
        let pdf = try XCTUnwrap(PDFDocument(data: try XCTUnwrap(PDFExportManager.generateMultiPagePDF(document))))
        XCTAssertGreaterThan(pdf.pageCount, 2)
        let palette = options.palette
        let page = palette.nsColor(palette.page)
        let table = MathGround.composite(palette.nsColor(palette.tableBackground), over: page)
        let header = MathGround.composite(palette.nsColor(palette.tableHeaderBackground), over: table)
        func rgb(_ color: NSColor) -> [Int] {
            let c = color.usingColorSpace(.sRGB) ?? color
            return [c.redComponent, c.greenComponent, c.blueComponent].map { Int(($0 * 255).rounded()) }
        }
        XCTAssertNotEqual(rgb(page), [255, 255, 255])
        var text: [String] = []
        for index in 0..<pdf.pageCount {
            let pdfPage = try XCTUnwrap(pdf.page(at: index))
            let context = try XCTUnwrap(CGContext(data: nil, width: 612, height: 792, bitsPerComponent: 8,
                                                  bytesPerRow: 612 * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                                  bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
            pdfPage.draw(with: .mediaBox, to: context)
            let bytes = try XCTUnwrap(context.data).assumingMemoryBound(to: UInt8.self)
            // Row 0 of the bitmap is the page's top.
            func pixel(x: Int, y: Int) -> [Int] { (0..<3).map { Int(bytes[(y * 612 + x) * 4 + $0]) } }
            func near(_ a: [Int], _ b: [Int]) -> Bool { zip(a, b).allSatisfy { abs($0 - $1) <= 4 } }
            let at = "page \(index + 1)"
            XCTAssertTrue(near(pixel(x: 8, y: 8), rgb(page)), "\(at): the page in the theme's ground")
            // Every page starts with the header band (repeated after the first),
            // in the theme's header colour, between its cells' text.
            XCTAssertTrue(near(pixel(x: 200, y: 44), rgb(header)), "\(at): the header band \(pixel(x: 200, y: 44))")
            // The rows' ground: most of a column of empty cell space.
            let column = (120..<700).map { pixel(x: 200, y: $0) }
            XCTAssertGreaterThan(column.filter { near($0, rgb(table)) }.count, column.count * 3 / 4,
                                 "\(at): the rows on the table's ground")
            var white = 0
            for offset in stride(from: 0, to: 612 * 792 * 4, by: 4) where bytes[offset] >= 250 && bytes[offset + 1] >= 250
                && bytes[offset + 2] >= 250 { white += 1 }
            XCTAssertEqual(white, 0, "\(at): no white left")
            text += (pdfPage.string ?? "").split { !$0.isLetter && !$0.isNumber }.map(String.init).filter { $0.hasPrefix("r0") }
        }
        XCTAssertEqual(text, names, "every row in the text once, in order")
    }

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
