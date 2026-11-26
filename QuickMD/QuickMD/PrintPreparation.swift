import AppKit

// MARK: - Print / PDF preparation
//
// File ▸ Print and File ▸ Export as PDF draw the same pages: both hand the
// page generator (`PDFExportManager.generateMultiPagePDF`, MarkdownExport.swift)
// a `PrintableDocument`, and the only way to get one is `PrintPreparation.prepare`.
// Until 1.17 Print called a generator overload that parsed the text itself and
// passed no diagram pictures, so every Mermaid diagram printed as its source
// while Export drew it. MarkdownExport.swift and MermaidPDFRenderer.swift are
// not in the test target (by design), so the decisions live here, compiled
// into both targets, and the diagram renderer is handed in.

/// What the page generator receives: the document parsed for print, and a
/// picture for every Mermaid diagram that rendered.
struct PrintableDocument {
    /// The light parse at 1.0 zoom with the Settings fonts
    /// (`MarkdownBlockParser(colorScheme: .light)`): print and PDF never take
    /// the window's theme or zoom (constraints "Document fonts", "Default zoom").
    let blocks: [MarkdownBlock]
    /// Rendered diagrams by their source, as `MermaidPDFRenderer.renderAll`
    /// returns them. A source without an entry failed or ran out of time.
    let diagramImages: [String: NSImage]

    /// Only `PrintPreparation.prepare` builds one, so no caller can reach the
    /// generator with diagrams that were never asked for.
    fileprivate init(blocks: [MarkdownBlock], diagramImages: [String: NSImage]) {
        self.blocks = blocks
        self.diagramImages = diagramImages
    }

    /// The picture `block` prints as; nil when it prints its source instead —
    /// it is not a diagram, or its render failed or timed out (the styled code
    /// block, as before; the rest of the document prints either way).
    func diagramImage(for block: MarkdownBlock) -> NSImage? {
        guard case .mermaidDiagram(let source) = block.content else { return nil }
        return diagramImages[source]
    }
}

enum PrintPreparation {

    /// The diagram sources that need a picture: every `.mermaidDiagram`
    /// block, in document order, repeated sources included —
    /// `MermaidPDFRenderer.renderAll` renders each distinct source once.
    /// Blocks inside a closed `<details>` count: print shows every section open.
    static func diagramSources(in blocks: [MarkdownBlock]) -> [String] {
        blocks.compactMap { block in
            if case .mermaidDiagram(let source) = block.content { return source }
            return nil
        }
    }

    /// Parses `documentText` for print and renders its diagrams — the ONE
    /// preparation Print and Export as PDF share. `renderDiagrams` is
    /// `MermaidPDFRenderer.renderAll` in the app: asynchronous (an offscreen
    /// web view per diagram, at most 20 s per document), so the main thread
    /// stays free while it runs. A document without diagrams never asks it.
    @MainActor
    static func prepare(documentText: String,
                        renderDiagrams: @MainActor ([String]) async -> [String: NSImage]) async
        -> PrintableDocument {
        let blocks = MarkdownBlockParser(colorScheme: .light).parse(documentText)
        let sources = diagramSources(in: blocks)
        let images = sources.isEmpty ? [:] : await renderDiagrams(sources)
        return PrintableDocument(blocks: blocks, diagramImages: images)
    }
}

/// The windows whose print is being prepared (`PrintManager`): between ⌘P
/// and the print panel the diagrams render while the app stays usable, and a
/// second Print of the same window in that time is refused — it would put a
/// second panel on the window when both finish. Other windows print freely.
/// Keyed by window identity; nil = no key window.
struct PrintsInPreparation {
    private var windows: Set<ObjectIdentifier?> = []

    /// Starts a preparation for `window`; false while one already runs.
    mutating func begin(_ window: ObjectIdentifier?) -> Bool {
        windows.insert(window).inserted
    }

    mutating func end(_ window: ObjectIdentifier?) {
        windows.remove(window)
    }
}
