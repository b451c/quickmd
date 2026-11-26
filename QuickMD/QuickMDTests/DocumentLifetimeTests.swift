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
///   `testAViewThatKnowsItsWindowLetsTheClosedWindowGo`.
final class DocumentLifetimeTests: XCTestCase {

    // MARK: - The window, held weakly

    /// A view that remembers its window in its own state (as the document
    /// view does, for its key monitor and its pills) keeps neither the window
    /// nor its other state alive once the window is closed and released.
    @MainActor
    func testAViewThatKnowsItsWindowLetsTheClosedWindowGo() {
        weak var weakWindow: NSWindow?
        weak var weakParse: StandInParse?
        autoreleasepool {
            let parse = StandInParse()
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

    // MARK: - Fixtures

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
final class StandInParse {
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
    @State private var parse: StandInParse
    @State private var window = WeakWindowRef()

    init(parse: StandInParse) {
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
