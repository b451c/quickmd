//
//  Created by Mike Griebling on 2022-12-31.
//  Translated from an Objective-C implementation by Kostub Deshmukh.
//
//  This software may be modified and distributed under the terms of the
//  MIT license. See the LICENSE file for details.
//

import Foundation
import QuartzCore
import CoreText
import SwiftUI

func isIos6Supported() -> Bool {
    if !MTDisplay.initialized {
#if os(iOS) || os(visionOS)
        let reqSysVer = "6.0"
        let currSysVer = UIDevice.current.systemVersion
        if currSysVer.compare(reqSysVer, options: .numeric) != .orderedAscending {
            MTDisplay.supported = true
        }
#else
        MTDisplay.supported = true
#endif
        MTDisplay.initialized = true
    }
    return MTDisplay.supported
}

// The Downshift protocol allows an MTDisplay to be shifted down by a given amount.
protocol DownShift {
    var shiftDown:CGFloat { set get }
}

// MARK: - MTDisplay

/// The base class for rendering a math equation.
public class MTDisplay:NSObject {
    
    // needed for isIos6Supported() func above
    static var initialized = false
    static var supported = false

    /// QuickMD (v1.17, print): every glyph is drawn as its outline — a
    /// filled path of the glyph in its font, at its place and in its colour —
    /// instead of as text. Set only around one draw, on the main thread
    /// (`MathFormula.drawUpright(_:in:asPaths:)`): a printed formula leaves
    /// no math-italic fragments in the PDF's text and embeds no math font.
    /// The text matrix is the identity there (`drawUpright`), and the
    /// outlines never read the context's text state back: a line's origin is
    /// passed in, every other site draws at a zero text position.
    static var drawsGlyphsAsPaths = false

    /// `count` glyphs of `font` at `positions` (every caller sets the text
    /// position to zero and places the glyphs by the CTM), in the context's
    /// fill colour — which the caller set to `color`, its text colour, when
    /// it has one: as text, or — while `drawsGlyphsAsPaths` — as outlines.
    static func drawGlyphs(_ font: CTFont, _ glyphs: UnsafePointer<CGGlyph>, _ positions: UnsafePointer<CGPoint>,
                           _ count: Int, color: MTColor?, in context: CGContext) {
        guard drawsGlyphsAsPaths else {
            CTFontDrawGlyphs(font, glyphs, positions, count, context)
            return
        }
        drawOutlines(font, glyphs, positions, count, at: .zero, color: color?.cgColor, in: context)
    }

    /// `line` with its origin at `origin`: as text (from the text position),
    /// or — while `drawsGlyphsAsPaths` — each run's glyphs as outlines in the
    /// run's colour (`kCTForegroundColorAttributeName`, else `color`, else
    /// the fill colour).
    static func drawLine(_ line: CTLine, at origin: CGPoint, color: MTColor?, in context: CGContext) {
        guard drawsGlyphsAsPaths else {
            context.textPosition = origin
            CTLineDraw(line, context)
            return
        }
        guard let runs = CTLineGetGlyphRuns(line) as? [CTRun] else { return }
        for run in runs {
            let count = CTRunGetGlyphCount(run)
            guard count > 0 else { continue }
            let attributes = CTRunGetAttributes(run) as NSDictionary
            guard let fontValue = attributes[kCTFontAttributeName as String] else { continue }
            let font = fontValue as! CTFont
            var glyphs = [CGGlyph](repeating: 0, count: count)
            var positions = [CGPoint](repeating: .zero, count: count)
            CTRunGetGlyphs(run, CFRange(location: 0, length: count), &glyphs)
            CTRunGetPositions(run, CFRange(location: 0, length: count), &positions)
            let runColor = attributes[kCTForegroundColorAttributeName as String].map { $0 as! CGColor }
            drawOutlines(font, glyphs, positions, count, at: origin, color: runColor ?? color?.cgColor, in: context)
        }
    }

    /// A glyph of a font at a size: one outline (`glyphOutlineCache`).
    struct GlyphOutlineKey: Hashable {
        let font: String
        let size: CGFloat
        let glyph: CGGlyph
    }

    /// QuickMD (v1.17, print): the outlines made so far in one print job
    /// (`PrintedFormula.job` sets it, and drops it when the job ends); nil
    /// outside one — every outline is made anew. A document's formulas
    /// share a few hundred glyphs.
    static var glyphOutlineCache: [GlyphOutlineKey: CGPath]?

    /// QuickMD (v1.17, print): the print job's glyph forms, for the one PDF
    /// context its pages are drawn into (`PrintedFormula.job`); nil outside a
    /// job. Glyphs drawn into any other context (a scratch page, a bitmap)
    /// are paths.
    static var glyphForms: GlyphForms?

    /// `glyph` of `font` as one outline: from `glyphOutlineCache` in a print
    /// job, made anew outside one.
    static func outline(of glyph: CGGlyph, in font: CTFont) -> CGPath? {
        guard glyphOutlineCache != nil else { return CTFontCreatePathForGlyph(font, glyph, nil) }
        let key = GlyphOutlineKey(font: CTFontCopyPostScriptName(font) as String, size: CTFontGetSize(font),
                                  glyph: glyph)
        if let made = glyphOutlineCache?[key] { return made }
        let made = CTFontCreatePathForGlyph(font, glyph, nil)
        glyphOutlineCache?[key] = made
        return made
    }

    /// The glyphs' outlines, each at `origin` + its position, in `color`
    /// (nil: the context's fill colour): placed as the glyph's form where the
    /// job has forms for `context` (`GlyphForms`), else filled as one path
    /// (one fill per run, not one per glyph). A glyph with no outline that
    /// still draws (`drawsWithoutOutline`: a colour emoji in `\text{}`) is
    /// drawn as its picture, where it is (`drawPictures`).
    private static func drawOutlines(_ font: CTFont, _ glyphs: UnsafePointer<CGGlyph>,
                                     _ positions: UnsafePointer<CGPoint>, _ count: Int, at origin: CGPoint,
                                     color: CGColor?, in context: CGContext) {
        if let forms = glyphForms, forms.context === context, let color {
            forms.draw(glyphs, positions, count, at: origin, of: font, color: color)
            return
        }
        let outlines = CGMutablePath()
        var asPictures: [Int] = []
        for index in 0..<count {
            let place = CGAffineTransform(translationX: origin.x + positions[index].x,
                                          y: origin.y + positions[index].y)
            if let outline = outline(of: glyphs[index], in: font), !outline.isEmpty {
                outlines.addPath(outline, transform: place)
            } else if drawsWithoutOutline(glyphs[index], of: font) {
                asPictures.append(index)
            }
        }
        context.saveGState()
        if let color { context.setFillColor(color) }
        context.addPath(outlines)
        context.fillPath()
        context.restoreGState()
        drawPictures(asPictures, of: glyphs, positions, at: origin, font: font, color: color, in: context)
    }

    /// Whether `glyph` draws something though it has no outline: a colour
    /// glyph (Apple Color Emoji's are pictures) or a bitmap-only font's —
    /// its box has room. A space has neither: nothing to draw.
    static func drawsWithoutOutline(_ glyph: CGGlyph, of font: CTFont) -> Bool {
        var glyph = glyph
        var box = CGRect.zero
        CTFontGetBoundingRectsForGlyphs(font, .default, &glyph, &box, 1)
        return !box.isEmpty
    }

    /// The glyphs at `indices` — each with no outline but something to draw
    /// (`drawsWithoutOutline`) — as pictures of themselves
    /// (`picture(of:in:color:)`), each at `origin` + its position. Not as
    /// text: Core Graphics writes a colour glyph drawn as text with its
    /// character, so the emoji would join the page's text (a formula's
    /// letters never do).
    static func drawPictures(_ indices: [Int], of glyphs: UnsafePointer<CGGlyph>,
                             _ positions: UnsafePointer<CGPoint>, at origin: CGPoint, font: CTFont, color: CGColor?,
                             in context: CGContext) {
        for index in indices {
            guard let picture = picture(of: glyphs[index], in: font, color: color) else { continue }
            context.draw(picture.image, in: picture.box.offsetBy(dx: origin.x + positions[index].x,
                                                                 dy: origin.y + positions[index].y))
        }
    }

    /// A glyph drawn as a picture: the image, and its box against the
    /// glyph's origin (points).
    struct GlyphPicture {
        let image: CGImage
        let box: CGRect
    }

    /// A glyph of a font at a size, in a colour (a bitmap-only font's glyph
    /// takes the fill colour; a colour emoji ignores it).
    struct GlyphPictureKey: Hashable {
        let glyph: GlyphOutlineKey
        let color: [CGFloat]
    }

    /// QuickMD (v1.17, print): the glyph pictures of one print job
    /// (`PrintedFormula.job`; nil outside one): the same image drawn again is
    /// one picture in the PDF.
    static var glyphPictureCache: [GlyphPictureKey: GlyphPicture]?

    /// `glyph` of `font` drawn as text in `color` into a bitmap of 4 pixels
    /// per point (288 dpi: print quality, twice a Retina window; one 14 pt
    /// emoji is about 11 KB of the PDF, at 8 pixels 31 KB); its box is the
    /// glyph's with a point of air.
    static func picture(of glyph: CGGlyph, in font: CTFont, color: CGColor?) -> GlyphPicture? {
        let key = GlyphPictureKey(glyph: GlyphOutlineKey(font: CTFontCopyPostScriptName(font) as String,
                                                         size: CTFontGetSize(font), glyph: glyph),
                                  color: color?.components ?? [])
        if let made = glyphPictureCache?[key] { return made }
        var drawn = glyph
        var box = CGRect.zero
        CTFontGetBoundingRectsForGlyphs(font, .default, &drawn, &box, 1)
        guard !box.isEmpty else { return nil }
        box = box.insetBy(dx: -1, dy: -1)
        let scale: CGFloat = 4
        let width = Int((box.width * scale).rounded(.up)), height = Int((box.height * scale).rounded(.up))
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let bitmap = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                     space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return nil }
        bitmap.scaleBy(x: scale, y: scale)
        bitmap.translateBy(x: -box.minX, y: -box.minY)
        if let color { bitmap.setFillColor(color) }
        CTFontDrawGlyphs(font, [glyph], [CGPoint.zero], 1, bitmap)
        guard let image = bitmap.makeImage() else { return nil }
        let picture = GlyphPicture(image: image, box: CGRect(x: box.minX, y: box.minY,
                                                             width: CGFloat(width) / scale,
                                                             height: CGFloat(height) / scale))
        glyphPictureCache?[key] = picture
        return picture
    }

    /// QuickMD (v1.17, print): each glyph a formula prints AGAIN — its
    /// outline in its colour — drawn once into a layer of the PDF context the
    /// pages are drawn into, and that layer placed wherever the glyph is
    /// printed. A PDF context writes a layer as one form XObject however
    /// often it is drawn (a drawn PDF page or a path is written out at every
    /// use; a pattern is anchored to the page, not to its use): a glyph used
    /// a thousand times is one form and a thousand placements. Written as
    /// paths, 2 000 inline formulas took 5.4 MB and half a second to write;
    /// as forms, a fifth of either.
    /// - A glyph's FIRST use is a path: a form costs more than its path
    ///   until it is used again (its dictionary, a transparency group — a
    ///   layer always is one, slower to draw — and the group's colour
    ///   profile, 1 KB once per document), so a glyph printed once, and a
    ///   document with one formula, stay as small as the formula's paths.
    /// - Every placement of a layer drawn before costs two unused entries of
    ///   the PDF's cross-reference table (40 bytes; Core Graphics numbers the
    ///   form again and drops it, measured): a formula printed again is
    ///   placed as ONE form of its own (`PrintedFormula.FormulaForms`), not
    ///   glyph by glyph.
    final class GlyphForms {
        /// The context the layers belong to (a layer drawn into another
        /// context is not its form there).
        let context: CGContext
        private var forms: [Key: Form] = [:]

        init(context: CGContext) {
            self.context = context
        }

        /// A run's font and colour, as far as a form is concerned.
        private struct Style: Hashable {
            let font: String
            let size: CGFloat
            let space: String
            let components: [CGFloat]
        }

        private struct Key: Hashable {
            let style: Int
            let glyph: CGGlyph
        }

        /// The styles seen so far, each numbered once (a run asks once, not
        /// per glyph).
        private var styles: [Style: Int] = [:]

        /// The glyph's layer and where its origin lies against the glyph's
        /// own (its outline's box, a point of air around it); no layer when
        /// Core Graphics made none (the glyph is then not drawn again).
        private struct Form {
            let layer: CGLayer?
            let offset: CGPoint
        }

        /// The glyphs drawn once so far, as paths: the next use makes the form.
        private var usedOnce: Set<Key> = []

        /// `count` glyphs of `font` in `color`, each with its origin at
        /// `origin` + its position (the context's user space).
        func draw(_ glyphs: UnsafePointer<CGGlyph>, _ positions: UnsafePointer<CGPoint>, _ count: Int,
                  at origin: CGPoint, of font: CTFont, color: CGColor) {
            let style = Style(font: CTFontCopyPostScriptName(font) as String, size: CTFontGetSize(font),
                              space: (color.colorSpace?.name as String?) ?? "", components: color.components ?? [])
            let number: Int
            if let seen = styles[style] {
                number = seen
            } else {
                number = styles.count
                styles[style] = number
            }
            let firstUses = CGMutablePath()
            var asPictures: [Int] = []
            for index in 0..<count {
                let key = Key(style: number, glyph: glyphs[index])
                let form: Form
                if let made = forms[key] {
                    form = made
                } else if let outline = MTDisplay.outline(of: glyphs[index], in: font), !outline.isEmpty {
                    guard !usedOnce.insert(key).inserted else {
                        firstUses.addPath(outline, transform: CGAffineTransform(
                            translationX: origin.x + positions[index].x, y: origin.y + positions[index].y))
                        continue
                    }
                    form = make(outline, color: color)
                    forms[key] = form
                } else {
                    // No outline: never a form (a colour glyph is its picture).
                    if MTDisplay.drawsWithoutOutline(glyphs[index], of: font) { asPictures.append(index) }
                    continue
                }
                guard let layer = form.layer else { continue }
                context.draw(layer, at: CGPoint(x: origin.x + positions[index].x + form.offset.x,
                                                y: origin.y + positions[index].y + form.offset.y))
            }
            if !firstUses.isEmpty {
                context.saveGState()
                context.setFillColor(color)
                context.addPath(firstUses)
                context.fillPath()
                context.restoreGState()
            }
            MTDisplay.drawPictures(asPictures, of: glyphs, positions, at: origin, font: font, color: color, in: context)
        }

        private func make(_ outline: CGPath, color: CGColor) -> Form {
            // A point of air: the form's box never touches the outline.
            let box = outline.boundingBoxOfPath.insetBy(dx: -1, dy: -1)
            guard let layer = CGLayer(context, size: box.size, auxiliaryInfo: nil),
                  let drawing = layer.context else { return Form(layer: nil, offset: .zero) }
            // The PDF context gives the form the box of what is drawn in it,
            // and a reader clips the form there: at the outline's own box, the
            // pixels where a glyph touches it (the top of an "o") came out
            // lighter than the path's. Two marks of no area at the corners of
            // the air keep it in the form's box, so the form is the path's
            // picture — painted with nothing (`cornerMarks`). Never a clear
            // fill of the box: PDFKit reads a filled rectangle as a rule
            // between words and broke the page's text around a formula
            // ("finally the record. … for").
            drawing.translateBy(x: -box.minX, y: -box.minY)
            drawing.saveGState()
            drawing.setFillColor(color.copy(alpha: 0) ?? color)
            drawing.addPath(Self.cornerMarks(of: box))
            drawing.fillPath()
            drawing.restoreGState()
            drawing.setFillColor(color)
            drawing.addPath(outline)
            drawing.fillPath()
            return Form(layer: layer, offset: box.origin)
        }

        /// Two marks of no area at the lower-left and upper-right corners of
        /// `box`: filled, they give a form drawn in a PDF context that box
        /// (Core Graphics boxes a form to what is drawn in it). Fill them at
        /// alpha 0, never in ink: the PDF rules let a reader paint a filled
        /// path of no area as one device pixel (Ghostscript does).
        static func cornerMarks(of box: CGRect) -> CGPath {
            let marks = CGMutablePath()
            for corner in [CGPoint(x: box.minX, y: box.minY), CGPoint(x: box.maxX, y: box.maxY)] {
                marks.move(to: corner)
                marks.addLine(to: corner)
            }
            return marks
        }
    }
    
    /// Draws itself in the given graphics context.
    public func draw(_ context:CGContext) {
        if self.localBackgroundColor != nil {
            context.saveGState()
            context.setBlendMode(.normal)
            context.setFillColor(self.localBackgroundColor!.cgColor)
            context.fill(self.displayBounds())
            context.restoreGState()
        }
    }
    
    /// Gets the bounding rectangle for the MTDisplay
    func displayBounds() -> CGRect {
        CGRectMake(self.position.x, self.position.y - self.descent, self.width, self.ascent + self.descent)
    }
    
    /// For debugging. Shows the object in quick look in Xcode.
#if os(iOS) || os(visionOS)
    func debugQuickLookObject() -> Any {
        let size = CGSizeMake(self.width, self.ascent + self.descent);
        UIGraphicsBeginImageContext(size);
        
        // get a reference to that context we created
        let context = UIGraphicsGetCurrentContext()!
        // translate/flip the graphics context (for transforming from CG* coords to UI* coords
        context.translateBy(x: 0, y: size.height);
        context.scaleBy(x: 1.0, y: -1.0);
        // move the position to (0,0)
        context.translateBy(x: -self.position.x, y: -self.position.y);
        
        // Move the line up by self.descent
        context.translateBy(x: 0, y: self.descent);
        // Draw self on context
        self.draw(context)
        
        // generate a new UIImage from the graphics context we drew onto
        let img = UIGraphicsGetImageFromCurrentImageContext()
        return img as Any
    }
#endif
    
    /// The distance from the axis to the top of the display
    public var ascent:CGFloat = 0
    /// The distance from the axis to the bottom of the display
    public var descent:CGFloat = 0
    /// The width of the display
    public var width:CGFloat = 0
    /// Position of the display with respect to the parent view or display.
    var position = CGPoint.zero
    /// The range of characters supported by this item
    public var range:NSRange=NSMakeRange(0, 0)
    /// Whether the display has a subscript/superscript following it.
    public var hasScript:Bool = false
    /// The text color for this display
    var textColor: MTColor?
    /// The local color, if the color was mutated local with the color command
    var localTextColor: MTColor?
    /// The background color for this display
    var localBackgroundColor: MTColor?
    
}

#if DEBUG
extension MTDisplay.GlyphForms {
    /// How many forms were made (tests: once per glyph and colour used
    /// twice or more).
    var count: Int { forms.count }
}
#endif

/// Special class to be inherited from that implements the DownShift protocol
class MTDisplayDS : MTDisplay, DownShift {
    
    var shiftDown: CGFloat = 0
    
}

// MARK: - MTCTLineDisplay

/// A rendering of a single CTLine as an MTDisplay
public class MTCTLineDisplay : MTDisplay {
    
    /// The CTLine being displayed
    public var line:CTLine!
    /// The attributed string used to generate the CTLineRef. Note setting this does not reset the dimensions of
    /// the display. So set only when
    var attributedString:NSAttributedString? {
        didSet {
            line = CTLineCreateWithAttributedString(attributedString!)
        }
    }
    
    /// An array of MTMathAtoms that this CTLine displays. Used for indexing back into the MTMathList
    public fileprivate(set) var atoms = [MTMathAtom]()
    
    init(withString attrString:NSAttributedString?, position:CGPoint, range:NSRange, font:MTFont?, atoms:[MTMathAtom]) {
        super.init()
        self.position = position
        self.attributedString = attrString
        self.line = CTLineCreateWithAttributedString(attrString!)
        self.range = range
        self.atoms = atoms
        // We can't use typographic bounds here as the ascent and descent returned are for the font and not for the line.
        // CRITICAL FIX for accented character clipping:
        // Use the MAXIMUM of typographic width and visual width to account for glyph overhang.
        // - Typographic width = advance width (how far the cursor moves)
        // - Visual width = actual glyph extent (CGRectGetMaxX of glyph path bounds)
        // Some glyphs (especially italic/oblique accented characters) extend beyond their advance width.
        // Using max() ensures we account for overhang while maintaining proper spacing for normal glyphs.
        let typographicWidth = CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil))
        if isIos6Supported() {
            let bounds = CTLineGetBoundsWithOptions(line, .useGlyphPathBounds)
            self.ascent = max(0, CGRectGetMaxY(bounds) - 0);
            self.descent = max(0, 0 - CGRectGetMinY(bounds));
            // Use the maximum of visual and typographic width to handle both:
            // 1. Overhanging glyphs (visual > typographic) - prevents clipping
            // 2. Normal glyphs (typographic >= visual) - maintains correct spacing
            let visualWidth = CGRectGetMaxX(bounds)
            self.width = max(typographicWidth, visualWidth);
        } else {
            // Our own implementation of the ios6 function to get glyph path bounds.
            self.computeDimensions(font, typographicWidth: typographicWidth)
        }
    }
    
    override var textColor: MTColor? {
        set {
            super.textColor = newValue
            let attrStr = attributedString!.mutableCopy() as! NSMutableAttributedString
            let foregroundColor = NSAttributedString.Key(kCTForegroundColorAttributeName as String)
            attrStr.addAttribute(foregroundColor, value:self.textColor!.cgColor, range:NSMakeRange(0, attrStr.length))
            self.attributedString = attrStr
        }
        get { super.textColor }
    }

    func computeDimensions(_ font:MTFont?, typographicWidth: CGFloat) {
        let runs = CTLineGetGlyphRuns(line) as NSArray
        var maxVisualWidth: CGFloat = 0
        var currentX: CGFloat = 0

        for obj in runs {
            let run = obj as! CTRun?
            let numGlyphs = CTRunGetGlyphCount(run!)
            var glyphs = [CGGlyph]()
            glyphs.reserveCapacity(numGlyphs)
            CTRunGetGlyphs(run!, CFRangeMake(0, numGlyphs), &glyphs);
            let bounds = CTFontGetBoundingRectsForGlyphs(font!.ctFont, .horizontal, glyphs, nil, numGlyphs);
            let ascent = max(0, CGRectGetMaxY(bounds) - 0);
            // Descent is how much the line goes below the origin. However if the line is all above the origin, then descent can't be negative.
            let descent = max(0, 0 - CGRectGetMinY(bounds));
            if (ascent > self.ascent) {
                self.ascent = ascent;
            }
            if (descent > self.descent) {
                self.descent = descent;
            }

            // Calculate visual width using glyph extent
            // Get the rightmost edge of this run's glyphs
            let runVisualWidth = CGRectGetMaxX(bounds)
            let runRightEdge = currentX + runVisualWidth

            // Get advances to know where next run starts
            var advances = [CGSize](repeating: CGSize.zero, count: numGlyphs)
            CTRunGetAdvances(run!, CFRangeMake(0, numGlyphs), &advances)
            for advance in advances {
                currentX += advance.width
            }

            if (runRightEdge > maxVisualWidth) {
                maxVisualWidth = runRightEdge
            }
        }

        // Use maximum of typographic and visual width
        self.width = max(typographicWidth, maxVisualWidth)
    }
    
    override public func draw(_ context: CGContext) {
        super.draw(context)
        context.saveGState()
        
        MTDisplay.drawLine(line, at: self.position, color: textColor, in: context)
        
        context.restoreGState()
    }
    
}

// MARK: - MTMathListDisplay

/// An MTLine is a rendered form of MTMathList in one line.
/// It can render itself using the draw method.
public class MTMathListDisplay : MTDisplay {

    /**
          The type of position for a line, i.e. subscript/superscript or regular.
     */
    public enum LinePosition : Int {
        /// Regular
        case regular
        /// Positioned at a subscript
        case ssubscript
        /// Positioned at a superscript
        case superscript
    }
    
    /// Where the line is positioned
    public var type:LinePosition = .regular
    /// An array of MTDisplays which are positioned relative to the position of the
    /// the current display.
    public fileprivate(set) var subDisplays = [MTDisplay]()
    /// If a subscript or superscript this denotes the location in the parent MTList. For a
    /// regular list this is NSNotFound
    public var index: Int = 0
    
    init(withDisplays displays:[MTDisplay], range:NSRange) {
        super.init()
        self.subDisplays = displays
        self.position = CGPoint.zero
        self.type = .regular 
        self.index = NSNotFound
        self.range = range
        self.recomputeDimensions()
    }
  
    override var textColor: MTColor? {
        set {
            super.textColor = newValue
            for displayAtom in self.subDisplays {
                if displayAtom.localTextColor == nil {
                    displayAtom.textColor = newValue
                } else {
                    displayAtom.textColor = displayAtom.localTextColor
                }
            }
        }
        get { super.textColor }
    }

    override public func draw(_ context: CGContext) {
        super.draw(context)
        context.saveGState()
        
        // Make the current position the origin as all the positions of the sub atoms are relative to the origin.
        context.translateBy(x: self.position.x, y: self.position.y)
        context.textPosition = CGPoint.zero
      
        // draw each atom separately
        for displayAtom in self.subDisplays {
            displayAtom.draw(context)
        }
        
        context.restoreGState()
    }

    func recomputeDimensions() {
        var max_ascent:CGFloat = 0
        var max_descent:CGFloat = 0
        var max_width:CGFloat = 0
        for atom in self.subDisplays {
            let ascent = max(0, atom.position.y + atom.ascent);
            if (ascent > max_ascent) {
                max_ascent = ascent;
            }

            let descent = max(0, 0 - (atom.position.y - atom.descent));
            if (descent > max_descent) {
                max_descent = descent;
            }
            let width = atom.width + atom.position.x;
            if (width > max_width) {
                max_width = width;
            }
        }
        self.ascent = max_ascent;
        self.descent = max_descent;
        self.width = max_width;
    }
    
}

// MARK: - MTFractionDisplay

/// Rendering of an MTFraction as an MTDisplay
public class MTFractionDisplay : MTDisplay {
    
    /** A display representing the numerator of the fraction. Its position is relative
     to the parent and is not treated as a sub-display.
     */
    public fileprivate(set) var numerator:MTMathListDisplay?
    /** A display representing the denominator of the fraction. Its position is relative
     to the parent is not treated as a sub-display.
     */
    public fileprivate(set) var denominator:MTMathListDisplay?
    
    var numeratorUp:CGFloat=0 { didSet { self.updateNumeratorPosition() } }
    var denominatorDown:CGFloat=0 { didSet { self.updateDenominatorPosition() } }
    var linePosition:CGFloat=0
    var lineThickness:CGFloat=0
    
    init(withNumerator numerator:MTMathListDisplay?, denominator:MTMathListDisplay?, position:CGPoint, range:NSRange) {
        super.init()
        self.numerator = numerator;
        self.denominator = denominator;
        self.position = position;

        // CRITICAL FIX: Handle invalid ranges gracefully
        // When table cells are typeset independently with maxWidth, atoms may have
        // ranges that are invalid in the cell's context (e.g., (0,0) or other issues)
        // Instead of crashing with assertion, normalize the range
        if range.length == 0 {
            // Create a dummy range with length 1 at the given location
            self.range = NSMakeRange(range.location, 1)
        } else {
            self.range = range;
            // Still assert for debugging if range length is something unexpected
            assert(self.range.length == 1, "Fraction range length not 1 - range (\(range.location), \(range.length)")
        }
    }

    override public var ascent:CGFloat {
        set { super.ascent = newValue }
        get { (numerator?.ascent ?? 0) + self.numeratorUp }
    }

    override public var descent:CGFloat {
        set { super.descent = newValue }
        get { (denominator?.descent ?? 0) + self.denominatorDown }
    }

    override public var width:CGFloat {
        set { super.width = newValue }
        get { max(numerator?.width ?? 0, denominator?.width ?? 0) }
    }

    func updateDenominatorPosition() {
        guard denominator != nil else { return }
        denominator!.position = CGPointMake(self.position.x + (self.width - denominator!.width)/2, self.position.y - self.denominatorDown)
    }

    func updateNumeratorPosition() {
        guard numerator != nil else { return }
        numerator!.position = CGPointMake(self.position.x + (self.width - numerator!.width)/2, self.position.y + self.numeratorUp)
    }

    override var position: CGPoint {
        set {
            super.position = newValue
            self.updateDenominatorPosition()
            self.updateNumeratorPosition()
        }
        get { super.position }
    }
    
    override var textColor: MTColor? {
        set {
            super.textColor = newValue
            numerator?.textColor = newValue
            denominator?.textColor = newValue
        }
        get { super.textColor }
    }

    override public func draw(_ context:CGContext) {
        super.draw(context)
        numerator?.draw(context)
        denominator?.draw(context)

        context.saveGState()
        
        self.textColor?.setStroke()
        
        // draw the horizontal line
        // Note: line thickness of 0 draws the thinnest possible line - we want no line so check for 0s
        if self.lineThickness > 0 {
            let path = MTBezierPath()
            path.move(to: CGPointMake(self.position.x, self.position.y + self.linePosition))
            path.addLine(to: CGPointMake(self.position.x + self.width, self.position.y + self.linePosition))
            path.lineWidth = self.lineThickness
            path.stroke()
        }
        
        context.restoreGState()
    }
    
}

// MARK: - MTRadicalDisplay

/// Rendering of an MTRadical as an MTDisplay
class MTRadicalDisplay : MTDisplay {
    
    /** A display representing the radicand of the radical. Its position is relative
     to the parent is not treated as a sub-display.
     */
    public fileprivate(set) var radicand:MTMathListDisplay?
    /** A display representing the degree of the radical. Its position is relative
     to the parent is not treated as a sub-display.
     */
    public fileprivate(set) var degree:MTMathListDisplay?
    
    override var position: CGPoint {
        set {
            super.position = newValue
            self.updateRadicandPosition()
            self.updateDegreePosition()
        }
        get { super.position }
    }

    override var textColor: MTColor? {
        set {
            super.textColor = newValue
            self.radicand?.textColor = newValue
            self.degree?.textColor = newValue
        }
        get { super.textColor }
    }

    private var _radicalGlyph:MTDisplay?
    private var _radicalShift:CGFloat=0
    // Offset of the degree relative to the radical's origin. Cached so the degree can be
    // repositioned whenever the radical itself is moved (e.g. by inter-element spacing or
    // line-wrap adjustments). `raise` depends only on ascent/descent, which are fixed before
    // the degree is set, so caching it is safe.
    private var _degreeKernBefore:CGFloat=0
    private var _degreeRaise:CGFloat=0
    
    var topKern:CGFloat=0
    var lineThickness:CGFloat=0
    
    init(withRadicand radicand:MTMathListDisplay?, glyph:MTDisplay, position:CGPoint, range:NSRange) {
        super.init()
        self.radicand = radicand
        _radicalGlyph = glyph
        _radicalShift = 0

        self.position = position
        self.range = range
    }

    func setDegree(_ degree:MTMathListDisplay?, fontMetrics:MTFontMathTable?) {
        // sets up the degree of the radical
        var kernBefore = fontMetrics!.radicalKernBeforeDegree;
        let kernAfter = fontMetrics!.radicalKernAfterDegree;
        let raise = fontMetrics!.radicalDegreeBottomRaisePercent * (self.ascent - self.descent);

        // The layout is:
        // kernBefore, raise, degree, kernAfter, radical
        self.degree = degree;

        // the radical is now shifted by kernBefore + degree.width + kernAfter
        _radicalShift = kernBefore + degree!.width + kernAfter;
        if _radicalShift < 0 {
            // we can't have the radical shift backwards, so instead we increase the kernBefore such
            // that _radicalShift will be 0.
            kernBefore -= _radicalShift;
            _radicalShift = 0;
        }
        
        // Cache the degree's offset relative to the radical origin so it tracks the radical
        // if the radical is later repositioned, then place it.
        _degreeKernBefore = kernBefore;
        _degreeRaise = raise;
        self.updateDegreePosition()
        // Update the width by the _radicalShift
        self.width = _radicalShift + _radicalGlyph!.width + self.radicand!.width;
        // update the position of the radicand
        self.updateRadicandPosition()
    }

    func updateDegreePosition() {
        guard let degree = self.degree else { return }
        // Note: position of degree is relative to parent.
        degree.position = CGPointMake(self.position.x + _degreeKernBefore, self.position.y + _degreeRaise);
    }

    func updateRadicandPosition() {
        // The position of the radicand includes the position of the MTRadicalDisplay
        // This is to make the positioning of the radical consistent with fractions and
        // have the cursor position finding algorithm work correctly.
        // move the radicand by the width of the radical sign
        self.radicand!.position = CGPointMake(self.position.x + _radicalShift + _radicalGlyph!.width, self.position.y);
    }

    override public func draw(_ context: CGContext) {
        super.draw(context)
        
        // draw the radicand & degree at its position
        self.radicand?.draw(context)
        self.degree?.draw(context)

        context.saveGState();
        self.textColor?.setStroke()
        self.textColor?.setFill()

        // Make the current position the origin as all the positions of the sub atoms are relative to the origin.
        context.translateBy(x: self.position.x + _radicalShift, y: self.position.y);
        context.textPosition = CGPoint.zero

        // Draw the glyph.
        _radicalGlyph?.draw(context)

        // Draw the VBOX
        // for the kern of, we don't need to draw anything.
        let heightFromTop = topKern;

        // draw the horizontal line with the given thickness
        let path = MTBezierPath()
        let lineStart = CGPointMake(_radicalGlyph!.width, self.ascent - heightFromTop - self.lineThickness / 2); // subtract half the line thickness to center the line
        let lineEnd = CGPointMake(lineStart.x + self.radicand!.width, lineStart.y);
        path.move(to: lineStart)
        path.addLine(to: lineEnd)
        path.lineWidth = lineThickness
        path.lineCapStyle = .round
        path.stroke()

        context.restoreGState();
    }
}

// MARK: - MTGlyphDisplay

/// Rendering a glyph as a display
class MTGlyphDisplay : MTDisplayDS {

    var glyph:CGGlyph!
    var font:MTFont?
    /// Horizontal scale factor for stretching glyphs (1.0 = no scaling)
    var scaleX: CGFloat = 1.0

    init(withGlpyh glyph:CGGlyph, range:NSRange, font:MTFont?) {
        super.init()
        self.font = font
        self.glyph = glyph

        self.position = CGPoint.zero
        self.range = range
    }

    override public func draw(_ context: CGContext) {
        super.draw(context)
        context.saveGState()

        self.textColor?.setFill()

        // Make the current position the origin as all the positions of the sub atoms are relative to the origin.

        context.translateBy(x: self.position.x, y: self.position.y - self.shiftDown);

        // Apply horizontal scaling if needed (for stretchy arrows)
        if scaleX != 1.0 {
            context.scaleBy(x: scaleX, y: 1.0)
        }

        context.textPosition = CGPoint.zero

        var pos = CGPoint.zero
        MTDisplay.drawGlyphs(font!.ctFont, &glyph, &pos, 1, color: textColor, in: context)

        context.restoreGState();
    }

    override var ascent:CGFloat {
        set { super.ascent = newValue }
        get { super.ascent - self.shiftDown }
    }

    override var descent:CGFloat {
        set { super.descent = newValue }
        get { super.descent + self.shiftDown }
    }
}

// MARK: - MTMadeGlyphDisplay

/// QuickMD (v1.17): a letter its style has no form of (`MTMadeLetter`: ł, ą,
/// ø, ß in `\textbf`, `\textit`, `\bm`, or as a math letter; a dotless ı / ȷ
/// under a mark in bold where the style's own i has no separate dot), drawn
/// from the formula font's own glyph MADE to the style — or, for a styled i or
/// j under a character's mark, that letter's own glyph without its dot
/// (`withoutDot`, `Shape.withoutDot`). Made to the style: bold by a stroke around the outline as wide as the font's bold stem
/// is wider than its regular one, the advance widened by as much and the
/// outline moved by half of it (both side bearings kept) and squeezed by as
/// much in height, so the letter keeps the baseline and the height of the
/// font's letters as a real bold one does (Latin Modern's bold l stands
/// 0…0.694 em like its regular l; a stroke alone would stand 0.021 em below the
/// baseline and above the ascender); italic by a shear about the baseline at
/// the slant of the font's own italic letters; bold italic both
/// (`MTMadeStyle`). One path, filled and stroked: the window and paper draw the
/// same outline (vector on paper, no bitmap).
/// - The stroke's corners are mitred up to `miterLimit` (2: every corner of
///   60° or more stays sharp, as the font's real bold letters are) and bevelled
///   where sharper. At the limit of 4 the acute ends of ł's bar and ø's slash
///   drew tips up to 0.04 em long that no real bold has; bevelled or round
///   everywhere, the square corners of Fira's stems and Termes' serifs went soft.
/// - The box is what is drawn (`inkBox`: the bounding box of the outline and of
///   its stroke with those corners, which `MathFormula.inkBounds` reads): padded
///   by half the stroke, the mitred corners reached past it and past the image
///   the formula is placed in, where they were cut off.
/// - The width follows the rule of the engine's text runs (`MTCTLineDisplay`):
///   the advance, or the ink's right edge where a sheared top reaches past it,
///   as the font's real italic letters are measured (an italic ł's top
///   stood 1.1 pt past its width at 20 pt in Latin Modern and its superscript, or the
///   next letter, ran into it). A sheared letter also keeps the air the font's
///   real italic l keeps after its ink (`MTMadeStyle.italicAir`): a script, or
///   the next letter, is placed at the width as after the real l (the engine
///   adds no italic correction to a letter), so `ł^{2}` and `\textit{łk}` stand
///   as far apart as `l^{2}` and `\textit{lk}` (1.40 pt against 3.00 at
///   40 pt in Latin Modern without it).
/// - Built once per font, size, glyph and style (`Shape`): a word repeats its
///   letters and a document its words; the outline, its stroke and its box are
///   the same every time.
final class MTMadeGlyphDisplay: MTDisplay {
    /// The glyph's outline made to the style, origin on the baseline at the start of the advance.
    let outline: CGPath
    /// The stroke's width in points (0: not bold).
    let stroke: CGFloat
    /// The letter it draws, as typed.
    let letter: String
    /// Where the made glyph draws, relative to `position`: the outline and its stroke.
    let inkBox: CGRect
    /// `letter` is a styled i or j drawn as its own glyph without the dot (`Shape.withoutDot`).
    let withoutDot: Bool

    /// The stroke's corners (see the type's comment).
    static let lineJoin = CGLineJoin.miter
    static let miterLimit: CGFloat = 2

    /// nil when the font has no glyph for `letter` (one character: one UTF-16 unit or a pair),
    /// or, `withoutDot`, when the letter's dot cannot be cut off (`Shape.withoutDot`).
    init?(letter: String, style: MTFontStyle, font: MTFont, range: NSRange, withoutDot: Bool = false) {
        guard let ctFont = font.ctFont,
              let shape = withoutDot ? Shape.withoutDot(letter, in: ctFont) : Shape.of(letter, style: style, in: ctFont)
        else { return nil }
        self.outline = shape.outline
        self.stroke = shape.stroke
        self.inkBox = shape.inkBox
        self.letter = letter
        self.withoutDot = withoutDot
        super.init()
        self.width = max(shape.advance + shape.stroke, shape.inkBox.maxX + shape.air)
        self.ascent = max(0, shape.inkBox.maxY)
        self.descent = max(0, -shape.inkBox.minY)
        self.range = range
    }

    override public func draw(_ context: CGContext) {
        super.draw(context)
        context.saveGState()
        let color = (textColor ?? MTColor.black).cgColor
        context.setFillColor(color)
        context.setStrokeColor(color)
        context.translateBy(x: position.x, y: position.y)
        context.addPath(outline)
        if stroke > 0 {
            context.setLineWidth(stroke)
            context.setLineJoin(Self.lineJoin)
            context.setMiterLimit(Self.miterLimit)
            context.drawPath(using: .fillStroke)
        } else {
            context.fillPath()
        }
        context.restoreGState()
    }

    /// A made glyph's outline, stroke, box and advance, built once per font,
    /// size, glyph and style.
    struct Shape {
        let outline: CGPath
        let stroke: CGFloat
        let inkBox: CGRect
        let advance: CGFloat
        /// Points kept after the ink (sheared letters: the real italic l's air; upright: 0).
        let air: CGFloat

        private struct Key: Hashable {
            let font: String
            let size: CGFloat
            let glyph: CGGlyph
            let style: Int
        }
        private static var built: [Key: Shape] = [:]
        private static let lock = NSLock()
        /// Kept shapes; past it the store starts again (a zoom ladder makes a size per step).
        private static let capacity = 2_000

        /// A styled i or j without its dot, per formula font, size and letter; nil kept too
        /// (a cut that cannot be made is not tried again).
        private struct CutKey: Hashable {
            let font: String
            let size: CGFloat
            let letter: String
        }
        private static var cut: [CutKey: Shape?] = [:]

        /// The styled i or j `letter` (𝐢, 𝒊, 𝗂, 𝚒, 𝕚, 𝔦 and the j's) without its dot: the glyph's
        /// outline without the sub-paths lying wholly above the x-height — the dot is a closed
        /// sub-path of its own (two for the double-struck ring) above the stem in all twelve
        /// fonts and every style they have (208 glyphs, gaps 3.4–14.7 per 100 pt).
        /// The letter stays the style's own design, where the font's plain ı drew sans serif,
        /// typewriter, double-struck and fraktur as one serif letter and a stroked ı stood
        /// for the real bold one. Drawn by the font that draws the dotted letter: the formula's,
        /// else the system's fallback for it (an alphabet the font lacks, Fira's sans serif).
        /// Box and width as the font's letters: the advance, or the ink's right edge where it
        /// reaches past it; no stroke, no shear (the glyph is already the style's).
        /// nil — the caller keeps its other dotless form — when the cut is not clean: no glyph,
        /// no sub-path above the x-height, nothing left below it, or a kept part reaching the
        /// lowest removed one (a dot joined to its stem).
        static func withoutDot(_ letter: String, in font: CTFont) -> Shape? {
            let key = CutKey(font: CTFontCopyPostScriptName(font) as String, size: CTFontGetSize(font), letter: letter)
            lock.lock()
            if let known = cut[key] { lock.unlock(); return known }
            lock.unlock()
            let shape = cutDot(of: letter, in: font)
            lock.lock()
            if cut.count >= capacity { cut.removeAll(keepingCapacity: true) }
            cut[key] = shape
            lock.unlock()
            return shape
        }

        private static func cutDot(of letter: String, in font: CTFont) -> Shape? {
            let utf16 = Array(letter.utf16)
            guard (1...2).contains(utf16.count) else { return nil }
            var glyphs = [CGGlyph](repeating: 0, count: utf16.count)
            var drawing = font
            if !CTFontGetGlyphsForCharacters(font, utf16, &glyphs, utf16.count) || glyphs[0] == 0 {
                drawing = CTFontCreateForString(font, letter as CFString, CFRange(location: 0, length: utf16.count))
                guard CTFontGetGlyphsForCharacters(drawing, utf16, &glyphs, utf16.count), glyphs[0] != 0 else { return nil }
            }
            guard let path = CTFontCreatePathForGlyph(drawing, glyphs[0], nil) else { return nil }
            let xHeight = CTFontGetXHeight(drawing)
            var kept: [CGPath] = [], removed: [CGPath] = []
            for part in subpaths(of: path) {
                if part.boundingBoxOfPath.minY > xHeight { removed.append(part) } else { kept.append(part) }
            }
            guard !kept.isEmpty, !removed.isEmpty else { return nil }
            let keptTop = kept.map(\.boundingBoxOfPath.maxY).max()!
            let removedBottom = removed.map(\.boundingBoxOfPath.minY).min()!
            guard keptTop < removedBottom else { return nil }
            let outline = CGMutablePath()
            for part in kept { outline.addPath(part) }
            var advance = CGSize.zero
            CTFontGetAdvancesForGlyphs(drawing, .horizontal, glyphs, &advance, 1)
            return Shape(outline: outline.copy()!, stroke: 0, inkBox: outline.boundingBoxOfPath,
                         advance: advance.width, air: 0)
        }

        /// `path` cut at every move: its closed contours, in order.
        private static func subpaths(of path: CGPath) -> [CGPath] {
            var parts: [CGMutablePath] = []
            path.applyWithBlock { element in
                let points = element.pointee.points
                switch element.pointee.type {
                case .moveToPoint:
                    let part = CGMutablePath()
                    part.move(to: points[0])
                    parts.append(part)
                case .addLineToPoint: parts.last?.addLine(to: points[0])
                case .addQuadCurveToPoint: parts.last?.addQuadCurve(to: points[1], control: points[0])
                case .addCurveToPoint: parts.last?.addCurve(to: points[2], control1: points[0], control2: points[1])
                case .closeSubpath: parts.last?.closeSubpath()
                @unknown default: break
                }
            }
            return parts
        }

        static func of(_ letter: String, style: MTFontStyle, in font: CTFont) -> Shape? {
            let utf16 = Array(letter.utf16)
            guard (1...2).contains(utf16.count) else { return nil }
            var glyphs = [CGGlyph](repeating: 0, count: utf16.count)
            guard CTFontGetGlyphsForCharacters(font, utf16, &glyphs, utf16.count), glyphs[0] != 0 else { return nil }
            let key = Key(font: CTFontCopyPostScriptName(font) as String, size: CTFontGetSize(font),
                          glyph: glyphs[0], style: style.rawValue)
            lock.lock()
            if let known = built[key] { lock.unlock(); return known }
            lock.unlock()
            guard let shape = build(glyphs[0], style: style, in: font) else { return nil }
            lock.lock()
            if built.count >= capacity { built.removeAll(keepingCapacity: true) }
            built[key] = shape
            lock.unlock()
            return shape
        }

        private static func build(_ glyph: CGGlyph, style: MTFontStyle, in font: CTFont) -> Shape? {
            guard let path = CTFontCreatePathForGlyph(font, glyph, nil) else { return nil }
            let made = MTMadeStyle.of(font)
            let size = CTFontGetSize(font)
            let bold = style == .bold || style == .boldItalic
            let slant: CGFloat, air: CGFloat
            switch style {
            case .italic, .defaultStyle: (slant, air) = (made.italicSlant, made.italicAir)
            case .boldItalic: (slant, air) = (made.boldItalicSlant, made.boldItalicAir)
            default: (slant, air) = (0, 0)
            }
            let height = path.boundingBoxOfPath.maxY
            let stroke = bold && height > made.stroke * size ? made.stroke * size : 0
            // y → squeeze·y + stroke/2 (the stroke's outer edge on the baseline and at the old top),
            // x → x + stroke/2 + slant·y (sheared about the baseline after the squeeze).
            let squeeze = stroke > 0 ? (height - stroke) / height : 1
            var transform = CGAffineTransform(a: 1, b: 0, c: slant * squeeze, d: squeeze,
                                              tx: stroke / 2 + slant * stroke / 2, ty: stroke / 2)
            guard let outline = path.copy(using: &transform) else { return nil }
            var ink = outline.boundingBoxOfPath
            if stroke > 0, !ink.isNull {
                ink = ink.union(outline.copy(strokingWithWidth: stroke, lineCap: .butt, lineJoin: lineJoin,
                                             miterLimit: miterLimit).boundingBoxOfPath)
            }
            var glyphs = [glyph]
            var advance = CGSize.zero
            CTFontGetAdvancesForGlyphs(font, .horizontal, &glyphs, &advance, 1)
            return Shape(outline: outline, stroke: stroke, inkBox: ink, advance: advance.width,
                         air: slant > 0 ? air * size : 0)
        }
    }
}

/// QuickMD (v1.17): how a math font makes a letter it has no bold or italic
/// form of (`MTMadeGlyphDisplay`), measured once per font from its own letters,
/// in em: the font knows best how much heavier its bold is and how far its
/// italic leans (every one of the twelve says 0° for its italic angle — a math
/// font is one upright file — while its italic l leans 1° in Euler to 19° in
/// Garamond, and its bold stem is 0.029 em (KpMath Sans) to 0.066 em (Fira)
/// wider than its regular one).
struct MTMadeStyle {
    /// The math bold l's stem (U+1D425) less the regular l's, at half the x-height.
    let stroke: CGFloat
    /// The tangent of the math italic l's (U+1D459) stem, from its left edge at 25 % and 60 % of its height.
    let italicSlant: CGFloat
    /// The same for the math bold italic l (U+1D48D).
    let boldItalicSlant: CGFloat
    /// The math italic l's advance less its ink's right edge (0 where the ink reaches past it).
    let italicAir: CGFloat
    /// The same for the math bold italic l.
    let boldItalicAir: CGFloat

    private static var measured: [String: MTMadeStyle] = [:]
    private static let lock = NSLock()

    static func of(_ font: CTFont) -> MTMadeStyle {
        let key = CTFontCopyPostScriptName(font) as String
        lock.lock()
        defer { lock.unlock() }
        if let known = measured[key] { return known }
        let made = measure(CTFontCreateCopyWithAttributes(font, 1000, nil, nil))
        measured[key] = made
        return made
    }

    /// `font` at 1000 pt: a font unit is about a point, an outline is scanned point by point.
    private static func measure(_ font: CTFont) -> MTMadeStyle {
        func outline(_ scalar: UInt32) -> CGPath? {
            guard let unicode = Unicode.Scalar(scalar) else { return nil }
            let utf16 = Array(String(unicode).utf16)
            var glyphs = [CGGlyph](repeating: 0, count: utf16.count)
            guard CTFontGetGlyphsForCharacters(font, utf16, &glyphs, utf16.count), glyphs[0] != 0 else { return nil }
            return CTFontCreatePathForGlyph(font, glyphs[0], nil)
        }
        /// The first run of ink along the row at `y`, left to right: its start and width.
        func firstRun(_ path: CGPath, atY y: CGFloat) -> (start: CGFloat, width: CGFloat)? {
            let box = path.boundingBoxOfPath
            var start: CGFloat?
            var x = box.minX.rounded(.down)
            while x <= box.maxX + 1 {
                let inside = path.contains(CGPoint(x: x, y: y))
                if inside, start == nil { start = x }
                if !inside, let s = start { return (s, x - s) }
                x += 1
            }
            return nil
        }
        func slant(_ scalar: UInt32) -> CGFloat {
            guard let path = outline(scalar) else { return 0 }
            let height = path.boundingBoxOfPath.maxY
            guard height > 0, let low = firstRun(path, atY: height * 0.25), let high = firstRun(path, atY: height * 0.6)
            else { return 0 }
            return min(max((high.start - low.start) / (height * 0.35), 0), 0.5)
        }
        let size = CTFontGetSize(font)
        let halfXHeight = CTFontGetXHeight(font) / 2
        var stroke: CGFloat = 0
        if let regular = outline(0x6C).flatMap({ firstRun($0, atY: halfXHeight) }),
           let bold = outline(0x1D425).flatMap({ firstRun($0, atY: halfXHeight) }) {
            stroke = max(0, bold.width - regular.width) / size
        }
        func air(_ scalar: UInt32) -> CGFloat {
            guard let unicode = Unicode.Scalar(scalar) else { return 0 }
            let utf16 = Array(String(unicode).utf16)
            var glyphs = [CGGlyph](repeating: 0, count: utf16.count)
            guard CTFontGetGlyphsForCharacters(font, utf16, &glyphs, utf16.count), glyphs[0] != 0 else { return 0 }
            var advance = CGSize.zero
            CTFontGetAdvancesForGlyphs(font, .horizontal, glyphs, &advance, 1)
            let ink = CTFontGetBoundingRectsForGlyphs(font, .horizontal, glyphs, nil, 1)
            return max(0, advance.width - ink.maxX) / size
        }
        return MTMadeStyle(stroke: stroke, italicSlant: slant(0x1D459), boldItalicSlant: slant(0x1D48D),
                           italicAir: air(0x1D459), boldItalicAir: air(0x1D48D))
    }
}

// MARK: - MTGlyphConstructionDisplay

class MTGlyphConstructionDisplay:MTDisplayDS {
    var glyphs = [CGGlyph]()
    var positions = [CGPoint]()
    var font:MTFont?
    var numGlyphs:Int=0
    
    init(withGlyphs glyphs:[NSNumber?], offsets:[NSNumber?], font:MTFont?) {
        super.init()
        assert(glyphs.count == offsets.count, "Glyphs and offsets need to match")
        self.numGlyphs = glyphs.count;
        self.glyphs = [CGGlyph](repeating: CGGlyph(), count: self.numGlyphs)  //malloc(sizeof(CGGlyph) * _numGlyphs);
        self.positions = [CGPoint](repeating: CGPoint.zero, count: self.numGlyphs) //malloc(sizeof(CGPoint) * _numGlyphs);
        for i in 0 ..< self.numGlyphs {
            self.glyphs[i] = glyphs[i]!.uint16Value
            self.positions[i] = CGPointMake(0, CGFloat(offsets[i]!.floatValue))
        }
        self.font = font
        self.position = CGPoint.zero
    }
    
    override public func draw(_ context: CGContext) {
        super.draw(context)
        context.saveGState()
        
        self.textColor?.setFill()
        
        // Make the current position the origin as all the positions of the sub atoms are relative to the origin.
        context.translateBy(x: self.position.x, y: self.position.y - self.shiftDown)
        context.textPosition = CGPoint.zero
        
        // Draw the glyphs.
        MTDisplay.drawGlyphs(font!.ctFont, glyphs, positions, numGlyphs, color: textColor, in: context)
        
        context.restoreGState()
    }
    
    override var ascent:CGFloat {
        set { super.ascent = newValue }
        get { super.ascent - self.shiftDown }
    }

    override var descent:CGFloat {
        set { super.descent = newValue }
        get { super.descent + self.shiftDown }
    }
    
}

// MARK: - MTLargeOpLimitsDisplay

/// Rendering a large operator with limits as an MTDisplay
class MTLargeOpLimitsDisplay : MTDisplay {
    
    /** A display representing the upper limit of the large operator. Its position is relative
     to the parent is not treated as a sub-display.
     */
    var upperLimit:MTMathListDisplay?
    /** A display representing the lower limit of the large operator. Its position is relative
     to the parent is not treated as a sub-display.
     */
    var lowerLimit:MTMathListDisplay?
    
    var limitShift:CGFloat=0
    var upperLimitGap:CGFloat=0 { didSet { self.updateUpperLimitPosition() } }
    var lowerLimitGap:CGFloat=0 { didSet { self.updateLowerLimitPosition() } }
    var extraPadding:CGFloat=0

    var nucleus:MTDisplay?
    
    init(withNucleus nucleus:MTDisplay?, upperLimit:MTMathListDisplay?, lowerLimit:MTMathListDisplay?, limitShift:CGFloat, extraPadding:CGFloat) {
        super.init()
        self.upperLimit = upperLimit;
        self.lowerLimit = lowerLimit;
        self.nucleus = nucleus;
        
        var maxWidth = max(nucleus!.width, upperLimit?.width ?? 0)
        maxWidth = max(maxWidth, lowerLimit?.width ?? 0)
        
        self.limitShift = limitShift;
        self.upperLimitGap = 0;
        self.lowerLimitGap = 0;
        self.extraPadding = extraPadding;  // corresponds to \xi_13 in TeX
        self.width = maxWidth;
    }

    override var ascent:CGFloat {
        set { super.ascent = newValue }
        get {
            if self.upperLimit != nil {
                return nucleus!.ascent + extraPadding + self.upperLimit!.ascent + upperLimitGap + self.upperLimit!.descent
            } else {
                return nucleus!.ascent
            }
        }
    }

    override var descent:CGFloat {
        set { super.descent = newValue }
        get {
            if self.lowerLimit != nil {
                return nucleus!.descent + extraPadding + lowerLimitGap + self.lowerLimit!.descent + self.lowerLimit!.ascent;
            } else {
                return nucleus!.descent;
            }
        }
    }
    
    override var position: CGPoint {
        set {
            super.position = newValue
            self.updateLowerLimitPosition()
            self.updateUpperLimitPosition()
            self.updateNucleusPosition()
        }
        get { super.position }
    }

    func updateLowerLimitPosition() {
        if self.lowerLimit != nil {
            // The position of the lower limit includes the position of the MTLargeOpLimitsDisplay
            // This is to make the positioning of the radical consistent with fractions and radicals
            // Move the starting point to below the nucleus leaving a gap of _lowerLimitGap and subtract
            // the ascent to to get the baseline. Also center and shift it to the left by _limitShift.
            self.lowerLimit!.position = CGPointMake(self.position.x - limitShift + (self.width - lowerLimit!.width)/2,
                                                   self.position.y - nucleus!.descent - lowerLimitGap - self.lowerLimit!.ascent);
        }
    }

    func updateUpperLimitPosition() {
        if self.upperLimit != nil {
            // The position of the upper limit includes the position of the MTLargeOpLimitsDisplay
            // This is to make the positioning of the radical consistent with fractions and radicals
            // Move the starting point to above the nucleus leaving a gap of _upperLimitGap and add
            // the descent to to get the baseline. Also center and shift it to the right by _limitShift.
            self.upperLimit!.position = CGPointMake(self.position.x + limitShift + (self.width - self.upperLimit!.width)/2,
                                                   self.position.y + nucleus!.ascent + upperLimitGap + self.upperLimit!.descent);
        }
    }

    func updateNucleusPosition() {
        // Center the nucleus
        nucleus?.position = CGPointMake(self.position.x + (self.width - nucleus!.width)/2, self.position.y);
    }
    
    override var textColor: MTColor? {
        set {
            super.textColor = newValue
            self.upperLimit?.textColor = newValue
            self.lowerLimit?.textColor = newValue
            nucleus?.textColor = newValue
        }
        get { super.textColor }
    }

    override func draw(_ context:CGContext) {
        super.draw(context)
        // Draw the elements.
        self.upperLimit?.draw(context)
        self.lowerLimit?.draw(context)
        nucleus?.draw(context)
    }
    
}

// MARK: - MTLineDisplay

/// Rendering of an list with an overline or underline
class MTLineDisplay : MTDisplay {
    
    /** A display representing the inner list that is underlined. Its position is relative
     to the parent is not treated as a sub-display.
     */
    var inner:MTMathListDisplay?
    var lineShiftUp:CGFloat=0
    var lineThickness:CGFloat=0
    
    init(withInner inner:MTMathListDisplay?, position:CGPoint, range:NSRange) {
        super.init()
        self.inner = inner;
        
        self.position = position;
        self.range = range;
    }
    
    override var textColor: MTColor? {
        set {
            super.textColor = newValue
            inner?.textColor = newValue
        }
        get { super.textColor }
    }
    
    override var position: CGPoint {
        set {
            super.position = newValue
            self.updateInnerPosition()
        }
        get { super.position }
    }

    override func draw(_ context:CGContext) {
        super.draw(context)
        self.inner?.draw(context)
        
        context.saveGState();
        
        self.textColor?.setStroke()
        
        // draw the horizontal line
        let path = MTBezierPath()
        let lineStart = CGPointMake(self.position.x, self.position.y + self.lineShiftUp);
        let lineEnd = CGPointMake(lineStart.x + self.inner!.width, lineStart.y);
        path.move(to:lineStart)
        path.addLine(to: lineEnd)
        path.lineWidth = self.lineThickness;
        path.stroke()
        
        context.restoreGState();
    }

    func updateInnerPosition() {
        self.inner?.position = CGPointMake(self.position.x, self.position.y);
    }
    
}

// MARK: - MTBoxDisplay

/// Rendering of a list with a frame around it (`\boxed`)
class MTBoxDisplay : MTDisplay {

    /** A display representing the boxed list. Its position is relative to the parent and is
     not treated as a sub-display. */
    var inner: MTMathListDisplay?
    /// Space between the list and the frame
    var padding: CGFloat = 0
    /// Thickness of the frame
    var ruleThickness: CGFloat = 0

    init(withInner inner: MTMathListDisplay?, padding: CGFloat, ruleThickness: CGFloat, range: NSRange) {
        super.init()
        self.inner = inner
        self.padding = padding
        self.ruleThickness = ruleThickness
        self.range = range
        let margin = padding + ruleThickness
        self.width = (inner?.width ?? 0) + 2 * margin
        self.ascent = (inner?.ascent ?? 0) + margin
        self.descent = (inner?.descent ?? 0) + margin
    }

    override var textColor: MTColor? {
        set {
            super.textColor = newValue
            inner?.textColor = newValue
        }
        get { super.textColor }
    }

    override var position: CGPoint {
        set {
            super.position = newValue
            inner?.position = CGPointMake(newValue.x + padding + ruleThickness, newValue.y)
        }
        get { super.position }
    }

    override func draw(_ context: CGContext) {
        super.draw(context)
        inner?.draw(context)

        context.saveGState()
        context.setStrokeColor((textColor ?? MTColor.black).cgColor)
        context.setLineWidth(ruleThickness)
        // The frame is drawn inside the box: its outer edge is the edge of the display.
        let frame = CGRect(x: position.x, y: position.y - descent, width: width, height: ascent + descent)
        context.stroke(frame.insetBy(dx: ruleThickness / 2, dy: ruleThickness / 2))
        context.restoreGState()
    }
}

// MARK: - MTStretchedGlyphDisplay

/// A glyph stretched to a width, over or under a list or on its own: the curly brace of
/// `\underbrace` and `\overbrace`, the arrow of `\xrightarrow` and the like.
///
/// Math fonts have these glyphs in a few widths and no way to assemble a longer one. When the
/// glyph is wider than needed it is drawn narrower; when it is too short it is cut where it is a
/// straight bar (`bars`, as fractions of its width: a quarter and three quarters for a brace, the
/// shaft for an arrow) and the bars are lengthened, so the hooks, the tip or the arrowhead keep
/// their shape at any width.
class MTStretchedGlyphDisplay : MTDisplay {

    /** A display representing the list under or over the glyph, if any. Its position is relative
     to the parent and is not treated as a sub-display. */
    var inner: MTMathListDisplay?
    var glyph: CGGlyph
    var font: MTFont
    /// The advance of the glyph at its natural size
    var glyphWidth: CGFloat
    /// Where the glyph is a straight bar, as fractions of its width
    var bars: [CGFloat]
    /// Vertical position of the glyph origin relative to the baseline
    var glyphShiftUp: CGFloat = 0

    init(withInner inner: MTMathListDisplay?, glyph: CGGlyph, glyphWidth: CGFloat, bars: [CGFloat], font: MTFont, width: CGFloat, range: NSRange) {
        self.inner = inner
        self.glyph = glyph
        self.glyphWidth = glyphWidth
        self.bars = bars.sorted()
        self.font = font
        super.init()
        self.range = range
        self.width = width
    }

    override var textColor: MTColor? {
        set {
            super.textColor = newValue
            inner?.textColor = newValue
        }
        get { super.textColor }
    }

    override var position: CGPoint {
        set {
            super.position = newValue
            inner?.position = CGPointMake(newValue.x + (width - (inner?.width ?? 0)) / 2, newValue.y)
        }
        get { super.position }
    }

    override func draw(_ context: CGContext) {
        super.draw(context)
        inner?.draw(context)
        guard glyphWidth > 0, width > 0 else { return }

        context.saveGState()
        context.setFillColor((textColor ?? MTColor.black).cgColor)
        context.translateBy(x: position.x, y: position.y + glyphShiftUp)
        context.textPosition = CGPoint.zero
        let extra = width - glyphWidth
        if extra <= 0 || bars.isEmpty {
            context.scaleBy(x: width / glyphWidth, y: 1)
            drawGlyph(context)
        } else {
            // Pieces of the glyph between the bars, each followed by a lengthened bar
            let share = extra / CGFloat(bars.count)
            var from: CGFloat = 0
            var at: CGFloat = 0
            for bar in bars.map({ $0 * glyphWidth }) {
                drawPart(context, from: from, to: bar, at: at)
                at += bar - from
                drawBar(context, around: bar, from: at, length: share)
                at += share
                from = bar
            }
            drawPart(context, from: from, to: glyphWidth, at: at)
        }
        context.restoreGState()
    }

    private func drawGlyph(_ context: CGContext) {
        var glyph = self.glyph
        var origin = CGPoint.zero
        MTDisplay.drawGlyphs(font.ctFont, &glyph, &origin, 1, color: textColor ?? MTColor.black, in: context)
    }

    /// Clip rectangle covering the glyph vertically, between two x positions. The pieces overlap
    /// a little so that no hairline gap shows between them.
    private func clip(_ context: CGContext, _ minX: CGFloat, _ maxX: CGFloat) {
        let overlap = font.fontSize * 0.01
        context.clip(to: CGRect(x: minX - overlap, y: -font.fontSize * 2, width: maxX - minX + 2 * overlap, height: font.fontSize * 4))
    }

    /// Draws the part of the glyph between `from` and `to` starting at `x`.
    private func drawPart(_ context: CGContext, from: CGFloat, to: CGFloat, at x: CGFloat) {
        context.saveGState()
        clip(context, x, x + to - from)
        context.translateBy(x: x - from, y: 0)
        drawGlyph(context)
        context.restoreGState()
    }

    /// Draws a straight piece of bar `length` long starting at `x`, made by stretching a thin slice
    /// of the glyph around `bar`.
    private func drawBar(_ context: CGContext, around bar: CGFloat, from x: CGFloat, length: CGFloat) {
        let slice = glyphWidth / 100
        context.saveGState()
        clip(context, x, x + length)
        context.translateBy(x: x, y: 0)
        context.scaleBy(x: length / slice, y: 1)
        context.translateBy(x: -(bar - slice / 2), y: 0)
        drawGlyph(context)
        context.restoreGState()
    }
}

// MARK: - MTAccentDisplay

/// Rendering an accent as a display
class MTAccentDisplay : MTDisplay {
    
    /** A display representing the inner list that is accented. Its position is relative
     to the parent is not treated as a sub-display.
     */
    var accentee:MTMathListDisplay?
    
    /** A display representing the accent. Its position is relative to the current display.
     */
    var accent:MTGlyphDisplay?

    /// QuickMD (v1.17): where the accent is attached, from the display's left
    /// edge (the accentee's attachment, or the middle of a stretchy accent):
    /// an accent over this one is centred here (`MTTypesetter.accentAttachment`).
    var topAccentAttachment: CGFloat?

    /// QuickMD (v1.17): how far right of the display's left edge the accentee
    /// sits: a stretchy arrow longer than its content widens the box on both
    /// sides (`MTTypesetter.makeAccent`), and the content moves with it.
    var accenteeShift: CGFloat = 0 {
        didSet { self.updateAccenteePosition() }
    }
    
    init(withAccent glyph:MTGlyphDisplay?, accentee:MTMathListDisplay?, range:NSRange) {
        super.init()
        self.accent = glyph
        self.accentee = accentee
        self.accentee?.position = CGPoint.zero
        self.range = range
    }
    
    override var textColor: MTColor? {
        set {
            super.textColor = newValue
            accentee?.textColor = newValue
            accent?.textColor = newValue
        }
        get { super.textColor }
    }

    override var position: CGPoint {
        set {
            super.position = newValue
            self.updateAccenteePosition()
        }
        get { super.position }
    }

    func updateAccenteePosition() {
        self.accentee?.position = CGPointMake(self.position.x + accenteeShift, self.position.y);
    }

    override func draw(_ context:CGContext) {
        super.draw(context)
        self.accentee?.draw(context)

        context.saveGState();
        context.translateBy(x: self.position.x, y: self.position.y);
        context.textPosition = CGPoint.zero

        self.accent?.draw(context)

        context.restoreGState();
    }
    
}

// MARK: - Ink (QuickMD, v1.17)

/// Where a display tree draws: one walk for the engine (what a stretchy
/// arrow covers, `MTTypesetter.makeAccent`) and the app (`MathFormula.drawnBox`,
/// the colour rule's `children(of:)`), so the two never disagree.
enum MTDisplayInk {

    /// Where `display` draws, in the coordinates its parent draws in, moved
    /// by `offset` — each class as its `draw` places itself and its parts.
    /// Glyphs by their outlines; rules, frames and backgrounds by the box
    /// they are drawn in. `CGRect.null` when it draws nothing.
    static func bounds(of display: MTDisplay, in offset: CGPoint) -> CGRect {
        let at = CGPoint(x: offset.x + display.position.x, y: offset.y + display.position.y)
        let box = CGRect(x: at.x, y: at.y - display.descent, width: display.width, height: display.ascent + display.descent)
        var ink = display.localBackgroundColor != nil ? box : CGRect.null
        switch display {
        case let line as MTCTLineDisplay:
            let glyphs = CTLineGetBoundsWithOptions(line.line, .useGlyphPathBounds)
            if !glyphs.isEmpty { ink = ink.union(glyphs.offsetBy(dx: at.x, dy: at.y)) }
        case let list as MTMathListDisplay:
            // Its parts are placed relative to the list.
            for part in list.subDisplays { ink = ink.union(bounds(of: part, in: at)) }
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
        case let made as MTMadeGlyphDisplay:
            // A letter made bold or italic: its outline with half the stroke around it.
            let outline = made.inkBox
            if !outline.isNull { ink = ink.union(outline.offsetBy(dx: at.x, dy: at.y)) }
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
            if let accentee = accent.accentee { ink = ink.union(bounds(of: accentee, in: offset)) }
            if let mark = accent.accent { ink = ink.union(bounds(of: mark, in: at)) }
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
            if let inner = stretched.inner { ink = ink.union(bounds(of: inner, in: offset)) }
        default:
            // Fractions, radicals, limits, over/underlines, frames: their
            // rules and signs lie in their box; their parts are placed in
            // the parent's coordinates.
            ink = ink.union(box)
            for part in children(of: display) { ink = ink.union(bounds(of: part, in: offset)) }
        }
        return ink
    }

    /// The displays `display` draws as its parts.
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
            // construction (delimiters, big operators, the radical sign), a
            // letter made bold or italic (MTMadeGlyphDisplay).
            return []
        }
    }
}
