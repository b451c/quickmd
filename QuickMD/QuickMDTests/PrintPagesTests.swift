import XCTest
import SwiftUI
import AppKit
import PDFKit

/// The PDF outline and page numbers of Export as PDF (v1.17, T3c). The page
/// generator (MarkdownExport.swift, outside the suite by design) only calls
/// what is tested here: `PDFOutlinePlan` (which heading, which page, which
/// y, which parent), `PDFOutlineWriter` (CoreGraphics' outline and title,
/// and that the pages are drawn exactly as without them) and `PageNumbers`
/// (what, where, in which colour and font).
///
/// Negative controls (each made by hand once, each fails a test here): the
/// plan finding headings by slice index instead of block id →
/// `testADroppedBlockNeitherShiftsNorLosesTheOtherBookmarks`; a heading
/// nested under one of its own level → `testHeadingsNestByLevel`; nesting
/// under the last heading whatever its level →
/// `testASkippedLevelHangsUnderTheNearestShallowerHeading`;
/// a heading placed by the slice AT its block index instead of the slice OF
/// its block → `testAHeadingMovedToTheNextPageIsFoundThere`; the destination without the
/// top margin → `testTheWriterAddsTheOutlineAndTitleAndKeepsThePages`; the
/// number drawn at the page's bottom edge instead of the margin's middle →
/// `testThePageNumberSitsInTheMiddleOfTheBottomMargin`; a one-page document
/// numbered → `testOnlyADocumentOfSeveralPagesIsNumbered`; the number in the
/// text colour → `testThePageNumberIsDrawnInTheSecondaryTextColour`; Export
/// without the outline → `testExportHasTheOutlineAlwaysAndNumbersWhenAsked`.
@MainActor
final class PrintPagesTests: XCTestCase {

    typealias Heading = PDFOutlinePlan.Heading
    typealias Node = PDFOutlinePlan.Node

    private func heading(_ id: String, _ level: Int, _ title: String? = nil) -> Heading {
        Heading(id: id, level: level, title: title ?? id)
    }

    /// One measured block per id, each its own slice on page 0 at y = 10 ×
    /// its index (enough to tell them apart).
    private func flat(_ ids: [String]) -> [PrintRhythm.Slice] {
        ids.indices.map { PrintRhythm.Slice(block: $0, offset: 0, height: 5, page: 0, y: CGFloat($0) * 10) }
    }

    /// The tree as "title(children…)" — order, nesting and nothing else.
    private func shape(_ nodes: [Node]) -> String {
        nodes.map { node in node.children.isEmpty ? node.title : "\(node.title)(\(shape(node.children)))" }
            .joined(separator: " ")
    }

    // MARK: The plan

    func testHeadingsNestByLevel() {
        let ids = ["a", "b", "c", "d", "e", "f"]
        let plan = PDFOutlinePlan.plan(headings: [heading("a", 1), heading("b", 2), heading("c", 3),
                                                  heading("d", 2), heading("e", 1), heading("f", 2)],
                                       measuredIDs: ids, slices: flat(ids))
        XCTAssertEqual(shape(plan), "a(b(c) d) e(f)")
        XCTAssertEqual(plan[0].children[1].y, 30, "each bookmark at its block's top")
    }

    func testASkippedLevelHangsUnderTheNearestShallowerHeading() {
        let ids = ["h1", "h3", "h2", "h4", "h3b"]
        let plan = PDFOutlinePlan.plan(headings: [heading("h1", 1), heading("h3", 3), heading("h2", 2),
                                                  heading("h4", 4), heading("h3b", 3)],
                                       measuredIDs: ids, slices: flat(ids))
        XCTAssertEqual(shape(plan), "h1(h3 h2(h4 h3b))",
                       "H1 → H3 hangs under the H1; the H2 after it is the H3's sibling, not its child")
    }

    func testADocumentThatStartsDeeperKeepsItsHeadingsAtTheRoot() {
        let ids = ["x", "y", "t", "z"]
        let plan = PDFOutlinePlan.plan(headings: [heading("x", 2), heading("y", 3), heading("t", 1),
                                                  heading("z", 2)],
                                       measuredIDs: ids, slices: flat(ids))
        XCTAssertEqual(shape(plan), "x(y) t(z)", "H2s before any H1 at the root; a later H1 is a root too")
    }

    /// Duplicate titles are two bookmarks, each to its own place.
    func testDuplicateTitlesAreSeparateBookmarks() {
        let ids = ["n1", "n2"]
        let plan = PDFOutlinePlan.plan(headings: [heading("n1", 2, "Notes"), heading("n2", 2, "Notes")],
                                       measuredIDs: ids, slices: flat(ids))
        XCTAssertEqual(plan.map(\.title), ["Notes", "Notes"])
        XCTAssertEqual(plan.map(\.y), [0, 10])
    }

    /// A block whose measure failed is not printed: the slices index the
    /// MEASURED blocks. A dropped paragraph must not shift the headings
    /// after it, and a dropped heading has no bookmark — the ones under it
    /// go to the nearest shallower heading.
    func testADroppedBlockNeitherShiftsNorLosesTheOtherBookmarks() {
        // Parse: h1, p (dropped), h2a, h3 (dropped heading), h4, h2b.
        let measured = ["h1", "h2a", "h4", "h2b"]
        let slices = [
            PrintRhythm.Slice(block: 0, offset: 0, height: 20, page: 0, y: 0),
            PrintRhythm.Slice(block: 1, offset: 0, height: 20, page: 0, y: 100),
            PrintRhythm.Slice(block: 2, offset: 0, height: 20, page: 1, y: 0),
            PrintRhythm.Slice(block: 3, offset: 0, height: 20, page: 1, y: 200),
        ]
        let plan = PDFOutlinePlan.plan(headings: [heading("h1", 1), heading("h2a", 2), heading("h3", 3),
                                                  heading("h4", 4), heading("h2b", 2)],
                                       measuredIDs: measured, slices: slices)
        XCTAssertEqual(shape(plan), "h1(h2a(h4) h2b)")
        XCTAssertEqual(plan[0].children[0].children[0].page, 1, "h4 is measured block 2: page 1")
        XCTAssertEqual(plan[0].children[1].y, 200, "h2b is measured block 3")
    }

    /// Keep-with-next moves a heading to the next page with the block after
    /// it; the bookmark follows the pagination, never the source order.
    func testAHeadingMovedToTheNextPageIsFoundThere() {
        let blocks = [
            PrintRhythm.Block(height: 600, spacingAbove: 0, keepsWithNext: false),
            PrintRhythm.Block(height: 30, spacingAbove: 20, keepsWithNext: true),    // the heading
            PrintRhythm.Block(height: 100, spacingAbove: 10, keepsWithNext: false),  // does not fit below
            PrintRhythm.Block(height: 900, spacingAbove: 10, keepsWithNext: false),  // sliced
            PrintRhythm.Block(height: 30, spacingAbove: 20, keepsWithNext: true),
        ]
        let slices = PrintRhythm.paginate(blocks, pageHeight: 712)
        let ids = ["p", "h", "q", "long", "end"]
        let plan = PDFOutlinePlan.plan(headings: [heading("h", 2), heading("end", 2)], measuredIDs: ids,
                                       slices: slices)
        XCTAssertEqual(plan.count, 2)
        XCTAssertEqual(plan[0].page, 1, "kept with the block after it, on the next page")
        XCTAssertEqual(plan[0].y, 0)
        let endSlice = try? XCTUnwrap(slices.first { $0.block == 4 })
        XCTAssertEqual(plan[1].page, endSlice?.page, "after a sliced block: where its slice says")
        XCTAssertEqual(plan[1].y, endSlice?.y)
    }

    /// The headings are the Contents sidebar's: `.heading` blocks of the
    /// export's own parse, with their shown titles — a heading inside a
    /// quote is listed since 1.17 (a leaf: `QuotedHeadings`; until then it
    /// was quote text), a heading inside a closed `<details>` is listed
    /// (print shows it open), markup is gone and a formula keeps its source,
    /// as Contents shows them.
    func testTheHeadingsAreTheOnesContentsLists() {
        let text = """
        # Guide

        > # In a quote

        ## Install **now**

        <details>
        <summary>More</summary>

        ### Inside a section

        </details>

        - an item

        ## Area $x^2$
        """
        let renderer = MarkdownRenderer(theme: MarkdownTheme.cached(for: .light))
        let blocks = MarkdownBlockParser(theme: MarkdownTheme.cached(for: .light)).parse(text)
        let headings = PDFOutlinePlan.headings(of: blocks, renderer: renderer)
        let contents = ToCEntry.entries(of: blocks)
        XCTAssertEqual(headings.map(\.id), contents.map(\.id), "exactly the Contents entries")
        XCTAssertEqual(headings.map(\.title), contents.map { $0.shownTitle(renderer: renderer) })
        XCTAssertEqual(headings.map(\.title), ["Guide", "In a quote", "Install now", "Inside a section", "Area $x^2$"])
        XCTAssertEqual(headings.map(\.level), [1, 1, 2, 3, 2])
        XCTAssertEqual(headings.map(\.opensSection), [true, false, true, true, true])
    }

    private func owned(_ id: String, _ level: Int) -> Heading {
        Heading(id: id, level: level, title: id, opensSection: false)
    }

    /// rev-t5a 3: a heading a list item owns (`1. # Step`) is never a parent:
    /// a leaf under the section that holds its list — the last heading that
    /// opens one — and the next heading nests as if it were not there:
    /// `# Top⏎1. # Step⏎## Next` is Top(Step Next), not Top Step(Next).
    /// Contents lists it so too (`ToCEntry.outlineLevel`).
    func testAnOwnedHeadingIsALeafUnderTheSectionThatHoldsItsList() {
        let renderer = MarkdownRenderer(theme: MarkdownTheme.cached(for: .light))
        let blocks = MarkdownBlockParser(theme: MarkdownTheme.cached(for: .light)).parse("# Top\n1. # Step\n## Next")
        let headings = PDFOutlinePlan.headings(of: blocks, renderer: renderer)
        XCTAssertEqual(headings.map(\.opensSection), [true, false, true])
        let ids = headings.map(\.id)
        XCTAssertEqual(shape(PDFOutlinePlan.plan(headings: headings, measuredIDs: ids, slices: flat(ids))),
                       "Top(Step Next)")

        func plan(_ headings: [Heading]) -> String {
            let ids = headings.map(\.id)
            return shape(PDFOutlinePlan.plan(headings: headings, measuredIDs: ids, slices: flat(ids)))
        }
        XCTAssertEqual(plan([heading("t", 1), owned("s", 1), heading("d", 3)]), "t(s d)")
        XCTAssertEqual(plan([heading("t", 1), heading("u", 2), owned("s", 1), heading("v", 3)]), "t(u(s v))")
        XCTAssertEqual(plan([owned("s", 2), heading("n", 2)]), "s n")
        XCTAssertEqual(plan([heading("t", 2), owned("s", 4), owned("r", 1), heading("n", 1)]), "t(s r) n")
    }

    // MARK: The writer

    /// A two-page PDF with selectable text in two fonts, as the generator
    /// writes the export's pages: with `title` in its info dictionary and
    /// `outline` set before it is closed (none: as Print writes it).
    private func twoPages(outline: [Node] = [], title: String? = nil) throws -> Data {
        let data = NSMutableData()
        var box = CGRect(x: 0, y: 0, width: 612, height: 792)
        let context = try XCTUnwrap(CGContext(consumer: XCTUnwrap(CGDataConsumer(data: data)), mediaBox: &box,
                                              PDFOutlineWriter.auxiliaryInfo(title: title)))
        for (index, text) in ["First page text", "Second page code"].enumerated() {
            context.beginPDFPage(nil)
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
            // The kept monospaced face: the bare factory, asked again right
            // after this helper's first call freed its font, can hand back nil.
            let font: NSFont = index == 0 ? .systemFont(ofSize: 14)
                : SystemMonospacedFonts.shared.font(size: 13, weight: .regular)
            NSAttributedString(string: text, attributes: [.font: font]).draw(at: NSPoint(x: 40, y: 700))
            NSGraphicsContext.restoreGraphicsState()
            context.endPDFPage()
        }
        PDFOutlineWriter.write(outline, to: context, pageHeight: 792, topMargin: 40)
        context.closePDF()
        return data as Data
    }

    /// The BaseFont of every font the pages use, page by page.
    private func fonts(_ data: Data) throws -> [[String]] {
        let document = try XCTUnwrap(CGPDFDocument(XCTUnwrap(CGDataProvider(data: data as CFData))))
        final class Names { var list: [String] = [] }
        return (1...document.numberOfPages).map { index in
            let names = Names()
            guard let page = document.page(at: index)?.dictionary else { return [] }
            var resources: CGPDFDictionaryRef?, fonts: CGPDFDictionaryRef?
            guard CGPDFDictionaryGetDictionary(page, "Resources", &resources), let resources,
                  CGPDFDictionaryGetDictionary(resources, "Font", &fonts), let fonts else { return [] }
            CGPDFDictionaryApplyBlock(fonts, { _, object, _ in
                var font: CGPDFDictionaryRef?, name: UnsafePointer<CChar>?
                if CGPDFObjectGetValue(object, .dictionary, &font), let font,
                   CGPDFDictionaryGetName(font, "BaseFont", &name), let name {
                    names.list.append(String(cString: name))
                }
                return true
            }, nil)
            return names.list.sorted()
        }
    }

    /// Every page rasterised (sRGB, raw bytes), `scale` pixels per point.
    private func pixels(_ data: Data, scale: Int = 1) throws -> [[UInt8]] {
        let document = try XCTUnwrap(CGPDFDocument(XCTUnwrap(CGDataProvider(data: data as CFData))))
        return try (1...document.numberOfPages).map { index in
            let page = try XCTUnwrap(document.page(at: index))
            let box = page.getBoxRect(.mediaBox)
            let width = Int(box.width) * scale, height = Int(box.height) * scale
            let context = try XCTUnwrap(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                                  bytesPerRow: width * 4,
                                                  space: XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB)),
                                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            context.scaleBy(x: CGFloat(scale), y: CGFloat(scale))
            context.drawPDFPage(page)
            let bytes = try XCTUnwrap(context.data).assumingMemoryBound(to: UInt8.self)
            return Array(UnsafeBufferPointer(start: bytes, count: width * height * 4))
        }
    }

    func testTheWriterAddsTheOutlineAndTitleAndKeepsThePages() throws {
        let plan = [Node(title: "Guide", level: 1, page: 0, y: 0, children: [
                        Node(title: "Install", level: 2, page: 0, y: 120, children: [
                            Node(title: "Details", level: 3, page: 1, y: 40)])]),
                    Node(title: "Appendix", level: 1, page: 1, y: 300)]
        let written = try twoPages(outline: plan, title: "My notes")
        let pdf = try XCTUnwrap(PDFDocument(data: written))
        let root = try XCTUnwrap(pdf.outlineRoot, "the PDF has an outline")
        XCTAssertEqual(root.numberOfChildren, 2)
        let guide = try XCTUnwrap(root.child(at: 0)), appendix = try XCTUnwrap(root.child(at: 1))
        XCTAssertEqual(guide.label, "Guide")
        XCTAssertEqual(appendix.label, "Appendix")
        let install = try XCTUnwrap(guide.child(at: 0))
        let details = try XCTUnwrap(install.child(at: 0))
        XCTAssertEqual(install.label, "Install")
        XCTAssertEqual(details.label, "Details")
        XCTAssertEqual(appendix.numberOfChildren, 0)

        func destination(_ item: PDFOutline) throws -> (page: Int, y: CGFloat) {
            let destination = try XCTUnwrap(item.destination)
            let page = try XCTUnwrap(destination.page)
            return (pdf.index(for: page), destination.point.y)
        }
        let headroom = PDFOutlineWriter.headroom
        XCTAssertEqual(try destination(guide).page, 0)
        XCTAssertEqual(try destination(guide).y, 792 - 40 - 0 + headroom, accuracy: 0.01,
                       "the block's top, below the top margin, plus the headroom")
        XCTAssertEqual(try destination(install).y, 792 - 40 - 120 + headroom, accuracy: 0.01)
        XCTAssertEqual(try destination(details).page, 1)
        XCTAssertEqual(try destination(details).y, 792 - 40 - 40 + headroom, accuracy: 0.01)
        XCTAssertEqual(try destination(appendix).page, 1)
        XCTAssertEqual(pdf.documentAttributes?[PDFDocumentAttribute.titleAttribute] as? String, "My notes")

        // The pages are those of the same PDF without outline and title:
        // same text, same fonts, same pixels; still searchable.
        let plain = try twoPages()
        let before = try XCTUnwrap(PDFDocument(data: plain))
        XCTAssertNil(before.outlineRoot, "Print's PDF: no outline")
        XCTAssertNil(before.documentAttributes?[PDFDocumentAttribute.titleAttribute], "Print's PDF: no title")
        XCTAssertEqual(pdf.pageCount, before.pageCount)
        for index in 0..<pdf.pageCount {
            XCTAssertEqual(pdf.page(at: index)?.string, before.page(at: index)?.string, "page \(index) text")
        }
        XCTAssertEqual(try fonts(written), try fonts(plain))
        XCTAssertFalse(try fonts(plain).joined().isEmpty, "the pages embed fonts")
        XCTAssertEqual(try pixels(written), try pixels(plain))
        XCTAssertEqual(pdf.findString("Second page", withOptions: []).count, 1, "searchable")
    }

    /// The destination never points above the page.
    func testADestinationStaysOnThePage() {
        let top = Node(title: "Top", level: 1, page: 0, y: 0)
        XCTAssertEqual(PDFOutlineWriter.destinationTop(of: top, pageHeight: 792, topMargin: 0), 792)
        XCTAssertEqual(PDFOutlineWriter.destinationTop(of: top, pageHeight: 792, topMargin: 40),
                       792 - 40 + PDFOutlineWriter.headroom)
    }

    /// No headings: no outline, the title alone.
    func testAPDFWithoutHeadingsGetsItsTitleOnly() throws {
        let pdf = try XCTUnwrap(PDFDocument(data: try twoPages(outline: [], title: "Plain")))
        XCTAssertNil(pdf.outlineRoot)
        XCTAssertEqual(pdf.documentAttributes?[PDFDocumentAttribute.titleAttribute] as? String, "Plain")
        XCTAssertNil(PDFOutlineWriter.auxiliaryInfo(title: nil))
        XCTAssertNil(PDFOutlineWriter.auxiliaryInfo(title: ""))
    }

    // MARK: Page numbers

    func testOnlyADocumentOfSeveralPagesIsNumbered() {
        XCTAssertFalse(PageNumbers.shows(pageCount: 1), "a lone 1 tells nothing")
        XCTAssertTrue(PageNumbers.shows(pageCount: 2))
        XCTAssertEqual(PageNumbers.text(page: 0), "1", "the first page is numbered too")
        XCTAssertEqual(PageNumbers.text(page: 11), "12")
    }

    /// Centred across the page and in the bottom margin, never in the
    /// content area — so nothing a block draws can meet it, and nothing moves.
    func testThePageNumberSitsInTheMiddleOfTheBottomMargin() {
        let content = CGRect(x: 40, y: 40, width: 532, height: 712)
        for size in [CGSize(width: 6, height: 12), CGSize(width: 18.5, height: 12.2), CGSize(width: 30, height: 14)] {
            let rect = PageNumbers.rect(for: size, pageWidth: 612, bottomMargin: 40)
            XCTAssertEqual(rect.midX, 306, accuracy: 0.5, "centred across the page")
            XCTAssertEqual(rect.midY, 20, accuracy: 0.5, "in the middle of the bottom margin")
            XCTAssertGreaterThanOrEqual(rect.minY, 0)
            XCTAssertFalse(rect.intersects(content), "never in the content area")
        }
    }

    /// The number and the ink of the text above it never meet: bare text
    /// printed whole may reach `PrintRhythm.textInkAllowance` into the
    /// bottom margin (fix/print-heading-descenders), and the number sits
    /// below that, at every page count a document reaches (three digits)
    /// and in every look. A 20 pt line of text last on its page: its frame
    /// ends at the content area's bottom (yOffset 792 - 2 * 40 - 20).
    func testThePageNumberSitsBelowTheInkTextMayPrintIntoTheMargin() {
        let lowestInk = PrintRhythm.segmentClip(pageHeight: 792, margin: 40, contentWidth: 532,
                                                yOffset: 792 - 2 * 40 - 20, viewHeight: 20,
                                                sliceOffset: 0, sliceHeight: 20, inkMayLeaveFrame: true).minY
        XCTAssertEqual(lowestInk, 40 - PrintRhythm.textInkAllowance, accuracy: 0.001, "the clip reaches into the margin")
        let looks = [ExportOptions.standard()] + ThemeName.allBuiltIn.flatMap { name in
            [ColorScheme.light, .dark].map { ExportOptions.documentTheme(MarkdownTheme.theme(named: name, colorScheme: $0)) }
        }
        for options in looks {
            let number = PageNumbers.attributed(page: 122, options: options)   // "123"
            XCTAssertEqual(number.string, "123")
            let rect = PageNumbers.rect(for: number.size(), pageWidth: 612, bottomMargin: 40)
            XCTAssertLessThan(rect.maxY, lowestInk, "\(options.theme.name): the number below the text's ink")
        }
    }

    /// Drawn: the number is real text ("3", found by search), inside the
    /// margin, centred, in the options' body font role at the number's size
    /// and in its colour (`PageNumbers.color`) on the page's side.
    func testThePageNumberIsDrawnInItsColour() throws {
        // Nord with a secondary role as faint as its code box (as Nord's own
        // was before 1.17: 1.69 : 1): the number takes the text role — a
        // number drawn in the plain secondary role shows here.
        let nord = MarkdownTheme.theme(named: ThemeName.nord, colorScheme: .dark)
        let theme = MarkdownTheme(name: "Faint Nord", isDark: true, textColor: nord.textColor,
                                  secondaryTextColor: nord.codeBackgroundColor, linkColor: nord.linkColor,
                                  blockquoteColor: nord.blockquoteColor, backgroundColor: nord.backgroundColor,
                                  codeBackgroundColor: nord.codeBackgroundColor,
                                  headerBackgroundColor: nord.headerBackgroundColor, borderColor: nord.borderColor,
                                  keywordColor: nord.keywordColor, stringColor: nord.stringColor,
                                  commentColor: nord.commentColor, numberColor: nord.numberColor,
                                  typeColor: nord.typeColor, checkboxColor: nord.checkboxColor)
            .resolvingFonts(defaults: .system)
        let options = ExportOptions.documentTheme(theme)
        XCTAssertEqual(PageNumbers.color(options: options), options.palette.nsColor(options.palette.text))
        let font = try XCTUnwrap(PageNumbers.attributed(page: 2, options: options)
            .attribute(.font, at: 0, effectiveRange: nil) as? NSFont)
        XCTAssertEqual(font, theme.fonts.appKit(size: PageNumbers.fontSize), "the body font role")
        XCTAssertEqual(font.pointSize, PageNumbers.fontSize)
        XCTAssertFalse(font.fontDescriptor.symbolicTraits.contains(.bold))
        XCTAssertFalse(font.fontDescriptor.symbolicTraits.contains(.italic))

        let data = NSMutableData()
        var box = CGRect(x: 0, y: 0, width: 612, height: 792)
        let context = try XCTUnwrap(CGContext(consumer: XCTUnwrap(CGDataConsumer(data: data)), mediaBox: &box, nil))
        context.beginPDFPage(nil)
        PageNumbers.draw(page: 2, in: context, options: options, pageWidth: 612, bottomMargin: 40)
        context.endPDFPage()
        context.closePDF()

        let pdf = try XCTUnwrap(PDFDocument(data: data as Data))
        let page = try XCTUnwrap(pdf.page(at: 0))
        XCTAssertEqual(page.string?.trimmingCharacters(in: .whitespacesAndNewlines), "3")
        let bounds = try XCTUnwrap(page.selection(for: NSRange(location: 0, length: 1))).bounds(for: page)
        XCTAssertEqual(bounds.midX, 306, accuracy: 1.5)
        XCTAssertGreaterThan(bounds.minY, 0)
        XCTAssertLessThan(bounds.maxY, 40, "inside the bottom margin")

        // A fully covered pixel of the number is the secondary role (raw
        // sRGB bytes: `NSBitmapImageRep(cgImage:).colorAt` reads them as
        // Generic RGB and shifts them).
        let page4x = try XCTUnwrap(pixels(data as Data, scale: 4).first)
        let width = 612 * 4
        var ink: [UInt8]?
        for y in 0..<(40 * 4) {
            for x in (280 * 4)..<(330 * 4) {
                // CGContext rows run top to bottom: the bottom margin is the last rows.
                let offset = ((792 * 4 - 1 - y) * width + x) * 4
                if page4x[offset + 3] == 255 { ink = Array(page4x[offset..<offset + 4]); break }
            }
            if ink != nil { break }
        }
        let pixel = try XCTUnwrap(ink, "the number covers some pixels fully")
        let expected = try XCTUnwrap(PageNumbers.color(options: options).usingColorSpace(.sRGB))
        XCTAssertEqual(CGFloat(pixel[0]) / 255, expected.redComponent, accuracy: 2.0 / 255)
        XCTAssertEqual(CGFloat(pixel[1]) / 255, expected.greenComponent, accuracy: 2.0 / 255)
        XCTAssertEqual(CGFloat(pixel[2]) / 255, expected.blueComponent, accuracy: 2.0 / 255)
    }

    /// C3 (owner's rule, no exception): the number reads on its page — the
    /// secondary role at 4.5 : 1 or more, else the text role — in every
    /// bundled theme on both sides, the default print palette and a custom
    /// theme whose secondary role is its page: none under 4.5 : 1.
    func testThePageNumberReadsOnItsPage() {
        var underTheBar: Set<String> = []
        func check(_ options: ExportOptions, _ label: String, file: StaticString = #filePath, line: UInt = #line) {
            let page = options.palette.nsColor(options.palette.page)
            let secondary = options.palette.nsColor(options.palette.secondaryText)
            let text = options.palette.nsColor(options.palette.text)
            let chosen = PageNumbers.color(options: options)
            // Never under the bar — unless the theme's own text is (then the
            // number is that text: never fainter than the body).
            let reads = min(PageNumbers.minimumContrast, PageNumbers.contrast(text, on: page))
            XCTAssertGreaterThanOrEqual(PageNumbers.contrast(chosen, on: page), reads - 0.0001,
                                        "\(label): the number reads", file: file, line: line)
            if PageNumbers.contrast(text, on: page) < PageNumbers.minimumContrast {
                underTheBar.insert(label)
            }
            if PageNumbers.contrast(secondary, on: page) >= PageNumbers.minimumContrast {
                XCTAssertEqual(chosen, secondary, "\(label): the secondary role reads", file: file, line: line)
            } else {
                XCTAssertEqual(chosen, text, "\(label): too faint, the text role", file: file, line: line)
            }
        }
        for name in ThemeName.allBuiltIn {
            for scheme in [ColorScheme.light, .dark] {
                check(.documentTheme(MarkdownTheme.theme(named: name, colorScheme: scheme)), "\(name) \(scheme)")
            }
        }
        // Nord's and Dracula's secondary roles read since 1.17 (1.69 and
        // 3.03 : 1 before): their numbers are in it.
        let nord = ExportOptions.documentTheme(MarkdownTheme.theme(named: ThemeName.nord, colorScheme: .dark))
        XCTAssertEqual(PageNumbers.color(options: nord), nord.palette.nsColor(nord.palette.secondaryText), "Nord")
        let dracula = ExportOptions.documentTheme(MarkdownTheme.theme(named: ThemeName.dracula, colorScheme: .dark))
        XCTAssertEqual(PageNumbers.color(options: dracula), dracula.palette.nsColor(dracula.palette.secondaryText),
                       "Dracula")
        let faint = MarkdownTheme(name: "Faint", isDark: false, textColor: .black,
                                  secondaryTextColor: Color(white: 0.96), linkColor: .blue, blockquoteColor: .gray,
                                  backgroundColor: .white, codeBackgroundColor: Color(white: 0.95),
                                  headerBackgroundColor: Color(white: 0.9), borderColor: .gray,
                                  keywordColor: .purple, stringColor: .brown, commentColor: .gray,
                                  numberColor: .green, typeColor: .blue, checkboxColor: .green)
        check(.documentTheme(faint), "custom")
        // The default print palette (Export's standard look): since 1.17 its
        // secondary text is the theme's (#666, 5.74 : 1; 1.16's #808080 read
        // at 3.98), so the number is in the secondary role, as the rule says.
        let standard = ExportOptions.standard()
        check(standard, "the default print palette")
        XCTAssertGreaterThanOrEqual(PageNumbers.contrast(standard.palette.nsColor(standard.palette.secondaryText),
                                                         on: standard.palette.nsColor(standard.palette.page)),
                                    PageNumbers.minimumContrast, "its grey reads")
        XCTAssertEqual(PageNumbers.color(options: standard), standard.palette.nsColor(standard.palette.secondaryText),
                       "so the default number takes the secondary role")
        XCTAssertEqual(PageNumbers.contrast(.black, on: .white), 21, accuracy: 0.01, "the ratio itself")
        // No built-in theme's body text reads under 4.5 : 1 on its page since
        // 1.17 (Solarized Light's read at 4.13 : 1 before, `ReadableRoles`).
        XCTAssertEqual(underTheBar, [])
    }

    // MARK: The options

    /// C2 (owner's rule): the PDF's title is the name the reader gave the
    /// PDF — the saved file's name without ".pdf" — never a path, never the
    /// source's name; the written info dictionary holds that title, the
    /// Producer and the dates CoreGraphics adds, nothing else.
    func testThePDFsTitleIsTheSavedFilesName() throws {
        XCTAssertEqual(ExportOptions.title(forSavedFile: URL(fileURLWithPath: "/Users/someone/Docs/Plan.pdf")), "Plan")
        XCTAssertEqual(ExportOptions.title(forSavedFile: URL(fileURLWithPath: "/tmp/Q3 report.final.PDF")),
                       "Q3 report.final")
        XCTAssertEqual(ExportOptions.title(forSavedFile: URL(fileURLWithPath: "/tmp/Notes")), "Notes")

        let title = ExportOptions.title(forSavedFile: URL(fileURLWithPath: "/Users/someone/Private/Plan.pdf"))
        let options = ExportOptions.forExport(usesCurrentTheme: false, windowTheme: nil, title: title)
        let data = NSMutableData()
        var box = CGRect(x: 0, y: 0, width: 612, height: 792)
        let context = try XCTUnwrap(CGContext(consumer: XCTUnwrap(CGDataConsumer(data: data)), mediaBox: &box,
                                              PDFOutlineWriter.auxiliaryInfo(title: options.title)))
        context.beginPDFPage(nil)
        context.endPDFPage()
        context.closePDF()
        // The document is kept: its info dictionary lives as long as it does.
        let document = try XCTUnwrap(CGPDFDocument(XCTUnwrap(CGDataProvider(data: data))))
        let info = try XCTUnwrap(document.info)
        var entries: [String: String] = [:]
        CGPDFDictionaryApplyBlock(info, { key, object, _ in
            var string: CGPDFStringRef?
            if CGPDFObjectGetValue(object, .string, &string), let string,
               let text = CGPDFStringCopyTextString(string) {
                entries[String(cString: key)] = text as String
            }
            return true
        }, nil)
        XCTAssertEqual(entries["Title"], "Plan")
        XCTAssertEqual(Set(entries.keys), ["Title", "Producer", "CreationDate", "ModDate"],
                       "no Author, no Creator, nothing of ours but the title")
        for (key, value) in entries {
            XCTAssertFalse(value.contains("/Users") || value.contains("Private"), "\(key): no path: \(value)")
            XCTAssertFalse(value.contains("salary"), "\(key): never the source's name")
        }
    }

    /// Export as PDF always writes the outline and its title, numbers its
    /// pages only when asked; Print gets neither.
    func testExportHasTheOutlineAlwaysAndNumbersWhenAsked() throws {
        let suite = try TemporaryDefaults("PrintPages")
        defer { suite.remove() }
        XCTAssertFalse(ExportOptions.pageNumbers(in: suite.defaults), "off unless the reader asks")
        suite.defaults.set(true, forKey: ExportOptions.pageNumbersKey)
        XCTAssertTrue(ExportOptions.pageNumbers(in: suite.defaults))

        let export = ExportOptions.forExport(usesCurrentTheme: false, windowTheme: nil, title: "README")
        XCTAssertTrue(export.outline)
        XCTAssertFalse(export.pageNumbers)
        XCTAssertEqual(export.title, "README")
        let numbered = ExportOptions.forExport(usesCurrentTheme: false, windowTheme: nil, pageNumbers: true)
        XCTAssertTrue(numbered.pageNumbers)
        XCTAssertTrue(numbered.outline)

        let print = ExportOptions.standard()
        XCTAssertFalse(print.outline, "Print: no outline")
        XCTAssertFalse(print.pageNumbers, "Print: no numbers")
        XCTAssertNil(print.title)
    }
}
