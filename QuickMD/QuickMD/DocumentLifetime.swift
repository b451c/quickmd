import SwiftUI
import AppKit
import WebKit

// MARK: - A closed document gives its memory back (1.17)
//
// Measured with a probe (the app's own `MarkdownView` hosted in a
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
//  * a diagram's page: WebKit keeps a web view's `WKUserContentController`
//    after the web view is gone (its global table of controller proxies), and
//    the controller held the inline diagram's coordinator as its message
//    handler — whose closures captured the document view. One document per
//    process (later opens of the same diagrams show snapshots, no web view).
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
/// The order of a close, in this one handler (`close(beforeRelease:release:)`):
/// 1. the Source Edit guard has decided before the post (`windowShouldClose`:
///    a close it cancels posts nothing, so nothing below runs); its fallback
///    for closes that skip it resolves inside the post, in its own observer;
/// 2. `beforeRelease`, INSIDE the post, while the document is all there: what
///    must read the document as the reader left it — the reading place,
///    which reads the list's place and the blocks;
/// 3. `onClose`, the release, on the next main-queue turn: after every other
///    observer of the post too.
/// A release before step 2 would leave the reading place nothing to read:
/// the place would silently not be stored.
struct DocumentWindowClosing: ViewModifier {
    let window: () -> NSWindow?
    let beforeRelease: () -> Void
    let onClose: () -> Void

    init(window: @escaping () -> NSWindow?, beforeRelease: @escaping () -> Void = {},
         onClose: @escaping () -> Void) {
        self.window = window
        self.beforeRelease = beforeRelease
        self.onClose = onClose
    }

    func body(content: Content) -> some View {
        content.onReceive(NotificationCenter.default.publisher(for: NSWindow.willCloseNotification)) { note in
            guard Self.isClosing(note.object, window: window()) else { return }
            let closing = note.object as? NSWindow
            let closedDocument = closing?.windowController?.document as AnyObject?
            Self.close(beforeRelease: beforeRelease) { [weak closing, weak closedDocument] in
                onClose()
                // After the document: what it left in process-wide caches.
                ClosedDocumentCaches.documentClosed(closing)
                // The file access a restored document was opened with
                // (sandboxed build; nothing held otherwise).
                RestoredDocumentAccess.shared.documentClosed(closedDocument)
            }
        }
    }

    /// Steps 2 and 3 above, in that order.
    static func close(beforeRelease: () -> Void, release: @escaping () -> Void) {
        beforeRelease()
        DispatchQueue.main.async { release() }
    }

    /// The notification's window is this view's window (both known).
    static func isClosing(_ object: Any?, window: NSWindow?) -> Bool {
        guard let window, let closing = object as? NSWindow else { return false }
        return closing === window
    }
}

/// What a closed document leaves in process-wide caches (v1.17, math round
/// 11): the formula caches (`MathFormula.releaseCaches`) hold pictures and
/// typeset lists of every formula a document showed, bounded by their
/// budgets but kept after the document's window closed — 500 formulas left
/// 336 MB. When the LAST document window closes they are emptied: from the
/// one close point (`DocumentWindowClosing`, after the document's own
/// release), "last" decided by the registry of document windows
/// (`WindowTabbing.hasOpenDocumentWindow`). While another document is open
/// they stay: its formulas are in them, and what the closed one left goes
/// as the least recently used.
enum ClosedDocumentCaches {
    static func documentClosed(_ window: NSWindow?, among windows: [NSWindow] = WindowTabbing.documentWindows) {
        guard !WindowTabbing.hasOpenDocumentWindow(besides: window, among: windows) else { return }
        MathFormula.releaseCaches()
    }
}

/// What the app's menu commands ask of the focused document (constraint 10:
/// per tab, through focused values, never an NSEvent monitor). Plain values
/// only: the arguments are payload-free enums.
enum DocumentCommand: Equatable {
    case find, toggleContents, copyMarkdown, openInExternalEditor, reload, toggleDocumentList
    case zoom(MarkdownZoom), toggleReadingMode, foldAll(FoldAllCommand), navigate(NavigationCommand)
    case toggleSourceEdit, toggleSideBySide, saveSource, discardSourceChanges
}

/// The argument of a menu command that takes one (the zoom step, Fold All or
/// Unfold All, Back or Forward) names the command it makes — no closure.
protocol DocumentCommandArgument {
    var documentCommand: DocumentCommand { get }
}

extension MarkdownZoom: DocumentCommandArgument {
    var documentCommand: DocumentCommand { .zoom(self) }
}

extension FoldAllCommand: DocumentCommandArgument {
    var documentCommand: DocumentCommand { .foldAll(self) }
}

extension NavigationCommand: DocumentCommandArgument {
    var documentCommand: DocumentCommand { .navigate(self) }
}

/// The focused document's menu commands as SwiftUI publishes them, without
/// letting the menu keep the document.
///
/// SwiftUI keeps what a view published — in the window's focused values, and
/// in the main menu's cached items until the menu is rebuilt — beyond the
/// window. A closure built in the view's body captured the whole view, and
/// with it every @State storage: the parse, the tables, the closures that
/// reach the window. What is published now is a value
/// (`FocusedDocumentAction`) holding this relay WEAKLY, and the relay holds
/// what the view gave it only until `unbind` (at close): what SwiftUI keeps
/// afterwards reaches nothing. One relay per window, kept in the view's
/// @State; the view binds it again in every body pass, as it re-created its
/// closures before, so a command always runs against the view as it is now
/// (its file URL after a rename, what it reads from SwiftUI).
final class DocumentCommandRelay {
    private var perform: ((DocumentCommand) -> Void)?

    func bind(_ perform: @escaping (DocumentCommand) -> Void) {
        self.perform = perform
    }

    func unbind() {
        perform = nil
    }

    func run(_ command: DocumentCommand) {
        perform?(command)
    }

    /// The focused value for a command without an argument.
    func action(_ command: DocumentCommand) -> FocusedDocumentAction {
        FocusedDocumentAction(relay: self, command: command)
    }

    /// The focused value for a command with an argument.
    func action<Argument: DocumentCommandArgument>(taking _: Argument.Type) -> FocusedDocumentArgumentAction<Argument> {
        FocusedDocumentArgumentAction(relay: self)
    }
}

#if DEBUG
extension DocumentCommandRelay {
    /// Bound to a view now (tests: an unbound relay holds no closure, so
    /// nothing of the view it was bound to stays alive through it).
    var isBound: Bool { perform != nil }
}
#endif

/// A menu command as a focused value: the document's relay, WEAKLY, and the
/// command — a value, never a closure, so nothing a view publishes for the
/// menu can capture the view (the keys are typed with it: a closure does not
/// compile there). Called like the closure it replaced (`action?()`). Equal
/// when it names the same relay and command, so a body pass that changes
/// nothing about the commands invalidates no menu item.
struct FocusedDocumentAction: Equatable {
    private(set) weak var relay: DocumentCommandRelay?
    let command: DocumentCommand

    init(relay: DocumentCommandRelay, command: DocumentCommand) {
        self.relay = relay
        self.command = command
    }

    func callAsFunction() {
        relay?.run(command)
    }

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.relay === rhs.relay && lhs.command == rhs.command
    }
}

/// `FocusedDocumentAction` for a command with an argument (`action?(.bigger)`):
/// only the relay, weakly — the argument names its command.
struct FocusedDocumentArgumentAction<Argument: DocumentCommandArgument>: Equatable {
    private(set) weak var relay: DocumentCommandRelay?

    init(relay: DocumentCommandRelay) {
        self.relay = relay
    }

    func callAsFunction(_ argument: Argument) {
        relay?.run(argument.documentCommand)
    }

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.relay === rhs.relay
    }
}

/// What a web page's `WKUserContentController` holds as its message handler:
/// a forwarder that holds the real handler WEAKLY.
///
/// WebKit keeps the controller — and every handler added to it — after the web
/// view itself is gone (a global table of controller proxies; `leaks --trace`
/// of a closed diagram document), on WebKit's schedule, not the window's. An
/// inline diagram's coordinator added directly kept its `parent`'s closures
/// and, through them, the closed document view's state. Messages arrive as
/// before while the handler lives; afterwards they reach nothing.
final class WeakScriptMessageHandler: NSObject, WKScriptMessageHandler {
    private(set) weak var handler: WKScriptMessageHandler?

    init(_ handler: WKScriptMessageHandler) {
        self.handler = handler
    }

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        handler?.userContentController(controller, didReceive: message)
    }
}
