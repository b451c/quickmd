import XCTest
import SwiftUI
import AppKit

/// T9 (1.17): what building a row of the document list costs.
///
/// `ListFitting` — the list answers SwiftUI's sizing itself, with exactly the
/// size SwiftUI would have derived from AppKit's fitting size, and AppKit is
/// asked for that size only when the scroll view's own geometry changes (never
/// because a row view came or went).
///
/// `RowCellReuse` — a cell AppKit hands back for a row it already shows keeps
/// its content when the row is built for a question, through AppKit's own
/// accessibility path (`ReuseTable`: a real table in a window never shown).
///
/// Negative controls: `testTheFrameDecidesTheFittingSize` shows a key without
/// the frame would serve a wrong size; `testSwiftUISizesTheListExactlyAsWithoutAnAnswerOfItsOwn`
/// compares against SwiftUI's own sizing of the SAME scroll view (an answer
/// that ignored the fitting size, or gave it for a proposal, fails it — both
/// were tried in the T9 probe); the `ReuseTable` tests run every scenario with
/// a delegate that always rebuilds as well.
final class ListMaterializationTests: XCTestCase {

    // MARK: - The size for a proposal

    func testAProposedDimensionIsTheProposalButNeverLessThanTheFittingSize() {
        let fitting = CGSize(width: 17, height: 0)
        XCTAssertEqual(ListFitting.size(proposedWidth: 500, proposedHeight: 300, fitting: fitting),
                       CGSize(width: 500, height: 300))
        XCTAssertEqual(ListFitting.size(proposedWidth: 10, proposedHeight: 0, fitting: fitting),
                       CGSize(width: 17, height: 0))
        XCTAssertEqual(ListFitting.size(proposedWidth: 0, proposedHeight: 5, fitting: fitting),
                       CGSize(width: 17, height: 5))
        XCTAssertEqual(ListFitting.size(proposedWidth: .infinity, proposedHeight: .infinity, fitting: fitting),
                       CGSize(width: CGFloat.infinity, height: .infinity))
    }

    func testAnUnspecifiedDimensionIsTheFittingSize() {
        let fitting = CGSize(width: 17, height: 0)
        XCTAssertEqual(ListFitting.size(proposedWidth: nil, proposedHeight: nil, fitting: fitting), fitting)
        XCTAssertEqual(ListFitting.size(proposedWidth: nil, proposedHeight: 40, fitting: fitting),
                       CGSize(width: 17, height: 40))
        XCTAssertEqual(ListFitting.size(proposedWidth: 300, proposedHeight: nil, fitting: .zero),
                       CGSize(width: 300, height: 0))
    }

    // MARK: - AppKit's fitting size

    /// The fitting size follows the scroller, and rows inside the table never
    /// move it — which is why the cache need not be told about rows.
    func testRowsInTheTableNeverChangeTheFittingSize() {
        for style in [NSScroller.Style.legacy, .overlay] {
            let scrollView = Self.listScrollView(style: style, rows: 0)
            let empty = scrollView.fittingSize
            Self.addRows(60, to: scrollView)
            XCTAssertEqual(scrollView.fittingSize, empty, "style \(style.rawValue)")
            if style == .legacy {
                XCTAssertEqual(empty.width, scrollView.verticalScroller?.frame.width, "a legacy scroller's width")
            } else {
                XCTAssertEqual(empty, .zero, "an overlay scroller takes no room")
            }
            XCTAssertEqual(empty.height, 0)
        }
    }

    func testAppKitIsAskedAgainOnlyWhenTheScrollViewsGeometryChanges() {
        let scrollView = Self.listScrollView(style: .legacy, rows: 20)
        var cache = ListFitting.Cache()
        var asked = 0
        func ask() -> CGSize {
            cache.fittingSize(for: ListFitting.Geometry(scrollView)) {
                asked += 1
                return scrollView.fittingSize
            }
        }
        let first = ask()
        for _ in 0..<100 { XCTAssertEqual(ask(), first) }
        XCTAssertEqual(asked, 1, "one geometry, one question to AppKit")

        Self.addRows(40, to: scrollView)
        XCTAssertEqual(ask(), first)
        XCTAssertEqual(asked, 1, "rows coming and going are not geometry")

        scrollView.setFrameSize(NSSize(width: 410, height: 300))
        XCTAssertEqual(ask(), scrollView.fittingSize)
        XCTAssertEqual(asked, 2, "a new frame asks again")

        scrollView.scrollerStyle = .overlay
        scrollView.tile()
        XCTAssertEqual(ask(), scrollView.fittingSize)
        XCTAssertEqual(asked, 3, "a new scroller style asks again")
        XCTAssertEqual(cache.computations, 3)
    }

    /// Negative control for the cache key: two geometries that differ only in
    /// the frame have different fitting sizes (a legacy scroller fits in 40 pt,
    /// not in its own 17), so a key without the frame would serve a stale one.
    func testTheFrameDecidesTheFittingSize() {
        let scrollView = Self.listScrollView(style: .legacy, rows: 0)
        guard let scrollerWidth = scrollView.verticalScroller?.frame.width, scrollerWidth > 0 else {
            return XCTFail("the list has a vertical scroller")
        }
        scrollView.setFrameSize(NSSize(width: scrollerWidth + 23, height: 40))
        scrollView.tile()
        let wide = scrollView.fittingSize
        scrollView.setFrameSize(NSSize(width: scrollerWidth, height: 40))
        scrollView.tile()
        let narrow = scrollView.fittingSize
        XCTAssertNotEqual(wide, narrow)
        XCTAssertNotEqual(ListFitting.Geometry(scrollView), {
            let other = Self.listScrollView(style: .legacy, rows: 0)
            other.setFrameSize(NSSize(width: scrollerWidth + 23, height: 40))
            other.tile()
            return ListFitting.Geometry(other)
        }())
    }

    // MARK: - SwiftUI's sizing, with and without the answer

    /// The same scroll view hosted twice — once sized by SwiftUI from AppKit
    /// (no `sizeThatFits`), once by `ListFitting` — in windows that are never
    /// shown: every proposal, the ideal size, and the list next to a fixed
    /// sibling come out the same, for both scroller styles.
    @MainActor
    func testSwiftUISizesTheListExactlyAsWithoutAnAnswerOfItsOwn() {
        let proposals: [CGSize] = [.zero, CGSize(width: 1, height: 1), CGSize(width: 10, height: 10),
                                   CGSize(width: 16, height: 5), CGSize(width: 17, height: 0),
                                   CGSize(width: 18, height: 2), CGSize(width: 500, height: 300),
                                   CGSize(width: CGFloat.infinity, height: 300),
                                   CGSize(width: 500, height: CGFloat.infinity),
                                   CGSize(width: CGFloat.infinity, height: CGFloat.infinity)]
        for style in [NSScroller.Style.legacy, .overlay] {
            func sizes(answering: Bool) -> [String] {
                let list: AnyView = answering ? AnyView(AnsweringList(style: style)) : AnyView(DefaultList(style: style))
                var out: [String] = []
                for (label, root) in [("alone", list),
                                      ("fixedSize", AnyView(list.fixedSize())),
                                      ("fixedSize(h)", AnyView(list.fixedSize(horizontal: true, vertical: false))),
                                      ("HStack", AnyView(HStack(spacing: 0) { list; Color.clear.frame(width: 120) })),
                                      ("VStack", AnyView(VStack(spacing: 0) { list; Color.clear.frame(height: 30) }))] {
                    let (controller, window) = Self.host(root)
                    out.append("\(label): " + proposals.map { "\(controller.sizeThatFits(in: $0))" }.joined(separator: " ")
                               + " fitting \(controller.view.fittingSize)")
                    window.contentView = nil
                    window.close()
                }
                return out
            }
            XCTAssertEqual(sizes(answering: true), sizes(answering: false), "style \(style.rawValue)")
        }
    }

    // MARK: - RowCellReuse: the decision

    func testARowOnDisplayIsAlwaysRebuilt() {
        let reuse = RowCellReuse()
        let content = reuse.content(row: 4, generation: 2)
        XCTAssertTrue(RowCellReuse.needsRootView(shown: content, wanted: content, onDisplay: true),
                      "scrolling rebuilds exactly as before, even a cell that shows the row")
        XCTAssertTrue(RowCellReuse.needsRootView(shown: nil, wanted: content, onDisplay: true))
    }

    func testAQuestionAboutTheRowACellAlreadyShowsRebuildsNothing() {
        let reuse = RowCellReuse()
        let content = reuse.content(row: 4, generation: 2)
        XCTAssertFalse(RowCellReuse.needsRootView(shown: content, wanted: content, onDisplay: false))
    }

    /// A cell is never handed out for another row, another install or an
    /// older refresh without a new root view.
    func testAnotherRowInstallOrRefreshRebuilds() {
        var reuse = RowCellReuse()
        let shown = reuse.content(row: 4, generation: 2)
        XCTAssertTrue(RowCellReuse.needsRootView(shown: nil, wanted: shown, onDisplay: false), "a new cell")
        XCTAssertTrue(RowCellReuse.needsRootView(shown: shown, wanted: reuse.content(row: 5, generation: 2),
                                                 onDisplay: false), "another row")
        XCTAssertTrue(RowCellReuse.needsRootView(shown: shown, wanted: reuse.content(row: 4, generation: 3),
                                                 onDisplay: false), "another install")
        reuse.refreshed()
        XCTAssertTrue(RowCellReuse.needsRootView(shown: shown, wanted: reuse.content(row: 4, generation: 2),
                                                 onDisplay: false), "a refresh since")
    }

    /// The display test is not even asked for a cell that shows something
    /// else — the scroll path asks AppKit for no rect it did not ask before.
    func testTheDisplayIsAskedOnlyForACellThatShowsTheRow() {
        let reuse = RowCellReuse()
        var asked = 0
        func onDisplay() -> Bool { asked += 1; return true }
        _ = RowCellReuse.needsRootView(shown: reuse.content(row: 1, generation: 0),
                                       wanted: reuse.content(row: 2, generation: 0), onDisplay: onDisplay())
        XCTAssertEqual(asked, 0)
        _ = RowCellReuse.needsRootView(shown: reuse.content(row: 2, generation: 0),
                                       wanted: reuse.content(row: 2, generation: 0), onDisplay: onDisplay())
        XCTAssertEqual(asked, 1)
    }

    func testOnDisplayIsTheVisibleOrThePreparedArea() {
        let visible = CGRect(x: 0, y: 400, width: 600, height: 300)
        let prepared = CGRect(x: 0, y: 200, width: 600, height: 700)
        let row = { (y: CGFloat) in CGRect(x: 0, y: y, width: 600, height: 40) }
        XCTAssertTrue(RowCellReuse.isOnDisplay(rowRect: row(500), visibleRect: visible, preparedRect: prepared))
        XCTAssertTrue(RowCellReuse.isOnDisplay(rowRect: row(250), visibleRect: visible, preparedRect: prepared),
                      "the overdraw AppKit lays out ahead of a scroll is display")
        XCTAssertFalse(RowCellReuse.isOnDisplay(rowRect: row(2_000), visibleRect: visible, preparedRect: prepared))
        XCTAssertFalse(RowCellReuse.isOnDisplay(rowRect: row(0), visibleRect: visible, preparedRect: .zero))
    }

    // MARK: - RowCellReuse through AppKit

    /// AppKit's own accessibility path (a row's cell element asked for its
    /// children builds the cell): five questions about a row nobody sees,
    /// AppKit taking the row away between them as it does between two
    /// requests of a real client, build it once; the negative control (a
    /// delegate that always rebuilds) builds it every time AppKit asks.
    func testRepeatedAccessibilityQuestionsAboutARowBuildItOnce() {
        for reusing in [true, false] {
            let list = ReuseTable(reusing: reusing)
            let row = 900
            for _ in 0..<5 {
                XCTAssertFalse(list.askAccessibilityChildren(ofRow: row).isEmpty, "the cell element has children")
                list.turnRunLoop()
            }
            XCTAssertGreaterThanOrEqual(list.viewForCalls(row), 1, "AppKit built the row for the questions")
            if reusing {
                XCTAssertEqual(list.builds(row), 1, "viewFor called \(list.viewForCalls(row))×")
            } else {
                XCTAssertEqual(list.builds(row), list.viewForCalls(row), "negative control")
            }
            XCTAssertTrue(list.everyCellShowedItsRow, "no cell was handed out for another row")
        }
    }

    /// Another row in between, a new install and a refresh each make the
    /// next question rebuild: a cell never answers for content it does not show.
    func testAQuestionAfterAnotherRowAnInstallOrARefreshRebuilds() {
        let list = ReuseTable(reusing: true)
        func ask(_ row: Int) {
            XCTAssertFalse(list.askAccessibilityChildren(ofRow: row).isEmpty)
            list.turnRunLoop()
        }
        ask(900)
        ask(850)
        ask(900)
        XCTAssertEqual(list.builds(850), list.viewForCalls(850))
        XCTAssertEqual(list.builds(900), 2, "the cell showed 850 in between")
        list.install()
        ask(900)
        XCTAssertEqual(list.builds(900), 3, "a new install")
        list.refresh()
        ask(900)
        XCTAssertEqual(list.builds(900), 4, "a refresh")
        ask(900)
        XCTAssertEqual(list.builds(900), 4, "and then nothing again")
        XCTAssertTrue(list.everyCellShowedItsRow)
    }

    /// Scrolling through the table builds every row it brings in, exactly as
    /// a delegate without the rule does.
    func testScrollingBuildsWhatItBuiltBefore() {
        var counts: [Bool: (builds: Int, calls: Int)] = [:]
        for reusing in [true, false] {
            let list = ReuseTable(reusing: reusing)
            for _ in 0..<150 { list.scroll(by: 37) }
            for _ in 0..<60 { list.scroll(by: -53) }
            counts[reusing] = (list.totalBuilds, list.totalViewForCalls)
            XCTAssertTrue(list.everyCellShowedItsRow)
        }
        XCTAssertGreaterThan(counts[true]?.calls ?? 0, 50, "the scroll brought rows in")
        XCTAssertEqual(counts[true]?.builds, counts[true]?.calls, "every row brought in is built")
        XCTAssertEqual(counts[true]?.builds, counts[false]?.builds, "the same work as without the rule")
    }

    // MARK: - Fixtures

    /// The list's scroll view as `VirtualBlockList.makeNSView` configures it:
    /// a vertical scroller that never hides, no border, 24 pt end insets, a
    /// document view that follows the clip view's width.
    static func listScrollView(style: NSScroller.Style, rows: Int) -> NSScrollView {
        let scrollView = NSScrollView(frame: NSRect(x: 0, y: 0, width: 600, height: 400))
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.autohidesScrollers = false
        scrollView.drawsBackground = false
        scrollView.borderType = .noBorder
        scrollView.automaticallyAdjustsContentInsets = false
        scrollView.contentInsets = NSEdgeInsets(top: 24, left: 0, bottom: 24, right: 0)
        scrollView.scrollerStyle = style
        let document = NSView(frame: NSRect(x: 0, y: 0, width: 600, height: 20_000))
        document.autoresizingMask = [.width]
        scrollView.documentView = document
        scrollView.tile()
        addRows(rows, to: scrollView)
        return scrollView
    }

    /// Row-like subviews: a cell holding a SwiftUI hosting view and a text
    /// view, sized by autoresizing masks like the table's cells.
    static func addRows(_ count: Int, to scrollView: NSScrollView) {
        guard let document = scrollView.documentView else { return }
        let start = document.subviews.count
        for index in start..<(start + count) {
            let cell = NSView(frame: NSRect(x: 0, y: CGFloat(index) * 40, width: document.bounds.width, height: 40))
            cell.autoresizingMask = [.width]
            let hosting = NSHostingView(rootView: Text("Row \(index)"))
            hosting.sizingOptions = []
            hosting.frame = cell.bounds
            hosting.autoresizingMask = [.width, .height]
            cell.addSubview(hosting)
            let text = NSTextView(frame: NSRect(x: 0, y: 0, width: cell.bounds.width, height: 20))
            text.string = "Paragraph \(index)"
            text.autoresizingMask = [.width]
            cell.addSubview(text)
            document.addSubview(cell)
        }
    }

    /// A hosting controller in a borderless window that is never ordered in,
    /// laid out once its scroll view is in the window (an ideal-sized list
    /// has a zero frame, so the frame is not waited for).
    @MainActor
    static func host(_ root: AnyView) -> (NSHostingController<AnyView>, NSWindow) {
        let controller = NSHostingController(rootView: root)
        let window = NSWindow(contentRect: NSRect(x: -30_000, y: -30_000, width: 600, height: 400),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        controller.view.frame = NSRect(x: 0, y: 0, width: 600, height: 400)
        window.contentView = controller.view
        let deadline = Date(timeIntervalSinceNow: 10)
        repeat {
            window.contentView?.layoutSubtreeIfNeeded()
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.01))
        } while Date() < deadline && !Self.containsScrollView(controller.view)
        window.contentView?.layoutSubtreeIfNeeded()
        return (controller, window)
    }

    private static func containsScrollView(_ view: NSView) -> Bool {
        if view is NSScrollView { return view.window != nil }
        return view.subviews.contains { containsScrollView($0) }
    }
}

/// Sized by SwiftUI from AppKit (no `sizeThatFits`): the behaviour before T9.
private struct DefaultList: NSViewRepresentable {
    let style: NSScroller.Style
    func makeNSView(context: Context) -> NSScrollView { ListMaterializationTests.listScrollView(style: style, rows: 30) }
    func updateNSView(_ nsView: NSScrollView, context: Context) {}
}

/// Sized as `VirtualBlockList.sizeThatFits` sizes the list.
private struct AnsweringList: NSViewRepresentable {
    let style: NSScroller.Style

    final class Coordinator { var fitting = ListFitting.Cache() }

    func makeCoordinator() -> Coordinator { Coordinator() }
    func makeNSView(context: Context) -> NSScrollView { ListMaterializationTests.listScrollView(style: style, rows: 30) }
    func updateNSView(_ nsView: NSScrollView, context: Context) {}

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSScrollView, context: Context) -> CGSize? {
        let fitting = context.coordinator.fitting.fittingSize(for: ListFitting.Geometry(nsView)) { nsView.fittingSize }
        return ListFitting.size(proposedWidth: proposal.width, proposedHeight: proposal.height, fitting: fitting)
    }
}

/// A table like the list's — one column, fixed-height rows, cells from one
/// reuse identifier — whose delegate follows `RowCellReuse` (or, the negative
/// control, always rebuilds), in a borderless window that is never ordered in.
/// A "build" is what the list's root-view assignment is: the label set anew.
private final class ReuseTable: NSObject, NSTableViewDataSource, NSTableViewDelegate {
    static let identifier = NSUserInterfaceItemIdentifier("ReuseTableCell")
    static let rowCount = 1_000
    /// The rows the tests ask about, far below the window.
    static let askedRows = [850, 900]

    final class Cell: NSTableCellView {
        var shown: RowCellReuse.Content?
        var shownRow: Int?
        let label = NSTextField(labelWithString: "")

        init() {
            super.init(frame: NSRect(x: 0, y: 0, width: 400, height: 40))
            identifier = ReuseTable.identifier
            label.frame = bounds
            label.autoresizingMask = [.width, .height]
            addSubview(label)
            textField = label
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError("not used") }
    }

    let reusing: Bool
    let window: NSWindow
    let scrollView = NSScrollView(frame: NSRect(x: 0, y: 0, width: 400, height: 300))
    let tableView = NSTableView()
    private var reuse = RowCellReuse()
    private var generation = 0
    private var buildsByRow: [Int: Int] = [:]
    private var callsByRow: [Int: Int] = [:]
    private(set) var everyCellShowedItsRow = true

    init(reusing: Bool) {
        self.reusing = reusing
        window = NSWindow(contentRect: NSRect(x: -30_000, y: -30_000, width: 400, height: 300),
                          styleMask: [.borderless], backing: .buffered, defer: false)
        super.init()
        window.isReleasedWhenClosed = false
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("column"))
        column.width = 400
        tableView.addTableColumn(column)
        tableView.headerView = nil
        tableView.intercellSpacing = .zero
        tableView.dataSource = self
        tableView.delegate = self
        scrollView.hasVerticalScroller = true
        scrollView.documentView = tableView
        window.contentView = scrollView
        tableView.reloadData()
        window.contentView?.layoutSubtreeIfNeeded()
    }

    deinit { window.close() }

    func builds(_ row: Int) -> Int { buildsByRow[row] ?? 0 }
    func viewForCalls(_ row: Int) -> Int { callsByRow[row] ?? 0 }
    var totalBuilds: Int { buildsByRow.values.reduce(0, +) }
    var totalViewForCalls: Int { callsByRow.values.reduce(0, +) }

    func numberOfRows(in tableView: NSTableView) -> Int { Self.rowCount }
    func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat { 40 }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        callsByRow[row, default: 0] += 1
        let cell = (tableView.makeView(withIdentifier: Self.identifier, owner: self) as? Cell) ?? Cell()
        let wanted = reuse.content(row: row, generation: generation)
        let rebuild = !reusing || RowCellReuse.needsRootView(
            shown: cell.shown, wanted: wanted,
            onDisplay: RowCellReuse.isOnDisplay(rowRect: tableView.rect(ofRow: row),
                                                visibleRect: tableView.visibleRect,
                                                preparedRect: tableView.preparedContentRect))
        if rebuild { build(cell, row: row, content: wanted) }
        if cell.shownRow != row || cell.shown != wanted { everyCellShowedItsRow = false }
        return cell
    }

    private func build(_ cell: Cell, row: Int, content: RowCellReuse.Content) {
        cell.label.stringValue = "Row \(row)"
        cell.shown = content
        cell.shownRow = row
        buildsByRow[row, default: 0] += 1
    }

    /// The coordinator's install: a new generation, the table reloaded.
    func install() {
        generation += 1
        tableView.reloadData()
        window.contentView?.layoutSubtreeIfNeeded()
    }

    /// The coordinator's refresh: the materialized rows are rebuilt.
    func refresh() {
        reuse.refreshed()
        let range = tableView.rows(in: tableView.preparedContentRect.union(tableView.visibleRect))
        for row in range.location..<NSMaxRange(range) {
            if let cell = tableView.view(atColumn: 0, row: row, makeIfNecessary: false) as? Cell {
                build(cell, row: row, content: reuse.content(row: row, generation: generation))
            }
        }
    }

    /// What a client asks: the table's rows, the row's children (its cell
    /// element), that element's children — which makes AppKit build the cell.
    func askAccessibilityChildren(ofRow row: Int) -> [Any] {
        guard let rows = Self.attribute(tableView, .rows) as? [Any], row < rows.count,
              let cellElement = (Self.attribute(rows[row], .children) as? [Any])?.first else { return [] }
        return Self.attribute(cellElement, .children) as? [Any] ?? []
    }

    /// The legacy attribute call AppKit's accessibility server makes (the
    /// table's row and cell elements answer only that one).
    private static func attribute(_ element: Any, _ attribute: NSAccessibility.Attribute) -> Any? {
        (element as AnyObject).perform(NSSelectorFromString("accessibilityAttributeValue:"),
                                       with: attribute.rawValue)?.takeUnretainedValue()
    }

    /// Between two questions: the run loop turns until AppKit has taken away
    /// the rows it built for a question (as it does between two requests of
    /// a real client), at most 10 s.
    func turnRunLoop() {
        let deadline = Date(timeIntervalSinceNow: 10)
        repeat {
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.01))
        } while Date() < deadline && Self.askedRows.contains { tableView.rowView(atRow: $0, makeIfNecessary: false) != nil }
    }

    /// A scroll step: the clip moves, the table lays out what came in.
    func scroll(by dy: CGFloat) {
        let clip = scrollView.contentView
        let proposed = NSRect(origin: NSPoint(x: 0, y: clip.bounds.origin.y + dy), size: clip.bounds.size)
        clip.scroll(to: clip.constrainBoundsRect(proposed).origin)
        scrollView.reflectScrolledClipView(clip)
        window.contentView?.layoutSubtreeIfNeeded()
    }
}
