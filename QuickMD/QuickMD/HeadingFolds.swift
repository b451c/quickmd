import Foundation

// MARK: - Folded sections (v1.17)
//
// A chevron beside a heading folds its section (`SectionBounds`: the same
// section the copy button copies). Folding is VIEW state of one window,
// like a `<details>` the reader opened:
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
/// A fold is remembered by its heading as WRITTEN — level, title as in the
/// source, and its ordinal among the headings with the same level and title
/// — never by the positional block id: a paragraph typed above (side by
/// side) or a reload with lines added would move a positional fold to
/// another heading. Editing the title changes the key and unfolds it — the
/// safe failure. No title is rendered for a key: a fold costs one pass over
/// the headings, whatever their markup.
///
/// Repeated titles are told apart only by their ordinal, so a heading with
/// the same level and title added or removed would shift the ordinals and
/// move a fold to its neighbour: a fold is therefore kept only while the
/// number of headings sharing its level and title is the one it was folded
/// under; otherwise it unfolds (`install`).
///
/// Everything per parse is linear in the blocks and done once (`install`);
/// the keys are made only while something is folded. A reader who never
/// folds pays one scan of the blocks per parse.
struct HeadingFolds {
    typealias Section = SectionBounds.Section

    /// The sections of the installed parse, in document order.
    private(set) var sections: [Section] = []
    /// `sections`' index by the heading's block id (the view asks per row).
    private var sectionByBlockId: [String: Int] = [:]
    /// Each section's key and its heading's level-and-title, by section
    /// index; made when first needed for this parse (`ensureKeys`).
    private var keys: [(key: String, title: String)]?
    /// How many sections share each level-and-title in this parse.
    private var titleCounts: [String: Int] = [:]
    /// The reader's folds: key → how many headings shared its level and
    /// title when it was folded. Only keys of the installed parse whose
    /// section holds something are kept: the state never outgrows the
    /// document, and a section that became empty does not fold the content
    /// typed into it later.
    private(set) var folded: [String: Int] = [:]
    /// `folded` as section indices of the installed parse.
    private var foldedSections: Set<Int> = []
    private var contentVersion: Int?
    #if DEBUG
    /// Times the keys were made (test seam): never for a reader who does not
    /// fold, at most once per parse otherwise.
    private(set) var keyBuilds = 0
    #endif

    var hasFolds: Bool { !foldedSections.isEmpty }
    var hasSections: Bool { !sections.isEmpty }

    /// A parse landed (new `contentVersion`) — the same parse measured again
    /// changes nothing here. Reads the sections once (`SectionBounds`) and
    /// carries the reader's folds over by key while the count of headings
    /// sharing each one's level and title holds.
    mutating func install(blocks: [MarkdownBlock], contentVersion: Int) {
        guard contentVersion != self.contentVersion else { return }
        self.contentVersion = contentVersion
        sections = SectionBounds.sections(of: blocks)
        sectionByBlockId = [:]
        sectionByBlockId.reserveCapacity(sections.count)
        for (index, section) in sections.enumerated() { sectionByBlockId[section.blockId] = index }
        keys = nil
        titleCounts = [:]
        foldedSections = []
        guard !folded.isEmpty else { return }
        ensureKeys(blocks)
        var carried: [String: Int] = [:]
        for (index, entry) in (keys ?? []).enumerated() {
            guard let count = folded[entry.key], count == titleCounts[entry.title],
                  !sections[index].body.isEmpty else { continue }
            carried[entry.key] = count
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
    /// (`blocks`: the installed parse, for the keys). False when that
    /// heading folds nothing.
    @discardableResult
    mutating func toggle(blockId: String, blocks: [MarkdownBlock]) -> Bool {
        guard let index = sectionByBlockId[blockId], !sections[index].body.isEmpty else { return false }
        ensureKeys(blocks)
        guard let entry = keys?[index] else { return false }
        if foldedSections.contains(index) {
            unfold(index)
        } else {
            foldedSections.insert(index)
            folded[entry.key] = titleCounts[entry.title] ?? 1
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

    /// The key of a heading: its level, its title as written and its
    /// ordinal among the headings with that level and title. `title` is the
    /// level-and-title part the ordinal counts.
    static func key(level: Int, title: String, ordinal: Int) -> (key: String, title: String) {
        let titled = "\(level)|\(title)"
        return ("\(ordinal)|\(titled)", titled)
    }

    private mutating func unfold(_ index: Int) {
        foldedSections.remove(index)
        if let key = keys?[index].key { folded[key] = nil }
    }

    /// The keys of this parse's sections, made once: one pass, no rendering.
    private mutating func ensureKeys(_ blocks: [MarkdownBlock]) {
        guard keys == nil else { return }
        var made: [(key: String, title: String)] = []
        made.reserveCapacity(sections.count)
        var counts: [String: Int] = [:]
        for section in sections {
            guard section.row < blocks.count,
                  case .heading(let level, let title, _) = blocks[section.row].content else {
                // Not this parse's heading (never: sections come from these
                // blocks) — a key no other section has.
                made.append((key: "#\(section.blockId)", title: "#\(section.blockId)"))
                continue
            }
            let titled = Self.key(level: level, title: title, ordinal: 0).title
            let ordinal = counts[titled, default: 0]
            counts[titled] = ordinal + 1
            made.append(Self.key(level: level, title: title, ordinal: ordinal))
        }
        keys = made
        titleCounts = counts
        #if DEBUG
        keyBuilds += 1
        #endif
    }
}
