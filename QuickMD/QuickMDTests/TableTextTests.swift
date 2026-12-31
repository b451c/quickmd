import XCTest
import SwiftUI
import AppKit
import PDFKit

/// v1.13 TS-T1: a table is one NSTextView over a TextKit 1 `NSTextTable`.
///
/// Two things are pinned here:
/// 1. The string layout (TS-D4) — the row's selectable string, so its offsets
///    are what the document selection, copy and search index into: header band
///    first (only when shown), then rows, left to right; one paragraph per
///    cell; ragged rows padded; `cellRanges` / bands / `cell(containing:)`.
/// 2. Parity (TS-D3) — the row is `.exact`, so the measurer's height must be
///    the height the table really takes in a text view configured as
///    `TableTextView` is (`configureForSelfSizing` +
///    `installDocumentSelectionLayoutManager`), laid out through its DISPLAY
///    container at the same width. `TableTextView` itself lives with the views
///    (not compiled into this target); its only height-relevant code is
///    `TableTextBuilder.tableHeight`, used on both sides here.
final class TableTextTests: XCTestCase {

    private var theme: MarkdownTheme { MarkdownTheme.cached(for: .light) }

    /// The table prototype's fixtures (2026-10-22) plus a header-only table.
    private static let fixtures: [(name: String, markdown: String)] = [
        ("simple", """
        | Name | Role | Since |
        |------|------|-------|
        | Ada | Engineer | 2019 |
        | Grace | Admiral | 1943 |
        | Linus | Maintainer | 1991 |
        """),
        ("rich", """
        | Feature | Description | Status |
        |:--------|:-----------:|-------:|
        | **Search** | Finds every occurrence across the document, including text inside tables, and highlights the focused one while you step with Cmd-G | `done` |
        | Links | See [the docs](https://example.com/docs) for the full list of supported inline syntax, which wraps onto several lines at narrow widths | **beta** |
        | Code | `let x = renderer.renderInline(cell)` sits inline with regular text and must wrap with it | ok |
        """),
        ("headerless-ragged", """
        | | | |
        |---|---|---|
        | a | b |
        | one | two | three | four |
        | only |
        """),
        ("six-columns", """
        | Column 0 | Column 1 | Column 2 | Column 3 | Column 4 | Column 5 |
        |---|---|---|---|---|---|
        | Cell 0,0 | Cell 0,1 | **Row 0** has `code` and a longer description that wraps at narrower widths | Cell 0,3 | Cell 0,4 | Cell 0,5 |
        | Cell 1,0 | Cell 1,1 | **Row 1** has `code` and a longer description that wraps at narrower widths | Cell 1,3 | Cell 1,4 | Cell 1,5 |
        """),
        ("header-only", """
        | Lonely | Header |
        |---|---|
        """),
    ]

    private struct Table {
        let block: MarkdownBlock
        let headers: [String]
        let rows: [[String]]
        let alignments: [TextAlignment]
        var style: TableStyle = .grid
    }

    private func table(_ markdown: String, fontScale: CGFloat = 1) -> Table {
        let blocks = MarkdownBlockParser(theme: theme, fontScale: fontScale).parse(markdown)
        for block in blocks {
            if case .table(let headers, let rows, let alignments, let style) = block.content {
                return Table(block: block, headers: headers, rows: rows, alignments: alignments, style: style)
            }
        }
        XCTFail("no table in fixture")
        return Table(block: blocks[0], headers: [], rows: [], alignments: [])
    }

    private func build(_ t: Table, fontScale: CGFloat = 1) -> TableText {
        TableTextBuilder.build(headers: t.headers, rows: t.rows, alignments: t.alignments, style: t.style,
                               theme: theme, fontScale: fontScale)
    }

    /// A text view set up as `TableTextView.makeNSView` sets it up, holding
    /// `table`, laid out at `width` through its display container.
    private func liveTextView(_ table: TableText, width: CGFloat) -> NSTextView {
        let textView = NSTextView(frame: NSRect(x: 0, y: 0, width: width, height: 10))
        textView.configureForSelfSizing()
        textView.installDocumentSelectionLayoutManager()
        textView.textStorage?.setAttributedString(table.string)
        textView.layoutManager?.ensureLayout(for: textView.textContainer!)
        return textView
    }

    // MARK: - String layout (TS-D4)

    func testHeaderThenRowsLeftToRightOneParagraphPerCell() {
        let t = table(Self.fixtures[0].markdown)
        let built = build(t)
        XCTAssertEqual(built.string.string,
                       "Name\nRole\nSince\nAda\nEngineer\n2019\nGrace\nAdmiral\n1943\nLinus\nMaintainer\n1991\n")
        XCTAssertTrue(built.layout.showsHeader)
        XCTAssertEqual(built.layout.columnCount, 3)
        XCTAssertEqual(built.layout.bandCount, 4)
        XCTAssertEqual(built.layout.length, built.string.length)

        // Every cell is exactly one paragraph, and that paragraph is the cell's
        // own NSTextTableBlock at (band, column).
        let ns = built.string.string as NSString
        var paragraphs: [NSRange] = []
        ns.enumerateSubstrings(in: NSRange(location: 0, length: ns.length), options: .byParagraphs) { _, range, _, _ in
            paragraphs.append(range)
        }
        XCTAssertEqual(paragraphs, built.layout.cellRanges.flatMap { $0 })
        for band in 0..<built.layout.bandCount {
            for column in 0..<built.layout.columnCount {
                let range = built.layout.cellRanges[band][column]
                let style = built.string.attribute(.paragraphStyle, at: NSMaxRange(range),
                                                   effectiveRange: nil) as? NSParagraphStyle
                let block = style?.textBlocks.first as? NSTextTableBlock
                XCTAssertEqual(block?.startingRow, band)
                XCTAssertEqual(block?.startingColumn, column)
                XCTAssertEqual(block?.verticalAlignment, .middleAlignment)
                XCTAssertEqual(ns.character(at: NSMaxRange(range)), 0x0A, "cell (\(band),\(column)) ends in \\n")
            }
        }
        XCTAssertEqual(NSMaxRange(built.layout.cellRanges[3][2]), built.string.length - 1,
                       "the last cell's \\n is the last character")
    }

    /// PR #44: what escaped pipes DRAW, as GitHub's renderer shows the same
    /// rows (checked 2026-10-29): `a | b`, code `x | y`, `path| c` in one
    /// cell, code `p\|q`.
    func testEscapedPipesDrawAsGitHubRendersThem() {
        let t = table("""
        | A | B |
        |---|---|
        | a \\| b | `x \\| y` |
        | path\\\\| c |
        | `p\\\\|q` | c |
        """)
        XCTAssertEqual(build(t).string.string, "A\nB\na | b\nx | y\npath| c\n\np\\|q\nc\n")
    }

    func testRaggedRowsArePaddedWithEmptyCells() {
        let built = TableTextBuilder.build(headers: ["A", "B"], rows: [["1"], ["2", "3", "4"]],
                                           alignments: [.leading, .trailing], style: .grid, theme: theme, fontScale: 1)
        XCTAssertEqual(built.layout.columnCount, 3)
        XCTAssertEqual(built.string.string, "A\nB\n\n1\n\n\n2\n3\n4\n")
        XCTAssertEqual(built.layout.cellRanges, [
            [NSRange(location: 0, length: 1), NSRange(location: 2, length: 1), NSRange(location: 4, length: 0)],
            [NSRange(location: 5, length: 1), NSRange(location: 7, length: 0), NSRange(location: 8, length: 0)],
            [NSRange(location: 9, length: 1), NSRange(location: 11, length: 1), NSRange(location: 13, length: 1)],
        ])
        // Column alignment from the separator row; missing columns are leading.
        func alignment(_ band: Int, _ column: Int) -> NSTextAlignment? {
            (built.string.attribute(.paragraphStyle, at: NSMaxRange(built.layout.cellRanges[band][column]),
                                    effectiveRange: nil) as? NSParagraphStyle)?.alignment
        }
        XCTAssertEqual(alignment(1, 0), .left)
        XCTAssertEqual(alignment(1, 1), .right)
        XCTAssertEqual(alignment(1, 2), .left)
    }

    func testHeaderlessTableHasNoHeaderBand() {
        let t = table(Self.fixtures[2].markdown)
        let built = build(t)
        XCTAssertFalse(built.layout.showsHeader)
        XCTAssertEqual(built.layout.bandCount, t.rows.count)
        XCTAssertTrue(built.string.string.hasPrefix("a\nb\n\n"), built.string.string)
        // No header background anywhere.
        built.string.enumerateAttribute(.paragraphStyle, in: NSRange(location: 0, length: built.string.length)) { value, _, _ in
            let block = (value as? NSParagraphStyle)?.textBlocks.first
            XCTAssertNil(block?.backgroundColor)
        }
    }

    /// A band: from its first cell's location to its last cell's "\n" inclusive.
    private func bandRange(_ layout: TableTextLayout, _ band: Int) -> NSRange {
        let first = layout.cellRanges[band][0].location
        return NSRange(location: first,
                       length: NSMaxRange(layout.cellRanges[band][layout.columnCount - 1]) + 1 - first)
    }

    func testBandsAreContiguousAndCellContaining() {
        let built = TableTextBuilder.build(headers: ["H1", "H2"], rows: [["a", ""], ["bb", "c"]],
                                           alignments: [], style: .grid, theme: theme, fontScale: 1)
        // "H1\nH2\na\n\nbb\nc\n"
        let layout = built.layout
        XCTAssertEqual(bandRange(layout, 0), NSRange(location: 0, length: 6))
        XCTAssertEqual(bandRange(layout, 1), NSRange(location: 6, length: 3))
        XCTAssertEqual(bandRange(layout, 2), NSRange(location: 9, length: 5))
        XCTAssertEqual(NSMaxRange(bandRange(layout, 2)), built.string.length)

        let expected: [(Int, Int)] = [(0, 0), (0, 0), (0, 0), (0, 1), (0, 1), (0, 1),
                                      (1, 0), (1, 0), (1, 1),
                                      (2, 0), (2, 0), (2, 0), (2, 1), (2, 1)]
        XCTAssertEqual(expected.count, built.string.length)
        for (index, cell) in expected.enumerated() {
            let hit = layout.cell(containing: index)
            XCTAssertEqual(hit?.band, cell.0, "index \(index)")
            XCTAssertEqual(hit?.column, cell.1, "index \(index)")
        }
        XCTAssertNil(layout.cell(containing: -1))
        XCTAssertNil(layout.cell(containing: built.string.length))
    }

    func testEmptyTableIsEmptyAndZeroHigh() {
        let built = TableTextBuilder.build(headers: ["", ""], rows: [], alignments: [.leading, .leading],
                                           style: .grid, theme: theme, fontScale: 1)
        XCTAssertEqual(built.string.length, 0)
        XCTAssertEqual(built.layout.bandCount, 0)
        XCTAssertEqual(built.layout.length, 0)
        XCTAssertNil(built.layout.cell(containing: 0))
        XCTAssertEqual(TableTextBuilder.height(of: built.string, width: 500), 0)
    }

    private func weight(of font: NSFont) -> CGFloat {
        let traits = font.fontDescriptor.object(forKey: .traits) as? [NSFontDescriptor.TraitKey: Any]
        return (traits?[.weight] as? CGFloat) ?? NSFont.Weight.regular.rawValue
    }

    /// The renderer's 14·scale in every cell: semibold in the header band
    /// (v1.13), regular in the data bands (as 1.12 drew every cell); header
    /// band background; rules on trailing/bottom edges only, the header always
    /// keeping its bottom rule.
    func testCellFontsBackgroundsAndRules() {
        for scale in [CGFloat(0.75), 1.0, 1.5] {
            let built = build(table(Self.fixtures[0].markdown, fontScale: scale), fontScale: scale)
            built.string.enumerateAttribute(.font, in: NSRange(location: 0, length: built.string.length)) { value, range, _ in
                guard let font = value as? NSFont else { return XCTFail("no font at \(range)") }
                XCTAssertEqual(font.pointSize, BlockLayout.Table.cellFontSize * scale, accuracy: 0.001)
            }
            // Cell text only: the "\n" terminators keep the plain font (never drawn).
            for (band, cells) in built.layout.cellRanges.enumerated() {
                for cell in cells {
                    built.string.enumerateAttribute(.font, in: cell) { value, range, _ in
                        guard let font = value as? NSFont else { return }
                        if band == 0 {
                            XCTAssertGreaterThanOrEqual(weight(of: font), NSFont.Weight.semibold.rawValue,
                                                        "header at \(range)")
                        } else {
                            XCTAssertLessThan(weight(of: font), NSFont.Weight.semibold.rawValue, "data at \(range)")
                            XCTAssertFalse(font.fontDescriptor.symbolicTraits.contains(.bold), "bold at \(range)")
                        }
                    }
                }
            }
        }
        let built = build(table(Self.fixtures[0].markdown))
        func block(_ band: Int, _ column: Int) -> NSTextTableBlock {
            let style = built.string.attribute(.paragraphStyle, at: built.layout.cellRanges[band][column].location,
                                               effectiveRange: nil) as! NSParagraphStyle
            return style.textBlocks[0] as! NSTextTableBlock
        }
        XCTAssertNotNil(block(0, 0).backgroundColor)
        XCTAssertNil(block(1, 0).backgroundColor)
        XCTAssertEqual(block(0, 0).width(for: .border, edge: .maxX), BlockLayout.Table.dividerWidth)
        XCTAssertEqual(block(0, 2).width(for: .border, edge: .maxX), 0)
        XCTAssertEqual(block(2, 1).width(for: .border, edge: .maxY), BlockLayout.Table.separatorHeight)
        XCTAssertEqual(block(3, 1).width(for: .border, edge: .maxY), 0)
        XCTAssertEqual(block(0, 1).width(for: .padding, edge: .minY), BlockLayout.Table.headerCellVerticalPadding)
        XCTAssertEqual(block(1, 1).width(for: .padding, edge: .minY), BlockLayout.Table.cellVerticalPadding)

        let headerOnly = build(table(Self.fixtures[4].markdown))
        let headerStyle = headerOnly.string.attribute(.paragraphStyle, at: 0, effectiveRange: nil) as! NSParagraphStyle
        XCTAssertEqual(headerStyle.textBlocks[0].width(for: .border, edge: .maxY), BlockLayout.Table.separatorHeight,
                       "the header separator is drawn even with no rows below it (as 1.12)")
    }

    /// The header weight only goes UP: bold stays bold, italic keeps its
    /// slant, inline code stays monospaced — each at least semibold. The
    /// characters do not change (search and copy read them).
    func testHeaderMarkupKeepsItsFaceAndIsAtLeastSemibold() {
        let built = build(table("""
        | **Bold** | *Italic* | `code` | plain |
        |---|---|---|---|
        | a | b | c | d |
        """))
        let cells = built.layout.cellRanges[0]
        func font(_ column: Int) -> NSFont {
            built.string.attribute(.font, at: cells[column].location, effectiveRange: nil) as! NSFont
        }
        XCTAssertGreaterThanOrEqual(weight(of: font(0)), NSFont.Weight.bold.rawValue, "bold stays bold")
        XCTAssertTrue(font(1).fontDescriptor.symbolicTraits.contains(.italic), "italic keeps its slant")
        XCTAssertTrue(font(2).fontDescriptor.symbolicTraits.contains(.monoSpace), "code stays monospaced")
        for column in 0..<4 {
            XCTAssertGreaterThanOrEqual(weight(of: font(column)), NSFont.Weight.semibold.rawValue, "column \(column)")
        }
        XCTAssertEqual(built.string.string, "Bold\nItalic\ncode\nplain\na\nb\nc\nd\n")
        XCTAssertLessThan(weight(of: built.string.attribute(.font, at: built.layout.cellRanges[1][3].location,
                                                             effectiveRange: nil) as! NSFont),
                          NSFont.Weight.semibold.rawValue)
    }

    // MARK: - Measurer (TS-D3)

    func testTableRowIsExactAndCarriesTheBuiltString() {
        let t = table(Self.fixtures[1].markdown)
        let measured = BlockHeightMeasurer.measure(blocks: [t.block], theme: theme, fontScale: 1,
                                                   contentWidth: 700, math: nil)
        XCTAssertEqual(measured.table.kinds, [.exact])
        XCTAssertTrue(measured.mathPendingRows.isEmpty)
        let carried = measured.tables[t.block.id]
        XCTAssertNotNil(carried)
        // Characters + layout: NSAttributedString equality compares the
        // NSTextTable objects by identity, and each build makes its own.
        XCTAssertEqual(carried?.string.string, build(t).string.string)
        XCTAssertEqual(carried?.layout, build(t).layout)
        XCTAssertTrue(carried?.matches(headers: t.headers, rows: t.rows, alignments: t.alignments,
                                       style: t.style, theme: theme, fontScale: 1) ?? false)
        XCTAssertFalse(carried?.matches(headers: t.headers, rows: t.rows, alignments: t.alignments,
                                        style: t.style, theme: theme, fontScale: 1.5) ?? true, "another zoom is another string")
    }

    /// measurer row == laid-out view + outer padding, to the point, for every
    /// fixture × width × zoom. Also checked against the table's real drawn
    /// bottom (the last cell's block bounds), which does not go through
    /// `tableHeight` at all.
    func testMeasuredHeightEqualsLaidOutTableView() {
        var compared = 0
        for fixture in Self.fixtures {
            for scale in [CGFloat(0.75), 1.0, 1.5] {
                let t = table(fixture.markdown, fontScale: scale)
                let built = build(t, fontScale: scale)
                for width in [CGFloat(400), 700, 1000] {
                    let row = BlockHeightMeasurer.measure(blocks: [t.block], theme: theme, fontScale: scale,
                                                          contentWidth: width, math: nil).table.heights[0]
                    let measured = row - 2 * BlockLayout.Document.tableOuterVerticalPadding

                    let textView = liveTextView(built, width: width)
                    let live = TableTextBuilder.tableHeight(layoutManager: textView.layoutManager!,
                                                            container: textView.textContainer!)
                    let tag = "\(fixture.name) @\(Int(width)) ×\(scale)"
                    XCTAssertEqual(measured, live, tag)

                    let layout = built.layout
                    let lastCell = textView.tableCellBounds(band: layout.bandCount - 1, column: 0, layout: layout)
                    XCTAssertNotNil(lastCell, tag)
                    XCTAssertEqual(live, ceil(lastCell?.maxY ?? 0), tag)
                    XCTAssertGreaterThan(live, 0, tag)
                    compared += 1
                }
            }
        }
        XCTAssertEqual(compared, Self.fixtures.count * 9)
    }

    func testHeightGrowsWhenCellsWrap() {
        let t = table(Self.fixtures[1].markdown)
        let built = build(t)
        XCTAssertGreaterThan(TableTextBuilder.height(of: built.string, width: 400),
                             TableTextBuilder.height(of: built.string, width: 1000))
    }

    /// Review fix (2026-10-22, seen on screen with 8 columns at 1920 pt): plain
    /// `NSTextTable` floors every column, so the cells stopped up to
    /// `columns - 1` pt short of the outline. `FullWidthTextTable` tiles the
    /// width exactly — first column at 0, last column at the right edge, no
    /// gaps — and the measurer still equals the laid-out view.
    func testColumnsSpanTheFullWidthAndParityHolds() {
        let wrapping = "a longer cell text that wraps several times in the narrower columns"
        for columns in 1...9 {
            let headers = (0..<columns).map { "h\($0)" }
            let rows = (0..<3).map { r in (0..<columns).map { c in c == columns / 2 && r == 1 ? wrapping : "c\(r),\(c)" } }
            let alignments = Array(repeating: TextAlignment.leading, count: columns)
            let block = MarkdownBlock(id: "table-0", content: .table(headers: headers, rows: rows, alignments: alignments,
                                                                     style: .grid),
                                      sourceLine: 0)
            let built = TableTextBuilder.build(headers: headers, rows: rows, alignments: alignments,
                                               style: .grid, theme: theme, fontScale: 1)
            for width in [CGFloat(397), 401, 653, 999, 1913] {
                let tag = "\(columns) columns @\(Int(width))"
                let textView = liveTextView(built, width: width)
                let layout = built.layout
                for band in 0..<layout.bandCount {
                    var rects: [NSRect] = []
                    for column in 0..<columns {
                        guard let rect = textView.tableCellBounds(band: band, column: column, layout: layout) else {
                            XCTFail("\(tag) no bounds (\(band),\(column))"); continue
                        }
                        rects.append(rect)
                    }
                    guard rects.count == columns else { continue }
                    XCTAssertEqual(rects[0].minX, 0, accuracy: 0.5, "\(tag) band \(band) starts at 0")
                    XCTAssertEqual(rects[columns - 1].maxX, width, accuracy: 0.5, "\(tag) band \(band) reaches the edge")
                    for column in 1..<columns {
                        XCTAssertEqual(rects[column].minX, rects[column - 1].maxX, accuracy: 0.01,
                                       "\(tag) band \(band) gap before column \(column)")
                        XCTAssertEqual(rects[column].minY, rects[0].minY, accuracy: 0.01, tag)
                        XCTAssertEqual(rects[column].height, rects[0].height, accuracy: 0.01, tag)
                    }
                    // Whole-point columns; only the last one may be wider by 1.
                    let widths = rects.map(\.width)
                    XCTAssertLessThanOrEqual((widths.max() ?? 0) - (widths.min() ?? 0), 1.0, tag)
                }
                let measured = BlockHeightMeasurer.measure(blocks: [block], theme: theme, fontScale: 1,
                                                           contentWidth: width, math: nil).table.heights[0]
                    - 2 * BlockLayout.Document.tableOuterVerticalPadding
                let live = TableTextBuilder.tableHeight(layoutManager: textView.layoutManager!,
                                                        container: textView.textContainer!)
                XCTAssertEqual(measured, live, tag)
            }
        }
    }

    /// Review fix: an instance built for another theme, light/dark variant or
    /// font family must not be adopted by the view.
    func testSourceRejectsAnotherThemeOrFont() {
        let t = table(Self.fixtures[0].markdown)
        let light = MarkdownTheme.cached(for: .light)
        let dark = MarkdownTheme.cached(for: .dark)
        let built = TableTextBuilder.build(headers: t.headers, rows: t.rows, alignments: t.alignments,
                                           style: t.style, theme: light, fontScale: 1)
        XCTAssertTrue(built.matches(headers: t.headers, rows: t.rows, alignments: t.alignments,
                                    style: t.style, theme: light, fontScale: 1))
        XCTAssertFalse(built.matches(headers: t.headers, rows: t.rows, alignments: t.alignments,
                                     style: t.style, theme: dark, fontScale: 1), "Auto light vs Auto dark")
        var serif = light
        serif.fonts = DocumentFonts(body: "Georgia")
        XCTAssertFalse(built.matches(headers: t.headers, rows: t.rows, alignments: t.alignments,
                                     style: t.style, theme: serif, fontScale: 1), "another body font")
        XCTAssertFalse(built.matches(headers: t.headers, rows: t.rows + [["x"]], alignments: t.alignments,
                                     style: t.style, theme: light, fontScale: 1), "another row")
    }

    // MARK: - Hit-testing helper (TS-D6 groundwork)

    /// Centre and padding corners of every cell resolve to THAT cell — the
    /// probes plain `characterIndexForInsertion` got wrong 19/36 times.
    func testConfinedHitTestStaysInTheCellUnderThePoint() {
        for fixture in Self.fixtures {
            let built = build(table(fixture.markdown))
            let textView = liveTextView(built, width: 700)
            let layout = built.layout
            for band in 0..<layout.bandCount {
                for column in 0..<layout.columnCount {
                    guard let rect = textView.tableCellBounds(band: band, column: column, layout: layout) else {
                        XCTFail("\(fixture.name) no bounds for (\(band),\(column))")
                        continue
                    }
                    let probes: [(String, NSPoint)] = [
                        ("centre", NSPoint(x: rect.midX, y: rect.midY)),
                        ("topLeftPadding", NSPoint(x: rect.minX + 2, y: rect.minY + 2)),
                        ("bottomRightPadding", NSPoint(x: rect.maxX - 3, y: rect.maxY - 3)),
                    ]
                    for (label, point) in probes {
                        let index = textView.characterIndex(confinedToCellAt: point, layout: layout)
                        let hit = layout.cell(containing: index)
                        XCTAssertEqual(hit?.band, band, "\(fixture.name) (\(band),\(column)) \(label) idx \(index)")
                        XCTAssertEqual(hit?.column, column, "\(fixture.name) (\(band),\(column)) \(label) idx \(index)")
                    }
                }
            }
            // Outside the table: the nearest cell.
            let below = textView.characterIndex(confinedToCellAt: NSPoint(x: 1, y: 10_000), layout: layout)
            XCTAssertEqual(layout.cell(containing: below)?.band, layout.bandCount - 1, fixture.name)
            XCTAssertEqual(layout.cell(containing: below)?.column, 0, fixture.name)
            let above = textView.characterIndex(confinedToCellAt: NSPoint(x: 699, y: -50), layout: layout)
            XCTAssertEqual(layout.cell(containing: above)?.band, 0, fixture.name)
            XCTAssertEqual(layout.cell(containing: above)?.column, layout.columnCount - 1, fixture.name)
        }
    }

    // MARK: - Properties tables (front matter, v1.14.2)

    private static let propertiesMarkdown = FrontMatterTests.weeklyReview

    private func propertiesTable(keys: [String]? = nil, fontScale: CGFloat = 1) -> Table {
        if let keys {
            let rows = keys.map { [$0, "value of \($0)"] }
            let block = MarkdownBlock(id: "table-0", content: .table(headers: [], rows: rows,
                                                                     alignments: [.leading, .leading],
                                                                     style: .properties), sourceLine: 0)
            return Table(block: block, headers: [], rows: rows, alignments: [.leading, .leading], style: .properties)
        }
        let t = table(Self.propertiesMarkdown, fontScale: fontScale)
        XCTAssertEqual(t.style, .properties)
        return t
    }

    func testPropertiesStringHasNoHeaderBandKeysSecondaryValuesRendered() {
        let built = build(propertiesTable())
        XCTAssertFalse(built.layout.showsHeader)
        XCTAssertEqual(built.layout.columnCount, 2)
        XCTAssertEqual(built.layout.bandCount, 6)
        XCTAssertEqual(built.string.string, "title\nWeekly review\naliases\nReview 45\ntags\nwork, review\n"
                       + "created\n2026-11-02\nstatus\ndraft\nsource\nhttps://example.com/article\n")
        let secondary = NSColor(theme.secondaryTextColor)
        let text = NSColor(theme.textColor)
        let ns = built.string.string as NSString
        for band in 0..<built.layout.bandCount {
            for column in 0..<2 {
                let range = built.layout.cellRanges[band][column]
                let style = built.string.attribute(.paragraphStyle, at: NSMaxRange(range),
                                                   effectiveRange: nil) as? NSParagraphStyle
                let block = style?.textBlocks.first as? NSTextTableBlock
                XCTAssertNil(block?.backgroundColor, "no header band (\(band),\(column))")
                XCTAssertEqual(block?.width(for: .border, edge: .maxY), band < 5 ? 1 : 0, "row rules as a grid")
                guard column == 0 else { continue }
                built.string.enumerateAttributes(in: range) { attributes, _, _ in
                    XCTAssertEqual(attributes[.foregroundColor] as? NSColor, secondary, ns.substring(with: range))
                    let font = attributes[.font] as? NSFont
                    XCTAssertEqual(font?.pointSize, BlockLayout.Table.cellFontSize)
                    XCTAssertFalse(font?.fontDescriptor.symbolicTraits.contains(.bold) ?? true, "regular weight")
                }
            }
        }
        // Values are inline Markdown like any cell: the URL is a link, the
        // plain text is in the text colour.
        let source = built.layout.cellRanges[5][1]
        XCTAssertNotNil(built.string.attribute(.link, at: source.location, effectiveRange: nil))
        let status = built.layout.cellRanges[4][1]
        XCTAssertEqual(built.string.attribute(.foregroundColor, at: status.location, effectiveRange: nil) as? NSColor,
                       text)
        // Negative control: the same cells as a grid have no secondary keys.
        let grid = TableTextBuilder.build(headers: [], rows: [["title", "x"]], alignments: [.leading, .leading],
                                          style: .grid, theme: theme, fontScale: 1)
        XCTAssertEqual(grid.string.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor, text)
    }

    /// Keys are literal — no markup, no links, no escapes eaten — while the
    /// value next to them is Markdown; a `|` in a value is one cell.
    func testPropertiesKeysAreLiteralValuesAreMarkdown() {
        let key = #"**a** _b_ [c](https://d.e) ~~f~~ <g> $h$ `i` j|k \* https://l.m"#
        let built = TableTextBuilder.build(headers: [], rows: [[key, "**bold** a | b"]],
                                           alignments: [.leading, .leading], style: .properties,
                                           theme: theme, fontScale: 1)
        XCTAssertEqual(built.string.string, key + "\nbold a | b\n")
        let keyRange = built.layout.cellRanges[0][0]
        built.string.enumerateAttribute(.link, in: keyRange) { value, _, _ in XCTAssertNil(value) }
        let bold = built.string.attribute(.font, at: built.layout.cellRanges[0][1].location,
                                          effectiveRange: nil) as? NSFont
        XCTAssertTrue(bold?.fontDescriptor.symbolicTraits.contains(.bold) ?? false, "value markup renders")

        // Each key that `renderInline` would parse or unescape, alone.
        for key in [#"\<x"#, "~~x~~", "https://x.y", "*x*", "`x`", #"a\|b"#] {
            let one = TableTextBuilder.build(headers: [], rows: [[key, "a | b"]], alignments: [.leading, .leading],
                                             style: .properties, theme: theme, fontScale: 1)
            XCTAssertEqual(one.string.string, key + "\na | b\n", key)
            XCTAssertEqual(one.layout.columnCount, 2, key)
            one.string.enumerateAttributes(in: one.layout.cellRanges[0][0]) { attributes, _, _ in
                XCTAssertNil(attributes[.link], key)
                XCTAssertNil(attributes[.strikethroughStyle], key)
            }
        }
    }

    /// Keys take the CURRENT theme's secondary colour, in both scopes (one
    /// helper for screen, search, copy and print), never a fixed system colour.
    func testPropertiesKeyColourFollowsTheTheme() {
        for theme in [MarkdownTheme.cached(for: .light), MarkdownTheme.cached(for: .dark)] {
            let renderer = MarkdownRenderer(theme: theme)
            let key = TableTextBuilder.keyCell("status", renderer: renderer)
            let run = key.runs.first!
            XCTAssertEqual(run.foregroundColor, theme.secondaryTextColor, theme.name)
            XCTAssertEqual(run[AttributeScopes.AppKitAttributes.ForegroundColorAttribute.self],
                           NSColor(theme.secondaryTextColor), theme.name)
            XCTAssertNotNil(run.font, "SwiftUI-scope font")
            XCTAssertNotNil(run[AttributeScopes.AppKitAttributes.FontAttribute.self], "AppKit-scope font")
            let built = TableTextBuilder.build(headers: [], rows: [["status", "draft"]],
                                               alignments: [.leading, .leading], style: .properties,
                                               theme: theme, fontScale: 1)
            XCTAssertEqual(built.string.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor,
                           NSColor(theme.secondaryTextColor), theme.name)
        }
        XCTAssertNotEqual(NSColor(MarkdownTheme.cached(for: .light).secondaryTextColor),
                          NSColor(MarkdownTheme.cached(for: .dark).secondaryTextColor),
                          "the two palettes differ, so the check above means something")
    }

    /// Column 0 = widest key + paddings + its divider (whole points) when that
    /// is under 40 %: narrower than half for short keys, the value column takes
    /// the rest, the columns tile the width, and every key stays on one line.
    func testPropertiesKeyColumnFitsTheWidestKey() {
        let built = build(propertiesTable())
        // Each key as the builder renders it (the substrings of `built` would
        // carry the table's paragraph style; `naturalWidth` drops it anyway).
        let renderer = MarkdownRenderer(theme: theme)
        let keys = propertiesTable().rows.map {
            try! NSAttributedString(TableTextBuilder.keyCell($0[0], renderer: renderer), including: \.appKit)
        }
        let expected = TableTextBuilder.keyColumnWidth(textWidth: TableTextBuilder.naturalWidth(of: keys))
        XCTAssertEqual(expected, TableTextBuilder.keyColumnWidth(textWidth: TableTextBuilder.naturalWidth(
            of: built.layout.cellRanges.map { built.string.attributedSubstring(from: $0[0]) })),
                       "a cell's table paragraph style does not change its natural width")
        for width in [CGFloat(400), 653, 1000] {
            let textView = liveTextView(built, width: width)
            for band in 0..<built.layout.bandCount {
                let key = textView.tableCellBounds(band: band, column: 0, layout: built.layout)!
                let value = textView.tableCellBounds(band: band, column: 1, layout: built.layout)!
                XCTAssertEqual(key.minX, 0, accuracy: 0.01)
                XCTAssertEqual(key.width, expected, accuracy: 0.01, "@\(width)")
                XCTAssertLessThan(key.width, width / 2)
                XCTAssertEqual(value.minX, key.maxX, accuracy: 0.01, "no gap")
                XCTAssertEqual(value.maxX, width, accuracy: 0.5, "value column reaches the edge")
                XCTAssertEqual(lineCount(textView, built.layout.cellRanges[band][0]), 1, "key on one line @\(width)")
            }
        }
    }

    func testPropertiesKeyColumnIsCappedAtFortyPercent() {
        let long = "an extraordinarily long property name that no sane vault would ever use as a key"
        let built = build(propertiesTable(keys: ["a", long]))
        for width in [CGFloat(397), 700, 1000] {
            let textView = liveTextView(built, width: width)
            let key = textView.tableCellBounds(band: 1, column: 0, layout: built.layout)!
            let value = textView.tableCellBounds(band: 1, column: 1, layout: built.layout)!
            XCTAssertEqual(key.width, floor(width * BlockLayout.Table.keyColumnMaxFraction), accuracy: 0.01)
            XCTAssertEqual(value.minX, key.maxX, accuracy: 0.01)
            XCTAssertEqual(value.maxX, width, accuracy: 0.5)
            XCTAssertGreaterThan(lineCount(textView, built.layout.cellRanges[1][0]), 1, "the long key wraps")
        }
    }

    /// The `.exact` row: measurer == laid-out view, at widths where the cap
    /// binds and where it does not, and with the real (front matter) table.
    func testPropertiesMeasuredHeightEqualsLaidOutTableView() {
        let long = "a property name long enough to hit the forty percent cap at narrow widths"
        for scale in [CGFloat(0.75), 1.0, 1.5] {
            for t in [propertiesTable(fontScale: scale), propertiesTable(keys: ["a", long, "tags"], fontScale: scale)] {
                let built = build(t, fontScale: scale)
                for width in [CGFloat(300), 400, 653, 1000, 1913] {
                    let row = BlockHeightMeasurer.measure(blocks: [t.block], theme: theme, fontScale: scale,
                                                          contentWidth: width, math: nil).table.heights[0]
                    let textView = liveTextView(built, width: width)
                    let live = TableTextBuilder.tableHeight(layoutManager: textView.layoutManager!,
                                                            container: textView.textContainer!)
                    let tag = "\(t.rows.count) rows @\(Int(width)) x\(scale)"
                    XCTAssertEqual(row - 2 * BlockLayout.Document.tableOuterVerticalPadding, live, tag)
                    let last = textView.tableCellBounds(band: built.layout.bandCount - 1, column: 1,
                                                        layout: built.layout)
                    XCTAssertEqual(live, ceil(last?.maxY ?? 0), tag)
                }
            }
        }
    }

    /// `matches` tells the styles apart (the measurer's grid string must never
    /// be adopted for a properties block, or the other way round).
    func testSourceDistinguishesStyle() {
        let t = propertiesTable()
        let built = build(t)
        XCTAssertTrue(built.matches(headers: t.headers, rows: t.rows, alignments: t.alignments,
                                    style: .properties, theme: theme, fontScale: 1))
        XCTAssertFalse(built.matches(headers: t.headers, rows: t.rows, alignments: t.alignments,
                                     style: .grid, theme: theme, fontScale: 1))
        let measured = BlockHeightMeasurer.measure(blocks: [t.block], theme: theme, fontScale: 1,
                                                   contentWidth: 700, math: nil)
        XCTAssertEqual(measured.table.kinds, [.exact])
        XCTAssertEqual(measured.tables[t.block.id]?.source.style, .properties)
    }

    private func lineCount(_ textView: NSTextView, _ range: NSRange) -> Int {
        guard range.length > 0, let layoutManager = textView.layoutManager else { return 0 }
        var lines = 0
        layoutManager.enumerateLineFragments(forGlyphRange: layoutManager.glyphRange(forCharacterRange: range,
                                                                                      actualCharacterRange: nil)) { _, _, _, _, _ in
            lines += 1
        }
        return lines
    }
}

/// v1.18 list items 16 + 17: a pipe table inside a quote or an alert is drawn
/// as a table — the page's table (`TableTextBuilder`: one string, our rules),
/// spliced into the body's one string (`BlockTextConverter
/// .splicingQuotedTables`), drawn by the body's text view
/// (`drawQuotedTables`), printed as a table block prints
/// (`PrintedQuotedTable`). Pinned by role: what the body reads as a table is
/// what the page reads (its twin without `>`), measured == drawn, the air of
/// a code box, selection, copy, Find and print; a quote without a table is
/// untouched, and a body without a `|` costs no table read.
final class QuotedTableTests: XCTestCase {
    private static let widths: [CGFloat] = [240, 320, 480, 640, 900]

    private func theme(_ spacing: BodySpacing = .compact, dark: Bool = false) -> MarkdownTheme {
        MarkdownTheme.cached(for: dark ? .dark : .light).withSpacing(spacing)
    }

    /// The page twin of a quote: every line without its `>` markers.
    private func twin(_ markdown: String) -> String {
        markdown.components(separatedBy: "\n").map { line -> String in
            var rest = Substring(line)
            while rest.hasPrefix(">") {
                rest = rest.dropFirst()
                if rest.hasPrefix(" ") { rest = rest.dropFirst() }
            }
            return String(rest)
        }.joined(separator: "\n")
    }

    private func bodies(_ markdown: String, theme: MarkdownTheme? = nil) -> [String] {
        MarkdownBlockParser(theme: theme ?? self.theme(), fontScale: 1).parse(markdown).compactMap { block in
            switch block.content {
            case .blockquote(let content, _), .alert(_, let content): return content
            default: return nil
            }
        }
    }

    private struct Cells: Equatable {
        let headers: [String]
        let rows: [[String]]
        let alignments: [TextAlignment]
    }

    /// The tables a quote's body reads.
    private func quotedTables(_ markdown: String) -> [Cells] {
        bodies(markdown).flatMap { content in
            MarkdownRenderer.quotedBodyLines(content, definitions: .none).compactMap { line -> Cells? in
                guard case .table(let table) = line else { return nil }
                return Cells(headers: table.headers, rows: table.rows, alignments: table.alignments)
            }
        }
    }

    /// The tables the page reads in `markdown`.
    private func pageTables(_ markdown: String) -> [Cells] {
        MarkdownBlockParser(theme: theme(), fontScale: 1).parse(markdown).compactMap { block in
            guard case .table(let headers, let rows, let alignments, _) = block.content else { return nil }
            return Cells(headers: headers, rows: rows, alignments: alignments)
        }
    }

    /// The body's converted string as the measurer built it (the view's
    /// string), the block and the measurement.
    private func measured(_ markdown: String, theme: MarkdownTheme, width: CGFloat, zoom: CGFloat = 1,
                          math: MathRendering? = MathRendering.none)
        -> (blocks: [MarkdownBlock], measured: MeasuredBlocks) {
        let blocks = MarkdownBlockParser(theme: theme, fontScale: zoom).parse(markdown)
        let measured = BlockHeightMeasurer.measure(blocks: blocks, theme: theme, fontScale: zoom,
                                                   contentWidth: width, math: math)
        return (blocks, measured)
    }

    // MARK: - What is a table

    /// Each shape: the body reads the tables its page twin reads, cell for
    /// cell, alignment for alignment — one reader (`tableEnd`, `tableCells`).
    func testEveryShapeReadsThePageTwinsTable() {
        let shapes = [
            "> | a | b |\n> |---|---|\n> | 1 | 2 |",
            "> [!NOTE]\n> | a | b |\n> |---|---|\n> | 1 | 2 |",
            "> [!CAUTION]\n> | a | b |\n> |---|---|\n> | 1 | 2 |",
            "> before\n> | a | b |\n> |---|---|\n> | 1 | 2 |\n> after",
            "> before\n>\n> | a | b |\n> |---|---|\n> | 1 | 2 |\n>\n> after",
            "> | a | b |\n> |---|---|\n> | 1 | 2 |\n>\n> | c | d |\n> |---|---|\n> | 3 | 4 |",
            "> # Title\n> | a | b |\n> |---|---|\n> | 1 | 2 |",
            "> > | a | b |\n> > |---|---|\n> > | 1 | 2 |",
            "> | l | c | r |\n> |:--|:-:|--:|\n> | 1 | 2 | 3 |",
            "> | `co|de` | a \\| b | x |\n> |---|---|---|\n> | 1 | 2 |",
            "> | a |\n> |---|\n> |  |\n> | b |",
            "> text\n> | a | b |\n> |---|---|",
            "> | a | b |\n> |---|---|\n> | 1 | 2 |\n> text after the rows",
            "> - item\n>   | a | b |\n>   |---|---|\n>   | 1 | 2 |",
        ]
        for markdown in shapes {
            let quoted = quotedTables(markdown)
            XCTAssertFalse(quoted.isEmpty, markdown.debugDescription)
            XCTAssertEqual(quoted, pageTables(twin(markdown)), markdown.debugDescription)
        }
    }

    /// Not a table, as in 1.17 and on the page: no separator row, a table
    /// inside a fenced block or a `$$` formula, an ATX heading's row, a
    /// list item whose first content is the header row (the page's
    /// item-then-table reading, which a body has no line kind for), a body
    /// without a pipe.
    func testWhatIsNoTableStaysAsBefore() {
        for markdown in ["> | a | b |\n> | 1 | 2 |", "> ```\n> | a | b |\n> |---|---|\n> ```",
                         "> $$\n> | a | b |\n> |---|---|\n> $$", "> # | a | b |\n> |---|---|\n> | 1 | 2 |",
                         "> - | a | b |\n>   |---|---|\n>   | 1 | 2 |", "> no pipe here\n> at all",
                         "> [!TIP]\n> one | pipe"] {
            XCTAssertEqual(quotedTables(markdown), [], markdown.debugDescription)
        }
    }

    /// Item 17: a lazy `===` under a quoted header line folds into its text
    /// as on the page (no heading, no table); `> ---` after a quoted table
    /// is the quote's rule, a lazy `---` after it the page's rule.
    func testALazyUnderlineNeverFoldsOntoAHeaderLine() throws {
        let lazy = "> | h |\n===\n> | - |"
        let lines = MarkdownRenderer.quotedBodyLines(try XCTUnwrap(bodies(lazy).first), definitions: .none)
        XCTAssertEqual(lines.count, 1)
        guard case .text(let text) = lines.first else { return XCTFail("\(lines)") }
        XCTAssertEqual(String(MarkdownRenderer(theme: theme()).renderInline(text).characters), "| h | === | - |")
        XCTAssertFalse(MarkdownBlockParser(theme: theme(), fontScale: 1).parse(lazy).contains {
            if case .heading = $0.content { return true }
            return false
        })

        for markdown in ["> | a | b |\n> |---|---|\n> | 1 | 2 |\n> ---",
                         "> [!NOTE]\n> | a | b |\n> |---|---|\n> | 1 | 2 |\n> ---"] {
            let shown = MarkdownRenderer.quotedBodyLines(try XCTUnwrap(bodies(markdown).first), definitions: .none)
            XCTAssertEqual(shown.count, 2, markdown.debugDescription)
            guard case .table = shown.first, case .rule = shown.last else { return XCTFail("\(shown)") }
        }
        let after = MarkdownBlockParser(theme: theme(), fontScale: 1)
            .parse("> | a | b |\n> |---|---|\n> | 1 | 2 |\n---")
        XCTAssertEqual(after.count, 2)
        XCTAssertEqual(quotedTables("> | a | b |\n> |---|---|\n> | 1 | 2 |\n---").count, 1)
    }

    /// A body without a `|` reads no line for tables; a body with tables
    /// reads each line at most once (linear, `bodyTableReads`).
    func testATableReadCostsNothingWithoutAPipeAndIsLinear() {
        MarkdownRenderer.bodyTableReads.reset()
        _ = MarkdownRenderer.quotedBodyLines(Array(repeating: "plain line, no pipe", count: 200)
            .joined(separator: "\n"), definitions: .none)
        XCTAssertEqual(MarkdownRenderer.bodyTableReads.count, 0)
        for count in [10, 100] {
            let body = Array(repeating: "| a | b |\n|---|---|\n| 1 | 2 |\n| 3 | 4 |\n\ntext | x", count: count)
                .joined(separator: "\n")
            let lineCount = body.components(separatedBy: "\n").count
            MarkdownRenderer.bodyTableReads.reset()
            let lines = MarkdownRenderer.quotedBodyLines(body, definitions: .none)
            XCTAssertEqual(lines.filter { if case .table = $0 { return true } else { return false } }.count, count)
            XCTAssertLessThanOrEqual(MarkdownRenderer.bodyTableReads.count, lineCount, "\(count) tables")
        }
    }

    // MARK: - The window

    /// The splice: the body's string holds the table row's own string
    /// (same characters, same cells), tagged for the view; text around it
    /// stays; a quote without a table converts as before (no tag at all).
    func testTheBodyHoldsTheTableRowsOwnString() throws {
        let theme = theme()
        let (blocks, measured) = self.measured("> before\n> | a | b |\n> |:-|-:|\n> | 1 | [l](https://e.com) |\n> after",
                                          theme: theme, width: 600)
        let ns = try XCTUnwrap(measured.converted[blocks[0].id])
        let page = TableTextBuilder.build(headers: ["a", "b"], rows: [["1", "[l](https://e.com)"]],
                                          alignments: [.leading, .trailing], style: .grid, theme: theme, fontScale: 1)
        XCTAssertEqual(ns.string, "before\n" + page.string.string + "after")
        let box = try XCTUnwrap(ns.attribute(.quotedTable, at: 7, effectiveRange: nil) as? QuotedTableBox)
        XCTAssertEqual(box.layout, page.layout.shifted(by: 7))
        XCTAssertNotNil(ns.attribute(.holdsQuotedTables, at: 0, effectiveRange: nil))
        let link = (ns.string as NSString).range(of: "l", options: .backwards)
        XCTAssertEqual(ns.attribute(.link, at: link.location, effectiveRange: nil) as? URL, URL(string: "https://e.com"))

        let (plainBlocks, plain) = self.measured("> before\n> no table | here\n> after", theme: theme, width: 600)
        let text = try XCTUnwrap(plain.converted[plainBlocks[0].id])
        var tagged = false
        text.enumerateAttributes(in: NSRange(location: 0, length: text.length)) { attributes, _, _ in
            if attributes[.quotedTable] != nil || attributes[.holdsQuotedTables] != nil
                || attributes[.quotedTableSource] != nil { tagged = true }
        }
        XCTAssertFalse(tagged)
    }

    /// Measured == drawn: the measurer's height of a body with a table is
    /// the text view's own (`textHeight` on the view's stack), the table
    /// whole inside it, at five widths, both spacings, two zooms; a quote's
    /// row is that plus its padding.
    func testMeasuredIsDrawnAtEveryWidthAndSpacing() throws {
        let cases = ["> | a | b |\n> |---|---|\n> | 1 | 2 |",
                     "> before the table, long enough to wrap in a narrow window\n> | Option | What it does |\n"
                         + "> |---|---|\n> | `--theme` | Picks the document theme used for the window |\n> after",
                     "> - item\n>   | a | b |\n>   |---|---|\n>   | 1 | 2 |\n> - next",
                     "> | a |\n> |---|\n> | 1 |\n>\n> | b |\n> |---|\n> | 2 |",
                     "> [!WARNING]\n> text\n> | a | b | c |\n> |:-|:-:|-:|\n> | 1 | 2 | 3 |"]
        for spacing in BodySpacing.allCases {
            let theme = theme(spacing)
            for zoom in [CGFloat(1), 1.5] {
                for width in Self.widths {
                    for markdown in cases {
                        let (blocks, measured) = self.measured(markdown, theme: theme, width: width, zoom: zoom)
                        let label = "\(spacing) @\(zoom) \(width) \(markdown.prefix(24).debugDescription)"
                        let ns = try XCTUnwrap(measured.converted[blocks[0].id], label)
                        let isAlert: Bool
                        if case .alert = blocks[0].content { isAlert = true } else { isAlert = false }
                        let bodyWidth = isAlert ? BlockLayout.Alert.bodyWidth(contentWidth: width)
                            : BlockLayout.Quote.bodyWidth(contentWidth: width, level: 1)
                        let view = DrawnLines.laidOut(ns, width: bodyWidth)
                        let drawn = TableTextBuilder.textHeight(layoutManager: view.layoutManager!,
                                                                container: view.textContainer!)
                        XCTAssertEqual(BlockHeightMeasurer.exactHeight(text: ns, width: bodyWidth), drawn, label)
                        if !isAlert {
                            XCTAssertEqual(measured.table.heights[0], drawn + 2 * BlockLayout.Quote.verticalPadding,
                                           label)
                        }
                        let tables = view.quotedTables()
                        XCTAssertFalse(tables.isEmpty, label)
                        for table in tables {
                            XCTAssertLessThanOrEqual(table.rect.maxY, drawn + 0.001, label)
                            XCTAssertGreaterThan(table.rect.width, 0, label)
                            XCTAssertLessThanOrEqual(table.rect.maxX, bodyWidth + 0.001, label)
                        }
                    }
                }
            }
        }
    }

    /// A table ending the body ends the text: no line fragment below it
    /// counts (the row is as tall as the table, as a table row is).
    func testATableEndingTheBodyIsItsLastLine() throws {
        let theme = theme()
        let (blocks, measured) = self.measured("> | a | b |\n> |---|---|\n> | 1 | 2 |", theme: theme, width: 500)
        let ns = try XCTUnwrap(measured.converted[blocks[0].id])
        let view = DrawnLines.laidOut(ns, width: BlockLayout.Quote.bodyWidth(contentWidth: 500, level: 1))
        let table = try XCTUnwrap(view.quotedTables().first)
        let page = TableTextBuilder.build(headers: ["a", "b"], rows: [["1", "2"]], alignments: [.leading, .leading],
                                          style: .grid, theme: theme, fontScale: 1)
        XCTAssertEqual(TableTextBuilder.textHeight(layoutManager: view.layoutManager!, container: view.textContainer!),
                       TableTextBuilder.height(of: page.string, width: BlockLayout.Quote.bodyWidth(contentWidth: 500, level: 1)))
        XCTAssertEqual(table.rect.minY, 0, accuracy: 0.001, "no air at the body's top: the quote's padding is there")
    }

    /// The air between a table and the body's lines is a code box's: the
    /// same distance from the line above to the box's top and from the
    /// box's bottom to the line below, at both spacings and zooms.
    func testATablesAirIsACodeBoxs() throws {
        func edges(_ markdown: String, theme: MarkdownTheme, zoom: CGFloat, table: Bool) throws
            -> (above: CGFloat, below: CGFloat) {
            let (blocks, measured) = self.measured(markdown, theme: theme, width: 600, zoom: zoom)
            let ns = try XCTUnwrap(measured.converted[blocks[0].id])
            let view = DrawnLines.laidOut(ns, width: 560)
            let layoutManager = try XCTUnwrap(view.layoutManager)
            let box = table ? try XCTUnwrap(view.quotedTables().first?.rect)
                : try XCTUnwrap((layoutManager as? DocumentSelectionLayoutManager)?
                    .quotedCodeBoxRects(origin: view.textContainerOrigin).first?.rect)
            func baseline(_ word: String) -> CGFloat {
                let glyph = layoutManager.glyphIndexForCharacter(at: (ns.string as NSString).range(of: word).location)
                return layoutManager.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil).minY
                    + layoutManager.location(forGlyphAt: glyph).y
            }
            return (box.minY - baseline("Above"), baseline("Below") - box.maxY)
        }
        for spacing in BodySpacing.allCases {
            for zoom in [CGFloat(1), 1.5] {
                let theme = theme(spacing)
                let table = try edges("> Above\n> | a | b |\n> |---|---|\n> | 1 | 2 |\n> Below", theme: theme,
                                      zoom: zoom, table: true)
                let code = try edges("> Above\n> ```\n> code\n> ```\n> Below", theme: theme, zoom: zoom, table: false)
                XCTAssertEqual(table.above, code.above, accuracy: 0.5, "\(spacing) @\(zoom) above")
                XCTAssertEqual(table.below, code.below, accuracy: 0.5, "\(spacing) @\(zoom) below")
            }
        }
    }

    /// A table a list item of the body owns starts at the item's text, as
    /// its code box would; one at the body's margin at 0.
    func testAnItemsTableStartsAtTheItemsText() throws {
        let theme = theme()
        let (blocks, measured) = self.measured("> - item\n>   | a | b |\n>   |---|---|\n>   | 1 | 2 |", theme: theme,
                                          width: 600)
        let ns = try XCTUnwrap(measured.converted[blocks[0].id])
        let view = DrawnLines.laidOut(ns, width: 560)
        let table = try XCTUnwrap(view.quotedTables().first)
        let layoutManager = try XCTUnwrap(view.layoutManager)
        let glyph = layoutManager.glyphIndexForCharacter(at: (ns.string as NSString).range(of: "item").location)
        let text = layoutManager.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil).minX
            + layoutManager.location(forGlyphAt: glyph).x + view.textContainerOrigin.x
        XCTAssertEqual(table.rect.minX, text, accuracy: 1, "at the item's text")
        XCTAssertGreaterThan(table.rect.minX, 0)
    }

    // MARK: - Drawing

    /// Draws as `SelfSizingTextView` does (not in the test target): the
    /// grounds under the selection, `drawQuotedTables` around the text.
    private final class QuoteTestView: DocumentCellTextView {
        override func draw(_ dirtyRect: NSRect) {
            drawQuotedTables(in: dirtyRect) { super.draw($0) }
        }

        override func drawBackground(in rect: NSRect) {
            super.drawBackground(in: rect)
            let layoutManager = layoutManager as? DocumentSelectionLayoutManager
            layoutManager?.drawQuotedCodeBoxes(in: rect, of: self)
            drawQuotedTableGrounds(quotedTables(around: rect), in: rect)
            layoutManager?.drawSelection(in: rect, of: self)
        }
    }

    /// Our pass paints every rule of a quoted table over the table's
    /// ground, the ground is the page's (as a table row's), and nothing of
    /// the table reaches the line above it, in light and dark.
    func testTheTablesRulesAndGroundAreDrawn() throws {
        for dark in [false, true] {
            let theme = theme(dark: dark)
            let (blocks, measured) = self.measured(
                "> Above\n> | a | b |\n> |---|---|\n> | 1 | 2 |\n> | 3 | 4 |\n> Below", theme: theme, width: 440)
            let ns = try XCTUnwrap(measured.converted[blocks[0].id])
            let view = QuoteTestView(frame: NSRect(x: 0, y: 0, width: 400, height: 10))
            view.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            view.configureForSelfSizing()
            view.installDocumentSelectionLayoutManager()
            view.drawsBackground = false
            view.textStorage?.setAttributedString(ns)
            let layoutManager = try XCTUnwrap(view.layoutManager)
            let container = try XCTUnwrap(view.textContainer)
            layoutManager.ensureLayout(for: container)
            let height = TableTextBuilder.textHeight(layoutManager: layoutManager, container: container)
            view.frame = NSRect(x: 0, y: 0, width: 400, height: height)
            layoutManager.ensureLayout(for: container)
            let table = try XCTUnwrap(view.quotedTables().first)
            let rules = view.tableRuleRects(layout: table.box.layout)
            XCTAssertEqual(rules.count, 3 + 2 * 2, "a divider in each of 3 bands, a rule under the first two")
            let rep = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
            view.cacheDisplay(in: view.bounds, to: rep)
            let scale = CGFloat(rep.pixelsWide) / view.bounds.width
            func pixel(_ point: NSPoint) throws -> NSColor {
                try XCTUnwrap(rep.colorAt(x: Int(point.x * scale), y: Int(point.y * scale))?.usingColorSpace(.sRGB))
            }
            let ground = try pixel(NSPoint(x: table.rect.maxX - 6, y: table.rect.maxY - 4))
            let page = try XCTUnwrap(NSColor(theme.backgroundColor).usingColorSpace(.sRGB))
            XCTAssertEqual(ground.redComponent, page.redComponent, accuracy: 4 / 255, "dark \(dark)")
            XCTAssertEqual(ground.greenComponent, page.greenComponent, accuracy: 4 / 255, "dark \(dark)")
            XCTAssertEqual(ground.blueComponent, page.blueComponent, accuracy: 4 / 255, "dark \(dark)")
            for rule in rules {
                let point = rule.height > rule.width ? NSPoint(x: rule.midX, y: rule.midY)
                    : NSPoint(x: rule.minX + 6, y: rule.midY)
                let shown = try pixel(point)
                let distance = abs(shown.redComponent - ground.redComponent)
                    + abs(shown.greenComponent - ground.greenComponent)
                    + abs(shown.blueComponent - ground.blueComponent)
                XCTAssertGreaterThan(distance, 8 / 255, "dark \(dark): rule \(rule) painted")
            }
            let above = try XCTUnwrap(rep.colorAt(x: Int((view.bounds.width - 10) * scale), y: Int(2 * scale)))
            XCTAssertLessThan(above.alphaComponent, 0.05, "dark \(dark): the line above lies on no table ground")
        }
    }

    /// A quoted table uncovered strip by strip shows what it shows drawn
    /// whole, the header's ground in its padding too (`headerWhole`).
    func testAStripOfAQuotedTableShowsWhatTheWholeShowsThere() throws {
        for dark in [false, true] {
            let theme = theme(dark: dark)
            let (blocks, measured) = self.measured(
                "> Above\n> | a | A heading long enough to wrap in its column |\n> |---|---|\n> | 1 | 2 |\n"
                    + "> | 3 | far more words than the first cell has, so that this cell wraps over many lines in its narrow column |\n> Below",
                theme: theme, width: 340)
            let ns = try XCTUnwrap(measured.converted[blocks[0].id])
            let view = QuoteTestView(frame: NSRect(x: 0, y: 0, width: 300, height: 10))
            view.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            view.configureForSelfSizing()
            view.installDocumentSelectionLayoutManager()
            view.drawsBackground = false
            view.textStorage?.setAttributedString(ns)
            let layoutManager = try XCTUnwrap(view.layoutManager)
            let container = try XCTUnwrap(view.textContainer)
            layoutManager.ensureLayout(for: container)
            view.frame.size.height = TableTextBuilder.textHeight(layoutManager: layoutManager, container: container)
            layoutManager.ensureLayout(for: container)
            let whole = try XCTUnwrap(NSBitmapImageRep(
                bitmapDataPlanes: nil, pixelsWide: 600, pixelsHigh: Int(view.bounds.height) * 2, bitsPerSample: 8,
                samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0,
                bitsPerPixel: 0))
            whole.size = view.bounds.size
            view.cacheDisplay(in: view.bounds, to: whole)
            for top in stride(from: CGFloat(0), to: view.bounds.height, by: 2) {
                let strip = NSRect(x: 0, y: top, width: 300, height: 2)
                XCTAssertEqual(TableRulesTests.pixels(of: view, in: strip, differingFrom: whole), 0,
                               "dark \(dark): 2 pt at \(top)")
            }
        }
    }

    // MARK: - Selection, copy, Find

    /// A press in a cell's padding is about that cell (the table row's
    /// hit-test); outside the table the text's own answer stands.
    func testAPressInACellIsAboutThatCell() throws {
        let theme = theme()
        let (blocks, measured) = self.measured("> Above\n> | a | wide column |\n> |---|---|\n> | 1 | 2 |\n> Below",
                                          theme: theme, width: 500)
        let ns = try XCTUnwrap(measured.converted[blocks[0].id])
        let view = DrawnLines.laidOut(ns, width: 460)
        let table = try XCTUnwrap(view.quotedTables().first)
        let layout = table.box.layout
        for band in 0..<layout.bandCount {
            for column in 0..<layout.columnCount {
                let cell = try XCTUnwrap(view.tableCellBounds(band: band, column: column, layout: layout))
                let index = try XCTUnwrap(view.quotedTableCharacterIndex(at: NSPoint(x: cell.maxX - 2, y: cell.minY + 1)))
                let range = layout.cellRanges[band][column]
                XCTAssertTrue(index >= range.location && index <= NSMaxRange(range), "band \(band) column \(column)")
            }
        }
        XCTAssertNil(view.quotedTableCharacterIndex(at: NSPoint(x: 4, y: 2)), "the line above the table")
    }

    /// Copy: the quote's text as text, the table's bands as lines of
    /// tab-separated cells (empty cells kept), no cell layout in the RTF.
    func testCopyGivesTheBandsAsTabSeparatedLines() throws {
        let theme = theme()
        let markdown = "> Above\n> | a | b | c |\n> |---|---|---|\n> | 1 |  | 3 |\n> |  |  |  |\n> | x | y | z |\n> Below"
        let blocks = MarkdownBlockParser(theme: theme, fontScale: 1).parse(markdown)
        let measured = BlockHeightMeasurer.measure(blocks: blocks, theme: theme, fontScale: 1, contentWidth: 500,
                                                   math: MathRendering.none)
        let text: (MarkdownBlock) -> NSAttributedString? = { measured.converted[$0.id] }
        let all = try XCTUnwrap(DocumentSelection.selectAll(rowCount: blocks.count) { text(blocks[$0])?.length ?? 1 })
        let output = DocumentCopyBuilder.build(SelectionRows.pieces(of: all, blocks: blocks, text: text,
                                                                    table: { _ in nil }))
        XCTAssertEqual(output.plain, "Above\na\tb\tc\n1\t\t3\n\t\t\nx\ty\tz\nBelow")
        var layout = false
        output.rtf.enumerateAttribute(.paragraphStyle, in: NSRange(location: 0, length: output.rtf.length)) { v, _, _ in
            if let style = v as? NSParagraphStyle, !style.textBlocks.isEmpty { layout = true }
        }
        XCTAssertFalse(layout, "no text table pasted")
        var marks = false
        output.rtf.enumerateAttributes(in: NSRange(location: 0, length: output.rtf.length)) { attributes, _, _ in
            if attributes[.quotedTable] != nil || attributes[.quotedTableCellEnd] != nil
                || attributes[.holdsQuotedTables] != nil { marks = true }
        }
        XCTAssertFalse(marks)
    }

    /// Find counts a word in a quote's table cells as in its page twin's
    /// table, before the body is converted and after, and highlights it
    /// inside the table.
    func testFindCountsAndHighlightsInCells() throws {
        let theme = theme()
        let markdown = "> needle\n> | needle | b |\n> |---|---|\n> | x needle | needle |"
        let blocks = MarkdownBlockParser(theme: theme, fontScale: 1).parse(markdown)
        let measured = BlockHeightMeasurer.measure(blocks: blocks, theme: theme, fontScale: 1, contentWidth: 500,
                                                   math: MathRendering.none)
        XCTAssertEqual(DocumentSearch.computeMatches(in: blocks, term: "needle", theme: theme).matchBlockIds.count, 4)
        XCTAssertEqual(DocumentSearch.computeMatches(in: blocks, term: "needle", converted: measured.converted,
                                                     theme: theme).matchBlockIds.count, 4)
        let page = MarkdownBlockParser(theme: theme, fontScale: 1).parse(twin(markdown))
        XCTAssertEqual(DocumentSearch.computeMatches(in: page, term: "needle", theme: theme).matchBlockIds.count, 4)
        let view = DrawnLines.laidOut(try XCTUnwrap(measured.converted[blocks[0].id]), width: 460)
        let table = try XCTUnwrap(view.quotedTables().first)
        for occurrence in 1..<4 {
            let rect = try XCTUnwrap(view.searchMatchRect(term: "needle", occurrence: occurrence))
            XCTAssertTrue(table.rect.insetBy(dx: -0.5, dy: -0.5).contains(rect), "occurrence \(occurrence)")
        }
    }

    /// A cell with a formula defers the body to the main actor, as any
    /// formula does; with the engine the cell shows the formula.
    @MainActor
    func testAFormulaInACellWaitsForTheEngine() throws {
        let fonts = MathFontsBundle.overrideURL
        MathFontsBundle.overrideURL = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("QuickMD/SwiftMath/mathFonts.bundle")
        defer { MathFontsBundle.overrideURL = fonts }
        let theme = theme()
        let markdown = "> | a | b |\n> |---|---|\n> | $x^2$ | 2 |"
        let (_, pending) = self.measured(markdown, theme: theme, width: 500, math: nil)
        XCTAssertEqual(pending.mathPendingRows, [0])
        let (blocks, typeset) = self.measured(markdown, theme: theme, width: 500, math: .swiftMath)
        let ns = try XCTUnwrap(typeset.converted[blocks[0].id])
        XCTAssertTrue(ns.containsAttachments, "the formula is drawn")
        XCTAssertNotNil(ns.attribute(.quotedTable, at: 0, effectiveRange: nil))
    }

    /// Contents and section copy read the source, untouched by a table in
    /// a quote: a heading in the quote's body above its table is listed,
    /// and its section's copy is the source as written, `>` and all.
    func testContentsAndSectionCopyReadTheSource() throws {
        let markdown = "# A\n\n> # Quoted\n> | a | b |\n> |---|---|\n> | 1 | 2 |\n\n# B\n\ntext"
        let blocks = MarkdownBlockParser(theme: theme(), fontScale: 1).parse(markdown)
        let entries = ToCEntry.entries(of: blocks)
        XCTAssertEqual(entries.map(\.title), ["A", "Quoted", "B"])
        let section = try XCTUnwrap(SectionExtractor.extractSection(from: markdown, entry: entries[0], blocks: blocks))
        XCTAssertTrue(section.contains("> | a | b |\n> |---|---|\n> | 1 | 2 |"), section)
        XCTAssertFalse(section.contains("# B"))
    }

    // MARK: - Print

    /// Print draws the table as a table block prints, in the body's
    /// column; its cells are the PDF's text and its links are annotated.
    @MainActor
    func testPrintDrawsTheTableWithItsLinks() async throws {
        let markdown = "> [!TIP]\n> Above\n> | Kind | Example |\n> |---|---|\n> | Link | [QuickMD](https://example.com/q) |"
            + "\n> Below"
        let lines = MarkdownRenderer(theme: theme()).printedQuotedBody(try XCTUnwrap(bodies(markdown).first))
        XCTAssertTrue(lines.contains {
            if case .table(let headers, _, _, _, let indent) = $0 { return headers == ["Kind", "Example"] && indent == 0 }
            return false
        }, "\(lines)")
        var options = ExportOptions.standard(fonts: .system)
        options.links = true
        let document = await PrintPreparation.prepare(documentText: markdown, options: options) { _ in
            DiagramPictures.Collected()
        }
        let pdf = try XCTUnwrap(PDFExportManager.generateMultiPagePDF(document).flatMap(PDFDocument.init(data:)))
        let page = try XCTUnwrap(pdf.page(at: 0))
        let text = page.string ?? ""
        for word in ["Above", "Kind", "Example", "Link", "QuickMD", "Below"] {
            XCTAssertTrue(text.contains(word), word)
        }
        XCTAssertFalse(text.contains("|---|"), "no separator row printed as text")
        let link = try XCTUnwrap(page.annotations.first { $0.type == "Link" })
        XCTAssertEqual(link.url, URL(string: "https://example.com/q"))
        let words = page.selection(for: link.bounds.insetBy(dx: 0.5, dy: 2))?.string ?? ""
        XCTAssertTrue(words.contains("QuickMD"), words)
    }

    // MARK: - Narrow columns, empty tables, notes, lazy underlines (v1.18 review)

    /// `string` laid out at `width` in a container of a bounded height (a
    /// layout that never ends grows past it and stops there, so the test
    /// fails instead of hanging): whether every character was laid out,
    /// the height, and the line fragments (whole and used) and the cells'
    /// bounds outside `0...width`.
    private func boundedLayout(_ string: NSAttributedString, width: CGFloat)
        -> (complete: Bool, height: CGFloat, outside: Int) {
        let storage = NSTextStorage(attributedString: string)
        let layoutManager = NSLayoutManager()
        let container = NSTextContainer(size: NSSize(width: width, height: 50_000))
        container.lineFragmentPadding = 0
        layoutManager.addTextContainer(container)
        storage.addLayoutManager(layoutManager)
        layoutManager.ensureLayout(for: container)
        var outside = 0
        layoutManager.enumerateLineFragments(forGlyphRange: NSRange(location: 0, length: layoutManager.numberOfGlyphs)) {
            rect, used, _, _, _ in
            if rect.minX < -0.001 || rect.maxX > width + 0.001 || used.minX < -0.001 || used.maxX > width + 0.001 {
                outside += 1
            }
        }
        storage.enumerateAttribute(.paragraphStyle, in: NSRange(location: 0, length: storage.length)) { value, range, _ in
            guard let block = (value as? NSParagraphStyle)?.textBlocks.first else { return }
            let bounds = layoutManager.boundsRect(for: block, glyphRange: layoutManager.glyphRange(
                forCharacterRange: range, actualCharacterRange: nil))
            if bounds.minX < -0.001 || bounds.maxX > width + 0.001 { outside += 1 }
        }
        return (layoutManager.firstUnlaidCharacterIndex() == storage.length,
                TableTextBuilder.textHeight(layoutManager: layoutManager, container: container), outside)
    }

    /// Whether every cell's text rect the table of `cells` hands TextKit at
    /// `width` (`FullWidthTextTable.rect(for:…)`, asked directly, nothing
    /// laid out) lies inside `0...width`. A rect past the edge is the one
    /// TextKit 1 never fits a line into — the review's hang in a quote's
    /// body —, so a test of a body's layout asks this first and fails
    /// instead of hanging.
    private func cellTextRectsInside(_ cells: Cells, width: CGFloat, theme: MarkdownTheme) -> Bool {
        let table = TableTextBuilder.build(headers: cells.headers, rows: cells.rows, alignments: cells.alignments,
                                           style: .grid, theme: theme, fontScale: 1)
        let storage = NSTextStorage(attributedString: table.string)
        let layoutManager = NSLayoutManager()
        let container = NSTextContainer(size: NSSize(width: width, height: 50_000))
        container.lineFragmentPadding = 0
        layoutManager.addTextContainer(container)
        storage.addLayoutManager(layoutManager)
        var inside = true
        storage.enumerateAttribute(.paragraphStyle, in: NSRange(location: 0, length: storage.length)) { value, range, _ in
            guard let block = (value as? NSParagraphStyle)?.textBlocks.first as? NSTextTableBlock,
                  let owner = block.table as? FullWidthTextTable else { return }
            let rect = owner.rect(for: block, layoutAt: .zero, in: NSRect(x: 0, y: 0, width: width, height: 50_000),
                                  textContainer: container, characterRange: range)
            if rect.minX < -0.001 || rect.maxX > width + 0.001 { inside = false }
        }
        return inside
    }

    private func columns(_ count: Int) -> String {
        let names: String = (1...count).map { "c\($0)" }.joined(separator: " | ")
        let cells: String = Array(repeating: "x", count: count).joined(separator: " | ")
        let separator = String(repeating: "---|", count: count)
        return "| \(names) |\n|\(separator)\n| \(cells) |"
    }

    /// A column narrower than its cell's paddings (more columns than the
    /// width holds) keeps its text and its cell inside the table: a page
    /// table's string at widths down to a few points per column hands
    /// TextKit every cell's text rect inside the width, and lays every
    /// line and every cell's bounds inside it (until the review the text
    /// rect started 12 pt into its column whatever its width — TextKit
    /// then piled the cells up at the left edge, and in a quote's body
    /// never finished — and its bounds, the paddings around it, reached
    /// into the next column and past the table's edge).
    func testATooNarrowColumnsTextStaysInsideTheTable() {
        let theme = theme()
        for count in [10, 25, 40] {
            let lines = columns(count).components(separatedBy: "\n")
            let cells = MarkdownBlockParser.tableCells(header: lines[0], separator: lines[1], rows: lines[2...])
            let table = TableTextBuilder.build(headers: cells.headers, rows: cells.rows, alignments: cells.alignments,
                                               style: .grid, theme: theme, fontScale: 1)
            for width in [CGFloat(700), 336, 128, 40] {
                XCTAssertTrue(cellTextRectsInside(Cells(headers: cells.headers, rows: cells.rows,
                                                        alignments: cells.alignments), width: width, theme: theme),
                              "\(count) columns at \(width)")
                let laid = boundedLayout(table.string, width: width)
                XCTAssertTrue(laid.complete, "\(count) columns at \(width)")
                XCTAssertEqual(laid.outside, 0, "\(count) columns at \(width)")
            }
        }
    }

    /// The narrow tables of a body: after a line of text (where TextKit
    /// laid a cell out without end: the hang of the review), first in the
    /// body, in an alert — each laid out whole, inside the body, measured
    /// == drawn, and the table first in the body as tall as after a line.
    func testANarrowQuotedTableIsLaidOutWholeInsideTheBody() throws {
        let theme = theme()
        let header25 = "| " + (1...25).map(String.init).joined(separator: " | ") + " |"
        let rows25 = "\n> |" + String(repeating: "---|", count: 25) + "\n> |" + String(repeating: " x |", count: 25)
        // 56 columns of 12 pt at 700 (the review's document 1659: 53, its
        // code spans' pipes split cells).
        let header56 = "|" + (0..<56).map { " h\($0) |" }.joined()
        let rows56 = "\n> |" + String(repeating: "---|", count: 56) + "\n> |" + String(repeating: " c |", count: 56)
        let cases: [(String, CGFloat)] = [
            ("> Months:\n> " + header25 + rows25, 336),
            ("> " + header25 + rows25 + "\n> after", 336),
            ("> [!CAUTION]\n> Months:\n> " + header25 + rows25, 336),
            ("> [!CAUTION]\n> | $|x|$ | y |\n> " + header56 + rows56, 700),
            ("> text\n> " + header56 + rows56, 700),
        ]
        var tableHeights: [CGFloat] = []
        for (markdown, width) in cases {
            let label = "\(markdown.prefix(30).debugDescription) at \(width)"
            let bodyWidth = markdown.hasPrefix("> [!") ? BlockLayout.Alert.bodyWidth(contentWidth: width)
                : BlockLayout.Quote.bodyWidth(contentWidth: width, level: 1)
            // Asked first, of the table itself: with a rect past the edge the
            // layout below would never end.
            let cells = quotedTables(markdown)
            XCTAssertEqual(cells.count, 1, label)
            guard cells.allSatisfy({ cellTextRectsInside($0, width: bodyWidth, theme: theme) }) else {
                XCTFail("a cell's text rect lies past the body's edge: \(label)")
                continue
            }
            let (blocks, measured) = self.measured(markdown, theme: theme, width: width)
            let ns = try XCTUnwrap(measured.converted[blocks[0].id], label)
            let laid = boundedLayout(ns, width: bodyWidth)
            XCTAssertTrue(laid.complete, label)
            XCTAssertEqual(laid.outside, 0, label)
            XCTAssertEqual(BlockHeightMeasurer.exactHeight(text: ns, width: bodyWidth), laid.height, label)
            let view = DrawnLines.laidOut(ns, width: bodyWidth)
            let tables = view.quotedTables()
            XCTAssertEqual(tables.count, 1, label)
            for table in tables {
                XCTAssertGreaterThanOrEqual(table.rect.minX, -0.001, label)
                XCTAssertLessThanOrEqual(table.rect.maxX, bodyWidth + 0.001, label)
            }
            if width == 336, case .blockquote = blocks[0].content { tableHeights.append(tables.first?.rect.height ?? 0) }
        }
        XCTAssertEqual(tableHeights.count, 2)
        XCTAssertEqual(tableHeights.first ?? 0, tableHeights.last ?? -1, accuracy: 0.001,
                       "the table first in the body draws as after a line")
    }

    /// A table with no cell to show (blank headers, no rows) draws nothing
    /// and adds no height, in the window and in print: the body reads as
    /// it does with a blank line for the table's lines (a body's table is
    /// carried by its cells' characters; this one has none). The four
    /// documents of the review open — until then the splice tagged the
    /// first character of an empty string (a crash) — measured == drawn.
    func testATableWithoutACellDrawsNothing() throws {
        let theme = theme()
        let empty = ["> | |\n> |-|", "> ||\n> |-|", "> | | |\n> |---|---|", "> [!NOTE]\n> | | |\n> |---|---|"]
        for markdown in empty {
            let (blocks, measured) = self.measured(markdown, theme: theme, width: 500)
            XCTAssertEqual(blocks.count, 1, markdown.debugDescription)
            let ns = measured.converted[blocks[0].id] ?? NSAttributedString()
            let bodyWidth = BlockLayout.Quote.bodyWidth(contentWidth: 500, level: 1)
            let view = DrawnLines.laidOut(ns, width: bodyWidth)
            XCTAssertEqual(BlockHeightMeasurer.exactHeight(text: ns, width: bodyWidth),
                           TableTextBuilder.textHeight(layoutManager: view.layoutManager!, container: view.textContainer!),
                           markdown.debugDescription)
            XCTAssertTrue(view.quotedTables().isEmpty, markdown.debugDescription)
            let printed = MarkdownRenderer(theme: theme).printedQuotedBody(try XCTUnwrap(bodies(markdown).first))
            XCTAssertFalse(printed.contains { if case .table = $0 { return true } else { return false } },
                           markdown.debugDescription)
        }
        // Among lines: a paragraph break where it stood between two (the
        // page's two paragraphs), nothing next to one or at an edge.
        let pairs = [("> before\n> | | |\n> |---|---|", "> before"),
                     ("> before\n>\n> | | |\n> |---|---|\n>\n> after", "> before\n>\n> after"),
                     ("> | | |\n> |---|---|\n>\n> after", "> after"),
                     ("> before\n>\n> | | |\n> |---|---|", "> before"),
                     ("> before\n> | | |\n> |---|---|\n> after", "> before\n>\n> after"),
                     ("> - item\n>   | | |\n>   |---|---|\n> after", "> - item\n>\n> after"),
                     ("> | | |\n> |---|---|\n>\n> | a | b |\n> |---|---|\n> | 1 | 2 |", "> | a | b |\n> |---|---|\n> | 1 | 2 |")]
        for (withTable, without) in pairs {
            for width in [CGFloat(320), 640] {
                let (blocks, measured) = self.measured(withTable, theme: theme, width: width)
                let (plainBlocks, plain) = self.measured(without, theme: theme, width: width)
                XCTAssertEqual(measured.converted[blocks[0].id]?.string, plain.converted[plainBlocks[0].id]?.string,
                               withTable.debugDescription)
                XCTAssertEqual(measured.table.heights[0], plain.table.heights[0], withTable.debugDescription)
            }
        }
        // The splice itself: a body of nothing but such a table comes back
        // empty, untagged.
        let standIn = MarkdownRenderer(theme: theme).quotedTable([" ", " "], [], [.leading, .leading])
        let spliced = BlockTextConverter.makeMathString(from: standIn, theme: theme, fontScale: 1, math: .none)
        XCTAssertEqual(spliced.length, 0)
    }

    /// A table's air above is decided by what is drawn above it (the
    /// splice), not by its row in the body's lines: first in the body —
    /// a quote's, an alert's, at any width — it starts at the body's top
    /// (the quote's padding is there); after a line it stands its air
    /// below that line.
    func testATablesAirAboveIsWhatIsDrawnAboveIt() throws {
        let theme = theme()
        let table = "| a | b |\n> |---|---|\n> | 1 | 2 |"
        for width in [CGFloat(320), 640] {
            for (markdown, first) in [("> " + table, true), ("> [!TIP]\n> " + table, true), ("> text\n> " + table, false)] {
                let (blocks, measured) = self.measured(markdown, theme: theme, width: width)
                let ns = try XCTUnwrap(measured.converted[blocks[0].id])
                let bodyWidth = markdown.hasPrefix("> [!") ? BlockLayout.Alert.bodyWidth(contentWidth: width)
                    : BlockLayout.Quote.bodyWidth(contentWidth: width, level: 1)
                let view = DrawnLines.laidOut(ns, width: bodyWidth)
                let top = try XCTUnwrap(view.quotedTables().first).rect.minY
                if first {
                    XCTAssertEqual(top, 0, "\(markdown.debugDescription) at \(width)")
                } else {
                    let text = try XCTUnwrap(view.layoutManager).lineFragmentRect(forGlyphAt: 0, effectiveRange: nil)
                    XCTAssertGreaterThan(top, text.maxY, "\(markdown.debugDescription) at \(width)")
                }
            }
        }
    }

    /// The notes a document lists, in their order (the list block's lines,
    /// without its rule and back links); nil without a list.
    private func notes(_ markdown: String) -> [String]? {
        let blocks = MarkdownBlockParser(theme: theme(), fontScale: 1).parse(markdown)
        guard let last = blocks.last, case .text(let list) = last.content,
              case .text(let shown) = MarkdownBlock.footnoteList(index: 0, FootnoteLinks.removingBackLinks(list),
                                                                 sourceLine: 0).content
        else { return nil }
        let text = String(shown.characters).trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.hasPrefix("─") else { return nil }
        return Array(text.components(separatedBy: "\n").dropFirst())
    }

    /// A footnote cited in a quoted table's cell is listed, numbered by its
    /// first reference in reading order (constraint 22): text above, the
    /// header band, the rows left to right, text below — as its page twin
    /// numbers them, whatever order the definitions are in.
    func testACitationInAQuotedCellIsNumberedInReadingOrder() {
        let definitions = "\n\n[^b]: Below.\n[^r2]: Second cell.\n[^r1]: First cell.\n[^h]: Header.\n[^a]: Above."
            + "\n[^z]: Never cited."
        let quoted = "> above [^a]\n> | h [^h] | g |\n> |---|---|\n> | [^r1] | x [^r2] |\n> below [^b]" + definitions
        let listed = notes(quoted)
        XCTAssertEqual(listed?.count, 5, "\(listed ?? [])")
        let order = ["Above.", "Header.", "First cell.", "Second cell.", "Below."]
        let positions = order.map { note in listed?.firstIndex { $0.hasSuffix(note) } ?? -1 }
        XCTAssertEqual(positions, [0, 1, 2, 3, 4], "\(listed ?? [])")
        XCTAssertEqual(listed, notes(twin(quoted)))
        // Cited only in a cell: listed, the cell's reference a link to it.
        let only = "> | a | b |\n> |---|---|\n> | x | 2 [^n] |\n\n[^n]: The note."
        XCTAssertEqual(notes(only)?.count, 1)
        XCTAssertEqual(notes(only), notes(twin(only)))
        // In a cell past the separator's columns (not drawn): the page
        // reads a table's row line whole, so it counts there — and here.
        let past = "> | a |\n> |---|\n> | x | y [^p] |\n> | [^q] |\n\n[^q]: Second.\n[^p]: First."
        XCTAssertEqual(notes(twin(past))?.count, 2)
        XCTAssertEqual(notes(past), notes(twin(past)))
    }

    /// `markdown` with its pipes written as `¦`: the same quote with no
    /// table in reach.
    private func withoutPipes(_ markdown: String) -> String {
        markdown.replacingOccurrences(of: "|", with: "¦")
    }

    /// A lazy underline under a line holding two pipes joins that line as
    /// under any other line — the body is the one the same quote without
    /// pipes has, so no escape shows in a code span (soft and hard breaks)
    /// and a line that can be no header (indented code, an HTML block's
    /// text, a line after a definition) reads as before — except where the
    /// joined line would be a table's header over the line below
    /// (`> | h |⏎===⏎> | - |`): there it stays a line of its own.
    func testALazyUnderlineUnderPipesJoinsAsUnderAnyLine() throws {
        let renderer = MarkdownRenderer(theme: theme())
        let drawn: [(String, String)] = [("> x | y | `code\n===\n> more`", "x | y | code === more"),
                                         ("> x | y | `co\n=\n> de` z", "x | y | co = de z"),
                                         ("> x | y | `code  \n===\n> more`", "x | y | code   === more")]
        for (markdown, text) in drawn {
            let lines = MarkdownRenderer.quotedBodyLines(try XCTUnwrap(bodies(markdown).first), definitions: .none)
            guard lines.count == 1, case .text(let line) = lines[0] else { return XCTFail("\(lines)") }
            XCTAssertEqual(String(renderer.renderInline(line).characters), text, markdown.debugDescription)
        }
        let shapes = drawn.map(\.0) + ["> <div>\n>     | a | b |\n===", "> [r]: https://x.com\n>      | d2 | x |\n===",
                                       "> text\n>     | a | b |\n===", "> | h |\n===", "> a | b\n===\n> c | d",
                                       "> - a | b | c\n===\n> - d", "> <span>a | b | c</span>\n===\n> more"]
        for markdown in shapes {
            XCTAssertEqual(bodies(markdown), bodies(withoutPipes(markdown)).map { $0.replacingOccurrences(of: "¦", with: "|") },
                           markdown.debugDescription)
        }
        // Over a separator row: no header row "| h | ===" (item 17).
        for markdown in ["> | h |\n===\n> | - |", "> x | y | `a\n===\n> |---|---|\n> b`"] {
            XCTAssertEqual(quotedTables(markdown), [], markdown.debugDescription)
            XCTAssertNotEqual(bodies(markdown), bodies(withoutPipes(markdown)).map {
                $0.replacingOccurrences(of: "¦", with: "|")
            }, markdown.debugDescription)
        }
        // Under a table's row or separator it ends the rows, as a line
        // without a pipe ends them on the page: the line after it is text,
        // never another row (joined, "| c | d | ===" ran the rows on). The
        // table is made of the inner quote's lazy lines (`> > x` above):
        // after a table of its own lines a lazy line leaves the quote.
        for markdown in ["> > x\n> | a | b |\n> |---|---|\n> | c | d |\n> ===\n> | e | f |",
                         "> > x\n> | a | b |\n> |---|---|\n> ===\n> | e | f |",
                         "> > x\n> | a | b |\n> |---|---|\n> | c | d |\n> ===\n> | e | f |\n> |---|---|"] {
            let tables = quotedTables(markdown)
            XCTAssertEqual(tables.count, markdown.hasSuffix("|---|") ? 2 : 1, markdown.debugDescription)
            XCTAssertEqual(tables.first?.rows.flatMap { $0 }.contains("e"), false, markdown.debugDescription)
            XCTAssertEqual(tables, pageTables(twin(markdown)), markdown.debugDescription)
        }
    }

    /// A line four columns in right below a quoted table's rows is a block
    /// of code, as on the page (no paragraph is open after a table's rows)
    /// — after text above the table, in an item, in an alert too; until the
    /// review it was a paragraph line drawn with its leading white space.
    /// A line of text between keeps it paragraph text, as on the page.
    func testAnIndentedLineAfterATablesRowsIsCodeAsOnThePage() throws {
        func codes(quote markdown: String) throws -> [String] {
            MarkdownRenderer.quotedBodyLines(try XCTUnwrap(bodies(markdown).first), definitions: .none)
                .compactMap { line in
                    guard case .code(let lines, _) = line else { return nil }
                    return lines.joined(separator: "\n")
                }
        }
        func codes(page markdown: String) -> [String] {
            MarkdownBlockParser(theme: theme(), fontScale: 1).parse(twin(markdown)).compactMap { block in
                guard case .codeBlock(let code, _) = block.content else { return nil }
                return code
            }
        }
        let code = ["> | a | b |\n> |---|---|\n> | 1 | 2 |\n>      plain indented",
                    "> text\n> | a | b |\n> |---|---|\n>     code",
                    "> - item\n>\n>   | a | b |\n>   |---|---|\n>       code in item",
                    "> [!NOTE]\n> | a | b |\n> |---|---|\n>     alert code",
                    "> | a | b |\n> :-:\n>     under a separator without a pipe"]
        for markdown in code {
            XCTAssertEqual(quotedTables(markdown).count, 1, markdown.debugDescription)
            XCTAssertEqual(try codes(quote: markdown).count, 1, markdown.debugDescription)
            XCTAssertEqual(try codes(quote: markdown), codes(page: markdown), markdown.debugDescription)
        }
        for markdown in ["> | a | b |\n> |---|---|\n> | 1 | 2 |\n> text\n>     not code", "> a | b\n>     not code"] {
            XCTAssertEqual(try codes(quote: markdown), [], markdown.debugDescription)
            XCTAssertEqual(codes(page: markdown), [], markdown.debugDescription)
        }
    }

    /// A draw or a click reads only the tables laid out near it
    /// (`quotedTables(around:)`): every strip of a body of several tables —
    /// on a cell's text, its padding, a rule, the outline, the lines
    /// between — meets the tables the whole walk finds meeting it, a point
    /// in a table finds that table, and a strip on the last table reads the
    /// rects of at most two (`quotedTableRectReads`). The header's second
    /// cell wraps beside a short first one: above that one's line TextKit
    /// finds nothing at all.
    func testADrawReadsOnlyTheTablesNearIt() throws {
        let theme = theme()
        let table = "> | a | a heading long enough to wrap over several lines in its column here |\n> |---|---|\n> | 1 | 2 |\n> | a cell long enough to wrap over lines here | x |"
        let markdown = Array(repeating: table, count: 6).joined(separator: "\n>\n> text between\n>\n")
        for width in [CGFloat(320), 640] {
            let (blocks, measured) = self.measured(markdown, theme: theme, width: width)
            let ns = try XCTUnwrap(measured.converted[blocks[0].id])
            let bodyWidth = BlockLayout.Quote.bodyWidth(contentWidth: width, level: 1)
            let view = DrawnLines.laidOut(ns, width: bodyWidth)
            let all = view.quotedTables()
            XCTAssertEqual(all.count, 6)
            var y: CGFloat = -2
            while y < view.bounds.height + 2 {
                let strip = NSRect(x: 0, y: y, width: bodyWidth, height: 0.5)
                XCTAssertEqual(view.quotedTables(around: strip).filter { $0.rect.intersects(strip) }.map(\.rect),
                               all.filter { $0.rect.intersects(strip) }.map(\.rect), "strip at \(y), width \(width)")
                y += 0.5
            }
            for table in all {
                let inner = table.rect.insetBy(dx: 0.5, dy: 0.5)
                for point in [NSPoint(x: inner.minX, y: inner.minY), NSPoint(x: inner.maxX, y: inner.maxY)] {
                    XCTAssertEqual(view.quotedTables(around: NSRect(origin: point, size: .zero))
                        .first { $0.rect.contains(point) }?.rect, table.rect, "\(point), width \(width)")
                }
            }
            let last = try XCTUnwrap(all.last).rect
            TableTextBuilder.quotedTableRectReads.reset()
            _ = view.quotedTables(around: NSRect(x: 0, y: last.midY, width: bodyWidth, height: 1))
            XCTAssertLessThanOrEqual(TableTextBuilder.quotedTableRectReads.count, 2, "width \(width)")
        }
    }

    // MARK: - Cost (q18)

    /// Bodies holding tables in every place a table can stand: around
    /// text, first and last, two touching, under an item, in an alert, a
    /// formula in a cell and beside the table, a cell of `$` that is no
    /// formula, one empty cell, a note cited in a cell, code in a cell.
    private static let tableBodies = [
        "> before\n> | a | b |\n> |:-|-:|\n> | 1 | [l](https://e.com) |\n> after",
        "> | h | **b** |\n> |---|---|\n> | `c` | x |",
        "> | a |\n> |---|\n> | 1 |\n> | b |\n> |---|\n> | 2 |\n> after",
        "> - item\n>\n>   | a | b |\n>   |---|---|\n>   | 1 | 2 |\n> - next",
        "> [!NOTE]\n> text\n> | a | b |\n> |---|---|\n> | 1 | 2 |\n> more",
        "> | $x^2$ | b |\n> |---|---|\n> | 1 | 2 |",
        "> text $y$ here\n> | a | b |\n> |---|---|\n> | 1 | costs $5 and $6 |\n>\n> $$\n> z\n> $$",
        "> | |\n> |---|\n> | |",
        "> | a[^1] | b |\n> |---|---|\n> | 1 | 2 |\n\n[^1]: the note",
        "> ## Heading\n> | a | b | c |\n> |---|:-:|--:|\n> | 1 | 2 |\n> | x | y | z | w |\n> ---",
    ]

    /// An attributed string written out run by run — characters, ranges,
    /// every attribute — with the objects a conversion makes anew each time
    /// (the table, its cells, the quoted table's box) written by what they
    /// hold, so two conversions of one body compare equal exactly when
    /// they draw and measure alike.
    private func signature(_ ns: NSAttributedString) -> [String] {
        func described(_ value: Any) -> String {
            switch value {
            case let box as QuotedTableBox:
                return "box(\(box.layout.columnCount) \(box.layout.showsHeader) \(box.layout.cellRanges) "
                    + "\(box.ruleColor) \(box.background))"
            case let style as NSParagraphStyle:
                let layers: [NSTextBlock.Layer] = [.padding, .border, .margin]
                let edges: [NSRectEdge] = [.minX, .maxX, .minY, .maxY]
                let blocks = style.textBlocks.map { block -> String in
                    let widths = layers.flatMap { layer in edges.map { block.width(for: layer, edge: $0) } }
                    guard let cell = block as? NSTextTableBlock else { return "block \(widths)" }
                    let table = cell.table
                    let tableWidths = layers.flatMap { layer in edges.map { table.width(for: layer, edge: $0) } }
                    let inset = (table as? FullWidthTextTable)?.leadingInset ?? -1
                    return "cell(\(cell.startingRow) \(cell.startingColumn) \(widths) "
                        + "\(String(describing: cell.backgroundColor)) \(cell.verticalAlignment.rawValue) "
                        + "\(table.numberOfColumns) \(tableWidths) \(inset))"
                }
                return "style(\(style.alignment.rawValue) \(style.paragraphSpacing) \(style.paragraphSpacingBefore) "
                    + "\(style.minimumLineHeight) \(style.maximumLineHeight) \(style.lineSpacing) "
                    + "\(style.headIndent) \(style.firstLineHeadIndent) \(style.tailIndent) \(blocks))"
            case let font as NSFont:
                return "font(\(font.fontName) \(font.pointSize))"
            default:
                return String(describing: value)
                    .replacingOccurrences(of: #"0x[0-9a-f]+"#, with: "0x", options: .regularExpression)
            }
        }
        var runs = [ns.string]
        ns.enumerateAttributes(in: NSRange(location: 0, length: ns.length)) { attributes, range, _ in
            runs.append("\(range.location)+\(range.length) "
                + attributes.map { "\($0.key.rawValue)=\(described($0.value))" }.sorted().joined(separator: " "))
        }
        return runs
    }

    /// A body that goes straight into the converter (the measurer, the
    /// quote and alert views, the selection's strings) carries each table
    /// on one character (`QuotedTableStandIn.carrier`), and converts to the
    /// very string the cells' stand-in gives — run for run, attribute for
    /// attribute, height for height — in both spacings, with and without a
    /// math engine; whether it needs the engine is the same answer.
    func testACarrierStandInConvertsToTheCellsStandInsString() throws {
        for spacing in [BodySpacing.compact, .comfortable] {
            let theme = theme(spacing)
            let renderer = MarkdownRenderer(theme: theme, fontScale: 1)
            for markdown in Self.tableBodies {
                let contents = bodies(markdown, theme: theme)
                XCTAssertFalse(contents.isEmpty, markdown)
                for content in contents {
                    let cells = renderer.renderQuotedBody(content)
                    let carrier = renderer.renderQuotedBody(content, tables: .carrier)
                    XCTAssertEqual(BlockTextConverter.needsMath(carrier), BlockTextConverter.needsMath(cells), markdown)
                    for math in [MathRendering.none, DocumentSearch.searchMathPlaceholder] {
                        let fromCells = BlockTextConverter.quotedBody(cells, renderer: renderer, math: math)
                        let fromCarrier = BlockTextConverter.quotedBody(carrier, renderer: renderer, math: math)
                        var drawsTable = false
                        fromCarrier.enumerateAttribute(.quotedTable,
                                                       in: NSRange(location: 0, length: fromCarrier.length)) { value, _, stop in
                            if value != nil { drawsTable = true; stop.pointee = true }
                        }
                        XCTAssertTrue(drawsTable, "a table is drawn: \(markdown)")
                        XCTAssertEqual(signature(fromCarrier), signature(fromCells), "\(spacing) \(markdown)")
                        for width in Self.widths {
                            XCTAssertEqual(BlockHeightMeasurer.exactHeight(text: fromCarrier, width: width),
                                           BlockHeightMeasurer.exactHeight(text: fromCells, width: width),
                                           "\(spacing) \(markdown) at \(width)")
                        }
                    }
                }
            }
        }
    }

    /// Opening a document renders a quoted table's cells ONCE, in the
    /// table's build (`splicingQuotedTables`), as the page renders its
    /// table's: no cell is rendered into a stand-in the splice throws away
    /// (`MarkdownRenderer.standInCellRenders`) — the measure, the rows it
    /// finishes with a math engine, a re-measure at a new width. Until
    /// then every cell was rendered and converted twice, and a 10-column,
    /// 2 000-row table in a quote opened in 1.9× its page twin's
    /// instructions. The control: a reader of the rendered body itself
    /// (Find, the footnote links) still gets the cells, one render each.
    @MainActor
    func testOpeningRendersAQuotedTablesCellsOnce() {
        let theme = theme()
        let rows = (0..<20).map { "> | r\($0) | **x** | y |" }.joined(separator: "\n")
        let markdown = "> text\n> | a | b | c |\n> |---|---|---|\n" + rows
            + "\n\n> [!TIP]\n> | p | q |\n> |---|---|\n> | 1 | 2 |\n\n> with $x$ a formula\n> | m | n |\n> |---|---|\n> | 3 | 4 |"
        let before = MarkdownRenderer.standInCellRenders.count
        let blocks = MarkdownBlockParser(theme: theme, fontScale: 1).parse(markdown)
        let raw = BlockHeightMeasurer.measure(blocks: blocks, theme: theme, fontScale: 1, contentWidth: 600, math: nil)
        XCTAssertEqual(raw.mathPendingRows.count, 1, "the body with a formula waits for the engine")
        let finished = BlockHeightMeasurer.measureMathRows(raw.mathPendingRows, in: raw, blocks: blocks, theme: theme,
                                                           fontScale: 1, contentWidth: 600,
                                                           math: DocumentSearch.searchMathPlaceholder)
        _ = BlockHeightMeasurer.measure(blocks: blocks, theme: theme, fontScale: 1, contentWidth: 420,
                                        math: MathRendering.none)
        XCTAssertEqual(finished.converted.count, 3)
        XCTAssertEqual(MarkdownRenderer.standInCellRenders.count - before, 0, "no cell rendered into a stand-in")
        let renderer = MarkdownRenderer(theme: theme, fontScale: 1)
        for content in bodies(markdown, theme: theme) { _ = renderer.renderQuotedBody(content) }
        XCTAssertEqual(MarkdownRenderer.standInCellRenders.count - before, 3 * 21 + 2 * 2 + 2 * 2, "Find still reads the cells")
    }
}

// MARK: - Tables written in HTML (K45, 1.19)

/// A data table written in HTML inside a quote or an alert is the table the
/// page draws: read by the page's one reader (`htmlDataTable`, asked by the
/// body's one walk, `readingQuoteBody`), drawn by the quote's one table
/// renderer. Until 1.19 each of its rows was a paragraph, and a table
/// indented as READMEs indent them (its cells four columns in) drew code
/// boxes with the tags in them. What the page draws as a layout, a table
/// not closed yet and one a list item owns stay what they were.
extension QuotedTableTests {

    private struct Table: Equatable {
        let cells: Cells
        let style: TableStyle
    }

    private func htmlTables(quote markdown: String) -> [Table] {
        bodies(markdown).flatMap { MarkdownRenderer.quotedBodyLines($0, definitions: .none) }.compactMap { line in
            guard case .table(let table) = line else { return nil }
            return Table(cells: Cells(headers: table.headers, rows: table.rows, alignments: table.alignments),
                         style: table.style)
        }
    }

    private func htmlTables(page markdown: String) -> [Table] {
        MarkdownBlockParser(theme: theme(), fontScale: 1).parse(markdown).compactMap { block in
            guard case .table(let headers, let rows, let alignments, let style) = block.content else { return nil }
            return Table(cells: Cells(headers: headers, rows: rows, alignments: alignments), style: style)
        }
    }

    private func quoted(_ page: String, _ marker: String = "> ") -> String {
        page.components(separatedBy: "\n").map { marker + $0 }.joined(separator: "\n")
    }

    /// What a body draws, line by line: a paragraph's characters, "-" for a
    /// paragraph break, any other kind by name.
    private func drawn(_ markdown: String) -> [String] {
        bodies(markdown).flatMap { MarkdownRenderer(theme: theme()).renderedQuotedBodyLines($0) }.map { line, text in
            switch line {
            case .text: return String(text.characters)
            case .blank: return "-"
            case .table(let table): return "table \(table.headers) \(table.rows)"
            case .code: return "code"
            case .rule: return "rule"
            case .heading: return "heading"
            default: return "\(line)"
            }
        }
    }

    /// Page forms of data tables: one line per row, README indentation, one
    /// line in all, sections with alignments, omitted end tags, capitals,
    /// three spaces in, a cell over several lines, inline marks, a header
    /// row alone — and without a header row.
    private static let htmlShapes = [
        "<table>\n<tr><th>Name</th><th>Role</th></tr>\n<tr><td>Ann</td><td>lead</td></tr>\n</table>",
        "<table>\n  <thead>\n    <tr>\n      <th>Name</th>\n      <th>Role</th>\n    </tr>\n  </thead>\n  <tbody>\n    <tr>\n"
            + "      <td>Ann</td>\n      <td>lead</td>\n    </tr>\n  </tbody>\n</table>",
        "<table><tr><th>A</th><th>B</th></tr><tr><td>1</td><td>2</td></tr></table>",
        "<table width=\"80%\">\n<thead align=\"center\"><tr><th>A</th><th align=\"right\">B</th></tr></thead>\n"
            + "<tbody><tr><td>1</td></tr></tbody>\n</table>",
        "<table>\n<tr><th>A<th>B\n<tr><td>1<td>2\n</table>",
        "   <TABLE>\n<TR><TH>A</TH><TH>B</TH></TR>\n<TR><TD>1</TD><TD>2</TD></TR>\n</TABLE>",
        "<table>\n<tr><th>A</th><th>B</th></tr>\n<tr>\n<td>\n    one\n    two<br>three\n</td>\n<td>x | y &amp; `c`</td>\n</tr>\n</table>",
        "<table>\n<tr><th>A</th><th>B</th></tr>\n</table>",
        "<table>\n<tr><td>⌘F</td><td><b>Find</b></td></tr>\n<tr><td>⌘G</td><td align=\"right\">[Next](https://e.com)</td></tr>\n</table>",
        "<table>\n    <tr>\n        <td>a</td>\n        <td>b</td>\n    </tr>\n    <tr>\n        <td>c</td>\n    </tr>\n</table>",
    ]

    /// One reader: in a quote, a quote in a quote, an alert, a quote in a
    /// list item, and between lines of text, every shape is the page's
    /// table — cells, alignments and style — and the only one.
    func testAnHTMLDataTableIsThePagesTable() {
        for page in Self.htmlShapes {
            let expected = htmlTables(page: page)
            XCTAssertEqual(expected.count, 1, page)
            for markdown in [quoted(page), quoted(page, "> > "), "> [!WARNING]\n" + quoted(page),
                             "- item\n\n" + quoted(page, "  > "), "> above\n" + quoted(page) + "\n> below",
                             "> - item\n>\n> text\n" + quoted(page)] {
                XCTAssertEqual(htmlTables(quote: markdown), expected, markdown.debugDescription)
            }
        }
    }

    /// One renderer: a quote whose table is written in HTML converts to the
    /// very string its Markdown twin does — run for run, attribute for
    /// attribute —, is as tall at every width, prints the same lines and
    /// copies the same text; Find counts the same matches.
    func testAnHTMLTableIsDrawnAsItsMarkdownTwin() throws {
        let html = "<table>\n  <tr>\n    <th>Name</th>\n    <th align=\"right\">Link</th>\n  </tr>\n  <tr>\n    <td>**Ann** a</td>\n"
            + "    <td>[page](https://e.com/a)</td>\n  </tr>\n  <tr>\n    <td>`code`</td>\n    <td></td>\n  </tr>\n</table>"
        let twin = "| Name | Link |\n|---|--:|\n| **Ann** a | [page](https://e.com/a) |\n| `code` |  |"
        for (above, below, marker) in [("", "", "> "), ("> a line\n", "\n> a line after", "> "), ("> [!TIP]\n", "", "> "),
                                       ("> # Title\n", "\n> ---", "> "), ("", "\n> > after", "> > "),
                                       ("- item\n\n", "", "  > ")] {
            let (first, second) = (above + quoted(html, marker) + below, above + quoted(twin, marker) + below)
            for spacing in [BodySpacing.compact, .comfortable] {
                let theme = theme(spacing)
                for width in Self.widths {
                    let (blocks, measured) = self.measured(first, theme: theme, width: width)
                    let (twinBlocks, twinMeasured) = self.measured(second, theme: theme, width: width)
                    XCTAssertEqual(blocks.count, twinBlocks.count)
                    for (row, (block, other)) in zip(blocks, twinBlocks).enumerated() {
                        XCTAssertEqual(measured.table.rowHeight(row), twinMeasured.table.rowHeight(row), "\(first) at \(width)")
                        guard width == Self.widths[2], let string = measured.converted[block.id] else { continue }
                        XCTAssertEqual(signature(string), signature(try XCTUnwrap(twinMeasured.converted[other.id])), first)
                    }
                }
                /// Print's lines: characters, or the line itself.
                func printed(_ markdown: String) -> [String] {
                    bodies(markdown).flatMap { MarkdownRenderer(theme: theme).printedQuotedBody($0) }.map { line in
                        switch line {
                        case .text(let text), .heading(let text, _): return String(text.characters)
                        default: return "\(line)"
                        }
                    }
                }
                XCTAssertEqual(printed(first), printed(second), first)
            }
            func copied(_ markdown: String) throws -> String {
                let (blocks, measured) = self.measured(markdown, theme: theme(), width: 500)
                let text: (MarkdownBlock) -> NSAttributedString? = { measured.converted[$0.id] }
                let all = try XCTUnwrap(DocumentSelection.selectAll(rowCount: blocks.count) { text(blocks[$0])?.length ?? 1 })
                return DocumentCopyBuilder.build(SelectionRows.pieces(of: all, blocks: blocks, text: text,
                                                                      table: { _ in nil })).plain
            }
            XCTAssertEqual(try copied(first), try copied(second))
            XCTAssertTrue(try copied(first).contains("Name\tLink\nAnn a\tpage\ncode\t"), first)
            for term in ["a", "page"] {
                func matches(_ markdown: String) -> Int {
                    let blocks = MarkdownBlockParser(theme: theme(), fontScale: 1).parse(markdown)
                    return DocumentSearch.computeMatches(in: blocks, term: term, theme: theme()).matchBlockIds.count
                }
                XCTAssertGreaterThan(matches(first), 0)
                XCTAssertEqual(matches(first), matches(second), "\(term) in \(first)")
            }
        }
    }

    /// Without a header row (O29) it is the page's headerless grid in the
    /// quote too, on screen and on paper: no header band, its first column
    /// as wide as its widest cell — never the equal columns of a grid.
    func testAHeaderlessHTMLTableIsThePagesHeaderlessGrid() throws {
        let page = "<table>\n<tr><td>⌘F</td><td>Find in the document</td></tr>\n<tr><td>⌘G</td><td>Next</td></tr>\n</table>"
        func table(_ ns: NSAttributedString) throws -> FullWidthTextTable {
            let style = try XCTUnwrap(ns.attribute(.paragraphStyle, at: 0, effectiveRange: nil) as? NSParagraphStyle)
            return try XCTUnwrap((style.textBlocks.last as? NSTextTableBlock)?.table as? FullWidthTextTable)
        }
        let (blocks, measured) = self.measured(quoted(page), theme: theme(), width: 500)
        let string = try XCTUnwrap(measured.converted[blocks[0].id])
        let (pageBlocks, pageMeasured) = self.measured(page, theme: theme(), width: 500)
        let drawn = try XCTUnwrap(pageMeasured.tables[pageBlocks[0].id])
        XCTAssertEqual(string.string, drawn.string.string)
        let box = try XCTUnwrap(string.attribute(.quotedTable, at: 0, effectiveRange: nil) as? QuotedTableBox)
        XCTAssertEqual(box.layout, drawn.layout)
        XCTAssertFalse(box.layout.showsHeader)
        XCTAssertNotNil(try table(string).fixedFirstColumnWidth)
        XCTAssertEqual(try table(string).fixedFirstColumnWidth, try table(drawn.string).fixedFirstColumnWidth)
        let printed = MarkdownRenderer(theme: theme()).printedQuotedBody(try XCTUnwrap(bodies(quoted(page)).first))
        guard case .table(let headers, let rows, _, .headerlessGrid, _)? = printed.first else { return XCTFail("\(printed)") }
        XCTAssertEqual(headers, [])
        XCTAssertEqual(rows.count, 2)
    }

    /// The lines around it are a table's: text right above it is a
    /// paragraph, text right below starts one (`---` a rule, a line four
    /// columns in code, never more of a cell), two tables touch, a wrapper
    /// around it draws nothing.
    func testTheLinesAroundAnHTMLTable() {
        let table = "> <table>\n>     <tr><th>A</th><th>B</th></tr>\n>     <tr><td>1</td><td>2</td></tr>\n> </table>"
        let shown = "table [\"A\", \"B\"] [[\"1\", \"2\"]]"
        XCTAssertEqual(drawn("> above\n\(table)\n> below"), ["above", shown, "below"])
        XCTAssertEqual(drawn("> above\n>\n\(table)\n>\n> below"), ["above", "-", shown, "-", "below"])
        XCTAssertEqual(drawn("\(table)\n> ---\n> x"), [shown, "rule", "x"])
        XCTAssertEqual(drawn("\(table)\n>     code"), [shown, "code"])
        XCTAssertEqual(drawn("> above\n\(table)\n>     code"), ["above", shown, "code"])
        // Its last line four columns in is no open code block either.
        XCTAssertEqual(drawn(table.replacingOccurrences(of: "> </table>", with: ">     </table>") + "\n>     code\n> x"),
                       [shown, "code", "x"])
        XCTAssertEqual(drawn("\(table)\n\(table)"), [shown, shown])
        XCTAssertEqual(drawn("\(table)\n> | A | B |\n> |---|---|\n> | 1 | 2 |"), [shown, shown])
        XCTAssertEqual(drawn("> | A | B |\n> |---|---|\n> | 1 | 2 |\n\(table)"), [shown, shown])
        XCTAssertEqual(drawn("> <div align=\"center\">\n\(table)\n> </div>"), [shown])
        XCTAssertEqual(drawn("> <p>above\n\(table)\n> </p>"), ["above", shown])
        XCTAssertEqual(drawn("> - item\n\(table)\n> - next"), ["• item", shown, "• next"])
    }

    /// No data table: what the page draws as a layout (a `colspan`, a single
    /// row), a table a list item owns, one in raw text or in code, one not
    /// closed — the paragraphs they were. While a quote is being typed
    /// (Source Edit side by side) no word goes missing at any length.
    func testWhatIsNoHTMLDataTableStaysParagraphs() {
        XCTAssertEqual(drawn("> <table>\n> <tr><td colspan=\"2\">a</td></tr>\n> <tr><td>b</td><td>c</td></tr>\n> </table>"),
                       ["a", "-", "b c"])
        XCTAssertEqual(drawn("> <table>\n> <tr><td>a</td><td>b</td></tr>\n> </table>"), ["a b"])
        XCTAssertEqual(drawn("> <table>\n> <tr><th>A</th><th>B</th></tr>\n> <tr><td>1</td><td>2</td></tr>"),
                       ["A B", "-", "1 2"])
        let rows = "<table>\n<tr><th>A</th><th>B</th></tr>\n<tr><td>1</td><td>2</td></tr>\n</table>"
        XCTAssertEqual(drawn("> - item\n" + quoted(rows, ">   ")), ["• item A B 1 2"])
        XCTAssertEqual(drawn("> <pre>\n" + quoted(rows) + "\n> </pre>"), ["<pre> A B 1 2 </pre>"])
        XCTAssertEqual(drawn("> ```\n" + quoted(rows) + "\n> ```"), ["code"])
        // The control: the same rows, closed and in no such place.
        XCTAssertEqual(drawn(quoted(rows)), ["table [\"A\", \"B\"] [[\"1\", \"2\"]]"])

        let typed = "> [!NOTE]\n> first\n" + quoted("<table>\n<tr><th>second</th><th>third</th></tr>\n"
            + "<tr><td>fourth</td><td><b>fifth</b> sixth</td></tr>\n</table>\nseventh")
        let words = ["first", "second", "third", "fourth", "fifth", "sixth", "seventh"]
        for length in 1...typed.count {
            let part = String(typed.prefix(length))
            let shown = drawn(part).joined(separator: " ")
            for word in words where part.contains(word) {
                XCTAssertTrue(shown.contains(word), "\(word) in \(part.debugDescription): \(shown)")
            }
        }
    }

    /// Notes cited in its cells are numbered in reading order, references in
    /// them resolve and an anchor in one is a link's target, as in the
    /// page's table (constraints 22, 40).
    func testNotesLinksAndAnchorsInAnHTMLTablesCells() {
        let definitions = "\n\n[r]: https://e.com/r\n\n[^b]: Below.\n[^c]: Cell.\n[^h]: Header.\n[^a]: Above."
        let markdown = "> above [^a]\n> <table>\n> <tr><th>h [^h]</th><th>g</th></tr>\n> <tr>\n> <td>[text][r]</td>\n"
            + "> <td><a id=\"here\"></a>x [^c]</td>\n> </tr>\n> </table>\n> below [^b]" + definitions
        let listed = notes(markdown)
        XCTAssertEqual(["Above.", "Header.", "Cell.", "Below."].map { note in
            listed?.firstIndex { $0.hasSuffix(note) } ?? -1
        }, [0, 1, 2, 3], "\(listed ?? [])")
        XCTAssertEqual(listed, notes(twin(markdown)))
        XCTAssertEqual(htmlTables(quote: markdown), htmlTables(page: twin(markdown)))
        XCTAssertEqual(htmlTables(quote: markdown).first?.cells.rows.first?.first, "[text](<https://e.com/r>)")
        // Read cell by cell, as on the page: a citation in code that runs
        // over two of the cell's lines is code, not the first note.
        let code = "> <table>\n> <tr><th>A</th><th>B</th></tr>\n> <tr><td>`a\n> [^b] c`</td><td>x [^a]</td></tr>\n> </table>\n"
            + ">\n> y [^b]\n\n[^b]: Second.\n[^a]: First."
        XCTAssertEqual(notes(code), notes(twin(code)))
        XCTAssertEqual(notes(code)?.first?.hasSuffix("First."), true, "\(notes(code) ?? [])")
        let blocks = MarkdownBlockParser(theme: theme(), fontScale: 1).parse(markdown)
        XCTAssertEqual(HeadingAnchors.targets(of: blocks, renderer: MarkdownRenderer(theme: theme())).anchors.map(\.name), ["here"])
    }

    /// Print draws it as a table block prints, its cells the PDF's text and
    /// its links annotated; section copy takes the source as written.
    @MainActor
    func testAnHTMLTablePrintsWithItsLinksAndIsCopiedAsWritten() async throws {
        let table = "> <table>\n>     <tr><th>Kind</th><th>Example</th></tr>\n"
            + ">     <tr><td>Link</td><td><a href=\"https://example.com/q\">QuickMD</a></td></tr>\n> </table>"
        let markdown = "# A\n\n> Above\n\(table)\n> Below\n\n# B"
        var options = ExportOptions.standard(fonts: .system)
        options.links = true
        let document = await PrintPreparation.prepare(documentText: markdown, options: options) { _ in
            DiagramPictures.Collected()
        }
        let pdf = try XCTUnwrap(PDFExportManager.generateMultiPagePDF(document).flatMap(PDFDocument.init(data:)))
        let page = try XCTUnwrap(pdf.page(at: 0))
        let text = page.string ?? ""
        for word in ["Above", "Kind", "Example", "Link", "QuickMD", "Below"] { XCTAssertTrue(text.contains(word), word) }
        XCTAssertFalse(text.contains("<t"), text)
        let link = try XCTUnwrap(page.annotations.first { $0.type == "Link" })
        XCTAssertEqual(link.url, URL(string: "https://example.com/q"))
        XCTAssertTrue((page.selection(for: link.bounds.insetBy(dx: 0.5, dy: 2))?.string ?? "").contains("QuickMD"))

        let blocks = MarkdownBlockParser(theme: theme(), fontScale: 1).parse(markdown)
        let section = try XCTUnwrap(SectionExtractor.extractSection(from: markdown, entry: ToCEntry.entries(of: blocks)[0],
                                                                    blocks: blocks))
        XCTAssertTrue(section.contains(table), section)
    }

    /// The work: a quote without a `<table>` line, or whose tables are never
    /// closed, is never read for one, and its lines are not walked for it; a
    /// quote's tables cost a bounded number of reads per line.
    func testAnHTMLTableInAQuoteIsReadInLinearTimeAndCostsOtherQuotesNothing() {
        func work(_ markdown: String) -> (scans: Int, closers: Int, walked: Int) {
            let scans = MarkdownBlockParser.htmlTableScansForTesting.count
            let closers = MarkdownBlockParser.tableCloserScansForTesting.count
            let walked = MarkdownBlockParser.quoteBodyFenceLinesReadForTesting
            for body in bodies(markdown) { _ = MarkdownRenderer.quotedBodyLines(body, definitions: .none) }
            return (MarkdownBlockParser.htmlTableScansForTesting.count - scans,
                    MarkdownBlockParser.tableCloserScansForTesting.count - closers,
                    MarkdownBlockParser.quoteBodyFenceLinesReadForTesting - walked)
        }
        let others = ["> text <table>", "> <b>bold</b> text", "> | a | b |", "> |---|---|", "> | 1 | <td> |", ">", "> <div>",
                      "> - item", "> <tabler>", "> </div>", "> <br>"]
        let none = work(Array(repeating: others.joined(separator: "\n"), count: 60).joined(separator: "\n"))
        XCTAssertEqual([none.scans, none.closers, none.walked], [0, 0, 0])
        XCTAssertEqual(work(Array(repeating: "> <table>\n> <tr><td>a\n>", count: 100).joined(separator: "\n")).scans, 0)
        // A note's text draws no table: it is not read for one.
        let scans = MarkdownBlockParser.htmlTableScansForTesting.count
        _ = MarkdownBlockParser.quoteBodyFences(["<table>", "<tr><th>A</th><th>B</th></tr>", "<tr><td>1</td></tr>", "</table>"],
                                                indentedCode: false)
        XCTAssertEqual(MarkdownBlockParser.htmlTableScansForTesting.count, scans)
        func tables(_ count: Int) -> String {
            Array(repeating: "> <table>\n> <tr><th>A</th><th>B</th></tr>\n> <tr><td>1</td><td>2</td></tr>\n> </table>",
                  count: count).joined(separator: "\n")
        }
        let (few, many) = (work(tables(20)), work(tables(200)))
        XCTAssertGreaterThan(few.scans, 0)
        XCTAssertEqual(many.scans, few.scans * 10)
        XCTAssertEqual(many.closers, few.closers * 10)
        XCTAssertLessThanOrEqual(many.scans, 200 * 5 * 8, "reads per line of a table")
    }
}
