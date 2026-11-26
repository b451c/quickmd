import Foundation
import CoreGraphics

// MARK: - `<details>` on screen (v1.17, PR #66)
//
// The parse keeps every block of a document, inside a container or not
// (`MarkdownBlock.container`, `HTMLContainer`): search, copy, the table of
// contents and print see a closed `<details>`'s content. Only the document
// LIST shows less, and what it shows is decided here, on the view side:
//
//  * `RowPresentation` — the rows of one parse the list shows, given ONE set
//    of hidden rows, with the height table cut to match. It knows nothing
//    about what hid them: today the only source of hidden rows is closed
//    containers (`DocumentContainers.hiddenRows`); another (heading folding)
//    joins by adding its rows to the same set, and nothing downstream —
//    the list, its update rule, the anchor and selection carry — changes.
//  * `DocumentContainers` — one window's `<details>` state: the reader's
//    choices (by `HTMLContainer.key`, so they survive edits elsewhere in the
//    file) and the presentation built from them, rebuilt only when an input
//    changes (a parse, a measurement, a toggle) and never per body
//    evaluation.
//  * `BlockListUpdate` — what `VirtualBlockList` does with a new (blocks,
//    table) pair: install, redraw, or nothing. A toggle reinstalls only when
//    it changed WHICH rows are shown; rows are then matched by block id
//    (scroll anchor, selection), never by index.
//
// A document without containers does no work in any of them: no
// presentation, no toggle state, and the list compares nothing.
//
// Compiled into the app and the test target (no view code).

// MARK: - Presentation

/// What the document list shows of a parse: every block except the rows of
/// `hidden`, with the height table cut to match. What the list is handed —
/// blocks, table, the row mapping — and nothing about WHY a row is hidden.
///
/// Hiding rows changes no height, only the space above the first row after a
/// hidden run, which is derived again from the rhythm
/// (`BlockLayout.Spacing.above`) as if the rows had been parsed next to each
/// other.
///
/// One pass over the rows, walking `hidden`'s ranges alongside:
/// O(blocks + hidden ranges).
struct RowPresentation {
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
    func replacingHeight(_ height: CGFloat, atDocumentRow documentRow: Int) -> RowPresentation {
        guard table.count == blocks.count, let row = shownRow(ofDocumentRow: documentRow) else { return self }
        return RowPresentation(blocks: blocks, table: table.replacingHeight(height, at: row),
                               documentRows: documentRows)
    }

    private init(blocks: [MarkdownBlock], table: BlockHeightTable, documentRows: [Int]?) {
        self.blocks = blocks
        self.table = table
        self.documentRows = documentRows
    }

    /// `blocks` without the rows in `hidden` (the parse's row indices — the
    /// union of every source of hidden rows). `table` must be `blocks`' own
    /// (same count), `rhythm` its spacing input (`MeasuredBlocks.rhythm`, may
    /// be empty: the measured spacing is then kept), `fontScale` the scale it
    /// was measured at.
    init(blocks: [MarkdownBlock], table: BlockHeightTable, rhythm: [BlockLayout.Spacing.Row],
         fontScale: CGFloat, hidden: IndexSet) {
        guard !hidden.isEmpty else {
            self.init(blocks: blocks, table: table, documentRows: nil)
            return
        }
        let measured = table.count == blocks.count
        let canRespace = measured && rhythm.count == blocks.count
        var shown: [MarkdownBlock] = []
        var rows: [Int] = []
        var heights: [CGFloat] = []
        var kinds: [RowKind] = []
        var spacing: [CGFloat] = []
        var ranges = hidden.rangeView.makeIterator()
        var nextHidden = ranges.next()
        for row in blocks.indices {
            while let range = nextHidden, range.upperBound <= row { nextHidden = ranges.next() }
            if let range = nextHidden, range.contains(row) { continue }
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
}

// MARK: - One window's state

/// The reader's `<details>` state in one window and what it makes the list
/// show. `MarkdownView` holds one (`@State`) and hands the list
/// `presentation` (nil: the parse itself) and `version`.
///
/// The presentation is built when an input changes — `install` (a parse
/// landed, or a measurement at a new width), `toggle`, `reveal` — and read
/// for free otherwise: the view's body runs on every search keystroke,
/// height report and toast. A height report patches it in place
/// (`replaceHeight`). For a document without containers `install` keeps
/// nothing and every other call returns at once.
struct DocumentContainers {
    /// What the presentation is built from: the parse's blocks and their
    /// measurement.
    private struct Source {
        let blocks: [MarkdownBlock]
        var table: BlockHeightTable
        let rhythm: [BlockLayout.Spacing.Row]
        let fontScale: CGFloat
    }

    /// The installed parse's containers, in id order. Empty for a document
    /// without any.
    private(set) var containers: [HTMLContainer] = []
    /// The parse's row of each container's summary, by container id.
    private var summaryRows: [Int] = []
    /// The parse's row of every block, by block id — only for a document
    /// with containers (`documentRow(ofReportedBlock:listRow:)`).
    private var rowById: [String: Int] = [:]
    /// The reader's choices, by `HTMLContainer.key`: open (true) or closed.
    /// A container the reader never toggled follows its tag. Only keys of
    /// the installed parse are kept, so this never outgrows the document
    /// (`carriedChoices`).
    private var chosen: [String: Bool] = [:]
    private var source: Source?
    /// The parse the containers were read from.
    private var contentVersion: Int?
    /// What the list shows; nil for a document without containers (the
    /// list is handed the parse itself).
    private(set) var presentation: RowPresentation?
    /// Bumped by every toggle and reveal: the list redraws its rows even
    /// when nothing was shown or hidden (an empty `<details>`'s control
    /// still turns), and reinstalls when the shown rows changed
    /// (`VirtualBlockList.rowStateVersion`, `BlockListUpdate`).
    private(set) var version = 0
    #if DEBUG
    /// Presentations built (test seam): once per change, never per read.
    private(set) var presentationBuilds = 0
    #endif

    var hasContainers: Bool { !containers.isEmpty }

    /// Whether the reader sees `container`'s blocks.
    func isOpen(_ container: HTMLContainer) -> Bool {
        chosen[container.key] ?? container.kind.isOpenByDefault
    }

    /// The container `id` of the installed parse.
    func container(_ id: Int) -> HTMLContainer? {
        if id >= 0, id < containers.count, containers[id].id == id { return containers[id] }
        return containers.first { $0.id == id }
    }

    /// The parse's row of `container`'s summary.
    func summaryRow(of container: HTMLContainer) -> Int? {
        guard container.id >= 0, container.id < summaryRows.count,
              self.container(container.id) === container else { return nil }
        return summaryRows[container.id]
    }

    /// The parse's row of a block the list reported a height for, which the
    /// list named by its own row `listRow`. By block id, never through the
    /// current presentation: a report measured before a toggle can arrive
    /// after it, and its row then names another block (the report was
    /// dropped, the row showed its estimate for a frame). -1 when the block
    /// is not in this parse; `listRow` itself for a document without
    /// containers (the list shows the parse's rows).
    func documentRow(ofReportedBlock id: String, listRow: Int) -> Int {
        guard !containers.isEmpty else { return listRow }
        return rowById[id] ?? -1
    }

    /// A parse landed (new `contentVersion`), or the same parse was measured
    /// again (same version, new table). Reads the containers once per
    /// parse and carries the reader's choices over to it (`carriedChoices`).
    /// `table` / `rhythm` are `blocks`' measurement (may be unmeasured),
    /// `fontScale` the parse's.
    mutating func install(blocks: [MarkdownBlock], contentVersion: Int, table: BlockHeightTable,
                          rhythm: [BlockLayout.Spacing.Row], fontScale: CGFloat) {
        if contentVersion != self.contentVersion {
            self.contentVersion = contentVersion
            let previous = containers
            containers = []
            summaryRows = []
            for row in blocks.indices {
                guard let container = blocks[row].opensContainer else { continue }
                containers.append(container)
                summaryRows.append(row)
            }
            rowById = [:]
            if !containers.isEmpty {
                rowById.reserveCapacity(blocks.count)
                for row in blocks.indices { rowById[blocks[row].id] = row }
            }
            if !chosen.isEmpty { chosen = Self.carriedChoices(chosen, from: previous, to: containers) }
        }
        guard !containers.isEmpty else {
            source = nil
            presentation = nil
            return
        }
        source = Source(blocks: blocks, table: table, rhythm: rhythm, fontScale: fontScale)
        rebuild()
    }

    /// The reader opened or closed container `id` (its control, its
    /// caption's link).
    mutating func toggle(_ id: Int) {
        guard let container = container(id) else { return }
        chosen[container.key] = !isOpen(container)
        version += 1
        rebuild()
    }

    /// Opens every closed container around the block `blockId` — a search
    /// match, a heading, a link target inside a closed `<details>` — walking
    /// up from its innermost one (`HTMLContainer.parent`). True when any
    /// opened.
    @discardableResult
    mutating func reveal(blockId: String) -> Bool {
        guard !containers.isEmpty, let source,
              let block = source.blocks.first(where: { $0.id == blockId }) else { return false }
        var changed = false
        var next = block.container
        while let id = next, let container = container(id) {
            if !isOpen(container) {
                chosen[container.key] = true
                changed = true
            }
            // A parent's id is lower: the walk ends.
            next = container.parent.flatMap { $0 < id ? $0 : nil }
        }
        guard changed else { return false }
        version += 1
        rebuild()
        return true
    }

    /// A `.reported` row of the parse's row `row` told its real height:
    /// the presentation follows without being rebuilt.
    mutating func replaceHeight(_ height: CGFloat, atDocumentRow row: Int) {
        guard var source, row >= 0, row < source.table.count else { return }
        source.table = source.table.replacingHeight(height, at: row)
        self.source = source
        presentation = presentation?.replacingHeight(height, atDocumentRow: row)
    }

    /// The presentation of `source` for the current choices. The ONE place
    /// the hidden rows are gathered: another source of hidden rows (heading
    /// folding) is added to `hidden` here, before the presentation is built.
    private mutating func rebuild() {
        guard let source else {
            presentation = nil
            return
        }
        let chosen = self.chosen
        let hidden = Self.hiddenRows(of: source.blocks, isOpen: { chosen[$0.key] ?? $0.kind.isOpenByDefault })
        presentation = RowPresentation(blocks: source.blocks, table: source.table, rhythm: source.rhythm,
                                       fontScale: source.fontScale, hidden: hidden)
        #if DEBUG
        presentationBuilds += 1
        #endif
    }

    /// The rows of `blocks` inside a closed container (`isOpen` false), as
    /// ranges of the parse's rows — the containers' share of the list's
    /// hidden rows.
    ///
    /// Two passes, O(blocks + containers) whatever the nesting depth: which
    /// BODIES are hidden is decided on the summary rows alone — a container's
    /// summary row comes before every block of its body, and an outer
    /// container's before its inner ones' (ids ascend with document order),
    /// so a parent is decided before its children; then each row asks only
    /// its innermost container (`MarkdownBlock.container`), and consecutive
    /// hidden rows become one range.
    static func hiddenRows(of blocks: [MarkdownBlock], isOpen: (HTMLContainer) -> Bool) -> IndexSet {
        // Whose body is hidden, by container id: closed, or itself inside a
        // hidden body.
        var bodyHidden: [Bool] = []
        var anyHidden = false
        for index in blocks.indices {
            guard let container = blocks[index].opensContainer, container.id >= 0 else { continue }
            let hidden = isInHiddenBody(blocks[index], bodyHidden: bodyHidden) || !isOpen(container)
            if container.id >= bodyHidden.count {
                bodyHidden.append(contentsOf: repeatElement(false, count: container.id + 1 - bodyHidden.count))
            }
            bodyHidden[container.id] = hidden
            anyHidden = anyHidden || hidden
        }
        guard anyHidden else { return IndexSet() }
        var rows = IndexSet()
        var runStart: Int?
        for row in blocks.indices {
            if isInHiddenBody(blocks[row], bodyHidden: bodyHidden) {
                if runStart == nil { runStart = row }
            } else if let start = runStart {
                rows.insert(integersIn: start..<row)
                runStart = nil
            }
        }
        if let start = runStart { rows.insert(integersIn: start..<blocks.count) }
        return rows
    }

    /// Whether `block` lies in a hidden body: its innermost container's.
    private static func isInHiddenBody(_ block: MarkdownBlock, bodyHidden: [Bool]) -> Bool {
        guard let id = block.container, id >= 0, id < bodyHidden.count else { return false }
        return bodyHidden[id]
    }

    /// The reader's choices (`chosen`, by key) carried from the `previous`
    /// parse's containers to the `current` one's.
    ///
    /// - A key both parses have keeps its choice: a container added or
    ///   removed elsewhere renumbers the others but not their keys.
    /// - A caption edited in place changes its key at every keystroke. When
    ///   the parse kept the SHAPE — as many containers as before — a
    ///   container whose key the previous parse did not have takes over the
    ///   choice of the previous container at its POSITION (same id) if that
    ///   one's key has vanished and it was the same kind (tag and `open`)
    ///   under the same parent — so typing "Install" into "Install steps"
    ///   side by side does not snap the section shut. A parse that also
    ///   added or removed a section (an external save after several edits)
    ///   carries nothing by position: the position names another section
    ///   then.
    /// - Every other choice is dropped (the section follows its `open`
    ///   attribute): the state never outgrows the document.
    ///
    /// Linear in the containers. The limits, accepted: equal captions are
    /// told apart only by their ordinal, so with three "Answer" sections,
    /// the third open, and a fourth inserted above the first, the key of
    /// the old third now names the old second, which opens instead; and
    /// renaming the FIRST of two equally captioned sections moves its
    /// choice to the second (whose key becomes the first's).
    static func carriedChoices(_ chosen: [String: Bool], from previous: [HTMLContainer],
                               to current: [HTMLContainer]) -> [String: Bool] {
        guard !chosen.isEmpty else { return [:] }
        let sameShape = previous.count == current.count
        let currentKeys = sameShape ? Set(current.map(\.key)) : []
        var previousById: [Int: HTMLContainer] = [:]
        if sameShape {
            previousById.reserveCapacity(previous.count)
            for container in previous { previousById[container.id] = container }
        }
        let previousKeys = Set(previousById.values.map(\.key))
        var carried: [String: Bool] = [:]
        for container in current {
            if let choice = chosen[container.key] {
                carried[container.key] = choice
            } else if sameShape, !previousKeys.contains(container.key),
                      let before = previousById[container.id], !currentKeys.contains(before.key),
                      before.kind == container.kind, before.parent == container.parent,
                      let choice = chosen[before.key] {
                carried[container.key] = choice
            }
        }
        return carried
    }

    /// What the control's accessibility label says for a caption: the text
    /// the caption's view shows (`shown`, the measured string), formulas
    /// left out — a reader hears the caption's text, never the `$…$`
    /// source the rendered string still carries; nil before the row is
    /// measured: the rendered caption without its formula runs. Whitespace
    /// runs are one space; `fallback` (the kind's default caption) for a
    /// caption with no text.
    static func spokenCaption(shown: NSAttributedString?, rendered: AttributedString, fallback: String) -> String {
        var text = ""
        if let shown {
            text = shown.string.replacingOccurrences(of: "\u{FFFC}", with: " ")
        } else {
            for run in rendered.runs where run[InlineFormulaAttribute.self] == nil {
                text += String(rendered[run.range].characters)
            }
        }
        let spoken = text.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
        return spoken.isEmpty ? fallback : spoken
    }
}

// MARK: - How a presentation reaches the list

/// What `VirtualBlockList.updateNSView` does with a (blocks, table) pair of
/// matching count — the one rule, decided from cheap comparisons first.
enum BlockListUpdate: Equatable {
    /// How the rows of an install relate to the installed ones.
    enum Rows: Equatable {
        /// Another parse (or the first): new strings, and block ids that are
        /// only positional. The selection is cleared; the scroll anchor is
        /// found again by content (`anchorSignature`) or source line.
        case newContent
        /// The same rows of the same parse, at another width: row indices,
        /// selection offsets and the anchor's row all hold.
        case sameRows
        /// The same parse, other rows — a `<details>` was toggled. Ids are
        /// stable within one parse, so the anchor and the selection are
        /// carried by block id (`carriedAnchor`,
        /// `DocumentSelection.carried`).
        case otherRows
    }

    case install(Rows)
    /// Same rows, new drawing (search, focus, a toggle that showed or hid
    /// nothing): the materialized cells get fresh root views.
    case refresh
    case none

    /// - Parameters:
    ///   - contentChanged: another `contentVersion` than the installed one.
    ///   - widthChanged: the table was measured at another width.
    ///   - countChanged: another number of rows.
    ///   - rowStateChanged: `rowStateVersion` moved (a toggle or a reveal).
    ///   - drawingChanged: search term or focus moved.
    ///   - sameRowIds: whether the rows are the installed ones, id for id —
    ///     asked only when a toggle could have changed them with the count
    ///     unchanged (two toggles in one update), so a document without
    ///     containers never compares a row.
    static func decide(contentChanged: Bool, widthChanged: Bool, countChanged: Bool,
                       rowStateChanged: Bool, drawingChanged: Bool,
                       sameRowIds: () -> Bool) -> BlockListUpdate {
        if contentChanged { return .install(.newContent) }
        if countChanged || (rowStateChanged && !sameRowIds()) { return .install(.otherRows) }
        if widthChanged { return .install(.sameRows) }
        if drawingChanged || rowStateChanged { return .refresh }
        return .none
    }

    /// Where an `.otherRows` install keeps the reader whose top row was
    /// `row` of the previous rows (`previousId`): on the same block when it
    /// is still shown (`isSameBlock`, keep the offset into it) — whatever
    /// was toggled above or below, the reading position holds — and else on
    /// the nearest earlier block still shown, which is the summary row of
    /// the container that now hides it (every block between that summary
    /// and this one is in the same hidden body). Nil when neither exists.
    static func carriedAnchor(fromRow row: Int, previousId: (Int) -> String?,
                              newRow: (String) -> Int?) -> (row: Int, isSameBlock: Bool)? {
        guard let id = previousId(row) else { return nil }
        if let shown = newRow(id) { return (shown, true) }
        var earlier = row - 1
        while earlier >= 0 {
            if let id = previousId(earlier), let shown = newRow(id) { return (shown, false) }
            earlier -= 1
        }
        return nil
    }

    /// How `restoredAnchor` found the reader's row again.
    enum AnchorMatch: Equatable {
        /// The same row index: the rows did not change shape.
        case index
        /// A toggle: the same block.
        case blockId
        /// A toggle hid the block: the summary that hides it, at its top.
        case hidingSummary
        /// Another parse, another shape: `byContent` (signature, then
        /// source line).
        case content
    }

    /// Where an install puts the reader captured at `row` of the previous
    /// rows, `offset` below its block's top — the decision
    /// `VirtualBlockList.Coordinator.restore` applies.
    ///
    /// `.otherRows` (a toggle, same parse) follows the BLOCK
    /// (`carriedAnchor`), never the index: a pair of toggles can keep the
    /// count with other rows. Otherwise, as before toggles existed: the same
    /// index while the shape holds, else `byContent()` (the nearest content
    /// signature, then the source line).
    static func restoredAnchor(row: Int, offset: CGFloat, rows: Rows, previousCount: Int, newCount: Int,
                               previousId: (Int) -> String?, newRow: (String) -> Int?,
                               byContent: () -> Int) -> (row: Int, offset: CGFloat, match: AnchorMatch) {
        if rows == .otherRows,
           let carried = carriedAnchor(fromRow: row, previousId: previousId, newRow: newRow) {
            return carried.isSameBlock ? (carried.row, offset, .blockId) : (carried.row, 0, .hidingSummary)
        }
        if previousCount != newCount || row >= newCount { return (byContent(), offset, .content) }
        return (row, offset, .index)
    }
}
