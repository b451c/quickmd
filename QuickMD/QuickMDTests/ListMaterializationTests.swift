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
/// Negative controls: `testTheFrameDecidesTheFittingSize` shows a key without
/// the frame would serve a wrong size; `testSwiftUISizesTheListExactlyAsWithoutAnAnswerOfItsOwn`
/// compares against SwiftUI's own sizing of the SAME scroll view (an answer
/// that ignored the fitting size, or gave it for a proposal, fails it — both
/// were tried in the T9 probe).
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
