import Foundation
import AppKit

// MARK: - What the document selection covers, row by row
//
// `SelectionController` (VirtualBlockList.swift) owns the selection, the views
// and the gestures; what a selection MEANS for each row — the pieces a copy is
// built from (S-D8, v1.13 TS-D8) and Source Edit's hint (S-D14b, TS-D10) — is
// decided here, from the blocks and their selectable strings alone, so it works
// for rows that were never materialized and is unit-tested directly. Compiled
// into the app AND the test target (no view code).

/// Which text views are attached to which row (`SelectionController`'s
/// registry, S-D5): blockId → EVERY view attached to that block, weakly.
///
/// Several views per id, not one: with a visible window, AppKit and SwiftUI
/// keep more than one hosting view alive for a row's content at a time (a
/// cell back in the reuse queue that still holds the row, a cell prepared
/// ahead of the scroll), and each of them attaches. With one slot per id
/// (1.11–1.15) the LAST to attach won; when that view was dismantled, freed
/// or simply not in the table, the view on screen — whose `attachSelection`
/// short-circuits on an unchanged id — was lost for good: its link clicks
/// went nowhere and the selection fell back to "whole row by half" (E2E
/// 2026-11-11, "reg none"). A view leaves only by its own `remove`; the one
/// ON DISPLAY is picked when asked (`displayed(for:where:)`). Generic so the
/// contract is unit-tested without the view classes.
struct AttachedViewRegistry<View: AnyObject> {
    private final class Box {
        weak var view: View?
        init(_ view: View) { self.view = view }
    }
    private var entries: [String: [Box]] = [:]

    /// `view` is attached to `blockId` (again: it moves to the end).
    mutating func add(_ view: View, for blockId: String) {
        if entries.count > 256 {
            entries = entries.compactMapValues { boxes in
                let live = boxes.filter { $0.view != nil }
                return live.isEmpty ? nil : live
            }
        }
        var boxes = entries[blockId, default: []].filter { $0.view != nil && $0.view !== view }
        boxes.append(Box(view))
        entries[blockId] = boxes
    }

    /// `view` leaves `blockId`; the other views attached to it stay.
    mutating func remove(_ view: View, for blockId: String) {
        guard let boxes = entries[blockId], boxes.contains(where: { $0.view === view }) else { return }
        let rest = boxes.filter { $0.view != nil && $0.view !== view }
        entries[blockId] = rest.isEmpty ? nil : rest
    }

    /// The latest attached live view of `blockId` that `isShown` accepts — a
    /// cell taking over a row wins over the cell that showed it before.
    func displayed(for blockId: String, where isShown: (View) -> Bool) -> View? {
        for box in (entries[blockId] ?? []).reversed() {
            if let view = box.view, isShown(view) { return view }
        }
        return nil
    }

    /// Whether any live view attached to `blockId` passes `test`.
    func contains(_ blockId: String, where test: (View) -> Bool) -> Bool {
        displayed(for: blockId, where: test) != nil
    }

    /// Every live attached view.
    var allViews: [View] { entries.values.joined().compactMap { $0.view } }
}

/// Where a row's part of the selection runs on into a row its text is cut
/// from or into (`SelectionRows.joins`): there the line at the cut is
/// highlighted as the uncut text would highlight it
/// (`DocumentSelectionLayoutManager.selectionJoins`).
struct SelectionJoins: OptionSet, Equatable {
    let rawValue: Int
    /// From the row before: the first line runs from the text's left edge.
    static let fromPrevious = SelectionJoins(rawValue: 1)
    /// Into the row after: the last line runs to the text's right edge.
    static let intoNext = SelectionJoins(rawValue: 2)
}

enum SelectionRows {

    /// A text row that continues the one before it: a long paragraph or list
    /// cut into rows (`MarkdownBlock.joinsPrevious` on a `.text` row,
    /// `MarkdownBlockParser.textChunkLineLimit` — between two joined lines,
    /// or between two hard-broken lines of one paragraph). Not a nested
    /// quote group (`joinsPrevious` on a quote row): a quote level of its
    /// own, in a column of its own.
    static func isCut(_ block: MarkdownBlock) -> Bool {
        guard block.joinsPrevious, case .text = block.content else { return false }
        return true
    }

    /// Where `selection` runs THROUGH a cut at `row`'s edges, as one text
    /// view would draw the uncut text, whose line break at the cut is a
    /// character (a row's end is before it, the next row's offset 0 after
    /// it):
    /// - into the next row (`.intoNext`) when the selection covers the end
    ///   of `row` and that line break — it starts before `row`'s end and
    ///   ends at the next row's start or later;
    /// - from the previous row (`.fromPrevious`) when it covers characters
    ///   on both sides — the previous row's end and `row`'s start.
    /// A selection that ends at `row`'s end, or starts at the next row's
    /// start, does not; nor does any boundary between two blocks. One that
    /// STARTS at the upper row's end covers the line break too, but the rows
    /// draw it as one from the next row's start (a recorded limit: the
    /// upper row has no selected character to draw the break's rect from).
    /// `length` answers a row's selectable string length. Asked only next to
    /// a cut.
    static func joins(of selection: DocumentSelection, row: Int, blocks: [MarkdownBlock],
                      length: (Int) -> Int) -> SelectionJoins {
        guard !selection.isEmpty, row >= 0, row < blocks.count else { return [] }
        let (start, end) = selection.normalized
        func coversEnd(of upper: Int) -> Bool { start < SelectionPoint(row: upper, offset: length(upper)) }
        var joins: SelectionJoins = []
        if row > 0, isCut(blocks[row]), coversEnd(of: row - 1), SelectionPoint(row: row, offset: 0) < end {
            joins.insert(.fromPrevious)
        }
        if row + 1 < blocks.count, isCut(blocks[row + 1]), coversEnd(of: row),
           SelectionPoint(row: row + 1, offset: 0) <= end {
            joins.insert(.intoNext)
        }
        return joins
    }

    /// Rows selected whole, with no text of their own to select (S-D3). A
    /// table is NOT one since v1.13 (TS-D5): it is one text view over its
    /// cells, its selectable string is `TableTextBuilder`'s.
    static func isAtomic(_ block: MarkdownBlock) -> Bool {
        switch block.content {
        case .image, .imageRow, .svgImage, .mathBlock, .mermaidDiagram: return true
        case .text, .codeBlock, .blockquote, .alert, .heading, .table: return false
        }
    }

    /// A row with captions under its pictures (1.18, O28) as copied, in
    /// reading order: each picture's alt (as a row's alt is copied), its
    /// caption on the next line with its inline styles and links (RTF),
    /// a blank line between two pictures; a picture with neither adds
    /// nothing. An alt that only repeats its caption's first line (the
    /// all-contributors avatar's alt is the name under it) is left out, so
    /// the name is copied once (K43): the plain text and the RTF are both
    /// this string, for every selection that holds the row.
    static func captionedRowText(_ images: [RowImage]) -> NSAttributedString {
        let text = NSMutableAttributedString()
        for image in images {
            var alt = image.alt.trimmingCharacters(in: .whitespacesAndNewlines)
            // Its scripts too: plain text writes their forms, RTF raises them.
            let caption = image.caption.flatMap { caption in
                (try? NSAttributedString(caption.text, including: \.appKit)).map {
                    let scripted = ScriptPlainText.carryingScripts(of: caption.text, into: $0)
                    return ScriptPlainText.cut(scripted, NSRange(location: 0, length: scripted.length))
                }
            }
            if let caption, alt == firstLine(of: caption.string) { alt = "" }
            guard !alt.isEmpty || caption != nil else { continue }
            if text.length > 0 { text.append(NSAttributedString(string: "\n\n")) }
            text.append(NSAttributedString(string: alt))
            if let caption {
                if !alt.isEmpty { text.append(NSAttributedString(string: "\n")) }
                text.append(caption)
            }
        }
        return text
    }

    /// A caption's first line as read: its drawn characters (its bold, its
    /// links and its tags are no characters) up to its first line break,
    /// white space trimmed.
    static func firstLine(of caption: String) -> String {
        let line = caption.prefix { $0 != "\n" && $0 != "\u{2028}" && $0 != "\u{2029}" && $0 != "\r" && $0 != "\r\n" }
        return line.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// An image row's copy text: the non-empty alts in order, a space
    /// between two pictures, a line break where the row has a hard break
    /// (a picture without alt adds nothing, as a lone image copies "").
    static func rowAltText(_ images: [RowImage]) -> String {
        var text = ""
        var breakPending = false
        for image in images {
            if image.separator == .lineBreak { breakPending = true }
            let alt = image.alt.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !alt.isEmpty else { continue }
            if !text.isEmpty { text += breakPending ? "\n" : " " }
            text += alt
            breakPending = false
        }
        return text
    }

    // MARK: Copy (S-D8 / TS-D8)

    /// The copy pieces of `selection`, in document order.
    ///
    /// `text` answers the selectable string of a text row (S-D2) and `table`
    /// a table row's string plus its cell layout — the SAME string the row's
    /// view shows, so the selection's offsets index the right characters.
    static func pieces(of selection: DocumentSelection, blocks: [MarkdownBlock],
                       text: (MarkdownBlock) -> NSAttributedString?,
                       table: (MarkdownBlock) -> TableText?) -> [SelectionPiece] {
        parts(of: selection, blocks: blocks, text: text, table: table).map(\.piece)
    }

    /// `pieces`, each marked with whether it CONTINUES the piece before it:
    /// its row only continues the previous row (`MarkdownBlock.joinsPrevious`
    /// — a long block cut into rows, a nested quote group) and that row gave
    /// a piece too. `DocumentCopyBuilder.build(parts:)` joins those with a
    /// line break instead of a blank line.
    static func parts(of selection: DocumentSelection, blocks: [MarkdownBlock],
                      text: (MarkdownBlock) -> NSAttributedString?,
                      table: (MarkdownBlock) -> TableText?) -> [DocumentCopyBuilder.Part] {
        guard let span = selection.rowSpan else { return [] }
        var parts: [DocumentCopyBuilder.Part] = []
        parts.reserveCapacity(span.count)
        var lastRowWithPiece: Int?

        for row in span where row < blocks.count {
            let block = blocks[row]
            guard let piece = piece(of: selection, row: row, block: block, text: text, table: table) else { continue }
            parts.append(DocumentCopyBuilder.Part(
                piece: piece, continuesPrevious: block.joinsPrevious && lastRowWithPiece == row - 1))
            lastRowWithPiece = row
        }
        return parts
    }

    /// The covered part of ONE row as a copy piece; nil when the selection
    /// covers nothing of it.
    private static func piece(of selection: DocumentSelection, row: Int, block: MarkdownBlock,
                              text: (MarkdownBlock) -> NSAttributedString?,
                              table: (MarkdownBlock) -> TableText?) -> SelectionPiece? {
        switch block.content {
        case .table:
            guard let built = table(block),
                  let covered = selection.range(inRow: row, rowLength: built.string.length) else { return nil }
            return tablePiece(built, covered: covered)
        case .image(_, let alt, _, _):
            return selection.range(inRow: row, rowLength: 1) == nil ? nil : .image(alt: alt)
        case .imageRow(let images):
            // A lone image copies its alt; a row its pictures' alts in
            // order, as GitHub's text of the paragraph reads them: a space
            // between pictures, a line break at a hard break. A row with
            // captions (O28): each picture's alt, then its caption.
            guard selection.range(inRow: row, rowLength: 1) != nil else { return nil }
            return images.contains { $0.caption != nil } ? .text(captionedRowText(images)) : .image(alt: rowAltText(images))
        case .svgImage:
            return selection.range(inRow: row, rowLength: 1) == nil ? nil : .image(alt: "")
        case .mathBlock(let latex):
            return selection.range(inRow: row, rowLength: 1) == nil ? nil : .displayMath(latex: latex)
        case .mermaidDiagram(let source):
            return selection.range(inRow: row, rowLength: 1) == nil ? nil : .mermaid(source: source)
        case .codeBlock, .text, .blockquote, .alert, .heading:
            guard let string = text(block),
                  let covered = selection.range(inRow: row, rowLength: string.length) else { return nil }
            if block.substitutesFormula, case .codeBlock(let latex, _) = block.content,
               covered.location == 0, covered.length == string.length {
                // A formula shown as its source, covered whole (a drag across
                // it, ⌘A): the formula, `$$…$$`, as 1.14.2 copied it. Part of
                // its text copies as that text, like any selection.
                return .displayMath(latex: latex)
            }
            // A script's characters marked for plain text (`ScriptPlainText.cut`).
            let part = ScriptPlainText.cut(string, covered)
            if case .codeBlock = block.content { return .code(part) }
            switch block.content {
            case .blockquote, .alert: return .text(quotedTablesAsText(part))
            default: return .text(part)
            }
        }
    }

    /// A covered part of a quote's or an alert's body with its tables
    /// (v1.18, `.quotedTable`) as a table's covered cells copy: each band
    /// one line, its cells tab-separated — a cell's "\n" with another cell
    /// after it in its band (`.quotedTableCellEnd`) becomes a tab, so the
    /// rows paste as TSV lines, as a table row's cells do (`tablePiece`) —
    /// and without the cells' text blocks and the columns' alignment
    /// (`withoutCellLayout`'s reason: pasted RTF must not turn the words into
    /// one-cell tables or centred paragraphs). A body without a table comes
    /// back as it is, after one scan for the attribute.
    static func quotedTablesAsText(_ text: NSAttributedString) -> NSAttributedString {
        let full = NSRange(location: 0, length: text.length)
        var tables: [NSRange] = []
        text.enumerateAttribute(.quotedTable, in: full, options: .longestEffectiveRangeNotRequired) { value, range, _ in
            if value != nil { tables.append(range) }
        }
        guard !tables.isEmpty else { return text }
        let result = NSMutableAttributedString(attributedString: text)
        var ends: [Int] = []
        result.enumerateAttribute(.quotedTableCellEnd, in: full) { value, range, _ in
            guard value != nil else { return }
            ends.append(contentsOf: range.location..<NSMaxRange(range))
        }
        for index in ends where result.mutableString.character(at: index) == 0x0A {
            // Same length: the ranges stay valid; the tab keeps the cell's attributes.
            result.replaceCharacters(in: NSRange(location: index, length: 1), with: "\t")
        }
        for range in tables {
            result.enumerateAttribute(.paragraphStyle, in: range) { value, styled, _ in
                guard let style = value as? NSParagraphStyle, !style.textBlocks.isEmpty || style.alignment != .natural,
                      let plain = style.mutableCopy() as? NSMutableParagraphStyle else { return }
                plain.textBlocks = []
                plain.alignment = .natural
                result.addAttribute(.paragraphStyle, value: plain, range: styled)
            }
        }
        return result
    }

    /// The piece for the `covered` part of a table's string (TS-D8):
    /// - every cell's text covered (a drag through the table, ⌘A) → `.table`,
    ///   1.12's TSV, read from the string's own cells (`wholeTable`);
    /// - inside ONE cell → that text, as a text row copies (fonts, links), but
    ///   without the cell's `NSTextTableBlock` and the column's alignment —
    ///   pasted RTF must not turn a word into a one-cell table, nor into a
    ///   right-aligned or centred paragraph;
    /// - across cells → `.tableCells`: the covered cells in reading order, a
    ///   partial first / last cell with only its covered part.
    ///
    /// A cell counts as covered when the selection covers any of it, except a
    /// selection that only STARTS on a cell's terminating "\n" (it began after
    /// that cell's text: a press right of the text, or in an empty cell).
    /// That keeps start and end symmetric — the empty cell a drag starts or
    /// ends in is not copied, empty cells it crosses are (as empty fields).
    /// Cells come from `TableTextLayout`, never from re-reading the string.
    static func tablePiece(_ table: TableText, covered: NSRange) -> SelectionPiece? {
        let layout = table.layout
        let end = NSMaxRange(covered)
        guard covered.length > 0, covered.location >= 0, layout.length == table.string.length,
              end <= layout.length, let lastCell = layout.cellRanges.last?.last else { return nil }
        if covered.location == 0 && end >= NSMaxRange(lastCell) { return wholeTable(table) }

        var start = covered.location
        if let cell = layout.cell(containing: start),
           start == NSMaxRange(layout.cellRanges[cell.band][cell.column]) {
            start += 1
        }
        guard start < end, let first = layout.cell(containing: start),
              let last = layout.cell(containing: end - 1) else { return nil }
        func coveredText(_ band: Int, _ column: Int) -> NSRange {
            let cell = layout.cellRanges[band][column]
            let lower = max(cell.location, start)
            let upper = min(NSMaxRange(cell), end)
            return NSRange(location: lower, length: max(0, upper - lower))
        }

        if first.band == last.band && first.column == last.column {
            let range = coveredText(first.band, first.column)
            guard range.length > 0 else { return nil }
            return .text(withoutCellLayout(ScriptPlainText.cut(table.string, range)))
        }
        let text = copiedText(of: table.string)
        var bands: [[String]] = []
        for band in first.band...last.band {
            let lower = band == first.band ? first.column : 0
            let upper = band == last.band ? last.column : layout.columnCount - 1
            bands.append((lower...upper).map { text(coveredText(band, $0)) })
        }
        return .tableCells(bands: bands)
    }

    /// The whole table as 1.12 copied it: header (only when the table shows
    /// one) and rows, each cell's RENDERED text. Read from the table's own
    /// string and layout — the cells `TableTextBuilder` rendered once for the
    /// view, the measurer and search — rather than rendering every cell
    /// again (1.12 did, on the main thread: a second `renderInline` per cell
    /// for ⌘A ⌘C). Bands are already padded to `columnCount`, which is what
    /// 1.12's `tsv` padded to (the parser normalizes every row to it).
    private static func wholeTable(_ table: TableText) -> SelectionPiece {
        let layout = table.layout
        let text = copiedText(of: table.string)
        let bands = layout.cellRanges.map { $0.map(text) }
        guard layout.showsHeader, let header = bands.first else { return .table(headers: nil, rows: bands) }
        return .table(headers: header, rows: Array(bands.dropFirst()))
    }

    /// The text of a range of a table string as it copies: a cell's formula
    /// (v1.15) is its source `$…$` — `DocumentCopyBuilder.replacingAttachments`,
    /// as in a paragraph — not the attachment character it is drawn as; and
    /// without the marks the window holds for its layout only
    /// (`DocumentCopyBuilder.removeLayoutMarks`: a cell led by a source in
    /// Hebrew text, "| $\foo{a}$ שלום |", copied a U+200F into its TSV field
    /// across cells and in the whole table; one cell
    /// copies through the builder and never did). Asked once per copy: a
    /// table without formulas or marks reads plain substrings.
    private static func copiedText(of string: NSAttributedString) -> (NSRange) -> String {
        let plain = string.string as NSString
        let marks = DocumentCopyBuilder.holdsLayoutMarks(string)
        // A cell's scripts are written as plain text writes them (#68 T2).
        let scripts = ScriptPlainText.holdsScripts(string)
        guard string.containsAttachments || marks || scripts else { return { plain.substring(with: $0) } }
        return { range in
            let text = DocumentCopyBuilder.replacingAttachments(in: ScriptPlainText.cut(string, range))
            if marks { DocumentCopyBuilder.removeLayoutMarks(from: text) }
            return ScriptPlainText.written(text) as String
        }
    }

    /// `text` with what belongs to the TABLE removed from its paragraph
    /// styles: the text blocks (the cell) and the alignment (the column's,
    /// from the separator row — back to natural). The rest is kept. A
    /// front-matter list's U+2028 (one item per line) becomes a plain line
    /// break: the copy reads as the cell shows, without a separator most
    /// apps treat as invisible.
    private static func withoutCellLayout(_ text: NSAttributedString) -> NSAttributedString {
        let result = NSMutableAttributedString(attributedString: text)
        result.mutableString.replaceOccurrences(of: FrontMatter.itemLineSeparator, with: "\n", options: [],
                                                range: NSRange(location: 0, length: result.length))
        result.enumerateAttribute(.paragraphStyle, in: NSRange(location: 0, length: result.length)) { value, range, _ in
            guard let style = value as? NSParagraphStyle,
                  !style.textBlocks.isEmpty || style.alignment != .natural,
                  let plain = style.mutableCopy() as? NSMutableParagraphStyle else { return }
            plain.textBlocks = []
            plain.alignment = .natural
            result.addAttribute(.paragraphStyle, value: plain, range: range)
        }
        return result
    }

    // MARK: Source Edit hint (S-D14b / TS-D10)

    /// Source Edit's carry-over: the selection's plain text (`output`, as ⌘C
    /// copies it) plus up to `contextLength` rendered characters before it in
    /// its first row and after it in its last. Nil — and NOTHING built — when
    /// the selection spans more than `maxRows` rows, touches an atomic row (an
    /// image or a diagram cannot match the source literally) or covers more
    /// than `maxLength` UTF-16 units: the checks only measure the rows'
    /// selectable strings, `output` is asked after them.
    ///
    /// A table row takes part like a text row (TS-D10), so the hint's lines
    /// start at the table's `sourceLine`: a word selected in a cell is found
    /// in the table's source line, and a cross-cell selection (TSV, which
    /// never matches literally) still opens the editor at the table. Its
    /// context stops at the CELL's edges — the "\n" between two rendered
    /// cells is a `|` in the source and would end the agreement anyway.
    ///
    /// `lines`: nil = the rows' own lines (`DocumentReadingPosition
    /// .selectionHint` derives them from `rows`). A selection inside ONE band
    /// of a table names that band's source line instead: a whole-cell
    /// selection has no context, and the first literal match in the table's
    /// lines can be another row's cell — `| 10 | a |` above `| 1 | b |`, the
    /// "1" of "10" (`sourceLine(ofBand:in:tableLine:)`; an HTML table's
    /// band: its row's lines, `sourceLines(ofBand:in:block:)`).
    static func sourceEditHint(for selection: DocumentSelection?, blocks: [MarkdownBlock],
                               maxRows: Int, maxLength: Int, contextLength: Int,
                               text: (MarkdownBlock) -> NSAttributedString?,
                               table: (MarkdownBlock) -> TableText?,
                               output: () -> String?)
        -> (text: String, before: String, after: String, rows: ClosedRange<Int>, lines: Range<Int>?)? {
        guard let selection, let span = selection.rowSpan, span.count <= maxRows,
              span.upperBound < blocks.count else { return nil }
        var covered = 0
        var before = ""
        var after = ""
        var lines: Range<Int>?
        for row in span {
            let block = blocks[row]
            let string: NSAttributedString
            var layout: TableTextLayout?
            switch block.content {
            case .codeBlock, .text, .blockquote, .alert, .heading:
                guard let rowText = text(block) else { return nil }
                string = rowText
            case .table:
                guard let built = table(block) else { return nil }
                string = built.string
                layout = built.layout
            case .image, .imageRow, .svgImage, .mathBlock, .mermaidDiagram:
                return nil
            }
            guard let range = selection.range(inRow: row, rowLength: string.length) else { continue }
            covered += range.length
            guard covered <= maxLength else { return nil }
            // The context is the document's text: the window's layout marks
            // left out (`DocumentCopyBuilder.removeLayoutMarks`), as in `output`.
            if row == span.lowerBound {
                let floor = layout.flatMap { cellText(at: range.location, in: $0) }?.location ?? 0
                let start = max(floor, range.location - contextLength)
                before = DocumentCopyBuilder.textWithoutLayoutMarks(
                    string, in: NSRange(location: start, length: max(0, range.location - start)))
            }
            if row == span.upperBound {
                let end = NSMaxRange(range)
                let ceiling = layout.flatMap { cellText(at: end - 1, in: $0) }.map(NSMaxRange) ?? string.length
                let stop = min(ceiling, end + contextLength)
                after = DocumentCopyBuilder.textWithoutLayoutMarks(
                    string, in: NSRange(location: end, length: max(0, stop - end)))
            }
            // A front-matter table's bands are not one source line each
            // (lists span several), so it keeps the rows' own lines. An
            // HTML table's band is its row's lines (`bodySourceLines`).
            if span.count == 1, let layout, case .table(_, _, _, let style) = block.content, style.hasGridCells,
               let first = layout.cell(containing: range.location)?.band,
               let last = layout.cell(containing: NSMaxRange(range) - 1)?.band, first == last {
                if block.bodySourceLines != nil {
                    lines = sourceLines(ofBand: first, in: layout, block: block)
                } else if style == .grid {
                    let line = sourceLine(ofBand: first, in: layout, tableLine: block.sourceLine)
                    lines = line..<(line + 1)
                }
            }
        }
        guard covered > 0, let plain = output() else { return nil }
        return (plain, before, after, span, lines)
    }

    /// The 0-based source line of `band`, from the table's `sourceLine` (its
    /// header line). `MarkdownBlockParser` reads a table as the header line,
    /// the separator line, then one line per row — and keeps the header line
    /// even when it is blank (`| | |`, a headerless table: no header band, so
    /// band 0 is the first row, two lines down).
    static func sourceLine(ofBand band: Int, in layout: TableTextLayout, tableLine: Int) -> Int {
        guard layout.showsHeader else { return tableLine + 2 + band }
        return band == 0 ? tableLine : tableLine + 1 + band
    }

    /// The source lines of `band` of an HTML table (#68): its row's
    /// `bodySourceLines` entry up to the next one — for the last row the
    /// line after its `</table>` (the parser's last entry), never the next
    /// block's line: a definition, a comment or nothing may stand between.
    /// Its rows are no line each, as a Markdown table's are: a cell may
    /// stand on a line of its own below its `<tr>`, and a table may start
    /// below its `<table>` line. A header row whose every cell is empty
    /// draws no band (`TableTextLayout.showsHeader`): its entry is passed
    /// over. Nil when the block's lines do not cover the band.
    static func sourceLines(ofBand band: Int, in layout: TableTextLayout, block: MarkdownBlock) -> Range<Int>? {
        guard let starts = block.bodySourceLines, case .table(let headers, _, _, _) = block.content else { return nil }
        let index = !headers.isEmpty && !layout.showsHeader ? band + 1 : band
        guard index + 1 < starts.count else { return nil }
        let start = starts[index]
        return start..<max(starts[index + 1], start + 1)
    }

    /// The text range (without its "\n") of the cell holding `index`.
    private static func cellText(at index: Int, in layout: TableTextLayout) -> NSRange? {
        layout.cell(containing: index).map { layout.cellRanges[$0.band][$0.column] }
    }
}

// MARK: - Points in a text view (S-D6 / TS-D6 / TS-D7)

extension SelectionRows {
    /// The selection offset for `local` (the row's text-view coordinates,
    /// flipped) — `SelectionController.hit` for a row with a registered view.
    /// `characterIndex` is the view's hit-test hook
    /// (`SelfSizingTextView.selectionCharacterIndex`).
    ///
    /// A text row: above its view = the row's start, below = its end (the
    /// gap and the chrome around the text belong to the row's edges), beside
    /// it = the line's start or end. A TABLE (`isTable`) clamps the point into
    /// the view and asks the hook in every direction, which snaps it to the
    /// nearest band and cell (TS-D6): a drag along the header that slips a
    /// few points above the table must stay in the header cells, not jump to
    /// the start of the table; below the last band likewise.
    static func hitOffset(at local: NSPoint, viewSize: NSSize, length: Int, isTable: Bool,
                          characterIndex: (NSPoint) -> Int) -> Int {
        if !isTable {
            if local.y < 0 { return 0 }
            if local.y > viewSize.height { return length }
        }
        let clamped = NSPoint(x: min(max(local.x, 0), viewSize.width),
                              y: min(max(local.y, 0), viewSize.height))
        return min(max(0, characterIndex(clamped)), length)
    }
}

extension SelectionRows {
    /// The character a double- or triple-click in the space between two
    /// blocks is about. Such a click lands where a single click there does —
    /// the start of the row below (`offset` 0) or the end of the row above —
    /// and is about the word at that end: the first character, or the last
    /// one that is not a line break (a table's string ends in one). Nil for
    /// an empty string.
    static func multiClickIndex(atRowBoundary offset: Int, in string: NSString) -> Int? {
        guard string.length > 0 else { return nil }
        guard offset > 0 else { return 0 }
        var index = min(offset, string.length) - 1
        func isLineBreak(_ index: Int) -> Bool {
            let unit = string.character(at: index)
            return unit == 0x0A || unit == 0x0D || unit == 0x2028 || unit == 0x2029
        }
        while index > 0, isLineBreak(index) { index -= 1 }
        return index
    }
}

extension NSTextView {
    /// The character whose glyph is under `local` (view coordinates), or nil
    /// past the end. With `requireInside`, only when the point is ON the
    /// glyph — a click in the empty space after a link must not open it.
    func selectionGlyphCharacterIndex(at local: NSPoint, requireInside: Bool) -> Int? {
        guard let layoutManager, let textContainer, let storage = textStorage,
              storage.length > 0 else { return nil }
        let origin = textContainerOrigin
        let point = NSPoint(x: local.x - origin.x, y: local.y - origin.y)
        var fraction: CGFloat = 0
        let glyph = layoutManager.glyphIndex(for: point, in: textContainer,
                                             fractionOfDistanceThroughGlyph: &fraction)
        guard glyph < layoutManager.numberOfGlyphs else { return nil }
        if requireInside {
            let box = layoutManager.boundingRect(forGlyphRange: NSRange(location: glyph, length: 1),
                                                 in: textContainer)
            guard box.contains(point) else { return nil }
        }
        let index = layoutManager.characterIndexForGlyph(at: glyph)
        return index < storage.length ? index : nil
    }

    /// The character a double- or triple-click at `local` is about (TS-D7) —
    /// what `selectionRange(forProposedRange:granularity:)` expands to a word
    /// or a paragraph (in a table: the cell).
    ///
    /// A text row (`inTableCell == false`) gets exactly what it got before
    /// v1.13: the glyph TextKit finds nearest to the point — on a multi-unit
    /// glyph (emoji, ZWJ sequence, ligature) on either half, and above/below
    /// the text the word under the pointer's x.
    ///
    /// In a table cell, TextKit's "nearest glyph" can be in a NEIGHBOURING
    /// cell (a press in a cell's padding, or under a short cell in a tall
    /// band). `insertion` is the row's own hit-test answer for the same press
    /// (the TS-D6 hook, `SelfSizingTextView.selectionCharacterIndex`, confined
    /// to the cell under the point): the glyph is used when the insertion
    /// point is on one of its edges — compared against the glyph's whole
    /// composed character sequence, so the right half of an emoji still
    /// agrees — and otherwise the hook wins. A press in the empty part of a
    /// cell (right of a short text — most of a wide cell) lands on the cell's
    /// terminating "\n", which a word selection would select alone, so it is
    /// moved back onto the cell's last character: the double-click is about
    /// the cell's last word. An empty cell has nothing else: its "\n" stays
    /// (the triple-click still selects the cell).
    func multiClickCharacterIndex(at local: NSPoint, insertion: Int, inTableCell: Bool) -> Int? {
        let glyph = selectionGlyphCharacterIndex(at: local, requireInside: false)
        guard inTableCell else { return glyph }
        guard let storage = textStorage, storage.length > 0 else { return nil }
        let string = storage.string as NSString
        var index: Int
        if let glyph, glyph < string.length,
           case let composed = string.rangeOfComposedCharacterSequence(at: glyph),
           insertion >= composed.location, insertion <= NSMaxRange(composed) {
            index = glyph
        } else {
            index = min(max(insertion, 0), string.length - 1)
        }
        func isLineBreak(_ index: Int) -> Bool {
            let unit = string.character(at: index)
            return unit == 0x0A || unit == 0x0D || unit == 0x2028 || unit == 0x2029
        }
        if index > 0, isLineBreak(index), !isLineBreak(index - 1) { index -= 1 }
        return index
    }
}
