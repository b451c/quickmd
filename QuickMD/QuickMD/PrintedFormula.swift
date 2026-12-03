import AppKit
import SwiftUI

// MARK: - Formulas in print / PDF (v1.17): outlines, never bitmaps
//
// `ImageRenderer` puts every SwiftUI `Image` into the PDF as a bitmap of the
// image's own pixels, and a formula's image (`MathFormula.rendered`) is drawn
// on demand — so until 1.17 every printed formula became a bitmap of ONE
// pixel per point, blurry as soon as the PDF was zoomed. What a printed
// formula is drawn as is decided here, so the printable views
// (`MarkdownExport.swift`) cannot decide it differently.
//
// Every formula — inline (it must ride SwiftUI `Text` as an `Image`,
// constraint 7) and display alike — is laid out as a transparent PLACEHOLDER:
// release's image of the formula with nothing drawn in it, the same size,
// alignment rectangle and scaled copy (`inline`, `display`). So every line,
// height and break is release's, and the placeholder stands where release's
// picture stood — a picture to everything that reads the page (a cut's ink,
// a formula in link text). The formula is drawn over it as OUTLINES: the
// engine's own drawing with every glyph a filled path in its colour
// (`MathFormula.drawUpright` `asPaths`), each glyph written once into the PDF
// as a form and placed at every use (`MTDisplay.GlyphForms`). Sharp at any
// zoom, and the PDF's text stays the document's prose: glyphs as text would
// leave math-italic fragments out of order ("∫1 / 𝑥2𝑑𝑥 / 0" for ∫₀¹ x² dx)
// that a search or a copy across the formula picks up, and would embed two
// math font subsets in every document with a formula.
//
// Where a placeholder landed is known only once SwiftUI has drawn the block:
// the block is drawn once onto a scratch page — its first drawing, so each
// placeholder reports itself as SwiftUI draws it (`Overlay`) — and the page
// read back (`Overlay.locate`): a printed page's blocks together, on one
// scratch document (`locate`), a block taller than a page when it is
// measured (its cuts are read there), a table's rows by the renderer that
// draws them. That scratch page is the block's only extra drawing: its cuts
// and its links are read from it too. Every drawing of the block on a page
// then draws its formulas over it (`render`, `Overlay.draw`).
// Main thread only, like the engine and the page loop that call it.

enum PrintedFormula {

    // MARK: Placeholders

    /// A display formula as print lays it out, filling `size` (its layout's
    /// size in its box, `blockSize`): release's image of it, resized to
    /// `size`, with nothing drawn in it — the formula is drawn over it
    /// (`Overlay`). Registered with the block being laid out
    /// (`Overlay.collecting`); laid out outside it, a placeholder no page
    /// draws.
    static func display(_ typeset: MathFormula.Typeset, size: CGSize) -> some View {
        let overlay = Overlay.forNextFormula()
        let image = placeholder(typeset, reportingTo: overlay)
        overlay?.formulas.append(Overlay.Formula(typeset: typeset, size: size))
        #if DEBUG
        work.placeholders.record()
        #endif
        return Image(nsImage: image)
            .resizable()
            .frame(width: size.width, height: size.height)
    }

    /// An inline formula as print lays it out: `image`, a transparent
    /// picture of the formula's size (or fitted size), riding `Text` exactly
    /// as the formula's image did, `descent` below the baseline. The formula
    /// itself is drawn over it once the block is drawn (`Overlay`).
    struct Inline {
        let image: NSImage
        let descent: CGFloat
    }

    /// `latex` as an inline formula at `fontSize` in `color` on `background`,
    /// fitted into `maxWidth` by the screen's rule; nil when it does not
    /// typeset, draws nothing (`MathInk`, the italic literal as on screen) or
    /// would shrink below half (the source, `FittingMathAttachment`).
    /// Registered with the block being laid out (`Overlay.collecting`); laid
    /// out outside it (a table band's height) a placeholder no page draws.
    static func inline(_ latex: String, fontSize: CGFloat, color: NSColor, background: NSColor,
                       maxWidth: CGFloat) -> Inline? {
        guard let typeset = MathFormula.typeset(latex, fontSize: fontSize, textColor: color, background: background,
                                                labelMode: .text, textAlignment: .left) else { return nil }
        let overlay = Overlay.forNextFormula()
        let placeholder = placeholder(typeset, reportingTo: overlay)
        guard MathInk.drawsSomething(latex, image: placeholder),
              let size = fitted(typeset.size, maxWidth: maxWidth) else { return nil }
        let image: NSImage
        if size == typeset.size {
            image = placeholder
        } else {
            image = placeholder.copy() as? NSImage ?? placeholder
            image.size = size
        }
        overlay?.formulas.append(Overlay.Formula(typeset: typeset, size: size))
        #if DEBUG
        work.placeholders.record()
        #endif
        return Inline(image: image, descent: typeset.descent * size.height / typeset.size.height)
    }

    /// Release's image of `typeset` (`MathFormula.rendered`: its size and
    /// alignment rectangle) drawing nothing: when SwiftUI draws it — it
    /// rasterizes a picture once, the first time the block is drawn, the
    /// scratch page — it tells `overlay` it is the formula registered next
    /// (`Overlay.drawn`): a formula is known by when it is drawn, never by
    /// when it was laid out (a table lays its cells out in an order of its
    /// own).
    private static func placeholder(_ typeset: MathFormula.Typeset, reportingTo overlay: Overlay?) -> NSImage {
        let index = overlay?.formulas.count ?? 0
        let image = NSImage(size: typeset.size, flipped: false) { [weak overlay] _ in
            overlay?.drawn.append(index)
            return true
        }
        image.alignmentRect = typeset.alignment
        return image
    }

    /// The size a `$$` block's layout is drawn at in its box
    /// (`MathFormula.displayBlock`): the box's width — the layout's own scale
    /// (the 0.7 floor, or the column) — and the height following.
    static func blockSize(_ layout: MathFormula.Typeset, box: CGRect) -> CGSize {
        CGSize(width: box.width, height: layout.size.height * box.width / max(layout.size.width, 1))
    }

    /// `size` fitted into `maxWidth` by the screen's rule
    /// (`FittingMathAttachment`): as is, scaled down to fit, or — below
    /// half its size — nil (the caller prints the source).
    static func fitted(_ size: CGSize, maxWidth: CGFloat) -> CGSize? {
        guard size.width > maxWidth else { return size }
        guard !FittingMathAttachment.showsSource(width: size.width, availableWidth: maxWidth) else { return nil }
        return CGSize(width: maxWidth, height: size.height * maxWidth / size.width)
    }

    // MARK: Drawing a block with its formulas

    /// One render of a printed block on its page, its formulas over it:
    /// `measured`, the formulas the renderer collected when it measured the
    /// block (`PrintedLayout.measureKeepingRenderer`), found by then — or,
    /// nil, a renderer made for this drawing (a table's, a page's rows),
    /// whose formulas are collected while it lays the block out and found on
    /// a scratch page drawn first from this render. `body` gets the block's
    /// size, `draw` (the block and its formulas over it), `bare` (the block
    /// alone, to draw a scratch page of its own: links) and the scratch page
    /// its formulas were found on (nil: none — no formula). A block without
    /// formulas is drawn exactly as before: `draw` is `bare`, no scratch page.
    /// Formulas not found (no scratch page could be made): the block is not
    /// drawn, and the export fails on its drawn count — never a page with
    /// empty placeholders.
    @MainActor
    static func render<Content: View>(_ renderer: ImageRenderer<Content>, formulas measured: Overlay?,
                                      _ body: (_ size: CGSize, _ draw: (CGContext) -> Void,
                                               _ bare: (CGContext) -> Void, _ scratch: PrintedScratchPage?) -> Void) {
        func drawing(_ size: CGSize, _ renderInContext: (CGContext) -> Void, _ formulas: Overlay?) {
            // Called only inside the render's callback, as ImageRenderer requires.
            withoutActuallyEscaping(renderInContext) { bare in
                guard let formulas else {
                    body(size, bare, bare, nil)
                    return
                }
                body(size, { context in
                    bare(context)
                    formulas.draw(in: context)
                }, bare, formulas.scratch)
            }
        }
        if let measured {
            guard measured.isFound else { return }
            renderer.render { size, renderInContext in drawing(size, renderInContext, measured) }
            return
        }
        Overlay.collecting {
            renderer.render { size, renderInContext in
                guard let formulas = Overlay.collected else {
                    drawing(size, renderInContext, nil)
                    return
                }
                guard formulas.locate(size: size, draw: renderInContext) != nil else { return }
                drawing(size, renderInContext, formulas)
            }
        }
    }

    /// Finds the formulas of measured blocks not found yet (`Overlay.isFound`
    /// false: a printed page's blocks, before the page draws them): each
    /// block drawn by its own renderer — its first drawing — onto ONE scratch
    /// document, a page each, written and read once (`PrintedScratchPage.Batch`).
    /// A block left unfound (no scratch document could be made) is not
    /// drawn (`render`): the export fails, never a page without formulas.
    @MainActor
    static func locate<Content: View>(_ blocks: [(renderer: ImageRenderer<Content>, formulas: Overlay)]) {
        guard !blocks.isEmpty else { return }
        #if DEBUG
        work.scratches.record()
        #endif
        autoreleasepool {
            guard let batch = PrintedScratchPage.Batch() else { return }
            // The blocks whose renderer handed a drawing, in the batch's order.
            var drawn: [Overlay] = []
            for block in blocks {
                block.renderer.render { size, draw in
                    batch.add(size: size, drawing: draw)
                    drawn.append(block.formulas)
                }
            }
            for (formulas, page) in zip(drawn, batch.close()) {
                formulas.locate(on: page)
            }
        }
    }

    /// The formulas of one block: registered while the block's view is laid
    /// out (`inline`, `display`) — in whatever order and as often as SwiftUI
    /// evaluates its views (a table's last cell may come first) — found on a
    /// scratch page, the block's first drawing (`locate`), drawn over the
    /// block in its coordinates on every page it prints on (`draw`).
    final class Overlay {
        struct Formula {
            let typeset: MathFormula.Typeset
            let size: CGSize
        }

        /// Whether a block is being laid out with its formulas collected
        /// (`collecting`), and the overlay its first formula made.
        private static var isCollecting = false
        private static var current: Overlay?

        fileprivate var formulas: [Formula] = []
        /// The registered formulas whose placeholder SwiftUI drew, in the
        /// order it drew them (each rasterizes once, when first drawn).
        fileprivate var drawn: [Int] = []
        private var placed: [(typeset: MathFormula.Typeset, rect: CGRect)] = []
        /// The page the block was first drawn on, to find its formulas; its
        /// links are found there too (`PrintedLinks.locate(_:on:)`).
        private(set) var scratch: PrintedScratchPage?

        /// `body` — one block's `ImageRenderer.render` — with its formulas
        /// collected: `collected` inside the render's callback.
        static func collecting<T>(_ body: () throws -> T) rethrows -> T {
            let outer = (isCollecting, current)
            isCollecting = true
            current = nil
            defer { (isCollecting, current) = outer }
            return try body()
        }

        /// The formulas of the block being laid out (`collecting`); nil
        /// when it has none — then no formula code runs for it.
        static var collected: Overlay? {
            guard let current, !current.formulas.isEmpty else { return nil }
            return current
        }

        /// The overlay the next formula of the block being laid out goes
        /// to — made by its first; nil outside `collecting`.
        fileprivate static func forNextFormula() -> Overlay? {
            guard isCollecting else { return nil }
            if current == nil { current = Overlay() }
            return current
        }

        /// Whether its formulas were found (`locate`): only then is the
        /// block drawn (`PrintedFormula.render`).
        var isFound: Bool { scratch != nil }

        /// Where each formula landed: `draw` (the render callback's) into a
        /// scratch page of `size` — the first drawing of the block, so each
        /// placeholder drawn reports itself in drawing order — read back
        /// (`locate(on:)`). The scratch page, kept for the block's cuts and
        /// links; nil when none could be made.
        @discardableResult
        func locate(size: CGSize, draw: (CGContext) -> Void) -> PrintedScratchPage? {
            #if DEBUG
            work.scratches.record()
            #endif
            guard let page = PrintedScratchPage(size: size, drawing: draw) else { return nil }
            locate(on: page)
            return page
        }

        /// Where each formula landed on `page`, the block's first drawing
        /// (one page of a printed page's batch, or its own): its placeholders
        /// read back in drawing order (`PrintedScratchPage.placeholders`) and
        /// paired with the formulas in the order their placeholders reported
        /// themselves (`match`).
        func locate(on page: PrintedScratchPage) {
            placed = []
            scratch = page
            let order = drawn.filter { formulas.indices.contains($0) }
            for (position, rect) in Self.match(order.map { formulas[$0].size }, found: page.placeholders) {
                placed.append((formulas[order[position]].typeset, rect))
            }
            #if DEBUG
            work.formulasPlaced.record(placed.count)
            #endif
        }

        /// The formulas over the block just drawn into `context` (the
        /// block's coordinates, y up, as the render callback drew it). Only
        /// those the context shows (its clip: a slice of a block taller than
        /// a page draws its own part); outlines outside it would only add
        /// to the page's bytes.
        func draw(in context: CGContext) {
            let shown = context.boundingBoxOfClipPath
            for (typeset, rect) in placed where rect.intersects(shown) {
                Self.drawFormula(typeset, in: rect, context: context)
            }
        }

        /// `typeset` as outlines filling `rect` (y up), where its image drew
        /// it (`MathFormula.rendered`), cut at its edge as the image was: the
        /// engine's ink may pass its box by a fraction of a point
        /// (`\sqrt[3]{x+1}` at 20 pt: half a point to the right), and nothing
        /// may reach the next word or line (G4). The engine sets its colours
        /// on the current AppKit context, so that is this one while it draws.
        static func drawFormula(_ typeset: MathFormula.Typeset, in rect: CGRect, context: CGContext) {
            guard typeset.size.width > 0, typeset.size.height > 0 else { return }
            #if DEBUG
            work.formulasDrawn.record()
            #endif
            context.saveGState()
            context.clip(to: rect)
            context.translateBy(x: rect.minX, y: rect.minY)
            context.scaleBy(x: rect.width / typeset.size.width, y: rect.height / typeset.size.height)
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
            MathFormula.drawUpright(typeset.display, in: context, asPaths: true)
            NSGraphicsContext.restoreGraphicsState()
            context.restoreGState()
        }

        /// Which placeholder of a scratch page is which drawn formula: `found`
        /// (the page's clear pictures, in drawing order) against the `sizes`
        /// of the formulas SwiftUI drew, in the order it drew them. Both run
        /// in drawing order: a placeholder is the next formula when it has
        /// that formula's size within a point — SwiftUI draws a picture on
        /// whole points, so a formula scaled to 198.1 pt is drawn 198 wide,
        /// where its image was too — and is skipped otherwise (a clear
        /// picture of the block's own). Position in `sizes` → rectangle: the
        /// formula fills it, as its image did.
        static func match(_ sizes: [CGSize], found: [CGRect]) -> [(Int, CGRect)] {
            var next = 0
            var result: [(Int, CGRect)] = []
            for rect in found where next < sizes.count {
                guard abs(sizes[next].width - rect.width) < 1, abs(sizes[next].height - rect.height) < 1
                else { continue }
                result.append((next, rect))
                next += 1
            }
            return result
        }
    }

    // MARK: The print job

    /// `body` as one print job: every glyph outline a formula draws is made
    /// once and kept until the job ends (`MTDisplay.glyphOutlineCache`), and
    /// so are the glyph forms of the context its pages are drawn into
    /// (`printsGlyphForms`), then all let go. Nested jobs share the outer one.
    static func job<T>(_ body: () throws -> T) rethrows -> T {
        guard MTDisplay.glyphOutlineCache == nil else { return try body() }
        MTDisplay.glyphOutlineCache = [:]
        defer {
            MTDisplay.glyphOutlineCache = nil
            MTDisplay.glyphForms = nil
        }
        return try body()
    }

    /// In a print job: `context`, the PDF its pages are drawn into, prints
    /// each glyph of a formula as a form drawn once and placed at every use
    /// (`MTDisplay.GlyphForms`: a glyph's outline written once, not at every
    /// use). Outside a job nothing changes: glyphs are paths.
    static func printsGlyphForms(into context: CGContext) {
        guard MTDisplay.glyphOutlineCache != nil else { return }
        MTDisplay.glyphForms = MTDisplay.GlyphForms(context: context)
    }

    #if DEBUG
    /// Unit tests only: the formula work of the exports since `reset` —
    /// placeholders made, scratch documents drawn to find them (a printed
    /// page's batch is one), formulas found there and formulas drawn. All 0
    /// for a document without a formula.
    static let work = Work()

    final class Work: @unchecked Sendable {
        let placeholders = PrintedLayout.Count()
        let scratches = PrintedLayout.Count()
        let formulasPlaced = PrintedLayout.Count()
        let formulasDrawn = PrintedLayout.Count()

        func reset() {
            for count in [placeholders, scratches, formulasPlaced, formulasDrawn] { count.reset() }
        }

        var total: Int { placeholders.count + scratches.count + formulasPlaced.count + formulasDrawn.count }
    }
    #endif
}
