import AppKit

// MARK: - PDF outline (v1.17, T3c)
//
// Export as PDF writes an outline (the bookmarks sidebar of Preview and
// Acrobat) from the export's own headings. It is decided here, compiled into
// the tests; the page generator (`PDFExportManager.generateMultiPagePDF`,
// MarkdownExport.swift, outside the suite by design) only calls it. Nothing
// here moves a block: the outline reads where `PrintRhythm.paginate` put the
// headings.

/// Where each heading of the export lands, as a tree.
enum PDFOutlinePlan {

    /// One bookmark: the heading's shown title, its page (0-based) and the
    /// top of its block in points from the top of the page's CONTENT area
    /// (`PrintRhythm.Slice.y`), with the headings under it.
    struct Node: Equatable {
        let title: String
        let level: Int
        let page: Int
        let y: CGFloat
        var children: [Node] = []
    }

    /// A heading of the export's parse (`ToCEntry.entries`: exactly what the
    /// Contents sidebar lists — a heading inside a quote is quote text, one
    /// inside a closed `<details>` is listed, as print shows it open).
    struct Heading: Equatable {
        /// The block's id (`MarkdownBlock.id`).
        let id: String
        let level: Int
        /// `ToCEntry.shownTitle`: what Contents shows.
        let title: String
    }

    /// The export's headings, as the Contents sidebar lists them
    /// (`ToCEntry.entries`, `shownTitle` through the export's own renderer).
    static func headings(of blocks: [MarkdownBlock], renderer: MarkdownRenderer) -> [Heading] {
        ToCEntry.entries(of: blocks).map { entry in
            Heading(id: entry.id, level: entry.level, title: entry.shownTitle(renderer: renderer))
        }
    }

    /// The outline of `headings`, placed by `slices` (`PrintRhythm.paginate`),
    /// whose `block` indexes `measuredIDs` — the ids of the blocks that were
    /// MEASURED, in order. A block whose measure failed is not printed
    /// (`generateMultiPagePDF` drops it), so its index is not the parse's: a
    /// heading is found by id, and a heading that was not printed gets no
    /// bookmark (the ones under it go to the nearest shallower heading).
    ///
    /// Nesting: a heading goes under the nearest heading before it with a
    /// SHALLOWER level; none → the root. So a skipped level (H1 → H3) hangs
    /// under the H1, a document that starts at H2 has its H2s at the root,
    /// and an H1 after H2s is a root of its own.
    static func plan(headings: [Heading], measuredIDs: [String], slices: [PrintRhythm.Slice]) -> [Node] {
        var measuredIndex: [String: Int] = [:]
        for (index, id) in measuredIDs.enumerated() where measuredIndex[id] == nil {
            measuredIndex[id] = index
        }
        // The first slice of each measured block: where its top is.
        var top: [Int: (page: Int, y: CGFloat)] = [:]
        for slice in slices where slice.offset == 0 && top[slice.block] == nil {
            top[slice.block] = (slice.page, slice.y)
        }

        let placed: [Node] = headings.compactMap { heading in
            guard let index = measuredIndex[heading.id], let place = top[index] else { return nil }
            return Node(title: heading.title, level: heading.level, page: place.page, y: place.y)
        }
        // Each node takes the nodes after it that are deeper than it, up to
        // the next one at its level or shallower.
        func nodes(from index: inout Int, deeperThan level: Int) -> [Node] {
            var result: [Node] = []
            while index < placed.count, placed[index].level > level {
                var node = placed[index]
                index += 1
                node.children = nodes(from: &index, deeperThan: node.level)
                result.append(node)
            }
            return result
        }
        var index = 0
        return nodes(from: &index, deeperThan: 0)
    }
}

/// Writes the plan and the title into the PDF while CoreGraphics writes it:
/// the outline through `CGPDFContextSetOutline` (its dictionary is
/// documented in CGPDFDocument.h: `kCGPDFOutlineTitle`, `…Destination` a
/// 1-based page, `…DestinationRect`, `…Children`), the title through the
/// context's info dictionary. One pass: the pages are drawn exactly as
/// without them. (PDFKit's `outlineRoot` + `dataRepresentation()` was the
/// plan; on macOS 27.2 PDFKit writes no outline at all — probe 2026-11-27 —
/// and it would rewrite the whole file.)
enum PDFOutlineWriter {

    /// Above the heading's block the viewer keeps this much of the page, so
    /// the title is not flush with the window's top edge.
    static let headroom: CGFloat = 12

    /// The PDF context's info dictionary: the title, or nothing (Print).
    static func auxiliaryInfo(title: String?) -> CFDictionary? {
        guard let title, !title.isEmpty else { return nil }
        return [kCGPDFContextTitle: title] as CFDictionary
    }

    /// The top of the page area a bookmark opens at, in PDF points (origin
    /// bottom left): the block's top plus `headroom`, never above the page.
    static func destinationTop(of node: PDFOutlinePlan.Node, pageHeight: CGFloat, topMargin: CGFloat) -> CGFloat {
        min(pageHeight, pageHeight - topMargin - node.y + headroom)
    }

    /// `nodes` as CoreGraphics' outline dictionary. Each bookmark opens its
    /// page at `destinationTop` (CoreGraphics writes `/XYZ 0 top null`: the
    /// left edge, the viewer's zoom kept); a bookmark with children is
    /// written open, so the viewer shows the whole tree.
    static func outline(_ nodes: [PDFOutlinePlan.Node], pageHeight: CGFloat, topMargin: CGFloat) -> CFDictionary {
        func entries(_ nodes: [PDFOutlinePlan.Node]) -> [[String: Any]] {
            nodes.map { node in
                var entry: [String: Any] = [
                    kCGPDFOutlineTitle as String: node.title,
                    kCGPDFOutlineDestination as String: node.page + 1,
                    kCGPDFOutlineDestinationRect as String: CGRect(
                        x: 0, y: destinationTop(of: node, pageHeight: pageHeight, topMargin: topMargin),
                        width: 0, height: 0).dictionaryRepresentation,
                ]
                if !node.children.isEmpty { entry[kCGPDFOutlineChildren as String] = entries(node.children) }
                return entry
            }
        }
        return [kCGPDFOutlineChildren as String: entries(nodes)] as CFDictionary
    }

    /// Sets the outline on a PDF context before it is closed; nothing for
    /// no headings.
    static func write(_ nodes: [PDFOutlinePlan.Node], to context: CGContext, pageHeight: CGFloat,
                      topMargin: CGFloat) {
        guard !nodes.isEmpty else { return }
        CGPDFContextSetOutline(context, outline(nodes, pageHeight: pageHeight, topMargin: topMargin))
    }
}
