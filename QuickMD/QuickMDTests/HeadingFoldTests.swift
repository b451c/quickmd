import XCTest
import AppKit

/// Folded sections (`HeadingFolds.swift`, v1.17): which rows a folded
/// heading hides, the fold's key across re-parses, reveal, and how a fold
/// reaches the list through the ONE presentation it shares with closed
/// `<details>` (`DocumentContainers`, `RowPresentation`).
///
/// Negative controls (each checked by breaking the code on purpose and
/// seeing the named test fail):
/// - a section that runs to the end of the document (no footnote stop) →
///   `testTheLastSectionStopsBeforeTheFootnotes`;
/// - a section ended by any heading (not one at its level or higher) →
///   `testASectionRunsToTheNextHeadingOfItsLevelOrHigher`;
/// - the heading level instead of `sectionLevel` (list-owned headings open
///   folds) → `testAHeadingAListItemOwnsNeitherOpensNorEndsAFold`;
/// - folds keyed by block id → `testAFoldFollowsItsHeadingAcrossAnInsertionAbove`;
/// - a reveal that unfolds every fold → `testRevealUnfoldsOnlyTheFoldsThatHideTheTarget`;
/// - the measured spacing kept after a hidden run (no respacing) →
///   `testTheGapAfterAFoldIsTheGapOfThePairAsIfParsedTogether`;
/// - containers and folds not unioned (the folds ignored in `rebuild`) →
///   `testAFoldAndAClosedDetailsHideOneUnion`;
/// - keys made at every install → `testKeysAreMadeOnlyWhileSomethingIsFolded`;
/// - keys from the rendered title (`HeadingAnchors`) →
///   `testAFoldIsKeyedByTheTitleAsWrittenAndRendersNothing` (cost ratio, and
///   `**A**` / `A` keyed alike);
/// - a fold carried without its title count → `testATitleRepeatedAboveUnfoldsInsteadOfMovingTheFold`;
/// - sections that ignore their container →
///   `testASectionEndsWithItsContainerAndKeepsANestedBoxWhole`,
///   `testSectionCopyCutsAtTheSameBoundsAndKeepsContainerTagsBalanced`;
/// - a hidden anchor placed at the hiding row's top, not where it was →
///   `testAHeadingInTheTopInsetBandStaysPutWhenItFoldsTheTopRow`;
/// - the chevron centred a whole cap height above the baseline →
///   `testTheChevronSitsInTheGutterOnTheTitlesCapitals`.
///
/// What only the window shows (no view is in the test target): the chevron
/// under the pointer and always while folded, the hint, the click. A
/// probe draws them through the app's own views; with nothing folded
/// and no pointer the rows are pixel-identical to 1.16. The probe also reads
/// the hosted rows' accessibility tree (every foldable heading has its
/// button, named by the title, pressable, shown or not) and hands mouse
/// events to the chevron's hit view (a still click folds, a press that
/// moves does not).
final class HeadingFoldTests: XCTestCase {

    private let theme = MarkdownTheme.cached(for: .light)

    private func parse(_ markdown: String) -> [MarkdownBlock] {
        MarkdownBlockParser(theme: theme, fontScale: 1).parse(markdown)
    }

    /// What a row shows, in a word: a heading's title, a paragraph's text,
    /// "<footnotes>" for the footnote list.
    private func label(_ block: MarkdownBlock) -> String {
        if block.isFootnoteList { return "<footnotes>" }
        switch block.content {
        case .heading(_, let title, _): return title
        case .text(let attr): return String(attr.characters).trimmingCharacters(in: .whitespacesAndNewlines)
        case .codeBlock(let code, _): return "code:" + code
        default: return "<\(block.id)>"
        }
    }

    private func table(_ count: Int, width: CGFloat = 500) -> BlockHeightTable {
        BlockHeightTable(heights: (0..<count).map { CGFloat(10 + $0) }, kinds: Array(repeating: .exact, count: count),
                         contentWidth: width, spacingAbove: (0..<count).map { $0 == 0 ? 0 : 7 })
    }

    private func installed(_ blocks: [MarkdownBlock], version: Int = 1) -> DocumentContainers {
        var state = DocumentContainers()
        state.install(blocks: blocks, contentVersion: version, table: table(blocks.count), rhythm: [], fontScale: 1)
        return state
    }

    /// The rows the list shows: the presentation, or the parse itself when
    /// there is none.
    private func shown(_ state: DocumentContainers, _ blocks: [MarkdownBlock]) -> [String] {
        (state.presentation?.blocks ?? blocks).map(label)
    }

    /// The titles of the headings folded in `state`, in document order.
    private func folded(_ state: DocumentContainers, _ blocks: [MarkdownBlock]) -> [String] {
        blocks.filter { state.isFolded(blockId: $0.id) }.map(label)
    }

    private func headingId(_ blocks: [MarkdownBlock], _ title: String) -> String {
        blocks.first { if case .heading(_, let t, _) = $0.content { return t == title }; return false }!.id
    }

    private static let outline = """
        intro

        # Guide

        guide text

        ## Install

        install text

        ### Mac

        mac text

        ## Use

        use text

        # Appendix

        appendix text
        """

    // MARK: - What a fold hides

    func testASectionRunsToTheNextHeadingOfItsLevelOrHigher() {
        let blocks = parse(Self.outline)
        XCTAssertEqual(blocks.map(label), ["intro", "Guide", "guide text", "Install", "install text", "Mac",
                                           "mac text", "Use", "use text", "Appendix", "appendix text"])
        let sections = SectionBounds.sections(of: blocks)
        XCTAssertEqual(sections.map { label(blocks[$0.row]) }, ["Guide", "Install", "Mac", "Use", "Appendix"])
        XCTAssertEqual(sections.map(\.body), [2..<9, 4..<7, 6..<7, 8..<9, 10..<11],
                       "H1 to the next H1; H2 over its H3 to the next H2; the last to the end")
        // The same boundaries section copy cuts from the same headings.
        let text = Self.outline
        let entries = ToCEntry.entries(of: blocks)
        let install = SectionExtractor.extractSection(from: text, entry: entries[1], blocks: blocks)!
        XCTAssertTrue(install.hasPrefix("## Install") && install.hasSuffix("mac text"))
    }

    func testNothingBeforeTheFirstHeadingIsEverFolded() {
        let blocks = parse("---\ntitle: T\n---\n\nintro\n\n## A\n\na")
        XCTAssertTrue(blocks[0].isFrontMatter)
        var state = installed(blocks)
        for block in blocks { state.toggleFold(blockId: block.id) }
        XCTAssertEqual(shown(state, blocks), ["<table-0>", "intro", "A"], "only A's own text folds")
        XCTAssertFalse(state.canFold(blockId: blocks[1].id), "a paragraph opens no section")
    }

    func testTheLastSectionStopsBeforeTheFootnotes() {
        let blocks = parse("## A\n\na[^1]\n\n## B\n\nb\n\n[^1]: The note.")
        XCTAssertEqual(blocks.map(label).last, "<footnotes>")
        XCTAssertEqual(blocks.filter(\.isFootnoteList).count, 1, "the parser marks exactly the footnote list")
        var state = installed(blocks)
        state.toggleFold(blockId: headingId(blocks, "B"))
        XCTAssertEqual(shown(state, blocks), ["A", "a¹", "B", "<footnotes>"])
        state.toggleFold(blockId: headingId(blocks, "A"))
        XCTAssertEqual(shown(state, blocks), ["A", "B", "<footnotes>"])
        // A last heading with only the footnotes after it folds nothing.
        let empty = parse("text[^1]\n\n## End\n\n[^1]: n")
        XCTAssertFalse(installed(empty).canFold(blockId: headingId(empty, "End")))
    }

    func testAHeadingFollowedByItsOwnLevelFoldsNothingAndHasNoChevron() {
        let blocks = parse("## A\n## B\n\nb\n\n### C\n## D")
        var state = installed(blocks)
        XCTAssertFalse(state.canFold(blockId: headingId(blocks, "A")))
        XCTAssertTrue(state.canFold(blockId: headingId(blocks, "B")))
        XCTAssertFalse(state.canFold(blockId: headingId(blocks, "C")), "C is followed by D, a higher level")
        XCTAssertFalse(state.canFold(blockId: headingId(blocks, "D")))
        state.toggleFold(blockId: headingId(blocks, "A"))
        XCTAssertEqual(state.version, 0, "nothing to fold: no change at all")
        XCTAssertNil(state.presentation)
    }

    /// A heading inside a list item is the item's content (headings in
    /// items are not read yet; such a heading carries its item's indent).
    func testAHeadingAListItemOwnsNeitherOpensNorEndsAFold() {
        var blocks = parse("## A\n\na\n\n## Owned\n\nb\n\n## C")
        let owned = blocks.firstIndex { label($0) == "Owned" }!
        XCTAssertEqual(blocks[owned].sectionLevel, 2)
        blocks[owned] = blocks[owned].withListIndent(24)
        XCTAssertNil(blocks[owned].sectionLevel)
        let sections = SectionBounds.sections(of: blocks)
        XCTAssertEqual(sections.map { label(blocks[$0.row]) }, ["A", "C"])
        XCTAssertEqual(sections.first?.body, 1..<4, "A runs over the owned heading to C")
    }

    func testFoldsNestAndAnInnerFoldOutlivesItsOuterOne() {
        let blocks = parse(Self.outline)
        var state = installed(blocks)
        state.toggleFold(blockId: headingId(blocks, "Mac"))
        state.toggleFold(blockId: headingId(blocks, "Guide"))
        XCTAssertEqual(shown(state, blocks), ["intro", "Guide", "Appendix", "appendix text"])
        state.toggleFold(blockId: headingId(blocks, "Guide"))
        XCTAssertEqual(shown(state, blocks), ["intro", "Guide", "guide text", "Install", "install text", "Mac",
                                              "Use", "use text", "Appendix", "appendix text"],
                       "the inner fold is still folded")
        XCTAssertTrue(state.isFolded(blockId: headingId(blocks, "Mac")))
        XCTAssertFalse(state.isFolded(blockId: headingId(blocks, "Guide")))
    }

    func testAFoldAndAClosedDetailsHideOneUnion() {
        let markdown = "## A\n\na\n\n<details>\n<summary>S</summary>\n\nhidden\n</details>\n\n## B\n\nb"
        let blocks = parse(markdown)
        XCTAssertEqual(blocks.map(label), ["A", "a", "S", "hidden", "B", "b"])
        var state = installed(blocks)
        XCTAssertEqual(shown(state, blocks), ["A", "a", "S", "B", "b"])
        let builds = state.presentationBuilds
        state.toggleFold(blockId: headingId(blocks, "B"))
        XCTAssertEqual(shown(state, blocks), ["A", "a", "S", "B"])
        XCTAssertEqual(state.presentationBuilds, builds + 1, "one presentation for both sources, built once")
        state.toggleFold(blockId: headingId(blocks, "A"))
        XCTAssertEqual(shown(state, blocks), ["A", "B"])
        // Opening the container under a folded heading changes nothing shown.
        state.toggle(0)
        XCTAssertEqual(shown(state, blocks), ["A", "B"])
        state.toggleFold(blockId: headingId(blocks, "A"))
        XCTAssertEqual(shown(state, blocks), ["A", "a", "S", "hidden", "B"])
    }

    // MARK: - Spacing

    /// The gap after a hidden run is the rhythm's gap for the PAIR that is
    /// now adjacent — what the same two blocks get when parsed next to each
    /// other (constraint "Vertical rhythm": a gap is a function of the pair).
    func testTheGapAfterAFoldIsTheGapOfThePairAsIfParsedTogether() {
        let math = MathRendering(inlineImage: { _, _, _ in NSImage(size: NSSize(width: 24, height: 12)) },
                                 displayHeight: { _, _, _ in 40 })
        func measure(_ blocks: [MarkdownBlock]) -> MeasuredBlocks {
            BlockHeightMeasurer.measure(blocks: blocks, theme: theme, fontScale: 1, contentWidth: 640, math: math)
        }
        let blocks = parse("## A\n\nA paragraph.\n\n```\ncode\n```\n\n### Deeper\n\n- item\n\n## B\n\nAfter.")
        let measured = measure(blocks)
        var state = DocumentContainers()
        state.install(blocks: blocks, contentVersion: 1, table: measured.table, rhythm: measured.rhythm, fontScale: 1)
        state.toggleFold(blockId: headingId(blocks, "A"))
        let presentation = try! XCTUnwrap(state.presentation)
        XCTAssertEqual(presentation.blocks.map(label), ["A", "B", "After."])

        let together = parse("## A\n\n## B\n\nAfter.")
        let expected = measure(together).table
        XCTAssertEqual(presentation.table.spacing(1), expected.spacing(1), accuracy: 0.001)
        XCTAssertEqual(presentation.table.spacing(2), expected.spacing(2), accuracy: 0.001)
        XCTAssertNotEqual(presentation.table.spacing(1), measured.table.spacing(5),
                          "fixture: B's gap after the list differs from its gap after a heading")
        XCTAssertEqual(presentation.table.heights, [0, 5, 6].map { measured.table.heights[$0] },
                       "heights are the blocks' own")

        // The footnote list after a folded last section: the pair (heading, footnotes).
        let noted = parse("## Last\n\ntext[^1]\n\n[^1]: n")
        let notedMeasure = measure(noted)
        var notedState = DocumentContainers()
        notedState.install(blocks: noted, contentVersion: 1, table: notedMeasure.table,
                           rhythm: notedMeasure.rhythm, fontScale: 1)
        notedState.toggleFold(blockId: headingId(noted, "Last"))
        XCTAssertEqual(notedState.presentation?.table.spacing(1) ?? -1,
                       BlockLayout.Spacing.above(notedMeasure.rhythm[2], after: notedMeasure.rhythm[0], fontScale: 1),
                       accuracy: 0.001)
    }

    // MARK: - The key

    func testAFoldFollowsItsHeadingAcrossAnInsertionAbove() {
        let before = parse(Self.outline)
        var state = DocumentContainers()
        state.install(blocks: before, contentVersion: 1, table: table(before.count), rhythm: [], fontScale: 1)
        state.toggleFold(blockId: headingId(before, "Install"))
        let after = parse("A new paragraph typed above.\n\n## Added\n\nnew\n\n" + Self.outline)
        XCTAssertNotEqual(headingId(after, "Install"), headingId(before, "Install"), "fixture: ids are positional")
        state.install(blocks: after, contentVersion: 2, table: table(after.count), rhythm: [], fontScale: 1)
        XCTAssertTrue(state.isFolded(blockId: headingId(after, "Install")))
        XCTAssertFalse(state.isFolded(blockId: headingId(after, "Added")))
        XCTAssertFalse(shown(state, after).contains("install text"))
        XCTAssertTrue(shown(state, after).contains("new"))
    }

    /// A fold is keyed by its heading as written: level, title, and the
    /// ordinal among the headings with the same level and title.
    func testRepeatedTitlesAreToldApartByTheirOrdinal() {
        let blocks = parse("## Notes\n\none\n\n## Notes\n\ntwo\n\n### Notes\n\nsub\n\n## Notes\n\nthree")
        var state = installed(blocks)
        state.toggleFold(blockId: SectionBounds.sections(of: blocks)[1].blockId)
        XCTAssertEqual(state.folds.folded, [HeadingFolds.key(level: 2, title: "Notes", ordinal: 1).key: 3],
                       "the second of three level-2 \"Notes\" (the level-3 one counts apart)")
        XCTAssertEqual(shown(state, blocks), ["Notes", "one", "Notes", "Notes", "three"])
    }

    func testEditingATitleUnfoldsItAndOnlyLiveKeysAreKept() {
        let blocks = parse("## Install\n\ntext\n\n## Use\n\nmore")
        var state = installed(blocks)
        state.toggleFold(blockId: headingId(blocks, "Install"))
        state.toggleFold(blockId: headingId(blocks, "Use"))
        XCTAssertEqual(folded(state, blocks), ["Install", "Use"])
        let edited = parse("## Installing\n\ntext\n\n## Use\n\nmore")
        state.install(blocks: edited, contentVersion: 2, table: table(edited.count), rhythm: [], fontScale: 1)
        XCTAssertEqual(folded(state, edited), ["Use"], "the edited title's fold is dropped: it unfolds")
        XCTAssertEqual(state.folds.folded.count, 1)
        XCTAssertEqual(shown(state, edited), ["Installing", "text", "Use"])
        // A section emptied by an edit loses its fold: text typed into it
        // later is not hidden behind a chevron nobody saw.
        let emptied = parse("## Installing\n\ntext\n\n## Use")
        state.install(blocks: emptied, contentVersion: 3, table: table(emptied.count), rhythm: [], fontScale: 1)
        XCTAssertTrue(state.folds.folded.isEmpty)
        let refilled = parse("## Installing\n\ntext\n\n## Use\n\nnew")
        state.install(blocks: refilled, contentVersion: 4, table: table(refilled.count), rhythm: [], fontScale: 1)
        XCTAssertEqual(shown(state, refilled).last, "new")
    }

    func testAFoldSurvivesARemeasureAndBuildsOncePerChange() {
        let blocks = parse(Self.outline)
        var state = installed(blocks)
        XCTAssertEqual(state.presentationBuilds, 0, "nothing folded: nothing built")
        state.toggleFold(blockId: headingId(blocks, "Install"))
        XCTAssertEqual(state.presentationBuilds, 1)
        XCTAssertEqual(state.version, 1)
        for _ in 0..<50 { _ = state.presentation?.blocks.count }
        state.replaceHeight(99, atDocumentRow: 8)
        XCTAssertEqual(state.presentationBuilds, 1, "a height report patches")
        state.install(blocks: blocks, contentVersion: 1, table: table(blocks.count, width: 300), rhythm: [],
                      fontScale: 1)
        XCTAssertEqual(state.presentationBuilds, 2, "a re-measure builds once")
        XCTAssertFalse(shown(state, blocks).contains("install text"), "the fold holds across a re-measure")
        state.toggleFold(blockId: headingId(blocks, "Install"))
        XCTAssertNil(state.presentation, "nothing hidden and no containers: the list shows the parse")
        XCTAssertEqual(state.version, 2)
    }

    #if DEBUG
    func testKeysAreMadeOnlyWhileSomethingIsFolded() {
        let blocks = parse(Self.outline)
        var folds = HeadingFolds()
        folds.install(blocks: blocks, contentVersion: 1)
        folds.install(blocks: blocks, contentVersion: 2)
        XCTAssertEqual(folds.keyBuilds, 0, "a reader who never folds pays no keys")
        folds.toggle(blockId: headingId(blocks, "Use"), blocks: blocks)
        folds.toggle(blockId: headingId(blocks, "Mac"), blocks: blocks)
        XCTAssertEqual(folds.keyBuilds, 1, "once per parse")
        folds.install(blocks: blocks, contentVersion: 3)
        XCTAssertEqual(folds.keyBuilds, 2)
        folds.install(blocks: blocks, contentVersion: 3)
        XCTAssertEqual(folds.keyBuilds, 2, "the same parse measured again makes none")
    }
    #endif

    // MARK: - Reveal

    func testRevealUnfoldsOnlyTheFoldsThatHideTheTarget() {
        let blocks = parse(Self.outline)
        var state = installed(blocks)
        for title in ["Guide", "Install", "Mac", "Use", "Appendix"] { state.toggleFold(blockId: headingId(blocks, title)) }
        let version = state.version
        let builds = state.presentationBuilds
        let mac = blocks.first { label($0) == "mac text" }!.id
        XCTAssertTrue(state.reveal(blockId: mac))
        XCTAssertEqual(state.version, version + 1, "one change for the whole chain")
        XCTAssertEqual(state.presentationBuilds, builds + 1, "one rebuild for the whole chain")
        XCTAssertEqual(folded(state, blocks), ["Use", "Appendix"], "Guide, Install and Mac hid it; Use and Appendix did not")
        XCTAssertTrue(shown(state, blocks).contains("mac text"))

        // A heading as the target (Contents, a link): its ancestors unfold,
        // its own fold stays.
        var heading = installed(blocks)
        heading.toggleFold(blockId: headingId(blocks, "Guide"))
        heading.toggleFold(blockId: headingId(blocks, "Install"))
        XCTAssertTrue(heading.reveal(blockId: headingId(blocks, "Install")))
        XCTAssertEqual(folded(heading, blocks), ["Install"])
        XCTAssertFalse(heading.reveal(blockId: headingId(blocks, "Install")), "already shown: no change")
        XCTAssertFalse(heading.reveal(blockId: blocks[0].id), "before the first heading nothing hides")
    }

    func testRevealOpensTheDetailsAndUnfoldsTheSectionAroundAMatchInOneChange() {
        let blocks = parse("## A\n\n<details>\n<summary>S</summary>\n\ndeep\n</details>\n\n## B")
        var state = installed(blocks)
        state.toggleFold(blockId: headingId(blocks, "A"))
        XCTAssertEqual(shown(state, blocks), ["A", "B"])
        let version = state.version
        XCTAssertTrue(state.reveal(blockId: blocks.first { label($0) == "deep" }!.id))
        XCTAssertEqual(state.version, version + 1)
        XCTAssertEqual(shown(state, blocks), ["A", "S", "deep", "B"])
    }

    // MARK: - How a fold reaches the list

    /// A fold and an unfold in one update keep the count with other rows:
    /// the list must reinstall, never refresh over stale rows.
    func testAFoldAndAnUnfoldWithTheSameCountReinstall() {
        let blocks = parse("## A\n\na\n\n## B\n\nb")
        var state = installed(blocks)
        state.toggleFold(blockId: headingId(blocks, "A"))
        let before = state.presentation!.blocks
        state.toggleFold(blockId: headingId(blocks, "A"))
        state.toggleFold(blockId: headingId(blocks, "B"))
        let after = state.presentation!.blocks
        XCTAssertEqual(before.count, after.count, "fixture: the same number of rows")
        XCTAssertEqual(BlockListUpdate.decide(contentChanged: false, widthChanged: false, countChanged: false,
                                              rowStateChanged: true, drawingChanged: false,
                                              sameRowIds: { before.elementsEqual(after) { $0.id == $1.id } }),
                       .install(.otherRows))
    }

    /// The reader's top row inside a section that gets folded stays on the
    /// folded heading, at its top (`BlockListUpdate.restoredAnchor`); a row
    /// above the heading stays where it was.
    func testATopRowHiddenByAFoldLandsOnItsHeading() {
        let blocks = parse(Self.outline)
        var state = installed(blocks)
        let before = blocks
        state.toggleFold(blockId: headingId(blocks, "Install"))
        let after = state.presentation!.blocks
        let rows = Dictionary(uniqueKeysWithValues: after.enumerated().map { ($1.id, $0) })
        func restored(_ row: Int) -> (row: Int, offset: CGFloat, match: BlockListUpdate.AnchorMatch) {
            BlockListUpdate.restoredAnchor(row: row, offset: 12, rows: .otherRows, previousCount: before.count,
                                           newCount: after.count, previousId: { before.indices.contains($0) ? before[$0].id : nil },
                                           newRow: { rows[$0] }, byContent: { 0 })
        }
        let inside = restored(6)  // "mac text"
        XCTAssertEqual(label(after[inside.row]), "Install")
        XCTAssertEqual(inside.offset, 0)
        XCTAssertEqual(inside.match, .hidingSummary)
        let above = restored(2)  // "guide text"
        XCTAssertEqual(label(after[above.row]), "guide text")
        XCTAssertEqual(above.offset, 12)
        XCTAssertEqual(above.match, .blockId)
    }

    /// A height report measured in the rows before a fold and delivered
    /// after it still finds its block (by id, never through the new rows).
    func testAReportFindsItsBlockByIdAcrossAFold() {
        let blocks = parse(Self.outline)
        var state = installed(blocks)
        XCTAssertEqual(label(blocks[7]), "Use")
        XCTAssertEqual(state.documentRow(ofReportedBlock: blocks[7].id, listRow: 7), 7,
                       "never folded: the list's row is the parse's")
        state.toggleFold(blockId: headingId(blocks, "Install"))
        XCTAssertEqual(state.presentation.map { label(blocks[$0.documentRow(7)]) }, "appendix text",
                       "the current rows name another block at row 7")
        XCTAssertEqual(state.documentRow(ofReportedBlock: blocks[7].id, listRow: 7), 7,
                       "Use, measured as row 7 before the fold: still Use's row")
        XCTAssertEqual(state.documentRow(ofReportedBlock: "nothing", listRow: 3), -1)
    }

    // MARK: - What reads what

    /// Select All + Copy takes the rows the list shows; section copy and
    /// search read every block, folded or not (print, PDF and Copy Markdown
    /// read the document's text and never see the presentation at all).
    func testSelectAllCopiesWhatIsShownSectionCopyAndSearchReadEverything() {
        let markdown = "## A\n\nshown text\n\n## B\n\nfolded words\n\n### C\n\nmore folded words"
        let blocks = parse(markdown)
        var state = installed(blocks)
        state.toggleFold(blockId: headingId(blocks, "B"))
        let rows = state.presentation!.blocks
        func text(_ block: MarkdownBlock) -> NSAttributedString? {
            switch block.content {
            case .text(let attributed):
                return BlockTextConverter.makeNSAttributedString(from: attributed, hasInlineMath: false,
                                                                 theme: theme, fontScale: 1, math: .none)
            case .heading(let level, let title, _):
                return NSAttributedString(MarkdownRenderer(theme: theme, fontScale: 1).renderHeader(title, level: level))
            default:
                return nil
            }
        }
        let all = DocumentSelection.selectAll(rowCount: rows.count) { text(rows[$0])?.length ?? 1 }!
        let copied = DocumentCopyBuilder.build(SelectionRows.pieces(of: all, blocks: rows, text: text,
                                                                    table: { _ in nil })).plain
        XCTAssertEqual(copied, "A\n\nshown text\n\nB")

        let entries = ToCEntry.entries(of: blocks)
        XCTAssertEqual(SectionExtractor.extractSection(from: markdown, entry: entries[1], blocks: blocks),
                       "## B\n\nfolded words\n\n### C\n\nmore folded words")
        XCTAssertEqual(DocumentSearch.computeMatches(in: blocks, term: "folded").matchBlockIds.count, 2,
                       "search counts in a folded section; reveal shows a match when it is focused")
    }

    // MARK: - The chevron and the hint (overlays, no layout)

    /// The chevron lives in the row's leading gutter, never over the column
    /// the title wraps in; the hint fits the copy button's slot. Both are
    /// centred on the middle of the title's first-line capitals — checked
    /// against the ink of a capital H in every heading font, at 100 % and
    /// 150 % (the font's cap height is the input, the glyph's ink the
    /// witness).
    func testTheChevronSitsInTheGutterOnTheTitlesCapitals() {
        typealias Fold = BlockLayout.Heading.Fold
        XCTAssertGreaterThanOrEqual(Fold.hitLeading, -BlockLayout.Document.contentHorizontalPadding,
                                    "inside the row's leading padding")
        XCTAssertLessThanOrEqual(Fold.hitLeading + Fold.hitWidth, 0, "never over the title")
        // A small square around the glyph : most of the
        // margin beside a heading stays free for a selection drag; the
        // glyph keeps its place (centre half the gutter before the title).
        XCTAssertLessThanOrEqual(Fold.hitWidth, 18)
        XCTAssertLessThanOrEqual(Fold.hitHeight, 18)
        XCTAssertGreaterThanOrEqual(min(Fold.hitWidth, Fold.hitHeight), Fold.glyphSize + 4)
        XCTAssertEqual(Fold.hitLeading + Fold.hitWidth / 2, -BlockLayout.Document.contentHorizontalPadding / 2)
        XCTAssertLessThanOrEqual(Fold.hintWidth, BlockLayout.Heading.copyButtonWidth)
        XCTAssertLessThanOrEqual(Fold.hintHeight, BlockLayout.Heading.copyButtonHeight)
        for scale in [CGFloat(1), 1.5] {
            let renderer = MarkdownRenderer(theme: theme, fontScale: scale)
            for level in 1...6 {
                let font = renderer.headerAppKitFont(level: level)
                let baseline = BlockLayout.Heading.titleFirstBaseline(font: font)
                let geometry = BlockLayout.Heading.titleGeometry(titleFirstBaseline: baseline)
                let centre = Fold.centreY(titleTopInset: geometry.titleTopInset, titleFirstBaseline: baseline,
                                          capHeight: font.capHeight)
                var glyph = CGGlyph(0)
                var character = UniChar(("H" as Character).asciiValue!)
                XCTAssertTrue(CTFontGetGlyphsForCharacters(font as CTFont, &character, &glyph, 1))
                let ink = font.boundingRect(forCGGlyph: glyph)
                let inkMiddle = geometry.titleTopInset + baseline - (ink.minY + ink.maxY) / 2
                XCTAssertEqual(centre, inkMiddle, accuracy: 0.5, "H\(level) at \(scale)")
            }
        }
    }

    // MARK: - Containers, keys, the top inset band

    /// A section ends with its heading's own container, and a heading
    /// inside a box nested in a section does not end it: a box is folded
    /// (and copied) whole or not at all.
    func testASectionEndsWithItsContainerAndKeepsANestedBoxWhole() {
        // (a) A heading inside a box does not take what follows the box.
        let a = parse("<details open>\n<summary>Box</summary>\n\n## Inside\n\ninside text\n</details>\n\nafter the box\n\n## Next\n\nnext text")
        XCTAssertEqual(a.map(label), ["Box", "Inside", "inside text", "after the box", "Next", "next text"])
        var stateA = installed(a)
        stateA.toggleFold(blockId: headingId(a, "Inside"))
        XCTAssertEqual(shown(stateA, a), ["Box", "Inside", "after the box", "Next", "next text"])
        stateA.toggle(0)
        XCTAssertEqual(shown(stateA, a), ["Box", "after the box", "Next", "next text"],
                       "closing the box hides only the box")

        // (b) Folding the answer in the first box leaves the second box alone.
        let b = parse("## FAQ\n\n<details>\n<summary>One</summary>\n\n### Answer\n\nfirst\n</details>\n\n<details>\n<summary>Two</summary>\n\n### Answer\n\nsecond\n</details>")
        var stateB = installed(b)
        stateB.toggle(0)
        let firstAnswer = b.firstIndex { label($0) == "Answer" }!
        stateB.toggleFold(blockId: b[firstAnswer].id)
        XCTAssertEqual(shown(stateB, b), ["FAQ", "One", "Answer", "Two"])

        // (c) A heading inside a box within a section does not end it: the
        // box goes with the section, summary and body together.
        let c = parse("## Setup\n\nsetup text\n\n<details open>\n<summary>More</summary>\n\n## Advanced options\n\nadvanced\n</details>\n\nstill setup\n\n## Use\n\nuse")
        var stateC = installed(c)
        stateC.toggleFold(blockId: headingId(c, "Setup"))
        XCTAssertEqual(shown(stateC, c), ["Setup", "Use", "use"])
        stateC.toggleFold(blockId: headingId(c, "Setup"))
        stateC.toggleFold(blockId: headingId(c, "Advanced options"))
        XCTAssertEqual(shown(stateC, c), ["Setup", "setup text", "More", "Advanced options", "still setup", "Use", "use"])
    }

    /// Section copy cuts the SAME section as the fold, from the parser's
    /// lines: a heading inside a box copies up to the box's closing tag
    /// (never the tag, never what follows the box), a section holding a box
    /// copies it whole. Container tags in a copy are always balanced.
    func testSectionCopyCutsAtTheSameBoundsAndKeepsContainerTagsBalanced() {
        func copy(_ markdown: String, _ title: String) -> String? {
            let blocks = parse(markdown)
            let entry = ToCEntry.entries(of: blocks).first { $0.title == title }!
            return SectionExtractor.extractSection(from: markdown, entry: entry, blocks: blocks)
        }
        func balanced(_ text: String) -> Bool {
            text.components(separatedBy: "<details").count == text.components(separatedBy: "</details>").count
        }
        let a = "<details open>\n<summary>Box</summary>\n\n## Inside\n\ninside text\n</details>\n\nafter the box\n\n## Next\n\nnext text"
        XCTAssertEqual(copy(a, "Inside"), "## Inside\n\ninside text")
        let c = "## Setup\n\nsetup text\n\n<details open>\n<summary>More</summary>\n\n## Advanced options\n\nadvanced\n</details>\n\nstill setup\n\n## Use\n\nuse"
        XCTAssertEqual(copy(c, "Setup"),
                       "## Setup\n\nsetup text\n\n<details open>\n<summary>More</summary>\n\n## Advanced options\n\nadvanced\n</details>\n\nstill setup")
        XCTAssertEqual(copy(c, "Advanced options"), "## Advanced options\n\nadvanced")
        let b = "## FAQ\n\n<details>\n<summary>One</summary>\n\n### Answer\n\nfirst\n</details>\n\n<details>\n<summary>Two</summary>\n\n### Answer\n\nsecond\n</details>"
        XCTAssertEqual(copy(b, "Answer"), "### Answer\n\nfirst")
        // A box never closed runs to the end, as the text does.
        XCTAssertEqual(copy("<details>\n<summary>S</summary>\n\n## Open\n\nto the end", "Open"), "## Open\n\nto the end")
        for (text, titles) in [(a, ["Inside", "Next"]), (b, ["FAQ", "Answer"]), (c, ["Setup", "Advanced options", "Use"])] {
            for title in titles { XCTAssertTrue(balanced(copy(text, title) ?? "x"), "\(title): balanced tags") }
        }
        // Each section's copy and fold end at the same block.
        let blocks = parse(c)
        for section in SectionBounds.sections(of: blocks) where section.end < blocks.count {
            XCTAssertEqual(section.endLine.map { $0 >= blocks[section.end - 1].sourceLine }, true)
        }
    }

    /// The key is the title as written: no title is rendered when a section
    /// is folded. Two titles that render to the same text are two keys, and
    /// the first fold of a parse costs a few times one scan of the blocks,
    /// not one inline pass per heading (rendering every title cost about
    /// 100 times a scan here).
    func testAFoldIsKeyedByTheTitleAsWrittenAndRendersNothing() {
        let blocks = parse("## **A**\n\none\n\n## A\n\ntwo")
        var state = installed(blocks)
        state.toggleFold(blockId: blocks[0].id)
        XCTAssertEqual(folded(state, blocks), ["**A**"])
        XCTAssertEqual(Array(state.folds.folded.keys), [HeadingFolds.key(level: 2, title: "**A**", ordinal: 0).key])

        var text = ""
        for index in 0..<2_000 {
            text += "## Step **\(index)** with `code`, a [link](https://example.com/\(index)) and $x_\(index)$\n\nbody \(index)\n\n"
        }
        let many = parse(text)
        func firstFold() {
            var folds = HeadingFolds()
            folds.install(blocks: many, contentVersion: 1)
            folds.toggle(blockId: many[0].id, blocks: many)
        }
        func scan() { _ = SectionBounds.sections(of: many) }
        firstFold()
        scan()
        func best(_ work: () -> Void) -> Double {
            (0..<3).map { _ in CostScaling.cpuCost { for _ in 0..<5 { work() } } }.min()!
        }
        var ratio = Double.infinity
        for _ in 0..<3 where ratio > 12 { ratio = best(firstFold) / max(best(scan), 1e-9) }
        XCTAssertLessThanOrEqual(ratio, 12, "the first fold costs \(ratio) scans of the blocks")
    }

    /// Repeated titles are told apart by their ordinal; a heading with the
    /// same level and title added above a folded one would move the fold to
    /// its neighbour, so the fold is dropped instead (the safe failure). An
    /// edit elsewhere keeps it.
    func testATitleRepeatedAboveUnfoldsInsteadOfMovingTheFold() {
        let before = parse("## Example\n\none\n\n## Example\n\ntwo")
        var state = installed(before)
        state.toggleFold(blockId: SectionBounds.sections(of: before)[1].blockId)
        XCTAssertEqual(shown(state, before), ["Example", "one", "Example"])

        let elsewhere = parse("Intro.\n\n## Example\n\none\n\n## Example\n\ntwo")
        state.install(blocks: elsewhere, contentVersion: 2, table: table(elsewhere.count), rhythm: [], fontScale: 1)
        XCTAssertEqual(shown(state, elsewhere), ["Intro.", "Example", "one", "Example"], "an edit elsewhere keeps it")

        let inserted = parse("## Example\n\nzero\n\n## Example\n\none\n\n## Example\n\ntwo")
        state.install(blocks: inserted, contentVersion: 3, table: table(inserted.count), rhythm: [], fontScale: 1)
        XCTAssertEqual(shown(state, inserted), ["Example", "zero", "Example", "one", "Example", "two"],
                       "neither one nor two hidden: the fold could no longer say which heading it was")
        XCTAssertTrue(state.folds.folded.isEmpty)
    }

    /// A heading clicked while it sits in the list's top inset band, above
    /// the row the scroll anchor is read from: the fold hides that row, and
    /// the heading takes the anchor WHERE IT IS on screen — the reader's
    /// offset grows by the distance from the heading's top to the hidden
    /// row's — instead of dropping to the content top.
    func testAHeadingInTheTopInsetBandStaysPutWhenItFoldsTheTopRow() {
        let blocks = parse(Self.outline)
        var state = installed(blocks)
        state.toggleFold(blockId: headingId(blocks, "Install"))
        let after = state.presentation!.blocks
        let rows = Dictionary(uniqueKeysWithValues: after.enumerated().map { ($1.id, $0) })
        // The previous layout: Install's block 300...330, "install text"
        // (the anchor's row) from 340; the content top 6 pt into it (346),
        // the 24 pt inset above it on screen from 322: the heading's lower
        // part shows in the band, its top is 46 pt above the content top.
        let spans: [Int: ClosedRange<CGFloat>] = [3: 300...330, 4: 340...360]
        let previous = BlockListUpdate.PreviousLayout(blockSpan: { spans[$0] }, topInset: 24)
        let restored = BlockListUpdate.restoredAnchor(
            row: 4, offset: 6, rows: .otherRows, previousCount: blocks.count, newCount: after.count,
            previousId: { blocks.indices.contains($0) ? blocks[$0].id : nil }, newRow: { rows[$0] },
            previous: previous, byContent: { 0 })
        XCTAssertEqual(label(after[restored.row]), "Install")
        XCTAssertEqual(restored.offset, 46, "the heading's top stays 46 pt above the content top")
        XCTAssertEqual(restored.match, .hidingSummary)
        // Without the previous layout (never captured): the heading's top.
        let unknown = BlockListUpdate.restoredAnchor(
            row: 4, offset: 6, rows: .otherRows, previousCount: blocks.count, newCount: after.count,
            previousId: { blocks.indices.contains($0) ? blocks[$0].id : nil }, newRow: { rows[$0] }, byContent: { 0 })
        XCTAssertEqual(unknown.offset, 0)
        // A row that stays shown keeps its own offset: no layout is asked.
        let kept = BlockListUpdate.restoredAnchor(
            row: 2, offset: 6, rows: .otherRows, previousCount: blocks.count, newCount: after.count,
            previousId: { blocks.indices.contains($0) ? blocks[$0].id : nil }, newRow: { rows[$0] },
            previous: BlockListUpdate.PreviousLayout(blockSpan: { _ in XCTFail("asked"); return nil }, topInset: 24),
            byContent: { 0 })
        XCTAssertEqual(kept.offset, 6)
    }
}

// MARK: - Pictures split out of an HTML heading (#68 T4)

extension HeadingFoldTests {
    /// The pictures an HTML heading's leading images are split into stand
    /// above it on its own source line: folding the section BEFORE that
    /// heading leaves them, as section copy does.
    func testFoldingTheSectionBeforeAPictureHeadingLeavesItsPictures() {
        let blocks = parse("## Prev\n\ntext\n\n<h1><img src=\"logo.png\"> Name</h1>\n\nbody")
        XCTAssertEqual(blocks.count, 5, blocks.map(label).joined(separator: "|"))
        XCTAssertEqual(SectionBounds.sections(of: blocks).map(\.body), [1..<2, 4..<5])
        let nested = parse("# Top\n\n## Prev\n\ntext\n\n<h1 align=\"center\">\n  <img src=\"logo.png\" width=\"120\"><br>\n  Name\n</h1>\n\nbody")
        XCTAssertEqual(SectionBounds.sections(of: nested).map(\.body), [1..<3, 2..<3, 5..<6])
    }
}
