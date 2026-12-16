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
