import XCTest
import SwiftUI
import AppKit
import PDFKit

/// K1 (review of the wrapped-cells fix): no printed view clips a shape over
/// its text. Under a rounded `clipShape` ImageRenderer's PDF pass draws a
/// wrapped `Text` line by line, each line clipped to its own frame snapped to
/// whole points; at a fractional x the lines after the first came out in the
/// wrong colour — a quote under a list item all WHITE (a 1.17 regression of
/// blocks under list items), an alert's lines 2-5 in its accent, a long code
/// line's wrapped part in the label grey or the block's ground.
///
/// These export real Markdown exactly as Export as PDF does
/// (`PDFExportManager.prepare` + `generateMultiPagePDF`), raster each page at
/// 300 dpi and read every word's ink where PDFKit finds the word. Role-free
/// pins: the words of one block all carry the ink of its first word (the
/// fault never touches the first line), and every word stands out from its
/// ground. Words are tagged (`Q1w07`: block kind, list level, index) so each
/// block's words are found among the others.
@MainActor
final class PrintedTextTests: XCTestCase {

    // MARK: - Fixtures

    /// `count` tagged words: `\(tag)w01 \(tag)w02 …`.
    private func words(_ tag: String, _ count: Int) -> String {
        (1...count).map { "\(tag)w" + String(format: "%02d", $0) }.joined(separator: " ")
    }

    /// `block` (lines without indentation) owned by a list item `level` deep
    /// (0: at the margin), ended by a paragraph at the margin.
    private func underItems(_ block: String, level: Int) -> String {
        guard level > 0 else { return block + "\n\nSeparator.\n" }
        var lines: [String] = []
        for depth in 0..<level {
            lines.append(String(repeating: "  ", count: depth) + "- item \(depth + 1)")
        }
        let indent = String(repeating: "  ", count: level)
        lines.append("")
        lines += block.split(separator: "\n", omittingEmptySubsequences: false).map { $0.isEmpty ? "" : indent + $0 }
        return lines.joined(separator: "\n") + "\n\nSeparator.\n"
    }

    // MARK: - Reading the PDF

    private struct Word {
        let text: String
        let page: Int
        /// The pixel farthest from the word's ground (sRGB, 0-255).
        let ink: [Int]
        /// Its distance from the ground.
        let contrast: Double
    }

    /// `markdown` exported as Export as PDF does it, every word's ink.
    private func exportedWords(_ markdown: String, options: ExportOptions = .standard(),
                               file: StaticString = #filePath, line: UInt = #line) async throws -> [Word] {
        let document = await PDFExportManager.prepare(documentText: markdown, options: options)
        let data = try XCTUnwrap(PDFExportManager.generateMultiPagePDF(document), file: file, line: line)
        return try words(in: data, file: file, line: line)
    }

    /// `view` drawn by ImageRenderer into a PDF page as the page loop draws a
    /// block — the context translated to `origin` (the page's margin plus the
    /// block's place) — every word's ink.
    private func printedWords(_ view: some View, origin: CGPoint = .zero) throws -> [Word] {
        let data = NSMutableData()
        let consumer = try XCTUnwrap(CGDataConsumer(data: data))
        var context: CGContext?
        ImageRenderer(content: view).render { size, draw in
            var box = CGRect(x: 0, y: 0, width: size.width + 2 * origin.x, height: size.height + 2 * origin.y)
            guard let pdf = CGContext(consumer: consumer, mediaBox: &box, nil) else { return }
            pdf.beginPDFPage(nil)
            // The page loop clips every block to its own rect first.
            pdf.clip(to: CGRect(origin: origin, size: size))
            pdf.translateBy(x: origin.x, y: origin.y)
            draw(pdf)
            pdf.endPDFPage()
            pdf.closePDF()
            context = pdf
        }
        XCTAssertNotNil(context)
        return try words(in: data as Data)
    }

    private func words(in data: Data, file: StaticString = #filePath, line: UInt = #line) throws -> [Word] {
        let pdf = try XCTUnwrap(PDFDocument(data: data), file: file, line: line)
        var result: [Word] = []
        for index in 0..<pdf.pageCount {
            guard let page = pdf.page(at: index), let text = page.string else { continue }
            let raster = try Raster(page)
            let pattern = try NSRegularExpression(pattern: #"\S+"#)
            for match in pattern.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
                guard let selection = page.selection(for: match.range) else { continue }
                let bounds = selection.bounds(for: page)
                guard bounds.width > 0, bounds.height > 0 else { continue }
                let (ink, contrast) = raster.ink(in: bounds)
                result.append(Word(text: (text as NSString).substring(with: match.range), page: index,
                                   ink: ink, contrast: contrast))
            }
        }
        return result
    }

    /// A page at 300 dpi, on white, as a viewer draws it.
    private struct Raster {
        static let scale: CGFloat = 300 / 72
        let width: Int
        let height: Int
        let pageHeight: CGFloat
        let bytes: [UInt8]

        init(_ page: PDFPage) throws {
            let box = page.bounds(for: .mediaBox)
            pageHeight = box.height
            width = Int(box.width * Self.scale)
            height = Int(box.height * Self.scale)
            var data = [UInt8](repeating: 0, count: width * height * 4)
            let (w, h) = (width, height)
            let drawn = data.withUnsafeMutableBytes { raw -> Bool in
                guard let space = CGColorSpace(name: CGColorSpace.sRGB),
                      let context = CGContext(data: raw.baseAddress, width: w, height: h, bitsPerComponent: 8,
                                              bytesPerRow: w * 4, space: space,
                                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
                context.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1))
                context.fill(CGRect(x: 0, y: 0, width: w, height: h))
                context.scaleBy(x: Self.scale, y: Self.scale)
                context.translateBy(x: -box.minX, y: -box.minY)
                page.draw(with: .mediaBox, to: context)
                return true
            }
            XCTAssertTrue(drawn)
            bytes = data
        }

        private func pixel(_ column: Int, _ row: Int) -> [Int] {
            let column = min(max(column, 0), width - 1), row = min(max(row, 0), height - 1)
            let index = (row * width + column) * 4
            return [Int(bytes[index]), Int(bytes[index + 1]), Int(bytes[index + 2])]
        }

        /// The word's ground: the median of the pixels on a ring 1.5 pt around
        /// it; its ink: the pixel inside farthest from that ground.
        func ink(in rect: CGRect) -> (ink: [Int], contrast: Double) {
            func columns(_ r: CGRect) -> ClosedRange<Int> { Int(r.minX * Self.scale)...Int(r.maxX * Self.scale) }
            func rows(_ r: CGRect) -> ClosedRange<Int> {
                Int((pageHeight - r.maxY) * Self.scale)...Int((pageHeight - r.minY) * Self.scale)
            }
            let ring = rect.insetBy(dx: -1.5, dy: -1.5)
            var ground: [[Int]] = []
            for column in columns(ring) {
                ground.append(pixel(column, rows(ring).lowerBound))
                ground.append(pixel(column, rows(ring).upperBound))
            }
            for row in rows(ring) {
                ground.append(pixel(columns(ring).lowerBound, row))
                ground.append(pixel(columns(ring).upperBound, row))
            }
            let median = (0..<3).map { channel in ground.map { $0[channel] }.sorted()[ground.count / 2] }
            var best: [Int] = median
            var distance = 0.0
            for row in rows(rect) {
                for column in columns(rect) {
                    let value = pixel(column, row)
                    let d = sqrt(Double((0..<3).map { (value[$0] - median[$0]) * (value[$0] - median[$0]) }.reduce(0, +)))
                    if d > distance { distance = d; best = value }
                }
            }
            return (best, distance)
        }
    }

    /// Every word tagged `tag` is found `count` times, stands out from its
    /// ground and carries the ink of the first one (`reference`: another
    /// group's first ink instead — the same text at the margin).
    private func assertOneInk(_ all: [Word], tag: String, count: Int, reference: [Int]? = nil, indent: CGFloat? = nil,
                              file: StaticString = #filePath, line: UInt = #line) {
        let place = indent.map { " at indent \($0)" } ?? ""
        let group = all.filter { $0.text.hasPrefix(tag + "w") }
        XCTAssertEqual(group.count, count, "\(tag)\(place): every word printed", file: file, line: line)
        guard let first = group.first else { return }
        let expected = reference ?? first.ink
        var wrong: [String] = []
        for word in group {
            let off = zip(word.ink, expected).map { abs($0 - $1) }.max() ?? 0
            if word.contrast < 80 || off > 32 {
                wrong.append("\(word.text) p\(word.page + 1) ink \(word.ink) contrast \(Int(word.contrast))")
            }
        }
        XCTAssertTrue(wrong.isEmpty, "\(tag)\(place): \(wrong.count) of \(group.count) words not in \(expected): "
                      + wrong.prefix(6).joined(separator: "; "), file: file, line: line)
    }

    /// The list indents a block is drawn at below: 0 to 77.5 pt in steps of
    /// 2.5 — where a list item puts it, and every layout of its lines in
    /// between (the fault hits some of these for a quote, an alert and a
    /// code block; which ones depends on the lines, not on the level).
    private static let indents = (0..<32).map { CGFloat($0) * 2.5 }

    /// `markdown`'s first block drawn by its printable view at every list
    /// indent (inside the printed column, as an item indents it): every
    /// word tagged `tag` in the ink `reference`.
    private func assertEveryIndent(_ markdown: String, tag: String, count: Int, reference: [Int]? = nil,
                                   indents: [CGFloat] = PrintedTextTests.indents, options: ExportOptions = .standard(),
                                   file: StaticString = #filePath, line: UInt = #line) async throws {
        let document = await PDFExportManager.prepare(documentText: markdown, options: options)
        let block = try XCTUnwrap(document.blocks.first, file: file, line: line)
        for indent in indents {
            let view = MarkdownPrintableBlockView(block: block, options: options)
                .padding(.leading, indent)
                .frame(width: PDFExportManager.contentWidth)
                .fixedSize(horizontal: false, vertical: true)
            let all = try printedWords(view, origin: CGPoint(x: 40, y: 40))
            assertOneInk(all, tag: tag, count: count, reference: reference, indent: indent, file: file, line: line)
        }
    }

    // MARK: - The proven inputs

    /// (a) A quote under a list item (level 1 and 2) prints its text in the
    /// colour of the same quote at the margin — under an item it printed
    /// WHITE (a 1.17 regression of blocks under list items).
    func testAQuoteUnderAListItemPrintsInItsTextColour() async throws {
        let markdown = "> " + words("QM", 45) + "\n\nSeparator.\n\n"
            + "- a\n\n  > " + words("Q1", 45) + "\n\nSeparator.\n\n"
            + "- a\n  - b\n\n    > " + words("Q2", 45) + "\n\nSeparator.\n\n"
            + "- a\n\n  > > " + words("N1", 45) + "\n\nSeparator.\n\n"
            // As reported: the quote right under the item's line.
            + "- a\n  > " + words("R1", 45) + "\n\nSeparator.\n\n"
            + "- a\n  - b\n    > " + words("R2", 45) + "\n\nSeparator.\n\n"
            + "- a\n  > > " + words("S1", 45) + "\n"
        let all = try await exportedWords(markdown)
        assertOneInk(all, tag: "QM", count: 45)
        let margin = try XCTUnwrap(all.first { $0.text.hasPrefix("QMw") }).ink
        assertOneInk(all, tag: "Q1", count: 45, reference: margin)
        assertOneInk(all, tag: "Q2", count: 45, reference: margin)
        assertOneInk(all, tag: "R1", count: 45, reference: margin)
        assertOneInk(all, tag: "R2", count: 45, reference: margin)
        assertOneInk(all, tag: "N1", count: 45)
        assertOneInk(all, tag: "S1", count: 45)
        // The same quote at every list indent.
        try await assertEveryIndent("> " + words("QI", 45) + "\n", tag: "QI", count: 45, reference: margin)
    }

    /// (b) Every line of an alert (6 lines and more, at the margin and under
    /// a list item) in its text colour — lines 2-5 printed in the accent.
    func testEveryLineOfAnAlertIsInItsTextColour() async throws {
        let markdown = "> [!WARNING]\n> " + words("AM", 60) + "\n\nSeparator.\n\n"
            + "- a\n\n  > [!WARNING]\n  > " + words("A1", 60) + "\n\nSeparator.\n\n"
            // As reported: the alert right under the item's line.
            + "- a\n  > [!WARNING]\n  > " + words("B1", 60) + "\n\nSeparator.\n\n"
            + "- a\n  - b\n    > [!WARNING]\n    > " + words("B2", 60) + "\n"
        let all = try await exportedWords(markdown)
        assertOneInk(all, tag: "AM", count: 60)
        let margin = try XCTUnwrap(all.first { $0.text.hasPrefix("AMw") }).ink
        assertOneInk(all, tag: "A1", count: 60, reference: margin)
        assertOneInk(all, tag: "B1", count: 60, reference: margin)
        assertOneInk(all, tag: "B2", count: 60, reference: margin)
        // The same alert at every list indent.
        try await assertEveryIndent("> [!WARNING]\n> " + words("AI", 60) + "\n", tag: "AI", count: 60, reference: margin)
    }

    /// (c) A code line longer than the column: its wrapped part in the code
    /// colour — it printed in the label grey (one long line at the margin)
    /// or in the block's ground (a 60-word fence under `1. a` / `1. b`).
    /// Since T3e a fence with a language prints its tokens in their roles'
    /// colours: the javascript line's tagged words are all type tokens (one
    /// ink, no `;` glued to the last one), and the plain fences are held to
    /// a plain fence at the margin, not to the type colour.
    func testAWrappedCodeLineKeepsTheCodeColour() async throws {
        let markdown = "```javascript\nconst " + words("CM", 40).replacingOccurrences(of: " ", with: " + ")
            + "\n```\n\nSeparator.\n\n"
            + "```\n" + words("CP", 60) + "\n```\n\nSeparator.\n\n"
            + "1. a\n    1. b\n\n       ```\n       " + words("C2", 60) + "\n       ```\n"
        let all = try await exportedWords(markdown)
        assertOneInk(all, tag: "CM", count: 40)
        assertOneInk(all, tag: "CP", count: 60)
        let margin = try XCTUnwrap(all.first { $0.text.hasPrefix("CPw") }).ink
        assertOneInk(all, tag: "C2", count: 60, reference: margin)
        // The same block at every list indent.
        try await assertEveryIndent("```text\n" + words("CI", 60) + "\n```\n", tag: "CI", count: 60, reference: margin)
    }

    // MARK: - Every printable kind

    /// (d) Every printable block kind that draws text, with text that wraps
    /// over five lines and more, at the margin and under list items at
    /// levels 1-3 (each level a different x): no word lost or recoloured.
    /// A printed view that clips a shape over its text fails here at one of
    /// these x positions.
    func testNoPrintedViewLosesOrRecoloursAWrappedLine() async throws {
        let n = 30
        // (tag letter, block, levels it is checked at)
        let kinds: [(String, (String) -> String, [Int])] = [
            ("P", { "\($0)" }, [0, 1, 2, 3]),
            ("Q", { "> \($0)" }, [0, 1, 2, 3]),
            ("N", { "> > \($0)" }, [0, 1, 2, 3]),
            ("A", { "> [!NOTE]\n> \($0)" }, [0, 1, 2, 3]),
            ("C", { "```text\n\($0)\n```" }, [0, 1, 2, 3]),
            ("T", { "| Head | Body |\n|---|---|\n| x | \($0) |" }, [0, 1, 2, 3]),
            ("I", { "![\($0)](missing-picture.png)" }, [0, 1, 2, 3]),
            ("H", { "## \($0)" }, [0]),
            ("D", { "<details>\n<summary>\($0)</summary>\n\nBody.\n\n</details>" }, [0]),
        ]
        var markdown = ""
        var groups: [(String, Int)] = []
        for (letter, block, levels) in kinds {
            for level in levels {
                let tag = "\(letter)\(level)"
                markdown += underItems(block(words(tag, n)), level: level) + "\n"
                groups.append((tag, letter == "I" ? 2 * n : n))   // a picture's alt: placeholder and caption
            }
        }
        // List items' own text, levels 1-3.
        markdown += "- " + words("L1", n) + "\n  - " + words("L2", n) + "\n    - " + words("L3", n) + "\n\nEnd.\n"
        groups += [("L1", n), ("L2", n), ("L3", n)]
        let all = try await exportedWords(markdown)
        for (tag, count) in groups {
            assertOneInk(all, tag: tag, count: count)
        }
        // Front matter is the document's first block only.
        let front = try await exportedWords("---\ntitle: " + words("F0", n) + "\n---\n\nText.\n")
        assertOneInk(front, tag: "F0", count: n)
    }

    /// (d, every indent) Each printable kind's view at every list indent
    /// (`indents`): which layouts of its lines the fault hits depends on
    /// the lines, so the list levels above reach only some of them.
    func testNoPrintedViewLosesAWrappedLineAtAnyIndent() async throws {
        let n = 30
        let kinds: [(String, (String) -> String)] = [
            ("P", { $0 }), ("Q", { "> \($0)" }), ("N", { "> > \($0)" }), ("A", { "> [!WARNING]\n> \($0)" }),
            ("C", { "```text\n\($0)\n```" }), ("T", { "| Head | Body |\n|---|---|\n| x | \($0) |" }),
            // A header that wraps at a fractional x (K2: the cells tests'
            // header never did): the middle of three equal columns, and the
            // fifth of six.
            ("W", { "| A | \($0) | C |\n|---|---|---|\n| x | y | z |" }),
            ("V", { "| A | B | C | D | \($0) | F |\n|---|---|---|---|---|---|\n| 1 | 2 | 3 | 4 | 5 | 6 |" }),
            ("I", { "![\($0)](missing-picture.png)" }), ("H", { "## \($0)" }),
        ]
        for (letter, block) in kinds {
            let tag = "\(letter)X"
            try await assertEveryIndent(block(words(tag, n)) + "\n", tag: tag, count: letter == "I" ? 2 * n : n)
        }
    }

    // MARK: - The lead's clip check (v1.16.0 lost these in its default PDF)

    /// The blocks of the lead's clip check — v1.16.0 printed a table's wrapped
    /// cell BLANK in the default look (the clip layer around wrapped text,
    /// as for quotes) and the scan of every clipped print view found the
    /// grid table, the front-matter table, the quote box, the alerts and the
    /// code block at risk — each drawn at every offset from 0 to 60 pt, in
    /// the standard look and Auto light: every word printed, in the ink of
    /// its block's first word (its text's fill colour kept in the vector
    /// PDF). And the fixture itself exported in both looks.
    func testTheClipCheckBlocksKeepTheirTextAtEveryOffset() async throws {
        let n = 24
        let looks: [(String, ExportOptions)] = [
            ("standard", .standard()),
            ("Auto light", .documentTheme(MarkdownTheme.theme(named: ThemeName.auto, colorScheme: .light))),
        ]
        let blocks: [(String, String)] = [
            ("T", "| Name | Description |\n|---|---|\n| alpha | \(words("T", n)) |\n| beta | short |"),
            ("F", "---\ntitle: \(words("F", n))\nauthor: Somebody\n---\n\nText."),
            ("Q", "> \(words("Q", n))"),
            ("A", "> [!NOTE]\n> \(words("A", n))"),
            ("C", "```swift\nlet value = compute(1) // \(words("C", n))\n```"),
        ]
        let offsets = (0...60).map { CGFloat($0) }
        for (look, options) in looks {
            for (tag, markdown) in blocks {
                try await assertEveryIndent(markdown + "\n", tag: tag, count: n, indents: offsets, options: options)
            }
            let fixture = """
                ---
                title: \(words("FM", 20))
                author: \(words("FA", 16))
                ---

                # Clip check

                | Name | Description |
                |---|---|
                | alpha | \(words("TA", 22)) |
                | beta | \(words("TB", 20)) |

                > [!NOTE]
                > \(words("AN", 24))

                ```swift
                let value = compute(1) // \(words("CS", 3))
                ```

                1. A step:

                   | Key | Value |
                   |---|---|
                   | one | \(words("TI", 20)) |

                   > [!WARNING]
                   > \(words("AW", 22))
                """
            let all = try await exportedWords(fixture, options: options)
            for (tag, count) in [("FM", 20), ("FA", 16), ("TA", 22), ("TB", 20), ("AN", 24), ("CS", 3), ("TI", 20),
                                 ("AW", 22)] {
                assertOneInk(all, tag: tag, count: count)
            }
        }
    }

    /// The lead's clip check for the 1.17 quote kinds: a quote's code box
    /// (`PrintedQuotedCodeBlock`: the printed code block, its box that
    /// view's background shape) and a quoted rule's dash line with the text
    /// after it — in a quote, under a quoted item and in an alert — each
    /// block drawn at offsets from 0 to 60 pt, every 3rd in the standard
    /// look (the quote's box, where K1 printed a quote white) and every
    /// 10th in Auto light: every word printed, each tag in one ink (its
    /// text's fill colour kept in the vector PDF); the code wraps. The box
    /// itself is the printed code block's view, which the check above
    /// draws at every offset ("C"); here it stands in the quote's stack,
    /// on the quote's box. The code is plain text, so one ink is its colour
    /// (a coloured fence's tokens have their own: `PrintedCodeTests`).
    /// PrintedText.swift, where the quoted code box lives, holds no clip at
    /// all (`testNoPrintedViewClipsAShapeOverText`).
    func testAQuotesCodeBoxAndRuleKeepTheirTextAtEveryOffset() async throws {
        let n = 12
        let looks: [(ExportOptions, stride: Int)] = [
            (.standard(), 3),
            (.documentTheme(MarkdownTheme.theme(named: ThemeName.auto, colorScheme: .light)), 10),
        ]
        let blocks: [(markdown: String, tags: [String])] = [
            ("> ```text\n> \(words("QC", n))\n> ```\n> ***\n> \(words("QR", n))\n"
                + "> - item\n>   ```text\n>   \(words("IC", n))\n>   ```\n>   ***\n>   \(words("IR", n))",
             ["QC", "QR", "IC", "IR"]),
            ("> [!NOTE]\n> ```text\n> \(words("AC", n))\n> ```\n> ***\n> \(words("AR", n))", ["AC", "AR"]),
        ]
        for (options, step) in looks {
            for (markdown, tags) in blocks {
                let document = await PDFExportManager.prepare(documentText: markdown + "\n", options: options)
                let block = try XCTUnwrap(document.blocks.first)
                for offset in stride(from: 0, through: 60, by: step).map({ CGFloat($0) }) {
                    let view = MarkdownPrintableBlockView(block: block, options: options)
                        .padding(.leading, offset)
                        .frame(width: PDFExportManager.contentWidth)
                        .fixedSize(horizontal: false, vertical: true)
                    let all = try printedWords(view, origin: CGPoint(x: 40, y: 40))
                    for tag in tags {
                        assertOneInk(all, tag: tag, count: n, indent: offset)
                    }
                }
            }
        }
    }

    // MARK: - The rule, by scan

    /// No printed view clips a shape over its text: a `clipShape`,
    /// `clipped()`, `cornerRadius` or `mask` in the print views may only shape
    /// a ground or a line (a shape inside `.background` / `.overlay`), never
    /// a view that holds text. Each allowed one is named here; a new one
    /// fails until it is checked and added.
    func testNoPrintedViewClipsAShapeOverText() throws {
        let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("QuickMD")
        // Each allowed clip, as it reads, and how often.
        let allowed: [String: [(String, Int)]] = [
            // The printed text blocks, the hanging lists and a quote's code
            // box (`PrintedQuotedCodeBlock`, 1.17): no clip at all.
            "PrintedText.swift": [],
            "MarkdownExport.swift": [
                // The alert's tint and bar, inside its `.background`.
                ("    Rectangle().fill(accent).frame(width: 3)\n            }\n            .clipShape(RoundedRectangle(cornerRadius: 4))\n        }", 1),
            ],
            "PrintedTable.swift": [
                // The header band's ground, its top rounded (in `.background`).
                (".padding(.bottom, -2 * PrintedTableBox.cornerRadius)\n                .clipped()", 1),
                // A slice's ground and box line (`.background` / `.overlay`
                // arguments) and its top line, cut at its top and bottom.
                (".padding(.top, roundsTop ? 0 : -past).padding(.bottom, roundsBottom ? 0 : -past)\n                    .clipShape(PrintedSliceClip(outset: past)))", 2),
                ("PrintedSliceTopLine(inset: Self.rule / 2).stroke(border, lineWidth: Self.rule)\n                            .clipShape(PrintedSliceClip(outset: past))", 1),
            ],
        ]
        let clip = try NSRegularExpression(pattern: #"\.clipShape\(|\.clipped\(\)|\.cornerRadius\(|\.mask\("#)
        for (name, contexts) in allowed {
            let source = try String(contentsOf: folder.appendingPathComponent(name), encoding: .utf8)
            let clips = clip.numberOfMatches(in: source, range: NSRange(source.startIndex..., in: source))
            XCTAssertEqual(clips, contexts.map(\.1).reduce(0, +),
                           "\(name): every clip shapes a ground or a line, none a view with text")
            for (context, count) in contexts {
                XCTAssertEqual(source.components(separatedBy: context).count - 1, count, "\(name): \(context)")
            }
        }
        let export = try String(contentsOf: folder.appendingPathComponent("MarkdownExport.swift"), encoding: .utf8)
        XCTAssertFalse(export.contains(".background(Color(white: 0.95))\n        .clipShape"), "the code block")
        XCTAssertFalse(export.contains(".background(Color(white: 0.96))\n        .clipShape"), "the quote")
    }
}

/// K4: the page generator's measure pass learns a block's size from its
/// layout alone — it rasterized every block to read a size (a bitmap of
/// hundreds of MB for a long table) and LEFT THE BLOCK OUT of the PDF when
/// that bitmap could not be made. No block is ever dropped silently: a size
/// that cannot be had, or a block the draw pass did not get to draw, fails
/// the export (the existing error alert), never a shorter PDF.
@MainActor
final class PrintMeasureTests: XCTestCase {

    /// The math fonts from the source tree (as `MathEngineTests`): the
    /// representative set has formulas.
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

    private var folder: URL {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
    }

    /// Every kind of printed block, as the representative set.
    private let everyKind = """
        ---
        title: Front matter
        tags: [a, b]
        ---

        # Heading one

        A paragraph with **bold**, *italic*, `code`, a [link](https://example.com) and $x^2$.

        > A quote that is long enough to wrap onto a second line in the printed column of the page, surely.

        > [!WARNING]
        > An alert body.

        ```swift
        let value = 42 // a code block
        ```

        | Left | Right |
        |:-----|------:|
        | 1.5 | a cell |

        - an item
          - a nested item
        1. ordered
        - [x] a task

        $$\\int_0^1 x^2\\,dx$$

        ![missing](missing.png)

        <details>
        <summary>Summary</summary>

        Body.

        </details>

        ---

        Text with a footnote[^1].

        [^1]: The note.
        """

    /// (1) The size the measure pass takes is the size of the bitmap it made
    /// before, block for block (README and every kind), exactly.
    func testTheMeasuredSizeIsTheBitmapsSize() async throws {
        let readme = try String(contentsOf: folder.deletingLastPathComponent().appendingPathComponent("README.md"),
                                encoding: .utf8)
        var compared = 0
        for markdown in [everyKind, readme] {
            let document = await PDFExportManager.prepare(documentText: markdown, options: .standard())
            XCTAssertGreaterThan(document.blocks.count, 10)
            for block in document.blocks {
                let view = MarkdownPrintableBlockView(block: block, mermaidImages: document.diagramImages, options: document.options)
                    .frame(width: PDFExportManager.contentWidth)
                    .fixedSize(horizontal: false, vertical: true)
                let bitmap = ImageRenderer(content: view)
                bitmap.scale = 1
                let old = try XCTUnwrap(bitmap.nsImage?.size)
                XCTAssertEqual(PrintedLayout.size(of: view), old, "\(block.content)")
                compared += 1
            }
        }
        XCTAssertGreaterThan(compared, 80)
    }

    /// (2) The measure pass takes every block's size through
    /// `PrintedLayout.size` (layout only), and the page generator makes no
    /// bitmap of a view at all.
    func testTheMeasurePassMakesNoBitmap() async throws {
        let document = await PDFExportManager.prepare(documentText: everyKind, options: .standard())
        PrintedLayout.measured.reset()
        XCTAssertNotNil(PDFExportManager.generateMultiPagePDF(document))
        // A table is measured by its bands (`PrintRhythm.tableHeight`), every
        // other block by one layout.
        let tables = document.blocks.filter { MarkdownPrintableBlockView.printedTable($0, options: .standard()) != nil }.count
        XCTAssertGreaterThan(tables, 0)
        XCTAssertEqual(PrintedLayout.measured.count, document.blocks.count - tables,
                       "one layout per block that is not a table, nothing else")
        let source = try String(contentsOf: folder.appendingPathComponent("QuickMD/MarkdownExport.swift"), encoding: .utf8)
        let start = try XCTUnwrap(source.range(of: "static func generateMultiPagePDF("))
        let end = try XCTUnwrap(source.range(of: "private static func showError", range: start.upperBound..<source.endIndex))
        let generator = source[start.lowerBound..<end.lowerBound]
        for bitmap in [".nsImage", ".cgImage", "cacheDisplay", "bitmapImageRep", "CGContext(data:"] {
            XCTAssertFalse(generator.contains(bitmap), "no bitmap in the page generator: \(bitmap)")
        }
        XCTAssertTrue(generator.contains("guard let measured = PrintedLayout.measureKeepingRenderer(blockView, cutsPast: contentHeight) else {"))
        XCTAssertTrue(generator.contains("guard drawnCount == placedCount else {"), "every placed block drawn")
    }

    /// (3) A 5 000-row table exports every row: each row's own word is in the
    /// PDF's text, once.
    func testAFiveThousandRowTableExportsEveryRow() async throws {
        let rows = (1...5000).map { "| \($0) | k\(String(format: "%05d", $0))z | x |" }
        let markdown = "# Rows\n\n| # | Key | X |\n|--:|-----|---|\n" + rows.joined(separator: "\n") + "\n\nEnd.\n"
        let document = await PDFExportManager.prepare(documentText: markdown, options: .standard())
        let data = try XCTUnwrap(PDFExportManager.generateMultiPagePDF(document))
        let pdf = try XCTUnwrap(PDFDocument(data: data))
        let key = try NSRegularExpression(pattern: #"k(\d{5})z"#)
        var found: [Int: Int] = [:]
        for index in 0..<pdf.pageCount {
            guard let text = pdf.page(at: index)?.string else { continue }
            for match in key.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
                let number = Int((text as NSString).substring(with: match.range(at: 1))) ?? 0
                found[number, default: 0] += 1
            }
        }
        XCTAssertEqual(found.count, 5000, "every row printed")
        XCTAssertEqual(found.values.filter { $0 != 1 }.count, 0, "every row once")
        XCTAssertTrue(pdf.string?.contains("End.") ?? false, "and the block after it")
    }

    /// (4) A block whose size cannot be had makes the export report an error
    /// (`generateMultiPagePDF` nil: Export as PDF's "Failed to generate PDF",
    /// Print's "Failed to render document for printing"), never a PDF
    /// without the block.
    func testABlockWithoutASizeFailsTheExport() async throws {
        let document = await PDFExportManager.prepare(documentText: everyKind, options: .standard())
        PrintedLayout.measured.reset()
        PrintedLayout.failingForTesting = 3
        defer { PrintedLayout.failingForTesting = nil }
        XCTAssertNil(PDFExportManager.generateMultiPagePDF(document), "no shorter PDF")
        PrintedLayout.failingForTesting = nil
        XCTAssertNotNil(PDFExportManager.generateMultiPagePDF(document), "the same document exports")
        let source = try String(contentsOf: folder.appendingPathComponent("QuickMD/MarkdownExport.swift"), encoding: .utf8)
        XCTAssertTrue(source.contains("""
            guard let pdfData = Self.generateMultiPagePDF(document, documentURL: documentURL) else {
                                Self.showError("Failed to generate PDF")
            """), "Export as PDF reports it")
        XCTAssertTrue(source.contains("""
            guard let pdfData = PDFExportManager.generateMultiPagePDF(document, documentURL: documentURL) else {
                        slot.end()
                        showError("Failed to render document for printing")
            """), "Print reports it")
    }

    /// (6) Every render of the page generator drains its autorelease pool
    /// before the next (t9's bisect, a release blocker: nothing drained it
    /// between renders, so every render's CoreText objects lived until the
    /// export ended — memory grew as pages x lines; a 5 000-line quote passed
    /// 2 GB). Each render leaves a token in its pool (`PrintedLayout.pool`):
    /// none of an earlier render is alive when the next starts, in the
    /// measuring pass and the drawing pass, however many blocks and pages —
    /// no clock, no byte limit.
    func testEveryRenderDrainsItsAutoreleasePool() async throws {
        for count in [10, 40] {
            let markdown = (0..<count).map { "Paragraph \($0) with a few words in it." }.joined(separator: "\n\n")
                + "\n\n" + (0..<300).map { "> quoted line \($0) of a long quote" }.joined(separator: "\n")
                + "\n\n| A | B |\n|---|---|\n" + (0..<120).map { "| \($0) | b |" }.joined(separator: "\n") + "\n"
            let document = await PDFExportManager.prepare(documentText: markdown, options: .standard())
            PrintedLayout.pool.reset()
            let pdf = try XCTUnwrap(PDFDocument(data: try XCTUnwrap(PDFExportManager.generateMultiPagePDF(document))))
            XCTAssertGreaterThan(PrintedLayout.pool.renders, 2 * document.blocks.count - 2,
                                 "\(count): every block measured and drawn through the pools")
            XCTAssertGreaterThan(pdf.pageCount, 3)
            XCTAssertEqual(PrintedLayout.pool.mostAlive, 0, "\(count) paragraphs: an earlier render's objects alive")
        }
    }

    /// (7) Every block is laid out ONCE per export (J of the 1.17 cost
    /// review): the renderer that measured it draws it, every slice of it
    /// when it is taller than a page — a new renderer per drawing laid the
    /// view out again (a short block twice, a footnote list on n pages
    /// n + 1 times; the export of 80 notes cost 2.6 times 1.16's). Counted
    /// by work, never by the clock: a text block's paragraphs are read once
    /// by its drawing and once by the rhythm's measure, however many pages
    /// the footnote list takes; only a table (measured by its bands) is
    /// drawn by a renderer of its own.
    func testEveryBlockIsLaidOutOncePerExport() async throws {
        var pagesSeen: [Int] = []
        for notes in [40, 120] {
            let markdown = (1...6).map { "Paragraph \($0) cites a note[^n\($0)] and goes on." }.joined(separator: "\n\n")
                + "\n\n- an item\n  - a nested item\n- another item\n\n```swift\nlet value = 42\n```\n\n"
                + "| A | B |\n|---|---|\n| 1 | 2 |\n\n"
                + (7...notes).map { "More text[^n\($0)]." }.joined(separator: "\n\n") + "\n\n"
                + (1...notes).map { "[^n\($0)]: Note \($0) is long enough to take two lines of the printed column, "
                    + "with a few more words in it to be sure of it." }.joined(separator: "\n")
            let document = await PDFExportManager.prepare(documentText: markdown, options: .standard())
            let textBlocks = document.blocks.filter { if case .text = $0.content { return true } else { return false } }
            XCTAssertTrue(textBlocks.contains(where: \.isFootnoteList))
            PrintedText.layoutsWork.reset()
            PrintedLayout.drawingRenderers.reset()
            PrintedLayout.measured.reset()
            let pdf = try XCTUnwrap(PDFDocument(data: try XCTUnwrap(PDFExportManager.generateMultiPagePDF(document))))
            pagesSeen.append(pdf.pageCount)
            XCTAssertEqual(PrintedText.layoutsWork.count, 2 * textBlocks.count,
                           "\(notes) notes: each text block's paragraphs read once to draw, once for the rhythm")
            XCTAssertEqual(PrintedLayout.drawingRenderers.count, 1, "\(notes) notes: only the table gets a renderer")
            XCTAssertEqual(PrintedLayout.measured.count, document.blocks.count - 1, "one layout per other block")
        }
        XCTAssertGreaterThan(pagesSeen[1], pagesSeen[0] + 2, "the longer note list takes more pages")
    }

    /// (8) A block's renderer lives from its measure to the page that draws
    /// it (J): the export holds a page's renderers, never the document's —
    /// kept for every block, a list of 1 800 blocks held 319 MB. The most
    /// held at once does not grow with the document. No byte limit.
    func testTheExportHoldsAPagesRenderersNotTheDocuments() async throws {
        var most: [Int] = []
        for count in [300, 600] {
            let markdown = (0..<count).map { "Paragraph \($0) with a few words in it." }.joined(separator: "\n\n")
            let document = await PDFExportManager.prepare(documentText: markdown, options: .standard())
            PrintedLayout.keptRenderers.reset()
            XCTAssertNotNil(PDFExportManager.generateMultiPagePDF(document))
            most.append(PrintedLayout.keptRenderers.most)
        }
        XCTAssertEqual(most[0], most[1], "twice the paragraphs, the same renderers at once")
        XCTAssertGreaterThan(most[0], 1)
        XCTAssertLessThan(most[0], 300 / 4, "a page or two of paragraphs, not the document")
    }

    /// (7) and (8) with a quote that holds code (1.17, the quote's code
    /// box): the quote is one block, laid out once per export — measured
    /// once and drawn by the renderer that measured it, every slice of it
    /// when its code takes pages (no renderer of its own) — and its text is
    /// read as often whether it takes one page or several; quotes with code
    /// all through a document keep a page's renderers, not the document's.
    func testAQuoteWithCodeIsLaidOutOncePerExport() async throws {
        var reads: [Int] = []
        var pages: [Int] = []
        for lines in [10, 160] {
            let markdown = "Intro paragraph.\n\n> Before the code:\n> ```swift\n"
                + (1...lines).map { "> let value\($0) = \($0)" }.joined(separator: "\n")
                + "\n> ```\n> After the code.\n\n> [!NOTE]\n> ```\n> alert code\n> ```\n\nThe end."
            let document = await PDFExportManager.prepare(documentText: markdown, options: .standard())
            PrintedText.layoutsWork.reset()
            PrintedLayout.drawingRenderers.reset()
            PrintedLayout.measured.reset()
            let pdf = try XCTUnwrap(PDFDocument(data: try XCTUnwrap(PDFExportManager.generateMultiPagePDF(document))))
            pages.append(pdf.pageCount)
            reads.append(PrintedText.layoutsWork.count)
            XCTAssertEqual(PrintedLayout.measured.count, document.blocks.count, "\(lines) lines: one layout per block")
            XCTAssertEqual(PrintedLayout.drawingRenderers.count, 0, "\(lines) lines: no renderer of its own")
        }
        XCTAssertGreaterThan(pages[1], pages[0] + 1, "the long code takes pages")
        XCTAssertEqual(reads[0], reads[1], "its text read as often on one page as on several")
        var most: [Int] = []
        for count in [150, 300] {
            let markdown = (0..<count).map { "> Quote \($0):\n> ```\n> code \($0)\n> ```" }.joined(separator: "\n\n")
            let document = await PDFExportManager.prepare(documentText: markdown, options: .standard())
            PrintedLayout.keptRenderers.reset()
            XCTAssertNotNil(PDFExportManager.generateMultiPagePDF(document))
            most.append(PrintedLayout.keptRenderers.most)
        }
        XCTAssertEqual(most[0], most[1], "twice the quotes, the same renderers at once")
        XCTAssertGreaterThan(most[0], 1)
        XCTAssertLessThan(most[0], 150 / 4, "a page or two of quotes, not the document")
    }

    /// (5) A table band the renderer gives no layout for (height 0) fails
    /// the export too (R4 of the rev-t8 review: the check could be dropped
    /// unseen): a table measured short by a band would print its rows over
    /// the block after it. Every band of a table, at the margin and under an
    /// item, and a front-matter table's rows.
    func testATableBandWithoutAHeightFailsTheExport() async throws {
        let markdown = """
            ---
            title: Front matter
            ---

            | A | B |
            |---|---|
            | 1 | 2 |
            | 3 | 4 |

            - item

                | C | D |
                |---|---|
                | 5 | 6 |
            """
        let document = await PDFExportManager.prepare(documentText: markdown, options: .standard())
        PrintedLayout.heights.reset()
        XCTAssertNotNil(PDFExportManager.generateMultiPagePDF(document))
        let bands = PrintedLayout.heights.count
        XCTAssertEqual(bands, 1 + 3 + 2, "a band per front-matter row, per header and per row")
        defer { PrintedLayout.zeroHeightForTesting = nil }
        for band in 1...bands {
            PrintedLayout.heights.reset()
            PrintedLayout.zeroHeightForTesting = band
            XCTAssertNil(PDFExportManager.generateMultiPagePDF(document), "band \(band) without a height: no PDF")
        }
        PrintedLayout.zeroHeightForTesting = nil
        XCTAssertNotNil(PDFExportManager.generateMultiPagePDF(document), "the same document exports")
    }
}

/// A block taller than a page is cut between two lines of text, never
/// through one (V3 of the rev-t8 review): no word is printed on two pages,
/// none is lost — a paragraph, a list item, a quote, an alert, a
/// `<details>` summary, a footnote list, a code block, and one table row
/// taller than a page (all its cells cut at one gap they share). "Printed"
/// is ink: each word PDFKit finds is checked on the rasterized page (the
/// text layer also holds the lines a slice clips away in the margins).
@MainActor
final class PrintCutTests: XCTestCase {

    override class func setUp() {
        super.setUp()
        MathFontsBundle.overrideURL = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("QuickMD/SwiftMath/mathFonts.bundle")
    }

    override class func tearDown() {
        MathFontsBundle.overrideURL = nil
        super.tearDown()
    }

    private func words(_ tag: String, _ count: Int) -> [String] {
        (0..<count).map { String(format: "%@%04d", tag, $0) }
    }

    /// `markdown` exported as Export as PDF does (the standard look unless
    /// `options` say otherwise).
    private func exported(_ markdown: String, options: ExportOptions = .standard()) async throws -> PDFDocument {
        let document = await PDFExportManager.prepare(documentText: markdown, options: options)
        return try XCTUnwrap(PDFDocument(data: try XCTUnwrap(PDFExportManager.generateMultiPagePDF(document))))
    }

    /// Every tagged word of `markdown`'s export: the pages it is PRINTED on
    /// (its bounds hold ink on the page drawn at 2 px per point: a pixel
    /// more than half the grey scale away from the page's own ground, dark
    /// ink on a white page, light ink on a dark theme's).
    private func printedPages(_ markdown: String, words: [String]) async throws -> [String: [Int]] {
        try printedPages(in: try await exported(markdown), words: words)
    }

    private func printedPages(in pdf: PDFDocument, words: [String]) throws -> [String: [Int]] {
        var rasters: [Int: (bytes: [UInt8], width: Int, height: Int)] = [:]
        func raster(_ index: Int) throws -> (bytes: [UInt8], width: Int, height: Int) {
            if let done = rasters[index] { return done }
            let page = try XCTUnwrap(pdf.page(at: index))
            let box = page.bounds(for: .mediaBox)
            let width = Int(box.width) * 2, height = Int(box.height) * 2
            let context = try XCTUnwrap(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                                  bytesPerRow: width, space: CGColorSpaceCreateDeviceGray(),
                                                  bitmapInfo: CGImageAlphaInfo.none.rawValue))
            context.setFillColor(gray: 1, alpha: 1)
            context.fill(CGRect(x: 0, y: 0, width: width, height: height))
            context.scaleBy(x: 2, y: 2)
            page.draw(with: .mediaBox, to: context)
            let bytes = Array(UnsafeBufferPointer(start: try XCTUnwrap(context.data).assumingMemoryBound(to: UInt8.self),
                                                  count: width * height))
            rasters[index] = (bytes, width, height)
            return (bytes, width, height)
        }
        var printed: [String: [Int]] = [:]
        for word in words {
            for selection in pdf.findString(word, withOptions: []) {
                guard let page = selection.pages.first else { continue }
                let index = pdf.index(for: page)
                let bounds = selection.bounds(for: page).insetBy(dx: 1, dy: 3)
                let image = try raster(index)
                let ground = Int(image.bytes[8 * image.width + 8])   // in the margin
                var ink = 0
                for y in Int(bounds.minY * 2)..<Int(bounds.maxY * 2) where y >= 0 && y < image.height {
                    for x in Int(bounds.minX * 2)..<Int(bounds.maxX * 2) where x >= 0 && x < image.width {
                        ink = max(ink, abs(Int(image.bytes[(image.height - 1 - y) * image.width + x]) - ground))
                    }
                }
                if ink > 127 { printed[word, default: []].append(index) }
            }
        }
        return printed
    }

    /// The text of the pages (PDFKit's `page.string`, page after page:
    /// what Preview's search finds, what a copy of the whole document
    /// holds) has each word of every group exactly once, each group in its
    /// order — never the line at a cut on two pages.
    private func assertTextHoldsEachOnce(_ label: String, _ pdf: PDFDocument, groups: [[String]], ordered: Bool = true,
                                         file: StaticString = #filePath, line: UInt = #line) {
        let wanted = Set(groups.joined())
        let text = (0..<pdf.pageCount).flatMap { index in
            (pdf.page(at: index)?.string ?? "").split { !$0.isLetter && !$0.isNumber }.map(String.init)
                .filter(wanted.contains)
        }
        let counts = Dictionary(text.map { ($0, 1) }, uniquingKeysWith: +)
        for group in groups {
            let wrong = group.filter { counts[$0] != 1 }
            XCTAssertEqual(wrong.count, 0, "\(label): not once in the pages' text: "
                           + "\(wrong.prefix(4).map { "\($0) ×\(counts[$0] ?? 0)" })", file: file, line: line)
            let members = Set(group)
            XCTAssertTrue(!ordered || wrong.count > 0 || text.filter(members.contains) == group,
                          "\(label): the pages' text out of order", file: file, line: line)
        }
    }

    private func assertEveryWordPrintedOnce(_ label: String, _ markdown: String, _ tags: [String],
                                            count: Int, options: ExportOptions = .standard(), ordered: Bool = true,
                                            file: StaticString = #filePath, line: UInt = #line) async throws {
        let all = tags.flatMap { words($0, count) }
        let pdf = try await exported(markdown, options: options)
        let printed = try printedPages(in: pdf, words: all)
        assertTextHoldsEachOnce(label, pdf, groups: tags.map { words($0, count) }, ordered: ordered, file: file, line: line)
        let pages = Set(printed.values.flatMap { $0 })
        XCTAssertGreaterThan(pages.count, 1, "\(label): taller than a page", file: file, line: line)
        let missing = all.filter { printed[$0] == nil }
        let twice = all.filter { (printed[$0]?.count ?? 0) > 1 }
        XCTAssertEqual(missing, [], "\(label): lost", file: file, line: line)
        XCTAssertEqual(twice, [], "\(label): printed on two pages \(twice.prefix(3).map { "\($0) \(printed[$0] ?? [])" })",
                       file: file, line: line)
    }

    /// Every kind of block that can be taller than a page. The words carry
    /// an ascender and a descender, as text does: the lines' glyphs come
    /// as close as in a page of prose (about 4 pt at 14 pt body text).
    func testATallBlockOfTextIsCutBetweenLines() async throws {
        let p = words("lp", 900).joined(separator: " ")
        try await assertEveryWordPrintedOnce("paragraph", p, ["lp"], count: 900)
        try await assertEveryWordPrintedOnce("list item", "- " + words("lj", 900).joined(separator: " "), ["lj"], count: 900)
        try await assertEveryWordPrintedOnce("quote", "> " + words("lq", 900).joined(separator: " "), ["lq"], count: 900)
        try await assertEveryWordPrintedOnce("alert", "> [!NOTE]\n> " + words("lg", 900).joined(separator: " "),
                                            ["lg"], count: 900)
        try await assertEveryWordPrintedOnce("summary", "<details>\n<summary>" + words("ly", 700).joined(separator: " ")
                                                + "</summary>\n\nBody.\n\n</details>", ["ly"], count: 700)
        try await assertEveryWordPrintedOnce("footnotes", "Text[^1].\n\n[^1]: " + words("fp", 900).joined(separator: " "),
                                            ["fp"], count: 900)
        try await assertEveryWordPrintedOnce("code", "```\n" + words("cy", 90).map { "\($0) a line of code" }
                                                .joined(separator: "\n") + "\n```", ["cy"], count: 90)
        try await assertEveryWordPrintedOnce("details body", "<details>\n<summary>More</summary>\n\n"
                                                + words("bg", 900).joined(separator: " ") + "\n\n</details>",
                                            ["bg"], count: 900)
    }

    /// Every body font a reader can choose in Settings, every code font, and
    /// lines that hold an Arabic, Thai or Devanagari word (R1 of the rev-t8
    /// review): cut between lines at every page break. In these PDFKit's
    /// line boxes touch or overlap while the glyphs are 2-5 pt apart, and
    /// cut where those boxes left a gap there was none: the page ended
    /// through a line, 22-29 words in the text of two pages per document.
    func testEveryFontIsCutBetweenLines() async throws {
        for body in [nil, "Helvetica Neue", "Times New Roman", "Charter", "Avenir Next", "Baskerville", "Gill Sans"] {
            try await assertEveryWordPrintedOnce("body \(body ?? "default")", words("lp", 1000).joined(separator: " "),
                                                ["lp"], count: 1000,
                                                options: .standard(fonts: DocumentFonts(body: body)))
        }
        for code in ["Courier New", "Andale Mono"] {
            try await assertEveryWordPrintedOnce("code \(code)", "```\n" + words("cy", 120).map { "\($0) let x = 1" }
                                                    .joined(separator: "\n") + "\n```", ["cy"], count: 120,
                                                options: .standard(fonts: DocumentFonts(code: code)))
        }
        for (script, word) in [("Arabic", "مرحبا"), ("Thai", "สวัสดี"), ("Devanagari", "नमस्ते")] {
            // A script word in every line or so. (PDFKit reads a line with
            // Arabic in visual order: the Latin words' order is not checked.)
            let text = words("lp", 1000).enumerated().map { $0.offset % 6 == 5 ? "\($0.element) \(word)" : $0.element }
            try await assertEveryWordPrintedOnce(script, text.joined(separator: " "), ["lp"], count: 1000,
                                                ordered: script != "Arabic")
        }
    }

    /// A font whose lines' ink touches (Hoefler Text: SwiftUI gives it a line
    /// of exactly its type, a descender meets the next line's ascender) has
    /// no gap to cut in: the cut goes through the hairline where the inks
    /// meet, never through the middle of a line, so every word is still
    /// printed on one page (the two lines at the cut are in both pages'
    /// text: the recorded limit).
    func testAFontWhoseLinesTouchIsCutWhereTheirInkMeets() async throws {
        let tokens = words("lp", 1000)
        let pdf = try await exported(tokens.joined(separator: " "),
                                     options: .standard(fonts: DocumentFonts(body: "Hoefler Text")))
        XCTAssertGreaterThan(pdf.pageCount, 1)
        let printed = try printedPages(in: pdf, words: tokens)
        XCTAssertEqual(tokens.filter { printed[$0]?.count != 1 }, [], "every word printed on one page")
    }

    /// A picture in a line — an emoji (CoreText draws it as a picture, 18 pt
    /// tall in a 17 pt line), a formula in a footnote — is never lost at a
    /// cut (R2 of the rev-t8 review: ink outside PDFKit's glyph boxes went
    /// unseen; an emoji crossed a clean cut or lost a point in its strip):
    /// no picture reaches into a cut's strip, none crosses a clean cut, and
    /// every word is printed on one page and in one page's text.
    func testAPictureInALineIsNeverLostAtACut() async throws {
        let emoji = words("lp", 1000).enumerated().map { $0.offset % 6 == 5 ? "\($0.element) 😀" : $0.element }
        let code = "```\n" + words("cy", 120).map { "// ✅ 🚀 \($0)" }.joined(separator: "\n") + "\n```"
        let notes = "Text" + (1...110).map { "[^\($0)]" }.joined() + ".\n\n"
            + (1...110).map { "[^\($0)]: " + String(format: "fp%04d", $0 - 1) + " a half ½ and $\\tfrac{1}{2}$ more" }
            .joined(separator: "\n")
        // In a quote and an alert the text (and its pictures) sits in a form
        // of its own.
        for (label, markdown, tag, count) in [("emoji", emoji.joined(separator: " "), "lp", 1000),
                                              ("quote", "> " + emoji.joined(separator: " "), "lp", 1000),
                                              ("alert", "> [!TIP]\n> " + emoji.joined(separator: " "), "lp", 1000),
                                              ("code", code, "cy", 120), ("footnotes", notes, "fp", 110)] {
            let document = await PDFExportManager.prepare(documentText: markdown, options: .standard())
            let block = try XCTUnwrap(document.blocks.max { a, b in
                (PrintedLayout.size(of: document.options.printedBlock(
                    MarkdownPrintableBlockView(block: a, options: document.options), width: PDFExportManager.contentWidth))?
                    .height ?? 0) < (PrintedLayout.size(of: document.options.printedBlock(
                    MarkdownPrintableBlockView(block: b, options: document.options), width: PDFExportManager.contentWidth))?
                    .height ?? 0)
            })
            let view = document.options.printedBlock(MarkdownPrintableBlockView(block: block, options: document.options),
                                                     width: PDFExportManager.contentWidth)
            var cuts: [PrintRhythm.LineCut] = []
            var pictures: [(top: CGFloat, bottom: CGFloat)] = []
            ImageRenderer(content: view).render { size, draw in
                cuts = PrintedLineCuts.cuts(drawing: draw, size: size)
                let data = NSMutableData()
                var box = CGRect(origin: .zero, size: size)
                guard let consumer = CGDataConsumer(data: data),
                      let context = CGContext(consumer: consumer, mediaBox: &box, nil) else { return }
                context.beginPDFPage(nil)
                draw(context)
                context.endPDFPage()
                context.closePDF()
                pictures = PrintedPictures.rects(in: data as Data).map { (size.height - $0.maxY, size.height - $0.minY) }
            }
            XCTAssertGreaterThan(pictures.count, 10, "\(label): pictures in its lines")
            XCTAssertGreaterThan(cuts.count, 10, "\(label): cuts")
            for cut in cuts {
                for picture in pictures {
                    if cut.start > cut.end {
                        XCTAssertFalse(picture.top < cut.start && picture.bottom > cut.end,
                                       "\(label): a picture \(picture) in the strip \(cut)")
                    }
                    if cut.isClean {
                        XCTAssertTrue(picture.bottom <= cut.end || picture.top >= cut.start,
                                      "\(label): a picture \(picture) across a clean cut \(cut)")
                    }
                }
            }
            try await assertEveryWordPrintedOnce(label, markdown, [tag], count: count)
        }
    }

    /// The pictures of a page are found wherever they are drawn: inside a
    /// form XObject too (SwiftUI draws a clipped group into one), whose
    /// pictures are named in the form's OWN resources — read with the
    /// stream's dictionary instead, they went unseen.
    func testThePicturesOfAPageAreFoundInsideAFormToo() throws {
        func scanned(_ view: some View) throws -> [CGRect] {
            var rects: [CGRect] = []
            ImageRenderer(content: view).render { size, draw in
                let data = NSMutableData()
                var box = CGRect(origin: .zero, size: size)
                guard let consumer = CGDataConsumer(data: data),
                      let context = CGContext(consumer: consumer, mediaBox: &box, nil) else { return }
                context.beginPDFPage(nil)
                draw(context)
                context.endPDFPage()
                context.closePDF()
                rects = PrintedPictures.rects(in: data as Data)
            }
            return rects
        }
        let line = Text("a face 😀 and a rocket 🚀").font(.system(size: 14)).padding(12)
        let bare = try scanned(line)
        let boxed = try scanned(line.background(Color.gray.opacity(0.2)).clipShape(RoundedRectangle(cornerRadius: 6)))
        XCTAssertEqual(bare.count, 2, "two emoji, two pictures")
        XCTAssertEqual(boxed.count, 2, "inside the clipped group too")
        for (a, b) in zip(bare, boxed) {
            XCTAssertEqual(a.minX, b.minX, accuracy: 0.01)
            XCTAssertEqual(a.minY, b.minY, accuracy: 0.01)
            XCTAssertEqual(a.height, b.height, accuracy: 0.01)
        }
    }

    /// A block taller than a page starts where the reader is (V4): a heading
    /// and a line of intro, then a 200-line listing — page 1 was the heading
    /// and one line, the listing started on page 2. It starts on page 1 now,
    /// every line printed once, and the PDF's outline follows: a heading
    /// right above a tall block and one after it each jump to the page that
    /// draws it.
    func testATallBlockStartsInTheRoomLeftOnItsPage() async throws {
        let lines = words("cy", 200)
        let markdown = "# Listing\n\nOne line of intro.\n\n```\n" + lines.map { "\($0) let x = 1" }.joined(separator: "\n")
            + "\n```\n\n## After\n\nThe end.\n\n## Section\n\n" + words("lp", 1200).joined(separator: " ") + "\n"
        var options = ExportOptions.standard()
        options.outline = true
        let pdf = try await exported(markdown, options: options)
        let printed = try printedPages(in: pdf, words: lines + ["lp0000"])
        XCTAssertEqual(printed["cy0000"], [0], "the listing starts on the heading's page")
        XCTAssertEqual(lines.filter { printed[$0]?.count != 1 }, [], "every line printed once")
        assertTextHoldsEachOnce("listing", pdf, groups: [lines])
        let root = try XCTUnwrap(pdf.outlineRoot)
        var destinations: [String: Int] = [:]
        func walk(_ item: PDFOutline) {
            for index in 0..<item.numberOfChildren {
                guard let child = item.child(at: index) else { continue }
                if let label = child.label, let page = child.destination?.page { destinations[label] = pdf.index(for: page) }
                walk(child)
            }
        }
        walk(root)
        XCTAssertEqual(destinations["Listing"], 0)
        for heading in ["After", "Section"] {
            let drawn = try XCTUnwrap(pdf.findString(heading, withOptions: []).first?.pages.first, heading)
            XCTAssertEqual(destinations[heading], pdf.index(for: drawn), "\(heading): its page in the outline")
        }
        let section = try XCTUnwrap(destinations["Section"])
        XCTAssertEqual(printed["lp0000"], [section], "the paragraph under a heading starts on the heading's page")
    }

    /// A long footnotes block (the lead's export run, pl1.md note 11: release
    /// cut a line of it through the middle at the page break, its top half on
    /// one page, its bottom half on the next): short notes, long ones, a note
    /// with a second paragraph and a list, hanging as in the window — the
    /// page break falls between two of its lines wherever it lands, in a
    /// short note, a long one or a note's list: every word printed on one
    /// page and in one page's text, in order.
    func testAFootnotesBlockIsCutBetweenLinesWhereverThePageBreakFalls() async throws {
        // Note i's words are tagged "f" + a letter; every fourth note is long,
        // every fourth has a second paragraph and a list, the rest are short.
        let letters = Array("abcdefghijklmnop")
        var groups: [[String]] = []
        var notes: [String] = []
        for (index, letter) in letters.enumerated() {
            let kind = index % 4
            let tagged = words("f\(letter)", kind == 1 || kind == 2 ? 60 : 6)
            groups.append(tagged)
            if kind == 2 {
                notes.append("[^\(index + 1)]: " + tagged[0..<4].joined(separator: " ") + "\n\n    "
                             + tagged[4..<30].joined(separator: " ") + "\n\n    - " + tagged[30...].joined(separator: " "))
            } else {
                notes.append("[^\(index + 1)]: " + tagged.joined(separator: " "))
            }
        }
        let references = "Text" + (1...letters.count).map { "[^\($0)]" }.joined() + "."
        let all = Array(groups.joined())
        for lead in [0, 9, 17, 26] {
            let before = (0..<(30 + lead)).map { "Paragraph \($0) before the notes, one line." }
            let markdown = (before + [references] + notes).joined(separator: "\n\n") + "\n"
            let pdf = try await exported(markdown)
            assertTextHoldsEachOnce("notes after \(lead) more paragraphs", pdf, groups: groups)
            let printed = try printedPages(in: pdf, words: all)
            XCTAssertEqual(all.filter { printed[$0]?.count != 1 }, [], "notes after \(lead): every word on one page")
            XCTAssertGreaterThan(Set(printed.values.flatMap { $0 }).count, 1, "notes after \(lead): over pages")
        }
    }

    /// A listing longer than a page (the common case): every line number
    /// printed exactly once and in order, page by page, wrapped long lines
    /// among them — no line cut in two, none lost, none on two pages.
    func testALongCodeBlockPrintsEveryLineOnceInOrder() async throws {
        let numbers = words("n", 200)
        let long = " and a long tail that wraps past the edge of the printed column, with " + words("t", 12).joined(separator: " ")
        let markdown = "```\n" + numbers.enumerated().map { index, number in
            "\(number) let x = \(index)" + (index % 13 == 5 ? long.replacingOccurrences(of: "t0", with: "t\(index)x") : "")
        }.joined(separator: "\n") + "\n```"
        let pdf = try await exported(markdown)
        let printed = try printedPages(in: pdf, words: numbers)
        XCTAssertEqual(numbers.filter { printed[$0]?.count != 1 }, [], "every line number printed once")
        let pages = numbers.compactMap { printed[$0]?.first }
        XCTAssertEqual(pages, pages.sorted(), "in order")
        XCTAssertGreaterThan(Set(pages).count, 2, "over pages")
        let tails = (0..<200).filter { $0 % 13 == 5 }.flatMap { index in (0..<12).map { String(format: "t%dx%03d", index, $0) } }
        let wrapped = try printedPages(in: pdf, words: tails)
        XCTAssertEqual(tails.filter { wrapped[$0]?.count != 1 }, [], "every word of the wrapped lines once")
        assertTextHoldsEachOnce("code", pdf, groups: [numbers, tails])
    }

    /// A dark theme (Nord, H6): the same cuts on the theme's page — every
    /// word printed once (light ink on the dark ground) and the pages' text
    /// holding each once, in order: a paragraph, a quote as the window
    /// draws it, a table row taller than a page.
    func testAThemedExportIsCutBetweenLinesAsTheStandardLookIs() async throws {
        let nord = ExportOptions.documentTheme(MarkdownTheme.theme(named: ThemeName.nord, colorScheme: .dark))
        XCTAssertTrue(nord.isDark)
        let cases: [(String, String, [[String]])] = [
            ("paragraph", words("p", 1500).joined(separator: " "), [words("p", 1500)]),
            ("quote", "> " + words("lq", 900).joined(separator: " "), [words("lq", 900)]),
            ("tall row", "| A | B |\n|---|---|\n| before | row |\n| " + words("rg", 700).joined(separator: " ")
                + " | " + words("sy", 250).joined(separator: " ") + " |\n| after | row |", [words("rg", 700), words("sy", 250)]),
        ]
        for (label, markdown, groups) in cases {
            let pdf = try await exported(markdown, options: nord)
            XCTAssertGreaterThan(pdf.pageCount, 1, label)
            assertTextHoldsEachOnce("Nord \(label)", pdf, groups: groups)
            let all = Array(groups.joined())
            let printed = try printedPages(in: pdf, words: all)
            XCTAssertEqual(all.filter { printed[$0]?.count != 1 }, [], "Nord \(label): every word printed once")
        }
    }

    /// The text of the pages of a long paragraph (the lead's pin, V3
    /// follow-up): each word once, in order. PDFKit reads a glyph into a
    /// page's text when the page's clip comes within about 1.2 pt of it,
    /// drawn or not, and body text's lines are 0.5 pt apart: the line at
    /// each cut was in the text of both pages (34 words over 4 pages).
    func testThePagesTextHoldsEveryWordOfALongParagraphOnce() async throws {
        let paragraph = words("p", 1500)
        let pdf = try await exported(paragraph.joined(separator: " "))
        XCTAssertGreaterThan(pdf.pageCount, 2)
        assertTextHoldsEachOnce("paragraph", pdf, groups: [paragraph])
        let printed = try printedPages(in: pdf, words: paragraph)
        XCTAssertEqual(paragraph.filter { printed[$0]?.count != 1 }, [], "every word printed once")
    }

    /// The scratch PDF that reads lines is drawn only for a block taller than
    /// a page: none for a document without one, one per tall block.
    func testOnlyATallBlockIsDrawnToReadItsLines() async throws {
        let short = (0..<30).map { "Paragraph \($0) " + words("s", 40).joined(separator: " ") }.joined(separator: "\n\n")
        var document = await PDFExportManager.prepare(documentText: short, options: .standard())
        PrintedLineCuts.scratches.reset()
        XCTAssertNotNil(PDFExportManager.generateMultiPagePDF(document))
        XCTAssertEqual(PrintedLineCuts.scratches.count, 0, "pages of short blocks: none")
        document = await PDFExportManager.prepare(documentText: short + "\n\n" + words("l", 900).joined(separator: " ")
                                                  + "\n\n```\n" + words("c", 90).joined(separator: "\n") + "\n```", options: .standard())
        PrintedLineCuts.scratches.reset()
        XCTAssertNotNil(PDFExportManager.generateMultiPagePDF(document))
        XCTAssertEqual(PrintedLineCuts.scratches.count, 2, "one per block taller than a page")
    }

    /// At a cut the boxes continue as K1 made them: an alert's tint and bar
    /// and a quote's box run to the cut on one page and from it on the next,
    /// square there; rounded only at the block's own ends.
    func testABoxCutByAPageContinuesSquareToTheCut() async throws {
        // Two columns of ONE colour, so their edges anti-alias alike: the
        // alert's bar (x 40-43) and the quote's ground. In a corner of radius
        // 4 the column at x 40.1 starts about 2.5 pt in, the one at x 42.6
        // under 0.3 pt; at a square edge both start at the same row.
        for (label, markdown, inner) in [("alert", "> [!NOTE]\n> " + words("a", 900).joined(separator: " "), 42.6),
                                         ("quote", "> " + words("q", 900).joined(separator: " "), 60.0)] {
            let document = await PDFExportManager.prepare(documentText: markdown, options: .standard())
            let pdf = try XCTUnwrap(PDFDocument(data: try XCTUnwrap(PDFExportManager.generateMultiPagePDF(document))))
            XCTAssertGreaterThan(pdf.pageCount, 1, label)
            // The ink's lowest and highest row in a column, in points from
            // the page's bottom (PDF space).
            func extent(_ page: Grey, x: CGFloat) -> (bottom: CGFloat, top: CGFloat)? {
                let column = Int(x * Grey.scale)
                let rows = (0..<page.height).filter { page.bytes[(page.height - 1 - $0) * page.width + column] < 250 }
                return rows.first.map { (CGFloat($0) / Grey.scale, CGFloat(rows.last ?? $0) / Grey.scale) }
            }
            for index in 0..<pdf.pageCount {
                let page = try Grey(pdf, page: index), at = "\(label), page \(index + 1)"
                let edge = try XCTUnwrap(extent(page, x: 40.1), at), middle = try XCTUnwrap(extent(page, x: inner), at)
                let ownTop = index == 0, ownEnd = index == pdf.pageCount - 1
                if !ownEnd { XCTAssertLessThan(middle.bottom, 60, "\(at): the box runs down to the cut") }
                if !ownTop { XCTAssertGreaterThan(middle.top, 740, "\(at): the box starts at the page's top") }
                if ownTop {
                    XCTAssertGreaterThan(middle.top - edge.top, 1.5, "\(at): rounded at its own top")
                } else {
                    XCTAssertEqual(edge.top, middle.top, accuracy: 0.3, "\(at): square at the cut above")
                }
                if ownEnd {
                    XCTAssertGreaterThan(edge.bottom - middle.bottom, 1.5, "\(at): rounded at its own end")
                } else {
                    XCTAssertEqual(edge.bottom, middle.bottom, accuracy: 0.3, "\(at): square at the cut below")
                }
            }
        }
    }

    /// Code in a quote or an alert prints in the code block's font and line
    /// pitch, never larger (the lead's call, 1.17): read from the exported
    /// PDF, by role — the two fonts equal, two lines apart alike. No size
    /// or font named.
    func testQuotedCodePrintsAsACodeBlockDoes() async throws {
        let nord = ExportOptions.documentTheme(MarkdownTheme.theme(named: ThemeName.nord, colorScheme: .dark))
        let markdown = "```\ncb0000 = 1\ncb0001 = 2\n```\n\n> ```\n> cq0000 = 1\n> cq0001 = 2\n> ```\n\n"
            + "> [!NOTE]\n> ```\n> ca0000 = 1\n> ca0001 = 2\n> ```\n"
        for (label, options) in [("standard", ExportOptions.standard()), ("Nord", nord)] {
            let pdf = try await exported(markdown, options: options)
            func found(_ word: String) throws -> (font: NSFont, bounds: CGRect) {
                let selection = try XCTUnwrap(pdf.findString(word, withOptions: []).first, "\(label): \(word)")
                let page = try XCTUnwrap(selection.pages.first)
                let text = try XCTUnwrap(selection.attributedString)
                let font = try XCTUnwrap(text.attribute(.font, at: 0, effectiveRange: nil) as? NSFont, "\(label): \(word)")
                return (font, selection.bounds(for: page))
            }
            let block = (try found("cb0000"), try found("cb0001"))
            for tag in ["cq", "ca"] {
                let quoted = (try found("\(tag)0000"), try found("\(tag)0001"))
                XCTAssertEqual(quoted.0.font.fontName, block.0.font.fontName, "\(label) \(tag): the code block's font")
                XCTAssertEqual(quoted.0.font.pointSize, block.0.font.pointSize, accuracy: 0.01,
                               "\(label) \(tag): the code block's size")
                XCTAssertEqual(quoted.0.bounds.minY - quoted.1.bounds.minY, block.0.bounds.minY - block.1.bounds.minY,
                               accuracy: 0.01, "\(label) \(tag): the code block's line pitch")
            }
        }
    }

    /// A quote's code block (1.17) taller than a page is cut between its
    /// lines as a code block is: every line printed once and in order, the
    /// pages' text holding each once — the standard look and a dark theme.
    func testAQuotesCodeBlockTallerThanAPageIsCutBetweenItsLines() async throws {
        let nord = ExportOptions.documentTheme(MarkdownTheme.theme(named: ThemeName.nord, colorScheme: .dark))
        let lines = words("qk", 140)
        let markdown = "> A quote with a long listing:\n>\n> ```swift\n"
            + lines.map { "> let \($0) = \"s\" + 1" }.joined(separator: "\n") + "\n> ```\n> After the listing.\n"
        for (label, options) in [("standard", ExportOptions.standard()), ("Nord", nord)] {
            let pdf = try await exported(markdown, options: options)
            XCTAssertGreaterThan(pdf.pageCount, 1, label)
            assertTextHoldsEachOnce("\(label) quoted code", pdf, groups: [lines])
            let printed = try printedPages(in: pdf, words: lines)
            XCTAssertEqual(lines.filter { printed[$0]?.count != 1 }, [], "\(label): every code line printed once")
            let pages = lines.compactMap { printed[$0]?.first }
            XCTAssertEqual(pages, pages.sorted(), "\(label): in order")
            XCTAssertGreaterThan(Set(pages).count, 1, "\(label): over pages")
        }
    }

    /// A quote taller than a page with a short code block, moved line by
    /// line across the page's end: the page ends before the box, between
    /// two of its lines or after it, every line printed once — and no page
    /// holds a strip of the box without a line of it (the box's fill read
    /// in a dark theme, against the page's ground, beside its short lines).
    func testAShortQuotedCodeBlockAtAPageEndLeavesNoStripOfItsBox() async throws {
        let nord = ExportOptions.documentTheme(MarkdownTheme.theme(named: ThemeName.nord, colorScheme: .dark))
        let box = words("qb", 3)
        let paragraphs = words("qp", 30)
        var boxRowsSeen = 0
        for shift in 0..<12 {
            var lines = ["> A quote taller than a page, short lines only.", ">"]
            if shift > 0 { lines += (1..<shift).map { "> Shift \($0).\\" } + ["> Shift \(shift).", ">"] }
            for (index, word) in paragraphs.enumerated() {
                lines += ["> Paragraph \(word) is short,\\", "> on two lines.", ">"]
                if index == 7 { lines += ["> ```sh"] + box.map { "> echo \($0)" } + ["> ```", ">"] }
            }
            let markdown = lines.joined(separator: "\n") + "\n> The end.\n"
            for (label, options) in [("standard", ExportOptions.standard()), ("Nord", nord)] {
                let at = "\(label), shift \(shift)"
                let pdf = try await exported(markdown, options: options)
                XCTAssertGreaterThan(pdf.pageCount, 1, at)
                assertTextHoldsEachOnce(at, pdf, groups: [box, paragraphs])
                let printed = try printedPages(in: pdf, words: box)
                XCTAssertEqual(box.filter { printed[$0]?.count != 1 }, [], "\(at): every code line printed once")
                guard label == "Nord" else { continue }
                // Where on each page the box's fill is: a column inside the
                // box, right of its lines and of every paragraph line.
                for index in 0..<pdf.pageCount {
                    let page = try Grey(pdf, page: index)
                    let ground = Int(page.bytes[8 * page.width + 8])
                    let column = Int(560 * Grey.scale)
                    var strips: [(bottom: CGFloat, top: CGFloat)] = []
                    for row in 0..<page.height
                    where abs(Int(page.bytes[(page.height - 1 - row) * page.width + column]) - ground) > 4 {
                        let y = CGFloat(row) / Grey.scale
                        if let last = strips.last, y - last.top <= 1 {
                            strips[strips.count - 1].top = y
                        } else {
                            strips.append((y, y))
                        }
                    }
                    let lineBounds = box.flatMap { word in
                        pdf.findString(word, withOptions: []).compactMap { selection -> CGRect? in
                            guard let found = selection.pages.first, pdf.index(for: found) == index else { return nil }
                            return selection.bounds(for: found)
                        }
                    }
                    for strip in strips {
                        boxRowsSeen += 1
                        XCTAssertTrue(lineBounds.contains { $0.midY >= strip.bottom && $0.midY <= strip.top },
                                      "\(at), page \(index + 1): a strip of the box (\(strip)) without a line of it")
                    }
                }
            }
        }
        XCTAssertGreaterThan(boxRowsSeen, 0, "the box's fill is read")
    }

    /// A page drawn in grey at `scale` pixels per point (US Letter).
    private struct Grey {
        static let scale: CGFloat = 4
        let bytes: [UInt8], width: Int, height: Int
        init(_ pdf: PDFDocument, page index: Int) throws {
            let page = try XCTUnwrap(pdf.page(at: index))
            width = Int(612 * Self.scale); height = Int(792 * Self.scale)
            let context = try XCTUnwrap(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                                  bytesPerRow: width, space: CGColorSpaceCreateDeviceGray(),
                                                  bitmapInfo: CGImageAlphaInfo.none.rawValue))
            context.setFillColor(gray: 1, alpha: 1)
            context.fill(CGRect(x: 0, y: 0, width: width, height: height))
            context.scaleBy(x: Self.scale, y: Self.scale)
            page.draw(with: .mediaBox, to: context)
            bytes = Array(UnsafeBufferPointer(start: try XCTUnwrap(context.data).assumingMemoryBound(to: UInt8.self),
                                              count: width * height))
        }
    }

    /// One table row taller than a page: all its cells are cut at one gap
    /// between lines that each of them has — cells of different lengths.
    func testATableRowTallerThanAPageIsCutBetweenLinesOfEveryCell() async throws {
        let markdown = "| A | B |\n|---|---|\n| before | row |\n| " + words("rg", 700).joined(separator: " ")
            + " | " + words("sy", 250).joined(separator: " ") + " |\n| after | row |"
        let all = words("rg", 700) + words("sy", 250)
        let pdf = try await exported(markdown)
        let printed = try printedPages(in: pdf, words: all)
        assertTextHoldsEachOnce("tall row", pdf, groups: [words("rg", 700), words("sy", 250)])
        XCTAssertGreaterThan(Set(printed.values.flatMap { $0 }).count, 1)
        XCTAssertEqual(all.filter { printed[$0] == nil }, [], "lost")
        XCTAssertEqual(all.filter { (printed[$0]?.count ?? 0) > 1 }, [], "printed on two pages")
    }

    /// E of the rev-t8 review: a row taller than a page prints its cells
    /// from the top, so their lines share the gaps between them and the row
    /// is cut between lines of every cell — whatever their line counts
    /// (centred, two cells whose counts differ by an odd number sat half a
    /// line apart, shared no gap, and three of four pages ended through the
    /// lines of both), and with one cell in another font (a code span).
    /// Every word printed once and in the pages' text once.
    func testATallRowsCellsShareTheirGapsWhateverTheirLineCounts() async throws {
        let mixed = "`" + words("xb", 520).joined(separator: " ") + "`"
        for (label, other, count) in [("600/600", words("xb", 600).joined(separator: " "), 600),
                                      ("600/575", words("xb", 575).joined(separator: " "), 575),
                                      ("600/560", words("xb", 560).joined(separator: " "), 560),
                                      ("600/597", words("xb", 597).joined(separator: " "), 597),
                                      ("600/code span", mixed, 520)] {
            let markdown = "| A | B |\n|---|---|\n| " + words("xa", 600).joined(separator: " ") + " | " + other + " |"
            let groups = [words("xa", 600), words("xb", count)]
            let pdf = try await exported(markdown)
            let printed = try printedPages(in: pdf, words: groups.flatMap { $0 })
            assertTextHoldsEachOnce(label, pdf, groups: groups)
            XCTAssertGreaterThan(Set(printed.values.flatMap { $0 }).count, 2, "\(label): over pages")
            let all = groups.flatMap { $0 }
            XCTAssertEqual(all.filter { printed[$0] == nil }, [], "\(label): lost")
            XCTAssertEqual(all.filter { (printed[$0]?.count ?? 0) > 1 }.prefix(4), [],
                           "\(label): printed on two pages")
        }
    }

    /// K of the rev-t8 delta review: a formula's taller line in one cell
    /// puts the cells out of phase (their clean gaps far apart) and costs
    /// no page: the table takes as many pages as without the formula (a
    /// clean cut taken anywhere ended page 1 at 274 pt instead of 699, a
    /// page more), and no word's ink is cut.
    func testAFormulaInATallRowsCellCostsNoPage() async throws {
        let formula = "$\\frac{\\frac{a}{b}}{c}$"
        for (after, count) in [(60, 600), (200, 600), (120, 618)] {
            let plain = words("xa", count), other = words("xb", count).joined(separator: " ")
            func table(_ cell: [String]) -> String {
                "| A | B |\n|---|---|\n| " + cell.joined(separator: " ") + " | " + other + " |"
            }
            var withFormula = plain
            withFormula.insert(formula, at: after)
            let label = "formula after word \(after), \(count)/\(count)"
            let pdf = try await exported(table(withFormula))
            let without = try await exported(table(plain))
            XCTAssertEqual(pdf.pageCount, without.pageCount, "\(label): no page more")
            let all = plain + words("xb", count)
            let printed = try printedPages(in: pdf, words: all)
            XCTAssertEqual(all.filter { printed[$0] == nil }, [], "\(label): lost")
            XCTAssertEqual(all.filter { (printed[$0]?.count ?? 0) > 1 }.prefix(4), [], "\(label): printed on two pages")
        }
    }

    /// L of the rev-t8 delta review: under a header band of more than half
    /// a page (not repeated) the first row still sits under that band, so a
    /// first row taller than the room left there is cut between its lines —
    /// measured against the whole page, its page ended through them (four
    /// words in both pages' text). Every word of the row printed once and in
    /// the pages' text once.
    func testAFirstRowUnderAHeaderOfHalfAPageIsCutBetweenItsLines() async throws {
        let rows = (0..<40).map { "| s\($0) | t\($0) |" }.joined(separator: "\n")
        let markdown = "| " + words("hd", 140).joined(separator: " ") + " | B |\n|---|---|\n| "
            + words("fr", 150).joined(separator: " ") + " | short |\n" + rows
        let pdf = try await exported(markdown)
        let row = words("fr", 150)
        let printed = try printedPages(in: pdf, words: row)
        assertTextHoldsEachOnce("first row", pdf, groups: [row])
        XCTAssertGreaterThan(Set(printed.values.flatMap { $0 }).count, 1, "the first row runs onto the next page")
        XCTAssertEqual(row.filter { printed[$0] == nil }, [], "lost")
        XCTAssertEqual(row.filter { (printed[$0]?.count ?? 0) > 1 }, [], "printed on two pages")
    }

    /// M of the rev-t8 delta review: under a header band taller than a page
    /// (its own lines cut where the page ends: N2, recorded) a slice that
    /// starts in the band is drawn as the whole table — with its tall row's
    /// cells from the top, as the row's cuts were read: centred there, the
    /// short cell's first lines were on no page. Every word of the row
    /// printed once and in the pages' text once.
    func testATallRowUnderAHeaderTallerThanAPageIsDrawnAsItWasCut() async throws {
        let markdown = "| " + words("hd", 200).joined(separator: " ") + " | B |\n|---|---|\n| "
            + words("ra", 1200).joined(separator: " ") + " | " + words("rb", 300).joined(separator: " ") + " |"
        let pdf = try await exported(markdown)
        let groups = [words("ra", 1200), words("rb", 300)]
        let printed = try printedPages(in: pdf, words: groups.flatMap { $0 })
        assertTextHoldsEachOnce("tall row", pdf, groups: groups)
        let all = groups.flatMap { $0 }
        XCTAssertEqual(all.filter { printed[$0] == nil }.prefix(4), [], "lost")
        XCTAssertEqual(all.filter { (printed[$0]?.count ?? 0) > 1 }.prefix(4), [], "printed on two pages")
    }

    /// G of the rev-t8 review: a page that continues a row between its
    /// lines draws the rule under the repeated header band and keeps the
    /// row's air (`PrintedGrid.rowVerticalPadding`) between that rule and
    /// the first line's ink, as a page that continues a table at a row cut
    /// does — before, no rule, the line 1.6 pt under the band. Read in
    /// the empty column (the short cell printed on the first page), the
    /// rule is the line darker than the grounds on both sides of it.
    func testAContinuedRowKeepsTheRuleAndTheAirUnderItsHeader() async throws {
        let pdf = try await exported("| Hcolq | Hbodq |\n|---|---|\n| " + words("rg", 900).joined(separator: " ")
                                     + " | short |")
        XCTAssertGreaterThan(pdf.pageCount, 2)
        let scale = 4, width = 612 * scale, height = 792 * scale
        for index in 1..<(pdf.pageCount) {
            let page = try XCTUnwrap(pdf.page(at: index))
            let context = try XCTUnwrap(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                                  bytesPerRow: width, space: CGColorSpaceCreateDeviceGray(),
                                                  bitmapInfo: CGImageAlphaInfo.none.rawValue))
            context.setFillColor(gray: 1, alpha: 1)
            context.fill(CGRect(x: 0, y: 0, width: width, height: height))
            context.scaleBy(x: CGFloat(scale), y: CGFloat(scale))
            page.draw(with: .mediaBox, to: context)
            let bytes = try XCTUnwrap(context.data).assumingMemoryBound(to: UInt8.self)
            func gray(_ x: Int, _ y: Int) -> Int { Int(bytes[y * width + x]) }
            let text = page.string ?? ""
            let header = try XCTUnwrap(page.selection(for: (text as NSString).range(of: "Hcolq"))).bounds(for: page)
            // Rows of pixels from the header word's foot down: the band's
            // ground, then the rule, then the row's ground, then ink.
            let margin = Int(PDFExportManager.margin), column = Int(PDFExportManager.contentWidth)
            let emptyColumn = (margin + column * 3 / 4) * scale, textColumn = (margin + 10) * scale
            let start = (792 - Int(header.minY) + 2) * scale
            let band = gray(emptyColumn, start)
            guard let rule = (start..<(start + 40 * scale)).first(where: { gray(emptyColumn, $0) < band - 4 }) else {
                XCTFail("page \(index + 1): no rule under the header band")
                continue
            }
            let ruleEnd = try XCTUnwrap((rule..<(rule + 8 * scale)).first { gray(emptyColumn, $0) > gray(emptyColumn, rule) + 4 })
            XCTAssertLessThanOrEqual(ruleEnd - rule, 2 * scale, "page \(index + 1): a rule, not a band")
            let ink = try XCTUnwrap((ruleEnd..<(ruleEnd + 40 * scale)).first { y in
                (textColumn..<(textColumn + 120 * scale)).contains { gray($0, y) < 128 }
            }, "page \(index + 1): the row's first line")
            XCTAssertGreaterThanOrEqual(CGFloat(ink - ruleEnd) / CGFloat(scale),
                                        PrintedGrid<Text>.rowVerticalPadding - 0.5,
                                        "page \(index + 1): the row's air above its first line")
            // The air is the row's: the table's side line runs through it.
            let side = margin * scale + 1
            XCTAssertEqual((ruleEnd..<ink).filter { gray(side, $0) > 250 }, [],
                           "page \(index + 1): the table's side line through the air")
        }
    }

    /// A row taller than a page continues under its table's header on every
    /// page it runs onto (R4 of the rev-t8 review: drawing that header could
    /// be dropped unseen): each page of the row starts with the header band,
    /// printed and in the page's text once.
    func testATallRowContinuesUnderItsHeaderOnEveryPage() async throws {
        let markdown = "| Hcolq | Hbodq |\n|---|---|\n| before | row |\n| " + words("rg", 900).joined(separator: " ")
            + " | " + words("sy", 300).joined(separator: " ") + " |\n| after | row |"
        let pdf = try await exported(markdown)
        let rowPages = Set(try printedPages(in: pdf, words: words("rg", 900)).values.flatMap { $0 })
        XCTAssertGreaterThan(rowPages.count, 2, "the row runs over pages")
        // V4 for rows: it starts on the page of the rows before it — that page
        // held the header and one short row before.
        XCTAssertEqual(rowPages.min(), 0, "the tall row starts below the row before it")
        let headers = try printedPages(in: pdf, words: ["Hcolq", "Hbodq"])
        for header in ["Hcolq", "Hbodq"] {
            XCTAssertTrue(rowPages.isSubset(of: Set(headers[header] ?? [])),
                          "\(header) printed on every page of the row: \(headers[header] ?? []) vs \(rowPages.sorted())")
        }
        for page in rowPages.sorted() {
            let text = pdf.page(at: page)?.string ?? ""
            XCTAssertEqual(text.components(separatedBy: "Hcolq").count - 1, 1, "page \(page + 1): the header once")
            // At the page's top: above the row's first word there.
            let header = try XCTUnwrap(pdf.page(at: page)?.selection(for: (text as NSString).range(of: "Hcolq")))
            let first = try XCTUnwrap(words("rg", 900).lazy.compactMap { word -> PDFSelection? in
                let range = (text as NSString).range(of: word)
                return range.location == NSNotFound ? nil : pdf.page(at: page)?.selection(for: range)
            }.first)
            let pdfPage = try XCTUnwrap(pdf.page(at: page))
            XCTAssertGreaterThan(header.bounds(for: pdfPage).minY, first.bounds(for: pdfPage).maxY,
                                 "page \(page + 1): the header above the row")
        }
    }

    /// A `<br>` breaks a cell's line in print as on screen (T5n, B2), and
    /// the rows it makes taller are measured as they print: in a table
    /// broken between rows, a cell with two breaks prints every word, once;
    /// a row made taller than a page by its breaks is cut between them.
    /// The pages' text holds each word once, in order.
    func testACellWithTwoBreaksPrintsEveryWord() async throws {
        var broken: [String] = []
        let rows = (0..<120).map { index -> String in
            let three = (0..<3).map { String(format: "bg%04d", index * 3 + $0) }
            broken += three
            return "| r\(index) | " + three.joined(separator: "<br>") + " |"
        }
        let pdf = try await exported("| A | B |\n|---|---|\n" + rows.joined(separator: "\n"))
        let printed = try printedPages(in: pdf, words: broken)
        XCTAssertGreaterThan(Set(printed.values.flatMap { $0 }).count, 1, "over pages")
        XCTAssertEqual(broken.filter { printed[$0]?.count != 1 }, [], "every word once, between rows")
        assertTextHoldsEachOnce("rows of breaks", pdf, groups: [broken])
        // Each break is a line: a cell's three words stand one under another.
        let tops = try broken.prefix(3).map { word -> CGFloat in
            let found = try XCTUnwrap(pdf.findString(word, withOptions: []).first, word)
            let page = try XCTUnwrap(found.pages.first)
            return found.bounds(for: page).midY
        }
        XCTAssertTrue(tops[0] > tops[1] + 5 && tops[1] > tops[2] + 5, "one line per break: \(tops)")
        let lines = words("hy", 90)
        let tall = try await exported("| A | B |\n|---|---|\n| before | row |\n| " + lines.joined(separator: "<br>")
                                      + " | short |\n| after | row |")
        let cut = try printedPages(in: tall, words: lines)
        XCTAssertGreaterThan(Set(cut.values.flatMap { $0 }).count, 1, "the row is taller than a page")
        XCTAssertEqual(lines.filter { cut[$0]?.count != 1 }, [], "every line once, the row cut between them")
        assertTextHoldsEachOnce("a row of breaks", tall, groups: [lines])
    }

    /// The gaps no ink crosses: glyphs side by side (a table row's cells, a
    /// taller line beside a line) are one run of ink, no gap between them; a
    /// picture is ink as a glyph is (an emoji, a formula's image: CoreText
    /// draws an emoji as a picture, never as a glyph PDFKit can box): a
    /// picture across a gap between lines of text leaves only the text's
    /// cut there, not clean. No ink at all: no cut.
    func testCutsAreTheGapsNoInkCrosses() {
        // PDF space, a block 100 tall; from the top: glyphs at 3-15, 20-32,
        // one beside them at 30-48, then 58-78.
        func box(_ top: CGFloat, _ bottom: CGFloat, x: CGFloat = 0) -> CGRect {
            CGRect(x: x, y: 100 - bottom, width: 10, height: bottom - top)
        }
        let glyphs = [box(3, 15), box(20, 32), box(30, 48, x: 60), box(58, 78)]
        XCTAssertEqual(PrintedLineCuts.cuts(glyphs: glyphs, pictures: [], height: 100),
                       [PrintRhythm.LineCut(end: 17.5, start: 17.5, isClean: true),
                        PrintRhythm.LineCut(end: 53, start: 53, isClean: true)])
        // A picture across the first gap (an emoji taller than its line):
        // the text's gap is still a cut, in its middle, not clean.
        XCTAssertEqual(PrintedLineCuts.cuts(glyphs: glyphs, pictures: [box(13, 22, x: 200)], height: 100),
                       [PrintRhythm.LineCut(end: 17.5, start: 17.5, isClean: false),
                        PrintRhythm.LineCut(end: 53, start: 53, isClean: true)])
        // A picture in part of the gap: the cut in the part it leaves free.
        let part = PrintedLineCuts.cuts(glyphs: glyphs, pictures: [box(14, 16.5, x: 200)], height: 100)
        XCTAssertEqual(part.count, 2)
        XCTAssertEqual(part.first?.isClean, true)
        XCTAssertGreaterThanOrEqual(part.first?.end ?? 0, 16.5, "below the picture")
        XCTAssertLessThanOrEqual(part.first?.start ?? 99, 20, "above the next line")
        // A picture below the third run: the cut moves below it.
        let below = PrintedLineCuts.cuts(glyphs: glyphs, pictures: [box(46, 51, x: 200)], height: 100)
        XCTAssertEqual(below.count, 2)
        XCTAssertGreaterThanOrEqual(below.last?.end ?? 0, 51, "the picture whole above the cut")
        XCTAssertEqual(PrintedLineCuts.cuts(glyphs: [], pictures: [], height: 100), [])
        XCTAssertEqual(PrintedLineCuts.cuts(glyphs: [CGRect(x: 0, y: 50, width: 0, height: 10), box(3, 15)],
                                            pictures: [], height: 100), [], "an empty box is no ink")
    }

    /// The cut's edges keep every line `textReach` away from the page that
    /// does not draw it, at the sizes print uses and beyond, every cut of the
    /// block: the strip between `end` and `start` holds no ink, the lower
    /// line's ink starts at least PDFKit's reach below `end`, the upper
    /// line's ends at least that above `start` — so PDFKit, which reads a
    /// line into a page's text when the clip comes within its reach of a
    /// glyph, reads each line into one page. The reach is the one measured
    /// with PDFKit on macOS 27.2 for light ink (the larger; `textReach`'s
    /// figures), written here, never computed by the code under test. Read
    /// from the INK, the block drawn
    /// whole at 4 px per point, never from PDFKit's text of clipped pages:
    /// that pinned one OS's PDFKit while CI runs another (H of the rev-t8
    /// review). (At 40 pt the system font's line boxes overlap; print draws
    /// nothing that large in a block that can be taller than a page.)
    @MainActor
    func testACutKeepsEachLineOutOfTheOtherPagesTextAtEverySize() throws {
        let scale = 4
        let measuredReach: [CGFloat: CGFloat] = [9: 1.3, 11: 1.35, 12: 1.4, 14: 1.45, 16: 1.55, 20: 1.6, 28: 1.6]
        for (type, measured) in measuredReach.sorted(by: { $0.key < $1.key }) {
            let view = Text(words("lpg", 60).joined(separator: " ")).font(.system(size: type)).foregroundColor(.black)
                .frame(width: 300).fixedSize(horizontal: false, vertical: true)
            var cuts: [PrintRhythm.LineCut] = []
            var inkRows: [Bool] = []
            ImageRenderer(content: view).render { size, draw in
                cuts = PrintedLineCuts.cuts(drawing: draw, size: size)
                let width = Int(size.width) * scale, height = Int(size.height.rounded(.up)) * scale
                guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                              bytesPerRow: width, space: CGColorSpaceCreateDeviceGray(),
                                              bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return }
                context.setFillColor(gray: 1, alpha: 1)
                context.fill(CGRect(x: 0, y: 0, width: width, height: height))
                // The block's top at the bitmap's top (rows run top down).
                context.translateBy(x: 0, y: CGFloat(height) - size.height * CGFloat(scale))
                context.scaleBy(x: CGFloat(scale), y: CGFloat(scale))
                draw(context)
                guard let data = context.data?.assumingMemoryBound(to: UInt8.self) else { return }
                inkRows = (0..<height).map { row in (0..<width).contains { data[row * width + $0] < 250 } }
            }
            let clean = cuts.filter(\.isClean)
            XCTAssertGreaterThan(clean.count, 3, "\(type) pt: clean cuts between the lines")
            XCTAssertFalse(inkRows.isEmpty, "\(type) pt: drawn")
            // Less a pixel of the raster.
            let reach = measured - 1 / CGFloat(scale)
            func row(_ y: CGFloat) -> Int { Int((y * CGFloat(scale)).rounded()) }
            for cut in clean {
                let strip = row(cut.end)..<max(row(cut.end), row(cut.start))
                XCTAssertFalse(strip.contains { inkRows[$0] }, "\(type) pt, cut at \(cut.end): no ink in the strip")
                guard let below = (row(cut.end)..<inkRows.count).first(where: { inkRows[$0] }),
                      let above = (0..<row(cut.start)).last(where: { inkRows[$0] }) else {
                    XCTFail("\(type) pt, cut at \(cut.end): ink on both sides")
                    continue
                }
                XCTAssertGreaterThanOrEqual(CGFloat(below) / CGFloat(scale) - cut.end, reach,
                                            "\(type) pt, cut at \(cut.end): the lower line out of the upper page")
                XCTAssertGreaterThanOrEqual(cut.start - CGFloat(above + 1) / CGFloat(scale), reach,
                                            "\(type) pt, cut at \(cut.end): the upper line out of the lower page")
            }
        }
    }

    /// Body text's lines nearly touch (14 pt: 0.5 pt between their boxes,
    /// and in most other fonts the boxes overlap) while their glyphs leave
    /// about 4 pt: the page above ends at least `textReach` above the lower
    /// line's glyphs, the page below starts at least `textReach` below the
    /// upper line's, neither edge in a glyph. Glyphs closer than that (an
    /// accented capital under a descender): the gap's middle, not clean. The
    /// reach is the line's, from its tallest glyph.
    func testACutKeepsEachLineInTheTextOfItsOwnPage() throws {
        // From the top of a block 100 tall: glyphs 3.4-16 and 20.4-33.
        func box(_ top: CGFloat, _ bottom: CGFloat) -> CGRect {
            CGRect(x: 0, y: 100 - bottom, width: 50, height: bottom - top)
        }
        let reach = PrintedLineCuts.textReach(lineHeight: PrintedLineCuts.lineHeightPerTallestGlyph * 12.6)
        XCTAssertGreaterThanOrEqual(reach, PrintedLineCuts.textReach(lineHeight: 16.5),
                                    "at least the reach of the line's box (14 pt body text: 16.5)")
        let cut = try XCTUnwrap(PrintedLineCuts.cuts(glyphs: [box(3.4, 16), box(20.4, 33)], pictures: [],
                                                     height: 100).first)
        XCTAssertTrue(cut.isClean)
        XCTAssertGreaterThanOrEqual(cut.end, 16, "the upper line's glyphs whole above the cut")
        XCTAssertLessThanOrEqual(cut.end, 20.4 - reach, "the lower line out of the upper page's text")
        XCTAssertGreaterThanOrEqual(cut.start, 16 + reach, "the upper line out of the lower page's text")
        XCTAssertLessThanOrEqual(cut.start, 20.4, "the lower line's glyphs whole below the cut")
        let close = PrintedLineCuts.cuts(glyphs: [box(3.4, 16), box(17.1, 33)], pictures: [], height: 100)
        XCTAssertEqual(close.count, 1)
        XCTAssertEqual(close.first?.isClean, false)
        XCTAssertEqual(close.first?.end ?? 0, 16.55, accuracy: 0.001, "the gap's middle")
        XCTAssertEqual(close.first?.start ?? 0, 16.55, accuracy: 0.001)
        // A narrow gap ([2.4, 4.4] apart: under twice the reach): a strip
        // between the edges, each `reach` from the other side's ink.
        let narrow = try XCTUnwrap(PrintedLineCuts.cuts(glyphs: [box(3.4, 16), box(18.9, 31.5)], pictures: [],
                                                        height: 100).first)
        XCTAssertTrue(narrow.isClean)
        XCTAssertEqual(narrow.end, 18.9 - reach, accuracy: 0.001)
        XCTAssertEqual(narrow.start, 16 + reach, accuracy: 0.001)
        // Two lines of x-height letters only (a shorter tallest glyph: 7 pt,
        // a reach of 1.48) 1.6 pt apart keep the reach of the block's typical
        // line (1.71): not clean.
        let short = PrintedLineCuts.cuts(glyphs: [box(3.4, 16), box(20.4, 33), box(37.4, 50), box(55, 62),
                                                  box(63.6, 70.6)], pictures: [], height: 100)
        XCTAssertEqual(short.last?.isClean, false)
        XCTAssertEqual(short.last?.end ?? 0, 62.8, accuracy: 0.001)
    }

    /// E of the rev-t8 review: a table whose rows are cut between their
    /// lines (`prefersCleanLineCuts`) ends a page at the last CLEAN line cut
    /// that fits within `minimumStartHere` of the room's end — two cells in
    /// different fonts share a clean gap only now and then, and a narrow gap
    /// between them puts a line in the text of both pages. A clean cut
    /// higher up is not taken (K of the delta review: page 1 of a table
    /// ended at 274 pt instead of 699, a page more): the last gap, as a
    /// block of text keeps, clean or not.
    func testATablesRowEndsAPageAtACleanCutWhenOneFits() {
        let cuts = [PrintRhythm.LineCut(end: 300, start: 302, isClean: true),
                    PrintRhythm.LineCut(end: 640, start: 642, isClean: true),
                    PrintRhythm.LineCut(end: 680, start: 680, isClean: false),
                    PrintRhythm.LineCut(end: 900, start: 902, isClean: true),
                    PrintRhythm.LineCut(end: 1300, start: 1300, isClean: false)]
        var row = PrintRhythm.Block(height: 2500, spacingAbove: 0, keepsWithNext: false)
        row.lineCuts = cuts
        XCTAssertEqual(PrintRhythm.paginate([row], pageHeight: 700).map(\.height).first, 680, "text: the last gap")
        row.prefersCleanLineCuts = true
        let slices = PrintRhythm.paginate([row], pageHeight: 700)
        XCTAssertEqual(slices.first?.height, 640, "a table's row: the clean cut 60 pt above the room's end")
        XCTAssertEqual(slices.dropFirst().first?.offset, 642)
        XCTAssertEqual(slices.dropFirst().first?.height, 1300 - 642,
                       "the clean cut 440 pt above the room's end is not taken: the last gap")
    }

    /// Pagination: a block of text ends each slice at the last gap that
    /// fits and resumes right there; a table keeps its row cuts and cuts a
    /// row only where no row cut fits; with no gap at all, the room's end.
    func testSlicesEndAtTheLastLineThatFits() {
        let gaps = stride(from: CGFloat(17), to: 2000, by: 17).map {
            PrintRhythm.LineCut(end: $0, start: $0 + 1.5, isClean: true)
        }
        var text = PrintRhythm.Block(height: 2000, spacingAbove: 0, keepsWithNext: false)
        text.lineCuts = gaps
        let slices = PrintRhythm.paginate([text], pageHeight: 700)
        XCTAssertEqual(slices.first?.height, 697)
        for (slice, next) in zip(slices, slices.dropFirst()) {
            let cut = gaps.first { $0.end == slice.offset + slice.height }
            XCTAssertNotNil(cut, "ends at a gap")
            XCTAssertEqual(next.offset, cut?.start, "the next starts at the cut's start, the strip drawn nowhere")
        }
        XCTAssertEqual(slices.last.map { $0.offset + $0.height }, 2000)
        // The strip between a cut's edges moves the next room down with it:
        // every slice ends at the same gap as with single-edge cuts or a
        // later one, never a page more.
        var single = text
        single.lineCuts = gaps.map { PrintRhythm.LineCut(end: $0.end, start: $0.end, isClean: true) }
        let plainSlices = PrintRhythm.paginate([single], pageHeight: 700)
        XCTAssertLessThanOrEqual(slices.count, plainSlices.count)
        for (stripped, plain) in zip(slices, plainSlices) {
            XCTAssertGreaterThanOrEqual(stripped.offset + stripped.height, plain.offset + plain.height)
        }
        // A cut that is not clean is still the cut: the last gap that fits.
        var mixed = PrintRhythm.Block(height: 2000, spacingAbove: 0, keepsWithNext: false)
        mixed.lineCuts = [PrintRhythm.LineCut(end: 650, start: 651.6, isClean: true),
                          PrintRhythm.LineCut(end: 690, start: 690, isClean: false)]
        XCTAssertEqual(PrintRhythm.paginate([mixed], pageHeight: 700).first?.height, 690)

        var table = PrintRhythm.Block(height: 1900, spacingAbove: 0, keepsWithNext: false,
                                      cuts: [100, 200, 1700], cutOverlap: 1, repeatedHead: 30)
        table.lineCuts = stride(from: CGFloat(217), to: 1700, by: 17).map {
            PrintRhythm.LineCut(end: $0, start: $0, isClean: true)
        }
        let tableSlices = PrintRhythm.paginate([table], pageHeight: 700)
        // The row after the last row cut that fits is taller than a page:
        // it starts on this page, at its last line cut that fits (V4 for
        // rows), not at the row cut with 500 pt empty under it.
        XCTAssertEqual(tableSlices[0].height, 693, "into the tall row, at a gap between its lines")
        XCTAssertEqual(tableSlices[1].offset, 693, "resumes there, no overlap")
        let inRow = tableSlices[1].offset + tableSlices[1].height
        XCTAssertTrue(table.lineCuts.contains { $0.end == inRow }, "inside the tall row: a gap between its lines")
        XCTAssertEqual(tableSlices[2].offset, inRow, "resumes there, no overlap")
        // A row that fits a page is never cut: rows of 100 and 300 without
        // line cuts end at their row cuts.
        var short = PrintRhythm.Block(height: 900, spacingAbove: 0, keepsWithNext: false,
                                      cuts: [100, 400, 600], cutOverlap: 1, repeatedHead: 30)
        short.lineCuts = []
        XCTAssertEqual(PrintRhythm.paginate([short], pageHeight: 700).first?.height, 600, "the row cut")

        let plain = PrintRhythm.Block(height: 1500, spacingAbove: 0, keepsWithNext: false)
        XCTAssertEqual(PrintRhythm.paginate([plain], pageHeight: 700).first?.height, 700, "no gaps: the room's end")
    }
}
