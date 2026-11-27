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
    static let cornerRadius: CGFloat = 4
    /// The rule between two bands (header and rows, row and row) and
    /// between two cells.
    static let rule: CGFloat = 1

    func body(content: Content) -> some View {
        content
            .background(RoundedRectangle(cornerRadius: Self.cornerRadius).fill(background))
            .overlay(RoundedRectangle(cornerRadius: Self.cornerRadius).stroke(border, lineWidth: 1))
    }
}

/// A printed `.grid` table: an optional header band, rows, 1 pt rules and
/// dividers, equal columns that add up to exactly `width`, in the box.
/// `cell(row, column)` is a cell's content (`row` nil: the header); the grid
/// sets its width, alignment and padding.
struct PrintedGrid<Cell: View>: View {
    let columnCount: Int
    let rowCount: Int
    let showsHeader: Bool
    /// The table's width: the printed column it is in.
    let width: CGFloat
    let border: Color
    let headerBackground: Color
    let background: Color
    let alignment: (Int) -> Alignment
    @ViewBuilder let cell: (_ row: Int?, _ column: Int) -> Cell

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
        VStack(spacing: 0) {
            if showsHeader {
                band(row: nil)
                    // The box's own rounded shape, its top only: taller than
                    // the band and cut to it (a rectangular cut of a
                    // background — no text under it).
                    .background(RoundedRectangle(cornerRadius: PrintedTableBox.cornerRadius)
                        .fill(headerBackground)
                        .padding(.bottom, -2 * PrintedTableBox.cornerRadius)
                        .clipped())
                Rectangle().fill(border).frame(height: PrintedTableBox.rule)
            }
            ForEach(0..<rowCount, id: \.self) { row in
                band(row: row)
                if row < rowCount - 1 {
                    Rectangle().fill(border).frame(height: PrintedTableBox.rule)
                }
            }
        }
        .modifier(PrintedTableBox(background: background, border: border))
    }

    /// One band (the header, or a row): its cells and the dividers between.
    private func band(row: Int?) -> some View {
        HStack(spacing: 0) {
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
         (0..<rowCount).map { PrintedLayout.height(of: band(row: $0), width: width) })
    }
}

enum PrintedLayout {
    /// `view`'s height at `width` as print lays it out (`ImageRenderer`'s
    /// layout, nothing drawn).
    @MainActor static func height(of view: some View, width: CGFloat) -> CGFloat {
        var height: CGFloat = 0
        ImageRenderer(content: view.frame(width: width).fixedSize(horizontal: false, vertical: true))
            .render { size, _ in height = size.height }
        return height
    }
}
