import AppKit

// MARK: - PDF outline and page numbers (v1.17, T3c)
//
// Export as PDF writes an outline (the bookmarks sidebar of Preview and
// Acrobat) from the export's own headings, and can number its pages. Both are
// decided here, compiled into the tests; the page generator
// (`PDFExportManager.generateMultiPagePDF`, MarkdownExport.swift, outside the
// suite by design) only calls them. Nothing here moves a block: the outline
// reads where `PrintRhythm.paginate` put the headings, the numbers are drawn
// in the bottom margin after the page's blocks.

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
    /// Contents sidebar lists — a heading inside a quote or an alert is
    /// listed, a leaf under its section (1.17, `QuotedHeadings`), one inside
    /// a closed `<details>` too, as print shows it open).
    struct Heading: Equatable {
        /// The heading block's id (`MarkdownBlock.id`), or a quoted heading's
        /// (`QuotedHeadings.id(block:index:)`: its quote's block id and its
        /// place among the body's headings, `QuotedHeadings.split`).
        let id: String
        let level: Int
        /// `ToCEntry.shownTitle`: what Contents shows.
        let title: String
        /// `ToCEntry.opensSection`: false for a heading a list item owns
        /// (1.17, T5b) and for a quoted heading, each a leaf of the outline
        /// (`plan`).
        var opensSection = true
    }

    /// The export's headings, as the Contents sidebar lists them
    /// (`ToCEntry.entries`, `shownTitle` through the export's own renderer).
    static func headings(of blocks: [MarkdownBlock], renderer: MarkdownRenderer) -> [Heading] {
        ToCEntry.entries(of: blocks).map { entry in
            Heading(id: entry.id, level: entry.level, title: entry.shownTitle(renderer: renderer),
                    opensSection: entry.opensSection)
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
    /// and an H1 after H2s is a root of its own. A heading a list item owns
    /// (`opensSection` false) is never a parent: a leaf under the section
    /// that holds its list (the last heading that opens one, whatever its
    /// own level), and the next heading nests as if it were not there —
    /// `# Top⏎1. # Step⏎## Next` is Top(Step Next) (rev-t5a 3; Contents:
    /// `ToCEntry.outlineLevel`).
    ///
    /// A heading inside a quote or an alert (1.17, `QuotedHeadings`) opens
    /// where its line was found on its page (`found`, by its destination's
    /// name: `PrintedLinks.destinationName`), else at its quote's top.
    static func plan(headings: [Heading], measuredIDs: [String], slices: [PrintRhythm.Slice],
                     found: [String: (page: Int, y: CGFloat)] = [:]) -> [Node] {
        var measuredIndex: [String: Int] = [:]
        for (index, id) in measuredIDs.enumerated() where measuredIndex[id] == nil {
            measuredIndex[id] = index
        }
        // The first slice of each measured block: where its top is.
        var top: [Int: (page: Int, y: CGFloat)] = [:]
        for slice in slices where slice.offset == 0 && top[slice.block] == nil {
            top[slice.block] = (slice.page, slice.y)
        }

        let placed: [(node: Node, isLeaf: Bool)] = headings.compactMap { heading in
            if let line = found[PrintedLinks.destinationName(heading.id)] {
                return (Node(title: heading.title, level: heading.level, page: line.page, y: line.y),
                        !heading.opensSection)
            }
            let block = QuotedHeadings.split(heading.id)?.block ?? heading.id
            guard let index = measuredIndex[block], let place = top[index] else { return nil }
            return (Node(title: heading.title, level: heading.level, page: place.page, y: place.y),
                    !heading.opensSection)
        }
        // Each node takes the nodes after it that are deeper than it, up to
        // the next one at its level or shallower. A leaf counts as deeper
        // than every heading (the open node takes it) and takes nothing.
        func nodes(from index: inout Int, deeperThan level: Int) -> [Node] {
            var result: [Node] = []
            while index < placed.count, placed[index].isLeaf || placed[index].node.level > level {
                var node = placed[index].node
                let isLeaf = placed[index].isLeaf
                index += 1
                if !isLeaf { node.children = nodes(from: &index, deeperThan: node.level) }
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
        destinationTop(blockTop: node.y, pageHeight: pageHeight, topMargin: topMargin)
    }

    /// The same for a block whose top is `blockTop` points below the top of
    /// the page's content area (`PrintRhythm.Slice.y`): an in-document link
    /// opens its heading where the heading's bookmark does (`PrintedLinkPlan`).
    static func destinationTop(blockTop: CGFloat, pageHeight: CGFloat, topMargin: CGFloat) -> CGFloat {
        min(pageHeight, pageHeight - topMargin - blockTop + headroom)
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

/// Page numbers: plain "3", centred in the bottom margin, in the palette's
/// secondary text colour and the options' body font. Drawn after the page's
/// blocks, outside every block's clip; the content area never changes, so
/// no block moves when they are on (`PrintRhythm.paginate` never sees them).
enum PageNumbers {

    /// The number's size.
    static let fontSize: CGFloat = 10

    /// Whether page `index` (0-based) of `pageCount` carries a number. A
    /// document of ONE page gets none: a lone "1" tells nothing.
    static func shows(pageCount: Int) -> Bool { pageCount > 1 }

    /// The text of page `index` (0-based).
    static func text(page index: Int) -> String { String(index + 1) }

    /// Where a number of `size` goes, in PDF points (origin bottom left):
    /// centred across the page and in the bottom margin's height, rounded
    /// to whole points.
    static func rect(for size: CGSize, pageWidth: CGFloat, bottomMargin: CGFloat) -> CGRect {
        CGRect(x: ((pageWidth - size.width) / 2).rounded(), y: ((bottomMargin - size.height) / 2).rounded(),
               width: size.width, height: size.height)
    }

    /// The number as drawn: the options' body font at `fontSize`, in
    /// `color(options:)`.
    static func attributed(page index: Int, options: ExportOptions) -> NSAttributedString {
        NSAttributedString(string: text(page: index), attributes: [
            .font: options.theme.fonts.appKit(size: fontSize),
            .foregroundColor: color(options: options),
        ])
    }

    /// The least contrast a number may have on its page (WCAG AA for text).
    static let minimumContrast: CGFloat = 4.5

    /// The number's colour (owner's rule, T3c review C3; one rule, no
    /// exception — 2026-11-27): the palette's secondary text role when it
    /// reads on the page at `minimumContrast` or more, else the text role.
    /// Some themes' secondary role is nearly the page (Nord 1.69 : 1, Dracula
    /// 3.03 : 1), and the standard look's grey reads at 3.98 : 1 only, so the
    /// default page number is in the text role: its smaller size keeps it
    /// quiet, and a black folio is what print does. Resolved on the page's
    /// side.
    static func color(options: ExportOptions) -> NSColor {
        let secondary = options.palette.nsColor(options.palette.secondaryText)
        let page = options.palette.nsColor(options.palette.page)
        return contrast(secondary, on: page) >= minimumContrast
            ? secondary : options.palette.nsColor(options.palette.text)
    }

    /// WCAG contrast ratio of `ink` (over `page`, when it is translucent)
    /// on `page`: (L1 + 0.05) / (L2 + 0.05) of their relative luminances.
    static func contrast(_ ink: NSColor, on page: NSColor) -> CGFloat {
        guard let ink = ink.usingColorSpace(.sRGB), let page = page.usingColorSpace(.sRGB) else { return 0 }
        func linear(_ component: CGFloat) -> CGFloat {
            component <= 0.04045 ? component / 12.92 : pow((component + 0.055) / 1.055, 2.4)
        }
        func luminance(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat) -> CGFloat {
            0.2126 * linear(r) + 0.7152 * linear(g) + 0.0722 * linear(b)
        }
        let alpha = ink.alphaComponent
        let blended = [(ink.redComponent, page.redComponent), (ink.greenComponent, page.greenComponent),
                       (ink.blueComponent, page.blueComponent)].map { alpha * $0.0 + (1 - alpha) * $0.1 }
        let a = luminance(blended[0], blended[1], blended[2])
        let b = luminance(page.redComponent, page.greenComponent, page.blueComponent)
        return (max(a, b) + 0.05) / (min(a, b) + 0.05)
    }

    /// Draws page `index`'s number into `context` (a PDF page being drawn,
    /// unflipped, after its blocks).
    static func draw(page index: Int, in context: CGContext, options: ExportOptions,
                     pageWidth: CGFloat, bottomMargin: CGFloat) {
        let number = attributed(page: index, options: options)
        let place = rect(for: number.size(), pageWidth: pageWidth, bottomMargin: bottomMargin)
        context.saveGState()
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        number.draw(at: place.origin)
        NSGraphicsContext.restoreGraphicsState()
        context.restoreGState()
    }
}
