import XCTest
import PDFKit
import SwiftUI

/// Links in Export as PDF (v1.17): web and mail links open, in-document
/// links jump to their heading, nothing else is a link; each is annotated
/// over its own words — every line of it, on every page it is drawn on —
/// and what cannot be placed with certainty gets no annotation. The PDF is
/// otherwise the one written without links; Print has none. Every test
/// exports through the page generator and reads the annotations back with
/// PDFKit.
@MainActor
final class PrintedLinksTests: XCTestCase {

    /// The math fonts from the source tree (formula link text is tested).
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

    // MARK: - Exporting and reading back

    /// Export as PDF's options with every setting explicit (no defaults
    /// read): the standard look, or `theme`'s.
    private func exportOptions(theme: MarkdownTheme? = nil, links: Bool = true,
                               pageNumbers: Bool = false) -> ExportOptions {
        var options = theme.map { ExportOptions.documentTheme($0.resolvingFonts(defaults: .system)) }
            ?? ExportOptions.standard(fonts: .system)
        options.outline = true
        options.links = links
        options.pageNumbers = pageNumbers
        options.title = "Links"
        return options
    }

    private func exportData(_ markdown: String, _ options: ExportOptions) async throws -> Data {
        let document = await PrintPreparation.prepare(documentText: markdown, options: options) { _ in
            DiagramPictures.Collected()
        }
        return try XCTUnwrap(PDFExportManager.generateMultiPagePDF(document))
    }

    private func export(_ markdown: String, _ options: ExportOptions? = nil) async throws -> PDFDocument {
        let data = try await exportData(markdown, options ?? exportOptions())
        return try XCTUnwrap(PDFDocument(data: data))
    }

    /// A link annotation as a reader meets it.
    private struct Found {
        let page: Int
        let rect: CGRect
        let url: URL?
        /// A jump's page and the top it opens at.
        let jump: (page: Int, y: CGFloat)?
        /// The words under the rect.
        let words: String
    }

    private func links(in pdf: PDFDocument) -> [Found] {
        (0..<pdf.pageCount).flatMap { index -> [Found] in
            guard let page = pdf.page(at: index) else { return [] }
            return page.annotations.filter { $0.type == "Link" }.map { annotation in
                let jump = annotation.destination.flatMap { destination in
                    destination.page.map { (pdf.index(for: $0), destination.point.y) }
                }
                let words = page.selection(for: annotation.bounds.insetBy(dx: 0.5, dy: 2))?.string ?? ""
                return Found(page: index, rect: annotation.bounds, url: annotation.url, jump: jump,
                             words: Self.words(words))
            }
        }
    }

    /// Words joined by single spaces (a line break is a space).
    private static func words(_ text: String) -> String {
        text.split(whereSeparator: { $0.isWhitespace || $0.isNewline }).joined(separator: " ")
    }

    /// Where PDFKit finds `word` (every occurrence, in page order).
    private func places(of word: String, in pdf: PDFDocument) -> [(page: Int, rect: CGRect)] {
        pdf.findString(word, withOptions: []).compactMap { selection in
            guard let page = selection.pages.first else { return nil }
            return (pdf.index(for: page), selection.bounds(for: page))
        }
    }

    private func covers(_ found: Found, _ place: (page: Int, rect: CGRect)) -> Bool {
        found.page == place.page && found.rect.insetBy(dx: -0.5, dy: -0.5).contains(
            CGPoint(x: place.rect.midX, y: place.rect.midY))
    }

    // MARK: - What becomes a link

    /// http, https and mailto open; a relative path, a file URL, another
    /// scheme and a fragment that names no heading are no links in a PDF.
    func testWebAndMailLinksOpenAndNothingElseIsALink() async throws {
        let pdf = try await export("""
            Go [web](https://example.com/a), [plain web](http://example.com/b), [mail](mailto:a@example.com), \
            [notes](notes.md), [hosts](file:///etc/hosts), [app](shortcuts://run), [gone](#missing) \
            and <https://example.com/auto>.
            """)
        let found = links(in: pdf)
        XCTAssertEqual(found.map(\.url?.absoluteString), ["https://example.com/a", "http://example.com/b",
                                                          "mailto:a@example.com", "https://example.com/auto"])
        XCTAssertEqual(found.map(\.words), ["web", "plain web", "mail", "https://example.com/auto"])
        XCTAssertTrue(found.allSatisfy { $0.jump == nil })
    }

    /// `#heading` jumps to the heading where its bookmark does (same page,
    /// same top); `#top` to the top of the first page; two links to one
    /// heading share its destination.
    func testAnInDocumentLinkJumpsToItsHeading() async throws {
        let filler = (1...70).map { "Filler line \($0) to push the heading down." }.joined(separator: "\n\n")
        let pdf = try await export("""
            # Start

            Jump to [the end](#the-end), [again](#The-End) or back to [the top](#top).

            \(filler)

            ## The end

            Done.
            """)
        let found = links(in: pdf)
        XCTAssertEqual(found.map(\.words), ["the end", "again", "the top"])
        XCTAssertTrue(found.allSatisfy { $0.url == nil })
        let outline = try XCTUnwrap(pdf.outlineRoot)
        let start = try XCTUnwrap(outline.child(at: 0))
        let end = try XCTUnwrap(start.child(at: 0))
        XCTAssertEqual(end.label, "The end")
        let bookmark = try XCTUnwrap(end.destination)
        let bookmarkPage = pdf.index(for: try XCTUnwrap(bookmark.page))
        XCTAssertGreaterThan(bookmarkPage, 0, "the heading is on a later page")
        for link in found.prefix(2) {
            XCTAssertEqual(link.jump?.page, bookmarkPage, "\(link.words): the heading's page")
            XCTAssertEqual(link.jump?.y ?? 0, bookmark.point.y, accuracy: 0.01, "\(link.words): where its bookmark opens")
        }
        let startBookmark = try XCTUnwrap(start.destination)
        XCTAssertEqual(found[2].jump?.page, 0)
        XCTAssertEqual(found[2].jump?.y ?? 0, startBookmark.point.y, accuracy: 0.01, "#top: the first block's top")
    }

    /// #68 T2: a link inside a sub- or superscript (a note mark, a source)
    /// is annotated over its own raised or lowered word, in a paragraph that
    /// prints line by line; the jump lands on its heading, the web link
    /// opens.
    func testALinkInAScriptIsAnnotatedOverItsWord() async throws {
        let pdf = try await export("""
            # Start

            Read the note<sup>[alpha](#notes)</sup> and the source<sub>[beta](https://example.com/s)</sub> here.

            ## Notes

            Done.
            """)
        let found = links(in: pdf)
        XCTAssertEqual(found.count, 2, "two links: \(found.map(\.words))")
        guard found.count == 2 else { return }
        XCTAssertNotNil(found[0].jump, "alpha jumps to its heading")
        XCTAssertNil(found[0].url)
        XCTAssertEqual(found[1].url?.absoluteString, "https://example.com/s")
        for (link, word) in zip(found, ["alpha", "beta"]) {
            let place = try XCTUnwrap(places(of: word, in: pdf).first, word)
            XCTAssertTrue(covers(link, place), "\(word): the link is over its word (\(link.rect), \(place.rect))")
            XCTAssertLessThan(link.rect.width, place.rect.width * 1.5, "\(word): over its word only")
        }
    }

    // MARK: - Over its own words

    /// The same link text twice, and also as plain text before them: each
    /// link over its own occurrence, in order; the plain one gets none. In a
    /// paragraph and across a table's cells.
    func testTheSameTextIsMappedInOrder() async throws {
        let pdf = try await export("""
            Read the docs here, then [docs](https://example.com/1) and [docs](https://example.com/2).

            | Plain | Linked |
            |---|---|
            | docs | [docs](https://example.com/3) |
            | [docs](https://example.com/4) | docs |
            """)
        let found = links(in: pdf)
        let docs = places(of: "docs", in: pdf)
        XCTAssertEqual(docs.count, 7)
        XCTAssertEqual(found.count, 4)
        for (url, occurrence) in [("https://example.com/1", 1), ("https://example.com/2", 2)] {
            let link = try XCTUnwrap(found.first { $0.url?.absoluteString == url })
            XCTAssertTrue(covers(link, docs[occurrence]), "\(url) over the \(occurrence + 1). docs")
        }
        XCTAssertFalse(found.contains { covers($0, docs[0]) }, "the plain docs is no link")
        // The table: whichever order PDFKit reads the cells in, each linked
        // cell's docs is its link's, the plain cells none.
        let cells = Array(docs[3...])
        let linked = found.filter { ["https://example.com/3", "https://example.com/4"].contains($0.url?.absoluteString) }
        XCTAssertEqual(linked.count, 2)
        for link in linked {
            XCTAssertEqual(cells.filter { covers(link, $0) }.count, 1)
        }
        XCTAssertEqual(cells.filter { cell in found.contains { covers($0, cell) } }.count, 2, "two plain cells")
        let three = try XCTUnwrap(linked.first { $0.url?.absoluteString == "https://example.com/3" })
        let four = try XCTUnwrap(linked.first { $0.url?.absoluteString == "https://example.com/4" })
        XCTAssertGreaterThan(three.rect.minX, four.rect.minX, "3 in the second column, 4 in the first")
        XCTAssertGreaterThan(three.rect.minY, four.rect.minY, "3 in the first row")
    }

    /// A link that wraps has a rect on every line it is drawn on, each over
    /// that line's words of it and nothing else.
    func testAWrappedLinkHasARectOnEachOfItsLines() async throws {
        let text = "this link text is long enough to wrap over three lines of the printed column, with "
            + "a few more words after the second line ends so that a third one is needed for sure"
        let pdf = try await export("Before it [\(text)](https://example.com/long) and after it.")
        let found = links(in: pdf)
        XCTAssertEqual(found.count, 3)
        XCTAssertTrue(found.allSatisfy { $0.url?.absoluteString == "https://example.com/long" })
        XCTAssertEqual(found.map(\.words).joined(separator: " "), text, "every word of it, once, and no other")
        XCTAssertEqual(Set(found.map { Int($0.rect.minY.rounded()) }).count, 3, "three lines")
    }

    /// A link broken across pages (a paragraph taller than a page, all of it
    /// a link) is annotated on each page it is drawn on, every line once.
    func testALinkBrokenAcrossPagesIsAnnotatedOnEachPage() async throws {
        let text = (1...900).map { "w\($0)" }.joined(separator: " ")
        let pdf = try await export("[\(text)](https://example.com/all)")
        let found = links(in: pdf)
        XCTAssertGreaterThan(pdf.pageCount, 1)
        XCTAssertEqual(Set(found.map(\.page)), Set(0..<pdf.pageCount), "on every page")
        XCTAssertEqual(found.map(\.words).joined(separator: " "), text,
                       "each line once: none lost at the cut, none on both pages")
        for link in found {
            let page = try XCTUnwrap(pdf.page(at: link.page)).bounds(for: .mediaBox)
            XCTAssertTrue(page.insetBy(dx: 39, dy: 39).contains(link.rect), "inside the page's margins: \(link.rect)")
        }
    }

    // MARK: - Linked pictures

    /// A folder with a 120 x 60 px picture (three fit a row) and a 60 x
    /// 1 000 px one (taller than a page), for the exports' relative paths.
    private func pictureFolder() throws -> URL {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("PrintedLinksTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        let rep = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 120, pixelsHigh: 60,
                                                 bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                                                 isPlanar: false, colorSpaceName: .deviceRGB,
                                                 bytesPerRow: 0, bitsPerPixel: 0))
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        NSColor.systemTeal.setFill()
        NSRect(x: 0, y: 0, width: 120, height: 60).fill()
        NSGraphicsContext.restoreGraphicsState()
        try XCTUnwrap(rep.representation(using: .png, properties: [:]))
            .write(to: folder.appendingPathComponent("pic.png"))
        let tall = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 60, pixelsHigh: 1000,
                                                  bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                                                  isPlanar: false, colorSpaceName: .deviceRGB,
                                                  bytesPerRow: 0, bitsPerPixel: 0))
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: tall)
        NSColor.systemTeal.setFill()
        NSRect(x: 0, y: 0, width: 60, height: 1000).fill()
        NSGraphicsContext.restoreGraphicsState()
        try XCTUnwrap(tall.representation(using: .png, properties: [:]))
            .write(to: folder.appendingPathComponent("tall.png"))
        return folder
    }

    /// A linked picture is annotated over the picture as it prints; in a row
    /// each linked picture over its own, the plain one not. One that cannot
    /// be shown prints its placeholder, whose words are the link — also in a
    /// row with pictures that print, and with two placeholders of the same
    /// words but other links (reading order pairs them).
    func testALinkedPictureIsAnnotatedOverIt() async throws {
        let folder = try pictureFolder()
        let markdown = """
            [![lone](pic.png)](https://example.com/lone)

            [![one](pic.png)](https://example.com/one) ![two](pic.png) [![three](pic.png)](#end)

            [![gone](missing.png)](https://example.com/gone1) [![here](pic.png)](https://example.com/here) \
            [![gone](missing.png)](https://example.com/gone2)

            [![lost](https://example.com/badge.svg)](https://example.com/badge)

            ## End
            """
        let document = await PrintPreparation.prepare(documentText: markdown, options: exportOptions()) { _ in
            DiagramPictures.Collected()
        }
        let data = try XCTUnwrap(PDFExportManager.generateMultiPagePDF(
            document, documentURL: folder.appendingPathComponent("doc.md")))
        let pdf = try XCTUnwrap(PDFDocument(data: data))
        let all = links(in: pdf)
        XCTAssertEqual(all.map { $0.url?.absoluteString ?? "jump" }, [
            "https://example.com/lone", "https://example.com/one", "jump", "https://example.com/gone1",
            "https://example.com/here", "https://example.com/gone2", "https://example.com/badge"])
        // The placeholders: their words, each its own picture's link.
        XCTAssertEqual(all[3].words, "Image: gone")
        XCTAssertEqual(all[5].words, "Image: gone")
        XCTAssertLessThan(all[3].rect.minX, all[4].rect.minX, "gone1 left of here")
        XCTAssertEqual(all[6].words, "Image: lost", "a remote picture: print reads no network")
        let found = [all[0], all[1], all[2], all[4]]
        let frames = try pictureFrames(data)
        XCTAssertEqual(frames.count, 5, "five pictures print, the others their placeholders")
        for (link, frame) in zip(found, [frames[0], frames[1], frames[3], frames[4]]) {
            XCTAssertEqual(link.page, frame.page)
            XCTAssertEqual(link.rect.minX, frame.rect.minX, accuracy: 0.5)
            XCTAssertEqual(link.rect.minY, frame.rect.minY, accuracy: 0.5)
            XCTAssertEqual(link.rect.width, frame.rect.width, accuracy: 0.5)
            XCTAssertEqual(link.rect.height, frame.rect.height, accuracy: 0.5)
        }
        // Independently of that reading: the page shows the picture's teal
        // inside each annotation and the page's white just outside it.
        for link in found {
            let page = try XCTUnwrap(pdf.page(at: link.page))
            XCTAssertEqual(try colour(page, at: CGPoint(x: link.rect.midX, y: link.rect.midY)), "teal",
                           "\(link.url?.absoluteString ?? "jump"): over its picture")
            XCTAssertEqual(try colour(page, at: CGPoint(x: link.rect.midX, y: link.rect.maxY + 3)), "white")
            XCTAssertEqual(try colour(page, at: CGPoint(x: link.rect.midX, y: link.rect.minY - 3)), "white")
        }
        XCTAssertEqual(found[1].rect.minY, found[2].rect.minY, accuracy: 0.5, "one row")
        XCTAssertEqual(all[3].rect.midY, all[4].rect.midY, accuracy: 30, "gone1 and here: one row")
        XCTAssertGreaterThan(found[2].rect.minX, found[1].rect.maxX + frames[2].rect.width, "three right of two")
    }

    /// A picture cut by a page break is annotated on both pages, over the
    /// part each shows: every part of every picture is a link somewhere
    /// (a line of text, by contrast, is the page's that shows most of it).
    /// Since 1.17 a row of pictures taller than a page is cut BETWEEN its
    /// pictures (pictures are ink) and print caps a picture at 700 pt, under
    /// a page: in a real export no picture is cut any more, every one is
    /// covered whole on its page; the rule for a cut one is checked on
    /// `visible` itself.
    func testAPictureCutByAPageIsAnnotatedOnBothPages() async throws {
        let folder = try pictureFolder()
        let markdown = (1...30).map { "[![p\($0)](pic.png)](https://example.com/p\($0))" }.joined(separator: "  \n")
            + "\n\n[![p31](tall.png)](https://example.com/p31)\n"
        let document = await PrintPreparation.prepare(documentText: markdown, options: exportOptions()) { _ in
            DiagramPictures.Collected()
        }
        let data = try XCTUnwrap(PDFExportManager.generateMultiPagePDF(
            document, documentURL: folder.appendingPathComponent("doc.md")))
        let pdf = try XCTUnwrap(PDFDocument(data: data))
        XCTAssertGreaterThan(pdf.pageCount, 1, "the row is taller than a page")
        let frames = try pictureFrames(data)
        let found = links(in: pdf)
        var covered: [String: CGFloat] = [:], height: [String: CGFloat] = [:], pages: [String: Set<Int>] = [:]
        for link in found {
            let url = try XCTUnwrap(link.url?.absoluteString)
            let frame = try XCTUnwrap(frames.first { $0.page == link.page && $0.rect.insetBy(dx: -0.5, dy: -0.5)
                .contains(link.rect) }, "\(url) inside a picture drawn on its page")
            height[url] = frame.rect.height
            covered[url, default: 0] += link.rect.height
            pages[url, default: []].insert(link.page)
        }
        XCTAssertEqual(covered.count, 31, "every picture")
        for (url, total) in covered {
            XCTAssertGreaterThanOrEqual(total, (height[url] ?? 0) - 0.5, "\(url): every part of it")
        }
        XCTAssertGreaterThan(Set(found.map(\.page)).count, 1, "the pictures run over pages")
        // A picture 100 pt tall, its top 40 pt on one page and the rest on
        // the next: a link on both, over what each shows; a line of text the
        // same way only on the page that shows at least half of it.
        let rect = CGRect(x: 10, y: 0, width: 50, height: 100)
        let first = CGRect(x: 0, y: 60, width: 500, height: 200), next = CGRect(x: 0, y: -200, width: 500, height: 260)
        XCTAssertEqual(PrintedLinks.visible(rect, offset: .zero, clip: first, isPicture: true),
                       CGRect(x: 10, y: 60, width: 50, height: 40))
        XCTAssertEqual(PrintedLinks.visible(rect, offset: .zero, clip: next, isPicture: true),
                       CGRect(x: 10, y: 0, width: 50, height: 60))
        XCTAssertNil(PrintedLinks.visible(rect, offset: .zero, clip: first))
        XCTAssertEqual(PrintedLinks.visible(rect, offset: .zero, clip: next), CGRect(x: 10, y: 0, width: 50, height: 60))
    }

    /// Placeholders are paired with their pictures by reading order, each
    /// checked against its picture's words: words where another picture's
    /// are expected leave the block's pictures without links.
    func testAPlaceholderIsCheckedAgainstItsPicture() throws {
        func page(_ texts: [(String, CGFloat)]) throws -> PDFPage {
            let data = NSMutableData()
            var box = CGRect(x: 0, y: 0, width: 400, height: 100)
            let context = try XCTUnwrap(CGContext(consumer: XCTUnwrap(CGDataConsumer(data: data)),
                                                  mediaBox: &box, nil))
            context.beginPDFPage(nil)
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
            for (text, x) in texts {
                NSAttributedString(string: text, attributes: [.font: NSFont.systemFont(ofSize: 12)])
                    .draw(at: CGPoint(x: x, y: 40))
            }
            NSGraphicsContext.restoreGraphicsState()
            context.endPDFPage()
            context.closePDF()
            return try XCTUnwrap(PDFDocument(data: data as Data)?.page(at: 0))
        }
        func words(_ text: String) -> [Unicode.Scalar] { text.flatMap { PrintedLinks.comparable($0) } }
        let a = PrintedLinkTarget.web(URL(string: "https://example.com/a")!)
        let b = PrintedLinkTarget.web(URL(string: "https://example.com/b")!)
        let links = PrintedLinks.BlockLinks(pictures: [a, b], placeholders: [words("Image: a"), words("Image: b")])
        let inOrder = PrintedLinks.locatePictures(links, frames: [], page: try page([("Image: a", 10), ("Image: b", 200)]))
        XCTAssertEqual(inOrder.map(\.target), [a, b])
        XCTAssertLessThan(try XCTUnwrap(inOrder.first?.rects.first).maxX, 200)
        let swapped = PrintedLinks.locatePictures(links, frames: [], page: try page([("Image: b", 10), ("Image: a", 200)]))
        XCTAssertEqual(swapped, [], "b where a is expected: no picture links")
        let picture = CGRect(x: 10, y: 30, width: 100, height: 50)
        let mixed = PrintedLinks.locatePictures(links, frames: [picture], page: try page([("Image: b", 200)]))
        XCTAssertEqual(mixed, [PrintedLinks.Placed(target: a, rects: [picture], isPicture: true),
                               PrintedLinks.Placed(target: b, rects: mixed.last?.rects ?? [])])
    }

    /// The frames follow every transform of the stream, nested ones too, in
    /// PDF's order (a `cm` applies before the transform it is inside), and
    /// only images: a form XObject is no picture.
    func testPictureFramesFollowEveryTransform() throws {
        let content = "q 1 0 0 1 100 50 cm q 2 0 0 2 0 0 cm q 20 0 0 10 10 10 cm /Im1 Do Q Q Q "
            + "/Fm1 Do q 30 0 0 30 200 200 cm /Im1 Do Q"
        let objects = [
            "<< /Type /Catalog /Pages 2 0 R >>",
            "<< /Type /Pages /Kids [3 0 R] /Count 1 >>",
            "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 300 300] "
                + "/Resources << /XObject << /Im1 5 0 R /Fm1 6 0 R >> >> /Contents 4 0 R >>",
            "<< /Length \(content.utf8.count) >>\nstream\n\(content)\nendstream",
            "<< /Type /XObject /Subtype /Image /Width 1 /Height 1 /ColorSpace /DeviceGray /BitsPerComponent 8 "
                + "/Length 1 >>\nstream\n\u{7F}\nendstream",
            "<< /Type /XObject /Subtype /Form /BBox [0 0 10 10] /Length 0 >>\nstream\n\nendstream",
        ]
        var pdf = "%PDF-1.4\n", offsets: [Int] = []
        for (index, object) in objects.enumerated() {
            offsets.append(pdf.utf8.count)
            pdf += "\(index + 1) 0 obj\n\(object)\nendobj\n"
        }
        let xref = pdf.utf8.count
        pdf += "xref\n0 \(objects.count + 1)\n0000000000 65535 f \n"
        pdf += offsets.map { String(format: "%010d 00000 n \n", $0) }.joined()
        pdf += "trailer\n<< /Size \(objects.count + 1) /Root 1 0 R >>\nstartxref\n\(xref)\n%%EOF\n"
        let document = try XCTUnwrap(CGPDFDocument(XCTUnwrap(CGDataProvider(data: Data(pdf.utf8) as CFData))))
        let frames = PrintedLinks.pictureFrames(on: try XCTUnwrap(document.page(at: 1)))
        XCTAssertEqual(frames, [CGRect(x: 120, y: 70, width: 40, height: 20), CGRect(x: 200, y: 200, width: 30, height: 30)])
    }

    /// The page's colour at `point` (PDF points), drawn at 2 px per point:
    /// "teal" (the test picture), "white" (the page) or the bytes.
    private func colour(_ page: PDFPage, at point: CGPoint) throws -> String {
        let box = page.bounds(for: .mediaBox)
        let width = Int(box.width) * 2, height = Int(box.height) * 2
        let context = try XCTUnwrap(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                              bytesPerRow: width * 4,
                                              space: XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB)),
                                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.scaleBy(x: 2, y: 2)
        page.draw(with: .mediaBox, to: context)
        let bytes = try XCTUnwrap(context.data).assumingMemoryBound(to: UInt8.self)
        let x = Int(point.x * 2), y = height - 1 - Int(point.y * 2)
        let offset = (y * width + x) * 4
        let rgb = [bytes[offset], bytes[offset + 1], bytes[offset + 2]]
        if rgb.allSatisfy({ $0 > 245 }) { return "white" }
        if rgb[0] < 120, rgb[1] > 120, rgb[2] > 150 { return "teal" }
        return "\(rgb)"
    }

    /// Where the exported pages draw their pictures (the generator's own
    /// reading, `PrintedLinks.pictureFrames`), page by page.
    private func pictureFrames(_ data: Data) throws -> [(page: Int, rect: CGRect)] {
        let document = try XCTUnwrap(CGPDFDocument(XCTUnwrap(CGDataProvider(data: data as CFData))))
        return (1...document.numberOfPages).flatMap { index in
            document.page(at: index).map { page in
                PrintedLinks.pictureFrames(on: page).map { (index - 1, $0) }
            } ?? []
        }
    }

    // MARK: - Footnotes, this document, local files

    /// The page and line PDFKit finds `text` on: the page index and the
    /// line's rect (the first occurrence).
    private func line(of text: String, in pdf: PDFDocument) throws -> (page: Int, rect: CGRect) {
        let selection = try XCTUnwrap(pdf.findString(text, withOptions: []).first, text)
        let page = try XCTUnwrap(selection.pages.first)
        let line = try XCTUnwrap(selection.selectionsByLine().first).bounds(for: page)
        return (pdf.index(for: page), line)
    }

    /// A footnote reference jumps to its note — the page and the line the
    /// note's text starts on, `PDFOutlineWriter.headroom` above it, as a
    /// heading's bookmark opens — never through a heading's id (else, with
    /// a `## fn:1` heading there, `#fn1` jumps to it). A
    /// `#fnref:N` link jumps back to the first printed reference to note N.
    func testAFootnoteReferenceJumpsToItsNote() async throws {
        let filler = (1...60).map { "Filler line \($0) to push the notes down." }.joined(separator: "\n\n")
        let pdf = try await export("""
            ## fn:1

            First claim[^a] and a second one[^b], then [the heading](#fn1).

            \(filler)

            Back to [where note a is cited](#fnref:1) from here.

            [^a]: Note alpha says where the first claim comes from.
            [^b]: Note beta says where the second claim comes from.
            """)
        let found = links(in: pdf)
        let alpha = try line(of: "Note alpha says", in: pdf), beta = try line(of: "Note beta says", in: pdf)
        XCTAssertGreaterThan(alpha.page, 0, "the notes are on a later page")
        let notes = found.filter { $0.url == nil && $0.page == 0 && ["¹", "²"].contains($0.words) }
        XCTAssertEqual(notes.map(\.words), ["¹", "²"], "each reference over its own number")
        for (reference, note) in zip(notes, [alpha, beta]) {
            let jump = try XCTUnwrap(reference.jump, reference.words)
            XCTAssertEqual(jump.page, note.page, "\(reference.words): the note's page")
            XCTAssertGreaterThanOrEqual(jump.y, note.rect.maxY - 0.5, "\(reference.words): at or above its line")
            XCTAssertLessThanOrEqual(jump.y, note.rect.maxY + PDFOutlineWriter.headroom + 0.5,
                                     "\(reference.words): the line at the top")
        }
        let heading = try XCTUnwrap(found.first { $0.words == "the heading" })
        XCTAssertEqual(heading.jump?.page, 0, "#fn1 is the heading's id: it jumps there")
        let back = try XCTUnwrap(found.first { $0.words == "where note a is cited" })
        let cited = try XCTUnwrap(notes.first)
        XCTAssertEqual(back.jump?.page, cited.page, "back to the first reference's page")
        XCTAssertGreaterThanOrEqual(back.jump?.y ?? 0, cited.rect.maxY - 0.5)
        XCTAssertLessThanOrEqual(back.jump?.y ?? 0, cited.rect.maxY + PDFOutlineWriter.headroom + 3)
        for link in found {
            let page = try XCTUnwrap(pdf.page(at: link.page)).bounds(for: .mediaBox)
            XCTAssertTrue(page.insetBy(dx: 39, dy: 39).contains(link.rect), "inside the page's margins: \(link.rect)")
        }
    }

    /// A link to this very document with a fragment jumps as `#fragment`
    /// does (the window's rule); every other local link — another Markdown
    /// file, a relative path, a program, a script, an absolute path, a
    /// `file:` URL — is no link, and the PDF names no file at all: no
    /// `file:` address, no launch or remote action (a viewer would open it
    /// without `LocalLinkSafety`).
    func testOnlyThisDocumentsOwnLinksJumpAndNoFileIsNamed() async throws {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("PrintedLinksTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        let filler = (1...50).map { "Filler line \($0)." }.joined(separator: "\n\n")
        let markdown = """
            # Start

            [own](doc.md#the-end), [own again](./doc.md#the-end), [other](other.md#the-end), \
            [notes](notes.md), [script](./run.sh), [app](file:///Applications/Calculator.app), \
            [tool](/usr/bin/true) and [guide](docs/guide.md).

            \(filler)

            ## The end

            Done.
            """
        let document = await PrintPreparation.prepare(documentText: markdown, options: exportOptions()) { _ in
            DiagramPictures.Collected()
        }
        let data = try XCTUnwrap(PDFExportManager.generateMultiPagePDF(
            document, documentURL: folder.appendingPathComponent("doc.md")))
        let pdf = try XCTUnwrap(PDFDocument(data: data))
        let found = links(in: pdf)
        XCTAssertEqual(found.map(\.words), ["own", "own again"])
        let end = try line(of: "The end", in: pdf)
        XCTAssertTrue(found.allSatisfy { $0.jump?.page == end.page && $0.url == nil }, "both jump to The end")
        let raw = String(data: data, encoding: .isoLatin1) ?? ""
        for word in ["file:", "/Launch", "/GoToR", "Calculator", "run.sh", "notes.md", "guide.md", "/usr/bin"] {
            XCTAssertFalse(raw.contains(word), "the PDF names no file: \(word)")
        }
    }

    /// A TextBundle's text file is handed to the export,
    /// the window knows the bundle as the document. A link to the bundle
    /// (`../X.textbundle#h`, its absolute path) jumps in the PDF as in the
    /// window; another bundle, another file of the bundle, or a text file the
    /// rule does not pick (so the document is no bundle's text) does not.
    func testALinkToTheOwnTextBundleJumpsInThePDF() async throws {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("PrintedLinksTests-\(UUID().uuidString)", isDirectory: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        let bundle = folder.appendingPathComponent("Moje notatki.textbundle", isDirectory: true)
        try FileManager.default.createDirectory(at: bundle.appendingPathComponent("assets"),
                                                withIntermediateDirectories: true)
        let text = bundle.appendingPathComponent("text.md")
        try Data("# x\n".utf8).write(to: text)
        try Data("# y\n".utf8).write(to: bundle.appendingPathComponent("text.markdown"))
        let bundlePath = bundle.standardizedFileURL.path
        XCTAssertEqual(PrintedLinks.bundlePath(ofTextFileAt: text), bundlePath)
        XCTAssertNil(PrintedLinks.bundlePath(ofTextFileAt: bundle.appendingPathComponent("text.markdown")),
                     "not the rule's pick (md comes first): no bundle's text")
        XCTAssertNil(PrintedLinks.bundlePath(ofTextFileAt: folder.appendingPathComponent("doc.md")))
        XCTAssertNil(PrintedLinks.bundlePath(ofTextFileAt: nil))
        let path = text.standardizedFileURL.path
        func fragment(_ link: String) -> String? {
            PrintedLinks.sameDocumentFragment(of: URL(string: link)!, documentPath: path, bundlePath: bundlePath)
        }
        XCTAssertEqual(fragment("../Moje%20notatki.textbundle#h"), "h")
        XCTAssertEqual(fragment("../Moje%20notatki.textbundle/#h"), "h")
        XCTAssertEqual(fragment("file://" + bundlePath.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed)! + "#h"),
                       "h", "by its path")
        XCTAssertEqual(fragment("text.md#h"), "h")
        XCTAssertNil(fragment("../Other.textbundle#h"))
        XCTAssertNil(fragment("text.markdown#h"))
        XCTAssertNil(fragment("Moje%20notatki.textbundle#h"), "relative to the bundle's own folder, as the window")
        XCTAssertNil(PrintedLinks.sameDocumentFragment(of: URL(string: "../Moje%20notatki.textbundle#h")!,
                                                       documentPath: path), "control: without the bundle path")

        let filler = (1...50).map { "Filler line \($0)." }.joined(separator: "\n\n")
        let markdown = """
            # Start

            [bundle](../Moje%20notatki.textbundle#the-end), [other](../Other.textbundle#the-end) and \
            [sibling](text.markdown#the-end).

            \(filler)

            ## The end

            Done.
            """
        let document = await PrintPreparation.prepare(documentText: markdown, options: exportOptions()) { _ in
            DiagramPictures.Collected()
        }
        let data = try XCTUnwrap(PDFExportManager.generateMultiPagePDF(document, documentURL: text))
        let pdf = try XCTUnwrap(PDFDocument(data: data))
        let found = links(in: pdf)
        XCTAssertEqual(found.map(\.words), ["bundle"])
        let end = try line(of: "The end", in: pdf)
        XCTAssertEqual(found.first?.jump?.page, end.page, "jumps to The end")
        XCTAssertNil(found.first?.url)
    }

    // MARK: - A long table's pages

    /// A table longer than a page draws each page's rows as a table of its
    /// own (`PrintRhythm.tableSlice`): each page's links are read from that
    /// page's view and are its rows' — every row's
    /// link once, on the page that shows the row, over its words; a link in
    /// the header band on every page that repeats it. A row taller than a
    /// page (cut between its lines, `PrintRhythm.rowSlice`) keeps every one
    /// of its links, each on the page that shows its line.
    func testALongTablesLinksAreOnTheirOwnPages() async throws {
        let rows = (1...120).map { "| row \($0) | [r\($0) link](https://example.com/r\($0)) |" }.joined(separator: "\n")
        let pdf = try await export("| Item | [Head link](https://example.com/head) |\n|---|---|\n" + rows)
        XCTAssertGreaterThan(pdf.pageCount, 2)
        let found = links(in: pdf)
        for index in 1...120 {
            let matches = found.filter { $0.url?.absoluteString == "https://example.com/r\(index)" }
            XCTAssertEqual(matches.count, 1, "r\(index): once")
            XCTAssertEqual(matches.first?.words, "r\(index) link", "r\(index): over its words")
            if let match = matches.first {
                XCTAssertTrue(places(of: "row \(index)", in: pdf).contains { $0.page == match.page },
                              "r\(index): on its row's page")
            }
        }
        let heads = found.filter { $0.url?.absoluteString == "https://example.com/head" }
        XCTAssertEqual(heads.map(\.page), Array(0..<pdf.pageCount), "the header's link on every page that repeats it")
        XCTAssertTrue(heads.allSatisfy { $0.words == "Head link" })

        let words = (1...700).map { "[t\($0)](https://example.com/t\($0))" }.joined(separator: " ")
        let tall = try await export("| A | B |\n|---|---|\n| short | \(words) |\n| after | row |")
        XCTAssertGreaterThan(tall.pageCount, 1)
        let cut = links(in: tall)
        XCTAssertEqual(Set(cut.compactMap { $0.url?.absoluteString }).count, 700, "every link of the tall row")
        XCTAssertEqual(cut.count, 700, "each once: none lost or doubled at a cut")
        XCTAssertGreaterThan(Set(cut.map(\.page)).count, 1, "over pages")
        for link in cut.prefix(40) + cut.suffix(40) {
            XCTAssertEqual("https://example.com/" + link.words, link.url?.absoluteString, "over its own word")
        }
    }

    // MARK: - Right to left

    /// A unit (a paragraph, a quote's line, a cell) that holds right-to-left
    /// script gets no annotation (a recorded
    /// limit): PDFKit reads such a line in its own order, and a mirrored word
    /// stood where the other one is. Its left-to-right links go with it; the
    /// other units keep theirs.
    func testRightToLeftLinksGetNoAnnotation() async throws {
        let pdf = try await export("""
            > [שלום](https://example.com/a)
            > [םולש](https://example.com/b)

            [שלום](https://example.com/c) םולש and [mixed](https://example.com/m).

            A [plain](https://example.com/p) paragraph.

            | [לא](https://example.com/d) | [אל](https://example.com/e) |
            |---|---|
            | x | [cell](https://example.com/q) |
            """)
        let found = links(in: pdf)
        XCTAssertEqual(found.compactMap { $0.url?.absoluteString }.sorted(),
                       ["https://example.com/p", "https://example.com/q"])
        XCTAssertEqual(found.map(\.words).sorted(), ["cell", "plain"])
    }

    // MARK: - What it costs

    /// An export without links pays nothing for them: no block's text is
    /// read for links (`PrintedLinks.unitsRead`), no scratch page is drawn
    /// (`scratches`), no heading's id is built (`anchorsBuilt`), and the
    /// generator lays out and draws exactly as without links (J's counters). With links, each block's links are found ONCE —
    /// a paragraph on three pages too — and a long table's on each of its
    /// pages.
    func testAnExportWithoutLinksPaysNothing() async throws {
        let plain = "# Title [draft]\n\nPlain text with no link at all.\n\n> A quote with [brackets] (and parentheses).\n"
            + "lazy line\n> [!NOTE]\n> 2^3 [x]\n\n| a [1] | b |\n|---|---|\n| 1 | [ ] (2) |\n\n"
            + "```swift\nlet x = 1\n```\n\n- item one\n- item two\n\n"
            // `<` and `@` that open no link, links
            // that can be no annotation.
            + "| a<br>b | c |\n|---|---|\n| 1 | x <= y |\n\n# C++ <T>\n\n> mail me @ home\n\n## Ping @team\n\n"
            + "Only [local](notes.md) here.\n\n[![pic](x.png)](notes.md)\n\n> see a <b>bold</b> word\n"
        var counts: [[Int]] = []
        for links in [true, false] {
            PrintedLinks.unitsRead.reset()
            PrintedLinks.scratches.reset()
            PrintedLinks.anchorsBuilt.reset()
            PrintedText.layoutsWork.reset()
            PrintedLayout.measured.reset()
            PrintedLayout.drawingRenderers.reset()
            _ = try await exportData(plain, exportOptions(links: links))
            counts.append([PrintedLinks.unitsRead.count, PrintedLinks.scratches.count, PrintedLinks.anchorsBuilt.count,
                           PrintedText.layoutsWork.count, PrintedLayout.measured.count,
                           PrintedLayout.drawingRenderers.count])
        }
        XCTAssertEqual(counts[0], counts[1], "links on: the same work as links off")
        XCTAssertEqual(counts[0][0], 0, "no text read for links")
        XCTAssertEqual(counts[0][1], 0, "no scratch page")
        XCTAssertEqual(counts[0][2], 0, "no headings' ids built")
        XCTAssertGreaterThan(counts[0][4], 3, "the blocks were measured")

        let long = "[" + (1...1500).map { "w\($0)" }.joined(separator: " ") + "](https://example.com/all)\n\nAfter."
        PrintedLinks.scratches.reset()
        let pdf = try await export(long)
        XCTAssertGreaterThan(pdf.pageCount, 2)
        XCTAssertEqual(PrintedLinks.scratches.count, 1, "one block with links: found once for all its pages")
    }

    /// Placing units is one walk (`PrintedLinks.Matcher`): units that start
    /// alike — 300 and 2 400 lines "line N plain words …", one with a link —
    /// cost work in proportion to their number, never its square
    /// (a three-scalar index took 4 s for 2 400); and an
    /// export of a quote of such paragraphs with one link the same way.
    func testPlacingUnitsIsLinear() async throws {
        func work(_ count: Int) -> (work: Int, placed: Int) {
            var units: [PrintedLinks.Unit] = []
            var text: [Unicode.Scalar] = []
            for index in 1...count {
                var unit = PrintedLinks.Unit()
                unit.text = Array("line\(index)plainwordshereandmore".unicodeScalars)
                if index == count { unit.links = [.init(range: 0..<4, target: .web(URL(string: "https://example.com")!))] }
                unit.order = index - 1
                units.append(unit)
                text += unit.text
            }
            PrintedLinks.placeWork.reset()
            let placed = PrintedLinks.place(units, in: text).count
            return (PrintedLinks.placeWork.count, placed)
        }
        let small = work(300), large = work(2400)
        XCTAssertEqual(small.placed, 1)
        XCTAssertEqual(large.placed, 1)
        XCTAssertLessThan(Double(large.work), Double(small.work) * 8 * 1.25, "linear: \(small.work) -> \(large.work)")

        func exportWork(_ count: Int) async throws -> Int {
            let quote = (1...count).map { "> line \($0) plain words here and more" }.joined(separator: "\n>\n")
                + "\n>\n> [one](https://example.com/1)"
            PrintedLinks.placeWork.reset()
            _ = try await exportData(quote, exportOptions())
            return PrintedLinks.placeWork.count
        }
        let fewer = try await exportWork(100), more = try await exportWork(800)
        XCTAssertGreaterThan(fewer, 0)
        XCTAssertLessThan(Double(more), Double(fewer) * 8 * 1.25, "linear: \(fewer) -> \(more)")
    }

    /// The gate (`PrintedLinks.mayHaveLinks`) never hides a link: every
    /// block of the README, the CHANGELOG and a set of every way into a link
    /// in every kind that is rendered again (quotes, alerts, headings, table
    /// cells: inline links to the web, to a heading and to `mailto:`,
    /// references to either, footnotes, angle autolinks with and without
    /// `//`, bare URLs, `www.`, e-mail) that draws a link when read without
    /// the gate passes it — and every way draws one in every kind.
    func testTheGateNeverHidesALink() async throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        let ways = ["[inline](https://example.com/i)", "[jump](#target)", "[mail](mailto:team)", "[ref][r]", "[r]",
                    "[to it][rel]", "[rel]", "a note[^n]", "<https://example.com/a>", "<mailto:team>",
                    "https://example.com/bare", "www.example.com", "mail@example.com", "<mail@example.com>"]
        var synthetic = ways.flatMap { way in
            ["> quote \(way)", "> [!NOTE]\n> alert \(way)", "## Heading \(way)", "| A |\n|---|\n| cell \(way) |"]
        }
        synthetic += ["[r]: https://example.com/r", "[rel]: #target", "[^n]: The note.", "## Target"]
        let documents = [try String(contentsOf: root.deletingLastPathComponent().appendingPathComponent("README.md"),
                                    encoding: .utf8),
                         try String(contentsOf: root.appendingPathComponent("CHANGELOG.md"), encoding: .utf8),
                         synthetic.joined(separator: "\n\n")]
        let renderer = MarkdownRenderer(theme: exportOptions().theme)
        var linked: [Int] = []
        var unlinked: [String] = []
        for text in documents {
            let blocks = await PrintPreparation.printBlocks(of: text, theme: exportOptions().theme)
            let anchors = PrintedLinks.Anchors(blocks: blocks, renderer: renderer)
            linked.append(0)
            for block in blocks {
                guard PrintedLinks.units(of: block, renderer: renderer, anchors: anchors)
                    .contains(where: { !$0.links.isEmpty }) else {
                    if linked.count == documents.count { unlinked.append("\(block.content)") }
                    continue
                }
                linked[linked.count - 1] += 1
                XCTAssertTrue(PrintedLinks.mayHaveLinks(block), "\(block.content)")
            }
        }
        XCTAssertGreaterThan(linked[0], 4, "the README draws links")
        XCTAssertGreaterThan(linked[1], 4, "the CHANGELOG draws links")
        XCTAssertEqual(linked[2], 4 * ways.count, "every way draws a link in every kind; none: \(unlinked)")
    }

    // MARK: - Formulas in link text

    /// The pictures of page 1 (index 0) of an export, in reading order.
    private func pictures(_ data: Data) throws -> [CGRect] {
        let frames = try pictureFrames(data).filter { $0.page == 0 }.map(\.rect)
        return PrintedLinks.readingOrder(frames).map { frames[$0] }
    }

    /// Whether PDFKit's selections on `page` go by the indices of its string,
    /// as `PrintedLinks.locate` asks for them: the first characters selected
    /// by their ranges are those characters. On a whole exported page
    /// macOS 15's PDFKit is one character ahead (its string starts with a
    /// space the selections do not count; CI, 2026-12-07): a test that hands
    /// such a page to `locate` itself has nothing to stand on there. The
    /// export asks on a block's own page, and what it finds is pinned through
    /// the annotations it writes (the other tests of this file).
    private func selectionsGoByTheString(_ page: PDFPage) -> Bool {
        let string = (page.string ?? "") as NSString
        let read = PrintedLinks.Reading(string: string as String)
        guard !read.text.isEmpty else { return false }
        for index in read.text.indices.prefix(6) {
            let range: NSRange = read.ranges[index]
            guard let selected = page.selection(for: range)?.string, selected == string.substring(with: range)
            else { return false }
        }
        return true
    }
    private static let shiftedReading = "PDFKit's selections on a whole exported page do not go by its string's "
        + "indices on this system; the export's own search (a block's page) is pinned through its annotations"

    /// What PDFKit reads on `page` and where it puts each character's line,
    /// with the page's pictures: for a failure's message (the reading is
    /// the system's, and differs between its versions).
    private func readingReport(_ page: PDFPage, frames: [CGRect]) -> String {
        func short(_ rect: CGRect) -> String {
            String(format: "(%.1f %.1f %.1f %.1f)", rect.minX, rect.minY, rect.width, rect.height)
        }
        let read = PrintedLinks.Reading(string: page.string ?? "")
        var parts: [String] = ["string \((page.string ?? "").debugDescription)",
                               "frames \(frames.map(short).joined(separator: " "))"]
        for index in read.text.indices.prefix(48) {
            let lines: [CGRect] = page.selection(for: read.ranges[index])?.selectionsByLine()
                .map { $0.bounds(for: page) } ?? []
            parts.append("\(read.text[index]) \(read.ranges[index].location) \(lines.map(short).joined(separator: " "))")
        }
        return parts.joined(separator: " | ")
    }

    /// Which of `frames` a link's rect takes in (by their centres).
    private func covered(by found: Found, _ frames: [CGRect]) -> [Int] {
        frames.indices.filter { found.rect.insetBy(dx: -0.5, dy: -0.5).contains(CGPoint(x: frames[$0].midX,
                                                                                         y: frames[$0].midY)) }
    }

    /// A formula in link text is part of the link: drawn as a picture with
    /// no characters, it is found between the characters around it, and
    /// the link's rect on that line takes its frame in — a formula before,
    /// inside and after the words, a link that is one formula, two formulas
    /// side by side, in a paragraph, a quote, a table cell and a heading. A
    /// formula that is no link's is in no rect. (Formulas print as images on
    /// every macOS — `Text(Image)` — so their frames are counted; emoji are
    /// left to `testAnEmojiInLinkTextIsNeverAWrongRect`.)
    func testAFormulaInLinkTextIsPartOfTheLink() async throws {
        let data = try await exportData("""
            A [$x^2$ squared](https://example.com/f) link, [see $a+b$ here](https://example.com/m), \
            [cubed $z^3$](https://example.com/e), just [$y$](https://example.com/y), \
            [$p$ $q$](https://example.com/two), then $w$ alone and [plain](https://example.com/p).

            > A quote with [$k$ quoted](https://example.com/q) inside.

            | Cell |
            |---|
            | in a [$t$ cell](https://example.com/c) here |

            ## Heading [$h$](https://example.com/h) end
            """, exportOptions())
        let pdf = try XCTUnwrap(PDFDocument(data: data))
        XCTAssertEqual(pdf.pageCount, 1)
        let found = links(in: pdf)
        let frames = try pictures(data)
        let expected: [(url: String, words: String, pictures: Int)] = [
            ("f", "squared", 1), ("m", "see here", 1), ("e", "cubed", 1), ("y", "", 1), ("two", "", 2),
            ("p", "plain", 0), ("q", "quoted", 1), ("c", "cell", 1), ("h", "", 1)]
        XCTAssertEqual(found.compactMap { $0.url?.absoluteString }, expected.map { "https://example.com/" + $0.url })
        var inLinks: [Int] = []
        for (link, want) in zip(found, expected) {
            let inside = covered(by: link, frames)
            XCTAssertEqual(inside.count, want.pictures, "\(want.url): its formulas, no other picture")
            XCTAssertEqual(link.words, want.words, "\(want.url): over its words")
            for index in inside {
                // All of it, but what leaves the block's frame (the slice's
                // clip: an emoji stands a point taller than its line).
                let shown = link.rect.intersection(frames[index])
                XCTAssertEqual(shown.width, frames[index].width, accuracy: 0.5, "\(want.url): the whole picture")
                XCTAssertGreaterThan(shown.height, frames[index].height * 0.9, "\(want.url): the whole picture")
            }
            inLinks += inside
        }
        XCTAssertEqual(frames.count, 10, "10 formulas")
        XCTAssertEqual(Set(inLinks).count, 9, "each formula in one link at most")
        XCTAssertEqual(frames.indices.filter { !inLinks.contains($0) }.count, 1, "$w$: in none")
    }

    /// A link whose text is only a formula, in a `Text` that holds nothing
    /// else — a paragraph, a quote's or an alert's line, a heading, a list
    /// item, a header cell, a body cell —, is annotated over its formula: no
    /// character stands beside it to find it by, the drawing itself says
    /// which formula carries which link (`PrintedScratchPage.linkedFormulas`).
    /// The same formula again beside it has its own address or none: `$w$`
    /// alone, a local link and a paragraph holding right-to-left script (the
    /// recorded limit) get no annotation. In the system face and a chosen one.
    func testALinkThatIsOnlyAFormulaIsAnnotatedOverIt() async throws {
        let markdown = """
            [$x$](https://example.com/w01)

            $x$

            > [$x$](https://example.com/w02)

            > [!NOTE]
            > [$x$](https://example.com/w03)

            ## [$x$](https://example.com/w04)

            - [$x$](https://example.com/w05)

            | [$x$](https://example.com/w06) | [$x$](notes.md) |
            |---|---|
            | [$x$](https://example.com/w07) | [$x$](https://example.com/w08) |
            | $x$ | [$x$ $y$](https://example.com/w09) |
            | words | [$x$](https://example.com/w10) y |

            1. [$x$](https://example.com/w11)

            [$x$](notes.md)

            [$x$](https://example.com/w12) \u{05E9}\u{05DC}\u{05D5}\u{05DD}

            [$x$](#end)

            ## End
            """
        // Each formula of the page in reading order: its link's last part.
        let expected: [String?] = ["w01", nil, "w02", "w03", "w04", "w05", "w06", nil, "w07", "w08", nil, "w09", "w09",
                                   "w10", "w11", nil, nil, "jump"]
        for family in [nil, "Helvetica"] {
            let label = family ?? "system"
            let theme = MarkdownTheme.cached(for: .light).resolvingFonts(defaults: DocumentFonts(body: family))
            let data = try await exportData(markdown, exportOptions(theme: theme))
            let pdf = try XCTUnwrap(PDFDocument(data: data))
            XCTAssertEqual(pdf.pageCount, 1, label)
            let found = links(in: pdf)
            let frames = try pictures(data)
            XCTAssertEqual(frames.count, expected.count, "\(label): every formula")
            let carried = frames.indices.map { index in
                found.filter { covered(by: $0, frames).contains(index) }
                    .map { $0.url?.lastPathComponent ?? ($0.jump == nil ? "?" : "jump") }
            }
            XCTAssertEqual(carried, expected.map { $0.map { [$0] } ?? [] }, "\(label): each its own link, once")
            for link in found {
                XCTAssertEqual(link.words, "", "\(label): over no words")
                let formulas = covered(by: link, frames).map { frames[$0] }
                let own = try XCTUnwrap(formulas.dropFirst().reduce(formulas.first) { $0?.union($1) }, label)
                XCTAssertTrue(own.insetBy(dx: -0.5, dy: -0.5).contains(link.rect), "\(label): no further than its formula")
                XCTAssertGreaterThan(link.rect.height, own.height * 0.9, "\(label): the whole formula")
            }
            let without = try await exportData(markdown, exportOptions(theme: theme, links: false))
            XCTAssertEqual(try contentStreams(data), try contentStreams(without), "\(label): the page is drawn the same")
        }
    }

    /// A long table of links that are one and the same formula: each row's
    /// on the page that shows the row, over its own cell's formula, once; the
    /// header's on every page that repeats it. No scratch page is drawn for
    /// them: they are read where the formulas were found.
    func testALongTablesFormulaLinksAreTheirOwnRows() async throws {
        let rows = (1...90).map { "| row \($0) | [$x$](https://example.com/r\($0)) |" }.joined(separator: "\n")
        PrintedLinks.scratches.reset()
        let data = try await exportData("| Item | [$x$](https://example.com/head) |\n|---|---|\n" + rows, exportOptions())
        XCTAssertEqual(PrintedLinks.scratches.count, 0, "no page drawn for the links")
        let pdf = try XCTUnwrap(PDFDocument(data: data))
        XCTAssertGreaterThan(pdf.pageCount, 1)
        let found = links(in: pdf), frames = try pictureFrames(data)
        XCTAssertEqual(found.count, 90 + pdf.pageCount)
        XCTAssertEqual(found.filter { $0.url?.lastPathComponent == "head" }.map(\.page), Array(0..<pdf.pageCount))
        for index in 1...90 {
            let matches = found.filter { $0.url?.lastPathComponent == "r\(index)" }
            XCTAssertEqual(matches.count, 1, "r\(index): once")
            guard let match = matches.first else { continue }
            XCTAssertEqual(covered(by: match, frames.filter { $0.page == match.page }.map(\.rect)).count, 1, "r\(index)")
            XCTAssertTrue(places(of: "row \(index)", in: pdf).contains {
                $0.page == match.page && PrintedLinks.sharesLine($0.rect, match.rect)
            }, "r\(index): on its row's line")
        }
    }

    /// An emoji is a picture with no characters; whether a PDF draws it as
    /// an image depends on the system's emoji font. On every system its link
    /// gets an annotation over the link's words or none — never over other
    /// words, never on another line.
    func testAnEmojiInLinkTextIsNeverAWrongRect() async throws {
        let pdf = try await export("Then 🚀 rocket [🚀 launch now](https://example.com/r) here.\n\n"
                                   + "[👍](https://example.com/thumb) alone, and [go 👍 on](https://example.com/on).")
        let found = links(in: pdf)
        let byURL = Dictionary(grouping: found) { $0.url?.absoluteString ?? "" }
        XCTAssertLessThanOrEqual(byURL["https://example.com/r"]?.count ?? 0, 1)
        if let rocket = byURL["https://example.com/r"]?.first { XCTAssertEqual(rocket.words, "launch now") }
        XCTAssertLessThanOrEqual(byURL["https://example.com/on"]?.count ?? 0, 1)
        if let on = byURL["https://example.com/on"]?.first { XCTAssertEqual(on.words, "go on") }
        for link in byURL["https://example.com/thumb"] ?? [] { XCTAssertEqual(link.words, "", "the emoji alone") }
        let lines = try ["launch now", "alone"].map { try line(of: $0, in: pdf).rect }
        for link in found {
            XCTAssertTrue(lines.contains { PrintedLinks.sharesLine($0, link.rect) }, "on its own line: \(link.rect)")
        }
    }

    /// A formula at a line's start or end — or the unit's — is found from the
    /// one character beside it on its line (a hard break puts formulas
    /// there whatever the fonts): the first link of a paragraph, the end of
    /// a line and the start of the next standing between the same two
    /// characters, three pictures split over a break, the last link of a
    /// paragraph. Each link takes in exactly its own formulas, in order. A
    /// formula ending a table cell never reaches into the next cell's.
    func testAFormulaAtALineBreakIsFoundFromItsLine() async throws {
        let data = try await exportData("""
            [$s$](https://example.com/s) Start [$a$](https://example.com/a)\\
            [$b$](https://example.com/b) middle [$c$ $d$](https://example.com/cd)\\
            [$e$ words](https://example.com/e) end [$p$](https://example.com/p)
            """, exportOptions())
        let pdf = try XCTUnwrap(PDFDocument(data: data))
        let found = links(in: pdf)
        let frames = try pictures(data)
        XCTAssertEqual(frames.count, 7)
        let expected: [(url: String, pictures: [Int])] = [("s", [0]), ("a", [1]), ("b", [2]), ("cd", [3, 4]),
                                                          ("e", [5]), ("p", [6])]
        XCTAssertEqual(found.compactMap { $0.url?.absoluteString }, expected.map { "https://example.com/" + $0.url })
        for (link, want) in zip(found, expected) {
            XCTAssertEqual(covered(by: link, frames), want.pictures, want.url)
        }
        XCTAssertEqual(found.last?.words, "", "the last link is its formula alone")
        XCTAssertEqual(found.first { $0.url?.absoluteString == "https://example.com/e" }?.words, "words")

        let cells = try await exportData("| A | B |\n|---|---|\n| x [$a$](https://example.com/a) | $b$ y |",
                                         exportOptions())
        let row = try pictures(cells)
        XCTAssertEqual(row.count, 2)
        let cell = links(in: try XCTUnwrap(PDFDocument(data: cells)))
        XCTAssertEqual(cell.map(\.url?.absoluteString), ["https://example.com/a"])
        XCTAssertEqual(cell.first.map { covered(by: $0, row) }, [0], "its own cell's formula only")
    }

    /// A picture splits its line into two runs of text and PDFKit may read
    /// them as two columns — the words before the first formula with the
    /// next line, the rest of the line after it (probe 2026-11-29): such a
    /// paragraph is found in its lines by their places, and every link of it
    /// keeps its annotation, the plain one too, and a link the split cuts in
    /// two is one rect over its own words. Whether PDFKit splits a given
    /// paragraph depends on its lines and on the system (macOS 27.2 splits
    /// this one): the test asserts the outcome only;
    /// `testAUnitOutOfOrderIsFoundInItsLines` makes the split.
    func testAParagraphPDFKitReadsAsColumnsKeepsItsLinks() async throws {
        let data = try await exportData("""
            Plain [first](https://example.com/plain) then a link [around $x^2$ the formula](https://example.com/around), \
            a link that is one formula [$e^{i\\pi}$](https://example.com/euler), and a formula that is no link: $a+b$.
            """, exportOptions())
        let pdf = try XCTUnwrap(PDFDocument(data: data))
        let found = links(in: pdf)
        let frames = try pictures(data)
        XCTAssertEqual(found.compactMap { $0.url?.absoluteString },
                       ["https://example.com/plain", "https://example.com/around", "https://example.com/euler"])
        XCTAssertEqual(found.map(\.words), ["first", "around the formula", ""])
        XCTAssertEqual(found.map { covered(by: $0, frames) }, [[], [0], [1]], "each its own formula")
        XCTAssertEqual(found.map(\.rect.height).filter { $0 > 40 }, [], "one line each")
    }

    /// The split made on any system: the page's reading with its second
    /// half first (as PDFKit's columns put the rest of a line after the next
    /// one) holds no unit whole; the unit with a formula is found in the
    /// page's lines by their places and gets the same rects as from the true
    /// reading. So is a unit without pictures (PDFKit reads a list's lines
    /// out of order too: `testAListPDFKitReadsOutOfOrderKeepsItsLinks`).
    func testAUnitOutOfOrderIsFoundInItsLines() async throws {
        let markdown = "Plain [first](https://example.com/plain) then [around $x^2$ the formula](https://example.com/around) "
            + "and [$y$](https://example.com/y) end."
        let data = try await exportData(markdown, exportOptions())
        let page = try XCTUnwrap(PDFDocument(data: data)?.page(at: 0))
        try XCTSkipUnless(selectionsGoByTheString(page), Self.shiftedReading)
        let frames = try pictures(data)
        let theme = exportOptions().theme
        let renderer = MarkdownRenderer(theme: theme)
        let blocks = await PrintPreparation.printBlocks(of: markdown, theme: theme)
        let anchors = PrintedLinks.Anchors(blocks: blocks, renderer: renderer)
        let units = try XCTUnwrap(blocks.first.map { PrintedLinks.units(of: $0, renderer: renderer, anchors: anchors) })
        let unit = try XCTUnwrap(units.first)
        XCTAssertFalse(unit.pictures.isEmpty)
        let truth = PrintedLinks.locate(units, on: page, frames: frames).links
        XCTAssertEqual(truth.count, 3, "found \(truth); \(readingReport(page, frames: frames))")

        var scrambled = PrintedLinks.Reading(string: page.string ?? "")
        let half = scrambled.text.count / 2
        func swapped<T>(_ items: [T]) -> [T] { Array(items[half...] + items[..<half]) }
        scrambled.text = swapped(scrambled.text)
        scrambled.ranges = swapped(scrambled.ranges)
        scrambled.order = swapped(scrambled.order)
        scrambled.breaks = swapped(scrambled.breaks)
        XCTAssertFalse(String(String.UnicodeScalarView(scrambled.text)).contains(String(String.UnicodeScalarView(unit.text))))
        XCTAssertEqual(PrintedLinks.locate(units, on: page, frames: frames, reading: scrambled).links, truth)

        var plain = unit
        plain.pictures = []
        plain.links = plain.links.filter { $0.pictures.isEmpty }
        let first = try XCTUnwrap(truth.first)
        XCTAssertEqual(plain.links.map(\.target), [first.target])
        XCTAssertEqual(PrintedLinks.locate([plain], on: page, reading: scrambled).links, [first],
                       "no pictures: looked for again")
    }

    /// A list with code spans in Hiragino Sans prints a `Text` per line
    /// (`PrintedLines.windowLines`), and PDFKit reads its lines out of order
    /// (the item after the link's line read inside it; dotenv's README,
    /// macOS 27.2): the list is found in its lines by their places, and its
    /// link keeps the annotation 1.16 gave it, over its own word. The test
    /// asserts the outcome only (how PDFKit reads depends on the system);
    /// skipped where Hiragino Sans is not installed.
    func testAListPDFKitReadsOutOfOrderKeepsItsLinks() async throws {
        guard DocumentFonts.isInstalled("Hiragino Sans") else { throw XCTSkip("Hiragino Sans is not installed") }
        let markdown = #"""
            - `BASIC=basic` becomes `{BASIC: 'basic'}`
            - empty lines are skipped
            - lines beginning with `#` are treated as comments
            - `#` marks the beginning of a comment (unless when the value is wrapped in quotes)
            - empty values become empty strings (`EMPTY=` becomes `{EMPTY: ''}`)
            - inner quotes are maintained (think JSON) (`JSON={"foo": "bar"}` becomes `{JSON:"{\"foo\": \"bar\"}"`)
            - whitespace is removed from both ends of unquoted values (see more on [`trim`](https://example.com/trim)) \#
            (`FOO=  some value  ` becomes `{FOO: 'some value'}`)
            - single and double quoted values are escaped (`SINGLE_QUOTE='quoted'` becomes `{SINGLE_QUOTE: "quoted"}`)
            - single and double quoted values maintain whitespace from both ends (`FOO="  some value  "` becomes \#
            `{FOO: '  some value  '}`)
            - double quoted values expand new lines (`MULTILINE="new\nline"` becomes
            """#
        var options = ExportOptions.standard(fonts: DocumentFonts(body: "Hiragino Sans"))
        options.links = true
        let data = try await exportData(markdown, options)
        let pdf = try XCTUnwrap(PDFDocument(data: data))
        XCTAssertEqual(links(in: pdf).filter { $0.url?.absoluteString == "https://example.com/trim" }.map(\.words),
                       ["trim"])
    }

    /// A linked cell whose whole text starts a longer cell of another row
    /// (micromatch's options table): the cells are centred beside each
    /// other, so the longer cell's first lines hold that text once, and its
    /// link must not land on the other cell's plain word — a table cell is
    /// not looked for again in the page's lines (the
    /// annotation sat on row noglobstar's "extglobs").
    func testALinkedCellIsNotPlacedOnTheLongerCellThatStartsWithItsText() async throws {
        let markdown = #"""
            | **Option** | **Type** | **Default value** | **Description** |
            | --- | --- | --- | --- |
            | `noext` | `boolean` | `false` | Alias for `noextglob` |
            | `noextglob` | `boolean` | `false` | Disable support for matching with [extglobs](https://example.com/#extglobs) (like `+(a\|b)`) |
            | `noglobstar` | `boolean` | `false` | Disable support for matching with extglobs (like `+(a\|b)`) or with globstars, braces, brackets, negations and every other special pattern the library knows, so that a pattern is matched literally |
            | `nonegate` | `boolean` | `false` | Disable support for negating with leading `!` |
            """#
        let pdf = try await export(markdown)
        // The plain word: the lower of the two (row noglobstar is under row noextglob).
        let words = places(of: "extglobs", in: pdf)
        XCTAssertEqual(words.count, 2, "both cells' words printed")
        let plain = try XCTUnwrap(words.min { $0.rect.midY < $1.rect.midY })
        for link in links(in: pdf) where link.url?.absoluteString == "https://example.com/#extglobs" {
            XCTAssertFalse(link.page == plain.page && link.rect.intersects(plain.rect),
                           "the link is on the other row's plain word: \(link.rect)")
        }
    }

    /// Notes that hold formulas are lines PDFKit reads as columns too: the
    /// footnote list is found in its lines by their places, and each of 40
    /// references lands on its own note's line (they all landed on the
    /// list's top before, the fallback for a note not found).
    func testReferencesToNotesWithFormulasLandOnTheirNotes() async throws {
        let count = 40
        let references = (1...count).map { "[^\($0)]" }.joined()
        let notes = (1...count).map { String(format: "[^%d]: fp%04d half and $\\tfrac{1}{2}$ of it", $0, $0) }
        let pdf = try await export("Text with notes\(references).\n\n" + notes.joined(separator: "\n"))
        var jumps: [Found] = []
        for link in links(in: pdf) where link.jump != nil {
            // A reference broken over two lines: a rect on each, one jump.
            if let last = jumps.last, last.jump?.page == link.jump?.page, last.jump?.y == link.jump?.y { continue }
            jumps.append(link)
        }
        XCTAssertEqual(jumps.count, count)
        for (index, jump) in jumps.enumerated() {
            let note = try line(of: String(format: "fp%04d", index + 1), in: pdf)
            XCTAssertEqual(jump.jump?.page, note.page, "note \(index + 1): its page")
            XCTAssertGreaterThanOrEqual(jump.jump?.y ?? 0, note.rect.maxY - 0.5, "note \(index + 1): at or above its line")
            XCTAssertLessThanOrEqual(jump.jump?.y ?? 0, note.rect.maxY + PDFOutlineWriter.headroom + 0.5,
                                     "note \(index + 1): its line at the top")
        }
    }

    /// A footnote list with a display formula prints as a stack — runs of
    /// text lines and each formula a view (`PrintableTextWithFormulas`): its
    /// units are those runs, so every reference lands on its note's line and
    /// the links inside the notes, before and after the formula, keep their
    /// annotations (else all three jumped to the list's
    /// top, no note link was annotated). A list over two pages: a note on
    /// the second page is jumped to there.
    func testNotesWithADisplayFormulaKeepTheirPlaces() async throws {
        let filler = (1...45).map { "Filler line \($0)." }.joined(separator: "\n\n")
        let pdf = try await export("""
            Claims[^1][^2][^3].

            \(filler)

            [^1]: First note alpha with [na](https://example.com/na).
            [^2]: Second note beta:

                $$x^2 + y^2 = z^2$$

                and after it [nb](https://example.com/nb).
            [^3]: Third note gamma with [nc](https://example.com/nc).
            """)
        let found = links(in: pdf)
        XCTAssertEqual(Set(found.compactMap { $0.url?.lastPathComponent }), ["na", "nb", "nc"])
        let jumps = found.filter { $0.jump != nil }
        XCTAssertEqual(jumps.map(\.words), ["¹", "²", "³"])
        for (jump, note) in zip(jumps, ["First note alpha", "Second note beta", "Third note gamma"]) {
            let line = try line(of: note, in: pdf)
            XCTAssertEqual(jump.jump?.page, line.page, note)
            XCTAssertGreaterThanOrEqual(jump.jump?.y ?? 0, line.rect.maxY - 0.5, note)
            XCTAssertLessThanOrEqual(jump.jump?.y ?? 0, line.rect.maxY + PDFOutlineWriter.headroom + 0.5, note)
        }

        let count = 70
        let long = try await export("Many" + (1...count).map { "[^\($0)]" }.joined() + ".\n\n"
            + (1...count).map { index in
                index == 2 ? "[^2]: fq0002 with a formula:\n\n    $$a^2 + b^2$$\n\n    and after it."
                    : String(format: "[^%d]: fq%04d note text", index, index)
            }.joined(separator: "\n"))
        var noteJumps: [Found] = []
        for link in links(in: long) where link.jump != nil {
            if let last = noteJumps.last, last.jump?.page == link.jump?.page, last.jump?.y == link.jump?.y { continue }
            noteJumps.append(link)
        }
        XCTAssertEqual(noteJumps.count, count)
        var pages: Set<Int> = []
        for (index, jump) in noteJumps.enumerated() {
            let line = try line(of: String(format: "fq%04d", index + 1), in: long)
            pages.insert(line.page)
            XCTAssertEqual(jump.jump?.page, line.page, "note \(index + 1)")
            XCTAssertLessThanOrEqual(jump.jump?.y ?? 0, line.rect.maxY + PDFOutlineWriter.headroom + 0.5,
                                     "note \(index + 1)")
            XCTAssertGreaterThanOrEqual(jump.jump?.y ?? 0, line.rect.maxY - 0.5, "note \(index + 1)")
        }
        XCTAssertGreaterThan(pages.count, 1, "the list runs over two pages")
    }

    /// Pictures are found only when the page draws exactly as many between
    /// the two characters as the unit lists there: two formulas drawn where
    /// one is listed (as a picture `isEmojiPicture` does not know would be)
    /// is no link, never the first frame taken for it.
    func testAPictureCountThatDoesNotMatchIsNoLink() async throws {
        let data = try await exportData("A $x$ $y$ B.", exportOptions())
        let page = try XCTUnwrap(PDFDocument(data: data)?.page(at: 0))
        try XCTSkipUnless(selectionsGoByTheString(page), Self.shiftedReading)
        let frames = try pictures(data)
        XCTAssertEqual(frames.count, 2)
        func located(pictures: [Int]) -> [PrintedLinks.Placed] {
            var unit = PrintedLinks.Unit()
            unit.text = Array("AB.".unicodeScalars)
            unit.pictures = pictures
            unit.links = [PrintedLinks.Unit.Link(range: 1..<1, target: .web(URL(string: "https://example.com/x")!),
                                                 pictures: 0..<1)]
            return PrintedLinks.locate([unit], on: page, frames: frames).links
        }
        XCTAssertEqual(located(pictures: [1, 1]).map(\.rects), [[frames[0]]],
                       "two listed: the first is the link's; \(readingReport(page, frames: frames))")
        XCTAssertEqual(located(pictures: [1]), [], "one listed, two drawn: no link")
    }

    // MARK: - Quoted lists and a link's own occurrence

    /// A quote's or an alert's list lines print with their markers — "•",
    /// counted numbers, "☐" (`printedQuotedBody`), never the source's: each
    /// link of them is annotated over its own words on its own line (else
    /// `- [mail](…)` was looked for as "-mail" and found
    /// in "e-mail" on the next line; `- [docs](…)`, a lazily counted
    /// `1. [two](…)` and `- [ ] [task](…)` got none).
    func testListLinesInAQuoteOrAnAlertAreTheirOwn() async throws {
        let cases: [(markdown: String, url: String, words: String, otherLine: String?)] = [
            ("> - [mail](mailto:a@example.com)\n> - Send an e-mail first", "mailto:a@example.com", "mail", "Send"),
            ("> [!TIP]\n> - [setup](https://example.com/setup)\n> - Run pre-setup first", "https://example.com/setup",
             "setup", "Run"),
            ("> - [x86](https://example.com/x86)\n> - Build for non-x86 targets", "https://example.com/x86", "x86", "Build"),
            ("> - [docs](https://example.com/docs)", "https://example.com/docs", "docs", nil),
            ("> 1. one\n> 1. [two](https://example.com/two)", "https://example.com/two", "two", nil),
            ("> - [ ] [task](https://example.com/task)", "https://example.com/task", "task", nil),
            ("> [!NOTE]\n> - [ ] [boxed](https://example.com/boxed) in an alert", "https://example.com/boxed", "boxed",
             nil),
        ]
        for item in cases {
            let pdf = try await export(item.markdown)
            let found = links(in: pdf)
            XCTAssertEqual(found.map { $0.url?.absoluteString }, [item.url], item.markdown)
            XCTAssertEqual(found.first?.words, item.words, item.markdown)
            if let other = item.otherLine, let link = found.first {
                let line = try line(of: other, in: pdf).rect
                XCTAssertFalse(PrintedLinks.sharesLine(line, link.rect), "\(item.markdown): not on the next line")
            }
        }
    }

    /// Within its unit a link is placed by its offset, never looked for by
    /// its words: the same word elsewhere in the paragraph, the cell or the
    /// item, or a later word holding the link's text, never gets the rect.
    /// A cell whose whole text is found twice — in its own cell, and across
    /// the two cells of its row ("docs" | "[docs](…) docs": "docs docs" at
    /// both) — is left without one: two occurrences for one unit (the count
    /// rule; one line, so `oneText` keeps both).
    func testALinksRectIsItsOwnOccurrence() async throws {
        let pdf = try await export("""
            The docs, then [docs](https://example.com/p) and docs again.

            | docs | see [docs](https://example.com/c) and docs |
            |---|---|
            | docs | [docs](https://example.com/open) docs |

            - docs and [docs](https://example.com/i) and docs

            [mail](https://example.com/m) by e-mail or email
            """)
        let found = links(in: pdf)
        XCTAssertEqual(found.compactMap { $0.url?.absoluteString },
                       ["https://example.com/p", "https://example.com/c", "https://example.com/i",
                        "https://example.com/m"], "the open cell gets none")
        for (link, nth) in zip(found, [1, 1, 1, 0]) {
            // The occurrences of its word on its line, left to right: the link's is the nth.
            let word = link.url?.lastPathComponent == "m" ? "mail" : "docs"
            let onLine = places(of: word, in: pdf).filter { PrintedLinks.sharesLine($0.rect, link.rect) }
                .sorted { $0.rect.minX < $1.rect.minX }
            XCTAssertGreaterThan(onLine.count, nth, "\(link.url!): its line")
            for (index, place) in onLine.enumerated() {
                XCTAssertEqual(covers(link, place), index == nth, "\(link.url!): occurrence \(index)")
            }
        }
    }

    /// A link on the line after a hard break — in a paragraph, a quote and a
    /// table cell (`<br>`) — gets its own rect on its own line, and the one
    /// before the break keeps its (a hard break is one drawn
    /// break).
    func testALinkAfterAHardBreakHasItsOwnRect() async throws {
        let pdf = try await export("""
            First line with [pa](https://example.com/pa)\\
            second line with [pb](https://example.com/pb)

            > quoted first [qa](https://example.com/qa)\\
            > quoted second [qb](https://example.com/qb)

            | A |
            |---|
            | cell first [ca](https://example.com/ca)<br>cell second [cb](https://example.com/cb) |
            """)
        let found = links(in: pdf)
        XCTAssertEqual(found.compactMap { $0.url?.lastPathComponent }, ["pa", "pb", "qa", "qb", "ca", "cb"])
        let byWord = Dictionary(uniqueKeysWithValues: found.map { ($0.words, $0) })
        for (before, after) in [("pa", "pb"), ("qa", "qb"), ("ca", "cb")] {
            let first = try XCTUnwrap(byWord[before], before), second = try XCTUnwrap(byWord[after], after)
            XCTAssertLessThan(second.rect.maxY, first.rect.midY, "\(after): on the line after \(before)'s")
            XCTAssertFalse(PrintedLinks.sharesLine(first.rect, second.rect))
        }
    }

    /// A quote's or an alert's code box is a `Text` of its own on paper
    /// (`PrintedQuotedCodeBlock`), so it is a unit with no link
    /// (`units(of:)` follows the print view): nothing in the code is ever
    /// annotated — link syntax there is code —, and a link beside the box
    /// whose words the code holds too is placed on its OWN words, the box
    /// before it or after it, in a quote, an alert and under a quoted item.
    /// A link on the line after a quoted rule, and one in the paragraph
    /// after a rule, are placed on their words. Earlier:
    /// the box drew text no unit listed, so "docs" was found twice for one
    /// unit and the link got no annotation.
    func testALinkBesideAQuotesCodeIsOnItsOwnWords() async throws {
        let cases: [(markdown: String, url: String, word: String, nth: Int)] = [
            ("> ```\n> docs\n> ```\n> [docs](https://example.com/after)", "https://example.com/after", "docs", 1),
            ("> [docs](https://example.com/before)\n> ```\n> docs\n> ```", "https://example.com/before", "docs", 0),
            ("> [!NOTE]\n> ```sh\n> open docs\n> ```\n> open [docs](https://example.com/alert)",
             "https://example.com/alert", "docs", 1),
            ("> - [docs](https://example.com/item)\n>   ```\n>   docs\n>   ```", "https://example.com/item", "docs", 0),
            ("> ```js\n> // see the guide\n> ```\n> see the [guide](https://example.com/guide)",
             "https://example.com/guide", "guide", 1),
            ("> ***\n> [rule](https://example.com/rule) after the rule", "https://example.com/rule", "rule", 0),
            ("> text\n> ***\n> see [docs](https://example.com/rule2)", "https://example.com/rule2", "docs", 0),
        ]
        for item in cases {
            let pdf = try await export(item.markdown)
            let found = links(in: pdf)
            XCTAssertEqual(found.map { $0.url?.absoluteString }, [item.url], item.markdown)
            guard let link = found.first else { continue }
            XCTAssertEqual(link.words, item.word, item.markdown)
            let places = places(of: item.word, in: pdf)
            XCTAssertGreaterThan(places.count, item.nth, item.markdown)
            for (index, place) in places.enumerated() {
                XCTAssertEqual(covers(link, place), index == item.nth, "\(item.markdown): occurrence \(index)")
            }
        }
        // Link syntax inside a quote's code is code: no annotation.
        for markdown in ["> ```\n> see [docs](https://example.com/code) and https://example.com/bare\n> ```",
                         "> [!TIP]\n> ```md\n> [docs](https://example.com/code)\n> ```\n> plain text"] {
            let pdf = try await export(markdown)
            XCTAssertEqual(links(in: pdf).count, 0, markdown)
        }
    }

    // MARK: - CJK, compatibility forms, rare repeats

    /// PDFKit reads many CJK ideographs back as radicals (大 as ⼤ U+2F24, 文
    /// as ⼗… Kangxi Radicals; 民 as ⺠ U+2EA0, CJK Radicals Supplement):
    /// both sides are folded (`comparable`: NFKC, then
    /// Equivalent_Unified_Ideograph), so a sentence of such characters, a
    /// table cell, Chinese, a Korean and a kana-only control all keep their
    /// links (0 of 1 before).
    func testCJKLinksAreFoundThroughTheirRadicals() async throws {
        let pdf = try await export("""
            大文日人民一山子女月火水木金土行の[リンク](https://example.com/ja)です。

            中文[链接](https://example.com/zh)文本

            | 東京[リンク](https://example.com/cell)大阪 | 名古屋 |
            |---|---|
            | 人民 | 日本 |

            한국어 [링크](https://example.com/ko) 텍스트

            ひらがなと[かたかな](https://example.com/kana)だけ
            """)
        let found = links(in: pdf)
        XCTAssertEqual(found.compactMap { $0.url?.lastPathComponent }, ["ja", "zh", "cell", "ko", "kana"])
        let words = Dictionary(uniqueKeysWithValues: found.map { ($0.url?.lastPathComponent ?? "", $0.words) })
        XCTAssertEqual(words["ko"], "링크")
        XCTAssertEqual(words["kana"], "かたかな")
        XCTAssertEqual(words["ja"].map { PrintedLinks.Reading(string: $0).text },
                       PrintedLinks.Reading(string: "リンク").text, "over its own words")
        XCTAssertEqual(words["zh"].map { PrintedLinks.Reading(string: $0).text },
                       PrintedLinks.Reading(string: "链接").text)
        XCTAssertEqual(words["cell"].map { PrintedLinks.Reading(string: $0).text },
                       PrintedLinks.Reading(string: "リンク").text)
    }

    /// The fold changes lengths (ﬁ → fi, ½ → 1⁄2, ㎏ → kg, Ａ → A, ¹ → 1)
    /// on both sides alike: a link after them is annotated over its own
    /// words; and the radicals fold to their ideographs.
    func testTheFoldKeepsALinksOffset() async throws {
        XCTAssertEqual(PrintedLinks.comparable("\u{2F24}"), PrintedLinks.comparable("大"))
        XCTAssertEqual(PrintedLinks.comparable("\u{2EA0}"), PrintedLinks.comparable("民"))
        XCTAssertEqual(PrintedLinks.comparable("ﬁ"), Array("fi".unicodeScalars))
        XCTAssertEqual(PrintedLinks.comparable("½").count, 3)
        XCTAssertEqual(PrintedLinks.comparable("a"), ["a"])
        XCTAssertEqual(PrintedLinks.comparable(" "), [])
        let pdf = try await export("The ﬁle is ½ done, 3㎏ of ＡＢＣ, x¹ y²: [target](https://example.com/t) here.\n\n"
                                   + "| ﬁ ½ ㎏ [cell](https://example.com/c) |\n|---|\n| x |")
        let found = links(in: pdf)
        XCTAssertEqual(found.compactMap { $0.url?.lastPathComponent }, ["t", "c"])
        XCTAssertEqual(found.map(\.words), ["target", "cell"])
    }

    /// An alert's drawn title is a unit of its own: a body link whose text is
    /// the title's ("[Note](…)") is the second "Note" by reading order, not
    /// "Note" twice; a text read across a table's rows (a header's last
    /// "docs" and the next row's first) is no `Text` (`oneText`), so the
    /// cell's own "docs docs" is the one place left (both
    /// 0 of 1).
    func testRepeatsThatPositionsDecideAreAnnotated() async throws {
        let alert = try await export("> [!NOTE]\n> [Note](https://example.com/note)")
        let note = links(in: alert)
        XCTAssertEqual(note.compactMap { $0.url?.lastPathComponent }, ["note"])
        if let link = note.first {
            let title = try XCTUnwrap(places(of: "Note", in: alert).min { $0.rect.minY > $1.rect.minY })
            XCTAssertFalse(PrintedLinks.sharesLine(title.rect, link.rect), "the body's Note, not the title")
        }
        let table = try await export("| a | docs |\n|---|---|\n| [docs](https://example.com/docs) docs | b |")
        let cell = links(in: table)
        XCTAssertEqual(cell.compactMap { $0.url?.lastPathComponent }, ["docs"])
        if let link = cell.first {
            let onRow = places(of: "docs", in: table).filter { PrintedLinks.sharesLine($0.rect, link.rect) }
                .sorted { $0.rect.minX < $1.rect.minX }
            XCTAssertEqual(onRow.map { covers(link, $0) }, [true, false], "the row's first docs")
        }
    }

    /// A text that repeats a unit thousands of times pays one step per
    /// occurrence, its freedom checked in a logarithmic step — never the
    /// unit's length per occurrence (200 units "x" … "x"×200
    /// over 20 000 "x" took 403 M steps).
    func testARepetitiveTextPaysPerOccurrence() {
        func cost(units sizes: ClosedRange<Int>, text length: Int) -> (work: Int, bound: Int) {
            let units = sizes.map { size in unit(String(repeating: "x", count: size), order: size) }
            let text = [Unicode.Scalar](repeating: "x", count: length)
            let occurrences = sizes.reduce(0) { $0 + max(0, length - $1 + 1) }
            PrintedLinks.placeWork.reset()
            _ = PrintedLinks.place(units, in: text)
            let log = Int(log2(Double(length))) + 2
            return (PrintedLinks.placeWork.count,
                    2 * units.reduce(0) { $0 + $1.text.count } + 2 * length + occurrences * (2 * log + 4)
                        + length * (log + 4))
        }
        // Long units: their length times their occurrences would be ~300 x
        // the occurrences.
        let result = cost(units: 400...419, text: 2000)
        XCTAssertLessThanOrEqual(result.work, result.bound, "per occurrence, not per scalar of it")
    }

    // MARK: - Headings in list items on paper

    /// A list item can BE a heading (`- ## Title`, `1. # Title`: a heading
    /// row, `MarkdownBlock.itemHeading`, its marker at the heading's size),
    /// or hold one as a later block (`- a⏎⏎  ### h`, an owned heading). Print
    /// draws a heading row as two `Text`s — the marker in its column, the
    /// title at the row's text (`PrintedTextBlock`) — and the title is
    /// exactly the unit `PrintedLinks.units` lists for a heading
    /// (`renderHeader`): every link gets one annotation over its own words,
    /// the marker none. Also in a nested item, as an item's later block,
    /// and in a heading row that goes to the next page with the item after it
    /// (a page end where the row fits alone, not with that item).
    func testALinkInAHeadingInAListItemIsAnnotatedOverItsWords() async throws {
        /// This test's document: `size` quarters of filler before the moved
        /// row — `size / 4` paragraphs, the last `size % 4` × 12 words longer
        /// (a line or two more: steps finer than the item after the row) and
        /// ending in "fillend" — and the item after the row or not.
        func document(_ size: Int, next: Bool) -> String {
            var filler = (1...size / 4).map { "Filler line \($0) to bring the next row to the page's end." }
            filler[filler.count - 1] += String(repeating: " more", count: size % 4 * 12) + " fillend."
            return """
            - ## [Title](https://example.com/t) and text
            - next

            1. # See [alpha](https://example.com/a) and [beta](https://example.com/b)
            2. two

            - item

              ### Later [gamma](https://example.com/c) block

            - outer
              - #### Nested [delta](https://example.com/d) row

            \(filler.joined(separator: "\n\n"))

            - ## Moved [epsilon](https://example.com/e) row
            """ + (next ? "\n- the item after it" : "")
        }
        // The least filler that sends the row to the fourth page (searched,
        // not written down: where a page ends moves with the fonts' metrics).
        var (least, most) = (80, 240)
        while least < most {
            let size = (least + most) / 2
            if try line(of: "Moved", in: await export(document(size, next: true))).page >= 3 {
                most = size
            } else {
                least = size + 1
            }
        }
        let pdf = try await export(document(least, next: true))
        let found = links(in: pdf)
        let expected: [(url: String, words: String)] = [("t", "Title"), ("a", "alpha"), ("b", "beta"),
                                                        ("c", "gamma"), ("d", "delta"), ("e", "epsilon")]
        XCTAssertEqual(found.map { $0.url?.absoluteString ?? "jump" }, expected.map { "https://example.com/" + $0.url },
                       "one annotation per link, nothing else")
        for (link, want) in zip(found, expected) {
            XCTAssertEqual(link.words, want.words, "\(want.url): over its own words")
            let place = try XCTUnwrap(places(of: want.words, in: pdf).first, want.words)
            XCTAssertTrue(covers(link, place), "\(want.url): on the page and line its words are on")
        }
        // The moved row: on the page after the filler's end, with the item
        // after it — and without that item it stays on the filler's page.
        let moved = try XCTUnwrap(found.last)
        let fillerEnd = try line(of: "fillend", in: pdf)
        XCTAssertEqual(moved.page, fillerEnd.page + 1, "the row and its annotation went to the next page")
        XCTAssertEqual(moved.page, try line(of: "the item after it", in: pdf).page, "with the item after it")
        let alone = try await export(document(least, next: false))
        XCTAssertEqual(try line(of: "Moved", in: alone).page, try line(of: "fillend", in: alone).page,
                       "alone, the row fits on the filler's last page")
    }

    /// A heading row whose title is one link taller than a page is cut
    /// between its lines (`PrintedLineCuts`) like any block: its link is
    /// annotated on every page it is drawn on, every line once, the marker
    /// in none.
    func testALinkedHeadingRowCutByAPageIsAnnotatedOnEachPage() async throws {
        let text = (1...240).map { "w\($0)" }.joined(separator: " ")
        let pdf = try await export("- # [\(text)](https://example.com/row)\n- next")
        let found = links(in: pdf)
        XCTAssertGreaterThan(pdf.pageCount, 1)
        XCTAssertEqual(Set(found.map(\.page)), Set(0..<pdf.pageCount), "on every page the row is drawn on")
        XCTAssertTrue(found.allSatisfy { $0.url?.absoluteString == "https://example.com/row" })
        XCTAssertEqual(found.map(\.words).joined(separator: " "), text,
                       "each line once: none lost at the cut, none on both pages, never the marker")
    }

    /// `[go](#title)` to a heading in a list item: the window's rule
    /// (`MarkdownView.followAnchor`: `HeadingAnchors.target` over every
    /// `.heading` block, an item's heading row and an owned heading
    /// included, GitHub's ids counted over all of them) names the item's
    /// heading block, and the PDF jumps to that block — the page and top its
    /// bookmark opens at, the title's line right under it. Duplicated titles
    /// count as in the window (`step`, `step-1`).
    func testAnInDocumentLinkToAHeadingInAListItemJumpsToIt() async throws {
        let filler = (1...40).map { "Filler line \($0) to push the steps down." }.joined(separator: "\n\n")
        let markdown = """
            # Start

            Go to [the row](#install-step), [the later one](#later-heading), [the nested](#deep-step) \
            and [the second step](#step-1).

            \(filler)

            1. ## Install step
            2. two

            - item

              ### Later heading

            - outer
              - #### Deep step

            ## Step

            - ## Step
            """
        // The window's parse and rule.
        let windowBlocks = MarkdownBlockParser(colorScheme: .light).parse(markdown)
        let windowRenderer = MarkdownRenderer(theme: MarkdownTheme.cached(for: .light))
        let anchors = HeadingAnchors.headings(of: windowBlocks, renderer: windowRenderer)
        func windowTarget(_ fragment: String) -> String? {
            guard case .heading(let id) = HeadingAnchors.target(forFragment: fragment, in: anchors),
                  let block = windowBlocks.first(where: { $0.id == id }),
                  case .heading(_, let title, _) = block.content else { return nil }
            return "\(title)\(block.itemHeading != nil ? " (row)" : block.listIndent > 0 ? " (owned)" : "")"
        }
        XCTAssertEqual(["install-step", "later-heading", "deep-step", "step-1"].map(windowTarget),
                       ["Install step (row)", "Later heading (owned)", "Deep step (row)", "Step (row)"],
                       "the window names the item's heading")

        let pdf = try await export(markdown)
        let found = links(in: pdf)
        XCTAssertEqual(found.map(\.words), ["the row", "the later one", "the nested", "the second step"])
        for (link, title) in zip(found, ["Install step", "Later heading", "Deep step", "Step"]) {
            let jump = try XCTUnwrap(link.jump, link.words)
            // The title's line: the LAST "Step" for the second step.
            let lines = pdf.findString(title, withOptions: []).compactMap { selection -> (page: Int, rect: CGRect)? in
                guard let page = selection.pages.first else { return nil }
                return (pdf.index(for: page), selection.bounds(for: page))
            }
            let line = try XCTUnwrap(title == "Step" ? lines.last : lines.first, title)
            XCTAssertEqual(jump.page, line.page, "\(link.words): the heading's page")
            XCTAssertGreaterThanOrEqual(jump.y, line.rect.maxY - 0.5, "\(link.words): at or above its line")
            XCTAssertLessThanOrEqual(jump.y, line.rect.maxY + PDFOutlineWriter.headroom + 0.5,
                                     "\(link.words): the line at the top, as its bookmark opens")
        }
        // The bookmark of each item heading opens where its link jumps.
        let marks = outline(pdf)
        for (link, title) in zip(found, ["Install step", "Later heading", "Deep step"]) {
            let jump = try XCTUnwrap(link.jump)
            XCTAssertTrue(marks.contains("\(title) p\(jump.page) y\(Int(jump.y))"), "\(title): \(marks)")
        }
    }

    /// A heading inside a quote or an alert (1.17, `QuotedHeadings`): an
    /// in-document link to it jumps to its line — a destination the quote
    /// writes where its heading prints (`Unit.Mark`, found on the block's
    /// scratch page as a note's line is) — and its bookmark is a leaf of the
    /// outline under the section that holds it, opening at the same place;
    /// in a quote, an alert and a quoted item, the line deep in its quote
    /// and the quote far down the document. The tree is the Contents
    /// sidebar's (`ToCEntry.entries`).
    func testAnInDocumentLinkToAQuotedHeadingJumpsToItsLine() async throws {
        let filler = (1...40).map { "Filler line \($0) to push the quotes down." }.joined(separator: "\n\n")
        let lines = (1...12).map { "> line \($0) of the quote" }.joined(separator: "\n")
        let markdown = """
            # Start

            Go to [the quoted](#quoted-title), [the alert's](#alert-title) and [the deep one](#deep-title).

            \(filler)

            \(lines)
            >
            > ## Quoted title
            > text

            > [!NOTE]
            > first
            >
            > ### Alert title

            > - item
            >   #### Deep title

            ## Next

            Text.
            """
        let pdf = try await export(markdown)
        let found = links(in: pdf)
        XCTAssertEqual(found.map(\.words), ["the quoted", "the alert's", "the deep one"])
        let marks = outline(pdf)
        for (link, title) in zip(found, ["Quoted title", "Alert title", "Deep title"]) {
            let jump = try XCTUnwrap(link.jump, link.words)
            let line = try XCTUnwrap(places(of: title, in: pdf).first, title)
            XCTAssertEqual(jump.page, line.page, "\(link.words): the heading's page")
            XCTAssertGreaterThanOrEqual(jump.y, line.rect.maxY - 0.5, "\(link.words): at or above its line")
            XCTAssertLessThanOrEqual(jump.y, line.rect.maxY + PDFOutlineWriter.headroom + 0.5,
                                     "\(link.words): the line at the top")
            XCTAssertTrue(marks.contains("\(title) p\(jump.page) y\(Int(jump.y))"), "\(title): \(marks)")
        }
        var tree: [String] = []
        func walk(_ item: PDFOutline, depth: Int) {
            for index in 0..<item.numberOfChildren {
                guard let child = item.child(at: index) else { continue }
                tree.append(String(repeating: "  ", count: depth) + (child.label ?? ""))
                walk(child, depth: depth + 1)
            }
        }
        if let root = pdf.outlineRoot { walk(root, depth: 0) }
        XCTAssertEqual(tree, ["Start", "  Quoted title", "  Alert title", "  Deep title", "  Next"])
    }

    /// What the PDF outline does with headings in list items, against the
    /// window's Contents sidebar (`ToCEntry.entries`, the list the outline
    /// is made from: `PDFOutlinePlan.headings`). Both list every one of
    /// them, with the same titles and in the same order, and neither lets
    /// one open a section: in the PDF such a heading is a LEAF under the
    /// last heading that opens a section, and Contents indents it at least
    /// one step under that heading (`outlineLevel`).
    ///
    /// Where they read differently (recorded, NOT decided
    /// here): Contents is a flat list indented by `outlineLevel`, the PDF a
    /// tree. (1) Two item headings in a row, the second deeper (`- ### a`
    /// then `  - #### b` under `## S`): Contents indents b under a, so b
    /// reads as a's child; the PDF puts both side by side under S. (2) An
    /// item heading before any section (`- # Step⏎## Next`): Contents
    /// indents Next under Step; the PDF has Step and Next side by side at
    /// the top. (3) Under a level-6 heading (`###### Deep⏎- # Step`):
    /// Contents puts Step level with Deep (the indent stops at 6); the PDF
    /// puts Step under Deep.
    func testThePDFOutlineListsHeadingsInListItemsAsLeaves() async throws {
        func both(_ markdown: String) async throws -> (pdf: [String], contents: [String]) {
            let blocks = MarkdownBlockParser(colorScheme: .light).parse(markdown)
            let contents = ToCEntry.entries(of: blocks).map { "\($0.title) \($0.outlineLevel)" }
            let pdf = try await export(markdown)
            var tree: [String] = []
            func walk(_ item: PDFOutline, depth: Int) {
                for index in 0..<item.numberOfChildren {
                    guard let child = item.child(at: index) else { continue }
                    tree.append(String(repeating: "  ", count: depth) + (child.label ?? ""))
                    walk(child, depth: depth + 1)
                }
            }
            if let root = pdf.outlineRoot { walk(root, depth: 0) }
            return (tree, contents)
        }
        // They agree: the item headings are leaves under the section.
        let agree = try await both("# Top\n\n1. ## Step one\n2. two\n\n- item\n\n  ### Later\n\n## Next\n\nText.")
        XCTAssertEqual(agree.pdf, ["Top", "  Step one", "  Later", "  Next"])
        XCTAssertEqual(agree.contents, ["Top 1", "Step one 2", "Later 3", "Next 2"])
        // (1) a deeper item heading after another.
        let deeper = try await both("## S\n\n- ### a\n  - #### b\n\nText.")
        XCTAssertEqual(deeper.pdf, ["S", "  a", "  b"], "the PDF: side by side under S")
        XCTAssertEqual(deeper.contents, ["S 2", "a 3", "b 4"], "Contents: b indented under a")
        // (2) before any section.
        let first = try await both("- # Step\n\n## Next\n\nText.")
        XCTAssertEqual(first.pdf, ["Step", "Next"], "the PDF: side by side")
        XCTAssertEqual(first.contents, ["Step 1", "Next 2"], "Contents: Next indented under Step")
        // (3) under a level-6 heading.
        let deep = try await both("###### Deep\n\n- # Step\n\nText.")
        XCTAssertEqual(deep.pdf, ["Deep", "  Step"], "the PDF: Step under Deep")
        XCTAssertEqual(deep.contents, ["Deep 6", "Step 6"], "Contents: level with Deep")
    }

    /// A footnote reference and a formula in a heading row print as in a
    /// plain heading: the reference numbered by first reference (the row's
    /// comes first: ¹), annotated over its number and jumping to its note's
    /// line; a `#fnref:1` link jumps back to that reference in the row; the
    /// formula typeset at the heading's size — the same picture as in a
    /// plain heading of that level — and, as link text, inside its link's
    /// annotation.
    func testAFootnoteAndAFormulaInAHeadingRowPrintAsInAHeading() async throws {
        let filler = (1...40).map { "Filler line \($0) to push the notes down." }.joined(separator: "\n\n")
        let markdown = """
            - ## Row claim[^a] with $x^2$ inside
            - next

            ## Plain claim[^b] with $x^2$ inside

            - ## Row [$h$ link](https://example.com/h) end

            ## Plain [$h$ link](https://example.com/p) end

            \(filler)

            Back to [the row's reference](#fnref:1).

            [^a]: Note alpha says where the row's claim comes from.
            [^b]: Note beta says where the plain claim comes from.
            """
        let data = try await exportData(markdown, exportOptions())
        let pdf = try XCTUnwrap(PDFDocument(data: data))
        let found = links(in: pdf)
        // The references: ¹ in the row, ² in the plain heading, each a jump
        // to its note's line.
        let alpha = try line(of: "Note alpha says", in: pdf), beta = try line(of: "Note beta says", in: pdf)
        let references = found.filter { $0.url == nil && ["¹", "²"].contains($0.words) }
        XCTAssertEqual(references.map(\.words), ["¹", "²"], "numbered by first reference, each over its number")
        guard references.count == 2 else { return }
        let rowLine = try line(of: "Row claim", in: pdf), plainLine = try line(of: "Plain claim", in: pdf)
        XCTAssertTrue(PrintedLinks.sharesLine(references[0].rect, rowLine.rect), "¹ in the row")
        XCTAssertTrue(PrintedLinks.sharesLine(references[1].rect, plainLine.rect), "² in the plain heading")
        for (reference, note) in zip(references, [alpha, beta]) {
            let jump = try XCTUnwrap(reference.jump, reference.words)
            XCTAssertEqual(jump.page, note.page, "\(reference.words): the note's page")
            XCTAssertGreaterThanOrEqual(jump.y, note.rect.maxY - 0.5)
            XCTAssertLessThanOrEqual(jump.y, note.rect.maxY + PDFOutlineWriter.headroom + 0.5)
        }
        let back = try XCTUnwrap(found.first { $0.words == "the row's reference" })
        XCTAssertEqual(back.jump?.page, references[0].page, "back to the row's reference")
        XCTAssertGreaterThanOrEqual(back.jump?.y ?? 0, references[0].rect.maxY - 0.5)
        XCTAssertLessThanOrEqual(back.jump?.y ?? 0, references[0].rect.maxY + PDFOutlineWriter.headroom + 3)
        // The formulas: 4 pictures, the row's as big as the plain heading's.
        let frames = try pictures(data)
        XCTAssertEqual(frames.count, 4, "four formulas")
        let rowFormula = try XCTUnwrap(frames.first { PrintedLinks.sharesLine($0, rowLine.rect) })
        let plainFormula = try XCTUnwrap(frames.first { PrintedLinks.sharesLine($0, plainLine.rect) })
        XCTAssertEqual(rowFormula.width, plainFormula.width, accuracy: 0.01, "at the heading's size")
        XCTAssertEqual(rowFormula.height, plainFormula.height, accuracy: 0.01, "at the heading's size")
        // A formula as link text: inside its annotation, row and plain alike.
        for url in ["https://example.com/h", "https://example.com/p"] {
            let link = try XCTUnwrap(found.first { $0.url?.absoluteString == url }, url)
            XCTAssertEqual(link.words, "link", url)
            XCTAssertEqual(covered(by: link, frames).count, 1, "\(url): its formula in its rect")
        }
    }

    // MARK: - Every printed kind

    /// Every kind of printed text draws its links and gets them: what
    /// `PrintedLinks.units` lists is what the views draw (a unit listed but
    /// drawn otherwise would lose its links here).
    func testEveryPrintedKindHasItsLinks() async throws {
        let kinds: [(String, String)] = [
            ("paragraph", "A paragraph with [k01 link](https://example.com/k01)."),
            ("heading", "## Heading with [k02 link](https://example.com/k02)"),
            ("bullet", "- item with [k03 link](https://example.com/k03)"),
            ("ordered", "1. item with [k04 link](https://example.com/k04)"),
            ("task", "- [ ] task with [k05 link](https://example.com/k05)"),
            ("nested", "- a\n    - nested with [k06 link](https://example.com/k06)"),
            ("quote", "> quote with [k07 link](https://example.com/k07)"),
            ("quote2", "> > nested quote with [k08 link](https://example.com/k08)"),
            ("alert", "> [!WARNING]\n> alert with [k09 link](https://example.com/k09)"),
            ("header", "| [k10 link](https://example.com/k10) | B |\n|---|---|\n| x | y |"),
            ("cell", "| A | B |\n|---|---|\n| x | cell [k11 link](https://example.com/k11) |"),
            ("summary", "<details>\n<summary>Summary [k12 link](https://example.com/k12)</summary>\n\nBody.\n\n</details>"),
            ("quoted item", "- item\n\n    > quote under it with [k13 link](https://example.com/k13)"),
            ("bold", "**bold [k14 link](https://example.com/k14)** and `code` after"),
            ("footnote", "Cited[^k15].\n\n[^k15]: a note with [k15 link](https://example.com/k15) in it"),
            ("quoted list", "> - first\n> - quoted item with [k16 link](https://example.com/k16)"),
            ("alert list", "> [!TIP]\n> 1. one\n> 1. counted item with [k17 link](https://example.com/k17)"),
        ]
        let pdf = try await export(kinds.map(\.1).joined(separator: "\n\n"))
        let found = links(in: pdf)
        for (index, kind) in kinds.enumerated() {
            let tag = String(format: "k%02d", index + 1)
            let matches = found.filter { $0.url?.absoluteString == "https://example.com/\(tag)" }
            XCTAssertEqual(matches.count, 1, "\(kind.0): one annotation")
            XCTAssertEqual(matches.first?.words, "\(tag) link", "\(kind.0): over its words")
        }
        XCTAssertEqual(found.filter { $0.url != nil }.count, kinds.count)
        XCTAssertEqual(found.filter { $0.url == nil }.map(\.words), ["¹"], "and the note's reference, a jump")
    }

    // MARK: - The rest of the PDF is the same

    /// Links add annotations and nothing else: with them and without, the
    /// pages' content streams are the same bytes, the text, page numbers,
    /// outline and title are kept, and the size grows by the annotations
    /// only — in the standard look and in a dark theme. (No copy of the PDF
    /// is made: the annotations are written with the pages.)
    func testLinksChangeNothingElse() async throws {
        let markdown = """
            # Guide

            See [the site](https://example.com/site) and [the end](#end).

            \((1...60).map { "Line \($0) with [link \($0)](https://example.com/\($0)) inside." }.joined(separator: "\n\n"))

            ## End

            The end.
            """
        for theme in [nil, MarkdownTheme.theme(named: ThemeName.nord, colorScheme: .dark)] {
            let label = theme?.name ?? "standard"
            let with = try await exportData(markdown, exportOptions(theme: theme, pageNumbers: true))
            let without = try await exportData(markdown, exportOptions(theme: theme, links: false, pageNumbers: true))
            let a = try XCTUnwrap(PDFDocument(data: with)), b = try XCTUnwrap(PDFDocument(data: without))
            XCTAssertEqual(a.pageCount, b.pageCount, label)
            XCTAssertGreaterThan(a.pageCount, 1, label)
            XCTAssertEqual(try contentStreams(with), try contentStreams(without), "\(label): the pages' drawing")
            for index in 0..<a.pageCount {
                XCTAssertEqual(a.page(at: index)?.string, b.page(at: index)?.string, "\(label) page \(index + 1)")
                XCTAssertEqual(b.page(at: index)?.annotations.count, 0, label)
            }
            XCTAssertEqual(links(in: a).count, 62, label)
            XCTAssertEqual(outline(a), outline(b), label)
            XCTAssertEqual(outline(a).count, 2, label)
            XCTAssertEqual(a.documentAttributes?[PDFDocumentAttribute.titleAttribute] as? String, "Links", label)
            // The bytes added are the annotations' (CoreGraphics writes each
            // as an annotation, an action and its address: about 300 bytes).
            let perLink = Double(with.count - without.count) / Double(links(in: a).count)
            XCTAssertLessThan(perLink, 400, "\(label): \(with.count) vs \(without.count) bytes")
        }
    }

    /// A PDF without a working link is the same bytes as one written without
    /// links at all (dates and /ID aside): nothing is drawn twice, nothing
    /// added — also when its links are local paths, which are no PDF links.
    func testAPDFWithoutLinksIsTheSameBytes() async throws {
        for markdown in ["# Title\n\nPlain text, `https://example.com/in-code`, a table:\n\n| a | b |\n|---|---|\n| 1 | 2 |",
                         "Local [notes](notes.md) and [hosts](file:///etc/hosts) and [gone](#missing) only."] {
            let with = try await exportData(markdown, exportOptions())
            let without = try await exportData(markdown, exportOptions(links: false))
            XCTAssertEqual(Self.normalized(with), Self.normalized(without), markdown)
        }
    }

    /// Print has no links: its options never ask for them; only Export as
    /// PDF's do.
    func testOnlyExportAsPDFHasLinks() {
        XCTAssertFalse(ExportOptions.forPrint(fonts: .system).links)
        XCTAssertFalse(ExportOptions.standard(fonts: .system).links)
        XCTAssertFalse(ExportOptions.documentTheme(MarkdownTheme.theme(named: ThemeName.nord, colorScheme: .dark)).links)
        XCTAssertTrue(ExportOptions.forExport(usesCurrentTheme: false, windowTheme: nil).links)
        XCTAssertTrue(ExportOptions.forExport(usesCurrentTheme: true,
                                              windowTheme: MarkdownTheme.theme(named: ThemeName.nord,
                                                                               colorScheme: .dark)).links)
    }

    // MARK: - Items of a list drawn from the right edge (#83)

    /// An English item after a block of code in a Hebrew list keeps its
    /// link, as in 1.18: PDFKit reads its marker anywhere (on a line of its
    /// own, before the text, all numbers at the page's end), so the item is
    /// looked for without it. Each link stands on its own words.
    func testAnEnglishItemOfATurnedListKeepsItsLink() async throws {
        let code = "\n\n  ```\n  code\n  ```\n\n"
        let long = (1...24).map { "word\($0)" }.joined(separator: " ")
        let lists: [(markdown: String, words: [String])] = [
            ("- שלום\(code)- [docs](https://e.com/docs)\n- see [guide](https://e.com/guide) now\n"
                + "- \(long) [wrapped](https://e.com/wrapped) end\n  - [nested](https://e.com/nested)\n",
             ["docs", "guide", "wrapped", "nested"]),
            ("1. שלום\(code.replacingOccurrences(of: "\n  ", with: "\n   "))2. [docs](https://e.com/docs)\n"
                + "3. see [guide](https://e.com/guide) now.\n", ["docs", "guide"]),
            ("- [ ] שלום\(code)- [x] [docs](https://e.com/docs)\n- [ ] see [guide](https://e.com/guide)\n", ["docs", "guide"]),
        ]
        for (markdown, words) in lists {
            let found = links(in: try await export(markdown))
            XCTAssertEqual(found.compactMap { $0.url?.lastPathComponent }.sorted(), words.sorted(), String(markdown.prefix(9)))
            for link in found { XCTAssertEqual(link.words, link.url?.lastPathComponent, String(markdown.prefix(9))) }
        }
    }

    /// Never in a wrong place: a page whose reading lost an item's own words
    /// but holds them inside another item gets no link; read whole, the item
    /// has its place. Control: `standsByItsMarker` always true links the
    /// other item's word.
    func testAnItemWhoseWordsWereNotReadIsNotPlacedOnAnother() async throws {
        let pdf = try await export("- hello docs now\n- docs\n")
        let page = try XCTUnwrap(pdf.page(at: 0))
        var item = unit("docs", [(0..<4, "https://e.com/docs")])
        item.marker = ["•"]
        let string = try XCTUnwrap(page.string)
        let whole = PrintedLinks.locate([item, unit("hellodocsnow", order: 1)], on: page)
        XCTAssertEqual(whole.links.count, 1, "its own words")
        var cut = PrintedLinks.Reading(string: string)
        let own = try XCTUnwrap(cut.text.indices.last { cut.text[$0] == "d" })
        cut.text.removeSubrange(own...); cut.ranges.removeSubrange(own...)
        cut.order.removeSubrange(own...); cut.breaks.removeSubrange(own...)
        let first = PrintedLinks.place([item], in: cut.text, breaks: cut.breaks)
        XCTAssertEqual(first.count, 1, "only the other item's word is left to find")
        XCTAssertFalse(PrintedLinks.standsByItsMarker(item, at: try XCTUnwrap(first.first?.1), in: cut, on: page))
    }

    // MARK: - Placing units

    private func unit(_ text: String, _ links: [(Range<Int>, String)] = [], order: Int = 0) -> PrintedLinks.Unit {
        PrintedLinks.Unit(text: Array(text.unicodeScalars),
                          links: links.map { .init(range: $0.0, target: .web(URL(string: $0.1)!)) }, order: order)
    }

    private func starts(_ units: [PrintedLinks.Unit], in text: String,
                        bounds: ((Range<Int>) -> CGRect?)? = nil) -> [String: [Int]] {
        var result: [String: [Int]] = [:]
        for (unit, start) in PrintedLinks.place(units, in: Array(text.unicodeScalars), bounds: bounds) {
            result[String(String.UnicodeScalarView(unit.text)), default: []].append(start)
        }
        return result.mapValues { $0.sorted() }
    }

    /// A unit is found only from a break to a break of the page's reading
    /// (`Reading.breaks`: after white space, a line break or nothing): never
    /// inside a word — "-mail" is not in "e-mail", "mail" not in "mailbox" —
    /// but on a line of its own, or after a space, it is.
    func testAUnitIsNeverFoundInsideAWord() {
        func placed(_ unit: String, in page: String) -> [Int] {
            let read = PrintedLinks.Reading(string: page)
            return PrintedLinks.place([self.unit(unit, [(0..<1, "https://example.com")])], in: read.text,
                                      breaks: read.breaks).map(\.1)
        }
        XCTAssertEqual(placed("-mail", in: "Send an e-mail first"), [])
        XCTAssertEqual(placed("mail", in: "a mailbox"), [])
        XCTAssertEqual(placed("mail", in: "e-mail"), [])
        XCTAssertEqual(placed("-mail", in: "Send an\n-mail first"), [6], "a line of its own")
        XCTAssertEqual(placed("mail", in: "a mail box"), [1], "between spaces")
        XCTAssertEqual(placed("mailbox", in: "a mail box"), [1], "white space is not compared")
    }

    /// A text found at two places that overlap is placed nowhere — even
    /// when as many units share it as there are places (which is which, and
    /// where each one is, are both open); apart, they are paired by reading
    /// order.
    func testOverlappingOccurrencesPlaceNothing() {
        let pair = [unit("docsdocs", [(0..<4, "https://example.com/a")], order: 0),
                    unit("docsdocs", [(0..<4, "https://example.com/b")], order: 1)]
        let bounds: (Range<Int>) -> CGRect? = { CGRect(x: CGFloat($0.lowerBound), y: 0, width: CGFloat($0.count), height: 1) }
        XCTAssertEqual(starts(pair, in: "docsdocsdocs", bounds: bounds), [:])
        XCTAssertEqual(starts(pair, in: "docsdocs|docsdocs", bounds: bounds), ["docsdocs": [0, 9]])
    }

    /// A unit is found by its whole text; a longer one first, so a short one
    /// never lands inside it; the same unit drawn twice is placed twice; a
    /// text shared by units with other links, or drawn more often than
    /// listed, is placed nowhere; a unit not drawn is not found.
    func testUnitsArePlacedOnlyWhereCertain() {
        let link = [(0..<4, "https://example.com/a")]
        XCTAssertEqual(starts([unit("docs", link), unit("readthedocs")], in: "readthedocsdocs"), ["docs": [11]],
                       "inside the longer unit: taken")
        XCTAssertEqual(starts([unit("docs", link), unit("docs", link)], in: "xdocsydocs"), ["docs": [1, 6]],
                       "the same unit twice")
        XCTAssertEqual(starts([unit("docs", link), unit("docs", link), unit("docs", link)], in: "docsxdocs"),
                       ["docs": [0, 5]], "a page draws some of the same units (a table's rows)")
        XCTAssertEqual(starts([unit("docs", link), unit("docs", [(0..<4, "https://example.com/b")])],
                              in: "docsxdocs"), [:], "same text, other links: the order is open")
        XCTAssertEqual(starts([unit("docs", link), unit("docs")], in: "docsxdocs"), [:],
                       "same text, one plain: the order is open")
        XCTAssertEqual(starts([unit("docs", link)], in: "docsxdocs"), [:], "drawn more often than listed")
        XCTAssertEqual(starts([unit("docs", link)], in: "nothinghere"), [:])
        XCTAssertEqual(starts([unit("docs", link), unit("docs")], in: "docs"), [:],
                       "one drawn, which one is open")
    }

    /// Units that share a text but not their links are paired with the
    /// occurrences by reading order — only when every one of them is found.
    func testUnitsThatShareATextArePairedInReadingOrder() {
        let a = [(0..<4, "https://example.com/a")], b = [(0..<4, "https://example.com/b")]
        // A two-by-two table read column by column ("docs" at 0, 4, 8, 12):
        // column 1 is rows 1 and 2, column 2 too. Units in row order:
        // row 1 (plain, a), row 2 (b, plain).
        let cells: [Int: CGRect] = [0: CGRect(x: 0, y: 100, width: 30, height: 10),
                                    4: CGRect(x: 0, y: 80, width: 30, height: 10),
                                    8: CGRect(x: 50, y: 100, width: 30, height: 10),
                                    12: CGRect(x: 50, y: 80, width: 30, height: 10)]
        let units = [unit("docs", order: 0), unit("docs", a, order: 1), unit("docs", b, order: 2),
                     unit("docs", order: 3)]
        var placed: [String: Int] = [:]
        for (unit, start) in PrintedLinks.place(units, in: Array("docsdocsdocsdocs".unicodeScalars),
                                                bounds: { cells[$0.lowerBound] }) {
            placed[unit.links[0].target == .web(URL(string: "https://example.com/a")!) ? "a" : "b"] = start
        }
        XCTAssertEqual(placed, ["a": 8, "b": 4], "a: row 1 column 2; b: row 2 column 1")
        XCTAssertEqual(starts(Array(units.prefix(3)), in: "docsdocsdocsdocs", bounds: { cells[$0.lowerBound] }),
                       [:], "one more occurrence than units: open")
        XCTAssertEqual(starts(units, in: "docsdocsdocsdocs"), [:], "no positions: open")
    }

    /// Reading order: rows top to bottom (rects that overlap vertically are
    /// one row, however each is aligned in it), left to right in a row.
    func testReadingOrderKeepsARowTogether() {
        let rects = [CGRect(x: 100, y: 90, width: 20, height: 10),   // row 1, right, centred lower
                     CGRect(x: 0, y: 60, width: 20, height: 10),     // row 2, left
                     CGRect(x: 0, y: 80, width: 20, height: 30),     // row 1, left, tall
                     CGRect(x: 100, y: 60, width: 20, height: 10)]   // row 2, right
        XCTAssertEqual(PrintedLinks.readingOrder(rects), [2, 0, 1, 3])
    }

    /// What is compared: no white space or line breaks (wrapping moves
    /// them), no invisible format characters, no emoji (pictures), composed.
    func testTheComparedTextIsWhatAPDFHolds() {
        func compared(_ text: String) -> String {
            String(String.UnicodeScalarView(text.flatMap { PrintedLinks.comparable($0) }))
        }
        XCTAssertEqual(compared("a b\nc\u{00A0}d\u{2060}e\u{00AD}f"), "abcdef")
        XCTAssertEqual(compared("go 🚀 now 👍🏽 ok ❤️"), "gonowok")
        XCTAssertEqual(compared("#1 * © e\u{0301}"), "#1*©é", "text-presentation symbols stay; composed")
    }

    // MARK: - Helpers

    /// Each page's content stream, decoded.
    private func contentStreams(_ data: Data) throws -> [Data] {
        let document = try XCTUnwrap(CGPDFDocument(XCTUnwrap(CGDataProvider(data: data as CFData))))
        return try (1...document.numberOfPages).map { index in
            let dictionary = try XCTUnwrap(document.page(at: index)?.dictionary)
            var stream: CGPDFStreamRef?
            XCTAssertTrue(CGPDFDictionaryGetStream(dictionary, "Contents", &stream))
            var format = CGPDFDataFormat.raw
            return try XCTUnwrap(CGPDFStreamCopyData(XCTUnwrap(stream), &format)) as Data
        }
    }

    /// The outline as labels with their destination page and top.
    private func outline(_ pdf: PDFDocument) -> [String] {
        var result: [String] = []
        func walk(_ item: PDFOutline) {
            for index in 0..<item.numberOfChildren {
                guard let child = item.child(at: index) else { continue }
                let page = child.destination?.page.map { pdf.index(for: $0) } ?? -1
                result.append("\(child.label ?? "") p\(page) y\(Int(child.destination?.point.y ?? -1))")
                walk(child)
            }
        }
        if let root = pdf.outlineRoot { walk(root) }
        return result
    }

    /// The bytes with the creation and modification dates and the /ID
    /// blanked: the only fields two writes of the same pages differ in.
    private static func normalized(_ data: Data) -> Data {
        var text = String(data: data, encoding: .isoLatin1) ?? ""
        for pattern in [#"\(D:[0-9Z'+\-]+\)"#, #"/ID \[\s*<[0-9a-fA-F]+>\s*<[0-9a-fA-F]+>\s*\]"#] {
            let regex = try? NSRegularExpression(pattern: pattern)
            text = regex?.stringByReplacingMatches(in: text, range: NSRange(text.startIndex..., in: text),
                                                   withTemplate: "(X)") ?? text
        }
        return text.data(using: .isoLatin1) ?? Data()
    }
}

// MARK: - Aligned on paper (#68 T6)

/// Print draws at a layout container's stamp what the window draws so:
/// text paragraphs, headings, pictures (their captions too) and rows of
/// pictures, centred on the printed column or at its right edge; a link's
/// rect lies over the text or the picture where it prints. Pins by role:
/// where PDFKit finds the words and the generator the pictures.
extension PrintedLinksTests {

    /// The printed column's edges on the first page: `PrintableMath.columnWidth`
    /// between the page's equal margins.
    private func printedColumn(_ pdf: PDFDocument) throws -> (minX: CGFloat, midX: CGFloat, maxX: CGFloat) {
        let width = try XCTUnwrap(pdf.page(at: 0)).bounds(for: .mediaBox).width
        let margin = (width - PrintableMath.columnWidth) / 2
        return (margin, width / 2, width - margin)
    }

    /// The whole printed line `word` is on (its first occurrence): every
    /// character PDFKit reads on that line.
    private func wholeLine(of word: String, in pdf: PDFDocument) throws -> CGRect {
        let place = try XCTUnwrap(places(of: word, in: pdf).first, word)
        let page = try XCTUnwrap(pdf.page(at: place.page))
        let line = try XCTUnwrap(page.selectionForLine(at: CGPoint(x: place.rect.midX, y: place.rect.midY)), word)
        return line.bounds(for: page)
    }

    /// Centred and right-aligned headings and paragraphs — a wrapped one,
    /// and its short line after a hard break — print centred on the column or ending at
    /// its edge, as the window draws them; a one-line link's rect lies over
    /// its words where they print. Without a container: at the column's
    /// leading edge, as always.
    func testAlignedTextAndItsLinksPrintAtTheirSide() async throws {
        let wrap = "long enough to wrap onto a second line on the printed page, so that each of its lines shows where print puts it in the column, ending here"
        let pdf = try await export("""
            <div align="center">

            ## Centred heading

            Centred paragraph \(wrap)  
            short cend.

            [centred link](https://example.com/c)

            </div>

            <div align="right">

            ## Right heading

            Right paragraph \(wrap)  
            short rend.

            [right link](https://example.com/r)

            </div>

            ## Natural heading

            Natural paragraph \(wrap)  
            short nend.

            [natural link](https://example.com/n)
            """)
        let column = try printedColumn(pdf)
        let centredHeading = try line(of: "Centred heading", in: pdf).rect
        XCTAssertEqual(centredHeading.midX, column.midX, accuracy: 1.5)
        XCTAssertEqual(try line(of: "Right heading", in: pdf).rect.maxX, column.maxX, accuracy: 1.5)
        XCTAssertEqual(try line(of: "Natural heading", in: pdf).rect.minX, column.minX, accuracy: 1.5)
        for (start, end, side) in [("Centred paragraph", "cend.", "C"), ("Right paragraph", "rend.", "R"),
                                   ("Natural paragraph", "nend.", "N")] {
            let first = try line(of: start, in: pdf).rect
            // Its last line ends with the paragraph: no trailing space.
            let last = try wholeLine(of: end, in: pdf)
            XCTAssertGreaterThan(first.minY, last.maxY - 1, "\(side): wraps")
            let lastWord = try XCTUnwrap(places(of: end, in: pdf).first).rect
            XCTAssertEqual(last.maxX, lastWord.maxX, accuracy: 0.5, "\(side): the line ends with its last word")
            switch side {
            case "C":
                // Its first line fills the column; its short last line is
                // centred: as much room before it as after its last word.
                XCTAssertEqual(lastWord.maxX - column.midX, column.midX - last.minX, accuracy: 2, side)
                XCTAssertGreaterThan(last.minX, column.minX + 40, side)
            case "R":
                XCTAssertEqual(lastWord.maxX, column.maxX, accuracy: 1.5, side)
                XCTAssertGreaterThan(last.minX, column.minX + 40, side)
            default:
                XCTAssertEqual(first.minX, column.minX, accuracy: 1.5, side)
                XCTAssertEqual(last.minX, column.minX, accuracy: 1.5, side)
            }
        }
        let found = links(in: pdf)
        XCTAssertEqual(found.map(\.words), ["centred link", "right link", "natural link"])
        XCTAssertEqual(found.map(\.url?.absoluteString), ["https://example.com/c", "https://example.com/r",
                                                          "https://example.com/n"])
        for (link, word) in zip(found, ["centred", "right", "natural"]) {
            XCTAssertTrue(covers(link, try XCTUnwrap(places(of: word + " link", in: pdf).first)), word)
        }
        XCTAssertEqual(found[0].rect.midX, column.midX, accuracy: 1.5)
        XCTAssertEqual(found[1].rect.maxX, column.maxX, accuracy: 1.5)
        XCTAssertEqual(found[2].rect.minX, column.minX, accuracy: 1.5)
    }

    /// A centred linked badge, a centred picture with its caption, a
    /// centred row of pictures (linked ones among them), a right-aligned
    /// picture and a natural one print at their side of the column; each
    /// link's rect is its picture's printed frame, the picture's teal under it.
    func testAlignedPicturesRowsAndTheirLinksPrintAtTheirSide() async throws {
        let folder = try pictureFolder()
        let markdown = """
            <div align="center">

            [![badge](pic.png)](https://example.com/badge)

            ![lone caption](pic.png)

            [![one](pic.png)](https://example.com/one) ![two](pic.png) [![three](pic.png)](https://example.com/three)

            </div>

            <div align="right">

            ![right caption](pic.png)

            </div>

            ![natural caption](pic.png)
            """
        let document = await PrintPreparation.prepare(documentText: markdown, options: exportOptions()) { _ in
            DiagramPictures.Collected()
        }
        let data = try XCTUnwrap(PDFExportManager.generateMultiPagePDF(
            document, documentURL: folder.appendingPathComponent("doc.md")))
        let pdf = try XCTUnwrap(PDFDocument(data: data))
        let column = try printedColumn(pdf)
        let frames = try pictures(data)
        XCTAssertEqual(frames.count, 7, "every picture prints, on the first page")
        guard frames.count == 7 else { return }
        let (badge, lone, one, two, three, right, natural) = (frames[0], frames[1], frames[2], frames[3], frames[4],
                                                             frames[5], frames[6])
        XCTAssertEqual(badge.midX, column.midX, accuracy: 0.5, "the badge")
        XCTAssertEqual(lone.midX, column.midX, accuracy: 0.5, "the picture")
        XCTAssertEqual(one.minY, three.minY, accuracy: 0.5, "one row")
        XCTAssertLessThan(one.maxX, two.minX)
        XCTAssertLessThan(two.maxX, three.minX)
        XCTAssertEqual((one.minX + three.maxX) / 2, column.midX, accuracy: 0.5, "the row")
        XCTAssertEqual(right.maxX, column.maxX, accuracy: 0.5, "the right picture")
        XCTAssertEqual(natural.minX, column.minX, accuracy: 0.5, "the natural picture")
        // The captions under them, at the same side.
        XCTAssertEqual(try line(of: "lone caption", in: pdf).rect.midX, column.midX, accuracy: 1.5)
        XCTAssertEqual(try line(of: "right caption", in: pdf).rect.maxX, column.maxX, accuracy: 1.5)
        XCTAssertEqual(try line(of: "natural caption", in: pdf).rect.minX, column.minX, accuracy: 1.5)
        // Each link over its picture as it prints.
        let found = links(in: pdf)
        XCTAssertEqual(found.map(\.url?.absoluteString), ["https://example.com/badge", "https://example.com/one",
                                                          "https://example.com/three"])
        for (link, frame) in zip(found, [badge, one, three]) {
            let label = link.url?.absoluteString ?? "?"
            XCTAssertEqual(link.rect.minX, frame.minX, accuracy: 0.5, label)
            XCTAssertEqual(link.rect.minY, frame.minY, accuracy: 0.5, label)
            XCTAssertEqual(link.rect.width, frame.width, accuracy: 0.5, label)
            XCTAssertEqual(link.rect.height, frame.height, accuracy: 0.5, label)
            let page = try XCTUnwrap(pdf.page(at: link.page))
            XCTAssertEqual(try colour(page, at: CGPoint(x: link.rect.midX, y: link.rect.midY)), "teal", label)
        }
    }

    /// The printed pieces of an aligned paragraph: ONE piece lined up as
    /// the window draws it, a blank line and a hard break inside it; its
    /// measured string (the rhythm's ink) is the natural paragraph's, as an
    /// alignment moves no line; a paragraph without a stamp prints its one
    /// `Text`, as before.
    func testAnAlignedParagraphIsOnePrintedPieceAndMeasuresAsANaturalOne() throws {
        struct NotAParagraph: Error {}
        let theme = MarkdownTheme.cached(for: .light)
        func text(_ markdown: String) throws -> AttributedString {
            let block = try XCTUnwrap(MarkdownBlockParser(theme: theme).parse(markdown).first)
            guard case .text(let text) = block.content else {
                // A failure, never a skip (review N1).
                XCTFail("not a paragraph: \(markdown)")
                throw NotAParagraph()
            }
            return text
        }
        let body = "First line with a hard break  \nits second line"
        let natural = try text(body)
        XCTAssertNil(PrintedText.pieces(of: natural))
        for (tag, alignment) in [("center", MarkdownBlock.Alignment.center), ("right", .right)] {
            let aligned = try text("<p align=\"\(tag)\">\n\(body)\n</p>")
            let pieces = try XCTUnwrap(PrintedText.pieces(of: aligned), tag)
            XCTAssertEqual(pieces.count, 1, tag)
            guard case .aligned(let lines, let side) = pieces.first else { return XCTFail("\(tag): \(pieces)") }
            XCTAssertEqual(side, alignment, tag)
            XCTAssertEqual(String(lines.characters), String(PrintedText.naturalLines(aligned).characters), tag)
            XCTAssertTrue(PrintedText.measured(aligned).isEqual(to: PrintedText.measured(natural)), tag)
        }
    }
}

// MARK: - HTML tables as layout (#68 T9)

extension PrintedLinksTests {

    /// The README's grid — a centred table of picture cells and caption
    /// cells — prints as the window draws it: each row of pictures one row
    /// centred on the column (the linked one with its link over it), each
    /// caption under its own picture (1.18, O28), both on one line, no
    /// table tag printed. The control: the same table without its
    /// `<div align="center">` prints at the column's leading edge.
    func testAnHTMLTableOfPicturesPrintsItsRowsAndCaptionsAsDrawn() async throws {
        let folder = try pictureFolder()
        let table = """
            <table>
            <tr>
            <td><img src="pic.png" alt="one"></td>
            <td><a href="https://example.com/two"><img src="pic.png" alt="two"></a></td>
            </tr>
            <tr>
            <td align="center"><em>First caption</em></td>
            <td align="center"><em>Second caption</em></td>
            </tr>
            </table>
            """
        for centred in [true, false] {
            let markdown = centred ? "<div align=\"center\">\n\(table)\n</div>" : table
            let document = await PrintPreparation.prepare(documentText: markdown, options: exportOptions()) { _ in
                DiagramPictures.Collected()
            }
            let data = try XCTUnwrap(PDFExportManager.generateMultiPagePDF(
                document, documentURL: folder.appendingPathComponent("doc.md")))
            let pdf = try XCTUnwrap(PDFDocument(data: data))
            let column = try printedColumn(pdf)
            let frames = try pictures(data)
            XCTAssertEqual(frames.count, 2, "both pictures print")
            guard frames.count == 2 else { return }
            XCTAssertEqual(frames[0].minY, frames[1].minY, accuracy: 0.5, "one row")
            XCTAssertLessThan(frames[0].maxX, frames[1].minX)
            let text = pdf.string ?? ""
            XCTAssertFalse(text.contains("<"), "no tag prints: \(text)")
            XCTAssertTrue(text.contains("First caption") && text.contains("Second caption"), "both print: \(text)")
            let first = try line(of: "First caption", in: pdf).rect
            let second = try line(of: "Second caption", in: pdf).rect
            XCTAssertEqual(first.midY, second.midY, accuracy: 0.5, "the captions on one line: \(text)")
            XCTAssertLessThan(first.maxY, frames[0].minY, "under the pictures (PDF y grows upwards)")
            XCTAssertEqual(first.midX, frames[0].midX, accuracy: 1.5, "each centred under its own picture")
            XCTAssertEqual(second.midX, frames[1].midX, accuracy: 1.5)
            if centred {
                XCTAssertEqual((frames[0].minX + frames[1].maxX) / 2, column.midX, accuracy: 0.5, "the row")
            } else {
                XCTAssertEqual(frames[0].minX, column.minX, accuracy: 0.5, "the row at the leading edge")
            }
            let found = links(in: pdf)
            XCTAssertEqual(found.map(\.url?.absoluteString), ["https://example.com/two"])
            if let link = found.first {
                XCTAssertEqual(link.rect.minX, frames[1].minX, accuracy: 0.5)
                XCTAssertEqual(link.rect.width, frames[1].width, accuracy: 0.5)
            }
        }
    }
}
