import XCTest
import SwiftUI
import AppKit

/// T3a (1.17): lists in Print / PDF stand where the window draws them.
///
/// A printed `.text` block whose paragraphs hang — list items, an item's
/// later paragraphs and the lines after its hard breaks, definition bodies:
/// every paragraph `MarkdownRenderer.applyHangingIndent` styled — prints one
/// paragraph at a time as [marker column][text] (`PrintedText`,
/// `PrintedTextBlock`), both numbers read from that paragraph style. Prose
/// keeps its single `Text`.
///
/// Print is compared with the window by INK, at 4×: the block as print draws
/// it (`printed`: `PrintedTextBlock` as `MarkdownPrintableBlockView` places it,
/// with `PrintableMath.text`'s math-free result as its text) and as the
/// window's TextKit 1 stack lays it out and draws it (`screen`: the
/// measurer's recipe, `BlockHeightMeasurer.exactHeight`), line by line. Every
/// word of the fixtures starts with an "n", so the first glyph of a line —
/// and its side bearing — is the same on both, wherever the lines break.
///
/// Negative controls (each checked by breaking the code on purpose):
/// - `PrintedText.pieces` answering nil (print as on d8d9292: one `Text`) →
///   `testAWrappedItemContinuesUnderItsText`,
///   `testTheLineAfterABreakInAnItemStartsAtItsText`,
///   `testOrderedNumbersAreRightAlignedAndTheirTextsShareOneEdge`,
///   `testEveryPrintedListLineStandsWhereTheWindowDrawsIt`,
///   `testAThemedExportPrintsItsListsAsItsWindowDrawsThem` and five more;
/// - the break marks left on a hanging paragraph's text →
///   `testTheLineAfterABreakInAnItemStartsAtItsText` (the `<br>` lines),
///   the window comparisons, `testTheRendererMarksThePrefixWhereTheHangIs`;
/// - the first line's start ignored (no `firstLineHeadIndent`) → the
///   wrapped, break, ordered and window tests;
/// - every paragraph split, prose too → `testProsePrintsAsBefore`;
/// - `PrintRhythm` measuring with every style stripped →
///   `testTheMeasurerReadsTheBlockAsPrintDrawsIt`;
/// - a formula given the column instead of its item's text →
///   `testAFormulaInAnItemFitsTheItemsText`;
/// - the old printed indent (the gutter left out) →
///   `testABlockAnItemOwnsPrintsAtTheItemsText`, the window comparisons
///   (a definition list under an item) and the rewritten pins in
///   `ListContentTests` / `ListBlockColumnTests`;
/// - the renderer marking one character too many →
///   `testTheRendererMarksThePrefixWhereTheHangIs`, the window comparisons.
final class PrintedListTests: XCTestCase {

    /// `PDFExportManager.contentWidth`: US Letter less two 40 pt margins.
    static let column: CGFloat = 532
    static let scale: CGFloat = 4

    /// Words enough to wrap an item two or three times on the page.
    static let words = Array(repeating: "nnnn", count: 34).joined(separator: " ")

    // MARK: - Ink

    /// One text line's ink: the runs of inked columns, in points from the
    /// block's left edge.
    typealias InkLine = [ClosedRange<CGFloat>]

    /// The ink of `image` against `background`, top to bottom: rows with any
    /// pixel off the background form a line, its columns the runs. The
    /// bitmap is the context's own (CoreGraphics allocates and frees it).
    static func inkLines(_ image: CGImage, background: NSColor) -> [InkLine] {
        let width = image.width, height = image.height
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                      bytesPerRow: width * 4, space: space,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
              let data = context.data else { return [] }
        defer { withExtendedLifetime(context) {} }   // its bitmap is read to the end
        let ground = background.usingColorSpace(.sRGB) ?? background
        context.setFillColor(ground.cgColor)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        let pixels = data.bindMemory(to: UInt8.self, capacity: width * height * 4)
        let reference = [ground.redComponent, ground.greenComponent, ground.blueComponent].map { Int($0 * 255) }
        func inked(_ x: Int, _ y: Int) -> Bool {
            let offset = (y * width + x) * 4
            return (0..<3).contains { abs(Int(pixels[offset + $0]) - reference[$0]) > 48 }
        }
        var lines: [InkLine] = []
        var y = 0
        while y < height {
            guard (0..<width).contains(where: { inked($0, y) }) else { y += 1; continue }
            let top = y
            while y < height, (0..<width).contains(where: { inked($0, y) }) { y += 1 }
            var runs: InkLine = []
            var x = 0
            while x < width {
                guard (top..<y).contains(where: { inked(x, $0) }) else { x += 1; continue }
                let start = x
                while x < width, (top..<y).contains(where: { inked(x, $0) }) { x += 1 }
                runs.append(CGFloat(start) / scale...CGFloat(x) / scale)
            }
            lines.append(runs)
        }
        return lines
    }

    /// The pixels of `image` and nothing else: drawn into a cleared bitmap
    /// whose rows are exactly `width × 4` bytes (an image's own rows may be
    /// padded with bytes nobody wrote).
    static func pixels(_ image: CGImage) -> Data? {
        let width = image.width, height = image.height
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                      bytesPerRow: width * 4, space: space,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
              let data = context.data else { return nil }
        context.clear(CGRect(x: 0, y: 0, width: width, height: height))
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return withExtendedLifetime(context) { Data(bytes: data, count: width * height * 4) }
    }

    /// Where a line's text starts: its first run after a gap of at least
    /// 2.5 pt (a marker's space; the strokes of "10." are closer), or its
    /// first run when it starts with text.
    static func textStart(_ line: InkLine) -> CGFloat? {
        guard let first = line.first else { return nil }
        for (previous, run) in zip(line, line.dropFirst()) where run.lowerBound - previous.upperBound >= 2.5 {
            return run.lowerBound
        }
        return first.lowerBound
    }

    // MARK: - The two drawings

    /// Print's parse (`ExportOptions.standard`: the light export theme, 1.0).
    static func parse(_ markdown: String, theme: MarkdownTheme? = nil) -> [MarkdownBlock] {
        guard let theme else { return MarkdownBlockParser(colorScheme: .light).parse(markdown) }
        return MarkdownBlockParser(theme: theme, fontScale: 1).parse(markdown)
    }

    /// `text`'s paragraphs with their hanging indents (nil: none).
    static func paragraphs(_ text: AttributedString) throws -> [(text: String, first: CGFloat?, head: CGFloat?)] {
        let ns = try NSAttributedString(text, including: \.appKit)
        let string = ns.string as NSString
        var result: [(String, CGFloat?, CGFloat?)] = []
        var location = 0
        while location < string.length {
            let range = string.paragraphRange(for: NSRange(location: location, length: 0))
            let style = ns.attribute(.paragraphStyle, at: range.location, effectiveRange: nil) as? NSParagraphStyle
            let hangs = style.map { $0.headIndent > 0 } ?? false
            result.append((string.substring(with: range), hangs ? style?.firstLineHeadIndent : nil,
                           hangs ? style?.headIndent : nil))
            location = NSMaxRange(range)
        }
        return result
    }

    /// The text block as `MarkdownPrintableBlockView` prints it, framed as
    /// both passes of the page generator frame it (`ExportOptions
    /// .printedBlock`): moved in by its item's printed indent, in the column
    /// that leaves. `PrintableMath.text` without a formula is
    /// `Text(printedLines(_:))`.
    @MainActor
    static func printed(_ block: MarkdownBlock, background: Color = .white,
                        text: @escaping (AttributedString, CGFloat) -> Text = { attributed, _ in
                            Text(MarkdownRenderer.printedLines(attributed))
                        }) -> some View {
        guard case .text(let attributed) = block.content else { preconditionFailure("a text block") }
        let indent = MarkdownRenderer.printedListIndent(block.listIndent)
        return PrintedTextBlock(attributed: attributed, column: column - indent, text: text)
            .foregroundColor(.black)
            .padding(.leading, indent)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(background)
            .frame(width: column)
            .fixedSize(horizontal: false, vertical: true)
    }

    /// `view` drawn at `scale` (the ink tests need 4×: a quarter point).
    @MainActor
    static func image(_ view: some View, scale: CGFloat = scale) throws -> CGImage {
        let renderer = ImageRenderer(content: view)
        renderer.scale = scale
        return try XCTUnwrap(renderer.cgImage)
    }

    /// Every drawing a test makes is drawn and read inside its own
    /// autorelease pool: what `ImageRenderer` and the bitmaps leave behind
    /// goes at once, not when the test ends (a test is never let grow).
    @MainActor
    static func printedInk(_ block: MarkdownBlock, background: NSColor = .white) throws -> [InkLine] {
        try autoreleasepool {
            inkLines(try image(printed(block, background: Color(nsColor: background))), background: background)
        }
    }

    /// The block as the window lays it out and draws it: its AppKit string,
    /// paragraph styles and all, on the measurer's TextKit 1 stack
    /// (`lineFragmentPadding` 0, `TaskBoxLine.rule`), moved in by the
    /// window's list inset, in the page's column.
    static func screenInk(_ block: MarkdownBlock, background: NSColor = .white) throws -> [InkLine] {
        try autoreleasepool { try drawnInWindow(block, background: background) }
    }

    private static func drawnInWindow(_ block: MarkdownBlock, background: NSColor) throws -> [InkLine] {
        let (layoutManager, container, storage, inset) = try windowLayout(block)
        defer { withExtendedLifetime(storage) {} }
        let height = ceil(layoutManager.usedRect(for: container).height)
        let width = Int(column * scale), pixelHeight = Int(height * scale)
        let space = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
        let context = try XCTUnwrap(CGContext(data: nil, width: width, height: pixelHeight, bitsPerComponent: 8,
                                              bytesPerRow: 0, space: space,
                                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor((background.usingColorSpace(.sRGB) ?? background).cgColor)
        context.fill(CGRect(x: 0, y: 0, width: width, height: pixelHeight))
        context.translateBy(x: 0, y: CGFloat(pixelHeight))
        context.scaleBy(x: scale, y: -scale)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: true)
        layoutManager.drawGlyphs(forGlyphRange: layoutManager.glyphRange(for: container), at: NSPoint(x: inset, y: 0))
        NSGraphicsContext.restoreGraphicsState()
        return inkLines(try XCTUnwrap(context.makeImage()), background: background)
    }

    /// The window's TextKit 1 stack for `block` (the measurer's recipe:
    /// `lineFragmentPadding` 0, `TaskBoxLine.rule`), in the page's column
    /// less the window's list inset.
    static func windowLayout(_ block: MarkdownBlock) throws
        -> (NSLayoutManager, NSTextContainer, NSTextStorage, inset: CGFloat) {
        guard case .text(let attributed) = block.content else { preconditionFailure("a text block") }
        let inset = BlockLayout.ListInset.leading(listIndent: block.listIndent, contentWidth: column)
        let storage = NSTextStorage(attributedString: try NSAttributedString(attributed, including: \.appKit))
        let layoutManager = NSLayoutManager()
        layoutManager.delegate = TaskBoxLine.rule
        let container = NSTextContainer(size: NSSize(width: column - inset, height: .greatestFiniteMagnitude))
        container.lineFragmentPadding = 0
        layoutManager.addTextContainer(container)
        storage.addLayoutManager(layoutManager)
        layoutManager.ensureLayout(for: container)
        return (layoutManager, container, storage, inset)
    }

    /// The window's lines of `block`, top to bottom: for each, whether it
    /// starts with TEXT (its first visible character is an "n": a wrapped
    /// line, a line after a `<br>` or a hard break) and the `headIndent` of
    /// its paragraph (0: none).
    static func windowLines(_ block: MarkdownBlock) throws -> [(startsWithText: Bool, head: CGFloat)] {
        let (layoutManager, container, storage, _) = try windowLayout(block)
        let string = storage.string as NSString
        var lines: [(Bool, CGFloat)] = []
        layoutManager.enumerateLineFragments(forGlyphRange: layoutManager.glyphRange(for: container)) { _, _, _, glyphs, _ in
            let characters = layoutManager.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
            var index = characters.location
            while index < NSMaxRange(characters),
                  [" ", "\u{2028}", "\n"].contains(string.substring(with: NSRange(location: index, length: 1))) {
                index += 1
            }
            guard index < NSMaxRange(characters) else { return }
            let style = storage.attribute(.paragraphStyle, at: index, effectiveRange: nil) as? NSParagraphStyle
            lines.append((string.substring(with: NSRange(location: index, length: 1)) == "n", style?.headIndent ?? 0))
        }
        return lines
    }

    /// Where an "n" starting a line at x 0 starts its ink, as print draws it.
    @MainActor
    static func bearing(theme: MarkdownTheme? = nil, background: NSColor = .white) throws -> CGFloat {
        let block = try XCTUnwrap(parse("nnnn", theme: theme).first)
        return try XCTUnwrap(printedInk(block, background: background).first?.first?.lowerBound)
    }

    /// Every line print draws stands where the window draws it: as many
    /// lines, each starting — and its text after a marker starting — at the
    /// window's x, within 0.5 pt.
    @MainActor
    func assertPrintsAsTheWindowDraws(_ markdown: String, theme: MarkdownTheme? = nil, background: NSColor = .white,
                                      file: StaticString = #filePath, line: UInt = #line) throws {
        var texts = 0
        for block in Self.parse(markdown, theme: theme) {
            guard case .text = block.content else { continue }
            texts += 1
            let paper = try Self.printedInk(block, background: background)
            let window = try Self.screenInk(block, background: background)
            XCTAssertEqual(paper.count, window.count, "lines of \(block.id)", file: file, line: line)
            for (index, (printed, drawn)) in zip(paper, window).enumerated() {
                XCTAssertEqual(printed.first?.lowerBound ?? -1, drawn.first?.lowerBound ?? -2, accuracy: 0.5,
                               "\(block.id) line \(index): where it starts", file: file, line: line)
                XCTAssertEqual(Self.textStart(printed) ?? -1, Self.textStart(drawn) ?? -2, accuracy: 0.5,
                               "\(block.id) line \(index): where its text starts", file: file, line: line)
            }
        }
        XCTAssertGreaterThan(texts, 0, "the fixture has text blocks", file: file, line: line)
    }

    // MARK: - The reader's defects

    /// Every line of `block` that starts with text — a wrapped line, the
    /// line after a break — starts, on paper, at its paragraph's
    /// `headIndent`: the item's text x, the window's. Returns how many.
    @MainActor
    func assertTextLinesStandOnTheirColumn(_ block: MarkdownBlock, _ what: String,
                                           file: StaticString = #filePath, line: UInt = #line) throws -> Int {
        let bearing = try Self.bearing()
        let window = try Self.windowLines(block)
        let paper = try Self.printedInk(block)
        XCTAssertEqual(paper.count, window.count, "\(what): as many lines as the window", file: file, line: line)
        var checked = 0
        for (index, (drawn, printed)) in zip(window, paper).enumerated() where drawn.startsWithText {
            checked += 1
            XCTAssertEqual((printed.first?.lowerBound ?? -99) - bearing, drawn.head, accuracy: 0.5,
                           "\(what), line \(index): at its item's text x", file: file, line: line)
        }
        return checked
    }

    /// (1) A wrapped item continues under its text, at every level — not
    /// at the margin's side of its marker.
    @MainActor
    func testAWrappedItemContinuesUnderItsText() throws {
        let block = try XCTUnwrap(Self.parse("- nnn \(Self.words)\n  - nnn \(Self.words)\n    - nnn \(Self.words)").first)
        guard case .text(let attributed) = block.content else { return XCTFail("a text block") }
        XCTAssertEqual(try Self.paragraphs(attributed).compactMap(\.head).count, 3, "three hanging items")
        XCTAssertGreaterThanOrEqual(try assertTextLinesStandOnTheirColumn(block, "three levels"), 3, "every item wraps")
    }

    /// (2) The line after a hard break or a `<br>` in an item — plain, bold,
    /// a task, nested, ordered — starts at the item's text, not a few points
    /// right (or, in a task, left) of it.
    @MainActor
    func testTheLineAfterABreakInAnItemStartsAtItsText() throws {
        let markdown = """
        - nnn plain\u{20}\u{20}
          nnhard
        - **nnn** bold<br>nnbr
        - [ ] nnn task\u{20}\u{20}
          nnhard<br>nnbr
          - nnn nested\u{20}\u{20}
            nnhard
        10. nnn ordered<br>nnbr
        """
        var checked = 0
        for block in Self.parse(markdown) {
            guard case .text = block.content else { continue }
            checked += try assertTextLinesStandOnTheirColumn(block, block.id)
        }
        XCTAssertEqual(checked, 6, "six lines after a break")
    }

    /// (3) Ordered 1–12: the numbers are right-aligned under the widest,
    /// and every text starts on one edge, the window's.
    @MainActor
    func testOrderedNumbersAreRightAlignedAndTheirTextsShareOneEdge() throws {
        let bearing = try Self.bearing()
        let block = try XCTUnwrap(Self.parse((1...12).map { "\($0). nnn" }.joined(separator: "\n")).first)
        guard case .text(let attributed) = block.content else { return XCTFail("a text block") }
        let head = try XCTUnwrap(Self.paragraphs(attributed).first?.head)
        let lines = try Self.printedInk(block)
        XCTAssertEqual(lines.count, 12)
        var dots: [CGFloat] = []
        for (number, line) in zip(1..., lines) {
            let text = try XCTUnwrap(Self.textStart(line))
            XCTAssertEqual(text - bearing, head, accuracy: 0.5, "\(number).: its text on the list's edge")
            let dot = try XCTUnwrap(line.last { $0.upperBound <= text - 2 })
            dots.append(dot.upperBound)
        }
        let first = try XCTUnwrap(dots.first)
        for (number, dot) in zip(1..., dots) {
            XCTAssertEqual(dot, first, accuracy: 0.5, "\(number).: its dot under the others")
        }
    }

    // MARK: - Print and window, line by line

    static let fixture = """
    - nnn \(words)
      - nnn \(words)
        - nnn \(words)
    - [ ] nnn \(words)
    - [x] nnn done
    - nnn hard\u{20}\u{20}
      nnn after the break
    - nnn<br>nnn after the tag
    - nnn loose

      nnn a later paragraph \(words)
    - nnn after

    1. nnn
    2. nnn \(words)
    3. nnn
    4. nnn
    5. nnn
    6. nnn
    7. nnn
    8. nnn
    9. nnn
    10. nnn \(words)
    11. nnn
    12. nnn

    Nnn
    : nnn \(words)

    - nnn item

      Nnn
      : nnn \(words)
    """

    /// Bullets at three levels, tasks, a hard break and a `<br>` in an item,
    /// an item's later paragraph, ordered 1–12, definition lists at the
    /// margin and under an item: on paper as in the window.
    @MainActor
    func testEveryPrintedListLineStandsWhereTheWindowDrawsIt() throws {
        try assertPrintsAsTheWindowDraws(Self.fixture)
    }

    /// The same in a themed export (`ExportOptions.documentTheme`): its
    /// colours, and a body font of its own, whose markers are wider.
    @MainActor
    func testAThemedExportPrintsItsListsAsItsWindowDrawsThem() throws {
        var theme = MarkdownTheme.theme(named: ThemeName.dracula, colorScheme: .dark)
        theme.fonts = DocumentFonts(body: "Georgia")
        let background = NSColor(theme.backgroundColor)
        try assertPrintsAsTheWindowDraws(Self.fixture, theme: theme, background: background)
    }

    // MARK: - Prose

    /// A block with no hanging paragraph prints its one `Text`, as before —
    /// the same pixels; one that hangs is split. Every text block of the
    /// README and the CHANGELOG, and of a prose fixture.
    @MainActor
    func testProsePrintsAsBefore() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        let documents = [try String(contentsOf: root.deletingLastPathComponent().appendingPathComponent("README.md"),
                                    encoding: .utf8),
                         try String(contentsOf: root.appendingPathComponent("CHANGELOG.md"), encoding: .utf8),
                         "Prose with **bold**, `code`, a [link](https://example.com) and a line<br>break.\n\n"
                            + "Another paragraph \(Self.words)  \nafter a hard break."]
        var prose = 0, hanging = 0
        for document in documents {
            for block in Self.parse(document) {
                guard case .text(let attributed) = block.content else { continue }
                if PrintedText.pieces(of: attributed) != nil {
                    hanging += 1
                    continue
                }
                prose += 1
                guard prose <= 120 else { continue }   // the pixel check on the first 120
                // At 1×: the same code draws the same pixels at any scale.
                try autoreleasepool {
                    let before = Text(MarkdownRenderer.printedLines(attributed))
                        .foregroundColor(.black)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color.white)
                        .frame(width: Self.column)
                        .fixedSize(horizontal: false, vertical: true)
                    let old = try Self.image(before, scale: 1), new = try Self.image(Self.printed(block), scale: 1)
                    XCTAssertEqual(old.width, new.width, block.id)
                    XCTAssertEqual(old.height, new.height, block.id)
                    XCTAssertEqual(Self.pixels(old), Self.pixels(new), "\(block.id): the same pixels")
                }
            }
        }
        XCTAssertGreaterThan(prose, 40, "the documents have prose")
        XCTAssertGreaterThan(hanging, 10, "the documents have lists")
    }

    // MARK: - Measured as drawn

    /// The rhythm reads a printed text block as print lays it out: the
    /// paragraph style kept on exactly the paragraphs print hangs
    /// (`PrintedText.measured`), stripped from the others, as before.
    func testTheMeasurerReadsTheBlockAsPrintDrawsIt() throws {
        let renderer = MarkdownRenderer(colorScheme: .light)
        for block in Self.parse(Self.fixture + "\n\nProse \(Self.words)") {
            guard case .text(let attributed) = block.content else { continue }
            let measured = PrintedText.measured(attributed)
            let styled = try Self.paragraphs(attributed)
            var location = 0
            for paragraph in styled {
                let style = measured.attribute(.paragraphStyle, at: location, effectiveRange: nil) as? NSParagraphStyle
                if let head = paragraph.head {
                    XCTAssertEqual(style?.headIndent ?? -1, head, accuracy: 0.001, "kept: \(paragraph.text.prefix(12))")
                    XCTAssertEqual(style?.firstLineHeadIndent ?? -1, paragraph.first ?? -2, accuracy: 0.001)
                } else {
                    XCTAssertNil(style, "stripped: \(paragraph.text.prefix(12))")
                }
                location += (paragraph.text as NSString).length
            }
            let width = Self.column - MarkdownRenderer.printedListIndent(block.listIndent)
            XCTAssertEqual(PrintRhythm.row(for: block, renderer: renderer, width: Self.column).edges,
                           .text(BlockHeightMeasurer.textInk(text: measured, width: width)), block.id)
        }
        // Where the hang decides what the first or the last line holds — a
        // character drawn in a taller fallback font (漢) that the narrower
        // lines move to the next line, or a word they push onto a last line
        // of its own after it — the rhythm reads print's lines, not the
        // flush-left ones (found among items of 1…60 words, whatever the
        // fonts' widths).
        var decided = 0
        for count in 1...60 {
            let words = Array(repeating: "nnnn", count: count).joined(separator: " ")
            let markdown = count <= 30 ? "- \(words) 漢 \(Self.words)" : "- \(words) 漢 nnnn"
            let block = try XCTUnwrap(Self.parse(markdown).first)
            guard case .text(let attributed) = block.content else { continue }
            let hanging = BlockLayout.Spacing.Edges.text(BlockHeightMeasurer.textInk(text: PrintedText.measured(attributed),
                                                                                     width: Self.column))
            let flush = NSMutableAttributedString(attributedString: try NSAttributedString(attributed, including: \.appKit))
            flush.removeAttribute(.paragraphStyle, range: NSRange(location: 0, length: flush.length))
            if hanging != .text(BlockHeightMeasurer.textInk(text: flush, width: Self.column)) { decided += 1 }
            XCTAssertEqual(PrintRhythm.row(for: block, renderer: renderer, width: Self.column).edges, hanging,
                           "\(count) words")
        }
        XCTAssertGreaterThan(decided, 0, "some item's last line differs with the hang")
    }

    /// Stacked, the paragraphs of a list print as tall as one line each per
    /// line they draw: a wrapped item as many line heights as it has lines
    /// (no drift from one `Text` per paragraph).
    @MainActor
    func testAPrintedListIsAsTallAsItsLines() throws {
        // One body line, as print draws it.
        let line = try XCTUnwrap(ImageRenderer(content: Self.printed(try XCTUnwrap(Self.parse("nnnn").first)))
            .nsImage).size.height
        for markdown in ["- nnn \(Self.words)\n- nnn\n  - nnn \(Self.words)",
                         (1...12).map { "\($0). nnn \($0 == 10 ? Self.words : "")" }.joined(separator: "\n"),
                         "Nnn\n: nnn \(Self.words)\n: nnn"] {
            let block = try XCTUnwrap(Self.parse(markdown).first)
            let lines = try Self.printedInk(block).count
            let height = try autoreleasepool {
                let renderer = ImageRenderer(content: Self.printed(block))
                renderer.scale = Self.scale
                return try XCTUnwrap(renderer.nsImage).size.height
            }
            XCTAssertEqual(height, CGFloat(lines) * line, accuracy: 0.26, "\(markdown.prefix(12)): \(lines) lines")
        }
    }

    /// Nothing wrapping, a list prints exactly as tall as one `Text` of it —
    /// an empty paragraph between items and a closing newline included (the
    /// renderer's own string, `render(_:)`): no line more, none less.
    @MainActor
    func testStackedParagraphsAreAsTallAsOneText() throws {
        let renderer = MarkdownRenderer(colorScheme: .light)
        for markdown in ["- a\n- b\n  - c\n    - d", "- a\n\n- b", "1. a\n2. b\n\n10. c", "- a<br>b\n- [ ] c\u{20}\u{20}\n  d",
                         "Prose\n- a\nmore prose"] {
            let attributed = renderer.render(markdown)
            XCTAssertNotNil(PrintedText.pieces(of: attributed), markdown)
            func height(_ view: some View) throws -> CGFloat {
                try autoreleasepool {
                    let renderer = ImageRenderer(content: view.frame(width: Self.column, alignment: .leading)
                        .fixedSize(horizontal: false, vertical: true))
                    renderer.scale = Self.scale
                    return try XCTUnwrap(renderer.nsImage).size.height
                }
            }
            let joined = try height(Text(MarkdownRenderer.printedLines(attributed)))
            let stacked = try height(PrintedTextBlock(attributed: attributed, column: Self.column) { text, _ in
                Text(MarkdownRenderer.printedLines(text))
            })
            XCTAssertEqual(stacked, joined, markdown)
        }
    }

    // MARK: - The renderer's mark

    /// The renderer marks exactly the characters a hanging paragraph's first
    /// line alone carries — an item's markers and their indent, the indent
    /// of a later paragraph or a definition — and nothing in a paragraph
    /// that does not hang; and the first line's start plus their width is
    /// the hang: the identity that puts printed text on the window's column.
    func testTheRendererMarksThePrefixWhereTheHangIs() throws {
        var hanging = 0
        for block in Self.parse(Self.fixture) {
            guard case .text(let attributed) = block.content else { continue }
            for piece in try XCTUnwrap(PrintedText.pieces(of: attributed), block.id) {
                switch piece {
                case .hanging(let paragraph):
                    hanging += 1
                    let prefix = String(paragraph.prefix.characters)
                    XCTAssertTrue(prefix.allSatisfy { " •☐☑.0123456789".contains($0) }, "only markers: \(prefix)")
                    XCTAssertEqual(paragraph.text.characters.first, "n", "the text right after: \(prefix)")
                    let width = try NSAttributedString(paragraph.prefix, including: \.appKit).size().width
                    XCTAssertEqual(paragraph.firstLineIndent + width, paragraph.textIndent, accuracy: 0.05, prefix)
                    XCTAssertTrue(paragraph.text.runs[PrintedLineLeadAttribute.self].allSatisfy { $0.0 == nil },
                                  "no break writes indent characters: the text starts at the hang already")
                case .lines(let lines):
                    XCTAssertTrue(lines.runs[HangingPrefixAttribute.self].allSatisfy { $0.0 == nil },
                                  String(lines.characters.prefix(12)))
                }
            }
        }
        XCTAssertGreaterThan(hanging, 25)
    }

    // MARK: - Formulas and owned blocks

    /// A formula in an item fits the item's text, not the whole column: the
    /// text after a marker is given its width; prose keeps the column.
    @MainActor
    func testAFormulaInAnItemFitsTheItemsText() throws {
        let blocks = Self.parse("- an item $x^2$ nnn\n  - nested $y$ nnn\n\nProse $z$ nnn")
        var widths: [String: CGFloat] = [:]
        for block in blocks {
            guard case .text(let attributed) = block.content else { continue }
            let view = PrintedTextBlock(attributed: attributed, column: Self.column) { text, maxWidth in
                widths[String(text.characters).trimmingCharacters(in: .whitespacesAndNewlines)] = maxWidth
                return Text(text)
            }
            autoreleasepool { _ = ImageRenderer(content: view.frame(width: Self.column)).nsImage }
        }
        guard case .text(let list)? = blocks.first?.content else { return XCTFail("a list") }
        let heads = try Self.paragraphs(list).compactMap(\.head)
        XCTAssertEqual(widths["an item $x^2$ nnn"] ?? -1, Self.column - heads[0], accuracy: 0.001)
        XCTAssertEqual(widths["nested $y$ nnn"] ?? -1, Self.column - heads[1], accuracy: 0.001)
        XCTAssertEqual(widths["Prose $z$ nnn"] ?? -1, Self.column, accuracy: 0.001)
    }

    /// A block an item owns — code, a quote, a table, a display formula, a
    /// definition list — prints at the item's text, as in the window: the
    /// window's inset of the item's text x (gutter included, at most half
    /// the column). At the margin: nothing.
    func testABlockAnItemOwnsPrintsAtTheItemsText() throws {
        let blocks = Self.parse("1. Step\n\n   ```\n   code\n   ```\n\n   > quote\n\n   | a |\n   |---|\n   | 1 |\n\n"
                                + "   $$x$$\n\n   Term\n   : def")
        guard case .text(let item)? = blocks.first?.content else { return XCTFail("an item") }
        let itemX = try XCTUnwrap(Self.paragraphs(item).first?.head)
        XCTAssertEqual(blocks.count, 6)
        for block in blocks.dropFirst() {
            XCTAssertEqual(block.listIndent, itemX, accuracy: 0.01, block.id)
            XCTAssertEqual(MarkdownRenderer.printedListIndent(block.listIndent), itemX, accuracy: 0.01, block.id)
            XCTAssertEqual(MarkdownRenderer.printedListIndent(block.listIndent),
                           BlockLayout.ListInset.leading(listIndent: block.listIndent, contentWidth: Self.column))
        }
        XCTAssertEqual(MarkdownRenderer.printedListIndent(0), 0)
        XCTAssertEqual(MarkdownRenderer.printedListIndent(400), Self.column / 2, "at most half the column")
    }
}
