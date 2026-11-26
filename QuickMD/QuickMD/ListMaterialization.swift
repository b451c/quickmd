import AppKit

// MARK: - What it costs to build a row (T9, 1.17)
//
// An accessibility client that asks about a row nobody can see makes AppKit
// build that row's cell on the spot (`NSTableViewCellMockElement` →
// `viewAtColumn:row:makeIfNecessary:`), put it into the table for one turn of
// the run loop and take it away again. Every scroll step that brings a row in
// does the first half of the same. Two answers here keep that work to what the
// row itself needs, without changing what any reader sees:
//
//  * `ListFitting` — the list's size for SwiftUI, answered without asking Auto
//    Layout about every view in the table;
//  * `RowCellReuse` — a cell AppKit hands back for a row it already shows keeps
//    its root view when the row is built for a question, not for display.
//
// Both are measured in the T9 probe (the app's own sources hosted in a window
// that is never shown; numbers in the T9 report).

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
/// own, asked again only when the scroll view's own geometry changes
/// (`Cache`): it is the legacy scroller's width when the scroller fits, else 0,
/// and no row, cell or text view inside the table moves it.
enum ListFitting {

    /// The size SwiftUI gets for a proposal (nil = unspecified).
    static func size(proposedWidth: CGFloat?, proposedHeight: CGFloat?, fitting: CGSize) -> CGSize {
        CGSize(width: proposedWidth.map { max($0, fitting.width) } ?? fitting.width,
               height: proposedHeight.map { max($0, fitting.height) } ?? fitting.height)
    }

    /// What of the scroll view's own AppKit's fitting size can depend on: its
    /// size, its scrollers and their style, its border and insets. Measured on
    /// macOS 27.2: 17 pt with a regular legacy scroller (13 pt small), 0 with an
    /// overlay or hidden scroller and for a scroll view no wider than its
    /// scroller; the insets and the rows never change it — they are in the key
    /// all the same, so a change there only costs one more question to AppKit.
    struct Geometry: Equatable {
        let frameSize: CGSize
        let scrollerStyle: NSScroller.Style
        let hasVerticalScroller: Bool
        let hasHorizontalScroller: Bool
        let verticalScrollerFrame: CGRect?
        let verticalScrollerIsHidden: Bool
        let verticalScrollerControlSize: NSControl.ControlSize?
        let borderType: NSBorderType
        let insets: [CGFloat]

        init(_ scrollView: NSScrollView) {
            frameSize = scrollView.frame.size
            scrollerStyle = scrollView.scrollerStyle
            hasVerticalScroller = scrollView.hasVerticalScroller
            hasHorizontalScroller = scrollView.hasHorizontalScroller
            verticalScrollerFrame = scrollView.verticalScroller?.frame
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
