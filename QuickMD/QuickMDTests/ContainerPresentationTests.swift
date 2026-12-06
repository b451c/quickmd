import XCTest
import AppKit
import SwiftUI

/// `<details>` on the view side (`ContainerPresentation.swift`): what the
/// list shows, the reader's choices across re-parses, how a toggle reaches
/// the list (rows, scroll anchor, selection), the cost of deep nesting and
/// the summary row's metrics.
///
/// Negative controls (each checked by breaking the code on purpose and
/// seeing the named test fail):
/// - a height report rebuilding the presentation → `testThePresentationIsBuiltOncePerChangeNeverPerRead`;
/// - the update rule ignoring the row ids → `testATogglePairWithTheSameCountReinstalls`;
/// - keys made of the positional id → `testTheReadersChoiceFollowsItsCaptionAcrossAContainerAddedAbove`;
/// - no carry for an edited caption → `testEditingACaptionKeepsTheReadersChoice`;
/// - a positional carry without the shape check → `testACaptionEditWithAnInsertionOrRemovalCarriesNothingByPosition`;
/// - … without the kind or the parent check → `testAPositionalCarryNeedsTheSameKindAndParent`;
/// - a report mapped through the current rows → `testAReportFindsItsBlockByIdAcrossAToggle`;
/// - `restoredAnchor` without its `.otherRows` branch → `testTheAnchorDecisionOfAnInstall`;
/// - `afterInstall` without its `.otherRows` branch → `testTheSelectionDecisionOfAnInstall`;
/// - a selection always cleared on a toggle → `testASelectionIsCarriedAcrossAToggleAbove`;
/// - the per-body (quadratic) container tagging → `testTenThousandNestedDetailsCostLinearTime`;
/// - an unrounded control column → `testTheCaptionWrapsAtTheColumnLessAWholePointControl`;
/// - the label from the rendered characters → `testTheControlIsLabelledWithTheCaptionsTextNotItsFormulaSource`.
///
/// Not reachable from here: `MarkdownView` (not in the test target) reading
/// `DocumentContainers.presentation` instead of building one per body, and
/// the coordinator / selection controller CALLING the tested decisions.
final class ContainerPresentationTests: XCTestCase {

    private let theme = MarkdownTheme.cached(for: .light)

    private func parse(_ markdown: String, fontScale: CGFloat = 1) -> [MarkdownBlock] {
        MarkdownBlockParser(theme: theme, fontScale: fontScale).parse(markdown)
    }

    private func plainText(_ block: MarkdownBlock) -> String? {
        if case .text(let attr) = block.content {
            return String(attr.characters).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return nil
    }

    private func table(_ count: Int, width: CGFloat = 500) -> BlockHeightTable {
        BlockHeightTable(heights: (0..<count).map { CGFloat(10 + $0) }, kinds: Array(repeating: .exact, count: count),
                         contentWidth: width, spacingAbove: (0..<count).map { $0 == 0 ? 0 : 7 })
    }

    private func installed(_ blocks: [MarkdownBlock], version: Int = 1,
                           into state: inout DocumentContainers) {
        state.install(blocks: blocks, contentVersion: version, table: table(blocks.count), rhythm: [], fontScale: 1)
    }

    private func shownTexts(_ state: DocumentContainers) -> [String] {
        (state.presentation?.blocks ?? []).map { plainText($0) ?? "<\($0.id)>" }
    }

    private static let oneSection = "intro\n\n<details>\n<summary>A</summary>\n\na body\n</details>\n\nmiddle\n\nend"

    // MARK: - V1: built once per change

    func testThePresentationIsBuiltOncePerChangeNeverPerRead() {
        let blocks = parse(Self.oneSection)
        var state = DocumentContainers()
        installed(blocks, into: &state)
        XCTAssertEqual(state.presentationBuilds, 1)
        for _ in 0..<100 { XCTAssertEqual(state.presentation?.blocks.count, 4) }
        XCTAssertEqual(state.presentationBuilds, 1, "reading the presentation builds nothing")

        state.replaceHeight(99, atDocumentRow: 3)
        XCTAssertEqual(state.presentationBuilds, 1, "a height report patches it")
        XCTAssertEqual(state.presentation?.table.heights[2], 99, "the report reached the shown row of document row 3")

        state.toggle(0)
        XCTAssertEqual(state.presentationBuilds, 2, "a toggle builds once")
        XCTAssertEqual(shownTexts(state), ["intro", "A", "a body", "middle", "end"])
        XCTAssertEqual(state.presentation?.table.heights[3], 99, "the reported height survives the rebuild")

        state.install(blocks: blocks, contentVersion: 1, table: table(blocks.count, width: 300), rhythm: [],
                      fontScale: 1)
        XCTAssertEqual(state.presentationBuilds, 3, "a re-measure builds once")
        XCTAssertEqual(state.presentation?.blocks.count, 5, "the reader's toggle holds across a re-measure")
    }

    func testADocumentWithoutContainersBuildsAndKeepsNothing() {
        var state = DocumentContainers()
        installed(parse("# Title\n\ntext\n\n- item"), into: &state)
        XCTAssertNil(state.presentation)
        XCTAssertFalse(state.hasContainers)
        XCTAssertEqual(state.presentationBuilds, 0)
        state.toggle(0)
        XCTAssertFalse(state.reveal(blockId: "text-1"))
        state.replaceHeight(40, atDocumentRow: 1)
        XCTAssertEqual(state.version, 0)
        XCTAssertEqual(state.presentationBuilds, 0)
    }

    /// The list's rows come from ONE set of hidden rows, whatever filled it:
    /// rows hidden by another source (heading folding, later) are cut out
    /// exactly like a closed container's, and the sources join by union.
    func testTheRowsComeFromOneHiddenSetWhateverFilledIt() {
        let blocks = parse(Self.oneSection)
        XCTAssertEqual(blocks.map { plainText($0) }, ["intro", "A", "a body", "middle", "end"])
        let containerRows = DocumentContainers.hiddenRows(of: blocks, isOpen: { $0.kind.isOpenByDefault })
        XCTAssertEqual(containerRows, IndexSet(integer: 2))
        let otherSource = IndexSet(integersIn: 3..<5)
        let shown = RowPresentation(blocks: blocks, table: table(blocks.count), rhythm: [], fontScale: 1,
                                    hidden: containerRows.union(otherSource))
        XCTAssertEqual(shown.blocks.map { plainText($0) }, ["intro", "A"])
        XCTAssertEqual((0..<2).map(shown.documentRow), [0, 1])
        XCTAssertNil(shown.shownRow(ofDocumentRow: 3))
        XCTAssertEqual(shown.table.heights, [10, 11])
    }

    func testNestedClosedContainersHideOneRange() {
        let blocks = parse("<details>\n<summary>O</summary>\n\nx\n\n<details open>\n<summary>I</summary>\n\ny\n</details>\n</details>\n\nz")
        XCTAssertEqual(DocumentContainers.hiddenRows(of: blocks, isOpen: { $0.kind.isOpenByDefault }),
                       IndexSet(integersIn: 1..<4), "x, the inner summary and its body: one run")
        XCTAssertEqual(DocumentContainers.hiddenRows(of: blocks, isOpen: { _ in true }), IndexSet())
    }

    // MARK: - V2: how a toggle reaches the list

    /// Two sections, one open: toggling both in one update keeps the count.
    func testATogglePairWithTheSameCountReinstalls() {
        let blocks = parse("<details>\n<summary>A</summary>\n\na\n</details>\n\n<details open>\n<summary>B</summary>\n\nb\n</details>")
        var state = DocumentContainers()
        installed(blocks, into: &state)
        let before = state.presentation?.blocks ?? []
        state.toggle(0)
        state.toggle(1)
        let after = state.presentation?.blocks ?? []
        XCTAssertEqual(before.count, after.count, "fixture: the same number of rows")
        XCTAssertNotEqual(before.map(\.id), after.map(\.id))
        let update = BlockListUpdate.decide(contentChanged: false, widthChanged: false, countChanged: false,
                                            rowStateChanged: true, drawingChanged: false,
                                            sameRowIds: { before.elementsEqual(after) { $0.id == $1.id } })
        XCTAssertEqual(update, .install(.otherRows), "other rows: never a refresh over stale rows")
    }

    func testTheUpdateRule() {
        func decide(content: Bool = false, width: Bool = false, count: Bool = false, rowState: Bool = false,
                    drawing: Bool = false, sameIds: Bool = true) -> BlockListUpdate {
            BlockListUpdate.decide(contentChanged: content, widthChanged: width, countChanged: count,
                                   rowStateChanged: rowState, drawingChanged: drawing, sameRowIds: { sameIds })
        }
        XCTAssertEqual(decide(content: true, width: true, count: true, rowState: true), .install(.newContent))
        XCTAssertEqual(decide(width: true), .install(.sameRows))
        XCTAssertEqual(decide(count: true), .install(.otherRows))
        XCTAssertEqual(decide(width: true, rowState: true, sameIds: false), .install(.otherRows))
        XCTAssertEqual(decide(rowState: true), .refresh, "a toggle that showed or hid nothing redraws")
        XCTAssertEqual(decide(drawing: true), .refresh)
        XCTAssertEqual(decide(), .none)
    }

    func testRowIdsAreComparedOnlyAfterAToggle() {
        var compared = 0
        for (rowState, count) in [(false, false), (true, true), (false, true)] {
            _ = BlockListUpdate.decide(contentChanged: false, widthChanged: true, countChanged: count,
                                       rowStateChanged: rowState, drawingChanged: true,
                                       sameRowIds: { compared += 1; return true })
        }
        XCTAssertEqual(compared, 0, "no comparison without a toggle, none when the count already differs")
    }

    func testTheAnchorStaysOnItsBlockWhenASectionAboveOpens() {
        let blocks = parse(Self.oneSection)
        var state = DocumentContainers()
        installed(blocks, into: &state)
        let before = state.presentation?.blocks ?? []
        XCTAssertEqual(before.map { plainText($0) }, ["intro", "A", "middle", "end"])
        state.toggle(0)
        let after = state.presentation?.blocks ?? []
        let rows = Dictionary(uniqueKeysWithValues: after.enumerated().map { ($1.id, $0) })
        let carried = BlockListUpdate.carriedAnchor(fromRow: 2, previousId: { before[$0].id }, newRow: { rows[$0] })
        XCTAssertEqual(carried?.row, 3)
        XCTAssertEqual(carried?.isSameBlock, true)
        XCTAssertEqual(carried.map { plainText(after[$0.row]) }, "middle")
        // Above the toggled summary nothing moves: the same rows, same order.
        XCTAssertEqual(after.prefix(2).map(\.id), before.prefix(2).map(\.id))
    }

    /// A height report measured in the rows the list showed before a toggle
    /// and delivered after it still finds its block.
    func testAReportFindsItsBlockByIdAcrossAToggle() {
        let blocks = parse(Self.oneSection)
        var state = DocumentContainers()
        installed(blocks, into: &state)
        let before = state.presentation?.blocks ?? []
        XCTAssertEqual(plainText(before[2]), "middle")
        state.toggle(0)
        XCTAssertEqual(state.presentation?.documentRow(2), 2, "the current rows name another block there")
        XCTAssertEqual(state.documentRow(ofReportedBlock: before[2].id, listRow: 2), 3, "middle's parse row")
        XCTAssertEqual(state.documentRow(ofReportedBlock: "no-such-block", listRow: 2), -1)
        var plain = DocumentContainers()
        installed(parse("a\n\nb"), into: &plain)
        XCTAssertEqual(plain.documentRow(ofReportedBlock: "anything", listRow: 1), 1,
                       "without containers the list's row is the parse's")
    }

    /// `Coordinator.restore`'s decision: a toggle follows the block, never
    /// the index (a toggle pair keeps the count with other rows).
    func testTheAnchorDecisionOfAnInstall() {
        let before = ["intro", "summary A", "summary B", "b"]
        let after = ["intro", "summary A", "a", "summary B"]
        let rows = Dictionary(uniqueKeysWithValues: after.enumerated().map { ($1, $0) })
        func restored(_ row: Int, _ kind: BlockListUpdate.Rows, newCount: Int = 4)
            -> (row: Int, offset: CGFloat, match: BlockListUpdate.AnchorMatch) {
            BlockListUpdate.restoredAnchor(row: row, offset: 5, rows: kind, previousCount: 4, newCount: newCount,
                                           previousId: { before.indices.contains($0) ? before[$0] : nil },
                                           newRow: { rows[$0] }, byContent: { 1 })
        }
        let sameBlock = restored(2, .otherRows)
        XCTAssertEqual([sameBlock.row], [3], "summary B moved down one row")
        XCTAssertEqual(sameBlock.offset, 5)
        XCTAssertEqual(sameBlock.match, .blockId)
        let hidden = restored(3, .otherRows)
        XCTAssertEqual([hidden.row], [3], "b is hidden: summary B, which hides it")
        XCTAssertEqual(hidden.offset, 0)
        XCTAssertEqual(hidden.match, .hidingSummary)
        XCTAssertEqual(restored(2, .sameRows).match, .index)
        XCTAssertEqual(restored(2, .sameRows).row, 2)
        XCTAssertEqual(restored(2, .newContent, newCount: 6).match, .content)
        XCTAssertEqual(restored(2, .newContent, newCount: 6).row, 1)
    }

    func testAHiddenAnchorMovesToTheSummaryThatHidesIt() {
        let blocks = parse("<details open>\n<summary>O</summary>\n\nx\n\n<details open>\n<summary>I</summary>\n\ny\n</details>\n</details>\n\nz")
        var state = DocumentContainers()
        installed(blocks, into: &state)
        let before = state.presentation?.blocks ?? []
        XCTAssertEqual(before.map { plainText($0) }, ["O", "x", "I", "y", "z"])
        state.toggle(0)
        let after = state.presentation?.blocks ?? []
        XCTAssertEqual(after.map { plainText($0) }, ["O", "z"])
        let rows = Dictionary(uniqueKeysWithValues: after.enumerated().map { ($1.id, $0) })
        let carried = BlockListUpdate.carriedAnchor(fromRow: 3, previousId: { before[$0].id }, newRow: { rows[$0] })
        XCTAssertEqual(carried?.row, 0, "the outer summary, which hides the inner one too")
        XCTAssertEqual(carried?.isSameBlock, false)
    }

    // MARK: - V3: the reader's choices survive edits elsewhere

    func testTheReadersChoiceFollowsItsCaptionAcrossAContainerAddedAbove() {
        let two = "<details>\n<summary>A</summary>\n\na\n</details>\n\n<details>\n<summary>B</summary>\n\nb\n</details>"
        var state = DocumentContainers()
        installed(parse(two), into: &state)
        state.toggle(1)
        XCTAssertEqual(shownTexts(state), ["A", "B", "b"])

        // Auto-reload / typing side by side: a new section above B.
        let three = parse("<details>\n<summary>New</summary>\n\nn\n</details>\n\n" + two)
        installed(three, version: 2, into: &state)
        XCTAssertEqual(shownTexts(state), ["New", "A", "B", "b"], "B stays open, the new one opens closed")
    }

    func testChoicesOfVanishedContainersAreDropped() {
        let two = parse("<details>\n<summary>A</summary>\n\na\n</details>\n\n<details>\n<summary>B</summary>\n\nb\n</details>")
        var state = DocumentContainers()
        installed(two, into: &state)
        state.toggle(1)
        installed(parse("<details>\n<summary>A</summary>\n\na\n</details>"), version: 2, into: &state)
        installed(two, version: 3, into: &state)
        XCTAssertEqual(shownTexts(state), ["A", "B"], "B's choice went with B: it is back at its default")
    }

    /// Side by side, letter by letter, or an editor's save: the section the
    /// reader opened stays open while its caption is edited.
    func testEditingACaptionKeepsTheReadersChoice() {
        func document(_ caption: String) -> String {
            "intro\n\n<details>\n<summary>\(caption)</summary>\n\nbody\n</details>\n\n<details>\n<summary>Other</summary>\n\no\n</details>"
        }
        var state = DocumentContainers()
        installed(parse(document("Install")), into: &state)
        state.toggle(0)
        XCTAssertEqual(shownTexts(state), ["intro", "Install", "body", "Other"])
        var version = 1
        for caption in ["Install s", "Install st", "Install ste", "Install step", "Install steps", "Steps"] {
            version += 1
            installed(parse(document(caption)), version: version, into: &state)
            XCTAssertEqual(shownTexts(state), ["intro", caption, "body", "Other"], "while typing \"\(caption)\"")
        }
        // An insertion above still follows the key, not the position.
        version += 1
        installed(parse("<details>\n<summary>New</summary>\n\nn\n</details>\n\n" + document("Steps")),
                  version: version, into: &state)
        XCTAssertEqual(shownTexts(state), ["New", "intro", "Steps", "body", "Other"])
    }

    /// A parse that edits a caption AND adds or removes a section (an
    /// external save after several edits) carries nothing by position: the
    /// position names another section then.
    func testACaptionEditWithAnInsertionOrRemovalCarriesNothingByPosition() {
        func section(_ caption: String, open: Bool = false) -> String {
            "<details\(open ? " open" : "")>\n<summary>\(caption)</summary>\n\n\(caption.lowercased()) body\n</details>\n\n"
        }
        // Inserted above + edited: "New" must not inherit A's choice.
        var state = DocumentContainers()
        installed(parse(section("A")), into: &state)
        state.toggle(0)
        XCTAssertEqual(shownTexts(state), ["A", "a body"])
        installed(parse(section("New") + section("A2")), version: 2, into: &state)
        XCTAssertEqual(shownTexts(state), ["New", "A2"], "both follow their tags")
        // Removed + edited: B2 must not inherit the removed A's choice.
        var removal = DocumentContainers()
        installed(parse(section("A") + section("B")), into: &removal)
        removal.toggle(0)
        XCTAssertEqual(shownTexts(removal), ["A", "a body", "B"])
        installed(parse(section("B2")), version: 2, into: &removal)
        XCTAssertEqual(shownTexts(removal), ["B2"])
        // An `open` attribute is still the fallback of a dropped choice.
        installed(parse(section("B3", open: true)), version: 3, into: &removal)
        XCTAssertEqual(shownTexts(removal), ["B3", "b3 body"])
    }

    /// The same count but another kind or another parent at the position:
    /// not the same section edited in place.
    func testAPositionalCarryNeedsTheSameKindAndParent() {
        var state = DocumentContainers()
        installed(parse("<details>\n<summary>A</summary>\n\na\n</details>\n\n<details>\n<summary>B</summary>\n\nb\n</details>"),
                  into: &state)
        state.toggle(1)
        XCTAssertEqual(shownTexts(state), ["A", "B", "b"])
        // B renamed and moved inside A: container 1 now has a parent.
        installed(parse("<details open>\n<summary>A</summary>\n\na\n\n<details>\n<summary>B2</summary>\n\nb\n</details>\n</details>"),
                  version: 2, into: &state)
        XCTAssertEqual(shownTexts(state), ["A", "a", "B2"], "B2 follows its tag")
        // The reader's explicit "open" (closed, then opened again) on an
        // `open` section; the save renames it and drops `open`.
        var kind = DocumentContainers()
        installed(parse("<details open>\n<summary>A</summary>\n\na\n</details>"), into: &kind)
        kind.toggle(0)
        kind.toggle(0)
        XCTAssertEqual(shownTexts(kind), ["A", "a"])
        installed(parse("<details>\n<summary>A2</summary>\n\na\n</details>"), version: 2, into: &kind)
        XCTAssertEqual(shownTexts(kind), ["A2"], "another kind at the position: the tag decides")
    }

    /// The accepted limits of caption + ordinal keys, pinned so a change to
    /// them is a decision: equal captions are told apart only by their order.
    func testEqualCaptionsAreToldApartOnlyByTheirOrdinal() {
        func answers(_ captions: [String]) -> String {
            captions.map { "<details>\n<summary>\($0)</summary>\n\n\($0) body\n</details>\n\n" }.joined()
        }
        // Renaming the FIRST of two "Answer"s moves its choice to the second.
        var rename = DocumentContainers()
        installed(parse(answers(["Answer", "Answer"])), into: &rename)
        rename.toggle(0)
        XCTAssertEqual(shownTexts(rename), ["Answer", "Answer body", "Answer"])
        installed(parse(answers(["Question", "Answer"])), version: 2, into: &rename)
        XCTAssertEqual(shownTexts(rename), ["Question", "Answer", "Answer body"])
        // Three "Answer"s, the third open, a fourth inserted above the first:
        // the old second opens instead.
        var insert = DocumentContainers()
        installed(parse(answers(["Answer", "Answer", "Answer"]).replacingOccurrences(of: "Answer body", with: "x")),
                  into: &insert)
        insert.toggle(2)
        XCTAssertEqual(shownTexts(insert), ["Answer", "Answer", "Answer", "x"])
        let four = answers(["Answer", "Answer", "Answer", "Answer"])
        installed(parse(four.replacingOccurrences(of: "Answer body", with: "x")), version: 2, into: &insert)
        XCTAssertEqual(shownTexts(insert), ["Answer", "Answer", "Answer", "x", "Answer"])
    }

    func testKeysAreCaptionsWithOrdinalsAndIdsStayPositional() {
        let blocks = parse("<details>\n<summary>Same</summary>\n</details>\n\n<details>\n<summary>Same</summary>\n</details>\n\n<details>\n</details>")
        let containers = blocks.compactMap(\.opensContainer)
        XCTAssertEqual(containers.map(\.id), [0, 1, 2])
        XCTAssertEqual(containers.map(\.key), [HTMLContainer.key(caption: "Same", ordinal: 0),
                                               HTMLContainer.key(caption: "Same", ordinal: 1),
                                               HTMLContainer.key(caption: "Details", ordinal: 0)])
        XCTAssertNotEqual(HTMLContainer.key(caption: "1:a", ordinal: 0), HTMLContainer.key(caption: "a", ordinal: 1))
    }

    // MARK: - V4: a toggle keeps the selection

    func testASelectionIsCarriedAcrossAToggleAbove() {
        let blocks = parse(Self.oneSection)
        var state = DocumentContainers()
        installed(blocks, into: &state)
        let before = state.presentation?.blocks ?? []
        state.toggle(0)
        let after = state.presentation?.blocks ?? []
        let rows = Dictionary(uniqueKeysWithValues: after.enumerated().map { ($1.id, $0) })
        // "middle" (from offset 3) to "end" (to offset 2), below the section.
        let selection = DocumentSelection(anchor: SelectionPoint(row: 2, offset: 3),
                                          focus: SelectionPoint(row: 3, offset: 2))
        XCTAssertEqual(selection.carried(previousId: { before[$0].id }, newRow: { rows[$0] }),
                       DocumentSelection(anchor: SelectionPoint(row: 3, offset: 3),
                                         focus: SelectionPoint(row: 4, offset: 2)))
        // Across the summary: the opened body joins the selection.
        let across = DocumentSelection(anchor: SelectionPoint(row: 3, offset: 1),
                                       focus: SelectionPoint(row: 0, offset: 1))
        XCTAssertEqual(across.carried(previousId: { before[$0].id }, newRow: { rows[$0] }),
                       DocumentSelection(anchor: SelectionPoint(row: 4, offset: 1),
                                         focus: SelectionPoint(row: 0, offset: 1)))
        // The point a click on the caption parked.
        let parked = DocumentSelection(collapsedAt: SelectionPoint(row: 1, offset: 0))
        XCTAssertEqual(parked.carried(previousId: { before[$0].id }, newRow: { rows[$0] }), parked)
    }

    /// `SelectionController.install`'s decision.
    func testTheSelectionDecisionOfAnInstall() {
        let selection = DocumentSelection(anchor: SelectionPoint(row: 1, offset: 0),
                                          focus: SelectionPoint(row: 1, offset: 2))
        let before = ["a", "b", "c"]
        let rows = ["a": 0, "x": 1, "b": 2, "c": 3]
        func decide(sameParse: Bool, _ kind: BlockListUpdate.Rows, sameCount: Bool = false,
                    _ current: DocumentSelection? = selection) -> DocumentSelection.AfterInstall {
            DocumentSelection.afterInstall(current, sameParse: sameParse, rows: kind, sameCount: sameCount,
                                           previousId: { before.indices.contains($0) ? before[$0] : nil },
                                           newRow: { rows[$0] })
        }
        XCTAssertEqual(decide(sameParse: true, .sameRows, sameCount: true), .unchanged, "a width-only reinstall")
        XCTAssertEqual(decide(sameParse: true, .otherRows),
                       .replaced(DocumentSelection(anchor: SelectionPoint(row: 2, offset: 0),
                                                   focus: SelectionPoint(row: 2, offset: 2))),
                       "a toggle carries it to b's new row")
        XCTAssertEqual(decide(sameParse: true, .otherRows, sameCount: true),
                       .replaced(DocumentSelection(anchor: SelectionPoint(row: 2, offset: 0),
                                                   focus: SelectionPoint(row: 2, offset: 2))),
                       "also when the count stayed")
        XCTAssertEqual(decide(sameParse: false, .newContent, sameCount: true), .replaced(nil), "a new parse")
        XCTAssertEqual(decide(sameParse: true, .otherRows, nil), .replaced(nil), "nothing to carry: lengths go")
    }

    func testASelectionPartlyHiddenByAToggleIsCleared() {
        let blocks = parse(Self.oneSection)
        var state = DocumentContainers()
        installed(blocks, into: &state)
        state.toggle(0)
        let before = state.presentation?.blocks ?? []
        XCTAssertEqual(before.count, 5)
        state.toggle(0)
        let after = state.presentation?.blocks ?? []
        let rows = Dictionary(uniqueKeysWithValues: after.enumerated().map { ($1.id, $0) })
        for selection in [
            // From the summary across the body to "middle".
            DocumentSelection(anchor: SelectionPoint(row: 1, offset: 0), focus: SelectionPoint(row: 3, offset: 2)),
            // Inside the body.
            DocumentSelection(anchor: SelectionPoint(row: 2, offset: 0), focus: SelectionPoint(row: 2, offset: 4)),
        ] {
            XCTAssertNil(selection.carried(previousId: { before[$0].id }, newRow: { rows[$0] }))
        }
    }

    // MARK: - V5: nesting costs one number per block

    func testABlockStoresItsInnermostContainerAndContainersTheirParent() {
        let blocks = parse("<details>\n<summary>O</summary>\n\n<details>\n<summary>I</summary>\n\ndeep\n</details>\n\nouter\n</details>")
        XCTAssertEqual(blocks.map { plainText($0) }, ["O", "I", "deep", "outer"])
        XCTAssertEqual(blocks.map(\.container), [nil, 0, 1, 0])
        XCTAssertEqual(blocks.compactMap(\.opensContainer).map(\.parent), [nil, 0])
    }

    func testRevealOpensEveryContainerAroundABlock() {
        let blocks = parse("<details>\n<summary>O</summary>\n\n<details>\n<summary>I</summary>\n\ndeep\n</details>\n</details>\n\nafter")
        var state = DocumentContainers()
        installed(blocks, into: &state)
        XCTAssertEqual(shownTexts(state), ["O", "after"])
        XCTAssertTrue(state.reveal(blockId: blocks[2].id))
        XCTAssertEqual(shownTexts(state), ["O", "I", "deep", "after"])
        XCTAssertEqual(state.version, 1, "one change for the whole chain")
        XCTAssertEqual(state.presentationBuilds, 2, "one rebuild for the whole chain")
        XCTAssertFalse(state.reveal(blockId: blocks[2].id), "already shown")
    }

    /// 10 000 unclosed `<details>` (100 KB): the parse, the presentation and
    /// a reveal of the deepest block stay linear in the count.
    func testTenThousandNestedDetailsCostLinearTime() {
        func work(_ count: Int) -> (text: String, table: BlockHeightTable, deepest: String) {
            let text = String(repeating: "<details>\n", count: count)
            let sample = parse(text)
            return (text, table(sample.count), sample[sample.count - 1].id)
        }
        func run(_ input: (text: String, table: BlockHeightTable, deepest: String)) -> DocumentContainers {
            let blocks = parse(input.text)
            var state = DocumentContainers()
            state.install(blocks: blocks, contentVersion: 1, table: input.table, rhythm: [], fontScale: 1)
            state.reveal(blockId: input.deepest)
            return state
        }
        // What the timed work does, at the full size.
        let full = run(work(10_000))
        XCTAssertEqual(full.containers.count, 10_000)
        XCTAssertEqual(full.presentation?.blocks.count, 10_000, "the reveal opened the whole chain")
        XCTAssertEqual(full.containers.last?.parent, 9_998)

        let cost = CostScaling.compare(small: 1_250, limit: 24) { count in
            let input = work(count)
            return { _ = run(input) }
        }
        XCTAssertLessThan(cost.ratio, 24, cost.description)
    }

    // MARK: - V6: the summary row's metrics

    func testTheCaptionWrapsAtTheColumnLessAWholePointControl() throws {
        typealias Summary = BlockLayout.ContainerSummary
        let caption = String(repeating: "A caption long enough to wrap several times ", count: 12)
        let width: CGFloat = 400
        for scale: CGFloat in [0.5, 1, 1.1, 1.25, 1.75] {
            let control = Summary.controlColumnWidth(contentWidth: width, fontScale: scale)
            XCTAssertEqual(control, control.rounded(), "whole points at \(scale)")
            XCTAssertEqual(control, (Summary.controlWidth * scale).rounded(), "at \(scale)")
            XCTAssertEqual(Summary.textWidth(contentWidth: width, fontScale: scale), width - control, "at \(scale)")
            let blocks = parse("<details>\n<summary>\(caption)</summary>\n</details>", fontScale: scale)
            let measured = BlockHeightMeasurer.measure(blocks: blocks, theme: theme, fontScale: scale,
                                                       contentWidth: width, heightSeeds: [:], math: nil)
            let ns = try XCTUnwrap(measured.converted[blocks[0].id])
            XCTAssertEqual(measured.table.heights[0],
                           BlockHeightMeasurer.textInk(text: ns, width: width - control).height, "at \(scale)")
        }
        XCTAssertEqual(Summary.controlColumnWidth(contentWidth: 20, fontScale: 1), 10, "at most half the column")
    }

    /// A body font whose line box is much taller than its capitals — the
    /// box's middle at least 1.5 pt (at 14 pt) below the capitals' middle,
    /// where the triangle centred on the box sat visibly below the caption
    /// (round 6) — that resolves as the body family and has the captions'
    /// letters. Found by METRICS among the installed families, never by
    /// name (constraint 28); nil when the machine has none.
    private func themeWithTallLineBox() -> MarkdownTheme? {
        typealias Summary = BlockLayout.ContainerSummary
        let letters = CharacterSet(charactersIn: "PlainBoldcaptionH")
        for family in NSFontManager.shared.availableFontFamilies.sorted() {
            guard let candidate = NSFontManager.shared.font(withFamily: family, traits: [], weight: 5, size: 14),
                  candidate.coveredCharacterSet.isSuperset(of: letters),
                  Summary.plainLine(candidate).height / 2 - Summary.capitalsMiddle(candidate) >= 1.5 else { continue }
            let custom = theme.resolvingFonts(defaults: DocumentFonts(body: family))
            let font = custom.fonts.appKit(size: BlockLayout.Spacing.bodySize)
            guard font.familyName == family,
                  Summary.plainLine(font).height / 2 - Summary.capitalsMiddle(font) >= 1.5 else { continue }
            return custom
        }
        return nil
    }

    /// Where the caption's text view puts its first line's capitals: the
    /// row's own text view class, set up as the rows set it up
    /// (`configureForSelfSizing`), at the caption's wrap width — the first
    /// baseline less half the tallest cap height among the first line's
    /// fonts, below the text's top.
    private func capitals(of ns: NSAttributedString, width: CGFloat) throws -> (middle: CGFloat, capHeight: CGFloat) {
        let textView = DocumentCellTextView(frame: NSRect(x: 0, y: 0, width: width, height: 10))
        textView.configureForSelfSizing()
        textView.textStorage?.setAttributedString(ns)
        let layoutManager = try XCTUnwrap(textView.layoutManager)
        let container = try XCTUnwrap(textView.textContainer)
        layoutManager.ensureLayout(for: container)
        var firstLine = NSRange()
        let fragment = layoutManager.lineFragmentRect(forGlyphAt: 0, effectiveRange: &firstLine)
        let baseline = fragment.minY + layoutManager.location(forGlyphAt: 0).y
        var capHeight: CGFloat = 0
        let characters = layoutManager.characterRange(forGlyphRange: firstLine, actualGlyphRange: nil)
        ns.enumerateAttribute(.font, in: characters) { value, _, _ in
            if let font = value as? NSFont { capHeight = max(capHeight, font.capHeight) }
        }
        return (baseline - capHeight / 2, capHeight)
    }

    /// The ROLE (round 6): the triangle's centre is the middle of the
    /// capitals of the caption's first line, as the caption's text view lays
    /// them out — before the row is measured and after, plain or bold, at
    /// 50 to 175 % — and a first line whose text sits lower moves it as
    /// much. The hit area keeps its place: one plain line box from `drop`.
    /// A bold first word, whose capitals are a fraction taller, moves
    /// nothing (only down), so there it is within half that difference.
    private func assertTheControlSitsOnTheCapitals(_ theme: MarkdownTheme, _ kind: String) throws {
        typealias Summary = BlockLayout.ContainerSummary
        for scale: CGFloat in [0.5, 1, 1.25, 1.5, 1.75] {
            let font = theme.fonts.appKit(size: BlockLayout.Spacing.bodySize * scale)
            var plainInkTop: CGFloat?
            for caption in ["Plain caption", "<b>Bold</b> caption"] {
                let blocks = MarkdownBlockParser(theme: theme, fontScale: scale)
                    .parse("<details>\n<summary>\(caption)</summary>\n</details>")
                let measured = BlockHeightMeasurer.measure(blocks: blocks, theme: theme, fontScale: scale,
                                                           contentWidth: 400, heightSeeds: [:], math: nil)
                let ns = try XCTUnwrap(measured.converted[blocks[0].id])
                let caps = try capitals(of: ns, width: Summary.textWidth(contentWidth: 400, fontScale: scale))
                let inkTop = measured.rhythm[0].edges.inkAbove
                plainInkTop = plainInkTop ?? inkTop
                XCTAssertEqual(Summary.controlCentreY(firstLineInkTop: inkTop, font: font), caps.middle,
                               accuracy: max(0, caps.capHeight - font.capHeight) / 2 + 0.01,
                               "\(caption), \(kind), at \(scale): the middle of the first line's capitals")
                XCTAssertEqual(Summary.drop(firstLineInkTop: inkTop, font: font), 0, accuracy: 0.01,
                               "\(caption), \(kind), at \(scale): the hit area where it always was")
            }
            let caps = Summary.controlCentreY(firstLineInkTop: plainInkTop, font: font)
            XCTAssertEqual(Summary.controlCentreY(firstLineInkTop: nil, font: font), caps, accuracy: 0.01,
                           "\(kind), at \(scale): before the row is measured")
            XCTAssertEqual(Summary.controlCentreY(firstLineInkTop: (plainInkTop ?? 0) + 6, font: font), caps + 6,
                           accuracy: 0.01, "text 6 pt lower, \(kind), at \(scale): the control too")
            XCTAssertEqual(Summary.drop(firstLineInkTop: (plainInkTop ?? 0) + 6, font: font), 6, accuracy: 0.01)
            // The triangle is drawn off the hit area's middle by the difference.
            XCTAssertEqual(Summary.plainLine(font).height / 2 + Summary.glyphOffset(font), caps, accuracy: 0.01)
        }
    }

    func testTheControlSitsOnTheFirstLinesCapitalsInTheSystemFont() throws {
        // How far that is from the line box's middle (where it sat before
        // round 6) depends on the system font's metrics, so on the OS: not
        // pinned (constraint 28).
        try assertTheControlSitsOnTheCapitals(theme, "system font")
    }

    func testTheControlSitsOnTheFirstLinesCapitalsInAFontWithATallLineBox() throws {
        guard let tall = themeWithTallLineBox() else {
            throw XCTSkip("no installed font has a line box much taller than its capitals")
        }
        try assertTheControlSitsOnTheCapitals(tall, "a line box much taller than the capitals")
    }

    /// Print draws the marker by the same rule: its centre on the middle of
    /// the caption's first-line capitals (`printedMarkerBaseline`), checked
    /// on the drawn pixels of the very view print draws
    /// (`PrintedContainerSummary`; print hands it `PrintableMath.text`, which
    /// is these lines for a caption without formulas: its `Text` in the
    /// window's line box) — the marker's ink against a caption of capitals
    /// only — in the system font and in a font with a tall line box.
    @MainActor
    func testThePrintedMarkerSitsOnTheCaptionsCapitals() throws {
        var themes: [(MarkdownTheme, String)] = [(theme, "system font")]
        if let tall = themeWithTallLineBox() { themes.append((tall, "a tall line box")) }
        for (theme, kind) in themes {
            let blocks = MarkdownBlockParser(theme: theme).parse("<details>\n<summary>HHHH</summary>\n</details>")
            guard case .text(let rendered) = blocks[0].content else { return XCTFail("\(kind): no summary row") }
            let view = PrintedContainerSummary(
                caption: PrintedLines(HTMLBlockSyntax.removingToggleLinks(rendered)),
                captionFont: PrintedContainerSummary.captionFont(
                    of: rendered, fallback: theme.fonts.appKit(size: BlockLayout.Spacing.bodySize)),
                color: .black)
                .frame(width: 200, alignment: .leading)
                .background(Color.white)
            let renderer = ImageRenderer(content: view)
            let scale: CGFloat = 4
            renderer.scale = scale
            let image = try XCTUnwrap(renderer.cgImage)
            let bitmap = NSBitmapImageRep(cgImage: image)
            let column = Int(BlockLayout.ContainerSummary.controlWidth(fontScale: 1) * scale)
            /// The middle of the dark rows of the columns `columns`, in points.
            func inkMiddle(_ columns: Range<Int>) -> CGFloat? {
                var rows: [Int] = []
                for y in 0..<image.height {
                    if columns.contains(where: { x in
                        guard let color = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB) else { return false }
                        return color.brightnessComponent < 0.5
                    }) { rows.append(y) }
                }
                guard let top = rows.first, let bottom = rows.last else { return nil }
                return CGFloat(top + bottom + 1) / 2 / scale
            }
            let marker = try XCTUnwrap(inkMiddle(0..<column), "\(kind): a marker is drawn")
            let capitals = try XCTUnwrap(inkMiddle(column..<image.width), "\(kind): a caption is drawn")
            XCTAssertEqual(marker, capitals, accuracy: 0.5, "\(kind): the marker on the capitals' middle")
        }
    }

    /// The control's accessibility label is what the caption's view shows,
    /// formulas left out — never the `$…$` source the rendered string keeps.
    func testTheControlIsLabelledWithTheCaptionsTextNotItsFormulaSource() {
        let blocks = parse("<details>\n<summary>Energy $E = mc^2$ explained</summary>\n</details>")
        guard case .text(let rendered) = blocks[0].content else { return XCTFail("fixture: no summary row") }
        XCTAssertTrue(String(rendered.characters).contains("$E = mc^2$"), "fixture: the source is in the string")
        XCTAssertEqual(DocumentContainers.spokenCaption(shown: nil, rendered: rendered, fallback: "Details"),
                       "Energy explained", "before the row is measured")
        let typesetting = MathRendering(inlineImage: { _, _, _ in NSImage(size: NSSize(width: 30, height: 12)) },
                                        displayHeight: { _, _, _ in 40 }, typesets: { _ in true })
        let shown = BlockTextConverter.makeNSAttributedString(from: rendered, hasInlineMath: true, theme: theme,
                                                              fontScale: 1, math: typesetting)
        XCTAssertTrue(shown.string.contains("\u{FFFC}"), "fixture: the formula is an attachment")
        XCTAssertEqual(DocumentContainers.spokenCaption(shown: shown, rendered: rendered, fallback: "Details"),
                       "Energy explained", "the measured string")
        XCTAssertEqual(DocumentContainers.spokenCaption(shown: nil, rendered: AttributedString(" "), fallback: "Details"),
                       "Details")
    }

    func testASubstitutedFormulaStaysInItsContainer() {
        let refusing = MathRendering(inlineImage: { _, _, _ in nil }, displayHeight: { _, _, _ in 40 },
                                     typesets: { _ in false })
        let parsed = parse("<details>\n<summary>S</summary>\n\n$$\n\\not\\le\n$$\n</details>\n\n- item\n\n  $$\n  x\n  $$")
        let blocks = refusing.substitutingUntypesettableMath(in: parsed)
        XCTAssertTrue(blocks.contains { $0.substitutesFormula }, "fixture: a formula was substituted")
        XCTAssertEqual(blocks.map(\.container), parsed.map(\.container), "a closed section keeps hiding it")
        XCTAssertEqual(blocks.map(\.listIndent), parsed.map(\.listIndent))
        XCTAssertEqual(blocks.map(\.joinsPrevious), parsed.map(\.joinsPrevious))
        XCTAssertEqual(blocks.map(\.isFrontMatter), parsed.map(\.isFrontMatter))
    }
}
