import XCTest
import AppKit

/// View ▸ Fold All Sections / Unfold All Sections (v1.17, owner 2026-11-26):
/// which sections Fold All folds (`HeadingFolds.foldAllTargets`, one level
/// of the outline), that the reader's own folds are kept, where the reader
/// lands, the menu state (`FoldMenuState`) and the cost on a long document.
///
/// Negative controls (each checked by breaking the code on purpose and
/// seeing the named test fail):
/// - headings inside `<details>` counted → `testHeadingsInsideDetailsNeitherCountNorFold`;
/// - the shallowest level that occurs at all, not more than once →
///   `testASingleTitleKeepsItsH2sInSight`;
/// - the shallowest repeated level before one with three foldable sections
///   (round 3's rule) → `testTheLevelWithThreeFoldableSectionsComesFirst`;
/// - a repeated level of empty sections that does not fall through →
///   `testOneHeadingFoldsItsOwnSectionAndEmptyRepeatsFallThrough`;
/// - Fold All left on once everything it folds is folded →
///   `testFoldAllIsOffOnceEverythingItFoldsIsFolded`;
/// - Fold All dropping the reader's folds → `testTheReadersDeeperFoldsAreKeptAndUnfoldAllClearsEverything`;
/// - a rebuild per section → `testFoldAllOnFiveThousandHeadingsIsOnePassAndOneRebuild`;
/// - the hiding row kept where it was although it was above the window
///   (round 2's rule alone) → `testFoldAllLandsOnTheFoldedHeadingThatHeldTheTopRow`;
/// - the commands on while the editor covers the list →
///   `testTheMenuIsOffWhileTheEditorCoversTheList`.
final class FoldAllTests: XCTestCase {

    private let theme = MarkdownTheme.cached(for: .light)

    private func parse(_ markdown: String) -> [MarkdownBlock] {
        MarkdownBlockParser(theme: theme, fontScale: 1).parse(markdown)
    }

    private func label(_ block: MarkdownBlock) -> String {
        if block.isFootnoteList { return "<footnotes>" }
        switch block.content {
        case .heading(_, let title, _): return title
        case .text(let attr): return String(attr.characters).trimmingCharacters(in: .whitespacesAndNewlines)
        default: return "<\(block.id)>"
        }
    }

    private func table(_ count: Int) -> BlockHeightTable {
        BlockHeightTable(heights: (0..<count).map { CGFloat(10 + $0) }, kinds: Array(repeating: .exact, count: count),
                         contentWidth: 500, spacingAbove: (0..<count).map { $0 == 0 ? 0 : 7 })
    }

    private func installed(_ blocks: [MarkdownBlock]) -> DocumentContainers {
        var state = DocumentContainers()
        state.install(blocks: blocks, contentVersion: 1, table: table(blocks.count), rhythm: [], fontScale: 1)
        return state
    }

    private func shown(_ state: DocumentContainers, _ blocks: [MarkdownBlock]) -> [String] {
        (state.presentation?.blocks ?? blocks).map(label)
    }

    private func headingId(_ blocks: [MarkdownBlock], _ title: String) -> String {
        blocks.first { if case .heading(_, let t, _) = $0.content { return t == title } else { return false } }!.id
    }

    /// What Fold All shows of `markdown`.
    private func afterFoldAll(_ markdown: String) -> [String] {
        let blocks = parse(markdown)
        var state = installed(blocks)
        state.apply(.foldAll)
        return shown(state, blocks)
    }

    // MARK: - What Fold All folds

    /// The usual document: one H1 title, H2 sections. The title, the text
    /// before the first H2, every H2 and the footnote list stay; an empty H2
    /// section has nothing to fold.
    func testASingleTitleKeepsItsH2sInSight() {
        let markdown = """
            # Title

            intro

            ## A

            a text

            ### A1

            a1 text

            ## B

            b text

            ## Empty

            ## C

            c text[^n]

            [^n]: the note
            """
        XCTAssertEqual(afterFoldAll(markdown), ["Title", "intro", "A", "B", "Empty", "C", "<footnotes>"])
        let blocks = parse(markdown)
        XCTAssertEqual(HeadingFolds.foldAllKeys(of: blocks), Set(["A", "B", "C"].map {
            HeadingFolds.key(level: 2, title: $0, ordinal: 0).key
        }), "the pure form names the same sections")
    }

    /// Several H1s with little under them: the H1s are the outline; text
    /// before the first stays.
    func testSeveralTopLevelHeadingsFoldAtTheirLevel() {
        XCTAssertEqual(afterFoldAll("before\n\n# One\n\none\n\n## Sub\n\nsub\n\n# Two\n\ntwo"),
                       ["before", "One", "Two"], "two H1s, one H2: the repeated level")
        XCTAssertEqual(afterFoldAll("# One\n\none\n\n# Two\n\ntwo"), ["One", "Two"], "only two H1s")
        XCTAssertEqual(afterFoldAll("# One\n\n1\n\n# Two\n\n2\n\n# Three\n\n3\n\n## a\n\na\n\n## b\n\nb\n\n## c\n\nc"),
                       ["One", "Two", "Three"], "three foldable H1s come before three H2s")
    }

    /// The shallowest level with at least three foldable sections comes
    /// first, so a second H1 (a README's second title, a document in two
    /// parts, a setext heading) no longer collapses the document to two
    /// rows. Shapes of `real-micromatch-readme.md` (270 rows to 2 under
    /// round 3's rule) and `test-v1.1-features.md` (41 to 2).
    func testTheLevelWithThreeFoldableSectionsComesFirst() {
        // Two H1s, many H2s under them (micromatch: "# micromatch",
        // "# Sponsors").
        XCTAssertEqual(afterFoldAll("# Lib\n\nintro\n\n## Install\n\ni\n\n# Sponsors\n\nthanks\n\n## Quickstart\n\nq\n\n## API\n\napi\n\n### .match\n\nm"),
                       ["Lib", "intro", "Install", "Sponsors", "thanks", "Quickstart", "API"])
        // Two parts with five H2s each.
        var parts = ""
        for part in 1...2 {
            parts += "# Part \(part)\n\n"
            for item in 1...5 { parts += "## \(part).\(item)\n\ntext\n\n" }
        }
        XCTAssertEqual(afterFoldAll(parts), ["Part 1", "1.1", "1.2", "1.3", "1.4", "1.5",
                                             "Part 2", "2.1", "2.2", "2.3", "2.4", "2.5"])
        // A setext H1 inside the document (test-v1.1-features.md).
        XCTAssertEqual(afterFoldAll("# Tests\n\n## 1\n\none\n\n## 2\n\ntwo\n\nSetext\n===\n\nafter\n\n## 3\n\nthree"),
                       ["Tests", "1", "2", "Setext", "after", "3"])
        // One H1 and two H2s: no level has three, the H2s repeat.
        XCTAssertEqual(afterFoldAll("# T\n\nintro\n\n## A\n\na\n\n## B\n\nb"), ["T", "intro", "A", "B"])
        // Empty sections do not count toward the three.
        XCTAssertEqual(afterFoldAll("# One\n\n1\n\n# Two\n\n2\n\n## a\n\na\n\n## b\n\nb\n\n## c\n\n## d"),
                       ["One", "Two"])
    }

    /// A document of H3s only folds the H3s.
    func testOnlyDeeperHeadingsFoldAtTheShallowestRepeatedLevel() {
        XCTAssertEqual(afterFoldAll("### a\n\none\n\n### b\n\ntwo\n\n#### c\n\nthree"), ["a", "b"])
    }

    /// No level occurs twice: the shallowest level whose section holds
    /// something folds (one heading: its own section). A repeated level of
    /// empty sections falls through to it too. A heading with nothing under
    /// it leaves nothing to fold: the command is off.
    func testOneHeadingFoldsItsOwnSectionAndEmptyRepeatsFallThrough() {
        XCTAssertEqual(afterFoldAll("intro\n\n## Only\n\ntext\n\n### Deeper\n\nmore"), ["intro", "Only"])
        let bare = parse("intro\n\n## Only")
        XCTAssertFalse(installed(bare).folds.canFoldAll)
        XCTAssertTrue(HeadingFolds.foldAllKeys(of: bare).isEmpty)
        XCTAssertFalse(installed(parse("no headings at all")).folds.canFoldAll)
        // The repeated level's sections are all empty: it falls through to
        // the title, the one section that holds something.
        let emptyRepeats = parse("# Title\n\ntext\n\n## A\n\n## B")
        XCTAssertTrue(installed(emptyRepeats).folds.canFoldAll)
        XCTAssertEqual(afterFoldAll("# Title\n\ntext\n\n## A\n\n## B"), ["Title"])
    }

    /// Headings inside a `<details>` neither count for the level nor fold:
    /// the box is the reader's to open and fold by hand. Here the only H2
    /// outside the box occurs once, so the title's section folds; counting
    /// the two inside would have folded Q1, Q2 and Only.
    func testHeadingsInsideDetailsNeitherCountNorFold() {
        let markdown = """
            # Title

            intro

            <details open>
            <summary>FAQ</summary>

            ## Q1

            one

            ## Q2

            two
            </details>

            ## Only

            only text
            """
        XCTAssertEqual(afterFoldAll(markdown), ["Title"])
        let blocks = parse(markdown)
        let keys = HeadingFolds.foldAllKeys(of: blocks)
        XCTAssertEqual(keys, [HeadingFolds.key(level: 1, title: "Title", ordinal: 0).key])
        // Inside the box the reader still folds by hand (round 2's rule).
        var state = installed(blocks)
        state.toggleFold(blockId: headingId(blocks, "Q1"))
        XCTAssertEqual(shown(state, blocks), ["Title", "intro", "FAQ", "Q1", "Q2", "two", "Only", "only text"])
    }

    // MARK: - The reader's folds

    /// Fold All adds folds and keeps the reader's: a deeper one shows again
    /// as folded when its parent is unfolded by hand. Unfold All clears
    /// every fold, the reader's own included.
    func testTheReadersDeeperFoldsAreKeptAndUnfoldAllClearsEverything() {
        let blocks = parse("# Guide\n\nguide\n\n## Install\n\ninstall\n\n### Mac\n\nmac\n\n## Use\n\nuse\n\n# Appendix\n\nappendix")
        var state = installed(blocks)
        state.toggleFold(blockId: headingId(blocks, "Mac"))
        state.apply(.foldAll)
        XCTAssertEqual(shown(state, blocks), ["Guide", "Appendix"])
        state.toggleFold(blockId: headingId(blocks, "Guide"))
        XCTAssertEqual(shown(state, blocks), ["Guide", "guide", "Install", "install", "Mac", "Use", "use", "Appendix"],
                       "Mac comes back folded")
        let version = state.version
        state.apply(.unfoldAll)
        XCTAssertEqual(state.version, version + 1)
        XCTAssertFalse(state.folds.hasFolds)
        XCTAssertNil(state.presentation, "nothing hidden and no containers: the list shows the parse")
        XCTAssertTrue(state.folds.folded.isEmpty, "no fold is remembered")
        state.apply(.unfoldAll)
        XCTAssertEqual(state.version, version + 1, "nothing folded: no change")
        // Fold All twice: the second changes nothing.
        state.apply(.foldAll)
        let folded = state.version
        state.apply(.foldAll)
        XCTAssertEqual(state.version, folded)
    }

    /// The folds Fold All made are ordinary folds: they survive a re-parse
    /// by key, and the reader unfolds each by hand.
    func testFoldAllFoldsAreOrdinaryFolds() {
        let blocks = parse("# T\n\n## A\n\na\n\n## B\n\nb")
        var state = installed(blocks)
        state.apply(.foldAll)
        let edited = parse("# T\n\nnew intro\n\n## A\n\na\n\n## B\n\nb")
        state.install(blocks: edited, contentVersion: 2, table: table(edited.count), rhythm: [], fontScale: 1)
        XCTAssertEqual(shown(state, edited), ["T", "new intro", "A", "B"])
        state.toggleFold(blockId: headingId(edited, "B"))
        XCTAssertEqual(shown(state, edited), ["T", "new intro", "A", "B", "b"])
    }

    // MARK: - Where the reader lands

    /// After Fold All the list anchors on the folded heading that held the
    /// reader's top row — at the content top when that heading was above
    /// the window, so the page neither jumps to the document's top nor
    /// leaves the heading out of sight; after Unfold All that heading stays
    /// where it was.
    func testFoldAllLandsOnTheFoldedHeadingThatHeldTheTopRow() {
        let blocks = parse("# Guide\n\nguide\n\n## Install\n\ninstall\n\n### Mac\n\nmac\n\n# Appendix\n\nappendix")
        var state = installed(blocks)
        state.apply(.foldAll)
        let after = state.presentation!.blocks
        XCTAssertEqual(after.map(label), ["Guide", "Appendix"])
        let rows = Dictionary(uniqueKeysWithValues: after.enumerated().map { ($1.id, $0) })
        let mac = blocks.firstIndex { label($0) == "mac" }!
        // The reader was reading "mac", 2 000 pt below Guide's block.
        let spans: [Int: ClosedRange<CGFloat>] = [0: 100...140, mac: 2_100...2_120]
        let landed = BlockListUpdate.restoredAnchor(
            row: mac, offset: 8, rows: .otherRows, previousCount: blocks.count, newCount: after.count,
            previousId: { blocks.indices.contains($0) ? blocks[$0].id : nil }, newRow: { rows[$0] },
            previous: BlockListUpdate.PreviousLayout(blockSpan: { spans[$0] }, topInset: 24), byContent: { 0 })
        XCTAssertEqual(label(after[landed.row]), "Guide", "the folded heading that held the top row")
        XCTAssertEqual(landed.offset, 0, "at the content top: it was above the window")
        XCTAssertEqual(landed.match, .hidingSummary)

        // Unfold All: the heading the reader now sees stays where it was.
        let foldedRows = after
        state.apply(.unfoldAll)
        let unfolded = state.presentation?.blocks ?? blocks
        let unfoldedRows = Dictionary(uniqueKeysWithValues: unfolded.enumerated().map { ($1.id, $0) })
        let stayed = BlockListUpdate.restoredAnchor(
            row: landed.row, offset: 0, rows: .otherRows, previousCount: foldedRows.count, newCount: unfolded.count,
            previousId: { foldedRows.indices.contains($0) ? foldedRows[$0].id : nil }, newRow: { unfoldedRows[$0] },
            byContent: { 0 })
        XCTAssertEqual(label(unfolded[stayed.row]), "Guide")
        XCTAssertEqual(stayed.offset, 0)
        XCTAssertEqual(stayed.match, .blockId)
    }

    // MARK: - Menu state

    /// The commands follow the document: Fold All while something can be
    /// folded, Unfold All while something is folded, both off while Source
    /// Edit's editor covers the list (side by side the list shows: on).
    func testTheMenuIsOffWhileTheEditorCoversTheList() {
        for canFold in [false, true] {
            for hasFolds in [false, true] {
                let reading = FoldMenuState(canFoldAll: canFold, hasFolds: hasFolds, isEditing: false, isSideBySide: false)
                XCTAssertEqual(reading.canFoldAll, canFold)
                XCTAssertEqual(reading.canUnfoldAll, hasFolds)
                let sideBySide = FoldMenuState(canFoldAll: canFold, hasFolds: hasFolds, isEditing: true, isSideBySide: true)
                XCTAssertEqual(sideBySide, reading, "side by side the rendered document shows")
                let editorOnly = FoldMenuState(canFoldAll: canFold, hasFolds: hasFolds, isEditing: true, isSideBySide: false)
                XCTAssertFalse(editorOnly.canFoldAll)
                XCTAssertFalse(editorOnly.canUnfoldAll, "the keys reach the editor")
                // A side-by-side preference left on while reading changes nothing.
                XCTAssertEqual(FoldMenuState(canFoldAll: canFold, hasFolds: hasFolds, isEditing: false,
                                             isSideBySide: true), reading)
            }
        }
        XCTAssertEqual(FoldMenuState.off, FoldMenuState(canFoldAll: false, hasFolds: false, isEditing: false,
                                                        isSideBySide: false))
        // From a real document.
        let blocks = parse("# T\n\n## A\n\na\n\n## B\n\nb")
        var state = installed(blocks)
        XCTAssertTrue(state.folds.canFoldAll)
        XCTAssertFalse(state.folds.hasFolds)
        state.apply(.foldAll)
        XCTAssertTrue(state.folds.hasFolds)
    }

    /// Fold All is off once every section it folds is folded — by Fold All
    /// or one by one by hand — and on again as soon as one of them opens
    /// (by hand, through a reveal, by Unfold All). Kept across a re-parse.
    func testFoldAllIsOffOnceEverythingItFoldsIsFolded() {
        let blocks = parse("# T\n\n## A\n\na\n\n## B\n\nb\n\n## C\n\nc")
        var state = installed(blocks)
        func menu() -> FoldMenuState {
            FoldMenuState(canFoldAll: state.folds.canFoldAll, hasFolds: state.folds.hasFolds,
                          isEditing: false, isSideBySide: false)
        }
        XCTAssertEqual(menu(), FoldMenuState(canFoldAll: true, hasFolds: false, isEditing: false, isSideBySide: false))
        state.apply(.foldAll)
        XCTAssertFalse(menu().canFoldAll, "nothing left to fold")
        XCTAssertTrue(menu().canUnfoldAll)
        state.toggleFold(blockId: headingId(blocks, "B"))
        XCTAssertTrue(menu().canFoldAll, "B is open again")
        state.toggleFold(blockId: headingId(blocks, "B"))
        XCTAssertFalse(menu().canFoldAll, "folded by hand, the last one")
        XCTAssertTrue(state.reveal(blockId: blocks.first { label($0) == "c" }!.id))
        XCTAssertTrue(menu().canFoldAll, "a reveal opened C")
        state.apply(.foldAll)
        let edited = parse("# T\n\nnew\n\n## A\n\na\n\n## B\n\nb\n\n## C\n\nc")
        state.install(blocks: edited, contentVersion: 2, table: table(edited.count), rhythm: [], fontScale: 1)
        XCTAssertFalse(menu().canFoldAll, "the folds carried over: still nothing to fold")
        state.apply(.unfoldAll)
        XCTAssertTrue(menu().canFoldAll)
        XCTAssertFalse(menu().canUnfoldAll)
        // Folding the title by hand hides the H2s but folds none of them.
        state.toggleFold(blockId: headingId(edited, "T"))
        XCTAssertTrue(menu().canFoldAll)
    }

    // MARK: - Cost

    /// 5 000 H2 sections under one title: Fold All looks at each section
    /// once, makes the keys once and rebuilds the list's rows once — one
    /// change for the list, never one per section.
    func testFoldAllOnFiveThousandHeadingsIsOnePassAndOneRebuild() {
        var text = "# Title\n\n"
        for index in 0..<5_000 { text += "## Step \(index)\n\nbody \(index)\n\n" }
        let blocks = parse(text)
        let sections = SectionBounds.sections(of: blocks)
        XCTAssertEqual(sections.count, 5_001)
        var work = 0
        let targets = HeadingFolds.foldAllTargets(sections, blocks: blocks, work: &work)
        XCTAssertEqual(targets.count, 5_000)
        XCTAssertEqual(work, sections.count, "one look at each section")

        var state = installed(blocks)
        XCTAssertEqual(state.presentationBuilds, 0)
        state.apply(.foldAll)
        XCTAssertEqual(state.presentationBuilds, 1)
        XCTAssertEqual(state.version, 1)
        #if DEBUG
        XCTAssertEqual(state.folds.keyBuilds, 1)
        #endif
        XCTAssertEqual(state.presentation?.blocks.count, 5_001, "the title and the 5 000 headings")
        state.apply(.unfoldAll)
        XCTAssertEqual(state.presentationBuilds, 1, "nothing hidden: no presentation to build")
        XCTAssertNil(state.presentation)
        XCTAssertEqual(state.version, 2)
    }
}
