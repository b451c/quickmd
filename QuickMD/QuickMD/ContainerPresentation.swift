import Foundation
import CoreGraphics

// MARK: - `<details>` on screen (v1.17, PR #66)
//
// The parse keeps every block of a document, inside a container or not
// (`MarkdownBlock.container`, `HTMLContainer`): search, copy, the table of
// contents and print see a closed `<details>`'s content. Only the document
// LIST shows less, and what it shows is decided here, on the view side
// (`ContainerPresentation`). A document without containers is never
// handed one.
//
// Compiled into the app and the test target (no view code).

// MARK: - Presentation

/// What the document list shows of a parse: every block except those
/// inside a closed container, with the height table cut to match.
///
/// Hiding rows changes no height, only the space above the first row after a
/// hidden run, which is derived again from the rhythm
/// (`BlockLayout.Spacing.above`) as if the rows had been parsed next to each
/// other.
///
/// Built in two passes over the blocks, O(blocks + containers) whatever the
/// nesting depth: which bodies are hidden is decided on the summary rows
/// alone — a container's summary row comes before every block of its body,
/// and an outer container's before its inner ones' (ids ascend with document
/// order), so a parent is decided before its children — and each block then
/// asks only its innermost container (`MarkdownBlock.container`).
struct ContainerPresentation {
    let blocks: [MarkdownBlock]
    let table: BlockHeightTable
    /// The parse's row of each shown row, ascending; nil when every row is
    /// shown.
    private let documentRows: [Int]?

    /// The parse's row of shown row `row` (-1 outside the presentation).
    func documentRow(_ row: Int) -> Int {
        guard let documentRows else { return row }
        return row >= 0 && row < documentRows.count ? documentRows[row] : -1
    }

    /// The shown row of the parse's row `documentRow`; nil when that row is
    /// hidden (or outside the parse).
    func shownRow(ofDocumentRow documentRow: Int) -> Int? {
        guard let documentRows else { return documentRow >= 0 && documentRow < blocks.count ? documentRow : nil }
        var low = 0
        var high = documentRows.count
        while low < high {
            let middle = (low + high) / 2
            if documentRows[middle] < documentRow { low = middle + 1 } else { high = middle }
        }
        return low < documentRows.count && documentRows[low] == documentRow ? low : nil
    }

    /// The same rows with the block height of the parse's row `documentRow`
    /// replaced (a height report, `BlockHeightTable.replacingHeight`):
    /// nothing to rebuild.
    func replacingHeight(_ height: CGFloat, atDocumentRow documentRow: Int) -> ContainerPresentation {
        guard table.count == blocks.count, let row = shownRow(ofDocumentRow: documentRow) else { return self }
        return ContainerPresentation(blocks: blocks, table: table.replacingHeight(height, at: row),
                                     documentRows: documentRows)
    }

    private init(blocks: [MarkdownBlock], table: BlockHeightTable, documentRows: [Int]?) {
        self.blocks = blocks
        self.table = table
        self.documentRows = documentRows
    }

    /// `blocks` with the rows of every closed container left out. `table`
    /// must be `blocks`' own (same count), `rhythm` its spacing input
    /// (`MeasuredBlocks.rhythm`, may be empty: the measured spacing is then
    /// kept), `fontScale` the scale it was measured at.
    init(blocks: [MarkdownBlock], table: BlockHeightTable, rhythm: [BlockLayout.Spacing.Row],
         fontScale: CGFloat, isOpen: (HTMLContainer) -> Bool) {
        // Pass 1, the summary rows: whose BODY is hidden, by container id —
        // closed, or itself inside a hidden body.
        var bodyHidden: [Bool] = []
        var anyHidden = false
        for index in blocks.indices {
            guard let container = blocks[index].opensContainer, container.id >= 0 else { continue }
            let hidden = Self.isHidden(blocks[index], bodyHidden: bodyHidden) || !isOpen(container)
            if container.id >= bodyHidden.count {
                bodyHidden.append(contentsOf: repeatElement(false, count: container.id + 1 - bodyHidden.count))
            }
            bodyHidden[container.id] = hidden
            anyHidden = anyHidden || hidden
        }
        guard anyHidden else {
            self.init(blocks: blocks, table: table, documentRows: nil)
            return
        }
        // Pass 2, every row: shown unless its innermost container's body is
        // hidden.
        let measured = table.count == blocks.count
        let canRespace = measured && rhythm.count == blocks.count
        var shown: [MarkdownBlock] = []
        var rows: [Int] = []
        var heights: [CGFloat] = []
        var kinds: [RowKind] = []
        var spacing: [CGFloat] = []
        for row in blocks.indices where !Self.isHidden(blocks[row], bodyHidden: bodyHidden) {
            if measured {
                heights.append(table.heights[row])
                kinds.append(table.kinds[row])
                // Right after the previous shown row: its measured spacing
                // holds. After a hidden run, the rhythm decides again.
                let previous = rows.last
                if canRespace, previous != row - 1 {
                    spacing.append(BlockLayout.Spacing.above(rhythm[row], after: previous.map { rhythm[$0] },
                                                             fontScale: fontScale))
                } else {
                    spacing.append(previous == nil ? 0 : table.spacing(row))
                }
            }
            shown.append(blocks[row])
            rows.append(row)
        }
        self.init(blocks: shown,
                  table: measured
                      ? BlockHeightTable(heights: heights, kinds: kinds, contentWidth: table.contentWidth,
                                         spacingAbove: spacing)
                      // Not measured yet: an equally unmeasured table (the list
                      // waits for a table of the blocks' count).
                      : table,
                  documentRows: rows)
    }

    /// Whether `block` lies in a hidden body: its innermost container's.
    private static func isHidden(_ block: MarkdownBlock, bodyHidden: [Bool]) -> Bool {
        guard let id = block.container, id >= 0, id < bodyHidden.count else { return false }
        return bodyHidden[id]
    }
}
