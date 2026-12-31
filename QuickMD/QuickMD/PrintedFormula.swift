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
    /// underline under it (`LinkUnderline`); `link`: that link's address.
    static func inline(_ latex: String, fontSize: CGFloat, underline: LinkUnderline? = nil, link: URL? = nil,
                       color: NSColor, background: NSColor, maxWidth: CGFloat) -> Inline? {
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
                                                 underline: underline, link: link))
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
            /// Link text: the link's address (`PrintedScratchPage.linkedFormulas`).
            var link: URL? = nil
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
            page.linkedFormulas = found.compactMap { formula, rect in formula.link.map { ($0, rect) } }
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
        /// (`\sqrt[n]{a+b}` at 28 pt: half a point to the right), and nothing
        /// may reach the next word or line. The engine sets its colours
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
    /// - WHICH line is the window's look (`FittingMathAttachment.underlineChoice`,
    ///   one rule, two callers),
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
    ///   window's rule), half a point of air each way; a piece shorter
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
        /// window's rule (`FittingMathAttachment.LinkUnderline.lineFont`).
        /// nil: `font` is both.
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
        /// `surroundings`: `text`'s, shared by all its linked formulas (one
        /// pass over the paragraph for all of them); nil reads it for this
        /// formula alone.
        init?(run: AttributedString.Runs.Run, in text: AttributedString, from start: AttributedString.Index,
              to end: AttributedString.Index, palette: PrintPalette, surroundings: Surroundings? = nil) {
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
            // The rest of its paragraph (to its newline), and how it and
            // the words around it read: from the paragraph's one pass —
            // made of this very text (another paragraph's would answer
            // wrongly without a sign; the same storage, checked in Debug only).
            assert(surroundings.map { PrintedLineBox.isSameStorage($0.text, text) } ?? true,
                   "LinkUnderline: surroundings made of another text")
            let surroundings = surroundings ?? Surroundings(text)
            let following = surroundings.following(end)
            breakFollows = following.breaks
            charactersFollowing = following.count
            let reading = surroundings.reading(from: start, to: end, embedded: run[TextDirectionAttribute.self]
                .map { $0 == TextDirectionAttribute.rightToLeftEmbedding })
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

        /// How a formula, the words on each side of it and the runs of text
        /// right beside it read (`Surroundings.reading(from:to:embedded:)`):
        /// true right to left.
        struct Reading: Equatable {
            let formula: Bool
            let before: Bool
            let after: Bool
            let runBefore: Bool
            let runAfter: Bool
        }

        /// What the linked formulas of ONE paragraph read of the text around
        /// them — the characters with ink that follow each to its paragraph's
        /// end (`charactersFollowing`, `breakFollows`) and how it and the words
        /// beside it read (`Reading`) —, read in one pass over the paragraph
        /// (1.18), made on its first linked formula (`PrintableMath.text`) and
        /// asked for each formula where it stands. Until 1.18 every formula
        /// walked the rest of its paragraph to its newline and all the text
        /// before it: k linked formulas in an n-character paragraph cost
        /// k × n steps (2,000 in one paragraph: 21 s of a 22 s export, 1.16
        /// took 8 s). The answers are the walks' own: each walk read a prefix
        /// or a suffix of the same sequence (the paragraph's characters; the
        /// scalars of its runs that are not formulas), so each answer is kept
        /// at every position, and a formula's is read at its own. An `end`
        /// that is no character boundary of `text` is walked as before.
        /// Main thread or not: nothing shared, one per paragraph.
        final class Surroundings {
            let text: AttributedString

            init(_ text: AttributedString) {
                self.text = text
            }

            /// The paragraph's characters (their starts), and for a walk
            /// from each one (and from the end): the characters with ink it
            /// counts and whether a hard break ends it.
            private lazy var characters: (starts: [AttributedString.Index], counts: [Int], breaks: [Bool]) = {
                var starts: [AttributedString.Index] = []
                var kinds: [Kind] = []
                let view = self.text.characters
                var index = view.startIndex
                while index < view.endIndex {
                    starts.append(index)
                    kinds.append(Kind(view[index]))
                    index = view.index(after: index)
                }
                #if DEBUG
                PrintedFormula.work.followingSteps.record(starts.count)
                #endif
                var counts = [Int](repeating: 0, count: starts.count + 1)
                var breaks = [Bool](repeating: false, count: starts.count + 1)
                for position in stride(from: starts.count - 1, through: 0, by: -1) {
                    switch kinds[position] {
                    case .paragraphEnd: break   // 0, no break
                    case .lineBreak: breaks[position] = true
                    case .ink, .blank:
                        counts[position] = counts[position + 1] + (kinds[position] == .ink ? 1 : 0)
                        breaks[position] = breaks[position + 1]
                    }
                }
                return (starts, counts, breaks)
            }()

            /// A character as the walk to a formula's newline takes it.
            private enum Kind {
                case paragraphEnd, lineBreak, ink, blank

                init(_ character: Character) {
                    if character == "\n" || character == "\r\n" || character == "\u{2029}" {
                        self = .paragraphEnd
                    } else if character == "\u{2028}" {
                        self = .lineBreak
                    } else {
                        self = !character.isWhitespace && character != "\u{FFFC}" ? .ink : .blank
                    }
                }
            }

            /// What follows `end` in its paragraph: the characters with ink
            /// up to its newline (a line or paragraph separator included), and
            /// whether that is a hard break (U+2028).
            func following(_ end: AttributedString.Index) -> (count: Int, breaks: Bool) {
                let known = characters
                let position = Self.firstPosition(in: known.starts, notBefore: end)
                if position < known.starts.count ? known.starts[position] == end : end == text.endIndex {
                    return (known.counts[position], known.breaks[position])
                }
                // Not a character boundary: the walk itself.
                var breaks = false, follows = 0
                for character in text.characters[end...] {
                    #if DEBUG
                    PrintedFormula.work.followingSteps.record()
                    #endif
                    let kind = Kind(character)
                    if kind == .paragraphEnd { break }
                    if kind == .lineBreak { breaks = true; break }
                    if kind == .ink { follows += 1 }
                }
                return (follows, breaks)
            }

            /// The scalars of the paragraph's runs that are not formulas,
            /// where each stands, and for each position in that sequence:
            /// `before` and `touchingBefore` as the scalars before it leave
            /// them, and the first strong direction from it to a hard break.
            private lazy var scalars: (indices: [AttributedString.Index], values: [Unicode.Scalar],
                                       before: [Bool?], touchingBefore: [Bool?], nextStrong: [Bool?]) = {
                var indices: [AttributedString.Index] = []
                var values: [Unicode.Scalar] = []
                let view = self.text.unicodeScalars
                for run in self.text.runs where !PrintedText.isFormula(run) {
                    var index = run.range.lowerBound
                    while index < run.range.upperBound {
                        indices.append(index)
                        values.append(view[index])
                        index = view.index(after: index)
                    }
                }
                #if DEBUG
                PrintedFormula.work.readingSteps.record(values.count)
                #endif
                var before = [Bool?](repeating: nil, count: values.count + 1)
                var touchingBefore = [Bool?](repeating: nil, count: values.count + 1)
                var last: Bool?, touching: Bool?
                for (position, scalar) in values.enumerated() {
                    if scalar == Self.lineBreak {
                        last = nil
                        touching = nil
                    } else if !LinkUnderline.isCombiningMark(scalar) {
                        // A combining mark (a Hebrew point, an Arabic haraka,
                        // an accent) goes with the letter it sits on (bidi W1).
                        let found = Self.strong(scalar)
                        touching = found ?? (LinkUnderline.isDigit(scalar) ? false : nil)
                        if let found { last = found }
                    }
                    before[position + 1] = last
                    touchingBefore[position + 1] = touching
                }
                var nextStrong = [Bool?](repeating: nil, count: values.count + 1)
                for position in stride(from: values.count - 1, through: 0, by: -1) {
                    let scalar = values[position]
                    nextStrong[position] = scalar == Self.lineBreak ? nil : Self.strong(scalar) ?? nextStrong[position + 1]
                }
                return (indices, values, before, touchingBefore, nextStrong)
            }()

            /// The text's own direction: its first strong character's,
            /// formulas left out. Read once per paragraph like the rest: the
            /// scalars that scan reads count as `readingSteps` (tests), so a
            /// scan per formula (1.17's) shows in the count.
            private lazy var textIsRightToLeft: Bool = {
                var scalarsRead = 0
                let rightToLeft = PrintedText.firstStrongIsRightToLeft(
                    self.text[self.text.startIndex..<self.text.endIndex], skipping: PrintedText.isFormula,
                    scalarsRead: &scalarsRead) == true
                #if DEBUG
                PrintedFormula.work.readingSteps.record(scalarsRead)
                #endif
                return rightToLeft
            }()

            /// Whether the formula `start..<end` of `text` reads right to left
            /// (`formula`), by the bidi rule for a neutral (a picture is one: N1, N2): the
            /// nearest strong characters before and after it on its line of the
            /// source (from the hard break before it to the one after; other
            /// formulas left out), where none stands the direction of its text;
            /// when the two agree, theirs, else its text's. Its text's direction:
            /// the window's right-to-left embedding (`TextDirectionAttribute`,
            /// `embedded`: print gives that part of the `Text` the window's
            /// direction, `PrintedText.directed`; false: the left-to-right one
            /// of an English line in a list that reads right to left, #83),
            /// else (nil) the `Text`'s own (its first strong character). And how the words on each side of it
            /// read (`before`, `after`): as their nearest strong character on
            /// the line, else as its text. And the run of text right beside it
            /// (`runBefore`, `runAfter`), by the character that touches the
            /// formula as `Text` resolves it: a letter's direction (a combining
            /// mark goes with the letter it sits on); a digit's left to right —
            /// numbers lie on an even level in text of either direction
            /// ("שלום [$x^2$١٢](u) עוד." left half a point
            /// open between the digits' line and the formula's, read as the
            /// Hebrew text's); else a space or sign stands between, and that goes
            /// with the words beside it where they read left to right, else with
            /// its text — as `Text` lays them out (measured at 8×:
            /// in "- שלום [$x^2$ hello](u) עוד." the space before "hello" ran
            /// left to right with it, in "- hello [שלום $x^2$](u) world." the
            /// space after "שלום" left to right with its text, in "טקסט [$y^2$
            /// שלום](u) עוד." right to left with both). Asked for a formula in
            /// link text only.
            func reading(from start: AttributedString.Index, to end: AttributedString.Index,
                         embedded: Bool?) -> Reading {
                let base = embedded ?? textIsRightToLeft
                let known = scalars
                // The scalars before the formula: those standing before
                // `start`; after it, those from `end` on.
                let first = Self.firstPosition(in: known.indices, notBefore: start)
                let before = known.before[first], touchingBefore = known.touchingBefore[first]
                let next = Self.firstPosition(in: known.indices, notBefore: end)
                let after = known.nextStrong[next]
                // The first scalar after it, as `touchingBefore`; nothing
                // where a hard break stands first.
                var touchingAfter: Bool?
                if next < known.values.count, known.values[next] != Self.lineBreak {
                    let scalar = known.values[next]
                    touchingAfter = Self.strong(scalar) ?? (LinkUnderline.isDigit(scalar) ? false : nil)
                }
                let left = before ?? base, right = after ?? base
                return Reading(formula: left == right ? left : base, before: left, after: right,
                               runBefore: touchingBefore ?? (before == false ? false : base),
                               runAfter: touchingAfter ?? (after == false ? false : base))
            }

            private static let lineBreak = Unicode.Scalar(0x2028)!

            /// A strong character's direction (true right to left); nil for
            /// any other.
            private static func strong(_ scalar: Unicode.Scalar) -> Bool? {
                if PrintedText.isStrongRightToLeft(scalar) { return true }
                if scalar.value == 0x200E || PrintedText.isLeftToRightLetter(scalar) { return false }
                return nil
            }

            /// The first position of `indices` (ascending) at or after
            /// `index`: how many stand before it.
            private static func firstPosition(in indices: [AttributedString.Index],
                                              notBefore index: AttributedString.Index) -> Int {
                var low = 0, high = indices.count
                while low < high {
                    let middle = (low + high) / 2
                    if indices[middle] < index { low = middle + 1 } else { high = middle }
                }
                return low
            }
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
        /// window's).
        /// A piece of a line cut at the formula's ink with its own ink on
        /// both sides and below it (an island inside a Σ) is left out, and
        /// where less than half is then left the formula's own line goes
        /// under its ink; and a guard: where the rects lie on more of the
        /// formula's ink than the release's line would here
        /// (`inkMet`), or touch the next line's characters where the
        /// release's line touches no ink, or more of them than that line
        /// clear of the formula's ink, the release's line is drawn.
        func plan(under rect: CGRect, of typeset: MathFormula.Typeset,
                  among formulas: [(typeset: MathFormula.Typeset, rect: CGRect)], glyphs: [CGRect],
                  height: CGFloat) -> (look: FittingMathAttachment.UnderlineLook, rects: [CGRect]) {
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
            // line ("hello [$x^2$ $y^2$](u) world.").
            // Formulas that touch draw one line already.
            let others = line.formulas.map(\.rect).filter { $0 != rect }
            let joinsLeft = (rightToLeft ? precedesUnderlined : followsUnderlined) && (text.contains {
                $0.maxX > rect.minX - reach - (leftWordsRightToLeft ? font.pointSize : 0)
                    && $0.maxX <= rect.minX + 0.5
            } || others.contains { $0.maxX > rect.minX - reach && $0.maxX <= rect.minX - 0.5 })
            let joinsRight = (rightToLeft ? followsUnderlined : precedesUnderlined) && (text.contains {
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
            // not the formula's (in "- שלום [$x^2$
            // hello](u) עוד." the formula reads right to left, the run beside
            // it left to right, and half a point stayed open between them;
            // in "- hello [שלום $x^2$](u) world." a whole point). Where the
            // formula ends the run it stops that much short, at the end its
            // own direction gives.
            let overlap: CGFloat = color.cgColor.alpha >= 1 ? Self.joinOverlap : 0
            let minX: CGFloat, maxX: CGFloat
            if joinsLeft {
                minX = rect.minX - overlap - (leftRunRightToLeft ? 0 : Self.runEndInset)
            } else {
                minX = rightToLeft ? rect.minX + Self.runEndInset : rect.minX
            }
            if joinsRight {
                maxX = rect.maxX + overlap + (rightRunRightToLeft ? Self.runEndInset : 0)
            } else {
                maxX = rightToLeft ? rect.maxX : rect.maxX - Self.runEndInset
            }
            let words = CGRect(x: minX, y: top - thickness, width: max(0, maxX - minX), height: thickness)
            guard let ink, let metrics = FittingMathAttachment.emFont(of: .init(font: face, color: color, style: 1))
            else { return (.words, [words]) }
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
            // on the formula's LEFT (counted on its right, a right-to-left
            // line whose rest stands left of the formula finds nothing after
            // it, and the next paragraph's line below sets `nextIsParagraph`:
            // the page would take `.own` where the window draws its line on
            // the formula's own line).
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
            /// line. Never at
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
            let near = formulas.filter { $0.rect != rect }.map(\.rect) + glyphs.filter { glyph in
                !formulas.contains { $0.rect.insetBy(dx: -0.5, dy: -0.5).contains(glyph) }
            }
            func otherInk(in band: CGRect) -> [Range<CGFloat>] {
                near.filter {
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
            func ownLine(onWords wordsAllowed: Bool) -> [CGRect] {
                let air = max(0.25, CGFloat(max(1, metrics.words.count / 2)) * unit)
                let inkBottom = windowBaseline - CGFloat(ink.bottom) * unit
                let row = height - (height - (inkBottom - air)).rounded(.up)
                if wordsAllowed, row >= words.maxY {
                    return clear(words, joins: true, others: true)
                }
                let underline = CGRect(x: rect.minX, y: row - thickness, width: rect.width, height: thickness)
                return pieces(underline, at: otherInk(in: underline), joins: false) ?? [underline]
            }
            /// `kept`, the pieces of `band` cut at the formula's ink
            /// (`crossing`) and other ink, without the islands: a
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
            /// body ("hello [$f_g$](u) world." would run through f's tail and
            /// g's bowl), so the formula's own line goes under its ink there —
            /// the page has the room, no row clips it — as where the islands
            /// left out leave less than half. The page then draws another line than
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
            /// The release's row: under the line's bottom (its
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
                chosen = pieces(underline, at: otherInk(in: underline), joins: false) ?? [underline]
            case .release(words: false, _):
                // The release's row, cut where the formula's ink on this
                // page meets it.
                chosen = clear(lineBottom(), joins: false)
            }
            // The guard: never on more of the
            // formula's ink than the release's line here — the words' line
            // where the formula reached no deeper than the descender, placed
            // as the window placed it, and its line held the text's descent
            // (the release's rule, in the run's font), else the line's bottom.
            #if DEBUG
            if FittingMathAttachment.skipsReleaseGuardForTesting { return (look, chosen) }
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
            // window's pitch while a formula is drawn on its own
            // baseline, so a tall one reaches into the next line, and a line
            // under its ink struck that line's words. Below a formula clear
            // of it the next line only cuts pieces (`clear`).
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
            // Nor on the next line's characters where the release's line
            // touches no ink: a line with air under the formula's ink lay on
            // the tops of the ascenders of a next line set close under the
            // formula ([$\binom{n}{k}$](u) over "below" in Times New Roman),
            // or was cut in two around its "l" ([$\int_0^1 f$](u) in bold),
            // where the release's line, under the formula's box, was clear
            // of every glyph. A glyph or another formula within an ink unit
            // of the line (its pieces on a row joined) touches; the formula's
            // own ink only where the line lies above its outlines' lowest
            // point and on its reading: a row read whole where any of it is
            // inked put a line 0.14 pt under the foot of
            // [$\sqrt{\frac{a}{b}}$](u) on it (touching a foot is no fault).
            // Nor, where the release's line is clear of the formula's ink,
            // on more of the next line than that line (the boxes' area
            // within an ink unit): never worse than the release there. A
            // bold link's 2-pt line comes within an ink unit of the next
            // line's boxes too, so "touches nothing" alone kept the own line
            // on the ascenders where the release's lay on less of them
            // ([$\binom{n}{k}$](u) in bold over "below" in Times New Roman;
            // [$\sum_i$](u) over the "b" and "l" in Papyrus).
            // Where the release's line touches ink the next line only cuts
            // pieces (`clear`).
            func touches(_ piece: CGRect, _ boxes: [CGRect]) -> Bool {
                let reach = piece.insetBy(dx: 0, dy: -unit)
                return boxes.contains { $0.minX < piece.maxX && $0.maxX > piece.minX && reach.intersects($0) }
            }
            /// The area (points²) of `boxes` within an ink unit of `piece`.
            func contact(_ piece: CGRect, _ boxes: [CGRect]) -> CGFloat {
                boxes.reduce(0) { sum, box in
                    let shared = piece.insetBy(dx: 0, dy: -unit).intersection(box)
                    return shared.isNull ? sum : sum + shared.width * shared.height
                }
            }
            let display = typeset.display
            let outlines = MTDisplayInk.bounds(of: display, in: CGPoint(x: -display.position.x, y: -display.position.y))
            let inkBottom = rect.minY + (display.position.y + outlines.minY) * rect.height / max(typeset.size.height, 1)
            let joined = Dictionary(grouping: chosen, by: \.minY).values.map { $0.reduce(CGRect.null) { $0.union($1) } }
            let releaseClear = release.maxY <= inkBottom + 0.001 || inkMet([release]) == 0
            let releaseTouchesNothing = !touches(release, near)
            let landsOnNextLine = releaseClear
                && (joined.contains { touches($0, nextLines) } && releaseTouchesNothing
                    || chosen.reduce(0) { $0 + contact($1, nextLines) } > contact(release, near))
            #if DEBUG
            if landsOnNextLine {
                Self.landedOnNextLineRecordedForTesting?.append((formula, linkForTesting, releaseTouchesNothing))
            }
            #endif
            guard inkMet(chosen) > inkMet([release]) + unit * unit / 2
                    || (intoNextLine && textMet(chosen) > unit * unit / 2 && textMet(chosen) >= textMet([release]))
                    || landsOnNextLine
            else { return (look, chosen) }
            #if DEBUG
            Self.guardedRecordedForTesting?.append((formula, linkForTesting))
            #endif
            return (look, [release])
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
        /// Tests: when set, every formula whose line touched more of the next
        /// line's characters than the release's line, which is clear of the
        /// formula's ink (`plan`), and whether that line touches no glyph or
        /// other formula at all.
        static var landedOnNextLineRecordedForTesting: [(formula: String, link: String, releaseTouchesNothing: Bool)]?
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
        /// The characters read for what follows a linked formula in its
        /// paragraph (`LinkUnderline.charactersFollowing`), and the scalars
        /// read for the direction of the words around it (`Reading`): one
        /// pass per paragraph (`LinkUnderline.Surroundings`, 1.18), not one
        /// per formula.
        let followingSteps = PrintedLayout.Count()
        let readingSteps = PrintedLayout.Count()

        func reset() {
            for count in [placeholders, scratches, formulasPlaced, formulasDrawn, followingSteps, readingSteps] {
                count.reset()
            }
        }

        var total: Int {
            placeholders.count + scratches.count + formulasPlaced.count + formulasDrawn.count + followingSteps.count
                + readingSteps.count
        }
    }
    #endif
}
