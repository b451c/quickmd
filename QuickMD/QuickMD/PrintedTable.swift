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
            // the ground and the lines are cut, never the cells' text (K1).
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
/// rows (`PrintRhythm.TableSlice`) is a grid of ITS rows: equal columns make
/// a row's height its own, so the rows lay out as in the whole table.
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
    @ViewBuilder let cell: (_ row: Int?, _ column: Int) -> Cell

    init(columnCount: Int, rows: Range<Int>, showsHeader: Bool, width: CGFloat, border: Color,
         headerBackground: Color, background: Color, alignment: @escaping (Int) -> Alignment,
         leadingRule: Bool = false, trailingRule: Bool = false, roundsTop: Bool = true, roundsBottom: Bool = true,
         @ViewBuilder cell: @escaping (_ row: Int?, _ column: Int) -> Cell) {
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
        self.cell = cell
    }

    /// A cell's horizontal padding (each side).
    static var horizontalPadding: CGFloat { 8 }

    /// A cell's text width: an equal share of `width` less the 1 pt
    /// dividers, less the padding. The text is given exactly this — never a
    /// flexible frame, which a wrapped `Text` widens past a fractional share.
    static func cellTextWidth(width: CGFloat, columns: Int) -> CGFloat {
        let count = CGFloat(max(1, columns))
        return max(1, (width - (count - 1)) / count - 2 * horizontalPadding)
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

    /// One band (the header, or a row): its cells and the dividers between.
    private func band(row: Int?) -> some View {
        #if DEBUG
        PrintedGridWork.bands.record(row)
        #endif
        return HStack(spacing: 0) {
            ForEach(0..<columnCount, id: \.self) { column in
                cell(row, column)
                    .frame(width: Self.cellTextWidth(width: width, columns: columnCount), alignment: alignment(column))
                    .padding(.horizontal, Self.horizontalPadding)
                    .padding(.vertical, row == nil ? 6 : 4)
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

/// Where a block taller than a page may be cut (V3 of the rev-t8 review): a
/// cut never goes through a line of text, so no word is printed on two
/// pages, and no line is in the text of two pages (a search hit or a copy
/// on a page that does not show it). The lines are every line of text the
/// block draws — side by side ones too (a table row's cells): PDFKit's
/// lines of the block drawn alone into a one-page PDF, their ink PDFKit's
/// character boxes. A cut is allowed only in a gap no line crosses.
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

    /// Draws a block (`draw`, its render closure) alone into a one-page PDF
    /// of `size` and reads where it may be cut, from its top.
    static func cuts(drawing draw: (CGContext) -> Void, size: CGSize) -> [PrintRhythm.LineCut] {
        #if DEBUG
        scratches.record()
        #endif
        let data = NSMutableData()
        var box = CGRect(origin: .zero, size: size)
        guard let consumer = CGDataConsumer(data: data),
              let context = CGContext(consumer: consumer, mediaBox: &box, nil) else { return [] }
        context.beginPDFPage(nil)
        draw(context)
        context.endPDFPage()
        context.closePDF()
        guard let page = PDFDocument(data: data as Data)?.page(at: 0),
              let all = page.selection(for: box) else { return [] }
        let lines = all.selectionsByLine().map { $0.bounds(for: page) }.filter { !$0.isEmpty }
        // Only the boxes: past a line break `characterBounds(at:)` does not
        // index `page.string` (T3k), and no character is looked up here.
        let glyphs = (0..<page.numberOfCharacters).map { page.characterBounds(at: $0) }
        return cuts(lines: lines, glyphs: glyphs, height: size.height)
    }

    /// The gaps between `lines` (PDF space: y up, in a block `height` tall)
    /// that no line crosses — between the lines' joined vertical extents —
    /// as cuts from the block's top. A line's ink is the union of the
    /// `glyphs` (character boxes) whose middle lies in it, the line itself
    /// when none does. The slice above ends in the gap's middle, moved up
    /// to `textReach` above the lower line's ink when nearer; the slice
    /// below starts there, moved down to `textReach` below the upper line's
    /// ink; neither edge enters an ink. So the inks need to be `textReach`
    /// apart, not twice that: 14 pt body text's are about 4 pt. Closer
    /// (an accented capital under a descender: 0.6 pt): the gap's middle,
    /// not clean.
    static func cuts(lines: [CGRect], glyphs: [CGRect], height: CGFloat) -> [PrintRhythm.LineCut] {
        let extents = lines.map { (top: height - $0.maxY, bottom: height - $0.minY) }.sorted { $0.top < $1.top }
        var joined: [(top: CGFloat, bottom: CGFloat)] = []
        for extent in extents {
            if let last = joined.last, extent.top < last.bottom {
                joined[joined.count - 1].bottom = max(last.bottom, extent.bottom)
            } else {
                joined.append(extent)
            }
        }
        var ink: [(top: CGFloat, bottom: CGFloat)?] = Array(repeating: nil, count: joined.count)
        for glyph in glyphs where glyph.width > 0 && glyph.height > 0 {
            let top = height - glyph.maxY, bottom = height - glyph.minY, middle = (top + bottom) / 2
            // The last extent starting at or above the middle.
            var low = 0, high = joined.count
            while low < high {
                let probe = (low + high) / 2
                if joined[probe].top <= middle { low = probe + 1 } else { high = probe }
            }
            guard low > 0, middle <= joined[low - 1].bottom else { continue }
            ink[low - 1] = ink[low - 1].map { (min($0.top, top), max($0.bottom, bottom)) } ?? (top, bottom)
        }
        return joined.indices.dropLast().compactMap { index in
            let upper = joined[index], lower = joined[index + 1]
            guard lower.top > upper.bottom else { return nil }
            let middle = (upper.bottom + lower.top) / 2
            let above = ink[index]?.bottom ?? upper.bottom, below = ink[index + 1]?.top ?? lower.top
            let reach = textReach(lineHeight: max(upper.bottom - upper.top, lower.bottom - lower.top))
            guard below - above >= reach else {
                return PrintRhythm.LineCut(end: middle, start: middle, isClean: false)
            }
            return PrintRhythm.LineCut(end: max(above, min(middle, below - reach)),
                                       start: min(below, max(middle, above + reach)), isClean: true)
        }
    }

    #if DEBUG
    /// Unit tests only: how many scratch PDFs were drawn to read lines (one
    /// per block taller than a page, one per table row taller than one).
    static let scratches = PrintedLayout.Count()
    #endif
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
    /// no bitmap however tall it is (K4). The same size the bitmap had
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
        #if DEBUG
        measured.record()
        if let failing = failingForTesting, measured.count == failing { return nil }
        #endif
        let renderer = ImageRenderer(content: view)
        renderer.scale = 1
        var result: (size: CGSize, lineCuts: [PrintRhythm.LineCut])?
        renderer.render { laidOut, draw in
            result = (laidOut, laidOut.height > threshold ? PrintedLineCuts.cuts(drawing: draw, size: laidOut) : [])
        }
        return result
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

    final class Count: @unchecked Sendable {
        private let lock = NSLock()
        private var value = 0
        var count: Int { lock.lock(); defer { lock.unlock() }; return value }
        func record() { lock.lock(); value += 1; lock.unlock() }
        func reset() { lock.lock(); value = 0; lock.unlock() }
    }
    #endif
}
