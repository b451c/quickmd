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
    static func display(_ typeset: MathFormula.Typeset, size: CGSize, key: FormulaKey? = nil) -> some View {
        let overlay = Overlay.forNextFormula()
        let image = placeholder(typeset, reportingTo: overlay)
        overlay?.formulas.append(Overlay.Formula(typeset: typeset, size: size, key: key))
        #if DEBUG
        work.placeholders.record()
        #endif
        return Image(nsImage: image)
            .resizable()
            .frame(width: size.width, height: size.height)
    }

    /// What makes two printed formulas the same picture (`FormulaForms`):
    /// its source, size, colours (as sRGB components) and — a `$$` block's —
    /// column, which decides its line breaks. An inline formula's column is 0.
    struct FormulaKey: Hashable {
        let latex: String
        let size: CGFloat
        let ink: [CGFloat]
        let ground: [CGFloat]
        let column: CGFloat

        init(latex: String, size: CGFloat, ink: NSColor, ground: NSColor, column: CGFloat) {
            self.latex = latex
            self.size = size
            func components(_ color: NSColor) -> [CGFloat] {
                guard let rgb = color.usingColorSpace(.sRGB) else { return color.cgColor.components ?? [] }
                return [rgb.redComponent, rgb.greenComponent, rgb.blueComponent, rgb.alphaComponent]
            }
            self.ink = components(ink)
            self.ground = components(ground)
            self.column = column
        }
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
    /// `underline`: the formula is link text — the page draws the link's
    /// underline under it (`LinkUnderline`).
    static func inline(_ latex: String, fontSize: CGFloat, underline: LinkUnderline? = nil, color: NSColor,
                       background: NSColor, maxWidth: CGFloat) -> Inline? {
        let color = PrintPalette.inPageSpace(color), background = PrintPalette.inPageSpace(background)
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
        var underline = underline
        underline?.formulaSize = fontSize
        overlay?.formulas.append(Overlay.Formula(typeset: typeset, size: size,
                                                 key: FormulaKey(latex: latex, size: fontSize, ink: color,
                                                                 ground: background, column: 0),
                                                 underline: underline))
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
            /// What makes two formulas the same picture (`FormulaForms`).
            var key: FormulaKey? = nil
            /// Link text: the link's underline under it (`LinkUnderline`).
            var underline: LinkUnderline? = nil
        }

        /// A formula found on the block: where it is drawn, and the
        /// underline drawn under it when it is link text (`LinkUnderline.rect`).
        private struct Placed {
            let typeset: MathFormula.Typeset
            let key: FormulaKey?
            let rect: CGRect
            /// The pieces of its link's underline (none: empty).
            let underline: (rects: [CGRect], color: CGColor)?
        }

        /// Whether a block is being laid out with its formulas collected
        /// (`collecting`), and the overlay its first formula made.
        private static var isCollecting = false
        private static var current: Overlay?

        fileprivate var formulas: [Formula] = []
        /// The registered formulas whose placeholder SwiftUI drew, in the
        /// order it drew them (each rasterizes once, when first drawn).
        fileprivate var drawn: [Int] = []
        private var placed: [Placed] = []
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

        #if DEBUG
        /// Tests only: from the scratch page read this many times since it was
        /// set (1-based; 1 = every page), each page loses its last
        /// placeholder, so a formula drawn there is not found (`locate(on:)`'s
        /// guard). Nil: none.
        static var dropsAPlaceholderFromPageForTesting: Int? {
            didSet { pagesReadForTesting = 0 }
        }
        private static var pagesReadForTesting = 0
        #endif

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
            return isFound ? page : nil
        }

        /// Where each formula landed on `page`, the block's first drawing
        /// (one page of a printed page's batch, or its own): its placeholders
        /// read back in drawing order (`PrintedScratchPage.placeholders`) and
        /// paired with the formulas in the order their placeholders reported
        /// themselves (`match`).
        /// Every formula drawn must be found: one that is not would print as
        /// its empty placeholder, so the block stays not found (`isFound`) and
        /// the export fails as for any block it cannot draw (the "Failed to
        /// generate PDF" / "Failed to render document for printing" alert) —
        /// never a page with a hole. A placeholder that reports itself twice
        /// counts once (its first drawing is its place).
        func locate(on page: PrintedScratchPage) {
            scratch = nil
            placed = []
            var reported = Set<Int>()
            let order = drawn.filter { formulas.indices.contains($0) && reported.insert($0).inserted }
            #if DEBUG
            Self.pagesReadForTesting += 1
            let drops = Self.dropsAPlaceholderFromPageForTesting.map { Self.pagesReadForTesting >= $0 } ?? false
            let placeholders = drops ? Array(page.placeholders.dropLast()) : page.placeholders
            #else
            let placeholders = page.placeholders
            #endif
            let found = Self.match(order.map { formulas[$0].size }, found: placeholders).map {
                (formula: formulas[order[$0.0]], rect: $0.1)
            }
            guard found.count == order.count else { return }
            scratch = page
            // A link's underline: what else is on the formula's line, text
            // (the page's glyphs) and formulas.
            let glyphs = found.contains { $0.formula.underline != nil } ? page.glyphs : []
            let all = found.map { (typeset: $0.formula.typeset, rect: $0.rect) }
            placed = found.map { formula, rect in
                let underline = formula.underline.map { link in
                    (rects: link.rects(under: rect, of: formula.typeset, among: all, glyphs: glyphs,
                                       height: page.size.height),
                     color: link.color.cgColor)
                }
                return Placed(typeset: formula.typeset, key: formula.key, rect: rect, underline: underline)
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
            for formula in placed
            where (formula.underline?.rects ?? []).reduce(formula.rect, { $0.union($1) }).intersects(shown) {
                Self.drawFormula(formula.typeset, key: formula.key, in: formula.rect, context: context)
                if let underline = formula.underline, !underline.rects.isEmpty {
                    context.saveGState()
                    context.setFillColor(underline.color)
                    context.fill(underline.rects)
                    context.restoreGState()
                }
            }
        }

        /// `typeset` as outlines filling `rect` (y up), where its image drew
        /// it (`MathFormula.rendered`), cut at its edge as the image was: the
        /// engine's ink may pass its box by a fraction of a point
        /// (`\sqrt[3]{x+1}` at 20 pt: half a point to the right), and nothing
        /// may reach the next word or line (G4). The engine sets its colours
        /// on the current AppKit context, so that is this one while it draws.
        /// A formula printed again (`key` seen before in the job's PDF) is
        /// its form placed in `rect` (`FormulaForms`): the form's box is the
        /// image's, so it is cut there as well.
        static func drawFormula(_ typeset: MathFormula.Typeset, key: FormulaKey? = nil, in rect: CGRect,
                                context: CGContext) {
            guard typeset.size.width > 0, typeset.size.height > 0 else { return }
            #if DEBUG
            work.formulasDrawn.record()
            #endif
            if let key, let forms = formulaForms, forms.context === context,
               let layer = forms.layer(for: key, typeset) {
                context.draw(layer, in: rect)
                return
            }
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

    // MARK: A link's underline under a formula

    /// The underline under a formula that is link text (v1.17). SwiftUI
    /// `Text` underlines a link's words but no image, so a formula left a gap
    /// in its link's underline exactly its width; the window draws the
    /// underline through (`FittingMathAttachment.drawLinkUnderline`), and so
    /// does the page, over the placeholder, as `Text` draws the words':
    /// - at the words' rows, from the run font's `underlinePosition` and
    ///   `underlineThickness` as `Text` puts them on paper (measured on the
    ///   printed ink of 12–32 pt regular, semibold and bold link text: the
    ///   top at baseline + position + thickness rounded to a whole point,
    ///   the thickness rounded up to whole points — 14 pt regular: 1 to 2 pt
    ///   below the baseline, 1 pt thick);
    /// - joined to the words: `Text` ends an underlined run's line 1 pt
    ///   before the run ends (`runEndInset`, at every size), so a formula
    ///   right after underlined words on its line starts 1 pt early, one
    ///   right before them ends at its edge, and one that ends the link's
    ///   run on its line ends 1 pt early, as words would; where it meets
    ///   the words' line it reaches `joinOverlap` into it;
    /// - WHICH line by the window's own class
    ///   (`FittingMathAttachment.underlineClass`, one rule, two callers), in
    ///   points against the font's metrics, with the formula placed as the
    ///   window places it (centred on the cap height, `bottomAboveBaseline`):
    ///   the words' rows when it reaches no deeper than the text's descender
    ///   and its line reaches the underline's position; the words' line,
    ///   level and cut at its ink, when it ends just under that line beside
    ///   the words; else just under the formula's OWN ink, as thick as the
    ///   font's underline. At 14 pt ϕ(n) and y² keep the words' rows; p_n²
    ///   keeps them level; a fraction or a sum with limits drops.
    /// - Under its own ink (the window's `UnderlineLook.own`): on the
    ///   whole-point row under the formula's ink (`PrintedInk`) — never at
    ///   its line's bottom, which a deeper neighbour sets —, and none where
    ///   that row would cover other ink (a neighbour formula, the next
    ///   line's glyphs). Paper is judged on its own geometry (rev-u1): the
    ///   page has room under a block's last line, where the window's line
    ///   ends at the formula's ink.
    /// - The level line (the window's `UnderlineLook.level`): the words'
    ///   rows cut at the formula's ink with half a point of air; a piece
    ///   inside it shorter than a quarter of the font size left out, one at
    ///   its edge kept where it joins the words.
    /// - A printed line is the text and formulas on the formula's baseline
    ///   that run into one another with no gap wider than `reach` (a table
    ///   row's cells are separate lines, as the window's cells are).
    struct LinkUnderline {
        /// The run's font (the words' underline metrics) and colour.
        let font: NSFont
        let color: NSColor
        /// Whether underlined text stands right before / after the formula in
        /// its text (on its line or not: `rect` asks the page).
        let followsUnderlined: Bool
        let precedesUnderlined: Bool
        /// The size the formula is typeset at (`PrintedFormula.inline`): the
        /// window centres it on the cap height of the text font at that size.
        var formulaSize: CGFloat?

        /// The run of underlined text `Text` stops short of its end, measured.
        static let runEndInset: CGFloat = 1
        /// How far the line reaches into the words' where it joins them.
        static let joinOverlap: CGFloat = 0.5

        /// The formula `start..<end` of `text`, in `run`, when that run is
        /// underlined (a link's); nil otherwise — no underline is drawn.
        init?(run: AttributedString.Runs.Run, in text: AttributedString, from start: AttributedString.Index,
              to end: AttributedString.Index, palette: PrintPalette) {
            // The font through AppKit's own conversion (as `PrintedText`
            // reads a run's), not the attribute's subscript: `NSFont` is no
            // `Sendable` value there.
            guard run[AttributeScopes.SwiftUIAttributes.UnderlineStyleAttribute.self] != nil,
                  let color = run[AttributeScopes.SwiftUIAttributes.ForegroundColorAttribute.self],
                  let appKit = try? NSAttributedString(AttributedString(text[run.range]), including: \.appKit),
                  appKit.length > 0,
                  let font = appKit.attribute(.font, at: 0, effectiveRange: nil) as? NSFont else { return nil }
            self.font = font
            self.color = palette.nsColor(color)
            func underlined(_ range: Range<AttributedString.Index>) -> Bool {
                text[range].runs.first?[AttributeScopes.SwiftUIAttributes.UnderlineStyleAttribute.self] != nil
            }
            followsUnderlined = start > text.startIndex && underlined(text.characters.index(before: start)..<start)
            precedesUnderlined = end < text.endIndex && underlined(end..<text.characters.index(after: end))
        }

        /// A formula's baseline in the rect it is drawn in (y up): its
        /// descent lies below, scaled with it.
        static func baseline(of typeset: MathFormula.Typeset, in rect: CGRect) -> CGFloat {
            rect.minY + rect.height * typeset.descent / max(typeset.size.height, 1)
        }

        /// The underline under `typeset` drawn in `rect` (the block's
        /// coordinates, y up), in pieces (one but where it keeps the words'
        /// line with a gap at the formula's ink); none: empty (its row would
        /// cover other ink or leave the block). `formulas`: every formula found on the block
        /// (its typeset and rect), `glyphs`: the block's characters on its
        /// scratch page — what else is on the formula's printed line (the
        /// window's rule asks whether the line holds text, its bottom is the
        /// lowest ink on it; a link wrapped so that the formula starts or
        /// ends a line joins no words there). `height`: the block's — `Text`
        /// rounds from the block's top (y down), so the rows are rounded there.
        func rects(under rect: CGRect, of typeset: MathFormula.Typeset,
                   among formulas: [(typeset: MathFormula.Typeset, rect: CGRect)], glyphs: [CGRect],
                   height: CGFloat) -> [CGRect] {
            let baseline = Self.baseline(of: typeset, in: rect)
            let thickness = max(1, ceil(font.underlineThickness - 0.001))
            let reach = font.pointSize * 0.6
            // A glyph box is its ink's (an "f" starts at the baseline).
            let text = glyphs.filter { $0.minY < baseline + 1 && $0.maxY > baseline }
            let line = Self.line(of: rect, baseline: baseline, formulas: formulas, text: text, reach: reach)
            // The window's class, from the window's placement: centred on the
            // cap height there, its ink as far under that middle as here.
            let size = formulaSize ?? font.pointSize
            let capHeight = font.capHeight * size / max(font.pointSize, 1)
            let windowDepth = -FittingMathAttachment.bottomAboveBaseline(imageSize: typeset.size,
                                                                         alignment: Self.alignment(of: typeset),
                                                                         capHeight: capHeight, laidOut: rect.size)
            // The words' line across the formula.
            func rounded(_ y: CGFloat) -> CGFloat { height - (height - y).rounded() }
            let top = rounded(baseline + font.underlinePosition + font.underlineThickness)
            let joinsBefore = followsUnderlined && text.contains {
                $0.maxX > rect.minX - reach && $0.maxX <= rect.minX + 0.5
            }
            let joinsAfter = precedesUnderlined && text.contains {
                $0.minX >= rect.maxX - 0.5 && $0.minX < rect.maxX + reach
            }
            // Where it meets the words' line it reaches half a point into it:
            // two edges meeting inside one pixel left it lighter (a seam at
            // 400 %). An opaque line drawn twice is no darker; a translucent
            // one would be, so that one only meets the words'.
            let overlap: CGFloat = color.cgColor.alpha >= 1 ? Self.joinOverlap : 0
            let minX = joinsBefore ? rect.minX - Self.runEndInset - overlap : rect.minX
            let maxX = joinsAfter ? rect.maxX + overlap : rect.maxX - Self.runEndInset
            let words = CGRect(x: minX, y: top - thickness, width: max(0, maxX - minX), height: thickness)
            let ink = PrintedInk(typeset, in: rect)
            let reachBelowCentre = ink.map { (windowDepth - ($0.bottom - rect.minY) + capHeight / 2) / max(size, 1) }
            switch FittingMathAttachment.underlineClass(inkBelowCentre: reachBelowCentre, lineHoldsText: line.hasText) {
            case .words: return [words]
            case .level:
                // Just under the words' line, beside them: theirs, level, with
                // a gap at the formula's ink.
                guard let ink else { return [words] }
                return levelWithGaps(words, ink: ink, formula: rect, joinsBefore: joinsBefore, joinsAfter: joinsAfter)
            case .own: break
            }
            guard let ink else { return [] }
            // The whole-point row under the formula's INK (a quarter point of
            // air at least), never its alignment box's bottom, which lay up to
            // 0.17 pt inside the ink (rev-u1). Paper is judged on its own
            // geometry: printed whenever it covers no ink — under the last
            // line of a block too (the window's line ends at its ink, the
            // paper's block does not end its page): there it lies at most a
            // point and a quarter under the ink, in the gap under the block
            // (bare text printed whole may ink 8 pt past its frame,
            // `PrintRhythm.segmentClip`; a box holds it in its padding).
            let row = height - (height - (ink.bottom - 0.25)).rounded(.up)
            let underline = CGRect(x: rect.minX, y: row - thickness, width: rect.width, height: thickness)
            // Covering other ink (half a point of air above and below; a
            // neighbour that only touches its ends is not under it): none.
            let under = underline.insetBy(dx: 0.25, dy: -0.5)
            // (A formula's own object character, if the page reports one, is
            // its placeholder: not text.)
            let others = formulas.filter { $0.rect != rect }.map(\.rect) + glyphs.filter { glyph in
                !formulas.contains { $0.rect.insetBy(dx: -0.5, dy: -0.5).contains(glyph) }
            }
            return others.contains { $0.intersects(under) } ? [] : [underline]
        }

        /// The words' line `words` cut where the formula's ink (drawn in
        /// `formula`) lies in its rows or half a point either side, with half
        /// a point of air each way; a piece inside the formula shorter than a
        /// quarter of the font size left out, one at an edge kept where it
        /// joins the words there.
        private func levelWithGaps(_ words: CGRect, ink: PrintedInk, formula: CGRect, joinsBefore: Bool,
                                   joinsAfter: Bool) -> [CGRect] {
            var pieces = [words.minX..<words.maxX]
            for span in ink.columns(from: words.minY - 0.5, to: words.maxY + 0.5) {
                let gap = (span.lowerBound - 0.5)..<(span.upperBound + 0.5)
                pieces = pieces.flatMap { piece -> [Range<CGFloat>] in
                    guard piece.overlaps(gap) else { return [piece] }
                    return [piece.lowerBound..<max(piece.lowerBound, gap.lowerBound),
                            min(piece.upperBound, gap.upperBound)..<piece.upperBound].filter { !$0.isEmpty }
                }
            }
            let shortest = font.pointSize / 4
            return pieces.filter { piece in
                piece.upperBound - piece.lowerBound >= shortest
                    || (joinsBefore && piece.lowerBound <= formula.minX) || (joinsAfter && piece.upperBound >= formula.maxX)
            }.map { CGRect(x: $0.lowerBound, y: words.minY, width: $0.upperBound - $0.lowerBound, height: words.height) }
        }

        /// The image's alignment box, as the window takes it (`FittingMathAttachment`).
        private static func alignment(of typeset: MathFormula.Typeset) -> CGRect {
            typeset.alignment.isEmpty ? CGRect(origin: .zero, size: typeset.size) : typeset.alignment
        }

        /// The printed line `rect` is on: the text (glyph boxes on its
        /// baseline) and formulas (baselines within half a point) that run
        /// into one another, left to right, with no gap wider than `reach`.
        private static func line(of rect: CGRect, baseline: CGFloat,
                                 formulas: [(typeset: MathFormula.Typeset, rect: CGRect)], text: [CGRect],
                                 reach: CGFloat) -> (hasText: Bool, formulas: [(typeset: MathFormula.Typeset, rect: CGRect)]) {
            var items = text.map { (box: $0, formula: nil as (typeset: MathFormula.Typeset, rect: CGRect)?) }
            items += formulas.filter { abs(Self.baseline(of: $0.typeset, in: $0.rect) - baseline) < 0.5 }
                .map { (box: $0.rect, formula: $0) }
            items.sort { $0.box.minX < $1.box.minX }
            var run: [(box: CGRect, formula: (typeset: MathFormula.Typeset, rect: CGRect)?)] = []
            var end = -CGFloat.infinity
            for item in items {
                if item.box.minX > end + reach {
                    if run.contains(where: { $0.formula?.rect == rect }) { break }
                    run = []
                }
                run.append(item)
                end = max(end, item.box.maxX)
            }
            guard run.contains(where: { $0.formula?.rect == rect }) else { return (false, []) }
            return (run.contains { $0.formula == nil }, run.compactMap(\.formula))
        }
    }

    /// A formula's ink as printed in `rect` (the block's coordinates, y up),
    /// read from a raster of it at 8 pixels a point: where its ink ends
    /// (`bottom`) and which columns it inks between two heights — what a
    /// link's underline keeps clear of (`LinkUnderline.levelWithGaps`) and
    /// what its class is read from (`FittingMathAttachment.underlineClass`).
    /// Made for each linked formula, once per placement.
    struct PrintedInk {
        static let perPoint: CGFloat = 8
        /// Per raster row from the bottom: its inked column spans (points
        /// from the formula's left).
        private let rows: [Int: [Range<CGFloat>]]
        private let rect: CGRect
        /// The bottom of its lowest ink.
        let bottom: CGFloat

        init?(_ typeset: MathFormula.Typeset, in rect: CGRect) {
            let width = Int((rect.width * Self.perPoint).rounded(.up)), height = Int((rect.height * Self.perPoint).rounded(.up))
            guard width > 0, height > 0, width * height <= 4_000_000, typeset.size.width > 0, typeset.size.height > 0,
                  let space = CGColorSpace(name: CGColorSpace.sRGB),
                  let bitmap = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                         space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
                  let pixels = bitmap.data?.assumingMemoryBound(to: UInt8.self) else { return nil }
            bitmap.scaleBy(x: Self.perPoint, y: Self.perPoint)
            bitmap.scaleBy(x: rect.width / typeset.size.width, y: rect.height / typeset.size.height)
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(cgContext: bitmap, flipped: false)
            MathFormula.drawUpright(typeset.display, in: bitmap)
            NSGraphicsContext.restoreGraphicsState()
            var found: [Int: [Range<CGFloat>]] = [:]
            // Memory rows run from the top; `found` keys from the bottom.
            for line in 0..<height {
                var start: Int?
                for column in 0...width {
                    let inked = column < width && pixels[line * width * 4 + column * 4 + 3] > 20
                    if inked, start == nil { start = column }
                    if !inked, let first = start {
                        found[height - 1 - line, default: []]
                            .append(CGFloat(first) / Self.perPoint..<CGFloat(column) / Self.perPoint)
                        start = nil
                    }
                }
            }
            guard let lowest = found.keys.min() else { return nil }
            rows = found
            self.rect = rect
            bottom = rect.minY + CGFloat(lowest) / Self.perPoint
        }

        /// The column spans (the block's x) its ink covers between `low` and
        /// `high` (the block's y).
        func columns(from low: CGFloat, to high: CGFloat) -> [Range<CGFloat>] {
            let first = Int(((low - rect.minY) * Self.perPoint).rounded(.down))
            let last = Int(((high - rect.minY) * Self.perPoint).rounded(.up))
            guard last > first else { return [] }
            return (first..<last).flatMap { rows[$0] ?? [] }
                .map { (rect.minX + $0.lowerBound)..<(rect.minX + $0.upperBound) }
        }
    }

    // MARK: The print job

    /// `body` as one print job: every glyph outline a formula draws is made
    /// once and kept until the job ends (`MTDisplay.glyphOutlineCache`), and
    /// so are the glyph forms of the context its pages are drawn into
    /// (`printsGlyphForms`), then all let go. Nested jobs share the outer one.
    static func job<T>(_ body: () throws -> T) rethrows -> T {
        #if DEBUG
        // The engine's print state is static: one job at a time, on the main thread.
        dispatchPrecondition(condition: .onQueue(.main))
        #endif
        guard MTDisplay.glyphOutlineCache == nil else { return try body() }
        MTDisplay.glyphOutlineCache = [:]
        MTDisplay.glyphPictureCache = [:]
        defer {
            MTDisplay.glyphOutlineCache = nil
            MTDisplay.glyphPictureCache = nil
            MTDisplay.glyphForms = nil
            formulaForms = nil
        }
        return try body()
    }

    /// In a print job: `context`, the PDF its pages are drawn into, writes
    /// what a document prints again once and places it at every use: a
    /// formula printed again as ONE form of its own (`FormulaForms`), and the
    /// glyphs of the others each as a form from their second use
    /// (`MTDisplay.GlyphForms`). Outside a job nothing changes: glyphs are
    /// paths.
    static func printsGlyphForms(into context: CGContext) {
        guard MTDisplay.glyphOutlineCache != nil else { return }
        #if DEBUG
        if printsNoFormsForTesting { return }
        #endif
        MTDisplay.glyphForms = MTDisplay.GlyphForms(context: context)
        formulaForms = FormulaForms(context: context)
    }

    /// The print job's formula forms, for the PDF context its pages are
    /// drawn into (`printsGlyphForms(into:)`); nil outside a job.
    static var formulaForms: FormulaForms?

    #if DEBUG
    /// Tests only: an export writes every formula as its outlines, glyph by
    /// glyph, as outside a job — what the forms are measured against.
    static var printsNoFormsForTesting = false
    #endif

    /// Each formula a document prints AGAIN — the same source, size, colours
    /// (`FormulaKey`) — drawn once as outlines into a layer of the pages' PDF
    /// context, and that layer placed in the formula's rect at every later
    /// use: one placement per formula, not one per glyph (each placement of a
    /// layer costs 40 bytes of unused cross-reference entries,
    /// `MTDisplay.GlyphForms`; a page of 120 copies of the same formulas
    /// went from 3.9 MB to 2.3 MB). Its first use is drawn glyph by glyph,
    /// as every formula printed once: until it repeats, a form of its own is
    /// only its paths again plus a dictionary.
    final class FormulaForms {
        /// The context the layers belong to (a layer drawn into another
        /// context is not its form there).
        let context: CGContext
        private var layers: [FormulaKey: CGLayer] = [:]
        private var printedOnce: Set<FormulaKey> = []

        init(context: CGContext) {
            self.context = context
        }

        /// How many formula forms were made (tests).
        var count: Int { layers.count }

        /// The form of the formula `key` (typeset as `typeset`), made at its
        /// second use; nil at its first — draw it glyph by glyph.
        func layer(for key: FormulaKey, _ typeset: MathFormula.Typeset) -> CGLayer? {
            if let made = layers[key] { return made }
            guard !printedOnce.insert(key).inserted,
                  let layer = CGLayer(context, size: typeset.size, auxiliaryInfo: nil),
                  let drawing = layer.context else { return nil }
            // The form's box is the formula's image: two marks of no area at
            // its corners (the PDF context boxes a form to what is drawn in
            // it), painted with nothing — the formula's own ink at alpha 0
            // (sRGB, as the page's text: the context's default grey would add
            // its profile to the file). Opaque, a reader may paint each as a
            // device pixel (Ghostscript does: a dot at two corners of every
            // repeated formula).
            if let ink = typeset.display.textColor?.cgColor {
                drawing.saveGState()
                drawing.setFillColor(ink.copy(alpha: 0) ?? ink)
                drawing.addPath(MTDisplay.GlyphForms.cornerMarks(of: CGRect(origin: .zero, size: typeset.size)))
                drawing.fillPath()
                drawing.restoreGState()
            }
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(cgContext: drawing, flipped: false)
            MathFormula.drawUpright(typeset.display, in: drawing, asPaths: true)
            NSGraphicsContext.restoreGraphicsState()
            layers[key] = layer
            return layer
        }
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
