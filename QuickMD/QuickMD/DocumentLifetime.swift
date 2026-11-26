import SwiftUI
import AppKit

// MARK: - A closed document gives its memory back (T10, 1.17)
//
// Measured with the T10 probe (the app's own `MarkdownView` hosted in a
// window that is never shown, `heap` and `leaks --trace`), and present since
// long before 1.16: every closed document window kept its whole document —
// the blocks, the meta, the height and spacing tables, the Contents, the
// section bounds, the row cells with their text views. `leaks` reports
// nothing, because AttributeGraph lists every graph globally; the owners were
// ours:
//
//  * the view kept its own window STRONGLY (`@State var hostWindow:
//    NSWindow?`, the Edit pill's and the rating trigger's `window`): window →
//    hosting view → view graph → that state → window, a cycle nothing ever
//    broke. A control view in the same window without it is freed at close.
//  * the key monitor (`NSEvent.addLocalMonitorForEvents`, a process-wide
//    list) and the file watcher hold closures that capture the view, and with
//    it every @State storage of the document. Both were stopped only in
//    `onDisappear`, which a closing window never sends.
//
// The pieces below are the rules that keep it from coming back; the view
// (`MarkdownView`) uses each of them.

/// A window held WEAKLY, as a value — what a view stores to know "my window".
///
/// A document view's state and every closure that captures the view live in
/// the view graph, which the window owns through its hosting view: a strong
/// window there is a cycle that keeps the closed window and its whole document
/// alive. Copying this value into a closure copies only the weak reference.
struct WeakWindowRef {
    weak var window: NSWindow?

    init(_ window: NSWindow? = nil) {
        self.window = window
    }
}
