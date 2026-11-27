import XCTest
import WebKit

/// The bundled Mermaid page (`Resources/mermaid-template.html` with the
/// bundled `mermaid.min.js`, read from the source tree — the test target has
/// no resources) in a real WKWebView, as both hosts load it. What it reports
/// is what decides whether a snapshot may become a print picture
/// (`BlockLayout.Mermaid.RenderReport`).
///
/// What these tests need from the machine (local Macs and CI's runner alike):
/// - the source tree at the path the test was compiled from (`#filePath`):
///   `QuickMD/Resources/mermaid-template.html` and `mermaid.min.js`;
/// - WebKit able to start its web content process — any macOS user session;
///   no network (the page loads only those two local files) and no screen;
///   most page tests use a web view in no window;
/// - for the width-change test and the offscreen-render tests, a borderless
///   NSWindow far off screen, as `OffscreenMermaidRender` uses in the app
///   (WebKit resizes, paints and snapshots a page as the app sees it only
///   for a view in a window) — what other AppKit tests here need.
///
/// No test depends on speed: every wait is an upper bound for one event
/// (`loadTimeout`, `stepTimeout`), never a measurement; the wait for an
/// offscreen render outlasts the render's own timeout by `stepTimeout`, so
/// that timeout always answers first. When WebKit cannot load, or a step
/// never answers, the test fails AT ONCE with the step's name and these
/// needs (`continueAfterFailure = false`): one timeout per test, not one per
/// step; a JavaScript or navigation error fails without waiting at all.
@MainActor
final class MermaidTemplateTests: XCTestCase {

    private static let resources = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("QuickMD/Resources")

    /// Upper bounds: the first load parses 3 MB of JavaScript on a possibly
    /// slow runner; every other step is one render or one script.
    static let loadTimeout: TimeInterval = 60
    static let stepTimeout: TimeInterval = 30
    /// The offscreen render's own limit (the app gives a diagram 8 s; this
    /// one includes the first load of mermaid.min.js on a slow runner).
    static let offscreenRenderTimeout: TimeInterval = 40

    static let needs = "Needs: WebKit's web content process (a macOS user session; no network, no screen) "
        + "and read access to QuickMD/Resources (mermaid-template.html, mermaid.min.js) in the source tree."

    static let broken = "graph LR\n    A -->\n    this is not ((valid"
    static let flowchart = "graph LR\n    A[Open file] --> B{Has diagrams?}\n    B -->|yes| C[Render pictures]"

    override func setUpWithError() throws {
        try super.setUpWithError()
        continueAfterFailure = false
        // Process-wide (constraint 28): the failed-render marks a render here
        // could leave.
        MermaidSnapshotStore.forgetFailedDiagramsForTesting()
        for file in ["mermaid-template.html", "mermaid.min.js"] {
            let path = Self.resources.appendingPathComponent(file).path
            XCTAssertTrue(FileManager.default.isReadableFile(atPath: path), "missing \(path). \(Self.needs)")
        }
    }

    override func tearDown() {
        MermaidSnapshotStore.forgetFailedDiagramsForTesting()
        super.tearDown()
    }

    /// Records the page's height reports, its load and anything that went
    /// wrong in WebKit.
    private final class Host: NSObject, WKScriptMessageHandler, WKNavigationDelegate {
        var reports: [Any] = []
        var onReport: (() -> Void)?
        var onLoad: (() -> Void)?
        /// A navigation error or a crashed web content process.
        var problem: String?
        var onProblem: (() -> Void)?

        func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
            reports.append(message.body)
            onReport?()
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            onLoad?()
        }

        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
            report("navigation failed: \(error.localizedDescription)")
        }

        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!,
                     withError error: Error) {
            report("navigation failed: \(error.localizedDescription)")
        }

        func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
            report("the web content process terminated")
        }

        private func report(_ text: String) {
            problem = text
            onProblem?()
        }
    }

    private struct Page {
        let webView: WKWebView
        let host: Host
        /// The off-screen window the web view is the content of, if any.
        let window: NSWindow?
    }

    /// Waits for one step; anything but its event fails the test here, with
    /// the step's name, what WebKit said, and what the test needs.
    private func waitFor(_ expectation: XCTestExpectation, step: String, host: Host?, timeout: TimeInterval,
                       file: StaticString = #filePath, line: UInt = #line) {
        let result = XCTWaiter().wait(for: [expectation], timeout: timeout)
        if let problem = host?.problem {
            XCTFail("WebKit step \u{201C}\(step)\u{201D}: \(problem). \(Self.needs)", file: file, line: line)
        }
        guard result == .completed else {
            XCTFail("WebKit step \u{201C}\(step)\u{201D} did not finish within \(Int(timeout)) s. \(Self.needs)",
                    file: file, line: line)
            return
        }
    }

    /// `inWindow`: the web view is the content of a borderless window far
    /// off screen, as in `OffscreenMermaidRender`; else it is in no window.
    /// `forwarded`: the page talks to its host through
    /// `WeakScriptMessageHandler`, as the inline diagram does (the page holds
    /// the host strongly, as SwiftUI holds the inline coordinator).
    private func load(width: CGFloat, inWindow: Bool = false, forwarded: Bool = false) -> Page {
        let host = Host()
        let config = WKWebViewConfiguration()
        config.userContentController.add(forwarded ? WeakScriptMessageHandler(host) : host, name: "mermaidHeight")
        let webView = WKWebView(frame: NSRect(x: 0, y: 0, width: width, height: 600), configuration: config)
        webView.navigationDelegate = host
        var window: NSWindow?
        if inWindow {
            let offscreen = NSWindow(contentRect: NSRect(x: -20000, y: -20000, width: width, height: 600),
                                     styleMask: [.borderless], backing: .buffered, defer: false)
            offscreen.isReleasedWhenClosed = false
            offscreen.contentView = webView
            offscreen.orderBack(nil)
            window = offscreen
        }
        addTeardownBlock {
            config.userContentController.removeScriptMessageHandler(forName: "mermaidHeight")
            window?.orderOut(nil)
            window?.contentView = nil
        }
        let loaded = XCTestExpectation(description: "template loaded")
        loaded.assertForOverFulfill = false
        host.onLoad = { loaded.fulfill() }
        host.onProblem = { loaded.fulfill() }
        webView.loadFileURL(Self.resources.appendingPathComponent("mermaid-template.html"),
                            allowingReadAccessTo: Self.resources)
        waitFor(loaded, step: "load mermaid-template.html", host: host, timeout: Self.loadTimeout)
        host.onLoad = nil
        let page = Page(webView: webView, host: host, window: window)
        XCTAssertEqual(evaluate("typeof mermaid === 'object' && typeof renderDiagram === 'function'", on: page,
                                step: "find mermaid.min.js on the page") as? Bool, true,
                       "the page loaded without mermaid.min.js. \(Self.needs)")
        return page
    }

    /// Runs `renderDiagram` as the inline host does and returns the first
    /// report it posts.
    private func render(_ source: String, on page: Page, scale: CGFloat = 1, fitWindow: Bool = false) -> Any? {
        let reported = XCTestExpectation(description: "height reported")
        reported.assertForOverFulfill = false
        let before = page.host.reports.count
        page.host.onReport = { if page.host.reports.count == before + 1 { reported.fulfill() } }
        page.host.onProblem = { reported.fulfill() }
        let data = try! JSONSerialization.data(withJSONObject: source, options: [.fragmentsAllowed])
        var scriptError: String?
        page.webView.evaluateJavaScript(
            "renderDiagram(\(String(data: data, encoding: .utf8)!), false, \(scale), \(fitWindow)); true") { _, error in
            if let error {
                scriptError = error.localizedDescription
                reported.fulfill()
            }
        }
        waitFor(reported, step: "render a diagram and report its height", host: page.host, timeout: Self.stepTimeout)
        page.host.onReport = nil
        if let scriptError {
            XCTFail("WebKit step \u{201C}render a diagram\u{201D}: JavaScript error \(scriptError). \(Self.needs)")
        }
        return page.host.reports.count > before ? page.host.reports[before] : nil
    }

    private func evaluate(_ script: String, on page: Page, step: String = "evaluate a script") -> Any? {
        let done = XCTestExpectation(description: step)
        done.assertForOverFulfill = false
        var result: Any?
        page.host.onProblem = { done.fulfill() }
        page.webView.evaluateJavaScript(script) { value, _ in
            result = value
            done.fulfill()
        }
        waitFor(done, step: step, host: page.host, timeout: Self.stepTimeout)
        return result
    }

    // MARK: The explicit signal

    func testABrokenDiagramReportsThatItDidNotRender() {
        let page = load(width: 532)
        let body = render(Self.broken, on: page)
        let report = body.flatMap(BlockLayout.Mermaid.RenderReport.init(messageBody:))
        XCTAssertEqual(report?.rendered, false, "the catch branch says so: \(String(describing: body))")
        XCTAssertEqual(evaluate("document.querySelector('#output svg') === null", on: page) as? Bool, true)
        XCTAssertEqual(evaluate("document.querySelector('#output > pre') !== null", on: page) as? Bool, true,
                       "the page shows Mermaid's error text")
    }

    func testADiagramReportsThatItRendered() {
        let page = load(width: 532)
        let body = render(Self.flowchart, on: page)
        let report = body.flatMap(BlockLayout.Mermaid.RenderReport.init(messageBody:))
        XCTAssertEqual(report?.rendered, true, "\(String(describing: body))")
        XCTAssertGreaterThan(report?.height ?? 0, 10)
        XCTAssertEqual(evaluate("document.querySelector('#output svg') !== null", on: page) as? Bool, true)
    }

    /// The inline diagram's page reaches its coordinator through a weak
    /// forwarder (T10: WebKit keeps the page's controller, and with a direct
    /// handler the closed document, after the web view is gone): the reports
    /// arrive as they did.
    func testAReportReachesItsHostThroughTheWeakForwarder() {
        let page = load(width: 532, forwarded: true)
        let report = render(Self.flowchart, on: page).flatMap(BlockLayout.Mermaid.RenderReport.init(messageBody:))
        XCTAssertEqual(report?.rendered, true)
        XCTAssertGreaterThan(report?.height ?? 0, 10)
    }

    // MARK: The error text of a broken diagram

    /// Mermaid's error text as the page lays it out, in CSS px: its box, how
    /// far its longest line runs past the box, and the page's width.
    private struct ErrorLayout {
        let left: Double, right: Double, bottom: Double, overflow: Double, viewport: Double
    }

    private func errorLayout(on page: Page) -> ErrorLayout? {
        let value = evaluate("""
            (function() {
              var pre = document.querySelector('#output > pre');
              if (!pre) return null;
              var box = pre.getBoundingClientRect();
              return [box.left, box.right, box.bottom, pre.scrollWidth - pre.clientWidth, window.innerWidth];
            })()
            """, on: page) as? [NSNumber]
        guard let numbers = value?.map(\.doubleValue), numbers.count == 5 else { return nil }
        return ErrorLayout(left: numbers[0], right: numbers[1], bottom: numbers[2], overflow: numbers[3],
                           viewport: numbers[4])
    }

    private func assertReadable(_ layout: ErrorLayout?, reported: Double?, _ context: String,
                                file: StaticString = #filePath, line: UInt = #line) {
        guard let layout, let reported else {
            return XCTFail("no error text or no report — \(context)", file: file, line: line)
        }
        XCTAssertGreaterThanOrEqual(layout.left, 0, "starts inside the box (was cut on the left) — \(context)",
                                    file: file, line: line)
        XCTAssertLessThanOrEqual(layout.right, layout.viewport + 0.5, "ends inside the box — \(context)",
                                 file: file, line: line)
        XCTAssertLessThanOrEqual(layout.overflow, 0, "every line wraps inside the box — \(context)",
                                 file: file, line: line)
        XCTAssertGreaterThanOrEqual(reported, layout.bottom - 0.5,
                                    "the reported height (the row's) covers all of it — \(context)",
                                    file: file, line: line)
    }

    /// The broken diagram of the 1.17 GUI test showed "ror on line 3:" and
    /// a last line running out of the box: the error text did not wrap and
    /// was centred in a box narrower than it. Widths: a narrow side-by-side
    /// column, the print column, a usual window; zooms 50 %, 100 %, 175 %.
    func testTheErrorTextWrapsInsideTheBoxAtEveryWidthAndZoom() {
        for width in [300.0, 532, 819] {
            let page = load(width: width)
            for scale in [0.5, 1, 1.75] {
                let report = render(Self.broken, on: page, scale: scale)
                    .flatMap(BlockLayout.Mermaid.RenderReport.init(messageBody:))
                XCTAssertEqual(report?.rendered, false)
                assertReadable(errorLayout(on: page), reported: report?.height, "width \(width), zoom \(scale)")
            }
        }
    }

    /// The text wraps, so its height follows the box's width: a box that
    /// changes width after the render reports the new height (the row
    /// follows the report). The width changes as in the app — the web view's
    /// window gets narrower, and WebKit tells the page (`resize`) — never by
    /// assuming a view in no window gets that event.
    func testAWidthChangeReportsTheErrorTextsNewHeight() {
        let page = load(width: 819, inWindow: true)
        let wide = render(Self.broken, on: page).flatMap(BlockLayout.Mermaid.RenderReport.init(messageBody:))

        let reported = XCTestExpectation(description: "height reported after the resize")
        reported.assertForOverFulfill = false
        page.host.onReport = { reported.fulfill() }
        page.window?.setContentSize(NSSize(width: 300, height: 600))
        waitFor(reported, step: "report the height again after a width change", host: page.host,
              timeout: Self.stepTimeout)
        page.host.onReport = nil

        let narrow = page.host.reports.last.flatMap(BlockLayout.Mermaid.RenderReport.init(messageBody:))
        XCTAssertEqual(narrow?.rendered, false)
        XCTAssertGreaterThan(narrow?.height ?? 0, wide?.height ?? .infinity, "more lines in a narrower box")
        assertReadable(errorLayout(on: page), reported: narrow?.height, "after 819 → 300")
    }

    /// The enlarged-diagram viewer hosts the same page, fitted to its window
    /// and with its own scrolling (`ZoomableMermaidWebView`).
    func testTheErrorTextWrapsInTheViewerToo() {
        let page = load(width: 640)
        _ = evaluate("""
            var s = document.createElement('style');
            s.textContent = 'body{overflow:auto !important;} #output svg{max-width:none !important;}';
            document.head.appendChild(s); true
            """, on: page)
        let report = render(Self.broken, on: page, fitWindow: true)
            .flatMap(BlockLayout.Mermaid.RenderReport.init(messageBody:))
        assertReadable(errorLayout(on: page), reported: report?.height, "viewer")
    }

    // MARK: The offscreen render of print and PDF

    /// Runs one `OffscreenMermaidRender` exactly as `MermaidPDFRenderer`
    /// does — its completion closure holds the render — and returns the
    /// outcome and whether the render was freed afterwards.
    private func offscreen(_ source: String, template: URL?) -> (outcome: DiagramPictures.Outcome?, freed: Bool) {
        weak var weakRender: OffscreenMermaidRender?
        var outcome: DiagramPictures.Outcome?
        let finished = XCTestExpectation(description: "offscreen render finished")
        do {
            var render: OffscreenMermaidRender!
            render = OffscreenMermaidRender(source: source, width: 532, timeout: Self.offscreenRenderTimeout,
                                            templateURL: template, resourcesURL: Self.resources) { result in
                // The same capture as `MermaidPDFRenderer.renderOffscreen`.
                _ = render
                outcome = result
                finished.fulfill()
            }
            weakRender = render
            render.start()
        }
        // Longer than the render's own timeout: that answers first.
        waitFor(finished, step: "offscreen render of a diagram (needs an off-screen NSWindow)", host: nil,
              timeout: Self.offscreenRenderTimeout + Self.stepTimeout)
        // WebKit lets go of the message handler and the web view on its own
        // schedule: wait (bounded) until the render is gone, never a fixed sleep.
        let deadline = Date().addingTimeInterval(10)
        while weakRender != nil, Date() < deadline {
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        }
        return (outcome, weakRender == nil)
    }

    /// The review of 1.17: the completion closure held the render and the
    /// render held the closure, so every offscreen diagram leaked one render.
    func testAnOffscreenRenderOfABrokenDiagramFailsAndIsFreed() {
        let result = offscreen(Self.broken, template: Self.resources.appendingPathComponent("mermaid-template.html"))
        XCTAssertEqual(result.outcome, .failed, "the template's explicit report, never a picture")
        XCTAssertTrue(result.freed, "the render is freed once it has finished")
    }

    func testAnOffscreenRenderOfADiagramIsItsPictureAndIsFreed() {
        let result = offscreen(Self.flowchart, template: Self.resources.appendingPathComponent("mermaid-template.html"))
        guard case .rendered(let image)? = result.outcome else {
            return XCTFail("no picture: \(String(describing: result.outcome))")
        }
        XCTAssertGreaterThan(image.size.width, 0)
        XCTAssertGreaterThan(image.size.height, 10)
        XCTAssertTrue(result.freed)
    }

    func testAnOffscreenRenderWithoutItsPageIsNotTheDiagramsFault() {
        let result = offscreen(Self.flowchart, template: Self.resources.appendingPathComponent("missing.html"))
        XCTAssertEqual(result.outcome, .timedOut, "nothing is marked failed for it")
        XCTAssertTrue(result.freed)
    }

    /// Closing Print's window cancels its job: the render in flight ends at
    /// once as a timeout — no picture, and a broken diagram is NOT marked
    /// failed (a cancel says nothing about the diagram).
    func testACancelledOffscreenRenderIsATimeoutAndMarksNothing() async {
        let template = Self.resources.appendingPathComponent("mermaid-template.html")
        // Each runs in a task of its own (`bounded`), cancelled as the render
        // starts — the window closing then.
        let outcome = await bounded("a cancelled offscreen render",
                                    seconds: Self.offscreenRenderTimeout + Self.stepTimeout) {
            () -> DiagramPictures.Outcome in
            withUnsafeCurrentTask { $0?.cancel() }
            return await OffscreenMermaidRender.render(source: Self.flowchart, width: 532,
                                                       timeout: Self.offscreenRenderTimeout,
                                                       templateURL: template, resourcesURL: Self.resources)
        }
        XCTAssertEqual(outcome, .timedOut, "not the picture it would have been")

        let broken = Self.broken + "\n%% " + UUID().uuidString
        let pictures = await bounded("a cancelled print job",
                                     seconds: Self.offscreenRenderTimeout + Self.stepTimeout) {
            await DiagramPictures.collect(sources: [broken], budget: 60, now: { Date() }) { source, _ in
                withUnsafeCurrentTask { $0?.cancel() }
                return await OffscreenMermaidRender.render(source: source, width: 532,
                                                           timeout: Self.offscreenRenderTimeout,
                                                           templateURL: template, resourcesURL: Self.resources)
            }
        }
        XCTAssertEqual(pictures?.isEmpty, true)
        XCTAssertEqual(MermaidSnapshotStore.printPicture(diagram: broken), .unknown,
                       "rendered for the next print, not printed as source for good")
    }

    // MARK: Accessibility

    /// Whether anything of `window` — the window itself or a view in it —
    /// is among the windows the app hands accessibility clients (AXWindows is
    /// built from these: checked against an outside AX client, see below).
    private static func appListsAnything(of window: NSWindow) -> Bool {
        let app = NSApplication.shared
        let elements = (app.accessibilityChildren() ?? []) + (app.accessibilityWindows() ?? [])
        return elements.contains { element in
            if let listed = element as? NSWindow { return listed === window }
            if let view = element as? NSView { return view.window === window }
            return false
        }
    }

    private func borderlessWindowWithWebView(accessibilityOff: Bool) -> NSWindow {
        let window = NSWindow(contentRect: NSRect(x: -20000, y: -20000, width: 532, height: 200),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        if accessibilityOff { window.setAccessibilityElement(false) }
        window.contentView = WKWebView(frame: NSRect(x: 0, y: 0, width: 532, height: 200))
        window.orderBack(nil)
        addTeardownBlock {
            window.orderOut(nil)
            window.contentView = nil
        }
        return window
    }

    /// The GUI checks of 1.17: while a diagram rendered for print, the app's
    /// AXWindows had an extra untitled entry — first the window itself, then
    /// (with only `setAccessibilityElement(false)`) its web view in the
    /// window's place, an AXGroup > AXGroup > AXScrollArea. The render's
    /// window leaves nothing in the list. (Outside AX client on a probe app:
    /// a plain window 1 entry, the flag alone 1 — the web view —, this
    /// window 0.)
    func testTheOffscreenWindowIsNoWindowOfTheAppForAccessibility() {
        XCTAssertTrue(Self.appListsAnything(of: borderlessWindowWithWebView(accessibilityOff: false)),
                      "control: an ordinary window is listed")
        XCTAssertTrue(Self.appListsAnything(of: borderlessWindowWithWebView(accessibilityOff: true)),
                      "control: with the flag alone its web view is listed in its place")

        let render = OffscreenMermaidRender(source: Self.flowchart, width: 532, timeout: Self.offscreenRenderTimeout,
                                            templateURL: Self.resources.appendingPathComponent("mermaid-template.html"),
                                            resourcesURL: Self.resources) { _ in }
        render.start()
        defer { render.cancel() }
        guard let window = render.windowForTesting else { return XCTFail("the render has no window") }
        XCTAssertTrue(window.isVisible, "still ordered in: WebKit paints only a view in a window on screen")
        XCTAssertFalse(Self.appListsAnything(of: window))
        XCTAssertFalse(window.canBecomeKey)
        XCTAssertFalse(window.canBecomeMain)
        XCTAssertTrue(window.isExcludedFromWindowsMenu)
        XCTAssertTrue(window.collectionBehavior.isSuperset(of: [.transient, .ignoresCycle]),
                      "not in Mission Control, not in ⌘` cycling")
        XCTAssertFalse(NSScreen.screens.contains { $0.frame.intersects(window.frame) }, "on no display")
    }
}
