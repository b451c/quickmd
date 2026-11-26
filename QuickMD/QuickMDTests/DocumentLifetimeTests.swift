import XCTest
import SwiftUI
import AppKit

/// T10 (1.17): a closed document window gives its memory back.
///
/// The document view itself (`MarkdownView`) is not in the test target. These
/// tests host stand-ins that use the SAME pieces the view uses
/// (`DocumentLifetime.swift`), in real windows that are never shown, close the
/// windows and check weak references. They prove each piece lets go; that the
/// real view uses them is shown by the T10 probe (the app's sources, the real
/// view; recipe in the T10 notes).
///
/// Negative controls (each made by hand, each fails its test):
/// - `WeakWindowRef` holding the window strongly →
///   `testAViewThatKnowsItsWindowLetsTheClosedWindowGo`;
/// - `DocumentWindowClosing` calling `onClose` inside the post instead of
///   after it → `testTheCloseRunsOnceAfterEveryObserverOfTheWindowsClose`;
/// - `DocumentWindowClosing.isClosing` answering no →
///   `testAMonitorTheViewInstalledGoesWhenItsWindowCloses`;
///   answering yes for any window →
///   `testOnlyTheViewsOwnWindowClosingCounts`;
/// - `DocumentCommandRelay.action` holding the relay strongly →
///   `testWhatTheMenuKeepsOfAClosedWindowReachesNothing`.
final class DocumentLifetimeTests: XCTestCase {

    // MARK: - The window, held weakly

    /// A view that remembers its window in its own state (as the document
    /// view does, for its key monitor and its pills) keeps neither the window
    /// nor its other state alive once the window is closed and released.
    @MainActor
    func testAViewThatKnowsItsWindowLetsTheClosedWindowGo() {
        weak var weakWindow: NSWindow?
        weak var weakParse: DocumentContentStandIn?
        autoreleasepool {
            let parse = DocumentContentStandIn()
            weakParse = parse
            let window = Self.offscreenWindow()
            weakWindow = window
            window.contentView = NSHostingView(rootView: WindowAwareDocument(parse: parse))
            Self.spin(until: { parse.knowsWindow }, window: window)
            XCTAssertTrue(parse.knowsWindow, "the stand-in learned its window")
            window.close()
        }
        Self.spin(until: { weakWindow == nil && weakParse == nil })
        XCTAssertNil(weakWindow, "the closed window outlived its view's reference to it")
        XCTAssertNil(weakParse, "the document's state outlived its window")
    }

    // MARK: - The one close point

    /// The close runs once, on the turn after the window's `willClose` —
    /// after an observer registered later than the view (the Source Edit
    /// guard is installed only once the buffer is dirty, and resolves the
    /// unsaved text inside the post).
    @MainActor
    func testTheCloseRunsOnceAfterEveryObserverOfTheWindowsClose() {
        let recorder = CloseRecorder()
        let window = Self.offscreenWindow()
        window.contentView = NSHostingView(rootView: ClosingDocument(recorder: recorder))
        Self.spin(until: { recorder.knowsWindow }, window: window)
        XCTAssertTrue(recorder.knowsWindow)
        let lateObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.willCloseNotification, object: window, queue: nil) { _ in
            recorder.events.append("guard")
        }
        defer { NotificationCenter.default.removeObserver(lateObserver) }
        window.close()
        XCTAssertEqual(recorder.events, ["guard"], "nothing of the view's close inside the post")
        Self.spin(until: { recorder.events.count >= 2 })
        Self.turnRunLoop(for: 0.2)
        XCTAssertEqual(recorder.events, ["guard", "close"])
    }

    /// Only the `willClose` of the view's own window counts: hiding it, a
    /// miniaturise, another window's close (a sheet, another tab) do nothing.
    @MainActor
    func testOnlyTheViewsOwnWindowClosingCounts() {
        let recorder = CloseRecorder()
        let window = Self.offscreenWindow()
        window.contentView = NSHostingView(rootView: ClosingDocument(recorder: recorder))
        Self.spin(until: { recorder.knowsWindow }, window: window)
        let other = Self.offscreenWindow()
        other.close()
        window.orderOut(nil)
        NotificationCenter.default.post(name: NSWindow.willMiniaturizeNotification, object: window)
        NotificationCenter.default.post(name: NSWindow.willCloseNotification, object: nil)
        Self.turnRunLoop(for: 0.2, window: window)
        XCTAssertEqual(recorder.events, [], "not this window's close")
        XCTAssertFalse(DocumentWindowClosing.isClosing(other, window: window))
        XCTAssertFalse(DocumentWindowClosing.isClosing(window, window: nil), "no window known yet")

        window.close()
        Self.spin(until: { !recorder.events.isEmpty })
        XCTAssertEqual(recorder.events, ["close"])
    }

    /// A view that installs a process-wide key monitor capturing its state
    /// (the document view does, for ⌘G and Esc) gets no `onDisappear` when
    /// its window closes; the close point removes the monitor, and the state
    /// it captured goes with the window.
    @MainActor
    func testAMonitorTheViewInstalledGoesWhenItsWindowCloses() {
        weak var weakWindow: NSWindow?
        weak var weakParse: DocumentContentStandIn?
        let recorder = CloseRecorder()
        autoreleasepool {
            let parse = DocumentContentStandIn()
            weakParse = parse
            let window = Self.offscreenWindow()
            weakWindow = window
            window.contentView = NSHostingView(rootView: MonitoringDocument(parse: parse, recorder: recorder))
            Self.spin(until: { parse.knowsWindow && recorder.monitorInstalled }, window: window)
            XCTAssertTrue(recorder.monitorInstalled, "the stand-in installed its monitor")
            window.close()
        }
        Self.spin(until: { weakWindow == nil && weakParse == nil })
        XCTAssertFalse(recorder.monitorInstalled, "the monitor outlived its window")
        XCTAssertNil(weakParse, "the state the monitor captured outlived the window")
        XCTAssertNil(weakWindow)
    }

    // MARK: - Menu commands

    /// A command reaches the document its relay is bound to, never another
    /// one's (one relay per window: constraint 10's per-tab routing), and
    /// nothing once the relay is unbound.
    func testACommandReachesItsOwnDocumentOnlyWhileBound() {
        let first = DocumentCommandRelay<StandInCommand>(), second = DocumentCommandRelay<StandInCommand>()
        var received: [String] = []
        first.bind { received.append("first \($0)") }
        second.bind { received.append("second \($0)") }
        let find = first.action(.find)
        let zoom = second.action(StandInCommand.zoom)
        find()
        zoom(2)
        XCTAssertEqual(received, ["first find", "second zoom(2)"])
        XCTAssertTrue(first.isBound)

        first.unbind()
        find()
        zoom(3)
        XCTAssertFalse(first.isBound)
        XCTAssertEqual(received, ["first find", "second zoom(2)", "second zoom(3)"])
    }

    /// The menu keeps the closures a closed window published (its cached
    /// items) beyond the window. Once the window's state is gone — the relay
    /// with it, unbound at close — such a closure reaches neither the relay
    /// nor the document it was bound to, and calling it does nothing.
    func testWhatTheMenuKeepsOfAClosedWindowReachesNothing() {
        weak var weakRelay: DocumentCommandRelay<StandInCommand>?
        weak var weakParse: DocumentContentStandIn?
        var keptByTheMenu: (() -> Void)?
        var keptZoom: ((Int) -> Void)?
        var calls = 0
        autoreleasepool {
            let parse = DocumentContentStandIn()
            weakParse = parse
            // The window's state: the relay, bound to a view that holds the parse.
            var relay: DocumentCommandRelay<StandInCommand>? = DocumentCommandRelay()
            weakRelay = relay
            relay?.bind { _ in
                _ = parse.knowsWindow
                calls += 1
            }
            keptByTheMenu = relay?.action(.find)
            keptZoom = relay?.action(StandInCommand.zoom)
            keptByTheMenu?()
            XCTAssertEqual(calls, 1)
            // The window closes: the relay is unbound, its state goes.
            relay?.unbind()
            relay = nil
        }
        XCTAssertNil(weakRelay, "a closure the menu kept holds the relay")
        XCTAssertNil(weakParse, "a closure the menu kept reaches the document")
        keptByTheMenu?()
        keptZoom?(1)
        XCTAssertEqual(calls, 1, "a closed window's command ran")
    }

    // MARK: - Fixtures

    /// Turns the run loop for `seconds` before a NEGATIVE assertion only: a
    /// close that must not come is queued on the main queue inside the post,
    /// so the first turn would already run it.
    @MainActor
    static func turnRunLoop(for seconds: TimeInterval, window: NSWindow? = nil) {
        let end = Date(timeIntervalSinceNow: seconds)
        repeat {
            autoreleasepool {
                window?.contentView?.layoutSubtreeIfNeeded()
                RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.01))
            }
        } while Date() < end
    }

    /// A titled, closable window far off screen, never ordered in.
    @MainActor
    static func offscreenWindow() -> NSWindow {
        let window = NSWindow(contentRect: NSRect(x: -30_000, y: -30_000, width: 400, height: 300),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        return window
    }

    /// Turns the run loop (laying `window` out) until `condition` holds, at
    /// most 10 s: a bound for a loaded machine, never a measurement.
    @MainActor
    static func spin(until condition: () -> Bool, window: NSWindow? = nil) {
        let deadline = Date(timeIntervalSinceNow: 10)
        while !condition() && Date() < deadline {
            autoreleasepool {
                window?.contentView?.layoutSubtreeIfNeeded()
                RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.01))
            }
        }
    }
}

/// What a document's parse stands for: something big the view keeps in its
/// state, watched through a weak reference.
private final class DocumentContentStandIn {
    var knowsWindow = false
}

/// Reports the window its view moves into, once — like `WindowConfigurator`,
/// without its tabbing and size side effects.
private struct WindowReporter: NSViewRepresentable {
    let report: (NSWindow) -> Void

    final class ReportingView: NSView {
        var report: ((NSWindow) -> Void)?
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let window { report?(window) }
        }
    }

    func makeNSView(context: Context) -> ReportingView {
        let view = ReportingView()
        view.report = report
        return view
    }

    func updateNSView(_ nsView: ReportingView, context: Context) {}
}

/// The document view's shape: its window and its parse in its own state.
private struct WindowAwareDocument: View {
    @State private var parse: DocumentContentStandIn
    @State private var window = WeakWindowRef()

    init(parse: DocumentContentStandIn) {
        _parse = State(initialValue: parse)
    }

    var body: some View {
        Text(window.window == nil ? "no window" : "a window")
            .background(WindowReporter { window in
                self.window = WeakWindowRef(window)
                parse.knowsWindow = true
            })
    }
}

/// What a stand-in saw: its window, its monitor, its close.
private final class CloseRecorder {
    var knowsWindow = false
    var monitorInstalled = false
    var events: [String] = []
}

/// A view with the document view's close point and nothing else.
private struct ClosingDocument: View {
    let recorder: CloseRecorder
    @State private var window = WeakWindowRef()

    var body: some View {
        Text("closing")
            .background(WindowReporter { window in
                self.window = WeakWindowRef(window)
                recorder.knowsWindow = true
            })
            .modifier(DocumentWindowClosing(window: { window.window }, onClose: {
                recorder.events.append("close")
            }))
    }
}

/// The document view's key monitor: installed on appear, capturing the view
/// (and its parse), removed on disappear and at close.
private struct MonitoringDocument: View {
    let recorder: CloseRecorder
    @State private var parse: DocumentContentStandIn
    @State private var window = WeakWindowRef()
    @State private var monitor: Any?

    init(parse: DocumentContentStandIn, recorder: CloseRecorder) {
        self.recorder = recorder
        _parse = State(initialValue: parse)
    }

    var body: some View {
        Text("monitoring")
            .background(WindowReporter { window in
                self.window = WeakWindowRef(window)
                parse.knowsWindow = true
            })
            .onAppear {
                monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
                    _ = parse.knowsWindow
                    return event
                }
                recorder.monitorInstalled = true
            }
            .onDisappear { stop() }
            .modifier(DocumentWindowClosing(window: { window.window }, onClose: { stop() }))
    }

    private func stop() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        recorder.monitorInstalled = false
    }
}

/// The document view's command set, in small.
private enum StandInCommand: CustomStringConvertible {
    case find
    case zoom(Int)

    var description: String {
        switch self {
        case .find: return "find"
        case .zoom(let step): return "zoom(\(step))"
        }
    }
}
