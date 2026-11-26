import AppKit

// MARK: - Mermaid PDF Renderer

/// Renders Mermaid diagrams to bitmaps for print and PDF export, independent
/// of the document view. Which diagrams it renders, and which pictures print
/// may use, is `DiagramPictures.collect` (PrintPreparation.swift, tested): a
/// picture only ever comes from a render whose template REPORTED success
/// (`BlockLayout.Mermaid.RenderReport`), inline or here; a diagram whose last
/// render failed prints its source and is not rendered again. Slow path:
/// `OffscreenMermaidRender`, a WKWebView loading the bundled template — the diagram source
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

    /// A cancelled task (Print's window closed) ends the render in flight at
    /// once, as a timeout; `DiagramPictures.collect` then starts no more.
    private static func renderOffscreen(source: String, width: CGFloat,
                                        timeout: TimeInterval) async -> DiagramPictures.Outcome {
        let inFlight = InFlightRender()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                var render: OffscreenMermaidRender!
                render = OffscreenMermaidRender(source: source, width: width, timeout: timeout) { outcome in
                    // The render releases this closure after calling it
                    // (OffscreenMermaidRender.finish): no cycle, no leak.
                    Self.active.remove(render)
                    inFlight.render = nil
                    continuation.resume(returning: outcome)
                }
                Self.active.insert(render)
                inFlight.render = render
                render.start()
            }
        } onCancel: {
            // Runs after the body above (both on the main actor), so the
            // render is set by then.
            Task { @MainActor in inFlight.render?.cancel() }
        }
    }
}

/// The render a task is waiting for, for its cancellation handler.
@MainActor
private final class InFlightRender {
    var render: OffscreenMermaidRender?
}
