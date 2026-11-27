import XCTest
import AppKit
import SwiftUI

/// Places and Go ▸ Back / Forward (`NavigationPlaces.swift`, v1.17 T2a/T2b):
/// the one rule that finds a place again (`AnchorResolver`, shared with the
/// list's anchor restore), the history of one tab's jumps
/// (`NavigationHistory`: push, back, forward, cut, cap, the same-block rule,
/// what survives a re-parse), the menu state, and the proof that a place is
/// asked for only when a jump is recorded — never per scroll.
///
/// Negative controls (each checked by breaking the code on purpose and
/// seeing the named test fail):
/// - Back landing on the top of the block it left (offset 0) →
///   `testBackLandsWhereTheReaderWasAndForwardWhereTheJumpWent`;
/// - Forward landing where the reader was before Back (a browser's saved
///   position, not the jump's target) → the same test;
/// - the offset kept in points after the block's height changed (zoom,
///   width) → `testAfterAZoomBackLandsOnTheSameLineOfATallBlock`;
/// - an offset in the space above a block scaled by the block's height
///   (217adbe's rule) → `testInTheSpaceAboveABlockBackKeepsItsShareOfThatSpace`;
/// - that space's share not scaled at all → the same test (the zoom part);
/// - a share put in points of the estimate at a report (or a landing that
///   hands points instead of the share) →
///   `testAShareOfABlockWhoseHeightIsAnEstimateWaitsForItsRealHeight`;
/// - no cut after Back → `testANewJumpAfterBackCutsTheJumpsAhead`;
/// - the cap keeping the OLDEST jumps → `testTheNewestFiftyJumpsAreKept`;
/// - no "would not move the reader" rule →
///   `testAJumpThatWouldNotMoveTheReaderAddsNothing`;
/// - the first draft's rule (the same block whatever the offset) →
///   `testALinkToTheTopFromDeepInsideTheFirstBlockIsAJump`;
/// - an unresolvable place landed on the last block (the list's own fallback)
///   instead of dropped → `testAPlaceTheDocumentNoLongerHasIsDroppedNotLandedElsewhere`;
/// - the first row with the content instead of the nearest →
///   `testTheNearestRowWithTheContentWinsOverTheFirst`;
/// - the hint not looked at first (the scan from row 0) →
///   `testTheHintIsOneLookWhateverTheDocumentsSize`;
/// - a scan that does not stop once no row can be nearer →
///   `testTheScanStopsOnceNoRowCanBeNearer`;
/// - the place asked for before the target is known to be in the parse, or
///   by Back / Forward → `testThePlaceIsAskedOnlyByRecordingAJump`;
/// - Back left on while Source Edit is active side by side →
///   `testBackAndForwardAreOffWhileSourceEditIsActive`;
/// - Back left on under the picture preview →
///   `testBackAndForwardAreOffWhileThePreviewCoversTheDocument`;
/// - the place provider held strongly, or a closure carrying the view's
///   `documentRow` into the handle (cac1107) →
///   `testTheDocumentsStateGoesWhenItsWindowGoes`.
///
/// What only the window shows (no view is in the test target): the menu and
/// its keys with native tabs open (⇧⌘[ / ⇧⌘] stay AppKit's tab switching), a
/// non-US layout, the glide, the coordinator reading the place from its
/// geometry.
/// A list that answers a fixed place and counts the questions.
private final class FakeList: PlaceProvider {
    var reading: NavigationPlace?
    private(set) var asked = 0
    init(_ reading: NavigationPlace?) { self.reading = reading }
    func currentPlace() -> NavigationPlace? {
        asked += 1
        return reading
    }
}

/// Stands for a parse a document view keeps in `@State`.
private final class StandInParse {
    let rows = ["b": 7]
}

/// Stands for `VirtualBlockList`: its coordinator answers the place through
/// a closure of the view that hosts it, wired as `updateNSView` does.
private struct StandInList: NSViewRepresentable {
    let position: DocumentReadingPosition
    let documentRow: (String, Int) -> Int

    final class Coordinator: PlaceProvider {
        var documentRow: (String, Int) -> Int = { _, row in row }
        func currentPlace() -> NavigationPlace? {
            NavigationPlace(sourceLine: 0, signature: "t|b", rowHint: documentRow("b", 0), offset: 0)
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator() }
    func makeNSView(context: Context) -> NSView { NSView() }
    func updateNSView(_ nsView: NSView, context: Context) {
        context.coordinator.documentRow = documentRow
        position.placeProvider = context.coordinator
    }
}

/// Stands for `MarkdownView`: the handle and the parse in `@State`, and a
/// closure over that state handed to the list.
private struct StandInDocument: View {
    @State private var position: DocumentReadingPosition
    @State private var parse: StandInParse

    init(position: DocumentReadingPosition, parse: StandInParse) {
        _position = State(initialValue: position)
        _parse = State(initialValue: parse)
    }

    var body: some View {
        StandInList(position: position, documentRow: { id, row in parse.rows[id] ?? row })
            .frame(width: 100, height: 100)
    }
}

final class NavigationPlacesTests: XCTestCase {

    private let theme = MarkdownTheme.cached(for: .light)

    private func parse(_ markdown: String, fontScale: CGFloat = 1,
                       theme: MarkdownTheme? = nil) -> [MarkdownBlock] {
        MarkdownBlockParser(theme: theme ?? self.theme, fontScale: fontScale).parse(markdown)
    }

    /// What a row shows, in a word: a heading's title, a paragraph's text.
    private func label(_ block: MarkdownBlock) -> String {
        switch block.content {
        case .heading(_, let title, _): return title
        case .text(let attr): return String(attr.characters).trimmingCharacters(in: .whitespacesAndNewlines)
        default: return "<\(block.id)>"
        }
    }

    private func rows(_ label: String, in blocks: [MarkdownBlock]) -> [Int] {
        blocks.indices.filter { self.label(blocks[$0]) == label }
    }

    private func row(_ label: String, in blocks: [MarkdownBlock], file: StaticString = #filePath,
                     line: UInt = #line) -> Int {
        guard let row = rows(label, in: blocks).first else {
            XCTFail("no row \"\(label)\" in \(blocks.map(self.label))", file: file, line: line)
            return 0
        }
        return row
    }

    private func place(_ label: String, in blocks: [MarkdownBlock], offset: CGFloat = 0,
                       file: StaticString = #filePath, line: UInt = #line) -> NavigationPlace {
        let row = row(label, in: blocks, file: file, line: line)
        return NavigationPlace(block: blocks[row], row: row, offset: offset)
    }

    private static let rule = String(repeating: "\u{2500}", count: 32)

    private let document = """
        # Guide

        Intro paragraph.

        ## Install

        Step one of the install.

        ---

        ## Use

        Same words.

        ---

        Same words.

        ## Reference

        The last paragraph of the reference.
        """

    func testTheFixtureIsOneRowPerBlock() {
        XCTAssertEqual(parse(document).map(label),
                       ["Guide", "Intro paragraph.", "Install", "Step one of the install.", Self.rule, "Use",
                        "Same words.", Self.rule, "Same words.", "Reference", "The last paragraph of the reference."])
    }

    // MARK: - Back and Forward

    func testBackLandsWhereTheReaderWasAndForwardWhereTheJumpWent() {
        let blocks = parse(document)
        var history = NavigationHistory()
        XCTAssertFalse(history.canGoBack)
        XCTAssertFalse(history.canGoForward)
        XCTAssertTrue(history.record(from: place("Step one of the install.", in: blocks, offset: 37),
                                     to: place("Reference", in: blocks)))
        XCTAssertTrue(history.canGoBack)
        XCTAssertFalse(history.canGoForward)

        // Back: the block the reader was reading AND how far into it.
        XCTAssertEqual(history.go(.back, in: blocks),
                       .init(row: row("Step one of the install.", in: blocks), offset: 37))
        XCTAssertFalse(history.canGoBack)
        XCTAssertTrue(history.canGoForward)
        // Forward: the jump's target, at its top, as the jump put it.
        XCTAssertEqual(history.go(.forward, in: blocks), .init(row: row("Reference", in: blocks), offset: 0))
        XCTAssertTrue(history.canGoBack)
        XCTAssertFalse(history.canGoForward)
    }

    func testBackAndForwardWalkTheJumpsInOrder() {
        let blocks = parse(document)
        var history = NavigationHistory()
        // Guide → Install; scrolled on to Step one → Use; scrolled to the
        // second "Same words." → Reference.
        history.record(from: place("Guide", in: blocks, offset: 3), to: place("Install", in: blocks))
        history.record(from: place("Step one of the install.", in: blocks, offset: 5), to: place("Use", in: blocks))
        let secondSame = rows("Same words.", in: blocks)[1]
        history.record(from: NavigationPlace(block: blocks[secondSame], row: secondSame, offset: 8),
                       to: place("Reference", in: blocks))

        XCTAssertEqual(history.go(.back, in: blocks), .init(row: secondSame, offset: 8))
        XCTAssertEqual(history.go(.back, in: blocks), .init(row: row("Step one of the install.", in: blocks), offset: 5))
        XCTAssertEqual(history.go(.back, in: blocks), .init(row: row("Guide", in: blocks), offset: 3))
        XCTAssertNil(history.go(.back, in: blocks))
        XCTAssertEqual(history.jumps.count, 3, "an end reached drops nothing")

        XCTAssertEqual(history.go(.forward, in: blocks), .init(row: row("Install", in: blocks), offset: 0))
        XCTAssertEqual(history.go(.forward, in: blocks), .init(row: row("Use", in: blocks), offset: 0))
        XCTAssertEqual(history.go(.forward, in: blocks), .init(row: row("Reference", in: blocks), offset: 0))
        XCTAssertNil(history.go(.forward, in: blocks))
        XCTAssertEqual(history.jumps.count, 3)
    }

    func testANewJumpAfterBackCutsTheJumpsAhead() {
        let blocks = parse(document)
        var history = NavigationHistory()
        history.record(from: place("Guide", in: blocks), to: place("Install", in: blocks))
        history.record(from: place("Install", in: blocks), to: place("Use", in: blocks))
        history.record(from: place("Use", in: blocks), to: place("Reference", in: blocks))
        _ = history.go(.back, in: blocks)
        _ = history.go(.back, in: blocks)
        XCTAssertTrue(history.canGoForward)

        // Back at Install, the reader clicks Reference: the two jumps that
        // were ahead are gone, as in a browser.
        XCTAssertTrue(history.record(from: place("Install", in: blocks, offset: 2), to: place("Reference", in: blocks)))
        XCTAssertFalse(history.canGoForward)
        XCTAssertEqual(history.jumps.map(\.to.rowHint), [row("Install", in: blocks), row("Reference", in: blocks)])
        XCTAssertEqual(history.go(.back, in: blocks), .init(row: row("Install", in: blocks), offset: 2))
        XCTAssertEqual(history.go(.back, in: blocks), .init(row: row("Guide", in: blocks), offset: 0))
        XCTAssertNil(history.go(.back, in: blocks))
    }

    func testTheNewestFiftyJumpsAreKept() {
        let blocks = parse(document)
        var history = NavigationHistory()
        let from = row("Intro paragraph.", in: blocks)
        // 60 jumps from the intro (offset = which jump) to the reference.
        for jump in 0..<60 {
            history.record(from: NavigationPlace(block: blocks[from], row: from, offset: CGFloat(jump)),
                           to: place("Reference", in: blocks))
        }
        XCTAssertEqual(NavigationHistory.capacity, 50)
        XCTAssertEqual(history.jumps.count, 50)
        var offsets: [CGFloat] = []
        while let landing = history.go(.back, in: blocks) { offsets.append(landing.offset) }
        XCTAssertEqual(offsets, (10..<60).reversed().map { CGFloat($0) }, "the ten oldest went")
    }

    func testAJumpThatWouldNotMoveTheReaderAddsNothing() {
        let blocks = parse(document)
        var history = NavigationHistory()
        let line = NavigationHistory.oneLine(fontScale: 1)
        XCTAssertEqual(line, 17.5)
        // The Install heading at the top (the content top in the space above
        // it, or a few points into it) and Install clicked in Contents.
        XCTAssertFalse(history.record(from: place("Install", in: blocks, offset: -12), to: place("Install", in: blocks)))
        XCTAssertFalse(history.record(from: place("Install", in: blocks, offset: 10), to: place("Install", in: blocks)))
        XCTAssertFalse(history.record(from: place("Install", in: blocks, offset: line), to: place("Install", in: blocks)))
        XCTAssertEqual(history, NavigationHistory())
        // Further than a line into it: the jump moves the reader.
        XCTAssertTrue(history.record(from: place("Install", in: blocks, offset: line + 1), to: place("Install", in: blocks)))
        history = NavigationHistory()
        // At 200 % a line is twice as tall.
        XCTAssertFalse(history.record(from: place("Install", in: blocks, offset: 30), to: place("Install", in: blocks),
                                      stillWithin: NavigationHistory.oneLine(fontScale: 2)))

        history.record(from: place("Guide", in: blocks), to: place("Install", in: blocks))
        history.record(from: place("Install", in: blocks), to: place("Use", in: blocks))
        _ = history.go(.back, in: blocks)
        // Back at Install, Install clicked again: nothing recorded, so the
        // jump ahead is not cut either.
        let before = history
        XCTAssertFalse(history.record(from: place("Install", in: blocks), to: place("Install", in: blocks)))
        XCTAssertEqual(history, before)
        XCTAssertTrue(history.canGoForward)
    }

    /// A link to the top while the reader is deep inside a tall FIRST block
    /// (a long code block, front matter): the same block, but the jump moves
    /// them — it is recorded, and Back returns into the block.
    func testALinkToTheTopFromDeepInsideTheFirstBlockIsAJump() {
        let code = (1...80).map { "let line\($0) = \($0)" }.joined(separator: "\n")
        let blocks = parse("```swift\n\(code)\n```\n\n# Title\n\nText.")
        XCTAssertEqual(rows("Title", in: blocks), [1])
        let position = DocumentReadingPosition()
        let list = FakeList(NavigationPlace(block: blocks[0], row: 0, offset: 900, blockHeight: 1300))
        position.placeProvider = list
        var history = NavigationHistory()
        XCTAssertTrue(history.recordJump(toBlock: blocks[0].id, in: blocks, from: position, fontScale: 1))
        XCTAssertEqual(history.go(.back, in: blocks), .init(row: 0, offset: 900, share: 900 / 1300))
        XCTAssertEqual(history.go(.forward, in: blocks), .init(row: 0, offset: 0))
        // At its top already: nothing.
        list.reading = NavigationPlace(block: blocks[0], row: 0, offset: 4, blockHeight: 1300)
        var atTop = NavigationHistory()
        XCTAssertFalse(atTop.recordJump(toBlock: blocks[0].id, in: blocks, from: position, fontScale: 1))
    }

    // MARK: - Across a re-parse

    func testAPlaceIsFoundAgainAfterTheFileChanged() {
        let blocks = parse(document)
        var history = NavigationHistory()
        history.record(from: place("Step one of the install.", in: blocks, offset: 12), to: place("Reference", in: blocks))

        // Two paragraphs added at the top (saved in another editor): every
        // block moved two rows down.
        let changed = parse("New first paragraph.\n\nAnother one.\n\n" + document)
        XCTAssertEqual(row("Step one of the install.", in: changed), row("Step one of the install.", in: blocks) + 2)
        XCTAssertEqual(history.go(.back, in: changed), .init(row: row("Step one of the install.", in: changed), offset: 12))
        XCTAssertEqual(history.go(.forward, in: changed), .init(row: row("Reference", in: changed), offset: 0))
        // Found once, the next lookup starts at the new row.
        XCTAssertEqual(history.jumps[0].from.rowHint, row("Step one of the install.", in: changed))
        XCTAssertEqual(AnchorResolver.resolve(history.jumps[0].from, in: changed)?.match, .hint)
    }

    func testAPlaceIsFoundAtOnceAfterAZoomOrATheme() {
        let blocks = parse(document)
        let from = place("Same words.", in: blocks, offset: 4)
        for reparsed in [parse(document, fontScale: 1.5), parse(document, theme: MarkdownTheme.cached(for: .dark))] {
            XCTAssertEqual(AnchorResolver.resolve(from, in: reparsed), .init(row: from.rowHint, match: .hint))
            var history = NavigationHistory()
            history.record(from: from, to: place("Reference", in: blocks))
            XCTAssertEqual(history.go(.back, in: reparsed), .init(row: from.rowHint, offset: 4))
        }
    }

    /// A place 300 pt into a 600 pt block is half-way down it. At 150 % (or
    /// in a narrower window) the block is 900 pt tall and its middle line is
    /// 450 pt down: Back lands there, not on the line 300 pt down.
    func testAfterAZoomBackLandsOnTheSameLineOfATallBlock() {
        let blocks = parse(document)
        let reader = row("Step one of the install.", in: blocks)
        // The space above every block grows with the zoom (constraint 18).
        func table(readerHeight: CGFloat, gap: CGFloat) -> BlockHeightTable {
            BlockHeightTable(heights: blocks.indices.map { $0 == reader ? readerHeight : 20 },
                             kinds: blocks.map { _ in .exact }, contentWidth: 500,
                             spacingAbove: blocks.indices.map { $0 == 0 ? 0 : gap })
        }
        let then = table(readerHeight: 600, gap: 14)
        func history(offset: CGFloat) -> NavigationHistory {
            var history = NavigationHistory()
            history.record(from: NavigationPlace(block: blocks[reader], row: reader, offset: offset,
                                                 blockHeight: then.heights[reader], gapAbove: then.spacing(reader)),
                           to: place("Reference", in: blocks))
            return history
        }
        let zoomed = parse(document, fontScale: 1.5)
        let now = table(readerHeight: 900, gap: 21)

        var back = history(offset: 300)
        XCTAssertEqual(back.go(.back, in: zoomed, blockHeight: { now.heights[$0] }, gapAbove: { now.spacing($0) }),
                       .init(row: reader, offset: 450, share: 0.5))
        // Forward goes to a heading's top: 0 at any height.
        XCTAssertEqual(back.go(.forward, in: zoomed, blockHeight: { now.heights[$0] }, gapAbove: { now.spacing($0) }),
                       .init(row: row("Reference", in: zoomed), offset: 0))
        // In the space above the block, the same share of THAT space.
        back = history(offset: -12)
        XCTAssertEqual(back.go(.back, in: zoomed, blockHeight: { now.heights[$0] }, gapAbove: { now.spacing($0) }),
                       .init(row: reader, offset: -18))
        // The same height: the offset exactly as read (Back reads back as it
        // was); a layout not measured yet: the offset as read.
        back = history(offset: 300.25)
        XCTAssertEqual(back.go(.back, in: blocks, blockHeight: { then.heights[$0] }),
                       .init(row: reader, offset: 300.25, share: 300.25 / 600))
        back = history(offset: 300)
        XCTAssertEqual(back.go(.back, in: zoomed), .init(row: reader, offset: 300, share: 0.5))
        // A place whose block height was not known keeps its points.
        var unknown = NavigationHistory()
        unknown.record(from: place("Step one of the install.", in: blocks, offset: 300), to: place("Reference", in: blocks))
        XCTAssertEqual(unknown.go(.back, in: zoomed, blockHeight: { now.heights[$0] }), .init(row: reader, offset: 300))
    }

    /// A place in the space ABOVE a block (a negative offset) is a share of
    /// that space, which comes from the pair of blocks and the zoom
    /// (constraint 18), never from the width or the block's height (review
    /// R6). The window narrows and a one-line paragraph wraps to four lines:
    /// Back still lands 20 pt into the 24.5 pt space above it — scaled by the
    /// block it would land 80 pt up, inside the block before.
    func testInTheSpaceAboveABlockBackKeepsItsShareOfThatSpace() {
        let blocks = parse(document)
        let reader = row("Intro paragraph.", in: blocks)
        let before = reader - 1
        func table(readerHeight: CGFloat, gap: CGFloat, width: CGFloat) -> BlockHeightTable {
            BlockHeightTable(heights: blocks.indices.map { $0 == reader ? readerHeight : 40 },
                             kinds: blocks.map { _ in .exact }, contentWidth: width,
                             spacingAbove: blocks.indices.map { $0 == 0 ? 0 : gap })
        }
        let then = table(readerHeight: 20, gap: 24.5, width: 700)
        func history(offset: CGFloat) -> NavigationHistory {
            var history = NavigationHistory()
            history.record(from: NavigationPlace(block: blocks[reader], row: reader, offset: offset,
                                                 blockHeight: then.heights[reader], gapAbove: then.spacing(reader)),
                           to: place("Reference", in: blocks))
            return history
        }
        // Narrower: the paragraph is four lines, the space above it the same.
        let narrow = table(readerHeight: 80, gap: 24.5, width: 300)
        var back = history(offset: -20)
        let landing = back.go(.back, in: blocks, blockHeight: { narrow.heights[$0] }, gapAbove: { narrow.spacing($0) })
        XCTAssertEqual(landing, .init(row: reader, offset: -20))
        XCTAssertGreaterThanOrEqual(landing?.offset ?? -.infinity, -narrow.spacing(reader),
                                    "never inside the block before (row \(before))")
        // Inside the block the same width change still keeps the line.
        back = history(offset: 10)
        XCTAssertEqual(back.go(.back, in: blocks, blockHeight: { narrow.heights[$0] }, gapAbove: { narrow.spacing($0) }),
                       .init(row: reader, offset: 40, share: 0.5))

        // A zoom from a place in the space: the space grows with the zoom,
        // the block's own wrap does not matter.
        let zoomed = parse(document, fontScale: 1.5)
        for readerHeight: CGFloat in [30, 120] {
            let now = table(readerHeight: readerHeight, gap: 36.75, width: 700)
            back = history(offset: -20)
            XCTAssertEqual(back.go(.back, in: zoomed, blockHeight: { now.heights[$0] }, gapAbove: { now.spacing($0) }),
                           .init(row: reader, offset: -30), "block \(readerHeight) pt")
        }

        // The space now not known (not measured yet): the offset as read.
        back = history(offset: -20)
        XCTAssertEqual(back.go(.back, in: zoomed, blockHeight: { _ in nil }), .init(row: reader, offset: -20))
        // The space then not known: never further up than the space now.
        var unknown = NavigationHistory()
        unknown.record(from: NavigationPlace(block: blocks[reader], row: reader, offset: -20, blockHeight: 20),
                       to: place("Reference", in: blocks))
        let tight = table(readerHeight: 20, gap: 12, width: 700)
        XCTAssertEqual(unknown.go(.back, in: blocks, blockHeight: { tight.heights[$0] }, gapAbove: { tight.spacing($0) }),
                       .init(row: reader, offset: -12))
        // The first block has no space above it: an offset above it (the
        // list's top inset) is kept as read.
        var top = NavigationHistory()
        top.record(from: NavigationPlace(block: blocks[0], row: 0, offset: -6, blockHeight: 40, gapAbove: 0),
                   to: place("Reference", in: blocks))
        XCTAssertEqual(top.go(.back, in: blocks, blockHeight: { narrow.heights[$0] }, gapAbove: { narrow.spacing($0) }),
                       .init(row: 0, offset: -6))
    }

    /// A place inside a picture or a diagram whose height is still an
    /// ESTIMATE (an image not loaded yet is a placeholder) stays "this share
    /// of this block" until the block reports its real height (review C6):
    /// placed against the estimate, kept by the anchor, put against the
    /// real height at the block's own first report, and spent then. Before,
    /// the share became points of the estimate: a reader left 3/4 down an
    /// 800 pt picture came back 75 pt into it.
    func testAShareOfABlockWhoseHeightIsAnEstimateWaitsForItsRealHeight() {
        // Placed on a 100 pt placeholder.
        XCTAssertEqual(PlaceShare.offset(0.75, inBlockOfHeight: 100), 75)
        XCTAssertEqual(PlaceShare.kept(0.75, heightIsEstimate: true), 0.75)
        XCTAssertNil(PlaceShare.kept(0.75, heightIsEstimate: false), "a real height needs nothing kept")
        // Another row reports first (a picture above): the anchor stays as
        // it is and keeps its share.
        let other = PlaceShare.afterReport(offset: 75, share: 0.75, reportedRowIsAnchor: false, height: 100)
        XCTAssertEqual(other.offset, 75)
        XCTAssertEqual(other.share, 0.75)
        // The picture itself reports 800 pt: 3/4 down it, the share spent.
        let own = PlaceShare.afterReport(offset: 75, share: 0.75, reportedRowIsAnchor: true, height: 800)
        XCTAssertEqual(own.offset, 600)
        XCTAssertNil(own.share)
        // An anchor without a share keeps its points, as before.
        let points = PlaceShare.afterReport(offset: 75, share: nil, reportedRowIsAnchor: true, height: 800)
        XCTAssertEqual(points.offset, 75)
        XCTAssertNil(points.share)

        // Back / Forward hand the list the share for a place inside its
        // block, points above it or when the height was not known.
        let blocks = parse(document)
        let reader = row("Step one of the install.", in: blocks)
        var history = NavigationHistory()
        history.record(from: NavigationPlace(block: blocks[reader], row: reader, offset: 600, blockHeight: 800),
                       to: place("Reference", in: blocks))
        XCTAssertEqual(history.go(.back, in: blocks)?.target, .share(0.75))
        XCTAssertEqual(history.go(.forward, in: blocks)?.target, .offset(0), "a heading's top")
        var above = NavigationHistory()
        above.record(from: NavigationPlace(block: blocks[reader], row: reader, offset: -10, blockHeight: 800, gapAbove: 14),
                     to: place("Reference", in: blocks))
        XCTAssertEqual(above.go(.back, in: blocks)?.target, .offset(-10))
    }

    func testAnEditedBlockIsFoundByItsLine() {
        let blocks = parse(document)
        var history = NavigationHistory()
        history.record(from: place("Step one of the install.", in: blocks, offset: 9), to: place("Reference", in: blocks))
        // The paragraph itself was reworded: its content is new, its line is not.
        let edited = parse(document.replacingOccurrences(of: "Step one of the install.", with: "First, install it."))
        XCTAssertEqual(AnchorResolver.resolve(history.jumps[0].from, in: edited)?.match, .sourceLine)
        XCTAssertEqual(history.go(.back, in: edited), .init(row: row("First, install it.", in: edited), offset: 9))
    }

    func testAPlaceTheDocumentNoLongerHasIsDroppedNotLandedElsewhere() {
        let blocks = parse(document)
        var history = NavigationHistory()
        history.record(from: place("Intro paragraph.", in: blocks, offset: 1), to: place("Install", in: blocks))
        history.record(from: place("The last paragraph of the reference.", in: blocks, offset: 6),
                       to: place("Guide", in: blocks))

        // The file was cut down to its first lines: the reader's place at the
        // end is nowhere — neither its content nor a block at or after its
        // line. Back drops that jump and goes on to the one before it.
        let cut = parse("# Guide\n\nIntro paragraph.")
        XCTAssertNil(AnchorResolver.resolve(history.jumps[1].from, in: cut))
        XCTAssertEqual(history.go(.back, in: cut), .init(row: row("Intro paragraph.", in: cut), offset: 1))
        XCTAssertEqual(history.jumps.count, 1)
        // Forward: Install is gone too — dropped, nothing to land on.
        XCTAssertNil(history.go(.forward, in: cut))
        XCTAssertEqual(history.jumps.count, 0)
        XCTAssertFalse(history.canGoBack)
        XCTAssertFalse(history.canGoForward)
        // An empty document has no place at all.
        XCTAssertNil(AnchorResolver.resolve(place("Guide", in: blocks), in: []))
    }

    // MARK: - The resolver

    func testTheNearestRowWithTheContentWinsOverTheFirst() {
        let blocks = parse(document)
        let rules = rows(Self.rule, in: blocks)
        XCTAssertEqual(rules.count, 2)
        // The SECOND rule, read before the intro paragraph was deleted: its
        // hint now points one row past it, and the nearest rule is it, not
        // the first one.
        let second = NavigationPlace(block: blocks[rules[1]], row: rules[1], offset: 0)
        let shorter = parse(document.replacingOccurrences(of: "Intro paragraph.\n\n", with: ""))
        let shorterRules = rows(Self.rule, in: shorter)
        XCTAssertEqual(AnchorResolver.resolve(second, in: shorter), .init(row: shorterRules[1], match: .signature))
        // With rows known to be the same, the hint is taken as it is.
        XCTAssertEqual(AnchorResolver.resolve(second, in: shorter, sameRows: true), .init(row: rules[1], match: .hint))
    }

    /// The list's anchor restore asks the resolver now; before 1.17 it had
    /// its own scan (`nearestSignatureMatch`, then the first block at or
    /// after the line, then the last row). Same answers, every row of every
    /// edit, hints inside and outside the document.
    func testTheResolverAnswersAsTheListsRuleDid() {
        func oldRule(_ signature: String, _ sourceLine: Int, near row: Int, in blocks: [MarkdownBlock]) -> Int {
            var best: Int?
            var bestDistance = Int.max
            for (index, block) in blocks.enumerated() {
                if index > row, index - row >= bestDistance { break }
                guard block.anchorSignature == signature else { continue }
                let distance = abs(index - row)
                if distance < bestDistance {
                    best = index
                    bestDistance = distance
                }
            }
            return best ?? blocks.firstIndex { $0.sourceLine >= sourceLine } ?? (blocks.count - 1)
        }
        let original = parse(document)
        let edits = [
            document,
            "Added.\n\n" + document,
            document.replacingOccurrences(of: "Intro paragraph.\n\n", with: ""),
            document.replacingOccurrences(of: "Same words.", with: "Other words."),
            document.replacingOccurrences(of: "## Use\n\n", with: "## Use\n\n---\n\n"),
            "# Guide\n\nIntro paragraph.",
        ]
        var compared = 0
        for edit in edits {
            let blocks = parse(edit)
            for (row, block) in original.enumerated() {
                for hint in [row, row - 3, row + 2, original.count + 4] {
                    let new = AnchorResolver.resolve(rowHint: hint, signature: block.anchorSignature,
                                                     sourceLine: block.sourceLine, in: blocks)?.row ?? (blocks.count - 1)
                    XCTAssertEqual(new, oldRule(block.anchorSignature, block.sourceLine, near: hint, in: blocks),
                                   "row \(row) hint \(hint) in \(blocks.map(label))")
                    compared += 1
                }
            }
        }
        XCTAssertEqual(compared, edits.count * original.count * 4)
    }

    func testTheHintIsOneLookWhateverTheDocumentsSize() {
        for count in [100, 400] {
            let blocks = parse((0..<count).map { "Paragraph \($0)." }.joined(separator: "\n\n"))
            let target = count - 3
            var work = 0
            let found = AnchorResolver.resolve(rowHint: target, sourceLine: blocks[target].sourceLine, in: blocks,
                                               sameRows: false, work: &work,
                                               matches: { $0.anchorSignature == blocks[target].anchorSignature })
            XCTAssertEqual(found, .init(row: target, match: .hint))
            XCTAssertEqual(work, 1, "\(count) blocks")
        }
    }

    func testTheScanStopsOnceNoRowCanBeNearer() {
        // The block the reader was on moved 5 rows down (five paragraphs
        // added above); the scan looks at the rows up to it and stops: what
        // it costs does not grow with the document.
        var costs: [Int] = []
        for count in [100, 400] {
            let paragraphs = (0..<count).map { "Paragraph \($0)." }
            let before = parse(paragraphs.joined(separator: "\n\n"))
            let after = parse((["A.", "B.", "C.", "D.", "E."] + paragraphs).joined(separator: "\n\n"))
            let reader = 40
            var work = 0
            let signature = before[reader].anchorSignature
            let found = AnchorResolver.resolve(rowHint: reader, sourceLine: before[reader].sourceLine, in: after,
                                               sameRows: false, work: &work, matches: { $0.anchorSignature == signature })
            XCTAssertEqual(found, .init(row: reader + 5, match: .signature))
            costs.append(work)
        }
        XCTAssertEqual(costs[0], costs[1], "the same work at 100 and 400 blocks")
        XCTAssertLessThanOrEqual(costs[0], 40 + 2 * 5 + 2)
    }

    // MARK: - The menu

    func testBackAndForwardAreOffWhileSourceEditIsActive() {
        let blocks = parse(document)
        var history = NavigationHistory()
        history.record(from: place("Guide", in: blocks), to: place("Install", in: blocks))
        history.record(from: place("Install", in: blocks), to: place("Use", in: blocks))
        _ = history.go(.back, in: blocks)

        let reading = NavigationMenuState(history: history, isEditing: false, isCovered: false)
        XCTAssertEqual(reading, NavigationMenuState(history: history, isEditing: false, isCovered: false))
        XCTAssertTrue(reading.canGoBack)
        XCTAssertTrue(reading.canGoForward)
        XCTAssertTrue(reading.allows(.back))
        XCTAssertTrue(reading.allows(.forward))
        // Editing (the editor alone or side by side — one flag): both off,
        // and the history is still there for when the editing ends.
        let editing = NavigationMenuState(history: history, isEditing: true, isCovered: false)
        XCTAssertFalse(editing.canGoBack)
        XCTAssertFalse(editing.canGoForward)
        XCTAssertFalse(editing.allows(.back))
        XCTAssertFalse(editing.allows(.forward))
        XCTAssertEqual(history.jumps.count, 2)
        XCTAssertFalse(NavigationMenuState.off.canGoBack)
        XCTAssertFalse(NavigationMenuState.off.canGoForward)
    }

    /// The picture / diagram preview covers the whole document: Back would
    /// scroll what the reader cannot see. Off while it is up (editing or
    /// not), on again when it closes — the history untouched.
    func testBackAndForwardAreOffWhileThePreviewCoversTheDocument() {
        let blocks = parse(document)
        var history = NavigationHistory()
        history.record(from: place("Guide", in: blocks), to: place("Install", in: blocks))
        history.record(from: place("Install", in: blocks), to: place("Use", in: blocks))
        _ = history.go(.back, in: blocks)
        let before = history

        for isEditing in [false, true] {
            let covered = NavigationMenuState(history: history, isEditing: isEditing, isCovered: true)
            XCTAssertFalse(covered.canGoBack)
            XCTAssertFalse(covered.canGoForward)
            XCTAssertFalse(covered.allows(.back))
            XCTAssertFalse(covered.allows(.forward))
        }
        XCTAssertEqual(history, before)
        let closed = NavigationMenuState(history: history, isEditing: false, isCovered: false)
        XCTAssertTrue(closed.canGoBack)
        XCTAssertTrue(closed.canGoForward)
    }

    // MARK: - Nothing per scroll

    /// The list's geometry is read (`DocumentReadingPosition.place`) only by
    /// recording a jump: once per jump, and only for a target the parse has.
    /// Menu validation (every body pass), Back, Forward, resolving a place
    /// and a re-parse never ask. In the app `place()` has one caller,
    /// `NavigationHistory.recordJump` (via `MarkdownView.recordJump`, a
    /// Contents click or a link); nothing else reads the place, so nothing
    /// runs while the reader scrolls. What this test cannot see: a new caller
    /// added in a view (not in the test target) — the counter would show it
    /// only in a DEBUG run of the app.
    func testThePlaceIsAskedOnlyByRecordingAJump() {
        var blocks = parse(document)
        let position = DocumentReadingPosition()
        let list = FakeList(place("Intro paragraph.", in: blocks, offset: 3))
        position.placeProvider = list
        var history = NavigationHistory()
        for _ in 0..<1000 { _ = NavigationMenuState(history: history, isEditing: false, isCovered: false) }
        XCTAssertEqual(position.placesAsked, 0)

        XCTAssertTrue(history.recordJump(toBlock: blocks[row("Install", in: blocks)].id, in: blocks, from: position, fontScale: 1))
        list.reading = place("Step one of the install.", in: blocks, offset: 7)
        XCTAssertTrue(history.recordJump(toBlock: blocks[row("Reference", in: blocks)].id, in: blocks, from: position, fontScale: 1))
        XCTAssertEqual(position.placesAsked, 2)
        // A target this parse does not have: not even asked.
        XCTAssertFalse(history.recordJump(toBlock: "heading-9999", in: blocks, from: position, fontScale: 1))
        XCTAssertEqual(position.placesAsked, 2)

        for _ in 0..<1000 { _ = NavigationMenuState(history: history, isEditing: false, isCovered: false) }
        _ = history.go(.back, in: blocks)
        blocks = parse("Added.\n\n" + document, fontScale: 1.25)
        _ = history.go(.back, in: blocks)
        _ = history.go(.forward, in: blocks)
        XCTAssertEqual(position.placesAsked, 2)
        XCTAssertEqual(list.asked, 2)

        // A window that is not laid out has no place: nothing recorded.
        list.reading = nil
        let before = history
        XCTAssertFalse(history.recordJump(toBlock: blocks[row("Use", in: blocks)].id, in: blocks, from: position, fontScale: 1))
        XCTAssertEqual(history, before)
        XCTAssertEqual(position.placesAsked, 3)
    }

    // MARK: - Lifetime

    /// The place handle lives in the document view's `@State`, and the list
    /// that answers it is told the view's own closures (`documentRow`). The
    /// handle holds the list WEAKLY and as an object, so when the window
    /// goes, the view, its state and the parse they hold go with it.
    ///
    /// Headless, with stand-ins of the two views (neither is in the test
    /// target) wired exactly as `VirtualBlockList.updateNSView` wires them:
    /// it proves that this shape lets go — and, as its negative control,
    /// that the first draft's shape (a closure carrying `documentRow` into
    /// the handle; or the provider held strongly) keeps the state alive. It
    /// cannot prove that the real views follow the shape, nor find another
    /// cycle elsewhere in them.
    func testTheDocumentsStateGoesWhenItsWindowGoes() {
        weak var weakPosition: DocumentReadingPosition?
        weak var weakParse: StandInParse?
        var answered: NavigationPlace?
        autoreleasepool {
            let position = DocumentReadingPosition()
            let parse = StandInParse()
            weakPosition = position
            weakParse = parse
            var host: NSHostingView<StandInDocument>? = NSHostingView(
                rootView: StandInDocument(position: position, parse: parse))
            host?.frame = NSRect(x: 0, y: 0, width: 200, height: 200)
            host?.layoutSubtreeIfNeeded()
            answered = position.place()
            host = nil
        }
        // The list answered through the view's own closure while it was up.
        XCTAssertEqual(answered?.rowHint, 7)
        let deadline = Date().addingTimeInterval(10)
        while (weakPosition != nil || weakParse != nil) && Date() < deadline {
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        }
        XCTAssertNil(weakPosition, "the place handle outlived its window")
        XCTAssertNil(weakParse, "the document's state outlived its window")
    }

    // MARK: - With hidden rows

    /// A place names the PARSE's row, never the list's: the list leaves a
    /// folded section out. Back into it hands the parse's block to the one
    /// choke point that reveals (`requestScroll` → `DocumentContainers.reveal`),
    /// which unfolds the section.
    func testBackIntoAFoldedSectionUnfoldsIt() throws {
        let blocks = parse(document)
        var state = DocumentContainers()
        let table = BlockHeightTable(heights: blocks.map { _ in 20 }, kinds: blocks.map { _ in .exact },
                                     contentWidth: 500, spacingAbove: blocks.indices.map { $0 == 0 ? 0 : 7 })
        state.install(blocks: blocks, contentVersion: 1, table: table, rhythm: [], fontScale: 1)

        var history = NavigationHistory()
        history.record(from: place("Step one of the install.", in: blocks, offset: 11), to: place("Reference", in: blocks))
        state.toggleFold(blockId: blocks[row("Install", in: blocks)].id)
        let shown = try XCTUnwrap(state.presentation)
        XCTAssertFalse(shown.blocks.map(label).contains("Step one of the install."))
        // The coordinator's mapping of a list row: "Use" sits higher in the
        // list than in the parse while Install is folded.
        let useInList = try XCTUnwrap(shown.blocks.firstIndex { self.label($0) == "Use" })
        XCTAssertLessThan(useInList, row("Use", in: blocks))
        XCTAssertEqual(state.documentRow(ofReportedBlock: blocks[row("Use", in: blocks)].id, listRow: useInList),
                       row("Use", in: blocks))

        let landing = try XCTUnwrap(history.go(.back, in: blocks))
        XCTAssertEqual(landing, .init(row: row("Step one of the install.", in: blocks), offset: 11))
        XCTAssertTrue(state.reveal(blockId: blocks[landing.row].id))
        XCTAssertTrue((state.presentation?.blocks ?? blocks).map(label).contains("Step one of the install."))
        XCTAssertFalse(state.isFolded(blockId: blocks[row("Install", in: blocks)].id))
    }
}
