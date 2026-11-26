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
/// left untouched) with `MathColorRule` applied to the display tree between
/// typesetting and drawing — the colours an author wrote live on the tree
/// (`localTextColor`, `localBackgroundColor`), so that is the one place
/// where they can be judged against the page. The size, position and
/// drawing are MathImage's line for line (`MathEngineTests` compares the two
/// pixel for pixel), so a formula without colours draws exactly as before.
///
/// Main thread only, like the engine (`BlockHeightMeasurer.swift`'s thread rule).
enum MathFormula {
    struct Rendered {
        /// `ceil` of the formula's width and height; drawn on demand (vector).
        let image: NSImage
        let ascent: CGFloat
        let descent: CGFloat
    }

    /// `latex` typeset at `fontSize` in `textColor` for `background`, or nil
    /// when it does not parse or typeset. `labelMode` / `textAlignment` as
    /// `MathImage` takes them (display: `$$` and quote formulas; text: inline).
    static func render(_ latex: String, fontSize: CGFloat, textColor: NSColor, background: NSColor,
                       labelMode: MTMathUILabelMode = .display,
                       textAlignment: MTTextAlignment = .center) -> Rendered? {
        guard let (display, size) = typeset(latex, fontSize: fontSize, textColor: textColor, background: background,
                                            labelMode: labelMode, textAlignment: textAlignment) else { return nil }
        let image = NSImage(size: size, flipped: false) { _ in
            guard let context = NSGraphicsContext.current?.cgContext else { return false }
            context.saveGState()
            display.draw(context)
            context.restoreGState()
            return true
        }
        return Rendered(image: image, ascent: display.ascent, descent: display.descent)
    }

    /// The display `render` draws, coloured and placed in an image of `size`
    /// (MathImage.asImage → layoutImage, with its zero content insets).
    static func typeset(_ latex: String, fontSize: CGFloat, textColor: NSColor, background: NSColor,
                        labelMode: MTMathUILabelMode = .display,
                        textAlignment: MTTextAlignment = .center) -> (display: MTMathListDisplay, size: CGSize)? {
        var error: NSError?
        let style: MTLineStyle = labelMode == .display ? .display : .text
        guard let list = MTMathListBuilder.build(fromString: latex, error: &error), error == nil,
              let display = MTTypesetter.createLineForMathList(
                  list, font: MathFont.latinModernFont.mtfont(size: fontSize), style: style)
        else { return nil }

        applyColorRule(to: display, textColor: textColor, background: background)
        display.textColor = textColor

        let size = CGSize(width: ceil(display.width), height: ceil(display.ascent + display.descent))
        let x: CGFloat
        switch textAlignment {
        case .left: x = 0
        case .center: x = (size.width - display.width) / 2
        case .right: x = size.width - display.width
        }
        let height = max(display.ascent + display.descent, fontSize / 2)
        display.position = CGPoint(x: x, y: (size.height - height) / 2 + display.descent)
        return (display, size)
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

// MARK: - Math Engine Seam

extension MathRendering {
    /// The production math engine (vendored SwiftMath) behind the
    /// measurer's seam: every closure goes through `MathFormula.render`, so
    /// the colour rule holds on every path and the `$$` view draws the very
    /// image its row was measured from. Lives here rather than in
    /// `BlockHeightMeasurer.swift`, so that file stays free of the engine.
    ///
    /// `displayHeight` is the height of that image (`ceil` of ascent +
    /// descent at maxWidth 0): exactly what `MathBlockView` draws.
    static let swiftMath = MathRendering(
        inlineImage: { latex, theme, fontSize in
            inlineFormula(latex, fontSize: fontSize, color: NSColor(theme.textColor), theme: theme)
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
        // style, as a `$$` block draws; nothing drawn → nil (the body shows
        // the LaTeX instead).
        displayImage: { latex, theme, fontSize in
            guard let rendered = displayFormula(latex, fontSize: fontSize, theme: theme),
                  MathInk.drawsSomething(latex, image: rendered.image) else { return nil }
            return rendered.image
        },
        // A formula that is link text, in the link's colour (v1.16).
        inlineImageInColor: { latex, theme, fontSize, color in
            inlineFormula(latex, fontSize: fontSize, color: color, theme: theme)
        }
    )

    /// One display formula (display style, centred) in the theme's text
    /// colour on its background.
    static func displayFormula(_ latex: String, fontSize: CGFloat, theme: MarkdownTheme) -> MathFormula.Rendered? {
        MathFormula.render(latex, fontSize: fontSize, textColor: NSColor(theme.textColor),
                           background: NSColor(theme.backgroundColor))
    }

    /// One inline formula, text style, in `color` on the theme's background;
    /// nil when nothing is drawn (an empty or spacing-only `$…$`, an accent
    /// over nothing: the italic literal, like a formula that fails).
    private static func inlineFormula(_ latex: String, fontSize: CGFloat, color: NSColor,
                                      theme: MarkdownTheme) -> NSImage? {
        guard let rendered = MathFormula.render(latex, fontSize: fontSize, textColor: color,
                                                background: NSColor(theme.backgroundColor),
                                                labelMode: .text, textAlignment: .left),
              MathInk.drawsSomething(latex, image: rendered.image) else { return nil }
        return rendered.image
    }
}
