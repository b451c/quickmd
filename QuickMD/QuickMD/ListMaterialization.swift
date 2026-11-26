import AppKit

// MARK: - The list's size for SwiftUI (T9, 1.17)
//
// An accessibility client that asks about a row nobody can see makes AppKit
// build that row's cell on the spot (`NSTableViewCellMockElement` →
// `viewAtColumn:row:makeIfNecessary:`), put it into the table for one turn of
// the run loop and take it away again; every scroll step that brings a row in
// puts one into the table too. `ListFitting` keeps each of those from paying
// for an Auto Layout pass over every other view in the table, without changing
// any size SwiftUI gets. Measured in the T9 probe (the app's own sources hosted
// in a window that is never shown; numbers in the T9 report).

/// SwiftUI's size for the document list, answered by the list itself
/// (`VirtualBlockList.sizeThatFits`).
///
/// Without an answer of its own SwiftUI sizes the representable from AppKit's
/// fitting size, and AppKit computes that by filling a temporary Auto Layout
/// engine with the scroll view's WHOLE subtree: every row view, cell, hosting
/// view and text view the table holds. SwiftUI asks again whenever a row view
/// enters or leaves the table (adding a subview sends
/// `setNeedsUpdateConstraints` up to SwiftUI's host), so every row a scroll
/// brings in and every row built for an accessibility question paid for a pass
/// over all the others — a third of the main thread during an accessibility
/// walk of a 1 000-row document (`sample` of the app, 2026-11-26).
///
/// The answer is the same one SwiftUI derived from that number (pinned by
/// `ListMaterializationTests` against SwiftUI's own sizing of the same scroll
/// view): a proposed dimension is the proposal but never less than the fitting
/// size, an unspecified one is the fitting size. The fitting size is AppKit's
/// own (`Cache`): SwiftUI asks the list in every layout pass that reaches it,
/// and the cache asks AppKit again whenever the scroll view's own geometry
/// (`Geometry`) differs from the last time — no row, cell or text view inside
/// the table moves AppKit's answer, so none of them is in it.
enum ListFitting {

    /// The size SwiftUI gets for a proposal (nil = unspecified).
    static func size(proposedWidth: CGFloat?, proposedHeight: CGFloat?, fitting: CGSize) -> CGSize {
        CGSize(width: proposedWidth.map { max($0, fitting.width) } ?? fitting.width,
               height: proposedHeight.map { max($0, fitting.height) } ?? fitting.height)
    }

    /// What AppKit's fitting size of the scroll view reads: the scroll view's
    /// frame and the frames of its own subviews (clip view, scrollers), the
    /// scrollers' style, visibility and control size, the border and insets.
    /// Measured on macOS 27.2: 17 pt with a regular legacy scroller beside the
    /// clip view (13 pt small), 0 with an overlay or hidden scroller (the clip
    /// view then spans the scroller) and for a scroll view no wider than its
    /// scroller.
    ///
    /// Two parts are shown to matter (`ListMaterializationTests`):
    /// - the clip view's frame: on a scroller style change at run time (legacy
    ///   ⇄ overlay, e.g. a mouse plugged in, or "Show scroll bars" in System
    ///   Settings) AppKit's answer follows the clip view taking or giving back
    ///   the scroller's column, not the style. In a window AppKit re-tiles
    ///   inside the `scrollerStyle` setter (macOS 27.2), outside one only at
    ///   the next layout — keyed by the style alone, the cache would keep the
    ///   answer from before that layout, and a window could not shrink to its
    ///   real minimum. In the key it costs nothing (it changes only with the
    ///   frame or the style) and does not depend on when AppKit tiles;
    /// - the frame: AppKit reads it apart from the subviews (with the clip view
    ///   and the scroller held where they were, 600 pt wide answers 17 and
    ///   300 pt 0). A resize moves the subviews at once, so in the app the
    ///   scroller's frame changes too; the frame keeps the key from relying
    ///   on that, at no cost (every resize step changes both).
    /// The rest is what AppKit's tiling reads; insets have never moved the
    /// answer and are in the key all the same, which only costs one more
    /// question to AppKit when they change. Scrolling moves the clip view's
    /// bounds, never its frame, so a scroll step never asks AppKit.
    struct Geometry: Equatable {
        let frameSize: CGSize
        let clipFrame: CGRect
        let scrollerStyle: NSScroller.Style
        let hasVerticalScroller: Bool
        let hasHorizontalScroller: Bool
        let verticalScrollerFrame: CGRect?
        let horizontalScrollerFrame: CGRect?
        let verticalScrollerIsHidden: Bool
        let verticalScrollerControlSize: NSControl.ControlSize?
        let borderType: NSBorderType
        let insets: [CGFloat]

        init(_ scrollView: NSScrollView) {
            frameSize = scrollView.frame.size
            clipFrame = scrollView.contentView.frame
            scrollerStyle = scrollView.scrollerStyle
            hasVerticalScroller = scrollView.hasVerticalScroller
            hasHorizontalScroller = scrollView.hasHorizontalScroller
            verticalScrollerFrame = scrollView.verticalScroller?.frame
            horizontalScrollerFrame = scrollView.hasHorizontalScroller ? scrollView.horizontalScroller?.frame : nil
            verticalScrollerIsHidden = scrollView.verticalScroller?.isHidden ?? true
            verticalScrollerControlSize = scrollView.verticalScroller?.controlSize
            borderType = scrollView.borderType
            let content = scrollView.contentInsets, scrollers = scrollView.scrollerInsets
            insets = [content.top, content.left, content.bottom, content.right,
                      scrollers.top, scrollers.left, scrollers.bottom, scrollers.right]
        }
    }

    /// AppKit's fitting size for the last geometry it was asked about.
    struct Cache {
        /// How often AppKit was asked (the work the cache saves is everything
        /// else — a counter for the tests and the probe).
        private(set) var computations = 0
        private var geometry: Geometry?
        private var fitting = CGSize.zero

        mutating func fittingSize(for geometry: Geometry, compute: () -> CGSize) -> CGSize {
            if geometry != self.geometry {
                self.geometry = geometry
                fitting = compute()
                computations += 1
            }
            return fitting
        }
    }
}
