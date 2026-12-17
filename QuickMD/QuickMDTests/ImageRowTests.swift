import XCTest
import SwiftUI
import AppKit

/// v1.15 item 4 — links on pictures and rows of pictures.
///
/// Expected paragraph structure from GitHub's renderer (`gh api markdown
/// -f mode=markdown`, 2026-11-11, synthetic input). A paragraph made ONLY of
/// images (plain and/or linked) is one `<p>` of inline `<img>`; a newline
/// between them stays a newline (a space when drawn), two trailing spaces or
/// a `\` give `<br>`; a blank line starts a new `<p>`.
final class ImageRowTests: XCTestCase {

    private func parse(_ markdown: String) -> [MarkdownBlock] {
        MarkdownBlockParser(theme: MarkdownTheme.cached(for: .light)).parse(markdown)
    }

    /// A one-word picture of the parse: `img:<alt>[→link]`, `row:<alt><sep><alt>…`
    /// (sep: `_` space, `|` hard break, `+` touching), `t:<text>`, `h`, `list`, `rule`.
    private func shape(_ markdown: String) -> [String] {
        parse(markdown).map { block in
            switch block.content {
            case .image(_, let alt, _, let link):
                return "img:" + alt + (link.map { "→" + $0.absoluteString } ?? "")
            case .imageRow(let images):
                return "row:" + images.map { image -> String in
                    let separator: String
                    switch image.separator {
                    case .none: separator = image == images.first ? "" : "+"
                    case .space: separator = "_"
                    case .lineBreak: separator = "|"
                    }
                    return separator + image.alt + (image.link.map { "→" + $0.absoluteString } ?? "")
                }.joined()
            case .text(let attributed):
                return "t:" + String(attributed.characters)
            case .heading: return "h"
            default: return "other"
            }
        }
    }

    // MARK: - Paragraph structure (GitHub's, case by case)

    /// `![a](a.png)⏎![b](b.png)` → `<p><img a>⏎<img b></p>` (one paragraph).
    func testConsecutiveImageLinesAreOneRow() {
        XCTAssertEqual(shape("![a](a.png)\n![b](b.png)"), ["row:a_b"])
        // Indentation does not matter (`<p><img a>⏎<img b></p>`).
        XCTAssertEqual(shape("  ![a](a.png)\n   ![b](b.png)"), ["row:a_b"])
    }

    /// `![a](a.png)␣␣⏎![b](b.png)` and `![a](a.png)\⏎![b](b.png)` →
    /// `<p><img a><br>⏎<img b></p>`: one paragraph, a hard break.
    func testHardBreaksBreakTheRow() {
        XCTAssertEqual(shape("![a](a.png)  \n![b](b.png)"), ["row:a|b"])
        XCTAssertEqual(shape("![a](a.png)\\\n![b](b.png)"), ["row:a|b"])
        XCTAssertEqual(shape("![a](a.png) ![b](b.png)  \n![c](c.png)\n![d](d.png)"), ["row:a_b|c_d"])
        // Trailing spaces on the LAST line are no break (GitHub drops them).
        XCTAssertEqual(shape("![a](a.png)\n![b](b.png)   "), ["row:a_b"])
    }

    /// `![a](a.png)\` alone: a literal backslash after the picture — text,
    /// not a picture paragraph (`<p><img>\</p>`). Not a row either way.
    func testBackslashOnTheLastLineIsText() {
        XCTAssertFalse(shape("![a](a.png)\n![b](b.png)\\").contains { $0.hasPrefix("row:") })
    }

    /// A blank line: two paragraphs, two image blocks (unchanged).
    func testBlankLineSeparatesPictures() {
        XCTAssertEqual(shape("![a](a.png)\n\n![b](b.png)"), ["img:a", "img:b"])
    }

    /// `![a](a.png) ![b](b.png)` → `<p><img a> <img b></p>`; a tab is a
    /// space too; `![a](a.png)![b](b.png)` → `<p><img a><img b></p>` (no gap).
    func testImagesOnOneLine() {
        XCTAssertEqual(shape("![a](a.png) ![b](b.png)"), ["row:a_b"])
        XCTAssertEqual(shape("![a](a.png)\t![b](b.png)"), ["row:a_b"])
        XCTAssertEqual(shape("![a](a.png)![b](b.png)"), ["row:a+b"])
    }

    /// An inline `<br>` between pictures is the row's line break, as a hard
    /// break is (1.17): GitHub draws `[![CI](…)](u)<br>[![Docs](…)](v)`
    /// as two linked pictures one under the other. Every spelling, spaces
    /// around it; a tag ending a line and the next line's picture are ONE
    /// break; two tags one break (as between `<img>` tags); a tag that is
    /// text keeps the paragraph text; one at the paragraph's end draws nothing.
    func testABreakTagBetweenPicturesBreaksTheRow() {
        XCTAssertEqual(shape("[![CI](ci.svg)](https://ci.example)<br>[![Docs](d.svg)](https://docs.example)"),
                       ["row:CI→https://ci.example|Docs→https://docs.example"])
        for tag in ["<br>", "<br/>", "<br />", "<BR>", " <br> ", "<br class=\"x\">", "<br><br>"] {
            XCTAssertEqual(shape("![a](a.png)\(tag)![b](b.png)"), ["row:a|b"], tag)
        }
        XCTAssertEqual(shape("![a](a.png)<br>\n![b](b.png)"), ["row:a|b"])
        // A closing `</br>` is a break as well, between `<img>` tags too.
        XCTAssertEqual(shape("![a](a.png)</br>![b](b.png)"), ["row:a|b"])
        XCTAssertEqual(shape("<img src=\"a.png\" alt=\"a\"></br><img src=\"b.png\" alt=\"b\">"), ["row:a|b"])
        XCTAssertEqual(shape("![a](a.png)<br>\n<img src=\"b.png\" alt=\"b\">"), ["row:a|b"])
        XCTAssertEqual(shape("![a](a.png) ![b](b.png)<br>\n![c](c.png) ![d](d.png)"), ["row:a_b|c_d"])
        XCTAssertEqual(shape("![a](a.png)\n![b](b.png)<br>"), ["row:a_b"])
        XCTAssertEqual(shape("![a](a.png)<br>"), ["img:a"])
        for text in ["![a](a.png)<br/ >![b](b.png)", "![a](a.png)<br>more", "![a](a.png)\\<br>![b](b.png)"] {
            XCTAssertFalse(shape(text).contains { $0.hasPrefix("row:") || $0.hasPrefix("img:") }, text)
        }
    }

    /// ONE rule for a `<br>` tag after a picture: between two pictures
    /// of a line or ending an image line — after an `<img>` tag or a
    /// Markdown picture alike — it is the row's line break (before: a space
    /// after an `<img>` line). A tag after the last picture draws nothing.
    /// A line of `<br>` alone keeps its v1.15 shape (`testHTMLImageLinesJoinTheRow`).
    func testEveryBreakTagBetweenPicturesIsOneRule() {
        let img = { (name: String) in "<img src=\"\(name).png\" alt=\"\(name)\">" }
        let cases: [(String, [String])] = [
            ("![a](a.png)<br>![b](b.png)", ["row:a|b"]),
            ("![a](a.png)<br>\n![b](b.png)", ["row:a|b"]),
            ("\(img("a"))<br>\(img("b"))", ["row:a|b"]),
            ("\(img("a"))<br>\n![b](b.png)", ["row:a|b"]),
            ("\(img("a"))<br>\n\(img("b"))", ["row:a|b"]),
            ("\(img("a")) </br> \n\(img("b"))", ["row:a|b"]),
            ("![a](a.png) ![b](b.png)<br>\n![c](c.png)", ["row:a_b|c"]),
            // After the last picture: nothing.
            ("![a](a.png)<br>", ["img:a"]),
            ("\(img("a"))<br>", ["img:a"]),
            ("\(img("a"))\n\(img("b"))<br>", ["row:a_b"]),
        ]
        for (markdown, expected) in cases {
            XCTAssertEqual(shape(markdown), expected, markdown.replacingOccurrences(of: "\n", with: "⏎"))
        }
    }

    /// `[![a](a.png)](https://e.com) [![b](b.png)](https://f.com)` → one `<p>`
    /// of two `<a href><img></a>`; badges one per line likewise.
    func testLinkedImagesAreARowOfLinks() {
        XCTAssertEqual(shape("[![a](a.png)](https://e.com) [![b](b.png)](https://f.com)"),
                       ["row:a→https://e.com_b→https://f.com"])
        XCTAssertEqual(shape("[![a](a.png)](https://e.com)\n![b](b.png)\n[![c](c.png)](https://g.com)"),
                       ["row:a→https://e.com_b_c→https://g.com"], "plain and linked mixed")
    }

    /// `[![a][r]][s]⏎![b][r]` + definitions → `<p><a href=s><img a></a>⏎<img b></p>`.
    func testReferenceFormsInARow() {
        let md = "[![a][r]][s]\n![b][r]\n\n[r]: a.png\n[s]: https://s.example"
        XCTAssertEqual(shape(md), ["row:a→https://s.example_b"])
        guard case .imageRow(let images)? = parse(md).first?.content else { return XCTFail("row") }
        XCTAssertEqual(images.map(\.url), ["a.png", "a.png"])
    }

    /// A single picture keeps the image block; linked, it keeps its link
    /// (`<p><a href="https://example.com/x"><img></a></p>`), also with a
    /// title, a space inside the link text, an in-document anchor and a
    /// relative document (`<a href="#install">`, `<a href="other.md">`).
    func testSingleLinkedPictureIsAnImageBlockWithItsLink() {
        XCTAssertEqual(shape("[![one](a.png)](https://example.com/x)"), ["img:one→https://example.com/x"])
        XCTAssertEqual(shape("[![a](a.png)](https://e.com \"Title\")"), ["img:a→https://e.com"])
        XCTAssertEqual(shape("[![a](a.png) ](https://e.com)"), ["img:a→https://e.com"])
        XCTAssertEqual(shape("[![a](a.png)](#install)"), ["img:a→#install"])
        XCTAssertEqual(shape("[![a](a.png)](other.md)"), ["img:a→other.md"])
        // `[![a](a.png)][]` with no definition is no link on GitHub
        // (`<p>[<img>][]</p>`): text here, as before.
        XCTAssertEqual(parse("[![a](a.png)][]").count, 1)
        XCTAssertTrue(shape("[![a](a.png)][]")[0].hasPrefix("t:"))
    }

    /// The single-image paragraph is EXACTLY what it was: `.image`, id
    /// `image-N`, no width, no link, its line.
    func testSinglePlainPictureIsUnchanged() {
        let blocks = parse("Intro\n\n![Logo](img/logo.png)\n\nOutro")
        XCTAssertEqual(blocks.count, 3)
        guard case .image(let url, let alt, let width, let link) = blocks[1].content else { return XCTFail("image") }
        XCTAssertEqual(url, "img/logo.png")
        XCTAssertEqual(alt, "Logo")
        XCTAssertNil(width)
        XCTAssertNil(link)
        XCTAssertTrue(blocks[1].id.hasPrefix("image-"))
        XCTAssertEqual(blocks[1].sourceLine, 2)
    }

    /// Text in the paragraph: GitHub draws the pictures inline with the text
    /// (`<p>Text <img a> <img b></p>`, `<p>Some text⏎<img a></p>`). QuickMD
    /// keeps its pre-1.15 output there — out of scope for rows: a line that
    /// is only images still becomes picture blocks under the text, a line
    /// with text and images is placeholders.
    func testParagraphsWithTextKeepTheirOldShape() {
        XCTAssertEqual(shape("Text ![a](a.png) ![b](b.png)"), ["t:Text [Image: a] [Image: b]"])
        XCTAssertEqual(shape("Some text\n![a](a.png)"), ["t:Some text", "img:a"])
        XCTAssertEqual(shape("![a](a.png)\n![b](b.png)\nsome text"), ["img:a", "img:b", "t:some text"])
        XCTAssertEqual(shape("[![a](a.png)](https://e.com)\nsome text"),
                       ["t:[Image: a] some text"])
    }

    /// A block that may interrupt a paragraph ends the row
    /// (`<p><img a>⏎<img b></p><h1>H</h1>`, `<p><img a></p><ul>…`); a setext
    /// underline makes the paragraph a heading on GitHub — never a row here.
    func testBlockStartsEndTheRow() {
        XCTAssertEqual(shape("![a](a.png)\n![b](b.png)\n# H"), ["row:a_b", "h"])
        XCTAssertEqual(Array(shape("![a](a.png)\n![b](b.png)\n- item").prefix(1)), ["row:a_b"])
        for underline in ["===", "---"] {
            XCTAssertFalse(shape("![a](a.png)\n![b](b.png)\n\(underline)").contains { $0.hasPrefix("row:") },
                           underline)
        }
    }

    /// `<a href="https://example.com/"><img src="a.png" alt="x"></a>` →
    /// `<p><a href="https://example.com/"><img></a></p>`: the picture is the
    /// link. An `<a href>` on a line of its own carries its link to the
    /// picture lines up to its `</a>` (1.18, as GitHub renders it:
    /// `HTMLLayoutTests.testAnALineCarriesItsLinkToThePictureLinesUpToItsCloser`).
    func testHTMLLinkAroundAnImageOnOneLine() {
        XCTAssertEqual(shape("<a href=\"https://example.com/\"><img src=\"a.png\" alt=\"x\"></a>"),
                       ["img:x→https://example.com/"])
        XCTAssertEqual(shape("<p align=\"center\"><a href='https://e.com/?a=1&amp;b=2'><img src=\"a.png\" alt=\"x\"></a> <img src=\"b.png\" alt=\"y\"></p>"),
                       ["row:x→https://e.com/?a=1&b=2_y"], "only the picture inside the <a> is linked")
        XCTAssertEqual(shape("<a href=\"https://e.com\">\n<img src=\"a.png\" alt=\"x\">\n</a>"), ["img:x→https://e.com"])
        XCTAssertEqual(shape("<a name=\"top\"><img src=\"a.png\" alt=\"x\"></a>"), ["img:x"], "no href, no link")
    }

    /// `&amp;` in a linked picture's alt is decoded like a lone image's.
    func testAltIsDecoded() {
        XCTAssertEqual(shape("![a &amp; b](a.png) ![c](c.png)"), ["row:a & b_c"])
    }

    /// A long run of image lines that is NOT an image paragraph (text at its
    /// end) is scanned once, not once per line. Structural, not timed: ONE
    /// `imageParagraph` attempt from the first line reports the whole run
    /// as checked (`checkedUntil` = the text line), and the parser tries
    /// again only at or after that line (`imageParagraphSkip`) — so every
    /// line is scanned by at most one attempt. An attempt from inside the
    /// run reaches the same line: a skipped attempt would find nothing new.
    func testAFailedImageParagraphIsScannedOnce() {
        let parser = MarkdownBlockParser(theme: MarkdownTheme.cached(for: .light))
        let count = 2_000
        let lines = Array(repeating: "[![b](b.svg)](https://x.example)", count: count) + ["text"]
        guard case .notImages(let checkedUntil) = parser.imageParagraph(at: 0, in: lines, references: [:]) else {
            return XCTFail("text at the end: not an image paragraph")
        }
        XCTAssertEqual(checkedUntil, count, "one attempt covers the whole run")
        guard case .notImages(let fromInside) = parser.imageParagraph(at: count / 2, in: lines, references: [:]) else {
            return XCTFail("from inside")
        }
        XCTAssertEqual(fromInside, count)
        // The PARSE uses the marker: lines scanned grow linearly with the
        // run. PLAIN image lines: the fallback emits each as an image block
        // and leaves no paragraph open, so without `imageParagraphSkip` the
        // next line would start a new attempt (a run of N costs ~N²/2).
        func scans(_ n: Int) -> Int {
            let before = MarkdownBlockParser.imageParagraphLineScans.count
            _ = parser.parse((Array(repeating: "![b](b.svg)", count: n) + ["text"])
                .joined(separator: "\n"))
            return MarkdownBlockParser.imageParagraphLineScans.count - before
        }
        let small = scans(200)
        let large = scans(400)
        // The counter is per thread (another test's background parse cannot
        // add to it); this parse ran here, so it counted.
        XCTAssertGreaterThanOrEqual(small, 200, "the counter saw this thread's parse")
        // At most twice per pass (once per attempt): the definitions pre-pass
        // reads a paragraph of pictures as the block loop does, with its own
        // skip (constraint 21).
        XCTAssertLessThanOrEqual(small, 4 * 201, "each line scanned at most twice per pass (once per attempt)")
        XCTAssertLessThanOrEqual(large, 2 * small + 8, "200: \(small) scans, 400: \(large)")
        // And the parse is the pre-1.15 paragraph of linked placeholders.
        let blocks = parser.parse(lines.joined(separator: "\n"))
        XCTAssertTrue(blocks.allSatisfy { if case .text = $0.content { return true } else { return false } })
    }

    // MARK: - Line breaking and measurement

    private func sizes(_ widths: [CGFloat], height: CGFloat = 20) -> [CGSize] {
        widths.map { CGSize(width: $0, height: height) }
    }

    func testLinesWrapLikeWords() {
        typealias Row = BlockLayout.ImageRow
        let spaces: [RowImage.Separator] = [.none, .space, .space, .space]
        // 4 × 90 + 3 × 4 = 372: one line at 400, two at 300 (3 + 1).
        XCTAssertEqual(Row.lines(sizes: sizes([90, 90, 90, 90]), separators: spaces, width: 400, fontScale: 1)
                        .map(\.range), [0..<4])
        XCTAssertEqual(Row.lines(sizes: sizes([90, 90, 90, 90]), separators: spaces, width: 300, fontScale: 1)
                        .map(\.range), [0..<3, 3..<4])
        // Touching pictures need no gap: 4 × 100 fits 400 exactly.
        XCTAssertEqual(Row.lines(sizes: sizes([100, 100, 100, 100]), separators: [.none, .none, .none, .none],
                                 width: 400, fontScale: 1).map(\.range), [0..<4])
        XCTAssertEqual(Row.lines(sizes: sizes([100, 100, 100, 100]), separators: spaces,
                                 width: 400, fontScale: 1).map(\.range), [0..<3, 3..<4])
        // A hard break always starts a line.
        XCTAssertEqual(Row.lines(sizes: sizes([10, 10, 10]), separators: [.none, .lineBreak, .space],
                                 width: 1000, fontScale: 1).map(\.range), [0..<1, 1..<3])
        // Line height = tallest picture; lines + spacing × zoom.
        let mixed = Row.lines(sizes: [CGSize(width: 50, height: 20), CGSize(width: 50, height: 60),
                                      CGSize(width: 500, height: 30)],
                              separators: spaces, width: 400, fontScale: 1.5)
        XCTAssertEqual(mixed.map(\.height), [60, 30])
        XCTAssertEqual(Row.height(of: mixed, fontScale: 1.5), 60 + 30 + 4 * 1.5)
    }

    /// The measurer's row = the layout the view draws: `ImageFlowLayout`
    /// hosted with pictures of the known sizes, at several widths and zooms,
    /// plus the row padding. And unknown sizes start at the loading square.
    func testMeasuredRowMatchesTheHostedFlowLayout() {
        let theme = MarkdownTheme.cached(for: .light)
        let images = (0..<7).map { index in
            RowImage(url: "b\(index).svg", alt: "b\(index)", link: nil,
                     separator: index == 0 ? .none : (index == 4 ? .lineBreak : .space))
        }
        var known: [NSString: CGSize] = [:]
        for (index, image) in images.enumerated() {
            known[image.url as NSString] = CGSize(width: 60 + CGFloat(index * 17), height: index == 2 ? 28 : 20)
        }
        for (width, scale) in [(800, 1.0), (240, 1.0), (180, 1.5), (97, 2.0)] as [(CGFloat, CGFloat)] {
            let blocks = [MarkdownBlock.imageRow(index: 0, images: images, sourceLine: 0)]
            let measured = BlockHeightMeasurer.measure(blocks: blocks, theme: theme, fontScale: scale,
                                                       contentWidth: width, imageSizes: known, math: nil)
            XCTAssertEqual(measured.table.kinds, [.reported])
            let hosted = NSHostingView(rootView:
                ImageFlowLayout(separators: images.map(\.separator), fontScale: scale) {
                    ForEach(images.indices, id: \.self) { index in
                        let size = BlockLayout.ImageRow.itemSize(imageSize: known[images[index].url as NSString],
                                                                 alt: images[index].alt,
                                                                 fontScale: scale, contentWidth: width)
                        Color.red.frame(width: size.width, height: size.height)
                    }
                }
                .padding(.vertical, BlockLayout.Document.imageOuterVerticalPadding)
                .frame(width: width)
                .fixedSize(horizontal: false, vertical: true))
            XCTAssertEqual(measured.table.heights[0], hosted.fittingSize.height, accuracy: 0.5,
                           "width \(width) × \(scale)")
        }

        // Unknown sizes: chips of the alts, badge height, one line at 800.
        let unknown = BlockHeightMeasurer.measure(
            blocks: [MarkdownBlock.imageRow(index: 0, images: Array(images.prefix(3)), sourceLine: 0)],
            theme: theme, fontScale: 1, contentWidth: 800, math: nil)
        XCTAssertEqual(unknown.table.heights[0],
                       BlockLayout.ImageRow.placeholderSide + 2 * BlockLayout.Document.imageOuterVerticalPadding)
    }

    /// A picture in a row follows the single image's size rule: natural
    /// size × zoom, never wider than the column cap.
    func testRowPicturesUseTheImageSizeRule() {
        let item = BlockLayout.ImageRow.itemSize(imageSize: CGSize(width: 2000, height: 1000), alt: "x",
                                                 fontScale: 1, contentWidth: 500)
        XCTAssertEqual(item, BlockLayout.ImageBlock.pictureSize(imageSize: CGSize(width: 2000, height: 1000),
                                                                htmlWidth: nil, fontScale: 1, contentWidth: 500))
        XCTAssertEqual(item.width, 500)
        XCTAssertEqual(BlockLayout.ImageRow.itemSize(imageSize: CGSize(width: 90, height: 20), alt: "x", fontScale: 2,
                                                     contentWidth: 800), CGSize(width: 180, height: 40))
        // An HTML `width` replaces the natural width, as for a lone `<img width>`.
        XCTAssertEqual(BlockLayout.ImageRow.itemSize(imageSize: CGSize(width: 90, height: 20), htmlWidth: .points(45),
                                                     alt: "x", fontScale: 1, contentWidth: 800),
                       CGSize(width: 45, height: 10))
    }

    /// A lone image's row height is unchanged by the row work: picture +
    /// caption, each padded (`ImageBlock.rowHeight`).
    func testSingleImageRowHeightIsUnchanged() {
        let theme = MarkdownTheme.cached(for: .light)
        for md in ["![alt](picture.png)", "[![alt](picture.png)](https://e.com)"] {
            let blocks = parse(md)
            let measured = BlockHeightMeasurer.measure(blocks: blocks, theme: theme, fontScale: 1, contentWidth: 600,
                                                       imageSizes: ["picture.png": CGSize(width: 300, height: 150)],
                                                       math: nil)
            XCTAssertEqual(measured.table.heights[0],
                           BlockLayout.ImageBlock.rowHeight(picture: 150, alt: "alt", fontScale: 1, contentWidth: 600),
                           md)
        }
    }

    // MARK: - Search, copy, selection, tint, rhythm

    /// A row draws no captions, so search does not count its alts (the
    /// count is what the views SHOW); a lone image still counts its caption.
    func testSearchDoesNotCountRowAlts() {
        let row = parse("[![build passing](b.svg)](https://ci) ![license MIT](l.svg) ![build](x.svg)")
        XCTAssertEqual(DocumentSearch.computeMatches(in: row, term: "build").matchBlockIds.count, 0)
        let single = parse("[![build passing](b.svg)](https://ci)")
        XCTAssertEqual(DocumentSearch.computeMatches(in: single, term: "build").matchBlockIds.count, 1)
    }

    func testRowCopiesItsAltsAndIsSelectedWhole() {
        let blocks = parse("[![a](a.png)](https://e.com) ![](x.png) ![b](b.png)  \n![c](c.png)")
        guard let row = blocks.first, case .imageRow = row.content else { return XCTFail("row") }
        XCTAssertTrue(SelectionRows.isAtomic(row))
        let pieces = SelectionRows.pieces(of: DocumentSelection(anchor: SelectionPoint(row: 0, offset: 0),
                                                                focus: SelectionPoint(row: 0, offset: 1)),
                                          blocks: blocks, text: { _ in nil }, table: { _ in nil })
        XCTAssertEqual(DocumentCopyBuilder.build(pieces).plain, "a b\nc")
        XCTAssertNil(SourceTint.kind(of: row), "no tint, as an image line")
    }

    func testRowSitsInTheRhythmAsAnImage() {
        let theme = MarkdownTheme.cached(for: .light)
        let blocks = parse("Text\n\n![a](a.png)\n\nText\n\n![a](a.png) ![b](b.png)\n\nText")
        let measured = BlockHeightMeasurer.measure(blocks: blocks, theme: theme, fontScale: 1, contentWidth: 600,
                                                   math: nil)
        XCTAssertEqual(measured.rhythm[1].edges, measured.rhythm[3].edges)
        XCTAssertEqual(measured.table.spacingAbove[1], measured.table.spacingAbove[3])
        XCTAssertEqual(measured.table.spacingAbove[2], measured.table.spacingAbove[4])
    }

    // MARK: - HTML image lines in a picture paragraph (review nit 8)

    /// GitHub (`mode=markdown`, 2026-11-11):
    /// - `<a href="https://e.com"><img src="a.png" alt="a"></a> <a href="https://f.com"><img …></a>`
    ///   → `<p><a href><img></a> <a href><img></a></p>`
    /// - the same two on consecutive lines → one `<p>`, a newline between
    /// - `![a](a.png)⏎<img src="b.png" alt="b">` → one `<p>` of both
    /// - `<img src="a.png"> <img src="b.png">` → one `<p>`
    /// - inside `<p align="center">` … `</p>` lines: the pictures inline in that `<p>`
    func testHTMLImageLinesJoinTheRow() {
        XCTAssertEqual(shape("<a href=\"https://e.com\"><img src=\"a.png\" alt=\"a\"></a> <a href=\"https://f.com\"><img src=\"b.png\" alt=\"b\"></a>"),
                       ["row:a→https://e.com_b→https://f.com"])
        XCTAssertEqual(shape("<a href=\"https://e.com\"><img src=\"a.png\" alt=\"a\"></a>\n<a href=\"https://f.com\"><img src=\"b.png\" alt=\"b\"></a>"),
                       ["row:a→https://e.com_b→https://f.com"])
        XCTAssertEqual(shape("![a](a.png)\n<img src=\"b.png\" alt=\"b\">"), ["row:a_b"])
        XCTAssertEqual(shape("<img src=\"a.png\" alt=\"a\"> <img src=\"b.png\" alt=\"b\">"), ["row:a_b"])
        XCTAssertEqual(shape("<p align=\"center\">\n<img src=\"a.png\" alt=\"a\"> <img src=\"b.png\" alt=\"b\">\n</p>"),
                       ["row:a_b"])
        // Widths ride along; a lone `<img width>` is still the image block.
        guard case .imageRow(let images)? = parse("![b](b.png)\n<img src=\"a.png\" width=\"50\">").first?.content
        else { return XCTFail("row") }
        XCTAssertEqual(images.map(\.width), [nil, .points(50)])
        guard case .image(_, _, let width, _)? = parse("<p align=\"center\">\n<img src=\"logo.png\" width=\"200\" alt=\"Logo\">\n</p>").first?.content
        else { return XCTFail("image") }
        XCTAssertEqual(width, .points(200))
        // A wrapper-only line in the paragraph: not a row (pre-1.15 shape).
        XCTAssertFalse(shape("![a](a.png)\n<br>\n![b](b.png)").contains { $0.hasPrefix("row:") })
    }

    // MARK: - Chips and wrapping width

    /// A chip is framed with `chipSize`: SwiftUI's own text must fit in it
    /// untruncated (short alts), and a long alt is capped.
    func testChipFitsItsLabel() {
        typealias Row = BlockLayout.ImageRow
        for scale in [1.0, 1.5, 2.0] as [CGFloat] {
            for alt in ["CI", "build passing", "Downloads per month", "", "Ünïcödé ✓ 漢字"] {
                let size = Row.chipSize(alt: alt, fontScale: scale, contentWidth: 800)
                XCTAssertEqual(size.height, Row.placeholderSide * scale)
                let text = NSHostingView(rootView: Text(Row.chipLabel(alt: alt))
                    .font(.system(size: Row.chipFontSize * scale)).lineLimit(1).fixedSize()).fittingSize.width
                let slot = (2 * Row.chipHorizontalPadding + Row.chipGlyphSide + Row.chipGlyphSpacing) * scale
                XCTAssertLessThanOrEqual(text, size.width - slot + 0.5, "\(alt) × \(scale)")
            }
        }
        XCTAssertEqual(Row.chipLabel(alt: ""), "Image")
        XCTAssertEqual(Row.chipLabel(alt: " two\nlines "), "two lines")
        XCTAssertEqual(Row.chipSize(alt: String(repeating: "long ", count: 100), fontScale: 1, contentWidth: 800).width,
                       Row.chipMaxWidth)
        XCTAssertEqual(Row.chipSize(alt: String(repeating: "long ", count: 100), fontScale: 1, contentWidth: 100).width,
                       100)
    }

    /// The row wraps at `wrapWidth` (the measured content width), whatever
    /// width the cell proposes during a live resize.
    func testRowWrapsAtTheMeasuredWidthNotTheProposal() {
        let separators: [RowImage.Separator] = [.none, .space, .space]
        func height(proposed: CGFloat, wrap: CGFloat?) -> CGFloat {
            NSHostingView(rootView:
                ImageFlowLayout(separators: separators, fontScale: 1, wrapWidth: wrap) {
                    ForEach(0..<3, id: \.self) { _ in Color.red.frame(width: 100, height: 20) }
                }
                .frame(width: proposed)
                .fixedSize(horizontal: false, vertical: true)).fittingSize.height
        }
        XCTAssertEqual(height(proposed: 400, wrap: nil), 20, "one line at the proposal")
        XCTAssertEqual(height(proposed: 400, wrap: 250), 20 + 4 + 20, "two lines at the measured width")
        XCTAssertEqual(height(proposed: 200, wrap: 400), 20, "a narrower live cell does not rewrap")
    }

    // MARK: - Review 2

    /// GitHub (`mode=markdown`, 2026-11-11): touching tags have no gap
    /// (`<a><img></a><a><img></a>` → `…</a><a…`), `&nbsp;` is a space,
    /// `<img><br><img>` is a `<br>` between them.
    func testHTMLSeparatorsFollowTheSource() {
        XCTAssertEqual(shape("<a href=\"https://e.com\"><img src=\"a.png\" alt=\"a\"></a><a href=\"https://f.com\"><img src=\"b.png\" alt=\"b\"></a>"),
                       ["row:a→https://e.com+b→https://f.com"])
        XCTAssertEqual(shape("<img src=\"a.png\" alt=\"a\"><img src=\"b.png\" alt=\"b\">"), ["row:a+b"])
        XCTAssertEqual(shape("<img src=\"a.png\" alt=\"a\">&nbsp;<img src=\"b.png\" alt=\"b\">"), ["row:a_b"])
        XCTAssertEqual(shape("<img src=\"a.png\" alt=\"a\"><br><img src=\"b.png\" alt=\"b\">"), ["row:a|b"])
        XCTAssertEqual(shape("<img src=\"a.png\" alt=\"a\"> <br> <img src=\"b.png\" alt=\"b\">"), ["row:a|b"])
    }

    /// `<img src="a.png">⏎![b](b.png)`: GitHub reads an HTML block and shows
    /// `![b](b.png)` literally. QuickMD keeps its pre-1.15 two picture
    /// blocks there (no row) — and still makes rows of HTML-only lines.
    func testHTMLBlockFollowedByAMarkdownImageIsNotARow() {
        XCTAssertEqual(shape("<img src=\"a.png\" alt=\"a\">\n![b](b.png)"), ["img:a", "img:b"])
        XCTAssertEqual(shape("<p align=\"center\"><img src=\"a.png\" alt=\"a\"></p>\n![b](b.png)"), ["img:a", "img:b"])
        XCTAssertEqual(shape("<img src=\"a.png\" alt=\"a\">\n<img src=\"b.png\" alt=\"b\">"), ["row:a_b"])
        XCTAssertEqual(shape("![b](b.png)\n<img src=\"a.png\" alt=\"a\">"), ["row:b_a"], "Markdown first: a paragraph")
    }

    /// Print honours `<img width>` in a row (`PrintImageLayout`, used by
    /// `PrintableImageView` for a lone image and each row picture): two
    /// 2000 px pictures at `width="80"` are 80 pt each, side by side on
    /// the 500 pt page column; without the width each fills the column.
    func testPrintRowPicturesHonourTheirWidth() throws {
        guard case .imageRow(let images)? = parse("<img src=\"big.png\" width=\"80\"> <img src=\"big2.png\" width=\"80\">").first?.content
        else { return XCTFail("row") }
        let widths = images.map { PrintImageLayout.displayWidth(imageWidth: 2000, requested: $0.width) }
        XCTAssertEqual(widths, [80, 80])
        let sizes = widths.map { CGSize(width: $0, height: $0 / 2) }
        XCTAssertEqual(BlockLayout.ImageRow.lines(sizes: sizes, separators: images.map(\.separator),
                                                  width: PrintImageLayout.maxWidth, fontScale: 1).map(\.range), [0..<2])
        XCTAssertEqual(PrintImageLayout.displayWidth(imageWidth: 2000, requested: nil), 500)
        XCTAssertEqual(PrintImageLayout.displayWidth(imageWidth: 90, requested: nil), 90)
        XCTAssertEqual(PrintImageLayout.displayWidth(imageWidth: 90, requested: .fraction(0.5)), 250)
    }
}

// MARK: - Aligned rows (#68 T5 / T6)

extension ImageRowTests {

    /// Where each picture of a hosted row lands (its frame in the row).
    private final class Placed {
        var frames: [Int: CGRect] = [:]
        func record(_ index: Int, _ frame: CGRect) { frames[index] = frame }
    }

    /// `ImageFlowLayout` `width` wide with pictures of `sizes`, lined up as
    /// `alignment`: its height and each picture's frame.
    @MainActor
    private func laidOutRow(_ sizes: [CGSize], separators: [RowImage.Separator], scale: CGFloat, width: CGFloat,
                            wrap: CGFloat?, alignment: MarkdownBlock.Alignment) -> (height: CGFloat, frames: [CGRect]) {
        let placed = Placed()
        let host = NSHostingView(rootView:
            ImageFlowLayout(separators: separators, fontScale: scale, wrapWidth: wrap, alignment: alignment) {
                ForEach(sizes.indices, id: \.self) { index in
                    Color.red.frame(width: sizes[index].width, height: sizes[index].height)
                        .overlay(GeometryReader { proxy in
                            let _ = placed.record(index, proxy.frame(in: .named("row")))
                            Color.clear
                        })
                }
            }
            .coordinateSpace(name: "row")
            .padding(.vertical, BlockLayout.Document.imageOuterVerticalPadding)
            .frame(width: width)
            .fixedSize(horizontal: false, vertical: true))
        let height = host.fittingSize.height
        host.frame = NSRect(x: 0, y: 0, width: width, height: height)
        host.layoutSubtreeIfNeeded()
        return (height, sizes.indices.compactMap { placed.frames[$0] })
    }

    /// A row in a centred or right-aligned container places each of its
    /// lines — a wrapped second line too — centred or at the column's right
    /// edge, and breaks, sizes and stacks them exactly as a natural row: the
    /// same lines, the same picture sizes, the same height, the measurer's,
    /// at five widths and three zooms. Natural: every line at the leading
    /// edge, as always. A line wider than the row (a live resize) starts at
    /// the leading edge.
    @MainActor
    func testAnAlignedRowPlacesEachLineAtItsSideAndKeepsItsHeight() throws {
        typealias Row = BlockLayout.ImageRow
        let theme = MarkdownTheme.cached(for: .light)
        let images = (0..<5).map { index in
            RowImage(url: "b\(index).svg", alt: "b\(index)", link: nil, separator: index == 0 ? .none : .space)
        }
        var known: [NSString: CGSize] = [:]
        for (index, image) in images.enumerated() {
            known[image.url as NSString] = CGSize(width: 70 + CGFloat(index * 13), height: index == 1 ? 28 : 20)
        }
        var wrapped = 0
        for scale in [CGFloat(1), 1.5, 2] {
            for width in [CGFloat(97), 180, 320, 520, 800] {
                let sizes = images.map { image in
                    Row.itemSize(imageSize: known[image.url as NSString], alt: image.alt, fontScale: scale,
                                 contentWidth: width)
                }
                let lines = Row.lines(sizes: sizes, separators: images.map(\.separator), width: width, fontScale: scale)
                if lines.count > 1 { wrapped += 1 }
                let measured = BlockHeightMeasurer.measure(
                    blocks: [MarkdownBlock.imageRow(index: 0, images: images, sourceLine: 0)], theme: theme,
                    fontScale: scale, contentWidth: width, imageSizes: known, math: nil)
                let natural = laidOutRow(sizes, separators: images.map(\.separator), scale: scale, width: width,
                                         wrap: width, alignment: .natural)
                XCTAssertEqual(natural.frames.count, images.count)
                for alignment in [MarkdownBlock.Alignment.natural, .center, .right] {
                    let label = "\(alignment) ×\(scale) @\(Int(width))"
                    let row = laidOutRow(sizes, separators: images.map(\.separator), scale: scale, width: width,
                                         wrap: width, alignment: alignment)
                    XCTAssertEqual(row.height, natural.height, label)
                    XCTAssertEqual(row.height, measured.table.heights[0], accuracy: 0.5, label)
                    for line in lines {
                        let frames = line.range.map { row.frames[$0] }
                        let naturalFrames = line.range.map { natural.frames[$0] }
                        // The same pictures, sizes and line: only moved along it.
                        let shift = frames[0].minX - naturalFrames[0].minX
                        for (frame, naturalFrame) in zip(frames, naturalFrames) {
                            XCTAssertEqual(frame.size, naturalFrame.size, label)
                            XCTAssertEqual(frame.minY, naturalFrame.minY, accuracy: 0.01, label)
                            XCTAssertEqual(frame.minX - naturalFrame.minX, shift, accuracy: 0.01, label)
                        }
                        let first = frames[0].minX, last = frames[frames.count - 1].maxX
                        switch alignment {
                        case .natural:
                            XCTAssertEqual(first, 0, accuracy: 0.01, label)
                        case .center:
                            if last - first <= width {
                                XCTAssertEqual((first + last) / 2, width / 2, accuracy: 0.5, label)
                            } else {
                                XCTAssertEqual(first, 0, accuracy: 0.01, "\(label): wider than the row")
                            }
                        case .right:
                            if last - first <= width {
                                XCTAssertEqual(last, width, accuracy: 0.5, label)
                            } else {
                                XCTAssertEqual(first, 0, accuracy: 0.01, "\(label): wider than the row")
                            }
                        }
                    }
                }
            }
        }
        XCTAssertGreaterThan(wrapped, 6, "most widths wrap the row")
        XCTAssertEqual(Row.lineOffset(lineWidth: 300, in: 200, alignment: .center), 0, "wider than the row")
        XCTAssertEqual(Row.lineOffset(lineWidth: 100, in: 300, alignment: .center), 100)
        XCTAssertEqual(Row.lineOffset(lineWidth: 100, in: 300, alignment: .right), 200)
        XCTAssertEqual(Row.lineOffset(lineWidth: 100, in: 300, alignment: .natural), 0)
    }
}

// MARK: - Captions under their pictures (1.18, O28)

/// A README lays its screenshots out as a table: a row of pictures, then a
/// row of their captions. Each caption is drawn under its own picture —
/// the row of pictures carries them (`RowImage.caption`), and the caption
/// row's paragraphs are gone. Pins compare what the reader sees: the
/// pictures, the caption under each, where it is lined up. Every one has a
/// control: the shape the fold refuses, drawn as before.
final class PictureCaptionTests: XCTestCase {

    private let theme = MarkdownTheme.cached(for: .light)

    private func parse(_ markdown: String) -> [MarkdownBlock] {
        MarkdownBlockParser(theme: theme).parse(markdown)
    }

    /// Each block by role: "row a.png[A] b.png[-]" (a caption's characters
    /// in brackets with " @C" / " @R" where it is lined up, "-" none),
    /// "text \"…\"", "img a.png", any other kind by name.
    private func roles(_ markdown: String) -> [String] {
        parse(markdown).map { block in
            switch block.content {
            case .imageRow(let images):
                return "row " + images.map { image in
                    guard let caption = image.caption else { return image.url + "[-]" }
                    return image.url + "[" + String(caption.text.characters) + Self.side(caption) + "]"
                }.joined(separator: " ")
            case .text(let text): return "text \"\(String(text.characters))\""
            case .image(let url, _, _, _): return "img \(url)"
            default: return String(String(describing: block.content).prefix { $0 != "(" })
            }
        }
    }

    /// Where the caption is lined up, read from its paragraph style (what
    /// the text view draws), checked against its `alignment`.
    private static func side(_ caption: RowImage.Caption) -> String {
        guard let string = try? NSAttributedString(caption.text, including: \.appKit), string.length > 0 else {
            return " @?"
        }
        let drawn = (string.attribute(.paragraphStyle, at: 0, effectiveRange: nil) as? NSParagraphStyle)?.alignment
        switch (caption.alignment, drawn) {
        case (.center, .center?): return " @C"
        case (.right, .right?): return " @R"
        case (.natural, .natural?), (.natural, .left?), (.natural, nil): return " @L"
        default: return " @mismatch \(caption.alignment) \(String(describing: drawn?.rawValue))"
        }
    }

    private static func cell(_ url: String, _ attributes: String = "") -> String {
        "<td\(attributes)><img src=\"\(url)\" width=\"400\" alt=\"alt of \(url)\"></td>"
    }

    // MARK: Parser

    /// The README's own "Screenshots" table: two rows of two pictures, each
    /// row's captions under its own pictures, centred as their cells say,
    /// nothing left of the caption rows. The alts stay the alts.
    func testTheReadmeScreenshotsCarryTheirCaptions() {
        let readme = """
            ## Screenshots

            <div align="center">
            <table>
            <tr>
            <td><img src="s1.png" width="400" alt="Light Mode (GitHub theme)"></td>
            <td><img src="s2.png" width="400" alt="Dark Mode (Dracula theme)"></td>
            </tr>
            <tr>
            <td align="center"><em>Light Mode (GitHub theme)</em></td>
            <td align="center"><em>Dark Mode (Dracula theme)</em></td>
            </tr>
            <tr>
            <td><img src="s3.png" width="400" alt="GitHub-flavored alerts"></td>
            <td><img src="s4.png" width="400" alt="Mermaid diagrams"></td>
            </tr>
            <tr>
            <td align="center"><em>GitHub-flavored alerts</em></td>
            <td align="center"><em>Mermaid diagrams, rendered natively</em></td>
            </tr>
            </table>
            </div>

            After.
            """
        XCTAssertEqual(roles(readme), [
            "heading",
            "row s1.png[Light Mode (GitHub theme) @C] s2.png[Dark Mode (Dracula theme) @C]",
            "row s3.png[GitHub-flavored alerts @C] s4.png[Mermaid diagrams, rendered natively @C]",
            "text \"After.\"",
        ])
        guard case .imageRow(let images)? = parse(readme).dropFirst().first?.content else { return XCTFail("no row") }
        XCTAssertEqual(images.map(\.alt), ["Light Mode (GitHub theme)", "Dark Mode (Dracula theme)"])
        XCTAssertEqual(images.map(\.width), [.points(400), .points(400)])
        // The emphasis is kept: the caption is the paragraph the cell drew.
        let italic = images[0].caption?.text.runs.contains { run in
            (run.appKit.font).map { NSFontManager.shared.traits(of: $0).contains(.italicFontMask) } ?? false
        }
        XCTAssertEqual(italic, true)
    }

    /// Every way a caption row is written folds: a cell per line, the whole
    /// row on one line, a cell's text on a line of its own between its
    /// tags, blank lines between, `</td>` or `</tr>` left out (the next
    /// `<tr>` or `</table>` ends the row), Markdown pictures in the cells.
    /// An empty cell is a picture without caption.
    func testEveryShapeOfACaptionRowFolds() {
        let a = Self.cell("a.png"), b = Self.cell("b.png")
        let both = "row a.png[A @C] b.png[B @C]"
        let shapes = [
            "<table>\n<tr>\n\(a)\n\(b)\n</tr>\n<tr>\n<td>A</td>\n<td>B</td>\n</tr>\n</table>",
            "<table>\n<tr>\n\(a)\n\(b)\n</tr>\n<tr><td>A</td><td>B</td></tr>\n</table>",
            "<table>\n<tr>\n\(a)\n\(b)\n</tr>\n<tr>\n<td>\nA\n</td>\n<td>\nB\n</td>\n</tr>\n</table>",
            "<table>\n<tr>\n\(a)\n\(b)\n</tr>\n\n<tr>\n\n<td>A</td>\n\n<td>B</td>\n\n</tr>\n</table>",
            "<table>\n<tr>\n\(a)\n\(b)\n<tr>\n<td>A\n<td>B\n</table>",
            "<table>\n<tr>\n\(a)\n\(b)\n</tr>\n<tr>\n<td>A</td>\n<td>B</td>\n</table>",
            "<table>\n<tr>\n<td>\n\n![a](a.png)\n\n</td>\n<td>\n\n![b](b.png)\n\n</td>\n</tr>\n<tr>\n<td>A</td>\n"
                + "<td>B</td>\n</tr>\n</table>",
        ]
        for markdown in shapes {
            XCTAssertEqual(roles(markdown), [both], markdown)
        }
        XCTAssertEqual(roles("<table>\n<tr>\n\(a)\n\(b)\n</tr>\n<tr>\n<td></td>\n<td>B</td>\n</tr>\n</table>"),
                       ["row a.png[-] b.png[B @C]"])
        XCTAssertEqual(roles("<table>\n<tr>\n\(a)\n\(b)\n</tr>\n<tr>\n<td>A</td>\n<td><b></b></td>\n</tr>\n</table>"),
                       ["row a.png[A @C] b.png[-]"])
    }

    /// A caption is lined up as its cell says — its row's, its table's or
    /// a `<div>`'s `align` where the cell says nothing — and centred where
    /// nothing does. Inline Markdown and links are the caption's.
    func testACaptionIsLinedUpAsItsCellSaysAndCentredOtherwise() {
        let a = Self.cell("a.png"), b = Self.cell("b.png")
        func table(_ captions: String, attributes: String = "") -> String {
            "<table\(attributes)>\n<tr>\n\(a)\n\(b)\n</tr>\n<tr>\n\(captions)\n</tr>\n</table>"
        }
        XCTAssertEqual(roles(table("<td align=\"right\">A</td>\n<td>B</td>")), ["row a.png[A @R] b.png[B @C]"])
        // `left` is said too: on the cell, on the caption row.
        XCTAssertEqual(roles(table("<td align=\"left\">A</td>\n<td>B</td>")), ["row a.png[A @L] b.png[B @C]"])
        XCTAssertEqual(roles(table("<td>A</td>\n<td align=\"center\">B</td>").replacingOccurrences(
            of: "</tr>\n<tr>", with: "</tr>\n<tr align=\"left\">")), ["row a.png[A @L] b.png[B @C]"])
        XCTAssertEqual(roles(table("<td>A</td>\n<td>B</td>", attributes: " align=\"right\"")),
                       ["row a.png[A @R] b.png[B @R]"])
        XCTAssertEqual(roles("<div align=\"right\">\n" + table("<td>A</td>\n<td align=\"center\">B</td>") + "\n</div>"),
                       ["row a.png[A @R] b.png[B @C]"])
        let linked = parse(table("<td>**Bold** and [a link](https://x.example)</td>\n<td>`code`</td>"))
        guard case .imageRow(let images)? = linked.first?.content, let caption = images[0].caption else {
            return XCTFail("no caption")
        }
        XCTAssertEqual(String(caption.text.characters), "Bold and a link")
        XCTAssertEqual(caption.text.runs.compactMap(\.link).map(\.absoluteString), ["https://x.example"])
        XCTAssertEqual(images[1].caption.map { String($0.text.characters) }, "code")
    }

    /// What is no caption row stays as it was drawn: another count of cells
    /// than of pictures, a picture in the text row, a text cell of the
    /// picture row itself (no row boundary between), a `<div>` or a nested
    /// table in it, a row that never ends, a formula in a caption, a row in
    /// a list item, pictures in no cell, a Markdown table of pictures. The
    /// control: the same row with a well-formed caption row folds.
    func testWhatIsNoCaptionRowStaysAsDrawn() {
        let a = Self.cell("a.png"), b = Self.cell("b.png")
        let rowOf = "<table>\n<tr>\n\(a)\n\(b)\n</tr>\n<tr>\n"
        let refused: [(String, [String])] = [
            (rowOf + "<td>A</td>\n<td>B</td>\n<td>C</td>\n</tr>\n</table>",
             ["row a.png[-] b.png[-]", "text \"A\"", "text \"B\"", "text \"C\""]),
            (rowOf + "<td>A</td>\n</tr>\n</table>", ["row a.png[-] b.png[-]", "text \"A\""]),
            (rowOf + "<td>A</td>\n<td><img src=\"c.png\"></td>\n</tr>\n</table>",
             ["row a.png[-] b.png[-]", "text \"A\"", "img c.png"]),
            ("<table>\n<tr>\n\(a)\n\(b)\n<td>A</td>\n<td>B</td>\n</tr>\n</table>",
             ["row a.png[-] b.png[-]", "text \"A\"", "text \"B\""]),
            (rowOf + "<td>A</td>\n<div>\n<td>B</td>\n</div>\n</tr>\n</table>",
             ["row a.png[-] b.png[-]", "text \"A\"", "text \"B\""]),
            (rowOf + "<td>A</td>\n<td>B</td>", ["row a.png[-] b.png[-]", "text \"A\"", "text \"B\""]),
            (rowOf + "<td>$x^2$</td>\n<td>B</td>\n</tr>\n</table>",
             ["row a.png[-] b.png[-]", "text \"x^2\"", "text \"B\""]),
            ("<img src=\"a.png\"> <img src=\"b.png\">\n<table>\n<tr>\n<td>A</td>\n<td>B</td>\n</tr>\n</table>",
             ["row a.png[-] b.png[-]", "text \"A\"", "text \"B\""]),
        ]
        for (markdown, expected) in refused {
            let got = roles(markdown)
            XCTAssertEqual(got.count, expected.count, markdown)
            // The formula's characters are the engine's business: compare
            // kinds and the row, and every plain text exactly.
            for (role, want) in zip(got, expected) where !want.contains("^") {
                XCTAssertEqual(role, want, markdown)
            }
        }
        // A list item's row: drawn at the item's text, as before.
        let item = parse("- item\n\n  <table>\n  <tr>\n  \(a)\n  \(b)\n  </tr>\n  <tr>\n  <td>A</td>\n  <td>B</td>\n"
                         + "  </tr>\n  </table>")
        XCTAssertFalse(item.contains { block in
            if case .imageRow(let images) = block.content { return images.contains { $0.caption != nil } }
            return false
        })
        // A Markdown table of pictures is a table.
        XCTAssertEqual(roles("| ![a](a.png) | ![b](b.png) |\n|---|---|\n| A | B |"), ["table"])
        // The control.
        XCTAssertEqual(roles(rowOf + "<td>A</td>\n<td>B</td>\n</tr>\n</table>"), ["row a.png[A @C] b.png[B @C]"])
    }

    /// rev-h11: a text row is the captions of the pictures ABOVE it only
    /// when it is every cell of the row under them: labels written above
    /// their pictures, row after row, stay the next pictures' labels; a
    /// row led by a text cell pairs nothing; a list in a cell is no
    /// caption. A title row over pictures with captions under them, and
    /// captions under each of two picture rows, still fold.
    func testLabelsAboveAndShiftedCellsAreNoCaptions() {
        let a = Self.cell("a.png"), b = Self.cell("b.png"), c = Self.cell("c.png"), d = Self.cell("d.png")
        let pictures = { (x: String, y: String) in "<tr>\n\(x)\n\(y)\n</tr>\n" }
        let refused: [(String, [String])] = [
            ("<table>\n<tr><th>Before</th><th>After</th></tr>\n" + pictures(a, b)
             + "<tr><th>Zoomed</th><th>Zoomed too</th></tr>\n" + pictures(c, d) + "</table>",
             ["text \"Before\"", "text \"After\"", "row a.png[-] b.png[-]", "text \"Zoomed\"",
              "text \"Zoomed too\"", "row c.png[-] d.png[-]"]),
            ("<table>\n<tr>\n<td>macOS</td>\n<td>Windows</td>\n</tr>\n" + pictures(a, b)
             + "<tr>\n<td>Dark</td>\n<td>Dark too</td>\n</tr>\n" + pictures(c, d) + "</table>",
             ["text \"macOS\"", "text \"Windows\"", "row a.png[-] b.png[-]", "text \"Dark\"",
              "text \"Dark too\"", "row c.png[-] d.png[-]"]),
            ("<table>\n<tr>\n<td>Label</td>\n\(a)\n\(b)\n</tr>\n<tr>\n<td>A</td>\n<td>B</td>\n</tr>\n</table>",
             ["text \"Label\"", "row a.png[-] b.png[-]", "text \"A\"", "text \"B\""]),
            ("<table>\n" + pictures(a, b) + "<tr>\n<td>\n\n- one\n- two\n\n</td>\n<td>B</td>\n</tr>\n</table>",
             ["row a.png[-] b.png[-]", "list", "text \"B\""]),
        ]
        for (markdown, expected) in refused {
            let got = roles(markdown)
            XCTAssertEqual(got.count, expected.count, markdown)
            for (role, want) in zip(got, expected) where want != "list" {
                XCTAssertEqual(role, want, markdown)
            }
            XCTAssertFalse(parse(markdown).contains { block in
                if case .imageRow(let images) = block.content { return images.contains { $0.caption != nil } }
                return false
            }, markdown)
        }
        // Controls: a title row over pictures with captions under them;
        // captions under each of two picture rows.
        XCTAssertEqual(roles("<table>\n<tr><th>Light</th><th>Dark</th></tr>\n" + pictures(a, b)
                             + "<tr>\n<td>One</td>\n<td>Two</td>\n</tr>\n</table>"),
                       ["text \"Light\"", "text \"Dark\"", "row a.png[One @C] b.png[Two @C]"])
        XCTAssertEqual(roles("<table>\n" + pictures(a, b) + "<tr>\n<td>A</td>\n<td>B</td>\n</tr>\n" + pictures(c, d)
                             + "<tr>\n<td>C</td>\n<td>D</td>\n</tr>\n</table>"),
                       ["row a.png[A @C] b.png[B @C]", "row c.png[C @C] d.png[D @C]"])
    }

    /// rev-h11: the one-cell form is tried once per row, at its first
    /// cell: a long row of picture cells that does not end under them is
    /// read once, not again from each of its cells.
    func testALongRowThatIsNoCaptionedRowIsReadOnce() {
        let cells = (0..<60).map { "<td><img src=\"p\($0).png\"><br>c\($0)</td>" }.joined(separator: "\n")
        let row = "<tr>\n" + cells + "\n<td>text</td>\n</tr>"
        let markdown = "<table>\n" + Array(repeating: row, count: 20).joined(separator: "\n") + "\n</table>"
        let before = MarkdownBlockParser.captionLineReads.count
        let blocks = parse(markdown)
        XCTAssertLessThanOrEqual(MarkdownBlockParser.captionLineReads.count - before,
                                 2 * markdown.split(separator: "\n").count)
        XCTAssertFalse(blocks.contains { block in
            if case .imageRow(let images) = block.content { return images.contains { $0.caption != nil } }
            return false
        })
    }

    // MARK: A picture over its caption in every cell

    /// The README's other way to write it: every cell a picture, a `<br>`
    /// and its caption, a cell per line — the row is one row of pictures,
    /// each with its caption under it, lined up as its cell says; a linked
    /// picture keeps its link, a cell of the picture alone has no caption,
    /// two such rows of one table are two captioned rows.
    func testAPictureOverItsCaptionInEveryCellFolds() {
        func cell(_ url: String, _ caption: String, attributes: String = " align=\"center\"") -> String {
            "<td\(attributes)><img src=\"\(url)\" width=\"400\" alt=\"\(url)\"><br>\(caption)</td>"
        }
        let readme = "<div align=\"center\">\n\n<table>\n  <tr>\n    " + cell("light.png", "<em>Light Mode</em>")
            + "\n    " + cell("dark.png", "<em>Dark Mode</em>") + "\n  </tr>\n  <tr>\n    "
            + cell("pick.png", "<em>Theme Picker</em>") + "\n    " + cell("toc.png", "<em>Contents</em>")
            + "\n  </tr>\n</table>\n\n</div>\n\nAfter."
        XCTAssertEqual(roles(readme), ["row light.png[Light Mode @C] dark.png[Dark Mode @C]",
                                       "row pick.png[Theme Picker @C] toc.png[Contents @C]", "text \"After.\""])
        let blocks = parse(readme)
        XCTAssertEqual(blocks.first?.drawnAlignment, .center, "the row as its cell says")
        XCTAssertEqual(blocks.map(\.sourceLine), [4, 8, 15], "each row on its first cell's line")
        // Linked, alone, said left, `<br/>`, `<th>`, no `align`.
        let linked = "<table>\n<tr>\n<td><a href=\"https://x.example\"><img src=\"a.png\"></a><br/>**A**</td>\n"
            + "<td align=\"left\"><img src=\"b.png\"></td>\n<th align=\"left\"><img src=\"c.png\"><br>C</th>\n"
            + "</tr>\n</table>"
        XCTAssertEqual(roles(linked), ["row a.png[A @C] b.png[-] c.png[C @L]"])
        guard case .imageRow(let images)? = parse(linked).first?.content else { return XCTFail("no row") }
        XCTAssertEqual(images.map { $0.link?.absoluteString }, ["https://x.example", nil, nil])
        XCTAssertEqual(images.map(\.separator), [.none, .space, .space])
    }

    /// What is no row of pictures over captions stays as it was drawn:
    /// a link opened before the picture that nothing closes (the
    /// all-contributors cell, whose caption closes it, is one: `HTMLTableTests
    /// .testTheAllContributorsTableIsARowOfAvatarsWithTheirNamesUnder`), a
    /// caption holding a picture, text before
    /// the picture, a picture beside its text with no `<br>`, a blank line
    /// between two cells, a single cell, a row that goes on with other
    /// lines, a Markdown picture (no picture on an HTML line), a row in a
    /// list item. Each draws no caption; the control folds.
    func testWhatIsNoRowOfPicturesOverCaptionsStaysAsDrawn() {
        func table(_ cells: String, after: String = "</tr>\n</table>") -> String {
            "<table>\n<tr>\n" + cells + "\n" + after
        }
        let good = "<td><img src=\"a.png\"><br>A</td>\n<td><img src=\"b.png\"><br>B</td>"
        let refused = [
            table("<td><a href=\"https://x\"><img src=\"a.png\"/><br /><sub><b>A</b></sub></td>\n"
                  + "<td><a href=\"https://y\"><img src=\"b.png\"/><br /><sub><b>B</b></sub></td>"),
            table("<td><img src=\"a.png\"><br>A <img src=\"c.png\"></td>\n<td><img src=\"b.png\"><br>B</td>"),
            table("<td>A <img src=\"a.png\"><br>A</td>\n<td><img src=\"b.png\"><br>B</td>"),
            table("<td><img src=\"a.png\"> A</td>\n<td><img src=\"b.png\"> B</td>"),
            table("<td><img src=\"a.png\"><br>A</td>\n\n<td><img src=\"b.png\"><br>B</td>"),
            table("<td><img src=\"a.png\"><br>A</td>"),
            table(good, after: "<td>more</td>\n</tr>\n</table>"),
            table("<td>![a](a.png)<br>A</td>\n<td>![b](b.png)<br>B</td>"),
            "- item\n\n  <table>\n  <tr>\n  " + good.replacingOccurrences(of: "\n", with: "\n  ") + "\n  </tr>\n  </table>",
        ]
        for markdown in refused {
            let blocks = parse(markdown)
            XCTAssertFalse(blocks.contains { block in
                if case .imageRow(let images) = block.content { return images.contains { $0.caption != nil } }
                return false
            }, markdown)
        }
        // The control.
        XCTAssertEqual(roles(table(good)), ["row a.png[A @C] b.png[B @C]"])
    }

    // MARK: Cost

    /// Captioned pictures, either way of writing them, cost time linear in
    /// their count — parsed, 625 then 5 000 pictures (`CostScaling`;
    /// 10 000 in the release probe), and measured, 312 then 2 496 (the
    /// same blocks either way) — and the lines read ahead for the captions
    /// are at most twice the document's lines; a table of text reads none.
    func testCaptionedPicturesParseAndMeasureInLinearTime() {
        func captionRows(_ pictures: Int) -> String {
            let row = "<tr>\n<td><img src=\"a.png\" width=\"300\"></td>\n<td><img src=\"b.png\" width=\"300\"></td>\n"
                + "</tr>\n<tr>\n<td align=\"center\"><em>Light</em></td>\n<td align=\"center\">Dark</td>\n</tr>"
            return "<div align=\"center\">\n<table>\n" + Array(repeating: row, count: pictures / 2).joined(separator: "\n")
                + "\n</table>\n</div>"
        }
        func oneCell(_ pictures: Int) -> String {
            let row = "<tr>\n<td align=\"center\"><img src=\"a.png\" width=\"300\"><br><em>Light</em></td>\n"
                + "<td align=\"center\"><img src=\"b.png\" width=\"300\"><br>Dark</td>\n</tr>"
            return "<table>\n" + Array(repeating: row, count: pictures / 2).joined(separator: "\n") + "\n</table>"
        }
        // A table of text reads no line ahead (`mayHoldPicturesOverCaptions`).
        let grid = "<table>\n" + Array(repeating: "<tr>\n<td>Name</td>\n<td>Value <em>x</em></td>\n</tr>", count: 200)
            .joined(separator: "\n") + "\n</table>"
        let gridBefore = MarkdownBlockParser.captionLineReads.count
        _ = parse(grid)
        XCTAssertEqual(MarkdownBlockParser.captionLineReads.count - gridBefore, 0, "a table of text")
        for (name, make) in [("caption rows", captionRows), ("one cell", oneCell)] as [(String, (Int) -> String)] {
            let sample = parse(make(20))
            XCTAssertEqual(sample.count, 10, name)
            XCTAssertTrue(sample.allSatisfy { block in
                guard case .imageRow(let images) = block.content else { return false }
                return images.map { $0.caption.map { String($0.text.characters) } } == ["Light", "Dark"]
            }, name)
            let markdown = make(400)
            let before = MarkdownBlockParser.captionLineReads.count
            _ = parse(markdown)
            XCTAssertLessThanOrEqual(MarkdownBlockParser.captionLineReads.count - before,
                                     2 * markdown.split(separator: "\n").count, name)
            let parsing = CostScaling.compare(small: 625, limit: 24) { n in
                let markdown = make(n)
                return { _ = self.parse(markdown) }
            }
            XCTAssertLessThanOrEqual(parsing.ratio, 24, "\(name): \(parsing.description)")
            guard name == "caption rows" else { continue }
            let measuring = CostScaling.compare(small: 312, limit: 24) { n in
                let blocks = self.parse(make(n))
                var known: [NSString: CGSize] = [:]
                known["a.png"] = CGSize(width: 800, height: 500)
                known["b.png"] = CGSize(width: 800, height: 500)
                return {
                    _ = BlockHeightMeasurer.measure(blocks: blocks, theme: self.theme, fontScale: 1, contentWidth: 700,
                                                    imageSizes: known, math: nil)
                }
            }
            XCTAssertLessThanOrEqual(measuring.ratio, 24, "\(name) measured: \(measuring.description)")
        }
    }

    // MARK: Layout

    /// A README table of `count` pictures of `size` with `captions` (nil:
    /// an empty cell), aligned as `align` says, parsed with `theme`.
    private func captionedRow(_ captions: [String?], size: Int = 400, align: String = " align=\"center\"",
                              theme: MarkdownTheme) -> MarkdownBlock? {
        let pictures = captions.indices.map { "<td><img src=\"p\($0).png\" width=\"\(size)\" alt=\"alt \($0)\"></td>" }
        let cells = captions.map { "<td\(align)>" + ($0 ?? "") + "</td>" }
        let markdown = "<table>\n<tr>\n" + pictures.joined(separator: "\n") + "\n</tr>\n<tr>\n"
            + cells.joined(separator: "\n") + "\n</tr>\n</table>"
        return MarkdownBlockParser(theme: theme).parse(markdown).first
    }

    private final class Frames {
        var pictures: [Int: CGRect] = [:]
        var captions: [Int: CGRect] = [:]
    }

    /// The window's row layout hosted `width` wide: pictures as frames of
    /// their row sizes, captions as views that take what they are offered,
    /// with the strings the window's caption views show — its height (with
    /// the row's padding) and every frame.
    @MainActor
    private func hostedRow(_ images: [RowImage], known: [NSString: CGSize], theme: MarkdownTheme, scale: CGFloat,
                           width: CGFloat, alignment: MarkdownBlock.Alignment)
        -> (height: CGFloat, frames: Frames, strings: [NSAttributedString?]) {
        let strings = BlockLayout.ImageRow.captionStrings(images, theme: theme, fontScale: scale)
        let frames = Frames()
        let host = NSHostingView(rootView:
            ImageFlowLayout(separators: images.map(\.separator), fontScale: scale, wrapWidth: width,
                            alignment: alignment, captions: .measured(strings)) {
                ForEach(images.indices, id: \.self) { index in
                    let size = BlockLayout.ImageRow.itemSize(imageSize: known[images[index].url as NSString],
                                                             htmlWidth: images[index].width, alt: images[index].alt,
                                                             fontScale: scale, contentWidth: width)
                    Color.red.frame(width: size.width, height: size.height)
                        .overlay(GeometryReader { proxy in
                            let _ = frames.pictures[index] = proxy.frame(in: .named("row"))
                            Color.clear
                        })
                    Color.clear
                        .overlay(GeometryReader { proxy in
                            let _ = frames.captions[index] = proxy.frame(in: .named("row"))
                            Color.clear
                        })
                }
            }
            .coordinateSpace(name: "row")
            .padding(.vertical, BlockLayout.Document.imageOuterVerticalPadding)
            .frame(width: width)
            .fixedSize(horizontal: false, vertical: true))
        let height = host.fittingSize.height
        host.frame = NSRect(x: 0, y: 0, width: width, height: height)
        host.layoutSubtreeIfNeeded()
        return (height, frames, strings)
    }

    /// The measurer's height of a captioned row is the height the window's
    /// layout draws it at, and every caption stands under its own picture,
    /// as wide as its column, its whole text inside the row: README-sized
    /// pictures and badge-sized ones, short, long and missing captions, a
    /// right-to-left one, at widths that keep the row on one line and that
    /// wrap it, at zoom 0.8, 1 and 2.5, in both spacings, at every
    /// alignment of the row.
    @MainActor
    func testACaptionedRowIsMeasuredAsItIsDrawn() {
        let long = "A caption long enough to wrap under its picture, at every width the row is drawn at here"
        let rows: [(captions: [String?], size: Int)] = [
            (["<em>Light Mode (GitHub theme)</em>", "<em>Dark Mode (Dracula theme)</em>"], 400),
            (["Short", long, nil, "Theme Picker"], 188),
            (["שלום עולם, כיתוב", "**Bold** [link](https://x.example)"], 20),
        ]
        var wrappedRows = 0, wrappedCaptions = 0
        for spacing in [BodySpacing.compact, .comfortable] {
            let theme = MarkdownTheme.cached(for: .light).withSpacing(spacing)
            for row in rows {
                guard let block = captionedRow(row.captions, size: row.size, theme: theme),
                      case .imageRow(let images) = block.content else { return XCTFail("no row \(row.captions)") }
                XCTAssertEqual(images.map { $0.caption != nil }, row.captions.map { $0 != nil })
                var known: [NSString: CGSize] = [:]
                for image in images { known[image.url as NSString] = CGSize(width: 800, height: 500) }
                for scale in [CGFloat(0.8), 1, 2.5] {
                    for width in [CGFloat(320), 700, 1100] {
                        let measured = BlockHeightMeasurer.measure(blocks: [block], theme: theme, fontScale: scale,
                                                                   contentWidth: width, imageSizes: known, math: nil)
                        for alignment in [MarkdownBlock.Alignment.natural, .center, .right] {
                            let label = "\(spacing) \(row.size) ×\(scale) @\(Int(width)) \(alignment)"
                            let hosted = hostedRow(images, known: known, theme: theme, scale: scale, width: width,
                                                   alignment: alignment)
                            XCTAssertEqual(hosted.height, measured.table.heights[0], accuracy: 0.5, label)
                            let pad = BlockLayout.Document.imageOuterVerticalPadding
                            var tops: Set<CGFloat> = []
                            for index in images.indices {
                                guard let picture = hosted.frames.pictures[index],
                                      let caption = hosted.frames.captions[index] else { return XCTFail(label) }
                                XCTAssertGreaterThanOrEqual(picture.minX, -0.5, label)
                                XCTAssertLessThanOrEqual(caption.maxX, width + 0.5, label)
                                XCTAssertLessThanOrEqual(caption.maxY, hosted.height - pad + 0.5, label)
                                guard let string = hosted.strings[index] else {
                                    XCTAssertEqual(caption.height, 0, label)
                                    continue
                                }
                                // Under its own picture, centred over its column.
                                XCTAssertEqual(caption.minY,
                                               picture.maxY + BlockLayout.ImageRow.captionSpacing * scale,
                                               accuracy: 0.5, label)
                                XCTAssertEqual(caption.midX, picture.midX, accuracy: 0.5, label)
                                XCTAssertGreaterThanOrEqual(caption.width, picture.width - 0.5, label)
                                // Its whole text at that width.
                                XCTAssertEqual(caption.height,
                                               BlockHeightMeasurer.exactHeight(text: string, width: caption.width),
                                               accuracy: 0.5, label)
                                if caption.height > 1.5 * BlockHeightMeasurer.exactHeight(text: string, width: 10_000) {
                                    wrappedCaptions += 1
                                }
                                tops.insert((picture.minY * 2).rounded() / 2)
                            }
                            if tops.count > 1 { wrappedRows += 1 }
                            // No two columns overlap.
                            let columns = images.indices.compactMap { index -> CGRect? in
                                guard let caption = hosted.frames.captions[index],
                                      let picture = hosted.frames.pictures[index] else { return nil }
                                return caption.width > 0 ? caption.union(picture) : picture
                            }
                            for (first, a) in columns.enumerated() {
                                for b in columns.dropFirst(first + 1) {
                                    XCTAssertFalse(a.insetBy(dx: 0.5, dy: 0.5).intersects(b), label)
                                }
                            }
                        }
                    }
                }
            }
        }
        XCTAssertGreaterThan(wrappedRows, 10, "rows that wrap onto a second line")
        XCTAssertGreaterThan(wrappedCaptions, 10, "captions that wrap")
    }

    /// A caption is wrapped to its picture's width; under a picture
    /// narrower than `captionMinimumWidth` its column widens to the
    /// caption's own width up to that, never wider than the page's column.
    func testACaptionWidensASmallPicturesColumnUpToTheMinimum() {
        typealias Row = BlockLayout.ImageRow
        XCTAssertEqual(Row.columnWidth(picture: 400, caption: nil, fontScale: 1, contentWidth: 800), 400)
        XCTAssertEqual(Row.columnWidth(picture: 400, caption: 900, fontScale: 1, contentWidth: 800), 400)
        XCTAssertEqual(Row.columnWidth(picture: 20, caption: 49.2, fontScale: 1, contentWidth: 800), 51)
        XCTAssertEqual(Row.columnWidth(picture: 20, caption: 300, fontScale: 1, contentWidth: 800),
                       Row.captionMinimumWidth)
        XCTAssertEqual(Row.columnWidth(picture: 20, caption: 300, fontScale: 2.5, contentWidth: 800),
                       Row.captionMinimumWidth * 2.5)
        XCTAssertEqual(Row.columnWidth(picture: 20, caption: 300, fontScale: 2.5, contentWidth: 200), 200)
        XCTAssertEqual(Row.columnWidth(picture: 150, caption: 300, fontScale: 1, contentWidth: 800), 150)
    }

    // MARK: What a reader does with text

    /// Find counts a row's captions — on the strings their text views show,
    /// with the highlights' matcher, in reading order — and never its alts;
    /// the row's focused match is the n-th highlight of exactly one
    /// caption. The control: the same row without its caption row counts
    /// nothing.
    func testFindCountsTheCaptionsAsTheyAreHighlighted() {
        guard let block = captionedRow(["Mode one", nil, "<em>mode</em> two, mode three"], theme: theme),
              case .imageRow(let images) = block.content else { return XCTFail("no row") }
        let results = DocumentSearch.computeMatches(in: [block], term: "mode", theme: theme)
        XCTAssertEqual(results.matchBlockIds, Array(repeating: block.id, count: 3))
        let strings = BlockLayout.ImageRow.captionStrings(images, theme: theme, fontScale: 1)
        XCTAssertEqual(strings.map { $0.map { searchMatchRanges(in: $0, term: "mode").count } ?? 0 }, [1, 0, 2])
        let focus = (0..<4).map { ImageRowView<EmptyView>.focusedOccurrences(in: strings, term: "mode", focused: $0) }
        XCTAssertEqual(focus, [[0, nil, nil], [nil, nil, 0], [nil, nil, 1], [nil, nil, nil]])
        XCTAssertEqual(DocumentSearch.computeMatches(in: [block], term: "alt", theme: theme).matchBlockIds, [])
        // The control.
        let bare = MarkdownBlock.imageRow(index: 0, images: images.map {
            RowImage(url: $0.url, alt: $0.alt, link: $0.link, separator: $0.separator, width: $0.width)
        }, sourceLine: 0)
        XCTAssertEqual(DocumentSearch.computeMatches(in: [bare], term: "mode", theme: theme).matchBlockIds, [])
    }

    /// A selected row copies, in reading order, each picture's alt and its
    /// caption under it, a blank line between two pictures; the row is
    /// still selected whole. The control: a row without captions copies
    /// its alts on one line, as before.
    func testCopyReadsEachPicturesAltThenItsCaption() {
        guard let block = captionedRow(["<em>First</em> caption", nil, "Third"], theme: theme) else {
            return XCTFail("no row")
        }
        XCTAssertTrue(SelectionRows.isAtomic(block))
        let whole = DocumentSelection(anchor: SelectionPoint(row: 0, offset: 0), focus: SelectionPoint(row: 0, offset: 1))
        let pieces = SelectionRows.pieces(of: whole, blocks: [block], text: { _ in nil }, table: { _ in nil })
        XCTAssertEqual(DocumentCopyBuilder.build(pieces).plain, "alt 0\nFirst caption\n\nalt 1\n\nalt 2\nThird")
        // The control.
        guard case .imageRow(let images) = block.content else { return XCTFail("no row") }
        let bare = MarkdownBlock.imageRow(index: 0, images: images.map {
            RowImage(url: $0.url, alt: $0.alt, link: $0.link, separator: $0.separator, width: $0.width)
        }, sourceLine: 0)
        let barePieces = SelectionRows.pieces(of: whole, blocks: [bare], text: { _ in nil }, table: { _ in nil })
        XCTAssertEqual(DocumentCopyBuilder.build(barePieces).plain, "alt 0 alt 1 alt 2")
    }

    /// An alt that repeats its caption's first line — its drawn
    /// characters, bold, links and tags off, white space trimmed — is left
    /// out of the copy, so the name under an avatar is copied once, in the
    /// plain text and the RTF alike. The control: an alt that differs from
    /// the first line (a word more, another case, a later line) is copied
    /// before its caption as before.
    func testCopyLeavesOutAnAltThatRepeatsItsCaption() {
        func copied(_ cells: [(alt: String, caption: String)]) -> DocumentCopyOutput {
            let pictures = cells.indices.map { "<td><img src=\"p\($0).png\" width=\"200\" alt=\"\(cells[$0].alt)\"></td>" }
            let captions = cells.map { "<td>\($0.caption)</td>" }
            let markdown = "<table>\n<tr>\n" + pictures.joined(separator: "\n") + "\n</tr>\n<tr>\n"
                + captions.joined(separator: "\n") + "\n</tr>\n</table>"
            let blocks = MarkdownBlockParser(theme: theme).parse(markdown)
            let whole = DocumentSelection(anchor: SelectionPoint(row: 0, offset: 0),
                                          focus: SelectionPoint(row: 0, offset: 1))
            return DocumentCopyBuilder.build(SelectionRows.pieces(of: whole, blocks: blocks, text: { _ in nil },
                                                                  table: { _ in nil }))
        }
        let repeated = copied([
            ("Ana", "<sub><b>Ana</b></sub>"),
            ("  Bo Li ", "<a href=\"https://b.example\"><b> Bo Li </b></a><br>💻"),
            ("Cy", "**Cy**<br>docs"),
        ])
        // The RTF keeps a `<br>` as U+2028, inside its paragraph as drawn.
        func rtfText(_ output: DocumentCopyOutput) -> String {
            output.rtf.string.replacingOccurrences(of: "\u{2028}", with: "\n")
        }
        XCTAssertEqual(repeated.plain, "Ana\n\nBo Li\n💻\n\nCy\ndocs")
        XCTAssertEqual(rtfText(repeated), repeated.plain)
        let control = copied([
            ("Ana", "Ana (lead)"),
            ("bo", "Bo"),
            ("docs", "Cy<br>docs"),
        ])
        XCTAssertEqual(control.plain, "Ana\nAna (lead)\n\nbo\nBo\n\ndocs\nCy\ndocs")
        XCTAssertEqual(rtfText(control), control.plain)
    }

    /// A note cited in a caption is numbered and listed, and its way back
    /// leads to the row; a link in a caption is printed as a link (a
    /// `PrintedLinks` unit of the row, in reading order). The control: a
    /// row without captions has no unit.
    func testNotesAndLinksInCaptionsAreTheRowsOnScreenAndOnPaper() {
        let markdown = "<table>\n<tr>\n<td><img src=\"a.png\"></td>\n<td><img src=\"b.png\"></td>\n</tr>\n<tr>\n"
            + "<td>See [the site](https://x.example)</td>\n<td>Noted[^n]</td>\n</tr>\n</table>\n\n[^n]: The note."
        let blocks = MarkdownBlockParser(theme: theme).parse(markdown)
        guard let row = blocks.first, case .imageRow(let images) = row.content else { return XCTFail("no row") }
        XCTAssertEqual(images.map { $0.caption.map { String($0.text.characters) } }, ["See the site", "Noted\u{00B9}"])
        XCTAssertTrue(blocks.contains { $0.isFootnoteList }, "the note is listed")
        let renderer = MarkdownRenderer(theme: theme)
        XCTAssertEqual(FootnoteLinks.firstReferenceRow(to: 1, in: blocks, renderer: renderer), 0)
        let anchors = PrintedLinks.Anchors(blocks: blocks, renderer: renderer)
        XCTAssertTrue(PrintedLinks.mayHaveLinks(row))
        let units = PrintedLinks.units(of: row, renderer: renderer, anchors: anchors)
        XCTAssertEqual(units.map(\.links.count), [1, 1], "the caption's link and its note's, in reading order")
        // The control.
        let bare = MarkdownBlock.imageRow(index: 0, images: images.map {
            RowImage(url: $0.url, alt: $0.alt, link: $0.link, separator: $0.separator, width: $0.width)
        }, sourceLine: 0)
        XCTAssertFalse(PrintedLinks.mayHaveLinks(bare))
        XCTAssertTrue(PrintedLinks.units(of: bare, renderer: renderer, anchors: anchors).isEmpty)
    }
}

// MARK: - Find's jump into a caption

/// A table cell's coordinates, as the list's (`NSTableView` is flipped).
private final class FlippedRowView: NSView {
    override var isFlipped: Bool { true }
}

/// A caption's text view as the app's (`SelfSizingTextView`, not compiled
/// here): the term and focused occurrence it was last highlighted with.
private final class CaptionTextView: NSTextView, SearchFocusHolding {
    var lastSearchTerm = ""
    var lastFocusedOccurrence: Int?
}

/// A row whose captions take their focus at its next layout, as a hosting
/// view's do after its root view was replaced.
private final class PendingFocusRowView: NSView {
    override var isFlipped: Bool { true }
    var pending: (() -> Void)?
    override func layout() {
        super.layout()
        pending?()
        pending = nil
    }
}

extension PictureCaptionTests {

    /// ⌘G into a row of pictures with captions taller than the window: the
    /// focused match's place comes from the caption that holds it (the one
    /// its row gave the focused occurrence), at that match — the second
    /// "beta" of the second caption, on its third line, 600 pt down the
    /// row — never the row's middle or another caption's match. No caption
    /// holding it (none focused yet, a stale term): no place, and the jump
    /// keeps its fallback.
    @MainActor func testFindsFocusedMatchInACaptionIsAimedAtWhereItIsDrawn() throws {
        let row = FlippedRowView(frame: NSRect(x: 0, y: 0, width: 300, height: 900))
        func caption(_ text: String, y: CGFloat, focused: Int?) -> CaptionTextView {
            let holder = NSView(frame: NSRect(x: 0, y: y, width: 300, height: 120))
            let view = CaptionTextView(frame: NSRect(x: 0, y: 0, width: 300, height: 120))
            view.textContainerInset = .zero
            view.textStorage?.setAttributedString(NSAttributedString(
                string: text, attributes: [.font: NSFont.systemFont(ofSize: 13)]))
            view.lastSearchTerm = "beta"
            view.lastFocusedOccurrence = focused
            holder.addSubview(view)
            row.addSubview(holder)
            return view
        }
        let first = caption("alpha beta", y: 0, focused: nil)
        let second = caption("gamma\nbeta delta\nbeta", y: 600, focused: 1)
        let mid = try XCTUnwrap(RowCaptionMatch.midY(in: row, term: "beta", to: row))
        // Independently: the line fragment of the second caption's LAST "beta".
        let storage = try XCTUnwrap(second.textStorage), layout = try XCTUnwrap(second.layoutManager)
        let index = (storage.string as NSString).range(of: "beta", options: .backwards).location
        layout.ensureLayout(for: try XCTUnwrap(second.textContainer))
        let line = layout.lineFragmentRect(forGlyphAt: layout.glyphIndexForCharacter(at: index), effectiveRange: nil)
        let expected = second.convert(NSPoint(x: 0, y: line.midY + second.textContainerOrigin.y), to: row).y
        XCTAssertEqual(mid, expected, accuracy: line.height / 2)
        XCTAssertGreaterThan(mid, 600 + line.height * 2, "the third line of the caption 600 pt down")
        XCTAssertNotEqual(first.lastFocusedOccurrence, 0)
        // No caption holding the focused match: no place.
        second.lastFocusedOccurrence = nil
        XCTAssertNil(RowCaptionMatch.midY(in: row, term: "beta", to: row))
        second.lastFocusedOccurrence = 1
        XCTAssertNil(RowCaptionMatch.midY(in: row, term: "gamma", to: row), "a caption focused for another term")
        // The first caption focused instead: its own match, in its own place.
        second.lastFocusedOccurrence = nil
        first.lastFocusedOccurrence = 0
        let top = try XCTUnwrap(RowCaptionMatch.midY(in: row, term: "beta", to: row))
        XCTAssertLessThan(top, 120)
    }

    /// ⌘G from a caption's match to the next caption's in the same row: the
    /// row's root view was replaced in this turn and its captions take the
    /// new focus at its next layout; until then the first caption still
    /// holds the old one. The place is read after that layout (rev-join
    /// F4): the second caption's match, never the previous match's.
    @MainActor func testCaptionMatchIsReadAfterTheRowsPendingLayout() throws {
        let row = PendingFocusRowView(frame: NSRect(x: 0, y: 0, width: 300, height: 900))
        func caption(_ text: String, y: CGFloat, focused: Int?) -> CaptionTextView {
            let holder = NSView(frame: NSRect(x: 0, y: y, width: 300, height: 120))
            let view = CaptionTextView(frame: NSRect(x: 0, y: 0, width: 300, height: 120))
            view.textStorage?.setAttributedString(NSAttributedString(
                string: text, attributes: [.font: NSFont.systemFont(ofSize: 13)]))
            view.lastSearchTerm = "beta"
            view.lastFocusedOccurrence = focused
            holder.addSubview(view)
            row.addSubview(holder)
            return view
        }
        let first = caption("alpha beta", y: 0, focused: 0)
        let second = caption("beta", y: 600, focused: nil)
        row.layoutSubtreeIfNeeded()
        row.pending = {
            first.lastFocusedOccurrence = nil
            second.lastFocusedOccurrence = 0
        }
        row.needsLayout = true
        let mid = try XCTUnwrap(RowCaptionMatch.midY(in: row, term: "beta", to: row))
        XCTAssertGreaterThan(mid, 600, "the second caption's match, not the one focused before")
        XCTAssertNil(row.pending, "laid out")
    }
}

extension PictureCaptionTests {

    /// The gap under a picture and between wrapped lines of a captioned row
    /// is a whole point at every zoom, measured and placed alike: at 80 %
    /// 5 and 16 pt (6 × 0.8 = 4.8 drew each line 0.2 pt lower than it was
    /// measured, the host putting a caption at a whole point); at 100 %
    /// 6 and 20 as before.
    func testCaptionGapsAreWholePointsAtEveryZoom() {
        typealias Row = BlockLayout.ImageRow
        let columns = Array(repeating: Row.Column(width: 300, picture: CGSize(width: 48, height: 48), caption: 18.25),
                            count: 3)
        for (zoom, gap, lineGap) in [(CGFloat(0.8), CGFloat(5), CGFloat(16)), (1, 6, 20), (1.1, 7, 22), (2.5, 15, 50)] {
            let lines = Row.captionedLines(columns, separators: [.none, .space, .space], width: 300, fontScale: zoom)
            XCTAssertEqual(lines.count, 3, "zoom \(zoom)")
            XCTAssertEqual(lines.map { $0.height - $0.pictureBand - 18.25 }, [gap, gap, gap], "zoom \(zoom)")
            XCTAssertEqual(Row.captionedHeight(of: lines, fontScale: zoom), 3 * (48 + gap + 18.25) + 2 * lineGap,
                           "zoom \(zoom)")
        }
    }
}
