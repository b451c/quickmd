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
    /// What View ▸ Fold All Sections folds in the installed parse
    /// (`foldAllTargets`), as section indices; made at install, no keys.
    private var foldAllSections: [Int] = []
    private var contentVersion: Int?
    #if DEBUG
    /// Times the keys were made (test seam): never for a reader who does not
    /// fold, at most once per parse otherwise.
    private(set) var keyBuilds = 0
    #endif

    var hasFolds: Bool { !foldedSections.isEmpty }
    var hasSections: Bool { !sections.isEmpty }
    /// View ▸ Fold All Sections would fold something: one of its targets is
    /// not folded yet (a command that does nothing must not look available).
    /// Kept by the mutators that change the folds (`refreshFoldAll`, one
    /// O(targets) pass per change) — never computed per body pass or menu
    /// validation.
    private(set) var canFoldAll = false

    /// A parse landed (new `contentVersion`) — the same parse measured again
    /// changes nothing here. Reads the sections once (`SectionBounds`) and
    /// carries the reader's folds over by key while the count of headings
    /// sharing each one's level and title holds.
    mutating func install(blocks: [MarkdownBlock], contentVersion: Int) {
        guard contentVersion != self.contentVersion else { return }
        self.contentVersion = contentVersion
        defer { refreshFoldAll() }
        sections = SectionBounds.sections(of: blocks)
        sectionByBlockId = [:]
        sectionByBlockId.reserveCapacity(sections.count)
        for (index, section) in sections.enumerated() { sectionByBlockId[section.blockId] = index }
        foldAllSections = Self.foldAllTargets(sections, blocks: blocks)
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
        defer { refreshFoldAll() }
        if foldedSections.contains(index) {
            unfold(index)
        } else {
            foldedSections.insert(index)
            folded[entry.key] = titleCounts[entry.title] ?? 1
        }
        return true
    }

    /// View ▸ Fold All Sections: folds every section `foldAllTargets` names
    /// (`blocks`: the installed parse, for the keys), keeping every fold the
    /// reader already made — a deeper one shows again as folded when its
    /// parent is unfolded by hand. True when anything was folded.
    @discardableResult
    mutating func foldAll(blocks: [MarkdownBlock]) -> Bool {
        let unfolded = foldAllSections.filter { !foldedSections.contains($0) }
        guard !unfolded.isEmpty else { return false }
        ensureKeys(blocks)
        guard let keys else { return false }
        for index in unfolded {
            foldedSections.insert(index)
            folded[keys[index].key] = titleCounts[keys[index].title] ?? 1
        }
        refreshFoldAll()
        return true
    }

    /// View ▸ Unfold All Sections: every fold, the reader's own included.
    /// True when anything was folded.
    @discardableResult
    mutating func unfoldAll() -> Bool {
        guard !folded.isEmpty || !foldedSections.isEmpty else { return false }
        folded = [:]
        foldedSections = []
        refreshFoldAll()
        return true
    }

    /// The sections View ▸ Fold All Sections folds, as indices into
    /// `sections` (`SectionBounds.sections(of: blocks)`). The reader must
    /// still see what the document is and what it holds, so it folds ONE
    /// level of the outline, the first of:
    ///
    /// 1. the shallowest level with at least three foldable sections (a
    ///    section that holds something): the H2s under a single H1, and also
    ///    under a second H1 (a README with a second title, a document in two
    ///    parts), which would otherwise collapse to two rows;
    /// 2. the shallowest level that repeats (two headings or more) and has
    ///    something to fold: one H1 and two H2s, or just two H1s;
    /// 3. the shallowest level with something to fold: a single heading, or
    ///    a title over H2s that are all empty (`# T`, text, `## A`, `## B`).
    ///
    /// Of that level only the sections that hold something fold. Nothing to
    /// fold anywhere: the command is off.
    ///
    /// Only headings outside every `<details>` count and fold (a heading in
    /// a box, or owned by a list item — no `sectionLevel`, so no section —
    /// is the reader's to fold by hand). The title, the text before the
    /// first heading and the footnote list are in no section of that level,
    /// so they stay. One pass over the sections. `work` counts the sections
    /// looked at (test seam: linear, whatever the document).
    static func foldAllTargets(_ sections: [Section], blocks: [MarkdownBlock]) -> [Int] {
        var work = 0
        return foldAllTargets(sections, blocks: blocks, work: &work)
    }

    static func foldAllTargets(_ sections: [Section], blocks: [MarkdownBlock], work: inout Int) -> [Int] {
        // Per level 1...6: how many headings, and the ones whose section
        // holds something, in document order.
        var count = [Int](repeating: 0, count: 7)
        var nonEmpty = [[Int]](repeating: [], count: 7)
        for (index, section) in sections.enumerated() {
            work += 1
            guard section.row < blocks.count, blocks[section.row].container == nil,
                  let level = blocks[section.row].sectionLevel, (1...6).contains(level) else { continue }
            count[level] += 1
            if !section.body.isEmpty { nonEmpty[level].append(index) }
        }
        let levels = 1...6
        if let level = levels.first(where: { nonEmpty[$0].count >= 3 })
            ?? levels.first(where: { count[$0] > 1 && !nonEmpty[$0].isEmpty })
            ?? levels.first(where: { !nonEmpty[$0].isEmpty }) {
            return nonEmpty[level]
        }
        return []
    }

    /// Unfolds exactly the folds that hide row `row` — the folded sections
    /// whose body holds it, i.e. its ancestors in the outline. A heading's
    /// own fold does not hide the heading, so it stays. True when any
    /// unfolded.
    @discardableResult
    mutating func reveal(row: Int) -> Bool {
        guard !foldedSections.isEmpty else { return false }
        let hiding = foldedSections.filter { sections[$0].body.contains(row) }
        guard !hiding.isEmpty else { return false }
        for index in hiding { unfold(index) }
        refreshFoldAll()
        return true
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

    /// `canFoldAll` after a change of the folds or of the parse.
    private mutating func refreshFoldAll() {
        canFoldAll = foldAllSections.contains { !foldedSections.contains($0) }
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

#if DEBUG
extension HeadingFolds {
    /// The keys View ▸ Fold All Sections folds in `blocks` (a parse): the
    /// pure form of `foldAll`, for the tests.
    static func foldAllKeys(of blocks: [MarkdownBlock]) -> Set<String> {
        var folds = HeadingFolds()
        folds.install(blocks: blocks, contentVersion: 0)
        folds.foldAll(blocks: blocks)
        return Set(folds.folded.keys)
    }
}
#endif

// MARK: - View ▸ Fold All Sections / Unfold All Sections

/// The two View menu commands as the focused document's menu sees them —
/// pure, so the rules are tested without a menu. Non-optional and
/// `Equatable` for the same reason as `SourceEditMenuState`.
///
/// - Fold All Sections: something left to fold (`HeadingFolds.canFoldAll`:
///   off once every section it folds is folded);
/// - Unfold All Sections: something folded;
/// - both off while Source Edit covers the list (the editor alone),
///   so ⌥⇧⌘← / ⌥⇧⌘→ reach the editor then; side by side the rendered
///   document is on screen and both work.
struct FoldMenuState: Equatable {
    let canFoldAll: Bool
    let canUnfoldAll: Bool

    init(canFoldAll: Bool, hasFolds: Bool, isEditing: Bool, isSideBySide: Bool) {
        let listShows = !isEditing || isSideBySide
        self.canFoldAll = listShows && canFoldAll
        self.canUnfoldAll = listShows && hasFolds
    }

    static let off = FoldMenuState(canFoldAll: false, hasFolds: false, isEditing: false, isSideBySide: false)
}

/// What a fold command asks for (one focused action for both items).
enum FoldAllCommand: Equatable {
    case foldAll
    case unfoldAll
}
