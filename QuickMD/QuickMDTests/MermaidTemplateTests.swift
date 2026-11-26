import XCTest
import WebKit

/// The bundled Mermaid page (`Resources/mermaid-template.html` with the
/// bundled `mermaid.min.js`, read from the source tree — the test target has
/// no resources) in a real WKWebView, as both hosts load it. What it reports
/// is what decides whether a snapshot may become a print picture
/// (`BlockLayout.Mermaid.RenderReport`). WebKit renders in its own process:
/// every wait is an upper bound for an event, never a measurement.
@MainActor
final class MermaidTemplateTests: XCTestCase {

    private static let resources = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("QuickMD/Resources")

    static let broken = "graph LR\n    A -->\n    this is not ((valid"
    static let flowchart = "graph LR\n    A[Open file] --> B{Has diagrams?}\n    B -->|yes| C[Render pictures]"

    /// Records the page's height reports and its load.
    private final class Host: NSObject, WKScriptMessageHandler, WKNavigationDelegate {
        var reports: [Any] = []
        var onReport: (() -> Void)?
        var onLoad: (() -> Void)?

        func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
            reports.append(message.body)
            onReport?()
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            onLoad?()
        }
    }

    private struct Page {
        let webView: WKWebView
        let host: Host
    }

    private func load(width: CGFloat) -> Page {
        let host = Host()
        let config = WKWebViewConfiguration()
        config.userContentController.add(host, name: "mermaidHeight")
        let webView = WKWebView(frame: NSRect(x: 0, y: 0, width: width, height: 600), configuration: config)
        webView.navigationDelegate = host
        let loaded = expectation(description: "template loaded")
        host.onLoad = { loaded.fulfill() }
        webView.loadFileURL(Self.resources.appendingPathComponent("mermaid-template.html"),
                            allowingReadAccessTo: Self.resources)
        wait(for: [loaded], timeout: 30)
        host.onLoad = nil
        addTeardownBlock {
            config.userContentController.removeScriptMessageHandler(forName: "mermaidHeight")
        }
        return Page(webView: webView, host: host)
    }

    /// Runs `renderDiagram` as the inline host does and returns the first
    /// report it posts.
    private func render(_ source: String, on page: Page, scale: CGFloat = 1, fitWindow: Bool = false) -> Any? {
        let reported = expectation(description: "height reported")
        let before = page.host.reports.count
        page.host.onReport = { if page.host.reports.count == before + 1 { reported.fulfill() } }
        let data = try! JSONSerialization.data(withJSONObject: source, options: [.fragmentsAllowed])
        page.webView.evaluateJavaScript(
            "renderDiagram(\(String(data: data, encoding: .utf8)!), false, \(scale), \(fitWindow));",
            completionHandler: nil)
        wait(for: [reported], timeout: 30)
        page.host.onReport = nil
        return page.host.reports.count > before ? page.host.reports[before] : nil
    }

    private func evaluate(_ script: String, on page: Page) -> Any? {
        let done = expectation(description: "evaluated")
        var result: Any?
        page.webView.evaluateJavaScript(script) { value, _ in
            result = value
            done.fulfill()
        }
        wait(for: [done], timeout: 30)
        return result
    }

    // MARK: The explicit signal

    func testABrokenDiagramReportsThatItDidNotRender() {
        let page = load(width: 532)
        let body = render(Self.broken, on: page)
        let report = body.flatMap(BlockLayout.Mermaid.RenderReport.init(messageBody:))
        XCTAssertEqual(report?.rendered, false, "the catch branch says so: \(String(describing: body))")
        XCTAssertEqual(evaluate("document.querySelector('#output svg') === null", on: page) as? Bool, true)
        XCTAssertEqual(evaluate("document.querySelector('#output pre') !== null", on: page) as? Bool, true,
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

    // MARK: The error text of a broken diagram

    /// Mermaid's error text as the page lays it out, in CSS px: its box, how
    /// far its longest line runs past the box, and the page's width.
    private struct ErrorLayout {
        let left: Double, right: Double, bottom: Double, overflow: Double, viewport: Double
    }

    private func errorLayout(on page: Page) -> ErrorLayout? {
        let value = evaluate("""
            (function() {
              var pre = document.querySelector('#output pre');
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
    /// follows the report).
    func testAWidthChangeReportsTheErrorTextsNewHeight() {
        let page = load(width: 819)
        let wide = render(Self.broken, on: page).flatMap(BlockLayout.Mermaid.RenderReport.init(messageBody:))

        let reported = expectation(description: "height reported after the resize")
        reported.assertForOverFulfill = false
        page.host.onReport = { reported.fulfill() }
        page.webView.setFrameSize(NSSize(width: 300, height: 600))
        wait(for: [reported], timeout: 30)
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
        let finished = expectation(description: "offscreen render finished")
        do {
            var render: OffscreenMermaidRender!
            render = OffscreenMermaidRender(source: source, width: 532, timeout: 30,
                                            templateURL: template, resourcesURL: Self.resources) { result in
                // The same capture as `MermaidPDFRenderer.renderOffscreen`.
                _ = render
                outcome = result
                finished.fulfill()
            }
            weakRender = render
            render.start()
        }
        wait(for: [finished], timeout: 30)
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
}
