import AppKit
import WebKit
#if DEBUG
import os

/// Timing of the offscreen diagram renders (T3f), DEBUG only: Instruments'
/// os_signpost instrument, category "PrintDiagrams".
private let printDiagramSignpost = OSSignposter(subsystem: "pl.falami.studio.QuickMD", category: "PrintDiagrams")
#endif

// MARK: - Offscreen Render (one diagram)

/// One offscreen render pass for print and PDF (`MermaidPDFRenderer`):
/// borderless window far outside the visible area hosts the WebView (WebKit
/// won't paint — and takeSnapshot returns blank — for a view that isn't in
/// any window). Flow: load template → didFinish → renderDiagram(JSON) → the
/// template reports its height and whether it rendered (`rendered: false` =
/// its catch branch, the error text: `.failed`, no snapshot) → verify an SVG
/// actually landed in `#output` → resize → snapshot. A single timeout covers
/// the whole flow. The diagram source travels as JSON via
/// `evaluateJavaScript`, NEVER concatenated into the HTML (constraints.md).
///
/// Here rather than in MermaidPDFRenderer.swift so the tests compile it
/// (they hand in the template from the source tree: the test bundle has no
/// resources). `completion` is called once and then RELEASED: the caller's
/// closure usually holds the render itself (`MermaidPDFRenderer` removes it
/// from its `active` set there), and keeping the closure would keep both
/// alive forever — every offscreen diagram leaked one render until 1.17.
final class OffscreenMermaidRender: NSObject, WKNavigationDelegate, WKScriptMessageHandler {
    private let source: String
    private let width: CGFloat
    /// The Mermaid theme: print draws the light one (false).
    private let isDark: Bool
    private let timeout: TimeInterval
    private let templateURL: URL?
    private let resourcesURL: URL?
    private var completion: ((DiagramPictures.Outcome) -> Void)?

    private var window: NSWindow?
    private var webView: WKWebView?
    private var finished = false

    init(source: String, width: CGFloat, isDark: Bool = false, timeout: TimeInterval,
         templateURL: URL? = Bundle.main.url(forResource: "mermaid-template", withExtension: "html"),
         resourcesURL: URL? = Bundle.main.resourceURL,
         completion: @escaping (DiagramPictures.Outcome) -> Void) {
        self.source = source
        self.width = width
        self.isDark = isDark
        self.timeout = timeout
        self.templateURL = templateURL
        self.resourcesURL = resourcesURL
        self.completion = completion
    }

    func start() {
        mark("start")
        let config = WKWebViewConfiguration()
        config.userContentController.add(self, name: "mermaidHeight")

        let webView = WKWebView(frame: NSRect(x: 0, y: 0, width: width, height: 600),
                                configuration: config)
        webView.setValue(false, forKey: "drawsBackground")
        webView.navigationDelegate = self
        self.webView = webView

        let window = OffscreenRenderWindow(width: width)
        window.contentView = webView
        window.orderBack(nil)
        self.window = window
        mark("created")

        guard let templateURL, FileManager.default.isReadableFile(atPath: templateURL.path) else {
            finish(.timedOut)
            return
        }
        // The static template as a file, with read access to its folder for
        // mermaid.min.js (the web content process may read nothing else; a
        // template outside the app bundle — the tests' — needs the grant).
        webView.loadFileURL(templateURL,
                            allowingReadAccessTo: resourcesURL ?? templateURL.deletingLastPathComponent())

        DispatchQueue.main.asyncAfter(deadline: .now() + timeout) { [weak self] in
            self?.finish(.timedOut)
        }
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        mark("loaded")
        guard let data = try? JSONSerialization.data(withJSONObject: source, options: [.fragmentsAllowed]),
              let jsLiteral = String(data: data, encoding: .utf8) else {
            finish(.timedOut)
            return
        }
        webView.evaluateJavaScript("renderDiagram(\(jsLiteral), \(isDark ? "true" : "false"));", completionHandler: nil)
    }

    func userContentController(_ controller: WKUserContentController,
                               didReceive message: WKScriptMessage) {
        guard !finished, let webView,
              let report = BlockLayout.Mermaid.RenderReport(messageBody: message.body) else { return }
        // The template says it failed (its catch branch shows the error
        // text): the styled-code fallback, never a screenshot of the error.
        guard report.rendered else {
            finish(.failed)
            return
        }
        guard report.height > 10 else { return }
        let height = report.height
        mark("reported")

        // Belt and braces: a picture also needs an SVG in `#output`.
        webView.evaluateJavaScript("document.querySelector('#output svg') !== null") { [weak self] value, _ in
            guard let self, !self.finished else { return }
            guard let hasSVG = value as? Bool, hasSVG else {
                self.finish(.failed)
                return
            }
            self.mark("checked")
            let size = NSSize(width: self.width, height: CGFloat(height))
            webView.setFrameSize(size)
            self.window?.setContentSize(size)
            // Small delay lets WebKit finish painting the freshly inserted SVG
            // (same 0.4s the inline snapshot path uses).
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) { [weak self] in
                guard let self, !self.finished, let webView = self.webView else { return }
                self.mark("snapshotAsked")
                webView.takeSnapshot(with: WKSnapshotConfiguration()) { [weak self] image, _ in
                    self?.finish(image.map { .rendered($0) } ?? .timedOut)
                }
            }
        }
    }

    /// The job stopped (its print's window closed): end now, as a timeout —
    /// nothing is recorded about the diagram.
    func cancel() {
        finish(.timedOut)
    }

    #if DEBUG
    /// Unit tests only: the offscreen window while the render works.
    var windowForTesting: NSWindow? { window }

    /// The timing probe only (T3f): each phase of each render as it happens
    /// — `start`, `created` (window and web view), `loaded` (the template and
    /// mermaid.min.js), `reported` (the page's height report), `checked` (the
    /// SVG is there), `snapshotAsked`, `finished` — with the render's
    /// identity and the process's uptime.
    static var phaseObserverForTesting: ((_ render: ObjectIdentifier, _ phase: String, _ uptime: TimeInterval) -> Void)?
    #endif

    /// A phase of this render, for the timing probe and Instruments (DEBUG);
    /// nothing in Release.
    private func mark(_ phase: StaticString) {
        #if DEBUG
        printDiagramSignpost.emitEvent("phase", "\(phase.description, privacy: .public)")
        Self.phaseObserverForTesting?(ObjectIdentifier(self), phase.description, ProcessInfo.processInfo.systemUptime)
        #endif
    }

    // MARK: One render, awaited

    /// Keeps in-flight renders alive until their completion fires.
    @MainActor private static var active: Set<OffscreenMermaidRender> = []

    /// One render as print and PDF run it (`MermaidPDFRenderer`). A cancelled
    /// task (Print's window closed) ends the render in flight at once, as a
    /// timeout; `DiagramPictures.collect` then starts no more.
    @MainActor
    static func render(source: String, width: CGFloat, isDark: Bool = false, timeout: TimeInterval,
                       templateURL: URL? = Bundle.main.url(forResource: "mermaid-template", withExtension: "html"),
                       resourcesURL: URL? = Bundle.main.resourceURL) async -> DiagramPictures.Outcome {
        let inFlight = InFlightRender()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                var render: OffscreenMermaidRender!
                render = OffscreenMermaidRender(source: source, width: width, isDark: isDark, timeout: timeout,
                                                templateURL: templateURL, resourcesURL: resourcesURL) { outcome in
                    // The render releases this closure after calling it
                    // (`finish`): no cycle, no leak.
                    active.remove(render)
                    inFlight.render = nil
                    continuation.resume(returning: outcome)
                }
                active.insert(render)
                inFlight.render = render
                render.start()
            }
        } onCancel: {
            // Runs after the body above (both on the main actor), so the
            // render is set by then.
            Task { @MainActor in inFlight.render?.cancel() }
        }
    }

    private func finish(_ outcome: DiagramPictures.Outcome) {
        guard !finished else { return }
        finished = true
        mark("finished")
        // The message-handler registration retains self — break the cycle.
        webView?.configuration.userContentController.removeScriptMessageHandler(forName: "mermaidHeight")
        window?.orderOut(nil)
        window = nil
        webView = nil
        // Called once, then let go: see the type's comment.
        let completion = self.completion
        self.completion = nil
        completion?(outcome)
    }
}

/// The render a task is waiting for, for its cancellation handler.
@MainActor
private final class InFlightRender {
    var render: OffscreenMermaidRender?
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
