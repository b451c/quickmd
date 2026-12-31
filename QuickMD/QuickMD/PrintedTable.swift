import PDFKit
import SwiftUI

// MARK: - Printed tables: the grid and its box (v1.17)
//
// Print and PDF draw a table through `ImageRenderer`'s vector pass. Until 1.17
// (1.16 too) a cell whose text wrapped could lose lines on paper: they were in
// the PDF's text layer (searchable) but not drawn. The cause: under the
// table's rounded clip (`clipShape(RoundedRectangle)`) that pass draws a
// wrapped `Text` line by line, each line clipped to the text's frame snapped
// to whole points; a cell at a fractional x (equal columns of a 532 pt
// column) snaps differently from line to line, so its lines come out in
// several clipped pieces — and only the first piece gets the text's colour;
// every later one is filled with whatever colour was set before it (the
// table's white background: the lines vanish; a divider's grey in a probe).
// Which line starts a new piece is the snapping's (here line 2 of a 3-column
// cell, line 3 of a 2-column one). Without the rounded clip there are no
// pieces: the box rounds its own shapes instead (`PrintedTableBox`, the
// header band's top) and clips nothing that holds text.
//
// A second fault of the same tables: a wrapped `Text` may report a width
// rounded UP past a fractional proposal, and the cell's flexible frame grew
// with it, so a long cell pushed the table 1 pt past its column — its right
// border and corners fell outside the page's clip. Each cell's text now gets
// exactly its share (`PrintedGrid.cellTextWidth`).
//
// Here rather than in MarkdownExport.swift (outside the test target by
// design) so `PrintedTableTests` draws the very grid print draws.

/// The box print draws a table in: a rounded background and a 1 pt border.
/// It clips nothing — a rounded clip over the cells lost wrapped lines (see
/// above); the header band rounds its own top (`PrintedGrid`).
struct PrintedTableBox: ViewModifier {
    let background: Color
    let border: Color
    /// A slice of a table broken between rows is rounded only at the
    /// table's real ends (`PrintRhythm.TableSlice`); a whole table at both.
    var roundsTop = true
    var roundsBottom = true
    /// A slice's top that is not the table's (a continued page under its
    /// repeated header) is closed by the box's line; a cut edge is closed
    /// by the rule of the row there, not by this.
    var closesTop = false
    static let cornerRadius: CGFloat = 4
    /// The rule between two bands (header and rows, row and row) and
    /// between two cells.
    static let rule: CGFloat = 1

    func body(content: Content) -> some View {
        if roundsTop && roundsBottom {
            content
                .background(RoundedRectangle(cornerRadius: Self.cornerRadius).fill(background))
                .overlay(RoundedRectangle(cornerRadius: Self.cornerRadius).stroke(border, lineWidth: 1))
        } else {
            // The whole table's own rounded rectangle, run past every edge
            // that is not a real end of the table (its corners and its line
            // there fall outside) and cut there: a real end is rounded exactly
            // as a whole table (`RoundedRectangle`'s corners —
            // `UnevenRoundedRectangle` is macOS 14), and a cut edge keeps only
            // its row's rule, never doubled by the translucent box line. Only
            // the ground and the lines are cut, never the cells' text.
            let past = 2 * Self.cornerRadius + Self.rule
            content
                .background(RoundedRectangle(cornerRadius: Self.cornerRadius).fill(background)
                    .padding(.top, roundsTop ? 0 : -past).padding(.bottom, roundsBottom ? 0 : -past)
                    .clipShape(PrintedSliceClip(outset: past)))
                .overlay(RoundedRectangle(cornerRadius: Self.cornerRadius).stroke(border, lineWidth: 1)
                    .padding(.top, roundsTop ? 0 : -past).padding(.bottom, roundsBottom ? 0 : -past)
                    .clipShape(PrintedSliceClip(outset: past)))
                .overlay {
                    if closesTop && !roundsTop {
                        // The box's top line, square: a stroke (never a frame
                        // print rounds to a whole point) between the sides'
                        // lines, so the corner is not painted twice; its
                        // outer half cut as the box's.
                        PrintedSliceTopLine(inset: Self.rule / 2).stroke(border, lineWidth: Self.rule)
                            .clipShape(PrintedSliceClip(outset: past))
                    }
                }
        }
    }
}

/// The top edge of a slice, `inset` in from each side.
struct PrintedSliceTopLine: Shape {
    let inset: CGFloat

    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.move(to: CGPoint(x: rect.minX + inset, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.maxX - inset, y: rect.minY))
        return path
    }
}

/// A slice's cut: its top and bottom, never its sides — the page clips the
/// sides as for every block (a table under a list item keeps its left line
/// whole, as before).
struct PrintedSliceClip: Shape {
    let outset: CGFloat

    func path(in rect: CGRect) -> Path {
        Path(rect.insetBy(dx: -outset, dy: 0))
    }
}

/// A printed `.grid` table: an optional header band, rows, 1 pt rules and
/// dividers, equal columns that add up to exactly `width`, in the box.
/// `cell(row, column)` is a cell's content (`row` nil: the header); the grid
/// sets its width, alignment and padding. A slice of a table broken between
/// rows (`PrintRhythm.TableSlice`) is a grid of ITS rows: fixed columns make
/// a row's height its own, so the rows lay out as in the whole table.
/// A `.headerlessGrid` (O29) gives `firstColumn`: column 0 is that wide
/// (capped as the window caps it) and the others share the rest equally.
struct PrintedGrid<Cell: View>: View {
    let columnCount: Int
    /// The rows drawn, as indices handed to `cell`.
    let rows: Range<Int>
    let showsHeader: Bool
    /// The table's width: the printed column it is in.
    let width: CGFloat
    let border: Color
    let headerBackground: Color
    let background: Color
    let alignment: (Int) -> Alignment
    /// A rule above the first row (a continued slice without its header),
    /// and under the last (a slice that ends at a cut).
    var leadingRule = false
    var trailingRule = false
    /// Rounded at the table's real top and bottom only.
    var roundsTop = true
    var roundsBottom = true
    /// Rows whose cells start at the row's top (`TableSlice.topAlignedRows`:
    /// rows taller than a page); every other row centres its cells.
    var topAlignedRows: Set<Int> = []
    /// An empty band this tall under the header's rule (`TableSlice.air`).
    var airBelowHeader: CGFloat = 0
    /// Each column's text width (`cellTextWidths`), computed once.
    let textWidths: [CGFloat]
    @ViewBuilder let cell: (_ row: Int?, _ column: Int) -> Cell

    init(columnCount: Int, rows: Range<Int>, showsHeader: Bool, width: CGFloat, border: Color,
         headerBackground: Color, background: Color, alignment: @escaping (Int) -> Alignment,
         leadingRule: Bool = false, trailingRule: Bool = false, roundsTop: Bool = true, roundsBottom: Bool = true,
         topAlignedRows: Set<Int> = [], airBelowHeader: CGFloat = 0, firstColumn: CGFloat? = nil,
         @ViewBuilder cell: @escaping (_ row: Int?, _ column: Int) -> Cell) {
        self.textWidths = Self.cellTextWidths(width: width, columns: columnCount, firstColumn: firstColumn)
        self.columnCount = columnCount
        self.rows = rows
        self.showsHeader = showsHeader
        self.width = width
        self.border = border
        self.headerBackground = headerBackground
        self.background = background
        self.alignment = alignment
        self.leadingRule = leadingRule
        self.trailingRule = trailingRule
        self.roundsTop = roundsTop
        self.roundsBottom = roundsBottom
        self.topAlignedRows = topAlignedRows
        self.airBelowHeader = airBelowHeader
        self.cell = cell
    }

    /// A cell's horizontal padding (each side).
    static var horizontalPadding: CGFloat { 8 }
    /// A row cell's padding above and below its text (a header cell's: 6).
    static var rowVerticalPadding: CGFloat { 4 }

    /// A cell's text width: an equal share of `width` less the 1 pt
    /// dividers, less the padding. The text is given exactly this — never a
    /// flexible frame, which a wrapped `Text` widens past a fractional share.
    static func cellTextWidth(width: CGFloat, columns: Int) -> CGFloat {
        let count = CGFloat(max(1, columns))
        return max(1, (width - (count - 1)) / count - 2 * horizontalPadding)
    }

    /// Every column's text width: `cellTextWidth` each, or — given
    /// `firstColumn`, a column's natural width with its paddings (a
    /// `.headerlessGrid`'s first column, O29) — column 0 that wide, capped
    /// at `BlockLayout.Table.keyColumnMaxFraction` of `width` as the window
    /// caps it (`FullWidthTextTable`), and the other columns an equal share
    /// of the rest less the 1 pt dividers, less the padding.
    static func cellTextWidths(width: CGFloat, columns: Int, firstColumn: CGFloat?) -> [CGFloat] {
        let count = max(1, columns)
        guard let firstColumn, count > 1 else {
            return Array(repeating: cellTextWidth(width: width, columns: count), count: count)
        }
        let first = min(firstColumn, floor(width * BlockLayout.Table.keyColumnMaxFraction))
        let others = CGFloat(count - 1)
        let share = (width - first - others) / others
        return [max(1, first - 2 * horizontalPadding)]
            + Array(repeating: max(1, share - 2 * horizontalPadding), count: count - 1)
    }

    var body: some View {
        #if DEBUG
        PrintedGridWork.bands.recordGrid(rows)
        #endif
        return stack
    }

    private var stack: some View {
        VStack(spacing: 0) {
            if showsHeader {
                band(row: nil)
                    .background(headerBand)
                Rectangle().fill(border).frame(height: PrintedTableBox.rule)
                if airBelowHeader > 0 { air }
            } else if leadingRule {
                Rectangle().fill(border).frame(height: PrintedTableBox.rule)
            }
            ForEach(rows, id: \.self) { row in
                band(row: row)
                if row < rows.upperBound - 1 || trailingRule {
                    Rectangle().fill(border).frame(height: PrintedTableBox.rule)
                }
            }
        }
        .modifier(PrintedTableBox(background: background, border: border, roundsTop: roundsTop,
                                  roundsBottom: roundsBottom, closesTop: showsHeader))
    }

    /// The header band's background: at the table's top the box's own
    /// rounded shape, its top only (taller than the band and cut to it: a
    /// rectangular cut of a background, no text under it); repeated on a
    /// continued page, square like that slice's top.
    @ViewBuilder private var headerBand: some View {
        if roundsTop {
            RoundedRectangle(cornerRadius: PrintedTableBox.cornerRadius)
                .fill(headerBackground)
                .padding(.bottom, -2 * PrintedTableBox.cornerRadius)
                .clipped()
        } else {
            Rectangle().fill(headerBackground)
        }
    }

    /// The empty band under the header's rule: the row's ground and the
    /// dividers between its columns, no text.
    private var air: some View {
        HStack(spacing: 0) {
            ForEach(0..<columnCount, id: \.self) { column in
                Color.clear
                    .frame(width: textWidths[column] + 2 * Self.horizontalPadding)
                if column < columnCount - 1 {
                    Rectangle().fill(border).frame(width: PrintedTableBox.rule)
                }
            }
        }
        .frame(height: airBelowHeader)
    }

    /// One band (the header, or a row): its cells and the dividers between.
    /// A row taller than a page (`topAlignedRows`) starts its cells at its
    /// top: their lines then have one pitch from one top, and share gaps.
    private func band(row: Int?) -> some View {
        #if DEBUG
        PrintedGridWork.bands.record(row)
        #endif
        let cellsFrom: VerticalAlignment = row.map { topAlignedRows.contains($0) } == true ? .top : .center
        return HStack(alignment: cellsFrom, spacing: 0) {
            ForEach(0..<columnCount, id: \.self) { column in
                cell(row, column)
                    .frame(width: textWidths[column], alignment: alignment(column))
                    .padding(.horizontal, Self.horizontalPadding)
                    .padding(.vertical, row == nil ? 6 : Self.rowVerticalPadding)
                if column < columnCount - 1 {
                    Rectangle().fill(border).frame(width: PrintedTableBox.rule)
                }
            }
        }
    }
}

/// What print reads of a table to break it between rows when it is taller
/// than a page (`PrintRhythm.tableBreaks`).
protocol PrintedBands {
    /// The header band (nil without one) and each row, top to bottom.
    @MainActor func bandHeights() -> (header: CGFloat?, rows: [CGFloat])
}

extension PrintedGrid: PrintedBands {
    /// Each band laid out alone at the grid's width — the very views the
    /// grid stacks, so their heights and the rules add up to the grid's.
    @MainActor func bandHeights() -> (header: CGFloat?, rows: [CGFloat]) {
        (showsHeader ? PrintedLayout.height(of: band(row: nil), width: width) : nil,
         rows.map { PrintedLayout.height(of: band(row: $0), width: width) })
    }
}

/// Where a block taller than a page may be cut: a
/// cut never goes through a line of text, so no word is printed on two
/// pages, and no line is in the text of two pages (a search hit or a copy
/// on a page that does not show it). Read from the block drawn alone into a
/// one-page PDF: its INK — every glyph's box (PDFKit's character boxes: the
/// glyph's own ink, a fraction of a point larger) and every picture it
/// paints (an emoji is a picture, not a glyph; so is a formula's image) —
/// side by side ink too (a table row's cells). A cut is allowed only in a
/// gap no ink crosses. Never PDFKit's line boxes:
/// in most fonts they touch or overlap while the ink is 2-5 pt apart
/// (Helvetica Neue, Times New Roman, Charter, Avenir Next, Baskerville,
/// Gill Sans, Courier New, Andale Mono, a line with an Arabic, Thai or
/// Devanagari word), and for some PDFKit makes one box of a whole
/// paragraph: no gap, no cut, the page ended through a line.
enum PrintedLineCuts {
    /// How near a page's clip may come to the glyphs of a line the page
    /// does not draw before PDFKit reads that line into the page's text
    /// anyway — the WHOLE line, for one glyph in reach. It grows with the
    /// type and is larger for light ink (a dark theme's text), the same in
    /// every font tried; measured 2026-11-27 on macOS 27.2 — dark ink: 1.15
    /// pt at 9 to 12 pt type, 1.2 at 14, 1.25 at 20, 1.35 at 28; light ink:
    /// 1.3 at 9, 1.35 at 11, 1.4 at 12, 1.45 at 14, 1.55 at 16, 1.6 at 20
    /// and 28. From the taller line's box (`lineHeight`, about 1.18 times
    /// the type in the system font): those figures plus 0.1 pt or more at
    /// every size measured, either ink (1.61 pt for 14 pt body text).
    static func textReach(lineHeight: CGFloat) -> CGFloat { 1.2 + lineHeight / 40 }

    /// A line's box (`textReach`'s measure) from its tallest glyph: the box
    /// is about 1.18 times the type, an ascender, a digit or a capital about
    /// 0.73 times — so never less than the box when the line holds one of
    /// those, and a bracket or an accented capital (taller) errs larger.
    static let lineHeightPerTallestGlyph: CGFloat = 1.62

    /// Draws a block (`draw`, its render closure) alone into a one-page PDF
    /// of `size` and reads where it may be cut, from its top.
    static func cuts(drawing draw: (CGContext) -> Void, size: CGSize) -> [PrintRhythm.LineCut] {
        #if DEBUG
        scratches.record()
        #endif
        guard let scratch = PrintedScratchPage(size: size, drawing: draw) else { return [] }
        return cuts(on: scratch)
    }

    /// Where the block drawn on `scratch` may be cut, from its top: its
    /// glyphs and its pictures are its ink — a formula's placeholder among
    /// them, where release's picture of it was (`PrintedFormula`). A block
    /// with formulas reads the scratch page drawn to find them
    /// (`PrintedFormula.Overlay.locate`): one drawing for both.
    static func cuts(on scratch: PrintedScratchPage) -> [PrintRhythm.LineCut] {
        guard scratch.page != nil else { return [] }
        return cuts(glyphs: scratch.glyphs, pictures: scratch.pictures, height: scratch.size.height)
    }

    /// The gaps no ink crosses (PDF space: y up, in a block `height` tall):
    /// the `glyphs` (character boxes) and `pictures` joined into runs of ink
    /// top to bottom — side by side ink in one run — and a cut between every
    /// two runs, from the block's top. The slice above ends in the gap's
    /// middle, moved up to `textReach` above the lower ink when nearer; the
    /// slice below starts there, moved down to `textReach` below the upper
    /// ink; neither edge enters an ink. So the inks need to be `textReach`
    /// apart, not twice that: 14 pt body text's are about 4 pt. Closer (an
    /// accented capital under a descender: 0.6 pt): the gap's middle, not
    /// clean. The reach is the taller line's, from the tallest glyph of
    /// either run, never less than from the block's typical run's (a line
    /// of x-height letters only).
    ///
    /// A gap between lines of TEXT that a picture crosses — CoreText draws
    /// an emoji 18 pt tall in a 17 pt line of 14 pt type, so an emoji in
    /// every line leaves no gap at all — is still where the block may be
    /// cut: in its middle, not clean. The picture is split there, nothing
    /// of it lost in a strip; the text stays whole and, the gap's half
    /// being wider than the reach, in its own page's text.
    static func cuts(glyphs: [CGRect], pictures: [CGRect], height: CGFloat) -> [PrintRhythm.LineCut] {
        let text = glyphs.filter { $0.width > 0 && $0.height > 0 }
            .map { InkRun(top: height - $0.maxY, bottom: height - $0.minY, tallest: $0.height) }
        let images = pictures.filter { $0.width > 0 && $0.height > 0 }
            .map { InkRun(top: height - $0.maxY, bottom: height - $0.minY, tallest: 0) }
        let runs = InkRun.joined(text + images)
        let tallest = runs.map(\.tallest).filter { $0 > 0 }.sorted()
        let typical = tallest.isEmpty ? 0 : tallest[tallest.count / 2]
        var cuts = zip(runs, runs.dropFirst()).map { upper, lower in
            let middle = (upper.bottom + lower.top) / 2
            let reach = textReach(lineHeight: lineHeightPerTallestGlyph * max(upper.tallest, lower.tallest, typical))
            guard lower.top - upper.bottom >= reach else {
                return PrintRhythm.LineCut(end: middle, start: middle, isClean: false)
            }
            return PrintRhythm.LineCut(end: max(upper.bottom, min(middle, lower.top - reach)),
                                       start: min(lower.top, max(middle, upper.bottom + reach)), isClean: true)
        }
        guard !images.isEmpty else { return cuts }
        let lines = InkRun.joined(text)
        for (upper, lower) in zip(lines, lines.dropFirst())
        where !cuts.contains(where: { $0.end > upper.bottom && $0.end < lower.top }) {
            let middle = (upper.bottom + lower.top) / 2
            cuts.append(PrintRhythm.LineCut(end: middle, start: middle, isClean: false))
        }
        return cuts.sorted { $0.end < $1.end }
    }

    /// A run of ink from the block's top: `top` ..< `bottom`, the tallest
    /// glyph in it (0: pictures only).
    private struct InkRun {
        var top: CGFloat
        var bottom: CGFloat
        var tallest: CGFloat

        /// `marks` joined where they overlap or touch, top to bottom.
        static func joined(_ marks: [InkRun]) -> [InkRun] {
            var runs: [InkRun] = []
            for mark in marks.sorted(by: { $0.top < $1.top }) {
                if let last = runs.last, mark.top <= last.bottom {
                    runs[runs.count - 1].bottom = max(last.bottom, mark.bottom)
                    runs[runs.count - 1].tallest = max(last.tallest, mark.tallest)
                } else {
                    runs.append(mark)
                }
            }
            return runs
        }
    }

    #if DEBUG
    /// Unit tests only: how many scratch PDFs were drawn to read lines (one
    /// per block taller than a page, one per table row taller than one).
    static let scratches = PrintedLayout.Count()
    #endif
}

/// A printed block drawn ALONE, once, onto a page of its size — a one-page
/// PDF, or one page of a printed page's scratch document (`Batch`) — origin
/// at its bottom left, y up: what the export reads to learn where
/// the block's ink lies (`PrintedLineCuts`), where its formulas'
/// placeholders landed (`PrintedFormula.Overlay`) and where its links are
/// (`PrintedLinks.locate`). A block with formulas is drawn here
/// once for all three; one without keeps release's drawings (one for its
/// cuts when it is taller than a page, one for its links).
final class PrintedScratchPage {
    let size: CGSize
    /// The scratch document the page is in, and its number there (from 1).
    private let document: Document
    private let number: Int

    /// The PDF the page is in: one block alone, or a printed page's blocks
    /// (`Batch`), read once by PDFKit and once by Core Graphics.
    private final class Document {
        let data: Data
        private(set) lazy var pdf: PDFDocument? = PDFDocument(data: data)
        private(set) lazy var drawn: CGPDFDocument? = CGDataProvider(data: data as CFData).flatMap { CGPDFDocument($0) }

        init(data: Data) {
            self.data = data
        }
    }

    private init(document: Document, number: Int, size: CGSize) {
        self.document = document
        self.number = number
        self.size = size
    }

    /// `draw` (a render closure) into a one-page PDF of `size`; nil when
    /// no PDF context can be made.
    convenience init?(size: CGSize, drawing draw: (CGContext) -> Void) {
        let data = NSMutableData()
        var box = CGRect(origin: .zero, size: size)
        guard let consumer = CGDataConsumer(data: data),
              let context = CGContext(consumer: consumer, mediaBox: &box, nil) else { return nil }
        context.beginPDFPage(nil)
        draw(context)
        context.endPDFPage()
        context.closePDF()
        self.init(document: Document(data: data as Data), number: 1, size: size)
    }

    /// PDFKit's reading of the page (its characters, for cuts and links).
    private(set) lazy var page: PDFPage? = document.pdf?.page(at: number - 1)

    /// Every character's box on the page (cuts, a link's underline under a
    /// formula). Only the boxes: past a line break `characterBounds(at:)`
    /// does not index `page.string`, and no character is looked up.
    private(set) lazy var glyphs: [CGRect] = page.map { read in
        (0..<read.numberOfCharacters).map { read.characterBounds(at: $0) }
    } ?? []

    /// Core Graphics' page (its content stream, for pictures).
    private(set) lazy var drawn: CGPDFPage? = document.drawn?.page(at: number)

    /// Every picture the page paints, forms included (`PrintedPictures`),
    /// in drawing order.
    private(set) lazy var pictures: [CGRect] = classified?.map(\.rect) ?? drawn.map(PrintedPictures.rects(on:)) ?? []

    /// The formulas' placeholders among them, in drawing order: the clear
    /// pictures (`PrintedPictures.Picture.isClear`) — never a block's own
    /// picture (an emoji, an image), whatever its size.
    var placeholders: [CGRect] {
        if classified == nil { classified = drawn.map(PrintedPictures.pictures(on:)) ?? [] }
        return (classified ?? []).filter(\.isClear).map(\.rect)
    }

    /// The formulas in link text found on the page (`PrintedFormula.Overlay`):
    /// each link's address and where its formula is drawn, known by the
    /// drawing — also where no character stands beside the formula to find
    /// its link by (`PrintedLinks.formulaLinks`).
    var linkedFormulas: [(link: URL, rect: CGRect)] = []

    /// The page's pictures told apart, read once a formula asks (a page
    /// without formulas is read as before: `pictures`).
    private var classified: [PrintedPictures.Picture]?

    /// Blocks drawn onto ONE scratch document, a page each in its own size,
    /// written and read once (`PrintedFormula.locate`: a printed page's
    /// blocks with formulas): a scratch document's fixed costs — its
    /// fonts and colour spaces written, the document read back — once per
    /// printed page, not once per block.
    final class Batch {
        private let data = NSMutableData()
        private let context: CGContext
        private var sizes: [CGSize] = []

        init?() {
            var box = CGRect(x: 0, y: 0, width: 1, height: 1)
            guard let consumer = CGDataConsumer(data: data),
                  let context = CGContext(consumer: consumer, mediaBox: &box, nil) else { return nil }
            self.context = context
        }

        /// `draw` (a render closure) onto a page of its own, `size` big.
        func add(size: CGSize, drawing draw: (CGContext) -> Void) {
            var box = CGRect(origin: .zero, size: size)
            let info = [kCGPDFContextMediaBox as String: NSData(bytes: &box, length: MemoryLayout<CGRect>.size)]
            context.beginPDFPage(info as CFDictionary)
            draw(context)
            context.endPDFPage()
            sizes.append(size)
        }

        /// The document written; its pages, in the order they were added.
        func close() -> [PrintedScratchPage] {
            context.closePDF()
            let document = Document(data: data as Data)
            return sizes.enumerated().map { number, size in
                PrintedScratchPage(document: document, number: number + 1, size: size)
            }
        }
    }
}

/// The pictures a one-page PDF paints, as rectangles on the page (PDF
/// space): every image XObject, under the transform it is drawn with,
/// inside forms too — a form names its pictures in its OWN resources (a
/// quote's or an alert's text sits in one). An emoji and a formula's image
/// are pictures here, never glyphs: `PrintedLineCuts` counts them as ink.
enum PrintedPictures {
    /// A picture and whether it is CLEAR: an image whose soft mask is all
    /// zero, nothing of it shows — a formula's placeholder (`PrintedFormula`),
    /// which SwiftUI rasterizes as a fully transparent image.
    struct Picture {
        let rect: CGRect
        let isClear: Bool
    }

    private final class Scan {
        var transforms: [CGAffineTransform] = [.identity]
        var pictures: [Picture] = []
        let table: CGPDFOperatorTableRef
        /// Whether pictures are told apart (`isClear`); each image read once.
        let classifies: Bool
        var clear: [CGPDFStreamRef: Bool] = [:]
        var transform: CGAffineTransform { transforms.last ?? .identity }
        init(table: CGPDFOperatorTableRef, classifies: Bool) {
            self.table = table
            self.classifies = classifies
        }

        func isClear(_ image: CGPDFStreamRef, _ dictionary: CGPDFDictionaryRef) -> Bool {
            if let known = clear[image] { return known }
            var mask: CGPDFStreamRef?
            var format = CGPDFDataFormat.raw
            var answer = false
            if CGPDFDictionaryGetStream(dictionary, "SMask", &mask), let mask,
               let samples = CGPDFStreamCopyData(mask, &format) as Data?, format == .raw {
                answer = !samples.isEmpty && !samples.contains { $0 != 0 }
            }
            clear[image] = answer
            return answer
        }
    }

    static func rects(in data: Data) -> [CGRect] {
        guard let provider = CGDataProvider(data: data as CFData), let document = CGPDFDocument(provider),
              let page = document.page(at: 1) else { return [] }
        return rects(on: page)
    }

    /// The pictures `page` paints (`rects(in:)` for any page of a document).
    static func rects(on page: CGPDFPage) -> [CGRect] {
        scan(page, classifying: false).map(\.rect)
    }

    /// The pictures `page` paints, each told clear or not (`Picture`).
    static func pictures(on page: CGPDFPage) -> [Picture] {
        scan(page, classifying: true)
    }

    private static func scan(_ page: CGPDFPage, classifying: Bool) -> [Picture] {
        guard let table = CGPDFOperatorTableCreate() else { return [] }
        defer { CGPDFOperatorTableRelease(table) }
        let scan = Scan(table: table, classifies: classifying)
        CGPDFOperatorTableSetCallback(table, "q") { _, info in
            guard let info else { return }
            let scan = Unmanaged<Scan>.fromOpaque(info).takeUnretainedValue()
            scan.transforms.append(scan.transform)
        }
        CGPDFOperatorTableSetCallback(table, "Q") { _, info in
            guard let info else { return }
            let scan = Unmanaged<Scan>.fromOpaque(info).takeUnretainedValue()
            if scan.transforms.count > 1 { scan.transforms.removeLast() }
        }
        CGPDFOperatorTableSetCallback(table, "cm") { scanner, info in
            guard let info else { return }
            let scan = Unmanaged<Scan>.fromOpaque(info).takeUnretainedValue()
            var values = [CGPDFReal](repeating: 0, count: 6)
            for index in (0..<6).reversed() { CGPDFScannerPopNumber(scanner, &values[index]) }
            let matrix = CGAffineTransform(a: values[0], b: values[1], c: values[2], d: values[3],
                                           tx: values[4], ty: values[5])
            scan.transforms[scan.transforms.count - 1] = matrix.concatenating(scan.transform)
        }
        CGPDFOperatorTableSetCallback(table, "Do") { scanner, info in
            guard let info else { return }
            let scan = Unmanaged<Scan>.fromOpaque(info).takeUnretainedValue()
            var name: UnsafePointer<CChar>?
            var stream: CGPDFStreamRef?
            var subtype: UnsafePointer<CChar>?
            let parent = CGPDFScannerGetContentStream(scanner)
            guard CGPDFScannerPopName(scanner, &name), let name,
                  let object = CGPDFContentStreamGetResource(parent, "XObject", name),
                  CGPDFObjectGetValue(object, .stream, &stream), let stream,
                  let dictionary = CGPDFStreamGetDictionary(stream),
                  CGPDFDictionaryGetName(dictionary, "Subtype", &subtype), let subtype else { return }
            if String(cString: subtype) == "Image" {
                scan.pictures.append(Picture(rect: CGRect(x: 0, y: 0, width: 1, height: 1).applying(scan.transform),
                                             isClear: scan.classifies && scan.isClear(stream, dictionary)))
                return
            }
            var array: CGPDFArrayRef?
            var form = CGAffineTransform.identity
            if CGPDFDictionaryGetArray(dictionary, "Matrix", &array), let array {
                var values = [CGPDFReal](repeating: 0, count: 6)
                for index in 0..<6 { CGPDFArrayGetNumber(array, index, &values[index]) }
                form = CGAffineTransform(a: values[0], b: values[1], c: values[2], d: values[3],
                                         tx: values[4], ty: values[5])
            }
            scan.transforms.append(form.concatenating(scan.transform))
            var resources: CGPDFDictionaryRef?
            CGPDFDictionaryGetDictionary(dictionary, "Resources", &resources)
            let child = CGPDFContentStreamCreateWithStream(stream, resources ?? dictionary, parent)
            let inner = CGPDFScannerCreate(child, scan.table, info)
            CGPDFScannerScan(inner)
            CGPDFScannerRelease(inner)
            CGPDFContentStreamRelease(child)
            scan.transforms.removeLast()
        }
        let content = CGPDFContentStreamCreateWithPage(page)
        let scanner = CGPDFScannerCreate(content, table, Unmanaged.passUnretained(scan).toOpaque())
        CGPDFScannerScan(scanner)
        CGPDFScannerRelease(scanner)
        CGPDFContentStreamRelease(content)
        return scan.pictures
    }
}

#if DEBUG
/// Unit tests only: which bands (the header: nil, or a row) the printed
/// grids built, and how many times — the work a page of a long table costs
/// (`PrintedTableTests`).
enum PrintedGridWork {
    static let bands = Counter()

    final class Counter: @unchecked Sendable {
        private let lock = NSLock()
        private var builds = 0
        private var rows: Set<Int> = []
        private var header = false
        private var grids: [Range<Int>] = []

        func record(_ row: Int?) {
            lock.lock()
            builds += 1
            if let row { rows.insert(row) } else { header = true }
            lock.unlock()
        }

        /// A grid of `rows` laid out (its body built).
        func recordGrid(_ rows: Range<Int>) {
            lock.lock()
            grids.append(rows)
            lock.unlock()
        }

        /// What was built since the last call: bands, and the grids whose
        /// body was built, by their rows.
        func take() -> (builds: Int, rows: Set<Int>, header: Bool, grids: [Range<Int>]) {
            lock.lock()
            defer {
                builds = 0
                rows = []
                header = false
                grids = []
                lock.unlock()
            }
            return (builds, rows, header, grids)
        }
    }
}
#endif

enum PrintedLayout {
    /// `view`'s height at `width` as print lays it out (`ImageRenderer`'s
    /// layout, nothing drawn).
    @MainActor static func height(of view: some View, width: CGFloat) -> CGFloat {
        #if DEBUG
        heights.record()
        if let zero = zeroHeightForTesting, heights.count == zero { return 0 }
        #endif
        var height: CGFloat = 0
        ImageRenderer(content: view.frame(width: width).fixedSize(horizontal: false, vertical: true))
            .render { size, _ in height = size.height }
        return height
    }

    /// `view`'s size as the page generator lays a block out (`ImageRenderer`
    /// at scale 1, the scale it draws at): its layout only, nothing drawn —
    /// no bitmap however tall it is. The same size the bitmap had
    /// (`PrintedTextTests`). Nil when the renderer hands no layout: the
    /// export then fails, never leaves the block out.
    @MainActor static func size(of view: some View) -> CGSize? {
        measure(view, cutsPast: .infinity)?.size
    }

    /// `view`'s size as `size(of:)` takes it and, when it is taller than
    /// `threshold` (a page: it will be sliced), where it may be cut between
    /// its lines (`PrintedLineCuts`) — read from the same render drawn
    /// into a scratch PDF, never a second layout.
    @MainActor static func measure(_ view: some View, cutsPast threshold: CGFloat)
        -> (size: CGSize, lineCuts: [PrintRhythm.LineCut])? {
        measureKeepingRenderer(view, cutsPast: threshold).map { ($0.size, $0.lineCuts) }
    }

    /// `measure`, and the renderer that laid the view out: the page
    /// generator draws the block with it (every slice of it), so the block
    /// is laid out once per export (a new renderer per drawing laid the
    /// view out again — a short block twice, a tall one once per page).
    /// A renderer drawn again draws the very same thing: the PDFs of 57
    /// documents in two looks came out byte for byte as with a new renderer
    /// per drawing (dates and file id aside).
    ///
    /// `formulas`: the block's formulas (nil: it has none). Where they
    /// land is found on a scratch page — the block's first drawing, its only
    /// extra one, its links read there too (`Overlay.scratch`): for a block
    /// taller than a page now, from this render, the page its cuts are read
    /// from; for any other, with its printed page's blocks
    /// (`PrintedFormula.locate`), just before that page is drawn.
    @MainActor static func measureKeepingRenderer(_ view: some View, cutsPast threshold: CGFloat)
        -> (size: CGSize, lineCuts: [PrintRhythm.LineCut], renderer: ImageRenderer<AnyView>,
            formulas: PrintedFormula.Overlay?)? {
        #if DEBUG
        measured.record()
        if let failing = failingForTesting, measured.count == failing { return nil }
        #endif
        let renderer = ImageRenderer(content: AnyView(view))
        renderer.scale = 1
        var result: (size: CGSize, lineCuts: [PrintRhythm.LineCut], formulas: PrintedFormula.Overlay?)?
        PrintedFormula.Overlay.collecting {
            renderer.render { laidOut, draw in
                guard let formulas = PrintedFormula.Overlay.collected else {
                    result = (laidOut, laidOut.height > threshold ? PrintedLineCuts.cuts(drawing: draw, size: laidOut) : [],
                              nil)
                    return
                }
                guard laidOut.height > threshold else {
                    result = (laidOut, [], formulas)
                    return
                }
                // Formulas that cannot be found would print as their empty
                // placeholders: no size, so the export fails (as for any
                // block), never a page without them.
                guard let scratch = formulas.locate(size: laidOut, draw: draw) else { return }
                result = (laidOut, PrintedLineCuts.cuts(on: scratch), formulas)
            }
        }
        return result.map { ($0.size, $0.lineCuts, renderer, $0.formulas) }
    }

    #if DEBUG
    /// Unit tests only: how many sizes were taken (`size(of:)`), and the one
    /// (1-based) that is to fail — process-wide, set and restored by a test.
    static let measured = Count()
    static var failingForTesting: Int?
    /// Unit tests only: how many heights were taken (`height(of:)`: a
    /// table's bands), and the one (1-based) that is to come out 0 — a band
    /// the renderer gave no layout for. Process-wide, set and restored by a
    /// test.
    static let heights = Count()
    static var zeroHeightForTesting: Int?

    /// Unit tests only: the page generator's autorelease pools (t9's bisect:
    /// nothing drained the pool between renders, so every render's CoreText
    /// objects lived until the export ended). Each render of a block or a
    /// segment starts here, inside its own pool, and leaves one token in it
    /// — as a render leaves its lines and runs; `pool.mostAlive` is the most
    /// tokens of earlier renders still alive when one starts: 0 when every
    /// render's pool is drained before the next.
    static let pool = PoolCount()

    /// Unit tests only: the segments the page generator draws with new
    /// renderers (a table's pages and a table drawn whole only — every
    /// other block is drawn by the renderer that measured it), and the most
    /// measuring renderers it held at once (a page's blocks, never the
    /// document's).
    static let drawingRenderers = Count()
    static let keptRenderers = Peak()

    static func renderStarts() {
        pool.started()
        _ = Unmanaged.passRetained(PoolToken()).autorelease()
    }

    final class PoolToken: NSObject {
        deinit { PrintedLayout.pool.ended() }
    }

    final class PoolCount: @unchecked Sendable {
        private let lock = NSLock()
        private var alive = 0
        private var baseline = 0
        private var most = 0
        private var count = 0
        /// The most tokens alive at a render's start since `reset`, and the
        /// renders started since then.
        var mostAlive: Int { lock.lock(); defer { lock.unlock() }; return most }
        var renders: Int { lock.lock(); defer { lock.unlock() }; return count }
        func started() {
            lock.lock()
            most = max(most, alive - baseline)
            alive += 1
            count += 1
            lock.unlock()
        }
        func ended() { lock.lock(); alive -= 1; lock.unlock() }
        func reset() { lock.lock(); baseline = alive; most = 0; count = 0; lock.unlock() }
    }

    final class Count: @unchecked Sendable {
        private let lock = NSLock()
        private var value = 0
        var count: Int { lock.lock(); defer { lock.unlock() }; return value }
        func record(_ amount: Int = 1) { lock.lock(); value += amount; lock.unlock() }
        func reset() { lock.lock(); value = 0; lock.unlock() }
    }

    final class Peak: @unchecked Sendable {
        private let lock = NSLock()
        private var value = 0
        /// The largest value seen since `reset`.
        var most: Int { lock.lock(); defer { lock.unlock() }; return value }
        func saw(_ count: Int) { lock.lock(); value = max(value, count); lock.unlock() }
        func reset() { lock.lock(); value = 0; lock.unlock() }
    }
    #endif
}
