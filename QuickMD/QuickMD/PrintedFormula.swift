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
        underline?.formula = latex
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
            let matched = Self.match(order.map { formulas[$0].size }, found: placeholders)
            let found = matched.map { (formula: formulas[order[$0.0]], rect: $0.1) }
            // Each found formula's place among those the block registered:
            // its text's order (`bridgesToNext` pairs neighbours there).
            let registered = matched.map { order[$0.0] }
            guard found.count == order.count else { return }
            scratch = page
            // A link's underline: what else is on the formula's line, text
            // (the page's glyphs) and formulas.
            let glyphs = found.contains { $0.formula.underline != nil } ? page.glyphs : []
            let all = found.map { (typeset: $0.formula.typeset, rect: $0.rect) }
            let plans = found.map { formula, rect in
                formula.underline.map { link in
                    link.plan(under: rect, of: formula.typeset, among: all, glyphs: glyphs, height: page.size.height)
                }
            }
            var lines = plans.map { $0?.rects }
            LinkUnderline.levelOwnLines(&lines, own: plans.map { $0?.own == true }, found: found, registered: registered)
            // The white space between two formulas of one link
            // (`LinkUnderline.bridgesToNext`): `Text` leaves it bare, the
            // first of the two draws it on the higher of their lines.
            for (k, (formula, rect)) in found.enumerated() where formula.underline?.bridgesToNext == true {
                guard let m = registered.firstIndex(of: registered[k] + 1), let next = found[m].formula.underline,
                      next.bridgedFromPrevious, let line = lines[k], let nextLine = lines[m] else { continue }
                lines[k] = line + LinkUnderline.space(
                    between: (rect, LinkUnderline.baseline(of: formula.typeset, in: rect), line),
                    and: (found[m].rect, LinkUnderline.baseline(of: found[m].formula.typeset, in: found[m].rect),
                          nextLine),
                    glyphs: glyphs)
            }
            placed = zip(found, lines).map { item, line in
                let underline = item.formula.underline.flatMap { link in
                    line.map { (rects: $0, color: link.color.cgColor) }
                }
                return Placed(typeset: item.formula.typeset, key: item.formula.key, rect: item.rect, underline: underline)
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
    /// - WHICH line is the window's look (`FittingMathAttachment.underlineLook`,
    ///   one rule, two callers; the lead's rule of 2026-12-04, round 5),
    ///   chosen in ems from the same reading of the formula's ink
    ///   (`FittingMathAttachment.EmInk`, kept per formula: the window's,
    ///   where it read it first) with the formula placed as the window
    ///   places it (centred on the cap height, `bottomAboveBaseline`), and
    ///   the line's context read off the page (`UnderlineContext`: paper is
    ///   Compact, no raise): the words' rows, whole or cut around the ink;
    ///   the formula's own line under its ink; else the release's line.
    /// - Always over at least half the formula's width: a cut that would
    ///   keep less draws the line whole (`FittingMathAttachment.keepsHalf`).
    /// - Cut where the formula's ink lies INSIDE the line's rows (the
    ///   window's rule, rev-u2), half a point of air each way; a piece shorter
    ///   than a quarter em left out, one at its edge kept where it joins
    ///   the words.
    /// - A printed line is the text and formulas on the formula's baseline
    ///   that run into one another with no gap wider than `reach` (a table
    ///   row's cells are separate lines, as the window's cells are).
    struct LinkUnderline {
        /// The run's font (the words' underline metrics) and colour.
        let font: NSFont
        let color: NSColor
        /// In a table's header, the regular link font the run had before it
        /// was raised (`HeaderWeightAttribute`): the look and the words'
        /// line's top come from it, only the thickness from `font` — the
        /// window's rule (`FittingMathAttachment.LinkUnderline.lineFont`,
        /// round 8). nil: `font` is both.
        let lookFont: NSFont?
        /// Whether underlined text stands right before / after the formula in
        /// its text (on its line or not: `rect` asks the page).
        let followsUnderlined: Bool
        let precedesUnderlined: Bool
        /// A hard break follows the formula in its paragraph: the next
        /// printed line is the paragraph's (the window's
        /// `nextTakesUnderline`).
        let breakFollows: Bool
        /// The characters with ink that follow the formula in its paragraph
        /// (up to a hard break; formulas aside): more than its printed line
        /// holds after it, and the paragraph goes on on the next line.
        let charactersFollowing: Int
        /// The white space right after the formula in its text is all that
        /// stands between it and the next formula of its link, and `Text`
        /// leaves it bare (`MarkdownExport.text(from:)`): this formula draws
        /// the line there (`space(between:and:glyphs:)`), and the next one
        /// is `bridgedFromPrevious`. The window's rule (round 6,
        /// `FittingMathAttachment.drawSpaceUnderline`).
        var bridgesToNext = false
        /// The space before the formula is the one `bridgesToNext` names.
        var bridgedFromPrevious = false
        /// Whether the formula reads right to left where it stands
        /// (`Reading.formula`): the text before it is then on its RIGHT.
        let rightToLeft: Bool
        /// Whether the words right before / after the formula in its text
        /// read right to left (`Reading.before` / `.after`): where they do,
        /// PDFKit's boxes of them fall short (`rect`).
        let wordsBeforeRightToLeft: Bool
        let wordsAfterRightToLeft: Bool
        /// Whether the run of text `Text` lays out right before / after the
        /// formula reads right to left (`Reading.runBefore` / `.runAfter`):
        /// `Text` stops a run's line short at the run's END.
        let runBeforeRightToLeft: Bool
        let runAfterRightToLeft: Bool
        /// The size the formula is typeset at (`PrintedFormula.inline`): the
        /// window centres it on the cap height of the text font at that size.
        var formulaSize: CGFloat?
        /// The formula's source (`PrintedFormula.inline`): its ink is read
        /// once per formula, shared with the window.
        var formula = ""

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
            lookFont = run[HeaderWeightAttribute.self].flatMap { NSFont(name: $0, size: font.pointSize) }
            self.color = palette.nsColor(color)
            func underlined(_ range: Range<AttributedString.Index>) -> Bool {
                text[range].runs.first?[AttributeScopes.SwiftUIAttributes.UnderlineStyleAttribute.self] != nil
            }
            followsUnderlined = start > text.startIndex && underlined(text.characters.index(before: start)..<start)
            precedesUnderlined = end < text.endIndex && underlined(end..<text.characters.index(after: end))
            // The rest of its paragraph (to its newline).
            var breaks = false, follows = 0
            for character in text.characters[end...] {
                if character == "\n" || character == "\r\n" || character == "\u{2029}" { break }
                if character == "\u{2028}" { breaks = true; break }
                if !character.isWhitespace && character != "\u{FFFC}" { follows += 1 }
            }
            breakFollows = breaks
            charactersFollowing = follows
            let reading = Self.reading(in: text, from: start, to: end,
                                       embedded: run[TextDirectionAttribute.self] != nil)
            rightToLeft = reading.formula
            wordsBeforeRightToLeft = reading.before
            wordsAfterRightToLeft = reading.after
            runBeforeRightToLeft = reading.runBefore
            runAfterRightToLeft = reading.runAfter
            #if DEBUG
            linkForTesting = run.link?.lastPathComponent ?? ""
            #endif
        }

        #if DEBUG
        /// Tests: the last part of the link's URL (which case of a test document it is).
        var linkForTesting = ""
        #endif

        /// The line across the white space between two formulas of one link
        /// on one printed line (`bridgesToNext`), each given as its rect, its
        /// baseline and its line's pieces (y up): the HIGHER of their two
        /// lines, as the window draws it (`FittingMathAttachment.drawSpaceUnderline`)
        /// — the words' where either keeps it, else the higher of their own
        /// lines —, cut where a glyph's ink meets its rows (the next line's),
        /// half a point of air each way. None where they are on two lines
        /// (the link wraps there) or a glyph's ink stands between them (an
        /// empty box is none: the page reports a picture's run as one).
        static func space(between first: (rect: CGRect, baseline: CGFloat, line: [CGRect]),
                          and second: (rect: CGRect, baseline: CGFloat, line: [CGRect]),
                          glyphs: [CGRect]) -> [CGRect] {
            let start = min(first.rect.maxX, second.rect.maxX), end = max(first.rect.minX, second.rect.minX)
            guard end > start, abs(first.baseline - second.baseline) < 0.5,
                  let a = first.line.first, let b = second.line.first else { return [] }
            let rows = a.maxY >= b.maxY ? a : b
            let line = CGRect(x: start, y: rows.minY, width: end - start, height: rows.height)
            let column = start..<end
            guard !glyphs.contains(where: { glyph in
                !glyph.isEmpty && (glyph.minX..<glyph.maxX).overlaps(column)
                    && glyph.minY < first.baseline + 1 && glyph.maxY > first.baseline
            }) else { return [] }
            var pieces = [column]
            for glyph in glyphs where !glyph.isEmpty && glyph.minY < line.maxY + 0.5 && glyph.maxY > line.minY - 0.5 {
                let gap = (glyph.minX - 0.5)..<(glyph.maxX + 0.5)
                pieces = pieces.flatMap { piece -> [Range<CGFloat>] in
                    guard piece.overlaps(gap) else { return [piece] }
                    return [piece.lowerBound..<max(piece.lowerBound, gap.lowerBound),
                            min(piece.upperBound, gap.upperBound)..<piece.upperBound].filter { !$0.isEmpty }
                }
            }
            return pieces.map { CGRect(x: $0.lowerBound, y: line.minY, width: $0.upperBound - $0.lowerBound,
                                       height: line.height) }
        }

        /// Own lines of one link's formulas on one printed line, joined by
        /// nothing but the white space `Text` leaves bare (`bridgesToNext`)
        /// or touching, at the deepest of them where the deepest and the
        /// shallowest lie at most `FittingMathAttachment.levelledDepth`
        /// apart — the window's rule (`FittingMathAttachment.levelOwnLines`,
        /// round 8: "[$p_n^2$ $f_g$](u)" printed two own lines 2 pt apart):
        /// a run of three as a whole, a word or another line between, a
        /// wrap, a wider step: as they are. `lines`: each found formula's
        /// rects (y up), `own`: whether they are its own line, `registered`:
        /// its place in the text's order.
        static func levelOwnLines(_ lines: inout [[CGRect]?], own: [Bool],
                                  found: [(formula: Overlay.Formula, rect: CGRect)], registered: [Int]) {
            guard found.count > 1 else { return }
            #if DEBUG
            if FittingMathAttachment.skipsLevellingForTesting { return }
            #endif
            /// The found formula right after `k` in its text when the two
            /// are joined (both own lines, one baseline).
            func next(_ k: Int) -> Int? {
                guard own[k], let link = found[k].formula.underline,
                      let m = registered.firstIndex(of: registered[k] + 1), own[m],
                      let other = found[m].formula.underline else { return nil }
                let a = found[k].rect, b = found[m].rect
                guard abs(baseline(of: found[k].formula.typeset, in: a) - baseline(of: found[m].formula.typeset, in: b)) < 0.5
                else { return nil }
                let bridged = link.bridgesToNext && other.bridgedFromPrevious
                let touching = abs(a.maxX - b.minX) < 0.5 || abs(b.maxX - a.minX) < 0.5
                return bridged || touching ? m : nil
            }
            let joined = found.indices.map(next)
            let heads = found.indices.filter { k in joined[k] != nil && !joined.contains(k) }
            for head in heads {
                var run = [head]
                while let m = joined[run.last!], !run.contains(m) { run.append(m) }
                let bottoms = run.compactMap { lines[$0]?.map(\.minY).min() }
                guard bottoms.count == run.count, let deepest = bottoms.min(), let shallowest = bottoms.max(),
                      shallowest > deepest,
                      shallowest - deepest <= FittingMathAttachment.levelledDepth + 0.001 else { continue }
                for (k, bottom) in zip(run, bottoms) {
                    lines[k] = lines[k]?.map { $0.offsetBy(dx: 0, dy: deepest - bottom) }
                }
            }
        }

        /// How a formula, the words on each side of it and the runs of text
        /// right beside it read (`reading(in:from:to:embedded:)`): true right
        /// to left.
        struct Reading: Equatable {
            let formula: Bool
            let before: Bool
            let after: Bool
            let runBefore: Bool
            let runAfter: Bool
        }

        /// Whether the formula `start..<end` of `text` reads right to left
        /// (`formula`), by the bidi rule for a neutral (a picture is one: N1, N2): the
        /// nearest strong characters before and after it on its line of the
        /// source (from the hard break before it to the one after; other
        /// formulas left out), where none stands the direction of its text;
        /// when the two agree, theirs, else its text's. Its text's direction:
        /// the window's right-to-left embedding (`TextDirectionAttribute`,
        /// `embedded`: print gives that part of the `Text` the window's
        /// direction, `PrintedText.leftToRight`), else the `Text`'s own (its
        /// first strong character). And how the words on each side of it
        /// read (`before`, `after`): as their nearest strong character on
        /// the line, else as its text. And the run of text right beside it
        /// (`runBefore`, `runAfter`), by the character that touches the
        /// formula as `Text` resolves it: a letter's direction (a combining
        /// mark goes with the letter it sits on); a digit's left to right —
        /// numbers lie on an even level in text of either direction
        /// (rev-r3 on a4e1ea0: "שלום [$x^2$١٢](u) עוד." left half a point
        /// open between the digits' line and the formula's, read as the
        /// Hebrew text's); else a space or sign stands between, and that goes
        /// with the words beside it where they read left to right, else with
        /// its text — as `Text` lays them out (measured at 8× on rev-r2's cases:
        /// in "- שלום [$x^2$ hello](u) עוד." the space before "hello" ran
        /// left to right with it, in "- hello [שלום $x^2$](u) world." the
        /// space after "שלום" left to right with its text, in "טקסט [$y^2$
        /// שלום](u) עוד." right to left with both). Asked for a formula in
        /// link text only.
        static func reading(in text: AttributedString, from start: AttributedString.Index,
                            to end: AttributedString.Index, embedded: Bool) -> Reading {
            let base = embedded
                || PrintedText.firstStrongIsRightToLeft(text[text.startIndex..<text.endIndex],
                                                        skipping: PrintedText.isFormula) == true
            func strong(_ scalar: Unicode.Scalar) -> Bool? {
                if PrintedText.isStrongRightToLeft(scalar) { return true }
                if scalar.value == 0x200E || PrintedText.isLeftToRightLetter(scalar) { return false }
                return nil
            }
            let lineBreak = Unicode.Scalar(0x2028)!
            var before: Bool?
            // The run of the last character before it, where that character
            // decides it: a letter's direction, a digit's left to right.
            var touchingBefore: Bool?
            for run in text[text.startIndex..<start].runs where !PrintedText.isFormula(run) {
                for scalar in text[run.range].unicodeScalars {
                    if scalar == lineBreak { before = nil; touchingBefore = nil; continue }
                    // A combining mark (a Hebrew point, an Arabic haraka, an
                    // accent) goes with the letter it sits on (bidi W1).
                    if Self.isCombiningMark(scalar) { continue }
                    let found = strong(scalar)
                    touchingBefore = found ?? (Self.isDigit(scalar) ? false : nil)
                    if let found { before = found }
                }
            }
            var after: Bool?
            var touchingAfter: Bool?   // the first character after it, as `touchingBefore`
            var first = true
            search: for run in text[end..<text.endIndex].runs where !PrintedText.isFormula(run) {
                for scalar in text[run.range].unicodeScalars {
                    if scalar == lineBreak { break search }
                    let found = strong(scalar)
                    if first { touchingAfter = found ?? (Self.isDigit(scalar) ? false : nil); first = false }
                    if let found { after = found; break search }
                }
            }
            let left = before ?? base, right = after ?? base
            return Reading(formula: left == right ? left : base, before: left, after: right,
                           runBefore: touchingBefore ?? (before == false ? false : base),
                           runAfter: touchingAfter ?? (after == false ? false : base))
        }

        /// A digit of any script (general category Nd): `Text` lays a run of
        /// them out left to right in text of either direction (the bidi
        /// algorithm puts numbers on an even level).
        static func isDigit(_ scalar: Unicode.Scalar) -> Bool {
            scalar.properties.generalCategory == .decimalNumber
        }

        /// A mark that takes the direction of the character it follows (bidi
        /// class NSM: nonspacing and enclosing marks).
        static func isCombiningMark(_ scalar: Unicode.Scalar) -> Bool {
            switch scalar.properties.generalCategory {
            case .nonspacingMark, .enclosingMark: return true
            default: return false
            }
        }

        /// A formula's baseline in the rect it is drawn in (y up): its
        /// descent lies below, scaled with it.
        static func baseline(of typeset: MathFormula.Typeset, in rect: CGRect) -> CGFloat {
            rect.minY + rect.height * typeset.descent / max(typeset.size.height, 1)
        }

        /// The underline under `typeset` drawn in `rect` (the block's
        /// coordinates, y up), in pieces (one but where it keeps the words'
        /// line with a gap at the formula's ink); never empty. `formulas`:
        /// every formula found on the block (its typeset and rect), `glyphs`:
        /// the block's characters on its scratch page — what else is on the
        /// formula's printed line and the next (the context of the window's
        /// look; a link wrapped so that the formula starts or ends a line
        /// joins no words there). `height`: the block's — `Text` rounds from
        /// the block's top (y down), so the rows are rounded there.
        func rects(under rect: CGRect, of typeset: MathFormula.Typeset,
                   among formulas: [(typeset: MathFormula.Typeset, rect: CGRect)], glyphs: [CGRect],
                   height: CGFloat) -> [CGRect] {
            plan(under: rect, of: typeset, among: formulas, glyphs: glyphs, height: height).rects
        }

        /// `rects`, with the look they draw (tests hold it against the
        /// window's) and whether they are the formula's own line under its
        /// ink (`own`: what `locate` levels, `levelOwnLines`).
        /// Round 8: a piece of a line cut at the formula's ink with its own
        /// ink on both sides and below it (an island inside a Σ) is left
        /// out, and where less than half is then left the formula's own line
        /// goes under its ink (the lead's rule H); and a guard: where the
        /// rects lie on more of the formula's ink than the release's line
        /// (78f4d89) would here (`inkMet`), the release's line is drawn.
        func plan(under rect: CGRect, of typeset: MathFormula.Typeset,
                  among formulas: [(typeset: MathFormula.Typeset, rect: CGRect)], glyphs: [CGRect],
                  height: CGFloat) -> (look: FittingMathAttachment.UnderlineLook, rects: [CGRect], own: Bool) {
            let baseline = Self.baseline(of: typeset, in: rect)
            // The look's face: in a header the regular link font (`lookFont`).
            let face = lookFont ?? font
            let thickness = max(1, ceil(font.underlineThickness - 0.001))
            let reach = font.pointSize * 0.6
            let em = max(font.pointSize, 1)
            // A glyph box is its ink's (an "f" starts at the baseline).
            let text = glyphs.filter { $0.minY < baseline + 1 && $0.maxY > baseline }
            // Where the words beside it read right to left their boxes fall
            // short by up to a glyph (see the joins below), so the line is
            // looked for an em further: "טקסט [$w^2$ שלום](u) עוד." found no
            // text on the formula's line, took the look of a formula alone
            // there (`.own`, not joined) where the window's line holds text.
            let rightToLeftWords = wordsBeforeRightToLeft || wordsAfterRightToLeft
            let line = Self.line(of: rect, baseline: baseline, formulas: formulas, text: text,
                                 reach: reach + (rightToLeftWords ? font.pointSize : 0))
            // The formula placed as the window places it: centred on the cap
            // height of the regular text font at its size.
            let size = formulaSize ?? font.pointSize
            let regular = NSFontManager.shared.convert(face, toNotHaveTrait: [.boldFontMask, .italicFontMask])
            let capHeight = regular.capHeight * size / max(regular.pointSize, 1)
            func bottomAboveBaseline(_ formula: (typeset: MathFormula.Typeset, rect: CGRect)) -> CGFloat {
                FittingMathAttachment.bottomAboveBaseline(imageSize: formula.typeset.size,
                                                          alignment: Self.alignment(of: formula.typeset),
                                                          capHeight: capHeight, laidOut: formula.rect.size)
            }
            /// How far the engine's box reaches below the window's baseline.
            func engineDepth(_ formula: (typeset: MathFormula.Typeset, rect: CGRect)) -> CGFloat {
                (Self.alignment(of: formula.typeset).height * formula.rect.height / max(formula.typeset.size.height, 1)
                    - capHeight) / 2
            }
            let lifted = bottomAboveBaseline((typeset, rect))
            let read = {
                FittingMathAttachment.EmInk.reading(MathFormula.rendered(typeset).image, laidOut: rect.size,
                                                    bottomAboveBaseline: lifted, em: em)
            }
            let ink = FittingMathAttachment.EmInk.key(formula: formula, font: face, capHeight: capHeight,
                                                      alignmentHeight: Self.alignment(of: typeset).height,
                                                      scale: rect.width / max(typeset.size.width, 1))
                .map { FittingMathAttachment.EmInk.kept($0, make: read) } ?? read()
            // The words' line across the formula.
            func rounded(_ y: CGFloat) -> CGFloat { height - (height - y).rounded() }
            // Its top from the look's face; as thick as the run's (a
            // header's heavier line grows down from the regular line's top).
            let top = rounded(baseline + face.underlinePosition + face.underlineThickness)
            // The words on each side, as they stand on the line: in
            // right-to-left text the words before the formula are on its
            // right (`rightToLeft`). Where those words read right to left
            // PDFKit's boxes fall short of their ink by up to a glyph
            // (`characterBounds` spans a character of a right-to-left run
            // from its glyph's origin to the next one's, in the string's
            // order: a word's outer glyph keeps only its origin — "שלום"
            // ended 8 pt short of its ש), so they are looked for one em further.
            let leftWordsRightToLeft = rightToLeft ? wordsAfterRightToLeft : wordsBeforeRightToLeft
            let rightWordsRightToLeft = rightToLeft ? wordsBeforeRightToLeft : wordsAfterRightToLeft
            let leftRunRightToLeft = rightToLeft ? runAfterRightToLeft : runBeforeRightToLeft
            let rightRunRightToLeft = rightToLeft ? runBeforeRightToLeft : runAfterRightToLeft
            // Another formula of the link on this line across a space or two
            // (a space has no glyph box; `Text` underlines it): its line runs
            // through the space's, as a word's does — two formulas with a
            // space between left a point open on each side of the space's
            // line (rev-r3 on a4e1ea0: "hello [$x^2$ $y^2$](u) world.").
            // Formulas that touch draw one line already.
            let others = line.formulas.map(\.rect).filter { $0 != rect }
            // Where `Text` leaves that space bare (`bridgesToNext` /
            // `bridgedFromPrevious`, round 6) `space(between:and:glyphs:)`
            // draws its line whole, from this formula's edge to the other's,
            // wherever the other stands on the line: the line joins it on that
            // side however wide the space (past `reach` too), and only
            // `overlap` into it — no run of `Text` ends there to reach for (a
            // translucent line drawn twice would darken).
            func bridges(left: Bool) -> Bool {
                guard left ? (rightToLeft ? bridgesToNext : bridgedFromPrevious)
                           : (rightToLeft ? bridgedFromPrevious : bridgesToNext) else { return false }
                return formulas.contains { other in
                    let start = left ? other.rect.maxX : rect.maxX, end = left ? rect.minX : other.rect.minX
                    return end - start >= 0.5 && abs(Self.baseline(of: other.typeset, in: other.rect) - baseline) < 0.5
                        && !text.contains { !$0.isEmpty && $0.maxX > start && $0.minX < end }
                }
            }
            let bridgedLeft = bridges(left: true), bridgedRight = bridges(left: false)
            let joinsLeft = bridgedLeft || (rightToLeft ? precedesUnderlined : followsUnderlined) && (text.contains {
                $0.maxX > rect.minX - reach - (leftWordsRightToLeft ? font.pointSize : 0)
                    && $0.maxX <= rect.minX + 0.5
            } || others.contains { $0.maxX > rect.minX - reach && $0.maxX <= rect.minX - 0.5 })
            let joinsRight = bridgedRight || (rightToLeft ? followsUnderlined : precedesUnderlined) && (text.contains {
                $0.minX >= rect.maxX - 0.5
                    && $0.minX < rect.maxX + reach + (rightWordsRightToLeft ? font.pointSize : 0)
            } || others.contains { $0.minX >= rect.maxX + 0.5 && $0.minX < rect.maxX + reach })
            // Where it meets the words' line it reaches half a point into it:
            // two edges meeting inside one pixel left it lighter (a seam at
            // 400 %). An opaque line drawn twice is no darker; a translucent
            // one would be, so that one only meets the words'. `Text` stops a
            // run's line `runEndInset` short of the run's END — its right
            // where the run reads left to right, its left where it reads
            // right to left — so where that end faces the formula the line
            // reaches that much further toward the words: decided by the
            // direction of the RUN beside the formula (`Reading.runBefore`),
            // not the formula's (rev-r2 on 7f26df7: in "- שלום [$x^2$
            // hello](u) עוד." the formula reads right to left, the run beside
            // it left to right, and half a point stayed open between them;
            // in "- hello [שלום $x^2$](u) world." a whole point). Where the
            // formula ends the run it stops that much short, at the end its
            // own direction gives.
            let overlap: CGFloat = color.cgColor.alpha >= 1 ? Self.joinOverlap : 0
            let minX: CGFloat, maxX: CGFloat
            if bridgedLeft {
                minX = rect.minX - overlap
            } else if joinsLeft {
                minX = rect.minX - overlap - (leftRunRightToLeft ? 0 : Self.runEndInset)
            } else {
                minX = rightToLeft ? rect.minX + Self.runEndInset : rect.minX
            }
            if bridgedRight {
                maxX = rect.maxX + overlap
            } else if joinsRight {
                maxX = rect.maxX + overlap + (rightRunRightToLeft ? Self.runEndInset : 0)
            } else {
                maxX = rightToLeft ? rect.maxX : rect.maxX - Self.runEndInset
            }
            let words = CGRect(x: minX, y: top - thickness, width: max(0, maxX - minX), height: thickness)
            guard let ink, let metrics = FittingMathAttachment.emFont(of: .init(font: face, color: color, style: 1))
            else { return (.words, [words], false) }
            // The window's baseline in the block (y up), and one unit of the
            // reading in points.
            let unit = em / CGFloat(ink.perEm)
            let windowBaseline = rect.minY - lifted
            /// The formula's ink inside `band` (y up): its rows whose middle
            /// lies in it, as the window takes them; its columns, half a point
            /// of air each way.
            func inkGaps(in band: CGRect) -> [Range<CGFloat>] {
                let rows = FittingMathAttachment.EmInk.rows(from: (windowBaseline - band.maxY) / unit,
                                                            to: (windowBaseline - band.minY) / unit)
                return ink.spans(in: rows).map {
                    (rect.minX + CGFloat($0.lowerBound) * unit - 0.5)..<(rect.minX + CGFloat($0.upperBound) * unit + 0.5)
                }
            }
            // The context, as the window reads its own (`inkAround`): its
            // joins are the sides where the words' line meets the formula, as
            // it stands (in right-to-left text the words before it are on its
            // right) — the edges of the line's columns on both.
            let otherFormulas = line.formulas.filter { $0.rect != rect }
            // The paragraph goes on on the next printed line: a hard break,
            // or more of its text follows than this line holds after the
            // formula (glyphs are ink boxes: one a character, but for a
            // ligature, which only makes the count smaller) — and a line of
            // text is there. "After" in the text's order, as
            // `charactersFollowing` counts: in right-to-left text the glyphs
            // on the formula's LEFT (round 7, rev-u3: counted on its right,
            // a right-to-left line whose rest stood left of the formula
            // found nothing after it, and the next paragraph's line below
            // set `nextIsParagraph`: the page took `.own` where the window
            // drew its line on the formula's own line).
            let after = glyphs.filter {
                (rightToLeft ? $0.maxX <= rect.minX + 0.5 : $0.minX >= rect.maxX - 0.5) && $0.width > 0 && $0.height > 0
                    && $0.minY < baseline + font.ascender && $0.maxY > baseline + font.descender
            }.count
            let below = glyphs.contains { $0.maxY < baseline + font.descender && $0.maxY > baseline - 2 * em }
            let context = FittingMathAttachment.UnderlineContext(
                holdsText: line.hasText, descender: line.hasText ? -font.descender / em : 0,
                otherDepth: (otherFormulas.map(engineDepth).max() ?? 0) / em, raise: 0,
                nextIsParagraph: breakFollows || (charactersFollowing > after && below),
                joinsLeft: joinsLeft, joinsRight: joinsRight)
            // The look, from the formula's reference reading: the window's
            // (`FittingMathAttachment.EmFormula`), the same at every size.
            let sizePerEm = size / em
            let reference = FittingMathAttachment.EmFormula.key(latex: formula, capHeightPerEm: capHeight / em,
                                                                sizePerEm: sizePerEm).flatMap { key in
                FittingMathAttachment.EmFormula.kept(key) {
                    FittingMathAttachment.EmFormula.typeset(formula, sizePerEm: sizePerEm, capHeightPerEm: capHeight / em)
                }
            }
            let choice = FittingMathAttachment.underlineChoice(
                ink: reference?.ink ?? ink, engineDepth: reference?.depth ?? engineDepth((typeset, rect)) / em,
                font: metrics, context: context)
            let look = choice.look
            #if DEBUG
            Self.looksRecordedForTesting?.append((formula, linkForTesting, look, context))
            #endif
            /// `band` cut at `gaps` — where the formula's ink on THIS page
            /// meets its rows (`inkGaps`), where other ink does —, when that
            /// keeps at least half of the FORMULA's width, counted inside it
            /// (as the window counts, `makePlan`); nil where it keeps less.
            /// Not half of `band`: the words' line reaches past the formula
            /// at a join and may stop short of its last point, and
            /// x_{i_{j_k}} alone kept 8 of its 17 points under a 16-point
            /// line (round 8). Never at
            /// the look's own cuts in ems (`choice.rows` / `.cuts`): those are
            /// where the WINDOW's ink meets the window's line, and the page
            /// sets a formula on its own baseline (`Inline.descent`) where the
            /// window centres it on the cap height — x² beside words: the
            /// window's x crosses its words' line (`.wordsCut`), the page's
            /// stands a point above it, and the line was cut under it there
            /// with nothing to cut around (the release/1.17 pins of a linked
            /// formula's underline caught it).
            func pieces(_ band: CGRect, at gaps: [Range<CGFloat>], joins: Bool) -> [CGRect]? {
                let whole = band.minX..<band.maxX
                let pieces = FittingMathAttachment.pieces(of: whole, cutAt: gaps, shortest: em / 4,
                                                          joinsLeft: joins && joinsLeft,
                                                          joinsRight: joins && joinsRight)
                guard FittingMathAttachment.keepsHalf(pieces, of: rect.minX..<rect.maxX) else { return nil }
                return pieces.map { CGRect(x: $0.lowerBound, y: band.minY, width: $0.upperBound - $0.lowerBound,
                                           height: band.height) }
            }
            /// Other ink than the formula's under it in `band`'s rows (other
            /// formulas, glyphs — a formula's own object character, if the
            /// page reports one, is its placeholder, not text), as the window
            /// takes it (`InkAround.boxes(meeting:across:)`): a neighbour that
            /// only touches its end leaves the line whole.
            func otherInk(in band: CGRect) -> [Range<CGFloat>] {
                let near = formulas.filter { $0.rect != rect }.map(\.rect) + glyphs.filter { glyph in
                    !formulas.contains { $0.rect.insetBy(dx: -0.5, dy: -0.5).contains(glyph) }
                }
                return near.filter {
                    $0.minY < band.maxY && $0.maxY > band.minY && $0.maxX > rect.minX && $0.minX < rect.maxX
                }.map { ($0.minX - 0.5)..<($0.maxX + 0.5) }
            }
            /// The formula's own line on this page: the whole-point row under
            /// its ink here, with the window's air (half the line's thickness
            /// in units, at least a quarter point), cut where other ink meets
            /// it (where that keeps less than half, whole: other ink, never
            /// the formula's). At or above the words' line (`onWords`, unless
            /// the words' line crossed the formula's glyphs): the words'
            /// line, joined. The page sets the formula on its baseline,
            /// higher than the window's centring (`pieces`): w² starting a
            /// link takes `.own` in the window, whose centring lowers its w
            /// across the words' line; on paper it stands higher, so its own
            /// row fell on the words' rows and met them unjoined (a column off
            /// their colour at 400 %, either direction), or would sit above
            /// them, a step up. The words' line is under its ink there too.
            var ownRow = false
            func ownLine(onWords wordsAllowed: Bool) -> [CGRect] {
                let air = max(0.25, CGFloat(max(1, metrics.words.count / 2)) * unit)
                let inkBottom = windowBaseline - CGFloat(ink.bottom) * unit
                let row = height - (height - (inkBottom - air)).rounded(.up)
                if wordsAllowed, row >= words.maxY {
                    return clear(words, joins: true, others: true)
                }
                ownRow = true
                let underline = CGRect(x: rect.minX, y: row - thickness, width: rect.width, height: thickness)
                return pieces(underline, at: otherInk(in: underline), joins: false) ?? [underline]
            }
            /// `kept`, the pieces of `band` cut at the formula's ink
            /// (`crossing`) and other ink, without the islands (rule H): a
            /// piece with a cut at the formula's own ink on each side and its
            /// own ink below `band` under at least a quarter of it is left
            /// out. nil: less than half the formula's width is left.
            func withoutIslands(_ kept: [CGRect], of band: CGRect, crossing: [Range<CGFloat>]) -> [CGRect]? {
                func ownCut(at x: CGFloat, left: Bool) -> Bool {
                    crossing.contains { left ? ($0.lowerBound < x && $0.upperBound >= x - 0.01)
                                             : ($0.upperBound > x && $0.lowerBound <= x + 0.01) }
                }
                #if DEBUG
                if FittingMathAttachment.keepsIslandsForTesting { return kept }
                #endif
                let rows = FittingMathAttachment.EmInk.rows(from: (windowBaseline - band.minY) / unit,
                                                            to: CGFloat(ink.bottom))
                let below = ink.spans(in: rows).map {
                    (rect.minX + CGFloat($0.lowerBound) * unit)..<(rect.minX + CGFloat($0.upperBound) * unit)
                }
                let left = kept.filter { piece in
                    guard piece.minX > band.minX + 0.01, piece.maxX < band.maxX - 0.01,
                          ownCut(at: piece.minX, left: true), ownCut(at: piece.maxX, left: false) else { return true }
                    return FittingMathAttachment.covered(piece.minX..<piece.maxX, by: below) < piece.width / 4
                }
                guard left.count != kept.count else { return kept }
                return FittingMathAttachment.keepsHalf(left.map { $0.minX..<$0.maxX }, of: rect.minX..<rect.maxX)
                    ? left : nil
            }
            /// `band`, a line the formula's ink on this page may meet: cut
            /// where it does (and where other ink does, `others`: the own
            /// line's place on the words' rows), when that keeps half.
            /// Where it keeps less the line would run through the formula's
            /// glyphs, which the window's cut accepts inside a row its clip
            /// ends: on paper a link's line never crosses a formula's glyph
            /// body (the lead's decision, round 7, rev-u3: "hello [$f_g$](u)
            /// world." ran through f's tail and g's bowl), so the formula's
            /// own line goes under its ink there — the page has the room, no
            /// row clips it — as where the islands left out leave less than
            /// half (rule H, round 8). The page then draws another line than
            /// the window (`ownUnderInkRecordedForTesting`); the window
            /// keeps its look.
            func clear(_ band: CGRect, joins: Bool, others: Bool = false) -> [CGRect] {
                let crossing = inkGaps(in: band)
                if let kept = pieces(band, at: (others ? otherInk(in: band) : []) + crossing, joins: joins),
                   let left = withoutIslands(kept, of: band, crossing: crossing) {
                    return left
                }
                guard crossing.isEmpty else {
                    #if DEBUG
                    Self.ownUnderInkRecordedForTesting?.append((formula, linkForTesting))
                    #endif
                    return ownLine(onWords: false)
                }
                return [band]
            }
            /// The release's (6b03eee) row: under the line's bottom (its
            /// formulas' engine boxes, its text's descent).
            func lineBottom() -> CGRect {
                let bottoms = line.formulas.map { formula in
                    formula.rect.minY + Self.alignment(of: formula.typeset).minY * formula.rect.height
                        / max(formula.typeset.size.height, 1)
                }
                let lowest = (bottoms + (line.hasText ? [baseline + font.descender] : [])).min() ?? rect.minY
                let top = height - (height - lowest).rounded(.up)
                return CGRect(x: rect.minX, y: top - thickness, width: rect.width, height: thickness)
            }
            let chosen: [CGRect]
            switch look {
            case .words, .wordsCut, .release(words: true, _):
                // The words' line, whatever the look's cut in ems (the page
                // cuts at its own ink only, `pieces`): uncut where none of the
                // formula's ink meets it.
                chosen = clear(words, joins: true)
            case .own:
                chosen = ownLine(onWords: true)
            case .ownTight:
                // The whole-point row right under the room the look took in
                // ems, which holds the ink: under its foot, no air (the
                // window puts it on its row's last device rows, which a row's
                // clip ends; a page has none, so it never covers the foot —
                // the release's page line hangs under the line's bottom too).
                // Rounded down, never up into the ink.
                let lineUnit = em / CGFloat((reference?.ink ?? ink).perEm)
                let roomEnd = windowBaseline - CGFloat(choice.line.upperBound) * lineUnit
                let row = height - (height - roomEnd).rounded(.up)
                let underline = CGRect(x: rect.minX, y: row - thickness, width: rect.width, height: thickness)
                ownRow = true
                chosen = pieces(underline, at: otherInk(in: underline), joins: false) ?? [underline]
            case .release(words: false, _):
                // The release's row, cut where the formula's ink on this
                // page meets it.
                chosen = clear(lineBottom(), joins: false)
            }
            // The guard (round 8, the lead's design): never on more of the
            // formula's ink than the release's line here — the words' line
            // where the formula reached no deeper than the descender, placed
            // as the window placed it, and its line held the text's descent
            // (78f4d89's rule, in the run's font), else the line's bottom.
            #if DEBUG
            if FittingMathAttachment.skipsReleaseGuardForTesting { return (look, chosen, ownRow) }
            #endif
            let releaseCapHeight = font.capHeight * size / max(font.pointSize, 1)
            func releaseDepth(_ formula: (typeset: MathFormula.Typeset, rect: CGRect)) -> CGFloat {
                -FittingMathAttachment.bottomAboveBaseline(imageSize: formula.typeset.size,
                                                           alignment: Self.alignment(of: formula.typeset),
                                                           capHeight: releaseCapHeight, laidOut: formula.rect.size)
            }
            let descender = -font.descender
            let lineDepth = max(line.hasText ? descender : 0, line.formulas.map(releaseDepth).max() ?? 0)
            let release = releaseDepth((typeset, rect)) <= descender && lineDepth >= floor(descender)
                ? CGRect(x: minX, y: rounded(baseline + font.underlinePosition + font.underlineThickness) - thickness,
                         width: max(0, maxX - minX), height: thickness)
                : lineBottom()
            /// The area (points²) of `rects` on the formula's ink: its unit
            /// rows whose middle lies in a rect's rows, where they cover it.
            func inkMet(_ rects: [CGRect]) -> CGFloat {
                rects.reduce(0) { total, piece in
                    let rows = FittingMathAttachment.EmInk.rows(from: (windowBaseline - piece.maxY) / unit,
                                                                to: (windowBaseline - piece.minY) / unit)
                    return total + rows.reduce(0) { sum, row in
                        let spans = ink.spans(in: row..<(row + 1)).map {
                            (rect.minX + CGFloat($0.lowerBound) * unit)..<(rect.minX + CGFloat($0.upperBound) * unit)
                        }
                        return sum + FittingMathAttachment.covered(piece.minX..<piece.maxX, by: spans) * unit
                    }
                }
            }
            // Nor, where the formula reaches into the next line, on that
            // line's characters (their boxes) unless the release's line lies
            // on more of them: a chosen body face prints line by line at the
            // window's pitch (d1898c8) while a formula is drawn on its own
            // baseline, so a tall one reaches into the next line, and a line
            // under its ink struck that line's words. Below a formula clear
            // of it the next line only cuts pieces (`clear`, rule C).
            let nextLines = glyphs.filter { $0.maxY < baseline && $0.maxX > minX && $0.minX < maxX }
            let intoNextLine = nextLines.contains { $0.intersects(rect) }
            func textMet(_ rects: [CGRect]) -> CGFloat {
                rects.reduce(0) { total, piece in
                    nextLines.reduce(total) { sum, glyph in
                        let shared = piece.intersection(glyph)
                        return shared.isNull ? sum : sum + shared.width * shared.height
                    }
                }
            }
            guard inkMet(chosen) > inkMet([release]) + unit * unit / 2
                    || (intoNextLine && textMet(chosen) > unit * unit / 2 && textMet(chosen) >= textMet([release]))
            else { return (look, chosen, ownRow) }
            #if DEBUG
            Self.guardedRecordedForTesting?.append((formula, linkForTesting))
            #endif
            return (look, [release], false)
        }

        #if DEBUG
        /// Tests: when set, every look the page chooses (`plan`), in order,
        /// with its formula and context.
        static var looksRecordedForTesting: [(formula: String, link: String, look: FittingMathAttachment.UnderlineLook,
                                               context: FittingMathAttachment.UnderlineContext)]?
        /// Tests: when set, every formula whose words' or release's line on
        /// the page crossed its own glyphs where a cut kept less than half,
        /// so the page drew its own line under its ink instead (`plan`):
        /// where the page's line is not the window's.
        static var ownUnderInkRecordedForTesting: [(formula: String, link: String)]?
        /// Tests: when set, every formula whose line the guard replaced with
        /// the release's (`plan`).
        static var guardedRecordedForTesting: [(formula: String, link: String)]?
        #endif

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
