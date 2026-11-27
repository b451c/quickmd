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

    /// Pictures of the distinct sources that rendered, [source: image], in
    /// Mermaid's dark theme when `isDark` (an export in a dark theme,
    /// `ExportOptions.isDark`), its light one otherwise.
    /// Sequential — documents rarely hold more than a handful of diagrams,
    /// and one WebView at a time keeps memory flat. `totalBudget` caps the
    /// whole document so a file full of slow diagrams cannot stall print or
    /// export.
    static func renderAll(sources: [String], width: CGFloat, isDark: Bool,
                          totalBudget: TimeInterval = 20) async -> [String: NSImage] {
        await DiagramPictures.collect(sources: sources, isDark: isDark, budget: totalBudget,
                                      now: { Date() }) { source, timeout in
            await renderOffscreen(source: source, width: width, isDark: isDark, timeout: timeout)
        }
    }

    /// `OffscreenMermaidRender.render`: a cancelled task (Print's window
    /// closed) ends the render in flight at once, as a timeout.
    private static func renderOffscreen(source: String, width: CGFloat, isDark: Bool,
                                        timeout: TimeInterval) async -> DiagramPictures.Outcome {
        await OffscreenMermaidRender.render(source: source, width: width, isDark: isDark, timeout: timeout)
    }
}
