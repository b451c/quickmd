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
                guard case .table(let headers, let rows, let alignments) = line else { return nil }
                return Cells(headers: headers, rows: rows, alignments: alignments)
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
            drawQuotedTables(in: dirtyRect) { super.draw(dirtyRect) }
        }

        override func drawBackground(in rect: NSRect) {
            super.drawBackground(in: rect)
            drawQuotedTableGrounds(quotedTables(), in: rect)
            (layoutManager as? DocumentSelectionLayoutManager)?.drawSelection(in: rect, of: self)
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
            if case .table(let headers, _, _, let indent) = $0 { return headers == ["Kind", "Example"] && indent == 0 }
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
}
