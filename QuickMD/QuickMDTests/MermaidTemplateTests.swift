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
    private func render(_ source: String, on page: Page, scale: CGFloat = 1) -> Any? {
        let reported = expectation(description: "height reported")
        let before = page.host.reports.count
        page.host.onReport = { if page.host.reports.count == before + 1 { reported.fulfill() } }
        let data = try! JSONSerialization.data(withJSONObject: source, options: [.fragmentsAllowed])
        page.webView.evaluateJavaScript("renderDiagram(\(String(data: data, encoding: .utf8)!), false, \(scale));",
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
}
