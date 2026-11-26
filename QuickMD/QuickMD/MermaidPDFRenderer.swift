import AppKit
import WebKit

// MARK: - Mermaid PDF Renderer

/// Renders Mermaid diagrams to bitmaps for print and PDF export, independent
/// of the document view. Which diagrams it renders, and which pictures print
/// may use, is `DiagramPictures.collect` (PrintPreparation.swift, tested): a
/// picture only ever comes from a render whose template REPORTED success
/// (`BlockLayout.Mermaid.RenderReport`), inline or here; a diagram whose last
/// render failed prints its source and is not rendered again. Slow path:
/// offscreen WKWebView loading the bundled template — the diagram source
/// travels as JSON via `evaluateJavaScript`, NEVER concatenated into the HTML
/// (constraints.md). Any failure (timeout, mermaid parse error) yields no
/// image and the caller keeps the styled-code fallback, so print and export
/// can never get stuck or embed an error screenshot.
@MainActor
final class MermaidPDFRenderer {

    /// Pictures of the distinct sources that rendered, [source: image].
    /// Sequential — documents rarely hold more than a handful of diagrams,
    /// and one WebView at a time keeps memory flat. `totalBudget` caps the
    /// whole document so a file full of slow diagrams cannot stall print or
    /// export.
    static func renderAll(sources: [String], width: CGFloat,
                          totalBudget: TimeInterval = 20) async -> [String: NSImage] {
        await DiagramPictures.collect(sources: sources, budget: totalBudget, now: { Date() }) { source, timeout in
            await renderOffscreen(source: source, width: width, timeout: timeout)
        }
    }

    /// Keeps in-flight renders alive until their completion fires.
    private static var active: Set<OffscreenMermaidRender> = []

    private static func renderOffscreen(source: String, width: CGFloat,
                                        timeout: TimeInterval) async -> DiagramPictures.Outcome {
        await withCheckedContinuation { continuation in
            var render: OffscreenMermaidRender!
            render = OffscreenMermaidRender(source: source, width: width, timeout: timeout) { outcome in
                Self.active.remove(render)
                continuation.resume(returning: outcome)
            }
            Self.active.insert(render)
            render.start()
        }
    }
}

// MARK: - Offscreen Render (one diagram)

/// One offscreen render pass: borderless window far outside the visible area
/// hosts the WebView (WebKit won't paint — and takeSnapshot returns blank —
/// for a view that isn't in any window). Flow: load template → didFinish →
/// renderDiagram(JSON) → the template reports its height and whether it
/// rendered (`rendered: false` = its catch branch, the error text: `.failed`,
/// no snapshot) → verify an SVG actually landed in `#output` → resize →
/// snapshot. A single timeout covers the whole flow.
private final class OffscreenMermaidRender: NSObject, WKNavigationDelegate, WKScriptMessageHandler {
    private let source: String
    private let width: CGFloat
    private let timeout: TimeInterval
    private let completion: (DiagramPictures.Outcome) -> Void

    private var window: NSWindow?
    private var webView: WKWebView?
    private var finished = false

    init(source: String, width: CGFloat, timeout: TimeInterval,
         completion: @escaping (DiagramPictures.Outcome) -> Void) {
        self.source = source
        self.width = width
        self.timeout = timeout
        self.completion = completion
    }

    func start() {
        let config = WKWebViewConfiguration()
        config.userContentController.add(self, name: "mermaidHeight")

        let webView = WKWebView(frame: NSRect(x: 0, y: 0, width: width, height: 600),
                                configuration: config)
        webView.setValue(false, forKey: "drawsBackground")
        webView.navigationDelegate = self
        self.webView = webView

        let window = NSWindow(contentRect: NSRect(x: -20000, y: -20000, width: width, height: 600),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = webView
        window.orderBack(nil)
        self.window = window

        guard let templateURL = Bundle.main.url(forResource: "mermaid-template", withExtension: "html"),
              let templateHTML = try? String(contentsOf: templateURL, encoding: .utf8) else {
            finish(.timedOut)
            return
        }
        webView.loadHTMLString(templateHTML, baseURL: Bundle.main.resourceURL)

        DispatchQueue.main.asyncAfter(deadline: .now() + timeout) { [weak self] in
            self?.finish(.timedOut)
        }
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        guard let data = try? JSONSerialization.data(withJSONObject: source, options: [.fragmentsAllowed]),
              let jsLiteral = String(data: data, encoding: .utf8) else {
            finish(.timedOut)
            return
        }
        webView.evaluateJavaScript("renderDiagram(\(jsLiteral), false);", completionHandler: nil)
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

        // Belt and braces: a picture also needs an SVG in `#output`.
        webView.evaluateJavaScript("document.querySelector('#output svg') !== null") { [weak self] value, _ in
            guard let self, !self.finished else { return }
            guard let hasSVG = value as? Bool, hasSVG else {
                self.finish(.failed)
                return
            }
            let size = NSSize(width: self.width, height: CGFloat(height))
            webView.setFrameSize(size)
            self.window?.setContentSize(size)
            // Small delay lets WebKit finish painting the freshly inserted SVG
            // (same 0.4s the inline snapshot path uses).
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) { [weak self] in
                guard let self, !self.finished, let webView = self.webView else { return }
                webView.takeSnapshot(with: WKSnapshotConfiguration()) { [weak self] image, _ in
                    self?.finish(image.map { .rendered($0) } ?? .timedOut)
                }
            }
        }
    }

    private func finish(_ outcome: DiagramPictures.Outcome) {
        guard !finished else { return }
        finished = true
        // The message-handler registration retains self — break the cycle.
        webView?.configuration.userContentController.removeScriptMessageHandler(forName: "mermaidHeight")
        window?.orderOut(nil)
        window = nil
        webView = nil
        completion(outcome)
    }
}
