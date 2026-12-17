import XCTest
import AppKit
import PDFKit
import SwiftUI

/// Formulas in print / PDF (v1.17). Until 1.17 every printed formula was a
/// bitmap of one pixel per point (`ImageRenderer` puts an `Image` into the PDF
/// at its own pixels, and a formula's image is drawn on demand), blurry when
/// the PDF is zoomed. Now every formula — inline and display — is a
/// transparent placeholder of release's image (the same room, the same
/// place) with the formula drawn over it as OUTLINES, each glyph written once
/// as a form (`PrintedFormula`, `MTDisplay.GlyphForms`): sharp at any zoom,
/// nothing of it in the page's text, no math font embedded.
///
/// Most tests export through the page generator (`generateMultiPagePDF`) and
/// read the PDF back: the placeholders' rectangles (`PrintedPictures`, forms
/// included), the page's text, and its pixels at 4 px/pt compared with each
/// formula's own drawing (its image's: the engine's glyphs as text) in its
/// placeholder. Colours are pinned by ROLE — the palette's formula ink, the
/// theme's link colour, a note's ink — never by value; the math font is
/// never named. The formulas are typeset for real (fonts from the source
/// tree, as in `MathEngineTests`). The engine side (outlines and glyph forms
/// draw the text's picture) is `MathEngineTests.testOutlinesDrawTheSamePictureAsText`
/// and `testGlyphFormsDrawTheOutlinesPictureOncePerGlyph`.
///
/// Negative controls (each made once by a script, the sources restored byte
/// for byte; the test that caught it in brackets): the overlay not drawn
/// [every export test reading ink]; formulas paired in layout order
/// [`testATablesFormulasOfOneSizePrintEachInItsCell`]; pairing without the
/// size check, or to 0.01 pt [`testThePicturesOfAScratchPageArePairedWithTheFormulasInDrawingOrder`,
/// `testAScaledFormulaPrintsWhereItsImageWas`]; pairing with every picture,
/// not the clear ones [`testABlocksOwnPicturesAreNeverTakenForAFormula`];
/// no clip in `drawFormula` [`testAFormulasInkStaysInsideItsPlaceholder`];
/// the placeholder inked, its alignment rectangle or its fitted descent
/// dropped [`testAnInlineFormulasPlaceholderTakesItsImagesRoom`]; a display
/// placeholder at its layout's own size [`testADisplayFormulasPlaceholderTakesItsImagesRoom`];
/// the link's colour dropped [`testAFormulaInLinkTextKeepsItsLinkColourAndLink`,
/// `testEachFormulaTakesItsRolesColour`]; the note's ink dropped, inline or
/// display [`testANotesFormulasTakeTheNotesInk`]; links read from a scratch
/// page of their own, a page's blocks on a scratch document each
/// [`testABlocksFormulasAndLinksShareOneScratchDrawing`]; a block's formulas
/// drawn on its first slice only [`testFormulasOnLinesAtAPageCutPrintOnceEachWhole`],
/// or on every slice whatever its clip [`testABlocksFormulasAndLinksShareOneScratchDrawing`];
/// the source fallback dropped [`testAFormulaTheEngineCannotTypesetPrintsItsSource`];
/// glyphs as text [`testThePagesTextHoldsNoFormula`]; an overlay made for a
/// block without formulas [`testADocumentWithoutFormulasDoesNoFormulaWork`];
/// the job's forms not used [`testEachGlyphIsWrittenOnceAsAForm`]; the job
/// keeping its outlines [`testAPrintJobKeepsGlyphOutlinesUntilItEnds`]; a
/// page's formulas not found before it is drawn [the export fails; the scan
/// `testThePagesDrawEveryBlockThroughPrintedFormula`]; a glyph form keeping
/// its air by a clear filled box [`testThePagesTextReadsInOrderAroundFormulas`];
/// a printed quote's text in the body face's italic, which reaches the
/// formulas' placeholders [`testAFormulaInAQuotePrintedInAFaceWithoutAnItalicStaysBetweenItsWords`].
/// Engine side (`MathEngineTests`): a form keyed without its colour, a form
/// without its corner marks [`testGlyphFormsDrawTheOutlinesPictureOncePerGlyph`]. One
/// mutant is equivalent: `MTDisplay.drawLine` reading the run's colour
/// before the display's (the engine gives every run of a line the line's
/// colour, so nothing can tell them apart).
@MainActor
final class PrintedFormulaTests: XCTestCase {

    // MARK: - Fixtures

    override class func setUp() {
        super.setUp()
        MathFontsBundle.overrideURL = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()   // QuickMDTests
            .deletingLastPathComponent()   // the project folder
            .appendingPathComponent("QuickMD/SwiftMath/mathFonts.bundle")
    }

    override class func tearDown() {
        MathFontsBundle.overrideURL = nil
        super.tearDown()
    }

    /// Every formula's ink reading forgotten before each test: the page
    /// shares the window's (`FittingMathAttachment.EmInk`), and no test may
    /// read one another test made.
    override func setUp() {
        super.setUp()
        FittingMathAttachment.EmInk.forgetAllForTesting()
    }

    /// Export as PDF's options, every setting explicit: the standard look, or
    /// `theme`'s.
    private func options(_ theme: MarkdownTheme? = nil) -> ExportOptions {
        var options = theme.map { ExportOptions.documentTheme($0.resolvingFonts(defaults: .system)) }
            ?? ExportOptions.standard(fonts: .system)
        options.outline = true
        options.links = true
        options.pageNumbers = false
        options.title = "Formulas"
        return options
    }

    private var nord: MarkdownTheme { MarkdownTheme.theme(named: ThemeName.nord, colorScheme: .dark) }

    private func export(_ markdown: String, _ options: ExportOptions) async throws -> Data {
        let document = await PrintPreparation.prepare(documentText: markdown, options: options) { _ in
            DiagramPictures.Collected()
        }
        return try XCTUnwrap(PDFExportManager.generateMultiPagePDF(document))
    }

    private func pages(_ data: Data) throws -> [CGPDFPage] {
        let document = try XCTUnwrap(CGDataProvider(data: data as CFData).flatMap { CGPDFDocument($0) })
        return (0..<document.numberOfPages).compactMap { document.page(at: $0 + 1) }
    }

    /// The pictures a page paints — the placeholders: the documents here
    /// have no other — in reading order (top to bottom, then left to right).
    private func placeholders(_ page: CGPDFPage) -> [CGRect] {
        PrintedPictures.rects(on: page).sorted {
            abs($0.midY - $1.midY) > 2 ? $0.midY > $1.midY : $0.minX < $1.minX
        }
    }

    private func text(_ data: Data) throws -> [String] {
        let pdf = try XCTUnwrap(PDFDocument(data: data))
        return (0..<pdf.pageCount).map { pdf.page(at: $0)?.string ?? "" }
    }

    /// RGBA bytes (sRGB, rows from the top) of `rect` (points, y up) of a
    /// drawing, at `scale` pixels per point, on `background`. Glyphs as text
    /// are drawn unsmoothed at their exact places: then a glyph's text and
    /// its outline are the same pixels.
    private struct Raster {
        let width: Int
        let height: Int
        let bytes: [UInt8]

        func pixel(_ x: Int, _ y: Int) -> (r: CGFloat, g: CGFloat, b: CGFloat) {
            let index = (y * width + x) * 4
            return (CGFloat(bytes[index]) / 255, CGFloat(bytes[index + 1]) / 255, CGFloat(bytes[index + 2]) / 255)
        }
    }

    private func raster(_ rect: CGRect, scale: CGFloat = 4, background: NSColor = .white,
                        _ draw: (CGContext) -> Void) throws -> Raster {
        let width = max(1, Int((rect.width * scale).rounded(.up)))
        let height = max(1, Int((rect.height * scale).rounded(.up)))
        let space = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
        let context = try XCTUnwrap(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                              bytesPerRow: width * 4, space: space,
                                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(try XCTUnwrap(background.usingColorSpace(.sRGB)).cgColor)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.setAllowsFontSmoothing(false)
        context.setAllowsFontSubpixelQuantization(false)
        context.scaleBy(x: scale, y: scale)
        context.translateBy(x: -rect.minX, y: -rect.minY)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        draw(context)
        NSGraphicsContext.restoreGraphicsState()
        let pointer = try XCTUnwrap(context.data).assumingMemoryBound(to: UInt8.self)
        return Raster(width: width, height: height,
                      bytes: Array(UnsafeBufferPointer(start: pointer, count: width * height * 4)))
    }

    /// `rect` of a printed page.
    private func raster(_ page: CGPDFPage, _ rect: CGRect, background: NSColor = .white) throws -> Raster {
        try raster(rect, background: background) { $0.drawPDFPage(page) }
    }

    /// `typeset`'s own drawing — what its image draws (`MathFormula.rendered`):
    /// the engine's glyphs as text — filling `rect`.
    private func ownDrawing(_ typeset: MathFormula.Typeset, in rect: CGRect,
                            background: NSColor = .white) throws -> Raster {
        try raster(rect, background: background) { context in
            context.translateBy(x: rect.minX, y: rect.minY)
            context.scaleBy(x: rect.width / typeset.size.width, y: rect.height / typeset.size.height)
            MathFormula.drawUpright(typeset.display, in: context)
        }
    }

    /// The share of channel values that differ by more than a quarter.
    private func differing(_ a: Raster, _ b: Raster) -> Double {
        XCTAssertEqual(a.bytes.count, b.bytes.count)
        let count = zip(a.bytes, b.bytes).filter { abs(Int($0) - Int($1)) > 64 }.count
        return Double(count) / Double(max(a.bytes.count, 1))
    }

    /// Pixels carrying ink: a channel a third away from `background`'s.
    private func ink(_ raster: Raster, background: NSColor = .white) -> Int {
        let ground = background.usingColorSpace(.sRGB) ?? background
        var count = 0
        for y in 0..<raster.height {
            for x in 0..<raster.width {
                let p = raster.pixel(x, y)
                if max(abs(p.r - ground.redComponent), abs(p.g - ground.greenComponent),
                       abs(p.b - ground.blueComponent)) > 0.33 { count += 1 }
            }
        }
        return count
    }

    /// The ink's colour: the mean of the tenth of pixels farthest from
    /// `background` (a glyph's core, not its antialiased edge).
    private func inkColour(_ raster: Raster, background: NSColor) -> (r: CGFloat, g: CGFloat, b: CGFloat)? {
        let ground = background.usingColorSpace(.sRGB) ?? background
        var pixels: [(distance: CGFloat, pixel: (r: CGFloat, g: CGFloat, b: CGFloat))] = []
        for y in 0..<raster.height {
            for x in 0..<raster.width {
                let p = raster.pixel(x, y)
                let distance = abs(p.r - ground.redComponent) + abs(p.g - ground.greenComponent)
                    + abs(p.b - ground.blueComponent)
                if distance > 0.05 { pixels.append((distance, p)) }
            }
        }
        guard !pixels.isEmpty else { return nil }
        let core = pixels.sorted { $0.distance > $1.distance }.prefix(max(1, pixels.count / 10))
        let n = CGFloat(core.count)
        return (core.map(\.pixel.r).reduce(0, +) / n, core.map(\.pixel.g).reduce(0, +) / n,
                core.map(\.pixel.b).reduce(0, +) / n)
    }

    private func assertColour(_ got: (r: CGFloat, g: CGFloat, b: CGFloat)?, is role: NSColor, _ label: String,
                              file: StaticString = #filePath, line: UInt = #line) {
        guard let got, let want = role.usingColorSpace(.sRGB) else {
            return XCTFail("\(label): no ink", file: file, line: line)
        }
        let off = max(abs(got.r - want.redComponent), abs(got.g - want.greenComponent),
                      abs(got.b - want.blueComponent))
        XCTAssertLessThan(off, 0.08, "\(label): ink \(got) is not the role's \(want)", file: file, line: line)
    }

    /// An inline formula as print typesets one (`PrintedFormula.inline`).
    private func inline(_ latex: String, fontSize: CGFloat = 14, color: NSColor = .black,
                        background: NSColor = .white) throws -> MathFormula.Typeset {
        try XCTUnwrap(MathFormula.typeset(latex, fontSize: fontSize, textColor: color, background: background,
                                          labelMode: .text, textAlignment: .left), latex)
    }

    /// The first of `rects` not taken yet with `size` (to 0.01 pt): where a
    /// formula of that size printed. Taken from `rects`.
    private func take(_ size: CGSize, from rects: inout [CGRect]) -> CGRect? {
        guard let index = rects.firstIndex(where: {
            abs($0.width - size.width) < 0.01 && abs($0.height - size.height) < 0.01
        }) else { return nil }
        return rects.remove(at: index)
    }

    /// Release's printed inline formula: its image (`MathFormula.render`),
    /// scaled to fit by a copy as release's `PrintableMath.fitted` did, and
    /// its descent.
    private static func releaseImage(_ latex: String, maxWidth: CGFloat) -> (image: NSImage, descent: CGFloat)? {
        guard let rendered = MathFormula.render(latex, fontSize: 14, textColor: .black, background: .white,
                                                labelMode: .text, textAlignment: .left),
              let size = PrintedFormula.fitted(rendered.image.size, maxWidth: maxWidth) else { return nil }
        guard size != rendered.image.size else { return (rendered.image, rendered.descent) }
        let image = rendered.image.copy() as? NSImage ?? rendered.image
        image.size = size
        return (image, rendered.descent * size.height / rendered.image.size.height)
    }

    // MARK: - Placeholders: release's room, nothing drawn

    /// The placeholder takes exactly the room release's image took: the same
    /// size (fitted the same way), alignment rectangle and descent — so every
    /// line, its height and every break stay release's — and draws nothing.
    /// As release: nothing to draw, or too wide to fit at half → nil (the
    /// caller prints the source).
    func testAnInlineFormulasPlaceholderTakesItsImagesRoom() throws {
        let long = #"\sum_{k=1}^{n} k^{2} = \frac{n(n+1)(2n+1)}{6}"#
        let natural = try XCTUnwrap(Self.releaseImage(long, maxWidth: 532)).image.size.width
        let cases: [(String, CGFloat)] = [
            ("x_{1}^{2} + \\alpha_{1}", 532), (#"\sqrt{1 + y}"#, 532), (#"\frac{1}{8}"#, 532), (#"e^{i\pi}"#, 532),
            (#"\sqrt[4]{z}"#, 532), (long, natural * 0.75),
        ]
        for (latex, maxWidth) in cases {
            let release = try XCTUnwrap(Self.releaseImage(latex, maxWidth: maxWidth), latex)
            let printed = try XCTUnwrap(PrintedFormula.inline(latex, fontSize: 14, color: .black, background: .white,
                                                              maxWidth: maxWidth), latex)
            XCTAssertEqual(printed.image.size, release.image.size, latex)
            XCTAssertEqual(printed.image.alignmentRect, release.image.alignmentRect, latex)
            XCTAssertEqual(printed.descent, release.descent, accuracy: 0.0001, latex)
            let drawn = try raster(CGRect(origin: .zero, size: printed.image.size)) { _ in
                printed.image.draw(in: CGRect(origin: .zero, size: printed.image.size))
            }
            XCTAssertEqual(ink(drawn), 0, "\(latex): the placeholder draws nothing")
            let image = try raster(CGRect(origin: .zero, size: release.image.size)) { _ in
                release.image.draw(in: CGRect(origin: .zero, size: release.image.size))
            }
            XCTAssertGreaterThan(ink(image), 0, "\(latex): release's image draws (else this proves nothing)")
        }
        XCTAssertLessThan(try XCTUnwrap(PrintedFormula.inline(long, fontSize: 14, color: .black, background: .white,
                                                              maxWidth: natural * 0.75)).image.size.width,
                          natural, "fitted")
        XCTAssertNil(PrintedFormula.inline("{}", fontSize: 14, color: .black, background: .white, maxWidth: 532))
        XCTAssertNil(PrintedFormula.inline(long, fontSize: 14, color: .black, background: .white,
                                           maxWidth: natural * 0.4))
    }

    /// A display formula's placeholder lays out as release's resized image
    /// of it did — its layout at the box's scale (`blockSize`), in the box —
    /// and draws nothing.
    func testADisplayFormulasPlaceholderTakesItsImagesRoom() throws {
        let cases: [(String, CGFloat)] = [
            (#"\int_0^1 x^2\,dx = \frac{1}{3}"#, 532), ((1...12).map { "x_{\($0)}" }.joined(separator: " + "), 300),
            ((1...30).map { "x_{\($0)}" }.joined(separator: " + "), 532), (#"\sqrt[3]{x+1} = \frac{a}{b}"#, 120),
        ]
        for (latex, column) in cases {
            let block = try XCTUnwrap(MathFormula.displayBlock(latex, fontSize: BlockLayout.Math.fontSize,
                                                               textColor: .black, background: .white,
                                                               columnWidth: column), latex)
            let size = PrintedFormula.blockSize(block.layout, box: block.box)
            let image = MathFormula.rendered(block.layout).image
            // The release's view (`PrintableMathBlockView`).
            let release = Image(nsImage: image).resizable()
                .frame(width: block.box.width, height: image.size.height * block.box.width / max(image.size.width, 1))
                .frame(width: column, height: block.box.height)
            let printed = PrintedFormula.display(block.layout, size: size).frame(width: column, height: block.box.height)
            var laidOut: [CGSize] = []
            ImageRenderer(content: release).render { size, _ in laidOut.append(size) }
            ImageRenderer(content: printed).render { size, _ in laidOut.append(size) }
            XCTAssertEqual(laidOut.count, 2)
            XCTAssertEqual(laidOut.first, laidOut.last, "\(latex): the room its image took")
            XCTAssertLessThanOrEqual(size.height, block.box.height + 0.001, "\(latex): inside its box")
            XCTAssertLessThanOrEqual(size.width, column + 0.001, "\(latex): inside the column")
            let drawn = try raster(CGRect(x: 0, y: 0, width: column, height: block.box.height)) { context in
                ImageRenderer(content: printed).render { _, draw in draw(context) }
            }
            XCTAssertEqual(ink(drawn), 0, "\(latex): the placeholder draws nothing")
            // Where the picture lands: the placeholder exactly where release's
            // image was, at its size (the formula is drawn over that rect).
            let releaseRects = try pictures(of: release, size: laidOut[0])
            let printedRects = try pictures(of: printed, size: laidOut[0])
            XCTAssertEqual(releaseRects.count, 1, latex)
            XCTAssertEqual(printedRects.count, 1, latex)
            if let a = releaseRects.first, let b = printedRects.first {
                for (x, y) in [(a.minX, b.minX), (a.minY, b.minY), (a.width, b.width), (a.height, b.height)] {
                    XCTAssertEqual(x, y, accuracy: 0.01, "\(latex): the placeholder is release's picture's rect")
                }
                XCTAssertEqual(b.width, size.width, accuracy: 0.99, "\(latex): drawn at its size, on whole points")
            }
        }
    }

    /// The pictures `view` paints drawn into a one-page PDF of `size`, as
    /// the page generator draws a block.
    private func pictures(of view: some View, size: CGSize) throws -> [CGRect] {
        let data = NSMutableData()
        var box = CGRect(origin: .zero, size: size)
        let context = try XCTUnwrap(CGContext(consumer: try XCTUnwrap(CGDataConsumer(data: data)), mediaBox: &box, nil))
        context.beginPDFPage(nil)
        ImageRenderer(content: view).render { _, draw in draw(context) }
        context.endPDFPage()
        context.closePDF()
        return PrintedPictures.rects(in: data as Data)
    }

    // MARK: - Pairing, clipping, the job

    /// Which picture is which formula: the formulas SwiftUI drew, in the
    /// order it drew them, paired with the scratch page's pictures in the
    /// same order; a picture of no formula's size (one of the block's own) is
    /// skipped; a formula drawn but never found is not placed.
    func testThePicturesOfAScratchPageArePairedWithTheFormulasInDrawingOrder() {
        let a = CGSize(width: 20, height: 10), b = CGSize(width: 31.5, height: 12)
        let picture = CGRect(x: 0, y: 0, width: 200, height: 100)
        let first = CGRect(origin: CGPoint(x: 5, y: 5), size: b)
        let second = CGRect(origin: CGPoint(x: 50, y: 5), size: a), third = CGRect(origin: CGPoint(x: 90, y: 5), size: a)
        let placed = PrintedFormula.Overlay.match([b, a, a], found: [picture, first, second, third])
        XCTAssertEqual(placed.map(\.0), [0, 1, 2])
        XCTAssertEqual(placed.map(\.1), [first, second, third])
        let rounded = CGRect(origin: .zero, size: CGSize(width: 20.9, height: 9.1))
        XCTAssertEqual(PrintedFormula.Overlay.match([a], found: [rounded]).map(\.0), [0],
                       "within a point: drawn on whole points")
        let other = CGRect(origin: .zero, size: CGSize(width: 21, height: 10))
        XCTAssertTrue(PrintedFormula.Overlay.match([a], found: [other]).isEmpty, "a point off: another picture")
        XCTAssertEqual(PrintedFormula.Overlay.match([a, b], found: [second]).map(\.0), [0], "the second not found")
        XCTAssertTrue(PrintedFormula.Overlay.match([a], found: [picture]).isEmpty, "a picture of its own")
    }

    /// Nothing of a formula is drawn outside its placeholder and
    /// nothing of it is cut: the placeholder is the box of all its ink — a
    /// root's degree, limits, a tall fraction, `\left…\right`, an accent —
    /// so its outlines, clipped to it, are its whole drawing; and the half
    /// point `\sqrt[3]{x+1}` passes its box at 20 pt is cut there as its
    /// image cut it, never reaching the next word or line.
    func testAFormulasInkStaysInsideItsPlaceholder() throws {
        let margin: CGFloat = 8
        let cases: [(String, CGFloat)] = [
            (#"\sqrt[3]{x+1}"#, 20), (#"\sqrt[3]{x+1}"#, 14), (#"\frac{\frac{a}{b}}{\frac{c}{d}}"#, 14),
            (#"\left(\frac{1}{2}\right)^{n}"#, 14), (#"\left\{ \begin{matrix} a \\ b \\ c \end{matrix} \right."#, 14),
            (#"\int_0^1 f\,dx"#, 20), (#"\sum_{k=0}^{\infty} k"#, 14), (#"\hat{A} + \widehat{xyz}"#, 14),
            (#"\overbrace{a+b}^{n}"#, 14), ("x^{2^{2^{2}}}", 14),
        ]
        var passing = 0
        for (latex, size) in cases {
            let formula = try inline(latex, fontSize: size)
            let rect = CGRect(origin: CGPoint(x: margin, y: margin), size: formula.size)
            let canvas = CGRect(x: 0, y: 0, width: formula.size.width + 2 * margin,
                                height: formula.size.height + 2 * margin)
            let printed = try raster(canvas, scale: 8) {
                PrintedFormula.Overlay.drawFormula(formula, in: rect, context: $0)
            }
            let uncut = try raster(canvas, scale: 8) { context in
                context.translateBy(x: rect.minX, y: rect.minY)
                MathFormula.drawUpright(formula.display, in: context, asPaths: true)
            }
            // The placeholder in pixels (rows from the top).
            let inside = CGRect(x: margin * 8, y: margin * 8, width: formula.size.width * 8,
                                height: formula.size.height * 8).insetBy(dx: -0.5, dy: -0.5)
            var outside = 0, uncutOutside = 0, printedRows: [Int] = [], uncutRows: [Int] = []
            for y in 0..<printed.height {
                for x in 0..<printed.width {
                    let centre = CGPoint(x: CGFloat(x) + 0.5, y: CGFloat(y) + 0.5)
                    let p = printed.pixel(x, y), u = uncut.pixel(x, y)
                    if min(p.r, p.g, p.b) < 0.98 {
                        printedRows.append(y)
                        if !inside.contains(centre) { outside += 1 }
                    }
                    if min(u.r, u.g, u.b) < 0.98 {
                        uncutRows.append(y)
                        if !inside.contains(centre) { uncutOutside += 1 }
                    }
                }
            }
            XCTAssertGreaterThan(printedRows.count, 50, "\(latex): drawn")
            XCTAssertEqual(outside, 0, "\(latex) at \(size) pt: ink outside its placeholder")
            XCTAssertEqual(printedRows.min(), uncutRows.min(), "\(latex): nothing cut above")
            XCTAssertEqual(printedRows.max(), uncutRows.max(), "\(latex): nothing cut below")
            if uncutOutside > 0 { passing += 1 }
        }
        XCTAssertGreaterThan(passing, 0, "some formula's ink passes its box (else the clip proves nothing)")
    }

    /// A print job makes each glyph's outline once and lets it go when it
    /// ends, and its glyph forms with it; outside a job nothing is kept, and
    /// the outlines are the same.
    func testAPrintJobKeepsGlyphOutlinesUntilItEnds() throws {
        let formula = try inline(#"\int_0^1 x^2\,dx = \frac{1}{3}"#)
        let box = CGRect(origin: .zero, size: formula.size)
        XCTAssertNil(MTDisplay.glyphOutlineCache, "outside a job")
        var during = 0
        let drawnInJob = try PrintedFormula.job { () throws -> Raster in
            let made = try raster(box) { MathFormula.drawUpright(formula.display, in: $0, asPaths: true) }
            during = MTDisplay.glyphOutlineCache?.count ?? 0
            PrintedFormula.job { XCTAssertEqual(MTDisplay.glyphOutlineCache?.count, during, "a nested job shares it") }
            XCTAssertNotNil(MTDisplay.glyphOutlineCache, "the outer job still holds it")
            return made
        }
        XCTAssertGreaterThan(during, 5, "the formula's glyphs, once each")
        XCTAssertNil(MTDisplay.glyphOutlineCache, "let go when the job ends")
        XCTAssertNil(MTDisplay.glyphForms, "its forms too")
        let drawnAlone = try raster(box) { MathFormula.drawUpright(formula.display, in: $0, asPaths: true) }
        XCTAssertEqual(drawnInJob.bytes, drawnAlone.bytes, "the same outlines")
        // Forms only inside a job.
        let context = try XCTUnwrap(CGContext(data: nil, width: 4, height: 4, bitsPerComponent: 8, bytesPerRow: 16,
                                              space: CGColorSpaceCreateDeviceRGB(),
                                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        PrintedFormula.printsGlyphForms(into: context)
        XCTAssertNil(MTDisplay.glyphForms, "outside a job: no forms")
    }

    // MARK: - Through the page generator

    /// Every kind that holds a formula — a paragraph, a heading, a list item,
    /// a quote (boxed: its text in a form), an alert, a `$$` block, a
    /// definition — prints the formula as its own outlines on its
    /// placeholder: each placeholder's pixels are the formula's own drawing.
    func testEveryFormulaPrintsAsOutlinesOnItsPlaceholder() async throws {
        let inlines = [#"E = mc^2"#, #"\sqrt[3]{x+1}"#, #"\frac{a_1}{b_2}"#, #"\alpha^2 + \beta^2"#, #"e^{i\pi}"#,
                       #"\Delta x \geq \frac{\hbar}{2}"#]
        let display = #"\sum_{k=1}^{n} k^2 = \frac{n(n+1)(2n+1)}{6}"#
        let markdown = """
            Energy $\(inlines[0])$ in prose.

            ## Root $\(inlines[1])$ in a heading

            - An item with $\(inlines[2])$ in it

            > A quote holding $\(inlines[3])$ inline.

            > [!NOTE]
            > An alert with $\(inlines[4])$ inside.

            $$\(display)$$

            Term
            : A definition with $\(inlines[5])$.
            """
        let options = options()
        let data = try await export(markdown, options)
        let page = try XCTUnwrap(try pages(data).first)
        var found = placeholders(page)
        XCTAssertGreaterThanOrEqual(found.count, inlines.count + 1)
        let renderer = MarkdownRenderer(theme: options.theme)
        let sizes: [CGFloat] = [14, 12, 13] + (1...6).map { renderer.headerFontSize(level: $0) }
        var printed: [(String, MathFormula.Typeset, CGRect)] = []
        for latex in inlines {
            // The size it printed at: the text's, or a heading's.
            var placed: (MathFormula.Typeset, CGRect)?
            for size in sizes where placed == nil {
                let typeset = try inline(latex, fontSize: size)
                if let rect = take(typeset.size, from: &found) { placed = (typeset, rect) }
            }
            guard let placed else {
                XCTFail("\(latex): no placeholder of its size")
                continue
            }
            printed.append((latex, placed.0, placed.1))
        }
        let block = try XCTUnwrap(options.palette.displayFormula(display, column: PrintableMath.columnWidth))
        let rect = try XCTUnwrap(take(PrintedFormula.blockSize(block.layout, box: block.box), from: &found),
                                 "the display formula's placeholder")
        printed.append((display, block.layout, rect))
        for (latex, typeset, rect) in printed {
            let own = try ownDrawing(typeset, in: rect)
            XCTAssertGreaterThan(ink(own), 40, "\(latex): draws")
            XCTAssertLessThan(differing(try raster(page, rect), own), 0.02, "\(latex): its own outlines, in place")
        }
        XCTAssertEqual(found, [], "no other picture")
    }

    /// A formula drawn smaller than it was typeset — a `$$` block scaled to
    /// the column, an alert's scaled to its body, a long formula fitted into
    /// a table cell — prints as its own outlines where its image was:
    /// SwiftUI draws a picture on whole points (198.1 pt wide is drawn 198),
    /// so the formula fills the placeholder's drawn rect, as the image did,
    /// and is never left out for not having its exact size.
    func testAScaledFormulaPrintsWhereItsImageWas() async throws {
        let wide = (1...14).map { "\\frac{a_{\($0)}}{b}" }.joined(separator: " + ")
        let cell = #"\sum_{k=1}^{n} k^{2} = \frac{n(n+1)(2n+1)}{6}"#
        let markdown = """
            $$\(wide)$$

            | A | B | C | D |
            |---|---|---|---|
            | $\(cell)$ | b | c | d |

            > [!TIP]
            > $$\(wide)$$
            """
        let options = options()
        let data = try await export(markdown, options)
        let page = try XCTUnwrap(try pages(data).first)
        let found = placeholders(page)
        XCTAssertEqual(found.count, 3)
        guard found.count == 3 else { return }
        let palette = options.palette
        let display = try XCTUnwrap(palette.displayFormula(wide, column: PrintableMath.columnWidth)?.layout)
        let alert = palette.formulaAlert(.tip)
        let quoted = try XCTUnwrap(palette.displayFormula(wide, ground: alert, column:
            PrintableQuotedFormula.bodyWidth(level: 0))?.layout)
        let typesets = [display, try inline(cell), quoted]
        for ((typeset, rect), label) in zip(zip(typesets, found), ["display", "table cell", "alert"]) {
            XCTAssertLessThan(rect.width, typeset.size.width - 1, "\(label): drawn smaller (else this proves less)")
            let own = try ownDrawing(typeset, in: rect)
            XCTAssertGreaterThan(ink(own), 100, "\(label): draws")
            XCTAssertLessThan(differing(try raster(page, rect), own), 0.02, "\(label): its own outlines, in place")
        }
    }

    /// A block's own pictures — emoji beside the formulas, one of exactly a
    /// formula's size (18 x 18 pt) and drawn before it — are never taken for
    /// a formula's placeholder: a placeholder is CLEAR (nothing of it
    /// shows), a block's picture is not (`PrintedPictures.Picture.isClear`).
    /// Paired by size alone, the formula was drawn over the emoji.
    func testABlocksOwnPicturesAreNeverTakenForAFormula() async throws {
        let twin = #"\tilde{X}^{n}_{1}"#
        let data = try await export("😀 then $\(twin)$ and 😀 and $x^{2}$ 😀 end.", options())
        let page = try XCTUnwrap(try pages(data).first)
        let pictures = PrintedPictures.pictures(on: page)
        XCTAssertEqual(pictures.count, 5)
        let clear = pictures.filter(\.isClear).sorted { $0.rect.minX < $1.rect.minX }
        XCTAssertEqual(clear.count, 2, "the two formulas, not the three emoji")
        let typesets = [try inline(twin), try inline("x^{2}")]
        let emoji = pictures.filter { !$0.isClear }
        XCTAssertTrue(emoji.contains { abs($0.rect.width - typesets[0].size.width) < 1
            && abs($0.rect.height - typesets[0].size.height) < 1 }, "an emoji of the formula's size (else this proves less)")
        for (typeset, picture) in zip(typesets, clear) {
            XCTAssertLessThan(differing(try raster(page, picture.rect), try ownDrawing(typeset, in: picture.rect)), 0.02,
                              "the formula on its placeholder")
        }
        for picture in emoji {
            XCTAssertGreaterThan(ink(try raster(page, picture.rect)), 100, "the emoji drawn")
        }
    }

    /// Formulas of ONE size in a table's cells each print in their own cell:
    /// SwiftUI lays the cells out in an order of its own, so a formula is
    /// known by when SwiftUI draws its placeholder, never by when it was laid
    /// out (paired by size in layout order, two equal-sized formulas swapped
    /// cells).
    func testATablesFormulasOfOneSizePrintEachInItsCell() async throws {
        let squares = (11...22).map { "\($0)^{2} = \($0 * $0)" }
        let rows = stride(from: 0, to: squares.count, by: 3).map { start in
            "| " + squares[start..<(start + 3)].map { "$\($0)$" }.joined(separator: " | ") + " |"
        }
        let data = try await export("| A | B | C |\n|---|---|---|\n" + rows.joined(separator: "\n"), options())
        let page = try XCTUnwrap(try pages(data).first)
        let found = placeholders(page)
        XCTAssertEqual(found.count, squares.count)
        XCTAssertEqual(Set(found.map { "\($0.width)x\($0.height)" }).count, 1, "all of one size (else this proves less)")
        for (rect, latex) in zip(found, squares) {
            let own = try ownDrawing(try inline(latex), in: rect)
            XCTAssertLessThan(differing(try raster(page, rect), own), 0.02, "\(latex) in its own cell")
        }
    }

    /// A paragraph taller than a page, a tall formula in every sentence: its
    /// formulas are found once, when it is measured, and every page draws
    /// its slice of the block with the formulas over it. Every formula
    /// prints ONCE, whole, as its own outlines, on the page that shows its
    /// line — the lines at each page's end and start included: never cut
    /// (a placeholder is ink to the line cuts), never lost at a page end,
    /// never twice.
    func testFormulasOnLinesAtAPageCutPrintOnceEachWhole() async throws {
        let count = 150
        let sentences = (1...count).map { "Line \($0) holds $\\dfrac{a_{\($0 % 10)}}{\\dfrac{b}{c}}$ in it." }
        let data = try await export(sentences.joined(separator: " "), options())
        let printed = try pages(data)
        XCTAssertGreaterThan(printed.count, 2, "one block over three pages or more")
        // A page draws the whole block, clipped to its slice: every
        // placeholder is in its content stream, and only those of its slice
        // show. A formula shows whole or not at all — never a part.
        var k = 0
        for (index, page) in printed.enumerated() {
            let media = page.getBoxRect(.mediaBox)
            for rect in placeholders(page) where rect.intersects(media) {
                let shown = ink(try raster(page, rect))
                guard shown > 0 else { continue }
                k += 1
                let own = try ownDrawing(try inline("\\dfrac{a_{\(k % 10)}}{\\dfrac{b}{c}}"), in: rect)
                XCTAssertGreaterThan(Double(shown), Double(ink(own)) * 0.95, "page \(index + 1), formula \(k): whole")
                XCTAssertLessThan(differing(try raster(page, rect), own), 0.02, "formula \(k): its own outlines")
            }
            // Nothing outside the page's slice: above and below its column
            // the page is blank.
            for band in [CGRect(x: 0, y: media.maxY - 30, width: media.width, height: 30),
                         CGRect(x: 0, y: 0, width: media.width, height: 30)] {
                XCTAssertEqual(ink(try raster(page, band)), 0, "page \(index + 1): nothing in its margin")
            }
        }
        XCTAssertEqual(k, count, "every formula once, in order")
    }

    /// Colours by role, in the standard look and a theme: a formula takes
    /// the palette's formula ink; one that is link text the theme's link
    /// colour; an alert's and a table header's the formula ink by the colour
    /// rule on their grounds.
    func testEachFormulaTakesItsRolesColour() async throws {
        for (label, theme) in [("standard", nil as MarkdownTheme?), ("Nord", nord)] {
            let options = options(theme)
            let palette = options.palette
            let data = try await export("""
                Plain $x^2$ here and a [$y^2$ link](https://example.com/y).

                > [!WARNING]
                > Careful with $z^2$.

                | $h^2$ |
                |---|
                | $c^2$ |
                """, options)
            let page = try XCTUnwrap(try pages(data).first)
            let found = placeholders(page)
            XCTAssertEqual(found.count, 5, label)
            guard found.count == 5 else { continue }
            let paper = palette.formulaPage, alert = palette.formulaAlert(.warning)
            let header = palette.formulaTableHeader
            let roles: [(String, NSColor, NSColor)] = [
                ("plain", palette.mathText, paper),
                ("link text", palette.nsColor(options.theme.linkColor), paper),
                ("alert", MathColorRule.formulaInk(palette.mathText, on: alert), alert),
                ("header cell", MathColorRule.formulaInk(palette.mathText, on: header), header),
                ("body cell", palette.mathText, paper),
            ]
            for ((role, ink, ground), rect) in zip(roles, found) {
                assertColour(inkColour(try raster(page, rect, background: ground), background: ground),
                             is: ink, "\(label): \(role)")
            }
        }
    }

    /// A formula that is link text: drawn in the theme's link colour (as in
    /// the window), inside its link's annotation — and the link's words keep
    /// the underline `Text` draws under them.
    func testAFormulaInLinkTextKeepsItsLinkColourAndLink() async throws {
        for theme in [nil, nord] as [MarkdownTheme?] {
            let options = options(theme)
            let data = try await export("See [$x^2$ squared](https://example.com/f) here.", options)
            let pdf = try XCTUnwrap(PDFDocument(data: data))
            let page = try XCTUnwrap(try pages(data).first)
            let rect = try XCTUnwrap(placeholders(page).first)
            let links = try XCTUnwrap(pdf.page(at: 0)?.annotations.filter { $0.type == "Link" })
            XCTAssertEqual(links.count, 1)
            let link = try XCTUnwrap(links.first)
            XCTAssertEqual(link.url?.absoluteString, "https://example.com/f")
            XCTAssertTrue(link.bounds.insetBy(dx: -0.5, dy: -0.5).contains(rect), "the formula is in its link")
            let ground = options.palette.formulaPage
            let linkInk = options.palette.nsColor(options.theme.linkColor)
            assertColour(inkColour(try raster(page, rect, background: ground), background: ground),
                         is: linkInk, "the formula in the link's colour")
            // The words' underline: a row of the link's colour across
            // "squared", just under its baseline.
            let word = try XCTUnwrap(pdf.findString("squared", withOptions: []).first)
            let box = word.bounds(for: try XCTUnwrap(pdf.page(at: 0)))
            let below = CGRect(x: box.minX + 2, y: box.minY - 2, width: box.width - 4, height: 6)
            XCTAssertGreaterThan(fullRows(try raster(page, below, background: ground), of: linkInk), 0,
                                 "the link's words are underlined")
        }
    }

    /// A formula that is link text is underlined as the link's words are
    /// on paper: SwiftUI `Text` underlines no image, so the
    /// page draws the line under the formula (`PrintedFormula.LinkUnderline`).
    /// Pinned on the printed ink, in the standard look, Auto (light) and
    /// Nord: under the formula the underline takes exactly the rows of the
    /// words' underline beside it (same position and thickness, measured
    /// at 4 px/pt, never hard-coded), in their colour and no darker, and
    /// joins them with no gap; where no linked word stands beside it on its
    /// line it ends at the formula (first in the link, last, alone, at the
    /// start of a wrapped line). In a heading, a table cell and a note. A
    /// formula outside a link gets none. Release printed a gap the formula's
    /// width. These formulas' ink stays clear of the words' line
    /// (`UnderlineLook.words`, the rule's first look: x and v
    /// as the window centres them; x² sits low enough to be cut at its feet,
    /// `testAPrintedCutUnderlineHasAGapAtTheInk`; a formula deeper than the
    /// text: `…WhereTheWindowUnderlinesIt`; y, whose tail the page's line
    /// would cross where the window's does not: `testAPrintedLinkLineNeverTouchesAFormulasGlyphs`.)
    func testAFormulaInLinkTextIsUnderlinedLikeItsWords() async throws {
        let cases: [(word: String, before: Bool, after: Bool)] = [
            ("onto", true, true), ("Euler", true, true), ("starts", false, true), ("ends", true, false),
            ("more", false, false), ("cell", true, true), ("remark", true, true),
        ]
        let markdown = """
            # Head [onto $x$ link](https://e.com/1)

            Between: [Euler s $v$ function](https://e.com/2) here.

            First: [$v$ starts it](https://e.com/3) here.

            Last: [it ends with $v$](https://e.com/4) here.

            Only: [$x$](https://e.com/5) and [more](https://e.com/6) here.

            Plain formula $w^2$ not in a link.

            | [cell $x$ link](https://e.com/8) | b |
            |---|---|
            | x | y |

            Claim[^1].

            [^1]: A [remark $v$ link](https://e.com/9) here.
            """
        let auto = MarkdownTheme.theme(named: ThemeName.auto, colorScheme: .light)
        let previousLooks = PrintedFormula.LinkUnderline.looksRecordedForTesting
        defer { PrintedFormula.LinkUnderline.looksRecordedForTesting = previousLooks }
        for (label, theme) in [("standard", nil as MarkdownTheme?), ("Auto light", auto), ("Nord", nord)] {
            let options = options(theme)
            PrintedFormula.LinkUnderline.looksRecordedForTesting = []
            let data = try await export(markdown, options)
            let looks = (PrintedFormula.LinkUnderline.looksRecordedForTesting ?? []).map(\.look)
            PrintedFormula.LinkUnderline.looksRecordedForTesting = previousLooks
            XCTAssertFalse(looks.isEmpty, label)
            XCTAssertTrue(looks.allSatisfy { $0 == .words }, "\(label): the words' line, whole: \(looks)")
            let pdf = try XCTUnwrap(PDFDocument(data: data))
            let pages = try pages(data)
            for (word, before, after) in cases {
                let selection = try XCTUnwrap(pdf.findString(word, withOptions: [.literal]).first, "\(label): \(word)")
                let pdfPage = try XCTUnwrap(selection.pages.first)
                let page = pages[pdf.index(for: pdfPage)]
                let box = selection.bounds(for: pdfPage)
                // The formula of that line: the placeholder beside the word.
                let rect = try XCTUnwrap(placeholders(page).filter {
                    $0.minY < box.maxY && $0.maxY > box.minY
                }.min { abs($0.midX - box.midX) < abs($1.midX - box.midX) }, "\(label): \(word)'s formula")
                try assertUnderlined(page, formula: rect, beside: box, before: before, after: after,
                                     options: options, "\(label): \(word)")
            }
            // A formula outside a link: no line under it, of any colour.
            let plain = try XCTUnwrap(pdf.findString("Plain", withOptions: [.literal]).first)
            let plainPage = try XCTUnwrap(plain.pages.first)
            let plainBox = plain.bounds(for: plainPage)
            let page = pages[pdf.index(for: plainPage)]
            let formula = try XCTUnwrap(placeholders(page).first { $0.minY < plainBox.maxY && $0.maxY > plainBox.minY })
            let ground = options.palette.formulaPage
            let under = try raster(page, underlineStrip(of: plainBox, from: formula.minX + 1, to: formula.maxX - 1),
                                   background: ground)
            XCTAssertEqual(underlineRows(under, of: ground, matching: false), [],
                           "\(label): no underline under a formula outside a link")
        }
    }

    /// In right-to-left link text the words before a formula stand on its
    /// RIGHT, the words after it on its LEFT: its line joins the link's
    /// words on the side they stand and ends with the formula where the
    /// link ends or starts (`LinkUnderline.rightToLeft`), as a left-to-right
    /// link's does, mirrored — `Text` stops a right-to-left run's line short
    /// at its LEFT end, so the formula's reaches that much further toward the
    /// words before it. A formula ending the link (in an item), starting it
    /// and inside it (Hebrew paragraphs). Release took the logically earlier words
    /// for the left side: a formula ending a Hebrew link left about a point
    /// of gap toward the link's words. Formulas with no
    /// ink under the baseline: a tail that crosses the words' line (y²) is
    /// cut around on paper as in the window (`LinkUnderline.plan`).
    func testARightToLeftLinkFormulaIsUnderlinedTowardItsWords() async throws {
        let cases: [(markdown: String, rightOfWord: Bool, before: Bool, after: Bool)] = [
            ("- [שלום $x^2$](https://e.com/1) עוד", false, false, true),
            ("טקסט [$w^2$ שלום](https://e.com/2) עוד.", true, true, false),
            ("טקסט [שלום $z^2$ עולם](https://e.com/3) עוד.", false, true, true),
        ]
        let options = options()
        for (markdown, rightOfWord, before, after) in cases {
            let data = try await export(markdown + "\n", options)
            let pdf = try XCTUnwrap(PDFDocument(data: data))
            let pdfPage = try XCTUnwrap(pdf.page(at: 0))
            let page = try XCTUnwrap(try pages(data).first)
            // The link's word "שלום": its characters' boxes (a selection of
            // each; PDFKit's find reads a right-to-left run in its own order).
            let text = try XCTUnwrap(pdfPage.string) as NSString
            let found = [text.range(of: "שלום"), text.range(of: "םולש")].first { $0.location != NSNotFound }
                ?? NSRange(location: NSNotFound, length: 0)
            XCTAssertNotEqual(found.location, NSNotFound, markdown)
            let box = (found.location..<NSMaxRange(found)).compactMap {
                pdfPage.selection(for: NSRange(location: $0, length: 1))?.bounds(for: pdfPage)
            }.reduce(CGRect.null) { $0.union($1) }
            let rect = try XCTUnwrap(placeholders(page).first, "\(markdown): the formula")
            XCTAssertTrue(rightOfWord ? rect.minX > box.maxX - 1 : rect.maxX < box.minX + 1,
                          "\(markdown): the formula where the reading puts it")
            try assertUnderlined(page, formula: rect, beside: box, before: before, after: after, rightToLeft: true,
                                 options: options, markdown)
        }
        // y² inside a Hebrew link: its tail crosses the words'
        // rows, on paper as in the window (`.wordsCut`): the words' line
        // (not the formula's own: `ownUnderInkRecordedForTesting` empty), cut
        // at the tail — a gap in its columns, at least half kept, no pixel
        // beside its ink.
        let tail = "טקסט [שלום $y^2$ עולם](https://e.com/4) עוד."
        XCTAssertEqual(try windowLooks(tail), [.wordsCut], "y²: the window cuts the words' line at its tail")
        let previous = (PrintedFormula.LinkUnderline.looksRecordedForTesting, PrintedFormula.LinkUnderline.ownUnderInkRecordedForTesting)
        PrintedFormula.LinkUnderline.looksRecordedForTesting = []
        PrintedFormula.LinkUnderline.ownUnderInkRecordedForTesting = []
        defer {
            PrintedFormula.LinkUnderline.looksRecordedForTesting = previous.0
            PrintedFormula.LinkUnderline.ownUnderInkRecordedForTesting = previous.1
        }
        let printed = try await printedLines(tail, options: options)
        let line = try XCTUnwrap(printed.first, "y²: the formula")
        XCTAssertEqual(PrintedFormula.LinkUnderline.looksRecordedForTesting?.map(\.look), [.wordsCut],
                       "y²: the page's look is the window's")
        XCTAssertEqual(PrintedFormula.LinkUnderline.ownUnderInkRecordedForTesting?.count, 0, "y²: on the words' rows")
        XCTAssertGreaterThanOrEqual(line.underlined * 2, line.columns, "y²: at least half kept")
        XCTAssertLessThan(line.underlined, line.columns, "y²: cut at its tail")
        XCTAssertEqual(line.touching, 0, "y²: no pixel beside its ink")
    }

    /// Where the link's words read against the formula's direction, the join
    /// is decided by the direction of the RUN of text beside the formula
    /// (`LinkUnderline.Reading.runBefore` / `.runAfter`): `Text` stops a
    /// run's line short at the run's END. " hello" in a Hebrew item (the
    /// formula right to left, the run on its left left to right) ends at its
    /// right, facing the formula; "שלום " in an English item (the formula
    /// left to right, the space after the word left to right with its text)
    /// too, and its word's boxes fall short (looked for an em further). The
    /// joins have no gap; the formula's other end is as its own direction
    /// gives. Before: half a point of gap in the first, a whole
    /// point in the second (decided by the formula's direction). The
    /// mirror, "- hello [$x^2$ שלום](u) world.", had no gap and has none.
    func testALinkFormulaJoinsWordsThatReadAgainstIt() async throws {
        let cases: [(markdown: String, word: String, before: Bool, after: Bool, rightToLeft: Bool)] = [
            ("- שלום [$x^2$ hello](https://e.com/5) עוד.", "hello", true, false, true),
            ("- hello [שלום $x^2$](https://e.com/6) world.", "שלום", true, false, false),
            ("- hello [$x^2$ שלום](https://e.com/9) world.", "שלום", false, true, false),
        ]
        let options = options()
        for (markdown, word, before, after, rightToLeft) in cases {
            let data = try await export(markdown + "\n", options)
            let pdf = try XCTUnwrap(PDFDocument(data: data))
            let pdfPage = try XCTUnwrap(pdf.page(at: 0))
            let page = try XCTUnwrap(try pages(data).first)
            // The link's word: its characters' boxes (PDFKit's find reads a
            // right-to-left run in its own order).
            let text = try XCTUnwrap(pdfPage.string) as NSString
            let found = [text.range(of: word), text.range(of: String(word.reversed()))]
                .first { $0.location != NSNotFound } ?? NSRange(location: NSNotFound, length: 0)
            XCTAssertNotEqual(found.location, NSNotFound, markdown)
            let box = (found.location..<NSMaxRange(found)).compactMap {
                pdfPage.selection(for: NSRange(location: $0, length: 1))?.bounds(for: pdfPage)
            }.reduce(CGRect.null) { $0.union($1) }
            let rect = try XCTUnwrap(placeholders(page).first, "\(markdown): the formula")
            XCTAssertTrue(before ? rect.minX > box.maxX - 1 : rect.maxX < box.minX + 1,
                          "\(markdown): the word on the side it joins")
            try assertUnderlined(page, formula: rect, beside: box, before: before, after: after,
                                 rightToLeft: rightToLeft, options: options, markdown)
        }
    }

    /// A link's underline on paper is ONE unbroken line per visual run:
    /// two formulas with a space between them join each
    /// other — the formula beside a formula counts as a word does
    /// (`LinkUnderline.rect`) — left to right, in a Hebrew item and in a
    /// Hebrew paragraph: they left a point of gap at each side of the space
    /// (0.87 pt right to left); a formula beside Arabic-Indic digits joins
    /// them by the digits' RESOLVED direction (a run of digits lays out left
    /// to right, `Reading.runBefore` / `.runAfter`): it left a half-point
    /// notch. Across the named span every column of the underline's rows is
    /// in its colour (4 px/pt, the page's grid). Digits after a formula in an
    /// English link never had a gap and have none. x² and z²: y²
    /// has a tail across the words' line, cut around on paper as in the
    /// window (`testThePrintedSpaceBetweenTwoLinkedFormulasIsUnderlinedOnTheirLine`).
    func testALinksUnderlineRunsUnbrokenAcrossFormulasAndDigits() async throws {
        // The span, from the formulas' rects left to right.
        let between: ([CGRect]) -> ClosedRange<CGFloat> = { ($0[0].minX + 1.5)...($0[1].maxX - 1.5) }
        let cases: [(markdown: String, formulas: Int, span: ([CGRect]) -> ClosedRange<CGFloat>)] = [
            ("hello [$x^2$ $z^2$](https://e.com/a) world.", 2, between),
            ("- שלום [$x^2$ $z^2$](https://e.com/b) עוד.", 2, between),
            ("שלום [$x^2$ $z^2$](https://e.com/c) עוד.", 2, between),
            // The digits left of the formula (a right-to-left paragraph).
            ("שלום [$x^2$١٢](https://e.com/d) עוד.", 1, { ($0[0].minX - 3)...($0[0].maxX - 1.5) }),
            ("hello [$x^2$١٢](https://e.com/e) world.", 1, { ($0[0].minX + 1)...($0[0].maxX + 3) }),
        ]
        let options = options()
        for (markdown, count, span) in cases {
            let data = try await export(markdown + "\n", options)
            let page = try XCTUnwrap(try pages(data).first)
            let rects = placeholders(page).sorted { $0.minX < $1.minX }
            XCTAssertEqual(rects.count, count, "\(markdown): the formulas")
            guard rects.count == count else { continue }
            // The underline's rows: under the formula that sits highest
            // (a formula hanging below the baseline would be lower), filled in
            // the link's colour.
            let reference = try XCTUnwrap(rects.max { $0.minY < $1.minY })
            let ground = options.palette.formulaPage
            let y0 = (reference.minY - 3).rounded(.down), y1 = (reference.minY + 0.5).rounded(.up)
            func band(_ x0: CGFloat, _ x1: CGFloat) throws -> Raster {
                try raster(page, CGRect(x: x0, y: y0, width: x1 - x0, height: y1 - y0), background: ground)
            }
            let under = try band(reference.minX + 1, reference.maxX - 1.5)
            let rows = underlineRows(under, of: options.palette.nsColor(options.theme.linkColor), matching: true)
            XCTAssertFalse(rows.isEmpty, "\(markdown): the formula is underlined")
            guard let colour = rowColour(under, rows: rows) else { continue }
            let wanted = span(rects), start = wanted.lowerBound.rounded(.down)
            let strip = try band(start, wanted.upperBound.rounded(.up))
            // Loops with typed steps: as chained closures this is more than
            // the compiler of Xcode 16 (CI) type-checks in its time limit.
            var cover: [CGFloat] = []
            for x in 0..<strip.width {
                let left: CGFloat = start + CGFloat(x) / 4
                let right: CGFloat = start + CGFloat(x + 1) / 4
                guard left >= wanted.lowerBound, right <= wanted.upperBound else { continue }
                var inColour: Int = 0
                for row in rows {
                    let p = strip.pixel(x, row)
                    let red: CGFloat = abs(p.r - colour.r)
                    let green: CGFloat = abs(p.g - colour.g)
                    let blue: CGFloat = abs(p.b - colour.b)
                    if max(red, green, blue) < 0.1 { inColour += 1 }
                }
                cover.append(CGFloat(inColour) / CGFloat(rows.count))
            }
            XCTAssertGreaterThan(cover.count, 40, "\(markdown): the span measured")
            var gaps: [CGFloat] = []
            for (index, share) in cover.enumerated() where share < 0.99 {
                gaps.append(start + CGFloat(index) / 4)
            }
            XCTAssertTrue(gaps.isEmpty, "\(markdown): unbroken from \(wanted.lowerBound) to \(wanted.upperBound); "
                          + "gaps at \(gaps)")
        }
    }

    /// On every line after a hard break that holds a linked formula, the
    /// formula stands among its link's words on paper where the window puts
    /// it, in every text kind (the hard-break pin,
    /// `RightToLeftPrintedItemTests
    /// .testEveryHardBreakLineOfEveryTextKindPrintsInTheWindowsDirection`,
    /// compares only the full stop's side on a link's line — PDFKit's box of
    /// a Hebrew letter in a `Text` that holds a link is not that glyph's).
    /// Measured from the formula: how far its link's words reach on its left
    /// and on its right, as a share — in the window from the layout (each
    /// letter's glyph), on paper from the raster (the columns of the
    /// formula's own ink colour across the middle of its line, the words'
    /// x-height under no underline, reached from the formula's edge through
    /// gaps no wider than a space). Equal within 0.08: a line read the other
    /// way moves the formula from one end to the other, or between words of
    /// clearly different lengths.
    func testALinkLinesFormulaStandsAmongItsWordsAsInTheWindow() async throws {
        let kinds: [(kind: String, make: (String) -> String)] = [
            ("paragraph", { "\($0)\n" }), ("quote", { "> \($0)\n" }), ("alert", { "> [!NOTE]\n> \($0)\n" }),
            ("heading", { "## \($0)\n" }), ("cell", { "| a |\n|---|\n| \($0) |\n" }),
            ("note", { "Text[^1].\n\n[^1]: \($0)\n" }), ("definition", { "Term\n: \($0)\n" }),
        ]
        // The share left of the formula the window draws: 1 (it ends a
        // right-to-left line on its right), about 3/4 and 1/4 (between a
        // short and a long word), 0 (it starts a left-to-right line).
        let lines = [
            "hello<br>[$y^2$ שלום עולמות.](https://e.com/1)",
            "hello<br>[שלום $y^2$ עולמות טובות.](https://e.com/2)",
            "שלום<br>[hello $y^2$ wonderful world.](https://e.com/3)",
            "שלום עולם.<br>[$y^2$ hello world.](https://e.com/4)",
        ]
        let theme = MarkdownTheme.cached(for: .light)
        let options = options()
        for (kind, make) in kinds {
            for line in lines {
                let markdown = make(line)
                let label = "\(kind): \(line)"
                let blocks = MarkdownBlockParser(theme: theme, fontScale: 1).parse(markdown)
                let measured = BlockHeightMeasurer.measure(blocks: blocks, theme: theme, fontScale: 1,
                                                           contentWidth: PrintedListTests.column, math: .swiftMath)
                let block = try XCTUnwrap(blocks.last, label)
                let string = try XCTUnwrap(measured.converted[block.id] ?? measured.tables[block.id]?.string, label)
                let window = try XCTUnwrap(windowShareLeft(string, width: PrintedListTests.column), "\(label): window")
                let data = try await export(markdown, options)
                let page = try XCTUnwrap(try pages(data).first)
                let rect = try XCTUnwrap(placeholders(page).first, "\(label): the formula printed")
                let paper = try XCTUnwrap(try paperShareLeft(page, formula: rect, options: options), "\(label): paper")
                XCTAssertEqual(paper, window, accuracy: 0.08, "\(label): the words' share left of the formula")
            }
        }
    }

    /// The share of a linked formula's words' reach LEFT of it on its line,
    /// in the window's layout of `string` (`DrawnLines.laidOut`): from the
    /// formula's edge to the farthest letter of the link on each side.
    private func windowShareLeft(_ string: NSAttributedString, width: CGFloat) -> CGFloat? {
        let view = DrawnLines.laidOut(string, width: width)
        guard let manager = view.layoutManager, let container = view.textContainer else { return nil }
        let text = string.string as NSString
        let attachment = text.range(of: "\u{FFFC}")
        guard attachment.location != NSNotFound else { return nil }
        let formulaGlyph = manager.glyphIndexForCharacter(at: attachment.location)
        let line = manager.lineFragmentRect(forGlyphAt: formulaGlyph, effectiveRange: nil)
        // A glyph's x from the layout (its origin on the line): the bounding
        // rect of one glyph in a right-to-left run is not where it is drawn.
        let formulaMinX = manager.location(forGlyphAt: formulaGlyph).x + line.minX
        let formulaMaxX = formulaMinX + manager.attachmentSize(forGlyphAt: formulaGlyph).width
        var leftmost = formulaMinX, rightmost = formulaMaxX
        for index in 0..<text.length where index != attachment.location {
            guard string.attribute(.link, at: index, effectiveRange: nil) != nil,
                  Character(UnicodeScalar(text.character(at: index)) ?? " ").isLetter else { continue }
            let glyphs = manager.glyphRange(forCharacterRange: NSRange(location: index, length: 1),
                                            actualCharacterRange: nil)
            guard glyphs.length > 0,
                  manager.lineFragmentRect(forGlyphAt: glyphs.location, effectiveRange: nil) == line else { continue }
            let width = manager.boundingRect(forGlyphRange: glyphs, in: container).width
            let x = manager.location(forGlyphAt: glyphs.location).x + line.minX
            if x + width / 2 < (formulaMinX + formulaMaxX) / 2 {
                leftmost = min(leftmost, x)
            } else {
                rightmost = max(rightmost, x + width)
            }
        }
        let left = formulaMinX - leftmost, right = rightmost - formulaMaxX
        return left + right > 0 ? left / (left + right) : nil
    }

    /// The same share on a printed page: the columns of the formula's ink
    /// colour across three points about the middle of its rect (its line's
    /// x-height), reached from the formula's edge through gaps no wider than
    /// a space (an alert's bar or a cell's rule is farther), the formula's
    /// own columns left out.
    private func paperShareLeft(_ page: CGPDFPage, formula rect: CGRect, options: ExportOptions) throws -> CGFloat? {
        let ground = options.palette.formulaPage
        guard let ink = inkColour(try raster(page, rect, background: ground), background: ground) else { return nil }
        let media = page.getBoxRect(.mediaBox)
        let band = CGRect(x: media.minX, y: (rect.midY - 1.5).rounded(.down), width: media.width, height: 3)
        let strip = try raster(page, band, background: ground)
        let inked = (0..<strip.width).map { x in
            (0..<strip.height).contains { y in
                let p = strip.pixel(x, y)
                return max(abs(p.r - ink.r), abs(p.g - ink.g), abs(p.b - ink.b)) < 0.25
            }
        }
        func x(_ column: Int) -> CGFloat { band.minX + CGFloat(column) / 4 }
        let gap = Int((max(6, rect.height * 0.55) * 4).rounded())
        // Outward from the formula's edges (the first columns wholly outside
        // its rect), while the next ink is near: the farthest inked column.
        func reach(from start: Int, step: Int) -> Int? {
            var last: Int?, column = start
            while column >= 0, column < inked.count, abs(column - (last ?? start)) <= gap {
                if inked[column] { last = column }
                column += step
            }
            return last
        }
        let first = Int(((rect.minX - band.minX) * 4).rounded(.down)) - 1
        let end = Int(((rect.maxX - band.minX) * 4).rounded(.up))
        let left = reach(from: first, step: -1).map { rect.minX - x($0) } ?? 0
        let right = reach(from: end, step: 1).map { x($0 + 1) - rect.maxX } ?? 0
        return left + right > 0 ? left / (left + right) : nil
    }

    /// WHICH line a linked formula is underlined with on paper is the
    /// window's (rule D): the
    /// window's own code on its own layout of the same paragraph in Compact
    /// decides (`windowLooks`), the page records its own choice
    /// (`looksRecordedForTesting`), and they are the same — ϕ(n) and y²
    /// beside words, a fraction and a sum with limits on a one-line
    /// paragraph and with a line after it, p_q alone in a table cell beside
    /// a linked word in the next cell (its line holds no text: a cell's end
    /// is none). And the printed line is there (rule A): in the colour of
    /// the link's words, under at least half of the formula's columns;
    /// where its look is its own line, under its ink, never among its rows
    /// (`printedTakesTextRows`). Standard and Nord.
    func testALinkFormulaIsUnderlinedWhereTheWindowUnderlinesIt() async throws {
        let cases: [(markdown: String, latex: String, word: String)] = [
            ("Phi: [Euler s $\\phi(n)$ function](https://e.com/1) here.", "\\phi(n)", "Euler"),
            ("Ysq: [the $y^2$ value](https://e.com/2) here.", "y^2", "value"),
            ("Deep: [the ratio $\\frac{a}{b}$ link](https://e.com/3) here.", "\\frac{a}{b}", "ratio"),
            ("Sum: [the sum $\\sum_{i=1}^{n} i$ link](https://e.com/4) here.", "\\sum_{i=1}^{n} i", "sum"),
            ("Sum: [the sum $\\sum_{i=1}^{n} i$ link](https://e.com/4) here.\\\nAnd a next line.",
             "\\sum_{i=1}^{n} i", "sum"),
            ("Line 0 [sum $\\sum_{k=0}^{n} k$ end](https://e.com/0) more.", "\\sum_{k=0}^{n} k", "sum"),
            ("| [$p_q$](https://e.com/c) | [beside](https://e.com/d) |\n|---|---|\n| a | b |", "p_q", "beside"),
        ]
        let previousLooks = PrintedFormula.LinkUnderline.looksRecordedForTesting
        defer { PrintedFormula.LinkUnderline.looksRecordedForTesting = previousLooks }
        for (markdown, latex, word) in cases {
            let window = try XCTUnwrap(try windowLooks(markdown).first, "\(latex): the window's look")
            for theme in [nil, nord] as [MarkdownTheme?] {
                let label = "\(latex) \(theme?.name ?? "standard")"
                let options = options(theme)
                PrintedFormula.LinkUnderline.looksRecordedForTesting = []
                let data = try await export(markdown, options)
                let printed = Set((PrintedFormula.LinkUnderline.looksRecordedForTesting ?? [])
                    .filter { $0.formula == latex }.map { "\($0.look)" })
                PrintedFormula.LinkUnderline.looksRecordedForTesting = previousLooks
                XCTAssertEqual(printed, ["\(window)"], "\(label): print chooses as the window")
                let pdf = try XCTUnwrap(PDFDocument(data: data))
                let page = try XCTUnwrap(try pages(data).first)
                let box = try XCTUnwrap(pdf.findString(word, withOptions: [.literal]).first)
                    .bounds(for: try XCTUnwrap(pdf.page(at: 0)))
                let rect = try XCTUnwrap(placeholders(page).first)
                XCTAssertGreaterThanOrEqual(try underlinedShare(page, formula: rect, latex: latex, beside: box,
                                                                options: options, label), 0.5,
                                            "\(label): a line under half of it at least")
                if window == .own {
                    XCTAssertEqual(try printedTakesTextRows(page, formula: rect, latex: latex, beside: box,
                                                            options: options, label), false, "\(label): under its own ink")
                }
            }
        }
    }

    /// A fraction beside a deeper sum with limits, both link text: on paper
    /// as in the window (`UnderlineLook.own`: the sum's box gives the line
    /// its room), the fraction's underline lies just under ITS OWN ink —
    /// within a point under its last ink row — never at the bottom of the
    /// line the sum sets (where it floated under the fraction). Standard and
    /// Nord.
    func testALinkFormulaIsUnderlinedUnderItsOwnInkOnPaper() async throws {
        let markdown = "Both: [the ratio $\\frac{a}{b}$ and $\\sum_{i=1}^{n} i$ link](https://e.com/5) here."
        XCTAssertEqual(try windowLooks(markdown).first, .own, "the window: under its own ink")
        for theme in [nil, nord] as [MarkdownTheme?] {
            let options = options(theme)
            let data = try await export(markdown, options)
            let pdf = try XCTUnwrap(PDFDocument(data: data))
            let page = try XCTUnwrap(try pages(data).first)
            let box = try XCTUnwrap(pdf.findString("ratio", withOptions: [.literal]).first)
                .bounds(for: try XCTUnwrap(pdf.page(at: 0)))
            let fraction = try XCTUnwrap(placeholders(page).min { $0.minX < $1.minX })
            XCTAssertEqual(try printedTakesTextRows(page, formula: fraction, latex: "\\frac{a}{b}", beside: box,
                                                    options: options, "a fraction beside a sum"),
                           false, "under its own ink")
        }
    }

    /// On paper a link's line never touches a formula's glyphs: where
    /// the words' line, or the
    /// release's, would cross the formula's ink on the page and a cut around
    /// it keeps less than half, the page draws the formula's own line under
    /// its ink (`PrintedFormula.LinkUnderline.plan`, `clear`; the page has no
    /// clip, the room is there). Before, the line ran through them: f's tail
    /// and g's bowl ("hello [$f_g$](u) world.": 29 pixels beside ink at
    /// 4 px/pt), p's descender, y's tail. The window keeps its look (its row
    /// clips the line; p_n² beside words keeps the words' line,
    /// `release(words: true, cut: false)`): for these formulas the page
    /// draws another line than the window (`ownUnderInkRecordedForTesting`),
    /// and only for them. Every formula of the case is underlined, and no
    /// pixel of its line has the formula's ink beside it (`printedLines`).
    func testAPrintedLinkLineNeverTouchesAFormulasGlyphs() async throws {
        let cases: [(markdown: String, formulas: [String])] = [
            ("hello [$f_g$](https://e.com/1) world.", ["f_g"]),
            ("hello [the $f_g$ link](https://e.com/2) world.", ["f_g"]),
            ("hello [$p_n^2$](https://e.com/3) world.", ["p_n^2"]),
            ("hello [$p_n^2$ $f_g$](https://e.com/4) world.", ["p_n^2", "f_g"]),
            ("words before\\\nA [link $p_n^2$ here](https://e.com/5) and", ["p_n^2"]),
            ("- [link $p_n^2$ here](https://e.com/6)\n- next item gjpq", ["p_n^2"]),
            ("> [!NOTE]\n> A [link $p_n^2$ here](https://e.com/7) and more", ["p_n^2"]),
            ("###### [link $p_n^2$ here](https://e.com/8)", ["p_n^2"]),
            ("Gap: [a link $p_n^2$ here](https://e.com/9) and more.", ["p_n^2"]),
            ("Between: [Euler s $y$ function](https://e.com/10) here.", ["y"]),
            ("First: [$y$ starts it](https://e.com/11) here.", ["y"]),
            ("Last: [it ends with $y$](https://e.com/12) here.", ["y"]),
        ]
        XCTAssertEqual(try windowLooks(cases[8].markdown), [.release(words: true, cut: false)],
                       "the window keeps the words' line beside p_n²")
        let previousOwn = PrintedFormula.LinkUnderline.ownUnderInkRecordedForTesting
        defer { PrintedFormula.LinkUnderline.ownUnderInkRecordedForTesting = previousOwn }
        let options = options()
        for (markdown, formulas) in cases {
            PrintedFormula.LinkUnderline.ownUnderInkRecordedForTesting = []
            let lines = try await printedLines(markdown, options: options)
            XCTAssertEqual(PrintedFormula.LinkUnderline.ownUnderInkRecordedForTesting?.map(\.formula), formulas,
                           "\(markdown): the page's own line under the formula's ink")
            XCTAssertEqual(lines.count, formulas.count, "\(markdown): its formulas")
            for (index, line) in lines.enumerated() {
                XCTAssertGreaterThan(line.underlined * 2, line.columns, "\(markdown) #\(index): underlined")
                XCTAssertEqual(line.touching, 0, "\(markdown) #\(index): no pixel of its line beside its ink")
            }
        }
    }

    /// A chosen body face prints line by line at the window's pitch
    /// while a formula is drawn on its own baseline, so a tall one
    /// reaches into the next line. Its link's line is never drawn on that
    /// line's words where the release's line is not (the page's guard reads
    /// the next lines' character boxes): under 1/√2 and x_{i_{j_k}} the own
    /// line struck "below" on the line under them; the release's line leaves
    /// it bare. A line pixel: off the page's ground where the same page
    /// printed without the link is ground (`printedLines`' measure), in the
    /// rows of the word's letters.
    func testAPrintedLinkedFormulasLineStaysOffTheNextLinesWords() async throws {
        let family = "Times New Roman"
        guard NSFontManager.shared.availableFontFamilies.contains(family) else { throw XCTSkip("no \(family)") }
        var options = ExportOptions.standard(fonts: DocumentFonts(body: family, code: ""))
        options.outline = true
        options.links = true
        options.pageNumbers = false
        options.title = "Formulas"
        let ground = options.palette.formulaPage.usingColorSpace(.sRGB) ?? options.palette.formulaPage
        func off(_ p: (r: CGFloat, g: CGFloat, b: CGFloat)) -> CGFloat {
            max(abs(p.r - ground.redComponent), abs(p.g - ground.greenComponent), abs(p.b - ground.blueComponent))
        }
        for formula in [#"\frac{1}{\sqrt{2}}"#, #"x_{i_{j_k}}"#] {
            let linkedData = try await export("A [link $\(formula)$ here](https://e.com/n) and\\\nwords below gjpqy here",
                                              options)
            let unlinkedData = try await export("A link $\(formula)$ here and\\\nwords below gjpqy here", options)
            let pdf = try XCTUnwrap(PDFDocument(data: linkedData))
            let word = try XCTUnwrap(pdf.findString("below", withOptions: [.literal]).first)
                .bounds(for: try XCTUnwrap(pdf.page(at: 0)))
            let linked = try XCTUnwrap(try pages(linkedData).first)
            let unlinked = try XCTUnwrap(try pages(unlinkedData).first)
            XCTAssertEqual(placeholders(linked), placeholders(unlinked), "\(formula): the formula prints at one place")
            let printed = try XCTUnwrap(placeholders(linked).first, "\(formula): printed")
            let a = try raster(linked, word, background: ground)
            let b = try raster(unlinked, word, background: ground)
            // The word's letters: the rows of its ink in the columns the
            // formula does not cover (its box reaches far above them).
            let free = (0..<b.width).filter { x in
                let point = word.minX + (CGFloat(x) + 0.5) / 4
                return point < printed.minX - 1 || point > printed.maxX + 1
            }
            let letters = (0..<b.height).filter { y in free.contains { off(b.pixel($0, y)) > 0.1 } }
            guard let top = letters.min(), let bottom = letters.max() else {
                XCTFail("\(formula): the word's letters")
                continue
            }
            let struck = (top...bottom).reduce(0) { sum, y in
                sum + (0..<a.width).filter { off(a.pixel($0, y)) > 0.25 && off(b.pixel($0, y)) <= 0.1 }.count
            }
            XCTAssertEqual(struck, 0, "\(formula): no pixel of its line on \"below\" under it")
        }
    }

    /// On paper too, a link holding a tall fraction (Σ over ∏, each with
    /// limits) is underlined under the formula, never through it: no pixel
    /// of its line in the formula's inner columns between the fraction bar
    /// and the middle of the denominator (the bar: the row of the formula's
    /// ink, printed without the link, that covers most of its width, at least
    /// seven tenths; the denominator's foot: its lowest ink). A line pixel:
    /// off the page's ground where the page printed without the link is
    /// ground (`printedLines`' measure). In a sentence and on a last line;
    /// the system face, Palatino, Times New Roman and Helvetica Neue.
    func testAPrintedTallFractionsLineIsNeverThroughIt() async throws {
        let fraction = #"\frac{\sum_{i=1}^{n} x_i}{\prod_{j=1}^{m} y_j}"#
        let contexts = ["A [link $\(fraction)$ here](https://e.com/t) and",
                        "words before\\\nA [link $\(fraction)$ here](https://e.com/t) and"]
        let families = ["", "Palatino", "Times New Roman", "Helvetica Neue"]
            .filter { $0.isEmpty || NSFontManager.shared.availableFontFamilies.contains($0) }
        var checked = 0
        for family in families {
            var options = family.isEmpty ? self.options()
                : ExportOptions.standard(fonts: DocumentFonts(body: family, code: ""))
            options.outline = true
            options.links = true
            options.pageNumbers = false
            options.title = "Formulas"
            let ground = options.palette.formulaPage.usingColorSpace(.sRGB) ?? options.palette.formulaPage
            func off(_ p: (r: CGFloat, g: CGFloat, b: CGFloat)) -> CGFloat {
                max(abs(p.r - ground.redComponent), abs(p.g - ground.greenComponent), abs(p.b - ground.blueComponent))
            }
            for markdown in contexts {
                let label = "\(family.isEmpty ? "system" : family) \(markdown)"
                let unlinkedText = markdown.replacingOccurrences(of: "[link", with: "link")
                    .replacingOccurrences(of: "](https://e.com/t)", with: "")
                let linkedData = try await export(markdown, options)
                let unlinkedData = try await export(unlinkedText, options)
                let linked = try XCTUnwrap(try pages(linkedData).first, label)
                let unlinked = try XCTUnwrap(try pages(unlinkedData).first, label)
                XCTAssertEqual(placeholders(linked), placeholders(unlinked), "\(label): the formula prints at one place")
                let printed = try XCTUnwrap(placeholders(linked).first, "\(label): printed")
                // The formula and four points under it, at 4 px/pt.
                let area = CGRect(x: printed.minX, y: printed.minY - 4, width: printed.width, height: printed.height + 4)
                let a = try raster(linked, area, background: ground)
                let b = try raster(unlinked, area, background: ground)
                let columns = 2..<max(2, a.width - 2)
                let inked = (0..<b.height).map { y in columns.filter { off(b.pixel($0, y)) > 0.33 }.count }
                guard let widest = inked.max(), widest * 10 >= columns.count * 7,
                      let bar = inked.lastIndex(of: widest),
                      let foot = (0..<b.height).last(where: { y in columns.contains { off(b.pixel($0, y)) > 0.1 } })
                else {
                    XCTFail("\(label): the fraction's bar and foot")
                    continue
                }
                checked += 1
                let through = ((bar + 1)...max(bar + 1, (bar + foot) / 2)).filter { y in
                    columns.contains { off(a.pixel($0, y)) > 0.25 && off(b.pixel($0, y)) <= 0.1 }
                }
                XCTAssertEqual(through, [], "\(label): its line between the bar (row \(bar)) and the denominator's middle (foot \(foot))")
            }
        }
        XCTAssertGreaterThanOrEqual(checked, 2, "printed (the system face alone: 2)")
    }

    /// Rule H on paper, as in the window: no piece
    /// of a linked formula's line is left enclosed by its own ink
    /// (`printedLines`' `enclosed`) under Σ and ∏ with limits and ⋃ with a
    /// subscript, alone, in an item and on a last line, and at least half of
    /// each formula is underlined. The control: with the islands kept
    /// (`keepsIslandsForTesting`) the same pages hold enclosed pieces. The
    /// two lines once cut too eagerly print exactly as with
    /// the islands kept.
    func testNoPieceOfAPrintedLinkedFormulasLineIsEnclosedByItsInk() async throws {
        let formulas = [#"\sum_{i=1}^{n}"#, #"\bigcup_{i}"#, #"\prod_{i=1}^n"#]
        let contexts: [(name: String, make: (String) -> String)] = [
            ("alone", { "[$\($0)$](https://e.com/alone)" }),
            ("in an item", { "- [$\($0)$](https://e.com/item)" }),
            ("on a last line", { "words before\\\nA [link $\($0)$ here](https://e.com/last) and" }),
        ]
        let untouched = ["A long line of words before the formula goes on [link $a+b+c+d+e+f+g+h$ here](https://e.com/ww) and more",
                         "[words gypsy\\\n$a_{\\text{max}}$](https://e.com/wraphb)"]
        defer { FittingMathAttachment.keepsIslandsForTesting = false }
        let options = options()
        var keptEnclosed = 0
        for formula in formulas {
            for (context, make) in contexts {
                for islands in [false, true] {
                    FittingMathAttachment.keepsIslandsForTesting = islands
                    let lines = try await printedLines(make(formula), options: options)
                    XCTAssertEqual(lines.count, 1, "\(formula) \(context): its formula")
                    if islands {
                        keptEnclosed += lines.reduce(0) { $0 + $1.enclosed }
                        continue
                    }
                    for line in lines {
                        XCTAssertEqual(line.enclosed, 0, "\(formula) \(context): enclosed pieces")
                        XCTAssertGreaterThanOrEqual(line.underlined * 2, line.columns, "\(formula) \(context): underlined")
                    }
                }
            }
        }
        for markdown in untouched {
            // Their pictures: a_max's paragraph prints its formula 3 pt
            // elsewhere with the link taken out (`printedLines` compares).
            var pictures: [[UInt8]] = []
            for islands in [false, true] {
                FittingMathAttachment.keepsIslandsForTesting = islands
                let data = try await export(markdown, options)
                let page = try XCTUnwrap(try pages(data).first, markdown)
                let rects = placeholders(page)
                let union = try XCTUnwrap(rects.first.map { rects.reduce($0) { $0.union($1) } }, markdown)
                pictures.append(try raster(page, CGRect(x: union.minX - 1, y: union.minY - 8, width: union.width + 2,
                                                        height: union.height + 8)).bytes)
            }
            XCTAssertTrue(pictures.count == 2 && pictures[0] == pictures[1], "\(markdown): rule H took a piece of its line")
        }
        XCTAssertGreaterThan(keptEnclosed, 0, "control: with the islands kept, pieces inside the formulas' ink")
    }

    /// What page 1 of `markdown` draws under each of its formulas (reading
    /// order), at 4 px/pt, against the same document printed with its links
    /// taken out — the same ink at the same places, no line: the formula's
    /// columns (`columns`), those with a line pixel (`underlined`), and the
    /// line pixels with ink beside them, the four neighbours (`touching`). A
    /// line pixel: a quarter off the page's ground where the unlinked print
    /// is ground (a tenth), in a run of at least a point across (an edge
    /// antialiased in two colours is no line); ink: a tenth off the ground.
    /// `enclosed`: runs of lined columns at no edge of the formula's with
    /// ink within three pixels on each side, in the run's rows and one more
    /// each way (a piece inside a glyph).
    private func printedLines(_ markdown: String, options: ExportOptions) async throws
        -> [(columns: Int, underlined: Int, touching: Int, enclosed: Int)] {
        let link = try NSRegularExpression(pattern: #"\[((?:[^\[\]]|\[[^\]]*\])*)\]\([^)]*\)"#)
        let plain = link.stringByReplacingMatches(in: markdown, range: NSRange(markdown.startIndex..., in: markdown),
                                                  withTemplate: "$1")
        let linkedData = try await export(markdown, options)
        let unlinkedData = try await export(plain, options)
        let linked = try XCTUnwrap(try pages(linkedData).first, markdown)
        let unlinked = try XCTUnwrap(try pages(unlinkedData).first, plain)
        let rects = placeholders(linked)
        XCTAssertEqual(rects.count, placeholders(unlinked).count, "\(markdown): the same formulas unlinked")
        for (a, b) in zip(rects, placeholders(unlinked)) where abs(a.minX - b.minX) > 0.01 || abs(a.minY - b.minY) > 0.01 {
            XCTFail("\(markdown): a formula prints elsewhere unlinked (\(a) against \(b))")
        }
        let ground = options.palette.formulaPage.usingColorSpace(.sRGB) ?? options.palette.formulaPage
        func off(_ p: (r: CGFloat, g: CGFloat, b: CGFloat)) -> CGFloat {
            max(abs(p.r - ground.redComponent), abs(p.g - ground.greenComponent), abs(p.b - ground.blueComponent))
        }
        var found: [(columns: Int, underlined: Int, touching: Int, enclosed: Int)] = []
        for rect in rects {
            // A pixel more each side: the neighbours of its edge columns.
            let region = CGRect(x: rect.minX - 0.25, y: rect.minY - 8, width: rect.width + 0.5, height: rect.height + 8)
            let a = try raster(linked, region, background: ground)
            let b = try raster(unlinked, region, background: ground)
            func ink(_ x: Int, _ y: Int) -> Bool {
                x >= 0 && x < b.width && y >= 0 && y < b.height && off(b.pixel(x, y)) > 0.1
            }
            var line = [Bool](repeating: false, count: a.width * a.height)
            for y in 0..<a.height {
                var x = 0
                while x < a.width {
                    var end = x
                    while end < a.width, off(a.pixel(end, y)) > 0.25, off(b.pixel(end, y)) <= 0.1 { end += 1 }
                    if end - x >= 4 { for column in x..<end { line[y * a.width + column] = true } }
                    x = max(end, x + 1)
                }
            }
            let columns = 1..<max(1, a.width - 1)
            var underlined = 0, touching = 0, rowsOf: [Int: ClosedRange<Int>] = [:]
            for x in columns {
                if (0..<a.height).contains(where: { line[$0 * a.width + x] }) { underlined += 1 }
                for y in 0..<a.height where line[y * a.width + x] {
                    rowsOf[x] = rowsOf[x].map { min($0.lowerBound, y)...max($0.upperBound, y) } ?? y...y
                    if ink(x - 1, y) || ink(x + 1, y) || ink(x, y - 1) || ink(x, y + 1) { touching += 1 }
                }
            }
            var enclosed = 0, x = columns.lowerBound
            while x < columns.upperBound {
                guard rowsOf[x] != nil else { x += 1; continue }
                var end = x
                while end < columns.upperBound, rowsOf[end] != nil { end += 1 }
                let rows = (x..<end).compactMap { rowsOf[$0] }
                let ys = (rows.map(\.lowerBound).min()! - 1)...(rows.map(\.upperBound).max()! + 1)
                func inked(_ span: Range<Int>) -> Bool { span.contains { cx in ys.contains { ink(cx, $0) } } }
                if x > columns.lowerBound, end < columns.upperBound,
                   inked(max(columns.lowerBound, x - 3)..<x), inked(end..<min(columns.upperBound, end + 3)) {
                    enclosed += 1
                }
                x = end
            }
            found.append((columns.count, underlined, touching, enclosed))
        }
        return found
    }

    /// A formula the window underlines with its own line, lower than the
    /// words' (w², whose ink the window's centring lowers across the words'
    /// line, `.own`), stands higher on paper (`Inline.descent`): its own row
    /// there falls on the words' rows, and it is the words' line, joined to
    /// the link's words after it, in their rows and colour, ending with the
    /// formula where the link starts (`LinkUnderline.plan`) — it met them
    /// unjoined. Starting the link (its cut beside words on both sides keeps
    /// half: `.wordsCut`); right to left: `…TowardItsWords`.
    func testAnOwnLineOnTheWordsRowsOnPaperJoinsThem() async throws {
        let markdown = "Own: [$w^2$ starts it](https://e.com/w) here."
        let previousLooks = PrintedFormula.LinkUnderline.looksRecordedForTesting
        defer { PrintedFormula.LinkUnderline.looksRecordedForTesting = previousLooks }
        PrintedFormula.LinkUnderline.looksRecordedForTesting = []
        let options = options()
        let data = try await export(markdown, options)
        let looks = (PrintedFormula.LinkUnderline.looksRecordedForTesting ?? []).map(\.look)
        PrintedFormula.LinkUnderline.looksRecordedForTesting = previousLooks
        XCTAssertEqual(looks, [.own], "the window's look")
        XCTAssertEqual(try windowLooks(markdown), [.own], "the window's own look")
        let pdf = try XCTUnwrap(PDFDocument(data: data))
        let pdfPage = try XCTUnwrap(pdf.page(at: 0))
        let page = try XCTUnwrap(try pages(data).first)
        let rect = try XCTUnwrap(placeholders(page).first, "the formula")
        let box = try XCTUnwrap(pdf.findString("starts", withOptions: [.literal]).first, "the link's word").bounds(for: pdfPage)
        XCTAssertGreaterThan(box.minX, rect.maxX - 1, "the word after the formula")
        try assertUnderlined(page, formula: rect, beside: box, before: false, after: true, options: options,
                             "w² beside words")
    }

    /// The pieces of a line cut around a formula's ink on paper
    /// (`PrintedFormula.LinkUnderline.plan`): beside words, √x's ink (a
    /// descender-sized dip; ½ is deep and takes its own line)
    /// crosses the words' rows and its cut keeps more than half
    /// (`UnderlineLook.wordsCut`): the line lies at the words' height, in at
    /// least two pieces, none on its ink (its own drawing, at 4 px/pt), all
    /// together at least half of its width, and joins the words at both
    /// edges.
    @MainActor
    func testAPrintedCutUnderlineHasAGapAtTheInk() throws {
        let link = try linkUnderline("ab\u{FFFC}cd", formulaAt: 2, latex: "\\sqrt{x}")
        let typeset = try inline("\\sqrt{x}")
        let rect = CGRect(origin: CGPoint(x: 40, y: 50), size: typeset.size)
        let baseline = PrintedFormula.LinkUnderline.baseline(of: typeset, in: rect)
        let glyphs = [CGRect(x: rect.minX - 6, y: baseline, width: 5, height: 7),
                      CGRect(x: rect.maxX + 1, y: baseline, width: 5, height: 7)]
        let plan = link.plan(under: rect, of: typeset, among: [(typeset, rect)], glyphs: glyphs, height: 200)
        XCTAssertEqual(plan.look, .wordsCut)
        let pieces = plan.rects
        XCTAssertGreaterThanOrEqual(pieces.count, 2, "a gap: \(pieces)")
        XCTAssertEqual(Set(pieces.map(\.minY)).count, 1, "level")
        let ink = try printedInk(typeset, in: rect)
        for piece in pieces { XCTAssertFalse(ink.meets(piece), "clear of its ink: \(piece)") }
        let kept = pieces.reduce(0) { $0 + max(0, min($1.maxX, rect.maxX) - max($1.minX, rect.minX)) }
        XCTAssertGreaterThanOrEqual(kept * 2, rect.width, "at least half of it")
        XCTAssertLessThan(pieces.map(\.minX).min() ?? .infinity, rect.minX, "joins the words before")
        XCTAssertGreaterThan(pieces.map(\.maxX).max() ?? 0, rect.maxX, "joins the words after")
    }

    /// The next line's ink never chooses a printed formula's look, it only
    /// cuts pieces out of the chosen line (rule C), and never all of it
    /// (rule A) — but where the line would touch that ink while the
    /// release's line touches none, or touches less of it, which takes the
    /// release's line
    /// (`testAPrintedLineThatWouldTouchTheNextLineTakesTheReleasesWhereThatTouchesNothing`):
    /// x alone (its own line), planned with nothing below, then with a
    /// glyph's ink in that line's rows near its right edge — the same look,
    /// a gap at the glyph (half a point of air), at least half of its width
    /// kept; a glyph's ink over the whole line, its top just into the
    /// release's line (on the whole point under the formula's box): the same
    /// look, the release's line, whole (it lies on less of the glyph than
    /// the own line through it); a neighbour that only touches its end is
    /// not under it.
    @MainActor
    func testThePrintedNextLineOnlyCutsPieces() throws {
        let link = try linkUnderline("\u{FFFC}", formulaAt: 0, latex: "x")
        let typeset = try inline("x")
        let rect = CGRect(origin: CGPoint(x: 40, y: 50), size: typeset.size)
        func plan(_ glyphs: [CGRect]) -> (look: FittingMathAttachment.UnderlineLook, rects: [CGRect]) {
            let planned = link.plan(under: rect, of: typeset, among: [(typeset, rect)], glyphs: glyphs, height: 200)
            return (planned.look, planned.rects)
        }
        let free = plan([])
        XCTAssertEqual(free.look, .own, "alone: its own line")
        let line = try XCTUnwrap(free.rects.first, "nothing below: underlined")
        XCTAssertEqual(free.rects.count, 1, "nothing below: one line")
        // The next line's glyph reaching up into the line's rows (its top
        // under the formula's baseline: not text of its line).
        let glyph = CGRect(x: line.maxX - 2.5, y: line.minY - 2, width: 2, height: line.height + 2.1)
        let cut = plan([glyph])
        XCTAssertEqual(cut.look, free.look, "a glyph below never chooses the look")
        XCTAssertFalse(cut.rects.contains { $0.minX < glyph.maxX + 0.5 && $0.maxX > glyph.minX - 0.5 },
                       "a gap at the glyph: \(cut.rects)")
        let kept = cut.rects.reduce(0) { $0 + $1.width }
        XCTAssertGreaterThanOrEqual(kept * 2, line.width, "at least half of it")
        let wide = CGRect(x: line.minX - 1, y: line.minY - 2, width: line.width + 2, height: line.height + 2.1)
        let over = plan([wide])
        XCTAssertEqual(over.look, free.look, "a glyph below never chooses the look")
        let box = typeset.alignment.isEmpty ? CGRect(origin: .zero, size: typeset.size) : typeset.alignment
        let boxBottom = rect.minY + box.minY * rect.height / typeset.size.height
        let release = CGRect(x: rect.minX, y: 200 - (200 - boxBottom).rounded(.up) - 1, width: rect.width, height: 1)
        XCTAssertGreaterThan(release.minY, line.minY, "the release's line above the own line")
        XCTAssertLessThan(release.minY, wide.maxY, "the glyph reaches into the release's line")
        XCTAssertEqual(over.rects, [release], "no half kept: the release's line, on less of the glyph, whole")
        // (Its top in the line's rows, under the formula's baseline: the next
        // line's, not text beside the formula on its own line.)
        let beside = CGRect(x: rect.maxX + 0.1, y: line.minY - 6, width: 6, height: 6 + line.height)
        XCTAssertEqual(plan([beside]).rects, free.rects, "a neighbour that only touches its end is not under it")
    }

    /// Where a printed formula's own line would touch the next line's
    /// characters while the release's line touches no ink, the page draws
    /// the release's line: a line with air under the ink lay on the tops of
    /// the ascenders of a next line set close under the formula, where the
    /// release's line, under the formula's box, was clear. binom, Σ with a
    /// lower index and a root over a fraction, each before a hard break
    /// (alone or after words, the first whose own line the page plans), at
    /// 50 heights a fiftieth of a point apart (the release's line comes
    /// within a hair of the formula's foot at some: a root's foot 0.14 pt
    /// over it counted as touching it): planned with nothing below, then
    /// with an ascender's box whose top meets that line: the release's line
    /// (on the whole point under the formula's box) where it lies over the
    /// own line, off the formula's ink, taken for the root at some height,
    /// also where a letter rising into the own line's row only cuts that
    /// line in two, and where a hairline stroke beside the ascender comes
    /// within half an ink unit of the release's line (that line touches the
    /// next line less than the own line: never worse than the release); the
    /// own line's row where the two share it; then with a box reaching up to
    /// the release's line too: the own line's row (the next line only cuts
    /// pieces, rule C).
    @MainActor
    func testAPrintedLineThatWouldTouchTheNextLineTakesTheReleasesWhereThatTouchesNothing() throws {
        var looks: [String] = []
        var checked: [String] = []
        var taken: [String: Int] = [:]
        for latex in [#"\binom{n}{k}"#, #"\sum_i"#, #"\sqrt{\frac{a}{b}}"#] {
            let typeset = try inline(latex)
            // Alone or after words and before a hard break: the first whose page plan takes its own line.
            var found: (link: PrintedFormula.LinkUnderline, words: (CGRect) -> [CGRect])?
            for (string, offset, afterWords) in [("\u{FFFC}\u{2028}below", 0, false), ("ab\u{FFFC}\u{2028}cd", 2, true)]
            where found == nil {
                let words = { (rect: CGRect) -> [CGRect] in
                    afterWords ? [CGRect(x: rect.minX - 6, y: PrintedFormula.LinkUnderline.baseline(of: typeset, in: rect),
                                         width: 5, height: 7)] : []
                }
                let link = try linkUnderline(string, formulaAt: offset, latex: latex)
                let rect = CGRect(origin: CGPoint(x: 40, y: 50), size: typeset.size)
                let look = link.plan(under: rect, of: typeset, among: [(typeset, rect)], glyphs: words(rect), height: 200).look
                looks.append("\(latex) \(afterWords ? "after words" : "alone"): \(look)")
                if look == .own { found = (link, words) }
            }
            guard let (link, words) = found else { continue }
            checked.append(latex)
            for step in 0..<50 {
                let rect = CGRect(origin: CGPoint(x: 40, y: 50 + CGFloat(step) / 50), size: typeset.size)
                let label = "\(latex) at +\(step)/50 pt"
                func plan(_ glyphs: [CGRect]) -> (look: FittingMathAttachment.UnderlineLook, rects: [CGRect]) {
                    let planned = link.plan(under: rect, of: typeset, among: [(typeset, rect)], glyphs: words(rect) + glyphs,
                                            height: 200)
                    return (planned.look, planned.rects)
                }
                let free = plan([])
                XCTAssertEqual(free.look, .own, "\(label), nothing below: its own line")
                let own = try XCTUnwrap(free.rects.first, "\(label), nothing below: underlined")
                XCTAssertEqual(free.rects.count, 1, "\(label), nothing below: one line")
                // The release's line: on the whole point (from the block's top) under the formula's box.
                let box = typeset.alignment.isEmpty ? CGRect(origin: .zero, size: typeset.size) : typeset.alignment
                let boxBottom = rect.minY + box.minY * rect.height / typeset.size.height
                let release = CGRect(x: rect.minX, y: 200 - (200 - boxBottom).rounded(.up) - 1, width: rect.width, height: 1)
                let ascender = CGRect(x: rect.minX + rect.width * 0.3, y: own.minY - 7, width: rect.width * 0.4, height: 7)
                let landed = plan([ascender])
                XCTAssertEqual(landed.look, free.look, "\(label): the look stays")
                if release.minY > own.minY + 0.5 {
                    XCTAssertEqual(landed.rects, [release], "\(label): the release's line, over the own line \(own)")
                    // To a raster row: the drawing is read at 4 px/pt.
                    XCTAssertFalse(try printedInk(typeset, in: rect).meets(release.insetBy(dx: 0, dy: 0.25)),
                                   "\(label): the release's line off the formula's ink: \(release)")
                    taken[latex, default: 0] += 1
                    // A letter of the next line rising into the own line's row only: that line cut in two around it.
                    let letter = CGRect(x: rect.midX - 0.5, y: own.minY - 7, width: 1, height: 7.5)
                    XCTAssertEqual(plan([letter]).rects, [release], "\(label): cut around a letter below: the release's line")
                    // A hairline stroke of the next line reaching to within half an ink unit of the release's line:
                    // that line touches the next line, but less than the own line on the ascender.
                    let unit = 14 / CGFloat(FittingMathAttachment.EmInk.unitsPerEm) // the link's 14 pt
                    let stroke = CGRect(x: rect.minX + rect.width * 0.85, y: own.minY - 7, width: 0.5,
                                        height: release.minY - unit / 2 - (own.minY - 7))
                    XCTAssertEqual(plan([ascender, stroke]).rects, [release],
                                   "\(label): the release's line touches the next line less: the release's line")
                } else {
                    XCTAssertTrue(!landed.rects.isEmpty && landed.rects.allSatisfy { abs($0.minY - own.minY) < 0.01 },
                                  "\(label): the release's line in the own line's row: that row stays: \(landed.rects)")
                }
                let tall = CGRect(x: ascender.minX, y: ascender.minY, width: ascender.width, height: release.minY - ascender.minY)
                let kept = plan([tall])
                XCTAssertEqual(kept.look, free.look, "\(label): the look stays")
                XCTAssertFalse(kept.rects.isEmpty, "\(label): underlined")
                XCTAssertTrue(kept.rects.allSatisfy { abs($0.minY - own.minY) < 0.01 }, "\(label): the own line's row: \(kept.rects)")
            }
        }
        XCTAssertTrue(checked.contains(#"\sqrt{\frac{a}{b}}"#) && checked.count >= 2,
                      "the root and one more take their own line on the page: \(looks)")
        XCTAssertGreaterThan(taken[#"\sqrt{\frac{a}{b}}"#] ?? 0, 0, "the root's release line is taken at some height: \(taken)")
    }

    /// A linked formula printed over the next line's ascenders: in every
    /// installed face with its own Latin letters where the page finds the
    /// formula's own line on more of the next line's characters than the
    /// release's line (`landedOnNextLineRecordedForTesting`; a face that
    /// sets the next line close under the formula), its line lies on none of
    /// the next line's ink in the formula's columns (the same page with the
    /// link's text unlinked has no ink in the line's inner rows; the own line
    /// lay on the ascenders' tops in Papyrus and Malayalam Sangam MN); where
    /// the release's line touches no glyph box at all, a pixel of air lies
    /// between it and that ink at 8 px/pt and it ends above every glyph box
    /// there by an ink unit (to a pixel). [$\binom{n}{k}$](u) and
    /// [$\sum_i$](u), then a hard break and "below".
    func testALinkedFormulasPrintedLineStaysOffTheNextLinesAscenders() async throws {
        let latin = Array("HftnlHFTNL0123456789".utf16)
        let families = NSFontManager.shared.availableFontFamilies.sorted().filter { family in
            guard DocumentFonts.isInstalled(family) else { return false }
            var glyphs = [CGGlyph](repeating: 0, count: latin.count)
            return CTFontGetGlyphsForCharacters(DocumentFonts(body: family).appKit(size: BlockLayout.Spacing.bodySize)
                                                    as CTFont, latin, &glyphs, latin.count)
        }
        defer { PrintedFormula.LinkUnderline.landedOnNextLineRecordedForTesting = nil }
        let unit = BlockLayout.Spacing.bodySize / CGFloat(FittingMathAttachment.EmInk.unitsPerEm)
        var checked = 0
        var compared = 0
        var lineHighBoxes = 0
        var unreadable: Set<String> = []
        for family in families {
            let options = ExportOptions.standard(fonts: DocumentFonts(body: family))
            for latex in [#"\binom{n}{k}"#, #"\sum_i"#] {
                PrintedFormula.LinkUnderline.landedOnNextLineRecordedForTesting = []
                let data = try await export("A [link $\(latex)$ here](https://e.com/p) and\\\nwords below here", options)
                guard let landed = PrintedFormula.LinkUnderline.landedOnNextLineRecordedForTesting, !landed.isEmpty
                else { continue }
                let label = "\(family) \(latex)"
                let page = try XCTUnwrap(try pages(data).first, label)
                let text = try XCTUnwrap(PDFDocument(data: data)?.page(at: 0), label)
                let formula = try XCTUnwrap(placeholders(page).first, label)
                let string = (text.string ?? "") as NSString
                let below = string.range(of: "below")
                // A symbol face whose glyphs PDFKit reads back as private-use
                // characters (Webdings, printed line by line for its formula
                // since 1.18: its page's text is "A link here and" and
                // U+F077 U+F06F ...) has no "below" in the page's text: its
                // next line is not found, not looked at. Only that face is
                // skipped: a page whose text holds no private-use character
                // and still lacks the next line's words lost or split them,
                // which is a failure, never a skip.
                guard below.location != NSNotFound else {
                    let pageText = string as String
                    if pageText.unicodeScalars.contains(where: { (0xE000...0xF8FF).contains($0.value) }) {
                        unreadable.insert(family)
                    } else {
                        XCTFail("\(label): the next line's words are not in the page's text: \(pageText.debugDescription)")
                    }
                    continue
                }
                let word: [CGRect] = (below.location..<NSMaxRange(below)).map { text.characterBounds(at: $0) }
                    .filter { !$0.isEmpty }
                // The next line's ink is placed by PDFKit's character boxes, which must be the glyphs' own
                // (as high as each letter's ink: macOS 27, where the "e", "o" and "w" of "below" are far lower
                // than the face's size). Where PDFKit makes them a line high instead (macOS 15 on CI: 15.5 pt
                // for Times New Roman, 12.8 pt for the face Apple Symbols falls back to, their top above the
                // formula's foot) they place no ink: not looked at. The page's body text is 12 pt: every
                // letter's box nearly that high, or all five on one foot at one height above a capital's.
                let uniform: Bool = word.allSatisfy { abs($0.minY - word[0].minY) < 0.01 && abs($0.height - word[0].height) < 0.01 }
                if !word.isEmpty, word.allSatisfy({ $0.height >= 11.5 }) || (uniform && word[0].height >= 10.5) {
                    lineHighBoxes += 1
                    continue
                }
                let boxes = word.filter { $0.maxX > formula.minX && $0.minX < formula.maxX }
                let top = try XCTUnwrap(boxes.map(\.maxY).max(), "\(label): the next line under the formula")
                // The formula's columns from under the next line's tops to its box: the line is the lowest
                // row inked across nine tenths of them; then the rows down to the next ink.
                let region = CGRect(x: formula.minX, y: top - 1, width: formula.width, height: formula.minY + 1 - (top - 1))
                let raster = try self.raster(region, scale: 8, background: options.palette.formulaPage) { $0.drawPDFPage(page) }
                var line: Int?
                var next: Int?
                for y in 0..<raster.height {
                    let inked = (0..<raster.width).filter { x in
                        let p = raster.pixel(x, y)
                        return max(1 - p.r, 1 - p.g, 1 - p.b) > 0.3
                    }.count
                    if inked * 10 >= raster.width * 9 { line = y; next = nil } else if line != nil, next == nil, inked > 0 { next = y }
                }
                let lineRow = try XCTUnwrap(line, "\(label): a line across the formula above the next line")
                let nextRow = try XCTUnwrap(next, "\(label): the next line's ink under it; line row \(lineRow) of "
                                            + "\(raster.height), region \(region), formula \(formula), the word's boxes \(word)")
                // The same page unlinked: no ink in the line's inner rows (a point is 8 rows; its edge rows left
                // out). A symbol face whose unlinked words take another width moves the formula: not compared.
                let plainData = try await export("A link $\(latex)$ here and\\\nwords below here", options)
                let plain = try XCTUnwrap(try pages(plainData).first, label)
                let plainFormula = try XCTUnwrap(placeholders(plain).first, label)
                if abs(plainFormula.minX - formula.minX) < 0.01, abs(plainFormula.minY - formula.minY) < 0.01 {
                    let unlinked = try self.raster(region, scale: 8, background: options.palette.formulaPage) {
                        $0.drawPDFPage(plain)
                    }
                    let onInk = (max(0, lineRow - 4)..<lineRow).reduce(0) { sum, y in
                        sum + (0..<unlinked.width).filter { x in
                            let p = unlinked.pixel(x, y)
                            return max(1 - p.r, 1 - p.g, 1 - p.b) > 0.3
                        }.count
                    }
                    // For a failure's message: the inked pixels of each row, linked / unlinked, top row first.
                    func rows() -> String {
                        var parts: [String] = []
                        for y in 0..<raster.height {
                            var linked: Int = 0
                            var bare: Int = 0
                            for x in 0..<raster.width {
                                let p = raster.pixel(x, y)
                                if max(1 - p.r, 1 - p.g, 1 - p.b) > 0.3 { linked += 1 }
                                let q = unlinked.pixel(x, y)
                                if max(1 - q.r, 1 - q.g, 1 - q.b) > 0.3 { bare += 1 }
                            }
                            parts.append("\(y):\(linked)/\(bare)")
                        }
                        return parts.joined(separator: " ")
                    }
                    XCTAssertEqual(onInk, 0, "\(label): the line on none of the next line's ink; line row \(lineRow), "
                                   + "next ink row \(String(describing: next)), \(raster.width) columns, region \(region), "
                                   + "boxes' top \(top), formula \(formula), boxes \(boxes), landed \(landed), rows \(rows())")
                    compared += 1
                }
                guard landed.contains(where: \.releaseTouchesNothing) else { checked += 1; continue }
                XCTAssertGreaterThan(nextRow - lineRow, 1,
                                     "\(label): a pixel of air between the line and the next line's ink")
                let lineY: CGFloat = region.maxY - CGFloat(lineRow) / 8
                XCTAssertGreaterThan(lineY, top + unit,
                                     "\(label): the line above the next line's glyph boxes by an ink unit (to a pixel); "
                                     + "line at \(lineY), boxes' top \(top), formula \(formula), boxes \(boxes), "
                                     + "next ink row \(nextRow) of \(raster.height), landed \(landed)")
                checked += 1
            }
        }
        let skipped = "\(unreadable.count) faces skipped, their text read back as private-use characters"
            + (unreadable.isEmpty ? "" : ": " + unreadable.sorted().joined(separator: ", "))
        guard checked > 0 else {
            throw XCTSkip((lineHighBoxes > 0
                ? "PDFKit's character boxes are a line high on this system (\(lineHighBoxes) pages): they do not place the next line's ink"
                : "no installed face sets the next line close under a linked formula") + " (\(skipped))")
        }
        XCTAssertGreaterThan(compared, 0, "a page compared with its unlinked twin (\(checked) checked; \(skipped))")
    }

    /// A printed formula's look does not depend on where it falls on the
    /// page (rule C): a fraction, a sum with limits, a limit and y_{j_k},
    /// each alone, at 50 heights a fiftieth of a point apart — one look
    /// each, a line under at least half of its width at every height; where
    /// the look is its own line, under its INK (its own
    /// drawing at 4 px/pt), never among its rows, within a point and a half
    /// of its lowest ink; where it is its own line tight (½ alone,
    /// no room under its ink for air), one line across its whole width right
    /// under its ink's foot — touching it at most, never over it, within a
    /// point and a half of it.
    @MainActor
    func testAPrintedFormulasLookIsTheSameAtEveryHeight() throws {
        var tight = 0
        for latex in ["\\frac{a}{b}", "\\sum_{i=1}^{n} i", "\\lim_{x\\to 0} f", "y_{j_k}", "\\frac12"] {
            let link = try linkUnderline("\u{FFFC}", formulaAt: 0, latex: latex)
            let typeset = try inline(latex)
            var looks = Set<String>()
            for step in 0..<50 {
                let label = "\(latex) +\(step)/50 pt"
                let rect = CGRect(origin: CGPoint(x: 40, y: 50 + CGFloat(step) / 50), size: typeset.size)
                let plan = link.plan(under: rect, of: typeset, among: [(typeset, rect)], glyphs: [], height: 200)
                looks.insert("\(plan.look)")
                let kept = plan.rects.reduce(0) { $0 + max(0, min($1.maxX, rect.maxX) - max($1.minX, rect.minX)) }
                XCTAssertGreaterThanOrEqual(kept * 2, rect.width, "\(label): a line under half of it at least")
                if plan.look == .ownTight {
                    tight += 1
                    let ink = try printedInk(typeset, in: rect)
                    XCTAssertEqual(plan.rects.count, 1, "\(label): one line")
                    guard let line = plan.rects.first else { continue }
                    XCTAssertEqual(line.minX, rect.minX, accuracy: 0.01, "\(label): from its left edge")
                    XCTAssertEqual(line.maxX, rect.maxX, accuracy: 0.01, "\(label): to its right edge")
                    XCTAssertLessThanOrEqual(line.maxY, ink.bottom + 0.25, "\(label): under its ink's foot, never over it")
                    XCTAssertGreaterThan(line.maxY, ink.bottom - 1.5, "\(label): right under its ink's foot")
                }
                guard plan.look == .own, let line = plan.rects.first else { continue }
                let ink = try printedInk(typeset, in: rect)
                XCTAssertFalse(ink.meets(line), "\(label): no ink in its rows")
                XCTAssertLessThanOrEqual(line.maxY, ink.bottom + 0.0001, "\(label): under its ink")
                XCTAssertGreaterThan(line.maxY, ink.bottom - 1.5, "\(label): just under its ink")
            }
            XCTAssertEqual(looks.count, 1, "\(latex): one look at every height, not \(looks.sorted())")
        }
        XCTAssertGreaterThan(tight, 0, "½ alone: its own line, tight")
    }

    /// The link underline of the formula at `offset` of `string` (its whole
    /// run underlined, in the link's colour, 14 pt), with its source.
    private func linkUnderline(_ string: String, formulaAt offset: Int, latex: String) throws
        -> PrintedFormula.LinkUnderline {
        var text = AttributedString(string)
        text.swiftUI.underlineStyle = .single
        text.swiftUI.foregroundColor = .blue
        text.appKit.font = NSFont.systemFont(ofSize: 14)
        let start = text.index(text.startIndex, offsetByCharacters: offset)
        let end = text.index(afterCharacter: start)
        var link = try XCTUnwrap(PrintedFormula.LinkUnderline(run: try XCTUnwrap(text.runs.first), in: text,
                                                              from: start, to: end, palette: options().palette))
        link.formula = latex
        return link
    }

    /// `typeset`'s own drawing filling `rect` (y up), at 4 px/pt: whether
    /// its ink meets a rect, and the bottom of its ink (y up).
    private func printedInk(_ typeset: MathFormula.Typeset, in rect: CGRect) throws
        -> (meets: (CGRect) -> Bool, bottom: CGFloat) {
        let region = rect.insetBy(dx: -4, dy: -4)
        let own = try raster(region) { context in
            context.translateBy(x: rect.minX, y: rect.minY)
            context.scaleBy(x: rect.width / typeset.size.width, y: rect.height / typeset.size.height)
            MathFormula.drawUpright(typeset.display, in: context)
        }
        func inked(_ x: Int, _ y: Int) -> Bool { let p = own.pixel(x, y); return min(p.r, p.g, p.b) < 0.75 }
        // Raster rows run down from the region's top.
        let lowest = (0..<own.height).last { y in (0..<own.width).contains { inked($0, y) } }
        let bottom = lowest.map { region.maxY - CGFloat($0 + 1) / 4 } ?? rect.minY
        return ({ piece in
            let x0 = max(0, Int(((piece.minX - region.minX) * 4).rounded(.down)))
            let x1 = min(own.width, Int(((piece.maxX - region.minX) * 4).rounded(.up)))
            let y0 = max(0, Int(((region.maxY - piece.maxY) * 4).rounded(.down)))
            let y1 = min(own.height, Int(((region.maxY - piece.minY) * 4).rounded(.up)))
            return (y0..<max(y0, y1)).contains { y in (x0..<max(x0, x1)).contains { inked($0, y) } }
        }, bottom)
    }

    /// The window's look for each linked formula of `markdown`'s first
    /// block, by the window's code in Compact (paper's spacing): its
    /// converter with the real engine, laid out by TextKit, asked as
    /// `drawLinkUnderlines` asks.
    private func windowLooks(_ markdown: String) throws -> [FittingMathAttachment.UnderlineLook] {
        let theme = MarkdownTheme.theme(named: ThemeName.auto, colorScheme: .light).withSpacing(.compact)
        let blocks = MarkdownBlockParser(theme: theme, fontScale: 1).parse(markdown)
        let raw = BlockHeightMeasurer.measure(blocks: blocks, theme: theme, fontScale: 1, contentWidth: 600, math: nil)
        let measured = BlockHeightMeasurer.measureMathRows(raw.mathPendingRows, in: raw, blocks: blocks, theme: theme,
                                                           fontScale: 1, contentWidth: 600, math: .swiftMath)
        let id = try XCTUnwrap(blocks.first).id
        let string = try XCTUnwrap(measured.converted[id] ?? measured.tables[id]?.string, markdown)
        let storage = NSTextStorage(attributedString: string)
        let layoutManager = NSLayoutManager()
        let container = NSTextContainer(size: NSSize(width: 600, height: CGFloat.greatestFiniteMagnitude))
        layoutManager.addTextContainer(container)
        storage.addLayoutManager(layoutManager)
        layoutManager.ensureLayout(for: container)
        return FittingMathAttachment.linkUnderlineLooks(of: layoutManager, at: .zero).map(\.look)
    }

    /// The share of `formula`'s columns (at 4 px/pt; a point and a half of
    /// its right edge, a point of its left left out: the words' line may
    /// join there) holding a pixel in the colour of the link's words in
    /// `box` (same line) that its own drawing has no ink near (two pixels):
    /// how much of its width the printed underline covers.
    private func underlinedShare(_ page: CGPDFPage, formula rect: CGRect, latex: String, beside box: CGRect,
                                 options: ExportOptions, _ label: String) throws -> Double {
        let ground = options.palette.formulaPage
        let ink = try XCTUnwrap(inkColour(try raster(page, box, background: ground), background: ground), label)
        let y0 = (min(rect.minY, box.minY) - 3).rounded(.down), y1 = (box.minY + box.height * 0.15).rounded(.up)
        let region = CGRect(x: rect.minX + 1, y: y0, width: rect.width - 2.5, height: y1 - y0)
        let printed = try raster(page, region, background: ground)
        let typeset = try inline(latex)
        let own = try raster(region) { context in
            context.translateBy(x: rect.minX, y: rect.minY)
            context.scaleBy(x: rect.width / typeset.size.width, y: rect.height / typeset.size.height)
            MathFormula.drawUpright(typeset.display, in: context)
        }
        func inked(_ x: Int, _ y: Int) -> Bool {
            (max(0, x - 1)...min(own.width - 1, x + 1)).contains { x in
                (max(0, y - 1)...min(own.height - 1, y + 1)).contains { y in
                    let p = own.pixel(x, y); return min(p.r, p.g, p.b) < 0.9
                }
            }
        }
        let covered = (0..<printed.width).filter { x in
            (0..<printed.height).contains { y in
                guard !inked(x, y) else { return false }
                let p = printed.pixel(x, y)
                return max(abs(p.r - ink.r), abs(p.g - ink.g), abs(p.b - ink.b)) < 0.15
            }
        }.count
        return Double(covered) / Double(max(printed.width, 1))
    }

    /// Which side the printed underline under `formula` took: true = the
    /// words' rows (those of the linked words in `box`, on its line), false =
    /// under its own ink — then checked: no underline row among the
    /// formula's rows of ink (its own drawing over the same pixels), the
    /// first one within a point and a quarter under its last. Nil when there
    /// is none.
    private func printedTakesTextRows(_ page: CGPDFPage, formula rect: CGRect, latex: String, beside box: CGRect,
                                      options: ExportOptions, _ label: String, allowsNone: Bool = false) throws -> Bool? {
        let ground = options.palette.formulaPage
        // From 3 pt under the lowest of them to just under the words'
        // baseline (a sixth of the box up): a fraction's rule lies above it.
        let y0 = (min(rect.minY, box.minY) - 3).rounded(.down), y1 = (box.minY + box.height * 0.15).rounded(.up)
        func region(_ x0: CGFloat, _ x1: CGFloat) -> CGRect { CGRect(x: x0, y: y0, width: x1 - x0, height: y1 - y0) }
        let ink = try XCTUnwrap(inkColour(try raster(page, box, background: ground), background: ground), label)
        let words = underlineRows(try raster(page, region(box.minX + 1, box.maxX - 1), background: ground),
                                  of: ink, matching: true)
        XCTAssertFalse(words.isEmpty, "\(label): the words are underlined")
        let columns = region(rect.minX + 1, rect.maxX - 1.5)
        let under = underlineRows(try raster(page, columns, background: ground), of: ink, matching: true)
        if !allowsNone { XCTAssertFalse(under.isEmpty, "\(label): the formula is underlined") }
        guard !under.isEmpty, !words.isEmpty else { return nil }
        if under == words { return true }
        let typeset = try inline(latex)
        let own = try raster(columns) { context in
            context.translateBy(x: rect.minX, y: rect.minY)
            context.scaleBy(x: rect.width / typeset.size.width, y: rect.height / typeset.size.height)
            MathFormula.drawUpright(typeset.display, in: context)
        }
        let inkRows = (0..<own.height).filter { y in
            (0..<own.width).contains { x in let p = own.pixel(x, y); return min(p.r, p.g, p.b) < 0.75 }
        }
        XCTAssertTrue(Set(inkRows).isDisjoint(with: under), "\(label): no underline among the formula's ink rows")
        if let last = inkRows.max(), let first = under.min() {
            XCTAssertGreaterThan(first, last, "\(label): under the formula")
            // The whole-point row a quarter point or more under its ink:
            // within a point and a quarter, at 4 pixels a point.
            XCTAssertLessThanOrEqual(first - last, 6, "\(label): just under its ink")
        }
        return false
    }

    /// A link wrapped so that its formula starts a line: the underline starts
    /// at the formula (nothing of it before the line's start: in a quote that
    /// would be the quote's inner margin) and joins the words after it on
    /// that line; the words before it, on the line above, keep theirs. (x + x:
    /// its ink clear of the words' line, so their line runs under it whole.)
    func testALinkFormulaThatStartsAWrappedLineIsUnderlinedFromItsEdge() async throws {
        for (theme, prefix) in [(nil, ""), (nord, ""), (nil, "> "), (nord, "> ")] as [(MarkdownTheme?, String)] {
            let options = options(theme)
            var found = false
            for count in 0..<80 where !found {
                let words = (0..<count).map { _ in "ww" }.joined(separator: " ")
                let data = try await export("\(prefix)Wrapped: \(words) [qq $x + x$ rrrr](https://e.com/w) end.",
                                            options)
                let pdf = try XCTUnwrap(PDFDocument(data: data))
                let page = try XCTUnwrap(try pages(data).first)
                let start = try XCTUnwrap(pdf.findString("Wrapped", withOptions: [.literal]).first)
                    .bounds(for: try XCTUnwrap(pdf.page(at: 0)))
                guard let rect = placeholders(page).first, abs(rect.minX - start.minX) < 1, rect.maxY < start.minY
                else { continue }
                found = true
                let next = try XCTUnwrap(pdf.findString("rrrr", withOptions: [.literal]).first)
                    .bounds(for: try XCTUnwrap(pdf.page(at: 0)))
                try assertUnderlined(page, formula: rect, beside: next, before: false, after: true,
                                     options: options, "a formula starting a line \(prefix)")
            }
            XCTAssertTrue(found, "a wrap that puts the formula first on its line \(prefix)")
        }
    }

    /// A tall formula (a fraction over a root, nested subscripts, a sum and a
    /// union with a limit, an underbrace) on the first line of a paragraph
    /// printed line by line (a chosen face, `PrintedLines.windowLines`),
    /// plain and as link text, stays off the next line: in the columns of
    /// each glyph box of the next line under it, its ink — and in a link its
    /// underline — ends above that box. TextKit made the line only as tall as the window's box for
    /// the formula (centred on the cap height) while the page draws it on its
    /// own baseline: 1.17's first line-by-line print drew a root, a limit
    /// and an underbrace's subscript on the next line's words. The formula's
    /// ink is told by its colour: the text around it is the other role's
    /// (link text around a plain formula, plain text after a linked one).
    func testATallFormulaInAParagraphPrintedLineByLineStaysAboveTheNextLine() async throws {
        let faces = [try? Self.lineByLineFace("TextKit 1 to 4.5 pt taller") { (1..<4.5).contains(Self.extraPitch($0)) },
                     try? Self.lineByLineFace("TextKit 5 pt or more taller") { Self.extraPitch($0) >= 5 }]
            .compactMap { $0 }
        guard !faces.isEmpty else { throw XCTSkip("no installed face prints a formula paragraph line by line") }
        try await assertTallFormulasStayAboveTheNextLine(faces: faces, quoted: false)
    }

    /// The five tall formulas of the test above, plain and as link text, on
    /// the first line of a paragraph (of a quote when `quoted`) in each of
    /// `faces`: in the columns of each glyph box of the next line under it,
    /// the formula's ink — and in a link its underline — ends above that box.
    private func assertTallFormulasStayAboveTheNextLine(faces: [(String, DocumentFonts)], quoted: Bool,
                                                        file: StaticString = #filePath,
                                                        line: UInt = #line) async throws {
        let rest = (1...40).map { String(format: "Hnl%02d", $0) }.joined(separator: " ")
        for (role, fonts) in faces {
            let options = ExportOptions.standard(fonts: fonts)
            let link = try XCTUnwrap(options.palette.nsColor(options.theme.linkColor).usingColorSpace(.sRGB))
            let plain = try XCTUnwrap(options.palette.mathText.usingColorSpace(.sRGB))
            XCTAssertGreaterThan(max(abs(link.redComponent - plain.redComponent),
                                     abs(link.greenComponent - plain.greenComponent),
                                     abs(link.blueComponent - plain.blueComponent)), 0.3,
                                 "\(role): link text and a formula are told apart by colour")
            for latex in [#"\frac{1}{\sqrt 2}"#, "x_{i_{j_k}}", #"\sum_i"#, #"\bigcup_i"#, #"\underbrace{a+b}_n"#] {
                for linked in [false, true] {
                    let label = "\(role) (\(fonts.body ?? "system")) \(latex)\(linked ? " in a link" : "")"
                        + (quoted ? " in a quote" : "")
                    let markdown = (quoted ? "> " : "") + (linked ? "Hft [Hft $\(latex)$ Hft](https://e.com/f) " + rest
                        : "[Hft Hft](https://e.com/a) $\(latex)$ [" + rest + "](https://e.com/b)")
                    let data = try await export(markdown, options)
                    let page = try XCTUnwrap(try pages(data).first, label)
                    let text = try XCTUnwrap(PDFDocument(data: data)?.page(at: 0), label)
                    let formula = try XCTUnwrap(placeholders(page).first, label)
                    // The next line: the highest line of `rest`'s words below the formula's line.
                    let string = (text.string ?? "") as NSString
                    let firstLine = text.characterBounds(at: string.range(of: "Hft").location).midY
                    var words: [[CGRect]] = []
                    var location = 0
                    while location < string.length {
                        let found = string.range(of: "Hnl", options: .literal,
                                                 range: NSRange(location: location, length: string.length - location))
                        guard found.location != NSNotFound else { break }
                        let end = min(string.length, found.location + 5)
                        words.append((found.location..<end).map { text.characterBounds(at: $0) }.filter { !$0.isEmpty })
                        location = end
                    }
                    let below = words.filter { ($0.first?.midY ?? .infinity) < firstLine - 3 }
                    let next = try XCTUnwrap(below.compactMap { $0.first?.midY }.max(), "\(label): a next line")
                    let boxes = below.filter { abs(($0.first?.midY ?? 0) - next) < 2 }.flatMap { $0 }
                        .filter { $0.maxX > formula.minX && $0.minX < formula.maxX }
                    let top = try XCTUnwrap(boxes.map(\.maxY).max(), "\(label): words under the formula")
                    // The formula's lowest ink (and its underline's), in its colour.
                    let bottom = (boxes.map(\.minY).min() ?? top) - 2
                    let region = CGRect(x: formula.minX - 1, y: bottom, width: formula.width + 2,
                                        height: formula.maxY + 2 - bottom)
                    _ = try XCTUnwrap(try inkExtent(on: page, in: region, colour: linked ? link : plain,
                                                    background: options.palette.formulaPage),
                                      "\(label): the formula's ink")
                    // Box by box, in the box's own columns: a line cut short of a
                    // glyph is clear of it, however low it runs beside it. Only
                    // the box's columns are PDFKit's; its top is the next line's
                    // own ink there, in its colour (macOS 15 makes the boxes a
                    // line high, 1.5 pt above the glyphs).
                    var compared = 0
                    for box in boxes {
                        let minX = max(formula.minX - 1, box.minX), maxX = min(formula.maxX + 1, box.maxX)
                        guard maxX > minX else { continue }
                        let columns = CGRect(x: minX, y: bottom, width: maxX - minX, height: formula.maxY + 2 - bottom)
                        guard let ink = try inkExtent(on: page, in: columns, colour: linked ? link : plain,
                                                      background: options.palette.formulaPage),
                              let glyph = try inkExtent(on: page, in: columns, colour: linked ? plain : link,
                                                        background: options.palette.formulaPage) else { continue }
                        compared += 1
                        XCTAssertGreaterThanOrEqual(ink.bottom, glyph.top,
                                                    "\(label): the formula's ink over x \(minX)..<\(maxX) ends at y "
                                                    + "\(ink.bottom), the next line's ink there reaches y \(glyph.top) "
                                                    + "(its box \(box))", file: file, line: line)
                    }
                    XCTAssertGreaterThan(compared, 0, "\(label): a glyph of the next line under the formula's ink")
                }
            }
        }
    }

    /// A tall superscript stack on a line under a line of words with
    /// descenders, printed line by line (a chosen face), plain and as link
    /// text, stays off the line above: its ink ends below that line's glyph
    /// boxes (its baseline down to the face's descender). The page draws the
    /// formula on its own baseline, which for a stack that only rises is
    /// higher than the window's box for it (centred on the cap height): a
    /// line made from the window's box — or from it grown downwards only —
    /// let the stack's top reach into the descenders of the line above. The
    /// formula's ink is told by its colour (link text around a plain formula,
    /// plain text around a linked one).
    func testATallSuperscriptStackInAParagraphPrintedLineByLineStaysBelowThePreviousLine() async throws {
        let latex = Self.tallStack
        let reaching = "TextKit 1 pt or more taller, the stack a point or more into the line above on the window's line"
        let faces = [try? Self.lineByLineFace("TextKit 1 to 4.5 pt taller") { (1..<4.5).contains(Self.extraPitch($0)) },
                     try? Self.lineByLineFace("TextKit 5 pt or more taller") { Self.extraPitch($0) >= 5 },
                     try? Self.lineByLineFace(reaching) {
                         Self.extraPitch($0) >= 1 && Self.reachIntoTheLineAbove(latex, $0) >= 1
                     }].compactMap { $0 }
            .reduce(into: [(String, DocumentFonts)]()) { faces, face in    // a family once
                if !faces.contains(where: { $0.1 == face.1 }) { faces.append(face) }
            }
        guard !faces.isEmpty else { throw XCTSkip("no installed face prints a formula paragraph line by line") }
        try await assertTallStackStaysBelowThePreviousLine(faces: faces, quoted: false)
    }

    /// The system face prints a formula paragraph line by line too (1.18),
    /// so the same holds there, in a paragraph and in a quote: the tall
    /// formulas stay above the next line, the superscript stack below the
    /// previous one. (One `Text` gave such a line h + d + 3 pt, room for
    /// any picture; the line path gives the window's line grown only by
    /// what the drawn picture needs.)
    func testATallFormulaInTheSystemFaceStaysOffTheLinesAroundIt() async throws {
        let system = [("the system face", DocumentFonts.system)]
        for quoted in [false, true] {
            try await assertTallFormulasStayAboveTheNextLine(faces: system, quoted: quoted)
            try await assertTallStackStaysBelowThePreviousLine(faces: system, quoted: quoted)
        }
    }

    /// A superscript stack that only rises, well above a line's ascent.
    private static let tallStack = "x^{2^{3^4}}"

    /// `tallStack`, plain and as link text, on a line under a line of words
    /// with descenders (in a quote when `quoted`) in each of `faces`: its ink
    /// ends below that line's glyph boxes.
    private func assertTallStackStaysBelowThePreviousLine(faces: [(String, DocumentFonts)], quoted: Bool,
                                                          file: StaticString = #filePath,
                                                          line: UInt = #line) async throws {
        let latex = Self.tallStack
        let words = (1...6).map { _ in "gypsy jumping quickly" }.joined(separator: " ")
        let size = BlockTextConverter.inlineFormulaSize(textSize: nil, fontScale: 1)
        let drawn = try XCTUnwrap(MathFormula.render(latex, fontSize: size, textColor: .black, background: .white,
                                                     labelMode: .text, textAlignment: .left))
        for (role, fonts) in faces {
            let options = ExportOptions.standard(fonts: fonts)
            let link = try XCTUnwrap(options.palette.nsColor(options.theme.linkColor).usingColorSpace(.sRGB))
            let plain = try XCTUnwrap(options.palette.mathText.usingColorSpace(.sRGB))
            for linked in [false, true] {
                let label = "\(role) (\(fonts.body ?? "system")) \(latex)\(linked ? " in a link" : "")"
                    + (quoted ? " in a quote" : "")
                let markdown = (quoted ? "> " : "") + (linked ? words + " [Hft $\(latex)$ Hft](https://e.com/f) " + words
                    : "[" + words + "](https://e.com/a) $\(latex)$ [Hft " + words + "](https://e.com/b)")
                let data = try await export(markdown, options)
                let page = try XCTUnwrap(try pages(data).first, label)
                let text = try XCTUnwrap(PDFDocument(data: data)?.page(at: 0), label)
                let formula = try XCTUnwrap(placeholders(page).first, label)
                // Every y of the words: PDFKit gives a glyph the same box on every line.
                let string = (text.string ?? "") as NSString
                var ys: [CGRect] = []
                for (word, letters) in [("gypsy", [1, 4]), ("quickly", [6])] {
                    var location = 0
                    while location < string.length {
                        let found = string.range(of: word, options: .literal,
                                                 range: NSRange(location: location, length: string.length - location))
                        guard found.location != NSNotFound else { break }
                        ys += letters.map { text.characterBounds(at: found.location + $0) }.filter { !$0.isEmpty }
                        location = NSMaxRange(found)
                    }
                }
                // The formula's line stands on the baseline its picture hangs `descent` below; the line
                // above stands as far higher as its y's boxes are.
                let baseline = formula.minY + drawn.descent
                let own = try XCTUnwrap(ys.first { $0.minY < baseline && $0.maxY > baseline },
                                        "\(label): a y on the formula's line")
                let above = try XCTUnwrap(ys.map(\.midY).filter { $0 > own.midY + 2 }.min(),
                                          "\(label): a y on the line above")
                // Its glyph boxes end at its baseline less the face's descender (PDFKit's box for a
                // character is the PDF font's, shallower than that in some faces).
                let foot = baseline + (above - own.midY) + fonts.appKit(size: BlockLayout.Spacing.bodySize).descender
                // The formula's highest ink, in its colour (the line above is the other role's).
                let region = CGRect(x: formula.minX - 1, y: formula.minY, width: formula.width + 2,
                                    height: above + BlockLayout.Spacing.bodySize - formula.minY)
                let ink = try XCTUnwrap(try inkExtent(on: page, in: region, colour: linked ? link : plain,
                                                      background: options.palette.formulaPage),
                                        "\(label): the formula's ink")
                XCTAssertLessThanOrEqual(ink.top, foot, "\(label): the formula's ink reaches y \(ink.top), "
                                         + "the glyph boxes of the line above end at y \(foot)",
                                         file: file, line: line)
            }
        }
    }

    /// An inline formula in a quote printed in a body face without an
    /// italic or oblique style (1.17 slants such a face itself: its italic is
    /// a font with a slant matrix, `DocumentFonts.obliqued`) prints in its
    /// place: between the glyph boxes of the words before and after it, on
    /// their line — in Latin text, in text written without spaces (SwiftUI's
    /// own box), and on a later line of a wrapped quote, where a fraction
    /// over a root's room also ends below the glyph boxes of the line above. The
    /// printed quote's text took that slanted italic as its environment font,
    /// and the formula's placeholder (`Text(Image)`, no font of its own) with
    /// it: SwiftUI then put the picture at the start of the line, over the
    /// first words, with an empty gap where the formula belongs, and on a
    /// later line as high as if it had no depth, 8 pt into the line above
    /// (1.16 printed it in place).
    func testAFormulaInAQuotePrintedInAFaceWithoutAnItalicStaysBetweenItsWords() async throws {
        let words = (1...4).map { _ in "gypsy jumping quickly" }.joined(separator: " ")
        let cases: [(role: String, letters: String, markdown: (Int) -> String, before: String, after: String)] = [
            ("Latin letters, no italic", "", { _ in "> Hftl $x^2$ Nlth\n" }, "Hftl", "Nlth"),
            ("kanji and kana, no italic", "漢字かな仮名", { _ in "> 漢字かな $x^2$ 仮名漢字\n" }, "かな", "仮名"),
            // Plain words: a paragraph of links printed it in place.
            ("Latin letters, no italic", "", { count in
                "> " + words + (0..<count).map { _ in " gypsy" }.joined() + " Hftl "
                    + #"$\frac{1}{\sqrt 2}$"# + " Nlth " + words + "\n"
            }, "Hftl", "Nlth"),
        ]
        var ran = 0
        for (number, item) in cases.enumerated() {
            guard let face = try? Self.faceWithoutAnItalic(item.role, letters: item.letters) else { continue }
            let (role, fonts) = face
            let options = ExportOptions.standard(fonts: fonts)
            let wrapped = number == 2
            // The wrapped case: the first count of extra words that puts both words on one later line.
            var placed = false
            for count in 0..<(wrapped ? 12 : 1) {
                let markdown = item.markdown(count)
                let label = "\(role) (\(fonts.body ?? "system")) \(markdown.debugDescription)"
                let data = try await export(markdown, options)
                let page = try XCTUnwrap(try pages(data).first, label)
                let pdf = try XCTUnwrap(PDFDocument(data: data), label)
                let text = try XCTUnwrap(pdf.page(at: 0), label)
                let before = try XCTUnwrap(pdf.findString(item.before, withOptions: [.literal]).first, label)
                    .bounds(for: text)
                let after = try XCTUnwrap(pdf.findString(item.after, withOptions: [.literal]).first, label)
                    .bounds(for: text)
                let string = (text.string ?? "") as NSString
                let first = text.characterBounds(at: 0)
                if wrapped && (abs(before.midY - after.midY) >= 2 || abs(before.midY - first.midY) < 2) { continue }
                ran += 1
                placed = true
                let formula = try XCTUnwrap(placeholders(page).first, "\(label): the formula's placeholder")
                XCTAssertLessThan(abs(before.midY - after.midY), 2, "\(label): the words around the formula share a line")
                XCTAssertTrue(formula.minY < before.maxY && formula.maxY > before.minY,
                              "\(label): the formula (y \(formula.minY)...\(formula.maxY)) is on the words' line "
                              + "(y \(before.minY)...\(before.maxY))")
                XCTAssertGreaterThanOrEqual(formula.minX, before.maxX - 0.5,
                                            "\(label): the formula starts at x \(formula.minX), "
                                            + "the word before it ends at x \(before.maxX)")
                XCTAssertLessThanOrEqual(formula.maxX, after.minX + 0.5,
                                         "\(label): the formula ends at x \(formula.maxX), "
                                         + "the word after it starts at x \(after.minX)")
                guard wrapped else { break }
                // The lines above the words' line (glyph boxes whose lowest edge is above the words'
                // middle; a glyph of the words' own line can have a box a little higher than theirs):
                // the lowest edge of those boxes.
                let boxes = (0..<string.length).map { text.characterBounds(at: $0) }.filter { !$0.isEmpty }
                let foot = try XCTUnwrap(boxes.filter { $0.minY > before.midY }.map(\.minY).min(),
                                         "\(label): a line above the formula's")
                // The formula's room (its placeholder: the words around it are its ink's colour).
                XCTAssertLessThanOrEqual(formula.maxY, foot, "\(label): the formula reaches y \(formula.maxY) "
                                         + "(the words' line: y \(before.minY)...\(before.maxY)), the glyph boxes "
                                         + "of the line above end at y \(foot)")
                break
            }
            XCTAssertTrue(placed, "\(role) (\(fonts.body ?? "system")): a wrap that puts both words on one later line")
        }
        guard ran > 0 else { throw XCTSkip("no installed face lacks an italic") }
    }

    /// Tall formulas in a quote printed in a body face without an italic
    /// style stay off the lines around them, as in a paragraph (the two
    /// tests above): the five on a quote's first line end above the next
    /// line, a rising stack on a later line ends below the line above.
    func testATallFormulaInAQuotePrintedInAFaceWithoutAnItalicStaysOffTheLinesAroundIt() async throws {
        let faces = [try Self.faceWithoutAnItalic("Latin letters, no italic")]
        try await assertTallFormulasStayAboveTheNextLine(faces: faces, quoted: true)
        try await assertTallStackStaysBelowThePreviousLine(faces: faces, quoted: true)
    }

    /// The first installed family (in name order) with its own Latin letters
    /// and `letters` and no italic or oblique style: its italic is its upright
    /// face slanted by a text matrix (`DocumentFonts.obliqued`). Thrown as a
    /// skip where none is installed.
    private static func faceWithoutAnItalic(_ role: String, letters: String = "") throws -> (String, DocumentFonts) {
        let own = Array(letters.utf16)
        return try lineByLineFace(role) { fonts in
            let size = BlockLayout.Spacing.bodySize
            var glyphs = [CGGlyph](repeating: 0, count: own.count)
            return fonts.appKit(size: size, italic: true).textTransform.m21 != 0
                && (own.isEmpty || CTFontGetGlyphsForCharacters(fonts.appKit(size: size) as CTFont, own, &glyphs,
                                                                own.count))
        }
    }

    /// The highest and the lowest ink of `page` in `region` within 0.2 of
    /// `colour` (PDF space: the outer edges of those rows at 4 px per point),
    /// nil where there is none.
    private func inkExtent(on page: CGPDFPage, in region: CGRect, colour: NSColor,
                           background: NSColor) throws -> (top: CGFloat, bottom: CGFloat)? {
        let raster = try raster(page, region, background: background)
        var rows: [Int] = []
        for y in 0..<raster.height {
            for x in 0..<raster.width {
                let p = raster.pixel(x, y)
                if max(abs(p.r - colour.redComponent), abs(p.g - colour.greenComponent),
                       abs(p.b - colour.blueComponent)) < 0.2 {
                    rows.append(y)
                    break
                }
            }
        }
        guard let highest = rows.first, let lowest = rows.last else { return nil }
        return (region.minY + CGFloat(raster.height - highest) / 4,
                region.minY + CGFloat(raster.height - 1 - lowest) / 4)
    }

    /// TextKit's pitch less SwiftUI's own for a line of `fonts`' body face
    /// at the body size: where it is a point or more, a paragraph with a
    /// formula prints line by line (`PrintedLineBox`).
    private static func extraPitch(_ fonts: DocumentFonts) -> CGFloat {
        let size = BlockLayout.Spacing.bodySize
        return PrintedLineBox.textKitLine(fonts.appKit(size: size)).pitch
            - PrintedLineBox.swiftUILine(fonts.swiftUI(size: size)).pitch
    }

    /// How far `latex`, drawn on its own baseline in a body line of
    /// `fonts`, reaches into the glyph boxes of the line above when its line
    /// is the window's: its top above that line (TextKit's line of the face,
    /// grown by the window's box for the formula, centred on the cap height)
    /// less the room the line above keeps under its glyphs' boxes (TextKit's
    /// descent less the face's).
    private static func reachIntoTheLineAbove(_ latex: String, _ fonts: DocumentFonts) -> CGFloat {
        let font = fonts.appKit(size: BlockLayout.Spacing.bodySize)
        guard let drawn = MathFormula.render(latex, fontSize: BlockTextConverter.inlineFormulaSize(textSize: nil,
                                                                                                    fontScale: 1),
                                             textColor: .black, background: .white, labelMode: .text,
                                             textAlignment: .left) else { return 0 }
        let image = drawn.image
        let window = FittingMathAttachment.bounds(
            for: image.size, capHeight: font.capHeight, availableWidth: .greatestFiniteMagnitude,
            alignment: image.alignmentRect.isEmpty ? CGRect(origin: .zero, size: image.size) : image.alignmentRect)
        let line = PrintedLineBox.textKitLine(font)
        let rise = image.size.height - drawn.descent - max(line.baseline, window.maxY)
        return rise - (line.pitch - line.baseline + font.descender)
    }

    /// The first installed family (in name order) with its own Latin letters
    /// that `accepts`; thrown as a skip where none is (a face is the Mac's,
    /// not the code's).
    private static func lineByLineFace(_ role: String,
                                       accepts: (DocumentFonts) -> Bool) throws -> (String, DocumentFonts) {
        let latin = Array("HftnlHFTNL0123456789".utf16)
        guard let family = NSFontManager.shared.availableFontFamilies.sorted().first(where: { family in
            guard DocumentFonts.isInstalled(family) else { return false }
            let fonts = DocumentFonts(body: family)
            var glyphs = [CGGlyph](repeating: 0, count: latin.count)
            return CTFontGetGlyphsForCharacters(fonts.appKit(size: BlockLayout.Spacing.bodySize) as CTFont,
                                                latin, &glyphs, latin.count) && accepts(fonts)
        }) else { throw XCTSkip("no installed face is \(role)") }
        return (role, DocumentFonts(body: family))
    }

    /// The underline under `formula`, measured against the link's words in
    /// `box` (same line): the same rows, in the words' colour and no darker;
    /// joined with no gap to the underlined words `before` / `after` it, or
    /// ending at the formula where there are none.
    private func assertUnderlined(_ page: CGPDFPage, formula: CGRect, beside box: CGRect, before: Bool, after: Bool,
                                  rightToLeft: Bool = false, options: ExportOptions, _ label: String,
                                  file: StaticString = #filePath, line: UInt = #line) throws {
        let ground = options.palette.formulaPage
        func band(_ x0: CGFloat, _ x1: CGFloat) throws -> Raster {
            try raster(page, underlineStrip(of: box, from: x0, to: x1), background: ground)
        }
        // The words' underline: the rows of their ink's colour across them
        // (a note's link takes the note's ink).
        let ink = try XCTUnwrap(inkColour(try raster(page, box, background: ground), background: ground),
                                "\(label): the words' ink", file: file, line: line)
        let words = try band(box.minX + 1, box.maxX - 1)
        let wordRows = underlineRows(words, of: ink, matching: true)
        XCTAssertFalse(wordRows.isEmpty, "\(label): the words are underlined", file: file, line: line)
        guard let colour = rowColour(words, rows: wordRows) else { return }
        func off(_ p: (r: CGFloat, g: CGFloat, b: CGFloat)) -> CGFloat {
            max(abs(p.r - colour.r), abs(p.g - colour.g), abs(p.b - colour.b))
        }
        let under = try band(formula.minX + 1, formula.maxX - 1.5)
        XCTAssertEqual(underlineRows(under, of: colour, matching: true), wordRows,
                       "\(label): the words' rows under the formula (no step, same thickness)", file: file, line: line)
        // In the words' colour, never darker: every pixel of those rows.
        let worst = wordRows.flatMap { row in (0..<under.width).map { off(under.pixel($0, row)) } }.max() ?? 1
        if !(worst < 0.1) {
            XCTFail("\(label): the line under the formula is off the words' colour by \(worst)", file: file, line: line)
        }
        // The joins, at 4 px/pt on the page's grid (as a viewer zoomed to
        // 400 % draws it: an edge inside a pixel shows a seam): every pixel
        // of the rows across a join in the words' colour (no gap, no darker
        // overlap); where no word joins, nothing of the line past the
        // formula's edge. The share of the rows in that colour, per column
        // lying wholly inside `x0`...`x1`.
        func columns(_ x0: CGFloat, _ x1: CGFloat) throws -> [CGFloat] {
            let start = x0.rounded(.down)
            let raster = try band(start, x1.rounded(.up))
            // Loops with typed steps (the compiler of Xcode 16 on CI does
            // not type-check the chained closures in its time limit).
            var shares: [CGFloat] = []
            for x in 0..<raster.width {
                let left: CGFloat = start + CGFloat(x) / 4
                let right: CGFloat = start + CGFloat(x + 1) / 4
                guard left >= x0, right <= x1 else { continue }
                var inColour: Int = 0
                for row in wordRows where off(raster.pixel(x, row)) < 0.1 { inColour += 1 }
                shares.append(CGFloat(inColour) / CGFloat(wordRows.count))
            }
            return shares
        }
        // `rightToLeft`: the link reads right to left — it starts at the
        // formula's right and ends at its left, where the line stops short.
        if before {
            XCTAssertEqual(try columns(formula.minX - 3, formula.minX + 2).min() ?? 0, 1, accuracy: 0.01,
                           "\(label): joined on the left", file: file, line: line)
        } else if rightToLeft {
            XCTAssertEqual(try columns(formula.minX - 2, formula.minX + 0.75).max() ?? 1, 0, accuracy: 0.01,
                           "\(label): ends with the formula, as words end their line", file: file, line: line)
        } else {
            XCTAssertEqual(try columns(formula.minX - 2.5, formula.minX - 0.25).max() ?? 1, 0, accuracy: 0.01,
                           "\(label): nothing left of the formula", file: file, line: line)
        }
        if after {
            XCTAssertEqual(try columns(formula.maxX - 3, formula.maxX + 3).min() ?? 0, 1, accuracy: 0.01,
                           "\(label): joined on the right", file: file, line: line)
        } else if rightToLeft {
            XCTAssertEqual(try columns(formula.maxX + 0.25, formula.maxX + 2.5).max() ?? 1, 0, accuracy: 0.01,
                           "\(label): nothing right of the formula", file: file, line: line)
        } else {
            XCTAssertEqual(try columns(formula.maxX - 0.75, formula.maxX + 2).max() ?? 1, 0, accuracy: 0.01,
                           "\(label): ends with the formula, as words end their line", file: file, line: line)
        }
    }

    /// Where an underline of the words in `box` (a selection's box: the
    /// line's, from the font's descender up; the baseline is a sixth of it
    /// up) can be, `x0` to `x1` across: from 2 pt under the descender to
    /// 0.3 of the box up (a third of the x-height over the baseline), on
    /// whole points as `Text` puts its underline — under a formula only its
    /// ink near the baseline, never a fraction's rule.
    private func underlineStrip(of box: CGRect, from x0: CGFloat, to x1: CGFloat) -> CGRect {
        let y0 = (box.minY - 2).rounded(.down), y1 = (box.minY + box.height * 0.3).rounded(.up)
        return CGRect(x: x0, y: y0, width: x1 - x0, height: y1 - y0)
    }

    /// The rows of `raster` filled across nine tenths of their width: by
    /// pixels `matching` `colour` (within 0.15), or — `matching` false — by
    /// pixels a quarter off it (`colour` the ground: any line at all).
    private func underlineRows(_ raster: Raster, of colour: NSColor, matching: Bool) -> [Int] {
        let c = colour.usingColorSpace(.sRGB) ?? colour
        return underlineRows(raster, of: (c.redComponent, c.greenComponent, c.blueComponent), matching: matching)
    }

    private func underlineRows(_ raster: Raster, of colour: (r: CGFloat, g: CGFloat, b: CGFloat),
                               matching: Bool) -> [Int] {
        (0..<raster.height).filter { y in
            let hits = (0..<raster.width).filter { x in
                let p = raster.pixel(x, y)
                let off = max(abs(p.r - colour.r), abs(p.g - colour.g), abs(p.b - colour.b))
                return matching ? off < 0.15 : off > 0.25
            }.count
            return hits * 10 >= raster.width * 9
        }
    }

    /// The mean colour of `rows` of `raster`.
    private func rowColour(_ raster: Raster, rows: [Int]) -> (r: CGFloat, g: CGFloat, b: CGFloat)? {
        guard !rows.isEmpty, raster.width > 0 else { return nil }
        var sum = (r: CGFloat(0), g: CGFloat(0), b: CGFloat(0))
        for row in rows {
            for x in 0..<raster.width {
                let p = raster.pixel(x, row)
                sum = (sum.r + p.r, sum.g + p.g, sum.b + p.b)
            }
        }
        let n = CGFloat(rows.count * raster.width)
        return (sum.r / n, sum.g / n, sum.b / n)
    }

    /// Rows of `raster` that are `colour` (within a quarter) across nine
    /// tenths of their width: an underline.
    private func fullRows(_ raster: Raster, of colour: NSColor) -> Int {
        let want = colour.usingColorSpace(.sRGB) ?? colour
        var rows = 0
        for y in 0..<raster.height {
            var inked = 0
            for x in 0..<raster.width {
                let p = raster.pixel(x, y)
                if max(abs(p.r - want.redComponent), abs(p.g - want.greenComponent),
                       abs(p.b - want.blueComponent)) < 0.25 { inked += 1 }
            }
            if inked * 10 >= raster.width * 9 { rows += 1 }
        }
        return rows
    }

    /// A note's formulas take the note's ink, as in the window
    /// (`FormulaTextInkAttribute`): an inline one, and a display one, which
    /// prints in the note's hanging column.
    func testANotesFormulasTakeTheNotesInk() async throws {
        for theme in [nil, nord] as [MarkdownTheme?] {
            let options = options(theme)
            let markdown = "Claim[^1].\n\n[^1]: A note with $q^2$ inside:\n\n    $$w^2 + v^2$$\n\n    and after it.\n"
            let data = try await export(markdown, options)
            let page = try XCTUnwrap(try pages(data).first)
            let found = placeholders(page)
            XCTAssertEqual(found.count, 2)
            guard found.count == 2 else { continue }
            let blocks = await PrintPreparation.printBlocks(of: markdown, theme: options.theme)
            guard let notes = blocks.last, notes.isFootnoteList, case .text(let list) = notes.content else {
                return XCTFail("no footnote list")
            }
            let run = try XCTUnwrap(list.runs.first { String(list[$0.range].characters).contains("q^2") })
            let noteInk = options.palette.nsColor(try XCTUnwrap(BlockTextConverter.printedInk(of: run)))
            XCTAssertNotEqual(noteInk.usingColorSpace(.sRGB), options.palette.mathText.usingColorSpace(.sRGB),
                              "the note's ink is not the formula ink (else this proves nothing)")
            let ground = options.palette.formulaPage
            assertColour(inkColour(try raster(page, found[0], background: ground), background: ground),
                         is: noteInk, "inline: the note's ink")
            assertColour(inkColour(try raster(page, found[1], background: ground), background: ground),
                         is: noteInk, "display: the note's ink")
            let pdf = try XCTUnwrap(PDFDocument(data: data))
            let pdfPage = try XCTUnwrap(pdf.page(at: 0))
            let noteText = try XCTUnwrap(pdf.findString("A note with", withOptions: []).first)
            XCTAssertGreaterThan(found[1].minX, noteText.bounds(for: pdfPage).minX, "display: in the hanging column")
        }
    }

    /// A formula the engine cannot typeset prints as release printed it: its
    /// source — no placeholder, nothing drawn over it.
    func testAFormulaTheEngineCannotTypesetPrintsItsSource() async throws {
        let data = try await export("Bad $\\nosuchmacro{x}$ inline.\n\n$$\\nosuchmacro{y}$$\n", options())
        let text = try text(data).joined(separator: "\n")
        XCTAssertTrue(text.contains("nosuchmacro{x}"), "inline: its source: \(text)")
        XCTAssertTrue(text.contains("nosuchmacro{y}"), "display: its source")
        XCTAssertEqual(try pages(data).flatMap(placeholders).count, 0, "no placeholder")
    }

    /// The page's text holds the prose only: no formula glyph (no math
    /// letter, none of the formulas' own symbols), no math font embedded —
    /// in every kind that holds formulas.
    func testThePagesTextHoldsNoFormula() async throws {
        let markdown = """
            Prose with $\\int_0^1 \\phi\\,d\\psi$ and $\\Omega \\cdot \\Xi$.

            $$\\sum_{\\zeta=1}^{\\infty} \\frac{\\Theta}{\\zeta^2}$$

            > Quoted $\\Lambda^2$ and
            >
            > $$\\Gamma \\otimes \\Upsilon$$

            | $\\varkappa$ |
            |---|
            | $\\Phi$ |
            """
        let data = try await export(markdown, options())
        let text = try text(data).joined(separator: "\n")
        for symbol in ["∫", "ϕ", "ψ", "Ω", "Ξ", "∑", "ζ", "Θ", "Λ", "Γ", "⊗", "Υ", "ϰ", "Φ", "∞"] {
            XCTAssertFalse(text.contains(symbol), "\(symbol) is not in the page's text")
        }
        XCTAssertFalse(text.unicodeScalars.contains { (0x1D400...0x1D7FF).contains($0.value) }, "no math letter")
        XCTAssertTrue(text.contains("Prose with") && text.contains("Quoted"), "the prose is there")
        // No font of the formulas' own: the fonts are those of the same
        // document without its formulas (a subset's tag aside).
        let prose = markdown.replacingOccurrences(of: #"\$\$[^$]*\$\$"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: #"\$[^$]*\$"#, with: "", options: .regularExpression)
        let proseOnly = try await export(prose, options())
        func fonts(_ data: Data) -> Set<String> {
            Set(PDFObjects.fontNames(in: data).map {
                $0.replacingOccurrences(of: #"^[A-Z]{6}\+"#, with: "", options: .regularExpression)
            })
        }
        XCTAssertFalse(fonts(proseOnly).isEmpty, "the prose's fonts are read")
        XCTAssertTrue(fonts(data).isSubset(of: fonts(proseOnly)),
                      "no font of the formulas: \(fonts(data).subtracting(fonts(proseOnly)))")
        XCTAssertGreaterThanOrEqual(try pages(data).flatMap(placeholders).count, 6, "every formula a placeholder")
    }

    /// The page's text reads as the prose does around the formulas, word by
    /// word, in order — the formulas' drawing changes nothing of it. A glyph
    /// form once held a clear filled box: PDFKit read it as a rule between
    /// words and moved every "for" after a formula to the end of the page's
    /// paragraphs ("finally the record. … for for for").
    func testThePagesTextReadsInOrderAroundFormulas() async throws {
        let paragraphs = (1...12).map { n in
            "Paragraph \(n) sets $x_{\(n)} + y^{\(n + 2)}$ against $\\frac{a_{\(n)}}{b+\(n + 2)}$, then takes "
                + "$\\sqrt{\(n)+z}$ and finally $\\sum_{i=1}^{\(n)} i^{\(n + 2)}$ for the record."
        }
        let data = try await export(paragraphs.joined(separator: "\n\n"), options())
        func words(_ text: String) -> String {
            text.components(separatedBy: .whitespacesAndNewlines).filter { !$0.isEmpty }.joined(separator: " ")
        }
        let text = words(try text(data).joined(separator: " "))
        let expected = words(paragraphs.map {
            $0.replacingOccurrences(of: #"\$[^$]*\$"#, with: " ", options: .regularExpression)
        }.joined(separator: " "))
        XCTAssertEqual(text, expected)
        XCTAssertEqual(try pages(data).flatMap(placeholders).count, 48, "every formula printed")
    }

    /// What a document prints again is written once and placed at every
    /// use (`MTDisplay.GlyphForms`, `PrintedFormula.FormulaForms`): a
    /// formula printed once is its paths (a form only for a glyph it
    /// repeats); printed 120 times it adds ONE form of its own, placed once
    /// per copy — the bytes of a placement, not of its outlines — and every
    /// copy, the first (glyph by glyph) and the others (its form), is the
    /// formula's own picture in its place.
    func testWhatAPageRepeatsIsWrittenOnce() async throws {
        let forms = PDFObjects.forms(in:)
        let none = try await export("A line here.", options())
        let one = try await export("A $x^2 + y^2$ here.", options())
        let copies = (1...120).map { "Line \($0) has $x^2 + y^2$ here." }.joined(separator: "\n\n")
        let many = try await export(copies, options())
        let plain = try await export((1...120).map { "Line \($0) has here." }.joined(separator: "\n\n"), options())
        let glyphs = forms(one) - forms(none)
        XCTAssertLessThanOrEqual(glyphs, 1, "printed once: paths (a form only for the 2 it repeats)")
        XCTAssertEqual(forms(many) - forms(plain), glyphs + 1, "printed again: one form of its own, however many copies")
        // What a copy costs, against the same document written as outlines
        // only (every copy glyph by glyph): a placement, not its outlines.
        let outlines: Data
        do {
            PrintedFormula.printsNoFormsForTesting = true
            defer { PrintedFormula.printsNoFormsForTesting = false }
            outlines = try await export(copies, options())
        }
        XCTAssertEqual(forms(outlines), forms(plain), "the outlines-only writing has no form")
        XCTAssertLessThan(Double(many.count - plain.count), Double(outlines.count - plain.count) / 5,
                          "a copy costs under a fifth of its outlines")
        // Its ink in sRGB, as the page's text: a grey of its own (the
        // palette's black, or a form's default) wrote a 3 KB profile.
        for (name, data) in [("one", one), ("many", many)] {
            XCTAssertFalse(PDFObjects.iccComponents(in: data).contains(1), "\(name): no grey profile")
        }
        // A form's box is marked by fills of no area, painted with nothing:
        // never ink a reader may paint as a dot (Ghostscript does).
        let marks = PDFObjects.fillsOfNoArea(in: many)
        XCTAssertFalse(marks.isEmpty, "the forms' boxes are marked")
        XCTAssertEqual(marks.filter { $0 != 0 }.count, 0, "every mark at alpha 0")
        let typeset = try inline("x^2 + y^2")
        var drawn = 0
        for page in try pages(many) {
            for rect in placeholders(page) {
                XCTAssertLessThan(differing(try raster(page, rect), try ownDrawing(typeset, in: rect)), 0.02,
                                  "copy \(drawn + 1): its own outlines, in place")
                drawn += 1
            }
        }
        XCTAssertEqual(drawn, 120, "every copy printed")
    }

    /// A colour emoji in a formula (`\text{a😀b}`: Apple Color Emoji has no
    /// outlines) prints as its picture, sharp, inside its formula — it
    /// vanished as outlines ("a  b"); the window and 1.16 show it — and
    /// never as text: the page's text holds no emoji. Printed twice it is
    /// there twice, the second (the formula's form) as sharp as the first.
    /// Standard and Nord.
    func testAColourEmojiInAFormulaPrintsAsItsPicture() async throws {
        for theme in [nil, nord] as [MarkdownTheme?] {
            let options = options(theme)
            let ground = options.palette.formulaPage
            let data = try await export("Emoji $\\text{a😀b}$ and again $\\text{a😀b}$ here.", options)
            let page = try XCTUnwrap(try pages(data).first)
            // The placeholders (clear); the emoji pictures are the others.
            let found = PrintedPictures.pictures(on: page).filter(\.isClear).map(\.rect)
            XCTAssertEqual(found.count, 2)
            // Coloured (not grey) pixels: inside the emoji's own box only —
            // the formula's letters and the page are grey in both looks.
            let typeset = try inline("\\text{a😀b}")
            let span = try XCTUnwrap(TypesetLines.span(of: "😀", in: typeset), "the emoji's line")
            for rect in found {
                let picture = try raster(page, rect, background: ground)
                let scale = rect.width / typeset.size.width * 4
                let box = Int(((span.lowerBound - 1) * scale).rounded(.down))...Int(((span.upperBound + 1) * scale)
                    .rounded(.up))
                var inside = 0, outside = 0
                for y in 0..<picture.height {
                    for x in 0..<picture.width {
                        let p = picture.pixel(x, y)
                        guard max(p.r, p.g, p.b) - min(p.r, p.g, p.b) > 0.25 else { continue }
                        if box.contains(x) { inside += 1 } else { outside += 1 }
                    }
                }
                let area = Double((span.upperBound - span.lowerBound) * scale) * Double(picture.height)
                XCTAssertGreaterThan(Double(inside), area * 0.2, "the emoji's colours in its box at \(rect)")
                XCTAssertEqual(outside, 0, "no colour where the letters are, at \(rect)")
            }
            // The second, placed as the formula's form, as the first.
            XCTAssertLessThan(differing(try raster(page, found[0], background: ground),
                                        try raster(page, found[1], background: ground)), 0.05,
                              "the second emoji as the first")
            let text = try XCTUnwrap(PDFDocument(data: data)?.string)
            XCTAssertFalse(text.contains("😀"), "no emoji in the page's text")
            XCTAssertTrue(text.contains("Emoji"), "the words are there")
        }
    }

    /// A formula SwiftUI drew that cannot be found on the scratch page (a
    /// placeholder 1 pt off its size, drawn twice, a view rebuilt during the
    /// batch) would print as its empty placeholder: the block stays not
    /// found and the export fails (the user gets "Failed to generate PDF"),
    /// never a page with a hole. Seam: every scratch page loses its last
    /// placeholder (`dropsAPlaceholderFromPageForTesting`).
    func testAFormulaNotFoundFailsTheExport() async throws {
        let document = await PrintPreparation.prepare(documentText: "A $x^2$ and $y^2$ here.\n\nMore $z$.",
                                                      options: options()) { _ in DiagramPictures.Collected() }
        XCTAssertNotNil(PDFExportManager.generateMultiPagePDF(document), "found: printed")
        PrintedFormula.Overlay.dropsAPlaceholderFromPageForTesting = 1
        defer { PrintedFormula.Overlay.dropsAPlaceholderFromPageForTesting = nil }
        XCTAssertNil(PDFExportManager.generateMultiPagePDF(document), "one not found: the export fails")
        let tall = await PrintPreparation.prepare(
            documentText: (1...200).map { "Line \($0) with $y_{\($0)}$." }.joined(separator: " "), options: options()
        ) { _ in DiagramPictures.Collected() }
        XCTAssertNil(PDFExportManager.generateMultiPagePDF(tall), "a block taller than a page too")
    }

    /// A table's header band drawn alone over a slice inside a row taller
    /// than a page is a drawing of its own: a formula in it that is not found
    /// fails the export as a block's does — never pages that lost their
    /// header. Seam: from the second scratch page on (the first is the first
    /// page's table, header included; the row has no formula, so every later
    /// one is a header band drawn alone) each loses its last placeholder.
    func testAHeaderBandWithAFormulaNotFoundFailsTheExport() async throws {
        let row = (0..<1400).map { "word\($0)" }.joined(separator: " ")
        let markdown = "Intro.\n\n| Head $\\alpha^2$ | Other |\n|---|---|\n| tall | \(row) |\n"
        let document = await PrintPreparation.prepare(documentText: markdown, options: options()) { _ in
            DiagramPictures.Collected()
        }
        let data = try XCTUnwrap(PDFExportManager.generateMultiPagePDF(document), "found: printed")
        let pages = try text(data)
        XCTAssertGreaterThan(pages.count, 3, "the row runs over several pages")
        XCTAssertEqual(pages.filter { $0.contains("Head") }.count, pages.count, "the header on every page")
        PrintedFormula.Overlay.dropsAPlaceholderFromPageForTesting = 2
        defer { PrintedFormula.Overlay.dropsAPlaceholderFromPageForTesting = nil }
        XCTAssertNil(PDFExportManager.generateMultiPagePDF(document), "a header band's formula not found: the export fails")
    }

    /// A block's formulas and its links are found on ONE scratch drawing —
    /// a printed page's blocks on one scratch document — and a block taller
    /// than a page reads its cuts and links there too: no scratch page of the
    /// links' or the cuts' own.
    func testABlocksFormulasAndLinksShareOneScratchDrawing() async throws {
        let markdown = (1...6).map { "Para \($0) with $x_{\($0)}$ and [a link](https://example.com/\($0))." }
            .joined(separator: "\n\n")
        PrintedFormula.work.reset()
        PrintedLinks.scratches.reset()
        PrintedLineCuts.scratches.reset()
        let data = try await export(markdown, options())
        XCTAssertEqual(try XCTUnwrap(PDFDocument(data: data)).pageCount, 1)
        XCTAssertEqual(PrintedFormula.work.scratches.count, 1, "one scratch document for the page's six blocks")
        XCTAssertEqual(PrintedLinks.scratches.count, 0, "their links read there")
        XCTAssertEqual(PrintedFormula.work.formulasPlaced.count, 6)
        XCTAssertEqual(PrintedFormula.work.formulasDrawn.count, 6, "each formula drawn once")
        let links = try XCTUnwrap(PDFDocument(data: data)?.page(at: 0)?.annotations.filter { $0.type == "Link" })
        XCTAssertEqual(links.map { $0.url?.absoluteString ?? "" }, (1...6).map { "https://example.com/\($0)" })

        let tall = (1...200).map { "Line \($0) with $y_{\($0)}$ and [a link](https://example.com/\($0))." }
            .joined(separator: " ")
        PrintedFormula.work.reset()
        PrintedLinks.scratches.reset()
        PrintedLineCuts.scratches.reset()
        let tallData = try await export(tall, options())
        XCTAssertGreaterThan(try XCTUnwrap(PDFDocument(data: tallData)).pageCount, 1)
        XCTAssertEqual(PrintedFormula.work.scratches.count, 1, "a block taller than a page: one scratch page")
        XCTAssertEqual(PrintedLineCuts.scratches.count, 0, "its cuts read there")
        XCTAssertEqual(PrintedLinks.scratches.count, 0, "its links read there")
        XCTAssertEqual(PrintedFormula.work.formulasPlaced.count, 200)
        XCTAssertEqual(PrintedFormula.work.formulasDrawn.count, 200,
                       "each formula drawn on the page that shows it, never on every page the block is drawn on")
        let tallLinks = try XCTUnwrap(PDFDocument(data: tallData)).allLinks
        XCTAssertEqual(Set(tallLinks), Set((1...200).map { "https://example.com/\($0)" }), "every link annotated")
    }

    /// The kinds the release gained around formulas (a quote holding a code
    /// box, a quoted item, a display formula in a footnote): every formula
    /// found on its block's scratch page and drawn once, as outlines inside
    /// its placeholder; the code box keeps its text; the link-text formula in
    /// the quoted item stays inside its link, in the link's colour, and is
    /// underlined as its words (the window's rows: x keeps clear of them).
    func testFormulasInAQuoteWithCodeAQuotedItemAndANotePrintAsOutlines() async throws {
        let markdown = """
            > Before $x^2 + y^2$ the code.
            >
            > ```swift
            > let answer = 42
            > ```
            >
            > After $\\sqrt{2}$ the code.

            > - an item [see $x$ link](https://e.com/q) here

            Claim[^1].

            [^1]: A note with a display formula:

                $$\\int_0^1 x\\,dx = \\frac{1}{2}$$
            """
        for theme in [nil, nord] as [MarkdownTheme?] {
            let options = options(theme)
            let ground = options.palette.formulaPage
            PrintedFormula.work.reset()
            let data = try await export(markdown, options)
            let pdf = try XCTUnwrap(PDFDocument(data: data))
            XCTAssertEqual(pdf.pageCount, 1)
            let page = try XCTUnwrap(try pages(data).first)
            let found = placeholders(page)
            XCTAssertEqual(found.count, 4, "four formulas, four placeholders")
            XCTAssertEqual(PrintedFormula.work.formulasPlaced.count, 4, "each found on its block's scratch page")
            XCTAssertEqual(PrintedFormula.work.formulasDrawn.count, 4, "each drawn once")
            for rect in found {
                XCTAssertGreaterThan(ink(try raster(page, rect, background: ground), background: ground), 40,
                                     "outlines inside the placeholder at \(rect)")
            }
            XCTAssertTrue(try XCTUnwrap(pdf.string).contains("let answer = 42"), "the code box keeps its text")
            // The quoted item's link formula.
            let pdfPage = try XCTUnwrap(pdf.page(at: 0))
            let box = try XCTUnwrap(pdf.findString("see", withOptions: [.literal]).first).bounds(for: pdfPage)
            let rect = try XCTUnwrap(found.filter { $0.minY < box.maxY && $0.maxY > box.minY }
                .min { abs($0.midX - box.midX) < abs($1.midX - box.midX) })
            let link = try XCTUnwrap(pdfPage.annotations.first { $0.url?.absoluteString == "https://e.com/q" })
            XCTAssertTrue(link.bounds.insetBy(dx: -0.5, dy: -0.5).contains(rect), "the formula is in its link")
            // In the colour its link's words take in a quote (measured on
            // their ink, as the underline pin does).
            let words = try XCTUnwrap(inkColour(try raster(page, box, background: ground), background: ground))
            assertColour(inkColour(try raster(page, rect, background: ground), background: ground),
                         is: NSColor(srgbRed: words.r, green: words.g, blue: words.b, alpha: 1),
                         "in its words' colour")
            try assertUnderlined(page, formula: rect, beside: box, before: true, after: true, options: options,
                                 "the quoted item's link formula")
        }
    }

    /// A document without a formula does no formula work at all — no
    /// placeholder, no scratch page, no formula drawn, nothing typeset —
    /// prices and a lone dollar included, and its PDF is written alike twice.
    func testADocumentWithoutFormulasDoesNoFormulaWork() async throws {
        let markdown = """
            # Prices

            It costs $5 and $10, a lone $ sign, `$x$` in code and \\$y\\$ escaped.

            > A quote [with a link](https://example.com).

            | a | b |
            |---|---|
            | $5 | $6 |
            """
        PrintedFormula.work.reset()
        PrintedLinks.scratches.reset()
        let typesets = MathFormula.typesetsForTesting
        let data = try await export(markdown, options())
        XCTAssertEqual(PrintedFormula.work.total, 0, "no formula work")
        XCTAssertEqual(MathFormula.typesetsForTesting, typesets, "nothing typeset")
        XCTAssertEqual(PrintedLinks.scratches.count, 1, "the link's own scratch page, as before")
        XCTAssertEqual(try pages(data).flatMap(placeholders).count, 0)
        let again = try await export(markdown, options())
        XCTAssertEqual(Self.normalized(data), Self.normalized(again))
        // The control: one formula does formula work.
        PrintedFormula.work.reset()
        _ = try await export(markdown + "\n\nAnd $x$.", options())
        XCTAssertGreaterThan(PrintedFormula.work.total, 0, "the counter counts")
    }

    private static func normalized(_ data: Data) -> Data {
        var text = String(decoding: data, as: UTF8.self)
        for pattern in [#"/CreationDate \(D:[^)]*\)"#, #"/ModDate \(D:[^)]*\)"#,
                        #"/ID \[\s*<[0-9a-fA-F]+>\s*<[0-9a-fA-F]+>\s*\]"#] {
            text = text.replacingOccurrences(of: pattern, with: "", options: .regularExpression)
        }
        return Data(text.utf8)
    }

    /// The page generator draws every block through `PrintedFormula.render`
    /// (its formulas over it), finds a page's formulas before it draws the
    /// page, and runs as one print job writing glyph forms; the printable
    /// views make every formula through `PrintedFormula` — no formula
    /// picture is left in the export file.
    func testThePagesDrawEveryBlockThroughPrintedFormula() throws {
        let file = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("QuickMD/MarkdownExport.swift")
        let code = ExportOptionsTests.code(try String(contentsOf: file, encoding: .utf8).components(separatedBy: "\n"))
        func count(_ pattern: String, in text: String) -> Int {
            (try? NSRegularExpression(pattern: pattern))?.numberOfMatches(
                in: text, range: NSRange(text.startIndex..., in: text)) ?? -1
        }
        let start = try XCTUnwrap(code.range(of: "private static func generatePages("))
        let generator = String(code[start.lowerBound...])
        XCTAssertEqual(count(#"PrintedFormula\.render\("#, in: generator), 4,
                       "a table's slice, a tall row's header band and rows, every other block")
        XCTAssertEqual(count(#"\.render \{"#, in: generator), 0, "no block drawn past PrintedFormula.render")
        XCTAssertEqual(count(#"PrintedFormula\.locate\(unfound\)"#, in: generator), 1, "a page's formulas found first")
        XCTAssertEqual(count(#"PrintedFormula\.printsGlyphForms\(into: pdfContext\)"#, in: generator), 1)
        XCTAssertEqual(count(#"PrintedFormula\.job \{ generatePages\("#, in: code), 1, "one job per export")
        XCTAssertEqual(count(#"PrintedFormula\.inline\("#, in: code), 1, "every inline formula a placeholder")
        XCTAssertEqual(count(#"PrintedFormula\.display\("#, in: code), 1, "every display formula a placeholder")
        XCTAssertEqual(count(#"MathFormula\.(render|rendered)\("#, in: code), 0, "no formula picture in print")
    }

    // MARK: - A paragraph's linked formulas read it once (1.18)

    /// `markdown`'s first block, a paragraph, as the renderer gives it.
    private func paragraphText(_ markdown: String) throws -> AttributedString {
        let options = ExportOptions.standard(fonts: .system)
        let block = try XCTUnwrap(MarkdownBlockParser(theme: options.theme, fontScale: 1).parse(markdown).first)
        guard case .text(let attributed) = block.content else {
            XCTFail("not a paragraph: \(markdown)")
            throw CancellationError()
        }
        return attributed
    }

    /// One paragraph of `count` linked formulas, each its own link.
    private func linkedFormulas(_ count: Int) -> String {
        (0..<count).map { "[$x_{\($0)}$](https://example.com/\($0))" }.joined(separator: " ") + "\n"
    }

    /// What the page reads of a paragraph for its linked formulas' underlines
    /// grows with the paragraph, never with the paragraph times its formulas:
    /// four times the formulas, about four times the characters and scalars
    /// read (each formula walked the rest of its paragraph, all the text
    /// before it and the paragraph for its first strong character until
    /// 1.18: sixteen times; 2,000 linked formulas in one paragraph took 21 s
    /// of a 22 s export). `readingSteps` holds that first-strong scan too
    /// (here it finds none and reads every scalar outside the formulas):
    /// that scan made once per formula again fails this test.
    func testALinkedFormulaReadsItsParagraphOnceNotOncePerFormula() throws {
        let palette = options().palette
        func steps(_ count: Int) throws -> (following: Int, reading: Int) {
            let paragraph = PrintedText.naturalLines(try paragraphText(linkedFormulas(count)))
            PrintedFormula.work.reset()
            _ = PrintableMath.text(from: paragraph, palette: palette, column: PrintableMath.columnWidth)
            return (PrintedFormula.work.followingSteps.count, PrintedFormula.work.readingSteps.count)
        }
        let small = try steps(40), large = try steps(160)
        XCTAssertGreaterThan(small.following, 0, "the paragraph's characters are read")
        XCTAssertGreaterThan(small.reading, 0, "the paragraph's scalars are read")
        XCTAssertLessThan(Double(large.following) / Double(small.following), 6,
                          "characters read for what follows: \(small.following) -> \(large.following)")
        XCTAssertLessThan(Double(large.reading) / Double(small.reading), 6,
                          "scalars read for the words' direction: \(small.reading) -> \(large.reading)")
    }

    /// Every linked formula's reading of its paragraph is the walks' own
    /// (1.17's, written out here): what follows it to its paragraph's end,
    /// a hard break after it, and the direction of it and of the words and
    /// runs on each side — in left-to-right and right-to-left text, with
    /// digits, combining marks, hard breaks, formulas side by side and words
    /// in the link — read once per paragraph or alone.
    func testEveryLinkedFormulaReadsItsParagraphAsTheWalksDid() throws {
        let palette = options().palette
        let paragraphs = [
            "a [$x$](https://e.com/1) b [$y$](https://e.com/2) c",
            "[$x_1$](https://e.com/1) [$x_2$](https://e.com/2)[$x_3$](https://e.com/3)",
            "שלום [$x^2$](https://e.com/1) עוד [$y$](https://e.com/2) end",
            "שלום [$x^2$١٢](https://e.com/1) עוד.",
            "- שלום [$x^2$ hello](https://e.com/1) עוד.",
            "טקסט [$y^2$ שלום](https://e.com/1) עוד [$z$](https://e.com/2)",
            "line one [$a$](https://e.com/1)\\\nline two [$b$](https://e.com/2) more\\\n[$c$](https://e.com/3)",
            "שָׁלוֹם [$x$](https://e.com/1) é́ [$y$](https://e.com/2) 12 [$z$](https://e.com/3) ٣",
            "[see $x$ here](https://e.com/1) and [$y$ there](https://e.com/2), then $w$ and [$v$](https://e.com/3)",
            "مرحبا [$x$](https://e.com/1)",
            "[$x$](https://e.com/1) 🙂 [$y$](https://e.com/2) \u{200E} [$z$](https://e.com/3) \u{2067}abc\u{2069}",
        ]
        var checked = 0
        for markdown in paragraphs {
            let text = try paragraphText(markdown + "\n")
            let shared = PrintedFormula.LinkUnderline.Surroundings(text)
            var index = text.startIndex
            for piece in InlineMathSegmenter.pieces(of: text) {
                guard let end = text.characters.index(index, offsetBy: piece.length, limitedBy: text.endIndex) else {
                    break
                }
                defer { index = end }
                guard case .math = piece.segment, let run = text[index..<end].runs.first, run.link != nil else {
                    continue
                }
                let expected = try XCTUnwrap(Walked(run: run, in: text, from: index, to: end), markdown)
                for surroundings in [shared, nil] {
                    let link = try XCTUnwrap(PrintedFormula.LinkUnderline(run: run, in: text, from: index, to: end,
                                                                          palette: palette,
                                                                          surroundings: surroundings), markdown)
                    let got = Walked(breakFollows: link.breakFollows, charactersFollowing: link.charactersFollowing,
                                     reading: PrintedFormula.LinkUnderline.Reading(
                                        formula: link.rightToLeft, before: link.wordsBeforeRightToLeft,
                                        after: link.wordsAfterRightToLeft, runBefore: link.runBeforeRightToLeft,
                                        runAfter: link.runAfterRightToLeft))
                    XCTAssertEqual(got, expected, "\(markdown), formula \(checked)")
                    checked += 1
                }
            }
        }
        XCTAssertEqual(checked, 2 * 24, "every paragraph's linked formulas were asked, shared and alone")
    }

    /// 1.17's walks, per formula (`LinkUnderline.init` and `reading`): the
    /// reference the one pass per paragraph is held to.
    private struct Walked: Equatable {
        var breakFollows: Bool
        var charactersFollowing: Int
        var reading: PrintedFormula.LinkUnderline.Reading

        init(breakFollows: Bool, charactersFollowing: Int, reading: PrintedFormula.LinkUnderline.Reading) {
            self.breakFollows = breakFollows
            self.charactersFollowing = charactersFollowing
            self.reading = reading
        }

        init?(run: AttributedString.Runs.Run, in text: AttributedString, from start: AttributedString.Index,
              to end: AttributedString.Index) {
            var breaks = false, follows = 0
            for character in text.characters[end...] {
                if character == "\n" || character == "\r\n" || character == "\u{2029}" { break }
                if character == "\u{2028}" { breaks = true; break }
                if !character.isWhitespace && character != "\u{FFFC}" { follows += 1 }
            }
            let embedded = run[TextDirectionAttribute.self] != nil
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
            var touchingBefore: Bool?
            for run in text[text.startIndex..<start].runs where !PrintedText.isFormula(run) {
                for scalar in text[run.range].unicodeScalars {
                    if scalar == lineBreak { before = nil; touchingBefore = nil; continue }
                    if PrintedFormula.LinkUnderline.isCombiningMark(scalar) { continue }
                    let found = strong(scalar)
                    touchingBefore = found ?? (PrintedFormula.LinkUnderline.isDigit(scalar) ? false : nil)
                    if let found { before = found }
                }
            }
            var after: Bool?
            var touchingAfter: Bool?
            var first = true
            search: for run in text[end..<text.endIndex].runs where !PrintedText.isFormula(run) {
                for scalar in text[run.range].unicodeScalars {
                    if scalar == lineBreak { break search }
                    let found = strong(scalar)
                    if first {
                        touchingAfter = found ?? (PrintedFormula.LinkUnderline.isDigit(scalar) ? false : nil)
                        first = false
                    }
                    if let found { after = found; break search }
                }
            }
            let left = before ?? base, right = after ?? base
            self.init(breakFollows: breaks, charactersFollowing: follows,
                      reading: PrintedFormula.LinkUnderline.Reading(
                        formula: left == right ? left : base, before: left, after: right,
                        runBefore: touchingBefore ?? (before == false ? false : base),
                        runAfter: touchingAfter ?? (after == false ? false : base)))
        }
    }
}

private extension PDFDocument {
    /// Every web link annotation's URL, page by page.
    var allLinks: [String] {
        (0..<pageCount).flatMap { index in
            (page(at: index)?.annotations ?? []).filter { $0.type == "Link" }.compactMap { $0.url?.absoluteString }
        }
    }
}

/// Where a typeset formula's lines are (shared by the print tests and
/// `MathEngineTests`).
enum TypesetLines {
    /// The x span (points, in the formula's image) of the first line that
    /// holds `text`: its pen position and advance.
    static func span(of text: String, in typeset: MathFormula.Typeset) -> ClosedRange<CGFloat>? {
        func find(_ display: MTDisplay, at origin: CGPoint) -> ClosedRange<CGFloat>? {
            let position = CGPoint(x: origin.x + display.position.x, y: origin.y + display.position.y)
            if let line = display as? MTCTLineDisplay {
                return (line.attributedString?.string ?? "").contains(text)
                    ? position.x...(position.x + line.width) : nil
            }
            for child in MathFormula.children(of: display) {
                if let found = find(child, at: position) { return found }
            }
            return nil
        }
        return find(typeset.display, at: .zero)
    }
}

/// What a PDF holds, read through Core Graphics' own parser (`CGPDFDocument`,
/// `CGPDFScanner`) — never the writer's spelling of it: a test pins roles,
/// and how an OS's PDF writer spells an object, compresses a stream or
/// names a resource is not one (constraint 28). Shared by the print tests
/// and `MathEngineTests`.
enum PDFObjects {
    /// The document's pages and every form XObject they use — directly or
    /// inside another form — each once, however many resources name it:
    /// `(stream, its resources)`; a page's stream is nil (its content).
    /// A page (`form` nil), or a form used on `page` (the first page that
    /// uses it).
    private typealias Content = (page: CGPDFPage, form: CGPDFStreamRef?, resources: CGPDFDictionaryRef?)

    private static func contents(of document: CGPDFDocument) -> [Content] {
        var result: [Content] = []
        var seen = Set<CGPDFStreamRef>()
        func forms(in resources: CGPDFDictionaryRef?, on page: CGPDFPage) {
            var objects: CGPDFDictionaryRef?
            guard let resources, CGPDFDictionaryGetDictionary(resources, "XObject", &objects), let objects else { return }
            var found: [CGPDFStreamRef] = []
            CGPDFDictionaryApplyBlock(objects, { _, value, _ in
                var stream: CGPDFStreamRef?, subtype: UnsafePointer<CChar>?
                if CGPDFObjectGetValue(value, .stream, &stream), let stream,
                   let dictionary = CGPDFStreamGetDictionary(stream),
                   CGPDFDictionaryGetName(dictionary, "Subtype", &subtype), let subtype,
                   String(cString: subtype) == "Form" {
                    found.append(stream)
                }
                return true
            }, nil)
            for stream in found where seen.insert(stream).inserted {
                var own: CGPDFDictionaryRef?
                if let dictionary = CGPDFStreamGetDictionary(stream) {
                    _ = CGPDFDictionaryGetDictionary(dictionary, "Resources", &own)
                }
                result.append((page, stream, own))
                forms(in: own, on: page)
            }
        }
        for index in 0..<document.numberOfPages {
            guard let page = document.page(at: index + 1), let dictionary = page.dictionary else { continue }
            var resources: CGPDFDictionaryRef?
            _ = CGPDFDictionaryGetDictionary(dictionary, "Resources", &resources)
            result.append((page, nil, resources))
            forms(in: resources, on: page)
        }
        return result
    }

    private static func document(_ data: Data) -> CGPDFDocument? {
        CGDataProvider(data: data as CFData).flatMap { CGPDFDocument($0) }
    }

    /// How many form XObjects the pages use (each once).
    static func forms(in data: Data) -> Int {
        guard let document = document(data) else { return -1 }
        return contents(of: document).filter { $0.form != nil }.count
    }

    /// The fonts the pages and their forms use (each resource once): what
    /// text the PDF can hold.
    static func fontNames(in data: Data) -> [String] {
        guard let document = document(data) else { return [] }
        var names: [String] = []
        for content in contents(of: document) {
            var fonts: CGPDFDictionaryRef?
            guard let resources = content.resources, CGPDFDictionaryGetDictionary(resources, "Font", &fonts),
                  let fonts else { continue }
            CGPDFDictionaryApplyBlock(fonts, { key, value, _ in
                var font: CGPDFDictionaryRef?, base: UnsafePointer<CChar>?
                if CGPDFObjectGetValue(value, .dictionary, &font), let font,
                   CGPDFDictionaryGetName(font, "BaseFont", &base), let base {
                    names.append(String(cString: base))
                } else {
                    names.append(String(cString: key))
                }
                return true
            }, nil)
        }
        return names
    }

    /// The number of components of every ICC-based colour space the pages
    /// and their forms use — named in their resources, a form's group, an
    /// image's own (1: a grey profile of its own).
    static func iccComponents(in data: Data) -> [Int] {
        guard let document = document(data) else { return [] }
        var components: [Int] = []
        func icc(_ array: CGPDFArrayRef) {
            var name: UnsafePointer<CChar>?, stream: CGPDFStreamRef?, count: CGPDFInteger = 0
            if CGPDFArrayGetName(array, 0, &name), let name, String(cString: name) == "ICCBased",
               CGPDFArrayGetStream(array, 1, &stream), let stream,
               let dictionary = CGPDFStreamGetDictionary(stream),
               CGPDFDictionaryGetInteger(dictionary, "N", &count) {
                components.append(count)
            }
        }
        func space(in dictionary: CGPDFDictionaryRef, _ key: String) {
            var array: CGPDFArrayRef?
            if CGPDFDictionaryGetArray(dictionary, key, &array), let array { icc(array) }
        }
        for content in contents(of: document) {
            if let form = content.form, let dictionary = CGPDFStreamGetDictionary(form) {
                var group: CGPDFDictionaryRef?
                if CGPDFDictionaryGetDictionary(dictionary, "Group", &group), let group { space(in: group, "CS") }
            }
            guard let resources = content.resources else { continue }
            var spaces: CGPDFDictionaryRef?
            if CGPDFDictionaryGetDictionary(resources, "ColorSpace", &spaces), let spaces {
                CGPDFDictionaryApplyBlock(spaces, { _, value, _ in
                    var array: CGPDFArrayRef?
                    if CGPDFObjectGetValue(value, .array, &array), let array { icc(array) }
                    return true
                }, nil)
            }
            var objects: CGPDFDictionaryRef?
            if CGPDFDictionaryGetDictionary(resources, "XObject", &objects), let objects {
                CGPDFDictionaryApplyBlock(objects, { _, value, _ in
                    var stream: CGPDFStreamRef?
                    if CGPDFObjectGetValue(value, .stream, &stream), let stream,
                       let dictionary = CGPDFStreamGetDictionary(stream) { space(in: dictionary, "ColorSpace") }
                    return true
                }, nil)
            }
        }
        return components
    }

    /// Every part of a path the pages and their forms FILL that has no area
    /// (a subpath whose points are on one spot or one line — a mark, alone
    /// or among a glyph's contours): the fill alpha it is painted at — the
    /// `ca` of the graphics state in force, 1 when none is set. The PDF
    /// rules let a reader paint such a part as device pixels (Ghostscript
    /// does: a dot), so one that is not at alpha 0 is ink outside the glyphs.
    static func fillsOfNoArea(in data: Data) -> [CGFloat] {
        guard let document = document(data), let table = CGPDFOperatorTableCreate() else { return [] }
        defer { CGPDFOperatorTableRelease(table) }
        final class Scan {
            var alpha: CGFloat = 1
            var saved: [CGFloat] = []
            /// The finished subpaths' boxes, and the one being drawn with
            /// its segment count (a lone move paints nothing).
            var subpaths: [CGRect] = []
            var current: (box: CGRect, segments: Int)?
            var fills: [CGFloat] = []
            func move(_ point: CGPoint) {
                finish()
                current = (CGRect(origin: point, size: .zero), 0)
            }
            func segment(_ points: [CGPoint]) {
                var drawn = current ?? (CGRect(origin: points[0], size: .zero), 0)
                for point in points { drawn.box = drawn.box.union(CGRect(origin: point, size: .zero)) }
                drawn.segments += 1
                current = drawn
            }
            func finish() {
                if let current, current.segments > 0 { subpaths.append(current.box) }
                current = nil
            }
            func fill() {
                finish()
                fills += subpaths.filter { $0.width == 0 || $0.height == 0 }.map { _ in alpha }
                subpaths = []
            }
            func discard() {
                subpaths = []
                current = nil
            }
        }
        CGPDFOperatorTableSetCallback(table, "q") { _, info in
            let scan = Unmanaged<Scan>.fromOpaque(info!).takeUnretainedValue()
            scan.saved.append(scan.alpha)
        }
        CGPDFOperatorTableSetCallback(table, "Q") { _, info in
            let scan = Unmanaged<Scan>.fromOpaque(info!).takeUnretainedValue()
            if let last = scan.saved.popLast() { scan.alpha = last }
        }
        CGPDFOperatorTableSetCallback(table, "gs") { scanner, info in
            let scan = Unmanaged<Scan>.fromOpaque(info!).takeUnretainedValue()
            var name: UnsafePointer<CChar>?
            guard CGPDFScannerPopName(scanner, &name), let name,
                  let object = CGPDFContentStreamGetResource(CGPDFScannerGetContentStream(scanner), "ExtGState", name)
            else { return }
            var state: CGPDFDictionaryRef?, alpha: CGPDFReal = 1
            if CGPDFObjectGetValue(object, .dictionary, &state), let state,
               CGPDFDictionaryGetNumber(state, "ca", &alpha) {
                scan.alpha = alpha
            }
        }
        CGPDFOperatorTableSetCallback(table, "m") { scanner, info in
            let scan = Unmanaged<Scan>.fromOpaque(info!).takeUnretainedValue()
            var v = [CGPDFReal](repeating: 0, count: 2)
            for i in (0..<2).reversed() where !CGPDFScannerPopNumber(scanner, &v[i]) { return }
            scan.move(CGPoint(x: v[0], y: v[1]))
        }
        CGPDFOperatorTableSetCallback(table, "l") { scanner, info in
            let scan = Unmanaged<Scan>.fromOpaque(info!).takeUnretainedValue()
            var v = [CGPDFReal](repeating: 0, count: 2)
            for i in (0..<2).reversed() where !CGPDFScannerPopNumber(scanner, &v[i]) { return }
            scan.segment([CGPoint(x: v[0], y: v[1])])
        }
        for op in ["v", "y"] {
            CGPDFOperatorTableSetCallback(table, op) { scanner, info in
                let scan = Unmanaged<Scan>.fromOpaque(info!).takeUnretainedValue()
                var v = [CGPDFReal](repeating: 0, count: 4)
                for i in (0..<4).reversed() where !CGPDFScannerPopNumber(scanner, &v[i]) { return }
                scan.segment([CGPoint(x: v[0], y: v[1]), CGPoint(x: v[2], y: v[3])])
            }
        }
        CGPDFOperatorTableSetCallback(table, "c") { scanner, info in
            let scan = Unmanaged<Scan>.fromOpaque(info!).takeUnretainedValue()
            var v = [CGPDFReal](repeating: 0, count: 6)
            for i in (0..<6).reversed() where !CGPDFScannerPopNumber(scanner, &v[i]) { return }
            scan.segment([CGPoint(x: v[0], y: v[1]), CGPoint(x: v[2], y: v[3]), CGPoint(x: v[4], y: v[5])])
        }
        CGPDFOperatorTableSetCallback(table, "h") { _, info in
            let scan = Unmanaged<Scan>.fromOpaque(info!).takeUnretainedValue()
            if let current = scan.current { scan.segment([current.box.origin]) }
        }
        CGPDFOperatorTableSetCallback(table, "re") { scanner, info in
            let scan = Unmanaged<Scan>.fromOpaque(info!).takeUnretainedValue()
            var v = [CGPDFReal](repeating: 0, count: 4)
            for i in (0..<4).reversed() where !CGPDFScannerPopNumber(scanner, &v[i]) { return }
            scan.move(CGPoint(x: v[0], y: v[1]))
            scan.segment([CGPoint(x: v[0] + v[2], y: v[1] + v[3])])
            scan.finish()
        }
        for op in ["f", "F", "f*", "B", "B*", "b", "b*"] {
            CGPDFOperatorTableSetCallback(table, op) { _, info in
                Unmanaged<Scan>.fromOpaque(info!).takeUnretainedValue().fill()
            }
        }
        for op in ["n", "S", "s"] {
            CGPDFOperatorTableSetCallback(table, op) { _, info in
                Unmanaged<Scan>.fromOpaque(info!).takeUnretainedValue().discard()
            }
        }
        var fills: [CGFloat] = []
        for content in contents(of: document) {
            let pageStream = CGPDFContentStreamCreateWithPage(content.page)
            defer { CGPDFContentStreamRelease(pageStream) }
            let stream: CGPDFContentStreamRef
            if let form = content.form {
                guard let resources = content.resources else {
                    fills += Self.noAreaFillsWithoutResources(form)
                    continue
                }
                stream = CGPDFContentStreamCreateWithStream(form, resources, pageStream)
            } else {
                stream = CGPDFContentStreamRetain(pageStream)
            }
            let state = Scan()
            let scanner = CGPDFScannerCreate(stream, table, Unmanaged.passUnretained(state).toOpaque())
            CGPDFScannerScan(scanner)
            CGPDFScannerRelease(scanner)
            CGPDFContentStreamRelease(stream)
            fills += state.fills
        }
        return fills
    }

    /// A form without resources (none of ours: every Core Graphics form
    /// names its colour space): reported as one fill at alpha 1 when it has
    /// content, so the check never passes by not reading it.
    private static func noAreaFillsWithoutResources(_ form: CGPDFStreamRef) -> [CGFloat] {
        var format = CGPDFDataFormat.raw
        guard let data = CGPDFStreamCopyData(form, &format) as Data?, !data.isEmpty else { return [] }
        return [1]
    }
}

// MARK: - Formulas in an aligned paragraph (#68 T6)

extension PrintedFormulaTests {

    /// A centred and a right-aligned paragraph with two inline formulas
    /// each print every formula as its own outlines on its placeholder (the
    /// position check of `testEveryFormulaPrintsAsOutlinesOnItsPlaceholder`),
    /// and the placeholders stand among the line's words where the line is
    /// lined up: the centred line centred on the column, the right one
    /// ending at its edge, each formula between the words around it.
    func testFormulasInAnAlignedParagraphPrintOnTheirPlaceholders() async throws {
        let first = #"E = mc^2"#, second = #"\frac{a_1}{b_2}"#
        let markdown = """
            <div align="center">

            Ctop $\(first)$ cmid $\(second)$ cend.

            </div>

            <div align="right">

            Rtop $\(first)$ rmid $\(second)$ rend.

            </div>
            """
        let options = options()
        let data = try await export(markdown, options)
        let page = try XCTUnwrap(try pages(data).first)
        let pdf = try XCTUnwrap(PDFDocument(data: data))
        var found = placeholders(page)
        XCTAssertEqual(found.count, 4, "two formulas on each line")
        var printed: [(String, MathFormula.Typeset, CGRect)] = []
        for latex in [first, second, first, second] {
            let typeset = try inline(latex)
            guard let rect = take(typeset.size, from: &found) else {
                XCTFail("\(latex): no placeholder of its size")
                continue
            }
            printed.append((latex, typeset, rect))
        }
        for (latex, typeset, rect) in printed {
            let own = try ownDrawing(typeset, in: rect)
            XCTAssertGreaterThan(ink(own), 40, "\(latex): draws")
            XCTAssertLessThan(differing(try raster(page, rect), own), 0.02, "\(latex): its own outlines, in place")
        }
        guard printed.count == 4 else { return }
        func word(_ text: String) throws -> CGRect {
            let selection = try XCTUnwrap(pdf.findString(text, withOptions: []).first, text)
            return selection.bounds(for: try XCTUnwrap(selection.pages.first))
        }
        let width = try XCTUnwrap(pdf.page(at: 0)).bounds(for: .mediaBox).width
        let margin = (width - PrintableMath.columnWidth) / 2
        for (index, words) in [["Ctop", "cmid", "cend."], ["Rtop", "rmid", "rend."]].enumerated() {
            let (top, mid, end) = (try word(words[0]), try word(words[1]), try word(words[2]))
            let (a, b) = (printed[2 * index].2, printed[2 * index + 1].2)
            XCTAssertLessThan(top.maxX, a.minX, words[0])
            XCTAssertLessThan(a.maxX, mid.minX, words[1])
            XCTAssertLessThan(mid.maxX, b.minX, words[1])
            XCTAssertLessThan(b.maxX, end.minX, words[2])
            XCTAssertEqual(a.midY, top.midY, accuracy: 8, "\(words[0]): on its line")
            if index == 0 {
                XCTAssertEqual((top.minX + end.maxX) / 2, width / 2, accuracy: 1.5, "centred on the column")
            } else {
                XCTAssertEqual(end.maxX, width - margin, accuracy: 1.5, "at the column's right edge")
            }
        }
    }
}
