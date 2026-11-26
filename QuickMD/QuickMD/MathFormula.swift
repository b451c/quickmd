import AppKit

// MARK: - Colours written in a formula (v1.17)

/// What colour a formula's author asked for is drawn in.
///
/// The owner's rule (2026-11-26, on the engine board): colours written in a
/// formula (`\color`, `\textcolor`, `\colorbox`; the engine reads `#RRGGBB`
/// only, see below) are drawn as written — EXCEPT a colour that would be
/// invisible, which is drawn in the formula's own colour instead: black and
/// near-black on a dark theme, white and near-white on a light one.
///
/// "Near" is a contrast rule against what the colour is drawn on: the
/// theme's background role (the page, print's white paper), or the box an
/// author's `\colorbox` paints. Below `minimumContrast` the colour reads as
/// the page itself. Black on every dark theme QuickMD ships is 1.27–1.68 : 1
/// against its background, white on every light one 1.00–1.08 : 1; near-black
/// up to about #444 and near-white down to about #CCC fall below too, as do
/// the lightest pure colours on a light page (yellow 1.03, cyan 1.20, lime
/// 1.31 on Auto). Colours an author picks to be seen stay: red 4.1, pure blue
/// 1.93 on Auto dark, orange 1.89 on Auto light.
///
/// Text on a `\colorbox` is held to the same rule against the BOX: a white
/// box on a dark theme would otherwise carry the theme's light text. It
/// takes the formula's colour when that reads on the box, else black or
/// white, whichever reads better. The box itself is drawn as written: a box
/// the colour of the page hides nothing.
///
/// Colours the engine does not read (named ones such as `red`, or `#F00`
/// short hex read as another colour) are not this rule's business: a name
/// gives no colour, so its argument is drawn in the formula's colour — the
/// content is never dropped.
///
/// Compiled into the app and the test target; every path that typesets
/// (`MathFormula.render`) goes through `drawnColor`.
enum MathColorRule {
    /// The least contrast (WCAG 2 ratio, 1…21) at which a written colour is
    /// drawn as written. See the type's comment for what falls below it.
    static let minimumContrast: CGFloat = 1.75

    /// THE rule: `written` as it is drawn on `background` in a formula whose
    /// own colour is `textColor`.
    /// - `written` reads on `background` (or cannot be judged): `written`.
    /// - It does not: `textColor`, when that reads there (always, on a
    ///   theme's own background) — else black or white, whichever contrasts
    ///   more with `background` (text on an author's box).
    static func drawnColor(_ written: NSColor, on background: NSColor, textColor: NSColor) -> NSColor {
        guard let ratio = contrast(written, on: background), ratio < minimumContrast else { return written }
        if let text = contrast(textColor, on: background), text < minimumContrast {
            let onBlack = contrast(.black, on: background) ?? 0
            let onWhite = contrast(.white, on: background) ?? 0
            return onBlack >= onWhite ? .black : .white
        }
        return textColor
    }

    /// The WCAG 2 contrast ratio of `color` drawn on `background` (a
    /// translucent `color` is blended over it first), or nil when either has
    /// no sRGB value (a pattern colour): such a colour is left alone.
    static func contrast(_ color: NSColor, on background: NSColor) -> CGFloat? {
        guard let back = background.usingColorSpace(.sRGB), let front = color.usingColorSpace(.sRGB) else { return nil }
        let alpha = front.alphaComponent
        func blend(_ f: CGFloat, _ b: CGFloat) -> CGFloat { f * alpha + b * (1 - alpha) }
        let shown = (blend(front.redComponent, back.redComponent), blend(front.greenComponent, back.greenComponent),
                     blend(front.blueComponent, back.blueComponent))
        let shownLuminance = luminance(shown)
        let backLuminance = luminance((back.redComponent, back.greenComponent, back.blueComponent))
        return (max(shownLuminance, backLuminance) + 0.05) / (min(shownLuminance, backLuminance) + 0.05)
    }

    /// WCAG 2 relative luminance of an sRGB colour.
    private static func luminance(_ rgb: (CGFloat, CGFloat, CGFloat)) -> CGFloat {
        func linear(_ value: CGFloat) -> CGFloat {
            let v = min(1, max(0, value))
            return v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * linear(rgb.0) + 0.7152 * linear(rgb.1) + 0.0722 * linear(rgb.2)
    }
}

// MARK: - One formula, typeset and drawn

/// Every formula the app draws comes from here: inline attachments, `$$`
/// blocks and their row height, display formulas in quotes and alerts,
/// print and PDF. It is `MathImage.asImage()` (the engine's own entry,
/// left untouched) with two additions between typesetting and drawing:
/// - `MathColorRule` on the display tree — the colours an author wrote live
///   on the tree (`localTextColor`, `localBackgroundColor`), so that is the
///   one place where they can be judged against the page;
/// - the image is grown where the engine draws outside its own box
///   (`drawnBox`: a root's degree, a stretchy arrow), which MathImage cuts off.
/// Otherwise size, position and drawing are MathImage's line for line
/// (`MathEngineTests` compares the two pixel for pixel), so a formula
/// without colours drawn inside its box looks exactly as before.
///
/// Main thread only, like the engine (`BlockHeightMeasurer.swift`'s thread rule).
enum MathFormula {
    struct Rendered {
        /// `ceil` of the formula's width and height; drawn on demand (vector).
        /// Its `alignmentRect` is `Typeset.alignment`: what a line of text
        /// centres on its cap height (`FittingMathAttachment`).
        let image: NSImage
        /// Below the baseline (print sits the image on the baseline by it).
        let descent: CGFloat
    }

    /// `latex` typeset at `fontSize` in `textColor` for `background`, or nil
    /// when it does not parse or typeset. `labelMode` / `textAlignment` as
    /// `MathImage` takes them (display: `$$` and quote formulas; text: inline).
    static func render(_ latex: String, fontSize: CGFloat, textColor: NSColor, background: NSColor,
                       labelMode: MTMathUILabelMode = .display,
                       textAlignment: MTTextAlignment = .center) -> Rendered? {
        typeset(latex, fontSize: fontSize, textColor: textColor, background: background,
                labelMode: labelMode, textAlignment: textAlignment).map(rendered)
    }

    /// The image of a typeset formula: drawn on demand from its display.
    static func rendered(_ typeset: Typeset) -> Rendered {
        let display = typeset.display
        let image = NSImage(size: typeset.size, flipped: false) { _ in
            guard let context = NSGraphicsContext.current?.cgContext else { return false }
            context.saveGState()
            display.draw(context)
            context.restoreGState()
            return true
        }
        image.alignmentRect = typeset.alignment
        return Rendered(image: image, descent: typeset.descent)
    }

    /// A formula typeset, coloured and placed for its image.
    struct Typeset {
        /// What was parsed (typesetting never changes it).
        let list: MTMathList
        /// Positioned in an image of `size` (its origin is the image's).
        let display: MTMathListDisplay
        let size: CGSize
        /// Below the baseline: the engine's depth, or more where ink lies
        /// below its box (`drawnBox`).
        let descent: CGFloat
        /// The box a line of text places the formula by, in the image's
        /// coordinates: from the formula's baseline down by the ENGINE's
        /// depth, as tall as the engine's box but at least half the font size
        /// (MathImage's rule) — not the image, which also holds the ink the
        /// engine draws outside its box. An inline formula is centred on the
        /// text's cap height by this box (`FittingMathAttachment`), so a root's
        /// degree that grows the image grows it upwards and the formula's
        /// baseline stays where 1.16 put it.
        let alignment: CGRect
    }

    /// The display `render` draws, coloured and placed in an image of `size`
    /// (MathImage.asImage → layoutImage, with its zero content insets; the
    /// box grown to the ink, `drawnBox`).
    static func typeset(_ latex: String, fontSize: CGFloat, textColor: NSColor, background: NSColor,
                        labelMode: MTMathUILabelMode = .display,
                        textAlignment: MTTextAlignment = .center) -> Typeset? {
        var error: NSError?
        let style: MTLineStyle = labelMode == .display ? .display : .text
        // A formula nested deeper than the parser's stack allows fails to
        // parse (`MTMathListBuilder.maximumDepth`, a local engine edit).
        guard let list = MTMathListBuilder.build(fromString: latex, error: &error), error == nil,
              // Nested deeper than any document needs: shown as its source,
              // never handed to the typesetter (`MathInk.maximumNesting`).
              MathInk.nestsWithinLimit(list)
        else { return nil }
        #if DEBUG
        typesetsForTesting += 1
        #endif
        guard let display = MTTypesetter.createLineForMathList(
            list, font: MathFont.latinModernFont.mtfont(size: fontSize), style: style)
        else { return nil }

        applyColorRule(to: display, textColor: textColor, background: background)
        display.textColor = textColor

        // The box: the engine's (MathImage's), grown where ink lies outside it.
        let box = drawnBox(of: display)
        let size = CGSize(width: ceil(box.width), height: ceil(box.height))
        let x: CGFloat
        switch textAlignment {
        case .left: x = 0
        case .center: x = (size.width - box.width) / 2
        case .right: x = size.width - box.width
        }
        // Centred in its own image. Not MathImage's `max(height, fontSize / 2)`:
        // that pushed a formula shorter than half the font size (`\ldots`,
        // `.`, `,`, `\_`) below its image, where nothing of it was drawn.
        display.position = CGPoint(x: x - box.minX, y: (size.height - box.height) / 2 - box.minY)
        let engineBottom = display.position.y - display.descent
        let alignment = CGRect(x: 0, y: engineBottom, width: size.width,
                               height: max(display.ascent + display.descent, fontSize / 2))
        return Typeset(list: list, display: display, size: size, descent: -box.minY, alignment: alignment)
    }

    #if DEBUG
    /// Tests: formulas handed to the typesetter so far (a work counter).
    static var typesetsForTesting = 0
    #endif

    // MARK: A display formula, typeset once

    /// A display formula (display style, centred) typeset once per (latex,
    /// size, colours) and shared: a `$$` block's measurer (and every
    /// re-measure at a new width), its view (`MathFormulaView`), quote
    /// formulas, the `typesets` check and print. Until 1.17 a `$$` was
    /// typeset three times per parse and again on every width change. Inline
    /// formulas are not kept: their strings are (`MeasuredBlocks.converted`).
    ///
    /// The display is shared between images, so nothing may change it after
    /// `typeset` (nothing does: the colour rule runs inside `typeset`).
    /// Main thread only, like the engine. Bounded: dropped wholesale past
    /// `cacheLimit` (as `FittingMathAttachment`'s underline scratch).
    static func cachedDisplay(_ latex: String, fontSize: CGFloat, textColor: NSColor,
                              background: NSColor) -> Typeset? {
        let key = CacheKey(latex: latex, fontSize: fontSize, textColor: CacheKey.components(textColor),
                           background: CacheKey.components(background))
        if let hit = cache[key] { return hit.typeset }
        if cache.count >= cacheLimit { cache.removeAll() }
        let made = typeset(latex, fontSize: fontSize, textColor: textColor, background: background)
        cache[key] = CacheEntry(typeset: made)
        return made
    }

    /// The most display formulas kept (a few documents' worth).
    static let cacheLimit = 512
    private static var cache: [CacheKey: CacheEntry] = [:]

    #if DEBUG
    /// Tests: how many display formulas are kept.
    static var cachedDisplayCountForTesting: Int { cache.count }
    #endif

    private struct CacheEntry {
        /// nil: the formula does not typeset (kept too: not tried again).
        let typeset: Typeset?
    }

    private struct CacheKey: Hashable {
        let latex: String
        let fontSize: CGFloat
        let textColor: [CGFloat]
        let background: [CGFloat]

        /// sRGB components, or the colour's description for one without them.
        static func components(_ color: NSColor) -> [CGFloat] {
            guard let srgb = color.usingColorSpace(.sRGB) else { return [-1, CGFloat(color.description.hashValue)] }
            return [srgb.redComponent, srgb.greenComponent, srgb.blueComponent, srgb.alphaComponent]
        }
    }

    // MARK: Nothing drawn outside the image

    /// The rectangle a formula draws in, relative to its origin (baseline
    /// left): the engine's own box (`width`, `ascent`, `descent`, what
    /// `MathImage` makes its image of), grown on any side where something
    /// draws outside it. The engine leaves out two things: the degree of a
    /// root over a short radicand (`\sqrt[3]{x}`: the 3 rose 4 pt above the
    /// box and was cut off), and a stretchy arrow wider than what it is over
    /// (`\overrightarrow{x}`: both ends cut). Both also in 1.16. A formula
    /// drawn inside its box keeps exactly MathImage's box (growth under
    /// 0.01 pt is ignored: it would only round the image up by a point).
    static func drawnBox(of display: MTDisplay) -> CGRect {
        let engine = CGRect(x: 0, y: -display.descent, width: display.width, height: display.ascent + display.descent)
        let ink = inkBounds(of: display, in: CGPoint(x: -display.position.x, y: -display.position.y))
        guard !ink.isNull else { return engine }
        let tolerance: CGFloat = 0.01
        let minX = ink.minX < engine.minX - tolerance ? ink.minX : engine.minX
        let minY = ink.minY < engine.minY - tolerance ? ink.minY : engine.minY
        let maxX = ink.maxX > engine.maxX + tolerance ? ink.maxX : engine.maxX
        let maxY = ink.maxY > engine.maxY + tolerance ? ink.maxY : engine.maxY
        return CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
    }

    /// Where `display` draws, in the coordinates its parent draws in, moved
    /// by `offset` — each class as its `draw` places itself and its parts.
    /// Glyphs by their outlines; rules, frames and backgrounds by the box
    /// they are drawn in. `CGRect.null` when it draws nothing.
    private static func inkBounds(of display: MTDisplay, in offset: CGPoint) -> CGRect {
        let at = CGPoint(x: offset.x + display.position.x, y: offset.y + display.position.y)
        let box = CGRect(x: at.x, y: at.y - display.descent, width: display.width, height: display.ascent + display.descent)
        var ink = display.localBackgroundColor != nil ? box : CGRect.null
        switch display {
        case let line as MTCTLineDisplay:
            let glyphs = CTLineGetBoundsWithOptions(line.line, .useGlyphPathBounds)
            if !glyphs.isEmpty { ink = ink.union(glyphs.offsetBy(dx: at.x, dy: at.y)) }
        case let list as MTMathListDisplay:
            // Its parts are placed relative to the list.
            for part in list.subDisplays { ink = ink.union(inkBounds(of: part, in: at)) }
        case let glyph as MTGlyphDisplay:
            if let font = glyph.font, var code = glyph.glyph {
                var outline = CGRect.zero
                CTFontGetBoundingRectsForGlyphs(font.ctFont, .horizontal, &code, &outline, 1)
                if !outline.isEmpty {
                    let scaled = CGRect(x: outline.minX * glyph.scaleX, y: outline.minY,
                                        width: outline.width * glyph.scaleX, height: outline.height)
                    ink = ink.union(scaled.offsetBy(dx: at.x, dy: at.y - glyph.shiftDown))
                }
            }
        case let construction as MTGlyphConstructionDisplay:
            if let font = construction.font {
                for (index, var code) in construction.glyphs.prefix(construction.numGlyphs).enumerated() {
                    var outline = CGRect.zero
                    CTFontGetBoundingRectsForGlyphs(font.ctFont, .horizontal, &code, &outline, 1)
                    let place = construction.positions[index]
                    if !outline.isEmpty {
                        ink = ink.union(outline.offsetBy(dx: at.x + place.x, dy: at.y - construction.shiftDown + place.y))
                    }
                }
            }
        case let accent as MTAccentDisplay:
            // The accent glyph is placed relative to the accent display.
            ink = ink.union(box)
            if let accentee = accent.accentee { ink = ink.union(inkBounds(of: accentee, in: offset)) }
            if let mark = accent.accent { ink = ink.union(inkBounds(of: mark, in: at)) }
        case let stretched as MTStretchedGlyphDisplay:
            // Drawn across its width at `glyphShiftUp`, as tall as the glyph.
            var code = stretched.glyph
            var outline = CGRect.zero
            CTFontGetBoundingRectsForGlyphs(stretched.font.ctFont, .horizontal, &code, &outline, 1)
            ink = ink.union(box)
            if !outline.isEmpty {
                ink = ink.union(CGRect(x: at.x, y: at.y + stretched.glyphShiftUp + outline.minY,
                                       width: stretched.width, height: outline.height))
            }
            if let inner = stretched.inner { ink = ink.union(inkBounds(of: inner, in: offset)) }
        default:
            // Fractions, radicals, limits, over/underlines, frames: their
            // rules and signs lie in their box; their parts are placed in
            // the parent's coordinates.
            ink = ink.union(box)
            for part in children(of: display) { ink = ink.union(inkBounds(of: part, in: offset)) }
        }
        return ink
    }

    // MARK: The colour rule on the display tree

    /// Every colour an author wrote in the tree under `root`, as
    /// `MathColorRule.drawnColor` draws it. Must run BEFORE `root.textColor`
    /// is set: that setter hands the local colours down.
    ///
    /// It follows the engine's own hand-down: a display's `localTextColor`
    /// counts only when its parent is a list (`MTMathListDisplay.textColor`);
    /// every other parent gives its children its own colour. A
    /// `localBackgroundColor` (a `\colorbox`) is what everything inside it is
    /// drawn on.
    static func applyColorRule(to root: MTMathListDisplay, textColor: NSColor, background: NSColor) {
        visit(root, inherited: textColor, on: background, textColor: textColor, parentIsList: false)
    }

    private static func visit(_ display: MTDisplay, inherited: NSColor, on background: NSColor,
                              textColor: NSColor, parentIsList: Bool) {
        let under = display.localBackgroundColor ?? background
        var color = inherited
        if parentIsList {
            if let written = display.localTextColor {
                color = MathColorRule.drawnColor(written, on: under, textColor: textColor)
                if color !== written { display.localTextColor = color }
            } else if display.localBackgroundColor != nil {
                // Text on an author's box with no colour of its own.
                color = MathColorRule.drawnColor(inherited, on: under, textColor: textColor)
                if color !== inherited { display.localTextColor = color }
            }
        }
        let isList = display is MTMathListDisplay
        for child in children(of: display) {
            visit(child, inherited: color, on: under, textColor: textColor, parentIsList: isList)
        }
    }

    /// The displays `display` draws inside itself, per display class of the
    /// engine (dc079d8). The engine has no enum of display kinds, so
    /// `MathEngineTests.testEveryDisplayClassIsKnownToTheColourRule` lists
    /// the engine's display classes at run time and fails on one that is not
    /// in `displayClasses`.
    static func children(of display: MTDisplay) -> [MTDisplay] {
        func present(_ parts: MTDisplay?...) -> [MTDisplay] { parts.compactMap { $0 } }
        switch display {
        case let list as MTMathListDisplay: return list.subDisplays
        case let fraction as MTFractionDisplay: return present(fraction.numerator, fraction.denominator)
        case let radical as MTRadicalDisplay: return present(radical.radicand, radical.degree)
        case let limits as MTLargeOpLimitsDisplay: return present(limits.nucleus, limits.upperLimit, limits.lowerLimit)
        case let line as MTLineDisplay: return present(line.inner)
        case let accent as MTAccentDisplay: return present(accent.accentee, accent.accent)
        case let box as MTBoxDisplay: return present(box.inner)
        case let stretched as MTStretchedGlyphDisplay: return present(stretched.inner)
        default:
            // Leaves: a run of glyphs (MTCTLineDisplay), one glyph or a glyph
            // construction (delimiters, big operators, the radical sign).
            return []
        }
    }

    /// Every display class `children(of:)` decides, leaves included.
    static let displayClasses: [MTDisplay.Type] = [
        MTDisplay.self, MTDisplayDS.self,
        MTMathListDisplay.self, MTFractionDisplay.self, MTRadicalDisplay.self, MTLargeOpLimitsDisplay.self,
        MTLineDisplay.self, MTAccentDisplay.self, MTBoxDisplay.self, MTStretchedGlyphDisplay.self,
        MTCTLineDisplay.self, MTGlyphDisplay.self, MTGlyphConstructionDisplay.self,
    ]
}

// MARK: - The `$$` block's formula on screen

/// What a `$$` row shows (`MathBlockView`): the formula its height was
/// measured from (`MathFormula.typeset`, the call behind
/// `MathRendering.displaySize`), typeset ONCE per formula, colour and zoom,
/// and drawn in the box `BlockLayout.Math.displayFrame` gives it — scaled
/// down when the column is narrower than the formula. Vector at every scale:
/// `draw` draws the display tree itself into the view's context under a
/// scale transform, nothing is rasterised before the scale, so it is as
/// sharp on Retina at 60 % as at 100 %. A new width only redraws.
///
/// Until 1.17 this was `MTMathUILabel`, which typesets again at its frame's
/// width on every layout: the measured row (typeset at width 0) and the drawn
/// formula could differ, and it could not apply `MathColorRule`.
final class MathFormulaView: NSView {
    /// The formula at its natural size (nil: nothing to draw).
    private(set) var typeset: MathFormula.Typeset?
    private var shown: (latex: String, fontSize: CGFloat, textColor: NSColor, background: NSColor)?

    /// Typesets only when something it depends on changed (a SwiftUI update
    /// of the row calls this with the same values).
    func show(_ latex: String, fontSize: CGFloat, textColor: NSColor, background: NSColor) {
        if let shown, shown.latex == latex, shown.fontSize == fontSize,
           Self.same(shown.textColor, textColor), Self.same(shown.background, background) { return }
        shown = (latex, fontSize, textColor, background)
        // The measurer's very formula (`MathRendering.displayFormula`).
        typeset = MathFormula.cachedDisplay(latex, fontSize: fontSize, textColor: textColor, background: background)
        invalidateIntrinsicContentSize()
        needsDisplay = true
    }

    /// The formula's natural size (what `MathRendering.displaySize` measures).
    var naturalSize: CGSize { typeset?.size ?? .zero }

    /// The view's size in a column `columnWidth` wide (`displayFrame`).
    func size(inColumn columnWidth: CGFloat) -> CGSize {
        BlockLayout.Math.displayFrame(formula: naturalSize, columnWidth: columnWidth).size
    }

    override var intrinsicContentSize: NSSize { naturalSize }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let typeset, typeset.size.width > 0,
              let context = NSGraphicsContext.current?.cgContext else { return }
        // The view is the formula's box (`size(inColumn:)`): its width is the
        // scaled width, so the same rule on it gives the same scale; at the
        // floor the box is wider than the column and its parent centres it.
        let scale = BlockLayout.Math.displayScale(formulaWidth: typeset.size.width, columnWidth: bounds.width)
        context.saveGState()
        context.translateBy(x: (bounds.width - typeset.size.width * scale) / 2,
                            y: (bounds.height - typeset.size.height * scale) / 2)
        context.scaleBy(x: scale, y: scale)
        typeset.display.draw(context)
        context.restoreGState()
    }

    // MARK: Accessibility

    /// A formula reads as an image labelled with its LaTeX source, so
    /// VoiceOver and accessibility dumps can tell what it is (the copy of a
    /// `$$` block writes the same source).
    override func isAccessibilityElement() -> Bool { shown != nil }
    override func accessibilityRole() -> NSAccessibility.Role? { .image }
    override func accessibilityLabel() -> String? { shown?.latex }

    private static func same(_ a: NSColor, _ b: NSColor) -> Bool {
        a == b || (a.usingColorSpace(.sRGB).map { $0 == b.usingColorSpace(.sRGB) } ?? false)
    }
}

// MARK: - Math Engine Seam

extension MathRendering {
    /// The production math engine (vendored SwiftMath) behind the
    /// measurer's seam: every closure goes through `MathFormula.render`, so
    /// the colour rule holds on every path and the `$$` view draws the very
    /// image its row was measured from. Lives here rather than in
    /// `BlockHeightMeasurer.swift`, so that file stays free of the engine.
    ///
    /// `displaySize` is that formula's natural size (`ceil` of its box at
    /// maxWidth 0), `displayHeight` its height: what `MathBlockView` draws,
    /// scaled into the column by `BlockLayout.Math.displayFrame`.
    static let swiftMath = MathRendering(
        inlineImage: { latex, theme, fontSize in
            inlineFormula(latex, fontSize: fontSize, color: NSColor(theme.textColor), ground: MathGround.page(theme))
        },
        displayHeight: { latex, theme, fontScale in
            displayFormula(latex, fontSize: BlockLayout.Math.fontSize * fontScale, theme: theme)?.image.size.height ?? 0
        },
        // What leaves a `$$` block with nothing to draw: a parse error, a
        // formula that parses to nothing, or one the typesetter declines
        // (`MathInk.typesetsToSomething`). No bitmap, so the check costs a
        // fraction of the `displayHeight` call that follows for the same row.
        typesets: { latex in MathInk.typesetsToSomething(latex) },
        // A display formula inside a quote or alert body (v1.15): display
        // style, as a `$$` block draws, on the body's ground; nothing drawn →
        // nil (the body shows the LaTeX instead).
        displayImage: { latex, theme, fontSize, ground in
            guard let rendered = displayFormula(latex, fontSize: fontSize, theme: theme, ground: ground),
                  MathInk.drawsSomething(latex, image: rendered.image) else { return nil }
            return rendered.image
        },
        // A formula that is link text, in the link's colour (v1.16), or one
        // not on the page (a header band, an alert: v1.17).
        inlineImageInColor: { latex, theme, fontSize, color, ground in
            inlineFormula(latex, fontSize: fontSize, color: color, ground: ground)
        },
        displaySize: { latex, theme, fontScale in
            displayFormula(latex, fontSize: BlockLayout.Math.fontSize * fontScale, theme: theme)?.image.size ?? .zero
        }
    )

    /// One display formula (display style, centred) in the theme's text
    /// colour on `ground` (nil: the page, `MathGround`).
    static func displayFormula(_ latex: String, fontSize: CGFloat, theme: MarkdownTheme,
                               ground: NSColor? = nil) -> MathFormula.Rendered? {
        MathFormula.cachedDisplay(latex, fontSize: fontSize, textColor: NSColor(theme.textColor),
                                  background: ground ?? MathGround.page(theme)).map(MathFormula.rendered)
    }

    /// One inline formula, text style, in `color` on `ground`; nil when
    /// nothing is drawn (an empty or spacing-only `$…$`, an accent over
    /// nothing: the italic literal, like a formula that fails).
    private static func inlineFormula(_ latex: String, fontSize: CGFloat, color: NSColor,
                                      ground: NSColor) -> NSImage? {
        guard let rendered = MathFormula.render(latex, fontSize: fontSize, textColor: color, background: ground,
                                                labelMode: .text, textAlignment: .left),
              MathInk.drawsSomething(latex, image: rendered.image) else { return nil }
        return rendered.image
    }
}
