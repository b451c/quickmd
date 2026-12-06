import AppKit

/// Tells the list when the document's vertical scroller moves the document —
/// `onAction`, before the scroll view scrolls by it. A drag also posts a live
/// scroll, but a value set through accessibility (VoiceOver, an assistive
/// app) posts nothing else, and a jump in flight must stop for it and its
/// landing mark go, as for any scroll the reader starts (v1.17).
///
/// Not a scroller subclass: AppKit draws any `NSScroller` subclass — even one
/// that overrides nothing — the old way, through `drawKnob` / `drawKnobSlot`
/// (on macOS 27.2 a square track with a border line), and only `NSScroller`
/// itself with the system's current look (a rounded track and knob of its
/// own layers). So the scroll view keeps its own scroller, and only the
/// scroller's target / action pass through here: the scroller's own action
/// goes on to its own target (the scroll view) after `onAction`. AppKit keeps
/// that scroller and its target through scroller style and appearance
/// changes; the relay is attached in `DocumentScrollView.configure` and again
/// when the coordinator sets `onAction` and after every tile of the list's
/// scroll view, so a target / action AppKit sets later is still caught.
///
/// Scrolling never depends on the relay: it takes the scroller's place only
/// when there is a target AND an action to pass on (otherwise AppKit's own
/// wiring stays and the scroller scrolls as in 1.16, untold), and with that
/// target gone it sends nothing at all.
final class ReaderScrollerRelay: NSObject {
    var onAction: (() -> Void)?
    /// The scroller's target and action as AppKit set them.
    private weak var target: AnyObject?
    private var action: Selector?

    /// Puts the relay between `scroller` and its target, only when the
    /// scroller has both a target and an action; attaching again to the same
    /// scroller changes nothing (an identity compare).
    func attach(to scroller: NSScroller?) {
        guard let scroller, scroller.target !== self,
              let target = scroller.target, let action = scroller.action else { return }
        self.target = target
        self.action = action
        scroller.target = self
        scroller.action = #selector(scrollerMoved(_:))
    }

    @objc private func scrollerMoved(_ sender: NSScroller) {
        // The scroll view gone: nothing to scroll and nothing to tell. Never a
        // send to a nil target, which would go up the responder chain.
        guard let action, let target else { return }
        // Stopping a jump in flight puts the knob back where the clip is
        // (`reflectScrolledClipView`); the scroll view must scroll to the
        // reader's value.
        let asked = sender.doubleValue
        onAction?()
        if sender.doubleValue != asked { sender.doubleValue = asked }
        NSApp.sendAction(action, to: target, from: sender)
    }

    /// The scroller also asks its target what it responds to (a drag asks
    /// about one of the scroll view's own methods): the relay answers as the
    /// scroll view and passes any such message on to it.
    override func responds(to aSelector: Selector!) -> Bool {
        super.responds(to: aSelector) || target?.responds(to: aSelector) == true
    }

    override func forwardingTarget(for aSelector: Selector!) -> Any? { target }
}

/// The document's scroll view as the list sets it up, before its table and
/// coordinator (`VirtualBlockList.makeNSView`, on its `BlockScrollView`);
/// tests set up a plain scroll view with it and host that.
enum DocumentScrollView {
    static func configure(_ scrollView: NSScrollView, edgeInset: CGFloat, relay: ReaderScrollerRelay) {
        scrollView.hasVerticalScroller = true
        // The scroll view's own scroller (a scroller subclass is drawn the old
        // way, see `ReaderScrollerRelay`), its moves told to the list: the
        // scroller set through accessibility posts no live scroll.
        relay.attach(to: scrollView.verticalScroller)
        scrollView.hasHorizontalScroller = false
        // Deliberately NOT autohiding: with the system set to "Show scroll bars:
        // Always" a scroller that appears and disappears changes the clip width,
        // which would change the measured heights, which changes the content
        // height — a loop with the same shape as the one this design removes.
        scrollView.autohidesScrollers = false
        scrollView.drawsBackground = false
        scrollView.borderType = .noBorder
        // The 24 pt (48 in reading mode) that used to be `.padding(.vertical:)`
        // on the stack. As content insets they scroll with the document exactly
        // as before, but AppKit — not us — owns the arithmetic (see
        // `contentTopY`). `LayoutStyle.edgeInset` is the value; the coordinator
        // re-applies it when the style changes.
        scrollView.automaticallyAdjustsContentInsets = false
        scrollView.contentInsets = NSEdgeInsets(top: edgeInset, left: 0,
                                               bottom: edgeInset, right: 0)
        scrollView.contentView.drawsBackground = false
        scrollView.contentView.postsBoundsChangedNotifications = true
        scrollView.contentView.postsFrameChangedNotifications = true
    }
}
