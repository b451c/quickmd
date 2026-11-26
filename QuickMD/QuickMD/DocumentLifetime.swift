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

/// The ONE moment a document window's view lets go of its document: the
/// `willClose` of ITS window (`window` is read when the notification arrives).
///
/// Nothing else counts: a hidden or miniaturised window, a tab selected away
/// or dragged out to a window of its own, a full-screen transition and a close
/// the Source Edit guard cancelled post no `willClose` — they keep everything
/// (constraints "Window tabbing", "Source Edit"). Another window's close (a
/// sheet, another tab) is not this window's.
///
/// `onClose` runs on the next main-queue turn: after every observer of the
/// post — the Source Edit guard resolves unsaved edits in its own, and a
/// reading place is stored in another — never before them.
struct DocumentWindowClosing: ViewModifier {
    let window: () -> NSWindow?
    let onClose: () -> Void

    func body(content: Content) -> some View {
        content.onReceive(NotificationCenter.default.publisher(for: NSWindow.willCloseNotification)) { note in
            guard Self.isClosing(note.object, window: window()) else { return }
            DispatchQueue.main.async { onClose() }
        }
    }

    /// The notification's window is this view's window (both known).
    static func isClosing(_ object: Any?, window: NSWindow?) -> Bool {
        guard let window, let closing = object as? NSWindow else { return false }
        return closing === window
    }
}

/// The focused document's menu commands as SwiftUI publishes them
/// (`focusedSceneValue`, constraint 10), without letting the menu keep the
/// document.
///
/// SwiftUI keeps what a view published — in the window's focused values, and
/// in the main menu's cached items until the menu is rebuilt — beyond the
/// window. A closure built in the view's body captures the whole view, and
/// with it every @State storage: the parse, the tables, the closures that
/// reach the window. The closures `action` returns hold this relay WEAKLY,
/// and the relay holds what the view gave it only until `unbind` (at close):
/// what SwiftUI keeps afterwards reaches nothing. One relay per window, kept
/// in the view's @State; the view binds it again in every body pass, as it
/// re-created its closures before, so a command always runs against the
/// view as it is now (its file URL after a rename, its environment).
final class DocumentCommandRelay<Command> {
    private var perform: ((Command) -> Void)?

    /// Bound to a view now.
    var isBound: Bool { perform != nil }

    func bind(_ perform: @escaping (Command) -> Void) {
        self.perform = perform
    }

    func unbind() {
        perform = nil
    }

    /// A command without an argument, for a `() -> Void` focused value.
    func action(_ command: Command) -> () -> Void {
        { [weak self] in self?.perform?(command) }
    }

    /// A command with an argument (zoom, fold all).
    func action<Argument>(_ command: @escaping (Argument) -> Command) -> (Argument) -> Void {
        { [weak self] argument in self?.perform?(command(argument)) }
    }
}
