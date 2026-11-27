import SwiftUI
import WebKit

// MARK: - Mermaid Block View

/// Renders Mermaid diagrams using WKWebView with bundled mermaid.min.js.
///
/// Security: diagram source reaches the page as JSON via `evaluateJavaScript`
/// (see MermaidWebView) — NEVER concatenated into the template HTML.
///
/// LazyVStack support: rendered diagrams are snapshotted into a static cache;
/// when the lazy container recreates this view during scroll, the snapshot is
/// shown instantly instead of re-running the WebView render (no flicker), and
/// the height is seeded from BlockHeightCache (no scroll jump).
///
/// Clicking the diagram opens a window-filling preview with pinch/button zoom.
struct MermaidBlockView: View {
    let blockId: String
    let source: String
    let theme: MarkdownTheme
    let heightCache: BlockHeightCache

    @State private var diagramHeight: CGFloat
    @State private var snapshot: NSImage?
    /// No snapshot at this zoom and width: the latest one of this diagram at
    /// another, shown over the web view until it has painted — a re-created
    /// row never flashes empty for the half second WebKit takes to render.
    @State private var standIn: NSImage?
    @State private var webViewPainted = false
    let fontScale: CGFloat
    let contentWidth: CGFloat
    let onEnlarge: (GraphicPreview) -> Void

    @State private var isHovered = false

    /// Padding, corner radius and the un-measured default height — see
    /// `BlockLayout.Mermaid` (shared with `BlockHeightMeasurer`).
    typealias Metrics = BlockLayout.Mermaid

    init(blockId: String, source: String, theme: MarkdownTheme, heightCache: BlockHeightCache,
         fontScale: CGFloat, contentWidth: CGFloat, onEnlarge: @escaping (GraphicPreview) -> Void) {
        self.blockId = blockId
        self.source = source
        self.theme = theme
        self.heightCache = heightCache
        self.fontScale = fontScale
        self.contentWidth = contentWidth
        self.onEnlarge = onEnlarge
        // The measurer's rule, in the measurer's order, so the first frame is
        // the table's row and the cell does not report the 200 pt default:
        // computed from the geometry of an earlier render, else this block's
        // last height, else the default.
        _diagramHeight = State(initialValue: MermaidGeometryStore.diagramHeight(
                                    source: source, isDark: theme.isDark, fontScale: fontScale,
                                    contentWidth: contentWidth)
                               ?? heightCache.height(for: blockId)
                               ?? Metrics.defaultHeight)
        let cached = MermaidSnapshotStore.image(
            source: MermaidSnapshotStore.screenKey(diagram: source, fontScale: fontScale, contentWidth: contentWidth),
            isDark: theme.isDark)
        _snapshot = State(initialValue: cached)
        _standIn = State(initialValue: cached == nil
                         ? MermaidSnapshotStore.latest(diagram: source, isDark: theme.isDark) : nil)
        if let cached {
            _diagramHeight = State(initialValue: cached.size.height)
            // The web view path seeds the cache through `onHeight`; this path
            // never runs it. Without the seed every re-measure after a re-parse
            // (zoom, theme) — which empties the cache — measures the diagram at
            // the 200 pt default again and it reports back on screen.
            heightCache.set(cached.size.height, for: blockId)
        }
    }

    var body: some View {
        ZStack(alignment: .topTrailing) {
            Group {
                if let snapshot {
                    // Re-created by LazyVStack after a previous successful render —
                    // show the cached bitmap, skip the WebView round-trip entirely.
                    Image(nsImage: snapshot)
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                        .frame(maxHeight: diagramHeight)
                        .frame(maxWidth: .infinity)
                } else {
                    ZStack {
                        MermaidWebView(
                            source: source,
                            isDark: theme.isDark,
                            fontScale: fontScale,
                            diagramHeight: $diagramHeight,
                            onHeight: { height in
                                heightCache.set(height, for: blockId)
                            },
                            onSnapshot: { image, rendered in
                                MermaidSnapshotStore.recordInlineSnapshot(
                                    image, rendered: rendered, diagram: source, isDark: theme.isDark,
                                    fontScale: fontScale, contentWidth: contentWidth)
                            },
                            onPainted: { webViewPainted = true }
                        )
                        if let standIn, !webViewPainted {
                            // The diagram at another zoom or width, scaled to
                            // the height this one will have (exact once it has
                            // rendered anywhere: `MermaidGeometryStore`).
                            Image(nsImage: standIn)
                                .resizable()
                                .aspectRatio(contentMode: .fit)
                                .frame(maxHeight: diagramHeight)
                                .frame(maxWidth: .infinity)
                                .allowsHitTesting(false)
                        }
                    }
                    .frame(height: diagramHeight)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: Metrics.cornerRadius))

            // A transparent button over the whole diagram: WKWebView swallows
            // mouse events, so a SwiftUI gesture on it would never fire. Wheel
            // events still reach the document (the button has no scroll view;
            // AppKit walks up to the table's), text selection INSIDE the inline
            // diagram is given up on purpose — the preview has it.
            Button { onEnlarge(.diagram(source, theme: theme)) } label: {
                Color.clear.contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Enlarge diagram")
            .help("Click to enlarge diagram")

            Button {
                onEnlarge(.diagram(source, theme: theme))
            } label: {
                Image(systemName: "arrow.up.left.and.arrow.down.right")
                    .font(.system(size: 11))
                    .foregroundColor(.secondary)
                    .padding(5)
                    .background(theme.codeBackgroundColor.opacity(0.85))
                    .clipShape(Capsule())
            }
            .buttonStyle(.plain)
            .focusable(false)
            .help("Zoom diagram")
            .opacity(isHovered ? 1 : 0)
            .padding(6)
        }
        .padding(.vertical, Metrics.verticalPadding)
        .documentHover { hovering in
            isHovered = hovering
        }
    }
}

// MARK: - Window-filling preview

/// Full-size diagram viewer: pinch-to-zoom (native WKWebView magnification)
/// plus explicit zoom buttons. Scrolling stays INSIDE this web view (it is a
/// plain WKWebView, not the scroll-passthrough subclass used inline).
struct MermaidZoomView: View {
    let source: String
    let theme: MarkdownTheme
    let onClose: () -> Void
    private var isDark: Bool { theme.isDark }
    @State private var controller = ZoomWebViewController()

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Text("Mermaid Diagram")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundColor(theme.textColor)
                Spacer()
                Button { controller.zoom(by: 1 / 1.25) } label: {
                    Image(systemName: "minus.magnifyingglass")
                }
                .help("Zoom out")
                Button { controller.resetZoom() } label: {
                    Image(systemName: "1.magnifyingglass")
                }
                .help("Fit diagram to window")
                Button { controller.zoom(by: 1.25) } label: {
                    Image(systemName: "plus.magnifyingglass")
                }
                .help("Zoom in")
                Divider().frame(height: 16)
                Button("Done", action: onClose)
                    .keyboardShortcut(.cancelAction)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)

            Divider()

            ZoomableMermaidWebView(source: source, isDark: isDark, controller: controller)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// Holds a weak reference to the preview's web view so toolbar buttons can
/// drive `magnification` directly (pinch gestures work natively alongside).
/// Main-thread by convention (button actions); not @MainActor for older-SDK
/// compatibility — see BlockHeightCache note in TextBlockView.swift.
final class ZoomWebViewController {
    weak var webView: WKWebView?

    func zoom(by factor: CGFloat) {
        guard let webView else { return }
        webView.magnification = min(8, max(0.25, webView.magnification * factor))
    }

    func resetZoom() {
        webView?.magnification = 1
    }
}

private struct ZoomableMermaidWebView: NSViewRepresentable {
    let source: String
    let isDark: Bool
    let controller: ZoomWebViewController

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> WKWebView {
        let webView = WKWebView(frame: .zero)
        webView.allowsMagnification = true
        webView.setValue(false, forKey: "drawsBackground")
        webView.navigationDelegate = context.coordinator
        controller.webView = webView

        if let templateURL = Bundle.main.url(forResource: "mermaid-template", withExtension: "html"),
           let templateHTML = try? String(contentsOf: templateURL, encoding: .utf8) {
            webView.loadHTMLString(templateHTML, baseURL: Bundle.main.resourceURL)
        }
        context.coordinator.pendingSource = source
        context.coordinator.pendingIsDark = isDark
        return webView
    }

    func updateNSView(_ webView: WKWebView, context: Context) {}

    final class Coordinator: NSObject, WKNavigationDelegate {
        var pendingSource: String?
        var pendingIsDark: Bool?

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            guard let source = pendingSource, let isDark = pendingIsDark else { return }
            // The inline template clips overflow and caps the SVG at container
            // width; the zoom view needs free panning of magnified content.
            webView.evaluateJavaScript("""
                var s = document.createElement('style');
                s.textContent = 'body{overflow:auto !important;} #output svg{max-width:none !important;}';
                document.head.appendChild(s);
                """, completionHandler: nil)
            guard let data = try? JSONSerialization.data(withJSONObject: source, options: [.fragmentsAllowed]),
                  let jsLiteral = String(data: data, encoding: .utf8) else { return }
            webView.evaluateJavaScript("renderDiagram(\(jsLiteral), \(isDark ? "true" : "false"), 1, true);",
                                       completionHandler: nil)
        }
    }
}

// MARK: - Scroll Passthrough WebView

/// WKWebView subclass that passes scroll events to the parent ScrollView
/// while keeping click/selection interactions working.
private class ScrollPassthroughWebView: WKWebView {
    override func scrollWheel(with event: NSEvent) {
        // Pass scroll events to the next responder (parent ScrollView)
        nextResponder?.scrollWheel(with: event)
    }
}

// MARK: - WKWebView Wrapper (inline rendering)

private struct MermaidWebView: NSViewRepresentable {
    let source: String
    let isDark: Bool
    let fontScale: CGFloat
    @Binding var diagramHeight: CGFloat
    let onHeight: (CGFloat) -> Void
    /// The page's snapshot and whether its render reported success
    /// (`BlockLayout.Mermaid.RenderReport`): only then may it print.
    let onSnapshot: (NSImage, Bool) -> Void
    /// The page has drawn a render (the snapshot delay has passed after its
    /// height message) — what a stand-in snapshot waits for.
    let onPainted: () -> Void

    func makeNSView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        // Through a weak forwarder: WebKit keeps the controller after the web
        // view is gone, and the coordinator's closures reach the document
        // view (T10: a closed diagram document stayed alive).
        let handler = WeakScriptMessageHandler(context.coordinator)
        config.userContentController.add(handler, name: "mermaidHeight")
        config.userContentController.add(handler, name: "mermaidGeometry")

        let webView = ScrollPassthroughWebView(frame: .zero, configuration: config)
        webView.setValue(false, forKey: "drawsBackground")
        webView.navigationDelegate = context.coordinator

        // Load the static template exactly once. The diagram source is delivered
        // separately via evaluateJavaScript — NEVER concatenated into the HTML.
        // Concatenation let a crafted code block break out of the JS string with
        // "</script>" and inject arbitrary markup; it also missed "\r" escaping,
        // which is a JS line terminator and silently killed rendering.
        if let templateURL = Bundle.main.url(forResource: "mermaid-template", withExtension: "html"),
           let templateHTML = try? String(contentsOf: templateURL, encoding: .utf8) {
            webView.loadHTMLString(templateHTML, baseURL: Bundle.main.resourceURL)
        }
        return webView
    }

    func updateNSView(_ webView: WKWebView, context: Context) {
        // Avoid re-rendering if content hasn't changed
        if context.coordinator.lastSource == source,
           context.coordinator.lastIsDark == isDark,
           context.coordinator.parent.fontScale == fontScale {
            return
        }
        context.coordinator.parent = self
        context.coordinator.lastSource = source
        context.coordinator.lastIsDark = isDark
        context.coordinator.renderIfReady(in: webView)
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    class Coordinator: NSObject, WKScriptMessageHandler, WKNavigationDelegate {
        var parent: MermaidWebView
        var lastSource: String?
        var lastIsDark: Bool?
        private var templateLoaded = false

        init(_ parent: MermaidWebView) { self.parent = parent }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            templateLoaded = true
            renderIfReady(in: webView)
        }

        /// Renders the pending diagram once both the template page and a source
        /// are available. The source travels as a JSON string literal, so quotes,
        /// backslashes, control characters and "</script>" all arrive in the
        /// page as inert data.
        func renderIfReady(in webView: WKWebView) {
            guard templateLoaded, let source = lastSource, let isDark = lastIsDark else { return }
            guard let data = try? JSONSerialization.data(withJSONObject: source, options: [.fragmentsAllowed]),
                  let jsLiteral = String(data: data, encoding: .utf8) else { return }
            webView.evaluateJavaScript("renderDiagram(\(jsLiteral), \(isDark ? "true" : "false"), \(parent.fontScale));",
                                       completionHandler: nil)
        }

        func userContentController(_ controller: WKUserContentController,
                                   didReceive message: WKScriptMessage) {
            if message.name == "mermaidGeometry" {
                // What the diagram's height follows from at any width and zoom
                // (`BlockLayout.Mermaid.diagramHeight`) — posted just before
                // the height, after every render.
                guard let body = message.body as? [String: Any],
                      let width = (body["naturalWidth"] as? NSNumber)?.doubleValue,
                      let height = (body["naturalHeight"] as? NSNumber)?.doubleValue,
                      let overhead = (body["overhead"] as? NSNumber)?.doubleValue,
                      let source = lastSource, let isDark = lastIsDark else { return }
                MermaidGeometryStore.set(.init(naturalWidth: width, naturalHeight: height,
                                               overhead: max(0, overhead)),
                                         source: source, isDark: isDark)
                return
            }
            guard let report = BlockLayout.Mermaid.RenderReport(messageBody: message.body),
                  let source = lastSource, let isDark = lastIsDark else { return }
            // The template says whether it rendered: a failure is marked, so
            // print prints its source and never renders it again; a success
            // clears the mark.
            MermaidSnapshotStore.recordOutcome(rendered: report.rendered, diagram: source, isDark: isDark)
            // A diagram that rendered posted its geometry just before this
            // (`reportGeometry`); a failed render posts none.
            guard let newHeight = BlockLayout.Mermaid.acceptedHeight(
                    reported: report.height,
                    rendered: MermaidGeometryStore.geometry(source: source, isDark: isDark) != nil)
            else { return }
            if abs(newHeight - parent.diagramHeight) > 1 {
                DispatchQueue.main.async {
                    self.parent.diagramHeight = newHeight
                    self.parent.onHeight(newHeight)
                }
            }
            // Snapshot the page for instant re-display when the lazy
            // container recreates this block. Small delay lets WebKit finish
            // painting the freshly inserted SVG.
            guard let webView = message.webView else { return }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self, weak webView] in
                guard let self, let webView else { return }
                self.parent.onPainted()
                // The report belongs to what the page showed then: a new
                // source or theme rendering in place since then is not it.
                guard self.lastSource == source, self.lastIsDark == isDark else { return }
                // Snapshot only a web view whose frame already matches the
                // height it reported. A row that is not laid out yet (created
                // below the fold, a cell AppKit has not placed) keeps its old
                // frame — 200 pt default, or the previous zoom's height — and
                // a snapshot taken then is the diagram plus blank space. That
                // bitmap would be cached under this scale/width key, and every
                // later re-creation of the block would seed its height from
                // it (`cached.size.height`), pinning the row at the wrong
                // height for good. When the frame catches up, the page's
                // resize listener reports again and this fires with a frame
                // that fits.
                guard abs(webView.frame.height - self.parent.diagramHeight) < 1 else { return }
                webView.takeSnapshot(with: WKSnapshotConfiguration()) { image, _ in
                    if let image {
                        self.parent.onSnapshot(image, report.rendered)
                    }
                }
            }
        }
    }
}
