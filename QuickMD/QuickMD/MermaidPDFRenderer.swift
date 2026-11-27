import AppKit

// MARK: - Mermaid PDF Renderer

/// Renders Mermaid diagrams to bitmaps for print and PDF export, independent
/// of the document view. Which diagrams it renders, and which pictures print
/// may use, is `DiagramPictures.collect` (PrintPreparation.swift, tested): a
/// picture only ever comes from a render whose template REPORTED success
/// (`BlockLayout.Mermaid.RenderReport`), inline or here; a diagram whose last
/// render failed prints its source and is not rendered again. Slow path:
/// `OffscreenDiagramSession`, ONE offscreen page for the whole job loading the
/// bundled template once — the diagram source travels as JSON via
/// `evaluateJavaScript`, NEVER concatenated into the HTML (constraints.md).
/// Any failure (timeout, mermaid parse error) yields no image and the caller
/// keeps the styled-code fallback, so print and export can never get stuck
/// or embed an error screenshot; what had no time is counted
/// (`DiagramPictures.Collected.outOfTime`) and the window says so.
@MainActor
final class MermaidPDFRenderer {

    /// Pictures of the distinct sources that rendered, in Mermaid's dark
    /// theme when `isDark` (an export in a dark theme, `ExportOptions.isDark`),
    /// its light one otherwise, one after another on one page (memory stays
    /// flat: one web view). `totalBudget` caps the
    /// document's time WITHOUT an answer, so a file full of diagrams that
    /// never finish cannot stall print or export, while every diagram that
    /// does finish is drawn (`DiagramPictures`), within the job's 60 s
    /// (`DiagramPictures.jobLimit`). The page opens at the first
    /// diagram that needs a render (none when every picture is cached) and is
    /// closed before this returns — also when the job was cancelled.
    static func renderAll(sources: [String], width: CGFloat, isDark: Bool,
                          totalBudget: TimeInterval = 20) async -> DiagramPictures.Collected {
        let session = OffscreenDiagramSession(width: width, isDark: isDark)
        let collected = await DiagramPictures.collect(sources: sources, isDark: isDark, budget: totalBudget,
                                                      now: { Date() }) { source, timeout in
            await session.render(source, timeout: timeout)
        }
        session.close()
        return collected
    }
}
