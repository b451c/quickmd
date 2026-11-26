import Foundation

// MARK: - Folded sections (v1.17)
//
// A chevron beside a heading folds its section: the rows after the heading
// up to the next heading of the same or a higher level. Folding is VIEW
// state of one window, like a `<details>` the reader opened:
//
//  * the parse keeps every block — search counts in a folded section, and
//    print, PDF, Copy Markdown and section copy read the text, always whole;
//  * the list is handed fewer rows: a folded section is a second SOURCE of
//    hidden rows, unioned with the closed containers' into the ONE set
//    `RowPresentation` cuts (`DocumentContainers.rebuild`) — never a second
//    filter, never zero-height rows (a row is at least 1 pt, and would stay
//    in select-all, the scroll anchor and accessibility).
//
// Compiled into the app and the test target (no view code).

/// The folded sections of one window and the rows they hide.
///
/// Sections come from the parser's headings alone (`MarkdownBlock.sectionLevel`,
/// constraint "Section copy boundaries"): never a heading found again in
/// the text. A fold is remembered by the heading's GitHub id
/// (`HeadingAnchors`, repeats `-1`, `-2`), not by its position: the block
/// ids are positional, so a paragraph typed above (side by side) or a
/// reload with lines added would move a positional fold to another heading.
/// Editing a title changes its id and unfolds it — the safe failure.
///
/// Everything per parse is linear in the blocks and done once
/// (`install`); the ids, which need the inline pass of every title, are
/// made only while something is folded. A reader who never folds pays one
/// scan of the blocks per parse.
struct HeadingFolds {
    /// A heading that can fold, and the rows its section spans.
    struct Section: Equatable {
        /// The heading's row in the parse.
        let row: Int
        /// The first row after the section: the next heading at the same or
        /// a higher level, the footnote list, or the end of the document.
        let end: Int
        let blockId: String

        /// Rows the fold hides — never the heading itself.
        var body: Range<Int> { (row + 1)..<max(row + 1, end) }
    }

    /// The sections of the installed parse, in document order.
    private(set) var sections: [Section] = []
    /// `sections`' index by the heading's block id (the view asks per row).
    private var sectionByBlockId: [String: Int] = [:]
    /// The GitHub id of each section's heading, by section index; made when
    /// first needed for this parse (`ensureKeys`).
    private var keys: [String]?
    /// The reader's folds, by GitHub id. Only ids of the installed parse
    /// whose section hides something are kept: the state never outgrows the
    /// document, and a section that became empty does not fold the content
    /// typed into it later.
    private(set) var folded: Set<String> = []
    /// `folded` as section indices of the installed parse.
    private var foldedSections: Set<Int> = []
    private var contentVersion: Int?
    #if DEBUG
    /// Times the GitHub ids were made (test seam): never for a reader who
    /// does not fold, at most once per parse otherwise.
    private(set) var keyBuilds = 0
    #endif

    var hasFolds: Bool { !foldedSections.isEmpty }
    var hasSections: Bool { !sections.isEmpty }

    /// The GitHub id of every heading in `blocks`, by block id: the ids an
    /// in-document link uses (`HeadingAnchors.headings` + `ids`, the same
    /// calls `MarkdownView.followAnchor` makes). Only characters decide an
    /// id, never colours or sizes, so any theme and zoom give the same ones.
    static func anchorIds(of blocks: [MarkdownBlock]) -> [String: String] {
        let renderer = MarkdownRenderer(theme: MarkdownTheme.cached(for: .light), fontScale: 1)
        let headings = HeadingAnchors.headings(of: blocks, renderer: renderer)
        let ids = HeadingAnchors.ids(for: headings.map(\.text))
        var byBlock: [String: String] = [:]
        byBlock.reserveCapacity(headings.count)
        for (heading, id) in zip(headings, ids) { byBlock[heading.id] = id }
        return byBlock
    }

    /// Every section of `blocks`: one pass with a stack of the headings
    /// still open — a heading closes the open ones at its level or deeper,
    /// the footnote list closes all of them (it is the document's, never a
    /// section's). Nothing before the first heading is in a section.
    /// O(blocks), whatever the nesting.
    static func sections(of blocks: [MarkdownBlock]) -> [Section] {
        var sections: [Section] = []
        var open: [(index: Int, level: Int)] = []
        var ends: [Int] = []
        func close(while condition: (Int) -> Bool, at row: Int) {
            while let last = open.last, condition(last.level) {
                ends[last.index] = row
                open.removeLast()
            }
        }
        var heads: [(row: Int, id: String)] = []
        for row in blocks.indices {
            let block = blocks[row]
            if block.isFootnoteList {
                close(while: { _ in true }, at: row)
                continue
            }
            guard let level = block.sectionLevel else { continue }
            close(while: { $0 >= level }, at: row)
            open.append((index: heads.count, level: level))
            heads.append((row: row, id: block.id))
            ends.append(blocks.count)
        }
        sections.reserveCapacity(heads.count)
        for (index, head) in heads.enumerated() {
            sections.append(Section(row: head.row, end: ends[index], blockId: head.id))
        }
        return sections
    }

    /// A parse landed (new `contentVersion`) — the same parse measured again
    /// changes nothing here. Reads the sections once and carries the
    /// reader's folds over by GitHub id (`anchorIds`, asked only while
    /// something is folded).
    mutating func install(blocks: [MarkdownBlock], contentVersion: Int,
                          anchorIds: ([MarkdownBlock]) -> [String: String] = HeadingFolds.anchorIds) {
        guard contentVersion != self.contentVersion else { return }
        self.contentVersion = contentVersion
        sections = Self.sections(of: blocks)
        sectionByBlockId = [:]
        sectionByBlockId.reserveCapacity(sections.count)
        for (index, section) in sections.enumerated() { sectionByBlockId[section.blockId] = index }
        keys = nil
        foldedSections = []
        guard !folded.isEmpty else { return }
        ensureKeys(blocks, anchorIds)
        var carried: Set<String> = []
        for (index, key) in (keys ?? []).enumerated() where folded.contains(key) && !sections[index].body.isEmpty {
            carried.insert(key)
            foldedSections.insert(index)
        }
        folded = carried
    }

    /// Whether the heading `blockId` has a section with something in it —
    /// the rows it would hide. A heading followed at once by one of its own
    /// level or higher folds nothing and gets no chevron.
    func canFold(blockId: String) -> Bool {
        guard let index = sectionByBlockId[blockId] else { return false }
        return !sections[index].body.isEmpty
    }

    func isFolded(blockId: String) -> Bool {
        guard !foldedSections.isEmpty, let index = sectionByBlockId[blockId] else { return false }
        return foldedSections.contains(index)
    }

    /// The reader folded or unfolded the section of heading `blockId`
    /// (`blocks`: the installed parse, for the ids). False when that
    /// heading folds nothing.
    @discardableResult
    mutating func toggle(blockId: String, blocks: [MarkdownBlock],
                         anchorIds: ([MarkdownBlock]) -> [String: String] = HeadingFolds.anchorIds) -> Bool {
        guard let index = sectionByBlockId[blockId], !sections[index].body.isEmpty else { return false }
        ensureKeys(blocks, anchorIds)
        guard let key = keys?[index] else { return false }
        if foldedSections.contains(index) {
            unfold(index)
        } else {
            foldedSections.insert(index)
            folded.insert(key)
        }
        return true
    }

    /// Unfolds exactly the folds that hide row `row` — the folded sections
    /// whose body holds it, i.e. its ancestors in the outline. A heading's
    /// own fold does not hide the heading, so it stays. True when any
    /// unfolded.
    @discardableResult
    mutating func reveal(row: Int) -> Bool {
        guard !foldedSections.isEmpty else { return false }
        let hiding = foldedSections.filter { sections[$0].body.contains(row) }
        for index in hiding { unfold(index) }
        return !hiding.isEmpty
    }

    /// The rows the folds hide, in the parse's rows: the union of their
    /// bodies (a fold inside a fold adds nothing new).
    func hiddenRows() -> IndexSet {
        var rows = IndexSet()
        for index in foldedSections { rows.insert(integersIn: sections[index].body) }
        return rows
    }

    private mutating func unfold(_ index: Int) {
        foldedSections.remove(index)
        if let key = keys?[index] { folded.remove(key) }
    }

    /// The ids of this parse's sections, made once.
    private mutating func ensureKeys(_ blocks: [MarkdownBlock], _ anchorIds: ([MarkdownBlock]) -> [String: String]) {
        guard keys == nil else { return }
        let ids = anchorIds(blocks)
        // A heading without an id (none is: every heading gets one) falls
        // back to its block id — positional, but never shared.
        keys = sections.map { ids[$0.blockId] ?? "#\($0.blockId)" }
        #if DEBUG
        keyBuilds += 1
        #endif
    }
}
