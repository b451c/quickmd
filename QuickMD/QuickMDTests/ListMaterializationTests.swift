import XCTest
import SwiftUI
import AppKit

/// T9 (1.17): `ListFitting` — the list answers SwiftUI's sizing itself, with
/// exactly the size SwiftUI would have derived from AppKit's fitting size, and
/// AppKit is asked for that size again only when the scroll view's own geometry
/// changes (never because a row view came or went).
///
/// The cache is checked against AppKit's fresh answer in every state the tests
/// put the scroll view in — those assertions hold whatever AppKit answers, and
/// on macOS 27.2 they are negative controls too: without the clip view's frame
/// in the key `testAScrollerStyleChangeAtRunTimeIsNeverServedStale` fails (the
/// old 17 pt after the switch to overlay scrollers), without the frame
/// `testTheScrollViewsOwnFrameIsInTheKey` fails (17 pt where AppKit says 0).
/// `testSwiftUISizesTheListExactlyAsWithoutAnAnswerOfItsOwn` compares against
/// SwiftUI's own sizing of the SAME scroll view (an answer that ignored the
/// fitting size, or gave 0 for an unspecified dimension, fails it — both were
/// tried in the T9 probe).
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

    /// Rows inside the table never move the fitting size — which is why the
    /// cache need not be told about rows. (Its value is AppKit's business:
    /// on macOS 27.2 the legacy scroller's width, 0 with an overlay one.)
    func testRowsInTheTableNeverChangeTheFittingSize() {
        for style in [NSScroller.Style.legacy, .overlay] {
            let scrollView = Self.listScrollView(style: style, rows: 0)
            let empty = scrollView.fittingSize
            Self.addRows(60, to: scrollView)
            XCTAssertEqual(scrollView.fittingSize, empty, "style \(style.rawValue)")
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

        scrollView.contentView.scroll(to: NSPoint(x: 0, y: 600))
        scrollView.reflectScrolledClipView(scrollView.contentView)
        XCTAssertEqual(scrollView.contentView.bounds.origin.y, 600, "the fixture scrolled")
        XCTAssertEqual(ask(), first)
        XCTAssertEqual(asked, 1, "a scroll step is not geometry")

        scrollView.setFrameSize(NSSize(width: 410, height: 300))
        XCTAssertEqual(ask(), scrollView.fittingSize)
        XCTAssertEqual(asked, 2, "a new frame asks again")

        scrollView.scrollerStyle = .overlay
        scrollView.tile()
        XCTAssertEqual(ask(), scrollView.fittingSize)
        XCTAssertEqual(asked, 3, "a new scroller style asks again")
        XCTAssertEqual(cache.computations, 3)
    }

    /// Within one geometry the cache never asks AppKit again, even if AppKit
    /// would now answer differently — which is why the key must hold
    /// everything the answer follows (the two tests below).
    func testTheCacheAnswersFromItsKeyAlone() {
        let scrollView = Self.listScrollView(style: .legacy, rows: 0)
        var cache = ListFitting.Cache()
        let geometry = ListFitting.Geometry(scrollView)
        XCTAssertEqual(cache.fittingSize(for: geometry) { CGSize(width: 17, height: 0) }, CGSize(width: 17, height: 0))
        XCTAssertEqual(cache.fittingSize(for: geometry) { CGSize(width: 99, height: 99) }, CGSize(width: 17, height: 0),
                       "the same key never asks again")

        scrollView.setFrameSize(NSSize(width: 17, height: 40))
        XCTAssertNotEqual(ListFitting.Geometry(scrollView), geometry,
                          "a resize (which moves the clip view and the scroller with it) is a new key")
        XCTAssertEqual(cache.fittingSize(for: ListFitting.Geometry(scrollView)) { .zero }, .zero)
    }

    /// The scroller style changes while the app runs (a mouse plugged in or
    /// unplugged, "Show scroll bars" in System Settings): AppKit sets every
    /// scroll view's `scrollerStyle` — as here. Outside a window (this
    /// fixture) the fitting size follows only when the scroll view is laid out
    /// again and the clip view takes or gives back the scroller's column; in a
    /// window AppKit re-tiles inside the setter (macOS 27.2), so this is the
    /// state that shows the clip view's frame must be in the key. In every
    /// state of both switches the cache answers what AppKit answers at that
    /// moment, never an older size: a stale minimum is a window that cannot
    /// shrink to its real minimum.
    /// Where AppKit answers the same for both styles there is nothing stale to
    /// serve, and the test skips (CI runs an older macOS than the one these
    /// numbers were measured on).
    func testAScrollerStyleChangeAtRunTimeIsNeverServedStale() throws {
        func laidOutFitting(_ style: NSScroller.Style) -> CGSize {
            let scrollView = Self.listScrollView(style: style, rows: 0)
            scrollView.layoutSubtreeIfNeeded()
            return scrollView.fittingSize
        }
        guard laidOutFitting(.legacy) != laidOutFitting(.overlay) else {
            throw XCTSkip("AppKit answers the same fitting size for legacy and overlay scrollers on this macOS: no stale answer to catch")
        }
        let scrollView = Self.listScrollView(style: .legacy, rows: 20)
        var cache = ListFitting.Cache()
        func check(_ state: String, file: StaticString = #filePath, line: UInt = #line) -> CGSize {
            let answer = cache.fittingSize(for: ListFitting.Geometry(scrollView)) { scrollView.fittingSize }
            XCTAssertEqual(answer, scrollView.fittingSize, state, file: file, line: line)
            return answer
        }
        scrollView.layoutSubtreeIfNeeded()
        let legacy = check("legacy, laid out")
        scrollView.scrollerStyle = .overlay
        _ = check("overlay set, not laid out yet")
        scrollView.layoutSubtreeIfNeeded()
        let overlay = check("overlay, laid out")
        scrollView.scrollerStyle = .legacy
        _ = check("legacy set, not laid out yet")
        scrollView.layoutSubtreeIfNeeded()
        XCTAssertEqual(check("legacy again, laid out"), legacy)
        XCTAssertNotEqual(legacy, overlay, "the switch reached this scroll view (the precondition held for fresh ones)")
    }

    /// The scroll view's own frame: AppKit reads it apart from the subviews —
    /// with the clip view and the scroller held where they were, another width
    /// can be another answer (on macOS 27.2: 17 pt at 600 pt wide, 0 at 300) —
    /// and the cache follows it. (In the app a resize moves the subviews at
    /// once; this is the state that shows the frame itself is needed.)
    func testTheScrollViewsOwnFrameIsInTheKey() {
        let scrollView = Self.listScrollView(style: .legacy, rows: 0)
        guard let scroller = scrollView.verticalScroller else { return XCTFail("the list has a vertical scroller") }
        let clipFrame = scrollView.contentView.frame, scrollerFrame = scroller.frame
        var cache = ListFitting.Cache()
        for width in [600.0, 300, 40, 600] {
            scrollView.setFrameSize(NSSize(width: width, height: 400))
            scrollView.contentView.frame = clipFrame
            scroller.frame = scrollerFrame
            let answer = cache.fittingSize(for: ListFitting.Geometry(scrollView)) { scrollView.fittingSize }
            XCTAssertEqual(answer, scrollView.fittingSize, "\(width) pt wide, subviews unmoved")
        }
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

    /// The same comparison across a scroller style change while hosted: both
    /// lists switch legacy → overlay → legacy (as AppKit switches every scroll
    /// view), are laid out, and after each switch the answering list gives
    /// what SwiftUI's own sizing of the same content gives — every proposal
    /// and the window's minimum — so SwiftUI did ask it again.
    ///
    /// This does not pin the clip view's frame in the key, and cannot: in a
    /// window AppKit re-tiles inside the `scrollerStyle` setter (macOS 27.2,
    /// T9 probe: the clip view takes or gives back the scroller's column at
    /// once, nothing left needing layout), so a hosted list never shows the
    /// new style with the old clip frame. The pin is
    /// `testAScrollerStyleChangeAtRunTimeIsNeverServedStale`, on a scroll view
    /// outside a window, where AppKit defers that tiling to the next layout.
    @MainActor
    func testAfterAScrollerStyleChangeSwiftUIGetsTheSameSizes() {
        let proposals: [CGSize] = [.zero, CGSize(width: 10, height: 10), CGSize(width: 500, height: 300)]
        func sizes(answering: Bool) -> [(state: String, sizes: String, minimum: CGSize)] {
            let list: AnyView = answering ? AnyView(AnsweringList(style: .legacy)) : AnyView(DefaultList(style: .legacy))
            let root = AnyView(HStack(spacing: 0) { list; Color.clear.frame(width: 120) })
            let (controller, window) = Self.host(root)
            defer { window.contentView = nil; window.close() }
            guard let scrollView = Self.scrollView(in: controller.view) else { return [("no scroll view", "", .zero)] }
            func measure(_ state: String) -> (state: String, sizes: String, minimum: CGSize) {
                (state, proposals.map { "\(controller.sizeThatFits(in: $0))" }.joined(separator: " "),
                 controller.view.fittingSize)
            }
            var out: [(state: String, sizes: String, minimum: CGSize)] = []
            for style in [NSScroller.Style.legacy, .overlay, .legacy] {
                scrollView.scrollerStyle = style
                Self.settle(window)
                out.append(measure("style \(style.rawValue), laid out"))
            }
            return out
        }
        let answering = sizes(answering: true), reference = sizes(answering: false)
        XCTAssertEqual(answering.map(\.state), reference.map(\.state))
        for (mine, own) in zip(answering, reference) {
            XCTAssertEqual(mine.minimum, own.minimum, "\(mine.state): the window's minimum is SwiftUI's own")
            XCTAssertEqual(mine.sizes, own.sizes, "\(mine.state): the sizes for every proposal are SwiftUI's own")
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

    static func scrollView(in view: NSView) -> NSScrollView? {
        if let scrollView = view as? NSScrollView { return scrollView }
        return view.subviews.lazy.compactMap { scrollView(in: $0) }.first
    }

    /// Lays the window out and turns the run loop until nothing in it needs
    /// layout any more (at most 10 s).
    @MainActor
    static func settle(_ window: NSWindow) {
        let deadline = Date(timeIntervalSinceNow: 10)
        repeat {
            window.contentView?.layoutSubtreeIfNeeded()
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.01))
        } while Date() < deadline && needsLayout(window.contentView)
    }

    private static func needsLayout(_ view: NSView?) -> Bool {
        guard let view else { return false }
        return view.needsLayout || view.subviews.contains { $0 is NSScrollView ? $0.needsLayout : needsLayout($0) }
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
