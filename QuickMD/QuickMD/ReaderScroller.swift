import AppKit

/// The document's vertical scroller (`VirtualBlockList`), telling the list
/// when it moves the document — `onAction`, before the scroll view scrolls
/// by it. A drag also posts a live scroll, but a value set through
/// accessibility (VoiceOver, an assistive app) posts nothing else, and a
/// jump in flight must stop for it and its landing mark go, as for any
/// scroll the reader starts (v1.17 T2d).
final class ReaderScroller: NSScroller {
    var onAction: (() -> Void)?

    /// AppKit takes a scroller subclass for legacy-only unless it says
    /// otherwise; this one draws nothing of its own, so it stays an overlay
    /// scroller where the system shows those.
    override class var isCompatibleWithOverlayScrollers: Bool { true }

    override func sendAction(_ action: Selector?, to target: Any?) -> Bool {
        // Stopping a jump in flight puts the knob back where the clip is
        // (`reflectScrolledClipView`); the scroll view must scroll to the
        // reader's value.
        let asked = doubleValue
        onAction?()
        if doubleValue != asked { doubleValue = asked }
        return super.sendAction(action, to: target)
    }
}
