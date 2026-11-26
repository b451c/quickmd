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
/// - ids made at every install → `testIdsAreMadeOnlyWhileSomethingIsFolded`;
/// - the chevron centred a whole cap height above the baseline →
///   `testTheChevronSitsInTheGutterOnTheTitlesCapitals`.
///
/// What only the window shows (no view is in the test target): the chevron
/// under the pointer and always while folded, the hint, the click. The
/// board probe draws them through the app's own views; with nothing folded
/// and no pointer the rows are pixel-identical to 1.16.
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
        let sections = HeadingFolds.sections(of: blocks)
        XCTAssertEqual(sections.map { label(blocks[$0.row]) }, ["Guide", "Install", "Mac", "Use", "Appendix"])
        XCTAssertEqual(sections.map(\.body), [2..<9, 4..<7, 6..<7, 8..<9, 10..<11],
                       "H1 to the next H1; H2 over its H3 to the next H2; the last to the end")
        // The same boundaries section copy cuts from the same headings.
        let text = Self.outline
        let entries = ToCEntry.entries(of: blocks)
        let install = SectionExtractor.extractSection(from: text, entry: entries[1], headings: entries)!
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
        let sections = HeadingFolds.sections(of: blocks)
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

    func testRepeatedTitlesAreToldApartAsGitHubDoes() {
        let blocks = parse("## Notes\n\none\n\n## Notes\n\ntwo\n\n## Notes\n\nthree")
        let ids = HeadingFolds.anchorIds(of: blocks)
        XCTAssertEqual(HeadingFolds.sections(of: blocks).map { ids[$0.blockId] }, ["notes", "notes-1", "notes-2"])
        var state = installed(blocks)
        state.toggleFold(blockId: HeadingFolds.sections(of: blocks)[1].blockId)
        XCTAssertEqual(state.folds.folded, ["notes-1"])
        XCTAssertEqual(shown(state, blocks), ["Notes", "one", "Notes", "Notes", "three"])
    }

    func testEditingATitleUnfoldsItAndOnlyLiveKeysAreKept() {
        let blocks = parse("## Install\n\ntext\n\n## Use\n\nmore")
        var state = installed(blocks)
        state.toggleFold(blockId: headingId(blocks, "Install"))
        state.toggleFold(blockId: headingId(blocks, "Use"))
        XCTAssertEqual(state.folds.folded, ["install", "use"])
        let edited = parse("## Installing\n\ntext\n\n## Use\n\nmore")
        state.install(blocks: edited, contentVersion: 2, table: table(edited.count), rhythm: [], fontScale: 1)
        XCTAssertEqual(state.folds.folded, ["use"], "the edited title's fold is dropped: it unfolds")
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

    func testIdsAreMadeOnlyWhileSomethingIsFolded() {
        let blocks = parse(Self.outline)
        var folds = HeadingFolds()
        var asked = 0
        let ids: ([MarkdownBlock]) -> [String: String] = { asked += 1; return HeadingFolds.anchorIds(of: $0) }
        folds.install(blocks: blocks, contentVersion: 1, anchorIds: ids)
        folds.install(blocks: blocks, contentVersion: 2, anchorIds: ids)
        XCTAssertEqual(asked, 0, "a reader who never folds pays no inline pass")
        folds.toggle(blockId: headingId(blocks, "Use"), blocks: blocks, anchorIds: ids)
        folds.toggle(blockId: headingId(blocks, "Mac"), blocks: blocks, anchorIds: ids)
        XCTAssertEqual(asked, 1, "once per parse")
        folds.install(blocks: blocks, contentVersion: 3, anchorIds: ids)
        XCTAssertEqual(asked, 2)
        folds.install(blocks: blocks, contentVersion: 3, anchorIds: ids)
        XCTAssertEqual(asked, 2, "the same parse measured again asks nothing")
        #if DEBUG
        XCTAssertEqual(folds.keyBuilds, 2)
        #endif
    }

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
        XCTAssertEqual(state.folds.folded, ["use", "appendix"], "Guide, Install and Mac hid it; Use and Appendix did not")
        XCTAssertTrue(shown(state, blocks).contains("mac text"))

        // A heading as the target (Contents, a link): its ancestors unfold,
        // its own fold stays.
        var heading = installed(blocks)
        heading.toggleFold(blockId: headingId(blocks, "Guide"))
        heading.toggleFold(blockId: headingId(blocks, "Install"))
        XCTAssertTrue(heading.reveal(blockId: headingId(blocks, "Install")))
        XCTAssertEqual(heading.folds.folded, ["install"])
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
        XCTAssertEqual(SectionExtractor.extractSection(from: markdown, entry: entries[1], headings: entries),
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
}
