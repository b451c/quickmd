import XCTest
import SwiftUI
import AppKit
import PDFKit
import Accelerate

/// K1: no printed view clips a shape over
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
/// block's words are found among the others. The same views at every leading
/// offset, each in its role's ink, are `PrintedViewInkTests` (the "K1" rows
/// are the proven inputs below).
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

        /// The word's ground: the median of the pixels on a ring 1.5 pt around
        /// it; its ink: the pixel inside farthest from that ground. One walk
        /// over the bytes, no array per pixel (the tests run unoptimized:
        /// building three-element arrays per pixel was most of their time).
        func ink(in rect: CGRect) -> (ink: [Int], contrast: Double) {
            func columns(_ r: CGRect) -> ClosedRange<Int> { Int(r.minX * Self.scale)...Int(r.maxX * Self.scale) }
            func rows(_ r: CGRect) -> ClosedRange<Int> {
                Int((pageHeight - r.maxY) * Self.scale)...Int((pageHeight - r.minY) * Self.scale)
            }
            let (width, height) = (self.width, self.height)
            return bytes.withUnsafeBufferPointer { pixels in
                func index(_ column: Int, _ row: Int) -> Int {
                    (min(max(row, 0), height - 1) * width + min(max(column, 0), width - 1)) * 4
                }
                let ring = rect.insetBy(dx: -1.5, dy: -1.5)
                let (ringColumns, ringRows) = (columns(ring), rows(ring))
                var ground: [Int] = []
                ground.reserveCapacity(2 * (ringColumns.count + ringRows.count))
                for column in ringColumns {
                    ground.append(index(column, ringRows.lowerBound))
                    ground.append(index(column, ringRows.upperBound))
                }
                for row in ringRows {
                    ground.append(index(ringColumns.lowerBound, row))
                    ground.append(index(ringColumns.upperBound, row))
                }
                let median = (0..<3).map { channel in ground.map { Int(pixels[$0 + channel]) }.sorted()[ground.count / 2] }
                var best = -1, farthest = 0
                for row in rows(rect) {
                    for column in columns(rect) {
                        let at = index(column, row)
                        let r = Int(pixels[at]) - median[0], g = Int(pixels[at + 1]) - median[1]
                        let b = Int(pixels[at + 2]) - median[2]
                        let squared = r * r + g * g + b * b
                        if squared > farthest { (best, farthest) = (at, squared) }
                    }
                }
                guard best >= 0 else { return (median, 0) }
                return ([Int(pixels[best]), Int(pixels[best + 1]), Int(pixels[best + 2])], sqrt(Double(farthest)))
            }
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
    }

    /// (c) A code line longer than the column: its wrapped part in the code
    /// colour — it printed in the label grey (one long line at the margin)
    /// or in the block's ground (a 60-word fence under `1. a` / `1. b`).
    /// Since 1.17 a fence with a language prints its tokens in their roles'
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

    // MARK: - The clip check (v1.16.0 lost these in its default PDF)

    /// The clip check — v1.16.0 printed a table's wrapped cell BLANK
    /// in the default look (the clip layer around wrapped text, as for
    /// quotes) and the scan of every clipped print view found the grid table,
    /// the front-matter table, the quote box, the alerts and the code block
    /// at risk — its fixture exported in the standard look and Auto light:
    /// every word printed, in the ink of its block's first word. Each of its
    /// views at every offset: `PrintedViewInkTests` (one row each).
    func testTheClipCheckFixtureKeepsItsTextInBothLooks() async throws {
        let looks: [(String, ExportOptions)] = [
            ("standard", .standard()),
            ("Auto light", .documentTheme(MarkdownTheme.theme(named: ThemeName.auto, colorScheme: .light))),
        ]
        for (_, options) in looks {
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

    // MARK: - The rule, by scan

    /// A clip that shapes a ground or a line only, never a view that holds
    /// text: its file, its source exactly as it reads (comments left out),
    /// how often, and why it is allowed.
    private struct AllowedClip {
        let file: String
        let source: String
        var count = 1
        let reason: String
    }

    /// The clips print may keep. A new clip in a print view fails
    /// `testNoPrintedViewClipsAShapeOverText` until it is checked and listed
    /// here with its reason.
    private static let allowedClips: [AllowedClip] = [
        AllowedClip(file: "MarkdownExport.swift",
                    source: """
                    .background {
                                ZStack(alignment: .leading) {
                                    Rectangle().fill(accent.opacity(BlockLayout.Alert.tintOpacity))
                                    Rectangle().fill(accent).frame(width: 3)
                                }
                                .clipShape(RoundedRectangle(cornerRadius: 4))
                            }
                    """,
                    reason: "the alert's tint and bar, its whole `.background`: a ground, the text is not under it"),
        AllowedClip(file: "PrintedTable.swift",
                    source: """
                    RoundedRectangle(cornerRadius: PrintedTableBox.cornerRadius)
                                    .fill(headerBackground)
                                    .padding(.bottom, -2 * PrintedTableBox.cornerRadius)
                                    .clipped()
                    """,
                    reason: "the header band's ground (in `.background`): its rounded top cut to the band"),
        AllowedClip(file: "PrintedTable.swift",
                    source: """
                    .background(RoundedRectangle(cornerRadius: Self.cornerRadius).fill(background)
                                        .padding(.top, roundsTop ? 0 : -past).padding(.bottom, roundsBottom ? 0 : -past)
                                        .clipShape(PrintedSliceClip(outset: past)))
                    """,
                    reason: "a table slice's ground (`.background`), cut at its top and bottom"),
        AllowedClip(file: "PrintedTable.swift",
                    source: """
                    .overlay(RoundedRectangle(cornerRadius: Self.cornerRadius).stroke(border, lineWidth: 1)
                                        .padding(.top, roundsTop ? 0 : -past).padding(.bottom, roundsBottom ? 0 : -past)
                                        .clipShape(PrintedSliceClip(outset: past)))
                    """,
                    reason: "a table slice's box line (`.overlay`), cut at its top and bottom"),
        AllowedClip(file: "PrintedTable.swift",
                    source: "PrintedSliceTopLine(inset: Self.rule / 2).stroke(border, lineWidth: Self.rule)\n"
                        + "                            .clipShape(PrintedSliceClip(outset: past))",
                    reason: "a continued slice's top line (an `.overlay` stroke), cut as the box"),
        AllowedClip(file: "ExportOptions.swift", source: "quoteBar: Color.gray.opacity(0.4),",
                    reason: "the standard look's quote bar colour: a `Color`'s opacity, no view, no group"),
        AllowedClip(file: "ExportOptions.swift", source: "quoteBar: theme.blockquoteColor.opacity(0.5),",
                    reason: "a theme's quote bar colour: a `Color`'s opacity, no view, no group"),
    ]

    /// `source` with its line comments blanked (`//` at a line's start or
    /// after white space: never the `//` of a URL in a string), lines kept.
    private static func withoutComments(_ source: String) -> String {
        source.split(separator: "\n", omittingEmptySubsequences: false).map { line -> String in
            guard let range = line.range(of: #"(^|\s)//.*$"#, options: .regularExpression) else { return String(line) }
            return String(line[..<range.lowerBound])
        }.joined(separator: "\n")
    }

    /// The ranges of `source` that hold print's views: all of it for print's
    /// own files (`Print*.swift`, MarkdownExport.swift, ExportOptions.swift),
    /// else every type named `Print…` (`PrintedContainerSummary` lives in
    /// BlockHeightMeasurer.swift) from its declaration to its closing brace.
    private static func printRegions(of source: String, file: String) -> [Range<String.Index>] {
        if file.hasPrefix("Print") || ["MarkdownExport.swift", "ExportOptions.swift"].contains(file) {
            return [source.startIndex..<source.endIndex]
        }
        var regions: [Range<String.Index>] = []
        let declaration = Self.declarationPrefix + #"(?:struct|enum|class|extension)\s+"#
            + #"(?:Print\w*|MarkdownPrintableBlockView)\b"#
        var searchStart = source.startIndex
        while let found = source.range(of: declaration, options: .regularExpression,
                                       range: searchStart..<source.endIndex) {
            let end = Self.bodyEnd(from: found.upperBound, in: source)
            regions.append(found.lowerBound..<end)
            searchStart = end
        }
        return regions
    }

    /// A declaration's start: its line's indent, attributes and modifiers.
    private static let declarationPrefix =
        #"(?m)^[ \t]*(?:@\w+\s+)*(?:(?:private|fileprivate|internal|public|final|static)\s+)*"#

    /// Where the body that opens at or after `start` closes (just past its
    /// `}`; braces inside string literals left out).
    private static func bodyEnd(from start: String.Index, in source: String) -> String.Index {
        var depth = 0, opened = false, inString = false, previous: Character = " "
        var index = start
        while index < source.endIndex {
            let character = source[index]
            if character == "\"" && previous != "\\" { inString.toggle() }
            if !inString && character == "{" { depth += 1; opened = true }
            if !inString && character == "}" { depth -= 1 }
            previous = character
            index = source.index(after: index)
            if opened && depth == 0 { break }
        }
        return index
    }

    /// What a print view may not put over its text, with or without the
    /// dot (a helper's body calls `clipShape(…)` bare): a clip, a mask, a
    /// rounded corner, a group, an opacity, a blend mode or a blur. Measured
    /// 2026-12-03 on macOS 27.2.1 over the five boxed views (quote, table,
    /// code, placeholder, alert) at every offset: under the clips,
    /// `.opacity(0.99)` and `.blendMode(.multiply)` ImageRenderer's vector
    /// pass lost the text's fill (the same words in the box's ground or the
    /// accent at the same offsets); under `.blur(radius: 0.01)` every word
    /// of every boxed view left the PDF's text in every look (drawn as a
    /// picture). `.shadow(color: .black.opacity(0.01), radius: 1)` and
    /// `.colorMultiply(.white)` lost nothing then, so they are not here.
    private static let groupMaker = try? NSRegularExpression(
        pattern: #"(?<![\w])(clipShape|clipped|mask|cornerRadius|compositingGroup|drawingGroup|opacity|blendMode|"#
            + #"blur)\s*[({]"#)

    /// A name declared outside print's regions that a print view may not
    /// use: a function, or a `View` / `ViewModifier` type; where it is
    /// declared, and whether anything outside its file can reach it.
    private struct Helper {
        var files: Set<String>
        let isType: Bool
        /// Declared `private` / `fileprivate` (itself or inside a type or an
        /// extension that is) everywhere it is declared: a use counts only in
        /// those files.
        var isFilePrivate: Bool

        func reaches(_ file: String) -> Bool { !isFilePrivate || files.contains(file) }
    }

    /// Where `name` is used, never where it is declared or bound: a call
    /// `name(` / `name {`, and for a type also `Name<…>(` and `Name.init` —
    /// not `func name(`, `case .name(`, `let name {` or `var name {`.
    private static func use(of name: String, isType: Bool) -> NSRegularExpression? {
        let after = isType ? #"\b(?:\s*[({<]|\.init\b)"# : #"\b\s*[({]"#
        return try? NSRegularExpression(
            pattern: #"(?<!func )(?<!case )(?<!case \.)(?<!let )(?<!var )(?<![\w])"# + name + after)
    }

    /// The helpers declared OUTSIDE print's regions that clip or group, found
    /// by source scan alone, by name:
    /// - every function that returns a view — its declared result names a
    ///   view type (`some View`, `AnyView`, any `…View`, `ModifiedContent`)
    ///   or a type of the app that is a `View` — in any type, any extension
    ///   (of any type) or at file level, whose body holds a `groupMaker` or
    ///   uses a registered name;
    /// - every type (`struct`, `class`, `enum`, `actor`) that is a `View` or
    ///   a `ViewModifier` on its declaration line or on any `extension` line,
    ///   whose declaration or extension bodies hold one or use a registered
    ///   name;
    /// repeated until no name is added (a helper that calls a helper that
    /// clips is registered too). A function that returns no view cannot put
    /// a group over a print view's text, so it is not followed: following
    /// every function made every common name (`append`, `contains`, `begin`)
    /// a helper through some window code's colour opacity. A `private` or
    /// `fileprivate` helper counts only in its own file.
    private static func groupingHelpers(in sources: [(file: String, source: String)]) -> [String: Helper] {
        guard let maker = groupMaker,
              let function = try? NSRegularExpression(pattern: #"(?<![\w])func\s+(\w+)"#),
              let type = try? NSRegularExpression(
                pattern: declarationPrefix + #"(?:struct|class|enum|actor)\s+(\w+)([^{]*)\{"#),
              let extended = try? NSRegularExpression(
                pattern: declarationPrefix + #"extension\s+(?:\w+\.)*(\w+)([^{]*)\{"#),
              let noBody = try? NSRegularExpression(
                pattern: #"\n\s*(?:@\w+\s+)*(?:func|var|let|init|case|subscript|typealias|struct|class|enum|"#
                    + #"extension|protocol|\})\b"#)
        else { return [:] }
        /// One declared body: its name, kind, file, text and reach, and a
        /// function's declared result.
        struct Body {
            let name: String, isType: Bool, file: String, text: String, isFilePrivate: Bool
            var result = ""
        }
        var bodies: [Body] = []
        var conforms = Set<String>()
        for (file, source) in sources {
            let regions = printRegions(of: source, file: file)
            func outside(_ index: String.Index) -> Bool { !regions.contains { $0.contains(index) } }
            let whole = NSRange(source.startIndex..., in: source)
            /// Whether the declaration starting at `start` says `private` or
            /// `fileprivate` on its own line.
            func saysPrivate(_ start: String.Index) -> Bool {
                let line = source[source.lineRange(for: start..<start)]
                return line.range(of: #"\b(private|fileprivate)\b"#, options: .regularExpression) != nil
            }
            var privateScopes: [Range<String.Index>] = []
            for pattern in [type, extended] {
                for match in pattern.matches(in: source, range: whole) {
                    guard let range = Range(match.range, in: source),
                          let name = Range(match.range(at: 1), in: source),
                          let header = Range(match.range(at: 2), in: source) else { continue }
                    let open = source.index(before: range.upperBound)
                    let body = open..<bodyEnd(from: open, in: source)
                    let isFilePrivate = saysPrivate(range.lowerBound)
                    if isFilePrivate { privateScopes.append(body) }
                    guard outside(range.lowerBound) else { continue }
                    if source[header].range(of: #"\b(View|ViewModifier)\b"#, options: .regularExpression) != nil {
                        conforms.insert(String(source[name]))
                    }
                    bodies.append(Body(name: String(source[name]), isType: true, file: file,
                                       text: String(source[body]), isFilePrivate: isFilePrivate))
                }
            }
            for match in function.matches(in: source, range: whole) {
                guard let range = Range(match.range, in: source), outside(range.lowerBound),
                      let name = Range(match.range(at: 1), in: source),
                      let open = source[range.upperBound...].firstIndex(of: "{") else { continue }
                // A requirement without a body (a protocol's) ends before the
                // next declaration: no body of its own to read.
                let signature = String(source[range.upperBound..<open])
                guard noBody.firstMatch(in: signature, range: NSRange(signature.startIndex..., in: signature)) == nil
                else { continue }
                let result = signature.range(of: "->").map { String(signature[$0.upperBound...]) } ?? ""
                let isFilePrivate = saysPrivate(range.lowerBound)
                    || privateScopes.contains { $0.contains(range.lowerBound) }
                bodies.append(Body(name: String(source[name]), isType: false, file: file,
                                   text: String(source[open..<bodyEnd(from: open, in: source)]),
                                   isFilePrivate: isFilePrivate, result: result))
            }
        }
        func holds(_ pattern: NSRegularExpression, _ text: String) -> Bool {
            pattern.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil
        }
        func returnsView(_ result: String) -> Bool {
            result.range(of: #"\b(\w*View|ModifiedContent)\b"#, options: .regularExpression) != nil
                || result.split(whereSeparator: { !$0.isLetter && !$0.isNumber && $0 != "_" })
                    .contains { conforms.contains(String($0)) }
        }
        var helpers: [String: Helper] = [:]
        var uses: [(name: String, pattern: NSRegularExpression)] = []
        var added = true
        while added {
            added = false
            for body in bodies where body.isType ? conforms.contains(body.name) : returnsView(body.result) {
                if let known = helpers[body.name],
                   !known.isFilePrivate || (body.isFilePrivate && known.files.contains(body.file)) { continue }
                guard holds(maker, body.text) || uses.contains(where: {
                    helpers[$0.name]?.reaches(body.file) == true && holds($0.pattern, body.text)
                }) else { continue }
                if var known = helpers[body.name] {
                    known.files.insert(body.file)
                    known.isFilePrivate = known.isFilePrivate && body.isFilePrivate
                    helpers[body.name] = known
                } else {
                    helpers[body.name] = Helper(files: [body.file], isType: body.isType,
                                                isFilePrivate: body.isFilePrivate)
                    if let pattern = use(of: body.name, isType: body.isType) { uses.append((body.name, pattern)) }
                }
                added = true
            }
        }
        return helpers
    }

    /// No printed view clips a shape over its text — the rule, by scan. In
    /// every print view (`printRegions`, over every Swift file of the app) a
    /// `clipShape`, `clipped`, `mask` or `cornerRadius` — or a group,
    /// `compositingGroup` / `drawingGroup`, an `opacity`, a `blendMode` or a
    /// `blur` (`groupMaker`), with or without the dot — may only shape a
    /// ground or a line (a shape inside `.background` / `.overlay`) or a
    /// colour, never a view that holds `Text`. Nor may a print view call a
    /// function, or use a type, declared outside print that has one at any
    /// depth (`groupingHelpers`): a function whose declared result is a view,
    /// in any type, extension or at file level; a type that is a `View` or a
    /// `ViewModifier` on its declaration or on an extension line; a
    /// `private` / `fileprivate` one only in its own file. Under one,
    /// ImageRenderer's vector pass can print the text in another colour or
    /// not at all (1.16.0 printed white or missing text in tables, quotes,
    /// alerts and code blocks; the outcome pin is `PrintedViewInkTests`).
    /// Each allowed clip or use is in `allowedClips` with its reason; a new
    /// one fails with what to do, and so does a listed one that is gone.
    ///
    /// A source scan, by name: it does not see a clipped view held in a
    /// property or a closure (`var boxed: some View`, a helper passed as a
    /// value, `.modifier(.init(…))`) or returned by a function that does not
    /// declare a view result, and it cannot tell two declarations of one name
    /// apart — a print view that calls an unrelated function named like a
    /// helper that clips fails too (a false alarm, resolved by listing that
    /// use in `allowedClips`).
    func testNoPrintedViewClipsAShapeOverText() throws {
        let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("QuickMD")
        let files = try XCTUnwrap(FileManager.default.enumerator(at: folder, includingPropertiesForKeys: nil))
            .compactMap { $0 as? URL }
            .filter { $0.pathExtension == "swift" && !$0.path.contains("/SwiftMath/") }
        XCTAssertGreaterThan(files.count, 50, "the app's sources")
        let clip = try XCTUnwrap(Self.groupMaker)
        let sources = try files.map {
            ($0.lastPathComponent, Self.withoutComments(try String(contentsOf: $0, encoding: .utf8)))
        }
        let helpers = Self.groupingHelpers(in: sources)
        let uses = try helpers.sorted { $0.key < $1.key }.map {
            ($0.key, try XCTUnwrap(Self.use(of: $0.key, isType: $0.value.isType)))
        }
        var unexplained: [String] = []
        var scanned = Set<String>()
        for (file, source) in sources {
            let regions = Self.printRegions(of: source, file: file)
            guard !regions.isEmpty else { continue }
            scanned.insert(file)
            // Where each allowed clip of this file stands.
            var covered: [Range<String.Index>] = []
            for allowed in Self.allowedClips where allowed.file == file {
                var start = source.startIndex
                var found = 0
                while let range = source.range(of: allowed.source, range: start..<source.endIndex) {
                    covered.append(range)
                    found += 1
                    start = range.upperBound
                }
                XCTAssertEqual(found, allowed.count, "\(file): the allowed clip for \(allowed.reason) is "
                               + "\(found == 0 ? "gone" : "there \(found) times"): update or remove its entry in "
                               + "`allowedClips`")
            }
            func place(_ range: Range<String.Index>) -> String {
                let line = source[..<range.lowerBound].filter { $0 == "\n" }.count + 1
                return "\(file):\(line): " + source[source.lineRange(for: range)].trimmingCharacters(in: .whitespacesAndNewlines)
            }
            for region in regions {
                for match in clip.matches(in: source, range: NSRange(region, in: source)) {
                    guard let range = Range(match.range, in: source),
                          !covered.contains(where: { $0.contains(range.lowerBound) }) else { continue }
                    unexplained.append(place(range))
                }
                for (name, use) in uses where helpers[name]?.reaches(file) == true {
                    for match in use.matches(in: source, range: NSRange(region, in: source)) {
                        guard let range = Range(match.range, in: source),
                              !covered.contains(where: { $0.contains(range.lowerBound) }) else { continue }
                        let declared = helpers[name]?.files.sorted().joined(separator: ", ") ?? "?"
                        unexplained.append(place(range) + " (uses `\(name)` of \(declared), which clips or groups)")
                    }
                }
            }
        }
        XCTAssertTrue(scanned.isSuperset(of: ["MarkdownExport.swift", "PrintedTable.swift", "PrintedText.swift",
                                              "ExportOptions.swift", "BlockHeightMeasurer.swift"]),
                      "the print views are found: \(scanned.sorted())")
        XCTAssertEqual(unexplained, [], """
            A clip, mask, rounded corner, group, opacity, blend mode or blur in a print view, or a view or helper that has \
            one. Under one, ImageRenderer's vector pass can print \
            the text inside it in another colour or not at all (1.16.0: white or missing text in tables, quotes, \
            alerts and code blocks). If it wraps a view that holds Text, take it off and draw the rounded shape as \
            the view's ground instead: `.background(RoundedRectangle(cornerRadius: 4).fill(colour))` (the quote and \
            code boxes, `PrintedTableBox`). If it shapes only a ground or a line (a shape inside `.background` or \
            `.overlay`, no text under it), add it to `allowedClips` with its exact source and one line of reason.
            """)
    }
}

// MARK: - Every printed view, in its role's ink (print-clip-pins)

/// No printed view clips a shape over its text — pinned by OUTCOME, for
/// every printed view kind, in a table a new view joins with one row.
/// Public 1.16.0 printed white or missing text in tables, quotes, alerts and
/// code blocks: a `clipShape` / `.clipped()` / `mask` / `cornerRadius`
/// around wrapped `Text` put it in a transparency group in which
/// ImageRenderer's vector pass sometimes wrote no fill colour, so the text
/// took whatever fill was set before it (white, an accent, the label's grey).
///
/// Each row is a small document that prints one view kind with tagged words
/// (`zq01` …): exported as Export as PDF does it (`PDFExportManager.prepare`
/// + `generateMultiPagePDF`), and its view drawn again by the page loop's own
/// path (`ExportOptions.printedBlock`, `ImageRenderer.render`,
/// `PrintRhythm.drawSegment`) under list indents 0…78 pt by 1 and at four
/// heights on the page (`offsets`). Every page is then drawn at 2 px per
/// point, around the words only, and each tagged word must be on the page
/// once (each copy of it), in its ROLE's ink — a theme or palette role of
/// the look, resolved on the look's side (never an sRGB value written here):
/// some pixel inside the word's rect within `inkTolerance` of it, and none
/// farther from the word's ground than that ink by more than
/// `strongerTolerance` (antialiased edges of a stronger ink pass the first
/// check); and the words must stand on two lines at least (the fault took
/// the lines after the first). Nothing reads the PDF's content stream (it
/// differs between macOS versions; CI builds with an older SDK).
///
/// One sweep for every view. Its rows hold every view of the every-indent
/// sweeps the clip fix and the clip check
/// added to `PrintedTextTests` — each listed kind at indents 0…77.5 by 2.5
/// in the standard look; the clip check's table, front matter, quote, note
/// and syntax-coloured code at 0…60 by 1 in the standard look and Auto
/// light, 300 dpi, the ink of each block's first word — and the three K1
/// inputs (the 45-word quote, the 60-word warning, the 60-word `text`
/// fence). New: the quote and the table under a list item, the tip,
/// important, caution and an alert under a list item, code with a language
/// and no token and code without a language, the footnote list, the
/// definition list, `<details>` content, a heading in a list item, the dark
/// theme, the role's ink instead of the first word's, the page loop's own
/// drawing, the wrap check.
///
/// Proven (2026-12-03, on macOS 27.2.1), each clip of 1.16 put back ALONE:
/// the quote box's fails the three quote rows (the standard look; Auto
/// light draws quotes as the window does); `PrintedTableBox`'s the five
/// table rows (standard and Auto light); the code box's the four code
/// rows; the alert's the six alert rows; the image placeholder's, the long
/// table's slice clip and the header band's `.clipped()` moved onto its
/// text fail no row — nor did they fail the old every-indent sweeps: the
/// scan holds them. The dark theme prints right under every clip (the
/// fault takes black text only). And a lighter row printed in the text's
/// colour (the placeholder's caption) fails in all three looks, at every
/// offset. Whether a clip loses the colour on another macOS is not known;
/// the scan (`PrintedTextTests.testNoPrintedViewClipsAShapeOverText`) holds
/// the rule there. Cost (2026-12-03, the Mac's load about 12 on 10
/// cores): about 40 s of CPU for the three looks, 25 rows, 5 925 drawings
/// and 75 exports; the test process stayed under 80 MB resident.
@MainActor
final class PrintedViewInkTests: XCTestCase {

    // MARK: The table

    /// One printed view kind.
    struct Row {
        let name: String
        /// The document: `words` (the tagged words, space-separated) where
        /// the view prints them.
        let markdown: (_ words: String) -> String
        /// The role the tagged words print in, in `options`' look.
        let ink: (_ options: ExportOptions) -> Color
        /// How many times each tagged word prints (a missing picture's alt:
        /// its placeholder and its caption).
        var copies = 1
        /// How many tagged words: enough to wrap over three lines and more.
        var count = 30
        /// Whether the page generator colours the block token by token
        /// (`PrintedCode.ink`): asserted, so a coloured row cannot fall back
        /// to plain text unnoticed (identifiers alone make no token).
        var coloured = false
    }

    /// The tagged words: `zq01 zq02 …` — plain identifiers in code, one
    /// token each in PDFKit's reading.
    static func words(_ count: Int) -> [String] { (1...count).map { String(format: "zq%02d", $0) } }

    private static func text(_ options: ExportOptions) -> Color { options.theme.textColor }

    /// Every printed view that draws text. A new print view: one more row.
    /// The rows marked "K1" are the proven inputs of the clip fix (a 45-word
    /// quote, a 60-word alert, a 60-word `text` fence).
    static let rows: [Row] = [
        Row(name: "paragraph", markdown: { $0 }, ink: text),
        // 1.17: a list item whose text starts in Hebrew prints left to right,
        // its marker in the prefix column (`PrintedText.runsRightToLeft`
        // reads the item's explicit direction).
        Row(name: "a Hebrew list item", markdown: { "- שלום \($0)" }, ink: text),
        Row(name: "quote box (K1)", markdown: { "> \($0)" }, ink: text, count: 45),
        Row(name: "quote under a list item", markdown: { "- item\n\n  > \($0)" }, ink: text),
        Row(name: "nested quote", markdown: { "> > \($0)" }, ink: text),
        Row(name: "grid table, wrapped cell",
            markdown: { "| Name | Description |\n|---|---|\n| alpha | \($0) |\n| beta | short |" }, ink: text),
        Row(name: "grid table under a list item",
            markdown: { "1. A step:\n\n   | Key | Value |\n   |---|---|\n   | one | \($0) |" }, ink: text),
        Row(name: "grid table, wrapped header in the middle of three",
            markdown: { "| A | \($0) | C |\n|---|---|---|\n| x | y | z |" }, ink: text),
        Row(name: "grid table, wrapped header fifth of six",
            markdown: { "| A | B | C | D | \($0) | F |\n|---|---|---|---|---|---|\n| 1 | 2 | 3 | 4 | 5 | 6 |" },
            ink: text),
        Row(name: "front matter, wrapped value", markdown: { "---\ntitle: \($0)\nauthor: Somebody\n---\n\nText." },
            ink: text),
        Row(name: "note", markdown: { "> [!NOTE]\n> \($0)" }, ink: text),
        Row(name: "tip", markdown: { "> [!TIP]\n> \($0)" }, ink: text),
        Row(name: "important", markdown: { "> [!IMPORTANT]\n> \($0)" }, ink: text),
        Row(name: "warning (K1)", markdown: { "> [!WARNING]\n> \($0)" }, ink: text, count: 60),
        Row(name: "caution", markdown: { "> [!CAUTION]\n> \($0)" }, ink: text),
        Row(name: "alert under a list item", markdown: { "- item\n\n  > [!WARNING]\n  > \($0)" }, ink: text),
        Row(name: "code block with a language", markdown: { "```swift\n\($0)\n```" }, ink: { $0.palette.codeText },
            count: 40),
        Row(name: "code block without a language", markdown: { "```\n\($0)\n```" }, ink: { $0.palette.codeText },
            count: 40),
        Row(name: "plain-text code block (K1)", markdown: { "```text\n\($0)\n```" }, ink: { $0.palette.codeText },
            count: 60),
        // Keyword, call and number tokens in their roles, the tagged words
        // (identifiers) between them in the code's own ink: the coloured
        // `Text` the plain rows never draw (the clip check's C row was one).
        Row(name: "syntax-coloured code",
            markdown: { "```swift\nlet value = compute(1) + \($0.replacingOccurrences(of: " ", with: " + "))\n```" },
            ink: { $0.palette.codeText }, count: 40, coloured: true),
        Row(name: "footnote list", markdown: { "Cited[^1].\n\n[^1]: \($0)" },
            ink: { $0.theme.secondaryTextColor }),
        // 1.17: a note whose text starts in Hebrew prints left to right, as an item.
        Row(name: "a Hebrew footnote", markdown: { "Cited[^1].\n\n[^1]: שלום \($0)" },
            ink: { $0.theme.secondaryTextColor }),
        Row(name: "definition list", markdown: { "Term\n: \($0)" }, ink: text),
        Row(name: "image placeholder", markdown: { "![\($0)](missing-picture.png)" },
            ink: { $0.palette.secondaryText }, copies: 2),
        Row(name: "details content", markdown: { "<details>\n<summary>More</summary>\n\n\($0)\n\n</details>" },
            ink: text),
        Row(name: "heading", markdown: { "## \($0)" }, ink: text),
        Row(name: "heading in a list item", markdown: { "- ## \($0)\n- next" }, ink: text, count: 16),
        // The 1.17 quote kinds: a quote's code box (`PrintedQuotedCodeBlock`,
        // the printed code block on the quote's ground) and the text after a
        // quoted rule's dash line, in a quote, an alert and a quoted item.
        Row(name: "quote's code box", markdown: { "> ```text\n> \($0)\n> ```" }, ink: { $0.palette.codeText },
            count: 40),
        Row(name: "alert's code box", markdown: { "> [!NOTE]\n> ```text\n> \($0)\n> ```" },
            ink: { $0.palette.codeText }, count: 40),
        Row(name: "quoted item's code box", markdown: { "> - item\n>   ```text\n>   \($0)\n>   ```" },
            ink: { $0.palette.codeText }, count: 40),
        Row(name: "text after a quoted rule", markdown: { "> ***\n> \($0)" }, ink: text),
        Row(name: "text after an alert's rule", markdown: { "> [!NOTE]\n> ***\n> \($0)" }, ink: text),
        Row(name: "text after a quoted item's rule", markdown: { "> - item\n>   ***\n>   \($0)" }, ink: text),
        Row(name: "heading in a quote", markdown: { "> intro\n> ## \($0)\n> after" }, ink: text, count: 16),
        Row(name: "heading in an alert", markdown: { "> [!NOTE]\n> ### \($0)\n> after" }, ink: text, count: 16),
        Row(name: "heading in a quoted item", markdown: { "> - item\n>   ## \($0)" }, ink: text, count: 16),
        Row(name: "quoted heading row", markdown: { "> - ## \($0)\n> - next" }, ink: text, count: 16),
        Row(name: "Setext heading in a quote", markdown: { "> \($0)\n> ---\n> after" }, ink: text, count: 16),
        Row(name: "quote's indented code", markdown: { "> x\n>\n>     \($0)" }, ink: { $0.palette.codeText },
            count: 40),
        Row(name: "alert's indented code", markdown: { "> [!TIP]\n>     \($0)" }, ink: { $0.palette.codeText },
            count: 40),
    ]

    /// The looks: the standard print look, Auto light and a dark theme —
    /// the system fonts, no setting read.
    static func looks() -> [(name: String, options: ExportOptions)] {
        [("standard", .standard(fonts: .system)),
         ("Auto light", .documentTheme(MarkdownTheme.theme(named: ThemeName.auto, colorScheme: .light)
            .resolvingFonts(defaults: .system))),
         ("Nord", .documentTheme(MarkdownTheme.theme(named: ThemeName.nord, colorScheme: .dark)
            .resolvingFonts(defaults: .system)))]
    }

    /// Where the page loop's drawing puts the view: `x` points more of a
    /// list item's indent (0 to 78: as deep as five levels; the view that
    /// much further in and narrower, `pageDrawing`) and `y` below the top
    /// margin.
    ///
    /// Chosen from a measurement (2026-12-03, on macOS 27.2.1; run again
    /// that day with the syntax-coloured row): the five clips of 1.16 put
    /// back (quote box, `PrintedTableBox`, code box, image placeholder,
    /// alert), every row drawn at x 0…78 by 0.5 pt, each x at one of the
    /// four y in turn (an earlier run drew the quote and table rows at all
    /// four y at every x):
    /// - the x decides, the y never: at every failing x all four y failed, at
    ///   every other x none (as a probe found: "only the text width decides,
    ///   never the page position");
    /// - at x = 0 the quotes printed right: a pin at the margin alone misses
    ///   them;
    /// - the words came out in the box's ground or the accent in runs of x:
    ///   quote box 1–8, 25.5–29, 36–39, 42–45.5, 62.5–65.5, 70–73.5; an
    ///   alert 12–19, 47–50, 53–56.5 (the 60-word warning also 0–4, 36–40,
    ///   70.5–76.5); front matter 1–4.5, 29–32.5, 39.5–43, 63–66.5; the
    ///   tables in runs from 6 to 42 points long (the fifth-of-six header
    ///   0–41.5); the plain code blocks only at 8–8.5, 42–42.5 and 76–76.5,
    ///   runs ONE point wide; the syntax-coloured block at 8–8.5, 15–15.5,
    ///   22.5–29, 42–42.5, 55.5–56, 62.5–63, 70.5–76.5;
    /// - no half point failed without a whole point beside it (both runs);
    /// - the dark theme was never hit (the fault took black text only), nor
    ///   the image placeholder (latent), nor the views without a clip
    ///   (paragraph, footnotes, definitions, `<details>`, headings);
    /// - the header band's `.clipped()` moved from its ground onto the band
    ///   failed no row here, nor the every-indent
    ///   sweeps this one replaced: only the scan holds it.
    /// So x every point: the runs one point wide (plain code at 8, 42 and
    /// 76, coloured code also at 15 and 63) are hit wherever they lie. A
    /// 2 pt step would hit 8, 42 and 76 by parity only, and it missed 15 and
    /// 63. Each x at one of the four y in turn, so the page loop's placement
    /// is drawn at whole and fractional offsets too.
    static let offsets: [(x: CGFloat, y: CGFloat)] = (0...78).map { x in
        (CGFloat(x), [0, 0.5, 31.25, 60][x % 4])
    }

    /// How far (0…255, the largest channel) the nearest pixel of a word may
    /// be from its role's ink.
    static let inkTolerance = 40

    /// How much farther from its ground (0…255, the largest channel) than
    /// its role's ink a word's farthest pixel may be. Antialiasing only
    /// blends the ink into the ground, so a pixel farther out is another,
    /// stronger ink: a row in a lighter role (footnotes, a placeholder's
    /// caption) printed in the text's colour, whose antialiased edges pass
    /// `inkTolerance` (Nord's text is 37 beyond its secondary ink).
    static let strongerTolerance = 12

    // MARK: Drawing

    /// `color` as the look resolves it (sRGB 0…255): under the look's
    /// appearance, as `printedBlock` renders under its colour scheme.
    static func resolved(_ color: Color, in options: ExportOptions) -> [Int] {
        var result = [0, 0, 0]
        NSAppearance(named: options.isDark ? .darkAqua : .aqua)?.performAsCurrentDrawingAppearance {
            let ns = NSColor(color).usingColorSpace(.sRGB) ?? .black
            result = [ns.redComponent, ns.greenComponent, ns.blueComponent].map { Int(($0 * 255).rounded()) }
        }
        return result
    }

    /// The block of `blocks` that prints the first tagged word.
    static func target(_ blocks: [MarkdownBlock]) -> MarkdownBlock? {
        blocks.first { block in
            switch block.content {
            case .text(let text): return String(text.characters).contains("zq01")
            case .heading(_, let title, _): return title.contains("zq01")
            case .blockquote(let content, _), .alert(_, let content): return content.contains("zq01")
            case .table(let headers, let rows, _, _):
                return (headers + rows.flatMap { $0 }).contains { $0.contains("zq01") }
            case .codeBlock(let code, _): return code.contains("zq01")
            case .image(_, let alt, _, _): return alt.contains("zq01")
            default: return false
            }
        }
    }

    /// `block`'s printed view drawn by the page loop's own path onto a
    /// fresh page in `options`' look: `x` more of a list item's indent than
    /// it has (`withListIndent`: the view starts that much further in and
    /// every width it lays out in is that much narrower — a table's, a
    /// formula's — exactly as under a deeper item), framed by `printedBlock`,
    /// rendered by `ImageRenderer`, placed `y` below the top margin by
    /// `PrintRhythm.drawSegment`.
    static func pageDrawing(_ block: MarkdownBlock, options: ExportOptions, x: CGFloat, y: CGFloat) throws -> Data {
        let data = NSMutableData()
        var box = CGRect(x: 0, y: 0, width: PDFExportManager.pageWidth, height: PDFExportManager.pageHeight)
        let consumer = try XCTUnwrap(CGDataConsumer(data: data))
        let pdf = try XCTUnwrap(CGContext(consumer: consumer, mediaBox: &box, nil))
        options.beginPage(pdf, mediaBox: box)
        let block = block.withListIndent(block.listIndent + x)
        let view = options.printedBlock(
            MarkdownPrintableBlockView(block: block, options: options,
                                       codeInk: PrintedCode.ink(for: block, options: options)),
            width: PDFExportManager.contentWidth)
        ImageRenderer(content: view).render { size, draw in
            PrintRhythm.drawSegment(in: pdf, pageHeight: box.height, margin: PDFExportManager.margin,
                                    contentWidth: PDFExportManager.contentWidth, yOffset: y, viewHeight: size.height,
                                    sliceOffset: 0, sliceHeight: size.height,
                                    inkMayLeaveFrame: PrintRhythm.inkMayLeaveFrame(block)) { draw($0) }
        }
        pdf.endPDFPage()
        pdf.closePDF()
        return data as Data
    }

    // MARK: Reading the pages

    /// What is wrong with the tagged words on `data`'s pages — the two
    /// outcomes of the 1.16 fault, each asserted: a word not printed exactly
    /// `copies` times (a line lost from the page's text), or one with no
    /// pixel near `ink` (a line in the text but drawn in another colour or
    /// not at all), or one with a pixel farther from its ground than `ink`
    /// (`strongerTolerance`: drawn in a stronger ink). And the words must
    /// stand on two lines at least: the fault took the lines after the
    /// first, so a row that does not wrap proves nothing.
    static func problems(_ data: Data, count: Int, copies: Int, ink: [Int]) throws -> [String] {
        let pdf = try XCTUnwrap(PDFDocument(data: data))
        let pattern = try NSRegularExpression(pattern: #"zq\d\d"#)
        var found: [String: Int] = [:]
        var problems: [String] = []
        var lines = Set<String>()
        for index in 0..<pdf.pageCount {
            guard let page = pdf.page(at: index), let text = page.string else { continue }
            var words: [(String, CGRect)] = []
            for match in pattern.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
                let word = (text as NSString).substring(with: match.range)
                found[word, default: 0] += 1
                guard let rect = page.selection(for: match.range)?.bounds(for: page), rect.width > 0 else {
                    problems.append("\(word): no place on page \(index + 1)")
                    continue
                }
                words.append((word, rect))
                lines.insert("\(index):\(Int(rect.midY.rounded()))")
            }
            guard !words.isEmpty else { continue }
            let raster = try Raster(page, around: words.map(\.1))
            for (word, rect) in words {
                let read = raster.read(rect, ink: ink, enough: inkTolerance)
                if read.nearest.distance > inkTolerance {
                    problems.append("\(word) p\(index + 1): nearest \(read.nearest.pixel) (\(read.nearest.distance) off)")
                }
                if let farthest = read.farthest, farthest > read.inkOut + strongerTolerance {
                    problems.append("\(word) p\(index + 1): a pixel \(farthest) from the ground \(read.ground), "
                                    + "its ink \(read.inkOut): a stronger ink")
                }
            }
        }
        for word in words(count) where found[word, default: 0] != copies {
            problems.append("\(word): printed \(found[word, default: 0]) times, not \(copies)")
        }
        if lines.count < 2 { problems.append("the words stand on \(lines.count) line(s): the row must wrap") }
        return problems
    }

    /// The part of a page around some words, drawn at 2 px per point.
    struct Raster {
        static let scale: CGFloat = 2
        let origin: CGPoint
        let width: Int
        let height: Int
        let bytes: [UInt8]

        init(_ page: PDFPage, around rects: [CGRect]) throws {
            let union = rects.dropFirst().reduce(rects[0]) { $0.union($1) }.insetBy(dx: -2, dy: -2)
            origin = union.origin
            width = Int((union.width * Self.scale).rounded(.up))
            height = Int((union.height * Self.scale).rounded(.up))
            var data = [UInt8](repeating: 0, count: width * height * 4)
            let (w, h, o) = (width, height, origin)
            let drawn = data.withUnsafeMutableBytes { raw -> Bool in
                guard let space = CGColorSpace(name: CGColorSpace.sRGB),
                      let context = CGContext(data: raw.baseAddress, width: w, height: h, bitsPerComponent: 8,
                                              bytesPerRow: w * 4, space: space,
                                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
                context.scaleBy(x: Self.scale, y: Self.scale)
                context.translateBy(x: -o.x, y: -o.y)
                page.draw(with: .mediaBox, to: context)
                return true
            }
            XCTAssertTrue(drawn)
            bytes = data
        }

        /// What `rect` (PDF points) holds: its ground (the median of a ring
        /// 2 px wide just outside it, channel by channel) and how far `ink` is
        /// from it (the largest channel difference, 0…255); the pixel nearest
        /// to `ink`, and how far (the walk stops at the first pixel `enough`
        /// near: a word that has its ink costs a few pixels, one that has not
        /// is read whole for its message); and how far the pixel farthest
        /// from the ground is — nil where no pixel can be more than
        /// `strongerTolerance` farther than `ink` (black on a light ground).
        func read(_ rect: CGRect, ink: [Int], enough: Int) -> (ground: [Int], inkOut: Int,
                                                               nearest: (pixel: [Int], distance: Int),
                                                               farthest: Int?) {
            let minX = max(0, Int((rect.minX - origin.x) * Self.scale))
            let maxX = min(width - 1, Int((rect.maxX - origin.x) * Self.scale))
            let minY = max(0, Int((rect.minY - origin.y) * Self.scale))
            let maxY = min(height - 1, Int((rect.maxY - origin.y) * Self.scale))
            guard minX <= maxX, minY <= maxY else { return ([], 0, ([], 256), nil) }
            let (width, height) = (self.width, self.height)
            // Plain integer arithmetic and `while` loops only: the test target
            // is not optimized, and a variadic `max`, a generic `abs`, a range's
            // iterator or an array's subscript per pixel cost several times the
            // walk.
            return bytes.withUnsafeBufferPointer { buffer in
                guard let pixels = buffer.baseAddress else { return ([], 0, ([], 256), nil) }
                func index(_ x: Int, _ y: Int) -> Int { ((height - 1 - y) * width + x) * 4 }
                func pixel(_ at: Int) -> [Int] { [Int(pixels[at]), Int(pixels[at + 1]), Int(pixels[at + 2])] }
                let counts = UnsafeMutablePointer<Int>.allocate(capacity: 3 * 256)
                counts.initialize(repeating: 0, count: 3 * 256)
                defer { counts.deallocate() }
                var ringSize = 0
                let (left, right) = (max(0, minX - 2), min(width - 1, maxX + 2))
                var y = max(0, minY - 2)
                let top = min(height - 1, maxY + 2)
                while y <= top {
                    // The bands above and below whole, beside the rect its sides.
                    let inside = y >= minY && y <= maxY
                    var x = left
                    while x <= right {
                        if inside && x == minX { x = maxX + 1; continue }
                        let at = index(x, y)
                        counts[Int(pixels[at])] += 1
                        counts[256 + Int(pixels[at + 1])] += 1
                        counts[512 + Int(pixels[at + 2])] += 1
                        ringSize += 1
                        x += 1
                    }
                    y += 1
                }
                func median(_ channel: Int) -> Int {
                    guard ringSize > 0 else { return 255 }
                    var seen = 0, value = 0
                    while true {
                        seen += counts[channel * 256 + value]
                        if seen > ringSize / 2 { return value }
                        value += 1
                    }
                }
                let (groundRed, groundGreen, groundBlue) = (median(0), median(1), median(2))
                let ground = [groundRed, groundGreen, groundBlue]
                let (inkRed, inkGreen, inkBlue) = (ink[0], ink[1], ink[2])
                var near = index(minX, minY), nearDistance = 256
                y = minY
                rows: while y <= maxY {
                    var at = index(minX, y)
                    let end = at + 4 * (maxX - minX + 1)
                    while at < end {
                        let red = Int(pixels[at]), green = Int(pixels[at + 1]), blue = Int(pixels[at + 2])
                        var off = red - inkRed < 0 ? inkRed - red : red - inkRed
                        var channel = green - inkGreen < 0 ? inkGreen - green : green - inkGreen
                        if channel > off { off = channel }
                        channel = blue - inkBlue < 0 ? inkBlue - blue : blue - inkBlue
                        if channel > off { off = channel }
                        if off < nearDistance { near = at; nearDistance = off }
                        if off <= enough { break rows }
                        at += 4
                    }
                    y += 1
                }
                func gap(_ a: Int, _ b: Int) -> Int { a < b ? b - a : a - b }
                var inkOut = gap(inkRed, groundRed)
                if gap(inkGreen, groundGreen) > inkOut { inkOut = gap(inkGreen, groundGreen) }
                if gap(inkBlue, groundBlue) > inkOut { inkOut = gap(inkBlue, groundBlue) }
                var reach = max(groundRed, 255 - groundRed)
                if max(groundGreen, 255 - groundGreen) > reach { reach = max(groundGreen, 255 - groundGreen) }
                if max(groundBlue, 255 - groundBlue) > reach { reach = max(groundBlue, 255 - groundBlue) }
                guard inkOut + strongerTolerance < reach else {
                    return (ground, inkOut, (pixel(near), nearDistance), nil)
                }
                // The farthest pixel's distance is the largest of each
                // channel's lowest and highest value off the ground: those
                // read row by row by vDSP (one pass per pixel in this
                // unoptimized target cost 20 s of the sweep).
                let count = maxX - minX + 1
                let floats = UnsafeMutablePointer<Float>.allocate(capacity: 4 * count)
                defer { floats.deallocate() }
                var (lowRed, lowGreen, lowBlue): (Float, Float, Float) = (255, 255, 255)
                var (highRed, highGreen, highBlue): (Float, Float, Float) = (0, 0, 0)
                var low: Float = 0, high: Float = 0
                y = minY
                while y <= maxY {
                    vDSP_vfltu8(pixels + index(minX, y), 1, floats, 1, vDSP_Length(4 * count))
                    vDSP_minv(floats, 4, &low, vDSP_Length(count)); if low < lowRed { lowRed = low }
                    vDSP_maxv(floats, 4, &high, vDSP_Length(count)); if high > highRed { highRed = high }
                    vDSP_minv(floats + 1, 4, &low, vDSP_Length(count)); if low < lowGreen { lowGreen = low }
                    vDSP_maxv(floats + 1, 4, &high, vDSP_Length(count)); if high > highGreen { highGreen = high }
                    vDSP_minv(floats + 2, 4, &low, vDSP_Length(count)); if low < lowBlue { lowBlue = low }
                    vDSP_maxv(floats + 2, 4, &high, vDSP_Length(count)); if high > highBlue { highBlue = high }
                    y += 1
                }
                var farthest = max(groundRed - Int(lowRed), Int(highRed) - groundRed)
                if max(groundGreen - Int(lowGreen), Int(highGreen) - groundGreen) > farthest {
                    farthest = max(groundGreen - Int(lowGreen), Int(highGreen) - groundGreen)
                }
                if max(groundBlue - Int(lowBlue), Int(highBlue) - groundBlue) > farthest {
                    farthest = max(groundBlue - Int(lowBlue), Int(highBlue) - groundBlue)
                }
                return (ground, inkOut, (pixel(near), nearDistance), farthest)
            }
        }
    }

    // MARK: The sweep

    /// Every row in `look`: one real export, then the page loop's drawing at
    /// every offset; what is wrong, by row and place.
    private func sweep(_ look: (name: String, options: ExportOptions)) async throws -> [String] {
        let options = look.options
        var failures: [String] = []
        for row in Self.rows {
            let words = Self.words(row.count)
            let ink = Self.resolved(row.ink(options), in: options)
            let document = await PDFExportManager.prepare(documentText: row.markdown(words.joined(separator: " ")),
                                                          options: options)
            let exported = try autoreleasepool {
                try Self.problems(try XCTUnwrap(PDFExportManager.generateMultiPagePDF(document)), count: row.count,
                                  copies: row.copies, ink: ink)
            }
            if !exported.isEmpty {
                failures.append("\(row.name), exported: \(exported.count) \(exported.prefix(3))")
            }
            let block = try XCTUnwrap(Self.target(document.blocks), row.name)
            if (PrintedCode.ink(for: block, options: options) != nil) != row.coloured {
                failures.append("\(row.name): coloured token by token \(!row.coloured), the row says \(row.coloured)")
            }
            for (x, y) in Self.offsets {
                let found = try autoreleasepool {
                    try Self.problems(Self.pageDrawing(block, options: options, x: x, y: y), count: row.count,
                                      copies: row.copies, ink: ink)
                }
                if !found.isEmpty {
                    failures.append("\(row.name) at x \(x), y \(y): \(found.count) \(found.prefix(3))")
                }
            }
        }
        return failures
    }

    /// A word not in its role's ink means a printed view draws its text in
    /// a group that lost its fill: see `testNoPrintedViewClipsAShapeOverText`
    /// for the rule and the remedy (shape the ground, never clip the text).
    private static let remedy = "a printed view lost its text's colour: never clip, mask or round a view that holds "
        + "Text in print; draw the rounded shape as its ground (`.background(RoundedRectangle(…).fill(…))`)"

    func testEveryPrintedViewKeepsItsInkInTheStandardLook() async throws {
        let failures = try await sweep(Self.looks()[0])
        XCTAssertEqual(failures, [], Self.remedy)
    }

    func testEveryPrintedViewKeepsItsInkInAutoLight() async throws {
        let failures = try await sweep(Self.looks()[1])
        XCTAssertEqual(failures, [], Self.remedy)
    }

    func testEveryPrintedViewKeepsItsInkInADarkTheme() async throws {
        let failures = try await sweep(Self.looks()[2])
        XCTAssertEqual(failures, [], Self.remedy)
    }
}

/// The page generator's measure pass learns a block's size from its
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
                                Self.showError(L10n.tr("Failed to generate PDF"))
            """), "Export as PDF reports it")
        XCTAssertTrue(source.contains("""
            guard let pdfData = PDFExportManager.generateMultiPagePDF(document, documentURL: documentURL) else {
                        slot.end()
                        showError(L10n.tr("Failed to render document for printing"))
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
            // Built part by part, each with its type: as one expression this
            // is more than the compiler of Xcode 16 (CI) type-checks in time.
            let paragraphs: [String] = (0..<count).map { (i: Int) -> String in "Paragraph \(i) with a few words in it." }
            let quote: [String] = (0..<300).map { (i: Int) -> String in "> quoted line \(i) of a long quote" }
            let rows: [String] = (0..<120).map { (i: Int) -> String in "| \(i) | b |" }
            let markdown: String = [paragraphs.joined(separator: "\n\n"), quote.joined(separator: "\n"),
                                    "| A | B |\n|---|---|\n" + rows.joined(separator: "\n") + "\n"].joined(separator: "\n\n")
            let document = await PDFExportManager.prepare(documentText: markdown, options: .standard())
            PrintedLayout.pool.reset()
            let pdf = try XCTUnwrap(PDFDocument(data: try XCTUnwrap(PDFExportManager.generateMultiPagePDF(document))))
            XCTAssertGreaterThan(PrintedLayout.pool.renders, 2 * document.blocks.count - 2,
                                 "\(count): every block measured and drawn through the pools")
            XCTAssertGreaterThan(pdf.pageCount, 3)
            XCTAssertEqual(PrintedLayout.pool.mostAlive, 0, "\(count) paragraphs: an earlier render's objects alive")
        }
    }

    /// (7) Every block is laid out ONCE per export:
    /// the renderer that measured it draws it, every slice of it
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
            // Built part by part, each with its type (the compiler of Xcode 16
            // on CI does not type-check it as one expression in time).
            let citing: [String] = (1...6).map { (i: Int) -> String in "Paragraph \(i) cites a note[^n\(i)] and goes on." }
            let more: [String] = (7...notes).map { (i: Int) -> String in "More text[^n\(i)]." }
            let noteTail: String = " is long enough to take two lines of the printed column, with a few more words in it to be sure of it."
            let definitions: [String] = (1...notes).map { (i: Int) -> String in "[^n\(i)]: Note \(i)" + noteTail }
            let blocksBetween: String = "- an item\n  - a nested item\n- another item\n\n```swift\nlet value = 42\n```\n\n"
                + "| A | B |\n|---|---|\n| 1 | 2 |"
            let markdown: String = [citing.joined(separator: "\n\n"), blocksBetween, more.joined(separator: "\n\n"),
                                    definitions.joined(separator: "\n")].joined(separator: "\n\n")
            let document = await PDFExportManager.prepare(documentText: markdown, options: .standard())
            let textBlocks = document.blocks.filter { if case .text = $0.content { return true } else { return false } }
            XCTAssertTrue(textBlocks.contains { $0.isFootnoteList })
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
    /// the export too (else the check could be dropped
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
/// through one: no word is printed on two pages,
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
    /// lines that hold an Arabic, Thai or Devanagari word:
    /// cut between lines at every page break. In these PDFKit's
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

    /// A font whose lines' ink touches (Hoefler Text until 1.17: SwiftUI gave
    /// it a line of exactly its type, a descender met the next line's
    /// ascender) has no gap to cut in: the cut goes through the hairline
    /// where the inks meet, never through the middle of a line, so every word
    /// is still printed on one page (the two lines at the cut are in both
    /// pages' text: the recorded limit). Since 1.17 print sets the window's
    /// line (`PrintedLineBox`), 3 pt taller for this face, and no installed
    /// face's Latin lines touch in it (measured 2026-12-05): the test now
    /// keeps that face's cut whole.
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
    /// cut (else ink outside PDFKit's glyph boxes went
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

    /// A block taller than a page starts where the reader is: a heading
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

    /// A long footnotes block (the release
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

    /// The text of the pages of a long paragraph:
    /// each word once, in order. PDFKit reads a glyph into a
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
    /// pitch, never larger (1.17): read from the exported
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

    /// A row taller than a page prints its cells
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

    /// A formula's taller line in one cell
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

    /// Under a header band of more than half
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

    /// Under a header band taller than a page
    /// (its own lines cut where the page ends: a recorded limit) a slice that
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

    /// A page that continues a row between its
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
    /// page it runs onto (else drawing that header could
    /// be dropped unseen): each page of the row starts with the header band,
    /// printed and in the page's text once.
    func testATallRowContinuesUnderItsHeaderOnEveryPage() async throws {
        let markdown = "| Hcolq | Hbodq |\n|---|---|\n| before | row |\n| " + words("rg", 900).joined(separator: " ")
            + " | " + words("sy", 300).joined(separator: " ") + " |\n| after | row |"
        let pdf = try await exported(markdown)
        let rowPages = Set(try printedPages(in: pdf, words: words("rg", 900)).values.flatMap { $0 })
        XCTAssertGreaterThan(rowPages.count, 2, "the row runs over pages")
        // As for blocks, so for rows: it starts on the page of the rows before it — that page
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

    /// A `<br>` breaks a cell's line in print as on screen, and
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
    /// that pinned one OS's PDFKit while CI runs another.
    /// (At 40 pt the system font's line boxes overlap; print draws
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

    /// A table whose rows are cut between their
    /// lines (`prefersCleanLineCuts`) ends a page at the last CLEAN line cut
    /// that fits within `minimumStartHere` of the room's end — two cells in
    /// different fonts share a clean gap only now and then, and a narrow gap
    /// between them puts a line in the text of both pages. A clean cut
    /// higher up is not taken (else page 1 of a table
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
        // it starts on this page, at its last line cut that fits (as a block
        // does), not at the row cut with 500 pt empty under it.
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

// MARK: - The window's line pitch on paper (1.17)

/// Print sets every line of text at the Compact window's pitch, whatever the
/// body face (`PrintedLineBox`, `PrintedLines`): until 1.17 a face TextKit
/// gives a taller line than SwiftUI (Helvetica, Palatino: 17 and 19 pt at
/// 14 pt in the window, 14 and 16 on paper) printed every line, and the space
/// around every block, closer than the window it was measured for. Faces are
/// found by their metrics on this Mac, never by name: the system face (both
/// boxes agree), the first installed face TextKit gives a few points more,
/// the first it gives much more, the first without Latin letters (TextKit
/// borrows a face for them and grows the line, SwiftUI keeps its own), and
/// the first Latin face TextKit grows for Chinese. The window's pitches are
/// read off TextKit layouts of the strings the measurer built for the
/// Compact window at the page's column; the printed ones off the exported
/// PDF (the bottom of each found word's box, per page).
@MainActor
final class PrintedLinePitchTests: XCTestCase {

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

    private static let bodySize = BlockLayout.Spacing.bodySize

    private static func words(_ tag: String, _ count: Int) -> String {
        Array(repeating: tag, count: count).joined(separator: " ")
    }

    /// Every printed kind of text, each in words of its own tag, long enough
    /// to wrap: front matter, two paragraphs, an item, an H1, an H2, a quote,
    /// an alert, a table cell, a code block (the code face) and a note.
    private static var everyKind: String {
        """
        ---
        title: \(words("Hfm", 40))
        ---

        \(words("Hpa", 60))

        \(words("Hpb", 60))

        - \(words("Hit", 60))

        # \(words("Hha", 16))

        ## \(words("Hhb", 18))

        > \(words("Hqu", 60))

        > [!NOTE]
        > \(words("Hal", 60))

        | Column | Two |
        |---|---|
        | \(words("Hce", 30)) | x |

        ```
        Hco one
        Hco two
        Hco three
        Hco four
        ```

        Text with a note[^1].

        [^1]: \(words("Hfn", 60))
        """
    }

    private static let kindTags = ["Hfm", "Hpa", "Hpb", "Hit", "Hha", "Hhb", "Hqu", "Hal", "Hce", "Hco", "Hfn"]

    /// `kindTags` but the table cell's: in a chosen face a cell prints in
    /// SwiftUI's own box, as before 1.17
    /// (`testATableCellPrintsInSwiftUIsOwnBoxAndKeepsItsLinks`).
    private static let kindTagsInAChosenFace = kindTags.filter { $0 != "Hce" }

    /// The letters of `everyKind`'s text.
    private static let latin = "HfmpabitqulcefmnoCwxT"

    // MARK: Faces, by their metrics

    private struct Face {
        let label: String
        let fonts: DocumentFonts
    }

    /// TextKit's pitch less SwiftUI's own for a line of `fonts`' body face
    /// (a space, and the face lending `borrowing` beside it) at the body size.
    private static func extra(_ fonts: DocumentFonts, borrowing: String = "") -> CGFloat {
        PrintedLineBox.textKitLine(fonts.appKit(size: bodySize), line: " " + borrowing).pitch
            - PrintedLineBox.swiftUILine(fonts.swiftUI(size: bodySize)).pitch
    }

    /// Whether `family`'s body face has a glyph of its own for every
    /// character of `text`.
    private static func hasGlyphs(_ family: String, for text: String) -> Bool {
        let units = Array(text.utf16)
        var glyphs = [CGGlyph](repeating: 0, count: units.count)
        return CTFontGetGlyphsForCharacters(DocumentFonts(body: family).appKit(size: bodySize) as CTFont,
                                            units, &glyphs, units.count)
    }

    private static func hasNone(_ family: String, of text: String) -> Bool {
        !text.unicodeScalars.contains { hasGlyphs(family, for: String($0)) }
    }

    private static var found: [String: Face] = [:]

    /// The first installed family (in name order) that `test` accepts; the
    /// case is skipped where none is (a face is the Mac's, not the code's).
    private static func firstFace(_ role: String, where test: (String) -> Bool) throws -> Face {
        if let known = found[role] { return known }
        guard let family = NSFontManager.shared.availableFontFamilies.sorted().first(where: {
            DocumentFonts.isInstalled($0) && test($0)
        }) else { throw XCTSkip("no installed face is \(role)") }
        let face = Face(label: "\(role) (\(family))", fonts: DocumentFonts(body: family))
        found[role] = face
        return face
    }

    private static func fewMore() throws -> Face {
        try firstFace("a Latin face TextKit gives 1 to 4.5 pt more a line") {
            hasGlyphs($0, for: latin) && (1..<4.5).contains(extra(DocumentFonts(body: $0)))
        }
    }

    private static func muchMore() throws -> Face {
        try firstFace("a Latin face TextKit gives 5 pt or more a line") {
            hasGlyphs($0, for: latin) && extra(DocumentFonts(body: $0)) >= 5
        }
    }

    private static func withoutLatin() throws -> Face {
        try firstFace("a face without Latin letters whose line TextKit grows by 1 pt or more for them") {
            hasGlyphs($0, for: " ") && hasNone($0, of: latin) && extra(DocumentFonts(body: $0), borrowing: "H") >= 1
        }
    }

    /// The code face is a setting of its own: a fixed-pitch face whose line
    /// TextKit makes taller than SwiftUI's at print's code size, by more than
    /// the half point the comparison allows.
    private static func codeFewMore() throws -> Face {
        let size = BlockLayout.PrintedCode.fontSize
        let role = "a fixed-pitch face TextKit gives 0.6 pt or more a line at print's code size"
        let face = try firstFace(role) { family in
            let fonts = DocumentFonts(code: family)
            let font = fonts.appKit(size: size, monospaced: true)
            return font.isFixedPitch && hasGlyphs(family, for: latin)
                && PrintedLineBox.textKitLine(font).pitch
                    - PrintedLineBox.swiftUILine(fonts.swiftUI(size: size, monospaced: true)).pitch >= 0.6
        }
        return Face(label: face.label, fonts: DocumentFonts(code: face.fonts.body))
    }

    private static func growsForChinese() throws -> Face {
        try firstFace("a Latin face without Chinese whose line TextKit grows by 1 pt or more for it") {
            hasGlyphs($0, for: latin) && hasNone($0, of: "漢字かな")
                && extra(DocumentFonts(body: $0), borrowing: "漢") - extra(DocumentFonts(body: $0)) >= 1
        }
    }

    // MARK: Reading lines

    /// The baselines `tag`'s words stand on in `pdf`, top to bottom, per page
    /// (PDF space), read off the INK: the bottom edge of each found word's
    /// first letter (an H, which stands on the baseline), to a fraction of a
    /// pixel at 4 px per point. PDFKit's word box is not used: it is the
    /// height of the word's whole text line, which a glyph of another face
    /// on it moves (a note's number in Al Tarikh's own digits beside its
    /// borrowed Latin letters: the first line read 2.6 pt low). Words within
    /// a point of each other are one line.
    private static func paperLines(_ pdf: PDFDocument, _ tag: String) -> [[CGFloat]] {
        var lines = [[CGFloat]](repeating: [], count: pdf.pageCount)
        var rasters: [Int: Raster] = [:]
        for selection in pdf.findString(tag, withOptions: [.literal]) {
            guard let page = selection.pages.first else { continue }
            let index = pdf.index(for: page)
            if rasters[index] == nil { rasters[index] = Raster(page) }
            guard let baseline = rasters[index]?.baseline(under: selection.bounds(for: page)) else { continue }
            lines[index].append(baseline)
        }
        return lines.map { merged($0.sorted(by: >)) }
    }

    /// A PDF page drawn in grey at 4 px per point.
    private struct Raster {
        let pixels: [UInt8]
        let width: Int
        let height: Int
        let bytesPerRow: Int
        let origin: CGPoint
        let scale: CGFloat = 4

        init?(_ page: PDFPage) {
            let box = page.bounds(for: .mediaBox)
            width = Int((box.width * scale).rounded(.up))
            height = Int((box.height * scale).rounded(.up))
            origin = box.origin
            guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                          space: CGColorSpaceCreateDeviceGray(),
                                          bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return nil }
            context.setFillColor(gray: 1, alpha: 1)
            context.fill(CGRect(x: 0, y: 0, width: width, height: height))
            context.scaleBy(x: scale, y: scale)
            context.translateBy(x: -box.minX, y: -box.minY)
            page.draw(with: .mediaBox, to: context)
            guard let data = context.data else { return nil }
            bytesPerRow = context.bytesPerRow
            pixels = Array(UnsafeBufferPointer(start: data.assumingMemoryBound(to: UInt8.self),
                                               count: bytesPerRow * height))
        }

        /// The darkest and the lightest pixel of row `y` (pixels from the
        /// page's bottom) between columns `xs`.
        private func extremes(_ y: Int, _ xs: ClosedRange<Int>) -> (dark: CGFloat, light: CGFloat) {
            let row = (height - 1 - y) * bytesPerRow
            var dark: UInt8 = 255, light: UInt8 = 0
            for x in xs {
                dark = min(dark, pixels[row + x])
                light = max(light, pixels[row + x])
            }
            return (CGFloat(dark), CGFloat(light))
        }

        /// The bottom and the top of the ink in the first quarter of `word`
        /// (its first letter), within `reach` points above and below its box:
        /// for a word alone on its line, nothing else is that close. PDF space.
        func ink(of word: CGRect, reach: CGFloat) -> (bottom: CGFloat, top: CGFloat)? {
            let left = max(0, Int(((word.minX - origin.x) * scale).rounded(.down)))
            let right = min(width - 1, Int(((word.minX + word.width / 4 - origin.x) * scale).rounded(.up)))
            let low = max(0, Int(((word.minY - reach - origin.y) * scale).rounded(.down)))
            let high = min(height - 1, Int(((word.maxY + reach - origin.y) * scale).rounded(.up)))
            guard left < right, low < high else { return nil }
            var bottom: Int?
            var top: Int?
            for y in low...high where extremes(y, left...right).dark < 128 {
                if bottom == nil { bottom = y }
                top = y
            }
            guard let bottom, let top else { return nil }
            return (origin.y + CGFloat(bottom) / scale, origin.y + CGFloat(top + 1) / scale)
        }

        /// The bottom edge of the ink of the first quarter of `word` (its
        /// first letter's left stem): from the word's middle down, row by
        /// row while there is ink (a tenth of the way from the ground to the
        /// stem's darkness), then the last row's covered part. Never past the
        /// gap under the baseline, so the next line's ink is never read.
        func baseline(under word: CGRect) -> CGFloat? {
            let left = max(0, Int(((word.minX - origin.x) * scale).rounded(.down)))
            let right = min(width - 1, Int(((word.minX + word.width / 4 - origin.x) * scale).rounded(.up)))
            let bottom = max(0, Int(((word.minY - origin.y) * scale).rounded(.down)))
            var y = min(height - 1, Int(((word.midY - origin.y) * scale).rounded()))
            guard left < right, bottom < y else { return nil }
            let (dark, ground) = extremes(y, left...right)
            guard ground - dark > 64 else { return nil }
            func ink(_ y: Int) -> CGFloat { (ground - extremes(y, left...right).dark) / (ground - dark) }
            while y - 1 >= bottom, ink(y - 1) >= 0.1 { y -= 1 }
            let covered = min(1, max(0, ink(y)))
            return origin.y + (CGFloat(y) + 1 - covered) / scale
        }
    }

    private static func merged(_ sorted: [CGFloat]) -> [CGFloat] {
        var lines: [[CGFloat]] = []
        for y in sorted {
            if let last = lines.last?.last, abs(last - y) < 1 {
                lines[lines.count - 1].append(y)
            } else {
                lines.append([y])
            }
        }
        return lines.map { $0.reduce(0, +) / CGFloat($0.count) }
    }

    private static func pitches(_ lines: [CGFloat]) -> [CGFloat] {
        zip(lines, lines.dropFirst()).map { abs($1 - $0) }
    }

    /// The baselines of the lines `tag`'s words stand on in `string`, laid
    /// out `width` wide by TextKit 1 as the window's text views do, top to
    /// bottom.
    private static func textKitLines(_ string: NSAttributedString, width: CGFloat, tag: String) -> [CGFloat] {
        let storage = NSTextStorage(attributedString: string)
        let layoutManager = NSLayoutManager()
        // The window's line rule (a line holding a sub- or superscript keeps the face's pitch, 1.18).
        layoutManager.delegate = TaskBoxLine.rule(for: string)
        let container = NSTextContainer(size: NSSize(width: width, height: .greatestFiniteMagnitude))
        container.lineFragmentPadding = 0
        layoutManager.addTextContainer(container)
        storage.addLayoutManager(layoutManager)
        layoutManager.ensureLayout(for: container)
        let ns = string.string as NSString
        var baselines: [CGFloat] = []
        var range = ns.range(of: tag)
        while range.location != NSNotFound {
            let glyph = layoutManager.glyphIndexForCharacter(at: range.location)
            baselines.append(layoutManager.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil).minY
                             + layoutManager.lineBaseline(atGlyph: glyph))
            let next = NSMaxRange(range)
            range = ns.range(of: tag, options: [], range: NSRange(location: next, length: ns.length - next))
        }
        return withExtendedLifetime(storage) { merged(baselines.sorted()) }
    }

    /// The Compact window's lines of each tag at the page's column (the
    /// strings the measurer built, laid out by TextKit), and the distance
    /// from the last baseline of `Hpa`'s paragraph to the first of `Hpb`'s.
    private static func window(_ markdown: String, fonts: DocumentFonts,
                               tags: [String]) -> (lines: [String: [CGFloat]], paragraphs: CGFloat?) {
        let theme = MarkdownTheme.cached(for: .light).resolvingFonts(defaults: fonts).withSpacing(.compact)
        let width = PrintableMath.columnWidth
        let blocks = MarkdownBlockParser(theme: theme, fontScale: 1).parse(markdown)
        let measured = BlockHeightMeasurer.measure(blocks: blocks, theme: theme, fontScale: 1, contentWidth: width,
                                                   math: .swiftMath)
        var lines: [String: [CGFloat]] = [:]
        var paragraphs: CGFloat?
        var firstParagraph: (row: Int, below: CGFloat)?
        for (row, block) in blocks.enumerated() {
            let inset = BlockLayout.ListInset.leading(listIndent: block.listIndent, contentWidth: width)
            var strings: [(NSAttributedString, CGFloat)] = []
            if let string = measured.converted[block.id] { strings.append((string, width - inset)) }
            if let table = measured.tables[block.id] { strings.append((table.string, width)) }
            for (string, stringWidth) in strings {
                // Print drops a note's back link (`FootnoteLinks.removingBackLinks`), a glyph of a borrowed face.
                let text = NSMutableAttributedString(attributedString: string)
                text.mutableString.replaceOccurrences(of: FootnoteLinks.backLinkText, with: "", options: [],
                                                      range: NSRange(location: 0, length: text.length))
                for tag in tags where lines[tag] == nil && text.string.contains(tag) {
                    let found = textKitLines(text, width: stringWidth, tag: tag)
                    lines[tag] = found
                    if tag == "Hpa", let last = found.last {
                        firstParagraph = (row, measured.table.heights[row] - last)
                    }
                    if tag == "Hpb", let first = found.first, let previous = firstParagraph, previous.row == row - 1 {
                        // Both rows' text views have the same top inset: it cancels.
                        paragraphs = previous.below + measured.table.spacing(row) + first
                    }
                }
            }
        }
        if tags.contains("Hco") {
            // The window's code is 13 pt, print's 11 by design: the code face's TextKit lines at print's size.
            let code = NSAttributedString(string: "Hco one\nHco two\nHco three\nHco four", attributes: [
                .font: fonts.appKit(size: BlockLayout.PrintedCode.fontSize, monospaced: true)
            ])
            lines["Hco"] = textKitLines(code, width: 1000, tag: "Hco")
        }
        return (lines, paragraphs)
    }

    /// Every tag's printed pitch is the window's within half a point (code:
    /// TextKit's at print's size, or SwiftUI's own where that is taller —
    /// print never sets lines closer than SwiftUI's own), and so is the
    /// distance between the two paragraphs (the space around a block).
    private func assertPrintedAtTheWindowsPitch(_ markdown: String, tags: [String], face: Face,
                                                file: StaticString = #filePath, line: UInt = #line) async throws {
        let document = await PDFExportManager.prepare(documentText: markdown, options: .standard(fonts: face.fonts))
        let pdf = try XCTUnwrap(PDFDocument(data: try XCTUnwrap(PDFExportManager.generateMultiPagePDF(document))),
                                file: file, line: line)
        let window = Self.window(markdown, fonts: face.fonts, tags: tags)
        let ownCodePitch = PrintedLineBox.swiftUILine(
            face.fonts.swiftUI(size: BlockLayout.PrintedCode.fontSize, monospaced: true)).pitch
        for tag in tags {
            var expected = Self.pitches(window.lines[tag] ?? [])
            if tag == "Hco" { expected = expected.map { max($0, ownCodePitch) } }
            let printed = Self.paperLines(pdf, tag).flatMap(Self.pitches)
            guard let pitch = expected.first, !printed.isEmpty else {
                XCTFail("\(face.label), \(tag): no lines to compare (window \(expected), paper \(printed))",
                        file: file, line: line)
                continue
            }
            XCTAssertLessThanOrEqual(expected.map { abs($0 - pitch) }.max() ?? 0, 0.5,
                                     "\(face.label), \(tag): the window's lines are even \(expected)", file: file, line: line)
            XCTAssertLessThanOrEqual(printed.map { abs($0 - pitch) }.max() ?? 0, 0.5,
                                     "\(face.label), \(tag): printed \(printed), window \(expected)", file: file, line: line)
        }
        guard tags.contains("Hpa"), tags.contains("Hpb") else { return }
        let first = Self.paperLines(pdf, "Hpa"), second = Self.paperLines(pdf, "Hpb")
        let windowGap = try XCTUnwrap(window.paragraphs, "\(face.label): the window's paragraphs", file: file, line: line)
        let page = try XCTUnwrap(first.lastIndex { !$0.isEmpty }, file: file, line: line)
        XCTAssertEqual(second.firstIndex { !$0.isEmpty }, page, "\(face.label): both paragraphs on one page",
                       file: file, line: line)
        let printedGap = try XCTUnwrap(first[page].last, file: file, line: line)
            - (try XCTUnwrap(second[page].first, file: file, line: line))
        XCTAssertEqual(printedGap, windowGap, accuracy: 0.5, "\(face.label): paragraph to paragraph",
                       file: file, line: line)
    }

    // MARK: Every kind, every face

    func testTheSystemFacePrintsEveryKindAtTheWindowsPitch() async throws {
        try await assertPrintedAtTheWindowsPitch(Self.everyKind, tags: Self.kindTags,
                                                 face: Face(label: "the system face", fonts: .system))
    }

    func testAFaceTextKitGivesAFewPointsMorePrintsEveryKindAtTheWindowsPitch() async throws {
        try await assertPrintedAtTheWindowsPitch(Self.everyKind, tags: Self.kindTagsInAChosenFace,
                                                 face: try Self.fewMore())
    }

    func testAFaceTextKitGivesMuchMorePrintsEveryKindAtTheWindowsPitch() async throws {
        try await assertPrintedAtTheWindowsPitch(Self.everyKind, tags: Self.kindTagsInAChosenFace,
                                                 face: try Self.muchMore())
    }

    /// A chosen code face: its code at TextKit's pitch, every other kind in
    /// the system face as before.
    func testAChosenCodeFacePrintsItsCodeAtTheWindowsPitch() async throws {
        try await assertPrintedAtTheWindowsPitch(Self.everyKind, tags: Self.kindTags, face: try Self.codeFewMore())
    }

    /// Latin text in a face that has no Latin letters: the window's lines
    /// are as tall as the borrowed face makes them, and so are the printed.
    func testLatinTextInAFaceWithoutLatinLettersPrintsEveryKindAtTheWindowsPitch() async throws {
        try await assertPrintedAtTheWindowsPitch(Self.everyKind, tags: Self.kindTagsInAChosenFace,
                                                 face: try Self.withoutLatin())
    }

    // MARK: Sub- and superscripts (#68 T2, 1.18)

    /// `count` words of `tag`, every fifth raised ("Hpa<sup>2</sup>") and
    /// every fifth lowered ("Hpa<sub>i</sub>"): most lines hold a script.
    private static func scripted(_ tag: String, _ count: Int) -> String {
        (0..<count).map { index -> String in
            switch index % 5 {
            case 2: return tag + "<sup>2</sup>"
            case 4: return tag + "<sub>i</sub>"
            default: return tag
            }
        }.joined(separator: " ")
    }

    /// `everyKind` with scripts among the words of every kind that draws
    /// inline HTML (not the front matter's value, not code).
    private static var everyKindWithScripts: String {
        """
        ---
        title: \(words("Hfm", 40))
        ---

        \(scripted("Hpa", 60))

        \(scripted("Hpb", 60))

        - \(scripted("Hit", 60))

        # \(scripted("Hha", 16))

        ## \(scripted("Hhb", 18))

        > \(scripted("Hqu", 60))

        > [!NOTE]
        > \(scripted("Hal", 60))

        | Column | Two |
        |---|---|
        | \(scripted("Hce", 30)) | x |

        ```
        Hco one
        Hco two
        Hco three
        Hco four
        ```

        Text with a note[^1].

        [^1]: \(scripted("Hfn", 60))
        """
    }

    /// A line holding a script prints at the window's pitch, where the line
    /// rule keeps the face's (`TaskBoxLine`): in every kind, in the system
    /// face and in faces TextKit gives more room.
    ///
    /// Not a table cell: it prints one `Text` in SwiftUI's own box, as since
    /// 1.17 (`testATableCellPrintsInSwiftUIsOwnBoxAndKeepsItsLinks`: line by
    /// line, a cell lost its links in PDFKit's reading order), and SwiftUI
    /// makes a cell's line holding a script taller (the system face at 14 pt:
    /// 20 against 17; `testACellsScriptPrintsInSwiftUIsOwnTallerLine`).
    func testTheSystemFacePrintsScriptsAtTheWindowsPitch() async throws {
        try await assertPrintedAtTheWindowsPitch(Self.everyKindWithScripts, tags: Self.kindTags.filter { $0 != "Hce" },
                                                 face: Face(label: "the system face", fonts: .system))
    }

    /// The known limit, pinned so a change shows: a table cell's line that
    /// holds a script prints taller than its plain lines (SwiftUI's own line
    /// for the raised run), the cell's other lines at the window's pitch.
    func testACellsScriptPrintsInSwiftUIsOwnTallerLine() async throws {
        let markdown = "| Column | Two |\n|---|---|\n| \(Self.scripted("Hce", 30)) | x |\n"
        let document = await PDFExportManager.prepare(documentText: markdown, options: .standard(fonts: .system))
        let pdf = try XCTUnwrap(PDFDocument(data: try XCTUnwrap(PDFExportManager.generateMultiPagePDF(document))))
        let printed = Self.paperLines(pdf, "Hce").flatMap(Self.pitches)
        let window = PrintedLineBox.textKitLine(DocumentFonts.system.appKit(size: Self.bodySize)).pitch
        XCTAssertFalse(printed.isEmpty, "the cell's lines are read")
        // A ceiling, never the defect itself: an OS whose SwiftUI prints the
        // window's pitch passes (the accepted limit is "never worse").
        XCTAssertTrue(printed.allSatisfy { $0 > window - 0.5 && $0 < window + 5 },
                      "a cell's script line: at most a few points taller than the window's \(window): \(printed)")
    }

    /// The tags never print: every kind prints its scripts' characters and
    /// no `<sup>` / `<sub>`.
    func testScriptsPrintWithoutTheirTags() async throws {
        let document = await PDFExportManager.prepare(documentText: Self.everyKindWithScripts,
                                                      options: .standard(fonts: .system))
        let pdf = try XCTUnwrap(PDFDocument(data: try XCTUnwrap(PDFExportManager.generateMultiPagePDF(document))))
        let text = try XCTUnwrap(pdf.string)
        for tag in ["<sup>", "</sup>", "<sub>", "</sub>"] {
            XCTAssertFalse(text.contains(tag), "\(tag) printed")
        }
        for tag in Self.kindTags {
            XCTAssertTrue(text.contains(tag), "\(tag)'s words printed")
        }
    }

    /// A script prints where the window draws it: raised +5 pt and lowered
    /// −2 pt at the body's 14 pt (+0.36 / −0.14 em, whole points), 0.75 of
    /// the text's size — read off the INK of each word's first letter, an H.
    func testAScriptPrintsRaisedOrLoweredAndSmaller() async throws {
        for face in [Face(label: "the system face", fonts: .system), try Self.fewMore()] {
            let markdown = "Hxa<sup>Hxb</sup> and Hxc<sub>Hxd</sub>"
            let document = await PDFExportManager.prepare(documentText: markdown, options: .standard(fonts: face.fonts))
            let pdf = try XCTUnwrap(PDFDocument(data: try XCTUnwrap(PDFExportManager.generateMultiPagePDF(document))))
            let page = try XCTUnwrap(pdf.page(at: 0))
            let raster = try XCTUnwrap(Raster(page))
            func ink(_ word: String) throws -> (bottom: CGFloat, top: CGFloat) {
                let found = try XCTUnwrap(pdf.findString(word, withOptions: [.literal]).first, "\(face.label): \(word)")
                return try XCTUnwrap(raster.ink(of: found.bounds(for: page), reach: 8), "\(face.label): \(word)'s ink")
            }
            let (text, raised) = (try ink("Hxa"), try ink("Hxb"))
            let (other, lowered) = (try ink("Hxc"), try ink("Hxd"))
            XCTAssertEqual(text.bottom, other.bottom, accuracy: 0.3, "\(face.label): one baseline")
            XCTAssertEqual(raised.bottom - text.bottom, 5, accuracy: 0.5, "\(face.label): raised")
            XCTAssertEqual(lowered.bottom - other.bottom, -2, accuracy: 0.5, "\(face.label): lowered")
            let size = (raised.top - raised.bottom) / (text.top - text.bottom)
            XCTAssertEqual(size, 0.75, accuracy: 0.06, "\(face.label): the raised word's size")
        }
    }

    func testAFaceTextKitGivesAFewPointsMorePrintsScriptsAtTheWindowsPitch() async throws {
        try await assertPrintedAtTheWindowsPitch(Self.everyKindWithScripts, tags: Self.kindTagsInAChosenFace,
                                                 face: try Self.fewMore())
    }

    func testAFaceTextKitGivesMuchMorePrintsScriptsAtTheWindowsPitch() async throws {
        try await assertPrintedAtTheWindowsPitch(Self.everyKindWithScripts, tags: Self.kindTagsInAChosenFace,
                                                 face: try Self.muchMore())
    }

    /// A line that STARTS with a script stands on the window's baseline too
    /// (a line `Text` is placed by its first baseline, the line's own, not
    /// the raised run's), and so does one that ends with a script.
    func testALineAScriptStartsOrEndsPrintsAtTheWindowsPitch() async throws {
        let markdown = ["Hsl one, a plain line", "<sup>*</sup> Hsl two, raised at its start",
                        "<sub>2</sub> Hsl three, lowered at its start", "Hsl four, raised at its end<sup>2</sup>",
                        "Hsl five, lowered at its end<sub>i</sub>", "Hsl six, a plain line"].joined(separator: "  \n")
        for face in [Face(label: "the system face", fonts: .system), try Self.fewMore()] {
            try await assertPrintedAtTheWindowsPitch(markdown, tags: ["Hsl"], face: face)
        }
    }

    /// A paragraph mostly in Chinese (kinds2.md's line) prints as before
    /// 1.17, one `Text` in SwiftUI's own box, even in a Latin face whose
    /// window lines the borrowed face makes a point or more taller (the
    /// control): with that room between its lines PDFKit ended a line at
    /// every wrap, and a copy or a search broke "漢字⏎かな漢字" (the PDF's
    /// text is compared in the corpus run, where the face is Hiragino
    /// Sans). Printed, its lines stay closer than the window's (the
    /// window's pitch is for 1.18); in the system face (whose lines TextKit
    /// keeps for Chinese too) nothing moves.
    func testTextInAScriptWrittenWithoutSpacesPrintsInSwiftUIsOwnBox() async throws {
        let chinese = (0..<40).map { _ in "Hcj 漢字かな漢字" }.joined(separator: " ")
        let face = try Self.growsForChinese()
        XCTAssertGreaterThanOrEqual(Self.extra(face.fonts, borrowing: "漢") - Self.extra(face.fonts), 1,
                                    "\(face.label): the control")
        let document = await PDFExportManager.prepare(documentText: chinese, options: .standard(fonts: face.fonts))
        let pdf = try XCTUnwrap(PDFDocument(data: try XCTUnwrap(PDFExportManager.generateMultiPagePDF(document))))
        let window = Self.pitches(Self.window(chinese, fonts: face.fonts, tags: ["Hcj"]).lines["Hcj"] ?? [])
        let printed = Self.paperLines(pdf, "Hcj").flatMap(Self.pitches)
        let label = "\(face.label): window \(window), paper \(printed)"
        XCTAssertGreaterThan(printed.count, 1, "\(label): the paragraph wraps")
        XCTAssertLessThan(printed.max() ?? .infinity, (window.min() ?? 0) - 0.5, label)
        try await assertPrintedAtTheWindowsPitch(chinese, tags: ["Hcj"], face: Face(label: "the system face", fonts: .system))
    }

    /// ASCII text skips the glyph lookup only in a face with every
    /// printable ASCII glyph (`PrintedLineBox.borrows`): spaces and control
    /// characters are never borrowed, Chinese is, and Latin text in a face
    /// without Latin letters is.
    func testASCIITextIsBorrowedOnlyWhereTheFaceLacksItsGlyphs() throws {
        let latin = try Self.growsForChinese(), without = try Self.withoutLatin()
        for fonts in [latin.fonts, DocumentFonts.system] {
            XCTAssertFalse(PrintedLineBox.borrows("Plain text,\tand a line\nbreak", font: fonts.appKit(size: Self.bodySize)))
            XCTAssertTrue(PrintedLineBox.borrows("Plain text 漢", font: fonts.appKit(size: Self.bodySize)))
        }
        XCTAssertTrue(PrintedLineBox.borrows("Plain text", font: without.fonts.appKit(size: Self.bodySize)),
                      without.label)
    }

    /// One borrowed glyph in a paragraph (an emoji) grows one window line,
    /// not all of them: the paragraph keeps its face's own box. Text mostly
    /// borrowed takes the borrowed face's taller one.
    func testOneBorrowedGlyphKeepsTheFacesOwnBoxAndMostlyBorrowedTextTakesTheBorrowedOne() throws {
        let face = try Self.fewMore()
        func box(_ text: String) -> PrintedLineBox {
            var attributed = AttributedString(text)
            attributed.setDualFont(size: Self.bodySize, fonts: face.fonts)
            return PrintedLineBox.of(attributed)
        }
        let own = box(Self.words("Hng", 60))
        XCTAssertNotEqual(own, .none, "\(face.label): TextKit's own box is the taller one")
        XCTAssertEqual(box(Self.words("Hng", 30) + " 😀 " + Self.words("Hng", 30)), own, face.label)
        XCTAssertGreaterThan(box(String(repeating: "😀", count: 40) + " Hng").spacing, own.spacing, face.label)
    }

    /// A line with nothing of the face's own on it — a thematic break's
    /// dashes in a face without box drawing — is in the window as tall as
    /// the lending face alone makes it, and never prints taller (nor shorter
    /// than SwiftUI's own line, which it cannot). In the system face that
    /// window line is the shorter one (16.4 pt against 17 at 14 pt, measured
    /// 2026-12-05), so the rule prints as before. Negative control: the
    /// lending face beside a space of the face's own (the line of a text
    /// that has a letter of its own) is the taller line; that box printed
    /// the system face's rule 0.4 pt lower.
    func testALineOfOnlyBorrowedCharactersPrintsNoTallerThanTheWindowsLine() throws {
        let rule = String(repeating: "─", count: 32)
        let dash = Array("─".utf16)
        var lendingFaces = 0
        for face in [Face(label: "the system face", fonts: .system), try Self.fewMore(), try Self.muchMore()] {
            let font = face.fonts.appKit(size: Self.bodySize)
            var attributed = AttributedString(rule)
            attributed.setDualFont(size: Self.bodySize, fonts: face.fonts)
            let window = Self.windowPitch(rule, font: font)
            let paper = PrintedLineBox.swiftUILine(face.fonts.swiftUI(size: Self.bodySize)).pitch
            let printed = paper + PrintedLineBox.of(attributed).spacing
            XCTAssertEqual(printed, max(window, paper), accuracy: 0.01,
                           "\(face.label): the rule's window line \(window), SwiftUI's \(paper)")
            var glyphs = [CGGlyph](repeating: 0, count: dash.count)
            guard !CTFontGetGlyphsForCharacters(font as CTFont, dash, &glyphs, dash.count) else { continue }
            lendingFaces += 1
            let beside = PrintedLineBox.textKitLine(font, line: " ─").pitch
            XCTAssertGreaterThan(beside, window + 0.1, "\(face.label): a space of its own beside the lent dash")
        }
        XCTAssertGreaterThan(lendingFaces, 0, "a face without box drawing among the faces tried")
        var system = AttributedString(rule)
        system.setDualFont(size: Self.bodySize, fonts: .system)
        XCTAssertEqual(PrintedLineBox.of(system), .none, "the system face's rule prints as before")
    }

    /// A quote's or an alert's run that holds a thematic break besides text
    /// (`qr1.md`, `qr2.md`, `rl1.md`): the rule's dashes do not vote for
    /// the run's line, so in the system face the run prints in its own box,
    /// as it printed before; the lent dash beside the run's own letters
    /// gave every line of the run 0.39 pt more. The control: that line —
    /// a space of the face's own beside the lent dash — is the taller one.
    /// Text a face borrows for keeps the lending face's line (Hebrew in the
    /// system face: the accepted heading change).
    func testARuleInAQuoteOrAnAlertRunLeavesTheSystemFacesRunInItsOwnBox() throws {
        let options = ExportOptions.standard(fonts: .system)
        let renderer = MarkdownRenderer(theme: options.theme)
        let font = DocumentFonts.system.appKit(size: Self.bodySize)
        // The system font lends the rule's dash and Hebrew (macOS 27); one that holds them itself lends nothing.
        for character in ["\u{2500}", "\u{05E9}"] {
            var units = Array(character.utf16), glyphs = [CGGlyph](repeating: 0, count: units.count)
            if CTFontGetGlyphsForCharacters(font as CTFont, &units, &glyphs, units.count) {
                throw XCTSkip("the system font holds \(character) itself")
            }
        }
        let quotes = [("a line and a rule", "zeta\n   ***"), ("an item and a rule", "- eta\n  ***"),
                      ("a rule between lines", "nu\n\n* * *\n\nxi"),
                      ("a rule between items", "- an item in an alert\n  ___\n- another item")]
        for (name, content) in quotes {
            let runs = PrintedText.quoteRuns(renderer.printedQuotedBody(content)).compactMap { line -> AttributedString? in
                if case .text(let text) = line { return text }
                return nil
            }
            XCTAssertTrue(runs.contains { $0.characters.contains("─") }, "\(name): a run holds the rule")
            for run in runs {
                let text = String(run.characters)
                XCTAssertEqual(PrintedLineBox.of(run), .none, "\(name): \(text)")
                if text.contains(where: \.isLetter) {
                    XCTAssertEqual(PrintedLineBox.windowLine(text, font: font), " ", "\(name): \(text)")
                }
            }
        }
        XCTAssertGreaterThan(PrintedLineBox.textKitLine(font, line: " ─").pitch,
                             PrintedLineBox.swiftUILine(DocumentFonts.system.swiftUI(size: Self.bodySize)).pitch + 0.1,
                             "the control: a space beside the lent dash")
        XCTAssertEqual(PrintedLineBox.windowLine("שלום עולם", font: font), " ש", "Hebrew in the system face")
    }

    /// The distance between two lines of `text` set in `font`, as TextKit
    /// lays them out at a width they fit.
    private static func windowPitch(_ text: String, font: NSFont) -> CGFloat {
        let storage = NSTextStorage(string: text + "\n" + text, attributes: [.font: font])
        let layoutManager = NSLayoutManager()
        let container = NSTextContainer(size: NSSize(width: 2000, height: CGFloat.greatestFiniteMagnitude))
        container.lineFragmentPadding = 0
        layoutManager.addTextContainer(container)
        storage.addLayoutManager(layoutManager)
        layoutManager.ensureLayout(for: container)
        let first = layoutManager.lineFragmentRect(forGlyphAt: 0, effectiveRange: nil)
        let second = layoutManager.lineFragmentRect(
            forGlyphAt: layoutManager.glyphIndexForCharacter(at: (text as NSString).length + 1), effectiveRange: nil)
        return second.minY - first.minY
    }

    // MARK: Negative control

    /// The reading above tells SwiftUI's own lines from the window's: a bare
    /// `Text` of a face TextKit gives more prints at SwiftUI's pitch, a point
    /// or more off the window's; the same text in `PrintedLines` prints at
    /// the window's.
    func testTheReadingTellsSwiftUIsOwnLinesFromTheWindows() throws {
        for face in [try Self.fewMore(), try Self.muchMore()] {
            var attributed = AttributedString(Self.words("Hng", 80))
            attributed.setDualFont(size: Self.bodySize, fonts: face.fonts)
            let window = PrintedLineBox.textKitLine(face.fonts.appKit(size: Self.bodySize)).pitch
            let boxed = try Self.renderedPitches(PrintedLines(attributed), tag: "Hng")
            let bare = try Self.renderedPitches(Text(attributed), tag: "Hng")
            XCTAssertFalse(boxed.isEmpty || bare.isEmpty, "\(face.label): lines read (\(boxed), \(bare))")
            XCTAssertLessThanOrEqual(boxed.map { abs($0 - window) }.max() ?? .infinity, 0.5,
                                     "\(face.label): in its line box \(boxed), window \(window)")
            XCTAssertGreaterThanOrEqual(bare.map { abs($0 - window) }.min() ?? 0, 1,
                                        "\(face.label): a bare Text \(bare), window \(window)")
        }
    }

    /// `view` drawn into a PDF page at the page's column, its `tag` lines' pitches.
    private static func renderedPitches<V: View>(_ view: V, tag: String) throws -> [CGFloat] {
        paperLines(try renderedPDF(view), tag).flatMap(pitches)
    }

    /// `view` drawn into a one-page PDF at the page's column.
    private static func renderedPDF<V: View>(_ view: V) throws -> PDFDocument {
        let renderer = ImageRenderer(content: view.frame(width: PrintableMath.columnWidth, alignment: .leading))
        let data = NSMutableData()
        renderer.render { size, draw in
            var box = CGRect(origin: .zero, size: size)
            guard let consumer = CGDataConsumer(data: data as CFMutableData),
                  let context = CGContext(consumer: consumer, mediaBox: &box, nil) else { return }
            context.beginPDFPage(nil)
            draw(context)
            context.endPDFPage()
            context.closePDF()
        }
        return try XCTUnwrap(PDFDocument(data: data as Data))
    }

    /// An item's face and lines are read once for its text, not once per
    /// ask (1.18): its text is asked for its marker's box and for its own
    /// (and SwiftUI may build the rows more than once), and each ask read
    /// the text again — four reads per item, 0.8 s of a 381-page export.
    /// The answers stay the ones the text gives (`PrintedLineBox.measured`).
    ///
    /// The bound is what the memo guarantees whatever order SwiftUI builds
    /// the rows in: the two asks of one build of an item come one right
    /// after the other (the marker's box, then its text, in one piece), so
    /// the second is never read — at most half the asks read, plus the
    /// heading's, asked alone. This macOS builds each row twice in a row
    /// (one read per item); another may build all the rows and then all
    /// again (two). Without the memo every ask reads.
    func testAListItemsFaceIsReadOncePerTextNotOncePerAsk() async throws {
        let items = 40
        let markdown = "# Items\n\n" + (0..<items).map {
            "- item \($0) with [a link](https://example.com/\($0)) — and words"
        }.joined(separator: "\n") + "\n"
        let document = await PDFExportManager.prepare(documentText: markdown, options: .standard())
        PrintedLineBox.facesAsked.reset()
        PrintedLineBox.facesRead.reset()
        _ = try XCTUnwrap(PDFExportManager.generateMultiPagePDF(document))
        let asked = PrintedLineBox.facesAsked.count, read = PrintedLineBox.facesRead.count
        XCTAssertGreaterThanOrEqual(asked, 2 * items,
                                    "every item's text asked for its marker's box and its own: \(asked) asks, "
                                        + "\(items) items")
        XCTAssertLessThanOrEqual(read * 2, asked + 4,
                                 "at most one read per pair of asks, plus the heading's: \(read) reads of "
                                    + "\(asked) asks, \(items) items")
        // The same text, asked again, gives the same face and lines.
        var item = AttributedString("item 1 with a link — and words")
        item.setDualFont(size: Self.bodySize, fonts: .system)
        let first = try XCTUnwrap(PrintedLineBox.measured(item)), again = try XCTUnwrap(PrintedLineBox.measured(item))
        XCTAssertEqual(first.dominant.text, again.dominant.text)
        XCTAssertEqual(first.dominant.appKit, again.dominant.appKit)
        XCTAssertEqual(first.lines?.box, again.lines?.box)
        XCTAssertEqual(PrintedLineBox.of(item), first.lines?.box)
    }

    /// A text equal to the last one asked but for its scalars (a precomposed
    /// letter where the last had a letter and a combining accent) is read
    /// again: its face is chosen by scalar counts and its line by its own
    /// characters.
    func testATextWithOtherScalarsIsReadAgain() throws {
        var precomposed = AttributedString("caf\u{E9} au lait")
        precomposed.setDualFont(size: Self.bodySize, fonts: .system)
        var decomposed = AttributedString("cafe\u{301} au lait")
        decomposed.setDualFont(size: Self.bodySize, fonts: .system)
        PrintedLineBox.facesRead.reset()
        let one = try XCTUnwrap(PrintedLineBox.measured(precomposed))
        let other = try XCTUnwrap(PrintedLineBox.measured(decomposed))
        XCTAssertEqual(PrintedLineBox.facesRead.count, 2, "both read")
        XCTAssertEqual(Array(one.dominant.text.unicodeScalars), Array("caf\u{E9} au lait".unicodeScalars))
        XCTAssertEqual(Array(other.dominant.text.unicodeScalars), Array("cafe\u{301} au lait".unicodeScalars))
        _ = PrintedLineBox.measured(decomposed)
        XCTAssertEqual(PrintedLineBox.facesRead.count, 2, "the same text again: not read")
    }
}

// MARK: - A mixed paragraph, line by line (1.17)

/// A paragraph whose lines are not all its face's — inline code, a formula,
/// a link, bold and italic, an emoji, Chinese — in a face whose line
/// TextKit and SwiftUI make differently prints line by line as TextKit
/// breaks it at the printed column (`PrintedLines.windowLines`): until then
/// one `Text` in the face's box printed a Helvetica line with inline code
/// 2 pt taller than the window's and an emoji line 6 pt shorter. Each line
/// on the window's line, the PDF's text as the one `Text` gave it, a
/// wrapped link clickable on both pieces, the page cut between lines, the
/// block exactly as tall as its lines.
extension PrintedLinePitchTests {

    /// The kinds a paragraph prints in, each a letter of its words' tag:
    /// p paragraph, i item, q quote, a alert, n note, d definition, c cell.
    private static let mixedKinds: [Character] = ["p", "i", "q", "a", "n", "d", "c"]

    /// What makes a line other than the face's own: c inline code,
    /// f formula, l link, b bold and italic, e emoji, j Chinese.
    private static let mixedContents: [Character] = ["c", "f", "l", "b", "e", "j"]

    private static func mixedPiece(_ content: Character, _ tag: String) -> String {
        switch content {
        case "c": return "`code`"
        case "f": return "$x^2$"
        case "l": return "[\(tag) \(tag)](https://example.com/\(tag))"
        case "b": return "**\(tag)** *\(tag)*"
        case "e": return "😀"
        default: return "漢字"
        }
    }

    /// Nine groups of five `tag` words, the piece after the fourth.
    private static func mixedText(_ tag: String, _ content: Character) -> String {
        (0..<9).map { _ in "\(words(tag, 4)) \(mixedPiece(content, tag)) \(tag)" }.joined(separator: " ")
    }

    /// How many words `tag` prints (a link's address is not printed).
    private static func mixedWordCount(_ content: Character) -> Int {
        9 * (content == "l" || content == "b" ? 7 : 5)
    }

    /// Every kind with every content, one paragraph each, tagged
    /// kind-and-content (`Hqe`: a quote with emoji).
    private static var mixedDocument: String {
        taggedDocument(kinds: mixedKinds, contents: mixedContents, text: mixedText)
    }

    /// `kinds` x `contents`, one paragraph each, tagged kind-and-content,
    /// its words `text(tag, content)` (h: a heading of its own, `mixedKinds`
    /// has none).
    private static func taggedDocument(kinds: [Character], contents: [Character],
                                       text makeText: (String, Character) -> String) -> String {
        var blocks: [String] = [], notes: [String] = []
        for kind in kinds {
            for content in contents {
                let tag = "H\(kind)\(content)"
                let text = makeText(tag, content)
                switch kind {
                case "p": blocks.append(text)
                case "h": blocks.append("## " + text)
                case "i": blocks.append("- " + text)
                case "q": blocks.append("> " + text)
                case "a": blocks.append("> [!NOTE]\n> " + text)
                case "n":
                    let number = notes.count + 1
                    blocks.append("Note \(number)[^\(number)].")
                    notes.append("[^\(number)]: " + text)
                case "d": blocks.append("Term\n: " + text)
                default: blocks.append("| Column | Two |\n|---|---|\n| \(text) | x |")
                }
            }
        }
        return (blocks + notes).joined(separator: "\n\n")
    }

    private static var mixedTags: [String] {
        mixedKinds.flatMap { kind in mixedContents.map { "H\(kind)\($0)" } }
    }

    /// The baselines of each tag's lines in the Compact window's strings
    /// (the measurer's) as TextKit breaks them at the column print breaks
    /// them at: the window's own width where print's is the same
    /// (paragraphs, items, notes, definitions, alerts), print's where the
    /// standard look prints narrower by design — a quote in its box (8 pt
    /// less than the window's), a cell in its equal column (the cell's
    /// paragraph alone, as print lays it out). With each line, how far the
    /// picture print draws for a formula on it rises above it
    /// (`textKitLinesAndRises`; a cell's: none, it is not compared).
    private static func windowLinesAtPrintColumns(_ markdown: String, fonts: DocumentFonts,
                                                  tags: [String], growsDown: Bool = false) -> [String: WindowLines] {
        let theme = MarkdownTheme.cached(for: .light).resolvingFonts(defaults: fonts).withSpacing(.compact)
        let width = PrintableMath.columnWidth
        let blocks = MarkdownBlockParser(theme: theme, fontScale: 1).parse(markdown)
        let measured = BlockHeightMeasurer.measure(blocks: blocks, theme: theme, fontScale: 1, contentWidth: width,
                                                   math: .swiftMath)
        var lines: [String: WindowLines] = [:]
        for block in blocks {
            var column = width - BlockLayout.ListInset.leading(listIndent: block.listIndent, contentWidth: width)
            switch block.content {
            case .blockquote(_, let level): column = PrintableQuotedFormula.bodyWidth(level: level)
            case .alert: column = BlockLayout.Alert.bodyWidth(contentWidth: width)
            default: break
            }
            if let string = measured.converted[block.id] {
                // Print drops a note's back link (`FootnoteLinks.removingBackLinks`).
                let text = NSMutableAttributedString(attributedString: string)
                text.mutableString.replaceOccurrences(of: FootnoteLinks.backLinkText, with: "", options: [],
                                                      range: NSRange(location: 0, length: text.length))
                for tag in tags where lines[tag] == nil && text.string.contains(tag) {
                    lines[tag] = textKitLinesAndRises(text, width: column, tag: tag, growsDown: growsDown)
                }
            }
            if let table = measured.tables[block.id] {
                let all = table.string.string as NSString
                for tag in tags where lines[tag] == nil && all.contains(tag) {
                    let cell = NSMutableAttributedString(
                        attributedString: table.string.attributedSubstring(from: all.paragraphRange(for: all.range(of: tag))))
                    cell.removeAttribute(.paragraphStyle, range: NSRange(location: 0, length: cell.length))
                    let baselines = textKitLines(cell, width: PrintedGrid<Text>.cellTextWidth(width: width, columns: 2),
                                                 tag: tag)
                    lines[tag] = WindowLines(baselines: baselines, rises: baselines.map { _ in 0 })
                }
            }
        }
        return lines
    }

    /// A tag's lines in the window's text: top to bottom, each line's
    /// baseline and how far the picture print draws for the formulas on it
    /// rises above it (0 where the window's line holds it).
    private struct WindowLines {
        let baselines: [CGFloat]
        let rises: [CGFloat]
        /// How far the picture print draws for the formulas on each line
        /// hangs below the line's own bottom (`growsDown` callers only; empty:
        /// none).
        var drops: [CGFloat] = []
    }

    /// `textKitLines`, with each line's rise: the top of the picture the page
    /// draws for a formula on the line — on its own baseline, `descent` below
    /// it (`PrintedFormula.inline`: the window's picture, typeset the same) —
    /// above the line's own top (its baseline's offset in its fragment), as
    /// far as it is higher. A printed line is the window's line grown by what
    /// its drawn picture needs (`PrintableMath.text`); the picture never hangs
    /// lower than the window's box for it here, so a line grows only upwards.
    ///
    /// `growsDown`: the formulas may hang lower on paper than the window's
    /// box for them (a fraction's denominator: the window centres the
    /// picture on the cap height, the page draws it `descent` below its
    /// baseline), and each line also says how far its drawn picture hangs
    /// below its own bottom (`WindowLines.drops`); without it that is
    /// asserted never to happen.
    private static func textKitLinesAndRises(_ string: NSAttributedString, width: CGFloat,
                                             tag: String, growsDown: Bool = false) -> WindowLines {
        let storage = NSTextStorage(attributedString: string)
        let layoutManager = NSLayoutManager()
        let container = NSTextContainer(size: NSSize(width: width, height: .greatestFiniteMagnitude))
        container.lineFragmentPadding = 0
        layoutManager.addTextContainer(container)
        storage.addLayoutManager(layoutManager)
        layoutManager.ensureLayout(for: container)
        let ns = string.string as NSString
        var found: [(baseline: CGFloat, rise: CGFloat, drop: CGFloat)] = []
        var range = ns.range(of: tag)
        while range.location != NSNotFound {
            let glyph = layoutManager.glyphIndexForCharacter(at: range.location)
            var glyphs = NSRange()
            let fragment = layoutManager.lineFragmentRect(forGlyphAt: glyph, effectiveRange: &glyphs)
            let top = layoutManager.location(forGlyphAt: glyph).y
            var rise: CGFloat = 0
            var drop: CGFloat = 0
            let characters = layoutManager.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
            string.enumerateAttribute(.attachment, in: characters) { value, at, _ in
                guard let attachment = value as? FittingMathAttachment,
                      let latex = string.attribute(.qmdInlineMathSource, at: at.location, effectiveRange: nil)
                        as? String else { return }
                // Typeset at the size of the text it stands in (a note's is smaller).
                let neighbour = at.location > 0 ? at.location - 1 : NSMaxRange(at)
                let size = (string.attribute(.font, at: neighbour, effectiveRange: nil) as? NSFont)?.pointSize
                    ?? BlockLayout.Spacing.bodySize
                guard let drawn = MathFormula.render(latex, fontSize: size, textColor: .black, background: .white,
                                                     labelMode: .text, textAlignment: .left) else {
                    XCTFail("\(tag): \(latex) typesets"); return
                }
                XCTAssertEqual(drawn.image.size, attachment.image?.size,
                               "\(tag): \(latex) is drawn at the window's size")
                if !growsDown {
                    XCTAssertLessThanOrEqual(drawn.descent, -attachment.bounds.minY + 0.01,
                                             "\(tag): \(latex) hangs no lower on paper than in the window")
                }
                rise = max(rise, drawn.image.size.height - drawn.descent - top)
                drop = max(drop, drawn.descent - (fragment.height - top))
            }
            found.append((fragment.minY + top, rise, drop))
            let next = NSMaxRange(range)
            range = ns.range(of: tag, options: [], range: NSRange(location: next, length: ns.length - next))
        }
        // One line per baseline, as `merged` makes them.
        var lines: [(baselines: [CGFloat], rise: CGFloat, drop: CGFloat)] = []
        for line in found.sorted(by: { $0.baseline < $1.baseline }) {
            if let last = lines.last?.baselines.last, abs(last - line.baseline) < 1 {
                lines[lines.count - 1].baselines.append(line.baseline)
                lines[lines.count - 1].rise = max(lines[lines.count - 1].rise, line.rise)
                lines[lines.count - 1].drop = max(lines[lines.count - 1].drop, line.drop)
            } else {
                lines.append(([line.baseline], line.rise, line.drop))
            }
        }
        return withExtendedLifetime(storage) {
            WindowLines(baselines: lines.map { $0.baselines.reduce(0, +) / CGFloat($0.baselines.count) },
                        rises: lines.map(\.rise), drops: growsDown ? lines.map(\.drop) : [])
        }
    }

    /// Every tag's printed lines are the window's lines (as many, each
    /// pitch within half a point, page by page: a page break takes one
    /// pitch away) and every word of it is printed exactly once — none lost,
    /// none twice where a page is cut. A line whose drawn formula rises above
    /// the window's line is that much taller, no more (`WindowLines.rises`):
    /// the page never draws a formula into the line above. A cell and a
    /// paragraph with Chinese keep one `Text`
    /// (`testATableCellPrintsInSwiftUIsOwnBoxAndKeepsItsLinks`,
    /// `testAParagraphInAScriptWrittenWithoutSpacesKeepsOneText`): their
    /// words only.
    ///
    /// `markdown` / `tags` / `wordCount`: another document of tagged kinds
    /// (`mixedDocument` by default); `growsDown`: its formulas may hang lower
    /// on paper than in the window (`textKitLinesAndRises`), and a line is
    /// then also grown by what the picture on the line above needs below it.
    private func assertPrintedOnTheWindowsLines(_ face: Face, markdown: String? = nil, tags: [String]? = nil,
                                                wordCount: ((Character) -> Int)? = nil, growsDown: Bool = false,
                                                file: StaticString = #filePath, line: UInt = #line) async throws {
        let markdown = markdown ?? Self.mixedDocument, tags = tags ?? Self.mixedTags
        let wordCount = wordCount ?? Self.mixedWordCount
        XCTAssertEqual(BlockLayout.Alert.bodyWidth(contentWidth: PrintableMath.columnWidth),
                       PrintableQuotedFormula.bodyWidth(level: 0), "an alert prints at the window's width",
                       file: file, line: line)
        let document = await PDFExportManager.prepare(documentText: markdown, options: .standard(fonts: face.fonts))
        let pdf = try XCTUnwrap(PDFDocument(data: try XCTUnwrap(PDFExportManager.generateMultiPagePDF(document))),
                                file: file, line: line)
        XCTAssertGreaterThan(pdf.pageCount, 1, "\(face.label): the document crosses pages", file: file, line: line)
        let window = Self.windowLinesAtPrintColumns(markdown, fonts: face.fonts, tags: tags, growsDown: growsDown)
        for tag in tags {
            let content = try XCTUnwrap(tag.last, file: file, line: line)
            XCTAssertEqual(pdf.findString(tag, withOptions: [.literal]).count, wordCount(content),
                           "\(face.label), \(tag): every word printed once", file: file, line: line)
            guard !tag.hasPrefix("Hc"), content != "j" else { continue }
            let lines = window[tag] ?? WindowLines(baselines: [], rises: [])
            let expected = lines.baselines
            let pages = Self.paperLines(pdf, tag)
            let label = "\(face.label), \(tag): window \(Self.pitches(expected)), drawn formulas rise "
                + "\(lines.rises)" + (growsDown ? " and drop \(lines.drops)" : "") + ", paper \(pages.map(Self.pitches))"
            XCTAssertGreaterThan(expected.count, 1, "\(label): the paragraph wraps", file: file, line: line)
            XCTAssertEqual(pages.map(\.count).reduce(0, +), expected.count, "\(label): its lines",
                           file: file, line: line)
            // Line k + 1 is lower by its drawn formula's rise above it (and,
            // `growsDown`, by line k's drawn formula's drop below line k).
            let drops = lines.drops.isEmpty ? lines.baselines.map { _ in 0 } : lines.drops
            let printedPitches = Self.pitches(expected).indices.map { index in
                Self.pitches(expected)[index] + max(0, lines.rises[index + 1]) + max(0, drops[index])
            }
            var first = 0
            for page in pages where !page.isEmpty {
                for (index, pitch) in Self.pitches(page).enumerated() where first + index < printedPitches.count {
                    XCTAssertEqual(pitch, printedPitches[first + index], accuracy: 0.5,
                                   "\(label): line \(first + index + 2)", file: file, line: line)
                }
                first += page.count
            }
        }
    }

    func testAMixedParagraphOfEveryKindInAFaceTextKitGivesAFewPointsMorePrintsOnTheWindowsLines() async throws {
        try await assertPrintedOnTheWindowsLines(try Self.fewMore())
    }

    func testAMixedParagraphOfEveryKindInAFaceTextKitGivesMuchMorePrintsOnTheWindowsLines() async throws {
        try await assertPrintedOnTheWindowsLines(try Self.muchMore())
    }

    func testAMixedParagraphOfEveryKindInAFaceWithoutLatinLettersPrintsOnTheWindowsLines() async throws {
        try await assertPrintedOnTheWindowsLines(try Self.withoutLatin())
    }

    func testAMixedParagraphOfEveryKindInAFaceTextKitGrowsForChinesePrintsOnTheWindowsLines() async throws {
        try await assertPrintedOnTheWindowsLines(try Self.growsForChinese())
    }

    // MARK: A formula paragraph in the system face, line by line (1.18)

    /// What makes a formula line deeper or taller than the window's line:
    /// r a fraction (the page draws its denominator lower than the window's
    /// box, centred on the cap height, holds it), s a sum with limits and m
    /// a two-row matrix (taller both ways), k a fraction in link text.
    private static let formulaContents: [Character] = ["r", "s", "m", "k"]

    /// The kinds a formula paragraph prints in: `mixedKinds` but the cell
    /// (it keeps one `Text` in SwiftUI's own box, every face), and h a
    /// heading.
    private static let formulaKinds: [Character] = ["p", "i", "q", "a", "n", "d", "h"]

    private static func formulaPiece(_ content: Character, _ tag: String) -> String {
        switch content {
        case "r": return #"$\frac{a}{b}$"#
        case "s": return #"$\sum\limits_{i=1}^{n} i$"#
        case "m": return #"$\begin{pmatrix} a & b \\ c & d \end{pmatrix}$"#
        default: return "[\(tag) " + #"$\frac{a}{b}$"# + " \(tag)](https://example.com/\(tag))"
        }
    }

    /// Nine groups of five `tag` words, the formula after the fourth.
    private static func formulaText(_ tag: String, _ content: Character) -> String {
        (0..<9).map { _ in "\(words(tag, 4)) \(formulaPiece(content, tag)) \(tag)" }.joined(separator: " ")
    }

    /// How many words `tag` prints.
    private static func formulaWordCount(_ content: Character) -> Int {
        9 * (content == "k" ? 7 : 5)
    }

    private static var formulaDocument: String {
        taggedDocument(kinds: formulaKinds, contents: formulaContents, text: formulaText)
    }

    private static var formulaTags: [String] {
        formulaKinds.flatMap { kind in formulaContents.map { "H\(kind)\($0)" } }
    }

    /// The rule a chosen face prints a formula paragraph by, stated as the
    /// window's lines: each printed line is the window's line, grown only
    /// by what its DRAWN picture needs above or below (the page draws a
    /// formula on its own baseline, `descent` below; the window centres it
    /// on the cap height). A face TextKit gives more a line already prints
    /// so (the control); the next test holds the system face to it.
    func testAFormulaParagraphOfEveryKindInAChosenFacePrintsOnTheWindowsLinesGrownByItsPicture() async throws {
        try await assertPrintedOnTheWindowsLines(try Self.fewMore(), markdown: Self.formulaDocument,
                                                 tags: Self.formulaTags, wordCount: Self.formulaWordCount,
                                                 growsDown: true)
    }

    /// The system face prints a formula paragraph by the same rule (1.18),
    /// in every kind, across a page cut too. Its box is `none` — one `Text`
    /// prints its plain lines at the window's pitch — but SwiftUI gives a
    /// line holding a picture h tall lowered by d a pitch of h + d + 3 in
    /// any face: an inline fraction's line was 11 pt looser on paper than
    /// the window's, a sum with limits' 18.
    func testAFormulaParagraphOfEveryKindInTheSystemFacePrintsOnTheWindowsLinesGrownByItsPicture() async throws {
        try await assertPrintedOnTheWindowsLines(Face(label: "the system face", fonts: .system),
                                                 markdown: Self.formulaDocument, tags: Self.formulaTags,
                                                 wordCount: Self.formulaWordCount, growsDown: true)
    }

    /// A paragraph WITHOUT a formula in the system face takes no line path
    /// (1.18): its one `Text` prints the window's lines, so the default face
    /// pays no TextKit layout per paragraph for nothing (1.17's export cost,
    /// D60). Counted, not looked at: every kind, and paragraphs of every
    /// kind with code, a link, bold and italic, an emoji or Chinese, lay out
    /// no paragraph for the line path; each formula paragraph added lays out
    /// exactly one (the cost grows with the formula paragraphs, linearly).
    func testAParagraphWithoutAFormulaInTheSystemFaceLaysOutNoLines() async throws {
        let options = ExportOptions.standard(fonts: .system)
        let formulaFree = Self.everyKind + "\n\n"
            + Self.taggedDocument(kinds: Self.mixedKinds, contents: Self.mixedContents.filter { $0 != "f" },
                                  text: Self.mixedText)
        func laidOut(_ markdown: String) async throws -> Int {
            let document = await PDFExportManager.prepare(documentText: markdown, options: options)
            TextKitParagraph.made.reset()
            _ = try XCTUnwrap(PDFExportManager.generateMultiPagePDF(document))
            return TextKitParagraph.made.count
        }
        let none = try await laidOut(formulaFree)
        XCTAssertEqual(none, 0, "the system face without a formula: no paragraph laid out for the line path")
        let formulaParagraph = Self.words("Hzf", 30) + #" $\frac{a}{b}$ "# + Self.words("Hzf", 30)
        let one = try await laidOut(formulaFree + "\n\n" + formulaParagraph)
        XCTAssertEqual(one, 1, "the control: a formula paragraph is laid out for the line path, once")
        let four = try await laidOut(formulaFree + "\n\n" + Array(repeating: formulaParagraph, count: 4)
            .joined(separator: "\n\n"))
        XCTAssertEqual(four, 4, "one layout per formula paragraph")
    }

    /// An item's marker in the system face stands on the baseline of its
    /// text's first line when that line holds a fraction and prints line by
    /// line (the marker's own box is the text's, `PrintedTextBlock`; the
    /// line path's first baseline is TextKit's, one `Text`'s was SwiftUI's).
    func testAnItemsMarkerInTheSystemFaceStandsOnItsFormulaLinesBaseline() async throws {
        let markdown = "1. " + Self.words("Hmb", 3) + #" $\frac{a}{b}$ "# + Self.words("Hmb", 60)
        let document = await PDFExportManager.prepare(documentText: markdown, options: .standard(fonts: .system))
        let pdf = try XCTUnwrap(PDFDocument(data: try XCTUnwrap(PDFExportManager.generateMultiPagePDF(document))))
        let lines = try XCTUnwrap(Self.paperLines(pdf, "Hmb").first)
        XCTAssertGreaterThan(lines.count, 1, "the item wraps")
        // The digit and the first word's capital, both in the body face and
        // size and both standing on their baseline: their boxes' feet meet
        // where they share a line (a glyph's box or a line's, by system).
        let page = try XCTUnwrap(pdf.page(at: 0))
        let string = try XCTUnwrap(page.string) as NSString
        let digit = page.characterBounds(at: string.range(of: "1").location)
        let capital = page.characterBounds(at: string.range(of: "Hmb").location)
        XCTAssertEqual(digit.minY, capital.minY, accuracy: 0.5, "the marker on the first line: \(digit), \(capital)")
        XCTAssertGreaterThan(digit.minY, try XCTUnwrap(lines.dropFirst().first), "above the second line: \(lines)")
    }

    // MARK: Which paragraph prints line by line

    /// `markdown`'s first block, a paragraph, as print makes it in `fonts`
    /// (`PrintableMath.text`), broken at `column` (nil: one `Text`).
    private static func printedParagraph(_ markdown: String, fonts: DocumentFonts,
                                         column: CGFloat? = PrintableMath.columnWidth) throws -> PrintedLines {
        let options = ExportOptions.standard(fonts: fonts)
        let block = try XCTUnwrap(MarkdownBlockParser(theme: options.theme, fontScale: 1).parse(markdown).first)
        guard case .text(let attributed) = block.content else {
            XCTFail("not a paragraph: \(markdown)")
            throw CancellationError()
        }
        return PrintableMath.text(from: PrintedText.naturalLines(attributed), palette: options.palette,
                                  maxWidth: column ?? PrintableMath.columnWidth, column: column)
    }

    /// Line by line only where one `Text` in the box cannot give the
    /// window's lines; in the system face only with a formula (1.18: one
    /// `Text` gives its other lines the window's pitch); never for
    /// right-to-left script (its own path), a soft hyphen, a script written
    /// without spaces or without a column.
    func testOnlyAParagraphOneBoxCannotPrintGoesLineByLine() throws {
        let face = try Self.fewMore()
        let formula = Self.words("Hlx", 30) + " $x^2$ " + Self.words("Hlx", 30)
        let mixed = Self.mixedContents.map { Self.mixedPiece($0, "Hlx") + " " + Self.words("Hlx", 6) }
            .joined(separator: " ")
        let lines = try Self.printedParagraph(formula, fonts: face.fonts).printedLines
        XCTAssertGreaterThan(lines?.count ?? 0, 1, "\(face.label): a paragraph with a formula, line by line")
        XCTAssertNil(try Self.printedParagraph(formula, fonts: face.fonts, column: nil).printedLines,
                     "\(face.label): without a column, one Text")
        XCTAssertNil(try Self.printedParagraph(Self.words("Hlx", 60), fonts: face.fonts).printedLines,
                     "\(face.label): its own words only, one Text in the box")
        XCTAssertNil(try Self.printedParagraph(formula + " שלום " + mixed, fonts: face.fonts).printedLines,
                     "\(face.label): right-to-left script keeps its path")
        XCTAssertGreaterThan(try Self.printedParagraph(formula, fonts: .system).printedLines?.count ?? 0, 1,
                             "the system face: a paragraph with a formula, line by line (1.18)")
        let formulaFree = Self.mixedContents.filter { $0 != "f" && $0 != "j" }
            .map { Self.mixedPiece($0, "Hlx") + " " + Self.words("Hlx", 6) }.joined(separator: " ")
        XCTAssertNil(try Self.printedParagraph(formulaFree, fonts: .system).printedLines,
                     "the system face: code, a link, bold, an emoji, one Text as before")
        XCTAssertNil(try Self.printedParagraph(mixed, fonts: .system).printedLines,
                     "the system face: a formula beside Chinese, one Text as before")
        XCTAssertNil(try Self.printedParagraph(formula + " שלום", fonts: .system).printedLines,
                     "the system face: a formula in right-to-left text keeps its path")
        XCTAssertNil(try Self.printedParagraph(formula + " extra\u{AD}ordinary", fonts: .system).printedLines,
                     "the system face: a formula beside a soft hyphen, one Text")
        XCTAssertNil(try Self.printedParagraph(formula, fonts: .system, column: nil).printedLines,
                     "the system face: without a column, one Text")
    }

    /// A paragraph holding a script written without spaces between words
    /// (Han, kana, Hangul, Thai, Lao, Khmer, Myanmar) keeps one `Text` in
    /// SwiftUI's own box (`testTextInAScriptWrittenWithoutSpacesPrintsInSwiftUIsOwnBox`):
    /// printed a `Text` per line, PDFKit ended a line at every wrap too. The
    /// control: the same paragraph with none of it, line by line.
    func testAParagraphInAScriptWrittenWithoutSpacesKeepsOneText() throws {
        let kinds2 = (0..<40).map { _ in "Hcj 漢字かな漢字" }.joined(separator: " ")
        let lineMaker = " $x^2$ `code` 😀 "
        for face in [try Self.fewMore(), try Self.growsForChinese()] {
            XCTAssertNotNil(try Self.printedParagraph(Self.words("Hcj", 40) + lineMaker + Self.words("Hcj", 40),
                                                      fonts: face.fonts).printedLines,
                            "\(face.label): the control, line by line")
            XCTAssertNil(try Self.printedParagraph(kinds2, fonts: face.fonts).printedLines, "\(face.label): kinds2")
            XCTAssertNil(try Self.printedParagraph(kinds2 + lineMaker, fonts: face.fonts).printedLines,
                         "\(face.label): kinds2 with a formula")
            for sample in ["漢字", "かな", "カナ", "한국어", "ภาษาไทย", "ພາສາລາວ", "ភាសាខ្មែរ", "မြန်မာ"] {
                XCTAssertNil(try Self.printedParagraph(Self.words("Hcj", 40) + lineMaker + sample + " "
                                                       + Self.words("Hcj", 40), fonts: face.fonts).printedLines,
                             "\(face.label): \(sample)")
            }
        }
    }

    /// Negative control of the line-by-line pins: the same mixed paragraph
    /// as one `Text` in the face's box (no column) prints a line a point or
    /// more off the window's — an emoji line is taller in the window —
    /// while line by line every line is the window's.
    func testOneTextInTheBoxMissesTheWindowsLinesOfAMixedParagraph() throws {
        let face = try Self.fewMore()
        // Emoji in the first half only: the window's lines are not all alike.
        let markdown = (0..<4).map { _ in Self.words("Hne", 5) + " 😀" }.joined(separator: " ")
            + " " + Self.words("Hne", 60)
        let window = Self.pitches(Self.windowLinesAtPrintColumns(markdown, fonts: face.fonts, tags: ["Hne"])["Hne"]?
            .baselines ?? [])
        XCTAssertGreaterThan((window.max() ?? 0) - (window.min() ?? 0), 1, "\(face.label): window \(window)")
        let lineByLine = try Self.renderedPitches(try Self.printedParagraph(markdown, fonts: face.fonts), tag: "Hne")
        let oneText = try Self.renderedPitches(try Self.printedParagraph(markdown, fonts: face.fonts, column: nil),
                                               tag: "Hne")
        XCTAssertEqual(lineByLine.count, window.count, "\(face.label): line by line \(lineByLine), window \(window)")
        XCTAssertLessThanOrEqual(zip(lineByLine, window).map { abs($0 - $1) }.max() ?? .infinity, 0.5,
                                 "\(face.label): line by line \(lineByLine), window \(window)")
        XCTAssertGreaterThanOrEqual(zip(oneText, window).map { abs($0 - $1) }.max() ?? 0, 1,
                                    "\(face.label): one Text \(oneText), window \(window)")
    }

    // MARK: The PDF's text, links, height

    /// The characters of each line TextKit breaks `attributed` into at
    /// `width`, as the printed paragraph is laid out (no paragraph style).
    private static func textKitLineStrings(_ attributed: AttributedString, width: CGFloat) throws -> [String] {
        let string = NSMutableAttributedString(attributedString: try NSAttributedString(attributed,
                                                                                        including: \.documentText))
        string.removeAttribute(.paragraphStyle, range: NSRange(location: 0, length: string.length))
        let storage = NSTextStorage(attributedString: string)
        let layoutManager = NSLayoutManager()
        let container = NSTextContainer(size: NSSize(width: width, height: .greatestFiniteMagnitude))
        container.lineFragmentPadding = 0
        layoutManager.addTextContainer(container)
        storage.addLayoutManager(layoutManager)
        layoutManager.ensureLayout(for: container)
        var lines: [String] = []
        layoutManager.enumerateLineFragments(forGlyphRange: layoutManager.glyphRange(for: container)) { _, _, _, glyphs, _ in
            let characters = layoutManager.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
            lines.append((string.string as NSString).substring(with: characters))
        }
        return withExtendedLifetime(storage) { lines }
    }

    /// A page's text with each line end a space, runs of spaces one (a
    /// no-break space stays itself).
    private static func flowing(_ text: String) -> String {
        var result = ""
        for scalar in text.unicodeScalars {
            let space = scalar == " " || scalar == "\n" || scalar == "\r"
            if space, result.unicodeScalars.last == " " { continue }
            result.unicodeScalars.append(space ? " " : scalar)
        }
        return result.trimmingCharacters(in: .init(charactersIn: " "))
    }

    /// The PDF's text of a paragraph printed line by line is the one `Text`'s
    /// word for word: a no-break space is the same character, and every pair
    /// of words — across a line break too — is found as often.
    func testAParagraphPrintedLineByLineHasTheOneTextsPDFText() throws {
        for face in [try Self.fewMore(), Face(label: "the system face", fonts: .system)] {
            try assertLineByLineHasTheOneTextsPDFText(face)
        }
    }

    /// `testAParagraphPrintedLineByLineHasTheOneTextsPDFText` in `face`.
    private func assertLineByLineHasTheOneTextsPDFText(_ face: Face) throws {
        // Plain words that wrap; a formula (the line path) and a no-break
        // space further on.
        let rest = (0..<40).map { "Hsr\($0)" }.joined(separator: " ")
        let text = (0..<30).map { "Hsw\($0)" }.joined(separator: " ") + " " + rest + " $x^2$ one\u{A0}two " + rest
        let lineByLine = try Self.printedParagraph(text, fonts: face.fonts)
        XCTAssertNotNil(lineByLine.printedLines, "\(face.label): printed line by line")
        let paper = try XCTUnwrap(try Self.renderedPDF(lineByLine).page(at: 0)?.string)
        let oneTextPDF = try Self.renderedPDF(try Self.printedParagraph(text, fonts: face.fonts, column: nil))
        let oneText = try XCTUnwrap(oneTextPDF.page(at: 0)?.string)
        XCTAssertEqual(Self.flowing(paper), Self.flowing(oneText), face.label)
        XCTAssertEqual(paper.unicodeScalars.filter { $0.value == 0xA0 }.count,
                       oneText.unicodeScalars.filter { $0.value == 0xA0 }.count, face.label)
        let lineByLinePDF = try Self.renderedPDF(lineByLine)
        let words = text.split(separator: " ").map(String.init).filter { !$0.contains("$") }
        for (left, right) in zip(words, words.dropFirst()) {
            let pair = left + " " + right
            XCTAssertEqual(lineByLinePDF.findString(pair, withOptions: []).count,
                           oneTextPDF.findString(pair, withOptions: []).count, "\(face.label): \"\(pair)\"")
        }
    }

    /// A paragraph holding a soft hyphen prints as one `Text` in a face
    /// printed line by line, even with a formula: TextKit hyphenates at
    /// U+00AD (and inside a word that holds one) and a line `Text` would
    /// draw no hyphen there. Its hyphen is printed where the one `Text` wraps
    /// at the soft hyphen, and each of its words once.
    func testAParagraphWithASoftHyphenPrintsItsHyphenAndItsWordsOnce() throws {
        let face = try Self.fewMore()
        let column = PrintableMath.columnWidth
        let options = ExportOptions.standard(fonts: face.fonts)
        let rest = (0..<30).map { "Hsr\($0)" }.joined(separator: " ") + " $x^2$ "
            + (0..<30).map { "Hst\($0)" }.joined(separator: " ")
        // A paragraph whose first line TextKit ends at the soft hyphen, and
        // the one `Text` (no column: never line by line) too.
        var found: String?
        for count in 1..<80 where found == nil {
            let candidate = (0..<count).map { "Hsw\($0)" }.joined(separator: " ") + " extra\u{AD}ordinarily " + rest
            let block = try XCTUnwrap(MarkdownBlockParser(theme: options.theme, fontScale: 1).parse(candidate).first)
            guard case .text(let attributed) = block.content,
                  try Self.textKitLineStrings(attributed, width: column).first?.unicodeScalars.last?.value == 0xAD
            else { continue }
            let oneText = try Self.renderedPDF(try Self.printedParagraph(candidate, fonts: face.fonts, column: nil))
            if let page = oneText.page(at: 0)?.string, page.contains("extra\u{2010}") || page.contains("extra-") {
                found = candidate
            }
        }
        let markdown = try XCTUnwrap(found, "\(face.label): a first line that wraps at the soft hyphen")
        let printed = try Self.printedParagraph(markdown, fonts: face.fonts)
        XCTAssertNil(printed.printedLines, "\(face.label): one Text")
        let paper = try XCTUnwrap(try Self.renderedPDF(printed).page(at: 0)?.string)
        XCTAssertTrue(paper.contains("extra\u{2010}") || paper.contains("extra-"), "\(face.label): \(paper)")
        // Tokens of the page, a word hyphenated across lines joined again.
        var tokens: [String] = []
        for token in Self.flowing(paper).split(separator: " ").map(String.init) {
            if let last = tokens.last, last.hasSuffix("\u{2010}") || last.hasSuffix("-") {
                tokens[tokens.count - 1] = String(last.dropLast()) + token
            } else {
                tokens.append(token)
            }
        }
        for word in markdown.replacingOccurrences(of: "\u{AD}", with: "").split(separator: " ").map(String.init)
        where !word.contains("$") {
            XCTAssertEqual(tokens.filter { $0 == word }.count, 1, "\(face.label): \"\(word)\" in \(paper)")
        }
    }

    /// A link whose words wrap is clickable on both lines, to the same
    /// address, and its rects hold exactly its words; a link on one line
    /// has one rect (control).
    func testAWrappedLinkInAParagraphPrintedLineByLineIsClickableOnBothLines() async throws {
        for face in [try Self.fewMore(), Face(label: "the system face", fonts: .system)] {
            try await assertAWrappedLinkIsClickableOnBothLines(face)
        }
    }

    /// `testAWrappedLinkInAParagraphPrintedLineByLineIsClickableOnBothLines` in `face`.
    private func assertAWrappedLinkIsClickableOnBothLines(_ face: Face) async throws {
        let link = (0..<24).map { "Hlk\($0)" }.joined(separator: " ")
        let markdown = Self.words("Hlw", 30) + " $x^2$ " + Self.words("Hlw", 8) + " [\(link)](https://example.com/wrapped) "
            + Self.words("Hlw", 30) + "\n\n" + Self.words("Hls", 4) + " $x^2$ [short](https://example.com/short) "
            + Self.words("Hls", 4)
        var options = ExportOptions.standard(fonts: face.fonts)
        options.links = true
        let document = await PDFExportManager.prepare(documentText: markdown, options: options)
        let pdf = try XCTUnwrap(PDFDocument(data: try XCTUnwrap(PDFExportManager.generateMultiPagePDF(document))))
        let page = try XCTUnwrap(pdf.page(at: 0))
        func rects(_ address: String) -> [CGRect] {
            page.annotations.filter { $0.type == "Link" && $0.url?.absoluteString == address }.map(\.bounds)
                .sorted { $0.minY > $1.minY }
        }
        let wrapped = rects("https://example.com/wrapped")
        XCTAssertGreaterThanOrEqual(wrapped.count, 2, "\(face.label): \(wrapped)")
        XCTAssertTrue(zip(wrapped, wrapped.dropFirst()).allSatisfy { $0.minY - $1.minY > 5 },
                      "\(face.label): one rect per line \(wrapped)")
        let under = wrapped.compactMap { page.selection(for: $0.insetBy(dx: 0.5, dy: 2))?.string }.joined(separator: " ")
        XCTAssertEqual(under.split(whereSeparator: { $0.isWhitespace || $0.isNewline }).joined(separator: " "), link,
                       face.label)
        XCTAssertEqual(rects("https://example.com/short").count, 1, "\(face.label): a link on one line")
    }

    /// A table cell prints as before 1.17 — one `Text` in SwiftUI's own
    /// box, neither in the window's box nor line by line: the row's other
    /// cells are centred beside it, and a taller or a line-by-line cell put
    /// one of them between its lines in PDFKit's reading order, so the
    /// cell's link found no text of its own in order and got no annotation
    /// (micromatch's options table, rows noext, noextglob, posix: Helvetica
    /// lost the extglobs link, Hiragino Sans the POSIX one). In a face
    /// TextKit gives more a line, a wrapped cell's lines are SwiftUI's line
    /// apart (the control: the window's line is a point or more taller); in
    /// the report's faces, where installed, every link of the rows is
    /// clickable.
    func testATableCellPrintsInSwiftUIsOwnBoxAndKeepsItsLinks() async throws {
        let words = Self.words("Hcl", 40)
        for face in [try Self.fewMore(), try Self.muchMore()] {
            let options = ExportOptions.standard(fonts: face.fonts)
            let cell = TableTextBuilder.printableCell(words, isHeader: false,
                                                      renderer: MarkdownRenderer(theme: options.theme))
            let font = try XCTUnwrap(PrintedLineBox.dominant(cell), face.label)
            let swiftUI = PrintedLineBox.swiftUILine(font.swiftUI).pitch
            XCTAssertGreaterThanOrEqual(PrintedLineBox.textKitLine(font.appKit).pitch - swiftUI, 1,
                                        "\(face.label): the control")
            let table = "| Column | Two |\n|---|---|\n| \(words) | x |"
            let document = await PDFExportManager.prepare(documentText: table, options: options)
            let pdf = try XCTUnwrap(PDFDocument(data: try XCTUnwrap(PDFExportManager.generateMultiPagePDF(document))))
            let pitches = Self.pitches(Self.paperLines(pdf, "Hcl").first ?? [])
            XCTAssertGreaterThan(pitches.count, 1, "\(face.label): the cell wraps")
            for pitch in pitches {
                XCTAssertEqual(pitch, swiftUI, accuracy: 0.5, "\(face.label): \(pitches)")
            }
        }
        let markdown = """
            | **Option** | **Type** | **Default value** | **Description** |
            | --- | --- | --- | --- |
            | `noext` | `boolean` | `false` | Alias for `noextglob` |
            | `noextglob` | `boolean` | `false` | Disable support for matching with \
            [extglobs](https://example.com/extglobs) (like `+(a\\|b)`) |
            | `posix` | `boolean` | `false` | Support [POSIX character classes](https://example.com/posix) \
            ("posix brackets"). |
            """
        for family in ["Helvetica", "Hiragino Sans"] where DocumentFonts.isInstalled(family) {
            var options = ExportOptions.standard(fonts: DocumentFonts(body: family))
            options.links = true
            let document = await PDFExportManager.prepare(documentText: markdown, options: options)
            let pdf = try XCTUnwrap(PDFDocument(data: try XCTUnwrap(PDFExportManager.generateMultiPagePDF(document))))
            let page = try XCTUnwrap(pdf.page(at: 0))
            for address in ["https://example.com/extglobs", "https://example.com/posix"] {
                XCTAssertFalse(page.annotations.filter { $0.type == "Link" && $0.url?.absoluteString == address }
                    .isEmpty, "\(family): \(address) is clickable")
            }
        }
    }

    /// A paragraph printed line by line is measured exactly as tall as its
    /// lines (the page generator's measure, `PrintedLayout.height`), each
    /// line as tall as TextKit's.
    func testAParagraphPrintedLineByLineIsAsTallAsItsLines() throws {
        for face in [try Self.fewMore(), try Self.muchMore(), Face(label: "the system face", fonts: .system)] {
            let paragraph = try Self.printedParagraph(
                Self.words("Hmh", 30) + " $x^2$ 😀 `code` " + Self.words("Hmh", 30), fonts: face.fonts)
            let lines = try XCTUnwrap(paragraph.printedLines, face.label)
            XCTAssertGreaterThan(lines.count, 1, face.label)
            XCTAssertEqual(PrintedLayout.height(of: paragraph, width: PrintableMath.columnWidth),
                           lines.reduce(0) { $0 + $1.height }, accuracy: 0.01, face.label)
        }
    }

    /// Where TextKit's baselines fall off whole points (a line 16.59 pt in
    /// Times New Roman), every printed line stands on its own to a quarter
    /// point: on SwiftUI's whole-point grid a line fell 17, 17, 16 — 0.82 pt
    /// off the window's (`PrintedLines.linePlacementScale`). The control:
    /// some baseline is 0.4 pt or more off a whole point, so the whole-point
    /// grid misses the 0.3 allowed.
    func testEveryLineOfAParagraphPrintedLineByLineStandsOnTextKitsBaselineOffTheWholePoints() throws {
        let markdown = (0..<9).map { _ in Self.words("Hqp", 8) + " `code`" }.joined(separator: " ")
        func textKitBaselines(_ lines: [PrintedLines.Line]) -> [CGFloat] {
            var top: CGFloat = 0
            let baselines = lines.map { line -> CGFloat in
                defer { top += line.height }
                return top + line.baseline
            }
            return baselines.map { $0 - (baselines.first ?? 0) }
        }
        let face = try Self.firstFace("a Latin face whose code-span paragraph prints line by line with a baseline "
                                      + "0.4 pt or more off a whole point") { family in
            guard Self.hasGlyphs(family, for: Self.latin),
                  let lines = (try? Self.printedParagraph(markdown, fonts: DocumentFonts(body: family)))?.printedLines,
                  lines.count > 3 else { return false }
            return textKitBaselines(lines).contains { abs($0 - $0.rounded()) >= 0.4 }
        }
        let paragraph = try Self.printedParagraph(markdown, fonts: face.fonts)
        let expected = textKitBaselines(try XCTUnwrap(paragraph.printedLines, face.label))
        let paper = try XCTUnwrap(Self.paperLines(try Self.renderedPDF(paragraph), "Hqp").first, face.label)
        let printed = paper.map { (paper.first ?? 0) - $0 }
        XCTAssertEqual(printed.count, expected.count, "\(face.label): paper \(printed), TextKit \(expected)")
        for (index, (onPaper, own)) in zip(printed, expected).enumerated() {
            XCTAssertEqual(onPaper, own, accuracy: 0.3, "\(face.label): line \(index + 1), paper \(printed), TextKit \(expected)")
        }
    }

    // MARK: An alert's title row

    /// An alert's title row on paper follows the window's rule for it
    /// (`Alert.titleRowHeight`: the taller of TextKit's line and the face's
    /// rounded metrics) at print's sizes: in a face whose 12 pt semibold row
    /// SwiftUI makes shorter, the row is the rule's (the bare row, the
    /// control, is a point or more shorter); in the system face, where both
    /// agree, it is SwiftUI's own row as before.
    func testAnAlertsTitleRowOnPaperFollowsTheWindowsRule() throws {
        func ownRow(_ fonts: DocumentFonts) -> CGFloat {
            NSHostingView(rootView: HStack(spacing: 5) {
                Image(systemName: AlertKind.note.symbolName)
                    .font(.system(size: PrintableAlertView.iconSize, weight: .semibold))
                Text(AlertKind.note.title)
                    .font(fonts.swiftUI(size: PrintableAlertView.titleSize, weight: .semibold))
            }.fixedSize()).fittingSize.height
        }
        let titles = AlertKind.allCases.map(\.title).joined()
        let taller = try Self.firstFace("a face whose title row SwiftUI makes 1 pt or more shorter than the rule") {
            Self.hasGlyphs($0, for: titles)
                && PrintableAlertView.titleRowHeight(fonts: DocumentFonts(body: $0)) - ownRow(DocumentFonts(body: $0)) >= 1
        }
        XCTAssertEqual(PrintableAlertView.titleRowHeight(fonts: .system), ownRow(.system), accuracy: 0.01,
                       "the system face: the rule is SwiftUI's own row")
        for face in [Face(label: "the system face", fonts: .system), taller] {
            let rule = PrintableAlertView.titleRowHeight(fonts: face.fonts)
            let own = ownRow(face.fonts)
            XCTAssertEqual(PrintedLayout.height(of: PrintableAlertView.titleRow(.note, fonts: face.fonts),
                                                width: PrintableMath.columnWidth),
                           max(rule, own), accuracy: 0.01, "\(face.label): the rule \(rule), SwiftUI's own \(own)")
        }
    }
}

// MARK: - A tall paragraph printed line by line, cut between its lines (1.17)

extension PrintCutTests {

    /// A paragraph that prints line by line (`PrintedLines.windowLines`:
    /// inline code in a face whose code line is not its own) and is taller
    /// than a page is cut between its lines as one `Text` was: every word on
    /// exactly one page, the pages' text in order and each word once.
    func testATallParagraphPrintedLineByLineIsCutBetweenItsLines() async throws {
        let all = words("mk", 900)
        let markdown = stride(from: 0, to: all.count, by: 6)
            .map { all[$0..<min($0 + 6, all.count)].joined(separator: " ") + " `code`" }
            .joined(separator: " ")
        guard let family = NSFontManager.shared.availableFontFamilies.sorted().first(where: { family in
            guard DocumentFonts.isInstalled(family) else { return false }
            let options = ExportOptions.standard(fonts: DocumentFonts(body: family))
            guard let block = MarkdownBlockParser(theme: options.theme, fontScale: 1).parse(markdown).first,
                  case .text(let attributed) = block.content else { return false }
            return PrintableMath.text(from: PrintedText.naturalLines(attributed), palette: options.palette,
                                      maxWidth: PrintableMath.columnWidth,
                                      column: PrintableMath.columnWidth).printedLines != nil
        }) else { throw XCTSkip("no installed face prints the paragraph line by line") }
        try await assertEveryWordPrintedOnce("a paragraph printed line by line in \(family)", markdown, ["mk"],
                                             count: 900, options: .standard(fonts: DocumentFonts(body: family)))
    }

    /// The same for a paragraph of fractions in the system face, which
    /// prints line by line for its formulas alone (1.18): cut between its
    /// lines, every word on exactly one page, in order, once.
    func testATallFormulaParagraphInTheSystemFaceIsCutBetweenItsLines() async throws {
        let all = words("mf", 900)
        let markdown = stride(from: 0, to: all.count, by: 6)
            .map { all[$0..<min($0 + 6, all.count)].joined(separator: " ") + #" $\frac{a}{b}$"# }
            .joined(separator: " ")
        let options = ExportOptions.standard(fonts: .system)
        let block = try XCTUnwrap(MarkdownBlockParser(theme: options.theme, fontScale: 1).parse(markdown).first)
        guard case .text(let attributed) = block.content else { return XCTFail("a paragraph") }
        XCTAssertNotNil(PrintableMath.text(from: PrintedText.naturalLines(attributed), palette: options.palette,
                                           maxWidth: PrintableMath.columnWidth,
                                           column: PrintableMath.columnWidth).printedLines,
                        "the system face prints it line by line")
        try await assertEveryWordPrintedOnce("a formula paragraph printed line by line in the system face", markdown,
                                             ["mf"], count: 900, options: options)
    }
}
