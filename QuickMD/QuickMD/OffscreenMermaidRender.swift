import AppKit
import WebKit
#if DEBUG
import os

/// Timing of the offscreen diagram renders (T3f), DEBUG only: Instruments'
/// os_signpost instrument, category "PrintDiagrams".
private let printDiagramSignpost = OSSignposter(subsystem: "pl.falami.studio.QuickMD", category: "PrintDiagrams")
#endif

// MARK: - Offscreen diagrams (print and PDF)

/// ONE offscreen page for all the diagrams of a Print or an Export as PDF
/// (`MermaidPDFRenderer.renderAll`): a borderless window far outside the
/// visible area hosts the web view (WebKit won't paint — and takeSnapshot
/// returns blank — for a view that isn't in any window). The template and
/// mermaid.min.js load ONCE, at the first diagram that needs a render; every
/// diagram then renders on that page, one after another (`render`): the
/// page's `renderDiagram` re-renders in place, as the inline view does for a
/// theme change. Per diagram: renderDiagram(JSON) → the template reports its
/// height and whether it rendered (`rendered: false` = its catch branch, the
/// error text: `.failed`, no snapshot) → an SVG must be in `#output` → the
/// view is sized to the reported height (`size`: the page's height follows
/// its width only, which never changes) → snapshot (`afterScreenUpdates`:
/// taken once WebKit has drawn that size). The source travels as JSON via
/// `evaluateJavaScript`, NEVER concatenated into the HTML (constraints.md).
///
/// Measured with the T3f probe (12 and 40 never-shown diagrams): until 1.17
/// each diagram had a page of its own — a new web view, mermaid.min.js
/// loaded again (0.22 s), a fixed 0.45 s before the snapshot — 0.65-0.78 s a
/// diagram.
///
/// - Every render gets a token the page puts in its reports
///   (`renderDiagram(…, token)`), and only a report with the diagram's own
///   token counts: sizing the view for the previous snapshot fires the
///   page's `resize`, which reports the previous diagram again — measured:
///   it can arrive after the next diagram was asked for, and taken as its
///   report it gave a tall diagram the wide one's height. (A round trip to
///   the page before each render did not keep it out.)
/// - A diagram that times out (or a cancelled job) leaves the page: its
///   render may still land, on top of the next diagram, so the next render
///   loads a fresh page.
/// - The page holds the session through `WeakScriptMessageHandler` (T10:
///   WebKit keeps a page's controller after its web view is gone).
/// - `close()` takes the window and the web view away; the session is
///   nothing after it. `MermaidPDFRenderer.renderAll` closes it when the
///   job's diagrams are done, cancelled or not.
///
/// Main thread only (WebKit's callbacks arrive there); not `@MainActor` as a
/// type, for the older SDKs' non-isolated WebKit protocols.
final class OffscreenDiagramSession: NSObject, WKNavigationDelegate, WKScriptMessageHandler {
    private let width: CGFloat
    /// The Mermaid theme: print draws the light one (false).
    private let isDark: Bool
    private let templateURL: URL?
    private let resourcesURL: URL?

    private var window: NSWindow?
    private var webView: WKWebView?
    private enum Page { case none, loading, ready }
    private var page = Page.none
    private var isClosed = false

    /// The diagram being rendered (one at a time).
    private final class Job {
        let source: String
        /// What the page puts in this render's reports.
        let token: Int
        var continuation: CheckedContinuation<DiagramPictures.Outcome, Never>?
        /// Its report was taken: later ones (the page's own `resize`) are not.
        var reported = false

        init(source: String, token: Int) {
            self.source = source
            self.token = token
        }
    }

    private var job: Job?
    private var lastToken = 0

    init(width: CGFloat, isDark: Bool = false,
         templateURL: URL? = Bundle.main.url(forResource: "mermaid-template", withExtension: "html"),
         resourcesURL: URL? = Bundle.main.resourceURL) {
        self.width = width
        self.isDark = isDark
        self.templateURL = templateURL
        self.resourcesURL = resourcesURL
    }

    /// Renders `source` on the session's page within `timeout` (the page's
    /// first load included). A cancelled task (Print's window closed, Export's
    /// panel cancelled) ends the render in flight at once, as a timeout;
    /// `DiagramPictures.collect` then starts no more.
    @MainActor
    func render(_ source: String, timeout: TimeInterval) async -> DiagramPictures.Outcome {
        guard !isClosed, job == nil, !Task.isCancelled else { return .timedOut }
        lastToken += 1
        let job = Job(source: source, token: lastToken)
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                job.continuation = continuation
                self.job = job
                DispatchQueue.main.asyncAfter(deadline: .now() + timeout) { [weak self, weak job] in
                    guard let self, let job, self.job === job else { return }
                    self.discardPage()
                    self.finish(job, .timedOut)
                }
                begin(job)
            }
        } onCancel: {
            // Runs after the body above (both on the main actor), so the job
            // is set by then.
            Task { @MainActor [weak self, weak job] in
                guard let self, let job, self.job === job else { return }
                self.discardPage()
                self.finish(job, .timedOut)
            }
        }
    }

    /// The job is over: the window and the web view go (a render in flight
    /// ends as a timeout).
    func close() {
        isClosed = true
        if let job { finish(job, .timedOut) }
        discardPage()
    }

    // MARK: The page

    private func begin(_ job: Job) {
        switch page {
        case .ready: send(job)
        case .loading: break  // `didFinish` sends it.
        case .none: openPage(for: job)
        }
    }

    private func openPage(for job: Job) {
        guard let templateURL, FileManager.default.isReadableFile(atPath: templateURL.path) else {
            finish(job, .timedOut)
            return
        }
        mark("open")
        #if DEBUG
        pagesOpenedForTesting += 1
        #endif
        let config = WKWebViewConfiguration()
        config.userContentController.add(WeakScriptMessageHandler(self), name: "mermaidHeight")
        let webView = WKWebView(frame: NSRect(x: 0, y: 0, width: width, height: 600), configuration: config)
        webView.setValue(false, forKey: "drawsBackground")
        webView.navigationDelegate = self
        self.webView = webView

        let window = OffscreenRenderWindow(width: width)
        window.contentView = webView
        window.orderBack(nil)
        self.window = window
        page = .loading
        // The static template as a file, with read access to its folder for
        // mermaid.min.js (the web content process may read nothing else; a
        // template outside the app bundle — the tests' — needs the grant).
        webView.loadFileURL(templateURL,
                            allowingReadAccessTo: resourcesURL ?? templateURL.deletingLastPathComponent())
    }

    /// The page goes (a timeout, a cancel, a failed load, the job's end):
    /// the next render, if any, opens a fresh one.
    private func discardPage() {
        page = .none
        webView?.stopLoading()
        webView?.navigationDelegate = nil
        webView?.configuration.userContentController.removeScriptMessageHandler(forName: "mermaidHeight")
        window?.orderOut(nil)
        window?.contentView = nil
        window = nil
        webView = nil
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        guard webView === self.webView else { return }
        mark("loaded")
        page = .ready
        if let job { send(job) }
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        pageFailed(webView)
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!,
                 withError error: Error) {
        pageFailed(webView)
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        pageFailed(webView)
    }

    /// No page to render on: the diagram in flight is not its fault.
    private func pageFailed(_ webView: WKWebView) {
        guard webView === self.webView else { return }
        discardPage()
        if let job { finish(job, .timedOut) }
    }

    // MARK: One diagram

    private func send(_ job: Job) {
        guard let webView,
              let data = try? JSONSerialization.data(withJSONObject: job.source, options: [.fragmentsAllowed]),
              let jsLiteral = String(data: data, encoding: .utf8) else {
            finish(job, .timedOut)
            return
        }
        mark("asked")
        webView.evaluateJavaScript("renderDiagram(\(jsLiteral), \(isDark ? "true" : "false"), 1, false, \(job.token));",
                                   completionHandler: nil)
    }

    func userContentController(_ controller: WKUserContentController,
                               didReceive message: WKScriptMessage) {
        guard let job, !job.reported, let webView,
              Self.token(of: message.body) == job.token,
              let report = BlockLayout.Mermaid.RenderReport(messageBody: message.body) else { return }
        // The template says it failed (its catch branch shows the error
        // text): the styled-code fallback, never a screenshot of the error.
        guard report.rendered else {
            job.reported = true
            finish(job, .failed)
            return
        }
        // The screen's rule (`acceptedHeight`, no floor since 1.14.4): a
        // diagram far wider than the column is that flat at its width. The
        // old 10 pt floor dated from before the template said `rendered`; it
        // left such a diagram waiting for its timeout, printed as code.
        guard let height = BlockLayout.Mermaid.acceptedHeight(reported: report.height, rendered: true) else { return }
        job.reported = true
        mark("reported")

        // Belt and braces: a picture also needs an SVG in `#output`.
        webView.evaluateJavaScript("document.querySelector('#output svg') !== null") { [weak self, weak job] value, _ in
            guard let self, let job, self.job === job else { return }
            guard let hasSVG = value as? Bool, hasSVG else {
                self.finish(job, .failed)
                return
            }
            self.mark("checked")
            self.snapshot(job, height: height)
        }
    }

    /// Sizes the view to the diagram and takes its picture.
    private func snapshot(_ job: Job, height: CGFloat) {
        guard let webView else { return }
        // The window first: its content size is whole pixels (16.6 pt
        // becomes 17), and it would size the web view to that. The web view
        // then gets the page's own height, as the 1.16 path ended up giving
        // it — the same pictures, pixel for pixel (T3f probe). No wait for
        // the page's `resize`: a change inside one CSS pixel fires none.
        let size = NSSize(width: width, height: height)
        window?.setContentSize(size)
        webView.setFrameSize(size)
        // `afterScreenUpdates` (the default): the snapshot waits until WebKit
        // has drawn the page at this size.
        webView.takeSnapshot(with: WKSnapshotConfiguration()) { [weak self, weak job] image, _ in
            guard let self, let job, self.job === job else { return }
            self.finish(job, image.map { .rendered($0) } ?? .timedOut)
        }
    }

    /// The render a report names (`renderDiagram`'s token); nil for none.
    static func token(of messageBody: Any) -> Int? {
        ((messageBody as? [String: Any])?["token"] as? NSNumber)?.intValue
    }

    private func finish(_ job: Job, _ outcome: DiagramPictures.Outcome) {
        guard self.job === job else { return }
        self.job = nil
        mark("finished")
        let continuation = job.continuation
        job.continuation = nil
        continuation?.resume(returning: outcome)
    }

    #if DEBUG
    /// Unit tests only: the offscreen window and web view while the session
    /// has a page, and how many pages it opened.
    var windowForTesting: NSWindow? { window }
    var webViewForTesting: WKWebView? { webView }
    private(set) var pagesOpenedForTesting = 0

    /// The timing probe only (T3f): each phase as it happens — `open` (a
    /// window and a web view), `loaded` (the template and mermaid.min.js),
    /// then per diagram `asked`, `reported` (the page's height report),
    /// `checked` (the SVG is there), `finished` — with the session's identity
    /// and the process's uptime.
    static var phaseObserverForTesting: ((_ session: ObjectIdentifier, _ phase: String, _ uptime: TimeInterval) -> Void)?
    #endif

    /// A phase of this session, for the timing probe and Instruments (DEBUG);
    /// nothing in Release.
    private func mark(_ phase: StaticString) {
        #if DEBUG
        printDiagramSignpost.emitEvent("phase", "\(phase.description, privacy: .public)")
        Self.phaseObserverForTesting?(ObjectIdentifier(self), phase.description, ProcessInfo.processInfo.systemUptime)
        #endif
    }
}

/// The offscreen render's window: far off every display, and no window of
/// the app for the reader, VoiceOver or a script. With only
/// `setAccessibilityElement(false)` AppKit put the web view in its place in
/// the app's accessibility windows (AXWindows: an untitled AXGroup >
/// AXGroup > AXScrollArea — the 1.17 GUI check); answering no role and no
/// children takes the whole tree out. Never key or main (it would take the
/// keyboard), not in the Window menu, ⌘` or Mission Control
/// (`.ignoresCycle`, `.transient`), clicks pass through. Ordered in (WebKit
/// paints and snapshots only a view in a window on screen), at
/// (-20000, -20000).
final class OffscreenRenderWindow: NSWindow {
    init(width: CGFloat) {
        super.init(contentRect: NSRect(x: -20000, y: -20000, width: width, height: 600),
                   styleMask: [.borderless], backing: .buffered, defer: false)
        isReleasedWhenClosed = false
        isExcludedFromWindowsMenu = true
        collectionBehavior = [.transient, .ignoresCycle]
        ignoresMouseEvents = true
        setAccessibilityElement(false)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not coded") }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
    override func isAccessibilityElement() -> Bool { false }
    override func accessibilityRole() -> NSAccessibility.Role? { nil }
    override func accessibilityChildren() -> [Any]? { [] }
}
